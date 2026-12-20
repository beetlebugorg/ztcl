//! The JIT tier of the wasm engine on arm64 (AAPCS64), on macOS and Linux.
//!
//! The same design as `jit_x64.zig`, with the encoders of `jit/a64.zig`
//! and the runtime of `jit_rt.zig`: the compiler writes the machine code
//! of all the functions of a module into one buffer in the executable
//! region; the code keeps the frame layout of the interpreter (the
//! 64-bit slots of `Store.stack`); a wasm call to a function of the same
//! instance is a native `bl`; and the instructions that this file does
//! not write go to `rt.hSimple`, which runs the code of `exec.zig`. So
//! the two tiers give the same results, traps, and NaN bits.
//!
//! This stage writes the integer core: the control flow, the calls, the
//! locals and the globals, the loads and the stores, the constants, the
//! compares, and the integer arithmetic, logic, shifts, and rotates. The
//! instructions of floats, conversions, bulk memory, and the rest go to
//! the helper.
//!
//! Exact limits, as on x86-64: a function uses one compute unit at its
//! entry and a `tick` one at each loop start; the depth of calls has the
//! maximum of the interpreter; a memory access checks its bounds against
//! the length of memory 0 before the access. A frame of a function is 16
//! bytes (x29, x30) and a call adds 16 more (x21), so the native stack
//! limit of `rt.run` holds as on x86-64.
//!
//! Registers: x19 holds the `Ctx` of the run, x20 the address of the
//! frame, x21 the offset of the frame in the stack (the stack can move
//! when it grows), x22 and x23 the address and the length of memory 0.
//! x9 to x15 are scratch; x16 and x17 are the temporaries of the
//! encoders of large offsets, and x18 is the platform register.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const a64 = @import("../jit/a64.zig");
const mod = @import("module.zig");
const exec = @import("exec.zig");
const rt = @import("jit_rt.zig");

const Asm = a64.Asm;
const Reg = a64.Reg;
const Label = a64.Label;
const Cond = a64.Cond;
const off = rt.off;
const T = rt.T;
const Code = rt.Code;

/// arm64 macOS and Linux, where `src/jit/mem.zig` makes an executable
/// region for arm64. iOS forbids code made at run time, so the engine
/// interprets there.
pub const supported = builtin.cpu.arch == .aarch64 and (builtin.os.tag == .macos or builtin.os.tag == .linux);

const ctx: Reg = .x19;
const frame: Reg = .x20;
const frame_off: Reg = .x21;
const mem_base: Reg = .x22;
const mem_len: Reg = .x23;

const Compiler = struct {
    s: Asm,
    m: *const mod.Module,
    f: *const mod.Func = undefined,
    func_labels: []Label,
    trap_labels: [16]Label = undefined,
    trap_x0: Label = undefined,
    exit: Label = undefined,
    targets: []?Label = &.{},
    a: std.mem.Allocator,

    fn ldSlot(k: *Compiler, r: Reg, h: i64) !void {
        try k.s.ldr(r, frame, 8 * h);
    }

    fn ldSlotW(k: *Compiler, r: Reg, h: i64) !void {
        try k.s.ldrW(r, frame, 8 * h);
    }

    fn stSlot(k: *Compiler, r: Reg, h: i64) !void {
        try k.s.str(r, frame, 8 * h);
    }

    fn ldCtx(k: *Compiler, r: Reg, o: usize) !void {
        try k.s.ldr(r, ctx, @intCast(o));
    }

    /// The state after a helper or a call: the frame and the memory.
    fn reload(k: *Compiler) !void {
        try k.ldCtx(frame, off.st_base);
        try k.s.opR(.add, frame, frame, frame_off, .lsl, 0);
        try k.ldCtx(mem_base, off.mem_base);
        try k.ldCtx(mem_len, off.mem_len);
    }

    fn callHelper(k: *Compiler, f: usize, ins: ?*const mod.Ins, h: u64) !void {
        const s = &k.s;
        try s.movRR(.x0, ctx);
        try s.movRR(.x1, frame_off);
        if (ins) |p| try s.movImm(.x2, @bitCast(@as(u64, @intFromPtr(p)))) else try s.movImm(.x2, @intCast(h));
        try s.movImm(.x3, @intCast(h));
        try s.movImm(.x9, @bitCast(@as(u64, f)));
        try s.blr(.x9);
        try k.reload();
    }

    fn checkX0(k: *Compiler) !void {
        try k.s.cbnz(.x0, k.trap_x0);
    }

    fn label(k: *Compiler, pc: u32) Label {
        return k.targets[pc].?;
    }

    /// Moves `arity` slots from below `h` to `height`.
    fn moveValues(k: *Compiler, h: i64, arity: i64, height: i64) !void {
        if (h - arity == height) return;
        var i: i64 = 0;
        while (i < arity) : (i += 1) {
            try k.ldSlot(.x9, h - arity + i);
            try k.stSlot(.x9, height + i);
        }
    }

    /// One compute unit; a count below zero traps. The count stores its
    /// new value before the branch, as on x86-64.
    fn tick(k: *Compiler) !void {
        const s = &k.s;
        try k.ldCtx(.x10, off.units);
        try s.ldr(.x9, .x10, 0);
        try s.subsI(.x9, .x9, 1, false);
        try s.str(.x9, .x10, 0);
        try s.bcond(.lo, k.trap_labels[T.compute]);
    }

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

        try s.stpPre(.x29, .x30, .sp, -16);
        try k.tick();
        // The depth: the interpreter traps when the callers fill the frames.
        try k.ldCtx(.x9, off.depth);
        try k.ldCtx(.x10, off.max_depth);
        try s.cmpR(.x9, .x10, .lsl, 0);
        try s.bcond(.hi, k.trap_labels[T.stack]);
        try s.addI(.x9, .x9, 1, false);
        try s.str(.x9, ctx, @intCast(off.depth));
        try s.movRR(.x9, .sp);
        try k.ldCtx(.x10, off.rsp_limit);
        try s.cmpR(.x9, .x10, .lsl, 0);
        try s.bcond(.lo, k.trap_labels[T.stack]);
        // Room on the value stack.
        const ok = try s.newLabel();
        try s.addImm(.x9, frame, 8 * @as(i64, f.max_height));
        try k.ldCtx(.x10, off.st_end);
        try s.cmpR(.x9, .x10, .lsl, 0);
        try s.bcond(.ls, ok);
        try k.callHelper(@intFromPtr(&rt.hGrow), null, f.max_height);
        try k.checkX0();
        s.bind(ok);
        // The declared locals are zero.
        var i: u32 = f.nparams;
        while (i < f.nlocals) : (i += 1) try k.stSlot(.zr, i);
        for (f.code, 0..) |*ins, pc| {
            if (k.targets[pc]) |l| s.bind(l);
            try k.instruction(ins, f.heights[pc]);
        }
        if (k.targets[f.code.len]) |l| s.bind(l);
    }

    fn helper(k: *Compiler, ins: *const mod.Ins, h: u32) !void {
        try k.callHelper(@intFromPtr(&rt.hSimple), ins, h);
        try k.checkX0();
    }

    fn instruction(k: *Compiler, ins: *const mod.Ins, h: u32) !void {
        const s = &k.s;
        const hi: i64 = h;
        switch (ins.op) {
            0x00 => try s.b(k.trap_labels[T.unreachable_]),
            mod.op.tick => try k.tick(),
            mod.op.br => {
                try k.moveValues(hi, @intCast(ins.b >> 32), @as(u32, @truncate(ins.b)));
                try s.b(k.label(ins.a));
            },
            mod.op.br_if => {
                const skip = try s.newLabel();
                try k.ldSlotW(.x9, hi - 1);
                try s.cbzW(.x9, skip);
                try k.moveValues(hi - 1, @intCast(ins.b >> 32), @as(u32, @truncate(ins.b)));
                try s.b(k.label(ins.a));
                s.bind(skip);
            },
            mod.op.jz => {
                try k.ldSlotW(.x9, hi - 1);
                try s.cbzW(.x9, k.label(ins.a));
            },
            mod.op.jmp => try s.b(k.label(ins.a)),
            mod.op.br_table => {
                const n: u32 = @intCast(ins.b);
                const cases = try k.a.alloc(Label, n);
                for (cases) |*l| l.* = try s.newLabel();
                const table = try s.newLabel();
                // The index, with the last case for each index past it.
                try k.ldSlotW(.x9, hi - 1);
                try s.movImm(.x10, @intCast(n - 1));
                try s.cmpWR(.x9, .x10);
                try s.csel(false, .x9, .x10, .x9, .hi);
                try s.adr(.x10, table);
                try s.opR(.add, .x10, .x10, .x9, .lsl, 2);
                try s.br(.x10);
                s.bind(table);
                for (cases) |l| try s.b(l);
                for (cases, 0..) |l, j| {
                    const t = k.f.targets[ins.a + j];
                    s.bind(l);
                    try k.moveValues(hi - 1, t.arity, t.height);
                    try s.b(k.label(t.pc));
                }
            },
            mod.op.ret => {
                const n: i64 = k.f.nresults;
                var i: i64 = 0;
                if (hi - n != 0) while (i < n) : (i += 1) {
                    try k.ldSlot(.x9, hi - n + i);
                    try k.stSlot(.x9, i);
                };
                try k.ldCtx(.x9, off.depth);
                try s.subI(.x9, .x9, 1, false);
                try s.str(.x9, ctx, @intCast(off.depth));
                try s.ldpPost(.x29, .x30, .sp, 16);
                try s.ret();
            },
            0x10 => {
                if (ins.a < k.m.import_funcs) {
                    try k.callHelper(@intFromPtr(&rt.hCall), ins, h);
                    return k.checkX0();
                }
                const callee = &k.m.funcs[ins.a - k.m.import_funcs];
                try k.directCall(hi - callee.nparams, null, k.func_labels[ins.a - k.m.import_funcs]);
            },
            0x11 => {
                const np: i64 = @intCast(k.m.types[ins.a].params.len);
                try k.callHelper(@intFromPtr(&rt.hIndirect), ins, h);
                const done = try s.newLabel();
                const direct = try s.newLabel();
                try s.cmpI(.x0, 64);
                try s.bcond(.hs, direct);
                try k.checkX0();
                try s.b(done);
                s.bind(direct);
                try s.movRR(.x8, .x0);
                try k.directCall(hi - 1 - np, .x8, null);
                s.bind(done);
            },
            0x1a => {},
            0x1b => {
                const keep = try s.newLabel();
                try k.ldSlotW(.x9, hi - 1);
                try s.cbnzW(.x9, keep);
                try k.ldSlot(.x9, hi - 2);
                try k.stSlot(.x9, hi - 3);
                s.bind(keep);
            },
            0x20 => {
                try k.ldSlot(.x9, ins.a);
                try k.stSlot(.x9, hi);
            },
            0x21, 0x22 => {
                try k.ldSlot(.x9, hi - 1);
                try k.stSlot(.x9, ins.a);
            },
            0x23, 0x24 => {
                try k.ldCtx(.x10, off.globals);
                try s.ldr(.x10, .x10, 8 * @as(i64, ins.a));
                const val: i64 = @offsetOf(exec.Global, "val");
                if (ins.op == 0x23) {
                    try s.ldr(.x9, .x10, val);
                    try k.stSlot(.x9, hi);
                } else {
                    try k.ldSlot(.x9, hi - 1);
                    try s.str(.x9, .x10, val);
                }
            },
            0x28...0x35 => try k.load(ins, hi),
            0x36...0x3e => try k.store(ins, hi),
            0x41, 0x42 => {
                try s.movImm(.x9, @bitCast(@as(u64, ins.b)));
                try k.stSlot(.x9, hi);
            },
            0x45 => {
                try k.ldSlotW(.x9, hi - 1);
                try s.cmpWI(.x9, 0);
                try s.cset(.x9, .eq);
                try k.stSlot(.x9, hi - 1);
            },
            0x50 => {
                try k.ldSlot(.x9, hi - 1);
                try s.cmpI(.x9, 0);
                try s.cset(.x9, .eq);
                try k.stSlot(.x9, hi - 1);
            },
            0x46...0x4f, 0x51...0x5a => {
                const wide = ins.op >= 0x51;
                const i = ins.op - @as(u16, if (wide) 0x51 else 0x46);
                // eq, ne, lt_s, lt_u, gt_s, gt_u, le_s, le_u, ge_s, ge_u.
                const conds = [_]Cond{ .eq, .ne, .lt, .lo, .gt, .hi, .le, .ls, .ge, .hs };
                if (wide) {
                    try k.ldSlot(.x9, hi - 2);
                    try k.ldSlot(.x10, hi - 1);
                    try s.cmpR(.x9, .x10, .lsl, 0);
                } else {
                    try k.ldSlotW(.x9, hi - 2);
                    try k.ldSlotW(.x10, hi - 1);
                    try s.cmpWR(.x9, .x10);
                }
                try s.cset(.x9, conds[i]);
                try k.stSlot(.x9, hi - 2);
            },
            0x6a, 0x6b, 0x71, 0x72, 0x73, 0x7c, 0x7d, 0x83, 0x84, 0x85 => {
                const wide = ins.op >= 0x7c;
                const op: a64.Op = switch (ins.op) {
                    0x6a, 0x7c => .add,
                    0x6b, 0x7d => .sub,
                    0x71, 0x83 => .@"and",
                    0x72, 0x84 => .orr,
                    else => .eor,
                };
                try k.ldSlot(.x9, hi - 2);
                try k.ldSlot(.x10, hi - 1);
                if (wide) try s.opR(op, .x9, .x9, .x10, .lsl, 0) else try s.opRW(op, .x9, .x9, .x10);
                try k.stSlot(.x9, hi - 2);
            },
            0x6c, 0x7e => {
                try k.ldSlot(.x9, hi - 2);
                try k.ldSlot(.x10, hi - 1);
                if (ins.op == 0x7e) try s.mul(.x9, .x9, .x10) else try s.mulW(.x9, .x9, .x10);
                try k.stSlot(.x9, hi - 2);
            },
            0x74, 0x75, 0x76, 0x77, 0x78, 0x86, 0x87, 0x88, 0x89, 0x8a => {
                const wide = ins.op >= 0x86;
                const i = ins.op - @as(u16, if (wide) 0x86 else 0x74);
                try k.ldSlot(.x9, hi - 2);
                try k.ldSlot(.x10, hi - 1);
                // shl, shr_s, shr_u, rotl (a rotate right by the negated
                // count), rotr. The count is modulo the width.
                const op: a64.ShiftOp = switch (i) {
                    0 => .lslv,
                    1 => .asrv,
                    2 => .lsrv,
                    else => .rorv,
                };
                if (i == 3) {
                    if (wide) try s.opR(.sub, .x10, .zr, .x10, .lsl, 0) else try s.opRW(.sub, .x10, .zr, .x10);
                }
                try s.shiftR(op, wide, .x9, .x9, .x10);
                try k.stSlot(.x9, hi - 2);
            },
            else => try k.helper(ins, h),
        }
    }

    /// The address of an access of `n` bytes in x9, after the bounds check.
    fn address(k: *Compiler, ins: *const mod.Ins, at: i64, n: u32) !bool {
        const end = ins.b + n;
        if (end > 0x7fff_ffff) return false;
        const s = &k.s;
        try k.ldSlotW(.x9, at);
        try s.addImm(.x10, .x9, @intCast(end));
        try s.cmpR(.x10, mem_len, .lsl, 0);
        try s.bcond(.hi, k.trap_labels[T.oob]);
        try s.opR(.add, .x9, mem_base, .x9, .lsl, 0);
        if (ins.b != 0) try s.addImm(.x9, .x9, @intCast(ins.b));
        return true;
    }

    fn load(k: *Compiler, ins: *const mod.Ins, hi: i64) !void {
        const n: u32 = switch (ins.op) {
            0x28, 0x2a, 0x34, 0x35 => 4,
            0x29, 0x2b => 8,
            0x2c, 0x2d, 0x30, 0x31 => 1,
            else => 2,
        };
        if (!try k.address(ins, hi - 1, n)) return k.helper(ins, @intCast(hi));
        // The i32 forms zero the high half of the slot, as the interpreter.
        const op: a64.MemOp = switch (ins.op) {
            0x28, 0x2a, 0x35 => .ldr_w,
            0x29, 0x2b => .ldr_x,
            0x2c => .ldrsb_w,
            0x2d, 0x31 => .ldrb,
            0x2e => .ldrsh_w,
            0x2f, 0x33 => .ldrh,
            0x30 => .ldrsb_x,
            0x32 => .ldrsh_x,
            0x34 => .ldrsw,
            else => unreachable,
        };
        try k.s.memR(op, .x9, .x9, .zr);
        try k.stSlot(.x9, hi - 1);
    }

    fn store(k: *Compiler, ins: *const mod.Ins, hi: i64) !void {
        const n: u32 = switch (ins.op) {
            0x36, 0x38, 0x3e => 4,
            0x37, 0x39 => 8,
            0x3a, 0x3c => 1,
            else => 2,
        };
        if (!try k.address(ins, hi - 2, n)) return k.helper(ins, @intCast(hi));
        try k.ldSlot(.x10, hi - 1);
        const op: a64.MemOp = switch (n) {
            4 => .str_w,
            8 => .str_x,
            1 => .strb,
            else => .strh,
        };
        try k.s.memR(op, .x10, .x9, .zr);
    }

    /// A call with the arguments from slot `base`: to a label, or to the
    /// address in a register.
    fn directCall(k: *Compiler, base: i64, reg: ?Reg, l: ?Label) !void {
        const s = &k.s;
        try s.stpPre(frame_off, .zr, .sp, -16);
        try s.addImm(frame_off, frame_off, 8 * base);
        try s.addImm(frame, frame, 8 * base);
        if (reg) |r| try s.blr(r) else try s.bl(l.?);
        try s.ldpPost(frame_off, .x9, .sp, 16);
        try k.reload();
    }

    fn stubs(k: *Compiler) !void {
        const s = &k.s;
        for (&k.trap_labels, 0..) |l, code| {
            s.bind(l);
            if (code == T.compute) {
                // The count wrapped below zero: it is zero.
                try k.ldCtx(.x9, off.units);
                try s.str(.zr, .x9, 0);
            }
            try s.movImm(.x0, @intCast(code));
            try s.b(k.trap_x0);
        }
        s.bind(k.trap_x0);
        try k.ldCtx(.x9, off.saved_rsp);
        try s.movRR(.sp, .x9);
        try s.b(k.exit);
    }
};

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
    k.trap_x0 = try k.s.newLabel();
    k.exit = try k.s.newLabel();
    const s = &k.s;
    // The entry: entry(ctx, code), with the registers of the callee saved.
    try s.stpPre(.x29, .x30, .sp, -16);
    try s.stpPre(ctx, frame, .sp, -16);
    try s.stpPre(frame_off, mem_base, .sp, -16);
    try s.stpPre(mem_len, .x24, .sp, -16);
    try s.movRR(ctx, .x0);
    try s.movRR(.x9, .sp);
    try s.str(.x9, ctx, @intCast(off.saved_rsp));
    try k.ldCtx(frame_off, off.frame_off);
    try k.reload();
    try s.blr(.x1);
    try s.movImm(.x0, 0);
    s.bind(k.exit);
    try s.ldpPost(mem_len, .x24, .sp, 16);
    try s.ldpPost(frame_off, mem_base, .sp, 16);
    try s.ldpPost(ctx, frame, .sp, 16);
    try s.ldpPost(.x29, .x30, .sp, 16);
    try s.ret();
    for (m.funcs, 0..) |_, i| try k.function(i);
    try k.stubs();
    try s.finish();
    const placed = rt.region().append(s.bytes()) orelse return null;
    const base = @intFromPtr(placed.ptr);
    const code = try gpa.create(Code);
    errdefer gpa.destroy(code);
    code.funcs = try gpa.alloc(usize, m.funcs.len);
    for (code.funcs, k.func_labels) |*f, l| f.* = base + s.labelPos(l);
    code.entry = @ptrFromInt(base);
    return code;
}
