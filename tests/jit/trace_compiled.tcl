# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# Differential test: compiled code while variable traces exist (ztcl#2483).
# A write trace that changes or unsets the value gives the result of set,
# a read trace runs on each read, and a trace script that changes a list
# while lindex, lrange, or lreplace reads it gives the result of Tcl. A
# trace on one variable does not change the code of other variables.
set log {}
proc note {args} { lappend ::log [lrange $args 0 0][lindex $args 2] }
proc double {name1 name2 op} { upvar 1 $name1 v; if {[string is integer -strict $v]} { set v [expr {$v * 2}] } }
proc wipe {name1 name2 op} { upvar 1 $name1 v; unset v }
proc plain {n} {
    set s 0
    for {set i 0} {$i < $n} {incr i} { incr s $i }
    return $s
}
set ::other 0
trace add variable ::other write note
puts plain:[plain 100]
proc writes {} {
    trace add variable x write double
    set r [set x 5]
    set y [set x 7]
    incr x
    lappend z a
    trace add variable z write note
    lappend z b
    append z c
    trace add variable w write wipe
    set q [set w 9]
    list $r $y $x $z $q [info exists w]
}
puts writes:[writes]
proc reads {} {
    set n 0
    trace add variable n read {apply {args { upvar 1 n n; incr n 10 }}}
    set a [expr {$n + 1}]
    set b $n
    list $a $b $n
}
puts reads:[reads]
proc swap {name1 name2 op} { upvar 1 l l; set l {p q r s} }
proc inplace {name1 name2 op} { upvar 1 l l; lset l 0 changed; lappend l more }
proc peeks {} {
    set l {a b c d}
    lappend l e
    set i 1
    trace add variable i read swap
    set one [lindex $l $i]
    set l {a b c d}
    lappend l e
    set two [lrange $l $i end]
    trace remove variable i read swap
    set l {a b c d}
    lappend l e
    trace add variable i read inplace
    set three [lindex $l $i]
    set four [lindex $l $i 0]
    set five [lrange $l 0 $i]
    set l [lreplace $l $i $i X]
    list $one $two $three $four $five $l
}
puts peeks:[peeks]
proc elems {} {
    array set a {x 1 y 2}
    trace add variable a(x) write note
    set a(x) 5
    set a(y) 6
    set k x
    incr a($k)
    upvar 0 a(y) link
    for {set i 0} {$i < 3} {incr i} { set link $i }
    list $a(x) $a(y) $link
}
puts elems:[elems]
proc loops {} {
    set out {}
    trace add variable v write note
    foreach v {1 2 3} { lappend out $v }
    lassign {7 8} v u
    list $out $v $u
}
puts loops:[loops]
set top 1
trace add variable top write double
puts top:[set top 4]:$top
foreach line $log { puts $line }
