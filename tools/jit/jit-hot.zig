//! The hot machine code of the JIT, from samples of `perf`.
//!
//! The input is the folder of `ztcl --jit-dump DIR` and a file with one
//! sampled instruction address in hex on each line (`perf script -F ip`).
//! The dump has the bytes of each compiled function in `fn-N.bin` and its
//! address, its length, and its tier in `fn-N.at`. The tool puts each
//! sample in the function that holds its address, and decodes each
//! function with `x64_dis.zig`.
//!
//! A block is a run of machine instructions that ends after a branch or
//! before a branch target. The shape of a block is the text of its
//! instructions, with the target of each branch left out. The tool adds
//! the samples of the blocks of each shape over all functions, and
//! prints the shapes with the most samples, then the code of the hot
//! functions with the samples of each instruction. The shapes are the
//! input of `jit-search.zig`.
//!
//!     zig build jit-hot -- DIR IPS [DIR IPS ...] [--top N] [--code N]
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("ztcl");

const dis = tcl.jit.parts.x64_dis;
const Allocator = std.mem.Allocator;

const Line = struct { at: u32, len: u8, text: []const u8, full: []const u8, branch: bool, samples: u64 = 0 };

const Fn = struct {
    dir: []const u8,
    n: u32,
    addr: u64,
    len: u64,
    tier: u8,
    bytes: []const u8,
    lines: []Line = &.{},
    samples: u64 = 0,
};

fn lessAddr(_: void, x: Fn, y: Fn) bool {
    return x.addr < y.addr;
}

fn lessSamples(_: void, x: Fn, y: Fn) bool {
    return x.samples > y.samples;
}

/// The text of a line with the target of a branch left out.
fn shapeText(a: Allocator, ins: dis.Ins, bytes: []const u8, at: usize) ![]const u8 {
    const t = try dis.text(a, ins, bytes, at);
    if (ins.target != null) {
        if (std.mem.indexOfScalar(u8, t, ' ')) |sp| return t[0..sp];
    }
    return t;
}

fn decodeFn(a: Allocator, f: *Fn) !void {
    var out: std.ArrayList(Line) = .empty;
    var at: usize = 0;
    while (at < f.bytes.len) {
        const ins = dis.decode(a, f.bytes, at);
        const n: usize = @max(ins.len, 1);
        const branch = if (ins.row) |r| switch (r.f) {
            .jcc, .jmp_rel32, .jmp_r64, .jmp_m, .ret, .call_m, .call_r64 => true,
            else => false,
        } else true;
        try out.append(a, .{ .at = @intCast(at), .len = @intCast(n), .text = try shapeText(a, ins, f.bytes, at), .full = try dis.text(a, ins, f.bytes, at), .branch = branch });
        at += n;
    }
    f.lines = try out.toOwnedSlice(a);
}

/// The index of the line at offset `off` of `f`, by a binary search.
fn lineAt(f: *const Fn, off: u64) ?usize {
    var lo: usize = 0;
    var hi: usize = f.lines.len;
    while (lo < hi) {
        const mid = (lo + hi) / 2;
        const ln = f.lines[mid];
        if (off < ln.at) hi = mid else if (off >= ln.at + ln.len) lo = mid + 1 else return mid;
    }
    return null;
}

pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(a);
    var top: usize = 30;
    var show_code: usize = 4;
    var pairs: std.ArrayList([2][]const u8) = .empty;
    var k: usize = 1;
    while (k + 1 < args.len) : (k += 2) {
        if (std.mem.eql(u8, args[k], "--top")) {
            top = try std.fmt.parseInt(usize, args[k + 1], 10);
        } else if (std.mem.eql(u8, args[k], "--code")) {
            show_code = try std.fmt.parseInt(usize, args[k + 1], 10);
        } else try pairs.append(a, .{ args[k], args[k + 1] });
    }
    if (pairs.items.len == 0) {
        std.debug.print("usage: jit-hot DIR IPS [DIR IPS ...] [--top N] [--code N]\n", .{});
        return;
    }
    const cwd = std.Io.Dir.cwd();
    var all: std.ArrayList(Fn) = .empty;
    var total: u64 = 0;
    var in_jit: u64 = 0;
    var tier_samples: [3]u64 = @splat(0);
    for (pairs.items) |pair| {
        const dir = pair[0];
        var fns: std.ArrayList(Fn) = .empty;
        var n: u32 = 0;
        while (true) : (n += 1) {
            const at_path = try std.fmt.allocPrint(a, "{s}/fn-{d}.at", .{ dir, n });
            const at_text = cwd.readFileAlloc(io, at_path, a, .limited(256)) catch break;
            var it = std.mem.tokenizeAny(u8, at_text, " \n");
            const addr = try std.fmt.parseInt(u64, it.next() orelse continue, 16);
            const len = try std.fmt.parseInt(u64, it.next() orelse continue, 10);
            const tier = try std.fmt.parseInt(u8, it.next() orelse continue, 10);
            const bin_path = try std.fmt.allocPrint(a, "{s}/fn-{d}.bin", .{ dir, n });
            const bytes = try cwd.readFileAlloc(io, bin_path, a, .limited(64 << 20));
            var f: Fn = .{ .dir = dir, .n = n, .addr = addr, .len = len, .tier = tier, .bytes = bytes };
            try decodeFn(a, &f);
            try fns.append(a, f);
        }
        std.mem.sort(Fn, fns.items, {}, lessAddr);
        const ips = try cwd.readFileAlloc(io, pair[1], a, .limited(1 << 30));
        var lines = std.mem.tokenizeAny(u8, ips, "\n");
        while (lines.next()) |raw| {
            const t = std.mem.trim(u8, raw, " \t");
            const ip = std.fmt.parseInt(u64, t, 16) catch continue;
            total += 1;
            // The last function that starts at or before `ip`.
            var lo: usize = 0;
            var hi: usize = fns.items.len;
            while (lo < hi) {
                const mid = (lo + hi) / 2;
                if (fns.items[mid].addr <= ip) lo = mid + 1 else hi = mid;
            }
            if (lo == 0) continue;
            const f = &fns.items[lo - 1];
            if (ip >= f.addr + f.len) continue;
            const li = lineAt(f, ip - f.addr) orelse continue;
            f.lines[li].samples += 1;
            f.samples += 1;
            in_jit += 1;
            tier_samples[f.tier] += 1;
        }
        try all.appendSlice(a, fns.items);
    }
    const fns = &all;
    std.debug.print("samples: {d}, in JIT code: {d} (tier 1 {d}, tier 2 {d}), functions: {d}\n", .{ total, in_jit, tier_samples[1], tier_samples[2], fns.items.len });

    // The shapes of the blocks.
    var shapes: std.StringArrayHashMapUnmanaged(struct { samples: u64, count: u64, ins: u32 }) = .empty;
    for (fns.items) |*f| {
        var start: usize = 0;
        var targets: std.AutoHashMapUnmanaged(u32, void) = .empty;
        for (f.lines) |ln| {
            const ins = dis.decode(a, f.bytes, ln.at);
            if (ins.target) |tg| if (tg >= 0) try targets.put(a, @intCast(tg), {});
        }
        var i: usize = 0;
        while (i < f.lines.len) : (i += 1) {
            const last = i + 1 == f.lines.len or f.lines[i].branch or targets.contains(f.lines[i + 1].at);
            if (!last) continue;
            var key: std.ArrayList(u8) = .empty;
            var s: u64 = 0;
            for (f.lines[start .. i + 1]) |ln| {
                try key.appendSlice(a, ln.text);
                try key.appendSlice(a, " ; ");
                s += ln.samples;
            }
            const g = try shapes.getOrPut(a, key.items);
            if (!g.found_existing) g.value_ptr.* = .{ .samples = 0, .count = 0, .ins = @intCast(i + 1 - start) };
            g.value_ptr.samples += s;
            g.value_ptr.count += 1;
            start = i + 1;
        }
    }
    const Ctx = struct {
        v: []const @TypeOf(shapes.values()[0]),
        pub fn lessThan(c: @This(), x: usize, y: usize) bool {
            return c.v[x].samples > c.v[y].samples;
        }
    };
    shapes.sort(Ctx{ .v = shapes.values() });
    std.debug.print("\nblock shapes by samples (samples, % of JIT, static count, instructions):\n", .{});
    for (shapes.keys()[0..@min(top, shapes.count())], shapes.values()[0..@min(top, shapes.count())]) |key, v| {
        if (v.samples == 0) break;
        const pct = @as(f64, @floatFromInt(v.samples)) * 100.0 / @as(f64, @floatFromInt(@max(in_jit, 1)));
        std.debug.print("{d:>8} {d:>5.1}% x{d:<5} {d:>2}: {s}\n", .{ v.samples, pct, v.count, v.ins, key });
    }

    std.mem.sort(Fn, fns.items, {}, lessSamples);
    for (fns.items[0..@min(show_code, fns.items.len)]) |f| {
        if (f.samples == 0) break;
        std.debug.print("\n{s}/fn-{d} tier {d}, {d} bytes, {d} samples\n", .{ f.dir, f.n, f.tier, f.len, f.samples });
        // Only the lines near a sample.
        for (f.lines, 0..) |ln, i| {
            var near = false;
            const lo = i -| 3;
            const hi = @min(f.lines.len, i + 4);
            for (f.lines[lo..hi]) |o| near = near or o.samples * 200 >= f.samples;
            if (!near) continue;
            std.debug.print("  {x:>5} {d:>7}  {s}\n", .{ ln.at, ln.samples, ln.full });
        }
    }
}
