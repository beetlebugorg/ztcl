# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Makes iso.cpio, the initramfs of the guest of `thread::create -isolation
# vm` (ztcl#468): the `ztcl` program as /sbin/ztcl, the first process of the
# guest, and an empty /dev.
#
#   zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/vm-guest/pack-iso.tcl
#
# RUNNER is a static `ztcl` program for the guest (default zig-out/bin/ztcl
# of an x86-64 Linux build), and OUT the folder of iso.cpio. The `ztcl` program
# of the host then gets the guest with
#   ZTCL_VM_ISO_KERNEL=bzImage ZTCL_VM_ISO_INITRD=OUT/iso.cpio

set here [file dirname [file normalize [info script]]]
source $here/../lib/run.tcl
source $here/../lib/vmg.tcl
set out [file normalize [vmg::env OUT $here/out]]
set runner [file normalize [vmg::env RUNNER $here/../../zig-out/bin/ztcl]]
set root [exec mktemp -d]
file mkdir $root/sbin $root/dev $out
if {[catch {exec objcopy --strip-all $runner $root/sbin/ztcl 2>/dev/null}]} {
    exec cp $runner $root/sbin/ztcl
}
file attributes $root/sbin/ztcl -permissions 0755
vmg::cpio $root $out/iso.cpio
file delete -force $root
vmg::must ls -l $out/iso.cpio
