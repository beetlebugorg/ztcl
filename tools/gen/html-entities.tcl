# SPDX-License-Identifier: BSD-2-Clause
#
# Writes src/html/entities.zig from the entity list of the HTML standard
# (https://html.spec.whatwg.org/entities.json).
#
#   zig-out/bin/ztcl --allow file,channels --tclsh tools/gen/html-entities.tcl ENTITIES.JSON > src/html/entities.zig
#
# The tokenizer of src/html/ reads all the names: the 2,125 names with a
# `;` and the 106 legacy names with none. Each row is a name without the
# `&` and with its `;` when it has one. The rows are sorted by their
# bytes, so `longest` finds the longest name at the start of a text with
# a binary search for each byte. docs/references/html.md credits the list.

package require ztcl::json
fconfigure stdout -translation lf

proc zstr {s} {
    set out ""
    binary scan [encoding convertto utf-8 $s] cu* bytes
    foreach c $bytes {
        if {$c >= 32 && $c < 127 && $c != 34 && $c != 92} {
            append out [format %c $c]
        } else {
            append out [format {\x%02x} $c]
        }
    }
    return "\"$out\""
}

set f [open [lindex $argv 0] rb]
fconfigure $f -encoding utf-8
set data [ztcl::json parse [read $f]]
close $f
set rows {}
dict for {k v} $data {
    lappend rows [list [string range $k 1 end] [dict get $v characters]]
}
set rows [lsort -ascii -index 0 $rows]

puts -nonewline [string map [list @LB@ \{ @RB@ \}] {//! The named character references of HTML for the tokenizer of
//! src/html/, made by tools/gen/html-entities.tcl from the entity list
//! of the HTML standard (docs/references/html.md). Each row is a name
//! without the `&`, with its `;` when it has one, and its UTF-8 bytes.
//! The legacy names, such as `amp` and `lt`, have a row with no `;` and
//! a row with one.
//!
//! The rows are sorted by the bytes of the name. `longest` reads a text
//! one byte at a time and keeps the range of the rows that start with
//! the bytes so far: a binary search for each byte. A row whose name is
//! the whole prefix comes first in its range, so each match is found on
//! the way, and the last one is the longest (13.2.5.78, "consume the
//! maximum number of characters possible").
//!
//! The names and their code points come from the HTML Standard,
//! (c) WHATWG (Apple, Google, Mozilla, Microsoft), under CC BY 4.0
//! (https://creativecommons.org/licenses/by/4.0/). The change: the
//! sorted order.
//!
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

pub const Entity = struct { name: []const u8, text: []const u8 };

pub const table = [_]Entity@LB@
}]
foreach r $rows {
    lassign $r name chars
    puts "    .{ .name = [zstr $name], .text = [zstr $chars] },"
}
puts [string map [list @LB@ \{ @RB@ \}] {@RB@;

/// A match of `longest`: the length of the name in the text, and the
/// UTF-8 bytes of the reference.
pub const Match = struct { len: usize, text: []const u8 };

/// The longest name of the table at the start of `s`, or null.
pub fn longest(s: []const u8) ?Match @LB@
    var lo: usize = 0;
    var hi: usize = table.len;
    var best: ?Match = null;
    var k: usize = 0;
    while (lo < hi) : (k += 1) @LB@
        // All rows of [lo, hi) start with s[0..k]. The shortest is first.
        if (table[lo].name.len == k) @LB@
            best = .@LB@ .len = k, .text = table[lo].text @RB@;
            lo += 1;
        @RB@
        if (k == s.len) break;
        const c = s[k];
        // The rows of [lo, hi) are longer than k and sorted by byte k.
        var a = lo;
        var b = hi;
        while (a < b) @LB@
            const m = a + (b - a) / 2;
            if (table[m].name[k] < c) a = m + 1 else b = m;
        @RB@
        lo = a;
        b = hi;
        while (a < b) @LB@
            const m = a + (b - a) / 2;
            if (table[m].name[k] <= c) a = m + 1 else b = m;
        @RB@
        hi = a;
    @RB@
    return best;
@RB@

/// The length of the longest name.
pub const max_name = blk: @LB@
    @setEvalBranchQuota(100_000);
    var m: usize = 0;
    for (table) |e| m = @max(m, e.name.len);
    break :blk m;
@RB@;

test "entities: the longest name at the start of a text" @LB@
    const t = std.testing;
    try t.expectEqual(@as(usize, 2231), table.len);
    try t.expectEqualStrings("&", longest("amp;x").?.text);
    try t.expectEqual(@as(usize, 4), longest("amp;x").?.len);
    try t.expectEqual(@as(usize, 3), longest("ampx").?.len);
    try t.expectEqual(@as(usize, 3), longest("notit;").?.len);
    try t.expectEqual(@as(usize, 6), longest("notin;").?.len);
    try t.expectEqualStrings("\xe2\x88\x89", longest("notin;").?.text);
    try t.expect(longest("xyz") == null);
    try t.expect(longest("") == null);
    try t.expect(longest("am") == null);
@RB@}]
