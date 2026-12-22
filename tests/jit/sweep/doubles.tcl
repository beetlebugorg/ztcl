# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# Compute limit sweep of double arithmetic in a checked run of tier 1
# (#2528): checks follow the operator in the same run, with and with no
# error after it, and in a loop.
proc after_op {d} { return [expr {5.0 / -2.0 + [llength $d]}] }
proc two {a b} { return [expr {($a * 1.5 + 2.0) - [string length $b] + ($a - 0.5)}] }
proc fails {} { set a [expr {5.0 / -2.0 + [llength $none]}] }
proc nan {d} { return [expr {(1.0 / 0.0 - 1.0 / 0.0) + [llength $d]}] }
proc loop {n} {
    set s 0.0
    for {set i 0} {$i < $n} {incr i} { set s [expr {1.5 * 2 + [llength {a b}] + $s}] }
    return $s
}
# The program of proc-fuzz --seed 20261222, case 131.
proc fuzz {} { set a [expr {(((0b101 / -1e-300) ^ [dict size $none]) >> 100)}] }
# Each operator of the inline path, with each pair of kinds, and then a
# command with a result or an error.
foreach {n op} {add + sub - mul * div /} {
    proc $n {a b l} "return \[expr {(\$a + 0) $op (\$b + 0) + \[llength \$l]}]"
}
for {set i 0} {$i < 3} {incr i} {
    puts [after_op {a b}]
    puts [two 3 abc]
    puts [two 2.5 {}]
    puts [catch {fails} m]
    puts [catch {nan x} m]
    puts [loop 5]
}
puts [catch {fuzz} m]
foreach n {add sub mul div} {
    foreach {a b} {1.5 2.5 1.5 2 3 2.5 6 3} {
        puts "[$n $a $b {x y}] [catch {$n $a $b "\{"} m] $m"
    }
}
