# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Measures the app that runs on a TclOS board (ztcl#2524). It reads the
# counters of `tclos::stats` on the board, waits SECONDS, reads them
# again, and gives the frames a second, the share of core 0 in the work
# of the frames, and the microseconds of each stage for each frame:
# script, style, layout, paint, render, present, and the wait. The counters grow from the boot, so the numbers are the
# differences. The row goes to the TSV file of results with LABEL.
# `-compare A B` prints the table of the rows of label A and label B,
# with the change of each number. A speed change lands with that table
# on its issue.
#
#   Z="ztcl --net any --allow socket,channels,file,clock,event --tclsh"
#   $Z tools/pi/bench.tcl BOARD_IP LABEL ?-seconds 10? ?-file pi-bench.tsv?
#   $Z tools/pi/bench.tcl -compare BEFORE AFTER ?-file pi-bench.tsv?
#
# The run uses tools/pi/ask.tcl, from the folder of this script.

set keys {frames script style layout paint render present wait}
set file pi-bench.tsv
set seconds 10
set pos {}
for {set i 0} {$i < [llength $argv]} {incr i} {
    set a [lindex $argv $i]
    switch -- $a {
        -seconds { set seconds [lindex $argv [incr i]] }
        -file { set file [lindex $argv [incr i]] }
        default { lappend pos $a }
    }
}

# The numbers of a row: a dict of the frames a second, the busy share, and
# the microseconds of each stage for each frame.
proc numbers {a b secs} {
    set n [expr {[dict get $b frames] - [dict get $a frames]}]
    set d [dict create fps [expr {$n / double($secs)}]]
    set work 0
    foreach k {script style layout paint render present wait} {
        set us [expr {[dict get $b $k] - [dict get $a $k]}]
        if {$k ne "wait"} { incr work $us }
        dict set d $k [expr {$n > 0 ? $us / double($n) : 0}]
    }
    # The share of the time of core 0 in the stages of a frame. The
    # counters busy and total of the board change only now and then.
    dict set d work% [expr {100.0 * $work / ($secs * 1e6)}]
    return $d
}

proc rowsOf {file label} {
    set out {}
    if {![file exists $file]} { return $out }
    set f [open $file]
    foreach l [split [read $f] \n] {
        set v [split $l \t]
        if {[lindex $v 1] eq $label} { lappend out [lindex $v 2] }
    }
    close $f
    return $out
}

if {[lindex $pos 0] eq "-compare"} {
    lassign $pos - before after
    set A [rowsOf $file $before]
    set B [rowsOf $file $after]
    if {![llength $A] || ![llength $B]} { puts stderr "bench: no rows of $before or of $after in $file"; exit 1 }
    puts [format "| %-9s | %10s | %10s | %8s |" number $before $after change]
    puts "|---|---:|---:|---:|"
    foreach k [dict keys [lindex $A 0]] {
        set x 0; foreach r $A { set x [expr {$x + [dict get $r $k]}] }; set x [expr {$x / [llength $A]}]
        set y 0; foreach r $B { set y [expr {$y + [dict get $r $k]}] }; set y [expr {$y / [llength $B]}]
        set ch [expr {$x != 0 ? [format %+.1f%% [expr {100.0 * ($y - $x) / $x}]] : "-"}]
        puts [format "| %-9s | %10.1f | %10.1f | %8s |" $k $x $y $ch]
    }
    puts "\n[llength $A] run(s) of $before, [llength $B] run(s) of $after. Stages in microseconds for each frame."
    exit 0
}

lassign $pos ip label
if {$ip eq "" || $label eq ""} { puts stderr "use: bench.tcl BOARD_IP LABEL ?-seconds N? | -compare A B"; exit 2 }
set script [format {
    set a [tclos::stats]
    after %d {set ::bench_done 1}
    vwait ::bench_done
    set b [tclos::stats]
    set out {}
    foreach k {%s} { lappend out [dict get $a $k] [dict get $b $k] }
    puts $out
} [expr {$seconds * 1000}] $keys]
set ask [file join [file dirname [info script]] ask.tcl]
set exe [info nameofexecutable]
set got [exec $exe --net any --allow socket,channels,clock,event --tclsh $ask $ip << $script]
set a [dict create]
set b [dict create]
foreach k $keys {x y} $got { dict set a $k $x; dict set b $k $y }
set d [numbers $a $b $seconds]
set f [open $file a]
puts $f [join [list [clock seconds] $label $d] \t]
close $f
dict for {k v} $d { puts [format "%-8s %10.1f" $k $v] }
