# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# Sorts 300,000 reals, increasing and decreasing.
expr {srand(2)}
set l {}
for {set i 0} {$i < 300000} {incr i} { lappend l [expr {rand() * 2000 - 1000}] }
lsort -real $l
puts [lindex [lsort -real -decreasing $l] end]
