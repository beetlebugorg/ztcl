# Are We Fast Yet: Storage. Builds a tree of depth 7 with 4 children at
# each node and lists of random length at the leaves. The result is the
# count of nodes, 5461 for each run.
# A port of Storage of the Are We Fast Yet suite (Marr, Daloze, and Mössenböck, DLS 2016).
# License: MIT, see licenses/awfy-MIT.txt.
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

set iterations [expr {$argc > 0 ? [lindex $argv 0] : 1000}]

set seed 74755
proc nextRandom {} {
    global seed
    set seed [expr {(($seed * 1309) + 13849) & 65535}]
}

proc buildTreeDepth {depth} {
    global count
    incr count
    if {$depth == 1} {
        return [lrepeat [expr {[nextRandom] % 10 + 1}] {}]
    }
    set arr {}
    for {set i 0} {$i < 4} {incr i} {
        lappend arr [buildTreeDepth [expr {$depth - 1}]]
    }
    return $arr
}

proc benchmark {} {
    global seed count
    set seed 74755
    set count 0
    buildTreeDepth 7
    return $count
}

for {set i 0} {$i < $iterations} {incr i} {
    set result [benchmark]
    if {$result != 5461} { error "Storage: wrong result $result" }
}
puts "Storage $result ok"
