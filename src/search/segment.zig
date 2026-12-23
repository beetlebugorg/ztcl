//! The segment writer of ztcl::search: an index of a set of documents
//! in one immutable byte string, in the format of the prototype
//! (docs/dev/search-design.md, "The segment file").
//!
//! The build:
//!
//! 1. Each document gives its terms (words.zig). A hash map gives each
//!    new term an id, and the postings of a term are its documents in
//!    order, each with the count of the term (tf, at most 255).
//! 2. Each posting gets a BM25 impact of 8 bits: the tf part of BM25 with
//!    the length of the document, over k1 + 1. A query multiplies the
//!    impact by the idf of the term, so the file needs no document
//!    lengths.
//! 3. The terms go in the order of their bytes. A term with at most
//!    `inline_max` postings keeps them in the dictionary. Each other term
//!    has its list in the postings region, in blocks of 128 postings:
//!    the gaps of the documents and the impacts, bit packed, after a
//!    skip table of 12 bytes for each block (the last document, the end
//!    of the block, the largest impact, the two widths, the count). A
//!    term with more than `tier_n` postings has a tier first: the
//!    `tier_n` largest impacts, ties to the lower document, so a client
//!    can stop early.
//! 4. The dictionary has blocks of about `dict_target` bytes of front
//!    coded terms. The head has the counts, the offsets of the regions,
//!    the offset of each block, and its first term. The titles region has
//!    64 bytes for each document. A footer of 32 bytes ends the file.
//!
//! The same documents give the same bytes on each build and each host.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const pack = @import("pack.zig");
const words = @import("words.zig");

pub const block_n = 128;
pub const tier_n = 256;
pub const inline_max = 2;
pub const title_w = 64;
pub const k1: f32 = 1.2;
pub const bm25_b: f32 = 0.75;
pub const footer_magic = "ZTSRCH01";
pub const head_magic: u32 = 0x4448535A; // "ZSHD"
pub const version: u32 = 1;
pub const default_block = 16 << 10;

pub const Doc = struct { title: []const u8, text: []const u8 };

const Posting = struct { doc: u32, tf: u32 };

const Term = struct {
    text: []const u8,
    posts: std.ArrayList(Posting) = .empty,
};

pub fn impact(tf: u32, dl: u32, avgdl: f32) u8 {
    const t: f32 = @floatFromInt(tf);
    const norm = k1 * (1 - bm25_b + bm25_b * @as(f32, @floatFromInt(dl)) / avgdl);
    const q = t / (t + norm);
    return @intFromFloat(@max(1, @ceil(q * 255)));
}

/// The largest size of the encoding of a list of n postings.
fn listCap(n: usize) usize {
    const nb = (n + block_n - 1) / block_n;
    return nb * 12 + n * 8 + 16;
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

/// Appends a list to `out`.
fn appendList(a: std.mem.Allocator, out: *std.ArrayList(u8), docs: []const u32, imps: []const u8) !usize {
    try out.ensureUnusedCapacity(a, listCap(docs.len));
    const n = encList(docs, imps, out.items.ptr + out.items.len);
    out.items.len += n;
    return n;
}

fn put32(a: std.mem.Allocator, out: *std.ArrayList(u8), v: u32) !void {
    var b: [4]u8 = undefined;
    std.mem.writeInt(u32, &b, v, .little);
    try out.appendSlice(a, &b);
}

fn put64(a: std.mem.Allocator, out: *std.ArrayList(u8), v: u64) !void {
    var b: [8]u8 = undefined;
    std.mem.writeInt(u64, &b, v, .little);
    try out.appendSlice(a, &b);
}

fn putVar(a: std.mem.Allocator, out: *std.ArrayList(u8), v: u64) !void {
    var b: [10]u8 = undefined;
    try out.appendSlice(a, b[0..pack.putVar(&b, v)]);
}

fn termLess(terms: []const Term, x: u32, y: u32) bool {
    return std.mem.order(u8, terms[x].text, terms[y].text) == .lt;
}

/// The longest start of `s` of at most `n` bytes that ends at a UTF-8
/// boundary.
fn cut(s: []const u8, n: usize) []const u8 {
    if (s.len <= n) return s;
    var e = n;
    while (e > 0 and s[e] & 0xC0 == 0x80) e -= 1;
    return s[0..e];
}

/// Builds the segment of `docs`. `dict_target` is the size of a block of
/// the dictionary. The caller owns the bytes. `a` may be an arena: the
/// work memory is not freed one piece at a time.
pub fn build(a: std.mem.Allocator, docs: []const Doc, dict_target: usize) ![]u8 {
    if (docs.len > std.math.maxInt(u32) - 1) return error.TooManyDocuments;
    const ndocs: u32 = @intCast(docs.len);

    // 1. The postings of each term, and the length of each document.
    var ids: std.StringHashMapUnmanaged(u32) = .empty;
    var terms: std.ArrayList(Term) = .empty;
    const doclen = try a.alloc(u32, docs.len);
    var total: u64 = 0;
    for (docs, 0..) |d, di| {
        const doc: u32 = @intCast(di);
        var n: u32 = 0;
        var it: words.Iter = .{ .s = d.text };
        while (it.next()) |w| {
            n +|= 1;
            // getOrPut: a map of this call, which goes away with the error.
            const g = try ids.getOrPut(a, w);
            if (!g.found_existing) {
                g.key_ptr.* = try a.dupe(u8, w);
                g.value_ptr.* = @intCast(terms.items.len);
                try terms.append(a, .{ .text = g.key_ptr.* });
            }
            const t = &terms.items[g.value_ptr.*];
            const last = if (t.posts.items.len > 0) &t.posts.items[t.posts.items.len - 1] else null;
            if (last != null and last.?.doc == doc) {
                last.?.tf = @min(last.?.tf + 1, 255);
            } else try t.posts.append(a, .{ .doc = doc, .tf = 1 });
        }
        doclen[di] = n;
        total += n;
    }
    const nt: u32 = @intCast(terms.items.len);
    const avgdl: f32 = @as(f32, @floatFromInt(total)) / @as(f32, @floatFromInt(@max(ndocs, 1)));

    // 2. The terms in the order of their bytes.
    const order = try a.alloc(u32, nt);
    for (order, 0..) |*o, i| o.* = @intCast(i);
    std.sort.pdq(u32, order, @as([]const Term, terms.items), termLess);

    // 3. The postings region: the tier and the list of each term with
    // more than inline_max postings.
    var out: std.ArrayList(u8) = .empty;
    const Enc = struct { off: u64 = 0, tier_bytes: u64 = 0, list_bytes: u64 = 0, maxi: u8 = 0, thr: u8 = 0 };
    const enc = try a.alloc(Enc, nt);
    var dbuf: std.ArrayList(u32) = .empty;
    var ibuf: std.ArrayList(u8) = .empty;
    var sel_docs: [tier_n]u32 = undefined;
    var sel_imps: [tier_n]u8 = undefined;
    for (order) |t| {
        const posts = terms.items[t].posts.items;
        dbuf.clearRetainingCapacity();
        ibuf.clearRetainingCapacity();
        for (posts) |p| {
            try dbuf.append(a, p.doc);
            try ibuf.append(a, impact(p.tf, doclen[p.doc], avgdl));
        }
        if (posts.len <= inline_max) continue;
        var e = Enc{ .off = out.items.len };
        for (ibuf.items) |y| e.maxi = @max(e.maxi, y);
        if (posts.len > tier_n) {
            var hist: [256]u32 = @splat(0);
            for (ibuf.items) |y| hist[y] += 1;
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
            for (dbuf.items, ibuf.items) |x, y| {
                if (y > e.thr or (y == e.thr and take_eq > 0)) {
                    if (y == e.thr) take_eq -= 1;
                    sel_docs[m] = x;
                    sel_imps[m] = y;
                    m += 1;
                }
            }
            e.tier_bytes = try appendList(a, &out, sel_docs[0..m], sel_imps[0..m]);
        }
        e.list_bytes = try appendList(a, &out, dbuf.items, ibuf.items);
        enc[t] = e;
    }

    // 4. The dictionary, in blocks of front coded terms.
    const dict_off = out.items.len;
    var block_offs: std.ArrayList(u32) = .empty;
    var firsts: std.ArrayList(u8) = .empty;
    var prev: []const u8 = "";
    var block_start: usize = dict_off;
    for (order, 0..) |t, k| {
        const term = terms.items[t].text;
        if (k == 0 or out.items.len - block_start >= dict_target) {
            block_start = out.items.len;
            try block_offs.append(a, @intCast(out.items.len - dict_off));
            try firsts.append(a, @intCast(term.len));
            try firsts.appendSlice(a, term);
            prev = "";
        }
        var shared: usize = 0;
        while (shared < @min(prev.len, term.len) and prev[shared] == term[shared]) shared += 1;
        try out.append(a, @intCast(shared));
        try out.append(a, @intCast(term.len - shared));
        try out.appendSlice(a, term[shared..]);
        prev = term;
        const posts = terms.items[t].posts.items;
        try putVar(a, &out, posts.len);
        if (posts.len <= inline_max) {
            for (posts) |p| {
                try putVar(a, &out, p.doc);
                try out.append(a, impact(p.tf, doclen[p.doc], avgdl));
            }
            continue;
        }
        const e = enc[t];
        try out.append(a, e.maxi);
        try out.append(a, e.thr);
        try putVar(a, &out, e.off);
        try putVar(a, &out, e.tier_bytes);
        try putVar(a, &out, e.list_bytes);
    }
    const dict_len = out.items.len - dict_off;
    if (dict_len > std.math.maxInt(u32)) return error.TooLarge;

    // 5. The titles, the head, and the footer.
    const title_off = out.items.len;
    for (docs) |d| {
        const t = cut(d.title, title_w);
        try out.appendSlice(a, t);
        try out.appendNTimes(a, 0, title_w - t.len);
    }
    const head_off = out.items.len;
    try put32(a, &out, head_magic);
    try put32(a, &out, version);
    try put32(a, &out, ndocs);
    try put32(a, &out, nt);
    try put32(a, &out, @bitCast(avgdl));
    try put32(a, &out, @intCast(block_offs.items.len));
    try put64(a, &out, 0);
    try put64(a, &out, dict_off);
    try put64(a, &out, title_off);
    try put32(a, &out, title_w);
    try put32(a, &out, @intCast(dict_len));
    for (block_offs.items) |o| try put32(a, &out, o);
    try out.appendSlice(a, firsts.items);
    const head_len = out.items.len - head_off;
    try put64(a, &out, head_off);
    try put64(a, &out, head_len);
    try put32(a, &out, version);
    try put32(a, &out, 0);
    try out.appendSlice(a, footer_magic);
    return out.toOwnedSlice(a);
}
