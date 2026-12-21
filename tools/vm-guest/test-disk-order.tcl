# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Boots the guest of each architecture of a release folder in QEMU (TCG,
# no KVM) twice: with the root disk first, and with the tools disk first.
# The names /dev/vda and /dev/vdb follow the order of the disks, and a
# guest of Virtualization.framework probes them in parallel, so an image
# must find its disks by PARTUUID in each order (ztcl#2574). arm64 boots
# on virtio-pci with the parallel probe that ztcl gives on macOS.
#
#   tclsh tools/vm-guest/test-disk-order.tcl REL
#
# REL has the files of a release (manifest.json, ARCH-root.img, ...).
# Needs qemu-system-x86_64 and qemu-system-aarch64.

set here [file dirname [file normalize [info script]]]
source $here/../lib/run.tcl
source $here/../lib/vmg.tcl
if {[llength $argv] != 1} {vmg::die "usage: test-disk-order.tcl REL" 2}
set rel [file normalize [lindex $argv 0]]
set manifest [run::read $rel/manifest.json]

# The command line of ARCH in the manifest.
proc cmdline {manifest arch} {
    if {![regexp -indices "\"$arch\"\\s*:" $manifest at]
        || ![regexp -start [lindex $at 0] {"cmdline"\s*:\s*"((?:[^"\\]|\\.)*)"} $manifest -> c]} {
        vmg::die "test-disk-order: no command line of $arch"
    }
    string map [list \\\" \" \\\\ \\] $c
}

set fail 0
foreach arch {x86_64 arm64} {
    # With no "quiet", the console shows the start of init.
    set cmdline [string map {" quiet" ""} [cmdline $manifest $arch]]
    foreach order {{root tools} {tools root}} {
        set con [file join [exec mktemp -d] console.txt]
        set drives {}
        foreach d $order {
            set dev [expr {$arch eq "arm64" ? "virtio-blk-pci" : "virtio-blk-device"}]
            lappend drives -drive id=$d,file=$rel/$arch-$d.img,format=raw,if=none,readonly=on -device $dev,drive=$d
        }
        if {$arch eq "x86_64"} {
            set q [list qemu-system-x86_64 -M microvm,acpi=off,rtc=on -serial file:$con -kernel $rel/x86_64-bzImage \
                -append "console=ttyS0 $cmdline"]
        } else {
            set q [list qemu-system-aarch64 -M virt -cpu cortex-a57 -smp 4 -chardev file,id=c,path=$con \
                -device virtio-serial-pci -device virtconsole,chardev=c -kernel $rel/arm64-Image \
                -append "console=hvc0 driver_async_probe=virtio-pci $cmdline"]
        }
        # The guest runs its agent and waits for the host: the boot ends
        # at the timeout, and the console tells whether the root came up.
        catch {exec timeout 60 {*}$q -m 512 -nodefaults -no-user-config -display none {*}$drives 2>@1}
        set text [run::read $con]
        file delete -force [file dirname $con]
        set ok [expr {[string match "*Run /sbin/agent as init process*" $text] && ![string match "*verity*too small*" $text]}]
        puts "$arch [join $order {, }] first: [expr {$ok ? "ok" : "FAILED"}]"
        if {!$ok} {
            incr fail
            puts [join [lrange [split $text \n] end-20 end] \n]
        }
    }
}
if {$fail} {vmg::die "test-disk-order: $fail boots failed"}
