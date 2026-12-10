//! The `ztcl` program of the spec examples of the Markdown reader. It reads a
//! spec file in the form of the CommonMark spec: each example sits
//! between a line of 32 backticks and the word `example` (with the names
//! of extensions after it in the GFM spec) and a line of 32 backticks,
//! and a line with one `.` splits the Markdown from the HTML. A `→`
//! stands for a tab.
//!
//! `markdown-spec FILE commonmark` runs each example with GFM off and raw
//! HTML kept. `markdown-spec FILE gfm` runs only the examples that name
//! an extension, with GFM on. It prints each failure and a count, and
//! exits with 1 when an example fails. The events of each example must
//! also pass `markdown.checkEvents`. The spec files are not in the
//! repository: tools/test/markdown-spec.tcl fetches them.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const markdown = @import("ztcl").markdown;

const fence = "````````````````````````````````";

fn tabs(a: std.mem.Allocator, s: []const u8) ![]u8 {
    return std.mem.replaceOwned(u8, a, s, "\u{2192}", "\t");
}

pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    if (args.len < 3) {
        std.debug.print("usage: markdown-spec FILE commonmark|gfm [-v]\n", .{});
        std.process.exit(2);
    }
    const gfm = std.mem.eql(u8, args[2], "gfm");
    const verbose = args.len > 3 and std.mem.eql(u8, args[3], "-v");
    const src = try std.Io.Dir.cwd().readFileAlloc(init.io, args[1], a, .unlimited);
    var pass: usize = 0;
    var fail: usize = 0;
    var number: usize = 0;
    var it = std.mem.splitScalar(u8, src, '\n');
    while (it.next()) |line| {
        if (!std.mem.startsWith(u8, line, fence ++ " example")) continue;
        number += 1;
        const ext = std.mem.trim(u8, line[fence.len + 8 ..], " ");
        var md: std.ArrayList(u8) = .empty;
        var want: std.ArrayList(u8) = .empty;
        var in_html = false;
        while (it.next()) |l| {
            if (std.mem.eql(u8, l, fence)) break;
            if (!in_html and std.mem.eql(u8, l, ".")) {
                in_html = true;
                continue;
            }
            const dst = if (in_html) &want else &md;
            try dst.appendSlice(a, l);
            try dst.append(a, '\n');
        }
        if (gfm and ext.len == 0) continue;
        const opts: markdown.Options = .{
            .gfm = if (gfm) .{} else markdown.Gfm.none,
            .html = .keep,
        };
        const input = try tabs(a, md.items);
        const expect = try tabs(a, want.items);
        const got = try markdown.toHtml(a, input, opts);
        // The events of the example keep their rules, and give the same
        // HTML.
        var meter: markdown.Meter = .{};
        const ev = try markdown.events(a, input, opts, &meter);
        markdown.checkEvents(input.len + 2 * std.mem.count(u8, input, "\x00"), ev) catch {
            std.debug.print("BAD EVENTS {d}\n", .{number});
            if (verbose) for (ev) |x| std.debug.print("  {s} {s} {d} {d}\n", .{ if (x.exit) "exit" else "enter", @tagName(x.kind), x.start, x.end });
            fail += 1;
            continue;
        };
        if (std.mem.eql(u8, got, expect)) {
            pass += 1;
        } else {
            fail += 1;
            if (verbose) std.debug.print("--- example {d} {s}\n{s}--- want\n{s}--- got\n{s}", .{ number, ext, input, expect, got }) else std.debug.print("FAIL {d}\n", .{number});
        }
    }
    std.debug.print("{d} passed, {d} failed\n", .{ pass, fail });
    if (fail > 0) std.process.exit(1);
}
