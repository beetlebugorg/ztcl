//! A pool of jobs for cores that share memory and have no scheduler, and
//! the spin lock of their shared data.
//!
//! One core, the caller, opens a run: a job and a count. Each core that
//! has nothing to do calls `help`, which takes the next index with an
//! atomic add and runs the job for it, until no index is left. The caller
//! takes indexes too, so a run ends also when no core helps. No core has
//! to come, so a core that is busy with its own work never holds a run.
//!
//! A core that helps counts itself in `active` and then reads `open`
//! again. The caller closes `open` and then waits for `active` to be 0.
//! Each side writes its own word before it reads the word of the other,
//! in one order for all cores, so one of them sees the other: a late core
//! finds the run closed, or the caller waits for it. The job of the next
//! run is therefore never written while a core reads it.
//!
//! The file has no code for one CPU or board: `wake` is the caller's.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

pub const Job = *const fn (ctx: *anyopaque, index: u32) void;

/// A lock for short work. It is not fair, and a core must not take it
/// twice. No interrupt handler takes it.
pub const Spin = struct {
    held: std.atomic.Value(u32) = .init(0),

    pub fn lock(s: *Spin) void {
        while (!s.tryLock()) {
            while (s.held.load(.monotonic) != 0) std.atomic.spinLoopHint();
        }
    }

    pub fn tryLock(s: *Spin) bool {
        return s.held.swap(1, .acquire) == 0;
    }

    pub fn unlock(s: *Spin) void {
        s.held.store(0, .release);
    }
};

pub const Pool = struct {
    /// Wakes the cores that wait for a run.
    wake: *const fn () void,
    /// The caller of the run. A second caller does its jobs alone.
    caller: Spin = .{},
    open: std.atomic.Value(u32) = .init(0),
    active: std.atomic.Value(u32) = .init(0),
    next: std.atomic.Value(u32) = .init(0),
    job: Job = undefined,
    ctx: *anyopaque = undefined,
    count: u32 = 0,

    /// Calls `job(ctx, i)` one time for each i below COUNT, on this core
    /// and the cores that help, and returns when each call ended.
    pub fn run(p: *Pool, ctx: *anyopaque, job: Job, count: u32) void {
        if (count <= 1 or !p.caller.tryLock()) {
            for (0..count) |i| job(ctx, @intCast(i));
            return;
        }
        defer p.caller.unlock();
        p.job = job;
        p.ctx = ctx;
        p.count = count;
        p.next.store(0, .monotonic);
        p.open.store(1, .seq_cst);
        p.wake();
        _ = p.work();
        p.open.store(0, .seq_cst);
        while (p.active.load(.seq_cst) != 0) std.atomic.spinLoopHint();
    }

    /// Takes jobs of the open run. Gives false when there was no job.
    pub fn help(p: *Pool) bool {
        if (p.open.load(.monotonic) == 0) return false;
        _ = p.active.fetchAdd(1, .seq_cst);
        defer _ = p.active.fetchSub(1, .release);
        if (p.open.load(.seq_cst) == 0) return false;
        return p.work();
    }

    fn work(p: *Pool) bool {
        var did = false;
        while (true) {
            const i = p.next.fetchAdd(1, .monotonic);
            if (i >= p.count) return did;
            p.job(p.ctx, i);
            did = true;
        }
    }
};

const Hits = struct {
    n: [64]std.atomic.Value(u32) = @splat(.init(0)),

    fn job(ctx: *anyopaque, i: u32) void {
        const h: *Hits = @ptrCast(@alignCast(ctx));
        _ = h.n[i].fetchAdd(1, .monotonic);
    }
};

fn noWake() void {}

fn helper(p: *Pool, quit: *std.atomic.Value(bool)) void {
    while (!quit.load(.acquire)) {
        if (!p.help()) std.atomic.spinLoopHint();
    }
}

test "each job of a run goes to one core, also when the runs follow at once" {
    if (@import("builtin").single_threaded) return error.SkipZigTest;
    var p: Pool = .{ .wake = noWake };
    var quit: std.atomic.Value(bool) = .init(false);
    var cores: [3]std.Thread = undefined;
    for (&cores) |*c| c.* = try std.Thread.spawn(.{}, helper, .{ &p, &quit });
    defer {
        quit.store(true, .release);
        for (cores) |c| c.join();
    }
    for (0..20_000) |k| {
        // The results are on the stack of one turn: a late core would write
        // into the results of the next turn, and the counts would differ.
        var h: Hits = .{};
        const count: u32 = @intCast(k % 64 + 1);
        p.run(&h, Hits.job, count);
        for (h.n, 0..) |n, i| try std.testing.expectEqual(@as(u32, @intFromBool(i < count)), n.load(.monotonic));
    }
}

test "a run ends when no core helps, and a second caller works alone" {
    var p: Pool = .{ .wake = noWake };
    var h: Hits = .{};
    p.run(&h, Hits.job, 64);
    try std.testing.expect(!p.help());
    p.caller.lock();
    p.run(&h, Hits.job, 64);
    p.caller.unlock();
    for (h.n) |n| try std.testing.expectEqual(@as(u32, 2), n.load(.monotonic));
}
