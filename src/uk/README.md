# `src/uk`: the OS layer of ztcl

This folder lets ztcl run with no operating system under it. It has two targets:

- **TclOS** on the Raspberry Pi Zero 2 W. ztcl (and ztk on top of it) is the only program on the board ([#2440](https://github.com/beetlebugorg/ztcl/issues/2440)).
- **The unikernel guest** on x86-64. One isolated thread of ztcl runs in its own small VM ([#471](https://github.com/beetlebugorg/ztcl/issues/471)).

Start at the map. Each box links to its part of this page, and each part links back to the map.

## The map

```mermaid
flowchart TB
    app["<b>App</b><br/>a Tcl script, or the ztk image"]
    tclos["<b>TclOS</b><br/>src/tclos.zig"]
    board["<b>Board layer</b><br/>pi/pi.zig"]
    drivers["<b>Drivers</b><br/>pi/*.zig"]
    machine["<b>Machine layer</b><br/>a64/*.zig"]
    hw["<b>Hardware</b><br/>BCM2710: 4 cores, VideoCore IV, Wi-Fi, SD"]
    app --> tclos --> board --> drivers --> machine --> hw
    guest["<b>x86-64 guest</b><br/>uk.zig, entry.zig, vsock.zig"]
    shared["<b>Shared parts</b><br/>bus.zig, class.zig, heap.zig, pool.zig"]
    drivers -.-> shared
    guest -.-> shared
```

| Layer | What it does | Read |
|---|---|---|
| [App](#app) | The script that the build puts in the image | [↓](#app) |
| [TclOS](#tclos) | Starts the board, then runs the script | [↓](#tclos) |
| [Board layer](#board-layer) | One import for an embedder: `ztcl.pi` | [↓](#board-layer) |
| [Drivers](#drivers) | One file for each block of the chip | [↓](#drivers) |
| [Machine layer](#machine-layer) | Start code, MMU, timer of the CPU | [↓](#machine-layer) |
| [The GPU](#the-gpu) | The V3D and its shaders | [↓](#the-gpu) |
| [Boot and updates](#boot-and-updates) | From power on to the script; a new kernel over Wi-Fi | [↓](#boot-and-updates) |
| [Shared parts](#shared-parts) | The driver model, the heap, the pool of cores | [↓](#shared-parts) |
| [x86-64 guest](#x86-64-guest) | The unikernel of an isolated thread | [↓](#x86-64-guest) |

---

## App

The build puts one Tcl script in the image. For ztk, the script is a ztk app, and ztk draws to the framebuffer of the board. Nothing reaches the host unless the image turns the capability on, as in every ztcl embedder.

[Services of TclOS](services.md) is the draft of the services that a program can use: the manifest, the grants, and the rules for a model that writes programs from a prompt.

[↑ Back to the map](#the-map)

---

## TclOS

`src/tclos.zig` (one level up) is the program of the board:

1. `tclos_main` starts the board through `pi/pi.zig`: the UART, the MMU, the heap, and the timer.
2. It makes an interpreter.
3. It runs the script of the image. `puts` writes to the UART.

The plan is in [`docs/dev/tclos-plan.md`](../../docs/dev/tclos-plan.md).

[↑ Back to the map](#the-map)

---

## Board layer

[`pi/pi.zig`](pi/pi.zig) is the one file that an embedder imports, as `ztcl.pi`. It starts the parts in order and gives each driver to the embedder. [`pi/board.zig`](pi/board.zig) holds the constants of the board: the addresses of the peripherals, the GPIO pins, and the clocks.

[↑ Back to the map](#the-map)

---

## Drivers

One file for each block of the chip. A driver reaches the hardware only through a `Bus` ([`bus.zig`](bus.zig)); see [Shared parts](#shared-parts).

| Group | File | What it drives |
|---|---|---|
| Console | [`pi/pl011.zig`](pi/pl011.zig) | The UART on GPIO 14 and 15 |
| Firmware | [`pi/mailbox.zig`](pi/mailbox.zig) | The property calls of the VideoCore firmware |
| Screen | [`pi/fb.zig`](pi/fb.zig) | The framebuffer that the firmware sends to HDMI |
| GPU | [`pi/v3d.zig`](pi/v3d.zig) | The VideoCore IV 3D block; see [The GPU](#the-gpu) |
| Cores | [`pi/smp.zig`](pi/smp.zig) | Cores 1 to 3, and a pool of jobs on them |
| | [`pi/linux.zig`](pi/linux.zig) | One program for Linux on core 2, in memory of its own |
| Storage | [`pi/sdcard.zig`](pi/sdcard.zig) | The SD card |
| | [`pi/bootfile.zig`](pi/bootfile.zig) | One file of the FAT boot partition, with no file system driver |
| Network | [`pi/sdio.zig`](pi/sdio.zig) | The SDIO host of the Wi-Fi chip |
| | [`pi/wifi.zig`](pi/wifi.zig) | The Wi-Fi chip and its firmware |
| | [`pi/net.zig`](pi/net.zig) | A small IPv4 stack: DHCP, ARP, UDP |
| Debug | [`pi/probe.zig`](pi/probe.zig) | A sampler of the cores for a host on the Wi-Fi |
| | [`pi/watchdog.zig`](pi/watchdog.zig) | A reset when the board stops |
| Output | [`pi/pwm.zig`](pi/pwm.zig) | The hardware PWM on GPIO 18, for a servo |

The rules for a new driver are in [`docs/dev/tclos-drivers.md`](../../docs/dev/tclos-drivers.md).

[↑ Back to the map](#the-map)

---

## Machine layer

The parts that depend only on the CPU (AArch64), not on the board:

| File | What it does |
|---|---|
| [`a64/boot.zig`](a64/boot.zig) | `_start`, the drop from EL2 to EL1, and the exception vectors |
| [`a64/mmu.zig`](a64/mmu.zig) | An identity map of the first 2 GB, with the caches on |
| [`a64/timer.zig`](a64/timer.zig) | The clock and the timer, on the generic timer of the CPU |

[↑ Back to the map](#the-map)

---

## The GPU

The V3D draws the frames of ztk. The parts:

```mermaid
flowchart LR
    src["Shader in Tcl<br/>(ztk: render/raster/shaders)"]
    gen["Shader compiler<br/>src/qpu/gen.zig"]
    qpu["QPU code"]
    lanes["Zig of 16 lanes<br/>for the CPU"]
    drv["Driver<br/>pi/v3d.zig"]
    src --> gen
    gen --> qpu --> drv
    gen --> lanes
```

- **The shader language** is a small subset of Tcl ([`src/qpu/gen.zig`](../qpu/gen.zig)). One source gives the QPU code and a Zig function for the CPU. The two give the same bytes, and a test in the emulator ([`src/qpu/sim.zig`](../qpu/sim.zig)) proves it.
- **The shaders** of the drawing primitives belong to ztk, in `src/render/raster/shaders/`. ztk gives them to the driver at start (`loadPrograms`).
- **A frame** is one tile job. Each primitive is one item: a rectangle, a program, and its uniforms (`submitTiles`).
- **The driver** has its own fill shader and a test job, to check the GPU at start.

[↑ Back to the map](#the-map)

---

## Boot and updates

From power on to the script:

1. The GPU firmware reads `config.txt` and loads `ztk.img` (or `kernel8.img`) at 0x80000.
2. `_start` ([`a64/boot.zig`](a64/boot.zig)) drops to EL1 and calls `tclos_main`.
3. `tclos_main` starts the board and runs the script ([TclOS](#tclos)).

A new kernel comes in one of two ways:

- **Over Wi-Fi, for work.** [`pi/chain.zig`](pi/chain.zig) receives the image into RAM and starts it with no reset.
- **On the card, with a fallback.** [`pi/abboot.zig`](pi/abboot.zig) tries `NEXT.IMG` one time. When the new kernel does not confirm itself, the next boot goes back to `ztk.img`. `BOOT.TXT` holds the state.

[↑ Back to the map](#the-map)

---

## Shared parts

| File | What it does |
|---|---|
| [`bus.zig`](bus.zig) | The services of the kernel to a driver: the registers of one block, the time, and a wait with a limit |
| [`class.zig`](class.zig) | The kinds of driver, and the functions that each kind gives |
| [`heap.zig`](heap.zig) | The allocator over the RAM above the image |
| [`pool.zig`](pool.zig) | A pool of jobs for cores with shared memory and no scheduler |

[↑ Back to the map](#the-map)

---

## x86-64 guest

The unikernel of one isolated thread ([#471](https://github.com/beetlebugorg/ztcl/issues/471)). The host starts a small VM, and the child interpreter talks to its parent over one vsock stream. The design is in [`docs/dev/unikernel.md`](../../docs/dev/unikernel.md).

| File | What it does |
|---|---|
| [`uk.zig`](uk.zig) | The console, the boot parameters, the stop of the guest, and the start sequence |
| [`entry.zig`](entry.zig) | The program: the child of an isolated thread |
| [`cpu.zig`](cpu.zig) | The IDT and the local APIC |
| [`paging.zig`](paging.zig) | The page tables (4 levels) |
| [`hosts.zig`](hosts.zig) | The clock and the event loop |
| [`vsock.zig`](vsock.zig) | The vsock driver, on virtio-mmio |
| [`transport.zig`](transport.zig) | The isolation protocol on that stream |
| [`wait.zig`](wait.zig) | The waits of the capability `thread` |
| [`link.ld`](link.ld) | The link script of the guest |

[↑ Back to the map](#the-map)
