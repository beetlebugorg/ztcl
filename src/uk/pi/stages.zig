//! The times of the start of TclOS (ztcl#2440): the count of the generic
//! timer at the end of each stage, from the first instruction of the
//! image to the first screen.
//!
//! `_start` (`uk/a64/boot.zig`) reads CNTPCT_EL0 before its first other
//! work and again after it cleared the BSS, and gives both counts to
//! `tclos_main`, which passes them to `begin`. `mark` keeps the count and
//! the name of one stage, and `report` writes a line for each one. The
//! start code sets CNTVOFF_EL2 to 0, so the virtual count of `mark` and
//! the physical count of `_start` are the same count. The counter of the
//! Raspberry Pi runs from the reset, so the first count is the time of
//! the firmware.
//!
//! A build without `-Dtclos-boot-test=true` has no code of a mark.
//!
//! In QEMU with `-icount shift=0`, an instruction takes 1 ns of the
//! virtual time, so a count is also a number of instructions, and a wait
//! for a time is the length of that wait.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const build_options = @import("build_options");

/// An embedder has its own build options, which can lack this one.
pub const on = @hasDecl(build_options, "tclos_boot_test") and build_options.tclos_boot_test;

const Row = struct { name: []const u8, at: u64 };
var rows: [32]Row = undefined;
var n: usize = 0;

fn add(name: []const u8, at: u64) void {
    if (n == rows.len) return;
    rows[n] = .{ .name = name, .at = at };
    n += 1;
}

/// The counts of `_start`: at its first instruction and after the BSS.
pub fn begin(first: u64, bss: u64) void {
    if (!on) return;
    add("firmware", first);
    add("bss", bss);
}

/// The stage NAME ends now.
pub fn mark(name: []const u8) void {
    if (!on) return;
    add(name, asm volatile ("isb\n mrs %[c], cntvct_el0"
        : [c] "=r" (-> u64),
    ));
}

/// Writes one line for each stage with PRINTF: its microseconds and the
/// microseconds from the first instruction to its end.
pub fn report(printf: *const fn (line: []const u8) void, rate: u64) void {
    if (!on or n == 0) return;
    var buf: [96]u8 = undefined;
    for (rows[0..n], 0..) |r, i| {
        const span = if (i == 0) r.at else r.at - rows[i - 1].at;
        printf(std.fmt.bufPrint(&buf, "tclos: stage {s} {d} us, at {d} us\n", .{
            r.name, micros(span, rate), if (i == 0) 0 else micros(r.at - rows[0].at, rate),
        }) catch continue);
    }
}

fn micros(count: u64, rate: u64) u64 {
    return @intCast(@as(u128, count) * 1_000_000 / rate);
}

test "the microseconds of a stage" {
    try std.testing.expectEqual(@as(u64, 1_000_000), micros(19_200_000, 19_200_000));
    try std.testing.expectEqual(@as(u64, 16), micros(1000, 62_500_000));
}
