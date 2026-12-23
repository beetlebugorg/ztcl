# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Compares two records of the suite (./dev suite run -records): the tests
# that pass in OLD and fail in NEW, and the tests of OLD that NEW does not
# have. The nightly run of Windows uses it against its run before, so it
# reports only what changed.
#
#   ztcl --allow file,channels --tclsh tools/suite/new-fails.tcl OLD NEW
#
# Prints a Markdown list of each new failure and each lost test, and the
# counts. Exits with 1 when there is one.

proc readRecords {path} {
    set d [dict create]
    set f [open $path]
    fconfigure $f -encoding utf-8
    while {[gets $f line] >= 0} {
        lassign [split $line \t] file kind name
        if {$name eq ""} continue
        dict set d "$file $name" $kind
    }
    close $f
    return $d
}

# The changes from the dict OLD to the dict NEW: {newFails lost fixed}.
proc changes {old new} {
    set newFails {}
    set lost {}
    set fixed 0
    dict for {k kind} $old {
        if {![dict exists $new $k]} { lappend lost $k; continue }
        set now [dict get $new $k]
        if {$kind eq "pass" && $now eq "fail"} { lappend newFails $k }
        if {$kind eq "fail" && $now eq "pass"} { incr fixed }
    }
    list [lsort $newFails] [lsort $lost] $fixed
}

if {[info exists ::argv0] && [file tail $::argv0] eq "new-fails.tcl" && [llength $::argv] == 2} {
    lassign [changes [readRecords [lindex $argv 0]] [readRecords [lindex $argv 1]]] newFails lost fixed
    puts "new failures: [llength $newFails], lost tests: [llength $lost], fixed: $fixed"
    foreach k $newFails { puts "- fails now: `$k`" }
    foreach k $lost { puts "- not run now: `$k`" }
    exit [expr {[llength $newFails] + [llength $lost] > 0}]
}
