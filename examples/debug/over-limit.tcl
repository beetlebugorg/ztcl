# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# A script that runs over its compute limit. The loop of countWords
# skips an empty line with continue, before the incr of its index, so
# at the first empty line the loop does not end.
# Use: ztcl --compute 1000000 --report over-limit.tcl
# over-limit-fixed.tcl has the fix.
proc countWords {lines} {
    set n 0
    set i 0
    while {$i < [llength $lines]} {
        set line [lindex $lines $i]
        if {$line eq ""} continue
        incr n [llength $line]
        incr i
    }
    return $n
}
puts "words: [countWords {{one two} {} {three four five}}]"
