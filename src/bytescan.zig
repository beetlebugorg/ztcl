//! Fast scans of bytes: the first byte of a set, the first byte out of
//! it, and the count of the bytes of a set, a vector of bytes at a time.
//!
//! A `Set` is a table of 256 booleans made at compile time, with `of`
//! (some bytes), `range` (a range of bytes), `with` (a union), and `not`
//! (the other bytes). `find(set, s, from)` gives the index of the first
//! byte of `s` at or after `from` in the set, or `s.len`. `skip` gives the
//! first byte out of the set, and `count` the bytes in it.
//!
//! The vector test of a set is made at compile time from the runs of
//! the table: a run of one byte is one compare (`v == c`), a run from 0
//! or to 255 is one compare (`v <= hi`, `v >= lo`), and another run is a
//! subtraction and one compare (`v -% lo <= hi - lo`). The test uses the
//! runs of the set or of the other bytes, the shorter list, so `not` adds
//! no compare. The masks of the runs join as an integer of one bit for each
//! byte, and `@ctz` gives the first match. The bytes after the last full
//! vector go one at a time through the table.
//!
//! A `Dyn` is a set made at run time, such as the characters of a Tcl
//! command: up to `max_runs` runs of the set or of the other bytes go
//! through the vector loop, and a set with more runs is tested one byte
//! at a time through its table.
//!
//! The vector length is the one that std suggests for bytes on the
//! target (32 with AVX2, 16 with SSE2 or NEON), and at most 64. The module
//! imports only std, so each module of the build can import it
//! (`bytescan` in build.zig): the HTML parser, the JSON parser, the
//! templates, and the regular expressions use it.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

/// The bytes of a vector.
pub const lanes: comptime_int = @min(64, std.simd.suggestVectorLength(u8) orelse 16);
const V = @Vector(lanes, u8);
const Mask = @Int(.unsigned, lanes);

pub const Set = struct {
    table: [256]bool = @splat(false),

    /// The set of the bytes of `bytes`.
    pub fn of(comptime bytes: []const u8) Set {
        @setEvalBranchQuota(10_000);
        var s: Set = .{};
        for (bytes) |c| s.table[c] = true;
        return s;
    }

    /// The set of the bytes from `lo` to `hi`, both in it.
    pub fn range(comptime lo: u8, comptime hi: u8) Set {
        @setEvalBranchQuota(10_000);
        var s: Set = .{};
        for (lo..@as(usize, hi) + 1) |c| s.table[c] = true;
        return s;
    }

    /// The bytes of either set.
    pub fn with(comptime a: Set, comptime b: Set) Set {
        @setEvalBranchQuota(10_000);
        var s: Set = .{};
        for (0..256) |c| s.table[c] = a.table[c] or b.table[c];
        return s;
    }

    /// The bytes of `a` that are not in `b`.
    pub fn without(comptime a: Set, comptime b: Set) Set {
        @setEvalBranchQuota(10_000);
        var s: Set = .{};
        for (0..256) |c| s.table[c] = a.table[c] and !b.table[c];
        return s;
    }

    /// The other bytes.
    pub fn not(comptime a: Set) Set {
        @setEvalBranchQuota(10_000);
        var s: Set = .{};
        for (0..256) |c| s.table[c] = !a.table[c];
        return s;
    }

    pub fn has(comptime a: Set, c: u8) bool {
        return a.table[c];
    }
};

const Run = struct { lo: u8, hi: u8 };

fn runCount(comptime set: Set) usize {
    @setEvalBranchQuota(10_000);
    var n: usize = 0;
    for (0..256) |c| {
        if (set.table[c] and (c == 0 or !set.table[c - 1])) n += 1;
    }
    return n;
}

fn runsOf(comptime set: Set) [runCount(set)]Run {
    @setEvalBranchQuota(10_000);
    var out: [runCount(set)]Run = undefined;
    var n: usize = 0;
    var c: usize = 0;
    while (c < 256) {
        if (!set.table[c]) {
            c += 1;
            continue;
        }
        const lo = c;
        while (c < 256 and set.table[c]) c += 1;
        out[n] = .{ .lo = lo, .hi = c - 1 };
        n += 1;
    }
    return out;
}

/// The plan of the vector test of a set: the runs to compare, and
/// whether the result is the other bytes.
fn Plan(comptime set: Set) type {
    @setEvalBranchQuota(20_000);
    const neg = runCount(set.not()) < runCount(set);
    return struct {
        const runs = runsOf(if (neg) set.not() else set);
        const negate = neg;
    };
}

/// One bit for each byte of `v` in the set.
inline fn mask(comptime set: Set, v: V) Mask {
    const P = Plan(set);
    var m: Mask = 0;
    inline for (P.runs) |r| {
        const b: @Vector(lanes, bool) = if (r.lo == r.hi)
            v == @as(V, @splat(r.lo))
        else if (r.lo == 0)
            v <= @as(V, @splat(r.hi))
        else if (r.hi == 255)
            v >= @as(V, @splat(r.lo))
        else
            (v -% @as(V, @splat(r.lo))) <= @as(V, @splat(r.hi - r.lo));
        m |= @bitCast(b);
    }
    return if (P.negate) ~m else m;
}

/// The index of the first byte of `s` at or after `from` in `set`, or
/// `s.len`.
pub inline fn find(comptime set: Set, s: []const u8, from: usize) usize {
    var i = from;
    while (i + lanes <= s.len) : (i += lanes) {
        const m = mask(set, s[i..][0..lanes].*);
        if (m != 0) return i + @ctz(m);
    }
    while (i < s.len) : (i += 1) {
        if (set.table[s[i]]) return i;
    }
    return s.len;
}

/// The index of the first byte of `s` at or after `from` that is not in
/// `set`, or `s.len`.
pub inline fn skip(comptime set: Set, s: []const u8, from: usize) usize {
    return find(comptime set.not(), s, from);
}

/// The number of the bytes of `s` in `set`.
pub fn count(comptime set: Set, s: []const u8) usize {
    var n: usize = 0;
    var i: usize = 0;
    while (i + lanes <= s.len) : (i += lanes) n += @popCount(mask(set, s[i..][0..lanes].*));
    for (s[i..]) |c| n += @intFromBool(set.table[c]);
    return n;
}

/// True when no byte of `s` is in `set`.
pub inline fn none(comptime set: Set, s: []const u8) bool {
    return find(set, s, 0) == s.len;
}

/// The first index at or after `from` of `needle` in `hay`, or null. A
/// vector compares the first byte of `needle` at each of its places and
/// the last byte at the place `needle.len - 1` later; a place with both
/// is a candidate, and only a candidate compares the whole needle.
pub fn indexOf(hay: []const u8, from: usize, needle: []const u8) ?usize {
    const n = needle.len;
    if (n == 0) return if (from <= hay.len) from else null;
    if (n > hay.len or from > hay.len - n) return null;
    if (n == 1) {
        const i = std.mem.indexOfScalarPos(u8, hay, from, needle[0]);
        return i;
    }
    const first: V = @splat(needle[0]);
    const last: V = @splat(needle[n - 1]);
    var i = from;
    while (i + n - 1 + lanes <= hay.len) : (i += lanes) {
        const a: V = hay[i..][0..lanes].*;
        const b: V = hay[i + n - 1 ..][0..lanes].*;
        var m: Mask = @as(Mask, @bitCast(a == first)) & @as(Mask, @bitCast(b == last));
        while (m != 0) : (m &= m - 1) {
            const at = i + @ctz(m);
            if (std.mem.eql(u8, hay[at + 1 ..][0 .. n - 2], needle[1 .. n - 1])) return at;
        }
    }
    while (i + n <= hay.len) : (i += 1) {
        if (hay[i] == needle[0] and std.mem.eql(u8, hay[i..][0..n], needle)) return i;
    }
    return null;
}

/// The last index of `needle` in `hay`, or null: the reverse form of
/// `indexOf`.
pub fn lastIndexOf(hay: []const u8, needle: []const u8) ?usize {
    const n = needle.len;
    if (n == 0) return hay.len;
    if (n > hay.len) return null;
    if (n == 1) return std.mem.lastIndexOfScalar(u8, hay, needle[0]);
    const first: V = @splat(needle[0]);
    const last: V = @splat(needle[n - 1]);
    // The places of [i, i + lanes) are candidates; i goes down.
    var end = hay.len - n + 1;
    while (end >= lanes) : (end -= lanes) {
        const i = end - lanes;
        const a: V = hay[i..][0..lanes].*;
        const b: V = hay[i + n - 1 ..][0..lanes].*;
        var m: Mask = @as(Mask, @bitCast(a == first)) & @as(Mask, @bitCast(b == last));
        while (m != 0) {
            const k = lanes - 1 - @clz(m);
            const at = i + k;
            if (std.mem.eql(u8, hay[at + 1 ..][0 .. n - 2], needle[1 .. n - 1])) return at;
            m &= ~(@as(Mask, 1) << @intCast(k));
        }
    }
    while (end > 0) {
        end -= 1;
        if (hay[end] == needle[0] and std.mem.eql(u8, hay[end..][0..n], needle)) return end;
    }
    return null;
}

/// The end of the run of `s` from `from` that is whole characters of
/// WTF-8 (UTF-8 with the lone surrogates) with no byte of `stop`, a
/// vector at a time: the index of the first byte of `stop`, or of a
/// character start at most one vector before the first error, or
/// `s.len` (a character start). A caller
/// goes on from there one character at a time, and calls again after the
/// stop or the error.
///
/// The test of a vector uses masks of one bit for each byte: the
/// continuation bytes must be the bytes after the lead bytes (one after a
/// lead of 2, two after a lead of 3, three after a lead of 4), with the
/// bits past the vector carried into the next one. The lead bytes C0, C1,
/// and F5 to FF are errors, and so are an overlong form after E0 or F0
/// and a code point past U+10FFFF after F4.
pub fn wtf8End(comptime stop: Set, s: []const u8, from: usize) usize {
    const Vs = @Vector(lanes, u8);
    var i = from;
    // The continuation bytes that the last vector asks of this one, and
    // the bytes after an E0, F0, or F4 at its end.
    var want_in: Mask = 0;
    var e0_in: Mask = 0;
    var f0_in: Mask = 0;
    var f4_in: Mask = 0;
    while (i + lanes <= s.len) : (i += lanes) {
        const v: Vs = s[i..][0..lanes].*;
        const cont: Mask = @bitCast((v & @as(Vs, @splat(0xc0))) == @as(Vs, @splat(0x80)));
        const l2: Mask = @bitCast(v >= @as(Vs, @splat(0xc0)));
        const l3: Mask = @bitCast(v >= @as(Vs, @splat(0xe0)));
        const l4: Mask = @bitCast(v >= @as(Vs, @splat(0xf0)));
        const bad: Mask = @bitCast((v -% @as(Vs, @splat(0xc0)) <= @as(Vs, @splat(1))) | (v >= @as(Vs, @splat(0xf5))));
        const e0: Mask = @bitCast(v == @as(Vs, @splat(0xe0)));
        const f0: Mask = @bitCast(v == @as(Vs, @splat(0xf0)));
        const f4: Mask = @bitCast(v == @as(Vs, @splat(0xf4)));
        const below_a0: Mask = @bitCast(v < @as(Vs, @splat(0xa0)));
        const below_90: Mask = @bitCast(v < @as(Vs, @splat(0x90)));
        const want = (l2 << 1) | (l3 << 2) | (l4 << 3) | want_in;
        const err = bad | (cont ^ want) | (((e0 << 1) | e0_in) & below_a0) | (((f0 << 1) | f0_in) & below_90) |
            (((f4 << 1) | f4_in) & ~below_90);
        const stops = mask(stop, v);
        if (err != 0 or stops != 0) {
            // A stop before the first error is the answer, when no
            // character of this vector is open there. Else the answer is
            // the start of the character open at the start of the vector:
            // the text before it has no error.
            if (stops != 0 and (err == 0 or @ctz(stops) < @ctz(err))) return i + @ctz(stops);
            return openStart(s, from, i, want_in);
        }
        const top = lanes - 1;
        want_in = (l2 >> top) | (l3 >> (top - 1)) | (l4 >> (top - 2));
        e0_in = e0 >> top;
        f0_in = f0 >> top;
        f4_in = f4 >> top;
    }
    // The tail is the caller's, from the start of a character that the
    // last vector began.
    return openStart(s, from, i, want_in);
}

/// The start of the character open at `i`: `i` when `want_in` asks no
/// continuation byte of it, else the lead byte of the character, in the
/// 3 bytes before `i`.
fn openStart(s: []const u8, from: usize, i: usize, want_in: anytype) usize {
    if (want_in == 0) return i;
    var j = i;
    while (j > from) {
        j -= 1;
        if (s[j] & 0xc0 != 0x80) break;
    }
    return j;
}

/// The most runs of a `Dyn` for the vector loop.
pub const max_runs = 8;

/// A set of bytes made at run time.
pub const Dyn = struct {
    table: [256]bool,
    runs: [max_runs]Run = undefined,
    /// The count of `runs`, or null when the set has more runs than
    /// `max_runs` both ways.
    n: ?u8,
    negate: bool,

    pub fn init(table: [256]bool) Dyn {
        var d: Dyn = .{ .table = table, .n = null, .negate = false };
        inline for (.{ false, true }) |neg| {
            var n: u8 = 0;
            var c: usize = 0;
            const fits = while (c < 256) {
                if (table[c] == neg) {
                    c += 1;
                    continue;
                }
                const lo = c;
                while (c < 256 and table[c] != neg) c += 1;
                if (n == max_runs) break false;
                d.runs[n] = .{ .lo = @intCast(lo), .hi = @intCast(c - 1) };
                n += 1;
            } else true;
            if (fits) {
                d.n = n;
                d.negate = neg;
                return d;
            }
        }
        return d;
    }

    /// The set of the bytes of `bytes`.
    pub fn of(bytes: []const u8) Dyn {
        var t: [256]bool = @splat(false);
        for (bytes) |c| t[c] = true;
        return init(t);
    }

    /// The other bytes.
    pub fn not(d: *const Dyn) Dyn {
        var t: [256]bool = undefined;
        for (&t, d.table) |*x, y| x.* = !y;
        return init(t);
    }

    inline fn mask(d: *const Dyn, n: u8, v: V) Mask {
        var m: Mask = 0;
        for (d.runs[0..n]) |r| m |= @bitCast((v -% @as(V, @splat(r.lo))) <= @as(V, @splat(r.hi - r.lo)));
        return if (d.negate) ~m else m;
    }

    /// The index of the first byte of `s` at or after `from` in the set,
    /// or `s.len`.
    pub fn find(d: *const Dyn, s: []const u8, from: usize) usize {
        var i = from;
        if (d.n) |n| {
            while (i + lanes <= s.len) : (i += lanes) {
                const m = d.mask(n, s[i..][0..lanes].*);
                if (m != 0) return i + @ctz(m);
            }
        }
        while (i < s.len) : (i += 1) {
            if (d.table[s[i]]) return i;
        }
        return s.len;
    }

    /// The number of the bytes of `s` in the set.
    pub fn count(d: *const Dyn, s: []const u8) usize {
        var c: usize = 0;
        var i: usize = 0;
        if (d.n) |n| {
            while (i + lanes <= s.len) : (i += lanes) c += @popCount(d.mask(n, s[i..][0..lanes].*));
        }
        for (s[i..]) |b| c += @intFromBool(d.table[b]);
        return c;
    }
};

fn findRef(set: Set, s: []const u8, from: usize) usize {
    var i = from;
    while (i < s.len) : (i += 1) if (set.table[s[i]]) return i;
    return s.len;
}

fn checkSet(comptime set: Set, buf: []const u8) !void {
    for (0..@min(buf.len, 3 * lanes) + 1) |from| {
        try std.testing.expectEqual(findRef(set, buf, from), find(set, buf, from));
        try std.testing.expectEqual(findRef(comptime set.not(), buf, from), skip(set, buf, from));
    }
    var n: usize = 0;
    for (buf) |c| n += @intFromBool(set.table[c]);
    try std.testing.expectEqual(n, count(set, buf));
}

test "bytescan: find, skip, and count agree with the table" {
    var prng: std.Random.DefaultPrng = .init(0x5eed);
    const r = prng.random();
    var buf: [5 * 64 + 7]u8 = undefined;
    const sets = .{
        comptime Set.of("<&"),
        comptime Set.of("\"\\").with(Set.range(0, 0x1f)),
        comptime Set.range(0x80, 0xff),
        comptime Set.of("&<>\"'`="),
        comptime Set.range(0x20, 0x7e).without(Set.of("&<")).not(),
        comptime Set.of(""),
        comptime Set.range(0, 255),
        comptime Set.range(0x41, 0x5a).with(Set.range(0x61, 0x7a)),
    };
    for (0..200) |round| {
        // Text with few matches, and random bytes.
        for (&buf) |*c| c.* = if (round % 2 == 0) r.intRangeAtMost(u8, 0x20, 0x7e) else r.int(u8);
        inline for (sets) |set| {
            for ([_]usize{ 0, 1, lanes - 1, lanes, lanes + 1, 2 * lanes + 3, buf.len }) |len| {
                try checkSet(set, buf[0..len]);
            }
        }
    }
}

test "bytescan: a Dyn agrees with its table" {
    var prng: std.Random.DefaultPrng = .init(0xd1);
    const r = prng.random();
    var buf: [4 * 64 + 9]u8 = undefined;
    for (0..400) |round| {
        // Sets of a few bytes, of many runs, and of nearly all bytes.
        var t: [256]bool = @splat(false);
        const k = r.uintLessThan(usize, if (round % 3 == 0) 256 else 12);
        for (0..k) |_| t[r.int(u8)] = true;
        if (round % 5 == 0) {
            for (&t) |*x| x.* = !x.*;
        }
        const d: Dyn = .init(t);
        const set: Set = .{ .table = t };
        for (&buf) |*c| c.* = if (round % 2 == 0) r.intRangeAtMost(u8, 0x20, 0x7e) else r.int(u8);
        for (0..buf.len + 1) |from| try std.testing.expectEqual(findRef(set, &buf, from), d.find(&buf, from));
        var n: usize = 0;
        for (buf) |c| n += @intFromBool(t[c]);
        try std.testing.expectEqual(n, d.count(&buf));
        var nt: Set = .{};
        for (&nt.table, t) |*x, y| x.* = !y;
        try std.testing.expectEqual(findRef(nt, &buf, 0), d.not().find(&buf, 0));
    }
    // More than max_runs runs both ways: the table.
    const odd: Dyn = .of("acegikmoqsuwy");
    try std.testing.expect(odd.n == null);
    try std.testing.expectEqual(@as(usize, 2), odd.find("bdcf", 0));
}

/// The length of the WTF-8 character at the start of `s`, or 0.
fn wtf8Len(s: []const u8) usize {
    const b = s[0];
    if (b < 0x80) return 1;
    const n: usize = if (b >= 0xc2 and b <= 0xdf) 2 else if (b >= 0xe0 and b <= 0xef) 3 else if (b >= 0xf0 and b <= 0xf4) 4 else return 0;
    if (s.len < n) return 0;
    for (s[1..n]) |c| if (c & 0xc0 != 0x80) return 0;
    if (b == 0xe0 and s[1] < 0xa0) return 0;
    if (b == 0xf0 and s[1] < 0x90) return 0;
    if (b == 0xf4 and s[1] > 0x8f) return 0;
    return n;
}

test "bytescan: wtf8End stops at a character start at or before the first error" {
    var prng: std.Random.DefaultPrng = .init(0x77);
    const r = prng.random();
    const pieces = [_][]const u8{ "a", "\r", "é", "日", "\u{1f600}", "\xed\xa0\x80", "\xc0\xaf", "\xe0\x80\x80", "\xf0\x80\x80\x80", "\xf4\x90\x80\x80", "\x80", "\xff", "\xc3", "\xe6\x97", "\u{10ffff}", "\u{80}" };
    const stop = comptime Set.of("\r");
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(std.testing.allocator);
    for (0..3000) |round| {
        buf.clearRetainingCapacity();
        const n = r.uintLessThan(usize, 200);
        for (0..n) |_| {
            // Mostly good text, so the errors fall in each lane.
            const k = if (r.uintLessThan(u8, 10) < 8) r.uintLessThan(usize, 5) else r.uintLessThan(usize, pieces.len);
            try buf.appendSlice(std.testing.allocator, pieces[k]);
        }
        const s = buf.items;
        // The scalar answer: the first stop byte or bad character.
        var want: usize = 0;
        while (want < s.len and s[want] != '\r') {
            const l = wtf8Len(s[want..]);
            if (l == 0) break;
            want += l;
        }
        const got = wtf8End(stop, s, 0);
        // The vector may stop early, at a character start of good text,
        // but never past the scalar answer; the walk from there reaches
        // the same place.
        if (got > want) return error.PastTheError;
        var at = got;
        while (at < s.len and s[at] != '\r') {
            const l = wtf8Len(s[at..]);
            if (l == 0) break;
            at += l;
        }
        std.testing.expectEqual(want, at) catch |e| {
            std.debug.print("round {d}: got {d} want {d}\n", .{ round, got, want });
            return e;
        };
        // On clean text only the bytes after the last whole vector, and
        // the character open there, are left to the caller.
        if (want == s.len and got + lanes + 3 < s.len) return error.EarlyOnCleanText;
    }
}

test "bytescan: indexOf and lastIndexOf agree with std.mem" {
    var prng: std.Random.DefaultPrng = .init(0x1d);
    const r = prng.random();
    var hay: [300]u8 = undefined;
    var needle: [40]u8 = undefined;
    for (0..3000) |round| {
        // A few letters, so that the candidates are many.
        const hl = r.uintLessThan(usize, hay.len + 1);
        for (hay[0..hl]) |*c| c.* = "aab"[r.uintLessThan(usize, 3)];
        const nl = r.uintLessThan(usize, if (round % 4 == 0) needle.len else 6);
        for (needle[0..nl]) |*c| c.* = "aab"[r.uintLessThan(usize, 3)];
        const h = hay[0..hl];
        const nd = needle[0..nl];
        const from = r.uintLessThan(usize, hl + 2);
        const want: ?usize = if (from <= hl) std.mem.indexOfPos(u8, h, from, nd) else null;
        try std.testing.expectEqual(want, indexOf(h, from, nd));
        try std.testing.expectEqual(std.mem.lastIndexOf(u8, h, nd), lastIndexOf(h, nd));
    }
}

test "bytescan: a match in each lane and in the tail" {
    var buf: [3 * 64 + 5]u8 = @splat('a');
    for (0..buf.len) |at| {
        buf[at] = '<';
        try std.testing.expectEqual(at, find(comptime Set.of("<&"), &buf, 0));
        try std.testing.expectEqual(@as(usize, 1), count(comptime Set.of("<"), &buf));
        buf[at] = 'a';
    }
    try std.testing.expect(none(comptime Set.range(0x80, 0xff), &buf));
}
