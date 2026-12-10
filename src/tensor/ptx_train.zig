//! The PTX text of the training kernels of `ztcl::tensor` on the GPU
//! (docs/dev/tensor-gpu.md, step 3).
//!
//! - `exp64`, `log64`, and `tanh64` are device functions in f64. `exp64`
//!   reduces x by n ln 2 (n the nearest integer of x / ln 2, ln 2 in two
//!   parts), sums the Taylor series of e^r to r^13 (|r| <= 0.347, so the
//!   error is below 1e-17), and scales by 2^n in two steps. `log64`
//!   splits x into m 2^e with m in [sqrt(1/2), sqrt(2)), and sums the
//!   series of 2 atanh(f) with f = (m - 1) / (m + 1) to f^23. `tanh64`
//!   is (e^2a - 1) / (e^2a + 1) with the sign of x, x itself below
//!   1e-8, and 1 above 22. The f32 commands compute in f64 and round
//!   once, so a result is within 1 ulp of the exact value, and within 2
//!   ulp of the CPU, whose functions are within 1 ulp too.
//! - `un_OP_DT`: exp, log, tanh, sigmoid, gelu; `gelugrad_DT` (the
//!   derivative of gelu times g). The formulas are the formulas of the
//!   CPU commands.
//! - `red_KIND_DT`: one thread for each output, which adds its inputs in
//!   the order of the CPU kernel: the reduced axes in row-major order.
//!   `sumt` adds in the dtype (`sumto`), `sum` and `mean` in f64 (`sum`
//!   and `mean`), and `max` and `min` keep the first of equal elements.
//!   So the bits are the bits of the CPU.
//! - `softmax_DT`, `logsoftmax_DT`, `layernorm_DT`: one block of 256
//!   threads for each row, with the sums of the row in f64 in a fixed
//!   tree. The steps round as the CPU steps, and only the order of the f64
//!   sums differs.
//! - `pick_DT`, `unpick_DT`, `onehot_DT`, `gather_DT`, `ungather_DT`:
//!   index kernels. The host checks each index first. `ungather` adds
//!   the rows of each output row in the order of the index, from a list
//!   that the host sorts, so its bits are the bits of the CPU.
//! - `unwindow_DT` adds the parts of the windows of each output row in
//!   the order of the CPU. `scatter_DT` writes the rows of a scatter.
//! - `adam_DT`, `sgd_DT`: the steps of `kernels.adam` and `kernels.sgd`
//!   in f64 with `.rn` ops, rounded once: the bits of the CPU.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const ptx = @import("ptx.zig");
const Writer = std.Io.Writer;
const DT = ptx.DT;

fn hex(x: f64) [18]u8 {
    var b: [18]u8 = undefined;
    _ = std.fmt.bufPrint(&b, "0d{X:0>16}", .{@as(u64, @bitCast(x))}) catch unreachable;
    return b;
}

pub fn write(o: *Writer) Writer.Error!void {
    try ptx.header(o, "sm_52");
    try mathFuncs(o);
    inline for (.{ DT.f32, DT.f64 }) |dt| {
        inline for (.{ "exp", "log", "tanh", "sigmoid", "gelu" }) |op| try unMath(o, dt, op);
        try geluGrad(o, dt);
        try rowKernel(o, dt, .softmax);
        try rowKernel(o, dt, .logsoftmax);
        try rowKernel(o, dt, .layernorm);
        try lnGrad(o, dt);
        try rowKernel(o, dt, .sum);
        try rowKernel(o, dt, .mean);
        try adam(o, dt, false);
        try adam(o, dt, true);
        try sgd(o, dt);
        try colsum(o, dt);
    }
    try adamf(o);
    try copyN(o);
    inline for (.{ .{ DT.f32, DT.f64 }, .{ DT.f64, DT.f32 }, .{ DT.i32, DT.f32 }, .{ DT.i32, DT.f64 } }) |pr| try castKernel(o, pr[0], pr[1]);
    inline for (.{ DT.f32, DT.f64, DT.i32 }) |dt| {
        inline for (.{ Red.sumt, Red.sum, Red.mean, Red.max, Red.min, Red.copy }) |k| try reduce(o, dt, k);
        try pick(o, dt);
        try unpick(o, dt);
        try onehot(o, dt);
        try gather(o, dt);
        try ungather(o, dt);
        try unwindow(o, dt);
        try scatter(o, dt);
    }
}

// ---- The functions in f64 ----

fn mathFuncs(o: *Writer) Writer.Error!void {
    // exp64
    try o.print(
        \\.func (.reg .f64 %ret) exp64(.reg .f64 %x)
        \\{{
        \\    .reg .f64 %d<12>;
        \\    .reg .b64 %l<4>;
        \\    .reg .b32 %r<6>;
        \\    .reg .pred %p<4>;
        \\    mul.rn.f64 %d1, %x, {s};
        \\    cvt.rni.f64.f64 %d2, %d1;
        \\    max.f64 %d2, %d2, 0dC091300000000000;
        \\    min.f64 %d2, %d2, 0d4091300000000000;
        \\    fma.rn.f64 %d3, %d2, 0dBFE62E42FEE00000, %x;
        \\    fma.rn.f64 %d3, %d2, 0dBDEA39EF35793C76, %d3;
        \\    mov.f64 %d4, {s};
        \\
    , .{ hex(1.0 / std.math.ln2), hex(1.0 / 6227020800.0) });
    var f: f64 = 6227020800.0; // 13!
    var k: u32 = 13;
    while (k > 0) {
        f /= @floatFromInt(k);
        k -= 1;
        try o.print("    fma.rn.f64 %d4, %d4, %d3, {s};\n", .{hex(1.0 / f)});
    }
    try o.writeAll(
        \\    cvt.rzi.s32.f64 %r1, %d2;
        \\    shr.s32 %r2, %r1, 1;
        \\    sub.s32 %r3, %r1, %r2;
        \\    add.s32 %r2, %r2, 1023;
        \\    add.s32 %r3, %r3, 1023;
        \\    cvt.s64.s32 %l1, %r2;
        \\    shl.b64 %l1, %l1, 52;
        \\    mov.b64 %d5, %l1;
        \\    cvt.s64.s32 %l2, %r3;
        \\    shl.b64 %l2, %l2, 52;
        \\    mov.b64 %d6, %l2;
        \\    mul.rn.f64 %d4, %d4, %d5;
        \\    mul.rn.f64 %d4, %d4, %d6;
        \\    setp.gt.f64 %p1, %x, 0d40862E42FEFA39EF;
        \\    selp.f64 %d4, 0d7FF0000000000000, %d4, %p1;
        \\    setp.lt.f64 %p2, %x, 0dC0874910D52D3052;
        \\    selp.f64 %d4, 0d0000000000000000, %d4, %p2;
        \\    testp.notanumber.f64 %p3, %x;
        \\    selp.f64 %ret, %x, %d4, %p3;
        \\    ret;
        \\}
        \\
        \\
    );
    // log64
    try o.writeAll(
        \\.func (.reg .f64 %ret) log64(.reg .f64 %x)
        \\{
        \\    .reg .f64 %d<16>;
        \\    .reg .b64 %l<6>;
        \\    .reg .b32 %r<6>;
        \\    .reg .pred %p<6>;
        \\    setp.lt.f64 %p1, %x, 0d0010000000000000;
        \\    mul.rn.f64 %d1, %x, 0d4350000000000000;
        \\    selp.f64 %d1, %d1, %x, %p1;
        \\    selp.s32 %r1, -1077, -1023, %p1;
        \\    mov.b64 %l1, %d1;
        \\    shr.u64 %l2, %l1, 52;
        \\    cvt.u32.u64 %r2, %l2;
        \\    and.b32 %r2, %r2, 2047;
        \\    add.s32 %r1, %r1, %r2;
        \\    and.b64 %l3, %l1, 0x000FFFFFFFFFFFFF;
        \\    or.b64 %l3, %l3, 0x3FF0000000000000;
        \\    mov.b64 %d2, %l3;
        \\    setp.gt.f64 %p2, %d2, 0d3FF6A09E667F3BCD;
        \\    mul.rn.f64 %d3, %d2, 0d3FE0000000000000;
        \\    selp.f64 %d2, %d3, %d2, %p2;
        \\    selp.s32 %r3, 1, 0, %p2;
        \\    add.s32 %r1, %r1, %r3;
        \\    sub.rn.f64 %d4, %d2, 0d3FF0000000000000;
        \\    add.rn.f64 %d5, %d2, 0d3FF0000000000000;
        \\    div.rn.f64 %d6, %d4, %d5;
        \\    mul.rn.f64 %d7, %d6, %d6;
        \\
    );
    // poly = sum s^k / (2k + 1), k = 0..11, by Horner from k = 11.
    try o.print("    mov.f64 %d8, {s};\n", .{hex(1.0 / 23.0)});
    var j: i32 = 10;
    while (j >= 0) : (j -= 1) {
        try o.print("    fma.rn.f64 %d8, %d8, %d7, {s};\n", .{hex(1.0 / @as(f64, @floatFromInt(2 * j + 1)))});
    }
    try o.writeAll(
        \\    add.rn.f64 %d9, %d6, %d6;
        \\    mul.rn.f64 %d9, %d9, %d8;
        \\    cvt.rn.f64.s32 %d10, %r1;
        \\    fma.rn.f64 %d9, %d10, 0d3DEA39EF35793C76, %d9;
        \\    fma.rn.f64 %d9, %d10, 0d3FE62E42FEE00000, %d9;
        \\    setp.eq.f64 %p3, %x, 0d0000000000000000;
        \\    selp.f64 %d9, 0dFFF0000000000000, %d9, %p3;
        \\    setp.eq.f64 %p4, %x, 0d7FF0000000000000;
        \\    selp.f64 %d9, %x, %d9, %p4;
        \\    setp.lt.f64 %p5, %x, 0d0000000000000000;
        \\    selp.f64 %d9, 0d7FF8000000000000, %d9, %p5;
        \\    testp.notanumber.f64 %p5, %x;
        \\    selp.f64 %ret, %x, %d9, %p5;
        \\    ret;
        \\}
        \\
        \\.func (.reg .f64 %ret) tanh64(.reg .f64 %x)
        \\{
        \\    .reg .f64 %d<12>;
        \\    .reg .pred %p<4>;
        \\    abs.f64 %d1, %x;
        \\    add.rn.f64 %d2, %d1, %d1;
        \\    call (%d3), exp64, (%d2);
        \\    sub.rn.f64 %d4, %d3, 0d3FF0000000000000;
        \\    add.rn.f64 %d5, %d3, 0d3FF0000000000000;
        \\    div.rn.f64 %d6, %d4, %d5;
        \\
    );
    // Below 0.17, e^2a - 1 = t (1 + t/2! + ... + t^12/13!) with t = 2a,
    // and tanh = (e^2a - 1) / (e^2a - 1 + 2), with no cancellation.
    var f2: f64 = 6227020800.0; // 13!
    try o.print("    mov.f64 %d8, {s};\n", .{hex(1.0 / f2)});
    var k2: u32 = 13;
    while (k2 > 1) {
        f2 /= @floatFromInt(k2);
        k2 -= 1;
        try o.print("    fma.rn.f64 %d8, %d8, %d2, {s};\n", .{hex(1.0 / f2)});
    }
    try o.writeAll(
        \\    mul.rn.f64 %d8, %d8, %d2;
        \\    add.rn.f64 %d9, %d8, 0d4000000000000000;
        \\    div.rn.f64 %d9, %d8, %d9;
        \\    setp.lt.f64 %p1, %d1, 0d3FC5C28F5C28F5C3;
        \\    selp.f64 %d6, %d9, %d6, %p1;
        \\    setp.gt.f64 %p1, %d1, 0d4036000000000000;
        \\    selp.f64 %d6, 0d3FF0000000000000, %d6, %p1;
        \\    setp.lt.f64 %p2, %x, 0d0000000000000000;
        \\    neg.f64 %d7, %d6;
        \\    selp.f64 %d6, %d7, %d6, %p2;
        \\    setp.lt.f64 %p3, %d1, 0d3E45798EE2308C3A;
        \\    selp.f64 %ret, %x, %d6, %p3;
        \\    ret;
        \\}
        \\
        \\
    );
}

/// %dD = the value of %xS as f64.
fn toD(o: *Writer, dt: DT, d: []const u8, s: []const u8) Writer.Error!void {
    if (dt == .f32) try o.print("    cvt.f64.f32 {s}, {s};\n", .{ d, s }) else try o.print("    mov.f64 {s}, {s};\n", .{ d, s });
}

/// %xD = %dS rounded to the dtype, with the plain NaN.
fn fromD(o: *Writer, dt: DT, d: []const u8, s: []const u8) Writer.Error!void {
    if (dt == .f32) try o.print("    cvt.rn.f32.f64 {s}, {s};\n", .{ d, s }) else try o.print("    mov.f64 {s}, {s};\n", .{ d, s });
    try ptx.plainNan(o, dt, d);
}

fn regs(o: *Writer, dt: DT) Writer.Error!void {
    try o.print(
        \\    .reg .pred %p<16>;
        \\    .reg .pred %pn;
        \\    .reg .b32 %r<64>;
        \\    .reg .b64 %rd<32>;
        \\    .reg .f64 %d<32>;
        \\    .reg .{s} %x<16>;
        \\
    , .{ptx.ty(dt)});
}

/// %rd(n) = %rd(base) + %r(idx) * size.
fn at(o: *Writer, dst: u32, base: u32, idx: []const u8, esize: u32) Writer.Error!void {
    try o.print("    mul.wide.u32 %rd{d}, {s}, {d};\n    add.u64 %rd{d}, %rd{d}, %rd{d};\n", .{ dst, idx, esize, dst, dst, base });
}

fn unMath(o: *Writer, dt: DT, comptime op: []const u8) Writer.Error!void {
    const m = ptx.mem(dt);
    const es = ptx.size(dt);
    try o.print(".visible .entry un_{s}_{s}(.param .u64 pa, .param .u64 po, .param .u32 pn)\n{{\n", .{ op, @tagName(dt) });
    try regs(o, dt);
    try o.writeAll("    ld.param.u64 %rd1, [pa];\n    ld.param.u64 %rd3, [po];\n    ld.param.u32 %r3, [pn];\n");
    try ptx.loopHead(o);
    try at(o, 5, 1, "%r1", es);
    try o.print("    ld.global.{s} %x1, [%rd5];\n", .{m});
    try toD(o, dt, "%d1", "%x1");
    if (std.mem.eql(u8, op, "exp")) {
        try o.writeAll("    call (%d2), exp64, (%d1);\n");
    } else if (std.mem.eql(u8, op, "log")) {
        try o.writeAll("    call (%d2), log64, (%d1);\n");
    } else if (std.mem.eql(u8, op, "tanh")) {
        try o.writeAll("    call (%d2), tanh64, (%d1);\n");
    } else if (std.mem.eql(u8, op, "sigmoid")) {
        try o.writeAll("    neg.f64 %d3, %d1;\n    call (%d4), exp64, (%d3);\n    add.rn.f64 %d4, %d4, 0d3FF0000000000000;\n    rcp.rn.f64 %d2, %d4;\n");
    } else {
        // gelu: 0.5 * x * (1.0 + tanh(0.7978845608028654 * (x + 0.044715 * x * x * x)))
        try geluCore(o);
        try o.writeAll("    add.rn.f64 %d7, %d6, 0d3FF0000000000000;\n    mul.rn.f64 %d8, %d1, 0d3FE0000000000000;\n    mul.rn.f64 %d2, %d8, %d7;\n");
    }
    try fromD(o, dt, "%x2", "%d2");
    try at(o, 6, 3, "%r1", es);
    try o.print("    st.global.{s} [%rd6], %x2;\n", .{m});
    try ptx.loopTail(o);
}

/// %d6 = tanh(0.7978845608028654 * (x + 0.044715 * x * x * x)) for x in %d1.
fn geluCore(o: *Writer) Writer.Error!void {
    try o.print(
        \\    mul.rn.f64 %d3, %d1, {s};
        \\    mul.rn.f64 %d3, %d3, %d1;
        \\    mul.rn.f64 %d3, %d3, %d1;
        \\    add.rn.f64 %d4, %d1, %d3;
        \\    mul.rn.f64 %d5, %d4, {s};
        \\    call (%d6), tanh64, (%d5);
        \\
    , .{ hex(0.044715), hex(0.7978845608028654) });
}

/// g * (0.5 * (1 + th) + 0.5 * x * (1 - th ** 2) * 0.7978845608028654 * (1 + 0.134145 * x * x)).
fn geluGrad(o: *Writer, dt: DT) Writer.Error!void {
    const m = ptx.mem(dt);
    const es = ptx.size(dt);
    try o.print(".visible .entry gelugrad_{s}(.param .u64 pg, .param .u64 pa, .param .u64 po, .param .u32 pn)\n{{\n", .{@tagName(dt)});
    try regs(o, dt);
    try o.writeAll("    ld.param.u64 %rd2, [pg];\n    ld.param.u64 %rd1, [pa];\n    ld.param.u64 %rd3, [po];\n    ld.param.u32 %r3, [pn];\n");
    try ptx.loopHead(o);
    try at(o, 5, 1, "%r1", es);
    try o.print("    ld.global.{s} %x1, [%rd5];\n", .{m});
    try at(o, 7, 2, "%r1", es);
    try o.print("    ld.global.{s} %x3, [%rd7];\n", .{m});
    try toD(o, dt, "%d1", "%x1");
    try toD(o, dt, "%d20", "%x3");
    try geluCore(o);
    try o.print(
        \\    add.rn.f64 %d7, %d6, 0d3FF0000000000000;
        \\    mul.rn.f64 %d7, %d7, 0d3FE0000000000000;
        \\    mul.rn.f64 %d8, %d1, 0d3FE0000000000000;
        \\    mul.rn.f64 %d9, %d6, %d6;
        \\    sub.rn.f64 %d9, 0d3FF0000000000000, %d9;
        \\    mul.rn.f64 %d8, %d8, %d9;
        \\    mul.rn.f64 %d8, %d8, {s};
        \\    mul.rn.f64 %d10, %d1, {s};
        \\    mul.rn.f64 %d10, %d10, %d1;
        \\    add.rn.f64 %d10, %d10, 0d3FF0000000000000;
        \\    mul.rn.f64 %d8, %d8, %d10;
        \\    add.rn.f64 %d7, %d7, %d8;
        \\    mul.rn.f64 %d2, %d20, %d7;
        \\
    , .{ hex(0.7978845608028654), hex(0.134145) });
    try fromD(o, dt, "%x2", "%d2");
    try at(o, 6, 3, "%r1", es);
    try o.print("    st.global.{s} [%rd6], %x2;\n", .{m});
    try ptx.loopTail(o);
}

/// `copy` reads the one input of each output (a count of 1): a strided
/// copy for `expand`, `transpose`, and the boxes of `slice`.
pub const Red = enum { sumt, sum, mean, max, min, copy };

/// The shape parameters of `red`: the kept axes (the output, row-major)
/// and the reduced axes, each with its size and its input stride.
pub const RedParams = extern struct {
    kd: [8]u32 = @splat(1),
    ks: [8]u32 = @splat(0),
    rd: [8]u32 = @splat(1),
    rs: [8]u32 = @splat(0),
};

fn reduce(o: *Writer, dt: DT, k: Red) Writer.Error!void {
    const t = ptx.ty(dt);
    const m = ptx.mem(dt);
    const es = ptx.size(dt);
    const int = dt == .i32;
    try o.print(
        \\.visible .entry red_{s}_{s}(.param .u64 pa, .param .u64 po, .param .u32 pn, .param .u32 pnk, .param .u32 pnr, .param .u32 pcount,
        \\    .param .align 4 .b8 pp[128])
        \\{{
        \\
    , .{ @tagName(k), @tagName(dt) });
    try regs(o, dt);
    try o.writeAll(
        \\    ld.param.u64 %rd1, [pa];
        \\    ld.param.u64 %rd3, [po];
        \\    ld.param.u32 %r3, [pn];
        \\    ld.param.u32 %r8, [pnk];
        \\    ld.param.u32 %r9, [pnr];
        \\    ld.param.u32 %r10, [pcount];
        \\
    );
    try ptx.loopHead(o);
    // %r11 = the input offset of the output %r1.
    try o.writeAll("    mov.u32 %r12, %r1;\n    mov.u32 %r11, 0;\n");
    var d: u32 = 8;
    while (d > 0) {
        d -= 1;
        try o.print(
            \\    setp.gt.u32 %p3, %r8, {d};
            \\    @%p3 ld.param.u32 %r13, [pp+{d}];
            \\    @%p3 ld.param.u32 %r14, [pp+{d}];
            \\    @%p3 rem.u32 %r16, %r12, %r13;
            \\    @%p3 div.u32 %r12, %r12, %r13;
            \\    @%p3 mad.lo.u32 %r11, %r16, %r14, %r11;
            \\
        , .{ d, d * 4, 32 + d * 4 });
    }
    // The accumulator: %d1 (f64), or %x1 (the dtype).
    const acc_d = !int and (k == .sum or k == .mean);
    if (acc_d) try o.writeAll("    mov.f64 %d1, 0d0000000000000000;\n") else try o.print("    mov.{s} %x1, {s};\n", .{ t, ptx.imm(dt, 0) });
    try o.writeAll("    mov.u32 %r20, 0;\nRLOOP:\n    setp.ge.u32 %p4, %r20, %r10;\n    @%p4 bra RDONE;\n    mov.u32 %r12, %r20;\n    mov.u32 %r21, %r11;\n");
    d = 8;
    while (d > 0) {
        d -= 1;
        try o.print(
            \\    setp.gt.u32 %p3, %r9, {d};
            \\    @%p3 ld.param.u32 %r13, [pp+{d}];
            \\    @%p3 ld.param.u32 %r14, [pp+{d}];
            \\    @%p3 rem.u32 %r16, %r12, %r13;
            \\    @%p3 div.u32 %r12, %r12, %r13;
            \\    @%p3 mad.lo.u32 %r21, %r16, %r14, %r21;
            \\
        , .{ d, 64 + d * 4, 96 + d * 4 });
    }
    try at(o, 5, 1, "%r21", es);
    try o.print("    ld.global.{s} %x2, [%rd5];\n", .{m});
    switch (k) {
        .sumt => try o.print("    add{s}.{s} %x1, %x1, %x2;\n", .{ if (int) "" else ".rn", t }),
        .sum, .mean => if (int) try o.writeAll("    add.s32 %x1, %x1, %x2;\n") else {
            try toD(o, dt, "%d2", "%x2");
            try o.writeAll("    add.rn.f64 %d1, %d1, %d2;\n");
        },
        .copy => try o.print("    mov.{s} %x1, %x2;\n", .{t}),
        .max, .min => try o.print(
            \\    setp.eq.u32 %p5, %r20, 0;
            \\    setp.{s}.{s} %p6, %x2, %x1;
            \\    or.pred %p6, %p6, %p5;
            \\    selp.{s} %x1, %x2, %x1, %p6;
            \\
        , .{ if (k == .max) "gt" else "lt", t, t }),
    }
    try o.writeAll("    add.u32 %r20, %r20, 1;\n    bra.uni RLOOP;\nRDONE:\n");
    if (k == .mean) {
        if (int) {
            try o.writeAll(
                \\    setp.eq.u32 %p7, %r10, 0;
                \\    @!%p7 cvt.s64.s32 %rd10, %x1;
                \\    @!%p7 cvt.u64.u32 %rd11, %r10;
                \\    @!%p7 div.s64 %rd10, %rd10, %rd11;
                \\    @!%p7 cvt.s32.s64 %x1, %rd10;
                \\
            );
        } else try o.writeAll("    setp.eq.u32 %p7, %r10, 0;\n    cvt.rn.f64.u32 %d3, %r10;\n    @!%p7 div.rn.f64 %d1, %d1, %d3;\n");
    }
    if (acc_d) try fromD(o, dt, "%x1", "%d1") else if (k != .copy) try ptx.plainNan(o, dt, "%x1");
    try at(o, 6, 3, "%r1", es);
    try o.print("    st.global.{s} [%rd6], %x1;\n", .{m});
    try ptx.loopTail(o);
}

const Row = enum { softmax, logsoftmax, layernorm, sum, mean };

/// A tree sum of %d(v) over the 256 threads of the block in `sd`. The
/// result is in %d(v) of each thread.
fn blockSum(o: *Writer, v: u32) Writer.Error!void {
    try o.print("    shl.b32 %r30, %r8, 3;\n    add.u32 %r31, %r30, %r40;\n    st.shared.f64 [%r31], %d{d};\n    bar.sync 0;\n", .{v});
    var s: u32 = 128;
    while (s > 0) : (s /= 2) {
        try o.print(
            \\    setp.lt.u32 %p10, %r8, {d};
            \\    @%p10 ld.shared.f64 %d30, [%r31];
            \\    @%p10 ld.shared.f64 %d31, [%r31+{d}];
            \\    @%p10 add.rn.f64 %d30, %d30, %d31;
            \\    @%p10 st.shared.f64 [%r31], %d30;
            \\    bar.sync 0;
            \\
        , .{ s, s * 8 });
    }
    try o.print("    ld.shared.f64 %d{d}, [%r40];\n    bar.sync 0;\n", .{v});
}

/// The entries of one launch of `copyn`.
pub const copy_batch = 160;

/// copyn: up to `copy_batch` copies in one launch. The table of the
/// copies is a parameter of the kernel, so no upload comes before it:
/// entry e at 24 e has the source, the destination, and the count of
/// 4-byte words, each a u64. Row %ctaid.y of the grid copies entry e,
/// and the blocks of the row stride its words.
fn copyN(o: *Writer) Writer.Error!void {
    try o.print(
        \\.visible .entry copyn(.param .align 8 .b8 ptab[{d}], .param .u32 pn)
        \\{{
        \\    .reg .pred %p<4>;
        \\    .reg .b32 %r<8>;
        \\    .reg .b64 %rd<16>;
        \\    ld.param.u32 %r1, [pn];
        \\    mov.u32 %r2, %ctaid.y;
        \\    setp.ge.u32 %p1, %r2, %r1;
        \\    @%p1 bra NDONE;
        \\    mov.u64 %rd1, ptab;
        \\    mul.wide.u32 %rd2, %r2, 24;
        \\    add.u64 %rd1, %rd1, %rd2;
        \\    ld.param.u64 %rd3, [%rd1];
        \\    ld.param.u64 %rd4, [%rd1+8];
        \\    ld.param.u64 %rd5, [%rd1+16];
        \\    cvta.to.global.u64 %rd3, %rd3;
        \\    cvta.to.global.u64 %rd4, %rd4;
        \\    mov.u32 %r3, %ctaid.x;
        \\    mov.u32 %r4, %ntid.x;
        \\    mov.u32 %r5, %tid.x;
        \\    mad.lo.u32 %r6, %r3, %r4, %r5;
        \\    cvt.u64.u32 %rd6, %r6;
        \\    mov.u32 %r7, %nctaid.x;
        \\    mul.wide.u32 %rd7, %r7, %r4;
        \\NLOOP:
        \\    setp.ge.u64 %p2, %rd6, %rd5;
        \\    @%p2 bra NDONE;
        \\    shl.b64 %rd8, %rd6, 2;
        \\    add.u64 %rd9, %rd3, %rd8;
        \\    ld.global.u32 %r1, [%rd9];
        \\    add.u64 %rd9, %rd4, %rd8;
        \\    st.global.u32 [%rd9], %r1;
        \\    add.u64 %rd6, %rd6, %rd7;
        \\    bra.uni NLOOP;
        \\NDONE:
        \\    ret;
        \\}}
        \\
        \\
    , .{24 * copy_batch});
}

/// lngrad_T: the gradient of layernorm with respect to X and xh, block
/// %ctaid.x for row r: the ops of `kernels.layernormGrad` in T, with each
/// sum in f64 in the tree of `blockSum`.
fn lnGrad(o: *Writer, dt: DT) Writer.Error!void {
    const t = ptx.ty(dt);
    const m = ptx.mem(dt);
    const es = ptx.size(dt);
    try o.print(".visible .entry lngrad_{s}(.param .u64 pa, .param .u64 pw, .param .u64 pg, .param .u64 pdx, .param .u64 pxh, .param .u32 pcols, .param .f64 peps)\n{{\n", .{@tagName(dt)});
    try regs(o, dt);
    try o.writeAll(
        \\    .shared .align 8 .b8 sd[2048];
        \\    ld.param.u64 %rd1, [pa];
        \\    ld.param.u64 %rd2, [pw];
        \\    ld.param.u64 %rd3, [pg];
        \\    ld.param.u64 %rd4, [pdx];
        \\    ld.param.u64 %rd9, [pxh];
        \\    ld.param.u32 %r3, [pcols];
        \\    ld.param.f64 %d20, [peps];
        \\    cvt.rn.f64.u32 %d21, %r3;
        \\    mov.u32 %r8, %tid.x;
        \\    mov.u32 %r40, sd;
        \\    mov.u32 %r9, %ctaid.x;
        \\    mul.wide.u32 %rd10, %r9, %r3;
        \\
    );
    try o.print("    shl.b64 %rd10, %rd10, {d};\n    add.u64 %rd1, %rd1, %rd10;\n    add.u64 %rd3, %rd3, %rd10;\n    add.u64 %rd4, %rd4, %rd10;\n    add.u64 %rd9, %rd9, %rd10;\n", .{std.math.log2_int(u32, es)});
    try fromD(o, dt, "%x10", "%d20");
    const Loop = struct {
        fn head(out: *Writer, comptime name: []const u8) Writer.Error!void {
            try out.writeAll("    mov.u32 %r1, %r8;\n" ++ name ++ ":\n    setp.ge.u32 %p1, %r1, %r3;\n    @%p1 bra " ++ name ++ "_END;\n");
        }
        fn tail(out: *Writer, comptime name: []const u8) Writer.Error!void {
            try out.writeAll("    add.u32 %r1, %r1, 256;\n    bra.uni " ++ name ++ ";\n" ++ name ++ "_END:\n");
        }
    };
    // mu = T(sum x / n)
    try o.writeAll("    mov.f64 %d1, 0d0000000000000000;\n");
    try Loop.head(o, "GA");
    try at(o, 5, 1, "%r1", es);
    try o.print("    ld.global.{s} %x1, [%rd5];\n", .{m});
    try toD(o, dt, "%d2", "%x1");
    try o.writeAll("    add.rn.f64 %d1, %d1, %d2;\n");
    try Loop.tail(o, "GA");
    try blockSum(o, 1);
    try o.writeAll("    div.rn.f64 %d1, %d1, %d21;\n");
    try fromD(o, dt, "%x5", "%d1");
    // v = T(sum T(c c) / n), rs = T(1 / T(sqrt(T(v + eps))))
    try o.writeAll("    mov.f64 %d3, 0d0000000000000000;\n");
    try Loop.head(o, "GB");
    try at(o, 5, 1, "%r1", es);
    try o.print("    ld.global.{s} %x1, [%rd5];\n    sub.rn.{s} %x2, %x1, %x5;\n    mul.rn.{s} %x3, %x2, %x2;\n", .{ m, t, t });
    try toD(o, dt, "%d2", "%x3");
    try o.writeAll("    add.rn.f64 %d3, %d3, %d2;\n");
    try Loop.tail(o, "GB");
    try blockSum(o, 3);
    try o.writeAll("    div.rn.f64 %d3, %d3, %d21;\n");
    try fromD(o, dt, "%x6", "%d3");
    try o.print("    add.rn.{s} %x6, %x6, %x10;\n    sqrt.rn.{s} %x6, %x6;\n    div.rn.{s} %x7, {s}, %x6;\n", .{ t, t, t, ptx.imm(dt, 1) });
    // xh = T(c rs) to pxh, gh = T(g w), s1 = sum gh, s2 = sum T(gh xh)
    try o.writeAll("    mov.f64 %d6, 0d0000000000000000;\n    mov.f64 %d7, 0d0000000000000000;\n");
    try Loop.head(o, "GC");
    try at(o, 5, 1, "%r1", es);
    try at(o, 6, 2, "%r1", es);
    try at(o, 7, 3, "%r1", es);
    try at(o, 8, 9, "%r1", es);
    try o.print(
        \\    ld.global.{s} %x1, [%rd5];
        \\    ld.global.{s} %x2, [%rd6];
        \\    ld.global.{s} %x3, [%rd7];
        \\    sub.rn.{s} %x1, %x1, %x5;
        \\    mul.rn.{s} %x1, %x1, %x7;
        \\    st.global.{s} [%rd8], %x1;
        \\    mul.rn.{s} %x4, %x3, %x2;
        \\    mul.rn.{s} %x8, %x4, %x1;
        \\
    , .{ m, m, m, t, t, m, t, t });
    try toD(o, dt, "%d2", "%x4");
    try o.writeAll("    add.rn.f64 %d6, %d6, %d2;\n");
    try toD(o, dt, "%d2", "%x8");
    try o.writeAll("    add.rn.f64 %d7, %d7, %d2;\n");
    try Loop.tail(o, "GC");
    try blockSum(o, 6);
    try blockSum(o, 7);
    try o.writeAll("    div.rn.f64 %d6, %d6, %d21;\n    div.rn.f64 %d7, %d7, %d21;\n");
    try fromD(o, dt, "%x11", "%d6");
    try fromD(o, dt, "%x12", "%d7");
    // dx = T(rs T(T(gh - m1) - T(xh m2)))
    try Loop.head(o, "GD");
    try at(o, 6, 2, "%r1", es);
    try at(o, 7, 3, "%r1", es);
    try at(o, 8, 9, "%r1", es);
    try at(o, 11, 4, "%r1", es);
    try o.print(
        \\    ld.global.{s} %x2, [%rd6];
        \\    ld.global.{s} %x3, [%rd7];
        \\    ld.global.{s} %x1, [%rd8];
        \\    mul.rn.{s} %x4, %x3, %x2;
        \\    sub.rn.{s} %x4, %x4, %x11;
        \\    mul.rn.{s} %x8, %x1, %x12;
        \\    sub.rn.{s} %x4, %x4, %x8;
        \\    mul.rn.{s} %x4, %x7, %x4;
        \\
    , .{ m, m, m, t, t, t, t, t });
    try ptx.plainNan(o, dt, "%x4");
    try o.print("    st.global.{s} [%rd11], %x4;\n", .{m});
    try Loop.tail(o, "GD");
    try o.writeAll("    ret;\n}\n\n");
}

/// softmax, logsoftmax, and layernorm: block %ctaid.x has row r. The
/// threads stride the row by 256.
fn rowKernel(o: *Writer, dt: DT, comptime k: Row) Writer.Error!void {
    const t = ptx.ty(dt);
    const m = ptx.mem(dt);
    const es = ptx.size(dt);
    if (k == .layernorm) {
        try o.print(".visible .entry layernorm_{s}(.param .u64 pa, .param .u64 pw, .param .u64 pb, .param .u64 po, .param .u32 pcols, .param .f64 peps)\n{{\n", .{@tagName(dt)});
    } else if (k == .sum or k == .mean) {
        try o.print(".visible .entry row{s}_{s}(.param .u64 pa, .param .u64 po, .param .u32 pcols)\n{{\n", .{ @tagName(k), @tagName(dt) });
    } else {
        try o.print(".visible .entry {s}_{s}(.param .u64 pa, .param .u64 po, .param .u32 pcols)\n{{\n", .{ @tagName(k), @tagName(dt) });
    }
    try regs(o, dt);
    try o.writeAll(
        \\    .shared .align 8 .b8 sd[2048];
        \\    ld.param.u64 %rd1, [pa];
        \\    ld.param.u64 %rd3, [po];
        \\    ld.param.u32 %r3, [pcols];
        \\    mov.u32 %r8, %tid.x;
        \\    mov.u32 %r40, sd;
        \\    mov.u32 %r9, %ctaid.x;
        \\    mul.wide.u32 %rd10, %r9, %r3;
        \\
    );
    try o.print("    shl.b64 %rd10, %rd10, {d};\n    add.u64 %rd1, %rd1, %rd10;\n", .{std.math.log2_int(u32, es)});
    if (k == .sum or k == .mean) {
        try o.print("    mul.wide.u32 %rd11, %r9, {d};\n    add.u64 %rd3, %rd3, %rd11;\n", .{es});
    } else try o.writeAll("    add.u64 %rd3, %rd3, %rd10;\n");
    // A loop over the columns of this thread: label L, body, with %r1 the column.
    const Loop = struct {
        fn head(out: *Writer, comptime name: []const u8) Writer.Error!void {
            try out.writeAll("    mov.u32 %r1, %r8;\n" ++ name ++ ":\n    setp.ge.u32 %p1, %r1, %r3;\n    @%p1 bra " ++ name ++ "_END;\n");
        }
        fn tail(out: *Writer, comptime name: []const u8) Writer.Error!void {
            try out.writeAll("    add.u32 %r1, %r1, 256;\n    bra.uni " ++ name ++ ";\n" ++ name ++ "_END:\n");
        }
    };
    if (k == .sum or k == .mean) {
        try o.writeAll("    mov.f64 %d1, 0d0000000000000000;\n");
        try Loop.head(o, "LA");
        try at(o, 5, 1, "%r1", es);
        try o.print("    ld.global.{s} %x1, [%rd5];\n", .{m});
        try toD(o, dt, "%d2", "%x1");
        try o.writeAll("    add.rn.f64 %d1, %d1, %d2;\n");
        try Loop.tail(o, "LA");
        try blockSum(o, 1);
        if (k == .mean) try o.writeAll("    cvt.rn.f64.u32 %d21, %r3;\n    div.rn.f64 %d1, %d1, %d21;\n");
        try fromD(o, dt, "%x1", "%d1");
        try o.print("    setp.eq.u32 %p2, %r8, 0;\n    @%p2 st.global.{s} [%rd3], %x1;\n    ret;\n}}\n\n", .{m});
        return;
    }
    if (k == .layernorm) {
        try o.writeAll("    ld.param.u64 %rd2, [pw];\n    ld.param.u64 %rd4, [pb];\n    ld.param.f64 %d20, [peps];\n    cvt.rn.f64.u32 %d21, %r3;\n");
        // mu = T(sum x / d)
        try o.writeAll("    mov.f64 %d1, 0d0000000000000000;\n");
        try Loop.head(o, "LA");
        try at(o, 5, 1, "%r1", es);
        try o.print("    ld.global.{s} %x1, [%rd5];\n", .{m});
        try toD(o, dt, "%d2", "%x1");
        try o.writeAll("    add.rn.f64 %d1, %d1, %d2;\n");
        try Loop.tail(o, "LA");
        try blockSum(o, 1);
        try o.writeAll("    div.rn.f64 %d1, %d1, %d21;\n");
        try fromD(o, dt, "%x5", "%d1");
        // c = x - mu (stored), q = sum T(c * c) in f64
        try o.writeAll("    mov.f64 %d3, 0d0000000000000000;\n");
        try Loop.head(o, "LB");
        try at(o, 5, 1, "%r1", es);
        try o.print("    ld.global.{s} %x1, [%rd5];\n    sub.rn.{s} %x2, %x1, %x5;\n", .{ m, t });
        try at(o, 6, 3, "%r1", es);
        try o.print("    st.global.{s} [%rd6], %x2;\n    mul.rn.{s} %x3, %x2, %x2;\n", .{ m, t });
        try toD(o, dt, "%d2", "%x3");
        try o.writeAll("    add.rn.f64 %d3, %d3, %d2;\n");
        try Loop.tail(o, "LB");
        try blockSum(o, 3);
        // v = T(q / d), f = T(1 / sqrt(v + eps))
        try o.writeAll("    div.rn.f64 %d3, %d3, %d21;\n");
        try fromD(o, dt, "%x6", "%d3");
        try toD(o, dt, "%d4", "%x6");
        try o.writeAll("    add.rn.f64 %d4, %d4, %d20;\n    sqrt.rn.f64 %d4, %d4;\n    rcp.rn.f64 %d4, %d4;\n");
        try fromD(o, dt, "%x7", "%d4");
        try Loop.head(o, "LC");
        try at(o, 6, 3, "%r1", es);
        try at(o, 7, 2, "%r1", es);
        try at(o, 8, 4, "%r1", es);
        try o.print(
            \\    ld.global.{s} %x2, [%rd6];
            \\    ld.global.{s} %x3, [%rd7];
            \\    ld.global.{s} %x4, [%rd8];
            \\    mul.rn.{s} %x2, %x2, %x7;
            \\    mul.rn.{s} %x2, %x2, %x3;
            \\    add.rn.{s} %x2, %x2, %x4;
            \\
        , .{ m, m, m, t, t, t });
        try ptx.plainNan(o, dt, "%x2");
        try o.print("    st.global.{s} [%rd6], %x2;\n", .{m});
        try Loop.tail(o, "LC");
        try o.writeAll("    ret;\n}\n\n");
        return;
    }
    // The max of the row: each thread from its first column, then a tree.
    try o.writeAll("    mov.f64 %d1, 0dFFF0000000000000;\n");
    try Loop.head(o, "LA");
    try at(o, 5, 1, "%r1", es);
    try o.print("    ld.global.{s} %x1, [%rd5];\n", .{m});
    try toD(o, dt, "%d2", "%x1");
    try o.writeAll("    setp.gt.f64 %p2, %d2, %d1;\n    selp.f64 %d1, %d2, %d1, %p2;\n");
    try Loop.tail(o, "LA");
    try o.writeAll("    shl.b32 %r30, %r8, 3;\n    add.u32 %r31, %r30, %r40;\n    st.shared.f64 [%r31], %d1;\n    bar.sync 0;\n");
    var s: u32 = 128;
    while (s > 0) : (s /= 2) {
        try o.print(
            \\    setp.lt.u32 %p10, %r8, {d};
            \\    @%p10 ld.shared.f64 %d30, [%r31];
            \\    @%p10 ld.shared.f64 %d31, [%r31+{d}];
            \\    @%p10 max.f64 %d30, %d30, %d31;
            \\    @%p10 st.shared.f64 [%r31], %d30;
            \\    bar.sync 0;
            \\
        , .{ s, s * 8 });
    }
    try o.writeAll("    ld.shared.f64 %d1, [%r40];\n    bar.sync 0;\n");
    try fromD(o, dt, "%x5", "%d1");
    // e = T(exp(T(x - m))) to the output, s = sum e in f64.
    try o.writeAll("    mov.f64 %d3, 0d0000000000000000;\n");
    try Loop.head(o, "LB");
    try at(o, 5, 1, "%r1", es);
    try o.print("    ld.global.{s} %x1, [%rd5];\n    sub.rn.{s} %x2, %x1, %x5;\n", .{ m, t });
    try toD(o, dt, "%d2", "%x2");
    try o.writeAll("    call (%d4), exp64, (%d2);\n");
    try fromD(o, dt, "%x3", "%d4");
    try toD(o, dt, "%d4", "%x3");
    try o.writeAll("    add.rn.f64 %d3, %d3, %d4;\n");
    if (k == .softmax) {
        try at(o, 6, 3, "%r1", es);
        try o.print("    st.global.{s} [%rd6], %x3;\n", .{m});
    }
    try Loop.tail(o, "LB");
    try blockSum(o, 3);
    try fromD(o, dt, "%x6", "%d3");
    if (k == .logsoftmax) {
        try toD(o, dt, "%d5", "%x6");
        try o.writeAll("    call (%d6), log64, (%d5);\n");
        try fromD(o, dt, "%x7", "%d6");
    }
    try Loop.head(o, "LC");
    try at(o, 6, 3, "%r1", es);
    if (k == .softmax) {
        try o.print("    ld.global.{s} %x2, [%rd6];\n    div.rn.{s} %x2, %x2, %x6;\n", .{ m, t });
    } else {
        try at(o, 5, 1, "%r1", es);
        try o.print("    ld.global.{s} %x1, [%rd5];\n    sub.rn.{s} %x2, %x1, %x5;\n    sub.rn.{s} %x2, %x2, %x7;\n", .{ m, t, t });
    }
    try ptx.plainNan(o, dt, "%x2");
    try o.print("    st.global.{s} [%rd6], %x2;\n", .{m});
    try Loop.tail(o, "LC");
    try o.writeAll("    ret;\n}\n\n");
}

/// pick: o[r] = a[r * cols + idx[r]].
fn pick(o: *Writer, dt: DT) Writer.Error!void {
    const m = ptx.mem(dt);
    const es = ptx.size(dt);
    try o.print(".visible .entry pick_{s}(.param .u64 pa, .param .u64 pi, .param .u64 po, .param .u32 pn, .param .u32 pcols)\n{{\n", .{@tagName(dt)});
    try regs(o, dt);
    try o.writeAll("    ld.param.u64 %rd1, [pa];\n    ld.param.u64 %rd2, [pi];\n    ld.param.u64 %rd3, [po];\n    ld.param.u32 %r3, [pn];\n    ld.param.u32 %r9, [pcols];\n");
    try ptx.loopHead(o);
    try at(o, 5, 2, "%r1", 4);
    try o.writeAll("    ld.global.u32 %r10, [%rd5];\n    mad.lo.u32 %r11, %r1, %r9, %r10;\n");
    try at(o, 6, 1, "%r11", es);
    try o.print("    ld.global.{s} %x1, [%rd6];\n", .{m});
    try at(o, 7, 3, "%r1", es);
    try o.print("    st.global.{s} [%rd7], %x1;\n", .{m});
    try ptx.loopTail(o);
}

/// The sum of the rows of an R by C tensor, with the bits of
/// `kernels.sumto`: each column adds its rows in rising order in the
/// dtype from +0. Block b has the 8 columns from 8 b. Its 256 threads load
/// a tile of 128 rows by 8 columns into shared memory (4 loads each, so
/// many loads of many blocks are in flight), then the 8 threads of the
/// first warp add the 128 rows of their column in order. A row or a
/// column past the end loads nothing and adds nothing.
fn colsum(o: *Writer, dt: DT) Writer.Error!void {
    const t = ptx.ty(dt);
    const m = ptx.mem(dt);
    const es = ptx.size(dt);
    const zero = if (dt == .f64) "0d0000000000000000" else "0f00000000";
    try o.print(
        \\.visible .entry colsum_{s}(.param .u64 pa, .param .u64 po, .param .u32 prows, .param .u32 pcols)
        \\{{
        \\    .reg .pred %p<8>;
        \\    .reg .b32 %r<32>;
        \\    .reg .b64 %rd<16>;
        \\    .reg .{s} %v<4>;
        \\    .reg .{s} %acc;
        \\    .shared .align 8 .b8 tile[{d}];
        \\    ld.param.u64 %rd1, [pa];
        \\    ld.param.u64 %rd2, [po];
        \\    ld.param.u32 %r1, [prows];
        \\    ld.param.u32 %r2, [pcols];
        \\    cvta.to.global.u64 %rd1, %rd1;
        \\    cvta.to.global.u64 %rd2, %rd2;
        \\    mov.u32 %r3, %ctaid.x;
        \\    mov.u32 %r5, %tid.x;
        \\    shl.b32 %r6, %r3, 3;
        \\    and.b32 %r7, %r5, 7;
        \\    shr.u32 %r8, %r5, 3;
        \\    add.u32 %r9, %r6, %r7;
        \\    setp.lt.u32 %p6, %r9, %r2;
        \\    mov.u32 %r20, tile;
        \\    mov.{s} %acc, {s};
        \\    mov.u32 %r10, 0;
        \\CTILE:
        \\    setp.ge.u32 %p0, %r10, %r1;
        \\    @%p0 bra CEND;
        \\
    , .{ @tagName(dt), t, t, 128 * 8 * es, t, zero });
    // 4 loads: rows r10 + r8 + 32 q, column r9.
    for (0..4) |q| {
        try o.print(
            \\    add.u32 %r11, %r10, %r8;
            \\    add.u32 %r11, %r11, {d};
            \\    setp.lt.u32 %p1, %r11, %r1;
            \\    and.pred %p1, %p1, %p6;
            \\    mov.{s} %v{d}, {s};
            \\    mul.wide.u32 %rd3, %r11, %r2;
            \\    cvt.u64.u32 %rd4, %r9;
            \\    add.u64 %rd3, %rd3, %rd4;
            \\    shl.b64 %rd3, %rd3, {d};
            \\    add.u64 %rd3, %rd1, %rd3;
            \\    @%p1 ld.global.{s} %v{d}, [%rd3];
            \\    add.u32 %r12, %r8, {d};
            \\    shl.b32 %r12, %r12, 3;
            \\    add.u32 %r12, %r12, %r7;
            \\    shl.b32 %r12, %r12, {d};
            \\    add.u32 %r12, %r12, %r20;
            \\    st.shared.{s} [%r12], %v{d};
            \\
        , .{ 32 * q, t, q, zero, std.math.log2_int(u32, es), m, q, 32 * q, std.math.log2_int(u32, es), m, q });
    }
    try o.print(
        \\    bar.sync 0;
        \\    setp.ge.u32 %p2, %r5, 8;
        \\    @%p2 bra CNEXT;
        \\    sub.u32 %r13, %r1, %r10;
        \\    min.u32 %r13, %r13, 128;
        \\    shl.b32 %r14, %r5, {d};
        \\    add.u32 %r14, %r14, %r20;
        \\    mov.u32 %r15, 0;
        \\CADD:
        \\    setp.ge.u32 %p3, %r15, %r13;
        \\    @%p3 bra CNEXT;
        \\    ld.shared.{s} %v0, [%r14];
        \\    add.rn.{s} %acc, %acc, %v0;
        \\    add.u32 %r14, %r14, {d};
        \\    add.u32 %r15, %r15, 1;
        \\    bra CADD;
        \\CNEXT:
        \\    bar.sync 0;
        \\    add.u32 %r10, %r10, 128;
        \\    bra CTILE;
        \\CEND:
        \\    setp.lt.u32 %p4, %r5, 8;
        \\    and.pred %p4, %p4, %p6;
        \\    @!%p4 bra CDONE;
        \\    mul.wide.u32 %rd5, %r9, {d};
        \\    add.u64 %rd5, %rd2, %rd5;
        \\    st.global.{s} [%rd5], %acc;
        \\CDONE:
        \\    ret;
        \\}}
        \\
        \\
    , .{ std.math.log2_int(u32, es), m, t, 8 * es, es, m });
}

/// unpick on a zero output: o[r * cols + idx[r]] = g[r].
fn unpick(o: *Writer, dt: DT) Writer.Error!void {
    const m = ptx.mem(dt);
    const es = ptx.size(dt);
    try o.print(".visible .entry unpick_{s}(.param .u64 pa, .param .u64 pi, .param .u64 po, .param .u32 pn, .param .u32 pcols)\n{{\n", .{@tagName(dt)});
    try regs(o, dt);
    try o.writeAll("    ld.param.u64 %rd1, [pa];\n    ld.param.u64 %rd2, [pi];\n    ld.param.u64 %rd3, [po];\n    ld.param.u32 %r3, [pn];\n    ld.param.u32 %r9, [pcols];\n");
    try ptx.loopHead(o);
    try at(o, 5, 2, "%r1", 4);
    try o.writeAll("    ld.global.u32 %r10, [%rd5];\n    mad.lo.u32 %r11, %r1, %r9, %r10;\n");
    try at(o, 6, 1, "%r1", es);
    try o.print("    ld.global.{s} %x1, [%rd6];\n", .{m});
    try at(o, 7, 3, "%r11", es);
    try o.print("    st.global.{s} [%rd7], %x1;\n", .{m});
    try ptx.loopTail(o);
}

/// onehot on a zero output: o[r * classes + idx[r]] = 1.
fn onehot(o: *Writer, dt: DT) Writer.Error!void {
    const m = ptx.mem(dt);
    const es = ptx.size(dt);
    try o.print(".visible .entry onehot_{s}(.param .u64 pi, .param .u64 po, .param .u32 pn, .param .u32 pcols)\n{{\n", .{@tagName(dt)});
    try regs(o, dt);
    try o.writeAll("    ld.param.u64 %rd2, [pi];\n    ld.param.u64 %rd3, [po];\n    ld.param.u32 %r3, [pn];\n    ld.param.u32 %r9, [pcols];\n");
    try ptx.loopHead(o);
    try at(o, 5, 2, "%r1", 4);
    // An index outside 0..cols-1 (only from an index on the GPU in a
    // capture, which the host can not check) writes nothing.
    try o.writeAll("    ld.global.u32 %r10, [%rd5];\n    setp.lt.u32 %p2, %r10, %r9;\n    mad.lo.u32 %r11, %r1, %r9, %r10;\n");
    try at(o, 7, 3, "%r11", es);
    try o.print("    mov.{s} %x1, {s};\n    @%p2 st.global.{s} [%rd7], %x1;\n", .{ ptx.ty(dt), ptx.imm(dt, 1), m });
    try ptx.loopTail(o);
}

/// gather: o[e] = a[idx[e / cols] * cols + e % cols].
fn gather(o: *Writer, dt: DT) Writer.Error!void {
    const m = ptx.mem(dt);
    const es = ptx.size(dt);
    try o.print(".visible .entry gather_{s}(.param .u64 pa, .param .u64 pi, .param .u64 po, .param .u32 pn, .param .u32 pcols)\n{{\n", .{@tagName(dt)});
    try regs(o, dt);
    try o.writeAll("    ld.param.u64 %rd1, [pa];\n    ld.param.u64 %rd2, [pi];\n    ld.param.u64 %rd3, [po];\n    ld.param.u32 %r3, [pn];\n    ld.param.u32 %r9, [pcols];\n");
    try ptx.loopHead(o);
    try o.writeAll("    div.u32 %r12, %r1, %r9;\n    rem.u32 %r13, %r1, %r9;\n");
    try at(o, 5, 2, "%r12", 4);
    try o.writeAll("    ld.global.u32 %r10, [%rd5];\n    mul.wide.u32 %rd8, %r10, %r9;\n    cvt.u64.u32 %rd9, %r13;\n    add.u64 %rd8, %rd8, %rd9;\n");
    try o.print("    shl.b64 %rd8, %rd8, {d};\n    add.u64 %rd8, %rd8, %rd1;\n    ld.global.{s} %x1, [%rd8];\n", .{ std.math.log2_int(u32, es), m });
    try at(o, 7, 3, "%r1", es);
    try o.print("    st.global.{s} [%rd7], %x1;\n", .{m});
    try ptx.loopTail(o);
}

/// ungather: o[r, c] = the sum in the dtype, from 0, of g[list[k], c]
/// for k in start[r] .. start[r + 1].
fn ungather(o: *Writer, dt: DT) Writer.Error!void {
    const t = ptx.ty(dt);
    const m = ptx.mem(dt);
    const es = ptx.size(dt);
    const int = dt == .i32;
    try o.print(".visible .entry ungather_{s}(.param .u64 pg, .param .u64 ps, .param .u64 pl, .param .u64 po, .param .u32 pn, .param .u32 pcols)\n{{\n", .{@tagName(dt)});
    try regs(o, dt);
    try o.writeAll("    ld.param.u64 %rd1, [pg];\n    ld.param.u64 %rd2, [ps];\n    ld.param.u64 %rd4, [pl];\n    ld.param.u64 %rd3, [po];\n    ld.param.u32 %r3, [pn];\n    ld.param.u32 %r9, [pcols];\n");
    try ptx.loopHead(o);
    try o.writeAll("    div.u32 %r12, %r1, %r9;\n    rem.u32 %r13, %r1, %r9;\n");
    try at(o, 5, 2, "%r12", 4);
    try o.print("    ld.global.u32 %r14, [%rd5];\n    ld.global.u32 %r15, [%rd5+4];\n    mov.{s} %x1, {s};\n", .{ t, ptx.imm(dt, 0) });
    try o.writeAll("UG:\n    setp.ge.u32 %p4, %r14, %r15;\n    @%p4 bra UG_END;\n");
    try at(o, 6, 4, "%r14", 4);
    try o.writeAll("    ld.global.u32 %r16, [%rd6];\n    mad.lo.u32 %r17, %r16, %r9, %r13;\n");
    try at(o, 7, 1, "%r17", es);
    try o.print("    ld.global.{s} %x2, [%rd7];\n    add{s}.{s} %x1, %x1, %x2;\n", .{ m, if (int) "" else ".rn", t });
    try o.writeAll("    add.u32 %r14, %r14, 1;\n    bra.uni UG;\nUG_END:\n");
    try ptx.plainNan(o, dt, "%x1");
    try at(o, 8, 3, "%r1", es);
    try o.print("    st.global.{s} [%rd8], %x1;\n", .{m});
    try ptx.loopTail(o);
}

/// The f64 options of `adam`: lr, b1, b2, eps, decay, c1, c2.
/// adam_T takes its 7 f64 (lr, beta1, beta2, eps, decay, and the two
/// bias corrections) as a parameter; adamd_T reads them from the device
/// address pf, where `adamf` wrote them, for a graph whose step changes.
fn adam(o: *Writer, dt: DT, dev: bool) Writer.Error!void {
    const m = ptx.mem(dt);
    const es = ptx.size(dt);
    if (dev) {
        try o.print(".visible .entry adamd_{s}(.param .u64 pp, .param .u64 pg, .param .u64 pm, .param .u64 pv, .param .u64 ppo, .param .u64 pmo, .param .u64 pvo, .param .u32 pn, .param .u64 pf)\n{{\n", .{@tagName(dt)});
    } else {
        try o.print(".visible .entry adam_{s}(.param .u64 pp, .param .u64 pg, .param .u64 pm, .param .u64 pv, .param .u64 ppo, .param .u64 pmo, .param .u64 pvo, .param .u32 pn, .param .align 8 .b8 pf[56])\n{{\n", .{@tagName(dt)});
    }
    try regs(o, dt);
    try o.writeAll(
        \\    ld.param.u64 %rd10, [pp];
        \\    ld.param.u64 %rd11, [pg];
        \\    ld.param.u64 %rd12, [pm];
        \\    ld.param.u64 %rd13, [pv];
        \\    ld.param.u64 %rd14, [ppo];
        \\    ld.param.u64 %rd15, [pmo];
        \\    ld.param.u64 %rd16, [pvo];
        \\    ld.param.u32 %r3, [pn];
        \\
    );
    if (dev) {
        try o.writeAll("    ld.param.u64 %rd17, [pf];\n    cvta.to.global.u64 %rd17, %rd17;\n");
        inline for (0..7) |k| try o.print("    ld.global.f64 %d{d}, [%rd17+{d}];\n", .{ 20 + k, 8 * k });
    } else {
        inline for (0..7) |k| try o.print("    ld.param.f64 %d{d}, [pf+{d}];\n", .{ 20 + k, 8 * k });
    }
    try o.writeAll(
        \\    sub.rn.f64 %d27, 0d3FF0000000000000, %d21;
        \\    sub.rn.f64 %d28, 0d3FF0000000000000, %d22;
        \\    mul.rn.f64 %d29, %d20, %d24;
        \\
    );
    try ptx.loopHead(o);
    try o.print("    mul.wide.u32 %rd5, %r1, {d};\n", .{es});
    inline for (.{ .{ 10, 1 }, .{ 11, 2 }, .{ 12, 3 }, .{ 13, 4 } }) |pr| {
        try o.print("    add.u64 %rd6, %rd{d}, %rd5;\n    ld.global.{s} %x{d}, [%rd6];\n", .{ pr[0], m, pr[1] });
        try toD(o, dt, std.fmt.comptimePrint("%d{d}", .{pr[1]}), std.fmt.comptimePrint("%x{d}", .{pr[1]}));
    }
    // d1 p, d2 g, d3 m, d4 v
    try o.writeAll(
        \\    mul.rn.f64 %d5, %d21, %d3;
        \\    mul.rn.f64 %d6, %d27, %d2;
        \\    add.rn.f64 %d5, %d5, %d6;
        \\    mul.rn.f64 %d7, %d22, %d4;
        \\    mul.rn.f64 %d8, %d2, %d2;
        \\    mul.rn.f64 %d8, %d28, %d8;
        \\    add.rn.f64 %d7, %d7, %d8;
        \\
    );
    try fromD(o, dt, "%x5", "%d5");
    try fromD(o, dt, "%x6", "%d7");
    try toD(o, dt, "%d5", "%x5");
    try toD(o, dt, "%d7", "%x6");
    try o.writeAll(
        \\    mul.rn.f64 %d9, %d5, %d25;
        \\    mul.rn.f64 %d9, %d20, %d9;
        \\    mul.rn.f64 %d10, %d7, %d26;
        \\    sqrt.rn.f64 %d10, %d10;
        \\    add.rn.f64 %d10, %d10, %d23;
        \\    div.rn.f64 %d9, %d9, %d10;
        \\    mul.rn.f64 %d11, %d29, %d1;
        \\    sub.rn.f64 %d11, %d1, %d11;
        \\    sub.rn.f64 %d11, %d11, %d9;
        \\
    );
    try fromD(o, dt, "%x7", "%d11");
    try o.print(
        \\    add.u64 %rd6, %rd14, %rd5;
        \\    st.global.{s} [%rd6], %x7;
        \\    add.u64 %rd6, %rd15, %rd5;
        \\    st.global.{s} [%rd6], %x5;
        \\    add.u64 %rd6, %rd16, %rd5;
        \\    st.global.{s} [%rd6], %x6;
        \\
    , .{ m, m, m });
    try ptx.loopTail(o);
}

/// cast_F_T: each element converted as `kernels.cast` does: f32 to f64
/// exact, f64 to f32 and i32 to a float rounded to nearest even, and a
/// NaN made the NaN of `std.math.nan` (`Tensor.plainNans`).
fn castKernel(o: *Writer, f: DT, t: DT) Writer.Error!void {
    try o.print(".visible .entry cast_{s}_{s}(.param .u64 pa, .param .u64 po, .param .u32 pn)\n{{\n", .{ @tagName(f), @tagName(t) });
    try regs(o, .f64);
    try o.writeAll("    .reg .f32 %f<4>;\n    ld.param.u64 %rd1, [pa];\n    ld.param.u64 %rd3, [po];\n    ld.param.u32 %r3, [pn];\n");
    try ptx.loopHead(o);
    try at(o, 5, 1, "%r1", ptx.size(f));
    try at(o, 7, 3, "%r1", ptx.size(t));
    switch (f) {
        .f32 => try o.writeAll("    ld.global.f32 %f1, [%rd5];\n    cvt.f64.f32 %d1, %f1;\n    testp.notanumber.f64 %p2, %d1;\n    @%p2 mov.f64 %d1, 0d7FF8000000000000;\n    st.global.f64 [%rd7], %d1;\n"),
        .f64 => try o.writeAll("    ld.global.f64 %d1, [%rd5];\n    cvt.rn.f32.f64 %f1, %d1;\n    testp.notanumber.f32 %p2, %f1;\n    @%p2 mov.f32 %f1, 0f7FC00000;\n    st.global.f32 [%rd7], %f1;\n"),
        .i32 => if (t == .f32)
            try o.writeAll("    ld.global.s32 %r10, [%rd5];\n    cvt.rn.f32.s32 %f1, %r10;\n    st.global.f32 [%rd7], %f1;\n")
        else
            try o.writeAll("    ld.global.s32 %r10, [%rd5];\n    cvt.rn.f64.s32 %d1, %r10;\n    st.global.f64 [%rd7], %d1;\n"),
    }
    try ptx.loopTail(o);
}

/// adamf: one thread writes the 7 f64 of adamd at pout: lr (pf[0], or
/// the tensor at plr: plrdt 1 f32, 2 f64), beta1, beta2, eps, decay, and
/// 1 / (1 - beta^t) for each beta, with t the i32 at pstep (or pstepc
/// when pstep is 0). beta^t follows `std.math.pow` of an integer power:
/// the squares of the significand of frexp, each `.rn`, with the
/// exponent apart, and a scale at the end. A power below 2^-1000 gives 0,
/// as 1 - p is then 1 in f64 for each p of that size.
fn adamf(o: *Writer) Writer.Error!void {
    try o.writeAll(
        \\.visible .entry adamf(.param .u64 pout, .param .u64 plr, .param .u32 plrdt, .param .u64 pstep, .param .u32 pstepc, .param .align 8 .b8 pf[40])
        \\{
        \\    .reg .pred %p<8>;
        \\    .reg .b32 %r<24>;
        \\    .reg .b64 %rd<16>;
        \\    .reg .f64 %d<24>;
        \\    .reg .f32 %f1;
        \\    ld.param.u64 %rd1, [pout];
        \\    ld.param.u64 %rd2, [plr];
        \\    ld.param.u32 %r1, [plrdt];
        \\    ld.param.u64 %rd3, [pstep];
        \\    ld.param.u32 %r2, [pstepc];
        \\    cvta.to.global.u64 %rd1, %rd1;
        \\    ld.param.f64 %d1, [pf];
        \\    ld.param.f64 %d2, [pf+8];
        \\    ld.param.f64 %d3, [pf+16];
        \\    ld.param.f64 %d4, [pf+24];
        \\    ld.param.f64 %d5, [pf+32];
        \\    setp.eq.u32 %p1, %r1, 1;
        \\    setp.eq.u32 %p2, %r1, 2;
        \\    cvta.to.global.u64 %rd2, %rd2;
        \\    @%p1 ld.global.f32 %f1, [%rd2];
        \\    @%p1 cvt.f64.f32 %d1, %f1;
        \\    @%p2 ld.global.f64 %d1, [%rd2];
        \\    setp.ne.u64 %p3, %rd3, 0;
        \\    cvta.to.global.u64 %rd3, %rd3;
        \\    @%p3 ld.global.u32 %r2, [%rd3];
        \\
    );
    try powInt(o, "%d2", "%d10", "A");
    try powInt(o, "%d3", "%d11", "B");
    try o.writeAll(
        \\    sub.rn.f64 %d10, 0d3FF0000000000000, %d10;
        \\    div.rn.f64 %d10, 0d3FF0000000000000, %d10;
        \\    sub.rn.f64 %d11, 0d3FF0000000000000, %d11;
        \\    div.rn.f64 %d11, 0d3FF0000000000000, %d11;
        \\    st.global.f64 [%rd1], %d1;
        \\    st.global.f64 [%rd1+8], %d2;
        \\    st.global.f64 [%rd1+16], %d3;
        \\    st.global.f64 [%rd1+24], %d4;
        \\    st.global.f64 [%rd1+32], %d5;
        \\    st.global.f64 [%rd1+40], %d10;
        \\    st.global.f64 [%rd1+48], %d11;
        \\    ret;
        \\}
        \\
        \\
    );
}

/// out = x^t for the i32 t in %r2 (see `adamf`). Uses %r10-%r16,
/// %rd10-%rd12, %d12-%d15, and %p4-%p7.
fn powInt(o: *Writer, x: []const u8, out: []const u8, l: []const u8) Writer.Error!void {
    try o.print(
        \\    mov.b64 %rd10, {s};
        \\    shr.u64 %rd11, %rd10, 52;
        \\    cvt.u32.u64 %r10, %rd11;
        \\    and.b32 %r10, %r10, 2047;
        \\    sub.s32 %r11, %r10, 1022;
        \\    and.b64 %rd10, %rd10, 0x800FFFFFFFFFFFFF;
        \\    or.b64 %rd10, %rd10, 0x3FE0000000000000;
        \\    mov.b64 %d12, %rd10;
        \\    setp.eq.u32 %p4, %r10, 0;
        \\    @%p4 mov.f64 %d12, 0d0000000000000000;
        \\    @%p4 mov.s32 %r11, 0;
        \\    mov.f64 %d13, 0d3FF0000000000000;
        \\    mov.s32 %r12, 0;
        \\    mov.s32 %r13, %r2;
        \\POW{s}:
        \\    setp.eq.s32 %p4, %r13, 0;
        \\    @%p4 bra POWEND{s};
        \\    setp.lt.s32 %p4, %r11, -4096;
        \\    setp.gt.s32 %p5, %r11, 4096;
        \\    or.pred %p4, %p4, %p5;
        \\    @%p4 add.s32 %r12, %r12, %r11;
        \\    @%p4 bra POWEND{s};
        \\    and.b32 %r14, %r13, 1;
        \\    setp.eq.u32 %p4, %r14, 1;
        \\    @%p4 mul.rn.f64 %d13, %d13, %d12;
        \\    @%p4 add.s32 %r12, %r12, %r11;
        \\    mul.rn.f64 %d12, %d12, %d12;
        \\    shl.b32 %r11, %r11, 1;
        \\    setp.lt.f64 %p4, %d12, 0d3FE0000000000000;
        \\    @%p4 add.rn.f64 %d12, %d12, %d12;
        \\    @%p4 sub.s32 %r11, %r11, 1;
        \\    shr.s32 %r13, %r13, 1;
        \\    bra POW{s};
        \\POWEND{s}:
        \\    add.s32 %r15, %r12, 1023;
        \\    max.s32 %r15, %r15, 23;
        \\    min.s32 %r15, %r15, 2023;
        \\    cvt.u64.u32 %rd12, %r15;
        \\    shl.b64 %rd12, %rd12, 52;
        \\    mov.b64 %d14, %rd12;
        \\    mul.rn.f64 {s}, %d13, %d14;
        \\    setp.lt.s32 %p4, %r12, -1000;
        \\    @%p4 mov.f64 {s}, 0d0000000000000000;
        \\    setp.gt.s32 %p4, %r12, 1000;
        \\    @%p4 mov.f64 {s}, 0d7FF0000000000000;
        \\
    , .{ x, l, l, l, l, l, out, out, out });
}

/// The f64 options of `sgd`: lr, mu, decay, nesterov (0 or 1).
fn sgd(o: *Writer, dt: DT) Writer.Error!void {
    const m = ptx.mem(dt);
    const es = ptx.size(dt);
    try o.print(".visible .entry sgd_{s}(.param .u64 pp, .param .u64 pg, .param .u64 pm, .param .u64 ppo, .param .u64 pmo, .param .u32 pn, .param .align 8 .b8 pf[32])\n{{\n", .{@tagName(dt)});
    try regs(o, dt);
    try o.writeAll(
        \\    ld.param.u64 %rd10, [pp];
        \\    ld.param.u64 %rd11, [pg];
        \\    ld.param.u64 %rd12, [pm];
        \\    ld.param.u64 %rd14, [ppo];
        \\    ld.param.u64 %rd15, [pmo];
        \\    ld.param.u32 %r3, [pn];
        \\    ld.param.f64 %d20, [pf];
        \\    ld.param.f64 %d21, [pf+8];
        \\    ld.param.f64 %d22, [pf+16];
        \\    ld.param.f64 %d23, [pf+24];
        \\    setp.ne.f64 %p8, %d23, 0d0000000000000000;
        \\
    );
    try ptx.loopHead(o);
    try o.print("    mul.wide.u32 %rd5, %r1, {d};\n", .{es});
    inline for (.{ .{ 10, 1 }, .{ 11, 2 }, .{ 12, 3 } }) |pr| {
        try o.print("    add.u64 %rd6, %rd{d}, %rd5;\n    ld.global.{s} %x{d}, [%rd6];\n", .{ pr[0], m, pr[1] });
        try toD(o, dt, std.fmt.comptimePrint("%d{d}", .{pr[1]}), std.fmt.comptimePrint("%x{d}", .{pr[1]}));
    }
    // d = g + decay p; m' = T(mu m + d); u = nesterov ? d + mu m' : m'; p' = T(p - lr u)
    try o.writeAll(
        \\    mul.rn.f64 %d4, %d22, %d1;
        \\    add.rn.f64 %d4, %d2, %d4;
        \\    mul.rn.f64 %d5, %d21, %d3;
        \\    add.rn.f64 %d5, %d5, %d4;
        \\
    );
    try fromD(o, dt, "%x5", "%d5");
    try toD(o, dt, "%d5", "%x5");
    try o.writeAll(
        \\    mul.rn.f64 %d6, %d21, %d5;
        \\    add.rn.f64 %d6, %d4, %d6;
        \\    selp.f64 %d6, %d6, %d5, %p8;
        \\    mul.rn.f64 %d7, %d20, %d6;
        \\    sub.rn.f64 %d7, %d1, %d7;
        \\
    );
    try fromD(o, dt, "%x7", "%d7");
    try o.print(
        \\    add.u64 %rd6, %rd14, %rd5;
        \\    st.global.{s} [%rd6], %x7;
        \\    add.u64 %rd6, %rd15, %rd5;
        \\    st.global.{s} [%rd6], %x5;
        \\
    , .{ m, m });
    try ptx.loopTail(o);
}

/// unwindow: o[i, c] = the sum in the dtype, from 0, of g[r, (i - r) cols
/// + c] for r from max(0, i - w + 1) up to min(i, rows - 1): the order
/// of `kernels.unwindow`.
fn unwindow(o: *Writer, dt: DT) Writer.Error!void {
    const t = ptx.ty(dt);
    const m = ptx.mem(dt);
    const es = ptx.size(dt);
    const int = dt == .i32;
    try o.print(".visible .entry unwindow_{s}(.param .u64 pg, .param .u64 po, .param .u32 pn, .param .u32 pcols, .param .u32 pw, .param .u32 prows)\n{{\n", .{@tagName(dt)});
    try regs(o, dt);
    try o.writeAll("    ld.param.u64 %rd1, [pg];\n    ld.param.u64 %rd3, [po];\n    ld.param.u32 %r3, [pn];\n    ld.param.u32 %r9, [pcols];\n    ld.param.u32 %r10, [pw];\n    ld.param.u32 %r11, [prows];\n");
    try ptx.loopHead(o);
    // %r12 = i, %r13 = c, %r14 = r (first), %r15 = the end of r.
    try o.writeAll(
        \\    div.u32 %r12, %r1, %r9;
        \\    rem.u32 %r13, %r1, %r9;
        \\    add.u32 %r14, %r12, 1;
        \\    sub.u32 %r14, %r14, %r10;
        \\    setp.lt.u32 %p4, %r12, %r10;
        \\    selp.u32 %r14, 0, %r14, %p4;
        \\    add.u32 %r15, %r12, 1;
        \\    min.u32 %r15, %r15, %r11;
        \\    mul.lo.u32 %r16, %r10, %r9;
        \\
    );
    try o.print("    mov.{s} %x1, {s};\n", .{ t, ptx.imm(dt, 0) });
    try o.writeAll(
        \\UW:
        \\    setp.ge.u32 %p5, %r14, %r15;
        \\    @%p5 bra UW_END;
        \\    sub.u32 %r17, %r12, %r14;
        \\    mul.lo.u32 %r17, %r17, %r9;
        \\    add.u32 %r17, %r17, %r13;
        \\    mad.lo.u32 %r17, %r14, %r16, %r17;
        \\
    );
    try at(o, 7, 1, "%r17", es);
    try o.print("    ld.global.{s} %x2, [%rd7];\n    add{s}.{s} %x1, %x1, %x2;\n", .{ m, if (int) "" else ".rn", t });
    try o.writeAll("    add.u32 %r14, %r14, 1;\n    bra.uni UW;\nUW_END:\n");
    try ptx.plainNan(o, dt, "%x1");
    try at(o, 8, 3, "%r1", es);
    try o.print("    st.global.{s} [%rd8], %x1;\n", .{m});
    try ptx.loopTail(o);
}

/// scatter on a copy of the tensor: row dst[k] of o gets row src[k] of
/// the rows. The host keeps the last row of each index, so no two
/// threads write one element.
fn scatter(o: *Writer, dt: DT) Writer.Error!void {
    const m = ptx.mem(dt);
    const es = ptx.size(dt);
    try o.print(".visible .entry scatter_{s}(.param .u64 pr, .param .u64 pd, .param .u64 ps, .param .u64 po, .param .u32 pn, .param .u32 pcols)\n{{\n", .{@tagName(dt)});
    try regs(o, dt);
    try o.writeAll("    ld.param.u64 %rd1, [pr];\n    ld.param.u64 %rd2, [pd];\n    ld.param.u64 %rd4, [ps];\n    ld.param.u64 %rd3, [po];\n    ld.param.u32 %r3, [pn];\n    ld.param.u32 %r9, [pcols];\n");
    try ptx.loopHead(o);
    try o.writeAll("    div.u32 %r12, %r1, %r9;\n    rem.u32 %r13, %r1, %r9;\n");
    try at(o, 5, 2, "%r12", 4);
    try o.writeAll("    ld.global.u32 %r14, [%rd5];\n    mad.lo.u32 %r15, %r14, %r9, %r13;\n");
    try at(o, 6, 4, "%r12", 4);
    try o.writeAll("    ld.global.u32 %r16, [%rd6];\n    mad.lo.u32 %r17, %r16, %r9, %r13;\n");
    try at(o, 7, 1, "%r17", es);
    try o.print("    ld.global.{s} %x1, [%rd7];\n", .{m});
    try at(o, 8, 3, "%r15", es);
    try o.print("    st.global.{s} [%rd8], %x1;\n", .{m});
    try ptx.loopTail(o);
}
