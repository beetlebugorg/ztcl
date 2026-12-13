# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The test of `thread::create -isolation process` in a guest of ztcl::vm
# (ztcl#1315). The guest runs as root, with no systemd: the isolation
# turns on the controllers of the root cgroup, makes the group ztcl-iso,
# and writes the id maps of a new user namespace. run-kvm.tcl runs it in
# GUESTDIR, with the root folder there, and copies the `ztcl` program of
# the host there as guest-ztcl (a static Linux program of the same
# machine).
proc check {what got want} {
    if {$got ne $want} { error "$what: got \"$got\", want \"$want\"" }
    puts "ok: $what"
}
set kernel bzImage
if {[file exists kernel.name]} {
    set f [open kernel.name]; set kernel [read $f]; close $f
}
set vm [ztcl::vm create -kernel $kernel -initrd agent.cpio -cmdline "rdinit=/sbin/agent quiet" -memory 512]
ztcl::vm start $vm
set bb /bin/busybox

# The root of the guest has mode 0755 and is owned by root: else root of
# a new user namespace cannot pass through it (vmg::cpio).
check "the mode and owner of /" [exec -vm $vm $bb stat -c "%a %u" /] "755 0"

exec -vm $vm $bb sh -c {/bin/busybox cat > /tmp/ztcl && /bin/busybox chmod 755 /tmp/ztcl} < guest-ztcl
set script {
    if {[catch {thread::create -isolation process {proc sq x {expr {$x * $x}}; thread::wait}} t]} {
        puts "error: $t ($::errorCode)"
        exit
    }
    puts [thread::send $t {sq 7}]
    thread::release $t
}
exec -vm $vm $bb sh -c {/bin/busybox cat > /tmp/iso.tcl} << $script
catch {exec -vm $vm /tmp/ztcl --allow thread /tmp/iso.tcl 2>@1} out
check "a call of the isolated thread" [string trim $out] 49
check "the group ztcl-iso" [exec -vm $vm $bb sh -c {/bin/busybox test -d /sys/fs/cgroup/ztcl-iso && echo yes}] yes

ztcl::vm stop $vm -force
ztcl::vm delete $vm
