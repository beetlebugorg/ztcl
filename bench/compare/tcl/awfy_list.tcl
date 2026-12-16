# Are We Fast Yet: List. Lists of 15, 10, and 6 elements go through the
# recursive Takeuchi function "tail". An element is a pair {value next},
# and the empty list is the empty string. The result is the length of
# the list that "tail" returns, 10 for each run.
# A port of List of the Are We Fast Yet suite (Marr, Daloze, and Mössenböck, DLS 2016).
# License: MIT, see licenses/awfy-MIT.txt.
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

set iterations [expr {$argc > 0 ? [lindex $argv 0] : 1500}]

proc makeList {length} {
    if {$length == 0} { return {} }
    list $length [makeList [expr {$length - 1}]]
}

proc listLength {x} {
    set n 0
    while {$x ne {}} {
        incr n
        set x [lindex $x 1]
    }
    return $n
}

proc isShorterThan {x y} {
    set xTail $x
    set yTail $y
    while {$yTail ne {}} {
        if {$xTail eq {}} { return 1 }
        set xTail [lindex $xTail 1]
        set yTail [lindex $yTail 1]
    }
    return 0
}

proc tail {x y z} {
    if {[isShorterThan $y $x]} {
        return [tail [tail [lindex $x 1] $y $z] \
                     [tail [lindex $y 1] $z $x] \
                     [tail [lindex $z 1] $x $y]]
    }
    return $z
}

proc benchmark {} {
    listLength [tail [makeList 15] [makeList 10] [makeList 6]]
}

for {set i 0} {$i < $iterations} {incr i} {
    set result [benchmark]
    if {$result != 10} { error "List: wrong result $result" }
}
puts "List $result ok"
