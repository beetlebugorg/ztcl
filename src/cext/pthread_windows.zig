//! The calls of `std.c` that `threads.zig` makes, on Windows (ztcl#1368):
//! a mutex is an SRWLOCK, a condition is a CONDITION_VARIABLE, and a
//! thread comes from CreateThread. Each one has the name and the form of
//! its pthread call, so `threads.zig` is the same code on each system.
//!
//! The id of a thread is its thread id of Windows, as in Tcl there. The
//! handle of a joinable thread stays in a list until the join; the one
//! of a detached thread closes at once.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

const BOOL = i32;
const DWORD = u32;
const HANDLE = ?*anyopaque;
const INFINITE: DWORD = 0xffff_ffff;

const SRWLOCK = extern struct { ptr: ?*anyopaque = null };
const CONDITION_VARIABLE = extern struct { ptr: ?*anyopaque = null };
const FILETIME = extern struct { low: DWORD, high: DWORD };
const StartRoutine = *const fn (?*anyopaque) callconv(.winapi) DWORD;

extern "kernel32" fn AcquireSRWLockExclusive(l: *SRWLOCK) callconv(.winapi) void;
extern "kernel32" fn ReleaseSRWLockExclusive(l: *SRWLOCK) callconv(.winapi) void;
extern "kernel32" fn SleepConditionVariableSRW(c: *CONDITION_VARIABLE, l: *SRWLOCK, ms: DWORD, flags: u32) callconv(.winapi) BOOL;
extern "kernel32" fn WakeAllConditionVariable(c: *CONDITION_VARIABLE) callconv(.winapi) void;
extern "kernel32" fn CreateThread(attr: ?*anyopaque, stack: usize, start: StartRoutine, arg: ?*anyopaque, flags: DWORD, id: ?*DWORD) callconv(.winapi) HANDLE;
extern "kernel32" fn GetCurrentThreadId() callconv(.winapi) DWORD;
extern "kernel32" fn ExitThread(code: DWORD) callconv(.winapi) noreturn;
extern "kernel32" fn WaitForSingleObject(h: HANDLE, ms: DWORD) callconv(.winapi) DWORD;
extern "kernel32" fn GetExitCodeThread(h: HANDLE, code: *DWORD) callconv(.winapi) BOOL;
extern "kernel32" fn CloseHandle(h: HANDLE) callconv(.winapi) BOOL;
extern "kernel32" fn GetSystemTimePreciseAsFileTime(t: *FILETIME) callconv(.winapi) void;
extern "kernel32" fn Sleep(ms: DWORD) callconv(.winapi) void;

pub const calloc = std.c.calloc;
pub const free = std.c.free;

/// The result of the calls that can fail, as in `std.c`.
pub const E = enum(c_int) { SUCCESS = 0, AGAIN = 11, INVAL = 22, SRCH = 3, _ };

pub const pthread_mutex_t = SRWLOCK;
pub const pthread_cond_t = CONDITION_VARIABLE;
pub const pthread_t = usize;
pub const pthread_attr_t = struct { stack: usize = 0 };
pub const timespec = extern struct { sec: i64, nsec: i64 };
pub const CLOCK = enum { REALTIME };

pub fn pthread_mutex_lock(m: *pthread_mutex_t) E {
    AcquireSRWLockExclusive(m);
    return .SUCCESS;
}

pub fn pthread_mutex_unlock(m: *pthread_mutex_t) E {
    ReleaseSRWLockExclusive(m);
    return .SUCCESS;
}

/// An SRWLOCK holds no resource.
pub fn pthread_mutex_destroy(_: *pthread_mutex_t) E {
    return .SUCCESS;
}

pub fn pthread_cond_wait(k: *pthread_cond_t, m: *pthread_mutex_t) E {
    _ = SleepConditionVariableSRW(k, m, INFINITE, 0);
    return .SUCCESS;
}

/// Waits until the absolute time `abs` of the clock REALTIME at most.
pub fn pthread_cond_timedwait(k: *pthread_cond_t, m: *pthread_mutex_t, abs: *const timespec) E {
    var now: timespec = undefined;
    _ = clock_gettime(.REALTIME, &now);
    const ms = (abs.sec - now.sec) * std.time.ms_per_s + @divFloor(abs.nsec - now.nsec, std.time.ns_per_ms);
    if (ms <= 0) return .SUCCESS;
    _ = SleepConditionVariableSRW(k, m, @intCast(@min(ms, INFINITE - 1)), 0);
    return .SUCCESS;
}

pub fn pthread_cond_broadcast(k: *pthread_cond_t) E {
    WakeAllConditionVariable(k);
    return .SUCCESS;
}

/// A CONDITION_VARIABLE holds no resource.
pub fn pthread_cond_destroy(_: *pthread_cond_t) E {
    return .SUCCESS;
}

/// The time since 1970, from the FILETIME of the system: 100 ns units
/// since 1601.
pub fn clock_gettime(_: CLOCK, t: *timespec) c_int {
    var ft: FILETIME = undefined;
    GetSystemTimePreciseAsFileTime(&ft);
    const units: i64 = @intCast((@as(u64, ft.high) << 32 | ft.low) - 116_444_736_000_000_000);
    t.* = .{ .sec = @divFloor(units, 10_000_000), .nsec = @mod(units, 10_000_000) * 100 };
    return 0;
}

pub fn nanosleep(t: *const timespec, _: ?*timespec) c_int {
    Sleep(@intCast(t.sec * std.time.ms_per_s + @divFloor(t.nsec, std.time.ns_per_ms)));
    return 0;
}

pub fn pthread_self() pthread_t {
    return GetCurrentThreadId();
}

pub fn pthread_attr_init(a: *pthread_attr_t) E {
    a.* = .{};
    return .SUCCESS;
}

pub fn pthread_attr_setstacksize(a: *pthread_attr_t, size: usize) E {
    a.stack = size;
    return .SUCCESS;
}

const Start = struct {
    proc: *const fn (?*anyopaque) callconv(.c) ?*anyopaque,
    arg: ?*anyopaque,
};

/// The start of a thread: the exit code is the low 32 bits of the
/// result of the procedure, as `pthread_exit` gives them.
fn start(p: ?*anyopaque) callconv(.winapi) DWORD {
    const s: *Start = @ptrCast(@alignCast(p.?));
    const proc = s.proc;
    const arg = s.arg;
    std.heap.c_allocator.destroy(s);
    return @truncate(@intFromPtr(proc(arg)));
}

/// The handles of the threads that are not joined or detached yet.
var lock: SRWLOCK = .{};
var handles: std.ArrayList(struct { id: pthread_t, h: HANDLE }) = .empty;

pub fn pthread_create(t: *pthread_t, a: *const pthread_attr_t, proc: *const fn (?*anyopaque) callconv(.c) ?*anyopaque, arg: ?*anyopaque) E {
    const s = std.heap.c_allocator.create(Start) catch return .AGAIN;
    s.* = .{ .proc = proc, .arg = arg };
    AcquireSRWLockExclusive(&lock);
    defer ReleaseSRWLockExclusive(&lock);
    handles.ensureUnusedCapacity(std.heap.c_allocator, 1) catch {
        std.heap.c_allocator.destroy(s);
        return .AGAIN;
    };
    var id: DWORD = 0;
    const h = CreateThread(null, a.stack, &start, s, 0, &id) orelse {
        std.heap.c_allocator.destroy(s);
        return .AGAIN;
    };
    handles.appendAssumeCapacity(.{ .id = id, .h = h });
    t.* = id;
    return .SUCCESS;
}

/// The handle of the thread `t`, out of the list.
fn take(t: pthread_t) HANDLE {
    AcquireSRWLockExclusive(&lock);
    defer ReleaseSRWLockExclusive(&lock);
    for (handles.items, 0..) |x, i| if (x.id == t) {
        _ = handles.swapRemove(i);
        return x.h;
    };
    return null;
}

pub fn pthread_detach(t: pthread_t) E {
    const h = take(t) orelse return .SRCH;
    _ = CloseHandle(h);
    return .SUCCESS;
}

pub fn pthread_join(t: pthread_t, v: ?*?*anyopaque) E {
    const h = take(t) orelse return .SRCH;
    defer _ = CloseHandle(h);
    _ = WaitForSingleObject(h, INFINITE);
    var code: DWORD = 0;
    _ = GetExitCodeThread(h, &code);
    // The status of Tcl_ExitThread is a c_int: its sign comes back.
    if (v) |p| p.* = @ptrFromInt(@as(usize, @bitCast(@as(isize, @as(i32, @bitCast(code))))));
    return .SUCCESS;
}

pub fn pthread_exit(v: ?*anyopaque) noreturn {
    ExitThread(@truncate(@intFromPtr(v)));
}

test "two threads take turns with a mutex and a condition" {
    const Shared = struct {
        m: pthread_mutex_t = .{},
        k: pthread_cond_t = .{},
        turn: u32 = 0,
        fn run(p: ?*anyopaque) callconv(.c) ?*anyopaque {
            const s: *@This() = @ptrCast(@alignCast(p.?));
            for (0..100) |_| {
                _ = pthread_mutex_lock(&s.m);
                while (s.turn % 2 == 0) _ = pthread_cond_wait(&s.k, &s.m);
                s.turn += 1;
                _ = pthread_cond_broadcast(&s.k);
                _ = pthread_mutex_unlock(&s.m);
            }
            return @ptrFromInt(@as(usize, @bitCast(@as(isize, -7))));
        }
    };
    var s: Shared = .{};
    var attr: pthread_attr_t = undefined;
    _ = pthread_attr_init(&attr);
    var t: pthread_t = undefined;
    try std.testing.expectEqual(E.SUCCESS, pthread_create(&t, &attr, &Shared.run, &s));
    for (0..100) |_| {
        _ = pthread_mutex_lock(&s.m);
        while (s.turn % 2 == 1) _ = pthread_cond_wait(&s.k, &s.m);
        s.turn += 1;
        _ = pthread_cond_broadcast(&s.k);
        _ = pthread_mutex_unlock(&s.m);
    }
    var v: ?*anyopaque = null;
    try std.testing.expectEqual(E.SUCCESS, pthread_join(t, &v));
    try std.testing.expectEqual(@as(isize, -7), @as(isize, @bitCast(@intFromPtr(v))));
    try std.testing.expectEqual(@as(u32, 200), s.turn);
    try std.testing.expectEqual(E.SRCH, pthread_join(t, &v));
}

test "a timed wait ends at its time" {
    var m: pthread_mutex_t = .{};
    var k: pthread_cond_t = .{};
    var now: timespec = undefined;
    _ = clock_gettime(.REALTIME, &now);
    var abs = now;
    abs.nsec += 50 * std.time.ns_per_ms;
    if (abs.nsec >= std.time.ns_per_s) {
        abs.sec += 1;
        abs.nsec -= std.time.ns_per_s;
    }
    _ = pthread_mutex_lock(&m);
    _ = pthread_cond_timedwait(&k, &m, &abs);
    _ = pthread_mutex_unlock(&m);
    var after: timespec = undefined;
    _ = clock_gettime(.REALTIME, &after);
    const ms = (after.sec - now.sec) * 1000 + @divFloor(after.nsec - now.nsec, std.time.ns_per_ms);
    try std.testing.expect(ms >= 40 and ms < 5000);
}
