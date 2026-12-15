# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# A compare of two computed integers and the branch on it as one compare
# and one jump in tier 2 (tools/jit/rules/x64.rules): each operator, a
# branch to the next pass, and a loop condition with an expression.
proc cj {n} {
    set a 0; set b 0; set c 0; set d 0; set e 0; set f 0
    for {set i 0} {$i < $n} {incr i} {
        if {$i * 2 < $n} { incr a }
        if {$i + 1 <= $n / 3} { incr b }
        if {$i * 3 > $n} { incr c }
        if {$i - 5 >= 10} { incr d }
        if {$i % 7 == 3} { incr e }
        if {$i % 5 != 0} { incr f }
    }
    list $a $b $c $d $e $f
}
proc wh {n} { set i 0; set s 0; while {$i * $i < $n} { incr s $i; incr i }; list $i $s }
proc neg {n} { set s 0; for {set i 0} {$i < $n} {incr i} { if {!($i * 2 < 50)} { incr s } }; set s }
puts [list [cj 5000] [wh 1000000] [neg 3000]]
