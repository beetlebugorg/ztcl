//! The fixed-width SIMD of WebAssembly (v128) in the x86-64 JIT.
//!
//! `instruction` writes the code of one SIMD instruction for the compiler
//! of `jit_x64.zig` with the SSE instructions up to SSE4.2 (the Intel SDM,
//! volume 2), or gives false, and the compiler calls the helper, which runs
//! the code of the interpreter (`simd.zig`). A v128 operand is in its two
//! slots or in one of the scratch registers xmm0 to xmm7 (the `wide`
//! entries of `jit_cache.zig`). A packed instruction of SSE with a memory
//! operand needs 16-byte alignment, and a slot has 8, so each operand goes
//! into a register first.
//!
//! The results are the results of `simd.zig`, bit for bit:
//!
//! - `min` and `max` give the canonical NaN for a NaN lane, -0 below +0
//!   (the OR or the AND of `minps` both ways), and `pmin` and `pmax` are
//!   one `minps` or `maxps` with the operands swapped.
//! - `ceil`, `floor`, `trunc`, and `nearest` are `roundps` and `roundpd`,
//!   which quiet a NaN as `x + x` of the interpreter does.
//! - The saturating conversions clear the NaN lanes and clamp before the
//!   conversion, or fix the lanes of 0x80000000 after it.
//!
//! The constants (masks of `pshufb`, the canonical NaN, the limits of the
//! conversions) are 16-byte values after the code (`Compiler.constV`).
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const mod = @import("module.zig");

/// The CPU has SSSE3, SSE4.1, and SSE4.2 (CPUID leaf 1, ECX bits 9, 19,
/// and 20). With no SSE4.2, a module with SIMD runs in the interpreter.
pub fn cpuOk() bool {
    if (builtin.cpu.arch != .x86_64) return false;
    var eax: u32 = undefined;
    var ebx: u32 = undefined;
    var ecx: u32 = undefined;
    var edx: u32 = undefined;
    asm volatile ("cpuid"
        : [_] "={eax}" (eax),
          [_] "={ebx}" (ebx),
          [_] "={ecx}" (ecx),
          [_] "={edx}" (edx),
        : [_] "{eax}" (@as(u32, 1)),
          [_] "{ecx}" (@as(u32, 0)),
    );
    const need: u32 = 1 << 9 | 1 << 19 | 1 << 20;
    return ecx & need == need;
}

// ---- Encodings ----

/// An instruction `66 0F ...` from register `s` into register `d`.
fn op(k: anytype, opc: []const u8, d: u4, s: u4) !void {
    try k.enc(0x66, false, opc, d, .{ .r = s }, false, &.{});
}

fn opI(k: anytype, opc: []const u8, d: u4, s: u4, imm: u8) !void {
    try k.enc(0x66, false, opc, d, .{ .r = s }, false, &.{imm});
}

/// An instruction `0F ...` with no prefix (the forms of `ps`).
fn ps(k: anytype, opc: []const u8, d: u4, s: u4) !void {
    try k.enc(null, false, opc, d, .{ .r = s }, false, &.{});
}

fn psI(k: anytype, opc: []const u8, d: u4, s: u4, imm: u8) !void {
    try k.enc(null, false, opc, d, .{ .r = s }, false, &.{imm});
}

fn mov(k: anytype, d: u4, s: u4) !void {
    if (d != s) try ps(k, &.{ 0x0F, 0x28 }, d, s); // movaps
}

fn ones(k: anytype, x: u4) !void {
    try op(k, &.{ 0x0F, 0x76 }, x, x); // pcmpeqd
}

fn zero(k: anytype, x: u4) !void {
    try op(k, &.{ 0x0F, 0xEF }, x, x); // pxor
}

/// A new scratch register with a copy of `s`.
fn copy(k: anytype, s: u4) !u4 {
    const d = try k.rc.allocX();
    try mov(k, d, s);
    return d;
}

/// A new scratch register with the constant `v`.
fn konst(k: anytype, v: u128) !u4 {
    const d = try k.rc.allocX();
    try setConst(k, d, v);
    return d;
}

fn setConst(k: anytype, d: u4, v: u128) !void {
    if (v == 0) return zero(k, d);
    if (v == ~@as(u128, 0)) return ones(k, d);
    try k.ripOp(0xF3, &.{ 0x0F, 0x6F }, d, try k.constV(v)); // movdqu
}

/// An instruction `66 0F ...` with the 16-byte constant `v` as the source.
fn opK(k: anytype, opc: []const u8, d: u4, v: u128) !void {
    try k.ripOp(0x66, opc, d, try k.constV(v));
}

fn psK(k: anytype, opc: []const u8, d: u4, v: u128) !void {
    try k.ripOp(null, opc, d, try k.constV(v));
}

fn splat32(v: u32) u128 {
    return @as(u128, v) * 0x00000001_00000001_00000001_00000001;
}

fn splat64(v: u64) u128 {
    return @as(u128, v) << 64 | v;
}

fn splat16(v: u16) u128 {
    return splat32(@as(u32, v) << 16 | v);
}

fn splat8(v: u8) u128 {
    return splat16(@as(u16, v) << 8 | v);
}

// The opcodes after the prefix 66, by name.
const PADDB = [_]u8{ 0x0F, 0xFC };
const PADDW = [_]u8{ 0x0F, 0xFD };
const PADDD = [_]u8{ 0x0F, 0xFE };
const PADDQ = [_]u8{ 0x0F, 0xD4 };
const PSUBB = [_]u8{ 0x0F, 0xF8 };
const PSUBW = [_]u8{ 0x0F, 0xF9 };
const PSUBD = [_]u8{ 0x0F, 0xFA };
const PSUBQ = [_]u8{ 0x0F, 0xFB };
const PAND = [_]u8{ 0x0F, 0xDB };
const PANDN = [_]u8{ 0x0F, 0xDF };
const POR = [_]u8{ 0x0F, 0xEB };
const PXOR = [_]u8{ 0x0F, 0xEF };
const PSHUFB = [_]u8{ 0x0F, 0x38, 0x00 };
const PSHUFD = [_]u8{ 0x0F, 0x70 };
const PCMPEQB = [_]u8{ 0x0F, 0x74 };
const PCMPEQW = [_]u8{ 0x0F, 0x75 };
const PCMPEQD = [_]u8{ 0x0F, 0x76 };
const PCMPEQQ = [_]u8{ 0x0F, 0x38, 0x29 };
const PCMPGTB = [_]u8{ 0x0F, 0x64 };
const PCMPGTW = [_]u8{ 0x0F, 0x65 };
const PCMPGTD = [_]u8{ 0x0F, 0x66 };
const PCMPGTQ = [_]u8{ 0x0F, 0x38, 0x37 };
const PMAXUB = [_]u8{ 0x0F, 0xDE };
const PMAXUW = [_]u8{ 0x0F, 0x38, 0x3E };
const PMAXUD = [_]u8{ 0x0F, 0x38, 0x3F };
const PMINUB = [_]u8{ 0x0F, 0xDA };
const PMINUW = [_]u8{ 0x0F, 0x38, 0x3A };
const PMINUD = [_]u8{ 0x0F, 0x38, 0x3B };
const PUNPCKLQDQ = [_]u8{ 0x0F, 0x6C };
const PMULUDQ = [_]u8{ 0x0F, 0xF4 };
const PMULLW = [_]u8{ 0x0F, 0xD5 };
const PSRLDQ_IMM = [_]u8{ 0x0F, 0x73 }; // /3
const MOVMSKPS = [_]u8{ 0x0F, 0x50 };

/// The binary operations that are one instruction `d = d op s`: the
/// prefix, the opcode, and the operands in the order of wasm (false) or
/// swapped (true).
const Bin = struct { pfx: ?u8 = 0x66, opc: []const u8, rev: bool = false, imm: ?u8 = null };

fn binOf(sub: u16) ?Bin {
    return switch (sub) {
        78 => .{ .opc = &PAND },
        79 => .{ .opc = &PANDN, .rev = true },
        80 => .{ .opc = &POR },
        81 => .{ .opc = &PXOR },
        35 => .{ .opc = &PCMPEQB },
        45 => .{ .opc = &PCMPEQW },
        55 => .{ .opc = &PCMPEQD },
        214 => .{ .opc = &PCMPEQQ },
        37 => .{ .opc = &PCMPGTB, .rev = true }, // lt_s
        39 => .{ .opc = &PCMPGTB },
        47 => .{ .opc = &PCMPGTW, .rev = true },
        49 => .{ .opc = &PCMPGTW },
        57 => .{ .opc = &PCMPGTD, .rev = true },
        59 => .{ .opc = &PCMPGTD },
        216 => .{ .opc = &PCMPGTQ, .rev = true },
        217 => .{ .opc = &PCMPGTQ },
        // f32x4 and f64x2 compares: cmpps with the predicate.
        65 => .{ .pfx = null, .opc = &.{ 0x0F, 0xC2 }, .imm = 0 },
        66 => .{ .pfx = null, .opc = &.{ 0x0F, 0xC2 }, .imm = 4 },
        67 => .{ .pfx = null, .opc = &.{ 0x0F, 0xC2 }, .imm = 1 },
        68 => .{ .pfx = null, .opc = &.{ 0x0F, 0xC2 }, .imm = 1, .rev = true },
        69 => .{ .pfx = null, .opc = &.{ 0x0F, 0xC2 }, .imm = 2 },
        70 => .{ .pfx = null, .opc = &.{ 0x0F, 0xC2 }, .imm = 2, .rev = true },
        71 => .{ .opc = &.{ 0x0F, 0xC2 }, .imm = 0 },
        72 => .{ .opc = &.{ 0x0F, 0xC2 }, .imm = 4 },
        73 => .{ .opc = &.{ 0x0F, 0xC2 }, .imm = 1 },
        74 => .{ .opc = &.{ 0x0F, 0xC2 }, .imm = 1, .rev = true },
        75 => .{ .opc = &.{ 0x0F, 0xC2 }, .imm = 2 },
        76 => .{ .opc = &.{ 0x0F, 0xC2 }, .imm = 2, .rev = true },
        101 => .{ .opc = &.{ 0x0F, 0x63 } }, // packsswb
        102 => .{ .opc = &.{ 0x0F, 0x67 } }, // packuswb
        110 => .{ .opc = &PADDB },
        111 => .{ .opc = &.{ 0x0F, 0xEC } },
        112 => .{ .opc = &.{ 0x0F, 0xDC } },
        113 => .{ .opc = &PSUBB },
        114 => .{ .opc = &.{ 0x0F, 0xE8 } },
        115 => .{ .opc = &.{ 0x0F, 0xD8 } },
        118 => .{ .opc = &.{ 0x0F, 0x38, 0x38 } },
        119 => .{ .opc = &PMINUB },
        120 => .{ .opc = &.{ 0x0F, 0x38, 0x3C } },
        121 => .{ .opc = &PMAXUB },
        123 => .{ .opc = &.{ 0x0F, 0xE0 } },
        133 => .{ .opc = &.{ 0x0F, 0x6B } }, // packssdw
        134 => .{ .opc = &.{ 0x0F, 0x38, 0x2B } }, // packusdw
        142 => .{ .opc = &PADDW },
        143 => .{ .opc = &.{ 0x0F, 0xED } },
        144 => .{ .opc = &.{ 0x0F, 0xDD } },
        145 => .{ .opc = &PSUBW },
        146 => .{ .opc = &.{ 0x0F, 0xE9 } },
        147 => .{ .opc = &.{ 0x0F, 0xD9 } },
        149 => .{ .opc = &PMULLW },
        150 => .{ .opc = &.{ 0x0F, 0xEA } },
        151 => .{ .opc = &PMINUW },
        152 => .{ .opc = &.{ 0x0F, 0xEE } },
        153 => .{ .opc = &PMAXUW },
        155 => .{ .opc = &.{ 0x0F, 0xE3 } },
        174 => .{ .opc = &PADDD },
        177 => .{ .opc = &PSUBD },
        181 => .{ .opc = &.{ 0x0F, 0x38, 0x40 } },
        182 => .{ .opc = &.{ 0x0F, 0x38, 0x39 } },
        183 => .{ .opc = &PMINUD },
        184 => .{ .opc = &.{ 0x0F, 0x38, 0x3D } },
        185 => .{ .opc = &PMAXUD },
        186 => .{ .opc = &.{ 0x0F, 0xF5 } }, // pmaddwd
        206 => .{ .opc = &PADDQ },
        209 => .{ .opc = &PSUBQ },
        228 => .{ .pfx = null, .opc = &.{ 0x0F, 0x58 } },
        229 => .{ .pfx = null, .opc = &.{ 0x0F, 0x5C } },
        230 => .{ .pfx = null, .opc = &.{ 0x0F, 0x59 } },
        231 => .{ .pfx = null, .opc = &.{ 0x0F, 0x5E } },
        // pmin and pmax: minps and maxps give the second operand when the
        // compare is false.
        234 => .{ .pfx = null, .opc = &.{ 0x0F, 0x5D }, .rev = true },
        235 => .{ .pfx = null, .opc = &.{ 0x0F, 0x5F }, .rev = true },
        240 => .{ .opc = &.{ 0x0F, 0x58 } },
        241 => .{ .opc = &.{ 0x0F, 0x5C } },
        242 => .{ .opc = &.{ 0x0F, 0x59 } },
        243 => .{ .opc = &.{ 0x0F, 0x5E } },
        246 => .{ .opc = &.{ 0x0F, 0x5D }, .rev = true },
        247 => .{ .opc = &.{ 0x0F, 0x5F }, .rev = true },
        else => null,
    };
}

/// The operations of a relaxed SIMD instruction that have the result of a
/// deterministic one (the choices of `simd.relaxed`).
fn relaxedSame(sub: u16) ?u16 {
    return switch (sub) {
        0x100 => 14,
        0x101 => 248,
        0x102 => 249,
        0x103 => 252,
        0x104 => 253,
        0x109...0x10c => 82,
        0x10d => 232,
        0x10e => 233,
        0x10f => 244,
        0x110 => 245,
        0x111 => 130,
        else => null,
    };
}

/// Writes the SIMD instruction `ins` at the height `h`, or gives false for
/// the helper.
pub fn instruction(k: anytype, ins: *const mod.Ins, h: u32) !bool {
    var sub: u16 = ins.op - mod.op.fd;
    if (sub >= 0x100) sub = relaxedSame(sub) orelse return false;
    if (binOf(sub)) |b| {
        const s = try k.rc.toV(if (b.rev) h - 4 else h - 2);
        const d = try k.rc.ownV(if (b.rev) h - 2 else h - 4);
        if (b.imm) |i| {
            try k.enc(b.pfx, false, b.opc, d, .{ .r = s }, false, &.{i});
        } else {
            try k.enc(b.pfx, false, b.opc, d, .{ .r = s }, false, &.{});
        }
        k.rc.setV(h - 4, d);
        return true;
    }
    switch (sub) {
        0...10, 92, 93 => return load(k, ins, sub, h),
        11 => {
            const v = try k.rc.toV(h - 2);
            const m = try k.address(ins, h - 3, 16) orelse return false;
            try k.enc(0xF3, false, &.{ 0x0F, 0x7F }, v, .{ .m = m }, false, &.{}); // movdqu
        },
        12 => {
            const d = try konst(k, k.m.v128s[ins.a]);
            k.rc.setV(h, d);
        },
        13 => try shuffle(k, k.m.v128s[ins.a], h),
        14 => {
            // swizzle: an index above 15 gets the top bit, and pshufb
            // gives 0 for it.
            const s = try k.rc.toV(h - 2);
            const d = try k.rc.ownV(h - 4);
            const t = try copy(k, s);
            try opK(k, &.{ 0x0F, 0xDC }, t, splat8(0x70)); // paddusb
            try op(k, &PSHUFB, d, t);
            k.rc.setV(h - 4, d);
        },
        15...20 => try splat(k, sub, h),
        21...34 => try lane(k, sub, @intCast(ins.b), h),
        36, 46, 56, 215 => {
            // ne: not eq.
            const s = try k.rc.toV(h - 2);
            const d = try k.rc.ownV(h - 4);
            try op(k, switch (sub) {
                36 => &PCMPEQB,
                46 => &PCMPEQW,
                56 => &PCMPEQD,
                else => &PCMPEQQ,
            }, d, s);
            try not(k, d);
            k.rc.setV(h - 4, d);
        },
        41, 43, 51, 53, 61, 63, 218, 219 => {
            // le_s and ge_s: not gt_s and not lt_s.
            const lt = sub == 43 or sub == 53 or sub == 63 or sub == 219;
            const s = try k.rc.toV(if (lt) h - 4 else h - 2);
            const d = try k.rc.ownV(if (lt) h - 2 else h - 4);
            try op(k, switch (sub) {
                41, 43 => &PCMPGTB,
                51, 53 => &PCMPGTW,
                61, 63 => &PCMPGTD,
                else => &PCMPGTQ,
            }, d, s);
            try not(k, d);
            k.rc.setV(h - 4, d);
        },
        38, 40, 42, 44, 48, 50, 52, 54, 58, 60, 62, 64 => {
            // The unsigned compares: a >= b is max(a, b) == a, and
            // a <= b is min(a, b) == a. lt and gt are their negations.
            const shape: u2 = if (sub < 45) 0 else if (sub < 55) 1 else 2;
            const k10 = sub - @as(u16, switch (shape) {
                0 => 35,
                1 => 45,
                else => 55,
            });
            // 3 lt_u, 5 gt_u, 7 le_u, 9 ge_u
            const use_max = k10 == 3 or k10 == 9;
            const negate = k10 == 3 or k10 == 5;
            const b = try k.rc.toV(h - 2);
            const a = try k.rc.toV(h - 4);
            const t = try copy(k, a);
            try op(k, if (use_max) switch (shape) {
                0 => &PMAXUB,
                1 => &PMAXUW,
                else => &PMAXUD,
            } else switch (shape) {
                0 => &PMINUB,
                1 => &PMINUW,
                else => &PMINUD,
            }, t, b);
            try op(k, switch (shape) {
                0 => &PCMPEQB,
                1 => &PCMPEQW,
                else => &PCMPEQD,
            }, t, a);
            if (negate) try not(k, t);
            k.rc.setV(h - 4, t);
        },
        77 => {
            const d = try k.rc.ownV(h - 2);
            try not(k, d);
            k.rc.setV(h - 2, d);
        },
        82 => {
            // ((x ^ y) & c) ^ y
            const c = try k.rc.toV(h - 2);
            const y = try k.rc.toV(h - 4);
            const d = try k.rc.ownV(h - 6);
            try op(k, &PXOR, d, y);
            try op(k, &PAND, d, c);
            try op(k, &PXOR, d, y);
            k.rc.setV(h - 6, d);
        },
        83, 99, 100, 131, 132, 163, 164, 195, 196 => try toInt(k, sub, h),
        84...87 => {
            const d = try k.rc.ownV(h - 2);
            const n: u32 = @as(u32, 1) << @intCast(sub - 84);
            const m = try k.address(ins, h - 3, n) orelse return false;
            const l: u8 = @intCast(ins.a >> 24);
            switch (sub) {
                84 => try k.enc(0x66, false, &.{ 0x0F, 0x3A, 0x20 }, d, .{ .m = m }, false, &.{l}),
                85 => try k.enc(0x66, false, &.{ 0x0F, 0xC4 }, d, .{ .m = m }, false, &.{l}),
                86 => try k.enc(0x66, false, &.{ 0x0F, 0x3A, 0x22 }, d, .{ .m = m }, false, &.{l}),
                else => try k.enc(0x66, true, &.{ 0x0F, 0x3A, 0x22 }, d, .{ .m = m }, false, &.{l}),
            }
            k.rc.setV(h - 3, d);
        },
        88...91 => {
            const v = try k.rc.toV(h - 2);
            const n: u32 = @as(u32, 1) << @intCast(sub - 88);
            const m = try k.address(ins, h - 3, n) orelse return false;
            const l: u8 = @intCast(ins.a >> 24);
            switch (sub) {
                88 => try k.enc(0x66, false, &.{ 0x0F, 0x3A, 0x14 }, v, .{ .m = m }, false, &.{l}),
                89 => try k.enc(0x66, false, &.{ 0x0F, 0x3A, 0x15 }, v, .{ .m = m }, false, &.{l}),
                90 => try k.enc(0x66, false, &.{ 0x0F, 0x3A, 0x16 }, v, .{ .m = m }, false, &.{l}),
                else => try k.enc(0x66, true, &.{ 0x0F, 0x3A, 0x16 }, v, .{ .m = m }, false, &.{l}),
            }
        },
        94 => try un(k, h, 0x66, &.{ 0x0F, 0x5A }), // cvtpd2ps
        95 => try un(k, h, null, &.{ 0x0F, 0x5A }), // cvtps2pd
        96 => try un(k, h, 0x66, &.{ 0x0F, 0x38, 0x1C }), // pabsb
        128 => try un(k, h, 0x66, &.{ 0x0F, 0x38, 0x1D }),
        160 => try un(k, h, 0x66, &.{ 0x0F, 0x38, 0x1E }),
        97, 129, 161, 193 => {
            const s = try k.rc.toV(h - 2);
            const d = try k.rc.allocX();
            try zero(k, d);
            try op(k, switch (sub) {
                97 => &PSUBB,
                129 => &PSUBW,
                161 => &PSUBD,
                else => &PSUBQ,
            }, d, s);
            k.rc.setV(h - 2, d);
        },
        192 => {
            // i64x2.abs: (x ^ m) - m with m the sign mask.
            const d = try k.rc.ownV(h - 2);
            const m = try k.rc.allocX();
            try zero(k, m);
            try op(k, &PCMPGTQ, m, d);
            try op(k, &PXOR, d, m);
            try op(k, &PSUBQ, d, m);
            k.rc.setV(h - 2, d);
        },
        98 => {
            // popcnt: a table of the counts of 4 bits in pshufb.
            const d = try k.rc.ownV(h - 2);
            const hi = try copy(k, d);
            try opI(k, &.{ 0x0F, 0x71 }, 2, hi, 4); // psrlw hi, 4
            try opK(k, &PAND, d, splat8(0x0f));
            try opK(k, &PAND, hi, splat8(0x0f));
            const lut: u128 = 0x04030302_03020201_03020201_02010100;
            const t = try konst(k, lut);
            try op(k, &PSHUFB, t, d);
            try setConst(k, d, lut);
            try op(k, &PSHUFB, d, hi);
            try op(k, &PADDB, d, t);
            k.rc.setV(h - 2, d);
        },
        103...106, 116, 117, 122, 148 => {
            const pd = sub >= 116;
            const mode: u8 = switch (sub) {
                103, 116 => 2,
                104, 117 => 1,
                105, 122 => 3,
                else => 0,
            };
            const d = try k.rc.ownV(h - 2);
            try opI(k, &.{ 0x0F, 0x3A, if (pd) 0x09 else 0x08 }, d, d, mode | 8);
            k.rc.setV(h - 2, d);
        },
        107...109, 139...141, 171...173, 203...205 => return shift(k, sub, h),
        124 => {
            const s = try k.rc.toV(h - 2);
            const d = try konst(k, splat8(1));
            try op(k, &.{ 0x0F, 0x38, 0x04 }, d, s); // pmaddubsw
            k.rc.setV(h - 2, d);
        },
        125 => {
            const d = try k.rc.ownV(h - 2);
            try opK(k, &.{ 0x0F, 0x38, 0x04 }, d, splat8(1));
            k.rc.setV(h - 2, d);
        },
        126 => {
            const d = try k.rc.ownV(h - 2);
            try opK(k, &.{ 0x0F, 0xF5 }, d, splat16(1)); // pmaddwd
            k.rc.setV(h - 2, d);
        },
        127 => {
            // As signed: (a - 0x8000) + (b - 0x8000), then + 0x10000.
            const d = try k.rc.ownV(h - 2);
            try opK(k, &PXOR, d, splat16(0x8000));
            try opK(k, &.{ 0x0F, 0xF5 }, d, splat16(1));
            try opK(k, &PADDD, d, splat32(0x10000));
            k.rc.setV(h - 2, d);
        },
        130 => {
            // pmulhrsw gives 0x8000 only for -32768 * -32768: that lane
            // saturates to 0x7fff.
            const s = try k.rc.toV(h - 2);
            const d = try k.rc.ownV(h - 4);
            try op(k, &.{ 0x0F, 0x38, 0x0B }, d, s);
            const t = try copy(k, d);
            try opK(k, &PCMPEQW, t, splat16(0x8000));
            try op(k, &PXOR, d, t);
            k.rc.setV(h - 4, d);
        },
        135...138, 167...170, 199...202 => {
            const base: u16 = if (sub >= 199) 199 else if (sub >= 167) 167 else 135;
            const i = sub - base;
            const unsigned = i >= 2;
            const high = i & 1 == 1;
            const d = try k.rc.ownV(h - 2);
            try extend(k, d, base, unsigned, high);
            k.rc.setV(h - 2, d);
        },
        156...159, 188...191, 220...223 => return extmul(k, sub, h),
        213 => {
            // i64x2.mul from 32-bit products:
            // lo(a) lo(b) + ((hi(a) lo(b) + lo(a) hi(b)) << 32).
            const b = try k.rc.toV(h - 2);
            const a = try k.rc.ownV(h - 4);
            const t1 = try copy(k, a);
            try opI(k, &PSRLDQ_IMM, 2, t1, 32); // psrlq t1, 32
            try op(k, &PMULUDQ, t1, b);
            const t2 = try copy(k, b);
            try opI(k, &PSRLDQ_IMM, 2, t2, 32);
            try op(k, &PMULUDQ, t2, a);
            try op(k, &PADDQ, t1, t2);
            try opI(k, &PSRLDQ_IMM, 6, t1, 32); // psllq t1, 32
            try op(k, &PMULUDQ, a, b);
            try op(k, &PADDQ, a, t1);
            k.rc.setV(h - 4, a);
        },
        224, 225, 236, 237 => {
            // abs and neg: the sign bit.
            const pd = sub >= 236;
            const d = try k.rc.ownV(h - 2);
            const m = try k.rc.allocX();
            try ones(k, m);
            const abs = sub == 224 or sub == 236;
            const sh: u8 = if (pd) 63 else 31;
            // psrld/psrlq m, 1 for abs; pslld/psllq m, sh for neg.
            try opI(k, &.{ 0x0F, if (pd) 0x73 else 0x72 }, if (abs) 2 else 6, m, if (abs) 1 else sh);
            try ps(k, &.{ 0x0F, if (abs) 0x54 else 0x57 }, d, m); // andps, xorps
            k.rc.setV(h - 2, d);
        },
        227 => try un(k, h, null, &.{ 0x0F, 0x51 }),
        239 => try un(k, h, 0x66, &.{ 0x0F, 0x51 }),
        232, 233, 244, 245 => try minMax(k, sub, h),
        248 => {
            // NaN lanes to 0, cvttps2dq, then the lanes at or above 2^31
            // flip 0x80000000 to 0x7fffffff.
            const d = try k.rc.ownV(h - 2);
            const m = try copy(k, d);
            try psI(k, &.{ 0x0F, 0xC2 }, m, m, 7); // cmpps m, m, ord
            try ps(k, &.{ 0x0F, 0x54 }, d, m); // andps
            const ov = try konst(k, splat32(0x4f000000));
            try psI(k, &.{ 0x0F, 0xC2 }, ov, d, 2); // cmpps ov, d, le
            try k.enc(0xF3, false, &.{ 0x0F, 0x5B }, d, .{ .r = d }, false, &.{}); // cvttps2dq
            try op(k, &PXOR, d, ov);
            k.rc.setV(h - 2, d);
        },
        249 => {
            const d = try k.rc.ownV(h - 2);
            const z = try k.rc.allocX();
            try zero(k, z);
            try ps(k, &.{ 0x0F, 0x5F }, d, z); // maxps: NaN and negative to 0
            const t = try copy(k, d);
            try psK(k, &.{ 0x0F, 0x5C }, t, splat32(0x4f000000)); // subps 2^31
            try k.enc(0xF3, false, &.{ 0x0F, 0x5B }, t, .{ .r = t }, false, &.{});
            const m = try konst(k, splat32(0x4f000000));
            try psI(k, &.{ 0x0F, 0xC2 }, m, d, 2); // 2^31 <= d
            try op(k, &PAND, t, m);
            try setConst(k, z, splat32(0x4f800000));
            try psI(k, &.{ 0x0F, 0xC2 }, z, d, 2); // 2^32 <= d
            try k.enc(0xF3, false, &.{ 0x0F, 0x5B }, d, .{ .r = d }, false, &.{});
            try op(k, &PADDD, d, t);
            try op(k, &POR, d, z);
            k.rc.setV(h - 2, d);
        },
        250 => try un(k, h, null, &.{ 0x0F, 0x5B }), // cvtdq2ps
        251 => {
            // The high 16 bits times 65536 and the low 16 bits are exact;
            // their sum rounds once.
            const d = try k.rc.ownV(h - 2);
            const lo = try copy(k, d);
            try opK(k, &PAND, lo, splat32(0xffff));
            try opI(k, &.{ 0x0F, 0x72 }, 2, d, 16); // psrld d, 16
            try ps(k, &.{ 0x0F, 0x5B }, d, d);
            try ps(k, &.{ 0x0F, 0x5B }, lo, lo);
            try psK(k, &.{ 0x0F, 0x59 }, d, splat32(0x47800000)); // mulps 65536
            try ps(k, &.{ 0x0F, 0x58 }, d, lo);
            k.rc.setV(h - 2, d);
        },
        252 => {
            const d = try k.rc.ownV(h - 2);
            const m = try copy(k, d);
            try opI(k, &.{ 0x0F, 0xC2 }, m, m, 7); // cmppd m, m, ord
            try op(k, &.{ 0x0F, 0x54 }, d, m); // andpd
            try opK(k, &.{ 0x0F, 0x5D }, d, splat64(0x41dfffffffc00000)); // minpd 2^31 - 1
            try op(k, &.{ 0x0F, 0xE6 }, d, d); // cvttpd2dq
            k.rc.setV(h - 2, d);
        },
        253 => {
            const d = try k.rc.ownV(h - 2);
            const z = try k.rc.allocX();
            try zero(k, z);
            try op(k, &.{ 0x0F, 0x5F }, d, z); // maxpd
            try opK(k, &.{ 0x0F, 0x5D }, d, splat64(0x41efffffffe00000)); // minpd 2^32 - 1
            try opI(k, &.{ 0x0F, 0x3A, 0x09 }, d, d, 3 | 8); // roundpd trunc
            try opK(k, &.{ 0x0F, 0x58 }, d, splat64(0x4330000000000000)); // addpd 2^52
            try psI(k, &.{ 0x0F, 0xC6 }, d, z, 0x08); // shufps: lanes 0 and 2 of d, then 0
            k.rc.setV(h - 2, d);
        },
        254 => try un(k, h, 0xF3, &.{ 0x0F, 0xE6 }), // cvtdq2pd
        255 => {
            // 2^52 + x as the bits 0x43300000:x, minus 2^52.
            const d = try k.rc.ownV(h - 2);
            try psK(k, &.{ 0x0F, 0x14 }, d, splat32(0x43300000)); // unpcklps
            try opK(k, &.{ 0x0F, 0x5C }, d, splat64(0x4330000000000000)); // subpd
            k.rc.setV(h - 2, d);
        },
        else => return false,
    }
    return true;
}

fn not(k: anytype, d: u4) !void {
    const t = try k.rc.allocX();
    try ones(k, t);
    try op(k, &PXOR, d, t);
}

/// d = f(d) for the v128 at h - 2.
fn un(k: anytype, h: u32, pfx: ?u8, opc: []const u8) !void {
    const d = try k.rc.ownV(h - 2);
    try k.enc(pfx, false, opc, d, .{ .r = d }, false, &.{});
    k.rc.setV(h - 2, d);
}

fn load(k: anytype, ins: *const mod.Ins, sub: u16, h: u32) !bool {
    const n: u32 = switch (sub) {
        0 => 16,
        1...6, 10, 93 => 8,
        7 => 1,
        8 => 2,
        else => 4,
    };
    const m = try k.address(ins, h - 1, n) orelse return false;
    const d = try k.rc.allocX();
    switch (sub) {
        0 => try k.enc(0xF3, false, &.{ 0x0F, 0x6F }, d, .{ .m = m }, false, &.{}), // movdqu
        1...6 => {
            // pmovsxbw, pmovzxbw, pmovsxwd, pmovzxwd, pmovsxdq, pmovzxdq
            const o = [_]u8{ 0x20, 0x30, 0x23, 0x33, 0x25, 0x35 };
            try k.enc(0x66, false, &.{ 0x0F, 0x38, o[sub - 1] }, d, .{ .m = m }, false, &.{});
        },
        7 => {
            try k.enc(0x66, false, &.{ 0x0F, 0x3A, 0x20 }, d, .{ .m = m }, false, &.{0}); // pinsrb
            const z = try k.rc.allocX();
            try zero(k, z);
            try op(k, &PSHUFB, d, z);
        },
        8 => {
            try k.enc(0x66, false, &.{ 0x0F, 0xC4 }, d, .{ .m = m }, false, &.{0}); // pinsrw
            try k.enc(0xF2, false, &.{ 0x0F, 0x70 }, d, .{ .r = d }, false, &.{0}); // pshuflw
            try opI(k, &PSHUFD, d, d, 0);
        },
        9, 92 => {
            try k.enc(0x66, false, &.{ 0x0F, 0x6E }, d, .{ .m = m }, false, &.{}); // movd
            if (sub == 9) try opI(k, &PSHUFD, d, d, 0);
        },
        else => {
            try k.enc(0xF3, false, &.{ 0x0F, 0x7E }, d, .{ .m = m }, false, &.{}); // movq
            if (sub == 10) try op(k, &PUNPCKLQDQ, d, d);
        },
    }
    k.rc.setV(h - 1, d);
    return true;
}

/// i8x16.shuffle with the constant lanes `sel`: pshufb of each operand
/// with the lanes that it gives, and the OR.
fn shuffle(k: anytype, sel: u128, h: u32) !void {
    var ma: u128 = 0;
    var mb: u128 = 0;
    var from_a = false;
    var from_b = false;
    for (0..16) |i| {
        const s: u8 = @truncate(sel >> @intCast(8 * i));
        const sh: u7 = @intCast(8 * i);
        if (s < 16) {
            ma |= @as(u128, s) << sh;
            mb |= @as(u128, 0x80) << sh;
            from_a = true;
        } else {
            ma |= @as(u128, 0x80) << sh;
            mb |= @as(u128, s - 16) << sh;
            from_b = true;
        }
    }
    const b = try k.rc.ownV(h - 2);
    const a = try k.rc.ownV(h - 4);
    if (from_a) try opK(k, &PSHUFB, a, ma);
    if (from_b) {
        try opK(k, &PSHUFB, b, mb);
        if (from_a) try op(k, &POR, a, b) else try mov(k, a, b);
    }
    k.rc.setV(h - 4, a);
}

fn splat(k: anytype, sub: u16, h: u32) !void {
    if (sub == 19 or sub == 20) {
        const d = try k.rc.ownX(h - 1, sub == 19);
        if (sub == 19) try opI(k, &PSHUFD, d, d, 0) else try op(k, &PUNPCKLQDQ, d, d);
        k.rc.setV(h - 1, d);
        return;
    }
    const r = try k.rc.toG(h - 1);
    const d = try k.rc.allocX();
    try k.enc(0x66, sub == 18, &.{ 0x0F, 0x6E }, d, .{ .r = r }, false, &.{}); // movd, movq
    switch (sub) {
        15 => {
            const z = try k.rc.allocX();
            try zero(k, z);
            try op(k, &PSHUFB, d, z);
        },
        16 => {
            try k.enc(0xF2, false, &.{ 0x0F, 0x70 }, d, .{ .r = d }, false, &.{0});
            try opI(k, &PSHUFD, d, d, 0);
        },
        17 => try opI(k, &PSHUFD, d, d, 0),
        else => try op(k, &PUNPCKLQDQ, d, d),
    }
    k.rc.setV(h - 1, d);
}

/// extract_lane and replace_lane.
fn lane(k: anytype, sub: u16, l: u8, h: u32) !void {
    switch (sub) {
        21, 22, 24, 25, 27, 29 => {
            const v = try k.rc.toV(h - 2);
            const r = try k.rc.allocG();
            switch (sub) {
                21, 22 => {
                    try k.enc(0x66, false, &.{ 0x0F, 0x3A, 0x14 }, v, .{ .r = r }, false, &.{l}); // pextrb
                    if (sub == 21) try k.enc(null, false, &.{ 0x0F, 0xBE }, r, .{ .r = r }, true, &.{});
                },
                24, 25 => {
                    try k.enc(0x66, false, &.{ 0x0F, 0xC5 }, r, .{ .r = v }, false, &.{l}); // pextrw
                    if (sub == 24) try k.enc(null, false, &.{ 0x0F, 0xBF }, r, .{ .r = r }, false, &.{});
                },
                27 => if (l == 0)
                    try k.enc(0x66, false, &.{ 0x0F, 0x7E }, v, .{ .r = r }, false, &.{})
                else
                    try k.enc(0x66, false, &.{ 0x0F, 0x3A, 0x16 }, v, .{ .r = r }, false, &.{l}),
                else => if (l == 0)
                    try k.enc(0x66, true, &.{ 0x0F, 0x7E }, v, .{ .r = r }, false, &.{})
                else
                    try k.enc(0x66, true, &.{ 0x0F, 0x3A, 0x16 }, v, .{ .r = r }, false, &.{l}),
            }
            k.rc.vs[h - 2] = .{ .k = .gpr, .r = r };
        },
        31, 33 => {
            const v = try k.rc.toV(h - 2);
            const d = try k.rc.allocX();
            if (sub == 31) {
                // insertps: lane l to lane 0, and zeros in lanes 1 to 3,
                // as an f32 of the cache has zeros above its 4 bytes.
                try opI(k, &.{ 0x0F, 0x3A, 0x21 }, d, v, l << 6 | 0x0E);
            } else {
                try opI(k, &PSHUFD, d, v, if (l == 0) 0x44 else 0xEE);
            }
            k.rc.vs[h - 2] = .{ .k = .xmm, .r = d, .f32 = sub == 31 };
        },
        23, 26, 28, 30 => {
            const r = try k.rc.toG(h - 1);
            const d = try k.rc.ownV(h - 3);
            switch (sub) {
                23 => try k.enc(0x66, false, &.{ 0x0F, 0x3A, 0x20 }, d, .{ .r = r }, false, &.{l}),
                26 => try k.enc(0x66, false, &.{ 0x0F, 0xC4 }, d, .{ .r = r }, false, &.{l}),
                28 => try k.enc(0x66, false, &.{ 0x0F, 0x3A, 0x22 }, d, .{ .r = r }, false, &.{l}),
                else => try k.enc(0x66, true, &.{ 0x0F, 0x3A, 0x22 }, d, .{ .r = r }, false, &.{l}),
            }
            k.rc.setV(h - 3, d);
        },
        32 => {
            const x = try k.rc.toX(h - 1, true);
            const d = try k.rc.ownV(h - 3);
            try opI(k, &.{ 0x0F, 0x3A, 0x21 }, d, x, l << 4); // insertps
            k.rc.setV(h - 3, d);
        },
        else => {
            const x = try k.rc.toX(h - 1, false);
            const d = try k.rc.ownV(h - 3);
            if (l == 0) {
                try k.enc(0xF2, false, &.{ 0x0F, 0x10 }, d, .{ .r = x }, false, &.{}); // movsd
            } else {
                try ps(k, &.{ 0x0F, 0x16 }, d, x); // movlhps
            }
            k.rc.setV(h - 3, d);
        },
    }
}

/// any_true, all_true, and bitmask: an i32 from a v128.
fn toInt(k: anytype, sub: u16, h: u32) !void {
    const v = try k.rc.toV(h - 2);
    const r = try k.rc.allocG();
    switch (sub) {
        83 => {
            try op(k, &.{ 0x0F, 0x38, 0x17 }, v, v); // ptest
            try k.setcc(.ne, r);
            try k.movzx8(r, r);
        },
        99, 131, 163, 195 => {
            const t = try k.rc.allocX();
            try zero(k, t);
            try op(k, switch (sub) {
                99 => &PCMPEQB,
                131 => &PCMPEQW,
                163 => &PCMPEQD,
                else => &PCMPEQQ,
            }, t, v);
            try op(k, &.{ 0x0F, 0x38, 0x17 }, t, t); // ptest: ZF when no lane is 0
            try k.setcc(.e, r);
            try k.movzx8(r, r);
        },
        100 => try k.enc(0x66, false, &.{ 0x0F, 0xD7 }, r, .{ .r = v }, false, &.{}), // pmovmskb
        132 => {
            const t = try copy(k, v);
            try op(k, &.{ 0x0F, 0x63 }, t, t); // packsswb keeps the signs
            try k.enc(0x66, false, &.{ 0x0F, 0xD7 }, r, .{ .r = t }, false, &.{});
            try k.movzx8(r, r);
        },
        164 => try k.enc(null, false, &MOVMSKPS, r, .{ .r = v }, false, &.{}),
        else => try k.enc(0x66, false, &MOVMSKPS, r, .{ .r = v }, false, &.{}), // movmskpd
    }
    k.rc.vs[h - 2] = .{ .k = .gpr, .r = r };
}

/// The low or the high half of `d`, widened in place.
fn extend(k: anytype, d: u4, base: u16, unsigned: bool, high: bool) !void {
    if (high) try opI(k, &PSRLDQ_IMM, 3, d, 8); // psrldq d, 8
    const o: u8 = @as(u8, switch (base) {
        135 => 0x20,
        167 => 0x23,
        else => 0x25,
    }) + @as(u8, if (unsigned) 0x10 else 0);
    try op(k, &.{ 0x0F, 0x38, o }, d, d);
}

fn extmul(k: anytype, sub: u16, h: u32) !bool {
    const b = try k.rc.ownV(h - 2);
    const a = try k.rc.ownV(h - 4);
    switch (sub) {
        156...159 => {
            const i = sub - 156;
            try extend(k, a, 135, i >= 2, i & 1 == 1);
            try extend(k, b, 135, i >= 2, i & 1 == 1);
            try op(k, &PMULLW, a, b);
        },
        188...191 => {
            // The low and the high 16 bits of each product, interleaved.
            const i = sub - 188;
            const hi = try copy(k, a);
            try op(k, &.{ 0x0F, if (i >= 2) 0xE4 else 0xE5 }, hi, b); // pmulhuw, pmulhw
            try op(k, &PMULLW, a, b);
            try op(k, &.{ 0x0F, if (i & 1 == 1) 0x69 else 0x61 }, a, hi); // punpckhwd, punpcklwd
        },
        else => {
            // pmuldq and pmuludq multiply lanes 0 and 2.
            const i = sub - 220;
            const sel: u8 = if (i & 1 == 1) 0xFA else 0x50;
            try opI(k, &PSHUFD, a, a, sel);
            try opI(k, &PSHUFD, b, b, sel);
            if (i >= 2) try op(k, &PMULUDQ, a, b) else try op(k, &.{ 0x0F, 0x38, 0x28 }, a, b);
        },
    }
    k.rc.setV(h - 4, a);
    return true;
}

/// The shifts: the count is the i32 at h - 1, modulo the lane width.
fn shift(k: anytype, sub: u16, h: u32) !bool {
    const shape: u2 = if (sub >= 203) 3 else if (sub >= 171) 2 else if (sub >= 139) 1 else 0;
    const kind = sub - @as(u16, switch (shape) {
        0 => 107,
        1 => 139,
        2 => 171,
        3 => 203,
    }); // 0 shl, 1 shr_s, 2 shr_u
    const bits: u64 = @as(u64, 8) << shape;
    const e = k.rc.vs[h - 1];
    if (shape == 0 and e.k != .imm) return false;
    // The /r field of the immediate forms: 6 shl, 4 sar, 2 shr.
    const ext: u4 = switch (kind) {
        0 => 6,
        1 => 4,
        else => 2,
    };
    if (e.k == .imm) {
        const n: u8 = @intCast(e.v % bits);
        const d = try k.rc.ownV(h - 3);
        switch (shape) {
            0 => {
                if (kind == 1) {
                    // Each byte as the high byte of a word, an arithmetic
                    // shift of 8 + n, and a pack that keeps the values.
                    const t = try copy(k, d);
                    try op(k, &.{ 0x0F, 0x60 }, d, d); // punpcklbw
                    try op(k, &.{ 0x0F, 0x68 }, t, t); // punpckhbw
                    try opI(k, &.{ 0x0F, 0x71 }, 4, d, 8 + n);
                    try opI(k, &.{ 0x0F, 0x71 }, 4, t, 8 + n);
                    try op(k, &.{ 0x0F, 0x63 }, d, t); // packsswb
                } else {
                    try opI(k, &.{ 0x0F, 0x71 }, ext, d, n);
                    const keep: u8 = if (kind == 0) @truncate(@as(u16, 0xff) << @intCast(n)) else @as(u8, 0xff) >> @intCast(n);
                    try opK(k, &PAND, d, splat8(keep));
                }
            },
            3 => if (kind == 1) {
                try sarQ(k, d, null, n);
            } else {
                try opI(k, &.{ 0x0F, 0x73 }, ext, d, n);
            },
            else => try opI(k, &.{ 0x0F, if (shape == 1) 0x71 else 0x72 }, ext, d, n),
        }
        k.rc.setV(h - 3, d);
        return true;
    }
    const r = try k.rc.toG(h - 1);
    const c = try k.rc.allocG();
    try k.movRR(false, c, r);
    try k.alu(.@"and", false, c, .{ .imm = @intCast(bits - 1) });
    const cx = try k.rc.allocX();
    try k.enc(0x66, false, &.{ 0x0F, 0x6E }, cx, .{ .r = c }, false, &.{}); // movd
    const d = try k.rc.ownV(h - 3);
    if (shape == 3 and kind == 1) {
        try sarQ(k, d, cx, 0);
    } else {
        // psllw psraw psrlw, pslld psrad psrld, psllq psrlq
        const o: u8 = @as(u8, switch (kind) {
            0 => 0xF1,
            1 => 0xE1,
            else => 0xD1,
        }) + @as(u8, shape) - 1;
        try op(k, &.{ 0x0F, o }, d, cx);
    }
    k.rc.setV(h - 3, d);
    return true;
}

/// i64x2.shr_s: ((x ^ m) >> n) ^ m with m the sign mask, by the count in
/// `cx` or by `n`.
fn sarQ(k: anytype, d: u4, cx: ?u4, n: u8) !void {
    const m = try k.rc.allocX();
    try zero(k, m);
    try op(k, &PCMPGTQ, m, d);
    try op(k, &PXOR, d, m);
    if (cx) |c| try op(k, &.{ 0x0F, 0xD3 }, d, c) else try opI(k, &.{ 0x0F, 0x73 }, 2, d, n);
    try op(k, &PXOR, d, m);
}

/// f32x4 and f64x2 min and max as `simd.zig` gives them: the canonical NaN
/// for a NaN lane, and for equal lanes the OR (min) or the AND (max) of
/// the bits, so -0 is below +0.
fn minMax(k: anytype, sub: u16, h: u32) !void {
    const pd = sub >= 244;
    const is_min = sub == 232 or sub == 244;
    const pfx: ?u8 = if (pd) 0x66 else null;
    const o: u8 = if (is_min) 0x5D else 0x5F;
    const b = try k.rc.toV(h - 2);
    const a = try k.rc.ownV(h - 4);
    // t = min(b, a), a = min(a, b), u = the NaN lanes.
    const t = try copy(k, b);
    try k.enc(pfx, false, &.{ 0x0F, o }, t, .{ .r = a }, false, &.{});
    const u = try copy(k, a);
    try k.enc(pfx, false, &.{ 0x0F, 0xC2 }, u, .{ .r = b }, false, &.{3}); // unord
    try k.enc(pfx, false, &.{ 0x0F, o }, a, .{ .r = b }, false, &.{});
    try k.enc(pfx, false, &.{ 0x0F, if (is_min) 0x56 else 0x54 }, a, .{ .r = t }, false, &.{}); // orps, andps
    // t = (a & ~u) | (u & nan)
    try mov(k, t, u);
    try k.enc(pfx, false, &.{ 0x0F, 0x55 }, t, .{ .r = a }, false, &.{}); // andnps: ~u & a
    const nan: u128 = if (pd) splat64(0x7ff8000000000000) else splat32(0x7fc00000);
    try k.ripOp(pfx, &.{ 0x0F, 0x54 }, u, try k.constV(nan)); // andps u, nan
    try k.enc(pfx, false, &.{ 0x0F, 0x56 }, t, .{ .r = u }, false, &.{}); // orps
    k.rc.setV(h - 4, t);
}

/// select of two v128 on the i32 at h - 1.
pub fn select(k: anytype, h: u32) !void {
    const c = try k.rc.toG(h - 1);
    const b = try k.rc.ownV(h - 3);
    const d = try k.rc.ownV(h - 5);
    // The mask of the condition: all ones when c is 0, then a blend.
    const m = try k.rc.allocX();
    try k.enc(0x66, false, &.{ 0x0F, 0x6E }, m, .{ .r = c }, false, &.{}); // movd
    try opI(k, &PSHUFD, m, m, 0);
    const z = try k.rc.allocX();
    try zero(k, z);
    try op(k, &PCMPEQD, m, z); // m: all ones where c == 0
    try op(k, &PXOR, b, d);
    try op(k, &PAND, b, m);
    try op(k, &PXOR, d, b);
    k.rc.setV(h - 5, d);
}
