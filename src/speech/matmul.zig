//! The inner loops of the speech kernels, for each kind of CPU.
//!
//! A release is a build for the oldest CPU of its target, and x86-64 has
//! no fused multiply-add there: a call in software for each number, which
//! is 17 times slower. So build.zig compiles `cpu_*.zig` for newer CPUs
//! too, and `kernels.zig` picks one at run time. The functions here are
//! inline: their bodies compile in the module of the CPU that calls them.
//!
//! - f32 and BF16 weights: sums of 16 lanes of f32 in a fixed order.
//! - int8 weights: each input row goes to int8 too (`quantRow`), and the
//!   sums are integers. So each CPU gives the same bits, and one step does
//!   4 multiply-adds in the space of one f32.
//!   - `vnni` and `avxvnni`: VPDPBUSD, with the input as u8 (+128). The sum
//!     of the weights of the row, 128 times, comes off at the end.
//!   - `avx2`: VPMADDUBSW on |x| and w with the sign of x. Both are at most
//!     127, so a pair is at most 32,258 and fits in 16 bits.
//!   - `dotprod`: SDOT of arm64.
//!   - `plain`: vectors of Zig, for each target.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");

pub const Isa = enum { plain, avx2, avxvnni, vnni, dotprod };

pub const WType = enum { bf16, f32, i8 };

pub const lanes = 16;
const V = @Vector(lanes, f32);

pub inline fn bf16(x: u16) f32 {
    return @bitCast(@as(u32, x) << 16);
}

/// A matmul: out[t][n] = sum_k x[t][k] w[n][k] + bias[n].
pub const Job = struct {
    dtype: WType,
    out: [*]f32,
    x: [*]const f32,
    /// With int8 weights: the input in int8, and the scale of each row.
    q: [*]const i8 = undefined,
    qs: [*]const f32 = undefined,
    t: usize,
    w: [*]const u8,
    rows: usize,
    cols: usize,
    /// With int8 weights: the scale and the sum of each row.
    scale: [*]const f32 = undefined,
    sum: [*]const i32 = undefined,
    bias: ?[*]const f32,
};

/// The input rows of a block stay in the cache while the weights go by.
const block = 32;

/// Output columns lo..hi of each row.
pub inline fn part(comptime isa: Isa, j: *const Job, lo: usize, hi: usize) void {
    switch (j.dtype) {
        inline else => |dt| {
            // Input rows and weight rows of one tile, for the count of
            // vector registers.
            const r = switch (isa) {
                .vnni => if (dt == .i8) 4 else 6,
                .dotprod => if (dt == .i8) 4 else 2,
                else => if (dt == .i8) 2 else 2,
            };
            const c = switch (isa) {
                .vnni, .dotprod => if (isa == .vnni or dt == .i8) 4 else 2,
                else => if (dt == .i8) 4 else 2,
            };
            var t0: usize = 0;
            while (t0 < j.t) : (t0 += block) {
                const t1 = @min(j.t, t0 + block);
                var n = lo;
                while (n + c <= hi) : (n += c) tiles(isa, dt, r, c, j, n, t0, t1);
                while (n < hi) : (n += 1) tiles(isa, dt, r, 1, j, n, t0, t1);
            }
        },
    }
}

inline fn tiles(comptime isa: Isa, comptime dt: WType, comptime r: usize, comptime c: usize, j: *const Job, n: usize, t0: usize, t1: usize) void {
    var t = t0;
    while (t + r <= t1) : (t += r) tile(isa, dt, r, c, j, n, t);
    while (t < t1) : (t += 1) tile(isa, dt, 1, c, j, n, t);
}

inline fn tile(comptime isa: Isa, comptime dt: WType, comptime r: usize, comptime nc: usize, j: *const Job, n: usize, t: usize) void {
    if (dt == .i8) return tileInt(isa, r, nc, j, n, t);
    const K = j.cols;
    const kv = K - K % lanes;
    const T = if (dt == .bf16) u16 else f32;
    const w: [*]align(1) const T = @ptrCast(j.w);
    var acc: [r][nc]V = @splat(@splat(@splat(0)));
    var i: usize = 0;
    while (i < kv) : (i += lanes) {
        var wv: [nc]V = undefined;
        inline for (0..nc) |c| wv[c] = if (dt == .f32) w[(n + c) * K + i ..][0..lanes].* else blk: {
            const u: @Vector(lanes, u16) = w[(n + c) * K + i ..][0..lanes].*;
            const wide: @Vector(lanes, u32) = u;
            break :blk @bitCast(wide << @splat(16));
        };
        inline for (0..r) |q| {
            const xv: V = j.x[(t + q) * K + i ..][0..lanes].*;
            inline for (0..nc) |c| acc[q][c] = mulAdd(isa, xv, wv[c], acc[q][c]);
        }
    }
    inline for (0..r) |q| inline for (0..nc) |c| {
        var s = @reduce(.Add, acc[q][c]);
        for (kv..K) |ii| {
            const v = w[(n + c) * K + ii];
            s += j.x[(t + q) * K + ii] * if (dt == .f32) v else bf16(v);
        }
        j.out[(t + q) * j.rows + n + c] = s + if (j.bias) |b| b[n + c] else 0;
    };
}

/// a * b + c. The `plain` form has two roundings where the CPU can lack a
/// fused multiply-add.
inline fn mulAdd(comptime isa: Isa, a: anytype, b: @TypeOf(a), c: @TypeOf(a)) @TypeOf(a) {
    const fused = isa != .plain or @import("builtin").cpu.arch == .aarch64;
    return if (fused) @mulAdd(@TypeOf(a), a, b, c) else a * b + c;
}

/// The bytes of one integer vector.
fn bytes(comptime isa: Isa) comptime_int {
    return switch (isa) {
        .vnni => 64,
        .avx2, .avxvnni => 32,
        .dotprod, .plain => 16,
    };
}

fn VI(comptime isa: Isa) type {
    return @Vector(bytes(isa) / 4, i32);
}

/// The input of a dot product, in the form of the CPU.
inline fn loadX(comptime isa: Isa, x: [*]const i8) @Vector(bytes(isa), i8) {
    const v: @Vector(bytes(isa), i8) = x[0..bytes(isa)].*;
    return switch (isa) {
        .vnni, .avxvnni => v ^ @as(@TypeOf(v), @splat(-128)),
        else => v,
    };
}

/// acc + the sums of 4 products of x and w for each lane.
inline fn dot4(comptime isa: Isa, acc: VI(isa), x: @Vector(bytes(isa), i8), w: @Vector(bytes(isa), i8)) VI(isa) {
    switch (isa) {
        .vnni, .avxvnni => {
            var a = acc;
            if (isa == .vnni) asm ("vpdpbusd %[w], %[x], %[a]"
                : [a] "+v" (a),
                : [x] "v" (x),
                  [w] "v" (w),
            ) else asm ("{vex} vpdpbusd %[w], %[x], %[a]"
                : [a] "+x" (a),
                : [x] "x" (x),
                  [w] "x" (w),
            );
            return a;
        },
        .avx2 => {
            const ax: @Vector(32, i8) = @bitCast(@abs(x));
            const sw = asm ("vpsignb %[x], %[w], %[o]"
                : [o] "=x" (-> @Vector(32, i8)),
                : [w] "x" (w),
                  [x] "x" (x),
            );
            const p = asm ("vpmaddubsw %[w], %[x], %[o]"
                : [o] "=x" (-> @Vector(16, i16)),
                : [w] "x" (sw),
                  [x] "x" (ax),
            );
            const ones: @Vector(16, i16) = @splat(1);
            const s = asm ("vpmaddwd %[one], %[p], %[o]"
                : [o] "=x" (-> VI(isa)),
                : [one] "x" (ones),
                  [p] "x" (p),
            );
            return acc +% s;
        },
        .dotprod => {
            var a = acc;
            asm ("sdot %[a].4s, %[x].16b, %[w].16b"
                : [a] "+w" (a),
                : [x] "w" (x),
                  [w] "w" (w),
            );
            return a;
        },
        .plain => {
            // The products of neighbors, added in pairs: LLVM knows this form
            // (PMADDWD, SMULL with SADALP).
            const W = @Vector(16, i32);
            const p = @as(W, x) * @as(W, w);
            const even = [8]i32{ 0, 2, 4, 6, 8, 10, 12, 14 };
            const odd = [8]i32{ 1, 3, 5, 7, 9, 11, 13, 15 };
            const s = @shuffle(i32, p, undefined, even) +% @shuffle(i32, p, undefined, odd);
            return acc +% @shuffle(i32, s, undefined, [4]i32{ 0, 1, 2, 3 }) +% @shuffle(i32, s, undefined, [4]i32{ 4, 5, 6, 7 });
        },
    }
}

inline fn tileInt(comptime isa: Isa, comptime r: usize, comptime nc: usize, j: *const Job, n: usize, t: usize) void {
    const K = j.cols;
    const B = bytes(isa);
    const kv = K - K % B;
    const w: [*]const i8 = @ptrCast(j.w);
    var acc: [r][nc]VI(isa) = @splat(@splat(@splat(0)));
    var i: usize = 0;
    while (i < kv) : (i += B) {
        var xv: [r]@Vector(B, i8) = undefined;
        inline for (0..r) |q| xv[q] = loadX(isa, j.q + (t + q) * K + i);
        inline for (0..nc) |c| {
            const wv: @Vector(B, i8) = w[(n + c) * K + i ..][0..B].*;
            inline for (0..r) |q| acc[q][c] = dot4(isa, acc[q][c], xv[q], wv);
        }
    }
    const biased = isa == .vnni or isa == .avxvnni;
    inline for (0..r) |q| {
        const O = @Vector(nc, i32);
        var s: O = if (nc == 4) sum4(isa, acc[q]) else @splat(@reduce(.Add, acc[q][0]));
        const o = j.out[(t + q) * j.rows + n ..][0..nc];
        if (biased) s -%= @as(O, @splat(128)) *% @as(O, j.sum[n..][0..nc].*);
        if (kv < K) {
            var rest: [nc]i32 = @splat(0);
            for (kv..K) |ii| for (0..nc) |c| {
                // The biased form took 128 off for each weight.
                const x = @as(i32, j.q[(t + q) * K + ii]) + if (biased) 128 else 0;
                rest[c] += x * w[(n + c) * K + ii];
            };
            s +%= rest;
        }
        const f: @Vector(nc, f32) = @floatFromInt(s);
        const y = f * (@as(@Vector(nc, f32), @splat(j.qs[t + q])) * @as(@Vector(nc, f32), j.scale[n..][0..nc].*));
        o.* = if (j.bias) |b| y + @as(@Vector(nc, f32), b[n..][0..nc].*) else y;
    }
}

/// The sums of the lanes of 4 vectors, in the place of 4 reductions.
inline fn sum4(comptime isa: Isa, a: [4]VI(isa)) @Vector(4, i32) {
    const n = bytes(isa) / 4;
    const m = comptime blk: {
        var lo: [n]i32 = undefined;
        var hi: [n]i32 = undefined;
        var lo2: [n]i32 = undefined;
        var hi2: [n]i32 = undefined;
        for (0..n / 4) |g| for (0..2) |k| {
            const at = 4 * g;
            lo[at + 2 * k] = at + k;
            lo[at + 2 * k + 1] = ~@as(i32, at + k);
            hi[at + 2 * k] = at + 2 + k;
            hi[at + 2 * k + 1] = ~@as(i32, at + 2 + k);
            lo2[at + k] = at + k;
            lo2[at + 2 + k] = ~@as(i32, at + k);
            hi2[at + k] = at + 2 + k;
            hi2[at + 2 + k] = ~@as(i32, at + 2 + k);
        };
        break :blk .{ lo, hi, lo2, hi2 };
    };
    const ab = @shuffle(i32, a[0], a[1], m[0]) +% @shuffle(i32, a[0], a[1], m[1]);
    const cd = @shuffle(i32, a[2], a[3], m[0]) +% @shuffle(i32, a[2], a[3], m[1]);
    const all: [n]i32 = @shuffle(i32, ab, cd, m[2]) +% @shuffle(i32, ab, cd, m[3]);
    var s: @Vector(4, i32) = all[0..4].*;
    inline for (1..n / 4) |g| s +%= @as(@Vector(4, i32), all[4 * g ..][0..4].*);
    return s;
}

/// A row in int8: the largest absolute value goes to 127. Gives the scale.
pub inline fn quantRow(q: [*]i8, x: []const f32) f32 {
    var big: V = @splat(0);
    // 0, or a NaN when a value is a NaN or an infinity, which have no int8
    // form. The maximum passes over a NaN.
    var odd: V = @splat(0);
    var i: usize = 0;
    while (i + lanes <= x.len) : (i += lanes) {
        const v: V = x[i..][0..lanes].*;
        big = @max(big, @abs(v));
        odd += v * @as(V, @splat(0));
    }
    var m = @reduce(.Max, big);
    var bad = @reduce(.Add, odd);
    for (x[i..]) |v| {
        m = @max(m, @abs(v));
        bad += v * 0;
    }
    if (bad != 0 or !(m > 1e-30)) {
        @memset(q[0..x.len], 0);
        return if (bad != 0) std.math.nan(f32) else 0;
    }
    const f = 127 / m;
    i = 0;
    while (i + lanes <= x.len) : (i += lanes) {
        const v = @as(V, x[i..][0..lanes].*) * @as(V, @splat(f));
        const half = @select(f32, v < @as(V, @splat(0)), @as(V, @splat(-0.5)), @as(V, @splat(0.5)));
        const n: @Vector(lanes, i32) = @intFromFloat(v + half);
        q[i..][0..lanes].* = @as(@Vector(lanes, i8), @intCast(n));
    }
    for (x[i..], i..) |v, k| q[k] = @intFromFloat(v * f + @as(f32, if (v < 0) -0.5 else 0.5));
    return m / 127;
}

/// e^x for x <= 88: a power of 2 and a polynomial (Cephes, expf).
pub inline fn exp(x_in: V) V {
    const S = struct {
        inline fn s(v: f32) V {
            return @splat(v);
        }
    };
    const x = @min(@max(x_in, S.s(-87)), S.s(88));
    const k: @Vector(lanes, i32) = @intFromFloat(x * S.s(1.44269504088896341) + @select(f32, x < S.s(0), S.s(-0.5), S.s(0.5)));
    const kf: V = @floatFromInt(k);
    const r = x - kf * S.s(0.693359375) + kf * S.s(2.12194440e-4);
    var p = S.s(1.9875691500e-4);
    for ([_]f32{ 1.3981999507e-3, 8.3334519073e-3, 4.1665795894e-2, 1.6666665459e-1, 5.0000001201e-1 }) |c| p = p * r + S.s(c);
    p = p * r * r + r + S.s(1);
    const two: V = @bitCast((k + @as(@Vector(lanes, i32), @splat(127))) << @splat(23));
    return p * two;
}

/// The three gates of the models, for each element of `a`.
pub const Gate = enum {
    /// a = silu(a)
    silu,
    /// a = silu(a) * b
    swiglu,
    /// a = b * sigmoid(a)
    glu,
};

pub inline fn gate(g: Gate, a: []f32, b: [*]const f32) void {
    switch (g) {
        inline else => |gg| {
            var i: usize = 0;
            while (i < a.len) : (i += lanes) {
                const n = @min(lanes, a.len - i);
                var x: [lanes]f32 = @splat(0);
                var y: [lanes]f32 = @splat(0);
                @memcpy(x[0..n], a[i..][0..n]);
                if (gg != .silu) @memcpy(y[0..n], b[i..][0..n]);
                const xv: V = x;
                const yv: V = y;
                const one: V = @splat(1);
                const s = one / (one + exp(-xv));
                const o: [lanes]f32 = switch (gg) {
                    .silu => xv * s,
                    .swiglu => xv * s * yv,
                    .glu => yv * s,
                };
                @memcpy(a[i..][0..n], o[0..n]);
            }
        },
    }
}

/// Attention of `tq` query rows over `tk` key rows, for `heads` heads of
/// `dim`. q has rows of heads x dim (stride qs), k and v rows of
/// kv_heads x dim (strides ks). Query head h reads key head
/// h / (heads / kv_heads). With `causal`, query row i sees the keys up
/// to `start + i`. out has rows of heads x dim.
pub const Attn = struct {
    q: []const f32,
    k: []const f32,
    v: []const f32,
    out: []f32,
    tq: usize,
    tk: usize,
    heads: usize,
    kv_heads: usize,
    dim: usize,
    causal: bool = false,
    start: usize = 0,
    scratch: []f32,

    /// The count of parts; `scratch` needs parts() x tk values.
    pub fn parts(a: *const Attn) usize {
        return a.heads * (if (a.tq >= 8) @as(usize, 8) else 1);
    }
};

pub inline fn attn(comptime isa: Isa, a: *const Attn, p: usize) void {
    const h = p % a.heads;
    const blk = p / a.heads;
    const blocks = a.parts() / a.heads;
    const rows = (a.tq + blocks - 1) / blocks;
    const lo = blk * rows;
    if (lo >= a.tq) return;
    const hi = @min(a.tq, lo + rows);
    const kh = h / (a.heads / a.kv_heads);
    const sc = a.scratch[p * a.tk ..][0..a.tk];
    const scale = 1 / @sqrt(@as(f32, @floatFromInt(a.dim)));
    const qs = a.heads * a.dim;
    const ks = a.kv_heads * a.dim;
    for (lo..hi) |i| {
        const q = a.q[i * qs + h * a.dim ..][0..a.dim];
        const n = if (a.causal) @min(a.tk, a.start + i + 1) else a.tk;
        var mx: f32 = -std.math.inf(f32);
        for (0..n) |j| {
            sc[j] = dot(isa, q, a.k[j * ks + kh * a.dim ..][0..a.dim]) * scale;
            mx = @max(mx, sc[j]);
        }
        var sum: f32 = 0;
        var j: usize = 0;
        while (j + lanes <= n) : (j += lanes) {
            const e = exp(@as(V, sc[j..][0..lanes].*) - @as(V, @splat(mx)));
            sc[j..][0..lanes].* = e;
            sum += @reduce(.Add, e);
        }
        while (j < n) : (j += 1) {
            sc[j] = @exp(sc[j] - mx);
            sum += sc[j];
        }
        const o = a.out[i * qs + h * a.dim ..][0..a.dim];
        @memset(o, 0);
        for (0..n) |jj| axpy(isa, o, sc[jj] / sum, a.v[jj * ks + kh * a.dim ..][0..a.dim]);
    }
}

/// out += a * w, element by element: one tap of a depthwise conv.
pub inline fn tap(comptime isa: Isa, out: []f32, a: [*]const f32, w: [*]const f32) void {
    var i: usize = 0;
    while (i + lanes <= out.len) : (i += lanes) {
        out[i..][0..lanes].* = mulAdd(isa, @as(V, a[i..][0..lanes].*), @as(V, w[i..][0..lanes].*), @as(V, out[i..][0..lanes].*));
    }
    while (i < out.len) : (i += 1) out[i] += a[i] * w[i];
}

inline fn dot(comptime isa: Isa, a: []const f32, b: []const f32) f32 {
    var acc: V = @splat(0);
    var i: usize = 0;
    while (i + lanes <= a.len) : (i += lanes) acc = mulAdd(isa, @as(V, a[i..][0..lanes].*), @as(V, b[i..][0..lanes].*), acc);
    var s = @reduce(.Add, acc);
    while (i < a.len) : (i += 1) s += a[i] * b[i];
    return s;
}

/// out += p * v, for a row.
inline fn axpy(comptime isa: Isa, out: []f32, p: f32, v: []const f32) void {
    const pv: V = @splat(p);
    var i: usize = 0;
    while (i + lanes <= out.len) : (i += lanes) {
        out[i..][0..lanes].* = mulAdd(isa, pv, @as(V, v[i..][0..lanes].*), @as(V, out[i..][0..lanes].*));
    }
    while (i < out.len) : (i += 1) out[i] += p * v[i];
}
