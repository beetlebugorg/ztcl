//! The bench of the search prototype.
//!
//!   zig build search-bench -- gen FILE MB article|caption SEED
//!   zig build search-bench -- tok FILE [THREADS]
//!   zig build search-bench -- index FILE OUT VOCAB SEED QUERIES [DICT_BLOCK]
//!   zig build search-bench -- sqlpages DB TABLE COLUMN
//!
//! gen writes a synthetic corpus (corpus.zig) with 64 bytes of zero at the
//! end. tok maps the file and tokenizes it, the best of 3 runs, and prints
//! the GB/s of one core (CPU time of the thread). With THREADS > 1, each
//! thread tokenizes the whole file and the bench prints the total GB/s of
//! the wall clock.
//!
//! index tokenizes FILE into the postings builder, writes the segment to
//! OUT, and prints the CPU time of each phase and the peak memory. Then it
//! maps OUT and runs QUERIES random queries of 1 to 3 terms of the
//! vocabulary of gen (VOCAB words, SEED), with no cache and with a cache
//! for the session, and prints the bytes and the round trips.
//!
//! sqlpages reads the column COLUMN of each row of TABLE with the page
//! reader of sqlite_pages.zig: once alone, and once with a copy of each
//! value into one text with a separator after each row, then the
//! tokenizer on that text.
//!
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const buf = @import("buf.zig");
const corpus = @import("corpus.zig");
const tokenize = @import("tokenize.zig");
const seg = @import("segment.zig");
const query = @import("query.zig");
const sqlp = @import("sqlite_pages.zig");

const Count = struct {
    n: u64 = 0,
    x: u64 = 0,
    bytes: u64 = 0,
    pub inline fn add(c: *Count, h: u64, doc: u32, pos: usize, len: u32) void {
        _ = pos;
        c.n += 1;
        c.x ^= h +% doc;
        c.bytes += len;
    }
};

fn gbs(bytes: usize, ns: u64) f64 {
    return @as(f64, @floatFromInt(bytes)) / @as(f64, @floatFromInt(@max(ns, 1)));
}

fn text(path: [:0]const u8) []const u8 {
    const m = buf.mapFile(path);
    return m[0 .. m.len - 64];
}

fn tokOnce(s: []const u8, out: *Count) u64 {
    const tk = std.heap.page_allocator.create(tokenize.Tokenizer) catch unreachable;
    defer std.heap.page_allocator.destroy(tk);
    tk.* = .{};
    const t0 = buf.now();
    out.* = .{};
    const docs = tk.run(s, out);
    std.mem.doNotOptimizeAway(docs);
    return buf.now() - t0;
}

fn tokThread(s: []const u8, out: *Count) void {
    // A local sink: the sinks of two threads in one cache line slow both.
    var c: Count = .{};
    _ = tokOnce(s, &c);
    out.* = c;
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len < 3) return error.Usage;
    const cmd = args[1];
    if (std.mem.eql(u8, cmd, "gen")) {
        const mb = try std.fmt.parseInt(usize, args[3], 10);
        const kind: corpus.Kind = if (std.mem.eql(u8, args[4], "caption")) .caption else .article;
        const seed = try std.fmt.parseInt(u64, args[5], 10);
        const vocab_n: usize = if (kind == .article) 4_000_000 else 1_000_000;
        const t0 = buf.wall();
        const v = try corpus.Vocab.init(std.heap.page_allocator, vocab_n, seed);
        const out = buf.alloc(u8, mb << 20);
        var ndocs: usize = 0;
        const n = corpus.generate(out, &v, kind, seed, &ndocs);
        buf.writeFile(args[2], out[0 .. n + 64]);
        std.debug.print("gen\t{s}\tbytes={d}\tdocs={d}\tsec={d:.2}\n", .{ args[2], n, ndocs, @as(f64, @floatFromInt(buf.wall() - t0)) / 1e9 });
    } else if (std.mem.eql(u8, cmd, "tok")) {
        const s = text(args[2]);
        const threads = if (args.len > 3) try std.fmt.parseInt(usize, args[3], 10) else 1;
        if (threads == 1) {
            var best: u64 = std.math.maxInt(u64);
            var c: Count = .{};
            for (0..3) |_| best = @min(best, tokOnce(s, &c));
            std.debug.print("tok\tbytes={d}\ttokens={d}\tavg_len={d:.2}\tGB/s/core={d:.3}\tns/token={d:.2}\tpeak_mb={d}\n", .{ s.len, c.n, @as(f64, @floatFromInt(c.bytes)) / @as(f64, @floatFromInt(c.n)), gbs(s.len, best), @as(f64, @floatFromInt(best)) / @as(f64, @floatFromInt(c.n)), buf.peakKb() / 1024 });
        } else {
            const cs = try arena.alloc(Count, threads);
            const ts = try arena.alloc(std.Thread, threads);
            const t0 = buf.wall();
            for (0..threads) |i| ts[i] = try std.Thread.spawn(.{}, tokThread, .{ s, &cs[i] });
            for (ts) |t| t.join();
            const dt = buf.wall() - t0;
            std.debug.print("tok\tthreads={d}\tGB/s total={d:.3}\tGB/s/thread={d:.3}\n", .{ threads, gbs(s.len * threads, dt), gbs(s.len, dt) });
        }
    } else if (std.mem.eql(u8, cmd, "sqlpages")) {
        try sqlPages(args);
    } else if (std.mem.eql(u8, cmd, "index")) {
        try index(arena, args);
    } else return error.Usage;
}

fn ms(ns: u64) f64 {
    return @as(f64, @floatFromInt(ns)) / 1e6;
}

fn index(arena: std.mem.Allocator, args: []const [:0]const u8) !void {
    const s = text(args[2]);
    const out_path = args[3];
    const vocab_n = try std.fmt.parseInt(usize, args[4], 10);
    const seed = try std.fmt.parseInt(u64, args[5], 10);
    const nq = try std.fmt.parseInt(usize, args[6], 10);
    const dict_target = if (args.len > 7) try std.fmt.parseInt(usize, args[7], 10) else 4096;

    const tk = try arena.create(tokenize.Tokenizer);
    tk.* = .{};
    var b = seg.Builder.init(s, 8 << 20, s.len / 32 + 16);
    const t0 = buf.now();
    const ndocs = b.run(tk);
    const t_tok = buf.now() - t0;
    const out = seg.write(&b, ndocs, dict_target);
    var total = t_tok;
    std.debug.print("index\tbytes={d}\tdocs={d}\tterms={d}\tpairs={d}\n", .{ s.len, ndocs, out.nterms, out.npostings });
    std.debug.print("phase\ttokenize+route\tms={d:.0}\tGB/s={d:.3}\n", .{ ms(b.t_route), gbs(s.len, b.t_route) });
    std.debug.print("phase\tcount (tables)\tms={d:.0}\n", .{ms(b.t_count)});
    for (out.phases[0..out.nphase]) |p| {
        total += p.ns;
        std.debug.print("phase\t{s}\tms={d:.0}\n", .{ p.name, ms(p.ns) });
    }
    std.debug.print("total\tms={d:.0}\tGB/s/core={d:.3}\tpeak_mb={d}\n", .{ ms(total), gbs(s.len, total), buf.peakKb() / 1024 });
    std.debug.print("size\tfile={d}\tpostings={d}\tdict={d}\ttitles={d}\thead={d}\tdict_blocks={d}\n", .{ out.len, out.post_bytes, out.dict_bytes, out.title_bytes, out.head_bytes, out.nblocks });
    buf.writeFile(out_path, out.bytes[0..out.len]);
    if (nq == 0) return;

    // The query simulation on the file as written.
    const m = buf.mapFile(out_path);
    const file = m;
    const gpa = std.heap.page_allocator;
    const head = try query.Head.open(gpa, file);
    const v = try corpus.Vocab.init(gpa, vocab_n, seed);
    var sc = query.Scratch{ .acc = buf.alloc(f32, head.ndocs), .docs = buf.alloc(u32, head.ndocs + 1), .imps = buf.alloc(u32, head.ndocs + 1) };
    var cache = std.AutoHashMap(u64, void).init(gpa);
    var rng = corpus.Rng{ .s = seed ^ 0xA11CE };
    const bytes_cold = try arena.alloc(u64, nq);
    var rounds_hist: [8]u64 = @splat(0);
    var exact: usize = 0;
    var agree: usize = 0;
    var warm_bytes: u64 = 0;
    var warm_reqs: u64 = 0;
    var cold_reqs: u64 = 0;
    var fb: u64 = 0;
    var tq: u64 = 0;
    var recall_sum: f64 = 0;
    var bm_recall: f64 = 0;
    const bm_bytes = try arena.alloc(u64, nq);
    var bm_reqs: u64 = 0;
    var bm_rounds: [8]u64 = @splat(0);
    for (0..nq) |qi| {
        var terms: [3][]const u8 = undefined;
        const nt: usize = 1 + @as(usize, @intCast(rng.below(3)));
        for (0..nt) |i| {
            var r = v.sample(&rng);
            while (r < 50) r = v.sample(&rng);
            terms[i] = v.word(r);
        }
        var fc = query.Fetch{ .file = file };
        const t1 = buf.now();
        const res = query.tiered(gpa, &head, &fc, &sc, terms[0..nt]);
        tq += buf.now() - t1;
        bytes_cold[qi] = res.bytes;
        cold_reqs += res.reqs;
        rounds_hist[@min(res.rounds, 7)] += 1;
        if (res.exact) exact += 1 else fb += res.fallback_bytes;
        var fbm = query.Fetch{ .file = file };
        const rbm = query.blockmax(gpa, &head, &fbm, &sc, terms[0..nt]);
        bm_bytes[qi] = rbm.bytes;
        bm_reqs += rbm.reqs;
        bm_rounds[@min(rbm.rounds, 7)] += 1;
        var fw = query.Fetch{ .file = file, .cache = &cache };
        const rw = query.tiered(gpa, &head, &fw, &sc, terms[0..nt]);
        warm_bytes += rw.bytes;
        warm_reqs += rw.reqs;
        var fx = query.Fetch{ .file = file };
        const ref = query.exhaustive(gpa, &head, &fx, &sc, terms[0..nt]);
        {
            var hit: usize = 0;
            for (res.top[0..res.n]) |a| {
                for (ref.top[0..ref.n]) |bb| hit += @intFromBool(a.doc == bb.doc);
            }
            var hb: usize = 0;
            for (rbm.top[0..rbm.n]) |a| {
                for (ref.top[0..ref.n]) |bb| hb += @intFromBool(a.doc == bb.doc);
            }
            bm_recall += if (ref.n == 0) 1.0 else @as(f64, @floatFromInt(hb)) / @as(f64, @floatFromInt(ref.n));
            recall_sum += if (ref.n == 0) 1.0 else @as(f64, @floatFromInt(hit)) / @as(f64, @floatFromInt(ref.n));
        }
        if (res.exact) {
            var same = res.n == ref.n;
            for (res.top[0..res.n]) |a| {
                var found = false;
                for (ref.top[0..ref.n]) |bb| found = found or (a.doc == bb.doc);
                same = same and found;
            }
            // A tie at the 10th score can swap a document; count it as
            // agreement when the 10th scores are equal.
            if (!same and res.n == 10 and ref.n == 10 and @abs(res.top[9].score - ref.top[9].score) < 1e-4) same = true;
            if (same) agree += 1;
        }
    }
    std.mem.sort(u64, bytes_cold, {}, std.sort.asc(u64));
    var sum: u64 = 0;
    for (bytes_cold) |x| sum += x;
    std.debug.print("head\tbytes={d}\trequests={d}\n", .{ head.head_bytes, head.head_reqs });
    std.debug.print("query\tn={d}\tcold_mean_bytes={d}\tp50={d}\tp90={d}\tp99={d}\tmax={d}\treqs/query={d:.2}\n", .{ nq, sum / nq, bytes_cold[nq / 2], bytes_cold[nq * 9 / 10], bytes_cold[nq * 99 / 100], bytes_cold[nq - 1], @as(f64, @floatFromInt(cold_reqs)) / @as(f64, @floatFromInt(nq)) });
    std.debug.print("query\twarm_mean_bytes={d}\twarm_reqs/query={d:.2}\texact={d}/{d}\tagree_with_full={d}/{d}\tfallback_mean_bytes={d}\tcpu_us/query={d:.1}\n", .{ warm_bytes / nq, @as(f64, @floatFromInt(warm_reqs)) / @as(f64, @floatFromInt(nq)), exact, nq, agree, exact, if (nq > exact) fb / (nq - exact) else 0, @as(f64, @floatFromInt(tq)) / 1e3 / @as(f64, @floatFromInt(nq)) });
    std.debug.print("query\trecall@10 of the tiers alone={d:.3}\n", .{recall_sum / @as(f64, @floatFromInt(nq))});
    std.debug.print("rounds", .{});
    for (rounds_hist, 0..) |c, i| if (c > 0) std.debug.print("\t{d}:{d}", .{ i, c });
    std.debug.print("\n", .{});
    std.mem.sort(u64, bm_bytes, {}, std.sort.asc(u64));
    var bsum: u64 = 0;
    for (bm_bytes) |x| bsum += x;
    std.debug.print("blockmax\tmean_bytes={d}\tp50={d}\tp90={d}\tp99={d}\tmax={d}\treqs/query={d:.2}\trecall@10={d:.4}\n", .{ bsum / nq, bm_bytes[nq / 2], bm_bytes[nq * 9 / 10], bm_bytes[nq * 99 / 100], bm_bytes[nq - 1], @as(f64, @floatFromInt(bm_reqs)) / @as(f64, @floatFromInt(nq)), bm_recall / @as(f64, @floatFromInt(nq)) });
    std.debug.print("blockmax rounds", .{});
    for (bm_rounds, 0..) |c, i| if (c > 0) std.debug.print("\t{d}:{d}", .{ i, c });
    std.debug.print("\n", .{});
}

const SumSink = struct {
    col: usize,
    rows: u64 = 0,
    bytes: u64 = 0,
    x: u64 = 0,
    pub fn row(s: *SumSink, rowid: i64, rec: []const u8) void {
        var r = sqlp.Record.init(rec);
        const v = r.column(s.col);
        s.rows += 1;
        s.bytes += v.len;
        if (v.len > 0) s.x +%= v[v.len - 1] +% @as(u64, @bitCast(rowid));
    }
};

const CopySink = struct {
    col: usize,
    out: []u8,
    n: usize = 0,
    pub fn row(s: *CopySink, rowid: i64, rec: []const u8) void {
        _ = rowid;
        var r = sqlp.Record.init(rec);
        const v = r.column(s.col);
        @memcpy(s.out[s.n..][0..v.len], v);
        s.out[s.n + v.len] = corpus.doc_sep;
        s.n += v.len + 1;
    }
};

fn sqlPages(args: []const [:0]const u8) !void {
    const file = buf.mapFile(args[2]);
    const db = try sqlp.Db.open(file);
    const root = try db.rootOf(args[3]);
    const col = try std.fmt.parseInt(usize, args[4], 10);
    const big = buf.alloc(u8, 1 << 24);
    var best: u64 = std.math.maxInt(u64);
    var sum = SumSink{ .col = col };
    for (0..3) |_| {
        sum = .{ .col = col };
        const t0 = buf.now();
        try db.scan(root, big, &sum);
        best = @min(best, buf.now() - t0);
    }
    std.debug.print("sqlpages\tpage_size={d}\tfile={d}\trows={d}\tvalue_bytes={d}\tms={d:.0}\tGB/s(values)={d:.3}\tGB/s(file)={d:.3}\tMrows/s={d:.2}\n", .{ db.page_size, file.len, sum.rows, sum.bytes, ms(best), gbs(sum.bytes, best), gbs(file.len, best), @as(f64, @floatFromInt(sum.rows)) / @as(f64, @floatFromInt(best)) * 1e3 });
    const out = buf.alloc(u8, sum.bytes + sum.rows + 128);
    var cp = CopySink{ .col = col, .out = out };
    const t0 = buf.now();
    try db.scan(root, big, &cp);
    const t1 = buf.now();
    @memset(out[cp.n..][0..64], 0);
    const tk = try std.heap.page_allocator.create(tokenize.Tokenizer);
    tk.* = .{};
    var c: Count = .{};
    const docs = tk.run(out[0..cp.n], &c);
    const t2 = buf.now();
    std.debug.print("sqlpages+tok\tdocs={d}\ttokens={d}\tscan+copy ms={d:.0}\ttokenize ms={d:.0}\tGB/s(values) end to end={d:.3}\n", .{ docs, c.n, ms(t1 - t0), ms(t2 - t1), gbs(sum.bytes, t2 - t0) });
}
