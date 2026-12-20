# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Runs each script of tests/c64/ two ways and compares the output and the
# writes to the SID: in a child interpreter of ztcl with the fake machine
# of ztcl::c64, and compiled for the C64 and the C128 and run in the
# simulator (ztcl::c64::run). Then checks the errors of the build.
#
#   zig-out/bin/ztcl --allow file,channels,interp,package --tclsh tests/c64/run.tcl

package require ztcl::c64
package require ztcl::nes
set dir [file dirname [file normalize [info script]]]
set fails 0

proc fail {msg} {
    puts "FAIL $msg"
    incr ::fails
}

proc capture {args} {
    if {[lindex $args 0] eq "-nonewline"} {
        append ::captured [lindex $args end]
    } else {
        append ::captured [lindex $args end] \n
    }
}

# The output, and the register and the value of each write to the SID.
proc fakeRun {text} {
    set c [interp create]
    set ::captured ""
    interp alias $c puts {} capture
    $c eval {package require ztcl::c64}
    if {[catch {$c eval $text} msg]} {append ::captured "error: $msg\n"}
    set sid {}
    foreach w [$c eval {ztcl::c64::fake sid}] {lappend sid [lrange $w 1 2]}
    interp delete $c
    return [list $::captured $sid]
}

foreach file [lsort [glob -directory $dir *.tcl]] {
    if {[file tail $file] eq "run.tcl"} continue
    set f [open $file]
    set text [read $f]
    close $f
    set want [fakeRun $text]
    # A line "# boards: NAME ..." limits a file to those machines.
    set boards [ztcl::c64::boards]
    regexp -line {^# boards: (.*)$} $text -> boards
    foreach board $boards {
        if {[catch {ztcl::c64::run $text -board $board} r]} {
            fail "[file tail $file] on $board: $r"
            continue
        }
        set sid {}
        foreach w [dict get $r sid] {lappend sid [lrange $w 1 2]}
        set got [list [dict get $r out] $sid]
        if {[dict get $r status] ne "done"} {
            fail "[file tail $file] on $board: [dict get $r status]: [dict get $r out]"
        } elseif {$got ne $want} {
            fail "[file tail $file] on $board:\n--- ztcl\n$want\n--- simulator\n$got"
        }
    }
}

# Each error names the line and the reason.
foreach {script line text} {
    "set x 1\nputs \[expr {40000}\]" 2 "16 bits"
    "set x 1.5" 1 "no doubles"
    "puts \"a~b\"" 1 "PETSCII"
    "ztcl::board::sid wave 1 square" 1 "triangle, saw, pulse"
    "ztcl::board::sid adsr 1 2 3" 1 "ztcl::board::sid adsr VOICE A D S R"
    "ztcl::board::sid filter mid 1 1 1" 1 "low, band, high"
    "ztcl::board::sid filter low 1 1 4" 1 "is not one of: 1, 2, 3"
    "ztcl::board::sid note 1 c9 5" 1 "c0 to a#7"
    "ztcl::board::sid note 1 a#7x 5" 1 "is not a number"
} {
    set script [subst -nocommands -novariables $script]
    if {![catch {ztcl::c64::check $script} msg]} {
        fail "no error for: $script"
    } elseif {[string first $text $msg] < 0 || ![string match "line $line: *" $msg]} {
        fail "for: $script\n  got: $msg\n  want line $line and: $text"
    }
}

# The NES has its own module.
if {[ztcl::nes::boards] ne {nes nes-cnrom nes-uxrom}} {fail "ztcl::nes::boards: [ztcl::nes::boards]"}
if {[lsearch -glob [ztcl::c64::boards] nes*] >= 0} {fail "ztcl::c64::boards lists an NES board"}
if {![catch {ztcl::c64::check {puts hi} -board nes}]} {
    fail "ztcl::c64::check takes an NES board"
} elseif {![string match "*ZTCL C64 BOARD*" $::errorCode]} {
    fail "wrong code for an NES board on c64: $::errorCode"
}
if {![catch {ztcl::nes::check {puts hi} -board c64}] || ![string match "*ZTCL NES BOARD*" $::errorCode]} {
    fail "ztcl::nes::check takes a C64 board"
}
if {[string range [ztcl::nes::build {puts hi}] 0 3] ne "NES\x1a"} {fail "ztcl::nes::build has no iNES magic"}

puts "c64: [expr {$fails ? "$fails failed" : "ok"}]"
exit [expr {$fails > 0}]
