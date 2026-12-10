# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# The op `lsplice`: set x [lreplace $x ...] and [linsert], also with K (#1657).
proc K {x y} {set x}
proc show {args} { puts [join $args " | "] }
proc t1 {} { set l {a b c d e}; for {set i 0} {$i < 5} {incr i} { set j [expr {4 - $i}]; set a [lindex $l $j]; set l [lreplace [K $l [set l {}]] $j $j [string toupper $a]] }; set l }
proc t2 {} { set l {}; foreach x {1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20} { set l [linsert [K $l [set l {}]] 0 $x] }; set l }
proc t3 {} { set l {a b c d e f}; set l [lreplace $l 1 3]; set l [lreplace $l end end]; set l [linsert $l end y z]; set l [linsert $l end-1 q]; set l }
proc t4 {} { set l {a b c}; set m $l; set l [lreplace $l 0 0 X]; list $l $m }
proc t5 {} { set l {a b c}; set r [set l [lreplace [K $l [set l {}]] 1 1 Y]]; lappend l Z; list $r $l }
proc t6 {} { set l {a b c}; set l [lreplace $l 1 1 [lindex $l 0] [llength $l]]; set l }
proc t7 {} { set l {a b c}; set l [lreplace [K $l [set l {}]] 0 0 $nosuch] }
proc t8 {} { set l {a b c}; catch {set l [lreplace [K $l [set l {}]] 0 0 $nosuch]}; list [info exists l] $l }
proc t9 {} { set l {a b c}; set l [lreplace $l x 0 Q] }
proc t10 {} { set l {a b c}; catch {set l [lreplace [K $l [set l {}]] bad 0]}; set l }
proc t11 {} { set l "a \{b"; set l [lreplace $l 0 0 x] }
proc t12 {} { set l [lreplace $nolist 0 0 x] }
proc t13 {} { set l {1 2 3}; set l [lreplace $l 10 12 x]; set l [lreplace $l -5 -1 y]; set l [linsert $l -3 z]; set l [linsert $l 99 w]; set l }
proc t14 {} { set d {a 1 b 2}; dict get $d a; set d [lreplace $d 0 0 c]; list [dict get $d c] [catch {dict get $d a}] }
proc t15 {} { set l {a b}; set l [lreplace [K $l [set l {}]] 0 0]; set l [lreplace [K $l [set l {}]] 0 0]; set l [linsert [K $l [set l {}]] 0 n]; set l }
proc t16 {} { global G; set G {x y}; set G [lreplace $G 0 0 X]; set G }
foreach p {t1 t2 t3 t4 t5 t6 t7 t8 t9 t10 t11 t12 t13 t14 t15 t16} {
    if {[catch {$p} r o]} { show $p ERR $r [dict get $o -errorinfo] } else { show $p $r }
}
proc K {x y} {return $y}
proc tk {} { set l {a b c}; set l [lreplace [K $l [set l {}]] 0 0 X]; set l }
show tk-other-K [tk]
proc K {x y} {return -level 0 $x}
show tk-level0 [tk]
rename K {}
catch tk r; show tk-noK $r
