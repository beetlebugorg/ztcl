# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# Differential test: small procs that tier 2 runs inline in loops that
# use most registers (#2480): parameters that the body reads, a
# parameter that the body writes, locals, literals, an overflow, an
# error, a redefinition, and a rename in the loop.
proc f {x} {expr {$x * $x + 1}}
proc g {a b} {expr {$a * 3 - $b}}
proc h {a} {set a [expr {$a + 7}]; set t [expr {$a * 2}]; expr {$t - $a}}
proc k {a b c} {set u [expr {$a + $b}]; expr {$u * $c - 5}}
proc r1 {n} { set s 0; for {set i 0} {$i < $n} {incr i} { set s [expr {$s + [f $i]}] }; return $s }
proc r2 {n} { set s 0; set m 3; for {set i 0} {$i < $n} {incr i} { set s [expr {$s + [g $i $m] - [h $i]}] }; return $s }
proc r3 {n} { set s 0; set q 1; for {set i 0} {$i < $n} {incr i} { set s [expr {$s + [k $i $q 4]}]; incr q }; return $s }
puts [r1 20000]
puts [r2 20000]
puts [r3 20000]
proc big {x} {expr {$x * 4611686018427387904}}
proc r4 {n} { set s 0; for {set i 0} {$i < $n} {incr i} { set s [expr {$s + [big $i]}] }; return $s }
puts [r4 3000]
proc r5 {n} {
    set s 0
    for {set i 0} {$i < $n} {incr i} {
        set s [expr {$s + [f $i]}]
        if {$i == 2000} { proc f {x} {expr {$x + 1}} }
        if {$i == 3000} { rename f f0; proc f {x} {expr {$x - 1}} }
    }
    return $s
}
puts [r5 5000]
proc f {x} {expr {$x * $x + 1}}
proc r6 {n} { set s 0; for {set i 0} {$i < $n} {incr i} { set s [expr {$s + [f $i $i]}] }; return $s }
puts [list [catch {r6 3000} m] $m]
puts [string map {\n |} $::errorInfo]
proc r7 {n} { set s 0; for {set i 0} {$i < $n} {incr i} { set s [expr {$s + [f $i]}]; if {$i == 2500} { set s x } }; return $s }
puts [list [catch {r7 3000} m] $m]
