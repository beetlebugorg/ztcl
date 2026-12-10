//! The Metal Shading Language text of the GPU kernels of `ztcl::tensor`
//! on macOS (docs/dev/tensor-gpu.md, "Metal").
//!
//! Each kernel has the name, the parameters, and the grid of the kernel
//! of the same name in `ptx.zig` and `ptx_train.zig`, so `gpu.zig` runs
//! both drivers with the same calls. `metal.zig` packs the parameters
//! with the layout of the PTX entry, and the structs here have the same
//! layout: the pointers are GPU addresses (`device T*`).
//!
//! The kernels are templates in one text (`common`), and `module` writes
//! a small kernel for each name that calls its template. Metal has no
//! f64, so a module has the f32 and the i32 kernels; `gpu.zig` keeps f64
//! tensors on the CPU.
//!
//! The rounding, with the fast math off:
//! - `+`, `-`, `*`, `/`, and `sqrt` round as IEEE 754, so the element
//!   ops, the compares, the copies, the index kernels, and the sums in
//!   the dtype give the bits of the CPU.
//! - The GEMM adds the products of each output in rising K from +0, as
//!   `kernels.matmul`. `fma` uses `fma`. `bf16` and `fp16` round each
//!   input to the format and add the exact products in f32.
//! - Where the CPU and the PTX kernels compute in f64 (the sums of `sum`
//!   and `mean`, the rows of `softmax` and `layernorm`, `adam`, `sgd`),
//!   these kernels compute in two floats (a float and its error, about
//!   48 bits) or with `fma`, and round once. So an f32 result is almost
//!   always the bits of the CPU, and else 1 ulp away.
//! - `exp`, `log`, `tanh`, `sigmoid`, `gelu` and `gelugrad` use the
//!   precise functions of Metal in f32: a few ulp from the CPU.
//! - The NaN of a float result is the plain NaN of `Tensor.plainNans`.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const ptx = @import("ptx.zig");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;

/// The text of a module: the kernels of `ptx.Mod` that Metal has.
pub fn module(a: Allocator, which: ptx.Mod) Allocator.Error![:0]u8 {
    var w: Writer.Allocating = .init(a);
    defer w.deinit();
    write(&w.writer, which) catch return error.OutOfMemory;
    return w.toOwnedSliceSentinel(0);
}

const dts = [_][]const u8{ "f32", "i32" };

/// The tile sizes of the GEMM kernels: a tile of TS by TS outputs for
/// each group of 256 threads. A small matrix takes a small tile, so its
/// groups fill the cores of the GPU (`tileFor`).
pub const tiles = [_]u32{ 128, 64, 32, 16 };

/// The suffix of the name of a GEMM kernel with the tile `ts`: none for
/// 128, the tile of the PTX kernels.
pub fn tileName(ts: u32) []const u8 {
    return switch (ts) {
        128 => "",
        64 => "_t64",
        32 => "_t32",
        else => "_t16",
    };
}

/// The largest tile that gives at least 64 groups to a product of M by
/// N, or 16.
pub fn tileFor(m: u32, n: u32) u32 {
    for (tiles) |ts| {
        const groups = @as(u64, (m + ts - 1) / ts) * ((n + ts - 1) / ts);
        if (groups >= 64) return ts;
    }
    return 16;
}

fn cty(dt: []const u8) []const u8 {
    return if (std.mem.eql(u8, dt, "f32")) "float" else "int";
}

fn write(o: *Writer, which: ptx.Mod) Writer.Error!void {
    try o.writeAll(common);
    const layouts = [_][]const u8{ "nn", "nt", "tn" };
    switch (which) {
        .elem => for (dts) |dt| {
            for (std.meta.fieldNames(ptx.BinOp), 0..) |op, i| {
                try o.print("kernel void bin_{s}_{s}(constant BinArgs<{s}>& p [[buffer(0)]], GRID) {{ bin<{s}>(p, {d}, GRID_ARGS); }}\n", .{ op, dt, cty(dt), cty(dt), i });
            }
            for (std.meta.fieldNames(ptx.UnOp), 0..) |op, i| {
                if (std.mem.eql(u8, dt, "i32") and (std.mem.eql(u8, op, "sqrt") or std.mem.eql(u8, op, "recip"))) continue;
                try o.print("kernel void un_{s}_{s}(constant UnArgs<{s}>& p [[buffer(0)]], GRID) {{ un<{s}>(p, {d}, GRID_ARGS); }}\n", .{ op, dt, cty(dt), cty(dt), i });
            }
        },
        .gemm_f32 => for (layouts, 0..) |l, li| for (tiles) |ts| {
            try o.print("kernel void gemm_f32_{s}{s}(constant GemmArgs<float>& p [[buffer(0)]], GEMM_GRID) {{ threadgroup float As[{d}], Bs[{d}]; gemm<float, {d}, 0, {d}>(p, GEMM_ARGS); }}\n", .{ l, tileName(ts), ts * 8, ts * 8, li, ts });
            try o.print("kernel void gemm_f32_{s}_fma{s}(constant GemmArgs<float>& p [[buffer(0)]], GEMM_GRID) {{ threadgroup float As[{d}], Bs[{d}]; gemm<float, {d}, 1, {d}>(p, GEMM_ARGS); }}\n", .{ l, tileName(ts), ts * 8, ts * 8, li, ts });
        },
        .gemm_i32 => for (layouts, 0..) |l, li| for (tiles) |ts| {
            try o.print("kernel void gemm_i32_{s}{s}(constant GemmArgs<int>& p [[buffer(0)]], GEMM_GRID) {{ threadgroup int As[{d}], Bs[{d}]; gemm<int, {d}, 0, {d}>(p, GEMM_ARGS); }}\n", .{ l, tileName(ts), ts * 8, ts * 8, li, ts });
        },
        .mma => for (layouts, 0..) |l, li| for (tiles) |ts| {
            try o.print("kernel void mma_bf16_{s}{s}(constant GemmArgs<float>& p [[buffer(0)]], GEMM_GRID) {{ threadgroup float As[{d}], Bs[{d}]; gemm<float, {d}, 2, {d}>(p, GEMM_ARGS); }}\n", .{ l, tileName(ts), ts * 8, ts * 8, li, ts });
            try o.print("kernel void mma_f16_{s}{s}(constant GemmArgs<float>& p [[buffer(0)]], GEMM_GRID) {{ threadgroup float As[{d}], Bs[{d}]; gemm<float, {d}, 3, {d}>(p, GEMM_ARGS); }}\n", .{ l, tileName(ts), ts * 8, ts * 8, li, ts });
        },
        .gemm_f64 => {},
        // Metal has no attention kernels: the tape uses the steps.
        .attn => {},
        .train => {
            for ([_][]const u8{ "exp", "log", "tanh", "sigmoid", "gelu" }, 0..) |op, i| {
                try o.print("kernel void un_{s}_f32(constant UnArgs<float>& p [[buffer(0)]], GRID) {{ unmath(p, {d}, GRID_ARGS); }}\n", .{ op, i });
            }
            try o.writeAll(
                \\kernel void gelugrad_f32(constant GeluGradArgs& p [[buffer(0)]], GRID) { gelugrad(p, GRID_ARGS); }
                \\kernel void softmax_f32(constant RowArgs& p [[buffer(0)]], ROW_GRID) { threadgroup float sh[256], sl[256]; rowk(p, 0, ROW_ARGS); }
                \\kernel void logsoftmax_f32(constant RowArgs& p [[buffer(0)]], ROW_GRID) { threadgroup float sh[256], sl[256]; rowk(p, 1, ROW_ARGS); }
                \\kernel void rowsum_f32(constant RowArgs& p [[buffer(0)]], ROW_GRID) { threadgroup float sh[256], sl[256]; rowk(p, 2, ROW_ARGS); }
                \\kernel void rowmean_f32(constant RowArgs& p [[buffer(0)]], ROW_GRID) { threadgroup float sh[256], sl[256]; rowk(p, 3, ROW_ARGS); }
                \\kernel void layernorm_f32(constant LnArgs& p [[buffer(0)]], ROW_GRID) { threadgroup float sh[256], sl[256]; layernorm(p, ROW_ARGS); }
                \\kernel void adam_f32(constant AdamArgs& p [[buffer(0)]], GRID) { adam(p, GRID_ARGS); }
                \\kernel void sgd_f32(constant SgdArgs& p [[buffer(0)]], GRID) { sgd(p, GRID_ARGS); }
                \\
            );
            for (dts) |dt| {
                const c = cty(dt);
                for ([_][]const u8{ "sumt", "sum", "mean", "max", "min", "copy" }, 0..) |k, i| {
                    try o.print("kernel void red_{s}_{s}(constant RedArgs<{s}>& p [[buffer(0)]], GRID) {{ red<{s}>(p, {d}, GRID_ARGS); }}\n", .{ k, dt, c, c, i });
                }
                inline for (.{ "pick", "unpick", "gather" }) |k| {
                    try o.print("kernel void " ++ k ++ "_{s}(constant IdxArgs<{s}>& p [[buffer(0)]], GRID) {{ " ++ k ++ "<{s}>(p, GRID_ARGS); }}\n", .{ dt, c, c });
                }
                try o.print("kernel void onehot_{s}(constant OnehotArgs<{s}>& p [[buffer(0)]], GRID) {{ onehot<{s}>(p, GRID_ARGS); }}\n", .{ dt, c, c });
                try o.print("kernel void ungather_{s}(constant UngatherArgs<{s}>& p [[buffer(0)]], GRID) {{ ungather<{s}>(p, GRID_ARGS); }}\n", .{ dt, c, c });
                try o.print("kernel void unwindow_{s}(constant UnwindowArgs<{s}>& p [[buffer(0)]], GRID) {{ unwindow<{s}>(p, GRID_ARGS); }}\n", .{ dt, c, c });
                try o.print("kernel void scatter_{s}(constant ScatterArgs<{s}>& p [[buffer(0)]], GRID) {{ scatter<{s}>(p, GRID_ARGS); }}\n", .{ dt, c, c });
            }
        },
    }
}

/// The templates and the helpers of each module.
const common =
    \\#include <metal_stdlib>
    \\using namespace metal;
    \\
    \\#define GRID uint3 tg [[threadgroup_position_in_grid]], uint3 ntg [[threadgroups_per_grid]], uint tid [[thread_index_in_threadgroup]], uint3 tpg [[threads_per_threadgroup]]
    \\#define GRID_ARGS tg, ntg, tid, tpg
    \\#define GRID_PARAMS uint3 tg, uint3 ntg, uint tid, uint3 tpg
    \\#define LOOP(n) for (uint i = tg.x * tpg.x + tid; i < (n); i += ntg.x * tpg.x)
    \\#define ROW_GRID uint3 tg [[threadgroup_position_in_grid]], uint tid [[thread_index_in_threadgroup]]
    \\#define ROW_ARGS tg.x, tid, sh, sl
    \\#define GEMM_GRID uint3 tg [[threadgroup_position_in_grid]], uint tid [[thread_index_in_threadgroup]]
    \\#define GEMM_ARGS tg, tid, As, Bs
    \\
    \\// The plain NaN of a float, and nothing for an int.
    \\inline float plain(float x) { return isnan(x) ? as_type<float>(0x7FC00000u) : x; }
    \\inline int plain(int x) { return x; }
    \\
    \\// The wrap of the int ops of the CPU.
    \\inline float wadd(float a, float b) { return a + b; }
    \\inline int wadd(int a, int b) { return as_type<int>(as_type<uint>(a) + as_type<uint>(b)); }
    \\inline float wsub(float a, float b) { return a - b; }
    \\inline int wsub(int a, int b) { return as_type<int>(as_type<uint>(a) - as_type<uint>(b)); }
    \\inline float wmul(float a, float b) { return a * b; }
    \\inline int wmul(int a, int b) { return as_type<int>(as_type<uint>(a) * as_type<uint>(b)); }
    \\inline float wdiv(float a, float b) { return a / b; }
    \\inline int wdiv(int a, int b) { return b == 0 ? 0 : (b == -1 ? wsub(0, a) : a / b); }
    \\
    \\// The value of the bits of an f64 parameter, rounded to the nearest float.
    \\inline float d2f(ulong b) {
    \\    uint sign = uint(b >> 63);
    \\    int e = int((b >> 52) & 0x7FF);
    \\    ulong m = b & 0xFFFFFFFFFFFFFul;
    \\    float s = sign ? -1.0f : 1.0f;
    \\    if (e == 0x7FF) return m ? as_type<float>(0x7FC00000u) : s * INFINITY;
    \\    int e32 = e - 1023 + 127;
    \\    if (e32 >= 255) return s * INFINITY;
    \\    if (e32 <= 0) return s * 0.0f;
    \\    uint mm = uint(m >> 29);
    \\    ulong rest = m & 0x1FFFFFFFul;
    \\    if (rest > 0x10000000ul || (rest == 0x10000000ul && (mm & 1))) mm += 1;
    \\    if (mm == 0x800000u) { mm = 0; e32 += 1; if (e32 >= 255) return s * INFINITY; }
    \\    return as_type<float>((sign << 31) | (uint(e32) << 23) | mm);
    \\}
    \\
    \\// Two floats: a value hi + lo with |lo| <= ulp(hi) / 2.
    \\struct df { float hi; float lo; };
    \\inline df dfAdd(df a, float b) {
    \\    float s = a.hi + b;
    \\    float bb = s - a.hi;
    \\    float e = (a.hi - (s - bb)) + (b - bb);
    \\    e = e + a.lo;
    \\    float h = s + e;
    \\    return df{h, e - (h - s)};
    \\}
    \\inline df dfAdd2(df a, df b) {
    \\    df r = dfAdd(a, b.hi);
    \\    return dfAdd(r, b.lo);
    \\}
    \\// (hi + lo) / n, rounded to a float.
    \\inline float dfDiv(df a, float n) {
    \\    float q = a.hi / n;
    \\    float p = q * n;
    \\    float pe = fma(q, n, -p);
    \\    float r = ((a.hi - p) - pe) + a.lo;
    \\    return q + r / n;
    \\}
    \\
    \\template <typename T> struct BinArgs { device T* a; device T* b; device T* o; uint n; uint rank; uint dims[8]; uint as[8]; uint bs[8]; };
    \\template <typename T> void bin(constant BinArgs<T>& p, int op, GRID_PARAMS) {
    \\    LOOP(p.n) {
    \\        uint ia = i, ib = i;
    \\        if (p.rank != 0) {
    \\            uint r = i; ia = 0; ib = 0;
    \\            for (int d = 7; d >= 0; d--) {
    \\                if (uint(d) < p.rank) { uint q = r % p.dims[d]; r = r / p.dims[d]; ia += q * p.as[d]; ib += q * p.bs[d]; }
    \\            }
    \\        }
    \\        T x = p.a[ia], y = p.b[ib], z;
    \\        switch (op) {
    \\            case 0: z = wadd(x, y); break;
    \\            case 1: z = wsub(x, y); break;
    \\            case 2: z = wmul(x, y); break;
    \\            case 3: z = wdiv(x, y); break;
    \\            case 4: z = x > y ? x : y; break;
    \\            case 5: z = x < y ? x : y; break;
    \\            case 6: z = x > y ? T(1) : T(0); break;
    \\            case 7: z = x < y ? T(1) : T(0); break;
    \\            case 8: z = x >= y ? T(1) : T(0); break;
    \\            case 9: z = x <= y ? T(1) : T(0); break;
    \\            default: z = x == y ? T(1) : T(0); break;
    \\        }
    \\        p.o[i] = plain(z);
    \\    }
    \\}
    \\
    \\template <typename T> struct UnArgs { device T* a; device T* o; uint n; };
    \\template <typename T> void un(constant UnArgs<T>& p, int op, GRID_PARAMS) {
    \\    LOOP(p.n) {
    \\        T x = p.a[i], z;
    \\        switch (op) {
    \\            case 0: z = wsub(T(0), x); if (is_floating_point_v<T>) z = -x; break;
    \\            case 1: z = x < T(0) ? wsub(T(0), x) : x; if (is_floating_point_v<T>) z = abs(x); break;
    \\            case 2: z = x > T(0) ? x : T(0); break;
    \\            case 3: z = x > T(0) ? T(1) : T(0); break;
    \\            case 4: z = wmul(x, x); break;
    \\            case 5: z = x > T(0) ? T(1) : (x < T(0) ? T(-1) : T(0)); break;
    \\            case 6: z = T(sqrt(float(x))); break;
    \\            default: z = wdiv(T(1), x); break;
    \\        }
    \\        p.o[i] = plain(z);
    \\    }
    \\}
    \\
    \\// C = A B: a tile of 128 by 128 for each group of 256 threads, and 8
    \\// by 8 outputs for each thread at the rows ty + 16 r and the columns
    \\// tx + 16 c. L is the layout (0 nn, 1 nt, 2 tn). M is the mode: 0 a
    \\// product then an add, 1 fma, 2 bf16 inputs, 3 fp16 inputs.
    \\template <typename T> struct GemmArgs { device T* a; device T* b; device T* c; uint m; uint n; uint k; uint sai; uint sak; uint sbk; uint sbj; };
    \\inline float roundIn(float x, int mode) {
    \\    if (mode == 2) {
    \\        uint u = as_type<uint>(x);
    \\        if (isnan(x)) return x;
    \\        u += 0x7FFFu + ((u >> 16) & 1u);
    \\        return as_type<float>(u & 0xFFFF0000u);
    \\    }
    \\    if (mode == 3) return float(half(x));
    \\    return x;
    \\}
    \\inline int roundIn(int x, int mode) { return x; }
    \\// A product rounded by itself, then an add: no fma.
    \\inline float prod(float a, float b) { return a * b; }
    \\inline int prod(int a, int b) { return wmul(a, b); }
    \\inline float fmaOf(float a, float b, float c) { return fma(a, b, c); }
    \\inline int fmaOf(int a, int b, int c) { return wadd(c, wmul(a, b)); }
    \\template <typename T, int L, int M, int TS> void gemm(constant GemmArgs<T>& p, uint3 tg, uint tid, threadgroup T* As, threadgroup T* Bs) {
    \\    const int R = TS / 16;
    \\    uint tx = tid % 16, ty = tid / 16;
    \\    uint row0 = tg.y * TS, col0 = tg.x * TS;
    \\    T acc[R][R];
    \\    for (int r = 0; r < R; r++) for (int c = 0; c < R; c++) acc[r][c] = T(0);
    \\    for (uint k0 = 0; k0 < p.k; k0 += 8) {
    \\        for (int j = 0; j * 256 < TS * 8; j++) {
    \\            uint e = tid + 256 * j;
    \\            if (e >= uint(TS * 8)) break;
    \\            uint ar, ak, bk, bc;
    \\            if (L == 2) { ar = e % TS; ak = e / TS; } else { ar = e / 8; ak = e % 8; }
    \\            if (L == 1) { bc = e / 8; bk = e % 8; } else { bk = e / TS; bc = e % TS; }
    \\            uint gi = row0 + ar, gk = k0 + ak;
    \\            As[ak * TS + ar] = (gi < p.m && gk < p.k) ? roundIn(p.a[gi * p.sai + gk * p.sak], M) : T(0);
    \\            uint gj = col0 + bc, gk2 = k0 + bk;
    \\            Bs[bk * TS + bc] = (gj < p.n && gk2 < p.k) ? roundIn(p.b[gk2 * p.sbk + gj * p.sbj], M) : T(0);
    \\        }
    \\        threadgroup_barrier(mem_flags::mem_threadgroup);
    \\        for (int kk = 0; kk < 8; kk++) {
    \\            T av[R], bv[R];
    \\            for (int r = 0; r < R; r++) av[r] = As[kk * TS + ty + 16 * r];
    \\            for (int c = 0; c < R; c++) bv[c] = Bs[kk * TS + tx + 16 * c];
    \\            for (int r = 0; r < R; r++) for (int c = 0; c < R; c++) {
    \\                if (M == 0) acc[r][c] = wadd(acc[r][c], prod(av[r], bv[c]));
    \\                else acc[r][c] = fmaOf(av[r], bv[c], acc[r][c]);
    \\            }
    \\        }
    \\        threadgroup_barrier(mem_flags::mem_threadgroup);
    \\    }
    \\    for (int r = 0; r < R; r++) {
    \\        uint gi = row0 + ty + 16 * r;
    \\        if (gi >= p.m) continue;
    \\        for (int c = 0; c < R; c++) {
    \\            uint gj = col0 + tx + 16 * c;
    \\            if (gj < p.n) p.c[gi * p.n + gj] = plain(acc[r][c]);
    \\        }
    \\    }
    \\}
    \\
    \\template <typename T> struct RedArgs { device T* a; device T* o; uint n; uint nk; uint nr; uint count; uint kd[8]; uint ks[8]; uint rd[8]; uint rs[8]; };
    \\template <typename T> void red(constant RedArgs<T>& p, int kind, GRID_PARAMS) {
    \\    LOOP(p.n) {
    \\        uint r = i, base = 0;
    \\        for (int d = 7; d >= 0; d--) if (p.nk > uint(d)) { uint q = r % p.kd[d]; r /= p.kd[d]; base += q * p.ks[d]; }
    \\        T acc = T(0);
    \\        df s = df{0.0f, 0.0f};
    \\        int isum = 0;
    \\        for (uint c = 0; c < p.count; c++) {
    \\            uint q2 = c, off = base;
    \\            for (int d = 7; d >= 0; d--) if (p.nr > uint(d)) { uint q = q2 % p.rd[d]; q2 /= p.rd[d]; off += q * p.rs[d]; }
    \\            T x = p.a[off];
    \\            switch (kind) {
    \\                case 0: acc = wadd(acc, x); break;
    \\                case 1: case 2: if (is_floating_point_v<T>) s = dfAdd(s, float(x)); else isum = wadd(isum, int(x)); break;
    \\                case 3: if (c == 0 || x > acc) acc = x; break;
    \\                case 4: if (c == 0 || x < acc) acc = x; break;
    \\                default: acc = x; break;
    \\            }
    \\        }
    \\        if (kind == 1 || kind == 2) {
    \\            if (is_floating_point_v<T>) acc = T(kind == 2 && p.count != 0 ? dfDiv(s, float(p.count)) : s.hi);
    \\            else acc = T(kind == 2 && p.count != 0 ? int(long(isum) / long(p.count)) : isum);
    \\        }
    \\        p.o[i] = kind == 5 ? acc : plain(acc);
    \\    }
    \\}
    \\
    \\// A tree sum of the two floats of each thread over the 256 threads.
    \\inline df groupSum(df v, threadgroup float* sh, threadgroup float* sl, uint tid) {
    \\    sh[tid] = v.hi; sl[tid] = v.lo;
    \\    threadgroup_barrier(mem_flags::mem_threadgroup);
    \\    for (uint s = 128; s > 0; s >>= 1) {
    \\        if (tid < s) { df r = dfAdd2(df{sh[tid], sl[tid]}, df{sh[tid + s], sl[tid + s]}); sh[tid] = r.hi; sl[tid] = r.lo; }
    \\        threadgroup_barrier(mem_flags::mem_threadgroup);
    \\    }
    \\    df r = df{sh[0], sl[0]};
    \\    threadgroup_barrier(mem_flags::mem_threadgroup);
    \\    return r;
    \\}
    \\
    \\struct RowArgs { device float* a; device float* o; uint cols; };
    \\// 0 softmax, 1 logsoftmax, 2 sum, 3 mean: the row tg of 256 threads.
    \\void rowk(constant RowArgs& p, int kind, uint row, uint tid, threadgroup float* sh, threadgroup float* sl) {
    \\    device float* a = p.a + ulong(row) * p.cols;
    \\    uint n = p.cols;
    \\    if (kind >= 2) {
    \\        df s = df{0.0f, 0.0f};
    \\        for (uint c = tid; c < n; c += 256) s = dfAdd(s, a[c]);
    \\        s = groupSum(s, sh, sl, tid);
    \\        float r = kind == 3 ? dfDiv(s, float(n)) : s.hi;
    \\        if (tid == 0) p.o[row] = plain(r);
    \\        return;
    \\    }
    \\    device float* o = p.o + ulong(row) * p.cols;
    \\    float m = -INFINITY;
    \\    for (uint c = tid; c < n; c += 256) { float x = a[c]; if (x > m) m = x; }
    \\    sh[tid] = m;
    \\    threadgroup_barrier(mem_flags::mem_threadgroup);
    \\    for (uint s = 128; s > 0; s >>= 1) {
    \\        if (tid < s) sh[tid] = max(sh[tid], sh[tid + s]);
    \\        threadgroup_barrier(mem_flags::mem_threadgroup);
    \\    }
    \\    m = sh[0];
    \\    threadgroup_barrier(mem_flags::mem_threadgroup);
    \\    df s = df{0.0f, 0.0f};
    \\    for (uint c = tid; c < n; c += 256) {
    \\        float e = exp(a[c] - m);
    \\        s = dfAdd(s, e);
    \\        if (kind == 0) o[c] = e;
    \\    }
    \\    s = groupSum(s, sh, sl, tid);
    \\    float t = s.hi;
    \\    float lt = log(t);
    \\    for (uint c = tid; c < n; c += 256) {
    \\        float z = kind == 0 ? o[c] / t : (a[c] - m) - lt;
    \\        o[c] = plain(z);
    \\    }
    \\}
    \\
    \\struct LnArgs { device float* a; device float* w; device float* b; device float* o; uint cols; ulong eps; };
    \\void layernorm(constant LnArgs& p, uint row, uint tid, threadgroup float* sh, threadgroup float* sl) {
    \\    device float* a = p.a + ulong(row) * p.cols;
    \\    device float* o = p.o + ulong(row) * p.cols;
    \\    uint n = p.cols;
    \\    df s = df{0.0f, 0.0f};
    \\    for (uint c = tid; c < n; c += 256) s = dfAdd(s, a[c]);
    \\    s = groupSum(s, sh, sl, tid);
    \\    float mu = dfDiv(s, float(n));
    \\    df q = df{0.0f, 0.0f};
    \\    for (uint c = tid; c < n; c += 256) { float d = a[c] - mu; o[c] = d; q = dfAdd(q, d * d); }
    \\    q = groupSum(q, sh, sl, tid);
    \\    float v = dfDiv(q, float(n));
    \\    // 1 / sqrt(v + eps), with v + eps in two floats.
    \\    float e = d2f(p.eps);
    \\    df ve = dfAdd(df{v, 0.0f}, e);
    \\    float sq = sqrt(ve.hi);
    \\    sq = sq + (ve.hi - sq * sq + ve.lo) / (2.0f * sq);
    \\    float f = 1.0f / sq;
    \\    for (uint c = tid; c < n; c += 256) o[c] = plain(o[c] * f * p.w[c] + p.b[c]);
    \\}
    \\
    \\// gelu = 0.5 x (1 + tanh z) with z = 0.7978845608028654 (x + 0.044715 x^3).
    \\// 1 + tanh z = 2 s and 1 - tanh z = 2 t, with s = 1 / (1 + e^-2z) and
    \\// t = 1 / (1 + e^2z): no cancellation when tanh z is near -1 or 1.
    \\inline float geluZ(float x) { return 0.7978845608028654f * (x + 0.044715f * x * x * x); }
    \\inline float geluS(float x) { return 1.0f / (1.0f + exp(-2.0f * geluZ(x))); }
    \\inline float geluT(float x) { return 1.0f / (1.0f + exp(2.0f * geluZ(x))); }
    \\void unmath(constant UnArgs<float>& p, int op, GRID_PARAMS) {
    \\    LOOP(p.n) {
    \\        float x = p.a[i], z;
    \\        switch (op) {
    \\            case 0: z = exp(x); break;
    \\            case 1: z = log(x); break;
    \\            case 2: z = tanh(x); break;
    \\            case 3: z = 1.0f / (1.0f + exp(-x)); break;
    \\            default: z = x * geluS(x); break;
    \\        }
    \\        p.o[i] = plain(z);
    \\    }
    \\}
    \\
    \\struct GeluGradArgs { device float* g; device float* a; device float* o; uint n; };
    \\void gelugrad(constant GeluGradArgs& p, GRID_PARAMS) {
    \\    LOOP(p.n) {
    \\        float x = p.a[i], g = p.g[i];
    \\        float s = geluS(x), t = geluT(x);
    \\        // 0.5 (1 + th) + 0.5 x (1 - th^2) 0.7978845608028654 (1 + 0.134145 x^2),
    \\        // with 1 - th^2 = (1 - th) (1 + th) = 4 s t.
    \\        float d = s + 2.0f * x * s * t * 0.7978845608028654f * (1.0f + 0.134145f * x * x);
    \\        p.o[i] = plain(g * d);
    \\    }
    \\}
    \\
    \\struct AdamArgs { device float* p; device float* g; device float* m; device float* v; device float* po; device float* mo; device float* vo; uint n; ulong f[7]; };
    \\void adam(constant AdamArgs& a, GRID_PARAMS) {
    \\    float lr = d2f(a.f[0]), b1 = d2f(a.f[1]), b2 = d2f(a.f[2]), eps = d2f(a.f[3]), decay = d2f(a.f[4]), c1 = d2f(a.f[5]), c2 = d2f(a.f[6]);
    \\    float ib1 = 1.0f - b1, ib2 = 1.0f - b2, ld = lr * decay;
    \\    LOOP(a.n) {
    \\        float p = a.p[i], g = a.g[i];
    \\        float m = fma(b1, a.m[i], ib1 * g);
    \\        float v = fma(b2, a.v[i], ib2 * (g * g));
    \\        float u = lr * (m * c1) / (sqrt(v * c2) + eps);
    \\        float np = fma(-ld, p, p) - u;
    \\        a.po[i] = plain(np);
    \\        a.mo[i] = plain(m);
    \\        a.vo[i] = plain(v);
    \\    }
    \\}
    \\
    \\struct SgdArgs { device float* p; device float* g; device float* m; device float* po; device float* mo; uint n; ulong f[4]; };
    \\void sgd(constant SgdArgs& a, GRID_PARAMS) {
    \\    float lr = d2f(a.f[0]), mu = d2f(a.f[1]), decay = d2f(a.f[2]);
    \\    bool nest = a.f[3] != 0 && a.f[3] != 0x8000000000000000ul;
    \\    LOOP(a.n) {
    \\        float p = a.p[i];
    \\        float d = fma(decay, p, a.g[i]);
    \\        float m = fma(mu, a.m[i], d);
    \\        float u = nest ? fma(mu, m, d) : m;
    \\        a.po[i] = plain(fma(-lr, u, p));
    \\        a.mo[i] = plain(m);
    \\    }
    \\}
    \\
    \\template <typename T> struct IdxArgs { device T* a; device int* idx; device T* o; uint n; uint cols; };
    \\template <typename T> void pick(constant IdxArgs<T>& p, GRID_PARAMS) {
    \\    LOOP(p.n) p.o[i] = p.a[i * p.cols + uint(p.idx[i])];
    \\}
    \\template <typename T> void unpick(constant IdxArgs<T>& p, GRID_PARAMS) {
    \\    LOOP(p.n) p.o[i * p.cols + uint(p.idx[i])] = p.a[i];
    \\}
    \\template <typename T> void gather(constant IdxArgs<T>& p, GRID_PARAMS) {
    \\    LOOP(p.n) { uint r = i / p.cols, c = i % p.cols; p.o[i] = p.a[ulong(uint(p.idx[r])) * p.cols + c]; }
    \\}
    \\template <typename T> struct OnehotArgs { device int* idx; device T* o; uint n; uint cols; };
    \\template <typename T> void onehot(constant OnehotArgs<T>& p, GRID_PARAMS) {
    \\    LOOP(p.n) p.o[i * p.cols + uint(p.idx[i])] = T(1);
    \\}
    \\template <typename T> struct UngatherArgs { device T* g; device uint* start; device uint* list; device T* o; uint n; uint cols; };
    \\template <typename T> void ungather(constant UngatherArgs<T>& p, GRID_PARAMS) {
    \\    LOOP(p.n) {
    \\        uint r = i / p.cols, c = i % p.cols;
    \\        T acc = T(0);
    \\        for (uint k = p.start[r]; k < p.start[r + 1]; k++) acc = wadd(acc, p.g[p.list[k] * p.cols + c]);
    \\        p.o[i] = plain(acc);
    \\    }
    \\}
    \\template <typename T> struct UnwindowArgs { device T* g; device T* o; uint n; uint cols; uint w; uint rows; };
    \\template <typename T> void unwindow(constant UnwindowArgs<T>& p, GRID_PARAMS) {
    \\    LOOP(p.n) {
    \\        uint row = i / p.cols, c = i % p.cols;
    \\        uint r = row < p.w ? 0 : row + 1 - p.w;
    \\        uint end = min(row + 1, p.rows);
    \\        T acc = T(0);
    \\        for (; r < end; r++) acc = wadd(acc, p.g[r * (p.w * p.cols) + (row - r) * p.cols + c]);
    \\        p.o[i] = plain(acc);
    \\    }
    \\}
    \\template <typename T> struct ScatterArgs { device T* rows; device int* dst; device int* src; device T* o; uint n; uint cols; };
    \\template <typename T> void scatter(constant ScatterArgs<T>& p, GRID_PARAMS) {
    \\    LOOP(p.n) {
    \\        uint k = i / p.cols, c = i % p.cols;
    \\        p.o[uint(p.dst[k]) * p.cols + c] = p.rows[uint(p.src[k]) * p.cols + c];
    \\    }
    \\}
    \\
;
