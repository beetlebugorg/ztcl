//! The fixed-width SIMD of WebAssembly (v128) in the arm64 JIT.
//!
//! `instruction` writes the code of one SIMD instruction for the compiler
//! of `jit_a64.zig` with the instructions of Advanced SIMD (NEON, the Arm
//! ARM, section C7), or gives false, and the compiler calls the helper,
//! which runs the code of the interpreter (`simd.zig`). A v128 operand is
//! in its two slots or in one of the scratch registers v0 to v7 and v16 to
//! v23 (the `wide` entries of `jit_cache.zig`). v30 and v31 are the pair
//! of tables of `tbl` for `i8x16.shuffle`; the cache does not use them.
//!
//! The results are the results of `simd.zig`, bit for bit. Most wasm
//! instructions are one NEON instruction: `fcvtzs` and `fcvtzu` saturate
//! and give 0 for a NaN, `sqrdmulh` is `q15mulr_sat_s`, and `tbl` gives 0
//! for an index past the table. `fmin` and `fmax` order -0 below +0 as
//! wasm does; a NaN lane gets the canonical NaN of `simd.zig` with a
//! mask of the ordered lanes.
//!
//! The constants are 16-byte values after the trap stubs of each function
//! (`Compiler.constV`), and `adr` reaches them.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const mod = @import("module.zig");

const X16: u5 = 16;
const X17: u5 = 17;
const ZR: u5 = 31;
const T0: u5 = 30;
const T1: u5 = 31;

fn u(r: u5) u32 {
    return r;
}

/// The size field of an integer vector instruction (bits 22 and 23):
/// 0 for bytes, 1 for halves, 2 for words, 3 for doublewords.
fn sz(s: u2) u32 {
    return @as(u32, s) << 22;
}

/// The sz bit of a float vector instruction: 1 for f64.
fn fsz(d: bool) u32 {
    return if (d) 0x00400000 else 0;
}

/// A vector instruction with three registers.
fn v3(k: anytype, base: u32, d: u5, n: u5, m: u5) !void {
    try k.w(base | u(m) << 16 | u(n) << 5 | d);
}

/// A vector instruction with two registers.
fn v2(k: anytype, base: u32, d: u5, n: u5) !void {
    try k.w(base | u(n) << 5 | d);
}

fn mov(k: anytype, d: u5, n: u5) !void {
    if (d != n) try v3(k, 0x4EA01C00, d, n, n); // orr d, n, n
}

fn not(k: anytype, d: u5, n: u5) !void {
    try v2(k, 0x6E205800, d, n);
}

fn copy(k: anytype, s: u5) !u5 {
    const d = try k.rc.allocX();
    try mov(k, d, s);
    return d;
}

fn setConst(k: anytype, d: u5, v: u128) !void {
    if (v == 0) return k.w(0x6F00E400 | u(d)); // movi d.2d, #0
    if (v == ~@as(u128, 0)) return k.w(0x6F07E7E0 | u(d));
    try k.s.adr(.x16, try k.constV(v));
    try k.w(0x3DC00000 | u(X16) << 5 | d); // ldr q, [x16]
}

fn konst(k: anytype, v: u128) !u5 {
    const d = try k.rc.allocX();
    try setConst(k, d, v);
    return d;
}

fn splat32(v: u32) u128 {
    return @as(u128, v) * 0x00000001_00000001_00000001_00000001;
}

fn splat64(v: u64) u128 {
    return @as(u128, v) << 64 | v;
}

const AND: u32 = 0x4E201C00;
const BIC: u32 = 0x4E601C00;
const ORR: u32 = 0x4EA01C00;
const EOR: u32 = 0x6E201C00;
const BSL: u32 = 0x6E601C00;
const CMEQ: u32 = 0x6E208C00;
const CMGT: u32 = 0x4E203400;
const CMHI: u32 = 0x6E203400;
const CMGE: u32 = 0x4E203C00;
const CMHS: u32 = 0x6E203C00;
const FCMEQ: u32 = 0x4E20E400;
const FCMGT: u32 = 0x6EA0E400;
const FCMGE: u32 = 0x6E20E400;
const TBL1: u32 = 0x4E000000;

/// A binary operation that is one instruction: the word, and the operands
/// in the order of wasm (false) or swapped (true).
const Bin = struct { w: u32, rev: bool = false, not: bool = false };

fn icmp(base: u16, sub: u16, s: u2) Bin {
    return switch (sub - base) {
        0 => .{ .w = CMEQ | sz(s) },
        1 => .{ .w = CMEQ | sz(s), .not = true },
        2 => .{ .w = CMGT | sz(s), .rev = true },
        3 => .{ .w = CMHI | sz(s), .rev = true },
        4 => .{ .w = CMGT | sz(s) },
        5 => .{ .w = CMHI | sz(s) },
        6 => .{ .w = CMGE | sz(s), .rev = true },
        7 => .{ .w = CMHS | sz(s), .rev = true },
        8 => .{ .w = CMGE | sz(s) },
        else => .{ .w = CMHS | sz(s) },
    };
}

fn fcmp(base: u16, sub: u16, d: bool) Bin {
    return switch (sub - base) {
        0 => .{ .w = FCMEQ | fsz(d) },
        1 => .{ .w = FCMEQ | fsz(d), .not = true },
        2 => .{ .w = FCMGT | fsz(d), .rev = true },
        3 => .{ .w = FCMGT | fsz(d) },
        4 => .{ .w = FCMGE | fsz(d), .rev = true },
        else => .{ .w = FCMGE | fsz(d) },
    };
}

fn binOf(sub: u16) ?Bin {
    return switch (sub) {
        14 => .{ .w = TBL1 },
        35...44 => icmp(35, sub, 0),
        45...54 => icmp(45, sub, 1),
        55...64 => icmp(55, sub, 2),
        65...70 => fcmp(65, sub, false),
        71...76 => fcmp(71, sub, true),
        214 => .{ .w = CMEQ | sz(3) },
        215 => .{ .w = CMEQ | sz(3), .not = true },
        216 => .{ .w = CMGT | sz(3), .rev = true },
        217 => .{ .w = CMGT | sz(3) },
        218 => .{ .w = CMGE | sz(3), .rev = true },
        219 => .{ .w = CMGE | sz(3) },
        78 => .{ .w = AND },
        79 => .{ .w = BIC },
        80 => .{ .w = ORR },
        81 => .{ .w = EOR },
        110 => .{ .w = 0x4E208400 },
        111 => .{ .w = 0x4E200C00 },
        112 => .{ .w = 0x6E200C00 },
        113 => .{ .w = 0x6E208400 },
        114 => .{ .w = 0x4E202C00 },
        115 => .{ .w = 0x6E202C00 },
        118 => .{ .w = 0x4E206C00 },
        119 => .{ .w = 0x6E206C00 },
        120 => .{ .w = 0x4E206400 },
        121 => .{ .w = 0x6E206400 },
        123 => .{ .w = 0x6E201400 },
        130 => .{ .w = 0x6E60B400 }, // sqrdmulh
        142 => .{ .w = 0x4E208400 | sz(1) },
        143 => .{ .w = 0x4E200C00 | sz(1) },
        144 => .{ .w = 0x6E200C00 | sz(1) },
        145 => .{ .w = 0x6E208400 | sz(1) },
        146 => .{ .w = 0x4E202C00 | sz(1) },
        147 => .{ .w = 0x6E202C00 | sz(1) },
        149 => .{ .w = 0x4E209C00 | sz(1) },
        150 => .{ .w = 0x4E206C00 | sz(1) },
        151 => .{ .w = 0x6E206C00 | sz(1) },
        152 => .{ .w = 0x4E206400 | sz(1) },
        153 => .{ .w = 0x6E206400 | sz(1) },
        155 => .{ .w = 0x6E201400 | sz(1) },
        174 => .{ .w = 0x4E208400 | sz(2) },
        177 => .{ .w = 0x6E208400 | sz(2) },
        181 => .{ .w = 0x4E209C00 | sz(2) },
        182 => .{ .w = 0x4E206C00 | sz(2) },
        183 => .{ .w = 0x6E206C00 | sz(2) },
        184 => .{ .w = 0x4E206400 | sz(2) },
        185 => .{ .w = 0x6E206400 | sz(2) },
        206 => .{ .w = 0x4E208400 | sz(3) },
        209 => .{ .w = 0x6E208400 | sz(3) },
        228 => .{ .w = 0x4E20D400 },
        229 => .{ .w = 0x4EA0D400 },
        230 => .{ .w = 0x6E20DC00 },
        231 => .{ .w = 0x6E20FC00 },
        240 => .{ .w = 0x4E20D400 | fsz(true) },
        241 => .{ .w = 0x4EA0D400 | fsz(true) },
        242 => .{ .w = 0x6E20DC00 | fsz(true) },
        243 => .{ .w = 0x6E20FC00 | fsz(true) },
        else => null,
    };
}

/// The unary operations that are one instruction `d = op(n)`.
fn unOf(sub: u16) ?u32 {
    return switch (sub) {
        77 => 0x6E205800, // not
        94 => 0x0E616800, // fcvtn
        95 => 0x0E617800, // fcvtl
        96 => 0x4E20B800, // abs
        97 => 0x6E20B800, // neg
        98 => 0x4E205800, // cnt
        103 => 0x4EA18800, // frintp
        104 => 0x4E219800, // frintm
        105 => 0x4EA19800, // frintz
        106 => 0x4E218800, // frintn
        116 => 0x4EA18800 | fsz(true),
        117 => 0x4E219800 | fsz(true),
        122 => 0x4EA19800 | fsz(true),
        148 => 0x4E218800 | fsz(true),
        124 => 0x4E202800, // saddlp
        125 => 0x6E202800, // uaddlp
        126 => 0x4E202800 | sz(1),
        127 => 0x6E202800 | sz(1),
        128 => 0x4E20B800 | sz(1),
        129 => 0x6E20B800 | sz(1),
        160 => 0x4E20B800 | sz(2),
        161 => 0x6E20B800 | sz(2),
        192 => 0x4E20B800 | sz(3),
        193 => 0x6E20B800 | sz(3),
        // sxtl, sxtl2, uxtl, uxtl2 of bytes, halves, and words.
        135 => 0x0F08A400,
        136 => 0x4F08A400,
        137 => 0x2F08A400,
        138 => 0x6F08A400,
        167 => 0x0F10A400,
        168 => 0x4F10A400,
        169 => 0x2F10A400,
        170 => 0x6F10A400,
        199 => 0x0F20A400,
        200 => 0x4F20A400,
        201 => 0x2F20A400,
        202 => 0x6F20A400,
        224 => 0x4EA0F800, // fabs
        225 => 0x6EA0F800, // fneg
        227 => 0x6EA1F800, // fsqrt
        236 => 0x4EA0F800 | fsz(true),
        237 => 0x6EA0F800 | fsz(true),
        239 => 0x6EA1F800 | fsz(true),
        248 => 0x4EA1B800, // fcvtzs
        249 => 0x6EA1B800, // fcvtzu
        250 => 0x4E21D800, // scvtf
        251 => 0x6E21D800, // ucvtf
        else => null,
    };
}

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
        const m = try k.rc.toV(if (b.rev) h - 4 else h - 2);
        const n = try k.rc.toV(if (b.rev) h - 2 else h - 4);
        const d = try k.rc.allocX();
        try v3(k, b.w, d, n, m);
        if (b.not) try not(k, d, d);
        k.rc.setV(h - 4, d);
        return true;
    }
    if (unOf(sub)) |word| {
        const n = try k.rc.toV(h - 2);
        const d = try k.rc.allocX();
        try v2(k, word, d, n);
        k.rc.setV(h - 2, d);
        return true;
    }
    switch (sub) {
        0...10, 92, 93 => return load(k, ins, sub, h),
        11 => {
            const v = try k.rc.toV(h - 2);
            const ix = try k.address(ins, h - 3, 16) orelse return false;
            try k.memR(0x3C800000, v, 22, ix); // str q
        },
        12 => {
            const d = try konst(k, k.m.v128s[ins.a]);
            k.rc.setV(h, d);
        },
        13 => {
            // tbl with the table v30:v31.
            const b = try k.rc.toV(h - 2);
            const a = try k.rc.toV(h - 4);
            try mov(k, T0, a);
            try mov(k, T1, b);
            const d = try konst(k, k.m.v128s[ins.a]);
            try v3(k, 0x4E002000, d, T0, d);
            k.rc.setV(h - 4, d);
        },
        15...18 => {
            const r = try k.rc.toG(h - 1);
            const d = try k.rc.allocX();
            const imm5: u32 = switch (sub) {
                15 => 1,
                16 => 2,
                17 => 4,
                else => 8,
            };
            try v2(k, 0x4E000C00 | imm5 << 16, d, r); // dup d, w/x
            k.rc.setV(h - 1, d);
        },
        19, 20 => {
            const x = try k.rc.toX(h - 1, sub == 19);
            const d = try k.rc.allocX();
            try v2(k, if (sub == 19) 0x4E040400 else 0x4E080400, d, x); // dup d, x[0]
            k.rc.setV(h - 1, d);
        },
        21...34 => try lane(k, sub, @intCast(ins.b), h),
        82 => {
            // bsl: the mask c picks x, else y.
            const c = try k.rc.toV(h - 2);
            const y = try k.rc.toV(h - 4);
            const x = try k.rc.toV(h - 6);
            const d = try copy(k, c);
            try v3(k, BSL, d, x, y);
            k.rc.setV(h - 6, d);
        },
        83, 99, 131, 163, 195 => {
            const v = try k.rc.toV(h - 2);
            const t = try k.rc.allocX();
            const r = try k.rc.allocG();
            switch (sub) {
                83 => try v2(k, 0x6EB0A800, t, v), // umaxv s
                99 => try v2(k, 0x6E31A800, t, v), // uminv b
                131 => try v2(k, 0x6E71A800, t, v), // uminv h
                163 => try v2(k, 0x6EB1A800, t, v), // uminv s
                else => {
                    try v2(k, 0x4EE09800, t, v); // cmeq t.2d, v.2d, #0
                    try v2(k, 0x6EB0A800, t, t); // umaxv s
                },
            }
            try v2(k, 0x1E260000, r, t); // fmov w, s
            try k.cmp(false, r, .{ .imm = 0 });
            try k.cset(r, if (sub == 195) .eq else .ne);
            k.rc.vs[h - 2] = .{ .k = .gpr, .r = r };
        },
        100, 132, 164, 196 => try bitmask(k, sub, h),
        84...87 => {
            // A load of the lane into t, then ins.
            const d = try k.rc.ownV(h - 2);
            const t = try k.rc.allocX();
            const i: u5 = @intCast(sub - 84);
            const ix = try k.address(ins, h - 3, @as(u32, 1) << i) orelse return false;
            const ld = [_]u32{ 0x3C400000, 0x7C400000, 0xBC400000, 0xFC400000 };
            try k.memR(ld[i], t, 22, ix);
            const l: u32 = @intCast(ins.a >> 24);
            const imm5: u32 = (l << 1 | 1) << i;
            try v2(k, 0x6E000400 | imm5 << 16, d, t); // ins d[l], t[0]
            k.rc.setV(h - 3, d);
        },
        88...91 => {
            const v = try k.rc.toV(h - 2);
            const t = try k.rc.allocX();
            const i: u5 = @intCast(sub - 88);
            const l: u32 = @intCast(ins.a >> 24);
            const imm5: u32 = (l << 1 | 1) << i;
            try v2(k, 0x5E000400 | imm5 << 16, t, v); // dup t, v[l]
            const ix = try k.address(ins, h - 3, @as(u32, 1) << i) orelse return false;
            const st = [_]u32{ 0x3C000000, 0x7C000000, 0xBC000000, 0xFC000000 };
            try k.memR(st[i], t, 22, ix);
        },
        101, 102, 133, 134 => {
            // sqxtn or sqxtun of a, then the high half from b.
            const b = try k.rc.toV(h - 2);
            const a = try k.rc.toV(h - 4);
            const d = try k.rc.allocX();
            const s: u32 = if (sub >= 133) sz(1) else 0;
            const lo: u32 = (if (sub == 101 or sub == 133) @as(u32, 0x0E214800) else 0x2E212800) | s;
            try v2(k, lo, d, a);
            try v2(k, lo | 0x40000000, d, b);
            k.rc.setV(h - 4, d);
        },
        107...109, 139...141, 171...173, 203...205 => return shift(k, sub, h),
        156...159, 188...191, 220...223 => {
            // smull, smull2, umull, umull2
            const b = try k.rc.toV(h - 2);
            const a = try k.rc.toV(h - 4);
            const d = try k.rc.allocX();
            const base: u16 = if (sub >= 220) 220 else if (sub >= 188) 188 else 156;
            const s: u2 = if (sub >= 220) 2 else if (sub >= 188) 1 else 0;
            const i = sub - base;
            const word: u32 = (if (i >= 2) @as(u32, 0x2E20C000) else 0x0E20C000) | (if (i & 1 == 1) @as(u32, 0x40000000) else 0) | sz(s);
            try v3(k, word, d, a, b);
            k.rc.setV(h - 4, d);
        },
        186 => {
            // smull of the low and the high halves, then addp of the pairs.
            const b = try k.rc.toV(h - 2);
            const a = try k.rc.toV(h - 4);
            const lo = try k.rc.allocX();
            const hi = try k.rc.allocX();
            try v3(k, 0x0E20C000 | sz(1), lo, a, b);
            try v3(k, 0x4E20C000 | sz(1), hi, a, b);
            try v3(k, 0x4EA0BC00, lo, lo, hi);
            k.rc.setV(h - 4, lo);
        },
        213 => {
            // i64x2.mul in the integer registers.
            const b = try k.rc.toV(h - 2);
            const a = try k.rc.toV(h - 4);
            const d = try copy(k, a);
            const r1 = try k.rc.allocG();
            const r2 = try k.rc.allocG();
            for (0..2) |l| {
                const imm5: u32 = if (l == 0) 8 else 0x18;
                try v2(k, 0x4E003C00 | imm5 << 16, r1, a); // umov x, a.d[l]
                try v2(k, 0x4E003C00 | imm5 << 16, r2, b);
                try k.w(0x9B007C00 | u(r2) << 16 | u(r1) << 5 | r1); // mul
                try v2(k, 0x4E001C00 | imm5 << 16, d, r1); // ins d.d[l], x
            }
            k.rc.setV(h - 4, d);
        },
        232, 233, 244, 245 => {
            // fmin or fmax, and the canonical NaN where a lane is NaN.
            const pd = sub >= 244;
            const b = try k.rc.toV(h - 2);
            const a = try k.rc.toV(h - 4);
            const r = try k.rc.allocX();
            const is_min = sub == 232 or sub == 244;
            try v3(k, (if (is_min) @as(u32, 0x4EA0F400) else 0x4E20F400) | fsz(pd), r, a, b);
            const m = try k.rc.allocX();
            const t = try k.rc.allocX();
            try v3(k, FCMEQ | fsz(pd), m, a, a);
            try v3(k, FCMEQ | fsz(pd), t, b, b);
            try v3(k, AND, m, m, t);
            try setConst(k, t, if (pd) splat64(0x7ff8000000000000) else splat32(0x7fc00000));
            try v3(k, BSL, m, r, t);
            k.rc.setV(h - 4, m);
        },
        234, 235, 246, 247 => {
            // pmin: y < x ? y : x; pmax: x < y ? y : x.
            const pd = sub >= 246;
            const y = try k.rc.toV(h - 2);
            const x = try k.rc.toV(h - 4);
            const m = try k.rc.allocX();
            if (sub == 234 or sub == 246) {
                try v3(k, FCMGT | fsz(pd), m, x, y);
            } else {
                try v3(k, FCMGT | fsz(pd), m, y, x);
            }
            try v3(k, BSL, m, y, x);
            k.rc.setV(h - 4, m);
        },
        252, 253 => {
            // fcvtzs or fcvtzu to 64 bits, then sqxtn or uqxtn to 32 bits;
            // the high lanes are zero.
            const n = try k.rc.toV(h - 2);
            const d = try k.rc.allocX();
            try v2(k, if (sub == 252) 0x4EE1B800 else 0x6EE1B800, d, n);
            try v2(k, if (sub == 252) 0x0EA14800 else 0x2EA14800, d, d);
            k.rc.setV(h - 2, d);
        },
        254, 255 => {
            const n = try k.rc.toV(h - 2);
            const d = try k.rc.allocX();
            try v2(k, if (sub == 254) 0x0F20A400 else 0x2F20A400, d, n); // sxtl, uxtl
            try v2(k, if (sub == 254) 0x4E61D800 else 0x6E61D800, d, d); // scvtf, ucvtf
            k.rc.setV(h - 2, d);
        },
        else => return false,
    }
    return true;
}

fn load(k: anytype, ins: *const mod.Ins, sub: u16, h: u32) !bool {
    const n: u32 = switch (sub) {
        0 => 16,
        1...6, 10, 93 => 8,
        7 => 1,
        8 => 2,
        else => 4,
    };
    const d = try k.rc.allocX();
    const ix = try k.address(ins, h - 1, n) orelse return false;
    const ld: u32 = switch (n) {
        16 => 0x3CC00000,
        8 => 0xFC400000,
        4 => 0xBC400000,
        2 => 0x7C400000,
        else => 0x3C400000,
    };
    try k.memR(ld, d, 22, ix);
    switch (sub) {
        1 => try v2(k, 0x0F08A400, d, d),
        2 => try v2(k, 0x2F08A400, d, d),
        3 => try v2(k, 0x0F10A400, d, d),
        4 => try v2(k, 0x2F10A400, d, d),
        5 => try v2(k, 0x0F20A400, d, d),
        6 => try v2(k, 0x2F20A400, d, d),
        7 => try v2(k, 0x4E010400, d, d),
        8 => try v2(k, 0x4E020400, d, d),
        9 => try v2(k, 0x4E040400, d, d),
        10 => try v2(k, 0x4E080400, d, d),
        else => {},
    }
    k.rc.setV(h - 1, d);
    return true;
}

fn lane(k: anytype, sub: u16, l: u32, h: u32) !void {
    switch (sub) {
        21, 22, 24, 25, 27, 29 => {
            const v = try k.rc.toV(h - 2);
            const r = try k.rc.allocG();
            const word: u32 = switch (sub) {
                21 => 0x0E002C00 | (l << 1 | 1) << 16, // smov w, b
                22 => 0x0E003C00 | (l << 1 | 1) << 16, // umov w, b
                24 => 0x0E002C00 | (l << 2 | 2) << 16,
                25 => 0x0E003C00 | (l << 2 | 2) << 16,
                27 => 0x0E003C00 | (l << 3 | 4) << 16,
                else => 0x4E003C00 | (l << 4 | 8) << 16, // umov x, d
            };
            try v2(k, word, r, v);
            k.rc.vs[h - 2] = .{ .k = .gpr, .r = r };
        },
        31, 33 => {
            const v = try k.rc.toV(h - 2);
            const d = try k.rc.allocX();
            const imm5: u32 = if (sub == 31) l << 3 | 4 else l << 4 | 8;
            try v2(k, 0x5E000400 | imm5 << 16, d, v); // dup s, v.s[l]
            k.rc.vs[h - 2] = .{ .k = .xmm, .r = d, .f32 = sub == 31 };
        },
        23, 26, 28, 30 => {
            const r = try k.rc.toG(h - 1);
            const v = try k.rc.toV(h - 3);
            const d = try copy(k, v);
            const imm5: u32 = switch (sub) {
                23 => l << 1 | 1,
                26 => l << 2 | 2,
                28 => l << 3 | 4,
                else => l << 4 | 8,
            };
            try v2(k, 0x4E001C00 | imm5 << 16, d, r); // ins d[l], w
            k.rc.setV(h - 3, d);
        },
        else => {
            const x = try k.rc.toX(h - 1, sub == 32);
            const v = try k.rc.toV(h - 3);
            const d = try copy(k, v);
            const imm5: u32 = if (sub == 32) l << 3 | 4 else l << 4 | 8;
            try v2(k, 0x6E000400 | imm5 << 16, d, x); // ins d[l], x[0]
            k.rc.setV(h - 3, d);
        },
    }
}

/// The bit of each lane from its sign: sshr to a mask of each lane, the
/// weights 1, 2, 4, ..., and a sum across the lanes.
fn bitmask(k: anytype, sub: u16, h: u32) !void {
    const v = try k.rc.toV(h - 2);
    const t = try k.rc.allocX();
    const wts = try k.rc.allocX();
    const r = try k.rc.allocG();
    switch (sub) {
        100 => {
            try v2(k, 0x4F090400, t, v); // sshr t.16b, #7
            try setConst(k, wts, 0x80402010_08040201_80402010_08040201);
            try v3(k, AND, t, t, wts);
            // The high 8 bytes beside the low 8: each half lane is lo + hi << 8.
            try v3(k, 0x6E004000, wts, t, t); // ext wts, t, t, #8
            try v3(k, 0x4E003800, t, t, wts); // zip1
            try v2(k, 0x4E71B800, t, t); // addv h
            try v2(k, 0x0E023C00, r, t); // umov w, h[0]
        },
        132 => {
            try v2(k, 0x4F110400, t, v); // sshr t.8h, #15
            try setConst(k, wts, 0x0080_0040_0020_0010_0008_0004_0002_0001);
            try v3(k, AND, t, t, wts);
            try v2(k, 0x4E71B800, t, t);
            try v2(k, 0x0E023C00, r, t);
        },
        164 => {
            try v2(k, 0x4F210400, t, v); // sshr t.4s, #31
            try setConst(k, wts, 0x00000008_00000004_00000002_00000001);
            try v3(k, AND, t, t, wts);
            try v2(k, 0x4EB1B800, t, t); // addv s
            try v2(k, 0x1E260000, r, t); // fmov w, s
        },
        else => {
            try v2(k, 0x4F410400, t, v); // sshr t.2d, #63
            try setConst(k, wts, 0x2_0000000000000001);
            try v3(k, AND, t, t, wts);
            try v2(k, 0x5EF1B800, t, t); // addp d
            try v2(k, 0x1E260000, r, t); // fmov w, s
        },
    }
    k.rc.vs[h - 2] = .{ .k = .gpr, .r = r };
}

/// The shifts: the count is the i32 at h - 1, modulo the lane width. A
/// constant count gives shl, sshr, or ushr; a count in a register gives
/// sshl or ushl with the count (negated for a right shift) in each lane.
fn shift(k: anytype, sub: u16, h: u32) !bool {
    const s: u2 = if (sub >= 203) 3 else if (sub >= 171) 2 else if (sub >= 139) 1 else 0;
    const kind = sub - @as(u16, switch (s) {
        0 => 107,
        1 => 139,
        2 => 171,
        3 => 203,
    }); // 0 shl, 1 shr_s, 2 shr_u
    const bits: u32 = @as(u32, 8) << s;
    const e = k.rc.vs[h - 1];
    if (e.k == .imm) {
        const n: u32 = @intCast(e.v % bits);
        const v = try k.rc.toV(h - 3);
        const d = try k.rc.allocX();
        if (n == 0) {
            try mov(k, d, v);
        } else if (kind == 0) {
            try v2(k, 0x4F005400 | (bits + n) << 16, d, v); // shl
        } else {
            try v2(k, (if (kind == 1) @as(u32, 0x4F000400) else 0x6F000400) | (2 * bits - n) << 16, d, v); // sshr, ushr
        }
        k.rc.setV(h - 3, d);
        return true;
    }
    const c = try k.rc.toG(h - 1);
    const t = try k.rc.allocG();
    try k.s.andI(@fromBackingInt(@intCast(t)), @fromBackingInt(@intCast(c)), bits - 1);
    if (kind != 0) try k.w(0xCB0003E0 | u(t) << 16 | t); // neg x
    const cv = try k.rc.allocX();
    const imm5: u32 = @as(u32, 1) << s;
    try v2(k, 0x4E000C00 | imm5 << 16, cv, t); // dup
    const v = try k.rc.toV(h - 3);
    const d = try k.rc.allocX();
    try v3(k, (if (kind == 1) @as(u32, 0x4E204400) else 0x6E204400) | sz(s), d, v, cv); // sshl, ushl
    k.rc.setV(h - 3, d);
    return true;
}

/// select of two v128 on the i32 at h - 1.
pub fn select(k: anytype, h: u32) !void {
    const c = try k.rc.toG(h - 1);
    const b = try k.rc.toV(h - 3);
    const a = try k.rc.toV(h - 5);
    const m = try k.rc.allocX();
    try v2(k, 0x4E040C00, m, c); // dup m.4s, w
    try v2(k, 0x4EA09800, m, m); // cmeq m.4s, #0: all ones where c is 0
    try v3(k, BSL, m, b, a);
    k.rc.setV(h - 5, m);
}
