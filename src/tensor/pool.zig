//! The threads of the tensor kernels: one pool for the process.
//!
//! `run(parts, ctx, f)` calls `f(ctx, i)` for each i in 0..parts, and
//! returns when each call is done. The thread of the caller runs parts
//! too. A kernel gives each part a set of output elements, and each part
//! computes its elements in the order of the kernel on one thread. So the
//! result bits do not depend on the count of threads or on which thread
//! runs a part.
//!
//! The algorithm:
//! - A job is a record on the stack of the caller: the function, the
//!   count of parts, the next part to take, and the count of parts done.
//!   `current` points to the job of now. A new job increments `epoch`.
//! - A worker waits for a new epoch: it spins for a short time, then it
//!   sleeps on a futex of `epoch`. The caller wakes the futex only when a
//!   worker sleeps. The kernels of one token come at intervals of a few
//!   microseconds, so the workers stay in the spin between two of them.
//! - Each thread takes parts with an atomic add on `next` until none are
//!   left. The caller waits until each part is done.
//! - A worker adds 1 to `refs` before it reads `current`, and takes 1
//!   away after its last part. The caller clears `current` and waits
//!   until `refs` is 0 before it returns, so no worker holds a pointer to
//!   the job after its stack frame goes.
//! - One job runs at a time. A call while another thread has a job (two
//!   interpreters on two threads) runs each part on its own thread.
//!
//! A target with no threads (wasm, a single-threaded build) compiles no
//! thread: `run` calls each part in order.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");

pub const enabled = !builtin.single_threaded and !builtin.cpu.arch.isWasm();

/// The most threads of the pool, with no thread of a caller.
pub const max_workers = 15;

/// The spins of a worker after a job, before it sleeps. One spin is a
/// `spinLoopHint` and a load: about 10 to 40 ns on x86-64.
const spin_limit = 1 << 14;

pub const Fn = *const fn (ctx: *const anyopaque, part: usize) void;

const Job = struct {
    f: Fn,
    ctx: *const anyopaque,
    parts: usize,
    /// The workers 0..workers can take parts. The pool can have more, from
    /// a job with more threads.
    workers: u32,
    next: std.atomic.Value(usize) = .init(0),
    done: std.atomic.Value(usize) = .init(0),

    fn work(j: *Job) void {
        while (true) {
            const i = j.next.fetchAdd(1, .acq_rel);
            if (i >= j.parts) return;
            j.f(j.ctx, i);
            _ = j.done.fetchAdd(1, .release);
        }
    }
};

var current: std.atomic.Value(?*Job) = .init(null);
var refs: std.atomic.Value(u32) = .init(0);
var epoch: std.atomic.Value(u32) = .init(0);
var sleepers: std.atomic.Value(u32) = .init(0);
var busy: std.atomic.Value(bool) = .init(false);
var start_lock: std.atomic.Mutex = .unlocked;
/// The stack of a worker: `sys.small_stack`, with room for the TLS of a
/// build with libc.
const worker_stack: usize = @import("../sys.zig").small_stack;
var nworkers: std.atomic.Value(u32) = .init(0);
/// For the tests: the most threads that a caller of `run` asked for.
pub var asked: std.atomic.Value(u32) = .init(0);

fn io() std.Io {
    return @import("../procio.zig").io();
}

/// Starts workers until the pool has `want` of them, at most
/// `max_workers` and one less than the count of processors.
fn grow(want: u32) void {
    if (nworkers.load(.acquire) >= want) return;
    while (!start_lock.tryLock()) std.Thread.yield() catch {};
    defer start_lock.unlock();
    const cpus: u32 = @intCast(std.Thread.getCpuCount() catch 1);
    const top = @min(want, @min(max_workers, cpus -| 1));
    var n = nworkers.load(.acquire);
    while (n < top) : (n += 1) {
        const t = std.Thread.spawn(.{ .stack_size = worker_stack }, workerMain, .{ n, epoch.load(.acquire) }) catch break;
        t.detach();
    }
    nworkers.store(n, .release);
}

fn workerMain(id: u32, first: u32) void {
    var seen = first;
    while (true) {
        var spins: u32 = 0;
        var now = epoch.load(.acquire);
        while (now == seen) {
            if (spins < spin_limit) {
                spins += 1;
                std.atomic.spinLoopHint();
            } else {
                _ = sleepers.fetchAdd(1, .seq_cst);
                // A job that starts between the load and the wait changes
                // the word, so the wait returns at once.
                if (epoch.load(.seq_cst) == seen) {
                    io().futexWaitTimeout(u32, &epoch.raw, seen, .{ .duration = .{ .raw = .fromNanoseconds(std.time.ns_per_s), .clock = .awake } }) catch {};
                }
                _ = sleepers.fetchSub(1, .seq_cst);
            }
            now = epoch.load(.acquire);
        }
        seen = now;
        _ = refs.fetchAdd(1, .seq_cst);
        if (current.load(.seq_cst)) |j| if (id < j.workers) j.work();
        _ = refs.fetchSub(1, .seq_cst);
    }
}

/// Calls `f(ctx, i)` for i in 0..parts on at most `threads` threads, with
/// the thread of the caller. See the top of the file.
pub fn run(threads: u32, parts: usize, ctx: *const anyopaque, f: Fn) void {
    if (builtin.is_test) _ = asked.fetchMax(threads, .monotonic);
    if (comptime !enabled) return serial(parts, ctx, f);
    if (threads <= 1 or parts <= 1) return serial(parts, ctx, f);
    if (busy.cmpxchgStrong(false, true, .acquire, .monotonic) != null) return serial(parts, ctx, f);
    defer busy.store(false, .release);
    grow(threads - 1);
    if (nworkers.load(.acquire) == 0) return serial(parts, ctx, f);
    var job: Job = .{ .f = f, .ctx = ctx, .parts = parts, .workers = threads - 1 };
    current.store(&job, .seq_cst);
    _ = epoch.fetchAdd(1, .seq_cst);
    if (sleepers.load(.seq_cst) > 0) io().futexWake(u32, &epoch.raw, std.math.maxInt(u32));
    job.work();
    while (job.done.load(.acquire) < parts) std.atomic.spinLoopHint();
    current.store(null, .seq_cst);
    while (refs.load(.seq_cst) != 0) std.atomic.spinLoopHint();
}

fn serial(parts: usize, ctx: *const anyopaque, f: Fn) void {
    for (0..parts) |i| f(ctx, i);
}

test "each part runs once" {
    const Ctx = struct {
        hits: [64]std.atomic.Value(u32),
        fn part(c: *const anyopaque, i: usize) void {
            const self: *@This() = @ptrCast(@alignCast(@constCast(c)));
            _ = self.hits[i].fetchAdd(1, .monotonic);
        }
    };
    var c: Ctx = .{ .hits = @splat(.init(0)) };
    for (0..200) |_| run(4, 64, &c, Ctx.part);
    for (&c.hits) |*h| try std.testing.expectEqual(@as(u32, 200), h.load(.monotonic));
}
