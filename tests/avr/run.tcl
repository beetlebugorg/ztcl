# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Runs each script of tests/avr/ two ways and compares the output: in a
# child interpreter of ztcl with the fake board of ztcl::avr, and
# compiled for the ATmega2560 and the ATmega328P and run in the simulator
# (ztcl::avr::run). Then checks the errors of the subset.
#
#   zig-out/bin/ztcl --allow file,channels,interp,package --tclsh tests/avr/run.tcl

package require ztcl::avr
set dir [file dirname [file normalize [info script]]]
set fails 0

proc fail {msg} {
    puts "FAIL $msg"
    incr ::fails
}

proc fakeRun {text} {
    set c [interp create]
    set ::captured ""
    interp alias $c puts {} capture
    $c eval {package require ztcl::avr}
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

foreach file [lsort [glob -directory $dir *.tcl]] {
    if {[file tail $file] eq "run.tcl"} continue
    set f [open $file]
    set text [read $f]
    close $f
    set want [fakeRun $text]
    foreach board {mega2560 uno} {
        if {[catch {ztcl::avr::run $text -board $board} r]} {
            fail "[file tail $file] on $board: $r"
            continue
        }
        if {[dict get $r status] ne "done"} {
            fail "[file tail $file] on $board: [dict get $r status]: [dict get $r out]"
        } elseif {[dict get $r out] ne $want} {
            fail "[file tail $file] on $board:\n--- ztcl\n$want--- simulator\n[dict get $r out]"
        }
    }
}

# The display of the CR-10 V3: the output and the 4 lines of the display
# are the same on the fake board and in the simulator.
foreach file [lsort [glob -directory [file join $dir lcd] *.tcl]] {
    set f [open $file]
    set text [read $f]
    close $f
    set c [interp create]
    set ::captured ""
    interp alias $c puts {} capture
    $c eval {package require ztcl::avr; ztcl::avr::fake board cr10v3}
    if {[catch {$c eval $text} msg]} {append ::captured "error: $msg\n"}
    set want [list $::captured [$c eval {ztcl::avr::fake lcd}]]
    interp delete $c
    if {[catch {ztcl::avr::run $text -board cr10v3} r]} {
        fail "[file tail $file] on cr10v3: $r"
        continue
    }
    set got [list [dict get $r out] [dict get $r lcd]]
    if {$got ne $want} {
        fail "[file tail $file] on cr10v3:\n--- ztcl\n$want\n--- simulator\n$got"
    }
}

# Each error names the line and the fix.
foreach {script line text} {
    "set l 0\nlappend l 1" 2 "holds a number, not a list"
    "set l {}\nwhile 1 {\n  lappend l 1\n}" 2 "has no bound"
    "set l {}\nproc f {} {lappend l 1}\nf" 2 "global l"
    "set l {1 2}\nforeach x \$l {\n  lappend l \$x\n}" 2 "walks a copy"
    "set l {}\nputs \$l" 2 "is a list: use"
    "proc f {n} {\n  global l\n  for {set i 0} {\$i < \$n} {incr i} {lappend l \$i}\n}\nset l {}\nf 3" 3 "constant limit"
    "set x 1\nset x 2.5" 2 "no doubles"
    "puts \[string length abc\]" 1 "text exists only in puts"
    "proc f {a} {return \$a}\nf 1\nf \[expr {1 < 2}\]\nputs \$y" 4 "read before it is set"
    "dict create" 1 "Use fixed arrays"
    "puts lcd hi" 1 "mega2560 has no display"
    "puts lcdx hi" 1 "is not a channel"
    "avr::lcd goto 1" 1 "avr::lcd goto ROW COL"
    "avr::pin blink 13" 1 "avr::pin mode PIN in|out|pullup"
    "avr::pin mode 13 sideways" 1 "in, out, pullup"
    "set g 1\nproc f {} {return \$g}\nputs \[f\]" 2 "global g"
    "set x 1\nswitch \$x {\n  0x10 {puts a}\n}" 3 "Write it as 16"
    "switch -glob 1 {1 {}}" 1 "the patterns are exact"
    "proc f {} {avr::claim stepper}\nf" 1 "top level"
} {
    set script [subst -nocommands -novariables $script]
    if {![catch {ztcl::avr::check $script} msg]} {
        fail "no error for: $script"
    } elseif {[string first $text $msg] < 0 || ![string match "line $line: *" $msg]} {
        fail "for: $script\n  got: $msg\n  want line $line and: $text"
    }
}
if {![catch {ztcl::avr::check "avr::pin write 8 1" -board cr10v3} msg] || [string first "heater of the bed" $msg] < 0} {
    fail "the heater pin of cr10v3: $msg"
}

# avr::claim frees the steppers of the CR-10 V3, and never the heaters.
if {[catch {ztcl::avr::check "avr::claim stepper\navr::pin write 54 1" -board cr10v3} msg]} {
    fail "a claimed stepper pin of cr10v3: $msg"
}
if {![catch {ztcl::avr::check "avr::claim stepper\navr::pin write 10 1" -board cr10v3} msg] || [string first "heater of the hot end" $msg] < 0} {
    fail "a claim frees a heater: $msg"
}
if {![catch {ztcl::avr::check "avr::claim heater" -board cr10v3} msg] || ![string match "line 1: *no pins of the group*" $msg]} {
    fail "a claim of heaters: $msg"
}

puts "avr: [expr {$fails ? "$fails failed" : "ok"}]"
exit [expr {$fails > 0}]
