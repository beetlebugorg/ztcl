//! The value tree that the cloud protocols read and write.
//!
//! A value is a string, a list, or a map of pairs in order. The
//! protocols build and read it with no `Interp`, so they can be tested
//! as plain Zig. A map keeps its pairs in order, and `get` gives the
//! first pair with a key by a linear scan.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

pub const Val = union(enum) {
    str: []const u8,
    list: []const Val,
    map: []const Pair,
};

pub const Pair = struct { key: []const u8, val: Val };

/// The value of the first pair with the key in a map, else null.
pub fn get(v: Val, key: []const u8) ?Val {
    switch (v) {
        .map => |pairs| for (pairs) |p| {
            if (std.mem.eql(u8, p.key, key)) return p.val;
        },
        else => {},
    }
    return null;
}

test "get finds the first pair of a key" {
    const m: Val = .{ .map = &.{
        .{ .key = "a", .val = .{ .str = "1" } },
        .{ .key = "b", .val = .{ .str = "2" } },
        .{ .key = "a", .val = .{ .str = "3" } },
    } };
    try std.testing.expectEqualStrings("1", get(m, "a").?.str);
    try std.testing.expectEqualStrings("2", get(m, "b").?.str);
    try std.testing.expect(get(m, "c") == null);
    try std.testing.expect(get(.{ .str = "a" }, "a") == null);
    try std.testing.expect(get(.{ .list = &.{.{ .str = "a" }} }, "a") == null);
}
