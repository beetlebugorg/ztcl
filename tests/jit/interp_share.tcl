# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# jit-diff-flags: --allow interp
# Differential test: a string that goes into a child interpreter and back
# keeps its text in both, after an append on each side, a collection,
# and the delete of the child (#2473).
set c [interp create]
interp eval $c {proc keep {s} {set ::kept $s; string length $s}}
interp eval $c {proc grow {s} {append s -child; return $s}}
set page [string repeat "<p>text</p>" 500]
set n 0
for {set i 0} {$i < 50} {incr i} {
    incr n [interp eval $c [list keep $page]]
}
puts $n
set back [interp eval $c [list grow $page]]
append page -parent
puts [string range $back end-20 end]
puts [string range $page end-20 end]
puts [string length [interp eval $c {set ::kept}]]
set big {}
for {set i 0} {$i < 20000} {incr i} { lappend big [string repeat x 20]$i }
unset big
set kept [interp eval $c {set ::kept}]
puts [string range $kept 0 10][string length $kept]
interp delete $c
puts [string length $kept][string length $back]
set c2 [interp create]
puts [$c2 eval {string toupper hello}][$c2 eval [list string length $page]]
interp delete $c2
