//! The deflate compressor (RFC 1951) of the `zlib` command. It gives the
//! same bytes as zlib 1.3 with a window of 32 KiB and memLevel 9, the
//! settings of Tcl, so that `zlib deflate`, `zlib compress`, `zlib gzip`,
//! `zlib stream`, and `zlib push` give the output of Tcl at each level.
//!
//! The parts follow zlib (deflate.c, deflate.h, trees.c):
//!
//! - The table of levels: level 0 copies the data in stored blocks,
//!   levels 1 to 3 take the first match (deflate_fast), and levels 4 to 9
//!   look one byte ahead for a longer match (deflate_slow). Each level has
//!   its good, lazy, nice, and chain lengths.
//! - The window holds 64 KiB: 32 KiB of history and the lookahead. A hash
//!   of the next three bytes finds the head of a chain of earlier places
//!   with the same hash. When the window is full, its upper half moves
//!   down and each place of the chains moves with it.
//! - The symbols of a block go to a buffer of 32767 symbols. A full
//!   buffer, a flush, or the end ends the block. The block is stored,
//!   static, or dynamic, whichever is shortest, with the Huffman trees of
//!   zlib: a heap with the depth as the tie break, and the lengths limited
//!   to 15 bits.
//! - A flush ends the block and adds an empty stored block. A full flush
//!   also forgets the history. A preset dictionary fills the window and
//!   the hash chains before the data.
//!
//! A `Deflate` keeps its state from call to call, so a stream gives its
//! data in parts and gets the same bytes as one call. The output has no
//! size limit: each call writes all that zlib writes with a large output
//! buffer. The header and the trailer of the zlib and gzip forms are the
//! work of the caller.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Flush = enum(u3) { none = 0, sync = 2, full = 3, finish = 4 };

const w_size: u32 = 32768;
const w_mask: u32 = w_size - 1;
const window_size: u32 = 2 * w_size;
const hash_bits = 16; // memLevel 9 + 7
const hash_size: u32 = 1 << hash_bits;
const hash_mask: u32 = hash_size - 1;
const hash_shift = (hash_bits + min_match - 1) / min_match;
const min_match = 3;
const max_match = 258;
const min_lookahead: u32 = max_match + min_match + 1;
const max_dist: u32 = w_size - min_lookahead;
const too_far = 4096;
const lit_bufsize: u32 = 1 << (9 + 6); // memLevel 9
const sym_end: u32 = (lit_bufsize - 1) * 3;
const pending_buf_size: u32 = lit_bufsize * 4;
const max_stored: u32 = 65535;

const Kind = enum { stored, fast, slow };
const Config = struct { good: u16, lazy: u16, nice: u16, chain: u16, kind: Kind };

/// zlib: deflate.c, configuration_table.
const config = [10]Config{
    .{ .good = 0, .lazy = 0, .nice = 0, .chain = 0, .kind = .stored },
    .{ .good = 4, .lazy = 4, .nice = 8, .chain = 4, .kind = .fast },
    .{ .good = 4, .lazy = 5, .nice = 16, .chain = 8, .kind = .fast },
    .{ .good = 4, .lazy = 6, .nice = 32, .chain = 32, .kind = .fast },
    .{ .good = 4, .lazy = 4, .nice = 16, .chain = 16, .kind = .slow },
    .{ .good = 8, .lazy = 16, .nice = 32, .chain = 32, .kind = .slow },
    .{ .good = 8, .lazy = 16, .nice = 128, .chain = 128, .kind = .slow },
    .{ .good = 8, .lazy = 32, .nice = 128, .chain = 256, .kind = .slow },
    .{ .good = 32, .lazy = 128, .nice = 258, .chain = 1024, .kind = .slow },
    .{ .good = 32, .lazy = 258, .nice = 258, .chain = 4096, .kind = .slow },
};

// ---- the tables of trees.c ----

const length_codes = 29;
const literals = 256;
const l_codes = literals + 1 + length_codes;
const d_codes = 30;
const bl_codes = 19;
const heap_size = 2 * l_codes + 1;
const max_bits = 15;
const max_bl_bits = 7;
const end_block = 256;
const rep_3_6 = 16;
const repz_3_10 = 17;
const repz_11_138 = 18;

const extra_lbits = [length_codes]u8{ 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0 };
const extra_dbits = [d_codes]u8{ 0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13 };
const extra_blbits = [bl_codes]u8{ 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 3, 7 };
const bl_order = [bl_codes]u8{ 16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15 };

/// One node of a tree, as the union of zlib: `fc` is the frequency while
/// the tree is built and the code after; `dl` is the parent while the
/// tree is built and the bit length after. zlib: deflate.h, ct_data.
const Node = struct { fc: u16 = 0, dl: u16 = 0 };

const Tables = struct {
    length_code: [max_match - min_match + 1]u8,
    dist_code: [512]u8,
    base_length: [length_codes]u16,
    base_dist: [d_codes]u16,
    static_ltree: [l_codes + 2]Node,
    static_dtree: [d_codes]Node,
};

fn bitReverse(code: u32, len: u32) u16 {
    var c = code;
    var res: u32 = 0;
    var n = len;
    while (true) {
        res |= c & 1;
        c >>= 1;
        res <<= 1;
        n -= 1;
        if (n == 0) break;
    }
    return @intCast(res >> 1);
}

/// The codes of a tree from its bit lengths. zlib: trees.c, gen_codes.
fn genCodes(tree: []Node, max_code: usize, bl_count: *const [max_bits + 1]u16) void {
    var next_code: [max_bits + 1]u16 = undefined;
    var code: u32 = 0;
    for (1..max_bits + 1) |bits| {
        code = (code + bl_count[bits - 1]) << 1;
        next_code[bits] = @truncate(code);
    }
    for (0..max_code + 1) |n| {
        const len = tree[n].dl;
        if (len == 0) continue;
        tree[n].fc = bitReverse(next_code[len], len);
        next_code[len] +%= 1;
    }
}

/// zlib: trees.c, tr_static_init.
const tables: Tables = blk: {
    @setEvalBranchQuota(100000);
    var t: Tables = undefined;
    var length: usize = 0;
    var code: usize = 0;
    while (code < length_codes - 1) : (code += 1) {
        t.base_length[code] = length;
        for (0..(1 << extra_lbits[code])) |_| {
            t.length_code[length] = code;
            length += 1;
        }
    }
    t.length_code[length - 1] = code;
    var dist: usize = 0;
    code = 0;
    while (code < 16) : (code += 1) {
        t.base_dist[code] = dist;
        for (0..(1 << extra_dbits[code])) |_| {
            t.dist_code[dist] = code;
            dist += 1;
        }
    }
    dist >>= 7;
    while (code < d_codes) : (code += 1) {
        t.base_dist[code] = dist << 7;
        for (0..(1 << (extra_dbits[code] - 7))) |_| {
            t.dist_code[256 + dist] = code;
            dist += 1;
        }
    }
    var bl_count: [max_bits + 1]u16 = @splat(0);
    for (0..l_codes + 2) |n| {
        const l: u16 = if (n <= 143) 8 else if (n <= 255) 9 else if (n <= 279) 7 else 8;
        t.static_ltree[n] = .{ .dl = l };
        bl_count[l] += 1;
    }
    genCodes(&t.static_ltree, l_codes + 1, &bl_count);
    for (0..d_codes) |n| t.static_dtree[n] = .{ .dl = 5, .fc = bitReverse(n, 5) };
    break :blk t;
};

fn dCode(dist: u32) u8 {
    return if (dist < 256) tables.dist_code[dist] else tables.dist_code[256 + (dist >> 7)];
}

/// The fixed facts of a tree. zlib: trees.c, static_tree_desc.
const StaticDesc = struct {
    stree: ?[]const Node,
    extra: []const u8,
    extra_base: usize,
    elems: usize,
    max_length: u32,
};

const l_desc: StaticDesc = .{ .stree = &tables.static_ltree, .extra = &extra_lbits, .extra_base = literals + 1, .elems = l_codes, .max_length = max_bits };
const d_desc: StaticDesc = .{ .stree = &tables.static_dtree, .extra = &extra_dbits, .extra_base = 0, .elems = d_codes, .max_length = max_bits };
const bl_desc: StaticDesc = .{ .stree = null, .extra = &extra_blbits, .extra_base = 0, .elems = bl_codes, .max_length = max_bl_bits };

const BlockState = enum { need_more, block_done, finish_started, finish_done };

const E = Allocator.Error;

/// The state of one compressor. zlib: deflate.h, deflate_state.
pub const Deflate = struct {
    gpa: Allocator,
    out: *std.ArrayList(u8) = undefined,
    in: []const u8 = "",
    level: u4,
    cfg: Config,
    last_flush: i32 = -2,
    finished: bool = false,
    /// The bytes of the header that the first call puts out first.
    head_len: u32 = 0,
    /// The form, for `bound`: 0 raw, 1 zlib, 2 gzip. `gz_extra` counts
    /// the name, the comment, and the CRC of a gzip header of the script.
    wrap: u2 = 0,
    gz_extra: u32 = 0,
    /// The output that zlib holds in its pending buffer, and the room
    /// left in the output buffer of the caller. The bytes go to `out` at
    /// once; these counts give the choices of zlib that depend on them.
    pending: u64 = 0,
    avail_out: u64 = 0,

    window: [window_size]u8,
    prev: [w_size]u16,
    head: [hash_size]u16,
    ins_h: u32 = 0,
    block_start: i64 = 0,
    strstart: u32 = 0,
    lookahead: u32 = 0,
    insert: u32 = 0,
    match_length: u32 = min_match - 1,
    prev_length: u32 = min_match - 1,
    match_available: bool = false,
    match_start: u32 = 0,
    prev_match: u32 = 0,

    dyn_ltree: [heap_size]Node,
    dyn_dtree: [2 * d_codes + 1]Node,
    bl_tree: [2 * bl_codes + 1]Node,
    l_max: usize = 0,
    d_max: usize = 0,
    bl_max: usize = 0,
    bl_count: [max_bits + 1]u16 = undefined,
    heap: [heap_size]u32 = undefined,
    heap_len: usize = 0,
    heap_max: usize = 0,
    depth: [heap_size]u8 = undefined,
    opt_len: u64 = 0,
    static_len: u64 = 0,

    sym_buf: [sym_end]u8,
    sym_next: u32 = 0,

    bi_buf: u16 = 0,
    bi_valid: u5 = 0,

    /// A copy with its memory from `gpa`.
    pub fn copy(d: *const Deflate, gpa: Allocator) Allocator.Error!*Deflate {
        const n = try gpa.create(Deflate);
        @memcpy(std.mem.asBytes(n), std.mem.asBytes(d));
        n.gpa = gpa;
        return n;
    }

    /// A compressor at `level`, with `dict` as the preset dictionary.
    /// zlib: deflate.c, deflateInit2_, lm_init, and deflateSetDictionary.
    pub fn create(gpa: Allocator, level: u4, dict: []const u8) E!*Deflate {
        const d = try gpa.create(Deflate);
        // Field by field: the struct is too large for a temporary on the stack.
        d.in = "";
        d.last_flush = -2;
        d.finished = false;
        d.head_len = 0;
        d.wrap = 0;
        d.gz_extra = 0;
        d.pending = 0;
        d.avail_out = 0;
        d.ins_h = 0;
        d.block_start = 0;
        d.strstart = 0;
        d.lookahead = 0;
        d.insert = 0;
        d.match_length = min_match - 1;
        d.prev_length = min_match - 1;
        d.match_available = false;
        d.match_start = 0;
        d.prev_match = 0;
        d.bi_buf = 0;
        d.bi_valid = 0;
        d.gpa = gpa;
        d.level = level;
        d.cfg = config[level];
        @memset(&d.window, 0);
        @memset(&d.prev, 0);
        @memset(&d.head, 0);
        @memset(&d.dyn_ltree, .{});
        @memset(&d.dyn_dtree, .{});
        @memset(&d.bl_tree, .{});
        d.initBlock();
        if (dict.len > 0) d.setDictionary(dict);
        return d;
    }

    pub fn destroy(d: *Deflate) void {
        d.gpa.destroy(d);
    }

    /// zlib: deflate.c, deflateSetDictionary.
    fn setDictionary(d: *Deflate, dict_in: []const u8) void {
        var dict = dict_in;
        if (dict.len >= w_size) dict = dict[dict.len - w_size ..];
        d.in = dict;
        d.fillWindow();
        while (d.lookahead >= min_match) {
            var str = d.strstart;
            var n = d.lookahead - (min_match - 1);
            while (n > 0) : (n -= 1) {
                d.updateHash(d.window[str + min_match - 1]);
                d.prev[str & w_mask] = d.head[d.ins_h];
                d.head[d.ins_h] = @intCast(str);
                str += 1;
            }
            d.strstart = str;
            d.lookahead = min_match - 1;
            d.fillWindow();
        }
        d.strstart += d.lookahead;
        d.block_start = d.strstart;
        d.insert = d.lookahead;
        d.lookahead = 0;
        d.match_length = min_match - 1;
        d.prev_length = min_match - 1;
        d.match_available = false;
        d.in = "";
    }

    /// Compresses `in` and appends the bytes to `out`, as zlib's deflate
    /// with all of `in` as input, called again while it fills the output
    /// buffer or leaves input. `buf` is the size of the output buffer of
    /// each call, or null for a buffer that never fills. The stored blocks
    /// of level 0 depend on it. `head_len` counts the header bytes that the
    /// caller wrote before the first call.
    pub fn compress(d: *Deflate, out: *std.ArrayList(u8), in: []const u8, flush: Flush, buf: ?u32) E!void {
        d.out = out;
        d.in = in;
        defer d.in = "";
        var size: u64 = buf orelse std.math.maxInt(u32) * @as(u64, 4096);
        while (true) {
            d.avail_out = size;
            try d.step(flush);
            if (d.avail_out == 0 or d.in.len > 0) {
                size = @max(size, 65535);
                continue;
            }
            return;
        }
    }

    /// The most bytes that `n` bytes of input can give. zlib: deflate.c,
    /// deflateBound, with the bound for settings other than memLevel 8.
    pub fn bound(d: *const Deflate, n: u64) u64 {
        const fixed = n + (n >> 3) + (n >> 8) + (n >> 9) + 4;
        const stored = n + (n >> 5) + (n >> 7) + (n >> 11) + 7;
        const wraplen: u64 = switch (d.wrap) {
            0 => 0,
            1 => if (d.strstart != 0) 10 else 6,
            else => 18 + d.gz_extra,
        };
        return (if (d.level > 0) fixed else stored) + wraplen;
    }

    fn rank(f: i32) i32 {
        return f * 2 - (if (f > 4) @as(i32, 9) else 0);
    }

    /// One call of zlib's deflate. zlib: deflate.c, deflate.
    fn step(d: *Deflate, flush: Flush) E!void {
        const f: i32 = @backingInt(flush);
        const old = d.last_flush;
        d.last_flush = f;
        if (d.pending != 0) {
            try d.flushPending();
            if (d.avail_out == 0) {
                d.last_flush = -1;
                return;
            }
        } else if (d.in.len == 0 and rank(f) <= rank(old) and flush != .finish) {
            // A flush with no new input after a flush of the same rank or
            // higher does nothing (Z_BUF_ERROR).
            return;
        }
        if (d.head_len > 0) {
            d.pending += d.head_len;
            d.head_len = 0;
            try d.flushPending();
            if (d.pending != 0) {
                d.last_flush = -1;
                return;
            }
        }
        if (d.in.len == 0 and d.lookahead == 0 and (flush == .none or d.finished)) return;
        const bstate = switch (d.cfg.kind) {
            .stored => try d.deflateStored(flush),
            .fast => try d.deflateFast(flush),
            .slow => try d.deflateSlow(flush),
        };
        if (bstate == .finish_started or bstate == .finish_done) d.finished = true;
        if (bstate == .need_more or bstate == .finish_started) {
            if (d.avail_out == 0) d.last_flush = -1;
            return;
        }
        if (bstate == .block_done) {
            if (flush == .sync or flush == .full) {
                try d.storedBlock(null, 0, false);
                if (flush == .full) {
                    d.clearHash();
                    if (d.lookahead == 0) {
                        d.strstart = 0;
                        d.block_start = 0;
                        d.insert = 0;
                    }
                }
            }
            try d.flushPending();
            if (d.avail_out == 0) d.last_flush = -1;
        }
    }

    /// Moves the pending bytes to the output buffer as far as it has room.
    /// zlib: deflate.c, flush_pending.
    fn flushPending(d: *Deflate) E!void {
        try d.biFlush();
        const n = @min(d.pending, d.avail_out);
        d.pending -= n;
        d.avail_out -= n;
    }

    fn clearHash(d: *Deflate) void {
        @memset(&d.head, 0);
    }

    fn updateHash(d: *Deflate, c: u8) void {
        d.ins_h = ((d.ins_h << hash_shift) ^ c) & hash_mask;
    }

    /// Puts the string at `str` on its hash chain; gives the old head.
    /// zlib: deflate.c, INSERT_STRING.
    fn insertString(d: *Deflate, str: u32) u32 {
        d.updateHash(d.window[str + min_match - 1]);
        const h = d.head[d.ins_h];
        d.prev[str & w_mask] = h;
        d.head[d.ins_h] = @intCast(str);
        return h;
    }

    /// zlib: deflate.c, slide_hash.
    fn slideHash(d: *Deflate) void {
        for (&d.head) |*p| p.* = if (p.* >= w_size) @intCast(p.* - w_size) else 0;
        for (&d.prev) |*p| p.* = if (p.* >= w_size) @intCast(p.* - w_size) else 0;
    }

    /// Takes up to `buf.len` bytes of the input. zlib: deflate.c, read_buf.
    fn readBuf(d: *Deflate, buf: []u8) u32 {
        const n = @min(buf.len, d.in.len);
        @memcpy(buf[0..n], d.in[0..n]);
        d.in = d.in[n..];
        return @intCast(n);
    }

    /// Fills the window when the lookahead is short, and slides it when
    /// it is full. zlib: deflate.c, fill_window. The window starts as
    /// zeros, which gives the bytes that zlib zeroes past the data.
    fn fillWindow(d: *Deflate) void {
        while (true) {
            var more = window_size - d.lookahead - d.strstart;
            if (d.strstart >= w_size + max_dist) {
                std.mem.copyForwards(u8, d.window[0 .. w_size - more], d.window[w_size .. 2 * w_size - more]);
                d.match_start -%= w_size;
                d.strstart -= w_size;
                d.block_start -= w_size;
                if (d.insert > d.strstart) d.insert = d.strstart;
                d.slideHash();
                more += w_size;
            }
            if (d.in.len == 0) break;
            const at = d.strstart + d.lookahead;
            d.lookahead += d.readBuf(d.window[at .. at + more]);
            if (d.lookahead + d.insert >= min_match) {
                var str = d.strstart - d.insert;
                d.ins_h = d.window[str];
                d.updateHash(d.window[str + 1]);
                while (d.insert > 0) {
                    d.updateHash(d.window[str + min_match - 1]);
                    d.prev[str & w_mask] = d.head[d.ins_h];
                    d.head[d.ins_h] = @intCast(str);
                    str += 1;
                    d.insert -= 1;
                    if (d.lookahead + d.insert < min_match) break;
                }
            }
            if (!(d.lookahead < min_lookahead and d.in.len != 0)) break;
        }
    }

    /// The length of the longest match at strstart on the chain from
    /// `cur`, longer than prev_length; sets match_start. Byte 2 of a
    /// match is not compared: the hash makes it equal. zlib: deflate.c,
    /// longest_match.
    fn longestMatch(d: *Deflate, cur_in: u32) u32 {
        var cur = cur_in;
        var chain: u32 = d.cfg.chain;
        const scan = d.strstart;
        var best: u32 = d.prev_length;
        var nice: u32 = d.cfg.nice;
        const limit: u32 = if (d.strstart > max_dist) d.strstart - max_dist else 0;
        const w = &d.window;
        var scan_end1 = w[scan + best - 1];
        var scan_end = w[scan + best];
        if (d.prev_length >= d.cfg.good) chain >>= 2;
        if (nice > d.lookahead) nice = d.lookahead;
        while (true) {
            const m = cur;
            if (w[m + best] == scan_end and w[m + best - 1] == scan_end1 and
                w[m] == w[scan] and w[m + 1] == w[scan + 1])
            {
                var len: u32 = 3;
                while (len < max_match and w[scan + len] == w[m + len]) len += 1;
                if (len > best) {
                    d.match_start = cur;
                    best = len;
                    if (len >= nice) break;
                    scan_end1 = w[scan + best - 1];
                    scan_end = w[scan + best];
                }
            }
            cur = d.prev[cur & w_mask];
            if (cur <= limit) break;
            chain -= 1;
            if (chain == 0) break;
        }
        return if (best <= d.lookahead) best else d.lookahead;
    }

    fn flushBlockOnly(d: *Deflate, last: bool) E!void {
        const buf: ?[]const u8 = if (d.block_start >= 0) d.window[@intCast(d.block_start)..] else null;
        try d.flushBlock(buf, @intCast(@as(i64, d.strstart) - d.block_start), last);
        d.block_start = d.strstart;
        try d.flushPending();
    }

    fn tallyLit(d: *Deflate, c: u8) bool {
        d.sym_buf[d.sym_next] = 0;
        d.sym_buf[d.sym_next + 1] = 0;
        d.sym_buf[d.sym_next + 2] = c;
        d.sym_next += 3;
        d.dyn_ltree[c].fc +%= 1;
        return d.sym_next == sym_end;
    }

    fn tallyDist(d: *Deflate, dist: u32, len: u32) bool {
        d.sym_buf[d.sym_next] = @truncate(dist);
        d.sym_buf[d.sym_next + 1] = @truncate(dist >> 8);
        d.sym_buf[d.sym_next + 2] = @intCast(len);
        d.sym_next += 3;
        d.dyn_ltree[@as(usize, tables.length_code[len]) + literals + 1].fc +%= 1;
        d.dyn_dtree[dCode(dist - 1)].fc +%= 1;
        return d.sym_next == sym_end;
    }

    /// Level 0: stored blocks, as large as the input gives, at least
    /// 32 KiB unless a flush ends them. zlib: deflate.c, deflate_stored,
    /// with the output buffer of the caller.
    fn deflateStored(d: *Deflate, flush: Flush) E!BlockState {
        var min_block: u32 = @min(pending_buf_size - 5, w_size);
        var last = false;
        const used0 = d.in.len;
        while (true) {
            var len: u32 = max_stored;
            const head: u64 = (@as(u32, d.bi_valid) + 42) >> 3;
            if (d.avail_out < head) break;
            const room = d.avail_out - head;
            var left: u32 = @intCast(@as(i64, d.strstart) - d.block_start);
            const avail: u64 = d.in.len;
            if (len > left + avail) len = @intCast(left + avail);
            if (len > room) len = @intCast(room);
            if (len < min_block and ((len == 0 and flush != .finish) or flush == .none or len != left + avail)) break;
            last = flush == .finish and len == left + avail;
            try d.storedBlock(null, 0, last);
            const o = d.out.items;
            o[o.len - 4] = @truncate(len);
            o[o.len - 3] = @truncate(len >> 8);
            o[o.len - 2] = @truncate(~len);
            o[o.len - 1] = @truncate(~len >> 8);
            try d.flushPending();
            // The data goes to the output buffer, past the pending buffer.
            if (left > 0) {
                if (left > len) left = len;
                const bs: usize = @intCast(d.block_start);
                try d.out.appendSlice(d.gpa, d.window[bs .. bs + left]);
                d.avail_out -= left;
                d.block_start += left;
                len -= left;
            }
            if (len > 0) {
                try d.out.appendSlice(d.gpa, d.in[0..len]);
                d.avail_out -= len;
                d.in = d.in[len..];
            }
            if (last) break;
        }
        const used: u32 = @intCast(used0 - d.in.len);
        if (used > 0) {
            // The input before d.in is the data just copied.
            const src_end = d.in.ptr;
            if (used >= w_size) {
                @memcpy(d.window[0..w_size], (src_end - w_size)[0..w_size]);
                d.strstart = w_size;
                d.insert = d.strstart;
            } else {
                if (window_size - d.strstart <= used) {
                    d.strstart -= w_size;
                    @memcpy(d.window[0..d.strstart], d.window[w_size .. w_size + d.strstart]);
                    if (d.insert > d.strstart) d.insert = d.strstart;
                }
                @memcpy(d.window[d.strstart .. d.strstart + used], (src_end - used)[0..used]);
                d.strstart += used;
                d.insert += @min(used, w_size - d.insert);
            }
            d.block_start = d.strstart;
        }
        if (last) return .finish_done;
        if (flush != .none and flush != .finish and d.in.len == 0 and d.strstart == d.block_start) return .block_done;
        var have: u32 = window_size - d.strstart;
        if (d.in.len > have and d.block_start >= w_size) {
            d.block_start -= w_size;
            d.strstart -= w_size;
            @memcpy(d.window[0..d.strstart], d.window[w_size .. w_size + d.strstart]);
            have += w_size;
            if (d.insert > d.strstart) d.insert = d.strstart;
        }
        if (have > d.in.len) have = @intCast(d.in.len);
        if (have > 0) {
            _ = d.readBuf(d.window[d.strstart .. d.strstart + have]);
            d.strstart += have;
            d.insert += @min(have, w_size - d.insert);
        }
        have = (@as(u32, d.bi_valid) + 42) >> 3;
        have = @min(pending_buf_size - have, max_stored);
        min_block = @min(have, w_size);
        const left: u32 = @intCast(@as(i64, d.strstart) - d.block_start);
        if (left >= min_block or ((left > 0 or flush == .finish) and flush != .none and d.in.len == 0 and left <= have)) {
            const len = @min(left, have);
            last = flush == .finish and d.in.len == 0 and len == left;
            const bs: usize = @intCast(d.block_start);
            try d.storedBlock(d.window[bs .. bs + len], len, last);
            d.block_start += len;
            try d.flushPending();
        }
        return if (last) .finish_started else .need_more;
    }

    /// Levels 1 to 3: take each match at once; put the strings of a
    /// match on the chains only when it is short. zlib: deflate.c,
    /// deflate_fast.
    fn deflateFast(d: *Deflate, flush: Flush) E!BlockState {
        while (true) {
            if (d.lookahead < min_lookahead) {
                d.fillWindow();
                if (d.lookahead < min_lookahead and flush == .none) return .need_more;
                if (d.lookahead == 0) break;
            }
            var hash_head: u32 = 0;
            if (d.lookahead >= min_match) hash_head = d.insertString(d.strstart);
            if (hash_head != 0 and d.strstart - hash_head <= max_dist) {
                d.match_length = d.longestMatch(hash_head);
            }
            var bflush: bool = undefined;
            if (d.match_length >= min_match) {
                bflush = d.tallyDist(d.strstart - d.match_start, d.match_length - min_match);
                d.lookahead -= d.match_length;
                if (d.match_length <= d.cfg.lazy and d.lookahead >= min_match) {
                    d.match_length -= 1;
                    while (true) {
                        d.strstart += 1;
                        _ = d.insertString(d.strstart);
                        d.match_length -= 1;
                        if (d.match_length == 0) break;
                    }
                    d.strstart += 1;
                } else {
                    d.strstart += d.match_length;
                    d.match_length = 0;
                    d.ins_h = d.window[d.strstart];
                    d.updateHash(d.window[d.strstart + 1]);
                }
            } else {
                bflush = d.tallyLit(d.window[d.strstart]);
                d.lookahead -= 1;
                d.strstart += 1;
            }
            if (bflush) {
                try d.flushBlockOnly(false);
                if (d.avail_out == 0) return .need_more;
            }
        }
        return d.endBlocks(flush);
    }

    /// Levels 4 to 9: keep a match while the next place may give a longer
    /// one. zlib: deflate.c, deflate_slow.
    fn deflateSlow(d: *Deflate, flush: Flush) E!BlockState {
        while (true) {
            if (d.lookahead < min_lookahead) {
                d.fillWindow();
                if (d.lookahead < min_lookahead and flush == .none) return .need_more;
                if (d.lookahead == 0) break;
            }
            var hash_head: u32 = 0;
            if (d.lookahead >= min_match) hash_head = d.insertString(d.strstart);
            d.prev_length = d.match_length;
            d.prev_match = d.match_start;
            d.match_length = min_match - 1;
            if (hash_head != 0 and d.prev_length < d.cfg.lazy and d.strstart - hash_head <= max_dist) {
                d.match_length = d.longestMatch(hash_head);
                if (d.match_length <= 5 and d.match_length == min_match and d.strstart -% d.match_start > too_far)
                    d.match_length = min_match - 1;
            }
            if (d.prev_length >= min_match and d.match_length <= d.prev_length) {
                const max_insert = d.strstart + d.lookahead - min_match;
                const bflush = d.tallyDist(d.strstart - 1 - d.prev_match, d.prev_length - min_match);
                d.lookahead -= d.prev_length - 1;
                d.prev_length -= 2;
                while (true) {
                    d.strstart += 1;
                    if (d.strstart <= max_insert) _ = d.insertString(d.strstart);
                    d.prev_length -= 1;
                    if (d.prev_length == 0) break;
                }
                d.match_available = false;
                d.match_length = min_match - 1;
                d.strstart += 1;
                if (bflush) {
                    try d.flushBlockOnly(false);
                    if (d.avail_out == 0) return .need_more;
                }
            } else if (d.match_available) {
                if (d.tallyLit(d.window[d.strstart - 1])) try d.flushBlockOnly(false);
                d.strstart += 1;
                d.lookahead -= 1;
                if (d.avail_out == 0) return .need_more;
            } else {
                d.match_available = true;
                d.strstart += 1;
                d.lookahead -= 1;
            }
        }
        if (d.match_available) {
            _ = d.tallyLit(d.window[d.strstart - 1]);
            d.match_available = false;
        }
        return d.endBlocks(flush);
    }

    /// The end of deflate_fast and deflate_slow when the input is used up.
    fn endBlocks(d: *Deflate, flush: Flush) E!BlockState {
        d.insert = if (d.strstart < min_match - 1) d.strstart else min_match - 1;
        if (flush == .finish) {
            try d.flushBlockOnly(true);
            return if (d.avail_out == 0) .finish_started else .finish_done;
        }
        if (d.sym_next != 0) {
            try d.flushBlockOnly(false);
            if (d.avail_out == 0) return .need_more;
        }
        return .block_done;
    }

    // ---- the bits and blocks of trees.c ----

    fn putByte(d: *Deflate, c: u8) E!void {
        try d.out.append(d.gpa, c);
        d.pending += 1;
    }

    fn putShort(d: *Deflate, w: u16) E!void {
        try d.out.appendSlice(d.gpa, &.{ @truncate(w), @truncate(w >> 8) });
        d.pending += 2;
    }

    /// zlib: trees.c, send_bits.
    fn sendBits(d: *Deflate, value: u32, length: u5) E!void {
        const v: u16 = @truncate(value);
        if (@as(u32, d.bi_valid) > 16 - @as(u32, length)) {
            d.bi_buf |= @truncate(@as(u32, v) << d.bi_valid);
            try d.putShort(d.bi_buf);
            d.bi_buf = @truncate(@as(u32, v) >> @intCast(16 - @as(u32, d.bi_valid)));
            d.bi_valid = @intCast(@as(u32, d.bi_valid) + length - 16);
        } else {
            d.bi_buf |= @truncate(@as(u32, v) << d.bi_valid);
            d.bi_valid += length;
        }
    }

    fn sendCode(d: *Deflate, c: usize, tree: []const Node) E!void {
        try d.sendBits(tree[c].fc, @intCast(tree[c].dl));
    }

    /// zlib: trees.c, bi_flush.
    fn biFlush(d: *Deflate) E!void {
        if (d.bi_valid == 16) {
            try d.putShort(d.bi_buf);
            d.bi_buf = 0;
            d.bi_valid = 0;
        } else if (d.bi_valid >= 8) {
            try d.putByte(@truncate(d.bi_buf));
            d.bi_buf >>= 8;
            d.bi_valid -= 8;
        }
    }

    /// zlib: trees.c, bi_windup.
    fn biWindup(d: *Deflate) E!void {
        if (d.bi_valid > 8) {
            try d.putShort(d.bi_buf);
        } else if (d.bi_valid > 0) {
            try d.putByte(@truncate(d.bi_buf));
        }
        d.bi_buf = 0;
        d.bi_valid = 0;
    }

    /// zlib: trees.c, init_block.
    fn initBlock(d: *Deflate) void {
        for (d.dyn_ltree[0..l_codes]) |*n| n.fc = 0;
        for (d.dyn_dtree[0..d_codes]) |*n| n.fc = 0;
        for (d.bl_tree[0..bl_codes]) |*n| n.fc = 0;
        d.dyn_ltree[end_block].fc = 1;
        d.opt_len = 0;
        d.static_len = 0;
        d.sym_next = 0;
    }

    /// zlib: trees.c, _tr_stored_block.
    fn storedBlock(d: *Deflate, buf: ?[]const u8, len: u32, last: bool) E!void {
        try d.sendBits(@intFromBool(last), 3);
        try d.biWindup();
        try d.putShort(@truncate(len));
        try d.putShort(@truncate(~len));
        if (len > 0) try d.out.appendSlice(d.gpa, buf.?[0..len]);
        d.pending += len;
    }

    fn smaller(d: *const Deflate, tree: []const Node, n: u32, m: u32) bool {
        return tree[n].fc < tree[m].fc or (tree[n].fc == tree[m].fc and d.depth[n] <= d.depth[m]);
    }

    /// zlib: trees.c, pqdownheap.
    fn pqDownHeap(d: *Deflate, tree: []const Node, k_in: usize) void {
        var k = k_in;
        const v = d.heap[k];
        var j = k << 1;
        while (j <= d.heap_len) {
            if (j < d.heap_len and d.smaller(tree, d.heap[j + 1], d.heap[j])) j += 1;
            if (d.smaller(tree, v, d.heap[j])) break;
            d.heap[k] = d.heap[j];
            k = j;
            j <<= 1;
        }
        d.heap[k] = v;
    }

    /// The bit lengths of a built tree, at most `max_length`, and the
    /// lengths of the block with it and with the static tree. zlib:
    /// trees.c, gen_bitlen.
    fn genBitlen(d: *Deflate, tree: []Node, max_code: usize, sd: *const StaticDesc) void {
        var overflow: i32 = 0;
        @memset(&d.bl_count, 0);
        tree[d.heap[d.heap_max]].dl = 0;
        var h = d.heap_max + 1;
        while (h < heap_size) : (h += 1) {
            const n = d.heap[h];
            var bits: u32 = tree[tree[n].dl].dl + 1;
            if (bits > sd.max_length) {
                bits = sd.max_length;
                overflow += 1;
            }
            tree[n].dl = @intCast(bits);
            if (n > max_code) continue;
            d.bl_count[bits] += 1;
            var xbits: u32 = 0;
            if (n >= sd.extra_base) xbits = sd.extra[n - sd.extra_base];
            const f: u64 = tree[n].fc;
            d.opt_len +%= f * (bits + xbits);
            if (sd.stree) |st| d.static_len +%= f * (st[n].dl + xbits);
        }
        if (overflow == 0) return;
        while (true) {
            var bits = sd.max_length - 1;
            while (d.bl_count[bits] == 0) bits -= 1;
            d.bl_count[bits] -= 1;
            d.bl_count[bits + 1] += 2;
            d.bl_count[sd.max_length] -= 1;
            overflow -= 2;
            if (overflow <= 0) break;
        }
        var bits = sd.max_length;
        while (bits != 0) : (bits -= 1) {
            var n: u32 = d.bl_count[bits];
            while (n != 0) {
                h -= 1;
                const m = d.heap[h];
                if (m > max_code) continue;
                if (tree[m].dl != bits) {
                    d.opt_len +%= (@as(u64, bits) -% tree[m].dl) *% tree[m].fc;
                    tree[m].dl = @intCast(bits);
                }
                n -= 1;
            }
        }
    }

    /// Builds the Huffman tree of the frequencies and gives its largest
    /// code in use. zlib: trees.c, build_tree.
    fn buildTree(d: *Deflate, tree: []Node, sd: *const StaticDesc) usize {
        const elems = sd.elems;
        var max_code: i32 = -1;
        d.heap_len = 0;
        d.heap_max = heap_size;
        for (0..elems) |n| {
            if (tree[n].fc != 0) {
                d.heap_len += 1;
                d.heap[d.heap_len] = @intCast(n);
                max_code = @intCast(n);
                d.depth[n] = 0;
            } else tree[n].dl = 0;
        }
        while (d.heap_len < 2) {
            const node: u32 = if (max_code < 2) blk: {
                max_code += 1;
                break :blk @intCast(max_code);
            } else 0;
            d.heap_len += 1;
            d.heap[d.heap_len] = node;
            tree[node].fc = 1;
            d.depth[node] = 0;
            d.opt_len -%= 1;
            if (sd.stree) |st| d.static_len -%= st[node].dl;
        }
        const mc: usize = @intCast(max_code);
        var n = d.heap_len / 2;
        while (n >= 1) : (n -= 1) d.pqDownHeap(tree, n);
        var node: u32 = @intCast(elems);
        while (true) {
            const a = d.heap[1];
            d.heap[1] = d.heap[d.heap_len];
            d.heap_len -= 1;
            d.pqDownHeap(tree, 1);
            const b = d.heap[1];
            d.heap_max -= 1;
            d.heap[d.heap_max] = a;
            d.heap_max -= 1;
            d.heap[d.heap_max] = b;
            tree[node].fc = tree[a].fc +% tree[b].fc;
            d.depth[node] = @max(d.depth[a], d.depth[b]) + 1;
            tree[a].dl = @intCast(node);
            tree[b].dl = @intCast(node);
            d.heap[1] = node;
            node += 1;
            d.pqDownHeap(tree, 1);
            if (d.heap_len < 2) break;
        }
        d.heap_max -= 1;
        d.heap[d.heap_max] = d.heap[1];
        d.genBitlen(tree, mc, sd);
        genCodes(tree, mc, &d.bl_count);
        return mc;
    }

    /// Counts the codes that send the bit lengths of a tree, with the
    /// codes of repeats. zlib: trees.c, scan_tree.
    fn scanTree(d: *Deflate, tree: []Node, max_code: usize) void {
        var prevlen: i32 = -1;
        var nextlen: u16 = tree[0].dl;
        var count: u32 = 0;
        var max_count: u32 = 7;
        var min_count: u32 = 4;
        if (nextlen == 0) {
            max_count = 138;
            min_count = 3;
        }
        tree[max_code + 1].dl = 0xffff;
        for (0..max_code + 1) |n| {
            const curlen = nextlen;
            nextlen = tree[n + 1].dl;
            count += 1;
            if (count < max_count and curlen == nextlen) continue;
            if (count < min_count) {
                d.bl_tree[curlen].fc +%= @intCast(count);
            } else if (curlen != 0) {
                if (curlen != prevlen) d.bl_tree[curlen].fc +%= 1;
                d.bl_tree[rep_3_6].fc +%= 1;
            } else if (count <= 10) {
                d.bl_tree[repz_3_10].fc +%= 1;
            } else {
                d.bl_tree[repz_11_138].fc +%= 1;
            }
            count = 0;
            prevlen = curlen;
            if (nextlen == 0) {
                max_count = 138;
                min_count = 3;
            } else if (curlen == nextlen) {
                max_count = 6;
                min_count = 3;
            } else {
                max_count = 7;
                min_count = 4;
            }
        }
    }

    /// Sends the bit lengths of a tree with the codes of the tree of bit
    /// lengths. zlib: trees.c, send_tree.
    fn sendTree(d: *Deflate, tree: []const Node, max_code: usize) E!void {
        var prevlen: i32 = -1;
        var nextlen: u16 = tree[0].dl;
        var count: u32 = 0;
        var max_count: u32 = 7;
        var min_count: u32 = 4;
        if (nextlen == 0) {
            max_count = 138;
            min_count = 3;
        }
        for (0..max_code + 1) |n| {
            const curlen = nextlen;
            nextlen = tree[n + 1].dl;
            count += 1;
            if (count < max_count and curlen == nextlen) continue;
            if (count < min_count) {
                while (count > 0) : (count -= 1) try d.sendCode(curlen, &d.bl_tree);
            } else if (curlen != 0) {
                if (curlen != prevlen) {
                    try d.sendCode(curlen, &d.bl_tree);
                    count -= 1;
                }
                try d.sendCode(rep_3_6, &d.bl_tree);
                try d.sendBits(count - 3, 2);
            } else if (count <= 10) {
                try d.sendCode(repz_3_10, &d.bl_tree);
                try d.sendBits(count - 3, 3);
            } else {
                try d.sendCode(repz_11_138, &d.bl_tree);
                try d.sendBits(count - 11, 7);
            }
            count = 0;
            prevlen = curlen;
            if (nextlen == 0) {
                max_count = 138;
                min_count = 3;
            } else if (curlen == nextlen) {
                max_count = 6;
                min_count = 3;
            } else {
                max_count = 7;
                min_count = 4;
            }
        }
    }

    /// zlib: trees.c, build_bl_tree.
    fn buildBlTree(d: *Deflate) usize {
        d.scanTree(&d.dyn_ltree, d.l_max);
        d.scanTree(&d.dyn_dtree, d.d_max);
        d.bl_max = d.buildTree(&d.bl_tree, &bl_desc);
        var max_blindex: usize = bl_codes - 1;
        while (max_blindex >= 3) : (max_blindex -= 1) {
            if (d.bl_tree[bl_order[max_blindex]].dl != 0) break;
        }
        d.opt_len +%= 3 * (@as(u64, max_blindex) + 1) + 5 + 5 + 4;
        return max_blindex;
    }

    /// zlib: trees.c, compress_block.
    fn compressBlock(d: *Deflate, ltree: []const Node, dtree: []const Node) E!void {
        var sx: u32 = 0;
        while (sx < d.sym_next) {
            var dist: u32 = d.sym_buf[sx] | @as(u32, d.sym_buf[sx + 1]) << 8;
            var lc: u32 = d.sym_buf[sx + 2];
            sx += 3;
            if (dist == 0) {
                try d.sendCode(lc, ltree);
            } else {
                var code: u32 = tables.length_code[lc];
                try d.sendCode(@as(usize, code) + literals + 1, ltree);
                var extra: u5 = @intCast(extra_lbits[code]);
                if (extra != 0) {
                    lc -= tables.base_length[code];
                    try d.sendBits(lc, extra);
                }
                dist -= 1;
                code = dCode(dist);
                try d.sendCode(code, dtree);
                extra = @intCast(extra_dbits[code]);
                if (extra != 0) {
                    dist -= tables.base_dist[code];
                    try d.sendBits(dist, extra);
                }
            }
        }
        try d.sendCode(end_block, ltree);
    }

    /// Ends the block: stored, static, or dynamic, whichever is shortest.
    /// `buf` is null when the data of the block left the window. zlib:
    /// trees.c, _tr_flush_block.
    fn flushBlock(d: *Deflate, buf: ?[]const u8, stored_len: u32, last: bool) E!void {
        var opt_lenb: u64 = undefined;
        var static_lenb: u64 = undefined;
        var max_blindex: usize = 0;
        if (d.level > 0) {
            d.l_max = d.buildTree(&d.dyn_ltree, &l_desc);
            d.d_max = d.buildTree(&d.dyn_dtree, &d_desc);
            max_blindex = d.buildBlTree();
            opt_lenb = (d.opt_len +% 3 +% 7) >> 3;
            static_lenb = (d.static_len +% 3 +% 7) >> 3;
            if (static_lenb <= opt_lenb) opt_lenb = static_lenb;
        } else {
            opt_lenb = @as(u64, stored_len) + 5;
            static_lenb = opt_lenb;
        }
        if (@as(u64, stored_len) + 4 <= opt_lenb and buf != null) {
            try d.storedBlock(buf, stored_len, last);
        } else if (static_lenb == opt_lenb) {
            try d.sendBits((1 << 1) + @as(u32, @intFromBool(last)), 3);
            try d.compressBlock(&tables.static_ltree, &tables.static_dtree);
        } else {
            try d.sendBits((2 << 1) + @as(u32, @intFromBool(last)), 3);
            try d.sendAllTrees(d.l_max + 1, d.d_max + 1, max_blindex + 1);
            try d.compressBlock(&d.dyn_ltree, &d.dyn_dtree);
        }
        d.initBlock();
        if (last) try d.biWindup();
    }

    /// zlib: trees.c, send_all_trees.
    fn sendAllTrees(d: *Deflate, lcodes: usize, dcodes: usize, blcodes: usize) E!void {
        try d.sendBits(@intCast(lcodes - 257), 5);
        try d.sendBits(@intCast(dcodes - 1), 5);
        try d.sendBits(@intCast(blcodes - 4), 4);
        for (0..blcodes) |r| try d.sendBits(d.bl_tree[bl_order[r]].dl, 3);
        try d.sendTree(&d.dyn_ltree, lcodes - 1);
        try d.sendTree(&d.dyn_dtree, dcodes - 1);
    }
};
