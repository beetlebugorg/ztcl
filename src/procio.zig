//! The `std.Io` of the locks, waits, and clocks of the process.
//!
//! On each target but iOS it is `std.Io.Threaded.global_single_threaded`.
//! The `Threaded` of Zig 0.17 does not compile for iOS: its process
//! code reads a field that the iOS form of `NullFile` does not have. So on
//! iOS the `Io` is `std.Io.failing` with four functions of its own:
//! the futex wait, the futex wait with no cancel, and the wake, on
//! `os_sync_wait_on_address` and `os_sync_wake_by_address_*` (public
//! from iOS 17.4), and the clock, on `clock_gettime`. Each other
//! function fails, as in `failing`.
//!
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;

pub const ios = builtin.os.tag == .ios;

pub fn io() Io {
    if (comptime ios) return .{ .userdata = null, .vtable = &ios_vtable };
    return Io.Threaded.global_single_threaded.io();
}

const ios_vtable: Io.VTable = v: {
    var t = Io.failing.vtable.*;
    t.futexWait = futexWait;
    t.futexWaitUncancelable = futexWaitUncancelable;
    t.futexWake = futexWake;
    t.now = now;
    break :v t;
};

extern "c" fn os_sync_wait_on_address(addr: *const anyopaque, value: u64, size: usize, flags: u32) c_int;
extern "c" fn os_sync_wait_on_address_with_timeout(addr: *const anyopaque, value: u64, size: usize, flags: u32, clockid: u32, timeout_ns: u64) c_int;
extern "c" fn os_sync_wake_by_address_any(addr: *const anyopaque, size: usize, flags: u32) c_int;
extern "c" fn os_sync_wake_by_address_all(addr: *const anyopaque, size: usize, flags: u32) c_int;

/// `OS_CLOCK_MACH_ABSOLUTE_TIME` of <os/clock.h>.
const os_clock_mach_absolute_time: u32 = 32;

fn futexWait(_: ?*anyopaque, ptr: *const u32, expected: u32, timeout: Io.Timeout) Io.Cancelable!void {
    const d = timeout.toDurationFromNow(io()) orelse {
        _ = os_sync_wait_on_address(ptr, expected, 4, 0);
        return;
    };
    const ns = d.raw.nanoseconds;
    if (ns <= 0) return;
    _ = os_sync_wait_on_address_with_timeout(ptr, expected, 4, 0, os_clock_mach_absolute_time, @intCast(@min(ns, std.math.maxInt(u64))));
}

fn futexWaitUncancelable(_: ?*anyopaque, ptr: *const u32, expected: u32) void {
    _ = os_sync_wait_on_address(ptr, expected, 4, 0);
}

fn futexWake(_: ?*anyopaque, ptr: *const u32, max_waiters: u32) void {
    if (max_waiters == 0) return;
    if (max_waiters == 1) {
        _ = os_sync_wake_by_address_any(ptr, 4, 0);
    } else {
        _ = os_sync_wake_by_address_all(ptr, 4, 0);
    }
}

fn now(_: ?*anyopaque, clock: Io.Clock) Io.Timestamp {
    var ts: std.c.timespec = undefined;
    if (std.c.clock_gettime(Io.Threaded.clockToPosix(clock), &ts) != 0) return .zero;
    return .{ .nanoseconds = @as(i96, ts.sec) * std.time.ns_per_s + ts.nsec };
}

test "procio: the clock moves forward" {
    const a = Io.Clock.awake.now(io());
    const b = Io.Clock.awake.now(io());
    try std.testing.expect(b.nanoseconds >= a.nanoseconds);
}
