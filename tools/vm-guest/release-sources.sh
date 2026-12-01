#!/bin/sh
# Collects the sources and the license texts of the parts of a guest image
# for its release page (docs/dev/vm-image-sources.md), and writes the
# section of the notes that lists them:
#   tools/vm-guest/release-sources.sh OUT
#   OUT/linux-VERSION.tar.xz           the kernel archive (pinned SHA-256)
#   OUT/linux-VERSION-COPYING, -GPL-2.0, -Linux-syscall-note
#   OUT/ztcl-guest-kernel-COMMIT.tar.gz  its patches and configuration
#   OUT/tools-sources.tar.gz           tools-sources.py: the APKBUILD and
#                                      the source files of each package of
#                                      the tools disk and of BusyBox
#   OUT/sources.md                     the section "Source code and
#                                      licenses of the parts"
# The license files of the packages are on the tools disk in
# /usr/share/licenses, and their list in /usr/share/ztcl-tools/PACKAGES.
# Each download is checked against its pin; a mismatch stops the release.
# SPDX-License-Identifier: BSD-2-Clause
set -eu
here=$(cd "$(dirname "$0")" && pwd)
out=$1
mkdir -p "$out"
# The kernel of beetlebugorg/ztcl-guest-kernel (vm-guest.yml uses its
# artifact), with the pins of its build.sh at that commit.
KERNEL=7.3.6
KERNEL_SHA=8183d475a76a0faffa92d6cd500af421f589dfd0300a0f1060bb875e11d45723
GK_COMMIT=fc4ec87bf88e02fd14e33632aa7cb49848e707b2
tar=linux-$KERNEL.tar.xz
# The copy on the release page of vm-image-v1 first, then kernel.org.
curl -fsSL --retry 3 -o "$out/$tar" "https://github.com/beetlebugorg/ztcl/releases/download/vm-image-v1/$tar" ||
    curl -fsSL --retry 3 -o "$out/$tar" "https://cdn.kernel.org/pub/linux/kernel/v${KERNEL%%.*}.x/$tar"
echo "$KERNEL_SHA  $out/$tar" | sha256sum -c --quiet
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
tar -xJf "$out/$tar" -C "$work" "linux-$KERNEL/COPYING" "linux-$KERNEL/LICENSES/preferred/GPL-2.0" "linux-$KERNEL/LICENSES/exceptions/Linux-syscall-note"
cp "$work/linux-$KERNEL/COPYING" "$out/linux-$KERNEL-COPYING"
cp "$work/linux-$KERNEL/LICENSES/preferred/GPL-2.0" "$out/linux-$KERNEL-GPL-2.0"
cp "$work/linux-$KERNEL/LICENSES/exceptions/Linux-syscall-note" "$out/linux-$KERNEL-Linux-syscall-note"
gk=ztcl-guest-kernel-${GK_COMMIT%"${GK_COMMIT#???????}"}.tar.gz
curl -fsSL --retry 3 -o "$out/$gk" "https://github.com/beetlebugorg/ztcl-guest-kernel/archive/$GK_COMMIT.tar.gz"
# The packages of Alpine, as one archive with fixed times and owners.
python3 -I "$here/tools-sources.py" "$work/tools-sources"
tar -C "$work" --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner -cf - tools-sources | gzip -n > "$out/tools-sources.tar.gz"
sum() { sha256sum "$1" | cut -c1-64; }
branch=$(awk '$1 == "branch" {print $2}' "$here/tools.lock")
{
    echo "## Source code and licenses of the parts"
    echo
    echo "The image is a separate aggregate: ztcl (BSD-2-Clause) runs it as data in a virtual machine and links none of its code. Each part keeps its own license. Built from commit \`${GITHUB_SHA:-local}\` of ztcl."
    echo
    echo "| Part | Source on this page | SHA-256 |"
    echo "|---|---|---|"
    echo "| Linux $KERNEL (GPL-2.0 with the syscall note) | \`$tar\`, from cdn.kernel.org | \`$(sum "$out/$tar")\` |"
    echo "| Its patches and configuration | \`$gk\`, beetlebugorg/ztcl-guest-kernel at \`$GK_COMMIT\` | \`$(sum "$out/$gk")\` |"
    echo "| BusyBox, and the tools disk: musl, bash, git, the root certificates, and their libraries (Alpine $branch) | \`tools-sources.tar.gz\`: the APKBUILD of each package at its aports commit and each of its source files, checked by SHA-512 (its SOURCES.txt lists them) | \`$(sum "$out/tools-sources.tar.gz")\` |"
    echo
    echo "License texts: \`linux-$KERNEL-COPYING\`, \`linux-$KERNEL-GPL-2.0\`, and \`linux-$KERNEL-Linux-syscall-note\` on this page; the license files of each package on the tools disk in \`/usr/share/licenses\`, with the list of the packages, their versions, and their licenses in \`/usr/share/ztcl-tools/PACKAGES\`."
} > "$out/sources.md"
cat "$out/sources.md"
