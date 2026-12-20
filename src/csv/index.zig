//! The structural index of CSV text.
//!
//! The index reads the input 64 bytes at a time as an `@Vector(64, u8)`
//! and makes one bit mask of 64 bits for each class of byte: the quotes,
//! the separators, and the line feeds. The prefix XOR of the quote mask
//! sets each bit from an opening quote up to the byte before its closing
//! quote; a doubled quote closes and opens again, so its bytes stay
//! inside. The top bit of the prefix goes to the next block as a carry.
//! The separators and line feeds outside the quotes are the ends of the
//! fields, and their places go to an array of `u32`.
//!
//! The prefix XOR is six shifts and XORs, so each target gives the same
//! bits with no carry-less multiply. `scalar` is the second form of the
//! index: a loop over the bytes with the same result. The tests compare
//! the two forms.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

const V = @Vector(64, u8);

/// The bytes of the classes of a dialect.
pub const Dialect = struct { sep: u8 = ',', quote: u8 = '"' };

fn mask(block: V, c: u8) u64 {
    return @bitCast(block == @as(V, @splat(c)));
}

fn prefixXor(x0: u64) u64 {
    var x = x0;
    x ^= x << 1;
    x ^= x << 2;
    x ^= x << 4;
    x ^= x << 8;
    x ^= x << 16;
    x ^= x << 32;
    return x;
}

/// The state of the index between blocks.
pub const Indexer = struct {
    d: Dialect,
    /// All ones when the next block starts inside quotes.
    inside: u64 = 0,

    /// Adds the ends of the fields of one block of 64 bytes at `base`.
    pub fn block(ix: *Indexer, bytes: *const [64]u8, base: u32, out: *std.ArrayList(u32), a: std.mem.Allocator) !void {
        const b: V = bytes.*;
        const q = mask(b, ix.d.quote);
        const in = prefixXor(q) ^ ix.inside;
        ix.inside = 0 -% (in >> 63);
        var ends = (mask(b, ix.d.sep) | mask(b, '\n')) & ~in;
        try out.ensureUnusedCapacity(a, @popCount(ends));
        while (ends != 0) : (ends &= ends - 1) out.appendAssumeCapacity(base + @ctz(ends));
    }
};

/// The ends of the fields of `input`, outside the quotes. Gives true
/// when the input ends inside quotes.
pub fn index(a: std.mem.Allocator, input: []const u8, d: Dialect, out: *std.ArrayList(u32)) !bool {
    var ix: Indexer = .{ .d = d };
    var i: usize = 0;
    while (i + 64 <= input.len) : (i += 64) try ix.block(input[i..][0..64], @intCast(i), out, a);
    if (i < input.len) {
        // The tail, padded with a byte of no class.
        var pad: [64]u8 = @splat(if (d.sep == 0 or d.quote == 0) 1 else 0);
        @memcpy(pad[0 .. input.len - i], input[i..]);
        try ix.block(&pad, @intCast(i), out, a);
    }
    return ix.inside != 0;
}

/// The same index with a loop over the bytes.
pub fn scalar(a: std.mem.Allocator, input: []const u8, d: Dialect, out: *std.ArrayList(u32)) !bool {
    var in = false;
    for (input, 0..) |c, i| {
        if (c == d.quote) {
            in = !in;
        } else if (!in and (c == d.sep or c == '\n')) {
            try out.append(a, @intCast(i));
        }
    }
    return in;
}

test "csv index: the vector form and the scalar form agree on generated inputs (#1593)" {
    const a = std.testing.allocator;
    var prng = std.Random.DefaultPrng.init(1593);
    const r = prng.random();
    const alphabet = "a,\"\n\r x";
    var buf: [300]u8 = undefined;
    var v: std.ArrayList(u32) = .empty;
    defer v.deinit(a);
    var s: std.ArrayList(u32) = .empty;
    defer s.deinit(a);
    for (0..20000) |n| {
        const len = n % buf.len;
        for (buf[0..len]) |*c| c.* = alphabet[r.uintLessThan(usize, alphabet.len)];
        // A quote, a separator, and a line feed at each place of a block.
        if (len > 0) buf[n % len] = "\",\n"[n % 3];
        v.clearRetainingCapacity();
        s.clearRetainingCapacity();
        const iv = try index(a, buf[0..len], .{}, &v);
        const is = try scalar(a, buf[0..len], .{}, &s);
        try std.testing.expectEqual(is, iv);
        try std.testing.expectEqualSlices(u32, s.items, v.items);
    }
}
