//! The encoder of the 6502 (docs/dev/6502-plan.md): the table of the 151
//! documented opcodes of the NMOS 6502, and an assembler with labels.
//!
//! The table gives the byte, the address mode, and the base cycles of
//! each pair of an operation and a mode. The simulator (sim.zig) decodes
//! with the same table, so the encoder and the simulator agree.
//!
//! The assembler writes bytes at an origin. A label is an address that
//! is bound once. An operand can name a label and an addend before the
//! label is bound: the assembler keeps a fixup, and `finish` writes the
//! address, its low byte, its high byte, or the offset of a branch. A
//! branch whose target is more than 127 bytes away is an error; the
//! generator jumps with an inverted branch over a JMP when it cannot
//! know the distance.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

pub const Op = enum { adc, @"and", asl, bcc, bcs, beq, bit, bmi, bne, bpl, brk, bvc, bvs, clc, cld, cli, clv, cmp, cpx, cpy, dec, dex, dey, eor, inc, inx, iny, jmp, jsr, lda, ldx, ldy, lsr, nop, ora, pha, php, pla, plp, rol, ror, rti, rts, sbc, sec, sed, sei, sta, stx, sty, tax, tay, tsx, txa, txs, tya };

pub const Mode = enum {
    imp,
    acc,
    imm,
    zp,
    zpx,
    zpy,
    abs,
    absx,
    absy,
    ind,
    indx,
    indy,
    rel,

    /// The bytes of the operand.
    pub fn len(m: Mode) u2 {
        return switch (m) {
            .imp, .acc => 0,
            .imm, .zp, .zpx, .zpy, .indx, .indy, .rel => 1,
            .abs, .absx, .absy, .ind => 2,
        };
    }
};

pub const Entry = struct {
    op: Op,
    mode: Mode,
    byte: u8,
    cycles: u8,
    /// One more cycle when the address crosses a page.
    page: bool = false,
};

fn alu(comptime op: Op, comptime base: u8) [8]Entry {
    return .{
        .{ .op = op, .mode = .imm, .byte = base + 0x08, .cycles = 2 },
        .{ .op = op, .mode = .zp, .byte = base + 0x04, .cycles = 3 },
        .{ .op = op, .mode = .zpx, .byte = base + 0x14, .cycles = 4 },
        .{ .op = op, .mode = .abs, .byte = base + 0x0c, .cycles = 4 },
        .{ .op = op, .mode = .absx, .byte = base + 0x1c, .cycles = 4, .page = true },
        .{ .op = op, .mode = .absy, .byte = base + 0x18, .cycles = 4, .page = true },
        .{ .op = op, .mode = .indx, .byte = base + 0x00, .cycles = 6 },
        .{ .op = op, .mode = .indy, .byte = base + 0x10, .cycles = 5, .page = true },
    };
}

fn shift(comptime op: Op, comptime base: u8) [5]Entry {
    return .{
        .{ .op = op, .mode = .acc, .byte = base + 0x0a, .cycles = 2 },
        .{ .op = op, .mode = .zp, .byte = base + 0x06, .cycles = 5 },
        .{ .op = op, .mode = .zpx, .byte = base + 0x16, .cycles = 6 },
        .{ .op = op, .mode = .abs, .byte = base + 0x0e, .cycles = 6 },
        .{ .op = op, .mode = .absx, .byte = base + 0x1e, .cycles = 7 },
    };
}

fn one(op: Op, byte: u8, cycles: u8) Entry {
    return .{ .op = op, .mode = .imp, .byte = byte, .cycles = cycles };
}

fn br(op: Op, byte: u8) Entry {
    return .{ .op = op, .mode = .rel, .byte = byte, .cycles = 2 };
}

/// The documented opcodes.
pub const table = alu(.ora, 0x01) ++ alu(.@"and", 0x21) ++ alu(.eor, 0x41) ++ alu(.adc, 0x61) ++
    alu(.lda, 0xa1) ++ alu(.cmp, 0xc1) ++ alu(.sbc, 0xe1) ++
    shift(.asl, 0x00) ++ shift(.rol, 0x20) ++ shift(.lsr, 0x40) ++ shift(.ror, 0x60) ++ [_]Entry{
    // STA has no immediate, and no extra cycle on a page.
    .{ .op = .sta, .mode = .zp, .byte = 0x85, .cycles = 3 },
    .{ .op = .sta, .mode = .zpx, .byte = 0x95, .cycles = 4 },
    .{ .op = .sta, .mode = .abs, .byte = 0x8d, .cycles = 4 },
    .{ .op = .sta, .mode = .absx, .byte = 0x9d, .cycles = 5 },
    .{ .op = .sta, .mode = .absy, .byte = 0x99, .cycles = 5 },
    .{ .op = .sta, .mode = .indx, .byte = 0x81, .cycles = 6 },
    .{ .op = .sta, .mode = .indy, .byte = 0x91, .cycles = 6 },
    .{ .op = .stx, .mode = .zp, .byte = 0x86, .cycles = 3 },
    .{ .op = .stx, .mode = .zpy, .byte = 0x96, .cycles = 4 },
    .{ .op = .stx, .mode = .abs, .byte = 0x8e, .cycles = 4 },
    .{ .op = .sty, .mode = .zp, .byte = 0x84, .cycles = 3 },
    .{ .op = .sty, .mode = .zpx, .byte = 0x94, .cycles = 4 },
    .{ .op = .sty, .mode = .abs, .byte = 0x8c, .cycles = 4 },
    .{ .op = .ldx, .mode = .imm, .byte = 0xa2, .cycles = 2 },
    .{ .op = .ldx, .mode = .zp, .byte = 0xa6, .cycles = 3 },
    .{ .op = .ldx, .mode = .zpy, .byte = 0xb6, .cycles = 4 },
    .{ .op = .ldx, .mode = .abs, .byte = 0xae, .cycles = 4 },
    .{ .op = .ldx, .mode = .absy, .byte = 0xbe, .cycles = 4, .page = true },
    .{ .op = .ldy, .mode = .imm, .byte = 0xa0, .cycles = 2 },
    .{ .op = .ldy, .mode = .zp, .byte = 0xa4, .cycles = 3 },
    .{ .op = .ldy, .mode = .zpx, .byte = 0xb4, .cycles = 4 },
    .{ .op = .ldy, .mode = .abs, .byte = 0xac, .cycles = 4 },
    .{ .op = .ldy, .mode = .absx, .byte = 0xbc, .cycles = 4, .page = true },
    .{ .op = .cpx, .mode = .imm, .byte = 0xe0, .cycles = 2 },
    .{ .op = .cpx, .mode = .zp, .byte = 0xe4, .cycles = 3 },
    .{ .op = .cpx, .mode = .abs, .byte = 0xec, .cycles = 4 },
    .{ .op = .cpy, .mode = .imm, .byte = 0xc0, .cycles = 2 },
    .{ .op = .cpy, .mode = .zp, .byte = 0xc4, .cycles = 3 },
    .{ .op = .cpy, .mode = .abs, .byte = 0xcc, .cycles = 4 },
    .{ .op = .bit, .mode = .zp, .byte = 0x24, .cycles = 3 },
    .{ .op = .bit, .mode = .abs, .byte = 0x2c, .cycles = 4 },
    .{ .op = .dec, .mode = .zp, .byte = 0xc6, .cycles = 5 },
    .{ .op = .dec, .mode = .zpx, .byte = 0xd6, .cycles = 6 },
    .{ .op = .dec, .mode = .abs, .byte = 0xce, .cycles = 6 },
    .{ .op = .dec, .mode = .absx, .byte = 0xde, .cycles = 7 },
    .{ .op = .inc, .mode = .zp, .byte = 0xe6, .cycles = 5 },
    .{ .op = .inc, .mode = .zpx, .byte = 0xf6, .cycles = 6 },
    .{ .op = .inc, .mode = .abs, .byte = 0xee, .cycles = 6 },
    .{ .op = .inc, .mode = .absx, .byte = 0xfe, .cycles = 7 },
    .{ .op = .jmp, .mode = .abs, .byte = 0x4c, .cycles = 3 },
    .{ .op = .jmp, .mode = .ind, .byte = 0x6c, .cycles = 5 },
    .{ .op = .jsr, .mode = .abs, .byte = 0x20, .cycles = 6 },
    br(.bpl, 0x10),
    br(.bmi, 0x30),
    br(.bvc, 0x50),
    br(.bvs, 0x70),
    br(.bcc, 0x90),
    br(.bcs, 0xb0),
    br(.bne, 0xd0),
    br(.beq, 0xf0),
    one(.brk, 0x00, 7),
    one(.rti, 0x40, 6),
    one(.rts, 0x60, 6),
    one(.php, 0x08, 3),
    one(.plp, 0x28, 4),
    one(.pha, 0x48, 3),
    one(.pla, 0x68, 4),
    one(.clc, 0x18, 2),
    one(.sec, 0x38, 2),
    one(.cli, 0x58, 2),
    one(.sei, 0x78, 2),
    one(.clv, 0xb8, 2),
    one(.cld, 0xd8, 2),
    one(.sed, 0xf8, 2),
    one(.dey, 0x88, 2),
    one(.txa, 0x8a, 2),
    one(.tya, 0x98, 2),
    one(.txs, 0x9a, 2),
    one(.tay, 0xa8, 2),
    one(.tax, 0xaa, 2),
    one(.tsx, 0xba, 2),
    one(.iny, 0xc8, 2),
    one(.dex, 0xca, 2),
    one(.inx, 0xe8, 2),
    one(.nop, 0xea, 2),
};

comptime {
    std.debug.assert(table.len == 151);
}

/// The entry of each byte, or null for a byte that is not documented.
pub const decode: [256]?Entry = blk: {
    @setEvalBranchQuota(100_000);
    var d: [256]?Entry = @splat(null);
    for (table) |t| {
        if (d[t.byte] != null) @compileError("two entries for one byte");
        d[t.byte] = t;
    }
    break :blk d;
};

pub fn opcode(op: Op, mode: Mode) ?u8 {
    for (table) |t| if (t.op == op and t.mode == mode) return t.byte;
    return null;
}

pub const Label = u32;

pub const Error = error{ OutOfMemory, BadMode, Range, Unbound };

/// The part of a label that an operand takes.
pub const Part = enum { word, lo, hi, rel };

const Fixup = struct { at: u32, label: Label, add: i32, part: Part };

pub const Asm = struct {
    gpa: std.mem.Allocator,
    org: u16,
    bytes: std.ArrayList(u8) = .empty,
    labels: std.ArrayList(?u32) = .empty,
    fixups: std.ArrayList(Fixup) = .empty,

    pub fn init(gpa: std.mem.Allocator, org: u16) Asm {
        return .{ .gpa = gpa, .org = org };
    }

    pub fn deinit(self: *Asm) void {
        self.bytes.deinit(self.gpa);
        self.labels.deinit(self.gpa);
        self.fixups.deinit(self.gpa);
    }

    /// The address of the next byte.
    pub fn here(self: *const Asm) u32 {
        return self.org + @as(u32, @intCast(self.bytes.items.len));
    }

    pub fn newLabel(self: *Asm) Error!Label {
        try self.labels.append(self.gpa, null);
        return @intCast(self.labels.items.len - 1);
    }

    pub fn bind(self: *Asm, l: Label) void {
        std.debug.assert(self.labels.items[l] == null);
        self.labels.items[l] = self.here();
    }

    /// Binds `l` to an address outside the code, such as the RAM after it.
    pub fn bindAt(self: *Asm, l: Label, addr: u32) void {
        self.labels.items[l] = addr;
    }

    pub fn byte(self: *Asm, b: u8) Error!void {
        try self.bytes.append(self.gpa, b);
    }

    fn opByte(o: Op, mode: Mode) Error!u8 {
        return opcode(o, mode) orelse error.BadMode;
    }

    /// An operation with no operand, or with the accumulator.
    pub fn op0(self: *Asm, o: Op) Error!void {
        const b = opcode(o, .imp) orelse try opByte(o, .acc);
        try self.byte(b);
    }

    /// An operation with a number as its operand.
    pub fn op(self: *Asm, o: Op, mode: Mode, v: u16) Error!void {
        try self.byte(try opByte(o, mode));
        switch (mode.len()) {
            0 => {},
            1 => {
                if (v > 0xff) return error.Range;
                try self.byte(@intCast(v));
            },
            2 => {
                try self.byte(@truncate(v));
                try self.byte(@intCast(v >> 8));
            },
            3 => unreachable,
        }
    }

    /// An operation with a label and an addend as its operand: an
    /// address, the low or the high byte of one (with `.imm`), or the
    /// target of a branch.
    pub fn opL(self: *Asm, o: Op, mode: Mode, l: Label, add: i32, part: Part) Error!void {
        try self.byte(try opByte(o, mode));
        try self.fixups.append(self.gpa, .{ .at = @intCast(self.bytes.items.len), .label = l, .add = add, .part = part });
        try self.byte(0);
        if (part == .word) try self.byte(0);
    }

    pub fn branch(self: *Asm, o: Op, l: Label) Error!void {
        return self.opL(o, .rel, l, 0, .rel);
    }

    /// A branch with no limit of distance: the inverted branch over a JMP.
    pub fn far(self: *Asm, o: Op, l: Label) Error!void {
        const inv: Op = switch (o) {
            .bcc => .bcs,
            .bcs => .bcc,
            .beq => .bne,
            .bne => .beq,
            .bmi => .bpl,
            .bpl => .bmi,
            .bvc => .bvs,
            .bvs => .bvc,
            else => return error.BadMode,
        };
        try self.byte(opcode(inv, .rel).?);
        try self.byte(3);
        try self.jmp(l);
    }

    pub fn jmp(self: *Asm, l: Label) Error!void {
        return self.opL(.jmp, .abs, l, 0, .word);
    }

    pub fn jsr(self: *Asm, l: Label) Error!void {
        return self.opL(.jsr, .abs, l, 0, .word);
    }

    /// A 2-byte word of data: the address of a label plus `add`.
    pub fn wordL(self: *Asm, l: Label, add: i32) Error!void {
        try self.fixups.append(self.gpa, .{ .at = @intCast(self.bytes.items.len), .label = l, .add = add, .part = .word });
        try self.byte(0);
        try self.byte(0);
    }

    pub fn word(self: *Asm, v: u16) Error!void {
        try self.byte(@truncate(v));
        try self.byte(@intCast(v >> 8));
    }

    /// Writes the fixups and gives the bytes.
    pub fn finish(self: *Asm) Error![]u8 {
        for (self.fixups.items) |f| {
            const base = self.labels.items[f.label] orelse return error.Unbound;
            const v: i64 = @as(i64, base) + f.add;
            const b = self.bytes.items;
            switch (f.part) {
                .word => {
                    if (v < 0 or v > 0xffff) return error.Range;
                    b[f.at] = @truncate(@as(u64, @intCast(v)));
                    b[f.at + 1] = @truncate(@as(u64, @intCast(v)) >> 8);
                },
                .lo => b[f.at] = @truncate(@as(u64, @bitCast(v))),
                .hi => b[f.at] = @truncate(@as(u64, @bitCast(v)) >> 8),
                .rel => {
                    const from: i64 = @as(i64, self.org) + f.at + 1;
                    const d = v - from;
                    if (d < -128 or d > 127) return error.Range;
                    b[f.at] = @bitCast(@as(i8, @intCast(d)));
                },
            }
        }
        return self.bytes.items;
    }
};

test "the encoder writes operands and resolves labels" {
    var a: Asm = .init(std.testing.allocator, 0x080d);
    defer a.deinit();
    const top = try a.newLabel();
    const data = try a.newLabel();
    a.bind(top);
    try a.op(.lda, .imm, 0x41);
    try a.opL(.sta, .abs, data, 1, .word);
    try a.opL(.lda, .imm, data, 0, .hi);
    try a.op0(.asl);
    try a.op0(.rts);
    try a.branch(.bne, top);
    a.bindAt(data, 0x1234);
    const b = try a.finish();
    try std.testing.expectEqualSlices(u8, &.{ 0xa9, 0x41, 0x8d, 0x35, 0x12, 0xa9, 0x12, 0x0a, 0x60, 0xd0, 0xf5 }, b);
    try std.testing.expectEqual(@as(?u8, 0xb1), opcode(.lda, .indy));
    try std.testing.expectError(error.BadMode, a.op(.sta, .imm, 0));
}
