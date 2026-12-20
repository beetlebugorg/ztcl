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

const Asm = x64.Asm;
const Reg = x64.Reg;
const Label = x64.Label;
const Cond = x64.Cond;

/// x86-64 Linux and Windows: the systems where `src/jit/mem.zig` makes an
/// executable region for x86-64. On x86-64 macOS it makes none, so the
/// wasm engine interprets there.
pub const supported = builtin.cpu.arch == .x86_64 and (builtin.os.tag == .linux or builtin.os.tag == .windows);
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

const scratch_g = [_]u4{ RAX, RCX, RDX, R11 };
/// The registers of integer locals: rbp and r15 keep their values over a
/// call of a helper in Zig; the others do not.
const local_g = [_]u4{ RBP, R15, RSI, RDI, 8, 9, 10 };
const scratch_x = [_]u4{ 0, 1, 2, 3, 4, 5, 6, 7 };
const local_x = [_]u4{ 8, 9, 10, 11, 12, 13, 14, 15 };
const no_reg: u8 = 0xff;

fn neg(c: Cond) Cond {
    return @fromBackingInt(@intCast(@backingInt(c) ^ 1));
}

fn calleeSaved(r: u4) bool {
    return r == RBP or r == R15;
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

/// A value of the operand stack.
const Kind = enum(u8) { slot, gpr, xmm, imm, local };
const Loc = struct {
    k: Kind = .slot,
    r: u4 = 0,
    /// For `xmm`: the value is an f32, so its slot gets 4 bytes and zeros.
    f32: bool = false,
    /// For `imm`: the bits. For `local`: the index of the local.
    v: u64 = 0,
};

// ---- The compiler ----

const Compiler = struct {
    s: Asm,
    m: *const mod.Module,
    f: *const mod.Func = undefined,
    func_labels: []Label,
    trap_labels: [16]Label = undefined,
    trap_rax: Label = undefined,
    exit: Label = undefined,
    /// A label for each instruction that is a branch target, or null.
    targets: []?Label = &.{},
    tables: std.ArrayList(struct { at: u32, cases: []Label }) = .empty,
    a: std.mem.Allocator,
    /// The model of the slots of the frame; the entries from `nl` up to
    /// `h` are the operands.
    vs: []Loc = &.{},
    h: u32 = 0,
    nl: u32 = 0,
    /// The register of each local, or `no_reg`.
    lreg: []u8 = &.{},
    lfloat: []bool = &.{},
    lf32: []bool = &.{},
    /// The registers that the current instruction uses.
    pin_g: u16 = 0,
    pin_x: u16 = 0,
    /// For each register of a local: the end of the longest access of
    /// memory that passed its bounds check with the value of the register
    /// as the address, or 0. A memory only grows, so the check stays true
    /// until the local changes or a label joins other paths.
    chk: [16]u32 = @splat(0),
    /// The same for the constant addresses.
    chk_imm: u64 = 0,
    /// The count of the inline caches of call_indirect.
    n_ic: u32 = 0,
    /// When set, `enc` keeps the next instruction for `jcc`.
    fuse: bool = false,
    pend: [24]u8 = undefined,
    pend_n: usize = 0,
    /// The scratch registers: rax, rcx, rdx, r11, and the registers of
    /// locals that no local of the function uses.
    scratch_buf: [11]u4 = undefined,
    nscratch: usize = 0,

    // ---- Bytes ----

    fn enc(k: *Compiler, pfx: ?u8, w: bool, opc: []const u8, reg: u4, rm: RM, byte: bool, imm: []const u8) !void {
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

    fn emitPend(k: *Compiler) !void {
        const n = k.pend_n;
        k.pend_n = 0;
        try k.s.raw(k.pend[0..n]);
    }

    fn i32b(v: i32) [4]u8 {
        var b: [4]u8 = undefined;
        std.mem.writeInt(i32, &b, v, .little);
        return b;
    }

    fn movRR(k: *Compiler, w: bool, d: u4, r: u4) !void {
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

    fn alu(k: *Compiler, o: Alu, w: bool, d: u4, sv: Src) !void {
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

    fn setcc(k: *Compiler, c: Cond, d: u4) !void {
        try k.enc(null, false, &.{ 0x0F, 0x90 + @as(u8, @backingInt(c)) }, 0, .{ .r = d }, true, &.{});
    }

    fn movzx8(k: *Compiler, d: u4, r: u4) !void {
        try k.enc(null, false, &.{ 0x0F, 0xB6 }, d, .{ .r = r }, true, &.{});
    }

    /// An SSE instruction: `pfx 0F op` with an xmm in the reg field.
    fn sse(k: *Compiler, pfx: ?u8, w: bool, o: u8, d: u4, rm: RM) !void {
        try k.enc(pfx, w, &.{ 0x0F, o }, d, rm, false, &.{});
    }

    // ---- The model of the stack ----

    fn pinG(k: *Compiler, r: u4) void {
        k.pin_g |= @as(u16, 1) << r;
    }

    /// Frees a register that a flush used for one move.
    fn unpinG(k: *Compiler, r: u4) void {
        k.pin_g &= ~(@as(u16, 1) << r);
    }

    fn pinX(k: *Compiler, r: u4) void {
        k.pin_x |= @as(u16, 1) << r;
    }

    /// A free scratch register, pinned. With none free, the lowest
    /// operand in a scratch register goes to its slot.
    fn allocG(k: *Compiler) !u4 {
        var used: u16 = k.pin_g;
        for (k.vs[k.nl..k.h]) |e| {
            if (e.k == .gpr) used |= @as(u16, 1) << e.r;
        }
        for (k.scratch_buf[0..k.nscratch]) |r| if (used & (@as(u16, 1) << r) == 0) {
            k.pinG(r);
            return r;
        };
        var i = k.nl;
        while (i < k.h) : (i += 1) {
            const e = k.vs[i];
            if (e.k == .gpr and k.pin_g & (@as(u16, 1) << e.r) == 0) {
                try k.store(true, slotM(i), e.r);
                k.vs[i] = .{};
                k.pinG(e.r);
                return e.r;
            }
        }
        unreachable;
    }

    fn allocX(k: *Compiler) !u4 {
        var used: u16 = k.pin_x;
        for (k.vs[k.nl..k.h]) |e| {
            if (e.k == .xmm) used |= @as(u16, 1) << e.r;
        }
        for (scratch_x) |r| if (used & (@as(u16, 1) << r) == 0) {
            k.pinX(r);
            return r;
        };
        var i = k.nl;
        while (i < k.h) : (i += 1) {
            if (k.vs[i].k == .xmm and k.pin_x & (@as(u16, 1) << k.vs[i].r) == 0) {
                const r = k.vs[i].r;
                try k.flushAt(i);
                k.pinX(r);
                return r;
            }
        }
        unreachable;
    }

    /// Frees the scratch register `r`: its operand goes to its slot.
    fn evictG(k: *Compiler, r: u4) !void {
        var i = k.nl;
        while (i < k.h) : (i += 1) {
            if (k.vs[i].k == .gpr and k.vs[i].r == r) try k.flushAt(i);
        }
    }

    fn storeX(k: *Compiler, f32v: bool, m: M, x: u4) !void {
        if (f32v) {
            try k.sse(0xF3, false, 0x11, x, .{ .m = m });
            try k.enc(null, false, &.{0xC7}, 0, .{ .m = .{ .base = m.base, .index = m.index, .disp = m.disp + 4 } }, false, &i32b(0));
        } else {
            try k.sse(0xF2, false, 0x11, x, .{ .m = m });
        }
    }

    /// Writes the operand `i` to its slot.
    fn flushAt(k: *Compiler, i: u32) !void {
        const e = k.vs[i];
        switch (e.k) {
            .slot => return,
            .gpr => try k.store(true, slotM(i), e.r),
            .xmm => try k.storeX(e.f32, slotM(i), e.r),
            .imm => {
                const sv: i64 = @bitCast(e.v);
                if (sv >= std.math.minInt(i32) and sv <= std.math.maxInt(i32)) {
                    try k.enc(null, true, &.{0xC7}, 0, .{ .m = slotM(i) }, false, &i32b(@intCast(sv)));
                } else {
                    const r = try k.allocG();
                    try k.movImm(r, e.v);
                    try k.store(true, slotM(i), r);
                    k.unpinG(r);
                }
            },
            .local => {
                const l: u32 = @intCast(e.v);
                const lr = k.lreg[l];
                if (lr != no_reg) {
                    if (k.lfloat[l]) {
                        try k.storeX(k.lf32[l], slotM(i), @intCast(lr));
                    } else {
                        try k.store(true, slotM(i), @intCast(lr));
                    }
                } else {
                    const r = try k.allocG();
                    try k.load(true, r, slotM(l));
                    try k.store(true, slotM(i), r);
                    k.unpinG(r);
                }
            },
        }
        k.vs[i] = .{};
    }

    fn flushAll(k: *Compiler) !void {
        var i = k.nl;
        while (i < k.h) : (i += 1) try k.flushAt(i);
    }

    /// A register with the value of operand `i`, to read only. The entry
    /// stays where it is when it is in a register.
    fn toG(k: *Compiler, i: u32) !u4 {
        const e = k.vs[i];
        switch (e.k) {
            .gpr => {
                k.pinG(e.r);
                return e.r;
            },
            .local => {
                const l: u32 = @intCast(e.v);
                if (k.lreg[l] != no_reg and !k.lfloat[l]) return @intCast(k.lreg[l]);
            },
            else => {},
        }
        const r = try k.allocG();
        try k.valueTo(r, i);
        k.vs[i] = .{ .k = .gpr, .r = r };
        return r;
    }

    /// Loads the bits of operand `i` into the integer register `r`.
    fn valueTo(k: *Compiler, r: u4, i: u32) !void {
        const e = k.vs[i];
        switch (e.k) {
            .slot => try k.load(true, r, slotM(i)),
            .gpr => try k.movRR(true, r, e.r),
            .imm => try k.movImm(r, e.v),
            .xmm => try k.sse(0x66, !e.f32, 0x7E, e.r, .{ .r = r }),
            .local => {
                const l: u32 = @intCast(e.v);
                const lr = k.lreg[l];
                if (lr == no_reg) {
                    try k.load(true, r, slotM(l));
                } else if (k.lfloat[l]) {
                    try k.sse(0x66, !k.lf32[l], 0x7E, @intCast(lr), .{ .r = r });
                } else {
                    try k.movRR(true, r, @intCast(lr));
                }
            },
        }
    }

    /// A scratch register with the value of operand `i`, which the caller
    /// can change: the operand is used up.
    fn ownG(k: *Compiler, i: u32) !u4 {
        const e = k.vs[i];
        if (e.k == .gpr) {
            k.pinG(e.r);
            return e.r;
        }
        const r = try k.allocG();
        try k.valueTo(r, i);
        k.vs[i] = .{ .k = .gpr, .r = r };
        return r;
    }

    /// The operand `i` as the source of an integer instruction.
    /// The operand `i` of an instruction of 64 bits (`wide`) or 32 bits.
    /// A 32-bit instruction takes the low 32 bits of each constant.
    fn opndW(k: *Compiler, i: u32, wide: bool) !Src {
        const e = k.vs[i];
        if (!wide and e.k == .imm) return .{ .imm = @bitCast(@as(u32, @truncate(e.v))) };
        return k.opnd(i);
    }

    fn opnd(k: *Compiler, i: u32) !Src {
        const e = k.vs[i];
        switch (e.k) {
            .imm => {
                const sv: i64 = @bitCast(e.v);
                if (sv >= std.math.minInt(i32) and sv <= std.math.maxInt(i32)) return .{ .imm = @intCast(sv) };
            },
            .gpr => {
                k.pinG(e.r);
                return .{ .r = e.r };
            },
            .slot => return .{ .m = slotM(i) },
            .local => {
                const l: u32 = @intCast(e.v);
                const lr = k.lreg[l];
                if (lr == no_reg) return .{ .m = slotM(l) };
                if (!k.lfloat[l]) return .{ .r = @intCast(lr) };
            },
            .xmm => {},
        }
        return .{ .r = try k.toG(i) };
    }

    /// An integer source as a register or memory, with no immediate.
    fn opndRM(k: *Compiler, i: u32) !RM {
        return switch (try k.opnd(i)) {
            .r => |r| .{ .r = r },
            .m => |m| .{ .m = m },
            .imm => .{ .r = try k.toG(i) },
        };
    }

    /// An xmm register with the value of operand `i`, to read only.
    fn toX(k: *Compiler, i: u32, f32v: bool) !u4 {
        const e = k.vs[i];
        switch (e.k) {
            .xmm => {
                k.pinX(e.r);
                return e.r;
            },
            .local => {
                const l: u32 = @intCast(e.v);
                if (k.lreg[l] != no_reg and k.lfloat[l]) return @intCast(k.lreg[l]);
            },
            else => {},
        }
        return k.ownX(i, f32v);
    }

    fn ownX(k: *Compiler, i: u32, f32v: bool) !u4 {
        const e = k.vs[i];
        if (e.k == .xmm) {
            k.pinX(e.r);
            return e.r;
        }
        const x = try k.allocX();
        switch (e.k) {
            .slot => try k.sse(if (f32v) 0xF3 else 0xF2, false, 0x10, x, .{ .m = slotM(i) }),
            .local => {
                const l: u32 = @intCast(e.v);
                const lr = k.lreg[l];
                if (lr == no_reg) {
                    try k.sse(if (f32v) 0xF3 else 0xF2, false, 0x10, x, .{ .m = slotM(l) });
                } else if (k.lfloat[l]) {
                    try k.sse(null, false, 0x28, x, .{ .r = @intCast(lr) }); // movaps
                } else {
                    try k.sse(0x66, !f32v, 0x6E, x, .{ .r = @intCast(lr) });
                }
            },
            .imm => {
                if (e.v == 0) {
                    try k.sse(null, false, 0x57, x, .{ .r = x }); // xorps
                } else {
                    const r = try k.allocG();
                    try k.movImm(r, e.v);
                    try k.sse(0x66, !f32v, 0x6E, x, .{ .r = r });
                }
            },
            .gpr => try k.sse(0x66, !f32v, 0x6E, x, .{ .r = e.r }),
            .xmm => unreachable,
        }
        k.vs[i] = .{ .k = .xmm, .r = x, .f32 = f32v };
        return x;
    }

    /// The operand `i` as the source of an SSE instruction.
    fn opndX(k: *Compiler, i: u32, f32v: bool) !RM {
        const e = k.vs[i];
        switch (e.k) {
            .slot => return .{ .m = slotM(i) },
            .local => {
                const l: u32 = @intCast(e.v);
                if (k.lreg[l] == no_reg) return .{ .m = slotM(l) };
            },
            else => {},
        }
        return .{ .r = try k.toX(i, f32v) };
    }

    // ---- Locals over calls ----

    /// Writes the locals in registers to their slots: all of them before a
    /// wasm call, the ones that a helper can change before a helper.
    fn saveLocals(k: *Compiler, all: bool) !void {
        for (k.lreg, 0..) |lr, l| {
            if (lr == no_reg) continue;
            if (k.lfloat[l]) {
                try k.sse(0xF2, false, 0x11, @intCast(lr), .{ .m = slotM(@intCast(l)) });
            } else if (all or !calleeSaved(@intCast(lr))) {
                try k.store(true, slotM(@intCast(l)), @intCast(lr));
            }
        }
    }

    fn restoreLocals(k: *Compiler, all: bool) !void {
        for (k.lreg, 0..) |lr, l| {
            if (lr == no_reg) continue;
            if (k.lfloat[l]) {
                try k.sse(0xF2, false, 0x10, @intCast(lr), .{ .m = slotM(@intCast(l)) });
            } else if (all or !calleeSaved(@intCast(lr))) {
                try k.load(true, @intCast(lr), slotM(@intCast(l)));
            }
        }
    }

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
    fn helper(k: *Compiler, f: usize, ins: *const mod.Ins) !void {
        try k.flushAll();
        try k.saveLocals(false);
        try k.callHelperRaw(f, ins, k.h);
        try k.restoreLocals(false);
        try k.checkRax();
        k.clearFrom(k.h -| 3);
    }

    /// Marks the entries from `i` as in their slots, after a helper or a
    /// call wrote them.
    fn clearFrom(k: *Compiler, i: u32) void {
        const lo = @max(i, k.nl);
        const hi = @min(k.vs.len, @as(usize, k.h) + 2);
        if (lo < hi) @memset(k.vs[lo..hi], .{});
    }

    fn clearRange(k: *Compiler, from: u32, n: u32) void {
        const hi = @min(k.vs.len, @as(usize, from) + n);
        if (from < hi) @memset(k.vs[from..hi], .{});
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
        k.fuse = true;
        try k.alu(.sub, true, R14, .{ .imm = 1 });
        try k.jcc(.b, k.trap_labels[T.compute]);
    }

    // ---- Functions ----

    /// Picks the locals that live in registers: the most uses, where a use
    /// inside n loops counts 8^n times.
    fn pickLocals(k: *Compiler, f: *const mod.Func) !void {
        const n = f.nlocals;
        k.lreg = try k.a.alloc(u8, n);
        @memset(k.lreg, no_reg);
        k.lfloat = try k.a.alloc(bool, n);
        k.lf32 = try k.a.alloc(bool, n);
        const weight = try k.a.alloc(u64, n);
        @memset(weight, 0);
        for (0..n) |l| {
            const t = if (l < f.local_types.len) f.local_types[l] else mod.ValType.v128;
            k.lfloat[l] = t == .f32 or t == .f64;
            k.lf32[l] = t == .f32;
            if (t == .v128 or t == .exnref) weight[l] = 0;
        }
        // The loop depth of each instruction, from the backward branches.
        const depth = try k.a.alloc(i32, f.code.len + 1);
        @memset(depth, 0);
        for (f.code, 0..) |ins, pc| switch (ins.op) {
            mod.op.br, mod.op.br_if, mod.op.jz, mod.op.jmp => if (ins.a <= pc) {
                depth[ins.a] += 1;
                depth[pc + 1] -= 1;
            },
            else => {},
        };
        var d: i32 = 0;
        for (f.code, 0..) |ins, pc| {
            d += depth[pc];
            switch (ins.op) {
                0x20, 0x21, 0x22 => {
                    const l = ins.a;
                    const t = if (l < f.local_types.len) f.local_types[l] else mod.ValType.v128;
                    if (t == .v128 or t == .exnref) continue;
                    weight[l] +|= @as(u64, 1) << @intCast(3 * @min(d, 6));
                },
                else => {},
            }
        }
        // Greedy: the heaviest locals take the registers.
        var gi: usize = 0;
        var xi: usize = 0;
        while (gi < local_g.len or xi < local_x.len) {
            var best: ?usize = null;
            for (weight, 0..) |w, l| {
                if (w == 0) continue;
                if (k.lfloat[l] and xi >= local_x.len) continue;
                if (!k.lfloat[l] and gi >= local_g.len) continue;
                if (best == null or w > weight[best.?]) best = l;
            }
            const l = best orelse break;
            weight[l] = 0;
            if (k.lfloat[l]) {
                k.lreg[l] = local_x[xi];
                xi += 1;
            } else {
                k.lreg[l] = local_g[gi];
                gi += 1;
            }
        }
        @memcpy(k.scratch_buf[0..scratch_g.len], &scratch_g);
        k.nscratch = scratch_g.len;
        for (local_g[gi..]) |r| {
            k.scratch_buf[k.nscratch] = r;
            k.nscratch += 1;
        }
    }

    fn function(k: *Compiler, idx: usize) !void {
        const f = &k.m.funcs[idx];
        k.f = f;
        k.nl = f.nlocals;
        k.s.bind(k.func_labels[idx]);
        // Labels of the branch targets.
        k.targets = try k.a.alloc(?Label, f.code.len + 1);
        @memset(k.targets, null);
        for (f.code) |ins| switch (ins.op) {
            mod.op.br, mod.op.br_if, mod.op.jz, mod.op.jmp => k.targets[ins.a] = k.targets[ins.a] orelse try k.s.newLabel(),
            else => {},
        };
        for (f.targets) |t| k.targets[t.pc] = k.targets[t.pc] orelse try k.s.newLabel();
        k.vs = try k.a.alloc(Loc, f.max_height + 2);
        @memset(k.vs, .{});
        try k.pickLocals(f);
        k.h = k.nl;
        k.chk = @splat(0);
        k.chk_imm = 0;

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
                    if (k.lreg[f.nparams + i] == no_reg) try k.store(true, slotM(f.nparams + i), RAX);
                }
            } else {
                try k.lea(RDI, slotM(f.nparams));
                try k.movImm(RCX, n);
                try k.movImm(RAX, 0);
                try s.raw(&.{ 0xF3, 0x48, 0xAB });
            }
        }
        // The locals in registers.
        for (k.lreg, 0..) |lr, l| {
            if (lr == no_reg) continue;
            const r: u4 = @intCast(lr);
            if (l < f.nparams) {
                if (k.lfloat[l]) try k.sse(0xF2, false, 0x10, r, .{ .m = slotM(@intCast(l)) }) else try k.load(true, r, slotM(@intCast(l)));
            } else {
                if (k.lfloat[l]) try k.sse(null, false, 0x57, r, .{ .r = r }) else try k.movImm(r, 0);
            }
        }

        var dead = false;
        var pc: u32 = 0;
        while (pc < f.code.len) : (pc += 1) {
            if (k.targets[pc]) |l| {
                k.h = f.heights[pc];
                k.pin_g = 0;
                k.pin_x = 0;
                if (!dead) try k.flushAll();
                // A loop starts on 32 bytes, for the fetch of the decoder.
                if (f.code[pc].op == mod.op.tick) try s.alignTo(32);
                s.bind(l);
                dead = false;
                k.h = f.heights[pc];
                @memset(k.vs[k.nl..k.h], .{});
                k.chk = @splat(0);
                k.chk_imm = 0;
            } else if (dead) continue;
            k.h = f.heights[pc];
            k.pin_g = 0;
            k.pin_x = 0;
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
    /// operands below `k.h` go to their slots; the flags stay.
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
        const h = k.h;
        switch (ins.op) {
            0x00 => {
                try s.jmp(k.trap_labels[T.unreachable_]);
                return .{ .dead = true };
            },
            mod.op.tick => try k.tick(),
            mod.op.br => {
                try k.flushAll();
                try k.moveValues(h, @intCast(ins.b >> 32), @as(u32, @truncate(ins.b)));
                try k.jmpL(k.label(ins.a));
                return .{ .dead = true };
            },
            mod.op.br_if, mod.op.jz => {
                const r = try k.toG(h - 1);
                k.h = h - 1;
                try k.flushAll();
                k.fuse = true;
                try k.enc(null, false, &.{0x85}, r, .{ .r = r }, false, &.{});
                try k.condBranch(ins, .ne, h - 1);
            },
            mod.op.jmp => {
                try k.flushAll();
                try k.jmpL(k.label(ins.a));
                return .{ .dead = true };
            },
            mod.op.br_table => {
                const r = try k.toG(h - 1);
                k.h = h - 1;
                try k.flushAll();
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
                if (n > 1) try k.flushAll();
                var i: u32 = 0;
                while (i < n) : (i += 1) {
                    const from = h - n + i;
                    if (from == i) {
                        try k.flushAt(i);
                        continue;
                    }
                    const e = k.vs[from];
                    switch (e.k) {
                        .slot => {
                            try k.load(true, RAX, slotM(from));
                            try k.store(true, slotM(i), RAX);
                        },
                        else => {
                            // Through the slot of the result.
                            k.vs[i] = e;
                            const saved_h = k.h;
                            k.h = @max(k.h, i + 1);
                            try k.flushAt(i);
                            k.h = saved_h;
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
                    k.clearRange(h - @as(u32, @intCast(t.params.len)), @intCast(t.results.len));
                    return .{};
                }
                const callee = &k.m.funcs[ins.a - k.m.import_funcs];
                try k.flushAll();
                try k.saveLocals(true);
                try k.directCall(h - callee.nparams, null, k.func_labels[ins.a - k.m.import_funcs]);
                try k.restoreLocals(true);
                k.clearRange(h - callee.nparams, callee.nresults);
            },
            0x11 => {
                const np: u32 = @intCast(k.m.types[ins.a].params.len);
                try k.flushAll();
                try k.saveLocals(true);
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
                try k.restoreLocals(true);
                k.clearRange(h - 1 - np, @intCast(k.m.types[ins.a].results.len));
            },
            0x1a => {},
            0x1b => {
                // select: the bits of the first value when the i32 is not zero.
                const c = try k.toG(h - 1);
                const b = try k.opndRM(h - 2);
                const d = try k.ownG(h - 3);
                try k.enc(null, false, &.{0x85}, c, .{ .r = c }, false, &.{});
                try k.enc(null, true, &.{ 0x0F, 0x44 }, d, b, false, &.{}); // cmove
                k.vs[h - 3] = .{ .k = .gpr, .r = d };
            },
            0x20 => k.vs[h] = .{ .k = .local, .v = ins.a },
            0x21, 0x22 => try k.setLocal(ins.a, h - 1, ins.op == 0x22),
            0x23, 0x24 => {
                const g = try k.allocG();
                try k.load(true, g, ctxM(off.globals));
                try k.load(true, g, .{ .base = g, .disp = @intCast(8 * @as(i64, ins.a)) });
                const val: M = .{ .base = g, .disp = @offsetOf(exec.Global, "val") };
                if (ins.op == 0x23) {
                    const d = try k.allocG();
                    try k.load(true, d, val);
                    k.vs[h] = .{ .k = .gpr, .r = d };
                } else {
                    const v = try k.toG(h - 1);
                    try k.store(true, val, v);
                }
            },
            0x28...0x35 => try k.memLoad(ins, h),
            0x36...0x3e => try k.memStore(ins, h),
            0x41, 0x42, 0x43, 0x44 => k.vs[h] = .{ .k = .imm, .v = ins.b },
            0x45, 0x50 => {
                const wide = ins.op == 0x50;
                const r = try k.toG(h - 1);
                if (k.next(pc)) |nx| if (nx.op == mod.op.br_if or nx.op == mod.op.jz) {
                    k.h = h - 1;
                    try k.flushAll();
                    k.fuse = true;
                    try k.enc(null, wide, &.{0x85}, r, .{ .r = r }, false, &.{});
                    try k.condBranch(nx, .e, h - 1);
                    return .{ .skip = 1 };
                };
                const d = try k.allocG();
                try k.enc(null, wide, &.{0x85}, r, .{ .r = r }, false, &.{});
                try k.setBool(.e, d, h - 1);
            },
            0x46...0x4f, 0x51...0x5a => {
                const wide = ins.op >= 0x51;
                const i = ins.op - @as(u16, if (wide) 0x51 else 0x46);
                const conds = [_]Cond{ .e, .ne, .l, .b, .g, .a, .le, .be, .ge, .ae };
                const a = try k.toG(h - 2);
                const b = try k.opndW(h - 1, wide);
                if (k.next(pc)) |nx| if (nx.op == mod.op.br_if or nx.op == mod.op.jz) {
                    k.h = h - 2;
                    try k.flushAll();
                    k.fuse = true;
                    try k.alu(.cmp, wide, a, b);
                    try k.condBranch(nx, conds[i], h - 2);
                    return .{ .skip = 1 };
                };
                if (k.next(pc)) |nx| if (nx.op == 0x1b and h >= k.nl + 4) {
                    // select on the compare: a cmov, with no boolean.
                    const second = try k.opndRM(h - 3);
                    const d = try k.ownG(h - 4);
                    try k.alu(.cmp, wide, a, b);
                    try k.enc(null, true, &.{ 0x0F, 0x40 + @as(u8, @backingInt(neg(conds[i]))) }, d, second, false, &.{});
                    k.vs[h - 4] = .{ .k = .gpr, .r = d };
                    return .{ .skip = 1 };
                };
                const d = try k.allocG();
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
                        const x = try k.toX(if (swap) h - 1 else h - 2, f32v);
                        const y = try k.opndX(if (swap) h - 2 else h - 1, f32v);
                        k.h = h - 2;
                        try k.flushAll();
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
                const d = try k.allocG();
                const d2 = try k.allocG();
                // eq ne lt gt le ge
                switch (i) {
                    0, 1 => {
                        const a = try k.toX(h - 2, f32v);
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
                        const a = try k.toX(h - 2, f32v);
                        const b = try k.opndX(h - 1, f32v);
                        try k.sse(pfx, false, 0x2E, a, b);
                        try k.setcc(if (i == 3) .a else .ae, d);
                    },
                    else => {
                        const b = try k.toX(h - 1, f32v);
                        const a = try k.opndX(h - 2, f32v);
                        try k.sse(pfx, false, 0x2E, b, a);
                        try k.setcc(if (i == 2) .a else .ae, d);
                    },
                }
                try k.movzx8(d, d);
                k.vs[h - 2] = .{ .k = .gpr, .r = d };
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
                if (k.vs[ai].k != .gpr and k.vs[bi].k == .gpr) {
                    ai = h - 1;
                    bi = h - 2;
                }
                const b = try k.opndW(bi, wide);
                const d = try k.ownG(ai);
                switch (b) {
                    .imm => |v| try k.enc(null, wide, &.{0x69}, d, .{ .r = d }, false, &i32b(v)),
                    .r => |r| try k.enc(null, wide, &.{ 0x0F, 0xAF }, d, .{ .r = r }, false, &.{}),
                    .m => |m| try k.enc(null, wide, &.{ 0x0F, 0xAF }, d, .{ .m = m }, false, &.{}),
                }
                k.vs[h - 2] = .{ .k = .gpr, .r = d };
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
                const e = k.vs[h - 1];
                if (e.k == .imm) {
                    const d = try k.ownG(h - 2);
                    const amt: u8 = @truncate(e.v & @as(u64, if (wide) 63 else 31));
                    try k.enc(null, wide, &.{0xC1}, ext, .{ .r = d }, false, &.{amt});
                    k.vs[h - 2] = .{ .k = .gpr, .r = d };
                } else {
                    // The count goes in cl.
                    if (!(e.k == .gpr and e.r == RCX)) {
                        try k.evictG(RCX);
                        try k.valueTo(RCX, h - 1);
                        k.vs[h - 1] = .{ .k = .gpr, .r = RCX };
                    }
                    k.pinG(RCX);
                    if (k.vs[h - 2].k == .gpr and k.vs[h - 2].r == RCX) unreachable;
                    const d = try k.ownG(h - 2);
                    try k.enc(null, wide, &.{0xD3}, ext, .{ .r = d }, false, &.{});
                    k.vs[h - 2] = .{ .k = .gpr, .r = d };
                }
            },
            // clz, ctz
            0x67, 0x68, 0x79, 0x7a => {
                const wide = ins.op >= 0x79;
                const clz = ins.op == 0x67 or ins.op == 0x79;
                const a = try k.opndRM(h - 1);
                const d = try k.allocG();
                const t = try k.allocG();
                try k.enc(null, wide, &.{ 0x0F, if (clz) 0xBD else 0xBC }, d, a, false, &.{});
                const bits: u64 = if (wide) 64 else 32;
                try k.movImm(t, if (clz) 2 * bits - 1 else bits);
                try k.enc(null, wide, &.{ 0x0F, 0x44 }, d, .{ .r = t }, false, &.{}); // cmovz
                if (clz) try k.alu(.xor, wide, d, .{ .imm = @intCast(bits - 1) });
                k.vs[h - 1] = .{ .k = .gpr, .r = d };
            },
            // i32.wrap_i64
            0xa7 => {
                const e = k.vs[h - 1];
                if (e.k == .imm) {
                    k.vs[h - 1].v = e.v & 0xffff_ffff;
                } else {
                    const a = try k.opndRM(h - 1);
                    const d = try k.allocG();
                    try k.enc(null, false, &.{0x8B}, d, a, false, &.{});
                    k.vs[h - 1] = .{ .k = .gpr, .r = d };
                }
            },
            // i64.extend_i32_s, i64.extend32_s
            0xac, 0xc4 => {
                const a = try k.opndRM(h - 1);
                const d = try k.allocG();
                try k.enc(null, true, &.{0x63}, d, a, false, &.{});
                k.vs[h - 1] = .{ .k = .gpr, .r = d };
            },
            // i64.extend_i32_u: the i32 is zero-extended already. The
            // reinterpret instructions keep the bits.
            0xad, 0xbc, 0xbd, 0xbe, 0xbf => {},
            0xc0, 0xc1, 0xc2, 0xc3 => {
                const wide = ins.op >= 0xc2;
                const byte = ins.op == 0xc0 or ins.op == 0xc2;
                const a = try k.toG(h - 1);
                const d = try k.allocG();
                try k.enc(null, wide, &.{ 0x0F, if (byte) 0xBE else 0xBF }, d, .{ .r = a }, byte, &.{});
                k.vs[h - 1] = .{ .k = .gpr, .r = d };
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
                const d = try k.ownX(h - 2, f32v);
                try k.sse(if (f32v) 0xF3 else 0xF2, false, o, d, b);
                k.vs[h - 2] = .{ .k = .xmm, .r = d, .f32 = f32v };
            },
            // sqrt
            0x91, 0x9f => {
                const f32v = ins.op == 0x91;
                const a = try k.opndX(h - 1, f32v);
                const d = try k.allocX();
                if (f32v) try k.sse(null, false, 0x57, d, .{ .r = d });
                try k.sse(if (f32v) 0xF3 else 0xF2, false, 0x51, d, a);
                k.vs[h - 1] = .{ .k = .xmm, .r = d, .f32 = f32v };
            },
            // neg, abs: the sign bit.
            0x8b, 0x8c, 0x99, 0x9a => {
                const wide = ins.op >= 0x99;
                const negate = ins.op == 0x8c or ins.op == 0x9a;
                const d = try k.ownG(h - 1);
                const bit: u8 = if (wide) 63 else 31;
                try k.enc(null, wide, &.{ 0x0F, 0xBA }, if (negate) 7 else 6, .{ .r = d }, false, &.{bit});
                k.vs[h - 1] = .{ .k = .gpr, .r = d };
            },
            // f32.convert_i32_s, f32.convert_i64_s, f64.convert_i32_s, f64.convert_i64_s
            0xb2, 0xb4, 0xb7, 0xb9 => {
                const f32v = ins.op <= 0xb4;
                const wide = ins.op == 0xb4 or ins.op == 0xb9;
                const a = try k.opndRM(h - 1);
                const d = try k.allocX();
                try k.sse(null, false, 0x57, d, .{ .r = d });
                try k.sse(if (f32v) 0xF3 else 0xF2, wide, 0x2A, d, a);
                k.vs[h - 1] = .{ .k = .xmm, .r = d, .f32 = f32v };
            },
            // f32.demote_f64, f64.promote_f32
            0xb6, 0xbb => {
                const to32 = ins.op == 0xb6;
                const a = try k.opndX(h - 1, !to32);
                const d = try k.allocX();
                try k.sse(null, false, 0x57, d, .{ .r = d });
                try k.sse(if (to32) 0xF2 else 0xF3, false, 0x5A, d, a);
                k.vs[h - 1] = .{ .k = .xmm, .r = d, .f32 = to32 };
            },
            else => try k.helper(@intFromPtr(&rt.hSimple), ins),
        }
        return .{};
    }

    fn setBool(k: *Compiler, c: Cond, d: u4, at: u32) !void {
        try k.setcc(c, d);
        try k.movzx8(d, d);
        k.vs[at] = .{ .k = .gpr, .r = d };
    }

    /// Gives 1 when it did the `local.set` or `local.tee` after it too.
    fn binop(k: *Compiler, o: Alu, wide: bool, h: u32, pc: u32) !u32 {
        var ai = h - 2;
        var bi = h - 1;
        // A commutative operation takes the operand in a scratch register
        // as the destination.
        if (o != .sub and k.vs[ai].k != .gpr and k.vs[bi].k == .gpr) {
            ai = h - 1;
            bi = h - 2;
        }
        // A result that goes to a local in a register is made there.
        if (k.next(pc)) |nx| if ((nx.op == 0x21 or nx.op == 0x22) and k.lreg[nx.a] != no_reg and !k.lfloat[nx.a]) {
            const l = nx.a;
            const be = k.vs[bi];
            if (!(be.k == .local and be.v == l)) {
                var j = k.nl;
                while (j < h - 2) : (j += 1) {
                    if (k.vs[j].k == .local and k.vs[j].v == l) try k.flushAt(j);
                }
                const lr: u4 = @intCast(k.lreg[l]);
                const b = try k.opndW(bi, wide);
                try k.valueTo(lr, ai);
                try k.alu(o, wide, lr, b);
                k.chk[lr] = 0;
                if (nx.op == 0x22) k.vs[h - 2] = .{ .k = .local, .v = l };
                return 1;
            }
        };
        const b = try k.opndW(bi, wide);
        const d = try k.ownG(ai);
        try k.alu(o, wide, d, b);
        k.vs[h - 2] = .{ .k = .gpr, .r = d };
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
        try k.evictG(RAX);
        try k.evictG(RDX);
        k.pinG(RAX);
        k.pinG(RDX);
        var dv: u4 = undefined;
        const e = k.vs[h - 1];
        if (e.k == .local and k.lreg[@intCast(e.v)] != no_reg and !k.lfloat[@intCast(e.v)]) {
            dv = @intCast(k.lreg[@intCast(e.v)]);
        } else if (e.k == .gpr) {
            dv = e.r;
            k.pinG(dv);
        } else {
            dv = try k.allocG();
            try k.valueTo(dv, h - 1);
            k.vs[h - 1] = .{ .k = .gpr, .r = dv };
        }
        try k.valueTo(RAX, h - 2);
        k.vs[h - 2] = .{ .k = .gpr, .r = RAX };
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
        k.vs[h - 2] = .{ .k = .gpr, .r = res };
    }

    fn setLocal(k: *Compiler, l: u32, i: u32, tee: bool) !void {
        const e = k.vs[i];
        if (e.k == .local and e.v == l) return;
        // The operands that read the old value keep it.
        var j = k.nl;
        while (j < i) : (j += 1) {
            if (k.vs[j].k == .local and k.vs[j].v == l) try k.flushAt(j);
        }
        const lr = k.lreg[l];
        if (lr == no_reg) {
            switch (e.k) {
                .imm => {
                    const sv: i64 = @bitCast(e.v);
                    if (sv >= std.math.minInt(i32) and sv <= std.math.maxInt(i32)) {
                        try k.enc(null, true, &.{0xC7}, 0, .{ .m = slotM(l) }, false, &i32b(@intCast(sv)));
                    } else {
                        const r = try k.toG(i);
                        try k.store(true, slotM(l), r);
                    }
                },
                .xmm => try k.storeX(e.f32, slotM(l), e.r),
                else => {
                    const r = try k.toG(i);
                    try k.store(true, slotM(l), r);
                },
            }
        } else if (k.lfloat[l]) {
            const x: u4 = @intCast(lr);
            const f32v = k.lf32[l];
            switch (e.k) {
                .slot => try k.sse(if (f32v) 0xF3 else 0xF2, false, 0x10, x, .{ .m = slotM(i) }),
                .xmm => try k.sse(null, false, 0x28, x, .{ .r = e.r }),
                else => {
                    const r = try k.toG(i);
                    try k.sse(0x66, !f32v, 0x6E, x, .{ .r = r });
                },
            }
        } else {
            try k.valueTo(@intCast(lr), i);
            k.chk[lr] = 0;
        }
        if (tee) k.vs[i] = .{ .k = .local, .v = l };
    }

    /// The address of an access of `n` bytes after the bounds check: the
    /// memory operand, or null when the offset is too large.
    fn address(k: *Compiler, ins: *const mod.Ins, at: u32, n: u32) !?M {
        const end = ins.b + n;
        if (end > 0x7fff_ffff) return null;
        const e = k.vs[at];
        if (e.k == .imm) {
            const last = e.v + end;
            if (last <= 0x7fff_ffff) {
                if (last > k.chk_imm) {
                    k.fuse = true;
                    try k.enc(null, true, &.{0x81}, 7, .{ .m = ctxM(off.mem_len) }, false, &i32b(@intCast(last)));
                    try k.jcc(.b, k.trap_labels[T.oob]);
                    k.chk_imm = last;
                }
                return .{ .base = R13, .disp = @intCast(e.v + ins.b) };
            }
        }
        if (e.k == .local and k.lreg[@intCast(e.v)] != no_reg and !k.lfloat[@intCast(e.v)]) {
            const lr: u4 = @intCast(k.lreg[@intCast(e.v)]);
            if (k.chk[lr] < end) {
                const t = try k.allocG();
                try k.lea(t, .{ .base = lr, .disp = @intCast(end) });
                k.fuse = true;
                try k.alu(.cmp, true, t, .{ .m = ctxM(off.mem_len) });
                try k.jcc(.a, k.trap_labels[T.oob]);
                k.chk[lr] = @intCast(end);
            }
            return .{ .base = R13, .index = lr, .disp = @intCast(ins.b) };
        }
        const ar = try k.toG(at);
        const t = try k.allocG();
        try k.lea(t, .{ .base = ar, .disp = @intCast(end) });
        k.fuse = true;
        try k.alu(.cmp, true, t, .{ .m = ctxM(off.mem_len) });
        try k.jcc(.a, k.trap_labels[T.oob]);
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
            const x = try k.allocX();
            try k.sse(if (ins.op == 0x2a) 0xF3 else 0xF2, false, 0x10, x, .{ .m = m });
            k.vs[h - 1] = .{ .k = .xmm, .r = x, .f32 = ins.op == 0x2a };
            return;
        }
        const d = try k.allocG();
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
        k.vs[h - 1] = .{ .k = .gpr, .r = d };
    }

    fn memStore(k: *Compiler, ins: *const mod.Ins, h: u32) !void {
        const n: u32 = switch (ins.op) {
            0x36, 0x38, 0x3e => 4,
            0x37, 0x39 => 8,
            0x3a, 0x3c => 1,
            else => 2,
        };
        const e = k.vs[h - 1];
        // The value first, so that the address keeps its register.
        var v: ?u4 = null;
        var x: ?u4 = null;
        var imm: ?i32 = null;
        switch (e.k) {
            .imm => {
                const sv: i64 = @bitCast(e.v);
                if (n < 8 or (sv >= std.math.minInt(i32) and sv <= std.math.maxInt(i32))) imm = @truncate(sv) else v = try k.toG(h - 1);
            },
            .xmm => if (n >= 4) {
                x = e.r;
            } else {
                v = try k.toG(h - 1);
            },
            .local => {
                const l: u32 = @intCast(e.v);
                if (k.lreg[l] != no_reg and k.lfloat[l] and (n == 8) == !k.lf32[l]) x = @intCast(k.lreg[l]) else v = try k.toG(h - 1);
            },
            else => v = try k.toG(h - 1),
        }
        if (x) |r| k.pinX(r);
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
        s.bind(k.trap_rax);
        try k.saveUnits(RCX);
        try k.load(true, RSP, ctxM(off.saved_rsp));
        try s.jmp(k.exit);
    }
};

/// The machine code of the last compile, for `wasm-bench -dump`.
pub var last_code: []const u8 = &.{};

/// Compiles all functions of `m`. Gives null when the region is full.
pub fn compile(gpa: std.mem.Allocator, m: *const mod.Module) !?*Code {
    // The interpreter runs a module with tail calls.
    if (m.features.tail_call or m.features.simd or m.features.multi_memory or m.features.memory64 or m.features.typed_refs or m.features.gc or m.features.threads or m.features.stack_switching) return null;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var k: Compiler = .{ .s = Asm.init(a), .m = m, .func_labels = try a.alloc(Label, m.funcs.len), .a = a };
    for (k.func_labels) |*l| l.* = try k.s.newLabel();
    for (&k.trap_labels) |*l| l.* = try k.s.newLabel();
    k.trap_rax = try k.s.newLabel();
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
    // Room for the code at once: about 12 bytes for each instruction.
    var total: usize = 0;
    for (m.funcs) |f| total += f.code.len;
    try s.buf.ensureTotalCapacity(a, s.buf.items.len + 12 * total + 4096);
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
    const placed = rt.region().append(s.bytes()) orelse return null;
    last_code = placed;
    const base = @intFromPtr(placed.ptr);
    const code = try gpa.create(Code);
    errdefer gpa.destroy(code);
    code.funcs = try gpa.alloc(usize, m.funcs.len);
    for (code.funcs, k.func_labels) |*f, l| f.* = base + s.labelPos(l);
    code.entry = @ptrFromInt(base);
    code.n_ic = k.n_ic;
    return code;
}
