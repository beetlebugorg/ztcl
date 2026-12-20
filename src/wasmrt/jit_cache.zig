//! The cache of registers of the wasm JIT, for each target.
//!
//! The JIT compiles a function in one pass and keeps a model of the slots
//! of its frame. Each entry of the operand stack is in its slot, in an
//! integer register, in a float register, a constant, or a copy of a
//! local. The hot locals live in registers for the whole function: a use
//! inside n loops counts 8^n times, and the heaviest locals take the
//! registers. The operands go to their slots only where the code needs
//! them there: at a label, a branch, a helper, or a call.
//!
//! This file has no machine code. `Cache(B, R)` is a field `rc` of the
//! compiler `B` of a target, and it calls these functions of `B` to move
//! values (R is the type of a register number):
//!
//! - `ldG(r, slot)`, `stG(slot, r)`, `movG(d, s)`, `immG(r, bits)`:
//!   the integer registers, 64 bits.
//! - `stImm(slot, bits) !bool`: a constant into a slot with no register,
//!   or false.
//! - `ldX(f32, x, slot)`, `stX(f32, slot, x)`, `movX(d, s)`, `zeroX(x)`:
//!   the float registers. An f32 in a slot has its 4 bytes and zeros.
//! - `xToG(f32, r, x)`, `gToX(f32, x, r)`: the bits between the two.
//! - `ldV(x, slot)`, `stV(slot, x)`: a v128 between a vector register
//!   and its two slots.
//!
//! A v128 operand takes two entries of the model: the first is in its
//! slots or in a vector register (`wide`), and the second is always
//! `slot`, so a flush of the first writes both slots. A v128 local can
//! live in a float register (`lwide`); a call and a helper save it, as a
//! platform keeps at most the low 64 bits of a vector register.
//!
//! And these declarations of `B`: `local_g` and `local_x` (the registers
//! of locals, in their order of use), `scratch_g` and `scratch_x` (the
//! scratch registers), and `calleeSaved(r)` (a register that a call of
//! the platform keeps).
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const mod = @import("module.zig");

pub const no_reg: u8 = 0xff;

/// Where a value of the operand stack is.
pub const Kind = enum(u8) { slot, gpr, xmm, imm, local };

pub fn Loc(comptime R: type) type {
    return struct {
        k: Kind = .slot,
        r: R = 0,
        /// For `xmm`: the value is an f32, so its slot gets 4 bytes and
        /// zeros.
        f32: bool = false,
        /// For `xmm`: the register holds a v128, which fills two slots.
        wide: bool = false,
        /// For `imm`: the bits. For `local`: the index of the local.
        v: u64 = 0,
    };
}

/// The weight of each use of a local inside `d` loops.
fn weightAt(d: i32) u64 {
    // The depth is cast to u6 first: `@min` with a comptime 6 gives a u3,
    // and `3 *` a u3 overflows at a depth of 3.
    const n: u6 = @intCast(@min(@max(d, 0), 6));
    return @as(u64, 1) << (3 * n);
}

test "the weight of a local grows 8 times for each loop, up to 6 loops" {
    try std.testing.expectEqual(@as(u64, 1), weightAt(-1));
    try std.testing.expectEqual(@as(u64, 1), weightAt(0));
    try std.testing.expectEqual(@as(u64, 512), weightAt(3));
    try std.testing.expectEqual(@as(u64, 1) << 18, weightAt(6));
    try std.testing.expectEqual(@as(u64, 1) << 18, weightAt(40));
}

fn isFloat(t: mod.ValType) bool {
    return t == .f32 or t == .f64;
}

fn inRegister(t: mod.ValType) bool {
    return t == .i32 or t == .i64 or t == .f32 or t == .f64 or t == .funcref or t == .externref;
}

pub fn Cache(comptime B: type, comptime R: type) type {
    return struct {
        const Self = @This();
        pub const L = Loc(R);

        /// The model of the slots of the frame; the entries from `nl` up
        /// to `h` are the operands.
        vs: []L = &.{},
        h: u32 = 0,
        nl: u32 = 0,
        /// The register of each local, or `no_reg`.
        lreg: []u8 = &.{},
        lfloat: []bool = &.{},
        lf32: []bool = &.{},
        /// The first slot of a v128 local.
        lwide: []bool = &.{},
        /// The registers that the current instruction uses.
        pin_g: u32 = 0,
        pin_x: u32 = 0,
        /// For each register of a local: the end of the longest access of
        /// memory that passed its bounds check with the value of the
        /// register as the address, or 0. A memory only grows, so the
        /// check stays true until the local changes or a label joins
        /// other paths.
        chk: [32]u32 = @splat(0),
        /// The same for the constant addresses.
        chk_imm: u64 = 0,
        /// The scratch registers: those of the target, and the registers
        /// of locals that no local of the function uses.
        scratch_buf: [32]R = undefined,
        nscratch: usize = 0,

        fn be(c: *Self) *B {
            return @alignCast(@fieldParentPtr("rc", c));
        }

        fn bit(r: R) u32 {
            return @as(u32, 1) << r;
        }

        pub fn pinG(c: *Self, r: R) void {
            c.pin_g |= bit(r);
        }

        /// Frees a register that a flush used for one move.
        pub fn unpinG(c: *Self, r: R) void {
            c.pin_g &= ~bit(r);
        }

        pub fn pinX(c: *Self, r: R) void {
            c.pin_x |= bit(r);
        }

        /// Starts a function: the model with all values in their slots.
        pub fn begin(c: *Self, a: std.mem.Allocator, f: *const mod.Func) !void {
            c.nl = f.nlocals;
            c.vs = try a.alloc(L, f.max_height + 2);
            @memset(c.vs, .{});
            try c.pickLocals(a, f);
            c.h = c.nl;
            c.resetChecks();
        }

        pub fn resetChecks(c: *Self) void {
            c.chk = @splat(0);
            c.chk_imm = 0;
        }

        /// The state at a label of height `h`, after the flush of the
        /// path that falls into it: all operands in their slots.
        pub fn atLabel(c: *Self, h: u32) void {
            c.h = h;
            @memset(c.vs[c.nl..c.h], .{});
            c.resetChecks();
        }

        /// A free scratch register, pinned. With none free, the lowest
        /// operand in a scratch register goes to its slot.
        pub fn allocG(c: *Self) !R {
            var used: u32 = c.pin_g;
            for (c.vs[c.nl..c.h]) |e| {
                if (e.k == .gpr) used |= bit(e.r);
            }
            for (c.scratch_buf[0..c.nscratch]) |r| if (used & bit(r) == 0) {
                c.pinG(r);
                return r;
            };
            var i = c.nl;
            while (i < c.h) : (i += 1) {
                const e = c.vs[i];
                if (e.k == .gpr and c.pin_g & bit(e.r) == 0) {
                    try c.be().stG(i, e.r);
                    c.vs[i] = .{};
                    c.pinG(e.r);
                    return e.r;
                }
            }
            unreachable;
        }

        pub fn allocX(c: *Self) !R {
            var used: u32 = c.pin_x;
            for (c.vs[c.nl..c.h]) |e| {
                if (e.k == .xmm) used |= bit(e.r);
            }
            for (B.scratch_x) |r| if (used & bit(r) == 0) {
                c.pinX(r);
                return r;
            };
            var i = c.nl;
            while (i < c.h) : (i += 1) {
                if (c.vs[i].k == .xmm and c.pin_x & bit(c.vs[i].r) == 0) {
                    const r = c.vs[i].r;
                    try c.flushAt(i);
                    c.pinX(r);
                    return r;
                }
            }
            unreachable;
        }

        /// Frees the scratch register `r`: its operand goes to its slot.
        pub fn evictG(c: *Self, r: R) !void {
            var i = c.nl;
            while (i < c.h) : (i += 1) {
                if (c.vs[i].k == .gpr and c.vs[i].r == r) try c.flushAt(i);
            }
        }

        /// Writes the operand `i` to its slot.
        pub fn flushAt(c: *Self, i: u32) !void {
            const b = c.be();
            const e = c.vs[i];
            switch (e.k) {
                .slot => return,
                .gpr => try b.stG(i, e.r),
                .xmm => if (e.wide) try b.stV(i, e.r) else try b.stX(e.f32, i, e.r),
                .imm => if (!try b.stImm(i, e.v)) {
                    const r = try c.allocG();
                    try b.immG(r, e.v);
                    try b.stG(i, r);
                    c.unpinG(r);
                },
                .local => {
                    const l: u32 = @intCast(e.v);
                    const lr = c.lreg[l];
                    if (lr != no_reg) {
                        if (c.lwide[l]) {
                            try b.stV(i, @intCast(lr));
                        } else if (c.lfloat[l]) {
                            try b.stX(c.lf32[l], i, @intCast(lr));
                        } else {
                            try b.stG(i, @intCast(lr));
                        }
                    } else {
                        const r = try c.allocG();
                        try b.ldG(r, l);
                        try b.stG(i, r);
                        c.unpinG(r);
                    }
                },
            }
            c.vs[i] = .{};
        }

        pub fn flushAll(c: *Self) !void {
            var i = c.nl;
            while (i < c.h) : (i += 1) try c.flushAt(i);
        }

        /// A register with the value of operand `i`, to read only. The
        /// entry stays where it is when it is in a register.
        pub fn toG(c: *Self, i: u32) !R {
            const e = c.vs[i];
            switch (e.k) {
                .gpr => {
                    c.pinG(e.r);
                    return e.r;
                },
                .local => {
                    const l: u32 = @intCast(e.v);
                    if (c.lreg[l] != no_reg and !c.lfloat[l]) return @intCast(c.lreg[l]);
                },
                else => {},
            }
            const r = try c.allocG();
            try c.valueTo(r, i);
            c.vs[i] = .{ .k = .gpr, .r = r };
            return r;
        }

        /// Loads the bits of operand `i` into the integer register `r`.
        pub fn valueTo(c: *Self, r: R, i: u32) !void {
            const b = c.be();
            const e = c.vs[i];
            switch (e.k) {
                .slot => try b.ldG(r, i),
                .gpr => try b.movG(r, e.r),
                .imm => try b.immG(r, e.v),
                .xmm => try b.xToG(e.f32, r, e.r),
                .local => {
                    const l: u32 = @intCast(e.v);
                    const lr = c.lreg[l];
                    if (lr == no_reg) {
                        try b.ldG(r, l);
                    } else if (c.lfloat[l]) {
                        try b.xToG(c.lf32[l], r, @intCast(lr));
                    } else {
                        try b.movG(r, @intCast(lr));
                    }
                },
            }
        }

        /// A scratch register with the value of operand `i`, which the
        /// caller can change: the operand is used up.
        pub fn ownG(c: *Self, i: u32) !R {
            const e = c.vs[i];
            if (e.k == .gpr) {
                c.pinG(e.r);
                return e.r;
            }
            const r = try c.allocG();
            try c.valueTo(r, i);
            c.vs[i] = .{ .k = .gpr, .r = r };
            return r;
        }

        /// A float register with the value of operand `i`, to read only.
        pub fn toX(c: *Self, i: u32, f32v: bool) !R {
            const e = c.vs[i];
            switch (e.k) {
                .xmm => {
                    c.pinX(e.r);
                    return e.r;
                },
                .local => {
                    const l: u32 = @intCast(e.v);
                    if (c.lreg[l] != no_reg and c.lfloat[l]) return @intCast(c.lreg[l]);
                },
                else => {},
            }
            return c.ownX(i, f32v);
        }

        /// A scratch float register with the value of operand `i`, which
        /// the caller can change.
        pub fn ownX(c: *Self, i: u32, f32v: bool) !R {
            const b = c.be();
            const e = c.vs[i];
            if (e.k == .xmm) {
                c.pinX(e.r);
                return e.r;
            }
            const x = try c.allocX();
            switch (e.k) {
                .slot => try b.ldX(f32v, x, i),
                .local => {
                    const l: u32 = @intCast(e.v);
                    const lr = c.lreg[l];
                    if (lr == no_reg) {
                        try b.ldX(f32v, x, l);
                    } else if (c.lfloat[l]) {
                        try b.movX(x, @intCast(lr));
                    } else {
                        try b.gToX(f32v, x, @intCast(lr));
                    }
                },
                .imm => {
                    if (e.v == 0) {
                        try b.zeroX(x);
                    } else {
                        const r = try c.allocG();
                        try b.immG(r, e.v);
                        try b.gToX(f32v, x, r);
                    }
                },
                .gpr => try b.gToX(f32v, x, e.r),
                .xmm => unreachable,
            }
            c.vs[i] = .{ .k = .xmm, .r = x, .f32 = f32v };
            return x;
        }

        /// A vector register with the v128 of operands `i` and `i + 1`, to
        /// read only: the register of a v128 local for a `local` entry.
        pub fn toV(c: *Self, i: u32) !R {
            const e = c.vs[i];
            if (e.k == .local) return @intCast(c.lreg[@intCast(e.v)]);
            return c.ownV(i);
        }

        /// A scratch vector register with the v128 of operand `i`, which
        /// the caller can change when it writes the result in place of
        /// the operand.
        pub fn ownV(c: *Self, i: u32) !R {
            const e = c.vs[i];
            if (e.k == .local) {
                const x = try c.allocX();
                try c.be().movV(x, @intCast(c.lreg[@intCast(e.v)]));
                c.setV(i, x);
                return x;
            }
            if (e.k == .xmm) {
                std.debug.assert(e.wide);
                c.pinX(e.r);
                return e.r;
            }
            std.debug.assert(e.k == .slot);
            const x = try c.allocX();
            try c.be().ldV(x, i);
            c.setV(i, x);
            return x;
        }

        /// A `local.get` of the v128 local `l`: a reference to its
        /// register, or a load of its slots.
        pub fn getV(c: *Self, i: u32, l: u32) !void {
            if (c.lreg[l] != no_reg) {
                c.vs[i] = .{ .k = .local, .v = l, .wide = true };
                c.vs[i + 1] = .{};
                return;
            }
            const x = try c.allocX();
            try c.be().ldV(x, l);
            c.setV(i, x);
        }

        /// A `local.set` or `local.tee` of the v128 local `l` from operand
        /// `i`. The operands below that read the old value keep it.
        pub fn setLocalV(c: *Self, l: u32, i: u32) !void {
            const b = c.be();
            var j = c.nl;
            while (j < i) : (j += 1) {
                if (c.vs[j].k == .local and c.vs[j].v == l) try c.flushAt(j);
            }
            const e = c.vs[i];
            if (e.k == .local and e.v == l) return;
            const x = try c.toV(i);
            if (c.lreg[l] != no_reg) try b.movV(@intCast(c.lreg[l]), x) else try b.stV(l, x);
        }

        /// Puts the v128 in the vector register `x` at operand `i`.
        pub fn setV(c: *Self, i: u32, x: R) void {
            c.vs[i] = .{ .k = .xmm, .r = x, .wide = true };
            c.vs[i + 1] = .{};
        }

        /// Writes the locals in registers to their slots: all of them
        /// before a wasm call, the ones that a helper can change before a
        /// helper.
        pub fn saveLocals(c: *Self, all: bool) !void {
            const b = c.be();
            for (c.lreg, 0..) |lr, l| {
                if (lr == no_reg) continue;
                if (c.lwide[l]) {
                    try b.stV(@intCast(l), @intCast(lr));
                } else if (c.lfloat[l]) {
                    if (all or !B.calleeSavedX(@intCast(lr))) try b.stX(false, @intCast(l), @intCast(lr));
                } else if (all or !B.calleeSaved(@intCast(lr))) {
                    try b.stG(@intCast(l), @intCast(lr));
                }
            }
        }

        pub fn restoreLocals(c: *Self, all: bool) !void {
            const b = c.be();
            for (c.lreg, 0..) |lr, l| {
                if (lr == no_reg) continue;
                if (c.lwide[l]) {
                    try b.ldV(@intCast(lr), @intCast(l));
                } else if (c.lfloat[l]) {
                    if (all or !B.calleeSavedX(@intCast(lr))) try b.ldX(false, @intCast(lr), @intCast(l));
                } else if (all or !B.calleeSaved(@intCast(lr))) {
                    try b.ldG(@intCast(lr), @intCast(l));
                }
            }
        }

        /// Marks the entries from `i` as in their slots, after a helper or
        /// a call wrote them.
        pub fn clearFrom(c: *Self, i: u32) void {
            const lo = @max(i, c.nl);
            const hi = @min(c.vs.len, @as(usize, c.h) + 2);
            if (lo < hi) @memset(c.vs[lo..hi], .{});
        }

        pub fn clearRange(c: *Self, from: u32, n: u32) void {
            const hi = @min(c.vs.len, @as(usize, from) + n);
            if (from < hi) @memset(c.vs[from..hi], .{});
        }

        /// The register of local `l` when it is an integer local in a
        /// register.
        pub fn intReg(c: *const Self, l: u32) ?R {
            const lr = c.lreg[l];
            if (lr == no_reg or c.lfloat[l]) return null;
            return @intCast(lr);
        }

        /// Picks the locals that live in registers: the most uses, where a
        /// use inside n loops counts 8^n times.
        fn pickLocals(c: *Self, a: std.mem.Allocator, f: *const mod.Func) !void {
            const n = f.nlocals;
            c.lreg = try a.alloc(u8, n);
            @memset(c.lreg, no_reg);
            c.lfloat = try a.alloc(bool, n);
            c.lf32 = try a.alloc(bool, n);
            c.lwide = try a.alloc(bool, n);
            @memset(c.lwide, false);
            const weight = try a.alloc(u64, n);
            @memset(weight, 0);
            const ok = try a.alloc(bool, n);
            // The type of each slot: a v128 local has two slots.
            var sl: usize = 0;
            for (f.local_types) |t| {
                const w: usize = if (t == .v128) 2 else 1;
                for (sl..@min(sl + w, n)) |l| {
                    c.lfloat[l] = isFloat(t);
                    c.lf32[l] = t == .f32;
                    ok[l] = inRegister(t);
                }
                if (t == .v128 and sl < n) {
                    // The first slot takes a float register for both.
                    c.lfloat[sl] = true;
                    c.lwide[sl] = true;
                    ok[sl] = true;
                }
                sl += w;
            }
            for (@min(sl, n)..n) |l| {
                c.lfloat[l] = false;
                c.lf32[l] = false;
                ok[l] = false;
            }
            // The loop depth of each instruction, from the backward
            // branches.
            const depth = try a.alloc(i32, f.code.len + 1);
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
                    0x20, 0x21, 0x22 => if (ok[ins.a]) {
                        weight[ins.a] +|= weightAt(d);
                    },
                    else => {},
                }
            }
            // Greedy: the heaviest locals take the registers.
            var gi: usize = 0;
            var xi: usize = 0;
            while (gi < B.local_g.len or xi < B.local_x.len) {
                var best: ?usize = null;
                for (weight, 0..) |w, l| {
                    if (w == 0) continue;
                    if (c.lfloat[l] and xi >= B.local_x.len) continue;
                    if (!c.lfloat[l] and gi >= B.local_g.len) continue;
                    if (best == null or w > weight[best.?]) best = l;
                }
                const l = best orelse break;
                weight[l] = 0;
                if (c.lfloat[l]) {
                    c.lreg[l] = B.local_x[xi];
                    xi += 1;
                } else {
                    c.lreg[l] = B.local_g[gi];
                    gi += 1;
                }
            }
            @memcpy(c.scratch_buf[0..B.scratch_g.len], &B.scratch_g);
            c.nscratch = B.scratch_g.len;
            for (B.local_g[gi..]) |r| {
                c.scratch_buf[c.nscratch] = r;
                c.nscratch += 1;
            }
        }
    };
}
