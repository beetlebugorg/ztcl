# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# Differential test: tier 2 of whole proc bodies (docs/dev/tier2-procs.md).
# Hot recursive procs on integers, then each deopt point: an argument of
# another kind, a result of another kind, an error deep in a recursion,
# and the level limit.
proc fib {n} {
    if {$n < 2} { return $n }
    return [expr {[fib [expr {$n - 1}]] + [fib [expr {$n - 2}]]}]
}
proc tak {x y z} {
    if {$y >= $x} { return $z }
    return [tak [tak [expr {$x - 1}] $y $z] [tak [expr {$y - 1}] $z $x] [tak [expr {$z - 1}] $x $y]]
}
proc ack {m n} {
    if {$m == 0} { return [expr {$n + 1}] }
    if {$n == 0} { return [ack [expr {$m - 1}] 1] }
    return [ack [expr {$m - 1}] [ack $m [expr {$n - 1}]]]
}
puts [fib 20]
puts [tak 18 12 6]
puts [ack 2 9]
# An argument of another kind: a double, then a string.
puts [fib 12.0]
puts [fib 10]
puts [catch {fib abc} msg]
# A result of another kind: the leaf gives a string at times.
proc walk {n tag} {
    if {$n == 0} { return $tag }
    return [walk [expr {$n - 1}] $tag]
}
for {set i 0} {$i < 50} {incr i} { set w [walk 20 $i] }
puts $w
puts [walk 5 done]
# A result that overflows to a big integer.
proc pow2 {n} {
    if {$n == 0} { return 1 }
    return [expr {[pow2 [expr {$n - 1}]] * 2}]
}
puts [pow2 40]
puts [pow2 70]
puts [pow2 62]
# An error deep in a recursion, with its errorInfo.
set ::fail 0
proc boom {n} {
    if {$n == 0} {
        if {$::fail} { error "deep error" }
        return 0
    }
    return [expr {[boom [expr {$n - 1}]] + 1}]
}
for {set i 0} {$i < 50} {incr i} { boom 10 }
puts [boom 10]
set ::fail 1
puts [catch {boom 3} msg]
puts $msg
puts [join [lrange [split $::errorInfo \n] 0 3] \n]
set ::fail 0
puts [boom 4]
# The level limit inside a hot recursion.
proc down {n} {
    return [expr {[down [expr {$n + 1}]] + 1}]
}
puts [catch {down 0} msg]
puts $msg
# A redefined proc in the middle of a recursion.
proc count {n} {
    if {$n == 0} { return 0 }
    return [expr {[count [expr {$n - 1}]] + 1}]
}
for {set i 0} {$i < 50} {incr i} { count 10 }
proc change {} { proc count {n} { return 100 } }
proc count2 {n} {
    if {$n == 5} { change }
    if {$n == 0} { return 0 }
    return [expr {[count2 [expr {$n - 1}]] + 1}]
}
puts [count2 8]
puts [count 3]
