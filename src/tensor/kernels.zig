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
//! - `reduce` works on the view (outer, n, inner): it reduces the middle
//!   axis. A sum of f32 values uses an f64 accumulator, from the first
//!   element to the last.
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

pub fn binop(comptime T: type, op: BinOp, a: [*]const T, b: [*]const T, out: [*]T, rank: usize, ash: [*]const u32, bsh: [*]const u32, osh: [*]const u32) void {
    switch (op) {
        inline else => |o| binopImpl(T, o, a, b, out, rank, ash, bsh, osh),
    }
}

fn binopImpl(comptime T: type, comptime op: BinOp, a: [*]const T, b: [*]const T, out: [*]T, rank: usize, ash: [*]const u32, bsh: [*]const u32, osh: [*]const u32) void {
    if (rank == 0) {
        out[0] = bin(T, op, a[0], b[0]);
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
            for (0..n) |j| po[j] = bin(T, op, pa[j], pb[j]);
        } else if (ia == 1) {
            const y = pb[0];
            for (0..n) |j| po[j] = bin(T, op, pa[j], y);
        } else if (ib == 1) {
            const x = pa[0];
            for (0..n) |j| po[j] = bin(T, op, x, pb[j]);
        } else {
            const v = bin(T, op, pa[0], pb[0]);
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
            for (0..n) |j| out[j] = un(T, o, a[j]);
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

pub fn reduce(comptime T: type, op: RedOp, a: [*]const T, out: [*]T, outer: usize, n: usize, inner: usize) void {
    const int = comptime isInt(T);
    const Acc = if (int) i32 else f64;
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
        for (0..cols) |c| {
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
