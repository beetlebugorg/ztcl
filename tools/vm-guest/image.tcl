# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Makes the signed-image files of one architecture (ARCH arm64 or
# x86_64) from out/ of build.tcl, on Linux with Zig, squashfs-tools, and
# cryptsetup (veritysetup):
#
#   ARCH=arm64 tclsh tools/vm-guest/image.tcl
#
#   out/root.img     a squashfs root (BusyBox and the agent) with its
#                    dm-verity hash tree after the data
#   out/ARCH.json    the entry of the architecture for manifest.tcl: the
#                    kernel, the disk, its verity parameters, and the
#                    command line, with the SHA-256 of each file
#
# The same inputs give the same bytes: fixed times, owners, and salt.
# The names of the files of a release are flat (ARCH-Image,
# ARCH-root.img), as the assets of a GitHub release are.

set here [file dirname [file normalize [info script]]]
source $here/../lib/run.tcl
source $here/../lib/vmg.tcl
set out [file normalize [vmg::env OUT $here/out]]
set arch [vmg::env ARCH arm64]
switch -- $arch {
    arm64 {set zt aarch64; set kernel Image}
    x86_64 {set zt x86_64; set kernel bzImage}
    default {vmg::die "ARCH must be arm64 or x86_64" 2}
}
# A fixed salt: the salt only keeps one tree from matching another, and a
# fixed one keeps the build reproducible.
set salt [vmg::sumText "ztcl-guest-$arch"]
set root [exec mktemp -d]
foreach d {bin sbin dev proc sys tmp mnt run etc} {file mkdir $root/$d}
# The root is read-only: the agent writes the name server of -net nat in
# /run, a tmpfs, and /etc/resolv.conf points there.
exec ln -s /run/resolv.conf $root/etc/resolv.conf
vmg::must zig build-exe -target $zt-linux-musl -OReleaseSmall -fstrip $here/agent.zig -femit-bin=$root/sbin/agent
file delete -force $root/sbin/agent.o
exec cp $out/busybox $root/bin/busybox
file attributes $root/bin/busybox -permissions 0755
file attributes $root/sbin/agent -permissions 0755
file delete -force $out/root.img
vmg::must mksquashfs $root $out/root.img -noappend -all-root -no-xattrs -comp gzip \
    -mkfs-time 0 -all-time 0 -reproducible -quiet
file delete -force $root
# The data fills whole blocks of 4,096 bytes, and the tree starts after it.
set v [vmg::verity $out/root.img $salt $out/verity.txt]
set blocks [dict get $v blocks]
set data [dict get $v data]
set hash [dict get $v hash]
# The device of dm-verity is the root, read-only: data and tree on
# /dev/vda, the tree from block `blocks` (no superblock).
set table "0 [expr {$blocks * 8}] verity 1 /dev/vda /dev/vda 4096 4096 $blocks $blocks sha256 $hash $salt"
# With the tools disk of tools-disk.tcl, a second device of dm-verity:
# /dev/dm-1 on /dev/vdb.
set devices "root,,,ro,$table"
set waitfor /dev/vda
set tools ""
if {[file isfile $out/tools.img]} {
    append devices ";tools,,,ro,[string trimright [run::read $out/tools-table.txt] \n]"
    set waitfor /dev/vda,/dev/vdb
    set tools ",[string trimright [run::read $out/tools.json] \n]"
}
set cmdline "init=/sbin/agent root=/dev/dm-0 rootfstype=squashfs ro dm-mod.waitfor=$waitfor dm-mod.create=\"$devices\" quiet"
proc esc {s} {string map [list \\ \\\\ \" \\\"] $s}
set size [file size $out/root.img]
vmg::write $out/$arch.json "\{\"kernel\":\{\"file\":\"$arch-$kernel\",\"sha256\":\"[vmg::sum $out/$kernel]\"\},\"cmdline\":\"[esc $cmdline]\",\"disks\":\[\{\"name\":\"root\",\"file\":\"$arch-root.img\",\"sha256\":\"[vmg::sum $out/root.img]\",\"size\":$size,\"read_only\":true,\"verity\":\{\"root_hash\":\"$hash\",\"salt\":\"$salt\",\"data_block\":4096,\"hash_block\":4096,\"hash_offset\":$data\}\}$tools\]\}\n"
puts "$arch: kernel [vmg::sum $out/$kernel]"
puts "$arch: root.img [vmg::sum $out/root.img]"
puts "$arch: verity root hash $hash"
