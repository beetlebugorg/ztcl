//! An Aho-Corasick automaton for a fixed set of short patterns, built at
//! compile time, and the delimiter scan of `parse.zig` on it.
//!
//! The automaton is a trie of the patterns with a failure link on each
//! state, as in Aho and Corasick (1975), "Efficient string matching". The
//! build follows each failure link into a dense table of 256 entries for
//! each state, so the scan reads one table entry for each byte. Each state
//! has the set of the patterns that end there, through its failure links
//! too, as a bit mask.
//!
//! In the root state, a match can start only where the first two bytes
//! of a pattern are. Two vector compares of 16 bytes, one at an offset of
//! one byte, skip the other places. Bytes that start no pattern, or start
//! a pattern but not its pair (one `-` or one `}` in CSS), cost no step of
//! the table.
//!
//! `Delims.find` makes one pass over a template and keeps, for each
//! pattern, the sorted list of the start positions of its matches,
//! overlaps included. So `Delims.next(p, from)` gives the same position as
//! `std.mem.indexOfPos(u8, text, from, pattern p)`.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Allocator = std.mem.Allocator;

pub fn Automaton(comptime patterns: []const []const u8) type {
    comptime var nstates: usize = 1;
    inline for (patterns) |p| nstates += p.len;
    const N = nstates;
    if (N > 255) @compileError("too many states");
    if (patterns.len > 16) @compileError("too many patterns");

    const tables = comptime blk: {
        @setEvalBranchQuota(200_000);
        var go: [N][256]u8 = undefined;
        var has: [N][256]bool = @splat(@splat(false));
        var out: [N]u16 = @splat(0);
        var depth: [N]u8 = @splat(0);
        var count: usize = 1;
        // The trie.
        for (patterns, 0..) |p, pi| {
            var s: usize = 0;
            for (p) |c| {
                if (!has[s][c]) {
                    has[s][c] = true;
                    go[s][c] = count;
                    depth[count] = depth[s] + 1;
                    count += 1;
                }
                s = go[s][c];
            }
            out[s] |= 1 << pi;
        }
        // The failure links, breadth first, folded into the table.
        var fail: [N]u8 = @splat(0);
        var queue: [N]u8 = undefined;
        var head: usize = 0;
        var tail: usize = 0;
        for (0..256) |c| {
            if (has[0][c]) {
                fail[go[0][c]] = 0;
                queue[tail] = go[0][c];
                tail += 1;
            } else go[0][c] = 0;
        }
        while (head < tail) {
            const s = queue[head];
            head += 1;
            out[s] |= out[fail[s]];
            for (0..256) |c| {
                if (has[s][c]) {
                    const t = go[s][c];
                    fail[t] = go[fail[s]][c];
                    queue[tail] = t;
                    tail += 1;
                } else go[s][c] = go[fail[s]][c];
            }
        }
        // The distinct first two bytes of the patterns.
        var pairs: []const [2]u8 = &.{};
        for (patterns) |p| {
            if (p.len < 2) @compileError("a pattern needs two bytes");
            var seen = false;
            for (pairs) |q| seen = seen or (q[0] == p[0] and q[1] == p[1]);
            if (!seen) pairs = pairs ++ &[_][2]u8{.{ p[0], p[1] }};
        }
        break :blk .{ .go = go, .out = out, .pairs = pairs, .len = len: {
            var l: [patterns.len]u8 = undefined;
            for (patterns, 0..) |p, i| l[i] = p.len;
            break :len l;
        } };
    };

    return struct {
        pub const go = tables.go;
        pub const out = tables.out;
        pub const lens = tables.len;
        const pairs = tables.pairs;
        const V = @Vector(16, u8);

        /// The first position at or after `from` where the first two
        /// bytes of a pattern start, or `s.len`. No match starts before
        /// it, so the scan can go on there from the root state.
        pub fn skip(s: []const u8, from: usize) usize {
            var i = from;
            while (i + 17 <= s.len) : (i += 16) {
                const v0: V = s[i..][0..16].*;
                const v1: V = s[i + 1 ..][0..16].*;
                var m: u16 = 0;
                inline for (pairs) |p| {
                    const a: u16 = @bitCast(v0 == @as(V, @splat(p[0])));
                    const b: u16 = @bitCast(v1 == @as(V, @splat(p[1])));
                    m |= a & b;
                }
                if (m != 0) return i + @ctz(m);
            }
            while (i + 1 < s.len) : (i += 1) {
                inline for (pairs) |p| if (s[i] == p[0] and s[i + 1] == p[1]) return i;
            }
            return s.len;
        }

        /// Calls `sink.hit(pattern, start)` for each match in `s`, in the
        /// order of the end positions.
        pub fn each(s: []const u8, sink: anytype) !void {
            var st: u8 = 0;
            var i: usize = 0;
            while (i < s.len) {
                if (st == 0) {
                    i = skip(s, i);
                    if (i == s.len) break;
                }
                st = go[st][s[i]];
                var m = out[st];
                while (m != 0) : (m &= m - 1) {
                    const p: u4 = @intCast(@ctz(m));
                    try sink.hit(p, i + 1 - lens[p]);
                }
                i += 1;
            }
        }
    };
}

/// The delimiters of a template.
pub const Pat = enum(u4) { open, close, close3, dashes };
const A = Automaton(&.{ "{{", "}}", "}}}", "--" });

pub const Delims = struct {
    pos: [4]std.ArrayList(usize) = .{ .empty, .empty, .empty, .empty },
    /// For each pattern, the index of the answer of the last query. The
    /// scan asks with positions that only grow, so a query steps forward.
    at: [4]usize = .{ 0, 0, 0, 0 },

    pub fn find(a: Allocator, text: []const u8) Allocator.Error!Delims {
        var d: Delims = .{};
        const Sink = struct {
            d: *Delims,
            a: Allocator,
            fn hit(k: @This(), p: u4, at: usize) Allocator.Error!void {
                try k.d.pos[p].append(k.a, at);
            }
        };
        // The matches of one pattern have one length, so each list is in
        // the order of the starts.
        try A.each(text, Sink{ .d = &d, .a = a });
        return d;
    }

    /// The first start of the pattern `p` at or after `from`.
    pub fn next(d: *Delims, p: Pat, from: usize) ?usize {
        const l = d.pos[@backingInt(p)].items;
        var k = d.at[@backingInt(p)];
        if (k > 0 and k <= l.len and l[k - 1] >= from) {
            k = std.sort.lowerBound(usize, l, from, struct {
                fn cmp(f: usize, x: usize) std.math.Order {
                    return std.math.order(f, x);
                }
            }.cmp);
        } else {
            while (k < l.len and l[k] < from) k += 1;
        }
        d.at[@backingInt(p)] = k;
        return if (k < l.len) l[k] else null;
    }
};

test "template ac: next equals indexOfPos for each delimiter" {
    var prng = std.Random.DefaultPrng.init(7);
    const r = prng.random();
    const pool = "{}-~!ab \n";
    const pats = [_][]const u8{ "{{", "}}", "}}}", "--" };
    var buf: [200]u8 = undefined;
    for (0..3000) |_| {
        const n = r.uintLessThan(usize, buf.len);
        for (buf[0..n]) |*c| c.* = pool[r.uintLessThan(usize, pool.len)];
        var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
        defer arena.deinit();
        var d = try Delims.find(arena.allocator(), buf[0..n]);
        for (0..n + 1) |from| for (pats, 0..) |p, pi| {
            try std.testing.expectEqual(std.mem.indexOfPos(u8, buf[0..n], from, p), d.next(@fromBackingInt(@intCast(pi)), from));
        };
        // Queries in a random order, backward too.
        for (0..50) |_| {
            const from = r.uintLessThan(usize, n + 1);
            const pi = r.uintLessThan(usize, pats.len);
            try std.testing.expectEqual(std.mem.indexOfPos(u8, buf[0..n], from, pats[pi]), d.next(@fromBackingInt(@intCast(pi)), from));
        }
    }
}
