# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# Sorts 300,000 integers: random, then in order, then in reverse.
expr {srand(1)}
set l {}
for {set i 0} {$i < 300000} {incr i} { lappend l [expr {int(rand() * 1000000000)}] }
set s [lsort -integer $l]
set r [lsort -integer -decreasing $l]
lsort -integer $s
lsort -integer $r
puts [lindex $s 0]
