//! The runtime of a program of `ztcl avr`: the vectors, the start code,
//! the timer interrupt of `clock milliseconds`, and the routines that the code
//! of `compile.zig` calls. Each routine is machine code from `enc.zig`.
//! `Rt.label` gives the label of a routine and marks it as used, and
//! `Rt.emitUsed` writes each used routine, with the routines that it
//! calls, after the code of the procs.
//!
//! The registers follow one rule for the compiled code and for each
//! routine. An int is 32 bits in r22 (low) to r25 (A); a second operand
//! is in r18 to r21 (B). r1 is 0 at each call and each return. r28:r29
//! (Y) is the frame pointer, and a routine keeps it. Each other register
//! can change in a call.
//!
//! A stop has a code in r24 and the line of the script in r22:r23. The
//! stop routine writes the code to GPIOR0, sends "error: TEXT at line N"
//! on UART0, and sleeps with the interrupts off. The end of the script
//! sleeps the same way with GPIOR0 at 0. `sim.zig` stops the run at that
//! sleep, and the code tells the result.
//!
//! The division of Tcl rounds the quotient down, and the remainder has
//! the sign of the divisor (`expr.intOp`). `divmod` computes the
//! quotient and the remainder of the magnitudes, then gives them the
//! signs of Tcl. A result past 32 bits stops the program with code
//! `overflow`: an int of the board has 32 bits, where an int of Tcl has
//! no limit.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const font = @import("font.zig");
const enc = @import("enc.zig");
const board_mod = @import("board.zig");
const Board = board_mod.Board;
const reg = board_mod.reg;
const motion = @import("motion.zig");

const Asm = enc.Asm;
const Label = enc.Label;
const Error = enc.Error;

/// The codes of a stop, the values of GPIOR0.
pub const Code = enum(u8) {
    done = 0,
    overflow = 1,
    divide = 2,
    index = 3,
    stack = 4,
    pin = 5,
    channel = 6,
    eeprom = 7,
    shift = 8,
    irq = 9,
    reserved = 10,
    lcd = 11,
    lcd_xy = 12,
    pwm = 13,

    pub fn text(c: Code) []const u8 {
        return switch (c) {
            .done => "done",
            .overflow => "integer overflow",
            .divide => "divide by zero",
            .index => "array index out of range",
            .stack => "stack overflow",
            .pin => "no such pin",
            .channel => "no such ADC channel",
            .eeprom => "EEPROM address out of range",
            .shift => "negative shift argument",
            .irq => "unexpected interrupt",
            .reserved => "the pin is reserved on this board",
            .lcd => "no such place on the display: row 0 to 3, column 0 to 15",
            .lcd_xy => "no such pixel on the display: x 0 to 127, y 0 to 63",
            .pwm => "the duty of pwm is 0 to 255",
        };
    }
};

pub const Routine = enum {
    stop,
    done,
    put_byte,
    puts_flash,
    print_int,
    mul,
    divmod,
    div,
    mod,
    shl,
    shr,
    pin_mode,
    pin_write,
    pin_read,
    pin_toggle,
    pin_addr,
    pin_check,
    adc,
    millis,
    delay,
    uart_read,
    eeprom_read,
    eeprom_write,
    eeprom_addr,
    udivmod,
    neg_a,
    neg_b,
    lcd_init,
    lcd_char,
    lcd_send,
    lcd_bits,
    lcd_wait,
    lcd_waitn,
    lcd_addr,
    lcd_clear,
    lcd_goto,
    gfx_x,
    gfx_y,
    gfx_on,
    gfx_pixel,
    gfx_line,
    gfx_fill,
    gfx_show,
    gfx_cx,
    gfx_cy,
    gfx_plot,
    gfx_get,
    gfx_at,
    pwm_duty,
    gfx_char,
    motion_isr,
};

/// The pins of the display, on one port with an I/O address below 0x20
/// for sbi and cbi.
/// A line of the display: the data addresses of its PORT and DDR
/// registers, and its bit.
pub const LcdLine = struct { port: u16, ddr: u16, bit: u3 };
pub const LcdPins = struct { cs: LcdLine, sid: LcdLine, sclk: LcdLine };

/// The data of the flash: the pin table, the texts of the stops, and the
/// strings of `puts`. It goes after the vectors, so its byte addresses
/// are below 64 KB and `lpm` reads it.
pub const Data = struct {
    bytes: std.ArrayList(u8) = .empty,
    /// The byte address of `bytes[0]` in the flash.
    base: u32 = 0,

    /// Adds a NUL-terminated string. Returns its byte address.
    pub fn string(d: *Data, gpa: std.mem.Allocator, s: []const u8) !u32 {
        const at: u32 = @intCast(d.bytes.items.len);
        try d.bytes.appendSlice(gpa, s);
        try d.bytes.append(gpa, 0);
        return d.base + at;
    }
};

pub const Rt = struct {
    gpa: std.mem.Allocator,
    board: *const Board,
    a: *Asm,
    labels: [std.enums.values(Routine).len]?Label = @splat(null),
    done: [std.enums.values(Routine).len]bool = @splat(false),
    /// The data address of the 4 bytes of the millisecond counter.
    millis_addr: u16 = 0,
    /// The lowest address that the stack may reach.
    stack_limit: u16 = 0,
    /// The byte address of the pin table and of the table of stop texts.
    pin_table: u32 = 0,
    stop_texts: u32 = 0,
    /// The display, when the program uses it. GPIOR1 bit 0 sends the
    /// bytes of put_byte to it; GPIOR2 holds its column (bits 0 to 4)
    /// and its row (bits 5 and 6).
    lcd: ?LcdPins = null,
    /// The data address of the frame of the graphics: 64 rows of 16
    /// bytes, then 8 bytes with a bit for each changed row.
    gfx: u16 = 0,
    /// The program draws text in the graphics: the font goes in the data
    /// at the byte address `font`.
    text: bool = false,
    font: u32 = 0,
    /// The steppers and encoders of the script, run by Timer1.
    motion: ?motion.Motion = null,

    pub fn label(rt: *Rt, r: Routine) Error!Label {
        const i = @backingInt(r);
        if (rt.labels[i]) |l| return l;
        const l = try rt.a.newLabel();
        rt.labels[i] = l;
        return l;
    }

    /// Emits `call` to a routine.
    pub fn call(rt: *Rt, r: Routine) Error!void {
        try rt.a.branch(.call, 0, try rt.label(r));
    }

    /// Emits a stop with `code` at `line`.
    pub fn stopAt(rt: *Rt, code: Code, line: u32) Error!void {
        const a = rt.a;
        try a.emit(.ldi, .{ .a = 24, .k = @backingInt(code) });
        try a.emit(.ldi, .{ .a = 22, .k = @intCast(line & 0xff) });
        try a.emit(.ldi, .{ .a = 23, .k = @intCast((line >> 8) & 0xff) });
        try a.branch(.jmp, 0, try rt.label(.stop));
    }

    /// Writes each used routine. A routine can use others, so the loop
    /// runs until no label is left without its code.
    pub fn emitUsed(rt: *Rt) Error!void {
        var more = true;
        while (more) {
            more = false;
            for (std.enums.values(Routine)) |r| {
                const i = @backingInt(r);
                if (rt.labels[i] != null and !rt.done[i]) {
                    rt.done[i] = true;
                    more = true;
                    rt.a.bind(rt.labels[i].?);
                    try rt.emitRoutine(r);
                }
            }
        }
    }

    pub fn e(rt: *Rt, f: enc.Form, o: enc.Ops) Error!void {
        try rt.a.emit(f, o);
    }

    /// Sets or clears bit `bit` of the I/O register at data address
    /// `addr`: sbi or cbi below 0x40, else a read, a change, and a
    /// write through r19, saved on the stack. No interrupt writes these
    /// ports, so the read and the write need no cli.
    pub fn setBit(rt: *Rt, addr: u16, bit: u3, high: bool) Error!void {
        if (addr < 0x40) {
            try rt.e(if (high) .sbi else .cbi, .{ .k = addr - 0x20, .b = bit });
            return;
        }
        const mask = @as(u8, 1) << bit;
        try rt.e(.push, .{ .a = 19 });
        try rt.e(.lds, .{ .a = 19, .k = addr });
        if (high) try rt.e(.ori, .{ .a = 19, .k = mask }) else try rt.e(.andi, .{ .a = 19, .k = ~mask });
        try rt.e(.sts, .{ .a = 19, .k = addr });
        try rt.e(.pop, .{ .a = 19 });
    }

    pub fn ldi(rt: *Rt, r: u8, k: u32) Error!void {
        try rt.e(.ldi, .{ .a = r, .k = @intCast(k & 0xff) });
    }

    /// Loads Z with a byte address in the flash.
    fn ldz(rt: *Rt, addr: u32) Error!void {
        try rt.ldi(30, addr);
        try rt.ldi(31, addr >> 8);
    }

    pub fn out(rt: *Rt, data_addr: u16, r: u8) Error!void {
        if (data_addr < 0x60) {
            try rt.e(.out, .{ .a = r, .k = data_addr - 0x20 });
        } else try rt.e(.sts, .{ .a = r, .k = data_addr });
    }

    pub fn in(rt: *Rt, r: u8, data_addr: u16) Error!void {
        if (data_addr < 0x60) {
            try rt.e(.in, .{ .a = r, .k = data_addr - 0x20 });
        } else try rt.e(.lds, .{ .a = r, .k = data_addr });
    }

    pub fn br(rt: *Rt, f: enc.Form, flag: enc.Flag, l: Label) Error!void {
        try rt.a.branch(f, @backingInt(flag), l);
    }

    /// Writes SP from r28:r29 with the interrupts off, as the data sheet
    /// gives: SPH, then SREG, then SPL, so no interrupt sees a half of it.
    pub fn spFromY(rt: *Rt) Error!void {
        try rt.e(.in, .{ .a = 0, .k = 0x3f });
        try rt.e(.bclr, .{ .b = 7 });
        try rt.e(.out, .{ .a = 29, .k = 0x3e });
        try rt.e(.out, .{ .a = 0, .k = 0x3f });
        try rt.e(.out, .{ .a = 28, .k = 0x3d });
    }

    /// The vectors: `jmp start` at 0, `jmp isr` at the vector of Timer0,
    /// and a stop for each other vector.
    pub fn vectors(rt: *Rt, entry: Label, irq: Label, bad: Label) Error!void {
        const mcu = rt.board.mcu;
        var i: u32 = 0;
        while (i < mcu.vectors) : (i += 1) {
            const at = i * 2;
            const to = if (i == 0) entry else if (at == mcu.timer0_vector) irq else if (rt.motion != null and at == mcu.timer1_vector) try rt.label(.motion_isr) else bad;
            try rt.a.branch(.jmp, 0, to);
        }
    }

    /// The start code: the zero register, the stack, the watchdog off,
    /// the static data cleared, the reserved pins, UART0, and Timer0 at
    /// 1 kHz. `static_end` is the first address after the static data.
    pub fn start(rt: *Rt, static_start: u16, static_end: u16) Error!void {
        const b = rt.board;
        try rt.e(.eor, .{ .a = 1, .b = 1 });
        try rt.e(.out, .{ .a = 1, .k = 0x3f });
        try rt.ldi(28, b.ramEnd());
        try rt.ldi(29, b.ramEnd() >> 8);
        try rt.e(.out, .{ .a = 29, .k = 0x3e });
        try rt.e(.out, .{ .a = 28, .k = 0x3d });
        // The watchdog: a bootloader can leave it on. MCUSR is at 0x54,
        // WDTCSR at 0x60; WDCE and WDE, then 0, in four cycles.
        try rt.e(.wdr, .{});
        try rt.e(.out, .{ .a = 1, .k = 0x54 - 0x20 });
        try rt.ldi(24, 0x18);
        try rt.e(.sts, .{ .a = 24, .k = 0x60 });
        try rt.e(.sts, .{ .a = 1, .k = 0x60 });
        try rt.e(.out, .{ .a = 1, .k = reg.GPIOR0 - 0x20 });
        // Clear the static data.
        if (static_end > static_start) {
            try rt.ldi(26, static_start);
            try rt.ldi(27, static_start >> 8);
            const n: u32 = static_end - static_start;
            try rt.ldi(24, n);
            try rt.ldi(25, n >> 8);
            const top = try rt.a.newLabel();
            rt.a.bind(top);
            try rt.e(.st_xp, .{ .a = 1 });
            try rt.e(.sbiw, .{ .a = 24, .k = 1 });
            try rt.br(.brbc, .z, top);
        }
        // The reserved pins: the level, then the direction.
        for (b.reserved) |r| {
            const p = b.pins[r.pin];
            const pin_addr: u16 = @backingInt(p.port);
            const mask: u8 = @as(u8, 1) << p.bit;
            for ([_]u16{ pin_addr + 2, pin_addr + 1 }) |addr| {
                const set = addr == pin_addr + 1 or r.level == 1;
                if (addr < 0x40) {
                    try rt.e(if (set) .sbi else .cbi, .{ .k = addr - 0x20, .b = p.bit });
                } else {
                    try rt.e(.lds, .{ .a = 24, .k = addr });
                    if (set) try rt.e(.ori, .{ .a = 24, .k = mask }) else try rt.e(.andi, .{ .a = 24, .k = ~mask });
                    try rt.e(.sts, .{ .a = 24, .k = addr });
                }
            }
        }
        // UART0: U2X0, 8N1, transmit and receive.
        const u = b.ubrr();
        try rt.ldi(24, u >> 8);
        try rt.out(reg.UBRR0H, 24);
        try rt.ldi(24, u);
        try rt.out(reg.UBRR0L, 24);
        try rt.ldi(24, 0x02);
        try rt.out(reg.UCSR0A, 24);
        try rt.ldi(24, 0x18);
        try rt.out(reg.UCSR0B, 24);
        try rt.ldi(24, 0x06);
        try rt.out(reg.UCSR0C, 24);
        // Timer0: CTC, clock / 64, a match each 1 ms at 16 MHz.
        try rt.ldi(24, 0x02);
        try rt.out(reg.TCCR0A, 24);
        try rt.ldi(24, b.f_cpu / 64 / 1000 - 1);
        try rt.out(reg.OCR0A, 24);
        try rt.ldi(24, 0x03);
        try rt.out(reg.TCCR0B, 24);
        try rt.ldi(24, 0x02);
        try rt.out(reg.TIMSK0, 24);
        if (rt.motion) |m| try motion.start(rt, m, b.f_cpu);
        if (rt.lcd != null) try rt.call(.lcd_init);
        try rt.e(.bset, .{ .b = 7 });
    }

    /// The interrupt of Timer0: the millisecond counter plus 1.
    pub fn isr(rt: *Rt) Error!void {
        const m = rt.millis_addr;
        try rt.e(.push, .{ .a = 0 });
        try rt.e(.in, .{ .a = 0, .k = 0x3f });
        try rt.e(.push, .{ .a = 0 });
        try rt.e(.push, .{ .a = 24 });
        for (0..4) |i| {
            const addr: i32 = m + @as(i32, @intCast(i));
            try rt.e(.lds, .{ .a = 24, .k = addr });
            if (i == 0) try rt.e(.subi, .{ .a = 24, .k = 0xff }) else try rt.e(.sbci, .{ .a = 24, .k = 0xff });
            try rt.e(.sts, .{ .a = 24, .k = addr });
        }
        try rt.e(.pop, .{ .a = 24 });
        try rt.e(.pop, .{ .a = 0 });
        try rt.e(.out, .{ .a = 0, .k = 0x3f });
        try rt.e(.pop, .{ .a = 0 });
        try rt.e(.reti, .{});
    }

    /// The data of the runtime: the pin table and the texts of the stops.
    pub fn data(rt: *Rt, d: *Data) !void {
        const gpa = rt.gpa;
        rt.pin_table = d.base + @as(u32, @intCast(d.bytes.items.len));
        for (rt.board.pins) |p| {
            const addr: u16 = @backingInt(p.port);
            try d.bytes.appendSlice(gpa, &.{ @truncate(addr), @truncate(addr >> 8), @as(u8, 1) << p.bit, 0 });
        }
        for (rt.board.reserved) |r| {
            const at = rt.pin_table - d.base + @as(u32, r.pin) * 4 + 3;
            d.bytes.items[at] = 1;
        }
        // A table of the byte addresses of the texts, two bytes each.
        var texts: [std.enums.values(Code).len]u32 = undefined;
        for (std.enums.values(Code), 0..) |c, i| texts[i] = try d.string(gpa, c.text());
        if (d.bytes.items.len % 2 != 0) try d.bytes.append(gpa, 0);
        rt.stop_texts = d.base + @as(u32, @intCast(d.bytes.items.len));
        for (texts) |t| try d.bytes.appendSlice(gpa, &.{ @truncate(t), @truncate(t >> 8) });
        if (rt.text) {
            rt.font = d.base + @as(u32, @intCast(d.bytes.items.len));
            try d.bytes.appendSlice(gpa, &font.table);
        }
        // "error: " and " at line ".
        _ = try d.string(gpa, "\nerror: ");
        _ = try d.string(gpa, " at line ");
    }

    fn emitRoutine(rt: *Rt, r: Routine) Error!void {
        const a = rt.a;
        switch (r) {
            .stop => {
                // r24 code, r22:r23 line.
                try rt.e(.bclr, .{ .b = 7 });
                try rt.e(.eor, .{ .a = 1, .b = 1 });
                try rt.e(.out, .{ .a = 24, .k = reg.GPIOR0 - 0x20 });
                // The text of the stop goes to the serial port.
                try rt.e(.out, .{ .a = 1, .k = reg.GPIOR1 - 0x20 });
                // The stack can be full: the stop starts from the top.
                try rt.ldi(28, rt.board.ramEnd());
                try rt.ldi(29, rt.board.ramEnd() >> 8);
                try rt.e(.out, .{ .a = 29, .k = 0x3e });
                try rt.e(.out, .{ .a = 28, .k = 0x3d });
                try rt.e(.push, .{ .a = 22 });
                try rt.e(.push, .{ .a = 23 });
                try rt.e(.push, .{ .a = 24 });
                const texts_end = rt.stop_texts + 2 * @as(u32, std.enums.values(Code).len);
                // "\nerror: " is the first string after the table.
                try rt.ldz(texts_end);
                try rt.call(.puts_flash);
                try rt.e(.pop, .{ .a = 24 });
                try rt.ldz(rt.stop_texts);
                try rt.e(.add, .{ .a = 30, .b = 24 });
                try rt.e(.adc, .{ .a = 31, .b = 1 });
                try rt.e(.add, .{ .a = 30, .b = 24 });
                try rt.e(.adc, .{ .a = 31, .b = 1 });
                try rt.e(.lpm_zp, .{ .a = 26 });
                try rt.e(.lpm_z, .{ .a = 27 });
                try rt.e(.movw, .{ .a = 30, .b = 26 });
                try rt.call(.puts_flash);
                try rt.ldz(texts_end + @as(u32, "\nerror: ".len) + 1);
                try rt.call(.puts_flash);
                try rt.e(.pop, .{ .a = 23 });
                try rt.e(.pop, .{ .a = 22 });
                try rt.e(.eor, .{ .a = 24, .b = 24 });
                try rt.e(.eor, .{ .a = 25, .b = 25 });
                try rt.call(.print_int);
                try rt.ldi(24, '\n');
                try rt.call(.put_byte);
                try a.branch(.jmp, 0, try rt.label(.done));
            },
            .done => {
                // The end: the interrupts off and the core asleep. UART0
                // sends its last byte in the idle mode of the sleep.
                const l = try a.newLabel();
                a.bind(l);
                try rt.e(.bclr, .{ .b = 7 });
                try rt.e(.sleep, .{});
                try a.branch(.rjmp, 0, l);
            },
            .put_byte => {
                // r24: the byte. Waits for UDRE0. With bit 0 of GPIOR1,
                // the byte goes to the display.
                if (rt.lcd != null) {
                    try rt.e(.in, .{ .a = 0, .k = reg.GPIOR1 - 0x20 });
                    try rt.e(.sbrc, .{ .a = 0, .b = 0 });
                    try a.branch(.jmp, 0, try rt.label(.lcd_char));
                    if (rt.text) {
                        try rt.e(.sbrc, .{ .a = 0, .b = 1 });
                        try a.branch(.jmp, 0, try rt.label(.gfx_char));
                    }
                }
                const wait = try a.newLabel();
                a.bind(wait);
                try rt.e(.lds, .{ .a = 0, .k = reg.UCSR0A });
                try rt.e(.sbrs, .{ .a = 0, .b = 5 });
                try a.branch(.rjmp, 0, wait);
                try rt.e(.sts, .{ .a = 24, .k = reg.UDR0 });
                try rt.e(.ret, .{});
            },
            .puts_flash => {
                // Z: the byte address of a NUL-terminated string.
                const top = try a.newLabel();
                const end = try a.newLabel();
                a.bind(top);
                try rt.e(.lpm_zp, .{ .a = 24 });
                try rt.e(.cp, .{ .a = 24, .b = 1 });
                try rt.br(.brbs, .z, end);
                try rt.call(.put_byte);
                try a.branch(.rjmp, 0, top);
                a.bind(end);
                try rt.e(.ret, .{});
            },
            .print_int => {
                // A: the int. The digits go on the stack, low first, with
                // a 0 byte below them.
                const pos = try a.newLabel();
                try rt.e(.sbrs, .{ .a = 25, .b = 7 });
                try a.branch(.rjmp, 0, pos);
                // put_byte changes r0 and r24 only.
                try rt.e(.push, .{ .a = 24 });
                try rt.ldi(24, '-');
                try rt.call(.put_byte);
                try rt.e(.pop, .{ .a = 24 });
                try rt.call(.neg_a);
                a.bind(pos);
                try rt.e(.push, .{ .a = 1 });
                const loop = try a.newLabel();
                a.bind(loop);
                try rt.ldi(18, 10);
                try rt.ldi(19, 0);
                try rt.ldi(20, 0);
                try rt.ldi(21, 0);
                try rt.call(.udivmod);
                // The quotient is in A, the remainder in r26.
                try rt.e(.subi, .{ .a = 26, .k = 0xd0 });
                try rt.e(.push, .{ .a = 26 });
                try rt.e(.mov, .{ .a = 0, .b = 22 });
                try rt.e(.@"or", .{ .a = 0, .b = 23 });
                try rt.e(.@"or", .{ .a = 0, .b = 24 });
                try rt.e(.@"or", .{ .a = 0, .b = 25 });
                try rt.br(.brbc, .z, loop);
                const emit = try a.newLabel();
                const end = try a.newLabel();
                a.bind(emit);
                try rt.e(.pop, .{ .a = 24 });
                try rt.e(.cp, .{ .a = 24, .b = 1 });
                try rt.br(.brbs, .z, end);
                try rt.call(.put_byte);
                try a.branch(.rjmp, 0, emit);
                a.bind(end);
                try rt.e(.ret, .{});
            },
            .neg_a => {
                // A = -A, as an unsigned value: -2^31 stays 2^31.
                try rt.e(.com, .{ .a = 25 });
                try rt.e(.com, .{ .a = 24 });
                try rt.e(.com, .{ .a = 23 });
                try rt.e(.neg, .{ .a = 22 });
                try rt.e(.sbci, .{ .a = 23, .k = 0xff });
                try rt.e(.sbci, .{ .a = 24, .k = 0xff });
                try rt.e(.sbci, .{ .a = 25, .k = 0xff });
                try rt.e(.ret, .{});
            },
            .lcd_bits => {
                // r18: 8 bits out on SID, the top first, each with a pulse
                // of SCLK. Uses r16.
                const l = rt.lcd.?;
                try rt.ldi(16, 8);
                const loop = try a.newLabel();
                a.bind(loop);
                const low = try a.newLabel();
                const sent = try a.newLabel();
                try rt.e(.sbrs, .{ .a = 18, .b = 7 });
                try a.branch(.rjmp, 0, low);
                try rt.setBit(l.sid.port, l.sid.bit, true);
                try a.branch(.rjmp, 0, sent);
                a.bind(low);
                try rt.setBit(l.sid.port, l.sid.bit, false);
                a.bind(sent);
                try rt.setBit(l.sclk.port, l.sclk.bit, true);
                // SCLK stays high for 4 cycles or more: the ST7920 needs 200 ns.
                try rt.e(.nop, .{});
                try rt.e(.nop, .{});
                try rt.setBit(l.sclk.port, l.sclk.bit, false);
                try rt.e(.add, .{ .a = 18, .b = 18 });
                try rt.e(.dec, .{ .a = 16 });
                try rt.br(.brbc, .z, loop);
                try rt.e(.ret, .{});
            },
            .lcd_send => {
                // r17: the sync byte, 0xf8 for a command or 0xfa for a
                // character; r24: the byte. A frame, then the wait of
                // the command. Uses r16 and r18; keeps r24.
                const l = rt.lcd.?;
                try rt.setBit(l.cs.port, l.cs.bit, true);
                try rt.e(.mov, .{ .a = 18, .b = 17 });
                try rt.call(.lcd_bits);
                try rt.e(.mov, .{ .a = 18, .b = 24 });
                try rt.e(.andi, .{ .a = 18, .k = 0xf0 });
                try rt.call(.lcd_bits);
                try rt.e(.mov, .{ .a = 18, .b = 24 });
                try rt.e(.swap, .{ .a = 18 });
                try rt.e(.andi, .{ .a = 18, .k = 0xf0 });
                try rt.call(.lcd_bits);
                try rt.setBit(l.cs.port, l.cs.bit, false);
                try a.branch(.jmp, 0, try rt.label(.lcd_wait));
            },
            .lcd_wait => {
                // About 80 us at 16 MHz: a command takes 72 us. Uses r16.
                try rt.ldi(16, 0);
                const loop = try a.newLabel();
                a.bind(loop);
                try rt.e(.nop, .{});
                try rt.e(.nop, .{});
                try rt.e(.dec, .{ .a = 16 });
                try rt.br(.brbc, .z, loop);
                try rt.e(.ret, .{});
            },
            .lcd_waitn => {
                // r17 times lcd_wait. Uses r16.
                const loop = try a.newLabel();
                a.bind(loop);
                try rt.call(.lcd_wait);
                try rt.e(.dec, .{ .a = 17 });
                try rt.br(.brbc, .z, loop);
                try rt.e(.ret, .{});
            },
            .lcd_addr => {
                // The address of the row and the column of GPIOR2. Each
                // address holds 2 characters, so an odd column writes a
                // space first. Uses r16, r17, r18, r24.
                const g2 = reg.GPIOR2 - 0x20;
                try rt.e(.in, .{ .a = 17, .k = g2 });
                // Rows 0 to 3 start at 0x80, 0x90, 0x88, and 0x98.
                try rt.ldi(24, 0x80);
                try rt.e(.sbrc, .{ .a = 17, .b = 5 });
                try rt.e(.ori, .{ .a = 24, .k = 0x10 });
                try rt.e(.sbrc, .{ .a = 17, .b = 6 });
                try rt.e(.ori, .{ .a = 24, .k = 0x08 });
                try rt.e(.mov, .{ .a = 18, .b = 17 });
                try rt.e(.andi, .{ .a = 18, .k = 0x0f });
                try rt.e(.lsr, .{ .a = 18 });
                try rt.e(.@"or", .{ .a = 24, .b = 18 });
                try rt.ldi(17, 0xf8);
                try rt.call(.lcd_send);
                try rt.e(.in, .{ .a = 17, .k = g2 });
                try rt.e(.sbrs, .{ .a = 17, .b = 0 });
                try rt.e(.ret, .{});
                try rt.ldi(24, ' ');
                try rt.ldi(17, 0xfa);
                try a.branch(.jmp, 0, try rt.label(.lcd_send));
            },
            .lcd_char => {
                // r24: a byte of puts, from put_byte. A newline moves to
                // the start of the next row; a character past column 15
                // is dropped. Changes r0 and r24 only, as put_byte.
                const g2 = reg.GPIOR2 - 0x20;
                for ([_]u8{ 16, 17, 18 }) |x| try rt.e(.push, .{ .a = x });
                const done = try a.newLabel();
                const char = try a.newLabel();
                try rt.e(.cpi, .{ .a = 24, .k = '\n' });
                try rt.br(.brbc, .z, char);
                try rt.e(.in, .{ .a = 17, .k = g2 });
                try rt.e(.andi, .{ .a = 17, .k = 0x60 });
                try rt.e(.subi, .{ .a = 17, .k = 0xe0 });
                try rt.e(.andi, .{ .a = 17, .k = 0x60 });
                try rt.e(.out, .{ .a = 17, .k = g2 });
                try rt.call(.lcd_addr);
                try a.branch(.rjmp, 0, done);
                a.bind(char);
                try rt.e(.in, .{ .a = 17, .k = g2 });
                try rt.e(.mov, .{ .a = 18, .b = 17 });
                try rt.e(.andi, .{ .a = 18, .k = 0x1f });
                try rt.e(.cpi, .{ .a = 18, .k = 16 });
                try rt.br(.brbc, .c, done);
                try rt.e(.inc, .{ .a = 17 });
                try rt.e(.out, .{ .a = 17, .k = g2 });
                try rt.ldi(17, 0xfa);
                try rt.call(.lcd_send);
                a.bind(done);
                for ([_]u8{ 18, 17, 16 }) |x| try rt.e(.pop, .{ .a = x });
                try rt.e(.ret, .{});
            },
            .lcd_init => {
                // The pins out and low, 40 ms for the power of the
                // display, then the basic set, the display on, a clear,
                // and the cursor to the right.
                const l = rt.lcd.?;
                for ([_]LcdLine{ l.cs, l.sid, l.sclk }) |x| {
                    try rt.setBit(x.port, x.bit, false);
                    try rt.setBit(x.ddr, x.bit, true);
                }
                for (0..2) |_| {
                    try rt.ldi(17, 250);
                    try rt.call(.lcd_waitn);
                }
                for ([_]u8{ 0x30, 0x30, 0x0c, 0x01, 0x06 }) |c| {
                    try rt.ldi(24, c);
                    try rt.ldi(17, 0xf8);
                    try rt.call(.lcd_send);
                    if (c == 0x01) {
                        // The clear: 5 ms, the wait that works on the CR-10 V3.
                        try rt.ldi(17, 64);
                        try rt.call(.lcd_waitn);
                    }
                }
                try rt.e(.out, .{ .a = 1, .k = reg.GPIOR1 - 0x20 });
                try rt.e(.out, .{ .a = 1, .k = reg.GPIOR2 - 0x20 });
                try rt.e(.ret, .{});
            },
            .lcd_clear => {
                // The clear takes 1.6 ms; the place goes to row 0, column 0.
                try rt.ldi(24, 0x01);
                try rt.ldi(17, 0xf8);
                try rt.call(.lcd_send);
                try rt.ldi(17, 30);
                try rt.call(.lcd_waitn);
                try rt.e(.out, .{ .a = 1, .k = reg.GPIOR2 - 0x20 });
                try rt.e(.ret, .{});
            },
            .lcd_goto => {
                // A: the row, 0 to 3; B: the column, 0 to 15. r14:r15
                // the line. Another place stops.
                const bad = try a.newLabel();
                try rt.e(.mov, .{ .a = 0, .b = 23 });
                try rt.e(.@"or", .{ .a = 0, .b = 24 });
                try rt.e(.@"or", .{ .a = 0, .b = 25 });
                try rt.e(.@"or", .{ .a = 0, .b = 19 });
                try rt.e(.@"or", .{ .a = 0, .b = 20 });
                try rt.e(.@"or", .{ .a = 0, .b = 21 });
                try rt.br(.brbc, .z, bad);
                try rt.e(.cpi, .{ .a = 22, .k = 4 });
                try rt.br(.brbc, .c, bad);
                try rt.e(.cpi, .{ .a = 18, .k = 16 });
                try rt.br(.brbc, .c, bad);
                // GPIOR2 = row << 5 | column.
                try rt.e(.swap, .{ .a = 22 });
                try rt.e(.add, .{ .a = 22, .b = 22 });
                try rt.e(.@"or", .{ .a = 22, .b = 18 });
                try rt.e(.out, .{ .a = 22, .k = reg.GPIOR2 - 0x20 });
                try a.branch(.jmp, 0, try rt.label(.lcd_addr));
                a.bind(bad);
                try rt.ldi(24, @backingInt(Code.lcd));
                try rt.e(.movw, .{ .a = 22, .b = 14 });
                try a.branch(.jmp, 0, try rt.label(.stop));
            },
            .motion_isr => try motion.isr(rt, rt.motion.?),
            .gfx_x, .gfx_y => {
                // A: a coordinate; r14:r15 the line. r22 = A, or a stop
                // outside the display.
                const bad = try a.newLabel();
                try rt.e(.mov, .{ .a = 0, .b = 23 });
                try rt.e(.@"or", .{ .a = 0, .b = 24 });
                try rt.e(.@"or", .{ .a = 0, .b = 25 });
                try rt.br(.brbc, .z, bad);
                try rt.e(.cpi, .{ .a = 22, .k = if (r == .gfx_x) 128 else 64 });
                try rt.br(.brbc, .c, bad);
                try rt.e(.ret, .{});
                a.bind(bad);
                try rt.ldi(24, @backingInt(Code.lcd_xy));
                try rt.e(.movw, .{ .a = 22, .b = 14 });
                try a.branch(.jmp, 0, try rt.label(.stop));
            },
            .gfx_on => {
                // r22 = 1 when A is not 0, else 0.
                const zero = try a.newLabel();
                try rt.e(.@"or", .{ .a = 22, .b = 23 });
                try rt.e(.@"or", .{ .a = 22, .b = 24 });
                try rt.e(.@"or", .{ .a = 22, .b = 25 });
                try rt.br(.brbs, .z, zero);
                try rt.ldi(22, 1);
                a.bind(zero);
                try rt.e(.ret, .{});
            },
            .gfx_pixel => {
                // r22 x, r20 y, r18 on. Sets the pixel in the frame and
                // marks its row. Uses r0, r16, r17, and X.
                try gfxAddr(rt);
                const clear = try a.newLabel();
                const store = try a.newLabel();
                try rt.e(.ld_x, .{ .a = 0 });
                try rt.e(.cp, .{ .a = 18, .b = 1 });
                try rt.br(.brbs, .z, clear);
                try rt.e(.@"or", .{ .a = 0, .b = 17 });
                try a.branch(.rjmp, 0, store);
                a.bind(clear);
                try rt.e(.com, .{ .a = 17 });
                try rt.e(.@"and", .{ .a = 0, .b = 17 });
                a.bind(store);
                try rt.e(.st_x, .{ .a = 0 });
                // The row: bit y & 7 of the byte y >> 3 of the marks.
                const marks = rt.gfx + 1024;
                try rt.e(.mov, .{ .a = 16, .b = 20 });
                for (0..3) |_| try rt.e(.lsr, .{ .a = 16 });
                try rt.ldi(26, marks);
                try rt.ldi(27, marks >> 8);
                try rt.e(.add, .{ .a = 26, .b = 16 });
                try rt.e(.adc, .{ .a = 27, .b = 1 });
                try rt.e(.mov, .{ .a = 16, .b = 20 });
                try rt.e(.andi, .{ .a = 16, .k = 7 });
                try rt.ldi(17, 1);
                const m2 = try a.newLabel();
                const m2d = try a.newLabel();
                a.bind(m2);
                try rt.e(.subi, .{ .a = 16, .k = 1 });
                try rt.br(.brbs, .c, m2d);
                try rt.e(.add, .{ .a = 17, .b = 17 });
                try a.branch(.rjmp, 0, m2);
                a.bind(m2d);
                try rt.e(.ld_x, .{ .a = 0 });
                try rt.e(.@"or", .{ .a = 0, .b = 17 });
                try rt.e(.st_x, .{ .a = 0 });
                try rt.e(.ret, .{});
            },
            .gfx_cx, .gfx_cy => {
                // A: a coordinate. r22 = A, or 0xff outside the display.
                const outside = try a.newLabel();
                const done = try a.newLabel();
                try rt.e(.mov, .{ .a = 0, .b = 23 });
                try rt.e(.@"or", .{ .a = 0, .b = 24 });
                try rt.e(.@"or", .{ .a = 0, .b = 25 });
                try rt.br(.brbc, .z, outside);
                try rt.e(.cpi, .{ .a = 22, .k = if (r == .gfx_cx) 128 else 64 });
                try rt.br(.brbs, .c, done);
                a.bind(outside);
                try rt.ldi(22, 0xff);
                a.bind(done);
                try rt.e(.ret, .{});
            },
            .gfx_plot => {
                // gfx_pixel, left outside when x or y is 0xff.
                const skip = try a.newLabel();
                try rt.e(.cpi, .{ .a = 22, .k = 0xff });
                try rt.br(.brbs, .z, skip);
                try rt.e(.cpi, .{ .a = 20, .k = 0xff });
                try rt.br(.brbs, .z, skip);
                try a.branch(.jmp, 0, try rt.label(.gfx_pixel));
                a.bind(skip);
                try rt.e(.ret, .{});
            },
            .gfx_get => {
                // A = the pixel r22 x, r20 y: 0 outside the display.
                const zero = try a.newLabel();
                try rt.e(.cpi, .{ .a = 22, .k = 0xff });
                try rt.br(.brbs, .z, zero);
                try rt.e(.cpi, .{ .a = 20, .k = 0xff });
                try rt.br(.brbs, .z, zero);
                try gfxAddr(rt);
                try rt.e(.ld_x, .{ .a = 0 });
                try rt.e(.@"and", .{ .a = 0, .b = 17 });
                try rt.br(.brbs, .z, zero);
                const fin = try a.newLabel();
                try rt.ldi(22, 1);
                try a.branch(.rjmp, 0, fin);
                a.bind(zero);
                try rt.e(.eor, .{ .a = 22, .b = 22 });
                a.bind(fin);
                for ([_]u8{ 23, 24, 25 }) |q| try rt.e(.eor, .{ .a = q, .b = q });
                try rt.e(.ret, .{});
            },
            .pwm_duty => {
                // A: the duty. Stops outside 0 to 255; r22 = the duty.
                const bad = try a.newLabel();
                try rt.e(.mov, .{ .a = 0, .b = 23 });
                try rt.e(.@"or", .{ .a = 0, .b = 24 });
                try rt.e(.@"or", .{ .a = 0, .b = 25 });
                try rt.br(.brbc, .z, bad);
                try rt.e(.ret, .{});
                a.bind(bad);
                try rt.ldi(24, @backingInt(Code.pwm));
                try rt.e(.movw, .{ .a = 22, .b = 14 });
                try a.branch(.jmp, 0, try rt.label(.stop));
            },
            .gfx_at => {
                // r22 x, r20 y, r18 the scale: the place of the next
                // character of the text in the graphics.
                const st = rt.gfx + 1032;
                try rt.e(.sts, .{ .a = 22, .k = st });
                try rt.e(.sts, .{ .a = 20, .k = st + 1 });
                try rt.e(.sts, .{ .a = 18, .k = st + 2 });
                try rt.e(.ret, .{});
            },
            .gfx_char => {
                // r24: a character. Draws its glyph at the place of the
                // text, each pixel a square of the scale, and moves the
                // place past it and a column of space. A pixel outside the
                // display is left out; a character that starts past the
                // right edge draws nothing. It keeps each register: puts
                // and the digits of an int call it in their loops.
                const st = rt.gfx + 1032;
                const saved = [_]u8{ 0, 2, 3, 4, 5, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 30, 31 };
                const done = try a.newLabel();
                const known = try a.newLabel();
                for (saved) |q| try rt.e(.push, .{ .a = q });
                try rt.e(.lds, .{ .a = 2, .k = st });
                try rt.e(.lds, .{ .a = 3, .k = st + 1 });
                try rt.e(.lds, .{ .a = 4, .k = st + 2 });
                try rt.e(.mov, .{ .a = 16, .b = 2 });
                try rt.e(.cpi, .{ .a = 16, .k = 128 });
                try rt.br(.brbc, .c, done);
                // Z = the glyph: font + (c - 32) * 6, with ? for a code
                // outside 32 to 126.
                try rt.e(.subi, .{ .a = 24, .k = font.first });
                try rt.e(.cpi, .{ .a = 24, .k = font.count });
                try rt.br(.brbs, .c, known);
                try rt.ldi(24, '?' - font.first);
                a.bind(known);
                try rt.e(.mov, .{ .a = 30, .b = 24 });
                try rt.e(.eor, .{ .a = 31, .b = 31 });
                try rt.e(.add, .{ .a = 30, .b = 30 });
                try rt.e(.adc, .{ .a = 31, .b = 31 });
                try rt.e(.movw, .{ .a = 26, .b = 30 });
                try rt.e(.add, .{ .a = 30, .b = 30 });
                try rt.e(.adc, .{ .a = 31, .b = 31 });
                try rt.e(.add, .{ .a = 30, .b = 26 });
                try rt.e(.adc, .{ .a = 31, .b = 27 });
                const neg: u16 = 0 -% @as(u16, @intCast(rt.font));
                try rt.e(.subi, .{ .a = 30, .k = @intCast(neg & 0xff) });
                try rt.e(.sbci, .{ .a = 31, .k = @intCast(neg >> 8) });
                try rt.e(.lpm_zp, .{ .a = 19 });
                // Each column: r21 its bits, r25 the y of the row, r23
                // the count of rows.
                const col = try a.newLabel();
                const gap = try a.newLabel();
                a.bind(col);
                try rt.e(.@"and", .{ .a = 19, .b = 19 });
                try rt.br(.brbs, .z, gap);
                try rt.e(.lpm_zp, .{ .a = 21 });
                try rt.e(.mov, .{ .a = 25, .b = 3 });
                try rt.ldi(23, font.rows);
                const row = try a.newLabel();
                const off = try a.newLabel();
                a.bind(row);
                try rt.e(.sbrs, .{ .a = 21, .b = 0 });
                try a.branch(.rjmp, 0, off);
                // The square: dy in r24, dx in r5.
                try rt.e(.mov, .{ .a = 24, .b = 4 });
                const sy = try a.newLabel();
                a.bind(sy);
                try rt.e(.mov, .{ .a = 5, .b = 4 });
                const sx = try a.newLabel();
                const skip = try a.newLabel();
                a.bind(sx);
                // x = r2 + r4 - r5, y = r25 + r4 - r24.
                try rt.e(.mov, .{ .a = 22, .b = 2 });
                try rt.e(.add, .{ .a = 22, .b = 4 });
                try rt.e(.sub, .{ .a = 22, .b = 5 });
                try rt.e(.cpi, .{ .a = 22, .k = 128 });
                try rt.br(.brbc, .c, skip);
                try rt.e(.mov, .{ .a = 20, .b = 25 });
                try rt.e(.add, .{ .a = 20, .b = 4 });
                try rt.e(.sub, .{ .a = 20, .b = 24 });
                try rt.e(.cpi, .{ .a = 20, .k = 64 });
                try rt.br(.brbc, .c, skip);
                try rt.ldi(18, 1);
                try rt.call(.gfx_pixel);
                a.bind(skip);
                try rt.e(.dec, .{ .a = 5 });
                try rt.br(.brbc, .z, sx);
                try rt.e(.dec, .{ .a = 24 });
                try rt.br(.brbc, .z, sy);
                a.bind(off);
                try rt.e(.lsr, .{ .a = 21 });
                try rt.e(.add, .{ .a = 25, .b = 4 });
                try rt.e(.dec, .{ .a = 23 });
                try rt.br(.brbc, .z, row);
                try rt.e(.add, .{ .a = 2, .b = 4 });
                try rt.e(.dec, .{ .a = 19 });
                try a.branch(.rjmp, 0, col);
                a.bind(gap);
                try rt.e(.add, .{ .a = 2, .b = 4 });
                try rt.e(.sts, .{ .a = 2, .k = st });
                a.bind(done);
                var i: usize = saved.len;
                while (i > 0) {
                    i -= 1;
                    try rt.e(.pop, .{ .a = saved[i] });
                }
                try rt.e(.ret, .{});
            },
            .gfx_line => {
                // r22 x0, r20 y0, r19 x1, r21 y1, r18 on: the line of
                // Bresenham, with the error in r2:r3 and twice it in
                // r4:r5. dx in r23, -|dy| in r30:r31, the steps in r24
                // and r25.
                for ([_]u8{ 2, 3, 4, 5 }) |x| try rt.e(.push, .{ .a = x });
                const p1 = try a.newLabel();
                try rt.e(.mov, .{ .a = 23, .b = 19 });
                try rt.ldi(24, 1);
                try rt.e(.sub, .{ .a = 23, .b = 22 });
                try rt.br(.brbc, .c, p1);
                try rt.e(.neg, .{ .a = 23 });
                try rt.ldi(24, 0xff);
                a.bind(p1);
                const p2 = try a.newLabel();
                try rt.e(.mov, .{ .a = 30, .b = 21 });
                try rt.ldi(25, 1);
                try rt.e(.sub, .{ .a = 30, .b = 20 });
                try rt.br(.brbc, .c, p2);
                try rt.e(.neg, .{ .a = 30 });
                try rt.ldi(25, 0xff);
                a.bind(p2);
                try rt.e(.eor, .{ .a = 31, .b = 31 });
                try rt.e(.neg, .{ .a = 30 });
                try rt.e(.sbc, .{ .a = 31, .b = 31 });
                try rt.e(.mov, .{ .a = 2, .b = 23 });
                try rt.e(.mov, .{ .a = 3, .b = 1 });
                try rt.e(.add, .{ .a = 2, .b = 30 });
                try rt.e(.adc, .{ .a = 3, .b = 31 });
                const loop = try a.newLabel();
                const more = try a.newLabel();
                const done = try a.newLabel();
                const s1 = try a.newLabel();
                const s2 = try a.newLabel();
                a.bind(loop);
                try rt.call(.gfx_pixel);
                try rt.e(.cp, .{ .a = 22, .b = 19 });
                try rt.br(.brbc, .z, more);
                try rt.e(.cp, .{ .a = 20, .b = 21 });
                try rt.br(.brbs, .z, done);
                a.bind(more);
                try rt.e(.movw, .{ .a = 4, .b = 2 });
                try rt.e(.add, .{ .a = 4, .b = 4 });
                try rt.e(.adc, .{ .a = 5, .b = 5 });
                // e2 >= dy: a step across.
                try rt.e(.cp, .{ .a = 4, .b = 30 });
                try rt.e(.cpc, .{ .a = 5, .b = 31 });
                try rt.br(.brbs, .s, s1);
                try rt.e(.add, .{ .a = 2, .b = 30 });
                try rt.e(.adc, .{ .a = 3, .b = 31 });
                try rt.e(.add, .{ .a = 22, .b = 24 });
                a.bind(s1);
                // e2 <= dx: a step down.
                try rt.e(.cp, .{ .a = 23, .b = 4 });
                try rt.e(.cpc, .{ .a = 1, .b = 5 });
                try rt.br(.brbs, .s, s2);
                try rt.e(.add, .{ .a = 2, .b = 23 });
                try rt.e(.adc, .{ .a = 3, .b = 1 });
                try rt.e(.add, .{ .a = 20, .b = 25 });
                a.bind(s2);
                try a.branch(.rjmp, 0, loop);
                a.bind(done);
                for ([_]u8{ 5, 4, 3, 2 }) |x| try rt.e(.pop, .{ .a = x });
                try rt.e(.ret, .{});
            },
            .gfx_fill => {
                // r22: 0 or 1. Each byte of the frame, then each row
                // marked.
                try rt.e(.mov, .{ .a = 16, .b = 22 });
                try rt.e(.neg, .{ .a = 16 });
                try rt.ldi(26, rt.gfx);
                try rt.ldi(27, rt.gfx >> 8);
                try rt.ldi(24, 0);
                try rt.ldi(25, 4);
                const loop = try a.newLabel();
                a.bind(loop);
                try rt.e(.st_xp, .{ .a = 16 });
                try rt.e(.sbiw, .{ .a = 24, .k = 1 });
                try rt.br(.brbc, .z, loop);
                try rt.ldi(16, 0xff);
                for (0..8) |_| try rt.e(.st_xp, .{ .a = 16 });
                try rt.e(.ret, .{});
            },
            .gfx_show => {
                // The extended set with the graphics on, then each marked
                // row: its address, then its 16 bytes. Then the basic set
                // and the text place at row 0, column 0.
                const marks = rt.gfx + 1024;
                for ([_]u8{ 0x34, 0x36 }) |c| {
                    try rt.ldi(24, c);
                    try rt.ldi(17, 0xf8);
                    try rt.call(.lcd_send);
                }
                try rt.ldi(20, 0);
                try rt.ldi(26, rt.gfx);
                try rt.ldi(27, rt.gfx >> 8);
                const loop = try a.newLabel();
                const next = try a.newLabel();
                const skip = try a.newLabel();
                a.bind(loop);
                try rt.e(.mov, .{ .a = 16, .b = 20 });
                for (0..3) |_| try rt.e(.lsr, .{ .a = 16 });
                try rt.ldi(30, marks);
                try rt.ldi(31, marks >> 8);
                try rt.e(.add, .{ .a = 30, .b = 16 });
                try rt.e(.adc, .{ .a = 31, .b = 1 });
                try rt.e(.mov, .{ .a = 16, .b = 20 });
                try rt.e(.andi, .{ .a = 16, .k = 7 });
                try rt.ldi(19, 1);
                const m = try a.newLabel();
                const md = try a.newLabel();
                a.bind(m);
                try rt.e(.subi, .{ .a = 16, .k = 1 });
                try rt.br(.brbs, .c, md);
                try rt.e(.add, .{ .a = 19, .b = 19 });
                try a.branch(.rjmp, 0, m);
                a.bind(md);
                try rt.e(.ldd_z, .{ .a = 0, .k = 0 });
                try rt.e(.@"and", .{ .a = 0, .b = 19 });
                try rt.br(.brbs, .z, skip);
                try rt.e(.ldd_z, .{ .a = 0, .k = 0 });
                try rt.e(.com, .{ .a = 19 });
                try rt.e(.@"and", .{ .a = 0, .b = 19 });
                try rt.e(.std_z, .{ .a = 0, .k = 0 });
                // The row, 0 to 31, then the word: 0, or 8 for y >= 32.
                try rt.e(.mov, .{ .a = 24, .b = 20 });
                try rt.e(.andi, .{ .a = 24, .k = 0x1f });
                try rt.e(.ori, .{ .a = 24, .k = 0x80 });
                try rt.ldi(17, 0xf8);
                try rt.call(.lcd_send);
                try rt.ldi(24, 0x80);
                try rt.e(.sbrc, .{ .a = 20, .b = 5 });
                try rt.ldi(24, 0x88);
                try rt.ldi(17, 0xf8);
                try rt.call(.lcd_send);
                try rt.ldi(21, 16);
                const bytes = try a.newLabel();
                a.bind(bytes);
                try rt.e(.ld_xp, .{ .a = 24 });
                try rt.ldi(17, 0xfa);
                try rt.call(.lcd_send);
                try rt.e(.dec, .{ .a = 21 });
                try rt.br(.brbc, .z, bytes);
                try a.branch(.rjmp, 0, next);
                a.bind(skip);
                try rt.e(.adiw, .{ .a = 26, .k = 16 });
                a.bind(next);
                try rt.e(.inc, .{ .a = 20 });
                try rt.e(.cpi, .{ .a = 20, .k = 64 });
                try rt.br(.brbc, .z, loop);
                for ([_]u8{ 0x30, 0x80 }) |c| {
                    try rt.ldi(24, c);
                    try rt.ldi(17, 0xf8);
                    try rt.call(.lcd_send);
                }
                try rt.e(.out, .{ .a = 1, .k = reg.GPIOR2 - 0x20 });
                try rt.e(.ret, .{});
            },
            .neg_b => {
                try rt.e(.com, .{ .a = 21 });
                try rt.e(.com, .{ .a = 20 });
                try rt.e(.com, .{ .a = 19 });
                try rt.e(.neg, .{ .a = 18 });
                try rt.e(.sbci, .{ .a = 19, .k = 0xff });
                try rt.e(.sbci, .{ .a = 20, .k = 0xff });
                try rt.e(.sbci, .{ .a = 21, .k = 0xff });
                try rt.e(.ret, .{});
            },
            .udivmod => {
                // Unsigned A / B: the quotient in A, the remainder in
                // r26, r27, r30, r31. Shift and subtract, 32 rounds.
                try rt.e(.eor, .{ .a = 26, .b = 26 });
                try rt.e(.eor, .{ .a = 27, .b = 27 });
                try rt.e(.movw, .{ .a = 30, .b = 26 });
                try rt.ldi(16, 32);
                const loop = try a.newLabel();
                const skip = try a.newLabel();
                a.bind(loop);
                try rt.e(.add, .{ .a = 22, .b = 22 });
                try rt.e(.adc, .{ .a = 23, .b = 23 });
                try rt.e(.adc, .{ .a = 24, .b = 24 });
                try rt.e(.adc, .{ .a = 25, .b = 25 });
                try rt.e(.adc, .{ .a = 26, .b = 26 });
                try rt.e(.adc, .{ .a = 27, .b = 27 });
                try rt.e(.adc, .{ .a = 30, .b = 30 });
                try rt.e(.adc, .{ .a = 31, .b = 31 });
                try rt.e(.sub, .{ .a = 26, .b = 18 });
                try rt.e(.sbc, .{ .a = 27, .b = 19 });
                try rt.e(.sbc, .{ .a = 30, .b = 20 });
                try rt.e(.sbc, .{ .a = 31, .b = 21 });
                try rt.br(.brbs, .c, skip);
                try rt.e(.ori, .{ .a = 22, .k = 1 });
                const next = try a.newLabel();
                try a.branch(.rjmp, 0, next);
                a.bind(skip);
                // Too large: add the divisor back.
                try rt.e(.add, .{ .a = 26, .b = 18 });
                try rt.e(.adc, .{ .a = 27, .b = 19 });
                try rt.e(.adc, .{ .a = 30, .b = 20 });
                try rt.e(.adc, .{ .a = 31, .b = 21 });
                a.bind(next);
                try rt.e(.dec, .{ .a = 16 });
                try rt.br(.brbc, .z, loop);
                try rt.e(.ret, .{});
            },
            .divmod => {
                // A / B with the rules of Tcl: the quotient in A, the
                // remainder in B. r22:r23 of the caller's line is in
                // r14:r15. B is not 0, and A / B is not -2^31 / -1:
                // `div` and `mod` check them first.
                // r17 bit 0: the sign of A; bit 1: the sign of B.
                try rt.e(.eor, .{ .a = 17, .b = 17 });
                const apos = try a.newLabel();
                try rt.e(.sbrs, .{ .a = 25, .b = 7 });
                try a.branch(.rjmp, 0, apos);
                try rt.e(.ori, .{ .a = 17, .k = 1 });
                try rt.call(.neg_a);
                a.bind(apos);
                const bpos = try a.newLabel();
                try rt.e(.sbrs, .{ .a = 21, .b = 7 });
                try a.branch(.rjmp, 0, bpos);
                try rt.e(.ori, .{ .a = 17, .k = 2 });
                try rt.call(.neg_b);
                a.bind(bpos);
                // Keep |B| in r10..r13.
                try rt.e(.movw, .{ .a = 10, .b = 18 });
                try rt.e(.movw, .{ .a = 12, .b = 20 });
                try rt.call(.udivmod);
                // The truncated quotient: negative when the signs differ.
                const qpos = try a.newLabel();
                try rt.e(.mov, .{ .a = 0, .b = 17 });
                try rt.e(.sbrc, .{ .a = 0, .b = 1 });
                try rt.e(.com, .{ .a = 0 });
                // bit 0 of r0: sign(A) xor sign(B).
                try rt.e(.sbrs, .{ .a = 0, .b = 0 });
                try a.branch(.rjmp, 0, qpos);
                try rt.call(.neg_a);
                // A remainder that is not 0 moves the quotient down by
                // one, and the remainder becomes |B| - r.
                const exact = try a.newLabel();
                try rt.e(.mov, .{ .a = 0, .b = 26 });
                try rt.e(.@"or", .{ .a = 0, .b = 27 });
                try rt.e(.@"or", .{ .a = 0, .b = 30 });
                try rt.e(.@"or", .{ .a = 0, .b = 31 });
                try rt.br(.brbs, .z, exact);
                try rt.e(.subi, .{ .a = 22, .k = 1 });
                try rt.e(.sbci, .{ .a = 23, .k = 0 });
                try rt.e(.sbci, .{ .a = 24, .k = 0 });
                try rt.e(.sbci, .{ .a = 25, .k = 0 });
                try rt.e(.sub, .{ .a = 10, .b = 26 });
                try rt.e(.sbc, .{ .a = 11, .b = 27 });
                try rt.e(.sbc, .{ .a = 12, .b = 30 });
                try rt.e(.sbc, .{ .a = 13, .b = 31 });
                try rt.e(.movw, .{ .a = 26, .b = 10 });
                try rt.e(.movw, .{ .a = 30, .b = 12 });
                a.bind(exact);
                a.bind(qpos);
                // The remainder has the sign of B.
                try rt.e(.movw, .{ .a = 18, .b = 26 });
                try rt.e(.movw, .{ .a = 20, .b = 30 });
                const rdone = try a.newLabel();
                try rt.e(.sbrs, .{ .a = 17, .b = 1 });
                try a.branch(.rjmp, 0, rdone);
                try rt.call(.neg_b);
                a.bind(rdone);
                try rt.e(.ret, .{});
            },
            .div, .mod => {
                // r14:r15 the line. Checks B == 0 and -2^31 / -1.
                const nz = try a.newLabel();
                try rt.e(.mov, .{ .a = 0, .b = 18 });
                try rt.e(.@"or", .{ .a = 0, .b = 19 });
                try rt.e(.@"or", .{ .a = 0, .b = 20 });
                try rt.e(.@"or", .{ .a = 0, .b = 21 });
                try rt.br(.brbc, .z, nz);
                try rt.ldi(24, @backingInt(Code.divide));
                try rt.e(.movw, .{ .a = 22, .b = 14 });
                try a.branch(.jmp, 0, try rt.label(.stop));
                a.bind(nz);
                if (r == .div) {
                    // B == -1 and A == -2^31.
                    const ok = try a.newLabel();
                    try rt.e(.cpi, .{ .a = 18, .k = 0xff });
                    try rt.e(.cpc, .{ .a = 19, .b = 18 });
                    try rt.e(.cpc, .{ .a = 20, .b = 18 });
                    try rt.e(.cpc, .{ .a = 21, .b = 18 });
                    try rt.br(.brbc, .z, ok);
                    try rt.e(.cp, .{ .a = 22, .b = 1 });
                    try rt.e(.cpc, .{ .a = 23, .b = 1 });
                    try rt.e(.cpc, .{ .a = 24, .b = 1 });
                    try rt.ldi(16, 0x80);
                    try rt.e(.cpc, .{ .a = 25, .b = 16 });
                    try rt.br(.brbc, .z, ok);
                    try rt.ldi(24, @backingInt(Code.overflow));
                    try rt.e(.movw, .{ .a = 22, .b = 14 });
                    try a.branch(.jmp, 0, try rt.label(.stop));
                    a.bind(ok);
                }
                try rt.call(.divmod);
                if (r == .mod) {
                    try rt.e(.movw, .{ .a = 22, .b = 18 });
                    try rt.e(.movw, .{ .a = 24, .b = 20 });
                }
                try rt.e(.ret, .{});
            },
            .mul => {
                // A * B, signed, with a stop on overflow. r14:r15 the
                // line. The magnitudes multiply into 64 bits in r10..r13
                // (high) and A (low) by shift and add; a high part that
                // is not 0, or a low part past the range of the sign,
                // is an overflow.
                try rt.e(.eor, .{ .a = 17, .b = 17 });
                const apos = try a.newLabel();
                try rt.e(.sbrs, .{ .a = 25, .b = 7 });
                try a.branch(.rjmp, 0, apos);
                try rt.e(.ori, .{ .a = 17, .k = 1 });
                try rt.call(.neg_a);
                a.bind(apos);
                const bpos = try a.newLabel();
                try rt.e(.sbrs, .{ .a = 21, .b = 7 });
                try a.branch(.rjmp, 0, bpos);
                try rt.e(.subi, .{ .a = 17, .k = 0xff });
                try rt.call(.neg_b);
                a.bind(bpos);
                // r10..r13 high, r22..r25 low; the multiplier in A shifts
                // out at the bottom.
                for ([_]u8{ 10, 11, 12, 13 }) |x| try rt.e(.eor, .{ .a = x, .b = x });
                try rt.ldi(16, 32);
                // C goes into the top at the first shift: clear it.
                try rt.e(.bclr, .{ .b = 0 });
                const loop = try a.newLabel();
                const noadd = try a.newLabel();
                a.bind(loop);
                try rt.e(.sbrs, .{ .a = 22, .b = 0 });
                try a.branch(.rjmp, 0, noadd);
                try rt.e(.add, .{ .a = 10, .b = 18 });
                try rt.e(.adc, .{ .a = 11, .b = 19 });
                try rt.e(.adc, .{ .a = 12, .b = 20 });
                try rt.e(.adc, .{ .a = 13, .b = 21 });
                a.bind(noadd);
                // Shift the 65 bits right: C, r13..r10, r25..r22.
                try rt.e(.ror, .{ .a = 13 });
                try rt.e(.ror, .{ .a = 12 });
                try rt.e(.ror, .{ .a = 11 });
                try rt.e(.ror, .{ .a = 10 });
                try rt.e(.ror, .{ .a = 25 });
                try rt.e(.ror, .{ .a = 24 });
                try rt.e(.ror, .{ .a = 23 });
                try rt.e(.ror, .{ .a = 22 });
                // The add of the next round needs C clear before it.
                try rt.e(.bclr, .{ .b = 0 });
                try rt.e(.dec, .{ .a = 16 });
                try rt.br(.brbc, .z, loop);
                // The high part must be 0.
                const ovf = try a.newLabel();
                try rt.e(.mov, .{ .a = 0, .b = 10 });
                try rt.e(.@"or", .{ .a = 0, .b = 11 });
                try rt.e(.@"or", .{ .a = 0, .b = 12 });
                try rt.e(.@"or", .{ .a = 0, .b = 13 });
                try rt.br(.brbc, .z, ovf);
                // bit 0 of r17: the sign of the result.
                const neg = try a.newLabel();
                try rt.e(.sbrc, .{ .a = 17, .b = 0 });
                try a.branch(.rjmp, 0, neg);
                // A positive result must be below 2^31.
                try rt.e(.sbrc, .{ .a = 25, .b = 7 });
                try a.branch(.rjmp, 0, ovf);
                try rt.e(.ret, .{});
                a.bind(neg);
                // A negative result: at most 2^31, then negate.
                const fits = try a.newLabel();
                try rt.e(.sbrs, .{ .a = 25, .b = 7 });
                try a.branch(.rjmp, 0, fits);
                try rt.e(.cp, .{ .a = 22, .b = 1 });
                try rt.e(.cpc, .{ .a = 23, .b = 1 });
                try rt.e(.cpc, .{ .a = 24, .b = 1 });
                try rt.ldi(16, 0x80);
                try rt.e(.cpc, .{ .a = 25, .b = 16 });
                try rt.br(.brbc, .z, ovf);
                a.bind(fits);
                try a.branch(.jmp, 0, try rt.label(.neg_a));
                a.bind(ovf);
                try rt.ldi(24, @backingInt(Code.overflow));
                try rt.e(.movw, .{ .a = 22, .b = 14 });
                try a.branch(.jmp, 0, try rt.label(.stop));
            },
            .shl, .shr => {
                // A << B or A >> B. r14:r15 the line. A negative count
                // stops; a count past 31 gives 0 or the sign for >>, and
                // an overflow for << of a value that is not 0.
                const ok = try a.newLabel();
                try rt.e(.sbrs, .{ .a = 21, .b = 7 });
                try a.branch(.rjmp, 0, ok);
                try rt.ldi(24, @backingInt(Code.shift));
                try rt.e(.movw, .{ .a = 22, .b = 14 });
                try a.branch(.jmp, 0, try rt.label(.stop));
                a.bind(ok);
                // Clamp the count to 32 in r16.
                try rt.e(.mov, .{ .a = 16, .b = 18 });
                const small = try a.newLabel();
                try rt.e(.mov, .{ .a = 0, .b = 19 });
                try rt.e(.@"or", .{ .a = 0, .b = 20 });
                try rt.e(.@"or", .{ .a = 0, .b = 21 });
                const big = try a.newLabel();
                try rt.br(.brbc, .z, big);
                try rt.e(.cpi, .{ .a = 16, .k = 33 });
                try rt.br(.brbs, .c, small);
                a.bind(big);
                try rt.ldi(16, 32);
                a.bind(small);
                const loop = try a.newLabel();
                const end = try a.newLabel();
                a.bind(loop);
                try rt.e(.cpi, .{ .a = 16, .k = 0 });
                try rt.br(.brbs, .z, end);
                if (r == .shr) {
                    try rt.e(.asr, .{ .a = 25 });
                    try rt.e(.ror, .{ .a = 24 });
                    try rt.e(.ror, .{ .a = 23 });
                    try rt.e(.ror, .{ .a = 22 });
                } else {
                    // A shift by one keeps the value when bits 31 and 30
                    // are equal: V of r25 + r25 is their xor.
                    const vok = try a.newLabel();
                    try rt.e(.mov, .{ .a = 0, .b = 25 });
                    try rt.e(.add, .{ .a = 0, .b = 0 });
                    try rt.br(.brbc, .v, vok);
                    try rt.ldi(24, @backingInt(Code.overflow));
                    try rt.e(.movw, .{ .a = 22, .b = 14 });
                    try a.branch(.jmp, 0, try rt.label(.stop));
                    a.bind(vok);
                    try rt.e(.add, .{ .a = 22, .b = 22 });
                    try rt.e(.adc, .{ .a = 23, .b = 23 });
                    try rt.e(.adc, .{ .a = 24, .b = 24 });
                    try rt.e(.adc, .{ .a = 25, .b = 25 });
                }
                try rt.e(.dec, .{ .a = 16 });
                try a.branch(.rjmp, 0, loop);
                a.bind(end);
                try rt.e(.ret, .{});
            },
            .pin_addr => {
                // A: a pin number. Gives X = the address of PINx and r0
                // the mask, or stops with `pin` at the line in r14:r15.
                const ok = try a.newLabel();
                const bad = try a.newLabel();
                try rt.e(.mov, .{ .a = 0, .b = 23 });
                try rt.e(.@"or", .{ .a = 0, .b = 24 });
                try rt.e(.@"or", .{ .a = 0, .b = 25 });
                try rt.br(.brbc, .z, bad);
                try rt.e(.cpi, .{ .a = 22, .k = @intCast(rt.board.pins.len) });
                try rt.br(.brbs, .c, ok);
                a.bind(bad);
                try rt.ldi(24, @backingInt(Code.pin));
                try rt.e(.movw, .{ .a = 22, .b = 14 });
                try a.branch(.jmp, 0, try rt.label(.stop));
                a.bind(ok);
                // Z = table + 4 * pin.
                try rt.ldz(rt.pin_table);
                for (0..4) |_| {
                    try rt.e(.add, .{ .a = 30, .b = 22 });
                    try rt.e(.adc, .{ .a = 31, .b = 1 });
                }
                try rt.e(.lpm_zp, .{ .a = 26 });
                try rt.e(.lpm_zp, .{ .a = 27 });
                try rt.e(.lpm_zp, .{ .a = 0 });
                try rt.e(.lpm_z, .{ .a = 6 });
                try rt.e(.ret, .{});
            },
            .pin_check => {
                // r6 is not 0 for a reserved pin: stop.
                const ok = try a.newLabel();
                try rt.e(.cp, .{ .a = 6, .b = 1 });
                try rt.br(.brbs, .z, ok);
                try rt.ldi(24, @backingInt(Code.reserved));
                try rt.e(.movw, .{ .a = 22, .b = 14 });
                try a.branch(.jmp, 0, try rt.label(.stop));
                a.bind(ok);
                try rt.e(.ret, .{});
            },
            .pin_mode => {
                // A pin, B mode: 0 in, 1 out, 2 in with the pull-up.
                try rt.call(.pin_addr);
                try rt.e(.in, .{ .a = 2, .k = 0x3f });
                try rt.e(.bclr, .{ .b = 7 });
                // DDR at X+1, PORT at X+2.
                try rt.call(.pin_check);
                try rt.e(.movw, .{ .a = 30, .b = 26 });
                try rt.e(.ldd_z, .{ .a = 3, .k = 1 });
                try rt.e(.ldd_z, .{ .a = 4, .k = 2 });
                try rt.e(.mov, .{ .a = 5, .b = 0 });
                try rt.e(.com, .{ .a = 5 });
                try rt.e(.@"and", .{ .a = 3, .b = 5 });
                try rt.e(.@"and", .{ .a = 4, .b = 5 });
                const notout = try a.newLabel();
                const setport = try a.newLabel();
                try rt.e(.cpi, .{ .a = 18, .k = 1 });
                try rt.br(.brbc, .z, notout);
                try rt.e(.@"or", .{ .a = 3, .b = 0 });
                a.bind(notout);
                try rt.e(.cpi, .{ .a = 18, .k = 2 });
                try rt.br(.brbc, .z, setport);
                try rt.e(.@"or", .{ .a = 4, .b = 0 });
                a.bind(setport);
                try rt.e(.std_z, .{ .a = 4, .k = 2 });
                try rt.e(.std_z, .{ .a = 3, .k = 1 });
                try rt.e(.out, .{ .a = 2, .k = 0x3f });
                try rt.e(.ret, .{});
            },
            .pin_write => {
                // A pin, B value: 0 low, else high.
                try rt.call(.pin_addr);
                try rt.call(.pin_check);
                try rt.e(.movw, .{ .a = 30, .b = 26 });
                try rt.e(.in, .{ .a = 2, .k = 0x3f });
                try rt.e(.bclr, .{ .b = 7 });
                try rt.e(.ldd_z, .{ .a = 3, .k = 2 });
                try rt.e(.mov, .{ .a = 5, .b = 0 });
                try rt.e(.com, .{ .a = 5 });
                try rt.e(.@"and", .{ .a = 3, .b = 5 });
                try rt.e(.@"or", .{ .a = 18, .b = 19 });
                try rt.e(.@"or", .{ .a = 18, .b = 20 });
                try rt.e(.@"or", .{ .a = 18, .b = 21 });
                const low = try a.newLabel();
                try rt.br(.brbs, .z, low);
                try rt.e(.@"or", .{ .a = 3, .b = 0 });
                a.bind(low);
                try rt.e(.std_z, .{ .a = 3, .k = 2 });
                try rt.e(.out, .{ .a = 2, .k = 0x3f });
                try rt.e(.ret, .{});
            },
            .pin_toggle => {
                try rt.call(.pin_addr);
                try rt.call(.pin_check);
                try rt.e(.movw, .{ .a = 30, .b = 26 });
                try rt.e(.in, .{ .a = 2, .k = 0x3f });
                try rt.e(.bclr, .{ .b = 7 });
                try rt.e(.ldd_z, .{ .a = 3, .k = 2 });
                try rt.e(.eor, .{ .a = 3, .b = 0 });
                try rt.e(.std_z, .{ .a = 3, .k = 2 });
                try rt.e(.out, .{ .a = 2, .k = 0x3f });
                try rt.e(.ret, .{});
            },
            .pin_read => {
                // A pin. Gives A = 0 or 1 from PINx.
                try rt.call(.pin_addr);
                try rt.e(.movw, .{ .a = 30, .b = 26 });
                try rt.e(.ldd_z, .{ .a = 3, .k = 0 });
                try rt.e(.eor, .{ .a = 22, .b = 22 });
                try rt.e(.eor, .{ .a = 23, .b = 23 });
                try rt.e(.movw, .{ .a = 24, .b = 22 });
                try rt.e(.@"and", .{ .a = 3, .b = 0 });
                const zero = try a.newLabel();
                try rt.br(.brbs, .z, zero);
                try rt.e(.inc, .{ .a = 22 });
                a.bind(zero);
                try rt.e(.ret, .{});
            },
            .adc => {
                // A: a channel. Gives A = 0 to 1023.
                const ok = try a.newLabel();
                const bad = try a.newLabel();
                try rt.e(.mov, .{ .a = 0, .b = 23 });
                try rt.e(.@"or", .{ .a = 0, .b = 24 });
                try rt.e(.@"or", .{ .a = 0, .b = 25 });
                try rt.br(.brbc, .z, bad);
                try rt.e(.cpi, .{ .a = 22, .k = rt.board.analog_count });
                try rt.br(.brbs, .c, ok);
                a.bind(bad);
                try rt.ldi(24, @backingInt(Code.channel));
                try rt.e(.movw, .{ .a = 22, .b = 14 });
                try a.branch(.jmp, 0, try rt.label(.stop));
                a.bind(ok);
                // ADMUX: AVcc and the low 3 bits; ADCSRB: MUX5 for 8 to 15.
                try rt.e(.mov, .{ .a = 24, .b = 22 });
                try rt.e(.andi, .{ .a = 24, .k = 7 });
                try rt.e(.ori, .{ .a = 24, .k = 0x40 });
                try rt.e(.sts, .{ .a = 24, .k = reg.ADMUX });
                if (rt.board.adcsrb != 0) {
                    try rt.e(.eor, .{ .a = 24, .b = 24 });
                    try rt.e(.sbrc, .{ .a = 22, .b = 3 });
                    try rt.e(.ldi, .{ .a = 24, .k = 8 });
                    try rt.e(.sts, .{ .a = 24, .k = rt.board.adcsrb });
                }
                try rt.ldi(24, 0xc7);
                try rt.e(.sts, .{ .a = 24, .k = reg.ADCSRA });
                const wait = try a.newLabel();
                a.bind(wait);
                try rt.e(.lds, .{ .a = 24, .k = reg.ADCSRA });
                try rt.e(.sbrc, .{ .a = 24, .b = 6 });
                try a.branch(.rjmp, 0, wait);
                try rt.e(.lds, .{ .a = 22, .k = reg.ADCL });
                try rt.e(.lds, .{ .a = 23, .k = reg.ADCH });
                try rt.e(.eor, .{ .a = 24, .b = 24 });
                try rt.e(.eor, .{ .a = 25, .b = 25 });
                try rt.e(.ret, .{});
            },
            .millis => {
                try rt.e(.in, .{ .a = 0, .k = 0x3f });
                try rt.e(.bclr, .{ .b = 7 });
                for (0..4) |i| try rt.e(.lds, .{ .a = @intCast(22 + i), .k = rt.millis_addr + @as(i32, @intCast(i)) });
                try rt.e(.out, .{ .a = 0, .k = 0x3f });
                try rt.e(.ret, .{});
            },
            .delay => {
                // A: milliseconds. Waits until the counter has moved by A.
                // A count below 1 waits for nothing.
                const end = try a.newLabel();
                try rt.e(.sbrc, .{ .a = 25, .b = 7 });
                try a.branch(.rjmp, 0, end);
                try rt.e(.movw, .{ .a = 10, .b = 22 });
                try rt.e(.movw, .{ .a = 12, .b = 24 });
                try rt.call(.millis);
                try rt.e(.movw, .{ .a = 14, .b = 22 });
                try rt.e(.movw, .{ .a = 16, .b = 24 });
                const wait = try a.newLabel();
                a.bind(wait);
                try rt.call(.millis);
                try rt.e(.sub, .{ .a = 22, .b = 14 });
                try rt.e(.sbc, .{ .a = 23, .b = 15 });
                try rt.e(.sbc, .{ .a = 24, .b = 16 });
                try rt.e(.sbc, .{ .a = 25, .b = 17 });
                try rt.e(.cp, .{ .a = 22, .b = 10 });
                try rt.e(.cpc, .{ .a = 23, .b = 11 });
                try rt.e(.cpc, .{ .a = 24, .b = 12 });
                try rt.e(.cpc, .{ .a = 25, .b = 13 });
                try rt.br(.brbs, .c, wait);
                a.bind(end);
                try rt.e(.ret, .{});
            },
            .uart_read => {
                // Gives A = the next byte of UART0, or -1.
                try rt.e(.lds, .{ .a = 0, .k = reg.UCSR0A });
                try rt.ldi(22, 0xff);
                try rt.ldi(23, 0xff);
                try rt.e(.movw, .{ .a = 24, .b = 22 });
                try rt.e(.sbrs, .{ .a = 0, .b = 7 });
                try rt.e(.ret, .{});
                try rt.e(.lds, .{ .a = 22, .k = reg.UDR0 });
                try rt.e(.eor, .{ .a = 23, .b = 23 });
                try rt.e(.eor, .{ .a = 24, .b = 24 });
                try rt.e(.eor, .{ .a = 25, .b = 25 });
                try rt.e(.ret, .{});
            },
            .eeprom_addr => {
                // A: an address. Checks it, waits for a write to end,
                // and sets EEAR.
                const ok = try a.newLabel();
                const bad = try a.newLabel();
                const size = rt.board.mcu.eeprom_size;
                try rt.e(.mov, .{ .a = 0, .b = 24 });
                try rt.e(.@"or", .{ .a = 0, .b = 25 });
                try rt.br(.brbc, .z, bad);
                try rt.ldi(26, size);
                try rt.ldi(27, size >> 8);
                try rt.e(.cp, .{ .a = 22, .b = 26 });
                try rt.e(.cpc, .{ .a = 23, .b = 27 });
                try rt.br(.brbs, .c, ok);
                a.bind(bad);
                try rt.ldi(24, @backingInt(Code.eeprom));
                try rt.e(.movw, .{ .a = 22, .b = 14 });
                try a.branch(.jmp, 0, try rt.label(.stop));
                a.bind(ok);
                const wait = try a.newLabel();
                a.bind(wait);
                try rt.e(.sbic, .{ .k = reg.EECR - 0x20, .b = 1 });
                try a.branch(.rjmp, 0, wait);
                try rt.e(.out, .{ .a = 23, .k = reg.EEARH - 0x20 });
                try rt.e(.out, .{ .a = 22, .k = reg.EEARL - 0x20 });
                try rt.e(.ret, .{});
            },
            .eeprom_read => {
                try rt.call(.eeprom_addr);
                try rt.e(.sbi, .{ .k = reg.EECR - 0x20, .b = 0 });
                try rt.e(.in, .{ .a = 22, .k = reg.EEDR - 0x20 });
                try rt.e(.eor, .{ .a = 23, .b = 23 });
                try rt.e(.eor, .{ .a = 24, .b = 24 });
                try rt.e(.eor, .{ .a = 25, .b = 25 });
                try rt.e(.ret, .{});
            },
            .eeprom_write => {
                // A address, B value (the low byte).
                try rt.call(.eeprom_addr);
                try rt.e(.out, .{ .a = 18, .k = reg.EEDR - 0x20 });
                try rt.e(.in, .{ .a = 0, .k = 0x3f });
                try rt.e(.bclr, .{ .b = 7 });
                try rt.e(.sbi, .{ .k = reg.EECR - 0x20, .b = 2 });
                try rt.e(.sbi, .{ .k = reg.EECR - 0x20, .b = 1 });
                try rt.e(.out, .{ .a = 0, .k = 0x3f });
                try rt.e(.ret, .{});
            },
        }
    }
};

/// X = the byte of the frame for the pixel r22 x, r20 y; r17 = its bit.
/// Uses r16.
fn gfxAddr(rt: *Rt) !void {
    const a = rt.a;
    const neg: u16 = 0 -% rt.gfx;
    try rt.e(.mov, .{ .a = 26, .b = 20 });
    try rt.e(.eor, .{ .a = 27, .b = 27 });
    for (0..4) |_| {
        try rt.e(.add, .{ .a = 26, .b = 26 });
        try rt.e(.adc, .{ .a = 27, .b = 27 });
    }
    try rt.e(.mov, .{ .a = 16, .b = 22 });
    for (0..3) |_| try rt.e(.lsr, .{ .a = 16 });
    try rt.e(.add, .{ .a = 26, .b = 16 });
    try rt.e(.adc, .{ .a = 27, .b = 1 });
    try rt.e(.subi, .{ .a = 26, .k = @intCast(neg & 0xff) });
    try rt.e(.sbci, .{ .a = 27, .k = @intCast(neg >> 8) });
    // r17 = 0x80 >> (x & 7).
    try rt.e(.mov, .{ .a = 16, .b = 22 });
    try rt.e(.andi, .{ .a = 16, .k = 7 });
    try rt.ldi(17, 0x80);
    const m1 = try a.newLabel();
    const m1d = try a.newLabel();
    a.bind(m1);
    try rt.e(.subi, .{ .a = 16, .k = 1 });
    try rt.br(.brbs, .c, m1d);
    try rt.e(.lsr, .{ .a = 17 });
    try a.branch(.rjmp, 0, m1);
    a.bind(m1d);
}
