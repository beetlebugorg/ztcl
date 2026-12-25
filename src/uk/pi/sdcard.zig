//! The SD memory card of the Pi Zero 2 W on the Arasan EMMC host, the
//! host that `sdio.zig` uses for the Wi-Fi chip. The two share the
//! host, so the pins decide the user: `attach` moves GPIO 48 to 53
//! (CLK, CMD, DAT0-3) to input and then to ALT3, and GPIO 34 to 39 to
//! input. `detach` gives the host back to the Wi-Fi chip.
//!
//! The start follows the SD Physical Layer Simplified Specification:
//! CMD0, CMD8 (0x1AA), ACMD41 with HCS until the card is ready, CMD2,
//! CMD3 for the address, CMD7 to select the card, ACMD6 for a bus of 4
//! bits, then a clock of 25 MHz. The clock is 400 kHz until then.
//! A card with CCS set (SDHC or SDXC) takes block addresses. Other cards
//! take byte addresses, so the driver multiplies the block by 512.
//!
//! The waits of the start are the ones that the card asks for: 74 clocks
//! before CMD0, 8 clocks after a command with no answer, and ACMD41 again
//! until the card is ready. `hold` keeps the card attached for more than
//! one user, such as the state of the boot and the store.
//!
//! `read` and `write` use CMD17 and CMD24 for one block, and CMD18 and
//! CMD25 for more. The host stops a multiple transfer with the
//! automatic CMD12 (bit 2 of CMDTM). The data moves by PIO through the
//! data port, one block after each buffer-ready bit of the interrupt
//! register. Register details are in the SD Host Controller Simplified
//! Specification and the BCM2835 ARM Peripherals manual.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const sdio = @import("sdio.zig");
const mailbox = @import("mailbox.zig");
const timer = @import("../a64/timer.zig");

pub const block_size = 512;

var rca: u32 = 0;
var high_cap = false;
var ready = false;
var held = false;
/// A transfer has failed since the last start of the card.
var failed = false;

/// The reason of the last failure.
pub fn lastError() []const u8 {
    return sdio.err;
}

/// The argument of a data command for block `lba`.
pub fn addrArg(lba: u32, hc: bool) u32 {
    return if (hc) lba else lba *% block_size;
}

fn setFsel(first: u32, last: u32, f: u32) void {
    var p = first;
    while (p <= last) : (p += 1) {
        const off: usize = 0x00 + 4 * (p / 10);
        const sh: u5 = @intCast((p % 10) * 3);
        var v = sdio.greg(off).*;
        v &= ~(@as(u32, 7) << sh);
        v |= f << sh;
        sdio.greg(off).* = v;
    }
}

/// Pull-up on GPIO 49 to 53 (CMD and DAT0-3), through GPPUDCLK1.
fn pullUp(mask1: u32) void {
    sdio.greg(0x94).* = 2;
    sdio.waitUs(10);
    sdio.greg(0x9c).* = mask1;
    sdio.waitUs(150);
    sdio.greg(0x94).* = 0;
    sdio.greg(0x9c).* = 0;
}

/// The time of N clocks at 400 kHz, in microseconds, rounded up.
fn clocksUs(n: u32) i64 {
    return @divFloor(@as(i64, n) * 5 + 1, 2);
}

/// The limit for the start of the card, and the time between two ACMD41.
const ready_limit_us = 2_000_000;
const ready_poll_us = 1000;

/// From now on `detach` does nothing, and an `attach` of a card that is
/// attached returns at once. After a transfer that failed, the next
/// `attach` starts the card again, as a reset can save it for the next
/// user. Call it at boot before the first window of the card, with the
/// Wi-Fi off, and `release` after the last one.
pub fn hold() void {
    held = true;
}

/// Ends `hold`, and gives the pins back to the Wi-Fi chip.
pub fn release() void {
    if (!held) return;
    held = false;
    detach();
}

/// Switches the host to the SD card, resets it, and starts the card.
/// The Wi-Fi must be stopped. False with the reason in `lastError`.
pub fn attach() bool {
    if (held and ready and !failed) return true;
    ready = false;
    failed = false;
    setFsel(34, 39, 0); // input
    // `detach` leaves the pins of the card on ALT0 (SDHOST). QEMU
    // raspi3b moves the card back to the EMMC host only when the six pins
    // are inputs, the state after a reset, so a direct change from ALT0
    // to ALT3 leaves the EMMC host with no card (ztcl#2573). The step
    // through input is not checked on a board yet.
    setFsel(48, 53, 0); // input
    setFsel(48, 53, 7); // ALT3
    pullUp(0x1f << 17);
    _ = mailbox.clockOn(1);
    sdio.base_hz = mailbox.clockRate(1);
    if (sdio.base_hz == 0) sdio.base_hz = 250_000_000;
    sdio.reg(sdio.CONTROL1).* = 1 << 24;
    if (!sdio.waitClear(sdio.CONTROL1, 1 << 24)) return sdio.fail("the SD host did not reset");
    sdio.waitUs(10);
    sdio.reg(sdio.CONTROL0).* = 0xf << 8; // power 3.3 V, bus of 1 bit
    sdio.waitUs(10);
    if (!sdio.startClock(400_000)) return sdio.fail("the SD clock did not start");
    sdio.reg(sdio.IRPT_EN).* = 0;
    sdio.waitUs(10);
    sdio.reg(sdio.IRPT_MASK).* = 0xffff_ffff;
    sdio.waitUs(10);
    sdio.reg(sdio.INTERRUPT).* = 0xffff_ffff;
    // SD Physical Layer specification, 6.4.1: 74 clocks before CMD0, and
    // 4.4: 8 clocks after a command with no answer.
    sdio.waitUs(clocksUs(74));

    _ = sdio.cmd(0, 0, .none) orelse return sdio.fail("CMD0 failed");
    sdio.waitUs(clocksUs(8));
    // CMD8 gives no answer on a card of version 1: then HCS stays off.
    var hcs: u32 = 0;
    if (sdio.cmd(8, 0x1aa, .r1)) |r7| {
        if (r7 & 0xfff != 0x1aa) return sdio.fail("CMD8 gave a wrong echo");
        hcs = 1 << 30;
    }
    // The card starts in its own time (at most 1 s, 4.2.3): ask it each
    // millisecond.
    const t0 = timer.monoNow(null);
    var ocr: u32 = 0;
    while (true) {
        _ = sdio.cmd(55, 0, .r1) orelse return sdio.fail("CMD55 failed");
        ocr = sdio.cmd(41, 0x00ff_8000 | hcs, .r4) orelse return sdio.fail("ACMD41 failed");
        if (ocr & (1 << 31) != 0) break;
        if (timer.monoNow(null) - t0 > ready_limit_us) return sdio.fail("the SD card did not get ready");
        sdio.waitUs(ready_poll_us);
    }
    high_cap = ocr & (1 << 30) != 0;
    _ = sdio.cmd(2, 0, .r2) orelse return sdio.fail("CMD2 failed");
    const r6 = sdio.cmd(3, 0, .r6) orelse return sdio.fail("CMD3 failed");
    rca = r6 & 0xffff_0000;
    _ = sdio.cmd(7, rca, .r1b) orelse return sdio.fail("CMD7 failed");
    if (!high_cap) _ = sdio.cmd(16, block_size, .r1) orelse return sdio.fail("CMD16 failed");
    _ = sdio.cmd(55, rca, .r1) orelse return sdio.fail("CMD55 failed");
    _ = sdio.cmd(6, 2, .r1) orelse return sdio.fail("ACMD6 failed");
    sdio.reg(sdio.CONTROL0).* = sdio.reg(sdio.CONTROL0).* | (1 << 1);
    if (!sdio.startClock(25_000_000)) return sdio.fail("the fast SD clock did not start");
    ready = true;
    return true;
}

/// Gives the pins back to the Wi-Fi chip: GPIO 34 to 39 to ALT3, and
/// GPIO 48 to 53 to ALT0 (the host takes its inputs from these pins).
pub fn detach() void {
    if (held) return;
    ready = false;
    setFsel(34, 39, 7);
    pullUp(0x1f << 3);
    setFsel(48, 53, 4);
}

fn busy() bool {
    return sdio.waitClear(sdio.STATUS, 3);
}

/// Moves `n` blocks through the data port. `buf` is the data for a
/// write and the destination for a read.
fn xfer(wr: bool, lba: u32, n: u32, buf: []u8) bool {
    if (!ready) return sdio.fail("the SD card is not attached");
    if (n == 0 or buf.len < n * block_size) return sdio.fail("the SD buffer is too short");
    // The host counts the blocks of a command with 16 bits.
    if (n > max_blocks) return sdio.fail("the SD transfer has more than 65,535 blocks");
    if (move(wr, lba, n, buf)) return true;
    failed = true;
    return false;
}

/// The most blocks of one command.
pub const max_blocks = 0xffff;

fn move(wr: bool, lba: u32, n: u32, buf: []u8) bool {
    if (!busy()) return sdio.fail("the SD data line stayed busy");
    sdio.reg(sdio.BLKSIZECNT).* = (n << 16) | block_size;
    const multi = n > 1;
    var flags: u32 = 1 << 21; // data present
    if (!wr) flags |= 1 << 4;
    if (multi) flags |= (1 << 5) | (1 << 1) | (1 << 2); // multiple, count, auto CMD12
    const index: u32 = if (wr) (if (multi) 25 else 24) else (if (multi) 18 else 17);
    const r = sdio.cmdData(index, addrArg(lba, high_cap), .r1, flags) orelse return false;
    if (r & 0xfff9_0000 != 0) return sdio.fail("the SD card gave an error flag");
    const want = if (wr) sdio.int_write_rdy else sdio.int_read_rdy;
    var b: u32 = 0;
    while (b < n) : (b += 1) {
        const t0 = timer.monoNow(null);
        while (sdio.reg(sdio.INTERRUPT).* & want == 0) {
            if (sdio.reg(sdio.INTERRUPT).* & sdio.int_err != 0 or timer.monoNow(null) - t0 > 500_000)
                return sdio.fail("the SD card gave no data");
        }
        sdio.reg(sdio.INTERRUPT).* = want;
        const blk = buf[b * block_size ..][0..block_size];
        var i: usize = 0;
        while (i < block_size) : (i += 4) {
            if (wr) {
                sdio.reg(sdio.DATA).* = std.mem.readInt(u32, blk[i..][0..4], .little);
            } else {
                std.mem.writeInt(u32, blk[i..][0..4], sdio.reg(sdio.DATA).*, .little);
            }
        }
    }
    const t1 = timer.monoNow(null);
    while (sdio.reg(sdio.INTERRUPT).* & sdio.int_data_done == 0) {
        if (sdio.reg(sdio.INTERRUPT).* & sdio.int_err != 0 or timer.monoNow(null) - t1 > 1_000_000)
            return sdio.fail("the SD transfer did not end");
    }
    sdio.reg(sdio.INTERRUPT).* = sdio.int_data_done;
    return true;
}

/// Reads `buf.len / 512` blocks from `lba`. The length is a multiple of 512.
pub fn read(lba: u32, buf: []u8) bool {
    if (buf.len % block_size != 0) return sdio.fail("the SD length is not a block multiple");
    return xfer(false, lba, @intCast(buf.len / block_size), buf);
}

/// Writes `buf.len / 512` blocks at `lba`. The length is a multiple of 512.
pub fn write(lba: u32, buf: []const u8) bool {
    if (buf.len % block_size != 0) return sdio.fail("the SD length is not a block multiple");
    // The port only reads the buffer on a write.
    return xfer(true, lba, @intCast(buf.len / block_size), @constCast(buf));
}

test "the clocks of the start of the card" {
    try std.testing.expectEqual(@as(i64, 185), clocksUs(74));
    try std.testing.expectEqual(@as(i64, 20), clocksUs(8));
    try std.testing.expectEqual(@as(i64, 3), clocksUs(1));
}

test "address argument" {
    try std.testing.expectEqual(@as(u32, 7), addrArg(7, true));
    try std.testing.expectEqual(@as(u32, 3584), addrArg(7, false));
}
