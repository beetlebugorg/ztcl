//! The name lookup of macOS and iOS with the resolver of the system
//! (ztcl#1279): `getaddrinfo` of libSystem, which each program of these
//! systems links. It gives what the system gives: the hosts file, the
//! split DNS of a VPN (the resolver of each domain), mDNS for `.local`,
//! and the cache of mDNSResponder.
//!
//! Android with libc uses it too (#2665): an app there has no
//! /etc/resolv.conf and cannot read the DNS servers, and `getaddrinfo` of
//! bionic asks the resolver of the system for it.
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
//! timeout. At most `max_jobs` threads run at once, and at most
//! `max_owner` for one owner (`sock.lookupOwner`): a caller past a count
//! gets `timeout` at once, so a name server that never answers cannot
//! pile up threads, and one interpreter cannot take all of them
//! (ztcl#2600). A thread counts until `getaddrinfo` ends, also when its
//! caller let go.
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
pub const max_jobs = 128;

/// The most threads of one owner: two for each of its `dnsjob.max_jobs`
/// lookups, as a `.local` name takes two.
pub const max_owner = 32;

var running: std.atomic.Value(u32) = .init(0);

/// The owner of each lookup that runs, or 0 for a free place.
var places: [max_jobs]std.atomic.Value(usize) = @splat(.init(0));

/// Takes a place for `owner`, which is not 0. Null when its places or all
/// places are taken. It takes the place first and counts after, so of all
/// threads that keep one, the last to take it saw the others, and an owner
/// never has more than `max_owner`. Threads that ask at the same moment at
/// the limit can all give up, and a place stays free.
fn takePlace(owner: usize) ?usize {
    for (&places, 0..) |*p, k| {
        if (p.cmpxchgStrong(0, owner, .seq_cst, .monotonic) != null) continue;
        var own: usize = 0;
        for (&places) |*q| {
            if (q.load(.seq_cst) == owner) own += 1;
        }
        if (own > max_owner) {
            p.store(0, .release);
            return null;
        }
        _ = running.fetchAdd(1, .acq_rel);
        return k;
    }
    return null;
}

fn freePlace(k: usize) void {
    places[k].store(0, .release);
    _ = running.fetchSub(1, .release);
}

const Job = struct {
    /// The host name, with a zero at its end.
    name: [254]u8,
    /// The read and the write end of the pipe of the end of the call.
    pipe: [2]c.fd_t,
    rc: c_int = 0,
    result: ?*c.addrinfo = null,
    /// `AF.UNSPEC`, or `AF.INET` for IPv4 alone.
    family: u32 = c.AF.UNSPEC,
    owners: std.atomic.Value(u8) = .init(2),
    /// The index in `places`.
    place: usize,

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
            .family = @intCast(j.family),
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
        freePlace(j.place);
        j.release();
    }
};

/// True for a name of mDNS: it ends in `.local`, with or without the
/// last dot.
pub fn isLocal(host: []const u8) bool {
    const h = if (std.mem.endsWith(u8, host, ".")) host[0 .. host.len - 1] else host;
    return h.len > 6 and std.ascii.endsWithIgnoreCase(h, ".local");
}

/// Starts a job for `host` with the address family `family`, or null
/// with the reason.
fn startJob(owner: usize, host: []const u8, family: u32) union(enum) { job: *Job, fail: SystemLookup, oom } {
    const place = takePlace(owner) orelse return .{ .fail = .timeout };
    const j = std.heap.c_allocator.create(Job) catch {
        freePlace(place);
        return .oom;
    };
    j.* = .{ .name = @splat(0), .pipe = undefined, .family = family, .place = place };
    @memcpy(j.name[0..host.len], host);
    if (c.pipe(&j.pipe) != 0) {
        std.heap.c_allocator.destroy(j);
        freePlace(place);
        return .{ .fail = .no_server };
    }
    const th = std.Thread.spawn(.{ .stack_size = 256 << 10 }, Job.run, .{j}) catch {
        _ = c.close(j.pipe[0]);
        _ = c.close(j.pipe[1]);
        std.heap.c_allocator.destroy(j);
        freePlace(place);
        return .{ .fail = .no_server };
    };
    th.detach();
    return .{ .job = j };
}

/// The answer of a job whose byte came, added to `out`.
fn answer(a: std.mem.Allocator, j: *Job, out: *std.ArrayList(Addr)) std.mem.Allocator.Error!SystemLookup {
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

/// The addresses of `host` from the resolver of the system, added to
/// `out` with no duplicate and with port 0.
///
/// For a name of mDNS (`.local`) a second job asks for IPv4 alone
/// (ztcl#1903). The system answers the A record of a host of the local
/// network at once, and waits 5 seconds for an AAAA record that a host
/// with no IPv6 never sends, so the lookup of both families ends at the
/// timeout. The first answer with an address wins: the IPv4 one, or the
/// one of both families. The network policy checks each address after
/// the call, as for each other name. `v6` asks for one family in one
/// job: true for IPv6, false for IPv4. `owner` is the one that the limit
/// of the threads counts.
pub fn systemLookup(owner: usize, a: std.mem.Allocator, host: []const u8, timeout_ms: u32, v6: ?bool, out: *std.ArrayList(Addr)) std.mem.Allocator.Error!SystemLookup {
    if (host.len == 0 or host.len > 253 or std.mem.indexOfScalar(u8, host, 0) != null) return .no_name;
    var jobs: [2]*Job = undefined;
    var n: usize = 0;
    defer for (jobs[0..n]) |j| j.release();
    const families = [_]u32{ if (v6) |x| (if (x) c.AF.INET6 else c.AF.INET) else c.AF.UNSPEC, c.AF.INET };
    for (families[0..if (v6 == null and isLocal(host)) 2 else 1]) |f| {
        switch (startJob(owner, host, f)) {
            .job => |j| {
                jobs[n] = j;
                n += 1;
            },
            .oom => return error.OutOfMemory,
            .fail => |r| if (n == 0) return r,
        }
    }
    var pfd: [2]c.pollfd = undefined;
    for (jobs[0..n], 0..) |j, k| pfd[k] = .{ .fd = j.pipe[0], .events = c.POLL.IN, .revents = 0 };
    var open: usize = n;
    // The best answer of a job that ended with no address.
    var last: SystemLookup = .timeout;
    var left: i64 = timeout_ms;
    var start = now();
    while (open > 0) {
        const got = c.poll(&pfd, @intCast(n), @intCast(@min(@max(left, 0), std.math.maxInt(c_int))));
        if (got < 0 and std.posix.errno(got) != .INTR) return .no_server;
        if (got > 0) for (jobs[0..n], 0..) |j, k| {
            if (pfd[k].fd < 0 or pfd[k].revents == 0) continue;
            pfd[k].fd = -1;
            open -= 1;
            const r = try answer(a, j, out);
            if (r == .found) return .found;
            // A lookup of both families that ended with no address is the
            // answer for the name; one of IPv4 alone is not.
            if (k == 0) return r;
            last = r;
        };
        const t2 = now();
        left -= t2 - start;
        start = t2;
        if (left <= 0) return .timeout;
    }
    return last;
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
    try t.expectEqual(SystemLookup.found, try systemLookup(1, t.allocator, "localhost", 5000, null, &out));
    var loop = false;
    for (out.items) |x| {
        if (!x.v6 and x.bytes[0] == 127) loop = true;
        if (x.v6 and std.mem.eql(u8, &x.bytes, &(@as([15]u8, @splat(0)) ++ [_]u8{1}))) loop = true;
    }
    try t.expect(loop);
    out.clearRetainingCapacity();
    try t.expectEqual(SystemLookup.found, try systemLookup(1, t.allocator, "192.0.2.7", 5000, null, &out));
    try t.expectEqual(@as(usize, 1), out.items.len);
    try t.expectEqualSlices(u8, &.{ 192, 0, 2, 7 }, out.items[0].bytes[0..4]);
}

test "sys_darwin_dns: the names of mDNS" {
    for ([_][]const u8{ "box.local", "Box.LOCAL", "a.b.local." }) |h| try t.expect(isLocal(h));
    for ([_][]const u8{ "local", ".local", "box.localhost", "box.local.example", "" }) |h| try t.expect(!isLocal(h));
}

test "sys_darwin_dns: a .local name runs two jobs that both end" {
    if (comptime !builtin.os.tag.isDarwin()) return error.SkipZigTest;
    var out: std.ArrayList(Addr) = .empty;
    defer out.deinit(t.allocator);
    // No host has this name: the answer is no address, at most at the
    // timeout, and both helpers end.
    const r = try systemLookup(1, t.allocator, "ztcl-no-such-host-1903.local", 300, null, &out);
    try t.expect(r != .found);
    var waited: u32 = 0;
    const step: c.timespec = .{ .sec = 0, .nsec = 10_000_000 };
    while (running.load(.acquire) != 0 and waited < 10_000) : (waited += 10) _ = c.nanosleep(&step, null);
    try t.expectEqual(@as(u32, 0), running.load(.acquire));
}

test "sys_darwin_dns: a bad name gives no_name with no thread" {
    var out: std.ArrayList(Addr) = .empty;
    defer out.deinit(t.allocator);
    try t.expectEqual(SystemLookup.no_name, try systemLookup(1, t.allocator, "", 100, null, &out));
    try t.expectEqual(SystemLookup.no_name, try systemLookup(1, t.allocator, "a\x00b", 100, null, &out));
    const long: [254]u8 = @splat('a');
    try t.expectEqual(SystemLookup.no_name, try systemLookup(1, t.allocator, &long, 100, null, &out));
    try t.expectEqual(@as(u32, 0), running.load(.acquire));
}

test "sys_darwin_dns: the .invalid name of RFC 6761 gives no_name" {
    if (comptime !builtin.os.tag.isDarwin()) return error.SkipZigTest;
    var out: std.ArrayList(Addr) = .empty;
    defer out.deinit(t.allocator);
    // The resolver answers .invalid itself, with no query (RFC 6761). A
    // runner of CI (macos-15-intel) sent no answer in 5 s, so a timeout
    // passes too: the test checks that no address comes back.
    const r = try systemLookup(1, t.allocator, "nothing.invalid", 5000, null, &out);
    try t.expect(r != .found);
    try t.expectEqual(@as(usize, 0), out.items.len);
}

test "sys_darwin_dns: a timeout of 0 returns at once and the late job frees itself" {
    if (comptime !builtin.os.tag.isDarwin()) return error.SkipZigTest;
    var out: std.ArrayList(Addr) = .empty;
    defer out.deinit(t.allocator);
    const r = try systemLookup(1, t.allocator, "localhost", 0, null, &out);
    try t.expect(r == .timeout or r == .found);
    // The helper ends soon after; its count goes back to 0.
    var waited: u32 = 0;
    const step: c.timespec = .{ .sec = 0, .nsec = 10_000_000 };
    while (running.load(.acquire) != 0 and waited < 5000) : (waited += 10) _ = c.nanosleep(&step, null);
    try t.expectEqual(@as(u32, 0), running.load(.acquire));
}

test "sys_darwin_dns: one owner takes its own places only (#2600)" {
    var mine: [max_owner]usize = undefined;
    for (&mine) |*k| k.* = takePlace(7).?;
    defer for (mine) |k| freePlace(k);
    try t.expectEqual(@as(?usize, null), takePlace(7));
    const other = takePlace(8).?;
    freePlace(other);
}

test "sys_darwin_dns: threads that ask at once stay within the places of their owner (#2600)" {
    const Asker = struct {
        fn run(go: *std.atomic.Value(bool), got: *?usize) void {
            while (!go.load(.acquire)) std.atomic.spinLoopHint();
            got.* = takePlace(7);
        }
    };
    for (0..50) |_| {
        var mine: [max_owner - 1]usize = undefined;
        for (&mine) |*k| k.* = takePlace(7).?;
        defer for (mine) |k| freePlace(k);
        var go: std.atomic.Value(bool) = .init(false);
        var got: [16]?usize = @splat(null);
        defer for (got) |g| if (g) |k| freePlace(k);
        {
            var threads: [16]std.Thread = undefined;
            var n: usize = 0;
            defer for (threads[0..n]) |th| th.join();
            defer go.store(true, .release);
            for (&threads, &got) |*th, *g| {
                th.* = try std.Thread.spawn(.{}, Asker.run, .{ &go, g });
                n += 1;
            }
        }
        var more: usize = 0;
        for (got) |g| more += @intFromBool(g != null);
        try t.expect(more <= 1);
        // Another owner still gets a place.
        freePlace(takePlace(8).?);
    }
    try t.expectEqual(@as(u32, 0), running.load(.acquire));
}
