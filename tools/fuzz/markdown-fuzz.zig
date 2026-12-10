//! The fuzzer of the Markdown reader.
//!
//!   zig build markdown-fuzz -- [--count N] [--seed N]
//!
//! It makes random Markdown texts from pieces of the syntax (markers of
//! blocks, delimiters, brackets, backticks, references, HTML, tabs, and
//! the line endings) and reads each one twice: plain CommonMark with raw
//! HTML kept, and GFM. For each read:
//!
//! - no crash, and no leak (a leak check of the debug allocator);
//! - the events pass `markdown.checkEvents`: balanced, each range inside
//!   the source and in order;
//! - the HTML of the events is the HTML of `toHtml`.
//!
//! Then it checks that the work is linear: for each pattern of a known
//! case of quadratic time, the compute units of a text of 2n repeats are
//! at most 2.5 times those of n repeats. The run stops at the first
//! failure and prints the input.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const md = @import("ztcl").markdown;

const pieces = [_][]const u8{
    "a",        "b c",  " ",    "  ",   "\t",    "\n",     "\n\n", "\r\n", "*",              "**",              "_",     "__",        "~",            "~~",
    "`",        "``",   "[",    "]",    "](",    ")",      "![",   "<",    ">",              "> ",              "- ",    "+ ",        "* ",           "1. ",
    "2) ",      "# ",   "## ",  "===",  "---",   "```",    "~~~",  "    ", "\\",             "\\*",             "&amp;", "&#35;",     "&bogus;",      "|",
    "|-|",      ":-:",  "[ ] ", "[x] ", "<div>", "</div>", "<!--", "-->",  "<a href=\"x\">", "[a]: /u \"t\"\n", "[a]",   "www.x.org", "http://a.b/c", "x@y.zz",
    "(",        "\"",   "'",
    "é",
    "\u{00a0}", "\x00",
};

fn gen(r: std.Random, out: *std.ArrayList(u8), a: std.mem.Allocator) !void {
    out.clearRetainingCapacity();
    const n = r.uintLessThan(usize, 40);
    for (0..n) |_| try out.appendSlice(a, pieces[r.uintLessThan(usize, pieces.len)]);
}

fn readOnce(a: std.mem.Allocator, src: []const u8, opts: md.Options) !void {
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    var meter: md.Meter = .{};
    const ev = try md.events(arena.allocator(), src, opts, &meter);
    md.checkEvents(src.len + 2 * std.mem.count(u8, src, "\x00"), ev) catch |e| {
        for (ev, 0..) |x, k| {
            if (x.exit) {
                std.debug.print("{d}: exit {s}\n", .{ k, @tagName(x.kind) });
            } else std.debug.print("{d}: {s} {d} {d} {any}\n", .{ k, @tagName(x.kind), x.start, x.end, x.text });
        }
        return e;
    };
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(a);
    try md.html.render(a, &out, ev, opts, null);
    const whole = try md.toHtml(a, src, opts);
    defer a.free(whole);
    if (!std.mem.eql(u8, whole, out.items)) return error.HtmlDiffers;
}

fn units(a: std.mem.Allocator, pat: []const u8, n: usize) !u64 {
    var s: std.ArrayList(u8) = .empty;
    defer s.deinit(a);
    for (0..n) |_| try s.appendSlice(a, pat);
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    var meter: md.Meter = .{};
    _ = md.events(arena.allocator(), s.items, .{}, &meter) catch |e| switch (e) {
        error.MarkdownNesting => return 0,
        else => return e,
    };
    return meter.used + 1;
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var count: usize = 100_000;
    var seed: u64 = 1;
    var k: usize = 1;
    while (k + 1 < args.len) : (k += 2) {
        const v = try std.fmt.parseInt(u64, args[k + 1], 10);
        if (std.mem.eql(u8, args[k], "--count")) count = v else if (std.mem.eql(u8, args[k], "--seed")) seed = v else {
            std.debug.print("usage: markdown-fuzz [--count N] [--seed N]\n", .{});
            std.process.exit(2);
        }
    }
    var dbg: std.heap.DebugAllocator(.{}) = .init;
    const a = dbg.allocator();
    var prng = std.Random.DefaultPrng.init(seed);
    const r = prng.random();
    var buf: std.ArrayList(u8) = .empty;
    for (0..count) |i| {
        try gen(r, &buf, a);
        inline for (.{ md.Options{ .gfm = md.Gfm.none, .html = .keep }, md.Options{} }) |o| {
            readOnce(a, buf.items, o) catch |e| {
                std.debug.print("input {d}: {s}\n{any}\n", .{ i, @errorName(e), buf.items });
                std.process.exit(1);
            };
        }
    }
    const patterns = [_][]const u8{ "*a", "*a **a ", "_a_ *b", "[", "a]", "[a](", "![", "`", "``a", "<a ", "~~", "a|", "\\`", "> ", "- ", "[]: x\n", "[a]: /u\n[a]\n", "a\n" };
    for (patterns) |p| {
        const small = try units(a, p, 2000);
        const big = try units(a, p, 4000);
        if (small > 0 and big * 2 > small * 5) {
            std.debug.print("pattern {any}: {d} units for 2000 repeats, {d} for 4000\n", .{ p, small, big });
            std.process.exit(1);
        }
    }
    buf.deinit(a);
    if (dbg.deinit() == .leak) {
        std.debug.print("leak\n", .{});
        std.process.exit(1);
    }
    std.debug.print("{d} inputs, {d} patterns: ok\n", .{ count, patterns.len });
}
