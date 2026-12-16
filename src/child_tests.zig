//! Tests of `interp eval` of a pure list into a child (child.zig,
//! ztcl#2114): the items go as the words of one command, with no string
//! form of the list and no parse. The memory limit of the caller holds
//! for a result that the child shares with no copy (#2473).
//! `interp recursionlimit` raises the nesting limit with it (#2508).
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("ztcl.zig");
const t = std.testing;
const ev = @import("testkit.zig").eval;

test "interp eval of a pure list keeps the list form and runs its words" {
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    // The words reach the child as they are: no substitution, and a
    // brace or a semicolon stays in its word.
    try t.expectEqualStrings("{$y [z]} \\{ {a;b}", try ev(&it,
        \\set c [interp create -safe]
        \\interp eval $c {proc f args {return $args}}
        \\set l [list f {$y [z]} "\{" a\;b]
        \\interp eval $c $l
    ));
    const l = try it.getVar("l");
    try t.expect(l == .list);
    try t.expect(l.list.obj.str_for != l.list.len);
    // A list with a string form runs its text, as `eval` does.
    try t.expectEqualStrings("1 2", try ev(&it, "interp eval $c {set a 1; set b 2; list $a $b}"));
    // The codes of the top level of the child.
    try t.expectEqualStrings("3 {} 0 7", try ev(&it,
        \\list [catch {interp eval $c [list break]} m] $m [catch {interp eval $c [list return -code ok 7]} n] $n
    ));
}

test "the memory limit of the caller stops a large result of interp eval" {
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    _ = try ev(&it, "set c [interp create]");
    // The child and the caller share one heap, so the result comes back
    // with no copy (#2473). The string fits below the hard cap of twice
    // the limit, and a copy of it does not. The check of the copy stops
    // the script inside `interp eval`: `done` is not set.
    const u = it.memUsed();
    it.mem_limit = u + (1 << 20);
    const script = try std.fmt.allocPrint(t.allocator, "catch {{interp eval $c {{string repeat x {d}}}}}; set done 1", .{u + (3 << 19)});
    defer t.allocator.free(script);
    try t.expectError(error.TclError, it.eval(script));
    try t.expectEqualStrings("the script used too much memory", try it.str(it.result));
    it.mem_limit = std.math.maxInt(usize);
    try t.expectEqualStrings("0", try ev(&it, "info exists done"));
}

test "interp eval copies a string in the memory of the embedder" {
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    // The embedder owns these bytes, outside the heap of the interp.
    const buf = try t.allocator.dupe(u8, "the bytes of the embedder");
    try it.setVar("x", .{ .str = buf });
    _ = try ev(&it, "set c [interp create]; interp eval $c [list set y $x]");
    // The embedder changes and frees its bytes. The child keeps a copy.
    @memset(buf, 'z');
    t.allocator.free(buf);
    try t.expectEqualStrings("the bytes of the embedder", try ev(&it, "interp eval $c {set y}"));
    // A result that the child gives back after its delete stays valid.
    try t.expectEqualStrings("the bytes of the embedder", try ev(&it, "set r [interp eval $c {set y}]; interp delete $c; set r"));
}

test "interp recursionlimit raises the nesting limit to twice its value" {
    // stack-3.1 of the Tcl suite: a command substitution adds a level of
    // nesting in ztcl and none in Tcl (#2508).
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    _ = try it.eval("interp recursionlimit {} 10");
    try t.expectEqual(tcl.interp.default_max_nest, it.max_nest);
    _ = try it.eval("interp recursionlimit {} 10000");
    try t.expectEqual(@as(u32, 20000), it.max_nest);
    _ = try it.eval("interp create c; interp recursionlimit c 3000");
    try t.expectEqual(@as(u32, 20000), it.max_nest);
}
