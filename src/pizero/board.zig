//! The board `pizero2w` of the compiled subset: the Raspberry Pi Zero 2 W
//! with its BCM2710A1 (four Cortex-A53 cores, 512 MB of RAM).
//!
//! The firmware of the GPU loads `kernel8.img` at 0x80000 and starts the
//! four cores there in AArch64. The peripherals sit at 0x3F000000 for
//! the ARM cores. The offsets of the GPIO, the PL011 UART, and the
//! system timer come from the BCM2835 ARM Peripherals manual, whose
//! blocks the BCM2710A1 keeps, with the base moved from 0x20000000.
//!
//! A pin is a GPIO number of the BCM chip, as on the header of the
//! board: GPIO 0 to 27. GPIO 14 and 15 carry the UART of `puts`, so a
//! script may not drive them.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

pub const name = "pizero2w";
pub const what = "Raspberry Pi Zero 2 W (BCM2710A1, Cortex-A53)";

/// The address of the image, and the top of the stack of core 0, which
/// grows down from there.
pub const load_addr: u64 = 0x80000;
/// The lowest address that the stack may reach.
pub const stack_limit: u64 = 0x10000;

pub const periph: u64 = 0x3F000000;
pub const timer_off: u64 = 0x003000;
pub const gpio_off: u64 = 0x200000;
pub const uart_off: u64 = 0x201000;

/// The pins of the header.
pub const pins: u8 = 28;

pub const Reserved = struct { pin: u8, what: []const u8 };
pub const reserved = [_]Reserved{
    .{ .pin = 14, .what = "the UART TX of puts" },
    .{ .pin = 15, .what = "the UART RX of puts" },
};

pub fn isReserved(pin: i64) ?Reserved {
    for (reserved) |r| if (r.pin == pin) return r;
    return null;
}

/// The PL011 at 115200 baud from the UART clock of 48 MHz that
/// `config.txt` sets: 48000000 / (16 * 115200) = 26.04, so IBRD 26
/// and FBRD round(0.04 * 64) = 3.
pub const uart_ibrd = 26;
pub const uart_fbrd = 3;

/// The `config.txt` of the boot partition.
pub const config_txt =
    \\# The boot settings of a ztcl kernel8.img (ztcl pi build).
    \\arm_64bit=1
    \\kernel=kernel8.img
    \\enable_uart=1
    \\init_uart_clock=48000000
    \\dtoverlay=disable-bt
    \\
;
