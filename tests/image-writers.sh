#!/bin/sh
# Checks the writers of boot images (src/image/) with the tools of the
# system: fsck.fat reads the FAT32 partition, sfdisk reads the MBR, mcopy
# of mtools copies each file out to compare with the input, unsquashfs
# reads the squashfs root, and veritysetup checks the dm-verity tree of
# the root.
#
#   tests/image-writers.sh
#
# It needs dosfstools, mtools, squashfs-tools, cryptsetup-bin
# (veritysetup), and util-linux (sfdisk), on Linux.
# SPDX-License-Identifier: BSD-2-Clause
set -eu
# The tools of Linux that read the image. macOS has none of them, and
# its stat has no -c (ztcl#1446).
missing=""
for t in mksquashfs fsck.fat sfdisk mcopy unsquashfs veritysetup; do
    command -v "$t" > /dev/null || missing="$missing $t"
done
if [ -n "$missing" ]; then
    echo "image-writers: skip: no$missing on the PATH" >&2
    exit 77
fi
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

# The tree: veritysetup reads each block of the root and of the tree, up
# to the root hash. A changed block of the data fails.
read -r root salt offset blocks < "$dir/disk.img.verity.txt"
check() {
    veritysetup verify --no-superblock --hash=sha256 --data-block-size=4096 \
        --hash-block-size=4096 --data-blocks="$blocks" --hash-offset="$offset" \
        --salt="$salt" "$1" "$1" "$root"
}
check "$dir/disk.img.verity"
cmp -n "$offset" "$dir/disk.img.sqfs" "$dir/disk.img.verity"
cp "$dir/disk.img.verity" "$dir/bad.verity"
printf 'x' | dd of="$dir/bad.verity" bs=1 seek=5000 conv=notrunc 2> /dev/null
if check "$dir/bad.verity" 2> /dev/null; then
    echo "image-writers: veritysetup passed a changed block" >&2
    exit 1
fi
echo "image-writers: the partition, the table, the root, its tree, and each file are good"
