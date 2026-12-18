# Design: the VMs of TclOS

Each program that a model writes runs in a VM of its own on the Pi Zero 2 W. This page gives the design. The plan is [tclos-ai.md](tclos-ai.md), step 12.

## Levels

| Level | What runs there |
|---|---|
| EL2 | **The monitor**: stage 2 tables, the vectors of the traps, the switch between VMs, the timer of the slices. Small: no ztcl, no heap. |
| EL1, VM 0 | **TclOS**: the drivers (Wi-Fi, card, GPU, USB, sound), the store, the services, the model client. It has the key of the API. |
| EL1, VM 1..N | **One program each**: ztcl, ztk, and the script. No device. |

Today the boot code drops from EL2 to EL1 and leaves EL2 empty (`src/uk/a64/boot.zig`). The monitor takes EL2 instead, and starts TclOS as VM 0 with a stage 2 table that maps all of the RAM and the devices to it (an identity map). VM 0 then asks the monitor for each new VM with an `HVC`.

## Memory of a VM

- **Stage 2 maps only the pages of the VM.** A VM that reads outside them traps to the monitor, which ends the VM.
- **The code is shared.** The pages of the code of ztcl and ztk are read-only and execute-only at stage 2, and are the same physical pages in each VM. Only the data, the heap, and the stack of a VM are its own. A VM with a small program then needs about 4 MB.
- **No device pages.** A VM has no MMIO. The GPU, the framebuffer, and the card are in VM 0 only.

## The rings of the services

A VM reaches a granted service through one page that it shares with VM 0: a ring of requests and a ring of answers, as virtio does, but smaller.

- A request is a service, a command, and its arguments, as a Tcl list. The answer is a result or an error with its `errorCode`.
- VM 0 checks each request against the manifest of the program. A service that is not granted has no ring.
- A doorbell is an `HVC` to the monitor, which marks VM 0 to run.
- **Display:** the VM draws its window into its own buffer, a shared page set. VM 0 puts the window on the screen with the GPU. The VM never sees the framebuffer.
- **Input:** VM 0 sends the events of the window that has the focus into the ring of that VM.

## Scheduling

- The 4 cores run VMs. Core 0 keeps VM 0; the Wi-Fi core stays in VM 0.
- The monitor gives each VM a slice of 10 ms with the timer of EL2, and switches at the end. A VM that waits for an event gives its slice back with `WFI`, which traps.
- A VM that hangs uses only its slices. The person ends it from the Workshop.

## What a program cannot do

- Read the memory of another VM or of TclOS (stage 2).
- Reach a device (no MMIO in its map).
- Reach the network, the files, or the model without a grant (no ring).
- Take more than its memory limit (the counter of ztcl, and its stage 2 pages).
- See the key of the API (only VM 0 has it).

## Steps

1. The monitor at EL2 starts TclOS as VM 0 with an identity map. Test: the image runs as now, and `tclos::vm` reports EL2.
2. `HVC` to make a VM with a copy of the code and a fresh heap, and to run ztcl in it on a core. Test: a VM prints over a ring.
3. The shared code pages. Test: the memory of 4 VMs on the board.
4. The service rings and the checks of the manifest. Test: a program with no grant of `net` gets `SVC DENIED`.
5. The display and the input rings, and the Workshop as a VM.
6. The slices and the end of a VM that hangs.
