# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# Integers of more than 1,024 bits keep their binary form (ztcl#2643):
# compiled loops read, write, and compare them, and mix them with
# text. The .out file comes from tclsh 8.6.14.
proc grow {n} {
    set a 1
    for {set i 0} {$i < $n} {incr i} { set a [expr {$a * 3 + 1}] }
    return $a
}
puts [string length [grow 3000]]
puts [expr {[grow 1000] == [string trim " [grow 1000] "]}]
proc down {a} {
    set n 0
    while {$a > 1} { set a [expr {$a >> 7}]; incr n }
    return $n
}
puts [down [grow 2000]]
proc sum {n} {
    set s 0
    set step [expr {1 << 2000}]
    for {set i 0} {$i < $n} {incr i} { incr s $step; if {$i % 2} { set s [expr {$s - $step}] } }
    expr {$s == $step * ($n / 2)}
}
puts [sum 200]
proc keys {n} {
    set b [expr {1 << 1100}]
    for {set i 0} {$i < $n} {incr i} { dict incr d [expr {$b + $i % 3}] }
    dict values $d
}
puts [keys 300]
proc fact {n} { set f 1; for {set i 2} {$i <= $n} {incr i} { set f [expr {$f * $i}] }; return $f }
puts [string range [fact 400] 0 30]
puts [expr {[fact 400] / [fact 398]}]
