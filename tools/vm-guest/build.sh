#!/bin/sh
# Builds the kernel of the spike guest of ztcl::vm (ztcl#203)
# on Linux, for the architecture of the host:
#   arm64:  out/Image (an uncompressed kernel, the format of
#           VZLinuxBootLoader)
#   x86-64: out/bzImage (LZ4) and out/vmlinux (the uncompressed ELF),
#           with the options of kernel-x86_64.fragment, for KVM
# BusyBox comes from the package busybox-static of Alpine (tools-disk.sh).
set -eu
here=$(cd "$(dirname "$0")" && pwd)
# The same sources give the same bytes: no time, user, or host of the
# build in the kernel.
export SOURCE_DATE_EPOCH=0 KBUILD_BUILD_TIMESTAMP='1970-01-01 00:00:00 UTC'
export KBUILD_BUILD_USER=ztcl KBUILD_BUILD_HOST=ztcl KCONFIG_NOTIMESTAMP=1
KERNEL=${KERNEL:-6.12.10}
# The SHA-256 of each archive, from the first build.
KERNEL_SHA=4a516e5ed748537a73cb42ec47fbbeb6df8b1298e8892c29c0e91de79095b297
work=${WORK:-$here/work}
out=${OUT:-$here/out}
mkdir -p "$work" "$out"
cd "$work"

curl -fsSLO --retry 5 --retry-all-errors --retry-delay 5 "https://cdn.kernel.org/pub/linux/kernel/v6.x/linux-$KERNEL.tar.xz"
printf '%s  %s\n' "$KERNEL_SHA" "linux-$KERNEL.tar.xz" | sha256sum -c
tar xf "linux-$KERNEL.tar.xz"

cd "linux-$KERNEL"
make tinyconfig
arch=$(uname -m)
frags="$here/kernel.fragment"
[ "$arch" = x86_64 ] && frags="$frags $here/kernel-x86_64.fragment"
# shellcheck disable=SC2086
./scripts/kconfig/merge_config.sh -m .config $frags
make olddefconfig
# The options of the fragment that the merge dropped, for the log.
# shellcheck disable=SC2086
cat $frags | grep -v '^#' | grep . | while read -r opt; do
    grep -qx "$opt" .config || echo "missing: $opt"
done
if [ "$arch" = x86_64 ]; then
    make -j"$(nproc)" bzImage
    cp arch/x86/boot/bzImage "$out/bzImage"
    strip -o "$out/vmlinux" vmlinux
else
    make -j"$(nproc)" Image
    cp arch/arm64/boot/Image "$out/Image"
fi
cp .config "$out/kernel.config"
cd ..

ls -l "$out"
