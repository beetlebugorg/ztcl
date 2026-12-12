# Writes src/ucd_norm.zig, the data of the normal forms of Unicode for
# the command `unicode` of Tcl 9.1 (src/unorm.zig), from UnicodeData.txt
# and CompositionExclusions.txt of the Unicode Character Database:
#
#   zig-out/bin/ztcl --allow file,channels tools/gen/ucd-norm.tcl \
#       UnicodeData.txt CompositionExclusions.txt 18.0.0 src/ucd_norm.zig
#   zig fmt src/ucd_norm.zig
#
# The data has three parts:
#
# - The canonical combining class of each code point (field 3).
# - The full decompositions: the canonical one of each code point that
#   has one, and the compatibility one where it differs. A decomposition
#   (field 5) has its parts decomposed again until no part decomposes.
#   The canonical one follows the mappings with no <tag> only. The
#   compatibility one follows each mapping.
# - The pairs of the canonical composition: each canonical mapping of two
#   code points, apart from the composition exclusions, the code points
#   with a class other than 0, and the mappings whose first part has a
#   class other than 0. These are the rules of Full_Composition_Exclusion.
#
# The syllables of Hangul decompose by a rule, so the data has none.
#
# A two-stage table maps a code point to its class, and one to its
# decomposition: `blocks` gives a block of 128 entries for each 128 code
# points, and the items give the entry of each code point of a block.
# Blocks with the same entries are one block.
#
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
lassign $argv in excl version out
if {$out eq ""} {
    puts stderr "usage: ucd-norm.tcl UnicodeData.txt CompositionExclusions.txt VERSION OUT.zig"
    exit 2
}

set f [open $in r]
while {[gets $f line] >= 0} {
    set fl [split $line ";"]
    scan [lindex $fl 0] %x c
    set ccc [lindex $fl 3]
    if {$ccc != 0} { set class($c) $ccc }
    set d [lindex $fl 5]
    if {$d eq ""} continue
    set compat [string match <* $d]
    if {$compat} { set d [lrange $d 1 end] }
    set map($c) [list $compat [lmap x $d { scan $x %x }]]
}
close $f

set f [open $excl r]
while {[gets $f line] >= 0} {
    set line [string trim [lindex [split $line #] 0]]
    if {$line eq ""} continue
    scan $line %x c
    set excluded($c) 1
}
close $f

proc cls {c} {
    global class
    expr {[info exists class($c)] ? $class($c) : 0}
}

# The full decomposition of `c`, canonical only or with each mapping.
proc full {c compat} {
    global map
    if {![info exists map($c)]} { return [list $c] }
    lassign $map($c) tagged parts
    if {$tagged && !$compat} { return [list $c] }
    set out {}
    foreach p $parts { lappend out {*}[full $p $compat] }
    return $out
}

# The decompositions: an entry for each code point with one. The entry
# 0 is none. `seq` holds the parts of each.
set seq {}
set entries [list {0 0 0 0}]
foreach c [lsort -integer [array names map]] {
    set can [full $c 0]
    set com [full $c 1]
    set cs 0; set cn 0; set ks 0; set kn 0
    if {$can ne [list $c]} {
        set cs [llength $seq]; set cn [llength $can]
        lappend seq {*}$can
    }
    if {$com ne $can} {
        set ks [llength $seq]; set kn [llength $com]
        lappend seq {*}$com
    }
    if {$cn == 0 && $kn == 0} continue
    set dec($c) [llength $entries]
    lappend entries [list $cs $cn $ks $kn]
}

# The pairs of the composition, sorted by the first and then the second.
set pairs {}
foreach c [array names map] {
    lassign $map($c) tagged parts
    if {$tagged || [llength $parts] != 2} continue
    if {[info exists excluded($c)] || [cls $c] != 0 || [cls [lindex $parts 0]] != 0} continue
    lappend pairs [list {*}$parts $c]
}
set pairs [lsort -integer -index 1 $pairs]
set pairs [lsort -integer -index 0 $pairs]

# A two-stage table of `get NAME CODE` up to `top`.
proc stages {get top} {
    set blocks {}
    set items {}
    set index [dict create]
    set n [expr {($top >> 7) + 1}]
    for {set b 0} {$b < $n} {incr b} {
        set row {}
        for {set c [expr {$b << 7}]} {$c < (($b + 1) << 7)} {incr c} { lappend row [{*}$get $c] }
        if {![dict exists $index $row]} {
            dict set index $row [expr {[llength $items] / 128}]
            lappend items {*}$row
        }
        lappend blocks [dict get $index $row]
    }
    list $blocks $items [expr {$n << 7}]
}
proc decOf {c} {
    global dec
    expr {[info exists dec($c)] ? $dec($c) : 0}
}
set ctop [tcl::mathfunc::max {*}[array names class]]
set dtop [tcl::mathfunc::max {*}[array names dec]]
lassign [stages cls $ctop] cblocks citems cend
lassign [stages decOf $dtop] dblocks ditems dend

proc rows {list per} {
    set out {}
    for {set i 0} {$i < [llength $list]} {incr i $per} {
        append out "    [join [lrange $list $i [expr {$i + $per - 1}]] {, }],\n"
    }
    return $out
}
proc table {o doc type list} {
    puts $o $doc
    puts $o "pub const [lindex $type 0] = \[_\][lindex $type 1]\{"
    puts -nonewline $o [rows $list 16]
    puts $o "\};"
    puts $o ""
}

set o [open $out w]
fconfigure $o -translation lf
puts $o "//! The data of the normal forms of the Unicode Character Database"
puts $o "//! $version, from UnicodeData.txt and CompositionExclusions.txt. Made"
puts $o "//! by tools/gen/ucd-norm.tcl. Do not edit."
puts $o "//!"
puts $o "//! The data: Copyright © 1991-2026 Unicode, Inc., under the Unicode"
puts $o "//! License V3 (licenses/unicode-license.txt)."
puts $o ""
puts $o "pub const unicode_version = \"$version\";"
puts $o ""
puts $o "/// The code points from these on have class 0, and no decomposition."
puts $o "pub const class_end: u21 = [format 0x%X $cend];"
puts $o "pub const dec_end: u21 = [format 0x%X $dend];"
puts $o ""
table $o "/// The block of each 128 code points of the classes." {class_blocks u8} $cblocks
table $o "/// The class of each code point of each block." {class_items u8} $citems
table $o "/// The block of each 128 code points of the decompositions." {dec_blocks u8} $dblocks
table $o "/// The entry of `canon` and `compat` of each code point of each block." {dec_items u16} $ditems
set canon {}
set compat {}
foreach e $entries {
    lassign $e cs cn ks kn
    lappend canon [format 0x%X [expr {$cs << 8 | $cn}]]
    lappend compat [format 0x%X [expr {$ks << 8 | $kn}]]
}
table $o "/// The canonical decomposition of each entry: its start in `seq` times\n/// 256, plus its count. A count of 0 is none." {canon u32} $canon
table $o "/// The compatibility decomposition of each entry, as in `canon`. A\n/// count of 0 is the canonical one." {compat u32} $compat
table $o "/// The parts of the decompositions." {seq u21} [lmap x $seq { format 0x%X $x }]
puts $o "/// The pairs of the composition: the first, the second, and the"
puts $o "/// composite, sorted by the first and then the second."
puts $o "pub const pairs = \[_\]\[3\]u21\{"
foreach p $pairs { puts $o "    .{ [join [lmap x $p { format 0x%X $x }] {, }] }," }
puts $o "\};"
close $o
puts "[llength $entries] decompositions, [llength $seq] parts, [llength $pairs] pairs, class blocks [expr {[llength $citems] / 128}], dec blocks [expr {[llength $ditems] / 128}]"
