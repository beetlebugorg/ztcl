//! The commands of the module ztcl::search: a full-text index of a set
//! of documents in one byte string, and its queries.
//!
//! `index` gives the segment of a list of documents (segment.zig), and
//! `query` reads a segment with the checks of read.zig, so a byte string
//! from anywhere gives an error, never a crash. The module needs no
//! capability: the segment is a value, and a script that keeps it in a
//! file uses `open` and `fconfigure -translation binary` as for any
//! bytes. The work memory of a command comes from the allocator of the
//! interpreter, so the memory limit counts it, and the compute limit
//! counts the bytes of the text and of the lists that a query reads.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("../interp/interp.zig");
const mods = @import("../modules.zig");
const value = @import("../value.zig");
const stringcmd = @import("../stringcmd.zig");
const more = @import("../more.zig");
const seg = @import("segment.zig");
const read = @import("read.zig");
const Interp = interp.Interp;
const Value = value.Value;
const Error = interp.Error;
const Cmd = interp.Cmd;

const modules_list = [_]mods.Module{.{
    .name = "ztcl::search",
    .version = "1.0",
    .install = install,
    .script =
    \\namespace eval ::ztcl::search {
    \\    namespace export index query info
    \\    namespace ensemble create
    \\}
    ,
}};

pub const modules: []const mods.Module = &modules_list;

fn install(it: *Interp) Error!void {
    try it.register("ztcl::search::index", cmdIndex);
    try it.register("ztcl::search::query", cmdQuery);
    try it.register("ztcl::search::info", cmdInfo);
}

const index_usage = "ztcl::search index documents ?-block bytes?";
const query_usage = "ztcl::search query segment text ?-limit count?";

/// Reads the value of an option that takes a count from `lo` to `hi`.
fn countOpt(it: *Interp, name: []const u8, v: Value, lo: i64, hi: i64) Error!usize {
    const n = try it.int(v);
    if (n < lo or n > hi) return it.failCode("ZTCL SEARCH VALUE", "{s} must be from {d} to {d}, not {d}", .{ name, lo, hi, n });
    return @intCast(n);
}

fn cmdIndex(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2 and argv.len != 4) return it.wrongArgs(index_usage);
    var block: usize = seg.default_block;
    if (argv.len == 4) {
        const o = try it.str(argv[2]);
        if (!std.mem.eql(u8, o, "-block")) return it.failCode("TCL LOOKUP INDEX option", "bad option \"{s}\": must be -block", .{o});
        block = try countOpt(it, "-block", argv[3], 256, 1 << 24);
    }
    const items = try it.list(argv[1]);
    var arena = std.heap.ArenaAllocator.init(it.alloc());
    defer arena.deinit();
    const a = arena.allocator();
    const docs = try a.alloc(seg.Doc, items.len);
    var total: usize = 0;
    for (items, docs, 0..) |v, *d, i| {
        const pair = try it.list(v);
        if (pair.len != 2) return it.failCode("ZTCL SEARCH DOCUMENT", "document {d} is not a list of a title and a text", .{i});
        d.* = .{ .title = try it.str(pair[0]), .text = try it.str(pair[1]) };
        total += d.text.len + d.title.len;
    }
    try stringcmd.chargeWork(it, total);
    const bytes = seg.build(a, docs, block) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        // On a 32-bit target a count of documents never passes the limit,
        // so the error set of `build` can have only TooLarge.
        else => return it.failCode("ZTCL SEARCH SIZE", "the documents are too large for one segment", .{}),
    };
    try stringcmd.chargeWork(it, bytes.len);
    return value.newBytes(it.alloc(), try it.alloc().dupe(u8, bytes));
}

fn openSeg(it: *Interp, a: std.mem.Allocator, v: Value) Error!read.Segment {
    const b = try more.bytesOf(it, v);
    return read.open(a, b) catch |e| switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.BadSegment => it.failCode("ZTCL SEARCH SEGMENT", "not a segment of ztcl::search", .{}),
    };
}

fn cmdQuery(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 3 and argv.len != 5) return it.wrongArgs(query_usage);
    var limit: usize = 10;
    if (argv.len == 5) {
        const o = try it.str(argv[3]);
        if (!std.mem.eql(u8, o, "-limit")) return it.failCode("TCL LOOKUP INDEX option", "bad option \"{s}\": must be -limit", .{o});
        limit = try countOpt(it, "-limit", argv[4], 0, 1 << 30);
    }
    var arena = std.heap.ArenaAllocator.init(it.alloc());
    defer arena.deinit();
    const a = arena.allocator();
    const s = try openSeg(it, a, argv[1]);
    const text = try it.str(argv[2]);
    try stringcmd.chargeWork(it, text.len);
    const hits = read.query(a, &s, text, limit) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.BadSegment => return it.failCode("ZTCL SEARCH SEGMENT", "not a segment of ztcl::search", .{}),
    };
    try stringcmd.chargeEntries(it, hits.len);
    const out = try it.alloc().alloc(Value, hits.len);
    for (hits, out) |h, *o| {
        const score: f64 = @round(@as(f64, h.score) * 10000) / 10000;
        const t = try it.alloc().dupe(u8, s.title(h.doc));
        o.* = try value.newList(it.alloc(), &.{ .{ .int = h.doc }, .{ .double = score }, .{ .str = t } });
    }
    return value.wrapList(it.alloc(), out);
}

fn cmdInfo(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2) return it.wrongArgs("ztcl::search info segment");
    var arena = std.heap.ArenaAllocator.init(it.alloc());
    defer arena.deinit();
    const s = try openSeg(it, arena.allocator(), argv[1]);
    return value.newList(it.alloc(), &.{
        .{ .str = "documents" }, .{ .int = s.ndocs },
        .{ .str = "terms" },     .{ .int = s.nterms },
        .{ .str = "blocks" },    .{ .int = s.nblocks },
        .{ .str = "bytes" },     .{ .int = @intCast(s.file.len) },
    });
}
