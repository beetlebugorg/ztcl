# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The checks of the area suite: the Tcl test suite with the suite runner
# (docs/dev/dev-tool.md). Each test file of the suite is a case: it passes
# when its pass count is at least the count of docs/dev/suite-counts.tsv
# (or suite-counts-9.tsv for Tcl 9.1), for the interpreter or the JIT.

namespace eval dev::check {

# The suite runner: an optimized runner with the safety checks and the
# commands of the suite.
check suite-runner suite {
    zig build -Doptimize=ReleaseSafe -Dtcl-api=8.6 suite-runner
    metric size [expr {[file size [exe zig-out/bin/ztcl-suite]] / 1024}] KiB
}

# The suite runner with the C API of Tcl 9.1: the runner of the Tcl 9.1
# suite. The counts of suite-counts-9.tsv come from it.
check suite-runner-9.1 suite {
    zig build -Dcext=true -Dtcl-api=9.1 -Doptimize=ReleaseSafe --prefix zig-out/suite-9.1 suite-runner
}

# Tcl 8.6.16, the 152 files, with the interpreter.
check suite-8.6 suite -uses suite-runner -limit 7200 {
    suite {-all} docs/dev/suite-counts.tsv 0
}

# Tcl 8.6.16, the 152 files, with the JIT.
check suite-8.6-jit suite -uses suite-runner -limit 7200 {
    suite {-all -jit} docs/dev/suite-counts.tsv 1
}

# Tcl 9.1.0, the core files, with the interpreter.
check suite-9.1 suite -uses suite-runner-9.1 -limit 7200 {
    suite {-tag core-9-1-0} docs/dev/suite-counts-9.tsv 0 [exe zig-out/suite-9.1/bin/ztcl-suite]
}

# Tcl 9.1.0, the core files, with the JIT.
check suite-9.1-jit suite -uses suite-runner-9.1 -limit 7200 {
    suite {-tag core-9-1-0 -jit} docs/dev/suite-counts-9.tsv 1 [exe zig-out/suite-9.1/bin/ztcl-suite]
}

# The 37 core files of 8.6 in a `ztcl` program with no JIT: at least 19,241 pass.
check suite-nojit suite -uses suite-runner {
    set total [suite {-nojit} "" 0]
    expect $total >= 19241 "the pass count with no JIT dropped"
}

}

namespace eval dev::ck {
    # The timing tests of these files change between runs, so their
    # counts can be lower by 2.
    variable loose {socket.test 2 io.test 2 chanio.test 2}
    # The constraints of Tcl that skip a test on this host by design,
    # such as notOSX on macOS (13 tests of socket.test). The counts come
    # from Linux, so a file may pass that many tests less here.
    variable platformSkips {Darwin {notOSX}}
}

# Runs the suite with the suite runner and these options of ./dev suite
# run. Records a case for each file against the column of the counts, and
# the metrics of the totals. Gives the total pass count. RUNNER is the
# suite runner to use (default: the runner of zig-out/bin).
proc dev::ck::suite {opts counts column {runner ""}} {
    variable loose
    variable platformSkips
    if {$runner eq ""} {set runner [exe zig-out/bin/ztcl-suite]}
    set table [dev::path zig-out suite-check-[pid].tsv]
    set out [sh [shellQuote [dev::path dev]] suite run -j 0 -runner [shellQuote [file normalize $runner]] -out [shellQuote $table] {*}$opts]
    # The tests of each file that a constraint of this platform skips.
    set hostSkips [dict create]
    set mine [expr {[dict exists $platformSkips $::tcl_platform(os)] ? [dict get $platformSkips $::tcl_platform(os)] : {}}]
    if {[file exists $table]} {
        foreach line [split [dev::read $table] \n] {
            lassign [split $line \t] f kind why n
            if {$kind eq "skipped" && $why in $mine} {dict incr hostSkips $f $n}
        }
        file delete $table
    }
    set base [dict create]
    if {$counts ne ""} {
        foreach line [split [dev::read $counts] \n] {
            if {[string index $line 0] eq "#" || [string trim $line] eq ""} continue
            set c [split $line \t]
            dict set base [lindex $c 0] [lindex $c [expr {$column + 1}]]
        }
    }
    set total {0 0 0}
    # sh reads bytes, and the runner on Windows ends each line with \r\n.
    foreach line [split [string map {\r\n \n} $out] \n] {
        if {![regexp {^(\S+)\s+pass (\d+) fail (\d+) skip (\d+)$} $line - f p x s]} {
            if {[regexp {^(\S+\.test)\s+no result (.*)$} $line - f why]} {case $f fail $why}
            continue
        }
        if {$f eq "total"} {
            set total [list $p $x $s]
            continue
        }
        if {[dict exists $base $f]} {
            set want [expr {[dict get $base $f] - ([dict exists $loose $f] ? [dict get $loose $f] : 0)
                - ([dict exists $hostSkips $f] ? [dict get $hostSkips $f] : 0)}]
            if {$p < $want} {
                case $f fail "pass $p, recorded [dict get $base $f]"
            } else {
                case $f ok "pass $p"
            }
        } else {
            case $f ok "pass $p fail $x skip $s"
        }
    }
    lassign $total p x s
    metric pass $p "" -better high
    metric fail $x "" -better low
    metric skip $s "" -better low
    if {[dict exists $base total] && $p < [dict get $base total]} {
        puts "the total pass count $p is below the recorded [dict get $base total]"
    }
    return $p
}
