# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# A value that is too large is an error that `catch` catches, also from
# compiled code (#2616).
proc len {} {
    set l [lseq 20000000]
    string length $l
}
set n 0
for {set i 0} {$i < 2000} {incr i} {
    if {[catch {len} m]} {incr n}
}
puts "$n $m"
