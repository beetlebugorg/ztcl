//! The numeric kernels of the speech models: a matmul with the weights
//! of a file, RMSNorm, RoPE, attention, and the activations.
//!
//! - Weights stay in the map of the file, in BF16 or F32 (`Mat`).
//! - The loops are in `matmul.zig`, in a form for each kind of CPU
//!   (`cpu_*.zig`). `loops` picks one at run time.
//! - `linear` splits the output columns into parts and runs the parts on
//!   the thread pool of `ztcl::tensor` (`tensor/pool.zig`). Each output
//!   element has one sum in a fixed order, so the count of threads does
//!   not change the bits. The input rows go in blocks of 32 that stay in
//!   the cache.
//! - With `-weights int8` of `load`, `quantizeAll` turns each big matrix
//!   into int8 with one scale for each row (each output channel): the
//!   largest absolute value of the row maps to 127. Each row of the input
//!   goes to int8 in the same way, so the sums are integers.
//! - The activations are f32, row by row.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const builtin = @import("builtin");
const pool = @import("../tensor/pool.zig");
const mm = @import("speech_matmul");

pub const WType = mm.WType;
pub const bf16 = mm.bf16;
pub const Attn = mm.Attn;
pub const Gate = mm.Gate;

/// The loops of one kind of CPU.
const Loops = struct {
    linear: *const fn (j: *const mm.Job, lo: usize, hi: usize) void,
    quantRow: *const fn (q: [*]i8, x: []const f32) f32,
    gate: *const fn (g: Gate, a: []f32, b: [*]const f32) void,
    attn: *const fn (a: *const Attn, p: usize) void,
    tap: *const fn (out: []f32, a: [*]const f32, w: [*]const f32) void,

    fn of(comptime m: type) Loops {
        return .{ .linear = m.linear, .quantRow = m.quantRow, .gate = m.gate, .attn = m.attn, .tap = m.tap };
    }
};

/// The loops for each CPU of the target.
const plain = struct {
    fn linear(j: *const mm.Job, lo: usize, hi: usize) void {
        mm.part(.plain, j, lo, hi);
    }
    fn quantRow(q: [*]i8, x: []const f32) f32 {
        return mm.quantRow(q, x);
    }
    fn gate(g: Gate, a: []f32, b: [*]const f32) void {
        mm.gate(g, a, b);
    }
    fn attn(a: *const Attn, p: usize) void {
        mm.attn(.plain, a, p);
    }
    fn tap(out: []f32, a: [*]const f32, w: [*]const f32) void {
        mm.tap(.plain, out, a, w);
    }
};

/// The forms of this build, the best first, and `plain` last. Only the LLVM
/// backend builds the vector code of the CPU modules.
const Form = struct { isa: mm.Isa, loops: Loops };
const forms: []const Form = blk: {
    const last: Form = .{ .isa = .plain, .loops = Loops.of(plain) };
    if (builtin.zig_backend != .stage2_llvm) break :blk &.{last};
    break :blk switch (builtin.cpu.arch) {
        .x86_64 => &.{
            .{ .isa = .vnni, .loops = Loops.of(@import("speech_avx512")) },
            .{ .isa = .avxvnni, .loops = Loops.of(@import("speech_avxvnni")) },
            .{ .isa = .avx2, .loops = Loops.of(@import("speech_avx2")) },
            last,
        },
        .aarch64 => &.{ .{ .isa = .dotprod, .loops = Loops.of(@import("speech_dotprod")) }, last },
        else => &.{last},
    };
};

/// The index in `forms` of the CPU, plus 1.
var picked: std.atomic.Value(u8) = .init(0);

fn loops() *const Loops {
    var i = picked.load(.monotonic);
    if (i == 0) {
        i = for (forms, 1..) |f, k| {
            if (cpu.has(f.isa)) break @intCast(k);
        } else unreachable;
        picked.store(i, .monotonic);
    }
    return &forms[i - 1].loops;
}

/// The name of the loops that the kernels use on this CPU.
pub fn isaName() []const u8 {
    _ = loops();
    return @tagName(forms[picked.load(.monotonic) - 1].isa);
}

const cpu = @import("cpu.zig");

/// A weight matrix of `rows` x `cols`, row by row, in the bytes of a file.
pub const Mat = struct {
    dtype: WType,
    data: []const u8,
    rows: usize,
    cols: usize,
    /// The scale and the sum of each row, for `.i8`.
    scale: []const f32 = &.{},
    sum: []const i32 = &.{},

    /// Element (r, c) as f32.
    pub fn at(m: Mat, r: usize, c: usize) f32 {
        const i = r * m.cols + c;
        return switch (m.dtype) {
            .bf16 => bf16(@as([*]align(1) const u16, @ptrCast(m.data.ptr))[i]),
            .f32 => @as([*]align(1) const f32, @ptrCast(m.data.ptr))[i],
            .i8 => @as(f32, @floatFromInt(@as([*]const i8, @ptrCast(m.data.ptr))[i])) * m.scale[r],
        };
    }

    /// Row r as f32, into `out`.
    pub fn row(m: Mat, r: usize, out: []f32) void {
        m.part(r, 0, out);
    }

    /// The values of row r from column c on.
    fn part(m: Mat, r: usize, c: usize, out: []f32) void {
        const i = r * m.cols + c;
        switch (m.dtype) {
            .bf16 => for (out, @as([*]align(1) const u16, @ptrCast(m.data.ptr)) + i) |*o, v| {
                o.* = bf16(v);
            },
            .f32 => @memcpy(out, @as([*]align(1) const f32, @ptrCast(m.data.ptr))[i..][0..out.len]),
            .i8 => for (out, @as([*]const i8, @ptrCast(m.data.ptr)) + i) |*o, v| {
                o.* = @as(f32, @floatFromInt(v)) * m.scale[r];
            },
        }
    }
};

/// The memory for the int8 input of a matmul. It grows to the largest
/// input. `failed` is true after a lack of memory: the results are then
/// wrong, and the caller must give up the pass (`check`).
pub const Room = struct {
    gpa: std.mem.Allocator,
    q: std.array_list.Aligned(i8, .@"64") = .empty,
    scale: std.ArrayList(f32) = .empty,
    failed: bool = false,

    pub fn deinit(r: *Room) void {
        r.q.deinit(r.gpa);
        r.scale.deinit(r.gpa);
    }

    fn lack(r: *Room, out: []f32) void {
        r.failed = true;
        @memset(out, 0);
    }

    pub fn check(r: *const Room) error{OutOfMemory}!void {
        if (r.failed) return error.OutOfMemory;
    }
};

/// Threads and memory for the kernels: the caller sets the threads from
/// `Interp.tensor_threads`.
pub const Ctx = struct {
    threads: u32 = 1,
    room: *Room,
    /// Gives true when the pass must stop (`speech.Options.stop`).
    stop: ?*const fn (ctx: ?*anyopaque) bool = null,
    stop_ctx: ?*anyopaque = null,
};

const LinearJob = struct {
    j: mm.Job,
    f: *const Loops,
    per: usize,

    fn part(c: *const anyopaque, p: usize) void {
        const l: *const LinearJob = @ptrCast(@alignCast(c));
        const lo = p * l.per;
        l.f.linear(&l.j, lo, @min(l.j.rows, lo + l.per));
    }
};

/// out[t][n] = sum_k x[t][k] w[n][k] + bias[n], for t < T.
pub fn linear(ctx: Ctx, out: []f32, x: []const f32, T: usize, w: Mat, bias: ?[]const f32) void {
    linearWith(loops(), ctx, out, x, T, w, bias);
}

fn linearWith(f: *const Loops, ctx: Ctx, out: []f32, x: []const f32, T: usize, w: Mat, bias: ?[]const f32) void {
    std.debug.assert(x.len >= T * w.cols and out.len >= T * w.rows);
    var job: LinearJob = .{ .f = f, .per = undefined, .j = .{
        .dtype = w.dtype,
        .out = out.ptr,
        .x = x.ptr,
        .t = T,
        .w = w.data.ptr,
        .rows = w.rows,
        .cols = w.cols,
        .bias = if (bias) |b| b.ptr else null,
    } };
    if (w.dtype == .i8) {
        const r = ctx.room;
        r.q.resize(r.gpa, @max(r.q.items.len, T * w.cols)) catch return r.lack(out);
        r.scale.resize(r.gpa, @max(r.scale.items.len, T)) catch return r.lack(out);
        for (0..T) |t| r.scale.items[t] = f.quantRow(r.q.items.ptr + t * w.cols, x[t * w.cols ..][0..w.cols]);
        job.j.q = r.q.items.ptr;
        job.j.qs = r.scale.items.ptr;
        job.j.scale = w.scale.ptr;
        job.j.sum = w.sum.ptr;
    }
    // A part has a multiple of 4 rows, the most rows of a tile.
    const parts = @max(1, @min(w.rows / 16, @as(usize, ctx.threads) * 8));
    job.per = std.mem.alignForward(usize, (w.rows + parts - 1) / parts, 4);
    pool.run(ctx.threads, (w.rows + job.per - 1) / job.per, &job, LinearJob.part);
}

/// Calls f(state, lo, hi) on parts of the rows 0..n, on the threads of
/// `ctx`. Each row is the work of one call, so the count of threads does
/// not change the result.
pub fn rows(ctx: Ctx, n: usize, state: anytype, comptime f: anytype) void {
    rowsOn(ctx.threads, n, state, f);
}

pub fn rowsOn(threads: u32, n: usize, state: anytype, comptime f: anytype) void {
    const J = struct {
        state: @TypeOf(state),
        n: usize,
        per: usize,
        fn part(c: *const anyopaque, p: usize) void {
            const j: *const @This() = @ptrCast(@alignCast(c));
            f(j.state, p * j.per, @min(j.n, (p + 1) * j.per));
        }
    };
    if (n == 0) return;
    const j: J = .{ .state = state, .n = n, .per = (n + threads * 2 - 1) / (threads * 2) };
    pool.run(threads, (n + j.per - 1) / j.per, &j, J.part);
}

/// The gate `g` on each element (`mm.Gate`).
pub fn gate(g: Gate, a: []f32, b: []const f32) void {
    std.debug.assert(g == .silu or b.len >= a.len);
    loops().gate(g, a, b.ptr);
}

/// out += a * w, element by element.
pub fn tap(out: []f32, a: []const f32, w: []const f32) void {
    std.debug.assert(a.len >= out.len and w.len >= out.len);
    loops().tap(out, a.ptr, w.ptr);
}

const QuantJob = struct {
    m: Mat,
    q: []i8,
    scale: []f32,
    sum: []i32,

    fn part(c: *const anyopaque, r: usize) void {
        const j: *const QuantJob = @ptrCast(@alignCast(c));
        const K = j.m.cols;
        const q = j.q[r * K ..][0..K];
        // In pieces that fit the stack.
        var buf: [1024]f32 = undefined;
        var big: f32 = 0;
        var at: usize = 0;
        while (at < K) : (at += buf.len) {
            const n = @min(buf.len, K - at);
            j.m.part(r, at, buf[0..n]);
            for (buf[0..n]) |v| big = @max(big, @abs(v));
        }
        const s = if (big > 0) big / 127 else 1;
        var sum: i32 = 0;
        at = 0;
        while (at < K) : (at += buf.len) {
            const n = @min(buf.len, K - at);
            j.m.part(r, at, buf[0..n]);
            for (q[at..][0..n], buf[0..n]) |*o, v| {
                const f = std.math.clamp(v * (1 / s), -127, 127);
                o.* = @intFromFloat(f + @as(f32, if (f < 0) -0.5 else 0.5));
                sum += o.*;
            }
        }
        j.scale[r] = s;
        j.sum[r] = sum;
    }
};

/// The matrix `m` in int8 with one scale for each row, in memory of `a`,
/// on at most `threads` threads.
pub fn quantize(a: std.mem.Allocator, threads: u32, m: Mat) std.mem.Allocator.Error!Mat {
    const j: QuantJob = .{ .m = m, .q = try a.alignedAlloc(i8, .@"64", m.rows * m.cols), .scale = try a.alloc(f32, m.rows), .sum = try a.alloc(i32, m.rows) };
    pool.run(threads, m.rows, &j, QuantJob.part);
    return .{ .dtype = .i8, .data = std.mem.sliceAsBytes(j.q), .rows = m.rows, .cols = m.cols, .scale = j.scale, .sum = j.sum };
}

/// Turns each matrix of the weights `p` (a pointer to a model struct)
/// into int8: the fields of type `Mat` and `?Mat`, and the slices of
/// `Mat` and the slices and arrays of structs with them, 6 levels deep. A field with a name
/// that ends in `_pos` (a table of positions, not a matmul) and a matrix
/// of fewer than 64 columns stay as they are.
pub fn quantizeAll(a: std.mem.Allocator, threads: u32, p: anytype) std.mem.Allocator.Error!void {
    return walk(a, threads, p, 6);
}

fn walk(a: std.mem.Allocator, threads: u32, p: anytype, comptime depth: u32) std.mem.Allocator.Error!void {
    const T = @TypeOf(p.*);
    if (T == Mat) {
        if (p.dtype != .i8 and p.cols >= 64) p.* = try quantize(a, threads, p.*);
        return;
    }
    if (depth == 0) return;
    switch (@typeInfo(T)) {
        .@"struct" => |info| inline for (info.field_names) |name| {
            if (comptime !std.mem.endsWith(u8, name, "_pos")) try walk(a, threads, &@field(p.*, name), depth - 1);
        },
        .optional => |o| if (o.child == Mat) {
            if (p.*) |*v| try walk(a, threads, v, depth - 1);
        },
        .array => for (p) |*e| try walk(a, threads, e, depth - 1),
        .pointer => |pi| if (pi.size == .slice and !pi.attrs.@"const" and (pi.child == Mat or @typeInfo(pi.child) == .@"struct")) {
            for (p.*) |*e| try walk(a, threads, e, depth - 1);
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

const lanes = 16;
const V = @Vector(lanes, f32);

pub fn dot(a: []const f32, b: []const f32) f32 {
    var acc: V = @splat(0);
    var i: usize = 0;
    while (i + lanes <= a.len) : (i += lanes) acc += @as(V, a[i..][0..lanes].*) * @as(V, b[i..][0..lanes].*);
    var s = @reduce(.Add, acc);
    while (i < a.len) : (i += 1) s += a[i] * b[i];
    return s;
}

fn attnPart(c: *const anyopaque, p: usize) void {
    loops().attn(@ptrCast(@alignCast(c)), p);
}

pub fn attention(ctx: Ctx, a: *const Attn) void {
    pool.run(ctx.threads, a.parts(), a, attnPart);
}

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
    var room: Room = .{ .gpa = gpa };
    defer room.deinit();
    linear(.{ .threads = 1, .room = &room }, o1, &x, T, m, &bias);
    linear(.{ .threads = 4, .room = &room }, o4, &x, T, m, &bias);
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
    var room: Room = .{ .gpa = std.testing.allocator };
    attention(.{ .room = &room }, &a);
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
    const q = try quantize(arena.allocator(), 1, m);
    var y0: [3 * N]f32 = undefined;
    var y1: [3 * N]f32 = undefined;
    var room: Room = .{ .gpa = gpa };
    defer room.deinit();
    linear(.{ .room = &room }, &y0, &x, 3, m, null);
    linear(.{ .room = &room }, &y1, &x, 3, q, null);
    for (y0, y1) |a, b| try std.testing.expectApproxEqAbs(a, b, 0.05);
    try std.testing.expectApproxEqAbs(m.at(2, 9), q.at(2, 9), 0.01);
}

test "kernels: each form of the CPU gives the same int8 matmul, and close f32 ones" {
    const gpa = std.testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var room: Room = .{ .gpa = a };
    var prng = std.Random.DefaultPrng.init(7);
    const r = prng.random();
    // Counts around the vectors of 16, 32, and 64, and the tiles of 1 to 6.
    for ([_][3]usize{ .{ 1, 1, 1 }, .{ 7, 5, 64 }, .{ 5, 19, 100 }, .{ 40, 21, 191 }, .{ 3, 48, 768 } }) |z| {
        const T, const N, const K = z;
        const w = try a.alloc(f32, N * K);
        const x = try a.alloc(f32, T * K);
        // The largest values with each sign, so a sum in 16 bits would overflow.
        for (w) |*v| v.* = if (r.boolean()) r.float(f32) - 0.5 else if (r.boolean()) @as(f32, 0.5) else -0.5;
        for (x) |*v| v.* = if (r.boolean()) r.float(f32) * 6 - 3 else if (r.boolean()) @as(f32, 3) else -3;
        const f: Mat = .{ .dtype = .f32, .data = std.mem.sliceAsBytes(w), .rows = N, .cols = K };
        const q = try quantize(a, 3, f);
        const bias = try a.alloc(f32, N);
        for (bias) |*b| b.* = r.float(f32);
        const base_q = try a.alloc(f32, T * N);
        const base_f = try a.alloc(f32, T * N);
        linearWith(&forms[forms.len - 1].loops, .{ .room = &room }, base_q, x, T, q, bias);
        linearWith(&forms[forms.len - 1].loops, .{ .room = &room }, base_f, x, T, f, bias);
        for (0..T) |t| for (0..N) |n| {
            var s: f64 = bias[n];
            for (0..K) |i| s += @as(f64, x[t * K + i]) * w[n * K + i];
            try std.testing.expectApproxEqAbs(s, base_f[t * N + n], 1e-2);
            try std.testing.expectApproxEqAbs(s, base_q[t * N + n], 0.02 * @as(f64, @floatFromInt(K)));
        };
        const got = try a.alloc(f32, T * N);
        for (forms) |form| if (cpu.has(form.isa)) {
            errdefer std.debug.print("form {t}, {d} x {d} x {d}\n", .{ form.isa, T, N, K });
            linearWith(&form.loops, .{ .threads = 3, .room = &room }, got, x, T, q, bias);
            try std.testing.expectEqualSlices(f32, base_q, got);
            linearWith(&form.loops, .{ .threads = 3, .room = &room }, got, x, T, f, bias);
            for (base_f, got) |u, v| try std.testing.expectApproxEqAbs(u, v, 1e-2);
        };
    }
}

test "kernels: quantizeAll goes into the arrays of structs of a layer" {
    const gpa = std.testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const w: [64]f32 = @splat(0.25);
    const m: Mat = .{ .dtype = .f32, .data = std.mem.sliceAsBytes(&w), .rows = 1, .cols = 64 };
    const Ff = struct { up: Mat, down: ?Mat };
    const Layer = struct { ff: [2]Ff, q: Mat };
    var layers = [_]Layer{.{ .ff = .{ .{ .up = m, .down = m }, .{ .up = m, .down = null } }, .q = m }};
    var net: struct { layers: []Layer } = .{ .layers = &layers };
    // An interpreter with one thread loads a model with one.
    const before = pool.asked.swap(0, .monotonic);
    try quantizeAll(arena.allocator(), 1, &net);
    try std.testing.expectEqual(1, pool.asked.load(.monotonic));
    _ = pool.asked.fetchMax(before, .monotonic);
    for ([_]Mat{ layers[0].q, layers[0].ff[0].up, layers[0].ff[0].down.?, layers[0].ff[1].up }) |x| {
        try std.testing.expectEqual(WType.i8, x.dtype);
        try std.testing.expectApproxEqAbs(@as(f32, 0.25), x.at(0, 63), 1e-6);
    }
}

test "kernels: the exponential of the gates is close to e^x" {
    for ([_]f32{ -86, -20, -3.3, -1e-3, 0, 0.5, 7, 30 }) |x| {
        var a: [3]f32 = @splat(x);
        gate(.glu, &a, &.{ 1, 1, 2 });
        const want = 1 / (1 + @exp(-x));
        try std.testing.expectApproxEqRel(want, a[0], 1e-6);
        try std.testing.expectApproxEqRel(2 * want, a[2], 1e-6);
    }
    var none: [2]f32 = .{ std.math.nan(f32), 1 };
    var q: [2]i8 = undefined;
    try std.testing.expect(std.math.isNan(loops().quantRow(&q, &none)));
}
