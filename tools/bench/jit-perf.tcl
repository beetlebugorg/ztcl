# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Counts the user instructions of the `ztcl` program on `puts hi` and on each
# script of bench/, and compares the counts with a baseline or the gates.
#
#   zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/bench/jit-perf.tcl --record
#                                         writes bench/jit-baseline.tsv
#   ... tools/bench/jit-perf.tcl --check off    `--no-jit`: each count at most 1 %
#                                         above the baseline
#   ... tools/bench/jit-perf.tcl --check jit    `--no-jit-tier2`: each count at most its
#                                         gate in bench/jit-gates.tsv
#   ... tools/bench/jit-perf.tcl --check jit2   no flag: each count at
#                                         most its gate in
#                                         bench/jit-gates2.tsv
#   ... tools/bench/jit-perf.tcl --show [flags] prints the counts with the flags
#
# `-r runner` sets the `ztcl` program. The default is zig-out/bin/ztcl. `-l N`
# sets the limit of `--check off` in tenths of a percent (default 10).
# The limit of `puts hi` is 5000 instructions above the baseline.
# Each count is `perf stat -x, -e instructions:u` of the whole process.
# Run the tool under the memory cap of AGENTS.md.

source [file join [file dirname [file dirname [file normalize [info script]]]] lib run.tcl]
set here [file dirname [file dirname [file normalize [info script]]]]
set root [file dirname $here]
set runner [file join $root zig-out bin ztcl]
set base [file join $root bench jit-baseline.tsv]
set gates [file join $root bench jit-gates.tsv]
set limit 10
set mode ""
set what ""
set show {}
set usage "usage: jit-perf.tcl --record | --check off|jit | --show \[flags\]"
while {[llength $argv]} {
    set argv [lassign $argv o]
    switch -- $o {
        --record {set mode record}
        --check {set mode check; set argv [lassign $argv what]}
        --show {set mode show; set show $argv; set argv {}}
        -r {set argv [lassign $argv runner]}
        -l {set argv [lassign $argv limit]}
        default {puts stderr $usage; exit 2}
    }
}
if {$mode eq ""} {puts stderr $usage; exit 2}
set work [run::tmpdir ztcl-perf]
set f [open $work/hi.tcl w]
puts $f "puts hi"
close $f

# The instruction count of one run, or 0.
proc count {f args} {
    file delete -force $::work/perf
    if {[catch {exec perf stat -x, -e instructions:u -o $::work/perf -- $::runner {*}$args $f >/dev/null 2>/dev/null}]} {return 0}
    foreach line [split [run::read $::work/perf] \n] {
        set fl [split $line ,]
        if {[string first instructions $line] >= 0} {return [lindex $fl 0]}
    }
    return ""
}
set scripts [concat [list $work/hi.tcl] [lsort [glob -directory $root/bench *.tcl]]]
proc name {f} {
    if {$f eq "$::work/hi.tcl"} {return hi}
    file rootname [file tail $f]
}
set status 0
switch $mode {
    record {
        set o [open $base w]
        foreach f $scripts {puts $o "[name $f]\t[count $f --no-jit]"}
        close $o
        puts -nonewline [run::read $base]
    }
    show {
        foreach f $scripts {puts "[name $f]\t[count $f {*}$show]"}
    }
    check {
        switch -- $what {
            off {set flags --no-jit; set table $base}
            jit {set flags --no-jit-tier2; set table $gates}
            jit2 {set flags {}; set table [file join $root bench jit-gates2.tsv]}
            default {puts stderr "--check needs off, jit, or jit2"; exit 2}
        }
        if {![file exists $table]} {puts "no table $table"; exit 0}
        array set want {}
        foreach line [split [run::read $table] \n] {
            set fl [split $line \t]
            if {[llength $fl] >= 2} {set want([lindex $fl 0]) [lindex $fl 1]}
        }
        foreach f $scripts {
            set n [name $f]
            if {![info exists want($n)] || $want($n) eq ""} continue
            set w $want($n)
            set got [count $f {*}$flags]
            if {$what eq "off" && $n eq "hi"} {
                # The startup gate is 5000 instructions.
                set max [expr {$w + 5000}]
            } elseif {$what eq "off"} {
                set max [expr {$w + $w * $limit / 1000}]
            } else {
                set max $w
            }
            if {$got > 0 && $got <= $max} {set r ok} else {set r FAIL; set status 1}
            puts [format {%-10s %12s %12s %6s  %s} $n $got $w [format %.3f [expr {double($got) / $w}]] $r]
        }
    }
}
file delete -force $work
exit $status
