# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# Differential test: lappend to a list that its cell owns, in a loop of
# tier 2, with an lset after it, and a copy of the list that must not
# change (#2560).
proc rows {n m} {
    set total 0
    set keep {}
    for {set i 0} {$i < $n} {incr i} {
        set row {}
        for {set j 0} {$j < $m} {incr j} {
            lappend row [expr {$i * $j}]
        }
        lset row 0 x$i
        if {$i == 1} { set keep $row }
        incr total [llength $row]
    }
    return [list $total $row $keep]
}
proc grow {} {
    set l {a b}
    for {set i 0} {$i < 40} {incr i} {
        lappend l $i
        if {$i == 20} { set view $l }
    }
    lset l 0 z
    return [list [llength $l] [lindex $l 0] [llength $view] [lindex $view 0] [lindex $l end]]
}
puts [rows 50 30]
puts [rows 3 5]
puts [grow]
puts [grow]
