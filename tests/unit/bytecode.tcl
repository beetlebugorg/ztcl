# Tests of the bytecode compiler, moved from src/tests.zig (ztcl#1682).
# The format and the options of `test` are at the top of src/testhost.zig.
# A name with /N is case N of the Zig test with that name.

test {the bytecode: a changed core command takes the general path/1} {proc f {} {set x 1; rename set zset; catch {set x 2} m; rename zset set; list $x $m}; f} {1 {invalid command name "set"}} -ztcl {tclsh gives too many nested evaluations}
test {the bytecode: a changed core command takes the general path/2} {proc f {} {set i 0; set r [incr i]; list $i $r}; f; proc incr {v args} {upvar $v x; set x 100; return hooked}; f} {100 hooked}
test {the bytecode: a changed core command takes the general path/3} {namespace eval n {proc set {args} {return mine}; proc f {} {set x 1}}; n::f} mine
test {the bytecode: a changed core command takes the general path/4} {proc f {} {set i 0; while {$i < 2} {incr i}; set i}; f; rename while w; proc while {args} {return mine}; f} 0
test {the bytecode: a changed core command takes the general path/5} {proc f {} {set x 1}; f; rename set s2; rename s2 set; f} 1

test {the bytecode: loops and return codes/1} {proc f {} {for {set i 0} {$i < 5} {incr i} {if {$i == 1} continue; if {$i == 3} break; lappend o $i}; list $o $i}; f} {{0 2} 3}
test {the bytecode: loops and return codes/2} {proc f {} {foreach x {1 2 3 4} {set y [if {$x == 2} {continue} else {list $x}]; if {$x == 4} break; lappend o $y}; set o}; f} {1 3}
test {the bytecode: loops and return codes/3} {proc f {} {set n 0; for {set i 0} {$i < 3} {incr i; break} {incr n}; list $n $i}; f} {1 1}
test {the bytecode: loops and return codes/4} {proc f {} {set n 0; while {[incr n] < 5} {if {$n == 2} {eval break}}; set n}; f} 2
test {the bytecode: loops and return codes/5} {proc f {} {foreach {a b} {1 2 3} {lappend o $a:$b}; set o}; f} {1:2 3:}
test {the bytecode: loops and return codes/6} {proc f {} break; f} -error {invoked "break" outside of a loop}
test {the bytecode: loops and return codes/7} {proc g {} {return -level 2 up}; proc f {} {g; return no}; f} up

test {the bytecode: slots and other frames/1} {proc f {} {set a 1; unset a; set l [info locals]; set b 2; list $l [lsort [info locals]] [info exists a]}; f} {{} {b l} 0}
test {the bytecode: slots and other frames/2} {proc u {} {upvar 1 v w; set w 7; incr w; uplevel 1 {set made 5}}; proc f {} {set v 1; u; list $v $made}; f} {8 5}
test {the bytecode: slots and other frames/3} {set g 10; proc f {} {global g; incr g; set h $g; list $g $h}; f} {11 11}
test {the bytecode: slots and other frames/4} {proc f {} {set x(1) 2; catch {set x 3} m; set m}; f} {can't set "x": variable is array}
test {the bytecode: slots and other frames/5} {proc f {} {set l {}; lappend l a; set m $l; lappend l b; lappend m c; list $l $m}; f} {{a b} {a c}}
test {the bytecode: slots and other frames/6} {set i 0; set t 0; while {$i < 4} {incr i; incr t $i}; set t} 10
test {the bytecode: slots and other frames/7} {set a abc; append a d; set b $a; append a e; append b f; list $a $b} {abcde abcdf}
test {the bytecode: slots and other frames/8} {set d {a 1 b 2}; dict incr d a; set e $d; dict incr d b 5; list $d $e} {{a 2 b 7} {a 2 b 2}}

test {the bytecode: a dict in place stays a value/1} {proc f {} {set d {a 1 b 2}; dict incr d a; dict incr d a; set e $d; dict incr d a; dict set d b 9; list $d $e}; f} {{a 4 b 9} {a 3 b 2}}
test {the bytecode: a dict in place stays a value/2} {proc r {n} {upvar 1 $n x; set c $x; dict incr x k; return $c}; proc f {} {set d {k 1}; dict incr d k; dict incr d k; set o [r d]; dict incr d k; list $d $o}; f} {{k 5} {k 3}}
test {the bytecode: a dict in place stays a value/3} {proc f {} {set d {k 1}; dict incr d k; dict incr d k; foreach {a b} $d {dict incr d k; lappend o $a $b}; list $o $d}; f} {{k 3} {k 4}}
test {the bytecode: a dict in place stays a value/4} {proc f {} {set d {k 1}; dict incr d k; dict incr d k; unset d; catch {set d} m; dict incr d q; list $m $d}; f} {{can't read "d": no such variable} {q 1}}
test {the bytecode: a dict in place stays a value/5} {proc f {} {set d {k 1}; set r [dict incr d k]; dict incr d k; list $r $d}; f} {{k 2} {k 3}}

test {the bytecode: append/1} {proc f {} {set s a; append s b; set t $s; append s "c$s"; append t "d[string length $s]"; list $s $t}; f} {abcab abd5}
test {the bytecode: append/2} {proc f {} {set s q; append s $s; append s "$s$s"; set s}; f} qqqqqq
test {the bytecode: append/3} {proc f {} {set a(1) x; catch {append a y} m; set m}; f} {can't set "a": variable is array}
test {the bytecode: append/4} {proc f {} {set i 7; append i "x$i"; set l [list a b]; append l c; list $i $l}; f} {7x7 {a bc}}

# A trace that the body adds: the next passes write through it.
test {the bytecode: foreach and lmap with two or more lists/1} {proc f {} {set r {}; foreach x {1 2 3} y {a b} {lappend r $x$y}; set r}; f} {1a 2b 3}
test {the bytecode: foreach and lmap with two or more lists/2} {proc f {} {set r {}; foreach {a b} {1 2 3 4 5} c {x y z w} {lappend r $a.$b.$c}; set r}; f} {1.2.x 3.4.y 5..z ..w}
test {the bytecode: foreach and lmap with two or more lists/3} {proc f {} {set r {}; foreach a {1 2 3} a {x y} {lappend r $a}; list $r $a}; f} {{x y {}} {}}
test {the bytecode: foreach and lmap with two or more lists/4} {proc f {} {set r {}; foreach x {} y {} {lappend r $x}; list $r [info exists x]}; f} {{} 0}
test {the bytecode: foreach and lmap with two or more lists/5} {proc f {} {set l {1 2 3}; set m {a b c}; set r {}; foreach x $l y $m {lappend l 9; set m {}; lappend r $x$y}; list $r $l}; f} {{1a 2b 3c} {1 2 3 9 9 9}}
test {the bytecode: foreach and lmap with two or more lists/6} {proc f {} {set r {}; foreach x {1 2 3 4} y {a b c d} {if {$x == 2} continue; if {$x == 4} break; lappend r $x$y}; list $r $x $y}; f} {{1a 3c} 4 d}
test {the bytecode: foreach and lmap with two or more lists/7} {proc f {} {list [lmap x {1 2 3} y {a b} {list $x $y}] [lmap x {1 2 3 4} y {a b c d} {if {$x == 2} continue; if {$x == 4} break; set y}]}; f} {{{1 a} {2 b} {3 {}}} {a c}}
test {the bytecode: foreach and lmap with two or more lists/8} {proc f {} {catch {foreach x {1 2} y "\{bad" {}} m o; list $m [dict get $o -errorcode] [info exists x]}; f} {{unmatched open brace in list} {TCL VALUE LIST BRACE} 0}
test {the bytecode: foreach and lmap with two or more lists/9} {proc f {} {catch {foreach x {1 2} {} {3} {}} m o; list $m [dict get $o -errorcode]}; f} {{foreach varlist is empty} {TCL OPERATION FOREACH NEEDVARS}}
test {the bytecode: foreach and lmap with two or more lists/10} {proc f {} {array set arr {k 1}; catch {foreach x {1 2} arr {3 4} {}} m; list $m $x}; f} {{can't set "arr": variable is array} 1}
test {the bytecode: foreach and lmap with two or more lists/11} {proc f {} {set ar(x) 0; upvar 0 ar(x) e; set r {}; foreach x {1 2} e {3 4} {lappend r $ar(x)}; set r}; f} {3 4}
test {the bytecode: foreach and lmap with two or more lists/12} {proc f {} {foreach x {1 2} y {3 4} z {5 6 7} {lappend r $x$y$z}; set r}; f} {135 246 7}
test {the bytecode: foreach and lmap with two or more lists/13} {proc f {} {set n 0; foreach x {1 2} y {3 4} {incr n}; list [foreach x {1} y {2} {}] $n}; f} {{} 2}
test {the bytecode: foreach and lmap with two or more lists/14} {proc f {} {foreach x {1 2} y {3 4} {return $x$y}}; f} 13
test {the bytecode: foreach and lmap with two or more lists/15} {set r {}; set i 0; while {$i < 3} {incr i; set r [lmap x {1 2 3} y {a b} {list $x $y}]}; set r} {{1 a} {2 b} {3 {}}}
test {the bytecode: foreach and lmap with two or more lists/16} {set i 0; while {$i < 3} {incr i; catch {foreach x {1 2} y {3 4} {error boom}} m o}; dict get $o -errorinfo} {boom
    while executing
"error boom"
    ("foreach" body line 1)
    invoked from within
"foreach x {1 2} y {3 4} {error boom}"}
test {the bytecode: foreach and lmap with two or more lists/17} {proc f {} {catch {lmap x {1 2} y {3 4} {error boom}} m o; dict get $o -errorinfo}; f; f} {boom
    while executing
"error boom"}
test {the bytecode: foreach and lmap with two or more lists/18} {set i 0; while {$i < 3} {incr i; if {$i == 3} {unset -nocomplain a; array set a {}}; catch {lmap x {1 2} a {3 4} {}} m o}; dict get $o -errorinfo} {can't set "a": variable is array
    (setting lmap loop variable "a")
    invoked from within
"lmap x {1 2} a {3 4} {}"}
test {the bytecode: foreach and lmap with two or more lists/19} {set ::log {}; proc tr {n i op} {lappend ::log $n}; proc f {} {foreach x {1 2 3} y {4 5 6} {if {$x == 1} {trace add variable y write tr}}; set ::log}; f} {y y}

test {the bytecode: an error in a compiled foreach, lmap, or dict for of a script outside a proc body has the lines of tclsh/1} {proc p {} {catch {foreach x {1 2} {error boom}} m o; dict get $o -errorinfo}; p; p} {boom
    while executing
"error boom"}
test {the bytecode: an error in a compiled foreach, lmap, or dict for of a script outside a proc body has the lines of tclsh/2} {proc p {} {catch {lmap x {1 2} {error boom}} m o; dict get $o -errorinfo}; p; p} {boom
    while executing
"error boom"}
test {the bytecode: an error in a compiled foreach, lmap, or dict for of a script outside a proc body has the lines of tclsh/3} {proc p {} {catch {dict for {k v} {a 1} {error boom}} m o; dict get $o -errorinfo}; p; p} {boom
    while executing
"error boom"}
test {the bytecode: an error in a compiled foreach, lmap, or dict for of a script outside a proc body has the lines of tclsh/4} {set i 0; while {$i < 3} {incr i; catch {dict for {k v} {a 1} {error boom}} m o}; dict get $o -errorinfo} {boom
    while executing
"error boom"
    ("dict for" body line 1)
    invoked from within
"dict for {k v} {a 1} {error boom}"}
test {the bytecode: an error in a compiled foreach, lmap, or dict for of a script outside a proc body has the lines of tclsh/5} {set i 0; while {$i < 3} {incr i; if {$i == 3} {unset -nocomplain a; array set a {}}; catch {foreach a {1 2} {}} m o}; dict get $o -errorinfo} {can't set "a": variable is array
    (setting foreach loop variable "a")
    invoked from within
"foreach a {1 2} {}"}
test {the bytecode: an error in a compiled foreach, lmap, or dict for of a script outside a proc body has the lines of tclsh/6} {set i 0; while {$i < 3} {incr i; if {$i == 3} {unset -nocomplain v; array set v {}}; catch {dict for {k v} {a 1} {}} m o}; dict get $o -errorinfo} {can't set "v": variable is array
    while executing
"dict for {k v} {a 1} {}"}

test {the bytecode: lindex with several indexes/1} {proc t {m i j} {list [lindex $m $i $j] [lindex $m $i $j 0] [lindex $m end end-1] [lindex $m 0x1 1] [lindex $m {1} 0]}; set m {{1 2 3} {4 {5 6} 7} {8 9}}; t $m 1 1; t $m 1 1} {{5 6} 5 8 {5 6} 4}
test {the bytecode: lindex with several indexes/2} {proc t {m} {list [catch {lindex $m 9 bad} e] $e [catch {lindex $m 0 bad} e] $e [catch {lindex $m {1 0} 0} e] $e}; t {{a b} c}; t {{a b} c}} {1 {bad index "bad": must be integer?[+-]integer? or end?[+-]integer?} 1 {bad index "bad": must be integer?[+-]integer? or end?[+-]integer?} 1 {bad index "1 0": must be integer?[+-]integer? or end?[+-]integer?}}
test {the bytecode: lindex with several indexes/3} {proc t {m} {lindex $m 0 0}; catch {t "\{"} e; set e} {unmatched open brace in list}
test {the bytecode: lindex with several indexes/4} {proc t {} {set m {{1 2} {3 4}}; set a [lindex $m 1 0]; lset m 1 0 x; list $a $m}; t} {3 {{1 2} {x 4}}}
test {the bytecode: lindex with several indexes/5} {set m {{1 2} {3 4}}; set k 0; while {$k < 3} {incr k; set r [lindex $m 1 $k]}; set r} {}
test {the bytecode: lindex with several indexes/6} {proc t {} {set m {{1 2} {3 4}}; list [catch {lindex $m $nope $nope2} e] $e}; t} {1 {can't read "nope": no such variable}}
test {the bytecode: lindex with several indexes/7} {proc t {} {set a(1) 2; list [catch {lindex $a 0 0} e] $e}; t} {1 {can't read "a": variable is array}}
test {the bytecode: lindex with several indexes/8} {proc t {} {set m {{1 2} {3 4}}; set i 1; lset m 1 0 x; set r [lindex $m $i 0]; lset m 1 1 y; list $r $m [lindex $m 1 end]}; t; t} {x {{1 2} {x y}} y}
test {the bytecode: lindex with several indexes/9} {set gm {{a b} {c d}}; proc t {} {upvar #0 gm m; set i 1; lindex $m $i 1}; t} d

test {the bytecode: lset with several indexes/1} {proc t {} {set m {{1 2} {3 4}}; set c $m; lset m 1 0 x; lset m 0 1 y; list $m $c}; t; t} {{{1 y} {x 4}} {{1 2} {3 4}}}
test {the bytecode: lset with several indexes/2} {proc t {} {set m {{1 2} {3 {4 5}}}; set r [lset m 1 1 0 z]; list $r $m}; t} {{{1 2} {3 {z 5}}} {{1 2} {3 {z 5}}}}
test {the bytecode: lset with several indexes/3} {proc t {} {set m {{1 2} {3 4}}; list [catch {lset m 5 0 x} e] $e [catch {lset m 0 bad x} e] $e [catch {lset m 0 2 x} e] $e $m}; t} {1 {list index out of range} 1 {bad index "bad": must be integer?[+-]integer? or end?[+-]integer?} 0 {{1 2 x} {3 4}} {{1 2 x} {3 4}}}
test {the bytecode: lset with several indexes/4} {proc t {} {set a(1) x; list [catch {lset a 0 0 x} e] $e}; t} {1 {can't read "a": variable is array}}
test {the bytecode: lset with several indexes/5} {set gm {{a b} {c d}}; proc t {} {upvar #0 gm m; lset m 1 1 q; set m}; list [t] $gm} {{{a b} {c q}} {{a b} {c q}}}
test {the bytecode: lset with several indexes/6} {proc t {} {set m {{1 2} {3 4}}; set row [lindex $m 1]; lset m 1 0 x; list $m $row}; t; t} {{{1 2} {x 4}} {3 4}}
test {the bytecode: lset with several indexes/7} {proc t {} {set m [lrepeat 3 [lrepeat 3 0]]; for {set i 0} {$i < 3} {incr i} {for {set j 0} {$j < 3} {incr j} {lset m $j $i [expr {$i*3+$j}]}}; set m}; t} {{0 3 6} {1 4 7} {2 5 8}}
test {the bytecode: lset with several indexes/8} {proc t {} {set m {{1 2} {3 4}}; lset m 1 end y; lset m end 0 z; lset m {0 0} w; set m}; t} {{w 2} {z y}}

test {the inline list and string reads keep the command semantics/1} {proc p {} {set l {a {b c} d}; list [llength $l] [lindex $l 1] [lindex $l end] [lindex $l 9] [lindex $l -1] [lindex $l {1 0}]}; p} {3 {b c} d {} {} b}
test {the inline list and string reads keep the command semantics/2} {proc p {} {set s abc; list [string length $s] [string index $s 1] [string index $s end] [string index $s 9]}; p} {3 b c {}}
test {the inline list and string reads keep the command semantics/3} {proc p {} {set s "a \{b"; llength $s}; p} -error {unmatched open brace in list}
test {the inline list and string reads keep the command semantics/4} {proc p {} {lindex {a b} x}; p} -error {bad index "x": must be integer?[+-]integer? or end?[+-]integer?}
test {the inline list and string reads keep the command semantics/5} {proc p {} {llength {a b}}; p; rename llength ll; proc llength {x} {return custom}; p} custom
test {the inline list and string reads keep the command semantics/6} {proc p {} {lindex {a b} 1}; p; rename lindex li; proc lindex {l i} {return mine}; p} mine
test {the inline list and string reads keep the command semantics/7} {proc p {} {string length abc}; p; rename string st; proc string {args} {return other}; p} other
test {the inline list and string reads keep the command semantics/8} {namespace eval n {proc llength {x} {return inner}; proc q {} {llength {a b}}}; n::q} inner

test {switch in a proc: the forms that compile/1} {proc t {op} {set s 0; switch -exact -- $op {INC {incr s} MOVE {incr s 2}}}; list [t INC] [t MOVE] [t X]} {1 2 {}}
test {switch in a proc: the forms that compile/2} {proc t {x} {switch -- $x {a - b {return AB} c {return C} default {return D}}}; list [t a] [t b] [t c] [t q]} {AB AB C D}
test {switch in a proc: the forms that compile/3} {proc t {x} {switch $x a {return A} b {return B}}; list [t a] [t b] [t c]} {A B {}}
test {switch in a proc: the forms that compile/4} {proc t {x} {switch -exact -- $x {1 {return one} 2 {return two}}}; list [t 1] [t 2] [t 3] [t 02]} {one two {} {}}
test {switch in a proc: the forms that compile/5} {proc t {x} {switch -- $x {{a b} {return sp} default {return no}}}; list [t {a b}] [t a]} {sp no}
test {switch in a proc: the forms that compile/6} {proc t {x} {switch -- $x {default {return d} x {return x}}}; list [t default] [t x]} {d x}
test {switch in a proc: the forms that compile/7} {proc t {x} {set r [switch -- $x {a {string cat 1 2} b - c {string cat 3}}]; return $r}; list [t a] [t b] [t c] [t d]} {12 3 3 {}}
test {switch in a proc: the forms that compile/8} {proc t {x} {set r {}; foreach i {1 2 3} {switch -- $i {2 continue 3 break}; lappend r $i}; return $r}; t 0} 1
test {switch in a proc: the forms that compile/9} {proc t {i} {switch -- [incr i] {1 {return a} 2 {return b}}}; list [t 0] [t 1] [t 5]} {a b {}}

test {switch: the guard and the cases of the general path/1} {proc t {x} {switch -- $x {a {return A}}}; rename switch sw2; proc switch {args} {return hijack}; t a} hijack
test {switch: the guard and the cases of the general path/2} {namespace eval n {proc switch {args} {return ns}}; proc t {x} {switch -- $x {a {return A}}}; t a} A
test {switch: the guard and the cases of the general path/3} {proc t {x} {switch -- $x {a {error boom}}}; catch {t a} m; set m} boom
test {switch: the guard and the cases of the general path/4} {proc t {x} {switch -glob -- $x {a* {return glob}}}; t abc} glob
test {switch: the guard and the cases of the general path/5} {proc t {x} {switch $x {a {return A}}}; catch {t -x} m; set m} {}
test {switch: the guard and the cases of the general path/6} {catch {switch -x y {a {return A}}} m; set m} {bad option "-x": must be -exact, -glob, -indexvar, -matchvar, -nocase, -regexp, or --}
test {switch: the guard and the cases of the general path/7} {catch {switch -- x} m; set m} {extra switch pattern with no body}
test {switch: the guard and the cases of the general path/8} {catch {switch x {}} m; set m} {wrong # args: should be "switch ?-option ...? string {?pattern body ...? ?default body?}"}
test {switch: the guard and the cases of the general path/9} {proc t {x} {switch -- $x {a}}; catch {t a} m; set m} {extra switch pattern with no body}

test {a forged tail code runs no tail call/1} {proc p {} {return -code 2147483632}; catch p} 2147483632
test {a forged tail code runs no tail call/2} {proc q {} {catch {tailcall string repeat Z 3} m; return -code 2147483632}; list [catch q r] $r} {2147483632 {}}
