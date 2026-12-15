# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# Differential test: a slot whose kind changes in a loop changes the
# kind of the next slot of a chain on the next pass. The plan of tier 2
# runs again for each slot of the chain.
proc chain {n} {
    set a 1
    set b 2
    set c 3
    set d 4
    set s 0
    for {set i 0} {$i < $n} {incr i} {
        set d $c
        set c $b
        set b $a
        set a [expr {$i * 0.5}]
        incr s $i
    }
    return [list $a $b $c $d $s]
}
puts [chain 3000]
puts [chain 2]
proc strings {n} {
    set a 1
    set b 2
    set s 0
    for {set i 0} {$i < $n} {incr i} {
        set b $a
        set a "x$i"
        incr s
    }
    return [list $a $b $s]
}
puts [strings 3000]
