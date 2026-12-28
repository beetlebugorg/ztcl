# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The checks of the area suite: the Tcl 9.1 test suite (core-9-1-0) on the
# Debug `ztcl` program of zig-out, a build with the C API (-Dcext=true),
# with --test-commands (docs/dev/dev-tool.md). The unit tests and
# jit-diff use the same program. Each test file of the suite is a case:
# it passes when its pass count is at least the count of
# docs/dev/suite-counts-9.tsv, for the interpreter or the JIT.

namespace eval dev::check {

# The runner of the suite: the Debug `ztcl` program of zig-out.
check suite-runner suite {
    metric size [expr {[file size [runner]] / 1024}] KiB
}

# Tcl 9.1.0, the 37 core files, with the interpreter.
check suite-9.1 suite -uses suite-runner -limit 7200 {
    suite {} docs/dev/suite-counts-9.tsv 0
}

# Tcl 9.1.0, all files, with the interpreter.
check suite-9.1-all suite -uses suite-runner -limit 7200 {
    suite {-all} docs/dev/suite-counts-9.tsv 0
}

# Tcl 9.1.0, all 5,988 tests of httpPipeline.test: about 8 minutes. The
# other checks run a sample of them (tools/dev/suite.tcl).
check suite-9.1-pipeline suite -uses suite-runner -limit 7200 {
    suite {-pipeline 1 httpPipeline.test} docs/dev/suite-counts-9.tsv 0
}

# Tcl 9.1.0, all files, with the JIT.
check suite-9.1-jit suite -uses suite-runner -limit 7200 {
    suite {-all -jit} docs/dev/suite-counts-9.tsv 1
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
    # The tests that fail on a platform for a known reason, for each file.
    # zipfs.test: 14 tests of `zipfs lmkimg` and of the methods bzip2, lzma,
    # xz, and zstd (ztcl#2656). exec.test: exec-17.1 (ztcl#2653).
    variable platformLess {Darwin {zipfs.test 14 exec.test 1}}
}

# Runs the suite with the suite runner and these options of ./dev suite
# run. Records a case for each file against the column of the counts, and
# the metrics of the totals. Gives the total pass count. RUNNER is the
# runner to use (default: the Debug `ztcl` program of zig-out/bin).
proc dev::ck::suite {opts counts column {runner ""}} {
    variable loose
    variable platformSkips
    variable platformLess
    if {$runner eq ""} {set runner [runner]}
    # The counts come from a program with the C API. Without it, set,
    # string, parse, and binary lose the tests that call it, and their
    # failures hide the cause.
    set probe [file join [env DEV_RUN] has-capi.tcl]
    dev::write $probe "puts \[llength \[info commands testbytestring\]\]\n"
    if {[string trim [sh [shellQuote $runner] --test-commands --tclsh [shellQuote $probe]]] ne "1"} {
        fail "the program $runner has no C API, and the counts need it: zig build -Dcext=true"
    }
    set less [expr {[dict exists $platformLess $::tcl_platform(os)] ? [dict get $platformLess $::tcl_platform(os)] : {}}]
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
        if {$f eq "httpPipeline.test"} {
            # The floor counts all tests of the file, and most runs take a
            # sample: so the failures count. A test with 0 to 3 ms between
            # two requests can fail on a busy machine.
            if {$p == 0 || $x > 2 + $p / 1000} {case $f fail "pass $p fail $x"} else {case $f ok "pass $p"}
        } elseif {[dict exists $base $f]} {
            set want [expr {[dict get $base $f] - ([dict exists $loose $f] ? [dict get $loose $f] : 0)
                - ([dict exists $hostSkips $f] ? [dict get $hostSkips $f] : 0)
                - ([dict exists $less $f] ? [dict get $less $f] : 0)}]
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
