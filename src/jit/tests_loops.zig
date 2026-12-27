//! Tests of the loops of tier 2 that `tests.zig` has no room for: each runs
//! a script with a low count for the second tier, and compares the
//! result with that of tclsh.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const jit = @import("../jit.zig");
const tests = @import("tests.zig");
const testing = std.testing;
const newInterp = tests.newInterp;
const freeInterp = tests.freeInterp;

test "tier 2: a while loop that compares two doubles" {
    if (!jit.built or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    // The rule `tier2-rotate` puts the compare of the loop into the jump
    // back, for integers in general registers. A place that holds a
    // double has none, so the loop keeps its plain code. The test of
    // tcllib `simulation::random` runs such a loop (`prng_Poisson`).
    const script =
        \\proc p {} {
        \\    set r 0.9
        \\    set number 0
        \\    set sum 4.5399929762484854e-05
        \\    set rfact 4.5399929762484854e-05
        \\    while { $r > $sum } {
        \\        set rfact [expr {$rfact * 10 /($number+1.0)}]
        \\        set sum [expr {$sum + $rfact}]
        \\        incr number
        \\    }
        \\    return $number
        \\}
        \\set s 0
        \\for {set i 0} {$i < 5000} {incr i} { incr s [p] }
        \\list $s
    ;
    const it = try newInterp();
    defer freeInterp(it);
    try it.setTclVersion(.v9_1);
    if (!it.enableJit(.{ .threshold = 2, .tier2 = true, .tier2_count = 1000 })) return error.SkipZigTest;
    const v = try it.eval(script);
    try testing.expectEqualStrings("70000", try it.str(v));
}
