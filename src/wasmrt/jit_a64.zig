//! The JIT tier of the wasm engine on arm64 (AAPCS64), on macOS and Linux.
//!
//! The design of `jit_x64.zig`: one pass over the internal code of each
//! function, with the cache of registers of `jit_cache.zig`. The hot
//! locals live in registers, each operand is in its slot, a register, a
//! constant, or a copy of a local, and the operands go to their slots only
//! at a label, a branch, a helper, or a call. The code keeps the frame
//! layout of the interpreter (the 64-bit slots of `Store.stack`), a wasm
//! call to a function of the same instance is a native `bl`, and the
//! instructions that this file does not write go to `rt.hSimple`, which
//! runs the code of `exec.zig`. The float instructions here are the ones
//! that the code of the interpreter compiles to on arm64, so the two tiers
//! give the same results, traps, and NaN bits.
//!
//! Exact limits, as on x86-64: a function uses one compute unit at its
//! entry and a `tick` one at each loop start, with the count in x24; the
//! depth of calls has the maximum of the interpreter, and one compare of
//! the stack pointer checks it with the native stack (see `compile`); a
//! memory access checks its bounds against the length of memory 0.
//!
//! Registers:
//!
//! - x19 the `Ctx` of the run, x20 the address of the frame, x21 the
//!   offset of the frame in the stack (the stack can move when it grows),
//!   x22 and x23 the address and the length of memory 0, x24 the compute
//!   units.
//! - The integer locals in x25 to x28 (kept by a call of the platform),
//!   then x12 to x15; the float locals in d8 to d15.
//! - Scratch: x9 to x11, x0 to x7, and the registers of locals that the
//!   function does not use; d0 to d7 and d16 to d23. x8 holds the target
//!   of an indirect call, x16 and x17 are the temporaries of addresses and
//!   of the encoders, and x18 is the platform register.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const a64 = @import("../jit/a64.zig");
const mod = @import("module.zig");
const exec = @import("exec.zig");
const rt = @import("jit_rt.zig");
const guard = @import("guard.zig");
const jc = @import("jit_cache.zig");
const simd = @import("jit_a64_simd.zig");

const Asm = a64.Asm;
const Reg = a64.Reg;
const Label = a64.Label;
const Cond = a64.Cond;
const off = rt.off;
const T = rt.T;
const Code = rt.Code;
const RC = jc.Cache(Compiler, u5);

/// arm64 macOS and Linux, where `src/jit/mem.zig` makes an executable
/// region for arm64. iOS forbids code made at run time, so the engine
/// interprets there.
pub const supported = builtin.cpu.arch == .aarch64 and (builtin.os.tag == .macos or builtin.os.tag == .linux);
/// The code asks the store for more compute units when its count is used.
pub const asks_for_units = supported;

const CTX: u5 = 19;
const FRAME: u5 = 20;
const FOFF: u5 = 21;
const MBASE: u5 = 22;
const MLEN: u5 = 23;
const UNITS: u5 = 24;
const X8: u5 = 8;
const X16: u5 = 16;
const X17: u5 = 17;
const ZR: u5 = 31;

fn reg(r: u5) Reg {
    return @fromBackingInt(@intCast(r));
}

fn u(r: u5) u32 {
    return r;
}

fn ci(o: usize) i64 {
    return @intCast(o);
}

/// The bit of the forms of 64 bits.
fn sf(wide: bool) u32 {
    return if (wide) 0x8000_0000 else 0;
}

/// The bit of the forms of f64.
fn ft(f32v: bool) u32 {
    return if (f32v) 0 else 1 << 22;
}

const Alu = enum { add, sub, @"and", orr, eor };

fn aluWord(o: Alu) u32 {
    return switch (o) {
        .add => 0x0B000000,
        .sub => 0x4B000000,
        .@"and" => 0x0A000000,
        .orr => 0x2A000000,
        .eor => 0x4A000000,
    };
}

fn neg(c: Cond) Cond {
    return a64.invert(c);
}

/// An integer operand: a register, or a constant for the forms with an
/// immediate of 12 bits.
const Src = union(enum) { r: u5, imm: u12 };

const Compiler = struct {
    s: Asm,
    m: *const mod.Module,
    f: *const mod.Func = undefined,
    func_labels: []Label,
    /// The trap stubs of the current function, which follow its code:
    /// a conditional branch reaches only 1 MiB.
    trap_labels: [16]Label = undefined,
    trap_used: u16 = 0,
    trap_x0: Label = undefined,
    /// The code that asks the store for more compute units (`stubs`).
    more: Label = undefined,
    /// One for each `tick` of the function: where it jumps with no unit
    /// left, and where the function goes on with new units.
    ticks: std.ArrayList(struct { ask: Label, back: Label }) = .empty,
    /// No bounds checks on loads: the code runs on a memory with guard
    /// pages.
    guarded: bool = false,
    exit: Label = undefined,
    /// A label for each instruction that is a branch target, or null.
    targets: []?Label = &.{},
    a: std.mem.Allocator,
    /// The cache of registers (`jit_cache.zig`).
    rc: RC = .{},
    /// The count of the inline caches of call_indirect.
    n_ic: u32 = 0,
    /// The 16-byte constants of the SIMD code of the current function,
    /// after its trap stubs.
    consts: std.ArrayList(struct { l: Label, v: u128 }) = .empty,

    // ---- The moves of the cache of registers ----

    pub const local_g = [_]u5{ 25, 26, 27, 28, 12, 13, 14, 15 };
    pub const local_x = [_]u5{ 8, 9, 10, 11, 12, 13, 14, 15 };
    pub const scratch_g = [_]u5{ 9, 10, 11, 0, 1, 2, 3, 4, 5, 6, 7 };
    pub const scratch_x = [_]u5{ 0, 1, 2, 3, 4, 5, 6, 7, 16, 17, 18, 19, 20, 21, 22, 23 };

    pub fn calleeSaved(r: u5) bool {
        return r >= 19 and r <= 28;
    }

    /// AAPCS64 keeps the low 64 bits of d8 to d15 over a call.
    pub fn calleeSavedX(r: u5) bool {
        return r >= 8 and r <= 15;
    }

    pub fn ldG(k: *Compiler, r: u5, slot: u32) !void {
        try k.s.ldr(reg(r), reg(FRAME), 8 * @as(i64, slot));
    }

    pub fn stG(k: *Compiler, slot: u32, r: u5) !void {
        try k.s.str(reg(r), reg(FRAME), 8 * @as(i64, slot));
    }

    pub fn movG(k: *Compiler, d: u5, r: u5) !void {
        if (d != r) try k.w(0xAA000000 | u(r) << 16 | u(ZR) << 5 | d); // orr d, zr, r
    }

    pub fn immG(k: *Compiler, r: u5, v: u64) !void {
        try k.s.movImm(reg(r), @bitCast(v));
    }

    pub fn stImm(k: *Compiler, slot: u32, v: u64) !bool {
        if (v != 0) return false;
        try k.s.str(.zr, reg(FRAME), 8 * @as(i64, slot));
        return true;
    }

    pub fn ldX(k: *Compiler, f32v: bool, x: u5, slot: u32) !void {
        const o = 8 * @as(u32, slot);
        if (f32v) {
            if (o <= 16380) return k.w(0xBD400000 | (o / 4) << 10 | u(FRAME) << 5 | x);
            try k.addK(X17, FRAME, o);
            return k.w(0xBD400000 | u(X17) << 5 | x);
        }
        try k.s.ldrD(@fromBackingInt(@intCast(x)), reg(FRAME), o);
    }

    pub fn stX(k: *Compiler, f32v: bool, slot: u32, x: u5) !void {
        if (f32v) {
            // The 4 bytes of the f32 and 4 bytes of zeros.
            try k.w(0x1E260000 | u(x) << 5 | X17); // fmov w17, s
            return k.s.str(reg(X17), reg(FRAME), 8 * @as(i64, slot));
        }
        try k.s.strD(@fromBackingInt(@intCast(x)), reg(FRAME), 8 * @as(i64, slot));
    }

    pub fn movX(k: *Compiler, d: u5, x: u5) !void {
        if (d != x) try k.w(0x1E604000 | u(x) << 5 | d); // fmov d, d
    }

    pub fn zeroX(k: *Compiler, x: u5) !void {
        try k.w(0x2F00E400 | u(x)); // movi d, #0
    }

    /// A v128 between a vector register and its slots: `ldr q` and
    /// `str q` take an offset of a multiple of 16, so an odd slot goes
    /// through x17.
    pub fn ldV(k: *Compiler, x: u5, slot: u32) !void {
        const o = 8 * @as(u32, slot);
        if (o % 16 == 0 and o < 65536) return k.w(0x3DC00000 | (o / 16) << 10 | u(FRAME) << 5 | x);
        try k.addK(X17, FRAME, o);
        try k.w(0x3DC00000 | u(X17) << 5 | x);
    }

    pub fn stV(k: *Compiler, slot: u32, x: u5) !void {
        const o = 8 * @as(u32, slot);
        if (o % 16 == 0 and o < 65536) return k.w(0x3D800000 | (o / 16) << 10 | u(FRAME) << 5 | x);
        try k.addK(X17, FRAME, o);
        try k.w(0x3D800000 | u(X17) << 5 | x);
    }

    pub fn movV(k: *Compiler, d: u5, x: u5) !void {
        if (d != x) try k.w(0x4EA01C00 | u(x) << 16 | u(x) << 5 | d); // orr d.16b, x, x
    }

    /// The label of the 16-byte constant `v` after the trap stubs.
    pub fn constV(k: *Compiler, v: u128) !Label {
        for (k.consts.items) |c| if (c.v == v) return c.l;
        const l = try k.s.newLabel();
        try k.consts.append(k.a, .{ .l = l, .v = v });
        return l;
    }

    pub fn xToG(k: *Compiler, f32v: bool, r: u5, x: u5) !void {
        try k.w((if (f32v) @as(u32, 0x1E260000) else 0x9E660000) | u(x) << 5 | r);
    }

    pub fn gToX(k: *Compiler, f32v: bool, x: u5, r: u5) !void {
        try k.w((if (f32v) @as(u32, 0x1E270000) else 0x9E670000) | u(r) << 5 | x);
    }

    // ---- Words ----

    pub fn w(k: *Compiler, word: u32) !void {
        try k.s.raw32(word);
    }

    /// `d = a op b` for 32 bits or 64 bits.
    fn alu(k: *Compiler, o: Alu, wide: bool, d: u5, a: u5, b: Src) !void {
        switch (b) {
            .r => |r| try k.w(sf(wide) | aluWord(o) | u(r) << 16 | u(a) << 5 | d),
            .imm => |v| switch (o) {
                .add => try k.w(sf(wide) | 0x11000000 | @as(u32, v) << 10 | u(a) << 5 | d),
                .sub => try k.w(sf(wide) | 0x51000000 | @as(u32, v) << 10 | u(a) << 5 | d),
                else => unreachable,
            },
        }
    }

    pub fn cmp(k: *Compiler, wide: bool, a: u5, b: Src) !void {
        switch (b) {
            .r => |r| try k.w(sf(wide) | 0x6B000000 | u(r) << 16 | u(a) << 5 | ZR),
            .imm => |v| try k.w(sf(wide) | 0x71000000 | @as(u32, v) << 10 | u(a) << 5 | ZR),
        }
    }

    fn tst(k: *Compiler, wide: bool, a: u5) !void {
        try k.w(sf(wide) | 0x6A000000 | u(a) << 16 | u(a) << 5 | ZR);
    }

    pub fn cset(k: *Compiler, d: u5, c: Cond) !void {
        // csinc wd, wzr, wzr, !c
        try k.w(0x1A800400 | u(ZR) << 16 | @as(u32, @backingInt(neg(c))) << 12 | u(ZR) << 5 | d);
    }

    fn csel(k: *Compiler, wide: bool, d: u5, a: u5, b: u5, c: Cond) !void {
        try k.w(sf(wide) | 0x1A800000 | u(b) << 16 | @as(u32, @backingInt(c)) << 12 | u(a) << 5 | d);
    }

    /// A load or a store with the register offset `[n, m]`.
    pub fn memR(k: *Compiler, base: u32, t: u5, n: u5, m: u5) !void {
        try k.w(base | 0x00206800 | u(m) << 16 | u(n) << 5 | t);
    }

    fn ldCtx(k: *Compiler, r: u5, o: usize) !void {
        try k.s.ldr(reg(r), reg(CTX), ci(o));
    }

    fn stCtx(k: *Compiler, r: u5, o: usize) !void {
        try k.s.str(reg(r), reg(CTX), ci(o));
    }

    /// `d = n + v`; a large `v` uses x16 or x17.
    pub fn addK(k: *Compiler, d: u5, n: u5, v: u64) !void {
        if (v < 4096) return k.alu(.add, true, d, n, .{ .imm = @intCast(v) });
        const t: u5 = if (d != n) d else if (d != X16) X16 else X17;
        try k.s.movImm(reg(t), @bitCast(v));
        try k.alu(.add, true, d, n, .{ .r = t });
    }

    // ---- The code around helpers and calls ----

    /// The state after a helper or a call: the frame and the memory.
    fn reload(k: *Compiler) !void {
        try k.ldCtx(FRAME, off.st_base);
        try k.alu(.add, true, FRAME, FRAME, .{ .r = FOFF });
        try k.ldCtx(MBASE, off.mem_base);
        try k.ldCtx(MLEN, off.mem_len);
    }

    fn saveUnits(k: *Compiler) !void {
        try k.ldCtx(X16, off.units);
        try k.s.str(reg(UNITS), reg(X16), 0);
    }

    fn loadUnits(k: *Compiler) !void {
        try k.ldCtx(UNITS, off.units);
        try k.s.ldr(reg(UNITS), reg(UNITS), 0);
    }

    /// Calls the helper `f` (ctx, frame offset, ins or h, h). The caller
    /// saves the locals.
    fn callHelperRaw(k: *Compiler, f: usize, ins: ?*const mod.Ins, h: u64) !void {
        const s = &k.s;
        try k.saveUnits();
        try k.movG(0, CTX);
        try k.movG(1, FOFF);
        if (ins) |p| try s.movImm(.x2, @bitCast(@as(u64, @intFromPtr(p)))) else try s.movImm(.x2, @intCast(h));
        try s.movImm(.x3, @intCast(h));
        try s.movImm(.x16, @bitCast(@as(u64, f)));
        try s.blr(.x16);
        try k.reload();
        try k.loadUnits();
    }

    /// A trap when x0 is not zero: x0 has the code. The stub 0 of the
    /// function jumps to `trap_x0`.
    fn checkX0(k: *Compiler) !void {
        try k.s.cbnz(.x0, try k.trap(0));
    }

    /// An instruction of `exec.simple` in the helper: the operands go to
    /// their slots first.
    pub fn helper(k: *Compiler, f: usize, ins: *const mod.Ins) !void {
        try k.rc.flushAll();
        try k.rc.saveLocals(false);
        try k.callHelperRaw(f, ins, k.rc.h);
        try k.rc.restoreLocals(false);
        try k.checkX0();
        k.rc.clearFrom(k.rc.h -| 3);
    }

    /// The label of the stub of trap `code` in this function.
    fn trap(k: *Compiler, code: usize) !Label {
        if (k.trap_used & (@as(u16, 1) << @intCast(code)) == 0) {
            k.trap_used |= @as(u16, 1) << @intCast(code);
            k.trap_labels[code] = try k.s.newLabel();
        }
        return k.trap_labels[code];
    }

    /// The trap stubs that the function used.
    fn trapStubs(k: *Compiler) !void {
        const s = &k.s;
        // No unit is left: each `tick` asks the store for more through
        // `more`, and goes on when it got some. With none, the count wraps
        // below zero again, and the trap makes it zero. The function saved
        // x30 at its start.
        for (k.ticks.items) |t| {
            s.bind(t.ask);
            try s.bl(k.more);
            try k.w(0xF1000400 | u(UNITS) << 5 | UNITS); // subs x24, x24, #1
            try s.bcond(.lo, (try k.trap(T.compute)));
            try s.b(t.back);
        }
        k.ticks.clearRetainingCapacity();
        for (k.trap_labels, 0..) |l, code| {
            if (k.trap_used & (@as(u16, 1) << @intCast(code)) == 0) continue;
            s.bind(l);
            // The count wrapped below zero: it is zero.
            if (code == T.compute) try k.movG(UNITS, ZR);
            if (code != 0) try s.movImm(.x0, @intCast(code));
            try s.b(k.trap_x0);
        }
        k.trap_used = 0;
        for (k.consts.items) |c| {
            s.bind(c.l);
            for (0..4) |i| try k.w(@truncate(c.v >> @intCast(32 * i)));
        }
        k.consts.clearRetainingCapacity();
    }

    fn label(k: *Compiler, pc: u32) Label {
        return k.targets[pc].?;
    }

    /// Moves `arity` slots from below `h` to `height`. All operands are in
    /// their slots.
    fn moveValues(k: *Compiler, h: u32, arity: u32, height: u32) !void {
        if (h - arity == height) return;
        var i: u32 = 0;
        while (i < arity) : (i += 1) {
            try k.ldG(X17, h - arity + i);
            try k.stG(height + i, X17);
        }
    }

    fn tick(k: *Compiler) !void {
        const ask = try k.s.newLabel();
        const back = try k.s.newLabel();
        try k.ticks.append(k.a, .{ .ask = ask, .back = back });
        try k.w(0xF1000400 | u(UNITS) << 5 | UNITS); // subs x24, x24, #1
        try k.s.bcond(.lo, ask);
        k.s.bind(back);
    }

    // ---- Functions ----

    fn function(k: *Compiler, idx: usize) !void {
        const s = &k.s;
        const f = &k.m.funcs[idx];
        k.f = f;
        s.bind(k.func_labels[idx]);
        k.targets = try k.a.alloc(?Label, f.code.len + 1);
        @memset(k.targets, null);
        for (f.code) |ins| switch (ins.op) {
            mod.op.br, mod.op.br_if, mod.op.jz, mod.op.jmp => k.targets[ins.a] = k.targets[ins.a] orelse try s.newLabel(),
            else => {},
        };
        for (f.targets) |t| k.targets[t.pc] = k.targets[t.pc] orelse try s.newLabel();
        try k.rc.begin(k.a, f);

        try s.stpPre(.x29, .x30, .sp, -16);
        try k.tick();
        // The depth and the native stack: one compare (see `compile`).
        try k.ldCtx(X16, off.rsp_limit);
        try k.w(0xEB2063FF | u(X16) << 16); // cmp sp, x16
        try s.bcond(.lo, (try k.trap(T.stack)));
        // Room on the value stack.
        const ok = try s.newLabel();
        try k.addK(X17, FRAME, 8 * @as(u64, f.max_height));
        try k.ldCtx(X16, off.st_end);
        try k.cmp(true, X17, .{ .r = X16 });
        try s.bcond(.ls, ok);
        try k.callHelperRaw(@intFromPtr(&rt.hGrow), null, f.max_height);
        try k.checkX0();
        s.bind(ok);
        // The declared locals in slots are zero.
        var i: u32 = f.nparams;
        while (i < f.nlocals) : (i += 1) {
            if (k.rc.lreg[i] == jc.no_reg) _ = try k.stImm(i, 0);
        }
        // The locals in registers.
        for (k.rc.lreg, 0..) |lr, l| {
            if (lr == jc.no_reg) continue;
            const r: u5 = @intCast(lr);
            if (l < f.nparams) {
                if (k.rc.lwide[l]) {
                    try k.ldV(r, @intCast(l));
                } else if (k.rc.lfloat[l]) try k.ldX(false, r, @intCast(l)) else try k.ldG(r, @intCast(l));
            } else {
                if (k.rc.lfloat[l]) try k.zeroX(r) else try k.movG(r, ZR);
            }
        }

        var dead = false;
        var pc: u32 = 0;
        while (pc < f.code.len) : (pc += 1) {
            if (k.targets[pc]) |l| {
                k.rc.h = f.heights[pc];
                k.rc.pin_g = 0;
                k.rc.pin_x = 0;
                if (!dead) try k.rc.flushAll();
                s.bind(l);
                dead = false;
                k.rc.atLabel(f.heights[pc]);
            } else if (dead) continue;
            k.rc.h = f.heights[pc];
            k.rc.pin_g = 0;
            k.rc.pin_x = 0;
            const r = try k.instruction(pc);
            pc += r.skip;
            dead = r.dead;
        }
        if (k.targets[f.code.len]) |l| s.bind(l);
        try k.trapStubs();
    }

    const Step = struct { skip: u32 = 0, dead: bool = false };

    /// The next instruction when it can fuse with the instruction at `pc`:
    /// not a branch target.
    fn next(k: *Compiler, pc: u32) ?*const mod.Ins {
        if (pc + 1 >= k.f.code.len or k.targets[pc + 1] != null) return null;
        return &k.f.code[pc + 1];
    }

    /// A conditional branch on `c` for `br_if` or `jz` (`ins`). The
    /// operands below `h` are in their slots; the flags stay.
    fn condBranch(k: *Compiler, ins: *const mod.Ins, c: Cond, h: u32) !void {
        const s = &k.s;
        if (ins.op == mod.op.jz) return s.bcond(neg(c), k.label(ins.a));
        const arity: u32 = @intCast(ins.b >> 32);
        const height: u32 = @truncate(ins.b);
        if (h - arity == height) return s.bcond(c, k.label(ins.a));
        const skip = try s.newLabel();
        try s.bcond(neg(c), skip);
        try k.moveValues(h, arity, height);
        try s.b(k.label(ins.a));
        s.bind(skip);
    }

    /// The operand `i` as the second operand of an add, a sub, or a
    /// compare: a constant of 12 bits, or a register.
    fn opnd12(k: *Compiler, i: u32, wide: bool) !Src {
        const e = k.rc.vs[i];
        if (e.k == .imm) {
            const v = if (wide) e.v else e.v & 0xffff_ffff;
            if (v < 4096) return .{ .imm = @intCast(v) };
        }
        return .{ .r = try k.rc.toG(i) };
    }

    fn instruction(k: *Compiler, pc: u32) !Step {
        const ins = &k.f.code[pc];
        const s = &k.s;
        const h = k.rc.h;
        switch (ins.op) {
            0x00 => {
                try s.b((try k.trap(T.unreachable_)));
                return .{ .dead = true };
            },
            mod.op.tick => try k.tick(),
            mod.op.br => {
                try k.rc.flushAll();
                try k.moveValues(h, @intCast(ins.b >> 32), @as(u32, @truncate(ins.b)));
                try s.b(k.label(ins.a));
                return .{ .dead = true };
            },
            mod.op.br_if, mod.op.jz => {
                const r = try k.rc.toG(h - 1);
                k.rc.h = h - 1;
                try k.rc.flushAll();
                if (ins.op == mod.op.jz) {
                    try s.cbzW(reg(r), k.label(ins.a));
                } else {
                    const arity: u32 = @intCast(ins.b >> 32);
                    const height: u32 = @truncate(ins.b);
                    if (h - 1 - arity == height) {
                        try s.cbnzW(reg(r), k.label(ins.a));
                    } else {
                        const skip = try s.newLabel();
                        try s.cbzW(reg(r), skip);
                        try k.moveValues(h - 1, arity, height);
                        try s.b(k.label(ins.a));
                        s.bind(skip);
                    }
                }
            },
            mod.op.jmp => {
                try k.rc.flushAll();
                try s.b(k.label(ins.a));
                return .{ .dead = true };
            },
            mod.op.br_table => {
                const r = try k.rc.toG(h - 1);
                k.rc.h = h - 1;
                try k.rc.flushAll();
                const n: u32 = @intCast(ins.b);
                const cases = try k.a.alloc(Label, n);
                const table = try s.newLabel();
                // The index, with the last case for each index past it.
                try s.movImm(.x17, @intCast(n - 1));
                try k.cmp(false, r, .{ .r = X17 });
                try k.csel(false, X16, X17, r, .hi);
                try s.adr(.x17, table);
                try k.w(0x8B000000 | u(X16) << 16 | 2 << 10 | u(X17) << 5 | X17); // add x17, x17, x16, lsl 2
                try s.br(.x17);
                s.bind(table);
                for (cases, 0..) |*l, j| {
                    const t = k.f.targets[ins.a + j];
                    // A case that moves no values jumps to its target.
                    l.* = if (h - 1 - t.arity == t.height) k.label(t.pc) else try s.newLabel();
                    try s.b(l.*);
                }
                for (cases, 0..) |l, j| {
                    const t = k.f.targets[ins.a + j];
                    if (h - 1 - t.arity == t.height) continue;
                    s.bind(l);
                    try k.moveValues(h - 1, t.arity, t.height);
                    try s.b(k.label(t.pc));
                }
                return .{ .dead = true };
            },
            mod.op.ret => {
                const n: u32 = k.f.nresults;
                // Two results or more can read a local that an earlier
                // result writes: they go to their slots first.
                if (n > 1) try k.rc.flushAll();
                var i: u32 = 0;
                while (i < n) : (i += 1) {
                    const from = h - n + i;
                    if (from == i) {
                        try k.rc.flushAt(i);
                        continue;
                    }
                    const e = k.rc.vs[from];
                    switch (e.k) {
                        .slot => {
                            try k.ldG(X17, from);
                            try k.stG(i, X17);
                        },
                        else => {
                            // Through the slot of the result.
                            k.rc.vs[i] = e;
                            const saved_h = k.rc.h;
                            k.rc.h = @max(k.rc.h, i + 1);
                            try k.rc.flushAt(i);
                            k.rc.h = saved_h;
                        },
                    }
                }
                try s.ldpPost(.x29, .x30, .sp, 16);
                try s.ret();
                return .{ .dead = true };
            },
            0x10 => {
                if (ins.a < k.m.import_funcs) {
                    try k.helper(@intFromPtr(&rt.hCall), ins);
                    const t = k.m.funcType(ins.a);
                    k.rc.clearRange(h - mod.slots(t.params), mod.slots(t.results));
                    return .{};
                }
                const callee = &k.m.funcs[ins.a - k.m.import_funcs];
                try k.rc.flushAll();
                try k.rc.saveLocals(true);
                try k.directCall(h - callee.nparams, null, k.func_labels[ins.a - k.m.import_funcs]);
                try k.rc.restoreLocals(true);
                k.rc.clearRange(h - callee.nparams, callee.nresults);
            },
            0x11 => {
                const np: u32 = mod.slots(k.m.types[ins.a].params);
                try k.rc.flushAll();
                try k.rc.saveLocals(true);
                const done = try s.newLabel();
                const direct = try s.newLabel();
                const slow = try s.newLabel();
                var site: ?u32 = null;
                if (ins.b == 0 and k.n_ic < 1 << 26) {
                    // The inline cache: the reference of the element is
                    // the key, and the code of the function the value.
                    site = k.n_ic;
                    k.n_ic += 1;
                    try s.load(.w, .{ .r = .x16 }, reg(FRAME), 8 * @as(i64, h - 1));
                    try k.ldCtx(X17, off.tab_len);
                    try k.cmp(true, X16, .{ .r = X17 });
                    try s.bcond(.hs, slow);
                    try k.ldCtx(X17, off.tab_ptr);
                    try k.w(0xF8607800 | u(X16) << 16 | u(X17) << 5 | X16); // ldr x16, [x17, x16, lsl 3]
                    try k.ldCtx(X17, off.ic);
                    try k.addK(X17, X17, 16 * @as(u64, site.?));
                    try s.ldr(.x8, .x17, 0);
                    try k.cmp(true, X16, .{ .r = X8 });
                    try s.bcond(.ne, slow);
                    try s.ldr(.x8, .x17, 8);
                    try s.b(direct);
                }
                s.bind(slow);
                if (site) |v| {
                    try s.movImm(.x16, v);
                    try k.stCtx(X16, off.ic_site);
                }
                try k.callHelperRaw(@intFromPtr(&rt.hIndirect), ins, h);
                const small = try s.newLabel();
                try k.cmp(true, 0, .{ .imm = 64 });
                try s.bcond(.lo, small);
                try k.movG(X8, 0);
                try s.b(direct);
                s.bind(small);
                try k.checkX0();
                try s.b(done);
                s.bind(direct);
                try k.directCall(h - 1 - np, X8, null);
                s.bind(done);
                try k.rc.restoreLocals(true);
                k.rc.clearRange(h - 1 - np, mod.slots(k.m.types[ins.a].results));
            },
            0x1a => {},
            0x1b => if (ins.a == 2) try simd.select(k, h) else {
                // select: the bits of the first value when the i32 is not zero.
                const c = try k.rc.toG(h - 1);
                const b = try k.rc.toG(h - 2);
                const a = try k.rc.toG(h - 3);
                const d = try k.rc.allocG();
                try k.tst(false, c);
                try k.csel(true, d, a, b, .ne);
                k.rc.vs[h - 3] = .{ .k = .gpr, .r = d };
            },
            0x20 => if (ins.b == 2) try k.rc.getV(h, ins.a) else {
                k.rc.vs[h] = .{ .k = .local, .v = ins.a };
            },
            0x21, 0x22 => if (ins.b == 2) try k.rc.setLocalV(ins.a, h - 2) else try k.setLocal(ins.a, h - 1, ins.op == 0x22),
            0x23, 0x24 => if (ins.b == 2) try k.helper(@intFromPtr(&rt.hSimple), ins) else {
                const val: i64 = @offsetOf(exec.Global, "val");
                if (ins.op == 0x23) {
                    const d = try k.rc.allocG();
                    try k.ldCtx(X16, off.globals);
                    try s.ldr(.x16, .x16, 8 * @as(i64, ins.a));
                    try s.ldr(reg(d), .x16, val);
                    k.rc.vs[h] = .{ .k = .gpr, .r = d };
                } else {
                    const v = try k.rc.toG(h - 1);
                    try k.ldCtx(X16, off.globals);
                    try s.ldr(.x16, .x16, 8 * @as(i64, ins.a));
                    try s.str(reg(v), .x16, val);
                }
            },
            0x28...0x35 => try k.memLoad(ins, h),
            0x36...0x3e => try k.memStore(ins, h),
            0x41, 0x42, 0x43, 0x44 => k.rc.vs[h] = .{ .k = .imm, .v = ins.b },
            0x45, 0x50 => {
                const wide = ins.op == 0x50;
                const r = try k.rc.toG(h - 1);
                if (k.next(pc)) |nx| if (nx.op == mod.op.br_if or nx.op == mod.op.jz) {
                    k.rc.h = h - 1;
                    try k.rc.flushAll();
                    try k.cmp(wide, r, .{ .imm = 0 });
                    try k.condBranch(nx, .eq, h - 1);
                    return .{ .skip = 1 };
                };
                const d = try k.rc.allocG();
                try k.cmp(wide, r, .{ .imm = 0 });
                try k.cset(d, .eq);
                k.rc.vs[h - 1] = .{ .k = .gpr, .r = d };
            },
            0x46...0x4f, 0x51...0x5a => {
                const wide = ins.op >= 0x51;
                const i = ins.op - @as(u16, if (wide) 0x51 else 0x46);
                // eq, ne, lt_s, lt_u, gt_s, gt_u, le_s, le_u, ge_s, ge_u.
                const conds = [_]Cond{ .eq, .ne, .lt, .lo, .gt, .hi, .le, .ls, .ge, .hs };
                const a = try k.rc.toG(h - 2);
                const b = try k.opnd12(h - 1, wide);
                if (k.next(pc)) |nx| if (nx.op == mod.op.br_if or nx.op == mod.op.jz) {
                    k.rc.h = h - 2;
                    try k.rc.flushAll();
                    try k.cmp(wide, a, b);
                    try k.condBranch(nx, conds[i], h - 2);
                    return .{ .skip = 1 };
                };
                if (k.next(pc)) |nx| if (nx.op == 0x1b and nx.a != 2 and h >= k.rc.nl + 4) {
                    // select on the compare: a csel, with no boolean.
                    const second = try k.rc.toG(h - 3);
                    const first = try k.rc.toG(h - 4);
                    const d = try k.rc.allocG();
                    try k.cmp(wide, a, b);
                    try k.csel(true, d, first, second, conds[i]);
                    k.rc.vs[h - 4] = .{ .k = .gpr, .r = d };
                    return .{ .skip = 1 };
                };
                const d = try k.rc.allocG();
                try k.cmp(wide, a, b);
                try k.cset(d, conds[i]);
                k.rc.vs[h - 2] = .{ .k = .gpr, .r = d };
            },
            // Float compares: an unordered result clears each of these
            // conditions.
            0x5b...0x60, 0x61...0x66 => {
                const f32v = ins.op <= 0x60;
                const i = ins.op - @as(u16, if (f32v) 0x5b else 0x61);
                // eq, ne, lt, gt, le, ge.
                const conds = [_]Cond{ .eq, .ne, .mi, .gt, .ls, .ge };
                const x = try k.rc.toX(h - 2, f32v);
                const y = try k.rc.toX(h - 1, f32v);
                const fcmp: u32 = 0x1E202000 | ft(f32v) | u(y) << 16 | u(x) << 5;
                if (k.next(pc)) |nx| if (nx.op == mod.op.br_if or nx.op == mod.op.jz) {
                    k.rc.h = h - 2;
                    try k.rc.flushAll();
                    try k.w(fcmp);
                    try k.condBranch(nx, conds[i], h - 2);
                    return .{ .skip = 1 };
                };
                const d = try k.rc.allocG();
                try k.w(fcmp);
                try k.cset(d, conds[i]);
                k.rc.vs[h - 2] = .{ .k = .gpr, .r = d };
            },
            0x6a, 0x6b, 0x71, 0x72, 0x73, 0x7c, 0x7d, 0x83, 0x84, 0x85 => {
                const wide = ins.op >= 0x7c;
                const o: Alu = switch (ins.op) {
                    0x6a, 0x7c => .add,
                    0x6b, 0x7d => .sub,
                    0x71, 0x83 => .@"and",
                    0x72, 0x84 => .orr,
                    else => .eor,
                };
                return .{ .skip = try k.binop(o, wide, h, pc) };
            },
            0x6c, 0x7e => {
                const wide = ins.op == 0x7e;
                const a = try k.rc.toG(h - 2);
                const b = try k.rc.toG(h - 1);
                const d = try k.rc.allocG();
                try k.w(sf(wide) | 0x1B000000 | u(b) << 16 | u(ZR) << 10 | u(a) << 5 | d); // madd d, a, b, zr
                k.rc.vs[h - 2] = .{ .k = .gpr, .r = d };
            },
            0x6d, 0x6e, 0x6f, 0x70, 0x7f, 0x80, 0x81, 0x82 => try k.divRem(ins.op, h),
            0x74, 0x75, 0x76, 0x77, 0x78, 0x86, 0x87, 0x88, 0x89, 0x8a => try k.shift(ins.op, h),
            // clz, ctz
            0x67, 0x68, 0x79, 0x7a => {
                const wide = ins.op >= 0x79;
                const a = try k.rc.toG(h - 1);
                const d = try k.rc.allocG();
                if (ins.op == 0x67 or ins.op == 0x79) {
                    try k.w(sf(wide) | 0x5AC01000 | u(a) << 5 | d);
                } else {
                    try k.w(sf(wide) | 0x5AC00000 | u(a) << 5 | d); // rbit
                    try k.w(sf(wide) | 0x5AC01000 | u(d) << 5 | d);
                }
                k.rc.vs[h - 1] = .{ .k = .gpr, .r = d };
            },
            // i32.wrap_i64
            0xa7 => {
                const e = k.rc.vs[h - 1];
                if (e.k == .imm) {
                    k.rc.vs[h - 1].v = e.v & 0xffff_ffff;
                } else {
                    const a = try k.rc.toG(h - 1);
                    const d = try k.rc.allocG();
                    try k.w(0x2A000000 | u(a) << 16 | u(ZR) << 5 | d); // mov wd, wa
                    k.rc.vs[h - 1] = .{ .k = .gpr, .r = d };
                }
            },
            // i64.extend_i32_s, i64.extend32_s: sxtw
            0xac, 0xc4 => {
                const a = try k.rc.toG(h - 1);
                const d = try k.rc.allocG();
                try k.w(0x93407C00 | u(a) << 5 | d);
                k.rc.vs[h - 1] = .{ .k = .gpr, .r = d };
            },
            // i64.extend_i32_u: the i32 is zero-extended already. The
            // reinterpret instructions keep the bits.
            0xad, 0xbc, 0xbd, 0xbe, 0xbf => {},
            // extend8_s and extend16_s: sbfm
            0xc0, 0xc1, 0xc2, 0xc3 => {
                const wide = ins.op >= 0xc2;
                const imms: u32 = if (ins.op == 0xc0 or ins.op == 0xc2) 7 else 15;
                const a = try k.rc.toG(h - 1);
                const d = try k.rc.allocG();
                try k.w(sf(wide) | 0x13000000 | (if (wide) @as(u32, 1 << 22) else 0) | imms << 10 | u(a) << 5 | d);
                k.rc.vs[h - 1] = .{ .k = .gpr, .r = d };
            },
            // f32 and f64 arithmetic.
            0x92, 0x93, 0x94, 0x95, 0xa0, 0xa1, 0xa2, 0xa3 => {
                const f32v = ins.op <= 0x95;
                const o: u32 = switch (ins.op) {
                    0x92, 0xa0 => 0x1E202800,
                    0x93, 0xa1 => 0x1E203800,
                    0x94, 0xa2 => 0x1E200800,
                    else => 0x1E201800,
                };
                const a = try k.rc.toX(h - 2, f32v);
                const b = try k.rc.toX(h - 1, f32v);
                const d = try k.rc.allocX();
                try k.w(o | ft(f32v) | u(b) << 16 | u(a) << 5 | d);
                k.rc.vs[h - 2] = .{ .k = .xmm, .r = d, .f32 = f32v };
            },
            // abs, neg, ceil, floor, trunc, nearest, sqrt
            0x8b...0x91, 0x99...0x9f => {
                const f32v = ins.op <= 0x91;
                const o: u32 = switch (ins.op - @as(u16, if (f32v) 0x8b else 0x99)) {
                    0 => 0x1E20C000, // fabs
                    1 => 0x1E214000, // fneg
                    2 => 0x1E24C000, // frintp
                    3 => 0x1E254000, // frintm
                    4 => 0x1E25C000, // frintz
                    5 => 0x1E244000, // frintn
                    else => 0x1E21C000, // fsqrt
                };
                const a = try k.rc.toX(h - 1, f32v);
                const d = try k.rc.allocX();
                try k.w(o | ft(f32v) | u(a) << 5 | d);
                k.rc.vs[h - 1] = .{ .k = .xmm, .r = d, .f32 = f32v };
            },
            // f32.convert_i32_s/u and _i64_s/u, and the same for f64.
            0xb2...0xb5, 0xb7...0xba => {
                const f32v = ins.op <= 0xb5;
                const i = ins.op - @as(u16, if (f32v) 0xb2 else 0xb7);
                const a = try k.rc.toG(h - 1);
                const d = try k.rc.allocX();
                const base: u32 = if (i % 2 == 1) 0x1E230000 else 0x1E220000;
                try k.w(sf(i >= 2) | base | ft(f32v) | u(a) << 5 | d);
                k.rc.vs[h - 1] = .{ .k = .xmm, .r = d, .f32 = f32v };
            },
            // f32.demote_f64, f64.promote_f32
            0xb6, 0xbb => {
                const to32 = ins.op == 0xb6;
                const a = try k.rc.toX(h - 1, !to32);
                const d = try k.rc.allocX();
                try k.w((if (to32) @as(u32, 0x1E624000) else 0x1E22C000) | u(a) << 5 | d);
                k.rc.vs[h - 1] = .{ .k = .xmm, .r = d, .f32 = to32 };
            },
            // The saturating truncations: fcvtzs and fcvtzu saturate, and
            // give 0 for NaN, as wasm.
            mod.op.fc => if (ins.a <= 7) {
                const i = ins.a;
                const f32v = i % 4 < 2;
                const x = try k.rc.toX(h - 1, f32v);
                const d = try k.rc.allocG();
                const base: u32 = if (i % 2 == 1) 0x1E390000 else 0x1E380000;
                try k.w(sf(i >= 4) | base | ft(f32v) | u(x) << 5 | d);
                k.rc.vs[h - 1] = .{ .k = .gpr, .r = d };
            } else try k.helper(@intFromPtr(&rt.hSimple), ins),
            mod.op.fd...mod.op.fd + 0x113 => if (!try simd.instruction(k, ins, h)) try k.helper(@intFromPtr(&rt.hSimple), ins),
            else => try k.helper(@intFromPtr(&rt.hSimple), ins),
        }
        return .{};
    }

    /// Gives 1 when it did the `local.set` or `local.tee` after it too.
    fn binop(k: *Compiler, o: Alu, wide: bool, h: u32, pc: u32) !u32 {
        const a = try k.rc.toG(h - 2);
        const b: Src = if (o == .add or o == .sub) try k.opnd12(h - 1, wide) else .{ .r = try k.rc.toG(h - 1) };
        // A result that goes to a local in a register is made there.
        if (k.next(pc)) |nx| if ((nx.op == 0x21 or nx.op == 0x22) and k.rc.intReg(nx.a) != null) {
            const l = nx.a;
            var j = k.rc.nl;
            while (j < h - 2) : (j += 1) {
                if (k.rc.vs[j].k == .local and k.rc.vs[j].v == l) try k.rc.flushAt(j);
            }
            const lr = k.rc.intReg(l).?;
            try k.alu(o, wide, lr, a, b);
            k.rc.chk[lr] = 0;
            k.rc.vs[h - 2] = if (nx.op == 0x22) .{ .k = .local, .v = l } else .{};
            return 1;
        };
        const d = try k.rc.allocG();
        try k.alu(o, wide, d, a, b);
        k.rc.vs[h - 2] = .{ .k = .gpr, .r = d };
        return 0;
    }

    fn shift(k: *Compiler, o: u16, h: u32) !void {
        const wide = o >= 0x86;
        // shl, shr_s, shr_u, rotl, rotr
        const i = o - @as(u16, if (wide) 0x86 else 0x74);
        const bits: u32 = if (wide) 64 else 32;
        const n: u32 = if (wide) 1 << 22 else 0;
        const e = k.rc.vs[h - 1];
        const a = try k.rc.toG(h - 2);
        if (e.k == .imm) {
            const amt: u32 = @intCast(e.v & (bits - 1));
            const d = try k.rc.allocG();
            switch (i) {
                // lsl: ubfm d, a, #(-amt mod bits), #(bits - 1 - amt)
                0 => try k.w(sf(wide) | 0x53000000 | n | ((bits - amt) & (bits - 1)) << 16 | (bits - 1 - amt) << 10 | u(a) << 5 | d),
                // asr: sbfm d, a, #amt, #(bits - 1)
                1 => try k.w(sf(wide) | 0x13000000 | n | amt << 16 | (bits - 1) << 10 | u(a) << 5 | d),
                // lsr: ubfm d, a, #amt, #(bits - 1)
                2 => try k.w(sf(wide) | 0x53000000 | n | amt << 16 | (bits - 1) << 10 | u(a) << 5 | d),
                // rotl and rotr: extr d, a, a, #amt
                else => {
                    const r = if (i == 3) (bits - amt) & (bits - 1) else amt;
                    try k.w(sf(wide) | 0x13800000 | n | u(a) << 16 | r << 10 | u(a) << 5 | d);
                },
            }
            k.rc.vs[h - 2] = .{ .k = .gpr, .r = d };
            return;
        }
        var c = try k.rc.toG(h - 1);
        const d = try k.rc.allocG();
        // The count is modulo the width; rotl is a rotate right by the
        // negated count.
        if (i == 3) {
            try k.alu(.sub, wide, d, ZR, .{ .r = c });
            c = d;
        }
        const op: u32 = switch (i) {
            0 => 0x1AC02000,
            1 => 0x1AC02800,
            2 => 0x1AC02400,
            else => 0x1AC02C00,
        };
        try k.w(sf(wide) | op | u(c) << 16 | u(a) << 5 | d);
        k.rc.vs[h - 2] = .{ .k = .gpr, .r = d };
    }

    /// The division and the remainder, with the traps of the interpreter:
    /// a zero divisor, and the overflow of the signed division.
    fn divRem(k: *Compiler, o: u16, h: u32) !void {
        const s = &k.s;
        const wide = o >= 0x7f;
        const i = o - @as(u16, if (wide) 0x7f else 0x6d);
        const signed = i == 0 or i == 2;
        const rem = i >= 2;
        const a = try k.rc.toG(h - 2);
        const dv = try k.rc.toG(h - 1);
        const d = try k.rc.allocG();
        if (wide) try s.cbz(reg(dv), (try k.trap(2))) else try s.cbzW(reg(dv), (try k.trap(2)));
        if (signed and !rem) {
            // MIN / -1 overflows.
            const go = try s.newLabel();
            try k.w(sf(wide) | 0x31000400 | u(dv) << 5 | ZR); // cmn dv, #1
            try s.bcond(.ne, go);
            try s.movImm(.x16, if (wide) std.math.minInt(i64) else 0x8000_0000);
            try k.cmp(wide, a, .{ .r = X16 });
            try s.bcond(.eq, (try k.trap(3)));
            s.bind(go);
        }
        const div: u32 = if (signed) 0x1AC00C00 else 0x1AC00800;
        if (rem) {
            // MIN rem -1 is 0: sdiv gives MIN, and the msub wraps.
            try k.w(sf(wide) | div | u(dv) << 16 | u(a) << 5 | X16);
            try k.w(sf(wide) | 0x1B008000 | u(dv) << 16 | u(a) << 10 | u(X16) << 5 | d); // msub d, x16, dv, a
        } else {
            try k.w(sf(wide) | div | u(dv) << 16 | u(a) << 5 | d);
        }
        k.rc.vs[h - 2] = .{ .k = .gpr, .r = d };
    }

    fn setLocal(k: *Compiler, l: u32, i: u32, tee: bool) !void {
        const e = k.rc.vs[i];
        if (e.k == .local and e.v == l) return;
        // The operands that read the old value keep it.
        var j = k.rc.nl;
        while (j < i) : (j += 1) {
            if (k.rc.vs[j].k == .local and k.rc.vs[j].v == l) try k.rc.flushAt(j);
        }
        const lr = k.rc.lreg[l];
        if (lr == jc.no_reg) {
            switch (e.k) {
                .imm => if (!try k.stImm(l, e.v)) {
                    const r = try k.rc.toG(i);
                    try k.stG(l, r);
                },
                .xmm => try k.stX(e.f32, l, e.r),
                else => {
                    const r = try k.rc.toG(i);
                    try k.stG(l, r);
                },
            }
        } else if (k.rc.lfloat[l]) {
            const x: u5 = @intCast(lr);
            const f32v = k.rc.lf32[l];
            switch (e.k) {
                .slot => try k.ldX(f32v, x, i),
                .xmm => try k.movX(x, e.r),
                else => {
                    const r = try k.rc.toG(i);
                    try k.gToX(f32v, x, r);
                },
            }
        } else {
            try k.rc.valueTo(@intCast(lr), i);
            k.rc.chk[lr] = 0;
        }
        if (tee) k.rc.vs[i] = .{ .k = .local, .v = l };
    }

    /// The bounds check of an access of `n` bytes at the address in
    /// operand `at`. Gives the register of the offset from the base of
    /// memory (x17 or a register with the address), or null when the
    /// offset is too large. Nothing may use x16 or x17 between this and
    /// the access.
    pub fn address(k: *Compiler, ins: *const mod.Ins, at: u32, n: u32) !?u5 {
        const s = &k.s;
        const end = ins.b + n;
        if (end > 0x7fff_ffff) return null;
        // On a memory with guard pages, an access past the size faults
        // and `guard.zig` makes the fault a trap. A store of more than
        // one byte keeps its check: arm64 can write the bytes before the
        // end of the memory when the rest of the store faults.
        const store = (ins.op >= 0x36 and ins.op <= 0x3e) or ins.op == mod.op.fd + 11 or (ins.op >= mod.op.fd + 88 and ins.op <= mod.op.fd + 91);
        const check = !k.guarded or (store and n > 1);
        const e = k.rc.vs[at];
        if (e.k == .imm) {
            const last = e.v + end;
            if (last <= 0x7fff_ffff) {
                if (check and last > k.rc.chk_imm) {
                    try s.movImm(.x16, @intCast(last));
                    try k.cmp(true, MLEN, .{ .r = X16 });
                    try s.bcond(.lo, (try k.trap(T.oob)));
                    k.rc.chk_imm = last;
                }
                try s.movImm(.x17, @intCast(e.v + ins.b));
                return X17;
            }
        }
        const ar = try k.rc.toG(at);
        const lr = if (e.k == .local) k.rc.intReg(@intCast(e.v)) else null;
        if (check and (lr == null or k.rc.chk[ar] < end)) {
            try k.addK(X16, ar, end);
            try k.cmp(true, X16, .{ .r = MLEN });
            try s.bcond(.hi, (try k.trap(T.oob)));
            if (lr != null) k.rc.chk[ar] = @intCast(end);
        }
        if (ins.b == 0) return ar;
        try k.addK(X17, ar, ins.b);
        return X17;
    }

    fn memLoad(k: *Compiler, ins: *const mod.Ins, h: u32) !void {
        const n: u32 = switch (ins.op) {
            0x28, 0x2a, 0x34, 0x35 => 4,
            0x29, 0x2b => 8,
            0x2c, 0x2d, 0x30, 0x31 => 1,
            else => 2,
        };
        if (ins.op == 0x2a or ins.op == 0x2b) {
            const x = try k.rc.allocX();
            const ix = try k.address(ins, h - 1, n) orelse return k.helper(@intFromPtr(&rt.hSimple), ins);
            try k.memR(if (ins.op == 0x2a) 0xBC400000 else 0xFC400000, x, MBASE, ix);
            k.rc.vs[h - 1] = .{ .k = .xmm, .r = x, .f32 = ins.op == 0x2a };
            return;
        }
        const d = try k.rc.allocG();
        const ix = try k.address(ins, h - 1, n) orelse return k.helper(@intFromPtr(&rt.hSimple), ins);
        // The i32 forms zero the high half, as the interpreter.
        const op: u32 = switch (ins.op) {
            0x28, 0x35 => 0xB8400000, // ldr w
            0x29 => 0xF8400000, // ldr x
            0x2c => 0x38C00000, // ldrsb w
            0x2d, 0x31 => 0x38400000, // ldrb
            0x2e => 0x78C00000, // ldrsh w
            0x2f, 0x33 => 0x78400000, // ldrh
            0x30 => 0x38800000, // ldrsb x
            0x32 => 0x78800000, // ldrsh x
            0x34 => 0xB8800000, // ldrsw
            else => unreachable,
        };
        try k.memR(op, d, MBASE, ix);
        k.rc.vs[h - 1] = .{ .k = .gpr, .r = d };
    }

    fn memStore(k: *Compiler, ins: *const mod.Ins, h: u32) !void {
        const n: u32 = switch (ins.op) {
            0x36, 0x38, 0x3e => 4,
            0x37, 0x39 => 8,
            0x3a, 0x3c => 1,
            else => 2,
        };
        const e = k.rc.vs[h - 1];
        // The value first, so that the address keeps its register.
        var x: ?u5 = null;
        var v: u5 = ZR;
        const lfl = e.k == .local and k.rc.lreg[@intCast(e.v)] != jc.no_reg and k.rc.lfloat[@intCast(e.v)] and (n == 8) == !k.rc.lf32[@intCast(e.v)];
        if ((e.k == .xmm or lfl) and n >= 4) {
            x = try k.rc.toX(h - 1, n == 4);
        } else if (!(e.k == .imm and e.v == 0)) {
            v = try k.rc.toG(h - 1);
        }
        const ix = try k.address(ins, h - 2, n) orelse return k.helper(@intFromPtr(&rt.hSimple), ins);
        if (x) |r| return k.memR(if (n == 8) 0xFC000000 else 0xBC000000, r, MBASE, ix);
        const op: u32 = switch (n) {
            8 => 0xF8000000,
            4 => 0xB8000000,
            2 => 0x78000000,
            else => 0x38000000,
        };
        try k.memR(op, v, MBASE, ix);
    }

    /// A call with the arguments from slot `base`: to a label, or to the
    /// address in a register.
    fn directCall(k: *Compiler, base: u32, r: ?u5, l: ?Label) !void {
        const s = &k.s;
        try s.stpPre(reg(FOFF), .zr, .sp, -16);
        try k.addK(FOFF, FOFF, 8 * @as(u64, base));
        try k.addK(FRAME, FRAME, 8 * @as(u64, base));
        if (r) |x| try s.blr(reg(x)) else try s.bl(l.?);
        try s.ldpPost(reg(FOFF), .x16, .sp, 16);
        try k.reload();
    }

    fn stubs(k: *Compiler) !void {
        const s = &k.s;
        // A tick is in the middle of the code of a function, so this code
        // keeps each register that a call can change: x0 to x17, x30, and
        // all 128 bits of v0 to v31, in 672 bytes of the stack. A platform
        // keeps at most the low half of v8 to v15.
        s.bind(k.more);
        try k.w(0xD10003FF | 672 << 10); // sub sp, sp, #672
        for (0..9) |i| try k.w(0xA9000000 | @as(u32, @intCast(2 * i)) << 15 | @as(u32, @intCast(2 * i + 1)) << 10 | 31 << 5 | @as(u32, @intCast(2 * i))); // stp
        try k.w(0xF9000000 | 18 << 10 | 31 << 5 | 30); // str x30, [sp, #144]
        for (0..32) |i| try k.w(0x3D800000 | @as(u32, @intCast(10 + i)) << 10 | 31 << 5 | @as(u32, @intCast(i))); // str q, [sp, #160 + 16 i]
        try k.movG(0, CTX);
        try s.movImm(.x16, @bitCast(@as(u64, @intFromPtr(&rt.hMore))));
        try s.blr(.x16);
        try k.movG(UNITS, 0);
        for (0..9) |i| try k.w(0xA9400000 | @as(u32, @intCast(2 * i)) << 15 | @as(u32, @intCast(2 * i + 1)) << 10 | 31 << 5 | @as(u32, @intCast(2 * i))); // ldp
        try k.w(0xF9400000 | 18 << 10 | 31 << 5 | 30); // ldr x30, [sp, #144]
        for (0..32) |i| try k.w(0x3DC00000 | @as(u32, @intCast(10 + i)) << 10 | 31 << 5 | @as(u32, @intCast(i))); // ldr q
        try k.w(0x910003FF | 672 << 10); // add sp, sp, #672
        try s.ret();
        s.bind(k.trap_x0);
        try k.saveUnits();
        try k.ldCtx(X16, off.saved_rsp);
        try k.w(0x91000000 | u(X16) << 5 | 31); // mov sp, x16
        try s.b(k.exit);
    }
};

/// The machine code of the last compile, for `wasm-bench -dump`.
pub var last_code: []const u8 = &.{};

/// Compiles all functions of `m`. Gives null when the region is full.
pub fn compile(gpa: std.mem.Allocator, m: *const mod.Module) !?*Code {
    // The interpreter runs a module with tail calls.
    if (m.features.tail_call or m.features.multi_memory or m.features.memory64 or m.features.typed_refs or m.features.gc or m.features.threads or m.features.stack_switching) return null;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var total: usize = 0;
    for (m.funcs) |f| total += f.code.len;
    // The code goes straight into the region when it can: about 16 bytes
    // for each instruction, and the buffer and a copy after a module that
    // needs more.
    const region = rt.region();
    if (region.beginWrite(24 * total + 65536)) |out| {
        if (assemble(a, m, Asm.initFixed(a, out), total)) |k| {
            const placed = region.endWrite(k.s.bytes().len) orelse return null;
            return finish(gpa, m, &k, placed);
        } else |e| {
            _ = region.endWrite(0);
            if (e != error.OutOfMemory) return e;
            _ = arena.reset(.retain_capacity);
        }
    }
    const k = try assemble(a, m, Asm.init(a), total);
    const placed = region.append(k.s.bytes()) orelse return null;
    return finish(gpa, m, &k, placed);
}

fn finish(gpa: std.mem.Allocator, m: *const mod.Module, k: *const Compiler, placed: []const u8) !?*Code {
    last_code = placed;
    const base = @intFromPtr(placed.ptr);
    const code = try gpa.create(Code);
    errdefer gpa.destroy(code);
    code.funcs = try gpa.alloc(usize, m.funcs.len);
    for (code.funcs, k.func_labels) |*f, l| f.* = base + k.s.labelPos(l);
    code.entry = @ptrFromInt(base);
    code.n_ic = k.n_ic;
    code.guarded = k.guarded;
    code.trap_pc = base + k.s.labelPos(k.trap_x0);
    return code;
}

/// The machine code of all functions of `m` in `s0`.
fn assemble(a: std.mem.Allocator, m: *const mod.Module, s0: Asm, total: usize) !Compiler {
    var k: Compiler = .{ .s = s0, .m = m, .func_labels = try a.alloc(Label, m.funcs.len), .a = a, .guarded = guard.active() };
    for (k.func_labels) |*l| l.* = try k.s.newLabel();
    k.trap_x0 = try k.s.newLabel();
    k.more = try k.s.newLabel();
    k.exit = try k.s.newLabel();
    const s = &k.s;
    try s.reserveFor(total / 8 + 64, total / 4 + 64);
    // The entry: entry(ctx, code), with the registers of the callee saved.
    try s.stpPre(.x29, .x30, .sp, -16);
    try s.stpPre(.x19, .x20, .sp, -16);
    try s.stpPre(.x21, .x22, .sp, -16);
    try s.stpPre(.x23, .x24, .sp, -16);
    try s.stpPre(.x25, .x26, .sp, -16);
    try s.stpPre(.x27, .x28, .sp, -16);
    try k.w(0xD10103FF); // sub sp, sp, #64
    var d: u32 = 8;
    while (d < 16) : (d += 2) try k.w(0x6D000000 | (d - 8) << 15 | (d + 1) << 10 | 31 << 5 | d); // stp d, d+1, [sp, #8 (d - 8)]
    try k.movG(CTX, 0);
    try k.w(0x910003F0); // mov x16, sp
    try k.stCtx(X16, off.saved_rsp);
    // The limit of the stack pointer: frame n (from 0) of this run has
    // sp = saved - 16 - 32 n, and the interpreter traps when n is above
    // max_depth, so the limit is saved - 16 - 32 max_depth, or the limit
    // of the native stack when it is higher.
    try k.ldCtx(X17, off.max_depth);
    try k.w(0xCB000000 | u(X17) << 16 | 5 << 10 | u(X16) << 5 | X16); // sub x16, x16, x17, lsl 5
    try k.alu(.sub, true, X16, X16, .{ .imm = 16 });
    try k.ldCtx(X17, off.rsp_limit);
    try k.cmp(true, X16, .{ .r = X17 });
    try k.csel(true, X16, X16, X17, .hi);
    try k.stCtx(X16, off.rsp_limit);
    try k.ldCtx(FOFF, off.frame_off);
    try k.reload();
    try k.loadUnits();
    try s.blr(.x1);
    try k.saveUnits();
    try s.movImm(.x0, 0);
    s.bind(k.exit);
    d = 8;
    while (d < 16) : (d += 2) try k.w(0x6D400000 | (d - 8) << 15 | (d + 1) << 10 | 31 << 5 | d); // ldp
    try k.w(0x910103FF); // add sp, sp, #64
    try s.ldpPost(.x27, .x28, .sp, 16);
    try s.ldpPost(.x25, .x26, .sp, 16);
    try s.ldpPost(.x23, .x24, .sp, 16);
    try s.ldpPost(.x21, .x22, .sp, 16);
    try s.ldpPost(.x19, .x20, .sp, 16);
    try s.ldpPost(.x29, .x30, .sp, 16);
    try s.ret();
    for (m.funcs, 0..) |_, i| try k.function(i);
    try k.stubs();
    try s.finish();
    return k;
}
