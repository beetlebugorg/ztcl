//! The DNS lookup of `socket -async` on a helper thread (ztcl#1279), so
//! the event loop runs while the name servers answer.
//!
//! `socket -async NAME PORT` makes the checks of the network policy and
//! the plan of the lookup (`dns.plan`: the names that may go out) at
//! once, in the call. Then a helper thread runs the queries, and the
//! channel waits on the read end of a pipe:
//!
//!   1. The caller makes the job and the pipe and starts the thread. The
//!      read end is the descriptor of the channel; the job keeps the
//!      write end.
//!   2. The thread runs the lookup, keeps the addresses in the job,
//!      writes one byte to the pipe, closes the write end, and lets go
//!      of the job.
//!   3. The channel sees the read end ready (the event loop, `fconfigure
//!      -error`, or a blocking operation), takes the addresses, and lets
//!      go of the job (`sock.finishLookup`). Then the connect starts in
//!      the background, as for an address.
//!
//! The job has a count of 2 owners, and the last one frees it, so a
//! channel that closes before the answer leaves the job to the thread.
//! The thread allocates only from the page allocator, never from an
//! interpreter. At most `max_jobs` lookups run at once; past that, and
//! on a target with no threads or no pipes (Windows, WebAssembly), the
//! lookup blocks in the call as before.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const sys = @import("sys.zig");
const dns = @import("dns.zig");

pub const supported = !builtin.single_threaded and (builtin.os.tag == .linux or builtin.os.tag.isDarwin()) and sys.supported;

/// The most lookups that run at once on helper threads.
pub const max_jobs = 16;

var running: std.atomic.Value(u32) = .init(0);

/// What the thread runs.
pub const Source = union(enum) {
    /// The DNS client with the servers and the candidates.
    client: struct { conf: dns.Config, plan: dns.Plan },
    /// The resolver of the system (macOS and iOS) for the host word.
    system,
};

pub const Job = struct {
    owners: std.atomic.Value(u8) = .init(2),
    /// The write end of the pipe, which the thread closes.
    write_fd: sys.Fd,
    host: dns.NameBuf = .{},
    source: Source,
    timeout_ms: u32,
    // The connect after the lookup.
    port: u16,
    local: ?sys.Addr,
    my_addr: bool,
    // The result, which the thread writes before the byte of the pipe.
    result: dns.Lookup = .no_server,
    /// The candidate of the answer, for the policy check.
    name: dns.NameBuf = .{},
    /// The least TTL of the records of the answer, for the cache.
    ttl: u32 = 0,
    addrs: [dns.max_addrs]sys.Addr = undefined,
    count: usize = 0,

    pub fn release(j: *Job) void {
        if (j.owners.fetchSub(1, .acq_rel) != 1) return;
        std.heap.page_allocator.destroy(j);
    }

    fn run(j: *Job) void {
        const a = std.heap.page_allocator;
        var out: std.ArrayList(sys.Addr) = .empty;
        defer out.deinit(a);
        switch (j.source) {
            .client => |*cl| {
                if (dns.run(a, &cl.conf, &cl.plan, j.timeout_ms, &out)) |r| {
                    j.result = r.result;
                    j.name = r.name;
                    j.ttl = r.ttl;
                } else |_| j.result = .no_server;
            },
            .system => if (comptime builtin.os.tag.isDarwin()) {
                const r = @import("sys_darwin_dns.zig").systemLookup(a, j.host.slice(), j.timeout_ms, &out) catch .no_server;
                j.result = switch (r) {
                    .found => .found,
                    .no_name => .no_name,
                    .timeout => .timeout,
                    .no_server => .no_server,
                };
                j.name = j.host;
            },
        }
        for (out.items[0..@min(out.items.len, j.addrs.len)], 0..) |addr, i| j.addrs[i] = addr;
        j.count = @min(out.items.len, j.addrs.len);
        const one = [1]u8{1};
        _ = sys.write(j.write_fd, &one);
        sys.close(j.write_fd);
        _ = running.fetchSub(1, .release);
        j.release();
    }

    /// The addresses of the answer.
    pub fn found(j: *const Job) []const sys.Addr {
        return j.addrs[0..j.count];
    }
};

/// Starts the lookup of `host` on a helper thread. Gives the job and the
/// read end of its pipe, or null when no thread can run it: the caller
/// then looks up in the call.
pub fn start(host: []const u8, source: Source, timeout_ms: u32, port: u16, local: ?sys.Addr, my_addr: bool) ?struct { job: *Job, fd: sys.Fd } {
    if (comptime !supported) return null;
    if (host.len > 255) return null;
    if (running.fetchAdd(1, .acq_rel) >= max_jobs) {
        _ = running.fetchSub(1, .release);
        return null;
    }
    const fds = sys.pipe() orelse {
        _ = running.fetchSub(1, .release);
        return null;
    };
    const j = std.heap.page_allocator.create(Job) catch {
        sys.close(fds[0]);
        sys.close(fds[1]);
        _ = running.fetchSub(1, .release);
        return null;
    };
    j.* = .{ .write_fd = fds[1], .source = source, .timeout_ms = timeout_ms, .port = port, .local = local, .my_addr = my_addr };
    @memcpy(j.host.buf[0..host.len], host);
    j.host.len = host.len;
    const th = std.Thread.spawn(.{ .stack_size = sys.small_stack }, Job.run, .{j}) catch {
        sys.close(fds[0]);
        sys.close(fds[1]);
        std.heap.page_allocator.destroy(j);
        _ = running.fetchSub(1, .release);
        return null;
    };
    th.detach();
    return .{ .job = j, .fd = fds[0] };
}
