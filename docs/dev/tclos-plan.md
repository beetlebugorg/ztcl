# A small Tcl OS for the Raspberry Pi Zero 2 W: plan

Issue #2440. The image boots from an SD card with no operating system. It runs ztcl and ztk on bare metal, and it drives the screen, the touch panel, the sound, and the disk. Any Tk or ztk app compiles as a unikernel: the build writes the files of the boot partition, and the board boots straight to the app.

The test board is a Pi Zero 2 W (BCM2710A1, four Cortex-A53 cores, 512 MB) with an 800x480 HDMI panel and a USB touch panel (a Microchip AR1100 HID digitizer). Raspberry Pi OS on the same board runs the same apps in the direct mode of ztk today, and that is the reference for each step.

## The approach

ztcl and ztk already run with no operating system in two places: the wasm32-freestanding build, where the embedder gives the output, the clock, and the files, and the x86-64 unikernel of `-isolation vm` (#471, `docs/dev/unikernel.md`). The bare-metal target extends the unikernel to AArch64: `src/uk/heap.zig` is the allocator, `src/uk/a64/` has the start code, the vectors, and the MMU of AArch64, and `src/uk/pi/` has the board code. The board code gives the clock and the event loop as `src/uk/hosts.zig` does, and takes the place of the embedder.

ztk already draws with no display server: the direct mode has the CPU renderer (`src/render/cpu.zig`) and the backends of the Linux kernel (`src/platform/fbdev.zig`, `kms.zig`, `evdev.zig`, `touch.zig`). Each part of the board gets a backend of the same shape, so the code above the backends does not change.

| Part | The Linux backend today | The bare-metal backend |
|---|---|---|
| Screen | `fbdev.zig`, `kms.zig` | A framebuffer from the mailbox of the VideoCore firmware |
| GPU | `vulkan.zig` (and `metal.zig`, `d3d12.zig` on the other platforms) | A renderer for the V3D unit of the VideoCore IV, from the draw batches of `batch.zig` |
| Touch | `evdev.zig`, `touch.zig` | A USB host driver (DWC2) and the HID report of a digitizer |
| Sound | `src/audio/alsa.zig` | The PWM of the board with DMA |
| Disk | the files of the host | The EMMC controller and a FAT32 file system |
| Clock, timers | the clock of the host | The system timer and the generic timer of the CPU |
| Output | stdout | The UART (mini UART or PL011) |

## The parts, in order

Each part is a step that lands on its own with its tests.

1. **Boot and the UART.** A target `aarch64-freestanding` with a linker script at 0x80000, start code (park cores 1 to 3, set the stack, clear the BSS, drop to EL1), the exception vectors, the UART, and the MMU with an identity map (normal memory with caches, device memory for the peripherals). With the MMU off, each access is to device memory, where an unaligned access faults, so the interpreter needs the MMU from the start. `puts` writes to the UART. `zig build tclos -Dboard=pizero2w` writes `kernel8.img` and `config.txt` to `zig-out/tclos/pizero2w/`, with the script of `-Dtclos-script`. Test: QEMU `raspi3b` prints the output of a Tcl script (`tools/tclos/qemu.tcl`).
2. **Memory and time.** The size of the RAM from the mailbox of the firmware, an allocator over the free RAM, and the clock and the timers from the generic timer of the CPU (`src/uk/a64/timer.zig`). The event loop of ztcl (`after`, `vwait`) runs on the timer: a wait sets the compare value and waits with WFI. Test: `tests/tclos/hello.tcl` checks `after` and `clock` in QEMU. The unit tests of ztcl in QEMU come later.
3. **The screen.** The mailbox calls for the EDID, the size, the depth, and the address of a framebuffer. The ztcl part is `src/uk/pi/fb.zig`: the mailbox call that allocates the framebuffer and gives its address, pitch, and format to an embedder, with the check `tclos-fb` (a screendump of QEMU against a test pattern). The ztk part is a host of its `fbdev.zig` on that buffer and a form of its direct backend with no event devices and no terminal, in the ztk repository. The CPU renderer of ztk draws a frame, and the backend copies the damaged rectangles. Test: a picture of the QEMU framebuffer compared with the headless renderer of ztk. This step is the base and the fallback of the next one.
4. **The GPU.** A renderer of ztk for the V3D unit of the VideoCore IV, the GPU of the board. It takes the draw batches of `src/render/batch.zig`, as the Vulkan, Metal, and D3D12 renderers do. It writes the binning and rendering control lists, the shaders for the QPUs, and the textures of the glyph atlas and the images into GPU memory from the mailbox, and it renders into the framebuffer of step 3. The source is the VideoCore IV 3D Architecture Reference Guide of Broadcom, which is public. Test: QEMU has no V3D, so the board renders a set of scenes and the UART sends a checksum of each frame to the host, which compares it with the CPU renderer within a set tolerance.
5. **The disk.** A driver of the EMMC controller (the SD protocol, single and multiple block reads and writes), the MBR partition table, and a FAT32 file system with long names. The data partition is the root folder of `file` and channels, as `fsroot` gives on the other targets. Test: QEMU with an SD image made on the host.
6. **The touch.** A USB host driver for the DWC2 controller in host mode: the root port, control transfers, enumeration of one device, and interrupt transfers. A HID report parser turns the reports of a digitizer into the touch events of ztk. This is the largest part and the main risk; the board is the only test, since QEMU `raspi3b` has no USB touch device. A USB keyboard follows on the same driver.
7. **The sound.** Two PWM pins of the header (GPIO 12 and 13, or 18 and 19) or an I2S audio HAT, fed by DMA from a ring buffer. The audio engine of ztcl (`src/audio/engine.zig`) gets a backend for it. HDMI audio comes later.
8. **The build.** Any Tk or ztk app builds as a unikernel and boots straight to the app, with no change to the app; the legacy Tk names work, as on the other platforms of ztk. `ztk bundle --board pizero2w main.tcl [files]` writes the boot files, as `ztk bundle` writes an app for the other platforms. A project with `kind firmware` and `board pizero2w` in its `ztcl.project` does the same with `ztcl build`, which writes `kernel8.img`, `config.txt`, and the firmware files of the Raspberry Pi into `build/boot/`, with the scripts and the fonts of the app in the image. A page in `docs/` tells a user how to make the card.

## The boards

The OS supports three GPU generations. The order follows the boards on hand for tests.

| Order | Board | SoC | GPU | Board name |
|---|---|---|---|---|
| 1 | Pi Zero 2 W (also Pi 3) | BCM2710 | VideoCore IV | `pizero2w`, `pi3` |
| 2 | Pi 5 | BCM2712 + RP1 | VideoCore VII | `pi5` |
| 3 | Pi 4 | BCM2711 | VideoCore VI | `pi4` |

The parts of the Pi 5 differ from the Zero 2 W:

- **The GPU.** The V3D unit of the VideoCore VI and VII is a later version of the one of the VideoCore IV, with its own control list and shader formats. Broadcom has no public reference guide for it. The source is the V3D driver of Mesa (MIT license), read for the register and packet formats and credited in `docs/references/`; the code follows the structure of the VideoCore IV renderer of step 4, not the code of Mesa. Both use the same draw batches.
- **The I/O.** The USB, GPIO, PWM, and I2S of the Pi 5 are in the RP1 chip on PCIe, which the firmware sets up. The RP1 peripherals document of the Raspberry Pi Foundation is public.
- **The touch.** The USB host is xHCI, a public standard, in place of the DWC2 of the Zero 2 W. The HID part is the same.
- **The disk.** The SD controller is SDHCI, a public standard.
- **The screen.** The firmware gives the framebuffer from the mailbox, as on the Zero 2 W.
- **The boot.** The EEPROM bootloader loads `kernel_2712.img` from the boot partition; the Pi 5 needs no `bootcode.bin`.

The Pi 4 follows the Pi 5: the same V3D family, a DWC2 and a VL805 xHCI for USB, and the EMMC2 controller for the disk.

## Decisions

- One core runs ztcl and ztk. The other three cores stay parked. Threads come later.
- The firmware files of the Raspberry Pi (`bootcode.bin`, `start.elf`, `fixup.dat`) come from the firmware release of the Raspberry Pi Foundation, which permits redistribution. The build downloads them at a fixed version and hash, and the repo holds none of them.
- The drivers follow the public documents only: the BCM2835 ARM peripherals document, the documentation of the mailbox property interface, the SD Physical Layer specification (the simplified version), the USB 2.0 and HID specifications, and the Microsoft FAT32 specification. No code comes from another project. Each source is in `docs/references/`.
- The default interpreter does not change. The board build turns on `file`, channels, `clock`, and the event loop, since the image is the whole system and the user owns the board. It has no `exec`, no `socket`, and no `env`.
- The full interpreter runs on the board, not the compiled subset of the AVR back end: ztk needs the interpreter, and the board has the memory for it.

## Open items

- Wi-Fi (the CYW43438 chip on SDIO) is outside this plan.
- The GPU renderer is the default on the board. The CPU renderer stays as the fallback: for a GPU error at the start, and for the tests in QEMU.
- A watchdog and a crash screen: what the board shows when a script stops with an error.
