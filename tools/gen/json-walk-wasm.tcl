# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Makes src/json/walk_wasm.zig from src/json/walk.zig: the same file
# without the `align(hot_align)` of each function. Run it after each
# change to walk.zig. A unit test in src/json/tests.zig checks the copy.
#
#   zig-out/bin/ztcl --allow file,channels --tclsh tools/gen/json-walk-wasm.tcl

set root [file dirname [file dirname [file dirname [file normalize [info script]]]]]
set f [open [file join $root src json walk.zig] rb]
set text [read $f]
close $f
set f [open [file join $root src json walk_wasm.zig] wb]
puts -nonewline $f [string map {" align(hot_align)" ""} $text]
close $f
