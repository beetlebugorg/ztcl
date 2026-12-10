//! The tests of the commands of ztcl::html: each command and its
//! options, and the limits of compute, memory, size, and nesting, each
//! with its error.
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
    _ = try it.eval("package require ztcl::html");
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

test "ztcl::html tree and dump" {
    try eval("ztcl::html tree {<p id=a>x<!--c-->}", "document {{element html html {} {{element html head {} {}} {element html body {} {{element html p {id a} {{text x} {comment c}}}}}}}}");
    try eval("ztcl::html tree {<template><b>t</b></template>} -fragment div", "fragment {{element html template {} {{element html b {} {{text t}}}}}}");
    try eval("ztcl::html tree {<svg><a xlink:href=u xml:lang=en /></svg>} -fragment div", "fragment {{element svg svg {} {{element svg a {xlink:href u xml:lang en} {}}}}}");
    try eval("ztcl::html tree {<?pi data?><!DOCTYPE html>}", "document {{pi pi data} {doctype html {} {}} {element html html {} {{element html head {} {}} {element html body {} {}}}}}");
    try eval("ztcl::html dump {<b c=d>x} -fragment td", "| <b>\n|   c=\"d\"\n|   \"x\"\n");
}

test "ztcl::html html, text, and find" {
    try eval("ztcl::html html {<p title='\"&'>&lt;\u{a0}} -fragment div", "<p title=\"&quot;&amp;\">&lt;&nbsp;</p>");
    try eval("ztcl::html html {<script>a<b</script><p>x} -skip script", "<html><head></head><body><p>x</p></body></html>");
    try eval("ztcl::html html {<noscript>&</noscript>} -fragment head -scripting 1", "<noscript>&</noscript>");
    try eval("ztcl::html text {a<p>b</p>c<br>d<b>e</b><template>t</template>} -blocks |", "a|b|c|de");
    try eval("ztcl::html find {<h1>A</h1><div><h1>B</h1></div>} {h1 h2} -as text", "A B");
    try eval("ztcl::html find {<a href=x>1</a>} a -as html", "{<a href=\"x\">1</a>}");
    try eval("ztcl::html find {<p>x} nope", "");
    try eval("ztcl::html errors \"a\\n<p>\\x00\" -fragment div", "{unexpected-null-character 2 4} {unexpected-null-character 2 5}");
    try eval("ztcl::html::text {<b>x}", "x");
}

test "ztcl::html arguments" {
    try eval("ztcl::html tree", "!wrong # args: should be \"ztcl::html tree markup ?-fragment context? ?-scripting bool?\"|TCL WRONGARGS");
    try eval("ztcl::html::tree", "!wrong # args: should be \"ztcl::html::tree markup ?-fragment context? ?-scripting bool?\"|TCL WRONGARGS");
    try eval("ztcl::html html x -fragment", "!wrong # args: should be \"ztcl::html html markup ?-fragment context? ?-scripting bool? ?-skip names?\"|TCL WRONGARGS");
    try eval("ztcl::html find x a -bogus 1", "!bad option \"-bogus\": must be -fragment, -scripting, -as, -skip, or -blocks|TCL LOOKUP INDEX option");
    try eval("ztcl::html text x -fragment {svg}", "x");
    try eval("ztcl::html text x -fragment {svg a b}", "!bad context \"svg a b\": must be a tag name, svg NAME, or math NAME|ZTCL HTML CONTEXT");
    try eval("ztcl::html text x -fragment TD", "x");
}

test "ztcl::html limits" {
    // Nesting: `tree` and `dump` stop past the limit; `html`, `text`,
    // and `find` walk any depth.
    try evalWith(.{ .nest = 20 }, "ztcl::html tree [string repeat <div> 30]", "!html nesting is deeper than 20 levels|ZTCL HTML NESTING");
    try evalWith(.{ .nest = 20 }, "ztcl::html dump [string repeat <div> 30]", "!html nesting is deeper than 20 levels|ZTCL HTML NESTING");
    try evalWith(.{ .nest = 20 }, "llength [ztcl::html tree [string repeat <div> 10]]", "2");
    try evalWith(.{ .nest = 20 }, "string length [ztcl::html html [string repeat <div> 50000]x]", "550040");
    try evalWith(.{ .nest = 20 }, "llength [ztcl::html find [string repeat <div> 50000] div -as text]", "1");
    // Compute: a parse costs one unit for each 64 bytes.
    try evalWith(.{ .compute = 100 }, "ztcl::html text [string repeat {<p>abc} 10000]", "!compute limit reached|NONE");
    // Memory: the tree counts in the memory limit.
    try evalWith(.{ .mem = 8 << 20 }, "set s [string repeat {<b>x} 200000]; ztcl::html text $s", "!the script used too much memory|NONE");
    // Size: n clones for each of n paragraphs stop at the budget.
    try eval(
        \\set s <p>
        \\for {set k 0} {$k < 2000} {incr k} { append s "<b x=$k>" }
        \\append s [string repeat </p><p>x 2000]
        \\list [catch {ztcl::html text $s} m] $::errorCode
    , "1 {ZTCL HTML SIZE}");
}
