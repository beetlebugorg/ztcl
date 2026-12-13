# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The test of the kernel features of process isolation in a guest of
# ztcl::vm (ztcl#1315): `thread::create -isolation process`
# (src/isolate_linux.zig) needs cgroup v2 with the memory, pids, and cpu
# controllers, a child cgroup with limits, and Landlock. run-kvm.tcl runs
# it in GUESTDIR, with the root folder there.
proc check {what got want} {
    if {$got ne $want} { error "$what: got \"$got\", want \"$want\"" }
    puts "ok: $what"
}
set kernel bzImage
if {[file exists kernel.name]} {
    set f [open kernel.name]; set kernel [read $f]; close $f
}
set vm [ztcl::vm create -kernel $kernel -initrd agent.cpio -cmdline "rdinit=/sbin/agent quiet" -memory 64]
ztcl::vm start $vm
set bb /bin/busybox

# The agent mounts cgroup2 at /sys/fs/cgroup.
set have [exec -vm $vm $bb cat /sys/fs/cgroup/cgroup.controllers]
foreach c {cpu memory pids} {
    check "cgroup v2 has the controller $c" [expr {$c in $have}] 1
}
# A child cgroup takes the limits that the isolation writes.
exec -vm $vm $bb sh -c {echo "+memory +pids +cpu" > /sys/fs/cgroup/cgroup.subtree_control}
exec -vm $vm $bb mkdir /sys/fs/cgroup/iso
exec -vm $vm $bb sh -c {echo 33554432 > /sys/fs/cgroup/iso/memory.max; echo 16 > /sys/fs/cgroup/iso/pids.max; echo "50000 100000" > /sys/fs/cgroup/iso/cpu.max}
check "memory.max of a child cgroup" [exec -vm $vm $bb cat /sys/fs/cgroup/iso/memory.max] 33554432
check "pids.max of a child cgroup" [exec -vm $vm $bb cat /sys/fs/cgroup/iso/pids.max] 16
check "cgroup.kill exists" [exec -vm $vm $bb sh -c {test -e /sys/fs/cgroup/iso/cgroup.kill && echo yes}] yes
# The agent mounts securityfs; Landlock is in the list of the modules.
check "Landlock is on" [expr {"landlock" in [split [exec -vm $vm $bb cat /sys/kernel/security/lsm] ,]}] 1

ztcl::vm stop $vm -force
ztcl::vm delete $vm
