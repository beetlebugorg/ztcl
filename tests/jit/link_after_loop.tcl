# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# Differential test: a loop tests the length of a list through a link,
# and a command after the loop reads the list again (ztcl#2631). Each
# kind of link, with commands that change the list and that only read it.
set links {
    upvar {upvar 1 data z}
    global {global data; upvar 0 data z}
    variable {variable z}
    namespace {namespace upvar ::other data z}
    element {upvar 1 item(a) z}
    same {set own [list 11 22 33]; upvar 0 own z}
    local {set z [list 11 22 33]}
}
set starts {
    incr {incr i}
    set {set i [expr {$i + 1}]}
}
set loops {
    grow {while {$i >= [llength $z]} {lappend z 0}}
    same {while {$i == [llength $z]} {lappend z 0}}
    never {while {$i >= [llength $z]} {break}}
    each {while {$i < [llength $z]} {incr i}; set i 1}
}
set uses {
    read {set z}
    length {llength $z}
    text {string length $z}
    join {join $z ,}
    item {lindex $z 1}
    copy {set y $z; lappend y 1; set y}
    concat {concat $z 5}
    foreach {set n 0; foreach e $z {incr n $e}; set n}
    lset {lset z $i [string length [lindex $z $i]]}
    lset2 {lset z $i [expr {[llength $z] + 0}]}
    lappend {lappend z $z}
    append {append z " " $z}
    linsert {set z [linsert $z 1 [llength $z]]}
    lreplace {set z [lreplace $z 0 0 $z]}
    lassign {lassign $z a b; list $a $b}
    set {set z [llength $z]}
}
namespace eval other {}
set procs {}
foreach {ln link} $links {
    foreach {sn start} $starts {
        foreach {on loop} $loops {
            foreach {un use} $uses {
                proc ${ln}_${sn}_${on}_$un {i} "$link\n$start\n$loop\n$use"
                lappend procs ${ln}_${sn}_${on}_$un
            }
        }
    }
}
proc run {p list} {
    set data $list
    set item(a) $list
    set ::data $list
    set ::z $list
    set ::other::data $list
    # The texts of the errors differ between Tcl 8.6 and 9.
    if {[catch {$p 0} r]} {set r error}
    list $r [lsort -unique [list $data $item(a) $::data $::z $::other::data]]
}
foreach p $procs {
    set first [run $p [list 11 22 33]]
    puts "$p $first | [run $p [list 7]]"
    for {set k 0} {$k < 3} {incr k} {
        if {[run $p [list 11 22 33]] ne $first} { puts "$p: call $k differs" }
    }
}
