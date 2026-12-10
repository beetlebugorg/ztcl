//! The reader of content streams (ISO 32000-2, 7.8.2): each operator
//! with its operands. An inline image (`BI ... ID data EI`) is one
//! operator `BI` with its dictionary as the operand, and its data is
//! skipped. A token that is not an object or an operator is skipped, as
//! other readers do with damaged content.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const lex = @import("lex.zig");
const parse = @import("parse.zig");
const obj = @import("obj.zig");
const Object = obj.Object;

/// The most operands that an operator keeps: the last ones.
pub const max_operands = 64;

pub const Op = struct {
    name: []const u8,
    args: []const Object,
};

pub const Reader = struct {
    lx: lex.Lexer,
    a: std.mem.Allocator,
    args: [max_operands]Object = undefined,
    n: usize = 0,

    pub fn init(a: std.mem.Allocator, data: []const u8) Reader {
        var lx = lex.Lexer.init(a, data);
        lx.max_string = 1 << 24;
        return .{ .lx = lx, .a = a };
    }

    fn push(r: *Reader, o: Object) void {
        if (r.n == max_operands) {
            std.mem.copyForwards(Object, r.args[0 .. max_operands - 1], r.args[1..max_operands]);
            r.n -= 1;
        }
        r.args[r.n] = o;
        r.n += 1;
    }

    /// The next operator, or null at the end of the data.
    pub fn next(r: *Reader) ?Op {
        while (true) {
            const start = r.lx.pos;
            const tok = r.lx.next() catch {
                // A bad token: skip one byte.
                r.lx.pos = @max(start + 1, r.lx.pos);
                if (r.lx.pos >= r.lx.buf.len) return null;
                continue;
            };
            switch (tok) {
                .eof => return null,
                .int => |i| r.push(.{ .int = i }),
                .real => |x| r.push(.{ .real = x }),
                .name => |s| r.push(.{ .name = s }),
                .string => |s| r.push(.{ .string = s }),
                .array_open, .dict_open => {
                    var p = parse.Parser.init(r.a, r.lx.buf);
                    p.lx.max_string = r.lx.max_string;
                    p.lx.pos = start;
                    const o = p.object() catch {
                        r.lx.pos = @max(start + 1, p.lx.pos);
                        continue;
                    };
                    r.lx.pos = p.pos();
                    r.push(o);
                },
                .array_close, .dict_close => {},
                .keyword => |k| {
                    if (std.mem.eql(u8, k, "true")) {
                        r.push(.{ .boolean = true });
                        continue;
                    }
                    if (std.mem.eql(u8, k, "false")) {
                        r.push(.{ .boolean = false });
                        continue;
                    }
                    if (std.mem.eql(u8, k, "null")) {
                        r.push(.null);
                        continue;
                    }
                    if (std.mem.eql(u8, k, "BI")) return r.inlineImage();
                    const args = r.a.dupe(Object, r.args[0..r.n]) catch &.{};
                    r.n = 0;
                    return .{ .name = k, .args = args };
                },
            }
        }
    }

    /// `BI key value ... ID data EI`: the dictionary, with the data
    /// skipped.
    fn inlineImage(r: *Reader) ?Op {
        r.n = 0;
        var keys: std.ArrayList([]const u8) = .empty;
        var vals: std.ArrayList(Object) = .empty;
        while (true) {
            const start = r.lx.pos;
            const tok = r.lx.next() catch return null;
            switch (tok) {
                .eof => return null,
                .keyword => |k| if (std.mem.eql(u8, k, "ID")) break,
                .name => |key| {
                    // A value: a scalar from the lexer, or an array or a
                    // dictionary from the parser, which reads no token
                    // past their end.
                    const vstart = r.lx.pos;
                    const vt = r.lx.next() catch return null;
                    const v: Object = switch (vt) {
                        .int => |i| .{ .int = i },
                        .real => |x| .{ .real = x },
                        .name => |s| .{ .name = s },
                        .string => |s| .{ .string = s },
                        .array_open, .dict_open => blk: {
                            var p = parse.Parser.init(r.a, r.lx.buf);
                            p.lx.pos = vstart;
                            const o = p.object() catch Object.null;
                            r.lx.pos = @max(p.pos(), r.lx.pos);
                            break :blk o;
                        },
                        .keyword => |k| blk: {
                            if (std.mem.eql(u8, k, "ID")) break;
                            break :blk .{ .boolean = std.mem.eql(u8, k, "true") };
                        },
                        else => Object.null,
                    };
                    if (keys.items.len < 64) {
                        keys.append(r.a, key) catch {};
                        vals.append(r.a, v) catch {};
                    }
                },
                else => r.lx.pos = @max(start + 1, r.lx.pos),
            }
        }
        // One white-space byte, then the data up to `EI` between white
        // space or delimiters.
        const buf = r.lx.buf;
        var i = r.lx.pos + 1;
        while (i + 1 < buf.len) : (i += 1) {
            if (buf[i] == 'E' and buf[i + 1] == 'I' and lex.isWhite(buf[i - 1]) and
                (i + 2 >= buf.len or lex.isWhite(buf[i + 2]) or lex.isDelim(buf[i + 2])))
            {
                r.lx.pos = i + 2;
                const d: obj.Dict = .{ .keys = keys.items, .vals = vals.items };
                const args = r.a.dupe(Object, &.{.{ .dict = d }}) catch &.{};
                return .{ .name = "BI", .args = args };
            }
        }
        r.lx.pos = buf.len;
        return null;
    }
};

const t = std.testing;

test "the operators and their operands, with an inline image" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var r = Reader.init(arena.allocator(), "q 1 0 0 1 72 720 cm BT /F1 12 Tf [(Hi) -250 (there)] TJ ET BI /W 2 /H 1 /BPC 8 ID \x00EI\xff EI Q /P <</MCID 3>> BDC EMC");
    const names = [_][]const u8{ "q", "cm", "BT", "Tf", "TJ", "ET", "BI", "Q", "BDC", "EMC" };
    var counts = [_]usize{ 0, 6, 0, 2, 1, 0, 1, 0, 2, 0 };
    for (names, &counts) |n, c| {
        const op = r.next().?;
        try t.expectEqualStrings(n, op.name);
        try t.expectEqual(c, op.args.len);
    }
    try t.expect(r.next() == null);
}

test "damaged content gives operators and no crash" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    for ([_][]const u8{ "", ")", "[ [ [", "<< /a", "BI /W 1 ID", "1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40 41 42 43 44 45 46 47 48 49 50 51 52 53 54 55 56 57 58 59 60 61 62 63 64 65 66 Tj", "<zz> Tj ] >> } {" }) |src| {
        var r = Reader.init(arena.allocator(), src);
        var n: usize = 0;
        while (r.next()) |op| : (n += 1) {
            try t.expect(op.args.len <= max_operands);
            if (n > 1000) break;
        }
    }
}
