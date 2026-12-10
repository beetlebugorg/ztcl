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
//! A graph (`gpu graph`, CUDA only) is the work of the stream between a
//! `begin` and an `end`, which the driver captures in place of running
//! it; `launch` runs it again, with no Tcl and no host work for each
//! kernel. Each buffer that the capture touches is pinned to the graph
//! (`Buf.pins`), so no other tensor gets it while the graph lives. A
//! buffer that the capture frees can serve a later allocation of the same
//! capture, as the order of the stream keeps the uses apart. A read on
//! the host during the capture fails, because the work has not run. An
//! upload during the capture runs at once on a second stream: its bytes
//! stay in the pinned buffer, a constant of the graph. A launch uses the
//! compute units that the capture used.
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
    /// The count of graphs that use this buffer, and the first of them.
    pins: u32 = 0,
    pinned_by: ?*Graph = null,
    /// The bytes of an upload during a capture: a constant of the graph,
    /// which no later allocation of the capture may reuse.
    constant: bool = false,
};

/// A graph of `gpu graph`: its launch and the buffers it uses.
pub const Graph = struct {
    id: u32,
    exec: drv.GraphExec = null,
    bufs: std.ArrayList(*Buf) = .empty,
    /// The buffers the capture freed, for its later allocations.
    free: std.ArrayList(*Buf) = .empty,
    units: u64 = 0,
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
    graphs: std.ArrayList(*Graph) = .empty,
    capturing: ?*Graph = null,
    /// A read on the host was refused during the capture.
    read_in_capture: bool = false,
    /// The compute units left when the capture began.
    units_mark: u64 = 0,
    next_graph: u32 = 1,
    /// The stream of the uploads during a capture.
    side: drv.Stream = null,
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
    if (st.capturing) |g| {
        for (g.free.items, 0..) |b, i| {
            if (b.bytes == size) {
                _ = g.free.swapRemove(i);
                b.refs = 0;
                return b;
            }
        }
        const b = try allocPlain(it, st, d, size, limit);
        try pin(g, b);
        return b;
    }
    return allocPlain(it, st, d, size, limit);
}

fn allocPlain(it: *Interp, st: *State, d: *drv.Device, size: usize, limit: usize) Error!*Buf {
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

/// Pins `b` to the graph `g` once.
fn pin(g: *Graph, b: *Buf) Error!void {
    if (b.pinned_by == g) return;
    for (g.bufs.items) |x| if (x == b) return;
    g.bufs.append(ca, b) catch return error.OutOfMemory;
    b.pins += 1;
    if (b.pinned_by == null) b.pinned_by = g;
}

/// A buffer with no tensor: to the cache, or to the graph that pins it.
fn release(st: *State, b: *Buf) void {
    if (b.pins > 0) {
        if (st.capturing) |g| {
            if (b.pins == 1 and b.pinned_by == g and !b.constant) g.free.append(ca, b) catch {};
        }
        return;
    }
    b.constant = false;
    st.free.append(ca, b) catch {
        if (st.dev) |d| _ = drv.memFreeSized(d, b.ptr, b.bytes);
        st.held -= b.bytes;
        ca.destroy(b);
    };
}

/// Frees the graph `g` and unpins its buffers.
fn graphFree(st: *State, g: *Graph) void {
    if (comptime drv.has_graphs) {
        if (g.exec != null) drv.graphFree(st.dev.?, g.exec);
    }
    for (g.bufs.items) |b| {
        b.pins -= 1;
        if (b.pinned_by == g) b.pinned_by = null;
        if (b.pins == 0 and b.refs == 0) release(st, b);
    }
    g.bufs.deinit(ca);
    g.free.deinit(ca);
    for (st.graphs.items, 0..) |x, i| if (x == g) {
        _ = st.graphs.swapRemove(i);
        break;
    };
    ca.destroy(g);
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
    errdefer release(st, b);
    const t = try it.alloc().create(Tensor);
    t.* = .{ .dtype = dt, .rank = @intCast(dims.len), .shape = @splat(0), .count = n, .data = @ptrCast(&no_data), .owner = it.alloc().ptr };
    @memcpy(t.shape[0..dims.len], dims);
    try attach(st, t, b);
    return t;
}

/// A new tensor for an upload during a capture: a buffer from outside the
/// free list of the capture, as an earlier kernel of the graph may still
/// write the buffers of that list when the graph runs.
fn newConstant(it: *Interp, st: *State, dt: DType, dims: []const u32) Error!*Tensor {
    const g = st.capturing.?;
    const n = tv.countOf(dims) orelse return fail(it, "tensor: the shape is too large", .{});
    const d = try device(it, st, "to");
    const b = try allocPlain(it, st, d, rounded(n * dt.size()), limitOf(it, st));
    try pin(g, b);
    b.constant = true;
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
    const b: *Buf = @ptrCast(@alignCast(t.dev.?));
    // A tensor from before the capture: the graph reads its buffer.
    if (b.st.capturing) |g| pin(g, b) catch {};
    return b;
}

/// A copy of the host tensor `t` on the GPU.
pub fn upload(it: *Interp, t: *const Tensor) Error!*Tensor {
    if (comptime !enabled) unreachable;
    const st = try stateOf(it);
    const d = try device(it, st, "to");
    const o = if (st.capturing != null) try newConstant(it, st, t.dtype, t.dims()) else try newDev(it, t.dtype, t.dims());
    const nb = t.count * t.dtype.size();
    if (nb > 0) {
        if (st.capturing != null) {
            if (comptime drv.has_graphs) {
                if (st.side == null) try check(it, st, drv.streamCreate(d, &st.side), "cuStreamCreate");
                try check(it, st, drv.htod(d, bufOf(o).ptr, t.data, nb, st.side), "cuMemcpyHtoD");
                try check(it, st, drv.streamSync(d, st.side), "cuStreamSynchronize");
            }
        } else try check(it, st, drv.htod(d, bufOf(o).ptr, t.data, nb, st.stream), "cuMemcpyHtoD");
    }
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
    if (st.capturing != null) {
        st.read_in_capture = true;
        return error.OutOfMemory;
    }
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
    if (b.st.capturing != null) {
        b.st.read_in_capture = true;
        return fail(it, "ztcl::tensor: a graph can not read a tensor of the GPU on the host", .{});
    }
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
        if (e.buf.refs == 0) release(st, e.buf);
    }
}

/// Frees each buffer and the stream of the tree of `root`.
pub fn deinit(root: *Interp) void {
    if (comptime !enabled) return;
    const p = root.gpu orelse return;
    const st: *State = @ptrCast(@alignCast(p));
    if (st.dev) |d| {
        drv.bind(d);
        if (comptime drv.has_graphs) {
            if (st.capturing != null) {
                var x: drv.GraphExec = null;
                if (drv.captureEnd(d, st.stream, &x) == 0) drv.graphFree(d, x);
                st.capturing = null;
            }
        }
        _ = drv.streamSync(d, st.stream);
        while (st.graphs.items.len > 0) graphFree(st, st.graphs.items[0]);
        if (comptime drv.has_graphs) {
            if (st.side != null) _ = drv.streamDestroy(d, st.side);
        }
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
    st.graphs.deinit(ca);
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

/// True while a capture of `gpu graph` runs: a command must not read the
/// GPU on the host, and its scalars stay as they are in each launch.
pub fn capturing(it: *Interp) bool {
    if (comptime !enabled) return false;
    const p = rootOf(it).gpu orelse return false;
    const st: *State = @ptrCast(@alignCast(p));
    return st.capturing != null;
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

const CopyPair = struct { dst: u64, src: u64, bytes: usize };

/// The copies of `ps` on the GPU: on CUDA, `copyn` launches of up to
/// `ptx_train.copy_batch` copies each, in place of a call of the driver
/// for each copy; on Metal, one copy at a time.
fn copyMany(it: *Interp, ps: []const CopyPair) Error!void {
    if (comptime !enabled) unreachable;
    if (comptime is_metal) {
        for (ps) |p| try copy(it, p.dst, p.src, p.bytes);
        return;
    }
    const st = try stateOf(it);
    _ = try device(it, st, "gpu");
    const f = try function(it, st, .train, "copyn");
    const B = @import("ptx_train.zig").copy_batch;
    var at: usize = 0;
    while (at < ps.len) {
        const n = @min(B, ps.len - at);
        var tab: [3 * B]u64 align(8) = undefined;
        var most: usize = 0;
        for (ps[at..][0..n], 0..) |p, j| {
            // Each dtype has a size of 4 or 8 bytes.
            std.debug.assert(p.bytes % 4 == 0);
            tab[3 * j] = p.src;
            tab[3 * j + 1] = p.dst;
            tab[3 * j + 2] = p.bytes / 4;
            most = @max(most, p.bytes / 4);
        }
        var cnt: u32 = @intCast(n);
        var params = [_]?*anyopaque{ &tab, &cnt };
        const gx: u32 = @intCast(@max(1, @min((most + 255) / 256, 64)));
        try launch(it, st, f, .{ gx, cnt }, 256, &params);
        st.copies += n;
        at += n;
    }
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
    if (!is_metal and a.dtype == .f32 and (st.precision == .bf16 or st.precision == .fp16)) return mmaSplit(it, st, f, ga);
    const ts: u32 = if (is_metal) msl.tileFor(ga.m, ga.n) else 128;
    try launch(it, st, f, .{ (ga.n + ts - 1) / ts, (ga.m + ts - 1) / ts }, 256, &params);
}

/// The count of splits of K of an `mma` of M by N by K: 1 when the
/// tiles of 128 by 128 fill the SMs; else enough splits for 2 blocks
/// on each SM, each with at least 256 of K. The count depends only on
/// the shape and the device, so a product has the same bits each time.
fn kSplits(sms: u32, m: u32, n: u32, k: u32) u32 {
    const blocks = ((m + 127) / 128) * ((n + 127) / 128);
    if (blocks >= sms or k < 512) return 1;
    const want = (2 * sms + blocks - 1) / blocks;
    return @max(1, @min(want, k / 256));
}

/// An `mma` launch with the splits of K of `kSplits`: each split to its
/// part of a scratch tensor, then `ksum` adds the parts in order.
fn mmaSplit(it: *Interp, st: *State, f: drv.Function, ga: *ptx.GemmArgs) Error!void {
    const mt = (ga.m + 127) / 128;
    const nt = (ga.n + 127) / 128;
    var splits = kSplits(@max(1, st.dev.?.sms), ga.m, ga.n, ga.k);
    // A chunk of K is a multiple of 32, the K of one tile.
    var chunk: u32 = ((ga.k + splits - 1) / splits + 31) / 32 * 32;
    if (chunk == 0) chunk = 32;
    splits = @max(1, (ga.k + chunk - 1) / chunk);
    var pmt = mt;
    if (splits == 1) {
        chunk = @max(ga.k, 1);
        var params = [_]?*anyopaque{ &ga.a, &ga.b, &ga.c, &ga.m, &ga.n, &ga.k, &ga.sai, &ga.sak, &ga.sbk, &ga.sbj, &chunk, &pmt };
        return launch(it, st, f, .{ nt, mt }, 256, &params);
    }
    const parts = try newDev(it, .f32, &.{ splits, ga.m, ga.n });
    const out = ga.c;
    ga.c = bufOf(parts).ptr;
    var params = [_]?*anyopaque{ &ga.a, &ga.b, &ga.c, &ga.m, &ga.n, &ga.k, &ga.sai, &ga.sak, &ga.sbk, &ga.sbj, &chunk, &pmt };
    try launch(it, st, f, .{ nt, mt * splits }, 256, &params);
    const fs = try function(it, st, .mma, "ksum");
    var pp = ga.c;
    var po = out;
    var cnt: u32 = ga.m * ga.n;
    var sp = splits;
    var p2 = [_]?*anyopaque{ &pp, &po, &cnt, &sp };
    try launch(it, st, fs, .{ elemGrid(st, cnt), 1 }, 256, &p2);
    ga.c = out;
}

// ---- The command `ztcl::tensor gpu` ----

/// Registers `ztcl::tensor::gpu`. Only `Interp.allow` of the capability
/// `gpu` calls it.
pub fn register(it: *Interp) std.mem.Allocator.Error!void {
    try it.register("ztcl::tensor::gpu", cmdGpu);
}

fn cmdGpu(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("ztcl::tensor gpu available|configure|graph|info|stats|sync ?arg ...?");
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
    if (eql(u8, sub, "graph")) return graphCmd(it, argv[2..]);
    return fail(it, "ztcl::tensor gpu: unknown subcommand \"{s}\": must be available, configure, graph, info, stats, or sync", .{sub});
}

// ---- gpu graph ----

fn graphOf(it: *Interp, st: *State, v: Value) Error!*Graph {
    const id = try it.int(v);
    for (st.graphs.items) |g| if (g.id == id) return g;
    return fail(it, "ztcl::tensor gpu graph: no graph {d}", .{id});
}

fn tensorArg(it: *Interp, v: Value) Error!*Tensor {
    if (v != .tensor) return fail(it, "ztcl::tensor gpu graph: the value is not a tensor of the GPU", .{});
    const t = v.tensor;
    if (t.dev == null) return fail(it, "ztcl::tensor gpu graph: the tensor is not on the GPU", .{});
    return t;
}

/// gpu graph supported|begin ?T ...?|end|abort|launch ID|free ID|clone T|write DST SRC
fn graphCmd(it: *Interp, a: []const Value) Error!Value {
    const usage = "ztcl::tensor gpu graph supported|capturing|kind value|begin ?tensor ...?|end|abort|launch id|free id|clone tensor|write dst src";
    if (a.len < 1) return it.wrongArgs(usage);
    const sub = try it.str(a[0]);
    const eql = std.mem.eql;
    if (eql(u8, sub, "kind")) {
        // The kind of a value with no parse and no copy from the GPU:
        // gpu, cpu (a tensor on the host), or "" (not a tensor).
        if (a.len != 2) return it.wrongArgs("ztcl::tensor gpu graph kind value");
        if (a[1] != .tensor) return .{ .str = "" };
        return .{ .str = if (a[1].tensor.dev != null) "gpu" else "cpu" };
    }
    if (eql(u8, sub, "capturing")) {
        if (a.len != 1) return it.wrongArgs("ztcl::tensor gpu graph capturing");
        return .{ .int = @intFromBool(capturing(it)) };
    }
    if (eql(u8, sub, "supported")) {
        if (a.len != 1) return it.wrongArgs("ztcl::tensor gpu graph supported");
        if (comptime !enabled or !drv.has_graphs) return .{ .int = 0 };
        const st = try stateOf(it);
        const d = st.dev orelse return .{ .int = 0 };
        return .{ .int = @intFromBool(drv.graphsOk(d)) };
    }
    if (comptime !enabled or !drv.has_graphs) {
        return it.failCode("ZTCL TENSOR NOGRAPH", "ztcl::tensor gpu graph: this GPU has no graphs", .{});
    }
    const st = try stateOf(it);
    const d = try device(it, st, "gpu graph");
    if (!drv.graphsOk(d)) return it.failCode("ZTCL TENSOR NOGRAPH", "ztcl::tensor gpu graph: the driver has no graphs", .{});
    if (eql(u8, sub, "begin")) {
        if (st.capturing != null) return fail(it, "ztcl::tensor gpu graph begin: a capture is running", .{});
        const g = ca.create(Graph) catch return error.OutOfMemory;
        g.* = .{ .id = st.next_graph };
        st.graphs.append(ca, g) catch {
            ca.destroy(g);
            return error.OutOfMemory;
        };
        st.next_graph += 1;
        for (a[1..]) |v| {
            const t = tensorArg(it, v) catch |e| {
                graphFree(st, g);
                return e;
            };
            try pin(g, @ptrCast(@alignCast(t.dev.?)));
        }
        try check(it, st, drv.captureBegin(d, st.stream), "cuStreamBeginCapture");
        st.capturing = g;
        st.read_in_capture = false;
        st.units_mark = it.compute_limit;
        return .{ .int = g.id };
    }
    if (eql(u8, sub, "end") or eql(u8, sub, "abort")) {
        if (a.len != 1) return it.wrongArgs("ztcl::tensor gpu graph end|abort");
        const g = st.capturing orelse return fail(it, "ztcl::tensor gpu graph {s}: no capture is running", .{sub});
        st.capturing = null;
        g.free.clearRetainingCapacity();
        g.units = st.units_mark -| it.compute_limit;
        const r = drv.captureEnd(d, st.stream, &g.exec);
        if (eql(u8, sub, "abort") or r != 0 or st.read_in_capture) {
            if (r != 0) g.exec = null;
            graphFree(st, g);
            if (st.read_in_capture) return fail(it, "ztcl::tensor gpu graph: the script read a tensor of the GPU on the host", .{});
            if (r != 0) try check(it, st, r, "cuStreamEndCapture");
            return .{ .str = "" };
        }
        return .{ .int = g.id };
    }
    if (eql(u8, sub, "launch")) {
        if (a.len != 2) return it.wrongArgs("ztcl::tensor gpu graph launch id");
        const g = try graphOf(it, st, a[1]);
        if (st.capturing != null) return fail(it, "ztcl::tensor gpu graph launch: a capture is running", .{});
        try it.spendUnits(g.units);
        try check(it, st, drv.graphLaunch(d, g.exec, st.stream), "cuGraphLaunch");
        st.launches += 1;
        return .{ .str = "" };
    }
    if (eql(u8, sub, "free")) {
        if (a.len != 2) return it.wrongArgs("ztcl::tensor gpu graph free id");
        const g = try graphOf(it, st, a[1]);
        if (st.capturing == g) return fail(it, "ztcl::tensor gpu graph free: the capture is running", .{});
        // The graph may still run on the stream.
        try check(it, st, drv.streamSync(d, st.stream), "cuStreamSynchronize");
        graphFree(st, g);
        return .{ .str = "" };
    }
    if (eql(u8, sub, "clone")) {
        if (a.len < 2) return it.wrongArgs("ztcl::tensor gpu graph clone tensor ?tensor ...?");
        var pairs_ = std.ArrayList(CopyPair).empty;
        defer pairs_.deinit(ca);
        var outs = try std.ArrayList(Value).initCapacity(it.alloc(), a.len - 1);
        for (a[1..]) |v| {
            const t = try tensorArg(it, v);
            const o = try newDev(it, t.dtype, t.dims());
            try outs.append(it.alloc(), .{ .tensor = o });
            try pairs_.append(ca, .{ .dst = bufOf(o).ptr, .src = bufOf(t).ptr, .bytes = t.count * t.dtype.size() });
        }
        try copyMany(it, pairs_.items);
        if (outs.items.len == 1) return outs.items[0];
        return value.newList(it.alloc(), outs.items);
    }
    if (eql(u8, sub, "write")) {
        if (a.len < 3 or a.len % 2 == 0) return it.wrongArgs("ztcl::tensor gpu graph write dst src ?dst src ...?");
        var pairs_ = std.ArrayList(CopyPair).empty;
        defer pairs_.deinit(ca);
        var i: usize = 1;
        while (i < a.len) : (i += 2) {
            const dst = try tensorArg(it, a[i]);
            const src = try tensorArg(it, a[i + 1]);
            if (dst.dtype != src.dtype or !std.mem.eql(u32, dst.dims(), src.dims())) return fail(it, "ztcl::tensor gpu graph write: the tensors differ in dtype or shape", .{});
            const bd = bufOf(dst);
            const bs = bufOf(src);
            if (bd != bs) try pairs_.append(ca, .{ .dst = bd.ptr, .src = bs.ptr, .bytes = src.count * src.dtype.size() });
        }
        try copyMany(it, pairs_.items);
        return .{ .str = "" };
    }
    return fail(it, "ztcl::tensor gpu graph: unknown subcommand \"{s}\": must be abort, begin, capturing, clone, end, free, kind, launch, supported, or write", .{sub});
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
