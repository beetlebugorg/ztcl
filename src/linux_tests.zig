//! Tests of `ztcl::linux::dbus` (linux.zig, dbus_linux.zig): the
//! capability is off by default, a message of the bus is checked, and
//! calls on a private `dbus-daemon` when the program is on the host.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const tcl = @import("ztcl.zig");
const cap = tcl.interp.Capability;
const t = std.testing;
const ev = @import("testkit.zig").eval;
const on = builtin.os.tag == .linux;
const bus = if (on) @import("dbus_linux.zig") else struct {};

test "ztcl::linux is absent by default and comes with the capability linux" {
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try t.expectEqualStrings("", try ev(&it, "info commands ztcl::linux::*"));
    try it.allow(@backingInt(cap.linux));
    try t.expectEqualStrings("::ztcl::linux::dbus", try ev(&it, "info commands ztcl::linux::*"));
    // A child gets it only from a parent that has it.
    try it.allow(@backingInt(cap.interp));
    try t.expectEqualStrings("{} ::ztcl::linux::dbus", try ev(&it, "list [interp eval [interp create -safe] {info commands ztcl::linux::*}] [interp eval [interp create] {info commands ztcl::linux::*}]"));
}

test "dbus: a message of the bus is checked before it is read" {
    if (!on) return error.SkipZigTest;
    const linux = std.os.linux;
    const cases = [_]struct { []const u8, anyerror }{
        // Big endian.
        .{ "B\x02\x00\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00", error.BadMessage },
        // A body longer than the limit.
        .{ "l\x02\x00\x01\xff\xff\xff\x7f\x01\x00\x00\x00\x00\x00\x00\x00", error.TooLong },
        // A field array that ends early, then the end of the stream.
        .{ "l\x02\x00\x01\x00\x00\x00\x00\x01\x00\x00\x00\x08\x00\x00\x00\x05", error.Closed },
        // A field with a string past the end of the array.
        .{ "l\x02\x00\x01\x00\x00\x00\x00\x01\x00\x00\x00\x08\x00\x00\x00\x02\x01s\x00\x09\x00\x00\x00", error.Truncated },
    };
    for (cases) |cs| {
        var fds: [2]i32 = undefined;
        try t.expect(linux.errno(linux.socketpair(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0, &fds)) == .SUCCESS);
        defer _ = linux.close(fds[1]);
        _ = linux.write(fds[1], cs[0].ptr, cs[0].len);
        _ = linux.shutdown(fds[1], linux.SHUT.WR);
        var c: bus.Conn = .{ .fd = fds[0], .deadline = bus.deadlineIn(2000) };
        defer c.close(t.allocator);
        try t.expectError(cs[1], bus.read(&c, t.allocator));
    }
}

test "dbus: the address of the session bus" {
    if (!on) return error.SkipZigTest;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("unix:path=/x", (try bus.sessionAddress(a, &.{ "XDG_RUNTIME_DIR=/r", "DBUS_SESSION_BUS_ADDRESS=unix:path=/x" })).?);
    try t.expectEqualStrings("unix:path=/r/bus", (try bus.sessionAddress(a, &.{"XDG_RUNTIME_DIR=/r"})).?);
    try t.expect((try bus.sessionAddress(a, &.{"HOME=/h"})) == null);
}

test "ztcl::linux::dbus call on a private bus" {
    if (!on) return error.SkipZigTest;
    const daemon = "/usr/bin/dbus-daemon";
    std.Io.Dir.cwd().access(t.io, daemon, .{}) catch return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(cap.linux) | @backingInt(cap.exec) | @backingInt(cap.channels));
    const out = try ev(&it, "exec " ++ daemon ++ " --session --print-address --fork --print-pid");
    var lines = std.mem.tokenizeScalar(u8, out, '\n');
    const address = lines.next() orelse return error.SkipZigTest;
    const pid = try std.fmt.parseInt(i32, std.mem.trim(u8, lines.next() orelse return error.SkipZigTest, " "), 10);
    defer _ = std.os.linux.kill(pid, std.os.linux.SIG.TERM);
    it.dbus_session = try it.alloc().dupe(u8, address);
    try t.expectEqualStrings("org.freedesktop.DBus", try ev(&it,
        \\ztcl::linux::dbus call org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus GetNameOwner -signature s org.freedesktop.DBus
    ));
    // A reply with a list, and a call with a time limit.
    try t.expectEqualStrings("1", try ev(&it,
        \\expr {"org.freedesktop.DBus" in [lindex [ztcl::linux::dbus call -timeout 2000 org.freedesktop.DBus / org.freedesktop.DBus ListNames] 0]}
    ));
    // An error reply: the name in the error code.
    try t.expectEqualStrings("1 {DBUS org.freedesktop.DBus.Error.NameHasNoOwner}", try ev(&it,
        \\list [catch {ztcl::linux::dbus call org.freedesktop.DBus / org.freedesktop.DBus GetNameOwner -signature s no.such.name} m o] [dict get $o -errorcode]
    ));
    try t.expectEqualStrings("1 {wrong # args: should be \"ztcl::linux::dbus call ?-system? ?-timeout MS? dest path interface method ?-signature SIG? ?arg ...?\"}", try ev(&it,
        \\list [catch {ztcl::linux::dbus call a b c} m] $m
    ));
}
