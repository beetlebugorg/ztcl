# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# Tenant acme: sort 50,000 numbers from the fixed-seed random source.
expr {srand(7)}
set l {}
for {set i 0} {$i < 50000} {incr i} { lappend l [expr {int(rand() * 1000000)}] }
set s [lsort -integer $l]
list [lindex $s 0] [lindex $s end]
