//! The boards of `ztcl avr`: the MCU of each, its clock, its pin map,
//! and the pins that a script may not drive.
//!
//! A pin has the number of the Arduino core of the board, so a script
//! uses the numbers of the board's own pin diagram. Each pin maps to a
//! port and a bit. A port has three registers in the data space: PINx,
//! then DDRx, then PORTx. The pin table goes in the flash of a program,
//! three bytes for each pin: the address of PINx (two bytes) and the
//! mask of the bit.
//!
//! The port addresses, the vectors, and the registers of UART0, Timer0,
//! the ADC, and the EEPROM come from the data sheet of each MCU
//! (ATmega640/1280/1281/2560/2561, Microchip DS40002211; ATmega164A to
//! 1284P, DS40002070; ATmega328P, DS40002061). The pin maps follow the
//! pin diagrams of the Arduino Mega 2560, the Arduino Uno, and the
//! "standard" map of the ATmega1284P boards.
//!
//! A board of a 3D printer has heaters. The start code of such a board
//! drives each heater pin and fan pin low, and each enable pin of a
//! stepper driver high, before the script runs, and
//! the front end refuses a script that writes to one (`reserved`).
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const sim = @import("sim.zig");

/// A port: the data address of its PINx register.
pub const Port = enum(u16) {
    a = 0x20,
    b = 0x23,
    c = 0x26,
    d = 0x29,
    e = 0x2c,
    f = 0x2f,
    g = 0x32,
    h = 0x100,
    j = 0x103,
    k = 0x106,
    l = 0x109,
};

pub const Pin = struct { port: Port, bit: u3 };

/// An ST7920 display on its 3-wire serial bus: the pin numbers of CS,
/// the data (SID), and the clock (SCLK), on any ports.
/// The pins of a stepper driver: `ztcl::board::stepper NAME -axis y`.
/// The enable is active low.
pub const Axis = struct { name: []const u8, step: u8, dir: u8, enable: u8, invert_dir: bool = false };

pub const Lcd = struct { cs: u8, sid: u8, sclk: u8 };

/// The knob of a display: the two lines of its encoder and its button,
/// each with a pull-up; the button is low when pressed.
pub const Knob = struct { en1: u8, en2: u8, button: u8 };

fn p(port: Port, bit: u3) Pin {
    return .{ .port = port, .bit = bit };
}

/// A pin that the start code drives to `level`, and that a script may
/// not write. A stepper driver is off with its enable pin high.
/// A pin that a script may not drive. A script frees the pins of a
/// `group` with `ztcl::board::claim GROUP`; a pin with no group stays reserved.
/// A pin with a PWM output of a timer: fast PWM with 8 bits, at
/// 16 MHz / 64 / 256 = 976 Hz. A 16-bit timer runs in its 8-bit mode,
/// and `wide` says to write the high byte of its OCR.
pub const Pwm = struct {
    pin: u8,
    tccra: u16,
    tccrb: u16,
    ocr: u16,
    wide: bool,
    /// The COM bit of the channel in TCCRnA: bit 7 for A, 5 for B, 3 for C.
    com: u8,
    /// The WGM bits of TCCRnA, and the value of TCCRnB with the prescale.
    wgm_a: u8,
    b_val: u8,
};

fn t2(pin: u8, ch: u8) Pwm {
    return .{ .pin = pin, .tccra = 0xb0, .tccrb = 0xb1, .ocr = if (ch == 'A') 0xb3 else 0xb4, .wide = false, .com = if (ch == 'A') 0x80 else 0x20, .wgm_a = 0x03, .b_val = 0x04 };
}

fn t16(pin: u8, base: u16, ch: u8) Pwm {
    const i: u16 = ch - 'A';
    return .{ .pin = pin, .tccra = base, .tccrb = base + 1, .ocr = base + 8 + 2 * i, .wide = true, .com = @as(u8, 0x80) >> @intCast(2 * i), .wgm_a = 0x01, .b_val = 0x0b };
}

/// The PWM pins of the Mega: timers 2 to 5. Timer 0 counts the
/// milliseconds and timer 1 runs the steppers.
const mega_pwm = [_]Pwm{
    t2(10, 'A'),         t2(9, 'B'),
    t16(5, 0x90, 'A'),   t16(2, 0x90, 'B'),
    t16(3, 0x90, 'C'),   t16(6, 0xa0, 'A'),
    t16(7, 0xa0, 'B'),   t16(8, 0xa0, 'C'),
    t16(46, 0x120, 'A'), t16(45, 0x120, 'B'),
    t16(44, 0x120, 'C'),
};

const uno_pwm = [_]Pwm{ t2(11, 'A'), t2(3, 'B') };

pub const Reserved = struct { pin: u8, what: []const u8, level: u1 = 0, group: ?[]const u8 = null };

pub const Board = struct {
    name: []const u8,
    what: []const u8,
    mcu: sim.Mcu,
    /// The clock in Hz.
    f_cpu: u32 = 16_000_000,
    /// The speed of UART0.
    baud: u32 = 115200,
    pins: []const Pin,
    /// The ADC channel of the first analog pin, A0, and the count.
    analog_first: u8,
    analog_count: u8,
    reserved: []const Reserved = &.{},
    /// The ADCSRB register, for the channels from 8 (MUX5), or 0.
    adcsrb: u16 = 0,
    /// The display of the board, or null.
    lcd: ?Lcd = null,
    knob: ?Knob = null,
    axes: []const Axis = &.{},
    pwm: []const Pwm = &.{},
    /// The data address of the last byte of SRAM, RAMEND.
    pub fn ramEnd(self: *const Board) u16 {
        return @intCast(self.mcu.data_size - 1);
    }

    pub fn isReserved(self: *const Board, pin: u32) ?Reserved {
        for (self.reserved) |r| if (r.pin == pin) return r;
        return null;
    }

    /// The UBRR0 value for `baud` with U2X0 set: f / (8 * baud) - 1,
    /// rounded to the nearest.
    pub fn ubrr(self: *const Board) u16 {
        const div = 8 * self.baud;
        return @intCast((self.f_cpu + div / 2) / div - 1);
    }
};

/// The pins of the Arduino Mega 2560, 0 to 69.
pub const mega_pins = [_]Pin{
    p(.e, 0), p(.e, 1), p(.e, 4), p(.e, 5), p(.g, 5), p(.e, 3), p(.h, 3), p(.h, 4), // 0-7
    p(.h, 5), p(.h, 6), p(.b, 4), p(.b, 5), p(.b, 6), p(.b, 7), p(.j, 1), p(.j, 0), // 8-15
    p(.h, 1), p(.h, 0), p(.d, 3), p(.d, 2), p(.d, 1), p(.d, 0), p(.a, 0), p(.a, 1), // 16-23
    p(.a, 2), p(.a, 3), p(.a, 4), p(.a, 5), p(.a, 6), p(.a, 7), p(.c, 7), p(.c, 6), // 24-31
    p(.c, 5), p(.c, 4), p(.c, 3), p(.c, 2), p(.c, 1), p(.c, 0), p(.d, 7), p(.g, 2), // 32-39
    p(.g, 1), p(.g, 0), p(.l, 7), p(.l, 6), p(.l, 5), p(.l, 4), p(.l, 3), p(.l, 2), // 40-47
    p(.l, 1), p(.l, 0), p(.b, 3), p(.b, 2), p(.b, 1), p(.b, 0), p(.f, 0), p(.f, 1), // 48-55
    p(.f, 2), p(.f, 3), p(.f, 4), p(.f, 5), p(.f, 6), p(.f, 7), p(.k, 0), p(.k, 1), // 56-63
    p(.k, 2), p(.k, 3), p(.k, 4), p(.k, 5), p(.k, 6), p(.k, 7), // 64-69
};

/// The pins of the Arduino Uno, 0 to 19.
pub const uno_pins = [_]Pin{
    p(.d, 0), p(.d, 1), p(.d, 2), p(.d, 3), p(.d, 4), p(.d, 5), p(.d, 6), p(.d, 7),
    p(.b, 0), p(.b, 1), p(.b, 2), p(.b, 3), p(.b, 4), p(.b, 5), p(.c, 0), p(.c, 1),
    p(.c, 2), p(.c, 3), p(.c, 4), p(.c, 5),
};

/// The "standard" map of the ATmega1284P, 0 to 31.
pub const m1284_pins = [_]Pin{
    p(.b, 0), p(.b, 1), p(.b, 2), p(.b, 3), p(.b, 4), p(.b, 5), p(.b, 6), p(.b, 7),
    p(.d, 0), p(.d, 1), p(.d, 2), p(.d, 3), p(.d, 4), p(.d, 5), p(.d, 6), p(.d, 7),
    p(.c, 0), p(.c, 1), p(.c, 2), p(.c, 3), p(.c, 4), p(.c, 5), p(.c, 6), p(.c, 7),
    p(.a, 7), p(.a, 6), p(.a, 5), p(.a, 4), p(.a, 3), p(.a, 2), p(.a, 1), p(.a, 0),
};

pub const mega2560: Board = .{
    .name = "mega2560",
    .what = "Arduino Mega 2560 and boards with its pin map",
    .mcu = sim.atmega2560,
    .pins = &mega_pins,
    .pwm = &mega_pwm,
    .analog_first = 54,
    .analog_count = 16,
    .adcsrb = 0x7b,
};

/// The mainboard of the Creality CR-10 V3: an ATmega2560 at 16 MHz with
/// the pin map of the Mega and a USB serial chip on UART0: the Creality
/// board v2.5.2. The display and the knob come from the firmware of the
/// owner and work on the board. The heater, fan, and stepper pins come
/// from Marlin's pins_RAMPS.h and are not yet checked on this board:
/// check them before a run.
pub const cr10v3: Board = .{
    .name = "cr10v3",
    .what = "Creality CR-10 V3 mainboard (ATmega2560)",
    .mcu = sim.atmega2560,
    .pins = &mega_pins,
    .pwm = &mega_pwm,
    .analog_first = 54,
    .analog_count = 16,
    .adcsrb = 0x7b,
    // The stock display of Creality: an ST7920 in serial mode, with CS
    // on PH1, the data on PH0, and the clock on PA1.
    .lcd = .{ .cs = 16, .sid = 17, .sclk = 23 },
    // The knob of the display: PC4, PC6, and the button on PC2; 20
    // clicks a turn, 4 changes of the lines a click, as measured on the
    // owner's board.
    .knob = .{ .en1 = 33, .en2 = 31, .button = 35 },
    // The drivers of the Creality board v2.5.2, from the owner's
    // firmware.
    .axes = &.{
        .{ .name = "x", .step = 54, .dir = 55, .enable = 38 },
        .{ .name = "y", .step = 60, .dir = 61, .enable = 56 },
        .{ .name = "z", .step = 46, .dir = 48, .enable = 62, .invert_dir = true },
        .{ .name = "e", .step = 26, .dir = 28, .enable = 24, .invert_dir = true },
    },
    .reserved = &.{
        .{ .pin = 10, .what = "the heater of the hot end" },
        .{ .pin = 8, .what = "the heater of the bed" },
        .{ .pin = 9, .what = "the part fan", .group = "fan" },
        .{ .pin = 7, .what = "the fan of the hot end", .group = "fan" },
        .{ .pin = 38, .what = "the enable of the X stepper", .level = 1, .group = "stepper" },
        .{ .pin = 56, .what = "the enable of the Y stepper", .level = 1, .group = "stepper" },
        .{ .pin = 62, .what = "the enable of the Z stepper", .level = 1, .group = "stepper" },
        .{ .pin = 24, .what = "the enable of the extruder stepper", .level = 1, .group = "stepper" },
        .{ .pin = 54, .what = "the step of the X stepper", .group = "stepper" },
        .{ .pin = 60, .what = "the step of the Y stepper", .group = "stepper" },
        .{ .pin = 46, .what = "the step of the Z stepper", .group = "stepper" },
        .{ .pin = 26, .what = "the step of the extruder stepper", .group = "stepper" },
        .{ .pin = 16, .what = "the CS of the display", .group = "lcd" },
        .{ .pin = 17, .what = "the data of the display", .group = "lcd" },
        .{ .pin = 23, .what = "the clock of the display", .group = "lcd" },
    },
};

pub const uno: Board = .{
    .name = "uno",
    .what = "Arduino Uno and boards with its pin map (ATmega328P)",
    .mcu = sim.atmega328p,
    .pins = &uno_pins,
    .pwm = &uno_pwm,
    .analog_first = 14,
    .analog_count = 6,
};

pub const m1284p: Board = .{
    .name = "m1284p",
    .what = "ATmega1284P boards with the standard pin map",
    .mcu = sim.atmega1284p,
    .pins = &m1284_pins,
    .analog_first = 24,
    .analog_count = 8,
};

pub const all = [_]*const Board{ &mega2560, &cr10v3, &uno, &m1284p };

pub fn find(name: []const u8) ?*const Board {
    for (all) |b| if (std.mem.eql(u8, b.name, name)) return b;
    // The MCU names give the board with its pin map.
    if (std.mem.eql(u8, name, "atmega2560")) return &mega2560;
    if (std.mem.eql(u8, name, "atmega328p")) return &uno;
    if (std.mem.eql(u8, name, "atmega1284p")) return &m1284p;
    return null;
}

/// The I/O registers that the runtime uses, as data addresses. They are
/// the same on each MCU of `all`.
pub const reg = struct {
    pub const GPIOR0 = 0x3e;
    pub const GPIOR1 = 0x4a;
    pub const GPIOR2 = 0x4b;
    pub const EECR = 0x3f;
    pub const EEDR = 0x40;
    pub const EEARL = 0x41;
    pub const EEARH = 0x42;
    pub const TIFR0 = 0x35;
    pub const TCCR0A = 0x44;
    pub const TCCR0B = 0x45;
    pub const TCNT0 = 0x46;
    pub const OCR0A = 0x47;
    pub const TIMSK0 = 0x6e;
    pub const ADCL = 0x78;
    pub const ADCH = 0x79;
    pub const ADCSRA = 0x7a;
    pub const ADMUX = 0x7c;
    pub const UCSR0A = 0xc0;
    pub const UCSR0B = 0xc1;
    pub const UCSR0C = 0xc2;
    pub const UBRR0L = 0xc4;
    pub const UBRR0H = 0xc5;
    pub const TCCR1A = 0x80;
    pub const TCCR1B = 0x81;
    pub const OCR1AL = 0x88;
    pub const OCR1AH = 0x89;
    pub const TIMSK1 = 0x6f;
    pub const UDR0 = 0xc6;
};

test "the pin maps" {
    try std.testing.expectEqual(@as(usize, 70), mega_pins.len);
    try std.testing.expectEqual(Pin{ .port = .b, .bit = 7 }, mega_pins[13]);
    try std.testing.expectEqual(Pin{ .port = .f, .bit = 0 }, mega_pins[54]);
    try std.testing.expectEqual(Pin{ .port = .b, .bit = 5 }, uno_pins[13]);
    try std.testing.expectEqual(@as(u16, 16), mega2560.ubrr());
    try std.testing.expect(cr10v3.isReserved(10) != null);
    try std.testing.expect(cr10v3.isReserved(13) == null);
    try std.testing.expectEqual(&cr10v3, find("cr10v3").?);
}
