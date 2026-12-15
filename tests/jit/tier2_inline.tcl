# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# Differential test: small procs that tier 2 runs inline (#2449), an
# overflow in the body, and a redefinition of the proc in the loop.
proc sq {x} {expr {$x * $x + 1}}
proc two {a b} {set t [expr {$a - $b}]; expr {$t * 3 < $a}}
proc c {n} {set s 0; for {set i 0} {$i < $n} {incr i} {incr s [sq $i]; incr s [two $i 7]}; return $s}
puts [c 300000]
proc big {x} {expr {$x * 4611686018427387904}}
proc d {n} {set s {}; for {set i 0} {$i < $n} {incr i} {set s [big $i]}; return $s}
puts [d 3000]
set r 0; proc e {n} {set s 0; for {set i 0} {$i < $n} {incr i} {incr s [sq $i]; if {$i == 2000} {proc sq {x} {expr {$x + 1}}}}; return $s}
puts [e 5000]
