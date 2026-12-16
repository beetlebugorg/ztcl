# Tests of procedures, frames, control flow, errors, and traces, moved from src/tests.zig (ztcl#1682).
# The format and the options of `test` are at the top of src/testhost.zig.
# A name with /N is case N of the Zig test with that name.

test {procedures and frames/1} {proc f {a b} {expr {$a + $b}}; f 1 2} 3
test {procedures and frames/2} {proc f {a {b 10}} {expr {$a + $b}}; list [f 1] [f 1 2]} {11 3}
test {procedures and frames/3} {proc f {a args} {list $a $args}; list [f 1] [f 1 2 3]} {{1 {}} {1 {2 3}}}
test {procedures and frames/4} {proc f {a} {}; f} -error {wrong # args: should be "f a"}
test {procedures and frames/5} {proc f {a {b 1} args} {}; f} -error {wrong # args: should be "f a ?b? ?arg ...?"}
test {procedures and frames/6} {proc f {} {return 5; set x 1}; f} 5
test {procedures and frames/7} {proc f {} {set x 1}; f; info exists x} 0
test {procedures and frames/8} {set g 1; proc f {} {global g; incr g}; f; set g} 2
test {procedures and frames/9} {set g 1; proc f {} {set ::g 7}; f; set g} 7
test {procedures and frames/10} {proc f {name} {upvar $name v; set v 5}; f x; set x} 5
test {procedures and frames/11} {proc f {name} {upvar 1 $name v; incr v}; set x 1; f x; set x} 2
test {procedures and frames/12} {proc f {} {uplevel {set y 3}}; f; set y} 3
test {procedures and frames/13} {proc f {} {uplevel 1 set y 4}; f; set y} 4
test {procedures and frames/14} {proc f {} {g}; proc g {} {uplevel #0 {set z 5}}; f; set z} 5
test {procedures and frames/15} {proc f {} {g}; proc g {} {info level}; f} 2
test {procedures and frames/16} {proc f {a} {info level 0}; f 3} {f 3}
test {procedures and frames/17} {proc fact n {if {$n <= 1} {return 1}; expr {$n * [fact [expr {$n - 1}]]}}; fact 10} 3628800
test {procedures and frames/18} {proc f {} {f}; f} -error {too many nested evaluations (infinite loop?)}
test {procedures and frames/19} {nosuch 1} -error {invalid command name "nosuch"}
test {procedures and frames/20} {proc f {} {return a}; rename f g; g} a
test {procedures and frames/21} {proc f {} {}; rename f {}; f} -error {invalid command name "f"}
test {procedures and frames/22} {apply {{a b} {expr {$a * $b}}} 3 4} 12
test {procedures and frames/23} {info args [proc f {a b} {}; list f]} {a b}

test {return codes/1} {catch {error boom} m; set m} boom
test {return codes/2} {catch {error boom}} 1
test {return codes/3} {catch {set x 1}} 0
test {return codes/4} {catch {return 3}} 2
test {return codes/5} {catch {break}} 3
test {return codes/6} {catch {continue}} 4
test {return codes/7} {proc f {} {return -code error bad}; list [catch {f} m] $m} {1 bad}
test {return codes/8} {proc f {} {return -code break}; set n 0; while 1 {incr n; f}; set n} 1
test {return codes/9} {proc f {} {return -code continue}; set n 0; foreach i {1 2 3} {f; incr n}; set n} 0
test {return codes/10} {proc f {} {return -code return x}; proc g {} {f; return y}; g} x
test {return codes/11} {proc f {} {return -level 2 x}; proc g {} {f; return y}; g} x
test {return codes/12} {proc f {} {break}; f} -error {invoked "break" outside of a loop}
test {return codes/13} break -error {invoked "break" outside of a loop} -ztcl {interp eval in tclsh gives no error for break at the top level}
test {return codes/14} {error msg} -error msg
test {return codes/15} {catch {return -code error x} m o; lrange $o 0 3} {-code 1 -level 1}
test {return codes/16} {return 7; set x 1} 7

# One value to an unset or empty variable is the value, with no
# copy (ztcl#1641). A later append copies, so the value of the
# other holder stays the same.
test variables/1 {set x 1; incr x; incr x 10; incr x -2} 10
test variables/2 {incr fresh} 1
test variables/3 {set x a; incr x} -error {expected integer but got "a"}
test variables/4 {set x a; append x b c; set x} abc
test variables/5 {append fresh a} a
test variables/6 {set s [string repeat ab 3]; append t $s; append t X; append u $s; append u Y; list $s $t $u} {ababab abababX abababY}
test variables/7 {set s [string repeat ab 3]; set e {}; append e $s; append e Q; list $s $e} {ababab abababQ}
test variables/8 {proc p {s} {append out $s; append out X; set o2 {}; append o2 $s; append o2 Y; list $s $out $o2}; p [string repeat cd 3]} {cdcdcd cdcdcdX cdcdcdY}
test variables/9 {proc p {} {append n 5; incr n; set n}; p} 6
test variables/10 {set x 1; unset x; info exists x} 0
test variables/11 {unset nope} -error {can't unset "nope": no such variable}
test variables/12 {unset -nocomplain nope} {}
test variables/13 {set a(1) x; set a(2) y; array size a} 2
test variables/14 {set a(1) x; set a(2) y; array names a} {1 2}
test variables/15 {array set a {k v k2 v2}; array get a} {k v k2 v2} -ztcl {array get gives the order of insertion; tclsh gives the order of its hash table}
test variables/16 {set a(1) x; set a} -error {can't read "a": variable is array}
test variables/17 {set a 1; set a(1) x} -error {can't set "a(1)": variable isn't array}
test variables/18 {set a(1) x; unset a(1); info exists a(1)} 0
test variables/19 {set a(1) x; incr a(n); incr a(n); set a(n)} 2
test variables/20 {set x 5; subst {x=$x [expr {$x + 1}] \n}} {x=5 6 
}

# A catch in finally keeps the error state of a return in a handler.
test {try, throw, and the error code/1} {try {expr {1+1}}} 2
test {try, throw, and the error code/2} {try {error boom} on error {m} {list got $m}} {got boom}
test {try, throw, and the error code/3} {try {throw {A B} oops} trap {A} {m o} {list $m [dict get $o -errorcode]}} {oops {A B}}
test {try, throw, and the error code/4} {try {throw {A B} oops} trap {X} {m} {list no} trap {A B} {m} {list yes $m}} {yes oops}
test {try, throw, and the error code/5} {try {throw {A B} oops} trap {X} {m} {list no}} -error oops
test {try, throw, and the error code/6} {set x 0; catch {try {error boom} finally {set x 1}}; set x} 1
test {try, throw, and the error code/7} {try {set a 1} on ok {v} {list ok $v} finally {set b 2}} {ok 1}
test {try, throw, and the error code/8} {try {error a} on error {} - on break {} {list both}} both
test {try, throw, and the error code/9} {proc p {} {try {return 7} finally {set z 1}}; p} 7
test {try, throw, and the error code/10} {proc p {} {try {error boom} on error {m o} {return -code error -errorcode {A B} x} finally {catch {error z}}}; catch p m o; dict get $o -errorcode} {A B}
test {try, throw, and the error code/11} {proc p {} {try {error boom} on error {m o} {return -code error -errorinfo I x} finally {catch {error z}}}; catch p m o; string range [dict get $o -errorinfo] 0 0} I
test {try, throw, and the error code/12} {catch {throw {MY CODE} msg}; set errorCode} {MY CODE}
test {try, throw, and the error code/13} {catch {error msg info {E 1}} m o; dict get $o -errorcode} {E 1}
test {try, throw, and the error code/14} {catch {return -code error -errorcode {Q 2} m} m o; set o} {-errorcode {Q 2} -code 1 -level 1}
test {try, throw, and the error code/15} {proc p {} {return -code error -errorcode {Q 2} m}; catch p; set errorCode} {Q 2}
test {try, throw, and the error code/16} {catch {expr {1/0}}; set errorCode} {ARITH DIVZERO {divide by zero}}

test {return codes above 4/1} {proc p {} {return -code 5 hi}; list [catch p m] $m} {5 hi}
test {return codes above 4/2} {proc p {} {return -code 7 x}; try {p} on 7 {m} {list seven $m}} {seven x}
test {return codes above 4/3} {proc p {} {return -code 5 hi}; p} -error {command returned bad code: 5} -ztcl {interp eval in tclsh gives no error for a code above 4 at the top level}
test {return codes above 4/4} {catch {return -code 6 v} m o; set o} {-code 6 -level 1}

test {a script that runs itself is an error and no crash/1} {set s {eval $s}; eval $s} -error {too many nested evaluations (infinite loop?)} -notclsh {tclsh runs off the native stack}
test {a script that runs itself is an error and no crash/2} {set s {namespace eval :: $s}; eval $s} -error {too many nested evaluations (infinite loop?)} -notclsh {tclsh runs off the native stack}
test {a script that runs itself is an error and no crash/3} {set s {namespace eval n $s}; eval $s} -error {too many nested evaluations (infinite loop?)} -notclsh {tclsh runs off the native stack}
test {a script that runs itself is an error and no crash/4} {set s {try $s}; eval $s} -error {too many nested evaluations (infinite loop?)} -notclsh {tclsh runs off the native stack}
test {a script that runs itself is an error and no crash/5} {set s {catch $s; error [set errorInfo x]}; catch {eval $s}} 1 -notclsh {tclsh runs off the native stack}
test {a script that runs itself is an error and no crash/6} {set s {dict map {k v} {a 1} $s}; eval $s} -error {too many nested evaluations (infinite loop?)} -notclsh {tclsh runs off the native stack}
test {a script that runs itself is an error and no crash/7} {set s {subst {[eval $s]}}; eval $s} -error {too many nested evaluations (infinite loop?)} -notclsh {tclsh runs off the native stack}
test {a script that runs itself is an error and no crash/8} {set s {expr {[eval $s]}}; eval $s} -error {too many nested evaluations (infinite loop?)} -notclsh {tclsh runs off the native stack}
test {a script that runs itself is an error and no crash/9} {set s {uplevel 0 $s}; eval $s} -error {too many nested evaluations (infinite loop?)} -notclsh {tclsh runs off the native stack}
test {a script that runs itself is an error and no crash/10} {proc c {a b} {lsort -command c {1 2}}; c 1 2} -error {too many nested evaluations (infinite loop?)} -notclsh {tclsh runs off the native stack}
test {a script that runs itself is an error and no crash/11} {lsort -integer {3 1 2 1}} {1 1 2 3} -notclsh {tclsh runs off the native stack}
test {a script that runs itself is an error and no crash/12} {lsort -index 0 {{b 1} {a 2} {b 0} {a 1}}} {{a 2} {a 1} {b 1} {b 0}} -notclsh {tclsh runs off the native stack}
test {a script that runs itself is an error and no crash/13} {lsort -unique {b a b c a}} {a b c} -notclsh {tclsh runs off the native stack}

test {traces, upvar to an element, and tcl_precision/1} {proc w {n i o} {set ::log [list $n $i $o]}; trace add variable x write w; set x 1; set log} {x {} write}
test {traces, upvar to an element, and tcl_precision/2} {proc u {} {upvar 1 q(1) y; set y 5}; u; set q(1)} 5
test {traces, upvar to an element, and tcl_precision/3} {set tcl_precision 3; set r [string cat [expr {1/3.0}]]; set tcl_precision 0; set r} 0.333 -ztcl {tcl_precision has no effect in a child interpreter of tclsh}
test {traces, upvar to an element, and tcl_precision/4} {::tcl::mathop::+ 1 2 3} 6
test {traces, upvar to an element, and tcl_precision/5} {tcl::prefix match {apple banana} b} banana

test {messages of Tcl 8.6.16 from the suite/1} {set l {# 1 2 3}; lappend l} {# 1 2 3}
test {messages of Tcl 8.6.16 from the suite/2} {unset -nocomplain q; list [lappend q] [info exists q]} {{} 1}
test {messages of Tcl 8.6.16 from the suite/3} {set l "1 \{ 2"; catch {lappend l} m; set m} {unmatched open brace in list}
test {messages of Tcl 8.6.16 from the suite/4} {catch {lmap {} {} {}} m; set m} {lmap varlist is empty}
test {messages of Tcl 8.6.16 from the suite/5} {catch {foreach {} {} {}} m; set m} {foreach varlist is empty}
test {messages of Tcl 8.6.16 from the suite/6} {catch {apply {x {} NO::SUCH} 1} m; set m} {namespace "::NO::SUCH" not found}
test {messages of Tcl 8.6.16 from the suite/7} {catch {dict incr d k 1 2} m; set m} {wrong # args: should be "dict incr dictVarName key ?increment?"}
test {messages of Tcl 8.6.16 from the suite/8} {catch {lsearch -index end+1 {a} a} m; set m} {index "end+1" cannot select an element from any list}
test {messages of Tcl 8.6.16 from the suite/9} {catch {lsort -index -1 {}} m; set m} {index "-1" cannot select an element from any list}
test {messages of Tcl 8.6.16 from the suite/10} {catch {lsearch -index end-5 {a} a} m; set m} {element -5 missing from sublist "a"}
test {messages of Tcl 8.6.16 from the suite/11} {catch {lsort -index 5 {{1 . c}}} m; set m} {element 5 missing from sublist "1 . c"}
test {messages of Tcl 8.6.16 from the suite/12} {catch {expr {0~0}} m; set m} {missing operator at _@_
in expression "0_@_~0"}
test {messages of Tcl 8.6.16 from the suite/13} {catch {expr {()}} m; set m} {empty subexpression at _@_
in expression "(_@_)"}
test {messages of Tcl 8.6.16 from the suite/14} {catch {expr {(}} m; set m} {unbalanced open paren
in expression "("}
test {messages of Tcl 8.6.16 from the suite/15} {catch {expr {a(0,)}} m; set m} {missing function argument at _@_
in expression "a(0,_@_)"}
test {messages of Tcl 8.6.16 from the suite/16} {catch {expr {=}} m o; list $m [dict get $o -errorcode]} {{incomplete operator "="
in expression "="} {TCL PARSE EXPR PARTOP}}
test {messages of Tcl 8.6.16 from the suite/17} {catch {expr {1 ? 2}} m; set m} {missing operator ":" at _@_
in expression "1 ? 2_@_"}
test {messages of Tcl 8.6.16 from the suite/18} {catch {expr {1 : 2}} m; set m} {unexpected operator ":" without preceding "?"
in expression "1 : 2"}
test {messages of Tcl 8.6.16 from the suite/19} {dict info {a 1 b 2}} {2 entries in table} -ztcl {tclsh gives the counts of its hash table}
test {messages of Tcl 8.6.16 from the suite/20} {list [catch {dict info} m] $m [catch {dict info x} m] $m} {1 {wrong # args: should be "dict info dictionary"} 1 {missing value to go with key}}
test {messages of Tcl 8.6.16 from the suite/21} {set ::gx 0; list [info globals gx] [info globals :gx] [info globals ::gx] [info globals ::::gx]} {gx {} gx gx}
test {messages of Tcl 8.6.16 from the suite/22} {namespace eval nc {variable V 1}; set g 1; list [info vars *V*] [info globals *V*] [info vars nc::*] [info vars ::nc::V]} {{} {} ::nc::V ::nc::V}
test {messages of Tcl 8.6.16 from the suite/23} {namespace eval nc {variable V 1}; set g 1; namespace eval nc {lsort [info vars {[gV]}]}} {V g}
test {messages of Tcl 8.6.16 from the suite/24} {set x 08; list [catch {expr {$x + 1}} m] $m} {1 {can't use invalid octal number as operand of "+"}}
test {messages of Tcl 8.6.16 from the suite/25} {set x 08.5; expr {$x + 1}} 9.5
test {messages of Tcl 8.6.16 from the suite/26} {set x 08e1; expr {$x + 1}} 81.0
test {messages of Tcl 8.6.16 from the suite/27} {catch {expr {08}} m o; list $m [dict get $o -errorcode]} {{invalid bareword "08"
in expression "08";
should be "$08" or "{08}" or "08(...)" or ... (invalid octal number?)} {TCL PARSE EXPR BADNUMBER OCTAL}}
test {messages of Tcl 8.6.16 from the suite/28} {set e "123456789012345678901234567890*\{abcdefghijklmnopqrstuvwxyz"; catch {expr $e} m; set m} "missing close-brace
in expression \"...012345678901234567890*{abcdefghijklmnopqrstuv...\""
test {messages of Tcl 8.6.16 from the suite/29} {catch {expr {sin(1,2)}} m o; string match {*parsing*} [dict get $o -errorinfo]} 0
test {messages of Tcl 8.6.16 from the suite/30} {catch {expr {1 +}} m o; dict get $o -errorinfo} {missing operand at _@_
in expression "1 +_@_"
    (parsing expression "1 +")
    invoked from within
"expr {1 +}"}

test {ztcl::probe add -line refuses a line above 32 bits} {proc p {} {}; list [catch {ztcl::probe add -proc p -line 9223372036854775807}] [catch {ztcl::probe add -proc p -line 4294967297}]} {1 1}

test {the file procs of 9.1 give an error of open with no capability/1} {catch {readFile x} m; set m} {invalid command name "open"} -tcl 9.1
test {the file procs of 9.1 give an error of open with no capability/2} {catch {writeFile x y} m; set m} {invalid command name "open"} -tcl 9.1 -interp same
test {the file procs of 9.1 give an error of open with no capability/3} {catch {foreachLine l x {}} m; set m} {invalid command name "open"} -tcl 9.1 -interp same

# The order of tclsh 8.6.16 for x: the array, then a, b, and c.
test {trace: an unset of an array runs its own traces, then each traced element in the order of its traces (#244)} {set r {}
proc t {args} {lappend ::r $args}
foreach e {a b c} {set x($e) 1; trace add variable x($e) unset t}
trace add variable x unset t
unset x
set r} {{x {} unset} {x a unset} {x b unset} {x c unset}}
test {lappend in a proc runs the read traces of tclsh/1} {proc trd {args} { incr ::r }
proc tw {args} { incr ::w }
proc q1 {} { set ::r 0; set ::w 0; set h {1 2}; trace add variable h read trd; trace add variable h write tw; lappend h 3; lappend h 4; list $::r $::w }
proc q2 {} { set ::r 0; set ::w 0; set h {}; lappend h 1; lset h 0 x; trace add variable h read trd; trace add variable h write tw; for {set i 0} {$i < 3} {incr i} { lappend h $i; lset h $i y }; list $::r $::w $h }
proc ap {hv v} { upvar 1 $hv h; lappend h $v }
proc q3 {} { set ::r 0; set ::w 0; set h {}; trace add variable h read trd; trace add variable h write tw; ap h 1; ap h 2; list $::r $::w $h }
proc q4 {} { set ::r 0; set ::w 0; set h {1}; trace add variable h {read write} tw; lappend h 2; set x $h; list $::w $x }
proc q5 {} { set ::r 0; set h {1}; trace add variable h read trd; lappend h 2 3; lappend h; list $::r $h }
q1} {0 2}
test {lappend in a proc runs the read traces of tclsh/2} {proc trd {args} { incr ::r }
proc tw {args} { incr ::w }
proc q1 {} { set ::r 0; set ::w 0; set h {1 2}; trace add variable h read trd; trace add variable h write tw; lappend h 3; lappend h 4; list $::r $::w }
proc q2 {} { set ::r 0; set ::w 0; set h {}; lappend h 1; lset h 0 x; trace add variable h read trd; trace add variable h write tw; for {set i 0} {$i < 3} {incr i} { lappend h $i; lset h $i y }; list $::r $::w $h }
proc ap {hv v} { upvar 1 $hv h; lappend h $v }
proc q3 {} { set ::r 0; set ::w 0; set h {}; trace add variable h read trd; trace add variable h write tw; ap h 1; ap h 2; list $::r $::w $h }
proc q4 {} { set ::r 0; set ::w 0; set h {1}; trace add variable h {read write} tw; lappend h 2; set x $h; list $::w $x }
proc q5 {} { set ::r 0; set h {1}; trace add variable h read trd; lappend h 2 3; lappend h; list $::r $h }
q2} {3 6 {y y y 2}}
test {lappend in a proc runs the read traces of tclsh/3} {proc trd {args} { incr ::r }
proc tw {args} { incr ::w }
proc q1 {} { set ::r 0; set ::w 0; set h {1 2}; trace add variable h read trd; trace add variable h write tw; lappend h 3; lappend h 4; list $::r $::w }
proc q2 {} { set ::r 0; set ::w 0; set h {}; lappend h 1; lset h 0 x; trace add variable h read trd; trace add variable h write tw; for {set i 0} {$i < 3} {incr i} { lappend h $i; lset h $i y }; list $::r $::w $h }
proc ap {hv v} { upvar 1 $hv h; lappend h $v }
proc q3 {} { set ::r 0; set ::w 0; set h {}; trace add variable h read trd; trace add variable h write tw; ap h 1; ap h 2; list $::r $::w $h }
proc q4 {} { set ::r 0; set ::w 0; set h {1}; trace add variable h {read write} tw; lappend h 2; set x $h; list $::w $x }
proc q5 {} { set ::r 0; set h {1}; trace add variable h read trd; lappend h 2 3; lappend h; list $::r $h }
q3} {0 2 {1 2}}
test {lappend in a proc runs the read traces of tclsh/4} {proc trd {args} { incr ::r }
proc tw {args} { incr ::w }
proc q1 {} { set ::r 0; set ::w 0; set h {1 2}; trace add variable h read trd; trace add variable h write tw; lappend h 3; lappend h 4; list $::r $::w }
proc q2 {} { set ::r 0; set ::w 0; set h {}; lappend h 1; lset h 0 x; trace add variable h read trd; trace add variable h write tw; for {set i 0} {$i < 3} {incr i} { lappend h $i; lset h $i y }; list $::r $::w $h }
proc ap {hv v} { upvar 1 $hv h; lappend h $v }
proc q3 {} { set ::r 0; set ::w 0; set h {}; trace add variable h read trd; trace add variable h write tw; ap h 1; ap h 2; list $::r $::w $h }
proc q4 {} { set ::r 0; set ::w 0; set h {1}; trace add variable h {read write} tw; lappend h 2; set x $h; list $::w $x }
proc q5 {} { set ::r 0; set h {1}; trace add variable h read trd; lappend h 2 3; lappend h; list $::r $h }
q4} {2 {1 2}}
test {lappend in a proc runs the read traces of tclsh/5} {proc trd {args} { incr ::r }
proc tw {args} { incr ::w }
proc q1 {} { set ::r 0; set ::w 0; set h {1 2}; trace add variable h read trd; trace add variable h write tw; lappend h 3; lappend h 4; list $::r $::w }
proc q2 {} { set ::r 0; set ::w 0; set h {}; lappend h 1; lset h 0 x; trace add variable h read trd; trace add variable h write tw; for {set i 0} {$i < 3} {incr i} { lappend h $i; lset h $i y }; list $::r $::w $h }
proc ap {hv v} { upvar 1 $hv h; lappend h $v }
proc q3 {} { set ::r 0; set ::w 0; set h {}; trace add variable h read trd; trace add variable h write tw; ap h 1; ap h 2; list $::r $::w $h }
proc q4 {} { set ::r 0; set ::w 0; set h {1}; trace add variable h {read write} tw; lappend h 2; set x $h; list $::w $x }
proc q5 {} { set ::r 0; set h {1}; trace add variable h read trd; lappend h 2 3; lappend h; list $::r $h }
q5} {2 {1 2 3}}
test {lappend in a proc runs the read traces of tclsh/6} {proc trd {args} { incr ::r }; set ::r 0; set g {1}; trace add variable g read trd; lappend g 2; list $::r $g} {1 {1 2}}
test {info frame counts the backslash-newlines of a literal script after append} {proc abra {script} { append script "\n# end"; uplevel 1 $script }
string trim [eval "abra {\n\treturn \"\\\n\[dict get \[info frame 0\] line\]\"\n}"]} 3
test {info frame takes no backslash-newlines from a short literal at the start of a script} {proc foo args {}
proc q {s} { append s "\n#e"; uplevel 1 $s }
proc t {b} { uplevel 1 $b }
t {
	foo set "\
"
	q "set r \[dict get \[info frame 0\] line\]"
}} 1
test {an integer level of upvar and uplevel/1} {proc f {} {upvar [expr {1}] x v; incr v; uplevel [expr {1}] {incr x}}; proc g {} {set x 1; f; f; set x} ; g} 5
test {an integer level of upvar and uplevel/2} {proc f {} {upvar 0 a b; set b 3; list $a [catch {upvar [expr {7}] x y} m] $m}; f} {3 1 {bad level "7"}}
test {an integer level of upvar and uplevel/3} {proc f {} {uplevel [expr {1}]}; list [catch f m] $m} {1 {wrong # args: should be "uplevel ?level? command ?arg ...?"}}

# The -errorline of a computed script caught in a proc is the line of
# the catch in the body (execute-8.5).
test {catch of a computed script in a proc gives the line of the catch} {
    proc el1 {} {
	set s "set a 1\nerror FOO"
	catch $s m o
	return [dict get $o -errorline]
    }
    proc el2 {} {
	catch [list error FOO] m o
	return [dict get $o -errorline]
    }
    list [el1] [el2] [apply {{} {
	catch [list error FOO] m o
	dict get $o -errorline
    }}]
} {3 2 2}
