//! The hash tables of the `switch` of the bytecode (`strSwitch` of
//! `vm.zig`): a pattern goes to the place of its FNV-1a hash in an open
//! table, and a lookup walks the chain from the hash of the text to the
//! first test of a pattern with that hash.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Allocator = std.mem.Allocator;

/// The test of the first pattern with the hash of `s` in a table of
/// `makeTable`: pairs of a hash and its test + 1, then the count, or the count of the tests when no pattern has it. The
/// test at that place compares the bytes, so a hash that two texts share
/// costs only a longer walk of the chain.
pub fn find(table: []const u32, s: []const u8) u32 {
    const h = textHash(s);
    const mask: u32 = @intCast(table.len / 2 - 1);
    var slot = h & mask;
    while (true) : (slot = (slot + 1) & mask) {
        const k = table[2 * slot + 1];
        if (k == 0) return table[table.len - 1];
        if (table[2 * slot] == h) return k - 1;
    }
}

/// The hash of a pattern of `switch` for `strSwitch`: FNV-1a, short
/// patterns are a few bytes.
pub fn textHash(s: []const u8) u32 {
    var h: u32 = 2166136261;
    for (s) |b| h = (h ^ b) *% 16777619;
    return h;
}

/// The table of `find` for the patterns of `arms`: an open hash of
/// twice as many places as patterns or more, a power of two. A hash keeps
/// its first pattern, as the chain of tests does.
pub fn makeTable(a: Allocator, arms: anytype) Allocator.Error![]const u32 {
    const size = std.math.ceilPowerOfTwoAssert(usize, 2 * arms.len);
    const table = try a.alloc(u32, 2 * size + 1);
    @memset(table, 0);
    table[2 * size] = @intCast(arms.len);
    for (arms, 0..) |arm, k| {
        const h = textHash(arm.pat);
        const mask: u32 = @intCast(size - 1);
        var slot = h & mask;
        while (table[2 * slot + 1] != 0 and table[2 * slot] != h) slot = (slot + 1) & mask;
        if (table[2 * slot + 1] != 0) continue;
        table[2 * slot] = h;
        table[2 * slot + 1] = @intCast(k + 1);
    }
    return table;
}
