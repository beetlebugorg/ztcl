//! The outlines of a Type 1 font program (Adobe Type 1 Font Format), of
//! a `FontFile` of PDF.
//!
//! The program is a clear part, with `/FontMatrix` and `/Encoding`, then
//! a part under the eexec encryption (key 55665, four bytes first), in
//! binary or in hex. The private part has `/lenIV`, the `/Subrs`, and
//! the `/CharStrings`: each one `dup N LEN RD` or `/name LEN RD`, then
//! one space and LEN bytes under the charstring encryption (key 4330,
//! lenIV bytes first). A file in the segments of PFB is read too.
//!
//! A charstring is a program of numbers and operators, as relative moves
//! from the side bearing of `hsbw` or `sbw`. Flex (other subroutines 0, 1,
//! and 2) draws its two curves from the seven points of its moves; the
//! other subroutines give their numbers back to `pop`. `seac` draws a
//! glyph of the standard encoding with an accent. The limits are 10
//! levels of subroutines and 65 536 operators a glyph with its accent. A
//! part of a `seac` that is a `seac` too is an error.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const fontdata = @import("fontdata.zig");
const pen_mod = @import("pen.zig");
const Pen = pen_mod.Pen;
const M = pen_mod.M;
const Error = pen_mod.Error;

const max_subr_depth = 10;
const max_ops = 1 << 16;
const max_stack = 48;

fn isWs(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\r' or c == '\n' or c == '\x0c' or c == 0;
}

fn isDelim(c: u8) bool {
    return std.mem.indexOfScalar(u8, "/[]{}()<>%", c) != null;
}

/// The next word from `i`: a name with its slash, a delimiter, or a run
/// of other bytes.
fn word(s: []const u8, i: *usize) ?[]const u8 {
    while (i.* < s.len and isWs(s[i.*])) i.* += 1;
    if (i.* >= s.len) return null;
    const st = i.*;
    if (isDelim(s[st]) and s[st] != '/') {
        i.* += 1;
        return s[st..i.*];
    }
    i.* += 1;
    while (i.* < s.len and !isWs(s[i.*]) and !isDelim(s[i.*])) i.* += 1;
    return s[st..i.*];
}

fn decrypt(a: std.mem.Allocator, src: []const u8, key: u16, skip: usize) ![]u8 {
    var r: u16 = key;
    const out = try a.alloc(u8, src.len);
    for (src, out) |c, *o| {
        o.* = c ^ @as(u8, @truncate(r >> 8));
        r = (@as(u16, c) +% r) *% 52845 +% 22719;
    }
    return out[@min(skip, out.len)..];
}

fn encrypt(a: std.mem.Allocator, src: []const u8, key: u16) ![]u8 {
    var r: u16 = key;
    const out = try a.alloc(u8, src.len);
    for (src, out) |p, *o| {
        const c = p ^ @as(u8, @truncate(r >> 8));
        o.* = c;
        r = (@as(u16, c) +% r) *% 52845 +% 22719;
    }
    return out;
}

pub const Font = struct {
    fm: M = .{ 0.001, 0, 0, 0.001, 0, 0 },
    /// The name of each code of the encoding of the program, or null for
    /// the standard encoding.
    enc: ?*[256][]const u8 = null,
    subrs: []const []const u8 = &.{},
    charstrings: []const []const u8 = &.{},
    names: std.StringHashMapUnmanaged(u32) = .empty,

    pub fn init(a: std.mem.Allocator, data: []const u8, len1: ?i64) ?Font {
        return initIn(a, data, len1) catch null;
    }

    fn initIn(a: std.mem.Allocator, data0: []const u8, len1_0: ?i64) !Font {
        var data = data0;
        var len1: ?usize = if (len1_0) |l| (if (l > 0 and l < data.len) @intCast(l) else null) else null;
        // The segments of PFB: 0x80, a type, and a length.
        if (data.len > 6 and data[0] == 0x80) {
            var out: std.ArrayList(u8) = .empty;
            var i: usize = 0;
            len1 = null;
            while (i + 6 <= data.len and data[i] == 0x80 and data[i + 1] != 3) {
                const n = std.mem.readInt(u32, data[i + 2 ..][0..4], .little);
                if (n > data.len - i - 6) return error.BadFont;
                try out.appendSlice(a, data[i + 6 ..][0..n]);
                if (len1 == null) len1 = out.items.len;
                i += 6 + n;
            }
            data = out.items;
        }
        var start: usize = undefined;
        if (len1 != null and std.mem.indexOf(u8, data[0..len1.?], "eexec") != null) {
            start = len1.?;
        } else {
            const e = std.mem.indexOf(u8, data, "eexec") orelse return error.BadFont;
            start = e + 5;
            while (start < data.len and isWs(data[start])) start += 1;
        }
        var f: Font = .{};
        const clear = data[0..start];
        try f.readClear(a, clear);
        // The encrypted part, in hex when its first four bytes are hex.
        var enc = data[start..];
        if (enc.len >= 4 and for (enc[0..4]) |c| {
            if (!std.ascii.isHex(c)) break false;
        } else true) {
            var bin: std.ArrayList(u8) = .empty;
            var hi: ?u8 = null;
            for (enc) |c| {
                if (isWs(c)) continue;
                const v = std.fmt.charToDigit(c, 16) catch break;
                if (hi) |h| {
                    try bin.append(a, h << 4 | v);
                    hi = null;
                } else hi = v;
            }
            enc = bin.items;
        }
        const priv = try decrypt(a, enc, 55665, 4);
        try f.readPrivate(a, priv);
        return f;
    }

    fn readClear(f: *Font, a: std.mem.Allocator, s: []const u8) !void {
        if (std.mem.indexOf(u8, s, "/FontMatrix")) |at| {
            var i = at + 11;
            _ = word(s, &i);
            for (0..6) |k| {
                const w = word(s, &i) orelse break;
                f.fm[k] = std.fmt.parseFloat(f64, w) catch break;
            }
        }
        const at = std.mem.indexOf(u8, s, "/Encoding") orelse return;
        var i = at + 9;
        const w = word(s, &i) orelse return;
        if (std.mem.eql(u8, w, "StandardEncoding")) return;
        const names = try a.create([256][]const u8);
        names.* = @splat("");
        var prev: [3][]const u8 = .{ "", "", "" };
        while (word(s, &i)) |t| {
            if (std.mem.eql(u8, t, "def")) break;
            if (std.mem.eql(u8, t, "put") and std.mem.eql(u8, prev[0], "dup") and prev[2].len > 1 and prev[2][0] == '/') {
                if (std.fmt.parseInt(u8, prev[1], 10)) |code| {
                    names[code] = prev[2][1..];
                } else |_| {}
            }
            prev = .{ prev[1], prev[2], t };
        }
        f.enc = names;
    }

    fn readPrivate(f: *Font, a: std.mem.Allocator, s: []const u8) !void {
        var len_iv: i64 = 4;
        if (std.mem.indexOf(u8, s, "/lenIV")) |at| {
            var i = at + 6;
            if (word(s, &i)) |w| len_iv = std.fmt.parseInt(i64, w, 10) catch 4;
        }
        const cs_at = std.mem.indexOf(u8, s, "/CharStrings") orelse return error.BadFont;
        if (std.mem.indexOf(u8, s[0..cs_at], "/Subrs")) |at| {
            var i = at + 6;
            const n = std.fmt.parseInt(u32, word(s, &i) orelse "", 10) catch 0;
            const subrs = try a.alloc([]const u8, @min(n, 1 << 16));
            @memset(subrs, "");
            while (i < cs_at) {
                const w = word(s, &i) orelse break;
                if (!std.mem.eql(u8, w, "dup")) continue;
                const idx = std.fmt.parseInt(usize, word(s, &i) orelse break, 10) catch continue;
                const bytes = try binary(s, &i) orelse break;
                if (idx < subrs.len) subrs[idx] = try charstring(a, bytes, len_iv);
            }
            f.subrs = subrs;
        }
        var i = cs_at + 12;
        _ = word(s, &i);
        var list: std.ArrayList([]const u8) = .empty;
        while (word(s, &i)) |w| {
            if (std.mem.eql(u8, w, "end")) break;
            if (w.len < 2 or w[0] != '/') continue;
            const bytes = try binary(s, &i) orelse break;
            if (list.items.len >= 1 << 16) break;
            try f.names.put(a, w[1..], @intCast(list.items.len));
            try list.append(a, try charstring(a, bytes, len_iv));
        }
        f.charstrings = list.items;
    }

    /// LEN RD, one space, and LEN bytes.
    fn binary(s: []const u8, i: *usize) !?[]const u8 {
        const n = std.fmt.parseInt(usize, word(s, i) orelse return null, 10) catch return null;
        _ = word(s, i) orelse return null;
        i.* += 1;
        if (i.* > s.len or n > s.len - i.*) return error.BadFont;
        const b = s[i.*..][0..n];
        i.* += n;
        return b;
    }

    fn charstring(a: std.mem.Allocator, b: []const u8, len_iv: i64) ![]const u8 {
        if (len_iv < 0) return b;
        return try decrypt(a, b, 4330, @intCast(len_iv));
    }

    pub fn gidOfName(f: *const Font, name: []const u8) ?u32 {
        return f.names.get(name);
    }

    pub fn gidOfCode(f: *const Font, code: u8) ?u32 {
        if (f.enc) |e| return if (e[code].len == 0) null else f.gidOfName(e[code]);
        return f.stdGid(code);
    }

    fn stdGid(f: *const Font, code: u8) ?u32 {
        const u = fontdata.standard[code];
        if (u == 0) return null;
        var it = std.mem.indexOfScalarPos(u32, &fontdata.agl_codes, 0, u);
        while (it) |i| : (it = std.mem.indexOfScalarPos(u32, &fontdata.agl_codes, i + 1, u)) {
            if (f.gidOfName(fontdata.agl_names[fontdata.agl_offsets[i]..fontdata.agl_offsets[i + 1]])) |g| return g;
        }
        return null;
    }

    pub fn draw(f: *const Font, p: *Pen, gid: u32) Error!void {
        var r: Run = .{ .f = f, .p = p };
        try r.glyph(gid, 0, 0);
    }
};

const Run = struct {
    f: *const Font,
    p: *Pen,
    s: [max_stack]f64 = undefined,
    n: usize = 0,
    /// The numbers that the other subroutines give back to `pop`.
    ps: [max_stack]f64 = undefined,
    pn: usize = 0,
    flex: bool = false,
    pts: [7][2]f64 = undefined,
    npts: usize = 0,
    ops: u32 = 0,
    ox: f64 = 0,
    oy: f64 = 0,
    done: bool = false,
    /// True for the base glyph or the accent of a seac, which cannot be
    /// a seac.
    part: bool = false,

    fn glyph(r: *Run, gid: u32, ox: f64, oy: f64) Error!void {
        if (gid >= r.f.charstrings.len) return;
        r.n = 0;
        r.done = false;
        r.ox = ox;
        r.oy = oy;
        r.p.x = ox;
        r.p.y = oy;
        try r.exec(r.f.charstrings[gid], 0);
    }

    fn push(r: *Run, v: f64) Error!void {
        if (r.n >= max_stack) return error.BadFont;
        r.s[r.n] = v;
        r.n += 1;
    }

    fn need(r: *Run, k: usize) Error!void {
        if (r.n < k) return error.BadFont;
    }

    fn moveBy(r: *Run, dx: f64, dy: f64) Error!void {
        if (r.flex) {
            r.p.x += dx;
            r.p.y += dy;
        } else try r.p.move(r.p.x + dx, r.p.y + dy);
    }

    fn rel(r: *Run, dx1: f64, dy1: f64, dx2: f64, dy2: f64, dx3: f64, dy3: f64) Error!void {
        const x1 = r.p.x + dx1;
        const y1 = r.p.y + dy1;
        const x2 = x1 + dx2;
        const y2 = y1 + dy2;
        try r.p.curve(x1, y1, x2, y2, x2 + dx3, y2 + dy3);
    }

    fn exec(r: *Run, cs: []const u8, depth: u8) Error!void {
        if (depth > max_subr_depth) return error.BadFont;
        var i: usize = 0;
        while (i < cs.len and !r.done) {
            r.ops += 1;
            r.p.ops += 1;
            if (r.ops > max_ops) return error.BadFont;
            const b = cs[i];
            i += 1;
            const s = &r.s;
            switch (b) {
                32...246 => try r.push(@floatFromInt(@as(i32, b) - 139)),
                247...254 => {
                    if (i >= cs.len) return error.BadFont;
                    const b1: i32 = cs[i];
                    i += 1;
                    try r.push(@floatFromInt(if (b < 251) (@as(i32, b) - 247) * 256 + b1 + 108 else -(@as(i32, b) - 251) * 256 - b1 - 108));
                },
                255 => {
                    if (i + 4 > cs.len) return error.BadFont;
                    try r.push(@floatFromInt(std.mem.readInt(i32, cs[i..][0..4], .big)));
                    i += 4;
                },
                13 => {
                    try r.need(2);
                    r.p.x = r.ox + s[0];
                    r.p.y = r.oy;
                    r.n = 0;
                },
                21 => {
                    try r.need(2);
                    try r.moveBy(s[r.n - 2], s[r.n - 1]);
                    r.n = 0;
                },
                22 => {
                    try r.need(1);
                    try r.moveBy(s[r.n - 1], 0);
                    r.n = 0;
                },
                4 => {
                    try r.need(1);
                    try r.moveBy(0, s[r.n - 1]);
                    r.n = 0;
                },
                5 => {
                    try r.need(2);
                    try r.p.line(r.p.x + s[0], r.p.y + s[1]);
                    r.n = 0;
                },
                6 => {
                    try r.need(1);
                    try r.p.line(r.p.x + s[0], r.p.y);
                    r.n = 0;
                },
                7 => {
                    try r.need(1);
                    try r.p.line(r.p.x, r.p.y + s[0]);
                    r.n = 0;
                },
                8 => {
                    try r.need(6);
                    try r.rel(s[0], s[1], s[2], s[3], s[4], s[5]);
                    r.n = 0;
                },
                30 => {
                    try r.need(4);
                    try r.rel(0, s[0], s[1], s[2], s[3], 0);
                    r.n = 0;
                },
                31 => {
                    try r.need(4);
                    try r.rel(s[0], 0, s[1], s[2], 0, s[3]);
                    r.n = 0;
                },
                9 => {
                    try r.p.close();
                    r.n = 0;
                },
                10 => {
                    try r.need(1);
                    r.n -= 1;
                    const k = s[r.n];
                    if (!(k >= 0 and k < @as(f64, @floatFromInt(r.f.subrs.len)))) return error.BadFont;
                    try r.exec(r.f.subrs[@intFromFloat(k)], depth + 1);
                },
                11 => return,
                14 => {
                    try r.p.close();
                    r.done = true;
                    return;
                },
                12 => {
                    if (i >= cs.len) return error.BadFont;
                    const e = cs[i];
                    i += 1;
                    try r.escape(e);
                },
                else => r.n = 0,
            }
        }
    }

    fn escape(r: *Run, e: u8) Error!void {
        const s = &r.s;
        switch (e) {
            7 => {
                try r.need(4);
                r.p.x = r.ox + s[0];
                r.p.y = r.oy + s[1];
            },
            6 => {
                try r.need(5);
                try r.seac(s[0], s[1], s[2], s[3], s[4]);
                r.done = true;
            },
            12 => {
                try r.need(2);
                const y = s[r.n - 1];
                s[r.n - 2] = if (y == 0) 0 else s[r.n - 2] / y;
                r.n -= 1;
                return;
            },
            16 => {
                try r.need(2);
                const which = s[r.n - 1];
                const cnt_f = s[r.n - 2];
                if (!(cnt_f >= 0 and cnt_f <= @as(f64, @floatFromInt(r.n - 2)))) return error.BadFont;
                const cnt: usize = @intFromFloat(cnt_f);
                const args = s[r.n - 2 - cnt .. r.n - 2];
                r.n -= 2 + cnt;
                try r.other(which, args);
                return;
            },
            17 => {
                if (r.pn > 0) {
                    r.pn -= 1;
                    try r.push(r.ps[r.pn]);
                }
                return;
            },
            33 => {
                try r.need(2);
                r.p.x = r.ox + s[r.n - 2];
                r.p.y = r.oy + s[r.n - 1];
            },
            else => {},
        }
        r.n = 0;
    }

    fn other(r: *Run, which: f64, args0: []const f64) Error!void {
        var args: [max_stack]f64 = undefined;
        @memcpy(args[0..args0.len], args0);
        const n = args0.len;
        r.pn = 0;
        if (which == 1) {
            r.flex = true;
            r.npts = 0;
            return;
        }
        if (which == 2) {
            if (r.flex and r.npts < 7) {
                r.pts[r.npts] = .{ r.p.x, r.p.y };
                r.npts += 1;
            }
            return;
        }
        if (which == 0 and r.flex) {
            r.flex = false;
            if (r.npts == 7) {
                const q = r.pts;
                r.p.x = q[0][0];
                r.p.y = q[0][1];
                if (!r.p.open) try r.p.move(q[0][0], q[0][1]);
                try r.p.curve(q[1][0], q[1][1], q[2][0], q[2][1], q[3][0], q[3][1]);
                try r.p.curve(q[4][0], q[4][1], q[5][0], q[5][1], q[6][0], q[6][1]);
            }
            if (n >= 3) {
                // `pop pop` gives the end point back for setcurrentpoint,
                // in the space of the charstring.
                r.ps[0] = args[2];
                r.ps[1] = args[1];
                r.pn = 2;
            }
            return;
        }
        // Each other one gives its numbers back, the first on top.
        var k: usize = n;
        while (k > 0) {
            k -= 1;
            r.ps[r.pn] = args[k];
            r.pn += 1;
        }
    }

    /// seac: the base glyph, then the accent moved by (adx - asb, ady).
    fn seac(r: *Run, asb: f64, adx: f64, ady: f64, bchar: f64, achar: f64) Error!void {
        if (r.part) return error.BadFont;
        if (!(bchar >= 0 and bchar < 256 and achar >= 0 and achar < 256)) return error.BadFont;
        const base = r.f.stdGid(@intFromFloat(bchar)) orelse return;
        const accent = r.f.stdGid(@intFromFloat(achar)) orelse return;
        const ox = r.ox;
        const oy = r.oy;
        var sub: Run = .{ .f = r.f, .p = r.p, .ops = r.ops, .part = true };
        try sub.glyph(base, ox, oy);
        try r.p.close();
        sub = .{ .f = r.f, .p = r.p, .ops = sub.ops, .part = true };
        try sub.glyph(accent, ox + adx - asb, oy + ady);
        try r.p.close();
    }
};

/// A small Type 1 font for the tests, in binary: "A" (code 65) is a
/// square of a move, a line, a line of a subroutine, and closepath, and
/// "B" (code 66) a flex.
pub fn testType1(a: std.mem.Allocator) ![]u8 {
    const n = struct {
        fn b(v: i32) u8 {
            return @intCast(v + 139);
        }
    }.b;
    const iv = [4]u8{ 0, 0, 0, 0 };
    const subr0 = [_]u8{ n(0), n(100), 5, 11 };
    // The subroutines of flex: 0 ends it, 1 starts it, 2 adds a point.
    const subr1 = [_]u8{ n(0), n(1), 12, 16, 11 };
    const subr2 = [_]u8{ n(0), n(2), 12, 16, 11 };
    const subr_end = [_]u8{ n(3), n(0), 12, 16, 12, 17, 12, 17, 12, 33, 11 };
    const glyph_a = [_]u8{ n(0), 248, 236, 13, n(50), n(0), 21, n(100), n(0), 5, n(3), 10, 9, 14 };
    // A flex from (0, 0): the reference point (50, 10), then 6 points.
    var glyph_b: std.ArrayList(u8) = .empty;
    try glyph_b.appendSlice(a, &.{ n(0), 248, 236, 13, n(0), n(0), 21, n(1), 10 });
    const moves = [_][2]i32{ .{ 50, 10 }, .{ -40, 0 }, .{ 20, 10 }, .{ 20, 0 }, .{ 20, 0 }, .{ 20, -10 }, .{ 20, -10 } };
    for (moves) |m| try glyph_b.appendSlice(a, &.{ n(m[0]), n(m[1]), 21, n(2), 10 });
    // fh, the end point (110, 0), and subroutine 0; 110 is 247, 2.
    try glyph_b.appendSlice(a, &.{ n(50), 247, 2, n(0), n(0), 10, 9, 14 });
    var priv: std.ArrayList(u8) = .empty;
    try priv.appendSlice(a, "abcd/Private 8 dict dup begin /lenIV 4 def /Subrs 4 array\n");
    const subrs = [_][]const u8{ &subr_end, &subr1, &subr2, &subr0 };
    for (subrs, 0..) |sb, k| {
        const enc = try encrypt(a, try std.mem.concat(a, u8, &.{ &iv, sb }), 4330);
        try priv.print(a, "dup {d} {d} RD ", .{ k, enc.len });
        try priv.appendSlice(a, enc);
        try priv.appendSlice(a, " NP\n");
    }
    try priv.appendSlice(a, "ND\n2 index /CharStrings 2 dict dup begin\n");
    const glyphs = [_]struct { name: []const u8, cs: []const u8 }{ .{ .name = "A", .cs = &glyph_a }, .{ .name = "B", .cs = glyph_b.items } };
    for (glyphs) |g| {
        const enc = try encrypt(a, try std.mem.concat(a, u8, &.{ &iv, g.cs }), 4330);
        try priv.print(a, "/{s} {d} RD ", .{ g.name, enc.len });
        try priv.appendSlice(a, enc);
        try priv.appendSlice(a, " ND\n");
    }
    try priv.appendSlice(a, "end\n");
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, "%!PS-AdobeFont-1.0: T\n/FontMatrix [0.002 0 0 0.002 0 0] readonly def\n/Encoding 256 array\ndup 65 /A put\ndup 66 /B put\nreadonly def\ncurrentfile eexec\n");
    try out.appendSlice(a, try encrypt(a, priv.items, 55665));
    return out.items;
}

test "Type 1: eexec, the charstrings, a subroutine, the encoding, and flex" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const data = try testType1(a);
    const f = Font.init(a, data, null) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(f64, 0.002), f.fm[0]);
    try std.testing.expectEqual(@as(?u32, 0), f.gidOfCode(65));
    try std.testing.expectEqual(@as(?u32, 1), f.gidOfName("B"));
    try std.testing.expectEqual(@as(?u32, null), f.gidOfCode(67));
    var p: Pen = .{ .a = a, .m = .{ 1, 0, 0, 1, 0, 0 } };
    try f.draw(&p, 0);
    try std.testing.expectEqual(@as(usize, 4), p.out.items.len);
    try std.testing.expectEqual([2]f64{ 50, 0 }, p.out.items[0].move);
    try std.testing.expectEqual([2]f64{ 150, 100 }, p.out.items[2].line);
    var q: Pen = .{ .a = a, .m = .{ 1, 0, 0, 1, 0, 0 } };
    try f.draw(&q, 1);
    // A move, the two curves of flex, and the close.
    try std.testing.expectEqual(@as(usize, 4), q.out.items.len);
    try std.testing.expectEqual([6]f64{ 10, 10, 30, 20, 50, 20 }, q.out.items[1].curve);
    try std.testing.expectEqual([6]f64{ 70, 20, 90, 10, 110, 0 }, q.out.items[2].curve);
    // The same file in hex.
    const at = std.mem.indexOf(u8, data, "eexec\n").? + 6;
    var hex: std.ArrayList(u8) = .empty;
    try hex.appendSlice(a, data[0..at]);
    for (data[at..]) |c| try hex.print(a, "{x:0>2}", .{c});
    const h = Font.init(a, hex.items, null) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(usize, 2), h.charstrings.len);
    try std.testing.expect(Font.init(a, data[0..100], null) == null);
}

test "Type 1: a seac of a seac is an error" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // 0 0 0 65 65 seac: the glyph "A" from itself.
    const z = 139;
    var f: Font = .{ .charstrings = &.{&.{ z, z, z, z + 65, z + 65, 12, 6 }} };
    try f.names.put(a, "A", 0);
    var p: Pen = .{ .a = a, .m = .{ 1, 0, 0, 1, 0, 0 } };
    try std.testing.expectError(error.BadFont, f.draw(&p, 0));
}
