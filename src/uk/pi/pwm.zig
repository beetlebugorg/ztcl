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

const std = @import("std");
const board = @import("board.zig");
const bus = @import("../bus.zig");

const gpio: bus.Bus = .{ .base = board.peri_base + 0x20_0000 };
const pwm: bus.Bus = .{ .base = board.peri_base + 0x20_c000 };
const cm: bus.Bus = .{ .base = board.peri_base + 0x10_1000 };
const pw: u32 = 0x5a00_0000;

const CTL = 0x00;
const RNG1 = 0x10;
const DAT1 = 0x14;
const CM_CTL = 0xa0;
const CM_DIV = 0xa4;

var on = false;

/// Class servo: the state of the PWM.
pub fn status() []const u8 {
    return if (on) "pwm on GPIO 18, 50 Hz" else "pwm off";
}

/// Starts the PWM on GPIO 18 for a servo.
pub fn initServo() void {
    // GPIO 18 to ALT5 (PWM0): GPFSEL1, bits 24 to 26, value 2.
    gpio.setField(0x04, 24, 3, 2);
    // The PWM off, then its clock: off, wait until it stops (BUSY, bit
    // 7), divisor, on.
    pwm.write(CTL, 0);
    bus.sleepUs(10);
    cm.write(CM_CTL, pw | 1);
    _ = cm.waitField(CM_CTL, 7, 1, 0, 10_000);
    cm.write(CM_DIV, pw | (19 << 12) | 819);
    cm.write(CM_CTL, pw | (1 << 9) | 1);
    cm.write(CM_CTL, pw | (1 << 9) | (1 << 4) | 1);
    bus.sleepUs(100);
    pwm.write(RNG1, 20_000);
    pwm.write(DAT1, 1500);
    bus.sleepUs(10);
    // Channel 1 on (PWEN1), mark-space mode (MSEN1).
    pwm.write(CTL, (1 << 0) | (1 << 7));
    on = true;
}

/// Turns the servo to `deg` (0 to 180).
pub fn servo(deg: f32) void {
    if (!on) initServo();
    const d = @min(@max(deg, 0), 180);
    pwm.write(DAT1, @intFromFloat(500 + d * (2000.0 / 180.0)));
}

test "the servo starts the clock, then turns to an angle" {
    bus.fake.reset();
    defer bus.fake.reset();
    on = false;
    defer on = false;
    servo(90);
    var buf: [16]bus.Fake.Op = undefined;
    const w = bus.fake.writes(&buf);
    const P = pwm.base;
    const C = cm.base;
    const want = [_][2]usize{
        .{ gpio.base + 0x04, 2 << 24 },
        .{ P + CTL, 0 },
        .{ C + CM_CTL, pw | 1 },
        .{ C + CM_DIV, pw | (19 << 12) | 819 },
        .{ C + CM_CTL, pw | (1 << 9) | 1 },
        .{ C + CM_CTL, pw | (1 << 9) | (1 << 4) | 1 },
        .{ P + RNG1, 20_000 },
        .{ P + DAT1, 1500 },
        .{ P + CTL, (1 << 0) | (1 << 7) },
        .{ P + DAT1, 1500 },
    };
    try std.testing.expectEqual(want.len, w.len);
    for (want, w) |x, op| {
        try std.testing.expectEqual(x[0], op.addr);
        try std.testing.expectEqual(@as(u32, @intCast(x[1])), op.value);
    }
}
