//! The postings builder and the segment writer of the search prototype.
//!
//! Builder is the sink of the tokenizer. It has an open addressing table
//! of the term hashes. A slot has the hash, the term id, the last document
//! of the term, the index of its last pair, and the document frequency.
//! For each token, if the document differs from the last document of the
//! term, the builder appends a pair (term id, document, tf = 1). Else it
//! adds one to the tf of the last pair. The pairs are in document order.
//!
//! write makes the segment from the builder:
//!
//! 1. It folds the first occurrence of each term to lower case and sorts
//!    the term ids by their bytes.
//! 2. A counting sort puts the pairs in the order of the terms. The
//!    documents of each term stay in ascending order.
//! 3. For each posting, it stores a BM25 impact of 8 bits: the tf part of
//!    BM25 with the length of the document, divided by k1 + 1. A query
//!    multiplies the impact by the idf of the term, so it needs no column
//!    of document lengths.
//! 4. It encodes the postings of each term in blocks of 128: the gaps
//!    minus one and the impacts, each bit packed with the width of the
//!    largest value of the block. A skip table before the blocks has 12
//!    bytes for each block: the last document, the end offset, the largest
//!    impact, the two widths, and the count. A term with more than 256
//!    postings first gets a tier: its 256 postings with the largest
//!    impacts, in document order, in the same block format.
//! 5. The term dictionary is a list of blocks of about 4 KB, with front
//!    coded terms. A term with 1 or 2 postings has them in its entry.
//! 6. The titles are a column of 64 bytes for each document: the first
//!    64 bytes of its text.
//! 7. The head has the counts, the offsets of the regions, and the first
//!    term of each dictionary block. The footer of 32 bytes at the end of
//!    the file has the offset and the length of the head.
//!
//! docs/dev/search-design.md has the layout of each part.
//!
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const buf = @import("buf.zig");
const pack = @import("pack.zig");
const corpus = @import("corpus.zig");

pub const block_n = 128;
pub const tier_n = 256;
pub const inline_max = 2;
pub const title_w = 64;
pub const k1: f32 = 1.2;
pub const bm25_b: f32 = 0.75;
pub const footer_magic = "ZTSRCH01";
pub const head_magic: u32 = 0x4448535A; // "ZSHD"

pub const Entry = extern struct { key: u64, tid: u32, last_doc: u32, last_pair: u32, df: u32 };

pub const Builder = struct {
    text: []const u8,
    slots: []Entry,
    mask: u64,
    nterms: u32 = 0,
    tpos: []u64,
    tlen: []u32,
    pdoc: []u32,
    ptid: []u32,
    ptf: []u8,
    np: usize = 0,
    doclen: []u32,

    pub fn init(text: []const u8, slots_log2: u6, max_docs: usize) Builder {
        const cap = @as(usize, 1) << slots_log2;
        const max_pairs = text.len / 2 + 16;
        return .{
            .text = text,
            .slots = buf.alloc(Entry, cap),
            .mask = cap - 1,
            .tpos = buf.alloc(u64, cap / 2),
            .tlen = buf.alloc(u32, cap / 2),
            .pdoc = buf.alloc(u32, max_pairs),
            .ptid = buf.alloc(u32, max_pairs),
            .ptf = buf.alloc(u8, max_pairs),
            .doclen = buf.alloc(u32, max_docs + 1),
        };
    }

    pub inline fn add(b: *Builder, h: u64, doc: u32, pos: usize, len: u32) void {
        b.doclen[doc] += 1;
        var i = h & b.mask;
        var e = &b.slots[i];
        while (e.key != h) {
            if (e.key == 0) {
                if (b.nterms >= b.tpos.len) @panic("term table full");
                e.* = .{ .key = h, .tid = b.nterms, .last_doc = std.math.maxInt(u32), .last_pair = 0, .df = 0 };
                b.tpos[b.nterms] = pos;
                b.tlen[b.nterms] = len;
                b.nterms += 1;
                break;
            }
            i = (i + 1) & b.mask;
            e = &b.slots[i];
        }
        if (e.last_doc != doc) {
            e.last_doc = doc;
            e.df += 1;
            e.last_pair = @intCast(b.np);
            b.pdoc[b.np] = doc;
            b.ptid[b.np] = e.tid;
            b.ptf[b.np] = 1;
            b.np += 1;
        } else {
            b.ptf[e.last_pair] +|= 1;
        }
    }
};

/// Writes the lower case form of a token to out and returns its length:
/// A-Z get 0x20, and the Latin-1 capitals after 0xC3 get 0x20, as in the
/// tokenizer.
pub fn fold(s: []const u8, out: []u8) usize {
    for (s, 0..) |c, i| {
        var d = c;
        if (c -% 'A' < 26) d = c + 32;
        if (i > 0 and s[i - 1] == 0xC3 and c >= 0x80 and c <= 0x9E and c != 0x97) d = c + 32;
        out[i] = d;
    }
    return s.len;
}

pub const Phase = struct { name: []const u8, ns: u64 };

pub const Out = struct {
    bytes: []u8,
    len: usize,
    post_bytes: usize,
    dict_bytes: usize,
    title_bytes: usize,
    head_bytes: usize,
    nterms: u32,
    npostings: usize,
    nblocks: usize,
    phases: [8]Phase = undefined,
    nphase: usize = 0,
};

const SortCtx = struct {
    arena: []const u8,
    off: []const u32,
    fn term(c: SortCtx, t: u32) []const u8 {
        return c.arena[c.off[t]..c.off[t + 1]];
    }
    fn less(c: SortCtx, a: u32, b: u32) bool {
        return std.mem.order(u8, c.term(a), c.term(b)) == .lt;
    }
};

pub fn impact(tf: u32, dl: u32, avgdl: f32) u8 {
    const t: f32 = @floatFromInt(tf);
    const norm = k1 * (1 - bm25_b + bm25_b * @as(f32, @floatFromInt(dl)) / avgdl);
    const q = t / (t + norm); // tf * (k1 + 1) / (tf + norm), over k1 + 1
    return @intFromFloat(@max(1, @ceil(q * 255)));
}

fn encList(docs: []const u32, imps: []const u8, out: [*]u8) usize {
    const nb = (docs.len + block_n - 1) / block_n;
    const skip = out;
    var o: usize = nb * 12;
    const data_start = o;
    var prev: u32 = std.math.maxInt(u32);
    var gaps: [block_n]u32 = undefined;
    var iv: [block_n]u32 = undefined;
    for (0..nb) |bi| {
        const lo = bi * block_n;
        const hi = @min(lo + block_n, docs.len);
        var gmax: u32 = 0;
        var imax: u32 = 0;
        for (lo..hi, 0..) |i, j| {
            gaps[j] = docs[i] -% prev -% 1;
            prev = docs[i];
            iv[j] = imps[i];
            gmax |= gaps[j];
            imax = @max(imax, iv[j]);
        }
        const n = hi - lo;
        const bd = pack.bitsFor(gmax);
        const bm = pack.bitsFor(imax);
        o += pack.pack(gaps[0..n], bd, out + o);
        o += pack.pack(iv[0..n], bm, out + o);
        const s = skip + bi * 12;
        std.mem.writeInt(u32, s[0..4], prev, .little);
        std.mem.writeInt(u32, s[4..8], @intCast(o - data_start), .little);
        s[8] = @intCast(imax);
        s[9] = bd;
        s[10] = bm;
        s[11] = @intCast(n - 1);
    }
    return o;
}

fn put32(out: [*]u8, o: *usize, v: u32) void {
    std.mem.writeInt(u32, out[o.*..][0..4], v, .little);
    o.* += 4;
}
fn put64(out: [*]u8, o: *usize, v: u64) void {
    std.mem.writeInt(u64, out[o.*..][0..8], v, .little);
    o.* += 8;
}

pub fn write(b: *Builder, ndocs: u32, dict_target: usize) Out {
    var r: Out = undefined;
    r.nphase = 0;
    var t0 = buf.now();
    const mark = struct {
        fn f(rr: *Out, name: []const u8, t: *u64) void {
            const t1 = buf.now();
            rr.phases[rr.nphase] = .{ .name = name, .ns = t1 - t.* };
            rr.nphase += 1;
            t.* = t1;
        }
    }.f;
    const nt = b.nterms;
    // 1. The terms in lower case, then the order of their bytes.
    const df = buf.alloc(u32, nt);
    for (b.slots) |e| {
        if (e.key != 0) df[e.tid] = e.df;
    }
    const toff = buf.alloc(u32, nt + 1);
    var tl: usize = 0;
    for (0..nt) |t| tl += b.tlen[t];
    const arena = buf.alloc(u8, tl + 8);
    var ao: u32 = 0;
    for (0..nt) |t| {
        toff[t] = ao;
        ao += @intCast(fold(b.text[b.tpos[t]..][0..b.tlen[t]], arena[ao..]));
    }
    toff[nt] = ao;
    const order = buf.alloc(u32, nt);
    for (order, 0..) |*o, i| o.* = @intCast(i);
    const ctx = SortCtx{ .arena = arena, .off = toff };
    std.sort.pdq(u32, order, ctx, SortCtx.less);
    mark(&r, "sort terms", &t0);

    // 2. The counting sort of the pairs by the order of the terms.
    const start = buf.alloc(u64, nt + 1);
    var sum: u64 = 0;
    for (order) |t| {
        start[t] = sum;
        sum += df[t];
    }
    const cur = buf.alloc(u64, nt);
    @memcpy(cur, start[0..nt]);
    const docs = buf.alloc(u32, b.np);
    const tfs = buf.alloc(u8, b.np);
    for (0..b.np) |p| {
        const t = b.ptid[p];
        const d = cur[t];
        cur[t] = d + 1;
        docs[d] = b.pdoc[p];
        tfs[d] = b.ptf[p];
    }
    mark(&r, "group pairs", &t0);

    // 3. Impacts.
    var total_len: u64 = 0;
    for (b.doclen[0..ndocs]) |l| total_len += l;
    const avgdl: f32 = @as(f32, @floatFromInt(total_len)) / @as(f32, @floatFromInt(@max(ndocs, 1)));
    const imps = buf.alloc(u8, b.np);
    for (0..b.np) |i| imps[i] = impact(tfs[i], b.doclen[docs[i]], avgdl);
    mark(&r, "impacts", &t0);

    // 4 and 5. Postings and dictionary.
    const cap = b.np * 6 + nt * 64 + @as(usize, ndocs) * title_w + (16 << 20);
    const out = buf.alloc(u8, cap);
    var po: usize = 0;
    const dict = buf.alloc(u8, nt * 40 + (1 << 20));
    var dl: usize = 0;
    var sparse_off = std.ArrayList(u32).empty;
    var sparse_terms = std.ArrayList(u8).empty;
    const gpa = std.heap.page_allocator;
    var prev_term: []const u8 = "";
    var block_start: usize = 0;
    var sel_docs = buf.alloc(u32, tier_n);
    var sel_imps = buf.alloc(u8, tier_n);
    for (order, 0..) |t, k| {
        const term = ctx.term(t);
        if (k == 0 or dl - block_start >= dict_target) {
            block_start = dl;
            sparse_off.append(gpa, @intCast(dl)) catch unreachable;
            const fl: u8 = @intCast(@min(term.len, 255));
            sparse_terms.append(gpa, fl) catch unreachable;
            sparse_terms.appendSlice(gpa, term[0..fl]) catch unreachable;
            put64(dict.ptr, &dl, po);
            prev_term = "";
        }
        var shared: usize = 0;
        while (shared < @min(prev_term.len, term.len, 255) and prev_term[shared] == term[shared]) shared += 1;
        const suf = @min(term.len - shared, 255);
        dict[dl] = @intCast(shared);
        dict[dl + 1] = @intCast(suf);
        dl += 2;
        @memcpy(dict[dl..][0..suf], term[shared..][0..suf]);
        dl += suf;
        prev_term = term;
        const n = df[t];
        dl += pack.putVar(dict.ptr + dl, n);
        const s0 = start[t];
        const d = docs[s0..][0..n];
        const im = imps[s0..][0..n];
        if (n <= inline_max) {
            for (d, im) |x, y| {
                dl += pack.putVar(dict.ptr + dl, x);
                dict[dl] = y;
                dl += 1;
            }
            continue;
        }
        var maxi: u8 = 0;
        for (im) |y| maxi = @max(maxi, y);
        var tier_bytes: usize = 0;
        var thr: u8 = 0;
        if (n > tier_n) {
            // The tier: the tier_n largest impacts, ties to the lower doc.
            var hist: [256]u32 = @splat(0);
            for (im) |y| hist[y] += 1;
            var acc: u32 = 0;
            var v: usize = 256;
            while (v > 0) {
                v -= 1;
                if (acc + hist[v] >= tier_n) break;
                acc += hist[v];
            }
            thr = @intCast(v);
            var take_eq = tier_n - acc;
            var m: usize = 0;
            for (d, im) |x, y| {
                if (y > thr or (y == thr and take_eq > 0)) {
                    if (y == thr) take_eq -= 1;
                    sel_docs[m] = x;
                    sel_imps[m] = y;
                    m += 1;
                }
            }
            tier_bytes = encList(sel_docs[0..m], sel_imps[0..m], out.ptr + po);
            po += tier_bytes;
        }
        const list_bytes = encList(d, im, out.ptr + po);
        po += list_bytes;
        dict[dl] = maxi;
        dict[dl + 1] = thr;
        dl += 2;
        dl += pack.putVar(dict.ptr + dl, tier_bytes);
        dl += pack.putVar(dict.ptr + dl, list_bytes);
    }
    mark(&r, "encode", &t0);

    // Layout: postings, dictionary, titles, head, footer.
    const dict_off = po;
    @memcpy(out[po..][0..dl], dict[0..dl]);
    po += dl;
    const title_off = po;
    var p: usize = 0;
    for (0..ndocs) |i| {
        const e = std.mem.indexOfScalarPos(u8, b.text, p, corpus.doc_sep) orelse b.text.len;
        const n = @min(e - p, title_w);
        @memcpy(out[po + i * title_w ..][0..n], b.text[p..][0..n]);
        @memset(out[po + i * title_w + n ..][0 .. title_w - n], 0);
        p = @min(e + 1, b.text.len);
    }
    po += @as(usize, ndocs) * title_w;
    mark(&r, "titles", &t0);
    const head_off = po;
    put32(out.ptr, &po, head_magic);
    put32(out.ptr, &po, 1);
    put32(out.ptr, &po, ndocs);
    put32(out.ptr, &po, nt);
    put32(out.ptr, &po, @bitCast(avgdl));
    put32(out.ptr, &po, @intCast(sparse_off.items.len));
    put64(out.ptr, &po, 0);
    put64(out.ptr, &po, dict_off);
    put64(out.ptr, &po, title_off);
    put32(out.ptr, &po, title_w);
    put32(out.ptr, &po, @intCast(dl));
    for (sparse_off.items) |o| put32(out.ptr, &po, o);
    @memcpy(out[po..][0..sparse_terms.items.len], sparse_terms.items);
    po += sparse_terms.items.len;
    const head_len = po - head_off;
    put64(out.ptr, &po, head_off);
    put64(out.ptr, &po, head_len);
    put32(out.ptr, &po, 1);
    put32(out.ptr, &po, 0);
    @memcpy(out[po..][0..8], footer_magic);
    po += 8;
    @memset(out[po..][0..8], 0);
    r.bytes = out;
    r.len = po;
    r.post_bytes = dict_off;
    r.dict_bytes = dl;
    r.title_bytes = @as(usize, ndocs) * title_w;
    r.head_bytes = head_len + 32;
    r.nterms = nt;
    r.npostings = b.np;
    r.nblocks = sparse_off.items.len;
    return r;
}
