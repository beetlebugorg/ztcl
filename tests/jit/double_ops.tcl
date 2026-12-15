# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# Differential test: the arithmetic and the compares of doubles, and of a
# double with an integer, on the stack and on two variables (#2471).
proc ops {a b} {
    set r {}
    lappend r [catch {expr {$a + $b}} m] $m [catch {expr {$a - $b}} m] $m
    lappend r [catch {expr {$a * $b}} m] $m [catch {expr {$a / $b}} m] $m
    lappend r [expr {$a < $b}] [expr {$a <= $b}] [expr {$a > $b}]
    lappend r [expr {$a >= $b}] [expr {$a == $b}] [expr {$a != $b}]
    lappend r [catch {expr {($a + 0.0) * $b + 1}} m] $m
    lappend r [catch {expr {$a * 2 - $b / 4.0}} m] $m
    return $r
}
proc loop {n x} {
    set s 0.0
    set p 1.0
    for {set i 0} {$i < $n} {incr i} {
        set s [expr {$s + $x * 0.5}]
        set p [expr {$p * 1.0001 - $i}]
        if {$s > $p} { set s [expr {$s - 1}] }
    }
    return [list $s $p]
}
set vals [list 1.5 -2.25 0.0 -0.0 3 -7 1e308 -1e308 4.9e-324 Inf -Inf \
    9007199254740992 9007199254740994 9007199254740992.0 0.1 0.30000000000000004]
foreach a $vals {
    foreach b $vals {
        set a1 [expr {$a + 0}]
        set b1 [expr {$b + 0}]
        puts "$a $b [ops $a1 $b1]"
    }
}
for {set k 0} {$k < 3} {incr k} { puts [loop 2000 [expr {1.5 + $k}]] }
