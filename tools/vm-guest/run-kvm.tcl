# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Runs test-kvm.tcl with zig-out/bin/ztcl in GUESTDIR (bzImage, vmlinux,
# and agent.cpio, from the vm-guest-x86_64 artifact and
# `TARGET=x86_64-linux-musl tclsh tools/vm-guest/pack.tcl`).
#
#   KERNEL=vmlinux zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/vm-guest/run-kvm.tcl GUESTDIR
#
# KERNEL=vmlinux boots the ELF kernel instead of the bzImage. Without
# access to /dev/kvm and /dev/vhost-vsock, it exits 0 with the reason.
# It runs in ztcl and in tclsh 8.6.

set here [file dirname [file normalize [info script]]]
source $here/../lib/run.tcl
source $here/../lib/vmg.tcl
if {[llength $argv] != 1} {vmg::die "usage: run-kvm.tcl GUESTDIR" 2}
set dir [file normalize [lindex $argv 0]]
foreach dev {/dev/kvm /dev/vhost-vsock} {
    if {![file readable $dev] || ![file writable $dev]} {
        puts "skip: no read and write access to $dev"
        exit 0
    }
}
set ztcl [file normalize $here/../../zig-out/bin/ztcl]
set kernel [vmg::env KERNEL bzImage]
cd $dir
# The `ztcl` program gives a script no environment, so the name of the kernel
# goes in a file.
vmg::write kernel.name $kernel
vmg::must $ztcl --root . --allow vm,file,channels,clock,event,socket,thread $here/test-kvm.tcl
# exec -vm and open "|-vm ..." (ztcl#577).
vmg::must $ztcl --root . --allow vm,file,channels,clock,event,exec $here/test-kvm-exec.tcl
# The kernel features of process isolation (ztcl#1315).
vmg::must $ztcl --root . --allow vm,file,channels,clock,event,exec $here/test-kvm-isolation.tcl
# thread::create -isolation process in the guest (ztcl#1315), with the
# `ztcl` program of the host as the guest program. The test copies it into
# the RAM of a guest of 512 MB, and a Debug build with its debug info is
# about 320 MB: the copy has no symbols (about 58 MB).
if {[catch {exec strip -o guest-ztcl $ztcl}]} { file copy -force $ztcl guest-ztcl }
vmg::must timeout 180 $ztcl --root . --allow vm,file,channels,clock,event,exec $here/test-kvm-isoproc.tcl
# ztcl::pty spawn -isolation vm: a program on a PTY of the guest.
vmg::must $ztcl --root . --allow vm,file,channels,clock,event,exec $here/test-kvm-pty.tcl
# thread::create -isolation vm (ztcl#613): the guest of the `ztcl` program, from
# iso.cpio of pack-iso.tcl, with the kernel of the other tests.
set ::env(OUT) $dir
if {[catch {exec $ztcl --allow file,channels,exec,env --tclsh $here/pack-iso.tcl > /dev/null 2>@stderr} - opts]} {exit [run::status $opts]}
set ::env(ZTCL_VM_ISO_KERNEL) $dir/$kernel
set ::env(ZTCL_VM_ISO_INITRD) $dir/iso.cpio
# The whole console of each guest goes to stderr, so a guest that
# fails shows its panic in the log of the run, not only its last bytes.
set ::env(ZTCL_VM_ISO_DEBUG) 1
vmg::must timeout 120 $ztcl --allow vm,thread,clock,event $here/test-kvm-iso.tcl
# The snapshots, restores, and clones (ztcl#468).
exit [run::inherit $ztcl --root . --allow vm,file,channels,clock,event $here/test-kvm-snapshot.tcl]
