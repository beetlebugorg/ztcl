# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Compiles each fixed point proc of tests/point/ to a module with SIMD
# and to a scalar module, and compares each module with Program.run and
# point.runSlow (tests/web/point-wasm-diff.mjs).
#
#   zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/jit/point-wasm-diff.tcl [--wasmtime]
#
# With --wasmtime, each module also runs in wasmtime: `run` through
# `wasmtime run --invoke` on the fixed input in memory (the zero bytes
# of a new instance) for 3000 points, and the script checks that the
# result is the step count of the custom section ztcl.point.
#
# Run it under the memory cap of AGENTS.md.

set wasmtime [expr {[lindex $argv 0] eq "--wasmtime"}]
cd [file dirname [file dirname [file dirname [file normalize [info script]]]]]
proc run {args} {exec {*}$args >@stdout 2>@stderr}
run zig build
run zig build point-rt
file mkdir zig-out/point-wasm
set status 0
set js {const m = new WebAssembly.Module(require("fs").readFileSync(process.argv[1])); const j = JSON.parse(new TextDecoder().decode(WebAssembly.Module.customSections(m, "ztcl.point")[0])); console.log(j.setup_steps + Math.ceil(3000 / j.block) * j.block_steps)}
set haveTools [expr {![catch {exec which wasm-tools}]}]
foreach f [lsort [glob tests/point/*.tcl]] {
    set base [file rootname [file tail $f]]
    set h [open $f]
    set text [read $h]
    close $h
    set proc ""
    foreach line [split $text \n] {
        if {[regexp {^point proc ([A-Za-z0-9_]*) } $line - proc]} break
    }
    foreach simd {on off} {
        set out zig-out/point-wasm/$base-$simd.wasm
        run [file normalize zig-out/bin/ztcl] compile $f -proc $proc -o $out -simd $simd
        if {$haveTools} {run wasm-tools validate $out}
        if {[catch {run node tests/web/point-wasm-diff.mjs $f $proc $out}]} {set status 1}
        if {$wasmtime} {
            set want [string trim [exec node -e $js $out]]
            catch {exec wasmtime run --invoke run $out 3000 1 2047 127 1000000 2>/dev/null} got
            set got [lindex [split [string trimright $got \n] \n] end]
            if {$got eq $want} {
                puts "$out: wasmtime: steps $got"
            } else {
                puts stderr "$out: wasmtime: steps $got, expected $want"
                set status 1
            }
        }
    }
}
exit $status
