//! The runtime of the 6502 back end (docs/dev/6502-plan.md): the
//! routines that the code of gen.zig calls, written with the assembler of
//! enc.zig. The image has only the routines that the code uses: a call
//! marks its routine, and `emitUsed` writes each marked routine, and the
//! routines that it calls, after the code.
//!
//! The registers of the code are in the zero page (board.Zp): ACC, the
//! value of an expression; B, a second operand; SP, the software stack,
//! which grows down in 2-byte cells; FP, the frame of the proc; T, a
//! pointer; and W, scratch. An int has 16 bits, in two's complement.
//!
//! The math follows Tcl and stops at a result that does not fit: `mul`
//! multiplies the magnitudes (shift and add) and checks the sign of the
//! product; `div` and `mod` divide the magnitudes (shift and subtract)
//! and then round the quotient down, so the remainder has the sign of
//! the divisor (tclExecute.c, INST_DIV and INST_MOD); `shl` stops when a
//! shift changes the sign bit.
//!
//! A stop has a code (`Code`) and a line. Inline code stops with
//! `JSR stop` and 3 bytes after it: the code and the line. A routine
//! stops with the code in A and the line in the static byte `line`, which
//! the code sets before the call. The stop prints `error: TEXT at line
//! N`, writes the code to the static byte `status`, and returns to BASIC
//! from the stack of the start.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const enc = @import("enc.zig");
const board_mod = @import("board.zig");

const Asm = enc.Asm;
const Label = enc.Label;
const Board = board_mod.Board;

pub const chrout: u16 = 0xffd2;

pub const Code = enum(u8) {
    done = 0,
    overflow = 1,
    divide = 2,
    index = 3,
    stack = 4,
    shift = 5,
    sid = 6,

    pub fn text(c: Code) []const u8 {
        return switch (c) {
            .done => "done",
            .overflow => "integer overflow",
            .divide => "divide by zero",
            .index => "array index out of range",
            .stack => "stack overflow",
            .shift => "negative shift argument",
            .sid => "sid value out of range",
        };
    }
};

/// The static bytes of the runtime, at the start of the static RAM.
pub const static = struct {
    pub const status = 0;
    pub const saved_s = 1;
    pub const line = 2;
    /// The control register of each voice, at 7 * (voice - 1).
    pub const ctrl = 4;
    pub const volume = 19;
    /// The table of the raster interrupt, its index, and a line.
    pub const raster_tbl = 20;
    pub const raster_idx = 22;
    pub const raster_line = 23;
    /// The byte of `kout`, and A in the handler with the KERNAL off.
    pub const kout_a = 24;
    pub const irq_a = 25;
    pub const size = 26;
};

/// The raster handler: the NOPs before the writes, and the offsets of
/// the operands that the start and the handler change.
const raster_delay = 3;
const raster_v1 = 9 + raster_delay;
const raster_a1 = raster_v1 + 2;
const raster_v2 = raster_a1 + 3;
const raster_a2 = raster_v2 + 2;
/// The offsets of the 9 operands of LDA abs,Y that read the table.
const raster_sites = [_]i32{ 28, 38, 49, 59, 69, 79, 88, 95, 102 };

/// The handler with the KERNAL ROM off (`raster_hw_irq`): the offsets
/// from its label. The code for the timer of the CIA comes first, then
/// the handler at `hw_base`. The handler does the first reads of the
/// table before the writes, in the time that the KERNAL path spends in
/// the ROM, so the writes come at the same cycle of the line.
const hw_ret = 26;
const hw_nmi = 32;
const hw_base = 33;
const hw_pre = hw_base + 9;
const hw_v1 = hw_base + 38;
const hw_a1 = hw_base + 40;
const hw_v2 = hw_base + 43;
const hw_a2 = hw_base + 45;
const hw_sites = [_]i32{ 18, 28, 49, 59, 69, 79, 88, 95, 102 };

pub const Routine = enum { push, pop_left, pop_t, drop, enter, leave, stop, ovf, stop_line, puts_str, print_int, umul, mul, udiv, div, mod, divmod, shl, shr, delay, voice_x, check4, sid_volume, sid_freq, sid_pulse, sid_wave, sid_gate, sid_adsr, sid_filter, sid_reg, copy, elem_list, elem_fix, elem_byte, lt, ge, gt, le, raster_on, raster_off, raster_irq, raster_hw_on, raster_hw_irq, raster_kstub, kout, fill, shr_x, zp_back, mulc, shl_x };

const n_routines = std.enums.values(Routine).len;

/// Encodes an ASCII byte as PETSCII for CHROUT in the lowercase set, or
/// null for a byte with no PETSCII form.
pub fn petscii(c: u8) ?u8 {
    return switch (c) {
        '\n' => 13,
        0x20...0x40, 0x5b, 0x5d => c,
        'a'...'z' => c - 0x20,
        'A'...'Z' => c + 0x80,
        else => null,
    };
}

pub const Rt = struct {
    a: *Asm,
    board: *const Board,
    /// The static RAM, and the lowest address of the software stack.
    static_l: Label,
    limit_l: Label,
    /// On a board with a port at $01: the program uses the raster
    /// interrupt, so it runs with the KERNAL ROM off while the interrupt
    /// is on, and each CHROUT goes through `kout`.
    fast: bool = false,
    labels: [n_routines]?Label = @splat(null),
    done: [n_routines]bool = @splat(false),

    pub fn label(rt: *Rt, r: Routine) enc.Error!Label {
        const i = @backingInt(r);
        if (rt.labels[i] == null) rt.labels[i] = try rt.a.newLabel();
        return rt.labels[i].?;
    }

    pub fn call(rt: *Rt, r: Routine) enc.Error!void {
        try rt.a.jsr(try rt.label(r));
    }

    /// JSR CHROUT, through `kout` when the KERNAL can be off.
    pub fn chroutCall(rt: *Rt) enc.Error!void {
        if (rt.fast) try rt.call(.kout) else try rt.o(.jsr, .abs, chrout);
    }

    /// Inline: stops with `code` at `line`.
    /// fill writes B to W + 2 bytes (1 or more) from (W); with `cp`, a
    /// copy reads them from (T). Whole pages first, then the rest: Y
    /// counts in the page, so a byte costs 13 cycles to fill and 18 to
    /// copy. The copy of an NES program uses it: its code is in ROM, so
    /// the copy with operands in the code does not work there.
    fn byteLoop(rt: *Rt, cp: bool) enc.Error!void {
        const a = rt.a;
        const tail = try a.newLabel();
        const done = try a.newLabel();
        if (!cp) try rt.o(.lda, .zp, rt.b(0));
        try rt.o(.ldy, .imm, 0);
        try rt.o(.ldx, .zp, rt.w(3));
        try a.branch(.beq, tail);
        const pg = try rt.here();
        if (cp) try rt.o(.lda, .indy, rt.t(0));
        try rt.o(.sta, .indy, rt.w(0));
        try rt.o0(.iny);
        try a.branch(.bne, pg);
        if (cp) try rt.o(.inc, .zp, rt.t(1));
        try rt.o(.inc, .zp, rt.w(1));
        try rt.o0(.dex);
        try a.branch(.bne, pg);
        a.bind(tail);
        try rt.o(.ldx, .zp, rt.w(2));
        try a.branch(.beq, done);
        const tl = try rt.here();
        if (cp) try rt.o(.lda, .indy, rt.t(0));
        try rt.o(.sta, .indy, rt.w(0));
        try rt.o0(.iny);
        try rt.o0(.dex);
        try a.branch(.bne, tl);
        a.bind(done);
        try rt.o0(.rts);
    }

    pub fn stopAt(rt: *Rt, code: Code, line: u32) enc.Error!void {
        // An overflow is the most common stop: its own routine saves the
        // byte of the code.
        if (code == .overflow) {
            try rt.call(.ovf);
        } else {
            try rt.call(.stop);
            try rt.a.byte(@backingInt(code));
        }
        try rt.a.word(@intCast(@min(line, 0xffff)));
    }

    // The zero page.
    fn acc(rt: *Rt, i: u8) u16 {
        return rt.board.zp.acc + i;
    }
    fn b(rt: *Rt, i: u8) u16 {
        return rt.board.zp.b + i;
    }
    fn sp(rt: *Rt, i: u8) u16 {
        return rt.board.zp.sp + i;
    }
    fn fp(rt: *Rt, i: u8) u16 {
        return rt.board.zp.fp + i;
    }
    fn t(rt: *Rt, i: u8) u16 {
        return rt.board.zp.t + i;
    }
    fn w(rt: *Rt, i: u8) u16 {
        return rt.board.zp.w + i;
    }

    fn o(rt: *Rt, op: enc.Op, mode: enc.Mode, v: u16) enc.Error!void {
        try rt.a.op(op, mode, v);
    }
    fn o0(rt: *Rt, op: enc.Op) enc.Error!void {
        try rt.a.op0(op);
    }
    /// An operation on a static byte of the runtime.
    fn st(rt: *Rt, op: enc.Op, mode: enc.Mode, off: i32) enc.Error!void {
        try rt.a.opL(op, mode, rt.static_l, off, .word);
    }
    fn sid(rt: *Rt, op: enc.Op, mode: enc.Mode, reg: u16) enc.Error!void {
        try rt.o(op, mode, rt.board.sid + reg);
    }
    fn here(rt: *Rt) enc.Error!Label {
        const l = try rt.a.newLabel();
        rt.a.bind(l);
        return l;
    }

    /// Writes each used routine.
    pub fn emitUsed(rt: *Rt) enc.Error!void {
        var again = true;
        while (again) {
            again = false;
            for (std.enums.values(Routine)) |r| {
                const i = @backingInt(r);
                if (rt.labels[i] == null or rt.done[i]) continue;
                rt.done[i] = true;
                again = true;
                rt.a.bind(rt.labels[i].?);
                try rt.emit(r);
            }
        }
    }

    /// SP -= 2.
    fn spDown(rt: *Rt) enc.Error!void {
        const skip = try rt.a.newLabel();
        try rt.o(.lda, .zp, rt.sp(0));
        try rt.o0(.sec);
        try rt.o(.sbc, .imm, 2);
        try rt.o(.sta, .zp, rt.sp(0));
        try rt.a.branch(.bcs, skip);
        try rt.o(.dec, .zp, rt.sp(1));
        rt.a.bind(skip);
    }

    /// SP += 2.
    fn spUp(rt: *Rt) enc.Error!void {
        const skip = try rt.a.newLabel();
        try rt.o(.lda, .zp, rt.sp(0));
        try rt.o0(.clc);
        try rt.o(.adc, .imm, 2);
        try rt.o(.sta, .zp, rt.sp(0));
        try rt.a.branch(.bcc, skip);
        try rt.o(.inc, .zp, rt.sp(1));
        rt.a.bind(skip);
    }

    /// The 2 bytes at (SP)+y to the zero page at `to`.
    fn loadCell(rt: *Rt, y: u8, to: u16) enc.Error!void {
        try rt.o(.ldy, .imm, y);
        try rt.o(.lda, .indy, rt.sp(0));
        try rt.o(.sta, .zp, to);
        try rt.o0(.iny);
        try rt.o(.lda, .indy, rt.sp(0));
        try rt.o(.sta, .zp, to + 1);
    }

    /// Negates the 2 bytes at `at` in the zero page.
    fn neg(rt: *Rt, at: u16, to: u16) enc.Error!void {
        try rt.o0(.sec);
        try rt.o(.lda, .imm, 0);
        try rt.o(.sbc, .zp, at);
        try rt.o(.sta, .zp, to);
        try rt.o(.lda, .imm, 0);
        try rt.o(.sbc, .zp, at + 1);
        try rt.o(.sta, .zp, to + 1);
    }

    /// Negates the 2 bytes at `at` when their sign bit is set.
    fn absOf(rt: *Rt, at: u16) enc.Error!void {
        const pos = try rt.a.newLabel();
        try rt.o(.lda, .zp, at + 1);
        try rt.a.branch(.bpl, pos);
        try rt.neg(at, at);
        rt.a.bind(pos);
    }

    /// LDA or STA of byte i of the line for a stop.
    pub fn lineOp(rt: *Rt, op: enc.Op, i: u8) enc.Error!void {
        if (rt.board.zp_line != 0) return rt.o(op, .zp, rt.board.zp_line + i);
        try rt.st(op, .abs, static.line + i);
    }

    fn fail(rt: *Rt, code: Code) enc.Error!void {
        try rt.o(.lda, .imm, @backingInt(code));
        try rt.a.jmp(try rt.label(.stop_line));
    }

    fn putsL(rt: *Rt, l: Label) enc.Error!void {
        try rt.a.opL(.lda, .imm, l, 0, .lo);
        try rt.o(.sta, .zp, rt.t(0));
        try rt.a.opL(.lda, .imm, l, 0, .hi);
        try rt.o(.sta, .zp, rt.t(1));
        try rt.call(.puts_str);
    }

    fn str(rt: *Rt, text: []const u8) enc.Error!void {
        for (text) |c| try rt.a.byte(petscii(c).?);
        try rt.a.byte(0);
    }

    fn emit(rt: *Rt, r: Routine) enc.Error!void {
        const a = rt.a;
        switch (r) {
            .push => {
                try rt.spDown();
                try rt.o(.ldy, .imm, 0);
                try rt.o(.lda, .zp, rt.acc(0));
                try rt.o(.sta, .indy, rt.sp(0));
                try rt.o0(.iny);
                try rt.o(.lda, .zp, rt.acc(1));
                try rt.o(.sta, .indy, rt.sp(0));
                try rt.o0(.rts);
            },
            .pop_left => {
                // B = ACC, then ACC = the top of the stack.
                try rt.o(.lda, .zp, rt.acc(0));
                try rt.o(.sta, .zp, rt.b(0));
                try rt.o(.lda, .zp, rt.acc(1));
                try rt.o(.sta, .zp, rt.b(1));
                try rt.loadCell(0, rt.acc(0));
                try rt.spUp();
                try rt.o0(.rts);
            },
            .pop_t => {
                try rt.loadCell(0, rt.t(0));
                try rt.spUp();
                try rt.o0(.rts);
            },
            .drop => {
                // SP += X.
                const skip = try a.newLabel();
                try rt.o0(.txa);
                try rt.o0(.clc);
                try rt.o(.adc, .zp, rt.sp(0));
                try rt.o(.sta, .zp, rt.sp(0));
                try a.branch(.bcc, skip);
                try rt.o(.inc, .zp, rt.sp(1));
                a.bind(skip);
                try rt.o0(.rts);
            },
            .enter => {
                // Push FP, SP -= X, FP = SP, the locals to 0, and the checks
                // of the two stacks.
                try rt.spDown();
                try rt.o(.ldy, .imm, 0);
                try rt.o(.lda, .zp, rt.fp(0));
                try rt.o(.sta, .indy, rt.sp(0));
                try rt.o0(.iny);
                try rt.o(.lda, .zp, rt.fp(1));
                try rt.o(.sta, .indy, rt.sp(0));
                try rt.o(.stx, .zp, rt.w(0));
                try rt.o(.lda, .zp, rt.sp(0));
                try rt.o0(.sec);
                try rt.o(.sbc, .zp, rt.w(0));
                try rt.o(.sta, .zp, rt.sp(0));
                try rt.o(.sta, .zp, rt.fp(0));
                try rt.o(.lda, .zp, rt.sp(1));
                try rt.o(.sbc, .imm, 0);
                try rt.o(.sta, .zp, rt.sp(1));
                try rt.o(.sta, .zp, rt.fp(1));
                const zdone = try a.newLabel();
                try rt.o(.lda, .imm, 0);
                try rt.o(.ldy, .zp, rt.w(0));
                try a.branch(.beq, zdone);
                const zl = try rt.here();
                try rt.o0(.dey);
                try rt.o(.sta, .indy, rt.fp(0));
                try a.branch(.bne, zl);
                a.bind(zdone);
                const bad = try a.newLabel();
                try rt.o(.lda, .zp, rt.sp(0));
                try a.opL(.cmp, .imm, rt.limit_l, 0, .lo);
                try rt.o(.lda, .zp, rt.sp(1));
                try a.opL(.sbc, .imm, rt.limit_l, 0, .hi);
                try a.branch(.bcc, bad);
                // The 6502 stack: 48 bytes for the KERNAL and the stop.
                try rt.o0(.tsx);
                try rt.o(.cpx, .imm, 0x30);
                try a.branch(.bcc, bad);
                try rt.o0(.rts);
                a.bind(bad);
                try rt.fail(.stack);
            },
            .leave => {
                // SP = FP + X, then pop FP.
                try rt.o0(.txa);
                try rt.o0(.clc);
                try rt.o(.adc, .zp, rt.fp(0));
                try rt.o(.sta, .zp, rt.sp(0));
                try rt.o(.lda, .zp, rt.fp(1));
                try rt.o(.adc, .imm, 0);
                try rt.o(.sta, .zp, rt.sp(1));
                try rt.loadCell(0, rt.fp(0));
                try rt.spUp();
                try rt.o0(.rts);
            },
            .stop => {
                // The 3 bytes after the JSR: the code and the line.
                try rt.o0(.pla);
                try rt.o(.sta, .zp, rt.t(0));
                try rt.o0(.pla);
                try rt.o(.sta, .zp, rt.t(1));
                try rt.o(.ldy, .imm, 2);
                try rt.o(.lda, .indy, rt.t(0));
                try rt.lineOp(.sta, 0);
                try rt.o0(.iny);
                try rt.o(.lda, .indy, rt.t(0));
                try rt.lineOp(.sta, 1);
                try rt.o(.ldy, .imm, 1);
                try rt.o(.lda, .indy, rt.t(0));
                try a.jmp(try rt.label(.stop_line));
            },
            .ovf => {
                // The 2 bytes after the JSR: the line of an overflow.
                try rt.o0(.pla);
                try rt.o(.sta, .zp, rt.t(0));
                try rt.o0(.pla);
                try rt.o(.sta, .zp, rt.t(1));
                try rt.o(.ldy, .imm, 1);
                try rt.o(.lda, .indy, rt.t(0));
                try rt.lineOp(.sta, 0);
                try rt.o0(.iny);
                try rt.o(.lda, .indy, rt.t(0));
                try rt.lineOp(.sta, 1);
                try rt.o(.lda, .imm, @backingInt(Code.overflow));
                try a.jmp(try rt.label(.stop_line));
            },
            .zp_back => {
                // Puts back the bytes of the zero page that the globals
                // use, from their copy after the static bytes of the
                // runtime.
                // An NES program has the zero page to itself.
                const n = if (rt.board.nes) 0 else rt.board.zp_hi - rt.board.zp_lo;
                if (n > 0) {
                    const l = try a.newLabel();
                    try rt.o(.ldx, .imm, n - 1);
                    a.bind(l);
                    try rt.st(.lda, .absx, static.size);
                    try rt.o(.sta, .zpx, rt.board.zp_lo);
                    try rt.o0(.dex);
                    try a.branch(.bpl, l);
                }
                try rt.o0(.rts);
            },
            .stop_line => {
                const err = try a.newLabel();
                const at_line = try a.newLabel();
                const texts = try a.newLabel();
                try rt.st(.sta, .abs, static.status);
                try rt.st(.ldx, .abs, static.saved_s);
                try rt.o0(.txs);
                try a.jsr(try rt.label(.zp_back));
                if (rt.board.port_end != 0) {
                    try rt.o(.lda, .imm, rt.board.port_end);
                    try rt.o(.sta, .zp, 1);
                }
                try rt.putsL(err);
                try rt.st(.lda, .abs, static.status);
                try rt.o0(.asl);
                try rt.o0(.tax);
                try a.opL(.lda, .absx, texts, 0, .word);
                try rt.o(.sta, .zp, rt.t(0));
                try a.opL(.lda, .absx, texts, 1, .word);
                try rt.o(.sta, .zp, rt.t(1));
                try rt.call(.puts_str);
                try rt.putsL(at_line);
                try rt.lineOp(.lda, 0);
                try rt.o(.sta, .zp, rt.acc(0));
                try rt.lineOp(.lda, 1);
                try rt.o(.sta, .zp, rt.acc(1));
                try rt.call(.print_int);
                try rt.o(.lda, .imm, 13);
                try rt.chroutCall();
                try rt.o0(.rts);
                // The texts.
                a.bind(err);
                try rt.str("\nerror: ");
                a.bind(at_line);
                try rt.str(" at line ");
                var ls: [std.enums.values(Code).len]Label = undefined;
                for (&ls) |*l| l.* = try a.newLabel();
                a.bind(texts);
                for (ls) |l| try a.wordL(l, 0);
                for (std.enums.values(Code), ls) |c, l| {
                    a.bind(l);
                    try rt.str(c.text());
                }
            },
            .puts_str => {
                const top = try rt.here();
                const end = try a.newLabel();
                try rt.o(.ldy, .imm, 0);
                const l = try rt.here();
                try rt.o(.lda, .indy, rt.t(0));
                try a.branch(.beq, end);
                try rt.chroutCall();
                try rt.o0(.iny);
                try a.branch(.bne, l);
                try rt.o(.inc, .zp, rt.t(1));
                try a.jmp(top);
                a.bind(end);
                try rt.o0(.rts);
            },
            .print_int => {
                // W = |ACC| after the sign; W2 is 1 once a digit is out.
                const pos = try a.newLabel();
                const go = try a.newLabel();
                try rt.o(.lda, .zp, rt.acc(1));
                try a.branch(.bpl, pos);
                try rt.o(.lda, .imm, '-');
                try rt.chroutCall();
                try rt.neg(rt.acc(0), rt.w(0));
                try a.jmp(go);
                a.bind(pos);
                try rt.o(.lda, .zp, rt.acc(0));
                try rt.o(.sta, .zp, rt.w(0));
                try rt.o(.lda, .zp, rt.acc(1));
                try rt.o(.sta, .zp, rt.w(1));
                a.bind(go);
                try rt.o(.lda, .imm, 0);
                try rt.o(.sta, .zp, rt.w(2));
                for ([_]u16{ 10000, 1000, 100, 10 }) |p| {
                    const l = try a.newLabel();
                    const out = try a.newLabel();
                    const skip = try a.newLabel();
                    try rt.o(.ldx, .imm, 0);
                    a.bind(l);
                    try rt.o(.lda, .zp, rt.w(0));
                    try rt.o(.cmp, .imm, p & 0xff);
                    try rt.o(.lda, .zp, rt.w(1));
                    try rt.o(.sbc, .imm, p >> 8);
                    try a.branch(.bcc, out);
                    try rt.o(.lda, .zp, rt.w(0));
                    try rt.o0(.sec);
                    try rt.o(.sbc, .imm, p & 0xff);
                    try rt.o(.sta, .zp, rt.w(0));
                    try rt.o(.lda, .zp, rt.w(1));
                    try rt.o(.sbc, .imm, p >> 8);
                    try rt.o(.sta, .zp, rt.w(1));
                    try rt.o0(.inx);
                    try a.jmp(l);
                    a.bind(out);
                    try rt.o0(.txa);
                    try rt.o(.ora, .zp, rt.w(2));
                    try a.branch(.beq, skip);
                    try rt.o0(.txa);
                    try rt.o(.ora, .imm, '0');
                    try rt.chroutCall();
                    try rt.o(.lda, .imm, 1);
                    try rt.o(.sta, .zp, rt.w(2));
                    a.bind(skip);
                }
                try rt.o(.lda, .zp, rt.w(0));
                try rt.o(.ora, .imm, '0');
                try rt.chroutCall();
                try rt.o0(.rts);
            },
            .umul => {
                // W3:W2:W1:W0 = ACC * B, unsigned: shift and add.
                try rt.o(.lda, .zp, rt.acc(0));
                try rt.o(.sta, .zp, rt.w(0));
                try rt.o(.lda, .zp, rt.acc(1));
                try rt.o(.sta, .zp, rt.w(1));
                try rt.o(.lda, .imm, 0);
                try rt.o(.sta, .zp, rt.w(2));
                try rt.o(.sta, .zp, rt.w(3));
                try rt.o(.ldx, .imm, 16);
                const l = try rt.here();
                const noadd = try a.newLabel();
                try rt.o(.lda, .zp, rt.w(0));
                try rt.o0(.lsr);
                try a.branch(.bcc, noadd);
                try rt.o0(.clc);
                try rt.o(.lda, .zp, rt.w(2));
                try rt.o(.adc, .zp, rt.b(0));
                try rt.o(.sta, .zp, rt.w(2));
                try rt.o(.lda, .zp, rt.w(3));
                try rt.o(.adc, .zp, rt.b(1));
                try rt.o(.sta, .zp, rt.w(3));
                a.bind(noadd);
                for ([_]u8{ 3, 2, 1, 0 }) |i| try rt.o(.ror, .zp, rt.w(i));
                try rt.o0(.dex);
                try a.branch(.bne, l);
                try rt.o0(.rts);
            },
            .mulc => {
                // ACC = ACC * B, B a constant from 3 to 255: the bits of B
                // from the low end. W holds ACC times 2^i. A partial sum
                // and W are never larger than the full product, so V
                // stops only an overflow of the full product.
                const ovf = try a.newLabel();
                const noadd = try a.newLabel();
                const done = try a.newLabel();
                try rt.o(.lda, .zp, rt.acc(0));
                try rt.o(.sta, .zp, rt.w(0));
                try rt.o(.lda, .zp, rt.acc(1));
                try rt.o(.sta, .zp, rt.w(1));
                try rt.o(.lda, .imm, 0);
                try rt.o(.sta, .zp, rt.acc(0));
                try rt.o(.sta, .zp, rt.acc(1));
                const l = try rt.here();
                try rt.o(.lsr, .zp, rt.b(0));
                try a.branch(.bcc, noadd);
                try rt.o0(.clc);
                try rt.o(.lda, .zp, rt.acc(0));
                try rt.o(.adc, .zp, rt.w(0));
                try rt.o(.sta, .zp, rt.acc(0));
                try rt.o(.lda, .zp, rt.acc(1));
                try rt.o(.adc, .zp, rt.w(1));
                try rt.o(.sta, .zp, rt.acc(1));
                try a.branch(.bvs, ovf);
                a.bind(noadd);
                try rt.o(.lda, .zp, rt.b(0));
                try a.branch(.beq, done);
                try rt.o(.asl, .zp, rt.w(0));
                try rt.o(.lda, .zp, rt.w(1));
                try rt.o(.adc, .zp, rt.w(1));
                try rt.o(.sta, .zp, rt.w(1));
                try a.branch(.bvc, l);
                a.bind(ovf);
                try rt.fail(.overflow);
                a.bind(done);
                try rt.o0(.rts);
            },
            .mul => {
                const ovf = try a.newLabel();
                const negr = try a.newLabel();
                try rt.o(.lda, .zp, rt.acc(1));
                try rt.o(.eor, .zp, rt.b(1));
                try rt.o(.sta, .zp, rt.w(4));
                try rt.absOf(rt.acc(0));
                try rt.absOf(rt.b(0));
                try rt.call(.umul);
                try rt.o(.lda, .zp, rt.w(2));
                try rt.o(.ora, .zp, rt.w(3));
                try a.far(.bne, ovf);
                try rt.o(.lda, .zp, rt.w(4));
                try a.branch(.bmi, negr);
                try rt.o(.lda, .zp, rt.w(1));
                try a.far(.bmi, ovf);
                try rt.o(.sta, .zp, rt.acc(1));
                try rt.o(.lda, .zp, rt.w(0));
                try rt.o(.sta, .zp, rt.acc(0));
                try rt.o0(.rts);
                // A negative product: at most $8000.
                a.bind(negr);
                const fits = try a.newLabel();
                try rt.o(.lda, .zp, rt.w(1));
                try rt.o(.cmp, .imm, 0x80);
                try a.branch(.bcc, fits);
                try a.far(.bne, ovf);
                try rt.o(.lda, .zp, rt.w(0));
                try a.far(.bne, ovf);
                a.bind(fits);
                try rt.neg(rt.w(0), rt.acc(0));
                try rt.o0(.rts);
                a.bind(ovf);
                try rt.fail(.overflow);
            },
            .udiv => {
                // W1:W0 / B, unsigned: the quotient in W1:W0 and the
                // remainder in W3:W2.
                try rt.o(.lda, .imm, 0);
                try rt.o(.sta, .zp, rt.w(2));
                try rt.o(.sta, .zp, rt.w(3));
                try rt.o(.ldx, .imm, 16);
                const l = try rt.here();
                const skip = try a.newLabel();
                try rt.o(.asl, .zp, rt.w(0));
                for ([_]u8{ 1, 2, 3 }) |i| try rt.o(.rol, .zp, rt.w(i));
                try rt.o(.lda, .zp, rt.w(2));
                try rt.o0(.sec);
                try rt.o(.sbc, .zp, rt.b(0));
                try rt.o0(.tay);
                try rt.o(.lda, .zp, rt.w(3));
                try rt.o(.sbc, .zp, rt.b(1));
                try a.branch(.bcc, skip);
                try rt.o(.sta, .zp, rt.w(3));
                try rt.o(.sty, .zp, rt.w(2));
                try rt.o(.inc, .zp, rt.w(0));
                a.bind(skip);
                try rt.o0(.dex);
                try a.branch(.bne, l);
                try rt.o0(.rts);
            },
            .div, .mod => {
                try rt.o(.lda, .imm, @intFromBool(r == .mod));
                try rt.o(.sta, .zp, rt.w(7));
                try a.jmp(try rt.label(.divmod));
            },
            .divmod => {
                // W5 = the sign of ACC, W6 = the sign of B; W1:W0 = |ACC|,
                // B = |B|.
                const zero = try a.newLabel();
                try rt.o(.lda, .zp, rt.b(0));
                try rt.o(.ora, .zp, rt.b(1));
                try a.far(.beq, zero);
                try rt.o(.lda, .zp, rt.acc(1));
                try rt.o(.sta, .zp, rt.w(5));
                try rt.o(.lda, .zp, rt.b(1));
                try rt.o(.sta, .zp, rt.w(6));
                try rt.absOf(rt.acc(0));
                try rt.absOf(rt.b(0));
                try rt.o(.lda, .zp, rt.acc(0));
                try rt.o(.sta, .zp, rt.w(0));
                try rt.o(.lda, .zp, rt.acc(1));
                try rt.o(.sta, .zp, rt.w(1));
                try rt.call(.udiv);
                // Signs that differ and a remainder: the quotient rounds
                // down, one more in magnitude, and the remainder is
                // |B| - the remainder.
                const same = try a.newLabel();
                try rt.o(.lda, .zp, rt.w(5));
                try rt.o(.eor, .zp, rt.w(6));
                try a.branch(.bpl, same);
                try rt.o(.lda, .zp, rt.w(2));
                try rt.o(.ora, .zp, rt.w(3));
                try a.branch(.beq, same);
                const noc = try a.newLabel();
                try rt.o(.inc, .zp, rt.w(0));
                try a.branch(.bne, noc);
                try rt.o(.inc, .zp, rt.w(1));
                a.bind(noc);
                try rt.o0(.sec);
                try rt.o(.lda, .zp, rt.b(0));
                try rt.o(.sbc, .zp, rt.w(2));
                try rt.o(.sta, .zp, rt.w(2));
                try rt.o(.lda, .zp, rt.b(1));
                try rt.o(.sbc, .zp, rt.w(3));
                try rt.o(.sta, .zp, rt.w(3));
                a.bind(same);
                const quot = try a.newLabel();
                try rt.o(.lda, .zp, rt.w(7));
                try a.branch(.beq, quot);
                // The remainder, with the sign of the divisor.
                const rpos = try a.newLabel();
                try rt.o(.lda, .zp, rt.w(2));
                try rt.o(.sta, .zp, rt.acc(0));
                try rt.o(.lda, .zp, rt.w(3));
                try rt.o(.sta, .zp, rt.acc(1));
                try rt.o(.lda, .zp, rt.w(6));
                try a.branch(.bpl, rpos);
                try rt.neg(rt.acc(0), rt.acc(0));
                a.bind(rpos);
                try rt.o0(.rts);
                // The quotient: negative when the signs differ.
                a.bind(quot);
                const qpos = try a.newLabel();
                const ovf = try a.newLabel();
                try rt.o(.lda, .zp, rt.w(5));
                try rt.o(.eor, .zp, rt.w(6));
                try a.branch(.bpl, qpos);
                try rt.neg(rt.w(0), rt.acc(0));
                try rt.o0(.rts);
                a.bind(qpos);
                try rt.o(.lda, .zp, rt.w(1));
                try a.far(.bmi, ovf);
                try rt.o(.sta, .zp, rt.acc(1));
                try rt.o(.lda, .zp, rt.w(0));
                try rt.o(.sta, .zp, rt.acc(0));
                try rt.o0(.rts);
                a.bind(ovf);
                try rt.fail(.overflow);
                a.bind(zero);
                try rt.fail(.divide);
            },
            .shl, .shr => {
                const negc = try a.newLabel();
                const big = try a.newLabel();
                const done = try a.newLabel();
                const width: u8 = if (r == .shl) 16 else 15;
                try rt.o(.lda, .zp, rt.b(1));
                try a.branch(.bmi, negc);
                try a.branch(.bne, big);
                try rt.o(.lda, .zp, rt.b(0));
                try rt.o(.cmp, .imm, width);
                try a.branch(.bcs, big);
                try rt.o0(.tax);
                try a.branch(.beq, done);
                const l = try rt.here();
                if (r == .shl) {
                    const ovf = try a.newLabel();
                    const ok = try a.newLabel();
                    // Bits 15 and 14 differ: the shift changes the sign.
                    try rt.o(.lda, .zp, rt.acc(1));
                    try rt.o0(.asl);
                    try rt.o(.eor, .zp, rt.acc(1));
                    try a.branch(.bpl, ok);
                    a.bind(ovf);
                    try rt.fail(.overflow);
                    a.bind(ok);
                    try rt.o(.asl, .zp, rt.acc(0));
                    try rt.o(.rol, .zp, rt.acc(1));
                    try rt.o0(.dex);
                    try a.branch(.bne, l);
                    a.bind(done);
                    try rt.o0(.rts);
                    // 16 or more: 0 stays 0, else the int overflows.
                    a.bind(big);
                    try rt.o(.lda, .zp, rt.acc(0));
                    try rt.o(.ora, .zp, rt.acc(1));
                    try a.far(.bne, ovf);
                    try rt.o0(.rts);
                } else {
                    try rt.o(.lda, .zp, rt.acc(1));
                    try rt.o(.cmp, .imm, 0x80);
                    try rt.o(.ror, .zp, rt.acc(1));
                    try rt.o(.ror, .zp, rt.acc(0));
                    try rt.o0(.dex);
                    try a.branch(.bne, l);
                    a.bind(done);
                    try rt.o0(.rts);
                    // 15 or more: the sign.
                    a.bind(big);
                    const pos = try a.newLabel();
                    try rt.o(.ldx, .imm, 0);
                    try rt.o(.lda, .zp, rt.acc(1));
                    try a.branch(.bpl, pos);
                    try rt.o0(.dex);
                    a.bind(pos);
                    try rt.o(.stx, .zp, rt.acc(0));
                    try rt.o(.stx, .zp, rt.acc(1));
                    try rt.o0(.rts);
                }
                a.bind(negc);
                try rt.fail(.shift);
            },
            .delay => {
                // ACC ms, by a busy loop of 23 + 5n cycles a ms.
                const per_ms = rt.board.hz / 1000;
                const n: u16 = @intCast(@min(255, (per_ms -| 23) / 5));
                const end = try a.newLabel();
                try rt.o(.lda, .zp, rt.acc(1));
                try a.branch(.bmi, end);
                const top = try rt.here();
                try rt.o(.lda, .zp, rt.acc(0));
                try rt.o(.ora, .zp, rt.acc(1));
                try a.branch(.beq, end);
                try rt.o(.ldx, .imm, n);
                const in = try rt.here();
                try rt.o0(.dex);
                try a.branch(.bne, in);
                const nob = try a.newLabel();
                try rt.o(.lda, .zp, rt.acc(0));
                try a.branch(.bne, nob);
                try rt.o(.dec, .zp, rt.acc(1));
                a.bind(nob);
                try rt.o(.dec, .zp, rt.acc(0));
                try a.jmp(top);
                a.bind(end);
                try rt.o0(.rts);
            },
            .voice_x => {
                // X = 7 * (ACC - 1) for a voice 1 to 3.
                const bad = try a.newLabel();
                try rt.o(.lda, .zp, rt.acc(1));
                try a.branch(.bne, bad);
                try rt.o(.ldx, .zp, rt.acc(0));
                try rt.o0(.dex);
                try rt.o(.cpx, .imm, 3);
                try a.branch(.bcs, bad);
                try rt.o0(.txa);
                try rt.o(.sta, .zp, rt.w(6));
                try rt.o0(.asl);
                try rt.o0(.asl);
                try rt.o0(.asl);
                try rt.o0(.sec);
                try rt.o(.sbc, .zp, rt.w(6));
                try rt.o0(.tax);
                try rt.o0(.rts);
                a.bind(bad);
                try rt.fail(.sid);
            },
            .check4 => {
                // A = ACC, which must be 0 to 15.
                const bad = try a.newLabel();
                try rt.o(.lda, .zp, rt.acc(1));
                try a.branch(.bne, bad);
                try rt.o(.lda, .zp, rt.acc(0));
                try rt.o(.cmp, .imm, 16);
                try a.branch(.bcs, bad);
                try rt.o0(.rts);
                a.bind(bad);
                try rt.fail(.sid);
            },
            .elem_list, .elem_fix, .elem_byte => {
                // T = the address of element ACC. The 6 bytes after the
                // JSR: the base, the address of the length of the list
                // (elem_list) or the size of the array (elem_fix), and
                // the line. W = the address of the JSR + 2; the return
                // goes past the 6 bytes.
                const bad = try a.newLabel();
                const ok = try a.newLabel();
                try rt.o0(.pla);
                try rt.o(.sta, .zp, rt.w(0));
                try rt.o0(.pla);
                try rt.o(.sta, .zp, rt.w(1));
                try rt.o0(.clc);
                try rt.o(.lda, .zp, rt.w(0));
                try rt.o(.adc, .imm, 6);
                try rt.o0(.tax);
                try rt.o(.lda, .zp, rt.w(1));
                try rt.o(.adc, .imm, 0);
                try rt.o0(.pha);
                try rt.o0(.txa);
                try rt.o0(.pha);
                try rt.o(.lda, .zp, rt.acc(1));
                try a.branch(.bmi, bad);
                if (r == .elem_list) {
                    try rt.o(.ldy, .imm, 3);
                    try rt.o(.lda, .indy, rt.w(0));
                    try rt.o(.sta, .zp, rt.t(0));
                    try rt.o0(.iny);
                    try rt.o(.lda, .indy, rt.w(0));
                    try rt.o(.sta, .zp, rt.t(1));
                    try rt.o(.ldy, .imm, 0);
                    try rt.o(.lda, .zp, rt.acc(0));
                    try rt.o(.cmp, .indy, rt.t(0));
                    try rt.o0(.iny);
                    try rt.o(.lda, .zp, rt.acc(1));
                    try rt.o(.sbc, .indy, rt.t(0));
                } else {
                    try rt.o(.ldy, .imm, 3);
                    try rt.o(.lda, .zp, rt.acc(0));
                    try rt.o(.cmp, .indy, rt.w(0));
                    try rt.o0(.iny);
                    try rt.o(.lda, .zp, rt.acc(1));
                    try rt.o(.sbc, .indy, rt.w(0));
                }
                try a.branch(.bcc, ok);
                a.bind(bad);
                try rt.o(.ldy, .imm, 5);
                try rt.o(.lda, .indy, rt.w(0));
                try rt.lineOp(.sta, 0);
                try rt.o0(.iny);
                try rt.o(.lda, .indy, rt.w(0));
                try rt.lineOp(.sta, 1);
                try rt.fail(.index);
                a.bind(ok);
                // An element of a byte array is 1 byte, else 2.
                try rt.o(.lda, .zp, rt.acc(0));
                if (r != .elem_byte) try rt.o0(.asl);
                try rt.o(.sta, .zp, rt.t(0));
                try rt.o(.lda, .zp, rt.acc(1));
                if (r != .elem_byte) try rt.o0(.rol);
                try rt.o(.sta, .zp, rt.t(1));
                try rt.o(.ldy, .imm, 1);
                try rt.o0(.clc);
                try rt.o(.lda, .zp, rt.t(0));
                try rt.o(.adc, .indy, rt.w(0));
                try rt.o(.sta, .zp, rt.t(0));
                try rt.o0(.iny);
                try rt.o(.lda, .zp, rt.t(1));
                try rt.o(.adc, .indy, rt.w(0));
                try rt.o(.sta, .zp, rt.t(1));
                try rt.o0(.rts);
            },
            .lt, .ge, .gt, .le => {
                // ACC = 1 or 0. lt and ge compare ACC < B, gt and le
                // compare B < ACC: N xor V of the subtraction.
                const d = try a.newLabel();
                const v = try a.newLabel();
                const yes = r == .lt or r == .gt;
                const x: u16, const y: u16 = if (r == .lt or r == .ge) .{ rt.acc(0), rt.b(0) } else .{ rt.b(0), rt.acc(0) };
                try rt.o(.ldx, .imm, @intFromBool(!yes));
                try rt.o(.lda, .zp, x);
                try rt.o(.cmp, .zp, y);
                try rt.o(.lda, .zp, x + 1);
                try rt.o(.sbc, .zp, y + 1);
                try a.branch(.bvc, v);
                try rt.o(.eor, .imm, 0x80);
                a.bind(v);
                try a.branch(.bpl, d);
                try rt.o0(if (yes) .inx else .dex);
                a.bind(d);
                try rt.o(.stx, .zp, rt.acc(0));
                try rt.o(.lda, .imm, 0);
                try rt.o(.sta, .zp, rt.acc(1));
                try rt.o0(.rts);
            },
            .raster_on => {
                // ACC = the table: 4 bytes for each write, {line, the
                // address of the register, the value}, sorted by line,
                // and a line 0 at the end. The handler reads the table
                // with LDA abs,Y: the start puts the address of the table
                // in those operands, and loads the first one or two
                // writes in the operands of the two LDA # and STA at the
                // top of the handler.
                try rt.o0(.sei);
                const irq = try rt.label(.raster_irq);
                for (raster_sites) |site| {
                    try rt.o(.lda, .zp, rt.acc(0));
                    try a.opL(.sta, .abs, irq, site + raster_delay, .word);
                    try rt.o(.lda, .zp, rt.acc(1));
                    try a.opL(.sta, .abs, irq, site + raster_delay + 1, .word);
                }
                const one = try a.newLabel();
                try rt.o(.ldy, .imm, 0);
                try rt.o(.lda, .indy, rt.acc(0));
                try rt.st(.sta, .abs, static.raster_line);
                try rt.o0(.sec);
                try rt.o(.sbc, .imm, 1);
                try rt.o(.sta, .abs, 0xd012);
                try rt.o0(.iny);
                try rt.o(.lda, .indy, rt.acc(0));
                try a.opL(.sta, .abs, irq, raster_a1 + 1, .word);
                try a.opL(.sta, .abs, irq, raster_a2 + 1, .word);
                try rt.o0(.iny);
                try rt.o(.lda, .indy, rt.acc(0));
                try a.opL(.sta, .abs, irq, raster_a1 + 2, .word);
                try a.opL(.sta, .abs, irq, raster_a2 + 2, .word);
                try rt.o0(.iny);
                try rt.o(.lda, .indy, rt.acc(0));
                try a.opL(.sta, .abs, irq, raster_v1 + 1, .word);
                try a.opL(.sta, .abs, irq, raster_v2 + 1, .word);
                try rt.o0(.iny);
                try rt.o(.lda, .indy, rt.acc(0));
                try rt.st(.cmp, .abs, static.raster_line);
                try a.branch(.bne, one);
                try rt.o0(.iny);
                try rt.o(.lda, .indy, rt.acc(0));
                try a.opL(.sta, .abs, irq, raster_a2 + 1, .word);
                try rt.o0(.iny);
                try rt.o(.lda, .indy, rt.acc(0));
                try a.opL(.sta, .abs, irq, raster_a2 + 2, .word);
                try rt.o0(.iny);
                try rt.o(.lda, .indy, rt.acc(0));
                try a.opL(.sta, .abs, irq, raster_v2 + 1, .word);
                try rt.o0(.iny);
                a.bind(one);
                try rt.st(.sty, .abs, static.raster_idx);
                try a.opL(.lda, .imm, irq, 0, .lo);
                try rt.o(.sta, .abs, 0x0314);
                try a.opL(.lda, .imm, irq, 0, .hi);
                try rt.o(.sta, .abs, 0x0315);
                try rt.o(.lda, .abs, 0xd011);
                try rt.o(.@"and", .imm, 0x7f);
                try rt.o(.sta, .abs, 0xd011);
                try rt.o(.lda, .imm, 1);
                try rt.o(.sta, .abs, 0xd019);
                try rt.o(.sta, .abs, 0xd01a);
                try rt.o0(.cli);
                try rt.o0(.rts);
            },
            .raster_off => {
                try rt.o0(.sei);
                if (rt.fast) {
                    try rt.o(.lda, .imm, rt.board.port_run);
                    try rt.o(.sta, .zp, 1);
                }
                try rt.o(.lda, .imm, 0);
                try rt.o(.sta, .abs, 0xd01a);
                try rt.o(.lda, .imm, 0x31);
                try rt.o(.sta, .abs, 0x0314);
                try rt.o(.lda, .imm, 0xea);
                try rt.o(.sta, .abs, 0x0315);
                try rt.o(.lda, .imm, 1);
                try rt.o(.sta, .abs, 0xd019);
                try rt.o0(.cli);
                try rt.o0(.rts);
            },
            .raster_irq => {
                // The KERNAL pushed A, X, and Y. The timer of the CIA
                // goes on to the KERNAL at $EA31. The interrupt comes one
                // line before the line of the writes. The previous
                // interrupt put the registers and the values of up to
                // two writes of the line in the operands of two LDA #
                // and STA, so the writes come in the right border of the
                // line before and the blank after it, before the bad line
                // of the line of the writes stops the 6502. With one
                // write of the line, the second STA writes it again. Then
                // the handler loads the next writes and sets the line of
                // the next interrupt. A third write of a line comes at
                // once, later in the line.
                const is_ras = try a.newLabel();
                const top = try a.newLabel();
                const same = try a.newLabel();
                const next = try a.newLabel();
                const single = try a.newLabel();
                const val = try a.newLabel();
                a.bind(top);
                const base = a.bytes.items.len;
                try rt.o(.lda, .abs, 0xd019);
                try rt.o0(.lsr);
                try a.branch(.bcs, is_ras);
                try rt.o(.jmp, .abs, 0xea31);
                a.bind(is_ras);
                var n: usize = 0;
                while (n < raster_delay) : (n += 1) try rt.o0(.nop);
                a.bind(val);
                std.debug.assert(a.bytes.items.len - base == raster_v1);
                // Raw bytes: the operands change, so the assembler must
                // not take A for a known value after them.
                for (0..2) |_| for ([_]u8{ 0xa9, 0, 0x8d, 0xff, 0xff }) |x| try a.byte(x);
                std.debug.assert(a.bytes.items.len - base == raster_a2 + 3);
                try rt.o(.lda, .imm, 1);
                try rt.o(.sta, .abs, 0xd019);
                try rt.st(.ldy, .abs, static.raster_idx);
                std.debug.assert(a.bytes.items.len + 1 - base == raster_sites[0] + raster_delay);
                try rt.o(.lda, .absy, 0xffff);
                try a.branch(.bne, next);
                try rt.o(.ldy, .imm, 0);
                try rt.st(.sty, .abs, static.raster_line);
                std.debug.assert(a.bytes.items.len + 1 - base == raster_sites[1] + raster_delay);
                try rt.o(.lda, .absy, 0xffff);
                a.bind(next);
                try rt.st(.cmp, .abs, static.raster_line);
                try rt.o0(.php);
                try rt.st(.sta, .abs, static.raster_line);
                try rt.o0(.iny);
                std.debug.assert(a.bytes.items.len + 1 - base == raster_sites[2] + raster_delay);
                try rt.o(.lda, .absy, 0xffff);
                try a.opL(.sta, .abs, top, raster_a1 + 1, .word);
                try a.opL(.sta, .abs, top, raster_a2 + 1, .word);
                try rt.o0(.iny);
                std.debug.assert(a.bytes.items.len + 1 - base == raster_sites[3] + raster_delay);
                try rt.o(.lda, .absy, 0xffff);
                try a.opL(.sta, .abs, top, raster_a1 + 2, .word);
                try a.opL(.sta, .abs, top, raster_a2 + 2, .word);
                try rt.o0(.iny);
                std.debug.assert(a.bytes.items.len + 1 - base == raster_sites[4] + raster_delay);
                try rt.o(.lda, .absy, 0xffff);
                try a.opL(.sta, .abs, top, raster_v1 + 1, .word);
                try a.opL(.sta, .abs, top, raster_v2 + 1, .word);
                try rt.o0(.iny);
                // A next write of the same line is the second write.
                std.debug.assert(a.bytes.items.len + 1 - base == raster_sites[5] + raster_delay);
                try rt.o(.lda, .absy, 0xffff);
                try rt.st(.cmp, .abs, static.raster_line);
                try a.branch(.bne, single);
                try rt.o0(.iny);
                std.debug.assert(a.bytes.items.len + 1 - base == raster_sites[6] + raster_delay);
                try rt.o(.lda, .absy, 0xffff);
                try a.opL(.sta, .abs, top, raster_a2 + 1, .word);
                try rt.o0(.iny);
                std.debug.assert(a.bytes.items.len + 1 - base == raster_sites[7] + raster_delay);
                try rt.o(.lda, .absy, 0xffff);
                try a.opL(.sta, .abs, top, raster_a2 + 2, .word);
                try rt.o0(.iny);
                std.debug.assert(a.bytes.items.len + 1 - base == raster_sites[8] + raster_delay);
                try rt.o(.lda, .absy, 0xffff);
                try a.opL(.sta, .abs, top, raster_v2 + 1, .word);
                try rt.o0(.iny);
                a.bind(single);
                try rt.st(.sty, .abs, static.raster_idx);
                try rt.o0(.plp);
                try a.branch(.beq, same);
                try rt.st(.lda, .abs, static.raster_line);
                try rt.o0(.sec);
                try rt.o(.sbc, .imm, 1);
                try rt.o(.sta, .abs, 0xd012);
                // Bit 7 of $D011 is bit 8 of the line: a write to $D011
                // in the program can set it, so it goes back to 0.
                try rt.o(.lda, .abs, 0xd011);
                try rt.o(.@"and", .imm, 0x7f);
                try rt.o(.sta, .abs, 0xd011);
                try rt.o(.jmp, .abs, 0xea81);
                a.bind(same);
                try a.jmp(val);
            },
            .kout => {
                // CHROUT with the KERNAL on, and then the port as it was.
                try rt.st(.sta, .abs, static.kout_a);
                try rt.o(.lda, .zp, 1);
                try rt.o0(.pha);
                try rt.o(.lda, .imm, rt.board.port_run);
                try rt.o(.sta, .zp, 1);
                try rt.st(.lda, .abs, static.kout_a);
                try rt.o(.jsr, .abs, chrout);
                try rt.o0(.pla);
                try rt.o(.sta, .zp, 1);
                try rt.st(.lda, .abs, static.kout_a);
                try rt.o0(.rts);
            },
            .raster_hw_on => {
                // As raster_on, for the handler of raster_hw_irq. The
                // vector at $FFFE in the RAM under the KERNAL goes to the
                // handler, the vector at $0314 goes to raster_kstub for
                // the time that the KERNAL is on, and the vector of the
                // NMI goes to an RTI. Then the KERNAL goes off.
                try rt.o0(.sei);
                const irq = try rt.label(.raster_hw_irq);
                const kstub = try rt.label(.raster_kstub);
                for (hw_sites) |site| {
                    try rt.o(.lda, .zp, rt.acc(0));
                    try a.opL(.sta, .abs, irq, hw_base + site, .word);
                    try rt.o(.lda, .zp, rt.acc(1));
                    try a.opL(.sta, .abs, irq, hw_base + site + 1, .word);
                }
                const one = try a.newLabel();
                try rt.o(.ldy, .imm, 0);
                try rt.o(.lda, .indy, rt.acc(0));
                try rt.st(.sta, .abs, static.raster_line);
                try rt.o0(.sec);
                try rt.o(.sbc, .imm, 1);
                try rt.o(.sta, .abs, 0xd012);
                try rt.o0(.iny);
                try rt.o(.lda, .indy, rt.acc(0));
                try a.opL(.sta, .abs, irq, hw_a1, .word);
                try a.opL(.sta, .abs, irq, hw_a2, .word);
                try rt.o0(.iny);
                try rt.o(.lda, .indy, rt.acc(0));
                try a.opL(.sta, .abs, irq, hw_a1 + 1, .word);
                try a.opL(.sta, .abs, irq, hw_a2 + 1, .word);
                try rt.o0(.iny);
                try rt.o(.lda, .indy, rt.acc(0));
                try a.opL(.sta, .abs, irq, hw_v1, .word);
                try a.opL(.sta, .abs, irq, hw_v2, .word);
                try rt.o0(.iny);
                try rt.o(.lda, .indy, rt.acc(0));
                try rt.st(.cmp, .abs, static.raster_line);
                try a.branch(.bne, one);
                try rt.o0(.iny);
                try rt.o(.lda, .indy, rt.acc(0));
                try a.opL(.sta, .abs, irq, hw_a2, .word);
                try rt.o0(.iny);
                try rt.o(.lda, .indy, rt.acc(0));
                try a.opL(.sta, .abs, irq, hw_a2 + 1, .word);
                try rt.o0(.iny);
                try rt.o(.lda, .indy, rt.acc(0));
                try a.opL(.sta, .abs, irq, hw_v2, .word);
                try rt.o0(.iny);
                a.bind(one);
                try rt.st(.sty, .abs, static.raster_idx);
                try a.opL(.lda, .imm, kstub, 0, .lo);
                try rt.o(.sta, .abs, 0x0314);
                try a.opL(.lda, .imm, kstub, 0, .hi);
                try rt.o(.sta, .abs, 0x0315);
                try a.opL(.lda, .imm, irq, hw_base, .lo);
                try rt.o(.sta, .abs, 0xfffe);
                try a.opL(.lda, .imm, irq, hw_base, .hi);
                try rt.o(.sta, .abs, 0xffff);
                try a.opL(.lda, .imm, irq, hw_nmi, .lo);
                try rt.o(.sta, .abs, 0xfffa);
                try a.opL(.lda, .imm, irq, hw_nmi, .hi);
                try rt.o(.sta, .abs, 0xfffb);
                try rt.o(.lda, .abs, 0xd011);
                try rt.o(.@"and", .imm, 0x7f);
                try rt.o(.sta, .abs, 0xd011);
                try rt.o(.lda, .imm, 1);
                try rt.o(.sta, .abs, 0xd019);
                try rt.o(.sta, .abs, 0xd01a);
                try rt.o(.lda, .imm, (rt.board.port_run & 0xfc) | 1);
                try rt.o(.sta, .zp, 1);
                try rt.o0(.cli);
                try rt.o0(.rts);
            },
            .raster_kstub => {
                // The KERNAL is on (in CHROUT, or after the end): the ROM
                // pushed A, X, and Y and came through $0314. The timer of
                // the CIA goes to the KERNAL. A raster interrupt takes X
                // back from the stack and goes to the handler, about 40
                // cycles later than with the KERNAL off.
                const ras = try a.newLabel();
                try rt.o(.lda, .abs, 0xd019);
                try rt.o0(.lsr);
                try a.branch(.bcs, ras);
                try rt.o(.jmp, .abs, 0xea31);
                a.bind(ras);
                try rt.o0(.pla);
                try rt.o0(.tay);
                try rt.o0(.pla);
                try rt.o0(.tax);
                try rt.o0(.tya);
                try rt.o0(.pha);
                const irq = try rt.label(.raster_hw_irq);
                try a.opL(.jmp, .abs, irq, hw_pre, .word);
            },
            .raster_hw_irq => {
                // The 6502 comes here from the vector at $FFFE, with the
                // KERNAL off. The handler keeps A and Y on the stack.
                const base = a.bytes.items.len;
                const ret = try a.newLabel();
                const other = try a.newLabel();
                const next = try a.newLabel();
                const single = try a.newLabel();
                const same = try a.newLabel();
                const pre = try a.newLabel();
                // The timer of the CIA: the KERNAL goes on for $EA31, on
                // a frame of an interrupt that returns to `ret`, which
                // turns the KERNAL off again.
                a.bind(other);
                try rt.o0(.pla);
                try rt.st(.sta, .abs, static.irq_a);
                try a.opL(.lda, .imm, ret, 0, .hi);
                try rt.o0(.pha);
                try a.opL(.lda, .imm, ret, 0, .lo);
                try rt.o0(.pha);
                try rt.o0(.php);
                try rt.st(.lda, .abs, static.irq_a);
                try rt.o0(.pha);
                try rt.o0(.txa);
                try rt.o0(.pha);
                try rt.o0(.tya);
                try rt.o0(.pha);
                try a.byte(0xa9);
                try a.byte(rt.board.port_run);
                try rt.o(.sta, .zp, 1);
                try rt.o(.jmp, .abs, 0xea31);
                std.debug.assert(a.bytes.items.len - base == hw_ret);
                a.bind(ret);
                try rt.o0(.pha);
                try a.byte(0xa9);
                try a.byte((rt.board.port_run & 0xfc) | 1);
                try rt.o(.sta, .zp, 1);
                try rt.o0(.pla);
                std.debug.assert(a.bytes.items.len - base == hw_nmi);
                try rt.o0(.rti);
                // The raster interrupt comes one line before the line of
                // the writes.
                std.debug.assert(a.bytes.items.len - base == hw_base);
                try rt.o0(.pha);
                try rt.o(.lda, .abs, 0xd019);
                try rt.o0(.lsr);
                try a.branch(.bcc, other);
                try rt.o0(.tya);
                try rt.o0(.pha);
                a.bind(pre);
                std.debug.assert(a.bytes.items.len - base == hw_pre);
                try a.byte(0xa9);
                try a.byte(1);
                try rt.o(.sta, .abs, 0xd019);
                try rt.st(.ldy, .abs, static.raster_idx);
                std.debug.assert(a.bytes.items.len + 1 - base == hw_base + hw_sites[0]);
                try rt.o(.lda, .absy, 0xffff);
                try a.branch(.bne, next);
                try rt.o(.ldy, .imm, 0);
                try rt.st(.sty, .abs, static.raster_line);
                std.debug.assert(a.bytes.items.len + 1 - base == hw_base + hw_sites[1]);
                try rt.o(.lda, .absy, 0xffff);
                a.bind(next);
                try rt.st(.cmp, .abs, static.raster_line);
                try rt.o0(.php);
                try rt.st(.sta, .abs, static.raster_line);
                // The writes. Raw bytes: the operands change.
                std.debug.assert(a.bytes.items.len + 1 - base == hw_v1);
                for (0..2) |_| for ([_]u8{ 0xa9, 0, 0x8d, 0xff, 0xff }) |x| try a.byte(x);
                std.debug.assert(a.bytes.items.len - base == hw_a2 + 2);
                try rt.o0(.iny);
                std.debug.assert(a.bytes.items.len + 1 - base == hw_base + hw_sites[2]);
                try rt.o(.lda, .absy, 0xffff);
                try a.opL(.sta, .abs, other, hw_a1, .word);
                try a.opL(.sta, .abs, other, hw_a2, .word);
                try rt.o0(.iny);
                std.debug.assert(a.bytes.items.len + 1 - base == hw_base + hw_sites[3]);
                try rt.o(.lda, .absy, 0xffff);
                try a.opL(.sta, .abs, other, hw_a1 + 1, .word);
                try a.opL(.sta, .abs, other, hw_a2 + 1, .word);
                try rt.o0(.iny);
                std.debug.assert(a.bytes.items.len + 1 - base == hw_base + hw_sites[4]);
                try rt.o(.lda, .absy, 0xffff);
                try a.opL(.sta, .abs, other, hw_v1, .word);
                try a.opL(.sta, .abs, other, hw_v2, .word);
                try rt.o0(.iny);
                // A next write of the same line is the second write.
                std.debug.assert(a.bytes.items.len + 1 - base == hw_base + hw_sites[5]);
                try rt.o(.lda, .absy, 0xffff);
                try rt.st(.cmp, .abs, static.raster_line);
                try a.branch(.bne, single);
                try rt.o0(.iny);
                std.debug.assert(a.bytes.items.len + 1 - base == hw_base + hw_sites[6]);
                try rt.o(.lda, .absy, 0xffff);
                try a.opL(.sta, .abs, other, hw_a2, .word);
                try rt.o0(.iny);
                std.debug.assert(a.bytes.items.len + 1 - base == hw_base + hw_sites[7]);
                try rt.o(.lda, .absy, 0xffff);
                try a.opL(.sta, .abs, other, hw_a2 + 1, .word);
                try rt.o0(.iny);
                std.debug.assert(a.bytes.items.len + 1 - base == hw_base + hw_sites[8]);
                try rt.o(.lda, .absy, 0xffff);
                try a.opL(.sta, .abs, other, hw_v2, .word);
                try rt.o0(.iny);
                a.bind(single);
                try rt.st(.sty, .abs, static.raster_idx);
                try rt.o0(.plp);
                try a.branch(.beq, same);
                try rt.st(.lda, .abs, static.raster_line);
                try rt.o0(.sec);
                try rt.o(.sbc, .imm, 1);
                try rt.o(.sta, .abs, 0xd012);
                try rt.o(.lda, .abs, 0xd011);
                try rt.o(.@"and", .imm, 0x7f);
                try rt.o(.sta, .abs, 0xd011);
                try rt.o0(.pla);
                try rt.o0(.tay);
                try rt.o0(.pla);
                try rt.o0(.rti);
                // A third write of the line: the reads and the writes
                // again, at once.
                a.bind(same);
                try a.jmp(pre);
            },
            .shr_x => {
                // ACC = ACC >> X, X from 1 to 15, with the sign. A count
                // of 8 or more moves the high byte first.
                const bits = try a.newLabel();
                const pos = try a.newLabel();
                const done = try a.newLabel();
                try rt.o(.cpx, .imm, 8);
                try a.branch(.bcc, bits);
                try rt.o(.lda, .zp, rt.acc(1));
                try rt.o(.sta, .zp, rt.acc(0));
                try rt.o(.@"and", .imm, 0x80);
                try a.branch(.beq, pos);
                try rt.o(.lda, .imm, 0xff);
                a.bind(pos);
                try rt.o(.sta, .zp, rt.acc(1));
                try rt.o0(.txa);
                try rt.o0(.sec);
                try rt.o(.sbc, .imm, 8);
                try a.branch(.beq, done);
                try rt.o0(.tax);
                a.bind(bits);
                // The high byte stays in A: 16 cycles a bit.
                try rt.o(.lda, .zp, rt.acc(1));
                const l = try rt.here();
                try rt.o(.cmp, .imm, 0x80);
                try rt.o0(.ror);
                try rt.o(.ror, .zp, rt.acc(0));
                try rt.o0(.dex);
                try a.branch(.bne, l);
                try rt.o(.sta, .zp, rt.acc(1));
                a.bind(done);
                try rt.o0(.rts);
            },
            .shl_x => {
                // ACC = ACC << X, X from 1 to 7. The int overflows when
                // ACC is not in -2^(15-X) .. 2^(15-X)-1: then the high
                // byte plus 2^(7-X) is 2^(8-X) or more, unsigned. The
                // check is once, and the high byte stays in A: 12 cycles
                // a bit.
                const add = try a.newLabel();
                const lim = try a.newLabel();
                const ok = try a.newLabel();
                try rt.o(.lda, .zp, rt.acc(1));
                try rt.o0(.clc);
                try a.opL(.adc, .absx, add, 0, .word);
                try a.opL(.cmp, .absx, lim, 0, .word);
                try a.branch(.bcc, ok);
                try rt.fail(.overflow);
                a.bind(ok);
                try rt.o(.lda, .zp, rt.acc(1));
                const l = try rt.here();
                try rt.o(.asl, .zp, rt.acc(0));
                try rt.o0(.rol);
                try rt.o0(.dex);
                try a.branch(.bne, l);
                try rt.o(.sta, .zp, rt.acc(1));
                try rt.o0(.rts);
                // The tables for X from 0 to 7 (0 is not used).
                a.bind(add);
                for (0..8) |k| try a.byte(if (k == 0) 0 else @as(u8, 1) << @intCast(7 - k));
                a.bind(lim);
                for (0..8) |k| try a.byte(if (k == 0) 0xff else @as(u8, 1) << @intCast(8 - k));
            },
            .copy => if (rt.board.nes) try rt.byteLoop(true) else {
                // Copies W + 2 bytes (1 or more) from T to W, from the
                // first byte to the last. The loop has 4 copies of LDA
                // abs,X; STA abs,X; INX, and the start writes the
                // operands: about 12 cycles for each byte. The rest
                // below a page goes first: X counts from -REST to 0 on
                // bases REST - 256 above the addresses, and the loop
                // starts at the copy that makes X reach 0 at its end.
                // Then each page: the high bytes of the operands go up
                // by 1, and X counts from 0 to 0.
                const body = try a.newLabel();
                const after = try a.newLabel();
                const done = try a.newLabel();
                const jmpop = try a.newLabel();
                const tab = try a.newLabel();
                for (0..2) |side| {
                    const lo: u16 = if (side == 0) rt.t(0) else rt.w(0);
                    const op_off: i32 = if (side == 0) 1 else 4;
                    try rt.o(.lda, .zp, lo);
                    try rt.o0(.clc);
                    try rt.o(.adc, .zp, rt.w(2));
                    for (0..4) |k| try a.opL(.sta, .abs, body, op_off + 7 * @as(i32, @intCast(k)), .word);
                    try rt.o(.lda, .zp, lo + 1);
                    try rt.o(.adc, .imm, 0xff);
                    for (0..4) |k| try a.opL(.sta, .abs, body, op_off + 1 + 7 * @as(i32, @intCast(k)), .word);
                }
                try rt.o(.lda, .zp, rt.w(2));
                try a.branch(.beq, after);
                try rt.o(.eor, .imm, 0xff);
                try rt.o0(.tax);
                try rt.o0(.inx);
                try rt.o(.lda, .zp, rt.w(2));
                try rt.o(.@"and", .imm, 3);
                try rt.o0(.tay);
                try a.opL(.lda, .absy, tab, 0, .word);
                try rt.o0(.clc);
                try a.opL(.adc, .imm, body, 0, .lo);
                try a.opL(.sta, .abs, jmpop, 1, .word);
                try a.opL(.lda, .imm, body, 0, .hi);
                try rt.o(.adc, .imm, 0);
                try a.opL(.sta, .abs, jmpop, 2, .word);
                // Raw bytes: the operands change.
                a.bind(jmpop);
                for ([_]u8{ 0x4c, 0xff, 0xff }) |x| try a.byte(x);
                a.bind(body);
                for (0..4) |_| for ([_]u8{ 0xbd, 0xff, 0xff, 0x9d, 0xff, 0xff, 0xe8 }) |x| try a.byte(x);
                try a.branch(.bne, body);
                a.bind(after);
                for (0..4) |k| {
                    try a.opL(.inc, .abs, body, 2 + 7 * @as(i32, @intCast(k)), .word);
                    try a.opL(.inc, .abs, body, 5 + 7 * @as(i32, @intCast(k)), .word);
                }
                try rt.o(.lda, .zp, rt.w(3));
                try a.branch(.beq, done);
                try rt.o(.dec, .zp, rt.w(3));
                try rt.o(.ldx, .imm, 0);
                try a.jmp(body);
                a.bind(done);
                try rt.o0(.rts);
                // The offset of the first copy for REST & 3.
                a.bind(tab);
                for ([_]u8{ 0, 21, 14, 7 }) |x| try a.byte(x);
            },
            .fill => try rt.byteLoop(false),
            .sid_volume => {
                try rt.call(.check4);
                try rt.o(.sta, .zp, rt.b(0));
                try rt.st(.lda, .abs, static.volume);
                try rt.o(.@"and", .imm, 0xf0);
                try rt.o(.ora, .zp, rt.b(0));
                try rt.st(.sta, .abs, static.volume);
                try rt.sid(.sta, .abs, 0x18);
                try rt.o0(.rts);
            },
            .sid_freq, .sid_reg => {
                // The register = HZ * 2^24 / the clock, as (HZ * K) >> 8.
                // sid_reg takes the register value in ACC.
                const bad = try a.newLabel();
                if (r == .sid_freq) {
                    const k: u16 = @intCast((@as(u64, 1) << 32) / rt.board.hz);
                    try rt.o(.lda, .zp, rt.acc(1));
                    try a.branch(.bmi, bad);
                    try rt.o(.lda, .imm, k & 0xff);
                    try rt.o(.sta, .zp, rt.b(0));
                    try rt.o(.lda, .imm, k >> 8);
                    try rt.o(.sta, .zp, rt.b(1));
                    try rt.call(.umul);
                    try rt.o(.lda, .zp, rt.w(3));
                    try a.branch(.bne, bad);
                    try rt.o(.lda, .zp, rt.w(1));
                    try rt.o(.sta, .zp, rt.b(0));
                    try rt.o(.lda, .zp, rt.w(2));
                    try rt.o(.sta, .zp, rt.b(1));
                } else {
                    try rt.o(.lda, .zp, rt.acc(0));
                    try rt.o(.sta, .zp, rt.b(0));
                    try rt.o(.lda, .zp, rt.acc(1));
                    try rt.o(.sta, .zp, rt.b(1));
                }
                try rt.loadCell(0, rt.acc(0));
                try rt.call(.voice_x);
                try rt.o(.lda, .zp, rt.b(0));
                try rt.sid(.sta, .absx, 0);
                try rt.o(.lda, .zp, rt.b(1));
                try rt.sid(.sta, .absx, 1);
                try rt.o0(.rts);
                a.bind(bad);
                try rt.fail(.sid);
            },
            .sid_filter => {
                // The stack: MODES at 4, CUTOFF at 2, RESONANCE at 0; VOICES in ACC.
                // The modes and the voices are 1 to 7, from the compiler.
                const bad = try a.newLabel();
                try rt.o(.lda, .zp, rt.acc(0));
                try rt.o(.sta, .zp, rt.b(0));
                try rt.loadCell(0, rt.acc(0));
                try rt.call(.check4);
                for (0..4) |_| try rt.o0(.asl);
                try rt.o(.ora, .zp, rt.b(0));
                try rt.o(.sta, .zp, rt.b(0));
                try rt.loadCell(2, rt.acc(0));
                try rt.o(.lda, .zp, rt.acc(1));
                try rt.o(.cmp, .imm, 8);
                try a.branch(.bcs, bad);
                // The low 3 bits to $D415, the high 8 bits to $D416.
                try rt.o(.lda, .zp, rt.acc(0));
                try rt.o(.@"and", .imm, 7);
                try rt.o(.sta, .zp, rt.w(0));
                try rt.o(.lda, .zp, rt.acc(0));
                for (0..3) |_| try rt.o0(.lsr);
                try rt.o(.sta, .zp, rt.w(1));
                try rt.o(.lda, .zp, rt.acc(1));
                for (0..5) |_| try rt.o0(.asl);
                try rt.o(.ora, .zp, rt.w(1));
                try rt.o(.sta, .zp, rt.w(1));
                try rt.loadCell(4, rt.acc(0));
                try rt.o(.lda, .zp, rt.acc(0));
                for (0..4) |_| try rt.o0(.asl);
                try rt.o(.sta, .zp, rt.w(2));
                try rt.st(.lda, .abs, static.volume);
                try rt.o(.@"and", .imm, 0x0f);
                try rt.o(.ora, .zp, rt.w(2));
                try rt.st(.sta, .abs, static.volume);
                try rt.o(.lda, .zp, rt.w(0));
                try rt.sid(.sta, .abs, 0x15);
                try rt.o(.lda, .zp, rt.w(1));
                try rt.sid(.sta, .abs, 0x16);
                try rt.o(.lda, .zp, rt.b(0));
                try rt.sid(.sta, .abs, 0x17);
                try rt.st(.lda, .abs, static.volume);
                try rt.sid(.sta, .abs, 0x18);
                try rt.o0(.rts);
                a.bind(bad);
                try rt.fail(.sid);
            },
            .sid_pulse => {
                const bad = try a.newLabel();
                try rt.o(.lda, .zp, rt.acc(1));
                try rt.o(.cmp, .imm, 0x10);
                try a.branch(.bcs, bad);
                try rt.o(.sta, .zp, rt.b(1));
                try rt.o(.lda, .zp, rt.acc(0));
                try rt.o(.sta, .zp, rt.b(0));
                try rt.loadCell(0, rt.acc(0));
                try rt.call(.voice_x);
                try rt.o(.lda, .zp, rt.b(0));
                try rt.sid(.sta, .absx, 2);
                try rt.o(.lda, .zp, rt.b(1));
                try rt.sid(.sta, .absx, 3);
                try rt.o0(.rts);
                a.bind(bad);
                try rt.fail(.sid);
            },
            .sid_wave, .sid_gate => {
                if (r == .sid_wave) {
                    // The bit of the wave: $10 << the index of the word.
                    try rt.o(.ldy, .zp, rt.acc(0));
                    try rt.o(.lda, .imm, 0x10);
                    const l = try rt.here();
                    const d = try a.newLabel();
                    try rt.o0(.dey);
                    try a.branch(.bmi, d);
                    try rt.o0(.asl);
                    try a.jmp(l);
                    a.bind(d);
                } else {
                    const z = try a.newLabel();
                    try rt.o(.lda, .zp, rt.acc(0));
                    try rt.o(.ora, .zp, rt.acc(1));
                    try a.branch(.beq, z);
                    try rt.o(.lda, .imm, 1);
                    a.bind(z);
                }
                try rt.o(.sta, .zp, rt.b(0));
                try rt.loadCell(0, rt.acc(0));
                try rt.call(.voice_x);
                try rt.a.opL(.lda, .absx, rt.static_l, static.ctrl, .word);
                try rt.o(.@"and", .imm, if (r == .sid_wave) 0x0f else 0xfe);
                try rt.o(.ora, .zp, rt.b(0));
                try rt.a.opL(.sta, .absx, rt.static_l, static.ctrl, .word);
                try rt.sid(.sta, .absx, 4);
                try rt.o0(.rts);
            },
            .sid_adsr => {
                // The stack: VOICE at 6, A at 4, D at 2, S at 0; R in ACC.
                try rt.call(.check4);
                try rt.o(.sta, .zp, rt.b(1));
                try rt.loadCell(0, rt.acc(0));
                try rt.call(.check4);
                for (0..4) |_| try rt.o0(.asl);
                try rt.o(.ora, .zp, rt.b(1));
                try rt.o(.sta, .zp, rt.b(1));
                try rt.loadCell(2, rt.acc(0));
                try rt.call(.check4);
                try rt.o(.sta, .zp, rt.b(0));
                try rt.loadCell(4, rt.acc(0));
                try rt.call(.check4);
                for (0..4) |_| try rt.o0(.asl);
                try rt.o(.ora, .zp, rt.b(0));
                try rt.o(.sta, .zp, rt.b(0));
                try rt.loadCell(6, rt.acc(0));
                try rt.call(.voice_x);
                try rt.o(.lda, .zp, rt.b(0));
                try rt.sid(.sta, .absx, 5);
                try rt.o(.lda, .zp, rt.b(1));
                try rt.sid(.sta, .absx, 6);
                try rt.o0(.rts);
            },
        }
    }
};
