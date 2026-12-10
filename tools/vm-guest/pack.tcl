# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Makes the initramfs files of the spike guest from out/busybox, the
# agent, and init, on any host with Zig, cpio, and gzip. TARGET is the
# Zig target of the agent (aarch64-linux-musl, or x86_64-linux-musl for
# KVM):
#
#   TARGET=x86_64-linux-musl tclsh tools/vm-guest/pack.tcl
#
#   out/initramfs.cpio.gz  BusyBox, init (a shell script), and the agent
#   out/agent.cpio         the agent as /sbin/agent (the first process,
#                          with rdinit=/sbin/agent) and BusyBox as
#                          /bin/busybox, uncompressed
#   out/agent.cpio.gz      the same, with gzip

set here [file dirname [file normalize [info script]]]
source $here/../lib/run.tcl
source $here/../lib/vmg.tcl
set out [file normalize [vmg::env OUT $here/out]]
set root [exec mktemp -d]
foreach d {bin sbin dev mnt/share run etc} {file mkdir $root/$d}
# The agent writes the name server of -net nat in /run, a tmpfs.
exec ln -s /run/resolv.conf $root/etc/resolv.conf
vmg::must zig build-exe -target [vmg::env TARGET aarch64-linux-musl] -OReleaseSmall -fstrip $here/agent.zig -femit-bin=$root/sbin/agent
file delete -force $root/sbin/agent.o
exec cp $out/busybox $root/bin/busybox
file attributes $root/bin/busybox -permissions 0755
vmg::cpio $root $out/agent.cpio
exec gzip -9 < $out/agent.cpio > $out/agent.cpio.gz
exec cp $here/init $root/init
vmg::cpio $root $out/initramfs.cpio.gz 1
file delete -force $root
vmg::must ls -l {*}[lsort [glob $out/*.cpio*]]
