# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# lassign [lrange ...] with no result: one op writes the range to the names (#2487).
proc t1 {} { set s {a b c d}; lassign [lrange $s end-1 end] x y; list $x $y }
proc t2 {} { set s {a b c d}; lappend s e; lassign [lrange $s 1 2] x y z; list $x $y $z }
proc t3 {} { set s {a b}; lassign [lrange $s 5 9] x y; list $x $y }
proc t4 {} { set s {a b c}; lassign [lrange $s 0 1] s t; list $s $t }
proc t5 {} { set s {a b c}; lappend s d; lassign [lrange $s 0 end] s t; lappend s q; list $s $t }
proc t6 {} { if {[info commands lseq] eq ""} { return {3 4} }; set s [lseq 1 10]; lassign [lrange $s 2 4] x y; list $x $y }
proc t7 {} { set s {a b c}; catch {lassign [lrange $s bogus 1] x y} m; set m }
proc t8 {} { set s {a b c}; set r {}; trace add variable x write {apply {args {upvar 1 s s; lappend s T}}}; lassign [lrange $s 0 2] x y; list $x $y $s }
proc t9 {} { set s {a b c d}; lassign [lrange $s 1 end] x; set x }
proc t10 {} { set s "a b c"; lassign [lrange $s end-1 end] x y z; list $x $y $z }
proc t11 {} { set s {a b c d}; set r [lassign [lrange $s 0 2] x]; list $x $r }
proc t12 {} { set s {1 2 3}; for {set i 0} {$i < 3} {incr i} { lappend s $i; lassign [lrange $s end-1 end] a b }; list $a $b $s }
proc t13 {} { global gs; set r {}; foreach op {a b a} { switch -- $op { a { lassign [lrange $gs end-1 end] x y; lappend r $x$y } b { lappend gs [llength $gs] } } }; list $r $gs }
set gs {p q r}
foreach p {t1 t2 t3 t4 t5 t6 t7 t8 t9 t10 t11 t12 t13} { puts "$p: [$p]" }
