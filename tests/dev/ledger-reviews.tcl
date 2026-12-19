# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Tests of the review marks of the ledger (tools/dev/ledger.tcl, #2522):
# dev::ledger::reviewsIn reads the lines "Reviewer: NAME MODEL" and
# "Review: F1 fixed, F2 false, ..." of the text of the commits of a land,
# and dev::ledger::reviewWarning names a review with no marks.
#
# Use: ztcl --allow file,channels --tclsh tests/dev/ledger-reviews.tcl

set top [file dirname [file dirname [file dirname [file normalize [info script]]]]]
namespace eval dev {}
proc dev::sub {args} {}
proc dev::command {args} {}
source [file join $top tools dev ledger.tcl]

set fails 0
proc check {name got want} {
    if {$got ne $want} {
        puts "FAIL $name: got {$got}, want {$want}"
        incr ::fails
    } else {
        puts "ok   $name"
    }
}

check none [dev::ledger::reviewsIn "Fix a bug\n\nCloses #1"] {}
check one [dev::ledger::reviewsIn "Fix\n\nReviewer: bugs opus-5.5\nReview: F1 fixed, F2 false, F3 skipped, F4 fixed\n"] {{bugs opus-5.5 2 1 1}}
check two [dev::ledger::reviewsIn "A\nReviewer: a m1\nReview: F1 false\nB\nReviewer: b m2\nReview: F1 fixed, F2 fixed"] {{a m1 0 1 0} {b m2 2 0 0}}
check unmarked [dev::ledger::reviewsIn "Reviewer: a m1\nno marks"] {{a m1 0 0 0}}
check warn [dev::ledger::reviewWarning "Reviewer: a m1\n"] {the review of a (m1) has no line "Review: F1 fixed, F2 false, ..."}
check nowarn [dev::ledger::reviewWarning "Reviewer: a m1\nReview: F1 fixed"] {}
check noreview [dev::ledger::reviewWarning "Closes #3"] {}

if {$fails} { puts "$fails failed"; exit 1 }
puts "all passed"
