# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# Tier 2 drops the bounds check of `lindex $l $i` when `i` is the counter
# of the loop (#2450): an index in range, a bound past the list, a list
# that the loop writes, a bound that the loop writes, a negative start,
# a literal bound, and a list that is not a list.
proc inr {l n} { set s 0; for {set i 0} {$i < $n} {incr i} { incr s [lindex $l $i] }; set s }
proc lit {l} { set s 0; for {set i 0} {$i < 40} {incr i} { append s [lindex $l $i] , }; set s }
proc gt {l n} { set s 0; for {set i 0} {$n > $i} {incr i} { incr s [lindex $l $i] }; set s }
proc past {l n} { set s 0; for {set i 0} {$i < $n} {incr i} { append s [lindex $l $i] x }; set s }
proc wr {l n} { set s {}; for {set i 0} {$i < $n} {incr i} { append s [lindex $l $i] ,; if {$i == 5} {lappend l 9; set l [lrange $l 0 3]} }; set s }
proc wn {l n} { set s {}; for {set i 0} {$i < $n} {incr i} { append s [lindex $l $i] ,; if {$i == 3} {set n 100} }; set s }
proc neg {l n} { set s {}; for {set i -3} {$i < $n} {incr i} { append s [lindex $l $i] x }; set s }
proc after {l n} { set s 0; for {set i 0} {$i < $n} {incr i} { incr i 0; append s [lindex $l $i] x; }; set s }
proc str {l n} { set s {}; for {set i 0} {$i < $n} {incr i} { append s [lindex $l $i] }; set s }
proc twice {l n} { set s 0; for {set i 0} {$i < $n} {incr i} { incr s [lindex $l $i]; incr s [lindex $l $i] }; set s }
set big {}
for {set k 0} {$k < 3000} {incr k} { lappend big $k }
puts [inr $big 3000]
puts [inr $big 10]
puts [inr $big 0]
puts [lit $big]
puts [lit {1 2 3}]
puts [gt $big 3000]
puts [catch {inr {1 2 3} 3000} m]
puts [past {a b c} 3000]
puts [past $big 3500]
puts [wr {1 2 3 4 5 6 7 8} 8]
puts [wn {1 2 3 4 5 6 7 8} 8]
puts [neg $big 20]
puts [after {1 2 3 4} 4]
puts [str "a b c d e f" 6]
puts [str "a b c d e f" 10]
puts [twice $big 3000]
puts [catch {inr 5 5} m]
puts [catch {inr "\{" 3} m]
for {set r 0} {$r < 3} {incr r} { puts [inr $big [expr {3000 - $r}]]; puts [past [lrange $big 0 2999] [expr {2990 + 20 * $r}]] }
