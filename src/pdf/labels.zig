//! Number trees (ISO 32000-2, 7.9.7) and page labels (12.4.2): the
//! label of a page, such as "iv" or "A-3", from `/PageLabels` of the
//! catalog.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const obj = @import("obj.zig");
const Document = @import("doc.zig").Document;
const text = @import("text.zig");

const max_depth = 32;
/// The most nodes and entries that one search reads. A tree can name one
/// node many times at each level.
const max_steps = 1 << 20;

/// The entry of a number tree with the largest key at or below `key`,
/// and that key.
pub fn floor(d: *Document, tree: obj.Object, key: i64) ?struct { key: i64, value: obj.Object } {
    var best: ?struct { key: i64, value: obj.Object } = null;
    var left: usize = max_steps;
    floorIn(d, tree, key, 0, &left, &best);
    return if (best) |b| .{ .key = b.key, .value = b.value } else null;
}

fn floorIn(d: *Document, node: obj.Object, key: i64, depth: usize, left: *usize, best: anytype) void {
    if (depth > max_depth or left.* == 0) return;
    left.* -= 1;
    const n = d.resolve(node);
    if (n != .dict) return;
    if (d.get(n.dict, "Nums")) |nums| if (nums == .array) {
        var i: usize = 0;
        while (i + 1 < nums.array.len and left.* > 0) : (i += 2) {
            left.* -= 1;
            const k = d.resolve(nums.array[i]).integer() orelse continue;
            if (k <= key and (best.* == null or k >= best.*.?.key)) best.* = .{ .key = k, .value = nums.array[i + 1] };
        }
    };
    if (d.get(n.dict, "Kids")) |kids| if (kids == .array) {
        for (kids.array) |kid| {
            if (left.* == 0) return;
            left.* -= 1;
            const kd = d.resolve(kid);
            if (kd != .dict) continue;
            // A kid whose range starts after the key has no entry for it.
            if (d.get(kd.dict, "Limits")) |lim| if (lim == .array and lim.array.len == 2) {
                const lo = d.resolve(lim.array[0]).integer() orelse 0;
                if (lo > key) continue;
            };
            floorIn(d, kid, key, depth + 1, left, best);
        }
    };
}

/// The label of the page at `index` (from 0), or null when the file has
/// no labels.
pub fn pageLabel(d: *Document, a: std.mem.Allocator, index: usize) !?[]u8 {
    const cat = d.catalog() orelse return null;
    const tree = cat.get("PageLabels") orelse return null;
    const e = floor(d, tree, @intCast(index)) orelse return null;
    const ld = d.resolve(e.value);
    if (ld != .dict) return null;
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    if (d.get(ld.dict, "P")) |p| if (p == .string) {
        const s = try text.decode(a, p.string);
        defer a.free(s);
        try out.appendSlice(a, s);
    };
    const start = if (d.get(ld.dict, "St")) |st| st.integer() orelse 1 else 1;
    const n: i64 = start +| (@as(i64, @intCast(index)) -| e.key);
    if (d.get(ld.dict, "S")) |s| if (s == .name and n > 0) {
        const v: u64 = @intCast(n);
        if (std.mem.eql(u8, s.name, "D")) {
            try out.print(a, "{d}", .{v});
        } else if (std.mem.eql(u8, s.name, "R") or std.mem.eql(u8, s.name, "r")) {
            try roman(&out, a, v, s.name[0] == 'r');
        } else if (std.mem.eql(u8, s.name, "A") or std.mem.eql(u8, s.name, "a")) {
            // A to Z, then AA to ZZ, then AAA.
            const letter: u8 = @intCast((v - 1) % 26);
            const count: usize = @intCast(@min((v - 1) / 26 + 1, 1000));
            const base: u8 = if (s.name[0] == 'a') 'a' else 'A';
            try out.appendNTimes(a, base + letter, count);
        }
    };
    return try out.toOwnedSlice(a);
}

fn roman(out: *std.ArrayList(u8), a: std.mem.Allocator, n: u64, lower: bool) !void {
    const vals = [_]u64{ 1000, 900, 500, 400, 100, 90, 50, 40, 10, 9, 5, 4, 1 };
    const syms = [_][]const u8{ "M", "CM", "D", "CD", "C", "XC", "L", "XL", "X", "IX", "V", "IV", "I" };
    // Past 100,000 a numeral is too long to be of use.
    var v: u64 = @min(n, 100_000);
    for (vals, syms) |x, s| {
        while (v >= x) : (v -= x) {
            for (s) |c| try out.append(a, if (lower) std.ascii.toLower(c) else c);
        }
    }
}

test "a number tree that names its own node ends" {
    const bytes =
        \\%PDF-1.4
        \\1 0 obj << /Type /Catalog /Pages 2 0 R /PageLabels 4 0 R >> endobj
        \\2 0 obj << /Type /Pages /Kids [3 0 R] >> endobj
        \\3 0 obj << /Type /Page >> endobj
        \\4 0 obj << /Nums [0 << /P (x) >>] /Kids [4 0 R 4 0 R 4 0 R 4 0 R] >> endobj
        \\trailer << /Root 1 0 R >>
    ;
    const d = try Document.open(std.testing.allocator, bytes, .{});
    defer d.deinit();
    const l = (try pageLabel(d, d.arena(), 0)).?;
    try std.testing.expectEqualStrings("x", l);
}
