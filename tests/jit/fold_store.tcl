# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# Differential test: a `set` of an operator on variables on plain cells,
# on cells with a trace, on links of `upvar`, on an array, and in a
# script outside a proc (#2472).
proc plain {n} {
    set s 0
    set t 0
    set l {}
    set a ""
    for {set i 0} {$i < $n} {incr i} {
        set s [expr {$s + $i}]
        set t [expr {$i * 3}]
        incr s $t
        lappend l $t
        append a $i,
    }
    return [list $s $t [llength $l] [string length $a]]
}
puts [plain 50]
proc traced {n} {
    set log {}
    set s 0
    trace add variable s write [list apply {{args} {upvar 1 log log; lappend log w}}]
    for {set i 0} {$i < $n} {incr i} {
        set s [expr {$s + $i}]
        set s [expr {$s - 1}]
    }
    return [list $s [llength $log]]
}
puts [traced 10]
proc linked {n} {
    upvar 1 g g
    for {set i 0} {$i < $n} {incr i} {
        set g [expr {$g + $i}]
        set g [expr {$g * 2}]
    }
    return $g
}
set g 1
puts [linked 8]
puts $g
proc reject {} {
    set s 1
    trace add variable s write {apply {{args} {error nope}}}
    set i 2
    list [catch {set s [expr {$s + $i}]} m] $m $s
}
puts [reject]
proc arr {} {
    array set s {a 1}
    set i 2
    list [catch {set s [expr {$i + $i}]} m] $m
}
puts [arr]
set s 0
for {set i 0} {$i < 20} {incr i} {
    set s [expr {$s + $i}]
    set s [expr {$s - 1}]
    incr s $i
}
puts $s
