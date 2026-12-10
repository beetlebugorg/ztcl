# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The differential fuzzer of procs compiled to wasm.
#
#   zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/fuzz/wasm-aot-fuzz.tcl [-s SEED] [-n COUNT] [-k SWEEP] [-g GC_STRESS]
#
# Writes COUNT programs of the generator of tools/fuzz/jit-fuzz.zig, from
# seed SEED, and runs them with tests/web/wasm-aot.mjs: each program runs in
# the interpreter of ztcl-aot.wasm and on a module with each of its
# procs compiled, with SWEEP more compute limits. The result, the output,
# the error, and the steps used must be equal. A difference prints the
# file, and the program stays in zig-out/wasm-aot-fuzz.

set seed 1
set count 200
set sweep 4
set gc {}
foreach {o v} $argv {
    switch -- $o {
        -s {set seed $v}
        -n {set count $v}
        -k {set sweep $v}
        -g {set gc [list --gc-stress $v]}
        default {exit 2}
    }
}
if {[llength $argv] % 2} {exit 2}
cd [file dirname [file dirname [file dirname [file normalize [info script]]]]]
set dir zig-out/wasm-aot-fuzz
file delete -force $dir
file mkdir $dir
if {[catch {exec zig build jit-fuzz -- --write $dir --seed $seed --count $count >@stdout 2>@stderr}]} {exit 1}
# Each program in its own call, so the list of files stays short.
set bad 0
foreach f [lsort [glob -nocomplain -directory $dir prog-*.tcl]] {
    if {[catch {exec node tests/web/wasm-aot.mjs --quiet --sweep $sweep {*}$gc $f 2>@1} out]} {
        incr bad
        puts [string trimright $out \n]
    }
}
puts "$count programs from seed $seed, $bad differ"
exit [expr {$bad != 0}]
