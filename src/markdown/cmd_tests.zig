//! The tests of the commands of ztcl::markdown: the HTML and its
//! options, the hooks, the events, the tree, the positions, and the
//! limits of compute, memory, and nesting, each with its error.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("../ztcl.zig");

const Setup = struct { compute: u64 = 50_000_000, mem: ?usize = null, nest: ?u32 = null };

fn evalWith(setup: Setup, script: []const u8, want: []const u8) !void {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.compute_limit = setup.compute;
    _ = try it.eval("package require ztcl::markdown");
    if (setup.mem) |m| it.mem_limit = m;
    if (setup.nest) |n| it.max_nest = n;
    const got = if (it.eval(script)) |v| try it.str(v) else |e| blk: {
        if (e != error.TclError) break :blk try std.fmt.allocPrint(it.alloc(), "!{s}", .{@errorName(e)});
        break :blk try std.fmt.allocPrint(it.alloc(), "!{s}|{s}", .{ try it.str(it.result), try it.str(it.error_code) });
    };
    std.testing.expectEqualStrings(want, got) catch |e| {
        std.debug.print("script: {s}\n", .{script});
        return e;
    };
}

fn eval(script: []const u8, want: []const u8) !void {
    return evalWith(.{}, script, want);
}

test "ztcl::markdown html" {
    try eval("ztcl::markdown html {# Fuel *low*}", "<h1>Fuel <em>low</em></h1>\n");
    try eval("ztcl::markdown html {a <b>c</b>}", "<p>a &lt;b&gt;c&lt;/b&gt;</p>\n");
    try eval("ztcl::markdown html {a <b>c</b>} -html keep", "<p>a <b>c</b></p>\n");
    try eval("ztcl::markdown html {~~x~~} -gfm 0", "<p>~~x~~</p>\n");
    try eval("ztcl::markdown html {~~x~~ www.a.org} -gfm strike", "<p><del>x</del> www.a.org</p>\n");
    try eval("ztcl::markdown html \"# Go\\n\\n# Go\\n\\n## A b, c!\" -ids 1", "<h1 id=\"go\">Go</h1>\n<h1 id=\"go-1\">Go</h1>\n<h2 id=\"a-b-c\">A b, c!</h2>\n");
}

test "ztcl::markdown html hooks" {
    try eval("proc f {info text} {if {$info eq {dot}} {return <svg>[string trim $text]</svg>}}; ztcl::markdown html \"```dot\\na->b\\n```\\n```\\nx\\n```\" -fence f", "<svg>a->b</svg>\n<pre><code>x\n</code></pre>\n");
    try eval("ztcl::markdown html {[a](/x) ![i](p.png)} -link {string cat /base}", "<p><a href=\"/base/x\">a</a> <img src=\"/basep.png\" alt=\"i\" /></p>\n");
    try eval("ztcl::markdown html {## Two words} -heading {apply {{l t id} {return $l-$id}}}", "<h2 id=\"2-two-words\">Two words</h2>\n");
    try eval("ztcl::markdown html {[a](/x)} -link {error boom}", "!boom|NONE");
}

test "ztcl::markdown events and tree" {
    try eval("ztcl::markdown events {*a* &amp;}", "{enter document 0 9 {}} {enter paragraph 0 9 {}} {enter emphasis 0 3 {}} {text 1 2} {exit emphasis} {text 3 9 { &}} {exit paragraph} {exit document}");
    try eval("ztcl::markdown events \"- \\[ \\] x\"", "{enter document 0 7 {}} {enter list 0 7 {type bullet marker - tight 1}} {enter item 0 7 {}} {enter task 2 5 {checked 0}} {exit task} {enter paragraph 6 7 {}} {text 6 7} {exit paragraph} {exit item} {exit list} {exit document}");
    try eval("lindex [ztcl::markdown events \"a\\nb\" -positions lines] 3", "break {1 2} {2 1} soft");
    try eval("ztcl::markdown tree \"# Hi\\n\\n`x`\"", "document {} 0 9 {{heading {level 1} 0 4 {{text 2 4}}} {paragraph {} 6 9 {{codespan {} 6 9 {{text 7 8}}}}}}");
    try eval("ztcl::markdown tree {## é *b*} -positions lines -ids 1", "document {} {1 1} {1 9} {{heading {level 2 id é-b} {1 1} {1 9} {{text {1 4} {1 6}} {emphasis {} {1 6} {1 9} {{text {1 7} {1 8}}}}}}}");
    try eval("ztcl::markdown tree {## é *b*}", "document {} 0 8 {{heading {level 2} 0 8 {{text 3 5} {emphasis {} 5 8 {{text 6 7}}}}}}");
    try eval("ztcl::markdown tree {## é *b*} -positions bytes", "document {} 0 9 {{heading {level 2} 0 9 {{text 3 6} {emphasis {} 6 9 {{text 7 8}}}}}}");
    // Past many marks of the count: each text without BYTES is its range.
    try eval(
        \\set t [string repeat "é *ü* ñ\n\n" 50]
        \\set bad 0
        \\foreach e [ztcl::markdown events $t] {
        \\    if {[lindex $e 0] eq "text" && [llength $e] == 3} {
        \\        if {[string range $t [lindex $e 1] [lindex $e 2]-1] ni {é ü ñ "é " " ñ"}} { incr bad }
        \\    }
        \\}
        \\list $bad [lindex [ztcl::markdown events $t] end-1]
    , "0 {exit paragraph}");
    try eval("ztcl::markdown events {x} -bogus 1", "!bad option \"-bogus\": must be -gfm, -positions, or -ids|TCL LOOKUP INDEX option");
    try eval("ztcl::markdown html {x} -gfm {table nope}", "!bad extension \"nope\": must be table, tasklist, strike, autolink, or tagfilter|TCL LOOKUP INDEX value");
}

test "ztcl::markdown limits" {
    // Nesting: containers and inlines.
    try evalWith(.{ .nest = 20 }, "ztcl::markdown html [string repeat {> } 30]x", "!markdown nesting is deeper than 20 levels|ZTCL MARKDOWN NESTING");
    try evalWith(.{ .nest = 20 }, "ztcl::markdown events [string repeat {*a } 30][string repeat {a* } 30]", "!markdown nesting is deeper than 20 levels|ZTCL MARKDOWN NESTING");
    try evalWith(.{ .nest = 40 }, "llength [ztcl::markdown events [string repeat {> } 30]x]", "65");
    // Compute: the read stops at the limit.
    try evalWith(.{ .compute = 2000 }, "ztcl::markdown html [string repeat {*a _b_ [c](d) } 20000]", "!compute limit reached|NONE");
    // Memory: the arena of the read counts in the memory limit.
    try evalWith(.{ .mem = 8 << 20 }, "set s [string repeat {*a* } 200000]; ztcl::markdown events $s", "!the script used too much memory|NONE");
}
