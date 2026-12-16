# Are We Fast Yet: Permute. Makes each permutation of 6 elements by
# swaps. The result is the count of calls of permute, 8660 for each run.
# A port of Permute of the Are We Fast Yet suite (Marr, Daloze, and Mössenböck, DLS 2016).
# License: MIT, see licenses/awfy-MIT.txt.
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

set iterations [expr {$argc > 0 ? [lindex $argv 0] : 1000}]

proc swap {i j} {
    global v
    set tmp [lindex $v $i]
    lset v $i [lindex $v $j]
    lset v $j $tmp
}

proc permute {n} {
    global count
    incr count
    if {$n != 0} {
        set n1 [expr {$n - 1}]
        permute $n1
        for {set i $n1} {$i >= 0} {incr i -1} {
            swap $n1 $i
            permute $n1
            swap $n1 $i
        }
    }
}

proc benchmark {} {
    global count v
    set count 0
    set v [lrepeat 6 0]
    permute 6
    return $count
}

for {set i 0} {$i < $iterations} {incr i} {
    set result [benchmark]
    if {$result != 8660} { error "Permute: wrong result $result" }
}
puts "Permute $result ok"
