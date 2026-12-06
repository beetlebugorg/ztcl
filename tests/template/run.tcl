# SPDX-License-Identifier: BSD-2-Clause
#
# Runs the cases of tests/template/cases.txt on the package ztcl::template.
# A case is the template, a line --, the data (a dict), a line --, and the
# output, or ERR: and the error message. A line %% ends a case. With a
# file argument, the test sources that file in place of the package, so
# the same cases run in tclsh 8.6.
#
#   zig-out/bin/ztcl --allow file,channels,package --tclsh tests/template/run.tcl
#   tclsh8.6 tests/template/run.tcl src/lib/template.tcl

if {[llength $argv]} {source [lindex $argv 0]} else {package require ztcl::template}
set f [open [file join [file dirname [info script]] cases.txt]]; set all [read $f]; close $f
ztcl::template partial row {<td>{{this}}</td>}
ztcl::template helper up {string toupper}
proc h2 {a opts} {return "$a:[dict get $opts sep]"}
ztcl::template helper h2 h2
set ok 0; set bad 0
foreach c [split [string map [list "\n%%\n" \x01] $all] \x01] {
    set parts {}; set cur {}
    foreach line [split $c \n] {if {$line eq "--"} {lappend parts [join $cur \n]; set cur {}} else {lappend cur $line}}
    lappend parts [join $cur \n]
    lassign $parts tpl data want
    set want [string trimright $want \n]
    if {[catch {ztcl::template render $tpl $data} got]} {set got "ERR: $got"}
    set got [string trimright $got \n]
    if {$got eq $want} {
        incr ok
    } else {
        incr bad
        puts "FAIL [list $tpl]\n  got  [list $got]\n  want [list $want]"
    }
}
puts "ok $ok bad $bad"
if {$bad} {exit 1}
