# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# Differential test: `global` with literal plain names in a proc links
# each slot to the global variable with no search of the frame. Each
# other form, and each error, gives the result of the general command.
set g1 1
set g2 two
proc reads {} {
    global g1 g2
    return [list $g1 $g2]
}
proc writes {n} {
    global g1 fresh
    for {set i 0} {$i < $n} {incr i} {
        global g1
        incr g1
        lappend fresh $i
    }
    return $g1
}
puts [reads]
puts [writes 5]
puts [list $g1 $fresh [info exists fresh]]
proc counter {} {
    global count
    incr count
}
set count 0
for {set i 0} {$i < 10} {incr i} { counter }
puts $count
proc local_first {} {
    set g1 local
    global g1
}
puts [catch local_first msg]
puts $msg
proc twice {} {
    global g2 g2
    set g2
}
puts [twice]
proc after_upvar {} {
    upvar 0 other g1
    global g1
    return $g1
}
puts [after_upvar]
proc arr {} {
    global ga
    set ga(x) 1
    set ga(y) 2
    return [lsort [array names ga]]
}
puts [arr]
puts [lsort [array names ga]]
proc traced {} {
    global tv
    set tv 3
}
set log {}
trace add variable tv write {apply {{n i o} {lappend ::log w}}}
traced
traced
puts $log
namespace eval ns {
    proc nsglobal {} {
        global g1
        return $g1
    }
}
puts [ns::nsglobal]
proc result {} {
    set r [global g1]
    return [list $r [string length $r]]
}
puts [result]
proc early {} {
    global g2
    return $g2
}
puts [early]
rename global real_global
proc global {args} { lappend ::calls $args; uplevel 1 [list real_global {*}$args] }
proc renamed {} {
    global g2
    return $g2
}
puts [renamed]
puts [renamed]
puts [early]
puts $calls
rename global {}
rename real_global global
puts [reads]
proc errpath {} {
    set e [catch {
        global g1
        set g1(x) 1
    } m]
    list $e $m
}
puts [errpath]
