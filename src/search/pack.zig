//! Bit packing and varints for the segments of ztcl::search. pack writes
//! n values of b bits each, low bits first, through a 64-bit accumulator
//! that stores 4 bytes at a time. unpack reads each value with one
//! unaligned 64-bit load, so the input needs 8 readable bytes after its
//! end. getVar reads a LEB128 varint and gives null at the end of the
//! input or past 64 bits, for a segment that is not to be trusted.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

pub fn bitsFor(x: u32) u8 {
    return if (x == 0) 0 else @intCast(32 - @clz(x));
}

pub fn packedLen(n: usize, bits: u8) usize {
    return (n * bits + 7) / 8;
}

pub fn pack(vals: []const u32, bits: u8, out: [*]u8) usize {
    var acc: u64 = 0;
    var n: u7 = 0;
    var o: usize = 0;
    if (bits == 0) return 0;
    for (vals) |v| {
        acc |= @as(u64, v) << @intCast(n);
        n += @intCast(bits);
        if (n >= 32) {
            std.mem.writeInt(u32, out[o..][0..4], @truncate(acc), .little);
            o += 4;
            acc >>= 32;
            n -= 32;
        }
    }
    while (n > 0) {
        out[o] = @truncate(acc);
        o += 1;
        acc >>= 8;
        n -|= 8;
    }
    return o;
}

pub fn unpack(in: [*]const u8, n: usize, bits: u8, out: []u32) void {
    if (bits == 0) {
        @memset(out[0..n], 0);
        return;
    }
    const mask = (@as(u64, 1) << @intCast(bits)) - 1;
    var bit: usize = 0;
    for (0..n) |i| {
        const w = std.mem.readInt(u64, in[bit / 8 ..][0..8], .little);
        out[i] = @intCast((w >> @intCast(bit % 8)) & mask);
        bit += bits;
    }
}

pub fn putVar(out: [*]u8, v0: u64) usize {
    var v = v0;
    var o: usize = 0;
    while (v >= 0x80) : (v >>= 7) {
        out[o] = @as(u8, @truncate(v)) | 0x80;
        o += 1;
    }
    out[o] = @intCast(v);
    return o + 1;
}

pub fn getVar(in: []const u8, pos: *usize) ?u64 {
    var v: u64 = 0;
    var sh: u7 = 0;
    while (pos.* < in.len and sh < 64) {
        const c = in[pos.*];
        pos.* += 1;
        v |= @as(u64, c & 0x7F) << @intCast(sh);
        if (c < 0x80) return v;
        sh += 7;
    }
    return null;
}

test "search: pack and unpack" {
    var rng = std.Random.DefaultPrng.init(3);
    const r = rng.random();
    var vals: [300]u32 = undefined;
    var buf: [2000]u8 = @splat(0);
    var got: [300]u32 = undefined;
    for (0..33) |bits| {
        const b: u8 = @intCast(bits);
        for (&vals) |*v| v.* = if (b == 0) 0 else @intCast(r.int(u64) & ((@as(u64, 1) << @intCast(b)) - 1));
        const n = pack(&vals, b, &buf);
        try std.testing.expectEqual(packedLen(vals.len, b), n);
        unpack(&buf, vals.len, b, &got);
        try std.testing.expectEqualSlices(u32, &vals, &got);
    }
}

test "search: varints" {
    var buf: [10]u8 = undefined;
    for ([_]u64{ 0, 1, 127, 128, 300, 1 << 35, std.math.maxInt(u64) }) |v| {
        const n = putVar(&buf, v);
        var p: usize = 0;
        try std.testing.expectEqual(@as(?u64, v), getVar(buf[0..n], &p));
        try std.testing.expectEqual(n, p);
        p = 0;
        try std.testing.expectEqual(@as(?u64, null), getVar(buf[0 .. n - 1], &p));
    }
}
