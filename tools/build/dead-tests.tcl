# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Finds the tests of src/ that `zig build test` never runs (ztcl#2588).
#
#   zig build test-names
#   tclsh tools/build/dead-tests.tcl ?-root DIR? ?NAMES?
#
# Zig collects the tests of a file only when a test block of the program
# reaches the file. A file with no such reference compiles, and its tests
# run nowhere, with no message.
#
# NAMES is the folder of `zig build test-names` (default:
# zig-out/test-names). Each file there has `root ROOT`, the root file of a
# test program, and the full name of each test: the path of the file from
# the folder of the root with dots, the structs around the test, `test`
# or `decltest`, and the name. The script reads each `test "NAME"` and
# `test NAME` of src/ and looks for it in these names. A `test` with no
# name has no name to compare, so it does not count.
#
# tools/build/dead-tests.tsv has the files with a reason to be in no
# program of the step: another system, or an optional module. A reason that
# names only systems and processors, such as `macOS`, `x86-64`, or `macOS,
# Linux x86-64`, counts on each other host. On a host that it names, the
# tests of the file must run, so a test that no system runs is still found.
# A row that names no file with a test fails. It runs in tclsh 8.6 or later, and in
# ztcl with --allow file,channels.
# Exit status: 0, 1 for a test that never runs or a bad row, 2 for a wrong
# use.

namespace eval dead {}

proc dead::text {path} {
    set f [open $path r]
    fconfigure $f -encoding utf-8
    set d [read $f]
    close $f
    return $d
}

# The Zig files below a folder, as paths from the root of the tree.
proc dead::files {root dir} {
    set out [glob -nocomplain -tails -directory $root $dir/*.zig]
    foreach d [glob -nocomplain -tails -types d -directory $root $dir/*] {lappend out {*}[files $root $d]}
    return $out
}

# The value of the text of a Zig string.
proc dead::unescape {s} {
    regsub -all {\\u\{([0-9a-fA-F]+)\}} $s {\\U\1} s
    string map [list \n \\n] [subst -nocommands -novariables $s]
}

# The names of the tests of a Zig source: `test.NAME` or `decltest.NAME`.
proc dead::tests {source} {
    set out {}
    foreach {- name} [regexp -all -inline -line {^[ \t]*test "((?:[^"\\]|\\.)*)" *\{} $source] {lappend out test.[unescape $name]}
    foreach {- name} [regexp -all -inline -line {^[ \t]*test ([A-Za-z_]\w*) *\{} $source] {lappend out decltest.$name}
    return $out
}

# The names of this host in tools/build/dead-tests.tsv: the system and the
# processor.
proc dead::host {} {
    global tcl_platform
    set os [string map {Darwin macOS {Windows NT} Windows} $tcl_platform(os)]
    list $os [string map {x86_64 x86-64 amd64 x86-64 aarch64 arm64} $tcl_platform(machine)]
}

# 1 when REASON excuses the tests of a file on the host HOST.
proc dead::excuses {reason host} {
    set here 0
    foreach part [split $reason ,] {
        set all 1
        foreach w [split [string trim $part]] {
            if {$w ni {Linux macOS Windows x86-64 arm64}} {return 1}
            if {$w ni $host} {set all 0}
        }
        if {$all} {set here 1}
    }
    expr {!$here}
}

proc dead::main {argv} {
    set host [host]
    set root [file dirname [file dirname [file dirname [file normalize [info script]]]]]
    if {[lindex $argv 0] eq "-root"} {
        set root [file normalize [lindex $argv 1]]
        set argv [lrange $argv 2 end]
    }
    if {[llength $argv] > 1} {
        puts stderr "usage: tools/build/dead-tests.tcl ?-root DIR? ?NAMES?"
        return 2
    }
    set names [expr {[llength $argv] ? [lindex $argv 0] : [file join $root zig-out test-names]}]
    set lists [glob -nocomplain -directory $names *.txt]
    if {![llength $lists]} {
        puts "FAIL $names has no list of tests: run zig build test-names"
        return 1
    }
    # run(FOLDER) has the names of the programs with their root file there.
    array set run {}
    foreach f $lists {
        set lines [split [string trimright [text $f] \n] \n]
        if {![regexp {^root (.+)$} [lindex $lines 0] - top]} {
            puts "FAIL $f: no line with the root file"
            return 1
        }
        set top [string map {\\ /} $top]
        foreach n [lrange $lines 1 end] {dict set run([file dirname $top]) $n 1}
    }
    set bad 0
    set total 0
    set ran 0
    set rows {}
    foreach line [split [text [file join $root tools build dead-tests.tsv]] \n] {
        if {$line eq "" || [string index $line 0] eq "#"} continue
        lassign [split $line \t] glob reason
        if {$reason eq ""} {puts "FAIL dead-tests.tsv: no reason for $glob"; incr bad}
        lappend rows $glob [excuses $reason $host]
        set used($glob) 0
    }
    foreach file [lsort [files $root src]] {
        set tests [tests [text [file join $root $file]]]
        if {![llength $tests]} continue
        incr total [llength $tests]
        set excused 0
        foreach {glob excuse} $rows {
            if {[string match $glob $file]} {set excused [expr {$excused || $excuse}]; set used($glob) 1}
        }
        # The names of the programs whose folder has the file, by the last
        # part of each name after the path of the file.
        array unset have
        foreach dir [array names run] {
            if {![string match $dir/* $file]} continue
            set prefix [string map {/ .} [file rootname [string range $file [string length $dir/] end]]].
            foreach n [dict keys $run($dir) [string map {* \\* ? \\? [ \\[ ] \\] \\ \\\\} $prefix]*] {
                set rest [string range $n [string length $prefix] end]
                set have($rest) 1
                # A test in a struct has the name of the struct first.
                if {[regexp {^[\w.]*?\.((?:decl)?test\..*)$} $rest - inner]} {set have($inner) 1}
            }
        }
        foreach t $tests {
            if {[info exists have($t)]} {
                incr ran
            } elseif {!$excused} {
                puts "FAIL $file: no test program runs the test \"[regsub {^(decl)?test\.} $t {}]\". Add `_ = @import(\"...\")` of the file to the test block of a root, such as src/ztcl.zig, or give the reason in tools/build/dead-tests.tsv."
                incr bad
            }
        }
    }
    foreach {glob excuse} $rows {
        if {!$used($glob)} {puts "FAIL dead-tests.tsv: $glob matches no file with a test. Remove the row."; incr bad}
    }
    if {!$bad} {puts "ok   $ran of $total tests of src/ run in zig build test, and each other one has a reason"}
    return [expr {$bad ? 1 : 0}]
}

exit [dead::main $argv]
