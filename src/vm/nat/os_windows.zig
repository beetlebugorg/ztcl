//! The system calls of the NAT engine (`engine.zig`) on Windows, with
//! Winsock: the same functions as its Linux and macOS forms.
//!
//! Windows has no epoll. A poll set here is a table of sockets with
//! their tags, and `wait` gives the table to `WSAPoll`, which reports
//! the state of each socket (level-triggered). The wake event and each
//! watch of the engine are UDP sockets of the loopback address that
//! send to themselves: `wake` sends one byte from any thread, and the
//! socket is readable until `drain`.
//!
//! The engine wants a TCP connection edge-triggered (`addConn`): an
//! event once, then no other until the engine read or wrote the socket
//! to its end. A socket here is armed for read and for write. `wait`
//! reports an armed direction only, and the report disarms it; a read
//! (`recvv`) arms the read again, and a write (`sendv`) the write. So a
//! connection that the engine leaves alone (the window of the guest is
//! full) costs no turn of the loop, and a read that stops early costs at
//! most one more report.
//!
//! The results of a call are those of Linux: a count, or minus an errno
//! of Linux (`E.AGAIN` for a socket with no data or no room). The DNS
//! server of the host is the first IPv4 server of `GetNetworkParams`.
//!
//! The sources are the documentation of Winsock 2 and of the IP Helper
//! API of Microsoft.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");

const SOCKET = usize;
const invalid_socket: SOCKET = std.math.maxInt(usize);

pub const SOL_SOCKET: i32 = 0xffff;
pub const SO_SNDBUF: u32 = 0x1001;
pub const SO_RCVBUF: u32 = 0x1002;
const so_error: i32 = 0x1007;
const so_linger: i32 = 0x0080;
const so_exclusiveaddruse: i32 = ~@as(i32, 4);
const ipproto_tcp: i32 = 6;
const tcp_nodelay: i32 = 1;
const af_inet: i32 = 2;
const sock_stream: i32 = 1;
const sock_dgram: i32 = 2;
const fionbio: i32 = @bitCast(@as(u32, 0x8004667e));
const sio_udp_connreset: u32 = 0x9800000c;
const wsa_flag_no_handle_inherit: u32 = 0x80;
const wsaewouldblock: i32 = 10035;
const wsaeinprogress: i32 = 10036;
const wsaeconnreset: i32 = 10054;
const pollrdnorm: i16 = 0x0100;
const pollwrnorm: i16 = 0x0010;
const pollerr: i16 = 0x0001;
const pollhup: i16 = 0x0002;
const pollnval: i16 = 0x0004;

const SockIn = extern struct { family: u16 = 2, port: u16, addr: [4]u8, zero: [8]u8 = @splat(0) };
const PollFd = extern struct { fd: SOCKET, events: i16, revents: i16 };
const WsaBuf = extern struct { len: u32, buf: [*]u8 };

extern "ws2_32" fn WSAStartup(version: u16, data: *[512]u8) callconv(.winapi) i32;
extern "ws2_32" fn WSAGetLastError() callconv(.winapi) i32;
extern "ws2_32" fn WSASocketW(af: i32, kind: i32, protocol: i32, info: ?*anyopaque, group: u32, flags: u32) callconv(.winapi) SOCKET;
extern "ws2_32" fn WSAPoll(fds: [*]PollFd, n: u32, timeout: i32) callconv(.winapi) i32;
extern "ws2_32" fn WSASend(s: SOCKET, bufs: [*]const WsaBuf, n: u32, sent: *u32, flags: u32, ov: ?*anyopaque, done: ?*anyopaque) callconv(.winapi) i32;
extern "ws2_32" fn WSARecv(s: SOCKET, bufs: [*]const WsaBuf, n: u32, got: *u32, flags: *u32, ov: ?*anyopaque, done: ?*anyopaque) callconv(.winapi) i32;
extern "ws2_32" fn WSAIoctl(s: SOCKET, code: u32, in: ?*const anyopaque, in_len: u32, out: ?*anyopaque, out_len: u32, ret: *u32, ov: ?*anyopaque, done: ?*anyopaque) callconv(.winapi) i32;
extern "ws2_32" fn closesocket(s: SOCKET) callconv(.winapi) i32;
extern "ws2_32" fn bind(s: SOCKET, name: *const SockIn, len: i32) callconv(.winapi) i32;
extern "ws2_32" fn listen(s: SOCKET, backlog: i32) callconv(.winapi) i32;
extern "ws2_32" fn accept(s: SOCKET, name: ?*SockIn, len: ?*i32) callconv(.winapi) SOCKET;
extern "ws2_32" fn connect(s: SOCKET, name: *const SockIn, len: i32) callconv(.winapi) i32;
extern "ws2_32" fn shutdown(s: SOCKET, how: i32) callconv(.winapi) i32;
extern "ws2_32" fn getsockname(s: SOCKET, name: *SockIn, len: *i32) callconv(.winapi) i32;
extern "ws2_32" fn getsockopt(s: SOCKET, level: i32, name: i32, value: [*]u8, len: *i32) callconv(.winapi) i32;
extern "ws2_32" fn ioctlsocket(s: SOCKET, cmd: i32, arg: *u32) callconv(.winapi) i32;
const ws = struct {
    pub extern "ws2_32" fn recv(s: SOCKET, buf: [*]u8, len: i32, flags: i32) callconv(.winapi) i32;
    pub extern "ws2_32" fn send(s: SOCKET, buf: [*]const u8, len: i32, flags: i32) callconv(.winapi) i32;
    pub extern "ws2_32" fn setsockopt(s: SOCKET, level: i32, name: i32, value: [*]const u8, len: i32) callconv(.winapi) i32;
};
extern "kernel32" fn Sleep(ms: u32) callconv(.winapi) void;
extern "kernel32" fn QueryPerformanceCounter(v: *i64) callconv(.winapi) i32;
extern "kernel32" fn QueryPerformanceFrequency(v: *i64) callconv(.winapi) i32;
extern "kernel32" fn LoadLibraryExW(name: [*:0]const u16, file: ?*anyopaque, flags: u32) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn GetProcAddress(module: *anyopaque, name: [*:0]const u8) callconv(.winapi) ?*const anyopaque;

var started = std.atomic.Value(bool).init(false);

fn startup() void {
    if (started.load(.acquire)) return;
    var data: [512]u8 align(8) = undefined;
    if (WSAStartup(0x0202, &data) == 0) started.store(true, .release);
}

fn sock(fd: i32) SOCKET {
    return @intCast(fd);
}

/// The fd of the engine for a socket: its value, when it fits.
fn fdOf(s: SOCKET) ?i32 {
    if (s == invalid_socket or s >= poll_base) {
        if (s != invalid_socket) _ = closesocket(s);
        return null;
    }
    return @intCast(s);
}

/// Minus the errno of Linux for the last error of Winsock.
fn errRes() isize {
    const e = WSAGetLastError();
    const E = std.posix.E;
    const v: E = switch (e) {
        wsaewouldblock => .AGAIN,
        wsaeconnreset => .CONNRESET,
        10053 => .CONNABORTED,
        10057 => .NOTCONN,
        10058 => .PIPE,
        10061 => .CONNREFUSED,
        10060 => .TIMEDOUT,
        10065 => .HOSTUNREACH,
        10051 => .NETUNREACH,
        else => .IO,
    };
    return -@as(isize, @backingInt(v));
}

// ---- Poll sets

/// A poll set is `poll_base` plus its index: no socket has that value.
const poll_base: usize = 0x7f000000;
const max_polls = 64;

const Entry = struct { fd: i32, tag: u64, conn: bool, arm_in: bool = true, arm_out: bool = true };

const Poll = struct {
    used: bool = false,
    entries: std.ArrayList(Entry) = .empty,
    pfds: std.ArrayList(PollFd) = .empty,
    /// The index of the entry of each item of `pfds`.
    index: std.ArrayList(u32) = .empty,
};

var polls: [max_polls]Poll = @splat(.{});
var table_lock: std.atomic.Value(bool) = .init(false);
const ga = std.heap.smp_allocator;

fn lock() void {
    while (table_lock.swap(true, .acquire)) std.atomic.spinLoopHint();
}

fn unlock() void {
    table_lock.store(false, .release);
}

fn pollOf(p: i32) ?*Poll {
    const v: usize = @intCast(p);
    if (v < poll_base or v >= poll_base + max_polls) return null;
    const pl = &polls[v - poll_base];
    return if (pl.used) pl else null;
}

/// An event of `wait`: the tag of its socket and its directions.
pub const Ev = struct { tag_: u64, in: bool, out: bool };

pub fn pollCreate() !i32 {
    startup();
    lock();
    defer unlock();
    for (&polls, 0..) |*p, i| if (!p.used) {
        p.* = .{ .used = true };
        return @intCast(poll_base + i);
    };
    return error.NoPoll;
}

fn register(p: i32, fd: i32, tag_: u64, conn: bool) !void {
    lock();
    defer unlock();
    const pl = pollOf(p) orelse return error.NoPoll;
    pl.entries.append(ga, .{ .fd = fd, .tag = tag_, .conn = conn }) catch return error.NoPoll;
}

pub fn add(p: i32, fd: i32, tag_: u64) !void {
    return register(p, fd, tag_, false);
}

pub fn addConn(p: i32, fd: i32, tag_: u64) !void {
    return register(p, fd, tag_, true);
}

pub fn retag(p: i32, fd: i32, tag_: u64) void {
    lock();
    defer unlock();
    const pl = pollOf(p) orelse return;
    for (pl.entries.items) |*e| if (e.fd == fd) {
        e.tag = tag_;
    };
}

/// Arms a direction of a connection again.
fn arm(fd: i32, in: bool) void {
    lock();
    defer unlock();
    for (&polls) |*pl| {
        if (!pl.used) continue;
        for (pl.entries.items) |*e| if (e.fd == fd and e.conn) {
            if (in) e.arm_in = true else e.arm_out = true;
            return;
        };
    }
}

pub fn wait(p: i32, evs: []Ev, ms: i32) usize {
    lock();
    const pl = pollOf(p) orelse {
        unlock();
        return 0;
    };
    pl.pfds.clearRetainingCapacity();
    pl.index.clearRetainingCapacity();
    for (pl.entries.items, 0..) |e, i| {
        var ev: i16 = 0;
        if (!e.conn or e.arm_in) ev |= pollrdnorm;
        if (e.conn and e.arm_out) ev |= pollwrnorm;
        // A socket with no want still reports its hang-up: it stays out.
        if (ev == 0) continue;
        pl.pfds.append(ga, .{ .fd = sock(e.fd), .events = ev, .revents = 0 }) catch break;
        pl.index.append(ga, @intCast(i)) catch {
            pl.pfds.items.len -= 1;
            break;
        };
    }
    const count = pl.pfds.items.len;
    const fds = pl.pfds.items.ptr;
    unlock();
    if (count == 0) {
        if (ms > 0) Sleep(@intCast(ms));
        return 0;
    }
    const rc = WSAPoll(fds, @intCast(count), ms);
    if (rc <= 0) return 0;
    lock();
    defer unlock();
    var n: usize = 0;
    for (pl.pfds.items, pl.index.items) |pf, i| {
        if (pf.revents == 0 or n == evs.len) continue;
        if (i >= pl.entries.items.len) continue;
        const e = &pl.entries.items[i];
        if (e.fd != @as(i32, @intCast(pf.fd))) continue;
        const bad = pf.revents & (pollerr | pollhup | pollnval) != 0;
        var in = pf.revents & pollrdnorm != 0 or bad;
        var out = false;
        if (e.conn) {
            in = in and e.arm_in;
            out = e.arm_out and (pf.revents & pollwrnorm != 0 or bad);
            if (in) e.arm_in = false;
            if (out) e.arm_out = false;
        }
        if (!in and !out) continue;
        evs[n] = .{ .tag_ = e.tag, .in = in, .out = out };
        n += 1;
    }
    return n;
}

pub fn tag(e: *const Ev) u64 {
    return e.tag_;
}

pub fn isIn(e: *const Ev) bool {
    return e.in;
}

pub fn isOut(e: *const Ev) bool {
    return e.out;
}

pub fn close(fd: i32) void {
    if (pollOf(fd) != null) {
        lock();
        defer unlock();
        const pl = pollOf(fd) orelse return;
        pl.entries.deinit(ga);
        pl.pfds.deinit(ga);
        pl.index.deinit(ga);
        pl.* = .{};
        return;
    }
    lock();
    for (&polls) |*pl| {
        if (!pl.used) continue;
        var i: usize = 0;
        while (i < pl.entries.items.len) {
            if (pl.entries.items[i].fd == fd) _ = pl.entries.orderedRemove(i) else i += 1;
        }
    }
    unlock();
    _ = closesocket(sock(fd));
}

// ---- Wake events

/// A UDP socket of the loopback address that sends to itself, with no
/// wait: readable after each `signal`.
pub fn eventCreate() ?i32 {
    startup();
    const fd = fdOf(WSASocketW(af_inet, sock_dgram, 0, null, 0, wsa_flag_no_handle_inherit)) orelse return null;
    var sa: SockIn = .{ .port = 0, .addr = .{ 127, 0, 0, 1 } };
    var len: i32 = @sizeOf(SockIn);
    if (bind(sock(fd), &sa, len) != 0 or getsockname(sock(fd), &sa, &len) != 0 or connect(sock(fd), &sa, @sizeOf(SockIn)) != 0) {
        _ = closesocket(sock(fd));
        return null;
    }
    nonblock(fd) catch {};
    return fd;
}

/// Makes an event of `eventCreate` readable. From any thread.
pub fn signal(fd: i32) void {
    const one = [1]u8{1};
    _ = ws.send(sock(fd), &one, 1, 0);
}

pub fn wakeCreate(p: i32, tag_: u64) !i32 {
    const fd = eventCreate() orelse return error.NoWake;
    add(p, fd, tag_) catch |e| {
        close(fd);
        return e;
    };
    return fd;
}

pub fn wake(fd: i32, _: i32) void {
    signal(fd);
}

pub fn drain(fd: i32) void {
    var b: [64]u8 = undefined;
    while (ws.recv(sock(fd), &b, b.len, 0) > 0) {}
}

// ---- Sockets

pub fn nonblock(fd: i32) !void {
    var on: u32 = 1;
    if (ioctlsocket(sock(fd), fionbio, &on) != 0) return error.Fcntl;
}

pub fn setsockopt(fd: i32, level: i32, opt: u32, val: []const u8) i32 {
    return ws.setsockopt(sock(fd), level, @intCast(opt), val.ptr, @intCast(val.len));
}

fn newSocket(kind: i32) ?i32 {
    startup();
    const fd = fdOf(WSASocketW(af_inet, kind, 0, null, 0, wsa_flag_no_handle_inherit)) orelse return null;
    nonblock(fd) catch {
        _ = closesocket(sock(fd));
        return null;
    };
    return fd;
}

pub fn udpConnect(a: [4]u8, port: u16) ?i32 {
    const fd = newSocket(sock_dgram) orelse return null;
    // An ICMP answer of "port unreachable" makes the next recv of a UDP
    // socket fail on Windows: the flow keeps its socket.
    const off: u32 = 0;
    var ret: u32 = 0;
    _ = WSAIoctl(sock(fd), sio_udp_connreset, &off, 4, null, 0, &ret, null, null);
    const sa: SockIn = .{ .port = std.mem.nativeToBig(u16, port), .addr = a };
    if (connect(sock(fd), &sa, @sizeOf(SockIn)) != 0) {
        _ = closesocket(sock(fd));
        return null;
    }
    return fd;
}

pub fn send(fd: i32, b: []const u8) isize {
    const r = ws.send(sock(fd), b.ptr, @intCast(@min(b.len, std.math.maxInt(i32))), 0);
    arm(fd, false);
    return if (r < 0) errRes() else r;
}

pub fn recv(fd: i32, b: []u8) isize {
    const r = ws.recv(sock(fd), b.ptr, @intCast(@min(b.len, std.math.maxInt(i32))), 0);
    return if (r < 0) errRes() else r;
}

pub const Iov = std.posix.iovec_const;
pub const IovMut = std.posix.iovec;

/// A connect with no wait. `done` is true when it ended at once.
pub fn tcpConnect(a: [4]u8, port: u16, done: *bool) ?i32 {
    const fd = newSocket(sock_stream) orelse return null;
    const one: i32 = 1;
    _ = ws.setsockopt(sock(fd), ipproto_tcp, tcp_nodelay, std.mem.asBytes(&one), 4);
    const sa: SockIn = .{ .port = std.mem.nativeToBig(u16, port), .addr = a };
    if (connect(sock(fd), &sa, @sizeOf(SockIn)) == 0) {
        done.* = true;
    } else {
        const e = WSAGetLastError();
        if (e != wsaewouldblock and e != wsaeinprogress) {
            _ = closesocket(sock(fd));
            return null;
        }
        done.* = false;
    }
    return fd;
}

pub fn sendv(fd: i32, iov: []const Iov) isize {
    var bufs: [64]WsaBuf = undefined;
    const n = @min(iov.len, bufs.len);
    for (iov[0..n], bufs[0..n]) |v, *b| b.* = .{ .len = @intCast(@min(v.len, std.math.maxInt(u32))), .buf = @constCast(v.base) };
    var sent: u32 = 0;
    const r = WSASend(sock(fd), &bufs, @intCast(n), &sent, 0, null, null);
    arm(fd, false);
    return if (r != 0) errRes() else sent;
}

pub fn recvv(fd: i32, iov: []const IovMut) isize {
    var bufs: [64]WsaBuf = undefined;
    const n = @min(iov.len, bufs.len);
    for (iov[0..n], bufs[0..n]) |v, *b| b.* = .{ .len = @intCast(@min(v.len, std.math.maxInt(u32))), .buf = v.base };
    var got: u32 = 0;
    var flags: u32 = 0;
    const r = WSARecv(sock(fd), &bufs, @intCast(n), &got, &flags, null, null);
    arm(fd, true);
    return if (r != 0) errRes() else got;
}

/// A listening socket on 127.0.0.1 of `port`, with no wait. No other
/// program of the host can take the port while it listens.
pub fn tcpListen(port: u16) ?i32 {
    const fd = newSocket(sock_stream) orelse return null;
    const one: i32 = 1;
    _ = ws.setsockopt(sock(fd), SOL_SOCKET, so_exclusiveaddruse, std.mem.asBytes(&one), 4);
    const sa: SockIn = .{ .port = std.mem.nativeToBig(u16, port), .addr = .{ 127, 0, 0, 1 } };
    if (bind(sock(fd), &sa, @sizeOf(SockIn)) != 0 or listen(sock(fd), 64) != 0) {
        _ = closesocket(sock(fd));
        return null;
    }
    return fd;
}

pub fn tcpAccept(lfd: i32) ?i32 {
    const fd = fdOf(accept(sock(lfd), null, null)) orelse return null;
    const one: i32 = 1;
    _ = ws.setsockopt(sock(fd), ipproto_tcp, tcp_nodelay, std.mem.asBytes(&one), 4);
    nonblock(fd) catch {
        _ = closesocket(sock(fd));
        return null;
    };
    return fd;
}

pub const has_peek = false;
pub fn recvPeek(_: i32, _: []const std.posix.iovec) isize {
    return -1;
}
pub fn discard(_: i32, _: usize) isize {
    return -1;
}
pub fn setPeekOff(_: i32, _: i32) void {}
pub fn setRcvBuf(_: i32, _: c_int) void {}

pub fn sockError(fd: i32) i32 {
    var v: i32 = 0;
    var l: i32 = 4;
    if (getsockopt(sock(fd), SOL_SOCKET, so_error, std.mem.asBytes(&v), &l) != 0) return -1;
    return v;
}

pub fn shutdownWr(fd: i32) void {
    _ = shutdown(sock(fd), 1);
}

/// The close of the socket then resets the connection of the host.
pub fn lingerZero(fd: i32) void {
    const l = [2]u16{ 1, 0 };
    _ = ws.setsockopt(sock(fd), SOL_SOCKET, so_linger, std.mem.asBytes(&l), 4);
}

/// Windows has no /etc/resolv.conf: see `firstDns`.
pub fn readFile(_: [*:0]const u8, _: []u8) ?usize {
    return null;
}

/// IP_ADDR_STRING and the start of FIXED_INFO of the IP Helper API.
const AddrString = extern struct { next: ?*AddrString, addr: [16]u8, mask: [16]u8, context: u32 };
const Fixed = extern struct { host: [132]u8, domain: [132]u8, current: ?*anyopaque, list: AddrString };

/// The first IPv4 DNS server of the host, from `GetNetworkParams`: the
/// FIXED_INFO structure, whose `DnsServerList` (after the host name and
/// the domain name, 132 bytes each, and a pointer) is a list of
/// IP_ADDR_STRING with the address as text.
pub fn firstDns() ?[4]u8 {
    // IPHLPAPI.DLL loads here, from the folder of the system, so it is no
    // DLL of the start of the program (ci/windows-imports.txt).
    const lib = LoadLibraryExW(std.unicode.utf8ToUtf16LeStringLiteral("iphlpapi.dll"), null, 0x800) orelse return null;
    const GetNetworkParams: *const fn (info: ?*anyopaque, len: *u32) callconv(.winapi) u32 = @ptrCast(@alignCast(GetProcAddress(lib, "GetNetworkParams") orelse return null));
    var len: u32 = 0;
    _ = GetNetworkParams(null, &len);
    if (len == 0 or len > 1 << 20) return null;
    const buf = ga.alignedAlloc(u8, .of(usize), len) catch return null;
    defer ga.free(buf);
    if (GetNetworkParams(buf.ptr, &len) != 0) return null;
    const f: *const Fixed = @ptrCast(@alignCast(buf.ptr));
    var at: ?*const AddrString = &f.list;
    while (at) |s| : (at = s.next) {
        const text = std.mem.sliceTo(&s.addr, 0);
        if (parseIp4(text)) |a| return a;
    }
    return null;
}

fn parseIp4(s: []const u8) ?[4]u8 {
    var a: [4]u8 = undefined;
    var it = std.mem.splitScalar(u8, s, '.');
    for (&a) |*x| x.* = std.fmt.parseInt(u8, it.next() orelse return null, 10) catch return null;
    if (it.next() != null) return null;
    if (a[0] == 0) return null;
    return a;
}

/// The monotonic clock in nanoseconds.
pub fn nowNs() u64 {
    var c: i64 = 0;
    var f: i64 = 1;
    _ = QueryPerformanceCounter(&c);
    _ = QueryPerformanceFrequency(&f);
    const cu: u128 = @intCast(c);
    return @intCast(cu * std.time.ns_per_s / @as(u128, @intCast(f)));
}

test "the wake event and a poll set" {
    const p = try pollCreate();
    defer close(p);
    const w = try wakeCreate(p, 7);
    defer close(w);
    var evs: [4]Ev = undefined;
    try std.testing.expectEqual(@as(usize, 0), wait(p, &evs, 0));
    wake(w, p);
    try std.testing.expectEqual(@as(usize, 1), wait(p, &evs, 1000));
    try std.testing.expectEqual(@as(u64, 7), tag(&evs[0]));
    drain(w);
    try std.testing.expectEqual(@as(usize, 0), wait(p, &evs, 0));
}

test "a TCP connection reports each direction once until a read or a write" {
    const p = try pollCreate();
    defer close(p);
    const l = tcpListen(0) orelse return error.NoListen;
    defer close(l);
    var sa: SockIn = undefined;
    var len: i32 = @sizeOf(SockIn);
    _ = getsockname(sock(l), &sa, &len);
    var done = false;
    const c = tcpConnect(.{ 127, 0, 0, 1 }, std.mem.bigToNative(u16, sa.port), &done) orelse return error.NoConnect;
    defer close(c);
    try addConn(p, c, 3);
    var evs: [4]Ev = undefined;
    // The connect ends: writable once.
    try std.testing.expectEqual(@as(usize, 1), wait(p, &evs, 2000));
    try std.testing.expect(isOut(&evs[0]));
    try std.testing.expectEqual(@as(usize, 0), wait(p, &evs, 50));
    var server: i32 = -1;
    var tries: usize = 0;
    while (server < 0 and tries < 200) : (tries += 1) {
        server = tcpAccept(l) orelse blk: {
            Sleep(5);
            break :blk -1;
        };
    }
    try std.testing.expect(server >= 0);
    defer close(server);
    try std.testing.expectEqual(@as(isize, 2), send(server, "hi"));
    try std.testing.expectEqual(@as(usize, 1), wait(p, &evs, 2000));
    try std.testing.expect(isIn(&evs[0]) and !isOut(&evs[0]));
    // Not read yet: no other report.
    try std.testing.expectEqual(@as(usize, 0), wait(p, &evs, 50));
    var b: [8]u8 = undefined;
    const iov = [1]IovMut{.{ .base = &b, .len = b.len }};
    try std.testing.expectEqual(@as(isize, 2), recvv(c, &iov));
    try std.testing.expectEqual(-@as(isize, @backingInt(std.posix.E.AGAIN)), recvv(c, &iov));
    try std.testing.expectEqual(@as(usize, 0), wait(p, &evs, 50));
    _ = send(server, "x");
    try std.testing.expectEqual(@as(usize, 1), wait(p, &evs, 2000));
}

test "the DNS server of the host is an address or none" {
    if (firstDns()) |a| try std.testing.expect(a[0] != 0);
}
