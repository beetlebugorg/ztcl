# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Tests of the compare of two runs of the suite (`./dev suite compare`,
# tools/dev/suite.tcl): each test of another kind, a test that one run
# lost, the tests of FLAKY, and the loose files that may differ a little.
#
# Use: ztcl --allow file,channels --tclsh tests/dev/suite-compare.tcl

set top [file dirname [file dirname [file dirname [file normalize [info script]]]]]
# suite.tcl declares its subcommands and sources its pages: a stand-in for
# each, as only the procs of the compare are tested here.
namespace eval dev {}
proc dev::command {args} {}
proc dev::sub {args} {}
proc dev::path {args} {file join $::top {*}$args}
rename source realSource
proc source {path} {
    if {[string match */suite/*.tcl $path]} return
    uplevel 1 [list realSource $path]
}
realSource [file join $top tools dev suite.tcl]
rename source {}
rename realSource source
set fails 0

proc expect {what got want} {
    if {$got ne $want} {
        puts "FAIL $what\n  got:  $got\n  want: $want"
        incr ::fails
    }
}
proc records {args} {
    set d [dict create]
    foreach {file name kind} $args {dict set d [list $file $name] $kind}
    return $d
}

set none [records a.test a-1 pass a.test a-2 fail a.test a-3 skip b.test b-1 pass]
expect "the same runs" [dev::suite::differ $none $none] {}
expect "a test of another kind, both ways" \
    [dev::suite::differ $none [records a.test a-1 fail a.test a-2 pass a.test a-3 skip b.test b-1 pass]] \
    {{a.test a-1 pass fail} {a.test a-2 fail pass}}
expect "a skip that passes" \
    [dev::suite::differ $none [records a.test a-1 pass a.test a-2 fail a.test a-3 pass b.test b-1 pass]] \
    {{a.test a-3 skip pass}}
expect "a file that stopped early" \
    [dev::suite::differ $none [records a.test a-1 pass]] \
    {{a.test a-2 fail none} {a.test a-3 skip none} {b.test b-1 pass none}}
expect "a test that only the JIT run has" \
    [dev::suite::differ [records a.test a-1 pass] [records a.test a-1 pass a.test a-9 fail]] \
    {{a.test a-9 none fail}}

# FLAKY: cmdMZ-6.13 is left out, and another test of cmdMZ.test is not.
expect "a flaky test" \
    [dev::suite::differ [records cmdMZ.test cmdMZ-6.13 pass cmdMZ.test cmdMZ-1.1 pass] \
        [records cmdMZ.test cmdMZ-6.13 fail cmdMZ.test cmdMZ-1.1 fail]] \
    {{cmdMZ.test cmdMZ-1.1 pass fail}}
expect "flaky: a name" [dev::suite::isFlaky cmdMZ.test cmdMZ-6.13] 1
expect "flaky: another name" [dev::suite::isFlaky cmdMZ.test cmdMZ-6.14] 0
set dev::suite::flaky {x.test *}
expect "flaky: each test of a file" [dev::suite::isFlaky x.test x-5] 1
set dev::suite::flaky {chanio.test chan-io-36.1 cmdMZ.test cmdMZ-6.13}

# The loose files: no test is compared, and the passes may differ by 2.
set la [records io.test io-1 pass io.test io-2 pass io.test io-3 pass socket.test s-1 pass]
expect "loose: no test is compared" \
    [dev::suite::differ $la [records io.test io-1 fail io.test io-2 pass io.test io-3 pass socket.test s-1 fail]] {}
expect "loose: one pass less" \
    [dev::suite::looseDiffer $la [records io.test io-1 fail io.test io-2 pass io.test io-3 pass]] {}
expect "loose: three passes less" \
    [dev::suite::looseDiffer $la [records io.test io-1 fail io.test io-2 fail io.test io-3 fail]] {{io.test 3 0}}
expect "loose: a file in neither run" [dev::suite::looseDiffer $none $none] {}

# socket.test is not compared, also not its count of passes.
expect "socket.test: no test is compared" \
    [dev::suite::differ [records socket.test s-1 pass] [records socket.test s-1 fail]] {}
expect "socket.test: no count is compared" \
    [dev::suite::looseDiffer [records socket.test s-1 pass socket.test s-2 pass socket.test s-3 pass] {}] {}

# The runs again of a file, alone.
set one [records a.test a-1 pass a.test a-2 pass]
expect "again: the same" [dev::suite::again a.test a-1 $one $one -jit] {}
expect "again: a difference that stays" \
    [dev::suite::again a.test a-1 $one [records a.test a-1 fail a.test a-2 pass] -jit] \
    {{FAULT a.test a-1: pass with no JIT, fail with -jit, alone too}}
expect "again: both runs broke, so both records are empty" \
    [dev::suite::again a.test a-1 {} {} -jit] \
    {{FAULT a.test a-1: not in the records of the run alone with no JIT} {FAULT a.test a-1: not in the records of the run alone with -jit}}
expect "again: the run with the JIT broke" \
    [dev::suite::again a.test a-1 $one {} -jit2] \
    {{FAULT a.test a-1: not in the records of the run alone with -jit2} {FAULT a.test a-2: pass with no JIT, none with -jit2, alone too}}
expect "again: the JIT run stops after the first test" \
    [dev::suite::again a.test a-1 $one [records a.test a-1 pass] -jit] \
    {{FAULT a.test a-2: pass with no JIT, none with -jit, alone too}}

# Several runs alone: a fault differs the same way in each.
set d1 {FAULT a.test a-1: pass with no JIT, fail with -jit, alone too}
set d2 {FAULT a.test a-2: fail with no JIT, pass with -jit, alone too}
set d3 {FAULT a.test a-1: fail with no JIT, pass with -jit, alone too}
expect "steady: no run" [dev::suite::steady {}] {{} {}}
expect "steady: one run" [dev::suite::steady [list [list $d1 $d2]]] [list {} [list $d1 $d2]]
expect "steady: the same in three runs" \
    [dev::suite::steady [list [list $d1] [list $d1] [list $d1]]] [list {} [list $d1]]
expect "steady: a test of time passes in the second run" \
    [dev::suite::steady [list [list $d1 $d2] [list $d2] [list $d1 $d2]]] [list {} [list $d2]]
expect "steady: the other way in the third run" \
    [dev::suite::steady [list [list $d1] [list $d1] [list $d3]]] {{} {}}
set b1 {FAULT a.test a-1: not in the records of the run alone with -jit}
set b2 {FAULT a.test a-2: pass with no JIT, none with -jit, alone too}
set b3 {FAULT a.test a-2: none with no JIT, pass with -jit, alone too}
expect "steady: a broken run is a fault in one run" \
    [dev::suite::steady [list {} [list $b1 $b2 $d1]]] [list [list $b1 $b2] {}]
expect "steady: the run with no JIT broke" \
    [dev::suite::steady [list [list $b3]]] [list [list $b3] {}]
expect "seldom: a test that passed in the second run" \
    [dev::suite::seldom [list [list $d1 $d2] [list $d2]] {}] [list [list $d1 1] [list $d2 2]]
expect "seldom: a fault is left out" \
    [dev::suite::seldom [list [list $d1 $d2] [list $d1] [list $d1]] [list $d1]] [list [list $d2 1]]
expect "seldom: no run" [dev::suite::seldom {} {}] {}

# The records as ./dev suite run -records writes them.
set path [file join $top .zig-cache suite-compare-[clock milliseconds].tsv]
file mkdir [file dirname $path]
set f [open $path w]
puts $f "a.test\tpass\ta-1\t\na.test\tfail\ta-2\twant: 1\nbad line"
close $f
proc dev::read {p} {set f [open $p]; set t [::read $f]; close $f; return $t}
expect "records from a file" [dev::suite::readRecords $path] [records a.test a-1 pass a.test a-2 fail]
file delete $path

if {$fails} {puts "$fails failed"; exit 1}
puts "suite-compare: all passed"
