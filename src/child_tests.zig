//! Tests of `interp eval` of a pure list into a child (child.zig,
//! ztcl#2114): the items go as the words of one command, with no string
//! form of the list and no parse.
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
