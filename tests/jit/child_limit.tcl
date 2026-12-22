# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# jit-diff-flags: --allow interp --test-commands
#
# A child with a heap of its own stops at its memory limit at one
# step with the JIT and without it, whatever garbage the parent makes
# (ztcl#2569). A stop at another step changes the output.

testchildheap 1

proc grow {c n junk} {
    for {set i 0} {$i < 20000} {incr i} {
        if {$junk} {set j [lrepeat 50 [string repeat x [expr {$junk + $i % 7}]]]}
        if {[catch {$c eval [list step $n]} m]} {return "$i $m"}
    }
    return none
}

foreach junk {0 100 5000} {
    interp create -safe c
    c eval {
        set l {}
        proc step {n} {
            global l
            for {set k 0} {$k < 5} {incr k} {
                lappend l [string repeat y [expr {$n + $k}]]
            }
            if {[llength $l] % 3 == 0} {set l [lrange $l 1 end]}
            llength $l
        }
    }
    interp limit c memory -value 500000
    puts "[grow c 40 $junk]"
    interp limit c memory -value {}
    puts [c eval {llength $l}]
    interp delete c
}
