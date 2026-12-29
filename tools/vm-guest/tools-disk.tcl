# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Makes the tools disk of the guest image and the BusyBox of its root, from
# the Alpine packages of tools.lock (tools-lock.tcl makes it), on Linux with
# curl, GNU tar, squashfs-tools, and cryptsetup (veritysetup):
#
#   ARCH=arm64 tclsh tools/vm-guest/tools-disk.tcl
#
#   out/tools.img      a GPT disk with one partition: a squashfs of the
#                      packages (the musl C library, bash, git, jq, the
#                      root certificates, and their libraries) with its
#                      dm-verity hash tree after the data
#   out/tools.json     its entry for the disks of the manifest
#   out/busybox        BusyBox of the package busybox-static (musl, static)
#   out/zoneinfo/      the time zone data of the package tzdata
#
# The disk has the license files of the packages in /usr/share/licenses
# (from the source of each origin: tools-sources.tcl --licenses, since the
# packages of Alpine have none) and the list of the packages in
# /usr/share/ztcl-tools/PACKAGES. The guest mounts the disk read-only through
# dm-verity at /dev/dm-1; the root hash goes on the command line of the
# kernel (image.tcl). The same lock gives the same bytes.

set here [file dirname [file normalize [info script]]]
source $here/../lib/run.tcl
source $here/../lib/vmg.tcl
set out [file normalize [vmg::env OUT $here/out]]
set arch [vmg::env ARCH arm64]
switch -- $arch {
    arm64 {set a aarch64}
    x86_64 {set a x86_64}
    default {vmg::die "ARCH must be arm64 or x86_64" 2}
}
set branch [vmg::branch $here/tools.lock]
set mirror https://dl-cdn.alpinelinux.org/alpine/$branch/main/$a
set work [exec mktemp -d]
file mkdir $out $work/apk $work/root $work/bb
set lock [split [run::read $here/tools.lock] \n]
# Each package of the architecture, checked against its SHA-256.
foreach line $lock {
    set w [run::words $line]
    if {[lindex $w 0] ni {pkg root} || [lindex $w 1] ne $arch} continue
    lassign $w kind - name ver - - - sum
    set f $work/apk/$name-$ver.apk
    vmg::must curl -fsSL --retry 3 --retry-all-errors -o $f $mirror/$name-$ver.apk
    vmg::check $sum $f
    # An .apk is three gzip streams: the signature, the control files
    # (names that start with a dot), and the data.
    set dest [expr {$kind eq "pkg" ? "$work/root" : "$work/bb"}]
    exec gzip -dc $f | tar -x --ignore-zeros --no-same-owner --exclude=.* -C $dest 2>/dev/null
}
exec cp $work/bb/bin/busybox.static $out/busybox
file attributes $out/busybox -permissions 0755
# The time zone data of the root disk (image.tcl): `clock format
# -timezone :America/New_York` in the guest reads it.
if {![file isfile $work/bb/usr/share/zoneinfo/America/New_York]} {
    vmg::die "the package tzdata has no zoneinfo"
}
file delete -force $out/zoneinfo
exec cp -a $work/bb/usr/share/zoneinfo $out/zoneinfo
set root $work/root
if {![file executable $root/bin/bash] || ![file executable $root/usr/bin/git] || ![file executable $root/usr/bin/jq] || ![file exists $root/lib/ld-musl-$a.so.1]} {
    vmg::die "the tools disk misses bash, git, jq, or musl"
}
# True when a path exists or is a link, as `[ -e ] || [ -L ]` tests.
proc present {p} {
    expr {[file exists $p] || ![catch {file readlink $p}]}
}
# The links of the applets of BusyBox (ls, cat, grep, sed, cut, ...), which
# the install trigger of Alpine makes: the shell tools of a program in the
# guest. Each job runs on its own architecture, so the BusyBox of the disk
# runs here through the loader of musl. A link never replaces a file.
foreach p [split [exec $root/lib/ld-musl-$a.so.1 --library-path $root/lib:$root/usr/lib $root/bin/busybox --list-full] \n] {
    if {$p eq ""} continue
    if {![present $root/$p]} {
        file mkdir [file dirname $root/$p]
        exec ln -s /bin/busybox $root/$p
    }
}
if {![present $root/usr/bin/cut]} {vmg::die "no applet links of BusyBox"}
# The licenses, the list of the packages, and the folders that the guest
# mounts over: a share of the program and of the project, /proc, /dev, and
# tmpfs for /tmp, /root, and /run.
file mkdir $root/usr/share/licenses $root/usr/share/ztcl-tools
vmg::must [info nameofexecutable] $here/tools-sources.tcl --licenses $root/usr/share/licenses $work/sources
file delete -force $work/sources
set text "# The packages of this disk: Alpine $branch, $a. The source of each is
# aports at its commit (main/ORIGIN) and the files of its APKBUILD; the
# release page of the image has them. ztcl is a separate program (BSD-2-Clause).
# NAME VERSION LICENSE ORIGIN APORTS-COMMIT SHA256-OF-THE-PACKAGE\n"
foreach line $lock {
    set w [run::words $line]
    if {[lindex $w 0] eq "pkg" && [lindex $w 1] eq $arch} {
        append text "[join [lrange $w 2 7] { }]\n"
    }
}
vmg::write $root/usr/share/ztcl-tools/PACKAGES $text
foreach d {proc dev tmp root run var/tmp work opt/claude home} {file mkdir $root/$d}
file delete -force $out/tools.img
vmg::must mksquashfs $root $out/tools.img -noappend -all-root -no-xattrs -comp gzip \
    -mkfs-time 0 -all-time 0 -reproducible -quiet
set salt [vmg::sumText "ztcl-tools-$arch"]
set v [vmg::verity $out/tools.img $salt $out/tools-verity.txt]
set blocks [dict get $v blocks]
set data [dict get $v data]
set hash [dict get $v hash]
# The disk is a GPT disk with one partition that holds the squashfs and
# its tree. The command line names the partition by its PARTUUID, which
# comes from the root hash: the order of the disks in the guest can
# change from boot to boot (ztcl#2574).
set uuid [vmg::guid $hash]
file rename -force $out/tools.img $out/tools.part
set part [vmg::gpt $out/tools.part $out/tools.img tools $uuid [vmg::guid $salt]]
file delete $out/tools.part
set sum [vmg::sum $out/tools.img]
vmg::write $out/tools.json "\{\"name\":\"tools\",\"file\":\"$arch-tools.img\",\"sha256\":\"$sum\",\"size\":[file size $out/tools.img],\"partition_offset\":$part,\"read_only\":true,\"verity\":\{\"root_hash\":\"$hash\",\"salt\":\"$salt\",\"data_block\":4096,\"hash_block\":4096,\"hash_offset\":$data\}\}\n"
# The table of dm-verity for the tools disk, and the device that the
# kernel waits for, for image.tcl.
vmg::write $out/tools-table.txt "0 [expr {$blocks * 8}] verity 1 PARTUUID=$uuid PARTUUID=$uuid 4096 4096 $blocks $blocks sha256 $hash $salt\n"
vmg::write $out/tools-device.txt PARTUUID=$uuid\n
file delete -force $work
puts "$arch: tools.img $sum"
puts "$arch: tools verity root hash $hash"
