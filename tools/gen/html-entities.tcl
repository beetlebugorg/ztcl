# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Writes src/html/entity_table.zig from the entity list of the HTML
# standard (https://html.spec.whatwg.org/entities.json).
#
#   zig-out/bin/ztcl --allow file,channels --tclsh tools/gen/html-entities.tcl ENTITIES.JSON > src/html/entity_table.zig
#
# The tokenizer of src/html/ reads all the names: the 2,125 names with a
# `;` and the 106 legacy names with none. Each row is a name without the
# `&` and with its `;` when it has one. The rows are sorted by their
# bytes, for the searches of src/html/entities.zig. docs/references/html.md
# credits the list.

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

puts -nonewline [string map [list @LB@ \{ @RB@ \}] {//! The named character references of HTML, made by
//! tools/gen/html-entities.tcl from the entity list of the HTML standard
//! (docs/references/html.md). Each row is a name without the `&`, with
//! its `;` when it has one, and its UTF-8 bytes. The legacy names, such
//! as `amp` and `lt`, have a row with no `;` and a row with one. The rows
//! are sorted by the bytes of the name. src/html/entities.zig searches
//! them.
//!
//! The names and their code points come from the HTML Standard,
//! (c) WHATWG (Apple, Google, Mozilla, Microsoft), under CC BY 4.0
//! (https://creativecommons.org/licenses/by/4.0/). The change: the
//! sorted order.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

pub const Entity = struct { name: []const u8, text: []const u8 };

pub const table = [_]Entity@LB@
}]
foreach r $rows {
    lassign $r name chars
    puts "    .{ .name = [zstr $name], .text = [zstr $chars] },"
}
puts "};"
