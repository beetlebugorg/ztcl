# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Runs `wasm-tools validate` on each module that the tests wrote to
# zig-out/wasm-out/. Run `zig build test` first.
#
#   zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/wasm/wasm-validate.tcl

set dir zig-out/wasm-out
set files [lsort [glob -nocomplain -directory $dir *.wasm]]
if {[llength $files] == 0} {
    puts stderr "no modules in $dir; run zig build test first"
    exit 1
}
foreach f $files {
    if {[catch {exec wasm-tools validate --features all $f 2>@stderr} out]} {
        puts [regsub {\n?child process exited abnormally$} $out ""]
        exit 1
    }
    if {$out ne ""} {puts $out}
}
puts "valid: [llength $files] modules"
