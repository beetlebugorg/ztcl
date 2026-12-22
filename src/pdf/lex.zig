//! The lexer of PDF syntax (ISO 32000-2, 7.2 and 7.3): numbers, names,
//! strings, the delimiters of arrays and dictionaries, and keywords.
//!
//! The input is untrusted. Each read checks the end of the buffer, a
//! bad token is an error with its offset, and a long run of a token
//! (a string or a name) has a limit. The lexer allocates only the
//! decoded bytes of names and strings, in the allocator it gets.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

pub const Error = error{ Syntax, OutOfMemory, TooLarge };

/// The longest name, in decoded bytes. PDF 1.7 set 127; files have
/// longer ones, so this is a limit against abuse only.
pub const max_name = 4096;

pub const Token = union(enum) {
    eof,
    int: i64,
    real: f64,
    name: []const u8,
    string: []const u8,
    array_open,
    array_close,
    dict_open,
    dict_close,
    /// A word that is not a number: `true`, `obj`, `R`, `stream`, or an
    /// operator of a content stream.
    keyword: []const u8,
};

pub fn isWhite(c: u8) bool {
    return switch (c) {
        0, '\t', '\n', 0x0c, '\r', ' ' => true,
        else => false,
    };
}

pub fn isDelim(c: u8) bool {
    return switch (c) {
        '(', ')', '<', '>', '[', ']', '{', '}', '/', '%' => true,
        else => false,
    };
}

fn isRegular(c: u8) bool {
    return !isWhite(c) and !isDelim(c);
}

fn hexVal(c: u8) ?u8 {
    return switch (c) {
        '0'...'9' => c - '0',
        'a'...'f' => c - 'a' + 10,
        'A'...'F' => c - 'A' + 10,
        else => null,
    };
}

pub const Lexer = struct {
    buf: []const u8,
    pos: usize = 0,
    /// The allocator of the decoded names and strings.
    gpa: std.mem.Allocator,
    /// The largest decoded string.
    max_string: usize = 1 << 26,

    pub fn init(gpa: std.mem.Allocator, buf: []const u8) Lexer {
        return .{ .gpa = gpa, .buf = buf };
    }

    /// Skips white space and comments.
    pub fn skipWhite(l: *Lexer) void {
        while (l.pos < l.buf.len) {
            const c = l.buf[l.pos];
            if (isWhite(c)) {
                l.pos += 1;
            } else if (c == '%') {
                while (l.pos < l.buf.len and l.buf[l.pos] != '\n' and l.buf[l.pos] != '\r') l.pos += 1;
            } else break;
        }
    }

    pub fn next(l: *Lexer) Error!Token {
        l.skipWhite();
        // A lone `>`: skip it, as other readers do.
        while (std.mem.startsWith(u8, l.buf[l.pos..], ">") and !std.mem.startsWith(u8, l.buf[l.pos..], ">>")) {
            l.pos += 1;
            l.skipWhite();
        }
        if (l.pos >= l.buf.len) return .eof;
        const c = l.buf[l.pos];
        switch (c) {
            '[' => {
                l.pos += 1;
                return .array_open;
            },
            ']' => {
                l.pos += 1;
                return .array_close;
            },
            '<' => {
                if (l.pos + 1 < l.buf.len and l.buf[l.pos + 1] == '<') {
                    l.pos += 2;
                    return .dict_open;
                }
                l.pos += 1;
                return .{ .string = try l.hexString() };
            },
            '>' => {
                l.pos += 2;
                return .dict_close;
            },
            '(' => {
                l.pos += 1;
                return .{ .string = try l.literalString() };
            },
            '/' => {
                l.pos += 1;
                return .{ .name = try l.name() };
            },
            ')', '{', '}' => {
                // A stray delimiter: a keyword of one byte, which the
                // parser rejects or a content stream ignores.
                l.pos += 1;
                return .{ .keyword = l.buf[l.pos - 1 .. l.pos] };
            },
            else => {},
        }
        const start = l.pos;
        while (l.pos < l.buf.len and isRegular(l.buf[l.pos])) l.pos += 1;
        const word = l.buf[start..l.pos];
        if (number(word)) |n| return n;
        return .{ .keyword = word };
    }

    /// The names of PDF 1.2 and later: `#xx` is a byte in hex.
    fn name(l: *Lexer) Error![]const u8 {
        const start = l.pos;
        var escapes = false;
        while (l.pos < l.buf.len and isRegular(l.buf[l.pos])) : (l.pos += 1) {
            if (l.buf[l.pos] == '#') escapes = true;
        }
        const raw = l.buf[start..l.pos];
        if (raw.len > max_name * 3) return error.TooLarge;
        if (!escapes) {
            if (raw.len > max_name) return error.TooLarge;
            return raw;
        }
        var out = try l.gpa.alloc(u8, raw.len);
        var n: usize = 0;
        var i: usize = 0;
        while (i < raw.len) : (i += 1) {
            if (raw[i] == '#' and i + 2 < raw.len) {
                if (hexVal(raw[i + 1])) |h| if (hexVal(raw[i + 2])) |lo| {
                    out[n] = h * 16 + lo;
                    n += 1;
                    i += 2;
                    continue;
                };
            }
            out[n] = raw[i];
            n += 1;
        }
        if (n > max_name) return error.TooLarge;
        return out[0..n];
    }

    /// A string in parentheses, after the `(`: balanced parentheses,
    /// the escapes, and an end of line as one line feed.
    fn literalString(l: *Lexer) Error![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(l.gpa);
        var depth: usize = 1;
        while (l.pos < l.buf.len) {
            if (out.items.len > l.max_string) return error.TooLarge;
            const c = l.buf[l.pos];
            l.pos += 1;
            switch (c) {
                '(' => {
                    depth += 1;
                    try out.append(l.gpa, c);
                },
                ')' => {
                    depth -= 1;
                    if (depth == 0) return try out.toOwnedSlice(l.gpa);
                    try out.append(l.gpa, c);
                },
                '\r' => {
                    if (l.pos < l.buf.len and l.buf[l.pos] == '\n') l.pos += 1;
                    try out.append(l.gpa, '\n');
                },
                '\\' => {
                    if (l.pos >= l.buf.len) break;
                    const e = l.buf[l.pos];
                    l.pos += 1;
                    switch (e) {
                        'n' => try out.append(l.gpa, '\n'),
                        'r' => try out.append(l.gpa, '\r'),
                        't' => try out.append(l.gpa, '\t'),
                        'b' => try out.append(l.gpa, 8),
                        'f' => try out.append(l.gpa, 12),
                        '0'...'7' => {
                            var v: u32 = e - '0';
                            var k: usize = 1;
                            while (k < 3 and l.pos < l.buf.len and l.buf[l.pos] >= '0' and l.buf[l.pos] <= '7') : (k += 1) {
                                v = v * 8 + (l.buf[l.pos] - '0');
                                l.pos += 1;
                            }
                            // An octal value above 255 keeps its low byte.
                            try out.append(l.gpa, @truncate(v));
                        },
                        '\r' => {
                            // A line continuation.
                            if (l.pos < l.buf.len and l.buf[l.pos] == '\n') l.pos += 1;
                        },
                        '\n' => {},
                        // `\(`, `\)`, `\\`, and an unknown escape: the byte.
                        else => try out.append(l.gpa, e),
                    }
                },
                else => try out.append(l.gpa, c),
            }
        }
        // A string with no end: the bytes up to the end of the buffer.
        return try out.toOwnedSlice(l.gpa);
    }

    /// A string in hex, after the `<`. White space is skipped, an odd
    /// digit at the end has a 0 after it, and another byte ends the
    /// string as a `>` does.
    fn hexString(l: *Lexer) Error![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(l.gpa);
        var hi: ?u8 = null;
        while (l.pos < l.buf.len) {
            const c = l.buf[l.pos];
            l.pos += 1;
            if (c == '>') break;
            if (isWhite(c)) continue;
            const v = hexVal(c) orelse {
                l.pos -= 1;
                break;
            };
            if (hi) |h| {
                if (out.items.len >= l.max_string) return error.TooLarge;
                try out.append(l.gpa, h * 16 + v);
                hi = null;
            } else hi = v;
        }
        if (hi) |h| try out.append(l.gpa, h * 16);
        return try out.toOwnedSlice(l.gpa);
    }
};

/// A number token, or null for a word that is not one. PDF has no
/// exponent form. A sign or a point alone is not a number. An integer
/// past 64 bits is a real.
pub fn number(word: []const u8) ?Token {
    if (word.len == 0 or word.len > 64) return null;
    var i: usize = 0;
    var neg = false;
    if (word[0] == '+' or word[0] == '-') {
        neg = word[0] == '-';
        i = 1;
    }
    var digits: usize = 0;
    var point = false;
    var int: i64 = 0;
    var overflow = false;
    var frac: f64 = 0;
    var scale: f64 = 1;
    while (i < word.len) : (i += 1) {
        const c = word[i];
        if (c >= '0' and c <= '9') {
            digits += 1;
            if (point) {
                scale /= 10;
                frac += @as(f64, @floatFromInt(c - '0')) * scale;
            } else if (!overflow) {
                const m = @mulWithOverflow(int, 10);
                const a = @addWithOverflow(m[0], @as(i64, c - '0'));
                if (m[1] != 0 or a[1] != 0) overflow = true else int = a[0];
            }
        } else if (c == '.' and !point) {
            point = true;
        } else if (c == '-' and i > 0 and digits > 0) {
            // `5-3`: a sign in the middle ends the number, as some
            // producers write it and other readers take the prefix.
            break;
        } else return null;
    }
    if (digits == 0) return null;
    if (!point and !overflow) return .{ .int = if (neg) -int else int };
    if (overflow) {
        const v = std.fmt.parseFloat(f64, word[@intFromBool(word[0] == '+' or word[0] == '-')..]) catch return null;
        return .{ .real = if (neg) -v else v };
    }
    const v = @as(f64, @floatFromInt(int)) + frac;
    return .{ .real = if (neg) -v else v };
}

const t = std.testing;

fn lexAll(a: std.mem.Allocator, s: []const u8) ![]Token {
    var l = Lexer.init(a, s);
    var out: std.ArrayList(Token) = .empty;
    while (true) {
        const tok = try l.next();
        if (tok == .eof) break;
        try out.append(a, tok);
    }
    return out.items;
}

test "numbers, names, strings, and delimiters" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const toks = try lexAll(a, "12 -3 +4.5 .25 -.5 4. /Name /A#20B /#2F << >> [ ] (a\\(b\\)c) <48 65 6c6C 6f> <7> true % comment\nR");
    try t.expectEqual(@as(i64, 12), toks[0].int);
    try t.expectEqual(@as(i64, -3), toks[1].int);
    try t.expectEqual(@as(f64, 4.5), toks[2].real);
    try t.expectEqual(@as(f64, 0.25), toks[3].real);
    try t.expectEqual(@as(f64, -0.5), toks[4].real);
    try t.expectEqual(@as(f64, 4), toks[5].real);
    try t.expectEqualStrings("Name", toks[6].name);
    try t.expectEqualStrings("A B", toks[7].name);
    try t.expectEqualStrings("/", toks[8].name);
    try t.expect(toks[9] == .dict_open and toks[10] == .dict_close and toks[11] == .array_open and toks[12] == .array_close);
    try t.expectEqualStrings("a(b)c", toks[13].string);
    try t.expectEqualStrings("Hello", toks[14].string);
    try t.expectEqualStrings("\x70", toks[15].string);
    try t.expectEqualStrings("true", toks[16].keyword);
    try t.expectEqualStrings("R", toks[17].keyword);
    try t.expectEqual(@as(usize, 18), toks.len);
}

test "the escapes and the ends of lines of a literal string" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const toks = try lexAll(arena.allocator(), "(a\\nb\\101\\0053\\\r\nc\r\nd(e)\\q) (no end");
    try t.expectEqualStrings("a\nbA\x053c\nd(e)q", toks[0].string);
    try t.expectEqualStrings("no end", toks[1].string);
}

test "a number of more than 64 bits is a real, and a lone sign is a keyword" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const toks = try lexAll(arena.allocator(), "123456789012345678901234567890 - . 1.2.3");
    try t.expect(toks[0] == .real);
    try t.expectEqualStrings("-", toks[1].keyword);
    try t.expectEqualStrings(".", toks[2].keyword);
    try t.expectEqualStrings("1.2.3", toks[3].keyword);
}

test "a long run of lone > is skipped" {
    const buf = try t.allocator.alloc(u8, 2_000_000);
    defer t.allocator.free(buf);
    for (buf, 0..) |*c, i| c.* = if (i % 2 == 0) '>' else ' ';
    @memcpy(buf[buf.len - 4 ..], "> >>");
    var l = Lexer.init(t.allocator, buf);
    try t.expect(try l.next() == .dict_close);
    try t.expect(try l.next() == .eof);
    l = Lexer.init(t.allocator, "> > 7 >");
    try t.expectEqual(@as(i64, 7), (try l.next()).int);
    try t.expect(try l.next() == .eof);
}
