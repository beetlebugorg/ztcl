# Boot

`ztinit.zig` is the first process of a boot image ([docs/dev/boot-images.md](../../docs/dev/boot-images.md)). The kernel starts it from the initramfs as PID 1. It mounts `/proc`, `/sys`, and `/dev`, mounts the root of the image read-only, moves into it, and starts the runtime as `boot.conf` says.

```sh
zig build ztinit
```

The step builds `ztinit-x86_64` and `ztinit-aarch64` for Linux. The check `ztinit` of `./dev check` runs it on a fake root. Not run here: it is a program for a boot image, with no output of its own.
