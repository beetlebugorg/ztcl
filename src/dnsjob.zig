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
//! on a target with no threads or no pipes, the lookup blocks in the
//! call as before. On Windows `socket -async` blocks too, and only
//! `ztcl::dns resolve` (`dnscmd.zig`) runs a job.
//!
//! `ready` gives a job that has its result already, with the byte in its
//! pipe, so that `dnscmd.zig` has one way from an answer to its script.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const sys = @import("sys.zig");
const dns = @import("dns.zig");

pub const supported = threads and builtin.os.tag != .windows;

/// The targets of `start`.
const threads = !builtin.single_threaded and (builtin.os.tag == .linux or builtin.os.tag.isDarwin() or builtin.os.tag == .windows) and sys.supported;

/// The most lookups that run at once on helper threads.
pub const max_jobs = 16;

var running: std.atomic.Value(u32) = .init(0);

/// What the thread runs.
pub const Source = union(enum) {
    /// The DNS client with the servers and the candidates.
    client: struct { conf: dns.Config, plan: dns.Plan },
    /// The resolver of the system (Windows, macOS, and iOS) for the host
    /// word: `dns.type_a` or `dns.type_aaaa` alone, or null for both.
    system: ?u16,
};

/// Runs the queries of `src` for `host`, and adds the addresses to `out`.
pub fn look(a: std.mem.Allocator, src: *const Source, host: []const u8, timeout_ms: u32, out: *std.ArrayList(sys.Addr)) std.mem.Allocator.Error!dns.Searched {
    switch (src.*) {
        .client => |*cl| return dns.run(a, &cl.conf, &cl.plan, timeout_ms, out) catch |e| switch (e) {
            error.OutOfMemory => error.OutOfMemory,
            error.BadName => .{ .result = .no_name },
        },
        .system => |only| {
            const os = if (comptime builtin.os.tag == .windows) sys.win else if (comptime builtin.os.tag.isDarwin()) @import("sys_darwin_dns.zig") else return .{ .result = .no_server };
            const r = try os.systemLookup(a, host, timeout_ms, if (only) |k| k == dns.type_aaaa else null, out);
            return .{ .result = switch (r) {
                .found => .found,
                .no_name => .no_name,
                .timeout => .timeout,
                .no_server => .no_server,
            } };
        },
    }
}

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
    /// For `dnscmd.zig`: the result of the script has an error code.
    coded: bool = false,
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
        if (look(a, &j.source, j.host.slice(), j.timeout_ms, &out)) |r| {
            j.result = r.result;
            j.name = r.name;
            j.ttl = r.ttl;
        } else |_| {}
        _ = running.fetchSub(1, .release);
        j.finish(out.items);
    }

    /// Keeps the addresses, makes the read end of the pipe ready, and
    /// lets go of the job.
    fn finish(j: *Job, found_addrs: []const sys.Addr) void {
        j.count = @min(found_addrs.len, j.addrs.len);
        @memcpy(j.addrs[0..j.count], found_addrs[0..j.count]);
        const one = [1]u8{1};
        _ = sys.write(j.write_fd, &one);
        sys.close(j.write_fd);
        j.release();
    }

    /// The addresses of the answer.
    pub fn found(j: *const Job) []const sys.Addr {
        return j.addrs[0..j.count];
    }
};

/// A job and the read end of its pipe.
pub const Started = struct { job: *Job, fd: sys.Fd };

/// A job with a pipe and no thread. Null with no descriptor or memory.
fn make(source: Source) ?Started {
    const fds = sys.pipe() orelse return null;
    const j = std.heap.page_allocator.create(Job) catch {
        sys.close(fds[0]);
        sys.close(fds[1]);
        return null;
    };
    j.* = .{ .write_fd = fds[1], .source = source, .timeout_ms = 0, .port = 0, .local = null, .my_addr = false };
    return .{ .job = j, .fd = fds[0] };
}

/// A job of a lookup of the type `only` that ended with `result` and
/// `addrs`.
pub fn ready(only: ?u16, result: dns.Lookup, addrs: []const sys.Addr) ?Started {
    const s = make(.{ .system = only }) orelse return null;
    s.job.result = result;
    s.job.finish(addrs);
    return s;
}

/// Starts the lookup of `host` on a helper thread. Gives the job and the
/// read end of its pipe, or null when no thread can run it: the caller
/// then looks up in the call.
pub fn start(host: []const u8, source: Source, timeout_ms: u32, port: u16, local: ?sys.Addr, my_addr: bool) ?Started {
    if (comptime !threads) return null;
    if (host.len > 255) return null;
    if (running.fetchAdd(1, .acq_rel) >= max_jobs) {
        _ = running.fetchSub(1, .release);
        return null;
    }
    const s = make(source) orelse {
        _ = running.fetchSub(1, .release);
        return null;
    };
    const j = s.job;
    j.timeout_ms = timeout_ms;
    j.port = port;
    j.local = local;
    j.my_addr = my_addr;
    @memcpy(j.host.buf[0..host.len], host);
    j.host.len = host.len;
    const th = std.Thread.spawn(.{ .stack_size = sys.small_stack }, Job.run, .{j}) catch {
        sys.close(s.fd);
        sys.close(j.write_fd);
        std.heap.page_allocator.destroy(j);
        _ = running.fetchSub(1, .release);
        return null;
    };
    th.detach();
    return s;
}
