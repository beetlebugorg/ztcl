//! The PTX text of the GPU kernels of `ztcl::tensor`
//! (docs/dev/tensor-gpu.md).
//!
//! Each function writes the text of one module. The text depends only on
//! its arguments, so each run gives the same kernels. The driver compiles
//! the text for the device at `cuModuleLoadDataEx`. The kernels are PTX
//! text and not Zig code for the nvptx target, because LLVM can copy an
//! inline `bar.sync` into the two arms of a branch, and a block then
//! waits at two barriers forever.
//!
//! The kernels:
//!
//! - `bin_OP_DT` and `un_OP_DT`: one element op for each thread of a
//!   grid-stride loop. A binary op reads its operands through the
//!   strides of a broadcast of up to 8 dimensions, or flat when the rank
//!   is 0. The ops are the ops of `kernels.zig`, with the same rounding:
//!   `add.rn`, `mul.rn`, `div.rn`, and `sqrt.rn` round as IEEE 754, and
//!   the selects of max, min, and the compares follow the C operators,
//!   so the bits are the same as on the CPU. A float result that is a
//!   NaN becomes the plain NaN of `Tensor.plainNans`.
//! - `gemm_DT_LAYOUT`: C = A B with a tile of 128 by 128 for each block
//!   of 256 threads. Each thread has 8 by 8 outputs at the rows ty + 16 r
//!   and the columns tx + 16 c. The tiles of A and B go through shared
//!   memory, 8 steps of K at a time, and the loads of the next tile run
//!   during the products of this one. Each output adds its products in
//!   rising K from +0 with `mul.rn` and then `add.rn`: the order and the
//!   rounding of `kernels.matmul`. A step of K past the end adds 0 * 0,
//!   and an accumulator that starts at +0 is never -0, so the pad
//!   changes no bit. The variant `fma` uses `fma.rn.f32`.
//! - `mma_PREC_LAYOUT`: C = A B on the tensor cores with
//!   `mma.sync.aligned.m16n8k16` and an fp32 accumulator. A block of 8
//!   warps has a tile of 128 by 128, and each warp 64 by 32. The loads
//!   read f32, round each pair along K to bf16x2 or f16x2 with
//!   `cvt.rn`, and store it in shared memory with K contiguous, so a
//!   fragment register is one 32-bit load.
//!
//! LAYOUT names where A and B have their contiguous axis: `nn` for
//! `matmul` (A along K, B along the columns), `nt` for `linear` (B is
//! the weight, one row for each output), and `tn` for `tmatmul` (A is
//! transposed). It selects the map of threads to elements of a tile
//! load, so that the threads of a warp read neighbor addresses. The
//! strides of the kernel arguments give the addresses, so each layout
//! gives the right product.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;

pub const DT = enum { f32, f64, i32 };

pub const Layout = enum {
    nn,
    nt,
    tn,

    fn aKFast(l: Layout) bool {
        return l != .tn;
    }

    fn bJFast(l: Layout) bool {
        return l != .nt;
    }
};

pub const BinOp = enum { add, sub, mul, div, max, min, gt, lt, ge, le, eq };
pub const UnOp = enum { neg, abs, relu, step, square, sign, sqrt, recip };

pub const Prec = enum { bf16, f16 };

/// The bytes of one element.
pub fn size(dt: DT) u32 {
    return if (dt == .f64) 8 else 4;
}

/// The PTX type of a value register and of a load.
pub fn ty(dt: DT) []const u8 {
    return switch (dt) {
        .f32 => "f32",
        .f64 => "f64",
        .i32 => "s32",
    };
}

/// The PTX type of a memory access of one element.
pub fn mem(dt: DT) []const u8 {
    return switch (dt) {
        .f32 => "f32",
        .f64 => "f64",
        .i32 => "b32",
    };
}

pub fn imm(dt: DT, x: i32) []const u8 {
    return switch (dt) {
        .f32 => switch (x) {
            0 => "0f00000000",
            1 => "0f3F800000",
            -1 => "0fBF800000",
            else => unreachable,
        },
        .f64 => switch (x) {
            0 => "0d0000000000000000",
            1 => "0d3FF0000000000000",
            -1 => "0dBFF0000000000000",
            else => unreachable,
        },
        .i32 => switch (x) {
            0 => "0",
            1 => "1",
            -1 => "-1",
            else => unreachable,
        },
    };
}

/// Makes the register `r` the plain NaN when it is a NaN.
pub fn plainNan(o: *Writer, dt: DT, r: []const u8) Writer.Error!void {
    switch (dt) {
        .f32 => try o.print("\ttestp.notanumber.f32 %pn, {s};\n\t@%pn mov.f32 {s}, 0f7FC00000;\n", .{ r, r }),
        .f64 => try o.print("\ttestp.notanumber.f64 %pn, {s};\n\t@%pn mov.f64 {s}, 0d7FF8000000000000;\n", .{ r, r }),
        .i32 => {},
    }
}

pub fn header(o: *Writer, target: []const u8) Writer.Error!void {
    try o.print(".version 7.0\n.target {s}\n.address_size 64\n\n", .{target});
}

/// The modules. The backend loads each one at its first use.
pub const Mod = enum { elem, gemm_f32, gemm_f64, gemm_i32, mma, train, attn };

/// The text of a module.
pub fn module(a: Allocator, which: Mod) Allocator.Error![:0]u8 {
    var w: Writer.Allocating = .init(a);
    defer w.deinit();
    write(&w.writer, which) catch return error.OutOfMemory;
    return w.toOwnedSliceSentinel(0);
}

fn write(o: *Writer, which: Mod) Writer.Error!void {
    const layouts = .{ Layout.nn, Layout.nt, Layout.tn };
    switch (which) {
        .elem => {
            try header(o, "sm_52");
            inline for (.{ DT.f32, DT.f64, DT.i32 }) |dt| {
                inline for (@typeInfo(BinOp).@"enum".field_names) |name| try binKernel(o, dt, @field(BinOp, name));
                inline for (@typeInfo(UnOp).@"enum".field_names) |name| {
                    const op = @field(UnOp, name);
                    if (dt != .i32 or (op != .sqrt and op != .recip)) try unKernel(o, dt, op);
                }
            }
        },
        .gemm_f32 => {
            try header(o, "sm_52");
            inline for (layouts) |l| try gemmKernel(o, .f32, l, false);
            inline for (layouts) |l| try gemmKernel(o, .f32, l, true);
        },
        .gemm_f64 => {
            try header(o, "sm_52");
            inline for (layouts) |l| try gemmKernel(o, .f64, l, false);
        },
        .gemm_i32 => {
            try header(o, "sm_52");
            inline for (layouts) |l| try gemmKernel(o, .i32, l, false);
        },
        .train => try @import("ptx_train.zig").write(o),
        .attn => try @import("ptx_attn.zig").write(o),
        .mma => {
            try header(o, "sm_80");
            inline for (.{ Prec.bf16, Prec.f16 }) |p| {
                inline for (layouts) |l| try mmaKernel(o, p, l);
            }
            try ksum(o);
        },
    }
}

/// The shape parameters of an element kernel: the rank (0 for flat
/// operands) and, for each of 8 dimensions, the size and the strides of
/// A and B, as 3 arrays of 8 u32.
pub const BroadcastParams = extern struct {
    dims: [8]u32 = @splat(1),
    as: [8]u32 = @splat(0),
    bs: [8]u32 = @splat(0),
};

/// The loop head of an element kernel: %r1 is the index, %r2 the stride,
/// %r3 the count.
pub fn loopHead(o: *Writer) Writer.Error!void {
    try o.writeAll(
        \\    mov.u32 %r4, %ctaid.x;
        \\    mov.u32 %r5, %ntid.x;
        \\    mov.u32 %r6, %tid.x;
        \\    mad.lo.u32 %r1, %r4, %r5, %r6;
        \\    mov.u32 %r7, %nctaid.x;
        \\    mul.lo.u32 %r2, %r7, %r5;
        \\LOOP:
        \\    setp.ge.u32 %p1, %r1, %r3;
        \\    @%p1 bra DONE;
        \\
    );
}

pub fn loopTail(o: *Writer) Writer.Error!void {
    try o.writeAll(
        \\    add.u32 %r1, %r1, %r2;
        \\    bra.uni LOOP;
        \\DONE:
        \\    ret;
        \\}
        \\
        \\
    );
}

fn binKernel(o: *Writer, dt: DT, op: BinOp) Writer.Error!void {
    const t = ty(dt);
    const m = mem(dt);
    try o.print(
        \\.visible .entry bin_{s}_{s}(
        \\    .param .u64 pa, .param .u64 pb, .param .u64 po, .param .u32 pn, .param .u32 prank,
        \\    .param .align 4 .b8 pshape[96])
        \\{{
        \\    .reg .pred %p<8>;
        \\    .reg .pred %pn;
        \\    .reg .b32 %r<40>;
        \\    .reg .b64 %rd<16>;
        \\    .reg .{s} %x<6>;
        \\    ld.param.u64 %rd1, [pa];
        \\    ld.param.u64 %rd2, [pb];
        \\    ld.param.u64 %rd3, [po];
        \\    ld.param.u32 %r3, [pn];
        \\    ld.param.u32 %r8, [prank];
        \\
    , .{ @tagName(op), @tagName(dt), t });
    try loopHead(o);
    // %r10 = index of A, %r11 = index of B. Rank 0 is flat.
    try o.writeAll(
        \\    mov.u32 %r10, %r1;
        \\    mov.u32 %r11, %r1;
        \\    setp.eq.u32 %p2, %r8, 0;
        \\    @%p2 bra FLAT;
        \\    mov.u32 %r12, %r1;
        \\    mov.u32 %r10, 0;
        \\    mov.u32 %r11, 0;
        \\
    );
    var d: u32 = 8;
    while (d > 0) {
        d -= 1;
        try o.print(
            \\    setp.lt.u32 %p3, {d}, %r8;
            \\    @%p3 ld.param.u32 %r13, [pshape+{d}];
            \\    @%p3 ld.param.u32 %r14, [pshape+{d}];
            \\    @%p3 ld.param.u32 %r15, [pshape+{d}];
            \\    @%p3 rem.u32 %r16, %r12, %r13;
            \\    @%p3 div.u32 %r12, %r12, %r13;
            \\    @%p3 mad.lo.u32 %r10, %r16, %r14, %r10;
            \\    @%p3 mad.lo.u32 %r11, %r16, %r15, %r11;
            \\
        , .{ d, d * 4, 32 + d * 4, 64 + d * 4 });
    }
    try o.print(
        \\FLAT:
        \\    mul.wide.u32 %rd4, %r10, {d};
        \\    add.u64 %rd4, %rd1, %rd4;
        \\    ld.global.{s} %x1, [%rd4];
        \\    mul.wide.u32 %rd5, %r11, {d};
        \\    add.u64 %rd5, %rd2, %rd5;
        \\    ld.global.{s} %x2, [%rd5];
        \\
    , .{ size(dt), m, size(dt), m });
    const int = dt == .i32;
    switch (op) {
        .add => try o.print("\tadd{s}.{s} %x3, %x1, %x2;\n", .{ if (int) "" else ".rn", t }),
        .sub => try o.print("\tsub{s}.{s} %x3, %x1, %x2;\n", .{ if (int) "" else ".rn", t }),
        .mul => try o.print("\tmul{s}.{s} %x3, %x1, %x2;\n", .{ if (int) ".lo" else ".rn", t }),
        .div => if (int) {
            // y == 0 gives 0, and y == -1 gives 0 - x with a wrap.
            try o.writeAll(
                \\    setp.eq.s32 %p4, %x2, 0;
                \\    setp.eq.s32 %p5, %x2, -1;
                \\    or.pred %p6, %p4, %p5;
                \\    selp.s32 %x4, 1, %x2, %p6;
                \\    div.s32 %x3, %x1, %x4;
                \\    neg.s32 %x5, %x1;
                \\    selp.s32 %x3, %x5, %x3, %p5;
                \\    selp.s32 %x3, 0, %x3, %p4;
                \\
            );
        } else try o.print("\tdiv.rn.{s} %x3, %x1, %x2;\n", .{t}),
        .max => try o.print("\tsetp.gt.{s} %p4, %x1, %x2;\n\tselp.{s} %x3, %x1, %x2, %p4;\n", .{ t, t }),
        .min => try o.print("\tsetp.lt.{s} %p4, %x1, %x2;\n\tselp.{s} %x3, %x1, %x2, %p4;\n", .{ t, t }),
        .gt, .lt, .ge, .le, .eq => try o.print("\tsetp.{s}.{s} %p4, %x1, %x2;\n\tselp.{s} %x3, {s}, {s}, %p4;\n", .{ @tagName(op), t, t, imm(dt, 1), imm(dt, 0) }),
    }
    try plainNan(o, dt, "%x3");
    try o.print(
        \\    mul.wide.u32 %rd6, %r1, {d};
        \\    add.u64 %rd6, %rd3, %rd6;
        \\    st.global.{s} [%rd6], %x3;
        \\
    , .{ size(dt), m });
    try loopTail(o);
}

fn unKernel(o: *Writer, dt: DT, op: UnOp) Writer.Error!void {
    const t = ty(dt);
    const m = mem(dt);
    try o.print(
        \\.visible .entry un_{s}_{s}(.param .u64 pa, .param .u64 po, .param .u32 pn)
        \\{{
        \\    .reg .pred %p<8>;
        \\    .reg .pred %pn;
        \\    .reg .b32 %r<16>;
        \\    .reg .b64 %rd<8>;
        \\    .reg .{s} %x<6>;
        \\    ld.param.u64 %rd1, [pa];
        \\    ld.param.u64 %rd3, [po];
        \\    ld.param.u32 %r3, [pn];
        \\
    , .{ @tagName(op), @tagName(dt), t });
    try loopHead(o);
    try o.print(
        \\    mul.wide.u32 %rd4, %r1, {d};
        \\    add.u64 %rd5, %rd1, %rd4;
        \\    ld.global.{s} %x1, [%rd5];
        \\
    , .{ size(dt), m });
    const int = dt == .i32;
    const z = imm(dt, 0);
    const one = imm(dt, 1);
    switch (op) {
        .neg => try o.print("\tneg.{s} %x3, %x1;\n", .{t}),
        .abs => if (int)
            try o.writeAll("\tneg.s32 %x2, %x1;\n\tsetp.lt.s32 %p4, %x1, 0;\n\tselp.s32 %x3, %x2, %x1, %p4;\n")
        else
            try o.print("\tabs.{s} %x3, %x1;\n", .{t}),
        .relu => try o.print("\tsetp.gt.{s} %p4, %x1, {s};\n\tselp.{s} %x3, %x1, {s}, %p4;\n", .{ t, z, t, z }),
        .step => try o.print("\tsetp.gt.{s} %p4, %x1, {s};\n\tselp.{s} %x3, {s}, {s}, %p4;\n", .{ t, z, t, one, z }),
        .square => try o.print("\tmul{s}.{s} %x3, %x1, %x1;\n", .{ if (int) ".lo" else ".rn", t }),
        .sign => try o.print(
            \\    setp.gt.{s} %p4, %x1, {s};
            \\    setp.lt.{s} %p5, %x1, {s};
            \\    selp.{s} %x3, {s}, {s}, %p5;
            \\    selp.{s} %x3, {s}, %x3, %p4;
            \\
        , .{ t, z, t, z, t, imm(dt, -1), z, t, one }),
        .sqrt => try o.print("\tsqrt.rn.{s} %x3, %x1;\n", .{t}),
        .recip => try o.print("\tdiv.rn.{s} %x3, {s}, %x1;\n", .{ t, one }),
    }
    try plainNan(o, dt, "%x3");
    try o.print(
        \\    add.u64 %rd6, %rd3, %rd4;
        \\    st.global.{s} [%rd6], %x3;
        \\
    , .{m});
    try loopTail(o);
}

/// The name of a GEMM kernel.
pub fn gemmName(buf: []u8, dt: DT, l: Layout, fma: bool) [:0]const u8 {
    return std.fmt.bufPrintSentinel(buf, "gemm_{s}_{s}{s}", .{ @tagName(dt), @tagName(l), if (fma) "_fma" else "" }, 0) catch unreachable;
}

pub fn mmaName(buf: []u8, p: Prec, l: Layout) [:0]const u8 {
    return std.fmt.bufPrintSentinel(buf, "mma_{s}_{s}", .{ @tagName(p), @tagName(l) }, 0) catch unreachable;
}

/// The arguments of `gemm` and `mma`: C (M by N) = A (M by K) B (K by
/// N). A(i, k) is at a + i sai + k sak, and B(k, j) at b + k sbk + j sbj,
/// in elements. C is row-major.
pub const GemmArgs = extern struct {
    a: u64,
    b: u64,
    c: u64,
    m: u32,
    n: u32,
    k: u32,
    sai: u32,
    sak: u32,
    sbk: u32,
    sbj: u32,
};

fn gemmParams(o: *Writer) Writer.Error!void {
    try o.writeAll(
        \\(.param .u64 pa, .param .u64 pb, .param .u64 pc, .param .u32 pm, .param .u32 pn, .param .u32 pk,
        \\    .param .u32 psai, .param .u32 psak, .param .u32 psbk, .param .u32 psbj)
        \\
    );
}

/// The common start of a GEMM kernel. Registers: %rd1..3 the pointers,
/// %r1 M, %r2 N, %r3 K, %r4..7 the strides, %r8 tid, %r9 the first row
/// of the block, %r10 the first column, %r11 the count of K tiles.
fn gemmStart(o: *Writer, ktile: u32) Writer.Error!void {
    try o.print(
        \\    ld.param.u64 %rd1, [pa];
        \\    ld.param.u64 %rd2, [pb];
        \\    ld.param.u64 %rd3, [pc];
        \\    ld.param.u32 %r1, [pm];
        \\    ld.param.u32 %r2, [pn];
        \\    ld.param.u32 %r3, [pk];
        \\    ld.param.u32 %r4, [psai];
        \\    ld.param.u32 %r5, [psak];
        \\    ld.param.u32 %r6, [psbk];
        \\    ld.param.u32 %r7, [psbj];
        \\    mov.u32 %r8, %tid.x;
        \\    mov.u32 %r20, %ctaid.y;
        \\    shl.b32 %r9, %r20, 7;
        \\    mov.u32 %r20, %ctaid.x;
        \\    shl.b32 %r10, %r20, 7;
        \\    add.u32 %r11, %r3, {d};
        \\    shr.u32 %r11, %r11, {d};
        \\
    , .{ ktile - 1, std.math.log2_int(u32, ktile) });
}

/// Writes the address of A(row, col) or B(row, col) in %rd(dst): base +
/// (row s1 + col s2) * esize.
fn addr2(o: *Writer, dst: u32, basereg: u32, row: []const u8, s1: u32, col: []const u8, s2: u32, esize: u32) Writer.Error!void {
    try o.print(
        \\    mul.wide.u32 %rd{d}, {s}, %r{d};
        \\    mul.wide.u32 %rd9, {s}, %r{d};
        \\    add.u64 %rd{d}, %rd{d}, %rd9;
        \\    shl.b64 %rd{d}, %rd{d}, {d};
        \\    add.u64 %rd{d}, %rd{d}, %rd{d};
        \\
    , .{ dst, row, s1, col, s2, dst, dst, dst, dst, std.math.log2_int(u32, esize), dst, dst, basereg });
}

/// The fp32, f64, and i32 GEMM. See the top of the file.
fn gemmKernel(o: *Writer, dt: DT, l: Layout, fma: bool) Writer.Error!void {
    var nbuf: [64]u8 = undefined;
    const t = ty(dt);
    const m = mem(dt);
    const es = size(dt);
    const int = dt == .i32;
    try o.print(".visible .entry {s}", .{gemmName(&nbuf, dt, l, fma)});
    try gemmParams(o);
    try o.print(
        \\{{
        \\    .reg .pred %p<16>;
        \\    .reg .pred %pn;
        \\    .reg .b32 %r<80>;
        \\    .reg .b64 %rd<24>;
        \\    .reg .{s} %x<100>;
        \\    .shared .align 8 .b8 sA[{d}];
        \\    .shared .align 8 .b8 sB[{d}];
        \\
    , .{ t, 8 * 128 * es, 8 * 128 * es });
    try gemmStart(o, 8);
    // tx = tid & 15 (%r12), ty = tid >> 4 (%r13).
    try o.writeAll(
        \\    and.b32 %r12, %r8, 15;
        \\    shr.u32 %r13, %r8, 4;
        \\    mov.u32 %r14, sA;
        \\    mov.u32 %r15, sB;
        \\
    );
    for (0..64) |i| try o.print("\tmov.{s} %x{d}, {s};\n", .{ t, i, imm(dt, 0) });
    // The tile loads: for q in 0..3, the element p = tid + 256 q. %r30+q
    // is the row of A in the tile and %r34+q its K step; %r38+q the
    // column of B and %r42+q its K step. %r46+q and %r50+q are the
    // shared addresses of the stores.
    for (0..4) |q| {
        try o.print("\tadd.u32 %r21, %r8, {d};\n", .{256 * q});
        if (l.aKFast()) {
            try o.print("\tand.b32 %r{d}, %r21, 7;\n\tshr.u32 %r{d}, %r21, 3;\n", .{ 34 + q, 30 + q });
        } else {
            try o.print("\tand.b32 %r{d}, %r21, 127;\n\tshr.u32 %r{d}, %r21, 7;\n", .{ 30 + q, 34 + q });
        }
        if (l.bJFast()) {
            try o.print("\tand.b32 %r{d}, %r21, 127;\n\tshr.u32 %r{d}, %r21, 7;\n", .{ 38 + q, 42 + q });
        } else {
            try o.print("\tand.b32 %r{d}, %r21, 7;\n\tshr.u32 %r{d}, %r21, 3;\n", .{ 42 + q, 38 + q });
        }
        // Shared addresses: (kk * 128 + r) * es.
        try o.print(
            \\    shl.b32 %r22, %r{d}, 7;
            \\    add.u32 %r22, %r22, %r{d};
            \\    mad.lo.u32 %r{d}, %r22, {d}, %r14;
            \\    shl.b32 %r22, %r{d}, 7;
            \\    add.u32 %r22, %r22, %r{d};
            \\    mad.lo.u32 %r{d}, %r22, {d}, %r15;
            \\    add.u32 %r{d}, %r{d}, %r9;
            \\    add.u32 %r{d}, %r{d}, %r10;
            \\
        , .{ 34 + q, 30 + q, 46 + q, es, 42 + q, 38 + q, 50 + q, es, 30 + q, 30 + q, 38 + q, 38 + q });
    }
    // %r30+q is now the global row of A and %r38+q the global column of
    // B. The tile loop: %r16 the tile, %r17 the first K of the tile to
    // load. The prefetch registers are %x80..83 (A) and %x84..87 (B).
    try o.writeAll("\tmov.u32 %r16, 0;\n\tmov.u32 %r17, 0;\n");
    const loadTile = struct {
        fn f(out: *Writer, dt_: DT, mm: []const u8, esz: u32) Writer.Error!void {
            for (0..4) |q| {
                try out.print(
                    \\    add.u32 %r23, %r17, %r{d};
                    \\    setp.lt.u32 %p9, %r23, %r3;
                    \\    setp.lt.u32 %p10, %r{d}, %r1;
                    \\    and.pred %p9, %p9, %p10;
                    \\    mov.{s} %x{d}, {s};
                    \\
                , .{ 34 + q, 30 + q, ty(dt_), 80 + q, imm(dt_, 0) });
                try addr2(out, 10, 1, try fmtReg(30 + q), 4, "%r23", 5, esz);
                try out.print("\t@%p9 ld.global.{s} %x{d}, [%rd10];\n", .{ mm, 80 + q });
                try out.print(
                    \\    add.u32 %r23, %r17, %r{d};
                    \\    setp.lt.u32 %p9, %r23, %r3;
                    \\    setp.lt.u32 %p10, %r{d}, %r2;
                    \\    and.pred %p9, %p9, %p10;
                    \\    mov.{s} %x{d}, {s};
                    \\
                , .{ 42 + q, 38 + q, ty(dt_), 84 + q, imm(dt_, 0) });
                try addr2(out, 11, 2, "%r23", 6, try fmtReg(38 + q), 7, esz);
                try out.print("\t@%p9 ld.global.{s} %x{d}, [%rd11];\n", .{ mm, 84 + q });
            }
        }
    }.f;
    try loadTile(o, dt, m, es);
    try o.writeAll(
        \\TILE:
        \\    setp.ge.u32 %p1, %r16, %r11;
        \\    @%p1 bra.uni STORE;
        \\
    );
    for (0..4) |q| {
        try o.print("\tst.shared.{s} [%r{d}], %x{d};\n", .{ m, 46 + q, 80 + q });
        try o.print("\tst.shared.{s} [%r{d}], %x{d};\n", .{ m, 50 + q, 84 + q });
    }
    try o.writeAll("\tbar.sync 0;\n\tadd.u32 %r17, %r17, 8;\n");
    try loadTile(o, dt, m, es);
    // The products. %r18 = sA + ty * es, %r19 = sB + tx * es.
    try o.print(
        \\    mad.lo.u32 %r18, %r13, {d}, %r14;
        \\    mad.lo.u32 %r19, %r12, {d}, %r15;
        \\
    , .{ es, es });
    for (0..8) |kk| {
        for (0..8) |r| try o.print("\tld.shared.{s} %x{d}, [%r18+{d}];\n", .{ m, 64 + r, (kk * 128 + 16 * r) * es });
        for (0..8) |c| try o.print("\tld.shared.{s} %x{d}, [%r19+{d}];\n", .{ m, 72 + c, (kk * 128 + 16 * c) * es });
        for (0..8) |r| for (0..8) |c| {
            const acc = r * 8 + c;
            if (fma) {
                try o.print("\tfma.rn.f32 %x{d}, %x{d}, %x{d}, %x{d};\n", .{ acc, 64 + r, 72 + c, acc });
            } else {
                try o.print("\tmul{s}.{s} %x88, %x{d}, %x{d};\n\tadd{s}.{s} %x{d}, %x{d}, %x88;\n", .{ if (int) ".lo" else ".rn", t, 64 + r, 72 + c, if (int) "" else ".rn", t, acc, acc });
            }
        };
    }
    try o.writeAll(
        \\    bar.sync 0;
        \\    add.u32 %r16, %r16, 1;
        \\    bra.uni TILE;
        \\STORE:
        \\
    );
    for (0..8) |r| {
        try o.print("\tadd.u32 %r24, %r9, %r13;\n\tadd.u32 %r24, %r24, {d};\n\tsetp.lt.u32 %p11, %r24, %r1;\n", .{16 * r});
        for (0..8) |c| {
            const acc = r * 8 + c;
            try o.print(
                \\    add.u32 %r25, %r10, %r12;
                \\    add.u32 %r25, %r25, {d};
                \\    setp.lt.u32 %p12, %r25, %r2;
                \\    and.pred %p12, %p12, %p11;
                \\    mul.wide.u32 %rd12, %r24, %r2;
                \\    cvt.u64.u32 %rd13, %r25;
                \\    add.u64 %rd12, %rd12, %rd13;
                \\    shl.b64 %rd12, %rd12, {d};
                \\    add.u64 %rd12, %rd12, %rd3;
                \\
            , .{ 16 * c, std.math.log2_int(u32, es) });
            var rb: [8]u8 = undefined;
            try plainNan(o, dt, std.fmt.bufPrint(&rb, "%x{d}", .{acc}) catch unreachable);
            try o.print("\t@%p12 st.global.{s} [%rd12], %x{d};\n", .{ m, acc });
        }
    }
    try o.writeAll("\tret;\n}\n\n");
}

/// ksum: out[i] = the sum of the parts p[s n + i] for s from 0 to S - 1,
/// in that order in f32: the sum of the splits of K of an `mma`.
fn ksum(o: *Writer) Writer.Error!void {
    try o.writeAll(
        \\.visible .entry ksum(.param .u64 pp, .param .u64 po, .param .u32 pn, .param .u32 ps)
        \\{
        \\    .reg .pred %p<4>;
        \\    .reg .pred %pn;
        \\    .reg .b32 %r<12>;
        \\    .reg .b64 %rd<12>;
        \\    .reg .f32 %f<4>;
        \\    ld.param.u64 %rd1, [pp];
        \\    ld.param.u64 %rd2, [po];
        \\    ld.param.u32 %r1, [pn];
        \\    ld.param.u32 %r2, [ps];
        \\    mov.u32 %r3, %ctaid.x;
        \\    mov.u32 %r4, %ntid.x;
        \\    mov.u32 %r5, %tid.x;
        \\    mad.lo.u32 %r6, %r3, %r4, %r5;
        \\    mov.u32 %r7, %nctaid.x;
        \\    mul.lo.u32 %r7, %r7, %r4;
        \\    mul.wide.u32 %rd3, %r1, 4;
        \\KI:
        \\    setp.ge.u32 %p1, %r6, %r1;
        \\    @%p1 bra KDONE;
        \\    mul.wide.u32 %rd4, %r6, 4;
        \\    add.u64 %rd5, %rd1, %rd4;
        \\    ld.global.f32 %f1, [%rd5];
        \\    mov.u32 %r8, 1;
        \\KS:
        \\    setp.ge.u32 %p2, %r8, %r2;
        \\    @%p2 bra KST;
        \\    add.u64 %rd5, %rd5, %rd3;
        \\    ld.global.f32 %f2, [%rd5];
        \\    add.rn.f32 %f1, %f1, %f2;
        \\    add.u32 %r8, %r8, 1;
        \\    bra.uni KS;
        \\KST:
        \\
    );
    try plainNan(o, .f32, "%f1");
    try o.writeAll(
        \\    add.u64 %rd6, %rd2, %rd4;
        \\    st.global.f32 [%rd6], %f1;
        \\    add.u32 %r6, %r6, %r7;
        \\    bra.uni KI;
        \\KDONE:
        \\    ret;
        \\}
        \\
        \\
    );
}

/// The texts "%r0" to "%r127".
const reg_names = blk: {
    @setEvalBranchQuota(100000);
    var t: [128][]const u8 = undefined;
    for (&t, 0..) |*x, i| x.* = std.fmt.comptimePrint("%r{d}", .{i});
    break :blk t;
};

fn fmtReg(n: usize) Writer.Error![]const u8 {
    return reg_names[n];
}

/// The tensor-core GEMM. See the top of the file. Registers: %f0..63
/// the accumulators (m tile i, n tile j, part e at 16 i + 4 j + e),
/// %r100..115 the fragments of A (4 m tiles of 4), %r120..127 the
/// fragments of B (4 n tiles of 2), %f64..95 the prefetch of A (8 pairs)
/// and %f96..127 of B.
fn mmaKernel(o: *Writer, p: Prec, l: Layout) Writer.Error!void {
    var nbuf: [64]u8 = undefined;
    // A row of a tile in shared memory has 32 halves of K and 8 of pad:
    // 80 bytes, so the 32 lanes of a fragment load hit 32 banks.
    const row_bytes = 80;
    try o.print(".visible .entry {s}", .{mmaName(&nbuf, p, l)});
    try o.writeAll(
        \\(.param .u64 pa, .param .u64 pb, .param .u64 pc, .param .u32 pm, .param .u32 pn, .param .u32 pk,
        \\    .param .u32 psai, .param .u32 psak, .param .u32 psbk, .param .u32 psbj, .param .u32 psk, .param .u32 pmt)
        \\
    );
    try o.print(
        \\{{
        \\    .reg .pred %p<16>;
        \\    .reg .pred %pn;
        \\    .reg .b32 %r<140>;
        \\    .reg .b64 %rd<24>;
        \\    .reg .f32 %f<130>;
        \\    .shared .align 16 .b8 sA[{d}];
        \\    .shared .align 16 .b8 sB[{d}];
        \\
    , .{ 128 * row_bytes, 128 * row_bytes });
    try gemmStart(o, 32);
    // Split K: row %ctaid.y of the grid is the m tile y mod pmt and the
    // split s = y / pmt. Split s has the K from s psk, at most psk of
    // them, and writes its C at c + s M N.
    try o.writeAll(
        \\    ld.param.u32 %r18, [psk];
        \\    ld.param.u32 %r19, [pmt];
        \\    mov.u32 %r20, %ctaid.y;
        \\    div.u32 %r21, %r20, %r19;
        \\    rem.u32 %r20, %r20, %r19;
        \\    shl.b32 %r9, %r20, 7;
        \\    mul.lo.u32 %r22, %r21, %r18;
        \\    sub.u32 %r3, %r3, %r22;
        \\    min.u32 %r3, %r3, %r18;
        \\    mul.wide.u32 %rd23, %r22, %r5;
        \\    shl.b64 %rd23, %rd23, 2;
        \\    add.u64 %rd1, %rd1, %rd23;
        \\    mul.wide.u32 %rd23, %r22, %r6;
        \\    shl.b64 %rd23, %rd23, 2;
        \\    add.u64 %rd2, %rd2, %rd23;
        \\    mul.wide.u32 %rd23, %r1, %r2;
        \\    cvt.u64.u32 %rd22, %r21;
        \\    mul.lo.u64 %rd23, %rd23, %rd22;
        \\    shl.b64 %rd23, %rd23, 2;
        \\    add.u64 %rd3, %rd3, %rd23;
        \\    add.u32 %r11, %r3, 31;
        \\    shr.u32 %r11, %r11, 5;
        \\
    );
    // lane (%r12), warp (%r13), g = lane >> 2 (%r26), t = lane & 3 (%r27).
    // The warp tile: rows wm = (warp >> 2) * 64 (%r28), columns wn =
    // (warp & 3) * 32 (%r29).
    try o.writeAll(
        \\    and.b32 %r12, %r8, 31;
        \\    shr.u32 %r13, %r8, 5;
        \\    mov.u32 %r14, sA;
        \\    mov.u32 %r15, sB;
        \\    shr.u32 %r26, %r12, 2;
        \\    and.b32 %r27, %r12, 3;
        \\    shr.u32 %r28, %r13, 2;
        \\    shl.b32 %r28, %r28, 6;
        \\    and.b32 %r29, %r13, 3;
        \\    shl.b32 %r29, %r29, 5;
        \\
    );
    for (0..64) |i| try o.print("\tmov.f32 %f{d}, 0f00000000;\n", .{i});
    // The pairs of a tile load: for q in 0..7, the pair p = tid + 256 q.
    // A: the row %r30+q (global after the add) and the K pair %r40+q
    // (in halves: 2 * pair). B: the column %r50+q and the K pair %r60+q.
    // %r70+q and %r80+q are the shared addresses.
    for (0..8) |q| {
        try o.print("\tadd.u32 %r21, %r8, {d};\n", .{256 * q});
        if (l.aKFast()) {
            try o.print("\tand.b32 %r{d}, %r21, 15;\n\tshr.u32 %r{d}, %r21, 4;\n", .{ 40 + q, 30 + q });
        } else {
            try o.print("\tand.b32 %r{d}, %r21, 127;\n\tshr.u32 %r{d}, %r21, 7;\n", .{ 30 + q, 40 + q });
        }
        if (l.bJFast()) {
            try o.print("\tand.b32 %r{d}, %r21, 127;\n\tshr.u32 %r{d}, %r21, 7;\n", .{ 50 + q, 60 + q });
        } else {
            try o.print("\tand.b32 %r{d}, %r21, 15;\n\tshr.u32 %r{d}, %r21, 4;\n", .{ 60 + q, 50 + q });
        }
        try o.print(
            \\    shl.b32 %r{d}, %r{d}, 1;
            \\    shl.b32 %r{d}, %r{d}, 1;
            \\    mad.lo.u32 %r22, %r{d}, {d}, %r14;
            \\    shl.b32 %r23, %r{d}, 1;
            \\    add.u32 %r{d}, %r22, %r23;
            \\    mad.lo.u32 %r22, %r{d}, {d}, %r15;
            \\    shl.b32 %r23, %r{d}, 1;
            \\    add.u32 %r{d}, %r22, %r23;
            \\    add.u32 %r{d}, %r{d}, %r9;
            \\    add.u32 %r{d}, %r{d}, %r10;
            \\
        , .{ 40 + q, 40 + q, 60 + q, 60 + q, 30 + q, row_bytes, 40 + q, 70 + q, 50 + q, row_bytes, 60 + q, 80 + q, 30 + q, 30 + q, 50 + q, 50 + q });
    }
    try o.writeAll("\tmov.u32 %r16, 0;\n\tmov.u32 %r17, 0;\n");
    const loadTile = struct {
        fn f(out: *Writer) Writer.Error!void {
            for (0..8) |q| {
                // A(row, k) and A(row, k + 1).
                for (0..2) |h| {
                    try out.print(
                        \\    add.u32 %r23, %r17, %r{d};
                        \\    add.u32 %r23, %r23, {d};
                        \\    setp.lt.u32 %p9, %r23, %r3;
                        \\    setp.lt.u32 %p10, %r{d}, %r1;
                        \\    and.pred %p9, %p9, %p10;
                        \\    mov.f32 %f{d}, 0f00000000;
                        \\
                    , .{ 40 + q, h, 30 + q, 64 + 2 * q + h });
                    try addr2(out, 10, 1, try fmtReg(30 + q), 4, "%r23", 5, 4);
                    try out.print("\t@%p9 ld.global.f32 %f{d}, [%rd10];\n", .{64 + 2 * q + h});
                    try out.print(
                        \\    add.u32 %r23, %r17, %r{d};
                        \\    add.u32 %r23, %r23, {d};
                        \\    setp.lt.u32 %p9, %r23, %r3;
                        \\    setp.lt.u32 %p10, %r{d}, %r2;
                        \\    and.pred %p9, %p9, %p10;
                        \\    mov.f32 %f{d}, 0f00000000;
                        \\
                    , .{ 60 + q, h, 50 + q, 96 + 2 * q + h });
                    try addr2(out, 11, 2, "%r23", 6, try fmtReg(50 + q), 7, 4);
                    try out.print("\t@%p9 ld.global.f32 %f{d}, [%rd11];\n", .{96 + 2 * q + h});
                }
            }
        }
    }.f;
    try loadTile(o);
    try o.writeAll(
        \\TILE:
        \\    setp.ge.u32 %p1, %r16, %r11;
        \\    @%p1 bra.uni STORE;
        \\
    );
    const cvt = if (p == .bf16) "cvt.rn.bf16x2.f32" else "cvt.rn.f16x2.f32";
    for (0..8) |q| {
        // The high half is the element of the higher K.
        try o.print("\t{s} %r24, %f{d}, %f{d};\n\tst.shared.b32 [%r{d}], %r24;\n", .{ cvt, 64 + 2 * q + 1, 64 + 2 * q, 70 + q });
        try o.print("\t{s} %r24, %f{d}, %f{d};\n\tst.shared.b32 [%r{d}], %r24;\n", .{ cvt, 96 + 2 * q + 1, 96 + 2 * q, 80 + q });
    }
    try o.writeAll("\tbar.sync 0;\n\tadd.u32 %r17, %r17, 32;\n");
    try loadTile(o);
    // Fragment bases: A at sA + (wm + g) * row + 4 t (%r90), B at sB +
    // (wn + g) * row + 4 t (%r91).
    try o.print(
        \\    add.u32 %r22, %r28, %r26;
        \\    mad.lo.u32 %r90, %r22, {d}, %r14;
        \\    shl.b32 %r23, %r27, 2;
        \\    add.u32 %r90, %r90, %r23;
        \\    add.u32 %r22, %r29, %r26;
        \\    mad.lo.u32 %r91, %r22, {d}, %r15;
        \\    add.u32 %r91, %r91, %r23;
        \\
    , .{ row_bytes, row_bytes });
    const kind = if (p == .bf16) "bf16" else "f16";
    for (0..2) |ks| {
        const kb = ks * 32; // 16 halves
        for (0..4) |i| {
            const rb = i * 16 * row_bytes + kb;
            try o.print(
                \\    ld.shared.b32 %r{d}, [%r90+{d}];
                \\    ld.shared.b32 %r{d}, [%r90+{d}];
                \\    ld.shared.b32 %r{d}, [%r90+{d}];
                \\    ld.shared.b32 %r{d}, [%r90+{d}];
                \\
            , .{ 100 + 4 * i, rb, 101 + 4 * i, rb + 8 * row_bytes, 102 + 4 * i, rb + 16, 103 + 4 * i, rb + 8 * row_bytes + 16 });
        }
        for (0..4) |j| {
            const rb = j * 8 * row_bytes + kb;
            try o.print("\tld.shared.b32 %r{d}, [%r91+{d}];\n\tld.shared.b32 %r{d}, [%r91+{d}];\n", .{ 120 + 2 * j, rb, 121 + 2 * j, rb + 16 });
        }
        for (0..4) |i| for (0..4) |j| {
            const c = 16 * i + 4 * j;
            try o.print(
                \\    mma.sync.aligned.m16n8k16.row.col.f32.{s}.{s}.f32 {{%f{d}, %f{d}, %f{d}, %f{d}}}, {{%r{d}, %r{d}, %r{d}, %r{d}}}, {{%r{d}, %r{d}}}, {{%f{d}, %f{d}, %f{d}, %f{d}}};
                \\
            , .{ kind, kind, c, c + 1, c + 2, c + 3, 100 + 4 * i, 101 + 4 * i, 102 + 4 * i, 103 + 4 * i, 120 + 2 * j, 121 + 2 * j, c, c + 1, c + 2, c + 3 });
        };
    }
    try o.writeAll(
        \\    bar.sync 0;
        \\    add.u32 %r16, %r16, 1;
        \\    bra.uni TILE;
        \\STORE:
        \\
    );
    // C(row, col): row = block row + wm + 16 i + g (+ 8 for e >= 2), col
    // = block column + wn + 8 j + 2 t (+ 1 for odd e).
    for (0..4) |i| for (0..4) |j| for (0..4) |e| {
        const c = 16 * i + 4 * j + e;
        try o.print(
            \\    add.u32 %r24, %r9, %r28;
            \\    add.u32 %r24, %r24, %r26;
            \\    add.u32 %r24, %r24, {d};
            \\    add.u32 %r25, %r10, %r29;
            \\    shl.b32 %r23, %r27, 1;
            \\    add.u32 %r25, %r25, %r23;
            \\    add.u32 %r25, %r25, {d};
            \\    setp.lt.u32 %p11, %r24, %r1;
            \\    setp.lt.u32 %p12, %r25, %r2;
            \\    and.pred %p12, %p12, %p11;
            \\    mul.wide.u32 %rd12, %r24, %r2;
            \\    cvt.u64.u32 %rd13, %r25;
            \\    add.u64 %rd12, %rd12, %rd13;
            \\    shl.b64 %rd12, %rd12, 2;
            \\    add.u64 %rd12, %rd12, %rd3;
            \\
        , .{ 16 * i + (if (e >= 2) @as(usize, 8) else 0), 8 * j + (e & 1) });
        var rb: [8]u8 = undefined;
        try plainNan(o, .f32, std.fmt.bufPrint(&rb, "%f{d}", .{c}) catch unreachable);
        try o.print("\t@%p12 st.global.f32 [%rd12], %f{d};\n", .{c});
    };
    try o.writeAll("\tret;\n}\n\n");
}
