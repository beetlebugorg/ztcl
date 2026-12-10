# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# The fix of over-limit.tcl: foreach has no index to forget.
# Use: ztcl --compute 1000000 --report over-limit-fixed.tcl
proc countWords {lines} {
    set n 0
    foreach line $lines {
        incr n [llength $line]
    }
    return $n
}
puts "words: [countWords {{one two} {} {three four five}}]"
