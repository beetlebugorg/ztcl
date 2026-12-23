//! The subset of a font for a PDF: the glyphs of a page set,
//! with their glyph numbers kept, so the PDF uses the identity map from
//! CID to glyph. The glyphs that the document does not use are empty.
//!
//! The closure adds the components of each composite glyph, to a depth
//! of 8. The output has the tables head, hhea, maxp, hmtx, loca, glyf,
//! and the hint tables cvt, fpgm, and prep when the font has them
//! (the section "Embedded font programs" of ISO 32000-2 names these tables).
//! The glyph count ends after the last glyph in use. The loca table
//! has the long form, and each table has its checksum.
//!
//! A font with CFF outlines gives its CFF program with no tables around it
//! (src/pdf/cff_subset.zig).
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const ttf = @import("ttf.zig");
const cff_subset = @import("pdf").cff_subset;

const be16 = ttf.be16;
pub const Work = @import("pdf").cff.Work;
pub const Broken = cff_subset.Broken;

const keep_tables = [_]*const [4]u8{ "cvt ", "fpgm", "glyf", "head", "hhea", "hmtx", "loca", "maxp", "prep" };

/// Adds the components of composite glyphs to `used`.
fn closure(face: *const ttf.Face, used: []bool) void {
    var depth: usize = 0;
    var changed = true;
    while (changed and depth < 8) : (depth += 1) {
        changed = false;
        for (used, 0..) |u, g| {
            if (!u) continue;
            const d = face.glyphData(@intCast(g)) catch continue;
            if (d.len < 10) continue;
            const contours: i16 = @bitCast(be16(d, 0) catch continue);
            if (contours >= 0) continue;
            var at: usize = 10;
            var n: usize = 0;
            while (n < 64) : (n += 1) {
                const flags = be16(d, at) catch break;
                const comp = be16(d, at + 2) catch break;
                if (comp < used.len and !used[comp]) {
                    used[comp] = true;
                    changed = true;
                }
                at += 4;
                at += if (flags & 0x0001 != 0) 4 else 2;
                if (flags & 0x0008 != 0) at += 2 else if (flags & 0x0040 != 0) at += 4 else if (flags & 0x0080 != 0) at += 8;
                if (flags & 0x0020 == 0) break;
            }
        }
    }
}

/// The font program with only the glyphs of `used_in` (glyph 0 is always
/// in). `name` is the name in a CFF program, and `work` pays for the
/// work on it. `broken` gets the first glyph of the set that a check for PDF/A finds. The
/// caller frees the result.
pub fn subset(gpa: std.mem.Allocator, face: *const ttf.Face, name: []const u8, used_in: []const bool, work: *Work, broken: ?*?Broken) cff_subset.Error![]u8 {
    if (broken) |b| b.* = null;
    if (face.isCff()) {
        const b = broken orelse return cff_subset.subset(gpa, face.cff, name, used_in, work, null);
        const advances = try gpa.alloc(u16, used_in.len);
        defer gpa.free(advances);
        for (advances, 0..) |*x, g| x.* = face.advance(@intCast(g));
        var check: cff_subset.Check = .{ .advances = advances };
        defer b.* = check.broken;
        return cff_subset.subset(gpa, face.cff, name, used_in, work, &check);
    }
    // The widths of a TrueType font are those of `hmtx` only.
    if (broken) |b| for (used_in, 0..) |u, g| if (u) {
        const o = face.outline(gpa, @intCast(g)) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.BadFont => {
                b.* = .{ .gid = @intCast(g), .width = null };
                break;
            },
        };
        defer o.deinit(gpa);
        if (!work.pay(16 + o.points.len)) return if (work.stopped == .units) error.TooMuchWork else error.BadFont;
    };
    const data = face.data;
    const used = try gpa.alloc(bool, face.glyph_count);
    defer gpa.free(used);
    @memset(used, false);
    for (used_in, 0..) |u, i| if (u and i < used.len) {
        used[i] = true;
    };
    if (used.len > 0) used[0] = true;
    closure(face, used);
    var last: usize = 0;
    for (used, 0..) |u, i| if (u) {
        last = i;
    };
    const count = last + 1;

    var glyf: std.ArrayList(u8) = .empty;
    defer glyf.deinit(gpa);
    var loca: std.ArrayList(u8) = .empty;
    defer loca.deinit(gpa);
    for (0..count) |g| {
        try appendBe32(gpa, &loca, @intCast(glyf.items.len));
        if (!used[g]) continue;
        const d = face.glyphData(@intCast(g)) catch continue;
        try glyf.appendSlice(gpa, d);
        while (glyf.items.len % 4 != 0) try glyf.append(gpa, 0);
    }
    try appendBe32(gpa, &loca, @intCast(glyf.items.len));

    const nh: usize = @min(face.num_hmetrics, count);
    var hmtx: std.ArrayList(u8) = .empty;
    defer hmtx.deinit(gpa);
    try hmtx.appendSlice(gpa, face.hmtx[0 .. nh * 4]);
    // The glyphs after the long metrics have only a left side bearing.
    for (nh..count) |g| {
        const off = @as(usize, face.num_hmetrics) * 4 + (g - face.num_hmetrics) * 2;
        if (off + 2 <= face.hmtx.len) try hmtx.appendSlice(gpa, face.hmtx[off .. off + 2]) else try hmtx.appendSlice(gpa, &.{ 0, 0 });
    }

    const Table = struct { tag: *const [4]u8, bytes: []u8 };
    var tables: std.ArrayList(Table) = .empty;
    defer {
        for (tables.items) |t| gpa.free(t.bytes);
        tables.deinit(gpa);
    }
    for (keep_tables) |tag| {
        const bytes: []u8 = if (std.mem.eql(u8, tag, "glyf"))
            try gpa.dupe(u8, glyf.items)
        else if (std.mem.eql(u8, tag, "loca"))
            try gpa.dupe(u8, loca.items)
        else if (std.mem.eql(u8, tag, "hmtx"))
            try gpa.dupe(u8, hmtx.items)
        else blk: {
            const src = (ttf.Face.table(data, tag) catch null) orelse continue;
            const copy = try gpa.dupe(u8, src);
            if (std.mem.eql(u8, tag, "head") and copy.len >= 54) {
                @memset(copy[8..12], 0); // checkSumAdjustment
                copy[50] = 0;
                copy[51] = 1; // the long form of loca
            } else if (std.mem.eql(u8, tag, "maxp") and copy.len >= 6) {
                std.mem.writeInt(u16, copy[4..6], @intCast(count), .big);
            } else if (std.mem.eql(u8, tag, "hhea") and copy.len >= 36) {
                std.mem.writeInt(u16, copy[34..36], @intCast(nh), .big);
            }
            break :blk copy;
        };
        try tables.append(gpa, .{ .tag = tag, .bytes = bytes });
    }

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    const n: u16 = @intCast(tables.items.len);
    var pow: u16 = 1;
    var log: u16 = 0;
    while (pow * 2 <= n) : (log += 1) pow *= 2;
    try appendBe32(gpa, &out, 0x00010000);
    try appendBe16(gpa, &out, n);
    try appendBe16(gpa, &out, pow * 16);
    try appendBe16(gpa, &out, log);
    try appendBe16(gpa, &out, n * 16 - pow * 16);
    var off: usize = 12 + @as(usize, n) * 16;
    for (tables.items) |t| {
        try out.appendSlice(gpa, t.tag);
        try appendBe32(gpa, &out, checksum(t.bytes));
        try appendBe32(gpa, &out, @intCast(off));
        try appendBe32(gpa, &out, @intCast(t.bytes.len));
        off += (t.bytes.len + 3) & ~@as(usize, 3);
    }
    for (tables.items) |t| {
        try out.appendSlice(gpa, t.bytes);
        while (out.items.len % 4 != 0) try out.append(gpa, 0);
    }
    return out.toOwnedSlice(gpa);
}

fn checksum(b: []const u8) u32 {
    var sum: u32 = 0;
    var i: usize = 0;
    while (i < b.len) : (i += 4) {
        var w: [4]u8 = .{ 0, 0, 0, 0 };
        const n = @min(4, b.len - i);
        @memcpy(w[0..n], b[i .. i + n]);
        sum +%= std.mem.readInt(u32, &w, .big);
    }
    return sum;
}

fn appendBe16(gpa: std.mem.Allocator, l: *std.ArrayList(u8), v: u16) !void {
    var b: [2]u8 = undefined;
    std.mem.writeInt(u16, &b, v, .big);
    try l.appendSlice(gpa, &b);
}

fn appendBe32(gpa: std.mem.Allocator, l: *std.ArrayList(u8), v: u32) !void {
    var b: [4]u8 = undefined;
    std.mem.writeInt(u32, &b, v, .big);
    try l.appendSlice(gpa, &b);
}

// ---- tests ----

const testing = std.testing;

/// Two fonts of the same glyphs with CFF outlines, made for these tests
/// with the FontBuilder of fontTools: .notdef, space, A, acute, Aacute, f,
/// i, f_i, and a. They have local and global subroutines. The first has
/// `liga`, `kern`, and glyph names, and its Aacute is an `endchar` with
/// four numbers. The second has CIDs that are not the glyph numbers, and
/// two groups with their own subroutines: its Aacute is the A of the
/// second group.
const test_fonts = [_][]const u8{ @embedFile("data/cff-test.otf"), @embedFile("data/cff-cid-test.otf") };

fn expectOutline(want: ttf.Outline, got: ttf.Outline) !void {
    try testing.expectEqual(want.cubic, got.cubic);
    try testing.expectEqualSlices(u16, want.contour_ends, got.contour_ends);
    try testing.expectEqualSlices(ttf.Point, want.points, got.points);
}

test "ttf: the outlines, the advances, and the glyphs of a font with CFF outlines (#1561)" {
    const gpa = testing.allocator;
    const P = ttf.Point;
    for (test_fonts, [_]f32{ 700, 500 }) |data, top| {
        const face = try ttf.Face.init(data);
        try testing.expect(face.isCff());
        const accented = face.glyphIndex(0xc1);
        try testing.expectEqual(@as(u16, 4), accented);
        try testing.expectEqual(@as(u16, 600), face.advance(accented));
        const o = try face.outline(gpa, accented);
        defer o.deinit(gpa);
        const triangles = [_]P{
            .{ .x = 0, .y = 0, .on_curve = true },     .{ .x = 300, .y = top, .on_curve = true }, .{ .x = 600, .y = 0, .on_curve = true },
            .{ .x = 200, .y = 100, .on_curve = true }, .{ .x = 300, .y = 400, .on_curve = true }, .{ .x = 400, .y = 100, .on_curve = true },
        };
        const accent = [_]P{ .{ .x = 250, .y = 800, .on_curve = true }, .{ .x = 300, .y = 900, .on_curve = false }, .{ .x = 340, .y = 880, .on_curve = false }, .{ .x = 270, .y = 800, .on_curve = true } };
        const named = top == 700;
        try expectOutline(.{ .points = if (named) &(triangles ++ accent) else &triangles, .contour_ends = if (named) &.{ 2, 5, 9 } else &.{ 2, 5 }, .cubic = true }, o);
        const empty = try face.outline(gpa, face.glyphIndex(' '));
        defer empty.deinit(gpa);
        try testing.expectEqual(@as(usize, 0), empty.points.len);
        try testing.expectError(error.BadFont, face.outline(gpa, 9));
    }
}

test "subset: a CFF subset has the outlines of the set, with the glyph number as the CID (#1561)" {
    const gpa = testing.allocator;
    const cff = @import("pdf").cff;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    for (test_fonts) |data| {
        const face = try ttf.Face.init(data);
        const used = [_]bool{ false, false, true, false, true, false, true, false, false };
        var units: u64 = 1000;
        var work: Work = .{ .units = &units };
        const prog = try subset(a, &face, "ABCDEF+T", &used, &work, null);
        // The work counts, and a limit of fewer units is an error that
        // takes each unit.
        units = 1000 - units;
        try testing.expect(units > 2 and units < 10);
        units -= 1;
        work = .{ .units = &units };
        try testing.expectError(error.TooMuchWork, subset(a, &face, "T", &used, &work, null));
        try testing.expectEqual(@as(u64, 0), units);
        work = .{ .left = 100 };
        try testing.expectError(error.BadFont, subset(a, &face, "T", &used, &work, null));
        const f = cff.Font.init(a, prog).?;
        try testing.expect(f.cid);
        try testing.expectEqual(@as(u32, 7), f.charstrings.count);
        for (0..7) |g| {
            try testing.expectEqual(@as(?u32, @intCast(g)), f.gidOfCid(@intCast(g)));
            var small = face;
            small.cff = prog;
            small.glyph_count = 7;
            const got = try small.outline(a, @intCast(g));
            const want = try face.outline(a, @intCast(g));
            if (g == 0 or used[g]) try expectOutline(want, got) else try testing.expectEqual(@as(usize, 0), got.points.len);
        }
        // The second local subroutine of `f` and `i` has no caller in the
        // set, and the third has one.
        try testing.expectEqualSlices(u8, &.{11}, try f.fd_private[0].subrs.get(1));
        try testing.expectEqualSlices(u8, &.{11}, try f.gsubrs.get(1));
        try testing.expect((try f.gsubrs.get(0)).len > 1);
        try testing.expect(prog.len < face.cff.len);
        // A subset of the subset is the same program.
        work = .{};
        try testing.expectEqualSlices(u8, prog, try cff_subset.subset(a, prog, "ABCDEF+T", used[0..7], &work, null));
    }
}

test "subset: the check for PDF/A finds a damaged glyph and a width that is not the advance (#1560)" {
    const gpa = testing.allocator;
    const data = try gpa.dupe(u8, test_fonts[0]);
    defer gpa.free(data);
    const face = try ttf.Face.init(data);
    const used = [_]bool{ false, false, true, false, true, true, true, true, true };
    const find = struct {
        fn f(fc: *const ttf.Face, u: []const bool) !?Broken {
            var work: Work = .{};
            var b: ?Broken = null;
            testing.allocator.free(try subset(testing.allocator, fc, "T", u, &work, &b));
            return b;
        }
    }.f;
    try testing.expectEqual(@as(?Broken, null), try find(&face, &used));
    // One unit is in the tolerance, and two are not.
    const metrics = @constCast(face.hmtx);
    metrics[4 * 5 + 1] += 1;
    try testing.expectEqual(@as(?Broken, null), try find(&face, &used));
    metrics[4 * 5 + 1] += 1;
    try testing.expectEqual(@as(?Broken, .{ .gid = 5, .width = 300 }), try find(&face, &used));
    // The f calls a subroutine that the font does not have. The glyph
    // counts only when the text shows it.
    const font = @import("pdf").cff.Font;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const cs = @constCast(try font.init(arena.allocator(), face.cff).?.charstrings.get(5));
    cs[cs.len - 3] = 246;
    try testing.expectEqual(@as(?Broken, .{ .gid = 5, .width = null }), try find(&face, &used));
    try testing.expectEqual(@as(?Broken, null), try find(&face, used[0..5]));
}

test "a changed byte of a font with CFF outlines gives an error or a subset, and no crash (#1561)" {
    const gpa = testing.allocator;
    var prng = std.Random.DefaultPrng.init(1561);
    const r = prng.random();
    for (test_fonts) |data| {
        const buf = try gpa.dupe(u8, data);
        defer gpa.free(buf);
        const table = (try ttf.Face.table(data, "CFF ")).?;
        const cff_at = @intFromPtr(table.ptr) - @intFromPtr(data.ptr);
        var good: usize = 0;
        for (0..6000) |round| {
            @memcpy(buf, data);
            for (0..r.intRangeAtMost(usize, 1, 4)) |_| {
                // Nine of ten changes are in the CFF table.
                const at = if (r.uintLessThan(u8, 10) > 0) cff_at + r.uintLessThan(usize, table.len) else r.uintLessThan(usize, buf.len);
                // The counts and the offsets at the ends of their ranges
                // find a sum that overflows, and a copied run gives an
                // operator in a new place.
                const words = [_]u32{ 0, 1, 0xffffffff, 0x7fffffff, 0x80000000, 0x3fffffff };
                const word = words[r.uintLessThan(usize, words.len)];
                switch (r.uintLessThan(u8, 5)) {
                    0 => buf[at] = r.int(u8),
                    1 => buf[at] = "\x00\x01\x04\x0a\x0c\x0e\x13\x1c\x1d\x1e\x20\xff"[r.uintLessThan(usize, 12)],
                    2 => if (at + 2 <= buf.len) std.mem.writeInt(u16, buf[at..][0..2], @truncate(word), .big),
                    3 => if (at + 4 <= buf.len) std.mem.writeInt(u32, buf[at..][0..4], word, .big),
                    else => {
                        const from = cff_at + r.uintLessThan(usize, table.len);
                        const n = @min(r.uintLessThan(usize, 24), buf.len - at, data.len - from);
                        @memcpy(buf[at..][0..n], data[from..][0..n]);
                    },
                }
            }
            const face = ttf.Face.init(if (round % 8 == 0) buf[0..r.uintLessThan(usize, buf.len)] else buf) catch continue;
            for (0..@min(face.glyph_count, 16)) |g| {
                const o = face.outline(gpa, @intCast(g)) catch continue;
                o.deinit(gpa);
            }
            var used: [16]bool = undefined;
            for (&used) |*u| u.* = r.boolean();
            var work: Work = .{};
            var broken: ?Broken = null;
            const prog = subset(gpa, &face, "T", used[0..@min(face.glyph_count, 16)], &work, &broken) catch continue;
            gpa.free(prog);
            good += 1;
        }
        try testing.expect(good > 1000);
    }
}
