# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# jit-diff-flags: --allow event
# Differential test: vwait waits for a write that compiled code makes
# in an event script: set, incr, lappend, append, lset, dict set, and an
# element of an array, from a proc with global and from upvar. Loops in
# the event scripts run while vwait waits. A trace that a script adds
# during the wait still runs (ztcl#2483).
proc work {n} {
    set s 0
    for {set i 0} {$i < $n} {incr i} { incr s [expr {$i * 2}] }
    return $s
}
proc viaSet {} { global done; set done [work 100] }
proc viaIncr {} { global count; for {set i 0} {$i < 3} {incr i} { incr count } }
proc viaLappend {} { global items; foreach x {a b c} { lappend items $x } }
proc viaAppend {} { global text; append text [work 10] - }
proc viaLset {} { global row; lset row 1 [work 5] }
proc viaDict {} { global d; dict set d k [work 3] }
proc viaElem {} { global a; set a(x) [work 4] }
proc viaUpvar {name} { upvar #0 $name v; set v [work 6] }
set out {}
after 0 viaSet
vwait done
lappend out set:$done
set count 0
after 0 viaIncr
vwait count
lappend out incr:$count
set items {}
after 0 viaLappend
vwait items
lappend out lappend:$items
set text ""
after 0 viaAppend
vwait text
lappend out append:$text
set row {1 2 3}
after 0 viaLset
vwait row
lappend out lset:$row
set d {}
after 0 viaDict
vwait d
lappend out dict:$d
after 0 viaElem
vwait a(x)
lappend out elem:$a(x)
after 0 {viaUpvar up}
vwait up
lappend out upvar:$up
set seen {}
proc watch {args} { lappend ::seen [lindex $args 0] }
after 0 {
    trace add variable ::w write watch
    proc loop {} { global w; for {set i 0} {$i < 3} {incr i} { set w $i } }
    loop
}
vwait w
lappend out trace:$w:$seen
foreach line $out { puts $line }
