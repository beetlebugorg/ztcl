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
//! blocks in the call. On Windows `socket -async` blocks too, and only
//! `ztcl::dns resolve` (`dnscmd.zig`) runs a job.
//!
//! At most `max_jobs` lookups of one owner run at once, and `max_all` of
//! the process; the next ones wait in a queue, and no call blocks
//! (ztcl#2600). A thread that ends its job takes the next one: the oldest
//! job of the owner with the fewest running ones. An owner is a root
//! interpreter, or a child of it with all of its own children, so a script
//! gets no more threads with more interpreters. The time of a lookup
//! begins when it runs. A channel that closes takes its waiting job out of
//! the queue (`Job.abandon`), so the queue holds no descriptors that no
//! channel has.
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

/// The most lookups of one owner that run at once on helper threads.
pub const max_jobs = 16;
/// The most lookups of the process that run at once.
pub const max_all = 128;

/// The jobs that run and that wait, for the whole process.
const Queue = struct {
    lock: std.atomic.Mutex = .unlocked,
    /// The owner of each running job.
    owners: [max_all]usize = undefined,
    running: usize = 0,
    first: ?*Job = null,
    last: ?*Job = null,

    fn hold(q: *Queue) void {
        // A target with no threads has no other owner of the lock and no `yield`.
        while (!q.lock.tryLock()) if (comptime threads) std.Thread.yield() catch {} else std.atomic.spinLoopHint();
    }

    fn countOf(q: *const Queue, owner: usize) usize {
        return std.mem.countScalar(usize, q.owners[0..q.running], owner);
    }

    /// Counts `j` as running, or gives false with no place for it.
    fn admit(q: *Queue, j: *const Job) bool {
        if (q.running == max_all or q.countOf(j.owner) >= max_jobs) return false;
        q.owners[q.running] = j.owner;
        q.running += 1;
        return true;
    }

    fn push(q: *Queue, j: *Job) void {
        if (q.last) |l| l.next = j else q.first = j;
        q.last = j;
        j.queued = true;
    }

    /// Takes `j` out of the queue. `before` is the job in front of it.
    fn unlink(q: *Queue, j: *Job, before: ?*Job) void {
        if (before) |p| p.next = j.next else q.first = j.next;
        if (q.last == j) q.last = before;
        j.next = null;
        j.queued = false;
    }

    /// Takes `j` out of the queue, or gives false when it is not there.
    fn remove(q: *Queue, j: *Job) bool {
        if (!j.queued) return false;
        var before: ?*Job = null;
        var at = q.first;
        while (at != j) {
            before = at;
            at = at.?.next;
        }
        q.unlink(j, before);
        return true;
    }

    /// Ends a running job of `owner`.
    fn leave(q: *Queue, owner: usize) void {
        const at = std.mem.findScalar(usize, q.owners[0..q.running], owner).?;
        q.running -= 1;
        q.owners[at] = q.owners[q.running];
    }

    /// Takes the next job out of the queue and counts it as running.
    fn next(q: *Queue) ?*Job {
        var best: ?struct { j: *Job, before: ?*Job, n: usize } = null;
        var before: ?*Job = null;
        var at = q.first;
        // The jobs of one owner often stand side by side.
        var owner: usize = 0;
        var n: usize = max_jobs;
        while (at) |j| : ({
            before = j;
            at = j.next;
        }) {
            if (j.owner != owner) {
                owner = j.owner;
                n = q.countOf(owner);
            }
            if (n >= if (best) |b| b.n else max_jobs) continue;
            best = .{ .j = j, .before = before, .n = n };
            if (n == 0) break;
        }
        const b = best orelse return null;
        q.unlink(b.j, b.before);
        std.debug.assert(q.admit(b.j));
        return b.j;
    }
};

var queue: Queue = .{};

/// What the thread runs.
pub const Source = union(enum) {
    /// The DNS client with the servers and the candidates.
    client: struct { conf: dns.Config, plan: dns.Plan },
    /// The resolver of the system (Windows, macOS, and iOS) for the host
    /// word: `dns.type_a` or `dns.type_aaaa` alone, or null for both.
    system: ?u16,
};

/// Runs the queries of `src` for `host`, and adds the addresses to `out`.
/// `owner` (`sock.lookupOwner`) is for the threads of the resolver of macOS
/// and Android.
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
            else if (comptime dns.libc_resolver)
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
    /// Who asked, for the shares of `Queue`. It is only compared.
    owner: usize = 0,
    /// The next job of the queue.
    next: ?*Job = null,
    /// The job waits in the queue. The lock of the queue guards it.
    queued: bool = false,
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

    /// The channel closes before the answer. A job that waits ends here,
    /// and a running one stays with its thread.
    pub fn abandon(j: *Job) void {
        const waits = blk: {
            queue.hold();
            defer queue.lock.unlock();
            break :blk queue.remove(j);
        };
        // Out of the queue, the job has no other owner.
        if (waits) j.discard() else j.release();
    }

    fn discard(j: *Job) void {
        sys.close(j.write_fd);
        std.heap.page_allocator.destroy(j);
    }

    /// The thread: `j`, and then each job that the queue gives it.
    fn runAll(first: *Job) void {
        var j = first;
        while (true) {
            const owner = j.owner;
            j.run();
            queue.hold();
            defer queue.lock.unlock();
            queue.leave(owner);
            j = queue.next() orelse return;
        }
    }

    fn run(j: *Job) void {
        const a = std.heap.page_allocator;
        // Nobody waits for the answer: the channel closed.
        if (j.owners.load(.acquire) == 1) return j.finish(&.{});
        var out: std.ArrayList(sys.Addr) = .empty;
        defer out.deinit(a);
        if (look(j.owner, a, &j.source, j.host.slice(), j.timeout_ms, &out)) |r| {
            j.result = r.result;
            j.name = r.name;
            j.ttl = r.ttl;
        } else |_| {}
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

/// Starts the lookup of `host` for `owner` on a helper thread, or puts it
/// into the queue. Gives the job and the read end of its pipe, or null when
/// no thread can run it: the caller then looks up in the call. With no
/// descriptor it is an error, as a lookup in the call would stop the event
/// loop and need a descriptor too.
pub fn start(owner: usize, host: []const u8, source: Source, timeout_ms: u32, port: u16, local: ?sys.Addr, my_addr: bool) error{TooManyFiles}!?Started {
    if (comptime !threads) return null;
    if (host.len > 255) return null;
    const s = make(source) orelse return error.TooManyFiles;
    const j = s.job;
    j.owner = owner;
    j.timeout_ms = timeout_ms;
    j.port = port;
    j.local = local;
    j.my_addr = my_addr;
    @memcpy(j.host.buf[0..host.len], host);
    j.host.len = host.len;
    queue.hold();
    defer queue.lock.unlock();
    if (!queue.admit(j)) {
        // A running thread takes it.
        queue.push(j);
        return s;
    }
    const th = std.Thread.spawn(.{ .stack_size = sys.small_stack }, Job.runAll, .{j}) catch {
        queue.leave(owner);
        sys.close(s.fd);
        j.discard();
        return null;
    };
    th.detach();
    return s;
}

test "dnsjob: the queue gives each owner its share, and the oldest job first" {
    var q: Queue = .{};
    const blank: Job = .{ .write_fd = undefined, .source = .{ .system = null }, .timeout_ms = 0, .port = 0, .local = null, .my_addr = false };
    var jobs: [max_all + 40]Job = @splat(blank);
    // Eight owners fill the process, and no owner gets more than its share.
    for (jobs[0..max_all], 0..) |*j, i| {
        j.owner = 1 + i / max_jobs;
        try std.testing.expect(q.admit(j));
    }
    for (jobs[max_all..], 0..) |*j, i| {
        // Owner 1 waits with 38 jobs, and then two others come.
        j.owner = if (i < 38) 1 else 100 + i;
        try std.testing.expect(!q.admit(j));
        q.push(j);
    }
    // The next free thread goes to the owners with no running job.
    q.leave(2);
    try std.testing.expectEqual(138, q.next().?.owner);
    q.leave(2);
    try std.testing.expectEqual(139, q.next().?.owner);
    // Owner 1 has its share, so a thread of another one takes none.
    q.leave(2);
    try std.testing.expectEqual(null, q.next());
    q.leave(1);
    try std.testing.expectEqual(&jobs[max_all], q.next().?);
    for (1..38) |i| {
        q.leave(1);
        try std.testing.expectEqual(&jobs[max_all + i], q.next().?);
    }
    q.leave(1);
    try std.testing.expectEqual(null, q.next());
    try std.testing.expect(q.first == null and q.last == null);
    // A job leaves from the front, the middle, and the end of the queue.
    const wait = jobs[0..5];
    for (wait) |*j| q.push(j);
    for ([_]usize{ 0, 2, 4 }) |i| {
        try std.testing.expect(q.remove(&wait[i]));
        try std.testing.expect(!q.remove(&wait[i]));
    }
    try std.testing.expect(q.first == &wait[1] and wait[1].next == &wait[3] and q.last == &wait[3]);
    try std.testing.expect(q.remove(&wait[3]) and q.last == &wait[1]);
    try std.testing.expect(q.remove(&wait[1]) and q.first == null and q.last == null);
}
