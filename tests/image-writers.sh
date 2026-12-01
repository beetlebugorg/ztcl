#!/bin/sh
# Checks the writers of boot images (src/image/) with the tools of the
# system: fsck.fat reads the FAT32 partition, sfdisk reads the MBR, mcopy
# of mtools copies each file out to compare with the input, and
# unsquashfs reads the squashfs root.
#
#   tests/image-writers.sh
#
# It needs dosfstools, mtools, squashfs-tools, and util-linux (sfdisk), on
# Linux.
# SPDX-License-Identifier: BSD-2-Clause
set -eu
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
zig build image-sample -- "$dir/disk.img"

# The partition: no error of fsck.fat. With -n it writes no change.
fsck.fat -n -v "$dir/disk.img.fat"

# The table: one partition of type c at sector 2048, active.
sfdisk --dump "$dir/disk.img" > "$dir/table"
cat "$dir/table"
grep -q 'label: dos' "$dir/table"
grep -q 'start= *2048, size= *131072, type=c, bootable' "$dir/table"

# The partition in the disk is the same as the partition alone.
cmp "$dir/disk.img.fat" "$dir/disk.img" --ignore-initial=0:1048576 --bytes=67108864

# Each file with its name and its bytes.
mkdir "$dir/out"
MTOOLS_SKIP_CHECK=1 mcopy -s -n -i "$dir/disk.img.fat" "::*" "$dir/out/"
diff -r "$dir/disk.img.files" "$dir/out"

# The root: unsquashfs reads each inode, listing, and block. A link of the
# input folder is a file NAME.link with its target.
unsquashfs -stat "$dir/disk.img.sqfs"
unsquashfs -no-progress -d "$dir/root" "$dir/disk.img.sqfs" > /dev/null
(cd "$dir/root" && find . -type l) | while read -r l; do
    printf '%s' "$(readlink "$dir/root/$l")" > "$dir/root/$l.link"
    rm "$dir/root/$l"
done
diff -r "$dir/disk.img.sqfs.files" "$dir/root"
test "$(stat -c %a "$dir/root/bin/ztk")" = 755
test "$(stat -c %a "$dir/root/app/boot.conf")" = 600
test "$(stat -c %a "$dir/root/fonts")" = 700
echo "image-writers: the partition, the table, the root, and each file are good"
