//! Prints the speed of the HTML parser (src/html/) on files, in MB/s of
//! input, the best of 5 runs: the tokenizer with the vector scans of
//! runs, the tokenizer with each character through `consume`
//! (`Tokenizer.runs` false), and the parse into a tree. It also prints
//! the peak of the memory that each one holds, beside the input.
//!
//!   zig build html-bench -- FILE|DIR ...
//!   zig build html-bench -- --stress
//!
//! A directory gives each .html file under it, joined as one input of
//! one tokenizer for each file.
//!
//! --stress makes documents of 1,000 to 1,000,000 tags in the shapes of
//! `shapes` and prints the speed and the time of each tag. The time of
//! a tag must stay the same as the count grows: a shape whose time of a
//! tag at 1,000,000 tags is more than 3 times that at 10,000 fails.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Io = std.Io;
const html = @import("html");
const tk = html.tokenizer;

/// An allocator that counts the bytes it holds and their peak.
const Counting = struct {
    child: std.mem.Allocator,
    now: usize = 0,
    peak: usize = 0,

    fn allocator(c: *Counting) std.mem.Allocator {
        return .{ .ptr = c, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }
    fn add(c: *Counting, n: usize) void {
        c.now += n;
        c.peak = @max(c.peak, c.now);
    }
    fn alloc(p: *anyopaque, n: usize, al: std.mem.Alignment, ra: usize) ?[*]u8 {
        const c: *Counting = @ptrCast(@alignCast(p));
        const r = c.child.rawAlloc(n, al, ra) orelse return null;
        c.add(n);
        return r;
    }
    fn resize(p: *anyopaque, m: []u8, al: std.mem.Alignment, n: usize, ra: usize) bool {
        const c: *Counting = @ptrCast(@alignCast(p));
        if (!c.child.rawResize(m, al, n, ra)) return false;
        c.now -= m.len;
        c.add(n);
        return true;
    }
    fn remap(p: *anyopaque, m: []u8, al: std.mem.Alignment, n: usize, ra: usize) ?[*]u8 {
        const c: *Counting = @ptrCast(@alignCast(p));
        const r = c.child.rawRemap(m, al, n, ra) orelse return null;
        c.now -= m.len;
        c.add(n);
        return r;
    }
    fn free(p: *anyopaque, m: []u8, al: std.mem.Alignment, ra: usize) void {
        const c: *Counting = @ptrCast(@alignCast(p));
        c.child.rawFree(m, al, ra);
        c.now -= m.len;
    }
};

/// Parses each file into a tree; gives the count of nodes.
fn parse(a: std.mem.Allocator, files: []const []const u8) !usize {
    var n: usize = 0;
    for (files) |f| {
        var d = try html.tree.Document.init(a);
        defer d.deinit();
        _ = try html.builder.parse(a, &d, f, .{}, null);
        n += d.nodes.items.len;
    }
    return n;
}

/// Tokenizes each file; gives the count of tokens.
fn tokenize(a: std.mem.Allocator, files: []const []const u8, runs: bool) !usize {
    var n: usize = 0;
    for (files) |f| {
        const src = try tk.prepare(a, f);
        defer if (src.ptr != f.ptr) a.free(src);
        var t = tk.Tokenizer.init(a, src);
        defer t.deinit();
        t.runs = runs;
        while (try t.next() != .eof) n += 1;
    }
    return n;
}

fn addFile(a: std.mem.Allocator, io: Io, files: *std.ArrayList([]const u8), dir: Io.Dir, path: []const u8) !void {
    try files.append(a, try dir.readFileAlloc(io, path, a, .unlimited));
}

/// The shapes of --stress: the text of one tag, repeated, with a head
/// before the repeats and a tail after them.
const Shape = struct { name: []const u8, head: []const u8 = "", unit: []const u8, tail: []const u8 = "" };

const shapes = [_]Shape{
    .{ .name = "flat", .unit = "<p class=\"note\" id=x>Some text &amp; more.</p>\n" },
    .{ .name = "nested", .unit = "<div><span>" },
    .{ .name = "close", .unit = "</span></div>" },
    .{ .name = "attrs", .unit = "<a href=\"/x\" class=a id=b title='t' data-x=1 data-y=2 hidden>" },
    .{ .name = "one tag", .head = "<a", .unit = " d=1", .tail = ">" },
    .{ .name = "comments", .unit = "<!-- a comment -->" },
    .{ .name = "entities", .unit = "&amp;&lt;&#x41;&notin;" },
    .{ .name = "script", .head = "<script>", .unit = "if (a < b && c) { x = '</'; }\n", .tail = "</script>" },
    .{ .name = "bogus", .unit = "<a <b </ <! <? =" },
};

fn stressOne(a: std.mem.Allocator, io: Io, sh: Shape, n: usize) !struct { mbs: f64, ns: f64 } {
    var s: std.ArrayList(u8) = .empty;
    defer s.deinit(a);
    try s.ensureTotalCapacity(a, sh.head.len + n * sh.unit.len + sh.tail.len);
    s.appendSliceAssumeCapacity(sh.head);
    for (0..n) |_| s.appendSliceAssumeCapacity(sh.unit);
    s.appendSliceAssumeCapacity(sh.tail);
    var best: u64 = std.math.maxInt(u64);
    for (0..3) |_| {
        const t0 = Io.Clock.awake.now(io);
        _ = try tokenize(a, &.{s.items}, true);
        best = @min(best, @as(u64, @intCast(t0.untilNow(io, .awake).toNanoseconds())));
    }
    const ns: f64 = @floatFromInt(@max(best, 1));
    return .{ .mbs = @as(f64, @floatFromInt(s.items.len)) / (ns / 1e9) / 1e6, .ns = ns / @as(f64, @floatFromInt(n)) };
}

fn stress(a: std.mem.Allocator, io: Io) !void {
    var bad = false;
    std.debug.print("shape\ttags\tMB/s\tns/tag\n", .{});
    for (shapes) |sh| {
        var at_10k: f64 = 0;
        for ([_]usize{ 1_000, 10_000, 100_000, 1_000_000 }) |n| {
            const r = try stressOne(a, io, sh, n);
            std.debug.print("{s}\t{d}\t{d:.1}\t{d:.1}\n", .{ sh.name, n, r.mbs, r.ns });
            if (n == 10_000) at_10k = r.ns;
            if (n == 1_000_000 and r.ns > 3 * at_10k) {
                std.debug.print("{s}: {d:.1} ns a tag at 1000000 tags, {d:.1} at 10000\n", .{ sh.name, r.ns, at_10k });
                bad = true;
            }
        }
    }
    if (bad) std.process.exit(1);
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const a = init.gpa;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len == 2 and std.mem.eql(u8, args[1], "--stress")) return stress(a, io);
    var files: std.ArrayList([]const u8) = .empty;
    for (args[1..]) |path| {
        var d = Io.Dir.cwd().openDir(io, path, .{ .iterate = true }) catch {
            try addFile(a, io, &files, Io.Dir.cwd(), path);
            continue;
        };
        defer d.close(io);
        var w = try d.walk(a);
        defer w.deinit();
        while (try w.next(io)) |e| {
            if (e.kind == .file and std.mem.endsWith(u8, e.basename, ".html")) try addFile(a, io, &files, d, e.path);
        }
    }
    if (files.items.len == 0) {
        std.debug.print("usage: html-bench FILE|DIR ...\n", .{});
        std.process.exit(2);
    }
    var bytes: usize = 0;
    for (files.items) |f| bytes += f.len;
    std.debug.print("{d} files, {d} bytes\n", .{ files.items.len, bytes });
    for ([_][]const u8{ "runs", "no runs", "tree" }) |what| {
        var best: u64 = std.math.maxInt(u64);
        var n: usize = 0;
        var c: Counting = .{ .child = a };
        for (0..5) |_| {
            const t0 = Io.Clock.awake.now(io);
            n = if (what[0] == 't') try parse(c.allocator(), files.items) else try tokenize(c.allocator(), files.items, what[0] == 'r');
            best = @min(best, @as(u64, @intCast(t0.untilNow(io, .awake).toNanoseconds())));
        }
        const mbs = @as(f64, @floatFromInt(bytes)) / (@as(f64, @floatFromInt(@max(best, 1))) / 1e9) / 1e6;
        std.debug.print("{s}\t{d} {s}\t{d:.1} MB/s\tpeak {d} bytes\n", .{ what, n, if (what[0] == 't') "nodes" else "tokens", mbs, c.peak });
    }
}
