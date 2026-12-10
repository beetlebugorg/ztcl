//! Tests of the collector and of the memory of long values: a string,
//! a list, a dict, or a byte array that grows to many megabytes by
//! small steps uses a count of collections that grows with the log of
//! its size, not one collection for each step.
//!
//! The counts come from the heap (`Interp.gcCount`), so the tests do not
//! depend on the speed of the machine.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("ztcl.zig");
const testing = std.testing;

/// The collections of `script`, which must give `want`.
fn collections(script: []const u8, want: []const u8) !u64 {
    var it: tcl.Interp = undefined;
    try it.init(testing.allocator);
    defer it.deinit();
    const before = it.gcCount();
    try testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    return it.gcCount() - before;
}

// A collection dropped the free room of each string that grows in
// place, so each append after it copied the string to a new block of
// twice its size, and past about 4 MB that block started the next
// collection: one collection and one copy of the string for each append.
test "300,000 appends to one string of 9.6 MB use few collections" {
    const in_proc = try collections(
        \\proc f {} {
        \\    set out {}
        \\    for {set i 0} {$i < 300000} {incr i} { append out 0123456789abcdef0123456789abcde\n }
        \\    string length $out
        \\}
        \\f
    , "9600000");
    try testing.expect(in_proc < 64);
    const global = try collections(
        \\set out {}
        \\for {set i 0} {$i < 300000} {incr i} { append out 0123456789abcdef0123456789abcde\n }
        \\string length $out
    , "9600000");
    try testing.expect(global < 64);
}

test "a byte array of 64 MB that grows by 64 KB uses few collections" {
    const n = try collections(
        \\proc f {} {
        \\    set chunk [binary format x65536]
        \\    set b [binary format x0]
        \\    for {set i 0} {$i < 1024} {incr i} { append b $chunk }
        \\    string length $b
        \\}
        \\f
    , "67108864");
    try testing.expect(n < 64);
}

test "lappend of 1,000,000 items and dict set of 200,000 keys use few collections" {
    const l = try collections(
        \\proc f {} { set l {}; for {set i 0} {$i < 1000000} {incr i} { lappend l $i }; llength $l }
        \\f
    , "1000000");
    try testing.expect(l < 64);
    const d = try collections(
        \\proc f {} { set d {}; for {set i 0} {$i < 200000} {incr i} { dict set d k$i $i }; dict size $d }
        \\f
    , "200000");
    try testing.expect(d < 64);
}
