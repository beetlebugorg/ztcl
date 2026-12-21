# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Makes the signed-image files of one architecture (ARCH arm64 or
# x86_64) from out/ of build.tcl, on Linux with Zig, squashfs-tools, and
# cryptsetup (veritysetup):
#
#   ARCH=arm64 tclsh tools/vm-guest/image.tcl
#
#   out/root.img     a GPT disk with one partition: a squashfs root
#                    (BusyBox with the links of its applets, the time
#                    zone data, and the agent) with its dm-verity hash
#                    tree after the data
#   out/ztcl-agent   the agent, a static program with no libc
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
# The links of the applets of BusyBox (/bin/sh, ls, cat, ...): the root is
# read-only, so the guest cannot make them at boot. Each job runs on its
# own architecture, so the static BusyBox runs here and lists them. A link
# points at /bin/busybox of the guest, so `file lstat` checks it here.
proc present {p} {expr {![catch {file lstat $p st}]}}
foreach p [split [exec $out/busybox --list-full] \n] {
    if {$p eq "" || [present $root/$p]} continue
    file mkdir [file dirname $root/$p]
    exec ln -s /bin/busybox $root/$p
}
if {![present $root/bin/sh]} {vmg::die "no /bin/sh link of BusyBox"}
# The time zone data of tools-disk.tcl, for `clock format -timezone`.
if {[file isdirectory $out/zoneinfo]} {
    file mkdir $root/usr/share
    exec cp -a $out/zoneinfo $root/usr/share/zoneinfo
}
file attributes $root/sbin/agent -permissions 0755
# The same file is an asset of the release, for a root disk of a project
# (ztcl#2341).
exec cp $root/sbin/agent $out/ztcl-agent
file delete -force $out/root.img
vmg::must mksquashfs $root $out/root.img -noappend -all-root -no-xattrs -comp gzip \
    -mkfs-time 0 -all-time 0 -reproducible -quiet
file delete -force $root
# The data fills whole blocks of 4,096 bytes, and the tree starts after it.
set v [vmg::verity $out/root.img $salt $out/verity.txt]
set blocks [dict get $v blocks]
set data [dict get $v data]
set hash [dict get $v hash]
# The disk is a GPT disk with one partition, at `part` bytes, that holds
# the squashfs and its tree. The guest may probe its disks in parallel,
# so /dev/vda is not always the root: the command line names the
# partition by its PARTUUID, which comes from the root hash (ztcl#2574).
set uuid [vmg::guid $hash]
file rename -force $out/root.img $out/root.part
set part [vmg::gpt $out/root.part $out/root.img root $uuid [vmg::guid $salt]]
file delete $out/root.part
# The device of dm-verity is the root, read-only: data and tree in the
# partition, the tree from block `blocks` (no superblock).
set table "0 [expr {$blocks * 8}] verity 1 PARTUUID=$uuid PARTUUID=$uuid 4096 4096 $blocks $blocks sha256 $hash $salt"
# With the tools disk of tools-disk.tcl, a second device of dm-verity:
# /dev/dm-1.
set devices "root,,,ro,$table"
set waitfor PARTUUID=$uuid
set tools ""
if {[file isfile $out/tools.img]} {
    append devices ";tools,,,ro,[string trimright [run::read $out/tools-table.txt] \n]"
    append waitfor ,[string trimright [run::read $out/tools-device.txt] \n]
    set tools ",[string trimright [run::read $out/tools.json] \n]"
}
set cmdline "init=/sbin/agent root=/dev/dm-0 rootfstype=squashfs ro dm-mod.waitfor=$waitfor dm-mod.create=\"$devices\" quiet"
proc esc {s} {string map [list \\ \\\\ \" \\\"] $s}
set size [file size $out/root.img]
vmg::write $out/$arch.json "\{\"kernel\":\{\"file\":\"$arch-$kernel\",\"sha256\":\"[vmg::sum $out/$kernel]\"\},\"agent\":\{\"file\":\"$arch-ztcl-agent\",\"sha256\":\"[vmg::sum $out/ztcl-agent]\"\},\"cmdline\":\"[esc $cmdline]\",\"disks\":\[\{\"name\":\"root\",\"file\":\"$arch-root.img\",\"sha256\":\"[vmg::sum $out/root.img]\",\"size\":$size,\"partition_offset\":$part,\"read_only\":true,\"verity\":\{\"root_hash\":\"$hash\",\"salt\":\"$salt\",\"data_block\":4096,\"hash_block\":4096,\"hash_offset\":$data\}\}$tools\]\}\n"
puts "$arch: kernel [vmg::sum $out/$kernel]"
puts "$arch: root.img [vmg::sum $out/root.img]"
puts "$arch: verity root hash $hash"
