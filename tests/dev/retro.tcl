# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Tests of ./dev retro (tools/dev/retro.tcl, #2523): the counts of the
# events of the lander, and the first rule that the numbers meet.
#
# Use: ztcl --allow file,channels --tclsh tests/dev/retro.tcl

set top [file dirname [file dirname [file dirname [file normalize [info script]]]]]
namespace eval dev {}
proc dev::sub {args} {}
proc dev::command {args} {}
source [file join $top tools dev ledger.tcl]
source [file join $top tools dev retro.tcl]

set fails 0
proc check {name got want} {
    if {$got ne $want} {
        puts "FAIL $name: got {$got}, want {$want}"
        incr ::fails
    } else {
        puts "ok   $name"
    }
}

set lines {
    {10:00 LANDED ztcl abc123 land/a 1}
    {10:01 SKIP ztcl land/b (docs run started)}
    {10:02 SKIP ztcl land/b (conflict)}
    {10:03 SKIP ztk land/c (conflict)}
    {10:04 SKIP ztk land/d (conflict)}
    {10:05 LANDED ztk def456 land/e}
}
set ev [dev::retro::events $lines]
check lands [dict get $ev lands] 2
check skips [dict get $ev skips] {conflict 3}
check red [dict get $ev red] {}
check skip-rule [string match {3 lands stopped with "conflict"*} [dev::retro::propose $ev {} {}]] 1

set ev [dev::retro::events {{11:00 RED ztk 1234567 9 GitHub runs failed on 1234567: Main check,} {12:00 RED ztk abcdef0 3 GitHub runs failed on abcdef0: Main check}}]
check red-rule [string match {*2 time(s) in ztk: "GitHub runs failed on SHA: Main check"*} [dev::retro::propose $ev {} {}]] 1

set ev [dev::retro::events {}]
check review-rule [string match {The reviewer bugs m1 was right in 1 of 5*} [dev::retro::propose $ev {} {{bugs m1 1 4 0}}]] 1
check failed-rule [string match {The median land failed 2 checks*} [dev::retro::propose $ev {{failed 2} {failed 3} {failed 0}} {}]] 1
check none [dev::retro::propose $ev {{failed 0}} {{bugs m1 4 1 0}}] {}

check tool-title [dev::retro::toolTitle outline] {Tool cost: ztcl code outline prints too much}
check tool-body [string match {### The problem*`ztcl code outline` printed 7222 bytes in 1 runs*### Size*} [dev::retro::toolBody outline 7222 1]] 1

if {$fails} { puts "$fails failed"; exit 1 }
puts "all passed"
