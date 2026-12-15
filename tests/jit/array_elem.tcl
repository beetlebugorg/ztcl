# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# Differential test: `$a($i)` in a proc, in words and in expr: integer,
# text, and joined indexes, a global array, an upvar array, a missing
# element, a scalar, a missing variable, and a read trace (#2487).
proc sum {n} {
    for {set i 0} {$i < $n} {incr i} {set a($i) [expr {$i * 3}]}
    set s 0
    for {set i 0} {$i < $n} {incr i} {set s [expr {$s + $a($i) + 1}]}
    set k 2
    set a(x2) X
    set a(2,3) P
    set j 3
    return [list $s $a($k) $a(x$k) "<$a($k,$j)>" $a([expr {$n - 1}])]
}
puts [sum 10]
set G(1) one
set G(b) bee
proc glob {} {global G; set i 1; return [list $G($i) $G(b) [expr {$G($i) eq "one"}]]}
puts [glob]
proc up {name} {upvar 1 $name arr; set k b; return $arr($k)}
puts [up G]
proc missing {} {set a(1) 1; set k 2; return $a($k)}
puts [catch missing m]:$m
proc scalar {} {set a 1; set k 2; return $a($k)}
puts [catch scalar m]:$m
proc none {} {set k 2; return $b($k)}
puts [catch none m]:$m
proc traced {} {
    array set t {1 one 2 two}
    trace add variable t read {apply {{n i op} {puts "read $n $i"}}}
    set k 2
    return [list $t($k) [expr {$t(1) eq "one"}]]
}
puts [traced]
proc neg {} {set a(-1) m; set a(01) z; set i -1; set j 01; return [list $a($i) $a($j)]}
puts [neg]
