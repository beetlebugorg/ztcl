//! An encoder of the instructions of the QPU, the shader processor of the
//! VideoCore IV 3D block (V3D) of the BCM2835 to BCM2837 family, from the
//! VideoCore IV 3D Architecture Reference Guide of Broadcom, section 3.
//! An instruction is 64 bits. An ALU instruction has two operations that
//! run at the same time: one of the add unit and one of the multiply
//! unit. Each has an input mux for each operand (`Mux`): an accumulator
//! r0 to r5, or the value that the instruction reads from register file A
//! (`raddr_a`) or B (`raddr_b`). Each operation writes one address of the
//! write space (`Waddr`). The field `sig` gives a signal, such as the end
//! of the thread or a wait on the scoreboard of the tile buffer.
//!
//! The layout of an ALU instruction, from bit 63 down:
//!
//!     sig 4 | unpack 3 | pm 1 | pack 4 | cond_add 3 | cond_mul 3 | sf 1 |
//!     ws 1 | waddr_add 6 | waddr_mul 6 | op_mul 3 | op_add 5 |
//!     raddr_a 6 | raddr_b 6 | add_a 3 | add_b 3 | mul_a 3 | mul_b 3
//!
//! The shader compiler (`gen.zig`) writes its code with these functions.
//! A test checks the encoder against words that the guide gives.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

pub const Sig = enum(u4) {
    breakpoint = 0,
    none = 1,
    thread_switch = 2,
    thread_end = 3,
    scoreboard_wait = 4,
    scoreboard_unlock = 5,
    last_thread_switch = 6,
    coverage_load = 7,
    color_load = 8,
    color_load_end = 9,
    tmu0_load = 10,
    tmu1_load = 11,
    alpha_load = 12,
    small_imm = 13,
    load_imm = 14,
    branch = 15,
};

pub const Cond = enum(u3) { never = 0, always = 1, zs = 2, zc = 3, ns = 4, nc = 5, cs = 6, cc = 7 };

/// The condition of a branch: on all lanes or on any lane, of the flags
/// of the last instruction that set them.
pub const BranchCond = enum(u4) { all_zs = 0, all_zc = 1, any_zs = 2, any_zc = 3, all_ns = 4, all_nc = 5, any_ns = 6, any_nc = 7, always = 15 };

/// A relative branch: when COND holds, the code goes on at OFFSET bytes
/// past the fourth instruction after the branch. The three instructions
/// after a branch run in each case (the delay slots). The branch writes
/// no link address.
pub fn branch(cond: BranchCond, offset: i32) u64 {
    return @as(u64, 15) << 60 | @as(u64, @backingInt(cond)) << 52 | @as(u64, 1) << 51 |
        @as(u64, @backingInt(Waddr.nop)) << 38 | @as(u64, @backingInt(Waddr.nop)) << 32 | @as(u32, @bitCast(offset));
}

pub const AddOp = enum(u5) {
    nop = 0,
    fadd = 1,
    fsub = 2,
    fmin = 3,
    fmax = 4,
    fminabs = 5,
    fmaxabs = 6,
    ftoi = 7,
    itof = 8,
    add = 12,
    sub = 13,
    shr = 14,
    asr = 15,
    ror = 16,
    shl = 17,
    min = 18,
    max = 19,
    @"and" = 20,
    @"or" = 21,
    xor = 22,
    not = 23,
    clz = 24,
    v8adds = 30,
    v8subs = 31,
};

pub const MulOp = enum(u3) { nop = 0, fmul = 1, mul24 = 2, v8muld = 3, v8min = 4, v8max = 5, v8adds = 6, v8subs = 7 };

/// The input of an operand: an accumulator, or the read of file A or B.
pub const Mux = enum(u3) { r0 = 0, r1 = 1, r2 = 2, r3 = 3, r4 = 4, r5 = 5, ra = 6, rb = 7 };

/// The read addresses of the register files that the driver uses. 0 to
/// 31 are the registers of the file.
pub const Raddr = enum(u6) {
    uniform = 32,
    /// File A: the X of the pixel of each element. File B: its Y.
    pixel_coord = 41,
    varying = 35,
    nop = 39,
    _,
};

/// The write addresses that the driver uses. 0 to 31 are the registers.
pub const Waddr = enum(u6) {
    r0 = 32,
    r1 = 33,
    r2 = 34,
    r3 = 35,
    /// The color of the fragment to the tile buffer, for each sample.
    tlb_color_all = 46,
    nop = 39,
    /// A write of an address starts a load of 32 bits from memory; the
    /// signal `tmu0_load` later puts the value in r4.
    tmu0_s = 56,
    _,
};

/// The fields of an ALU instruction. The default is a nop with no signal.
pub const Alu = struct {
    sig: Sig = .none,
    unpack: u3 = 0,
    pm: u1 = 0,
    pack: u4 = 0,
    cond_add: Cond = .never,
    cond_mul: Cond = .never,
    sf: u1 = 0,
    ws: u1 = 0,
    waddr_add: Waddr = .nop,
    waddr_mul: Waddr = .nop,
    op_mul: MulOp = .nop,
    op_add: AddOp = .nop,
    raddr_a: Raddr = .nop,
    raddr_b: Raddr = .nop,
    add_a: Mux = .r0,
    add_b: Mux = .r0,
    mul_a: Mux = .r0,
    mul_b: Mux = .r0,
};

pub fn alu(i: Alu) u64 {
    var w: u64 = 0;
    w |= @as(u64, @backingInt(i.sig)) << 60;
    w |= @as(u64, i.unpack) << 57;
    w |= @as(u64, i.pm) << 56;
    w |= @as(u64, i.pack) << 52;
    w |= @as(u64, @backingInt(i.cond_add)) << 49;
    w |= @as(u64, @backingInt(i.cond_mul)) << 46;
    w |= @as(u64, i.sf) << 45;
    w |= @as(u64, i.ws) << 44;
    w |= @as(u64, @backingInt(i.waddr_add)) << 38;
    w |= @as(u64, @backingInt(i.waddr_mul)) << 32;
    w |= @as(u64, @backingInt(i.op_mul)) << 29;
    w |= @as(u64, @backingInt(i.op_add)) << 24;
    w |= @as(u64, @backingInt(i.raddr_a)) << 18;
    w |= @as(u64, @backingInt(i.raddr_b)) << 12;
    w |= @as(u64, @backingInt(i.add_a)) << 9;
    w |= @as(u64, @backingInt(i.add_b)) << 6;
    w |= @as(u64, @backingInt(i.mul_a)) << 3;
    w |= @as(u64, @backingInt(i.mul_b));
    return w;
}

/// A load of the 32-bit value IMM into DST on every lane, under COND.
/// The value replaces the low half of the word (guide, "Load Immediate").
pub fn loadImm(dst: Waddr, file_b: bool, cond: Cond, imm: u32) u64 {
    const w = alu(.{ .sig = .load_imm, .cond_add = cond, .waddr_add = dst, .ws = @intFromBool(file_b) });
    return (w & ~@as(u64, 0xffff_ffff)) | imm;
}

/// A nop with a signal.
pub fn nop(sig: Sig) u64 {
    return alu(.{ .sig = sig });
}

/// `mov dst, src` on the add unit: `or dst, src, src`.
pub fn mov(sig: Sig, dst: Waddr, src: Mux, raddr_a: Raddr) u64 {
    return alu(.{ .sig = sig, .cond_add = .always, .op_add = .@"or", .waddr_add = dst, .add_a = src, .add_b = src, .raddr_a = raddr_a });
}

test "the encoder gives the words of the guide" {
    // nop: no signal, both writes to nop, both reads of nop.
    try std.testing.expectEqual(@as(u64, 0x100009e7_009e7000), nop(.none));
    try std.testing.expectEqual(@as(u64, 0x500009e7_009e7000), nop(.scoreboard_unlock));
    // mov tlbc, r3 ; thrend
    try std.testing.expectEqual(@as(u64, 0x30020ba7_159e76c0), mov(.thread_end, .tlb_color_all, .r3, .nop));
    // mov tlbc, unif ; thrend
    try std.testing.expectEqual(@as(u64, 0x30020ba7_15827d80), mov(.thread_end, .tlb_color_all, .ra, .uniform));
}
