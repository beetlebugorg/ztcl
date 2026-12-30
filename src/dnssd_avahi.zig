//! DNS-SD of Linux for `ztcl::device services` (#2224): the Avahi daemon
//! over D-Bus on the system bus, with the client of `dbus_linux.zig`.
//! `fill` puts the three functions in a host table (`device.Host`).
//!
//! A browse calls `ServiceBrowserPrepare` of `org.freedesktop.Avahi.Server2`
//! with the type and the domain, adds a match rule for the signals of the
//! browser object that it gives, and calls `Start` on it, so no signal
//! comes before the rule. `ItemNew` is a `found`, `ItemRemove` a `lost`,
//! and `Failure` the end of the browse with its text. A resolve calls
//! `ResolveService` and posts the host name, the port, and the TXT
//! record, or `timeout` after `resolve_ms`. Avahi gives the TXT record as
//! a list of byte strings (`aay`); `wire` puts a length byte before each,
//! as the TXT record of DNS that `services.txtDict` reads.
//!
//! Each browse or resolve is an `Op` with a thread and a connection of
//! its own. The thread waits for a message at most `tick_ms` at a time,
//! so `stop` sets the flag of the op, joins its thread within `tick_ms`,
//! and frees it, and a reply never posts after `stop` returns. The
//! connection closes with the thread, and Avahi frees the objects of a
//! client that leaves the bus. A host with no Avahi daemon gives the
//! failure `the Avahi daemon is not running`.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const builtin = @import("builtin");
const device = @import("device.zig");
const services = @import("services.zig");
const interp = @import("interp/interp.zig");
const dbus = @import("dbus.zig");
const Value = @import("value.zig").Value;

pub const supported = builtin.os.tag == .linux;
const bus = if (supported) @import("dbus_linux.zig") else struct {};

const tick_ms = 200;
const connect_ms = 5000;
pub const resolve_ms = 10_000;
/// The most browses and resolves at once.
const max_ops = 32;
/// The stack of the thread of an op, which keeps a whole `Interp`. glibc
/// puts the static TLS of the program on the stack of each thread, and
/// the program that uses ztcl decides its size (ztcl#2700). Measured on
/// x86_64 Linux: an incremental Debug build of Lookout has 960 KB of TLS,
/// a plain Debug build 563 KB, ztcl-unit Debug 363 KB, a release of
/// Lookout 280 KB. From `run` to the first `scrubStack` of `init` the
/// thread uses 25 KB, and `scrubStack` writes 64 KB more. With the 1 MB
/// of before, the incremental build kept 64 KB, and crashed in `init`. Linux counts only the pages that a thread uses, so
/// 16 MB costs no memory, as in edge/serve.zig.
const stack_size: usize = 16 << 20;

const dest = "org.freedesktop.Avahi";
const server = "org.freedesktop.Avahi.Server";
/// Only this one has the methods that end in `Prepare` (Avahi 0.8).
const server2 = "org.freedesktop.Avahi.Server2";
const browser = "org.freedesktop.Avahi.ServiceBrowser";

/// The bus of the daemon: the system bus, or a private bus of a test.
/// The `ctx` of the host table belongs to the other functions of the
/// table, such as the audio output, so this is not in it.
pub var address: []const u8 = if (supported) bus.system_address else "";

const Op = struct {
    handle: u32,
    q: *services.Queue,
    browse: bool,
    address: []const u8,
    stop: std.atomic.Value(bool) = .init(false),
    thread: ?std.Thread = null,
    buf: [64 + 64 + 256]u8 = undefined,
    name: []const u8 = "",
    kind: []const u8 = "",
    domain: []const u8 = "",

    fn run(op: *Op) void {
        var it: interp.Interp = undefined;
        it.init(std.heap.page_allocator) catch return op.q.failed(op.handle, "out of memory");
        defer it.deinit();
        // The limit of the interpreter fits this thread, so a deep script
        // after `init` gives an error of Tcl in place of a crash. `init`
        // runs before it, so only the size of the stack covers `init`.
        it.max_native = stack_size / 2;
        var why: []const u8 = "";
        op.serve(&it, &why) catch |e| {
            if (op.stop.load(.acquire)) return;
            op.q.failed(op.handle, switch (e) {
                error.NoDaemon => "the Avahi daemon is not running",
                error.Timeout => "timeout",
                error.Avahi => why,
                else => "the D-Bus connection to Avahi failed",
            });
        };
    }

    fn serve(op: *Op, it: *interp.Interp, why: *[]const u8) !void {
        const a = it.alloc();
        var c = bus.connect(it, op.address, bus.deadlineIn(connect_ms)) catch return error.NoDaemon;
        defer c.close(a);
        if (op.browse) {
            const prep = try bus.call(it, &c, .{ .dest = dest, .path = "/", .interface = server2, .member = "ServiceBrowserPrepare", .signature = "iissu" }, &.{
                .{ .int = -1 }, .{ .int = -1 }, .{ .str = op.kind }, .{ .str = op.domain }, .{ .int = 0 },
            });
            const path = try answer(&prep, why) orelse return error.Avahi;
            const rule = try std.fmt.allocPrint(a, "type='signal',sender='{s}',path='{s}'", .{ dest, path });
            const match = try bus.call(it, &c, .{ .dest = "org.freedesktop.DBus", .path = "/org/freedesktop/DBus", .interface = "org.freedesktop.DBus", .member = "AddMatch", .signature = "s" }, &.{.{ .str = rule }});
            _ = try answer(&match, why);
            const started = try bus.call(it, &c, .{ .dest = dest, .path = path, .interface = browser, .member = "Start" }, &.{});
            _ = try answer(&started, why);
            while (!op.stop.load(.acquire)) {
                const m = (try next(op, &c, a, std.math.maxInt(i64))) orelse continue;
                defer a.free(m.data);
                if (m.kind != .signal or !std.mem.eql(u8, m.path, path)) continue;
                var r: dbus.Reader = .{ .data = m.data, .pos = m.body };
                if (std.mem.eql(u8, m.member, "Failure")) {
                    why.* = try a.dupe(u8, r.string(false) catch "Avahi failed");
                    return error.Avahi;
                }
                const add = std.mem.eql(u8, m.member, "ItemNew");
                if (!add and !std.mem.eql(u8, m.member, "ItemRemove")) continue;
                if (!std.mem.eql(u8, m.signature, "iisssu")) continue;
                _ = try r.int(i32);
                _ = try r.int(i32);
                const name = try r.string(false);
                const kind = try r.string(false);
                const domain = try r.string(false);
                if (op.stop.load(.acquire)) return;
                if (add) op.q.found(op.handle, name, kind, domain) else op.q.lost(op.handle, name, kind, domain);
            }
            return;
        }
        const end = bus.deadlineIn(resolve_ms);
        const serial = try bus.send(it, &c, .{ .dest = dest, .path = "/", .interface = server, .member = "ResolveService", .signature = "iisssiu" }, &.{
            .{ .int = -1 }, .{ .int = -1 }, .{ .str = op.name }, .{ .str = op.kind }, .{ .str = op.domain }, .{ .int = -1 }, .{ .int = 0 },
        });
        while (!op.stop.load(.acquire)) {
            const m = (try next(op, &c, a, end)) orelse continue;
            if ((m.kind != .reply and m.kind != .err) or m.reply_serial != serial) {
                a.free(m.data);
                continue;
            }
            if (m.kind == .err) {
                if (std.mem.endsWith(u8, m.error_name, "TimeoutError")) return error.Timeout;
                _ = try answer(&m, why);
                return error.Avahi;
            }
            // (interface, protocol, name, type, domain, host, aprotocol,
            // address, port, txt, flags)
            if (!std.mem.eql(u8, m.signature, "iissssisqaayu")) {
                why.* = "Avahi gave another answer to ResolveService";
                return error.Avahi;
            }
            const list = try it.list(try bus.bodyList(it, &m));
            const host = try it.str(list[5]);
            const port: u16 = @intCast(try it.int(list[8]));
            const txt = try wire(it, list[9]);
            if (op.stop.load(.acquire)) return;
            op.q.resolved(op.handle, op.name, host, port, txt);
            return;
        }
    }

    /// The next message, or null after `tick_ms` with none. Past `end`,
    /// the error `Timeout`.
    fn next(_: *Op, c: *bus.Conn, a: std.mem.Allocator, end: i64) !?bus.Message {
        const tick = bus.deadlineIn(tick_ms);
        if (tick - tick_ms >= end) return error.Timeout;
        c.deadline = @min(tick, end);
        return bus.read(c, a) catch |e| switch (e) {
            error.Timeout => null,
            else => e,
        };
    }
};

/// The first string or object path of a reply, or null with the text of
/// an error reply in `why`. A reply of a name with no owner is the error
/// `NoDaemon`.
fn answer(m: *const bus.Message, why: *[]const u8) !?[]const u8 {
    if (m.kind != .err) return bus.firstString(m) orelse "";
    if (bus.noService(m)) return error.NoDaemon;
    why.* = bus.firstString(m) orelse m.error_name;
    return null;
}

/// The TXT record of DNS from the `aay` of Avahi: a length byte before
/// each string. A string of more than 255 bytes is cut.
pub fn wire(it: *interp.Interp, txt: Value) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (try it.list(txt)) |item| {
        const bytes = try it.list(item);
        const n = @min(bytes.len, 255);
        try out.append(it.alloc(), @intCast(n));
        for (bytes[0..n]) |b| try out.append(it.alloc(), @intCast(try it.int(b) & 0xff));
    }
    return out.items;
}

var ops_lock: std.atomic.Value(bool) = .init(false);
var ops: [max_ops]?*Op = @splat(null);

fn lockOps() void {
    while (ops_lock.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
}

fn unlockOps() void {
    ops_lock.store(false, .release);
}

fn addOp(op: *Op) bool {
    lockOps();
    defer unlockOps();
    for (&ops) |*slot| if (slot.* == null) {
        slot.* = op;
        return true;
    };
    return false;
}

fn takeOp(handle: u32) ?*Op {
    lockOps();
    defer unlockOps();
    for (&ops) |*slot| if (slot.*) |op| if (op.handle == handle) {
        slot.* = null;
        return op;
    };
    return null;
}

fn start(q: *services.Queue, handle: u32, browse: bool, name: []const u8, kind: []const u8, domain: []const u8) bool {
    if (comptime !supported) return false;
    if (name.len > 63 or kind.len > 63 or domain.len > 255) return false;
    const op = std.heap.page_allocator.create(Op) catch return false;
    op.* = .{ .handle = handle, .q = q, .browse = browse, .address = address };
    @memcpy(op.buf[0..name.len], name);
    @memcpy(op.buf[64..][0..kind.len], kind);
    @memcpy(op.buf[128..][0..domain.len], domain);
    op.name = op.buf[0..name.len];
    op.kind = op.buf[64..][0..kind.len];
    op.domain = op.buf[128..][0..domain.len];
    if (!addOp(op)) {
        std.heap.page_allocator.destroy(op);
        return false;
    }
    op.thread = std.Thread.spawn(.{ .stack_size = stack_size }, Op.run, .{op}) catch {
        _ = takeOp(handle);
        std.heap.page_allocator.destroy(op);
        return false;
    };
    return true;
}

pub fn browseFn(_: ?*anyopaque, q: *services.Queue, handle: u32, kind: []const u8, domain: []const u8) bool {
    return start(q, handle, true, "", kind, domain);
}

pub fn resolveFn(_: ?*anyopaque, q: *services.Queue, handle: u32, name: []const u8, kind: []const u8, domain: []const u8) bool {
    return start(q, handle, false, name, kind, domain);
}

/// Stops the op of `handle`, and waits for its thread.
pub fn stopFn(_: ?*anyopaque, handle: u32) void {
    const op = takeOp(handle) orelse return;
    op.stop.store(true, .release);
    if (op.thread) |t| t.join();
    std.heap.page_allocator.destroy(op);
}

/// Puts DNS-SD in the host table `host`, on Linux. The table keeps its
/// `ctx`.
pub fn fill(host: *device.Host) void {
    if (comptime !supported) return;
    host.services_browse = browseFn;
    host.services_resolve = resolveFn;
    host.services_stop = stopFn;
}
