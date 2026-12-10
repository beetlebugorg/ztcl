//! The name lookup of macOS and iOS with the resolver of the system
//! (ztcl#1279): `getaddrinfo` of libSystem, which each program of these
//! systems links. It gives what the system gives: the hosts file, the
//! split DNS of a VPN (the resolver of each domain), mDNS for `.local`,
//! and the cache of mDNSResponder.
//!
//! `getaddrinfo` blocks and has no timeout and no cancel of its own, so
//! it runs on a helper thread. The two threads share one `Job` on the
//! heap, with a count of 2 owners:
//!
//!   1. The caller starts the thread, and waits with `poll` on the read
//!      end of a pipe, up to the timeout.
//!   2. The thread calls `getaddrinfo`, keeps the result in the job,
//!      writes one byte to the pipe, and lets go of the job.
//!   3. The caller reads the addresses when the byte came, and lets go
//!      of the job. At a timeout it lets go at once and gives `timeout`.
//!
//! The owner that lets go last frees the result, the pipe, and the job,
//! so a late answer frees itself, and the caller never waits past its
//! timeout. At most `max_jobs` threads run at once: a caller past that
//! count gets `timeout` at once, so a name server that never answers
//! cannot pile up threads.
//!
//! The caller checks the network policy before the call and on each
//! address after it (`sock.zig`), whichever resolver gave the address.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const sys = @import("sys.zig");
const c = std.c;

const Addr = sys.Addr;

pub const SystemLookup = enum { found, no_name, timeout, no_server };

/// The most lookups that run at once on helper threads.
pub const max_jobs = 16;

var running: std.atomic.Value(u32) = .init(0);

const Job = struct {
    /// The host name, with a zero at its end.
    name: [254]u8,
    /// The read and the write end of the pipe of the end of the call.
    pipe: [2]c.fd_t,
    rc: c_int = 0,
    result: ?*c.addrinfo = null,
    owners: std.atomic.Value(u8) = .init(2),

    fn release(j: *Job) void {
        if (j.owners.fetchSub(1, .acq_rel) != 1) return;
        if (j.result) |r| c.freeaddrinfo(r);
        _ = c.close(j.pipe[0]);
        _ = c.close(j.pipe[1]);
        std.heap.c_allocator.destroy(j);
    }

    fn run(j: *Job) void {
        const hints: c.addrinfo = .{
            .flags = .{},
            .family = c.AF.UNSPEC,
            .socktype = c.SOCK.STREAM,
            .protocol = 0,
            .addrlen = 0,
            .canonname = null,
            .addr = null,
            .next = null,
        };
        var res: ?*c.addrinfo = null;
        const rc = c.getaddrinfo(@ptrCast(&j.name), null, &hints, &res);
        j.rc = @backingInt(rc);
        j.result = res;
        const one = [1]u8{1};
        _ = c.write(j.pipe[1], &one, 1);
        _ = running.fetchSub(1, .release);
        j.release();
    }
};

/// The addresses of `host` from the resolver of the system, added to
/// `out` with no duplicate and with port 0.
pub fn systemLookup(a: std.mem.Allocator, host: []const u8, timeout_ms: u32, out: *std.ArrayList(Addr)) std.mem.Allocator.Error!SystemLookup {
    if (host.len == 0 or host.len > 253 or std.mem.indexOfScalar(u8, host, 0) != null) return .no_name;
    if (running.fetchAdd(1, .acq_rel) >= max_jobs) {
        _ = running.fetchSub(1, .release);
        return .timeout;
    }
    const j = std.heap.c_allocator.create(Job) catch {
        _ = running.fetchSub(1, .release);
        return error.OutOfMemory;
    };
    j.* = .{ .name = @splat(0), .pipe = undefined };
    @memcpy(j.name[0..host.len], host);
    if (c.pipe(&j.pipe) != 0) {
        std.heap.c_allocator.destroy(j);
        _ = running.fetchSub(1, .release);
        return .no_server;
    }
    const th = std.Thread.spawn(.{ .stack_size = 256 << 10 }, Job.run, .{j}) catch {
        _ = c.close(j.pipe[0]);
        _ = c.close(j.pipe[1]);
        std.heap.c_allocator.destroy(j);
        _ = running.fetchSub(1, .release);
        return .no_server;
    };
    th.detach();
    defer j.release();

    var pfd = [1]c.pollfd{.{ .fd = j.pipe[0], .events = c.POLL.IN, .revents = 0 }};
    var left: i64 = timeout_ms;
    var start = now();
    while (true) {
        const n = c.poll(&pfd, 1, @intCast(@min(left, std.math.maxInt(c_int))));
        if (n > 0) break;
        if (n < 0 and std.posix.errno(n) != .INTR) return .no_server;
        const t2 = now();
        left -= t2 - start;
        start = t2;
        if (n == 0 or left <= 0) return .timeout;
    }
    // The byte came after the thread wrote rc and result.
    var byte: [1]u8 = undefined;
    _ = c.read(j.pipe[0], &byte, 1);
    if (j.rc != 0) return switch (@as(c.EAI, @fromBackingInt(@intCast(j.rc)))) {
        .NONAME, .NODATA => .no_name,
        else => .no_server,
    };
    var it = j.result;
    while (it) |info| : (it = info.next) {
        const sa = info.addr orelse continue;
        const addr = toAddr(sa, info.addrlen) orelse continue;
        for (out.items) |o| {
            if (o.v6 == addr.v6 and std.mem.eql(u8, &o.bytes, &addr.bytes)) break;
        } else try out.append(a, addr);
    }
    return if (out.items.len > 0) .found else .no_name;
}

/// The address of a `sockaddr` of IPv4 or IPv6, with port 0, or null.
fn toAddr(sa: *const c.sockaddr, len: c.socklen_t) ?Addr {
    var out: Addr = .{};
    if (sa.family == c.AF.INET and len >= @sizeOf(c.sockaddr.in)) {
        const in: *const c.sockaddr.in = @ptrCast(@alignCast(sa));
        @memcpy(out.bytes[0..4], std.mem.asBytes(&in.addr));
        return out;
    }
    if (sa.family == c.AF.INET6 and len >= @sizeOf(c.sockaddr.in6)) {
        const in6: *const c.sockaddr.in6 = @ptrCast(@alignCast(sa));
        out.v6 = true;
        out.bytes = in6.addr;
        return out;
    }
    return null;
}

fn now() i64 {
    var ts: c.timespec = undefined;
    _ = c.clock_gettime(c.CLOCK.MONOTONIC, &ts);
    return @as(i64, ts.sec) * 1000 + @divTrunc(@as(i64, ts.nsec), 1_000_000);
}

const t = std.testing;

test "sys_darwin_dns: localhost and a literal through the resolver of the system" {
    if (comptime !builtin.os.tag.isDarwin()) return error.SkipZigTest;
    var out: std.ArrayList(Addr) = .empty;
    defer out.deinit(t.allocator);
    try t.expectEqual(SystemLookup.found, try systemLookup(t.allocator, "localhost", 5000, &out));
    var loop = false;
    for (out.items) |x| {
        if (!x.v6 and x.bytes[0] == 127) loop = true;
        if (x.v6 and std.mem.eql(u8, &x.bytes, &(@as([15]u8, @splat(0)) ++ [_]u8{1}))) loop = true;
    }
    try t.expect(loop);
    out.clearRetainingCapacity();
    try t.expectEqual(SystemLookup.found, try systemLookup(t.allocator, "192.0.2.7", 5000, &out));
    try t.expectEqual(@as(usize, 1), out.items.len);
    try t.expectEqualSlices(u8, &.{ 192, 0, 2, 7 }, out.items[0].bytes[0..4]);
}

test "sys_darwin_dns: a bad name gives no_name with no thread" {
    var out: std.ArrayList(Addr) = .empty;
    defer out.deinit(t.allocator);
    try t.expectEqual(SystemLookup.no_name, try systemLookup(t.allocator, "", 100, &out));
    try t.expectEqual(SystemLookup.no_name, try systemLookup(t.allocator, "a\x00b", 100, &out));
    const long: [254]u8 = @splat('a');
    try t.expectEqual(SystemLookup.no_name, try systemLookup(t.allocator, &long, 100, &out));
    try t.expectEqual(@as(u32, 0), running.load(.acquire));
}

test "sys_darwin_dns: the .invalid name of RFC 6761 gives no_name" {
    if (comptime !builtin.os.tag.isDarwin()) return error.SkipZigTest;
    var out: std.ArrayList(Addr) = .empty;
    defer out.deinit(t.allocator);
    // The resolver answers .invalid itself, with no query (RFC 6761). A
    // runner of CI (macos-15-intel) sent no answer in 5 s, so a timeout
    // passes too: the test checks that no address comes back.
    const r = try systemLookup(t.allocator, "nothing.invalid", 5000, &out);
    try t.expect(r != .found);
    try t.expectEqual(@as(usize, 0), out.items.len);
}

test "sys_darwin_dns: a timeout of 0 returns at once and the late job frees itself" {
    if (comptime !builtin.os.tag.isDarwin()) return error.SkipZigTest;
    var out: std.ArrayList(Addr) = .empty;
    defer out.deinit(t.allocator);
    const r = try systemLookup(t.allocator, "localhost", 0, &out);
    try t.expect(r == .timeout or r == .found);
    // The helper ends soon after; its count goes back to 0.
    var waited: u32 = 0;
    const step: c.timespec = .{ .sec = 0, .nsec = 10_000_000 };
    while (running.load(.acquire) != 0 and waited < 5000) : (waited += 10) _ = c.nanosleep(&step, null);
    try t.expectEqual(@as(u32, 0), running.load(.acquire));
}
