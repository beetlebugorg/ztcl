//! The PNG files of `ztcl::screen` (ztcl#2378): a writer of 8-bit RGBA
//! images, and a reader of the PNG files that a screenshot portal writes.
//!
//! The writer puts the signature, IHDR (color type 6, 8 bits), one IDAT
//! with the zlib form of the rows, and IEND. Each row has the filter Sub,
//! which shrinks the flat areas of a screen; the deflate is the one of the
//! Zig standard library at level 6.
//!
//! The reader takes the PNG of a system, which is not trusted: it checks
//! the CRC of each chunk, the size of the image against `max_pixels`, and
//! the length of each chunk against the bytes that are left. It reads
//! 8-bit gray, gray and alpha, RGB, and RGBA, with no interlace, joins the
//! IDAT chunks, inflates them with `inflate.zig`, undoes the five filters
//! of the PNG spec (section 9), and gives RGBA. Another form is
//! `error.Unsupported`.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const inflate = @import("inflate");
const flate = std.compress.flate;

pub const signature = "\x89PNG\r\n\x1a\n";

/// The largest image that the reader takes: 2^28 pixels, 1 GiB of RGBA.
pub const max_pixels: u64 = 1 << 28;

pub const Image = struct {
    width: u32,
    height: u32,
    /// Four bytes for each pixel, row by row, with no padding.
    rgba: []u8,
};

pub const ReadError = error{ OutOfMemory, BadData, Unsupported, TooLarge };

/// The PNG of an RGBA image of `w` by `h` pixels.
pub fn encode(a: std.mem.Allocator, w: u32, h: u32, rgba: []const u8) error{OutOfMemory}![]u8 {
    std.debug.assert(rgba.len == @as(usize, w) * h * 4);
    const stride = @as(usize, w) * 4;
    // The rows with their filter byte: Sub.
    const raw = try a.alloc(u8, (stride + 1) * h);
    defer a.free(raw);
    for (0..h) |y| {
        const src = rgba[y * stride ..][0..stride];
        const dst = raw[y * (stride + 1) ..][0 .. stride + 1];
        dst[0] = 1;
        for (src, 0..) |b, i| dst[1 + i] = if (i < 4) b else b -% src[i - 4];
    }
    var out: std.Io.Writer.Allocating = try std.Io.Writer.Allocating.initCapacity(a, raw.len / 4 + 128);
    errdefer out.deinit();
    const ww = &out.writer;
    ww.writeAll(signature) catch return error.OutOfMemory;
    var ihdr: [13]u8 = undefined;
    std.mem.writeInt(u32, ihdr[0..4], w, .big);
    std.mem.writeInt(u32, ihdr[4..8], h, .big);
    ihdr[8..13].* = .{ 8, 6, 0, 0, 0 };
    try chunk(ww, "IHDR", &ihdr);
    // IDAT: the zlib form of the rows.
    var z: std.Io.Writer.Allocating = try std.Io.Writer.Allocating.initCapacity(a, raw.len / 4 + 64);
    defer z.deinit();
    z.writer.writeAll(&.{ 0x78, 0x9c }) catch return error.OutOfMemory;
    const window = try a.alloc(u8, flate.max_window_len);
    defer a.free(window);
    var c = flate.Compress.init(&z.writer, window, .raw, .level_6) catch return error.OutOfMemory;
    c.writer.writeAll(raw) catch return error.OutOfMemory;
    c.finish() catch return error.OutOfMemory;
    var sum: [4]u8 = undefined;
    std.mem.writeInt(u32, &sum, std.hash.Adler32.hash(raw), .big);
    z.writer.writeAll(&sum) catch return error.OutOfMemory;
    try chunk(ww, "IDAT", z.written());
    try chunk(ww, "IEND", "");
    return out.toOwnedSlice() catch error.OutOfMemory;
}

fn chunk(ww: *std.Io.Writer, kind: *const [4]u8, data: []const u8) error{OutOfMemory}!void {
    var len: [4]u8 = undefined;
    std.mem.writeInt(u32, &len, @intCast(data.len), .big);
    var crc = std.hash.Crc32.init();
    crc.update(kind);
    crc.update(data);
    var sum: [4]u8 = undefined;
    std.mem.writeInt(u32, &sum, crc.final(), .big);
    ww.writeAll(&len) catch return error.OutOfMemory;
    ww.writeAll(kind) catch return error.OutOfMemory;
    ww.writeAll(data) catch return error.OutOfMemory;
    ww.writeAll(&sum) catch return error.OutOfMemory;
}

/// The RGBA image of the PNG file `data`.
pub fn decode(a: std.mem.Allocator, data: []const u8) ReadError!Image {
    if (!std.mem.startsWith(u8, data, signature)) return error.BadData;
    var p: usize = signature.len;
    var w: u32 = 0;
    var h: u32 = 0;
    var channels: usize = 0;
    var idat: std.ArrayList(u8) = .empty;
    defer idat.deinit(a);
    var seen_end = false;
    while (p < data.len) {
        if (data.len - p < 12) return error.BadData;
        const len = std.mem.readInt(u32, data[p..][0..4], .big);
        if (len > data.len - p - 12) return error.BadData;
        const kind = data[p + 4 ..][0..4];
        const body = data[p + 8 ..][0..len];
        var crc = std.hash.Crc32.init();
        crc.update(kind);
        crc.update(body);
        if (crc.final() != std.mem.readInt(u32, data[p + 8 + len ..][0..4], .big)) return error.BadData;
        p += 12 + len;
        if (std.mem.eql(u8, kind, "IHDR")) {
            if (len != 13) return error.BadData;
            w = std.mem.readInt(u32, body[0..4], .big);
            h = std.mem.readInt(u32, body[4..8], .big);
            if (w == 0 or h == 0) return error.BadData;
            if (@as(u64, w) * h > max_pixels) return error.TooLarge;
            if (body[8] != 8 or body[10] != 0 or body[11] != 0 or body[12] != 0) return error.Unsupported;
            channels = switch (body[9]) {
                0 => 1,
                4 => 2,
                2 => 3,
                6 => 4,
                else => return error.Unsupported,
            };
        } else if (std.mem.eql(u8, kind, "IDAT")) {
            if (channels == 0) return error.BadData;
            try idat.appendSlice(a, body);
        } else if (std.mem.eql(u8, kind, "IEND")) {
            seen_end = true;
            break;
        }
    }
    if (!seen_end or channels == 0 or idat.items.len < 6) return error.BadData;
    const stride = @as(usize, w) * channels;
    const raw = try a.alloc(u8, (stride + 1) * h);
    defer a.free(raw);
    // The zlib header has two bytes; the Adler-32 trailer is not read.
    const n = inflate.inflate(raw, idat.items[2..]) catch |e| return switch (e) {
        error.TooLong => error.BadData,
        else => error.BadData,
    };
    if (n != raw.len) return error.BadData;
    const rgba = try a.alloc(u8, @as(usize, w) * h * 4);
    errdefer a.free(rgba);
    var prev: []u8 = &.{};
    for (0..h) |y| {
        const row = raw[y * (stride + 1) ..][0 .. stride + 1];
        const cur = row[1..];
        try unfilter(row[0], cur, prev, channels);
        const dst = rgba[y * w * 4 ..][0 .. w * 4];
        for (0..w) |x| {
            const s = cur[x * channels ..][0..channels];
            dst[x * 4 ..][0..4].* = switch (channels) {
                1 => .{ s[0], s[0], s[0], 255 },
                2 => .{ s[0], s[0], s[0], s[1] },
                3 => .{ s[0], s[1], s[2], 255 },
                else => .{ s[0], s[1], s[2], s[3] },
            };
        }
        prev = cur;
    }
    return .{ .width = w, .height = h, .rgba = rgba };
}

/// Undoes the filter `f` of the row `cur`; `prev` is the row before it,
/// or empty for the first row.
fn unfilter(f: u8, cur: []u8, prev: []const u8, bpp: usize) error{BadData}!void {
    for (cur, 0..) |*b, i| {
        const left: u8 = if (i >= bpp) cur[i - bpp] else 0;
        const up: u8 = if (prev.len > 0) prev[i] else 0;
        const ul: u8 = if (prev.len > 0 and i >= bpp) prev[i - bpp] else 0;
        b.* +%= switch (f) {
            0 => 0,
            1 => left,
            2 => up,
            3 => @intCast((@as(u16, left) + up) / 2),
            4 => paeth(left, up, ul),
            else => return error.BadData,
        };
    }
}

fn paeth(a: u8, b: u8, c: u8) u8 {
    const p = @as(i16, a) + b - c;
    const pa = @abs(p - a);
    const pb = @abs(p - b);
    const pc = @abs(p - c);
    if (pa <= pb and pa <= pc) return a;
    if (pb <= pc) return b;
    return c;
}

/// The part `x y w h` of `img`, cut to the image. An empty part is null.
pub fn crop(a: std.mem.Allocator, img: Image, x: i64, y: i64, w: i64, h: i64) error{OutOfMemory}!?Image {
    const x0: u32 = @intCast(std.math.clamp(x, 0, img.width));
    const y0: u32 = @intCast(std.math.clamp(y, 0, img.height));
    const x1: u32 = @intCast(std.math.clamp(x +| w, 0, img.width));
    const y1: u32 = @intCast(std.math.clamp(y +| h, 0, img.height));
    if (x1 <= x0 or y1 <= y0) return null;
    const cw = x1 - x0;
    const ch = y1 - y0;
    const out = try a.alloc(u8, @as(usize, cw) * ch * 4);
    for (0..ch) |r| {
        const src = img.rgba[((y0 + r) * img.width + x0) * 4 ..][0 .. cw * 4];
        @memcpy(out[r * cw * 4 ..][0 .. cw * 4], src);
    }
    return .{ .width = cw, .height = ch, .rgba = out };
}

test "png: an image survives encode and decode, and a crop keeps its pixels" {
    const a = std.testing.allocator;
    var px: [5 * 3 * 4]u8 = undefined;
    for (&px, 0..) |*b, i| b.* = @truncate(i * 37 + 11);
    const file = try encode(a, 5, 3, &px);
    defer a.free(file);
    try std.testing.expect(std.mem.startsWith(u8, file, signature));
    const img = try decode(a, file);
    defer a.free(img.rgba);
    try std.testing.expectEqual(@as(u32, 5), img.width);
    try std.testing.expectEqualSlices(u8, &px, img.rgba);
    const part = (try crop(a, img, 3, 1, 10, 10)).?;
    defer a.free(part.rgba);
    try std.testing.expectEqual(@as(u32, 2), part.width);
    try std.testing.expectEqual(@as(u32, 2), part.height);
    try std.testing.expectEqualSlices(u8, px[(1 * 5 + 3) * 4 ..][0..8], part.rgba[0..8]);
    try std.testing.expect(try crop(a, img, 9, 0, 2, 2) == null);
}

test "png: the reader checks the CRC, the size, and the form" {
    const a = std.testing.allocator;
    const px = [_]u8{ 1, 2, 3, 4 };
    const file = try encode(a, 1, 1, &px);
    defer a.free(file);
    const bad = try a.dupe(u8, file);
    defer a.free(bad);
    bad[20] ^= 1; // a byte of IHDR: the CRC no longer agrees.
    try std.testing.expectError(error.BadData, decode(a, bad));
    try std.testing.expectError(error.BadData, decode(a, file[0 .. file.len - 4]));
    try std.testing.expectError(error.BadData, decode(a, "GIF89a"));
    // A 16-bit image is not read.
    var ihdr: std.Io.Writer.Allocating = .init(a);
    defer ihdr.deinit();
    ihdr.writer.writeAll(signature) catch unreachable;
    try chunk(&ihdr.writer, "IHDR", &.{ 0, 0, 0, 1, 0, 0, 0, 1, 16, 6, 0, 0, 0 });
    try std.testing.expectError(error.Unsupported, decode(a, ihdr.written()));
    // An image of more than max_pixels is refused before a read.
    var big: std.Io.Writer.Allocating = .init(a);
    defer big.deinit();
    big.writer.writeAll(signature) catch unreachable;
    try chunk(&big.writer, "IHDR", &.{ 0, 1, 0, 0, 0, 1, 0, 0, 8, 6, 0, 0, 0 });
    try std.testing.expectError(error.TooLarge, decode(a, big.written()));
}

test "png: each filter of the spec is undone" {
    const a = std.testing.allocator;
    // Rows of 2 RGB pixels with the filters None, Sub, Up, Average, Paeth.
    const want = [_]u8{ 10, 20, 30, 40, 50, 60 };
    var raw: std.ArrayList(u8) = .empty;
    defer raw.deinit(a);
    var prev: [6]u8 = @splat(0);
    for (0..5) |f| {
        try raw.append(a, @intCast(f));
        for (want, 0..) |b, i| {
            const left: u8 = if (i >= 3) want[i - 3] else 0;
            const up = prev[i];
            const ul: u8 = if (i >= 3) prev[i - 3] else 0;
            const pred: u8 = switch (f) {
                0 => 0,
                1 => left,
                2 => up,
                3 => @intCast((@as(u16, left) + up) / 2),
                else => paeth(left, up, ul),
            };
            try raw.append(a, b -% pred);
        }
        prev = want;
    }
    var z: std.Io.Writer.Allocating = .init(a);
    defer z.deinit();
    z.writer.writeAll(&.{ 0x78, 0x01 }) catch unreachable;
    const window = try a.alloc(u8, flate.max_window_len);
    defer a.free(window);
    var c = try flate.Compress.init(&z.writer, window, .raw, .level_1);
    try c.writer.writeAll(raw.items);
    try c.finish();
    z.writer.writeAll(&.{ 0, 0, 0, 0 }) catch unreachable;
    var file: std.Io.Writer.Allocating = .init(a);
    defer file.deinit();
    file.writer.writeAll(signature) catch unreachable;
    try chunk(&file.writer, "IHDR", &.{ 0, 0, 0, 2, 0, 0, 0, 5, 8, 2, 0, 0, 0 });
    try chunk(&file.writer, "IDAT", z.written());
    try chunk(&file.writer, "IEND", "");
    const img = try decode(a, file.written());
    defer a.free(img.rgba);
    for (0..5) |r| try std.testing.expectEqualSlices(u8, &.{ 10, 20, 30, 255, 40, 50, 60, 255 }, img.rgba[r * 8 ..][0..8]);
}
