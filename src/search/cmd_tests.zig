//! The tests of ztcl::search: the commands and their errors, the order
//! of the hits against a direct count of BM25 over the documents, the
//! same bytes on each build, and segments with changed bytes, which must
//! give an error or a result and never a read outside the bytes.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("../ztcl.zig");
const seg = @import("segment.zig");
const read = @import("read.zig");
const words = @import("words.zig");

fn eval(script: []const u8, want: []const u8) !void {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.compute_limit = 50_000_000;
    _ = try it.eval("package require ztcl::search");
    const got = if (it.eval(script)) |v| try it.str(v) else |e| blk: {
        if (e != error.TclError) break :blk try std.fmt.allocPrint(it.alloc(), "!{s}", .{@errorName(e)});
        break :blk try std.fmt.allocPrint(it.alloc(), "!{s}|{s}", .{ try it.str(it.result), try it.str(it.error_code) });
    };
    std.testing.expectEqualStrings(want, got) catch |e| {
        std.debug.print("script: {s}\n", .{script});
        return e;
    };
}

const docs_script =
    \\set docs {
    \\    {{Fuel pumps} {The fuel pump moves fuel from the tank to the engine.}}
    \\    {{Engines} {An engine burns fuel and air. The engine turns the shaft.}}
    \\    {{Tanks} {A tank holds water or fuel.}}
    \\    {{Wings} {The wing lifts the plane.}}
    \\}
    \\set s [ztcl::search index $docs]
    \\
;

test "ztcl::search index, query, and info" {
    try eval(docs_script ++ "ztcl::search info $s", "documents 4 terms 21 blocks 1 bytes 568");
    try eval(docs_script ++ "lmap h [ztcl::search query $s {fuel engine}] {lindex $h 0}", "1 0 2");
    try eval(docs_script ++ "lindex [ztcl::search query $s FUEL] 0 2", "Fuel pumps");
    try eval(docs_script ++ "llength [ztcl::search query $s {fuel engine} -limit 1]", "1");
    try eval(docs_script ++ "ztcl::search query $s {no such words}", "");
    try eval(docs_script ++ "ztcl::search query $s {}", "");
    try eval(docs_script ++ "string is double [lindex [ztcl::search query $s wing] 0 1]", "1");
    // The same documents give the same bytes.
    try eval(docs_script ++ "expr {$s eq [ztcl::search index $docs]}", "1");
    try eval("ztcl::search info [ztcl::search index {}]", "documents 0 terms 0 blocks 0 bytes 88");
    try eval("ztcl::search query [ztcl::search index {}] fuel", "");
}

test "ztcl::search errors" {
    try eval("ztcl::search index", "!wrong # args: should be \"ztcl::search index documents ?-block bytes?\"|TCL WRONGARGS");
    try eval("ztcl::search index {{a b c}}", "!document 0 is not a list of a title and a text|ZTCL SEARCH DOCUMENT");
    try eval("ztcl::search index {} -size 1", "!bad option \"-size\": must be -block|TCL LOOKUP INDEX option");
    try eval("ztcl::search index {} -block 10", "!-block must be from 256 to 16777216, not 10|ZTCL SEARCH VALUE");
    try eval("ztcl::search query abc fuel", "!not a segment of ztcl::search|ZTCL SEARCH SEGMENT");
    try eval("ztcl::search query [ztcl::search index {}] fuel -limit -1", "!-limit must be from 0 to 1073741824, not -1|ZTCL SEARCH VALUE");
    try eval("ztcl::search info", "!wrong # args: should be \"ztcl::search info segment\"|TCL WRONGARGS");
}

/// A set of documents of words of a small vocabulary, so that terms have
/// many postings, tiers, and several blocks of the dictionary.
fn makeDocs(a: std.mem.Allocator, r: std.Random, n: usize) ![]seg.Doc {
    const vocab = [_][]const u8{ "alpha", "beta", "gamma", "delta", "Échelle", "zeta", "eta", "theta", "iota", "kappa", "lambda", "mu", "日本", "x1", "x2", "x3" };
    const docs = try a.alloc(seg.Doc, n);
    for (docs, 0..) |*d, i| {
        var t: std.ArrayList(u8) = .empty;
        const len = 1 + r.uintLessThan(usize, 40);
        for (0..len) |_| {
            // A skewed choice: the first words are common.
            const k = @min(r.uintLessThan(usize, vocab.len), r.uintLessThan(usize, vocab.len));
            try t.appendSlice(a, vocab[k]);
            try t.appendSlice(a, if (r.boolean()) " " else ", ");
        }
        // A word of its own, so the dictionary has many terms.
        try t.print(a, "w{d}", .{i});
        d.* = .{ .title = try std.fmt.allocPrint(a, "doc {d}", .{i}), .text = t.items };
    }
    return docs;
}

/// The top hits by a direct count over the documents, with the same
/// impacts and the same order of the sum.
fn direct(a: std.mem.Allocator, docs: []const seg.Doc, q: []const []const u8, limit: usize) ![]read.Hit {
    var total: u64 = 0;
    const lens = try a.alloc(u32, docs.len);
    for (docs, lens) |d, *l| {
        var it: words.Iter = .{ .s = d.text };
        l.* = 0;
        while (it.next()) |_| l.* += 1;
        total += l.*;
    }
    const avgdl: f32 = @as(f32, @floatFromInt(total)) / @as(f32, @floatFromInt(@max(docs.len, 1)));
    const acc = try a.alloc(f32, docs.len);
    const hit = try a.alloc(bool, docs.len);
    @memset(acc, 0);
    @memset(hit, false);
    for (q) |term| {
        var df: u32 = 0;
        const tfs = try a.alloc(u32, docs.len);
        for (docs, tfs) |d, *tf| {
            var it: words.Iter = .{ .s = d.text };
            tf.* = 0;
            while (it.next()) |w| {
                if (std.mem.eql(u8, w, term)) tf.* = @min(tf.* + 1, 255);
            }
            if (tf.* > 0) df += 1;
        }
        if (df == 0) continue;
        const n: f32 = @floatFromInt(docs.len);
        const dff: f32 = @floatFromInt(df);
        const w = @log(1 + (n - dff + 0.5) / (dff + 0.5)) * (seg.k1 + 1) / 255.0;
        for (tfs, 0..) |tf, d| if (tf > 0) {
            acc[d] += w * @as(f32, @floatFromInt(seg.impact(tf, lens[d], avgdl)));
            hit[d] = true;
        };
    }
    var hits: std.ArrayList(read.Hit) = .empty;
    for (acc, hit, 0..) |s, h, d| if (h) try hits.append(a, .{ .doc = @intCast(d), .score = s });
    std.sort.pdq(read.Hit, hits.items, {}, struct {
        fn f(_: void, x: read.Hit, y: read.Hit) bool {
            return x.score > y.score or (x.score == y.score and x.doc < y.doc);
        }
    }.f);
    return hits.items[0..@min(limit, hits.items.len)];
}

test "ztcl::search: the hits equal a direct count" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var prng = std.Random.DefaultPrng.init(7);
    const r = prng.random();
    for ([_]usize{ 1, 3, 50, 700 }) |n| {
        const docs = try makeDocs(a, r, n);
        const bytes = try seg.build(a, docs, 256);
        const s = try read.open(a, bytes);
        try std.testing.expectEqual(@as(u32, @intCast(n)), s.ndocs);
        const queries = [_][]const []const u8{ &.{"alpha"}, &.{ "beta", "kappa" }, &.{"échelle"}, &.{ "日本", "w2", "mu" }, &.{"nothing"} };
        for (queries) |q| {
            const text = try std.mem.join(a, " ", q);
            const got = try read.query(a, &s, text, 10);
            const want = try direct(a, docs, q, 10);
            try std.testing.expectEqual(want.len, got.len);
            for (want, got) |w, g| {
                try std.testing.expectEqual(w.doc, g.doc);
                try std.testing.expectApproxEqRel(w.score, g.score, 1e-5);
            }
        }
        try std.testing.expectEqualStrings("doc 0", s.title(0));
    }
}

test "ztcl::search: a changed segment gives an error, not a bad read" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var prng = std.Random.DefaultPrng.init(11);
    const r = prng.random();
    const docs = try makeDocs(a, r, 400);
    const good = try seg.build(a, docs, 256);
    const bad = try a.alloc(u8, good.len);
    for (0..3000) |round| {
        @memcpy(bad, good);
        const k = 1 + r.uintLessThan(usize, 4);
        for (0..k) |_| bad[r.uintLessThan(usize, bad.len)] = r.int(u8);
        // Some rounds cut the end instead.
        const len = if (round % 7 == 0) r.uintLessThan(usize, bad.len) else bad.len;
        const s = read.open(a, bad[0..len]) catch continue;
        for ([_][]const u8{ "alpha", "beta gamma", "w17 w399", "x3" }) |q| {
            const hits = read.query(a, &s, q, 10) catch continue;
            for (hits) |h| _ = s.title(h.doc);
        }
    }
}

test {
    _ = @import("pack.zig");
    _ = @import("words.zig");
}
