# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Tests of tools/suite/new-fails.tcl: a new failure, a lost test, a fixed
# test, and a skip that stays a skip.
#
# Use: ztcl --allow file,channels --tclsh tests/dev/new-fails.tcl

set top [file dirname [file dirname [file dirname [file normalize [info script]]]]]
set argv {}
source [file join $top tools suite new-fails.tcl]
set fails 0
proc check {name got want} {
    if {$got ne $want} {
        puts "FAIL $name: got {$got}, want {$want}"
        incr ::fails
    } else {
        puts "ok   $name"
    }
}

set old [dict create {a.test a-1} pass {a.test a-2} fail {a.test a-3} pass {b.test b-1} skip {b.test b-2} pass]
set new [dict create {a.test a-1} fail {a.test a-2} pass {a.test a-3} pass {b.test b-1} skip]
check "changes" [changes $old $new] {{{a.test a-1}} {{b.test b-2}} 1}
check "no change" [changes $old $old] {{} {} 0}

if {$fails} { puts "$fails failed"; exit 1 }
puts "all passed"
