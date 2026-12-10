//! The PTX text of the kernels of `tensor causal` and `tensor causalgrad`
//! on CUDA (docs/dev/tensor-gpu.md): the causal self-attention of the
//! spans of rows with an online softmax, as FlashAttention does, so no
//! table of n by n goes to memory.
//!
//! The kernels are for a head size D of 32, 64, or 128 (`dims`), with V
//! of width D too. A block of 256 threads has 64 rows: 4 threads for
//! each row (a quad), and thread c of a quad has the elements t * 4 + c
//! of the row of Q, of the output, and of the accumulators, in
//! registers. A dot of two rows is the sum of the 4 parts of the quad
//! with two `shfl.sync.bfly`, in a fixed order. The tiles of 32 rows of
//! K and V (or of Q and dO) go through shared memory, and a loop over
//! the 32 rows of a tile reads them there.
//!
//! - `attn_fwd_D`: for each tile, the scores of the row (times the scale
//!   and log2 e, so `ex2` gives the exponential) go to shared memory and
//!   give the max of the tile. The sum l and the output are scaled by
//!   ex2(m - m'), and each key adds p = ex2(s - m') to l and p v to the
//!   output. The end divides by l and writes L = m + log2 l, the log2 of
//!   the sum of the exponentials of the row, for the backward.
//! - `attn_dq_D`: each row computes D = dO . O and writes it, then for
//!   each key p = ex2(s - L), dp = dO . v, ds = p (dp - D), and dQ += ds
//!   k. dQ is the sum times the scale.
//! - `attn_dkv_D`: one row of K and V for each quad, over the query rows
//!   from its own row to the end of its span: dV += p dO and dK += ds q,
//!   with p and ds as above. It runs after `attn_dq_D`, which writes D.
//!
//! A key that row i does not read (before the first row of its span, or
//! after i) has the score -Inf, so p = 0. The kernels use `fma.rn` and
//! `ex2.approx`, so the bits differ from the CPU command within the bounds
//! of docs/dev/tensor-gpu.md. No kernel uses an atomic add, and each sum
//! has a fixed order, so two runs on one GPU give the same bits.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const ptx = @import("ptx.zig");
const Writer = std.Io.Writer;

/// The head sizes of the kernels.
pub const dims = [_]u32{ 32, 64, 128 };
/// The rows of a block and of a tile.
pub const block_rows = 64;
const tile = 32;
/// The stride in floats of a row of scores in shared memory: 33, so the
/// rows of a warp read different banks.
const sstride = 33;

pub fn write(o: *Writer) Writer.Error!void {
    try ptx.header(o, "sm_52");
    inline for (dims) |d| {
        try fwd(o, d);
        try dq(o, d);
        try dkv(o, d);
    }
}

const neg_inf = "0fFF800000";

/// The start of a kernel: the registers, the shared memory of two tiles
/// (TA and TB) and of the scores, and the quad of the thread: %r1 tid,
/// %r2 c, %r3 the row in the block, %r5 the first row of the block, %r6
/// the row, %p1 the row is below n, %r7 the row or 0 (for the loads).
fn prologue(o: *Writer, d: u32, head: []const u8) Writer.Error!void {
    const e = d / 4;
    try o.print(
        \\.visible .entry {s}
        \\{{
        \\    .reg .pred %p<16>;
        \\    .reg .b32 %r<64>;
        \\    .reg .b64 %rd<40>;
        \\    .reg .f32 %f<40>;
        \\    .reg .f32 %x<{d}>;
        \\    .reg .f32 %y<{d}>;
        \\    .reg .f32 %a<{d}>;
        \\    .reg .f32 %b<{d}>;
        \\    .shared .align 16 .b8 smA[{d}];
        \\    .shared .align 16 .b8 smB[{d}];
        \\    .shared .align 16 .b8 smS[{d}];
        \\    .shared .align 16 .b8 smL[{d}];
        \\    .shared .align 16 .b8 smD[{d}];
        \\    mov.u32 %r1, %tid.x;
        \\    and.b32 %r2, %r1, 3;
        \\    shr.u32 %r3, %r1, 2;
        \\    mov.u32 %r4, %ctaid.x;
        \\    shl.b32 %r5, %r4, 6;
        \\    add.u32 %r6, %r5, %r3;
        \\
    , .{ head, e, e, e, e, tile * d * 4, tile * d * 4, block_rows * sstride * 4, tile * 4, tile * 4 });
}

/// Loads the e elements of row %r7 of the tensor at %rd<src> for the
/// quad lane %r2 into the registers <reg>0..e-1.
fn loadRow(o: *Writer, d: u32, src: u32, reg: []const u8) Writer.Error!void {
    try o.print(
        \\    mul.wide.u32 %rd30, %r7, {d};
        \\    add.s64 %rd30, %rd{d}, %rd30;
        \\    mul.wide.u32 %rd31, %r2, 4;
        \\    add.s64 %rd30, %rd30, %rd31;
        \\
    , .{ d * 4, src });
    for (0..d / 4) |t| try o.print("    ld.global.f32 %{s}{d}, [%rd30+{d}];\n", .{ reg, t, t * 16 });
}

/// Stores the registers <reg>0..e-1 (times %f<mul> when mul > 0) to row
/// %r6 of the tensor at %rd<dst>, when %p1.
fn storeRow(o: *Writer, d: u32, dst: u32, reg: []const u8, mul: u32) Writer.Error!void {
    try o.print(
        \\    mul.wide.u32 %rd30, %r6, {d};
        \\    add.s64 %rd30, %rd{d}, %rd30;
        \\    mul.wide.u32 %rd31, %r2, 4;
        \\    add.s64 %rd30, %rd30, %rd31;
        \\
    , .{ d * 4, dst });
    for (0..d / 4) |t| {
        if (mul > 0) try o.print("    mul.f32 %{s}{d}, %{s}{d}, %f{d};\n", .{ reg, t, reg, t, mul });
        try o.print("    @%p1 st.global.f32 [%rd30+{d}], %{s}{d};\n", .{ t * 16, reg, t });
    }
}

/// Loads a tile of 32 rows from row %r22 of the tensors at %rd<a> and
/// %rd<b> (n * D elements, %r21) into smA and smB, with zeros past the
/// end, between two barriers.
fn loadTiles(o: *Writer, d: u32, a: u32, b: u32) Writer.Error!void {
    try o.print("    bar.sync 0;\n    mul.lo.u32 %r23, %r22, {d};\n", .{d});
    for (0..tile * d / 256) |u| {
        try o.print(
            \\    add.u32 %r24, %r1, {d};
            \\    add.u32 %r25, %r23, %r24;
            \\    setp.lt.u32 %p3, %r25, %r21;
            \\    mul.wide.u32 %rd32, %r25, 4;
            \\    add.s64 %rd33, %rd{d}, %rd32;
            \\    add.s64 %rd34, %rd{d}, %rd32;
            \\    mov.f32 %f10, 0f00000000;
            \\    mov.f32 %f11, 0f00000000;
            \\    @%p3 ld.global.f32 %f10, [%rd33];
            \\    @%p3 ld.global.f32 %f11, [%rd34];
            \\    shl.b32 %r26, %r24, 2;
            \\    add.u32 %r27, %r11, %r26;
            \\    st.shared.f32 [%r27], %f10;
            \\    add.u32 %r27, %r12, %r26;
            \\    st.shared.f32 [%r27], %f11;
            \\
        , .{ u * 256, a, b });
    }
    try o.print("    bar.sync 0;\n", .{});
}

/// %f<dst> = the dot of the registers <reg> with the row of shared memory
/// at %r<ptr> (elements t * 4 + c), summed over the quad.
fn quadDot(o: *Writer, d: u32, reg: []const u8, ptr: u32, dst: u32) Writer.Error!void {
    try o.print("    mov.f32 %f{d}, 0f00000000;\n", .{dst});
    for (0..d / 4) |t| {
        try o.print("    ld.shared.f32 %f12, [%r{d}+{d}];\n    fma.rn.f32 %f{d}, %{s}{d}, %f12, %f{d};\n", .{ ptr, t * 16, dst, reg, t, dst });
    }
    inline for (.{ 1, 2 }) |lane| {
        try o.print(
            \\    mov.b32 %r40, %f{d};
            \\    shfl.sync.bfly.b32 %r41, %r40, {d}, 31, 0xffffffff;
            \\    mov.b32 %f12, %r41;
            \\    add.f32 %f{d}, %f{d}, %f12;
            \\
        , .{ dst, lane, dst, dst });
    }
}

/// The common part of the registers: %rd<n> from the params.
fn loadParams(o: *Writer, names: []const []const u8) Writer.Error!void {
    for (names, 1..) |nm, i| {
        try o.print("    ld.param.u64 %rd{d}, [{s}];\n    cvta.to.global.u64 %rd{d}, %rd{d};\n", .{ i, nm, i, i });
    }
}

fn fwd(o: *Writer, d: u32) Writer.Error!void {
    const e = d / 4;
    var nb: [256]u8 = undefined;
    const head = std.fmt.bufPrint(&nb, "attn_fwd_{d}(.param .u64 pq, .param .u64 pk, .param .u64 pv, .param .u64 po, .param .u64 pl, .param .u64 prs, .param .u32 pn, .param .f32 psl)", .{d}) catch unreachable;
    try prologue(o, d, head);
    // %rd1 q, %rd2 k, %rd3 v, %rd4 o, %rd5 L, %rd6 the first row of the
    // span of each row.
    try loadParams(o, &.{ "pq", "pk", "pv", "po", "pl", "prs" });
    try o.print(
        \\    ld.param.u32 %r20, [pn];
        \\    ld.param.f32 %f1, [psl];
        \\    setp.lt.u32 %p1, %r6, %r20;
        \\    selp.u32 %r7, %r6, 0, %p1;
        \\    mul.lo.u32 %r21, %r20, {d};
        \\
    , .{d});
    try loadRow(o, d, 1, "x");
    try o.print(
        \\    mul.wide.u32 %rd12, %r7, 4;
        \\    add.s64 %rd13, %rd6, %rd12;
        \\    ld.global.u32 %r8, [%rd13];
        \\    mul.wide.u32 %rd14, %r5, 4;
        \\    add.s64 %rd14, %rd6, %rd14;
        \\    ld.global.u32 %r9, [%rd14];
        \\    add.u32 %r10, %r5, {d};
        \\    min.u32 %r10, %r10, %r20;
        \\    mov.f32 %f2, {s};
        \\    mov.f32 %f3, 0f00000000;
        \\    mov.u32 %r11, smA;
        \\    mov.u32 %r12, smB;
        \\    mov.u32 %r13, smS;
        \\    shl.b32 %r14, %r2, 2;
        \\    add.u32 %r15, %r11, %r14;
        \\    add.u32 %r16, %r12, %r14;
        \\    mad.lo.u32 %r17, %r3, {d}, %r13;
        \\    not.pred %p6, %p1;
        \\    mov.u32 %r22, %r9;
        \\
    , .{ block_rows, neg_inf, sstride * 4 });
    for (0..e) |t| try o.print("    mov.f32 %a{d}, 0f00000000;\n", .{t});
    try o.print("FLOOP:\n    setp.ge.u32 %p2, %r22, %r10;\n    @%p2 bra FEND;\n", .{});
    try loadTiles(o, d, 2, 3);
    // Pass A: the scores of the tile and their max.
    try o.print(
        \\    mov.f32 %f4, {s};
        \\    mov.u32 %r30, 0;
        \\    mov.u32 %r31, %r15;
        \\FA:
        \\
    , .{neg_inf});
    try quadDot(o, d, "x", 31, 5);
    try o.print(
        \\    mul.f32 %f5, %f5, %f1;
        \\    add.u32 %r34, %r22, %r30;
        \\    setp.lt.u32 %p4, %r34, %r8;
        \\    setp.gt.u32 %p5, %r34, %r6;
        \\    or.pred %p4, %p4, %p5;
        \\    or.pred %p4, %p4, %p6;
        \\    selp.f32 %f5, {s}, %f5, %p4;
        \\    max.f32 %f4, %f4, %f5;
        \\    shl.b32 %r35, %r30, 2;
        \\    add.u32 %r36, %r17, %r35;
        \\    st.shared.f32 [%r36], %f5;
        \\    add.u32 %r31, %r31, {d};
        \\    add.u32 %r30, %r30, 1;
        \\    setp.lt.u32 %p7, %r30, {d};
        \\    @%p7 bra FA;
        \\    bar.warp.sync 0xffffffff;
        \\    max.f32 %f7, %f2, %f4;
        \\    setp.eq.f32 %p8, %f7, {s};
        \\    @%p8 bra FSKIP;
        \\    sub.f32 %f8, %f2, %f7;
        \\    ex2.approx.f32 %f8, %f8;
        \\    mul.f32 %f3, %f3, %f8;
        \\
    , .{ neg_inf, d * 4, tile, neg_inf });
    for (0..e) |t| try o.print("    mul.f32 %a{d}, %a{d}, %f8;\n", .{ t, t });
    // Pass B: the exponentials, l, and the output.
    try o.print(
        \\    mov.u32 %r30, 0;
        \\    mov.u32 %r31, %r16;
        \\FB:
        \\    shl.b32 %r35, %r30, 2;
        \\    add.u32 %r36, %r17, %r35;
        \\    ld.shared.f32 %f9, [%r36];
        \\    sub.f32 %f9, %f9, %f7;
        \\    ex2.approx.f32 %f9, %f9;
        \\    add.f32 %f3, %f3, %f9;
        \\
    , .{});
    for (0..e) |t| try o.print("    ld.shared.f32 %f12, [%r31+{d}];\n    fma.rn.f32 %a{d}, %f9, %f12, %a{d};\n", .{ t * 16, t, t });
    try o.print(
        \\    add.u32 %r31, %r31, {d};
        \\    add.u32 %r30, %r30, 1;
        \\    setp.lt.u32 %p7, %r30, {d};
        \\    @%p7 bra FB;
        \\    mov.f32 %f2, %f7;
        \\FSKIP:
        \\    add.u32 %r22, %r22, {d};
        \\    bra FLOOP;
        \\FEND:
        \\    rcp.rn.f32 %f13, %f3;
        \\
    , .{ d * 4, tile, tile });
    try storeRow(o, d, 4, "a", 13);
    try o.print(
        \\    lg2.approx.f32 %f14, %f3;
        \\    add.f32 %f14, %f14, %f2;
        \\    setp.eq.u32 %p9, %r2, 0;
        \\    and.pred %p9, %p9, %p1;
        \\    mul.wide.u32 %rd35, %r6, 4;
        \\    add.s64 %rd35, %rd5, %rd35;
        \\    @%p9 st.global.f32 [%rd35], %f14;
        \\    ret;
        \\}}
        \\
        \\
    , .{});
}

fn dq(o: *Writer, d: u32) Writer.Error!void {
    const e = d / 4;
    var nb: [320]u8 = undefined;
    const head = std.fmt.bufPrint(&nb, "attn_dq_{d}(.param .u64 pq, .param .u64 pk, .param .u64 pv, .param .u64 po, .param .u64 pg, .param .u64 pl, .param .u64 prs, .param .u64 pdq, .param .u64 pdd, .param .u32 pn, .param .f32 psl, .param .f32 psc)", .{d}) catch unreachable;
    try prologue(o, d, head);
    // %rd1 q, %rd2 k, %rd3 v, %rd4 o, %rd5 dO, %rd6 L, %rd7 span starts,
    // %rd8 dQ, %rd9 D.
    try loadParams(o, &.{ "pq", "pk", "pv", "po", "pg", "pl", "prs", "pdq", "pdd" });
    try o.print(
        \\    ld.param.u32 %r20, [pn];
        \\    ld.param.f32 %f1, [psl];
        \\    ld.param.f32 %f15, [psc];
        \\    setp.lt.u32 %p1, %r6, %r20;
        \\    selp.u32 %r7, %r6, 0, %p1;
        \\    mul.lo.u32 %r21, %r20, {d};
        \\    not.pred %p6, %p1;
        \\
    , .{d});
    try loadRow(o, d, 1, "x");
    try loadRow(o, d, 5, "y");
    // D = dO . O over the quad: O into %b, then the dot.
    try loadRow(o, d, 4, "b");
    try o.print("    mov.f32 %f16, 0f00000000;\n", .{});
    for (0..e) |t| try o.print("    fma.rn.f32 %f16, %y{d}, %b{d}, %f16;\n", .{ t, t });
    inline for (.{ 1, 2 }) |lane| {
        try o.print(
            \\    mov.b32 %r40, %f16;
            \\    shfl.sync.bfly.b32 %r41, %r40, {d}, 31, 0xffffffff;
            \\    mov.b32 %f12, %r41;
            \\    add.f32 %f16, %f16, %f12;
            \\
        , .{lane});
    }
    try o.print(
        \\    setp.eq.u32 %p9, %r2, 0;
        \\    and.pred %p9, %p9, %p1;
        \\    mul.wide.u32 %rd12, %r7, 4;
        \\    add.s64 %rd13, %rd9, %rd12;
        \\    @%p9 st.global.f32 [%rd13], %f16;
        \\    add.s64 %rd13, %rd6, %rd12;
        \\    ld.global.f32 %f17, [%rd13];
        \\    add.s64 %rd13, %rd7, %rd12;
        \\    ld.global.u32 %r8, [%rd13];
        \\    mul.wide.u32 %rd14, %r5, 4;
        \\    add.s64 %rd14, %rd7, %rd14;
        \\    ld.global.u32 %r9, [%rd14];
        \\    add.u32 %r10, %r5, {d};
        \\    min.u32 %r10, %r10, %r20;
        \\    mov.u32 %r11, smA;
        \\    mov.u32 %r12, smB;
        \\    shl.b32 %r14, %r2, 2;
        \\    add.u32 %r15, %r11, %r14;
        \\    add.u32 %r16, %r12, %r14;
        \\    mov.u32 %r22, %r9;
        \\
    , .{block_rows});
    for (0..e) |t| try o.print("    mov.f32 %a{d}, 0f00000000;\n", .{t});
    try o.print("QLOOP:\n    setp.ge.u32 %p2, %r22, %r10;\n    @%p2 bra QEND;\n", .{});
    try loadTiles(o, d, 2, 3);
    try o.print("    mov.u32 %r30, 0;\n    mov.u32 %r31, %r15;\n    mov.u32 %r32, %r16;\nQA:\n", .{});
    try quadDot(o, d, "x", 31, 5);
    try quadDot(o, d, "y", 32, 6);
    try o.print(
        \\    mul.f32 %f5, %f5, %f1;
        \\    add.u32 %r34, %r22, %r30;
        \\    setp.lt.u32 %p4, %r34, %r8;
        \\    setp.gt.u32 %p5, %r34, %r6;
        \\    or.pred %p4, %p4, %p5;
        \\    or.pred %p4, %p4, %p6;
        \\    sub.f32 %f5, %f5, %f17;
        \\    ex2.approx.f32 %f5, %f5;
        \\    selp.f32 %f5, 0f00000000, %f5, %p4;
        \\    sub.f32 %f6, %f6, %f16;
        \\    mul.f32 %f6, %f6, %f5;
        \\
    , .{});
    for (0..e) |t| try o.print("    ld.shared.f32 %f12, [%r31+{d}];\n    fma.rn.f32 %a{d}, %f6, %f12, %a{d};\n", .{ t * 16, t, t });
    try o.print(
        \\    add.u32 %r31, %r31, {d};
        \\    add.u32 %r32, %r32, {d};
        \\    add.u32 %r30, %r30, 1;
        \\    setp.lt.u32 %p7, %r30, {d};
        \\    @%p7 bra QA;
        \\    add.u32 %r22, %r22, {d};
        \\    bra QLOOP;
        \\QEND:
        \\
    , .{ d * 4, d * 4, tile, tile });
    try storeRow(o, d, 8, "a", 15);
    try o.print("    ret;\n}}\n\n", .{});
}

fn dkv(o: *Writer, d: u32) Writer.Error!void {
    const e = d / 4;
    var nb: [320]u8 = undefined;
    const head = std.fmt.bufPrint(&nb, "attn_dkv_{d}(.param .u64 pq, .param .u64 pk, .param .u64 pv, .param .u64 pg, .param .u64 pl, .param .u64 pdd, .param .u64 pre, .param .u64 pdk, .param .u64 pdv, .param .u32 pn, .param .f32 psl, .param .f32 psc)", .{d}) catch unreachable;
    try prologue(o, d, head);
    // %rd1 q, %rd2 k, %rd3 v, %rd4 dO, %rd5 L, %rd6 D, %rd7 the last row
    // of the span of each row, %rd8 dK, %rd9 dV. The quad has the key row
    // %r6.
    try loadParams(o, &.{ "pq", "pk", "pv", "pg", "pl", "pdd", "pre", "pdk", "pdv" });
    try o.print(
        \\    ld.param.u32 %r20, [pn];
        \\    ld.param.f32 %f1, [psl];
        \\    ld.param.f32 %f15, [psc];
        \\    setp.lt.u32 %p1, %r6, %r20;
        \\    selp.u32 %r7, %r6, 0, %p1;
        \\    mul.lo.u32 %r21, %r20, {d};
        \\    not.pred %p6, %p1;
        \\
    , .{d});
    try loadRow(o, d, 2, "x");
    try loadRow(o, d, 3, "y");
    try o.print(
        \\    mul.wide.u32 %rd12, %r7, 4;
        \\    add.s64 %rd13, %rd7, %rd12;
        \\    ld.global.u32 %r8, [%rd13];
        \\    add.u32 %r9, %r5, {d};
        \\    min.u32 %r9, %r9, %r20;
        \\    sub.u32 %r9, %r9, 1;
        \\    mul.wide.u32 %rd14, %r9, 4;
        \\    add.s64 %rd14, %rd7, %rd14;
        \\    ld.global.u32 %r10, [%rd14];
        \\    add.u32 %r10, %r10, 1;
        \\    mov.u32 %r11, smA;
        \\    mov.u32 %r12, smB;
        \\    mov.u32 %r13, smL;
        \\    mov.u32 %r18, smD;
        \\    shl.b32 %r14, %r2, 2;
        \\    add.u32 %r15, %r11, %r14;
        \\    add.u32 %r16, %r12, %r14;
        \\    mov.u32 %r22, %r5;
        \\
    , .{block_rows});
    for (0..e) |t| try o.print("    mov.f32 %a{d}, 0f00000000;\n    mov.f32 %b{d}, 0f00000000;\n", .{ t, t });
    try o.print("KLOOP:\n    setp.ge.u32 %p2, %r22, %r10;\n    @%p2 bra KEND;\n", .{});
    // The tiles of Q (smA) and dO (smB), and L and D of their 32 rows.
    try loadTiles(o, d, 1, 4);
    try o.print(
        \\    setp.lt.u32 %p10, %r1, {d};
        \\    @!%p10 bra KLD;
        \\    add.u32 %r24, %r22, %r1;
        \\    setp.lt.u32 %p3, %r24, %r20;
        \\    mul.wide.u32 %rd32, %r24, 4;
        \\    add.s64 %rd33, %rd5, %rd32;
        \\    add.s64 %rd34, %rd6, %rd32;
        \\    mov.f32 %f10, 0f7F800000;
        \\    mov.f32 %f11, 0f00000000;
        \\    @%p3 ld.global.f32 %f10, [%rd33];
        \\    @%p3 ld.global.f32 %f11, [%rd34];
        \\    shl.b32 %r26, %r1, 2;
        \\    add.u32 %r27, %r13, %r26;
        \\    st.shared.f32 [%r27], %f10;
        \\    add.u32 %r27, %r18, %r26;
        \\    st.shared.f32 [%r27], %f11;
        \\KLD:
        \\    bar.sync 0;
        \\    mov.u32 %r30, 0;
        \\    mov.u32 %r31, %r15;
        \\    mov.u32 %r32, %r16;
        \\KA:
        \\
    , .{tile});
    try quadDot(o, d, "x", 31, 5);
    try quadDot(o, d, "y", 32, 6);
    try o.print(
        \\    add.u32 %r34, %r22, %r30;
        \\    shl.b32 %r35, %r30, 2;
        \\    add.u32 %r36, %r13, %r35;
        \\    ld.shared.f32 %f17, [%r36];
        \\    add.u32 %r36, %r18, %r35;
        \\    ld.shared.f32 %f16, [%r36];
        \\    mul.f32 %f5, %f5, %f1;
        \\    setp.lt.u32 %p4, %r34, %r6;
        \\    setp.gt.u32 %p5, %r34, %r8;
        \\    or.pred %p4, %p4, %p5;
        \\    or.pred %p4, %p4, %p6;
        \\    sub.f32 %f5, %f5, %f17;
        \\    ex2.approx.f32 %f5, %f5;
        \\    selp.f32 %f5, 0f00000000, %f5, %p4;
        \\    sub.f32 %f6, %f6, %f16;
        \\    mul.f32 %f6, %f6, %f5;
        \\
    , .{});
    for (0..e) |t| {
        try o.print("    ld.shared.f32 %f12, [%r32+{d}];\n    fma.rn.f32 %b{d}, %f5, %f12, %b{d};\n", .{ t * 16, t, t });
        try o.print("    ld.shared.f32 %f12, [%r31+{d}];\n    fma.rn.f32 %a{d}, %f6, %f12, %a{d};\n", .{ t * 16, t, t });
    }
    try o.print(
        \\    add.u32 %r31, %r31, {d};
        \\    add.u32 %r32, %r32, {d};
        \\    add.u32 %r30, %r30, 1;
        \\    setp.lt.u32 %p7, %r30, {d};
        \\    @%p7 bra KA;
        \\    add.u32 %r22, %r22, {d};
        \\    bra KLOOP;
        \\KEND:
        \\
    , .{ d * 4, d * 4, tile, tile });
    try storeRow(o, d, 8, "a", 15);
    try storeRow(o, d, 9, "b", 0);
    try o.print("    ret;\n}}\n\n", .{});
}

test "the attention kernels have balanced braces and one entry for each size" {
    var w: Writer.Allocating = .init(std.testing.allocator);
    defer w.deinit();
    try write(&w.writer);
    const text = w.written();
    try std.testing.expectEqual(std.mem.count(u8, text, "{"), std.mem.count(u8, text, "}"));
    try std.testing.expectEqual(@as(usize, dims.len * 3), std.mem.count(u8, text, ".visible .entry"));
}
