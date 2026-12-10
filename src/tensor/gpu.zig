//! The GPU backend of `ztcl::tensor` (docs/dev/tensor-gpu.md).
//!
//! A tensor on the GPU is a `Tensor` with `dev` set to a `Buf`: a block
//! of device memory from `cuMemAlloc`. The host block of the tensor is
//! absent until a read on the host (`fetch`) copies the elements back.
//!
//! The state of the backend (`State`) belongs to the root interpreter of
//! a tree. It has the stream of the tree, the modules of `ptx.zig` that
//! were loaded, the table of the tensors on the GPU, a cache of free
//! buffers, and the counts. The kernels of one tree run on its stream in
//! the order of the commands.
//!
//! The lifetime of a buffer:
//! - The table has one entry for each `Tensor` on the GPU, with its
//!   `Buf`. The table is outside the heap, so it keeps no tensor live.
//!   A view (`reshape`) adds an entry on the same `Buf` and one count.
//! - The sweep of a collection (`sweep`, from `gc.markRoots`) removes
//!   each entry whose `Tensor` is not marked, and a `Buf` with no entry
//!   goes to the cache of free buffers.
//! - An allocation reuses a cached buffer of the same rounded size, or
//!   calls `cuMemAlloc`. The bytes of the live and the cached buffers
//!   count against the limit. An allocation above the limit frees the
//!   cache, runs a collection, and tries again; so does an allocation that
//!   the driver refuses for lack of memory. When the bytes allocated
//!   since the last collection pass a quarter of the limit, an
//!   allocation runs a collection first, because a tensor on the GPU has
//!   a small host block and the host memory does not start one.
//!
//! An error of the driver gives a Tcl error. An error that leaves the
//! context unusable (a fault in a kernel, a timeout of the watchdog)
//! marks the state lost, and each later command gives an error.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const cuda = @import("cuda.zig");
const metal = @import("metal.zig");
/// The driver: Metal on macOS, CUDA elsewhere. Both have the same calls.
pub const drv = if (metal.supported) metal else cuda;
/// True on Metal, which has no f64.
pub const is_metal = metal.supported;
const ptx = @import("ptx.zig");
const msl = @import("msl.zig");
const interp = @import("../interp.zig");
const value = @import("../value.zig");
const heap_mod = @import("../heap.zig");
const tv = value.tensor;
const Interp = interp.Interp;
const Error = interp.Error;
const Cmd = interp.Cmd;
const Value = value.Value;
const Tensor = tv.Tensor;
const DType = tv.DType;

/// True when the build has a backend: Metal on macOS, or CUDA on Linux
/// with libc; never wasm.
pub const enabled = drv.supported;

const ca = if (enabled) std.heap.c_allocator else undefined;

pub const Precision = enum { fp32, fma, bf16, fp16 };

pub const Buf = struct {
    ptr: u64,
    /// The rounded size of the allocation.
    bytes: usize,
    /// The count of entries of the table on this buffer.
    refs: u32,
    st: *State,
};

const Entry = struct { t: *Tensor, buf: *Buf };

pub const State = struct {
    dev: ?*drv.Device,
    /// The reason that there is no GPU, when `dev` is null.
    none: []const u8 = "",
    stream: drv.Stream = null,
    mods: [@typeInfo(ptx.Mod).@"enum".field_names.len]drv.Module = @splat(null),
    entries: std.ArrayList(Entry) = .empty,
    free: std.ArrayList(*Buf) = .empty,
    /// The bytes of the live and the cached buffers.
    held: usize = 0,
    peak: usize = 0,
    since_gc: usize = 0,
    /// The limit of `configure -memory`, at most the limit of the
    /// interpreter.
    cap: usize = std.math.maxInt(usize),
    precision: Precision = .fp32,
    launches: u64 = 0,
    copies: u64 = 0,
    lost: bool = false,
};

fn rootOf(it: *Interp) *Interp {
    var r = it;
    while (r.parent) |p| r = p;
    return r;
}

fn fail(it: *Interp, comptime fmt: []const u8, args: anytype) Error {
    return it.failCode("ZTCL TENSOR", fmt, args);
}

/// The state of the tree of `it`, made at the first call.
pub fn stateOf(it: *Interp) Error!*State {
    if (comptime !enabled) unreachable;
    const root = rootOf(it);
    if (root.gpu) |p| {
        const st: *State = @ptrCast(@alignCast(p));
        if (st.dev) |d| drv.bind(d);
        return st;
    }
    const st = ca.create(State) catch return error.OutOfMemory;
    st.* = .{ .dev = null };
    tv.dev_hooks = &hooks;
    switch (drv.get()) {
        .ok => |d| {
            drv.bind(d);
            var s: drv.Stream = null;
            if (drv.streamCreate(d, &s) != 0) {
                st.none = "cuStreamCreate failed";
            } else {
                st.dev = d;
                st.stream = s;
            }
        },
        .none => |r| st.none = r,
    }
    root.gpu = st;
    return st;
}

/// Makes the state of `it` one with no GPU and the reason `reason`, for
/// a test of the path with no GPU.
pub fn fakeNone(it: *Interp, reason: []const u8) Error!void {
    if (comptime !enabled) return;
    const st = try stateOf(it);
    st.dev = null;
    st.none = reason;
}

/// The device, or the error of a missing or lost one.
fn device(it: *Interp, st: *State, comptime who: []const u8) Error!*drv.Device {
    const d = st.dev orelse return fail(it, "ztcl::tensor " ++ who ++ ": no GPU: {s}", .{st.none});
    if (st.lost) return fail(it, "ztcl::tensor " ++ who ++ ": the GPU context was lost", .{});
    return d;
}

/// True when the state has a usable GPU.
pub fn available(it: *Interp) Error!bool {
    if (comptime !enabled) return false;
    const st = try stateOf(it);
    return st.dev != null and !st.lost;
}

/// Checks a result of the driver.
fn check(it: *Interp, st: *State, r: drv.Result, comptime what: []const u8) Error!void {
    if (r == 0) return;
    const d = st.dev.?;
    if (drv.fatal(r)) st.lost = true;
    return fail(it, "ztcl::tensor: " ++ drv.name ++ " error {s} ({d}) in " ++ what, .{ drv.errorName(d, r), r });
}

/// The limit of device memory of the tree.
fn limitOf(it: *Interp, st: *State) usize {
    return @min(rootOf(it).gpu_memory_limit, st.cap);
}

/// The size of an allocation: a power of 2 from 256 bytes to 1 MiB, then
/// a multiple of 1 MiB. So a freed buffer fits a later tensor of about
/// the same size.
fn rounded(n: usize) usize {
    if (n <= 256) return 256;
    if (n <= 1 << 20) return std.math.ceilPowerOfTwoAssert(usize, n);
    return std.mem.alignForward(usize, n, 1 << 20);
}

fn dropCache(st: *State) void {
    const d = st.dev orelse return;
    for (st.free.items) |b| {
        _ = drv.memFreeSized(d, b.ptr, b.bytes);
        st.held -= b.bytes;
        ca.destroy(b);
    }
    st.free.clearRetainingCapacity();
}

fn takeCached(st: *State, size: usize) ?*Buf {
    for (st.free.items, 0..) |b, i| {
        if (b.bytes == size) {
            _ = st.free.swapRemove(i);
            return b;
        }
    }
    return null;
}

/// A buffer of at least `n` bytes.
fn allocBuf(it: *Interp, st: *State, n: usize) Error!*Buf {
    const d = try device(it, st, "gpu");
    const size = rounded(n);
    const limit = limitOf(it, st);
    if (st.since_gc > limit / 4) {
        st.since_gc = 0;
        it.collect();
    }
    if (takeCached(st, size)) |b| {
        b.refs = 0;
        return b;
    }
    if (st.held +| size > limit) {
        dropCache(st);
        if (st.held +| size > limit) {
            st.since_gc = 0;
            it.collect();
            if (takeCached(st, size)) |b| {
                b.refs = 0;
                return b;
            }
            dropCache(st);
        }
        if (st.held +| size > limit) return fail(it, "ztcl::tensor: GPU memory limit of {d} bytes", .{limit});
    }
    var p: u64 = 0;
    var r = drv.memAlloc(d, &p, size);
    if (r == 2) {
        // Out of memory on the device: give back the cache and try again,
        // then run a collection, as above the limit, because the device
        // can be full before the limit (a limit above its memory).
        dropCache(st);
        r = drv.memAlloc(d, &p, size);
        if (r == 2) {
            st.since_gc = 0;
            it.collect();
            dropCache(st);
            r = drv.memAlloc(d, &p, size);
        }
    }
    try check(it, st, r, "cuMemAlloc");
    const b = ca.create(Buf) catch {
        _ = drv.memFreeSized(d, p, size);
        return error.OutOfMemory;
    };
    b.* = .{ .ptr = p, .bytes = size, .refs = 0, .st = st };
    st.held += size;
    st.since_gc += size;
    st.peak = @max(st.peak, st.held);
    return b;
}

/// Puts `t` on `b` in the table.
fn attach(st: *State, t: *Tensor, b: *Buf) Error!void {
    st.entries.append(ca, .{ .t = t, .buf = b }) catch return error.OutOfMemory;
    b.refs += 1;
    t.dev = b;
    t.host = false;
}

/// The word that `data` of a tensor on the GPU points to before a fetch.
var no_data: u64 = 0;

/// A new tensor on the GPU with the elements not yet written.
pub fn newDev(it: *Interp, dt: DType, dims: []const u32) Error!*Tensor {
    if (comptime !enabled) unreachable;
    const st = try stateOf(it);
    if (is_metal and dt == .f64) return fail(it, "ztcl::tensor: the Metal GPU has no f64: use f32", .{});
    const n = tv.countOf(dims) orelse return fail(it, "tensor: the shape is too large", .{});
    const b = try allocBuf(it, st, n * dt.size());
    errdefer {
        st.free.append(ca, b) catch {};
    }
    const t = try it.alloc().create(Tensor);
    t.* = .{ .dtype = dt, .rank = @intCast(dims.len), .shape = @splat(0), .count = n, .data = @ptrCast(&no_data), .owner = it.alloc().ptr };
    @memcpy(t.shape[0..dims.len], dims);
    try attach(st, t, b);
    return t;
}

/// A view of a tensor on the GPU with another shape of the same count.
pub fn view(it: *Interp, src: *const Tensor, dims: []const u32) Error!*Tensor {
    const b: *Buf = @ptrCast(@alignCast(src.dev.?));
    const t = try it.alloc().create(Tensor);
    t.* = .{ .dtype = src.dtype, .rank = @intCast(dims.len), .shape = @splat(0), .count = src.count, .data = src.data, .owner = it.alloc().ptr };
    @memcpy(t.shape[0..dims.len], dims);
    try attach(b.st, t, b);
    t.host = src.host;
    return t;
}

fn bufOf(t: *const Tensor) *Buf {
    return @ptrCast(@alignCast(t.dev.?));
}

/// A copy of the host tensor `t` on the GPU.
pub fn upload(it: *Interp, t: *const Tensor) Error!*Tensor {
    if (comptime !enabled) unreachable;
    const st = try stateOf(it);
    const d = try device(it, st, "to");
    const o = try newDev(it, t.dtype, t.dims());
    const nb = t.count * t.dtype.size();
    if (nb > 0) try check(it, st, drv.htod(d, bufOf(o).ptr, t.data, nb, st.stream), "cuMemcpyHtoD");
    st.copies += 1;
    return o;
}

/// The host bytes of a tensor on the GPU. When `a` is the allocator of
/// the tensor, the bytes stay in the tensor (`host`).
fn fetch(t: *Tensor, a: std.mem.Allocator) std.mem.Allocator.Error![]u8 {
    if (comptime !enabled) unreachable;
    const nb = t.count * t.dtype.size();
    const p = try tv.allocData(a, nb);
    const b = bufOf(t);
    const st = b.st;
    const d = st.dev orelse return error.OutOfMemory;
    if (st.lost) return error.OutOfMemory;
    if (nb > 0) {
        const r = drv.dtoh(d, p, b.ptr, nb, st.stream);
        if (r != 0) {
            if (drv.fatal(r)) st.lost = true;
            return error.OutOfMemory;
        }
    }
    st.copies += 1;
    if (t.owner != null and t.owner == a.ptr) {
        t.data = p;
        t.host = true;
    }
    return p[0..nb];
}

pub const hooks: tv.DevHooks = .{ .fetch = fetch };

/// The host bytes of `t` for a command of `it`, with the error of the
/// driver as a Tcl error.
pub fn hostOf(it: *Interp, t: *Tensor) Error!void {
    if (t.dev == null or t.host) return;
    const b = bufOf(t);
    const d = try device(it, b.st, "to");
    _ = d;
    _ = fetch(t, it.alloc()) catch return fail(it, "ztcl::tensor: the copy from the GPU failed", .{});
}

/// A host copy of the tensor `t` on the GPU.
pub fn download(it: *Interp, t: *Tensor) Error!*Tensor {
    try hostOf(it, t);
    const o = tv.create(it.alloc(), t.dtype, t.dims()) catch return error.OutOfMemory;
    @memcpy(o.bytes(), t.data[0 .. t.count * t.dtype.size()]);
    return o;
}

/// The sweep of a collection: see the top of the file.
pub fn sweep(root: *Interp, h: *heap_mod.Heap) void {
    if (comptime !enabled) return;
    const p = root.gpu orelse return;
    const st: *State = @ptrCast(@alignCast(p));
    var i: usize = 0;
    while (i < st.entries.items.len) {
        const e = st.entries.items[i];
        if (heap_mod.isMarked(h, @intFromPtr(e.t))) {
            i += 1;
            continue;
        }
        _ = st.entries.swapRemove(i);
        e.buf.refs -= 1;
        if (e.buf.refs == 0) st.free.append(ca, e.buf) catch {
            if (st.dev) |d| _ = drv.memFreeSized(d, e.buf.ptr, e.buf.bytes);
            st.held -= e.buf.bytes;
            ca.destroy(e.buf);
        };
    }
}

/// Frees each buffer and the stream of the tree of `root`.
pub fn deinit(root: *Interp) void {
    if (comptime !enabled) return;
    const p = root.gpu orelse return;
    const st: *State = @ptrCast(@alignCast(p));
    if (st.dev) |d| {
        drv.bind(d);
        _ = drv.streamSync(d, st.stream);
        var seen: std.AutoHashMapUnmanaged(*Buf, void) = .empty;
        defer seen.deinit(ca);
        for (st.entries.items) |e| {
            const gop = seen.getOrPut(ca, e.buf) catch continue;
            if (gop.found_existing) continue;
            _ = drv.memFreeSized(d, e.buf.ptr, e.buf.bytes);
            ca.destroy(e.buf);
        }
        dropCache(st);
        if (st.stream != null) _ = drv.streamDestroy(d, st.stream);
    }
    st.entries.deinit(ca);
    st.free.deinit(ca);
    ca.destroy(st);
    root.gpu = null;
}

// ---- Kernels ----

fn function(it: *Interp, st: *State, which: ptx.Mod, name: [:0]const u8) Error!drv.Function {
    const d = try device(it, st, "gpu");
    const i = @backingInt(which);
    if (st.mods[i] == null) {
        if (!is_metal and which == .mma and d.cc < 80) return fail(it, "ztcl::tensor: the precisions bf16 and fp16 need a GPU of compute capability 8.0 or more", .{});
        var log: [4096]u8 = @splat(0);
        var m: drv.Module = null;
        const r = drv.moduleLoad(d, &m, which, &log);
        if (r != 0) return fail(it, "ztcl::tensor: the driver did not load the module {s}: {s}: {s}", .{ @tagName(which), drv.errorName(d, r), std.mem.sliceTo(&log, 0) });
        st.mods[i] = m;
    }
    var f: drv.Function = null;
    try check(it, st, drv.getFunction(d, &f, st.mods[i], name), "cuModuleGetFunction");
    return f;
}

fn launch(it: *Interp, st: *State, f: drv.Function, grid: [2]u32, threads: u32, params: []?*anyopaque) Error!void {
    const d = st.dev.?;
    try check(it, st, drv.launch(d, f, grid, threads, st.stream, params), "cuLaunchKernel");
    st.launches += 1;
}

fn ptxType(dt: DType) ptx.DT {
    return switch (dt) {
        .f32 => .f32,
        .f64 => .f64,
        .i32 => .i32,
    };
}

/// The grid of an element kernel of n elements.
fn elemGrid(st: *State, n: usize) u32 {
    const want = (n + 255) / 256;
    const most = @max(1, st.dev.?.sms) * 32;
    return @intCast(@max(1, @min(want, most)));
}

/// o = a OP b, with the broadcast strides of `bp` and `rank` (0 for flat
/// operands of one shape).
pub fn binop(it: *Interp, op: ptx.BinOp, a: *const Tensor, b: *const Tensor, o: *Tensor, rank: u32, bp: *ptx.BroadcastParams) Error!void {
    const st = try stateOf(it);
    _ = try device(it, st, "gpu");
    var nbuf: [48]u8 = undefined;
    const name = std.fmt.bufPrintSentinel(&nbuf, "bin_{s}_{s}", .{ @tagName(op), @tagName(ptxType(a.dtype)) }, 0) catch unreachable;
    const f = try function(it, st, .elem, name);
    var pa = bufOf(a).ptr;
    var pb = bufOf(b).ptr;
    var po = bufOf(o).ptr;
    var n: u32 = @intCast(o.count);
    var r = rank;
    var params = [_]?*anyopaque{ &pa, &pb, &po, &n, &r, bp };
    try launch(it, st, f, .{ elemGrid(st, o.count), 1 }, 256, &params);
}

pub fn unop(it: *Interp, op: ptx.UnOp, a: *const Tensor, o: *Tensor) Error!void {
    const st = try stateOf(it);
    _ = try device(it, st, "gpu");
    var nbuf: [48]u8 = undefined;
    const name = std.fmt.bufPrintSentinel(&nbuf, "un_{s}_{s}", .{ @tagName(op), @tagName(ptxType(a.dtype)) }, 0) catch unreachable;
    const f = try function(it, st, .elem, name);
    var pa = bufOf(a).ptr;
    var po = bufOf(o).ptr;
    var n: u32 = @intCast(o.count);
    var params = [_]?*anyopaque{ &pa, &po, &n };
    try launch(it, st, f, .{ elemGrid(st, o.count), 1 }, 256, &params);
}

/// The device address of the elements of a tensor on the GPU.
pub fn ptrOf(t: *const Tensor) u64 {
    return bufOf(t).ptr;
}

/// The grid of an element kernel of n elements.
pub fn gridOf(it: *Interp, n: usize) Error!u32 {
    if (comptime !enabled) unreachable;
    const st = try stateOf(it);
    _ = try device(it, st, "gpu");
    return elemGrid(st, n);
}

/// Runs the kernel `name` of the module of the training kernels
/// (`ptx_train.zig`) on `grid` blocks of `threads` threads.
pub fn run(it: *Interp, name: [:0]const u8, grid: u32, threads: u32, params: []?*anyopaque) Error!void {
    if (comptime !enabled) unreachable;
    const st = try stateOf(it);
    _ = try device(it, st, "gpu");
    const f = try function(it, st, .train, name);
    try launch(it, st, f, .{ grid, 1 }, threads, params);
}

/// Runs the attention kernel `name` (`ptx_attn.zig`) on `grid` blocks
/// of 256 threads. Metal has no such kernel.
pub fn runAttn(it: *Interp, name: [:0]const u8, grid: u32, params: []?*anyopaque) Error!void {
    if (comptime !enabled) unreachable;
    const st = try stateOf(it);
    _ = try device(it, st, "gpu");
    const f = try function(it, st, .attn, name);
    try launch(it, st, f, .{ grid, 1 }, 256, params);
}

/// Sets the elements of a tensor on the GPU to zero bits.
pub fn zero(it: *Interp, t: *const Tensor) Error!void {
    if (comptime !enabled) unreachable;
    const st = try stateOf(it);
    const d = try device(it, st, "gpu");
    const nb = t.count * t.dtype.size();
    if (nb > 0) try check(it, st, drv.memset32(d, bufOf(t).ptr, 0, nb / 4, st.stream), "cuMemsetD32");
}

/// Copies `n` bytes on the GPU from the address `src` to `dst`.
pub fn copy(it: *Interp, dst: u64, src: u64, n: usize) Error!void {
    if (comptime !enabled) unreachable;
    const st = try stateOf(it);
    const d = try device(it, st, "gpu");
    if (n > 0) try check(it, st, drv.dtod(d, dst, src, n, st.stream), "cuMemcpyDtoD");
    st.copies += 1;
}

/// The name `name` (in `buf`) with the suffix of a tile of Metal.
fn tiled(buf: []u8, name: [:0]const u8, suffix: []const u8) [:0]const u8 {
    if (suffix.len == 0) return name;
    const n = name.len;
    @memcpy(buf[n..][0..suffix.len], suffix);
    buf[n + suffix.len] = 0;
    return buf[0 .. n + suffix.len :0];
}

/// C (m by n) = A B with the layout `l` and the strides of `ga` (see
/// `ptx.GemmArgs`), in the precision of the state for f32.
pub fn gemm(it: *Interp, l: ptx.Layout, a: *const Tensor, b: *const Tensor, c: *Tensor, ga: *ptx.GemmArgs) Error!void {
    const st = try stateOf(it);
    _ = try device(it, st, "gpu");
    ga.a = bufOf(a).ptr;
    ga.b = bufOf(b).ptr;
    ga.c = bufOf(c).ptr;
    var nbuf: [48]u8 = undefined;
    const suffix: []const u8 = if (is_metal) msl.tileName(msl.tileFor(ga.m, ga.n)) else "";
    const f = switch (a.dtype) {
        .f32 => switch (st.precision) {
            .fp32 => try function(it, st, .gemm_f32, tiled(&nbuf, ptx.gemmName(&nbuf, .f32, l, false), suffix)),
            .fma => try function(it, st, .gemm_f32, tiled(&nbuf, ptx.gemmName(&nbuf, .f32, l, true), suffix)),
            .bf16 => try function(it, st, .mma, tiled(&nbuf, ptx.mmaName(&nbuf, .bf16, l), suffix)),
            .fp16 => try function(it, st, .mma, tiled(&nbuf, ptx.mmaName(&nbuf, .f16, l), suffix)),
        },
        .f64 => try function(it, st, .gemm_f64, ptx.gemmName(&nbuf, .f64, l, false)),
        .i32 => try function(it, st, .gemm_i32, tiled(&nbuf, ptx.gemmName(&nbuf, .i32, l, false), suffix)),
    };
    var params = [_]?*anyopaque{ &ga.a, &ga.b, &ga.c, &ga.m, &ga.n, &ga.k, &ga.sai, &ga.sak, &ga.sbk, &ga.sbj };
    const ts: u32 = if (is_metal) msl.tileFor(ga.m, ga.n) else 128;
    try launch(it, st, f, .{ (ga.n + ts - 1) / ts, (ga.m + ts - 1) / ts }, 256, &params);
}

// ---- The command `ztcl::tensor gpu` ----

/// Registers `ztcl::tensor::gpu`. Only `Interp.allow` of the capability
/// `gpu` calls it.
pub fn register(it: *Interp) std.mem.Allocator.Error!void {
    try it.register("ztcl::tensor::gpu", cmdGpu);
}

fn cmdGpu(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("ztcl::tensor gpu available|info|configure|sync|stats ?arg ...?");
    const sub = try it.str(argv[1]);
    const eql = std.mem.eql;
    if (eql(u8, sub, "available")) {
        if (argv.len != 2) return it.wrongArgs("ztcl::tensor gpu available");
        return .{ .int = @intFromBool(try available(it)) };
    }
    if (eql(u8, sub, "info")) {
        if (argv.len != 2) return it.wrongArgs("ztcl::tensor gpu info");
        return info(it);
    }
    if (eql(u8, sub, "stats")) {
        if (argv.len != 2) return it.wrongArgs("ztcl::tensor gpu stats");
        return stats(it);
    }
    if (eql(u8, sub, "sync")) {
        if (argv.len != 2) return it.wrongArgs("ztcl::tensor gpu sync");
        if (comptime !enabled) return fail(it, "ztcl::tensor gpu sync: no GPU: {s}", .{noBackend()});
        const st = try stateOf(it);
        const d = try device(it, st, "gpu sync");
        try check(it, st, drv.streamSync(d, st.stream), "cuStreamSynchronize");
        return .{ .str = "" };
    }
    if (eql(u8, sub, "configure")) return configure(it, argv[2..]);
    return fail(it, "ztcl::tensor gpu: unknown subcommand \"{s}\": must be available, configure, info, stats, or sync", .{sub});
}

fn noBackend() []const u8 {
    return switch (drv.get()) {
        .none => |r| r,
        .ok => "",
    };
}

fn pairs(it: *Interp, kv: []const Value) Error!Value {
    return value.newList(it.alloc(), kv);
}

fn info(it: *Interp) Error!Value {
    const root = rootOf(it);
    if (comptime !enabled) {
        return pairs(it, &.{ .{ .str = "available" }, .{ .int = 0 }, .{ .str = "reason" }, .{ .str = noBackend() } });
    }
    const st = try stateOf(it);
    const d = st.dev orelse return pairs(it, &.{ .{ .str = "available" }, .{ .int = 0 }, .{ .str = "reason" }, .{ .str = st.none } });
    var cb: [32]u8 = undefined;
    var db: [32]u8 = undefined;
    const cc = try it.alloc().dupe(u8, drv.ccText(d, &cb));
    const dv = try it.alloc().dupe(u8, drv.driverText(d, &db));
    const limit = @min(root.gpu_memory_limit, st.cap);
    return pairs(it, &.{
        .{ .str = "available" }, .{ .int = @intFromBool(!st.lost) },
        .{ .str = "name" },      .{ .str = try it.alloc().dupe(u8, d.nameText()) },
        .{ .str = "cc" },        .{ .str = cc },
        .{ .str = "sms" },       .{ .int = d.sms },
        .{ .str = "memory" },    .{ .int = @intCast(d.total) },
        .{ .str = "driver" },    .{ .str = dv },
        .{ .str = "backend" },   .{ .str = drv.name },
        .{ .str = "limit" },     .{ .int = @intCast(@min(limit, std.math.maxInt(i64))) },
        .{ .str = "matmul" },    .{ .str = @tagName(st.precision) },
    });
}

fn stats(it: *Interp) Error!Value {
    if (comptime !enabled) return pairs(it, &.{});
    const st = try stateOf(it);
    return pairs(it, &.{
        .{ .str = "tensors" },  .{ .int = @intCast(st.entries.items.len) },
        .{ .str = "bytes" },    .{ .int = @intCast(st.held) },
        .{ .str = "cached" },   .{ .int = @intCast(cachedBytes(st)) },
        .{ .str = "peak" },     .{ .int = @intCast(st.peak) },
        .{ .str = "launches" }, .{ .int = @intCast(st.launches) },
        .{ .str = "copies" },   .{ .int = @intCast(st.copies) },
    });
}

fn cachedBytes(st: *State) usize {
    var n: usize = 0;
    for (st.free.items) |b| n += b.bytes;
    return n;
}

fn configure(it: *Interp, args: []const Value) Error!Value {
    if (comptime !enabled) return fail(it, "ztcl::tensor gpu configure: no GPU: {s}", .{noBackend()});
    const st = try stateOf(it);
    if (args.len == 0) {
        return pairs(it, &.{
            .{ .str = "-matmul" }, .{ .str = @tagName(st.precision) },
            .{ .str = "-memory" }, .{ .int = @intCast(@min(limitOf(it, st), std.math.maxInt(i64))) },
        });
    }
    if (args.len % 2 != 0) return it.wrongArgs("ztcl::tensor gpu configure ?-matmul fp32|fma|bf16|fp16? ?-memory BYTES?");
    var i: usize = 0;
    while (i < args.len) : (i += 2) {
        const opt = try it.str(args[i]);
        if (std.mem.eql(u8, opt, "-matmul")) {
            const s = try it.str(args[i + 1]);
            st.precision = std.meta.stringToEnum(Precision, s) orelse return fail(it, "ztcl::tensor gpu configure: unknown precision \"{s}\": must be fp32, fma, bf16, or fp16", .{s});
        } else if (std.mem.eql(u8, opt, "-memory")) {
            const n = args[i + 1].asInt() orelse return fail(it, "ztcl::tensor gpu configure: expected a count of bytes but got \"{s}\"", .{try it.str(args[i + 1])});
            if (n < 0) return fail(it, "ztcl::tensor gpu configure: expected a count of bytes but got \"{s}\"", .{try it.str(args[i + 1])});
            st.cap = @min(@as(usize, @intCast(n)), rootOf(it).gpu_memory_limit);
        } else return fail(it, "ztcl::tensor gpu configure: unknown option \"{s}\": must be -matmul or -memory", .{opt});
    }
    return .{ .str = "" };
}
