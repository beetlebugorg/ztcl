//! The commands `ztcl::service *` (capability `service`, ztcl#2648): a
//! service on Linux reports to systemd that it is ready and alive.
//!
//!   ztcl::service notify NAME=VALUE ?NAME=VALUE ...?
//!   ztcl::service watchdog
//!
//! `notify` sends one datagram with the assignments, one for each line,
//! to the Unix socket of the variable NOTIFY_SOCKET (the protocol of
//! `sd_notify(3)`). It gives 1, or 0 with no NOTIFY_SOCKET. `watchdog`
//! gives the time of WATCHDOG_USEC in ms, or 0 when no watchdog waits
//! for this process.
//!
//! The variables come from the environment of the host
//! (`Interp.hosts.env`). The script gives no path and sees none, so the
//! capability opens this one socket only, and it needs neither `socket`
//! nor `env`.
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
const linux = std.os.linux;

pub const supported = builtin.os.tag == .linux;

/// The longest datagram, in bytes. systemd reads 4,096 bytes of one.
pub const max_message = 4096;

/// The longest wait for a socket whose queue is full, in seconds.
const wait_s = 1;

pub fn register(it: *Interp) std.mem.Allocator.Error!void {
    try it.register("ztcl::service", cmdService);
}

fn cmdService(it: *Interp, args: []const Value, _: ?*interp.Cmd) Error!Value {
    if (args.len < 2) return it.wrongArgs("ztcl::service subcommand ?arg ...?");
    const sub = try it.str(args[1]);
    if (std.mem.eql(u8, sub, "notify")) return notify(it, args[2..]);
    if (std.mem.eql(u8, sub, "watchdog")) {
        if (args.len != 2) return it.wrongArgs("ztcl::service watchdog");
        const pid: i64 = if (comptime supported) linux.getpid() else 0;
        return .{ .int = watchdogMs(it.hosts.env, pid) };
    }
    return it.fail("unknown or ambiguous subcommand \"{s}\": must be notify or watchdog", .{sub});
}

fn notify(it: *Interp, args: []const Value) Error!Value {
    if (args.len == 0) return it.wrongArgs("ztcl::service notify name=value ?name=value ...?");
    var buf: [max_message]u8 = undefined;
    var n: usize = 0;
    for (args) |v| {
        const s = try it.str(v);
        try checkAssignment(it, s);
        if (n + s.len + 1 > buf.len) return it.failCode("ZTCL SERVICE LENGTH", "the message has more than {d} bytes", .{max_message});
        @memcpy(buf[n..][0..s.len], s);
        buf[n + s.len] = '\n';
        n += s.len + 1;
    }
    const path = lookup(it.hosts.env, "NOTIFY_SOCKET") orelse return .{ .int = 0 };
    if (path.len == 0) return .{ .int = 0 };
    if (comptime !supported) return .{ .int = 0 };
    send(path, buf[0..n]) catch |e| return it.failCode("ZTCL SERVICE FAILED", "could not notify the service manager: {s}", .{switch (e) {
        error.Address => "NOTIFY_SOCKET is not the path of a Unix socket",
        error.Busy => "its queue is full",
        error.Io => "no socket at NOTIFY_SOCKET takes the message",
    }});
    return .{ .int = 1 };
}

/// NAME=VALUE with a name of letters, digits, and `_`. A newline ends an
/// assignment, so a value with one would add another assignment.
fn checkAssignment(it: *Interp, s: []const u8) Error!void {
    const eq = std.mem.indexOfScalar(u8, s, '=') orelse 0;
    var ok = eq > 0;
    for (s[0..eq]) |ch| ok = ok and (std.ascii.isAlphanumeric(ch) or ch == '_');
    if (!ok) return it.failCode("ZTCL SERVICE TEXT", "bad assignment \"{s}\": must be NAME=VALUE", .{s});
    if (std.mem.indexOfAny(u8, s, "\n\x00") != null)
        return it.failCode("ZTCL SERVICE TEXT", "the value of {s} has a newline or a NUL byte", .{s[0..eq]});
}

fn lookup(env: []const [:0]const u8, name: []const u8) ?[]const u8 {
    for (env) |e| {
        if (e.len > name.len and e[name.len] == '=' and std.mem.startsWith(u8, e, name)) return e[name.len + 1 ..];
    }
    return null;
}

/// The time of the watchdog in ms, or 0. A WATCHDOG_PID of another
/// process means that systemd waits for that one: a program that a
/// service starts gets the variables too. A time below 1 ms is 1.
fn watchdogMs(env: []const [:0]const u8, pid: i64) i64 {
    const usec = std.fmt.parseInt(u63, lookup(env, "WATCHDOG_USEC") orelse return 0, 10) catch return 0;
    if (lookup(env, "WATCHDOG_PID")) |p| {
        if ((std.fmt.parseInt(i64, p, 10) catch return 0) != pid) return 0;
    }
    if (usec == 0) return 0;
    return @max(1, usec / 1000);
}

const SendError = error{ Address, Busy, Io };

fn send(path: []const u8, message: []const u8) SendError!void {
    var sa: linux.sockaddr.un = .{ .path = undefined };
    @memset(&sa.path, 0);
    // A path from the root, or `@` for an abstract name. systemd can
    // also give `vsock:` to the init of a guest.
    const abstract = path[0] == '@';
    if ((path[0] != '/' and !abstract) or path.len < 2 or path.len >= sa.path.len) return error.Address;
    @memcpy(sa.path[0..path.len], path);
    if (abstract) sa.path[0] = 0;
    const alen: linux.socklen_t = @intCast(@offsetOf(linux.sockaddr.un, "path") + path.len + @intFromBool(!abstract));
    const s = linux.socket(linux.AF.UNIX, linux.SOCK.DGRAM | linux.SOCK.CLOEXEC, 0);
    if (linux.errno(s) != .SUCCESS) return error.Io;
    const fd: i32 = @intCast(s);
    defer _ = linux.close(fd);
    const limit: linux.timeval = .{ .sec = wait_s, .usec = 0 };
    _ = linux.setsockopt(fd, linux.SOL.SOCKET, linux.SO.SNDTIMEO, @ptrCast(&limit), @sizeOf(linux.timeval));
    while (true) {
        const r = linux.sendto(fd, message.ptr, message.len, linux.MSG.NOSIGNAL, @ptrCast(&sa), alen);
        switch (linux.errno(r)) {
            .SUCCESS => return,
            .INTR => continue,
            .AGAIN => return error.Busy,
            else => return error.Io,
        }
    }
}

test "service: the time of the watchdog" {
    const t = std.testing;
    try t.expectEqual(@as(i64, 0), watchdogMs(&.{}, 7));
    try t.expectEqual(@as(i64, 30000), watchdogMs(&.{"WATCHDOG_USEC=30000000"}, 7));
    try t.expectEqual(@as(i64, 30000), watchdogMs(&.{ "WATCHDOG_PID=7", "WATCHDOG_USEC=30000000" }, 7));
    // Another process of the service, no time, and no number.
    try t.expectEqual(@as(i64, 0), watchdogMs(&.{ "WATCHDOG_PID=8", "WATCHDOG_USEC=30000000" }, 7));
    try t.expectEqual(@as(i64, 0), watchdogMs(&.{"WATCHDOG_PID=7"}, 7));
    try t.expectEqual(@as(i64, 0), watchdogMs(&.{ "WATCHDOG_PID=x", "WATCHDOG_USEC=30000000" }, 7));
    try t.expectEqual(@as(i64, 0), watchdogMs(&.{"WATCHDOG_USEC=-5"}, 7));
    try t.expectEqual(@as(i64, 0), watchdogMs(&.{"WATCHDOG_USEC=0"}, 7));
    try t.expectEqual(@as(i64, 1), watchdogMs(&.{"WATCHDOG_USEC=10"}, 7));
}
