//! The numeric kernels of the speech models: a matmul with the weights
//! of a file, RMSNorm, RoPE, attention, and the activations.
//!
//! - Weights stay in the map of the file, in BF16 or F32 (`Mat`). The
//!   matmul widens 16 BF16 values to f32 in a vector register (a shift
//!   of each 16 bits to the top of 32 bits).
//! - `linear` splits the output columns into parts and runs the parts on
//!   the thread pool of `ztcl::tensor` (`tensor/pool.zig`). Each output
//!   element has one sum in a fixed order (16 lanes of fused
//!   multiply-adds, then the lanes in a fixed tree), so the count of
//!   threads does not change the bits. The input rows go in blocks of 32
//!   that stay in the cache, and each step reads 2 weight rows and 4
//!   input rows for 8 vector multiply-adds.
//! - With `-weights int8` of `load`, `quantizeAll` turns each big matrix
//!   into int8 with one scale for each row (each output channel): the
//!   largest absolute value of the row maps to 127. The matmul widens 16
//!   int8 values to f32, sums them as for BF16, and multiplies the sum of
//!   the row by its scale at the end.
//! - The activations are f32, row by row.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const pool = @import("../tensor/pool.zig");

pub const lanes = 16;
const V = @Vector(lanes, f32);

pub const WType = enum { bf16, f32, i8 };

/// A weight matrix of `rows` x `cols`, row by row, in the bytes of a file.
pub const Mat = struct {
    dtype: WType,
    data: []const u8,
    rows: usize,
    cols: usize,
    /// The scale of each row, for `.i8`.
    scale: []const f32 = &.{},

    fn rowI8(m: Mat, r: usize) []const i8 {
        const p: [*]const i8 = @ptrCast(m.data.ptr);
        return p[r * m.cols ..][0..m.cols];
    }

    fn rowBf16(m: Mat, r: usize) []align(1) const u16 {
        const p: [*]align(1) const u16 = @ptrCast(m.data.ptr);
        return p[r * m.cols ..][0..m.cols];
    }

    fn rowF32(m: Mat, r: usize) []align(1) const f32 {
        const p: [*]align(1) const f32 = @ptrCast(m.data.ptr);
        return p[r * m.cols ..][0..m.cols];
    }

    /// Element (r, c) as f32.
    pub fn at(m: Mat, r: usize, c: usize) f32 {
        return switch (m.dtype) {
            .bf16 => bf16(m.rowBf16(r)[c]),
            .f32 => m.rowF32(r)[c],
            .i8 => @as(f32, @floatFromInt(m.rowI8(r)[c])) * m.scale[r],
        };
    }

    /// Row r as f32, into `out`.
    pub fn row(m: Mat, r: usize, out: []f32) void {
        for (out, 0..) |*o, c| o.* = m.at(r, c);
    }
};

pub inline fn bf16(x: u16) f32 {
    return @bitCast(@as(u32, x) << 16);
}

inline fn loadW(comptime dt: WType, w: anytype, i: usize) V {
    if (dt == .f32) return w[i..][0..lanes].*;
    if (dt == .i8) {
        const q: @Vector(lanes, i8) = w[i..][0..lanes].*;
        const wide: @Vector(lanes, i32) = q;
        return @floatFromInt(wide);
    }
    const u: @Vector(lanes, u16) = w[i..][0..lanes].*;
    const wide: @Vector(lanes, u32) = u;
    return @bitCast(wide << @splat(16));
}

/// Threads for the kernels: the caller sets it from `Interp.tensor_threads`.
pub const Ctx = struct {
    threads: u32 = 1,
};

const LinearJob = struct {
    out: []f32,
    x: []const f32,
    t: usize,
    w: Mat,
    bias: ?[]const f32,
    per: usize,

    fn part(c: *const anyopaque, p: usize) void {
        const j: *const LinearJob = @ptrCast(@alignCast(c));
        const lo = p * j.per;
        const hi = @min(j.w.rows, lo + j.per);
        switch (j.w.dtype) {
            inline else => |dt| j.cols(dt, lo, hi),
        }
    }

    /// The rows of the input go in blocks of `block` rows, so a block
    /// stays in the cache while the weight rows of the part go by.
    const block = 32;

    fn cols(j: *const LinearJob, comptime dt: WType, lo: usize, hi: usize) void {
        var t0: usize = 0;
        while (t0 < j.t) : (t0 += block) {
            const t1 = @min(j.t, t0 + block);
            var n = lo;
            while (n + 2 <= hi) : (n += 2) j.tileN(dt, 2, n, t0, t1);
            if (n < hi) j.tileN(dt, 1, n, t0, t1);
        }
    }

    /// Output columns n..n+nc of the rows t0..t1, at most 4 rows at a time.
    fn tileN(j: *const LinearJob, comptime dt: WType, comptime nc: usize, n: usize, t0: usize, t1: usize) void {
        const K = j.w.cols;
        const N = j.w.rows;
        const kv = K - K % lanes;
        var w: [nc]switch (dt) {
            .bf16 => []align(1) const u16,
            .f32 => []align(1) const f32,
            .i8 => []const i8,
        } = undefined;
        var b: [nc]f32 = undefined;
        inline for (0..nc) |c| {
            w[c] = switch (dt) {
                .bf16 => j.w.rowBf16(n + c),
                .f32 => j.w.rowF32(n + c),
                .i8 => j.w.rowI8(n + c),
            };
            b[c] = if (j.bias) |bb| bb[n + c] else 0;
        }
        var t = t0;
        while (t < t1) {
            const rows = @min(4, t1 - t);
            switch (rows) {
                inline 1, 2, 3, 4 => |r| {
                    var acc: [r][nc]V = @splat(@splat(@splat(0)));
                    var i: usize = 0;
                    while (i < kv) : (i += lanes) {
                        var wv: [nc]V = undefined;
                        inline for (0..nc) |c| wv[c] = loadW(dt, w[c], i);
                        inline for (0..r) |q| {
                            const xv: V = j.x[(t + q) * K + i ..][0..lanes].*;
                            inline for (0..nc) |c| acc[q][c] = @mulAdd(V, xv, wv[c], acc[q][c]);
                        }
                    }
                    inline for (0..r) |q| inline for (0..nc) |c| {
                        var s = @reduce(.Add, acc[q][c]);
                        var ii = kv;
                        while (ii < K) : (ii += 1) {
                            const wf: f32 = switch (dt) {
                                .bf16 => bf16(w[c][ii]),
                                .f32 => w[c][ii],
                                .i8 => @floatFromInt(w[c][ii]),
                            };
                            s += j.x[(t + q) * K + ii] * wf;
                        }
                        if (dt == .i8) s *= j.w.scale[n + c];
                        j.out[(t + q) * N + n + c] = s + b[c];
                    };
                    t += r;
                },
                else => unreachable,
            }
        }
    }
};

/// out[t][n] = sum_k x[t][k] w[n][k] + bias[n], for t < T.
pub fn linear(ctx: Ctx, out: []f32, x: []const f32, T: usize, w: Mat, bias: ?[]const f32) void {
    std.debug.assert(x.len >= T * w.cols and out.len >= T * w.rows);
    const parts = @max(1, @min(w.rows / 16, @as(usize, ctx.threads) * 8));
    const per = (w.rows + parts - 1) / parts;
    const job: LinearJob = .{ .out = out, .x = x, .t = T, .w = w, .bias = bias, .per = per };
    pool.run(ctx.threads, (w.rows + per - 1) / per, &job, LinearJob.part);
}

/// The matrix `m` in int8 with one scale for each row, in memory of `a`.
pub fn quantize(a: std.mem.Allocator, m: Mat) std.mem.Allocator.Error!Mat {
    const q = try a.alloc(i8, m.rows * m.cols);
    const scale = try a.alloc(f32, m.rows);
    for (0..m.rows) |r| {
        var big: f32 = 0;
        for (0..m.cols) |c| big = @max(big, @abs(m.at(r, c)));
        scale[r] = if (big > 0) big / 127 else 1;
        const inv = 1 / scale[r];
        for (q[r * m.cols ..][0..m.cols], 0..) |*o, c| o.* = @intFromFloat(@round(std.math.clamp(m.at(r, c) * inv, -127, 127)));
    }
    return .{ .dtype = .i8, .data = std.mem.sliceAsBytes(q), .rows = m.rows, .cols = m.cols, .scale = scale };
}

/// Turns each matrix of the weights `p` (a pointer to a model struct)
/// into int8: the fields of type `Mat` and `?Mat`, and the slices of
/// `Mat` and of structs with them, 3 levels deep. A field with a name
/// that ends in `_pos` (a table of positions, not a matmul) and a matrix
/// of fewer than 64 columns stay as they are.
pub fn quantizeAll(a: std.mem.Allocator, p: anytype) std.mem.Allocator.Error!void {
    return walk(a, p, 3);
}

fn walk(a: std.mem.Allocator, p: anytype, comptime depth: u32) std.mem.Allocator.Error!void {
    const T = @TypeOf(p.*);
    if (T == Mat) {
        if (p.dtype != .i8 and p.cols >= 64) p.* = try quantize(a, p.*);
        return;
    }
    if (depth == 0) return;
    switch (@typeInfo(T)) {
        .@"struct" => |info| inline for (info.field_names) |name| {
            if (comptime !std.mem.endsWith(u8, name, "_pos")) try walk(a, &@field(p.*, name), depth - 1);
        },
        .optional => |o| if (o.child == Mat) {
            if (p.*) |*v| try walk(a, v, depth - 1);
        },
        .pointer => |pi| if (pi.size == .slice and !pi.attrs.@"const" and (pi.child == Mat or @typeInfo(pi.child) == .@"struct")) {
            for (p.*) |*e| try walk(a, e, depth - 1);
        },
        else => {},
    }
}

/// RMSNorm of each row of `width` values: x / sqrt(mean(x^2) + eps) * g.
pub fn rmsnorm(out: []f32, x: []const f32, width: usize, g: []const f32, eps: f32) void {
    var r: usize = 0;
    while (r * width < x.len) : (r += 1) {
        const a = x[r * width ..][0..width];
        const o = out[r * width ..][0..width];
        var ss: f32 = 0;
        for (a) |v| ss += v * v;
        const f = 1 / @sqrt(ss / @as(f32, @floatFromInt(width)) + eps);
        for (o, a, g) |*y, v, gg| y.* = v * f * gg;
    }
}

pub inline fn silu(x: f32) f32 {
    return x / (1 + @exp(-x));
}

pub inline fn sigmoid(x: f32) f32 {
    return 1 / (1 + @exp(-x));
}

/// The table of RoPE for positions 0..n and a head of `dim`: cos and
/// sin of pos * theta^(-2i / dim) for i < dim / 2.
pub const Rope = struct {
    cos: []f32,
    sin: []f32,
    half: usize,

    pub fn init(gpa: std.mem.Allocator, n: usize, dim: usize, theta: f64) !Rope {
        const half = dim / 2;
        const r: Rope = .{ .cos = try gpa.alloc(f32, n * half), .sin = try gpa.alloc(f32, n * half), .half = half };
        for (0..n) |p| for (0..half) |i| {
            const inv: f32 = @floatCast(1 / std.math.pow(f64, theta, @as(f64, @floatFromInt(2 * i)) / @as(f64, @floatFromInt(dim))));
            // The reference computes the angle in f32.
            const ang: f32 = @as(f32, @floatFromInt(p)) * inv;
            r.cos[p * half + i] = @cos(ang);
            r.sin[p * half + i] = @sin(ang);
        };
        return r;
    }

    pub fn deinit(r: *Rope, gpa: std.mem.Allocator) void {
        gpa.free(r.cos);
        gpa.free(r.sin);
    }

    /// Rotates one head at position `pos` (the rotate_half form).
    pub fn apply(r: *const Rope, h: []f32, pos: usize) void {
        const c = r.cos[pos * r.half ..][0..r.half];
        const s = r.sin[pos * r.half ..][0..r.half];
        for (0..r.half) |i| {
            const a = h[i];
            const b = h[i + r.half];
            h[i] = a * c[i] - b * s[i];
            h[i + r.half] = b * c[i] + a * s[i];
        }
    }
};

pub fn dot(a: []const f32, b: []const f32) f32 {
    var acc: V = @splat(0);
    var i: usize = 0;
    while (i + lanes <= a.len) : (i += lanes) acc += @as(V, a[i..][0..lanes].*) * @as(V, b[i..][0..lanes].*);
    var s = @reduce(.Add, acc);
    while (i < a.len) : (i += 1) s += a[i] * b[i];
    return s;
}

/// out += p * v, for a row.
fn axpy(out: []f32, p: f32, v: []const f32) void {
    const pv: V = @splat(p);
    var i: usize = 0;
    while (i + lanes <= out.len) : (i += lanes) {
        const o: V = out[i..][0..lanes].*;
        out[i..][0..lanes].* = o + pv * @as(V, v[i..][0..lanes].*);
    }
    while (i < out.len) : (i += 1) out[i] += p * v[i];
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

    fn part(c: *const anyopaque, p: usize) void {
        const a: *const Attn = @ptrCast(@alignCast(c));
        const h = p % a.heads;
        const block = p / a.heads;
        const blocks = a.parts() / a.heads;
        const rows = (a.tq + blocks - 1) / blocks;
        const lo = block * rows;
        if (lo >= a.tq) return;
        const hi = @min(a.tq, lo + rows);
        const g = a.heads / a.kv_heads;
        const kh = h / g;
        const sc = a.scratch[p * a.tk ..][0..a.tk];
        const scale = 1 / @sqrt(@as(f32, @floatFromInt(a.dim)));
        const qs = a.heads * a.dim;
        const ks = a.kv_heads * a.dim;
        for (lo..hi) |i| {
            const q = a.q[i * qs + h * a.dim ..][0..a.dim];
            const n = if (a.causal) @min(a.tk, a.start + i + 1) else a.tk;
            var mx: f32 = -std.math.inf(f32);
            for (0..n) |j| {
                sc[j] = dot(q, a.k[j * ks + kh * a.dim ..][0..a.dim]) * scale;
                mx = @max(mx, sc[j]);
            }
            var sum: f32 = 0;
            for (sc[0..n]) |*s| {
                s.* = @exp(s.* - mx);
                sum += s.*;
            }
            const o = a.out[i * qs + h * a.dim ..][0..a.dim];
            @memset(o, 0);
            for (0..n) |j| axpy(o, sc[j] / sum, a.v[j * ks + kh * a.dim ..][0..a.dim]);
        }
    }

    /// The count of parts; `scratch` needs parts() x tk values.
    pub fn parts(a: *const Attn) usize {
        return a.heads * (if (a.tq >= 8) @as(usize, 8) else 1);
    }

    pub fn run(a: *const Attn, ctx: Ctx) void {
        pool.run(ctx.threads, a.parts(), a, part);
    }
};

test "kernels: linear with bf16 weights matches a plain sum, with any count of threads" {
    const gpa = std.testing.allocator;
    const N = 37;
    const K = 50;
    const T = 7;
    var wb: [N * K]u16 = undefined;
    var x: [T * K]f32 = undefined;
    var prng = std.Random.DefaultPrng.init(1);
    const r = prng.random();
    for (&wb) |*w| w.* = @truncate(@as(u32, @bitCast(r.float(f32) - 0.5)) >> 16);
    for (&x) |*v| v.* = r.float(f32) - 0.5;
    const m: Mat = .{ .dtype = .bf16, .data = std.mem.sliceAsBytes(&wb), .rows = N, .cols = K };
    var bias: [N]f32 = undefined;
    for (&bias, 0..) |*b, i| b.* = @floatFromInt(i);
    const o1 = try gpa.alloc(f32, T * N);
    defer gpa.free(o1);
    const o4 = try gpa.alloc(f32, T * N);
    defer gpa.free(o4);
    linear(.{ .threads = 1 }, o1, &x, T, m, &bias);
    linear(.{ .threads = 4 }, o4, &x, T, m, &bias);
    try std.testing.expectEqualSlices(f32, o1, o4);
    for (0..T) |t| for (0..N) |n| {
        var s: f64 = 0;
        for (0..K) |kk| s += @as(f64, x[t * K + kk]) * bf16(wb[n * K + kk]);
        try std.testing.expectApproxEqAbs(@as(f32, @floatCast(s + bias[n])), o1[t * N + n], 1e-4);
    };
}

test "kernels: attention of one key gives its value" {
    const q = [_]f32{ 1, 0, 0, 1 };
    const k = [_]f32{ 0.5, 0.5 };
    const v = [_]f32{ 3, 4 };
    var out: [4]f32 = undefined;
    var scratch: [2]f32 = undefined;
    const a: Attn = .{ .q = &q, .k = &k, .v = &v, .out = &out, .tq = 1, .tk = 1, .heads = 2, .kv_heads = 1, .dim = 2, .scratch = &scratch };
    a.run(.{});
    try std.testing.expectEqualSlices(f32, &.{ 3, 4, 3, 4 }, &out);
}

test "kernels: linear with int8 weights is near the BF16 result" {
    const gpa = std.testing.allocator;
    const N = 5;
    const K = 70;
    var w: [N * K]f32 = undefined;
    var x: [3 * K]f32 = undefined;
    for (&w, 0..) |*v, i| v.* = @sin(@as(f32, @floatFromInt(i)) * 0.37);
    for (&x, 0..) |*v, i| v.* = @cos(@as(f32, @floatFromInt(i)) * 0.11);
    const m: Mat = .{ .dtype = .f32, .data = std.mem.sliceAsBytes(&w), .rows = N, .cols = K };
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const q = try quantize(arena.allocator(), m);
    var y0: [3 * N]f32 = undefined;
    var y1: [3 * N]f32 = undefined;
    linear(.{}, &y0, &x, 3, m, null);
    linear(.{}, &y1, &x, 3, q, null);
    for (y0, y1) |a, b| try std.testing.expectApproxEqAbs(a, b, 0.05);
    try std.testing.expectApproxEqAbs(m.at(2, 9), q.at(2, 9), 0.01);
}
