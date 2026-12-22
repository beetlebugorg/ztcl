# Boot image parts

This folder makes the parts of a disk image that boots a Raspberry Pi or a VM straight into one app. It has writers for the partition table, the FAT32 boot partition, the squashfs root, and the hash tree that protects the root. It also has the two small readers that the first process of the image, `ztinit`, needs at boot.

There is no Tcl here. `src/ztcl.zig` exports the files as `ztcl.image`, and ztk builds an image with them in `ztk bundle`.

## How it works

An image goes together in this order:

1. `squashfs.zig`: `write` makes the read-only root from a list of files, folders, and links: the runtime, the app, and the fonts.
2. `verity.zig`: `build` hashes each block of that root into a tree with one root hash. `table` gives the text for the kernel command line, so the kernel can check each block that it reads.
3. `fat.zig`: `write` makes the boot partition with the firmware, the kernel, and `config.txt`.
4. `mbr.zig`: `disk` puts the partitions into one image with a partition table.

At boot, `tools/boot/ztinit.zig` runs as the first process. `cmdline.zig` reads the words of the kernel command line. `bootconf.zig` reads `/app/boot.conf` with `parse`, gives the command line of the runtime with `argv`, and after the runtime ends, `decide` gives the next step: start it again, stop, or power off.

## Where to look

| To change | Open |
|---|---|
| A setting of `/app/boot.conf` | `bootconf.zig`: `Conf`, `parse`, and `format` |
| When the app starts again after a crash | `bootconf.zig`: `decide` |
| How a file name goes into the boot partition | `fat.zig`: `fits83` and `longEntry` |
| What the root file system can hold | `squashfs.zig`: `Entry` and `Writer` |
| The mounts, the watchdog, and the start of the runtime | `../../tools/boot/ztinit.zig` |

## What to watch out for

- The same input must give the same bytes. The writers sort the names and use one fixed time from the options. Do not read a clock or a random number here.
- `ztk bundle` writes `boot.conf` with `format`, and `ztinit` reads it with `parse`. A new setting needs both.
- An exit code of 0 is the normal end of the app, and the device powers off. The restart policy applies only to an exit with an error.
- `build.zig` gives `bootconf.zig` and `cmdline.zig` to `ztinit` as separate modules, so they import only the Zig standard library.
- The writers build the full file system in memory.

## How to test it

`zig build test` runs the `test` blocks of the files. Each writer has a small reader in its tests that reads the result back.

Two checks run on Linux only. `image-writers` gives a sample disk to the real tools (`fsck.fat`, `sfdisk`, `unsquashfs`, `veritysetup`), and it skips when one is absent. `ztinit` runs the init program with a fake runtime and checks each restart:

```sh
./dev check run image-writers
./dev check run ztinit
```

## Read more

- [Boot images](../../docs/dev/boot-images.md): the parts that belong to ztcl, with a link to the design in ztk.
- [ztinit](../../tools/boot/README.md): the first process.
