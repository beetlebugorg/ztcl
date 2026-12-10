# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Writes src/markdown/entities.zig from the entity list of the HTML
# standard (https://html.spec.whatwg.org/entities.json).
#
#   zig-out/bin/ztcl --allow file,channels --tclsh tools/gen/markdown-entities.tcl ENTITIES.JSON > src/markdown/entities.zig
#
# CommonMark reads only the names that end with a semicolon, so the table
# has only those, without the `&` and the `;`, sorted by their bytes for
# a binary search. docs/references/markdown.md credits the list.

package require ztcl::json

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
    if {[string index $k end] ne ";"} continue
    lappend rows [list [string range $k 1 end-1] [dict get $v characters]]
}
set rows [lsort -ascii -index 0 $rows]

puts -nonewline [string map [list @LB@ \{ @RB@ \}] {//! The named character references of HTML for the Markdown reader,
//! made by tools/gen/markdown-entities.tcl from the entity list of the HTML
//! standard (docs/references/markdown.md). Each row is a name without
//! `&` and `;`, and its UTF-8 bytes. The rows are sorted by the bytes
//! of the name, so `lookup` is a binary search.
//!
//! The names and their code points come from the HTML Standard,
//! (c) WHATWG (Apple, Google, Mozilla, Microsoft), under CC BY 4.0
//! (https://creativecommons.org/licenses/by/4.0/). The change: only
//! the names with a `;`, in sorted order.
//!
//! Copyright (c) 2026 Jeremy Collins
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

/// The UTF-8 bytes of the entity `name`, or null.
pub fn lookup(name: []const u8) ?[]const u8 {
    var lo: usize = 0;
    var hi: usize = table.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        switch (std.mem.order(u8, table[mid].name, name)) {
            .eq => return table[mid].text,
            .lt => lo = mid + 1,
            .gt => hi = mid,
        }
    }
    return null;
}

/// The length of the longest name, for the scan of `&name;`.
pub const max_name = blk: {
    @setEvalBranchQuota(100_000);
    var m: usize = 0;
    for (table) |e| m = @max(m, e.name.len);
    break :blk m;
};

test "entities: a name gives its bytes" {
    try std.testing.expectEqualStrings("&", lookup("amp").?);
    try std.testing.expectEqualStrings("\xc3\x86", lookup("AElig").?);
    try std.testing.expect(lookup("nope") == null);
}}]
