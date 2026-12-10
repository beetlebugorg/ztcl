# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Runs the thread tests with each thread in the ztcl unikernel
# (thread::create -isolation vm, ztcl#471): the files that need no
# channels, sockets, or processes. Build first with `zig build` and
# `zig build unikernel`. It skips with the reason when the host has no
# access to /dev/kvm or /dev/vhost-vsock.
#
#   zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/suite/unikernel-test.tcl

set here [file dirname [file dirname [file normalize [info script]]]]
foreach d {/dev/kvm /dev/vhost-vsock} {
    if {![file readable $d] || ![file writable $d]} {
        puts "skip: no read and write access to $d"
        exit 0
    }
}
if {![file executable [file join $here .. zig-out bin ztcl-unikernel]]} {
    puts stderr "no zig-out/bin/ztcl-unikernel: run zig build unikernel"
    exit 1
}
# The tests are written for the count of the level interp: tsv.tcl runs 8
# threads at one time. With the prelude each one is at the level vm, whose
# default count is 4, so the run gives that level 8, the shared count of
# all levels before ztcl#1274 (ztcl#1290).
set rc [catch {
    exec [file join $here .. zig-out bin ztcl] --allow file,channels,exec,env --tclsh [file join $here suite thread-tests.tcl] \
        -x "--allow vm --threads-vm 8" -p prelude/vm.tcl commands.tcl steps.tcl sync.tcl tsv.tcl owned.tcl tpool.tcl >@stdout 2>@stderr
} - opts]
exit [expr {$rc ? [lindex [dict get $opts -errorcode] 2] : 0}]
