# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The boot test of `ztcl::vm create -image` on KVM: RELDIR is a test
# release (the artifact vm-image-test, or fetch-test-image.tcl), and
# zig-out/bin/ztcl (or ZTCL) is a build with -Dvm-test-key.
#
#   zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/vm-guest/run-kvm-image.tcl RELDIR
#
# The guest boots its root disk through dm-verity. Then a change of one
# byte of the root disk in the store gives a guest with no agent. Without
# access to /dev/kvm and /dev/vhost-vsock, it exits 0 with the reason.

set here [file dirname [file normalize [info script]]]
source $here/../lib/run.tcl
source $here/../lib/vmg.tcl
if {[llength $argv] != 1} {vmg::die "usage: run-kvm-image.tcl RELDIR" 2}
set rel [file normalize [lindex $argv 0]]
foreach dev {/dev/kvm /dev/vhost-vsock} {
    if {![file readable $dev] || ![file writable $dev]} {
        puts "skip: no read and write access to $dev"
        exit 0
    }
}
set work [exec mktemp -d]
proc finish {code} {
    global work
    catch {exec chmod -R u+w $work}
    file delete -force $work
    exit $code
}
exec cp -r $rel $work/rel
set ztcl [file normalize [vmg::env ZTCL $here/../../zig-out/bin/ztcl]]
set ::env(ZTCL_VM_IMAGES) $work/store
cd $work
vmg::write mode good
set caps vm,file,channels,clock
set rc [run::inherit $ztcl --root . --allow $caps $here/test-kvm-image.tcl]
if {$rc} {finish $rc}
# One byte of the root disk in the store changes, after the install
# checked its SHA-256: dm-verity in the guest refuses the block. The
# byte is the first one of the partition (vmg::gpt puts it at LBA 40):
# byte 0 is the protective MBR of the GPT disk, which no guest reads.
set obj $work/store/objects/[vmg::sum rel/x86_64-root.img]
exec chmod u+w $obj
set f [open $obj r+b]
seek $f [expr {40 * 512}]
puts -nonewline $f \xff
close $f
vmg::write mode bad
finish [run::inherit $ztcl --root . --allow $caps $here/test-kvm-image.tcl]
