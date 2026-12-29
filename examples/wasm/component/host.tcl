# The host of the component example: it checks the component against
# plugin.wit, gives it the function `log`, and calls `look` three times.
#   ztcl --allow file,channels --tclsh host.tcl FILE
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

package require ztcl::wasm

set f [open [lindex $argv 0] rb]
set bytes [read $f]
close $f
set f [open [file join [file dirname [info script]] plugin.wit]]
set wit [read $f]
close $f

set c [ztcl::wasm component $bytes -wit $wit -world plugin]
set w [ztcl::wasm instantiate $c -imports {log puts} -limit 1000000]
puts [ztcl::wasm call $w look now {{name kitchen value 20.5} {name porch value -3}}]
puts [ztcl::wasm call $w look now {}]
puts [ztcl::wasm call $w look "" {}]
