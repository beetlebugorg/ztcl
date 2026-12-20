//! The event functions of the C API (ztcl#1969), after the manual pages
//! `DoOneEvent.3`, `CrtTimerHdlr.3`, `CrtFileHdlr.3`, and `Notifier.3`
//! of Tcl 8.6: `Tcl_DoOneEvent`, the timer handlers, the file handlers,
//! `Tcl_QueueEvent`, `Tcl_ThreadQueueEvent`, and `Tcl_ThreadAlert`.
//! Python's `_tkinter` runs its main loop with them.
//!
//! Each thread has a queue of `Tcl_Event`. The queues of all threads are
//! in one list, where `Tcl_ThreadQueueEvent` finds a queue by its thread
//! id. A queue is a list linked through `nextPtr`, as in Tcl, with a
//! lock, a condition, and the flags `added` and `alerted`. The timers of
//! `Tcl_CreateTimerHandler`, the file handlers of `Tcl_CreateFileHandler`,
//! and the interps of `Tcl_CreateInterp` are lists of the thread.
//!
//! One `Tcl_DoOneEvent` tries these steps in order, and gives 1 at the
//! first one that runs a callback:
//!
//! 1. The first queued event whose proc gives 1. The proc is null while
//!    it runs, so a nested `Tcl_DoOneEvent` skips the event, as in Tcl.
//!    The event is then freed with `Tcl_Free`.
//! 2. With `TCL_TIMER_EVENTS`, the timers that are due, in the order of
//!    their creation. A timer that a callback makes waits for a later
//!    call.
//! 3. With `TCL_FILE_EVENTS`, the file handlers of the descriptors that
//!    `poll` gives as ready (not on Windows, where Tcl has no file
//!    handlers).
//! 4. One pass of the event loop of ztcl (`event.doOne`) of each interp
//!    of the thread: its `after` timers, its `fileevent` handlers, and
//!    its idle scripts. With `TCL_IDLE_EVENTS` alone, only the idle
//!    scripts.
//! 5. One pass of each event source of the thread (`Source`): an
//!    embedder with a loop of its own, such as libztk with the windows of
//!    its Apps (ztk#1680). libztk calls `addSource` and keeps no notifier
//!    of its own.
//! 6. With `TCL_IDLE_EVENTS`, the idle handlers of `Tcl_DoWhenIdle` that
//!    are there at the start of the step, in order.
//!
//! When no step ran and `TCL_DONT_WAIT` is not set, the thread waits on
//! the condition of its queue until the next timer, a `Tcl_ThreadAlert`,
//! or a `Tcl_QueueEvent` of its own thread. With a file handler or an
//! interp, the wait is at most 20 ms, and then the steps run again. A
//! source with a `wait` waits in its place, also at most 20 ms, so a
//! `Tcl_ThreadAlert` ends it in that time.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const threads = @import("threads.zig");
const obj = @import("obj.zig");
const event = @import("../event.zig");
const Interp = @import("../interp/interp.zig").Interp;

const gpa = std.heap.c_allocator;
const panicText = obj.panicText;
const windows = builtin.os.tag == .windows;

pub const DONT_WAIT: c_int = 1 << 1;
pub const WINDOW_EVENTS: c_int = 1 << 2;
pub const FILE_EVENTS: c_int = 1 << 3;
pub const TIMER_EVENTS: c_int = 1 << 4;
pub const IDLE_EVENTS: c_int = 1 << 5;
const ANY = WINDOW_EVENTS | FILE_EVENTS | TIMER_EVENTS | IDLE_EVENTS;

const QUEUE_TAIL: c_int = 0;
const QUEUE_HEAD: c_int = 1;
const QUEUE_MARK: c_int = 2;

/// The longest wait of a thread with a file handler or an interp.
const poll_us: i64 = 20_000;

/// `Tcl_Event`: the header of each event. The rest of the event belongs
/// to its creator.
pub const Event = extern struct {
    proc: ?*const fn (*Event, c_int) callconv(.c) c_int,
    next: ?*Event,
};

const Queue = struct {
    owner: ?*anyopaque,
    lock: ?*threads.Mutex = null,
    cond: ?*threads.Cond = null,
    head: ?*Event = null,
    tail: ?*Event = null,
    /// The last event that `TCL_QUEUE_MARK` put in.
    mark: ?*Event = null,
    /// An event came in since the last wait.
    added: bool = false,
    /// `Tcl_ThreadAlert` since the last wait.
    alerted: bool = false,
};

var queues_lock: ?*threads.Mutex = null;
var queues: std.ArrayList(*Queue) = .empty;
threadlocal var mine: ?*Queue = null;

fn io() std.Io {
    return std.Io.Threaded.global_single_threaded.io();
}

/// Microseconds on the clock of the event loop of ztcl (`app.zig`).
fn nowUs() i64 {
    return @intCast(@divFloor(std.Io.Clock.awake.now(io()).toNanoseconds(), 1000));
}

/// The queue of thread `id`, made on the first use. A thread can get
/// events before its first `Tcl_DoOneEvent`.
fn queueOf(id: ?*anyopaque) *Queue {
    threads.Tcl_MutexLock(&queues_lock);
    defer threads.Tcl_MutexUnlock(&queues_lock);
    for (queues.items) |q| if (q.owner == id) return q;
    const q = gpa.create(Queue) catch panicText("out of memory");
    q.* = .{ .owner = id };
    queues.append(gpa, q) catch panicText("out of memory");
    return q;
}

fn myQueue() *Queue {
    if (mine) |q| return q;
    const q = queueOf(threads.Tcl_GetCurrentThread());
    mine = q;
    return q;
}

fn put(q: *Queue, ev: *Event, position: c_int) void {
    threads.Tcl_MutexLock(&q.lock);
    defer threads.Tcl_MutexUnlock(&q.lock);
    switch (position) {
        QUEUE_HEAD => {
            ev.next = q.head;
            q.head = ev;
            if (q.tail == null) q.tail = ev;
        },
        QUEUE_MARK => {
            if (q.mark) |m| {
                ev.next = m.next;
                m.next = ev;
            } else {
                ev.next = q.head;
                q.head = ev;
            }
            if (ev.next == null) q.tail = ev;
            q.mark = ev;
        },
        else => {
            ev.next = null;
            if (q.tail) |t| t.next = ev else q.head = ev;
            q.tail = ev;
        },
    }
    q.added = true;
    event.foreign = &foreignPass;
}

/// A pass of the event loop of ztcl, as in `vwait`, runs the first
/// queued event of this thread whose proc gives 1, as Tcl does.
fn foreignPass(_: *Interp) bool {
    return runQueued(myQueue(), ANY);
}

/// Takes `ev` out of the list of `q`, with the lock held.
fn unlink(q: *Queue, ev: *Event) void {
    var prev: ?*Event = null;
    var e = q.head;
    while (e) |x| : (e = x.next) {
        if (x != ev) {
            prev = x;
            continue;
        }
        if (prev) |p| p.next = x.next else q.head = x.next;
        if (q.tail == x) q.tail = prev;
        if (q.mark == x) q.mark = prev;
        return;
    }
}

/// Step 1: the first queued event whose proc gives 1.
fn runQueued(q: *Queue, flags: c_int) bool {
    threads.Tcl_MutexLock(&q.lock);
    var e = q.head;
    while (e) |ev| {
        const proc = ev.proc orelse {
            e = ev.next;
            continue;
        };
        ev.proc = null;
        threads.Tcl_MutexUnlock(&q.lock);
        const done = proc(ev, flags) != 0;
        threads.Tcl_MutexLock(&q.lock);
        if (done) {
            unlink(q, ev);
            threads.Tcl_MutexUnlock(&q.lock);
            @import("mem.zig").slots.Tcl_Free(@ptrCast(ev));
            return true;
        }
        ev.proc = proc;
        e = ev.next;
    }
    threads.Tcl_MutexUnlock(&q.lock);
    return false;
}

// Steps 2, 3, and 5 use the lists of the thread in `event.zig`: the
// timer handlers, the file handlers, and the event sources.
const runTimers = event.runTimers;
const nextTimer = event.nextTimer;
const runFiles = event.runFiles;
const runSources = event.runSources;

threadlocal var interps: std.ArrayList(*Interp) = .empty;

/// An interp of `Tcl_CreateInterp` on this thread (`app.zig`).
pub fn addInterp(it: *Interp) void {
    interps.append(gpa, it) catch {};
}

pub fn removeInterp(it: *Interp) void {
    for (interps.items, 0..) |x, i| {
        if (x == it) {
            _ = interps.orderedRemove(i);
            return;
        }
    }
}

/// Step 4: one pass of the event loop of each interp of the thread. A
/// script can delete an interp, so the pass reads a copy of the list and
/// skips an interp that is gone.
fn runInterps(flags: c_int) bool {
    if (interps.items.len == 0) return false;
    const idle_only = flags & (WINDOW_EVENTS | FILE_EVENTS | TIMER_EVENTS) == 0;
    const all = gpa.dupe(*Interp, interps.items) catch return false;
    defer gpa.free(all);
    for (all) |it| {
        if (std.mem.indexOfScalar(*Interp, interps.items, it) == null) continue;
        if (event.doOne(it, false, idle_only) catch true) return true;
    }
    return false;
}

/// An event source of an embedder on this thread (`event.Source`): a
/// library with a loop of its own, such as libztk with the windows of
/// its Apps (ztk#1680).
pub const Source = event.Source;

/// Adds an event source of this thread. Its `run` gets each
/// `Tcl_DoOneEvent` of the thread after the interps.
pub fn addSource(s: Source) void {
    event.addSource(s) catch panicText("out of memory");
}

/// Removes the source of `ctx` from this thread.
pub fn removeSource(ctx: ?*anyopaque) void {
    event.removeSource(ctx);
}

/// A source of `Tcl_CreateEventSource`: before each wait its `setup`
/// can shorten the wait with `Tcl_SetMaxBlockTime`, and its `check`
/// queues the events that are ready with `Tcl_QueueEvent`. A pass of
/// the source calls both, then runs the first queued event, as one
/// `Tcl_DoOneEvent` of Tcl does.
const SetupProc = *const fn (?*anyopaque, c_int) callconv(.c) void;
const CSource = struct { setup: ?SetupProc, check: ?SetupProc, cd: ?*anyopaque };

/// The shortest wait that a `setup` asked for in this pass, in
/// microseconds.
threadlocal var max_block: ?i64 = null;

/// The sources of `Tcl_CreateEventSource` of this thread.
threadlocal var c_sources: std.ArrayList(*CSource) = .empty;

fn cRun(ctx: ?*anyopaque, flags: c_int) bool {
    const c: *CSource = @ptrCast(@alignCast(ctx.?));
    if (c.setup) |f| f(c.cd, flags);
    if (c.check) |f| f(c.cd, flags);
    return runQueued(myQueue(), flags);
}

fn cNext(ctx: ?*anyopaque) ?i64 {
    const c: *CSource = @ptrCast(@alignCast(ctx.?));
    max_block = null;
    if (c.setup) |f| f(c.cd, ANY);
    return max_block;
}

/// Waits until `us` microseconds pass, an alert, or an event of this
/// thread. Null waits with no limit.
fn wait(q: *Queue, us: ?i64) void {
    threads.Tcl_MutexLock(&q.lock);
    defer threads.Tcl_MutexUnlock(&q.lock);
    if (!q.alerted and !q.added) {
        if (us) |n| {
            const t: threads.Time = .{ .sec = @intCast(@divFloor(n, 1_000_000)), .usec = @intCast(@mod(n, 1_000_000)) };
            threads.Tcl_ConditionWait(&q.cond, &q.lock, &t);
        } else threads.Tcl_ConditionWait(&q.cond, &q.lock, null);
    }
    q.alerted = false;
    q.added = false;
}

/// True when an alert or an event of this thread came since the last
/// wait. It clears the two flags.
fn pending(q: *Queue) bool {
    threads.Tcl_MutexLock(&q.lock);
    defer threads.Tcl_MutexUnlock(&q.lock);
    const p = q.alerted or q.added;
    q.alerted = false;
    q.added = false;
    return p;
}

/// The idle handlers of `Tcl_DoWhenIdle` of this thread, in order.
const Idle = struct { proc: *const fn (?*anyopaque) callconv(.c) void, cd: ?*anyopaque };
threadlocal var idles: std.ArrayList(Idle) = .empty;

/// Runs the idle handlers that are there now. A handler that one of them
/// adds waits for the next pass, as in Tcl.
fn runIdles() bool {
    const n = idles.items.len;
    if (n == 0) return false;
    var i: usize = 0;
    while (i < n and idles.items.len > 0) : (i += 1) {
        const h = idles.orderedRemove(0);
        h.proc(h.cd);
    }
    return true;
}

fn doOne(flags_in: c_int) c_int {
    var flags = flags_in;
    if (flags & ANY == 0) flags |= ANY;
    const q = myQueue();
    while (true) {
        if (runQueued(q, flags)) return 1;
        if (flags & TIMER_EVENTS != 0 and runTimers()) return 1;
        if (flags & FILE_EVENTS != 0 and runFiles()) return 1;
        if (flags & (TIMER_EVENTS | FILE_EVENTS | IDLE_EVENTS) != 0 and runInterps(flags)) return 1;
        if (runSources(flags)) return 1;
        if (flags & IDLE_EVENTS != 0 and runIdles()) return 1;
        if (flags & DONT_WAIT != 0) return 0;
        const now = nowUs();
        var next: ?i64 = if (flags & TIMER_EVENTS != 0) nextTimer() else null;
        for (interps.items) |it| {
            const due = (event.nextDue(it) catch null) orelse continue;
            next = if (next) |n| @min(n, due) else due;
        }
        const sw = event.sourceWait(if (next) |n| @max(n - now, 0) else null);
        var us = sw.us;
        const source_wait = sw.waiter;
        if (event.hasFiles() or interps.items.len > 0 or source_wait != null) us = @min(us orelse poll_us, poll_us);
        if (source_wait) |s| {
            if (!pending(q)) s.wait.?(s.ctx, us.?);
        } else wait(q, us);
    }
}

/// Drops the queue of the thread and frees its events
/// (`Tcl_FinalizeThread`).
pub fn finalizeThread() void {
    const q = mine orelse return;
    mine = null;
    threads.Tcl_MutexLock(&queues_lock);
    for (queues.items, 0..) |x, i| {
        if (x == q) {
            _ = queues.swapRemove(i);
            break;
        }
    }
    threads.Tcl_MutexUnlock(&queues_lock);
    var e = q.head;
    while (e) |ev| {
        e = ev.next;
        @import("mem.zig").slots.Tcl_Free(@ptrCast(ev));
    }
    threads.Tcl_MutexFinalize(&q.lock);
    threads.Tcl_ConditionFinalize(&q.cond);
    gpa.destroy(q);
    event.freeSources();
    for (c_sources.items) |c| gpa.destroy(c);
    c_sources.deinit(gpa);
    c_sources = .empty;
}

pub const slots = struct {
    pub fn Tcl_DoOneEvent(flags: c_int) callconv(.c) c_int {
        return doOne(flags);
    }

    pub fn Tcl_CreateTimerHandler(ms: c_int, proc: event.TimerProc, cd: ?*anyopaque) callconv(.c) ?*anyopaque {
        return event.createTimer(ms, proc, cd) catch panicText("out of memory");
    }

    /// A token that is not a timer of the thread, such as one that ran,
    /// is ignored.
    pub fn Tcl_DeleteTimerHandler(token: ?*anyopaque) callconv(.c) void {
        event.cancelTimer(token);
    }

    pub fn Tcl_DoWhenIdle(proc: *const fn (?*anyopaque) callconv(.c) void, cd: ?*anyopaque) callconv(.c) void {
        idles.append(std.heap.c_allocator, .{ .proc = proc, .cd = cd }) catch panicText("out of memory");
    }

    /// Removes each idle handler with this proc and client data.
    pub fn Tcl_CancelIdleCall(proc: *const fn (?*anyopaque) callconv(.c) void, cd: ?*anyopaque) callconv(.c) void {
        var i: usize = 0;
        while (i < idles.items.len) {
            if (idles.items[i].proc == proc and idles.items[i].cd == cd) _ = idles.orderedRemove(i) else i += 1;
        }
    }

    pub fn Tcl_CreateEventSource(setup: ?SetupProc, check: ?SetupProc, cd: ?*anyopaque) callconv(.c) void {
        const c = gpa.create(CSource) catch panicText("out of memory");
        c.* = .{ .setup = setup, .check = check, .cd = cd };
        c_sources.append(gpa, c) catch panicText("out of memory");
        addSource(.{ .ctx = c, .run = &cRun, .next = &cNext });
    }

    /// Deletes the first source with the same three values, as in Tcl.
    pub fn Tcl_DeleteEventSource(setup: ?SetupProc, check: ?SetupProc, cd: ?*anyopaque) callconv(.c) void {
        for (c_sources.items, 0..) |c, i| {
            if (c.setup == setup and c.check == check and c.cd == cd) {
                _ = c_sources.orderedRemove(i);
                removeSource(c);
                gpa.destroy(c);
                return;
            }
        }
    }

    /// Shortens the next wait of `Tcl_DoOneEvent` to `t`, from a `setup`
    /// of an event source.
    pub fn Tcl_SetMaxBlockTime(t: *const threads.Time) callconv(.c) void {
        const us: i64 = @as(i64, @intCast(t.sec)) * 1_000_000 + @as(i64, @intCast(t.usec));
        max_block = if (max_block) |m| @min(m, us) else us;
    }

    pub fn Tcl_QueueEvent(ev: *Event, position: c_int) callconv(.c) void {
        put(myQueue(), ev, position);
    }

    /// Takes out each event of the queue of this thread for which `proc`
    /// gives 1, and frees it with `Tcl_Free`. An event that runs is not
    /// in the list while its proc is null, so it stays.
    pub fn Tcl_DeleteEvents(proc: *const fn (*Event, ?*anyopaque) callconv(.c) c_int, cd: ?*anyopaque) callconv(.c) void {
        const q = myQueue();
        threads.Tcl_MutexLock(&q.lock);
        defer threads.Tcl_MutexUnlock(&q.lock);
        var e = q.head;
        while (e) |ev| {
            e = ev.next;
            if (ev.proc == null or proc(ev, cd) == 0) continue;
            unlink(q, ev);
            @import("mem.zig").slots.Tcl_Free(@ptrCast(ev));
        }
    }

    /// Queues `ev` for thread `id`. It does not wake the thread: the
    /// caller calls `Tcl_ThreadAlert`, as in Tcl.
    pub fn Tcl_ThreadQueueEvent(id: ?*anyopaque, ev: *Event, position: c_int) callconv(.c) void {
        put(queueOf(id), ev, position);
    }

    pub fn Tcl_ThreadAlert(id: ?*anyopaque) callconv(.c) void {
        const q = queueOf(id);
        threads.Tcl_MutexLock(&q.lock);
        defer threads.Tcl_MutexUnlock(&q.lock);
        q.alerted = true;
        threads.Tcl_ConditionNotify(&q.cond);
    }
};

/// The file handlers, which Tcl has on Unix only.
pub const file_slots = if (windows) struct {} else struct {
    /// A second handler of the same descriptor replaces the
    /// first.
    pub fn Tcl_CreateFileHandler(fd: c_int, mask: c_int, proc: event.FileProc, cd: ?*anyopaque) callconv(.c) void {
        event.addFile(fd, mask, proc, cd) catch panicText("out of memory");
    }

    pub fn Tcl_DeleteFileHandler(fd: c_int) callconv(.c) void {
        event.deleteFile(fd);
    }
};

test "cext: notify: a source runs in Tcl_DoOneEvent until it is removed" {
    // The stub library of packages (`cext_stubs.zig`) has no interpreter.
    if (comptime !@hasDecl(@import("build_options"), "cext")) return error.SkipZigTest;
    const S = struct {
        var runs: u32 = 0;
        var left: u32 = 2;
        fn run(_: ?*anyopaque, _: c_int) bool {
            runs += 1;
            if (left == 0) return false;
            left -= 1;
            return true;
        }
    };
    var tag: u8 = 0;
    addSource(.{ .ctx = &tag, .run = &S.run });
    try std.testing.expectEqual(@as(c_int, 1), doOne(DONT_WAIT));
    try std.testing.expectEqual(@as(c_int, 1), doOne(DONT_WAIT));
    try std.testing.expectEqual(@as(c_int, 0), doOne(DONT_WAIT));
    try std.testing.expectEqual(@as(u32, 3), S.runs);
    removeSource(&tag);
    try std.testing.expectEqual(@as(c_int, 0), doOne(DONT_WAIT));
    try std.testing.expectEqual(@as(u32, 3), S.runs);
    finalizeThread();
}

test "cext: notify: Tcl_CreateEventSource queues and runs an event, and its setup sets the wait" {
    if (comptime !@hasDecl(@import("build_options"), "cext")) return error.SkipZigTest;
    const S = struct {
        var setups: u32 = 0;
        var ran: u32 = 0;
        var queued = false;
        fn proc(_: *Event, _: c_int) callconv(.c) c_int {
            ran += 1;
            return 1;
        }
        fn setup(_: ?*anyopaque, _: c_int) callconv(.c) void {
            setups += 1;
            const t: threads.Time = .{ .sec = 0, .usec = 250 };
            slots.Tcl_SetMaxBlockTime(&t);
        }
        fn check(_: ?*anyopaque, _: c_int) callconv(.c) void {
            if (queued) return;
            queued = true;
            const ev: *Event = @ptrCast(@alignCast(@import("mem.zig").slots.Tcl_Alloc(@intCast(@sizeOf(Event)))));
            ev.* = .{ .proc = &proc, .next = null };
            slots.Tcl_QueueEvent(ev, QUEUE_TAIL);
        }
    };
    slots.Tcl_CreateEventSource(&S.setup, &S.check, null);
    try std.testing.expectEqual(@as(c_int, 1), doOne(DONT_WAIT));
    try std.testing.expectEqual(@as(u32, 1), S.ran);
    const w = event.sourceWait(null);
    try std.testing.expectEqual(@as(?i64, 250), w.us);
    slots.Tcl_DeleteEventSource(&S.setup, &S.check, null);
    const before = S.setups;
    try std.testing.expectEqual(@as(c_int, 0), doOne(DONT_WAIT));
    try std.testing.expectEqual(before, S.setups);
    finalizeThread();
}
