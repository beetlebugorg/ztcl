//! The Intel HEX form of a flash image, the input of avrdude and of the
//! bootloaders of the boards.
//!
//! A record is a line: `:`, the count of data bytes, the 16-bit address,
//! the type, the data, and a checksum, the two's complement of the sum
//! of the other bytes, each byte as two hex digits. `write` gives data
//! records (type 00) of 16 bytes, an extended linear address record
//! (type 04) before each 64 KB block past the first, and the end record
//! (type 01). `read` takes records of the types 00, 01, 02, 03, 04, and
//! 05, and checks each checksum.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

fn record(w: *std.Io.Writer, addr: u16, kind: u8, data: []const u8) std.Io.Writer.Error!void {
    var sum: u8 = @truncate(data.len);
    sum +%= @truncate(addr >> 8);
    sum +%= @truncate(addr);
    sum +%= kind;
    try w.print(":{X:0>2}{X:0>4}{X:0>2}", .{ data.len, addr, kind });
    for (data) |b| {
        try w.print("{X:0>2}", .{b});
        sum +%= b;
    }
    try w.print("{X:0>2}\n", .{0 -% sum});
}

/// Writes `bytes`, the image from address 0.
pub fn write(w: *std.Io.Writer, bytes: []const u8) std.Io.Writer.Error!void {
    var at: usize = 0;
    var block: usize = 0;
    while (at < bytes.len) {
        if (at >> 16 != block) {
            block = at >> 16;
            const b: u16 = @intCast(block);
            try record(w, 0, 4, &.{ @truncate(b >> 8), @truncate(b) });
        }
        // A record does not cross a 64 KB block.
        const end = @min(bytes.len, at + 16, (block + 1) << 16);
        try record(w, @truncate(at), 0, bytes[at..end]);
        at = end;
    }
    try record(w, 0, 1, &.{});
}

pub const ReadError = error{ Syntax, Checksum, Range, OutOfMemory };

/// Reads a HEX text into `out`, which the caller fills with 0xff first.
/// Returns the end of the highest byte.
pub fn read(text: []const u8, out: []u8) ReadError!usize {
    var base: usize = 0;
    var top: usize = 0;
    var lines = std.mem.tokenizeAny(u8, text, "\r\n");
    while (lines.next()) |line0| {
        const line = std.mem.trim(u8, line0, " \t");
        if (line.len == 0) continue;
        if (line[0] != ':' or line.len < 11 or (line.len - 1) % 2 != 0) return error.Syntax;
        var buf: [300]u8 = undefined;
        const n = (line.len - 1) / 2;
        if (n > buf.len) return error.Syntax;
        const raw = std.fmt.hexToBytes(buf[0..n], line[1..]) catch return error.Syntax;
        var sum: u8 = 0;
        for (raw) |b| sum +%= b;
        if (sum != 0) return error.Checksum;
        const count = raw[0];
        if (raw.len != @as(usize, count) + 5) return error.Syntax;
        const addr = @as(usize, raw[1]) << 8 | raw[2];
        const data = raw[4..][0..count];
        switch (raw[3]) {
            0 => {
                const at = base + addr;
                if (at + count > out.len) return error.Range;
                @memcpy(out[at..][0..count], data);
                top = @max(top, at + count);
            },
            1 => break,
            2 => base = (@as(usize, data[0]) << 8 | data[1]) << 4,
            4 => base = (@as(usize, data[0]) << 8 | data[1]) << 16,
            3, 5 => {},
            else => return error.Syntax,
        }
    }
    return top;
}

test "write and read a image past 64 KB" {
    const gpa = std.testing.allocator;
    const img = try gpa.alloc(u8, 0x10010);
    defer gpa.free(img);
    for (img, 0..) |*b, i| b.* = @truncate(i *% 7);
    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    try write(&aw.writer, img);
    const text = aw.written();
    try std.testing.expect(std.mem.startsWith(u8, text, ":10000000"));
    try std.testing.expect(std.mem.indexOf(u8, text, ":020000040001F9\n") != null);
    try std.testing.expect(std.mem.endsWith(u8, text, ":00000001FF\n"));
    const back = try gpa.alloc(u8, 0x20000);
    defer gpa.free(back);
    @memset(back, 0xff);
    try std.testing.expectEqual(@as(usize, 0x10010), try read(text, back));
    try std.testing.expectEqualSlices(u8, img, back[0..img.len]);
}

test "a bad checksum" {
    var out: [16]u8 = undefined;
    try std.testing.expectError(error.Checksum, read(":0100000000FE\n", &out));
    try std.testing.expectEqual(@as(usize, 1), try read(":0100000000FF\n:00000001FF\n", &out));
}
