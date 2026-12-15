# Tests of control flow, moved from src/tests.zig (ztcl#1682).
# The format and the options of `test` are at the top of src/testhost.zig.
# A name with /N is case N of the Zig test with that name.

test {control flow/1} {if {1} {set x a} else {set x b}} a
test {control flow/2} {if 0 {set x a} elseif 1 {set x c} else {set x b}} c
test {control flow/3} {if {0} then {set x a} {set x b}} b
test {control flow/4} {if 0 {set x a}} {}
test {control flow/5} {set s 0; set i 0; while {$i < 5} {incr s $i; incr i}; set s} 10
test {control flow/6} {set s 0; for {set i 0} {$i < 5} {incr i} {if {$i == 3} continue; incr s $i}; set s} 7
test {control flow/7} {set s 0; for {set i 0} {$i < 5} {incr i} {if {$i == 3} break; incr s $i}; set s} 3
test {control flow/8} {set r {}; foreach x {a b c} {lappend r $x$x}; set r} {aa bb cc}
test {control flow/9} {set r {}; foreach {x y} {1 2 3 4 5} {lappend r $x-$y}; set r} {1-2 3-4 5-}
test {control flow/10} {set r {}; foreach x {1 2} y {a b c} {lappend r $x$y}; set r} {1a 2b c}
test {control flow/11} {lmap x {1 2 3} {expr {$x * $x}}} {1 4 9}
test {control flow/12} {lmap x {1 2 3 4} {if {$x % 2} continue; set x}} {2 4}
test {control flow/13} {switch b {a {set r 1} b {set r 2} default {set r 3}}} 2
test {control flow/14} {switch z a {set r 1} default {set r 3}} 3
test {control flow/15} {switch a {a - b {set r ab} c {set r c}}} ab
test {control flow/16} {switch -glob abc {a* {set r glob} default {set r no}}} glob
test {control flow/17} {switch x {a {set r 1}}} {}
test {control flow/18} {while 1 {}} -error {compute limit reached} -limit 100000 -notclsh {a compute limit}
test {control flow/19} {catch {while 1 {}}} -error {compute limit reached} -limit 100000 -notclsh {a compute limit}
test {control flow/20} {proc f {} {f2}; proc f2 {} {catch {while 1 {}}}; f} -error {compute limit reached} -limit 100000 -notclsh {a compute limit}
# A busy trace of the whole array blocks its own trace (the second w is the
# write of z, not a repeat), not the traces of
# an element, as tclTrace.c TclCallVarTraces does (#2222).
test {control flow/etrace element traces run inside a busy array trace} {proc ew {args} {lappend ::lg w; set ::ea(x) 5}; proc ee {args} {lappend ::lg e}; set ::lg {}; array set ::ea {x 1}; trace add variable ::ea(x) write ee; trace add variable ::ea write ew; set ::ea(z) 1; set ::lg} {w w e}
test {control flow/etrace a loop clears the break trace} {proc lp {} {foreach i {1 2} {break}; foreach i {1 2} {continue}; set k 0; while 1 {if {[incr k] > 2} break}; return $k}; lp} 3

# ztcl#2222: a whole array trace that runs hides the array traces from the element accesses inside it.
test {the traces of an array stay off for an element inside them/1} {set log {}; array set a {x 1}; proc w {n i op} {global log; lappend log "w $n $i $op"; catch {set ::a(x)}}; proc e {n i op} {global log; lappend log "e $n $i $op"}; trace add variable a {read write unset array} w; trace add variable a(x) read e; array set a {x 3}; set log} {{w a  array} {e ::a x read} {w a x write}}
test {the traces of an array stay off for an element inside them/2} {set log {}; set a(y) 1; unset a; set log} {{w a y write} {w ::a x read} {w a  unset}} -setup {array set a {x 1}; proc w {n i op} {global log; lappend log "w $n $i $op"; catch {set ::a(x)}}; trace add variable a {read write unset} w; unset a(x)}
# ztcl#2222: a return with levels left, from the target of an alias at level 0, is code 2.
test {an alias to a child makes an error of a return with levels/1} {catch xr r; set r} {command returned bad code: 2} -allow interp -setup {interp create c; interp alias {} xr c return -code return y}
test {an alias to a child makes an error of a return with levels/2} {catch xl r; set r} {command returned bad code: 2} -allow interp -setup {interp create c; interp alias {} xl c return -level 2 y}
test {an alias to a child makes an error of a return with levels/3} {catch xc r; set r} {command returned bad code: 7} -allow interp -setup {interp create c; interp alias {} xc c return -code 7 y}
