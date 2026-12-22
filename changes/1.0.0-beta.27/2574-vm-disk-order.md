- **A guest of `ztcl::vm` on macOS finds its root disk at each boot.** ztcl probed the virtio devices of a guest in parallel, so the names `/dev/vda` and `/dev/vdb` could swap, and about one boot in six of `vm-image-v2` stopped with "verity: Hash device is too small". The devices of an image that names its disks `/dev/vdX` now probe in order.
<!-- area: Modules -->
