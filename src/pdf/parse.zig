//! The parser of PDF objects (ISO 32000-2, 7.3): direct objects,
//! indirect objects (`N G obj ... endobj`), references (`N G R`), and
//! streams.
//!
//! The parser reads untrusted bytes. The depth of nested arrays and
//! dictionaries has a limit (`max_depth`), and so has the count of
//! entries of one array or dictionary. A stream with a bad `/Length`
//! ends at its `endstream`, as other readers do.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const lex = @import("lex.zig");
const obj = @import("obj.zig");

const Object = obj.Object;
const Token = lex.Token;

pub const Error = lex.Error || error{TooDeep};

pub const max_depth = 256;
/// The most entries of one array or dictionary.
pub const max_entries = 1 << 22;

/// Gives the integer of an indirect `/Length`, or null. The document
/// gives it; a parser of a lone object has none.
pub const LengthFn = *const fn (ctx: ?*anyopaque, ref: obj.Ref) ?i64;

pub const Parser = struct {
    lx: lex.Lexer,
    /// Tokens read ahead, for `N G R` and `N G obj`.
    ahead: [2]Token = undefined,
    n_ahead: u8 = 0,
    length_fn: ?LengthFn = null,
    length_ctx: ?*anyopaque = null,

    pub fn init(gpa: std.mem.Allocator, buf: []const u8) Parser {
        return .{ .lx = lex.Lexer.init(gpa, buf) };
    }

    fn take(p: *Parser) Error!Token {
        if (p.n_ahead > 0) {
            const tok = p.ahead[0];
            p.ahead[0] = p.ahead[1];
            p.n_ahead -= 1;
            return tok;
        }
        return p.lx.next();
    }

    fn peek(p: *Parser, k: u8) Error!Token {
        while (p.n_ahead <= k) {
            p.ahead[p.n_ahead] = try p.lx.next();
            p.n_ahead += 1;
        }
        return p.ahead[k];
    }

    /// The position of the next token that is not read ahead.
    pub fn pos(p: *const Parser) usize {
        return p.lx.pos;
    }

    /// The next object. A keyword where an object belongs is a syntax
    /// error, with the keyword left to read in `keyword`.
    pub fn object(p: *Parser) Error!Object {
        return p.objectAt(0);
    }

    fn objectAt(p: *Parser, depth: usize) Error!Object {
        if (depth > max_depth) return error.TooDeep;
        const tok = try p.take();
        switch (tok) {
            .eof => return error.Syntax,
            .int => |i| {
                // `N G R`.
                if (i >= 0 and i <= std.math.maxInt(u32)) {
                    const t1 = try p.peek(0);
                    if (t1 == .int and t1.int >= 0 and t1.int <= std.math.maxInt(u16)) {
                        const t2 = try p.peek(1);
                        if (t2 == .keyword and std.mem.eql(u8, t2.keyword, "R")) {
                            _ = try p.take();
                            _ = try p.take();
                            return .{ .ref = .{ .num = @intCast(i), .gen = @intCast(t1.int) } };
                        }
                    }
                }
                return .{ .int = i };
            },
            .real => |r| return .{ .real = r },
            .name => |n| return .{ .name = n },
            .string => |s| return .{ .string = s },
            .array_open => {
                var items: std.ArrayList(Object) = .empty;
                while (true) {
                    const nt = try p.peek(0);
                    if (nt == .array_close) {
                        _ = try p.take();
                        break;
                    }
                    // An array with no end, or an array cut by `endobj`.
                    if (nt == .eof or nt == .dict_close or (nt == .keyword and isEnd(nt.keyword))) break;
                    if (items.items.len >= max_entries) return error.TooLarge;
                    const item = p.objectAt(depth + 1) catch |e| switch (e) {
                        error.Syntax => {
                            // A stray keyword in an array: skip it.
                            continue;
                        },
                        else => return e,
                    };
                    try items.append(p.lx.gpa, item);
                }
                return .{ .array = items.items };
            },
            .dict_open => return .{ .dict = try p.dictBody(depth) },
            .keyword => |k| {
                if (std.mem.eql(u8, k, "true")) return .{ .boolean = true };
                if (std.mem.eql(u8, k, "false")) return .{ .boolean = false };
                if (std.mem.eql(u8, k, "null")) return .null;
                return error.Syntax;
            },
            .array_close, .dict_close => return error.Syntax,
        }
    }

    fn dictBody(p: *Parser, depth: usize) Error!obj.Dict {
        var keys: std.ArrayList([]const u8) = .empty;
        var vals: std.ArrayList(Object) = .empty;
        while (true) {
            const tok = try p.peek(0);
            switch (tok) {
                .dict_close => {
                    _ = try p.take();
                    break;
                },
                .eof => break,
                .keyword => |k| if (isEnd(k)) break else {
                    _ = try p.take();
                    continue;
                },
                .name => |n| {
                    _ = try p.take();
                    if (keys.items.len >= max_entries) return error.TooLarge;
                    const nt = try p.peek(0);
                    // A key with no value before the end: a null value.
                    const v: Object = if (nt == .dict_close or nt == .eof) .null else p.objectAt(depth + 1) catch |e| switch (e) {
                        error.Syntax => .null,
                        else => return e,
                    };
                    try keys.append(p.lx.gpa, n);
                    try vals.append(p.lx.gpa, v);
                },
                else => {
                    // A value with no key: skip it.
                    _ = p.objectAt(depth + 1) catch |e| switch (e) {
                        error.Syntax => {},
                        else => return e,
                    };
                },
            }
        }
        return .{ .keys = keys.items, .vals = vals.items };
    }

    /// An indirect object at the position of the parser: `N G obj`, the
    /// object, and a stream if one follows. Gives the reference too.
    pub fn indirect(p: *Parser) Error!struct { ref: obj.Ref, object: Object } {
        const t0 = try p.take();
        const t1 = try p.take();
        const t2 = try p.take();
        if (t0 != .int or t1 != .int or t2 != .keyword or !std.mem.eql(u8, t2.keyword, "obj")) return error.Syntax;
        if (t0.int < 0 or t0.int > std.math.maxInt(u32) or t1.int < 0 or t1.int > std.math.maxInt(u16)) return error.Syntax;
        const ref: obj.Ref = .{ .num = @intCast(t0.int), .gen = @intCast(t1.int) };
        // `N G obj endobj`: an empty object is null.
        const first = try p.peek(0);
        if (first == .keyword and isEnd(first.keyword)) return .{ .ref = ref, .object = .null };
        var o = try p.object();
        if (o == .dict and p.n_ahead == 0) {
            if (p.streamStart()) |start| {
                const d = o.dict;
                o = .{ .stream = .{ .dict = d, .raw = p.streamData(d, start) } };
            }
        }
        return .{ .ref = ref, .object = o };
    }

    /// The start of the data of a stream, after `stream` and its end of
    /// line, or null when no `stream` follows.
    fn streamStart(p: *Parser) ?usize {
        const b = p.lx.buf;
        var i = p.lx.pos;
        while (i < b.len and lex.isWhite(b[i])) i += 1;
        if (!std.mem.startsWith(u8, b[i..], "stream")) return null;
        i += "stream".len;
        // CR LF or LF. A lone CR is wrong but common.
        if (i < b.len and b[i] == '\r') i += 1;
        if (i < b.len and b[i] == '\n') i += 1;
        return i;
    }

    /// The raw data of a stream that starts at `start`: `/Length` bytes
    /// when `endstream` follows them, else the bytes up to `endstream`.
    fn streamData(p: *Parser, d: obj.Dict, start: usize) []const u8 {
        const b = p.lx.buf;
        var len: ?usize = null;
        if (d.get("Length")) |lv| {
            const n: ?i64 = switch (lv) {
                .ref => |r| if (p.length_fn) |f| f(p.length_ctx, r) else null,
                else => lv.integer(),
            };
            if (n) |v| if (v >= 0 and v <= b.len - start) {
                len = @intCast(v);
            };
        }
        if (len) |n| {
            var e = start + n;
            while (e < b.len and lex.isWhite(b[e])) e += 1;
            if (std.mem.startsWith(u8, b[e..], "endstream")) {
                p.lx.pos = e + "endstream".len;
                return b[start .. start + n];
            }
        }
        // A bad length: up to `endstream`, without the end of line before it.
        const at = std.mem.indexOfPos(u8, b, start, "endstream") orelse {
            p.lx.pos = b.len;
            return b[start..];
        };
        var end = at;
        if (end > start and b[end - 1] == '\n') end -= 1;
        if (end > start and b[end - 1] == '\r') end -= 1;
        p.lx.pos = at + "endstream".len;
        return b[start..end];
    }
};

fn isEnd(k: []const u8) bool {
    return std.mem.eql(u8, k, "endobj") or std.mem.eql(u8, k, "stream") or std.mem.eql(u8, k, "endstream") or std.mem.eql(u8, k, "obj") or std.mem.eql(u8, k, "trailer") or std.mem.eql(u8, k, "xref") or std.mem.eql(u8, k, "startxref");
}

const t = std.testing;

fn parseOne(a: std.mem.Allocator, s: []const u8) !Object {
    var p = Parser.init(a, s);
    return p.object();
}

test "arrays, dictionaries, and references" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const o = try parseOne(a, "<< /Type /Page /Kids [1 0 R 2 0 R 3] /N null /B true /D << /X 1.5 >> >>");
    const d = o.dict;
    try t.expect(d.get("Type").?.isName("Page"));
    const kids = d.get("Kids").?.array;
    try t.expectEqual(@as(usize, 3), kids.len);
    try t.expectEqual(@as(u32, 2), kids[1].ref.num);
    try t.expectEqual(@as(i64, 3), kids[2].int);
    try t.expect(d.get("N").? == .null);
    try t.expect(d.get("B").?.boolean);
    try t.expectEqual(@as(f64, 1.5), d.get("D").?.dict.get("X").?.real);
}

test "an indirect stream with a right and a wrong length" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var p = Parser.init(a, "7 0 obj << /Length 5 >> stream\r\nhello\r\nendstream endobj");
    const r = try p.indirect();
    try t.expectEqual(@as(u32, 7), r.ref.num);
    try t.expectEqualStrings("hello", r.object.stream.raw);
    var q = Parser.init(a, "8 0 obj << /Length 99 >> stream\nhello world\nendstream endobj");
    try t.expectEqualStrings("hello world", (try q.indirect()).object.stream.raw);
}

test "bad input gives an error or a value, and nesting has a limit" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectError(error.Syntax, parseOne(a, ">>"));
    try t.expectError(error.Syntax, parseOne(a, ""));
    _ = try parseOne(a, "[1 2 <<");
    _ = try parseOne(a, "<< /A /B /C >>");
    const deep = try a.alloc(u8, 1000);
    @memset(deep, '[');
    try t.expectError(error.TooDeep, parseOne(a, deep));
}
