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
const Interp = @import("../interp.zig").Interp;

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

const TimerProc = *const fn (?*anyopaque) callconv(.c) void;
const Timer = struct { at: i64, serial: u64, proc: TimerProc, cd: ?*anyopaque };
threadlocal var timers: std.ArrayList(*Timer) = .empty;
threadlocal var timer_serial: u64 = 0;

/// Step 2: the timers that are due and that existed at the start.
fn runTimers() bool {
    const now = nowUs();
    const last = timer_serial;
    var ran = false;
    while (true) {
        // The due timer that was made first. A callback can delete any
        // timer, so the list is read again after each one.
        var pick: ?usize = null;
        for (timers.items, 0..) |t, i| {
            if (t.at > now or t.serial > last) continue;
            if (pick == null or t.serial < timers.items[pick.?].serial) pick = i;
        }
        const i = pick orelse return ran;
        const t = timers.orderedRemove(i);
        const proc = t.proc;
        const cd = t.cd;
        gpa.destroy(t);
        proc(cd);
        ran = true;
    }
}

fn nextTimer() ?i64 {
    var next: ?i64 = null;
    for (timers.items) |t| {
        if (next == null or t.at < next.?) next = t.at;
    }
    return next;
}

const FileProc = *const fn (?*anyopaque, c_int) callconv(.c) void;
const File = struct { fd: c_int, mask: c_int, proc: FileProc, cd: ?*anyopaque };
threadlocal var files: std.ArrayList(File) = .empty;

const READABLE: c_int = 1 << 1;
const WRITABLE: c_int = 1 << 2;
const EXCEPTION: c_int = 1 << 3;

/// Step 3: the handlers of the descriptors that are ready.
fn runFiles() bool {
    if (comptime windows) return false;
    if (files.items.len == 0) return false;
    var fds: std.ArrayList(std.c.pollfd) = .empty;
    defer fds.deinit(gpa);
    const P = std.c.POLL;
    for (files.items) |f| {
        var ev: i16 = 0;
        if (f.mask & READABLE != 0) ev |= P.IN;
        if (f.mask & WRITABLE != 0) ev |= P.OUT;
        if (f.mask & EXCEPTION != 0) ev |= P.PRI;
        fds.append(gpa, .{ .fd = f.fd, .events = ev, .revents = 0 }) catch return false;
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
        for (files.items) |f| {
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

/// An event source of an embedder on this thread: a library with a loop
/// of its own, such as libztk with the windows of its Apps (ztk#1680).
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

threadlocal var sources: std.ArrayList(Source) = .empty;

/// Adds an event source of this thread. Its `run` gets each
/// `Tcl_DoOneEvent` of the thread after the interps.
pub fn addSource(s: Source) void {
    sources.append(gpa, s) catch panicText("out of memory");
}

/// Removes the source of `ctx` from this thread.
pub fn removeSource(ctx: ?*anyopaque) void {
    for (sources.items, 0..) |s, i| {
        if (s.ctx == ctx) {
            _ = sources.orderedRemove(i);
            return;
        }
    }
}

/// Step 5: one pass of each source. A callback can remove a source, so
/// the pass reads a copy of the list and skips a source that is gone.
fn runSources(flags: c_int) bool {
    if (sources.items.len == 0) return false;
    const all = gpa.dupe(Source, sources.items) catch return false;
    defer gpa.free(all);
    for (all) |s| {
        const live = for (sources.items) |x| {
            if (x.ctx == s.ctx) break true;
        } else false;
        if (live and s.run(s.ctx, flags)) return true;
    }
    return false;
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
        if (flags & DONT_WAIT != 0) return 0;
        const now = nowUs();
        var next: ?i64 = if (flags & TIMER_EVENTS != 0) nextTimer() else null;
        for (interps.items) |it| {
            const due = (event.nextDue(it) catch null) orelse continue;
            next = if (next) |n| @min(n, due) else due;
        }
        var us: ?i64 = if (next) |n| @max(n - now, 0) else null;
        var source_wait: ?Source = null;
        for (sources.items) |s| {
            if (s.next) |f| if (f(s.ctx)) |n| {
                us = @min(us orelse n, @max(n, 0));
            };
            if (s.wait != null and source_wait == null) source_wait = s;
        }
        if (files.items.len > 0 or interps.items.len > 0 or source_wait != null) us = @min(us orelse poll_us, poll_us);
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
    for (timers.items) |t| gpa.destroy(t);
    timers.deinit(gpa);
    files.deinit(gpa);
    sources.deinit(gpa);
}

pub const slots = struct {
    pub fn Tcl_DoOneEvent(flags: c_int) callconv(.c) c_int {
        return doOne(flags);
    }

    pub fn Tcl_CreateTimerHandler(ms: c_int, proc: TimerProc, cd: ?*anyopaque) callconv(.c) ?*anyopaque {
        const t = gpa.create(Timer) catch panicText("out of memory");
        timer_serial += 1;
        t.* = .{ .at = nowUs() + @as(i64, @max(ms, 0)) * 1000, .serial = timer_serial, .proc = proc, .cd = cd };
        timers.append(gpa, t) catch panicText("out of memory");
        return t;
    }

    /// A token that is not a timer of the thread, such as one that ran,
    /// is ignored.
    pub fn Tcl_DeleteTimerHandler(token: ?*anyopaque) callconv(.c) void {
        for (timers.items, 0..) |t, i| {
            if (@as(*anyopaque, t) == token) {
                _ = timers.orderedRemove(i);
                gpa.destroy(t);
                return;
            }
        }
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
    pub fn Tcl_CreateFileHandler(fd: c_int, mask: c_int, proc: FileProc, cd: ?*anyopaque) callconv(.c) void {
        for (files.items) |*f| {
            if (f.fd == fd) {
                f.* = .{ .fd = fd, .mask = mask, .proc = proc, .cd = cd };
                return;
            }
        }
        files.append(gpa, .{ .fd = fd, .mask = mask, .proc = proc, .cd = cd }) catch panicText("out of memory");
    }

    pub fn Tcl_DeleteFileHandler(fd: c_int) callconv(.c) void {
        for (files.items, 0..) |f, i| {
            if (f.fd == fd) {
                _ = files.orderedRemove(i);
                return;
            }
        }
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
