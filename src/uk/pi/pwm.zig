//! The hardware PWM of the Pi Zero 2 W on GPIO 18 (PWM0, ALT5), set up
//! for a hobby servo such as the MG90S: a period of 20 ms (50 Hz) and a
//! pulse of 500 to 2500 us for 0 to 180 degrees.
//!
//! The clock manager gives the PWM a clock of 1 MHz from the crystal of
//! 19.2 MHz (a divisor of 19.2: 19 and 819/4096), so one count is 1 us.
//! Channel 1 runs in mark-space mode with a range of 20000 counts; the
//! data register is the width of the pulse in us. The PWM runs on its
//! own: a change of the angle is one write.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const board = @import("board.zig");
const timer = @import("../a64/timer.zig");

const gpio = board.peri_base + 0x20_0000;
const pwm = board.peri_base + 0x20_c000;
const cm = board.peri_base + 0x10_1000;
const pw: u32 = 0x5a00_0000;

const CTL = 0x00;
const RNG1 = 0x10;
const DAT1 = 0x14;

fn r(addr: usize) *volatile u32 {
    return @ptrFromInt(addr);
}

fn waitUs(us: i64) void {
    const t0 = timer.monoNow(null);
    while (timer.monoNow(null) - t0 < us) {}
}

var on = false;

/// Starts the PWM on GPIO 18 for a servo.
pub fn initServo() void {
    // GPIO 18 to ALT5 (PWM0): GPFSEL1, bits 24 to 26, value 2.
    var sel = r(gpio + 0x04).*;
    sel &= ~(@as(u32, 7) << 24);
    sel |= @as(u32, 2) << 24;
    r(gpio + 0x04).* = sel;
    // The PWM off, then its clock: off, wait, divisor, on.
    r(pwm + CTL).* = 0;
    waitUs(10);
    r(cm + 0xa0).* = pw | 1;
    const t0 = timer.monoNow(null);
    while (r(cm + 0xa0).* & (1 << 7) != 0 and timer.monoNow(null) - t0 < 10_000) {}
    r(cm + 0xa4).* = pw | (19 << 12) | 819;
    r(cm + 0xa0).* = pw | (1 << 9) | 1;
    r(cm + 0xa0).* = pw | (1 << 9) | (1 << 4) | 1;
    waitUs(100);
    r(pwm + RNG1).* = 20_000;
    r(pwm + DAT1).* = 1500;
    waitUs(10);
    // Channel 1 on (PWEN1), mark-space mode (MSEN1).
    r(pwm + CTL).* = (1 << 0) | (1 << 7);
    on = true;
}

/// Turns the servo to `deg` (0 to 180).
pub fn servo(deg: f32) void {
    if (!on) initServo();
    const d = @min(@max(deg, 0), 180);
    r(pwm + DAT1).* = @intFromFloat(500 + d * (2000.0 / 180.0));
}
