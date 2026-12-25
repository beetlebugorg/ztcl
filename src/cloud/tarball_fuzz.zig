//! A mutation fuzzer of `unpack` in `tarball.zig`.
//!
//! Each round starts from a valid archive and changes bytes, cuts the
//! input, or copies a run. Some rounds use random bytes. The archive
//! goes to `unpack` with small limits, and again with `strict`. A result is freed, and an error
//! is ignored. The test runs 10,000 inputs from a fixed seed, so a
//! failure reproduces.
//!
//!   zig run src/cloud/tarball_fuzz.zig -- [--seconds N] [--seed N]
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Allocator = std.mem.Allocator;
const tarball = @import("tarball.zig");

const limits = [_]tarball.Limits{
    .{ .max_bytes = 1 << 20, .max_entries = 128 },
    .{ .max_bytes = 1 << 20, .max_entries = 128, .strict = true },
};

fn freeResult(a: Allocator, r: tarball.Result) void {
    for (r.entries) |e| {
        a.free(e.path);
        if (e.kind == .link) a.free(e.target);
    }
    a.free(r.entries);
    for (r.skipped) |p| a.free(p);
    a.free(r.skipped);
}

fn mutate(r: std.Random, buf: []u8, len: usize) usize {
    var n = len;
    const rounds = 1 + r.uintLessThan(usize, 4);
    for (0..rounds) |_| {
        if (n == 0) return 0;
        const i = r.uintLessThan(usize, n);
        switch (r.uintLessThan(u8, 5)) {
            0 => buf[i] ^= @as(u8, 1) << r.int(u3),
            1 => buf[i] = r.int(u8),
            2 => n = i,
            3 => {
                const j = r.uintLessThan(usize, n);
                const k = @min(r.uintLessThan(usize, 32) + 1, n - @max(i, j));
                var tmp: [32]u8 = undefined;
                @memcpy(tmp[0..k], buf[i..][0..k]);
                @memcpy(buf[j..][0..k], tmp[0..k]);
            },
            else => {
                const end = @min(n, i + 1 + r.uintLessThan(usize, 24));
                @memset(buf[i..end], 0);
            },
        }
    }
    return n;
}

fn round(r: std.Random, a: Allocator, buf: []u8, valid: []const u8) void {
    var n: usize = undefined;
    if (r.uintLessThan(u8, 4) == 0) {
        n = r.uintLessThan(usize, 2049);
        r.bytes(buf[0..n]);
    } else {
        @memcpy(buf[0..valid.len], valid);
        n = mutate(r, buf, valid.len);
    }
    for (limits) |lim| {
        if (tarball.unpack(a, buf[0..n], lim)) |res| {
            freeResult(a, res);
        } else |_| {}
    }
}

fn run(a: Allocator, count: usize, seed: u64) !void {
    const entries = [_]tarball.Entry{
        .{ .path = "a", .kind = .dir },
        .{ .path = "a/b.txt", .kind = .file, .data = "hi" },
        .{ .path = "run.sh", .kind = .file, .exec = true, .data = "#!/bin/sh\n" },
    };
    const valid = try tarball.pack(a, &entries, .{});
    defer a.free(valid);
    var prng = std.Random.DefaultPrng.init(seed);
    const r = prng.random();
    var buf: [8192]u8 = undefined;
    for (0..count) |_| round(r, a, &buf, valid);
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const a = init.gpa;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var seconds: u64 = 10;
    var seed: u64 = 1;
    var i: usize = 1;
    while (i + 1 < args.len) : (i += 2) {
        const v = std.fmt.parseInt(u64, args[i + 1], 10) catch 0;
        if (std.mem.eql(u8, args[i], "--seconds")) {
            seconds = v;
        } else if (std.mem.eql(u8, args[i], "--seed")) {
            seed = v;
        } else {
            std.debug.print("usage: tarball-fuzz [--seconds N] [--seed N]\n", .{});
            std.process.exit(2);
        }
    }
    const entries = [_]tarball.Entry{
        .{ .path = "a", .kind = .dir },
        .{ .path = "a/b.txt", .kind = .file, .data = "hi" },
        .{ .path = "run.sh", .kind = .file, .exec = true, .data = "#!/bin/sh\n" },
    };
    const valid = try tarball.pack(a, &entries, .{});
    defer a.free(valid);
    var prng = std.Random.DefaultPrng.init(seed);
    const r = prng.random();
    var buf: [8192]u8 = undefined;
    const start = std.Io.Clock.awake.now(io);
    var rounds: u64 = 0;
    while (true) : (rounds += 1) {
        if (rounds % 256 == 0) {
            const secs = @divFloor(start.untilNow(io, .awake).toNanoseconds(), std.time.ns_per_s);
            if (secs >= seconds) break;
        }
        round(r, a, &buf, valid);
    }
    std.debug.print("{d} rounds, {d} s\n", .{ rounds, seconds });
}

test "unpack fuzz from a fixed seed" {
    try run(std.testing.allocator, 10_000, 0x7a17);
}
