# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Builds ztcl with ThreadSanitizer and runs the thread tests with it.
#
#   zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/tsan/tsan.tcl [-n runs]
#
#   -n  Runs each file of tests/thread/ this many times. The default is 1.
#
# The script builds two runners for x86_64-linux-gnu: zig-out/tsan with
# ThreadSanitizer, and zig-out/tsan-plant with the planted race of
# -Dtsan-plant=true. It then checks three things:
#
# 1. The planted race: ThreadSanitizer reports tsv.opIncr for
#    tools/tsan/plant.tcl.
# 2. The stop flag: with no suppression, ThreadSanitizer reports
#    thread.stopWorker for tools/tsan/stop.tcl.
# 3. The thread tests of tests/thread/ with tools/tsan/tsan.supp give no
#    report.
#
# Checks 1 and 2 show that the build finds a race in ztcl code, so a
# clean check 3 has a meaning.

source [file join [file dirname [file dirname [file normalize [info script]]]] lib run.tcl]
set here [file dirname [file dirname [file normalize [info script]]]]
set runs 1
if {[llength $argv] == 2 && [lindex $argv 0] eq "-n"} {
    set runs [lindex $argv 1]
} elseif {[llength $argv]} {
    exit 2
}
cd [file dirname $here]
if {[run::inherit zig build -Dtsan=true -Dtarget=x86_64-linux-gnu --prefix zig-out/tsan] != 0} {exit 1}
if {[run::inherit zig build -Dtsan=true -Dtsan-plant=true -Dtarget=x86_64-linux-gnu --prefix zig-out/tsan-plant] != 0} {exit 1}
set bad 0
set flags {--allow thread,event,package,clock}
set ::env(TSAN_OPTIONS) halt_on_error=0
lassign [run::capture timeout 300 zig-out/tsan-plant/bin/ztcl {*}$flags tools/tsan/plant.tcl] - out
if {[regexp -line {^    #0 tsv.opIncr} $out]} {puts "plant: reported"} else {puts "plant: no report"; set bad 1}
lassign [run::capture timeout 300 zig-out/tsan/bin/ztcl {*}$flags tools/tsan/stop.tcl] - out
if {[string first thread.stopWorker $out] >= 0} {puts "stop: reported"} else {puts "stop: no report"; set bad 1}
set ::env(TSAN_OPTIONS) "suppressions=[file join $here tsan tsan.supp] halt_on_error=0 exitcode=66"
if {[run::inherit [file join [pwd] zig-out bin ztcl] --allow file,channels,exec,env --tclsh tools/suite/thread-tests.tcl -n $runs -r zig-out/tsan/bin/ztcl] != 0} {set bad 1}
exit $bad
