//! The motion of the AVR back end: the steppers and the encoders that a
//! script makes (`ztcl::board::stepper`, `ztcl::board::encoder`), run in
//! the background by the interrupt of a match of Timer1, `rate` times a
//! second, while the script goes on.
//!
//! A stepper has its state in the SRAM: the place, the target, the
//! speed in steps a tick with 24 bits of fraction, the sum of the speed
//! (a step each time it passes 1), the steps that a stop takes, the
//! ticks since the last step, and the way. Each tick, a stepper at rest
//! with a target elsewhere takes the way of the target and turns its
//! driver on. A stepper on the way to its target speeds up by the
//! acceleration up to the top speed while the steps to the target are
//! more than the steps of a stop, else it slows down; one that moves
//! away from its target slows down, and at rest takes the new way. The
//! steps of a stop count up with each step of a speed-up and down with
//! each step of a slow-down, so the profile is a trapezoid with no
//! multiplication, and a new target in the middle of a move bends the
//! profile with no stop. The step pin goes high at a step and low at the
//! start of the next tick, a pulse of one tick. With `idle_ticks`, the
//! driver turns off that many ticks after the last step.
//!
//! An encoder is read at each tick: the two lines give a place from 0 to
//! 3 in the order of the gray code, and a change of 3 or 1 is a quarter
//! of a click up or down. Up is A ahead of B: from both high, A falls
//! first. The button reads 1 press at each fall from
//! high to low, with 30 ms of rest after each change against bounce.
//!
//! The script reads and writes the state with the interrupts off, so it
//! never sees half of a value.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const rt_mod = @import("rt.zig");
const enc = @import("enc.zig");
const reg = @import("board.zig").reg;
const Rt = rt_mod.Rt;
const Error = enc.Error;
const Label = enc.Label;

/// The ticks a second.
pub const rate = 20_000;

/// A pin: the data addresses of its PIN, DDR, and PORT registers are
/// `pin`, `pin + 1`, and `pin + 2`.
pub const Pin = struct { pin: u16, bit: u3 };

pub const Stepper = struct {
    step: Pin,
    dir: Pin,
    enable: ?Pin,
    invert_dir: bool,
    /// The top speed and the acceleration in steps a tick and steps a
    /// tick a tick, with 24 bits of fraction.
    vmax: u32,
    accel: u32,
    idle_ticks: u32,
    /// The data address of the state.
    base: u16,

    pub const size = 28;
    pub const pos = 0;
    pub const target = 4;
    pub const v = 8;
    pub const acc = 12;
    pub const stop = 16;
    pub const idle = 20;
    pub const way = 24;
};

pub const Encoder = struct {
    a: Pin,
    b: Pin,
    button: ?Pin,
    /// The changes of the lines a click: 2 or 4, as a shift of 1 or 2.
    shift: u2 = 2,
    base: u16,

    pub const size = 12;
    /// Quarters of a click.
    pub const count = 0;
    pub const phase = 4;
    pub const pressed = 5;
    pub const last = 6;
    pub const rest = 8;
    /// The ticks of rest of the button after a change.
    pub const rest_ticks = rate * 30 / 1000;
};

pub const Motion = struct {
    steppers: []const Stepper = &.{},
    encoders: []const Encoder = &.{},
};

fn port(p: Pin) u16 {
    return p.pin + 2;
}

fn ld32(rt: *Rt, r: u8, addr: u16) Error!void {
    for (0..4) |i| try rt.e(.lds, .{ .a = @intCast(r + i), .k = addr + @as(u16, @intCast(i)) });
}

fn st32(rt: *Rt, addr: u16, r: u8) Error!void {
    for (0..4) |i| try rt.e(.sts, .{ .a = @intCast(r + i), .k = addr + @as(u16, @intCast(i)) });
}

/// Writes 4 zero bytes from r1.
fn zero32(rt: *Rt, addr: u16) Error!void {
    for (0..4) |i| try rt.e(.sts, .{ .a = 1, .k = addr + @as(u16, @intCast(i)) });
}

fn ldk32(rt: *Rt, r: u8, k: u32) Error!void {
    for (0..4) |i| try rt.ldi(@intCast(r + i), k >> @intCast(8 * i));
}

fn add32(rt: *Rt, x: u8, y: u8) Error!void {
    try rt.e(.add, .{ .a = x, .b = y });
    for (1..4) |i| try rt.e(.adc, .{ .a = @intCast(x + i), .b = @intCast(y + i) });
}

fn sub32(rt: *Rt, x: u8, y: u8) Error!void {
    try rt.e(.sub, .{ .a = x, .b = y });
    for (1..4) |i| try rt.e(.sbc, .{ .a = @intCast(x + i), .b = @intCast(y + i) });
}

/// The flags of x - y.
fn cp32(rt: *Rt, x: u8, y: u8) Error!void {
    try rt.e(.cp, .{ .a = x, .b = y });
    for (1..4) |i| try rt.e(.cpc, .{ .a = @intCast(x + i), .b = @intCast(y + i) });
}

/// Z set when r..r+3 are 0. Uses r0.
fn isZero(rt: *Rt, r: u8) Error!void {
    try rt.e(.mov, .{ .a = 0, .b = r });
    for (1..4) |i| try rt.e(.@"or", .{ .a = 0, .b = @intCast(r + i) });
}

fn inc32(rt: *Rt, r: u8) Error!void {
    try rt.e(.subi, .{ .a = r, .k = 0xff });
    for (1..4) |i| try rt.e(.sbci, .{ .a = @intCast(r + i), .k = 0xff });
}

fn dec32(rt: *Rt, r: u8) Error!void {
    try rt.e(.subi, .{ .a = r, .k = 1 });
    for (1..4) |i| try rt.e(.sbci, .{ .a = @intCast(r + i), .k = 0 });
}

fn neg32(rt: *Rt, r: u8) Error!void {
    for ([_]u8{ 3, 2, 1 }) |i| try rt.e(.com, .{ .a = r + i });
    try rt.e(.neg, .{ .a = r });
    for (1..4) |i| try rt.e(.sbci, .{ .a = @intCast(r + i), .k = 0xff });
}

/// A jump to `l` when `flag` is `set`, with the reach of rjmp.
fn jumpIf(rt: *Rt, flag: enc.Flag, set: bool, l: Label) Error!void {
    const skip = try rt.a.newLabel();
    try rt.br(if (set) .brbc else .brbs, flag, skip);
    try rt.a.branch(.rjmp, 0, l);
    rt.a.bind(skip);
}

fn jump(rt: *Rt, l: Label) Error!void {
    try rt.a.branch(.rjmp, 0, l);
}

/// The setup in the start code, before the interrupts go on: the pins,
/// the state, and Timer1 in CTC mode at `rate`.
pub fn start(rt: *Rt, m: Motion, f_cpu: u32) Error!void {
    for (m.steppers) |s| {
        for ([_]?Pin{ s.step, s.dir, s.enable }) |o| if (o) |p| {
            // The enable is active low: the driver starts off.
            try rt.setBit(port(p), p.bit, s.enable != null and p.pin == s.enable.?.pin and p.bit == s.enable.?.bit);
            try rt.setBit(p.pin + 1, p.bit, true);
        };
    }
    for (m.encoders) |x| {
        for ([_]?Pin{ x.a, x.b, x.button }) |o| if (o) |p| {
            try rt.setBit(p.pin + 1, p.bit, false);
            try rt.setBit(port(p), p.bit, true);
        };
        try rt.ldi(24, 1);
        try rt.e(.sts, .{ .a = 24, .k = x.base + Encoder.last });
        // The phase of the lines at rest, high and high.
        try rt.ldi(24, 2);
        try rt.e(.sts, .{ .a = 24, .k = x.base + Encoder.phase });
    }
    const top = f_cpu / rate - 1;
    try rt.e(.sts, .{ .a = 1, .k = reg.TCCR1A });
    try rt.ldi(24, top >> 8);
    try rt.e(.sts, .{ .a = 24, .k = reg.OCR1AH });
    try rt.ldi(24, top);
    try rt.e(.sts, .{ .a = 24, .k = reg.OCR1AL });
    // WGM12: CTC; CS10: the clock with no prescaler.
    try rt.ldi(24, 0x09);
    try rt.e(.sts, .{ .a = 24, .k = reg.TCCR1B });
    try rt.ldi(24, 0x02);
    try rt.e(.sts, .{ .a = 24, .k = reg.TIMSK1 });
}

const saved = [_]u8{ 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 30, 31 };

/// The interrupt of Timer1.
pub fn isr(rt: *Rt, m: Motion) Error!void {
    try rt.e(.push, .{ .a = 0 });
    try rt.e(.in, .{ .a = 0, .k = 0x3f });
    try rt.e(.push, .{ .a = 0 });
    try rt.e(.push, .{ .a = 1 });
    try rt.e(.eor, .{ .a = 1, .b = 1 });
    for (saved) |r| try rt.e(.push, .{ .a = r });
    // The end of the step pulses of the last tick.
    for (m.steppers) |s| try rt.setBit(port(s.step), s.step.bit, false);
    for (m.steppers) |s| try stepper(rt, s);
    for (m.encoders) |x| try encoder(rt, x);
    var i = saved.len;
    while (i > 0) {
        i -= 1;
        try rt.e(.pop, .{ .a = saved[i] });
    }
    try rt.e(.pop, .{ .a = 1 });
    try rt.e(.pop, .{ .a = 0 });
    try rt.e(.out, .{ .a = 0, .k = 0x3f });
    try rt.e(.pop, .{ .a = 0 });
    try rt.e(.reti, .{});
}

/// One tick of a stepper. The speed is in r16..r19, the steps to the
/// target in r24..r27, the way in r31 (1 or 0xff), and the phase in r30:
/// 1 a speed-up, 0 the top speed, 2 a slow-down.
fn stepper(rt: *Rt, s: Stepper) Error!void {
    const a = rt.a;
    const b = s.base;
    const moving = try a.newLabel();
    const have = try a.newLabel();
    const idle = try a.newLabel();
    const accel = try a.newLabel();
    const decel = try a.newLabel();
    const rest = try a.newLabel();
    const vdone = try a.newLabel();
    const nostep = try a.newLabel();
    const end = try a.newLabel();

    try ld32(rt, 16, b + Stepper.v);
    try isZero(rt, 16);
    try jumpIf(rt, .z, false, moving);
    // At rest: the way of the target, or idle.
    try ld32(rt, 20, b + Stepper.pos);
    try ld32(rt, 24, b + Stepper.target);
    try sub32(rt, 24, 20);
    try isZero(rt, 24);
    try jumpIf(rt, .z, true, idle);
    try rt.ldi(31, 1);
    try rt.e(.sbrc, .{ .a = 27, .b = 7 });
    try rt.ldi(31, 0xff);
    try rt.e(.sts, .{ .a = 31, .k = b + Stepper.way });
    const back = try a.newLabel();
    const dir_done = try a.newLabel();
    try rt.e(.sbrc, .{ .a = 27, .b = 7 });
    try jump(rt, back);
    try rt.setBit(port(s.dir), s.dir.bit, !s.invert_dir);
    try jump(rt, dir_done);
    a.bind(back);
    try rt.setBit(port(s.dir), s.dir.bit, s.invert_dir);
    a.bind(dir_done);
    if (s.enable) |p| try rt.setBit(port(p), p.bit, false);
    try jump(rt, have);

    a.bind(moving);
    try ld32(rt, 20, b + Stepper.pos);
    try ld32(rt, 24, b + Stepper.target);
    try sub32(rt, 24, 20);
    try rt.e(.lds, .{ .a = 31, .k = b + Stepper.way });

    a.bind(have);
    // The steps to the target in the way of the move: more than 0 when
    // the target is ahead.
    const ahead = try a.newLabel();
    try rt.e(.cpi, .{ .a = 31, .k = 0xff });
    try rt.br(.brbc, .z, ahead);
    try neg32(rt, 24);
    a.bind(ahead);
    try rt.e(.sbrc, .{ .a = 27, .b = 7 });
    try jump(rt, decel);
    try isZero(rt, 24);
    try jumpIf(rt, .z, true, decel);
    try ld32(rt, 20, b + Stepper.stop);
    try cp32(rt, 20, 24);
    try jumpIf(rt, .c, false, decel);

    a.bind(accel);
    try rt.ldi(30, 1);
    try ldk32(rt, 20, s.accel);
    try add32(rt, 16, 20);
    try ldk32(rt, 20, s.vmax);
    try cp32(rt, 16, 20);
    try jumpIf(rt, .c, true, vdone);
    try rt.e(.movw, .{ .a = 16, .b = 20 });
    try rt.e(.movw, .{ .a = 18, .b = 22 });
    try rt.ldi(30, 0);
    try jump(rt, vdone);

    a.bind(decel);
    try rt.ldi(30, 2);
    try ldk32(rt, 20, s.accel);
    try sub32(rt, 16, 20);
    try jumpIf(rt, .c, true, rest);
    try isZero(rt, 16);
    try jumpIf(rt, .z, true, rest);

    a.bind(vdone);
    try st32(rt, b + Stepper.v, 16);
    try ld32(rt, 20, b + Stepper.acc);
    try add32(rt, 20, 16);
    try rt.e(.cp, .{ .a = 23, .b = 1 });
    try jumpIf(rt, .z, true, nostep);
    // A step: the pin high, the place by the way.
    try rt.e(.eor, .{ .a = 23, .b = 23 });
    try st32(rt, b + Stepper.acc, 20);
    try rt.setBit(port(s.step), s.step.bit, true);
    try ld32(rt, 20, b + Stepper.pos);
    const minus = try a.newLabel();
    const moved = try a.newLabel();
    try rt.e(.cpi, .{ .a = 31, .k = 1 });
    try rt.br(.brbc, .z, minus);
    try inc32(rt, 20);
    try jump(rt, moved);
    a.bind(minus);
    try dec32(rt, 20);
    a.bind(moved);
    try st32(rt, b + Stepper.pos, 20);
    try zero32(rt, b + Stepper.idle);
    // The steps of a stop: up in a speed-up, down in a slow-down.
    const not_up = try a.newLabel();
    const counted = try a.newLabel();
    try ld32(rt, 24, b + Stepper.stop);
    try rt.e(.cpi, .{ .a = 30, .k = 1 });
    try rt.br(.brbc, .z, not_up);
    try inc32(rt, 24);
    try st32(rt, b + Stepper.stop, 24);
    try jump(rt, counted);
    a.bind(not_up);
    try rt.e(.cpi, .{ .a = 30, .k = 2 });
    try jumpIf(rt, .z, false, counted);
    try isZero(rt, 24);
    try jumpIf(rt, .z, true, counted);
    try dec32(rt, 24);
    try st32(rt, b + Stepper.stop, 24);
    a.bind(counted);
    // At the target with at most 1 step of a stop left: at rest.
    try ld32(rt, 24, b + Stepper.target);
    try cp32(rt, 20, 24);
    try jumpIf(rt, .z, false, end);
    try ld32(rt, 24, b + Stepper.stop);
    try rt.e(.@"or", .{ .a = 25, .b = 26 });
    try rt.e(.@"or", .{ .a = 25, .b = 27 });
    try jumpIf(rt, .z, false, end);
    try rt.e(.cpi, .{ .a = 24, .k = 2 });
    try jumpIf(rt, .c, false, end);

    a.bind(rest);
    try zero32(rt, b + Stepper.v);
    try zero32(rt, b + Stepper.acc);
    try zero32(rt, b + Stepper.stop);
    try jump(rt, end);

    a.bind(nostep);
    try st32(rt, b + Stepper.acc, 20);
    try jump(rt, end);

    a.bind(idle);
    if (s.idle_ticks != 0) {
        try ld32(rt, 20, b + Stepper.idle);
        try ldk32(rt, 24, s.idle_ticks);
        try cp32(rt, 20, 24);
        try jumpIf(rt, .c, false, end);
        try inc32(rt, 20);
        try st32(rt, b + Stepper.idle, 20);
        try cp32(rt, 20, 24);
        try jumpIf(rt, .z, false, end);
        if (s.enable) |p| try rt.setBit(port(p), p.bit, true);
    }
    a.bind(end);
}

/// One tick of an encoder.
fn encoder(rt: *Rt, x: Encoder) Error!void {
    const a = rt.a;
    const b = x.base;
    // The phase: a << 1 | (a ^ b), the order of the gray code.
    try rt.ldi(16, 0);
    try rt.ldi(18, 0);
    try rt.ldi(19, 1);
    try rt.in(17, x.a.pin);
    try rt.e(.sbrc, .{ .a = 17, .b = x.a.bit });
    try rt.ldi(16, 2);
    try rt.in(17, x.b.pin);
    try rt.e(.sbrc, .{ .a = 17, .b = x.b.bit });
    try rt.ldi(18, 1);
    try rt.e(.sbrc, .{ .a = 16, .b = 1 });
    try rt.e(.eor, .{ .a = 18, .b = 19 });
    try rt.e(.@"or", .{ .a = 16, .b = 18 });
    try rt.e(.lds, .{ .a = 17, .k = b + Encoder.phase });
    try rt.e(.sts, .{ .a = 16, .k = b + Encoder.phase });
    try rt.e(.sub, .{ .a = 16, .b = 17 });
    try rt.e(.andi, .{ .a = 16, .k = 3 });
    const up = try a.newLabel();
    const down = try a.newLabel();
    const counted = try a.newLabel();
    // A change of 3 is A ahead of B, a click up (clockwise on the knob of
    // the CR-10 V3, -a 33 -b 31); a change of 1 is B ahead, down.
    try rt.e(.cpi, .{ .a = 16, .k = 3 });
    try jumpIf(rt, .z, true, up);
    try rt.e(.cpi, .{ .a = 16, .k = 1 });
    try jumpIf(rt, .z, true, down);
    try jump(rt, counted);
    a.bind(up);
    try ld32(rt, 20, b + Encoder.count);
    try inc32(rt, 20);
    try st32(rt, b + Encoder.count, 20);
    try jump(rt, counted);
    a.bind(down);
    try ld32(rt, 20, b + Encoder.count);
    try dec32(rt, 20);
    try st32(rt, b + Encoder.count, 20);
    a.bind(counted);
    const btn = x.button orelse return;
    const free = try a.newLabel();
    const done = try a.newLabel();
    try rt.e(.lds, .{ .a = 24, .k = b + Encoder.rest });
    try rt.e(.lds, .{ .a = 25, .k = b + Encoder.rest + 1 });
    try rt.e(.mov, .{ .a = 0, .b = 24 });
    try rt.e(.@"or", .{ .a = 0, .b = 25 });
    try jumpIf(rt, .z, true, free);
    try rt.e(.sbiw, .{ .a = 24, .k = 1 });
    try rt.e(.sts, .{ .a = 24, .k = b + Encoder.rest });
    try rt.e(.sts, .{ .a = 25, .k = b + Encoder.rest + 1 });
    try jump(rt, done);
    a.bind(free);
    try rt.ldi(16, 0);
    try rt.in(17, btn.pin);
    try rt.e(.sbrc, .{ .a = 17, .b = btn.bit });
    try rt.ldi(16, 1);
    try rt.e(.lds, .{ .a = 18, .k = b + Encoder.last });
    try rt.e(.cp, .{ .a = 16, .b = 18 });
    try jumpIf(rt, .z, true, done);
    try rt.e(.sts, .{ .a = 16, .k = b + Encoder.last });
    try rt.ldi(24, Encoder.rest_ticks);
    try rt.ldi(25, Encoder.rest_ticks >> 8);
    try rt.e(.sts, .{ .a = 24, .k = b + Encoder.rest });
    try rt.e(.sts, .{ .a = 25, .k = b + Encoder.rest + 1 });
    try rt.e(.cp, .{ .a = 16, .b = 1 });
    try jumpIf(rt, .z, false, done);
    try rt.ldi(16, 1);
    try rt.e(.sts, .{ .a = 16, .k = b + Encoder.pressed });
    a.bind(done);
}

// ---- The methods, in the code of the script ----

fn cli(rt: *Rt) Error!void {
    try rt.e(.in, .{ .a = 0, .k = 0x3f });
    try rt.e(.bclr, .{ .b = 7 });
}

fn sei(rt: *Rt) Error!void {
    try rt.e(.out, .{ .a = 0, .k = 0x3f });
}

pub const Method = enum { moveto, move, position, target, busy, stop, zero, count, pressed, enc_zero };

/// The code of a method of the stepper or encoder at `base`. The
/// argument is in A; a result goes in A.
pub fn method(rt: *Rt, m: Method, base: u16, shift: u2) Error!void {
    switch (m) {
        .moveto => {
            try cli(rt);
            try st32(rt, base + Stepper.target, 22);
            try sei(rt);
        },
        .move => {
            try cli(rt);
            try ld32(rt, 18, base + Stepper.target);
            try add32(rt, 22, 18);
            try st32(rt, base + Stepper.target, 22);
            try sei(rt);
        },
        .position, .target => {
            try cli(rt);
            try ld32(rt, 22, base + @as(u16, if (m == .position) Stepper.pos else Stepper.target));
            try sei(rt);
        },
        .busy => {
            // 1 while the speed is not 0 or the place is not the target.
            try cli(rt);
            try ld32(rt, 22, base + Stepper.pos);
            try ld32(rt, 18, base + Stepper.target);
            for ([_]u8{ 26, 27, 30, 31 }, 0..) |r, i| try rt.e(.lds, .{ .a = r, .k = base + Stepper.v + @as(u16, @intCast(i)) });
            try sei(rt);
            try rt.e(.eor, .{ .a = 22, .b = 18 });
            for (1..4) |i| {
                try rt.e(.eor, .{ .a = @intCast(22 + i), .b = @intCast(18 + i) });
                try rt.e(.@"or", .{ .a = 22, .b = @intCast(22 + i) });
            }
            for ([_]u8{ 26, 27, 30, 31 }) |r| try rt.e(.@"or", .{ .a = 22, .b = r });
            try fromFlag(rt);
        },
        .stop => {
            // The target: the place now and the steps of a stop ahead.
            const a = rt.a;
            const set = try a.newLabel();
            const back = try a.newLabel();
            try cli(rt);
            try ld32(rt, 22, base + Stepper.pos);
            try ld32(rt, 18, base + Stepper.v);
            try isZeroKeep(rt, 18);
            try rt.br(.brbs, .z, set);
            try ld32(rt, 18, base + Stepper.stop);
            try rt.e(.lds, .{ .a = 26, .k = base + Stepper.way });
            try rt.e(.cpi, .{ .a = 26, .k = 1 });
            try rt.br(.brbc, .z, back);
            try add32(rt, 22, 18);
            try rt.a.branch(.rjmp, 0, set);
            a.bind(back);
            try sub32(rt, 22, 18);
            a.bind(set);
            try st32(rt, base + Stepper.target, 22);
            try sei(rt);
        },
        .zero => {
            try cli(rt);
            for ([_]u16{ Stepper.pos, Stepper.target, Stepper.v, Stepper.acc, Stepper.stop }) |o| try zero32(rt, base + o);
            try sei(rt);
        },
        .count => {
            // Whole clicks: the changes / 2 or 4, rounded down as in Tcl.
            try cli(rt);
            try ld32(rt, 22, base + Encoder.count);
            try sei(rt);
            for (0..shift) |_| {
                try rt.e(.asr, .{ .a = 25 });
                try rt.e(.ror, .{ .a = 24 });
                try rt.e(.ror, .{ .a = 23 });
                try rt.e(.ror, .{ .a = 22 });
            }
        },
        .pressed => {
            try cli(rt);
            try rt.e(.lds, .{ .a = 22, .k = base + Encoder.pressed });
            try rt.e(.sts, .{ .a = 1, .k = base + Encoder.pressed });
            try sei(rt);
            for (23..26) |r| try rt.e(.eor, .{ .a = @intCast(r), .b = @intCast(r) });
        },
        .enc_zero => {
            try cli(rt);
            try zero32(rt, base + Encoder.count);
            try sei(rt);
        },
    }
}

/// Z set when r..r+3 are 0, with r0 kept for the SREG.
fn isZeroKeep(rt: *Rt, r: u8) Error!void {
    try rt.e(.@"or", .{ .a = r, .b = r + 1 });
    try rt.e(.@"or", .{ .a = r, .b = r + 2 });
    try rt.e(.@"or", .{ .a = r, .b = r + 3 });
}

/// A = 1 when r22 is not 0, else 0.
fn fromFlag(rt: *Rt) Error!void {
    const z = try rt.a.newLabel();
    try rt.e(.cp, .{ .a = 22, .b = 1 });
    try rt.br(.brbs, .z, z);
    try rt.ldi(22, 1);
    rt.a.bind(z);
    for (23..26) |r| try rt.e(.eor, .{ .a = @intCast(r), .b = @intCast(r) });
}
