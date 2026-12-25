//! The SDIO host of the Pi Zero 2 W for the Wi-Fi chip: the Arasan EMMC
//! controller (an SD host controller of the SDHCI layout) at
//! 0x3F300000, whose lines go to the chip on GPIO 34 to 39 (ALT3). The
//! SD card of the board uses the other host (SDHOST), so this one is
//! free.
//!
//! `init` turns on the chip (WL_ON, GPIO 41), resets the host, starts
//! the clock at 400 kHz, and runs the start of an SDIO card: CMD5 for the
//! voltage, CMD3 for the address, and CMD7 to select it. Then it sets a
//! bus of 4 bits and a clock of 25 MHz. `cmd52` reads or writes one byte
//! of a function; `cmd53` moves blocks. The calls poll the interrupt
//! register of the host, each with a time limit.
//!
//! From the SD Host Controller Simplified Specification and the SDIO
//! Simplified Specification of the SD Association.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const board = @import("board.zig");
const mailbox = @import("mailbox.zig");
const timer = @import("../a64/timer.zig");

pub const base = board.peri_base + 0x30_0000;
pub const gpio = board.peri_base + 0x20_0000;

pub const BLKSIZECNT = 0x04;
pub const ARG1 = 0x08;
pub const CMDTM = 0x0c;
pub const RESP0 = 0x10;
pub const DATA = 0x20;
pub const STATUS = 0x24;
pub const CONTROL0 = 0x28;
pub const CONTROL1 = 0x2c;
pub const INTERRUPT = 0x30;
pub const IRPT_MASK = 0x34;
pub const IRPT_EN = 0x38;

pub const int_cmd_done: u32 = 1 << 0;
pub const int_data_done: u32 = 1 << 1;
pub const int_write_rdy: u32 = 1 << 4;
pub const int_read_rdy: u32 = 1 << 5;
pub const int_err: u32 = 0xffff_0000 | (1 << 15);

pub fn reg(off: usize) *volatile u32 {
    return @ptrFromInt(base + off);
}

pub fn greg(off: usize) *volatile u32 {
    return @ptrFromInt(gpio + off);
}

pub fn waitUs(us: i64) void {
    const t0 = timer.monoNow(null);
    while (timer.monoNow(null) - t0 < us) {}
}

/// The last error, for the status of the Wi-Fi.
pub var err: []const u8 = "";
var err_buf: [128]u8 = undefined;
/// The interrupt register at the last error of a command.
var last_int: u32 = 0;
var rca: u32 = 0;
pub var base_hz: u32 = 0;

/// Turns on the chip and starts the card. False with a reason in `err`.
pub fn init() bool {
    pins();
    sleepClock();
    // With no OS the EMMC clock of the firmware can be off.
    _ = mailbox.clockOn(1);
    base_hz = mailbox.clockRate(1);
    if (base_hz == 0) base_hz = 250_000_000;
    // Reset the host, bus power on (3.3 V, SDHCI bits 8 to 11), then a
    // clock of 400 kHz. The chip gets its power after this, so it starts
    // with a host in a known state.
    reg(CONTROL1).* = 1 << 24;
    if (!waitClear(CONTROL1, 1 << 24)) return fail("the SD host did not reset");
    waitUs(10);
    reg(CONTROL0).* = reg(CONTROL0).* | (0xf << 8);
    waitUs(10);
    if (!setClock(400_000)) return fail("the SD clock did not start");
    reg(IRPT_EN).* = 0;
    waitUs(10);
    reg(IRPT_MASK).* = 0xffff_ffff;
    waitUs(10);
    reg(INTERRUPT).* = 0xffff_ffff;
    powerChip();
    // CMD5 until the chip answers: it can need some time after power on.
    // An SDIO card takes no CMD0.
    var ocr: u32 = 0;
    var t5: u32 = 0;
    while (true) : (t5 += 1) {
        if (cmd(5, 0, .r4)) |o| {
            ocr = o;
            break;
        }
        if (t5 < 100) {
            waitUs(10_000);
            continue;
        }
        err = std.fmt.bufPrint(&err_buf, "no CMD5 answer: int {x} st {x} {d} MHz; fsel {x} {x} {x} now {x} {x}", .{ last_int, reg(STATUS).*, base_hz / 1_000_000, fsel_boot[0], fsel_boot[1], fsel_boot[2], greg(0x0c).*, greg(0x10).* }) catch "no answer to CMD5";
        return false;
    }
    var tries: u32 = 0;
    while (true) : (tries += 1) {
        ocr = cmd(5, 0x0030_0000, .r4) orelse return fail("CMD5 failed");
        if (ocr & (1 << 31) != 0) break;
        if (tries > 100) return fail("the card did not get ready");
        waitUs(10_000);
    }
    const r6 = cmd(3, 0, .r6) orelse return fail("CMD3 failed");
    rca = r6 & 0xffff_0000;
    _ = cmd(7, rca, .r1b) orelse return fail("CMD7 failed");
    // A bus of 4 bits on the card (CCCR 0x07) and on the host.
    if (!cmd52(true, 0, 0x07, 0x02, null)) return fail("the bus width did not change");
    reg(CONTROL0).* = reg(CONTROL0).* | (1 << 1);
    if (!setClock(25_000_000)) return fail("the fast SD clock did not start");
    return true;
}

/// Sets the host up again for the Wi-Fi chip after a window of the SD
/// card (`wifi.withCard`): the card driver reset the host. The chip kept
/// its power and its state, so only the host changes: the bus power, a
/// bus of 4 bits, the fast clock, and the interrupt registers.
pub fn resumeHost() bool {
    pins();
    reg(CONTROL1).* = 1 << 24;
    if (!waitClear(CONTROL1, 1 << 24)) return fail("the SD host did not reset");
    waitUs(10);
    reg(CONTROL0).* = reg(CONTROL0).* | (0xf << 8) | (1 << 1);
    waitUs(10);
    if (!setClock(25_000_000)) return fail("the fast SD clock did not start");
    reg(IRPT_EN).* = 0;
    reg(IRPT_MASK).* = 0xffff_ffff;
    reg(INTERRUPT).* = 0xffff_ffff;
    return true;
}

pub fn fail(why: []const u8) bool {
    err = why;
    return false;
}

/// GPIO 34 to 39 to ALT3 (the EMMC host), with pull-ups on 35 to 39
/// (CMD and DATA0-3); GPIO 34 is the clock.
/// The pin functions as the firmware left them, for the error text.
var fsel_boot: [3]u32 = .{ 0, 0, 0 };

fn pins() void {
    fsel_boot = .{ greg(0x0c).*, greg(0x10).*, greg(0x14).* };
    // GPIO 48 to 53 to ALT0 (SDHOST, the SD card). The EMMC host takes
    // its inputs from the pins that select it; if the firmware left the
    // pins of the SD card on ALT3, the EMMC host hears the SD card and
    // not the Wi-Fi chip.
    var s4 = greg(0x10).*; // GPFSEL4: GPIO 48, 49 (bits 24 to 29)
    s4 &= ~(@as(u32, 0o77) << 24);
    s4 |= @as(u32, 0o44) << 24;
    greg(0x10).* = s4;
    var s5 = greg(0x14).*; // GPFSEL5: GPIO 50 to 53 (bits 0 to 11)
    s5 &= ~@as(u32, 0o7777);
    s5 |= 0o4444;
    greg(0x14).* = s5;
    var sel = greg(0x0c).*; // GPFSEL3: GPIO 30 to 39
    var p: u32 = 34;
    while (p <= 39) : (p += 1) {
        const sh: u5 = @intCast((p - 30) * 3);
        sel &= ~(@as(u32, 7) << sh);
        sel |= @as(u32, 7) << sh;
    }
    greg(0x0c).* = sel;
    greg(0x94).* = 2; // GPPUD: up
    waitUs(10);
    greg(0x9c).* = 0x1f << 3; // GPPUDCLK1: GPIO 35 to 39 (bits 3 to 7)
    waitUs(150);
    greg(0x94).* = 0;
    greg(0x9c).* = 0;
}

/// The sleep clock of the chip: 32.768 kHz from GPCLK2 on GPIO 43
/// (ALT0), from the crystal of 19.2 MHz. The chip does not start
/// without it. The clock manager takes the password 0x5a in the top byte
/// of each write.
fn sleepClock() void {
    const cm = board.peri_base + 0x10_1000;
    const ctl: *volatile u32 = @ptrFromInt(cm + 0x80); // CM_GP2CTL
    const div: *volatile u32 = @ptrFromInt(cm + 0x84); // CM_GP2DIV
    const pw: u32 = 0x5a00_0000;
    var sel = greg(0x10).*; // GPFSEL4: GPIO 43 to ALT0
    sel &= ~(@as(u32, 7) << 9);
    sel |= @as(u32, 4) << 9;
    greg(0x10).* = sel;
    ctl.* = pw | 1; // off, source: the crystal
    const t0 = timer.monoNow(null);
    while (ctl.* & (1 << 7) != 0 and timer.monoNow(null) - t0 < 10_000) {}
    // 19.2 MHz / 32.768 kHz = 585.9375: 585 and 3840/4096.
    div.* = pw | (585 << 12) | 3840;
    ctl.* = pw | (1 << 9) | 1; // MASH 1
    ctl.* = pw | (1 << 9) | (1 << 4) | 1; // on
    waitUs(1000);
}

/// WL_ON (GPIO 41): low, then high, then the start time of the chip.
fn powerChip() void {
    var sel = greg(0x10).*; // GPFSEL4: GPIO 40 to 49
    sel &= ~(@as(u32, 7) << 3);
    sel |= @as(u32, 1) << 3;
    greg(0x10).* = sel;
    greg(0x2c).* = 1 << 9; // GPCLR1
    waitUs(20_000);
    greg(0x20).* = 1 << 9; // GPSET1
    waitUs(250_000);
}

pub fn waitClear(off: usize, bits: u32) bool {
    const t0 = timer.monoNow(null);
    while (reg(off).* & bits != 0) if (timer.monoNow(null) - t0 > 100_000) return false;
    return true;
}

pub fn waitSet(off: usize, bits: u32) bool {
    const t0 = timer.monoNow(null);
    while (reg(off).* & bits == 0) if (timer.monoNow(null) - t0 > 100_000) return false;
    return true;
}

/// The SD clock: base / (2 * div), with the 10 bits of div in the
/// fields of CONTROL1, and a data time-out of 2^27 clocks.
/// The wait between two writes of a command: more than two SD clocks.
var gap_us: i64 = 10;

pub fn setClock(hz: u32) bool {
    if (!startClock(hz)) return false;
    waitUs(2000);
    return true;
}

/// `setClock` with no wait after the clock is on. The host says with bit
/// 1 of CONTROL1 that its clock is stable, before the clock goes to the
/// card. A caller waits for the clocks that its card needs.
pub fn startClock(hz: u32) bool {
    var c = reg(CONTROL1).*;
    c &= ~@as(u32, 1 << 2); // SD clock off
    reg(CONTROL1).* = c;
    waitUs(10);
    var div: u32 = (base_hz + 2 * hz - 1) / (2 * hz);
    if (div > 0x3ff) div = 0x3ff;
    c &= ~@as(u32, 0x000f_ffe0);
    c |= ((div & 0xff) << 8) | (((div >> 8) & 3) << 6) | (0xe << 16) | 1;
    reg(CONTROL1).* = c;
    waitUs(10);
    if (!waitSet(CONTROL1, 1 << 1)) return false;
    reg(CONTROL1).* = reg(CONTROL1).* | (1 << 2);
    gap_us = if (hz >= 1_000_000) 1 else 10;
    return true;
}

pub const Resp = enum { none, r1b, r4, r5, r6, r1, r2 };

/// Sends a command with no data and gives RESP0, or null on an error.
pub fn cmd(index: u32, arg: u32, r: Resp) ?u32 {
    return cmdData(index, arg, r, 0);
}

pub fn cmdData(index: u32, arg: u32, r: Resp, data_flags: u32) ?u32 {
    if (!waitClear(STATUS, 1)) {
        err = "the command line stayed busy";
        return null;
    }
    const rt: u32 = switch (r) {
        .none => 0,
        .r4 => 2 << 16,
        .r2 => (1 << 16) | (1 << 19),
        .r1, .r5, .r6 => (2 << 16) | (1 << 19) | (1 << 20),
        .r1b => (3 << 16) | (1 << 19) | (1 << 20),
    };
    // The EMMC host of the BCM2835 family loses a write that comes within
    // two SD clocks of the last one: at 400 kHz, wait 10 us between them,
    // and 1 us at 25 MHz (`gap_us`, which `setClock` sets).
    reg(INTERRUPT).* = 0xffff_ffff;
    waitUs(gap_us);
    reg(ARG1).* = arg;
    waitUs(gap_us);
    reg(CMDTM).* = (index << 24) | rt | data_flags;
    const t0 = timer.monoNow(null);
    while (true) {
        const i = reg(INTERRUPT).*;
        if (i & int_err != 0) {
            last_int = i;
            reg(INTERRUPT).* = i;
            reset_cmd();
            err = "an SD command gave an error";
            return null;
        }
        if (i & int_cmd_done != 0) {
            reg(INTERRUPT).* = int_cmd_done;
            break;
        }
        if (timer.monoNow(null) - t0 > 100_000) {
            last_int = i;
            reset_cmd();
            err = "an SD command timed out";
            return null;
        }
    }
    return reg(RESP0).*;
}

fn reset_cmd() void {
    reg(CONTROL1).* = reg(CONTROL1).* | (1 << 25);
    _ = waitClear(CONTROL1, 1 << 25);
}

/// CMD52: reads (`write` false) or writes one byte at `addr` of function
/// `func`. A read puts the byte in `out`.
pub fn cmd52(write: bool, func: u3, addr: u17, value: u8, out: ?*u8) bool {
    const arg: u32 = (@as(u32, @intFromBool(write)) << 31) | (@as(u32, func) << 28) | (@as(u32, addr) << 9) | value;
    const r = cmd(52, arg, .r5) orelse return false;
    if (r & 0xcb00 != 0) {
        err = "CMD52 gave an error flag";
        return false;
    }
    if (out) |o| o.* = @truncate(r);
    return true;
}

/// CMD53 in byte mode: moves `buf` (at most 512 bytes, a multiple of 4)
/// to or from `addr` of function `func`, with the address going up.
pub fn cmd53(write: bool, func: u3, addr: u17, buf: []u8) bool {
    const n: u32 = @intCast(buf.len);
    if (n == 0 or n > 512 or n % 4 != 0) return false;
    reg(BLKSIZECNT).* = (1 << 16) | n;
    const arg: u32 = (@as(u32, @intFromBool(write)) << 31) | (@as(u32, func) << 28) | (1 << 26) | (@as(u32, addr) << 9) | (n & 0x1ff);
    const flags: u32 = (1 << 21) | (if (write) @as(u32, 0) else 1 << 4);
    _ = cmdData(53, arg, .r5, flags) orelse return false;
    const want = if (write) int_write_rdy else int_read_rdy;
    const t0 = timer.monoNow(null);
    while (reg(INTERRUPT).* & want == 0) {
        if (reg(INTERRUPT).* & int_err != 0 or timer.monoNow(null) - t0 > 100_000) {
            err = "CMD53 got no data";
            return false;
        }
    }
    reg(INTERRUPT).* = want;
    var i: usize = 0;
    while (i < n) : (i += 4) {
        if (write) {
            reg(DATA).* = std.mem.readInt(u32, buf[i..][0..4], .little);
        } else {
            std.mem.writeInt(u32, buf[i..][0..4], reg(DATA).*, .little);
        }
    }
    if (!waitSet(INTERRUPT, int_data_done)) {
        err = "CMD53 did not end";
        return false;
    }
    reg(INTERRUPT).* = int_data_done;
    return true;
}
