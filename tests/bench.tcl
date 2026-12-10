# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Checks `ztcl bench` on a proc that makes garbage on each call: the
# collector must run during the loop of one run, or the memory limit
# stops the run (ztcl#1914).
#
#   zig-out/bin/ztcl --allow file,channels,exec --tclsh tests/bench.tcl [ztcl]
#
# The default program is zig-out/bin/ztcl.

source [file join [file dirname [file normalize [info script]]] .. tools lib run.tcl]
set top [file dirname [file dirname [file normalize [info script]]]]
set ztcl [file normalize [expr {[llength $argv] ? [lindex $argv 0] : [file join $top zig-out bin ztcl]}]]
set tmp [run::tmpdir ztcl-bench]
cd $tmp
set f [open x_bench.tcl w]
# About 1 KB of garbage on each call: 300,000 calls are more than the
# memory limit of 256 MiB when nothing is collected.
puts $f {proc benchGarbage {} { string repeat x 1000 }}
close $f
set fail 0
if {[catch {exec $ztcl bench --mem 268435456 -run benchGarbage -time 2s 2>@1} out]} {
    puts "FAIL: bench of a proc that makes garbage: $out"
    set fail 1
} elseif {![regexp {^benchGarbage +(\d+) } $out -> n] || $n < 300000} {
    puts "FAIL: bench of a proc that makes garbage: too few calls to check: $out"
    set fail 1
} else {
    puts "ok: bench of a proc that makes garbage: $n calls"
}
cd /
file delete -force $tmp
exit $fail
