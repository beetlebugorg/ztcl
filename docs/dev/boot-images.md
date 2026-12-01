# Boot images for a Raspberry Pi and a VM: the ztcl parts

The design is in ztk: [docs/dev/boot-images.md](https://github.com/beetlebugorg/ztk/blob/main/docs/dev/boot-images.md). `ztk bundle --target pi5|pi4|pi3|pi-zero2|vm-x86_64|vm-aarch64` and `ztcl build --target` with the same names write a disk image that boots a small Linux kernel straight into one app. This page lists the parts that belong to ztcl and to `ztcl-guest-kernel`.

- **Kernel recipes** (`ztcl-guest-kernel`, GPL-2.0): a config per Pi family (`pi3-kernel`, `pi4-kernel`, `pi5-kernel`) and the `virtio-gpu`, `virtio-input`, and `virtio-snd` drivers in `vm-kernel`. Release assets with the source, a signed manifest, and boot times in `TIMES.md`. ztcl and ztk use only the built files.
- **Init** (`ztinit`): a static PID 1 in Zig, from the guest agent (`tools/vm-guest/agent.zig`, [vm-agent.md](vm-agent.md)). It mounts the verity root, makes the data partition, starts the watchdog, brings up the network, and starts the runtime with the capabilities of the project file.
- **DHCP client and SNTP**: from RFC 2131, RFC 2132, and RFC 4330, with the packet code of the NAT (`src/vm/nat/`). SNTP runs only with the `clock` capability.
- **VM devices** (`src/vm/virtio/`): `virtio-gpu` 2D, `virtio-input`, and `virtio-snd`, for the KVM monitor (`src/kvm.zig`) and the WHP monitor (`src/whp.zig`). On macOS, the devices of Virtualization.framework through `src/vz.zig`. `src/vm/virtio/gpu.zig` has the 2D GPU: the commands of its control queue and the frames of its scanout for the host. The monitors do not offer it yet.
- **Image writers**: FAT32, squashfs, the `dm-verity` tree, and the MBR in Zig, with fixed times, so the same inputs give the same bytes. The MBR, FAT32, squashfs, and the tree are in `src/image/` (`ztcl.image.mbr`, `ztcl.image.fat`, `ztcl.image.squashfs`, and `ztcl.image.verity`), and `tests/image-writers.sh` checks a sample disk and root with `fsck.fat`, `sfdisk`, `mcopy`, `unsquashfs`, and `veritysetup verify`. Today `tools/vm-guest/image.sh` uses `mksquashfs` and `veritysetup` in CI only.
- **Runtimes per CPU**: `ztcl build` runtimes for `cortex_a76`, `cortex_a72`, and `cortex_a53`, each tested under the CPU model of its target in CI. `value.byteLanes()` stays at 16 lanes on arm64. The JIT checks `AT_HWCAP` before it emits an optional instruction.
- **Sound**: a device host of the audio engine ([audio-engine.md](audio-engine.md)) on the ALSA kernel interface, with no `libasound`.
- **Device APIs**: GPIO, I2C, and SPI as later families of `ztcl::device` ([device-apis.md](device-apis.md)), each with its own capability.

The sandbox rules stay on the device: each capability is off by default, and the image has no shell.
