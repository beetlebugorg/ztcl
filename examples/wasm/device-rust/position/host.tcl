# Runs the module of this crate with the family `location`, and prints
# what it logs. ztcl --allow package,file,channels,event,location --fake-device host.tcl
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
package require ztcl::wasm::host
set here [file dirname [info script]]
set f [open [file join $here target wasm32-unknown-unknown release device_position.wasm] rb]
set m [ztcl::wasm new [read $f]]
close $f
proc log {ptr len} { puts [ztcl::wasm memory $::w string $ptr $len] }
set w [ztcl::wasm::host instantiate $m -grant {location {}} -imports {tk {log log}}]
ztcl::wasm call $w app_init
# The fake host answers at once: the events wait in the event loop.
after 200 {set done 1}
vwait done
ztcl::wasm::host delete $w
