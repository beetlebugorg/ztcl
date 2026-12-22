# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# Differential test: `sqrt` and the arithmetic of doubles on the stack,
# which tier 1 computes inline, and the values that go to the helper: a
# negative value, a NaN, text, a large integer, and an overflow (#2528).
proc root {x} { return [expr {sqrt($x)}] }
proc ops {x y} {
    set r {}
    lappend r [catch {expr {sqrt($x) + $y}} m] $m
    lappend r [catch {expr {$y - sqrt($x)}} m] $m
    lappend r [catch {expr {sqrt($x) * sqrt($y)}} m] $m
    lappend r [catch {expr {sqrt($x) / sqrt($y)}} m] $m
    lappend r [catch {expr {($x + 0) + ($y + 0)}} m] $m
    lappend r [catch {expr {($x + 0) * ($y + 0)}} m] $m
    return $r
}
proc loop {n s} {
    for {set i 0} {$i < $n} {incr i} { set s [expr {$s + sqrt($i)}] }
    return $s
}
set vals [list 0 1 2 -1 0.0 -0.0 2.25 -2.25 4.9e-324 1e308 Inf -Inf NaN \
    9007199254740993 9223372036854775807 -9223372036854775808 \
    9223372036854775808 0x10 " 9 " "" abc {1 2}]
# The text of a number, and the number itself: an integer, a double, or a
# large integer.
proc number {x} {
    if {[catch {expr {$x + 0}} n]} { return $x }
    return $n
}
foreach a $vals {
    foreach x [list $a [number $a]] {
        for {set k 0} {$k < 3} {incr k} {
            set e [catch {root $x} m o]
            puts "sqrt <$x>: $e $m [expr {$e ? [dict get $o -errorcode] : {}}]"
        }
    }
    foreach b {0 2 -1 -0.0 2.25 Inf NaN 9007199254740993 abc} {
        puts "<$a> <$b>: [ops [number $a] [number $b]]"
    }
}
foreach s {0 0.5 9223372036854775807 text} { puts [catch {loop 200 $s} m]:$m }
set s 0
for {set i 0} {$i < 200} {incr i} { set s [expr {$s + sqrt($i)}] }
puts $s
