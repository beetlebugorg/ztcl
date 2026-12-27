//! The optional event loop (capability `event`): `after`, `vwait`,
//! `update`, and `fileevent`.
//!
//! One loop serves an interpreter and its children. The state has a
//! list of timers, a list of idle scripts, and a list of channels with
//! a handler. One pass of the loop (`doOne`) does these steps:
//!
//! 1. It waits until a timer is due or a descriptor is ready. The wait
//!    is 0 when a caller does not wait or when an idle script exists.
//! 2. It runs the handlers of the channels that are ready. When both
//!    handlers of a channel can run, the one that was added last is first.
//! 3. It runs the timers that are due, oldest due time first. A timer
//!    that a script makes during the pass runs in a later pass.
//! 4. When steps 2 and 3 ran no script, it runs the idle scripts that
//!    existed at the start of the step.
//!
//! Each script runs at the global level of its interpreter. An error
//! goes to the background error handler as an idle script. The time
//! comes from `Interp.hosts.event`, a callback of the embedder.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("interp/interp.zig");
const value = @import("value.zig");
const cmds = @import("cmds.zig");
const child = @import("child.zig");
const chan = @import("chan.zig");
const trace = @import("trace.zig");
const sys = @import("sys.zig");
const thread = @import("thread.zig");
const limit = @import("interplimit.zig");
const Value = value.Value;
const Interp = interp.Interp;
const Cmd = interp.Cmd;
const Error = interp.Error;

pub const Host = struct {
    ctx: ?*anyopaque = null,
    /// Microseconds on a clock that does not go back.
    now: *const fn (ctx: ?*anyopaque) i64,
    /// Blocks for a count of microseconds. Null when the host runs the
    /// events from its own loop (`ztcl-host.wasm`): then `vwait` and
    /// `after ms` with no script give an error.
    sleep: ?*const fn (ctx: ?*anyopaque, micros: i64) void,
    /// One pass of the loop of the host, which may wait for an event, in
    /// place of `doOne(it, true, false)` in `vwait` of Tcl 9.1. Gives
    /// false when no event can come. Null: the loop of ztcl. A host with
    /// a loop of its own, such as the windows of ztk, sets it, and its
    /// pass calls `doOne(it, false, false)` while `hasWatches` is true.
    step: ?*const fn (ctx: ?*anyopaque, it: *Interp) Error!bool = null,
};

/// The microseconds of the next event of the loop of `it`: the time of
/// the oldest timer, or the time now when an idle script exists. Null
/// when the loop has no event.
pub fn nextDue(it: *Interp) Error!?i64 {
    const s = it.events orelse return null;
    if (s.idles.items.len > 0) return try now(it);
    return if (s.timers.first()) |t| t.at else null;
}

const BgError = struct { msg: []const u8, opts: []const u8, info: []const u8, ecode: []const u8, code: i64 };

const Timer = struct {
    id: u64,
    it: *Interp,
    script: []const u8,
    at: i64 = 0,
    idle: bool = false,
    /// The wall clock time of `timer at` in microseconds; null for a monotonic timer.
    wall: ?i64 = null,
    /// A pending background error. It is an idle entry with no script.
    bg: ?BgError = null,
    /// A step of a task of `chan.zig` in place of a script, such as a
    /// background `fcopy`. `after info` does not list it.
    step: ?*const fn (it: *Interp, ctx: *anyopaque) Error!void = null,
    ctx: *anyopaque = undefined,
    /// The script as a value, when it holds a command value
    /// (`Interp.holdsCommandValue`): its text alone does not run it. The
    /// interpreter holds it until the timer runs or goes.
    held: ?Value = null,
    /// The place in `Timers.heap`, while the timer waits there.
    at_heap: usize = 0,
};

/// The timers that wait. A turn of the loop reads the first timer and
/// the due ones only, so its time does not grow with the timers that wait.
const Timers = struct {
    /// The timers in the order in which they were made, which `after info`
    /// shows and `after cancel SCRIPT` follows. The ids grow in it.
    items: std.ArrayList(*Timer) = .empty,
    /// The same timers as a binary heap: no timer is due before its parent,
    /// which is the entry at `(i - 1) / 2`.
    heap: std.ArrayList(*Timer) = .empty,
    /// The count of the timers whose script looks like an id (`after#...`).
    /// `after cancel ID` has to read all scripts only when there is one.
    id_scripts: usize = 0,

    fn looksLikeId(text: []const u8) bool {
        return std.mem.startsWith(u8, text, "after#");
    }

    /// The order in which two timers run.
    fn before(_: void, x: *Timer, y: *Timer) bool {
        return if (x.at != y.at) x.at < y.at else x.id < y.id;
    }

    fn first(l: *const Timers) ?*Timer {
        return if (l.heap.items.len > 0) l.heap.items[0] else null;
    }

    fn append(l: *Timers, a: std.mem.Allocator, t: *Timer) !void {
        try l.items.ensureUnusedCapacity(a, 1);
        try l.heap.append(a, t);
        l.items.appendAssumeCapacity(t);
        l.up(l.heap.items.len - 1, t);
        if (looksLikeId(t.script)) l.id_scripts += 1;
    }

    /// Puts `t` at the free place `from` or above it.
    fn up(l: *Timers, from: usize, t: *Timer) void {
        const h = l.heap.items;
        var i = from;
        while (i > 0 and before({}, t, h[(i - 1) / 2])) : (i = (i - 1) / 2) {
            h[i] = h[(i - 1) / 2];
            h[i].at_heap = i;
        }
        h[i] = t;
        t.at_heap = i;
    }

    /// Puts `t` at the free place `from` or below it.
    fn down(l: *Timers, from: usize, t: *Timer) void {
        const h = l.heap.items;
        var i = from;
        while (2 * i + 1 < h.len) {
            var k = 2 * i + 1;
            if (k + 1 < h.len and before({}, h[k + 1], h[k])) k += 1;
            if (!before({}, h[k], t)) break;
            h[i] = h[k];
            h[i].at_heap = i;
            i = k;
        }
        h[i] = t;
        t.at_heap = i;
    }

    /// The place of the timer with the id `id` in `items`.
    fn find(l: *const Timers, id: u64) ?usize {
        const i = std.sort.lowerBound(*Timer, l.items.items, id, struct {
            fn f(want: u64, t: *Timer) std.math.Order {
                return std.math.order(want, t.id);
            }
        }.f);
        return if (i < l.items.items.len and l.items.items[i].id == id) i else null;
    }

    /// Takes the timer out. False when it does not wait any more.
    fn remove(l: *Timers, t: *Timer) bool {
        const i = l.find(t.id) orelse return false;
        _ = l.items.orderedRemove(i);
        if (looksLikeId(t.script)) l.id_scripts -= 1;
        const at = t.at_heap;
        const last = l.heap.pop().?;
        if (last == t) return true;
        if (at > 0 and before({}, last, l.heap.items[(at - 1) / 2])) l.up(at, last) else l.down(at, last);
        return true;
    }

    /// Adds the timers that are due at `t_now` to `out`, from the place `i`
    /// of the heap down.
    fn due(l: *const Timers, a: std.mem.Allocator, i: usize, t_now: i64, out: *std.ArrayList(*Timer)) !void {
        const h = l.heap.items;
        if (i >= h.len or h[i].at > t_now) return;
        try out.append(a, h[i]);
        try l.due(a, 2 * i + 1, t_now, out);
        try l.due(a, 2 * i + 2, t_now, out);
    }
};

/// Runs `step` with `ctx` after `ms` milliseconds.
pub fn later(it: *Interp, ms: i64, step: *const fn (it: *Interp, ctx: *anyopaque) Error!void, ctx: *anyopaque) Error!void {
    _ = try laterTimer(it, ms, step, ctx);
}

fn laterTimer(it: *Interp, ms: i64, step: *const fn (it: *Interp, ctx: *anyopaque) Error!void, ctx: *anyopaque) Error!*Timer {
    const s = try state(it);
    const t = try s.a.create(Timer);
    t.* = .{ .id = s.next_id, .it = it, .script = "", .at = try now(it) + ms * 1000, .step = step, .ctx = ctx };
    s.next_id += 1;
    try s.timers.append(s.a, t);
    return t;
}

/// A channel with a handler: the interpreter and the channel name.
pub const Watch = struct { it: *Interp, name: []const u8 };

/// One event of the queue of the loop, as an event of Tcl_QueueEvent: the
/// timers that were due at one time, or one channel with a handler to run.
const Queued = union(enum) {
    timers: []*Timer,
    chan: struct { w: Watch, read: bool, write: bool },
    soft: Watch,
    ext: Watch,
    device,
    /// The messages of Windows of a DDE server or call (`dde.zig`).
    dde,
    /// The keys of the terminal.
    tty,
};

pub const State = struct {
    /// The events that a check of the sources found and that did not run
    /// yet. `doOne` runs one of them for each call, as Tcl_DoOneEvent
    /// does, so `vwait` sees its variable after each handler.
    queue: std.ArrayList(Queued) = .empty,
    timers: Timers = .{},
    idles: std.ArrayList(*Timer) = .empty,
    watches: std.ArrayList(Watch) = .empty,
    next_id: u64 = 0,
    a: std.mem.Allocator,
    /// The interpreter of a thread whose message queue is a source of
    /// the loop (capability `thread`).
    thread_it: ?*Interp = null,
    /// The kinds of events that a `vwait` of Tcl 9.1 holds back.
    mask: Mask = .{},
    /// The channels of `vwait -readable` and `-writable`.
    probes: std.ArrayList(Probe) = .empty,
    /// The reader of the keys of the terminal, or null.
    tty: ?Tty = null,
    /// The interpreter that runs the innermost `doOne`. Its loop also runs
    /// the scripts of its parent and of its children.
    loop: ?*Interp = null,
};

/// The reader of the keys of the terminal: `ztcl::lineedit -async`.
pub const Tty = struct {
    it: *Interp,
    ctx: *anyopaque,
    /// The descriptor of the input, or null when the loop must not wait
    /// for it now: on the console of Windows, and while `run` would read
    /// nothing. Then `wait` is the time between two calls of `run`.
    fd: *const fn (ctx: *anyopaque) ?i32,
    /// The most microseconds until the next call of `run`.
    wait: *const fn (ctx: *anyopaque) i64,
    /// Reads the keys that are there, with no wait. True when a script ran
    /// or the line changed.
    run: *const fn (it: *Interp, ctx: *anyopaque) Error!bool,
};

/// Sets the reader of the terminal, or takes it away with null.
pub fn setTty(it: *Interp, t: ?Tty) Error!void {
    (try state(it)).tty = t;
}

/// The kinds of events that the loop holds back: true holds them.
pub const Mask = struct { files: bool = false, timers: bool = false, idle: bool = false };

/// A channel that a `vwait` waits on: `hit` turns true when it can
/// read, or write.
pub const Probe = struct { it: *Interp, name: []const u8, write: bool, hit: *bool };

/// True when channels have handlers of `fileevent`, a `vwait` waits on
/// a channel or has a time limit, or a watch of `ztcl::device` is active. An embedder with a loop of its own calls
/// `doOne(it, false, false)` in each pass then, so the handlers and the
/// scripts of the readings run.
pub fn hasWatches(it: *Interp) bool {
    if (@import("device.zig").active(it)) return true;
    const s = it.events orelse blk: {
        var root = it;
        while (root.parent) |p| root = p;
        break :blk root.events orelse return false;
    };
    return s.watches.items.len > 0 or s.probes.items.len > 0 or s.timers.first() != null or s.tty != null;
}

/// Makes the message queue of the thread of `it` a source of the loop.
pub fn setSource(it: *Interp) std.mem.Allocator.Error!void {
    const s = state(it) catch return error.OutOfMemory;
    s.thread_it = it;
}

/// The thread interpreter whose queue a pass of `it` serves, or null.
fn source(s: *State, it: *Interp) ?*Interp {
    if (comptime !thread.supported) return null;
    const x = s.thread_it orelse return null;
    return if (x == it) x else null;
}

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

fn state(it: *Interp) Error!*State {
    if (it.events) |s| return s;
    var root = it;
    while (root.parent) |p| root = p;
    if (root.events == null) {
        const s = try root.alloc().create(State);
        s.* = .{ .a = root.alloc() };
        root.events = s;
    }
    it.events = root.events;
    return it.events.?;
}

fn now(it: *Interp) Error!i64 {
    const h = it.hosts.event orelse return it.fail("the embedder gave no event clock", .{});
    return @import("tape.zig").time(it, .ticks, h.ctx, h.now);
}

/// The microseconds of the monotonic clock, for `clock monotonic`.
pub fn monotonicMicros(it: *Interp) Error!i64 {
    return now(it);
}

/// Removes the events of an interpreter that ends.
pub fn forget(it: *Interp) void {
    const s = it.events orelse return;
    var i: usize = 0;
    while (i < s.timers.items.items.len) {
        const t = s.timers.items.items[i];
        if (t.it != it or !s.timers.remove(t)) i += 1;
    }
    i = 0;
    while (i < s.idles.items.len) {
        if (s.idles.items[i].it == it) _ = s.idles.orderedRemove(i) else i += 1;
    }
    i = 0;
    while (i < s.watches.items.len) {
        if (s.watches.items[i].it == it) _ = s.watches.orderedRemove(i) else i += 1;
    }
    if (s.tty) |t| if (t.it == it) {
        s.tty = null;
    };
    it.events = null;
}

/// Adds a channel to the loop. The call does nothing for a known one.
pub fn watch(it: *Interp, name: []const u8) Error!void {
    const s = try state(it);
    for (s.watches.items) |w| if (w.it == it and eql(w.name, name)) return;
    try s.watches.append(s.a, .{ .it = it, .name = name });
}

pub fn unwatch(it: *Interp, name: []const u8) void {
    const s = it.events orelse return;
    for (s.watches.items, 0..) |w, i| {
        if (w.it == it and eql(w.name, name)) {
            _ = s.watches.orderedRemove(i);
            return;
        }
    }
}

/// Runs a script at the global level of `x`. `cur` is the interpreter
/// that runs the loop. Gives null when the script deleted `x`: the
/// memory of `x` is free then, and the result is gone with it.
pub fn runGlobal(cur: *Interp, x: *Interp, text: []const u8) Error!?cmds.Caught {
    return runGlobalOf(cur, x, text, null, false);
}

/// `held` is a value of `Interp.hold` that has the script. Its hold ends
/// here, before `leave` can free `x`.
///
/// With `unit`, the run uses one compute unit of its own. The callback of
/// a limit can delete `x` there, or close the channel that has `text`. So
/// the unit comes after `within` holds `x`, and after the script has its
/// own copy of the text.
fn runGlobalOf(cur: *Interp, x: *Interp, text: []const u8, held: ?Value, unit: bool) Error!?cmds.Caught {
    const c = try within(cur, x, caughtGlobal, .{ x, text, held, unit });
    // `within` of a caller still has the memory of `x`. A deleted
    // interpreter has no result and no background error.
    return if (x == cur and deleted(x)) null else c;
}

/// True when a script deleted `x` or an interpreter above it.
pub fn deleted(x: *const Interp) bool {
    var up: ?*const Interp = x;
    while (up) |u| : (up = u.parent) {
        if (u.doomed) return true;
    }
    return false;
}

fn caughtGlobal(x: *Interp, text: []const u8, held: ?Value, unit: bool) Error!cmds.Caught {
    const frame = x.frame;
    const ns = x.ns;
    x.frame = &x.global;
    x.setNs("");
    defer {
        x.frame = frame;
        x.setNs(ns);
    }
    defer if (held) |v| x.release(v);
    const script = if (held) |v| x.heldScript(v) else x.scriptOfText(text);
    return caughtStep(x, script, unit) catch |e| {
        // A limit or a cancel of `x` alone ends the script, and not the loop
        // of another interpreter: the error is one of the background.
        const loop = (x.events orelse return e).loop orelse return e;
        if (e != error.TclError and x.heap.capped == null) return e;
        if (!@import("interplimit.zig").stopsBelow(x, loop)) return e;
        const msg: Value = if (e == error.TclError) .{ .str = try x.str(x.result) } else .{ .str = "memory limit exceeded" };
        const code: Value = if (e == error.TclError) x.err.code else .{ .str = "TCL LIMIT MEMORY" };
        x.err.active = false;
        return .{ .code = 1, .res = msg, .error_code = code, .error_info = msg, .stopped = true };
    };
}

fn caughtStep(x: *Interp, script: Error!*interp.Script, unit: bool) Error!cmds.Caught {
    if (unit) try cmds.step(x);
    return cmds.runCaught(x, script);
}

/// Calls `f` with `args`, which works in `x` and can run its scripts.
/// `cur` is the interpreter that runs the loop. Gives null when a script
/// deleted `x`: the memory of `x` is free then.
pub fn within(cur: *Interp, x: *Interp, comptime f: anytype, args: anytype) Within(@TypeOf(f)) {
    if (x == cur) {
        // A host that runs the loop itself is in no `evalTop` of `x`.
        const octal_zero = value.octal_zero;
        const list_join_halves = value.list_join_halves;
        defer value.octal_zero = octal_zero;
        defer value.list_join_halves = list_join_halves;
        value.octal_zero = !x.tcl9();
        value.list_join_halves = x.tcl == .v8_6;
        return try @call(.auto, f, args);
    }
    const s = child.enter(cur, x);
    const r = @call(.auto, f, args);
    // `leave` frees a deleted interpreter when its last call ends.
    const gone = deleted(x);
    // The error that stops the script of a deleted interpreter is no
    // error of the loop, as in Tcl.
    const failure: ?Error = if (r) |_| null else |e| if (e == error.OutOfMemory) e else if (gone) null else child.passError(cur, x, e);
    child.leave(cur, x, s);
    if (failure) |e| return e;
    if (gone) return null;
    return r catch unreachable;
}

fn Within(comptime F: type) type {
    return Error!?@typeInfo(@typeInfo(F).@"fn".return_type.?).error_union.payload;
}

/// Queues a background error of `x`: the end of an event script with a
/// code that is not `ok`.
pub fn background(x: *Interp, c: cmds.Caught) Error!void {
    const s = try state(x);
    const a = x.alloc();
    const t = try s.a.create(Timer);
    var opt = try c.options(x);
    // The options of a code that is no error have no trace of their own.
    // The handler gets the result and the line of the event, as in Tcl.
    const has_info = (try x.str(c.error_info)).len > 0;
    if (c.code != 1 and has_info) {
        opt = try value.newList(a, try std.mem.concat(a, Value, &.{ try x.list(opt), &.{ .{ .str = "-errorinfo" }, c.error_info } }));
    }
    t.* = .{ .id = 0, .it = x, .script = "", .idle = true, .bg = .{
        .msg = try s.a.dupe(u8, try x.str(c.res)),
        .opts = try s.a.dupe(u8, try x.str(opt)),
        .info = try s.a.dupe(u8, try x.str(c.error_info)),
        .ecode = try s.a.dupe(u8, try x.str(c.error_code)),
        .code = c.code,
    } };
    try s.idles.append(s.a, t);
}

pub fn runEvent(cur: *Interp, x: *Interp, text: []const u8) Error!void {
    return runEventOf(cur, x, text, null);
}

/// Runs the script of a timer, and ends the hold of its value.
fn runTimer(cur: *Interp, t: *Timer) Error!void {
    const v = t.held orelse return runEvent(cur, t.it, t.script);
    t.held = null;
    return runEventOf(cur, t.it, t.script, v);
}

fn runEventOf(cur: *Interp, x: *Interp, text: []const u8, held: ?Value) Error!void {
    var c = (try runGlobalOf(cur, x, text, held, false)) orelse return;
    if (c.stopped) return stoppedError(cur, x, c);
    if (c.code == 0) return;
    const text0 = try x.str(if (c.code == 1) c.error_info else c.res);
    c.error_info = .{ .str = try std.fmt.allocPrint(x.alloc(), "{s}\n    (\"after\" script)", .{text0}) };
    try background(x, c);
}

/// The background error of a script that a limit or a cancel stopped. The
/// hard cap of a child can leave no room for the record of the error, and
/// then its text goes out at once.
fn stoppedError(cur: *Interp, x: *Interp, c: cmds.Caught) Error!void {
    background(x, c) catch |e| {
        const n = &x.heapRoot().counter;
        if (x == cur or x.heap.capped == null) return e;
        n.clearRefused();
        errOut(x, try std.fmt.allocPrint(cur.alloc(), "{s}\n", .{c.res.str}));
    };
}

/// The message of a background error with no handler goes to stderr, as
/// in tclsh (event-7.5): the channel stderr when the interpreter has
/// channels, else the stderr of the embedder, else its output.
fn errOut(x: *Interp, text: []const u8) void {
    if (cmds.aboveOf(x)) |ab| if (ab.write(ab.ctx, text, true)) return;
    if (chan_ok and x.chans.table.get("stderr") != null) {
        if (chan.putsTo(x, "stderr", text, false)) |done| {
            if (done) return;
        } else |_| {}
    }
    if (x.output) |out| {
        if (out.err) |f| return f(out.err_ctx, text);
        out.write(out.ctx, text);
    }
}

fn quoted(x: *Interp, words: []const []const u8) Error![]const u8 {
    var text: std.ArrayList(u8) = .empty;
    for (words, 0..) |w, i| {
        if (i > 0) try text.append(x.alloc(), ' ');
        try value.appendElement(x.alloc(), &text, w, true);
    }
    return text.items;
}

fn dropBackground(s: *State, x: *Interp) void {
    var i: usize = 0;
    while (i < s.idles.items.len) {
        const t = s.idles.items[i];
        if (t.it == x and t.bg != null) _ = s.idles.orderedRemove(i) else i += 1;
    }
}

/// Reports one background error through the handler of `interp
/// bgerror`. The default handler is `::tcl::Bgerror`.
fn report(cur: *Interp, s: *State, x: *Interp, b: BgError) Error!void {
    const a = x.alloc();
    // The default handler is a command of the capability `event`. A
    // callback of another capability, such as the accept command of
    // `socket -server`, can fail without it: then the handler runs
    // directly, so the error and the `bgerror` of the script still come.
    if (x.bg_handler == null and x == cur and x.findCommand("::tcl::Bgerror") == null) {
        _ = cmdBgerror(x, &.{ .{ .str = "::tcl::Bgerror" }, .{ .str = b.msg }, .{ .str = b.opts } }, null) catch |e| switch (e) {
            error.OutOfMemory => return e,
            error.TclBreak => dropBackground(s, x),
            else => errOut(x, try std.fmt.allocPrint(a, "{s}\n", .{try x.str(x.result)})),
        };
        return;
    }
    const h = x.bg_handler orelse "::tcl::Bgerror";
    const text = try std.fmt.allocPrint(a, "{s} {s}", .{ h, try quoted(x, &.{ b.msg, b.opts }) });
    // The handler finds the trace in the global variables too.
    const frame = x.frame;
    const ns = x.ns;
    x.frame = &x.global;
    x.setNs("");
    // An event with no trace leaves the old one there.
    const set: Error!void = if (b.info.len > 0) x.setVar("errorInfo", .{ .str = b.info }) else {};
    const set2 = x.setVar("errorCode", .{ .str = b.ecode });
    x.frame = frame;
    x.setNs(ns);
    for ([_]Error!void{ set, set2 }) |r| r catch |e| if (e == error.OutOfMemory) return e;
    const c = (try runGlobal(cur, x, text)) orelse return;
    if (c.code == 3) dropBackground(s, x);
    if (c.code == 1) errOut(x, try std.fmt.allocPrint(a, "{s}\n", .{try x.str(c.res)}));
}

fn option(it: *Interp, pairs: []const Value, key: []const u8) Error!?Value {
    var i: usize = 0;
    var hit: ?Value = null;
    while (i + 1 < pairs.len) : (i += 2) {
        if (eql(try it.str(pairs[i]), key)) hit = pairs[i + 1];
    }
    return hit;
}

/// `::tcl::Bgerror msg options`: the default background error handler.
/// It calls the command `bgerror` with the message. With no such
/// command, it writes the error trace to the error output, except in a
/// safe interpreter.
fn cmdBgerror(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 3) return it.wrongArgs("::tcl::Bgerror msg options");
    const a = it.alloc();
    const pairs = try it.list(argv[2]);
    if (pairs.len % 2 != 0) return it.fail("missing value to go with key", .{});
    const level = (try option(it, pairs, "-level")) orelse return it.fail("missing return option \"-level\"", .{});
    const levels = level.asInt() orelse return it.fail("expected integer but got {s}", .{try it.gotText(level)});
    const code_v = (try option(it, pairs, "-code")) orelse return it.fail("missing return option \"-code\"", .{});
    const given = code_v.asInt() orelse return it.fail("expected integer but got {s}", .{try it.gotText(code_v)});
    // A `return` with levels left has the code 2, as in Tcl.
    const code = if (levels != 0) 2 else given;
    var msg = try it.str(argv[1]);
    switch (code) {
        0 => return Value.empty,
        1 => {},
        3 => msg = "invoked \"break\" outside of a loop",
        4 => msg = "invoked \"continue\" outside of a loop",
        else => msg = try std.fmt.allocPrint(a, "command returned bad code: {d}", .{code}),
    }
    const given_info = try option(it, pairs, "-errorinfo");
    var info = given_info orelse Value{ .str = msg };
    // For a code that is no error, the message stands before the trace,
    // with nothing between them, as in tclsh.
    if (given_info) |v| if (code != 1) {
        info = .{ .str = try std.mem.concat(a, u8, &.{ msg, try it.str(v) }) };
    };
    const ecode = (try option(it, pairs, "-errorcode")) orelse Value{ .str = "NONE" };
    const frame = it.frame;
    const ns = it.ns;
    it.frame = &it.global;
    it.setNs("");
    defer {
        it.frame = frame;
        it.setNs(ns);
    }
    try it.setVar("errorInfo", info);
    try it.setVar("errorCode", ecode);
    const words = try a.dupe(Value, &.{ .{ .str = "bgerror" }, .{ .str = msg } });
    var c: cmds.Caught = .{ .code = 1 };
    var tried = false;
    if (it.findCommand("bgerror")) |_| {
        tried = true;
        c = try cmds.runCaught(it, it.compile(try std.fmt.allocPrint(a, "bgerror {s}", .{try quoted(it, &.{msg})})));
    }
    if (c.code == 1) {
        // A hidden `bgerror` of a safe interpreter is the next choice.
        if (it.hidden.get("bgerror")) |hidden| {
            // A failed `bgerror` changed errorInfo and errorCode: the
            // hidden one sees those of the background error (event-7.7).
            if (tried) {
                try it.setVar("errorInfo", info);
                try it.setVar("errorCode", ecode);
            }
            tried = true;
            if (it.call(hidden, words, null)) |_| {
                c = .{};
            } else |e| {
                if (e == error.OutOfMemory) return e;
                c = .{ .code = if (e == error.TclBreak) 3 else 1, .res = it.result };
            }
        }
    }
    if (c.code == 3) return error.TclBreak;
    if (c.code != 1) return Value.empty;
    // A safe interpreter writes nothing, as in Tcl.
    if (it.is_safe) return Value.empty;
    if (!tried) {
        errOut(it, try std.fmt.allocPrint(a, "{s}\n", .{try it.str(info)}));
    } else {
        errOut(it, try std.fmt.allocPrint(a, "bgerror failed to handle background error.\n    Original error: {s}\n    Error in bgerror: {s}\n", .{ msg, try it.str(c.res) }));
    }
    return Value.empty;
}

fn has(list: []const *Timer, t: *Timer) ?usize {
    return std.mem.indexOfScalar(*Timer, list, t);
}

const chan_ok = (sys.supported or sys.network_service_build) and sys.channels;

/// One pass of the loop. Gives true when a script ran. With `wait`, it
/// blocks until a script can run, and gives false only when no timer
/// and no channel handler exists.
/// A queue outside the loop, which each pass serves first: the events
/// that libztcl queues with `Tcl_QueueEvent`. It runs one event and is
/// true when it ran one. libztcl sets it at its first queued event.
pub var foreign: ?*const fn (it: *Interp) bool = null;

pub fn doOne(it: *Interp, wait: bool, idle_only: bool) Error!bool {
    const s = try state(it);
    const outer = s.loop;
    s.loop = it;
    defer s.loop = outer;
    const a = it.alloc();
    const src = source(s, it);
    // An event that an earlier check queued runs first, with no new check.
    if (!idle_only and try serveQueued(it, s)) return true;
    while (true) {
        var ran = false;
        if (!idle_only) if (foreign) |f| {
            if (f(it)) ran = true;
        };
        if (src) |x| {
            if (!idle_only and try thread.serve(x, 64)) ran = true;
        }
        if (!idle_only) {
            var t_now = try now(it);
            var timeout: i64 = if (wait and (s.idles.items.len == 0 or s.mask.idle) and !ran) -1 else 0;
            // A mask leaves only the steps, which can be anywhere.
            const first = s.timers.first();
            for (if (s.mask.timers) s.timers.items.items else if (first) |*t| t[0..1] else &.{}) |t| {
                if (s.mask.timers and t.step == null) continue;
                const left = @max(t.at - t_now, 0);
                if (timeout < 0 or left < timeout) timeout = left;
            }
            var wants: std.ArrayList(sys.Want) = .empty;
            var owners: std.ArrayList(Watch) = .empty;
            // The entries of `wants` from `probe_at` on are the probes of
            // `vwait`, with no owner.
            var probe_at: usize = 0;
            // For each entry of `wants`: only the buffer has input.
            var held: std.ArrayList(bool) = .empty;
            var probed: std.ArrayList(Probe) = .empty;
            if (comptime chan_ok) {
                for (s.watches.items) |w| {
                    if (s.mask.files) break;
                    const want = chan.wanted(w.it, w.name) orelse continue;
                    if (want.ready) timeout = 0;
                    if (want.wfd != want.fd and want.write) {
                        // A pipeline has one descriptor for each direction.
                        try wants.append(a, .{ .fd = want.wfd, .write = true });
                        try owners.append(a, w);
                        if (!want.read and !want.ready) continue;
                        try wants.append(a, .{ .fd = want.fd, .read = want.read, .can_read = want.ready });
                        try owners.append(a, w);
                        continue;
                    }
                    try wants.append(a, .{ .fd = want.fd, .read = want.read, .write = want.write, .can_read = want.ready });
                    try owners.append(a, w);
                }
                probe_at = wants.items.len;
                for (s.probes.items) |p| {
                    if (p.hit.*) continue;
                    const fds = chan.probeFds(p.it, p.name) orelse {
                        p.hit.* = true;
                        ran = true;
                        timeout = 0;
                        continue;
                    };
                    if (p.write) {
                        try wants.append(a, .{ .fd = fds.wfd, .write = true });
                    } else {
                        if (fds.ready) timeout = 0;
                        try wants.append(a, .{ .fd = fds.fd, .read = true, .can_read = fds.ready });
                    }
                    try owners.append(a, .{ .it = p.it, .name = p.name });
                    try probed.append(a, p);
                }
            }
            // The channels of the embedder that have a handler to run.
            var soft_ready: std.ArrayList(Watch) = .empty;
            for (s.watches.items) |w| {
                if (s.mask.files) break;
                const sc = w.it.soft_chans orelse continue;
                if (sc.ready(w.it, w.name)) try soft_ready.append(a, w);
            }
            if (soft_ready.items.len > 0) timeout = 0;
            // A watch of ztcl::device gets readings from a host thread,
            // which cannot wake the wait: the loop polls while one is
            // active.
            const device = @import("device.zig");
            if (device.pending(it)) timeout = 0;
            if (device.active(it) and (timeout < 0 or timeout > device.poll_us)) timeout = device.poll_us;
            // A DDE server or call gets the messages of Windows, which
            // wake no wait of the loop: the loop polls while one is
            // active.
            const dde = @import("dde.zig");
            const dde_on = dde.active();
            if (dde_on and (timeout < 0 or timeout > dde.poll_us)) timeout = dde.poll_us;
            // The channels of C packages with buffered input.
            var ext_ready: std.ArrayList(Watch) = .empty;
            if (comptime chan_ok) {
                for (s.watches.items) |w| {
                    if (s.mask.files) break;
                    if (chan.extReady(w.it, w.name)) try ext_ready.append(a, w);
                }
            }
            if (ext_ready.items.len > 0) timeout = 0;
            const tty: ?Tty = if (s.mask.files) null else s.tty;
            if (tty) |t| {
                const w = t.wait(t.ctx);
                if (timeout < 0 or timeout > w) timeout = w;
            }
            // The timer of a time limit ends the wait, as in Tcl.
            const lim_us = limit.timeLeftUs(it);
            if (wait) if (lim_us) |l| {
                if (timeout < 0 or timeout > l) timeout = l;
            };
            if (wait and it.wait_deadline > 0) {
                const l = @max(it.wait_deadline - t_now, 0);
                if (timeout < 0 or timeout > l) timeout = l;
            }
            if (wait and timeout < 0 and wants.items.len == 0) {
                // A thread waits for a message while another thread can
                // send one.
                if (src) |x| if (thread.canWake(x)) {
                    try thread.blockIdle(x, thread.slice_ns);
                    continue;
                };
                return false;
            }
            // The terminal comes after the entries that have an owner.
            const tty_fd: ?i32 = if (tty) |t| t.fd(t.ctx) else null;
            if (tty_fd) |fd| try wants.append(a, .{ .fd = fd, .read = true });
            if (wants.items.len > 0) {
                // A message of another thread ends the poll at once.
                const wake: i32 = if (src) |x| thread.wakeFd(x) else -1;
                if (wake >= 0) try wants.append(a, .{ .fd = wake, .read = true });
                const ready_now = try a.alloc(bool, wants.items.len);
                for (wants.items, ready_now) |w, *r| r.* = w.can_read;
                var ms: i32 = if (timeout < 0) -1 else @intCast(@min(@divFloor(timeout + 999, 1000), 3_600_000));
                // The queue of a thread needs a check between polls.
                if (src != null and (ms < 0 or ms > 10)) ms = 10;
                try @import("tape.zig").poll(it, a, wants.items, ms);
                for (wants.items, ready_now) |*w, r| {
                    try held.append(a, r and !w.can_read);
                    w.can_read = w.can_read or r;
                }
                if (wake >= 0) {
                    _ = wants.pop();
                    thread.drainWake(src.?);
                }
                if (tty_fd != null) _ = wants.pop();
            } else if (timeout > 0) {
                if (src) |x| {
                    try thread.block(x, @intCast(@min(timeout, 1 << 40) * 1000));
                } else {
                    const h = it.hosts.event.?;
                    if (h.sleep) |f| if (!@import("tape.zig").skipSleep(it)) f(h.ctx, timeout);
                }
            }
            t_now = try now(it);
            if (wait and lim_us != null and limit.fire(it)) ran = true;
            // The timers that are due, oldest due time first.
            var due: std.ArrayList(*Timer) = .empty;
            if (s.mask.timers) {
                for (s.timers.items.items) |t| {
                    if (t.step != null and t.at <= t_now) try due.append(s.a, t);
                }
            } else try s.timers.due(s.a, 0, t_now, &due);
            std.mem.sort(*Timer, due.items, {}, Timers.before);
            // One event for each ready channel, then the due timers as one
            // event: a pass of Tcl finds the ready descriptors in its wait
            // and looks at the timers after it.
            if (comptime chan_ok) {
                for (wants.items, owners.items, 0..) |w, o, k| {
                    if (!w.can_read and !w.can_write) continue;
                    if (k >= probe_at) {
                        // A probe of `vwait`: it has no handler to run.
                        probed.items[k - probe_at].hit.* = true;
                        ran = true;
                        continue;
                    }
                    // Input that waits only in the buffer of the channel is
                    // an event of its own in Tcl, after the one of the
                    // descriptor.
                    const split = w.can_write and k < held.items.len and held.items[k];
                    if (split) try s.queue.append(s.a, .{ .chan = .{ .w = try ownWatch(s, o), .read = false, .write = true } });
                    try s.queue.append(s.a, .{ .chan = .{ .w = try ownWatch(s, o), .read = w.can_read, .write = w.can_write and !split } });
                }
            }
            for (soft_ready.items) |o| try s.queue.append(s.a, .{ .soft = try ownWatch(s, o) });
            if (due.items.len > 0) try s.queue.append(s.a, .{ .timers = try due.toOwnedSlice(s.a) });
            if (device.pending(it) or device.active(it)) try s.queue.append(s.a, .device);
            if (dde_on) try s.queue.append(s.a, .dde);
            if (tty != null) try s.queue.append(s.a, .tty);
            for (ext_ready.items) |o| try s.queue.append(s.a, .{ .ext = try ownWatch(s, o) });
            if (try serveQueued(it, s)) ran = true;
        }
        if (!ran and !s.mask.idle and s.idles.items.len > 0) {
            const snapshot = try a.dupe(*Timer, s.idles.items);
            for (snapshot) |t| {
                const k = has(s.idles.items, t) orelse continue;
                _ = s.idles.orderedRemove(k);
                ran = true;
                if (t.bg) |b| try report(it, s, t.it, b) else try runTimer(it, t);
            }
        }
        if (ran or !wait or idle_only) return ran;
        // The wall time limit of the embedder ends the wait: the caller
        // gives the error (`waitCheck`).
        if (it.wait_deadline > 0 and try now(it) >= it.wait_deadline) return false;
    }
}

/// A copy of a watch for the queue: the name of the channel stays
/// valid after its handler is gone.
fn ownWatch(s: *State, w: Watch) !Watch {
    return .{ .it = w.it, .name = try s.a.dupe(u8, w.name) };
}

fn liveWatch(s: *State, o: Watch) bool {
    for (s.watches.items) |x| {
        if (x.it == o.it and eql(x.name, o.name)) return true;
    }
    return false;
}

fn runStep(x: *Interp, f: *const fn (it: *Interp, ctx: *anyopaque) Error!void, ctx: *anyopaque) Error!void {
    return f(x, ctx);
}

fn runTty(x: *Interp, t: Tty) Error!bool {
    return t.run(x, t.ctx);
}

/// Runs queued events until one of them runs a handler. True when one ran.
fn serveQueued(it: *Interp, s: *State) Error!bool {
    var at: usize = 0;
    while (at < s.queue.items.len) {
        // A kind of event that a `vwait` holds back stays in the queue.
        const held = switch (s.queue.items[at]) {
            .timers => s.mask.timers,
            .chan, .soft, .ext, .tty => s.mask.files,
            .device, .dde => false,
        };
        if (held) {
            at += 1;
            continue;
        }
        const q = s.queue.orderedRemove(at);
        defer switch (q) {
            .timers => |l| s.a.free(l),
            .chan => |c| s.a.free(c.w.name),
            .soft, .ext => |w| s.a.free(w.name),
            .device, .dde, .tty => {},
        };
        var ran = false;
        switch (q) {
            .timers => |l| for (l) |t| {
                if (!s.timers.remove(t)) continue;
                ran = true;
                // A step can run a script of a channel handler or of
                // `fcopy -command`, which can delete the interpreter.
                if (t.step) |f| {
                    _ = try within(it, t.it, runStep, .{ t.it, f, t.ctx });
                } else try runTimer(it, t);
            },
            .chan => |c| if (comptime chan_ok) {
                // An earlier handler can close the channel.
                if (liveWatch(s, c.w) and try within(it, c.w.it, chan.serve, .{ c.w.it, c.w.it, c.w.name, c.read, c.write }) orelse true) ran = true;
            },
            .soft => |o| if (liveWatch(s, o)) {
                if (try o.it.soft_chans.?.serve(it, o.it, o.name)) ran = true;
            },
            .device => if (try @import("device.zig").serve(it, it)) {
                ran = true;
            },
            .dde => if (@import("dde.zig").pump(it)) {
                ran = true;
            },
            .tty => if (s.tty) |t| {
                if (try within(it, t.it, runTty, .{ t.it, t }) orelse true) ran = true;
            },
            .ext => |o| if (comptime chan_ok) {
                if (liveWatch(s, o) and try within(it, o.it, chan.extServe, .{ o.it, o.it, o.name }) orelse true) ran = true;
            },
        }
        if (ran) return true;
    }
    return false;
}

pub const Ran = enum { ok, failed, gone };

/// Runs a script of a channel handler for `chan.zig`. `gone` means
/// that the script deleted the interpreter: its memory is free.
///
/// Each run uses one compute unit, as a command of `x` does. A script with no command, such as a space, uses none itself, and
/// a channel that stays ready runs it again and again.
pub fn runHandler(cur: *Interp, x: *Interp, text: []const u8) Error!Ran {
    const c = (try runGlobalOf(cur, x, text, null, true)) orelse return .gone;
    if (c.stopped) try stoppedError(cur, x, c) else if (c.code != 0) try background(x, c);
    return if (c.code == 0) .ok else .failed;
}

fn idText(a: std.mem.Allocator, id: u64) ![]const u8 {
    return std.fmt.allocPrint(a, "after#{d}", .{id});
}

fn findById(s: *State, it: *Interp, text: []const u8) ?*Timer {
    if (!std.mem.startsWith(u8, text, "after#")) return null;
    const id = std.fmt.parseInt(u64, text[6..], 10) catch return null;
    const t = if (s.timers.find(id)) |k| s.timers.items.items[k] else for (s.idles.items) |x| {
        if (x.id == id and x.bg == null) break x;
    } else return null;
    return if (t.it == it and t.bg == null and t.step == null) t else null;
}

fn remove(s: *State, t: *Timer) void {
    if (t.held) |v| t.it.release(v);
    t.held = null;
    if (s.timers.remove(t)) return;
    if (has(s.idles.items, t)) |k| _ = s.idles.orderedRemove(k);
}

fn joined(it: *Interp, words: []const Value) Error![]const u8 {
    if (words.len == 1) return it.str(words[0]);
    return cmds.concat(it, words);
}

/// The longest part of a wait with no look at the cancel and the limit.
const short_us = 50_000;

/// The most microseconds of a wait of `it`, or 0 for no limit: the least
/// `Interp.wait_limit` of `it` and the interpreters above it, so a child
/// does not wait longer than its parent can.
pub fn waitLimit(it: *const Interp) i64 {
    var least: i64 = @max(it.wait_limit, 0);
    var up = it.parent;
    while (up) |p| : (up = p.parent) {
        if (p.wait_limit > 0 and (least == 0 or p.wait_limit < least)) least = p.wait_limit;
    }
    return least;
}

/// The error of a cancel of `it`, or of an interpreter above it. The one
/// above keeps its cancel, and ends when the child has ended.
pub fn waitCancel(it: *Interp) Error!void {
    try it.cancelPoint();
    var up = it.parent;
    while (up) |p| : (up = p.parent) {
        const bits = p.cancel_flags.load(.acquire);
        if (bits == 0) continue;
        if (bits & Interp.cancel_bits.unwind == 0) return it.failCode("TCL CANCEL ICANCEL {eval canceled}", "eval canceled", .{});
        it.cancel_unwinding = true;
        return it.failCode("TCL CANCEL IUNWIND {eval unwound}", "eval unwound", .{});
    }
}

/// A sleep under `Interp.wait_limit`: it ends at the limit or a cancel.
fn sleepShort(it: *Interp, h: Host, us: i64) Error!void {
    var left = us;
    while (left > 0) {
        const part = @min(left, short_us);
        h.sleep.?(h.ctx, part);
        left -= part;
        try waitCancel(it);
        if (left > 0) try waitCheck(it);
    }
}

/// Waits until a read or a write of the descriptor of a pipe or a socket
/// does not wait, at most `Interp.wait_limit`. With no limit, the call of
/// the system waits, and this does nothing (ztcl#1394). It needs no event
/// clock: the time is that of the polls.
pub fn waitFd(it: *Interp, fd: sys.Fd, write: bool) Error!void {
    var left = waitLimit(it);
    return waitLeft(it, fd, write, &left);
}

/// `waitFd` with one time for more than one wait: it takes the time of the
/// wait from `left`. With 0 in `left` it does nothing.
pub fn waitLeft(it: *Interp, fd: sys.Fd, write: bool, left: *i64) Error!void {
    while (left.* > 0) {
        // Before the poll, so a peer that always has bytes stops too.
        try waitCancel(it);
        const part = @min(left.*, short_us);
        if (isReady(it, fd, write, part)) return;
        left.* -= part;
        if (left.* <= 0) return waitOver(it);
    }
}

/// `waitFd`, and with no limit a wait of the system with no end.
pub fn waitOn(it: *Interp, fd: sys.Fd, write: bool) Error!void {
    if (waitLimit(it) > 0) return waitFd(it, fd, write);
    var w = [_]sys.Want{.{ .fd = fd, .read = !write, .write = write }};
    sys.poll(it.alloc(), &w, -1);
}

/// `waitFd` for a wait whose error nobody sees, as in a close: it takes no
/// cancel, so the next step of the script gets it. Gives false at the end
/// of the time.
pub fn waitQuiet(it: *Interp, fd: sys.Fd, write: bool, us: i64) bool {
    var left = us;
    while (left > 0) : (left -= short_us) if (isReady(it, fd, write, @min(left, short_us))) return true;
    return false;
}

fn isReady(it: *Interp, fd: sys.Fd, write: bool, us: i64) bool {
    var w = [_]sys.Want{.{ .fd = fd, .read = !write, .write = write }};
    sys.poll(it.alloc(), &w, @intCast(@divTrunc(us + 999, 1000)));
    return w[0].can_read or w[0].can_write;
}

/// A plain sleep of `us` microseconds. Each second of it uses one step.
fn sleepMicros(it: *Interp, h: Host, us: i64) Error!void {
    var left = us;
    const own = try waitStart(it);
    defer waitEnd(it, own);
    while (left > 0) {
        var part = @min(left, 1_000_000);
        // A time limit ends the sleep, and its check runs (tclTimer.c,
        // TimerDelay).
        const lim = limit.timeLeftUs(it);
        if (lim) |l| part = @min(part, l);
        if (part > 0 and thread.supported and it.worker != null and !it.worker.?.is_main) {
            try thread.nap(it, @intCast(part * 1000));
        } else if (part > 0 and !@import("tape.zig").skipSleep(it)) {
            if (it.wait_deadline > 0) try sleepShort(it, h, part) else h.sleep.?(h.ctx, part);
        }
        left -= part;
        if (lim != null and limit.fire(it)) try it.limitOut();
        if (it.compute_limit == 0) try it.limitOut();
        it.compute_limit -= 1;
    }
}

/// The time of `after`, or null for a word that is no wide integer. Only
/// Tcl 8.6 reads an integer from 2^63 to 2^64-1, as its low 64 bits.
fn msOf(it: *Interp, v: Value) Error!?i64 {
    if (!it.tcl9()) return @import("bigint.zig").wide86(it, v);
    return v.asIntStrict();
}

fn cmdAfter(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("after option ?arg ...?");
    const s = try state(it);
    const a = it.alloc();
    const first = try it.str(argv[1]);
    if (try msOf(it, argv[1])) |ms_in| {
        const ms = @max(ms_in, 0);
        const h = it.hosts.event orelse return it.fail("the embedder gave no event clock", .{});
        // Tcl 9 keeps the time of a timer in microseconds of the
        // monotonic clock: a time past the end of that is an error
        // (timer-12.9).
        if (it.tcl9() and ms > @divTrunc(std.math.maxInt(i64) - try now(it), 1000))
            return it.failCode("TCL TIME OVERFLOW", "time too far away", .{});
        if (argv.len == 2) {
            if (h.sleep == null) return it.fail("can't wait {d} ms: the host runs the events", .{ms});
            try sleepMicros(it, h, @as(i64, @min(ms, 1 << 40)) * 1000);
            return Value.empty;
        }
        const t = try s.a.create(Timer);
        t.* = .{ .id = s.next_id, .it = it, .script = try a.dupe(u8, try joined(it, argv[2..])), .at = try now(it) + @as(i64, @min(ms, 1 << 40)) * 1000 };
        if (argv.len == 3 and it.holdsCommandValue(argv[2])) {
            try it.hold(argv[2]);
            t.held = argv[2];
        }
        s.next_id += 1;
        try s.timers.append(s.a, t);
        return .{ .str = try idText(a, t.id) };
    }
    const subs = [_][]const u8{ "cancel", "idle", "info" };
    var sub: ?[]const u8 = null;
    for (subs) |n| {
        if (first.len > 0 and std.mem.startsWith(u8, n, first)) {
            if (sub != null) sub = "";
            sub = sub orelse n;
        }
    }
    if (sub == null or sub.?.len == 0) return it.failWords(&.{ "TCL", "LOOKUP", "INDEX", "argument", first }, "bad argument \"{s}\": must be cancel, idle, info, or an integer", .{first});
    if (eql(sub.?, "idle")) {
        if (argv.len < 3) return it.wrongArgs("after idle script ?script ...?");
        const t = try s.a.create(Timer);
        t.* = .{ .id = s.next_id, .it = it, .script = try a.dupe(u8, try joined(it, argv[2..])), .idle = true };
        if (argv.len == 3 and it.holdsCommandValue(argv[2])) {
            try it.hold(argv[2]);
            t.held = argv[2];
        }
        s.next_id += 1;
        try s.idles.append(s.a, t);
        return .{ .str = try idText(a, t.id) };
    }
    if (eql(sub.?, "cancel")) {
        if (argv.len < 3) return if (it.tcl9()) it.wrongArgs("after cancel id|script ?script?") else it.wrongArgs("after cancel id|command");
        cancel(s, it, try joined(it, argv[2..]), true);
        return Value.empty;
    }
    if (argv.len > 3) return it.wrongArgs("after info ?id?");
    return timerInfo(it, s, argv, true);
}

/// For the tests: how often a cancel read the scripts of all timers.
pub const cancel_test = struct {
    pub threadlocal var reads: usize = 0;
};

/// `after cancel` and `timer cancel`. Only `after cancel` matches a
/// script, and it matches the newest, as in tclsh 8.6.16: Tcl keeps one
/// list of handlers, newest first, and takes the first match.
fn cancel(s: *State, it: *Interp, text: []const u8, by_script: bool) void {
    var hit: ?*Timer = null;
    // A script wins over an id. But an id can only be the script of a timer
    // when a script looks like an id, and that is rare. So the cancel of an
    // id reads the scripts of all timers only then: a program that keeps a
    // timeout for each connection cancels one at each message.
    const all_timers: []const *Timer = if (Timers.looksLikeId(text) and s.timers.id_scripts == 0) &.{} else s.timers.items.items;
    if (by_script and all_timers.len != 0) cancel_test.reads += 1;
    if (by_script) for ([_][]const *Timer{ all_timers, s.idles.items }) |l| {
        for (l) |t| {
            if (t.it == it and t.bg == null and t.step == null and eql(t.script, text) and (hit == null or t.id > hit.?.id)) hit = t;
        }
    };
    if (hit == null) hit = findById(s, it, text);
    if (hit) |t| remove(s, t);
}

/// `after info` and `timer info` (tclTimer.c, TimerInfoDo): `argv` has
/// the command, an optional subcommand word at 1 for `after`, and the id.
fn timerInfo(it: *Interp, s: *State, argv: []const Value, is_after: bool) Error!Value {
    const a = it.alloc();
    if (argv.len == 2) {
        // tclsh 8.6.16 keeps one list of handlers, newest first, and `info`
        // gives their ids in that order. ztcl holds the timers and the
        // idles apart, so join them and order by id.
        var ids: std.ArrayList(u64) = .empty;
        for ([_][]const *Timer{ s.timers.items.items, s.idles.items }) |l| {
            for (l) |t| {
                if (t.it == it and t.bg == null and t.step == null) try ids.append(a, t.id);
            }
        }
        std.mem.sort(u64, ids.items, {}, std.sort.desc(u64));
        var out: std.ArrayList(Value) = .empty;
        for (ids.items) |id| try out.append(a, .{ .str = try idText(a, id) });
        return value.wrapList(a, out.items);
    }
    const id = try it.str(argv[2]);
    const t = findById(s, it, id) orelse return it.failCode(try std.fmt.allocPrint(a, "TCL LOOKUP EVENT {s}", .{id}), "event \"{s}\" doesn't exist", .{id});
    if (t.idle) return value.newList(a, &.{ .{ .str = t.script }, .{ .str = "idle" } });
    if (is_after) return value.newList(a, &.{ .{ .str = t.script }, .{ .str = "timer" } });
    if (t.wall) |w| return value.newList(a, &.{ .{ .str = t.script }, .{ .str = "wallclock" }, .{ .int = w } });
    return value.newList(a, &.{ .{ .str = t.script }, .{ .str = "monotonic" }, .{ .int = t.at } });
}

const Unit = enum { us, microseconds, milliseconds, ms, s, seconds };

/// The microseconds of the pair `time unit` of the words `argv[at]` and
/// `argv[at + 1]`. With `unit == null` the unit is the default one
/// (tclTimer.c, ParseTimeUnit). A negative time is zero.
fn parseTime(it: *Interp, argv: []const Value, at: usize, default: ?Unit) Error!i64 {
    const n = try @import("expr.zig").intArg(it, argv[at]);
    var t: i64 = if (n == .int) @max(n.int, 0) else return it.failCode("TCL TIME OVERFLOW", "time too far away", .{});
    const unit: Unit = default orelse blk: {
        const w = try it.str(argv[at + 1]);
        var hits: usize = 0;
        var found: Unit = .us;
        for (std.meta.tags(Unit)) |u| {
            if (eql(@tagName(u), w)) {
                found = u;
                hits = 1;
                break;
            }
            if (w.len > 0 and std.mem.startsWith(u8, @tagName(u), w)) {
                found = u;
                hits += 1;
            }
        }
        if (hits != 1) return it.failWords(&.{ "TCL", "LOOKUP", "INDEX", "unit", w }, "{s} unit \"{s}\": must be us, microseconds, milliseconds, ms, s, or seconds", .{ if (hits == 0) "bad" else "ambiguous", w });
        break :blk found;
    };
    const mul: i64 = switch (unit) {
        .us, .microseconds => 1,
        .ms, .milliseconds => 1000,
        .s, .seconds => 1_000_000,
    };
    if (t > @divTrunc(std.math.maxInt(i64), mul)) return it.failCode("TCL TIME OVERFLOW", "time too far away", .{});
    t *= mul;
    return t;
}

fn wallMicros(it: *Interp) Error!i64 {
    return @import("clock.zig").nowMicrosPub(it);
}

fn addTimer(it: *Interp, s: *State, script: []const u8, at: i64, wall: ?i64) Error!Value {
    const a = it.alloc();
    const t = try s.a.create(Timer);
    t.* = .{ .id = s.next_id, .it = it, .script = try a.dupe(u8, script), .at = at, .wall = wall };
    s.next_id += 1;
    try s.timers.append(s.a, t);
    return .{ .str = try idText(a, t.id) };
}

const TimerSub = enum { at, cancel, idle, in, info, sleep };

/// `timer` of Tcl 9.1 (tclTimer.c, TimerAtCmd, TimerInCmd, TimerSleepCmd,
/// TimerCancelDo, TimerIdleDo, TimerInfoDo).
pub fn cmdTimer(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("timer subcommand ?arg ...?");
    const s = try state(it);
    const word = try it.str(argv[1]);
    const sub = try @import("tcl9.zig").pick(it, TimerSub, word, .{ .code = "TCL LOOKUP SUBCOMMAND" });
    switch (sub) {
        .at, .in => {
            if (argv.len != 5) return if (sub == .at) it.wrongArgs("timer at time unit script") else it.wrongArgs("timer in time unit script");
            const us = try parseTime(it, argv, 2, null);
            const script = try it.str(argv[4]);
            const mono = try now(it);
            if (sub == .in) {
                const sum = @addWithOverflow(mono, us);
                if (sum[1] != 0) return it.failCode("TCL TIME OVERFLOW", "time too far away", .{});
                return addTimer(it, s, script, sum[0], null);
            }
            if (@divTrunc(us, 1_000_000) >= @divTrunc(std.math.maxInt(i64), 1_000_000)) return it.failCode("TCL TIME OVERFLOW", "time too far away", .{});
            const wall_now = try wallMicros(it);
            return addTimer(it, s, script, mono +| (us -| wall_now), us);
        },
        .sleep => {
            if (argv.len < 4 or argv.len > 5) return it.wrongArgs("timer sleep option time ?unit?");
            const Mode = enum { @"for", until };
            const mode = try @import("tcl9.zig").pick(it, Mode, try it.str(argv[2]), .{ .head = "bad option", .code = "TCL LOOKUP INDEX option" });
            const us = try parseTime(it, argv, 3, if (argv.len == 4) (if (mode == .@"for") Unit.ms else Unit.s) else null);
            const h = it.hosts.event orelse return it.fail("the embedder gave no event clock", .{});
            if (h.sleep == null) return it.fail("can't sleep: the host runs the events", .{});
            if (mode == .@"for") {
                if (@addWithOverflow(try now(it), us)[1] != 0) return it.failCode("TCL TIME OVERFLOW", "time too far away", .{});
                try sleepMicros(it, h, us);
            } else {
                if (@divTrunc(us, 1_000_000) >= @divTrunc(std.math.maxInt(i64), 1_000_000)) return it.failCode("TCL TIME OVERFLOW", "time too far away", .{});
                const wall_now = try wallMicros(it);
                try sleepMicros(it, h, us -| wall_now);
            }
            return Value.empty;
        },
        .cancel => {
            if (argv.len != 3) return it.wrongArgs("timer cancel id|script");
            cancel(s, it, try it.str(argv[2]), false);
            return Value.empty;
        },
        .idle => {
            if (argv.len != 3) return it.wrongArgs("timer idle script");
            const t = try s.a.create(Timer);
            t.* = .{ .id = s.next_id, .it = it, .script = try it.alloc().dupe(u8, try it.str(argv[2])), .idle = true };
            s.next_id += 1;
            try s.idles.append(s.a, t);
            return .{ .str = try idText(it.alloc(), t.id) };
        },
        .info => {
            if (argv.len > 3) return it.wrongArgs("timer info ?id?");
            return timerInfo(it, s, argv, false);
        },
    }
}

/// The error of a wait that a limit ends (tclEvent.c, Tcl_VwaitObjCmd).
fn limitExceeded(it: *Interp) Error {
    return it.failCode("TCL EVENT LIMIT", "limit exceeded", .{});
}

/// Starts the wall time of the outermost `vwait`, `update`, or `after` under
/// `Interp.wait_limit`. Gives true when this call set the deadline, so
/// it clears it at the end (`waitEnd`).
fn waitStart(it: *Interp) Error!bool {
    const most = waitLimit(it);
    if (most == 0) return false;
    try waitCancel(it);
    if (it.wait_deadline != 0) return false;
    it.wait_deadline = (try now(it)) + most;
    return true;
}

fn waitEnd(it: *Interp, own: bool) void {
    if (own) it.wait_deadline = 0;
}

/// The error of a wait that ran past `Interp.wait_limit`.
fn waitCheck(it: *Interp) Error!void {
    if (it.wait_deadline > 0 and try now(it) >= it.wait_deadline) return waitOver(it);
}

pub fn waitOver(it: *Interp) Error {
    return it.failCode("TCL LIMIT WAIT", "the wait ran past the wall time limit of the embedder", .{});
}

fn cmdVwait(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    // The event loop of vwait and update runs on the native stack of the
    // command: a coroutine cannot yield in a handler of it, as in Tcl,
    // where they are not NRE-enabled (coroutine-7.13, ztcl#2383).
    @import("coro.zig").hold(it, 1);
    defer @import("coro.zig").hold(it, -1);
    if (it.tcl9()) return vwait9(it, argv);
    if (argv.len != 2) return it.wrongArgs("vwait name");
    const name = try it.str(argv[1]);
    if (it.hosts.event) |h| if (h.sleep == null) return it.fail("can't wait for variable \"{s}\": the host runs the events", .{name});
    var done: trace.Flag = .{};
    const frame = it.frame;
    const ns = it.ns;
    it.frame = &it.global;
    it.setNs("");
    const added = trace.addFlag(it, name, &done);
    it.frame = frame;
    it.setNs(ns);
    try added;
    defer {
        const f = it.frame;
        const n = it.ns;
        it.frame = &it.global;
        it.setNs("");
        trace.removeFlag(it, name, &done);
        it.frame = f;
        it.setNs(n);
    }
    const own = try waitStart(it);
    defer waitEnd(it, own);
    while (!done.on) {
        if (it.compute_limit == 0) try it.limitOut();
        const got = try doOne(it, true, false);
        if (limit.exceeded(it)) return limitExceeded(it);
        if (!done.on) try waitCheck(it);
        if (!got) return it.fail("can't wait for variable \"{s}\": would wait forever", .{name});
    }
    return Value.empty;
}

/// The options of `vwait` in Tcl 9.1, in the order of its error message.
const vwait_options = [_][]const u8{ "-all", "-extended", "-nofileevents", "-noidleevents", "-notimerevents", "-nowindowevents", "-readable", "-timeout", "-variable", "-writable", "--" };
const VwaitOption = enum { all, extended, nofileevents, noidleevents, notimerevents, nowindowevents, readable, timeout, variable, writable, end };

fn vwaitOption(it: *Interp, word: []const u8) Error!VwaitOption {
    var found: usize = 0;
    var hits: usize = 0;
    for (vwait_options, 0..) |o, i| {
        if (eql(o, word)) return @fromBackingInt(@intCast(i));
        if (std.mem.startsWith(u8, o, word)) {
            found = i;
            hits += 1;
        }
    }
    if (hits == 1) return @fromBackingInt(@intCast(found));
    const a = it.alloc();
    var list: std.ArrayList(u8) = .empty;
    for (vwait_options, 0..) |o, i| {
        if (i > 0) try list.appendSlice(a, if (i + 1 == vwait_options.len) ", or " else ", ");
        try list.appendSlice(a, o);
    }
    return it.failWord("TCL LOOKUP INDEX option", word, "{s} option \"{s}\": must be {s}", .{ if (hits == 0) "bad" else "ambiguous", word, list.items });
}

/// The step of the timer of `vwait -timeout`.
fn vwaitTimeUp(_: *Interp, ctx: *anyopaque) Error!void {
    const flag: *bool = @ptrCast(ctx);
    flag.* = true;
}

/// `vwait` of Tcl 9.1 (TIP 455): `vwait ?options? ?name ...?`. It waits
/// for a write or an unset of each variable, for each channel of
/// `-readable` and `-writable` to be ready, and for the time of
/// `-timeout` in milliseconds, which 0 turns off. It ends at the first
/// event, or with `-all` when each has come, or at the time. An option
/// that needs a value is a name when it is the last word. The result is
/// the milliseconds left of `-timeout`, -1 when the time ran out, or an
/// empty string with no time. `-extended` gives a list of the events in
/// the order that they came, such as `variable ::a readable sock4`, and
/// `timeleft N` at the end with a time. The options `-no...events` hold
/// back a kind of event while the command waits.
pub fn vwait9(it: *Interp, argv: []const Value) Error!Value {
    if (argv.len == 1) return Value.empty;
    const a = it.alloc();
    const Kind = enum { variable, readable, writable };
    const Cond = struct { kind: Kind, name: []const u8 };
    var conds: std.ArrayList(Cond) = .empty;
    var all = false;
    var extended = false;
    var no_window = false;
    var timeout: ?i32 = null;
    var mask: Mask = .{};
    var i: usize = 1;
    while (i < argv.len) {
        const w = try it.str(argv[i]);
        if (w.len == 0 or w[0] != '-') break;
        const o = try vwaitOption(it, w);
        if (o == .end) {
            i += 1;
            break;
        }
        const takes = switch (o) {
            .readable, .timeout, .variable, .writable => true,
            else => false,
        };
        if (takes and i + 1 >= argv.len) break;
        switch (o) {
            .all => all = true,
            .extended => extended = true,
            .nofileevents => mask.files = true,
            .noidleevents => mask.idle = true,
            .notimerevents => mask.timers = true,
            .nowindowevents => no_window = true,
            .timeout => {
                const n = try it.cInt(argv[i + 1]);
                if (n < 0) return it.failCode("TCL EVENT NEGTIME", "timeout must be positive", .{});
                timeout = n;
            },
            .variable => try conds.append(a, .{ .kind = .variable, .name = try it.str(argv[i + 1]) }),
            .readable, .writable => {
                if (comptime !chan_ok) return it.fail("can't wait for a channel: no channels in this build", .{});
                _ = try chan.find(it, argv[i + 1]);
                try conds.append(a, .{ .kind = if (o == .readable) .readable else .writable, .name = try it.str(argv[i + 1]) });
            },
            .end => unreachable,
        }
        i += if (takes) 2 else 1;
    }
    for (argv[i..]) |v| try conds.append(a, .{ .kind = .variable, .name = try it.str(v) });
    if (mask.files and mask.timers and mask.idle and no_window) return it.failCode("TCL EVENT NO_SOURCES", "can't wait: would block forever", .{});
    const ms: i32 = timeout orelse 0;
    if (mask.timers and ms > 0) return it.failCode("TCL EVENT NO_TIME", "timer events disabled with timeout specified", .{});
    if (conds.items.len == 0) {
        if (timeout != null and ms == 0) return Value.empty;
        if (all and ms > 0) return it.failCode("NONE", "", .{});
    }
    if (it.hosts.event) |h| if (h.sleep == null and h.step == null) {
        // The error names the variable, as the vwait of 8.6 does.
        if (conds.items.len == 1 and conds.items[0].kind == .variable)
            return it.fail("can't wait for variable \"{s}\": the host runs the events", .{conds.items[0].name});
        return it.fail("can't wait: the host runs the events", .{});
    };
    const s = try state(it);

    // One flag for each condition, and whether its event is in the result.
    // The variables take the next number of `counter` at their first
    // event, for the order of `-extended`.
    var counter: u32 = 0;
    const hit = try a.alloc(trace.Flag, conds.items.len);
    const seen = try a.alloc(bool, conds.items.len);
    @memset(hit, .{ .counter = &counter });
    @memset(seen, false);
    // The variables in the order of their events.
    const order = try a.alloc(usize, conds.items.len);
    var events: std.ArrayList(Value) = .empty;

    var traced: usize = 0;
    defer {
        const f = it.frame;
        const n = it.ns;
        it.frame = &it.global;
        it.setNs("");
        for (conds.items[0..traced], 0..) |c, k| if (c.kind == .variable) trace.removeFlag(it, c.name, &hit[k]);
        it.frame = f;
        it.setNs(n);
    }
    {
        const frame = it.frame;
        const ns = it.ns;
        it.frame = &it.global;
        it.setNs("");
        defer {
            it.frame = frame;
            it.setNs(ns);
        }
        for (conds.items, 0..) |c, k| {
            if (c.kind == .variable) try trace.addFlag(it, c.name, &hit[k]);
            traced = k + 1;
        }
    }
    const probes_before = s.probes.items.len;
    defer s.probes.shrinkRetainingCapacity(probes_before);
    for (conds.items, 0..) |c, k| {
        if (c.kind == .variable) continue;
        try s.probes.append(s.a, .{ .it = it, .name = c.name, .write = c.kind == .writable, .hit = &hit[k].on });
    }
    const saved_mask = s.mask;
    s.mask = mask;
    defer s.mask = saved_mask;

    const own = try waitStart(it);
    defer waitEnd(it, own);
    var time_up = false;
    var deadline: i64 = 0;
    var timer: ?*Timer = null;
    if (ms > 0) {
        deadline = try now(it) + @as(i64, ms) * 1000;
        timer = try laterTimer(it, ms, vwaitTimeUp, @ptrCast(&time_up));
    }
    defer if (timer) |t| {
        _ = s.timers.remove(t);
    };

    while (true) {
        // The variables in the order of their events, then the channels
        // from the last one back, as Tcl serves the newest file handler
        // first. With no `-all`, the first pass with an event ends the
        // wait.
        var nvars: usize = 0;
        for (conds.items, 0..) |c, k| if (c.kind == .variable and hit[k].on) {
            order[nvars] = k;
            nvars += 1;
        };
        std.mem.sort(usize, order[0..nvars], hit, struct {
            fn lt(h: []trace.Flag, x: usize, y: usize) bool {
                return h[x].seq < h[y].seq;
            }
        }.lt);
        var count: usize = 0;
        for (0..2) |pass| {
            const n = if (pass == 0) nvars else conds.items.len;
            for (0..n) |j| {
                const k = if (pass == 0) order[j] else conds.items.len - 1 - j;
                const c = conds.items[k];
                if ((c.kind == .variable) != (pass == 0) or !hit[k].on) continue;
                // Tcl lists each variable of the pass that ends the wait.
                if (!all and count > 0 and pass == 1) break;
                count += 1;
                if (seen[k]) continue;
                seen[k] = true;
                try events.append(a, .{ .str = @tagName(c.kind) });
                try events.append(a, .{ .str = c.name });
            }
        }
        if (conds.items.len > 0 and (if (all) count == conds.items.len else count > 0)) break;
        if (time_up) break;
        if (it.compute_limit == 0) try it.limitOut();
        const step = if (it.hosts.event) |h| h.step else null;
        const got = if (step) |f| try f(it.hosts.event.?.ctx, it) else try doOne(it, true, false);
        if (limit.exceeded(it)) return limitExceeded(it);
        try waitCheck(it);
        if (!got) {
            if (conds.items.len == 0) return it.fail("can't wait: would wait forever", .{});
            return it.fail("can't wait for variable \"{s}\": would wait forever", .{conds.items[0].name});
        }
    }
    var left: i64 = -1;
    if (ms > 0 and !time_up) left = @max(@divFloor(deadline - try now(it), 1000), 0);
    if (!extended) return if (ms > 0) .{ .int = left } else Value.empty;
    if (ms > 0) {
        try events.append(a, .{ .str = "timeleft" });
        try events.append(a, .{ .int = left });
    }
    return value.newList(a, events.items);
}

fn cmdUpdate(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    // As vwait: no yield of the running coroutine in the handlers.
    @import("coro.zig").hold(it, 1);
    defer @import("coro.zig").hold(it, -1);
    var idle_only = false;
    if (argv.len == 2) {
        const o = try it.str(argv[1]);
        if (o.len == 0 or !std.mem.startsWith(u8, "idletasks", o)) return it.failCode("TCL LOOKUP INDEX option", "bad option \"{s}\": must be idletasks", .{o});
        idle_only = true;
    } else if (argv.len != 1) return it.wrongArgs("update ?idletasks?");
    const own = try waitStart(it);
    defer waitEnd(it, own);
    while (try doOne(it, false, idle_only)) {
        if (limit.exceeded(it)) return limitExceeded(it);
        try waitCheck(it);
        if (it.compute_limit == 0) try it.limitOut();
    }
    return Value.empty;
}

pub fn register(it: *Interp) std.mem.Allocator.Error!void {
    try it.register("after", cmdAfter);
    try it.register("vwait", cmdVwait);
    try it.register("update", cmdUpdate);
    if (it.tcl9()) try it.register("timer", cmdTimer);
    try it.register("tcl::Bgerror", cmdBgerror);
    if (comptime chan_ok) try it.register("fileevent", chan.cmdFileevent);
}

// ---- The event sources of a thread ----
//
// The loop of the C API (`Tcl_DoOneEvent` of `cext/notify.zig`) and the
// loop of an embedder, such as libztk, share these lists of the thread:
// the timer handlers of `Tcl_CreateTimerHandler`, the file handlers of
// `Tcl_CreateFileHandler`, and the sources of `Tcl_CreateEventSource`
// and of an embedder (`Source`). Each list belongs to one thread, as in
// Tcl. The core loop of an interpreter (`doOne`) does not read them.

/// The flags of `Tcl_DoOneEvent` that a source gets.
pub const WINDOW_EVENTS: c_int = 1 << 2;
pub const FILE_EVENTS: c_int = 1 << 3;
pub const TIMER_EVENTS: c_int = 1 << 4;
pub const IDLE_EVENTS: c_int = 1 << 5;

/// The masks of a file handler.
pub const READABLE: c_int = 1 << 1;
pub const WRITABLE: c_int = 1 << 2;
pub const EXCEPTION: c_int = 1 << 3;

/// The allocator of the lists: they live as long as their thread.
const src_gpa = std.heap.page_allocator;

fn srcIo() std.Io {
    return std.Io.Threaded.global_single_threaded.io();
}

/// Microseconds on the monotonic clock of the sources.
pub fn sourceNowUs() i64 {
    return @intCast(@divFloor(std.Io.Clock.awake.now(srcIo()).toNanoseconds(), 1000));
}

pub const TimerProc = *const fn (?*anyopaque) callconv(.c) void;
const SrcTimer = struct { at: i64, serial: u64, proc: TimerProc, cd: ?*anyopaque };
threadlocal var src_timers: std.ArrayList(SrcTimer) = .empty;
threadlocal var src_timer_serial: u64 = 0;

/// Adds a timer handler that runs `proc(cd)` once, `ms` from now. The
/// token is its serial number, so a token of a timer that ran or that
/// another thread made names no timer.
pub fn createTimer(ms: c_int, proc: TimerProc, cd: ?*anyopaque) std.mem.Allocator.Error!?*anyopaque {
    src_timer_serial += 1;
    try src_timers.append(src_gpa, .{ .at = sourceNowUs() + @as(i64, @max(ms, 0)) * 1000, .serial = src_timer_serial, .proc = proc, .cd = cd });
    return @ptrFromInt(src_timer_serial);
}

/// Deletes the timer of `token`. A token that names no timer of the
/// thread is ignored.
pub fn cancelTimer(token: ?*anyopaque) void {
    const serial: u64 = @intFromPtr(token);
    for (src_timers.items, 0..) |t, i| {
        if (t.serial == serial) {
            _ = src_timers.orderedRemove(i);
            return;
        }
    }
}

/// Runs the timer handlers that are due and that existed at the start,
/// in the order of their creation. Gives true when one ran.
pub fn runTimers() bool {
    const due = sourceNowUs();
    const last = src_timer_serial;
    var ran = false;
    while (true) {
        // The due timer that was made first. A callback can delete any
        // timer, so the list is read again after each one.
        var pick: ?usize = null;
        for (src_timers.items, 0..) |t, i| {
            if (t.at > due or t.serial > last) continue;
            if (pick == null or t.serial < src_timers.items[pick.?].serial) pick = i;
        }
        const i = pick orelse return ran;
        const t = src_timers.orderedRemove(i);
        t.proc(t.cd);
        ran = true;
    }
}

/// The time of the next timer handler, in microseconds of
/// `sourceNowUs`, or null.
pub fn nextTimer() ?i64 {
    var next: ?i64 = null;
    for (src_timers.items) |t| {
        if (next == null or t.at < next.?) next = t.at;
    }
    return next;
}

pub const FileProc = *const fn (?*anyopaque, c_int) callconv(.c) void;
const SrcFile = struct { fd: c_int, mask: c_int, proc: FileProc, cd: ?*anyopaque };
threadlocal var src_files: std.ArrayList(SrcFile) = .empty;

/// Adds the file handler of descriptor `fd`. A second handler of the
/// same descriptor replaces the first.
pub fn addFile(fd: c_int, mask: c_int, proc: FileProc, cd: ?*anyopaque) std.mem.Allocator.Error!void {
    for (src_files.items) |*f| {
        if (f.fd == fd) {
            f.* = .{ .fd = fd, .mask = mask, .proc = proc, .cd = cd };
            return;
        }
    }
    try src_files.append(src_gpa, .{ .fd = fd, .mask = mask, .proc = proc, .cd = cd });
}

pub fn deleteFile(fd: c_int) void {
    for (src_files.items, 0..) |f, i| {
        if (f.fd == fd) {
            _ = src_files.orderedRemove(i);
            return;
        }
    }
}

/// True when the thread has a file handler.
pub fn hasFiles() bool {
    return src_files.items.len > 0;
}

/// Runs the handlers of the descriptors that `poll` gives as ready, with
/// no wait. Gives true when one ran. Not on Windows, where Tcl has no
/// file handlers.
pub fn runFiles() bool {
    if (comptime @import("builtin").os.tag == .windows) return false;
    if (src_files.items.len == 0) return false;
    var fds: std.ArrayList(std.c.pollfd) = .empty;
    defer fds.deinit(src_gpa);
    const P = std.c.POLL;
    for (src_files.items) |f| {
        var ev: i16 = 0;
        if (f.mask & READABLE != 0) ev |= P.IN;
        if (f.mask & WRITABLE != 0) ev |= P.OUT;
        if (f.mask & EXCEPTION != 0) ev |= P.PRI;
        fds.append(src_gpa, .{ .fd = f.fd, .events = ev, .revents = 0 }) catch return false;
    }
    if (std.c.poll(fds.items.ptr, @intCast(fds.items.len), 0) <= 0) return false;
    var ran = false;
    for (fds.items) |p| {
        if (p.revents == 0) continue;
        var ready: c_int = 0;
        if (p.revents & (P.IN | P.HUP | P.ERR) != 0) ready |= READABLE;
        if (p.revents & P.OUT != 0) ready |= WRITABLE;
        if (p.revents & P.PRI != 0) ready |= EXCEPTION;
        // A callback can delete or change any handler.
        for (src_files.items) |f| {
            if (f.fd != p.fd) continue;
            const got = ready & f.mask;
            if (got != 0) {
                f.proc(f.cd, got);
                ran = true;
            }
            break;
        }
    }
    return ran;
}

/// An event source of a thread: a library with a loop of its own, such
/// as libztk with the windows of its Apps (ztk#1680), or a source of
/// `Tcl_CreateEventSource`.
pub const Source = struct {
    ctx: ?*anyopaque,
    /// One pass with the flags of `Tcl_DoOneEvent`. Gives true when a
    /// callback ran.
    run: *const fn (ctx: ?*anyopaque, flags: c_int) bool,
    /// The microseconds until the next event of the source, or null.
    next: ?*const fn (ctx: ?*anyopaque) ?i64 = null,
    /// Waits at most `us` microseconds for an event of the source, such
    /// as a message of a window. Null for a source with no wait.
    wait: ?*const fn (ctx: ?*anyopaque, us: i64) void = null,
};

threadlocal var src_list: std.ArrayList(Source) = .empty;

/// Adds an event source of this thread.
pub fn addSource(s: Source) std.mem.Allocator.Error!void {
    try src_list.append(src_gpa, s);
}

/// Removes the source of `ctx` from this thread.
pub fn removeSource(ctx: ?*anyopaque) void {
    for (src_list.items, 0..) |s, i| {
        if (s.ctx == ctx) {
            _ = src_list.orderedRemove(i);
            return;
        }
    }
}

/// One pass of each source of the thread, in the order of their
/// addition. A callback can remove a source, so the pass reads a copy
/// of the list and skips a source that is gone. Gives true at the first
/// source whose callback ran.
pub fn runSources(flags: c_int) bool {
    if (src_list.items.len == 0) return false;
    const all = src_gpa.dupe(Source, src_list.items) catch return false;
    defer src_gpa.free(all);
    for (all) |s| {
        const live = for (src_list.items) |x| {
            if (x.ctx == s.ctx) break true;
        } else false;
        if (live and s.run(s.ctx, flags)) return true;
    }
    return false;
}

/// The wait of the sources: the microseconds until the first `next` of
/// a source, `us` when it is sooner, and the first source with a
/// `wait`.
pub fn sourceWait(us: ?i64) struct { us: ?i64, waiter: ?Source } {
    var out = us;
    var waiter: ?Source = null;
    for (src_list.items) |s| {
        if (s.next) |f| if (f(s.ctx)) |n| {
            out = @min(out orelse n, @max(n, 0));
        };
        if (s.wait != null and waiter == null) waiter = s;
    }
    return .{ .us = out, .waiter = waiter };
}

/// Frees the timers, the file handlers, and the sources of this thread,
/// at its end.
pub fn freeSources() void {
    src_timers.deinit(src_gpa);
    src_files.deinit(src_gpa);
    src_list.deinit(src_gpa);
    src_timers = .empty;
    src_files = .empty;
    src_list = .empty;
}

test "event: the timers of a thread run once, in order, and a canceled one never runs" {
    const S = struct {
        var order: [4]u8 = undefined;
        var n: usize = 0;
        fn proc(cd: ?*anyopaque) callconv(.c) void {
            order[n] = @intCast(@intFromPtr(cd));
            n += 1;
        }
    };
    _ = try createTimer(0, &S.proc, @ptrFromInt(1));
    const b = try createTimer(0, &S.proc, @ptrFromInt(2));
    _ = try createTimer(0, &S.proc, @ptrFromInt(3));
    _ = try createTimer(60_000, &S.proc, @ptrFromInt(4));
    cancelTimer(b);
    try std.testing.expect(runTimers());
    try std.testing.expectEqualSlices(u8, &.{ 1, 3 }, S.order[0..S.n]);
    try std.testing.expect(!runTimers());
    try std.testing.expect(nextTimer() != null);
    freeSources();
    try std.testing.expect(nextTimer() == null);
}

test "event: a source of a thread runs and gives its wait" {
    const S = struct {
        var runs: u32 = 0;
        fn run(_: ?*anyopaque, _: c_int) bool {
            runs += 1;
            return true;
        }
        fn next(_: ?*anyopaque) ?i64 {
            return 500;
        }
    };
    var tag: u8 = 0;
    try addSource(.{ .ctx = &tag, .run = &S.run, .next = &S.next });
    try std.testing.expect(runSources(0));
    try std.testing.expectEqual(@as(?i64, 500), sourceWait(2000).us);
    try std.testing.expectEqual(@as(?i64, 100), sourceWait(100).us);
    removeSource(&tag);
    try std.testing.expect(!runSources(0));
    try std.testing.expectEqual(@as(u32, 1), S.runs);
    freeSources();
}
