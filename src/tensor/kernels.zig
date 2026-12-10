//! The numeric kernels of the tensor value (`ztcl::tensor`).
//!
//! Each kernel is a generic function over the element type (f32, f64, or
//! i32) and works on raw pointers. The caller checks each size and each
//! index before the call. The kernels have no state and no host call, so
//! a build of this file for wasm32-freestanding gives the same bits.
//!
//! Algorithms:
//! - `binop` broadcasts two operands of one rank. A dimension of size 1 gets
//!   the stride 0. An odometer walks the outer dimensions, and one tight
//!   loop runs along the last dimension.
//! - `matmul` is the i-k-j loop in tiles of 64 rows by 256 columns of `b`,
//!   with `@Vector` code in the inner loop. The tiles go in rising order, so
//!   each output element gets its products in the same order as the plain
//!   loop. The result bits do not depend on the tile size or on the vector
//!   width.
//! - `linear` is x times the transpose of w, with the rows of w in memory
//!   order. It takes blocks of 8 rows of w (4 for f64), multiplies each by
//!   a vector of x, and transposes the products in registers, so each lane
//!   adds the products of one output in rising order. It has the bits of
//!   `matmul` with the transposed matrix. A part of the output columns can
//!   run on each thread (`pool.zig`).
//! - `tmatmul` is the transpose of a times b with no transposed copy: for
//!   each row r it adds a[r, i] times row r of b to row i of the output,
//!   so each element gets its products in rising order of r, the order of
//!   `matmul` of the transposed matrix. A part of the output rows can run
//!   on each thread.
//! - `ungather` adds the rows of g at their index in the order of the
//!   index, and `adam` and `sgd` compute each element in f64 and round
//!   each state to the dtype once.
//! - `reduce` works on the view (outer, n, inner): it reduces the middle
//!   axis. A sum of f32 values uses an f64 accumulator, from the first
//!   element to the last. A sum with inner > 1 walks the rows of the
//!   middle axis in memory order with one accumulator for each inner
//!   element, in the same order for each element.
//! - `logsoftmax` of f32 computes 8 exponentials at once with `expF32x8`,
//!   a vector form of the expf of compiler-rt with the same operations in
//!   the same order, so each lane has the bits of `@exp`. A lane that
//!   needs a special path sends its block of 8 to `@exp`.
//!   `exp` and `sigmoid` of f32 use it too.
//! - `attention` runs the steps of the attention of one query row over a
//!   cache with the operations of the separate commands in their order.
//! - `argsort` is a stable merge sort of the indices, with runs of 16
//!   sorted by insertion. `topk` keeps a sorted list of K indices.
//! - `sumFast` is the opt-in sum of `tensor sum -fast`: 16 accumulators in
//!   f64 (two vectors of 8 lanes), lane i adds the elements i, i + 16,
//!   i + 32, and so on, then the lanes add in a fixed tree. The order is
//!   fixed, so the bits do not depend on the build or the CPU, but they
//!   differ from the sum from the first element to the last.
//! - The random generator is splitmix64 (Steele, Lea, Flood 2014, public
//!   domain reference code by Vigna). Normal values use Box-Muller.
//! - The math functions: `pow` and `tanh` are the Zig code of
//!   `std.math`. `exp`, `log`, `sin`, and `cos` are the builtins of Zig,
//!   which call the code of compiler-rt in a build with no libc, and the
//!   libm of the host in a build that links libc (libztcl, `-Dcext`), as
//!   the same functions of `expr` do. In such a build their bits can
//!   differ between two hosts. Each build on one host gives the same bits
//!   on each run, so rule 4 holds for a host and a build.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const math = std.math;

pub const BinOp = enum(u32) { add, sub, mul, div, pow, max, min, gt, lt, ge, le, eq, first };
pub const UnOp = enum(u32) { neg, abs, exp, log, sqrt, tanh, sigmoid, relu, step, square, sign, sin, cos, recip };
pub const RedOp = enum(u32) { sum, mean, max, min, argmax, prod };

fn isInt(comptime T: type) bool {
    return @typeInfo(T) == .int;
}

fn ipow(x: i32, y: i32) i32 {
    if (y < 0) return if (x == 1) 1 else if (x == -1) (if (y & 1 == 0) 1 else -1) else 0;
    var r: i32 = 1;
    var b = x;
    var e: u32 = @intCast(y);
    while (e != 0) : (e >>= 1) {
        if (e & 1 != 0) r *%= b;
        b *%= b;
    }
    return r;
}

inline fn bin(comptime T: type, comptime op: BinOp, x: T, y: T) T {
    const int = comptime isInt(T);
    return switch (op) {
        .add => if (int) x +% y else x + y,
        .sub => if (int) x -% y else x - y,
        .mul => if (int) x *% y else x * y,
        // An integer division by zero gives 0. The quotient of the least
        // integer and -1 wraps.
        .div => if (int) (if (y == 0) 0 else if (y == -1) 0 -% x else @divTrunc(x, y)) else x / y,
        .pow => if (int) ipow(x, y) else math.pow(T, x, y),
        .max => if (x > y) x else y,
        .min => if (x < y) x else y,
        .gt => if (x > y) 1 else 0,
        .lt => if (x < y) 1 else 0,
        .ge => if (x >= y) 1 else 0,
        .le => if (x <= y) 1 else 0,
        .eq => if (x == y) 1 else 0,
        .first => x,
    };
}

/// The wasm builds compile one `binopImpl` for each type, with the
/// operator as a run-time value, in place of one for each operator. It
/// keeps about 24 KB out of the module. The bits are the same.
const small_binop = @import("builtin").cpu.arch.isWasm();

pub fn binop(comptime T: type, op: BinOp, a: [*]const T, b: [*]const T, out: [*]T, rank: usize, ash: [*]const u32, bsh: [*]const u32, osh: [*]const u32) void {
    if (small_binop) return binopImpl(T, null, op, a, b, out, rank, ash, bsh, osh);
    switch (op) {
        inline else => |o| binopImpl(T, o, o, a, b, out, rank, ash, bsh, osh),
    }
}

/// `bin` with the operator `oc` when it is known at compile time, else
/// with the run-time operator `op`.
inline fn binAt(comptime T: type, comptime oc: ?BinOp, op: BinOp, x: T, y: T) T {
    if (oc) |c| return bin(T, c, x, y);
    return switch (op) {
        inline else => |c| bin(T, c, x, y),
    };
}

fn binopImpl(comptime T: type, comptime oc: ?BinOp, op_rt: BinOp, a: [*]const T, b: [*]const T, out: [*]T, rank: usize, ash: [*]const u32, bsh: [*]const u32, osh: [*]const u32) void {
    const op = op_rt;
    if (rank == 0) {
        out[0] = binAt(T, oc, op, a[0], b[0]);
        return;
    }
    var sa: [8]usize = undefined;
    var sb: [8]usize = undefined;
    var acc_a: usize = 1;
    var acc_b: usize = 1;
    var i = rank;
    while (i > 0) {
        i -= 1;
        sa[i] = if (ash[i] == 1) 0 else acc_a;
        sb[i] = if (bsh[i] == 1) 0 else acc_b;
        acc_a *= ash[i];
        acc_b *= bsh[i];
    }
    const last = rank - 1;
    const n: usize = osh[last];
    var outer: usize = 1;
    for (0..last) |d| outer *= osh[d];
    var idx: [8]usize = @splat(0);
    var o: usize = 0;
    const ia = sa[last];
    const ib = sb[last];
    for (0..outer) |_| {
        var oa: usize = 0;
        var ob: usize = 0;
        for (0..last) |d| {
            oa += idx[d] * sa[d];
            ob += idx[d] * sb[d];
        }
        const po = out + o;
        const pa = a + oa;
        const pb = b + ob;
        if (ia == 1 and ib == 1) {
            for (0..n) |j| po[j] = binAt(T, oc, op, pa[j], pb[j]);
        } else if (ia == 1) {
            const y = pb[0];
            for (0..n) |j| po[j] = binAt(T, oc, op, pa[j], y);
        } else if (ib == 1) {
            const x = pa[0];
            for (0..n) |j| po[j] = binAt(T, oc, op, x, pb[j]);
        } else {
            const v = binAt(T, oc, op, pa[0], pb[0]);
            for (0..n) |j| po[j] = v;
        }
        o += n;
        var d = last;
        while (d > 0) {
            d -= 1;
            idx[d] += 1;
            if (idx[d] < osh[d]) break;
            idx[d] = 0;
        }
    }
}

/// Sums `a` (shape `ash`) down to the shape `osh`. The two shapes have one
/// rank, and each dimension of `osh` is 1 or the dimension of `ash`.
pub fn sumto(comptime T: type, a: [*]const T, out: [*]T, rank: usize, ash: [*]const u32, osh: [*]const u32) void {
    var so: [8]usize = undefined;
    var acc: usize = 1;
    var total: usize = 1;
    var i = rank;
    while (i > 0) {
        i -= 1;
        so[i] = if (osh[i] == 1 and ash[i] != 1) 0 else acc;
        acc *= osh[i];
        total *= ash[i];
    }
    for (0..acc) |j| out[j] = 0;
    if (rank == 0) {
        out[0] = a[0];
        return;
    }
    if (total == 0) return;
    const last = rank - 1;
    const n: usize = ash[last];
    const outer = total / n;
    var idx: [8]usize = @splat(0);
    var p: usize = 0;
    for (0..outer) |_| {
        var oo: usize = 0;
        for (0..last) |d| oo += idx[d] * so[d];
        if (so[last] == 0) {
            var s = out[oo];
            for (0..n) |j| s = bin(T, .add, s, a[p + j]);
            out[oo] = s;
        } else {
            for (0..n) |j| out[oo + j] = bin(T, .add, out[oo + j], a[p + j]);
        }
        p += n;
        var d = last;
        while (d > 0) {
            d -= 1;
            idx[d] += 1;
            if (idx[d] < ash[d]) break;
            idx[d] = 0;
        }
    }
}

inline fn un(comptime T: type, comptime op: UnOp, x: T) T {
    if (comptime isInt(T)) {
        return switch (op) {
            .neg => 0 -% x,
            .abs => if (x < 0) 0 -% x else x,
            .relu => if (x > 0) x else 0,
            .step => if (x > 0) 1 else 0,
            .square => x *% x,
            .sign => if (x > 0) 1 else if (x < 0) -1 else 0,
            else => 0,
        };
    }
    return switch (op) {
        .neg => -x,
        .abs => @abs(x),
        .exp => @exp(x),
        .log => @log(x),
        .sqrt => @sqrt(x),
        .tanh => math.tanh(x),
        .sigmoid => 1 / (1 + @exp(-x)),
        .relu => if (x > 0) x else 0,
        .step => if (x > 0) 1 else 0,
        .square => x * x,
        .sign => if (x > 0) 1 else if (x < 0) -1 else 0,
        .sin => @sin(x),
        .cos => @cos(x),
        .recip => 1 / x,
    };
}

/// Gives false for a float function on integers.
pub fn unop(comptime T: type, op: UnOp, a: [*]const T, out: [*]T, n: usize) bool {
    if (comptime isInt(T)) {
        switch (op) {
            .neg, .abs, .relu, .step, .square, .sign => {},
            else => return false,
        }
    }
    switch (op) {
        inline else => |o| {
            var j0: usize = 0;
            if (T == f32 and vexp and (o == .exp or o == .sigmoid)) {
                // 8 lanes of `expF32x8`, with the operations of `un`.
                const V = @Vector(8, f32);
                const one: V = @splat(1);
                while (j0 + 8 <= n) : (j0 += 8) {
                    const x: V = a[j0..][0..8].*;
                    if (expF32x8(if (o == .exp) x else -x)) |e| {
                        out[j0..][0..8].* = if (o == .exp) e else one / (one + e);
                    } else {
                        inline for (0..8) |l| out[j0 + l] = un(T, o, x[l]);
                    }
                }
            }
            for (j0..n) |j| out[j] = un(T, o, a[j]);
        },
    }
    return true;
}

const tile_j = 64;
const tile_k = 256;

/// out (n by k) = a (n by m) times b (m by k).
///
/// The inner loop adds 4 rows of `b` to one output row, 8 elements (4 for
/// f64) at a time with `@Vector`. Each output element still gets its
/// products one by one in rising order of j, with a multiply and then an
/// add, so the vector code, the scalar tail, and the scalar code of the wasm
/// build give the same bits.
pub fn matmul(comptime T: type, noalias a: [*]const T, noalias b: [*]const T, noalias out: [*]T, n: usize, m: usize, k: usize) void {
    const int = comptime isInt(T);
    const vl = if (@sizeOf(T) == 8) 4 else 8;
    const V = @Vector(vl, T);
    for (0..n * k) |i| out[i] = 0;
    var j0: usize = 0;
    while (j0 < m) : (j0 += tile_j) {
        const j1 = @min(j0 + tile_j, m);
        var k0: usize = 0;
        while (k0 < k) : (k0 += tile_k) {
            const kn = @min(k0 + tile_k, k) - k0;
            for (0..n) |i| {
                const po = out + i * k + k0;
                const pa = a + i * m;
                var j = j0;
                while (j + 4 <= j1) : (j += 4) {
                    const b0 = b + j * k + k0;
                    const b1 = b0 + k;
                    const b2 = b1 + k;
                    const b3 = b2 + k;
                    const x0: V = @splat(pa[j]);
                    const x1: V = @splat(pa[j + 1]);
                    const x2: V = @splat(pa[j + 2]);
                    const x3: V = @splat(pa[j + 3]);
                    var c: usize = 0;
                    while (c + vl <= kn) : (c += vl) {
                        var v: V = po[c..][0..vl].*;
                        if (int) {
                            v +%= x0 *% @as(V, b0[c..][0..vl].*);
                            v +%= x1 *% @as(V, b1[c..][0..vl].*);
                            v +%= x2 *% @as(V, b2[c..][0..vl].*);
                            v +%= x3 *% @as(V, b3[c..][0..vl].*);
                        } else {
                            v += x0 * @as(V, b0[c..][0..vl].*);
                            v += x1 * @as(V, b1[c..][0..vl].*);
                            v += x2 * @as(V, b2[c..][0..vl].*);
                            v += x3 * @as(V, b3[c..][0..vl].*);
                        }
                        po[c..][0..vl].* = v;
                    }
                    while (c < kn) : (c += 1) {
                        var s = po[c];
                        s = bin(T, .add, s, bin(T, .mul, pa[j], b0[c]));
                        s = bin(T, .add, s, bin(T, .mul, pa[j + 1], b1[c]));
                        s = bin(T, .add, s, bin(T, .mul, pa[j + 2], b2[c]));
                        s = bin(T, .add, s, bin(T, .mul, pa[j + 3], b3[c]));
                        po[c] = s;
                    }
                }
                while (j < j1) : (j += 1) {
                    const x = pa[j];
                    const pb = b + j * k + k0;
                    for (0..kn) |c| po[c] = bin(T, .add, po[c], bin(T, .mul, x, pb[c]));
                }
            }
        }
    }
}

/// out (m by k) = the transpose of a (n by m) times b (n by k), the rows
/// r0..r1 of out: out[i, c] is the sum of a[r, i] * b[r, c] for r in
/// rising order, with a multiply and then an add, from 0. So each element
/// has the bits of `matmul` of the transpose of a and b. The loop takes
/// blocks of `tile_j` output rows by `tile_k` columns, and for each row r
/// of a and b it adds the products to each row of the block, `vl` columns
/// at a time.
pub fn tmatmul(comptime T: type, noalias a: [*]const T, noalias b: [*]const T, noalias out: [*]T, n: usize, m: usize, k: usize, r0: usize, r1: usize) void {
    for (r0 * k..r1 * k) |i| out[i] = 0;
    var k0: usize = 0;
    while (k0 < k) : (k0 += tile_k) {
        const kn = @min(k0 + tile_k, k) - k0;
        var b0 = r0;
        while (b0 < r1) : (b0 += tile_j) {
            const b1 = @min(b0 + tile_j, r1);
            tmatmulBlock(T, a, b, out, n, m, k, k0, kn, b0, b1);
        }
    }
}

/// The output rows b0..b1 and columns k0..k0+kn of `tmatmul`: a block that
/// stays in the cache while the rows r of a and b go by.
inline fn tmatmulBlock(comptime T: type, noalias a: [*]const T, noalias b: [*]const T, noalias out: [*]T, n: usize, m: usize, k: usize, k0: usize, kn: usize, b0: usize, b1: usize) void {
    const int = comptime isInt(T);
    const vl = if (@sizeOf(T) == 8) 4 else 8;
    const V = @Vector(vl, T);
    var r: usize = 0;
    // Four rows of a and b at a time: each output vector gets the four
    // products one by one in rising order of r, with one load and one
    // store.
    while (r + 4 <= n) : (r += 4) {
        const q0 = b + r * k + k0;
        const q1 = q0 + k;
        const q2 = q1 + k;
        const q3 = q2 + k;
        const pa = a + r * m;
        for (b0..b1) |i| {
            const x0 = pa[i];
            const x1 = pa[m + i];
            const x2 = pa[2 * m + i];
            const x3 = pa[3 * m + i];
            const v0: V = @splat(x0);
            const v1: V = @splat(x1);
            const v2: V = @splat(x2);
            const v3: V = @splat(x3);
            const po = out + i * k + k0;
            var c: usize = 0;
            while (c + vl <= kn) : (c += vl) {
                var v: V = po[c..][0..vl].*;
                if (int) {
                    v +%= v0 *% @as(V, q0[c..][0..vl].*);
                    v +%= v1 *% @as(V, q1[c..][0..vl].*);
                    v +%= v2 *% @as(V, q2[c..][0..vl].*);
                    v +%= v3 *% @as(V, q3[c..][0..vl].*);
                } else {
                    v += v0 * @as(V, q0[c..][0..vl].*);
                    v += v1 * @as(V, q1[c..][0..vl].*);
                    v += v2 * @as(V, q2[c..][0..vl].*);
                    v += v3 * @as(V, q3[c..][0..vl].*);
                }
                po[c..][0..vl].* = v;
            }
            while (c < kn) : (c += 1) {
                var t = po[c];
                t = bin(T, .add, t, bin(T, .mul, x0, q0[c]));
                t = bin(T, .add, t, bin(T, .mul, x1, q1[c]));
                t = bin(T, .add, t, bin(T, .mul, x2, q2[c]));
                t = bin(T, .add, t, bin(T, .mul, x3, q3[c]));
                po[c] = t;
            }
        }
    }
    while (r < n) : (r += 1) {
        const pb = b + r * k + k0;
        const pa = a + r * m;
        for (b0..b1) |i| {
            const x = pa[i];
            const po = out + i * k + k0;
            const xv: V = @splat(x);
            var c: usize = 0;
            while (c + vl <= kn) : (c += vl) {
                var v: V = po[c..][0..vl].*;
                if (int) v +%= xv *% @as(V, pb[c..][0..vl].*) else v += xv * @as(V, pb[c..][0..vl].*);
                po[c..][0..vl].* = v;
            }
            while (c < kn) : (c += 1) po[c] = bin(T, .add, po[c], bin(T, .mul, x, pb[c]));
        }
    }
}

/// out (nrows by cols) is zero, and row idx[i] of out adds row i of g, for
/// i in rising order. It is the adjoint of `gather`. Gives false for an
/// index out of range, before a write.
pub fn ungather(comptime T: type, g: [*]const T, idx: [*]const i32, out: [*]T, nidx: usize, cols: usize, nrows: usize) bool {
    for (0..nidx) |i| {
        if (idx[i] < 0 or @as(usize, @intCast(idx[i])) >= nrows) return false;
    }
    for (0..nrows * cols) |i| out[i] = 0;
    for (0..nidx) |i| {
        const po = out + @as(usize, @intCast(idx[i])) * cols;
        const pg = g + i * cols;
        for (0..cols) |c| po[c] = bin(T, .add, po[c], pg[c]);
    }
    return true;
}

/// out (n - w + 1 by w cols) has the rows r..r+w-1 of x (n by cols) side by
/// side in row r: the input of a convolution of width w as one matmul.
pub fn window(comptime T: type, x: [*]const T, out: [*]T, n: usize, cols: usize, w: usize) void {
    const rows = n - w + 1;
    for (0..rows) |r| {
        for (0..w) |j| @memcpy(out[(r * w + j) * cols ..][0..cols], x[(r + j) * cols ..][0..cols]);
    }
}

/// The adjoint of `window`: out (n by cols) is zero, and part j of row r
/// of g adds to row r + j of out, for r in rising order and then j.
pub fn unwindow(comptime T: type, g: [*]const T, out: [*]T, n: usize, cols: usize, w: usize) void {
    for (0..n * cols) |i| out[i] = 0;
    const rows = n - w + 1;
    for (0..rows) |r| {
        for (0..w) |j| {
            const po = out + (r + j) * cols;
            const pg = g + (r * w + j) * cols;
            for (0..cols) |c| po[c] = bin(T, .add, po[c], pg[c]);
        }
    }
}

/// One step of Adam on n elements, in f64 for each element:
/// m' = b1 m + (1 - b1) g and v' = b2 v + (1 - b2) g g, each rounded to T;
/// then p' = p - lr decay p - lr (m' c1) / (sqrt(v' c2) + eps), rounded
/// to T. c1 and c2 are the bias corrections 1 / (1 - b^t) of the caller.
pub fn adam(comptime T: type, p: [*]const T, g: [*]const T, m: [*]const T, v: [*]const T, po: [*]T, mo: [*]T, vo: [*]T, n: usize, lr: f64, b1: f64, b2: f64, eps: f64, decay: f64, c1: f64, c2: f64) void {
    for (0..n) |j| {
        const gj: f64 = g[j];
        const mj: T = @floatCast(b1 * @as(f64, m[j]) + (1 - b1) * gj);
        const vj: T = @floatCast(b2 * @as(f64, v[j]) + (1 - b2) * (gj * gj));
        const pj: f64 = p[j];
        const step = lr * (@as(f64, mj) * c1) / (@sqrt(@as(f64, vj) * c2) + eps);
        po[j] = @floatCast(pj - lr * decay * pj - step);
        mo[j] = mj;
        vo[j] = vj;
    }
}

/// One step of SGD with momentum on n elements, in f64 for each element:
/// d = g + decay p, m' = mu m + d rounded to T, and p' = p - lr u rounded
/// to T, with u = m', or d + mu m' for Nesterov.
pub fn sgd(comptime T: type, p: [*]const T, g: [*]const T, m: [*]const T, po: [*]T, mo: [*]T, n: usize, lr: f64, mu: f64, decay: f64, nesterov: bool) void {
    for (0..n) |j| {
        const pj: f64 = p[j];
        const d = @as(f64, g[j]) + decay * pj;
        const mj: T = @floatCast(mu * @as(f64, m[j]) + d);
        const u = if (nesterov) d + mu * @as(f64, mj) else @as(f64, mj);
        po[j] = @floatCast(pj - lr * u);
        mo[j] = mj;
    }
}

/// out (n by k) = x (n by m) times the transpose of w (k by m): out[i, c]
/// is the sum of x[i, j] * w[c, j] for j in rising order, with a
/// multiply and then an add, from 0. So each element has the bits of
/// `matmul` of x and the transpose of w. Only the outputs c0..c1 of each
/// row are written, so threads can split the columns.
///
/// The vector path takes 8 rows of `w` (4 for f64) and one vector of x,
/// multiplies them, and transposes the products in registers. Then lane q
/// of the sum adds the products of row c + q one by one in rising order
/// of j. Two such blocks run at once, so two chains of adds overlap.
pub fn linear(comptime T: type, noalias x: [*]const T, noalias w: [*]const T, noalias out: [*]T, n: usize, m: usize, k: usize, c0: usize, c1: usize) void {
    const vl = if (@sizeOf(T) == 8) 4 else 8;
    const V = @Vector(vl, T);
    const int = comptime isInt(T);
    for (0..n) |i| {
        const px = x + i * m;
        const po = out + i * k;
        var c = c0;
        while (c + 2 * vl <= c1) : (c += 2 * vl) {
            var s0: V = @splat(0);
            var s1: V = @splat(0);
            var j: usize = 0;
            // A prefetch of the next block of rows, one part of it for each
            // step of j, so the reads of memory run ahead in order. It
            // gave about 15% more bandwidth on one core of an i7-6700K.
            const nxt: [*]const u8 = @ptrCast(w + (c + 2 * vl) * m);
            var pf: usize = 0;
            while (j + vl <= m) : (j += vl) {
                if (c + 4 * vl <= c1) {
                    inline for (0..2 * vl * vl * @sizeOf(T) / 64) |l| @prefetch(nxt + pf + l * 64, .{ .locality = 3 });
                    pf += 2 * vl * vl * @sizeOf(T);
                }
                const xv: V = px[j..][0..vl].*;
                var p0: [vl]V = undefined;
                var p1: [vl]V = undefined;
                inline for (0..vl) |q| {
                    const r0: V = w[(c + q) * m + j ..][0..vl].*;
                    const r1: V = w[(c + vl + q) * m + j ..][0..vl].*;
                    p0[q] = if (int) xv *% r0 else xv * r0;
                    p1[q] = if (int) xv *% r1 else xv * r1;
                }
                const t0 = transposeV(T, vl, p0);
                const t1 = transposeV(T, vl, p1);
                inline for (0..vl) |p| {
                    if (int) {
                        s0 +%= t0[p];
                        s1 +%= t1[p];
                    } else {
                        s0 += t0[p];
                        s1 += t1[p];
                    }
                }
            }
            inline for (0..vl) |q| {
                po[c + q] = linearTail(T, px, w + (c + q) * m, j, m, s0[q]);
                po[c + vl + q] = linearTail(T, px, w + (c + vl + q) * m, j, m, s1[q]);
            }
        }
        while (c < c1) : (c += 1) po[c] = linearTail(T, px, w + c * m, 0, m, 0);
    }
}

/// The sum s plus x[j] * r[j] for j in j0..m, in order.
inline fn linearTail(comptime T: type, x: [*]const T, r: [*]const T, j0: usize, m: usize, s0: T) T {
    var s = s0;
    for (j0..m) |j| s = bin(T, .add, s, bin(T, .mul, x[j], r[j]));
    return s;
}

/// The transpose of a square block of vl vectors of vl lanes: lane q of
/// result p is lane p of input q.
inline fn transposeV(comptime T: type, comptime vl: usize, r: [vl]@Vector(vl, T)) [vl]@Vector(vl, T) {
    const V = @Vector(vl, T);
    if (vl == 4) {
        const a = @shuffle(T, r[0], r[1], [4]i32{ 0, -1, 2, -3 });
        const b = @shuffle(T, r[0], r[1], [4]i32{ 1, -2, 3, -4 });
        const c = @shuffle(T, r[2], r[3], [4]i32{ 0, -1, 2, -3 });
        const d = @shuffle(T, r[2], r[3], [4]i32{ 1, -2, 3, -4 });
        return .{
            @shuffle(T, a, c, [4]i32{ 0, 1, -1, -2 }),
            @shuffle(T, b, d, [4]i32{ 0, 1, -1, -2 }),
            @shuffle(T, a, c, [4]i32{ 2, 3, -3, -4 }),
            @shuffle(T, b, d, [4]i32{ 2, 3, -3, -4 }),
        };
    }
    var t: [8]V = undefined;
    inline for (0..4) |h| {
        t[2 * h] = @shuffle(T, r[2 * h], r[2 * h + 1], [8]i32{ 0, -1, 1, -2, 4, -5, 5, -6 });
        t[2 * h + 1] = @shuffle(T, r[2 * h], r[2 * h + 1], [8]i32{ 2, -3, 3, -4, 6, -7, 7, -8 });
    }
    var u: [8]V = undefined;
    inline for (0..2) |h| {
        inline for (0..2) |e| {
            const a = t[4 * h + e];
            const b = t[4 * h + 2 + e];
            u[4 * h + 2 * e] = @shuffle(T, a, b, [8]i32{ 0, 1, -1, -2, 4, 5, -5, -6 });
            u[4 * h + 2 * e + 1] = @shuffle(T, a, b, [8]i32{ 2, 3, -3, -4, 6, 7, -7, -8 });
        }
    }
    var o: [8]V = undefined;
    inline for (0..4) |p| {
        o[p] = @shuffle(T, u[p], u[4 + p], [8]i32{ 0, 1, 2, 3, -1, -2, -3, -4 });
        o[4 + p] = @shuffle(T, u[p], u[4 + p], [8]i32{ 4, 5, 6, 7, -5, -6, -7, -8 });
    }
    return o;
}

/// The indices 0..n-1 in the order of the elements of `a`: a stable
/// sort, rising or falling. A NaN goes last. `tmp` has the length of
/// `out`.
pub fn argsort(comptime T: type, a: [*]const T, out: []i32, tmp: []i32, down: bool) void {
    for (out, 0..) |*o, i| o.* = @intCast(i);
    const Ctx = struct {
        a: [*]const T,
        down: bool,
        fn less(c: @This(), x: i32, y: i32) bool {
            const u = c.a[@intCast(x)];
            const v = c.a[@intCast(y)];
            if (comptime !isInt(T)) {
                if (v != v) return u == u;
                if (u != u) return false;
            }
            return if (c.down) u > v else u < v;
        }
    };
    const c = Ctx{ .a = a, .down = down };
    // A bottom-up merge sort: stable, so it gives the order of
    // `std.sort.block` with much less code. Runs of 16 are sorted by
    // insertion first.
    const n = out.len;
    const run = 16;
    var s0: usize = 0;
    while (s0 < n) : (s0 += run) {
        const e = @min(s0 + run, n);
        var i = s0 + 1;
        while (i < e) : (i += 1) {
            const x = out[i];
            var j = i;
            while (j > s0 and c.less(x, out[j - 1])) : (j -= 1) out[j] = out[j - 1];
            out[j] = x;
        }
    }
    var src = out;
    var dst = tmp;
    var w: usize = run;
    while (w < n) : (w *= 2) {
        var lo: usize = 0;
        while (lo < n) : (lo += 2 * w) {
            const mid = @min(lo + w, n);
            const hi = @min(lo + 2 * w, n);
            var p = lo;
            var q = mid;
            var o = lo;
            while (p < mid and q < hi) : (o += 1) {
                if (c.less(src[q], src[p])) {
                    dst[o] = src[q];
                    q += 1;
                } else {
                    dst[o] = src[p];
                    p += 1;
                }
            }
            while (p < mid) : (p += 1) {
                dst[o] = src[p];
                o += 1;
            }
            while (q < hi) : (q += 1) {
                dst[o] = src[q];
                o += 1;
            }
        }
        const t = src;
        src = dst;
        dst = t;
    }
    if (src.ptr != out.ptr) @memcpy(out, src);
}

/// The running sum of each row of `n` elements. The f32 sum adds in f64.
pub fn cumsum(comptime T: type, a: [*]const T, out: [*]T, rows: usize, n: usize) void {
    const int = comptime isInt(T);
    const Acc = if (int) i32 else f64;
    for (0..rows) |r| {
        var s: Acc = 0;
        for (0..n) |j| {
            const v = a[r * n + j];
            if (int) s +%= v else s += v;
            out[r * n + j] = if (int) s else @floatCast(s);
        }
    }
}

pub fn countNonzero(comptime T: type, a: [*]const T, n: usize) usize {
    var c: usize = 0;
    for (0..n) |j| c += @intFromBool(a[j] != 0);
    return c;
}

pub fn nonzero(comptime T: type, a: [*]const T, n: usize, out: []i32) void {
    var c: usize = 0;
    for (0..n) |j| {
        if (a[j] != 0) {
            out[c] = @intCast(j);
            c += 1;
        }
    }
}

/// The first index with a[i] > x, or n. The compare is in f64, which
/// holds each element of the three dtypes exactly.
pub fn firstAbove(comptime T: type, a: [*]const T, n: usize, x: f64) usize {
    for (0..n) |j| {
        const v: f64 = if (comptime isInt(T)) @floatFromInt(a[j]) else a[j];
        if (v > x) return j;
    }
    return n;
}

pub fn transpose(comptime T: type, a: [*]const T, out: [*]T, rows: usize, cols: usize) void {
    for (0..rows) |r| {
        for (0..cols) |c| out[c * rows + r] = a[r * cols + c];
    }
}

/// The mean of an i32 sum of `n` elements, toward zero. The count can be
/// above 2**31, so the division is in i64, and the quotient fits in i32.
pub fn meanInt(s: i32, n: usize) i32 {
    return @intCast(@divTrunc(@as(i64, s), @as(i64, @intCast(n))));
}

/// The gradient of layernorm with respect to X (`layernormgrad`): the
/// steps of the rule of the tape, each op in T and each mean in f64 in
/// order, for each row of n: mu, c = x - mu, v = mean(c c), rs =
/// 1 / sqrt(v + eps), xh = c rs, gh = g w, m1 = mean(gh), m2 = mean(gh
/// xh), and dx = rs ((gh - m1) - xh m2). It also gives xh.
pub fn layernormGrad(comptime T: type, x: [*]const T, w: [*]const T, g: [*]const T, dx: [*]T, xh: [*]T, rows: usize, n: usize, eps: f64) void {
    const nf: f64 = @floatFromInt(n);
    const e: T = @floatCast(eps);
    for (0..rows) |r| {
        const xr = x + r * n;
        const gr = g + r * n;
        const dr = dx + r * n;
        const hr = xh + r * n;
        var s: f64 = 0;
        for (0..n) |j| s += xr[j];
        const mu: T = @floatCast(s / nf);
        s = 0;
        for (0..n) |j| {
            const c = xr[j] - mu;
            s += c * c;
        }
        const v: T = @floatCast(s / nf);
        const rs: T = 1 / @sqrt(v + e);
        var s1: f64 = 0;
        var s2: f64 = 0;
        for (0..n) |j| {
            const h = (xr[j] - mu) * rs;
            hr[j] = h;
            const gh = gr[j] * w[j];
            s1 += gh;
            s2 += gh * h;
        }
        const m1: T = @floatCast(s1 / nf);
        const m2: T = @floatCast(s2 / nf);
        for (0..n) |j| {
            const gh = gr[j] * w[j];
            dr[j] = rs * ((gh - m1) - hr[j] * m2);
        }
    }
}

pub fn reduce(comptime T: type, op: RedOp, a: [*]const T, out: [*]T, outer: usize, n: usize, inner: usize) void {
    const int = comptime isInt(T);
    const Acc = if (int) i32 else f64;
    if ((op == .sum or op == .mean) and inner > 1) return sumInner(T, op == .mean, a, out, outer, n, inner);
    for (0..outer) |o| {
        for (0..inner) |i| {
            const base = o * n * inner + i;
            const dst = o * inner + i;
            switch (op) {
                .sum, .mean => {
                    var s: Acc = 0;
                    for (0..n) |j| {
                        const v = a[base + j * inner];
                        if (int) s +%= v else s += v;
                    }
                    if (op == .mean and n != 0) {
                        if (int) s = meanInt(s, n) else s /= @floatFromInt(n);
                    }
                    out[dst] = if (int) s else @floatCast(s);
                },
                .prod => {
                    var s: T = 1;
                    for (0..n) |j| s = bin(T, .mul, s, a[base + j * inner]);
                    out[dst] = s;
                },
                .max, .min, .argmax => {
                    var best = a[base];
                    var at: usize = 0;
                    for (1..n) |j| {
                        const v = a[base + j * inner];
                        if (if (op == .min) v < best else v > best) {
                            best = v;
                            at = j;
                        }
                    }
                    if (op == .argmax) {
                        const oi: [*]i32 = @ptrCast(@alignCast(out));
                        // The caller checks that the axis has at most
                        // 2**31 elements.
                        oi[dst] = std.math.cast(i32, at) orelse std.math.maxInt(i32);
                    } else out[dst] = best;
                },
            }
        }
    }
}

/// The sum (or the mean) over the middle axis of (outer, n, inner) for
/// inner > 1. The loop runs along the rows of the middle axis, so it reads
/// the memory in order, with one accumulator for each of up to 256
/// elements of the inner axis. Each output adds its elements from j = 0
/// up, as in `reduce`, so the bits are the same.
fn sumInner(comptime T: type, mean: bool, a: [*]const T, out: [*]T, outer: usize, n: usize, inner: usize) void {
    const int = comptime isInt(T);
    const Acc = if (int) i32 else f64;
    const w = 256;
    var acc: [w]Acc = undefined;
    for (0..outer) |o| {
        var c0: usize = 0;
        while (c0 < inner) : (c0 += w) {
            const cw = @min(w, inner - c0);
            @memset(acc[0..cw], 0);
            for (0..n) |j| {
                const row = a + o * n * inner + j * inner + c0;
                for (acc[0..cw], 0..) |*s, l| {
                    if (int) s.* +%= row[l] else s.* += row[l];
                }
            }
            for (acc[0..cw], 0..) |s0, l| {
                var s = s0;
                if (mean and n != 0) {
                    if (int) s = meanInt(s, n) else s /= @floatFromInt(n);
                }
                out[o * inner + c0 + l] = if (int) s else @floatCast(s);
            }
        }
    }
}

/// The log of the softmax along the rows, or the softmax with `plain`.
pub fn logsoftmax(comptime T: type, a: [*]const T, out: [*]T, rows: usize, cols: usize, plain: bool) void {
    for (0..rows) |r| {
        const x = a + r * cols;
        const y = out + r * cols;
        var m = x[0];
        for (1..cols) |c| {
            if (x[c] > m) m = x[c];
        }
        var s: T = 0;
        var c0: usize = 0;
        if (T == f32 and vexp) {
            const V = @Vector(8, f32);
            const mv: V = @splat(m);
            while (c0 + 8 <= cols) : (c0 += 8) {
                const d = @as(V, x[c0..][0..8].*) - mv;
                const e: [8]f32 = if (expF32x8(d)) |v| v else blk: {
                    var t: [8]f32 = undefined;
                    inline for (0..8) |l| t[l] = @exp(d[l]);
                    break :blk t;
                };
                y[c0..][0..8].* = e;
                inline for (0..8) |l| s += e[l];
            }
        }
        for (c0..cols) |c| {
            const e = @exp(x[c] - m);
            y[c] = e;
            s += e;
        }
        if (plain) {
            for (0..cols) |c| y[c] /= s;
        } else {
            const ls = @log(s);
            for (0..cols) |c| y[c] = x[c] - m - ls;
        }
    }
}

/// True when `@exp` of f32 is the code of compiler-rt (`exp_f32`, a port
/// of the expf of musl), so `expF32x8` gives its bits. A build that links
/// libc calls the libm of the host, and then the kernels call `@exp`.
const vexp = !@import("builtin").link_libc;

/// `exp_f32` of compiler-rt on 8 lanes, with the same operations in f32
/// in the same order, so each lane has the bits of the scalar function.
/// The branches of the scalar code are selects of lanes. Gives null when
/// a lane needs a path that the vector code does not have: |x| at or
/// above 87.33 (an overflow, an underflow, an infinity, or a NaN), or a
/// result that can be below the least normal f32.
fn expF32x8(x: @Vector(8, f32)) ?@Vector(8, f32) {
    const V = @Vector(8, f32);
    const U = @Vector(8, u32);
    const I = @Vector(8, i32);
    const ln2hi: V = @splat(6.9314575195e-1);
    const ln2lo: V = @splat(1.4286067653e-6);
    const invln2: V = @splat(1.4426950216e+0);
    const P1: V = @splat(1.6666625440e-1);
    const P2: V = @splat(-2.7667332906e-3);
    const bits: U = @bitCast(x);
    const hx = bits & @as(U, @splat(0x7FFFFFFF));
    if (@reduce(.Or, hx >= @as(U, @splat(0x42AEAC50)))) return null;
    const neg = (bits >> @splat(31)) == @as(U, @splat(1));
    const half = @select(f32, neg, @as(V, @splat(-0.5)), @as(V, @splat(0.5)));
    const kbig: I = @intFromFloat(invln2 * x + half);
    const kmid = @select(i32, neg, @as(I, @splat(-1)), @as(I, @splat(1)));
    const big = hx > @as(U, @splat(0x3F851592));
    const mid = hx > @as(U, @splat(0x3EB17218));
    const k = @select(i32, big, kbig, @select(i32, mid, kmid, @as(I, @splat(0))));
    if (@reduce(.Or, k < @as(I, @splat(-125)))) return null;
    const fk: V = @floatFromInt(k);
    const hi = x - fk * ln2hi;
    const lo = fk * ln2lo;
    const xr = hi - lo;
    const xx = xr * xr;
    const one: V = @splat(1);
    const two: V = @splat(2);
    const c = xr - xx * (P1 + xx * P2);
    const y = one + (xr * c / (two - c) - lo + hi);
    const scale: V = @bitCast((k + @as(I, @splat(127))) << @splat(23));
    const tiny = hx <= @as(U, @splat(0x39000000));
    return @select(f32, tiny, one + x, y * scale);
}

test "the vector exp has the bits of @exp" {
    if (!vexp) return;
    var prng = std.Random.DefaultPrng.init(3);
    const r = prng.random();
    var i: usize = 0;
    var n_vec: usize = 0;
    while (i < 400000) : (i += 1) {
        var v: @Vector(8, f32) = undefined;
        inline for (0..8) |l| {
            v[l] = switch (i % 4) {
                0 => (r.float(f32) - 0.5) * 200,
                1 => (r.float(f32) - 0.5) * 4,
                2 => @bitCast(r.int(u32)),
                else => -r.float(f32) * 90,
            };
        }
        const got = expF32x8(v) orelse continue;
        n_vec += 1;
        inline for (0..8) |l| {
            try std.testing.expectEqual(@as(u32, @bitCast(@exp(v[l]))), @as(u32, @bitCast(got[l])));
        }
    }
    try std.testing.expect(n_vec > 100000);
    // Each f32 from -87 to 87 in steps of 2**-10, and the edges of the paths.
    var x: f32 = -87.0;
    while (x < 87.0) : (x += 1.0 / 1024.0) {
        var v: @Vector(8, f32) = undefined;
        inline for (0..8) |l| v[l] = x + @as(f32, @floatFromInt(l)) * (1.0 / 8192.0);
        const got = expF32x8(v) orelse continue;
        inline for (0..8) |l| try std.testing.expectEqual(@as(u32, @bitCast(@exp(v[l]))), @as(u32, @bitCast(got[l])));
    }
    for ([_]u32{ 0x3EB17218, 0x3EB17219, 0x3F851592, 0x3F851593, 0x39000000, 0x39000001, 0, 0x80000000, 0x42AEAC4F }) |b| {
        inline for (.{ 0, 0x80000000 }) |sg| {
            const v: @Vector(8, f32) = @splat(@bitCast(b | sg));
            if (expF32x8(v)) |got| try std.testing.expectEqual(@as(u32, @bitCast(@exp(v[0]))), @as(u32, @bitCast(got[0])));
        }
    }
}

/// The attention of one query row of each head over a cache: q (H by
/// hs), k and v (n by hk by hs), out (H by hs). Head h reads the cache
/// head h / (H / hk). The steps have the bits of these tensor commands:
/// - the score s[h, t] = (the sum over d of q[h, d] * k[t, h, d]) * scale,
///   with each product in T, the sum from d = 0 up in an f64 accumulator
///   that rounds to T (as `sum`), and the multiply by scale in T;
/// - the softmax of each row s[h, 0..n] (`logsoftmax` with `plain`);
/// - out[h, d] = the sum over t of s[h, t] * v[t, h, d], each product in
///   T, the sum from t = 0 up in an f64 accumulator that rounds to T.
/// `sc` has room for H * n scores and `acc` for hs sums.
pub fn attention(comptime T: type, q: [*]const T, kc: [*]const T, vc: [*]const T, out: [*]T, sc: [*]T, acc: [*]f64, heads: usize, hk: usize, n: usize, hs: usize, scale: T) void {
    const rep = heads / hk;
    const row = hk * hs;
    for (0..heads) |h| {
        const qh = q + h * hs;
        const off = (h / rep) * hs;
        const sh = sc + h * n;
        var t0: usize = 0;
        if (T == f32) {
            // 8 positions at once: the products of 8 rows of k and a
            // vector of q, transposed in registers, so lane l adds the
            // products of position t0 + l from d = 0 up, in f64.
            const V = @Vector(8, f32);
            const D = @Vector(4, f64);
            while (t0 + 8 <= n) : (t0 += 8) {
                var lo: D = @splat(0);
                var hi: D = @splat(0);
                var d: usize = 0;
                while (d + 8 <= hs) : (d += 8) {
                    const qv: V = qh[d..][0..8].*;
                    var p: [8]V = undefined;
                    inline for (0..8) |l| p[l] = @as(V, (kc + (t0 + l) * row + off + d)[0..8].*) * qv;
                    const tp = transposeV(f32, 8, p);
                    inline for (0..8) |e| {
                        lo += @as(D, @floatCast(@shuffle(f32, tp[e], undefined, [4]i32{ 0, 1, 2, 3 })));
                        hi += @as(D, @floatCast(@shuffle(f32, tp[e], undefined, [4]i32{ 4, 5, 6, 7 })));
                    }
                }
                inline for (0..8) |l| {
                    var s: f64 = if (l < 4) lo[l] else hi[l - 4];
                    const kt = kc + (t0 + l) * row + off;
                    for (d..hs) |dd| s += bin(T, .mul, kt[dd], qh[dd]);
                    sh[t0 + l] = bin(T, .mul, @as(T, @floatCast(s)), scale);
                }
            }
        }
        for (t0..n) |t| {
            const kt = kc + t * row + off;
            var s: f64 = 0;
            for (0..hs) |d| s += bin(T, .mul, kt[d], qh[d]);
            sh[t] = bin(T, .mul, @as(T, @floatCast(s)), scale);
        }
    }
    logsoftmax(T, sc, sc, heads, n, true);
    for (0..heads) |h| {
        const off = (h / rep) * hs;
        const sh = sc + h * n;
        @memset(acc[0..hs], 0);
        for (0..n) |t| {
            const vt = vc + t * row + off;
            const w = sh[t];
            var d: usize = 0;
            if (T == f32) {
                const V = @Vector(8, f32);
                const D = @Vector(4, f64);
                const wv: V = @splat(w);
                while (d + 8 <= hs) : (d += 8) {
                    const pr = wv * @as(V, vt[d..][0..8].*);
                    acc[d..][0..4].* = @as(D, acc[d..][0..4].*) + @as(D, @floatCast(@shuffle(f32, pr, undefined, [4]i32{ 0, 1, 2, 3 })));
                    acc[d + 4 ..][0..4].* = @as(D, acc[d + 4 ..][0..4].*) + @as(D, @floatCast(@shuffle(f32, pr, undefined, [4]i32{ 4, 5, 6, 7 })));
                }
            }
            for (d..hs) |dd| acc[dd] += bin(T, .mul, w, vt[dd]);
        }
        for (0..hs) |d| out[h * hs + d] = @floatCast(acc[d]);
    }
}

/// Each row of d elements of x times r, then times w. r is 1 / sqrt(m +
/// eps) in f64, with m the mean of the squares of the row: each square
/// in T, the sum in f64 from the first element, the mean rounded to T,
/// and r rounded to T (the steps of `square`, `mean`, `item`, `expr`,
/// and `mul`).
pub fn rmsnorm(comptime T: type, x: [*]const T, w: [*]const T, out: [*]T, rows: usize, d: usize, eps: f64) void {
    for (0..rows) |r| {
        const xr = x + r * d;
        var s: f64 = 0;
        for (0..d) |j| s += bin(T, .mul, xr[j], xr[j]);
        const m: T = @floatCast(s / @as(f64, @floatFromInt(d)));
        const f: T = @floatCast(1.0 / @sqrt(@as(f64, m) + eps));
        for (0..d) |j| out[r * d + j] = bin(T, .mul, bin(T, .mul, xr[j], f), w[j]);
    }
}

/// The layer norm of each row of `d` elements: mu is the mean of the row
/// (the sum in f64 from the first element, rounded to T), each c = x - mu
/// in T, v is the mean of the squares of c (each square in T, the sum in
/// f64, rounded to T), f = 1 / sqrt(v + eps) in f64 rounded to T, and
/// out = c * f * w + b, one operation at a time in T.
pub fn layernorm(comptime T: type, x: [*]const T, w: [*]const T, b: [*]const T, out: [*]T, rows: usize, d: usize, eps: f64) void {
    const dn: f64 = @floatFromInt(d);
    for (0..rows) |r| {
        const xr = x + r * d;
        const o = out + r * d;
        var s: f64 = 0;
        for (0..d) |j| s += xr[j];
        const mu: T = @floatCast(s / dn);
        var q: f64 = 0;
        for (0..d) |j| {
            const c = bin(T, .sub, xr[j], mu);
            o[j] = c;
            q += bin(T, .mul, c, c);
        }
        const v: T = @floatCast(q / dn);
        const f: T = @floatCast(1.0 / @sqrt(@as(f64, v) + eps));
        for (0..d) |j| o[j] = bin(T, .add, bin(T, .mul, bin(T, .mul, o[j], f), w[j]), b[j]);
    }
}

/// Each row of `d` elements over its L2 norm: s is the sum of the squares
/// (each square in T, the sum in f64 from the first element, rounded to
/// T), f = 1 / max(sqrt(s), eps) in f64 rounded to T, and out = x * f in
/// T: the steps of `square`, `sum`, `item`, `expr`, and `mul`.
pub fn l2norm(comptime T: type, x: [*]const T, out: [*]T, rows: usize, d: usize, eps: f64) void {
    for (0..rows) |r| {
        const xr = x + r * d;
        var s: f64 = 0;
        for (0..d) |j| s += bin(T, .mul, xr[j], xr[j]);
        const st: T = @floatCast(s);
        const f: T = @floatCast(1.0 / @max(@sqrt(@as(f64, st)), eps));
        for (0..d) |j| out[r * d + j] = bin(T, .mul, xr[j], f);
    }
}

/// The first `out.len` indices of `argsort` of `a` (n elements): the
/// order of `argsort`, rising or falling, stable, with a NaN last. It
/// keeps a sorted list of the best indices and puts each new index after
/// the indices that are not after it (a binary search), so equal elements
/// keep the order of their indices.
pub fn topk(comptime T: type, a: [*]const T, n: usize, out: []i32, down: bool) void {
    const kk = out.len;
    if (kk == 0) return;
    const Ctx = struct {
        a: [*]const T,
        down: bool,
        fn before(c: @This(), x: usize, y: i32) bool {
            const u = c.a[x];
            const v = c.a[@intCast(y)];
            if (comptime !isInt(T)) {
                if (v != v) return u == u;
                if (u != u) return false;
            }
            return if (c.down) u > v else u < v;
        }
    };
    const c = Ctx{ .a = a, .down = down };
    var cnt: usize = 0;
    for (0..n) |i| {
        if (cnt == kk and !c.before(i, out[kk - 1])) continue;
        var lo: usize = 0;
        var hi: usize = cnt;
        while (lo < hi) {
            const mid = (lo + hi) / 2;
            if (c.before(i, out[mid])) hi = mid else lo = mid + 1;
        }
        const end = @min(cnt, kk - 1);
        var j = end;
        while (j > lo) : (j -= 1) out[j] = out[j - 1];
        out[lo] = @intCast(i);
        if (cnt < kk) cnt += 1;
    }
}

/// out[i] = q[i] * scale[row], for signed bytes `q` in rows of `d`
/// elements. The product is exact in f64 and rounds once to T, so it has
/// the bits of the product of the two as numbers of T.
pub fn dequant(comptime T: type, q: [*]const u8, scale: [*]const f64, out: [*]T, rows: usize, d: usize) void {
    for (0..rows) |r| {
        const sc = scale[r];
        for (0..d) |j| {
            const v: i8 = @bitCast(q[r * d + j]);
            out[r * d + j] = @floatCast(@as(f64, @floatFromInt(v)) * sc);
        }
    }
}

/// out = x * c + swap(x) * s, with swap(x) the pair swap of each 2i and
/// 2i + 1.
pub fn rope(comptime T: type, x: [*]const T, c: [*]const T, s: [*]const T, out: [*]T, n: usize) void {
    var i: usize = 0;
    while (i + 1 < n) : (i += 2) {
        out[i] = bin(T, .add, bin(T, .mul, x[i], c[i]), bin(T, .mul, x[i + 1], s[i]));
        out[i + 1] = bin(T, .add, bin(T, .mul, x[i + 1], c[i + 1]), bin(T, .mul, x[i], s[i + 1]));
    }
}

/// out[r] = a[r, idx[r]]. Gives false for an index out of range.
pub fn pick(comptime T: type, a: [*]const T, idx: [*]const i32, out: [*]T, rows: usize, cols: usize) bool {
    for (0..rows) |r| {
        const c = idx[r];
        if (c < 0 or @as(usize, @intCast(c)) >= cols) return false;
        out[r] = a[r * cols + @as(usize, @intCast(c))];
    }
    return true;
}

/// out is zero, and out[r, idx[r]] = g[r]. It is the adjoint of `pick`.
pub fn unpick(comptime T: type, g: [*]const T, idx: [*]const i32, out: [*]T, rows: usize, cols: usize) bool {
    for (0..rows * cols) |i| out[i] = 0;
    for (0..rows) |r| {
        const c = idx[r];
        if (c < 0 or @as(usize, @intCast(c)) >= cols) return false;
        out[r * cols + @as(usize, @intCast(c))] = g[r];
    }
    return true;
}

/// Copies the rows idx[0..] of `a`. A row has `rowbytes` bytes.
pub fn gather(a: [*]const u8, idx: [*]const i32, out: [*]u8, nidx: usize, rowbytes: usize, nrows: usize) bool {
    for (0..nidx) |i| {
        const r = idx[i];
        if (r < 0 or @as(usize, @intCast(r)) >= nrows) return false;
        const src = a + @as(usize, @intCast(r)) * rowbytes;
        @memcpy(out[i * rowbytes ..][0..rowbytes], src[0..rowbytes]);
    }
    return true;
}

/// Copies the box (start, count) of `a`. The caller checks the bounds.
pub fn slice(a: [*]const u8, out: [*]u8, rank: usize, shape: [*]const u32, start: [*]const u32, count: [*]const u32, elsize: usize) void {
    if (rank == 0) {
        @memcpy(out[0..elsize], a[0..elsize]);
        return;
    }
    var st: [8]usize = undefined;
    var acc: usize = elsize;
    var total: usize = 1;
    var i = rank;
    while (i > 0) {
        i -= 1;
        st[i] = acc;
        acc *= shape[i];
        total *= count[i];
    }
    if (total == 0) return;
    const last = rank - 1;
    const run = count[last] * elsize;
    var idx: [8]usize = @splat(0);
    var o: usize = 0;
    for (0..total / count[last]) |_| {
        var off: usize = start[last] * elsize;
        for (0..last) |d| off += (start[d] + idx[d]) * st[d];
        @memcpy(out[o..][0..run], a[off..][0..run]);
        o += run;
        var d = last;
        while (d > 0) {
            d -= 1;
            idx[d] += 1;
            if (idx[d] < count[d]) break;
            idx[d] = 0;
        }
    }
}

fn toInt(x: f64) i32 {
    if (x != x) return 0;
    if (x >= 2147483647.0) return 2147483647;
    if (x <= -2147483648.0) return -2147483648;
    return @intFromFloat(x);
}

pub fn cast(comptime F: type, comptime T: type, a: [*]const F, out: [*]T, n: usize) void {
    for (0..n) |j| {
        const v = a[j];
        out[j] = if (comptime isInt(T))
            (if (comptime isInt(F)) v else toInt(v))
        else if (comptime isInt(F)) @floatFromInt(v) else @floatCast(v);
    }
}

pub fn fill(comptime T: type, out: [*]T, n: usize, v: f64) void {
    const x: T = if (comptime isInt(T)) toInt(v) else @floatCast(v);
    for (0..n) |j| out[j] = x;
}

pub const Rng = struct {
    s: u64,
    pub fn next(r: *Rng) u64 {
        r.s +%= 0x9E3779B97F4A7C15;
        var z = r.s;
        z = (z ^ (z >> 30)) *% 0xBF58476D1CE4E5B9;
        z = (z ^ (z >> 27)) *% 0x94D049BB133111EB;
        return z ^ (z >> 31);
    }
    /// A value in [0, 1) with 53 random bits.
    pub fn unit(r: *Rng) f64 {
        return @as(f64, @floatFromInt(r.next() >> 11)) * (1.0 / 9007199254740992.0);
    }
    /// A value in [0, n).
    pub fn below(r: *Rng, n: u64) u64 {
        return @intCast((@as(u128, r.next()) * n) >> 64);
    }
};

fn fromF64(comptime T: type, v: f64) T {
    return if (comptime isInt(T)) toInt(@floor(v)) else @floatCast(v);
}

pub fn uniform(comptime T: type, out: [*]T, n: usize, seed: u64, lo: f64, hi: f64) void {
    var r = Rng{ .s = seed };
    for (0..n) |j| out[j] = fromF64(T, lo + (hi - lo) * r.unit());
}

pub fn normal(comptime T: type, out: [*]T, n: usize, seed: u64, mean: f64, std_dev: f64) void {
    var r = Rng{ .s = seed };
    var j: usize = 0;
    while (j < n) {
        const u_1 = 1.0 - r.unit();
        const u_2 = r.unit();
        const rad = @sqrt(-2.0 * @log(u_1));
        const ang = 2.0 * math.pi * u_2;
        out[j] = fromF64(T, mean + std_dev * rad * @cos(ang));
        j += 1;
        if (j < n) {
            out[j] = fromF64(T, mean + std_dev * rad * @sin(ang));
            j += 1;
        }
    }
}

/// A random order of 0..n-1 (Fisher-Yates).
pub fn perm(out: [*]i32, n: usize, seed: u64) void {
    var r = Rng{ .s = seed };
    for (0..n) |j| out[j] = @intCast(j);
    var i = n;
    while (i > 1) {
        i -= 1;
        const j: usize = @intCast(r.below(i + 1));
        const t = out[i];
        out[i] = out[j];
        out[j] = t;
    }
}

pub fn onehot(comptime T: type, idx: [*]const i32, out: [*]T, n: usize, classes: usize) bool {
    for (0..n * classes) |i| out[i] = 0;
    for (0..n) |r| {
        const c = idx[r];
        if (c < 0 or @as(usize, @intCast(c)) >= classes) return false;
        out[r * classes + @as(usize, @intCast(c))] = 1;
    }
    return true;
}

/// out[i] = a[i] * scale, for unsigned bytes `a`.
pub fn fromU8(comptime T: type, a: [*]const u8, out: [*]T, n: usize, scale: f64) void {
    for (0..n) |j| out[j] = fromF64(T, @as(f64, @floatFromInt(a[j])) * scale);
}

/// out[i] = a * x[i] + b * y[i]: one pass for an optimizer update. The
/// result has the bits of the two multiplies and the add as single
/// operations.
pub fn axpby(comptime T: type, x: [*]const T, y: [*]const T, out: [*]T, n: usize, a: f64, b: f64) void {
    const ta = fromF64(T, a);
    const tb = fromF64(T, b);
    for (0..n) |j| out[j] = bin(T, .add, bin(T, .mul, ta, x[j]), bin(T, .mul, tb, y[j]));
}

/// The sum of `a` with 16 accumulators in a fixed order (see the top of
/// the file). An integer sum wraps, as in `reduce`, and has the same
/// result as the sum in order.
pub fn sumFast(comptime T: type, a: [*]const T, n: usize) T {
    if (comptime isInt(T)) {
        var s: i32 = 0;
        for (0..n) |j| s +%= a[j];
        return s;
    }
    const V = @Vector(8, f64);
    var s0: V = @splat(0);
    var s1: V = @splat(0);
    var j: usize = 0;
    while (j + 16 <= n) : (j += 16) {
        var x0: V = undefined;
        var x1: V = undefined;
        inline for (0..8) |l| {
            x0[l] = a[j + l];
            x1[l] = a[j + 8 + l];
        }
        s0 += x0;
        s1 += x1;
    }
    var tail: f64 = 0;
    while (j < n) : (j += 1) tail += a[j];
    const s = s0 + s1;
    const q = @as(@Vector(4, f64), @shuffle(f64, s, undefined, [4]i32{ 0, 1, 2, 3 })) + @as(@Vector(4, f64), @shuffle(f64, s, undefined, [4]i32{ 4, 5, 6, 7 }));
    const r = (q[0] + q[2]) + (q[1] + q[3]);
    return @floatCast(r + tail);
}

test "the fast sum is exact on integers in f64" {
    var x: [1000]f64 = undefined;
    for (&x, 0..) |*v, i| v.* = @floatFromInt(i % 7);
    var seq: f64 = 0;
    for (x) |v| seq += v;
    try std.testing.expectEqual(seq, sumFast(f64, &x, x.len));
}

test "exp and sigmoid of f32 give the bits of the scalar code" {
    var prng = std.Random.DefaultPrng.init(5);
    const r = prng.random();
    var x: [4099]f32 = undefined;
    for (&x, 0..) |*v, i| v.* = if (i % 97 == 0) @bitCast(r.int(u32)) else (r.float(f32) - 0.5) * 60;
    var y: [x.len]f32 = undefined;
    inline for (.{ UnOp.exp, UnOp.sigmoid }) |op| {
        _ = unop(f32, op, &x, &y, x.len);
        for (x, y) |a, b| {
            const want = un(f32, op, a);
            if (want != want) try std.testing.expect(b != b) else try std.testing.expectEqual(@as(u32, @bitCast(want)), @as(u32, @bitCast(b)));
        }
    }
}
