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
//! interpreter. On a target with no threads or no pipes, the lookup
//! blocks in the call as before. On Windows `socket -async` blocks too,
//! and only `ztcl::dns resolve` (`dnscmd.zig`) runs a job.
//!
//! The jobs of the process are in one list (ztcl#2600). An interpreter
//! below the main one, with all its children, is one owner, and so is the
//! main one. At most `max_owner` lookups of an owner and `max_jobs` of the
//! process run at once, so one owner whose names time out leaves threads
//! for the others. A job past a limit waits in the list, and a thread
//! that ends a lookup takes the oldest job that may run. The time out of
//! a job counts from the start of its queries. A job whose channel closed
//! before it ran does no query. Past `max_waiting` jobs of one owner that
//! wait, `start` gives null, and the lookup blocks in the call.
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

/// The most lookups of the process that run at once on helper threads.
pub const max_jobs = 64;

/// The most lookups of one owner that run at once.
pub const max_owner = 8;

/// The most jobs of one owner that wait for a thread.
pub const max_waiting = 256;

/// The jobs that run or wait, the oldest first, and their lock. The lock
/// is held for a walk of the list only.
var lock: std.atomic.Mutex = .unlocked;
var first: ?*Job = null;
var last: ?*Job = null;

fn lockJobs() void {
    while (!lock.tryLock()) std.Thread.yield() catch {};
}

/// The owner of the lookups of `it`: its ancestor just below the main
/// interpreter, or the main one itself. Only the address counts: an
/// interpreter at the address of a deleted one shares its count until the
/// old lookups end.
pub fn ownerOf(it: *const @import("ztcl.zig").Interp) usize {
    var top = it;
    while (top.parent) |p| {
        if (p.parent == null) break;
        top = p;
    }
    return @intFromPtr(top);
}

/// True when a job of `owner` may run now. The caller holds the lock.
fn mayRun(owner: usize) bool {
    var all: usize = 0;
    var own: usize = 0;
    var at = first;
    while (at) |j| : (at = j.next) if (j.runs) {
        all += 1;
        if (j.owner == owner) own += 1;
    };
    return all < max_jobs and own < max_owner;
}

/// Puts `j` at the end of the list. False when too many jobs of its owner
/// wait. The caller holds the lock.
fn append(j: *Job) bool {
    j.runs = mayRun(j.owner);
    if (!j.runs) {
        var n: usize = 0;
        var at = first;
        while (at) |x| : (at = x.next) if (!x.runs and x.owner == j.owner) {
            n += 1;
        };
        if (n >= max_waiting) return false;
    }
    j.prev = last;
    if (last) |x| x.next = j else first = j;
    last = j;
    return true;
}

/// Takes `j` out of the list. The caller holds the lock.
fn remove(j: *Job) void {
    if (j.prev) |x| x.next = j.next else first = j.next;
    if (j.next) |x| x.prev = j.prev else last = j.prev;
    j.next = null;
    j.prev = null;
}

/// Takes the job `done` out of the list, and gives the oldest one that may
/// run in its place. A job with no channel any more leaves the list.
fn takeNext(done: *Job) ?*Job {
    lockJobs();
    defer lock.unlock();
    remove(done);
    var at = first;
    while (at) |j| {
        const next = j.next;
        if (!j.runs) {
            if (j.owners.load(.acquire) == 1) {
                remove(j);
                sys.close(j.write_fd);
                j.release();
            } else if (mayRun(j.owner)) {
                j.runs = true;
                return j;
            }
        }
        at = next;
    }
    return null;
}

/// What the thread runs.
pub const Source = union(enum) {
    /// The DNS client with the servers and the candidates.
    client: struct { conf: dns.Config, plan: dns.Plan },
    /// The resolver of the system (Windows, macOS, and iOS) for the host
    /// word: `dns.type_a` or `dns.type_aaaa` alone, or null for both.
    system: ?u16,
};

/// Runs the queries of `src` for `host`, and adds the addresses to `out`.
/// `owner` (`ownerOf`) is for the threads of the resolver of macOS.
pub fn look(owner: usize, a: std.mem.Allocator, src: *const Source, host: []const u8, timeout_ms: u32, out: *std.ArrayList(sys.Addr)) std.mem.Allocator.Error!dns.Searched {
    switch (src.*) {
        .client => |*cl| return dns.run(a, &cl.conf, &cl.plan, timeout_ms, out) catch |e| switch (e) {
            error.OutOfMemory => error.OutOfMemory,
            error.BadName => .{ .result = .no_name },
        },
        .system => |only| {
            const v6: ?bool = if (only) |k| k == dns.type_aaaa else null;
            const r = if (comptime builtin.os.tag == .windows)
                try sys.win.systemLookup(a, host, timeout_ms, v6, out)
            else if (comptime builtin.os.tag.isDarwin())
                try @import("sys_darwin_dns.zig").systemLookup(owner, a, host, timeout_ms, v6, out)
            else
                return .{ .result = .no_server };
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
    // The place in the list of the jobs.
    next: ?*Job = null,
    prev: ?*Job = null,
    /// The interpreter that the limit counts (`ownerOf`).
    owner: usize = 0,
    /// True for a job on a thread, false for one that waits.
    runs: bool = false,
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

    /// The thread: the job `j`, then each job that waits and may run.
    fn work(j: *Job) void {
        var at: ?*Job = j;
        while (at) |x| at = x.run();
    }

    /// Runs one job, and gives the next one for this thread.
    fn run(j: *Job) ?*Job {
        const a = std.heap.page_allocator;
        var out: std.ArrayList(sys.Addr) = .empty;
        defer out.deinit(a);
        if (look(j.owner, a, &j.source, j.host.slice(), j.timeout_ms, &out)) |r| {
            j.result = r.result;
            j.name = r.name;
            j.ttl = r.ttl;
        } else |_| {}
        // The place is free before the script can see the answer.
        const next = takeNext(j);
        j.finish(out.items);
        return next;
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

/// Starts the lookup of `host` for `owner` (`ownerOf`) on a helper thread,
/// or puts it in the list of the lookups that wait. Gives the job and the
/// read end of its pipe, or null when no thread can run it: the caller
/// then looks up in the call.
pub fn start(owner: usize, host: []const u8, source: Source, timeout_ms: u32, port: u16, local: ?sys.Addr, my_addr: bool) ?Started {
    if (comptime !threads) return null;
    if (host.len > 255) return null;
    const s = make(source) orelse return null;
    const j = s.job;
    j.owner = owner;
    j.timeout_ms = timeout_ms;
    j.port = port;
    j.local = local;
    j.my_addr = my_addr;
    @memcpy(j.host.buf[0..host.len], host);
    j.host.len = host.len;
    {
        // The start of the thread is under the lock: when it fails, no
        // other job waits for the end of this one.
        lockJobs();
        defer lock.unlock();
        if (append(j)) {
            // A thread that ends a lookup takes a job that waits.
            if (!j.runs) return s;
            if (std.Thread.spawn(.{ .stack_size = sys.small_stack }, Job.work, .{j})) |th| {
                th.detach();
                return s;
            } else |_| remove(j);
        }
    }
    sys.close(s.fd);
    sys.close(j.write_fd);
    std.heap.page_allocator.destroy(j);
    return null;
}
