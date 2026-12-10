//! The builder of the stubs tables of the Tcl C API level of the build
//! (`api.zig`: 8.6, 9.0, or 9.1), for the native path (`stubs.zig`) and
//! the WebAssembly path (`wasm_stubs.zig`, always 8.6).
//!
//! A table is the magic number, the hooks, and one pointer for each slot
//! of the slot file of the level (`slots.zig`, `slots_9_0.zig`, or
//! `slots_9_1.zig`), so a name that only one level has is in the tables
//! and the exports of that level only (ztcl#1360). A slot gets the function of the same name from the
//! first group of a list that declares it as a public function. A slot
//! with no function gets the function of `missing` for its number, and
//! a reserved slot is null. Each path has its own list of groups, and
//! the groups of `obj.zig` and `mem.zig` are in both lists.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const abi = @import("abi.zig");

/// The slot file of the level.
pub const slots = abi.version.slots();

/// The two platform tables of the target: Windows has its own layout.
pub const plat = if (@import("builtin").os.tag == .windows) slots.plat_win else slots.plat;
pub const int_plat = if (@import("builtin").os.tag == .windows) slots.int_plat_win else slots.int_plat;

/// The value of `TCL_STUB_MAGIC` of `tcl.h`: 0xFCA3BACF at 8.6, and
/// 0xFCA3BACB plus the size of a pointer at 9 (0xFCA3BAD3 on a 64-bit
/// target).
pub const magic: c_int = magicOf(abi.version, @sizeOf(usize));

pub fn magicOf(v: abi.Version, ptr_size: u32) c_int {
    return @bitCast(if (v == .@"8.6") @as(u32, 0xFCA3BACF) else 0xFCA3BACB + ptr_size);
}

test "cext: the stubs magic of each level" {
    const t = @import("std").testing;
    try t.expectEqual(@as(c_int, @bitCast(@as(u32, 0xFCA3BACF))), magicOf(.@"8.6", 8));
    try t.expectEqual(@as(c_int, @bitCast(@as(u32, 0xFCA3BAD3))), magicOf(.@"9.0", 8));
    try t.expectEqual(@as(c_int, @bitCast(@as(u32, 0xFCA3BAD3))), magicOf(.@"9.1", 8));
    try t.expectEqual(@as(c_int, @bitCast(@as(u32, 0xFCA3BACF))), magicOf(.@"9.0", 4));
}

pub const Kind = enum {
    public,
    internal,
    plat,
    int_plat,

    pub fn label(k: Kind) []const u8 {
        return switch (k) {
            .public => "public",
            .internal => "internal",
            .plat => "platform",
            .int_plat => "internal platform",
        };
    }
};

/// `TclStubs` of `tclDecls.h` and the other three tables.
pub fn Table(comptime n: usize) type {
    return extern struct {
        magic: c_int,
        hooks: ?*const anyopaque,
        slots: [n]?*const anyopaque,
    };
}

/// The name of slot `i` of table `k`, or null for a reserved slot.
pub fn name(k: Kind, i: usize) ?[]const u8 {
    return switch (k) {
        .public => if (slots.public[i]) |s| s.name else null,
        .internal => slots.internal[i],
        .plat => if (comptime plat.len == 0) null else plat[i],
        .int_plat => int_plat[i],
    };
}

pub fn len(k: Kind) usize {
    return switch (k) {
        .public => slots.public.len,
        .internal => slots.internal.len,
        .plat => plat.len,
        .int_plat => int_plat.len,
    };
}

/// The function of a slot name in `groups`, or null when no group has it.
pub fn find(comptime groups: anytype, comptime nm: []const u8) ?*const anyopaque {
    inline for (groups) |g| {
        if (@hasDecl(g, nm)) return @ptrCast(&@field(g, nm));
    }
    return null;
}

/// The slots of table `k`. `missing(k, i)` gives the function of slot
/// `i` when no group has it.
pub fn fill(comptime groups: anytype, comptime k: Kind, comptime missing: anytype) [len(k)]?*const anyopaque {
    @setEvalBranchQuota(400_000);
    var out: [len(k)]?*const anyopaque = undefined;
    for (0..len(k)) |i| {
        out[i] = if (name(k, i)) |nm| (find(groups, nm) orelse missing(k, i)) else null;
    }
    return out;
}
