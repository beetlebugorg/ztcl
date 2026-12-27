//! The value tree that the protocols of a cloud provider read and write.
//!
//! A value is a string, a list of values, or a map of key and value
//! pairs. The protocols build a `Val` from an answer and read the
//! parameters of a call from one, so they need no interpreter. `get`
//! finds the first pair of a key in a map. `of` makes a value from a
//! literal, and `eql` compares two values.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

pub const Val = union(enum) {
    str: []const u8,
    list: []const Val,
    map: []const Pair,
};

pub const Pair = struct {
    key: []const u8,
    val: Val,
};

/// The first pair with `key` in a map, else null. A string or a list
/// has no key.
pub fn get(v: Val, key: []const u8) ?Val {
    switch (v) {
        .map => |pairs| {
            for (pairs) |p| {
                if (std.mem.eql(u8, p.key, key)) return p.val;
            }
        },
        else => {},
    }
    return null;
}

/// A value from a Zig literal: a string, a tuple for a list, a struct for a
/// map, or a `Val`. The literal `.{}` is the empty map.
pub fn of(comptime x: anytype) Val {
    return comptime literal(x);
}

fn literal(comptime x: anytype) Val {
    const T = @TypeOf(x);
    if (T == Val) return x;
    const info = switch (@typeInfo(T)) {
        .@"struct" => |i| i,
        else => return .{ .str = x },
    };
    const n = info.field_names.len;
    if (info.is_tuple and n > 0) {
        var items: [n]Val = undefined;
        for (&items, 0..) |*item, i| item.* = literal(x[i]);
        const fixed = items;
        return .{ .list = &fixed };
    }
    var pairs: [n]Pair = undefined;
    for (&pairs, info.field_names) |*p, name| p.* = .{ .key = name, .val = literal(@field(x, name)) };
    const fixed = pairs;
    return .{ .map = &fixed };
}

/// True when the two values have the same form, the same text, and the same
/// order of the pairs.
pub fn eql(x: Val, y: Val) bool {
    if (std.meta.activeTag(x) != std.meta.activeTag(y)) return false;
    switch (x) {
        .str => |s| return std.mem.eql(u8, s, y.str),
        .list => |items| {
            if (items.len != y.list.len) return false;
            for (items, y.list) |a, b| if (!eql(a, b)) return false;
        },
        .map => |pairs| {
            if (pairs.len != y.map.len) return false;
            for (pairs, y.map) |a, b| {
                if (!std.mem.eql(u8, a.key, b.key) or !eql(a.val, b.val)) return false;
            }
        },
    }
    return true;
}

test "of and eql" {
    const v = of(.{ .a = "x", .b = .{ "p", .{ .c = "q" } }, .d = .{}, .e = Val{ .list = &.{} } });
    const want: Val = .{ .map = &.{
        .{ .key = "a", .val = .{ .str = "x" } },
        .{ .key = "b", .val = .{ .list = &.{
            .{ .str = "p" },
            .{ .map = &.{.{ .key = "c", .val = .{ .str = "q" } }} },
        } } },
        .{ .key = "d", .val = .{ .map = &.{} } },
        .{ .key = "e", .val = .{ .list = &.{} } },
    } };
    try std.testing.expect(eql(want, v));
    try std.testing.expect(!eql(of(.{ .a = "x" }), of(.{ .a = "y" })));
    try std.testing.expect(!eql(of(.{ .a = "x" }), of(.{ .b = "x" })));
    try std.testing.expect(!eql(of(.{"x"}), of(.{ "x", "y" })));
    try std.testing.expect(!eql(of(.{"x"}), of("x")));
}

test "get finds the first pair of a key" {
    const v: Val = .{ .map = &.{
        .{ .key = "a", .val = .{ .str = "first" } },
        .{ .key = "b", .val = .{ .str = "other" } },
        .{ .key = "a", .val = .{ .str = "second" } },
    } };
    try std.testing.expectEqualStrings("first", get(v, "a").?.str);
    try std.testing.expectEqualStrings("other", get(v, "b").?.str);
}

test "get gives null for an absent key and for a string or list" {
    const map: Val = .{ .map = &.{.{ .key = "a", .val = .{ .str = "x" } }} };
    try std.testing.expect(get(map, "b") == null);
    const str: Val = .{ .str = "a" };
    try std.testing.expect(get(str, "a") == null);
    const list: Val = .{ .list = &.{.{ .str = "a" }} };
    try std.testing.expect(get(list, "a") == null);
}
