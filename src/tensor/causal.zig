//! The fused causal self-attention of `tensor causal` and `tensor
//! causalgrad` on the CPU: softmax(Q K^T * scale + M) V for each span of
//! rows, and its gradients, with no n by n table in memory.
//!
//! The rows of Q, K, and V are cut into spans (the examples of a batch,
//! stacked). Row i of a span reads the rows 0..i of the same span: M is 0
//! there and -Inf at the other keys. Each kernel does the operations of
//! the commands of the tape method `causal` (`linear`, `mul` by the
//! scale, `add` of the mask, `softmax`, `matmul`; then their backward
//! rules) in their order and with their rounding, so the outputs have the
//! bits of that tape:
//!
//! - a score is the dot of q_i and k_j in rising d, with `mul` and then
//!   `add` from +0 (`kernels.linear`), times the scale, plus 0;
//! - the softmax of a row takes its max, the exponentials, their sum in
//!   the dtype in rising j, and then each exponential over the sum
//!   (`kernels.logsoftmax`);
//! - an output is the sum of p_ij v_j in rising j from +0
//!   (`kernels.matmul`).
//!
//! The keys past i have p = 0 and add a signed zero to a sum that starts
//! at +0, so the kernels skip them and the bits stay. The backward
//! follows the rules of the tape: dP = dO V^T, the softmax rule with the
//! row sum of dP * P in f64 in rising j (`reduce`), dS = P (dP - sum)
//! times the scale, dQ = dS K, dK = dS^T Q, dV = P^T dO, each sum in the
//! rising order of its matmul. `backwardRows` gives dQ and the
//! statistics of each row (max, sum, and the sum of dP * P), and
//! `backwardKeys` gives dK and dV from them, one key row at a time, so
//! each part splits over threads with no change of a bit.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

/// The shapes of one call: n rows of Q and K of width d, V and dO of
/// width dv, and the spans (lengths that add up to n).
pub const Dims = struct {
    d: usize,
    dv: usize,
    spans: []const u32,
};

/// The statistics of a row for the backward: the max of its scores, the
/// sum of the exponentials, and the sum of dP * P.
pub fn Stats(comptime T: type) type {
    return struct { m: T, s: T, ss: T };
}

/// The score of query row i and key row j.
inline fn score(comptime T: type, q: [*]const T, k: [*]const T, i: usize, j: usize, d: usize, scale: T) T {
    var acc: T = 0;
    const qi = q + i * d;
    const kj = k + j * d;
    for (0..d) |t| acc += qi[t] * kj[t];
    return acc * scale + 0;
}

/// The dot of row i of a (width w) and row j of b, in rising order.
inline fn dot(comptime T: type, a: [*]const T, b: [*]const T, i: usize, j: usize, w: usize) T {
    var acc: T = 0;
    for (0..w) |t| acc += a[i * w + t] * b[j * w + t];
    return acc;
}

/// The probabilities p[0..r] of row i = base + r over the keys base..i,
/// and the max and the sum of the exponentials of the row.
fn probs(comptime T: type, q: [*]const T, k: [*]const T, base: usize, r: usize, d: usize, scale: T, p: []T) struct { m: T, s: T } {
    const i = base + r;
    for (0..r + 1) |c| p[c] = score(T, q, k, i, base + c, d, scale);
    var m = p[0];
    for (1..r + 1) |c| {
        if (p[c] > m) m = p[c];
    }
    var s: T = 0;
    for (0..r + 1) |c| {
        const e = @exp(p[c] - m);
        p[c] = e;
        s += e;
    }
    for (0..r + 1) |c| p[c] /= s;
    return .{ .m = m, .s = s };
}

/// The span of row i: its first row and its length.
fn spanOf(spans: []const u32, i: usize) struct { base: usize, len: usize } {
    var base: usize = 0;
    for (spans) |l| {
        if (i < base + l) return .{ .base = base, .len = l };
        base += l;
    }
    unreachable;
}

/// The output rows r0..r1: o_i = sum of p_ij v_j. P is scratch of the
/// length of the longest span.
pub fn forward(comptime T: type, q: [*]const T, k: [*]const T, v: [*]const T, o: [*]T, dm: Dims, scale: T, r0: usize, r1: usize, p: []T) void {
    for (r0..r1) |i| {
        const sp = spanOf(dm.spans, i);
        const r = i - sp.base;
        _ = probs(T, q, k, sp.base, r, dm.d, scale, p);
        const oi = o + i * dm.dv;
        for (0..dm.dv) |t| oi[t] = 0;
        for (0..r + 1) |c| {
            const vj = v + (sp.base + c) * dm.dv;
            for (0..dm.dv) |t| oi[t] += p[c] * vj[t];
        }
    }
}

/// The rows r0..r1 of dQ, and the statistics of each row. P is scratch of
/// the length of the longest span.
pub fn backwardRows(comptime T: type, q: [*]const T, k: [*]const T, v: [*]const T, g: [*]const T, dq: [*]T, st: [*]Stats(T), dm: Dims, scale: T, r0: usize, r1: usize, p: []T) void {
    for (r0..r1) |i| {
        const sp = spanOf(dm.spans, i);
        const r = i - sp.base;
        const ms = probs(T, q, k, sp.base, r, dm.d, scale, p);
        // The row sum of dP * P, in f64 in rising j.
        var sum: f64 = 0;
        for (0..r + 1) |c| {
            const dp = dot(T, g, v, i, sp.base + c, dm.dv);
            sum += @as(f64, dp * p[c]);
        }
        const ss: T = @floatCast(sum);
        st[i] = .{ .m = ms.m, .s = ms.s, .ss = ss };
        const dqi = dq + i * dm.d;
        for (0..dm.d) |t| dqi[t] = 0;
        for (0..r + 1) |c| {
            const j = sp.base + c;
            const ds = p[c] * (dot(T, g, v, i, j, dm.dv) - ss) * scale;
            const kj = k + j * dm.d;
            for (0..dm.d) |t| dqi[t] += ds * kj[t];
        }
    }
}

/// The key rows j0..j1 of dK and dV, from the statistics of
/// `backwardRows`: for each query row i of the span from j up, in rising
/// i, dK_j += dS_ij q_i and dV_j += p_ij dO_i.
pub fn backwardKeys(comptime T: type, q: [*]const T, k: [*]const T, v: [*]const T, g: [*]const T, st: [*]const Stats(T), dk: [*]T, dv: [*]T, dm: Dims, scale: T, j0: usize, j1: usize) void {
    for (j0..j1) |j| {
        const sp = spanOf(dm.spans, j);
        const dkj = dk + j * dm.d;
        const dvj = dv + j * dm.dv;
        for (0..dm.d) |t| dkj[t] = 0;
        for (0..dm.dv) |t| dvj[t] = 0;
        for (j..sp.base + sp.len) |i| {
            const s = st[i];
            const pij = @exp(score(T, q, k, i, j, dm.d, scale) - s.m) / s.s;
            const ds = pij * (dot(T, g, v, i, j, dm.dv) - s.ss) * scale;
            const qi = q + i * dm.d;
            const gi = g + i * dm.dv;
            for (0..dm.d) |t| dkj[t] += ds * qi[t];
            for (0..dm.dv) |t| dvj[t] += pij * gi[t];
        }
    }
}
