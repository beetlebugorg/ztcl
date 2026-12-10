# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Joins the entries of image.tcl into a manifest (docs/dev/vm-image.md):
#
#   tclsh tools/vm-guest/manifest.tcl NAME VERSION COUNTER MIN_ZTCL ARM64.json X86_64.json > manifest.json
#
# NAME ends in -test for a manifest that the test key signs.

set here [file dirname [file normalize [info script]]]
source $here/../lib/run.tcl
source $here/../lib/vmg.tcl
if {[llength $argv] != 6} {vmg::die "usage: manifest.tcl name version counter min_ztcl arm64.json x86_64.json" 2}
lassign $argv name version counter min arm x86
puts "\{\"format\":1,\"name\":\"$name\",\"version\":\"$version\",\"counter\":$counter,\"min_ztcl\":\"$min\",\"archs\":\{\"arm64\":[string trimright [run::read $arm] \n],\"x86_64\":[string trimright [run::read $x86] \n]\}\}"
