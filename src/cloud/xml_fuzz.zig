//! A mutation fuzzer of `xml.zig`.
//!
//!   zig run src/cloud/xml_fuzz.zig -- [--seconds N] [--seed N]
//!
//! Each round changes a small XML answer: a bit flip, a new byte, a
//! cut, a copy of a run, or a change of a length byte. The result goes
//! to `xml.parse`, which must end with a tree or an error, and never
//! with a crash. The test runs 10,000 inputs from a fixed seed.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Io = std.Io;
const xml = @import("xml.zig");

const seeds = [_][]const u8{
    "<a/>",
    "<a><b>text</b><c>more</c></a>",
    "<?xml version=\"1.0\"?><root><child attr=\"v\">text &amp; more</child></root>",
    "<a><![CDATA[<b>&]]></a>",
    "<s3:Key xmlns:s3=\"x\">a</s3:Key>",
    "<!-- before --><a x='1'>white space</a><?after?>",
};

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
                if (i + 1 < n) buf[i + 1] = r.int(u8);
            },
        }
    }
    return n;
}

fn runOnce(a: std.mem.Allocator, text: []const u8) void {
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    _ = xml.parse(arena.allocator(), text, .{}) catch {};
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const a = init.gpa;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var seconds: u64 = 10;
    var seed: u64 = 1;
    var k: usize = 1;
    while (k + 1 < args.len) : (k += 2) {
        const v = std.fmt.parseInt(u64, args[k + 1], 10) catch 0;
        if (std.mem.eql(u8, args[k], "--seconds")) {
            seconds = v;
        } else if (std.mem.eql(u8, args[k], "--seed")) {
            seed = v;
        } else {
            std.debug.print("usage: xml-fuzz [--seconds N] [--seed N]\n", .{});
            std.process.exit(2);
        }
    }
    var prng = std.Random.DefaultPrng.init(seed);
    const r = prng.random();
    const start = Io.Clock.awake.now(io);
    var buf: [4096]u8 = undefined;
    var rounds: u64 = 0;
    var parsed: u64 = 0;
    while (true) : (rounds += 1) {
        if (rounds % 4096 == 0) {
            const secs = @divFloor(start.untilNow(io, .awake).toNanoseconds(), std.time.ns_per_s);
            if (secs >= seconds) break;
        }
        const src = seeds[r.uintLessThan(usize, seeds.len)];
        @memcpy(buf[0..src.len], src);
        const n = mutate(r, &buf, src.len);
        var arena = std.heap.ArenaAllocator.init(a);
        if (xml.parse(arena.allocator(), buf[0..n], .{})) |_| {
            parsed += 1;
        } else |_| {}
        arena.deinit();
    }
    std.debug.print("{d} rounds, {d} parsed, {d} s\n", .{ rounds, parsed, seconds });
}

test "10,000 fuzz inputs from a fixed seed" {
    var prng = std.Random.DefaultPrng.init(0x7A74_636C);
    const r = prng.random();
    var buf: [4096]u8 = undefined;
    for (0..10_000) |round| {
        var n: usize = 0;
        if (round % 4 == 0) {
            n = r.uintLessThan(usize, buf.len);
            r.bytes(buf[0..n]);
        } else {
            const src = seeds[r.uintLessThan(usize, seeds.len)];
            @memcpy(buf[0..src.len], src);
            n = mutate(r, &buf, src.len);
        }
        runOnce(std.testing.allocator, buf[0..n]);
    }
}
