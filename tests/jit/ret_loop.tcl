# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# Differential test: tier 2 compiles a loop with a `return` in its body.
# The `return` exits to tier 1 before it runs, with each register in
# its cell and each stack place in the value stack.
proc find {l x} {
    for {set i 0} {$i < [llength $l]} {incr i} {
        if {[lindex $l $i] == $x} { return $i }
    }
    return -1
}
set l {}
for {set i 0} {$i < 5000} {incr i} { lappend l [expr {$i * 7 % 5003}] }
puts [find $l 4999]
puts [find $l -5]
# The value of the return is a sum in a register.
proc firstOver {n limit} {
    set s 0
    for {set i 0} {$i < $n} {incr i} {
        incr s $i
        if {$s > $limit} { return [expr {$s * 2 + $i}] }
    }
    return [list none $s]
}
puts [firstOver 100000 50000000]
puts [firstOver 100 50000000]
# A double in a register.
proc halve {x} {
    set n 0
    while 1 {
        set x [expr {$x / 2.0}]
        incr n
        if {$x < 1e-6} { return [list $n $x] }
    }
}
puts [halve 1e9]
# A return from an inner loop.
proc pair {n target} {
    for {set i 0} {$i < $n} {incr i} {
        for {set j 0} {$j < $n} {incr j} {
            if {$i * $j == $target} { return "$i $j" }
        }
    }
    return none
}
puts [pair 400 39601]
puts [pair 50 7919]
# A return of a slot that the loop changed, and a write through upvar.
proc count {name n} {
    upvar 1 $name c
    for {set i 0} {$i < $n} {incr i} {
        incr c
        if {$c % 1000 == 999} { return $c }
    }
    return done
}
set k 0
puts [list [count k 5000] $k]
# A return inside catch in the loop, and a return with options.
proc caught {n} {
    set r {}
    for {set i 0} {$i < $n} {incr i} {
        if {$i == $n - 1} {
            return -code ok $i
        }
    }
}
puts [caught 3000]
proc viaCatch {n} {
    for {set i 0} {$i < $n} {incr i} {
        if {$i == 2500} { return $i }
    }
}
puts [catch {viaCatch 3000} m]-$m
