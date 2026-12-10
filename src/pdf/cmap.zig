//! CMaps (ISO 32000-2, 9.7.5 and 9.10.3): the codes of a composite font
//! to CIDs, and the codes of a font to Unicode with `/ToUnicode`. The
//! reader reads the operators of the PostScript form of a CMap that PDF
//! files use: the code space ranges, `cidrange`, `cidchar`, `bfchar`,
//! and `bfrange`, and `usecmap` of Identity-H and Identity-V.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const lex = @import("lex.zig");

/// The most ranges of a CMap. A range keeps its bounds, so a large
/// range costs no more than a small one.
pub const max_ranges = 1 << 18;

pub const Space = struct { lo: u32, hi: u32, len: u8 };

pub const Range = struct {
    lo: u32,
    hi: u32,
    len: u8,
    /// A CID, or the last code point of `dst` for a range to Unicode:
    /// code lo gives `dst` and each next code the next code point.
    base: u32 = 0,
    /// The code points of a `bfchar` or of the start of a `bfrange`.
    dst: []const u21 = &.{},
    /// One string for each code, from an array of a `bfrange`.
    each: []const []const u21 = &.{},
};

pub const CMap = struct {
    spaces: []const Space = &.{},
    /// Sorted by `lo`.
    ranges: []const Range = &.{},
    /// Identity-H or Identity-V: two-byte codes, each its own CID.
    identity: bool = false,
    vertical: bool = false,

    /// The next code of `bytes`: its value and its length. A code outside
    /// each space range gets the length of the shortest range, as
    /// other readers do.
    pub fn next(m: *const CMap, bytes: []const u8) struct { code: u32, len: usize } {
        if (bytes.len == 0) return .{ .code = 0, .len = 0 };
        if (m.spaces.len == 0) {
            const n: usize = if (m.identity) @min(2, bytes.len) else 1;
            return .{ .code = value(bytes[0..n]), .len = n };
        }
        var shortest: usize = 4;
        for (1..5) |n| {
            if (n > bytes.len) break;
            const v = value(bytes[0..n]);
            for (m.spaces) |s| {
                if (s.len == n) {
                    shortest = @min(shortest, n);
                    if (v >= s.lo and v <= s.hi) return .{ .code = v, .len = n };
                }
            }
        }
        for (m.spaces) |s| shortest = @min(shortest, s.len);
        const n = @min(shortest, bytes.len);
        return .{ .code = value(bytes[0..n]), .len = n };
    }

    fn find(m: *const CMap, code: u32, len: usize) ?*const Range {
        // The last range that starts at or before the code.
        var lo: usize = 0;
        var hi: usize = m.ranges.len;
        while (lo < hi) {
            const mid = (lo + hi) / 2;
            if (m.ranges[mid].lo <= code) lo = mid + 1 else hi = mid;
        }
        // Ranges can overlap: look back a little for one that holds it.
        var i = lo;
        var steps: usize = 0;
        while (i > 0 and steps < 64) : (steps += 1) {
            i -= 1;
            const r = &m.ranges[i];
            if (code >= r.lo and code <= r.hi and (r.len == len or len == 0)) return r;
        }
        return null;
    }

    /// The CID of a code.
    pub fn cid(m: *const CMap, code: u32, len: usize) ?u32 {
        if (m.identity) return code;
        const r = m.find(code, len) orelse return null;
        return r.base +% (code - r.lo);
    }

    /// The Unicode of a code into `out`, or null.
    pub fn unicode(m: *const CMap, code: u32, len: usize, out: *[8]u21) ?[]const u21 {
        const r = m.find(code, len) orelse return null;
        const k = code - r.lo;
        if (r.each.len > 0) {
            if (k >= r.each.len) return null;
            const s = r.each[k];
            const n = @min(s.len, out.len);
            @memcpy(out[0..n], s[0..n]);
            return out[0..n];
        }
        if (r.dst.len == 0) return null;
        const n = @min(r.dst.len, out.len);
        @memcpy(out[0..n], r.dst[0..n]);
        // The last code point goes up with the code.
        const last: u64 = @as(u64, out[n - 1]) + k;
        if (last > 0x10FFFF) return null;
        out[n - 1] = @intCast(last);
        return out[0..n];
    }
};

fn value(b: []const u8) u32 {
    var v: u32 = 0;
    for (b[0..@min(b.len, 4)]) |c| v = v << 8 | c;
    return v;
}

/// UTF-16BE to code points; a lone surrogate is U+FFFD.
fn utf16(a: std.mem.Allocator, b: []const u8) ![]const u21 {
    var out: std.ArrayList(u21) = .empty;
    var i: usize = 0;
    while (i + 1 < b.len) : (i += 2) {
        const u: u21 = @as(u21, b[i]) << 8 | b[i + 1];
        if (u >= 0xD800 and u <= 0xDBFF and i + 3 < b.len) {
            const lo: u21 = @as(u21, b[i + 2]) << 8 | b[i + 3];
            if (lo >= 0xDC00 and lo <= 0xDFFF) {
                try out.append(a, 0x10000 + ((u - 0xD800) << 10) + (lo - 0xDC00));
                i += 2;
                continue;
            }
        }
        try out.append(a, if (u >= 0xD800 and u <= 0xDFFF) 0xFFFD else u);
    }
    // A string of one byte: the byte, as some files have it.
    if (b.len == 1) try out.append(a, b[0]);
    return out.items;
}

/// Reads a CMap. A damaged one gives the ranges read before the damage.
pub fn parse(a: std.mem.Allocator, data: []const u8) !CMap {
    var m: CMap = .{};
    var spaces: std.ArrayList(Space) = .empty;
    var ranges: std.ArrayList(Range) = .empty;
    var lx = lex.Lexer.init(a, data);
    lx.max_string = 1 << 16;
    // The last operands: the hex strings and numbers of a line.
    var ops: [3]lex.Token = undefined;
    var n_ops: usize = 0;
    var mode: enum { none, space, cidrange, cidchar, bfchar, bfrange } = .none;
    var last_name: []const u8 = "";
    while (true) {
        const tok = lx.next() catch break;
        switch (tok) {
            .eof => break,
            .keyword => |k| {
                if (std.mem.eql(u8, k, "begincodespacerange")) {
                    mode = .space;
                } else if (std.mem.eql(u8, k, "begincidrange")) {
                    mode = .cidrange;
                } else if (std.mem.eql(u8, k, "begincidchar")) {
                    mode = .cidchar;
                } else if (std.mem.eql(u8, k, "beginbfchar")) {
                    mode = .bfchar;
                } else if (std.mem.eql(u8, k, "beginbfrange")) {
                    mode = .bfrange;
                } else if (std.mem.startsWith(u8, k, "end")) {
                    mode = .none;
                } else if (std.mem.eql(u8, k, "usecmap")) {
                    if (std.mem.startsWith(u8, last_name, "Identity-")) {
                        m.identity = true;
                        m.vertical = std.mem.endsWith(u8, last_name, "-V");
                    }
                }
                n_ops = 0;
            },
            .name => |n| {
                last_name = n;
                n_ops = 0;
            },
            .array_open => {
                // `bfrange lo hi [d0 d1 ...]`.
                var each: std.ArrayList([]const u21) = .empty;
                while (true) {
                    const nt = lx.next() catch break;
                    switch (nt) {
                        .string => |s| try each.append(a, try utf16(a, s)),
                        .array_close, .eof => break,
                        else => {},
                    }
                    if (each.items.len > 65536) break;
                }
                if (mode == .bfrange and n_ops == 2 and ops[0] == .string and ops[1] == .string) {
                    const lo = ops[0].string;
                    const hi = ops[1].string;
                    if (ranges.items.len < max_ranges and lo.len >= 1 and lo.len <= 4 and value(lo) <= value(hi)) {
                        try ranges.append(a, .{ .lo = value(lo), .hi = value(hi), .len = @intCast(lo.len), .each = each.items });
                    }
                }
                n_ops = 0;
            },
            .string, .int => {
                if (mode == .none) continue;
                ops[n_ops] = tok;
                n_ops += 1;
                const need: usize = switch (mode) {
                    .space, .cidchar, .bfchar => 2,
                    else => 3,
                };
                if (n_ops < need) continue;
                n_ops = 0;
                if (ops[0] != .string) continue;
                const lo = ops[0].string;
                if (lo.len == 0 or lo.len > 4) continue;
                if (ranges.items.len >= max_ranges or spaces.items.len >= 64) continue;
                const len: u8 = @intCast(lo.len);
                switch (mode) {
                    .space => if (ops[1] == .string) try spaces.append(a, .{ .lo = value(lo), .hi = value(ops[1].string), .len = len }),
                    .cidchar => if (ops[1] == .int and ops[1].int >= 0) try ranges.append(a, .{ .lo = value(lo), .hi = value(lo), .len = len, .base = @intCast(@min(ops[1].int, std.math.maxInt(u32))) }),
                    .cidrange => if (ops[1] == .string and ops[2] == .int and ops[2].int >= 0 and value(lo) <= value(ops[1].string)) {
                        try ranges.append(a, .{ .lo = value(lo), .hi = value(ops[1].string), .len = len, .base = @intCast(@min(ops[2].int, std.math.maxInt(u32))) });
                    },
                    .bfchar => if (ops[1] == .string) try ranges.append(a, .{ .lo = value(lo), .hi = value(lo), .len = len, .dst = try utf16(a, ops[1].string) }),
                    .bfrange => if (ops[1] == .string and ops[2] == .string and value(lo) <= value(ops[1].string)) {
                        try ranges.append(a, .{ .lo = value(lo), .hi = value(ops[1].string), .len = len, .dst = try utf16(a, ops[2].string) });
                    },
                    .none => {},
                }
            },
            else => n_ops = 0,
        }
    }
    std.sort.pdq(Range, ranges.items, {}, struct {
        fn lt(_: void, x: Range, y: Range) bool {
            return x.lo < y.lo;
        }
    }.lt);
    m.spaces = spaces.items;
    m.ranges = ranges.items;
    return m;
}

const t = std.testing;

test "a ToUnicode CMap: bfchar, bfrange with a string and with an array" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const m = try parse(arena.allocator(),
        \\/CIDInit /ProcSet findresource begin 12 dict begin begincmap
        \\1 begincodespacerange <0000> <FFFF> endcodespacerange
        \\2 beginbfchar <0003> <0020> <0011> <00660069> endbfchar
        \\2 beginbfrange <0024> <0026> <0041> <0030> <0031> [<00E9> <D83DDE00>] endbfrange
        \\endcmap CMapName currentdict /CMap defineresource pop end end
    );
    var buf: [8]u21 = undefined;
    try t.expectEqualSlices(u21, &.{0x20}, m.unicode(3, 2, &buf).?);
    try t.expectEqualSlices(u21, &.{ 'f', 'i' }, m.unicode(0x11, 2, &buf).?);
    try t.expectEqualSlices(u21, &.{'C'}, m.unicode(0x26, 2, &buf).?);
    try t.expectEqualSlices(u21, &.{0x1F600}, m.unicode(0x31, 2, &buf).?);
    try t.expect(m.unicode(0x27, 2, &buf) == null);
    const c = m.next("\x00\x24rest");
    try t.expectEqual(@as(u32, 0x24), c.code);
    try t.expectEqual(2, c.len);
}

test "an encoding CMap with one-byte and two-byte codes" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const m = try parse(arena.allocator(),
        \\2 begincodespacerange <00> <80> <8140> <FEFE> endcodespacerange
        \\1 begincidrange <20> <7E> 1 endcidrange
        \\1 begincidrange <8140> <817E> 633 endcidrange
        \\1 begincidchar <8180> 9000 endcidchar
    );
    const a = m.next("A");
    try t.expectEqual(1, a.len);
    try t.expectEqual(@as(?u32, 34), m.cid(a.code, a.len));
    const k = m.next("\x81\x41");
    try t.expectEqual(2, k.len);
    try t.expectEqual(@as(?u32, 634), m.cid(k.code, k.len));
    try t.expectEqual(@as(?u32, 9000), m.cid(0x8180, 2));
}

test "a damaged CMap reads what it can" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    for ([_][]const u8{ "", "beginbfrange <00> [", "beginbfchar <0001>", "begincodespacerange <> <>", "beginbfrange <FFFF> <0000> <0041>", "beginbfrange <00> <FF> <FFFFFFFF> endbfrange" }) |src| {
        const m = try parse(arena.allocator(), src);
        var buf: [8]u21 = undefined;
        _ = m.unicode(0xFF, 1, &buf);
        _ = m.next("\xff\xff");
    }
}
