//! Tests of the JIT with linked variables: each result is the one of the
//! interpreter, also when a loop reads or changes a list through the link.
//! The helpers are in `tests.zig`.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const jit = @import("../jit.zig");
const tests = @import("tests.zig");
const runModeOpts = tests.runModeOpts;
const testing = std.testing;

test "a variable with a link keeps its value after a loop that tests its length (ztcl#2631)" {
    if (!jit.built) return error.SkipZigTest;
    const script =
        \\proc f {i use} { upvar 1 g z; incr i; while {$i >= [llength $z]} {lappend z 0}; if {$use} {concat $z 5} else {set z} }
        \\proc h {i} { upvar 1 g z; incr i; while {$i >= [llength $z]} {lappend z 0}; concat $z 5 }
        \\proc k {i} { upvar 1 g z; incr i; while {$i >= [llength $z]} {lappend z 0}; lset z $i [string length [lindex $z $i]] }
        \\set r {}
        \\for {set n 0} {$n < 3} {incr n} { set g {11 22 33}; lappend r [f 0 0] [f 0 1] [h 0] [k 0] $g }
        \\lsort -unique $r
    ;
    const want = "result: {11 2 33} {11 22 33} {11 22 33 5}\n";
    for ([_]bool{ false, true }) |hot| {
        const got = try runModeOpts(script, .{ .threshold = 0, .tier2 = hot, .tier2_count = 1 }, std.math.maxInt(u64), 0, 0);
        defer got.deinit();
        try testing.expectEqualStrings(want, got.text[0..@min(want.len, got.text.len)]);
    }
}

test "tier 2: a loop with a store to another name of its list, its counter, or its end stays in tier 1 (ztcl#2631)" {
    if (!jit.built) return error.SkipZigTest;
    const it = try tests.newInterp();
    defer tests.freeInterp(it);
    try tests.defineProcs(it, "proc m {l n d} { for {set i 0} {$i < $n} {incr i} { set x [lindex $l $i]; if {$i == 9} { set b $d } } }");
    var p = (try tests.planOf(it, "m", &.{ .{ "i", .int }, .{ "n", .int } })).?;
    defer p.deinit();
    // The entry compares the cells of `b` and `x` with the cells of the
    // counter, the end, and `l`.
    try testing.expectEqual(1, p.bounded.len);
    try testing.expectEqual(3, p.fixed.len);
    try testing.expectEqual(2, p.stored.len);
    try testing.expect(p.untraced);
}
