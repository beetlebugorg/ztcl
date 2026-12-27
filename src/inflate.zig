//! A deflate decoder (RFC 1951) into a buffer of a fixed size, for the
//! zip entries of `zipread.zig`.
//!
//! The decoder follows the method of puff.c by Mark Adler: each Huffman
//! code is canonical, so a table of the count of codes of each length
//! and the symbols in code order is enough. The decode reads one bit at
//! a time, and at each length compares the code with the first code of
//! that length. The decoder checks each input read, each code table
//! (no over-subscribed lengths), each distance against the output so
//! far, and each write against the end of the buffer. Bad input is an
//! error and never a crash. A deflate stream from an untrusted zip
//! goes here, because the decoder of the Zig standard library ends
//! with an integer overflow panic on some bad input.
//!
//! A block with much input and room goes through `State.fast` first. It
//! finds a symbol of a short code with one look into a table. It stops
//! before the end of the input and of the output, and at each symbol that
//! its table does not have, with the state that the decode bit by bit has
//! there. So each error, and each cut, comes from the decode bit by bit.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

/// `Truncated`: the input ended inside the data, so more input may finish it.
pub const Error = error{ BadData, TooLong, Truncated };

const max_bits = 15;

const Huffman = struct {
    count: [max_bits + 1]u16,
    symbol: []u16,
};

/// The message of zlib for the last `error.BadData` of this thread: Tcl
/// 9.1 gives it for the error of a channel with `zlib push`.
pub threadlocal var msg: []const u8 = "invalid compressed data";

fn bad(comptime text: []const u8) error{BadData} {
    msg = text;
    return error.BadData;
}

const State = struct {
    in: []const u8,
    pos: usize = 0,
    bitbuf: u32 = 0,
    bitcnt: u5 = 0,
    out: []u8,
    n: usize = 0,
    /// Only the decode bit by bit, for the test that compares the two.
    plain: bool = false,

    fn bits(s: *State, need: u5) Error!u32 {
        var val: u32 = s.bitbuf;
        var cnt: u32 = s.bitcnt;
        while (cnt < need) {
            if (s.pos >= s.in.len) return error.Truncated;
            val |= @as(u32, s.in[s.pos]) << @intCast(cnt);
            s.pos += 1;
            cnt += 8;
        }
        s.bitbuf = val >> need;
        s.bitcnt = @intCast(cnt - need);
        return val & ((@as(u32, 1) << need) - 1);
    }

    fn decode(s: *State, h: *const Huffman) Error!u16 {
        var code: i32 = 0;
        var first: i32 = 0;
        var index: i32 = 0;
        var len: usize = 1;
        while (len <= max_bits) : (len += 1) {
            code |= @intCast(try s.bits(1));
            const count: i32 = h.count[len];
            if (code - count < first) return h.symbol[@intCast(index + (code - first))];
            index += count;
            first += count;
            first <<= 1;
            code <<= 1;
        }
        return bad("invalid literal/length code");
    }

    fn put(s: *State, b: u8) Error!void {
        if (s.n >= s.out.len) return error.TooLong;
        s.out[s.n] = b;
        s.n += 1;
    }

    /// Decodes with the tables. True: it stopped before a symbol that has
    /// no entry. False: the input or the output is near its end.
    fn fast(s: *State, lits: *const LenTable, dists: *const DistTable) Error!bool {
        const in = s.in;
        const out = s.out;
        var pos = s.pos;
        var n = s.n;
        // The low `cnt` bits of `buf` are the next bits of the input. The
        // bits above them are zero or the bits that follow, so a refill
        // can write them again.
        var buf: u64 = s.bitbuf;
        var cnt: u6 = s.bitcnt;
        defer {
            // Whole bytes go back, as `bits` keeps fewer than 8 bits.
            s.pos = pos - (cnt >> 3);
            s.bitcnt = @intCast(cnt & 7);
            s.bitbuf = @intCast(buf & ((@as(u64, 1) << (cnt & 7)) - 1));
            s.n = n;
        }
        // A round takes at most two refills, three literals, and one copy.
        while (in.len - pos >= 16 and out.len - n >= 3 + 258 + 8) {
            refill(in, &pos, &buf, &cnt);
            var e = lits[@as(LenIndex, @truncate(buf))];
            // Three codes of 11 bits, and one look more: 44 bits of 56.
            for (0..3) |_| {
                if (e.kind != .literal) break;
                out[n] = @truncate(e.base);
                n += 1;
                buf >>= e.len;
                cnt -= e.len;
                e = lits[@as(LenIndex, @truncate(buf))];
            }
            if (e.kind == .literal) continue;
            if (e.kind == .none) return true;
            // A length and a distance take at most 11 + 5 + 9 + 13 bits.
            refill(in, &pos, &buf, &cnt);
            const after = buf >> e.len;
            const d = dists[@as(DistIndex, @truncate(after >> e.extra))];
            if (d.kind == .none) return true;
            const len = e.base + @as(usize, @as(u32, @truncate(after)) & mask(e.extra));
            const past = after >> e.extra >> d.len;
            const dist = d.base + @as(usize, @as(u32, @truncate(past)) & mask(d.extra));
            buf = past >> d.extra;
            cnt -= @intCast(@as(u32, e.len) + e.extra + d.len + d.extra);
            if (dist > n) return bad("invalid distance too far back");
            if (dist == 1) {
                @memset(out[n..][0..len], out[n - 1]);
            } else if (dist >= 8) {
                // Eight bytes at a time, up to 7 past the end of the copy.
                var i: usize = 0;
                while (i < len) : (i += 8) out[n + i ..][0..8].* = out[n + i - dist ..][0..8].*;
            } else {
                for (out[n..][0..len], out[n - dist ..][0..len]) |*to, *from| to.* = from.*;
            }
            n += len;
        }
        return false;
    }

    inline fn refill(in: []const u8, pos: *usize, buf: *u64, cnt: *u6) void {
        buf.* |= std.mem.readInt(u64, in[pos.*..][0..8], .little) << cnt.*;
        pos.* += (63 - cnt.*) >> 3;
        cnt.* |= 56;
    }

    inline fn mask(n: u4) u32 {
        return (@as(u32, 1) << n) - 1;
    }
};

/// What a code means: a literal byte in `base`, or a length or a distance
/// that is `base` and the next `extra` bits. `none` is a code that is too
/// long for the table, the end of the block, or no code.
const Entry = packed struct(u32) {
    base: u16 = 0,
    len: u4 = 0,
    extra: u4 = 0,
    kind: enum(u2) { none, literal, value } = .none,
    _: u6 = 0,
};
const LenIndex = u11;
const DistIndex = u9;
const LenTable = [1 << @bitSizeOf(LenIndex)]Entry;
const DistTable = [1 << @bitSizeOf(DistIndex)]Entry;

/// Fills `table`, whose index is the next bits of the input, from the codes
/// of `h` that are short enough.
fn fill(comptime Index: type, table: *[1 << @bitSizeOf(Index)]Entry, h: *const Huffman, comptime of: fn (u16) Entry) void {
    @memset(table, .{});
    var code: u32 = 0;
    var at: usize = 0;
    for (1..@bitSizeOf(Index) + 1) |len| {
        code <<= 1;
        for (0..h.count[len]) |_| {
            var e = of(h.symbol[at]);
            e.len = @intCast(len);
            // A code comes with its first bit first.
            var i: usize = @bitReverse(@as(Index, @intCast(code))) >> @intCast(@bitSizeOf(Index) - len);
            while (i < table.len) : (i += @as(usize, 1) << @intCast(len)) table[i] = e;
            code += 1;
            at += 1;
        }
    }
}

fn lenEntry(sym: u16) Entry {
    if (sym < 256) return .{ .base = sym, .kind = .literal };
    if (sym == 256 or sym - 257 >= 29) return .{};
    return .{ .base = len_base[sym - 257], .extra = @intCast(len_extra[sym - 257]), .kind = .value };
}

fn distEntry(sym: u16) Entry {
    if (sym >= 30) return .{};
    return .{ .base = dist_base[sym], .extra = @intCast(dist_extra[sym]), .kind = .value };
}

/// Fills `h` from the code lengths. Gives the count of missing codes
/// (0 for a complete code). Over-subscribed lengths are an error.
fn build(h: *Huffman, lengths: []const u8) Error!i32 {
    @memset(&h.count, 0);
    for (lengths) |l| h.count[l] += 1;
    if (h.count[0] == lengths.len) return 0;
    var left: i32 = 1;
    for (1..max_bits + 1) |len| {
        left <<= 1;
        left -= h.count[len];
        if (left < 0) return error.BadData;
    }
    var offs: [max_bits + 1]u16 = undefined;
    offs[1] = 0;
    for (1..max_bits) |len| offs[len + 1] = offs[len] + h.count[len];
    for (lengths, 0..) |l, sym| {
        if (l != 0) {
            h.symbol[offs[l]] = @intCast(sym);
            offs[l] += 1;
        }
    }
    return left;
}

const len_base = [29]u16{ 3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258 };
const len_extra = [29]u5{ 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0 };
const dist_base = [30]u16{ 1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577 };
const dist_extra = [30]u5{ 0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13 };

/// The least input and output for the tables, which take some time to fill.
const fast_least = 1024;

fn codes(s: *State, lencode: *const Huffman, distcode: *const Huffman) Error!void {
    if (!s.plain and s.in.len - s.pos >= fast_least and s.out.len - s.n >= fast_least) {
        var lits: LenTable = undefined;
        var dists: DistTable = undefined;
        fill(LenIndex, &lits, lencode, lenEntry);
        fill(DistIndex, &dists, distcode, distEntry);
        while (try s.fast(&lits, &dists)) if (try one(s, lencode, distcode)) return;
    }
    while (!try one(s, lencode, distcode)) {}
}

/// Decodes one literal or one copy, bit by bit. True at the end of the block.
fn one(s: *State, lencode: *const Huffman, distcode: *const Huffman) Error!bool {
    const sym = try s.decode(lencode);
    if (sym < 256) {
        try s.put(@intCast(sym));
        return false;
    }
    if (sym == 256) return true;
    const li = sym - 257;
    if (li >= 29) return bad("invalid literal/length code");
    const len = len_base[li] + try s.bits(len_extra[li]);
    const di = try s.decode(distcode);
    if (di >= 30) return bad("invalid distance code");
    const dist = dist_base[di] + try s.bits(dist_extra[di]);
    if (dist > s.n) return bad("invalid distance too far back");
    if (s.out.len - s.n < len) return error.TooLong;
    // The copy can overlap its source, so it goes byte by byte.
    for (0..len) |_| {
        s.out[s.n] = s.out[s.n - dist];
        s.n += 1;
    }
    return false;
}

fn stored(s: *State) Error!void {
    s.bitbuf = 0;
    s.bitcnt = 0;
    if (s.in.len - s.pos < 4) return error.Truncated;
    const len = std.mem.readInt(u16, s.in[s.pos..][0..2], .little);
    const nlen = std.mem.readInt(u16, s.in[s.pos + 2 ..][0..2], .little);
    if (len != ~nlen) return bad("invalid stored block lengths");
    s.pos += 4;
    if (s.in.len - s.pos < len) return error.Truncated;
    if (s.out.len - s.n < len) return error.TooLong;
    @memcpy(s.out[s.n..][0..len], s.in[s.pos..][0..len]);
    s.pos += len;
    s.n += len;
}

fn fixed(s: *State) Error!void {
    var lsym: [288]u16 = undefined;
    var dsym: [30]u16 = undefined;
    var lencode: Huffman = .{ .count = undefined, .symbol = &lsym };
    var distcode: Huffman = .{ .count = undefined, .symbol = &dsym };
    var lengths: [288]u8 = undefined;
    @memset(lengths[0..144], 8);
    @memset(lengths[144..256], 9);
    @memset(lengths[256..280], 7);
    @memset(lengths[280..288], 8);
    _ = try build(&lencode, &lengths);
    @memset(lengths[0..30], 5);
    _ = try build(&distcode, lengths[0..30]);
    try codes(s, &lencode, &distcode);
}

const order = [19]u8{ 16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15 };

fn dynamic(s: *State) Error!void {
    const nlen = try s.bits(5) + 257;
    const ndist = try s.bits(5) + 1;
    const ncode = try s.bits(4) + 4;
    if (nlen > 286 or ndist > 30) return bad("too many length or distance symbols");
    var lengths: [320]u8 = @splat(0);
    for (0..ncode) |i| lengths[order[i]] = @intCast(try s.bits(3));
    var lsym: [288]u16 = undefined;
    var dsym: [30]u16 = undefined;
    var lencode: Huffman = .{ .count = undefined, .symbol = &lsym };
    var distcode: Huffman = .{ .count = undefined, .symbol = &dsym };
    if (try build(&lencode, lengths[0..19]) != 0) return bad("invalid code lengths set");
    lengths = @splat(0);
    var index: usize = 0;
    while (index < nlen + ndist) {
        var sym = try s.decode(&lencode);
        if (sym < 16) {
            lengths[index] = @intCast(sym);
            index += 1;
            continue;
        }
        var len: u8 = 0;
        if (sym == 16) {
            if (index == 0) return bad("invalid bit length repeat");
            len = lengths[index - 1];
            sym = @intCast(3 + try s.bits(2));
        } else if (sym == 17) {
            sym = @intCast(3 + try s.bits(3));
        } else {
            sym = @intCast(11 + try s.bits(7));
        }
        if (index + sym > nlen + ndist) return bad("invalid bit length repeat");
        @memset(lengths[index..][0..sym], len);
        index += sym;
    }
    if (lengths[256] == 0) return bad("invalid code -- missing end-of-block");
    // An incomplete code is allowed only for a single code.
    const lleft = try build(&lencode, lengths[0..nlen]);
    if (lleft != 0 and nlen - lencode.count[0] != 1) return bad("invalid literal/lengths set");
    const dleft = try build(&distcode, lengths[nlen..][0..ndist]);
    if (dleft != 0 and ndist - distcode.count[0] != 1) return bad("invalid distances set");
    try codes(s, &lencode, &distcode);
}

/// Decodes the raw deflate stream `in` into `out`. Gives the count of
/// bytes written. More output than `out` holds is `error.TooLong`.
pub fn inflate(out: []u8, in: []const u8) Error!usize {
    return (try inflateUsed(out, in))[0];
}

/// `inflate`, and the count of bytes of `in` that the stream used: a
/// trailer of the zlib or gzip form comes after them.
pub fn inflateUsed(out: []u8, in: []const u8) Error![2]usize {
    return inflateFrom(out, in, 0);
}

/// `inflateUsed` with the first `start` bytes of `out` as the output
/// before the data: a preset dictionary that the data can copy from. The
/// count of output includes them.
pub fn inflateFrom(out: []u8, in: []const u8, start: usize) Error![2]usize {
    var s: State = .{ .in = in, .out = out, .n = start };
    while (true) {
        const last = try s.bits(1);
        switch (try s.bits(2)) {
            0 => try stored(&s),
            1 => try fixed(&s),
            2 => try dynamic(&s),
            else => return bad("invalid block type"),
        }
        if (last == 1) return .{ s.n, s.pos };
    }
}

test "inflate: the output of the Zig compressor" {
    const a = std.testing.allocator;
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(a);
    for (0..2000) |i| try text.print(a, "line {d} of {d}\n", .{ i, i % 7 });
    var cw: std.Io.Writer.Allocating = try .initCapacity(a, 1 << 16);
    defer cw.deinit();
    var buf: [std.compress.flate.max_window_len]u8 = undefined;
    var c = try std.compress.flate.Compress.init(&cw.writer, &buf, .raw, .default);
    try c.writer.writeAll(text.items);
    try c.finish();
    const out = try a.alloc(u8, text.items.len);
    defer a.free(out);
    try std.testing.expectEqual(text.items.len, try inflate(out, cw.written()));
    try std.testing.expectEqualSlices(u8, text.items, out);
    try std.testing.expectError(error.TooLong, inflate(out[0 .. out.len - 1], cw.written()));
}

test "inflate: a copy from the dictionary before the data" {
    // Fixed block: a match of length 3 at distance 3, then the end. The
    // window starts with "abc".
    var out: [8]u8 = "abc\x00\x00\x00\x00\x00".*;
    // Bits: BFINAL 1, BTYPE 01; length code 257 (len 3) = 0000001;
    // distance code 2 (dist 3) = 00010; end 256 = 0000000.
    var bw: u32 = 0;
    var nb: u5 = 0;
    var bytes: [4]u8 = .{ 0, 0, 0, 0 };
    var bi: usize = 0;
    const put = struct {
        fn f(v: u32, n: u5, acc: *u32, cnt: *u5, buf: *[4]u8, idx: *usize) void {
            var i: u5 = 0;
            while (i < n) : (i += 1) {
                acc.* |= ((v >> i) & 1) << cnt.*;
                cnt.* += 1;
                if (cnt.* == 8) {
                    buf[idx.*] = @intCast(acc.* & 0xff);
                    idx.* += 1;
                    acc.* = 0;
                    cnt.* = 0;
                }
            }
        }
    }.f;
    // Huffman codes go most significant bit first.
    const rev = struct {
        fn f(v: u32, n: u5) u32 {
            var r: u32 = 0;
            var i: u5 = 0;
            while (i < n) : (i += 1) r |= ((v >> i) & 1) << (n - 1 - i);
            return r;
        }
    }.f;
    put(1, 1, &bw, &nb, &bytes, &bi);
    put(1, 2, &bw, &nb, &bytes, &bi);
    put(rev(1, 7), 7, &bw, &nb, &bytes, &bi);
    put(rev(2, 5), 5, &bw, &nb, &bytes, &bi);
    put(rev(0, 7), 7, &bw, &nb, &bytes, &bi);
    if (nb > 0) bytes[bi] = @intCast(bw);
    const r = try inflateFrom(&out, &bytes, 3);
    try std.testing.expectEqualStrings("abcabc", out[0..r[0]]);
    try std.testing.expectError(error.BadData, inflate(out[0..], &bytes));
}

test "inflate: a stored block and bad input" {
    var out: [8]u8 = undefined;
    // A last stored block of 3 bytes.
    try std.testing.expectEqual(@as(usize, 3), try inflate(&out, &.{ 1, 3, 0, 0xfc, 0xff, 'a', 'b', 'c' }));
    try std.testing.expectEqualStrings("abc", out[0..3]);
    try std.testing.expectError(error.BadData, inflate(&out, &.{ 1, 3, 0, 0xfc, 0xfe, 'a', 'b', 'c' }));
    try std.testing.expectError(error.BadData, inflate(&out, &.{0x07}));
    try std.testing.expectError(error.Truncated, inflate(&out, &.{0x00}));
    try std.testing.expectError(error.Truncated, inflate(&out, &.{}));
    // A cut stored block is truncated, a bad length is not.
    try std.testing.expectError(error.Truncated, inflate(&out, &.{ 1, 3, 0, 0xfc, 0xff, 'a' }));
    // Random input gives an error or output, and never a crash.
    var prng = std.Random.DefaultPrng.init(40);
    var in: [64]u8 = undefined;
    var big: [4096]u8 = undefined;
    for (0..20000) |_| {
        prng.random().bytes(&in);
        _ = inflate(&big, &in) catch {};
    }
}

/// The result of `inflatePartial`: the bytes written, the bytes of the
/// input used, and the error that stopped the decode, if one did.
pub const Partial = struct { n: usize, used: usize, err: ?Error };

/// `inflateUsed` that keeps the output before an error: a cut or
/// broken stream (common in PDF files) gives the bytes decoded up to
/// the error. `error.TooLong` means that `out` was full.
pub fn inflatePartial(out: []u8, in: []const u8) Partial {
    return inflatePartialFrom(out, in, 0);
}

/// `inflatePartial` after the `start` bytes of a dictionary (`inflateFrom`).
pub fn inflatePartialFrom(out: []u8, in: []const u8, start: usize) Partial {
    var s: State = .{ .in = in, .out = out, .n = start };
    while (true) {
        const last = s.bits(1) catch |e| return .{ .n = s.n, .used = s.pos, .err = e };
        const kind = s.bits(2) catch |e| return .{ .n = s.n, .used = s.pos, .err = e };
        (switch (kind) {
            0 => stored(&s),
            1 => fixed(&s),
            2 => dynamic(&s),
            else => error.BadData,
        }) catch |e| return .{ .n = s.n, .used = s.pos, .err = e };
        if (last == 1) return .{ .n = s.n, .used = s.pos, .err = null };
    }
}

/// The result of `inflateResume`.
pub const Resumed = struct { n: usize, used: usize, err: ?(Error || error{Full}) };

/// The place where a decode of a growing input goes on: the state of
/// the bits after the last whole block, and the output up to it. The
/// output before `n` stays in the buffer, so a block that goes on can
/// copy from it. `done` is set after the last block.
pub const Mark = struct {
    pos: usize = 0,
    bitbuf: u32 = 0,
    bitcnt: u5 = 0,
    n: usize = 0,
    done: bool = false,
};

/// `inflatePartialFrom` that starts at `mark` and moves it past each
/// whole block, so a stream that gets more input decodes each block one
/// time (#2533). `out[0..mark.n]` must hold the output of the earlier
/// calls. A block that the input cuts gives its part in `n`, and the
/// next call decodes that block again from its start. `error.TooLong`
/// leaves `mark` at the block that did not fit: the caller gives a
/// larger buffer with the same output before `mark.n`.
///
/// The decode also stops with `error.Full` after the first block that
/// brings the output to `stop` bytes, when more blocks follow.
pub fn inflateResume(out: []u8, in: []const u8, mark: *Mark, stop: usize) Resumed {
    if (mark.done) return .{ .n = mark.n, .used = mark.pos, .err = null };
    var s: State = .{ .in = in, .out = out, .pos = mark.pos, .bitbuf = mark.bitbuf, .bitcnt = mark.bitcnt, .n = mark.n };
    while (true) {
        const last = s.bits(1) catch |e| return .{ .n = s.n, .used = s.pos, .err = e };
        const kind = s.bits(2) catch |e| return .{ .n = s.n, .used = s.pos, .err = e };
        (switch (kind) {
            0 => stored(&s),
            1 => fixed(&s),
            2 => dynamic(&s),
            else => bad("invalid block type"),
        }) catch |e| return .{ .n = s.n, .used = s.pos, .err = e };
        mark.* = .{ .pos = s.pos, .bitbuf = s.bitbuf, .bitcnt = s.bitcnt, .n = s.n, .done = last == 1 };
        if (last == 1) return .{ .n = s.n, .used = s.pos, .err = null };
        if (s.n >= stop) return .{ .n = s.n, .used = s.pos, .err = error.Full };
    }
}

test "inflateResume: any split of the input gives the output of one decode (#2533)" {
    const a = std.testing.allocator;
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(a);
    var prng = std.Random.DefaultPrng.init(2533);
    const r = prng.random();
    for (0..40000) |i| try text.print(a, "{d} {s}\n", .{ r.int(u16) % 997, if (i % 3 == 0) "abc" else "xyz" });
    var cw: std.Io.Writer.Allocating = try .initCapacity(a, 1 << 16);
    defer cw.deinit();
    var buf: [std.compress.flate.max_window_len]u8 = undefined;
    var c = try std.compress.flate.Compress.init(&cw.writer, &buf, .raw, .default);
    try c.writer.writeAll(text.items);
    try c.finish();
    const z = cw.written();
    const out = try a.alloc(u8, text.items.len);
    defer a.free(out);
    for (0..20) |_| {
        var mark: Mark = .{};
        var have: usize = 0;
        var got: Resumed = undefined;
        while (true) {
            have = @min(z.len, have + 1 + r.int(u16) % 9000);
            got = inflateResume(out, z[0..have], &mark, std.math.maxInt(usize));
            if (got.err) |e| try std.testing.expectEqual(error.Truncated, e) else break;
            try std.testing.expect(got.n >= mark.n);
        }
        try std.testing.expectEqual(z.len, got.used);
        try std.testing.expectEqualSlices(u8, text.items, out[0..got.n]);
    }
}

test "inflatePartial keeps the output before a cut" {
    // "hello hello hello" as raw deflate, from gzip -9.
    const full = [_]u8{ 0xcb, 0x48, 0xcd, 0xc9, 0xc9, 0x57, 0xc8, 0x40, 0x90, 0x00 };
    var out: [64]u8 = undefined;
    const r = inflatePartial(&out, &full);
    try std.testing.expect(r.err == null);
    try std.testing.expectEqualStrings("hello hello hello", out[0..r.n]);
    const cut = inflatePartial(&out, full[0..5]);
    try std.testing.expect(cut.err != null);
    try std.testing.expect(cut.n > 0 and cut.n < 17);
    try std.testing.expectEqualStrings("hello hello hello"[0..cut.n], out[0..cut.n]);
}

test "inflate: the tables give what the decode bit by bit gives" {
    const Run = struct {
        state: State,
        err: ?Error,
        msg: []const u8,

        fn of(out: []u8, in: []const u8, start: usize, plain: bool) @This() {
            msg = "";
            var s: State = .{ .in = in, .out = out, .n = start, .plain = plain };
            const err: ?Error = while (true) {
                const last = s.bits(1) catch |e| break e;
                const kind = s.bits(2) catch |e| break e;
                (switch (kind) {
                    0 => stored(&s),
                    1 => fixed(&s),
                    2 => dynamic(&s),
                    else => bad("invalid block type"),
                }) catch |e| break e;
                if (last == 1) break null;
            };
            return .{ .state = s, .err = err, .msg = msg };
        }
    };
    const a = std.testing.allocator;
    var prng = std.Random.DefaultPrng.init(17);
    const r = prng.random();
    const size = 60_000;
    const text = try a.alloc(u8, size);
    defer a.free(text);
    const outs = [2][]u8{ try a.alloc(u8, size + 300), try a.alloc(u8, size + 300) };
    defer for (outs) |o| a.free(o);
    var errors: [4]usize = @splat(0);
    for (0..60) |round| {
        // Skewed bytes give codes of up to 15 bits. Runs and repeated parts
        // give copies with each distance from 1, and random bytes literals.
        var n: usize = 0;
        while (n < size) switch ((round + r.uintLessThan(usize, 2)) % 5) {
            0 => {
                text[n] = @intCast(@ctz(r.int(u64) | 1 << 40) * 5 + r.uintLessThan(u8, 3));
                n += 1;
            },
            1 => {
                text[n] = r.int(u8);
                n += 1;
            },
            2 => {
                const len = @min(size - n, 1 + r.uintLessThan(usize, 400));
                @memset(text[n..][0..len], r.int(u8));
                n += len;
            },
            else => {
                const len = @min(size - n, 3 + r.uintLessThan(usize, 300));
                const back = 1 + r.uintLessThan(usize, if (r.boolean()) 12 else 32_000);
                for (0..len) |i| text[n + i] = if (n + i >= back) text[n + i - back] else 'a';
                n += len;
                if (n < size) text[n] = r.int(u8) % 8 + 'a';
                n += 1;
            },
        };
        var cw: std.Io.Writer.Allocating = try .initCapacity(a, 1 << 16);
        defer cw.deinit();
        var buf: [std.compress.flate.max_window_len]u8 = undefined;
        var c = try std.compress.flate.Compress.init(&cw.writer, &buf, .raw, if (round % 2 == 0) .default else .fastest);
        try c.writer.writeAll(text);
        try c.finish();
        const z = cw.written();
        for (0..40) |turn| {
            // Whole input first, then a cut, a changed byte, or less room.
            const in = try a.dupe(u8, z[0..if (turn % 4 == 1) r.uintLessThan(usize, z.len) else z.len]);
            defer a.free(in);
            if (turn % 4 == 2) in[r.uintLessThan(usize, in.len)] ^= @as(u8, 1) << r.int(u3);
            const room = if (turn % 4 == 3) r.uintLessThan(usize, size) else size + 300;
            const start = if (turn == 0) 0 else r.uintLessThan(usize, @min(room, 270) + 1);
            for (outs) |o| @memset(o[0..start], 'd');
            const x = Run.of(outs[0][0..room], in, start, true);
            const y = Run.of(outs[1][0..room], in, start, false);
            try std.testing.expectEqual(x.err, y.err);
            try std.testing.expectEqualStrings(x.msg, y.msg);
            try std.testing.expectEqual(x.state.n, y.state.n);
            try std.testing.expectEqual(x.state.pos, y.state.pos);
            try std.testing.expectEqual(x.state.bitcnt, y.state.bitcnt);
            try std.testing.expectEqual(x.state.bitbuf, y.state.bitbuf);
            try std.testing.expectEqualSlices(u8, outs[0][0..x.state.n], outs[1][0..y.state.n]);
            if (turn == 0) try std.testing.expectEqualSlices(u8, text, outs[1][0..y.state.n]);
            errors[
                if (x.err) |e| switch (e) {
                    error.BadData => 1,
                    error.TooLong => 2,
                    error.Truncated => 3,
                } else 0
            ] += 1;
        }
    }
    // Each kind of end came up.
    for (errors) |n| try std.testing.expect(n > 20);
}
