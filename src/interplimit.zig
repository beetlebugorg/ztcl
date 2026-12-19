//! `interp limit`: the command limit and the time limit of a child.
//!
//! The count of a child is its count of compute units, the value of
//! `info cmdcount` in the child, so the limit is deterministic and the
//! JIT stops at the same unit as the interpreter. A call chain shares
//! one counter of units: `child.enter` gives the counter to the child
//! and `child.leave` gives it back. The real count left is
//! `compute_limit + lim_hold`. A limit holds back the units below its
//! floor in `lim_hold`, so `compute_limit` reaches zero at the floor,
//! and the zero test that each command and each loop pass already makes
//! (`Interp.limitOut`) finds the limit. The fast path has no new test.
//!
//! The floor of an interpreter is the highest floor of the limits on the
//! chain of calls that `lim_prev` links: the interpreter, the one that
//! called it, and on up. A command limit has its floor where the count
//! of the child reaches the value. A time limit has a floor at each
//! check point: the clock is read there, at each `granularity` × 100
//! units. A call through an alias into an interpreter that is not below
//! the caller starts a new chain, and its units do not count in the
//! caller, as in Tcl.
//!
//! At the floor the callback of the limit runs in the interpreter that
//! set it, with no limit of the chain. When the limit is still exceeded
//! after it, the child gets an error that `catch` in the child cannot
//! stop (`compute_limit` stays zero), and each later command of the
//! child fails until the parent changes the limit.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("interp/interp.zig");
const value = @import("value.zig");
const child = @import("child.zig");
const Interp = interp.Interp;
const Value = value.Value;
const Error = interp.Error;

/// The units between two reads of the clock, for each step of the
/// granularity of a time limit.
const time_units = 100;

/// The most links of the chain that a walk follows. A call back into an
/// interpreter that runs makes a loop in the links.
const max_walk = 64;

const Kind = enum { commands, time };

const Handler = struct {
    script: ?[]u8 = null,
    /// The interpreter that runs the script: the one that set it.
    in: ?*Interp = null,
};

pub const Limits = struct {
    value: ?u64 = null,
    cmd_gran: u32 = 1,
    cmd_cb: Handler = .{},
    cmd_out: bool = false,
    /// The end, in milliseconds since 1970.
    end_ms: ?i64 = null,
    time_gran: u32 = 10,
    time_cb: Handler = .{},
    time_out: bool = false,
    /// The real count of units left at which the clock is read next.
    check_at: u64 = 0,
};

fn backing(x: *Interp) std.mem.Allocator {
    return x.heap.backing;
}

/// Frees the limits of `x`, for `Interp.deinit`.
pub fn free(x: *Interp) void {
    const l = x.limits orelse return;
    if (l.cmd_cb.script) |s| backing(x).free(s);
    if (l.time_cb.script) |s| backing(x).free(s);
    backing(x).destroy(l);
    x.limits = null;
}

/// Drops each handler that runs in `gone` or below it, before `gone` is
/// freed. `root` is the root of the tree.
pub fn forget(root: *Interp, gone: *const Interp) void {
    for (root.kids.items) |k| {
        const l = k.limits orelse continue;
        inline for (.{ &l.cmd_cb, &l.time_cb }) |h| {
            if (h.in) |in| if (below(gone, in)) {
                if (h.script) |s| backing(k).free(s);
                h.* = .{};
            };
        }
    }
}

fn below(top: *const Interp, x: *const Interp) bool {
    var cur: ?*const Interp = x;
    while (cur) |c| : (cur = c.parent) {
        if (c == top) return true;
    }
    return false;
}

/// The real count left at which a limit of `x` stops it, or 0.
fn floorOf(x: *const Interp, l: *const Limits) u64 {
    var f: u64 = 0;
    // `info cmdcount` adds `info_extra` to the real count: the value of
    // the limit is in its units.
    if (l.value) |v| f = (x.cmd_base +| x.info_extra) -| v;
    if (l.end_ms != null) f = @max(f, l.check_at);
    return f;
}

/// Sets `compute_limit` and `lim_hold` of `it` from the real count left.
pub fn apply(it: *Interp, real: u64) void {
    var f: u64 = 0;
    var x: ?*Interp = it;
    var n: u32 = 0;
    while (x) |c| : (x = c.lim_prev) {
        n += 1;
        if (n > max_walk) break;
        if (c.limits) |l| f = @max(f, floorOf(c, l));
    }
    const left = real -| f;
    it.compute_limit = left;
    it.lim_hold = real - left;
}

/// The start of a call into `x`: the first read of the clock of a time
/// limit is at the first unit.
pub fn started(x: *Interp, real: u64) void {
    const l = x.limits orelse return;
    if (l.end_ms != null) l.check_at = real;
}

const Hit = struct { at: *Interp, kind: Kind };

/// The limit of the chain of `it` that stops it at `real`. Reads the
/// clock at a check point of a time limit, and moves the point on.
fn find(it: *Interp, real: u64) Hit {
    var x: ?*Interp = it;
    var n: u32 = 0;
    while (x) |c| : (x = c.lim_prev) {
        n += 1;
        if (n > max_walk) break;
        const l = c.limits orelse continue;
        if (l.value) |v| if (c.cmd_base +| c.info_extra >= v and real <= (c.cmd_base +| c.info_extra) - v) return .{ .at = c, .kind = .commands };
        if (l.end_ms) |end| if (real <= l.check_at) {
            if (l.time_out or nowMs(c) >= end) return .{ .at = c, .kind = .time };
            l.check_at = real -| @as(u64, l.time_gran) * time_units;
        };
    }
    return .{ .at = it, .kind = .commands };
}

fn nowMs(x: *Interp) i64 {
    const h = x.hosts.clock orelse return std.math.maxInt(i64);
    return @divFloor(h.now(h.ctx), 1000);
}

fn isHit(h: Hit) bool {
    const l = h.at.limits orelse return false;
    return switch (h.kind) {
        .commands => l.value != null,
        .time => l.end_ms != null,
    };
}

fn failHit(it: *Interp, h: Hit) Error {
    const l = h.at.limits.?;
    switch (h.kind) {
        .commands => {
            l.cmd_out = true;
            return it.failCode("TCL LIMIT COMMANDS", "command count limit exceeded", .{});
        },
        .time => {
            l.time_out = true;
            return it.failCode("TCL LIMIT TIME", "time limit exceeded", .{});
        },
    }
}

/// `compute_limit` of `it` is zero and `lim_hold` is not: a limit of the
/// chain may stop it. Runs the callback of the limit, and gives back
/// with units to spend, or fails.
pub fn reached(it: *Interp) Error!void {
    const h = find(it, it.lim_hold);
    if (!isHit(h)) {
        apply(it, it.lim_hold);
        if (it.compute_limit > 0) return;
        return it.fail("compute limit reached", .{});
    }
    const l = h.at.limits.?;
    const out = switch (h.kind) {
        .commands => l.cmd_out,
        .time => l.time_out,
    };
    if (!out) {
        const cb = switch (h.kind) {
            .commands => l.cmd_cb,
            .time => l.time_cb,
        };
        if (cb.script) |s| if (cb.in) |in| try runHandler(it, in, s);
        apply(it, it.compute_limit + it.lim_hold);
        if (it.compute_limit > 0) return;
        const again = find(it, it.lim_hold);
        if (!isHit(again)) {
            if (it.lim_hold > 0) return reached(it);
            return it.fail("compute limit reached", .{});
        }
        return failHit(it, again);
    }
    return failHit(it, h);
}

/// The microseconds until the first time limit of the chain of `it` ends:
/// 0 for a limit that is over. Null with no time limit. A wait of the
/// event loop sleeps no longer than this, as in Tcl (tclTimer.c,
/// TimerDelay, and the timer of Tcl_LimitSetTime).
pub fn timeLeftUs(it: *Interp) ?i64 {
    var best: ?i64 = null;
    var x: ?*Interp = it;
    var n: u32 = 0;
    while (x) |c| : (x = c.lim_prev) {
        n += 1;
        if (n > max_walk) break;
        const l = c.limits orelse continue;
        const end = l.end_ms orelse continue;
        if (c.hosts.clock == null) continue;
        const left = if (l.time_out) 0 else @max((end -| nowMs(c)) *| 1000, 0);
        best = if (best) |b| @min(b, left) else left;
    }
    return best;
}

/// The check that Tcl makes when the timer of a time limit fires
/// (tclInterp.c, TimeLimitCallback): the clock is read at once, and
/// the callback of a limit that is over runs. True when a limit of the
/// chain is exceeded after it. The interpreter then fails each command,
/// as after the error of a limit.
pub fn fire(it: *Interp) bool {
    var over = false;
    var x: ?*Interp = it;
    var n: u32 = 0;
    while (x) |c| : (x = c.lim_prev) {
        n += 1;
        if (n > max_walk) break;
        const l = c.limits orelse continue;
        const end = l.end_ms orelse continue;
        if (c.hosts.clock == null) continue;
        if (l.time_out or nowMs(c) >= end) {
            l.check_at = std.math.maxInt(u64);
            over = true;
        }
    }
    if (!over) return false;
    // Act as at the floor of the limit.
    it.lim_hold = it.compute_limit + it.lim_hold;
    it.compute_limit = 0;
    it.limitOut() catch return true;
    return false;
}

/// True when a limit of the chain of `it` is exceeded, for the loops of
/// `vwait` and `update` (Tcl_LimitExceeded).
pub fn exceeded(it: *Interp) bool {
    var x: ?*Interp = it;
    var n: u32 = 0;
    while (x) |c| : (x = c.lim_prev) {
        n += 1;
        if (n > max_walk) break;
        const l = c.limits orelse continue;
        if (l.cmd_out or l.time_out) return true;
    }
    return false;
}

/// The error of a charge of many units that passes the floor of `it`.
pub fn failNow(it: *Interp) Error {
    const h = find(it, it.lim_hold);
    if (isHit(h)) return failHit(it, h);
    return it.fail("compute limit reached", .{});
}

/// Runs a handler script in `in` at its global level. An error of the
/// script goes nowhere, as a background error with no handler.
fn runHandler(it: *Interp, in: *Interp, script: []const u8) Error!void {
    // The script can delete the interpreter that holds it.
    const text = try it.alloc().dupe(u8, script);
    const frame = in.frame;
    const ns = in.ns;
    in.frame = &in.global;
    in.setNs("");
    defer {
        in.frame = frame;
        in.setNs(ns);
    }
    if (in == it) {
        _ = it.eval(text) catch |e| if (e == error.OutOfMemory) return e;
        return;
    }
    const s = child.enterOpen(it, in);
    const r = in.eval(text);
    child.leave(it, in, s);
    _ = r catch |e| if (e == error.OutOfMemory) return e;
}

// ---- The command ----

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

/// The index of `word` in `names`, by a unique prefix.
fn pick(names: []const []const u8, word: []const u8) ?usize {
    var hit: ?usize = null;
    for (names, 0..) |n, i| {
        if (eql(n, word)) return i;
        if (word.len > 0 and std.mem.startsWith(u8, n, word)) {
            if (hit != null) return null;
            hit = i;
        }
    }
    return hit;
}

fn limitsOf(x: *Interp) Error!*Limits {
    if (x.limits) |l| return l;
    const l = try backing(x).create(Limits);
    l.* = .{};
    x.limits = l;
    return l;
}

fn handlerValue(it: *Interp, h: Handler) Error!Value {
    return .{ .str = try it.alloc().dupe(u8, h.script orelse "") };
}

/// An empty value or an integer. `get_int` gives the error codes of
/// Tcl_GetIntFromObj in Tcl 8.6, as Tcl reads all but -seconds with it.
fn optInt(it: *Interp, v: Value, get_int: bool) Error!?i64 {
    if ((try it.str(v)).len == 0) return null;
    return if (get_int) try it.int86(v) else try it.int(v);
}

/// `interp limit path limitType ?-option value ...?` and
/// `child limit limitType ?-option value ...?`: `args` starts with the
/// type. `usage` is the text of the error of a wrong count.
pub fn cmd(it: *Interp, target: *Interp, args: []const Value, comptime usage: []const u8) Error!Value {
    if (args.len < 1) return it.wrongArgs(usage);
    const tw = try it.str(args[0]);
    const kind: Kind = switch (pick(&.{ "commands", "time" }, tw) orelse
        return it.failCode("TCL LOOKUP INDEX {limit type}", "bad limit type \"{s}\": must be commands or time", .{tw})) {
        0 => .commands,
        else => .time,
    };
    if (target == it) return it.failCode("TCL OPERATION INTERP SELF", "limits on current interpreter inaccessible", .{});
    const opts = args[1..];
    const names: []const []const u8 = switch (kind) {
        .commands => &.{ "-command", "-granularity", "-value" },
        .time => &.{ "-command", "-granularity", "-milliseconds", "-seconds" },
    };
    const must = switch (kind) {
        .commands => "-command, -granularity, or -value",
        .time => "-command, -granularity, -milliseconds, or -seconds",
    };
    var idx: [4]usize = undefined;
    for (opts, 0..) |o, k| {
        if (k % 2 == 1) continue;
        const w = try it.str(o);
        idx[0] = pick(names, w) orelse return it.failCode("TCL LOOKUP INDEX option", "bad option \"{s}\": must be {s}", .{ w, must });
        if (opts.len == 1) return query(it, target, kind, names[idx[0]]);
    }
    if (opts.len == 0) {
        var out: std.ArrayList(Value) = .empty;
        for (names) |n| {
            try out.append(it.alloc(), .{ .str = n });
            try out.append(it.alloc(), try query(it, target, kind, n));
        }
        return value.wrapList(it.alloc(), out.items);
    }
    if (opts.len % 2 == 1) {
        return it.failCode("TCL OPERATION INTERP LIMIT", "value missing for option \"{s}\"", .{try it.str(opts[opts.len - 1])});
    }
    // Each value is checked before any change.
    var cb: ?[]const u8 = null;
    var gran: ?i64 = null;
    var val: ?Value = null;
    var secs: ?Value = null;
    var ms: ?Value = null;
    var k: usize = 0;
    while (k < opts.len) : (k += 2) {
        const n = names[pick(names, try it.str(opts[k])).?];
        const v = opts[k + 1];
        if (eql(n, "-command")) {
            cb = try it.str(v);
        } else if (eql(n, "-granularity")) {
            const g = try it.int86(v);
            if (g < 1) return it.failCode("TCL OPERATION INTERP BADVALUE", "granularity must be at least 1", .{});
            gran = g;
        } else if (eql(n, "-value")) {
            if (try optInt(it, v, true)) |x| if (x < 0) return it.failCode("TCL OPERATION INTERP BADVALUE", "command limit value must be at least 0", .{});
            val = v;
        } else if (eql(n, "-seconds")) {
            if (try optInt(it, v, false)) |x| if (x < 0) {
                if (it.tcl9()) return it.failCode("TCL OPERATION INTERP BADVALUE", "seconds must be non-negative", .{});
                return it.failCode("TCL OPERATION INTERP BADVALUE", "seconds must be at least 0", .{});
            };
            secs = v;
        } else {
            if (try optInt(it, v, true)) |x| if (x < 0) {
                if (it.tcl9()) return it.failCode("TCL OPERATION INTERP BADVALUE", "milliseconds must be non-negative", .{});
                return it.failCode("TCL OPERATION INTERP BADVALUE", "milliseconds must be at least 0", .{});
            };
            ms = v;
        }
    }
    const l = try limitsOf(target);
    switch (kind) {
        .commands => {
            if (val) |v| {
                l.value = if (try optInt(it, v, true)) |x| @intCast(x) else null;
                l.cmd_out = false;
            }
            if (gran) |g| l.cmd_gran = @intCast(@min(g, std.math.maxInt(u32)));
            if (cb) |s| try setHandler(it, target, &l.cmd_cb, s);
        },
        .time => {
            if (secs != null or ms != null) {
                const s_in = if (secs) |v| try optInt(it, v, false) else null;
                const m_in = if (ms) |v| try optInt(it, v, true) else null;
                if (secs != null and s_in == null) {
                    if (m_in != null) return it.failCode("TCL OPERATION INTERP BADUSAGE", "may only set -milliseconds if -seconds is not also being reset", .{});
                    l.end_ms = null;
                } else if (secs == null and m_in != null and l.end_ms == null) {
                    return it.failCode("TCL OPERATION INTERP BADUSAGE", "may only set -milliseconds if -seconds is also being set", .{});
                } else if (secs == null and m_in == null) {
                    // `-milliseconds {}` keeps the whole seconds.
                    if (l.end_ms) |e| l.end_ms = e - @mod(e, 1000);
                } else {
                    if (it.hosts.clock == null and target.hosts.clock == null) return it.fail("the embedder gave no clock", .{});
                    const base = if (s_in) |x| x *| 1000 else l.end_ms.? - @mod(l.end_ms.?, 1000);
                    l.end_ms = base +| (m_in orelse 0);
                }
                l.time_out = false;
                l.check_at = std.math.maxInt(u64);
            }
            if (gran) |g| l.time_gran = @intCast(@min(g, std.math.maxInt(u32)));
            if (cb) |s| try setHandler(it, target, &l.time_cb, s);
        },
    }
    return Value.empty;
}

fn setHandler(it: *Interp, target: *Interp, h: *Handler, script: []const u8) Error!void {
    if (h.script) |s| backing(target).free(s);
    h.* = .{};
    if (script.len == 0) return;
    h.script = try backing(target).dupe(u8, script);
    h.in = it;
}

fn query(it: *Interp, target: *Interp, kind: Kind, name: []const u8) Error!Value {
    const l: Limits = if (target.limits) |p| p.* else .{};
    switch (kind) {
        .commands => {
            if (eql(name, "-command")) return handlerValue(it, l.cmd_cb);
            if (eql(name, "-granularity")) return .{ .int = l.cmd_gran };
            if (l.value) |v| return .{ .int = @intCast(@min(v, std.math.maxInt(i64))) };
            return Value.empty;
        },
        .time => {
            if (eql(name, "-command")) return handlerValue(it, l.time_cb);
            if (eql(name, "-granularity")) return .{ .int = l.time_gran };
            const e = l.end_ms orelse return Value.empty;
            if (eql(name, "-seconds")) return .{ .int = @divFloor(e, 1000) };
            return .{ .int = @mod(e, 1000) };
        },
    }
}
