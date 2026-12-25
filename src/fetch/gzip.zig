//! A gzip decoder (RFC 1952) with a limit of the output, for
//! `ztcl::fetch extract`.
//!
//! The deflate data goes through `inflate.zig`, which checks each read
//! and each write. The output buffer starts at four times the input and
//! doubles, up to the limit, and the decode goes on from the last whole
//! block (`inflateResume`). So a small input with a large output stops at
//! the limit, and the memory never passes it. Each member of the file has
//! its own CRC-32 and length, and both are checked. Zero bytes after the
//! last member are padding, and other bytes there are an error.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Allocator = std.mem.Allocator;
const inflate = @import("inflate");

pub const Error = error{ OutOfMemory, TooLarge, Corrupt };

pub fn is(data: []const u8) bool {
    return data.len >= 2 and data[0] == 0x1f and data[1] == 0x8b;
}

/// The count of bytes of the header of the member at the start of `d`.
fn headLen(d: []const u8) error{Corrupt}!usize {
    if (d.len < 10 or !is(d) or d[2] != 8 or d[3] & 0xe0 != 0) return error.Corrupt;
    const flags = d[3];
    var p: usize = 10;
    if (flags & 4 != 0) {
        if (d.len < p + 2) return error.Corrupt;
        p += 2 + @as(usize, std.mem.readInt(u16, d[p..][0..2], .little));
    }
    for ([_]u8{ 8, 16 }) |bit| {
        if (flags & bit == 0) continue;
        if (p > d.len) return error.Corrupt;
        p = (std.mem.findScalarPos(u8, d, p, 0) orelse return error.Corrupt) + 1;
    }
    if (flags & 2 != 0) p += 2;
    if (p > d.len) return error.Corrupt;
    return p;
}

/// The data of each member of `data`, at most `max` bytes.
pub fn unpack(a: Allocator, data: []const u8, max: u64) Error![]u8 {
    const top = std.math.cast(usize, max) orelse std.math.maxInt(usize);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    try out.ensureTotalCapacityPrecise(a, @min(top, @max(data.len *| 4, 1024)));
    var rest = data;
    while (true) {
        rest = rest[try headLen(rest)..];
        const start = out.items.len;
        var mark: inflate.Mark = .{};
        const used = while (true) {
            const room = out.allocatedSlice()[start..@min(out.capacity, top)];
            const r = inflate.inflateResume(room, rest, &mark, std.math.maxInt(usize));
            const e = r.err orelse {
                out.items.len = start + r.n;
                break r.used;
            };
            if (e != error.TooLong) return error.Corrupt;
            if (out.capacity >= top) return error.TooLarge;
            // The copy to the larger buffer needs the output so far.
            out.items.len = start + mark.n;
            try out.ensureTotalCapacityPrecise(a, @min(top, @max(out.capacity *| 2, 1024)));
        };
        if (rest.len - used < 8) return error.Corrupt;
        const tail = rest[used..][0..8];
        const got = out.items[start..];
        if (std.mem.readInt(u32, tail[0..4], .little) != std.hash.Crc32.hash(got)) return error.Corrupt;
        if (std.mem.readInt(u32, tail[4..8], .little) != @as(u32, @truncate(got.len))) return error.Corrupt;
        rest = rest[used + 8 ..];
        if (std.mem.findNone(u8, rest, &.{0}) == null) return out.toOwnedSlice(a);
    }
}

const testing = std.testing;

fn pack(a: Allocator, text: []const u8) ![]u8 {
    var w: std.Io.Writer.Allocating = try .initCapacity(a, 1024);
    errdefer w.deinit();
    var window: [std.compress.flate.max_window_len]u8 = undefined;
    var c = try std.compress.flate.Compress.init(&w.writer, &window, .gzip, .default);
    try c.writer.writeAll(text);
    try c.finish();
    return w.toOwnedSlice();
}

test "gzip: members, padding, the limit, and bad data" {
    const a = testing.allocator;
    const zeros = try a.alloc(u8, 1 << 20);
    defer a.free(zeros);
    @memset(zeros, 0);
    const one = try pack(a, "hello");
    defer a.free(one);
    const bomb = try pack(a, zeros);
    defer a.free(bomb);
    try testing.expect(bomb.len < 4096);
    const two = try std.mem.concat(a, u8, &.{ one, bomb, "\x00\x00\x00" });
    defer a.free(two);

    const got = try unpack(a, two, 5 + (1 << 20));
    defer a.free(got);
    try testing.expectEqualStrings("hello", got[0..5]);
    try testing.expectEqualSlices(u8, zeros, got[5..]);
    // One byte less than the output, and a limit far below it.
    try testing.expectError(error.TooLarge, unpack(a, two, 4 + (1 << 20)));
    try testing.expectError(error.TooLarge, unpack(a, bomb, 100));
    try testing.expectError(error.TooLarge, unpack(a, one, 0));

    // Each cut and each changed byte of the trailer is an error.
    for (0..one.len) |n| try testing.expectError(error.Corrupt, unpack(a, one[0..n], 100));
    const bad = try a.dupe(u8, one);
    defer a.free(bad);
    for (one.len - 8..one.len) |i| {
        bad[i] ^= 1;
        try testing.expectError(error.Corrupt, unpack(a, bad, 100));
        bad[i] ^= 1;
    }
    const junk = try std.mem.concat(a, u8, &.{ one, "junk" });
    defer a.free(junk);
    try testing.expectError(error.Corrupt, unpack(a, junk, 100));
}
