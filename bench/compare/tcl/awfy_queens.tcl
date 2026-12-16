# Are We Fast Yet: Queens. Solves the eight queens problem ten times by
# backtracking. The state is four global lists of flags. The result is
# 1 when each solve finds a solution.
# A port of Queens of the Are We Fast Yet suite (Marr, Daloze, and Mössenböck, DLS 2016).
# License: MIT, see licenses/awfy-MIT.txt.
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

set iterations [expr {$argc > 0 ? [lindex $argv 0] : 1000}]

proc getRowColumn {r c} {
    global freeRows freeMaxs freeMins
    expr {[lindex $freeRows $r] && [lindex $freeMaxs [expr {$c + $r}]] \
          && [lindex $freeMins [expr {$c - $r + 7}]]}
}

proc setRowColumn {r c v} {
    global freeRows freeMaxs freeMins
    lset freeRows $r $v
    lset freeMaxs [expr {$c + $r}] $v
    lset freeMins [expr {$c - $r + 7}] $v
}

proc placeQueen {c} {
    global queenRows
    for {set r 0} {$r < 8} {incr r} {
        if {[getRowColumn $r $c]} {
            lset queenRows $r $c
            setRowColumn $r $c 0
            if {$c == 7} { return 1 }
            if {[placeQueen [expr {$c + 1}]]} { return 1 }
            setRowColumn $r $c 1
        }
    }
    return 0
}

proc queens {} {
    global freeRows freeMaxs freeMins queenRows
    set freeRows [lrepeat 8 1]
    set freeMaxs [lrepeat 16 1]
    set freeMins [lrepeat 16 1]
    set queenRows [lrepeat 8 -1]
    placeQueen 0
}

proc benchmark {} {
    set result 1
    for {set i 0} {$i < 10} {incr i} {
        set result [expr {$result && [queens]}]
    }
    return $result
}

for {set i 0} {$i < $iterations} {incr i} {
    set result [benchmark]
    if {$result != 1} { error "Queens: wrong result $result" }
}
puts "Queens $result ok"
