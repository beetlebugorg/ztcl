# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# Differential test: tier 2 compiles a loop with a `foreach` inside it,
# and the loop of `lmap`. The state of the inner loop and the list of
# `lmap` stay in the value stack, and helper calls run them.
proc rows {n} {
    set row {1 2 3 4 5}
    set s 0
    for {set i 0} {$i < $n} {incr i} {
        foreach x $row { incr s [expr {$x * $i}] }
    }
    return $s
}
puts [rows 3000]
proc pairs {n} {
    set a {1 2 3}
    set b {10 20 30 40}
    set s 0
    for {set i 0} {$i < $n} {incr i} {
        foreach x $a y $b { if {$y ne ""} { incr s $y } ; if {$x ne ""} { incr s $x } }
    }
    return $s
}
puts [pairs 3000]
# The item of the inner loop is not an integer on one pass.
proc mixed {n} {
    set s 0
    set row {1 2 3}
    for {set i 0} {$i < $n} {incr i} {
        if {$i == $n / 2} { set row {1 x 3} }
        foreach x $row { if {[string is integer $x]} { incr s $x } else { append t $x } }
    }
    return [list $s [string length $t]]
}
puts [mixed 3000]
# A break and a continue in the inner loop, and a return from it.
proc stops {n} {
    set s 0
    for {set i 0} {$i < $n} {incr i} {
        foreach x {1 2 3 4 5 6} {
            if {$x == 2} continue
            if {$x == 5} break
            incr s $x
        }
    }
    return $s
}
puts [stops 3000]
proc findIn {n} {
    for {set i 0} {$i < $n} {incr i} {
        foreach x {3 5 7} { if {$i * $x == 2793} { return "$i $x" } }
    }
    return none
}
puts [findIn 3000]
# lmap with an integer body, with continue and break.
proc squares {n} {
    set l {}
    for {set i 0} {$i < $n} {incr i} { lappend l $i }
    set r [lmap x $l { expr {$x * $x} }]
    return [list [llength $r] [lindex $r end] [tcl::mathop::+ {*}$r]]
}
puts [squares 3000]
proc evens {n} {
    set l {}
    for {set i 0} {$i < $n} {incr i} { lappend l $i }
    set r [lmap x $l { if {$x % 2} continue; if {$x > 2500} break; set x }]
    return [list [llength $r] [lindex $r end]]
}
puts [evens 3000]
# lmap inside a loop, and a foreach inside lmap.
proc grid {n} {
    set out 0
    for {set i 0} {$i < $n} {incr i} {
        set r [lmap x {1 2 3} { set t 0; foreach y {1 2} { incr t [expr {$x * $y}] }; set t }]
        incr out [tcl::mathop::+ {*}$r]
    }
    return $out
}
puts [grid 3000]
# A double item, and an error in the inner loop.
proc dsum {n} {
    set s 0.0
    for {set i 0} {$i < $n} {incr i} {
        foreach x {0.5 1.5} { set s [expr {$s + $x}] }
    }
    return $s
}
puts [dsum 3000]
proc bad {n} {
    set s 0
    for {set i 0} {$i < $n} {incr i} {
        foreach x {1 2} { incr s $x; if {$i == 2000} { error "at $s" } }
    }
}
puts [catch {bad 3000} m]-$m
