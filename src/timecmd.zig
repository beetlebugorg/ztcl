//! The commands `time` and `timerate` of the capability `clock`. Each
//! one runs a script and reads the clock of the host (`clock.nowMicros`)
//! before and after it: `time` gives the mean of a count of runs, and
//! `timerate` runs for a time and gives the rate, less the overhead of
//! an empty script.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("interp/interp.zig");
const value = @import("value.zig");
const clock = @import("clock.zig");
const Value = value.Value;
const Interp = interp.Interp;
const Cmd = interp.Cmd;
const Error = interp.Error;
const nowMicros = clock.nowMicros;
const step = @import("cmds.zig").step;

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

/// `time script ?count?`: the mean time of a script in microseconds.
pub fn cmdTime(it: *Interp, argv: []const Value, cmd: ?*Cmd) Error!Value {
    if (argv.len != 2 and argv.len != 3) return it.wrongArgs("time command ?count?");
    const count: i64 = if (argv.len == 3) try it.int86(argv[2]) else 1;
    const script = try it.scriptOf(argv, 1, cmd);
    const start = try nowMicros(it);
    var i: i64 = 0;
    // Tcl does not compile `time`: its script is an evaluation.
    while (i < count) : (i += 1) {
        // Each pass of a loop is one compute unit: an empty script has
        // no command that uses one.
        try step(it);
        _ = it.evalScript(script) catch |e| {
            if (e == error.TclError) it.endEvaluation();
            return e;
        };
    }
    const total = (try nowMicros(it)) - start;
    const a = it.alloc();
    if (count <= 0) return .{ .str = "0 microseconds per iteration" };
    if (@rem(total, count) == 0) return .{ .str = try std.fmt.allocPrint(a, "{d} microseconds per iteration", .{@divTrunc(total, count)}) };
    const mean = @as(f64, @floatFromInt(total)) / @as(f64, @floatFromInt(count));
    return .{ .str = try std.fmt.allocPrint(a, "{d:.2} microseconds per iteration", .{mean}) };
}

/// `timerate ?-direct? ?-calibrate? ?-overhead double? command ?time
/// ?max-count??`: runs a script until a time in milliseconds ends, and
/// gives the mean time, the count, the rate, and the net time.
pub fn cmdTimerate(it: *Interp, argv: []const Value, cmd: ?*Cmd) Error!Value {
    const usage = "timerate ?-direct? ?-calibrate? ?-overhead double? command ?time ?max-count??";
    const a = it.alloc();
    var i: usize = 1;
    var overhead: ?f64 = null;
    var calibrate = false;
    while (i < argv.len) : (i += 1) {
        const o = try it.str(argv[i]);
        if (eql(o, "-direct")) continue;
        if (eql(o, "-calibrate")) {
            calibrate = true;
            continue;
        }
        if (eql(o, "-overhead")) {
            i += 1;
            if (i >= argv.len) return it.wrongArgs(usage);
            overhead = try it.real(argv[i]);
            continue;
        }
        if (eql(o, "--")) i += 1;
        break;
    }
    const rest = argv[i..];
    if (rest.len < 1 or rest.len > 3) return it.wrongArgs(usage);
    var limit_ms: i64 = 1000;
    var max_count: i64 = std.math.maxInt(i64);
    if (rest.len >= 2) limit_ms = try it.int(rest[1]);
    if (rest.len == 3) max_count = try it.int(rest[2]);
    const script = try it.scriptOf(argv, i, cmd);
    const st = &it.clock;
    const start = try nowMicros(it);
    const limit_us = limit_ms *| 1000;
    var count: i64 = 0;
    while (count < max_count) {
        count += 1;
        try step(it);
        _ = it.evalScript(script) catch |e| switch (e) {
            error.TclBreak => break,
            error.TclContinue => {},
            else => {
                if (e == error.TclError) it.endEvaluation();
                return e;
            },
        };
        const spent = (try nowMicros(it)) - start;
        if (spent >= limit_us) break;
        // Stop when the time that is left is shorter than the mean time
        // of a run. The mean of all runs, and not the time of the last
        // one, keeps one slow run, such as a run that the system paused,
        // from ending the measure early.
        const mean = @as(f64, @floatFromInt(spent)) / @as(f64, @floatFromInt(count));
        if (@as(f64, @floatFromInt(limit_us - spent)) < mean * 0.975) break;
    }
    if (count == 0) return .{ .str = "0 \u{b5}s/# 0 # 0 #/sec 0 net-ms" };
    const total: f64 = @floatFromInt((try nowMicros(it)) - start);
    const n: f64 = @floatFromInt(count);
    if (calibrate) {
        // -calibrate measures the overhead of one run of SCRIPT, usually
        // an empty script, and keeps it for the next calls.
        const each = total / n;
        st.timerate_overhead = each;
        const rate: f64 = if (total > 0) n * 1e6 / total else 1e6;
        return .{ .str = try std.fmt.allocPrint(a, "{d} \u{b5}s/#-overhead {d:.6} \u{b5}s/# {d} # {d:.0} #/sec", .{ each, each, count, rate }) };
    }
    const ovh = overhead orelse st.timerate_overhead;
    const net = @max(total - ovh * n, 0);
    const each = net / n;
    const rate: f64 = if (net > 0) n * 1e6 / net else 1e6;
    return .{ .str = try std.fmt.allocPrint(a, "{d:.6} \u{b5}s/# {d} # {d:.3} #/sec {d:.3} net-ms", .{ each, count, rate, net / 1000 }) };
}
