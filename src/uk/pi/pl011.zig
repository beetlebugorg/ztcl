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
//! One byte takes 0.09 ms, so a line of 200 characters holds its core for
//! 17 ms. `queued` sends each write to a queue, which a core with time
//! empties into the FIFO with `drain`. `direct` turns the queue off and
//! writes what it holds: the last words of a board that stops.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const board = @import("board.zig");
const Spin = @import("../pool.zig").Spin;
const Bus = @import("../bus.zig").Bus;

const gpio: Bus = .{ .base = board.peri_base + 0x20_0000 };
const uart: Bus = .{ .base = board.peri_base + 0x20_1000 };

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
    uart.write(CR, 0);
    // ALT0 is 0b100 in the three bits of each pin: bits 12 to 14 for
    // GPIO 14 and bits 15 to 17 for GPIO 15.
    gpio.setField(GPFSEL1, 12, 6, 0o44);
    gpio.write(GPPUD, 0);
    wait(150);
    gpio.write(GPPUDCLK0, (1 << 14) | (1 << 15));
    wait(150);
    gpio.write(GPPUDCLK0, 0);
    uart.write(ICR, 0x7ff);
    const d = divisor(board.uart_clock, baud);
    uart.write(IBRD, d.ibrd);
    uart.write(FBRD, d.fbrd);
    // WLEN = 0b11 (8 bits), FEN (the FIFOs).
    uart.write(LCRH, (3 << 5) | (1 << 4));
    uart.write(IMSC, 0);
    // UARTEN, TXE, RXE.
    uart.write(CR, (1 << 0) | (1 << 8) | (1 << 9));
}

/// The line of the console for the stats.
pub fn status() []const u8 {
    return if (use_queue.load(.acquire)) "pl011 115200, queued" else "pl011 115200";
}

/// TXFF: the FIFO of the transmitter is full.
fn full() bool {
    return uart.read(FR) & (1 << 5) != 0;
}

pub fn putc(c: u8) void {
    while (full()) {}
    uart.write(DR, c);
}

/// The bytes that wait for the FIFO. Each core puts bytes in, one at a
/// time, and one core takes them out.
const Queue = struct {
    buf: [size]u8 = undefined,
    /// The counts of the bytes that went in and out. The place of a byte
    /// is its count modulo the size.
    in: std.atomic.Value(u32) = .init(0),
    out: std.atomic.Value(u32) = .init(0),
    lock: Spin = .{},

    /// Of the type of the counts, so that each sum wraps as they do.
    const size: u32 = 8192;

    /// Puts BYTES in, with a carriage return before each line feed. A
    /// byte with no place is lost: a writer never waits for the line.
    fn put(q: *Queue, bytes: []const u8) void {
        q.lock.lock();
        defer q.lock.unlock();
        var at = q.in.load(.monotonic);
        const end = q.out.load(.acquire) +% size;
        for (bytes) |c| {
            const need: u32 = if (c == '\n') 2 else 1;
            if (end -% at < need) break;
            if (c == '\n') {
                q.buf[at % size] = '\r';
                at +%= 1;
            }
            q.buf[at % size] = c;
            at +%= 1;
        }
        q.in.store(at, .release);
    }

    fn take(q: *Queue) ?u8 {
        const at = q.out.load(.monotonic);
        if (at == q.in.load(.acquire)) return null;
        const c = q.buf[at % size];
        q.out.store(at +% 1, .release);
        return c;
    }
};

var queue: Queue = .{};
var use_queue: std.atomic.Value(bool) = .init(false);

/// From now on a write does not wait. The caller calls `drain` often.
pub fn queued() void {
    use_queue.store(true, .release);
}

/// Gives the FIFO the bytes that it has room for.
pub fn drain() void {
    _ = poll();
}

/// `drain` for the class: true when a byte went to the FIFO.
pub fn poll() bool {
    var any = false;
    while (!full()) {
        uart.write(DR, queue.take() orelse return any);
        any = true;
    }
    return any;
}

/// Writes the bytes of the queue, and from now on each write waits for
/// the line. It takes no lock: the core that stops can hold it.
pub fn direct() void {
    use_queue.store(false, .release);
    while (queue.take()) |c| putc(c);
}

/// Writes bytes, with a carriage return before each line feed.
pub fn write(bytes: []const u8) void {
    if (use_queue.load(.acquire)) return queue.put(bytes);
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

test "the queue keeps the order, and a full queue loses only the new bytes" {
    var q: Queue = .{};
    // Start near the wrap of the counts.
    q.in = .init(0xffff_fff0);
    q.out = .init(0xffff_fff0);
    q.put("one\ntwo");
    for ("one\r\ntwo") |c| try std.testing.expectEqual(c, q.take().?);
    try std.testing.expectEqual(null, q.take());
    const long: [Queue.size - 1]u8 = @splat('x');
    q.put(&long);
    // One place is free: a line feed needs two.
    q.put("\n");
    q.put("yz");
    for (long) |c| try std.testing.expectEqual(c, q.take().?);
    try std.testing.expectEqual('y', q.take().?);
    try std.testing.expectEqual(null, q.take());
}
