//! The fixed-width SIMD of WebAssembly (the 128-bit `v128`) in the
//! interpreter of the wasm engine.
//!
//! A v128 takes two slots of the stack: the low 64 bits, then the high
//! 64 bits, so lane 0 is the lowest byte, as in the little-endian memory
//! of wasm. `run` reads the operands from the slots below `sp`, works on
//! them as Zig vectors of the lane type, and writes the result in their
//! place. The lanes of a float operation follow the scalar rules of
//! `exec.zig`: `min` and `max` give NaN for a NaN and order -0 below +0,
//! and `nearest` rounds ties to even. The instruction codes are
//! `op.fd` plus the opcode after the prefix 0xFD; the validator in
//! `module.zig` checks the types, and a lane index is in `b`.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const mod = @import("module.zig");
const exec = @import("exec.zig");

const Ins = mod.Ins;
const op = mod.op;

fn V(comptime T: type) type {
    return @Vector(16 / @sizeOf(T), T);
}

inline fn get(st: [*]u64, i: usize) u128 {
    return @as(u128, st[i + 1]) << 64 | st[i];
}

inline fn put(st: [*]u64, i: usize, v: u128) void {
    st[i] = @truncate(v);
    st[i + 1] = @truncate(v >> 64);
}

inline fn as(comptime T: type, x: u128) V(T) {
    return @bitCast(x);
}

/// The lanes as an array, for an index that is known only at run time.
inline fn ar(comptime T: type, x: u128) [16 / @sizeOf(T)]T {
    return @bitCast(x);
}

inline fn bits(v: anytype) u128 {
    return @bitCast(v);
}

/// All ones in the lanes where `c` is true.
fn mask(comptime T: type, c: @Vector(16 / @sizeOf(T), bool)) u128 {
    const U = @Int(.unsigned, @bitSizeOf(T));
    const n = 16 / @sizeOf(T);
    return bits(@select(U, c, @as(@Vector(n, U), @splat(std.math.maxInt(U))), @as(@Vector(n, U), @splat(0))));
}

fn Signed(comptime T: type) type {
    return @Int(.signed, @bitSizeOf(T));
}

fn Unsigned(comptime T: type) type {
    return @Int(.unsigned, @bitSizeOf(T));
}

/// The address of `n` bytes at `base` plus `off` in the memory of `a`:
/// its low 24 bits (the top byte holds a lane).
fn at(inst: *exec.Instance, base: u64, a: u32, off: u64, n: usize) exec.Error![*]u8 {
    return inst.mems[a & 0xff_ffff].at(base, off, n);
}

fn cmp(comptime T: type, k: u8, x: u128, y: u128) u128 {
    const a = as(T, x);
    const b = as(T, y);
    return switch (k) {
        0 => mask(T, a == b),
        1 => mask(T, a != b),
        2 => mask(T, a < b),
        3 => mask(T, a > b),
        4 => mask(T, a <= b),
        else => mask(T, a >= b),
    };
}

/// The integer comparisons of one shape: eq, ne, lt_s, lt_u, gt_s,
/// gt_u, le_s, le_u, ge_s, ge_u.
fn icmp(comptime T: type, k: u8, x: u128, y: u128) u128 {
    const S = Signed(T);
    const U = Unsigned(T);
    return switch (k) {
        0 => cmp(U, 0, x, y),
        1 => cmp(U, 1, x, y),
        2 => cmp(S, 2, x, y),
        3 => cmp(U, 2, x, y),
        4 => cmp(S, 3, x, y),
        5 => cmp(U, 3, x, y),
        6 => cmp(S, 4, x, y),
        7 => cmp(U, 4, x, y),
        8 => cmp(S, 5, x, y),
        else => cmp(U, 5, x, y),
    };
}

/// A float comparison: eq, ne, lt, gt, le, ge. `ne` is true for NaN.
fn fcmp(comptime T: type, k: u8, x: u128, y: u128) u128 {
    const n = 16 / @sizeOf(T);
    const a = as(T, x);
    const b = as(T, y);
    var c: @Vector(n, bool) = undefined;
    inline for (0..n) |i| c[i] = switch (k) {
        0 => a[i] == b[i],
        1 => a[i] != b[i],
        2 => a[i] < b[i],
        3 => a[i] > b[i],
        4 => a[i] <= b[i],
        else => a[i] >= b[i],
    };
    return mask(T, c);
}

fn lanes(comptime T: type, x: u128, comptime f: fn (T) T) u128 {
    var a = as(T, x);
    inline for (0..16 / @sizeOf(T)) |i| a[i] = f(a[i]);
    return bits(a);
}

fn lanes2(comptime T: type, x: u128, y: u128, comptime f: fn (T, T) T) u128 {
    var a = as(T, x);
    const b = as(T, y);
    inline for (0..16 / @sizeOf(T)) |i| a[i] = f(a[i], b[i]);
    return bits(a);
}

fn Ops(comptime T: type) type {
    return struct {
        fn abs(x: T) T {
            return if (@typeInfo(T) == .float) @bitCast(@as(Unsigned(T), @bitCast(x)) & ~(@as(Unsigned(T), 1) << (@bitSizeOf(T) - 1))) else if (x < 0) -%x else x;
        }
        fn neg(x: T) T {
            return if (@typeInfo(T) == .float) @bitCast(@as(Unsigned(T), @bitCast(x)) ^ (@as(Unsigned(T), 1) << (@bitSizeOf(T) - 1))) else 0 -% x;
        }
        fn sqrt(x: T) T {
            return @sqrt(x);
        }
        // A NaN gives x + x, the quiet NaN of the same payload, on each
        // target and in each build: the JIT gives the bits of `roundps`
        // and `frintp`, which quiet it the same way.
        fn ceil(x: T) T {
            return if (std.math.isNan(x)) x + x else @ceil(x);
        }
        fn floor(x: T) T {
            return if (std.math.isNan(x)) x + x else @floor(x);
        }
        fn trunc(x: T) T {
            return if (std.math.isNan(x)) x + x else @trunc(x);
        }
        fn nearest(x: T) T {
            return exec.nearest(T, x);
        }
        fn min(x: T, y: T) T {
            return if (@typeInfo(T) == .float) exec.fmin(T, x, y) else @min(x, y);
        }
        fn max(x: T, y: T) T {
            return if (@typeInfo(T) == .float) exec.fmax(T, x, y) else @max(x, y);
        }
        fn pmin(x: T, y: T) T {
            return if (y < x) y else x;
        }
        fn pmax(x: T, y: T) T {
            return if (x < y) y else x;
        }
        fn add(x: T, y: T) T {
            return if (@typeInfo(T) == .float) x + y else x +% y;
        }
        fn sub(x: T, y: T) T {
            return if (@typeInfo(T) == .float) x - y else x -% y;
        }
        fn mul(x: T, y: T) T {
            return if (@typeInfo(T) == .float) x * y else x *% y;
        }
        fn div(x: T, y: T) T {
            return x / y;
        }
        fn addSat(x: T, y: T) T {
            return x +| y;
        }
        fn subSat(x: T, y: T) T {
            return x -| y;
        }
        fn avgr(x: T, y: T) T {
            const W = @Int(.unsigned, @bitSizeOf(T) * 2);
            return @intCast((@as(W, x) + y + 1) / 2);
        }
        fn popcnt(x: T) T {
            return @popCount(x);
        }
    };
}

fn shift(comptime T: type, k: u8, x: u128, n: u64) u128 {
    const s: std.math.Log2Int(T) = @intCast(n % @bitSizeOf(T));
    const S = Signed(T);
    const U = Unsigned(T);
    const c = 16 / @sizeOf(T);
    return switch (k) {
        0 => bits(as(U, x) << @as(@Vector(c, std.math.Log2Int(U)), @splat(s))),
        1 => bits(as(S, x) >> @as(@Vector(c, std.math.Log2Int(S)), @splat(s))),
        else => bits(as(U, x) >> @as(@Vector(c, std.math.Log2Int(U)), @splat(s))),
    };
}

fn allTrue(comptime T: type, x: u128) u64 {
    const a = as(T, x);
    return @intFromBool(@reduce(.And, a != @as(V(T), @splat(0))));
}

fn bitmask(comptime T: type, x: u128) u64 {
    const a = as(Signed(T), x);
    var m: u64 = 0;
    inline for (0..16 / @sizeOf(T)) |i| {
        if (a[i] < 0) m |= @as(u64, 1) << i;
    }
    return m;
}

/// The narrow of two vectors of `From` to the saturated lanes of `To`.
fn narrow(comptime From: type, comptime To: type, x: u128, y: u128) u128 {
    const n = 16 / @sizeOf(From);
    const a = as(From, x);
    const b = as(From, y);
    var out: V(To) = undefined;
    inline for (0..n) |i| {
        out[i] = @intCast(std.math.clamp(a[i], std.math.minInt(To), std.math.maxInt(To)));
        out[i + n] = @intCast(std.math.clamp(b[i], std.math.minInt(To), std.math.maxInt(To)));
    }
    return bits(out);
}

/// The low or high half of the lanes of `From`, widened to `To`.
fn extend(comptime From: type, comptime To: type, x: u128, comptime high: bool) u128 {
    const n = 16 / @sizeOf(To);
    const a = as(From, x);
    var out: V(To) = undefined;
    inline for (0..n) |i| out[i] = if (high) a[i + n] else a[i];
    return bits(out);
}

fn extmul(comptime From: type, comptime To: type, x: u128, y: u128, comptime high: bool) u128 {
    const n = 16 / @sizeOf(To);
    const a = as(From, x);
    const b = as(From, y);
    var out: V(To) = undefined;
    inline for (0..n) |i| {
        const j = if (high) i + n else i;
        out[i] = @as(To, a[j]) *% @as(To, b[j]);
    }
    return bits(out);
}

fn extaddPairwise(comptime From: type, comptime To: type, x: u128) u128 {
    const a = as(From, x);
    var out: V(To) = undefined;
    inline for (0..16 / @sizeOf(To)) |i| out[i] = @as(To, a[2 * i]) + @as(To, a[2 * i + 1]);
    return bits(out);
}

fn truncSat(comptime From: type, comptime To: type, x: u128) u128 {
    const a = as(From, x);
    var out: V(To) = @splat(0);
    inline for (0..16 / @sizeOf(From)) |i| out[i] = exec.truncSat(To, a[i]);
    return bits(out);
}

fn convert(comptime From: type, comptime To: type, x: u128) u128 {
    const a = as(From, x);
    var out: V(To) = undefined;
    inline for (0..16 / @sizeOf(To)) |i| out[i] = @floatFromInt(a[i]);
    return bits(out);
}

fn q15mulr(x: u128, y: u128) u128 {
    const a = as(i16, x);
    const b = as(i16, y);
    var out: V(i16) = undefined;
    inline for (0..8) |i| {
        const p = (@as(i32, a[i]) * b[i] + 0x4000) >> 15;
        out[i] = @intCast(std.math.clamp(p, -32768, 32767));
    }
    return bits(out);
}

fn dot(x: u128, y: u128) u128 {
    const a = as(i16, x);
    const b = as(i16, y);
    var out: V(i32) = undefined;
    inline for (0..4) |i| out[i] = @as(i32, a[2 * i]) * b[2 * i] +% @as(i32, a[2 * i + 1]) * b[2 * i + 1];
    return bits(out);
}

/// Loads `n` bytes of memory and widens each lane of `From` to `To`.
fn loadExtend(comptime From: type, comptime To: type, p: [*]const u8) u128 {
    var out: V(To) = undefined;
    inline for (0..8 / @sizeOf(From)) |i| out[i] = std.mem.readInt(From, p[i * @sizeOf(From) ..][0..@sizeOf(From)], .little);
    return bits(out);
}

fn splat(comptime T: type, x: u64) u128 {
    const v: T = @bitCast(@as(Unsigned(T), @truncate(x)));
    return bits(@as(V(T), @splat(v)));
}

/// Runs the SIMD instruction `ins` on the stack `st` below `sp`, and
/// gives the new `sp`.
pub fn run(inst: *exec.Instance, st: [*]u64, sp_in: usize, ins: Ins) exec.Error!usize {
    var sp = sp_in;
    const sub: u16 = ins.op - op.fd;
    if (sub >= 0x100) return relaxed(inst, st, sp, ins, sub);
    switch (sub) {
        // The loads: an i32 address to a v128.
        0...10, 92, 93 => {
            const base = st[sp - 1];
            const n: usize = switch (sub) {
                0 => 16,
                1...6, 10, 93 => 8,
                7 => 1,
                8 => 2,
                9, 92 => 4,
                else => unreachable,
            };
            const p = try at(inst, base, ins.a, ins.b, n);
            const v: u128 = switch (sub) {
                0 => std.mem.readInt(u128, p[0..16], .little),
                1 => loadExtend(i8, i16, p),
                2 => loadExtend(u8, u16, p),
                3 => loadExtend(i16, i32, p),
                4 => loadExtend(u16, u32, p),
                5 => loadExtend(i32, i64, p),
                6 => loadExtend(u32, u64, p),
                7 => splat(u8, p[0]),
                8 => splat(u16, std.mem.readInt(u16, p[0..2], .little)),
                9 => splat(u32, std.mem.readInt(u32, p[0..4], .little)),
                10 => splat(u64, std.mem.readInt(u64, p[0..8], .little)),
                92 => std.mem.readInt(u32, p[0..4], .little),
                93 => std.mem.readInt(u64, p[0..8], .little),
                else => unreachable,
            };
            put(st, sp - 1, v);
            sp += 1;
        },
        11 => {
            const p = try at(inst, st[sp - 3], ins.a, ins.b, 16);
            std.mem.writeInt(u128, p[0..16], get(st, sp - 2), .little);
            sp -= 3;
        },
        12 => {
            put(st, sp, inst.module.v128s[ins.a]);
            sp += 2;
        },
        13 => {
            const sel = ar(u8, inst.module.v128s[ins.a]);
            const a = ar(u8, get(st, sp - 4));
            const b = ar(u8, get(st, sp - 2));
            var out: [16]u8 = undefined;
            for (0..16) |i| out[i] = if (sel[i] < 16) a[sel[i]] else b[sel[i] - 16];
            sp -= 2;
            put(st, sp - 2, bits(out));
        },
        14 => {
            const a = ar(u8, get(st, sp - 4));
            const s = ar(u8, get(st, sp - 2));
            var out: [16]u8 = undefined;
            for (0..16) |i| out[i] = if (s[i] < 16) a[s[i]] else 0;
            sp -= 2;
            put(st, sp - 2, bits(out));
        },
        15...20 => {
            const x = st[sp - 1];
            const v = switch (sub) {
                15 => splat(u8, x),
                16 => splat(u16, x),
                17, 19 => splat(u32, x),
                else => splat(u64, x),
            };
            put(st, sp - 1, v);
            sp += 1;
        },
        // The lanes: `b` is the lane index.
        21, 22, 24, 25, 27, 29, 31, 33 => {
            const v = get(st, sp - 2);
            const l: usize = @intCast(ins.b);
            const x: u64 = switch (sub) {
                21 => @as(u32, @bitCast(@as(i32, ar(i8, v)[l]))),
                22 => ar(u8, v)[l],
                24 => @as(u32, @bitCast(@as(i32, ar(i16, v)[l]))),
                25 => ar(u16, v)[l],
                27, 31 => ar(u32, v)[l],
                else => ar(u64, v)[l],
            };
            sp -= 1;
            st[sp - 1] = x;
        },
        23, 26, 28, 30, 32, 34 => {
            const x = st[sp - 1];
            const l: usize = @intCast(ins.b);
            const w = get(st, sp - 3);
            const v: u128 = switch (sub) {
                23 => blk: {
                    var a = ar(u8, w);
                    a[l] = @truncate(x);
                    break :blk bits(a);
                },
                26 => blk: {
                    var a = ar(u16, w);
                    a[l] = @truncate(x);
                    break :blk bits(a);
                },
                28, 32 => blk: {
                    var a = ar(u32, w);
                    a[l] = @truncate(x);
                    break :blk bits(a);
                },
                else => blk: {
                    var a = ar(u64, w);
                    a[l] = x;
                    break :blk bits(a);
                },
            };
            sp -= 1;
            put(st, sp - 2, v);
        },
        35...76 => {
            const x = get(st, sp - 4);
            const y = get(st, sp - 2);
            const k: u8 = @intCast(sub);
            const v = switch (sub) {
                35...44 => icmp(u8, k - 35, x, y),
                45...54 => icmp(u16, k - 45, x, y),
                55...64 => icmp(u32, k - 55, x, y),
                65...70 => fcmp(f32, k - 65, x, y),
                else => fcmp(f64, k - 71, x, y),
            };
            sp -= 2;
            put(st, sp - 2, v);
        },
        77 => put(st, sp - 2, ~get(st, sp - 2)),
        78...81 => {
            const x = get(st, sp - 4);
            const y = get(st, sp - 2);
            sp -= 2;
            put(st, sp - 2, switch (sub) {
                78 => x & y,
                79 => x & ~y,
                80 => x | y,
                else => x ^ y,
            });
        },
        82 => {
            const x = get(st, sp - 6);
            const y = get(st, sp - 4);
            const c = get(st, sp - 2);
            sp -= 4;
            put(st, sp - 2, (x & c) | (y & ~c));
        },
        83, 99, 100, 131, 132, 163, 164, 195, 196 => {
            const x = get(st, sp - 2);
            sp -= 1;
            st[sp - 1] = switch (sub) {
                83 => @intFromBool(x != 0),
                99 => allTrue(u8, x),
                100 => bitmask(u8, x),
                131 => allTrue(u16, x),
                132 => bitmask(u16, x),
                163 => allTrue(u32, x),
                164 => bitmask(u32, x),
                195 => allTrue(u64, x),
                else => bitmask(u64, x),
            };
        },
        // The lanes of memory: `a` is the offset, `b` the lane.
        84...87 => {
            const l: usize = ins.a >> 24;
            const w = get(st, sp - 2);
            const base = st[sp - 3];
            const v: u128 = switch (sub) {
                84 => blk: {
                    var a = ar(u8, w);
                    a[l] = (try at(inst, base, ins.a, ins.b, 1))[0];
                    break :blk bits(a);
                },
                85 => blk: {
                    var a = ar(u16, w);
                    a[l] = std.mem.readInt(u16, (try at(inst, base, ins.a, ins.b, 2))[0..2], .little);
                    break :blk bits(a);
                },
                86 => blk: {
                    var a = ar(u32, w);
                    a[l] = std.mem.readInt(u32, (try at(inst, base, ins.a, ins.b, 4))[0..4], .little);
                    break :blk bits(a);
                },
                else => blk: {
                    var a = ar(u64, w);
                    a[l] = std.mem.readInt(u64, (try at(inst, base, ins.a, ins.b, 8))[0..8], .little);
                    break :blk bits(a);
                },
            };
            sp -= 1;
            put(st, sp - 2, v);
        },
        88...91 => {
            const l: usize = ins.a >> 24;
            const w = get(st, sp - 2);
            const base = st[sp - 3];
            switch (sub) {
                88 => (try at(inst, base, ins.a, ins.b, 1))[0] = ar(u8, w)[l],
                89 => std.mem.writeInt(u16, (try at(inst, base, ins.a, ins.b, 2))[0..2], ar(u16, w)[l], .little),
                90 => std.mem.writeInt(u32, (try at(inst, base, ins.a, ins.b, 4))[0..4], ar(u32, w)[l], .little),
                else => std.mem.writeInt(u64, (try at(inst, base, ins.a, ins.b, 8))[0..8], ar(u64, w)[l], .little),
            }
            sp -= 3;
        },
        107...109, 139...141, 171...173, 203...205 => {
            const n = st[sp - 1];
            const x = get(st, sp - 3);
            const k: u8 = @intCast(sub);
            sp -= 1;
            put(st, sp - 2, switch (sub) {
                107...109 => shift(u8, k - 107, x, n),
                139...141 => shift(u16, k - 139, x, n),
                171...173 => shift(u32, k - 171, x, n),
                else => shift(u64, k - 203, x, n),
            });
        },
        else => {
            // The unary and the binary operations of the shapes.
            if (unary(sub, get(st, sp - 2))) |v| {
                put(st, sp - 2, v);
            } else {
                const v = binary(sub, get(st, sp - 4), get(st, sp - 2));
                sp -= 2;
                put(st, sp - 2, v);
            }
        },
    }
    return sp;
}

/// The result of a unary operation `sub` of v128 to v128, or null.
fn unary(sub: u16, x: u128) ?u128 {
    return switch (sub) {
        94 => blk: {
            const a = as(f64, x);
            var out: V(f32) = @splat(0);
            out[0] = @floatCast(a[0]);
            out[1] = @floatCast(a[1]);
            break :blk bits(out);
        },
        95 => blk: {
            const a = as(f32, x);
            break :blk bits(V(f64){ a[0], a[1] });
        },
        96 => lanes(i8, x, Ops(i8).abs),
        97 => lanes(i8, x, Ops(i8).neg),
        98 => lanes(u8, x, Ops(u8).popcnt),
        103 => lanes(f32, x, Ops(f32).ceil),
        104 => lanes(f32, x, Ops(f32).floor),
        105 => lanes(f32, x, Ops(f32).trunc),
        106 => lanes(f32, x, Ops(f32).nearest),
        116 => lanes(f64, x, Ops(f64).ceil),
        117 => lanes(f64, x, Ops(f64).floor),
        122 => lanes(f64, x, Ops(f64).trunc),
        148 => lanes(f64, x, Ops(f64).nearest),
        124 => extaddPairwise(i8, i16, x),
        125 => extaddPairwise(u8, u16, x),
        126 => extaddPairwise(i16, i32, x),
        127 => extaddPairwise(u16, u32, x),
        128 => lanes(i16, x, Ops(i16).abs),
        129 => lanes(i16, x, Ops(i16).neg),
        135 => extend(i8, i16, x, false),
        136 => extend(i8, i16, x, true),
        137 => extend(u8, u16, x, false),
        138 => extend(u8, u16, x, true),
        160 => lanes(i32, x, Ops(i32).abs),
        161 => lanes(i32, x, Ops(i32).neg),
        167 => extend(i16, i32, x, false),
        168 => extend(i16, i32, x, true),
        169 => extend(u16, u32, x, false),
        170 => extend(u16, u32, x, true),
        192 => lanes(i64, x, Ops(i64).abs),
        193 => lanes(i64, x, Ops(i64).neg),
        199 => extend(i32, i64, x, false),
        200 => extend(i32, i64, x, true),
        201 => extend(u32, u64, x, false),
        202 => extend(u32, u64, x, true),
        224 => lanes(f32, x, Ops(f32).abs),
        225 => lanes(f32, x, Ops(f32).neg),
        227 => lanes(f32, x, Ops(f32).sqrt),
        236 => lanes(f64, x, Ops(f64).abs),
        237 => lanes(f64, x, Ops(f64).neg),
        239 => lanes(f64, x, Ops(f64).sqrt),
        248 => truncSat(f32, i32, x),
        249 => truncSat(f32, u32, x),
        250 => convert(i32, f32, x),
        251 => convert(u32, f32, x),
        252 => truncSat(f64, i32, x),
        253 => truncSat(f64, u32, x),
        254 => convert(i32, f64, x),
        255 => convert(u32, f64, x),
        else => null,
    };
}

/// The result of a binary operation `sub` of two v128.
fn binary(sub: u16, x: u128, y: u128) u128 {
    return switch (sub) {
        101 => narrow(i16, i8, x, y),
        102 => narrow(i16, u8, x, y),
        110 => lanes2(u8, x, y, Ops(u8).add),
        111 => lanes2(i8, x, y, Ops(i8).addSat),
        112 => lanes2(u8, x, y, Ops(u8).addSat),
        113 => lanes2(u8, x, y, Ops(u8).sub),
        114 => lanes2(i8, x, y, Ops(i8).subSat),
        115 => lanes2(u8, x, y, Ops(u8).subSat),
        118 => lanes2(i8, x, y, Ops(i8).min),
        119 => lanes2(u8, x, y, Ops(u8).min),
        120 => lanes2(i8, x, y, Ops(i8).max),
        121 => lanes2(u8, x, y, Ops(u8).max),
        123 => lanes2(u8, x, y, Ops(u8).avgr),
        130 => q15mulr(x, y),
        133 => narrow(i32, i16, x, y),
        134 => narrow(i32, u16, x, y),
        142 => lanes2(u16, x, y, Ops(u16).add),
        143 => lanes2(i16, x, y, Ops(i16).addSat),
        144 => lanes2(u16, x, y, Ops(u16).addSat),
        145 => lanes2(u16, x, y, Ops(u16).sub),
        146 => lanes2(i16, x, y, Ops(i16).subSat),
        147 => lanes2(u16, x, y, Ops(u16).subSat),
        149 => lanes2(u16, x, y, Ops(u16).mul),
        150 => lanes2(i16, x, y, Ops(i16).min),
        151 => lanes2(u16, x, y, Ops(u16).min),
        152 => lanes2(i16, x, y, Ops(i16).max),
        153 => lanes2(u16, x, y, Ops(u16).max),
        155 => lanes2(u16, x, y, Ops(u16).avgr),
        156 => extmul(i8, i16, x, y, false),
        157 => extmul(i8, i16, x, y, true),
        158 => extmul(u8, u16, x, y, false),
        159 => extmul(u8, u16, x, y, true),
        174 => lanes2(u32, x, y, Ops(u32).add),
        177 => lanes2(u32, x, y, Ops(u32).sub),
        181 => lanes2(u32, x, y, Ops(u32).mul),
        182 => lanes2(i32, x, y, Ops(i32).min),
        183 => lanes2(u32, x, y, Ops(u32).min),
        184 => lanes2(i32, x, y, Ops(i32).max),
        185 => lanes2(u32, x, y, Ops(u32).max),
        186 => dot(x, y),
        188 => extmul(i16, i32, x, y, false),
        189 => extmul(i16, i32, x, y, true),
        190 => extmul(u16, u32, x, y, false),
        191 => extmul(u16, u32, x, y, true),
        206 => lanes2(u64, x, y, Ops(u64).add),
        209 => lanes2(u64, x, y, Ops(u64).sub),
        213 => lanes2(u64, x, y, Ops(u64).mul),
        214 => cmp(u64, 0, x, y),
        215 => cmp(u64, 1, x, y),
        216 => cmp(i64, 2, x, y),
        217 => cmp(i64, 3, x, y),
        218 => cmp(i64, 4, x, y),
        219 => cmp(i64, 5, x, y),
        220 => extmul(i32, i64, x, y, false),
        221 => extmul(i32, i64, x, y, true),
        222 => extmul(u32, u64, x, y, false),
        223 => extmul(u32, u64, x, y, true),
        228 => lanes2(f32, x, y, Ops(f32).add),
        229 => lanes2(f32, x, y, Ops(f32).sub),
        230 => lanes2(f32, x, y, Ops(f32).mul),
        231 => lanes2(f32, x, y, Ops(f32).div),
        232 => lanes2(f32, x, y, Ops(f32).min),
        233 => lanes2(f32, x, y, Ops(f32).max),
        234 => lanes2(f32, x, y, Ops(f32).pmin),
        235 => lanes2(f32, x, y, Ops(f32).pmax),
        240 => lanes2(f64, x, y, Ops(f64).add),
        241 => lanes2(f64, x, y, Ops(f64).sub),
        242 => lanes2(f64, x, y, Ops(f64).mul),
        243 => lanes2(f64, x, y, Ops(f64).div),
        244 => lanes2(f64, x, y, Ops(f64).min),
        245 => lanes2(f64, x, y, Ops(f64).max),
        246 => lanes2(f64, x, y, Ops(f64).pmin),
        247 => lanes2(f64, x, y, Ops(f64).pmax),
        else => unreachable,
    };
}

/// The relaxed SIMD of WebAssembly 3.0. The engine gives each one the
/// result of a fixed choice: the deterministic instruction that it
/// relaxes where one exists, and a fused multiply-add for madd.
fn relaxed(inst: *exec.Instance, st: [*]u64, sp: usize, ins: Ins, sub: u16) exec.Error!usize {
    const same: ?u16 = switch (sub) {
        0x100 => 14, // i8x16.swizzle
        0x101 => 248, // i32x4.trunc_sat_f32x4_s
        0x102 => 249,
        0x103 => 252, // i32x4.trunc_sat_f64x2_s_zero
        0x104 => 253,
        0x109...0x10c => 82, // v128.bitselect
        0x10d => 232, // f32x4.min
        0x10e => 233,
        0x10f => 244, // f64x2.min
        0x110 => 245,
        0x111 => 130, // i16x8.q15mulr_sat_s
        else => null,
    };
    if (same) |s| {
        var x = ins;
        x.op = op.fd + s;
        return run(inst, st, sp, x);
    }
    switch (sub) {
        0x105...0x108 => {
            const a = get(st, sp - 6);
            const b = get(st, sp - 4);
            const c = get(st, sp - 2);
            const neg = sub == 0x106 or sub == 0x108;
            put(st, sp - 6, if (sub <= 0x106) madd(f32, a, b, c, neg) else madd(f64, a, b, c, neg));
            return sp - 4;
        },
        0x112 => {
            const a = get(st, sp - 4);
            const b = get(st, sp - 2);
            var out: u128 = 0;
            for (0..8) |i| {
                const p = dotPair(a, b, i);
                out |= @as(u128, @as(u16, @truncate(@as(u32, @bitCast(p))))) << @intCast(i * 16);
            }
            put(st, sp - 4, out);
            return sp - 2;
        },
        0x113 => {
            const a = get(st, sp - 6);
            const b = get(st, sp - 4);
            const c = get(st, sp - 2);
            var out: u128 = 0;
            for (0..4) |i| {
                // Each pair sum wraps to i16 first, as the dot of i16x8.
                const lo: i16 = @truncate(dotPair(a, b, 2 * i));
                const hi: i16 = @truncate(dotPair(a, b, 2 * i + 1));
                const acc: i32 = @bitCast(@as(u32, @truncate(c >> @intCast(i * 32))));
                const v = acc +% @as(i32, lo) +% @as(i32, hi);
                out |= @as(u128, @as(u32, @bitCast(v))) << @intCast(i * 32);
            }
            put(st, sp - 6, out);
            return sp - 4;
        },
        else => unreachable,
    }
}

/// The sum of the products of the signed bytes 2i and 2i+1 of `a` and `b`.
fn dotPair(a: u128, b: u128, i: usize) i32 {
    var sum: i32 = 0;
    for (0..2) |j| {
        const k: u7 = @intCast((2 * i + j) * 8);
        const x: i8 = @bitCast(@as(u8, @truncate(a >> k)));
        const y: i8 = @bitCast(@as(u8, @truncate(b >> k)));
        sum += @as(i32, x) * @as(i32, y);
    }
    return sum;
}

/// a * b + c in each lane with one rounding, or -(a * b) + c.
fn madd(comptime T: type, a: u128, b: u128, c: u128, neg: bool) u128 {
    const U = if (T == f32) u32 else u64;
    const w = @bitSizeOf(T);
    var out: u128 = 0;
    for (0..128 / w) |i| {
        const sh: u7 = @intCast(i * w);
        const x: T = @bitCast(@as(U, @truncate(a >> sh)));
        const y: T = @bitCast(@as(U, @truncate(b >> sh)));
        const z: T = @bitCast(@as(U, @truncate(c >> sh)));
        const r = @mulAdd(T, if (neg) -x else x, y, z);
        out |= @as(u128, @as(U, @bitCast(r))) << sh;
    }
    return out;
}

test "relaxed madd is fused on each target" {
    // (1 + 2^-12)^2 - (1 + 2^-11) is 2^-24 with one rounding, and 0 with
    // two: the product rounds to 1 + 2^-11 first.
    const a32: u128 = 0x3f80_0800;
    const c32: u128 = 0xbf80_1000;
    try std.testing.expectEqual(@as(u128, 0x3380_0000), madd(f32, a32, a32, c32, false) & 0xffff_ffff);
    // nmadd: -(-a * a) + c is the same sum.
    try std.testing.expectEqual(@as(u128, 0x3380_0000), madd(f32, a32 ^ 0x8000_0000, a32, c32, true) & 0xffff_ffff);
    // The same in f64: (1 + 2^-27)^2 - (1 + 2^-26) is 2^-54.
    const a64: u128 = 0x3ff0_0000_0200_0000;
    const c64: u128 = 0xbff0_0000_0400_0000;
    try std.testing.expectEqual(@as(u128, 0x3c90_0000_0000_0000), madd(f64, a64, a64, c64, false) & 0xffff_ffff_ffff_ffff);
}
