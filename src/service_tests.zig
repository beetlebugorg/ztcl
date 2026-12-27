//! Tests of `ztcl::service` (service.zig, ztcl#2648) with a socket of
//! the test in place of systemd.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const tcl = @import("ztcl.zig");
const cap = tcl.interp.Capability;
const t = std.testing;
const ev = @import("testkit.zig").eval;
const linux = std.os.linux;
const on = builtin.os.tag == .linux;

test "ztcl::service is absent by default and comes with the capability service" {
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try t.expectEqualStrings("", try ev(&it, "info commands ztcl::service"));
    try it.allow(@backingInt(cap.service) | @backingInt(cap.interp));
    // It opens no other way out: no socket and no environment.
    try t.expectEqualStrings("::ztcl::service {} 0", try ev(&it, "list [info commands ::ztcl::service] [info commands socket] [array exists env]"));
    try t.expectEqualStrings("{} 1", try ev(&it, "list [interp eval [interp create -safe] {info commands ztcl::service}] [llength [interp eval [interp create] {info commands ztcl::service}]]"));
}

test "ztcl::service with no service manager gives 0" {
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(cap.service));
    try t.expectEqualStrings("0 0", try ev(&it, "list [ztcl::service notify READY=1] [ztcl::service watchdog]"));
    it.hosts.env = &.{"NOTIFY_SOCKET="};
    try t.expectEqualStrings("0", try ev(&it, "ztcl::service notify READY=1"));
}

test "ztcl::service refuses a text that is no assignment, also with no service manager" {
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(cap.service));
    const cases = [_][2][]const u8{
        .{ "notify", "NONE|wrong # args: should be \"ztcl::service notify name=value ?name=value ...?\"" },
        .{ "notify READY", "ZTCL SERVICE TEXT|bad assignment \"READY\": must be NAME=VALUE" },
        .{ "notify =1", "ZTCL SERVICE TEXT|bad assignment \"=1\": must be NAME=VALUE" },
        .{ "notify {A B=1}", "ZTCL SERVICE TEXT|bad assignment \"A B=1\": must be NAME=VALUE" },
        .{ "notify \"STATUS=a\\nMAINPID=1\"", "ZTCL SERVICE TEXT|the value of STATUS has a newline or a NUL byte" },
        .{ "notify \"STATUS=a\\x00\"", "ZTCL SERVICE TEXT|the value of STATUS has a newline or a NUL byte" },
        .{ "notify STATUS=[string repeat x 4096]", "ZTCL SERVICE LENGTH|the message has more than 4096 bytes" },
        .{ "stop", "NONE|unknown or ambiguous subcommand \"stop\": must be notify or watchdog" },
    };
    for (cases) |c| {
        const script = try std.fmt.allocPrint(t.allocator, "set ::errorCode NONE; catch {{ztcl::service {s}}} m; string map {{{{TCL WRONGARGS}} NONE}} \"$::errorCode|$m\"", .{c[0]});
        defer t.allocator.free(script);
        try t.expectEqualStrings(c[1], try ev(&it, script));
    }
}

test "ztcl::service notify sends one datagram, to an abstract name and to a path" {
    if (!on) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(cap.service));
    for ([_]u8{ '@', '/' }) |kind| {
        var name: [64]u8 = undefined;
        const path = try std.fmt.bufPrint(&name, "{c}tmp/ztcl-service-{d}", .{ kind, linux.getpid() });
        var sa: linux.sockaddr.un = .{ .path = undefined };
        @memset(&sa.path, 0);
        @memcpy(sa.path[0..path.len], path);
        if (kind == '@') sa.path[0] = 0;
        const alen: linux.socklen_t = @intCast(@offsetOf(linux.sockaddr.un, "path") + path.len + @intFromBool(kind == '/'));
        const fd: i32 = @intCast(linux.socket(linux.AF.UNIX, linux.SOCK.DGRAM | linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK, 0));
        defer _ = linux.close(fd);
        if (kind == '/') _ = linux.unlink(@ptrCast(&sa.path));
        try t.expectEqual(linux.E.SUCCESS, linux.errno(linux.bind(fd, @ptrCast(&sa), alen)));
        defer if (kind == '/') {
            _ = linux.unlink(@ptrCast(&sa.path));
        };
        var buf: [80:0]u8 = undefined;
        const env = [_][:0]const u8{ "NOTIFY_SOCKET_OF_ANOTHER=/x", try std.fmt.bufPrintSentinel(&buf, "NOTIFY_SOCKET={s}", .{path}, 0) };
        it.hosts.env = &env;
        try t.expectEqualStrings("1", try ev(&it, "ztcl::service notify READY=1 {STATUS=Listening on 8080, \xc3\xa9}"));
        var got: [256]u8 = undefined;
        const n = linux.read(fd, &got, got.len);
        try t.expectEqual(linux.E.SUCCESS, linux.errno(n));
        try t.expectEqualStrings("READY=1\nSTATUS=Listening on 8080, \xc3\xa9\n", got[0..n]);
        // One datagram only.
        try t.expectEqual(linux.E.AGAIN, linux.errno(linux.read(fd, &got, got.len)));
    }
}

test "ztcl::service notify names a socket that takes no message, and not its path" {
    if (!on) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(cap.service));
    const cases = [_][2][]const u8{
        .{ "NOTIFY_SOCKET=/nowhere/ztcl-2648", "no socket at NOTIFY_SOCKET takes the message" },
        .{ "NOTIFY_SOCKET=vsock:2:1234", "NOTIFY_SOCKET is not the path of a Unix socket" },
        .{ "NOTIFY_SOCKET=@", "NOTIFY_SOCKET is not the path of a Unix socket" },
        .{ "NOTIFY_SOCKET=/" ++ @as([120]u8, @splat('a')), "NOTIFY_SOCKET is not the path of a Unix socket" },
    };
    for (cases) |c| {
        const line = try t.allocator.dupeSentinel(u8, c[0], 0);
        defer t.allocator.free(line);
        const env = [_][:0]const u8{line};
        it.hosts.env = &env;
        const want = try std.fmt.allocPrint(t.allocator, "ZTCL SERVICE FAILED|could not notify the service manager: {s}", .{c[1]});
        defer t.allocator.free(want);
        try t.expectEqualStrings(want, try ev(&it, "catch {ztcl::service notify READY=1} m; return -level 0 $::errorCode|$m"));
    }
}
