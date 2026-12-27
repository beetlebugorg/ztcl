//! Tests of the metrics core (`metrics.zig`): the exact sums of many
//! threads, the error bound of the histogram, the limits of the
//! registry, and a snapshot while threads write.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const m = @import("metrics.zig");
const Histogram = m.Histogram;
const testing = std.testing;
const gpa = testing.allocator;

const Work = struct {
    r: *m.Registry,
    c: m.Counter,
    g: m.Gauge,
    h: m.Histogram,
    rounds: u32,
    /// Each round joins, records `per_round` times, and leaves.
    per_round: u32,
    failed: std.atomic.Value(bool) = .init(false),

    fn run(w: *Work, seed: u32) void {
        for (0..w.rounds) |_| {
            const l = w.r.join() catch return w.failed.store(true, .monotonic);
            defer w.r.leave(l);
            for (0..w.per_round) |i| {
                l.add(w.c, 3);
                w.g.add(if (i % 2 == 0) 2 else -1);
                l.record(w.h, i * seed);
            }
        }
    }
};

fn setUp(r: *m.Registry, rounds: u32, per_round: u32) !Work {
    return .{
        .r = r,
        .c = try r.counter(.{ .name = "work.done" }, &.{}),
        .g = try r.gauge(.{ .name = "work.level" }, &.{}),
        .h = try r.histogram(.{ .name = "work.time", .unit = "ns" }, &.{}),
        .rounds = rounds,
        .per_round = per_round,
    };
}

test "metrics: the counts of many threads sum exactly after the threads end" {
    if (builtin.single_threaded) return error.SkipZigTest;
    var r: m.Registry = try .init(gpa, .{ .cells = 1024 });
    defer r.deinit();
    var w = try setUp(&r, 5, 2000);
    const mine = try r.join();
    mine.add(w.c, 7);
    var threads: [8]std.Thread = undefined;
    for (&threads, 1..) |*t, i| t.* = try std.Thread.spawn(.{}, Work.run, .{ &w, @as(u32, @intCast(i)) });
    for (threads) |t| t.join();
    try testing.expect(!w.failed.load(.monotonic));

    var s = try r.snapshot(gpa);
    defer s.deinit();
    const n: u64 = 8 * 5 * 2000;
    try testing.expectEqual(3 * n + 7, s.find("work.done", &.{}).?.value.counter);
    try testing.expectEqual(@as(i64, n / 2), s.find("work.level", &.{}).?.value.gauge);
    const d = s.find("work.time", &.{}).?.value.histogram;
    try testing.expectEqual(n, d.count());
    // Each thread has 5 rounds of seed * (0 + 1 + ... + 1999).
    try testing.expectEqual(@as(u64, 36 * 5 * (1999 * 2000 / 2)), d.sum);

    // The end of the last thread changes no count.
    r.leave(mine);
    var s2 = try r.snapshot(gpa);
    defer s2.deinit();
    try testing.expectEqual(3 * n + 7, s2.find("work.done", &.{}).?.value.counter);
}

test "metrics: snapshots while threads write only grow, and their diffs sum to the total" {
    if (builtin.single_threaded) return error.SkipZigTest;
    var r: m.Registry = try .init(gpa, .{ .cells = 1024 });
    defer r.deinit();
    var w = try setUp(&r, 40, 5000);
    var prev = try r.snapshot(gpa);
    defer prev.deinit();
    var threads: [4]std.Thread = undefined;
    for (&threads, 1..) |*t, i| t.* = try std.Thread.spawn(.{}, Work.run, .{ &w, @as(u32, @intCast(i)) });

    const total: u64 = 4 * 40 * 5000;
    var counted: u64 = 0;
    var recorded: u64 = 0;
    var bad: usize = 0;
    var last = false;
    while (true) {
        var s = try r.snapshot(gpa);
        var d = try m.diff(gpa, &prev, &s);
        defer d.deinit();
        prev.deinit();
        prev = s;
        // The threads end at some time, so a failure is an error only
        // after the join.
        const step = d.find("work.done", &.{}).?.value.counter;
        const part = d.find("work.time", &.{}).?.value.histogram.count();
        if (step > 3 * total or part > total or step % 3 != 0) bad += 1;
        counted +%= step;
        recorded +%= part;
        // The sum has each value of the buckets.
        const all = s.find("work.time", &.{}).?.value.histogram;
        var low: u64 = 0;
        for (all.buckets, 0..) |n, b| low += n * Histogram.range(@intCast(b)).low;
        if (all.sum < low) bad += 1;
        if (last) break;
        if (counted == 3 * total or w.failed.load(.monotonic)) {
            for (threads) |t| t.join();
            last = true;
        }
    }
    try testing.expect(!w.failed.load(.monotonic));
    try testing.expectEqual(0, bad);
    try testing.expectEqual(3 * total, counted);
    try testing.expectEqual(total, recorded);
}

test "metrics: each value is in the range of its bucket, and the ranges touch" {
    var next: u64 = 0;
    for (0..Histogram.buckets) |i| {
        const b: u32 = @intCast(i);
        const x = Histogram.range(b);
        try testing.expectEqual(next, x.low);
        try testing.expectEqual(b, Histogram.bucketOf(x.low));
        try testing.expectEqual(b, Histogram.bucketOf(x.high));
        const mid = Histogram.middle(b);
        // The error of the middle, at both ends of the bucket.
        try testing.expect((mid - x.low) <= x.low >> (Histogram.sub_bits + 1));
        try testing.expect((x.high - mid) <= x.high >> (Histogram.sub_bits + 1));
        next = x.high +% 1;
    }
    // The last bucket ends at the largest u64.
    try testing.expectEqual(0, next);
}

test "metrics: a quantile stays in the error bound" {
    var r: m.Registry = try .init(gpa, .{ .cells = 4096 });
    defer r.deinit();
    const l = try r.join();
    defer r.leave(l);
    var prng: std.Random.DefaultPrng = .init(1299);
    const rnd = prng.random();
    const all = try gpa.alloc(u64, 20_000);
    defer gpa.free(all);
    for ([_]u6{ 0, 20, 44, 63 }, [_][]const u8{ "a", "b", "c", "d" }) |spread, name| {
        const h = try r.histogram(.{ .name = name }, &.{});
        for (all) |*v| {
            // A shift of a random size gives values of each power of 2.
            v.* = rnd.int(u64) >> rnd.intRangeAtMost(u6, 63 - spread, 63);
            l.record(h, v.*);
        }
        std.mem.sort(u64, all, {}, std.sort.asc(u64));
        var s = try r.snapshot(gpa);
        defer s.deinit();
        const d = s.find(name, &.{}).?.value.histogram;
        for ([_]f64{ 0, 0.001, 0.25, 0.5, 0.95, 0.99, 0.999, 1 }) |q| {
            const rank: usize = @intFromFloat(@max(1, @ceil(q * @as(f64, @floatFromInt(all.len)))));
            const want = all[rank - 1];
            const got = d.quantile(q).?;
            const off = @max(got, want) - @min(got, want);
            try testing.expect(off <= want >> (Histogram.sub_bits + 1));
        }
    }
    _ = try r.histogram(.{ .name = "empty" }, &.{});
    var s = try r.snapshot(gpa);
    defer s.deinit();
    try testing.expectEqual(null, s.find("empty", &.{}).?.value.histogram.quantile(0.5));
}

test "metrics: a full table gives an error, and the old series still count" {
    var r: m.Registry = try .init(gpa, .{ .series = 3, .cells = 500 });
    defer r.deinit();
    const l = try r.join();
    defer r.leave(l);
    const d: m.Desc = .{ .name = "hits", .labels = &.{"path"} };
    const a = try r.counter(d, &.{"/a"});
    _ = try r.histogram(.{ .name = "time" }, &.{});
    // 498 of 500 cells are in use.
    try testing.expectError(error.CellsFull, r.histogram(.{ .name = "size" }, &.{}));
    _ = try r.counter(d, &.{"/b"});
    try testing.expectError(error.SeriesFull, r.counter(d, &.{"/c"}));
    try testing.expectError(error.SeriesFull, r.gauge(.{ .name = "level" }, &.{}));
    try testing.expectEqualStrings("the table of metric series is full", m.message(error.SeriesFull));
    // A declared series needs no new place.
    const again = try r.counter(d, &.{"/a"});
    try testing.expectEqual(a, again);
    l.add(again, 2);
    var s = try r.snapshot(gpa);
    defer s.deinit();
    try testing.expectEqual(3, s.series.len);
    try testing.expectEqual(2, s.find("hits", &.{"/a"}).?.value.counter);
    try testing.expectEqual(0, s.find("hits", &.{"/b"}).?.value.counter);
}

test "metrics: a declaration checks the names, the labels, and the kind" {
    var r: m.Registry = try .init(gpa, .{ .cells = 1024 });
    defer r.deinit();
    const none = &[_][]const u8{};
    const long: [m.max_text + 1]u8 = @splat('v');
    _ = try r.counter(.{ .name = "hits", .unit = "calls", .labels = &.{ "a", "b" } }, &.{ "x", "yz" });
    // The parts of the key have a length, so these are two series.
    _ = try r.counter(.{ .name = "hits", .unit = "calls", .labels = &.{ "a", "b" } }, &.{ "xy", "z" });
    try testing.expectEqual(2, r.series.items.len);
    try testing.expectError(error.Mismatch, r.gauge(.{ .name = "hits", .unit = "calls", .labels = &.{ "a", "b" } }, &.{ "x", "yz" }));
    try testing.expectError(error.Mismatch, r.counter(.{ .name = "hits", .unit = "ns", .labels = &.{ "a", "b" } }, &.{ "x", "yz" }));
    try testing.expectError(error.Mismatch, r.counter(.{ .name = "hits", .unit = "calls" }, none));
    try testing.expectError(error.LabelCount, r.counter(.{ .name = "n", .labels = &.{"a"} }, none));
    try testing.expectError(error.BadLabel, r.counter(.{ .name = "n", .labels = &.{ "a", "a" } }, &.{ "1", "2" }));
    try testing.expectError(error.BadLabel, r.counter(.{ .name = "n", .labels = &.{"a.b"} }, &.{"1"}));
    for ([_][]const u8{ "", "1a", "_a", "a b", "a\n" }) |bad| {
        try testing.expectError(error.BadName, r.counter(.{ .name = bad }, none));
    }
    try testing.expectError(error.TooLong, r.counter(.{ .name = "n", .labels = &.{"a"} }, &.{&long}));
}

test "metrics: a diff has the change, and the wrong order is an error" {
    var r: m.Registry = try .init(gpa, .{ .cells = 1024 });
    defer r.deinit();
    const l = try r.join();
    defer r.leave(l);
    const c = try r.counter(.{ .name = "c" }, &.{});
    const h = try r.histogram(.{ .name = "h" }, &.{});
    const g = try r.gauge(.{ .name = "g" }, &.{});
    l.add(c, 5);
    l.record(h, 1000);
    g.set(10);
    var a = try r.snapshot(gpa);
    defer a.deinit();
    l.add(c, 6);
    l.record(h, 3);
    l.record(h, 4);
    g.set(-4);
    const late = try r.counter(.{ .name = "late" }, &.{});
    l.add(late, 9);
    var b = try r.snapshot(gpa);
    defer b.deinit();
    var d = try m.diff(gpa, &a, &b);
    defer d.deinit();
    try testing.expectEqual(6, d.find("c", &.{}).?.value.counter);
    try testing.expectEqual(-4, d.find("g", &.{}).?.value.gauge);
    try testing.expectEqual(9, d.find("late", &.{}).?.value.counter);
    const x = d.find("h", &.{}).?.value.histogram;
    try testing.expectEqual(2, x.count());
    try testing.expectEqual(7, x.sum);
    try testing.expectEqual(3, x.quantile(0.5).?);
    try testing.expectEqual(4, x.quantile(1).?);
    try testing.expectError(error.NotLater, m.diff(gpa, &b, &a));
    var other: m.Registry = try .init(gpa, .{ .cells = 1 });
    defer other.deinit();
    var o = try other.snapshot(gpa);
    defer o.deinit();
    try testing.expectError(error.NotLater, m.diff(gpa, &a, &o));
}

test "metrics: the blocks of two threads share no cache line" {
    var r: m.Registry = try .init(gpa, .{ .cells = 3 });
    defer r.deinit();
    const a = try r.join();
    defer r.leave(a);
    const b = try r.join();
    defer r.leave(b);
    try testing.expectEqual(0, @intFromPtr(a) % std.atomic.cache_line);
    try testing.expectEqual(0, @intFromPtr(b) % std.atomic.cache_line);
    const g1 = try r.gauge(.{ .name = "g1" }, &.{});
    const g2 = try r.gauge(.{ .name = "g2" }, &.{});
    const p1 = @intFromPtr(g1.shared);
    const p2 = @intFromPtr(g2.shared);
    try testing.expect(@max(p1, p2) - @min(p1, p2) >= std.atomic.cache_line);
}

fn declareAll(a: std.mem.Allocator) !void {
    var r: m.Registry = try .init(a, .{ .cells = 600 });
    defer r.deinit();
    const l = try r.join();
    defer r.leave(l);
    const c = try r.counter(.{ .name = "c", .labels = &.{"k"} }, &.{"v"});
    _ = try r.histogram(.{ .name = "h" }, &.{});
    _ = try r.gauge(.{ .name = "g" }, &.{});
    l.add(c, 1);
    var x = try r.snapshot(a);
    defer x.deinit();
    var d = try m.diff(a, &x, &x);
    defer d.deinit();
    try testing.expectEqual(0, d.find("c", &.{"v"}).?.value.counter);
}

test "metrics: each failed allocation leaves no leak" {
    try testing.checkAllAllocationFailures(gpa, declareAll, .{});
}
