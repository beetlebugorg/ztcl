//! The stream filters of PDF (ISO 32000-2, 7.4): FlateDecode with the
//! PNG and TIFF predictors, LZWDecode, ASCII85Decode, ASCIIHexDecode,
//! and RunLengthDecode. The image filters (DCTDecode, JPXDecode,
//! CCITTFaxDecode, JBIG2Decode) stop the chain: the data before them is
//! the result, and `Result.stopped` names the filter.
//!
//! The input is untrusted. Each filter writes into a buffer with a
//! limit (`max_out`), so a small stream that decodes to gigabytes stops
//! at the limit. Damaged data gives the bytes decoded before the damage
//! and `Result.damaged`, as other readers do.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const obj = @import("obj.zig");
const inflate = @import("inflate");

pub const Error = error{ OutOfMemory, TooLarge };

pub const Filter = struct {
    name: []const u8,
    parms: ?obj.Dict = null,
};

pub const Result = struct {
    data: []u8,
    /// Some data was bad: `data` is what decoded before it.
    damaged: bool = false,
    /// The first filter that this file does not decode, with `data`
    /// the input of that filter.
    stopped: ?[]const u8 = null,
};

/// The names of the filters, with the abbreviations of inline images.
pub const Kind = enum { flate, lzw, ascii85, asciihex, runlength, dct, jpx, ccitt, jbig2, crypt, unknown };

pub fn kindOf(name: []const u8) Kind {
    const map = [_]struct { []const u8, Kind }{
        .{ "FlateDecode", .flate },         .{ "Fl", .flate },
        .{ "LZWDecode", .lzw },             .{ "LZW", .lzw },
        .{ "ASCII85Decode", .ascii85 },     .{ "A85", .ascii85 },
        .{ "ASCIIHexDecode", .asciihex },   .{ "AHx", .asciihex },
        .{ "RunLengthDecode", .runlength }, .{ "RL", .runlength },
        .{ "DCTDecode", .dct },             .{ "DCT", .dct },
        .{ "JPXDecode", .jpx },             .{ "CCITTFaxDecode", .ccitt },
        .{ "CCF", .ccitt },                 .{ "JBIG2Decode", .jbig2 },
        .{ "Crypt", .crypt },
    };
    for (map) |m| if (std.mem.eql(u8, m[0], name)) return m[1];
    return .unknown;
}

/// Decodes `raw` through `filters` in order. The result is in `gpa`.
pub fn decode(gpa: std.mem.Allocator, raw: []const u8, filters: []const Filter, max_out: usize) Error!Result {
    var cur = try gpa.dupe(u8, raw);
    errdefer gpa.free(cur);
    var damaged = false;
    for (filters) |f| {
        const kind = kindOf(f.name);
        const step: Step = switch (kind) {
            .flate => try flate(gpa, cur, max_out),
            .lzw => try lzw(gpa, cur, max_out, earlyChange(f.parms)),
            .ascii85 => try ascii85(gpa, cur, max_out),
            .asciihex => try asciiHex(gpa, cur, max_out),
            .runlength => try runLength(gpa, cur, max_out),
            // The identity crypt filter of an encrypted file has no effect here.
            .crypt => .{ .data = try gpa.dupe(u8, cur) },
            else => return .{ .data = cur, .damaged = damaged, .stopped = f.name },
        };
        gpa.free(cur);
        cur = step.data;
        damaged = damaged or step.damaged;
        if (kind == .flate or kind == .lzw) {
            if (f.parms) |p| {
                const pr = try predict(gpa, cur, p, max_out);
                if (pr.data.ptr != cur.ptr) gpa.free(cur);
                cur = pr.data;
                damaged = damaged or pr.damaged;
            }
        }
    }
    return .{ .data = cur, .damaged = damaged };
}

const Step = struct { data: []u8, damaged: bool = false };

/// A growing output with a limit.
const Out = struct {
    list: std.ArrayList(u8) = .empty,
    gpa: std.mem.Allocator,
    max: usize,

    fn add(o: *Out, b: u8) Error!void {
        if (o.list.items.len >= o.max) return error.TooLarge;
        try o.list.append(o.gpa, b);
    }

    fn addSlice(o: *Out, s: []const u8) Error!void {
        if (s.len > o.max - o.list.items.len) return error.TooLarge;
        try o.list.appendSlice(o.gpa, s);
    }

    fn done(o: *Out, damaged: bool) Error!Step {
        return .{ .data = try o.list.toOwnedSlice(o.gpa), .damaged = damaged };
    }
};

fn flate(gpa: std.mem.Allocator, in: []const u8, max_out: usize) Error!Step {
    // The zlib header: CMF and FLG, with a check of 31. A stream with
    // no header is raw deflate.
    var body = in;
    if (in.len >= 2 and in[0] & 0x0f == 8 and (@as(u16, in[0]) * 256 + in[1]) % 31 == 0) body = in[2..];
    var cap: usize = @min(max_out, @max(4096, in.len *| 4));
    while (true) {
        const buf = try gpa.alloc(u8, cap);
        const r = inflate.inflatePartial(buf, body);
        if (r.err) |e| if (e == error.TooLong) {
            gpa.free(buf);
            if (cap >= max_out) return error.TooLarge;
            cap = @min(max_out, cap *| 2);
            continue;
        };
        const out = try gpa.realloc(buf, r.n);
        return .{ .data = out, .damaged = r.err != null };
    }
}

fn earlyChange(parms: ?obj.Dict) bool {
    const p = parms orelse return true;
    const v = p.get("EarlyChange") orelse return true;
    return (v.integer() orelse 1) != 0;
}

fn lzw(gpa: std.mem.Allocator, in: []const u8, max_out: usize, early: bool) Error!Step {
    var o: Out = .{ .gpa = gpa, .max = max_out };
    errdefer o.list.deinit(gpa);
    // The table: for each code, the code before it, its last byte, and
    // the length of its string.
    var prefix: [4096]u16 = undefined;
    var last: [4096]u8 = undefined;
    var length: [4096]u16 = undefined;
    for (0..256) |i| {
        prefix[i] = 0;
        last[i] = @intCast(i);
        length[i] = 1;
    }
    var next: u16 = 258;
    var width: u4 = 9;
    var prev: ?u16 = null;
    var bitbuf: u32 = 0;
    var bits: u5 = 0;
    var pos: usize = 0;
    var tmp: [4096]u8 = undefined;
    while (true) {
        while (bits < width) {
            if (pos >= in.len) return o.done(false);
            bitbuf = (bitbuf << 8) | in[pos];
            pos += 1;
            bits += 8;
        }
        const code: u16 = @intCast((bitbuf >> (bits - width)) & ((@as(u32, 1) << width) - 1));
        bits -= width;
        bitbuf &= (@as(u32, 1) << bits) - 1;
        if (code == 256) {
            next = 258;
            width = 9;
            prev = null;
            continue;
        }
        if (code == 257) return o.done(false);
        var first: u8 = undefined;
        if (code < next) {
            // The string of `code`, from its end.
            var c = code;
            var n: usize = length[c];
            if (n > tmp.len) return o.done(true);
            first = 0;
            while (n > 0) {
                n -= 1;
                tmp[n] = last[c];
                c = prefix[c];
            }
            first = tmp[0];
            try o.addSlice(tmp[0..length[code]]);
        } else if (code == next and prev != null) {
            // The string of `prev` and its own first byte.
            const pv = prev.?;
            var c = pv;
            var n: usize = length[c];
            while (n > 0) {
                n -= 1;
                tmp[n] = last[c];
                c = prefix[c];
            }
            first = tmp[0];
            tmp[length[pv]] = first;
            try o.addSlice(tmp[0 .. length[pv] + 1]);
        } else return o.done(true);
        if (prev) |pv| if (next < 4096) {
            prefix[next] = pv;
            last[next] = first;
            length[next] = length[pv] + 1;
            next += 1;
        };
        prev = code;
        const edge: u16 = if (early) next + 1 else next;
        if (edge >= 512 and width == 9) width = 10;
        if (edge >= 1024 and width == 10) width = 11;
        if (edge >= 2048 and width == 11) width = 12;
    }
}

fn ascii85(gpa: std.mem.Allocator, in: []const u8, max_out: usize) Error!Step {
    var o: Out = .{ .gpa = gpa, .max = max_out };
    errdefer o.list.deinit(gpa);
    var group: [5]u8 = undefined;
    var n: usize = 0;
    var i: usize = 0;
    // A `<~` at the start, as some producers write it.
    if (std.mem.startsWith(u8, in, "<~")) i = 2;
    while (i < in.len) : (i += 1) {
        const c = in[i];
        if (c == '~') break;
        if (c <= ' ') continue;
        if (c == 'z' and n == 0) {
            try o.addSlice(&.{ 0, 0, 0, 0 });
            continue;
        }
        if (c < '!' or c > 'u') return o.done(true);
        group[n] = c - '!';
        n += 1;
        if (n == 5) {
            const v = value85(group, 5) orelse return o.done(true);
            try o.addSlice(&std.mem.toBytes(std.mem.nativeToBig(u32, v)));
            n = 0;
        }
    }
    if (n == 1) return o.done(true);
    if (n > 1) {
        for (n..5) |k| group[k] = 'u' - '!';
        const v = value85(group, 5) orelse return o.done(true);
        const b = std.mem.toBytes(std.mem.nativeToBig(u32, v));
        try o.addSlice(b[0 .. n - 1]);
    }
    return o.done(false);
}

fn value85(g: [5]u8, n: usize) ?u32 {
    var v: u64 = 0;
    for (g[0..n]) |d| v = v * 85 + d;
    if (v > std.math.maxInt(u32)) return null;
    return @intCast(v);
}

fn asciiHex(gpa: std.mem.Allocator, in: []const u8, max_out: usize) Error!Step {
    var o: Out = .{ .gpa = gpa, .max = max_out };
    errdefer o.list.deinit(gpa);
    var hi: ?u8 = null;
    var bad = false;
    for (in) |c| {
        if (c == '>') break;
        const v: u8 = switch (c) {
            '0'...'9' => c - '0',
            'a'...'f' => c - 'a' + 10,
            'A'...'F' => c - 'A' + 10,
            0, '\t', '\n', 0x0c, '\r', ' ' => continue,
            else => {
                bad = true;
                break;
            },
        };
        if (hi) |h| {
            try o.add(h * 16 + v);
            hi = null;
        } else hi = v;
    }
    if (hi) |h| try o.add(h * 16);
    return o.done(bad);
}

fn runLength(gpa: std.mem.Allocator, in: []const u8, max_out: usize) Error!Step {
    var o: Out = .{ .gpa = gpa, .max = max_out };
    errdefer o.list.deinit(gpa);
    var i: usize = 0;
    while (i < in.len) {
        const l = in[i];
        i += 1;
        if (l == 128) return o.done(false);
        if (l < 128) {
            const n = @as(usize, l) + 1;
            if (n > in.len - i) {
                try o.addSlice(in[i..]);
                return o.done(true);
            }
            try o.addSlice(in[i .. i + n]);
            i += n;
        } else {
            if (i >= in.len) return o.done(true);
            const n = 257 - @as(usize, l);
            if (n > o.max - o.list.items.len) return error.TooLarge;
            try o.list.appendNTimes(gpa, in[i], n);
            i += 1;
        }
    }
    return o.done(false);
}

/// The predictors of FlateDecode and LZWDecode: 2 for TIFF, 10 to 15
/// for PNG (each row has its own filter byte).
fn predict(gpa: std.mem.Allocator, in: []u8, p: obj.Dict, max_out: usize) Error!Step {
    const pred = (p.get("Predictor") orelse return .{ .data = in }).integer() orelse 1;
    if (pred < 2) return .{ .data = in };
    const colors = std.math.clamp((p.get("Colors") orelse obj.Object{ .int = 1 }).integer() orelse 1, 1, 64);
    const bpc = (p.get("BitsPerComponent") orelse obj.Object{ .int = 8 }).integer() orelse 8;
    if (bpc != 1 and bpc != 2 and bpc != 4 and bpc != 8 and bpc != 16) return .{ .data = in, .damaged = true };
    const cols = std.math.clamp((p.get("Columns") orelse obj.Object{ .int = 1 }).integer() orelse 1, 1, 1 << 24);
    const bits: u64 = @as(u64, @intCast(colors)) * @as(u64, @intCast(bpc)) * @as(u64, @intCast(cols));
    const row: usize = @intCast((bits + 7) / 8);
    const bpp: usize = @intCast(@max(1, (@as(u64, @intCast(colors)) * @as(u64, @intCast(bpc)) + 7) / 8));
    if (pred == 2) {
        // TIFF: each sample adds the one before it in the row. Only
        // 8 bits for each component here; other depths stay as they are.
        if (bpc != 8) return .{ .data = in };
        var r: usize = 0;
        while (r + row <= in.len) : (r += row) {
            var k: usize = bpp;
            while (k < row) : (k += 1) in[r + k] +%= in[r + k - bpp];
        }
        return .{ .data = in };
    }
    // PNG: a filter byte, then the row.
    const rows = in.len / (row + 1);
    if (rows *| row > max_out) return error.TooLarge;
    const out = try gpa.alloc(u8, rows * row);
    errdefer gpa.free(out);
    var damaged = in.len % (row + 1) != 0;
    for (0..rows) |y| {
        const src = in[y * (row + 1) ..][0 .. row + 1];
        const cur = out[y * row ..][0..row];
        const up: ?[]const u8 = if (y > 0) out[(y - 1) * row ..][0..row] else null;
        const kind = src[0];
        for (0..row) |x| {
            const a: u8 = if (x >= bpp) cur[x - bpp] else 0;
            const b: u8 = if (up) |u| u[x] else 0;
            const c: u8 = if (up != null and x >= bpp) up.?[x - bpp] else 0;
            const v = src[1 + x];
            cur[x] = switch (kind) {
                0 => v,
                1 => v +% a,
                2 => v +% b,
                3 => v +% @as(u8, @intCast((@as(u16, a) + b) / 2)),
                4 => v +% paeth(a, b, c),
                else => blk: {
                    damaged = true;
                    break :blk v;
                },
            };
        }
    }
    return .{ .data = out, .damaged = damaged };
}

fn paeth(a: u8, b: u8, c: u8) u8 {
    const p: i16 = @as(i16, a) + b - c;
    const pa = @abs(p - a);
    const pb = @abs(p - b);
    const pc = @abs(p - c);
    if (pa <= pb and pa <= pc) return a;
    if (pb <= pc) return b;
    return c;
}

const t = std.testing;

fn run(name: []const u8, in: []const u8) !Result {
    return decode(t.allocator, in, &.{.{ .name = name }}, 1 << 20);
}

test "ASCIIHex, ASCII85, and RunLength" {
    const h = try run("AHx", "48 65 6C6c 6F7>");
    defer t.allocator.free(h.data);
    try t.expectEqualStrings("Hellop", h.data);
    const a = try run("ASCII85Decode", "87cURD]i,\"Ebo7~>");
    defer t.allocator.free(a.data);
    try t.expectEqualStrings("Hello World", a.data);
    const z = try run("A85", "z!!~>");
    defer t.allocator.free(z.data);
    try t.expectEqualSlices(u8, &.{ 0, 0, 0, 0, 0 }, z.data);
    const r = try run("RL", &.{ 2, 'a', 'b', 'c', 254, 'x', 128 });
    defer t.allocator.free(r.data);
    try t.expectEqualStrings("abcxxx", r.data);
}

test "Flate with the zlib header, a cut stream, and the limit" {
    // "hello hello hello" in zlib form.
    const z = [_]u8{ 0x78, 0xda, 0xcb, 0x48, 0xcd, 0xc9, 0xc9, 0x57, 0xc8, 0x40, 0x90, 0x00 };
    const r = try run("FlateDecode", &z);
    defer t.allocator.free(r.data);
    try t.expectEqualStrings("hello hello hello", r.data);
    try t.expect(!r.damaged);
    const c = try run("FlateDecode", z[0..7]);
    defer t.allocator.free(c.data);
    try t.expect(c.damaged);
    try t.expectError(error.TooLarge, decode(t.allocator, &z, &.{.{ .name = "FlateDecode" }}, 5));
}

test "LZW: the example of the specification" {
    // ISO 32000-2, 7.4.4.2: 45 45 45 45 45 65 45 45 45 66 encodes as
    // 80 0B 60 50 22 0C 0C 85 01.
    const r = try run("LZWDecode", &.{ 0x80, 0x0B, 0x60, 0x50, 0x22, 0x0C, 0x0C, 0x85, 0x01 });
    defer t.allocator.free(r.data);
    try t.expectEqualSlices(u8, &.{ 45, 45, 45, 45, 45, 65, 45, 45, 45, 66 }, r.data);
}

test "the PNG Up predictor" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const parms: obj.Dict = .{ .keys = &.{ "Predictor", "Columns" }, .vals = &.{ .{ .int = 12 }, .{ .int = 3 } } };
    const in = try t.allocator.dupe(u8, &.{ 2, 1, 2, 3, 2, 1, 1, 1 });
    defer t.allocator.free(in);
    const r = try predict(t.allocator, in, parms, 1 << 20);
    defer t.allocator.free(r.data);
    try t.expectEqualSlices(u8, &.{ 1, 2, 3, 2, 3, 4 }, r.data);
}

test "an image filter stops the chain" {
    const r = try decode(t.allocator, "41 42>", &.{ .{ .name = "AHx" }, .{ .name = "DCTDecode" } }, 1 << 20);
    defer t.allocator.free(r.data);
    try t.expectEqualStrings("AB", r.data);
    try t.expectEqualStrings("DCTDecode", r.stopped.?);
}
