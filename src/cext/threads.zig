//! The thread slots of the native path, after the manual pages
//! `Thread.3`, `Tcl_GetThreadData`, `Tcl_ExitThread`, and `GetTime.3`
//! of Tcl 8.6: mutexes, conditions, thread data, threads, the exit
//! handlers of a thread, `Tcl_GetTime`, and `Tcl_Sleep`. Servers such as
//! AOLserver and the test commands of Tcl use them.
//!
//! A `Tcl_Mutex` and a `Tcl_Condition` are pointers that start as null.
//! The first lock or wait makes the pthread object under one global
//! lock. A `Tcl_ThreadDataKey` starts as null, and the first call gives
//! it a number. Each thread has its own block for each number, filled
//! with zeros. `Tcl_FinalizeThread` runs the exit handlers of the thread,
//! last in first, and frees its blocks.
//!
//! On Windows the pthread calls come from `pthread_windows.zig`: an
//! SRWLOCK, a CONDITION_VARIABLE, and CreateThread (ztcl#1368).
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const abi = @import("abi.zig");
const builtin = @import("builtin");
const obj = @import("obj.zig");

pub const slots = @This();

const c = if (builtin.os.tag == .windows) @import("pthread_windows.zig") else std.c;

/// The `Tcl_ThreadId` of a thread: its pthread_t, a pointer or an
/// integer.
fn idOf(t: c.pthread_t) ?*anyopaque {
    return @ptrFromInt(if (@typeInfo(c.pthread_t) == .int) t else @intFromPtr(t));
}

fn threadOf(id: ?*anyopaque) c.pthread_t {
    return if (@typeInfo(c.pthread_t) == .int) @intFromPtr(id) else @ptrFromInt(@intFromPtr(id));
}
const gpa = std.heap.c_allocator;
const panicText = obj.panicText;
const OK: c_int = 0;
const ERROR: c_int = 1;

/// Guards the first use of each mutex, condition, and data key.
var init_lock: c.pthread_mutex_t = .{};

/// A mutex of Tcl. At 9 a thread can lock it again (TIP 509): the
/// owner and the count make a plain lock recursive, and a wait on a
/// condition frees each level and takes them all again.
pub const Mutex = struct {
    lock: c.pthread_mutex_t = .{},
    owner: std.atomic.Value(usize) = .init(0),
    count: u32 = 0,
};
pub const Cond = c.pthread_cond_t;

/// The id of this thread for `Mutex.owner`: not zero.
fn selfId() usize {
    const t = c.pthread_self();
    const n: usize = if (@typeInfo(c.pthread_t) == .int) @intCast(t) else @intFromPtr(t);
    return n | @intFromBool(n == 0);
}

fn mutexOf(p: *?*Mutex) *Mutex {
    if (@atomicLoad(?*Mutex, p, .acquire)) |m| return m;
    _ = c.pthread_mutex_lock(&init_lock);
    defer _ = c.pthread_mutex_unlock(&init_lock);
    if (p.*) |m| return m;
    const m = gpa.create(Mutex) catch panicText("out of memory");
    m.* = .{};
    @atomicStore(?*Mutex, p, m, .release);
    return m;
}

pub fn Tcl_MutexLock(p: *?*Mutex) callconv(.c) void {
    const m = mutexOf(p);
    const me = selfId();
    if (m.owner.load(.monotonic) == me) {
        m.count += 1;
        return;
    }
    _ = c.pthread_mutex_lock(&m.lock);
    m.owner.store(me, .monotonic);
    m.count = 1;
}

pub fn Tcl_MutexUnlock(p: *?*Mutex) callconv(.c) void {
    const m = mutexOf(p);
    if (m.owner.load(.monotonic) != selfId()) return;
    m.count -= 1;
    if (m.count > 0) return;
    m.owner.store(0, .monotonic);
    _ = c.pthread_mutex_unlock(&m.lock);
}

pub fn Tcl_MutexFinalize(p: *?*Mutex) callconv(.c) void {
    _ = c.pthread_mutex_lock(&init_lock);
    defer _ = c.pthread_mutex_unlock(&init_lock);
    if (p.*) |m| {
        _ = c.pthread_mutex_destroy(&m.lock);
        gpa.destroy(m);
        p.* = null;
    }
}

fn condOf(p: *?*Cond) *Cond {
    if (@atomicLoad(?*Cond, p, .acquire)) |k| return k;
    _ = c.pthread_mutex_lock(&init_lock);
    defer _ = c.pthread_mutex_unlock(&init_lock);
    if (p.*) |k| return k;
    const k = gpa.create(Cond) catch panicText("out of memory");
    k.* = .{};
    @atomicStore(?*Cond, p, k, .release);
    return k;
}

/// `Tcl_Time` of tcl.h. At 9 `sec` is a `long long`, so on Windows,
/// where a `long` has 32 bits, the struct has another layout (ztcl#1361).
pub const Time = if (abi.version == .@"8.6") extern struct { sec: c_long, usec: c_long } else extern struct { sec: c_longlong, usec: c_long };

/// Waits on the condition with the mutex locked. A time is the longest
/// wait; null waits until a notify.
pub fn Tcl_ConditionWait(cp: *?*Cond, mp: *?*Mutex, t: ?*const Time) callconv(.c) void {
    const k = condOf(cp);
    const m = mutexOf(mp);
    const levels = m.count;
    m.count = 0;
    m.owner.store(0, .monotonic);
    defer {
        m.owner.store(selfId(), .monotonic);
        m.count = levels;
    }
    const limit = t orelse {
        _ = c.pthread_cond_wait(k, &m.lock);
        return;
    };
    var now: c.timespec = undefined;
    _ = c.clock_gettime(.REALTIME, &now);
    var ns: i64 = @as(i64, now.nsec) + @as(i64, limit.usec) * 1000;
    var s: i64 = @as(i64, now.sec) + limit.sec + @divFloor(ns, std.time.ns_per_s);
    ns = @mod(ns, std.time.ns_per_s);
    if (s < now.sec) s = now.sec;
    const abs: c.timespec = .{ .sec = @intCast(s), .nsec = @intCast(ns) };
    _ = c.pthread_cond_timedwait(k, &m.lock, &abs);
}

/// Wakes each thread that waits on the condition.
pub fn Tcl_ConditionNotify(cp: *?*Cond) callconv(.c) void {
    _ = c.pthread_cond_broadcast(condOf(cp));
}

pub fn Tcl_ConditionFinalize(cp: *?*Cond) callconv(.c) void {
    _ = c.pthread_mutex_lock(&init_lock);
    defer _ = c.pthread_mutex_unlock(&init_lock);
    if (cp.*) |k| {
        _ = c.pthread_cond_destroy(k);
        gpa.destroy(k);
        cp.* = null;
    }
}

var key_count: usize = 0;
threadlocal var blocks: std.ArrayList(?[*]u8) = .empty;

/// The block of `key` for this thread, `size` bytes of zeros on the
/// first call. The key holds its number plus 1.
pub fn Tcl_GetThreadData(key: *usize, size: abi.Size) callconv(.c) ?*anyopaque {
    var n = @atomicLoad(usize, key, .acquire);
    if (n == 0) {
        _ = c.pthread_mutex_lock(&init_lock);
        if (key.* == 0) {
            key_count += 1;
            @atomicStore(usize, key, key_count, .release);
        }
        n = key.*;
        _ = c.pthread_mutex_unlock(&init_lock);
    }
    const i = n - 1;
    if (blocks.items.len <= i) blocks.appendNTimes(gpa, null, i + 1 - blocks.items.len) catch panicText("out of memory");
    if (blocks.items[i] == null) {
        const p: [*]u8 = @ptrCast(c.calloc(1, @intCast(@max(size, 1))) orelse panicText("out of memory"));
        blocks.items[i] = p;
    }
    return blocks.items[i];
}

pub const ExitProc = *const fn (?*anyopaque) callconv(.c) void;
const Handler = struct { proc: ExitProc, cd: ?*anyopaque };
threadlocal var exit_handlers: std.ArrayList(Handler) = .empty;

pub fn Tcl_CreateThreadExitHandler(proc: ExitProc, cd: ?*anyopaque) callconv(.c) void {
    exit_handlers.append(gpa, .{ .proc = proc, .cd = cd }) catch panicText("out of memory");
}

pub fn Tcl_DeleteThreadExitHandler(proc: ExitProc, cd: ?*anyopaque) callconv(.c) void {
    for (exit_handlers.items, 0..) |h, i| {
        if (h.proc == proc and h.cd == cd) {
            _ = exit_handlers.orderedRemove(i);
            return;
        }
    }
}

/// Runs the exit handlers of this thread, last in first, and frees its
/// thread data.
pub fn Tcl_FinalizeThread() callconv(.c) void {
    @import("notify.zig").finalizeThread();
    while (exit_handlers.pop()) |h| h.proc(h.cd);
    exit_handlers.deinit(gpa);
    for (blocks.items) |b| if (b) |p| c.free(p);
    blocks.deinit(gpa);
}

pub fn Tcl_GetCurrentThread() callconv(.c) ?*anyopaque {
    return idOf(c.pthread_self());
}

pub const ThreadProc = *const fn (?*anyopaque) callconv(.c) void;
const Start = struct { proc: ThreadProc, cd: ?*anyopaque };

fn startThread(arg: ?*anyopaque) callconv(.c) ?*anyopaque {
    const s: *Start = @ptrCast(@alignCast(arg.?));
    const proc = s.proc;
    const cd = s.cd;
    gpa.destroy(s);
    proc(cd);
    return null;
}

const TCL_THREAD_JOINABLE: c_int = 1;

pub fn Tcl_CreateThread(id: *?*anyopaque, proc: ThreadProc, cd: ?*anyopaque, stack: c_int, flags: c_int) callconv(.c) c_int {
    const s = gpa.create(Start) catch return ERROR;
    s.* = .{ .proc = proc, .cd = cd };
    var attr: c.pthread_attr_t = undefined;
    _ = c.pthread_attr_init(&attr);
    if (stack > 0) _ = c.pthread_attr_setstacksize(&attr, @intCast(stack));
    var t: c.pthread_t = undefined;
    if (c.pthread_create(&t, &attr, &startThread, s) != .SUCCESS) {
        gpa.destroy(s);
        return ERROR;
    }
    if (flags & TCL_THREAD_JOINABLE == 0) _ = c.pthread_detach(t);
    id.* = idOf(t);
    return OK;
}

pub fn Tcl_JoinThread(id: ?*anyopaque, result: ?*c_int) callconv(.c) c_int {
    const t = threadOf(id);
    var v: ?*anyopaque = null;
    if (c.pthread_join(t, &v) != .SUCCESS) return ERROR;
    if (result) |r| r.* = @truncate(@as(isize, @bitCast(@intFromPtr(v))));
    return OK;
}

/// Ends this thread with `status`, the result of Tcl_JoinThread, after
/// Tcl_FinalizeThread.
pub fn Tcl_ExitThread(status: c_int) callconv(.c) noreturn {
    Tcl_FinalizeThread();
    c.pthread_exit(@ptrFromInt(@as(usize, @bitCast(@as(isize, status)))));
}

pub fn Tcl_GetTime(t: *Time) callconv(.c) void {
    var now: c.timespec = undefined;
    _ = c.clock_gettime(.REALTIME, &now);
    t.* = .{ .sec = @intCast(now.sec), .usec = @intCast(@divTrunc(now.nsec, 1000)) };
}

pub fn Tcl_Sleep(ms: c_int) callconv(.c) void {
    if (ms <= 0) return;
    const ts: c.timespec = .{ .sec = @divTrunc(ms, 1000), .nsec = @rem(ms, 1000) * std.time.ns_per_ms };
    _ = c.nanosleep(&ts, null);
}

/// An async handler of `Tcl_AsyncCreate`. `Tcl_AsyncMark` is safe in a
/// signal handler: it sets a flag. A C command of a package calls
/// `Tcl_AsyncInvoke` when it returns, as Tcl does after each command:
/// it runs the first marked handler in the order of creation, then looks
/// again from the first, until none is marked. A handler does not run
/// while a handler of the same thread runs.
pub const AsyncProc = *const fn (?*anyopaque, ?*anyopaque, c_int) callconv(.c) c_int;
pub const Async = struct {
    proc: AsyncProc,
    cd: ?*anyopaque,
    ready: std.atomic.Value(bool) = .init(false),
    next: ?*Async = null,
};
var async_list: ?*Async = null;
var async_any: std.atomic.Value(bool) = .init(false);
threadlocal var async_active = false;

pub fn Tcl_AsyncCreate(proc: AsyncProc, cd: ?*anyopaque) callconv(.c) ?*Async {
    const a = gpa.create(Async) catch return null;
    a.* = .{ .proc = proc, .cd = cd };
    _ = c.pthread_mutex_lock(&init_lock);
    defer _ = c.pthread_mutex_unlock(&init_lock);
    var p = &async_list;
    while (p.*) |x| p = &x.next;
    p.* = a;
    @import("host.zig").async_invoke = &Tcl_AsyncInvoke;
    return a;
}

pub fn Tcl_AsyncMark(a: *Async) callconv(.c) void {
    a.ready.store(true, .release);
    async_any.store(true, .release);
}

pub fn Tcl_AsyncReady() callconv(.c) c_int {
    return @intFromBool(async_any.load(.acquire));
}

pub fn Tcl_AsyncInvoke(ip: ?*anyopaque, code: c_int) callconv(.c) c_int {
    if (async_active or !async_any.load(.acquire)) return code;
    async_active = true;
    defer async_active = false;
    var r = code;
    while (async_any.swap(false, .acq_rel)) {
        while (nextReady()) |a| r = a.proc(a.cd, ip, r);
    }
    return r;
}

/// The first marked handler, unmarked. A handler can delete handlers, so
/// each look starts again from the first.
fn nextReady() ?*Async {
    _ = c.pthread_mutex_lock(&init_lock);
    defer _ = c.pthread_mutex_unlock(&init_lock);
    var it = async_list;
    while (it) |a| : (it = a.next) {
        if (a.ready.swap(false, .acq_rel)) return a;
    }
    return null;
}

pub fn Tcl_AsyncDelete(a: *Async) callconv(.c) void {
    _ = c.pthread_mutex_lock(&init_lock);
    defer _ = c.pthread_mutex_unlock(&init_lock);
    var p = &async_list;
    while (p.*) |x| : (p = &x.next) {
        if (x == a) {
            p.* = a.next;
            gpa.destroy(a);
            return;
        }
    }
}

/// The notifier of a thread. ztcl runs its own event loop in each
/// interp, so the notifier data is a token with no state.
var notifier_token: u8 = 0;

pub fn Tcl_InitNotifier() callconv(.c) ?*anyopaque {
    return &notifier_token;
}

pub fn Tcl_FinalizeNotifier(_: ?*anyopaque) callconv(.c) void {}

test "threads: two threads with Tcl_MutexLock, a timed Tcl_ConditionWait, and Tcl_ConditionNotify" {
    const Shared = struct {
        var m: ?*Mutex = null;
        var k: ?*Cond = null;
        var ready: bool = false;
        var seen: bool = false;
        fn run(_: ?*anyopaque) callconv(.c) void {
            Tcl_MutexLock(&m);
            ready = true;
            Tcl_ConditionNotify(&k);
            Tcl_MutexUnlock(&m);
            Tcl_ExitThread(5);
        }
    };
    // A wait with a time limit and no notify ends at its time. A wait
    // may also end early with no notify (Thread.3), so the test waits
    // again until 30 ms have passed. A wait that ends at once needs
    // thousands of calls for that, and a wait that keeps to its time
    // needs one or two.
    var t0: Time = undefined;
    Tcl_GetTime(&t0);
    var calls: usize = 0;
    var us: i64 = 0;
    Tcl_MutexLock(&Shared.m);
    while (us < 30_000 and calls < 1000) : (calls += 1) {
        Tcl_ConditionWait(&Shared.k, &Shared.m, &.{ .sec = 0, .usec = 30_000 });
        var t1: Time = undefined;
        Tcl_GetTime(&t1);
        us = (t1.sec - t0.sec) * 1_000_000 + (t1.usec - t0.usec);
    }
    Tcl_MutexUnlock(&Shared.m);
    try std.testing.expect(calls <= 10);
    try std.testing.expect(us < 5_000_000);
    // A second thread sets the flag and notifies.
    var id: ?*anyopaque = null;
    try std.testing.expectEqual(OK, Tcl_CreateThread(&id, &Shared.run, null, 0, TCL_THREAD_JOINABLE));
    Tcl_MutexLock(&Shared.m);
    while (!Shared.ready) Tcl_ConditionWait(&Shared.k, &Shared.m, &.{ .sec = 5, .usec = 0 });
    Shared.seen = Shared.ready;
    Tcl_MutexUnlock(&Shared.m);
    var status: c_int = 0;
    try std.testing.expectEqual(OK, Tcl_JoinThread(id, &status));
    try std.testing.expect(Shared.seen);
    try std.testing.expectEqual(@as(c_int, 5), status);
    try std.testing.expect(id != Tcl_GetCurrentThread());
    Tcl_ConditionFinalize(&Shared.k);
    Tcl_MutexFinalize(&Shared.m);
}

test "a mutex locks again in its thread, and a wait frees each level" {
    var m: ?*Mutex = null;
    var k: ?*Cond = null;
    Tcl_MutexLock(&m);
    Tcl_MutexLock(&m);
    try std.testing.expectEqual(@as(u32, 2), m.?.count);
    const t: Time = .{ .sec = 0, .usec = 1000 };
    Tcl_ConditionWait(&k, &m, &t);
    try std.testing.expectEqual(@as(u32, 2), m.?.count);
    Tcl_MutexUnlock(&m);
    Tcl_MutexUnlock(&m);
    try std.testing.expectEqual(@as(usize, 0), m.?.owner.load(.monotonic));
    Tcl_ConditionFinalize(&k);
    Tcl_MutexFinalize(&m);
}
