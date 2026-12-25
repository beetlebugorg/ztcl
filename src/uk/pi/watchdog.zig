//! The watchdog of the BCM2710 (the power manager at 0x100000 of the
//! peripherals): the board resets when nothing sets the timer again.
//!
//! A board with no keyboard and no cable to the host is lost when a new
//! kernel hangs. With the watchdog, the firmware then starts the image
//! of the card again, and the host can send the next kernel. The core of
//! the Wi-Fi turns it on when the chip answers, and calls `tick` in its
//! loops. It sets the timer again only while core 0 calls `beat`, so a
//! hang of core 0 also resets the board. A board with no Wi-Fi chip, and
//! the emulator, never turn it on. A new image that came over the Wi-Fi
//! gets a timer that runs (`handOver`), and one with no firmware of the
//! Wi-Fi stops it, as it has no core that calls `tick`.
//!
//! A register takes the password 0x5a in the top byte of each write. The
//! timer counts down at 65,536 Hz, with 20 bits: 15 s here.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const board = @import("board.zig");
const bus = @import("../bus.zig");

const password: u32 = 0x5a00_0000;
/// The reset kind of RSTC, and its value for a full reset.
const config_mask: u32 = 0x30;
const full_reset: u32 = 0x20;

/// The power manager: RSTC, the reset control, and WDOG, the timer.
const pm: bus.Bus = .{ .base = board.peri_base + 0x10_0000 };
const RSTC = 0x1c;
const WDOG = 0x24;

/// The count of the timer for S seconds, at most its 20 bits.
fn count(s: u32) u32 {
    return @min(s * 65_536, 0xf_ffff);
}

const seconds = 15;
/// Core 0 can load a large script for this time with no `beat`.
const quiet_us = 120_000_000;

var on = std.atomic.Value(bool).init(false);

/// Class watchdog: whether the timer runs.
pub fn status() []const u8 {
    return if (on.load(.acquire)) "watchdog on, 15 s" else "watchdog off";
}
var beats = std.atomic.Value(u32).init(0);
var seen: u32 = 0;
var seen_at: i64 = 0;

fn set(time: u32) void {
    pm.write(WDOG, password | time);
    pm.write(RSTC, password | (pm.read(RSTC) & 0x00ff_ffff & ~config_mask) | full_reset);
}

/// Turns the watchdog on.
pub fn start() void {
    seen_at = bus.nowUs();
    on.store(true, .release);
    set(count(seconds));
}

pub fn stop() void {
    on.store(false, .release);
    pm.write(RSTC, password | (pm.read(RSTC) & 0x00ff_ffff & ~config_mask));
}

pub fn running() bool {
    return on.load(.acquire);
}

/// Core 0 works: its main loop calls this.
pub fn beat() void {
    _ = beats.fetchAdd(1, .release);
}

/// Sets the timer again while core 0 works. The core of the Wi-Fi calls it.
pub fn tick() void {
    if (!running()) return;
    const now = bus.nowUs();
    const b = beats.load(.acquire);
    if (b != seen) {
        seen = b;
        seen_at = now;
    }
    if (now - seen_at < quiet_us) set(count(seconds));
}

/// The start of a new kernel, before it leaves the old one or right
/// after: the full time again, when the watchdog was on.
pub fn handOver() void {
    if (running() or pm.read(RSTC) & config_mask == full_reset) set(count(seconds));
}

/// Resets the board now.
pub fn reset() noreturn {
    set(10);
    while (true) asm volatile ("wfe");
}

test "the timer has 20 bits" {
    try std.testing.expectEqual(@as(u32, 983_040), count(seconds));
    try std.testing.expectEqual(@as(u32, 0xf_ffff), count(16));
}

test "the watchdog sets its timer only while core 0 beats" {
    bus.fake.reset();
    defer bus.fake.reset();
    defer on.store(false, .release);
    const W = pm.base + WDOG;
    start();
    try std.testing.expectEqual(password | count(seconds), bus.fake.regs.get(W).?);
    try std.testing.expectEqual(full_reset, bus.fake.regs.get(pm.base + RSTC).? & config_mask);
    // A tick in the quiet time sets the timer again.
    bus.fake.set(W, 0);
    tick();
    try std.testing.expectEqual(password | count(seconds), bus.fake.regs.get(W).?);
    // With no beat past the quiet time, a tick leaves the timer to run out.
    bus.fake.set(W, 0);
    bus.fake.now += quiet_us + 1;
    tick();
    try std.testing.expectEqual(@as(u32, 0), bus.fake.regs.get(W).?);
    // A beat starts the quiet time again.
    beat();
    tick();
    try std.testing.expectEqual(password | count(seconds), bus.fake.regs.get(W).?);
    stop();
    try std.testing.expectEqual(@as(u32, 0), bus.fake.regs.get(pm.base + RSTC).? & config_mask);
}

test "a stop ends the timer that the image before started (#2655)" {
    bus.fake.reset();
    defer bus.fake.reset();
    const RST = pm.base + RSTC;
    bus.fake.set(RST, full_reset);
    try std.testing.expect(!running());
    handOver();
    try std.testing.expectEqual(password | count(seconds), bus.fake.regs.get(pm.base + WDOG).?);
    stop();
    try std.testing.expectEqual(@as(u32, 0), bus.fake.regs.get(RST).? & config_mask);
}
