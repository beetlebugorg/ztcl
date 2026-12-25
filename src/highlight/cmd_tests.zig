//! The tests of the command `ztcl::highlight`: the offsets, the
//! languages, the errors, and the end of the scan at 1 MB. `tests.zig`
//! has the ranges of each language.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("../ztcl.zig");

fn eval(script: []const u8, want: []const u8) !void {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.compute_limit = 50_000_000;
    _ = try it.eval("package require ztcl::highlight");
    const got = if (it.eval(script)) |v| try it.str(v) else |e| blk: {
        if (e != error.TclError) break :blk try std.fmt.allocPrint(it.alloc(), "!{s}", .{@errorName(e)});
        break :blk try std.fmt.allocPrint(it.alloc(), "!{s}|{s}", .{ try it.str(it.result), try it.str(it.err.code) });
    };
    std.testing.expectEqualStrings(want, got) catch |e| {
        std.debug.print("script: {s}\n", .{script});
        return e;
    };
}

test "ztcl::highlight: ranges with character offsets" {
    try eval("ztcl::highlight c {int x = 1;}", "0 3 type 6 7 operator 8 9 number 9 10 punct");
    // The offsets count characters, as `string range` does.
    try eval("ztcl::highlight c \"\\\"\\u00e9\\U1f600\\\" 12\"", "0 4 string 5 7 number");
    try eval(
        \\set t "s = \"中文\" # é\nif x: pass"
        \\lmap {a b class} [ztcl::highlight python $t] {list $class [string range $t $a $b-1]}
    , "{operator =} {string {\"\u{4e2d}\u{6587}\"}} {comment {# \u{e9}}} {keyword if} {operator :} {keyword pass}");
    try eval("ztcl::highlight text {if 1}", "");
    try eval("ztcl::highlight c {}", "");
}

test "ztcl::highlight: languages and errors" {
    try eval("ztcl::highlight languages", "tcl c cpp zig go rust python javascript typescript json sh markdown yaml toml diff html css sql text");
    try eval("list [ztcl::highlight language a/b.zig] [ztcl::highlight language run {#!/usr/bin/env bash}] [ztcl::highlight language run]", "zig sh text");
    try eval("ztcl::highlight cobol {}", "!ztcl::highlight: no language \"cobol\"|ZT HIGHLIGHT LANGUAGE");
    try eval("ztcl::highlight", "!wrong # args: should be \"ztcl::highlight language text\"|TCL WRONGARGS");
    try eval("ztcl::highlight c", "!wrong # args: should be \"ztcl::highlight language text\"|TCL WRONGARGS");
    try eval("ztcl::highlight language", "!wrong # args: should be \"ztcl::highlight language fileName ?firstLine?\"|TCL WRONGARGS");
    try eval("ztcl::highlight languages x", "!wrong # args: should be \"ztcl::highlight languages\"|TCL WRONGARGS");
}

test "ztcl::highlight: the scan stops at 1 MB" {
    try eval("ztcl::highlight c /*[string repeat x 2000000]", "0 1048576 comment");
    // The cut is not inside a character.
    try eval("ztcl::highlight c //a[string repeat \\u4e2d 400000]", "0 349527 comment");
}
