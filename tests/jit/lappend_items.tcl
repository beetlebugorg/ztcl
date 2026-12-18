# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# lappend with more than one value, or with {*}: one op that keeps an owned list owned (#2487).
proc t1 {} { set s {a}; lappend s b c; set s }
proc t2 {} { set s {a}; lappend s {*}{b c} d; set s }
proc t3 {} { set s {a}; set r [lappend s {*}{b c}]; list $r $s }
proc t4 {} { lappend s {*}{x y}; set s }
proc t5 {} { set s {a}; lappend s {*}$s; lappend s {*}$s; set s }
proc t6 {} { set s {a}; set bad "\{x"; catch {lappend s {*}$bad} m; list $m $s }
proc t7 {} { set s "a \{"; catch {lappend s b c} m; list $m }
proc t8 {} { set n 0; trace add variable s write {apply {args {upvar 1 n n; incr n}}}; lappend s 1 2 3; lappend s {*}{4 5}; list $s $n }
proc t9 {} { set s {a b}; for {set i 0} {$i < 5} {incr i} { lappend s $i [expr {$i*2}]; set s [lreplace $s end end] }; set s }
proc t10 {} { set s {1 2 3}; for {set i 0} {$i < 4} {incr i} { lappend s {*}[lrange $s end-1 end]; set s [lreplace $s end-1 end] ; lappend s $i}; set s }
proc t11 {} { set s {}; lappend s {*}{}; lappend s {*}""; llength $s }
proc t12 {} { set s {a}; lappend s 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18; llength $s }
proc t13 {} { array set a {}; catch {lappend a 1 2} m; set m }
proc t14 {} { global g; lappend g x y; lappend g {*}{z}; set g }
set g {w}
foreach p {t1 t2 t3 t4 t5 t6 t7 t8 t9 t10 t11 t12 t13 t14} { puts "$p: [$p]" }
lappend top 1 2; lappend top {*}{3 4}; puts "top: $top"
proc t15 {} { set s {}; foreach op {a b a c} { switch -- $op { a { lappend s 1 } b { lappend s 2 3 } c { lappend s {*}[lrange $s end-1 end] } }; set s [lreplace $s end end] }; set s }
proc t16 {} { set r [switch -- x { x { lappend s 4 5 } }]; list $r $s }
puts "t15: [t15]"; puts "t16: [t16]"
proc trd {args} { incr ::r }
proc t17 {} { set ::r 0; set h {1}; trace add variable h read trd; lappend h 2 3; lappend h {*}{4}; list $::r $h }
puts "t17: [t17]"
