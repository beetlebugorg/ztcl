# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Writes src/ucd_category.zig, the class of each code point for the
# character classes of src/ucd.zig, from UnicodeData.txt of the Unicode
# Character Database:
#
#   zig-out/bin/ztcl --allow file,channels --tclsh tools/gen/ucd-category.tcl \
#       UnicodeData.txt 17.0.0 src/ucd_category.zig
#   zig fmt src/ucd_category.zig
#
# The class is the general category (field 2), with the categories that
# no class of Tcl tells apart in one value: the marks, the symbols, and
# the numbers other than Nd are `other`, and Zl and Zp are `sep`. A
# range of the file (a line <..., First> and a line <..., Last>) gives
# each code point between them its category. A code point that the file
# does not name is `cn`.
#
# The table has two stages: the block of each 128 code points, and the
# classes of each distinct block. The code points from `end` on are
# unassigned or private use, and `class` gives them their class.

if {[llength $argv] != 3} {
    puts stderr "usage: ucd-category.tcl UnicodeData.txt VERSION OUT.zig"
    exit 2
}
lassign $argv in version out

set names {cn lu ll lt lm lo nd pc punct cc cf co cs zs sep other}
set code [dict create]
foreach n $names v {Cn Lu Ll Lt Lm Lo Nd Pc - Cc Cf Co Cs Zs -} { if {$v ne "-"} { dict set code $v [lsearch $names $n] } }
foreach v {Pd Ps Pe Pi Pf Po} { dict set code $v [lsearch $names punct] }
foreach v {Zl Zp} { dict set code $v [lsearch $names sep] }
proc classOf {cat} {
    global code names
    if {[dict exists $code $cat]} { return [dict get $code $cat] }
    return [lsearch $names other]
}

set f [open $in r]
set first ""
while {[gets $f line] >= 0} {
    set fl [split $line ";"]
    scan [lindex $fl 0] %x c
    set k [classOf [lindex $fl 2]]
    if {[string match {*, First>} [lindex $fl 1]]} { set first $c; continue }
    if {[string match {*, Last>} [lindex $fl 1]]} {
        for {set x $first} {$x <= $c} {incr x} { set cls($x) $k }
        continue
    }
    set cls($c) $k
}
close $f

# The end: past the last code point that is not unassigned or private use.
set end 0
foreach c [array names cls] {
    if {$cls($c) != [lsearch $names co] && $c >= $end} { set end [expr {$c + 1}] }
}
set end [expr {(($end + 127) >> 7) << 7}]

set blocks {}
set items {}
set block_index [dict create]
for {set b 0} {$b < ($end >> 7)} {incr b} {
    set row {}
    for {set c [expr {$b << 7}]} {$c < (($b + 1) << 7)} {incr c} {
        lappend row [expr {[info exists cls($c)] ? $cls($c) : 0}]
    }
    if {![dict exists $block_index $row]} {
        dict set block_index $row [expr {[llength $items] / 128}]
        lappend items {*}$row
    }
    lappend blocks [dict get $block_index $row]
}
if {[llength $items] / 128 > 256} {
    puts stderr "ucd-category.tcl: more than 256 blocks: the tables need u16 indexes"
    exit 1
}

# Two classes in each byte of `items`: the low half for the even code point.
proc rows {list per} {
    set out {}
    for {set i 0} {$i < [llength $list]} {incr i $per} {
        append out "    [join [lrange $list $i [expr {$i + $per - 1}]] {, }],\n"
    }
    return $out
}
set packed {}
foreach {a b} $items { lappend packed [expr {$a | ($b << 4)}] }

set o [open $out w]
fconfigure $o -translation lf
puts $o "//! The class of each code point for the character classes of ucd.zig:"
puts $o "//! the general category of the Unicode Character Database $version,"
puts $o "//! from UnicodeData.txt. Made by tools/gen/ucd-category.tcl. Do not edit."
puts $o "//!"
puts $o "//! The data: Copyright © 1991-2026 Unicode, Inc., under the Unicode"
puts $o "//! License V3 (licenses/unicode-license.txt)."
puts $o ""
puts $o "pub const unicode_version = \"$version\";"
puts $o ""
puts $o "/// The general category. `punct` is P other than Pc, `sep` is Zl and"
puts $o "/// Zp, and `other` is M, S, Nl, and No."
puts $o "pub const Class = enum(u4) { [join $names {, }] };"
puts $o ""
puts $o "/// The code points from this one on are unassigned (`cn`), except the"
puts $o "/// private use planes 15 and 16 (`co`)."
puts $o "pub const end: u21 = [format 0x%X $end];"
puts $o ""
puts $o "/// The block of each 128 code points."
puts $o "pub const blocks = \[_\]u8\{"
puts -nonewline $o [rows $blocks 16]
puts $o "\};"
puts $o ""
puts $o "/// The classes of each block: two in each byte, the low half first."
puts $o "pub const items = \[_\]u8\{"
puts -nonewline $o [rows $packed 16]
puts $o "\};"
close $o
puts "[expr {[llength $items] / 128}] blocks of [llength $blocks], up to [format %X $end]"
