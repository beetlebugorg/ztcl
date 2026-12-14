//! A simulator of an AVR core, for the tests of `ztcl avr` and for
//! `ztcl avr run` (docs/dev/avr-aot.md).
//!
//! The core has the flash as 16-bit words and the data space as bytes.
//! The data space has the 32 registers at 0x00, the 64 I/O registers at
//! 0x20, the extended I/O registers at 0x60, and the SRAM after them, as
//! the data sheet of each MCU gives. SREG, SP, RAMPZ, and EIND live at
//! their I/O addresses, so `in`, `out`, `ld`, and `st` reach them as on
//! the chip.
//!
//! `load` decodes each word of the flash with `dis.decode` one time, so
//! the assembler of `enc.zig` is also the table of the simulator. Each
//! word decodes on its own, as the chip reads it: a jump into the second
//! word of a two-word form runs that word as an instruction. A word that
//! is no form decodes to null, and a jump to it stops the run with
//! `bad_op`.
//!
//! `step` runs one instruction and adds its cycles. The flags and the
//! cycles follow the AVR Instruction Set Manual (Microchip DS40002198)
//! for the AVRe+ core: `rcall`, `icall`, and `ret` take one cycle more,
//! and `call` and the returns move one byte more, on an MCU with a
//! 3-byte program counter. A return address goes on the stack with its
//! low byte first, so it is big-endian in memory.
//!
//! The run stops at `break`, at `sleep` with the I flag clear, at the
//! cycle limit, and at an address out of range. A stop is never a panic
//! of the host.
//!
//! The fake board has the parts that the runtime of `rt.zig` uses.
//! UART0: a write to UDR0 appends the byte to `out`, and UCSR0A reads as
//! ready to send, and with a received byte when `in` has one. Timer0:
//! the prescaler, the normal mode, and the CTC mode, with the interrupt
//! of a match of OCR0A. Timer1: the prescaler of 1 or 8 and the CTC
//! mode with the interrupt of a match of OCR1A, which comes before the
//! one of Timer0, as its vector is lower. The ADC: a
//! conversion ends at once with the value of `adc_in`. The pins: PINx
//! reads the PORTx bit of an output; an input reads the level that
//! `drive` gives it, or 1 with its pull-up, or 0. The EEPROM: a read
//! and a write of one byte, with the write at once. Each other I/O
//! register is memory, and `trace` records the writes to them.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const enc = @import("enc.zig");
const dis = @import("dis.zig");

/// The sizes of one MCU.
pub const Mcu = struct {
    name: []const u8,
    flash_words: u32,
    /// The size of the data space, registers and I/O included.
    data_size: u32,
    /// 2 or 3: the bytes of a return address.
    pc_bytes: u2,
    eeprom_size: u16,
    /// The first address of the SRAM.
    ram_start: u16,
    /// The word address of the TIMER0_COMPA vector.
    timer0_vector: u32,
    /// The word address of the TIMER1_COMPA vector.
    timer1_vector: u32 = 0,
    /// The count of vectors, the reset vector included.
    vectors: u32,
    udr0: u16 = 0xc6,
    ucsr0a: u16 = 0xc0,
    /// The 3 bytes of the signature, as the bootloader reads them.
    sig: [3]u8 = .{ 0, 0, 0 },
    /// The bytes of a page of the flash.
    page: u16 = 256,
};

pub const atmega2560: Mcu = .{ .name = "atmega2560", .flash_words = 128 * 1024, .data_size = 0x2200, .pc_bytes = 3, .ram_start = 0x200, .eeprom_size = 4096, .timer0_vector = 0x2a, .timer1_vector = 0x22, .vectors = 57, .sig = .{ 0x1e, 0x98, 0x01 } };
pub const atmega1284p: Mcu = .{ .name = "atmega1284p", .flash_words = 64 * 1024, .data_size = 0x4100, .pc_bytes = 2, .ram_start = 0x100, .eeprom_size = 4096, .timer0_vector = 0x20, .timer1_vector = 0x1a, .vectors = 35, .sig = .{ 0x1e, 0x97, 0x05 } };
pub const atmega328p: Mcu = .{ .name = "atmega328p", .flash_words = 16 * 1024, .data_size = 0x0900, .pc_bytes = 2, .ram_start = 0x100, .eeprom_size = 1024, .timer0_vector = 0x1c, .timer1_vector = 0x16, .vectors = 26, .sig = .{ 0x1e, 0x95, 0x0f }, .page = 128 };

/// The data addresses of the core registers.
pub const SREG = 0x5f;
pub const SPH = 0x5e;
pub const SPL = 0x5d;
pub const EIND = 0x5c;
pub const RAMPZ = 0x5b;
pub const GPIOR0 = 0x3e;
const EECR = 0x3f;
const EEDR = 0x40;
const EEARL = 0x41;
const TIFR0 = 0x35;
const TIFR1 = 0x36;
const TCCR1B = 0x81;
const OCR1AL = 0x88;
const OCR1AH = 0x89;
const TIMSK1 = 0x6f;
const TCCR0A = 0x44;
const TCCR0B = 0x45;
const TCNT0 = 0x46;
const OCR0A = 0x47;
const TIMSK0 = 0x6e;
const ADCL = 0x78;
const ADCH = 0x79;
const ADCSRA = 0x7a;
const ADCSRB = 0x7b;
const ADMUX = 0x7c;

/// The PINx registers of the ports A to L. DDRx and PORTx follow each.
pub const pin_regs = [_]u16{ 0x20, 0x23, 0x26, 0x29, 0x2c, 0x2f, 0x32, 0x100, 0x103, 0x106, 0x109 };

/// A write to an I/O register, for the pin trace.
pub const Write = struct { cycle: u64, addr: u16, value: u8 };

/// The bits of SREG.
pub const C: u8 = 1 << 0;
pub const Z: u8 = 1 << 1;
pub const N: u8 = 1 << 2;
pub const V: u8 = 1 << 3;
pub const S: u8 = 1 << 4;
pub const H: u8 = 1 << 5;
pub const T: u8 = 1 << 6;
pub const I: u8 = 1 << 7;

pub const Stop = enum {
    /// A `break`.
    halt,
    /// A `sleep` with the I flag clear: nothing can wake the core.
    sleep,
    /// The cycle limit of `run`.
    cycles,
    /// A word that is no instruction, or `spm`.
    bad_op,
    /// A program counter past the flash.
    bad_pc,
    /// A data address past the data space.
    bad_addr,
};

pub const Cpu = struct {
    gpa: std.mem.Allocator,
    mcu: Mcu,
    flash: []u16,
    code: []?dis.Inst,
    data: []u8,
    /// The word address of the next instruction.
    pc: u32 = 0,
    cycles: u64 = 0,
    /// The bytes that the program wrote to UDR0.
    out: std.ArrayList(u8) = .empty,
    /// The bytes for the program to read from UDR0.
    in: std.ArrayList(u8) = .empty,
    in_at: usize = 0,
    eeprom: [4096]u8 = @splat(0xff),
    /// The pins that something outside drives, and their levels, for
    /// each port of `pin_regs`.
    ext_mask: [pin_regs.len]u8 = @splat(0),
    ext_level: [pin_regs.len]u8 = @splat(0),
    /// The value of each ADC channel, 0 to 1023.
    adc_in: [16]u16 = @splat(0),
    /// When set, each write to an I/O register from 0x20 to 0x1ff, other
    /// than UDR0, SREG, and SP, goes on this list.
    trace: ?*std.ArrayList(Write) = null,
    /// A display on the pins of one port, which sees each write to it.
    lcd: ?*@import("st7920.zig").St7920 = null,
    /// The cycles of Timer0 before its next tick.
    t0_left: u32 = 0,
    t1_left: u32 = 0,
    tcnt1: u16 = 0,
    /// Set by `sei` and `reti`: the next instruction runs before an
    /// interrupt, as on the chip.
    irq_hold: bool = false,

    pub fn init(gpa: std.mem.Allocator, mcu: Mcu) !Cpu {
        const flash = try gpa.alloc(u16, mcu.flash_words);
        errdefer gpa.free(flash);
        @memset(flash, 0xffff);
        const code = try gpa.alloc(?dis.Inst, mcu.flash_words);
        errdefer gpa.free(code);
        @memset(code, null);
        const data = try gpa.alloc(u8, mcu.data_size);
        var c: Cpu = .{ .gpa = gpa, .mcu = mcu, .flash = flash, .code = code, .data = data };
        c.reset();
        return c;
    }

    pub fn deinit(self: *Cpu) void {
        self.gpa.free(self.flash);
        self.gpa.free(self.code);
        self.gpa.free(self.data);
        self.out.deinit(self.gpa);
        self.in.deinit(self.gpa);
    }

    /// Clears the data space and sets SP to the end of the SRAM.
    pub fn reset(self: *Cpu) void {
        @memset(self.data, 0);
        self.setSp(@intCast(self.mcu.data_size - 1));
        self.pc = 0;
        self.cycles = 0;
    }

    /// Writes `words` to the flash at the word address `at`, and decodes
    /// them.
    pub fn load(self: *Cpu, at: u32, words: []const u16) error{Range}!void {
        if (at + words.len > self.flash.len) return error.Range;
        @memcpy(self.flash[at..][0..words.len], words);
        // The word before `at` can be the first word of a two-word form.
        var i: usize = if (at > 0) at - 1 else at;
        while (i < at + words.len) : (i += 1) self.code[i] = dis.decode(self.flash[i..]);
    }

    pub fn r(self: *const Cpu, n: u8) u8 {
        return self.data[n];
    }

    pub fn setR(self: *Cpu, n: u8, v: u8) void {
        self.data[n] = v;
    }

    /// The register pair n+1:n.
    pub fn pair(self: *const Cpu, n: u8) u16 {
        return @as(u16, self.data[n + 1]) << 8 | self.data[n];
    }

    pub fn setPair(self: *Cpu, n: u8, v: u16) void {
        self.data[n] = @truncate(v);
        self.data[n + 1] = @truncate(v >> 8);
    }

    pub fn sreg(self: *const Cpu) u8 {
        return self.data[SREG];
    }

    pub fn sp(self: *const Cpu) u16 {
        return @as(u16, self.data[SPH]) << 8 | self.data[SPL];
    }

    pub fn setSp(self: *Cpu, v: u16) void {
        self.data[SPL] = @truncate(v);
        self.data[SPH] = @truncate(v >> 8);
    }

    fn flag(self: *const Cpu, f: u8) bool {
        return self.data[SREG] & f != 0;
    }

    /// Sets the flags of `mask` to `bits`, and keeps the others.
    fn setFlags(self: *Cpu, mask: u8, bits: u8) void {
        self.data[SREG] = (self.data[SREG] & ~mask) | (bits & mask);
    }

    /// Drives pin `bit` of the port with PINx at `pin_reg` from outside,
    /// or stops driving it with null.
    pub fn drive(self: *Cpu, pin_reg: u16, bit: u3, level: ?u1) void {
        const i = std.mem.indexOfScalar(u16, &pin_regs, pin_reg) orelse return;
        const m = @as(u8, 1) << bit;
        if (level) |l| {
            self.ext_mask[i] |= m;
            if (l == 1) self.ext_level[i] |= m else self.ext_level[i] &= ~m;
        } else self.ext_mask[i] &= ~m;
    }

    fn readData(self: *Cpu, a: u32) error{Addr}!u8 {
        if (a >= self.data.len) return error.Addr;
        // PINx: an output reads its PORT bit; an input reads the level
        // from outside, or 1 with the pull-up (PORT set), or 0.
        if (a < self.mcu.ram_start) if (std.mem.indexOfScalar(u16, &pin_regs, @intCast(a))) |i| {
            const ddr = self.data[a + 1];
            const port = self.data[a + 2];
            const ext = (self.ext_level[i] & self.ext_mask[i]) | (port & ~self.ext_mask[i]);
            return (ddr & port) | (~ddr & ext);
        };
        if (a == self.mcu.ucsr0a) {
            const rx: u8 = if (self.in_at < self.in.items.len) 0x80 else 0;
            return rx | 0x20 | (self.data[a] & 0x5f);
        }
        if (a == self.mcu.udr0) {
            if (self.in_at < self.in.items.len) {
                self.in_at += 1;
                return self.in.items[self.in_at - 1];
            }
            return 0;
        }
        return self.data[a];
    }

    fn writeData(self: *Cpu, a: u32, v: u8) error{ Addr, OutOfMemory }!void {
        if (a >= self.data.len) return error.Addr;
        if (a == self.mcu.udr0) {
            try self.out.append(self.gpa, v);
            return;
        }
        if (self.trace) |t| if (a >= 0x20 and a < 0x200 and a != SREG and a != SPL and a != SPH) {
            try t.append(self.gpa, .{ .cycle = self.cycles, .addr = @intCast(a), .value = v });
        };
        defer if (self.lcd) |l| if (a < 0x200) l.write(@intCast(a), self.data[a]);
        switch (a) {
            // A 1 clears a flag of TIFR0.
            TIFR0, TIFR1 => self.data[a] &= ~v,
            EECR => {
                const ar = (@as(u16, self.data[EEARL + 1]) << 8 | self.data[EEARL]) % self.mcu.eeprom_size;
                // EERE reads at once. EEPE with EEMPE writes at once and
                // clears EEMPE. EEMPE alone stays set for the next write.
                if (v & 1 != 0) self.data[EEDR] = self.eeprom[ar];
                if (v & 2 != 0 and v & 4 != 0) {
                    self.eeprom[ar] = self.data[EEDR];
                    self.data[a] = v & ~@as(u8, 7);
                } else self.data[a] = v & ~@as(u8, 3);
            },
            ADCSRA => {
                self.data[a] = v;
                if (v & 0xc0 == 0xc0) {
                    const ch = (self.data[ADMUX] & 7) + (if (self.data[ADCSRB] & 8 != 0) @as(u8, 8) else 0);
                    const x = self.adc_in[ch] & 0x3ff;
                    self.data[ADCL] = @truncate(x);
                    self.data[ADCH] = @truncate(x >> 8);
                    self.data[a] = (v & ~@as(u8, 0x40)) | 0x10;
                }
            },
            else => self.data[a] = v,
        }
    }

    /// Moves Timer0 by `cyc` cycles: the prescaler of TCCR0B, and the
    /// clear on a match of OCR0A in CTC mode.
    fn timer0(self: *Cpu, cyc: u32) void {
        const pre: u32 = switch (self.data[TCCR0B] & 7) {
            1 => 1,
            2 => 8,
            3 => 64,
            4 => 256,
            5 => 1024,
            else => return,
        };
        var left = cyc;
        while (left > 0) {
            if (self.t0_left == 0) self.t0_left = pre;
            const n = @min(left, self.t0_left);
            self.t0_left -= n;
            left -= n;
            if (self.t0_left == 0) {
                const ctc = self.data[TCCR0A] & 2 != 0;
                if (ctc and self.data[TCNT0] == self.data[OCR0A]) {
                    self.data[TCNT0] = 0;
                    self.data[TIFR0] |= 2;
                } else {
                    self.data[TCNT0] +%= 1;
                    if (self.data[TCNT0] == 0) self.data[TIFR0] |= 1;
                }
            }
        }
    }

    /// Moves Timer1 by `cyc` cycles in CTC mode (WGM12) with the
    /// prescaler 1 or 8.
    fn timer1(self: *Cpu, cyc: u32) void {
        const b = self.data[TCCR1B];
        const pre: u32 = switch (b & 7) {
            1 => 1,
            2 => 8,
            else => return,
        };
        const top = @as(u16, self.data[OCR1AH]) << 8 | self.data[OCR1AL];
        var left = cyc;
        while (left > 0) {
            if (self.t1_left == 0) self.t1_left = pre;
            const n = @min(left, self.t1_left);
            self.t1_left -= n;
            left -= n;
            if (self.t1_left == 0) {
                if (b & 8 != 0 and self.tcnt1 == top) {
                    self.tcnt1 = 0;
                    self.data[TIFR1] |= 2;
                } else self.tcnt1 +%= 1;
            }
        }
    }

    fn tick(self: *Cpu, cyc: u32) void {
        self.timer0(cyc);
        self.timer1(cyc);
    }

    /// Takes the interrupt of a match of Timer1 or of Timer0, when it is on.
    fn interrupt(self: *Cpu) !bool {
        if (self.irq_hold) {
            self.irq_hold = false;
            return false;
        }
        if (self.data[SREG] & I == 0) return false;
        var vector: u32 = undefined;
        if (self.data[TIFR1] & 2 != 0 and self.data[TIMSK1] & 2 != 0) {
            self.data[TIFR1] &= ~@as(u8, 2);
            vector = self.mcu.timer1_vector;
        } else if (self.data[TIFR0] & 2 != 0 and self.data[TIMSK0] & 2 != 0) {
            self.data[TIFR0] &= ~@as(u8, 2);
            vector = self.mcu.timer0_vector;
        } else return false;
        self.data[SREG] &= ~I;
        try self.pushPc(self.pc);
        self.pc = vector;
        self.cycles += 5;
        self.tick(5);
        return true;
    }

    fn push(self: *Cpu, v: u8) error{ Addr, OutOfMemory }!void {
        const s = self.sp();
        try self.writeData(s, v);
        self.setSp(s -% 1);
    }

    fn pop(self: *Cpu) error{Addr}!u8 {
        const s = self.sp() +% 1;
        self.setSp(s);
        return self.readData(s);
    }

    fn pushPc(self: *Cpu, ret: u32) !void {
        try self.push(@truncate(ret));
        try self.push(@truncate(ret >> 8));
        if (self.mcu.pc_bytes == 3) try self.push(@truncate(ret >> 16));
    }

    fn popPc(self: *Cpu) !u32 {
        var v: u32 = 0;
        if (self.mcu.pc_bytes == 3) v = @as(u32, try self.pop()) << 16;
        v |= @as(u32, try self.pop()) << 8;
        v |= try self.pop();
        return v;
    }

    /// The flash byte at the byte address `a`.
    fn flashByte(self: *const Cpu, a: u32) error{Addr}!u8 {
        const w = a >> 1;
        if (w >= self.flash.len) return error.Addr;
        return @truncate(self.flash[w] >> @intCast((a & 1) * 8));
    }

    /// The size in words of the instruction at `at`, for a skip.
    fn sizeAt(self: *const Cpu, at: u32) u32 {
        if (at >= self.code.len) return 1;
        return if (self.code[at]) |x| x.n else 1;
    }

    /// Runs until a stop, or until `limit` cycles.
    pub fn run(self: *Cpu, limit: u64) Stop {
        while (true) {
            if (self.cycles >= limit) return .cycles;
            if (self.step()) |s| return s;
        }
    }

    /// Runs one instruction. Returns a stop, or null.
    pub fn step(self: *Cpu) ?Stop {
        return self.exec() catch |e| switch (e) {
            error.Addr => .bad_addr,
            error.OutOfMemory => .bad_addr,
        };
    }

    fn exec(self: *Cpu) error{ Addr, OutOfMemory }!?Stop {
        _ = try self.interrupt();
        if (self.pc >= self.code.len) return .bad_pc;
        const ins = self.code[self.pc] orelse return .bad_op;
        const o = ins.o;
        const d = o.a;
        const next = self.pc + ins.n;
        var cyc: u32 = 1;
        var pc = next;
        switch (ins.f) {
            .add, .adc => {
                const c: u8 = if (ins.f == .adc and self.flag(C)) 1 else 0;
                self.data[d] = self.add8(self.data[d], self.data[o.b], c);
            },
            .sub, .sbc, .cp, .cpc => {
                const c: u8 = if ((ins.f == .sbc or ins.f == .cpc) and self.flag(C)) 1 else 0;
                const res = self.sub8(self.data[d], self.data[o.b], c, ins.f == .sbc or ins.f == .cpc);
                if (ins.f == .sub or ins.f == .sbc) self.data[d] = res;
            },
            .subi, .sbci, .cpi => {
                const k: u8 = @intCast(o.k);
                const c: u8 = if (ins.f == .sbci and self.flag(C)) 1 else 0;
                const res = self.sub8(self.data[d], k, c, ins.f == .sbci);
                if (ins.f != .cpi) self.data[d] = res;
            },
            .@"and", .@"or", .eor => {
                const a = self.data[d];
                const b = self.data[o.b];
                self.data[d] = self.logic(switch (ins.f) {
                    .@"and" => a & b,
                    .@"or" => a | b,
                    else => a ^ b,
                });
            },
            .andi, .ori => {
                const k: u8 = @intCast(o.k);
                self.data[d] = self.logic(if (ins.f == .andi) self.data[d] & k else self.data[d] | k);
            },
            .mov => self.data[d] = self.data[o.b],
            .ldi => self.data[d] = @intCast(o.k),
            .movw => {
                self.data[d] = self.data[o.b];
                self.data[d + 1] = self.data[o.b + 1];
            },
            .cpse => if (self.data[d] == self.data[o.b]) {
                const n = self.sizeAt(next);
                pc += n;
                cyc += n;
            },
            .mul, .muls, .mulsu, .fmul, .fmuls, .fmulsu => {
                self.mul(ins.f, self.data[d], self.data[o.b]);
                cyc = 2;
            },
            .com => {
                const res = ~self.data[d];
                self.data[d] = res;
                self.nzs(res, false, true);
            },
            .neg => {
                const a = self.data[d];
                const res = 0 -% a;
                self.data[d] = res;
                const h = ((res | a) >> 3) & 1;
                self.setFlags(H, if (h != 0) H else 0);
                self.nzs(res, res == 0x80, res != 0);
            },
            .swap => self.data[d] = (self.data[d] << 4) | (self.data[d] >> 4),
            .inc, .dec => {
                const a = self.data[d];
                const res = if (ins.f == .inc) a +% 1 else a -% 1;
                self.data[d] = res;
                const v = if (ins.f == .inc) a == 0x7f else a == 0x80;
                self.nzsKeepC(res, v);
            },
            .asr, .lsr, .ror => {
                const a = self.data[d];
                const c_in: u8 = if (self.flag(C)) 0x80 else 0;
                const res: u8 = switch (ins.f) {
                    .asr => (a >> 1) | (a & 0x80),
                    .lsr => a >> 1,
                    else => (a >> 1) | c_in,
                };
                self.data[d] = res;
                const c = a & 1 != 0;
                const n = res & 0x80 != 0;
                const v = n != c;
                self.setFlags(C | Z | N | V | S, (if (c) C else 0) | (if (res == 0) Z else 0) | (if (n) N else 0) | (if (v) V else 0) | (if (n != v) S else 0));
            },
            .adiw, .sbiw => {
                const a = self.pair(d);
                const k: u16 = @intCast(o.k);
                const res = if (ins.f == .adiw) a +% k else a -% k;
                self.setPair(d, res);
                const ah = a & 0x8000 != 0;
                const rh = res & 0x8000 != 0;
                const v = if (ins.f == .adiw) !ah and rh else ah and !rh;
                const c = if (ins.f == .adiw) !rh and ah else rh and !ah;
                self.setFlags(C | Z | N | V | S, (if (c) C else 0) | (if (res == 0) Z else 0) | (if (rh) N else 0) | (if (v) V else 0) | (if (rh != v) S else 0));
                cyc = 2;
            },
            .push => {
                try self.push(self.data[d]);
                cyc = 2;
            },
            .pop => {
                self.data[d] = try self.pop();
                cyc = 2;
            },
            .lpm_z, .lpm_zp, .lpm => {
                const z = self.pair(30);
                const v = try self.flashByte(z);
                if (ins.f == .lpm) self.data[0] = v else self.data[d] = v;
                if (ins.f == .lpm_zp) self.setPair(30, z +% 1);
                cyc = 3;
            },
            .elpm_z, .elpm_zp, .elpm => {
                const a: u32 = @as(u32, self.data[RAMPZ]) << 16 | self.pair(30);
                const v = try self.flashByte(a);
                if (ins.f == .elpm) self.data[0] = v else self.data[d] = v;
                if (ins.f == .elpm_zp) {
                    const n = a +% 1;
                    self.setPair(30, @truncate(n));
                    self.data[RAMPZ] = @truncate(n >> 16);
                }
                cyc = 3;
            },
            .ld_x, .ld_xp, .ld_mx, .ld_yp, .ld_my, .ld_zp, .ld_mz => {
                const p: u8 = switch (ins.f) {
                    .ld_x, .ld_xp, .ld_mx => 26,
                    .ld_yp, .ld_my => 28,
                    else => 30,
                };
                var a = self.pair(p);
                const pre = ins.f == .ld_mx or ins.f == .ld_my or ins.f == .ld_mz;
                if (pre) a -%= 1;
                self.data[d] = try self.readData(a);
                if (ins.f == .ld_xp or ins.f == .ld_yp or ins.f == .ld_zp) self.setPair(p, a +% 1) else if (pre) self.setPair(p, a);
                cyc = if (pre) 3 else 2;
            },
            .st_x, .st_xp, .st_mx, .st_yp, .st_my, .st_zp, .st_mz => {
                const p: u8 = switch (ins.f) {
                    .st_x, .st_xp, .st_mx => 26,
                    .st_yp, .st_my => 28,
                    else => 30,
                };
                var a = self.pair(p);
                const pre = ins.f == .st_mx or ins.f == .st_my or ins.f == .st_mz;
                if (pre) a -%= 1;
                try self.writeData(a, self.data[d]);
                if (ins.f == .st_xp or ins.f == .st_yp or ins.f == .st_zp) self.setPair(p, a +% 1) else if (pre) self.setPair(p, a);
                cyc = 2;
            },
            .ldd_y, .ldd_z => {
                const p: u8 = if (ins.f == .ldd_y) 28 else 30;
                self.data[d] = try self.readData(@as(u32, self.pair(p)) + @as(u32, @intCast(o.k)));
                cyc = 2;
            },
            .std_y, .std_z => {
                const p: u8 = if (ins.f == .std_y) 28 else 30;
                try self.writeData(@as(u32, self.pair(p)) + @as(u32, @intCast(o.k)), self.data[d]);
                cyc = 2;
            },
            .lds => {
                self.data[d] = try self.readData(@intCast(o.k));
                cyc = 2;
            },
            .sts => {
                try self.writeData(@intCast(o.k), self.data[d]);
                cyc = 2;
            },
            .in => self.data[d] = try self.readData(@as(u32, @intCast(o.k)) + 0x20),
            .out => try self.writeData(@as(u32, @intCast(o.k)) + 0x20, self.data[d]),
            .sbi, .cbi => {
                const a: u32 = @as(u32, @intCast(o.k)) + 0x20;
                const m: u8 = @as(u8, 1) << @intCast(o.b);
                const v = try self.readData(a);
                try self.writeData(a, if (ins.f == .sbi) v | m else v & ~m);
                cyc = 2;
            },
            .sbic, .sbis => {
                const v = try self.readData(@as(u32, @intCast(o.k)) + 0x20);
                const set = (v >> @intCast(o.b)) & 1 != 0;
                if (set == (ins.f == .sbis)) {
                    const n = self.sizeAt(next);
                    pc += n;
                    cyc += n;
                }
            },
            .sbrc, .sbrs => {
                const set = (self.data[d] >> @intCast(o.b)) & 1 != 0;
                if (set == (ins.f == .sbrs)) {
                    const n = self.sizeAt(next);
                    pc += n;
                    cyc += n;
                }
            },
            .bst => self.setFlags(T, if ((self.data[d] >> @intCast(o.b)) & 1 != 0) T else 0),
            .bld => {
                const m: u8 = @as(u8, 1) << @intCast(o.b);
                self.data[d] = if (self.flag(T)) self.data[d] | m else self.data[d] & ~m;
            },
            .bset => {
                self.data[SREG] |= @as(u8, 1) << @intCast(o.b);
                if (o.b == 7) self.irq_hold = true;
            },
            .bclr => self.data[SREG] &= ~(@as(u8, 1) << @intCast(o.b)),
            .nop, .wdr => {},
            .@"break" => {
                self.cycles += 1;
                return .halt;
            },
            .sleep => {
                self.cycles += 1;
                if (!self.flag(I)) return .sleep;
            },
            .spm => return .bad_op,
            .rjmp => {
                pc = wrap(self, @as(i64, next) + o.k);
                cyc = 2;
            },
            .jmp => {
                pc = @intCast(o.k);
                cyc = 3;
            },
            .ijmp => {
                pc = self.pair(30);
                cyc = 2;
            },
            .eijmp => {
                pc = @as(u32, self.data[EIND]) << 16 | self.pair(30);
                cyc = 2;
            },
            .rcall => {
                try self.pushPc(next);
                pc = wrap(self, @as(i64, next) + o.k);
                cyc = if (self.mcu.pc_bytes == 3) 4 else 3;
            },
            .call => {
                try self.pushPc(next);
                pc = @intCast(o.k);
                cyc = if (self.mcu.pc_bytes == 3) 5 else 4;
            },
            .icall, .eicall => {
                try self.pushPc(next);
                pc = self.pair(30);
                if (ins.f == .eicall) pc |= @as(u32, self.data[EIND]) << 16;
                cyc = if (self.mcu.pc_bytes == 3) 4 else 3;
            },
            .ret, .reti => {
                pc = try self.popPc();
                if (ins.f == .reti) {
                    self.data[SREG] |= I;
                    self.irq_hold = true;
                }
                cyc = if (self.mcu.pc_bytes == 3) 5 else 4;
            },
            .brbs, .brbc => {
                const set = (self.data[SREG] >> @intCast(o.b)) & 1 != 0;
                if (set == (ins.f == .brbs)) {
                    pc = wrap(self, @as(i64, next) + o.k);
                    cyc = 2;
                }
            },
        }
        self.pc = pc;
        self.cycles += cyc;
        self.tick(cyc);
        return null;
    }

    fn wrap(self: *const Cpu, a: i64) u32 {
        return @intCast(@mod(a, @as(i64, @intCast(self.flash.len))));
    }

    fn add8(self: *Cpu, a: u8, b: u8, c: u8) u8 {
        const res = a +% b +% c;
        const carry = (a & b) | (b & ~res) | (~res & a);
        const v = ((a & b & ~res) | (~a & ~b & res)) & 0x80 != 0;
        self.setFlags(C | H, (if (carry & 0x80 != 0) C else 0) | (if (carry & 0x08 != 0) H else 0));
        self.nzsMask(res, v, Z);
        return res;
    }

    /// `keep_z` is the rule of `sbc`, `sbci`, and `cpc`: a zero result
    /// keeps Z, and a result that is not zero clears it.
    fn sub8(self: *Cpu, a: u8, b: u8, c: u8, keep_z: bool) u8 {
        const res = a -% b -% c;
        const borrow = (~a & b) | (b & res) | (res & ~a);
        const v = ((a & ~b & ~res) | (~a & b & res)) & 0x80 != 0;
        self.setFlags(C | H, (if (borrow & 0x80 != 0) C else 0) | (if (borrow & 0x08 != 0) H else 0));
        const z = if (keep_z) res == 0 and self.flag(Z) else res == 0;
        const n = res & 0x80 != 0;
        self.setFlags(Z | N | V | S, (if (z) Z else 0) | (if (n) N else 0) | (if (v) V else 0) | (if (n != v) S else 0));
        return res;
    }

    fn nzsMask(self: *Cpu, res: u8, v: bool, zmask: u8) void {
        const n = res & 0x80 != 0;
        self.setFlags(zmask | N | V | S, (if (res == 0) zmask else 0) | (if (n) N else 0) | (if (v) V else 0) | (if (n != v) S else 0));
    }

    fn nzsKeepC(self: *Cpu, res: u8, v: bool) void {
        self.nzsMask(res, v, Z);
    }

    fn nzs(self: *Cpu, res: u8, v: bool, c: bool) void {
        self.nzsMask(res, v, Z);
        self.setFlags(C, if (c) C else 0);
    }

    fn logic(self: *Cpu, res: u8) u8 {
        self.nzsMask(res, false, Z);
        return res;
    }

    fn mul(self: *Cpu, f: enc.Form, a: u8, b: u8) void {
        const sa: i32 = @as(i8, @bitCast(a));
        const sb: i32 = @as(i8, @bitCast(b));
        const ua: i32 = a;
        const ub: i32 = b;
        const p: i32 = switch (f) {
            .mul, .fmul => ua * ub,
            .muls, .fmuls => sa * sb,
            else => sa * ub,
        };
        const raw: u16 = @bitCast(@as(i16, @truncate(p)));
        const frac = f == .fmul or f == .fmuls or f == .fmulsu;
        const res: u16 = if (frac) raw << 1 else raw;
        self.setPair(0, res);
        self.setFlags(C | Z, (if (raw & 0x8000 != 0) C else 0) | (if (res == 0) Z else 0));
    }
};

// ---- Tests ----

const testing = std.testing;

/// A CPU with `words` at address 0.
fn testCpu(mcu: Mcu, words: []const u16) !Cpu {
    var c = try Cpu.init(testing.allocator, mcu);
    errdefer c.deinit();
    try c.load(0, words);
    return c;
}

/// Runs one instruction on a CPU with registers r16 and r17 and SREG set.
fn one(f: enc.Form, o: enc.Ops, a: u8, b: u8, sr: u8) !Cpu {
    const w = try enc.encode(f, o);
    var c = try testCpu(atmega2560, w.slice());
    c.setR(16, a);
    c.setR(17, b);
    c.data[SREG] = sr;
    try testing.expectEqual(@as(?Stop, null), c.step());
    return c;
}

test "add, adc, sub, sbc, cp, cpc: each pair of operands against wide arithmetic" {
    // The reference computes each flag from the sum or the difference in
    // a wider type, not from the bit formulas of the manual.
    const forms = [_]enc.Form{ .add, .adc, .sub, .sbc, .cp, .cpc };
    var c = try testCpu(atmega2560, &.{0});
    defer c.deinit();
    for (forms) |f| {
        const w = (try enc.encode(f, .{ .a = 16, .b = 17 })).w[0];
        try c.load(0, &.{w});
        for (0..2) |cin| for (0..2) |zin| {
            var a: u32 = 0;
            while (a < 256) : (a += 1) {
                var b: u32 = 0;
                while (b < 256) : (b += 1) {
                    c.pc = 0;
                    c.setR(16, @intCast(a));
                    c.setR(17, @intCast(b));
                    c.data[SREG] = (if (cin == 1) C else 0) | (if (zin == 1) Z else 0);
                    _ = c.step();
                    const carry: i32 = if ((f == .adc or f == .sbc or f == .cpc) and cin == 1) 1 else 0;
                    const sa: i32 = @as(i8, @bitCast(@as(u8, @intCast(a))));
                    const sb: i32 = @as(i8, @bitCast(@as(u8, @intCast(b))));
                    const ia: i32 = @intCast(a);
                    const ib: i32 = @intCast(b);
                    const is_add = f == .add or f == .adc;
                    const wide = if (is_add) ia + ib + carry else ia - ib - carry;
                    const signed = if (is_add) sa + sb + carry else sa - sb - carry;
                    const nib = if (is_add) (ia & 15) + (ib & 15) + carry else (ia & 15) - (ib & 15) - carry;
                    const res: u8 = @intCast(wide & 0xff);
                    var want: u8 = 0;
                    if (wide > 255 or wide < 0) want |= C;
                    if (nib > 15 or nib < 0) want |= H;
                    const vflag = signed > 127 or signed < -128;
                    if (vflag) want |= V;
                    if (res & 0x80 != 0) want |= N;
                    if ((res & 0x80 != 0) != vflag) want |= S;
                    const zrule = if (f == .sbc or f == .cpc) res == 0 and zin == 1 else res == 0;
                    if (zrule) want |= Z;
                    try testing.expectEqual(want, c.sreg());
                    const stores = f != .cp and f != .cpc;
                    try testing.expectEqual(if (stores) res else @as(u8, @intCast(a)), c.r(16));
                }
            }
        };
    }
}

test "logic, shifts, inc, dec, com, neg" {
    var c = try one(.eor, .{ .a = 16, .b = 16 }, 0x55, 0, C);
    try testing.expectEqual(@as(u8, 0), c.r(16));
    try testing.expectEqual(C | Z, c.sreg());
    c.deinit();

    c = try one(.andi, .{ .a = 16, .k = 0x80 }, 0xf0, 0, V);
    try testing.expectEqual(@as(u8, 0x80), c.r(16));
    try testing.expectEqual(N | S, c.sreg());
    c.deinit();

    c = try one(.lsr, .{ .a = 16 }, 0x01, 0, 0);
    try testing.expectEqual(@as(u8, 0), c.r(16));
    try testing.expectEqual(C | Z | V | S, c.sreg());
    c.deinit();

    c = try one(.asr, .{ .a = 16 }, 0x81, 0, 0);
    try testing.expectEqual(@as(u8, 0xc0), c.r(16));
    try testing.expectEqual(C | N | S, c.sreg());
    c.deinit();

    c = try one(.ror, .{ .a = 16 }, 0x02, 0, C);
    try testing.expectEqual(@as(u8, 0x81), c.r(16));
    try testing.expectEqual(N | V, c.sreg());
    c.deinit();

    c = try one(.inc, .{ .a = 16 }, 0x7f, 0, C);
    try testing.expectEqual(@as(u8, 0x80), c.r(16));
    try testing.expectEqual(C | N | V, c.sreg());
    c.deinit();

    c = try one(.dec, .{ .a = 16 }, 0x01, 0, 0);
    try testing.expectEqual(@as(u8, 0), c.r(16));
    try testing.expectEqual(Z, c.sreg());
    c.deinit();

    c = try one(.com, .{ .a = 16 }, 0x0f, 0, 0);
    try testing.expectEqual(@as(u8, 0xf0), c.r(16));
    try testing.expectEqual(C | N | S, c.sreg());
    c.deinit();

    c = try one(.neg, .{ .a = 16 }, 0x80, 0, 0);
    try testing.expectEqual(@as(u8, 0x80), c.r(16));
    try testing.expectEqual(C | N | V, c.sreg());
    c.deinit();

    c = try one(.neg, .{ .a = 16 }, 0x01, 0, 0);
    try testing.expectEqual(@as(u8, 0xff), c.r(16));
    try testing.expectEqual(C | N | S | H, c.sreg());
    c.deinit();

    c = try one(.swap, .{ .a = 16 }, 0x12, 0, 0);
    try testing.expectEqual(@as(u8, 0x21), c.r(16));
    c.deinit();
}

test "adiw, sbiw, and the multiplies" {
    var c = try testCpu(atmega2560, (try enc.encode(.adiw, .{ .a = 24, .k = 1 })).slice());
    defer c.deinit();
    c.setPair(24, 0x7fff);
    _ = c.step();
    try testing.expectEqual(@as(u16, 0x8000), c.pair(24));
    try testing.expectEqual(N | V, c.sreg());
    try testing.expectEqual(@as(u64, 2), c.cycles);

    try c.load(0, (try enc.encode(.sbiw, .{ .a = 26, .k = 1 })).slice());
    c.pc = 0;
    c.setPair(26, 0);
    _ = c.step();
    try testing.expectEqual(@as(u16, 0xffff), c.pair(26));
    try testing.expectEqual(C | N | S, c.sreg());

    const cases = [_]struct { f: enc.Form, a: u8, b: u8, r: u16, sr: u8 }{
        .{ .f = .mul, .a = 200, .b = 200, .r = 40000, .sr = C },
        .{ .f = .muls, .a = 0xff, .b = 2, .r = 0xfffe, .sr = C },
        .{ .f = .mulsu, .a = 0xff, .b = 0xff, .r = 0xff01, .sr = C },
        .{ .f = .fmul, .a = 0x80, .b = 0x80, .r = 0x8000, .sr = 0 },
        .{ .f = .fmuls, .a = 0x80, .b = 0x80, .r = 0x8000, .sr = 0 },
        .{ .f = .mul, .a = 0, .b = 9, .r = 0, .sr = Z },
    };
    for (cases) |k| {
        var m = try one(k.f, .{ .a = 16, .b = 17 }, k.a, k.b, 0);
        defer m.deinit();
        try testing.expectEqual(k.r, m.pair(0));
        try testing.expectEqual(k.sr, m.sreg());
    }
}

/// Assembles a program with `body`, and runs it to `break`.
fn runProgram(mcu: Mcu, body: *const fn (*enc.Asm) anyerror!void) !Cpu {
    var a = enc.Asm.init(testing.allocator);
    defer a.deinit();
    try body(&a);
    try a.emit(.@"break", .{});
    var c = try testCpu(mcu, try a.finish());
    errdefer c.deinit();
    try testing.expectEqual(Stop.halt, c.run(1_000_000));
    return c;
}

test "a loop: the sum of 1 to 100 in 16 bits" {
    const body = struct {
        fn f(a: *enc.Asm) !void {
            try a.emit(.ldi, .{ .a = 16, .k = 100 });
            try a.emit(.eor, .{ .a = 24, .b = 24 });
            try a.emit(.eor, .{ .a = 25, .b = 25 });
            try a.emit(.eor, .{ .a = 1, .b = 1 });
            const top = try a.newLabel();
            a.bind(top);
            try a.emit(.add, .{ .a = 24, .b = 16 });
            try a.emit(.adc, .{ .a = 25, .b = 1 });
            try a.emit(.dec, .{ .a = 16 });
            try a.branch(.brbc, @backingInt(enc.Flag.z), top);
        }
    }.f;
    var c = try runProgram(atmega2560, body);
    defer c.deinit();
    try testing.expectEqual(@as(u16, 5050), c.pair(24));
    // 4 + 100 iterations of 5 cycles, less 1 for the branch not taken,
    // and 1 for break.
    try testing.expectEqual(@as(u64, 4 + 100 * 5 - 1 + 1), c.cycles);
}

test "call and ret: a 3-byte return address on the ATmega2560, 2 bytes on the ATmega328P" {
    const body = struct {
        fn f(a: *enc.Asm) !void {
            const sub = try a.newLabel();
            const end = try a.newLabel();
            try a.branch(.call, 0, sub);
            try a.branch(.rjmp, 0, end);
            a.bind(sub);
            try a.emit(.in, .{ .a = 20, .k = SPL - 0x20 });
            try a.emit(.ldi, .{ .a = 21, .k = 42 });
            try a.emit(.ret, .{});
            a.bind(end);
        }
    }.f;
    var c = try runProgram(atmega2560, body);
    defer c.deinit();
    try testing.expectEqual(@as(u8, 42), c.r(21));
    // The return address is word 2, high byte first in memory.
    const top: u16 = @intCast(atmega2560.data_size - 1);
    try testing.expectEqual(@as(u8, @truncate(top - 3)), c.r(20));
    try testing.expectEqualSlices(u8, &.{ 0, 0, 2 }, c.data[top - 2 .. top + 1]);
    try testing.expectEqual(top, c.sp());
    // call 5, ret 5, rjmp 2, in 1, ldi 1, break 1.
    try testing.expectEqual(@as(u64, 15), c.cycles);

    var d = try runProgram(atmega328p, body);
    defer d.deinit();
    try testing.expectEqual(@as(u8, @truncate(atmega328p.data_size - 1 - 2)), d.r(20));
    try testing.expectEqual(@as(u64, 13), d.cycles);
}

test "skips step over a two-word instruction" {
    const body = struct {
        fn f(a: *enc.Asm) !void {
            try a.emit(.ldi, .{ .a = 16, .k = 1 });
            try a.emit(.sbrc, .{ .a = 16, .b = 0 });
            try a.emit(.sts, .{ .a = 16, .k = 0x300 });
            try a.emit(.sbrs, .{ .a = 16, .b = 0 });
            try a.emit(.sts, .{ .a = 16, .k = 0x301 });
            try a.emit(.cpse, .{ .a = 16, .b = 16 });
            try a.emit(.sts, .{ .a = 16, .k = 0x302 });
        }
    }.f;
    var c = try runProgram(atmega2560, body);
    defer c.deinit();
    try testing.expectEqualSlices(u8, &.{ 1, 0, 0 }, c.data[0x300..0x303]);
    // ldi 1, sbrc 1, sts 2, sbrs 3, cpse 3, break 1.
    try testing.expectEqual(@as(u64, 11), c.cycles);
}

test "pointers, displacements, push and pop" {
    const body = struct {
        fn f(a: *enc.Asm) !void {
            try a.emit(.ldi, .{ .a = 26, .k = 0x00 });
            try a.emit(.ldi, .{ .a = 27, .k = 0x02 });
            try a.emit(.ldi, .{ .a = 16, .k = 7 });
            try a.emit(.st_xp, .{ .a = 16 });
            try a.emit(.inc, .{ .a = 16 });
            try a.emit(.st_xp, .{ .a = 16 });
            try a.emit(.movw, .{ .a = 28, .b = 26 });
            try a.emit(.ld_my, .{ .a = 17 });
            try a.emit(.ldd_y, .{ .a = 18, .k = 1 });
            try a.emit(.std_y, .{ .a = 17, .k = 5 });
            try a.emit(.push, .{ .a = 17 });
            try a.emit(.pop, .{ .a = 19 });
        }
    }.f;
    var c = try runProgram(atmega2560, body);
    defer c.deinit();
    try testing.expectEqualSlices(u8, &.{ 7, 8 }, c.data[0x200..0x202]);
    try testing.expectEqual(@as(u16, 0x202), c.pair(26));
    try testing.expectEqual(@as(u16, 0x201), c.pair(28));
    try testing.expectEqual(@as(u8, 8), c.r(17));
    try testing.expectEqual(@as(u8, 0), c.r(18));
    try testing.expectEqual(@as(u8, 8), c.data[0x206]);
    try testing.expectEqual(@as(u8, 8), c.r(19));
}

test "lpm and elpm read the flash" {
    var c = try testCpu(atmega2560, &.{ (try enc.encode(.lpm_zp, .{ .a = 16 })).w[0], (try enc.encode(.lpm_z, .{ .a = 17 })).w[0], (try enc.encode(.elpm_z, .{ .a = 18 })).w[0], 0x9598 });
    defer c.deinit();
    try c.load(0x100, &.{0xbbaa});
    try c.load(0x10000, &.{0xddcc});
    c.setPair(30, 0x200);
    c.data[RAMPZ] = 0;
    _ = c.step();
    _ = c.step();
    try testing.expectEqual(@as(u8, 0xaa), c.r(16));
    try testing.expectEqual(@as(u8, 0xbb), c.r(17));
    c.data[RAMPZ] = 2;
    c.setPair(30, 0x0001);
    _ = c.step();
    try testing.expectEqual(@as(u8, 0xdd), c.r(18));
    try testing.expectEqual(@as(u64, 9), c.cycles);
}

test "the UART: a program prints and echoes" {
    const body = struct {
        fn f(a: *enc.Asm) !void {
            for ("hi") |ch| {
                try a.emit(.ldi, .{ .a = 16, .k = ch });
                try a.emit(.sts, .{ .a = 16, .k = 0xc6 });
            }
            // Wait for a byte, and send it back.
            const wait = try a.newLabel();
            a.bind(wait);
            try a.emit(.lds, .{ .a = 17, .k = 0xc0 });
            try a.emit(.sbrs, .{ .a = 17, .b = 7 });
            try a.branch(.rjmp, 0, wait);
            try a.emit(.lds, .{ .a = 18, .k = 0xc6 });
            try a.emit(.sts, .{ .a = 18, .k = 0xc6 });
        }
    }.f;
    var a = enc.Asm.init(testing.allocator);
    defer a.deinit();
    try body(&a);
    try a.emit(.@"break", .{});
    var c = try testCpu(atmega2560, try a.finish());
    defer c.deinit();
    try testing.expectEqual(Stop.cycles, c.run(200));
    try testing.expectEqualStrings("hi", c.out.items);
    try c.in.append(testing.allocator, '!');
    try testing.expectEqual(Stop.halt, c.run(400));
    try testing.expectEqualStrings("hi!", c.out.items);
}

test "the stops" {
    // A word that is no instruction.
    var c = try testCpu(atmega2560, &.{0xffff});
    try testing.expectEqual(Stop.bad_op, c.run(10));
    c.deinit();
    // sleep with I clear.
    c = try testCpu(atmega2560, &.{0x9588});
    try testing.expectEqual(Stop.sleep, c.run(10));
    c.deinit();
    // A store past the data space.
    c = try testCpu(atmega2560, (try enc.encode(.sts, .{ .a = 0, .k = 0xffff })).slice());
    try testing.expectEqual(Stop.bad_addr, c.run(10));
    c.deinit();
    // A jump into the second word of a two-word instruction runs that
    // word: here 0x0001, which is no form.
    c = try testCpu(atmega2560, &.{ 0x940c, 0x0001 });
    try testing.expectEqual(Stop.bad_op, c.run(10));
    c.deinit();
    // An endless loop stops at the cycle limit.
    c = try testCpu(atmega2560, &.{0xcfff});
    try testing.expectEqual(Stop.cycles, c.run(1000));
    try testing.expectEqual(@as(u64, 1000), c.cycles);
    c.deinit();
    // A jump past the flash of the ATmega328P.
    c = try testCpu(atmega328p, (try enc.encode(.jmp, .{ .k = 0x10000 })).slice());
    try testing.expectEqual(Stop.bad_pc, c.run(10));
    c.deinit();
}
