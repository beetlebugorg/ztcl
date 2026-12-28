# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Tests of the runner of a check run (dev::ck::runner of
# tools/dev/check/api.tcl), with a stand-in for zig build: the program
# is built one time in a run, and again when another check replaced it
# in zig-out, as `zig build install` with no -Dcext=true does. The suite
# check refuses a program without the C API (tools/dev/checks/suite.tcl).
#
# Use: ztcl --allow file,channels --tclsh tests/dev/check-runner.tcl

set top [file dirname [file dirname [file dirname [file normalize [info script]]]]]
source [file join $top tools dev check api.tcl]
set fails 0
proc check {name got want} {
    if {$got ne $want} {
        puts "FAIL $name: got {$got}, want {$want}"
        incr ::fails
    } else {
        puts "ok   $name"
    }
}

set root [file join $top .zig-cache check-runner]
file delete -force $root
file mkdir [file join $root run]
set env(DEV_RUN) [file join $root run]
namespace eval dev {
    proc path {args} {file join $::root {*}$args}
    proc read {p} {set f [open $p r]; try {::read $f} finally {close $f}}
    proc write {p text} {set f [open $p w]; puts -nonewline $f $text; close $f}
}
# The stand-in writes a program with the C API, a program of this size.
set builds {}
proc dev::ck::step {text} {}
proc dev::ck::zig {args} {
    lappend ::builds $args
    set i [lsearch $args -p]
    set bin [file join [lindex $args [expr {$i + 1}]] bin]
    file mkdir $bin
    dev::write [file join $bin [exe ztcl]] "ztcl with the C API"
}
proc replace {text} {
    dev::write [file join $::root zig-out bin [dev::ck::exe ztcl]] $text
}

set path [dev::ck::runner]
check path $path [file join $root zig-out bin [dev::ck::exe ztcl]]
check first-build [llength $builds] 1
check first-options [lrange [lindex $builds 0] 0 1] {build -Dcext=true}
dev::ck::runner
check same-program [llength $builds] 1
# Another check installs a `ztcl` without the C API.
replace "ztcl"
dev::ck::runner
check replaced-program [llength $builds] 2
check replaced-text [dev::read $path] "ztcl with the C API"
dev::ck::runner
check rebuilt-program [llength $builds] 2
file delete $path
dev::ck::runner
check removed-program [llength $builds] 3
# The suite check asks the program for a test command of the C API
# before the suite runs.
namespace eval dev::check {proc check {args} {}}
source [file join $top tools dev checks suite.tcl]
set calls {}
set answer 0
proc dev::ck::sh {args} {lappend ::calls $args; return "$::answer\n"}
proc dev::ck::record {args} {}
# The name of the table of the suite has the number of the process.
proc pid {} {return 1}
check refuse-code [catch {dev::ck::suite {} "" 0 /bin/ztcl} msg] 1
check refuse-message $msg "the program /bin/ztcl has no C API, and the counts need it: zig build -Dcext=true"
check refuse-runs [llength $calls] 1
set probe [file join $root run has-capi.tcl]
check probe [expr {[file exists $probe] ? [string trim [dev::read $probe]] : ""}] {puts [llength [info commands testbytestring]]}
set calls {}
set answer 1
catch {dev::ck::suite {} "" 0 /bin/ztcl}
check accept-runs [llength $calls] 2
file delete -force $root

if {$fails} {
    puts "$fails failed"
    exit 1
}
puts "all passed"
