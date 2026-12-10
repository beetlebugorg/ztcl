# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# Sorts 200,000 short words as strings, with no case, and as a dictionary.
expr {srand(3)}
set l {}
for {set i 0} {$i < 200000} {incr i} { lappend l [format %x%c [expr {int(rand() * 100000000)}] [expr {65 + int(rand() * 26)}]] }
lsort $l
lsort -nocase $l
puts [lindex [lsort -dictionary $l] 0]
