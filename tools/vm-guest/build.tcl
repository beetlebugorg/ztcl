# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Builds the kernel of the spike guest of ztcl::vm (ztcl#203) on Linux,
# for the architecture of the host:
#
#   tclsh tools/vm-guest/build.tcl
#
#   arm64:  out/Image (an uncompressed kernel, the format of
#           VZLinuxBootLoader)
#   x86-64: out/bzImage (LZ4) and out/vmlinux (the uncompressed ELF),
#           with the options of kernel-x86_64.fragment, for KVM
#
# BusyBox comes from the package busybox-static of Alpine (tools-disk.tcl).
# The tool runs in ztcl (--allow file,channels,exec,env) and in tclsh 8.6.
# KERNEL, WORK, and OUT name the kernel version and two folders.

set here [file dirname [file normalize [info script]]]
source $here/../lib/run.tcl
source $here/../lib/vmg.tcl
# The same sources give the same bytes: no time, user, or host of the
# build in the kernel.
array set ::env {SOURCE_DATE_EPOCH 0 KBUILD_BUILD_USER ztcl KBUILD_BUILD_HOST ztcl KCONFIG_NOTIMESTAMP 1}
set ::env(KBUILD_BUILD_TIMESTAMP) {1970-01-01 00:00:00 UTC}
set kernel [vmg::env KERNEL 6.12.10]
# The SHA-256 of each archive, from the first build.
set kernelSha 4a516e5ed748537a73cb42ec47fbbeb6df8b1298e8892c29c0e91de79095b297
set work [file normalize [vmg::env WORK $here/work]]
set out [file normalize [vmg::env OUT $here/out]]
file mkdir $work $out
cd $work

vmg::must curl -fsSLO --retry 5 --retry-all-errors --retry-delay 5 https://cdn.kernel.org/pub/linux/kernel/v6.x/linux-$kernel.tar.xz
vmg::check $kernelSha linux-$kernel.tar.xz
vmg::must tar xf linux-$kernel.tar.xz

cd linux-$kernel
vmg::must make tinyconfig
set arch [exec uname -m]
set frags [list $here/kernel.fragment]
if {$arch eq "x86_64"} {lappend frags $here/kernel-x86_64.fragment}
vmg::must [pwd]/scripts/kconfig/merge_config.sh -m .config {*}$frags
vmg::must make olddefconfig
# The options of the fragment that the merge dropped, for the log.
set config [split [run::read .config] \n]
foreach f $frags {
    foreach line [split [run::read $f] \n] {
        set opt [string trim $line]
        if {$opt eq "" || [string index $opt 0] eq "#"} continue
        if {$opt ni $config} {puts "missing: $opt"}
    }
}
if {$arch eq "x86_64"} {
    vmg::must make -j[exec nproc] bzImage
    exec cp arch/x86/boot/bzImage $out/bzImage
    vmg::must strip -o $out/vmlinux vmlinux
} else {
    vmg::must make -j[exec nproc] Image
    exec cp arch/arm64/boot/Image $out/Image
}
exec cp .config $out/kernel.config
cd ..

vmg::must ls -l $out
