# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# jit-diff-flags: --allow event
# Differential test (ztcl#1321): a catch, try, or uplevel whose body
# yields, with the resume from a deeper or a shallower level, from a
# timer of the event loop or a direct call.
proc show {args} { puts $args }
# 1. catch, resume deeper (from a proc inside vwait).
proc b1 {} {set r [catch {yield a; info level} e]; show b1 $r $e [info level]; set ::d1 1}
proc w1 {} {vwait ::d1}
coroutine c1 b1; after 1 c1; w1
# 2. try with an error after the resume.
proc b2 {} {try {yield; error boom} on error {m o} {show b2 $m [dict get $o -errorinfo]}; set ::d2 1}
proc w2 {} {proc w2b {} {vwait ::d2}; w2b}
coroutine c2 b2; after 1 c2; w2
# 3. uplevel inside the catch.
proc b3 {} {set x 5; catch {uplevel 1 {set y 1}; yield; set x [expr {$x + 1}]} e; show b3 $e $x; set ::d3 1}
coroutine c3 b3; after 1 c3; vwait ::d3
# 4. nested catch, error from inside after the resume.
proc b4 {} {catch {catch {yield; error inner} m; show b4in $m; error outer} m2; show b4out $m2 $::errorInfo; set ::d4 1}
proc deep {n} {if {$n > 0} {deep [expr {$n - 1}]} else {vwait ::d4}}
coroutine c4 b4; after 1 c4; deep 5
# 5. resume shallower: yield deep in procs of the coroutine, resume at top.
proc in5 {n} {if {$n > 0} {catch {in5 [expr {$n - 1}]} e; return $e} else {yield x; return [info level]}}
proc b5 {} {show b5 [in5 3]; set ::d5 1}
proc start5 {} {coroutine c5 b5}
proc deeper5 {} {start5}
deeper5; c5
# 6. resumed by direct calls at two depths, then a break out of a catch.
proc b6 {} {foreach i {1 2 3} {set r [catch {yield $i; if {$i == 2} break} e]; show b6 $i $r}; set ::d6 1}
coroutine c6 b6
proc r6 {} {c6}
r6; c6; puts done6
# 7. return code across the yield.
proc b7 {} {set r [catch {yield; return -code continue z} e o]; show b7 $r $e [dict get $o -code]}
coroutine c7 b7; proc r7 {} {proc r7b {} {c7}; r7b}; r7
puts end
