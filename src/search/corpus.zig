//! A seeded generator of synthetic text for the search prototype. The same
//! seed gives the same bytes on each host.
//!
//! The vocabulary has n words. Word r (rank 0 is the most frequent) gets
//! 1 + log2(r + 1) / 3 + (0 or 1) letters from the generator, so frequent
//! words are short. Two ranks can get the same letters, so the number of
//! distinct terms is a bit less than n. A word of the text has the
//! rank floor(n^u) - 1 for a uniform u in [0, 1). That gives
//! P(rank < r) = log(r + 1) / log(n), the Zipf law with s = 1.
//!
//! An article is about 5 KB: paragraphs of sentences of 5 to 24 words,
//! with a capital letter at the start of each sentence, commas, years, and
//! about 1% of words with a Latin-1 letter (e, a, o with an accent, in
//! lower or upper case). Some sentences have a curly quote or an em dash.
//! A caption is one sentence of about 100 bytes. The byte 0x1E (record
//! separator) ends each document.
//!
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

pub const doc_sep: u8 = 0x1E;

pub const Kind = enum { article, caption };

pub const Rng = struct {
    s: u64,
    pub fn next(r: *Rng) u64 {
        r.s +%= 0x9E3779B97F4A7C15;
        var z = r.s;
        z = (z ^ (z >> 30)) *% 0xBF58476D1CE4E5B9;
        z = (z ^ (z >> 27)) *% 0x94D049BB133111EB;
        return z ^ (z >> 31);
    }
    pub fn below(r: *Rng, n: u64) u64 {
        return @intCast((@as(u128, r.next()) * n) >> 64);
    }
    pub fn unit(r: *Rng) f64 {
        return @as(f64, @floatFromInt(r.next() >> 11)) * (1.0 / 9007199254740992.0);
    }
};

// Letters in about the order of their frequency in English text.
const letters = "etaoinshrdlcumwfgypbvkjxqzetaoinshrdlu";

pub const Vocab = struct {
    bytes: []u8,
    off: []u32, // off[r]..off[r+1] is word r
    n: usize,

    pub fn init(gpa: std.mem.Allocator, n: usize, seed: u64) !Vocab {
        var off = try gpa.alloc(u32, n + 1);
        var bytes = try gpa.alloc(u8, n * 24);
        var pos: u32 = 0;
        var r = Rng{ .s = seed ^ 0x5EED };
        for (0..n) |i| {
            off[i] = pos;
            const lg = std.math.log2_int(u64, i + 1);
            const len: usize = 1 + lg / 3 + @as(usize, @intCast(r.below(2)));
            for (0..len) |_| {
                // Skew to the frequent letters: the min of two draws.
                const x = r.below(letters.len);
                const y = r.below(letters.len);
                bytes[pos] = letters[@min(x, y)];
                pos += 1;
            }
        }
        off[n] = pos;
        bytes = bytes[0..pos];
        return .{ .bytes = bytes, .off = off, .n = n };
    }

    pub fn word(v: *const Vocab, r: usize) []const u8 {
        return v.bytes[v.off[r]..v.off[r + 1]];
    }

    pub fn sample(v: *const Vocab, rng: *Rng) usize {
        const lnn = @log(@as(f64, @floatFromInt(v.n)));
        const x = @exp(rng.unit() * lnn);
        const r: usize = @intFromFloat(x);
        return @min(r -| 1, v.n - 1);
    }
};

const Writer = struct {
    out: []u8,
    pos: usize = 0,
    fn put(w: *Writer, s: []const u8) void {
        @memcpy(w.out[w.pos..][0..s.len], s);
        w.pos += s.len;
    }
    fn byte(w: *Writer, c: u8) void {
        w.out[w.pos] = c;
        w.pos += 1;
    }
};

fn sentence(w: *Writer, v: *const Vocab, r: *Rng, nwords: usize) void {
    for (0..nwords) |i| {
        if (i > 0) {
            if (r.below(12) == 0) w.byte(',');
            if (r.below(200) == 0) w.put(" \xE2\x80\x94 ") else w.byte(' '); // em dash
        }
        if (r.below(60) == 0) {
            var buf: [8]u8 = undefined;
            const y = 1500 + r.below(526);
            const s = std.fmt.bufPrint(&buf, "{d}", .{y}) catch unreachable;
            w.put(s);
            continue;
        }
        const wd = v.word(v.sample(r));
        const quote = r.below(300) == 0;
        if (quote) w.put("\xE2\x80\x9C"); // left double quote
        const start = w.pos;
        w.put(wd);
        if (i == 0) w.out[start] -= 32;
        if (r.below(100) == 0) {
            // A Latin-1 letter: é, á, ö, or the capitals É, Á, Ö.
            const accents = [_][]const u8{ "\xC3\xA9", "\xC3\xA1", "\xC3\xB6", "\xC3\x89", "\xC3\x81", "\xC3\x96" };
            w.put(accents[r.below(accents.len)]);
        }
        if (quote) w.put("\xE2\x80\x9D");
    }
    w.byte('.');
}

/// Fills out with documents and returns the number of bytes written. The
/// buffer gets 64 bytes of zero padding after the text; out.len must
/// leave room for it. Returns the number of documents in ndocs.
pub fn generate(out: []u8, v: *const Vocab, kind: Kind, seed: u64, ndocs: *usize) usize {
    var w = Writer{ .out = out };
    var r = Rng{ .s = seed };
    const limit = out.len - 8192;
    var n: usize = 0;
    while (w.pos < limit) : (n += 1) {
        switch (kind) {
            .article => {
                const target = 3000 + r.below(4000);
                const end = w.pos + target;
                while (w.pos < end) {
                    const nsent = 3 + r.below(5);
                    for (0..nsent) |k| {
                        if (k > 0) w.byte(' ');
                        sentence(&w, v, &r, 5 + r.below(20));
                    }
                    w.put("\n\n");
                }
            },
            .caption => sentence(&w, v, &r, 8 + r.below(10)),
        }
        w.byte(doc_sep);
    }
    @memset(out[w.pos..@min(out.len, w.pos + 64)], 0);
    ndocs.* = n;
    return w.pos;
}

test "the same seed gives the same text" {
    const gpa = std.testing.allocator;
    var v = try Vocab.init(gpa, 10000, 1);
    defer gpa.free(v.off);
    defer gpa.free(v.bytes.ptr[0 .. v.n * 24]);
    const a = try gpa.alloc(u8, 1 << 16);
    defer gpa.free(a);
    const b = try gpa.alloc(u8, 1 << 16);
    defer gpa.free(b);
    var n1: usize = 0;
    var n2: usize = 0;
    const la = generate(a, &v, .article, 7, &n1);
    const lb = generate(b, &v, .article, 7, &n2);
    try std.testing.expectEqualSlices(u8, a[0..la], b[0..lb]);
    try std.testing.expect(n1 > 0 and n1 == n2);
}
