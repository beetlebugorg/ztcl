//! The reader of the segments of ztcl::search, and the query.
//!
//! A segment can come from anywhere, so each read is checked: each
//! offset and each length must stay inside its region, each varint must
//! end, each document must be below the count of documents, and the
//! lists must have their documents in order. A failed check gives
//! error.BadSegment, never a read outside the bytes.
//!
//! A query is an OR of its terms. The score of a document is the sum over
//! the terms of idf(term) * impact * (k1 + 1) / 255, with the idf of BM25:
//! log(1 + (N - df + 0.5) / (df + 0.5)). The query reads the full list of
//! each term, so its top documents are exact. The order is the score,
//! high first, then the document, low first.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const pack = @import("pack.zig");
const seg = @import("segment.zig");
const words = @import("words.zig");

pub const Error = error{ BadSegment, OutOfMemory };

pub const Segment = struct {
    file: []const u8,
    ndocs: u32,
    nterms: u32,
    avgdl: f32,
    nblocks: u32,
    dict_off: usize,
    dict_len: usize,
    title_off: usize,
    title_w: usize,
    boff: []const u8,
    /// The first term of each block of the dictionary.
    first: []const []const u8,

    fn blockOff(s: *const Segment, i: usize) usize {
        return std.mem.readInt(u32, s.boff[i * 4 ..][0..4], .little);
    }

    /// The title of document `doc`, with no trailing zero bytes.
    pub fn title(s: *const Segment, doc: u32) []const u8 {
        const t = s.file[s.title_off + @as(usize, doc) * s.title_w ..][0..s.title_w];
        return std.mem.sliceTo(t, 0);
    }
};

fn rd32(b: []const u8, o: usize) u32 {
    return std.mem.readInt(u32, b[o..][0..4], .little);
}

fn rd64(b: []const u8, o: usize) u64 {
    return std.mem.readInt(u64, b[o..][0..8], .little);
}

/// Checks that [off, off + len) is inside [lo, hi), and gives it.
fn span(off: u64, len: u64, lo: usize, hi: usize) Error![2]usize {
    if (off < lo or off > hi or len > hi - off) return error.BadSegment;
    return .{ @intCast(off), @intCast(off + len) };
}

/// Reads the footer and the head of `file`.
pub fn open(a: std.mem.Allocator, file: []const u8) Error!Segment {
    if (file.len < 32) return error.BadSegment;
    const ft = file[file.len - 32 ..];
    if (!std.mem.eql(u8, ft[24..32], seg.footer_magic)) return error.BadSegment;
    const end = file.len - 32;
    const hs = try span(rd64(ft, 0), rd64(ft, 8), 0, end);
    const h = file[hs[0]..hs[1]];
    if (h.len < 56 or rd32(h, 0) != seg.head_magic or rd32(h, 4) != seg.version) return error.BadSegment;
    var s: Segment = undefined;
    s.file = file;
    s.ndocs = rd32(h, 8);
    s.nterms = rd32(h, 12);
    s.avgdl = @bitCast(rd32(h, 16));
    s.nblocks = rd32(h, 20);
    s.dict_off = @intCast(@min(rd64(h, 32), end));
    s.title_off = @intCast(@min(rd64(h, 40), end));
    s.title_w = rd32(h, 48);
    s.dict_len = rd32(h, 52);
    // The regions: postings, dictionary, titles, head, in this order.
    _ = try span(rd64(h, 32), s.dict_len, 0, s.title_off);
    if (s.title_w == 0) return error.BadSegment;
    _ = try span(s.title_off, @as(u64, s.ndocs) * s.title_w, s.dict_off + s.dict_len, hs[0]);
    if (s.nblocks == 0 and s.nterms > 0) return error.BadSegment;
    if (@as(u64, s.nblocks) * 4 > h.len - 56) return error.BadSegment;
    s.boff = h[56..][0 .. s.nblocks * 4];
    const first = try a.alloc([]const u8, s.nblocks);
    var p: usize = 56 + s.boff.len;
    var last: usize = 0;
    for (0..s.nblocks) |i| {
        if (p >= h.len) return error.BadSegment;
        const l = h[p];
        if (l > h.len - p - 1) return error.BadSegment;
        first[i] = h[p + 1 ..][0..l];
        p += 1 + l;
        const o = s.blockOff(i);
        if (o >= s.dict_len or (i > 0 and o <= last)) return error.BadSegment;
        last = o;
    }
    s.first = first;
    return s;
}

pub const Term = struct {
    df: u32 = 0,
    ninline: u8 = 0,
    idocs: [seg.inline_max]u32 = undefined,
    iimps: [seg.inline_max]u8 = undefined,
    list_off: usize = 0,
    list_len: usize = 0,
};

/// The dictionary entry of `term`, or null when the segment has no such
/// term.
pub fn lookup(s: *const Segment, term: []const u8) Error!?Term {
    if (s.nblocks == 0) return null;
    // The last block whose first term is <= term.
    var lo: usize = 0;
    var hi: usize = s.nblocks;
    while (hi - lo > 1) {
        const mid = (lo + hi) / 2;
        if (std.mem.order(u8, s.first[mid], term) != .gt) lo = mid else hi = mid;
    }
    const b0 = s.blockOff(lo);
    const b1 = if (lo + 1 < s.nblocks) s.blockOff(lo + 1) else s.dict_len;
    const blk = s.file[s.dict_off + b0 .. s.dict_off + b1];
    var p: usize = 0;
    var cur: [512]u8 = undefined;
    while (p < blk.len) {
        if (blk.len - p < 2) return error.BadSegment;
        const shared = blk[p];
        const suf = blk[p + 1];
        p += 2;
        if (suf > blk.len - p) return error.BadSegment;
        @memcpy(cur[shared..][0..suf], blk[p..][0..suf]);
        const cl = @as(usize, shared) + suf;
        p += suf;
        var t = Term{};
        const df = pack.getVar(blk, &p) orelse return error.BadSegment;
        if (df == 0 or df > s.ndocs) return error.BadSegment;
        t.df = @intCast(df);
        if (t.df <= seg.inline_max) {
            t.ninline = @intCast(t.df);
            for (0..t.df) |i| {
                const d = pack.getVar(blk, &p) orelse return error.BadSegment;
                if (d >= s.ndocs or p >= blk.len) return error.BadSegment;
                t.idocs[i] = @intCast(d);
                t.iimps[i] = blk[p];
                p += 1;
            }
        } else {
            if (blk.len - p < 2) return error.BadSegment;
            p += 2;
            const off = pack.getVar(blk, &p) orelse return error.BadSegment;
            const tier = pack.getVar(blk, &p) orelse return error.BadSegment;
            const list = pack.getVar(blk, &p) orelse return error.BadSegment;
            if (tier > s.dict_off) return error.BadSegment;
            const r = try span(off +| tier, list, 0, s.dict_off);
            t.list_off = r[0];
            t.list_len = r[1] - r[0];
        }
        switch (std.mem.order(u8, cur[0..cl], term)) {
            .eq => return t,
            .gt => return null,
            .lt => {},
        }
    }
    return null;
}

/// Decodes the full list of `t` into `docs` and `imps`.
pub fn postings(s: *const Segment, t: Term, docs: []u32, imps: []u32) Error!void {
    if (t.ninline > 0) {
        for (0..t.ninline) |i| {
            docs[i] = t.idocs[i];
            imps[i] = t.iimps[i];
        }
        return;
    }
    const n: usize = t.df;
    const b = s.file[t.list_off..][0..t.list_len];
    const nb = (n + seg.block_n - 1) / seg.block_n;
    if (nb * 12 > b.len) return error.BadSegment;
    const data = b[nb * 12 ..];
    var prev: u64 = std.math.maxInt(u32);
    var o: usize = 0;
    var start: usize = 0;
    for (0..nb) |bi| {
        const sk = b[bi * 12 ..][0..12];
        const end: usize = rd32(sk, 4);
        const bd = sk[9];
        const bm = sk[10];
        const cnt: usize = @as(usize, sk[11]) + 1;
        if (bd > 32 or bm > 8 or o + cnt > n or end < start or end > data.len) return error.BadSegment;
        if (pack.packedLen(cnt, bd) + pack.packedLen(cnt, bm) != end - start) return error.BadSegment;
        // unpack reads 8 bytes at a time: the segment has the dictionary,
        // the titles, the head, and the footer after the postings.
        const at = t.list_off + nb * 12 + start;
        if (at + end - start + 8 > s.file.len) return error.BadSegment;
        pack.unpack(s.file.ptr + at, cnt, bd, docs[o..][0..cnt]);
        pack.unpack(s.file.ptr + at + pack.packedLen(cnt, bd), cnt, bm, imps[o..][0..cnt]);
        for (docs[o..][0..cnt]) |*d| {
            const v = (prev + d.* + 1) & 0xFFFF_FFFF;
            if (v >= s.ndocs) return error.BadSegment;
            d.* = @intCast(v);
            prev = v;
        }
        o += cnt;
        start = end;
    }
    if (o != n) return error.BadSegment;
    var i: usize = 1;
    while (i < n) : (i += 1) if (docs[i] <= docs[i - 1]) return error.BadSegment;
}

pub fn idf(s: *const Segment, df: u32) f32 {
    const n: f32 = @floatFromInt(s.ndocs);
    const d: f32 = @floatFromInt(df);
    return @log(1 + (n - d + 0.5) / (d + 0.5));
}

pub const Hit = struct { doc: u32, score: f32 };

fn better(_: void, x: Hit, y: Hit) bool {
    return x.score > y.score or (x.score == y.score and x.doc < y.doc);
}

/// The top `limit` documents of the terms of `text`. A term that comes
/// twice in the text counts once.
pub fn query(a: std.mem.Allocator, s: *const Segment, text: []const u8, limit: usize) Error![]Hit {
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    var acc: std.AutoHashMapUnmanaged(u32, f32) = .empty;
    var docs: std.ArrayList(u32) = .empty;
    var imps: std.ArrayList(u32) = .empty;
    var it: words.Iter = .{ .s = text };
    while (it.next()) |w| {
        // getOrPut: a set of this call, which goes away with the error.
        const g = try seen.getOrPut(a, w);
        if (g.found_existing) continue;
        g.key_ptr.* = try a.dupe(u8, w);
        const t = (try lookup(s, w)) orelse continue;
        try docs.resize(a, t.df);
        try imps.resize(a, t.df);
        try postings(s, t, docs.items, imps.items);
        const weight = idf(s, t.df) * (seg.k1 + 1) / 255.0;
        for (docs.items, imps.items) |d, im| {
            const e = try acc.getOrPut(a, d);
            if (!e.found_existing) e.value_ptr.* = 0;
            e.value_ptr.* += weight * @as(f32, @floatFromInt(im));
        }
    }
    var hits: std.ArrayList(Hit) = .empty;
    var ai = acc.iterator();
    while (ai.next()) |e| try hits.append(a, .{ .doc = e.key_ptr.*, .score = e.value_ptr.* });
    std.sort.pdq(Hit, hits.items, {}, better);
    return hits.items[0..@min(limit, hits.items.len)];
}
