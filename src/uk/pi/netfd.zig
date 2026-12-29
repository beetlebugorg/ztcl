//! The sockets of ztcl on the TCP of the board: the table `sys.NetworkService`
//! over `tcp.zig`. With it, `socket`, `fileevent`, `http.tcl`, and TLS
//! work on TclOS as on a host OS.
//!
//! A descriptor is `fd_base` plus the number of a TCP socket. Only IPv4
//! clients exist: a server socket fails with ENOSYS. A wait (a connect
//! with a wait, `poll` with a time, a lookup) rests core 0 in steps of
//! 200 us, as the other waits of TclOS do, while the Wi-Fi core does the
//! work.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const sys = @import("../../sys.zig");
const tcp = @import("tcp.zig");
const rng = @import("rng.zig");
const procio = @import("../../procio.zig");
const roots = @import("../../tls/roots.zig");
const smp = @import("smp.zig");
const timer = @import("../a64/timer.zig");

/// What a wait of this file waits for, for the status text of the board
/// (`net.describe`): a hang then names its wait.
pub const Wait = enum(u8) { none, poll, connect, resolve };
pub var waiting = std.atomic.Value(Wait).init(.none);
pub var wait_fd = std.atomic.Value(i32).init(0);
pub var wait_since = std.atomic.Value(i64).init(0);
/// The count of the calls of `poll`, and the timeout of the last one.
pub var polls = std.atomic.Value(u32).init(0);
pub var poll_timeout = std.atomic.Value(i32).init(0);

fn startWait(w: Wait, fd: i32) void {
    wait_fd.store(fd, .monotonic);
    wait_since.store(now(), .monotonic);
    waiting.store(w, .release);
}

fn endWait() void {
    waiting.store(.none, .release);
}

pub const fd_base: sys.Fd = @import("../../memfs.zig").fd_end;
const connect_us: i64 = 30_000_000;
const lookup_us: i64 = 6_000_000;
const step_us: i64 = 200;
/// Waits some microseconds. A board with no core for the network does its work
/// here.
pub var rest: *const fn (micros: i64) void = smp.rest;
/// The source of random bytes, which a board can change before `install`.
pub var random: *const fn (out: []u8) void = rng.fill;

pub const table: sys.NetworkService = .{
    .owns = owns,
    .read = read,
    .write = write,
    .close = close,
    .poll = poll,
    .connectTo = connectTo,
    .connectError = connectError,
    .resolve = resolve,
    .peerName = peerName,
};

/// Gives the sockets of the board to ztcl. Call it before the first
/// interpreter.
pub fn install() void {
    sys.network_service = &table;
    // The random bytes of TLS. The first call of `io` builds its table,
    // here, while only core 0 runs.
    procio.bare_random = random;
    procio.bare_real_ns = realNs;
    procio.bare_mono_ns = monoNs;
    timer.wall_source = wallUs;
    roots.bare_pem = @embedFile("roots.pem");
    _ = procio.io();
}

fn realNs() ?i64 {
    return tcp.wallNs(timer.monoNow(null));
}

fn now() i64 {
    return timer.monoNow(null);
}

fn idOf(fd: sys.Fd) ?u8 {
    if (fd < fd_base or fd >= fd_base + tcp.sockets) return null;
    return @intCast(fd - fd_base);
}

fn owns(fd: sys.Fd) bool {
    return idOf(fd) != null;
}

fn read(fd: sys.Fd, buf: []u8) sys.IoResult {
    const id = idOf(fd).?;
    if (tcp.state(id) == .failed) return .{ .err = .{ .name = "ECONNRESET", .text = "connection reset by peer" } };
    const n = tcp.read(id, buf);
    if (n > 0 or tcp.eof(id)) return .{ .n = n };
    return .again;
}

fn write(fd: sys.Fd, buf: []const u8) sys.IoResult {
    const id = idOf(fd).?;
    if (tcp.state(id) == .failed) return .{ .err = .{ .name = "EPIPE", .text = "broken pipe" } };
    const n = tcp.write(id, buf);
    if (n == 0 and buf.len > 0) return .again;
    return .{ .n = n };
}

fn close(fd: sys.Fd) void {
    tcp.close(idOf(fd).?);
}

fn ready(w: *sys.Want) bool {
    const id = idOf(w.fd) orelse return false;
    const st = tcp.state(id);
    const failed = st == .failed;
    w.can_read = w.read and (failed or tcp.readable(id) > 0 or tcp.eof(id));
    w.can_write = w.write and (failed or (st == .open and tcp.writable(id) > 0));
    return w.can_read or w.can_write;
}

fn poll(wants: []sys.Want, timeout_ms: i32) void {
    const t0 = now();
    _ = polls.fetchAdd(1, .monotonic);
    poll_timeout.store(timeout_ms, .monotonic);
    startWait(.poll, if (wants.len > 0) wants[0].fd else 0);
    defer endWait();
    while (true) {
        var any = false;
        for (wants) |*w| {
            if (ready(w)) any = true;
        }
        if (any or timeout_ms == 0) return;
        if (timeout_ms > 0 and now() - t0 >= @as(i64, timeout_ms) * 1000) return;
        rest(step_us);
    }
}

fn wallUs(mono_us: i64) ?i64 {
    const ns = tcp.wallNs(mono_us) orelse return null;
    return @divTrunc(ns, 1000);
}

fn monoNs() i64 {
    return now() * 1000;
}

fn connectTo(addr: sys.Addr, wait: bool) sys.SockResult {
    if (addr.v6) return .{ .err = .{ .name = "EAFNOSUPPORT", .text = "address family not supported by protocol" } };
    const id = tcp.connect(addr.bytes[0..4].*, addr.port) orelse
        return .{ .err = .{ .name = "EMFILE", .text = "too many open files" } };
    const fd = fd_base + @as(sys.Fd, id);
    if (!wait) return .{ .fd = fd };
    const t0 = now();
    startWait(.connect, fd);
    defer endWait();
    while (tcp.state(id) != .open) {
        if (tcp.state(id) == .failed or now() - t0 >= connect_us) {
            tcp.close(id);
            return .{ .err = .{ .name = "ECONNREFUSED", .text = "connection refused" } };
        }
        rest(step_us);
    }
    return .{ .fd = fd };
}

fn peerName(fd: sys.Fd) ?sys.Addr {
    const id = idOf(fd) orelse return null;
    const p = tcp.peer(id);
    var a: sys.Addr = .{ .port = p.port };
    a.bytes[0..4].* = p.ip;
    return a;
}

fn connectError(fd: sys.Fd) ?sys.Fail {
    return switch (tcp.state(idOf(fd).?)) {
        .failed => .{ .name = "ECONNREFUSED", .text = "connection refused" },
        else => null,
    };
}

fn resolve(host: []const u8, out: []sys.Addr) usize {
    if (out.len == 0) return 0;
    if (parse4(host)) |ip| {
        out[0] = .{};
        @memcpy(out[0].bytes[0..4], &ip);
        return 1;
    }
    const t0 = now();
    startWait(.resolve, 0);
    defer endWait();
    while (!tcp.resolve(host)) {
        if (now() - t0 >= lookup_us) return 0;
        rest(step_us);
    }
    while (true) {
        if (tcp.resolved()) |r| switch (r) {
            .ip => |ip| {
                out[0] = .{};
                @memcpy(out[0].bytes[0..4], &ip);
                return 1;
            },
            .failed => return 0,
        };
        if (now() - t0 >= lookup_us) return 0;
        rest(step_us);
    }
}

/// A dotted IPv4 address, or null.
pub fn parse4(s: []const u8) ?[4]u8 {
    var ip: [4]u8 = undefined;
    var it = std.mem.splitScalar(u8, s, '.');
    var k: usize = 0;
    while (it.next()) |part| : (k += 1) {
        if (k == 4 or part.len == 0 or part.len > 3) return null;
        ip[k] = std.fmt.parseInt(u8, part, 10) catch return null;
    }
    return if (k == 4) ip else null;
}

test "a dotted address" {
    try std.testing.expectEqual([4]u8{ 10, 0, 0, 1 }, parse4("10.0.0.1").?);
    try std.testing.expectEqual(@as(?[4]u8, null), parse4("api.anthropic.com"));
    try std.testing.expectEqual(@as(?[4]u8, null), parse4("1.2.3"));
    try std.testing.expectEqual(@as(?[4]u8, null), parse4("1.2.3.256"));
}

test "the sockets of the board are not descriptors of memfs" {
    const memfs = @import("../../memfs.zig");
    try std.testing.expect(!memfs.isMem(fd_base));
    try std.testing.expect(!memfs.isMem(fd_base + 3));
    try std.testing.expect(memfs.isMem(memfs.fd_base));
}
