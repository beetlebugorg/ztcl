# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# Compute limit sweep of tier 2 for whole proc bodies: the limit trips
# inside a hot recursive body (docs/dev/tier2-procs.md).
proc fib {n} {
    if {$n < 2} { return $n }
    return [expr {[fib [expr {$n - 1}]] + [fib [expr {$n - 2}]]}]
}
set s 0
for {set i 0} {$i < 6} {incr i} { incr s [fib 7] }
puts $s
