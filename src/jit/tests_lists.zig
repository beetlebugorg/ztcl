//! Tests of `lset` and `lappend` in the JIT: with it and without it the
//! result, the error, and the count of compute units are the same, and the
//! verifier takes only a good count of indexes.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const jit = @import("../jit.zig");
const vm = @import("../vm.zig");
const tests = @import("tests.zig");
const testing = std.testing;
const Mutable = tests.Mutable;
const defineProcs = tests.defineProcs;
const freeInterp = tests.freeInterp;
const newInterp = tests.newInterp;
const procCode = tests.procCode;
const same = tests.same;
const sameT2 = tests.sameT2;
const verifies = tests.verifies;

test "tier 2: lset in a loop, on its own path and through the helper" {
    if (!jit.built) return error.SkipZigTest;
    // Integers, doubles, and strings go to a list that the cell owns. An
    // index from a list is a string, `end` and a negative index go to the
    // helper, and so do a list that another variable shares, a list of
    // the dict cache, a link, and an index past the end.
    try sameT2(
        \\proc mark {l n v} { for {set j 0} {$j < $n} {incr j} { lset l $j $v }; set l }
        \\proc twice {l n} { for {set j 0} {$j < $n} {incr j} { lset l $j [expr {$j * 2}] }; set l }
        \\proc half {l n} { for {set j 0} {$j < $n} {incr j} { lset l $j [expr {$j / 2.0}] }; set l }
        \\proc by {l is} { set k 0; foreach i $is { lset l $i [incr k] }; set l }
        \\proc past {l n} { for {set j 0} {$j < $n} {incr j} { lset l $j x }; set l }
        \\proc shared {l n} { set m $l; for {set j 0} {$j < $n} {incr j} { lset l $j y }; list $l $m }
        \\proc dicts {l n} { set r {}; for {set j 0} {$j < $n} {incr j 2} { lappend r [dict get $l a]; lset l [expr {$j + 1}] $j }; list $l $r }
        \\proc keys {l n} { set r [dict size $l]; for {set j 0} {$j < $n} {incr j 2} { lset l $j k$j; lappend r [dict exists $l k$j] [dict size $l] }; list $l $r }
        \\proc dup {l n} { set r [dict size $l]; for {set j 2} {$j < $n} {incr j 2} { lset l $j a; lappend r [dict size $l] [dict get $l a] }; list $l $r }
        \\proc flip {l} { lset l end x; set r [dict size $l]; foreach k {a b a b} { lset l 2 $k; lappend r [dict size $l] }; list $l $r }
        \\proc big {l} { lset l end x; set r [dict get $l k2]; foreach k {n0 n1 n2} { lset l 4 $k; lappend r [dict exists $l k2] [dict exists $l $k] [dict size $l] }; list [lrange $l 0 5] $r }
        \\proc linked {n} { upvar #0 gl l; for {set j 0} {$j < $n} {incr j} { lset l $j z }; set l }
        \\proc swap {l n} { for {set j 0} {$j < $n - 1} {incr j} { set a [lindex $l $j]; set b [lindex $l [expr {$j + 1}]]; if {$a > $b} { lset l $j $b; lset l [expr {$j + 1}] $a } }; set l }
        \\set gl {1 2 3 4}
        \\set bd {}; for {set i 0} {$i < 20} {incr i} { lappend bd k$i $i }
        \\list [mark {1 2 3 4 5} 5 0] [mark {1 2 3} 3 abc] [twice {a b c d} 4] [half {a b c d} 4] \
        \\     [by {a b c d e} {0 2 end 1 end-1}] [catch {by {a b c} {0 -1}} e] $e [catch {past {a b c} 5} e] $e \
        \\     [shared {1 2 3} 3] [dicts {a 1 b 2 c 3} 6] [keys {a 1 b 2 c 3} 6] [dup {a 1 b 2 c 3} 6] [flip {a 1 b 2 c 3}] [big $bd] [linked 4] $gl [swap {5 1 4 2 8 0 3} 7]
    , 1);
}

test "tier 2: lset and lappend with each register of the loop in use (#2688)" {
    if (!jit.built) return error.SkipZigTest;
    // Four integer variables use up the registers, so the index or the
    // value of the top place sits in the register that `lset` and
    // `lappend` would borrow.
    try sameT2(
        \\proc f {} {
        \\    set l [lrepeat 40 0]; set a 0; set b 0; set c 0
        \\    for {set j 0} {$j < 40} {incr j} { incr a; incr b 2; incr c 3; lset l $j [expr {$j + 7}] }
        \\    list [lrange $l 0 9] $a $b $c
        \\}
        \\proc g {} {
        \\    set l {}; set a 0; set b 0; set c 0
        \\    for {set j 0} {$j < 40} {incr j} { incr a; incr b 2; incr c 3; lappend l [expr {$j + 7}] }
        \\    list [lrange $l 0 9] $a $b $c
        \\}
        \\proc h {is} {
        \\    set l [lrepeat 40 0]; set a 0; set b 0; set c 0
        \\    foreach i $is { incr a; incr b 2; incr c 3; lset l $i [expr {$a + 7}] }
        \\    list [lrange $l 0 9] $a $b $c
        \\}
        \\set is {}; for {set j 0} {$j < 40} {incr j} { lappend is $j }
        \\for {set q 0} {$q < 60} {incr q} { set r [list [f] [g] [h $is]] }
        \\set r
    , 1);
}

test "the verifier fails an lset with a bad count of indexes" {
    const it = try newInterp();
    defer freeInterp(it);
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try defineProcs(it, "proc g {m i} { lset m $i 0 x; set r [lset m 0 $i y]; list $m $r }");
    const code = try procCode(it, "g");
    try testing.expect(try verifies(code));
    for ([_]vm.Op{ .lset, .lset_drop }) |op| {
        for ([_]u8{ 0, 2, vm.max_lset }) |x| {
            var m = try Mutable.init(a, code);
            m.ins[m.find(op)].x = x;
            try testing.expect(!try verifies(&m.code));
        }
    }
    try same(
        \\proc g {m i} { lset m $i 0 x; set r [lset m 0 $i y]; list $m $r [catch {lset m 9 0 z} e] $e }
        \\list [g {{1 2} {3 4}} 1] [g {{1 2} {3 4}} 0]
    , 1);
}
