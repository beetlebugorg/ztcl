# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Tests of the records of a run of the suite (tt_note of
# tools/suite/tcltest.tcl, ztcl#2610): a test whose name has characters
# above ASCII gets its whole line, also with stdout in iso8859-1, the
# encoding of LANG=C on Linux and macOS.
#
# Use: ztcl --allow file,channels,exec --tclsh tests/dev/suite-record.tcl

set top [file dirname [file dirname [file dirname [file normalize [info script]]]]]
set fails 0
proc check {name got want} {
    if {$got ne $want} {
        puts "FAIL $name: got {$got}, want {$want}"
        incr ::fails
    } else {
        puts "ok   $name"
    }
}

# A child runs three skipped tests and one that passes, with the
# records on, and writes to stdout in iso8859-1 as on Linux.
set dir [file join [expr {[info exists env(TMP)] ? $env(TMP) : "/tmp"}] suite-record-[pid]]
file mkdir $dir
set script [file join $dir run.tcl]
set f [open $script w]
fconfigure $f -encoding utf-8
puts $f [string map [list @TCLTEST@ [list [file join $top tools suite tcltest.tcl]]] {
    set tt_record 1
    source -encoding utf-8 @TCLTEST@
    fconfigure stdout -encoding iso8859-1 -translation lf
    tcltest::test nfc-2-\u1ed1 {a name outside iso8859-1} -constraints nosuch -body {}
    tcltest::test nfc-3-\u00e9 {a name inside iso8859-1} -constraints nosuch -body {}
    tcltest::test nfc-4-\U0001F600 {a name above the BMP} -constraints nosuch -body {}
    tcltest::test plain-1 {an ASCII name} -body {return 1} -result 1
    tcltest::cleanupTests
}]
close $f
set out [exec [info nameofexecutable] --allow file,channels --tclsh $script]
file delete -force $dir

set records [lmap l [split $out \n] {
    if {![string match "tt\t*" $l]} continue
    set l
}]
check records-count [llength $records] 4
check record-above-latin1 [lindex $records 0] "tt\tskip\tnfc-2-\\u1ED1\tnosuch"
check record-latin1 [lindex $records 1] "tt\tskip\tnfc-3-\\u00E9\tnosuch"
check record-above-bmp [lindex $records 2] "tt\tskip\tnfc-4-\\U0001F600\tnosuch"
check record-ascii [lindex $records 3] "tt\tpass\tplain-1\t"
check counts-line [regexp -line {^pass 1 fail 0 skip 3$} $out] 1

if {$fails} {
    puts "$fails failed"
    exit 1
}
puts "all passed"
