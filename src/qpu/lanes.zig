//! The ops of the QPU on 16 lanes, as vectors of the CPU: the support
//! code of the Zig that `zig.zig` writes from a shader. Each function has
//! the name of its op in `enc.AddOp` or `enc.MulOp`, and gives the same
//! bits as the emulator (`sim.zig`): wrapping integer math, IEEE floats,
//! and `ftoi` that truncates and gives 0 for NaN and for a float out of
//! the range of an i32. The writer copies this file to the top of each
//! file that it writes, so the file needs no import but std.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

pub const V = @Vector(16, u32);
const I = @Vector(16, i32);
const F = @Vector(16, f32);
pub const B = @Vector(16, bool);
const S = @Vector(16, u5);

/// The memory of `qpu load`. An address with bit 31 clear is an offset
/// from `base[0]`, with bit 31 set an offset from `base[1]`: a primitive
/// reads at most two blocks of memory (a texture and a mask). The low 2
/// bits of an address are ignored, as on the QPU.
pub const Mem = struct { base: [2][*]const u8 };

pub inline fn load(m: Mem, a: V) V {
    var out: V = undefined;
    inline for (0..16) |l| {
        const w = a[l];
        const p = m.base[w >> 31] + (w & 0x7fff_fffc);
        out[l] = std.mem.readInt(u32, p[0..4], .little);
    }
    return out;
}

pub inline fn splat(v: u32) V {
    return @splat(v);
}

inline fn f(v: V) F {
    return @bitCast(v);
}

inline fn i(v: V) I {
    return @bitCast(v);
}

inline fn sh(v: V) S {
    return @truncate(v);
}

pub inline fn fadd(a: V, b: V) V {
    return @bitCast(f(a) + f(b));
}
pub inline fn fsub(a: V, b: V) V {
    return @bitCast(f(a) - f(b));
}
pub inline fn fmin(a: V, b: V) V {
    return @bitCast(@min(f(a), f(b)));
}
pub inline fn fmax(a: V, b: V) V {
    return @bitCast(@max(f(a), f(b)));
}
pub inline fn ftoi(a: V, _: V) V {
    const x = f(a);
    const ok = (x == x) & (x < @as(F, @splat(2147483648.0))) & (x >= @as(F, @splat(-2147483648.0)));
    const safe = @select(f32, ok, @trunc(x), @as(F, @splat(0)));
    return @bitCast(@as(I, @intFromFloat(safe)));
}
pub inline fn itof(a: V, _: V) V {
    return @bitCast(@as(F, @floatFromInt(i(a))));
}
pub inline fn add(a: V, b: V) V {
    return a +% b;
}
pub inline fn sub(a: V, b: V) V {
    return a -% b;
}
pub inline fn shr(a: V, b: V) V {
    return a >> sh(b);
}
pub inline fn asr(a: V, b: V) V {
    return @bitCast(i(a) >> sh(b));
}
pub inline fn ror(a: V, b: V) V {
    const s = sh(b);
    return (a >> s) | (a << (@as(S, @splat(0)) -% s));
}
pub inline fn shl(a: V, b: V) V {
    return a << sh(b);
}
pub inline fn min(a: V, b: V) V {
    const r: I = @min(i(a), i(b));
    return @bitCast(r);
}
pub inline fn max(a: V, b: V) V {
    const r: I = @max(i(a), i(b));
    return @bitCast(r);
}
pub inline fn @"and"(a: V, b: V) V {
    return a & b;
}
pub inline fn @"or"(a: V, b: V) V {
    return a | b;
}
pub inline fn xor(a: V, b: V) V {
    return a ^ b;
}
pub inline fn not(a: V, _: V) V {
    return ~a;
}
pub inline fn clz(a: V, _: V) V {
    return @intCast(@clz(a));
}
pub inline fn fmul(a: V, b: V) V {
    return @bitCast(f(a) * f(b));
}
pub inline fn mul24(a: V, b: V) V {
    const m: V = @splat(0xff_ffff);
    return (a & m) *% (b & m);
}

/// The flags of a result R: z, and n.
pub inline fn zero(r: V, comptime float: bool) B {
    return if (float) (r & @as(V, @splat(0x7fff_ffff))) == @as(V, @splat(0)) else r == @as(V, @splat(0));
}
pub inline fn neg(r: V) B {
    return (r >> @splat(31)) == @as(V, @splat(1));
}
