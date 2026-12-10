# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# The op `list_shimmer`: a list read of text keeps the text as the string form (#284).
proc c1 {} { set l "a  b"; llength $l; return $l }
proc c2 {} { set s {set ::r1 [list a b]; set ::r2 c}; llength $s; eval $s; list $::r1 $::r2 $s }
proc c3 {} { set s {set ::u1 x; set ::u2 y}; lindex $s 0; uplevel #0 $s; list $::u1 $::u2 }
proc c4 {} { set x {{5}}; llength $x; list [catch {expr {$x + 1}} m] $m }
proc c5 {} { set x "   "; llength $x; list [string length $x] [expr {$x eq ""}] }
proc c6 {} { set d {a 1 b 2 a 3}; set v [dict get $d a]; list $v $d [dict size $d] }
proc c7 {} { set l {x  y z}; lindex $l end; lappend l w; list $l [llength $l] }
proc c8 {} { set l {x  y z}; llength $l; lset l 1 Q; set l }
proc c9 {} { set l {p q  r s}; lindex $l end-1; list [lindex $l end] [lindex $l end-3] [lindex $l end-4] [lindex $l 1+1] [lrange $l 1 end] $l }
proc c10 {} { set l {a b c}; llength $l; set m $l; lappend m d; list $l $m }
proc c11 {} { set l "a {b c} d"; dict exists $l a; list [lindex $l 1] $l }
proc c12 {} { set l {a b c}; llength $l; foreach v $l { append o $v }; list $o $l }
proc c13 {} { set l "a b\t c"; llength $l; string length $l }
proc c14 {} { set ::g "k1 v1 k2 v2"; upvar #0 g gg; dict get $gg k2; list $::g [dict get $::g k1] }
proc c15 {} { set l "a \{b"; llength $l }
proc c16 {} { set l {1 2 3}; llength $l; expr {[lindex $l 0] + [lindex $l end]} }
foreach p {c1 c2 c3 c4 c5 c6 c7 c8 c9 c10 c11 c12 c13 c14 c15 c16} { if {[catch {$p} r]} { set r "ERR: $r" }; puts "$p: $r" }
