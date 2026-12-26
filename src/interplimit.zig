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
//! The memory limit of a child (ztcl#2543) compares the bytes of the
//! spans of the heap that the child and its descendants took
//! (`Heap.Owner`) with the value of `interp limit PATH memory`. The
//! check runs at each memory point, after a collection. Over the limit,
//! the callback
//! runs in the interpreter that set it; when the child is still over the
//! limit after it, the current evaluation of the child ends with the
//! error `memory limit exceeded` (`TCL LIMIT MEMORY`).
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
const gc = @import("gc.zig");
const heap_mod = @import("heap.zig");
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
    /// The script runs. A limit that is met again in it does not run it
    /// a second time, as in Tcl. A new script starts with false.
    active: bool = false,
};

/// The function of the C handlers of a limit of an interpreter on
/// itself (`Tcl_LimitAddHandler` of libztcl): it gets the type, 1 for
/// commands and 2 for time, as the `TCL_LIMIT_*` bits.
pub const Native = *const fn (ctx: ?*anyopaque, kind: c_int) callconv(.c) void;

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
    /// The memory limit in bytes of `-value`, or null for the limit of
    /// the parent. `mem_set` is true once `interp limit memory` set it.
    mem_value: ?u64 = null,
    mem_set: bool = false,
    mem_gran: u32 = 1,
    mem_cb: Handler = .{},
    /// True while the callback of the memory limit runs.
    mem_busy: bool = false,
    /// The C handlers of a limit that the embedder set on the
    /// interpreter itself (`setSelf`).
    native: ?Native = null,
    native_ctx: ?*anyopaque = null,
};

/// True when the memory limit of `it` is one of `interp limit memory`.
pub fn memLimited(it: *const Interp) bool {
    const l = it.limits orelse return false;
    return l.mem_set and l.mem_value != null;
}

/// The interpreter of `it` and its ancestors, nearest first, that holds
/// more than the bytes of its limit of `interp limit memory`: the spans
/// of the heap that it and its descendants took. Null when none does.
pub fn overOf(it: *const Interp) ?*Interp {
    var x = it;
    while (x.parent) |p| : (x = p) {
        if (memLimited(x) and x.mem_own.?.held() > x.limits.?.mem_value.?) return @constCast(x);
    }
    return null;
}

pub fn memOver(it: *const Interp) bool {
    return overOf(it) != null;
}

/// Fails when the text of `v` cannot fit in a memory limit of `it` or of an
/// ancestor. A list can name one long string many times, so its text can be
/// much larger than the list. The text of a result comes after the script,
/// so without this check it went past the limit. The count makes no text and
/// stops at the limit.
pub fn textCheck(it: *Interp, v: Value) error{TclError}!void {
    if (v != .list and v != .series and v != .tensor) return;
    var x: *const Interp = it;
    while (x.parent) |p| : (x = p) {
        if (!memLimited(x)) continue;
        var room: Room = .{ .bytes = x.limits.?.mem_value.? };
        if (textFits(v, &room, 0)) continue;
        it.result = .{ .str = "memory limit exceeded" };
        it.err.code = .{ .str = "TCL LIMIT MEMORY" };
        it.err.active = false;
        return error.TclError;
    }
}

/// The end of a script of a child: makes the text of its result, or fails
/// when that text or the text of its error cannot fit in the limit.
pub fn resultText(it: *Interp, r: Error!Value) Error!Value {
    if (r) |v| {
        try textCheck(it, v);
        if (v == .list) _ = try it.str(v);
        return v;
    } else |e| {
        if (e == error.OutOfMemory) return e;
        try textCheck(it, it.result);
        try textCheck(it, it.err.code);
        return e;
    }
}

/// Takes the least bytes of the text of `v` from `room`: each item has one
/// byte or more and a space. False when they do not fit. A script can nest
/// lists to any depth, and each level is a call here, so the count stops
/// below `max_levels`. A list can also name one list many times, and the
/// count reads it each time, so it stops after `Room.items` items too. The
/// hard cap then stops the real text.
fn textFits(v: Value, room: *Room, level: u32) bool {
    if (room.items == 0) return true;
    room.items -= 1;
    const n: u64 = switch (v) {
        .str => |s| s.len,
        .series => |s| s.len *| 2 -| 1,
        .tensor => |x| @as(u64, x.count) *| 2 -| 1,
        .list => |l| blk: {
            if (l.obj.own_stamp == 0 and l.obj.str_for == l.len) break :blk l.obj.str.len;
            for (l.items(), 0..) |x, i| {
                if (room.items == 0) return true;
                if (i > 0 and !room.take(1)) return false;
                if (level < max_levels and !textFits(x, room, level + 1)) return false;
            }
            break :blk 0;
        },
        else => 1,
    };
    return room.take(n);
}

/// The most levels of a list that `textFits` reads.
const max_levels = 200;

/// What `textFits` can still take: bytes of text, and items to read.
const Room = struct {
    bytes: u64,
    items: u32 = 100_000,

    fn take(r: *Room, n: u64) bool {
        if (n > r.bytes) return false;
        r.bytes -= n;
        return true;
    }
};

/// Before a memory limit stops `it`: finds the memory that only the frames
/// of the caller of the child reach, and does not count it (`Owner.stray`).
///
/// The collector reads each word of the native stack as a possible pointer.
/// A frame of a caller has slots that it did not set, and one can hold an
/// old pointer to a list that the child dropped in an earlier call. What a
/// child holds is in its variables and in the frames below the first call
/// into it, so the words above that call say nothing about it (ztcl#2630).
/// The extra mark frees nothing, so it also leaves out the margin that a
/// collection has around each block (`heap.markStack`).
pub fn strayBytes(it: *Interp) void {
    if (!gc.native_scan or gc.precise) return;
    // Each limit of the chain gets its own look, as an inner child has a
    // deeper first call.
    while (overOf(it)) |x| {
        const own = x.mem_own.?;
        if (own.stray != 0 or x.entry_sp == 0) return;
        var look: Look = .{ .it = it, .top = x.entry_sp, .own = own };
        heap_mod.markOnly(it.heap, &look, Look.roots, Look.visit);
        if (own.stray == 0) return;
    }
}

const Look = struct {
    it: *Interp,
    top: usize,
    own: *heap_mod.Owner,

    fn roots(ctx: *anyopaque, h: *heap_mod.Heap) bool {
        const l: *Look = @ptrCast(@alignCast(ctx));
        return gc.markBelow(l.it, h, l.top);
    }

    fn visit(ctx: *anyopaque, h: *heap_mod.Heap) void {
        const l: *Look = @ptrCast(@alignCast(ctx));
        l.own.stray = heap_mod.unmarkedBytes(h, l.own);
    }
};

/// `it` is over a memory limit: runs the callback of the limit of
/// `interp limit memory` once, and gives true when no limit holds after
/// it.
pub fn memRaised(it: *Interp) Error!bool {
    const x = overOf(it) orelse return false;
    const l = x.limits.?;
    if (l.mem_busy) return false;
    const s = l.mem_cb.script orelse return false;
    const in = l.mem_cb.in orelse return false;
    l.mem_busy = true;
    defer if (x.limits) |m| {
        m.mem_busy = false;
    };
    try runHandler(x, in, s);
    // A callback that deletes the child stops it.
    if (x.doomed or x.limits != l) return false;
    return !it.overLimit() and !memOver(it);
}

fn backing(x: *Interp) std.mem.Allocator {
    return x.heap.backing;
}

/// Frees the limits of `x`, for `Interp.deinit`.
pub fn free(x: *Interp) void {
    const l = x.limits orelse return;
    if (l.cmd_cb.script) |s| backing(x).free(s);
    if (l.time_cb.script) |s| backing(x).free(s);
    if (l.mem_cb.script) |s| backing(x).free(s);
    backing(x).destroy(l);
    x.limits = null;
}

/// Drops each handler that runs in `gone` or below it, before `gone` is
/// freed. `root` is the root of the tree.
pub fn forget(root: *Interp, gone: *const Interp) void {
    for (root.kids.items) |k| {
        const l = k.limits orelse continue;
        inline for (.{ &l.cmd_cb, &l.time_cb, &l.mem_cb }) |h| {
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
            .commands => &l.cmd_cb,
            .time => &l.time_cb,
        };
        if (l.native) |f| f(l.native_ctx, if (h.kind == .commands) 1 else 2);
        if (!cb.active) if (cb.script) |s| if (cb.in) |in| {
            cb.active = true;
            defer if (h.at.limits == l) {
                cb.active = false;
            };
            try runHandler(it, in, s);
        };
        apply(it, it.compute_limit + it.lim_hold);
        if (it.compute_limit > 0) return;
        const again = find(it, it.lim_hold);
        if (!isHit(again)) {
            if (it.lim_hold > 0) return reached(it);
            return it.fail("compute limit reached", .{});
        }
        return failHit(it, again);
    }
    // An eval of an embedder on an interpreter that stays over its own
    // limit fails with no message, as in Tcl (TclLimitExceeded at the
    // start of Tcl_EvalObjv).
    if (h.at == it and it.self_limited) return it.failCode("NONE", "", .{});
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

/// True when the error that no script of `x` can catch comes from a limit
/// or a cancel of `x`, or of an interpreter above it, that does not count
/// for `loop`, whose event loop runs the script. The compute limit and the
/// memory limit of the embedder count for both.
pub fn stopsBelow(x: *Interp, loop: *const Interp) bool {
    if (loop.cancel_unwinding or loop.cancel_flags.load(.acquire) != 0) return false;
    const capped = x.heapRoot().counter.capped;
    var at: *Interp = x;
    while (!holds(at, loop)) {
        if (at.cancel_unwinding) return true;
        if (at.limits) |l| if (l.cmd_out or l.time_out) return true;
        if (capped) |o| if (at.mem_own) |own| if (o == own) return true;
        at = at.parent orelse return false;
    }
    return false;
}

/// True when `it` is `x` or an ancestor of it.
fn holds(it: *const Interp, x: *const Interp) bool {
    var at: ?*const Interp = x;
    while (at) |c| : (at = c.parent) if (c == it) return true;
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

// ---- The limits of an embedder on the interpreter itself ----

/// Sets the command limit (a value of `info cmdcount`) and the time
/// limit (milliseconds since 1970) of `it` on itself, for the
/// `Tcl_Limit*` functions of libztcl. Null takes a limit away. Each
/// eval of `it` from the embedder checks them (`enterSelf`), and a
/// change in a running eval takes effect at once.
pub fn setSelf(it: *Interp, cmd_value: ?u64, end_ms: ?i64, cmd_gran: u32, time_gran: u32, native: ?Native, ctx: ?*anyopaque) Error!void {
    if (cmd_value == null and end_ms == null and it.limits == null) return;
    const l = try limitsOf(it);
    if (l.value != cmd_value) l.cmd_out = false;
    if (l.end_ms != end_ms) {
        l.time_out = false;
        l.check_at = std.math.maxInt(u64);
    }
    l.value = cmd_value;
    l.end_ms = end_ms;
    l.cmd_gran = @max(cmd_gran, 1);
    l.time_gran = @max(time_gran, 1);
    l.native = native;
    l.native_ctx = ctx;
    if (it.self_limited) {
        const real = it.compute_limit + it.lim_hold;
        if (end_ms != null and l.check_at == std.math.maxInt(u64)) l.check_at = real;
        apply(it, real);
    }
}

/// The `TCL_LIMIT_*` bits of the limits of `it` that are exceeded.
pub fn selfOut(it: *const Interp) c_int {
    const l = it.limits orelse return 0;
    return @as(c_int, @intFromBool(l.cmd_out)) | @as(c_int, @intFromBool(l.time_out)) << 1;
}

/// The start of an eval of a root interpreter with limits on itself:
/// the limits hold back their units. Gives true when it did.
pub fn enterSelf(it: *Interp) bool {
    const l = it.limits orelse return false;
    if (it.parent != null or (l.value == null and l.end_ms == null)) return false;
    const real = it.compute_limit + it.lim_hold;
    started(it, real);
    it.self_limited = true;
    apply(it, real);
    return true;
}

/// The end of the eval of `enterSelf`: the units come back.
pub fn leaveSelf(it: *Interp) void {
    it.compute_limit += it.lim_hold;
    it.lim_hold = 0;
    it.self_limited = false;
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
    // The types `memory` and `channels` are of ztcl. The error keeps the text of Tcl.
    if (tw.len > 0 and std.mem.startsWith(u8, "memory", tw)) {
        if (target == it) return it.failCode("TCL OPERATION INTERP SELF", "limits on current interpreter inaccessible", .{});
        return memCmd(it, target, args[1..]);
    }
    if (comptime @hasField(@TypeOf(target.chans), "limit")) if (tw.len > 1 and std.mem.startsWith(u8, "channels", tw)) {
        if (target == it) return it.failCode("TCL OPERATION INTERP SELF", "limits on current interpreter inaccessible", .{});
        return chanCmd(it, target, args[1..]);
    };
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
            const g: i64 = try it.cInt(v);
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

/// `interp limit PATH memory ?-option value ...?`.
fn memCmd(it: *Interp, target: *Interp, opts: []const Value) Error!Value {
    const names: []const []const u8 = &.{ "-command", "-granularity", "-value" };
    for (opts, 0..) |o, k| {
        if (k % 2 == 1) continue;
        const w = try it.str(o);
        const i = pick(names, w) orelse return it.failCode("TCL LOOKUP INDEX option", "bad option \"{s}\": must be -command, -granularity, or -value", .{w});
        if (opts.len == 1) return memQuery(it, target, names[i]);
    }
    if (opts.len == 0) {
        var out: std.ArrayList(Value) = .empty;
        for (names) |n| {
            try out.append(it.alloc(), .{ .str = n });
            try out.append(it.alloc(), try memQuery(it, target, n));
        }
        return value.wrapList(it.alloc(), out.items);
    }
    if (opts.len % 2 == 1) {
        return it.failCode("TCL OPERATION INTERP LIMIT", "value missing for option \"{s}\"", .{try it.str(opts[opts.len - 1])});
    }
    var cb: ?[]const u8 = null;
    var gran: ?i64 = null;
    var val: ?Value = null;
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
        } else {
            if (try optInt(it, v, false)) |x| if (x < 0) return it.failCode("TCL OPERATION INTERP BADVALUE", "memory limit value must be at least 0", .{});
            val = v;
        }
    }
    const l = try limitsOf(target);
    if (val) |v| {
        l.mem_value = if (try optInt(it, v, false)) |x| @intCast(x) else null;
        l.mem_set = true;
        const cap: usize = if (l.mem_value) |m| @intCast(@min(m, std.math.maxInt(usize))) else std.math.maxInt(usize);
        if (target.mem_own) |o| o.limit = cap;
    }
    if (gran) |g| l.mem_gran = @intCast(@min(g, std.math.maxInt(u32)));
    if (cb) |s| try setHandler(it, target, &l.mem_cb, s);
    return Value.empty;
}

/// `interp limit PATH channels ?-value N?` (`chanlimit.zig`).
fn chanCmd(it: *Interp, target: *Interp, opts: []const Value) Error!Value {
    if (opts.len > 0) {
        const w = try it.str(opts[0]);
        if (pick(&.{"-value"}, w) == null) return it.failCode("TCL LOOKUP INDEX option", "bad option \"{s}\": must be -value", .{w});
    }
    const now: Value = if (target.chans.limit) |n| .{ .int = @intCast(n) } else Value.empty;
    if (opts.len == 0) return value.newList(it.alloc(), &.{ .{ .str = "-value" }, now });
    if (opts.len == 1) return now;
    if (opts.len > 2) return it.wrongArgs("interp limit path channels ?-value count?");
    const n = try optInt(it, opts[1], false);
    if (n) |x| if (x < 0) return it.failCode("TCL OPERATION INTERP BADVALUE", "channel limit value must be at least 0", .{});
    target.chans.limit = if (n) |x| std.math.cast(usize, x) orelse std.math.maxInt(u32) else null;
    return Value.empty;
}

fn memQuery(it: *Interp, target: *Interp, name: []const u8) Error!Value {
    const l: Limits = if (target.limits) |p| p.* else .{};
    if (eql(name, "-command")) return handlerValue(it, l.mem_cb);
    if (eql(name, "-granularity")) return .{ .int = l.mem_gran };
    if (l.mem_value) |v| return .{ .int = @intCast(@min(v, std.math.maxInt(i64))) };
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
