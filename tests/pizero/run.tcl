# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Runs each script of tests/pizero/, and the scripts of tests/avr/ that
# use no command of the AVR boards, two ways and compares the output: in
# a child interpreter of ztcl with the fake board of ztcl::pi, and
# compiled for the Raspberry Pi Zero 2 W and run in the simulator
# (ztcl::pi::run). Then checks the errors of the board.
#
#   zig-out/bin/ztcl --allow file,channels,interp,package --tclsh tests/pizero/run.tcl

package require ztcl::pi
set dir [file dirname [file normalize [info script]]]
set fails 0

proc fail {msg} {
    puts "FAIL $msg"
    incr ::fails
}

proc fakeRun {text in} {
    set c [interp create]
    set ::captured ""
    interp alias $c puts {} capture
    $c eval {package require ztcl::pi}
    $c eval [list ztcl::pi::fake::input $in]
    if {[catch {$c eval $text} msg]} {append ::captured "error: $msg\n"}
    interp delete $c
    return $::captured
}

proc capture {args} {
    if {[lindex $args 0] eq "-nonewline"} {
        append ::captured [lindex $args end]
    } else {
        append ::captured [lindex $args end] \n
    }
}

set avr [file join [file dirname $dir] avr]
set files [glob -directory $dir *.tcl]
foreach name {math.tcl procs.tcl lists.tcl switch.tcl} {lappend files [file join $avr $name]}
foreach file [lsort $files] {
    if {[file tail $file] eq "run.tcl"} continue
    set f [open $file]
    set text [read $f]
    close $f
    set want [fakeRun $text ""]
    if {[catch {ztcl::pi::run $text} r]} {
        fail "[file tail $file]: $r"
        continue
    }
    if {[dict get $r status] ne "done"} {
        fail "[file tail $file]: [dict get $r status]: [dict get $r out]"
    } elseif {[dict get $r out] ne $want} {
        fail "[file tail $file]:\n--- ztcl\n$want--- simulator\n[dict get $r out]"
    }
}

# The input of the UART.
set text "puts \[ztcl::board::uart read\]\nputs \[ztcl::board::uart read\]"
set r [ztcl::pi::run $text -in A]
if {[dict get $r out] ne [fakeRun $text A]} {fail "uart input: [dict get $r out]"}

# Each error names the line and the fix.
foreach {script line text} {
    "ztcl::board::pin write 14 1" 1 "the UART TX of puts"
    "ztcl::board::pin mode 28 out" 1 "GPIO 0 to 27"
    "ztcl::board::adc 0" 1 "is not a command of pizero2w"
    "set x 1.5" 1 "no doubles"
    "puts \[string length abc\]" 1 "text exists only in puts"
} {
    set script [subst -nocommands -novariables $script]
    if {![catch {ztcl::pi::check $script} msg]} {
        fail "no error for: $script"
    } elseif {[string first $text $msg] < 0 || ![string match "line $line: *" $msg]} {
        fail "for: $script\n  got: $msg\n  want line $line and: $text"
    }
}

# A stop on the board prints the error and its line.
set r [ztcl::pi::run "set x 0\nputs \[expr {1 / \$x}\]"]
if {[dict get $r status] ne "error" || [dict get $r out] ne "\nerror: divide by zero at line 2\n"} {
    fail "the stop of a divide by zero: $r"
}

puts "pi: [expr {$fails ? "$fails failed" : "ok"}]"
exit [expr {$fails > 0}]
