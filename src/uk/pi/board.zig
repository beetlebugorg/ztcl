//! The constants of the Raspberry Pi boards of the Tcl OS (ztcl#2440).
//!
//! The ARM reaches the peripherals of the BCM2835 family at the bus
//! address 0x7Exxxxxx minus an offset: 0x3F000000 on the BCM2710 of the
//! Pi Zero 2 W and the Pi 3 (BCM2835 ARM Peripherals, section 1.2.3,
//! with the base of the BCM2836 and later). The ARM local peripherals
//! (the timers and the mailboxes of the cores) are at 0x40000000.
//!
//! The ARM has the RAM from 0 to the memory of the GPU. `gpu_mem=64` in
//! config.txt gives the GPU the top 64 MB of 512 MB, so the ARM part
//! ends at 448 MB.
//!
//! The local interrupt controller of the BCM2836 and later sends the
//! virtual timer of core 0 to the IRQ line of the core with bit 3 of the
//! register at 0x40000040 (Broadcom, "BCM2836 ARM-local peripherals",
//! section 4.6).
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

pub const Board = enum { pizero2w };

pub const board: Board = .pizero2w;

/// The ARM address of the peripherals.
pub const peri_base: usize = 0x3F00_0000;
/// The ARM address of the local peripherals of the cores.
pub const local_base: usize = 0x4000_0000;
/// The end of the RAM of the ARM.
pub const ram_end: usize = 0x1C00_0000;
/// The clock of the PL011 UART, from `init_uart_clock` of config.txt.
pub const uart_clock: u32 = 48_000_000;

/// Sends the IRQ of the virtual timer of core 0 to core 0.
pub fn routeTimer() void {
    @as(*volatile u32, @ptrFromInt(local_base + 0x40)).* = 1 << 3;
}
