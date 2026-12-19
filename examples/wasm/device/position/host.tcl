# Runs the module of this example with the family `location`, and prints
# what it logs. LANG is rust (the default), c, zig, or go: the module of
# the build of that language (the top of each source has its command).
# ztcl --allow package,file,channels,event,location --fake-device host.tcl ?LANG?
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
package require ztcl::wasm::host
set here [file dirname [info script]]
set lang [expr {[llength $argv] ? [lindex $argv 0] : "rust"}]
set file [expr {$lang eq "rust" ? [file join $here target wasm32-unknown-unknown release device_position.wasm] : [file join $here $lang.wasm]}]
set f [open $file rb]
set m [ztcl::wasm new [read $f]]
close $f
proc log {ptr len} { puts [ztcl::wasm memory $::w string $ptr $len] }
# The modules of C and Go use WASI for their runtime, with no folder.
set wasi [expr {$lang in {c go} ? {-wasi {}} : {}}]
set w [ztcl::wasm::host instantiate $m -grant {location {}} -imports {tk {log log}} {*}$wasi]
ztcl::wasm call $w app_init
# The fake host answers at once: the events wait in the event loop.
after 200 {set done 1}
vwait done
ztcl::wasm::host delete $w
