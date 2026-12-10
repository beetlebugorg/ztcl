# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# Differential test: dict get with a path of keys through dicts in text.
# Each level keeps its string form, with its spaces and its key that
# comes twice, as in Tcl.
set d "a {x  1   y {p  q}}  b 2"
puts [dict get $d a y p]
puts [list $d]
puts [dict get $d a]
set e "a {x 1 x 2} b 3"
puts [dict get $e a x]; puts [dict get $e a]; puts [list $e]
set f "a {x 1 y} b 3"
puts [catch {dict get $f a x} m]; puts $m; puts [dict get $f a]
set g "a {k {m  n}} b 1"
proc p {g} { set r [dict get $g a k m]; list $r $g [dict get $g a] }
puts [p $g]; puts [p $g]
set h [dict create a [string range "x  1" 0 end]]
puts [dict get $h a x]; puts [dict get $h a]; puts $h
puts [catch {dict get $d a zz} m]; puts $m
puts [catch {dict get $d a x q} m]; puts $m
# Bytes, as from a file read in binary mode.
set b [binary format a* "a {x  1 y {p \xe9}} b 2"]
proc q {b} { list [dict get $b a y p] [dict get $b a x] [string length $b] $b }
puts [q $b]; puts [q $b]
puts [string length [dict get $b a]]
set n 0
foreach k {x y x} { if {[dict exists $b a $k]} { incr n } }
puts $n
