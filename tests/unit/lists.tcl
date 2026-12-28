# Tests of the list commands, moved from src/tests.zig (ztcl#1682).
# The format and the options of `test` are at the top of src/testhost.zig.
# A name with /N is case N of the Zig test with that name.

# The string of a list stays on the list for the next read, and
# a write in place ends it (#1656).
# A long range is a view of the buffer: a later write to the
# list or to the range changes only its own value.
test lists/1 list {}
test lists/2 {list a {} c} {a {} c}
test lists/3 {lindex {a b c} 1} b
test lists/4 {lindex {a b c} end} c
test lists/5 {lindex {a b c} end-1} b
test lists/6 {lindex {a b c} 5} {}
test lists/7 {lindex {a {b c} d} 1 1} c
test lists/8 {lindex {a {b c} d} {1 0}} b
test lists/9 {lindex {a b c}} {a b c}
test lists/10 {llength {}} 0
test lists/11 {llength {a b {c d}}} 3
test lists/12 "llength \"a {b\"" -error {unmatched open brace in list}
test lists/13 {set l {}; lappend l a; lappend l {b c} d; set l} {a {b c} d}
test lists/14 {set a [list 1 2]; set b $a; lappend a 3; lappend b 4; list $a $b} {{1 2 3} {1 2 4}}
test lists/15 {lrange {a b c d e} 1 3} {b c d}
test lists/16 {lrange {a b c d e} 3 end} {d e}
test lists/17 {lrange {a b c} 2 1} {}
test lists/18 {proc f1 {} { set l {a b c}; lappend l d; set s1 $l; string length $l; lset l 1 X; list [string length $l] $l $s1 }; f1} {7 {a X c d} {a b c d}}
test lists/19 {proc f2 {} { set l {{a b} c}; string length $l; lset l 0 1 Z; set l }; f2} {{a Z} c}
test lists/20 {proc f3 {} { set d {k 1 j 2}; dict set d k 5; string length $d; dict incr d k; dict set d j 9; set d }; f3} {k 6 j 9}
test lists/21 {proc f4 {} { set d {a {b 1}}; dict set d a b 2; string length $d; dict set d a b 3; set d }; f4} {a {b 3}}
test lists/22 {proc f5 {} { set l {}; foreach i {1 2 3} { lappend l $i; string length $l }; lappend l 4; list $l [string length $l] }; f5} {{1 2 3 4} 7}
test lists/23 {set l {}; for {set i 0} {$i < 200} {incr i} {lappend l $i}; set r [lrange $l 1 end-1]; lset l 5 x; lappend l y; list [llength $r] [lindex $r 4] [lindex $r end]} {198 5 198}
test lists/24 {set l {}; for {set i 0} {$i < 200} {incr i} {lappend l $i}; set r [lrange $l 1 end-1]; lset r 0 x; lappend r y; list [lindex $l 1] [lindex $l end] [llength $l] [lrange $r 0 1] [lindex $r end]} {1 199 200 {x 2} y}
test lists/25 {set l {}; for {set i 0} {$i < 200} {incr i} {lappend l $i}; set r [lrange $l 0 150]; lappend r z; lappend l w; list [lindex $r end] [lindex $l 151] [lindex $l end] [llength $r]} {z 151 w 152}
test lists/26 {proc f {} { set l {}; for {set i 0} {$i < 300} {incr i} { lappend l $i }; set r [lrange $l 100 end]; lset l 150 q; dict set d k [lrange $r 0 end]; list [lindex $r 50] [llength [dict get $d k]] }; f} {150 200}
test lists/27 {lsearch {a b c} b} 1
test lists/28 {lsearch {a b c} z} -1
test lists/29 {lsearch -exact {a* b} a*} 0
test lists/30 {lsearch {abc bcd} b*} 1
test lists/31 {lsearch -all -inline {a1 b a2} a*} {a1 a2}
test lists/32 {lsort {c a b}} {a b c}
test lists/33 {lsort -integer {10 9 100}} {9 10 100}
test lists/34 {lsort {10 9 100}} {10 100 9}
test lists/35 {lsort -decreasing -real {1.5 10 2}} {10 2 1.5}
test lists/36 {lsort -unique {b a b c a}} {a b c}
test lists/37 {lsort -index 1 {{a 2} {b 1}}} {{b 1} {a 2}}
test lists/38 {lreverse {a b c}} {c b a}
test lists/39 {linsert {a b c} 1 x y} {a x y b c}
test lists/40 {linsert {a b c} end x} {a b c x}
test lists/41 {lreplace {a b c d} 1 2 x} {a x d}
test lists/42 {lassign {1 2 3} a b; list $a $b} {1 2}
test lists/43 {lrepeat 3 a b} {a b a b a b}
test lists/44 {join {a b c} -} a-b-c
test lists/45 {join {a {b c}}} {a b c}
test lists/46 {split a,b,,c ,} {a b {} c}
test lists/47 {split abc {}} {a b c}
test lists/48 {split \u00e9x {}} {é x}
test lists/49 {split a\u00e9b\u00e9c \u00e9} {a b c}
test lists/50 {llength [split a\u4e00b {}]} 3
test lists/51 {split {a b}} {a b}
test lists/52 {concat {a b} { c } {} d} {a b c d}
test lists/53 concat {}
test lists/54 {list [expr {1 + 1}] [expr {1.0}] x} {2 1.0 x}
test lists/55 {lindex [list a\{b] 0} "a{b"
test lists/56 {list {} #a} {{} #a}
test lists/57 {list #a} {{#a}}

test {eval of a list value runs its words/1} {eval [list]} {}
test {eval of a list value runs its words/2} {set x [list set y {$z}]; eval $x; set y} {$z}
test {eval of a list value runs its words/3} {set l [list lset l 0 X]; eval $l; set l} {X l 0 X}
test {eval of a list value runs its words/4} {proc f {} {eval [list error boom]}; catch f; set errorInfo} {boom
    while executing
"error boom"
    ("eval" body line 1)
    invoked from within
"eval [list error boom]"
    (procedure "f" line 1)
    invoked from within
"f"}
test {eval of a list value runs its words/5} {proc d n {if {$n > 0} {eval [list d [expr {$n - 1}]]} else {info level}}; d 4} 5
test {eval of a list value runs its words/6} {catch {eval [list nosuch a]} m; set m} {invalid command name "nosuch"}

test {the list instructions read a tensor by its string form} {package require ztcl::tensor; set t [ztcl::tensor of {1 2 3}]; proc p {t} {set r {}; foreach x $t y {a b c d e} {lappend r $x$y}; set m [list $t {p q}]; lappend r [lindex $t 3 0] [lindex $m 0 3 0] [lmap x $t y {1} {set x}]; set u $t; lset u 3 0 9; lappend r $u}; p $t; p $t} {tensora f32b 3c {1.0 2.0 3.0d} e 1.0 1.0 {tensor f32 3 {1.0 2.0 3.0}} {tensor f32 3 {9 2.0 3.0}}} -ztcl {ztcl::tensor is a module of ztcl}

test {lindex checks each index after an index out of the list, as tclsh does/1} {lindex {a b} 5 bad} -error {bad index "bad": must be integer?[+-]integer? or end?[+-]integer?}
test {lindex checks each index after an index out of the list, as tclsh does/2} {lindex {a b} {5 bad}} -error {bad index "bad": must be integer?[+-]integer? or end?[+-]integer?}
test {lindex checks each index after an index out of the list, as tclsh does/3} {lindex {a b} -1 end+x} -error {bad index "end+x": must be integer?[+-]integer? or end?[+-]integer?}
test {lindex checks each index after an index out of the list, as tclsh does/4} {lindex {a b} 5 end-1 7} {}
test {lindex checks each index after an index out of the list, as tclsh does/5} {lindex {a {b c}} 1 9 1} {}

test {lset in a proc does not change the list of the caller/1} {proc f {l} {for {set i 0} {$i < 50} {incr i} {lset l 1 $i}; return $l}; set x {a b c}; list [f $x] $x} {{a 49 c} {a b c}}
test {lset in a proc does not change the list of the caller/2} {proc g {} {upvar 1 v w; lset w 0 z}; set v {a b}; g; set v} {z b}
test {lset in a proc does not change the list of the caller/3} {set v {a b c}; trace add variable v read {apply {{n i o} {set ::seen 1}}}; lset v 1 q; list $v $seen} {{a q c} 1}
test {lset in a proc does not change the list of the caller/4} {set v {a b c}; set r {}; foreach e $v {lset v 0 X; lappend r $e}; list $r $v} {{a b c} {X b c}}

test {lassign in a proc/1} {proc t {} {lassign {1 2 3 4} x y; list $x $y}; t} {1 2}
test {lassign in a proc/2} {proc t {} {set r [lassign {1 2 3 4} x y]; list $x $y $r}; t} {1 2 {3 4}}
test {lassign in a proc/3} {proc t {} {set r [lassign {1} x y z]; list $x $y $z $r}; t} {1 {} {} {}}
test {lassign in a proc/4} {proc t {} {lassign {a b} v(1) w; list [array get v] $w}; t} {{1 a} b}
test {lassign in a proc/5} {proc t {} {upvar 1 g l; lassign {p q} l m; list $l $m}; set g 0; t; set g} p
test {lassign in a proc/6} {proc t {} {trace add variable x write {apply {{a b c} {set ::hit 1}}}; lassign {5 6} x y; list $x $y $::hit}; t} {5 6 1}
test {lassign in a proc/7} {proc t {} {lassign {a {b c} d} x y; list $y}; t} {{b c}}
test {lassign in a proc/8} {proc t {} {catch {lassign {a {b} c} x y z} m; set m}; set hit {}; t} {}
test {lassign in a proc/9} {set s "a \{b"; proc t {s} {catch {lassign $s x} m; set m}; t $s} {unmatched open brace in list}
test {lassign in a proc/10} {proc t {} {lassign {1 2} x y}; rename lassign la2; proc lassign {args} {return hijack}; t} hijack

# The list word of each command compiles after the table of names of
# the command, and a nested lmap, foreach, or lassign adds its own
# table (ztcl#1230).
test {lassign, foreach, and lmap keep their names when the list word compiles a loop of its own/1} {foreach line {{a b} {c d}} { lassign [lmap v $line { string map {x y} $v }] p q; lappend o [list $p $q] }; set o} {{a b} {c d}}
test {lassign, foreach, and lmap keep their names when the list word compiles a loop of its own/2} {proc t {} {foreach line {{a b} {c d}} { lassign [lmap v $line { string map {x y} $v }] p q; lappend o [list $p $q] }; set o}; t} {{a b} {c d}}
test {lassign, foreach, and lmap keep their names when the list word compiles a loop of its own/3} {proc t {} {set r [lassign [lmap v {1 2 3} {set v}] p]; list $p $r}; t} {1 {2 3}}
test {lassign, foreach, and lmap keep their names when the list word compiles a loop of its own/4} {proc t {} {lassign [lassign {1 2 3} a] b c; list $a $b $c}; t} {1 2 3}
test {lassign, foreach, and lmap keep their names when the list word compiles a loop of its own/5} {proc t {} {foreach x [lmap v {a b} {set v}] { lappend o $x }; set o}; t} {a b}
test {lassign, foreach, and lmap keep their names when the list word compiles a loop of its own/6} {proc t {} {set o {}; foreach x [lassign {1 2 3} p] { lappend o $x }; list $o $p}; t} {{2 3} 1}
test {lassign, foreach, and lmap keep their names when the list word compiles a loop of its own/7} {proc t {} {foreach {a b} [lmap v {1 2 3 4} {set v}] { lappend o $a-$b }; set o}; t} {1-2 3-4}
test {lassign, foreach, and lmap keep their names when the list word compiles a loop of its own/8} {proc t {} {lmap x [lmap v {a b} {string toupper $v}] {set x}}; t} {A B}
test {lassign, foreach, and lmap keep their names when the list word compiles a loop of its own/9} {proc t {} {foreach x [foreach v {1 2} {}] y [lmap w {a b} {set w}] { lappend o $x/$y }; set o}; t} {/a /b}

test {lset in a proc/1} {proc t {} {set l {a b c}; lset l 1 Z; lset l end Q; lset l 0 {x y}; set l}; t} {{x y} Z Q}
test {lset in a proc/2} {proc t {} {set l {a b c}; catch {lset l 5 Z} m; list $l $m}; t} {{a b c} {list index out of range}}
test {lset in a proc/3} {proc t {} {set l {a b c}; set m [lset l 0 Z]; lset l 1 Y; list $l $m}; t} {{Z Y c} {Z b c}}
test {lset in a proc/4} {proc t {} {set l {a b c}; set k $l; lset l 0 Z; lset l 1 Y; list $l $k}; t} {{Z Y c} {a b c}}
test {lset in a proc/5} {set gl {o p}; proc t {} {global gl; lset gl 0 NEW; set gl}; t} {NEW p}
test {lset in a proc/6} {proc t {} {lset nope 0 x}; catch {t} m; set m} {can't read "nope": no such variable}
test {lset in a proc/7} {proc t {} {set l {a b c}; foreach e $l {lset l 0 X}; set l}; t} {X b c}
test {lset in a proc/8} {proc t {} {set l {a b c}; set r {}; foreach e $l {lset l 0 X; lappend r $e}; list $r $l}; t} {{a b c} {X b c}}
test {lset in a proc/9} {proc t {} {set l {a b}; lset l 0 1; lappend l c; lset l 1 2; set l}; t} {1 2 c}
test {lset in a proc/10} {proc t {} {set l {1 2 3 4}; lset l 0 9; dict set l 5 6; dict incr l 9; set l}; t} {9 3 3 4 5 6}
test {lset in a proc/11} {proc t {} {set l {a b}; lset l 0 1}; rename lset ls2; proc lset {args} {return hijack}; t} hijack

# A call for each level ran off the native stack at about 40,000
# levels. A list of one element with no space has the text of its
# element, so the text of each level is `a`.
test {the string form of a list of 200,000 nested lists/1} {string length $l} 1 -setup {set l a; for {set i 0} {$i < 200000} {incr i} {set l [list $l]}} -notclsh {tclsh runs off the native stack}
# The hash of a dict key needs the string form too.
test {the string form of a list of 200,000 nested lists/2} {set x {}; dict set x $l 1; list [dict size $x] [dict get $x a]} {1 1} -interp same -notclsh {tclsh runs off the native stack}
# The text of nested lists with braces, numbers, and empty elements.
test {the string form of a list of 200,000 nested lists/3} {list a [list b [list {c d} 1.5 2]] {} "e f"} {a {b {{c d} 1.5 2}} {} {e f}} -interp same -notclsh {tclsh runs off the native stack}
test {the string form of a list of 200,000 nested lists/4} {set m {a b}; for {set i 0} {$i < 3} {incr i} {set m [list $m x]}; set m} {{{{a b} x} x} x} -interp same -notclsh {tclsh runs off the native stack}
# 2,000 levels with two elements each: 2 braces and ` x` for a level.
test {the string form of a list of 200,000 nested lists/5} {set m {a b}; for {set i 0} {$i < 2000} {incr i} {set m [list $m x]}; string length $m} 8003 -interp same -notclsh {tclsh runs off the native stack}
test {the string form of a list of 200,000 nested lists/6} {expr {[lindex $m 0 0 0 0] eq [lindex [lindex [lindex [lindex $m 0] 0] 0] 0]}} 1 -interp same -notclsh {tclsh runs off the native stack}

# The results of tclsh 8.6.16 and 9.1.0. The procs compile at the
# first call, so each splice runs the op `lsplice`.
test {set x [lreplace $x ...] and [linsert] change the list in place, as Tcl gives it (#1657)/1} {proc K {x y} {set x}; proc f {} { set l {a b c d e}; for {set i 0} {$i < 5} {incr i} { set j [expr {4 - $i}]; set a [lindex $l $j]; set l [lreplace [K $l [set l {}]] $j $j [string toupper $a]] }; set l }; f} {A B C D E}
test {set x [lreplace $x ...] and [linsert] change the list in place, as Tcl gives it (#1657)/2} {proc K {x y} {set x}; proc f {} { set l {}; foreach x {1 2 3 4 5 6 7 8 9 10 11 12} { set l [linsert [K $l [set l {}]] 0 $x] }; set l }; f} {12 11 10 9 8 7 6 5 4 3 2 1}
test {set x [lreplace $x ...] and [linsert] change the list in place, as Tcl gives it (#1657)/3} {proc f {} { set l {a b c d e f}; set l [lreplace $l 1 3]; set l [lreplace $l end end]; set l [linsert $l end y z]; set l [linsert $l end-1 q]; set l }; f} {a e y q z}
test {set x [lreplace $x ...] and [linsert] change the list in place, as Tcl gives it (#1657)/4} {proc f {} { set l {a b c}; set m $l; set l [lreplace $l 0 0 X]; list $l $m }; f} {{X b c} {a b c}}
test {set x [lreplace $x ...] and [linsert] change the list in place, as Tcl gives it (#1657)/5} {proc K {x y} {set x}; proc f {} { set l {a b c}; set r [set l [lreplace [K $l [set l {}]] 1 1 Y]]; lappend l Z; list $r $l }; f} {{a Y c} {a Y c Z}}
test {set x [lreplace $x ...] and [linsert] change the list in place, as Tcl gives it (#1657)/6} {proc f {} { set l {a b c}; set l [lreplace $l 1 1 [lindex $l 0] [llength $l]]; set l }; f} {a a 3 c}
test {set x [lreplace $x ...] and [linsert] change the list in place, as Tcl gives it (#1657)/7} {proc K {x y} {set x}; proc f {} { set l {a b c}; catch {set l [lreplace [K $l [set l {}]] 0 0 $nosuch]}; list [info exists l] $l }; f} {1 {}}
test {set x [lreplace $x ...] and [linsert] change the list in place, as Tcl gives it (#1657)/8} {proc K {x y} {set x}; proc f {} { set l {a b c}; set l [lreplace [K $l [set l {}]] 0 0 $nosuch] }; catch f m o; dict get $o -errorinfo} {can't read "nosuch": no such variable
    while executing
"lreplace [K $l [set l {}]] 0 0 $nosuch"
    (procedure "f" line 1)
    invoked from within
"f"}
test {set x [lreplace $x ...] and [linsert] change the list in place, as Tcl gives it (#1657)/9} {proc f {} { set l {a b c}; set l [lreplace $l x 0 Q] }; catch f m o; dict get $o -errorinfo} {bad index "x": must be integer?[+-]integer? or end?[+-]integer?
    while executing
"lreplace $l x 0 Q"
    (procedure "f" line 1)
    invoked from within
"f"}
test {set x [lreplace $x ...] and [linsert] change the list in place, as Tcl gives it (#1657)/10} {proc K {x y} {set x}; proc f {} { set l {a b c}; catch {set l [lreplace [K $l [set l {}]] bad 0]}; set l }; f} {}
test {set x [lreplace $x ...] and [linsert] change the list in place, as Tcl gives it (#1657)/11} {proc f {} { set l "a \{b"; set l [lreplace $l 0 0 x] }; catch f m o; dict get $o -errorinfo} {unmatched open brace in list
    while executing
"lreplace $l 0 0 x"
    (procedure "f" line 1)
    invoked from within
"f"}
test {set x [lreplace $x ...] and [linsert] change the list in place, as Tcl gives it (#1657)/12} {proc f {} { set l [lreplace $nolist 0 0 x] }; catch f m o; dict get $o -errorinfo} {can't read "nolist": no such variable
    while executing
"lreplace $nolist 0 0 x"
    (procedure "f" line 1)
    invoked from within
"f"}
test {set x [lreplace $x ...] and [linsert] change the list in place, as Tcl gives it (#1657)/13} {proc f {} { set l {1 2 3}; set l [lreplace $l 10 12 x]; set l [lreplace $l -5 -1 y]; set l [linsert $l -3 z]; set l [linsert $l 99 w]; set l }; f} {z y 1 2 3 x w}
test {set x [lreplace $x ...] and [linsert] change the list in place, as Tcl gives it (#1657)/14} {proc f {} { set d {a 1 b 2}; dict get $d a; set d [lreplace $d 0 0 c]; list [dict get $d c] [catch {dict get $d a}] }; f} {1 1}
test {set x [lreplace $x ...] and [linsert] change the list in place, as Tcl gives it (#1657)/15} {proc K {x y} {set x}; proc f {} { set l {a b}; set l [lreplace [K $l [set l {}]] 0 0]; set l [lreplace [K $l [set l {}]] 0 0]; set l [linsert [K $l [set l {}]] 0 n]; set l }; f} n
test {set x [lreplace $x ...] and [linsert] change the list in place, as Tcl gives it (#1657)/16} {proc f {} { global G; set G {x y}; set G [lreplace $G 0 0 X]; set G }; f} {X y}
test {set x [lreplace $x ...] and [linsert] change the list in place, as Tcl gives it (#1657)/17} {proc K {x y} {return $y}; proc f {} { set l {a b c}; set l [lreplace [K $l [set l {}]] 0 0 X]; set l }; f} X
test {set x [lreplace $x ...] and [linsert] change the list in place, as Tcl gives it (#1657)/18} {proc K {x y} {return -level 0 $x}; proc f {} { set l {a b c}; set l [lreplace [K $l [set l {}]] 0 0 X]; set l }; f} {X b c}
test {set x [lreplace $x ...] and [linsert] change the list in place, as Tcl gives it (#1657)/19} {proc f {} { set l {a b c}; set l [lreplace [K $l [set l {}]] 0 0 X]; set l }; catch f m; set m} {invalid command name "K"}

# The results of tclsh 8.6.16; tclsh 9.1.0 gives the same, but for
# the message of the `{5}` case. Each proc compiles at the first
# call, so the reads run the op `list_shimmer`.
test {a list read of text keeps the text as the string form of the list (#284)/1} {proc f {} { set l "a  b"; llength $l; return $l }; f} {a  b}
test {a list read of text keeps the text as the string form of the list (#284)/2} {proc f {} { set s {set ::r1 [list a b]; set ::r2 c}; llength $s; eval $s; list $::r1 $::r2 $s }; f} {{a b} c {set ::r1 [list a b]; set ::r2 c}}
test {a list read of text keeps the text as the string form of the list (#284)/3} {proc f {} { set s {set ::u1 x; set ::u2 y}; lindex $s 0; uplevel #0 $s; list $::u1 $::u2 }; f} {x y}
test {a list read of text keeps the text as the string form of the list (#284)/4} {proc f {} { set x {{5}}; llength $x; list [catch {expr {$x + 1}} m] $m }; f} {1 {can't use non-numeric string as operand of "+"}}
test {a list read of text keeps the text as the string form of the list (#284)/5} {proc f {} { set x "   "; llength $x; list [string length $x] [expr {$x eq ""}] }; f} {3 0}
test {a list read of text keeps the text as the string form of the list (#284)/6} {proc f {} { set d {a 1 b 2 a 3}; set v [dict get $d a]; list $v $d [dict size $d] }; f} {3 {a 1 b 2 a 3} 2}
test {a list read of text keeps the text as the string form of the list (#284)/7} {proc f {} { set l {x  y z}; lindex $l end; lappend l w; list $l [llength $l] }; f} {{x y z w} 4}
test {a list read of text keeps the text as the string form of the list (#284)/8} {proc f {} { set l {x  y z}; llength $l; lset l 1 Q; set l }; f} {x Q z}
test {a list read of text keeps the text as the string form of the list (#284)/9} {proc f {} { set l {p q  r s}; lindex $l end-1; list [lindex $l end] [lindex $l end-3] [lindex $l end-4] [lindex $l 1+1] [lrange $l 1 end] $l }; f} {s p {} r {q r s} {p q  r s}}
test {a list read of text keeps the text as the string form of the list (#284)/10} {proc f {} { set l {a b c}; llength $l; set m $l; lappend m d; list $l $m }; f} {{a b c} {a b c d}}
test {a list read of text keeps the text as the string form of the list (#284)/11} {proc f {} { set l "a {b c} d"; dict exists $l a; list [lindex $l 1] $l }; f} {{b c} {a {b c} d}}
test {a list read of text keeps the text as the string form of the list (#284)/12} {proc f {} { set l {a b c}; llength $l; foreach v $l { append o $v }; list $o $l }; f} {abc {a b c}}
test {a list read of text keeps the text as the string form of the list (#284)/13} {proc f {} { set l "a b\t c"; llength $l; string length $l }; f} 6
test {a list read of text keeps the text as the string form of the list (#284)/14} {proc f {} { set ::g "k1 v1 k2 v2"; upvar #0 g gg; dict get $gg k2; list $::g [dict get $::g k1] }; f} {{k1 v1 k2 v2} v1}
test {a list read of text keeps the text as the string form of the list (#284)/15} {proc f {} { set l "a \{b"; llength $l }; f} -error {unmatched open brace in list}
test {a list read of text keeps the text as the string form of the list (#284)/16} {proc f {} { set l {1 2 3}; llength $l; expr {[lindex $l 0] + [lindex $l end]} }; f} 4
test {lset at the top level after lindex of the same list writes in place/1} {set a {1 2 3}; set b $a; set e [lindex $a 0]; lset a 0 9; list $a $b $e} {{9 2 3} {1 2 3} 1}
test {lset at the top level after lindex of the same list writes in place/2} {set a [list [list 1 2] 3]; set e [lindex $a 0]; lset a 0 0 9; list $a $e} {{{9 2} 3} {1 2}}
test {lset at the top level after lindex of the same list writes in place/3} {set a {1 2 3}; lset a 0 9; set e [lindex $a 0]; set b $a; lset a 0 8; list $a $b $e} {{8 2 3} {9 2 3} 9}
test {lset at the top level after lindex of the same list writes in place/4} {set a {x y}; lset a 0 q; set n [llength $a]; set d [dict get [lset a 1 r] q]; list $a $n $d} {{q r} 2 r}
test {lset at the top level after lindex of the same list writes in place/5} {set a {1 2 3}; lset a 0 9; trace add variable a read {apply {{n i o} {lset ::a 1 T}}}; set e [lindex $a 1]; list $e $a} {T {9 T 3}}
test {lset at the top level after lindex of the same list writes in place/6} {set a {1 2 3}; lset a 0 9; proc g {} {global a; set e [lindex $a 0]; lset a 0 7; return $e}; list [g] $a} {9 {7 2 3}}
test {lset at the top level after lindex of the same list writes in place/7} {namespace eval n {variable l {a b}; lset l 0 z; set e [lindex $l 0]; lset l 1 y}; list $n::l} {{z y}}
test {lset at the top level after lindex of the same list writes in place/8} {set a {1 2 3}; lset a 0 9; set v 1; list [lindex $a [expr {$v + 1}]] [lindex $a [expr {$v > 0 ? 0 : 2}]]} {3 9}
test {lset at the top level after lindex of the same list writes in place/9} {set a {1 2 3}; lset a 0 9; list [lindex $a [expr {[llength [set a {x}]] - 1}]] $a} {9 x}
test {lset at the top level after lindex of the same list writes in place/10} {proc tcl::mathfunc::f {} {set ::a {q}; return 0}; set a {1 2}; lset a 0 9; list [lindex $a [expr {f()}]] $a} {9 q}
test {lset at the top level after lindex of the same list writes in place/11} {proc g {} {set a {1 2 3}; lset a 0 9; list [lindex $a [expr {[llength [set a {x}]] - 1}]] $a}; g} {9 x}
test {lset at the top level after lindex of the same list writes in place/12} {set a {1 2 3}; set b $a; for {set i 0} {$i < 2} {incr i} { if {$i} { lset a $i 9 } }; list $a $b} {{1 9 3} {1 2 3}}
test {lset at the top level after lindex of the same list writes in place/13} {set a {1 2 3}; set r [if 1 { lset a 0 9 }]; lset a 1 8; list $r $a} {{9 2 3} {9 8 3}}
test {lset through upvar or global keeps the list owned/1} {proc l1 {hv i v} { upvar 1 $hv h; lset h $i $v; return }
proc rd {hv} { upvar 1 $hv h; set b $h; lset h 0 Z; return $b }
proc r1 {} { set h {1 2 3}; lset h 0 a; set k $h; l1 h 1 b; list $h $k }
proc r2 {} { set h {1 2 3}; lset h 0 a; l1 h 1 b; set b [rd h]; list $h $b }
proc r3 {} { set h {1 2 3}; lset h 0 a; l1 h 1 b; set e [lindex $h 1]; l1 h 1 c; list $h $e }
proc r4 {} { set h [list [list 1 2] 3]; lset h 0 0 x; set in [lindex $h 0]; l1 h 1 y; upvar 0 h g; lset g 0 1 q; list $h $in }
set ::ga {1 2 3}
proc g1 {} { global ga; lset ga 0 G; return }
proc r5 {} { lset ::ga 2 x; set c $::ga; g1; list $::ga $c }
namespace eval ns { variable nv {1 2}; proc n1 {} { variable nv; lset nv 0 N; return } }
proc r6 {} { ns::n1; set c $::ns::nv; ns::n1; list $::ns::nv $c }
proc r7 {} { set h {1 2 3}; trace add variable h write {apply {{a b c} {}}}; lset h 0 t; l1 h 1 u; set h }
proc r8 {} { array set A {k {1 2}}; lset A(k) 0 q; set c $A(k); upvar 0 A(k) e; lset e 1 w; list $A(k) $c }
r1} {{a b 3} {a 2 3}}
test {lset through upvar or global keeps the list owned/2} {proc l1 {hv i v} { upvar 1 $hv h; lset h $i $v; return }
proc rd {hv} { upvar 1 $hv h; set b $h; lset h 0 Z; return $b }
proc r1 {} { set h {1 2 3}; lset h 0 a; set k $h; l1 h 1 b; list $h $k }
proc r2 {} { set h {1 2 3}; lset h 0 a; l1 h 1 b; set b [rd h]; list $h $b }
proc r3 {} { set h {1 2 3}; lset h 0 a; l1 h 1 b; set e [lindex $h 1]; l1 h 1 c; list $h $e }
proc r4 {} { set h [list [list 1 2] 3]; lset h 0 0 x; set in [lindex $h 0]; l1 h 1 y; upvar 0 h g; lset g 0 1 q; list $h $in }
set ::ga {1 2 3}
proc g1 {} { global ga; lset ga 0 G; return }
proc r5 {} { lset ::ga 2 x; set c $::ga; g1; list $::ga $c }
namespace eval ns { variable nv {1 2}; proc n1 {} { variable nv; lset nv 0 N; return } }
proc r6 {} { ns::n1; set c $::ns::nv; ns::n1; list $::ns::nv $c }
proc r7 {} { set h {1 2 3}; trace add variable h write {apply {{a b c} {}}}; lset h 0 t; l1 h 1 u; set h }
proc r8 {} { array set A {k {1 2}}; lset A(k) 0 q; set c $A(k); upvar 0 A(k) e; lset e 1 w; list $A(k) $c }
r2} {{Z b 3} {a b 3}}
test {lset through upvar or global keeps the list owned/3} {proc l1 {hv i v} { upvar 1 $hv h; lset h $i $v; return }
proc rd {hv} { upvar 1 $hv h; set b $h; lset h 0 Z; return $b }
proc r1 {} { set h {1 2 3}; lset h 0 a; set k $h; l1 h 1 b; list $h $k }
proc r2 {} { set h {1 2 3}; lset h 0 a; l1 h 1 b; set b [rd h]; list $h $b }
proc r3 {} { set h {1 2 3}; lset h 0 a; l1 h 1 b; set e [lindex $h 1]; l1 h 1 c; list $h $e }
proc r4 {} { set h [list [list 1 2] 3]; lset h 0 0 x; set in [lindex $h 0]; l1 h 1 y; upvar 0 h g; lset g 0 1 q; list $h $in }
set ::ga {1 2 3}
proc g1 {} { global ga; lset ga 0 G; return }
proc r5 {} { lset ::ga 2 x; set c $::ga; g1; list $::ga $c }
namespace eval ns { variable nv {1 2}; proc n1 {} { variable nv; lset nv 0 N; return } }
proc r6 {} { ns::n1; set c $::ns::nv; ns::n1; list $::ns::nv $c }
proc r7 {} { set h {1 2 3}; trace add variable h write {apply {{a b c} {}}}; lset h 0 t; l1 h 1 u; set h }
proc r8 {} { array set A {k {1 2}}; lset A(k) 0 q; set c $A(k); upvar 0 A(k) e; lset e 1 w; list $A(k) $c }
r3} {{a c 3} b}
test {lset through upvar or global keeps the list owned/4} {proc l1 {hv i v} { upvar 1 $hv h; lset h $i $v; return }
proc rd {hv} { upvar 1 $hv h; set b $h; lset h 0 Z; return $b }
proc r1 {} { set h {1 2 3}; lset h 0 a; set k $h; l1 h 1 b; list $h $k }
proc r2 {} { set h {1 2 3}; lset h 0 a; l1 h 1 b; set b [rd h]; list $h $b }
proc r3 {} { set h {1 2 3}; lset h 0 a; l1 h 1 b; set e [lindex $h 1]; l1 h 1 c; list $h $e }
proc r4 {} { set h [list [list 1 2] 3]; lset h 0 0 x; set in [lindex $h 0]; l1 h 1 y; upvar 0 h g; lset g 0 1 q; list $h $in }
set ::ga {1 2 3}
proc g1 {} { global ga; lset ga 0 G; return }
proc r5 {} { lset ::ga 2 x; set c $::ga; g1; list $::ga $c }
namespace eval ns { variable nv {1 2}; proc n1 {} { variable nv; lset nv 0 N; return } }
proc r6 {} { ns::n1; set c $::ns::nv; ns::n1; list $::ns::nv $c }
proc r7 {} { set h {1 2 3}; trace add variable h write {apply {{a b c} {}}}; lset h 0 t; l1 h 1 u; set h }
proc r8 {} { array set A {k {1 2}}; lset A(k) 0 q; set c $A(k); upvar 0 A(k) e; lset e 1 w; list $A(k) $c }
r4} {{{x q} y} {x 2}}
test {lset through upvar or global keeps the list owned/5} {proc l1 {hv i v} { upvar 1 $hv h; lset h $i $v; return }
proc rd {hv} { upvar 1 $hv h; set b $h; lset h 0 Z; return $b }
proc r1 {} { set h {1 2 3}; lset h 0 a; set k $h; l1 h 1 b; list $h $k }
proc r2 {} { set h {1 2 3}; lset h 0 a; l1 h 1 b; set b [rd h]; list $h $b }
proc r3 {} { set h {1 2 3}; lset h 0 a; l1 h 1 b; set e [lindex $h 1]; l1 h 1 c; list $h $e }
proc r4 {} { set h [list [list 1 2] 3]; lset h 0 0 x; set in [lindex $h 0]; l1 h 1 y; upvar 0 h g; lset g 0 1 q; list $h $in }
set ::ga {1 2 3}
proc g1 {} { global ga; lset ga 0 G; return }
proc r5 {} { lset ::ga 2 x; set c $::ga; g1; list $::ga $c }
namespace eval ns { variable nv {1 2}; proc n1 {} { variable nv; lset nv 0 N; return } }
proc r6 {} { ns::n1; set c $::ns::nv; ns::n1; list $::ns::nv $c }
proc r7 {} { set h {1 2 3}; trace add variable h write {apply {{a b c} {}}}; lset h 0 t; l1 h 1 u; set h }
proc r8 {} { array set A {k {1 2}}; lset A(k) 0 q; set c $A(k); upvar 0 A(k) e; lset e 1 w; list $A(k) $c }
r5} {{G 2 x} {1 2 x}}
test {lset through upvar or global keeps the list owned/6} {proc l1 {hv i v} { upvar 1 $hv h; lset h $i $v; return }
proc rd {hv} { upvar 1 $hv h; set b $h; lset h 0 Z; return $b }
proc r1 {} { set h {1 2 3}; lset h 0 a; set k $h; l1 h 1 b; list $h $k }
proc r2 {} { set h {1 2 3}; lset h 0 a; l1 h 1 b; set b [rd h]; list $h $b }
proc r3 {} { set h {1 2 3}; lset h 0 a; l1 h 1 b; set e [lindex $h 1]; l1 h 1 c; list $h $e }
proc r4 {} { set h [list [list 1 2] 3]; lset h 0 0 x; set in [lindex $h 0]; l1 h 1 y; upvar 0 h g; lset g 0 1 q; list $h $in }
set ::ga {1 2 3}
proc g1 {} { global ga; lset ga 0 G; return }
proc r5 {} { lset ::ga 2 x; set c $::ga; g1; list $::ga $c }
namespace eval ns { variable nv {1 2}; proc n1 {} { variable nv; lset nv 0 N; return } }
proc r6 {} { ns::n1; set c $::ns::nv; ns::n1; list $::ns::nv $c }
proc r7 {} { set h {1 2 3}; trace add variable h write {apply {{a b c} {}}}; lset h 0 t; l1 h 1 u; set h }
proc r8 {} { array set A {k {1 2}}; lset A(k) 0 q; set c $A(k); upvar 0 A(k) e; lset e 1 w; list $A(k) $c }
r6} {{N 2} {N 2}}
test {lset through upvar or global keeps the list owned/7} {proc l1 {hv i v} { upvar 1 $hv h; lset h $i $v; return }
proc rd {hv} { upvar 1 $hv h; set b $h; lset h 0 Z; return $b }
proc r1 {} { set h {1 2 3}; lset h 0 a; set k $h; l1 h 1 b; list $h $k }
proc r2 {} { set h {1 2 3}; lset h 0 a; l1 h 1 b; set b [rd h]; list $h $b }
proc r3 {} { set h {1 2 3}; lset h 0 a; l1 h 1 b; set e [lindex $h 1]; l1 h 1 c; list $h $e }
proc r4 {} { set h [list [list 1 2] 3]; lset h 0 0 x; set in [lindex $h 0]; l1 h 1 y; upvar 0 h g; lset g 0 1 q; list $h $in }
set ::ga {1 2 3}
proc g1 {} { global ga; lset ga 0 G; return }
proc r5 {} { lset ::ga 2 x; set c $::ga; g1; list $::ga $c }
namespace eval ns { variable nv {1 2}; proc n1 {} { variable nv; lset nv 0 N; return } }
proc r6 {} { ns::n1; set c $::ns::nv; ns::n1; list $::ns::nv $c }
proc r7 {} { set h {1 2 3}; trace add variable h write {apply {{a b c} {}}}; lset h 0 t; l1 h 1 u; set h }
proc r8 {} { array set A {k {1 2}}; lset A(k) 0 q; set c $A(k); upvar 0 A(k) e; lset e 1 w; list $A(k) $c }
r7} {t u 3}
test {lset through upvar or global keeps the list owned/8} {proc l1 {hv i v} { upvar 1 $hv h; lset h $i $v; return }
proc rd {hv} { upvar 1 $hv h; set b $h; lset h 0 Z; return $b }
proc r1 {} { set h {1 2 3}; lset h 0 a; set k $h; l1 h 1 b; list $h $k }
proc r2 {} { set h {1 2 3}; lset h 0 a; l1 h 1 b; set b [rd h]; list $h $b }
proc r3 {} { set h {1 2 3}; lset h 0 a; l1 h 1 b; set e [lindex $h 1]; l1 h 1 c; list $h $e }
proc r4 {} { set h [list [list 1 2] 3]; lset h 0 0 x; set in [lindex $h 0]; l1 h 1 y; upvar 0 h g; lset g 0 1 q; list $h $in }
set ::ga {1 2 3}
proc g1 {} { global ga; lset ga 0 G; return }
proc r5 {} { lset ::ga 2 x; set c $::ga; g1; list $::ga $c }
namespace eval ns { variable nv {1 2}; proc n1 {} { variable nv; lset nv 0 N; return } }
proc r6 {} { ns::n1; set c $::ns::nv; ns::n1; list $::ns::nv $c }
proc r7 {} { set h {1 2 3}; trace add variable h write {apply {{a b c} {}}}; lset h 0 t; l1 h 1 u; set h }
proc r8 {} { array set A {k {1 2}}; lset A(k) 0 q; set c $A(k); upvar 0 A(k) e; lset e 1 w; list $A(k) $c }
r8} {{q w} {q 2}}
test {an lset at the end of a proc whose result the caller drops keeps the list owned/1} {proc l1 {hv i v} { upvar 1 $hv h; lset h $i $v }
proc l2 {hv i v} { upvar 1 $hv h; return [lset h $i $v] }
proc l3 {hv v} { upvar 1 $hv h; lset h 0 0 $v }
proc t1 {} { set h {1 2 3}; lset h 0 a; set r [l1 h 1 b]; l1 h 2 c; list $h $r }
proc t2 {} { set h {1 2 3}; lset h 0 a; l1 h 1 b; l1 h 2 c; set h }
proc t3 {} { set h {1 2 3}; lset h 0 a; catch {l1 h 1 b} r; l1 h 2 c; list $h $r }
proc t4 {} { set h {1 2 3}; lset h 0 a; set r [l2 h 1 b]; l1 h 2 c; list $h $r }
proc t5 {} { set h {{1 2} 3}; lset h 1 x; l3 h y; set in [lindex $h 0]; l3 h z; list $h $in }
proc t6 {} { set h {1 2 3}; lset h 0 a; set k [list [l1 h 1 b]]; l1 h 2 c; list $h $k }
proc t7 {} { set h {1 2 3}; lset h 0 a; if 1 { l1 h 1 b }; l1 h 2 c; set h }
proc t8 {} { set h {1 2 3}; lset h 0 a; set r [if 1 { l1 h 1 b }]; l1 h 2 c; list $h $r }
proc t9 {} { set h {1 2 3}; lset h 0 a; foreach x {1} { l1 h 1 b }; set r [lmap x {1} { l1 h 2 c }]; l1 h 0 d; list $h $r }
proc t10 {} { global L; set L {1 2 3}; lset L 0 a; trace add execution l1 leave {apply {{c code r op} {set ::seen $r}}}; l1 L 1 b; l1 L 2 c; trace remove execution l1 leave {apply {{c code r op} {set ::seen $r}}}; list $L $::seen }
proc t11 {} { set h {1 2 3}; lset h 0 a; l1 h 1 b; set r [uplevel 0 {l1 h 2 c}]; l1 h 0 d; list $h $r }
proc t12 {} { set h {1 2 3}; lset h 0 a; set r [eval {l1 h 1 b}]; l1 h 2 c; list $h $r }
proc rec {hv n} { upvar 1 $hv h; if {$n > 0} { rec h [expr {$n - 1}] }; lset h $n $n }
proc t13 {} { set h {a b c d}; lset h 0 x; set r [rec h 2]; rec h 3; list $h $r }
t1} {{a b c} {a b 3}}
test {an lset at the end of a proc whose result the caller drops keeps the list owned/2} {proc l1 {hv i v} { upvar 1 $hv h; lset h $i $v }
proc l2 {hv i v} { upvar 1 $hv h; return [lset h $i $v] }
proc l3 {hv v} { upvar 1 $hv h; lset h 0 0 $v }
proc t1 {} { set h {1 2 3}; lset h 0 a; set r [l1 h 1 b]; l1 h 2 c; list $h $r }
proc t2 {} { set h {1 2 3}; lset h 0 a; l1 h 1 b; l1 h 2 c; set h }
proc t3 {} { set h {1 2 3}; lset h 0 a; catch {l1 h 1 b} r; l1 h 2 c; list $h $r }
proc t4 {} { set h {1 2 3}; lset h 0 a; set r [l2 h 1 b]; l1 h 2 c; list $h $r }
proc t5 {} { set h {{1 2} 3}; lset h 1 x; l3 h y; set in [lindex $h 0]; l3 h z; list $h $in }
proc t6 {} { set h {1 2 3}; lset h 0 a; set k [list [l1 h 1 b]]; l1 h 2 c; list $h $k }
proc t7 {} { set h {1 2 3}; lset h 0 a; if 1 { l1 h 1 b }; l1 h 2 c; set h }
proc t8 {} { set h {1 2 3}; lset h 0 a; set r [if 1 { l1 h 1 b }]; l1 h 2 c; list $h $r }
proc t9 {} { set h {1 2 3}; lset h 0 a; foreach x {1} { l1 h 1 b }; set r [lmap x {1} { l1 h 2 c }]; l1 h 0 d; list $h $r }
proc t10 {} { global L; set L {1 2 3}; lset L 0 a; trace add execution l1 leave {apply {{c code r op} {set ::seen $r}}}; l1 L 1 b; l1 L 2 c; trace remove execution l1 leave {apply {{c code r op} {set ::seen $r}}}; list $L $::seen }
proc t11 {} { set h {1 2 3}; lset h 0 a; l1 h 1 b; set r [uplevel 0 {l1 h 2 c}]; l1 h 0 d; list $h $r }
proc t12 {} { set h {1 2 3}; lset h 0 a; set r [eval {l1 h 1 b}]; l1 h 2 c; list $h $r }
proc rec {hv n} { upvar 1 $hv h; if {$n > 0} { rec h [expr {$n - 1}] }; lset h $n $n }
proc t13 {} { set h {a b c d}; lset h 0 x; set r [rec h 2]; rec h 3; list $h $r }
t2} {a b c}
test {an lset at the end of a proc whose result the caller drops keeps the list owned/3} {proc l1 {hv i v} { upvar 1 $hv h; lset h $i $v }
proc l2 {hv i v} { upvar 1 $hv h; return [lset h $i $v] }
proc l3 {hv v} { upvar 1 $hv h; lset h 0 0 $v }
proc t1 {} { set h {1 2 3}; lset h 0 a; set r [l1 h 1 b]; l1 h 2 c; list $h $r }
proc t2 {} { set h {1 2 3}; lset h 0 a; l1 h 1 b; l1 h 2 c; set h }
proc t3 {} { set h {1 2 3}; lset h 0 a; catch {l1 h 1 b} r; l1 h 2 c; list $h $r }
proc t4 {} { set h {1 2 3}; lset h 0 a; set r [l2 h 1 b]; l1 h 2 c; list $h $r }
proc t5 {} { set h {{1 2} 3}; lset h 1 x; l3 h y; set in [lindex $h 0]; l3 h z; list $h $in }
proc t6 {} { set h {1 2 3}; lset h 0 a; set k [list [l1 h 1 b]]; l1 h 2 c; list $h $k }
proc t7 {} { set h {1 2 3}; lset h 0 a; if 1 { l1 h 1 b }; l1 h 2 c; set h }
proc t8 {} { set h {1 2 3}; lset h 0 a; set r [if 1 { l1 h 1 b }]; l1 h 2 c; list $h $r }
proc t9 {} { set h {1 2 3}; lset h 0 a; foreach x {1} { l1 h 1 b }; set r [lmap x {1} { l1 h 2 c }]; l1 h 0 d; list $h $r }
proc t10 {} { global L; set L {1 2 3}; lset L 0 a; trace add execution l1 leave {apply {{c code r op} {set ::seen $r}}}; l1 L 1 b; l1 L 2 c; trace remove execution l1 leave {apply {{c code r op} {set ::seen $r}}}; list $L $::seen }
proc t11 {} { set h {1 2 3}; lset h 0 a; l1 h 1 b; set r [uplevel 0 {l1 h 2 c}]; l1 h 0 d; list $h $r }
proc t12 {} { set h {1 2 3}; lset h 0 a; set r [eval {l1 h 1 b}]; l1 h 2 c; list $h $r }
proc rec {hv n} { upvar 1 $hv h; if {$n > 0} { rec h [expr {$n - 1}] }; lset h $n $n }
proc t13 {} { set h {a b c d}; lset h 0 x; set r [rec h 2]; rec h 3; list $h $r }
t3} {{a b c} {a b 3}}
test {an lset at the end of a proc whose result the caller drops keeps the list owned/4} {proc l1 {hv i v} { upvar 1 $hv h; lset h $i $v }
proc l2 {hv i v} { upvar 1 $hv h; return [lset h $i $v] }
proc l3 {hv v} { upvar 1 $hv h; lset h 0 0 $v }
proc t1 {} { set h {1 2 3}; lset h 0 a; set r [l1 h 1 b]; l1 h 2 c; list $h $r }
proc t2 {} { set h {1 2 3}; lset h 0 a; l1 h 1 b; l1 h 2 c; set h }
proc t3 {} { set h {1 2 3}; lset h 0 a; catch {l1 h 1 b} r; l1 h 2 c; list $h $r }
proc t4 {} { set h {1 2 3}; lset h 0 a; set r [l2 h 1 b]; l1 h 2 c; list $h $r }
proc t5 {} { set h {{1 2} 3}; lset h 1 x; l3 h y; set in [lindex $h 0]; l3 h z; list $h $in }
proc t6 {} { set h {1 2 3}; lset h 0 a; set k [list [l1 h 1 b]]; l1 h 2 c; list $h $k }
proc t7 {} { set h {1 2 3}; lset h 0 a; if 1 { l1 h 1 b }; l1 h 2 c; set h }
proc t8 {} { set h {1 2 3}; lset h 0 a; set r [if 1 { l1 h 1 b }]; l1 h 2 c; list $h $r }
proc t9 {} { set h {1 2 3}; lset h 0 a; foreach x {1} { l1 h 1 b }; set r [lmap x {1} { l1 h 2 c }]; l1 h 0 d; list $h $r }
proc t10 {} { global L; set L {1 2 3}; lset L 0 a; trace add execution l1 leave {apply {{c code r op} {set ::seen $r}}}; l1 L 1 b; l1 L 2 c; trace remove execution l1 leave {apply {{c code r op} {set ::seen $r}}}; list $L $::seen }
proc t11 {} { set h {1 2 3}; lset h 0 a; l1 h 1 b; set r [uplevel 0 {l1 h 2 c}]; l1 h 0 d; list $h $r }
proc t12 {} { set h {1 2 3}; lset h 0 a; set r [eval {l1 h 1 b}]; l1 h 2 c; list $h $r }
proc rec {hv n} { upvar 1 $hv h; if {$n > 0} { rec h [expr {$n - 1}] }; lset h $n $n }
proc t13 {} { set h {a b c d}; lset h 0 x; set r [rec h 2]; rec h 3; list $h $r }
t4} {{a b c} {a b 3}}
test {an lset at the end of a proc whose result the caller drops keeps the list owned/5} {proc l1 {hv i v} { upvar 1 $hv h; lset h $i $v }
proc l2 {hv i v} { upvar 1 $hv h; return [lset h $i $v] }
proc l3 {hv v} { upvar 1 $hv h; lset h 0 0 $v }
proc t1 {} { set h {1 2 3}; lset h 0 a; set r [l1 h 1 b]; l1 h 2 c; list $h $r }
proc t2 {} { set h {1 2 3}; lset h 0 a; l1 h 1 b; l1 h 2 c; set h }
proc t3 {} { set h {1 2 3}; lset h 0 a; catch {l1 h 1 b} r; l1 h 2 c; list $h $r }
proc t4 {} { set h {1 2 3}; lset h 0 a; set r [l2 h 1 b]; l1 h 2 c; list $h $r }
proc t5 {} { set h {{1 2} 3}; lset h 1 x; l3 h y; set in [lindex $h 0]; l3 h z; list $h $in }
proc t6 {} { set h {1 2 3}; lset h 0 a; set k [list [l1 h 1 b]]; l1 h 2 c; list $h $k }
proc t7 {} { set h {1 2 3}; lset h 0 a; if 1 { l1 h 1 b }; l1 h 2 c; set h }
proc t8 {} { set h {1 2 3}; lset h 0 a; set r [if 1 { l1 h 1 b }]; l1 h 2 c; list $h $r }
proc t9 {} { set h {1 2 3}; lset h 0 a; foreach x {1} { l1 h 1 b }; set r [lmap x {1} { l1 h 2 c }]; l1 h 0 d; list $h $r }
proc t10 {} { global L; set L {1 2 3}; lset L 0 a; trace add execution l1 leave {apply {{c code r op} {set ::seen $r}}}; l1 L 1 b; l1 L 2 c; trace remove execution l1 leave {apply {{c code r op} {set ::seen $r}}}; list $L $::seen }
proc t11 {} { set h {1 2 3}; lset h 0 a; l1 h 1 b; set r [uplevel 0 {l1 h 2 c}]; l1 h 0 d; list $h $r }
proc t12 {} { set h {1 2 3}; lset h 0 a; set r [eval {l1 h 1 b}]; l1 h 2 c; list $h $r }
proc rec {hv n} { upvar 1 $hv h; if {$n > 0} { rec h [expr {$n - 1}] }; lset h $n $n }
proc t13 {} { set h {a b c d}; lset h 0 x; set r [rec h 2]; rec h 3; list $h $r }
t5} {{{z 2} x} {y 2}}
test {an lset at the end of a proc whose result the caller drops keeps the list owned/6} {proc l1 {hv i v} { upvar 1 $hv h; lset h $i $v }
proc l2 {hv i v} { upvar 1 $hv h; return [lset h $i $v] }
proc l3 {hv v} { upvar 1 $hv h; lset h 0 0 $v }
proc t1 {} { set h {1 2 3}; lset h 0 a; set r [l1 h 1 b]; l1 h 2 c; list $h $r }
proc t2 {} { set h {1 2 3}; lset h 0 a; l1 h 1 b; l1 h 2 c; set h }
proc t3 {} { set h {1 2 3}; lset h 0 a; catch {l1 h 1 b} r; l1 h 2 c; list $h $r }
proc t4 {} { set h {1 2 3}; lset h 0 a; set r [l2 h 1 b]; l1 h 2 c; list $h $r }
proc t5 {} { set h {{1 2} 3}; lset h 1 x; l3 h y; set in [lindex $h 0]; l3 h z; list $h $in }
proc t6 {} { set h {1 2 3}; lset h 0 a; set k [list [l1 h 1 b]]; l1 h 2 c; list $h $k }
proc t7 {} { set h {1 2 3}; lset h 0 a; if 1 { l1 h 1 b }; l1 h 2 c; set h }
proc t8 {} { set h {1 2 3}; lset h 0 a; set r [if 1 { l1 h 1 b }]; l1 h 2 c; list $h $r }
proc t9 {} { set h {1 2 3}; lset h 0 a; foreach x {1} { l1 h 1 b }; set r [lmap x {1} { l1 h 2 c }]; l1 h 0 d; list $h $r }
proc t10 {} { global L; set L {1 2 3}; lset L 0 a; trace add execution l1 leave {apply {{c code r op} {set ::seen $r}}}; l1 L 1 b; l1 L 2 c; trace remove execution l1 leave {apply {{c code r op} {set ::seen $r}}}; list $L $::seen }
proc t11 {} { set h {1 2 3}; lset h 0 a; l1 h 1 b; set r [uplevel 0 {l1 h 2 c}]; l1 h 0 d; list $h $r }
proc t12 {} { set h {1 2 3}; lset h 0 a; set r [eval {l1 h 1 b}]; l1 h 2 c; list $h $r }
proc rec {hv n} { upvar 1 $hv h; if {$n > 0} { rec h [expr {$n - 1}] }; lset h $n $n }
proc t13 {} { set h {a b c d}; lset h 0 x; set r [rec h 2]; rec h 3; list $h $r }
t6} {{a b c} {{a b 3}}}
test {an lset at the end of a proc whose result the caller drops keeps the list owned/7} {proc l1 {hv i v} { upvar 1 $hv h; lset h $i $v }
proc l2 {hv i v} { upvar 1 $hv h; return [lset h $i $v] }
proc l3 {hv v} { upvar 1 $hv h; lset h 0 0 $v }
proc t1 {} { set h {1 2 3}; lset h 0 a; set r [l1 h 1 b]; l1 h 2 c; list $h $r }
proc t2 {} { set h {1 2 3}; lset h 0 a; l1 h 1 b; l1 h 2 c; set h }
proc t3 {} { set h {1 2 3}; lset h 0 a; catch {l1 h 1 b} r; l1 h 2 c; list $h $r }
proc t4 {} { set h {1 2 3}; lset h 0 a; set r [l2 h 1 b]; l1 h 2 c; list $h $r }
proc t5 {} { set h {{1 2} 3}; lset h 1 x; l3 h y; set in [lindex $h 0]; l3 h z; list $h $in }
proc t6 {} { set h {1 2 3}; lset h 0 a; set k [list [l1 h 1 b]]; l1 h 2 c; list $h $k }
proc t7 {} { set h {1 2 3}; lset h 0 a; if 1 { l1 h 1 b }; l1 h 2 c; set h }
proc t8 {} { set h {1 2 3}; lset h 0 a; set r [if 1 { l1 h 1 b }]; l1 h 2 c; list $h $r }
proc t9 {} { set h {1 2 3}; lset h 0 a; foreach x {1} { l1 h 1 b }; set r [lmap x {1} { l1 h 2 c }]; l1 h 0 d; list $h $r }
proc t10 {} { global L; set L {1 2 3}; lset L 0 a; trace add execution l1 leave {apply {{c code r op} {set ::seen $r}}}; l1 L 1 b; l1 L 2 c; trace remove execution l1 leave {apply {{c code r op} {set ::seen $r}}}; list $L $::seen }
proc t11 {} { set h {1 2 3}; lset h 0 a; l1 h 1 b; set r [uplevel 0 {l1 h 2 c}]; l1 h 0 d; list $h $r }
proc t12 {} { set h {1 2 3}; lset h 0 a; set r [eval {l1 h 1 b}]; l1 h 2 c; list $h $r }
proc rec {hv n} { upvar 1 $hv h; if {$n > 0} { rec h [expr {$n - 1}] }; lset h $n $n }
proc t13 {} { set h {a b c d}; lset h 0 x; set r [rec h 2]; rec h 3; list $h $r }
t7} {a b c}
test {an lset at the end of a proc whose result the caller drops keeps the list owned/8} {proc l1 {hv i v} { upvar 1 $hv h; lset h $i $v }
proc l2 {hv i v} { upvar 1 $hv h; return [lset h $i $v] }
proc l3 {hv v} { upvar 1 $hv h; lset h 0 0 $v }
proc t1 {} { set h {1 2 3}; lset h 0 a; set r [l1 h 1 b]; l1 h 2 c; list $h $r }
proc t2 {} { set h {1 2 3}; lset h 0 a; l1 h 1 b; l1 h 2 c; set h }
proc t3 {} { set h {1 2 3}; lset h 0 a; catch {l1 h 1 b} r; l1 h 2 c; list $h $r }
proc t4 {} { set h {1 2 3}; lset h 0 a; set r [l2 h 1 b]; l1 h 2 c; list $h $r }
proc t5 {} { set h {{1 2} 3}; lset h 1 x; l3 h y; set in [lindex $h 0]; l3 h z; list $h $in }
proc t6 {} { set h {1 2 3}; lset h 0 a; set k [list [l1 h 1 b]]; l1 h 2 c; list $h $k }
proc t7 {} { set h {1 2 3}; lset h 0 a; if 1 { l1 h 1 b }; l1 h 2 c; set h }
proc t8 {} { set h {1 2 3}; lset h 0 a; set r [if 1 { l1 h 1 b }]; l1 h 2 c; list $h $r }
proc t9 {} { set h {1 2 3}; lset h 0 a; foreach x {1} { l1 h 1 b }; set r [lmap x {1} { l1 h 2 c }]; l1 h 0 d; list $h $r }
proc t10 {} { global L; set L {1 2 3}; lset L 0 a; trace add execution l1 leave {apply {{c code r op} {set ::seen $r}}}; l1 L 1 b; l1 L 2 c; trace remove execution l1 leave {apply {{c code r op} {set ::seen $r}}}; list $L $::seen }
proc t11 {} { set h {1 2 3}; lset h 0 a; l1 h 1 b; set r [uplevel 0 {l1 h 2 c}]; l1 h 0 d; list $h $r }
proc t12 {} { set h {1 2 3}; lset h 0 a; set r [eval {l1 h 1 b}]; l1 h 2 c; list $h $r }
proc rec {hv n} { upvar 1 $hv h; if {$n > 0} { rec h [expr {$n - 1}] }; lset h $n $n }
proc t13 {} { set h {a b c d}; lset h 0 x; set r [rec h 2]; rec h 3; list $h $r }
t8} {{a b c} {a b 3}}
test {an lset at the end of a proc whose result the caller drops keeps the list owned/9} {proc l1 {hv i v} { upvar 1 $hv h; lset h $i $v }
proc l2 {hv i v} { upvar 1 $hv h; return [lset h $i $v] }
proc l3 {hv v} { upvar 1 $hv h; lset h 0 0 $v }
proc t1 {} { set h {1 2 3}; lset h 0 a; set r [l1 h 1 b]; l1 h 2 c; list $h $r }
proc t2 {} { set h {1 2 3}; lset h 0 a; l1 h 1 b; l1 h 2 c; set h }
proc t3 {} { set h {1 2 3}; lset h 0 a; catch {l1 h 1 b} r; l1 h 2 c; list $h $r }
proc t4 {} { set h {1 2 3}; lset h 0 a; set r [l2 h 1 b]; l1 h 2 c; list $h $r }
proc t5 {} { set h {{1 2} 3}; lset h 1 x; l3 h y; set in [lindex $h 0]; l3 h z; list $h $in }
proc t6 {} { set h {1 2 3}; lset h 0 a; set k [list [l1 h 1 b]]; l1 h 2 c; list $h $k }
proc t7 {} { set h {1 2 3}; lset h 0 a; if 1 { l1 h 1 b }; l1 h 2 c; set h }
proc t8 {} { set h {1 2 3}; lset h 0 a; set r [if 1 { l1 h 1 b }]; l1 h 2 c; list $h $r }
proc t9 {} { set h {1 2 3}; lset h 0 a; foreach x {1} { l1 h 1 b }; set r [lmap x {1} { l1 h 2 c }]; l1 h 0 d; list $h $r }
proc t10 {} { global L; set L {1 2 3}; lset L 0 a; trace add execution l1 leave {apply {{c code r op} {set ::seen $r}}}; l1 L 1 b; l1 L 2 c; trace remove execution l1 leave {apply {{c code r op} {set ::seen $r}}}; list $L $::seen }
proc t11 {} { set h {1 2 3}; lset h 0 a; l1 h 1 b; set r [uplevel 0 {l1 h 2 c}]; l1 h 0 d; list $h $r }
proc t12 {} { set h {1 2 3}; lset h 0 a; set r [eval {l1 h 1 b}]; l1 h 2 c; list $h $r }
proc rec {hv n} { upvar 1 $hv h; if {$n > 0} { rec h [expr {$n - 1}] }; lset h $n $n }
proc t13 {} { set h {a b c d}; lset h 0 x; set r [rec h 2]; rec h 3; list $h $r }
t9} {{d b c} {{a b c}}}
test {an lset at the end of a proc whose result the caller drops keeps the list owned/10} {proc l1 {hv i v} { upvar 1 $hv h; lset h $i $v }
proc l2 {hv i v} { upvar 1 $hv h; return [lset h $i $v] }
proc l3 {hv v} { upvar 1 $hv h; lset h 0 0 $v }
proc t1 {} { set h {1 2 3}; lset h 0 a; set r [l1 h 1 b]; l1 h 2 c; list $h $r }
proc t2 {} { set h {1 2 3}; lset h 0 a; l1 h 1 b; l1 h 2 c; set h }
proc t3 {} { set h {1 2 3}; lset h 0 a; catch {l1 h 1 b} r; l1 h 2 c; list $h $r }
proc t4 {} { set h {1 2 3}; lset h 0 a; set r [l2 h 1 b]; l1 h 2 c; list $h $r }
proc t5 {} { set h {{1 2} 3}; lset h 1 x; l3 h y; set in [lindex $h 0]; l3 h z; list $h $in }
proc t6 {} { set h {1 2 3}; lset h 0 a; set k [list [l1 h 1 b]]; l1 h 2 c; list $h $k }
proc t7 {} { set h {1 2 3}; lset h 0 a; if 1 { l1 h 1 b }; l1 h 2 c; set h }
proc t8 {} { set h {1 2 3}; lset h 0 a; set r [if 1 { l1 h 1 b }]; l1 h 2 c; list $h $r }
proc t9 {} { set h {1 2 3}; lset h 0 a; foreach x {1} { l1 h 1 b }; set r [lmap x {1} { l1 h 2 c }]; l1 h 0 d; list $h $r }
proc t10 {} { global L; set L {1 2 3}; lset L 0 a; trace add execution l1 leave {apply {{c code r op} {set ::seen $r}}}; l1 L 1 b; l1 L 2 c; trace remove execution l1 leave {apply {{c code r op} {set ::seen $r}}}; list $L $::seen }
proc t11 {} { set h {1 2 3}; lset h 0 a; l1 h 1 b; set r [uplevel 0 {l1 h 2 c}]; l1 h 0 d; list $h $r }
proc t12 {} { set h {1 2 3}; lset h 0 a; set r [eval {l1 h 1 b}]; l1 h 2 c; list $h $r }
proc rec {hv n} { upvar 1 $hv h; if {$n > 0} { rec h [expr {$n - 1}] }; lset h $n $n }
proc t13 {} { set h {a b c d}; lset h 0 x; set r [rec h 2]; rec h 3; list $h $r }
t10} {{a b c} {a b c}}
test {an lset at the end of a proc whose result the caller drops keeps the list owned/11} {proc l1 {hv i v} { upvar 1 $hv h; lset h $i $v }
proc l2 {hv i v} { upvar 1 $hv h; return [lset h $i $v] }
proc l3 {hv v} { upvar 1 $hv h; lset h 0 0 $v }
proc t1 {} { set h {1 2 3}; lset h 0 a; set r [l1 h 1 b]; l1 h 2 c; list $h $r }
proc t2 {} { set h {1 2 3}; lset h 0 a; l1 h 1 b; l1 h 2 c; set h }
proc t3 {} { set h {1 2 3}; lset h 0 a; catch {l1 h 1 b} r; l1 h 2 c; list $h $r }
proc t4 {} { set h {1 2 3}; lset h 0 a; set r [l2 h 1 b]; l1 h 2 c; list $h $r }
proc t5 {} { set h {{1 2} 3}; lset h 1 x; l3 h y; set in [lindex $h 0]; l3 h z; list $h $in }
proc t6 {} { set h {1 2 3}; lset h 0 a; set k [list [l1 h 1 b]]; l1 h 2 c; list $h $k }
proc t7 {} { set h {1 2 3}; lset h 0 a; if 1 { l1 h 1 b }; l1 h 2 c; set h }
proc t8 {} { set h {1 2 3}; lset h 0 a; set r [if 1 { l1 h 1 b }]; l1 h 2 c; list $h $r }
proc t9 {} { set h {1 2 3}; lset h 0 a; foreach x {1} { l1 h 1 b }; set r [lmap x {1} { l1 h 2 c }]; l1 h 0 d; list $h $r }
proc t10 {} { global L; set L {1 2 3}; lset L 0 a; trace add execution l1 leave {apply {{c code r op} {set ::seen $r}}}; l1 L 1 b; l1 L 2 c; trace remove execution l1 leave {apply {{c code r op} {set ::seen $r}}}; list $L $::seen }
proc t11 {} { set h {1 2 3}; lset h 0 a; l1 h 1 b; set r [uplevel 0 {l1 h 2 c}]; l1 h 0 d; list $h $r }
proc t12 {} { set h {1 2 3}; lset h 0 a; set r [eval {l1 h 1 b}]; l1 h 2 c; list $h $r }
proc rec {hv n} { upvar 1 $hv h; if {$n > 0} { rec h [expr {$n - 1}] }; lset h $n $n }
proc t13 {} { set h {a b c d}; lset h 0 x; set r [rec h 2]; rec h 3; list $h $r }
t11} {{d b c} {a b c}}
test {an lset at the end of a proc whose result the caller drops keeps the list owned/12} {proc l1 {hv i v} { upvar 1 $hv h; lset h $i $v }
proc l2 {hv i v} { upvar 1 $hv h; return [lset h $i $v] }
proc l3 {hv v} { upvar 1 $hv h; lset h 0 0 $v }
proc t1 {} { set h {1 2 3}; lset h 0 a; set r [l1 h 1 b]; l1 h 2 c; list $h $r }
proc t2 {} { set h {1 2 3}; lset h 0 a; l1 h 1 b; l1 h 2 c; set h }
proc t3 {} { set h {1 2 3}; lset h 0 a; catch {l1 h 1 b} r; l1 h 2 c; list $h $r }
proc t4 {} { set h {1 2 3}; lset h 0 a; set r [l2 h 1 b]; l1 h 2 c; list $h $r }
proc t5 {} { set h {{1 2} 3}; lset h 1 x; l3 h y; set in [lindex $h 0]; l3 h z; list $h $in }
proc t6 {} { set h {1 2 3}; lset h 0 a; set k [list [l1 h 1 b]]; l1 h 2 c; list $h $k }
proc t7 {} { set h {1 2 3}; lset h 0 a; if 1 { l1 h 1 b }; l1 h 2 c; set h }
proc t8 {} { set h {1 2 3}; lset h 0 a; set r [if 1 { l1 h 1 b }]; l1 h 2 c; list $h $r }
proc t9 {} { set h {1 2 3}; lset h 0 a; foreach x {1} { l1 h 1 b }; set r [lmap x {1} { l1 h 2 c }]; l1 h 0 d; list $h $r }
proc t10 {} { global L; set L {1 2 3}; lset L 0 a; trace add execution l1 leave {apply {{c code r op} {set ::seen $r}}}; l1 L 1 b; l1 L 2 c; trace remove execution l1 leave {apply {{c code r op} {set ::seen $r}}}; list $L $::seen }
proc t11 {} { set h {1 2 3}; lset h 0 a; l1 h 1 b; set r [uplevel 0 {l1 h 2 c}]; l1 h 0 d; list $h $r }
proc t12 {} { set h {1 2 3}; lset h 0 a; set r [eval {l1 h 1 b}]; l1 h 2 c; list $h $r }
proc rec {hv n} { upvar 1 $hv h; if {$n > 0} { rec h [expr {$n - 1}] }; lset h $n $n }
proc t13 {} { set h {a b c d}; lset h 0 x; set r [rec h 2]; rec h 3; list $h $r }
t12} {{a b c} {a b 3}}
test {an lset at the end of a proc whose result the caller drops keeps the list owned/13} {proc l1 {hv i v} { upvar 1 $hv h; lset h $i $v }
proc l2 {hv i v} { upvar 1 $hv h; return [lset h $i $v] }
proc l3 {hv v} { upvar 1 $hv h; lset h 0 0 $v }
proc t1 {} { set h {1 2 3}; lset h 0 a; set r [l1 h 1 b]; l1 h 2 c; list $h $r }
proc t2 {} { set h {1 2 3}; lset h 0 a; l1 h 1 b; l1 h 2 c; set h }
proc t3 {} { set h {1 2 3}; lset h 0 a; catch {l1 h 1 b} r; l1 h 2 c; list $h $r }
proc t4 {} { set h {1 2 3}; lset h 0 a; set r [l2 h 1 b]; l1 h 2 c; list $h $r }
proc t5 {} { set h {{1 2} 3}; lset h 1 x; l3 h y; set in [lindex $h 0]; l3 h z; list $h $in }
proc t6 {} { set h {1 2 3}; lset h 0 a; set k [list [l1 h 1 b]]; l1 h 2 c; list $h $k }
proc t7 {} { set h {1 2 3}; lset h 0 a; if 1 { l1 h 1 b }; l1 h 2 c; set h }
proc t8 {} { set h {1 2 3}; lset h 0 a; set r [if 1 { l1 h 1 b }]; l1 h 2 c; list $h $r }
proc t9 {} { set h {1 2 3}; lset h 0 a; foreach x {1} { l1 h 1 b }; set r [lmap x {1} { l1 h 2 c }]; l1 h 0 d; list $h $r }
proc t10 {} { global L; set L {1 2 3}; lset L 0 a; trace add execution l1 leave {apply {{c code r op} {set ::seen $r}}}; l1 L 1 b; l1 L 2 c; trace remove execution l1 leave {apply {{c code r op} {set ::seen $r}}}; list $L $::seen }
proc t11 {} { set h {1 2 3}; lset h 0 a; l1 h 1 b; set r [uplevel 0 {l1 h 2 c}]; l1 h 0 d; list $h $r }
proc t12 {} { set h {1 2 3}; lset h 0 a; set r [eval {l1 h 1 b}]; l1 h 2 c; list $h $r }
proc rec {hv n} { upvar 1 $hv h; if {$n > 0} { rec h [expr {$n - 1}] }; lset h $n $n }
proc t13 {} { set h {a b c d}; lset h 0 x; set r [rec h 2]; rec h 3; list $h $r }
t13} {{0 1 2 3} {0 1 2 d}}
test {lappend keeps a list owned when its result goes nowhere/1} {proc a1 {} { set h {}; lappend h 1; lappend h 2; set k $h; lappend h 3; lset h 0 x; list $h $k }
proc a2 {} { set h {1 2}; set k $h; lappend h 3; lset h 0 x; lappend h 4; lset h 1 y; list $h $k }
proc a3 {} { set h {}; for {set i 0} {$i < 20} {incr i} { lappend h $i; lset h $i [expr {$i * 2}] }; set r [lappend h z]; lset h 0 Q; list [lrange $h 0 2] [lrange $r 0 2] [llength $h] }
proc a4 {} { set h [list [list 1 2]]; lappend h 3; lset h 0 0 x; set in [lindex $h 0]; lappend h 4; lset h 0 1 y; list $h $in }
proc ap {hv v} { upvar 1 $hv h; lappend h $v }
proc a5 {} { set h {1}; ap h 2; lset h 0 x; set r [ap h 3]; lset h 1 y; list $h $r }
proc a6 {} { set h {1 2}; set v [lrange $h 0 end]; lappend h 3; lappend h 4; lset h 0 x; list $h $v }
proc a7 {} { set h {1 2 3}; set short [lrange $h 0 1]; lappend short q; lset short 0 z; lappend h r; list $h $short }
proc a8 {} { set h {}; lappend h a; catch {lappend h b} r; lset h 0 z; list $h $r }
proc a9 {} { set h {1 2}; trace add variable h write {apply {{a b c} {}}}; lappend h 3; lset h 0 x; set h }
proc a10 {} { set h {}; foreach x {1 2 3} { lappend h $x }; set k [lmap y {1} { lappend h 4 }]; lset h 0 z; list $h $k }
a1} {{x 2 3} {1 2}}
test {lappend keeps a list owned when its result goes nowhere/2} {proc a1 {} { set h {}; lappend h 1; lappend h 2; set k $h; lappend h 3; lset h 0 x; list $h $k }
proc a2 {} { set h {1 2}; set k $h; lappend h 3; lset h 0 x; lappend h 4; lset h 1 y; list $h $k }
proc a3 {} { set h {}; for {set i 0} {$i < 20} {incr i} { lappend h $i; lset h $i [expr {$i * 2}] }; set r [lappend h z]; lset h 0 Q; list [lrange $h 0 2] [lrange $r 0 2] [llength $h] }
proc a4 {} { set h [list [list 1 2]]; lappend h 3; lset h 0 0 x; set in [lindex $h 0]; lappend h 4; lset h 0 1 y; list $h $in }
proc ap {hv v} { upvar 1 $hv h; lappend h $v }
proc a5 {} { set h {1}; ap h 2; lset h 0 x; set r [ap h 3]; lset h 1 y; list $h $r }
proc a6 {} { set h {1 2}; set v [lrange $h 0 end]; lappend h 3; lappend h 4; lset h 0 x; list $h $v }
proc a7 {} { set h {1 2 3}; set short [lrange $h 0 1]; lappend short q; lset short 0 z; lappend h r; list $h $short }
proc a8 {} { set h {}; lappend h a; catch {lappend h b} r; lset h 0 z; list $h $r }
proc a9 {} { set h {1 2}; trace add variable h write {apply {{a b c} {}}}; lappend h 3; lset h 0 x; set h }
proc a10 {} { set h {}; foreach x {1 2 3} { lappend h $x }; set k [lmap y {1} { lappend h 4 }]; lset h 0 z; list $h $k }
a2} {{x y 3 4} {1 2}}
test {lappend keeps a list owned when its result goes nowhere/3} {proc a1 {} { set h {}; lappend h 1; lappend h 2; set k $h; lappend h 3; lset h 0 x; list $h $k }
proc a2 {} { set h {1 2}; set k $h; lappend h 3; lset h 0 x; lappend h 4; lset h 1 y; list $h $k }
proc a3 {} { set h {}; for {set i 0} {$i < 20} {incr i} { lappend h $i; lset h $i [expr {$i * 2}] }; set r [lappend h z]; lset h 0 Q; list [lrange $h 0 2] [lrange $r 0 2] [llength $h] }
proc a4 {} { set h [list [list 1 2]]; lappend h 3; lset h 0 0 x; set in [lindex $h 0]; lappend h 4; lset h 0 1 y; list $h $in }
proc ap {hv v} { upvar 1 $hv h; lappend h $v }
proc a5 {} { set h {1}; ap h 2; lset h 0 x; set r [ap h 3]; lset h 1 y; list $h $r }
proc a6 {} { set h {1 2}; set v [lrange $h 0 end]; lappend h 3; lappend h 4; lset h 0 x; list $h $v }
proc a7 {} { set h {1 2 3}; set short [lrange $h 0 1]; lappend short q; lset short 0 z; lappend h r; list $h $short }
proc a8 {} { set h {}; lappend h a; catch {lappend h b} r; lset h 0 z; list $h $r }
proc a9 {} { set h {1 2}; trace add variable h write {apply {{a b c} {}}}; lappend h 3; lset h 0 x; set h }
proc a10 {} { set h {}; foreach x {1 2 3} { lappend h $x }; set k [lmap y {1} { lappend h 4 }]; lset h 0 z; list $h $k }
a3} {{Q 2 4} {0 2 4} 21}
test {lappend keeps a list owned when its result goes nowhere/4} {proc a1 {} { set h {}; lappend h 1; lappend h 2; set k $h; lappend h 3; lset h 0 x; list $h $k }
proc a2 {} { set h {1 2}; set k $h; lappend h 3; lset h 0 x; lappend h 4; lset h 1 y; list $h $k }
proc a3 {} { set h {}; for {set i 0} {$i < 20} {incr i} { lappend h $i; lset h $i [expr {$i * 2}] }; set r [lappend h z]; lset h 0 Q; list [lrange $h 0 2] [lrange $r 0 2] [llength $h] }
proc a4 {} { set h [list [list 1 2]]; lappend h 3; lset h 0 0 x; set in [lindex $h 0]; lappend h 4; lset h 0 1 y; list $h $in }
proc ap {hv v} { upvar 1 $hv h; lappend h $v }
proc a5 {} { set h {1}; ap h 2; lset h 0 x; set r [ap h 3]; lset h 1 y; list $h $r }
proc a6 {} { set h {1 2}; set v [lrange $h 0 end]; lappend h 3; lappend h 4; lset h 0 x; list $h $v }
proc a7 {} { set h {1 2 3}; set short [lrange $h 0 1]; lappend short q; lset short 0 z; lappend h r; list $h $short }
proc a8 {} { set h {}; lappend h a; catch {lappend h b} r; lset h 0 z; list $h $r }
proc a9 {} { set h {1 2}; trace add variable h write {apply {{a b c} {}}}; lappend h 3; lset h 0 x; set h }
proc a10 {} { set h {}; foreach x {1 2 3} { lappend h $x }; set k [lmap y {1} { lappend h 4 }]; lset h 0 z; list $h $k }
a4} {{{x y} 3 4} {x 2}}
test {lappend keeps a list owned when its result goes nowhere/5} {proc a1 {} { set h {}; lappend h 1; lappend h 2; set k $h; lappend h 3; lset h 0 x; list $h $k }
proc a2 {} { set h {1 2}; set k $h; lappend h 3; lset h 0 x; lappend h 4; lset h 1 y; list $h $k }
proc a3 {} { set h {}; for {set i 0} {$i < 20} {incr i} { lappend h $i; lset h $i [expr {$i * 2}] }; set r [lappend h z]; lset h 0 Q; list [lrange $h 0 2] [lrange $r 0 2] [llength $h] }
proc a4 {} { set h [list [list 1 2]]; lappend h 3; lset h 0 0 x; set in [lindex $h 0]; lappend h 4; lset h 0 1 y; list $h $in }
proc ap {hv v} { upvar 1 $hv h; lappend h $v }
proc a5 {} { set h {1}; ap h 2; lset h 0 x; set r [ap h 3]; lset h 1 y; list $h $r }
proc a6 {} { set h {1 2}; set v [lrange $h 0 end]; lappend h 3; lappend h 4; lset h 0 x; list $h $v }
proc a7 {} { set h {1 2 3}; set short [lrange $h 0 1]; lappend short q; lset short 0 z; lappend h r; list $h $short }
proc a8 {} { set h {}; lappend h a; catch {lappend h b} r; lset h 0 z; list $h $r }
proc a9 {} { set h {1 2}; trace add variable h write {apply {{a b c} {}}}; lappend h 3; lset h 0 x; set h }
proc a10 {} { set h {}; foreach x {1 2 3} { lappend h $x }; set k [lmap y {1} { lappend h 4 }]; lset h 0 z; list $h $k }
a5} {{x y 3} {x 2 3}}
test {lappend keeps a list owned when its result goes nowhere/6} {proc a1 {} { set h {}; lappend h 1; lappend h 2; set k $h; lappend h 3; lset h 0 x; list $h $k }
proc a2 {} { set h {1 2}; set k $h; lappend h 3; lset h 0 x; lappend h 4; lset h 1 y; list $h $k }
proc a3 {} { set h {}; for {set i 0} {$i < 20} {incr i} { lappend h $i; lset h $i [expr {$i * 2}] }; set r [lappend h z]; lset h 0 Q; list [lrange $h 0 2] [lrange $r 0 2] [llength $h] }
proc a4 {} { set h [list [list 1 2]]; lappend h 3; lset h 0 0 x; set in [lindex $h 0]; lappend h 4; lset h 0 1 y; list $h $in }
proc ap {hv v} { upvar 1 $hv h; lappend h $v }
proc a5 {} { set h {1}; ap h 2; lset h 0 x; set r [ap h 3]; lset h 1 y; list $h $r }
proc a6 {} { set h {1 2}; set v [lrange $h 0 end]; lappend h 3; lappend h 4; lset h 0 x; list $h $v }
proc a7 {} { set h {1 2 3}; set short [lrange $h 0 1]; lappend short q; lset short 0 z; lappend h r; list $h $short }
proc a8 {} { set h {}; lappend h a; catch {lappend h b} r; lset h 0 z; list $h $r }
proc a9 {} { set h {1 2}; trace add variable h write {apply {{a b c} {}}}; lappend h 3; lset h 0 x; set h }
proc a10 {} { set h {}; foreach x {1 2 3} { lappend h $x }; set k [lmap y {1} { lappend h 4 }]; lset h 0 z; list $h $k }
a6} {{x 2 3 4} {1 2}}
test {lappend keeps a list owned when its result goes nowhere/7} {proc a1 {} { set h {}; lappend h 1; lappend h 2; set k $h; lappend h 3; lset h 0 x; list $h $k }
proc a2 {} { set h {1 2}; set k $h; lappend h 3; lset h 0 x; lappend h 4; lset h 1 y; list $h $k }
proc a3 {} { set h {}; for {set i 0} {$i < 20} {incr i} { lappend h $i; lset h $i [expr {$i * 2}] }; set r [lappend h z]; lset h 0 Q; list [lrange $h 0 2] [lrange $r 0 2] [llength $h] }
proc a4 {} { set h [list [list 1 2]]; lappend h 3; lset h 0 0 x; set in [lindex $h 0]; lappend h 4; lset h 0 1 y; list $h $in }
proc ap {hv v} { upvar 1 $hv h; lappend h $v }
proc a5 {} { set h {1}; ap h 2; lset h 0 x; set r [ap h 3]; lset h 1 y; list $h $r }
proc a6 {} { set h {1 2}; set v [lrange $h 0 end]; lappend h 3; lappend h 4; lset h 0 x; list $h $v }
proc a7 {} { set h {1 2 3}; set short [lrange $h 0 1]; lappend short q; lset short 0 z; lappend h r; list $h $short }
proc a8 {} { set h {}; lappend h a; catch {lappend h b} r; lset h 0 z; list $h $r }
proc a9 {} { set h {1 2}; trace add variable h write {apply {{a b c} {}}}; lappend h 3; lset h 0 x; set h }
proc a10 {} { set h {}; foreach x {1 2 3} { lappend h $x }; set k [lmap y {1} { lappend h 4 }]; lset h 0 z; list $h $k }
a7} {{1 2 3 r} {z 2 q}}
test {lappend keeps a list owned when its result goes nowhere/8} {proc a1 {} { set h {}; lappend h 1; lappend h 2; set k $h; lappend h 3; lset h 0 x; list $h $k }
proc a2 {} { set h {1 2}; set k $h; lappend h 3; lset h 0 x; lappend h 4; lset h 1 y; list $h $k }
proc a3 {} { set h {}; for {set i 0} {$i < 20} {incr i} { lappend h $i; lset h $i [expr {$i * 2}] }; set r [lappend h z]; lset h 0 Q; list [lrange $h 0 2] [lrange $r 0 2] [llength $h] }
proc a4 {} { set h [list [list 1 2]]; lappend h 3; lset h 0 0 x; set in [lindex $h 0]; lappend h 4; lset h 0 1 y; list $h $in }
proc ap {hv v} { upvar 1 $hv h; lappend h $v }
proc a5 {} { set h {1}; ap h 2; lset h 0 x; set r [ap h 3]; lset h 1 y; list $h $r }
proc a6 {} { set h {1 2}; set v [lrange $h 0 end]; lappend h 3; lappend h 4; lset h 0 x; list $h $v }
proc a7 {} { set h {1 2 3}; set short [lrange $h 0 1]; lappend short q; lset short 0 z; lappend h r; list $h $short }
proc a8 {} { set h {}; lappend h a; catch {lappend h b} r; lset h 0 z; list $h $r }
proc a9 {} { set h {1 2}; trace add variable h write {apply {{a b c} {}}}; lappend h 3; lset h 0 x; set h }
proc a10 {} { set h {}; foreach x {1 2 3} { lappend h $x }; set k [lmap y {1} { lappend h 4 }]; lset h 0 z; list $h $k }
a8} {{z b} {a b}}
test {lappend keeps a list owned when its result goes nowhere/9} {proc a1 {} { set h {}; lappend h 1; lappend h 2; set k $h; lappend h 3; lset h 0 x; list $h $k }
proc a2 {} { set h {1 2}; set k $h; lappend h 3; lset h 0 x; lappend h 4; lset h 1 y; list $h $k }
proc a3 {} { set h {}; for {set i 0} {$i < 20} {incr i} { lappend h $i; lset h $i [expr {$i * 2}] }; set r [lappend h z]; lset h 0 Q; list [lrange $h 0 2] [lrange $r 0 2] [llength $h] }
proc a4 {} { set h [list [list 1 2]]; lappend h 3; lset h 0 0 x; set in [lindex $h 0]; lappend h 4; lset h 0 1 y; list $h $in }
proc ap {hv v} { upvar 1 $hv h; lappend h $v }
proc a5 {} { set h {1}; ap h 2; lset h 0 x; set r [ap h 3]; lset h 1 y; list $h $r }
proc a6 {} { set h {1 2}; set v [lrange $h 0 end]; lappend h 3; lappend h 4; lset h 0 x; list $h $v }
proc a7 {} { set h {1 2 3}; set short [lrange $h 0 1]; lappend short q; lset short 0 z; lappend h r; list $h $short }
proc a8 {} { set h {}; lappend h a; catch {lappend h b} r; lset h 0 z; list $h $r }
proc a9 {} { set h {1 2}; trace add variable h write {apply {{a b c} {}}}; lappend h 3; lset h 0 x; set h }
proc a10 {} { set h {}; foreach x {1 2 3} { lappend h $x }; set k [lmap y {1} { lappend h 4 }]; lset h 0 z; list $h $k }
a9} {x 2 3}
test {lappend keeps a list owned when its result goes nowhere/10} {proc a1 {} { set h {}; lappend h 1; lappend h 2; set k $h; lappend h 3; lset h 0 x; list $h $k }
proc a2 {} { set h {1 2}; set k $h; lappend h 3; lset h 0 x; lappend h 4; lset h 1 y; list $h $k }
proc a3 {} { set h {}; for {set i 0} {$i < 20} {incr i} { lappend h $i; lset h $i [expr {$i * 2}] }; set r [lappend h z]; lset h 0 Q; list [lrange $h 0 2] [lrange $r 0 2] [llength $h] }
proc a4 {} { set h [list [list 1 2]]; lappend h 3; lset h 0 0 x; set in [lindex $h 0]; lappend h 4; lset h 0 1 y; list $h $in }
proc ap {hv v} { upvar 1 $hv h; lappend h $v }
proc a5 {} { set h {1}; ap h 2; lset h 0 x; set r [ap h 3]; lset h 1 y; list $h $r }
proc a6 {} { set h {1 2}; set v [lrange $h 0 end]; lappend h 3; lappend h 4; lset h 0 x; list $h $v }
proc a7 {} { set h {1 2 3}; set short [lrange $h 0 1]; lappend short q; lset short 0 z; lappend h r; list $h $short }
proc a8 {} { set h {}; lappend h a; catch {lappend h b} r; lset h 0 z; list $h $r }
proc a9 {} { set h {1 2}; trace add variable h write {apply {{a b c} {}}}; lappend h 3; lset h 0 x; set h }
proc a10 {} { set h {}; foreach x {1 2 3} { lappend h $x }; set k [lmap y {1} { lappend h 4 }]; lset h 0 z; list $h $k }
a10} {{z 2 3 4} {{1 2 3 4}}}
test {a splice of a list at the end of a proc whose result the caller drops keeps the list owned/1} {proc tr {hv} { upvar 1 $hv h; set h [lreplace $h end end] }
proc ti {hv v} { upvar 1 $hv h; set h [linsert $h 0 $v] }
proc s1 {} { set h {1 2 3 4}; lset h 0 a; tr h; lset h 1 b; set h }
proc s2 {} { set h {1 2 3 4}; lset h 0 a; set r [tr h]; lset h 1 b; list $h $r }
proc s3 {} { set h {1 2 3}; lset h 0 a; ti h z; lset h 1 b; set r [ti h y]; lset h 0 Y; list $h $r }
proc s4 {} { set h {1 2 3 4}; lset h 0 a; catch {tr h} r; lset h 0 c; list $h $r }
proc s5 {} { set h {{1 2} 3 4}; lset h 0 0 x; tr h; set in [lindex $h 0]; lset h 0 1 y; list $h $in }
s1} {a b 3}
test {a splice of a list at the end of a proc whose result the caller drops keeps the list owned/2} {proc tr {hv} { upvar 1 $hv h; set h [lreplace $h end end] }
proc ti {hv v} { upvar 1 $hv h; set h [linsert $h 0 $v] }
proc s1 {} { set h {1 2 3 4}; lset h 0 a; tr h; lset h 1 b; set h }
proc s2 {} { set h {1 2 3 4}; lset h 0 a; set r [tr h]; lset h 1 b; list $h $r }
proc s3 {} { set h {1 2 3}; lset h 0 a; ti h z; lset h 1 b; set r [ti h y]; lset h 0 Y; list $h $r }
proc s4 {} { set h {1 2 3 4}; lset h 0 a; catch {tr h} r; lset h 0 c; list $h $r }
proc s5 {} { set h {{1 2} 3 4}; lset h 0 0 x; tr h; set in [lindex $h 0]; lset h 0 1 y; list $h $in }
s2} {{a b 3} {a 2 3}}
test {a splice of a list at the end of a proc whose result the caller drops keeps the list owned/3} {proc tr {hv} { upvar 1 $hv h; set h [lreplace $h end end] }
proc ti {hv v} { upvar 1 $hv h; set h [linsert $h 0 $v] }
proc s1 {} { set h {1 2 3 4}; lset h 0 a; tr h; lset h 1 b; set h }
proc s2 {} { set h {1 2 3 4}; lset h 0 a; set r [tr h]; lset h 1 b; list $h $r }
proc s3 {} { set h {1 2 3}; lset h 0 a; ti h z; lset h 1 b; set r [ti h y]; lset h 0 Y; list $h $r }
proc s4 {} { set h {1 2 3 4}; lset h 0 a; catch {tr h} r; lset h 0 c; list $h $r }
proc s5 {} { set h {{1 2} 3 4}; lset h 0 0 x; tr h; set in [lindex $h 0]; lset h 0 1 y; list $h $in }
s3} {{Y z b 2 3} {y z b 2 3}}
test {a splice of a list at the end of a proc whose result the caller drops keeps the list owned/4} {proc tr {hv} { upvar 1 $hv h; set h [lreplace $h end end] }
proc ti {hv v} { upvar 1 $hv h; set h [linsert $h 0 $v] }
proc s1 {} { set h {1 2 3 4}; lset h 0 a; tr h; lset h 1 b; set h }
proc s2 {} { set h {1 2 3 4}; lset h 0 a; set r [tr h]; lset h 1 b; list $h $r }
proc s3 {} { set h {1 2 3}; lset h 0 a; ti h z; lset h 1 b; set r [ti h y]; lset h 0 Y; list $h $r }
proc s4 {} { set h {1 2 3 4}; lset h 0 a; catch {tr h} r; lset h 0 c; list $h $r }
proc s5 {} { set h {{1 2} 3 4}; lset h 0 0 x; tr h; set in [lindex $h 0]; lset h 0 1 y; list $h $in }
s4} {{c 2 3} {a 2 3}}
test {a splice of a list at the end of a proc whose result the caller drops keeps the list owned/5} {proc tr {hv} { upvar 1 $hv h; set h [lreplace $h end end] }
proc ti {hv v} { upvar 1 $hv h; set h [linsert $h 0 $v] }
proc s1 {} { set h {1 2 3 4}; lset h 0 a; tr h; lset h 1 b; set h }
proc s2 {} { set h {1 2 3 4}; lset h 0 a; set r [tr h]; lset h 1 b; list $h $r }
proc s3 {} { set h {1 2 3}; lset h 0 a; ti h z; lset h 1 b; set r [ti h y]; lset h 0 Y; list $h $r }
proc s4 {} { set h {1 2 3 4}; lset h 0 a; catch {tr h} r; lset h 0 c; list $h $r }
proc s5 {} { set h {{1 2} 3 4}; lset h 0 0 x; tr h; set in [lindex $h 0]; lset h 0 1 y; list $h $in }
s5} {{{x y} 3} {x 2}}
test lists/nocase-unicode {scan [lsort -nocase [list \u101 \u100]] %c%c%c} {257 32 256}
test lists/nocase-unicode-ascii {scan [lsort -ascii -nocase [list \u101 \u100]] %c%c%c} {257 32 256}
test lists/lsort-index-end {catch {lsort -index end-4 {{1 . c} {2 . b}}} m; set m} {element end-4 missing from sublist "1 . c"} -tcl 9.1
test lists/lsearch-index-end {catch {lsearch -index {0 end-4} {{{1 . c}}} x} m; set m} {element end-4 missing from sublist "1 . c"} -tcl 9.1
test lists/lsort-index-end-86 {catch {lsort -index end-4 {{1 . c} {2 . b}}} m; set m} {element -2 missing from sublist "1 . c"} -tcl 8.6
test lists/lsort-command-trace {proc cmp {a b} {error boom}
catch {lsort -command cmp {48 6}} m; string match "*\"cmp 48 6\"\n    (-compare command)\n    invoked from within\n\"lsort*" $::errorInfo} 1
test {lset end+1 on a path appends to the inner list in place (ztcl#2486)} {set l {{} {}}; lset l 1 end+1 x; lset l 1 end+1 y; set l} {{} {x y}}
test {lset end+1 on a path keeps a copy of the list apart (ztcl#2486)} {set l {{a} {b}}; set m $l; lset l 1 end+1 c; list $l $m} {{a {b c}} {{a} {b}}}
test {lset end+1 on a path keeps an inner list of another holder (ztcl#2486)} {proc lsetp2486 {} {set in {b}; set l [list a $in]; lset l 1 end+1 c; lset l 1 end+1 d; set k $l; lset l 1 end+1 e; list $l $in $k}; lsetp2486} {{a {b c d e}} b {a {b c d}}}

# `set x [lrange $x first last]` on a slot of a proc changes the list of
# the cell in place (#2486, H31). Another holder keeps its list, and a
# queue of pops and pushes stays correct.
test {lrange in place on a slot/1} {proc f {} {set q {a b c d}; set q2 $q; set q [lrange $q 1 end]; lappend q e; list $q $q2}; f} {{b c d e} {a b c d}}
test {lrange in place on a slot/2} {proc f {} {set q {}; for {set i 0} {$i < 300} {incr i} {lappend q $i}; set s 0; for {set i 0} {$i < 1000} {incr i} {set x [lindex $q 0]; set q [lrange $q 1 end]; lappend q $x; incr s $x}; list $s [llength $q] [lindex $q 0] [lindex $q end]}; f} {139500 300 100 99}
test {lrange in place on a slot/3} {proc f {} {set q {a b c d}; set q [lrange $q 0 end-1]; lappend q x; set q [lrange $q 0 end-1]; set q [lrange $q 0 end-1]; lappend q y z; set q}; f} {a b y z}
test {lrange in place on a slot/4} {proc f {} {set q {a b c}; set q [lrange $q 5 9]; list [llength $q] [string length $q]}; f} {0 0}
test {lrange in place on a slot/5} {proc f {} {set q {a b c}; catch {set q [lrange $q x 1]} m; list $m $q}; f} {{bad index "x": must be integer?[+-]integer? or end?[+-]integer?} {a b c}}
test {lrange in place on a slot/6} {proc f {} {set q {a b c d e}; set w [set q [lrange $q 1 3]]; lappend q z; list $q $w}; f} {{b c d z} {b c d}}
test {lrange in place on a slot/7} {proc f {} {set q "a b   c"; set q [lrange $q 1 end]; lappend q d; set q}; f} {b c d}
test {lsearch -regexp compiles the pattern with no element to compare} {catch {lsearch -regexp {} (} m; set m} {cannot compile regular expression pattern: parentheses () not balanced} -tcl 9.1
test {lsearch checks a start past the end before the typed pattern} {lsearch -integer -exact -start 5 {1 2} abc} -1
test {lsearch reads the typed pattern for an empty list, and not for a start past the end} {list [catch {lsearch -sorted -integer {} abc}] [catch {lsearch -exact -integer {} abc}] [lsearch -sorted -integer -start 0 {} abc]} {1 1 -1}
test {lsort -stride with an empty list checks no index} {lsort -stride 2 -index 2 {}} {}
test {lsearch -subindices with no match gives the path of -index (num-12) 8.6} {list [lsearch -subindices -index 1 {{a 1} {b 2}} 9] [lsearch -bisect -subindices -index {0 0} {{{b 1}} {{c 2}}} a] [lsearch -start 5 -subindices -index 1 {{a 1} {b 2}} 1]} {{-1 1} {-1 0 0} -1} -tcl 8.6
test {lsearch -subindices with no match gives the path of -index (num-12) 9.1} {list [lsearch -subindices -index 1 {{a 1} {b 2}} 9] [lsearch -bisect -subindices -index {0 0} {{{b 1}} {{c 2}}} a] [lsearch -start 5 -subindices -index 1 {{a 1} {b 2}} 1]} {{-1 1} {-1 0 0} -1} -tcl 9.1
test {linsert after the last with a short form of end (num-13) 8.6} {list [linsert {a b} e c] [linsert {a b} en c] [catch {linsert {a b} e-1 c} m] $m} {{a b c} {a b c} 1 {bad index "e-1": must be integer?[+-]integer? or end?[+-]integer?}} -tcl 8.6
test {lreverse and dict remove give the argument itself (num-21) 8.6} {list [lreverse { a }] [lreverse { }] [lreverse {a  b}] [dict remove {a 1  b 2} c] [dict remove {a 1  b 2} b]} {a { } {b a} {a 1 b 2} {a 1}} -tcl 8.6
test {lreverse and dict remove give the argument itself (num-21) 9.1} {list [lreverse { a }] [lreverse { }] [lreverse {a  b}] [dict remove {a 1  b 2} c] [dict remove {a 1  b 2} b]} {{ a } { } {b a} {a 1  b 2} {a 1}} -tcl 9.1
test {lsearch -bisect -subindices with -stride and no match (num-12) 9.1} {list [lsearch -bisect -subindices -stride 2 -index {1 0} {a {1 2} b {3 4}} 0] [lsearch -bisect -subindices -stride 2 -index 0 {b 1 c 2} a] [lsearch -bisect -subindices -stride 2 -index {1 0} {a {1 2} b {3 4}} 9]} {{-1 0} -2 {3 0}} -tcl 9.1
