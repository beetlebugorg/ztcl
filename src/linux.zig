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
//! The session bus is `Interp.hosts.dbus_session` when the embedder gives one,
//! else `DBUS_SESSION_BUS_ADDRESS` of the environment of the host
//! (`Interp.hosts.env`), else `$XDG_RUNTIME_DIR/bus`. On a platform
//! other than Linux, each command gives the error `ztcl::linux is only
//! on Linux`.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const interp = @import("interp/interp.zig");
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
    try it.register("ztcl::linux::settings", cmdSettings);
    try it.register("ztcl::linux::screenshot", cmdScreenshot);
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
    if (comptime !supported) return unavailable(it);
    var c = try connect(it, system, timeout);
    defer c.close(it.alloc());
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

fn unavailable(it: *Interp) Error {
    return it.failCode("ZTCL LINUX UNAVAILABLE", "ztcl::linux is only on Linux", .{});
}

/// Connects to the system bus or the session bus, with a time limit of
/// `timeout` ms for the whole command.
fn connect(it: *Interp, system: bool, timeout: u32) Error!(if (supported) bus.Conn else void) {
    if (comptime !supported) return unavailable(it);
    const a = it.alloc();
    const address = if (system) bus.system_address else it.hosts.dbus_session orelse
        (bus.sessionAddress(a, it.hosts.env) catch return error.OutOfMemory) orelse
        return it.failCode("DBUS NOBUS", "no D-Bus session bus: DBUS_SESSION_BUS_ADDRESS and XDG_RUNTIME_DIR are not set", .{});
    return bus.connect(it, address, bus.deadlineIn(timeout));
}

/// Reads `-timeout MS` at `args[i]`. Gives false for another word.
fn timeoutOpt(it: *Interp, args: []const Value, i: *usize, timeout: *u32, comptime usage: []const u8) Error!bool {
    if (!std.mem.eql(u8, try it.str(args[i.*]), "-timeout")) return false;
    if (i.* + 1 >= args.len) return it.wrongArgs(usage);
    const n = try it.int(args[i.* + 1]);
    if (n < 0 or n > std.math.maxInt(u32)) return it.fail("bad timeout \"{d}\": must be from 0 to 4294967295 ms", .{n});
    timeout.* = @intCast(n);
    i.* += 2;
    return true;
}

const portal_dest = "org.freedesktop.portal.Desktop";
const portal_path = "/org/freedesktop/portal/desktop";

/// The value of a variant `{SIG VALUE}` of the type rules of `dbus.zig`,
/// with each inner variant taken off too.
fn unwrapVariant(it: *Interp, v: Value) Error!Value {
    var cur = v;
    while (true) {
        const pair = try it.list(cur);
        if (pair.len != 2) return cur;
        cur = pair[1];
        if (!std.mem.eql(u8, try it.str(pair[0]), "v")) return cur;
    }
}

/// `ztcl::linux::settings read ?-timeout MS? namespace key`: the value
/// of `org.freedesktop.portal.Settings.ReadOne`, or of the older `Read`
/// on a portal that has no `ReadOne`.
fn cmdSettings(it: *Interp, args: []const Value, _: ?*interp.Cmd) Error!Value {
    const usage = "ztcl::linux::settings read ?-timeout MS? namespace key";
    if (args.len < 2) return it.wrongArgs("ztcl::linux::settings subcommand ?arg ...?");
    const sub = try it.str(args[1]);
    if (!std.mem.eql(u8, sub, "read")) return it.fail("unknown or ambiguous subcommand \"{s}\": must be read", .{sub});
    var timeout: u32 = default_timeout;
    var i: usize = 2;
    while (i < args.len and try timeoutOpt(it, args, &i, &timeout, usage)) {}
    if (args.len - i != 2) return it.wrongArgs(usage);
    const keys = args[i..][0..2];
    _ = try it.str(keys[0]);
    _ = try it.str(keys[1]);
    if (comptime !supported) return unavailable(it);
    var c = try connect(it, false, timeout);
    defer c.close(it.alloc());
    const m: bus.Call = .{ .dest = portal_dest, .path = portal_path, .interface = "org.freedesktop.portal.Settings", .member = "ReadOne", .signature = "ss" };
    var reply = try bus.call(it, &c, m, keys);
    if (reply.kind == .err and std.mem.eql(u8, reply.error_name, "org.freedesktop.DBus.Error.UnknownMethod")) {
        var old = m;
        old.member = "Read";
        reply = try bus.call(it, &c, old, keys);
    }
    if (reply.kind == .err) return bus.replyError(it, &reply);
    const items = try it.list(try bus.bodyList(it, &reply));
    if (items.len != 1) return it.failCode("DBUS MESSAGE", "the reply of the portal has no value", .{});
    return unwrapVariant(it, items[0]);
}

/// The token of the next portal request of this process.
var request_count: std.atomic.Value(u32) = .init(0);

/// `ztcl::linux::screenshot ?-interactive? ?-parent HANDLE? ?-timeout
/// MS?`: asks the portal for a screenshot and gives the path of the
/// image. The portal answers with a `Request` object; the `Response`
/// signal of that object has the result.
fn cmdScreenshot(it: *Interp, args: []const Value, _: ?*interp.Cmd) Error!Value {
    const usage = "ztcl::linux::screenshot ?-interactive? ?-parent HANDLE? ?-timeout MS?";
    var interactive = false;
    var parent: []const u8 = "";
    var timeout: u32 = default_timeout;
    var i: usize = 1;
    while (i < args.len) {
        if (try timeoutOpt(it, args, &i, &timeout, usage)) continue;
        const o = try it.str(args[i]);
        if (std.mem.eql(u8, o, "-interactive")) {
            interactive = true;
            i += 1;
        } else if (std.mem.eql(u8, o, "-parent")) {
            if (i + 1 >= args.len) return it.wrongArgs(usage);
            parent = try it.str(args[i + 1]);
            i += 2;
        } else return it.fail("bad option \"{s}\": must be -interactive, -parent, or -timeout", .{o});
    }
    return .{ .str = try portalScreenshot(it, interactive, parent, timeout) };
}

/// The path of a screenshot of the Screenshot portal. A cancel is the
/// error `DBUS CANCELED`, another failure of the portal `DBUS FAILED`,
/// and a bus with no portal `DBUS NOSERVICE` (`ztcl::screen`).
pub fn portalScreenshot(it: *Interp, interactive: bool, parent: []const u8, timeout: u32) Error![]const u8 {
    if (comptime !supported) return unavailable(it);
    const a = it.alloc();
    var c = try connect(it, false, timeout);
    defer c.close(a);
    const token = try std.fmt.allocPrint(a, "ztcl{d}", .{request_count.fetchAdd(1, .monotonic)});
    const handle = try requestPath(a, c.name, token);
    try addMatch(it, &c, handle);
    // The marshaling reads the dict from its string form.
    const opts: Value = .{ .str = try std.fmt.allocPrint(a, "handle_token {{s {s}}} interactive {{b {d}}}", .{ token, @intFromBool(interactive) }) };
    const reply = try bus.call(it, &c, .{
        .dest = portal_dest,
        .path = portal_path,
        .interface = "org.freedesktop.portal.Screenshot",
        .member = "Screenshot",
        .signature = "sa{sv}",
    }, &.{ .{ .str = parent }, opts });
    if (reply.kind == .err) {
        if (bus.noService(&reply)) return it.failCode("DBUS NOSERVICE", "the desktop has no Screenshot portal", .{});
        return bus.replyError(it, &reply);
    }
    // An old portal makes its own path for the request.
    const got = bus.firstString(&reply) orelse handle;
    if (!std.mem.eql(u8, got, handle)) try addMatch(it, &c, got);
    const resp = try bus.waitSignal(it, &c, got, "org.freedesktop.portal.Request", "Response");
    const body = try it.list(try bus.bodyList(it, &resp));
    if (body.len != 2) return it.failCode("DBUS MESSAGE", "the Response of the portal has no results", .{});
    const code = try it.int(body[0]);
    if (code == 1) return it.failCode("DBUS CANCELED", "the screenshot was canceled", .{});
    if (code != 0) return it.failCode("DBUS FAILED", "the portal could not take the screenshot", .{});
    const results = try it.list(body[1]);
    var k: usize = 0;
    while (k + 1 < results.len) : (k += 2) {
        if (!std.mem.eql(u8, try it.str(results[k]), "uri")) continue;
        const uri = try it.str(try unwrapVariant(it, results[k + 1]));
        return uriPath(a, uri);
    }
    return it.failCode("DBUS MESSAGE", "the Response of the portal has no uri", .{});
}

/// The path of the `Request` object of a portal call:
/// `/org/freedesktop/portal/desktop/request/SENDER/TOKEN`, where SENDER
/// is the unique name with no `:` and with `_` for each `.`.
pub fn requestPath(a: std.mem.Allocator, name: []const u8, token: []const u8) std.mem.Allocator.Error![]const u8 {
    const sender = try a.dupe(u8, if (name.len > 0 and name[0] == ':') name[1..] else name);
    defer a.free(sender);
    std.mem.replaceScalar(u8, sender, '.', '_');
    return std.fmt.allocPrint(a, "/org/freedesktop/portal/desktop/request/{s}/{s}", .{ sender, token });
}

/// Asks the bus for the `Response` signals of the request `path`.
fn addMatch(it: *Interp, c: anytype, path: []const u8) Error!void {
    const rule = try std.fmt.allocPrint(it.alloc(), "type='signal',interface='org.freedesktop.portal.Request',member='Response',path='{s}'", .{path});
    const r = try bus.call(it, c, .{ .dest = "org.freedesktop.DBus", .path = "/org/freedesktop/DBus", .interface = "org.freedesktop.DBus", .member = "AddMatch", .signature = "s" }, &.{.{ .str = rule }});
    if (r.kind == .err) return bus.replyError(it, &r);
}

/// The local path of a `file://` URI, with each `%XX` decoded.
pub fn uriPath(a: std.mem.Allocator, uri: []const u8) std.mem.Allocator.Error![]const u8 {
    const p = if (std.mem.startsWith(u8, uri, "file://")) uri[7..] else return a.dupe(u8, uri);
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < p.len) : (i += 1) {
        if (p[i] == '%' and i + 3 <= p.len) {
            if (std.fmt.parseInt(u8, p[i + 1 .. i + 3], 16)) |b| {
                try out.append(a, b);
                i += 2;
                continue;
            } else |_| {}
        }
        try out.append(a, p[i]);
    }
    return out.items;
}
