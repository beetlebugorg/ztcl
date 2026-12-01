#!/bin/sh
# Makes the tools disk of the guest image and the BusyBox of its root, from
# the Alpine packages of tools.lock (tools-lock.py makes it), on Linux with
# curl, GNU tar, squashfs-tools, and cryptsetup (veritysetup):
#   ARCH=arm64 tools/vm-guest/tools-disk.sh
#   out/tools.img      a squashfs of the packages (the musl C library, bash,
#                      git, the root certificates, and their libraries)
#                      with its dm-verity hash tree after the data
#   out/tools.json     its entry for the disks of the manifest
#   out/busybox        BusyBox of the package busybox-static (musl, static)
# The disk has the license files of the packages in /usr/share/licenses
# (from the package NAME-doc of each origin) and the list of the packages
# in /usr/share/ztcl-tools/PACKAGES. tools-sources.py collects their
# source for the release page. The guest mounts the disk read-only through
# dm-verity at /dev/dm-1; the root hash goes on the command line of the
# kernel (image.sh). The same lock gives the same bytes.
# SPDX-License-Identifier: BSD-2-Clause
set -eu
here=$(cd "$(dirname "$0")" && pwd)
out=${OUT:-$here/out}
arch=${ARCH:-arm64}
case $arch in
    arm64) a=aarch64 ;;
    x86_64) a=x86_64 ;;
    *) echo "ARCH must be arm64 or x86_64" >&2; exit 2 ;;
esac
branch=$(awk '$1 == "branch" {print $2}' "$here/tools.lock")
mirror=https://dl-cdn.alpinelinux.org/alpine/$branch/main/$a
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$out" "$work/apk" "$work/root" "$work/doc" "$work/bb"
# Each package of the architecture, checked against its SHA-256.
awk -v arch="$arch" '($1 == "pkg" || $1 == "doc" || $1 == "root") && $2 == arch {print $1, $3, $4, $8}' "$here/tools.lock" |
while read -r kind name ver sum; do
    f="$work/apk/$name-$ver.apk"
    curl -fsSL --retry 3 -o "$f" "$mirror/$name-$ver.apk"
    echo "$sum  $f" | sha256sum -c --quiet
    # An .apk is three gzip streams: the signature, the control files
    # (names that start with a dot), and the data.
    case $kind in
        pkg) gzip -dc "$f" | tar -x --ignore-zeros --no-same-owner --exclude='.*' -C "$work/root" 2>/dev/null ;;
        doc) gzip -dc "$f" | tar -x --ignore-zeros --no-same-owner --wildcards -C "$work/doc" 'usr/share/licenses/*' 2>/dev/null || true ;;
        root) gzip -dc "$f" | tar -x --ignore-zeros --no-same-owner --exclude='.*' -C "$work/bb" 2>/dev/null ;;
    esac
done
cp "$work/bb/bin/busybox.static" "$out/busybox"
chmod 755 "$out/busybox"
root=$work/root
[ -x "$root/bin/bash" ] && [ -x "$root/usr/bin/git" ] && [ -e "$root/lib/ld-musl-$a.so.1" ] || { echo "the tools disk misses bash, git, or musl" >&2; exit 1; }
# The links of the applets of BusyBox (ls, cat, grep, sed, cut, ...), which
# the install trigger of Alpine makes: the shell tools of a program in the
# guest. Each job runs on its own architecture, so the BusyBox of the disk
# runs here through the loader of musl. A link never replaces a file.
"$root/lib/ld-musl-$a.so.1" --library-path "$root/lib:$root/usr/lib" "$root/bin/busybox" --list-full |
while read -r p; do
    [ -e "$root/$p" ] || [ -L "$root/$p" ] || { mkdir -p "$(dirname "$root/$p")"; ln -s /bin/busybox "$root/$p"; }
done
[ -L "$root/usr/bin/cut" ] || [ -e "$root/usr/bin/cut" ] || { echo "no applet links of BusyBox" >&2; exit 1; }
# The licenses, the list of the packages, and the folders that the guest
# mounts over: a share of the program and of the project, /proc, /dev, and
# tmpfs for /tmp, /root, and /run.
mkdir -p "$root/usr/share/licenses" "$root/usr/share/ztcl-tools"
[ -d "$work/doc/usr/share/licenses" ] && cp -R "$work/doc/usr/share/licenses/." "$root/usr/share/licenses/"
{
    echo "# The packages of this disk: Alpine $branch, $a. The source of each is"
    echo "# aports at its commit (main/ORIGIN) and the files of its APKBUILD; the"
    echo "# release page of the image has them. ztcl is a separate program (BSD-2-Clause)."
    echo "# NAME VERSION LICENSE ORIGIN APORTS-COMMIT SHA256-OF-THE-PACKAGE"
    awk -v arch="$arch" '$1 == "pkg" && $2 == arch {print $3, $4, $5, $6, $7, $8}' "$here/tools.lock"
} > "$root/usr/share/ztcl-tools/PACKAGES"
for d in proc dev tmp root run var/tmp work opt/claude home; do mkdir -p "$root/$d"; done
rm -f "$out/tools.img"
mksquashfs "$root" "$out/tools.img" -noappend -all-root -no-xattrs -comp gzip \
    -mkfs-time 0 -all-time 0 -reproducible -quiet
salt=$(printf 'ztcl-tools-%s' "$arch" | sha256sum | cut -c1-64)
size=$(stat -c %s "$out/tools.img")
blocks=$(( (size + 4095) / 4096 ))
data=$(( blocks * 4096 ))
truncate -s "$data" "$out/tools.img"
veritysetup format "$out/tools.img" "$out/tools.img" --hash-offset="$data" --no-superblock \
    --salt="$salt" --data-block-size=4096 --hash-block-size=4096 --hash=sha256 > "$out/tools-verity.txt"
hash=$(sed -n 's/^Root hash:[[:space:]]*//p' "$out/tools-verity.txt")
[ ${#hash} -eq 64 ] || { echo "no root hash" >&2; exit 1; }
sum=$(sha256sum "$out/tools.img" | cut -c1-64)
cat > "$out/tools.json" <<JSON
{"name":"tools","file":"$arch-tools.img","sha256":"$sum","size":$(stat -c %s "$out/tools.img"),"read_only":true,"verity":{"root_hash":"$hash","salt":"$salt","data_block":4096,"hash_block":4096,"hash_offset":$data}}
JSON
# The table of dm-verity for the second disk, /dev/vdb, for image.sh.
echo "0 $(( blocks * 8 )) verity 1 /dev/vdb /dev/vdb 4096 4096 $blocks $blocks sha256 $hash $salt" > "$out/tools-table.txt"
echo "$arch: tools.img $sum"
echo "$arch: tools verity root hash $hash"
