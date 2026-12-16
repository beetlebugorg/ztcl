# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# Compute limit sweep of the checked runs of tier 1 (#2470): runs of
# simple commands with one test of the limits, a slow case in the middle
# of a run, and an error in the middle of a run.
proc fib {n} {
    if {$n < 2} { return $n }
    return [expr {[fib [expr {$n - 1}]] + [fib [expr {$n - 2}]]}]
}
proc mix {a b} {
    set x [expr {$a + 1}]
    set y [expr {$b * 2}]
    return [expr {$x - $y}]
}
set s 0
for {set i 0} {$i < 4} {incr i} { incr s [fib 6] }
puts $s
puts [mix 3 4]
puts [mix 9223372036854775807 1]
puts [mix 1.5 2]
puts [catch {mix abc 1} m]
puts [mix 5 6]
