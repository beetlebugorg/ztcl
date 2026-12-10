# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Runs the comparison benchmarks and the micro benchmarks of the site in
# one quiet window, then makes the charts and prints the summary.
#
#   zig-out/bin/ztcl --allow file,channels,exec,socket,clock,env --tclsh bench/compare/quiet-run.tcl --ztcl PATH --tcl-deps [NAME=]DIR ... [--tclsh [NAME=]PATH ...] [RUN.TCL FLAGS]
#
# It builds no ztcl. Give a ReleaseFast runner with --ztcl. --tcl-deps is
# the folder of tcllib and tcltls for the json and tls tasks of tclsh.
# Each --tclsh adds a tclsh release, such as --tclsh 8.6=PATH --tclsh
# 9.0=PATH --tclsh 9.1=PATH. With none, it uses tclsh on the PATH. A
# tcltls binary loads in one release of Tcl only, so with more than one
# release give each its folder: --tcl-deps 8.6=DIR --tcl-deps 9.0=DIR.
# A DIR must be absolute.
# Other flags go to run.tcl, such as --taskset 2 --taskset-aux 3,
# --rounds 15, or --force.
#
# The steps:
#   1. run.tcl --check: small inputs, one round, the outputs must agree.
#      It also builds the Go and Zig programs and makes the inputs.
#   2. run.tcl: the pre-flight check, a warm-up round, and the rounds.
#   3. chart.tcl: the SVG charts in docs/site/bench/.
#   4. chart.tcl --markdown: the table of docs/performance.md and the
#      summary lines, in bench/compare/.work/summary.md.
#   5. tools/bench/bench-site.tcl: the micro benchmark tables, in
#      bench/compare/.work/site-tables.md.

set here [file dirname [file normalize [info script]]]
set root [file dirname [file dirname $here]]

proc usage {} {
    puts stderr "usage: quiet-run.tcl --ztcl PATH --tcl-deps \[NAME=\]DIR ... \[--tclsh \[NAME=\]PATH ...\] \[RUN.TCL FLAGS\]"
    exit 2
}

set ztcl ""
set deps {}
set tclshs {}
set extra {}
set args $argv
while {[llength $args]} {
    set a [lindex $args 0]
    set args [lrange $args 1 end]
    switch -- $a {
        --ztcl - --tcl-deps - --tclsh {
            if {![llength $args]} usage
            set v [lindex $args 0]
            set args [lrange $args 1 end]
            switch -- $a {
                --ztcl {set ztcl $v}
                --tcl-deps {lappend deps --tcl-deps $v}
                --tclsh {lappend tclshs --tclsh $v}
            }
        }
        -h - --help {
            set f [open [info script]]
            foreach line [lrange [split [read $f] \n] 2 26] {puts [regsub {^# ?} $line {}]}
            close $f
            exit 0
        }
        default {
            lappend extra $a {*}$args
            set args {}
        }
    }
}
if {$ztcl eq "" || ![llength $deps]} usage
if {![llength $tclshs]} {
    set t [auto_execok tclsh]
    set tclshs [list --tclsh [expr {$t ne "" ? [lindex $t 0] : "tclsh"}]]
}
set ztcl [file normalize $ztcl]
set work [file join $here .work]
file mkdir $work
cd $root

proc step {args} {
    exec {*}$args >@stdout 2>@stderr
}
set caps file,channels,exec,socket,clock,env
set run [list $ztcl --allow $caps --tclsh [file join $here run.tcl]]
set chart [list $ztcl --allow file,channels --tclsh [file join $here chart.tcl]]

set start [clock seconds]
step {*}$run --check --ztcl $ztcl {*}$tclshs {*}$deps
step {*}$run --ztcl $ztcl {*}$tclshs {*}$deps {*}$extra
step {*}$chart
exec {*}$chart --markdown > [file join $work summary.md] 2>@stderr
step $ztcl --allow file,channels,exec,clock --tclsh tools/bench/bench-site.tcl --ztcl $ztcl {*}$tclshs --out [file join $work site-tables.md]
set end [clock seconds]

set f [open [file join $work summary.md]]
puts -nonewline [read $f]
close $f
puts ""
puts "The micro benchmark tables: bench/compare/.work/site-tables.md"
puts "The results: bench/compare/results.tsv. The charts: docs/site/bench/."
puts "Run time: [expr {($end - $start) / 60}] minutes."
