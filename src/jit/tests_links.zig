//! Tests of the JIT with linked variables: each result is the one of the
//! interpreter, also when a loop reads or changes a list through the link.
//! The helpers are in `tests.zig`.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const jit = @import("../jit.zig");
const runModeOpts = @import("tests.zig").runModeOpts;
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
