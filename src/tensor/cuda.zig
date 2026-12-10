//! The driver API of CUDA, loaded at run time (docs/dev/tensor-gpu.md).
//!
//! `get` opens `libcuda.so.1` with `dlopen` at its first call and reads
//! each function of `Api` with `dlsym`. Then it calls `cuInit`, gets
//! device 0, checks that its compute capability is 5.2 or more, and
//! retains its primary context. The result is kept for the process: a
//! later call gives the same device, or the same reason of a failure.
//! The build has no header and no library of NVIDIA. The names with
//! `_v2` are the names of the current ABI of the driver.
//!
//! `dlopen` needs libc. A build with no libc, the static runner of
//! Linux, and a WebAssembly build have `supported` false, and `get`
//! gives the reason "this build has no GPU backend".
//!
//! Each thread that calls the driver first calls `bind`, which makes the
//! primary context current on that thread.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const ptx = @import("ptx.zig");

/// True when this build can load the driver.
pub const supported = builtin.link_libc and builtin.os.tag == .linux and !builtin.cpu.arch.isWasm();

pub const Result = c_int;
pub const DevPtr = u64;
pub const Ctx = ?*anyopaque;
pub const Module = ?*anyopaque;
pub const Function = ?*anyopaque;
pub const Stream = ?*anyopaque;
pub const Graph = ?*anyopaque;
pub const GraphExec = ?*anyopaque;

/// The functions of the driver that the backend calls.
pub const Api = struct {
    cuInit: *const fn (c_uint) callconv(.c) Result,
    cuDriverGetVersion: *const fn (*c_int) callconv(.c) Result,
    cuDeviceGetCount: *const fn (*c_int) callconv(.c) Result,
    cuDeviceGet: *const fn (*c_int, c_int) callconv(.c) Result,
    cuDeviceGetName: *const fn ([*]u8, c_int, c_int) callconv(.c) Result,
    cuDeviceGetAttribute: *const fn (*c_int, c_int, c_int) callconv(.c) Result,
    cuDeviceTotalMem_v2: *const fn (*usize, c_int) callconv(.c) Result,
    cuDevicePrimaryCtxRetain: *const fn (*Ctx, c_int) callconv(.c) Result,
    cuCtxSetCurrent: *const fn (Ctx) callconv(.c) Result,
    cuCtxSynchronize: *const fn () callconv(.c) Result,
    cuModuleLoadDataEx: *const fn (*Module, [*:0]const u8, c_uint, ?[*]c_int, ?[*]?*anyopaque) callconv(.c) Result,
    cuModuleGetFunction: *const fn (*Function, Module, [*:0]const u8) callconv(.c) Result,
    cuFuncSetAttribute: *const fn (Function, c_int, c_int) callconv(.c) Result,
    cuMemAlloc_v2: *const fn (*DevPtr, usize) callconv(.c) Result,
    cuMemFree_v2: *const fn (DevPtr) callconv(.c) Result,
    cuMemcpyHtoDAsync_v2: *const fn (DevPtr, *const anyopaque, usize, Stream) callconv(.c) Result,
    cuMemcpyDtoHAsync_v2: *const fn (*anyopaque, DevPtr, usize, Stream) callconv(.c) Result,
    cuMemcpyDtoDAsync_v2: *const fn (DevPtr, DevPtr, usize, Stream) callconv(.c) Result,
    cuMemsetD32Async: *const fn (DevPtr, c_uint, usize, Stream) callconv(.c) Result,
    cuMemGetInfo_v2: *const fn (*usize, *usize) callconv(.c) Result,
    cuStreamCreate: *const fn (*Stream, c_uint) callconv(.c) Result,
    cuStreamDestroy_v2: *const fn (Stream) callconv(.c) Result,
    cuStreamSynchronize: *const fn (Stream) callconv(.c) Result,
    cuLaunchKernel: *const fn (Function, c_uint, c_uint, c_uint, c_uint, c_uint, c_uint, c_uint, Stream, ?[*]?*anyopaque, ?[*]?*anyopaque) callconv(.c) Result,
    cuGetErrorName: *const fn (Result, *?[*:0]const u8) callconv(.c) Result,
};

/// The calls of the graphs of the driver (CUDA 11.4 and later). A driver
/// without them still runs each command; only `gpu graph` needs them.
const GraphApi = struct {
    cuStreamBeginCapture_v2: *const fn (Stream, c_int) callconv(.c) Result,
    cuStreamEndCapture: *const fn (Stream, *Graph) callconv(.c) Result,
    cuGraphInstantiateWithFlags: *const fn (*GraphExec, Graph, u64) callconv(.c) Result,
    cuGraphLaunch: *const fn (GraphExec, Stream) callconv(.c) Result,
    cuGraphExecDestroy: *const fn (GraphExec) callconv(.c) Result,
    cuGraphDestroy: *const fn (Graph) callconv(.c) Result,
};

/// The device of the process, after a successful `get`.
pub const Device = struct {
    api: Api,
    ctx: Ctx,
    dev: c_int,
    name: [128]u8,
    name_len: usize,
    /// The compute capability: 89 for 8.9.
    cc: u32,
    total: usize,
    driver: c_int,
    sms: u32,
    /// The most bytes of shared memory of a block with the opt-in.
    smem_optin: u32,
    graph: ?GraphApi = null,

    pub fn nameText(d: *const Device) []const u8 {
        return d.name[0..d.name_len];
    }
};

/// The state of the load for the process.
const State = union(enum) {
    untried,
    ok: Device,
    failed: []const u8,
};

var state: State = .untried;
var lock: std.atomic.Mutex = .unlocked;

/// Device attributes of the driver API.
const attr_cc_major = 75;
const attr_cc_minor = 76;
const attr_sms = 16;
const attr_smem_optin = 97;

/// The device, or the reason that there is none.
pub fn get() union(enum) { ok: *Device, none: []const u8 } {
    if (comptime !supported) return .{ .none = "this build has no GPU backend: build with -Dgpu=true" };
    while (!lock.tryLock()) std.Thread.yield() catch {};
    defer lock.unlock();
    if (state == .untried) state = load();
    return switch (state) {
        .ok => |*d| .{ .ok = d },
        .failed => |r| .{ .none = r },
        .untried => unreachable,
    };
}

/// Makes the primary context current on this thread.
pub fn bind(d: *const Device) void {
    _ = d.api.cuCtxSetCurrent(d.ctx);
}

/// The name of a result of the driver, such as `CUDA_ERROR_OUT_OF_MEMORY`.
pub fn errorName(d: *const Device, r: Result) []const u8 {
    var p: ?[*:0]const u8 = null;
    if (d.api.cuGetErrorName(r, &p) != 0) return "CUDA_ERROR_UNKNOWN";
    return std.mem.span(p orelse return "CUDA_ERROR_UNKNOWN");
}

fn load() State {
    if (comptime !supported) unreachable;
    const h = std.c.dlopen("libcuda.so.1", .{ .NOW = true }) orelse return .{ .failed = "libcuda.so.1 was not found" };
    var api: Api = undefined;
    inline for (@typeInfo(Api).@"struct".field_names) |fname| {
        const p = std.c.dlsym(h, fname) orelse return .{ .failed = "libcuda.so.1 has no function " ++ fname };
        @field(api, fname) = @ptrCast(@alignCast(p));
    }
    var gapi: GraphApi = undefined;
    var have_graphs = true;
    inline for (@typeInfo(GraphApi).@"struct".field_names) |fname| {
        if (std.c.dlsym(h, fname)) |p| {
            @field(gapi, fname) = @ptrCast(@alignCast(p));
        } else have_graphs = false;
    }
    if (api.cuInit(0) != 0) return .{ .failed = "cuInit failed: no usable NVIDIA GPU or driver" };
    var count: c_int = 0;
    if (api.cuDeviceGetCount(&count) != 0 or count < 1) return .{ .failed = "the driver found no GPU" };
    var d: Device = .{ .api = api, .ctx = null, .dev = 0, .name = @splat(0), .name_len = 0, .cc = 0, .total = 0, .driver = 0, .sms = 0, .smem_optin = 0 };
    if (api.cuDeviceGet(&d.dev, 0) != 0) return .{ .failed = "cuDeviceGet failed" };
    var major: c_int = 0;
    var minor: c_int = 0;
    var sms: c_int = 0;
    var optin: c_int = 0;
    _ = api.cuDeviceGetAttribute(&major, attr_cc_major, d.dev);
    _ = api.cuDeviceGetAttribute(&minor, attr_cc_minor, d.dev);
    _ = api.cuDeviceGetAttribute(&sms, attr_sms, d.dev);
    _ = api.cuDeviceGetAttribute(&optin, attr_smem_optin, d.dev);
    d.cc = @intCast(@max(0, major * 10 + minor));
    d.sms = @intCast(@max(0, sms));
    d.smem_optin = @intCast(@max(0, optin));
    if (d.cc < 52) return .{ .failed = "the GPU has a compute capability below 5.2" };
    _ = api.cuDeviceGetName(&d.name, d.name.len - 1, d.dev);
    d.name_len = std.mem.indexOfScalar(u8, &d.name, 0) orelse d.name.len;
    _ = api.cuDeviceTotalMem_v2(&d.total, d.dev);
    _ = api.cuDriverGetVersion(&d.driver);
    if (have_graphs) d.graph = gapi;
    if (api.cuDevicePrimaryCtxRetain(&d.ctx, d.dev) != 0) return .{ .failed = "the primary context of the GPU is not available" };
    return .{ .ok = d };
}

// ---- The calls of the driver that gpu.zig makes (as metal.zig) ----

pub const name = "CUDA";

pub fn fatal(r: Result) bool {
    // 700 illegal address, 702 launch timeout, 719 launch failed, and
    // 999 unknown leave the context unusable.
    return r == 700 or r == 702 or r == 719 or r == 999;
}

pub fn ccText(d: *const Device, buf: []u8) []const u8 {
    return std.fmt.bufPrint(buf, "{d}.{d}", .{ d.cc / 10, d.cc % 10 }) catch "";
}

pub fn driverText(d: *const Device, buf: []u8) []const u8 {
    return std.fmt.bufPrint(buf, "{d}.{d}", .{ @divTrunc(d.driver, 1000), @divTrunc(@mod(d.driver, 1000), 10) }) catch "";
}

pub fn streamCreate(d: *Device, s: *Stream) Result {
    // 1 is CU_STREAM_NON_BLOCKING.
    return d.api.cuStreamCreate(s, 1);
}

pub fn streamDestroy(d: *Device, s: Stream) Result {
    return d.api.cuStreamDestroy_v2(s);
}

pub fn streamSync(d: *Device, s: Stream) Result {
    return d.api.cuStreamSynchronize(s);
}

pub fn memAlloc(d: *Device, p: *u64, size: usize) Result {
    return d.api.cuMemAlloc_v2(p, size);
}

pub fn memFreeSized(d: *Device, p: u64, _: usize) Result {
    return d.api.cuMemFree_v2(p);
}

pub fn memInfo(d: *Device, free: *usize, total: *usize) Result {
    return d.api.cuMemGetInfo_v2(free, total);
}

pub fn htod(d: *Device, dst: u64, src: *const anyopaque, n: usize, s: Stream) Result {
    return d.api.cuMemcpyHtoDAsync_v2(dst, src, n, s);
}

pub fn dtoh(d: *Device, dst: *anyopaque, src: u64, n: usize, s: Stream) Result {
    const r = d.api.cuMemcpyDtoHAsync_v2(dst, src, n, s);
    if (r != 0) return r;
    return d.api.cuStreamSynchronize(s);
}

pub fn dtod(d: *Device, dst: u64, src: u64, n: usize, s: Stream) Result {
    return d.api.cuMemcpyDtoDAsync_v2(dst, src, n, s);
}

pub fn memset32(d: *Device, dst: u64, v: u32, count: usize, s: Stream) Result {
    return d.api.cuMemsetD32Async(dst, v, count, s);
}

pub fn moduleLoad(d: *Device, m: *Module, which: ptx.Mod, log: []u8) Result {
    const text = ptx.module(std.heap.c_allocator, which) catch return 2;
    defer std.heap.c_allocator.free(text);
    // 5 is CU_JIT_ERROR_LOG_BUFFER, 6 its size.
    var opts = [_]c_int{ 5, 6 };
    var vals = [_]?*anyopaque{ log.ptr, @ptrFromInt(log.len - 1) };
    return d.api.cuModuleLoadDataEx(m, text.ptr, 2, &opts, &vals);
}

pub fn getFunction(d: *Device, f: *Function, m: Module, fname: [:0]const u8) Result {
    return d.api.cuModuleGetFunction(f, m, fname);
}

pub fn launch(d: *Device, f: Function, grid: [2]u32, threads: u32, s: Stream, params: []?*anyopaque) Result {
    return d.api.cuLaunchKernel(f, grid[0], grid[1], 1, threads, 1, 1, 0, s, params.ptr, null);
}

// ---- Graphs: the capture of the work of a stream, run again later ----

pub const has_graphs = true;

pub fn graphsOk(d: *const Device) bool {
    return d.graph != null;
}

/// Starts the capture of `s`. 2 is CU_STREAM_CAPTURE_MODE_RELAXED: the
/// thread may load modules and allocate memory while the stream captures.
pub fn captureBegin(d: *Device, s: Stream) Result {
    return d.graph.?.cuStreamBeginCapture_v2(s, 2);
}

/// Ends the capture of `s` and makes the graph ready to launch.
pub fn captureEnd(d: *Device, s: Stream, exec: *GraphExec) Result {
    const g = d.graph.?;
    var graph: Graph = null;
    const r = g.cuStreamEndCapture(s, &graph);
    if (r != 0) {
        if (graph != null) _ = g.cuGraphDestroy(graph);
        return r;
    }
    const ri = g.cuGraphInstantiateWithFlags(exec, graph, 0);
    _ = g.cuGraphDestroy(graph);
    return ri;
}

pub fn graphLaunch(d: *Device, exec: GraphExec, s: Stream) Result {
    return d.graph.?.cuGraphLaunch(exec, s);
}

pub fn graphFree(d: *Device, exec: GraphExec) void {
    _ = d.graph.?.cuGraphExecDestroy(exec);
}
