# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# Differential test: set a($i) in a proc with an integer index: new and
# old keys, negative and wide integers, a text index of the same digits,
# the order of the keys, and the result of set (#2487).
proc fill {n} {
    for {set i 0} {$i < $n} {incr i} { set a($i) [expr {$i * $i}] }
    for {set i 0} {$i < $n} {incr i 2} { set a($i) [expr {$a($i) + 1}] }
    set k -7
    set r [set a($k) neg]
    set big 123456789012345
    set a($big) wide
    set a(01) text
    set j 1
    set a([expr {$j + 0}]) one
    list $r [lsort [array names a]] [lsort -integer [lmap {k v} [array get a] {if {[string is integer -strict $v]} {set v} else continue}]] $a(1) $a(01) $a(-7)
}
puts [fill 6]
proc globalArr {} {
    global G
    foreach i {3 1 2} { set G($i) [incr G(n)] }
    lsort -stride 2 [array get G]
}
set G(n) 0
puts [globalArr]
