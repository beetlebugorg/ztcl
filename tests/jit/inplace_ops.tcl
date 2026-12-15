# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# The add and the sub in place of tier 2 (tools/jit/rules/x64.rules): an
# overflow of `incr`, of `+=`, and of `-=` goes back to the value before
# the instruction, and the interpreter makes the bignum. `x = x + x`
# keeps the form through a scratch register.
proc incrOver {} { set s 9223372036854775000; for {set i 0} {$i < 2000} {incr i} { incr s 3 }; list $s $i }
proc incrVal {} { set s 9223372036854775000; set t 0; for {set i 0} {$i < 2000} {incr i} { set t [incr s 2] }; list $s $t $i }
proc addOver {} { set s 9223372036854775000; set d 7; for {set i 0} {$i < 2000} {incr i} { set s [expr {$s + $d}] }; list $s $i }
proc subOver {} { set s -9223372036854775000; set d 5; for {set i 0} {$i < 2000} {incr i} { set s [expr {$s - $d}] }; list $s $i }
proc subLit {} { set s -9223372036854775000; for {set i 0} {$i < 2000} {incr i} { set s [expr {$s - 9}] }; list $s $i }
proc self {} { set s 3; for {set i 0} {$i < 70} {incr i} { set s [expr {$s + $s}] }; list $s $i }
proc negStep {} { set s 0; for {set i 0} {$i < 3000} {incr i} { incr s -2; set s [expr {$s - $i}] }; list $s $i }
proc limited {} {
    set s 0
    for {set i 0} {$i < 5000} {incr i} { set s [expr {$s + $i}] }
    list $s $i
}
puts [list [incrOver] [incrVal] [addOver] [subOver] [subLit] [self] [negStep] [limited]]
