# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Tests of the fail line of a check with failed cases
# (tools/dev/check/api.tcl): it names the first 5 cases, so a red check
# in a log of CI says which case failed.
#
# Use: ztcl --allow file,channels,exec --tclsh tests/dev/fail-line.tcl

set top [file dirname [file dirname [file dirname [file normalize [info script]]]]]
set api [file join $top tools dev check api.tcl]
source $api
set fails 0

proc expect {what got want} {
    if {$got ne $want} {
        puts "FAIL $what\n  got:  $got\n  want: $want"
        incr ::fails
    }
}

expect one [dev::ck::failLine 1 {fCmd.test}] "1 cases failed: fCmd.test"
expect five [dev::ck::failLine 5 {a b c d e}] "5 cases failed: a, b, c, d, e"
expect seven [dev::ck::failLine 7 {a b c d e f g}] "7 cases failed: a, b, c, d, e, and 2 more"

# A check whose body fails two cases and passes one: its last record is
# the fail line with the two names, and it exits 1.
set script [file join $top .zig-cache fail-line-[pid].tcl]
set f [open $script w]
puts $f [list source $api]
# main goes to the top of the repository, which ./dev names.
puts $f [list proc dev::path {} [list return $top]]
puts $f {dev::ck::main t {case fCmd.test fail {pass 185}; case io.test ok; case socket.test fail}}
close $f
set code [catch {exec [info nameofexecutable] --allow file,channels,exec --tclsh $script} out]
file delete $script
expect code $code 1
expect record [lindex [lsearch -all -inline [split $out \n] "##dev *"] end] \
    "##dev [list fail {2 cases failed: fCmd.test, socket.test}]"

if {$fails} {
    puts "$fails failed"
    exit 1
}
puts "fail-line: all passed"
