# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Builds the macOS spike of ztcl::vm, signs it ad hoc with the
# virtualization entitlement, and runs it on GUESTDIR.
#
#   zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/vm-guest/spike.tcl [ARGS]
#
# BIN names the program (default out/vm-spike).

set here [file dirname [file normalize [info script]]]
source $here/../lib/run.tcl
source $here/../lib/vmg.tcl
set bin [file normalize [vmg::env BIN $here/out/vm-spike]]
file mkdir [file dirname $bin]
vmg::must zig build-exe -lc --dep vz -Mroot=$here/spike.zig -Mvz=$here/../../src/vz.zig -femit-bin=$bin
vmg::must codesign --force --sign - --entitlements $here/vz.entitlements $bin
exit [run::inherit $bin {*}$argv]
