//! The subset of a CFF font for a PDF: a `CIDFontType0C` program of the
//! glyphs of a page set, with their glyph numbers kept. The CID of a
//! glyph is its number, so the PDF uses the encoding Identity-H.
//!
//! The output always has CIDs (TN 5176, section 18), also for a font of
//! glyph names, since a composite font of PDF selects by CID:
//!
//!     header, names, top DICT, strings, global subroutines,
//!     charset, FDSelect, charstrings, font DICTs,
//!     then each private DICT with its local subroutines
//!
//! The charstrings and the private DICTs are those of the font, byte for
//! byte, with their hints. A run of each glyph finds the subroutines that
//! it calls. A subroutine that no glyph calls becomes one `return`, and a
//! glyph that is not in the set one `endchar`, so the numbers of the
//! subroutines and the glyphs stay. The glyph count ends after the last
//! glyph of the set.
//!
//! An accented glyph of `endchar` with four numbers selects its parts by
//! name, and a font with CIDs has no names. The writer gives such a glyph
//! a new charstring with the moves, the lines, and the curves of its
//! outline, and no hints. A glyph with a damaged charstring is empty.
//!
//! The offsets of an INDEX of a damaged font can give the same bytes to
//! many items, and an accented glyph gets a copy of the outlines of its
//! parts. The output and the new charstrings have a limit for all glyphs
//! together for this reason. The operators of all glyphs count too, and
//! the caller gives their limit.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const cff = @import("cff.zig");
const Pen = @import("pen.zig").Pen;

const Allocator = std.mem.Allocator;
pub const Error = error{ OutOfMemory, BadFont, TooMuchWork };

/// The most operators in the charstrings of all glyphs of a subset. The
/// 65,535 glyphs of the largest font have 2,048 each.
pub const max_ops = 1 << 27;

/// A check of the glyphs of the set that the text shows, for PDF/A.
pub const Check = struct {
    /// The advance of each glyph in `hmtx`.
    advances: []const u16,
    broken: ?Broken = null,
};

/// The first glyph that is damaged, or whose width in the font program is
/// more than 1 unit from its advance.
pub const Broken = struct { gid: u16, width: ?f64 };

/// A font that is damaged gives `BadFont` for one glyph, and `TooLarge`
/// for the whole subset.
const Inner = error{ OutOfMemory, BadFont, TooLarge, TooMuchWork };

const Out = struct {
    a: Allocator,
    list: std.ArrayList(u8) = .empty,
    limit: usize,

    fn add(o: *Out, b: []const u8) Inner!void {
        if (b.len > o.limit - o.list.items.len) return error.TooLarge;
        try o.list.appendSlice(o.a, b);
    }

    fn byte(o: *Out, b: u8) Inner!void {
        try o.add(&.{b});
    }

    fn be16(o: *Out, v: u16) Inner!void {
        try o.add(&.{ @intCast(v >> 8), @truncate(v) });
    }

    /// A number of a DICT in the form of 5 bytes, so that the size of the
    /// DICT does not depend on the number.
    fn int5(o: *Out, v: usize) Inner!void {
        var b: [5]u8 = undefined;
        b[0] = 29;
        std.mem.writeInt(i32, b[1..5], std.math.cast(i32, v) orelse return error.BadFont, .big);
        try o.add(&b);
    }

    fn index(o: *Out, items: []const []const u8) Inner!void {
        return o.indexOf(Items{ .items = items });
    }

    /// An INDEX of the items of `src`, with no copy of them before.
    fn indexOf(o: *Out, src: anytype) Inner!void {
        const n = src.len();
        try o.be16(std.math.cast(u16, n) orelse return error.TooLarge);
        if (n == 0) return;
        const size = offsetSize(try total(src, o.limit));
        try o.byte(size);
        var at: u32 = 1;
        for (0..n + 1) |i| {
            var b: [4]u8 = undefined;
            std.mem.writeInt(u32, &b, at, .big);
            try o.add(b[4 - size ..]);
            if (i < n) at += @intCast((try src.get(i)).len);
        }
        for (0..n) |i| try o.add(try src.get(i));
    }
};

const Items = struct {
    items: []const []const u8,

    fn len(x: Items) usize {
        return x.items.len;
    }

    fn get(x: Items, i: usize) error{BadFont}![]const u8 {
        return x.items[i];
    }
};

/// The items of a subroutine INDEX, with a `return` for each one that is
/// not in `used`.
const Subrs = struct {
    index: cff.Index,
    used: []const bool,

    fn len(x: Subrs) usize {
        return x.used.len;
    }

    fn get(x: Subrs, i: usize) error{BadFont}![]const u8 {
        return if (x.used[i]) x.index.get(i) else &.{11};
    }
};

/// The last offset of an INDEX of the items: 1 and the sum of their
/// sizes. The sum stops at `limit`, so it does not overflow.
fn total(src: anytype, limit: usize) Inner!usize {
    var sum: usize = 1;
    for (0..src.len()) |i| {
        const n = (try src.get(i)).len;
        if (n > limit -| sum) return error.TooLarge;
        sum += n;
    }
    return sum;
}

fn offsetSize(last: usize) u8 {
    return if (last < 1 << 8) 1 else if (last < 1 << 16) 2 else if (last < 1 << 24) 3 else 4;
}

/// The size of the INDEX of the items.
fn indexLen(src: anytype, limit: usize) Inner!usize {
    if (src.len() == 0) return 2;
    const last = try total(src, limit);
    return 3 + (src.len() + 1) * offsetSize(last) + last - 1;
}

/// Copies the entries of a DICT whose operator is in `keep`, or, with
/// `drop`, each other entry.
fn copyEntries(o: *Out, dict: []const u8, ops: []const u16, what: enum { keep, drop }) Inner!void {
    var d: cff.Dict = .{ .data = dict };
    while (try d.next()) |op| {
        const listed = std.mem.indexOfScalar(u16, ops, op) != null;
        if (listed == (what == .keep)) try o.add(dict[d.start..d.pos]);
    }
}

/// A number of a charstring, in units of 1/65536.
fn number(o: *Out, v: i64) Inner!void {
    if (v & 0xffff == 0) {
        const i: i16 = std.math.cast(i16, v >> 16) orelse return error.BadFont;
        if (i >= -107 and i <= 107) return o.byte(@intCast(i + 139));
        try o.byte(28);
        return o.be16(@bitCast(i));
    }
    var b: [5]u8 = undefined;
    b[0] = 255;
    std.mem.writeInt(i32, b[1..5], std.math.cast(i32, v) orelse return error.BadFont, .big);
    try o.add(&b);
}

fn fixed(v: f64) Inner!i64 {
    if (!(@abs(v) < 1 << 20)) return error.BadFont;
    return @intFromFloat(@round(v * 65536));
}

/// The charstring of an outline: the width, then each segment as a
/// relative move, line, or curve. `left` is the bytes that are left for
/// the new charstrings of all glyphs.
fn charstring(a: Allocator, pen: *const Pen, width: ?f64, left: *usize) Inner![]const u8 {
    var o: Out = .{ .a = a, .limit = left.* };
    if (width) |w| try number(&o, try fixed(w));
    var at: [2]i64 = .{ 0, 0 };
    for (pen.out.items) |seg| {
        const points: []const f64, const op: u8 = switch (seg) {
            .move => |*p| .{ p, 21 },
            .line => |*p| .{ p, 5 },
            .curve => |*p| .{ p, 8 },
            .close => continue,
        };
        for (points, 0..) |v, i| {
            const to = try fixed(v);
            try number(&o, to - at[i % 2]);
            at[i % 2] = to;
        }
        try o.byte(op);
    }
    try o.byte(14);
    left.* -= o.list.items.len;
    return o.list.toOwnedSlice(a);
}

/// The program with only the glyphs of `used_in` (glyph 0 is always in),
/// for a font named `name`. `ops` is the operators that the charstrings
/// can run, and the call subtracts those that ran. With none left the
/// result is `error.TooMuchWork`. The caller frees the result.
pub fn subset(gpa: Allocator, data: []const u8, name: []const u8, used_in: []const bool, ops: *usize, check: ?*Check) Error![]u8 {
    return write(gpa, data, name, used_in, ops, check) catch |e| switch (e) {
        error.TooLarge => error.BadFont,
        else => |x| x,
    };
}

fn write(gpa: Allocator, data: []const u8, name: []const u8, used_in: []const bool, ops: *usize, check: ?*Check) Inner![]u8 {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const f = cff.Font.init(a, data) orelse return error.BadFont;
    var count: usize = 1;
    for (used_in, 0..) |u, i| if (u) {
        count = i + 1;
    };
    count = @min(count, f.charstrings.count);
    if (count == 0) return error.BadFont;

    // The charstrings, and the subroutines that they call.
    const privates: []const cff.Private = if (f.cid) f.fd_private else &.{f.private};
    const global = try a.alloc(bool, f.gsubrs.count);
    @memset(global, false);
    const locals = try a.alloc([]bool, privates.len);
    @memset(locals, &.{});
    const glyphs = try a.alloc([]const u8, count);
    const limit = 4 *| data.len +| (1 << 20);
    var left = limit;
    var scratch: std.heap.ArenaAllocator = .init(gpa);
    defer scratch.deinit();
    for (glyphs, 0..) |*g, i| {
        g.* = &.{14};
        if (i > 0 and !used_in[i]) continue;
        const gid: u16 = @intCast(i);
        // A glyph is damaged until its charstring is in the output.
        var fault: ?Broken = .{ .gid = gid, .width = null };
        defer if (check) |c| if (used_in.len > i and used_in[i] and c.broken == null) {
            c.broken = fault;
        };
        const fd = f.groupOf(gid);
        if (fd >= privates.len) continue;
        if (locals[fd].len == 0) {
            locals[fd] = try a.alloc(bool, privates[fd].subrs.count);
            @memset(locals[fd], false);
        }
        _ = scratch.reset(.retain_capacity);
        var pen: Pen = .{ .a = scratch.allocator(), .m = .{ 1, 0, 0, 1, 0, 0 } };
        var marks: cff.Marks = .{ .global = global, .local = locals[fd], .ops = ops.* };
        const result = f.trace(&pen, gid, &marks);
        ops.* = marks.ops;
        if (ops.* == 0) return error.TooMuchWork;
        const t = result catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.BadFont => continue,
        };
        g.* = if (t.accented) charstring(a, &pen, t.width, &left) catch |e| switch (e) {
            error.BadFont => continue,
            else => |x| return x,
        } else try f.charstrings.get(i);
        fault = null;
        if (check) |c| {
            const width = if (t.width) |w| privates[fd].nominal_width + w else privates[fd].default_width;
            const advance: f64 = @floatFromInt(if (i < c.advances.len) c.advances[i] else 0);
            if (!(@abs(width - advance) <= 1)) fault = .{ .gid = gid, .width = width };
        }
    }

    var o: Out = .{ .a = gpa, .limit = limit };
    errdefer o.list.deinit(gpa);
    try o.add(&.{ 1, 0, 4, 4 });
    try o.index(&.{name});
    // The offsets of the top DICT are not known yet. Its size is.
    const top_at = o.list.items.len;
    const top_len = (try topDict(a, &f, .{ 0, 0, 0, 0 }, count)).len;
    try o.index(&.{try a.alloc(u8, top_len)});
    try o.index(&.{ "Adobe", "Identity" });
    try o.indexOf(Subrs{ .index = f.gsubrs, .used = global });

    // The charset: the CID of each glyph after glyph 0 is its number.
    const charset = o.list.items.len;
    if (count > 1) {
        try o.byte(2);
        try o.be16(1);
        try o.be16(@intCast(count - 2));
    } else try o.byte(0);

    // FDSelect of format 3: the ranges of the same group. A glyph that is
    // not in the set stays in the range before it.
    const select = o.list.items.len;
    try o.byte(3);
    const ranges_at = o.list.items.len;
    try o.be16(0);
    var ranges: u16 = 0;
    var group: ?u8 = null;
    for (0..count) |i| {
        if (i > 0 and !used_in[i]) continue;
        const fd = f.groupOf(@intCast(i));
        if (group == fd or fd >= privates.len) continue;
        try o.be16(if (group == null) 0 else @intCast(i));
        try o.byte(fd);
        group = fd;
        ranges += 1;
    }
    if (ranges == 0) return error.BadFont;
    try o.be16(@intCast(count));
    std.mem.writeInt(u16, o.list.items[ranges_at..][0..2], ranges, .big);

    const strings = o.list.items.len;
    try o.index(glyphs);

    // The font DICTs: each has the size and the offset of its private
    // DICT, which follows them.
    const dicts = try a.alloc([]const u8, privates.len);
    const bodies = try a.alloc([]const u8, privates.len);
    for (privates, bodies, locals) |p, *body, used| {
        var b: Out = .{ .a = a, .limit = 1 << 20 };
        try copyEntries(&b, p.dict, &.{19}, .drop);
        if (used.len > 0) {
            // The offset of the subroutines counts from the private DICT.
            const size = b.list.items.len + 6;
            try b.int5(size);
            try b.byte(19);
        }
        body.* = b.list.items;
    }
    const array = o.list.items.len;
    var at: usize = 0;
    for (0..2) |pass| {
        for (dicts, 0..) |*d, i| {
            var b: Out = .{ .a = a, .limit = 1 << 20 };
            if (f.cid) try copyEntries(&b, try f.fds.get(i), &.{1207}, .keep);
            try b.int5(bodies[i].len);
            try b.int5(at);
            try b.byte(18);
            d.* = b.list.items;
            if (pass == 0) continue;
            at += bodies[i].len;
            if (locals[i].len > 0) at += try indexLen(Subrs{ .index = privates[i].subrs, .used = locals[i] }, limit);
        }
        if (pass == 0) at = array + try indexLen(Items{ .items = dicts }, limit);
    }
    try o.index(dicts);
    for (privates, bodies, locals) |p, body, used| {
        try o.add(body);
        if (used.len > 0) try o.indexOf(Subrs{ .index = p.subrs, .used = used });
    }
    const top = try topDict(a, &f, .{ charset, select, strings, array }, count);
    std.debug.assert(top.len == top_len);
    // The DICT ends the INDEX of one item.
    const top_end = top_at + 2 + 1 + 2 * @as(usize, if (top_len + 1 < 1 << 8) 1 else 2) + top_len;
    @memcpy(o.list.items[top_end - top_len .. top_end], top);
    return o.list.toOwnedSlice(gpa);
}

/// The top DICT: `ROS` with the strings Adobe and Identity, the box and
/// the matrix of the font, the glyph count, and the offsets of the
/// charset, `FDSelect`, the charstrings, and the font DICTs.
fn topDict(a: Allocator, f: *const cff.Font, offs: [4]usize, count: usize) Inner![]const u8 {
    var o: Out = .{ .a = a, .limit = 1 << 14 };
    // The first two strings of the font are the SIDs 391 and 392.
    try o.add(&.{ 28, 391 >> 8, 391 & 0xff, 28, 392 >> 8, 392 & 0xff, 139, 12, 30 });
    try copyEntries(&o, f.top, &.{ 5, 1207 }, .keep);
    try o.int5(count);
    try o.add(&.{ 12, 34 });
    const ops = [4][]const u8{ &.{15}, &.{ 12, 37 }, &.{17}, &.{ 12, 36 } };
    for (offs, ops) |off, op| {
        try o.int5(off);
        try o.add(op);
    }
    return o.list.items;
}

test "cff_subset: the new charstrings of all glyphs have one limit, and the sizes of an INDEX too (#1561)" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var pen: Pen = .{ .a = a, .m = .{ 1, 0, 0, 1, 0, 0 } };
    try pen.move(10, 20);
    try pen.line(10.5, 400);
    try pen.close();
    // The width 5, a move, a line of a fraction and an integer, and endchar.
    const want = [_]u8{ 144, 149, 159, 21, 255, 0, 0, 0x80, 0, 28, 1, 0x7c, 5, 14 };
    var left: usize = 2 * want.len - 1;
    try std.testing.expectEqualSlices(u8, &want, try charstring(a, &pen, 5, &left));
    try std.testing.expectEqual(want.len - 1, left);
    try std.testing.expectError(error.TooLarge, charstring(a, &pen, 5, &left));

    const items: Items = .{ .items = &.{ "abc", "", "de" } };
    var o: Out = .{ .a = a, .limit = 100 };
    try o.indexOf(items);
    try std.testing.expectEqualSlices(u8, "\x00\x03\x01\x01\x04\x04\x06abcde", o.list.items);
    try std.testing.expectEqual(o.list.items.len, try indexLen(items, 100));
    try std.testing.expectError(error.TooLarge, total(items, 5));
}
