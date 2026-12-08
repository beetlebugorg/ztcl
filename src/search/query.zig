//! The query side of the search prototype, as a client of a static HTTP
//! host would run it. Each read of the segment file goes through Fetch,
//! which counts the requests, the round trips, and the bytes. A client
//! with a cache does not fetch a range a second time.
//!
//! A query is an OR of terms, scored with BM25 from the impacts. The
//! tiered path fetches, for each term, its dictionary block (round trip
//! 1), then its tier or its full list when the term has no tier (round
//! trip 2), then the titles of the top 10 (round trip 3). The top 10 is
//! exact when the 10th lower bound is at least the upper bound of each
//! other document: a document that is absent from the tier of a term can
//! get at most the threshold impact of that tier. If the check fails, the
//! client fetches the full lists of the terms with a tier (round trip 4).
//! The exhaustive path decodes the full lists, and the bench compares the
//! two top 10 sets.
//!
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const seg = @import("segment.zig");
const pack = @import("pack.zig");
const tok = @import("tokenize.zig");

pub const Fetch = struct {
    file: []const u8,
    bytes: u64 = 0,
    reqs: u64 = 0,
    cache: ?*std.AutoHashMap(u64, void) = null,
    round_used: bool = false,

    /// Returns file[off..][0..len] and counts it, unless the cache has it.
    pub fn get(f: *Fetch, off: u64, len: usize) []const u8 {
        var hit = false;
        if (f.cache) |c| hit = (c.getOrPut(off) catch unreachable).found_existing;
        if (!hit) {
            f.bytes += len;
            f.reqs += 1;
            f.round_used = true;
        }
        return f.file[off..][0..len];
    }
    /// Ends a round trip; returns 1 if it had a request.
    pub fn round(f: *Fetch) u32 {
        defer f.round_used = false;
        return @intFromBool(f.round_used);
    }
};

pub const Head = struct {
    ndocs: u32,
    nterms: u32,
    avgdl: f32,
    nblocks: u32,
    dict_off: u64,
    title_off: u64,
    title_w: u32,
    dict_len: u32,
    boff: []const u8, // nblocks u32
    first: [][]const u8,
    head_bytes: usize,
    head_reqs: u32,

    pub fn open(gpa: std.mem.Allocator, file: []const u8) !Head {
        const ft = file[file.len - 32 ..];
        if (!std.mem.eql(u8, ft[24..32], seg.footer_magic)) return error.BadFooter;
        const ho = std.mem.readInt(u64, ft[0..8], .little);
        const hl = std.mem.readInt(u64, ft[8..16], .little);
        const h = file[ho..][0..hl];
        if (std.mem.readInt(u32, h[0..4], .little) != seg.head_magic) return error.BadHead;
        var r: Head = undefined;
        r.ndocs = std.mem.readInt(u32, h[8..12], .little);
        r.nterms = std.mem.readInt(u32, h[12..16], .little);
        r.avgdl = @bitCast(std.mem.readInt(u32, h[16..20], .little));
        r.nblocks = std.mem.readInt(u32, h[20..24], .little);
        r.dict_off = std.mem.readInt(u64, h[32..40], .little);
        r.title_off = std.mem.readInt(u64, h[40..48], .little);
        r.title_w = std.mem.readInt(u32, h[48..52], .little);
        r.dict_len = std.mem.readInt(u32, h[52..56], .little);
        r.boff = h[56..][0 .. r.nblocks * 4];
        r.first = try gpa.alloc([]const u8, r.nblocks);
        var p: usize = 56 + r.nblocks * 4;
        for (0..r.nblocks) |i| {
            const l = h[p];
            r.first[i] = h[p + 1 ..][0..l];
            p += 1 + l;
        }
        // A client asks for the last 64 KB first. A larger head needs a
        // second request.
        r.head_bytes = hl + 32;
        r.head_reqs = if (r.head_bytes <= 65536) 1 else 2;
        return r;
    }

    fn blockOff(h: *const Head, i: usize) u32 {
        return std.mem.readInt(u32, h.boff[i * 4 ..][0..4], .little);
    }
};

pub const Term = struct {
    found: bool = false,
    df: u32 = 0,
    ninline: u8 = 0,
    idocs: [2]u32 = undefined,
    iimps: [2]u8 = undefined,
    maxi: u8 = 0,
    thr: u8 = 0,
    tier_off: u64 = 0,
    tier_bytes: u64 = 0,
    list_off: u64 = 0,
    list_bytes: u64 = 0,
};

pub fn lookup(h: *const Head, f: *Fetch, term: []const u8) Term {
    // The last block whose first term is <= term.
    var lo: usize = 0;
    var hi: usize = h.nblocks;
    while (hi - lo > 1) {
        const mid = (lo + hi) / 2;
        if (std.mem.order(u8, h.first[mid], term) != .gt) lo = mid else hi = mid;
    }
    const b0 = h.blockOff(lo);
    const b1 = if (lo + 1 < h.nblocks) h.blockOff(lo + 1) else h.dict_len;
    const blk = f.get(h.dict_off + b0, b1 - b0);
    var p: usize = 0;
    var cur: [512]u8 = undefined;
    var cl: usize = 0;
    while (p < blk.len) {
        const shared = blk[p];
        const suf = blk[p + 1];
        p += 2;
        @memcpy(cur[shared..][0..suf], blk[p..][0..suf]);
        cl = shared + suf;
        p += suf;
        var t = Term{};
        t.df = @intCast(pack.getVar(blk, &p));
        if (t.df <= seg.inline_max) {
            t.ninline = @intCast(t.df);
            for (0..t.df) |i| {
                t.idocs[i] = @intCast(pack.getVar(blk, &p));
                t.iimps[i] = blk[p];
                p += 1;
            }
        } else {
            t.maxi = blk[p];
            t.thr = blk[p + 1];
            p += 2;
            t.tier_off = pack.getVar(blk, &p);
            t.tier_bytes = pack.getVar(blk, &p);
            t.list_bytes = pack.getVar(blk, &p);
            t.list_off = t.tier_off + t.tier_bytes;
        }
        const o = std.mem.order(u8, cur[0..cl], term);
        if (o == .eq) {
            t.found = true;
            return t;
        }
        if (o == .gt) break;
    }
    return .{};
}

/// Decodes a list of n postings at off: the skip table, then the blocks.
pub fn decode(f: *Fetch, off: u64, len: u64, n: usize, docs: []u32, imps: []u32) void {
    const s = f.get(off, len);
    const nb = (n + seg.block_n - 1) / seg.block_n;
    const data = s.ptr + nb * 12;
    var prev: u32 = std.math.maxInt(u32);
    var o: usize = 0;
    var start: u32 = 0;
    for (0..nb) |bi| {
        const sk = s[bi * 12 ..][0..12];
        const end = std.mem.readInt(u32, sk[4..8], .little);
        const bd = sk[9];
        const bm = sk[10];
        const cnt: usize = @as(usize, sk[11]) + 1;
        pack.unpack(data + start, cnt, bd, docs[o..][0..cnt]);
        pack.unpack(data + start + pack.packedLen(cnt, bd), cnt, bm, imps[o..][0..cnt]);
        for (docs[o..][0..cnt]) |*d| {
            d.* = prev +% d.* +% 1;
            prev = d.*;
        }
        o += cnt;
        start = end;
    }
}

pub fn idf(h: *const Head, df: u32) f32 {
    const n: f32 = @floatFromInt(h.ndocs);
    const d: f32 = @floatFromInt(df);
    return @log(1 + (n - d + 0.5) / (d + 0.5));
}

pub const Hit = struct { doc: u32, score: f32 };

fn better(_: void, a: Hit, b: Hit) bool {
    return a.score > b.score or (a.score == b.score and a.doc < b.doc);
}

pub const Scratch = struct {
    acc: []f32,
    touched: std.ArrayList(u32) = .empty,
    docs: []u32,
    imps: []u32,
    hits: std.ArrayList(Hit) = .empty,
};

pub const Result = struct {
    top: [10]Hit = undefined,
    n: usize = 0,
    exact: bool = true,
    rounds: u32 = 0,
    bytes: u64 = 0,
    reqs: u64 = 0,
    fallback_bytes: u64 = 0,
};

fn scale(w: f32, imp: u32) f32 {
    return w * @as(f32, @floatFromInt(imp)) / 255.0 * (seg.k1 + 1);
}

fn topk(gpa: std.mem.Allocator, sc: *Scratch, r: *Result) void {
    sc.hits.clearRetainingCapacity();
    for (sc.touched.items) |d| sc.hits.append(gpa, .{ .doc = d, .score = sc.acc[d] }) catch unreachable;
    std.sort.pdq(Hit, sc.hits.items, {}, better);
    r.n = @min(10, sc.hits.items.len);
    @memcpy(r.top[0..r.n], sc.hits.items[0..r.n]);
}

fn addList(gpa: std.mem.Allocator, sc: *Scratch, docs: []const u32, imps: []const u32, w: f32) void {
    for (docs, imps) |d, i| {
        if (sc.acc[d] == 0) sc.touched.append(gpa, d) catch unreachable;
        sc.acc[d] += scale(w, i);
    }
}

fn reset(sc: *Scratch) void {
    for (sc.touched.items) |d| sc.acc[d] = 0;
    sc.touched.clearRetainingCapacity();
}

/// The full lists of each term: the reference result.
pub fn exhaustive(gpa: std.mem.Allocator, h: *const Head, f: *Fetch, sc: *Scratch, terms: []const []const u8) Result {
    var r = Result{};
    for (terms) |term| {
        const t = lookup(h, f, term);
        if (!t.found) continue;
        const w = idf(h, t.df);
        if (t.ninline > 0) {
            var ii: [2]u32 = undefined;
            for (0..t.ninline) |i| ii[i] = t.iimps[i];
            addList(gpa, sc, t.idocs[0..t.ninline], ii[0..t.ninline], w);
        } else {
            decode(f, t.list_off, t.list_bytes, t.df, sc.docs, sc.imps);
            addList(gpa, sc, sc.docs[0..t.df], sc.imps[0..t.df], w);
        }
    }
    topk(gpa, sc, &r);
    reset(sc);
    return r;
}

/// The tiered path with the exactness check, as a client runs it.
pub fn tiered(gpa: std.mem.Allocator, h: *const Head, f: *Fetch, sc: *Scratch, terms: []const []const u8) Result {
    var r = Result{};
    const b0 = f.bytes;
    const q0 = f.reqs;
    var info: [8]Term = undefined;
    for (terms, 0..) |term, i| info[i] = lookup(h, f, term);
    r.rounds += f.round();
    // Round trip 2: tiers, or full lists for terms with no tier.
    var rest_sum: f32 = 0;
    var rest: [8]f32 = @splat(0);
    var seen = std.AutoHashMap(u32, u8).init(gpa);
    defer seen.deinit();
    for (terms, 0..) |_, i| {
        const t = info[i];
        if (!t.found) continue;
        const w = idf(h, t.df);
        if (t.ninline > 0) {
            var ii: [2]u32 = undefined;
            for (0..t.ninline) |j| ii[j] = t.iimps[j];
            addList(gpa, sc, t.idocs[0..t.ninline], ii[0..t.ninline], w);
            continue;
        }
        if (t.tier_bytes == 0) {
            decode(f, t.list_off, t.list_bytes, t.df, sc.docs, sc.imps);
            addList(gpa, sc, sc.docs[0..t.df], sc.imps[0..t.df], w);
        } else {
            decode(f, t.tier_off, t.tier_bytes, seg.tier_n, sc.docs, sc.imps);
            addList(gpa, sc, sc.docs[0..seg.tier_n], sc.imps[0..seg.tier_n], w);
            for (sc.docs[0..seg.tier_n]) |d| {
                const e = seen.getOrPut(d) catch unreachable;
                if (!e.found_existing) e.value_ptr.* = 0;
                e.value_ptr.* |= @as(u8, 1) << @intCast(i);
            }
            rest[i] = scale(w, t.thr);
            rest_sum += rest[i];
            r.fallback_bytes += t.list_bytes;
        }
    }
    r.rounds += f.round();
    topk(gpa, sc, &r);
    // The check of exactness.
    if (rest_sum > 0) {
        const kth: f32 = if (r.n == 10) r.top[9].score else 0;
        if (rest_sum > kth) r.exact = false;
        if (r.exact) {
            for (sc.hits.items[r.n..]) |hh| {
            var ub = hh.score;
            const m = seen.get(hh.doc) orelse 0;
            for (terms, 0..) |_, i| {
                if (rest[i] > 0 and m & (@as(u8, 1) << @intCast(i)) == 0) ub += rest[i];
            }
            if (ub > kth) {
                r.exact = false;
                break;
            }
            }
        }
    }
    reset(sc);
    if (!r.exact) {
        // Round trip 4 (after the titles): the full lists of the tiered
        // terms. The bench takes the exhaustive result in that case.
        f.bytes += r.fallback_bytes;
        f.reqs += 1;
        r.rounds += 1;
    }
    // Round trip 3: the titles of the top 10.
    for (r.top[0..r.n]) |hh| _ = f.get(h.title_off + @as(u64, hh.doc) * h.title_w, h.title_w);
    r.rounds += f.round();
    r.bytes = f.bytes - b0;
    r.reqs = f.reqs - q0;
    return r;
}

/// Decodes block bi of the list at off with n postings into docs and
/// imps, and returns the count. prev is the last document of block bi - 1
/// (or maxInt(u32) for block 0).
fn decodeBlock(file: []const u8, off: u64, n: usize, bi: usize, docs: []u32, imps: []u32) usize {
    const nb = (n + seg.block_n - 1) / seg.block_n;
    const skip = file[off..];
    const data = file.ptr + off + nb * 12;
    const start: u32 = if (bi == 0) 0 else std.mem.readInt(u32, skip[(bi - 1) * 12 + 4 ..][0..4], .little);
    var prev: u32 = if (bi == 0) std.math.maxInt(u32) else std.mem.readInt(u32, skip[(bi - 1) * 12 ..][0..4], .little);
    const sk = skip[bi * 12 ..][0..12];
    const cnt: usize = @as(usize, sk[11]) + 1;
    pack.unpack(data + start, cnt, sk[9], docs[0..cnt]);
    pack.unpack(data + start + pack.packedLen(cnt, sk[9]), cnt, sk[10], imps[0..cnt]);
    for (docs[0..cnt]) |*d| {
        d.* = prev +% d.* +% 1;
        prev = d.*;
    }
    return cnt;
}

fn blockBytes(file: []const u8, off: u64, n: usize, bi: usize) u64 {
    const skip = file[off..];
    const start: u32 = if (bi == 0) 0 else std.mem.readInt(u32, skip[(bi - 1) * 12 + 4 ..][0..4], .little);
    const end = std.mem.readInt(u32, skip[bi * 12 + 4 ..][0..4], .little);
    _ = n;
    return end - start;
}

/// The block-max path. Round trip 1: the dictionary blocks. Round trip 2:
/// for each term with a tier, the tier and the skip table of the full
/// list in one range (they are adjacent); for each other term, its full
/// list. The 10th lower bound of the tiers is the threshold. The doc
/// space splits at each block end of each term; the upper bound of an
/// interval is the sum of the largest impact of the block of each term
/// that covers it. Round trip 3: the blocks of each interval with an upper
/// bound >= the threshold. The scores of the documents in those intervals
/// are exact, and no other document can score above the threshold. Round
/// trip 4: the titles.
pub fn blockmax(gpa: std.mem.Allocator, h: *const Head, f: *Fetch, sc: *Scratch, terms: []const []const u8) Result {
    var r = Result{};
    const b0 = f.bytes;
    const q0 = f.reqs;
    var info: [8]Term = undefined;
    for (terms, 0..) |term, i| info[i] = lookup(h, f, term);
    r.rounds += f.round();

    var w: [8]f32 = @splat(0);
    var nb: [8]usize = @splat(0);
    for (terms, 0..) |_, i| {
        const t = info[i];
        if (!t.found) continue;
        w[i] = idf(h, t.df);
        if (t.ninline > 0) {
            var ii: [2]u32 = undefined;
            for (0..t.ninline) |j| ii[j] = t.iimps[j];
            addList(gpa, sc, t.idocs[0..t.ninline], ii[0..t.ninline], w[i]);
        } else if (t.tier_bytes == 0) {
            decode(f, t.list_off, t.list_bytes, t.df, sc.docs, sc.imps);
            addList(gpa, sc, sc.docs[0..t.df], sc.imps[0..t.df], w[i]);
        } else {
            nb[i] = (t.df + seg.block_n - 1) / seg.block_n;
            _ = f.get(t.tier_off, t.tier_bytes + nb[i] * 12);
            decode(f, t.tier_off, t.tier_bytes, seg.tier_n, sc.docs, sc.imps);
            addList(gpa, sc, sc.docs[0..seg.tier_n], sc.imps[0..seg.tier_n], w[i]);
        }
    }
    r.rounds += f.round();
    topk(gpa, sc, &r);
    const theta: f32 = if (r.n == 10) r.top[9].score else 0;
    reset(sc);

    // The upper bound of each interval. The cursor of each tiered term
    // walks its skip table; the terms with exact lists add their exact
    // scores later, so the bound adds their largest impact.
    var exact_max: f32 = 0;
    for (terms, 0..) |_, i| {
        const t = info[i];
        if (t.found and nb[i] == 0) exact_max += scale(w[i], if (t.ninline > 0) @max(t.iimps[0], t.iimps[t.ninline - 1]) else t.maxi);
    }
    var need = std.AutoHashMap(u64, void).init(gpa); // (term << 32 | block)
    defer need.deinit();
    var cur: [8]usize = @splat(0);
    var lo: u64 = 0;
    while (true) {
        // The interval starts at lo and ends at the smallest block end.
        var hi: u64 = std.math.maxInt(u64);
        var ub = exact_max;
        var any = false;
        for (terms, 0..) |_, i| {
            if (nb[i] == 0 or cur[i] >= nb[i]) continue;
            any = true;
            const sk = f.file[info[i].list_off + cur[i] * 12 ..][0..12];
            hi = @min(hi, std.mem.readInt(u32, sk[0..4], .little));
            ub += scale(w[i], sk[8]);
        }
        if (!any) break;
        if (ub >= theta) {
            for (terms, 0..) |_, i| {
                if (nb[i] > 0 and cur[i] < nb[i]) need.put(@as(u64, i) << 32 | cur[i], {}) catch unreachable;
            }
        }
        for (terms, 0..) |_, i| {
            if (nb[i] == 0 or cur[i] >= nb[i]) continue;
            const sk = f.file[info[i].list_off + cur[i] * 12 ..][0..12];
            if (std.mem.readInt(u32, sk[0..4], .little) == hi) cur[i] += 1;
        }
        lo = hi + 1;
    }

    // Round trip 3: the needed blocks; a run of adjacent blocks is one
    // range. Then the exact scores.
    var hot = std.AutoHashMap(u32, void).init(gpa);
    defer hot.deinit();
    for (terms, 0..) |_, i| {
        if (nb[i] == 0) continue;
        var prev_needed = false;
        for (0..nb[i]) |bi| {
            const needed = need.contains(@as(u64, i) << 32 | bi);
            if (needed) {
                const bytes = blockBytes(f.file, info[i].list_off, info[i].df, bi);
                f.bytes += bytes;
                if (!prev_needed) f.reqs += 1;
                f.round_used = true;
                const cnt = decodeBlock(f.file, info[i].list_off, info[i].df, bi, sc.docs, sc.imps);
                addList(gpa, sc, sc.docs[0..cnt], sc.imps[0..cnt], w[i]);
                for (sc.docs[0..cnt]) |d| hot.put(d, {}) catch unreachable;
            }
            prev_needed = needed;
        }
    }
    r.rounds += f.round();
    // Add the exact lists again for the hot documents only: a document
    // outside each needed block of the tiered terms has an upper bound
    // below the threshold, unless no term has a tier.
    var has_tier = false;
    for (nb[0..terms.len]) |x| has_tier = has_tier or x > 0;
    for (terms, 0..) |_, i| {
        const t = info[i];
        if (!t.found or nb[i] > 0) continue;
        if (t.ninline > 0) {
            var ii: [2]u32 = undefined;
            for (0..t.ninline) |j| ii[j] = t.iimps[j];
            addList(gpa, sc, t.idocs[0..t.ninline], ii[0..t.ninline], w[i]);
        } else {
            decode(f, t.list_off, t.list_bytes, t.df, sc.docs, sc.imps);
            addList(gpa, sc, sc.docs[0..t.df], sc.imps[0..t.df], w[i]);
        }
    }
    _ = f.round();
    topk(gpa, sc, &r);
    reset(sc);
    for (r.top[0..r.n]) |hh| _ = f.get(h.title_off + @as(u64, hh.doc) * h.title_w, h.title_w);
    r.rounds += f.round();
    r.bytes = f.bytes - b0;
    r.reqs = f.reqs - q0;
    return r;
}
