//! Tests of the bidirectional algorithm (bidi.zig): small cases, and the
//! full BidiTest and BidiCharacterTest files of Unicode 18.0.0, which
//! testdata/unicode keeps compressed with xz.
//!
//! A line of BidiCharacterTest has the code points, the direction of
//! the paragraph (0 LTR, 1 RTL, 2 auto), its resolved level, the level
//! of each code point ("x" for one that X9 removes), and the visual
//! order of the code points that it keeps. A line of BidiTest has a
//! list of classes and a bitset of directions (1 auto, 2 LTR, 4 RTL),
//! under the lines @Levels and @Reorder that give the result. The test
//! gives each class a code point of that class.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const bidi = @import("bidi.zig");
const t = std.testing;

fn unxz(comptime name: []const u8) ![]u8 {
    var in: std.Io.Reader = .fixed(@embedFile("../testdata/unicode/" ++ name));
    var d = try std.compress.xz.Decompress.init(&in, t.allocator, &.{});
    defer d.deinit();
    return d.reader.allocRemaining(t.allocator, .unlimited);
}

fn levelsOf(text: []const u21, dir: bidi.Direction, out: []u8) !u8 {
    return bidi.resolve(t.allocator, text, dir, out);
}

test "bidi: the classes, the mirrors" {
    try t.expectEqual(bidi.Class.L, bidi.classOf('a'));
    try t.expectEqual(bidi.Class.R, bidi.classOf(0x05D0));
    try t.expectEqual(bidi.Class.AL, bidi.classOf(0x0627));
    try t.expectEqual(bidi.Class.EN, bidi.classOf('7'));
    try t.expectEqual(bidi.Class.AN, bidi.classOf(0x0660));
    try t.expectEqual(bidi.Class.WS, bidi.classOf(' '));
    try t.expectEqual(bidi.Class.BN, bidi.classOf(0x200D));
    try t.expectEqual(bidi.Class.FSI, bidi.classOf(0x2068));
    // Unassigned code points of a block of Hebrew are R (the @missing lines).
    try t.expectEqual(bidi.Class.R, bidi.classOf(0x05FF));
    try t.expectEqual(bidi.Class.L, bidi.classOf(0x20000));
    // A noncharacter is a boundary neutral.
    try t.expectEqual(bidi.Class.BN, bidi.classOf(0x10FFFF));
    try t.expectEqual(@as(?u21, ')'), bidi.mirror('('));
    try t.expectEqual(@as(?u21, 0x00BB), bidi.mirror(0x00AB));
    try t.expectEqual(@as(?u21, null), bidi.mirror('a'));
}

test "bidi: Hebrew in an English line, and the order of the line" {
    // "ab אבג 12": the number after the Hebrew joins its run (W7, N1),
    // so the line reads "ab 12 גבא".
    const text = [_]u21{ 'a', 'b', ' ', 0x05D0, 0x05D1, 0x05D2, ' ', '1', '2' };
    var lv: [text.len]u8 = undefined;
    try t.expectEqual(@as(u8, 0), try levelsOf(&text, .auto, &lv));
    try t.expectEqualSlices(u8, &.{ 0, 0, 0, 1, 1, 1, 1, 2, 2 }, &lv);
    var order: [text.len]usize = undefined;
    bidi.reorder(&lv, &order);
    try t.expectEqualSlices(usize, &.{ 0, 1, 2, 7, 8, 6, 5, 4, 3 }, &order);
}

test "bidi: an Arabic paragraph with a number and an English word" {
    // "مرحبا 42 ok" in an auto paragraph: RTL, with the number and the
    // word left to right inside it.
    const text = [_]u21{ 0x0645, 0x0631, ' ', '4', '2', ' ', 'o', 'k' };
    var lv: [text.len]u8 = undefined;
    try t.expectEqual(@as(u8, 1), try levelsOf(&text, .auto, &lv));
    try t.expectEqualSlices(u8, &.{ 1, 1, 1, 2, 2, 1, 2, 2 }, &lv);
    var order: [text.len]usize = undefined;
    bidi.reorder(&lv, &order);
    try t.expectEqualSlices(usize, &.{ 6, 7, 5, 3, 4, 2, 1, 0 }, &order);
}

test "bidi: no text, and a removed code point keeps the level before it" {
    var none: [0]u8 = .{};
    try t.expectEqual(@as(u8, 1), try levelsOf(&.{}, .rtl, &none));
    const text = [_]u21{ 0x05D0, 0x200D, 0x05D1 };
    var lv: [3]u8 = undefined;
    _ = try levelsOf(&text, .ltr, &lv);
    try t.expectEqualSlices(u8, &.{ 1, 1, 1 }, &lv);
}

fn parseHexList(gpa: std.mem.Allocator, s: []const u8) ![]u21 {
    var out: std.ArrayListUnmanaged(u21) = .empty;
    var it = std.mem.tokenizeScalar(u8, s, ' ');
    while (it.next()) |h| try out.append(gpa, try std.fmt.parseInt(u21, h, 16));
    return out.toOwnedSlice(gpa);
}

/// The levels given (null for "x"), and the order of the code points
/// that the test keeps, from our levels.
fn check(text: []const u21, dir: bidi.Direction, want_para: ?u8, want: []const ?u8, want_order: []const usize) !bool {
    const a = t.allocator;
    const lv = try a.alloc(u8, text.len);
    defer a.free(lv);
    const para = try bidi.resolve(a, text, dir, lv);
    if (want_para) |p| if (p != para) return false;
    for (want, lv) |w, l| if (w) |x| if (x != l) return false;
    // L2 on the code points with a level.
    var kept: std.ArrayListUnmanaged(usize) = .empty;
    defer kept.deinit(a);
    var kl: std.ArrayListUnmanaged(u8) = .empty;
    defer kl.deinit(a);
    for (want, 0..) |w, i| if (w != null) {
        try kept.append(a, i);
        try kl.append(a, lv[i]);
    };
    const order = try a.alloc(usize, kl.items.len);
    defer a.free(order);
    bidi.reorder(kl.items, order);
    if (order.len != want_order.len) return false;
    for (order, want_order) |o, w| if (kept.items[o] != w) return false;
    return true;
}

// The two files run 150 s in a Debug build, so each test checks one
// part of the cases: the cases with index % parts == part. The test
// runner puts the parts on different shards (tools/build/test_runner.zig).
test "BidiCharacterTest-18.0.0, part 1 of 2" {
    try characterTest(0, 2);
}
test "BidiCharacterTest-18.0.0, part 2 of 2" {
    try characterTest(1, 2);
}

fn characterTest(part: usize, parts: usize) !void {
    const a = t.allocator;
    const data = try unxz("BidiCharacterTest.txt.xz");
    defer a.free(data);
    var lines = std.mem.splitScalar(u8, data, '\n');
    var n: usize = 0;
    var failed: usize = 0;
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \r");
        if (line.len == 0 or line[0] == '#') continue;
        var f = std.mem.splitScalar(u8, line, ';');
        const text = try parseHexList(a, f.next().?);
        defer a.free(text);
        const dir: bidi.Direction = switch (f.next().?[0]) {
            '0' => .ltr,
            '1' => .rtl,
            else => .auto,
        };
        const para = try std.fmt.parseInt(u8, f.next().?, 10);
        var want: std.ArrayListUnmanaged(?u8) = .empty;
        defer want.deinit(a);
        var lit = std.mem.tokenizeScalar(u8, f.next().?, ' ');
        while (lit.next()) |w| try want.append(a, if (w[0] == 'x') null else try std.fmt.parseInt(u8, w, 10));
        var order: std.ArrayListUnmanaged(usize) = .empty;
        defer order.deinit(a);
        var oit = std.mem.tokenizeScalar(u8, f.next() orelse "", ' ');
        while (oit.next()) |o| try order.append(a, try std.fmt.parseInt(usize, o, 10));
        n += 1;
        if (n % parts != part) continue;
        if (!try check(text, dir, para, want.items, order.items)) {
            failed += 1;
            if (failed <= 5) std.debug.print("BidiCharacterTest fails: {s}\n", .{line});
        }
    }
    try t.expect(n > 90000);
    try t.expectEqual(@as(usize, 0), failed);
}

/// A code point of each class for BidiTest.
fn sample(name: []const u8) !u21 {
    const map = .{
        .{ "L", 'a' },      .{ "R", 0x05D0 },   .{ "AL", 0x0627 },  .{ "EN", '0' },     .{ "ES", '+' },
        .{ "ET", '#' },     .{ "AN", 0x0660 },  .{ "CS", ',' },     .{ "NSM", 0x0300 }, .{ "BN", 0x00AD },
        .{ "B", 0x2029 },   .{ "S", '\t' },     .{ "WS", ' ' },     .{ "ON", '!' },     .{ "LRE", 0x202A },
        .{ "LRO", 0x202D }, .{ "RLE", 0x202B }, .{ "RLO", 0x202E }, .{ "PDF", 0x202C }, .{ "LRI", 0x2066 },
        .{ "RLI", 0x2067 }, .{ "FSI", 0x2068 }, .{ "PDI", 0x2069 },
    };
    inline for (map) |m| if (std.mem.eql(u8, name, m[0])) return m[1];
    return error.NoClass;
}

test "BidiTest-18.0.0, part 1 of 8" {
    try bidiTest(0, 8);
}
test "BidiTest-18.0.0, part 2 of 8" {
    try bidiTest(1, 8);
}
test "BidiTest-18.0.0, part 3 of 8" {
    try bidiTest(2, 8);
}
test "BidiTest-18.0.0, part 4 of 8" {
    try bidiTest(3, 8);
}
test "BidiTest-18.0.0, part 5 of 8" {
    try bidiTest(4, 8);
}
test "BidiTest-18.0.0, part 6 of 8" {
    try bidiTest(5, 8);
}
test "BidiTest-18.0.0, part 7 of 8" {
    try bidiTest(6, 8);
}
test "BidiTest-18.0.0, part 8 of 8" {
    try bidiTest(7, 8);
}

fn bidiTest(part: usize, parts: usize) !void {
    const a = t.allocator;
    const data = try unxz("BidiTest.txt.xz");
    defer a.free(data);
    var want: std.ArrayListUnmanaged(?u8) = .empty;
    defer want.deinit(a);
    var order: std.ArrayListUnmanaged(usize) = .empty;
    defer order.deinit(a);
    var lines = std.mem.splitScalar(u8, data, '\n');
    var n: usize = 0;
    var failed: usize = 0;
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \r");
        if (line.len == 0 or line[0] == '#') continue;
        if (std.mem.startsWith(u8, line, "@Levels:")) {
            want.clearRetainingCapacity();
            var it = std.mem.tokenizeAny(u8, line["@Levels:".len..], " \t");
            while (it.next()) |w| try want.append(a, if (w[0] == 'x') null else try std.fmt.parseInt(u8, w, 10));
            continue;
        }
        if (std.mem.startsWith(u8, line, "@Reorder:")) {
            order.clearRetainingCapacity();
            var it = std.mem.tokenizeAny(u8, line["@Reorder:".len..], " \t");
            while (it.next()) |o| try order.append(a, try std.fmt.parseInt(usize, o, 10));
            continue;
        }
        if (line[0] == '@') continue;
        const semi = std.mem.indexOfScalar(u8, line, ';') orelse continue;
        var text: std.ArrayListUnmanaged(u21) = .empty;
        defer text.deinit(a);
        var cit = std.mem.tokenizeAny(u8, line[0..semi], " \t");
        while (cit.next()) |c| try text.append(a, try sample(c));
        const bits = try std.fmt.parseInt(u8, std.mem.trim(u8, line[semi + 1 ..], " \t"), 16);
        for ([_]struct { u8, bidi.Direction }{ .{ 1, .auto }, .{ 2, .ltr }, .{ 4, .rtl } }) |d| {
            if (bits & d[0] == 0) continue;
            n += 1;
            if (n % parts != part) continue;
            if (!try check(text.items, d[1], null, want.items, order.items)) {
                failed += 1;
                if (failed <= 5) std.debug.print("BidiTest fails ({s}): {s}\n", .{ @tagName(d[1]), line });
            }
        }
    }
    try t.expect(n > 400000);
    try t.expectEqual(@as(usize, 0), failed);
}
