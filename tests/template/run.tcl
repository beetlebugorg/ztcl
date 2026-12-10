# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Runs the cases of tests/template/cases.txt on the package ztcl::template.
# A case is the template, a line --, the data (a dict), a line --, and the
# output, or ERR: and the error message. A line %% ends a case.
#
# Each case runs in three ways: with render, with the command of compile,
# and with the proc of a file of "ztcl::template build". With -emit FILE,
# the test also writes the cases to one file of "build -standalone", with
# a check of each output. That file runs with no ztcl::template, so a run
# of it in tclsh 8.6 checks the built files there.
#
#   zig-out/bin/ztcl --allow file,channels,package --tclsh tests/template/run.tcl
#   zig-out/bin/ztcl --allow file,channels,package --tclsh tests/template/run.tcl -emit F
#   tclsh8.6 F

set emit ""
if {[lindex $argv 0] eq "-emit"} {set emit [lindex $argv 1]; set argv [lrange $argv 2 end]}
package require ztcl::template
set f [open [file join [file dirname [info script]] cases.txt]]; set all [read $f]; close $f
set row {<td>{{this}}</td>}
ztcl::template partial row $row
ztcl::template helper up {string toupper}
proc h2 {a opts} {return "$a:[dict get $opts sep]"}
ztcl::template helper h2 h2

# The text of a script, or ERR: and its error. An error of build names
# the template; the case has the message of render.
proc result {script} {
    if {[catch {uplevel 1 $script} got]} {set got "ERR: [regsub {^template "t": } $got {}]"}
    string trimright $got \n
}

set ok 0; set bad 0
set i 0
set file ""
set checks {}
foreach c [split [string map [list "\n%%\n" \x01] $all] \x01] {
    set parts {}; set cur {}
    foreach line [split $c \n] {if {$line eq "--"} {lappend parts [join $cur \n]; set cur {}} else {lappend cur $line}}
    lappend parts [join $cur \n]
    lassign $parts tpl data want
    set want [string trimright $want \n]
    set ns ::c[incr i]
    set got(render) [result {ztcl::template render $tpl $data}]
    set got(compile) [result {[ztcl::template compile $tpl] $data}]
    set got(build) [result {
        namespace eval :: [ztcl::template build -namespace $ns row $row t $tpl]
        ${ns}::t $data
    }]
    if {![catch {ztcl::template build -namespace $ns row $row t $tpl} text]} {
        append file [string range $text [string first "namespace eval" $text] end]
        lappend checks $ns $data $want
    }
    foreach way {render compile build} {
        if {$got($way) eq $want} {
            incr ok
        } else {
            incr bad
            puts "FAIL $way [list $tpl]\n  got  [list $got($way)]\n  want [list $want]"
        }
    }
}
puts "ok $ok bad $bad"

# The standalone file: the runtime, the procs, and a check of each case.
if {$emit ne ""} {
    set head [ztcl::template build -standalone t {}]
    set head [string range $head 0 [string first "namespace eval ::tpl" $head]-1]
    set check {
        ztcl::template::rt::helper up {string toupper}
        proc h2 {a opts} {return "$a:[dict get $opts sep]"}
        ztcl::template::rt::helper h2 h2
        set ok 0; set bad 0
        foreach {ns data want} $checks {
            if {[catch {${ns}::t $data} got]} {set got "ERR: $got"}
            if {[string trimright $got \n] eq $want} {incr ok} else {incr bad; puts "FAIL file $ns\n  got  [list $got]\n  want [list $want]"}
        }
        puts "file ok $ok bad $bad"
        if {$bad} {exit 1}
    }
    set f [open $emit w]
    puts -nonewline $f "$head$file\nset checks [list $checks]\n$check"
    close $f
}

# A change of a helper or of a partial reaches the templates that are
# already compiled, and the commands that compile gave out.
proc same {what got want} {
    global ok bad
    if {$got eq $want} {incr ok} else {incr bad; puts "FAIL $what\n  got  [list $got]\n  want [list $want]"}
}
ztcl::template helper twice {string repeat}
set cmd [ztcl::template compile {[{{twice a 2}}]}]
same "helper before" [$cmd {a x}] {[xx]}
ztcl::template helper twice {string cat}
same "helper after" [$cmd {a x}] {[x2]}
ztcl::template helper twice {}
same "helper gone" [catch {$cmd {a x}} m] 1
set cmd [ztcl::template compile {<{{> later this}}>}]
same "partial missing" [catch {$cmd x} m] 1
ztcl::template partial later {L{{this}}}
same "partial later" [$cmd x] {<Lx>}
ztcl::template partial later {M{{this}}}
same "partial changed" [$cmd x] {<Mx>}
ztcl::template partial {a b} {S{{this}}}
same "partial with a space" [ztcl::template render {{{> "a b" this}}} y] {Sy}
same "compare" [ztcl::template render {{{#if (lt n 10)}}a{{else}}b{{/if}}{{#if (eq s "x y")}}c{{/if}}} {n 9 s {x y}}] {ac}
puts "ok $ok bad $bad"
if {$bad} {exit 1}
