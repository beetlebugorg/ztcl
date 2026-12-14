//! An assembler for the AVR instruction set, for the code of `ztcl avr`
//! (docs/dev/avr-aot.md).
//!
//! Each form has a kind, and the kind gives the fields of the operands
//! and their place in the word. `encode` is a pure function from a form
//! and its operands to one or two 16-bit words. It checks each operand
//! against the range of its field: a register outside the set of the
//! form gives `error.Reg`, and a value that does not fit gives
//! `error.Range`. No form wraps or truncates a value. The fields follow
//! the AVR Instruction Set Manual (Microchip DS40002198).
//!
//! `Asm` appends the words to a buffer. A branch to a label has a fix-up:
//! 12 bits for `rjmp` and `rcall`, 7 bits for `brbs` and `brbc`, and 22
//! bits of an absolute word address for `jmp` and `call`. `bind` writes
//! each fix-up of a label, and a branch to a bound label gets its field
//! at once. A field that does not fit sets an error flag, and `finish`
//! returns `error.Range`. `finish` also fails for a label with a fix-up
//! and no bind.
//!
//! The form names follow the mnemonics. Forms with a pointer register in
//! the name, such as `ld_xp` (`ld Rd, X+`) and `st_mz` (`st -Z, Rr`),
//! are the addressing modes of `ld`, `st`, `lpm`, and `elpm`. An alias
//! of the manual, such as `clr` (`eor`) or `lsl` (`add`), has no form of
//! its own. `src/avr/enc_golden.zig` has the bytes of `zig cc` for each
//! form that has no relative field, and a unit test compares them.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

pub const Error = error{ Reg, Range, OutOfMemory, Label };

/// The layout of the operands of a form.
pub const Kind = enum {
    /// Rd and Rr, each r0 to r31.
    rr,
    /// Rd r16 to r31, and K, 0 to 255.
    rk,
    /// Rd, r0 to r31.
    rd,
    /// Rd, Rr, both even.
    movw,
    /// Rd and Rr, each r16 to r31.
    muls,
    /// Rd and Rr, each r16 to r23.
    mul3,
    /// Rd r24, r26, r28, or r30, and K, 0 to 63.
    adiw,
    /// Rd and a displacement q, 0 to 63, from Y or Z.
    disp,
    /// Rd and a data address k, 0 to 65535. Two words.
    abs16,
    /// Rd and an I/O address A, 0 to 63.
    io,
    /// An I/O address A, 0 to 31, and a bit b, 0 to 7.
    io_bit,
    /// Rd and a bit b, 0 to 7.
    reg_bit,
    /// A flag s of SREG, 0 to 7.
    sreg,
    /// No operand.
    none,
    /// A word address k of 22 bits. Two words.
    abs22,
    /// A word offset k from the next word, -2048 to 2047.
    rel12,
    /// A flag s, 0 to 7, and a word offset k from the next word, -64 to 63.
    rel7,
};

/// The forms. The base word of each is in `info`.
pub const Form = enum {
    add,
    adc,
    sub,
    sbc,
    @"and",
    @"or",
    eor,
    mov,
    cp,
    cpc,
    cpse,
    mul,
    ldi,
    cpi,
    subi,
    sbci,
    andi,
    ori,
    com,
    neg,
    swap,
    inc,
    dec,
    asr,
    lsr,
    ror,
    push,
    pop,
    lpm_z,
    lpm_zp,
    elpm_z,
    elpm_zp,
    ld_x,
    ld_xp,
    ld_mx,
    ld_yp,
    ld_my,
    ld_zp,
    ld_mz,
    st_x,
    st_xp,
    st_mx,
    st_yp,
    st_my,
    st_zp,
    st_mz,
    movw,
    muls,
    mulsu,
    fmul,
    fmuls,
    fmulsu,
    adiw,
    sbiw,
    ldd_y,
    ldd_z,
    std_y,
    std_z,
    lds,
    sts,
    in,
    out,
    sbi,
    cbi,
    sbic,
    sbis,
    bld,
    bst,
    sbrc,
    sbrs,
    bset,
    bclr,
    nop,
    ret,
    reti,
    sleep,
    @"break",
    wdr,
    ijmp,
    eijmp,
    icall,
    eicall,
    lpm,
    elpm,
    spm,
    jmp,
    call,
    rjmp,
    rcall,
    brbs,
    brbc,
};

pub const Info = struct { kind: Kind, base: u16 };

pub fn info(f: Form) Info {
    return switch (f) {
        .add => .{ .kind = .rr, .base = 0x0c00 },
        .adc => .{ .kind = .rr, .base = 0x1c00 },
        .sub => .{ .kind = .rr, .base = 0x1800 },
        .sbc => .{ .kind = .rr, .base = 0x0800 },
        .@"and" => .{ .kind = .rr, .base = 0x2000 },
        .@"or" => .{ .kind = .rr, .base = 0x2800 },
        .eor => .{ .kind = .rr, .base = 0x2400 },
        .mov => .{ .kind = .rr, .base = 0x2c00 },
        .cp => .{ .kind = .rr, .base = 0x1400 },
        .cpc => .{ .kind = .rr, .base = 0x0400 },
        .cpse => .{ .kind = .rr, .base = 0x1000 },
        .mul => .{ .kind = .rr, .base = 0x9c00 },
        .ldi => .{ .kind = .rk, .base = 0xe000 },
        .cpi => .{ .kind = .rk, .base = 0x3000 },
        .subi => .{ .kind = .rk, .base = 0x5000 },
        .sbci => .{ .kind = .rk, .base = 0x4000 },
        .andi => .{ .kind = .rk, .base = 0x7000 },
        .ori => .{ .kind = .rk, .base = 0x6000 },
        .com => .{ .kind = .rd, .base = 0x9400 },
        .neg => .{ .kind = .rd, .base = 0x9401 },
        .swap => .{ .kind = .rd, .base = 0x9402 },
        .inc => .{ .kind = .rd, .base = 0x9403 },
        .dec => .{ .kind = .rd, .base = 0x940a },
        .asr => .{ .kind = .rd, .base = 0x9405 },
        .lsr => .{ .kind = .rd, .base = 0x9406 },
        .ror => .{ .kind = .rd, .base = 0x9407 },
        .push => .{ .kind = .rd, .base = 0x920f },
        .pop => .{ .kind = .rd, .base = 0x900f },
        .lpm_z => .{ .kind = .rd, .base = 0x9004 },
        .lpm_zp => .{ .kind = .rd, .base = 0x9005 },
        .elpm_z => .{ .kind = .rd, .base = 0x9006 },
        .elpm_zp => .{ .kind = .rd, .base = 0x9007 },
        .ld_x => .{ .kind = .rd, .base = 0x900c },
        .ld_xp => .{ .kind = .rd, .base = 0x900d },
        .ld_mx => .{ .kind = .rd, .base = 0x900e },
        .ld_yp => .{ .kind = .rd, .base = 0x9009 },
        .ld_my => .{ .kind = .rd, .base = 0x900a },
        .ld_zp => .{ .kind = .rd, .base = 0x9001 },
        .ld_mz => .{ .kind = .rd, .base = 0x9002 },
        .st_x => .{ .kind = .rd, .base = 0x920c },
        .st_xp => .{ .kind = .rd, .base = 0x920d },
        .st_mx => .{ .kind = .rd, .base = 0x920e },
        .st_yp => .{ .kind = .rd, .base = 0x9209 },
        .st_my => .{ .kind = .rd, .base = 0x920a },
        .st_zp => .{ .kind = .rd, .base = 0x9201 },
        .st_mz => .{ .kind = .rd, .base = 0x9202 },
        .movw => .{ .kind = .movw, .base = 0x0100 },
        .muls => .{ .kind = .muls, .base = 0x0200 },
        .mulsu => .{ .kind = .mul3, .base = 0x0300 },
        .fmul => .{ .kind = .mul3, .base = 0x0308 },
        .fmuls => .{ .kind = .mul3, .base = 0x0380 },
        .fmulsu => .{ .kind = .mul3, .base = 0x0388 },
        .adiw => .{ .kind = .adiw, .base = 0x9600 },
        .sbiw => .{ .kind = .adiw, .base = 0x9700 },
        .ldd_y => .{ .kind = .disp, .base = 0x8008 },
        .ldd_z => .{ .kind = .disp, .base = 0x8000 },
        .std_y => .{ .kind = .disp, .base = 0x8208 },
        .std_z => .{ .kind = .disp, .base = 0x8200 },
        .lds => .{ .kind = .abs16, .base = 0x9000 },
        .sts => .{ .kind = .abs16, .base = 0x9200 },
        .in => .{ .kind = .io, .base = 0xb000 },
        .out => .{ .kind = .io, .base = 0xb800 },
        .sbi => .{ .kind = .io_bit, .base = 0x9a00 },
        .cbi => .{ .kind = .io_bit, .base = 0x9800 },
        .sbic => .{ .kind = .io_bit, .base = 0x9900 },
        .sbis => .{ .kind = .io_bit, .base = 0x9b00 },
        .bld => .{ .kind = .reg_bit, .base = 0xf800 },
        .bst => .{ .kind = .reg_bit, .base = 0xfa00 },
        .sbrc => .{ .kind = .reg_bit, .base = 0xfc00 },
        .sbrs => .{ .kind = .reg_bit, .base = 0xfe00 },
        .bset => .{ .kind = .sreg, .base = 0x9408 },
        .bclr => .{ .kind = .sreg, .base = 0x9488 },
        .nop => .{ .kind = .none, .base = 0x0000 },
        .ret => .{ .kind = .none, .base = 0x9508 },
        .reti => .{ .kind = .none, .base = 0x9518 },
        .sleep => .{ .kind = .none, .base = 0x9588 },
        .@"break" => .{ .kind = .none, .base = 0x9598 },
        .wdr => .{ .kind = .none, .base = 0x95a8 },
        .ijmp => .{ .kind = .none, .base = 0x9409 },
        .eijmp => .{ .kind = .none, .base = 0x9419 },
        .icall => .{ .kind = .none, .base = 0x9509 },
        .eicall => .{ .kind = .none, .base = 0x9519 },
        .lpm => .{ .kind = .none, .base = 0x95c8 },
        .elpm => .{ .kind = .none, .base = 0x95d8 },
        .spm => .{ .kind = .none, .base = 0x95e8 },
        .jmp => .{ .kind = .abs22, .base = 0x940c },
        .call => .{ .kind = .abs22, .base = 0x940e },
        .rjmp => .{ .kind = .rel12, .base = 0xc000 },
        .rcall => .{ .kind = .rel12, .base = 0xd000 },
        .brbs => .{ .kind = .rel7, .base = 0xf000 },
        .brbc => .{ .kind = .rel7, .base = 0xf400 },
    };
}

/// The operands of one instruction. `a` is Rd, `b` is Rr, a bit, or a
/// flag, and `k` is an immediate, an address, a displacement, or a word
/// offset, by the kind of the form.
pub const Ops = struct { a: u8 = 0, b: u8 = 0, k: i32 = 0 };

/// The words of one instruction.
pub const Words = struct {
    w: [2]u16,
    n: u2,

    pub fn slice(self: *const Words) []const u16 {
        return self.w[0..self.n];
    }
};

fn reg(r: u8, lo: u8, hi: u8) Error!u16 {
    if (r < lo or r > hi) return error.Reg;
    return r;
}

fn imm(k: i32, lo: i32, hi: i32) Error!u16 {
    if (k < lo or k > hi) return error.Range;
    return @intCast(k & 0xffff);
}

fn one(w: u16) Words {
    return .{ .w = .{ w, 0 }, .n = 1 };
}

/// Encodes one instruction.
pub fn encode(f: Form, o: Ops) Error!Words {
    const i = info(f);
    const base = i.base;
    switch (i.kind) {
        .rr => {
            const d = try reg(o.a, 0, 31);
            const r = try reg(o.b, 0, 31);
            return one(base | ((r & 0x10) << 5) | (d << 4) | (r & 0x0f));
        },
        .rk => {
            const d = try reg(o.a, 16, 31);
            const k = try imm(o.k, 0, 255);
            return one(base | ((k & 0xf0) << 4) | ((d - 16) << 4) | (k & 0x0f));
        },
        .rd => {
            const d = try reg(o.a, 0, 31);
            // `ld r26, X+` and the like are undefined in the manual.
            switch (f) {
                .ld_xp, .ld_mx, .st_xp, .st_mx => if (d == 26 or d == 27) return error.Reg,
                .ld_yp, .ld_my, .st_yp, .st_my => if (d == 28 or d == 29) return error.Reg,
                .ld_zp, .ld_mz, .st_zp, .st_mz, .lpm_zp, .elpm_zp => if (d == 30 or d == 31) return error.Reg,
                else => {},
            }
            return one(base | (d << 4));
        },
        .movw => {
            const d = try reg(o.a, 0, 30);
            const r = try reg(o.b, 0, 30);
            if (d & 1 != 0 or r & 1 != 0) return error.Reg;
            return one(base | ((d >> 1) << 4) | (r >> 1));
        },
        .muls => {
            const d = try reg(o.a, 16, 31);
            const r = try reg(o.b, 16, 31);
            return one(base | ((d - 16) << 4) | (r - 16));
        },
        .mul3 => {
            const d = try reg(o.a, 16, 23);
            const r = try reg(o.b, 16, 23);
            return one(base | ((d - 16) << 4) | (r - 16));
        },
        .adiw => {
            const d = try reg(o.a, 24, 30);
            if (d & 1 != 0) return error.Reg;
            const k = try imm(o.k, 0, 63);
            return one(base | ((k & 0x30) << 2) | (((d - 24) >> 1) << 4) | (k & 0x0f));
        },
        .disp => {
            const d = try reg(o.a, 0, 31);
            const q = try imm(o.k, 0, 63);
            return one(base | ((q & 0x20) << 8) | ((q & 0x18) << 7) | (d << 4) | (q & 0x07));
        },
        .abs16 => {
            const d = try reg(o.a, 0, 31);
            const k = try imm(o.k, 0, 0xffff);
            return .{ .w = .{ base | (d << 4), k }, .n = 2 };
        },
        .io => {
            const d = try reg(o.a, 0, 31);
            const a = try imm(o.k, 0, 63);
            return one(base | ((a & 0x30) << 5) | (d << 4) | (a & 0x0f));
        },
        .io_bit => {
            const a = try imm(o.k, 0, 31);
            const b = try reg(o.b, 0, 7);
            return one(base | (a << 3) | b);
        },
        .reg_bit => {
            const d = try reg(o.a, 0, 31);
            const b = try reg(o.b, 0, 7);
            return one(base | (d << 4) | b);
        },
        .sreg => {
            const s = try reg(o.b, 0, 7);
            return one(base | (s << 4));
        },
        .none => return one(base),
        .abs22 => {
            if (o.k < 0 or o.k > 0x3fffff) return error.Range;
            const k: u32 = @intCast(o.k);
            const hi: u16 = @intCast(((k >> 17) & 0x1f) << 4 | ((k >> 16) & 1));
            return .{ .w = .{ base | hi, @intCast(k & 0xffff) }, .n = 2 };
        },
        .rel12 => {
            const k = try imm(o.k, -2048, 2047);
            return one(base | (k & 0x0fff));
        },
        .rel7 => {
            const s = try reg(o.b, 0, 7);
            const k = try imm(o.k, -64, 63);
            return one(base | ((k & 0x7f) << 3) | s);
        },
    }
}

/// The flags of SREG, for `bset`, `bclr`, `brbs`, and `brbc`.
pub const Flag = enum(u3) { c = 0, z = 1, n = 2, v = 3, s = 4, h = 5, t = 6, i = 7 };

pub const Label = u32;

const Fixup = struct { at: u32, form: Form, flag: u8, label: Label };

/// A buffer of words with labels.
pub const Asm = struct {
    gpa: std.mem.Allocator,
    words: std.ArrayList(u16) = .empty,
    /// The word index of each label, or null before `bind`.
    labels: std.ArrayList(?u32) = .empty,
    fixups: std.ArrayList(Fixup) = .empty,
    /// The word address of `words[0]` in flash, for `jmp` and `call`.
    origin: u32 = 0,
    bad: bool = false,

    pub fn init(gpa: std.mem.Allocator) Asm {
        return .{ .gpa = gpa };
    }

    pub fn deinit(self: *Asm) void {
        self.words.deinit(self.gpa);
        self.labels.deinit(self.gpa);
        self.fixups.deinit(self.gpa);
    }

    /// The word index of the next instruction.
    pub fn here(self: *const Asm) u32 {
        return @intCast(self.words.items.len);
    }

    pub fn emit(self: *Asm, f: Form, o: Ops) Error!void {
        const w = try encode(f, o);
        try self.words.appendSlice(self.gpa, w.slice());
    }

    pub fn newLabel(self: *Asm) Error!Label {
        try self.labels.append(self.gpa, null);
        return @intCast(self.labels.items.len - 1);
    }

    /// Emits `rjmp`, `rcall`, `jmp`, or `call` to a label, or `brbs` or
    /// `brbc` on `flag`.
    pub fn branch(self: *Asm, f: Form, flag: u8, l: Label) Error!void {
        switch (info(f).kind) {
            .rel12, .rel7, .abs22 => {},
            else => return error.Label,
        }
        const at = self.here();
        try self.emit(f, .{ .b = if (info(f).kind == .rel7) flag else 0 });
        if (self.labels.items[l]) |to| {
            self.patch(.{ .at = at, .form = f, .flag = flag, .label = l }, to);
        } else {
            try self.fixups.append(self.gpa, .{ .at = at, .form = f, .flag = flag, .label = l });
        }
    }

    /// Binds a label to the next instruction and writes its fix-ups.
    pub fn bind(self: *Asm, l: Label) void {
        const to = self.here();
        self.labels.items[l] = to;
        var i: usize = 0;
        while (i < self.fixups.items.len) {
            const fx = self.fixups.items[i];
            if (fx.label == l) {
                self.patch(fx, to);
                _ = self.fixups.swapRemove(i);
            } else i += 1;
        }
    }

    fn patch(self: *Asm, fx: Fixup, to: u32) void {
        const k: i32 = switch (info(fx.form).kind) {
            .abs22 => @intCast(self.origin + to),
            else => @as(i32, @intCast(to)) - @as(i32, @intCast(fx.at)) - 1,
        };
        const w = encode(fx.form, .{ .b = fx.flag, .k = k }) catch {
            self.bad = true;
            return;
        };
        @memcpy(self.words.items[fx.at..][0..w.n], w.slice());
    }

    /// Checks the fix-ups and returns the words.
    pub fn finish(self: *Asm) Error![]const u16 {
        if (self.bad) return error.Range;
        if (self.fixups.items.len != 0) return error.Label;
        return self.words.items;
    }

    /// Writes the words as little-endian bytes, the order of the flash.
    pub fn bytes(self: *const Asm, out: []u8) void {
        for (self.words.items, 0..) |w, i| std.mem.writeInt(u16, out[i * 2 ..][0..2], w, .little);
    }
};

// ---- The golden table ----

/// A row of `enc_golden.zig`: a form, its operands, and the bytes of
/// `zig cc` for it.
pub const Row = struct { f: Form, a: u8 = 0, b: u8 = 0, k: i32 = 0, bytes: []const u8 };

test "each form of the golden table equals the bytes of zig cc" {
    const golden = @import("enc_golden.zig");
    var seen = std.EnumSet(Form).empty;
    for (golden.rows) |row| {
        const w = try encode(row.f, .{ .a = row.a, .b = row.b, .k = row.k });
        var buf: [4]u8 = undefined;
        for (w.slice(), 0..) |x, i| std.mem.writeInt(u16, buf[i * 2 ..][0..2], x, .little);
        std.testing.expectEqualSlices(u8, row.bytes, buf[0 .. @as(usize, w.n) * 2]) catch |e| {
            std.debug.print("row {s} a={d} b={d} k={d}\n", .{ @tagName(row.f), row.a, row.b, row.k });
            return e;
        };
        seen.insert(row.f);
    }
    // Each form with no relative field has a row.
    for (std.enums.values(Form)) |f| switch (info(f).kind) {
        .rel12, .rel7 => {},
        else => try std.testing.expect(seen.contains(f)),
    };
}

test "relative branches follow the manual" {
    // rjmp .+0 is 0xc000 and rjmp .-2 is 0xcfff: the offset counts words
    // from the next word.
    try std.testing.expectEqual(@as(u16, 0xc000), (try encode(.rjmp, .{ .k = 0 })).w[0]);
    try std.testing.expectEqual(@as(u16, 0xcfff), (try encode(.rjmp, .{ .k = -1 })).w[0]);
    try std.testing.expectEqual(@as(u16, 0xd7ff), (try encode(.rcall, .{ .k = 2047 })).w[0]);
    try std.testing.expectEqual(@as(u16, 0xd800), (try encode(.rcall, .{ .k = -2048 })).w[0]);
    // breq .-2 is brbs 1, k -1: 1111 00kk kkkk k001.
    try std.testing.expectEqual(@as(u16, 0xf3f9), (try encode(.brbs, .{ .b = 1, .k = -1 })).w[0]);
    // brne .+126 is brbc 1, k 63.
    try std.testing.expectEqual(@as(u16, 0xf5f9), (try encode(.brbc, .{ .b = 1, .k = 63 })).w[0]);
    try std.testing.expectError(error.Range, encode(.brbs, .{ .k = 64 }));
    try std.testing.expectError(error.Range, encode(.rjmp, .{ .k = 2048 }));
}

test "operands out of range" {
    try std.testing.expectError(error.Reg, encode(.ldi, .{ .a = 15 }));
    try std.testing.expectError(error.Range, encode(.ldi, .{ .a = 16, .k = 256 }));
    try std.testing.expectError(error.Reg, encode(.movw, .{ .a = 1, .b = 2 }));
    try std.testing.expectError(error.Reg, encode(.adiw, .{ .a = 25 }));
    try std.testing.expectError(error.Reg, encode(.mulsu, .{ .a = 24, .b = 16 }));
    try std.testing.expectError(error.Reg, encode(.ld_xp, .{ .a = 26 }));
    try std.testing.expectError(error.Range, encode(.ldd_y, .{ .k = 64 }));
    try std.testing.expectError(error.Range, encode(.sbi, .{ .k = 32 }));
    try std.testing.expectError(error.Range, encode(.jmp, .{ .k = 0x400000 }));
}

test "labels: forward, backward, and absolute" {
    var s = Asm.init(std.testing.allocator);
    defer s.deinit();
    s.origin = 0x100;
    const top = try s.newLabel();
    const end = try s.newLabel();
    s.bind(top);
    try s.emit(.dec, .{ .a = 24 });
    try s.branch(.brbs, @intFromEnum(Flag.z), end);
    try s.branch(.rjmp, 0, top);
    try s.branch(.call, 0, end);
    s.bind(end);
    try s.emit(.ret, .{});
    const w = try s.finish();
    // brbs z to word 5 from word 1: k = 5 - 1 - 1 = 3.
    try std.testing.expectEqual((try encode(.brbs, .{ .b = 1, .k = 3 })).w[0], w[1]);
    try std.testing.expectEqual((try encode(.rjmp, .{ .k = -3 })).w[0], w[2]);
    const c = try encode(.call, .{ .k = 0x105 });
    try std.testing.expectEqualSlices(u16, c.slice(), w[3..5]);
}

test "a branch out of range fails at finish" {
    var s = Asm.init(std.testing.allocator);
    defer s.deinit();
    const l = try s.newLabel();
    try s.branch(.brbc, 0, l);
    for (0..64) |_| try s.emit(.nop, .{});
    s.bind(l);
    try std.testing.expectError(error.Range, s.finish());
}

test "an unbound label fails at finish" {
    var s = Asm.init(std.testing.allocator);
    defer s.deinit();
    try s.branch(.rjmp, 0, try s.newLabel());
    try std.testing.expectError(error.Label, s.finish());
}
