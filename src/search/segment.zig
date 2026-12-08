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
const tok = @import("tokenize.zig");

pub const block_n = 128;
pub const tier_n = 256;
pub const inline_max = 2;
pub const title_w = 64;
pub const k1: f32 = 1.2;
pub const bm25_b: f32 = 0.75;
pub const footer_magic = "ZTSRCH01";
pub const head_magic: u32 = 0x4448535A; // "ZSHD"

/// A slot of the table of a partition: 16 bytes, so the 32,768 slots of
/// one partition are 512 KB and stay in the L2 cache.
pub const Slot = extern struct { key: u64, last_doc: u32, tidtf: u32 };

pub const nparts = 256;
const tok_chunk = 2048;
const pair_chunk = 4096;
const part_slots_log2 = 15;
/// The text of one batch. Phase 1 holds the tokens of one batch only.
pub const batch_bytes = 64 << 20;

// A routed token: bits 0-47 of the hash, its offset in the document
// (65,535 for an offset past that), and its document. With the 8 bits of
// the partition, a term has a key of 56 bits.
const Tok = extern struct { lo: u32, hi_rel: u32, doc: u32 };

const ChunkList = struct {
    ids: std.ArrayList(u32) = .empty,
    base: usize = 0, // the index of the first item of the last chunk
    n: u32,
};

const Part = struct {
    slots: []Slot,
    nterms: u32 = 0,
    toks: ChunkList = .{ .n = tok_chunk },
    pairs: ChunkList = .{ .n = pair_chunk },
};

pub const Builder = struct {
    text: []const u8,
    parts: []Part,
    tok_pool: []Tok,
    tok_next: u32 = 0,
    pair_pool: []u64,
    pair_next: u32 = 0,
    nterms: u32 = 0,
    tpos: []u64,
    tpart: []u8,
    np: usize = 0,
    doclen: []u32,
    docstart: []u32,
    last_doc: u32 = std.math.maxInt(u32),
    cur_start: usize = 0,
    t_route: u64 = 0,
    t_count: u64 = 0,

    pub fn init(text: []const u8, max_terms: usize, max_docs: usize) Builder {
        const parts = std.heap.page_allocator.alloc(Part, nparts) catch unreachable;
        const all_slots = buf.alloc(Slot, nparts << part_slots_log2);
        for (parts, 0..) |*p, i| p.* = .{ .slots = all_slots[i << part_slots_log2 ..][0 .. 1 << part_slots_log2] };
        const max_toks = batch_bytes / 2 + nparts * tok_chunk;
        const max_pairs = text.len / 3 + nparts * pair_chunk * 2;
        return .{
            .text = text,
            .parts = parts,
            .tok_pool = buf.alloc(Tok, max_toks),
            .pair_pool = buf.alloc(u64, max_pairs),
            .tpos = buf.alloc(u64, max_terms),
            .tpart = buf.alloc(u8, max_terms),
            .doclen = buf.alloc(u32, max_docs + 1),
            .docstart = buf.alloc(u32, max_docs + 2),
        };
    }

    fn next(pool_next: *u32, c: *ChunkList, comptime size: usize) void {
        c.ids.append(std.heap.page_allocator, pool_next.*) catch unreachable;
        c.base = @as(usize, pool_next.*) * size;
        pool_next.* += 1;
        c.n = 0;
    }

    /// Phase 1: routes each token to the partition of its top 8 bits of
    /// hash. The writes go to 256 streams of chunks of 2048 tokens of 12
    /// bytes.
    pub inline fn add(b: *Builder, h: u64, doc: u32, pos: usize, len: u32) void {
        _ = len;
        b.doclen[doc] += 1;
        if (doc != b.last_doc) b.startDoc(doc, pos);
        const p = &b.parts[h >> 56];
        const c = &p.toks;
        if (c.n == tok_chunk) next(&b.tok_next, c, tok_chunk);
        const rel: u32 = @intCast(@min(pos - b.cur_start, 0xFFFF));
        b.tok_pool[c.base + c.n] = .{ .lo = @truncate(h), .hi_rel = @as(u32, @as(u16, @truncate(h >> 32))) | rel << 16, .doc = doc };
        c.n += 1;
    }

    fn startDoc(b: *Builder, doc: u32, pos: usize) void {
        var d = b.last_doc +% 1;
        while (d <= doc) : (d += 1) b.docstart[d] = @intCast(pos);
        b.last_doc = doc;
        b.cur_start = pos;
    }

    /// Tokenizes the text in batches. After each batch, phase 2 runs on
    /// each partition: the tokens of one partition go into its own table,
    /// which stays in the L2 cache.
    pub fn run(b: *Builder, tk: anytype) u32 {
        var a: usize = 0;
        var doc: u32 = 0;
        while (a < b.text.len) {
            var e = @min(a + batch_bytes, b.text.len);
            while (e < b.text.len and b.text[e - 1] != corpus.doc_sep) e += 1;
            const t0 = buf.now();
            var off = Offset{ .b = b, .base = a, .doc0 = doc };
            const n = tk.run(b.text[a..e], &off);
            const t1 = buf.now();
            b.t_route += t1 - t0;
            doc += n;
            for (b.parts, 0..) |*p, pi| b.count(p, @intCast(pi));
            b.tok_next = 0;
            b.t_count += buf.now() - t1;
            a = e;
        }
        const t1 = buf.now();
        for (b.parts) |*p| b.flush(p);
        b.t_count += buf.now() - t1;
        return doc;
    }

    const Offset = struct {
        b: *Builder,
        base: usize,
        doc0: u32,
        pub inline fn add(o: *Offset, h: u64, doc: u32, pos: usize, len: u32) void {
            o.b.add(h, o.doc0 + doc, o.base + pos, len);
        }
    };

    inline fn emit(b: *Builder, p: *Part, doc: u32, tidtf: u32) void {
        const c = &p.pairs;
        if (c.n == pair_chunk) next(&b.pair_next, c, pair_chunk);
        // doc in bits 0-31, term id in bits 32-55, tf in 56-63.
        b.pair_pool[c.base + c.n] = @as(u64, doc) | @as(u64, tidtf >> 8) << 32 | @as(u64, tidtf & 0xFF) << 56;
        c.n += 1;
        b.np += 1;
    }

    /// Phase 2 for one partition. A slot keeps the tf of the current
    /// document of its term, and emits the pair when the next document of
    /// the term comes. The pairs of a term are in document order.
    fn count(b: *Builder, p: *Part, pi: u8) void {
        const mask: u64 = (1 << part_slots_log2) - 1;
        const ids = p.toks.ids.items;
        for (ids, 0..) |cid, k| {
            const n: usize = if (k + 1 == ids.len) p.toks.n else tok_chunk;
            const toks = b.tok_pool[@as(usize, cid) * tok_chunk ..][0..n];
            for (toks) |t| {
                const h = @as(u64, t.hi_rel & 0xFFFF) << 32 | t.lo;
                const doc = t.doc;
                var i = (h >> 20) & mask;
                var e = &p.slots[i];
                while (e.key != h) {
                    if (e.key == 0) {
                        if (p.nterms * 10 > 7 << part_slots_log2) @panic("partition table full");
                        if (b.nterms >= 1 << 24) @panic("too many terms");
                        e.* = .{ .key = h, .last_doc = doc, .tidtf = b.nterms << 8 };
                        b.tpos[b.nterms] = b.firstPos(doc, t.hi_rel >> 16, h, pi);
                        b.tpart[b.nterms] = pi;
                        b.nterms += 1;
                        p.nterms += 1;
                        break;
                    }
                    i = (i + 1) & mask;
                    e = &p.slots[i];
                }
                if (e.last_doc != doc) {
                    b.emit(p, e.last_doc, e.tidtf);
                    e.last_doc = doc;
                    e.tidtf = (e.tidtf & ~@as(u32, 0xFF)) | 1;
                } else if (e.tidtf & 0xFF != 0xFF) {
                    e.tidtf += 1;
                }
            }
        }
        p.toks.ids.clearRetainingCapacity();
        p.toks.n = tok_chunk;
    }

    /// The position of a new term in the text. An offset of 65,535 or
    /// more in its document needs a scan of the rest of the document for
    /// a token with the same key.
    fn firstPos(b: *Builder, doc: u32, rel: u32, key: u64, pi: u8) u64 {
        const d0: usize = b.docstart[doc];
        if (rel < 0xFFFF) return d0 + rel;
        var p = d0 + 0xFFFF;
        while (p > d0 and isWord(b.text, p - 1)) p -= 1;
        var tmp: [1024]u8 = undefined;
        while (p < b.text.len and b.text[p] != corpus.doc_sep) {
            if (!isWord(b.text, p)) {
                p += 1;
                continue;
            }
            var e = p;
            while (e < b.text.len and isWord(b.text, e)) e += 1;
            const n = fold(b.text[p..@min(e, p + tmp.len)], &tmp);
            const h = tok.termHash(tmp[0..n]);
            if (h >> 56 == pi and h & 0xFFFF_FFFF_FFFF == key) return p;
            p = e;
        }
        return d0;
    }

    fn flush(b: *Builder, p: *Part) void {
        for (p.slots) |*e| {
            if (e.key != 0 and e.tidtf & 0xFF != 0) b.emit(p, e.last_doc, e.tidtf);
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

const Enc = struct { off: u64 = 0, tier_bytes: u32 = 0, list_bytes: u32 = 0, maxi: u8 = 0, thr: u8 = 0 };

const Keyed = struct {
    key: u64,
    tid: u32,
    fn less(c: SortCtx, a: Keyed, b: Keyed) bool {
        if (a.key != b.key) return a.key < b.key;
        return SortCtx.less(c, a.tid, b.tid);
    }
};

fn isWord(s: []const u8, p: usize) bool {
    const c = s[p];
    if ((c | 0x20) -% 'a' < 26 or c -% '0' < 10) return true;
    if (c < 0x80) return false;
    // The tokenizer ends a term at UTF-8 punctuation; the corpus has only
    // E2 80 xx and C2 xx as such sequences, so stop there.
    if (c == 0xE2 or c == 0xC2) return false;
    if (c == 0xC3 and p + 1 < s.len and s[p + 1] == 0x97) return false;
    return true;
}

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
    for (b.parts) |*p| {
        const ids = p.pairs.ids.items;
        for (ids, 0..) |cid, k| {
            const n: usize = if (k + 1 == ids.len) p.pairs.n else pair_chunk;
            for (b.pair_pool[@as(usize, cid) * pair_chunk ..][0..n]) |x| df[(x >> 32) & 0xFFFFFF] += 1;
        }
    }
    const toff = buf.alloc(u32, nt + 1);
    const arena = buf.alloc(u8, nt * 24 + 8);
    var ao: u32 = 0;
    for (0..nt) |t| {
        toff[t] = ao;
        var e = b.tpos[t];
        while (e < b.text.len and isWord(b.text, e)) e += 1;
        ao += @intCast(fold(b.text[b.tpos[t]..e], arena[ao..]));
    }
    toff[nt] = ao;
    const ctx = SortCtx{ .arena = arena, .off = toff };
    // Sort (first 8 bytes, id) pairs: an integer compare decides most
    // pairs, and only equal prefixes compare the full bytes.
    const keyed = buf.alloc(Keyed, nt);
    for (keyed, 0..) |*k, t| {
        var w: [8]u8 = @splat(0);
        const term = ctx.term(@intCast(t));
        const n = @min(term.len, 8);
        @memcpy(w[0..n], term[0..n]);
        k.* = .{ .key = std.mem.readInt(u64, &w, .big), .tid = @intCast(t) };
    }
    std.sort.pdq(Keyed, keyed, ctx, Keyed.less);
    const order = buf.alloc(u32, nt);
    for (order, keyed) |*o, k| o.* = k.tid;
    mark(&r, "sort terms", &t0);

    // 2. Group the pairs by term, one partition at a time, and compute the
    // impacts in the same pass. The terms of a partition are contiguous in
    // docs and imps. A posting with tf 1 takes its impact from a table of
    // the documents.
    var total_len: u64 = 0;
    for (b.doclen[0..ndocs]) |l| total_len += l;
    const avgdl: f32 = @as(f32, @floatFromInt(total_len)) / @as(f32, @floatFromInt(@max(ndocs, 1)));
    const imp1 = buf.alloc(u8, ndocs);
    for (imp1, 0..) |*x, d| x.* = impact(1, b.doclen[d], avgdl);
    const start = buf.alloc(u64, nt + 1);
    const docs = buf.alloc(u32, b.np);
    const imps = buf.alloc(u8, b.np);
    const by_part = buf.alloc(u32, nt);
    {
        var sum: u64 = 0;
        var pstart: [nparts + 1]u32 = @splat(0);
        for (0..nt) |t| pstart[b.tpart[t] + 1] += 1;
        for (1..nparts + 1) |i| pstart[i] += pstart[i - 1];
        var fill = pstart;
        for (0..nt) |t| {
            by_part[fill[b.tpart[t]]] = @intCast(t);
            fill[b.tpart[t]] += 1;
        }
        const cur = buf.alloc(u64, nt);
        for (b.parts, 0..) |*p, pi| {
            for (by_part[pstart[pi]..pstart[pi + 1]]) |t| {
                start[t] = sum;
                cur[t] = sum;
                sum += df[t];
            }
            const ids = p.pairs.ids.items;
            for (ids, 0..) |cid, k| {
                const n: usize = if (k + 1 == ids.len) p.pairs.n else pair_chunk;
                for (b.pair_pool[@as(usize, cid) * pair_chunk ..][0..n]) |x| {
                    const t: u32 = @intCast((x >> 32) & 0xFFFFFF);
                    const d = cur[t];
                    cur[t] = d + 1;
                    const doc: u32 = @truncate(x);
                    const tf: u32 = @intCast(x >> 56);
                    docs[d] = doc;
                    imps[d] = if (tf == 1) imp1[doc] else impact(tf, b.doclen[doc], avgdl);
                }
            }
        }
    }
    mark(&r, "group+impacts", &t0);

    // 4. Postings, in the order of the partitions, so the reads of docs
    // and imps are sequential.
    const cap = b.np * 6 + nt * 64 + @as(usize, ndocs) * title_w + (16 << 20);
    const out = buf.alloc(u8, cap);
    var po: usize = 0;
    const enc = buf.alloc(Enc, nt);
    var sel_docs = buf.alloc(u32, tier_n);
    var sel_imps = buf.alloc(u8, tier_n);
    for (by_part) |t| {
        const n = df[t];
        if (n <= inline_max) continue;
        const s0 = start[t];
        const d = docs[s0..][0..n];
        const im = imps[s0..][0..n];
        var e = Enc{ .off = po };
        for (im) |y| e.maxi = @max(e.maxi, y);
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
            e.thr = @intCast(v);
            var take_eq = tier_n - acc;
            var m: usize = 0;
            for (d, im) |x, y| {
                if (y > e.thr or (y == e.thr and take_eq > 0)) {
                    if (y == e.thr) take_eq -= 1;
                    sel_docs[m] = x;
                    sel_imps[m] = y;
                    m += 1;
                }
            }
            e.tier_bytes = @intCast(encList(sel_docs[0..m], sel_imps[0..m], out.ptr + po));
            po += e.tier_bytes;
        }
        e.list_bytes = @intCast(encList(d, im, out.ptr + po));
        po += e.list_bytes;
        enc[t] = e;
    }
    mark(&r, "encode", &t0);

    // 5. The dictionary in the order of the terms.
    const dict = buf.alloc(u8, nt * 48 + (1 << 20));
    var dl: usize = 0;
    var sparse_off = std.ArrayList(u32).empty;
    var sparse_terms = std.ArrayList(u8).empty;
    const gpa = std.heap.page_allocator;
    var prev_term: []const u8 = "";
    var block_start: usize = 0;
    for (order, 0..) |t, k| {
        const term = ctx.term(t);
        if (k == 0 or dl - block_start >= dict_target) {
            block_start = dl;
            sparse_off.append(gpa, @intCast(dl)) catch unreachable;
            const fl: u8 = @intCast(@min(term.len, 255));
            sparse_terms.append(gpa, fl) catch unreachable;
            sparse_terms.appendSlice(gpa, term[0..fl]) catch unreachable;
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
        if (n <= inline_max) {
            const s0 = start[t];
            for (docs[s0..][0..n], imps[s0..][0..n]) |x, y| {
                dl += pack.putVar(dict.ptr + dl, x);
                dict[dl] = y;
                dl += 1;
            }
            continue;
        }
        const e = enc[t];
        dict[dl] = e.maxi;
        dict[dl + 1] = e.thr;
        dl += 2;
        dl += pack.putVar(dict.ptr + dl, e.off);
        dl += pack.putVar(dict.ptr + dl, e.tier_bytes);
        dl += pack.putVar(dict.ptr + dl, e.list_bytes);
    }
    mark(&r, "dictionary", &t0);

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
