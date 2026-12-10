//! The sorts of `lsort` (more.zig): a stable sort by compare for strings,
//! and a stable radix sort for integers and reals. Both give the order of
//! the stable merge sort of Tcl for each total order of the keys.
//!
//! `sort` is the shape of Timsort as Tim Peters describes it in
//! listsort.txt of CPython, with the merge policy of Powersort (Munro and
//! Wild, "Nearly-Optimal Mergesorts", ESA 2018):
//!
//! - The array splits into natural runs: a run that does not decrease,
//!   or one that strictly decreases, which the sort reverses in place (a
//!   strict run has no equal pair, so the reverse keeps the sort stable).
//!   A run shorter than `minrun` grows to it with a binary insertion sort,
//!   which puts an element after each equal one. `minrun` is 32 to 64,
//!   so that the count of runs is a power of two or a little less.
//! - Each new run gets a power: the first bit where the midpoints of it
//!   and of the run before differ, as fractions of the array. The runs on
//!   the stack that have a greater power merge first. So the merges form
//!   a tree that is near the best for the lengths of the runs.
//! - A merge first gallops: the elements of the left run that are not
//!   greater than the first of the right stay, and the elements of the
//!   right run that are not less than the last of the left stay. Then it
//!   copies the shorter run to `tmp` and merges from the front (left in
//!   `tmp`) or from the back (right in `tmp`). When one run wins
//!   `min_gallop` times in a row, the merge searches with exponential
//!   steps for the end of the wins, and `min_gallop` adapts to the data.
//!
//! An array that is sorted already costs n - 1 compares, and one in
//! reverse costs the same and a reverse.
//!
//! `radix` sorts pairs of a 64-bit key and a position with a stable LSD
//! radix sort, 8 bits for each pass. A pass whose byte is the same in
//! each key is skipped, so small integers take few passes. The caller
//! maps an integer or a real to a key whose unsigned order is the order
//! of the numbers.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");

/// Sorts `items` stably by `lessThan`, with `tmp` of at least half the
/// length of `items` as the buffer of the merges.
pub fn sort(comptime T: type, items: []T, tmp: []T, ctx: anytype, comptime lessThan: fn (@TypeOf(ctx), T, T) bool) void {
    const S = Sorter(T, @TypeOf(ctx), lessThan);
    var s: S = .{ .a = items, .tmp = tmp, .ctx = ctx };
    s.run();
}

/// The length of the shortest run, for an array of `n` elements.
fn minRun(n: usize) usize {
    var m = n;
    var r: usize = 0;
    while (m >= 64) {
        r |= m & 1;
        m >>= 1;
    }
    return m + r;
}

/// The power of the boundary between a run at `s1` of `n1` elements and
/// the next run of `n2` elements, in an array of `n`: the first bit
/// where the two midpoints differ.
fn power(s1: usize, n1: usize, n2: usize, n: usize) u8 {
    // The midpoints as fractions with the denominator 2n.
    var a: u128 = 2 * @as(u128, s1) + n1;
    var b: u128 = a + n1 + n2;
    const d: u128 = 2 * @as(u128, n);
    var p: u8 = 0;
    while (true) {
        p += 1;
        a *= 2;
        b *= 2;
        const qa = a / d;
        const qb = b / d;
        if (qa != qb) return p;
        a -= qa * d;
        b -= qb * d;
    }
}

fn Sorter(comptime T: type, comptime C: type, comptime lessThan: fn (C, T, T) bool) type {
    return struct {
        a: []T,
        tmp: []T,
        ctx: C,
        min_gallop: usize = 7,
        stack: [64]Run = undefined,
        depth: usize = 0,

        const Self = @This();
        const Run = struct { start: usize, len: usize, power: u8 };

        fn lt(s: *Self, x: T, y: T) bool {
            return lessThan(s.ctx, x, y);
        }

        fn run(s: *Self) void {
            const n = s.a.len;
            if (n < 2) return;
            if (n < 64) {
                const r = s.countRun(0);
                s.insertion(0, n, r);
                return;
            }
            const minrun = minRun(n);
            var cur = s.nextRun(0, minrun);
            var lo = cur.len;
            while (lo < n) {
                const nxt = s.nextRun(lo, minrun);
                const pw = power(cur.start, cur.len, nxt.len, n);
                // The runs of the stack with a greater power merge first.
                while (s.depth > 0 and s.stack[s.depth - 1].power > pw) {
                    s.depth -= 1;
                    const top = s.stack[s.depth];
                    s.merge(top.start, top.len, cur.len);
                    cur = .{ .start = top.start, .len = top.len + cur.len, .power = 0 };
                }
                s.stack[s.depth] = .{ .start = cur.start, .len = cur.len, .power = pw };
                s.depth += 1;
                cur = nxt;
                lo += nxt.len;
            }
            while (s.depth > 0) {
                s.depth -= 1;
                const top = s.stack[s.depth];
                s.merge(top.start, top.len, cur.len);
                cur = .{ .start = top.start, .len = top.len + cur.len, .power = 0 };
            }
        }

        /// The natural run at `lo`, grown to `minrun` with insertion.
        fn nextRun(s: *Self, lo: usize, minrun: usize) Run {
            var len = s.countRun(lo);
            if (len < minrun) {
                const want = @min(minrun, s.a.len - lo);
                s.insertion(lo, lo + want, len);
                len = want;
            }
            return .{ .start = lo, .len = len, .power = 0 };
        }

        /// The length of the run at `lo`: it does not decrease, or it
        /// strictly decreases and is reversed here.
        fn countRun(s: *Self, lo: usize) usize {
            const a = s.a;
            if (lo + 1 >= a.len) return a.len - lo;
            var hi = lo + 1;
            if (s.lt(a[hi], a[lo])) {
                while (hi + 1 < a.len and s.lt(a[hi + 1], a[hi])) hi += 1;
                std.mem.reverse(T, a[lo .. hi + 1]);
            } else {
                while (hi + 1 < a.len and !s.lt(a[hi + 1], a[hi])) hi += 1;
            }
            return hi + 1 - lo;
        }

        /// Sorts `a[lo..hi]`, whose first `sorted` elements are in order,
        /// with a binary insertion after each equal element.
        fn insertion(s: *Self, lo: usize, hi: usize, sorted: usize) void {
            const a = s.a;
            var i = lo + @max(sorted, 1);
            while (i < hi) : (i += 1) {
                const x = a[i];
                var l = lo;
                var r = i;
                while (l < r) {
                    const m = l + (r - l) / 2;
                    if (s.lt(x, a[m])) r = m else l = m + 1;
                }
                std.mem.copyBackwards(T, a[l + 1 .. i + 1], a[l..i]);
                a[l] = x;
            }
        }

        /// The first position in `run` where `x` could go before each
        /// element that is not less than it (`left`), or after each one
        /// that is not greater (`!left`), with steps from `hint`.
        fn gallop(s: *Self, x: T, run_: []const T, hint: usize, comptime left: bool) usize {
            const n = run_.len;
            // `before(y)`: x goes after y.
            const S = struct {
                fn before(self: *Self, xv: T, y: T) bool {
                    return if (left) self.lt(y, xv) else !self.lt(xv, y);
                }
            };
            var lastofs: usize = 0;
            var ofs: usize = 1;
            if (S.before(s, x, run_[hint])) {
                // Search to the right of the hint.
                const max = n - hint;
                while (ofs < max and S.before(s, x, run_[hint + ofs])) {
                    lastofs = ofs;
                    ofs = (ofs << 1) + 1;
                }
                if (ofs > max) ofs = max;
                lastofs += hint + 1;
                ofs += hint;
            } else {
                // Search to the left of the hint.
                const max = hint + 1;
                while (ofs < max and !S.before(s, x, run_[hint - ofs])) {
                    lastofs = ofs;
                    ofs = (ofs << 1) + 1;
                }
                if (ofs > max) ofs = max;
                const t = lastofs;
                lastofs = hint + 1 - ofs;
                ofs = hint - t;
            }
            // The position is in [lastofs, ofs].
            var l = lastofs;
            var r = ofs;
            while (l < r) {
                const m = l + (r - l) / 2;
                if (S.before(s, x, run_[m])) l = m + 1 else r = m;
            }
            return r;
        }

        /// Merges the adjacent runs `a[start..start+n1]` and the next `n2`.
        fn merge(s: *Self, start: usize, n1_in: usize, n2_in: usize) void {
            var base1 = start;
            var n1 = n1_in;
            const base2 = start + n1_in;
            var n2 = n2_in;
            // The elements of the left run that are not greater than the
            // first of the right are in place.
            const k = s.gallop(s.a[base2], s.a[base1 .. base1 + n1], 0, false);
            base1 += k;
            n1 -= k;
            if (n1 == 0) return;
            // The elements of the right run that are not less than the
            // last of the left are in place.
            n2 = s.gallop(s.a[base1 + n1 - 1], s.a[base2 .. base2 + n2], n2 - 1, true);
            if (n2 == 0) return;
            if (n1 <= n2) s.mergeLo(base1, n1, n2) else s.mergeHi(base1, n1, n2);
        }

        /// The merge from the front, with the left run in `tmp`.
        fn mergeLo(s: *Self, base1: usize, n1_in: usize, n2_in: usize) void {
            const a = s.a;
            var n1 = n1_in;
            var n2 = n2_in;
            const t = s.tmp[0..n1];
            @memcpy(t, a[base1 .. base1 + n1]);
            var i: usize = 0; // in t
            var j: usize = base1 + n1; // in a, the right run
            var d: usize = base1; // the destination
            // The first of the right run is less than the first of the left.
            a[d] = a[j];
            d += 1;
            j += 1;
            n2 -= 1;
            if (n2 == 0) {
                @memcpy(a[d .. d + n1], t[i .. i + n1]);
                return;
            }
            if (n1 == 1) {
                std.mem.copyForwards(T, a[d .. d + n2], a[j .. j + n2]);
                a[d + n2] = t[i];
                return;
            }
            outer: while (true) {
                var c1: usize = 0;
                var c2: usize = 0;
                // One element at a time, until a run wins min_gallop times.
                while (true) {
                    if (s.lt(a[j], t[i])) {
                        a[d] = a[j];
                        d += 1;
                        j += 1;
                        n2 -= 1;
                        c2 += 1;
                        c1 = 0;
                        if (n2 == 0) break :outer;
                    } else {
                        a[d] = t[i];
                        d += 1;
                        i += 1;
                        n1 -= 1;
                        c1 += 1;
                        c2 = 0;
                        if (n1 == 1) break :outer;
                    }
                    if (c1 >= s.min_gallop or c2 >= s.min_gallop) break;
                }
                // Galloping, while the runs win in long stretches.
                s.min_gallop += 1;
                while (true) {
                    if (s.min_gallop > 1) s.min_gallop -= 1;
                    c1 = s.gallop(a[j], t[i .. i + n1], 0, false);
                    if (c1 > 0) {
                        @memcpy(a[d .. d + c1], t[i .. i + c1]);
                        d += c1;
                        i += c1;
                        n1 -= c1;
                        if (n1 <= 1) break :outer;
                    }
                    a[d] = a[j];
                    d += 1;
                    j += 1;
                    n2 -= 1;
                    if (n2 == 0) break :outer;
                    c2 = s.gallop(t[i], a[j .. j + n2], 0, true);
                    if (c2 > 0) {
                        std.mem.copyForwards(T, a[d .. d + c2], a[j .. j + c2]);
                        d += c2;
                        j += c2;
                        n2 -= c2;
                        if (n2 == 0) break :outer;
                    }
                    a[d] = t[i];
                    d += 1;
                    i += 1;
                    n1 -= 1;
                    if (n1 == 1) break :outer;
                    if (c1 < 7 and c2 < 7) break;
                }
                s.min_gallop += 1;
            }
            if (n1 == 1) {
                // The rest of the right run, then the last of the left.
                std.mem.copyForwards(T, a[d .. d + n2], a[j .. j + n2]);
                a[d + n2] = t[i];
            } else if (n1 > 0) {
                @memcpy(a[d .. d + n1], t[i .. i + n1]);
            }
        }

        /// The merge from the back, with the right run in `tmp`.
        fn mergeHi(s: *Self, base1: usize, n1_in: usize, n2_in: usize) void {
            const a = s.a;
            var n1 = n1_in;
            var n2 = n2_in;
            const base2 = base1 + n1;
            const t = s.tmp[0..n2];
            @memcpy(t, a[base2 .. base2 + n2]);
            // Indexes one past the last element of each part.
            var i = base1 + n1; // the left run in a
            var j = n2; // in t
            var d = base2 + n2; // the destination
            // The last of the left run is greater than the last of the right.
            d -= 1;
            i -= 1;
            a[d] = a[i];
            n1 -= 1;
            if (n1 == 0) {
                @memcpy(a[d - n2 .. d], t[0..n2]);
                return;
            }
            if (n2 == 1) {
                d -= n1;
                i -= n1;
                std.mem.copyBackwards(T, a[d .. d + n1], a[i .. i + n1]);
                a[d - 1] = t[0];
                return;
            }
            outer: while (true) {
                var c1: usize = 0;
                var c2: usize = 0;
                while (true) {
                    if (s.lt(t[j - 1], a[i - 1])) {
                        d -= 1;
                        i -= 1;
                        a[d] = a[i];
                        n1 -= 1;
                        c1 += 1;
                        c2 = 0;
                        if (n1 == 0) break :outer;
                    } else {
                        d -= 1;
                        j -= 1;
                        a[d] = t[j];
                        n2 -= 1;
                        c2 += 1;
                        c1 = 0;
                        if (n2 == 1) break :outer;
                    }
                    if (c1 >= s.min_gallop or c2 >= s.min_gallop) break;
                }
                s.min_gallop += 1;
                while (true) {
                    if (s.min_gallop > 1) s.min_gallop -= 1;
                    // The elements of the left run greater than t[j-1].
                    const keep = s.gallop(t[j - 1], a[base1 .. base1 + n1], n1 - 1, false);
                    c1 = n1 - keep;
                    if (c1 > 0) {
                        d -= c1;
                        i -= c1;
                        std.mem.copyBackwards(T, a[d .. d + c1], a[i .. i + c1]);
                        n1 -= c1;
                        if (n1 == 0) break :outer;
                    }
                    d -= 1;
                    j -= 1;
                    a[d] = t[j];
                    n2 -= 1;
                    if (n2 == 1) break :outer;
                    // The elements of the right run not less than a[i-1].
                    const keep2 = s.gallop(a[i - 1], t[0..n2], n2 - 1, true);
                    c2 = n2 - keep2;
                    if (c2 > 0) {
                        d -= c2;
                        j -= c2;
                        @memcpy(a[d .. d + c2], t[j .. j + c2]);
                        n2 -= c2;
                        if (n2 <= 1) break :outer;
                    }
                    d -= 1;
                    i -= 1;
                    a[d] = a[i];
                    n1 -= 1;
                    if (n1 == 0) break :outer;
                    if (c1 < 7 and c2 < 7) break;
                }
                s.min_gallop += 1;
            }
            if (n2 == 1) {
                // The rest of the left run moves right, then the first of t.
                d -= n1;
                i -= n1;
                std.mem.copyBackwards(T, a[d .. d + n1], a[i .. i + n1]);
                a[d - 1] = t[0];
            } else if (n2 > 0) {
                @memcpy(a[d - n2 .. d], t[0..n2]);
            }
        }
    };
}

/// A key of `radix` and the position of its element.
pub const Pair = struct { key: u64, pos: u32 };

/// The key of an integer: its order as unsigned is the order of the
/// integers.
pub fn intKey(i: i64) u64 {
    return @as(u64, @bitCast(i)) ^ (1 << 63);
}

/// The key of a real that is no NaN. -0.0 has the key of 0.0, since the
/// two are equal.
pub fn realKey(f: f64) u64 {
    const g = if (f == 0) 0.0 else f;
    const b: u64 = @bitCast(g);
    return if (b >> 63 != 0) ~b else b | (1 << 63);
}

/// Sorts `items` stably by key, with `tmp` of the same length.
pub fn radix(items: []Pair, tmp: []Pair) void {
    const n = items.len;
    if (n < 2) return;
    var counts: [8][256]u32 = @splat(@splat(0));
    for (items) |p| {
        inline for (0..8) |b| counts[b][@as(u8, @truncate(p.key >> (b * 8)))] += 1;
    }
    var src = items;
    var dst = tmp[0..n];
    var in_tmp = false;
    for (0..8) |b| {
        const c = &counts[b];
        // A byte that is the same in each key orders nothing.
        const first: u8 = @truncate(src[0].key >> @intCast(b * 8));
        if (c[first] == n) continue;
        var pos: [256]u32 = undefined;
        var sum: u32 = 0;
        for (0..256) |v| {
            pos[v] = sum;
            sum += c[v];
        }
        const shift: u6 = @intCast(b * 8);
        for (src) |p| {
            const v: u8 = @truncate(p.key >> shift);
            dst[pos[v]] = p;
            pos[v] += 1;
        }
        const t = src;
        src = dst;
        dst = t;
        in_tmp = !in_tmp;
    }
    if (in_tmp) @memcpy(items, src);
}

// ---- Tests

const TestCtx = struct {
    fn lessKey(_: void, x: [2]u32, y: [2]u32) bool {
        return x[0] < y[0];
    }
};

fn checkStable(a: []const [2]u32) !void {
    for (a[0 .. a.len - 1], a[1..]) |x, y| {
        try std.testing.expect(x[0] <= y[0]);
        if (x[0] == y[0]) try std.testing.expect(x[1] < y[1]);
    }
}

test "sort: stable on random keys, runs, reversed runs, and few values" {
    var prng: std.Random.DefaultPrng = .init(42);
    const r = prng.random();
    const a = std.testing.allocator;
    for ([_]usize{ 0, 1, 2, 5, 31, 63, 64, 65, 200, 1000, 5000, 33333 }) |n| {
        for (0..6) |shape| {
            const xs = try a.alloc([2]u32, n);
            defer a.free(xs);
            for (xs, 0..) |*x, i| {
                const k: u32 = switch (shape) {
                    0 => r.int(u32),
                    1 => r.uintLessThan(u32, 4),
                    2 => @intCast(i),
                    3 => @intCast(n - i),
                    4 => @intCast(i / 50 + (if (i % 50 == 0) r.uintLessThan(u32, 3) else 0)),
                    else => @intCast(if ((i / 100) % 2 == 0) i else n - i),
                };
                x.* = .{ k, @intCast(i) };
            }
            const tmp = try a.alloc([2]u32, n);
            defer a.free(tmp);
            sort([2]u32, xs, tmp, {}, TestCtx.lessKey);
            if (n > 1) try checkStable(xs);
        }
    }
}

test "radix: stable, and the keys of integers and reals keep their order" {
    var prng: std.Random.DefaultPrng = .init(7);
    const r = prng.random();
    const a = std.testing.allocator;
    const n = 4000;
    const xs = try a.alloc(Pair, n);
    defer a.free(xs);
    const tmp = try a.alloc(Pair, n);
    defer a.free(tmp);
    const ints = [_]i64{ std.math.minInt(i64), -5, -1, 0, 1, 7, std.math.maxInt(i64) };
    for (xs, 0..) |*x, i| x.* = .{ .key = intKey(ints[r.uintLessThan(usize, ints.len)]), .pos = @intCast(i) };
    radix(xs, tmp);
    for (xs[0 .. n - 1], xs[1..]) |x, y| {
        try std.testing.expect(x.key <= y.key);
        if (x.key == y.key) try std.testing.expect(x.pos < y.pos);
    }
    const reals = [_]f64{ -std.math.inf(f64), -1e300, -2.5, -0.0, 0.0, 1e-300, 3.25, std.math.inf(f64) };
    for (reals[0 .. reals.len - 1], reals[1..]) |x, y| {
        if (x == y) try std.testing.expectEqual(realKey(x), realKey(y)) else try std.testing.expect(realKey(x) < realKey(y));
    }
    for (ints[0 .. ints.len - 1], ints[1..]) |x, y| try std.testing.expect(intKey(x) < intKey(y));
}
