//! The commands `ztcl::linux::*` (capability `linux`, ztcl#110): calls
//! on the D-Bus buses of a Linux desktop, with no window
//! (docs/dev/linux-tasks/README.md).
//!
//!   ztcl::linux::dbus call ?-system? ?-timeout MS? dest path interface
//!       method ?-signature SIG? ?arg ...?
//!
//! The call connects to the bus (`dbus_linux.zig`), sends the method
//! call with the values of `-signature`, and gives the values of the
//! reply as a list, with the type rules of `dbus.zig`. An error reply
//! is a Tcl error with the code `DBUS NAME` and the first string of the
//! reply as its message. The call waits at most `-timeout` ms (5,000 by
//! default) for the connection and the reply. Each call has its own
//! connection, which it closes at the end.
//!
//! The session bus is `Interp.dbus_session` when the embedder gives one,
//! else `DBUS_SESSION_BUS_ADDRESS` of the environment of the host
//! (`Interp.host_env`), else `$XDG_RUNTIME_DIR/bus`. On a platform
//! other than Linux, each command gives the error `ztcl::linux is only
//! on Linux`.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const interp = @import("interp.zig");
const value = @import("value.zig");
const dbus = @import("dbus.zig");
const Interp = interp.Interp;
const Value = value.Value;
const Error = interp.Error;

pub const supported = builtin.os.tag == .linux;
const bus = if (supported) @import("dbus_linux.zig") else struct {};

/// The time limit of a call by default, in ms.
pub const default_timeout = 5000;

pub fn register(it: *Interp) std.mem.Allocator.Error!void {
    try it.register("ztcl::linux::dbus", cmdDbus);
}

fn cmdDbus(it: *Interp, args: []const Value, _: ?*interp.Cmd) Error!Value {
    if (args.len < 2) return it.wrongArgs("ztcl::linux::dbus subcommand ?arg ...?");
    const sub = try it.str(args[1]);
    if (!std.mem.eql(u8, sub, "call")) return it.fail("unknown or ambiguous subcommand \"{s}\": must be call", .{sub});
    return dbusCall(it, args[2..]);
}

fn dbusCall(it: *Interp, args: []const Value) Error!Value {
    const usage = "ztcl::linux::dbus call ?-system? ?-timeout MS? dest path interface method ?-signature SIG? ?arg ...?";
    var system = false;
    var timeout: u32 = default_timeout;
    var i: usize = 0;
    while (i < args.len) {
        const o = try it.str(args[i]);
        if (std.mem.eql(u8, o, "-system")) {
            system = true;
            i += 1;
        } else if (std.mem.eql(u8, o, "-timeout")) {
            if (i + 1 >= args.len) return it.wrongArgs(usage);
            const n = try it.int(args[i + 1]);
            if (n < 0 or n > std.math.maxInt(u32)) return it.fail("bad timeout \"{d}\": must be from 0 to 4294967295 ms", .{n});
            timeout = @intCast(n);
            i += 2;
        } else if (std.mem.eql(u8, o, "--")) {
            i += 1;
            break;
        } else break;
    }
    if (args.len - i < 4) return it.wrongArgs(usage);
    const names = args[i..][0..4];
    var rest = args[i + 4 ..];
    var sig: []const u8 = "";
    if (rest.len >= 2 and std.mem.eql(u8, try it.str(rest[0]), "-signature")) {
        sig = try it.str(rest[1]);
        rest = rest[2..];
    }
    // The signature and the count of the values, before the connection.
    var rest_sig = sig;
    var k: usize = 0;
    while (rest_sig.len > 0) : (k += 1) {
        const end = dbus.typeEnd(rest_sig) orelse return it.fail("bad D-Bus signature \"{s}\"", .{sig});
        if (k >= rest.len) return it.fail("the D-Bus signature \"{s}\" needs more values", .{sig});
        rest_sig = rest_sig[end..];
    }
    if (k != rest.len) return it.fail("the D-Bus signature \"{s}\" has too many values", .{sig});
    if (comptime !supported) return it.failCode("ZTCL LINUX UNAVAILABLE", "ztcl::linux is only on Linux", .{});
    const a = it.alloc();
    const address = if (system) bus.system_address else it.dbus_session orelse
        (bus.sessionAddress(a, it.host_env) catch return error.OutOfMemory) orelse
        return it.failCode("DBUS NOBUS", "no D-Bus session bus: DBUS_SESSION_BUS_ADDRESS and XDG_RUNTIME_DIR are not set", .{});
    var c = try bus.connect(it, address, bus.deadlineIn(timeout));
    defer c.close(a);
    const reply = try bus.call(it, &c, .{
        .dest = try it.str(names[0]),
        .path = try it.str(names[1]),
        .interface = try it.str(names[2]),
        .member = try it.str(names[3]),
        .signature = sig,
    }, rest);
    if (reply.kind == .err) return bus.replyError(it, &reply);
    return bus.bodyList(it, &reply);
}
