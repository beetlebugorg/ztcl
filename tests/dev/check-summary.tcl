# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Tests of the summary a check records when its cases fail
# (tools/dev/check/api.tcl): the reason names the cases that failed, so
# the nightly job reports which suite files dropped below their floor
# together with the count (ztcl#2654).
#
# Use: ztcl --allow file,channels,exec,env --tclsh tests/dev/check-summary.tcl

set top [file dirname [file dirname [file dirname [file normalize [info script]]]]]
namespace eval dev { variable embedded 1 }
source [file join $top tools dev.tcl]
source [file join $top tools dev check api.tcl]

# The records go nowhere in the test: only the summary is under test.
proc dev::ck::record {args} {}

set fails 0
proc check {name got want} {
    if {$got ne $want} {
        puts "FAIL $name: got {$got}, want {$want}"
        incr ::fails
    } else {
        puts "ok   $name"
    }
}

# A fresh count and list of failed cases for each case of the test.
proc reset {} {
    set ::dev::ck::failed 0
    set ::dev::ck::failedCases {}
}

# One failed file: the count and the name.
reset
dev::ck::case socket.test fail "pass 96, recorded 188"
check "one file" [dev::ck::failSummary] "1 cases failed: socket.test"

# Passing and skipped cases stay out of the summary.
reset
dev::ck::case io.test ok "pass 500"
dev::ck::case notify.test skip "no event loop"
dev::ck::case fCmd.test fail "pass 185, recorded 193"
check "only the fail" [dev::ck::failSummary] "1 cases failed: fCmd.test"

# More than one file: the names come in order, with no repeat.
reset
dev::ck::case unixFCmd.test fail "low"
dev::ck::case fCmd.test fail "low"
dev::ck::case socket.test fail "low"
check "three files, sorted" [dev::ck::failSummary] \
    "3 cases failed: fCmd.test, socket.test, unixFCmd.test"

# A name that fails twice counts twice but appears once.
reset
dev::ck::case a.test fail "x"
dev::ck::case a.test fail "y"
dev::ck::case b.test fail "z"
check "repeat name" [dev::ck::failSummary] "3 cases failed: a.test, b.test"

# Past twenty names, the summary shows the first twenty and counts the rest.
reset
for {set i 0} {$i < 25} {incr i} {
    dev::ck::case [format f%02d.test $i] fail "low"
}
set names {}
for {set i 0} {$i < 20} {incr i} { lappend names [format f%02d.test $i] }
check "truncation" [dev::ck::failSummary] \
    "25 cases failed: [join $names {, }], and 5 more"

if {$fails} { puts "$fails failed"; exit 1 }
puts "all passed"
