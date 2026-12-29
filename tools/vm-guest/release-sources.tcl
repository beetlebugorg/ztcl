# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Collects the sources and the license texts of the parts of a guest image
# for its release page (docs/dev/vm-image-sources.md), and writes the
# section of the notes that lists them:
#
#   tclsh tools/vm-guest/release-sources.tcl OUT
#
#   OUT/linux-VERSION.tar.xz           the kernel archive (pinned SHA-256)
#   OUT/linux-VERSION-COPYING, -GPL-2.0, -Linux-syscall-note
#   OUT/ztcl-guest-kernel-COMMIT.tar.gz  its patches and configuration
#   OUT/tools-sources.tar.gz           tools-sources.tcl: the APKBUILD and
#                                      the source files of each package of
#                                      the tools disk and of BusyBox
#   OUT/sources.md                     the section "Source code and
#                                      licenses of the parts"
#
# The license files of the packages are on the tools disk in
# /usr/share/licenses, and their list in /usr/share/ztcl-tools/PACKAGES.
# Each download is checked against its pin; a mismatch stops the release.

set here [file dirname [file normalize [info script]]]
source $here/../lib/run.tcl
source $here/../lib/vmg.tcl
if {[llength $argv] < 1} {vmg::die "usage: release-sources.tcl OUT" 2}
set out [file normalize [lindex $argv 0]]
file mkdir $out
# The kernel of beetlebugorg/ztcl-guest-kernel (vm-guest.yml uses its
# artifact), with the pins of its build.sh at that commit.
set kernel 7.3.6
set kernelSha 8183d475a76a0faffa92d6cd500af421f589dfd0300a0f1060bb875e11d45723
set gkCommit fc4ec87bf88e02fd14e33632aa7cb49848e707b2
set tar linux-$kernel.tar.xz
# The copy on the release page of vm-image-v1 first, then kernel.org.
if {[catch {exec curl -fsSL --retry 3 -o $out/$tar https://github.com/beetlebugorg/ztcl/releases/download/vm-image-v1/$tar 2>@stderr}]} {
    vmg::must curl -fsSL --retry 3 --retry-all-errors -o $out/$tar https://cdn.kernel.org/pub/linux/kernel/v[lindex [split $kernel .] 0].x/$tar
}
vmg::check $kernelSha $out/$tar
set work [exec mktemp -d]
vmg::must tar -xJf $out/$tar -C $work linux-$kernel/COPYING linux-$kernel/LICENSES/preferred/GPL-2.0 linux-$kernel/LICENSES/exceptions/Linux-syscall-note
exec cp $work/linux-$kernel/COPYING $out/linux-$kernel-COPYING
exec cp $work/linux-$kernel/LICENSES/preferred/GPL-2.0 $out/linux-$kernel-GPL-2.0
exec cp $work/linux-$kernel/LICENSES/exceptions/Linux-syscall-note $out/linux-$kernel-Linux-syscall-note
set gk ztcl-guest-kernel-[string range $gkCommit 0 6].tar.gz
vmg::must curl -fsSL --retry 3 --retry-all-errors -o $out/$gk https://github.com/beetlebugorg/ztcl-guest-kernel/archive/$gkCommit.tar.gz
# The packages of Alpine, as one archive with fixed times and owners.
vmg::must [info nameofexecutable] $here/tools-sources.tcl $work/tools-sources
exec tar -C $work --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner -cf - tools-sources | gzip -n > $out/tools-sources.tar.gz
set branch [vmg::branch $here/tools.lock]
set sha [vmg::env GITHUB_SHA local]
set sumTar [vmg::sum $out/$tar]
set sumGk [vmg::sum $out/$gk]
set sumTools [vmg::sum $out/tools-sources.tar.gz]
set text "## Source code and licenses of the parts

The image is a separate aggregate: ztcl (BSD-2-Clause) runs it as data in a virtual machine and links none of its code. Each part keeps its own license. Built from commit `$sha` of ztcl.

| Part | Source on this page | SHA-256 |
|---|---|---|
| Linux $kernel (GPL-2.0 with the syscall note) | `$tar`, from cdn.kernel.org | `$sumTar` |
| Its patches and configuration | `$gk`, beetlebugorg/ztcl-guest-kernel at `$gkCommit` | `$sumGk` |
| BusyBox, the time zone data, and the tools disk: musl, bash, git, jq, the root certificates, and their libraries (Alpine $branch) | `tools-sources.tar.gz`: the APKBUILD of each package at its aports commit and each of its source files, checked by SHA-512 (its SOURCES.txt lists them) | `$sumTools` |

License texts: `linux-$kernel-COPYING`, `linux-$kernel-GPL-2.0`, and `linux-$kernel-Linux-syscall-note` on this page; the license files of each package on the tools disk in `/usr/share/licenses`, with the list of the packages, their versions, and their licenses in `/usr/share/ztcl-tools/PACKAGES`.
"
vmg::write $out/sources.md $text
puts -nonewline $text
file delete -force $work
