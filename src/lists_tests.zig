//! Tests of the list and dict commands: writes in place, literals, and
//! indexes at the edge of 64 bits.
//!
//! The scripts with no host part are in tests/unit/lists.tcl and
//! tests/unit/dict.tcl.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("ztcl.zig");
const testkit = @import("testkit.zig");
const check = testkit.check;

/// Runs `setup`, then the dropped form of `lset` on `name`, then `check`.
fn dropCheck(setup: []const u8, name: []const u8, index: []const u8, v: []const u8, script: []const u8, want: []const u8) !void {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.compute_limit = 1_000_000;
    _ = try it.eval(setup);
    const cell = (try it.findVar(it.frame, name, false)).?;
    try std.testing.expect(try tcl.more.lsetOwned(&it, cell, .{ .str = index }, .{ .str = v }));
    try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
}

test "lset in place leaves a shared list alone" {
    try dropCheck("set a {1 2 3}; set b $a", "a", "0", "9", "list $a $b", "{9 2 3} {1 2 3}");
    // A result of the general command keeps its value.
    try check(&.{
        .{ "set a {1 2 3}; set b [lset a 0 9]; lset a 1 8; list $a $b", "{9 8 3} {9 2 3}" },
        .{ "set a {1 2 3}; set b $a; lset a 0 9; list $a $b", "{9 2 3} {1 2 3}" },
        .{ "set a {1 2 3}; lset a end 7; lset a end-1 6; lset a {0} 5", "5 6 7" },
        .{ "set a {a b}; lset a 2 c", "a b c" },
        .{ "set a {a b}; catch {lset a 3 c} m; set m", "list index out of range" },
    });
}

test "a second dropped lset writes in place" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.compute_limit = 1_000_000;
    _ = try it.eval("set a [lrepeat 100 0]");
    const cell = (try it.findVar(it.frame, "a", false)).?;
    try std.testing.expect(try tcl.more.lsetOwned(&it, cell, .{ .int = 3 }, .{ .int = 5 }));
    const buf = cell.v.owned.list.obj.buf.ptr;
    const used = it.memUsed();
    for (0..1000) |i| try std.testing.expect(try tcl.more.lsetOwned(&it, cell, .{ .int = 4 }, .{ .int = @intCast(i) }));
    try std.testing.expectEqual(buf, cell.v.owned.list.obj.buf.ptr);
    try std.testing.expectEqual(used, it.memUsed());
    // A general read ends the ownership. An inline lindex peeks at the
    // cell and keeps it (#1716), so the read is a copy to a variable.
    try std.testing.expectEqualStrings("999", try it.str(try it.eval("set b $a; lindex $b 4")));
    try std.testing.expect(cell.v == .val);
}

// ---- switch as bytecode ----

// ---- lassign and lset as bytecode ----

// ---- base64 ----

test "dict incr in a loop body at the top level writes the dict in place (#622)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval("set words {}; for {set i 0} {$i < 4000} {incr i} { lappend words w[expr {$i % 2000}] }");
    const before = it.heap.allocatedBytes();
    // A copy of the dict at each call allocates about 2,000 pairs
    // each time: more than 200 MB for the loops.
    _ = try it.eval("set c {}; foreach w $words { dict incr c $w }; set i 0; while {$i < 4000} { dict set c [lindex $words $i] x; incr i }");
    try std.testing.expect(it.heap.allocatedBytes() - before < 20 << 20);
    try std.testing.expectEqualStrings("2000 x 2", try it.str(try it.eval("list [dict size $c] [dict get $c w5] [set r [foreach w {a a} { dict incr c $w }]; dict get $c a]")));
}

test "dict get on a shared list reads its pairs one time (#1448)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval("set pairs {}; for {set i 0} {$i < 2000} {incr i} { lappend pairs $i [list a $i] }; set shared [list x $pairs]; set d [lindex $shared 1]");
    const before = it.heap.allocatedBytes();
    // New pairs at each call allocate about 2,000 pairs each time: more
    // than 100 MB for the loop.
    _ = try it.eval("for {set i 0} {$i < 2000} {incr i} { dict get $d $i }");
    try std.testing.expect(it.heap.allocatedBytes() - before < 20 << 20);
    // The list stays the same value for each holder, and a write after
    // the reads changes only the copy that it writes.
    try std.testing.expectEqualStrings("{a 7} 4000 {a 1999} 1 {a 7}", try it.str(try it.eval("list [dict get [lindex $shared 1] 7] [llength $d] [lindex $d end] [string equal $d $pairs] [dict get $pairs 7]")));
    try std.testing.expectEqualStrings("{a 7} b 4002 4000 z", try it.str(try it.eval("set e $d; lappend e 7 b; lset d 1 z; list [dict get $pairs 7] [dict get $e 7] [llength $e] [llength $d] [dict get $d 0]")));
    // A list with a key that comes twice keeps both pairs as a list, and
    // a lookup gives the last value.
    try std.testing.expectEqualStrings("2 4 {k 1 k 2}", try it.str(try it.eval("set l [list k 1 k 2]; set h [list $l]; list [dict get $l k] [llength $l] [lindex $h 0]")));
}

test "dict update, dict with, and dict unset write an owned dict in place" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval("set d {}; for {set i 0} {$i < 2000} {incr i} { dict set d k$i [list a $i] }");
    const before = it.heap.allocatedBytes();
    // A copy of the dict at each call allocates about 2,000 pairs each
    // time: more than 100 MB for the loops.
    _ = try it.eval(
        \\for {set i 0} {$i < 2000} {incr i} { dict update d k$i v { lset v 1 [expr {$i + 1}] } }
        \\for {set i 0} {$i < 2000} {incr i} { dict update d n$i v { set v $i } }
        \\for {set i 0} {$i < 2000} {incr i} { dict with d k$i { incr a } }
        \\for {set i 0} {$i < 2000} {incr i} { dict unset d n$i }
    );
    try std.testing.expect(it.heap.allocatedBytes() - before < 20 << 20);
    try std.testing.expectEqualStrings("2000 {a 1001} {a 2}", try it.str(try it.eval("list [dict size $d] [dict get $d k999] [dict get $d k0]")));
    // A copy of the dict in another variable stays the same value.
    try std.testing.expectEqualStrings("{a 1001} {a 1002} 2000 1999 {a 9}", try it.str(try it.eval(
        \\set e $d; dict update d k999 v { lset v 1 1002 }; set r [list [dict get $e k999] [dict get $d k999]]
        \\set e $d; dict unset d k5; lappend r [dict size $e] [dict size $d]
        \\set e $d; dict with d k6 { incr a }; lappend r [dict get $d k6]
    )));
    // A variable with the name of a key of its own dict: the result of
    // tclsh 8.6.16 (dict.test, dict-22.11).
    try std.testing.expectEqualStrings("t {inner 2 t {inner 2 t {inner 2}}}", try it.str(try it.eval(
        \\set foo {t {t {t {inner 1}}}}
        \\for {set i 0} {$i < 2} {incr i} { dict set foo n$i 0 }
        \\dict unset foo n0; dict unset foo n1
        \\dict with foo { dict with t { dict with t { dict with t { incr inner } } } }
        \\set foo
    )));
}

test "lseq gives an error for a range or a count above the limit of a list" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    const too_long = "max length of a Tcl list exceeded";
    // The length of each range does not fit in 64 bits, or the division
    // by -1 overflowed: a release build ended with SIGFPE for the first.
    for ([_][]const u8{
        "lseq 0 to -9223372036854775808 by -1",
        "lseq 0 9223372036854775807",
        "lseq 0 to 9223372036854775807 by 1",
        "lseq -9223372036854775808 9223372036854775807",
        "lseq 9223372036854775807 to -9223372036854775808 by -1",
        // An infinite start and end: a NaN distance (lseq-4.21.1).
        "lseq Inf Inf",
        "lseq -Inf -Inf",
    }) |script| {
        const text = try std.fmt.allocPrint(std.testing.allocator, "catch {{{s}}} r; set r", .{script});
        defer std.testing.allocator.free(text);
        try std.testing.expectEqualStrings(too_long, try it.str(try it.eval(text)));
    }
    // A count that is no integer is an error of Tcl 9.1 (lseq-bug-f4a4bd7f1070-1).
    try std.testing.expectEqualStrings("expected integer but got \"1e308\"", try it.str(try it.eval("catch {lseq 1 count 1e308} r; set r")));
    try std.testing.expectEqualStrings("expected integer but got \"inf\"", try it.str(try it.eval("catch {lseq 1 count inf} r; set r")));
    // The ends of the range of 64 bits with a short list.
    try std.testing.expectEqualStrings("9223372036854775805 9223372036854775806 9223372036854775807", try it.str(try it.eval("lseq 9223372036854775805 9223372036854775807")));
    try std.testing.expectEqualStrings("-9223372036854775807 -9223372036854775808", try it.str(try it.eval("lseq -9223372036854775807 to -9223372036854775808 by -1")));
    // A count below 1 gives no element, and a count of 2.0 is the integer 2.
    try std.testing.expectEqualStrings("{} {} {1 2}", try it.str(try it.eval("list [lseq 1 count -1] [lseq 1 count 0] [lseq 1 count 2.0]")));
}

test "an index at the edge of 64 bits does not overflow in the list and string commands" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    // The index is the largest 64-bit integer, and each command added 1
    // before its clamp: a panic with safety checks, and a wrong result
    // with none.
    const cases = [_][2][]const u8{
        .{ "linsert {a b c} end+9223372036854775807 x", "a b c x" },
        .{ "lreplace {a b c d} 0 9223372036854775807 x", "x" },
        .{ "set L {a b c}; ledit L 0 9223372036854775807 x; set L", "x" },
        .{ "string insert abc end+9223372036854775807 x", "abcx" },
        .{ "string last b abcb 9223372036854775807", "3" },
        // The same commands inside the range.
        .{ "linsert {a b c} end x", "a b c x" },
        .{ "linsert {a b c} end-1 x", "a b x c" },
        .{ "lreplace {a b c d} 1 2 x", "a x d" },
        .{ "string insert abc end x", "abcx" },
        .{ "string insert abc end-1 x", "abxc" },
        .{ "string last b abcb 2", "1" },
    };
    for (cases) |c| try std.testing.expectEqualStrings(c[1], try it.str(try it.eval(c[0])));
}

test "lset at the top level after lindex of the same list writes in place" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval("set adj [lrepeat 20000 {}]");
    const before = it.heap.allocatedBytes();
    // A copy of the list at each pass allocates 20,000 values, 480 KB,
    // each time: more than 4 GB for the loop.
    _ = try it.eval("for {set v 0} {$v < 10000} {incr v} { lset adj $v [concat [lindex $adj $v] [list a $v]]; lset adj $v [concat [lindex $adj $v] [lindex $adj $v 0] b]; if {$v >= 0} { lset adj [expr {$v + 1}] [concat [lindex $adj [expr {$v + 1}]] c] } }");
    try std.testing.expect(it.heap.allocatedBytes() - before < 64 << 20);
    try std.testing.expectEqualStrings("{c a 9999 c b} c 20000", try it.str(try it.eval("list [lindex $adj 9999] [lindex $adj 10000] [llength $adj]")));
    // The cases of the values of the other holders of the list are in
    // tests/unit/lists.tcl.
}

test "lset in a proc after lindex of the same list writes in place" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // The JIT reads the cell the same way: list_shimmer is one helper.
    _ = try it.eval("proc r {} { set d [lrepeat 20000 -1]; for {set i 0} {$i < 20000} {incr i} { if {[lindex $d $i] >= 0} continue; set x [lindex $d $i]; lset d $i $i }; list [lindex $d end] [llength $d] }");
    const before = it.heap.allocatedBytes();
    // A copy at each pass allocates 20,000 values each time: 9 GB.
    try std.testing.expectEqualStrings("19999 20000", try it.str(try it.eval("r")));
    try std.testing.expect(it.heap.allocatedBytes() - before < 64 << 20);
}

test "lset through upvar writes in place in the list of the caller" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval("proc l1 {hv i} { upvar 1 $hv h; lset h $i [lindex $h $i]; return }; proc r {} { set h [lrepeat 20000 {1 2}]; for {set i 0} {$i < 20000} {incr i} { l1 h $i }; llength $h }");
    const before = it.heap.allocatedBytes();
    // `upvar` settled the cell of the caller, so each `lset` copied the
    // list: 20,000 copies of 20,000 values.
    try std.testing.expectEqualStrings("20000", try it.str(try it.eval("r")));
    try std.testing.expect(it.heap.allocatedBytes() - before < 64 << 20);
}

test "an lset at the end of a proc whose result the caller drops writes in place" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval("proc l1 {hv i} { upvar 1 $hv h; lset h $i [lindex $h $i] }; proc r {} { set h [lrepeat 20000 {1 2}]; for {set i 0} {$i < 20000} {incr i} { l1 h $i }; llength $h }");
    const before = it.heap.allocatedBytes();
    // The proc returns the list, so the cell shared it with the result and
    // the next `lset` copied it: 20,000 copies of 20,000 values.
    try std.testing.expectEqualStrings("20000", try it.str(try it.eval("r")));
    try std.testing.expect(it.heap.allocatedBytes() - before < 64 << 20);
}

test "lappend then lset of the same list writes in place" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval("proc r {} { set h {}; for {set i 0} {$i < 20000} {incr i} { lappend h $i; lset h $i x }; llength $h }");
    const before = it.heap.allocatedBytes();
    // `lappend` left the list shared, so each `lset` copied it.
    try std.testing.expectEqualStrings("20000", try it.str(try it.eval("r")));
    _ = try it.eval("set h {}; for {set i 0} {$i < 20000} {incr i} { lappend h $i; lset h $i x }");
    try std.testing.expect(it.heap.allocatedBytes() - before < 64 << 20);
}

test "set x [lreplace $x ...] at the end of a proc whose result is dropped writes in place" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval("proc t1 {hv} { upvar 1 $hv h; set h [lreplace $h end end] }; proc r {} { set h [lrepeat 20000 {1 2}]; lset h 0 x; for {set i 0} {$i < 20000} {incr i} { t1 h }; llength $h }");
    const before = it.heap.allocatedBytes();
    try std.testing.expectEqualStrings("0", try it.str(try it.eval("r")));
    try std.testing.expect(it.heap.allocatedBytes() - before < 64 << 20);
}

test "a foreach item that an operator reads as a number keeps the number in the list (#287)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // The templates of the JIT store no item yet: this is the interpreter.
    it.disableJit();
    const r = try it.eval(
        \\proc f {} {
        \\    set l [split "12 7 2.5 05 -0 1e3 x" " "]
        \\    set m $l
        \\    foreach x $l { if {[string is double $x]} { set y [expr {$x + 1}] } }
        \\    set ::l $l
        \\    list $l [lmap x $m {string length $x}] [lsort $m]
        \\}
        \\f
    );
    try std.testing.expectEqualStrings("{12 7 2.5 05 -0 1e3 x} {2 1 3 2 2 3 1} {-0 05 12 1e3 2.5 7 x}", try it.str(r));
    const items = (try it.getVarPlain("::l")).list.items();
    // The canonical text of an integer gets the number. The rest stays
    // text, also 2.5: in 8.6 `tcl_precision` can change the text of a double.
    try std.testing.expectEqual(@as(i64, 12), items[0].int);
    try std.testing.expectEqual(@as(i64, 7), items[1].int);
    for (items[2..]) |v| try std.testing.expect(v == .str);
}

test "dict takes a unique prefix of a subcommand" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    try std.testing.expectEqualStrings("1 x 3 {a 1 b 2}", try it.str(try it.eval(
        \\list [dict getd {a 1} a x] [dict getd {a 1} b x] [dict si {a 1 b 2 c 3}] [dict rep {a 1} b 2]
    )));
    try std.testing.expectError(error.TclError, it.eval("dict ge {a 1} a"));
}

test "a literal word with {*} keeps its items for the next run of its command (ztcl#2222)" {
    const script =
        \\proc p {x} {list {*}{a {b c} d} $x {*}{}}
        \\set r {}
        \\foreach x {1 2 3} {lappend r [p $x]}
        \\lappend r [llength [p 4]]
        \\join $r |
    ;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try std.testing.expectEqualStrings("a {b c} d 1|a {b c} d 2|a {b c} d 3|4", try it.str(try it.eval(script)));
}

test "a case pattern word of less than two items is one pattern as it is" {
    const script =
        \\set r {}
        \\foreach {s p} {{} {} x {} {} {{}} {} {a {}} {x} {{x}} {{x}} {{x}}} {
        \\    lappend r [case $s $p {list y} default {list n}]
        \\}
        \\join $r ""
    ;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try std.testing.expectEqualStrings("ynnyny", try it.str(try it.eval(script)));
}

test "dict lappend with no value keeps the value of the key, as in tclsh 8.6.16" {
    // tclsh reads the value as a list only when a value follows the key, so
    // a value of spaces stays, and a value with a brace is no error.
    try check(&.{
        .{ "set D [list k \" \"]; dict lappend D k; list $D", "{k { }}" },
        .{ "set D [list k \" a \"]; dict lappend D k; list $D", "{k { a }}" },
        .{ "set D [list k \"\\{\"]; dict lappend D k; list $D", "{k \\{}" },
        .{ "set D [list k \" \"]; dict lappend D k x; list $D", "{k x}" },
    });
}

test "dict update unsets a variable whose key the dict has not, as in tclsh 8.6.16" {
    // tclsh unsets varName for a key that the dict has not, so the body
    // reads no value from before, and the key is not written back.
    try check(&.{
        .{ "set d {a 1}; set kv 99; dict update d b kv {}; list [info exists kv] $d", "0 {a 1}" },
        .{ "set d {a 1}; set kv 99; dict update d b kv {set kv 5}; list $kv $d", "5 {a 1 b 5}" },
        .{ "set d {a 1}; dict update d b kv {set kv 5}; list $kv $d", "5 {a 1 b 5}" },
        .{ "set d {a 1}; set kv 9; dict update d a kv b kv2 {set kv 8}; list $kv [info exists kv2] $d", "8 0 {a 8}" },
    });
}
