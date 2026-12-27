//! The JIT tier of the wasm engine on x86-64 (System V code, also on Windows).
//!
//! The compiler reads the internal code of `module.zig` once for each
//! module and writes the machine code of all its functions into one
//! buffer, which goes into the executable region of `src/jit/mem.zig`
//! (W^X: the pages are writable or executable, never both). It is one
//! pass over the code of each function, with a register cache:
//!
//! - The locals with the most uses (a use in a loop counts more) live in
//!   registers for the whole function: up to 7 integer locals in rbp,
//!   r15, rsi, rdi, r8, r9, and r10, and up to 8 float locals in xmm8 to
//!   xmm15. The other locals stay in their slots.
//! - The compiler keeps a model of the operand stack (`vs`). An operand
//!   is in its slot, in a scratch register (rax, rcx, rdx, r11, or xmm0
//!   to xmm7), a constant, or a reference to a local. An instruction
//!   takes its operands where they are, so `local.get` and `i32.const`
//!   give no code, and a constant goes into the instruction as an
//!   immediate.
//! - At a branch and at a label, each operand goes to its slot, so each
//!   path into a label has the same state: the operands in their slots and
//!   the locals in their registers.
//! - A compare before `br_if` or `if` gives one `cmp` and one conditional
//!   jump, with no boolean value.
//!
//! The frame layout is the layout of the interpreter: the locals and the
//! operands are the 64-bit slots of `Store.stack`, and `heights` of the
//! module gives the slot of each operand. Before a call and before a
//! helper, the operands go to their slots and the locals in registers that
//! the call can change go to their slots; after it, they come back. A wasm
//! call to a function of the same instance is a native `call`. A call to an
//! import, an instruction that the compiler does not write itself, and the
//! slow paths go to helper functions in Zig, and these run the code of
//! `exec.zig` (`simple`), so the two tiers give the same results, the same
//! traps, and the same NaN bits. The context, the helpers, the region, and
//! `run` are in `jit_rt.zig`, which `jit_a64.zig` shares.
//!
//! Exact limits: a function uses one compute unit at its entry, as the
//! interpreter does at a call, and a `tick` at each loop start uses one
//! more. The depth of calls has the maximum of the interpreter, checked
//! at the same point. A memory access checks its bounds against the
//! length of the memory before the access. A division checks the divisor
//! and the overflow before `div`.
//!
//! Registers: rbx holds the `Ctx` of the run, r12 the address of the
//! frame, r13 the address of memory 0, and r14 the compute units left:
//! a loop start is `sub r14, 1` with no access of memory. The count goes
//! to the store before each call of code in Zig and at the exit, and
//! comes back after the call. The word at
//! [rsp] in each frame holds the offset of the frame in the stack (the
//! stack can move when it grows). A trap restores the stack pointer of the
//! entry and returns a code.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const x64 = @import("../jit/x64.zig");
const mod = @import("module.zig");
const exec = @import("exec.zig");
const rt = @import("jit_rt.zig");
const guard = @import("guard.zig");
const jc = @import("jit_cache.zig");
const simd = @import("jit_x64_simd.zig");
const RC = jc.Cache(Compiler, u4);

const Asm = x64.Asm;
const Reg = x64.Reg;
const Label = x64.Label;
const Cond = x64.Cond;

/// x86-64 Linux and Windows: the systems where `src/jit/mem.zig` makes an
/// executable region for x86-64. On x86-64 macOS it makes none, so the
/// wasm engine interprets there.
pub const supported = builtin.cpu.arch == .x86_64 and (builtin.os.tag == .linux or builtin.os.tag == .windows);
/// The code asks the store for more compute units when its count is used.
pub const asks_for_units = supported;
const off = rt.off;
const T = rt.T;
const Code = rt.Code;

// ---- Registers ----

const RAX: u4 = 0;
const RCX: u4 = 1;
const RDX: u4 = 2;
const RBX: u4 = 3;
const RSP: u4 = 4;
const RBP: u4 = 5;
const RSI: u4 = 6;
const RDI: u4 = 7;
const R11: u4 = 11;
const R12: u4 = 12;
const R13: u4 = 13;
const R14: u4 = 14;
const R15: u4 = 15;

const scratch_g_regs = [_]u4{ RAX, RCX, RDX, R11 };
/// The registers of integer locals: rbp and r15 keep their values over a
/// call of a helper in Zig; the others do not.
const local_g_regs = [_]u4{ RBP, R15, RSI, RDI, 8, 9, 10 };
const scratch_x_regs = [_]u4{ 0, 1, 2, 3, 4, 5, 6, 7 };
const local_x_regs = [_]u4{ 8, 9, 10, 11, 12, 13, 14, 15 };

fn neg(c: Cond) Cond {
    return @fromBackingInt(@intCast(@backingInt(c) ^ 1));
}

// ---- Encoding ----

/// A memory operand: base + index + disp, with a scale of 1.
const M = struct { base: u4, index: ?u4 = null, disp: i32 = 0 };
const RM = union(enum) { r: u4, m: M };

fn slotM(i: u32) M {
    return .{ .base = R12, .disp = @intCast(8 * @as(i64, i)) };
}

fn ctxM(o: usize) M {
    return .{ .base = RBX, .disp = @intCast(o) };
}

fn fits8(v: i64) bool {
    return v >= -128 and v <= 127;
}

/// The value of an operand of an integer instruction.
const Src = union(enum) { r: u4, m: M, imm: i32 };

const Alu = enum(u8) { add = 0, @"or" = 1, @"and" = 4, sub = 5, xor = 6, cmp = 7 };

// ---- The compiler ----

const Compiler = struct {
    s: Asm,
    m: *const mod.Module,
    f: *const mod.Func = undefined,
    /// The bytes of the entry code, which is before the functions.
    entry_len: usize = 0,
    func_labels: []Label,
    trap_labels: [16]Label = undefined,
    trap_rax: Label = undefined,
    /// The code that asks the store for more compute units (`stubs`).
    more: Label = undefined,
    /// One for each `tick`: where it jumps with no unit left, and where the
    /// function goes on with new units.
    ticks: std.ArrayList(struct { ask: Label, back: Label }) = .empty,
    /// No bounds checks: the code runs on a memory with guard pages.
    guarded: bool = false,
    exit: Label = undefined,
    /// A label for each instruction that is a branch target, or null.
    targets: []?Label = &.{},
    tables: std.ArrayList(struct { at: u32, cases: []Label }) = .empty,
    a: std.mem.Allocator,
    /// The cache of registers (`jit_cache.zig`).
    rc: RC = .{},
    /// The count of the inline caches of call_indirect.
    n_ic: u32 = 0,
    /// When set, `enc` keeps the next instruction for `jcc`.
    fuse: bool = false,
    pend: [24]u8 = undefined,
    pend_n: usize = 0,
    /// The 16-byte constants of the SIMD code, after the code.
    consts: std.ArrayList(struct { l: Label, v: u128 }) = .empty,

    // ---- The moves of the cache of registers ----

    pub const local_g = local_g_regs;
    pub const local_x = local_x_regs;
    pub const scratch_g = scratch_g_regs;
    pub const scratch_x = scratch_x_regs;

    pub fn calleeSaved(r: u4) bool {
        return r == RBP or r == R15;
    }

    /// System V keeps no xmm register over a call.
    pub fn calleeSavedX(_: u4) bool {
        return false;
    }

    pub fn ldG(k: *Compiler, r: u4, slot: u32) !void {
        try k.load(true, r, slotM(slot));
    }

    pub fn stG(k: *Compiler, slot: u32, r: u4) !void {
        try k.store(true, slotM(slot), r);
    }

    pub fn movG(k: *Compiler, d: u4, r: u4) !void {
        try k.movRR(true, d, r);
    }

    pub fn immG(k: *Compiler, r: u4, v: u64) !void {
        try k.movImm(r, v);
    }

    pub fn stImm(k: *Compiler, slot: u32, v: u64) !bool {
        const sv: i64 = @bitCast(v);
        if (sv < std.math.minInt(i32) or sv > std.math.maxInt(i32)) return false;
        try k.enc(null, true, &.{0xC7}, 0, .{ .m = slotM(slot) }, false, &i32b(@intCast(sv)));
        return true;
    }

    pub fn ldX(k: *Compiler, f32v: bool, x: u4, slot: u32) !void {
        try k.sse(if (f32v) 0xF3 else 0xF2, false, 0x10, x, .{ .m = slotM(slot) });
    }

    pub fn stX(k: *Compiler, f32v: bool, slot: u32, x: u4) !void {
        try k.storeX(f32v, slotM(slot), x);
    }

    pub fn movX(k: *Compiler, d: u4, x: u4) !void {
        try k.sse(null, false, 0x28, d, .{ .r = x }); // movaps
    }

    pub fn zeroX(k: *Compiler, x: u4) !void {
        try k.sse(null, false, 0x57, x, .{ .r = x }); // xorps
    }

    pub fn ldV(k: *Compiler, x: u4, slot: u32) !void {
        try k.enc(0xF3, false, &.{ 0x0F, 0x6F }, x, .{ .m = slotM(slot) }, false, &.{}); // movdqu
    }

    pub fn stV(k: *Compiler, slot: u32, x: u4) !void {
        try k.enc(0xF3, false, &.{ 0x0F, 0x7F }, x, .{ .m = slotM(slot) }, false, &.{});
    }

    pub fn movV(k: *Compiler, d: u4, x: u4) !void {
        if (d != x) try k.movX(d, x);
    }

    /// The label of the 16-byte constant `v` after the code.
    pub fn constV(k: *Compiler, v: u128) !Label {
        for (k.consts.items) |c| if (c.v == v) return c.l;
        const l = try k.s.newLabel();
        try k.consts.append(k.a, .{ .l = l, .v = v });
        return l;
    }

    /// An SSE instruction with the operand `[rip + l]`.
    pub fn ripOp(k: *Compiler, pfx: ?u8, opc: []const u8, x: u4, l: Label) !void {
        if (k.pend_n > 0) try k.emitPend();
        try k.s.insRip(pfx, opc, x, l);
    }

    pub fn xToG(k: *Compiler, f32v: bool, r: u4, x: u4) !void {
        try k.sse(0x66, !f32v, 0x7E, x, .{ .r = r });
    }

    pub fn gToX(k: *Compiler, f32v: bool, x: u4, r: u4) !void {
        try k.sse(0x66, !f32v, 0x6E, x, .{ .r = r });
    }

    // ---- Bytes ----

    pub fn enc(k: *Compiler, pfx: ?u8, w: bool, opc: []const u8, reg: u4, rm: RM, byte: bool, imm: []const u8) !void {
        var b: [24]u8 = undefined;
        var n: usize = 0;
        if (pfx) |p| {
            b[n] = p;
            n += 1;
        }
        var rex: u8 = 0x40;
        if (w) rex |= 8;
        if (reg >= 8) rex |= 4;
        var force = byte and reg >= 4 and reg < 8;
        switch (rm) {
            .r => |q| {
                if (q >= 8) rex |= 1;
                if (byte and q >= 4 and q < 8) force = true;
            },
            .m => |mm| {
                if (mm.base >= 8) rex |= 1;
                if (mm.index) |x| {
                    if (x >= 8) rex |= 2;
                }
            },
        }
        if (rex != 0x40 or force) {
            b[n] = rex;
            n += 1;
        }
        for (opc) |o| {
            b[n] = o;
            n += 1;
        }
        const rr: u8 = @as(u8, reg & 7) << 3;
        switch (rm) {
            .r => |q| {
                b[n] = 0xC0 | rr | (q & 7);
                n += 1;
            },
            .m => |mm| {
                const bl: u8 = mm.base & 7;
                const mode: u8 = if (mm.disp == 0 and bl != 5) 0 else if (fits8(mm.disp)) 1 else 2;
                if (mm.index != null or bl == 4) {
                    b[n] = mode << 6 | rr | 4;
                    const xi: u8 = if (mm.index) |x| x & 7 else 4;
                    b[n + 1] = xi << 3 | bl;
                    n += 2;
                } else {
                    b[n] = mode << 6 | rr | bl;
                    n += 1;
                }
                if (mode == 1) {
                    b[n] = @bitCast(@as(i8, @intCast(mm.disp)));
                    n += 1;
                } else if (mode == 2) {
                    std.mem.writeInt(i32, b[n..][0..4], mm.disp, .little);
                    n += 4;
                }
            },
        }
        for (imm) |v| {
            b[n] = v;
            n += 1;
        }
        if (k.fuse) {
            // The next jcc emits it, so that the pair fits in 32 bytes.
            k.fuse = false;
            k.pend = b;
            k.pend_n = n;
            return;
        }
        if (k.pend_n > 0) try k.emitPend();
        try k.s.raw(b[0..n]);
    }

    pub fn emitPend(k: *Compiler) !void {
        const n = k.pend_n;
        k.pend_n = 0;
        try k.s.raw(k.pend[0..n]);
    }

    fn i32b(v: i32) [4]u8 {
        var b: [4]u8 = undefined;
        std.mem.writeInt(i32, &b, v, .little);
        return b;
    }

    pub fn movRR(k: *Compiler, w: bool, d: u4, r: u4) !void {
        if (d == r and w) return;
        try k.enc(null, w, &.{0x8B}, d, .{ .r = r }, false, &.{});
    }

    fn load(k: *Compiler, w: bool, d: u4, m: M) !void {
        try k.enc(null, w, &.{0x8B}, d, .{ .m = m }, false, &.{});
    }

    fn store(k: *Compiler, w: bool, m: M, r: u4) !void {
        try k.enc(null, w, &.{0x89}, r, .{ .m = m }, false, &.{});
    }

    fn lea(k: *Compiler, d: u4, m: M) !void {
        try k.enc(null, true, &.{0x8D}, d, .{ .m = m }, false, &.{});
    }

    /// `mov r, imm`, in the shortest form.
    fn movImm(k: *Compiler, d: u4, v: u64) !void {
        if (v == 0) {
            try k.enc(null, false, &.{0x33}, d, .{ .r = d }, false, &.{});
        } else if (v <= 0xffff_ffff) {
            // mov r32, imm32 zero-extends.
            var b: [6]u8 = undefined;
            var n: usize = 0;
            if (d >= 8) {
                b[0] = 0x41;
                n = 1;
            }
            b[n] = 0xB8 + @as(u8, d & 7);
            std.mem.writeInt(u32, b[n + 1 ..][0..4], @truncate(v), .little);
            try k.s.raw(b[0 .. n + 5]);
        } else if (@as(i64, @bitCast(v)) >= std.math.minInt(i32) and @as(i64, @bitCast(v)) < 0) {
            try k.enc(null, true, &.{0xC7}, 0, .{ .r = d }, false, &i32b(@truncate(@as(i64, @bitCast(v)))));
        } else {
            try k.s.movRI64(@fromBackingInt(@intCast(d)), v);
        }
    }

    pub fn alu(k: *Compiler, o: Alu, w: bool, d: u4, sv: Src) !void {
        const base: u8 = @backingInt(o) * 8;
        switch (sv) {
            .r => |r| try k.enc(null, w, &.{base + 3}, d, .{ .r = r }, false, &.{}),
            .m => |m| try k.enc(null, w, &.{base + 3}, d, .{ .m = m }, false, &.{}),
            .imm => |v| if (fits8(v))
                try k.enc(null, w, &.{0x83}, @intCast(@backingInt(o)), .{ .r = d }, false, &.{@bitCast(@as(i8, @intCast(v)))})
            else
                try k.enc(null, w, &.{0x81}, @intCast(@backingInt(o)), .{ .r = d }, false, &i32b(v)),
        }
    }

    /// A conditional jump, after the flag instruction of `fuse` when there
    /// is one. Skylake runs a jump (or a fused compare and jump) that
    /// crosses or ends at a boundary of 32 bytes from the legacy decoder,
    /// so NOPs move such a pair to the next 32 bytes.
    fn jcc(k: *Compiler, c: Cond, l: Label) !void {
        const pos = k.s.here() % 32;
        if (pos + k.pend_n + 6 >= 32) try k.s.alignTo(32);
        if (k.pend_n > 0) try k.emitPend();
        try k.s.jcc(c, l);
    }

    fn jmpL(k: *Compiler, l: Label) !void {
        if (k.s.here() % 32 + 5 >= 32) try k.s.alignTo(32);
        try k.s.jmp(l);
    }

    pub fn setcc(k: *Compiler, c: Cond, d: u4) !void {
        try k.enc(null, false, &.{ 0x0F, 0x90 + @as(u8, @backingInt(c)) }, 0, .{ .r = d }, true, &.{});
    }

    pub fn movzx8(k: *Compiler, d: u4, r: u4) !void {
        try k.enc(null, false, &.{ 0x0F, 0xB6 }, d, .{ .r = r }, true, &.{});
    }

    /// An SSE instruction: `pfx 0F op` with an xmm in the reg field.
    pub fn sse(k: *Compiler, pfx: ?u8, w: bool, o: u8, d: u4, rm: RM) !void {
        try k.enc(pfx, w, &.{ 0x0F, o }, d, rm, false, &.{});
    }

    // ---- The model of the stack ----

    fn storeX(k: *Compiler, f32v: bool, m: M, x: u4) !void {
        if (f32v) {
            try k.sse(0xF3, false, 0x11, x, .{ .m = m });
            try k.enc(null, false, &.{0xC7}, 0, .{ .m = .{ .base = m.base, .index = m.index, .disp = m.disp + 4 } }, false, &i32b(0));
        } else {
            try k.sse(0xF2, false, 0x11, x, .{ .m = m });
        }
    }

    /// The operand `i` as the source of an integer instruction.
    /// The operand `i` of an instruction of 64 bits (`wide`) or 32 bits.
    /// A 32-bit instruction takes the low 32 bits of each constant.
    fn opndW(k: *Compiler, i: u32, wide: bool) !Src {
        const e = k.rc.vs[i];
        if (!wide and e.k == .imm) return .{ .imm = @bitCast(@as(u32, @truncate(e.v))) };
        return k.opnd(i);
    }

    fn opnd(k: *Compiler, i: u32) !Src {
        const e = k.rc.vs[i];
        switch (e.k) {
            .imm => {
                const sv: i64 = @bitCast(e.v);
                if (sv >= std.math.minInt(i32) and sv <= std.math.maxInt(i32)) return .{ .imm = @intCast(sv) };
            },
            .gpr => {
                k.rc.pinG(e.r);
                return .{ .r = e.r };
            },
            .slot => return .{ .m = slotM(i) },
            .local => {
                const l: u32 = @intCast(e.v);
                const lr = k.rc.lreg[l];
                if (lr == jc.no_reg) return .{ .m = slotM(l) };
                if (!k.rc.lfloat[l]) return .{ .r = @intCast(lr) };
            },
            .xmm => {},
        }
        return .{ .r = try k.rc.toG(i) };
    }

    /// An integer source as a register or memory, with no immediate.
    fn opndRM(k: *Compiler, i: u32) !RM {
        return switch (try k.opnd(i)) {
            .r => |r| .{ .r = r },
            .m => |m| .{ .m = m },
            .imm => .{ .r = try k.rc.toG(i) },
        };
    }

    /// The operand `i` as the source of an SSE instruction.
    fn opndX(k: *Compiler, i: u32, f32v: bool) !RM {
        const e = k.rc.vs[i];
        switch (e.k) {
            .slot => return .{ .m = slotM(i) },
            .local => {
                const l: u32 = @intCast(e.v);
                if (k.rc.lreg[l] == jc.no_reg) return .{ .m = slotM(l) };
            },
            else => {},
        }
        return .{ .r = try k.rc.toX(i, f32v) };
    }

    // ---- Locals over calls ----

    /// The state after a helper or a call: the frame and the memory.
    fn reload(k: *Compiler) !void {
        try k.load(true, R12, ctxM(off.st_base));
        try k.alu(.add, true, R12, .{ .m = .{ .base = RSP } });
        try k.load(true, R13, ctxM(off.mem_base));
    }

    /// Writes the compute units of r14 to the count of the store, for
    /// code in Zig. `s` is a free register.
    fn saveUnits(k: *Compiler, s: u4) !void {
        try k.load(true, s, ctxM(off.units));
        try k.store(true, .{ .base = s }, R14);
    }

    fn loadUnits(k: *Compiler) !void {
        try k.load(true, R14, ctxM(off.units));
        try k.load(true, R14, .{ .base = R14 });
    }

    /// Calls the helper `f` (ctx, frame offset, ins or h, h). The caller
    /// saves the locals.
    fn callHelperRaw(k: *Compiler, f: usize, ins: ?*const mod.Ins, h: u64) !void {
        try k.saveUnits(RAX);
        try k.movRR(true, RDI, RBX);
        try k.load(true, RSI, .{ .base = RSP });
        if (ins) |p| try k.s.movRI64(.rdx, @intFromPtr(p)) else try k.movImm(RDX, h);
        try k.movImm(RCX, h);
        try k.s.movRI64(.rax, f);
        try k.s.callR(.rax);
        try k.reload();
        try k.loadUnits();
    }

    fn checkRax(k: *Compiler) !void {
        try k.alu(.@"or", true, RAX, .{ .r = RAX });
        try k.jcc(.ne, k.trap_rax);
    }

    /// An instruction of `exec.simple` in the helper: the operands go to
    /// their slots first.
    pub fn helper(k: *Compiler, f: usize, ins: *const mod.Ins) !void {
        try k.rc.flushAll();
        try k.rc.saveLocals(false);
        try k.callHelperRaw(f, ins, k.rc.h);
        try k.rc.restoreLocals(false);
        try k.checkRax();
        k.rc.clearFrom(k.rc.h -| 3);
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
            try k.load(true, RAX, slotM(h - arity + i));
            try k.store(true, slotM(height + i), RAX);
        }
    }

    fn tick(k: *Compiler) !void {
        const ask = try k.s.newLabel();
        const back = try k.s.newLabel();
        try k.ticks.append(k.a, .{ .ask = ask, .back = back });
        k.fuse = true;
        try k.alu(.sub, true, R14, .{ .imm = 1 });
        try k.jcc(.b, ask);
        k.s.bind(back);
    }

    // ---- Functions ----

    fn function(k: *Compiler, idx: usize) !void {
        const f = &k.m.funcs[idx];
        k.f = f;
        k.s.bind(k.func_labels[idx]);
        // Labels of the branch targets.
        k.targets = try k.a.alloc(?Label, f.code.len + 1);
        @memset(k.targets, null);
        for (f.code) |ins| switch (ins.op) {
            mod.op.br, mod.op.br_if, mod.op.jz, mod.op.jmp => k.targets[ins.a] = k.targets[ins.a] orelse try k.s.newLabel(),
            else => {},
        };
        for (f.targets) |t| k.targets[t.pc] = k.targets[t.pc] orelse try k.s.newLabel();
        try k.rc.begin(k.a, f);

        const s = &k.s;
        try k.alu(.sub, true, RSP, .{ .imm = 8 });
        // The offset of the frame, for the helpers.
        try k.movRR(true, RAX, R12);
        try k.alu(.sub, true, RAX, .{ .m = ctxM(off.st_base) });
        try k.store(true, .{ .base = RSP }, RAX);
        try k.tick();
        // The depth: the interpreter traps when the callers fill the frames.
        // Each frame of the JIT has 16 bytes of the native stack, so one
        // compare checks the depth and the native stack (see `compile`).
        k.fuse = true;
        try k.alu(.cmp, true, RSP, .{ .m = ctxM(off.rsp_limit) });
        try k.jcc(.b, k.trap_labels[T.stack]);
        // Room on the value stack.
        const ok = try s.newLabel();
        try k.lea(RAX, slotM(f.max_height));
        try k.alu(.cmp, true, RAX, .{ .m = ctxM(off.st_end) });
        try k.jcc(.be, ok);
        try k.callHelperRaw(@intFromPtr(&rt.hGrow), null, f.max_height);
        try k.checkRax();
        s.bind(ok);
        // The declared locals in slots are zero.
        const n = f.nlocals - f.nparams;
        if (n > 0) {
            if (n <= 16) {
                try k.movImm(RAX, 0);
                var i: u32 = 0;
                while (i < n) : (i += 1) {
                    if (k.rc.lreg[f.nparams + i] == jc.no_reg) try k.store(true, slotM(f.nparams + i), RAX);
                }
            } else {
                try k.lea(RDI, slotM(f.nparams));
                try k.movImm(RCX, n);
                try k.movImm(RAX, 0);
                try s.raw(&.{ 0xF3, 0x48, 0xAB });
            }
        }
        // The locals in registers.
        for (k.rc.lreg, 0..) |lr, l| {
            if (lr == jc.no_reg) continue;
            const r: u4 = @intCast(lr);
            if (l < f.nparams) {
                if (k.rc.lwide[l]) {
                    try k.ldV(r, @intCast(l));
                } else if (k.rc.lfloat[l]) try k.sse(0xF2, false, 0x10, r, .{ .m = slotM(@intCast(l)) }) else try k.load(true, r, slotM(@intCast(l)));
            } else {
                if (k.rc.lfloat[l]) try k.sse(null, false, 0x57, r, .{ .r = r }) else try k.movImm(r, 0);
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
                // A loop starts on 32 bytes, for the fetch of the decoder.
                if (f.code[pc].op == mod.op.tick) try s.alignTo(32);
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
    }

    const Step = struct { skip: u32 = 0, dead: bool = false };

    /// The next instruction when it can fuse with the instruction at `pc`:
    /// not a branch target.
    fn next(k: *Compiler, pc: u32) ?*const mod.Ins {
        if (pc + 1 >= k.f.code.len or k.targets[pc + 1] != null) return null;
        return &k.f.code[pc + 1];
    }

    /// A conditional branch on `c` for `br_if` or `jz` (`ins`). The
    /// operands below `k.rc.h` go to their slots; the flags stay.
    fn condBranch(k: *Compiler, ins: *const mod.Ins, c: Cond, h: u32) !void {
        if (ins.op == mod.op.jz) {
            try k.jcc(neg(c), k.label(ins.a));
            return;
        }
        const arity: u32 = @intCast(ins.b >> 32);
        const height: u32 = @truncate(ins.b);
        if (h - arity == height) {
            try k.jcc(c, k.label(ins.a));
        } else {
            const skip = try k.s.newLabel();
            try k.jcc(neg(c), skip);
            try k.moveValues(h, arity, height);
            try k.s.jmp(k.label(ins.a));
            k.s.bind(skip);
        }
    }

    fn instruction(k: *Compiler, pc: u32) !Step {
        const ins = &k.f.code[pc];
        const s = &k.s;
        const h = k.rc.h;
        switch (ins.op) {
            0x00 => {
                try s.jmp(k.trap_labels[T.unreachable_]);
                return .{ .dead = true };
            },
            mod.op.tick => try k.tick(),
            mod.op.br => {
                try k.rc.flushAll();
                try k.moveValues(h, @intCast(ins.b >> 32), @as(u32, @truncate(ins.b)));
                try k.jmpL(k.label(ins.a));
                return .{ .dead = true };
            },
            mod.op.br_if, mod.op.jz => {
                const r = try k.rc.toG(h - 1);
                k.rc.h = h - 1;
                try k.rc.flushAll();
                k.fuse = true;
                try k.enc(null, false, &.{0x85}, r, .{ .r = r }, false, &.{});
                try k.condBranch(ins, .ne, h - 1);
            },
            mod.op.jmp => {
                try k.rc.flushAll();
                try k.jmpL(k.label(ins.a));
                return .{ .dead = true };
            },
            mod.op.br_table => {
                const r = try k.rc.toG(h - 1);
                k.rc.h = h - 1;
                try k.rc.flushAll();
                if (r != RAX) try k.movRR(false, RAX, r) else try k.movRR(false, RAX, RAX);
                const n: u32 = @intCast(ins.b);
                const cases = try k.a.alloc(Label, n);
                for (cases) |*l| l.* = try s.newLabel();
                const table = try s.newLabel();
                try k.movImm(RCX, n - 1);
                try k.alu(.cmp, false, RAX, .{ .r = RCX });
                try k.enc(null, false, &.{ 0x0F, 0x47 }, RAX, .{ .r = RCX }, false, &.{}); // cmova eax, ecx
                try s.leaRip(.rcx, table);
                try s.raw(&.{ 0x48, 0x63, 0x04, 0x81 }); // movsxd rax, [rcx + rax*4]
                try k.alu(.add, true, RAX, .{ .r = RCX });
                try s.jmpR(.rax);
                s.bind(table);
                try k.tables.append(k.a, .{ .at = s.here(), .cases = cases });
                var i: u32 = 0;
                while (i < n) : (i += 1) try s.raw(&.{ 0, 0, 0, 0 });
                for (cases, 0..) |*l, j| {
                    const t = k.f.targets[ins.a + j];
                    // A case that moves no values jumps to its target.
                    if (h - 1 - t.arity == t.height) {
                        l.* = k.label(t.pc);
                        continue;
                    }
                    s.bind(l.*);
                    try k.moveValues(h - 1, t.arity, t.height);
                    try s.jmp(k.label(t.pc));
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
                            try k.load(true, RAX, slotM(from));
                            try k.store(true, slotM(i), RAX);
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
                try k.alu(.add, true, RSP, .{ .imm = 8 });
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
                if (ins.b == 0 and k.n_ic < 1 << 26) {
                    // The inline cache: the reference of the element is
                    // the key, and the code of the function the value.
                    const site = k.n_ic;
                    k.n_ic += 1;
                    const slow = try s.newLabel();
                    try k.load(false, RAX, slotM(h - 1));
                    k.fuse = true;
                    try k.alu(.cmp, true, RAX, .{ .m = ctxM(off.tab_len) });
                    try k.jcc(.ae, slow);
                    try k.enc(null, true, &.{0xC1}, 4, .{ .r = RAX }, false, &.{3}); // shl rax, 3
                    try k.alu(.add, true, RAX, .{ .m = ctxM(off.tab_ptr) });
                    try k.load(true, RAX, .{ .base = RAX });
                    try k.load(true, RCX, ctxM(off.ic));
                    k.fuse = true;
                    try k.alu(.cmp, true, RAX, .{ .m = .{ .base = RCX, .disp = @intCast(16 * site) } });
                    try k.jcc(.ne, slow);
                    try k.load(true, RAX, .{ .base = RCX, .disp = @intCast(16 * site + 8) });
                    try k.jmpL(direct);
                    s.bind(slow);
                    try k.enc(null, true, &.{0xC7}, 0, .{ .m = ctxM(off.ic_site) }, false, &i32b(@intCast(site)));
                }
                try k.callHelperRaw(@intFromPtr(&rt.hIndirect), ins, h);
                try k.alu(.cmp, true, RAX, .{ .imm = 64 });
                try k.jcc(.ae, direct);
                try k.checkRax();
                try s.jmp(done);
                s.bind(direct);
                try k.directCall(h - 1 - np, RAX, null);
                s.bind(done);
                try k.rc.restoreLocals(true);
                k.rc.clearRange(h - 1 - np, mod.slots(k.m.types[ins.a].results));
            },
            0x1a => {},
            0x1b => if (ins.a == 2) try simd.select(k, h) else {
                // select: the bits of the first value when the i32 is not zero.
                const c = try k.rc.toG(h - 1);
                const b = try k.opndRM(h - 2);
                const d = try k.rc.ownG(h - 3);
                try k.enc(null, false, &.{0x85}, c, .{ .r = c }, false, &.{});
                try k.enc(null, true, &.{ 0x0F, 0x44 }, d, b, false, &.{}); // cmove
                k.rc.vs[h - 3] = .{ .k = .gpr, .r = d };
            },
            0x20 => if (ins.b == 2) try k.rc.getV(h, ins.a) else {
                k.rc.vs[h] = .{ .k = .local, .v = ins.a };
            },
            0x21, 0x22 => if (ins.b == 2) try k.rc.setLocalV(ins.a, h - 2) else try k.setLocal(ins.a, h - 1, ins.op == 0x22),
            0x23, 0x24 => if (ins.b == 2) try k.helper(@intFromPtr(&rt.hSimple), ins) else {
                const g = try k.rc.allocG();
                try k.load(true, g, ctxM(off.globals));
                try k.load(true, g, .{ .base = g, .disp = @intCast(8 * @as(i64, ins.a)) });
                const val: M = .{ .base = g, .disp = @offsetOf(exec.Global, "val") };
                if (ins.op == 0x23) {
                    const d = try k.rc.allocG();
                    try k.load(true, d, val);
                    k.rc.vs[h] = .{ .k = .gpr, .r = d };
                } else {
                    const v = try k.rc.toG(h - 1);
                    try k.store(true, val, v);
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
                    k.fuse = true;
                    try k.enc(null, wide, &.{0x85}, r, .{ .r = r }, false, &.{});
                    try k.condBranch(nx, .e, h - 1);
                    return .{ .skip = 1 };
                };
                const d = try k.rc.allocG();
                try k.enc(null, wide, &.{0x85}, r, .{ .r = r }, false, &.{});
                try k.setBool(.e, d, h - 1);
            },
            0x46...0x4f, 0x51...0x5a => {
                const wide = ins.op >= 0x51;
                const i = ins.op - @as(u16, if (wide) 0x51 else 0x46);
                const conds = [_]Cond{ .e, .ne, .l, .b, .g, .a, .le, .be, .ge, .ae };
                const a = try k.rc.toG(h - 2);
                const b = try k.opndW(h - 1, wide);
                if (k.next(pc)) |nx| if (nx.op == mod.op.br_if or nx.op == mod.op.jz) {
                    k.rc.h = h - 2;
                    try k.rc.flushAll();
                    k.fuse = true;
                    try k.alu(.cmp, wide, a, b);
                    try k.condBranch(nx, conds[i], h - 2);
                    return .{ .skip = 1 };
                };
                if (k.next(pc)) |nx| if (nx.op == 0x1b and nx.a != 2 and h >= k.rc.nl + 4) {
                    // select on the compare: a cmov, with no boolean.
                    const second = try k.opndRM(h - 3);
                    const d = try k.rc.ownG(h - 4);
                    try k.alu(.cmp, wide, a, b);
                    try k.enc(null, true, &.{ 0x0F, 0x40 + @as(u8, @backingInt(neg(conds[i]))) }, d, second, false, &.{});
                    k.rc.vs[h - 4] = .{ .k = .gpr, .r = d };
                    return .{ .skip = 1 };
                };
                const d = try k.rc.allocG();
                try k.alu(.cmp, wide, a, b);
                try k.setBool(conds[i], d, h - 2);
            },
            // Float compares.
            0x5b...0x60, 0x61...0x66 => {
                const f32v = ins.op <= 0x60;
                const i = ins.op - @as(u16, if (f32v) 0x5b else 0x61);
                const pfx: ?u8 = if (f32v) null else 0x66;
                if (k.next(pc)) |nx| if (nx.op == mod.op.br_if or nx.op == mod.op.jz) {
                    const arity: u32 = @intCast(nx.b >> 32);
                    const plain = nx.op == mod.op.jz or h - 2 - arity == @as(u32, @truncate(nx.b));
                    if (i >= 2 or plain) {
                        // lt and le compare b with a.
                        const swap = i == 2 or i == 4;
                        const x = try k.rc.toX(if (swap) h - 1 else h - 2, f32v);
                        const y = try k.opndX(if (swap) h - 2 else h - 1, f32v);
                        k.rc.h = h - 2;
                        try k.rc.flushAll();
                        k.fuse = true;
                        try k.sse(pfx, false, 0x2E, x, y);
                        if (i >= 2) {
                            try k.condBranch(nx, if (i == 2 or i == 3) .a else .ae, h - 2);
                        } else {
                            // eq is ZF and not PF; ne is not ZF or PF.
                            const l = k.label(nx.a);
                            const jump_on_eq = (i == 0) == (nx.op == mod.op.br_if);
                            if (jump_on_eq) {
                                const skip = try k.s.newLabel();
                                try k.jcc(.p, skip);
                                try k.jcc(.e, l);
                                k.s.bind(skip);
                            } else {
                                try k.jcc(.p, l);
                                try k.jcc(.ne, l);
                            }
                        }
                        return .{ .skip = 1 };
                    }
                };
                const d = try k.rc.allocG();
                const d2 = try k.rc.allocG();
                // eq ne lt gt le ge
                switch (i) {
                    0, 1 => {
                        const a = try k.rc.toX(h - 2, f32v);
                        const b = try k.opndX(h - 1, f32v);
                        try k.sse(pfx, false, 0x2E, a, b);
                        if (i == 0) {
                            try k.setcc(.e, d);
                            try k.setcc(.np, d2);
                            try k.enc(null, false, &.{0x22}, d, .{ .r = d2 }, true, &.{}); // and r8
                        } else {
                            try k.setcc(.ne, d);
                            try k.setcc(.p, d2);
                            try k.enc(null, false, &.{0x0A}, d, .{ .r = d2 }, true, &.{}); // or r8
                        }
                    },
                    3, 5 => {
                        const a = try k.rc.toX(h - 2, f32v);
                        const b = try k.opndX(h - 1, f32v);
                        try k.sse(pfx, false, 0x2E, a, b);
                        try k.setcc(if (i == 3) .a else .ae, d);
                    },
                    else => {
                        const b = try k.rc.toX(h - 1, f32v);
                        const a = try k.opndX(h - 2, f32v);
                        try k.sse(pfx, false, 0x2E, b, a);
                        try k.setcc(if (i == 2) .a else .ae, d);
                    },
                }
                try k.movzx8(d, d);
                k.rc.vs[h - 2] = .{ .k = .gpr, .r = d };
            },
            0x6a, 0x6b, 0x71, 0x72, 0x73, 0x7c, 0x7d, 0x83, 0x84, 0x85 => {
                const wide = ins.op >= 0x7c;
                const o: Alu = switch (ins.op) {
                    0x6a, 0x7c => .add,
                    0x6b, 0x7d => .sub,
                    0x71, 0x83 => .@"and",
                    0x72, 0x84 => .@"or",
                    else => .xor,
                };
                return .{ .skip = try k.binop(o, wide, h, pc) };
            },
            0x6c, 0x7e => {
                const wide = ins.op == 0x7e;
                var ai = h - 2;
                var bi = h - 1;
                if (k.rc.vs[ai].k != .gpr and k.rc.vs[bi].k == .gpr) {
                    ai = h - 1;
                    bi = h - 2;
                }
                const b = try k.opndW(bi, wide);
                const d = try k.rc.ownG(ai);
                switch (b) {
                    .imm => |v| try k.enc(null, wide, &.{0x69}, d, .{ .r = d }, false, &i32b(v)),
                    .r => |r| try k.enc(null, wide, &.{ 0x0F, 0xAF }, d, .{ .r = r }, false, &.{}),
                    .m => |m| try k.enc(null, wide, &.{ 0x0F, 0xAF }, d, .{ .m = m }, false, &.{}),
                }
                k.rc.vs[h - 2] = .{ .k = .gpr, .r = d };
            },
            0x6d, 0x6e, 0x6f, 0x70, 0x7f, 0x80, 0x81, 0x82 => try k.divRem(ins.op, h),
            0x74, 0x75, 0x76, 0x77, 0x78, 0x86, 0x87, 0x88, 0x89, 0x8a => {
                const wide = ins.op >= 0x86;
                const ext: u4 = switch (ins.op) {
                    0x74, 0x86 => 4,
                    0x75, 0x87 => 7,
                    0x76, 0x88 => 5,
                    0x77, 0x89 => 0,
                    else => 1,
                };
                const e = k.rc.vs[h - 1];
                if (e.k == .imm) {
                    const d = try k.rc.ownG(h - 2);
                    const amt: u8 = @truncate(e.v & @as(u64, if (wide) 63 else 31));
                    try k.enc(null, wide, &.{0xC1}, ext, .{ .r = d }, false, &.{amt});
                    k.rc.vs[h - 2] = .{ .k = .gpr, .r = d };
                } else {
                    // The count goes in cl.
                    if (!(e.k == .gpr and e.r == RCX)) {
                        try k.rc.evictG(RCX);
                        try k.rc.valueTo(RCX, h - 1);
                        k.rc.vs[h - 1] = .{ .k = .gpr, .r = RCX };
                    }
                    k.rc.pinG(RCX);
                    if (k.rc.vs[h - 2].k == .gpr and k.rc.vs[h - 2].r == RCX) unreachable;
                    const d = try k.rc.ownG(h - 2);
                    try k.enc(null, wide, &.{0xD3}, ext, .{ .r = d }, false, &.{});
                    k.rc.vs[h - 2] = .{ .k = .gpr, .r = d };
                }
            },
            // clz, ctz
            0x67, 0x68, 0x79, 0x7a => {
                const wide = ins.op >= 0x79;
                const clz = ins.op == 0x67 or ins.op == 0x79;
                const a = try k.opndRM(h - 1);
                const d = try k.rc.allocG();
                const t = try k.rc.allocG();
                try k.enc(null, wide, &.{ 0x0F, if (clz) 0xBD else 0xBC }, d, a, false, &.{});
                const bits: u64 = if (wide) 64 else 32;
                try k.movImm(t, if (clz) 2 * bits - 1 else bits);
                try k.enc(null, wide, &.{ 0x0F, 0x44 }, d, .{ .r = t }, false, &.{}); // cmovz
                if (clz) try k.alu(.xor, wide, d, .{ .imm = @intCast(bits - 1) });
                k.rc.vs[h - 1] = .{ .k = .gpr, .r = d };
            },
            // i32.wrap_i64
            0xa7 => {
                const e = k.rc.vs[h - 1];
                if (e.k == .imm) {
                    k.rc.vs[h - 1].v = e.v & 0xffff_ffff;
                } else {
                    const a = try k.opndRM(h - 1);
                    const d = try k.rc.allocG();
                    try k.enc(null, false, &.{0x8B}, d, a, false, &.{});
                    k.rc.vs[h - 1] = .{ .k = .gpr, .r = d };
                }
            },
            // i64.extend_i32_s, i64.extend32_s
            0xac, 0xc4 => {
                const a = try k.opndRM(h - 1);
                const d = try k.rc.allocG();
                try k.enc(null, true, &.{0x63}, d, a, false, &.{});
                k.rc.vs[h - 1] = .{ .k = .gpr, .r = d };
            },
            // i64.extend_i32_u: the i32 is zero-extended already. The
            // reinterpret instructions keep the bits.
            0xad, 0xbc, 0xbd, 0xbe, 0xbf => {},
            0xc0, 0xc1, 0xc2, 0xc3 => {
                const wide = ins.op >= 0xc2;
                const byte = ins.op == 0xc0 or ins.op == 0xc2;
                const a = try k.rc.toG(h - 1);
                const d = try k.rc.allocG();
                try k.enc(null, wide, &.{ 0x0F, if (byte) 0xBE else 0xBF }, d, .{ .r = a }, byte, &.{});
                k.rc.vs[h - 1] = .{ .k = .gpr, .r = d };
            },
            // f32 and f64 arithmetic.
            0x92, 0x93, 0x94, 0x95, 0xa0, 0xa1, 0xa2, 0xa3 => {
                const f32v = ins.op <= 0x95;
                const o: u8 = switch (ins.op) {
                    0x92, 0xa0 => 0x58,
                    0x93, 0xa1 => 0x5C,
                    0x94, 0xa2 => 0x59,
                    else => 0x5E,
                };
                const b = try k.opndX(h - 1, f32v);
                const d = try k.rc.ownX(h - 2, f32v);
                try k.sse(if (f32v) 0xF3 else 0xF2, false, o, d, b);
                k.rc.vs[h - 2] = .{ .k = .xmm, .r = d, .f32 = f32v };
            },
            // sqrt
            0x91, 0x9f => {
                const f32v = ins.op == 0x91;
                const a = try k.opndX(h - 1, f32v);
                const d = try k.rc.allocX();
                if (f32v) try k.sse(null, false, 0x57, d, .{ .r = d });
                try k.sse(if (f32v) 0xF3 else 0xF2, false, 0x51, d, a);
                k.rc.vs[h - 1] = .{ .k = .xmm, .r = d, .f32 = f32v };
            },
            // neg, abs: the sign bit.
            0x8b, 0x8c, 0x99, 0x9a => {
                const wide = ins.op >= 0x99;
                const negate = ins.op == 0x8c or ins.op == 0x9a;
                const d = try k.rc.ownG(h - 1);
                const bit: u8 = if (wide) 63 else 31;
                try k.enc(null, wide, &.{ 0x0F, 0xBA }, if (negate) 7 else 6, .{ .r = d }, false, &.{bit});
                k.rc.vs[h - 1] = .{ .k = .gpr, .r = d };
            },
            // f32.convert_i32_s, f32.convert_i64_s, f64.convert_i32_s, f64.convert_i64_s
            0xb2, 0xb4, 0xb7, 0xb9 => {
                const f32v = ins.op <= 0xb4;
                const wide = ins.op == 0xb4 or ins.op == 0xb9;
                const a = try k.opndRM(h - 1);
                const d = try k.rc.allocX();
                try k.sse(null, false, 0x57, d, .{ .r = d });
                try k.sse(if (f32v) 0xF3 else 0xF2, wide, 0x2A, d, a);
                k.rc.vs[h - 1] = .{ .k = .xmm, .r = d, .f32 = f32v };
            },
            // f32.demote_f64, f64.promote_f32
            0xb6, 0xbb => {
                const to32 = ins.op == 0xb6;
                const a = try k.opndX(h - 1, !to32);
                const d = try k.rc.allocX();
                try k.sse(null, false, 0x57, d, .{ .r = d });
                try k.sse(if (to32) 0xF2 else 0xF3, false, 0x5A, d, a);
                k.rc.vs[h - 1] = .{ .k = .xmm, .r = d, .f32 = to32 };
            },
            mod.op.fd...mod.op.fd + 0x113 => if (!try simd.instruction(k, ins, h)) try k.helper(@intFromPtr(&rt.hSimple), ins),
            else => try k.helper(@intFromPtr(&rt.hSimple), ins),
        }
        return .{};
    }

    fn setBool(k: *Compiler, c: Cond, d: u4, at: u32) !void {
        try k.setcc(c, d);
        try k.movzx8(d, d);
        k.rc.vs[at] = .{ .k = .gpr, .r = d };
    }

    /// Gives 1 when it did the `local.set` or `local.tee` after it too.
    fn binop(k: *Compiler, o: Alu, wide: bool, h: u32, pc: u32) !u32 {
        var ai = h - 2;
        var bi = h - 1;
        // A commutative operation takes the operand in a scratch register
        // as the destination.
        if (o != .sub and k.rc.vs[ai].k != .gpr and k.rc.vs[bi].k == .gpr) {
            ai = h - 1;
            bi = h - 2;
        }
        // A result that goes to a local in a register is made there.
        if (k.next(pc)) |nx| if ((nx.op == 0x21 or nx.op == 0x22) and k.rc.lreg[nx.a] != jc.no_reg and !k.rc.lfloat[nx.a]) {
            const l = nx.a;
            const be = k.rc.vs[bi];
            if (!(be.k == .local and be.v == l)) {
                var j = k.rc.nl;
                while (j < h - 2) : (j += 1) {
                    if (k.rc.vs[j].k == .local and k.rc.vs[j].v == l) try k.rc.flushAt(j);
                }
                const lr: u4 = @intCast(k.rc.lreg[l]);
                const b = try k.opndW(bi, wide);
                try k.rc.valueTo(lr, ai);
                try k.alu(o, wide, lr, b);
                k.rc.chk[lr] = 0;
                if (nx.op == 0x22) k.rc.vs[h - 2] = .{ .k = .local, .v = l };
                return 1;
            }
        };
        const b = try k.opndW(bi, wide);
        const d = try k.rc.ownG(ai);
        try k.alu(o, wide, d, b);
        k.rc.vs[h - 2] = .{ .k = .gpr, .r = d };
        return 0;
    }

    /// The division and the remainder, with the traps of the interpreter:
    /// a zero divisor, and the overflow of the signed division.
    fn divRem(k: *Compiler, o: u16, h: u32) !void {
        const wide = o >= 0x7f;
        const i = o - @as(u16, if (wide) 0x7f else 0x6d);
        const signed = i == 0 or i == 2;
        const rem = i >= 2;
        // The dividend goes in rax, rdx is free, and the divisor is in a
        // register that is neither.
        try k.rc.evictG(RAX);
        try k.rc.evictG(RDX);
        k.rc.pinG(RAX);
        k.rc.pinG(RDX);
        var dv: u4 = undefined;
        const e = k.rc.vs[h - 1];
        if (e.k == .local and k.rc.lreg[@intCast(e.v)] != jc.no_reg and !k.rc.lfloat[@intCast(e.v)]) {
            dv = @intCast(k.rc.lreg[@intCast(e.v)]);
        } else if (e.k == .gpr) {
            dv = e.r;
            k.rc.pinG(dv);
        } else {
            dv = try k.rc.allocG();
            try k.rc.valueTo(dv, h - 1);
            k.rc.vs[h - 1] = .{ .k = .gpr, .r = dv };
        }
        try k.rc.valueTo(RAX, h - 2);
        k.rc.vs[h - 2] = .{ .k = .gpr, .r = RAX };
        try k.enc(null, wide, &.{0x85}, dv, .{ .r = dv }, false, &.{});
        try k.jcc(.e, k.trap_labels[2]);
        const done = try k.s.newLabel();
        if (signed) {
            const go = try k.s.newLabel();
            try k.alu(.cmp, wide, dv, .{ .imm = -1 });
            try k.jcc(.ne, go);
            if (rem) {
                try k.movImm(RDX, 0);
                try k.s.jmp(done);
            } else {
                // MIN / -1 overflows.
                if (wide) {
                    try k.movImm(RDX, 0x8000_0000_0000_0000);
                    try k.alu(.cmp, true, RAX, .{ .r = RDX });
                } else {
                    try k.alu(.cmp, false, RAX, .{ .imm = std.math.minInt(i32) });
                }
                try k.jcc(.e, k.trap_labels[3]);
            }
            k.s.bind(go);
            if (wide) try k.s.raw(&.{ 0x48, 0x99 }) else try k.s.raw(&.{0x99}); // cqo / cdq
            try k.enc(null, wide, &.{0xF7}, 7, .{ .r = dv }, false, &.{});
        } else {
            try k.movImm(RDX, 0);
            try k.enc(null, wide, &.{0xF7}, 6, .{ .r = dv }, false, &.{});
        }
        k.s.bind(done);
        const res: u4 = if (rem) RDX else RAX;
        // A 32-bit result is zero-extended by the 32-bit div.
        k.rc.vs[h - 2] = .{ .k = .gpr, .r = res };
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
                .imm => {
                    const sv: i64 = @bitCast(e.v);
                    if (sv >= std.math.minInt(i32) and sv <= std.math.maxInt(i32)) {
                        try k.enc(null, true, &.{0xC7}, 0, .{ .m = slotM(l) }, false, &i32b(@intCast(sv)));
                    } else {
                        const r = try k.rc.toG(i);
                        try k.store(true, slotM(l), r);
                    }
                },
                .xmm => try k.storeX(e.f32, slotM(l), e.r),
                else => {
                    const r = try k.rc.toG(i);
                    try k.store(true, slotM(l), r);
                },
            }
        } else if (k.rc.lfloat[l]) {
            const x: u4 = @intCast(lr);
            const f32v = k.rc.lf32[l];
            switch (e.k) {
                .slot => try k.sse(if (f32v) 0xF3 else 0xF2, false, 0x10, x, .{ .m = slotM(i) }),
                .xmm => try k.sse(null, false, 0x28, x, .{ .r = e.r }),
                else => {
                    const r = try k.rc.toG(i);
                    try k.sse(0x66, !f32v, 0x6E, x, .{ .r = r });
                },
            }
        } else {
            try k.rc.valueTo(@intCast(lr), i);
            k.rc.chk[lr] = 0;
        }
        if (tee) k.rc.vs[i] = .{ .k = .local, .v = l };
    }

    /// The address of an access of `n` bytes after the bounds check: the
    /// memory operand, or null when the offset is too large. Code for a
    /// memory with guard pages has no check: an access past the size
    /// faults, and `guard.zig` makes the fault a trap. x86-64 writes no
    /// byte of a store that faults.
    pub fn address(k: *Compiler, ins: *const mod.Ins, at: u32, n: u32) !?M {
        const end = ins.b + n;
        if (end > 0x7fff_ffff) return null;
        const e = k.rc.vs[at];
        if (e.k == .imm) {
            const last = e.v + end;
            if (last <= 0x7fff_ffff) {
                if (last > k.rc.chk_imm and !k.guarded) {
                    k.fuse = true;
                    try k.enc(null, true, &.{0x81}, 7, .{ .m = ctxM(off.mem_len) }, false, &i32b(@intCast(last)));
                    try k.jcc(.b, k.trap_labels[T.oob]);
                    k.rc.chk_imm = last;
                }
                return .{ .base = R13, .disp = @intCast(e.v + ins.b) };
            }
        }
        if (e.k == .local and k.rc.lreg[@intCast(e.v)] != jc.no_reg and !k.rc.lfloat[@intCast(e.v)]) {
            const lr: u4 = @intCast(k.rc.lreg[@intCast(e.v)]);
            if (k.rc.chk[lr] < end and !k.guarded) {
                const t = try k.rc.allocG();
                try k.lea(t, .{ .base = lr, .disp = @intCast(end) });
                k.fuse = true;
                try k.alu(.cmp, true, t, .{ .m = ctxM(off.mem_len) });
                try k.jcc(.a, k.trap_labels[T.oob]);
                k.rc.chk[lr] = @intCast(end);
            }
            return .{ .base = R13, .index = lr, .disp = @intCast(ins.b) };
        }
        const ar = try k.rc.toG(at);
        if (!k.guarded) {
            const t = try k.rc.allocG();
            try k.lea(t, .{ .base = ar, .disp = @intCast(end) });
            k.fuse = true;
            try k.alu(.cmp, true, t, .{ .m = ctxM(off.mem_len) });
            try k.jcc(.a, k.trap_labels[T.oob]);
        }
        return .{ .base = R13, .index = ar, .disp = @intCast(ins.b) };
    }

    fn memLoad(k: *Compiler, ins: *const mod.Ins, h: u32) !void {
        const n: u32 = switch (ins.op) {
            0x28, 0x2a, 0x34, 0x35 => 4,
            0x29, 0x2b => 8,
            0x2c, 0x2d, 0x30, 0x31 => 1,
            else => 2,
        };
        const m = try k.address(ins, h - 1, n) orelse return k.helper(@intFromPtr(&rt.hSimple), ins);
        if (ins.op == 0x2a or ins.op == 0x2b) {
            const x = try k.rc.allocX();
            try k.sse(if (ins.op == 0x2a) 0xF3 else 0xF2, false, 0x10, x, .{ .m = m });
            k.rc.vs[h - 1] = .{ .k = .xmm, .r = x, .f32 = ins.op == 0x2a };
            return;
        }
        const d = try k.rc.allocG();
        const rm: RM = .{ .m = m };
        switch (ins.op) {
            0x28, 0x35 => try k.enc(null, false, &.{0x8B}, d, rm, false, &.{}),
            0x29 => try k.enc(null, true, &.{0x8B}, d, rm, false, &.{}),
            0x2c => try k.enc(null, false, &.{ 0x0F, 0xBE }, d, rm, false, &.{}),
            0x2d, 0x31 => try k.enc(null, false, &.{ 0x0F, 0xB6 }, d, rm, false, &.{}),
            0x2e => try k.enc(null, false, &.{ 0x0F, 0xBF }, d, rm, false, &.{}),
            0x2f, 0x33 => try k.enc(null, false, &.{ 0x0F, 0xB7 }, d, rm, false, &.{}),
            0x30 => try k.enc(null, true, &.{ 0x0F, 0xBE }, d, rm, false, &.{}),
            0x32 => try k.enc(null, true, &.{ 0x0F, 0xBF }, d, rm, false, &.{}),
            0x34 => try k.enc(null, true, &.{0x63}, d, rm, false, &.{}),
            else => unreachable,
        }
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
        var v: ?u4 = null;
        var x: ?u4 = null;
        var imm: ?i32 = null;
        switch (e.k) {
            .imm => {
                const sv: i64 = @bitCast(e.v);
                if (n < 8 or (sv >= std.math.minInt(i32) and sv <= std.math.maxInt(i32))) imm = @truncate(sv) else v = try k.rc.toG(h - 1);
            },
            .xmm => if (n >= 4) {
                x = e.r;
            } else {
                v = try k.rc.toG(h - 1);
            },
            .local => {
                const l: u32 = @intCast(e.v);
                if (k.rc.lreg[l] != jc.no_reg and k.rc.lfloat[l] and (n == 8) == !k.rc.lf32[l]) x = @intCast(k.rc.lreg[l]) else v = try k.rc.toG(h - 1);
            },
            else => v = try k.rc.toG(h - 1),
        }
        if (x) |r| k.rc.pinX(r);
        const m = try k.address(ins, h - 2, n) orelse return k.helper(@intFromPtr(&rt.hSimple), ins);
        const rm: RM = .{ .m = m };
        if (x) |r| {
            if (n == 8) try k.sse(0xF2, false, 0x11, r, rm) else try k.sse(0xF3, false, 0x11, r, rm);
            return;
        }
        if (imm) |iv| {
            switch (n) {
                8 => try k.enc(null, true, &.{0xC7}, 0, rm, false, &i32b(iv)),
                4 => try k.enc(null, false, &.{0xC7}, 0, rm, false, &i32b(iv)),
                2 => {
                    var b: [2]u8 = undefined;
                    std.mem.writeInt(u16, &b, @truncate(@as(u32, @bitCast(iv))), .little);
                    try k.enc(0x66, false, &.{0xC7}, 0, rm, false, &b);
                },
                else => try k.enc(null, false, &.{0xC6}, 0, rm, false, &.{@truncate(@as(u32, @bitCast(iv)))}),
            }
            return;
        }
        const r = v.?;
        switch (n) {
            8 => try k.enc(null, true, &.{0x89}, r, rm, false, &.{}),
            4 => try k.enc(null, false, &.{0x89}, r, rm, false, &.{}),
            2 => try k.enc(0x66, false, &.{0x89}, r, rm, false, &.{}),
            else => try k.enc(null, false, &.{0x88}, r, rm, true, &.{}),
        }
    }

    /// A call with the arguments from slot `base`: to a label, or to the
    /// address in a register. The callee keeps its own frame offset.
    fn directCall(k: *Compiler, base: u32, reg: ?u4, l: ?Label) !void {
        const s = &k.s;
        try k.lea(R12, slotM(base));
        if (reg) |r| try s.callR(@fromBackingInt(@intCast(r))) else try s.callL(l.?);
        try k.reload();
    }

    fn stubs(k: *Compiler) !void {
        const s = &k.s;
        for (&k.trap_labels, 0..) |l, code| {
            s.bind(l);
            if (code == T.compute) {
                // The count wrapped below zero: it is zero.
                try k.movImm(R14, 0);
            }
            try k.movImm(RAX, code);
            try s.jmp(k.trap_rax);
        }
        // No unit is left: each `tick` asks the store for more through
        // `more`, and goes on when it got some.
        for (k.ticks.items) |t| {
            s.bind(t.ask);
            try s.callL(k.more);
            try s.jmp(t.back);
        }
        // A tick is in the middle of the code of a function, so this code
        // keeps each register that a call can change. The 9 registers and
        // the return address are 80 bytes, so the stack is aligned.
        s.bind(k.more);
        const kept = [_]u4{ RAX, RCX, RDX, RSI, RDI, 8, 9, 10, R11 };
        for (kept) |r| try s.push(@fromBackingInt(@intCast(r)));
        try k.lea(RSP, .{ .base = RSP, .disp = -256 });
        for (0..16) |x| try k.enc(0xF3, false, &.{ 0x0F, 0x7F }, @intCast(x), .{ .m = .{ .base = RSP, .disp = @intCast(16 * x) } }, false, &.{});
        try k.movRR(true, RDI, RBX);
        try s.movRI64(.rax, @intFromPtr(&rt.hMore));
        try s.callR(.rax);
        try k.movRR(true, R14, RAX);
        for (0..16) |x| try k.enc(0xF3, false, &.{ 0x0F, 0x6F }, @intCast(x), .{ .m = .{ .base = RSP, .disp = @intCast(16 * x) } }, false, &.{});
        try k.lea(RSP, .{ .base = RSP, .disp = 256 });
        for (0..kept.len) |i| try s.pop(@fromBackingInt(@intCast(kept[kept.len - 1 - i])));
        // The unit of the tick that asked. With no new units the count
        // wraps below zero again, and the trap makes it zero.
        try k.alu(.sub, true, R14, .{ .imm = 1 });
        try k.jcc(.b, k.trap_labels[T.compute]);
        try s.ret();
        s.bind(k.trap_rax);
        try k.saveUnits(RCX);
        try k.load(true, RSP, ctxM(off.saved_rsp));
        try s.jmp(k.exit);
        if (k.consts.items.len > 0) try s.alignTo(16);
        for (k.consts.items) |c| {
            s.bind(c.l);
            var b: [16]u8 = undefined;
            std.mem.writeInt(u128, &b, c.v, .little);
            try s.raw(&b);
        }
    }
};

/// The machine code of the last compile, for `wasm-bench -dump`.
pub var last_code: []const u8 = &.{};

/// Compiles all functions of `m`. Gives null when the region is full.
pub fn compile(gpa: std.mem.Allocator, m: *const mod.Module) !?*Code {
    // The interpreter runs a module with tail calls.
    if (m.features.simd and !simd.cpuOk()) return null;
    if (m.features.tail_call or m.features.multi_memory or m.features.memory64 or m.features.typed_refs or m.features.gc or m.features.threads or m.features.stack_switching) return null;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var total: usize = 0;
    for (m.funcs) |f| total += f.code.len;
    // The code goes straight into the region when it can (Linux): about
    // 12 bytes for each instruction, and the buffer and a copy after a
    // module that needs more.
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
    const placed = region.appendFrame(k.s.bytes(), .{ .wasm = k.entry_len }) orelse return null;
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
    code.trap_pc = base + k.s.labelPos(k.trap_rax);
    return code;
}

/// The machine code of all functions of `m` in `s0`.
fn assemble(a: std.mem.Allocator, m: *const mod.Module, s0: Asm, total: usize) !Compiler {
    var k: Compiler = .{ .s = s0, .m = m, .func_labels = try a.alloc(Label, m.funcs.len), .a = a, .guarded = guard.active() };
    for (k.func_labels) |*l| l.* = try k.s.newLabel();
    for (&k.trap_labels) |*l| l.* = try k.s.newLabel();
    k.trap_rax = try k.s.newLabel();
    k.more = try k.s.newLabel();
    k.exit = try k.s.newLabel();
    const s = &k.s;
    // The entry: entry(ctx, code).
    for ([_]Reg{ .rbx, .rbp, .r12, .r13, .r14, .r15 }) |r| try s.push(r);
    try k.alu(.sub, true, RSP, .{ .imm = 8 });
    try k.movRR(true, RBX, RDI);
    try k.store(true, ctxM(off.saved_rsp), RSP);
    // The limit of the stack pointer: frame n (from 0) of this run has
    // rsp = saved_rsp - 16 (n + 1), and the interpreter traps when n is
    // above max_depth, so the limit is saved_rsp - 16 (max_depth + 1), or
    // the limit of the native stack when it is higher.
    try k.load(true, RAX, ctxM(off.max_depth));
    try k.enc(null, true, &.{0xC1}, 4, .{ .r = RAX }, false, &.{4}); // shl rax, 4
    try k.movRR(true, RCX, RSP);
    try k.alu(.sub, true, RCX, .{ .r = RAX });
    try k.alu(.sub, true, RCX, .{ .imm = 16 });
    try k.load(true, RAX, ctxM(off.rsp_limit));
    try k.alu(.cmp, true, RCX, .{ .r = RAX });
    try k.enc(null, true, &.{ 0x0F, 0x47 }, RAX, .{ .r = RCX }, false, &.{}); // cmova rax, rcx
    try k.store(true, ctxM(off.rsp_limit), RAX);
    try k.load(true, R12, ctxM(off.st_base));
    try k.alu(.add, true, R12, .{ .m = ctxM(off.frame_off) });
    try k.load(true, R13, ctxM(off.mem_base));
    try k.loadUnits();
    try s.callR(.rsi);
    try k.saveUnits(RAX);
    try k.movImm(RAX, 0);
    s.bind(k.exit);
    try k.alu(.add, true, RSP, .{ .imm = 8 });
    for ([_]Reg{ .r15, .r14, .r13, .r12, .rbp, .rbx }) |r| try s.pop(r);
    try s.ret();
    k.entry_len = s.buf.items.len;
    // Room for the code at once: about 12 bytes for each instruction.
    if (!s.fixed) try s.buf.ensureTotalCapacity(a, s.buf.items.len + 12 * total + 4096);
    for (m.funcs, 0..) |_, i| try k.function(i);
    try k.stubs();
    try s.finish();
    // The jump tables: the offset of each case from the table.
    for (k.tables.items) |t| {
        for (t.cases, 0..) |l, j| {
            const rel: i32 = @intCast(@as(i64, s.labelPos(l)) - t.at);
            std.mem.writeInt(i32, s.buf.items[t.at + 4 * j ..][0..4], rel, .little);
        }
    }
    return k;
}
