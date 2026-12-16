//! The PL011 UART of the Tcl OS (ztcl#2440): the console of the board
//! on GPIO 14 (TXD0) and GPIO 15 (RXD0) of the header.
//!
//! The registers follow the BCM2835 ARM Peripherals document, chapter
//! 13 (UART), and the GPIO of chapter 6:
//!
//! 1. Turn the UART off (CR = 0).
//! 2. Put GPIO 14 and 15 in function ALT0 (GPFSEL1) and turn off their
//!    pull-up and pull-down with the GPPUD and GPPUDCLK0 sequence.
//! 3. Clear the interrupts, set the divisor of the baud rate, 8 bits
//!    with the FIFOs (LCRH), and turn on the UART, the transmit, and the
//!    receive (CR).
//!
//! The divisor is the clock over 16 times the baud rate, as an integer
//! part (IBRD) and a fraction in 64ths (FBRD). A write waits while the
//! transmit FIFO is full (FR bit 5).
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const board = @import("board.zig");

const gpio = board.peri_base + 0x20_0000;
const uart = board.peri_base + 0x20_1000;

const GPFSEL1 = 0x04;
const GPPUD = 0x94;
const GPPUDCLK0 = 0x98;

const DR = 0x00;
const FR = 0x18;
const IBRD = 0x24;
const FBRD = 0x28;
const LCRH = 0x2c;
const CR = 0x30;
const IMSC = 0x38;
const ICR = 0x44;

pub const baud: u32 = 115_200;

fn reg(addr: usize) *volatile u32 {
    return @ptrFromInt(addr);
}

fn wait(cycles: usize) void {
    for (0..cycles) |_| asm volatile ("nop");
}

/// The values of IBRD and FBRD for a clock and a baud rate: the clock
/// over 16 times the rate, in 64ths, rounded.
pub fn divisor(clock: u32, rate: u32) struct { ibrd: u32, fbrd: u32 } {
    const d64: u64 = (@as(u64, clock) * 4 + rate / 2) / rate;
    return .{ .ibrd = @intCast(d64 >> 6), .fbrd = @intCast(d64 & 63) };
}

pub fn init() void {
    reg(uart + CR).* = 0;
    // ALT0 is 0b100 in the three bits of each pin: bits 12 to 14 for
    // GPIO 14 and bits 15 to 17 for GPIO 15.
    var sel = reg(gpio + GPFSEL1).*;
    sel &= ~@as(u32, 0o77 << 12);
    sel |= (4 << 12) | (4 << 15);
    reg(gpio + GPFSEL1).* = sel;
    reg(gpio + GPPUD).* = 0;
    wait(150);
    reg(gpio + GPPUDCLK0).* = (1 << 14) | (1 << 15);
    wait(150);
    reg(gpio + GPPUDCLK0).* = 0;
    reg(uart + ICR).* = 0x7ff;
    const d = divisor(board.uart_clock, baud);
    reg(uart + IBRD).* = d.ibrd;
    reg(uart + FBRD).* = d.fbrd;
    // WLEN = 0b11 (8 bits), FEN (the FIFOs).
    reg(uart + LCRH).* = (3 << 5) | (1 << 4);
    reg(uart + IMSC).* = 0;
    // UARTEN, TXE, RXE.
    reg(uart + CR).* = (1 << 0) | (1 << 8) | (1 << 9);
}

pub fn putc(c: u8) void {
    while (reg(uart + FR).* & (1 << 5) != 0) {}
    reg(uart + DR).* = c;
}

/// Writes bytes, with a carriage return before each line feed.
pub fn write(bytes: []const u8) void {
    for (bytes) |c| {
        if (c == '\n') putc('\r');
        putc(c);
    }
}

test "divisor of 115200 at 48 MHz" {
    const d = divisor(48_000_000, 115_200);
    try std.testing.expectEqual(@as(u32, 26), d.ibrd);
    try std.testing.expectEqual(@as(u32, 3), d.fbrd);
}

test "divisor of 115200 at 3 MHz" {
    // 3,000,000 / (16 * 115,200) = 1.6276: 1 and 40/64.
    const d = divisor(3_000_000, 115_200);
    try std.testing.expectEqual(@as(u32, 1), d.ibrd);
    try std.testing.expectEqual(@as(u32, 40), d.fbrd);
}
