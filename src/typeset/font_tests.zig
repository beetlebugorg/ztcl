//! Tests of the font readers (ttf.zig and font.zig) with fonts of made-up
//! tables. A count or an offset of the file can put a record past its
//! table. Such a record gives no glyph, no kerning, or no ligature, the
//! same on each target. On a 32-bit target, the sum for the place of the
//! record does not fit in a usize, so a build with the safety checks
//! stopped there (ztcl#1561). Each test reads a good table first, which
//! shows that the damaged table reaches the same code.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const ttf = @import("ttf.zig");
const Font = @import("font.zig").Font;
const testing = std.testing;

const Table = struct { tag: *const [4]u8, data: []const u8 };

/// A font file of four glyphs with no outlines: the tables that a face
/// needs, the cmap table `cmap`, and the tables of `more`. The caller
/// frees the file.
fn makeFont(gpa: std.mem.Allocator, cmap: []const u8, more: []const Table) ![]u8 {
    var head: [54]u8 = @splat(0);
    head[18..20].* = .{ 0x03, 0xe8 }; // 1,000 units for each em
    var hhea: [36]u8 = @splat(0);
    hhea[35] = 1; // one advance in hmtx
    const maxp = [_]u8{ 0, 1, 0, 0, 0, 4 }; // four glyphs
    const hmtx = [_]u8{ 0x01, 0xf4, 0, 0 }; // an advance of 500
    const loca: [10]u8 = @splat(0); // five short offsets: each glyph is empty
    const base = [_]Table{
        .{ .tag = "head", .data = &head },
        .{ .tag = "hhea", .data = &hhea },
        .{ .tag = "maxp", .data = &maxp },
        .{ .tag = "hmtx", .data = &hmtx },
        .{ .tag = "loca", .data = &loca },
        .{ .tag = "glyf", .data = "" },
        .{ .tag = "cmap", .data = cmap },
    };
    const count = base.len + more.len;
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.appendSlice(gpa, &[_]u8{ 0, 1, 0, 0, 0, @intCast(count), 0, 0, 0, 0, 0, 0 });
    var at: usize = 12 + count * 16;
    for ([_][]const Table{ &base, more }) |list| {
        for (list) |t| {
            var rec: [16]u8 = @splat(0);
            rec[0..4].* = t.tag.*;
            std.mem.writeInt(u32, rec[8..12], @intCast(at), .big);
            std.mem.writeInt(u32, rec[12..16], @intCast(t.data.len), .big);
            try out.appendSlice(gpa, &rec);
            at += t.data.len;
        }
    }
    for ([_][]const Table{ &base, more }) |list| {
        for (list) |t| try out.appendSlice(gpa, t.data);
    }
    return out.toOwnedSlice(gpa);
}

/// A cmap table with one subtable of format 12. Its one group gives `A`,
/// `B`, and `C` the glyphs 1, 2, and 3. `count` is the count of groups
/// that the table states.
fn cmap12(count: u32) [40]u8 {
    var t = [_]u8{ 0, 0, 0, 1 } ++ // version 0, one subtable
        [_]u8{ 0, 3, 0, 10, 0, 0, 0, 12 } ++ // for Windows and all of Unicode, at byte 12
        [_]u8{ 0, 12, 0, 0, 0, 0, 0, 28, 0, 0, 0, 0 } ++ // format 12, 28 bytes, no language
        [_]u8{ 0, 0, 0, 0 } ++ // the count of groups
        [_]u8{ 0, 0, 0, 'A', 0, 0, 0, 'C', 0, 0, 0, 1 }; // the group: A to C, from glyph 1
    std.mem.writeInt(u32, t[24..28], count, .big);
    return t;
}

/// The byte of a GPOS or GSUB table where the subtable of `layoutStart`
/// starts.
const subtable_at = 56;

/// The start of a GPOS or GSUB table: the script DFLT with the feature
/// `tag`, which has one lookup of the type `kind` with one subtable. The
/// subtable follows.
fn layoutStart(tag: *const [4]u8, kind: u8) [subtable_at]u8 {
    return [_]u8{ 0, 1, 0, 0, 0, 10, 0, 30, 0, 44 } ++ // version 1.0, and the lists of the scripts, the features, and the lookups
        [_]u8{ 0, 1 } ++ "DFLT".* ++ [_]u8{ 0, 8 } ++ // one script, with its table at 8
        [_]u8{ 0, 4, 0, 0 } ++ // the default language system at 4, and no other
        [_]u8{ 0, 0, 0xff, 0xff, 0, 1, 0, 0 } ++ // no required feature, and one feature: 0
        [_]u8{ 0, 1 } ++ tag.* ++ [_]u8{ 0, 8 } ++ // one feature, with its table at 8
        [_]u8{ 0, 0, 0, 1, 0, 0 } ++ // one lookup: 0
        [_]u8{ 0, 1, 0, 4 } ++ // one lookup, with its table at 4
        [_]u8{ 0, kind, 0, 0, 0, 1, 0, 8 }; // the type, no flag, and one subtable at 8
}

/// An extension subtable: the type of the subtable that it stands for,
/// and the offset of that subtable from this one.
fn extension(kind: u8, off: u32) [8]u8 {
    var t = [_]u8{ 0, 1, 0, kind, 0, 0, 0, 0 };
    std.mem.writeInt(u32, t[4..8], off, .big);
    return t;
}

/// A GPOS pair subtable of format 2. The first glyph of its pair is
/// glyph 1 with the class `c1` of `n1` classes. The second is glyph 2
/// with the class `c2` of `n2` classes. `fmt1` is the format of the
/// value of the first glyph. The table has the records of two classes
/// each way with an x advance alone: the last record is 70 units less.
fn classPairs(fmt1: u16, n1: u16, n2: u16, c1: u16, c2: u16) [46]u8 {
    var t = [_]u8{ 0, 2, 0, 24 } ++ // format 2, and the coverage at 24
        [_]u8{ 0, 0, 0, 0 } ++ // the format of each value: the second glyph has none
        [_]u8{ 0, 30, 0, 38 } ++ // the classes of the first glyph at 30, and of the second at 38
        [_]u8{ 0, 0, 0, 0 } ++ // the count of the classes each way
        [_]u8{ 0, 0, 0, 0, 0, 0, 0xff, 0xba } ++ // the records
        [_]u8{ 0, 1, 0, 1, 0, 1 } ++ // the coverage: glyph 1
        [_]u8{ 0, 1, 0, 1, 0, 1, 0, 0 } ++ // format 1, from glyph 1, one class value
        [_]u8{ 0, 1, 0, 2, 0, 1, 0, 0 }; // format 1, from glyph 2, one class value
    std.mem.writeInt(u16, t[4..6], fmt1, .big);
    std.mem.writeInt(u16, t[12..14], n1, .big);
    std.mem.writeInt(u16, t[14..16], n2, .big);
    std.mem.writeInt(u16, t[36..38], c1, .big);
    std.mem.writeInt(u16, t[44..46], c2, .big);
    return t;
}

/// A font with the cmap of three letters and the table `tag`, which has
/// the bytes of `parts` one after the other. The caller frees the file.
fn fontWith(gpa: std.mem.Allocator, tag: *const [4]u8, parts: []const []const u8) ![]u8 {
    const table = try std.mem.concat(gpa, u8, parts);
    defer gpa.free(table);
    return makeFont(gpa, &cmap12(1), &.{.{ .tag = tag, .data = table }});
}

/// The kerning of the glyphs 1 and 2 in a font with the GPOS table of `parts`.
fn kerningOf(parts: []const []const u8) !i16 {
    const data = try fontWith(testing.allocator, "GPOS", parts);
    defer testing.allocator.free(data);
    return (try ttf.Face.init(data)).kerning(1, 2);
}

test "font: a count of groups past a cmap table of format 12 gives no glyph" {
    const gpa = testing.allocator;
    {
        const data = try makeFont(gpa, &cmap12(1), &.{});
        defer gpa.free(data);
        const face = try ttf.Face.init(data);
        try testing.expectEqual(12, face.cmap_format);
        try testing.expectEqual(1, face.glyphIndex('A'));
        try testing.expectEqual(3, face.glyphIndex('C'));
        try testing.expectEqual(0, face.glyphIndex('D'));
    }
    // The search starts at the group in the middle. With a count of 2, it
    // is the group after the table. With 715,827,878, its place is
    // 0xfffffff4, near the end of 32 bits. With 715,827,880, its place is
    // 2^32, and with the largest count it is far past that.
    for ([_]u32{ 2, 715_827_878, 715_827_880, 0xffffffff }) |count| {
        const data = try makeFont(gpa, &cmap12(count), &.{});
        defer gpa.free(data);
        const face = try ttf.Face.init(data);
        for ([_]u21{ 0, 'A', 'C', 0x10ffff }) |cp| try testing.expectEqual(0, face.glyphIndex(cp));
    }
}

test "font: an extension offset of GPOS past the table gives no kerning" {
    const start = layoutStart("kern", 9);
    const pairs = [_]u8{ 0, 1, 0, 12 } ++ // format 1, and the coverage at 12
        [_]u8{ 0, 4, 0, 0 } ++ // the first glyph has an x advance, and the second has no value
        [_]u8{ 0, 1, 0, 18 } ++ // one pair set at 18
        [_]u8{ 0, 1, 0, 1, 0, 1 } ++ // the coverage: glyph 1
        [_]u8{ 0, 1, 0, 2, 0xff, 0xce }; // one pair: glyph 2, 50 units less
    try testing.expectEqual(-50, try kerningOf(&.{ &start, &extension(2, 8), &pairs }));
    // The sum of the place of the extension subtable and its offset: the
    // last place of 32 bits, 2^32, and far past that.
    for ([_]u32{ 0xffffffff - subtable_at, 0xffffffff - subtable_at + 1, 0xffffffff }) |off| {
        try testing.expectEqual(0, try kerningOf(&.{ &start, &extension(2, off), &pairs }));
    }
}

test "font: the classes of a GPOS pair past the table give no kerning" {
    const start = layoutStart("kern", 2);
    // Two classes each way: the pair has the last record.
    try testing.expectEqual(-70, try kerningOf(&.{ &start, &classPairs(4, 2, 2, 1, 1) }));
    // 65,535 classes each way, and the pair has the last record: its
    // place is near 8 GiB.
    try testing.expectEqual(0, try kerningOf(&.{ &start, &classPairs(4, 0xffff, 0xffff, 0xfffe, 0xfffe) }));
}

test "font: a GPOS value at the last bytes of 32 bits gives no kerning" {
    // The value format 7 has 6 bytes, and the x advance is 4 bytes after
    // its start. The record of the classes 10,922 and 54,600 starts at
    // 0xfffffffc, so the place of the x advance is 2^32.
    comptime std.debug.assert(subtable_at + 16 + (10_922 * 65_535 + 54_600) * 6 == 0xfffffffc);
    try testing.expectEqual(0, try kerningOf(&.{ &layoutStart("kern", 2), &classPairs(7, 0xffff, 0xffff, 10_922, 54_600) }));
}

test "font: an extension offset of GSUB past the table gives no ligature" {
    const gpa = testing.allocator;
    const start = layoutStart("liga", 7);
    const ligature = [_]u8{ 0, 1, 0, 8 } ++ // format 1, and the coverage at 8
        [_]u8{ 0, 1, 0, 14 } ++ // one ligature set at 14
        [_]u8{ 0, 1, 0, 1, 0, 1 } ++ // the coverage: glyph 1
        [_]u8{ 0, 1, 0, 4 } ++ // one ligature at 4
        [_]u8{ 0, 3, 0, 2, 0, 2 }; // glyph 3 for two glyphs: the second is glyph 2
    {
        const data = try fontWith(gpa, "GSUB", &.{ &start, &extension(4, 8), &ligature });
        defer gpa.free(data);
        const font = try Font.init(data);
        const glyphs = try font.shape(gpa, "AB", true);
        defer gpa.free(glyphs);
        try testing.expectEqual(1, glyphs.len);
        try testing.expectEqual(3, glyphs[0].id);
    }
    // The same three sums as for GPOS.
    for ([_]u32{ 0xffffffff - subtable_at, 0xffffffff - subtable_at + 1, 0xffffffff }) |off| {
        const data = try fontWith(gpa, "GSUB", &.{ &start, &extension(4, off), &ligature });
        defer gpa.free(data);
        const font = try Font.init(data);
        try testing.expectEqual(0, font.liga_count);
        const glyphs = try font.shape(gpa, "AB", true);
        defer gpa.free(glyphs);
        try testing.expectEqual(2, glyphs.len);
        try testing.expectEqual(1, glyphs[0].id);
        try testing.expectEqual(2, glyphs[1].id);
    }
}
