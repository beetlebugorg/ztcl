# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Runs test.tcl with zig-out/bin/ztcl, which `zig build` signs ad hoc
# with the virtualization entitlement, in GUESTDIR (Image and
# agent.cpio, from the vm-guest artifact and pack.tcl).
#
#   zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/vm-guest/run-test.tcl GUESTDIR

set here [file dirname [file normalize [info script]]]
source $here/../lib/run.tcl
source $here/../lib/vmg.tcl
if {[llength $argv] != 1} {vmg::die "usage: run-test.tcl GUESTDIR" 2}
set dir [file normalize [lindex $argv 0]]
set bin $dir/ztcl-vm
vmg::must cp [file normalize $here/../../zig-out/bin/ztcl] $bin
cd $dir
exit [run::inherit $bin --root . --allow vm,file,channels,clock,event,socket $here/test.tcl]
