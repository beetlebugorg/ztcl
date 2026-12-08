//! The SIMD tokenizer of the search prototype.
//!
//! A token is a run of word bytes: ASCII letters, ASCII digits, and the
//! letters of UTF-8 (each byte >= 0x80, less the punctuation below). The
//! byte 0x1E ends a document. The tokenizer reads the text in chunks of
//! 16 KB, and each chunk ends at a byte that is not a word byte. Each chunk
//! has two passes:
//!
//! 1. Vector pass. For each block of 64 bytes, compares in @Vector(64, u8)
//!    give the masks of the letters, the digits, the bytes >= 0x80, and
//!    the document separators, as one u64 each. The same pass writes the
//!    block in lower case (A-Z get 0x20) to a scratch buffer of the chunk.
//!    If a chunk has a byte >= 0x80, a scalar pass decodes each UTF-8
//!    sequence of the chunk: it folds the capitals of Latin-1 (U+00C0 to
//!    U+00DE) in the scratch buffer, and it clears the word bits of
//!    punctuation (U+00A0 to U+00BF, U+00D7, U+00F7, U+2000 to U+206F,
//!    U+3000 to U+303F) and of bytes that are not valid UTF-8.
//! 2. Scalar pass. The start bits are w & ~(w << 1 | carry) and the end
//!    bits are ~w & (w << 1 | carry). The pass writes the positions of the
//!    starts, the ends, and the separators to three arrays, then walks the
//!    pairs of start and end. For each token it hashes the lower case
//!    bytes (hashToken) and calls sink.add(hash, doc, pos, len).
//!
//! The text must have 64 readable bytes after its end.
//!
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const corpus = @import("corpus.zig");

pub const chunk_len = 16384;
const nwords = chunk_len / 64;
const V = @Vector(64, u8);

inline fn sp(c: u8) V {
    return @splat(c);
}

inline fn read64(p: [*]const u8) u64 {
    return std.mem.readInt(u64, p[0..8], .little);
}

// The 128-bit product of a and b, folded to 64 bits (the mum step of
// wyhash).
inline fn mum(a: u64, b: u64) u64 {
    const p = @as(u128, a) * b;
    return @as(u64, @truncate(p)) ^ @as(u64, @truncate(p >> 64));
}

const k0: u64 = 0xA0761D6478BD642F;
const k1: u64 = 0xE7037ED1A0B428DB;

/// The hash of the lower case bytes p[0..len]. It reads 8 bytes at p even
/// when len < 8, so p needs 8 readable bytes. A token of up to 8 bytes
/// costs one load, one bzhi, and one 128-bit multiply.
pub inline fn hashToken(p: [*]const u8, len: usize) u64 {
    if (len <= 8) {
        const w = read64(p) & (~@as(u64, 0) >> @intCast((8 - len) * 8 & 63));
        return mum(w ^ k0, k1 ^ len) | 1;
    }
    var h: u64 = k0 ^ len;
    var i: usize = 0;
    while (i + 8 < len) : (i += 8) h = mum(h ^ read64(p + i), k1);
    return mum(h ^ read64(p + len - 8), k1 ^ len) | 1;
}

/// The hash of a term that the caller gives in lower case.
pub fn termHash(term: []const u8) u64 {
    if (term.len >= 8) return hashToken(term.ptr, term.len);
    var buf: [8]u8 = @splat(0);
    @memcpy(buf[0..term.len], term);
    return hashToken(&buf, term.len);
}

inline fn isWordByte(c: u8) bool {
    return (c | 0x20) -% 'a' < 26 or c -% '0' < 10 or c >= 0x80;
}

pub const Tokenizer = struct {
    lc: [chunk_len + 128]u8 align(64) = undefined,
    word: [nwords + 2]u64 = undefined,
    hi: [nwords + 2]u64 = undefined,
    sep: [nwords + 2]u64 = undefined,
    starts: [chunk_len / 2 + 128]u16 = undefined,
    ends: [chunk_len / 2 + 128]u16 = undefined,
    seps: [chunk_len + 128]u16 = undefined,
    slow_chunks: usize = 0,

    /// Tokenizes text and returns the number of documents. The last
    /// document needs no separator at its end.
    pub fn run(t: *Tokenizer, text: []const u8, sink: anytype) u32 {
        var a: usize = 0;
        var doc: u32 = 0;
        while (a < text.len) {
            var b = @min(a + chunk_len, text.len);
            if (b < text.len) {
                while (b > a and isWordByte(text[b])) b -= 1;
                if (b == a) b = a + chunk_len;
            }
            doc = t.chunk(text, a, b, doc, sink);
            a = b;
        }
        if (text.len > 0 and text[text.len - 1] != corpus.doc_sep) doc += 1;
        return doc;
    }

    fn chunk(t: *Tokenizer, text: []const u8, a: usize, b: usize, doc0: u32, sink: anytype) u32 {
        const n = b - a;
        const nw = (n + 63) / 64;
        var any_hi: u64 = 0;
        for (0..nw) |k| {
            const v: V = text.ptr[a + k * 64 ..][0..64].*;
            const up = (v -% sp('A')) < sp(26);
            const lc = v | @select(u8, up, sp(0x20), sp(0));
            const al: u64 = @bitCast((lc -% sp('a')) < sp(26));
            const dg: u64 = @bitCast((v -% sp('0')) < sp(10));
            const hi: u64 = @bitCast(v >= sp(0x80));
            const rs: u64 = @bitCast(v == sp(corpus.doc_sep));
            t.lc[k * 64 ..][0..64].* = lc;
            t.word[k] = al | dg | hi;
            t.hi[k] = hi;
            t.sep[k] = rs;
            any_hi |= hi;
        }
        // Clear the bits past the end of the chunk.
        const tail = n % 64;
        if (tail != 0) {
            const keep = (@as(u64, 1) << @intCast(tail)) - 1;
            t.word[nw - 1] &= keep;
            t.hi[nw - 1] &= keep;
            t.sep[nw - 1] &= keep;
        }
        t.word[nw] = 0;
        t.sep[nw] = 0;
        @memset(t.lc[n..][0..64], 0);
        if (any_hi != 0) t.utf8(text[a..b], nw);

        // Flatten the starts, the ends, and the separators.
        var ns: usize = 0;
        var ne: usize = 0;
        var nr: usize = 0;
        var carry: u64 = 0;
        for (0..nw + 1) |k| {
            const w = t.word[k];
            const prev = (w << 1) | carry;
            carry = w >> 63;
            const base: u16 = @intCast(k * 64);
            ns = flatten(&t.starts, ns, base, w & ~prev);
            ne = flatten(&t.ends, ne, base, ~w & prev);
            nr = flatten(&t.seps, nr, base, t.sep[k]);
        }
        std.debug.assert(ns == ne);

        var doc = doc0;
        var ri: usize = 0;
        t.seps[nr] = std.math.maxInt(u16);
        for (0..ns) |i| {
            const s = t.starts[i];
            while (t.seps[ri] < s) : (ri += 1) doc += 1;
            const len = t.ends[i] - s;
            sink.add(hashToken(t.lc[s..].ptr, len), doc, a + s, len);
        }
        return doc + @as(u32, @intCast(nr - ri));
    }

    // Writes the positions of the bits of x to out[n..], 4 at a time with
    // no branch for each bit (the flatten step of simdjson). The writes
    // past the count are scratch, which the next call overwrites.
    inline fn flatten(out: []u16, n: usize, base: u16, x0: u64) usize {
        var x = x0;
        const cnt = @popCount(x);
        var i: usize = n;
        const end = n + cnt;
        while (i < end) : (i += 4) {
            inline for (0..4) |j| {
                out[i + j] = base +% @as(u16, @ctz(x));
                x &= x -% 1;
            }
        }
        return end;
    }

    /// The UTF-8 pass of a chunk with a byte >= 0x80.
    fn utf8(t: *Tokenizer, s: []const u8, nw: usize) void {
        t.slow_chunks += 1;
        for (0..nw) |k| {
            var h = t.hi[k];
            while (h != 0) {
                const p = k * 64 + @ctz(h);
                h &= h - 1;
                const c = s[p];
                if (c < 0xC0) {
                    // A continuation byte: a valid one is part of the
                    // sequence of its lead byte, which clears it if needed.
                    if (p == 0 or !continues(s, p)) clearBits(t, p, 1);
                    continue;
                }
                const len: usize = if (c < 0xE0) 2 else if (c < 0xF0) 3 else if (c < 0xF8) 4 else 0;
                if (len == 0 or p + len > s.len) {
                    clearBits(t, p, 1);
                    continue;
                }
                var cp: u32 = c & (@as(u8, 0x7F) >> @intCast(len));
                var ok = true;
                for (1..len) |j| {
                    const d = s[p + j];
                    if (d & 0xC0 != 0x80) ok = false;
                    cp = (cp << 6) | (d & 0x3F);
                }
                if (!ok) {
                    clearBits(t, p, 1);
                    continue;
                }
                if (isPunct(cp)) {
                    clearBits(t, p, len);
                } else if (cp >= 0xC0 and cp <= 0xDE and cp != 0xD7) {
                    t.lc[p + 1] += 0x20;
                }
            }
        }
    }

    fn continues(s: []const u8, p: usize) bool {
        // True if a lead byte at most 3 bytes back covers p.
        var q = p;
        var back: usize = 0;
        while (q > 0 and back < 3) {
            q -= 1;
            back += 1;
            const c = s[q];
            if (c & 0xC0 == 0x80) continue;
            const len: usize = if (c >= 0xC0 and c < 0xE0) 2 else if (c >= 0xE0 and c < 0xF0) 3 else if (c >= 0xF0 and c < 0xF8) 4 else 0;
            return len > back;
        }
        return false;
    }

    fn clearBits(t: *Tokenizer, p: usize, len: usize) void {
        for (p..p + len) |q| t.word[q / 64] &= ~(@as(u64, 1) << @intCast(q % 64));
    }
};

fn isPunct(cp: u32) bool {
    return (cp >= 0xA0 and cp <= 0xBF) or cp == 0xD7 or cp == 0xF7 or
        (cp >= 0x2000 and cp <= 0x206F) or (cp >= 0x3000 and cp <= 0x303F);
}

// A scalar tokenizer with the same rules, for the tests.
const Ref = struct {
    fn wordAt(s: []const u8, p: usize) usize {
        // Returns the length of the word unit at p, or 0 for a separator.
        const c = s[p];
        if (c < 0x80) return if (isWordByte(c)) 1 else 0;
        if (c < 0xC0) return 0;
        const len: usize = if (c < 0xE0) 2 else if (c < 0xF0) 3 else if (c < 0xF8) 4 else 0;
        if (len == 0 or p + len > s.len) return 0;
        var cp: u32 = c & (@as(u8, 0x7F) >> @intCast(len));
        for (1..len) |j| {
            if (s[p + j] & 0xC0 != 0x80) return 0;
            cp = (cp << 6) | (s[p + j] & 0x3F);
        }
        return if (isPunct(cp)) 0 else len;
    }
};

const Collect = struct {
    toks: std.ArrayList(struct { h: u64, doc: u32 }) = .empty,
    gpa: std.mem.Allocator,
    pub fn add(c: *Collect, h: u64, doc: u32, pos: usize, len: u32) void {
        _ = pos;
        _ = len;
        c.toks.append(c.gpa, .{ .h = h, .doc = doc }) catch unreachable;
    }
};

test "the SIMD tokenizer equals the scalar tokenizer" {
    const gpa = std.testing.allocator;
    var rng = corpus.Rng{ .s = 42 };
    const alphabet = [_][]const u8{ "a", "B", "z", "Q", "0", "9", " ", ".", ",", "\n", "\x1E", "\xC3\xA9", "\xC3\x89", "\xC3\x97", "\xE2\x80\x94", "\xE2\x80\x9C", "\xE4\xB8\xAD", "\xC2\xA0", "\xFF", "\x80", "\xC3" };
    for (0..200) |round| {
        const size = 1 + rng.below(if (round < 100) 300 else 70000);
        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(gpa);
        while (text.items.len < size) {
            const piece = alphabet[rng.below(alphabet.len)];
            const rep = if (rng.below(4) == 0) 1 + rng.below(40) else 1;
            for (0..rep) |_| try text.appendSlice(gpa, piece);
        }
        const nbytes = text.items.len;
        try text.appendNTimes(gpa, 0, 64);
        const s = text.items[0..nbytes];

        var tk = try gpa.create(Tokenizer);
        defer gpa.destroy(tk);
        tk.* = .{};
        var got = Collect{ .gpa = gpa };
        defer got.toks.deinit(gpa);
        _ = tk.run(s, &got);

        // The reference.
        var want: std.ArrayList(struct { h: u64, doc: u32 }) = .empty;
        defer want.deinit(gpa);
        var buf: std.ArrayList(u8) = .empty;
        defer buf.deinit(gpa);
        var doc: u32 = 0;
        var p: usize = 0;
        var tok_start: usize = 0;
        while (p <= nbytes) {
            const l = if (p < nbytes) Ref.wordAt(s, p) else 0;
            const cut = p > 0 and p - tok_start >= chunk_len;
            if (l > 0 and !cut) {
                if (buf.items.len == 0) tok_start = p;
                for (0..l) |j| {
                    var c = s[p + j];
                    if (c -% 'A' < 26) c += 32;
                    try buf.append(gpa, c);
                }
                if (l == 2 and s[p] == 0xC3 and s[p + 1] >= 0x80 and s[p + 1] <= 0x9E and s[p + 1] != 0x97) buf.items[buf.items.len - 1] += 0x20;
                p += l;
                continue;
            }
            if (buf.items.len > 0 and !cut) {
                try want.append(gpa, .{ .h = termHash(buf.items), .doc = doc });
                buf.clearRetainingCapacity();
            }
            if (cut) {
                // A token of 16 KB or more is split at the chunk; skip
                // the check of the rest of this input.
                break;
            }
            if (p < nbytes and s[p] == corpus.doc_sep) doc += 1;
            p += 1;
        }
        if (p <= nbytes and buf.items.len > 0) continue;
        try std.testing.expectEqual(want.items.len, got.toks.items.len);
        for (want.items, got.toks.items) |w, g| {
            try std.testing.expectEqual(w.h, g.h);
            try std.testing.expectEqual(w.doc, g.doc);
        }
    }
}
