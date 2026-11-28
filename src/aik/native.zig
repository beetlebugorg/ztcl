//! The checked entry points of the kernels for the native command
//! `ztcl::aik`.
//!
//! Each function has the argument order of its export in `wasm.zig`. An
//! address there is a `Blk` here: a block of the arena with its length. A
//! function checks that each block has room for the sizes that the caller
//! gave, and gives the code 4 when a block is too small. So a wrong size
//! from a script cannot read or write outside the arena. `work` gets the
//! count of element operations, for the compute limit.
// SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const k = @import("kernels.zig");

pub const Blk = struct { ptr: [*]align(8) u8, len: usize };
pub threadlocal var work: usize = 0;

const types = .{ f32, f64, i32 };
const small: u32 = 4;

fn esize(dt: u32) ?usize {
    return switch (dt) {
        0, 2 => 4,
        1 => 8,
        else => null,
    };
}

fn mul(a: ?usize, b: ?usize) ?usize {
    return std.math.mul(usize, a orelse return null, b orelse return null) catch null;
}

fn P(comptime T: type, b: Blk) [*]T {
    return @ptrCast(@alignCast(b.ptr));
}

/// True when the block has `n` elements of `es` bytes.
fn has(b: Blk, n: ?usize, es: usize) bool {
    const bytes = mul(n, es) orelse return false;
    return b.len >= bytes;
}

fn shape(b: Blk, rank: usize) ?[]const u32 {
    if (rank > 8 or b.len < rank * 4) return null;
    return P(u32, b)[0..rank];
}

fn prod(s: []const u32) ?usize {
    var n: ?usize = 1;
    for (s) |d| n = mul(n, d);
    return n;
}

pub const fns = struct {
    pub fn binop(dt: u32, op: u32, a: Blk, b: Blk, out: Blk, rank: usize, ash: Blk, bsh: Blk, osh: Blk) u32 {
        const es = esize(dt) orelse return 1;
        if (op > @intFromEnum(k.BinOp.first)) return 1;
        const sa = shape(ash, rank) orelse return small;
        const sb = shape(bsh, rank) orelse return small;
        const so = shape(osh, rank) orelse return small;
        for (sa, sb, so) |x, y, z| {
            if ((x != 1 and x != z) or (y != 1 and y != z)) return 1;
        }
        if (!has(a, prod(sa), es) or !has(b, prod(sb), es) or !has(out, prod(so), es)) return small;
        work = prod(so).?;
        inline for (types, 0..) |T, i| {
            if (dt == i) k.binop(T, @enumFromInt(op), P(T, a), P(T, b), P(T, out), rank, sa.ptr, sb.ptr, so.ptr);
        }
        return 0;
    }

    pub fn sumto(dt: u32, a: Blk, out: Blk, rank: usize, ash: Blk, osh: Blk) u32 {
        const es = esize(dt) orelse return 1;
        const sa = shape(ash, rank) orelse return small;
        const so = shape(osh, rank) orelse return small;
        for (sa, so) |x, z| {
            if (z != 1 and z != x) return 1;
        }
        if (!has(a, prod(sa), es) or !has(out, prod(so), es)) return small;
        work = prod(sa).?;
        inline for (types, 0..) |T, i| {
            if (dt == i) k.sumto(T, P(T, a), P(T, out), rank, sa.ptr, so.ptr);
        }
        return 0;
    }

    pub fn unop(dt: u32, op: u32, a: Blk, out: Blk, n: usize) u32 {
        const es = esize(dt) orelse return 1;
        if (op > @intFromEnum(k.UnOp.recip)) return 1;
        if (!has(a, n, es) or !has(out, n, es)) return small;
        work = n;
        inline for (types, 0..) |T, i| {
            if (dt == i) return if (k.unop(T, @enumFromInt(op), P(T, a), P(T, out), n)) 0 else 2;
        }
        return 1;
    }

    pub fn matmul(dt: u32, a: Blk, b: Blk, out: Blk, n: usize, m: usize, kk: usize) u32 {
        const es = esize(dt) orelse return 1;
        if (!has(a, mul(n, m), es) or !has(b, mul(m, kk), es) or !has(out, mul(n, kk), es)) return small;
        work = mul(mul(n, m), kk) orelse return 1;
        inline for (types, 0..) |T, i| {
            if (dt == i) k.matmul(T, P(T, a), P(T, b), P(T, out), n, m, kk);
        }
        return 0;
    }

    pub fn transpose(dt: u32, a: Blk, out: Blk, rows: usize, cols: usize) u32 {
        const es = esize(dt) orelse return 1;
        if (!has(a, mul(rows, cols), es) or !has(out, mul(rows, cols), es)) return small;
        work = rows * cols;
        inline for (types, 0..) |T, i| {
            if (dt == i) k.transpose(T, P(T, a), P(T, out), rows, cols);
        }
        return 0;
    }

    pub fn reduce(dt: u32, op: u32, a: Blk, out: Blk, outer: usize, n: usize, inner: usize) u32 {
        const es = esize(dt) orelse return 1;
        if (op > @intFromEnum(k.RedOp.prod)) return 1;
        const rop: k.RedOp = @enumFromInt(op);
        if (n == 0 and (rop == .max or rop == .min or rop == .argmax)) return 1;
        const cells = mul(outer, inner);
        if (!has(a, mul(cells, n), es) or !has(out, cells, if (rop == .argmax) 4 else es)) return small;
        work = mul(cells, n).?;
        inline for (types, 0..) |T, i| {
            if (dt == i) k.reduce(T, rop, P(T, a), P(T, out), outer, n, inner);
        }
        return 0;
    }

    pub fn logsoftmax(dt: u32, a: Blk, out: Blk, rows: usize, cols: usize, plain: u32) u32 {
        const es = esize(dt) orelse return 1;
        if (dt == 2) return 2;
        if (cols == 0) return 1;
        if (!has(a, mul(rows, cols), es) or !has(out, mul(rows, cols), es)) return small;
        work = rows * cols;
        if (dt == 0) k.logsoftmax(f32, P(f32, a), P(f32, out), rows, cols, plain != 0) else k.logsoftmax(f64, P(f64, a), P(f64, out), rows, cols, plain != 0);
        return 0;
    }

    pub fn pick(dt: u32, a: Blk, idx: Blk, out: Blk, rows: usize, cols: usize) u32 {
        const es = esize(dt) orelse return 1;
        if (!has(a, mul(rows, cols), es) or !has(idx, rows, 4) or !has(out, rows, es)) return small;
        work = rows;
        inline for (types, 0..) |T, i| {
            if (dt == i) return if (k.pick(T, P(T, a), P(i32, idx), P(T, out), rows, cols)) 0 else 3;
        }
        return 1;
    }

    pub fn unpick(dt: u32, g: Blk, idx: Blk, out: Blk, rows: usize, cols: usize) u32 {
        const es = esize(dt) orelse return 1;
        if (!has(g, rows, es) or !has(idx, rows, 4) or !has(out, mul(rows, cols), es)) return small;
        work = rows * cols;
        inline for (types, 0..) |T, i| {
            if (dt == i) return if (k.unpick(T, P(T, g), P(i32, idx), P(T, out), rows, cols)) 0 else 3;
        }
        return 1;
    }

    pub fn slice(a: Blk, out: Blk, rank: usize, shp: Blk, start: Blk, count: Blk, elsize: usize) u32 {
        if (elsize == 0 or elsize > 8) return 1;
        const ss = shape(shp, rank) orelse return small;
        const st = shape(start, rank) orelse return small;
        const sc = shape(count, rank) orelse return small;
        for (ss, st, sc) |d, s, c| {
            if (@as(u64, s) + c > d) return 3;
        }
        if (!has(a, prod(ss), elsize) or !has(out, prod(sc), elsize)) return small;
        work = prod(sc).?;
        k.slice(a.ptr, out.ptr, rank, ss.ptr, st.ptr, sc.ptr, elsize);
        return 0;
    }

    pub fn cast(from: u32, to: u32, a: Blk, out: Blk, n: usize) u32 {
        const ef = esize(from) orelse return 1;
        const et = esize(to) orelse return 1;
        if (!has(a, n, ef) or !has(out, n, et)) return small;
        work = n;
        inline for (types, 0..) |F, i| {
            inline for (types, 0..) |T, j| {
                if (from == i and to == j) k.cast(F, T, P(F, a), P(T, out), n);
            }
        }
        return 0;
    }

    pub fn fill(dt: u32, out: Blk, n: usize, v: f64) u32 {
        const es = esize(dt) orelse return 1;
        if (!has(out, n, es)) return small;
        work = n;
        inline for (types, 0..) |T, i| {
            if (dt == i) k.fill(T, P(T, out), n, v);
        }
        return 0;
    }

    pub fn uniform(dt: u32, out: Blk, n: usize, seed: u64, lo: f64, hi: f64) u32 {
        const es = esize(dt) orelse return 1;
        if (!has(out, n, es)) return small;
        work = n;
        inline for (types, 0..) |T, i| {
            if (dt == i) k.uniform(T, P(T, out), n, seed, lo, hi);
        }
        return 0;
    }

    pub fn normal(dt: u32, out: Blk, n: usize, seed: u64, mean: f64, std_dev: f64) u32 {
        const es = esize(dt) orelse return 1;
        if (!has(out, n, es)) return small;
        work = n;
        inline for (types, 0..) |T, i| {
            if (dt == i) k.normal(T, P(T, out), n, seed, mean, std_dev);
        }
        return 0;
    }

    pub fn perm(out: Blk, n: usize, seed: u64) u32 {
        if (n > std.math.maxInt(i32)) return 1;
        if (!has(out, n, 4)) return small;
        work = n;
        k.perm(P(i32, out), n, seed);
        return 0;
    }

    pub fn onehot(dt: u32, idx: Blk, out: Blk, n: usize, classes: usize) u32 {
        const es = esize(dt) orelse return 1;
        if (!has(idx, n, 4) or !has(out, mul(n, classes), es)) return small;
        work = n * classes;
        inline for (types, 0..) |T, i| {
            if (dt == i) return if (k.onehot(T, P(i32, idx), P(T, out), n, classes)) 0 else 3;
        }
        return 1;
    }

    pub fn fromu8(dt: u32, a: Blk, out: Blk, n: usize, scale: f64) u32 {
        const es = esize(dt) orelse return 1;
        if (!has(a, n, 1) or !has(out, n, es)) return small;
        work = n;
        inline for (types, 0..) |T, i| {
            if (dt == i) k.fromU8(T, a.ptr, P(T, out), n, scale);
        }
        return 0;
    }

    pub fn axpby(dt: u32, x: Blk, y: Blk, out: Blk, n: usize, a: f64, b: f64) u32 {
        const es = esize(dt) orelse return 1;
        if (!has(x, n, es) or !has(y, n, es) or !has(out, n, es)) return small;
        work = n;
        inline for (types, 0..) |T, i| {
            if (dt == i) k.axpby(T, P(T, x), P(T, y), P(T, out), n, a, b);
        }
        return 0;
    }
};
