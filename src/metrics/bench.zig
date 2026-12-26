//! The benchmark of the metrics core: `zig build metrics-bench`, and a
//! part of `zig build bench`.
//!
//! Each line is the CPU time of one record, as the lowest and the median
//! time of 9 runs of 10 million records. The empty loop shows the cost of
//! the loop. A line with 4 threads gives the time of one record of one
//! thread while the 4 threads run. The shared atomic add is the form
//! that the design does not use. The lines of the snapshot and of the
//! clock are for the budget of a reader and of a timer.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Io = std.Io;
const m = @import("metrics.zig");

const records = 10_000_000;
const runs = 9;
const writers = 4;

const Case = enum { empty, counter, counters8, tls, histogram, histogram_same, gauge_add, shared_add, clock };

threadlocal var tls_local: *m.Local = undefined;

const Ctx = struct {
    io: Io,
    counters: [8]m.Counter,
    hist: m.Histogram,
    gauge: m.Gauge,
    /// Values of each power of 2 up to 2^40, such as nanoseconds.
    values: [4096]u64,
    shared: u64 align(std.atomic.cache_line) = 0,

    fn cpu(c: *Ctx) u64 {
        return @intCast(Io.Clock.cpu_thread.now(c.io).nanoseconds);
    }

    /// The nanoseconds of `records` records.
    fn run(c: *Ctx, l: *m.Local, comptime case: Case) u64 {
        tls_local = l;
        const t0 = c.cpu();
        for (0..records) |i| {
            switch (case) {
                .empty => {},
                .counter => l.add(c.counters[0], 1),
                .counters8 => l.add(c.counters[i & 7], 1),
                .tls => tls_local.add(c.counters[0], 1),
                .histogram => l.record(c.hist, c.values[i & 4095]),
                .histogram_same => l.record(c.hist, c.values[0]),
                .gauge_add => c.gauge.add(1),
                .shared_add => _ = @atomicRmw(u64, &c.shared, .Add, 1, .monotonic),
                .clock => std.mem.doNotOptimizeAway(Io.Clock.awake.now(c.io)),
            }
            // The compiler cannot keep a cell or a handle in a register.
            asm volatile ("" ::: .{ .memory = true });
        }
        return c.cpu() - t0;
    }

    fn worker(c: *Ctx, r: *m.Registry, ready: *std.atomic.Value(u32), comptime case: Case, out: *u64) void {
        const l = r.join() catch @panic("out of memory");
        defer r.leave(l);
        // The threads start their loops at the same time.
        _ = ready.fetchAdd(1, .acq_rel);
        while (ready.load(.acquire) < writers) std.atomic.spinLoopHint();
        out.* = c.run(l, case);
    }
};

fn show(out: *Io.Writer, name: []const u8, ns: []u64, per: f64, unit: []const u8) !void {
    std.mem.sort(u64, ns, {}, std.sort.asc(u64));
    const f = struct {
        fn of(v: u64, p: f64) f64 {
            return @as(f64, @floatFromInt(v)) / p;
        }
    };
    try out.print("{s:<44} {d:>7.2} {d:>7.2} {s}\n", .{ name, f.of(ns[0], per), f.of(ns[ns.len / 2], per), unit });
    try out.flush();
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    var buf: [1024]u8 = undefined;
    var w: Io.File.Writer = .init(.stdout(), init.io, &buf);
    const out = &w.interface;

    var r: m.Registry = try .init(gpa, .{});
    defer r.deinit();
    const c = try gpa.create(Ctx);
    defer gpa.destroy(c);
    c.io = init.io;
    c.shared = 0;
    for (&c.counters, 0..) |*x, i| {
        var name: [8]u8 = undefined;
        x.* = try r.counter(.{ .name = try std.fmt.bufPrint(&name, "c{d}", .{i}) }, &.{});
    }
    c.hist = try r.histogram(.{ .name = "h", .unit = "ns" }, &.{});
    c.gauge = try r.gauge(.{ .name = "g" }, &.{});
    var prng: std.Random.DefaultPrng = .init(1);
    for (&c.values) |*v| v.* = prng.random().int(u64) >> prng.random().intRangeAtMost(u6, 24, 63);

    try out.print("{s:<44} {s:>7} {s:>7}\n", .{ "", "lowest", "median" });
    const l = try r.join();
    defer r.leave(l);
    var ns: [runs]u64 = undefined;
    inline for (.{
        .{ Case.empty, "empty loop" },
        .{ Case.counter, "counter" },
        .{ Case.counters8, "counter, 8 counters in turn" },
        .{ Case.tls, "counter, the block from a threadlocal" },
        .{ Case.histogram, "histogram, 4,096 values in turn" },
        .{ Case.histogram_same, "histogram, one value" },
        .{ Case.gauge_add, "gauge add" },
        .{ Case.shared_add, "shared atomic add (not used)" },
        .{ Case.clock, "one read of the clock" },
    }) |x| {
        for (&ns) |*t| t.* = c.run(l, x[0]);
        try show(out, x[1], &ns, records, "ns");
    }
    inline for (.{
        .{ Case.counter, "counter, 4 threads" },
        .{ Case.histogram, "histogram, 4 threads" },
        .{ Case.shared_add, "shared atomic add, 4 threads (not used)" },
    }) |x| {
        var each: [3 * writers]u64 = undefined;
        for (0..3) |round| {
            var ready: std.atomic.Value(u32) = .init(0);
            var threads: [writers]std.Thread = undefined;
            for (&threads, each[round * writers ..][0..writers]) |*t, *e| t.* = try std.Thread.spawn(.{}, Ctx.worker, .{ c, &r, &ready, x[0], e });
            for (threads) |t| t.join();
        }
        try show(out, x[1], &each, records, "ns");
    }

    // A registry with each default cell in use, and 4 more threads.
    var i: usize = 0;
    while (true) : (i += 1) {
        var name: [8]u8 = undefined;
        _ = r.histogram(.{ .name = try std.fmt.bufPrint(&name, "h{d}", .{i}) }, &.{}) catch break;
    }
    var more: [writers]*m.Local = undefined;
    for (&more) |*x| x.* = try r.join();
    defer for (more) |x| r.leave(x);
    for (&ns) |*t| {
        const t0 = c.cpu();
        for (0..100) |_| {
            var s = try r.snapshot(gpa);
            s.deinit();
        }
        t.* = c.cpu() - t0;
    }
    try show(out, "snapshot of 5 threads, 8,192 cells", &ns, 100 * std.time.ns_per_us, "us");
}
