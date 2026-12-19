//! `ztcl::sysinfo signal` and `ztcl::sysinfo nice`: the two commands
//! of `ztcl::sysinfo` that change a process, behind the capability
//! `signal` (ztcl#1418, docs/modules/sysinfo.md):
//!
//!   ztcl::sysinfo signal PID NAME   kill(2); on Windows TerminateProcess
//!   ztcl::sysinfo nice PID VALUE    setpriority(2); on Windows the
//!                                   priority class that is nearest
//!
//! A script could end a process before only through `exec kill`, and
//! `exec` gives the full power of the user. The OS decides which
//! processes the user can reach: a process of another user gives the
//! error of the OS. A PID of 0 or less is refused, because kill(2) then
//! sends the signal to a group of processes or to each process of the
//! user. `NAME` is a portable name, such as `TERM` or `SIGTERM`, so a
//! script means the same signal on Linux and macOS. Windows has no
//! signals: `TERM` and `KILL` end the process, and each other name is
//! an error.
//!
//! The capability is apart from `sysinfo`, which only reads: a monitor
//! can show the processes with no power to end them. `ztcl::sysinfo`
//! exists with either one, and gives the subcommands of the
//! capabilities that are on.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const interp = @import("interp/interp.zig");
const value = @import("value.zig");
const Interp = interp.Interp;
const Value = value.Value;
const Error = interp.Error;
const Cmd = interp.Cmd;

const windows = builtin.os.tag == .windows;
const posix_ok = builtin.os.tag == .linux or builtin.os.tag.isDarwin() or builtin.os.tag == .freebsd;

pub fn register(it: *Interp) std.mem.Allocator.Error!void {
    try it.register("ztcl::sysinfo", @import("sysinfo.zig").cmdSysinfo);
    try it.register("ztcl::sysinfo::signal", cmdSignal);
    try it.register("ztcl::sysinfo::nice", cmdNice);
}

/// The names of the signals, with no `SIG`, in the order of the error
/// message.
const names = [_][]const u8{ "HUP", "INT", "QUIT", "KILL", "USR1", "USR2", "ALRM", "TERM", "CONT", "STOP", "TSTP", "WINCH" };
const names_text = "HUP, INT, QUIT, KILL, USR1, USR2, ALRM, TERM, CONT, STOP, TSTP, or WINCH";

/// The index in `names` of a name, with or without `SIG`, in any case.
fn signalIndex(word: []const u8) ?usize {
    const bare = if (word.len > 3 and std.ascii.eqlIgnoreCase(word[0..3], "SIG")) word[3..] else word;
    for (names, 0..) |n, i| {
        if (std.ascii.eqlIgnoreCase(bare, n)) return i;
    }
    return null;
}

fn pidOf(it: *Interp, v: Value) Error!i64 {
    const pid = try it.int(v);
    if (pid <= 0 or pid > std.math.maxInt(i32)) return it.failCode("ZTCL SYSINFO PID", "bad process id \"{d}\": must be a process id greater than 0", .{pid});
    return pid;
}

fn cmdSignal(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 3) return it.wrongArgs("ztcl::sysinfo::signal pid name");
    const pid = try pidOf(it, argv[1]);
    const word = try it.str(argv[2]);
    const i = signalIndex(word) orelse return it.failCode("ZTCL SYSINFO SIGNAL", "bad signal \"{s}\": must be " ++ names_text, .{word});
    if (comptime windows) {
        if (!std.mem.eql(u8, names[i], "TERM") and !std.mem.eql(u8, names[i], "KILL"))
            return it.failCode("ZTCL SYSINFO SIGNAL", "signal \"{s}\" is not on Windows: TERM and KILL end the process", .{word});
        return winTerminate(it, pid);
    }
    if (comptime !posix_ok) return it.fail("ztcl::sysinfo signal is not on this OS", .{});
    const sig = inline for (names) |n| {
        if (std.mem.eql(u8, n, names[i])) break @field(std.posix.SIG, n);
    } else unreachable;
    std.posix.kill(@intCast(pid), sig) catch |e| return osError(it, e, pid, "signal");
    return Value.empty;
}

fn cmdNice(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 3) return it.wrongArgs("ztcl::sysinfo::nice pid value");
    const pid = try pidOf(it, argv[1]);
    const n = try it.int(argv[2]);
    if (n < -20 or n > 19) return it.failCode("ZTCL SYSINFO NICE", "bad nice value \"{d}\": must be from -20 to 19", .{n});
    if (comptime windows) return winPriority(it, pid, n);
    if (comptime !posix_ok) return it.fail("ztcl::sysinfo nice is not on this OS", .{});
    setPriority(@intCast(pid), @intCast(n)) catch |e| return osError(it, e, pid, "change the priority of");
    return Value.empty;
}

const OsError = error{ ProcessNotFound, PermissionDenied, Unexpected };

fn osError(it: *Interp, e: anyerror, pid: i64, what: []const u8) Error {
    return switch (e) {
        error.ProcessNotFound => it.failCode("POSIX ESRCH {no such process}", "no such process \"{d}\"", .{pid}),
        error.PermissionDenied => it.failCode("POSIX EPERM {not owner}", "not permitted to {s} process \"{d}\"", .{ what, pid }),
        else => it.fail("cannot {s} process \"{d}\": {s}", .{ what, pid, @errorName(e) }),
    };
}

/// setpriority(PRIO_PROCESS, pid, n). The raw call of Linux takes the
/// nice value itself, as the one of libc does.
fn setPriority(pid: i32, n: i32) OsError!void {
    const e: std.posix.E = if (comptime builtin.os.tag == .linux)
        std.os.linux.errno(std.os.linux.syscall3(.setpriority, 0, @as(u32, @bitCast(pid)), @as(usize, @bitCast(@as(isize, n)))))
    else if (c_setpriority(0, @bitCast(pid), n) == 0) .SUCCESS else std.posix.errno(@as(c_int, -1));
    return switch (e) {
        .SUCCESS => {},
        .SRCH => error.ProcessNotFound,
        .PERM, .ACCES => error.PermissionDenied,
        else => error.Unexpected,
    };
}

extern "c" fn setpriority(which: c_int, who: c_uint, prio: c_int) c_int;
const c_setpriority = if (builtin.os.tag == .linux or windows) undefined else setpriority;

// ---- Windows ----

const HANDLE = *anyopaque;
extern "kernel32" fn OpenProcess(access: u32, inherit: i32, pid: u32) callconv(.winapi) ?HANDLE;
extern "kernel32" fn TerminateProcess(h: HANDLE, code: u32) callconv(.winapi) i32;
extern "kernel32" fn SetPriorityClass(h: HANDLE, class: u32) callconv(.winapi) i32;
extern "kernel32" fn CloseHandle(h: HANDLE) callconv(.winapi) i32;
extern "kernel32" fn GetLastError() callconv(.winapi) u32;

const process_terminate: u32 = 0x0001;
const process_set_information: u32 = 0x0200;

fn winOpen(it: *Interp, pid: i64, access: u32, what: []const u8) Error!HANDLE {
    return OpenProcess(access, 0, @intCast(pid)) orelse switch (GetLastError()) {
        // ERROR_INVALID_PARAMETER: no process has the id.
        87 => osError(it, error.ProcessNotFound, pid, what),
        5 => osError(it, error.PermissionDenied, pid, what),
        else => osError(it, error.Unexpected, pid, what),
    };
}

fn winTerminate(it: *Interp, pid: i64) Error!Value {
    if (comptime !windows) unreachable;
    const h = try winOpen(it, pid, process_terminate, "signal");
    defer _ = CloseHandle(h);
    if (TerminateProcess(h, 1) == 0) return osError(it, error.PermissionDenied, pid, "signal");
    return Value.empty;
}

/// The priority class of Windows that is nearest to a nice value:
/// high, above normal, normal, below normal, or idle. The class of real
/// time is never given.
pub fn winClass(n: i64) u32 {
    if (n <= -15) return 0x80; // HIGH_PRIORITY_CLASS
    if (n < 0) return 0x8000; // ABOVE_NORMAL_PRIORITY_CLASS
    if (n == 0) return 0x20; // NORMAL_PRIORITY_CLASS
    if (n < 15) return 0x4000; // BELOW_NORMAL_PRIORITY_CLASS
    return 0x40; // IDLE_PRIORITY_CLASS
}

fn winPriority(it: *Interp, pid: i64, n: i64) Error!Value {
    if (comptime !windows) unreachable;
    const h = try winOpen(it, pid, process_set_information, "change the priority of");
    defer _ = CloseHandle(h);
    if (SetPriorityClass(h, winClass(n)) == 0) return osError(it, error.PermissionDenied, pid, "change the priority of");
    return Value.empty;
}

test "sysinfo signal: the names of the signals" {
    try std.testing.expectEqual(@as(?usize, 7), signalIndex("TERM"));
    try std.testing.expectEqual(@as(?usize, 7), signalIndex("sigterm"));
    try std.testing.expectEqual(@as(?usize, 3), signalIndex("SIGKILL"));
    try std.testing.expect(signalIndex("SIG") == null);
    try std.testing.expect(signalIndex("BOGUS") == null);
    try std.testing.expectEqual(@as(u32, 0x20), winClass(0));
    try std.testing.expectEqual(@as(u32, 0x40), winClass(19));
    try std.testing.expectEqual(@as(u32, 0x80), winClass(-20));
}
