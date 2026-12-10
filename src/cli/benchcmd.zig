//! `ztcl bench`: a benchmark runner, in the style of `go test -bench`.
//!
//!   ztcl bench ?ztcl flags? ?-run PATTERN? ?-count N? ?-time DURATION?
//!              ?-json? ?-compare OLD.json? ?FILE ...?
//!
//! The `ztcl` program (`main.zig`) runs each file, and then each proc of the
//! global namespace whose name starts with `bench`, in the order of the
//! names. With no file, the files are the `*_bench.tcl` files of the
//! working folder. The `ztcl` program flags, such as `--allow` and `--mem`, are
//! the flags of `ztcl FILE`.
//!
//! One run of a proc calls it N times in a Tcl loop and takes the time
//! and the compute units of the loop. The first runs find N: N starts at
//! 1 and grows until one run is as long as `-time` (1 s by default), as
//! `nextCount` says. `-count` then gives the count of the runs that the
//! output has, each with that N. `-run` keeps the procs whose names match
//! a regular expression.
//!
//! The text form is one line for each run: the name, N, the time of one
//! call, and the compute units of one call. `-json` gives one JSON array
//! with an object for each run. `-compare OLD.json` reads such an array
//! and prints, for each name of both sets, the mean time of the two sets
//! and the change in percent. With 2 or more runs on each side, the line
//! has the half width of a 95 % interval of the change, from the standard
//! error of the difference of the means and the normal quantile 1.96.
//! The interval is too narrow for a small count of runs, where a t
//! quantile is larger.
//!
//! This file has the parts with no interpreter and no clock: the flags,
//! the growth of N, and the three forms of the output.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Options = struct {
    /// A regular expression for the names, or null for each `bench` proc.
    run: ?[]const u8 = null,
    count: u32 = 1,
    /// The time of one run that the search of N wants, in nanoseconds.
    time_ns: u64 = std.time.ns_per_s,
    json: bool = false,
    compare: ?[]const u8 = null,
};

pub const usage = "usage: ztcl bench ?ztcl flags? ?-run PATTERN? ?-count N? ?-time DURATION? ?-json? ?-compare OLD.json? ?FILE ...?\n";

pub const ParseError = error{Usage} || Allocator.Error;

/// Takes the flags of `ztcl bench` out of the words after `bench`. The
/// words that stay, in memory of `a`, are the `ztcl` program flags and the
/// files.
pub fn parse(a: Allocator, words: []const []const u8, o: *Options) ParseError![]const []const u8 {
    var rest: std.ArrayList([]const u8) = .empty;
    var i: usize = 0;
    while (i < words.len) : (i += 1) {
        const w = words[i];
        const eql = std.mem.eql;
        if (eql(u8, w, "-json")) {
            o.json = true;
            continue;
        }
        const takes_value = eql(u8, w, "-run") or eql(u8, w, "-count") or eql(u8, w, "-time") or eql(u8, w, "-compare");
        if (!takes_value) {
            // One dash and a letter is a flag of `bench`: the `ztcl` program
            // flags have two dashes.
            if (w.len > 1 and w[0] == '-' and w[1] != '-') return error.Usage;
            try rest.append(a, w);
            continue;
        }
        if (i + 1 >= words.len) return error.Usage;
        i += 1;
        const v = words[i];
        if (eql(u8, w, "-run")) {
            o.run = v;
        } else if (eql(u8, w, "-compare")) {
            o.compare = v;
        } else if (eql(u8, w, "-count")) {
            o.count = std.fmt.parseInt(u32, v, 10) catch return error.Usage;
            if (o.count == 0) return error.Usage;
        } else {
            o.time_ns = duration(v) orelse return error.Usage;
        }
    }
    return rest.items;
}

/// A duration such as `2s`, `1.5s`, `100ms`, `250us`, or `500ns`, in
/// nanoseconds. Null for another text, and for a time of 0.
pub fn duration(text: []const u8) ?u64 {
    const units = [_]struct { name: []const u8, ns: f64 }{
        .{ .name = "ns", .ns = 1 },
        .{ .name = "us", .ns = 1e3 },
        .{ .name = "ms", .ns = 1e6 },
        .{ .name = "s", .ns = 1e9 },
    };
    for (units) |u| {
        if (!std.mem.endsWith(u8, text, u.name)) continue;
        const n = std.fmt.parseFloat(f64, text[0 .. text.len - u.name.len]) catch return null;
        const ns = n * u.ns;
        if (!(ns >= 1) or ns > 3.6e12) return null;
        return @intFromFloat(ns);
    }
    return null;
}

/// The count of calls of the next run of the search, after a run of `n`
/// calls took `took_ns`: the count that fills `want_ns` at the same
/// speed and one fifth more, at least 2 times `n`, at most 100 times
/// `n`, and at most 1,000,000,000.
pub fn nextCount(n: u64, took_ns: u64, want_ns: u64) u64 {
    const limit: u64 = 1_000_000_000;
    const per_call = @as(f64, @floatFromInt(@max(took_ns, 1))) / @as(f64, @floatFromInt(n));
    const fill = @as(f64, @floatFromInt(want_ns)) / per_call * 1.2;
    const low: f64 = @floatFromInt(n * 2);
    const high: f64 = @floatFromInt(n * 100);
    const next = std.math.clamp(fill, low, high);
    return @intFromFloat(@min(next, @as(f64, @floatFromInt(limit))));
}

/// One run of a proc: N calls, with the time and the compute units of
/// one call.
pub const Run = struct {
    name: []const u8,
    n: u64,
    ns: f64,
    units: f64,
};

/// The line of a run: `NAME  N  TIME ns/op  UNITS units/op`.
pub fn line(a: Allocator, r: Run) Allocator.Error![]u8 {
    return std.fmt.allocPrint(a, "{s: <20} {d: >8} {d: >11.1} ns/op {d: >9.1} units/op\n", .{ r.name, r.n, r.ns, r.units });
}

/// The runs as one JSON array.
pub fn json(a: Allocator, runs: []const Run) Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.append(a, '[');
    for (runs, 0..) |r, i| {
        if (i > 0) try out.append(a, ',');
        try out.appendSlice(a, "\n {\"name\":\"");
        for (r.name) |c| switch (c) {
            '"' => try out.appendSlice(a, "\\\""),
            '\\' => try out.appendSlice(a, "\\\\"),
            0...0x1f => try out.print(a, "\\u{x:0>4}", .{c}),
            else => try out.append(a, c),
        };
        try out.print(a, "\",\"n\":{d},\"ns_per_op\":{d:.3},\"units_per_op\":{d:.3}}}", .{ r.n, r.ns, r.units });
    }
    try out.appendSlice(a, "\n]\n");
    return out.items;
}

/// The runs of the text of `json`, in memory of `a`.
pub fn fromJson(a: Allocator, text: []const u8) error{ BadJson, OutOfMemory }![]Run {
    const Row = struct { name: []const u8, n: u64, ns_per_op: f64, units_per_op: f64 };
    const rows = std.json.parseFromSliceLeaky([]Row, a, text, .{ .ignore_unknown_fields = true }) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.BadJson,
    };
    const runs = try a.alloc(Run, rows.len);
    for (rows, runs) |row, *r| r.* = .{ .name = row.name, .n = row.n, .ns = row.ns_per_op, .units = row.units_per_op };
    return runs;
}

const Stat = struct { count: usize = 0, mean: f64 = 0, variance: f64 = 0 };

/// The count, the mean, and the sample variance of the times of the
/// runs of one name.
fn stat(runs: []const Run, name: []const u8) Stat {
    var s: Stat = .{};
    var sum: f64 = 0;
    for (runs) |r| {
        if (!std.mem.eql(u8, r.name, name)) continue;
        s.count += 1;
        sum += r.ns;
    }
    if (s.count == 0) return s;
    s.mean = sum / @as(f64, @floatFromInt(s.count));
    if (s.count < 2) return s;
    var squares: f64 = 0;
    for (runs) |r| {
        if (std.mem.eql(u8, r.name, name)) squares += (r.ns - s.mean) * (r.ns - s.mean);
    }
    s.variance = squares / @as(f64, @floatFromInt(s.count - 1));
    return s;
}

/// The table of `-compare`: for each name of `new` that `old` has too,
/// in the order of `new`, the two mean times and the change in percent.
/// With 2 or more runs on each side, the line has the half width of the
/// 95 % interval of the change.
pub fn compare(a: Allocator, old: []const Run, new: []const Run) Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.print(a, "{s: <24} {s: >12} {s: >12} {s: >10}\n", .{ "name", "old ns/op", "new ns/op", "change" });
    for (new, 0..) |r, i| {
        // Each name one time, at its first run.
        const seen = for (new[0..i]) |p| {
            if (std.mem.eql(u8, p.name, r.name)) break true;
        } else false;
        if (seen) continue;
        const o = stat(old, r.name);
        if (o.count == 0 or o.mean == 0) continue;
        const n = stat(new, r.name);
        const change = (n.mean - o.mean) / o.mean * 100;
        const percent = try std.fmt.allocPrint(a, "{s}{d:.1}%", .{ if (change >= 0) "+" else "-", @abs(change) });
        try out.print(a, "{s: <24} {d: >12.1} {d: >12.1} {s: >10}", .{ r.name, o.mean, n.mean, percent });
        if (o.count >= 2 and n.count >= 2) {
            const se = @sqrt(o.variance / @as(f64, @floatFromInt(o.count)) + n.variance / @as(f64, @floatFromInt(n.count)));
            try out.print(a, " ±{d:.1}%", .{1.96 * se / o.mean * 100});
        }
        try out.append(a, '\n');
    }
    return out.items;
}

test "benchcmd: the flags, the durations, and the growth of the count" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var o: Options = .{};
    const rest = try parse(a, &.{ "--allow", "clock", "-run", "^benchA", "-count", "3", "x_bench.tcl", "-time", "100ms", "-json", "-compare", "old.json" }, &o);
    try std.testing.expectEqual(@as(usize, 3), rest.len);
    try std.testing.expectEqualStrings("--allow", rest[0]);
    try std.testing.expectEqualStrings("x_bench.tcl", rest[2]);
    try std.testing.expectEqualStrings("^benchA", o.run.?);
    try std.testing.expectEqual(@as(u32, 3), o.count);
    try std.testing.expectEqual(@as(u64, 100_000_000), o.time_ns);
    try std.testing.expect(o.json);
    try std.testing.expectEqualStrings("old.json", o.compare.?);
    for ([_][]const []const u8{ &.{"-bogus"}, &.{"-count"}, &.{ "-count", "0" }, &.{ "-count", "x" }, &.{ "-time", "fast" }, &.{ "-time", "0s" } }) |bad| {
        var x: Options = .{};
        try std.testing.expectError(error.Usage, parse(a, bad, &x));
    }
    try std.testing.expectEqual(@as(?u64, 2_000_000_000), duration("2s"));
    try std.testing.expectEqual(@as(?u64, 1_500_000_000), duration("1.5s"));
    try std.testing.expectEqual(@as(?u64, 250_000), duration("250us"));
    try std.testing.expectEqual(@as(?u64, 500), duration("500ns"));
    try std.testing.expectEqual(@as(?u64, null), duration("5"));
    try std.testing.expectEqual(@as(?u64, null), duration("-1s"));
    // 1 call in 1 ms, for 1 s: 1,200 calls fill the time, and the limit
    // of one step is 100 times the count.
    try std.testing.expectEqual(@as(u64, 100), nextCount(1, 1_000_000, 1_000_000_000));
    try std.testing.expectEqual(@as(u64, 1200), nextCount(100, 100_000_000, 1_000_000_000));
    // A run that is long already still grows 2 times.
    try std.testing.expectEqual(@as(u64, 20), nextCount(10, 900_000_000, 1_000_000_000));
    try std.testing.expectEqual(@as(u64, 1_000_000_000), nextCount(900_000_000, 1, 1_000_000_000));
}

test "benchcmd: the line, the JSON form, and the comparison" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const runs = [_]Run{
        .{ .name = "benchAdd", .n = 1000, .ns = 110, .units = 12 },
        .{ .name = "benchAdd", .n = 1000, .ns = 130, .units = 12 },
        .{ .name = "bench\"x", .n = 5, .ns = 2.5, .units = 3 },
    };
    try std.testing.expectEqualStrings("benchAdd                 1000       110.0 ns/op      12.0 units/op\n", try line(a, runs[0]));
    const text = try json(a, &runs);
    const back = try fromJson(a, text);
    try std.testing.expectEqual(@as(usize, 3), back.len);
    try std.testing.expectEqualStrings("bench\"x", back[2].name);
    try std.testing.expectEqual(@as(u64, 1000), back[0].n);
    try std.testing.expectEqual(@as(f64, 130), back[1].ns);
    try std.testing.expectError(error.BadJson, fromJson(a, "{\"name\":1}"));
    // The old set: 90 and 110 (mean 100, variance 200). The new set: 110
    // and 130 (mean 120, variance 200). The change is +20 %, the standard
    // error is sqrt(200/2 + 200/2) = 14.14, and 1.96 times it is 27.7 %
    // of the old mean.
    const old = [_]Run{
        .{ .name = "benchAdd", .n = 1000, .ns = 90, .units = 12 },
        .{ .name = "benchAdd", .n = 1000, .ns = 110, .units = 12 },
        .{ .name = "benchGone", .n = 1, .ns = 1, .units = 1 },
    };
    const table = try compare(a, &old, &runs);
    var lines = std.mem.tokenizeScalar(u8, table, '\n');
    _ = lines.next();
    try std.testing.expectEqualStrings("benchAdd                          100.0          120.0     +20.0% ±27.7%", lines.next().?);
    // A name of one set only has no line.
    try std.testing.expect(lines.next() == null);
    // One run on a side gives no interval.
    const one = try compare(a, old[0..1], runs[0..1]);
    try std.testing.expect(std.mem.indexOf(u8, one, "+22.2%\n") != null);
}
