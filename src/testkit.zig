//! Helpers of the unit tests of several files: the result of a script
//! as text, and a fake clock of the event loop.
//!
//! `eval` prints the script and its error when the script fails, so the
//! log of a failed test shows which script failed. The fake clock starts
//! at 0 and moves only when the event loop sleeps, so a test of timers
//! runs at once and gives the same result each time. The tests of one
//! process run one at a time, so they share the clock: a test that reads
//! it sets it to 0 first.
//!
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const Interp = @import("interp.zig").Interp;

/// The result of `script` as text.
pub fn eval(it: *Interp, script: []const u8) ![]const u8 {
    const v = it.eval(script) catch |e| {
        std.debug.print("error in {s}: {s}\n", .{ script, it.str(it.result) catch "" });
        return e;
    };
    return it.str(v);
}

/// The time of the fake clock, in microseconds.
pub var clock: i64 = 0;

pub fn now(_: ?*anyopaque) i64 {
    return clock;
}

pub fn sleep(_: ?*anyopaque, micros: i64) void {
    clock += micros;
}

/// Gives `it` the fake clock as the clock of its event loop.
pub fn fakeEvents(it: *Interp) void {
    it.event_host = .{ .now = now, .sleep = sleep };
}
