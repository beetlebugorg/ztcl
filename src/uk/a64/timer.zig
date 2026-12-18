//! The clock and the timer of the AArch64 unikernel (ztcl#2440), on the
//! generic timer of the CPU. It gives the clock and the event loop of
//! the interpreter, as `uk/hosts.zig` does on x86-64.
//!
//! CNTVCT_EL0 is a count that does not go back, at the rate of
//! CNTFRQ_EL0, which the firmware sets. The start code sets CNTVOFF_EL2
//! to 0, so the virtual count is the physical count. The monotonic
//! clock is the count in microseconds.
//!
//! The board has no clock that keeps the date with the power off. The
//! wall clock starts at `epoch_us` at the boot: 0 (1970-01-01 UTC) by
//! default.
//!
//! A sleep sets the compare value of the virtual timer (CNTV_CVAL_EL0)
//! to the end, turns the timer on (CNTV_CTL_EL0), and waits with WFI.
//! The board sends the IRQ of the virtual timer to the core (on the
//! Raspberry Pi, `uk/pi/board.zig` `routeTimer`). PSTATE.I masks the IRQ, so no exception comes, but a
//! pending IRQ ends the WFI. After the wait the timer goes off again.
//!
//! Sources: Arm Architecture Reference Manual, D11 (the generic timer)
//! and the wake-up events of WFI.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
pub var epoch_us: i64 = 0;
pub var freq: u64 = 0;

pub fn init() void {
    freq = asm volatile ("mrs %[f], cntfrq_el0"
        : [f] "=r" (-> u64),
    );
    if (freq == 0) freq = 19_200_000;
}

fn count() u64 {
    asm volatile ("isb");
    return asm volatile ("mrs %[c], cntvct_el0"
        : [c] "=r" (-> u64),
    );
}

/// Microseconds for a count at a rate.
pub fn toMicros(c: u64, rate: u64) i64 {
    return @intCast(@as(u128, c) * 1_000_000 / rate);
}

/// The count of a span of microseconds at a rate, rounded up.
pub fn toCount(micros: u64, rate: u64) u64 {
    return @intCast((@as(u128, micros) * rate + 999_999) / 1_000_000);
}

pub fn monoNow(_: ?*anyopaque) i64 {
    // A driver, such as the mailbox, can ask for the time before the
    // kernel calls `init`.
    if (freq == 0) init();
    return toMicros(count(), freq);
}

/// The real time in us for a monotonic time, or null while it is not
/// known: TclOS sets it to the time of its SNTP client (`pi/netfd.zig`).
pub var wall_source: ?*const fn (mono_us: i64) ?i64 = null;

fn wallNow(_: ?*anyopaque) i64 {
    const m = monoNow(null);
    if (wall_source) |f| if (f(m)) |us| return us;
    return epoch_us + m;
}

fn sleep(_: ?*anyopaque, micros: i64) void {
    if (micros <= 0) return;
    const end = count() + toCount(@intCast(micros), freq);
    asm volatile ("msr cntv_cval_el0, %[v]"
        :
        : [v] "r" (end),
    );
    asm volatile ("msr cntv_ctl_el0, %[v]"
        :
        : [v] "r" (@as(u64, 1)),
    );
    while (count() < end) asm volatile ("wfi");
    asm volatile ("msr cntv_ctl_el0, %[v]"
        :
        : [v] "r" (@as(u64, 0)),
    );
}

pub const clock: @import("../../clock.zig").Host = .{ .now = wallNow };
pub const event: @import("../../event.zig").Host = .{ .now = monoNow, .sleep = sleep };

test "the microseconds of the generic timer" {
    try std.testing.expectEqual(@as(i64, 1_000_000), toMicros(19_200_000, 19_200_000));
    try std.testing.expectEqual(@as(i64, 52), toMicros(1000, 19_200_000));
    try std.testing.expectEqual(@as(u64, 20), toCount(1, 19_200_000));
    try std.testing.expectEqual(@as(u64, 62_500_000), toCount(1_000_000, 62_500_000));
}
