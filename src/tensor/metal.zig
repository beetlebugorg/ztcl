//! The Metal driver of the GPU backend of `ztcl::tensor` on macOS
//! (docs/dev/tensor-gpu.md, "Metal").
//!
//! It has the calls of `cuda.zig` that `gpu.zig` makes: memory, copies,
//! modules, and launches. Metal and the Objective-C runtime load with
//! `dlopen` at the first `get`, as `vz.zig` and the audio of macOS do, so
//! the build needs no header and no SDK.
//!
//! Memory. A device pointer is a GPU address (`gpuAddress`, macOS 13) in
//! a chunk: a shared `MTLBuffer` of 256 MiB, or of the size of a larger
//! allocation. Each chunk has a list of free ranges, sorted by offset,
//! that merge on a free. A chunk stays until the end of the process, so a
//! command that is still on the GPU never reads a released buffer. A
//! kernel takes its pointers in its argument bytes, so each compute
//! encoder makes each chunk resident with `useResource:usage:`.
//!
//! Order. A stream is a command queue with one open command buffer. The
//! launches of a stream go into one compute encoder, whose dispatches run
//! in order (the serial dispatch of Metal). A copy or a fill goes into a
//! blit encoder of the same command buffer, so it runs in the order of
//! the commands. A copy from the host goes through a staging buffer that
//! the blit copies, because the GPU may still read the destination. A
//! command buffer goes to the GPU after 64 dispatches, and at each
//! synchronization. A copy to the host waits for the stream and reads the
//! chunk through its `contents`.
//!
//! Kernels. A module is a library of `msl.zig`, compiled with
//! `newLibraryWithSource:` with the fast math off, so `+`, `*`, `/`, and
//! `sqrt` round as IEEE 754. A kernel takes its parameters as one struct
//! in `setBytes`. Its layout comes from the PTX of the same kernel in
//! `ptx.zig`: the parameters in order, each at the alignment of its
//! type. So `gpu.zig` gives a launch the same list of parameters on both
//! drivers.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const ptx = @import("ptx.zig");
const msl = @import("msl.zig");

/// True when this build can load Metal.
pub const supported = builtin.os.tag == .macos and !builtin.cpu.arch.isWasm();

pub const name = "Metal";

pub const Result = c_int;
const ok: Result = 0;
/// The results of the driver.
const e_alloc: Result = 2;
const e_compile: Result = 200;
const e_function: Result = 500;
const e_launch: Result = 719;
const e_args: Result = 1;
const e_lost: Result = 999;

const Id = ?*anyopaque;
const Sel = ?*anyopaque;

pub const Stream = ?*Queue;
pub const Module = ?*Lib;
pub const Function = ?*Fn;

const ca = if (supported) std.heap.c_allocator else undefined;

extern "c" fn dlopen(path: [*:0]const u8, mode: c_int) ?*anyopaque;
extern "c" fn dlsym(handle: ?*anyopaque, symbol: [*:0]const u8) ?*anyopaque;

const Rt = struct {
    msg_send: *const anyopaque,
    get_class: *const fn ([*:0]const u8) callconv(.c) Id,
    sel: *const fn ([*:0]const u8) callconv(.c) Sel,
    pool_push: *const fn () callconv(.c) ?*anyopaque,
    pool_pop: *const fn (?*anyopaque) callconv(.c) void,
    create_device: *const fn () callconv(.c) Id,
};

var rt: Rt = undefined;

fn call(comptime F: type, target: anytype, selector: [*:0]const u8, args: anytype) @typeInfo(F).@"fn".return_type.? {
    const f: *const F = @ptrCast(@alignCast(rt.msg_send));
    return @call(.auto, f, .{ @as(Id, @ptrCast(target)), rt.sel(selector) } ++ args);
}

fn send(target: Id, selector: [*:0]const u8) Id {
    return call(fn (Id, Sel) callconv(.c) Id, target, selector, .{});
}

fn release(obj: Id) void {
    if (obj != null) _ = send(obj, "release");
}

fn retain(obj: Id) Id {
    return send(obj, "retain");
}

/// An autoreleased `NSString`.
fn nsString(text: [*:0]const u8) Id {
    return call(fn (Id, Sel, [*:0]const u8) callconv(.c) Id, rt.get_class("NSString"), "stringWithUTF8String:", .{text});
}

fn utf8(s: Id) []const u8 {
    if (s == null) return "";
    const p = call(fn (Id, Sel) callconv(.c) ?[*:0]const u8, s, "UTF8String", .{}) orelse return "";
    return std.mem.span(p);
}

const MTLSize = extern struct { w: usize, h: usize, d: usize };
const NSRange = extern struct { loc: usize, len: usize };

/// `MTLResourceStorageModeShared` with the default cache mode.
const storage_shared: usize = 0;
/// `MTLResourceUsageRead | MTLResourceUsageWrite`.
const usage_rw: usize = 3;
/// `MTLCommandBufferStatusError`.
const status_error: usize = 5;

/// A shared buffer that holds allocations.
const Chunk = struct {
    buf: Id,
    base: u64,
    host: [*]u8,
    size: usize,
    /// Free ranges: offsets and sizes, sorted by offset.
    free: std.ArrayList([2]usize) = .empty,
};

const chunk_size: usize = 256 << 20;

/// The device of the process, after a successful `get`.
pub const Device = struct {
    dev: Id,
    name: [128]u8 = @splat(0),
    name_len: usize = 0,
    /// The GPU family of Apple: 7 for an M1.
    cc: u32 = 0,
    /// The grid of an element kernel scales by this count.
    sms: u32 = 32,
    total: usize = 0,
    driver: c_int = 0,
    smem_optin: u32 = 32768,
    chunks: std.ArrayList(Chunk) = .empty,
    lock: std.atomic.Mutex = .unlocked,

    pub fn nameText(d: *const Device) []const u8 {
        return d.name[0..d.name_len];
    }
};

const State = union(enum) {
    untried,
    ok: Device,
    failed: []const u8,
};

var state: State = .untried;
var lock: std.atomic.Mutex = .unlocked;

/// The device, or the reason that there is none.
pub fn get() union(enum) { ok: *Device, none: []const u8 } {
    if (comptime !supported) return .{ .none = "this build has no GPU backend" };
    while (!lock.tryLock()) std.Thread.yield() catch {};
    defer lock.unlock();
    if (state == .untried) state = load();
    return switch (state) {
        .ok => |*d| .{ .ok = d },
        .failed => |r| .{ .none = r },
        .untried => unreachable,
    };
}

fn load() State {
    const objc = dlopen("/usr/lib/libobjc.A.dylib", 1) orelse return .{ .failed = "libobjc was not found" };
    _ = dlopen("/System/Library/Frameworks/Foundation.framework/Foundation", 1) orelse return .{ .failed = "Foundation was not found" };
    const metal = dlopen("/System/Library/Frameworks/Metal.framework/Metal", 1) orelse return .{ .failed = "Metal.framework was not found" };
    rt = .{
        .msg_send = dlsym(objc, "objc_msgSend") orelse return .{ .failed = "libobjc has no objc_msgSend" },
        .get_class = @ptrCast(@alignCast(dlsym(objc, "objc_getClass") orelse return .{ .failed = "libobjc has no objc_getClass" })),
        .sel = @ptrCast(@alignCast(dlsym(objc, "sel_registerName") orelse return .{ .failed = "libobjc has no sel_registerName" })),
        .pool_push = @ptrCast(@alignCast(dlsym(objc, "objc_autoreleasePoolPush") orelse return .{ .failed = "libobjc has no autorelease pool" })),
        .pool_pop = @ptrCast(@alignCast(dlsym(objc, "objc_autoreleasePoolPop") orelse return .{ .failed = "libobjc has no autorelease pool" })),
        .create_device = @ptrCast(@alignCast(dlsym(metal, "MTLCreateSystemDefaultDevice") orelse return .{ .failed = "Metal has no MTLCreateSystemDefaultDevice" })),
    };
    const pool = rt.pool_push();
    defer rt.pool_pop(pool);
    const dev = rt.create_device();
    if (dev == null) return .{ .failed = "Metal found no GPU" };
    // MTLGPUFamilyMetal3 (5001): the GPU addresses of buffers in the
    // argument bytes of a kernel.
    if (!call(fn (Id, Sel, isize) callconv(.c) bool, dev, "supportsFamily:", .{5001})) return .{ .failed = "the GPU does not support Metal 3" };
    var d: Device = .{ .dev = dev };
    const n = utf8(send(dev, "name"));
    const len = @min(n.len, d.name.len - 1);
    @memcpy(d.name[0..len], n[0..len]);
    d.name_len = len;
    // The Apple families 7 (M1) to 10: MTLGPUFamilyApple7 is 1007.
    var fam: u32 = 10;
    while (fam >= 7) : (fam -= 1) {
        if (call(fn (Id, Sel, isize) callconv(.c) bool, dev, "supportsFamily:", .{@as(isize, 1000 + fam)})) break;
    }
    d.cc = fam;
    d.total = call(fn (Id, Sel) callconv(.c) u64, dev, "recommendedMaxWorkingSetSize", .{});
    d.driver = 3000;
    return .{ .ok = d };
}

pub fn bind(_: *const Device) void {}

pub fn errorName(_: *const Device, r: Result) []const u8 {
    return switch (r) {
        e_alloc => "out of memory",
        e_compile => "the library did not compile",
        e_function => "no such kernel",
        e_launch => "the command buffer failed",
        e_args => "bad arguments",
        else => "unknown error",
    };
}

/// True when a result leaves the stream unusable.
pub fn fatal(r: Result) bool {
    return r == e_launch or r == e_lost;
}

/// The info of the device for `gpu info`: the family and the language.
pub fn ccText(d: *const Device, buf: []u8) []const u8 {
    return std.fmt.bufPrint(buf, "apple{d}", .{d.cc}) catch "";
}

pub fn driverText(_: *const Device, buf: []u8) []const u8 {
    return std.fmt.bufPrint(buf, "Metal 3", .{}) catch "";
}

// ---- Memory ----

fn newChunk(d: *Device, size: usize) ?*Chunk {
    const buf = call(fn (Id, Sel, usize, usize) callconv(.c) Id, d.dev, "newBufferWithLength:options:", .{ size, storage_shared });
    if (buf == null) return null;
    const base = call(fn (Id, Sel) callconv(.c) u64, buf, "gpuAddress", .{});
    const host: [*]u8 = @ptrCast(call(fn (Id, Sel) callconv(.c) ?*anyopaque, buf, "contents", .{}) orelse {
        release(buf);
        return null;
    });
    d.chunks.append(ca, .{ .buf = buf, .base = base, .host = host, .size = size }) catch {
        release(buf);
        return null;
    };
    const c = &d.chunks.items[d.chunks.items.len - 1];
    c.free.append(ca, .{ 0, size }) catch {};
    return c;
}

fn takeRange(c: *Chunk, n: usize) ?usize {
    for (c.free.items, 0..) |*r, i| {
        if (r[1] < n) continue;
        const off = r[0];
        if (r[1] == n) _ = c.free.orderedRemove(i) else {
            r[0] += n;
            r[1] -= n;
        }
        return off;
    }
    return null;
}

pub fn memAlloc(d: *Device, p: *u64, size: usize) Result {
    while (!d.lock.tryLock()) std.Thread.yield() catch {};
    defer d.lock.unlock();
    const n = std.mem.alignForward(usize, @max(size, 1), 256);
    for (d.chunks.items) |*c| {
        if (takeRange(c, n)) |off| {
            p.* = c.base + off;
            return ok;
        }
    }
    const c = newChunk(d, @max(n, chunk_size)) orelse return e_alloc;
    const off = takeRange(c, n) orelse return e_alloc;
    p.* = c.base + off;
    return ok;
}

fn chunkOf(d: *Device, p: u64) ?*Chunk {
    for (d.chunks.items) |*c| {
        if (p >= c.base and p < c.base + c.size) return c;
    }
    return null;
}

/// Gives back a range. The caller gives the size of its allocation:
/// `gpu.zig` keeps it in `Buf.bytes`.
pub fn memFreeSized(d: *Device, p: u64, size: usize) Result {
    while (!d.lock.tryLock()) std.Thread.yield() catch {};
    defer d.lock.unlock();
    const c = chunkOf(d, p) orelse return e_args;
    var off: usize = @intCast(p - c.base);
    var n = std.mem.alignForward(usize, @max(size, 1), 256);
    var i: usize = 0;
    while (i < c.free.items.len and c.free.items[i][0] < off) i += 1;
    // Merge with the range after, then with the range before.
    if (i < c.free.items.len and c.free.items[i][0] == off + n) {
        n += c.free.items[i][1];
        _ = c.free.orderedRemove(i);
    }
    if (i > 0 and c.free.items[i - 1][0] + c.free.items[i - 1][1] == off) {
        off = c.free.items[i - 1][0];
        n += c.free.items[i - 1][1];
        i -= 1;
        _ = c.free.orderedRemove(i);
    }
    c.free.insert(ca, i, .{ off, n }) catch return e_alloc;
    return ok;
}

pub fn memInfo(d: *Device, free: *usize, total: *usize) Result {
    total.* = d.total;
    free.* = d.total;
    return ok;
}

// ---- Streams ----

const Kind = enum { none, compute, blit };

pub const Queue = struct {
    dev: *Device,
    q: Id,
    cb: Id = null,
    enc: Id = null,
    kind: Kind = .none,
    /// The chunks that the open compute encoder made resident.
    resident: usize = 0,
    dispatches: u32 = 0,
    /// Committed command buffers, retained, oldest first.
    inflight: std.ArrayList(Id) = .empty,
    /// Staging buffers of host copies, released at a synchronization.
    staging: std.ArrayList(Id) = .empty,
    failed: bool = false,
};

pub fn streamCreate(d: *Device, s: *Stream) Result {
    const q = send(d.dev, "newCommandQueue");
    if (q == null) return e_lost;
    const qq = ca.create(Queue) catch return e_alloc;
    qq.* = .{ .dev = d, .q = q };
    s.* = qq;
    return ok;
}

pub fn streamDestroy(_: *Device, s: Stream) Result {
    const q = s orelse return ok;
    _ = streamSync(q.dev, q);
    q.inflight.deinit(ca);
    q.staging.deinit(ca);
    release(q.q);
    ca.destroy(q);
    return ok;
}

fn endEncoder(q: *Queue) void {
    if (q.enc != null) {
        _ = call(fn (Id, Sel) callconv(.c) void, q.enc, "endEncoding", .{});
        release(q.enc);
        q.enc = null;
    }
    q.kind = .none;
}

fn commit(q: *Queue) void {
    endEncoder(q);
    const cb = q.cb orelse return;
    _ = call(fn (Id, Sel) callconv(.c) void, cb, "commit", .{});
    q.inflight.append(ca, cb) catch {
        _ = call(fn (Id, Sel) callconv(.c) void, cb, "waitUntilCompleted", .{});
        release(cb);
    };
    q.cb = null;
    q.dispatches = 0;
}

fn encoder(q: *Queue, kind: Kind) Id {
    if (q.kind == kind) {
        if (kind == .compute) residentChunks(q);
        return q.enc;
    }
    endEncoder(q);
    const pool = rt.pool_push();
    defer rt.pool_pop(pool);
    if (q.cb == null) q.cb = retain(send(q.q, "commandBuffer"));
    q.enc = retain(send(q.cb, if (kind == .compute) "computeCommandEncoder" else "blitCommandEncoder"));
    q.kind = kind;
    q.resident = 0;
    if (kind == .compute) residentChunks(q);
    return q.enc;
}

/// Makes the chunks that the encoder does not have yet resident.
fn residentChunks(q: *Queue) void {
    const d = q.dev;
    while (!d.lock.tryLock()) std.Thread.yield() catch {};
    defer d.lock.unlock();
    while (q.resident < d.chunks.items.len) : (q.resident += 1) {
        call(fn (Id, Sel, Id, usize) callconv(.c) void, q.enc, "useResource:usage:", .{ d.chunks.items[q.resident].buf, usage_rw });
    }
}

pub fn streamSync(_: *Device, s: Stream) Result {
    const q = s orelse return ok;
    commit(q);
    for (q.inflight.items) |cb| {
        _ = call(fn (Id, Sel) callconv(.c) void, cb, "waitUntilCompleted", .{});
        if (call(fn (Id, Sel) callconv(.c) usize, cb, "status", .{}) == status_error) q.failed = true;
        release(cb);
    }
    q.inflight.clearRetainingCapacity();
    for (q.staging.items) |b| release(b);
    q.staging.clearRetainingCapacity();
    return if (q.failed) e_launch else ok;
}

/// A range of a chunk as a buffer and an offset.
fn place(d: *Device, p: u64) ?struct { buf: Id, off: usize, host: [*]u8 } {
    while (!d.lock.tryLock()) std.Thread.yield() catch {};
    defer d.lock.unlock();
    const c = chunkOf(d, p) orelse return null;
    const off: usize = @intCast(p - c.base);
    return .{ .buf = c.buf, .off = off, .host = c.host + off };
}

pub fn htod(d: *Device, dst: u64, src: *const anyopaque, n: usize, s: Stream) Result {
    const q = s.?;
    const at = place(d, dst) orelse return e_args;
    const stage = call(fn (Id, Sel, *const anyopaque, usize, usize) callconv(.c) Id, d.dev, "newBufferWithBytes:length:options:", .{ src, n, storage_shared });
    if (stage == null) return e_alloc;
    q.staging.append(ca, stage) catch {
        release(stage);
        return e_alloc;
    };
    const enc = encoder(q, .blit);
    call(fn (Id, Sel, Id, usize, Id, usize, usize) callconv(.c) void, enc, "copyFromBuffer:sourceOffset:toBuffer:destinationOffset:size:", .{ stage, 0, at.buf, at.off, n });
    return ok;
}

pub fn dtoh(d: *Device, dst: *anyopaque, src: u64, n: usize, s: Stream) Result {
    const r = streamSync(d, s);
    if (r != ok) return r;
    const at = place(d, src) orelse return e_args;
    @memcpy(@as([*]u8, @ptrCast(dst))[0..n], at.host[0..n]);
    return ok;
}

pub fn dtod(d: *Device, dst: u64, src: u64, n: usize, s: Stream) Result {
    const q = s.?;
    const a = place(d, src) orelse return e_args;
    const b = place(d, dst) orelse return e_args;
    const enc = encoder(q, .blit);
    call(fn (Id, Sel, Id, usize, Id, usize, usize) callconv(.c) void, enc, "copyFromBuffer:sourceOffset:toBuffer:destinationOffset:size:", .{ a.buf, a.off, b.buf, b.off, n });
    return ok;
}

/// Sets `count` words of 32 bits to `v`. Metal fills bytes, so `v` has
/// four equal bytes: `gpu.zig` fills with 0.
pub fn memset32(d: *Device, dst: u64, v: u32, count: usize, s: Stream) Result {
    const q = s.?;
    const b: u8 = @truncate(v);
    if (v != @as(u32, b) * 0x01010101) return e_args;
    const at = place(d, dst) orelse return e_args;
    const enc = encoder(q, .blit);
    call(fn (Id, Sel, Id, NSRange, u8) callconv(.c) void, enc, "fillBuffer:range:value:", .{ at.buf, NSRange{ .loc = at.off, .len = count * 4 }, b });
    return ok;
}

// ---- Modules and launches ----

pub const Lib = struct {
    lib: Id,
    /// The PTX of the same module, for the layouts of the parameters.
    ptx: [:0]u8,
    fns: std.StringHashMapUnmanaged(*Fn) = .empty,
};

pub const Fn = struct {
    pipe: Id,
    /// The offset and the size of each parameter in the argument bytes.
    offs: [16]u16 = @splat(0),
    sizes: [16]u16 = @splat(0),
    count: u8 = 0,
    total: u16 = 0,
};

pub fn moduleLoad(d: *Device, m: *Module, which: ptx.Mod, log: []u8) Result {
    const pool = rt.pool_push();
    defer rt.pool_pop(pool);
    const text = msl.module(ca, which) catch return e_alloc;
    defer ca.free(text);
    const opts = send(send(rt.get_class("MTLCompileOptions"), "alloc"), "init");
    defer release(opts);
    // The fast math off: IEEE 754 rounding of each op, and no
    // contraction of a * b + c into an fma.
    call(fn (Id, Sel, bool) callconv(.c) void, opts, "setFastMathEnabled:", .{false});
    // MTLLanguageVersion3_0.
    call(fn (Id, Sel, usize) callconv(.c) void, opts, "setLanguageVersion:", .{0x30000});
    var err: Id = null;
    const lib = call(fn (Id, Sel, Id, Id, *Id) callconv(.c) Id, d.dev, "newLibraryWithSource:options:error:", .{ nsString(text.ptr), opts, &err });
    if (lib == null) {
        const msg = utf8(send(err, "localizedDescription"));
        const k = @min(msg.len, log.len -| 1);
        @memcpy(log[0..k], msg[0..k]);
        if (log.len > 0) log[k] = 0;
        return e_compile;
    }
    const p = ptx.module(ca, which) catch {
        release(lib);
        return e_alloc;
    };
    const l = ca.create(Lib) catch {
        release(lib);
        ca.free(p);
        return e_alloc;
    };
    l.* = .{ .lib = lib, .ptx = p };
    m.* = l;
    return ok;
}

pub fn getFunction(d: *Device, f: *Function, m: Module, fname: [:0]const u8) Result {
    const l = m orelse return e_args;
    if (l.fns.get(fname)) |x| {
        f.* = x;
        return ok;
    }
    const pool = rt.pool_push();
    defer rt.pool_pop(pool);
    const func = call(fn (Id, Sel, Id) callconv(.c) Id, l.lib, "newFunctionWithName:", .{nsString(fname.ptr)});
    if (func == null) return e_function;
    defer release(func);
    var err: Id = null;
    const pipe = call(fn (Id, Sel, Id, *Id) callconv(.c) Id, d.dev, "newComputePipelineStateWithFunction:error:", .{ func, &err });
    if (pipe == null) return e_compile;
    const x = ca.create(Fn) catch return e_alloc;
    x.* = .{ .pipe = pipe };
    // A GEMM kernel with a small tile has the parameters of the kernel
    // of the PTX with no suffix (msl.tileName).
    var base: []const u8 = fname;
    for ([_][]const u8{ "_t64", "_t32", "_t16" }) |suf| {
        if (std.mem.endsWith(u8, base, suf)) base = base[0 .. base.len - suf.len];
    }
    if (!layout(l.ptx, base, x)) {
        ca.destroy(x);
        release(pipe);
        return e_function;
    }
    const key = ca.dupe(u8, fname) catch return e_alloc;
    l.fns.put(ca, key, x) catch return e_alloc;
    f.* = x;
    return ok;
}

/// Reads the parameters of the entry `fname` from the PTX text: `.param
/// .u64`, `.u32`, `.f64`, `.f32`, and `.align N .b8 NAME[SIZE]`.
pub fn layout(text: []const u8, fname: []const u8, x: *Fn) bool {
    var buf: [96]u8 = undefined;
    const head = std.fmt.bufPrint(&buf, ".entry {s}(", .{fname}) catch return false;
    const start = (std.mem.indexOf(u8, text, head) orelse return false) + head.len;
    const end = start + (std.mem.indexOfScalar(u8, text[start..], ')') orelse return false);
    var off: usize = 0;
    x.count = 0;
    var it = std.mem.splitScalar(u8, text[start..end], ',');
    while (it.next()) |raw| {
        const p = std.mem.trim(u8, raw, " \n\t");
        if (p.len == 0) continue;
        var size: usize = 0;
        var al: usize = 0;
        if (std.mem.indexOf(u8, p, ".u64") != null or std.mem.indexOf(u8, p, ".f64") != null) {
            size = 8;
            al = 8;
        } else if (std.mem.indexOf(u8, p, ".u32") != null or std.mem.indexOf(u8, p, ".f32") != null) {
            size = 4;
            al = 4;
        } else if (std.mem.indexOf(u8, p, ".align ")) |i| {
            var w = std.mem.tokenizeScalar(u8, p[i + 7 ..], ' ');
            al = std.fmt.parseInt(usize, w.next() orelse return false, 10) catch return false;
            const lb = std.mem.indexOfScalar(u8, p, '[') orelse return false;
            const rb = std.mem.indexOfScalar(u8, p, ']') orelse return false;
            size = std.fmt.parseInt(usize, p[lb + 1 .. rb], 10) catch return false;
        } else return false;
        if (x.count >= x.offs.len) return false;
        off = std.mem.alignForward(usize, off, al);
        x.offs[x.count] = @intCast(off);
        x.sizes[x.count] = @intCast(size);
        x.count += 1;
        off += size;
    }
    x.total = @intCast(std.mem.alignForward(usize, off, 8));
    return true;
}

pub fn launch(d: *Device, f: Function, grid: [2]u32, threads: u32, s: Stream, params: []?*anyopaque) Result {
    _ = d;
    const q = s.?;
    const x = f.?;
    if (params.len != x.count) return e_args;
    var bytes: [1024]u8 align(8) = @splat(0);
    for (params, 0..) |p, i| {
        const src: [*]const u8 = @ptrCast(p orelse return e_args);
        @memcpy(bytes[x.offs[i]..][0..x.sizes[i]], src[0..x.sizes[i]]);
    }
    const enc = encoder(q, .compute);
    call(fn (Id, Sel, Id) callconv(.c) void, enc, "setComputePipelineState:", .{x.pipe});
    call(fn (Id, Sel, *const anyopaque, usize, usize) callconv(.c) void, enc, "setBytes:length:atIndex:", .{ &bytes, @max(x.total, 8), 0 });
    call(fn (Id, Sel, MTLSize, MTLSize) callconv(.c) void, enc, "dispatchThreadgroups:threadsPerThreadgroup:", .{ MTLSize{ .w = grid[0], .h = grid[1], .d = 1 }, MTLSize{ .w = threads, .h = 1, .d = 1 } });
    q.dispatches += 1;
    if (q.dispatches >= 64) commit(q);
    return ok;
}

test "layout reads the parameters of a PTX entry" {
    const text = ".visible .entry bin_add_f32(\n    .param .u64 pa, .param .u64 pb, .param .u64 po, .param .u32 pn, .param .u32 prank,\n    .param .align 4 .b8 pshape[96])\n{";
    var x: Fn = .{ .pipe = null };
    try std.testing.expect(layout(text, "bin_add_f32", &x));
    try std.testing.expectEqual(@as(u8, 6), x.count);
    try std.testing.expectEqualSlices(u16, &.{ 0, 8, 16, 24, 28, 32 }, x.offs[0..6]);
    try std.testing.expectEqual(@as(u16, 128), x.total);
    const adam = ".entry adam_f32(.param .u64 pp, .param .u64 pg, .param .u64 pm, .param .u64 pv, .param .u64 ppo, .param .u64 pmo, .param .u64 pvo, .param .u32 pn, .param .align 8 .b8 pf[56])";
    try std.testing.expect(layout(adam, "adam_f32", &x));
    try std.testing.expectEqual(@as(u16, 56), x.offs[7]);
    try std.testing.expectEqual(@as(u16, 64), x.offs[8]);
}

// ---- Graphs: Metal has none; `gpu graph` runs its script each time ----

pub const has_graphs = false;
pub const GraphExec = ?*anyopaque;

pub fn graphsOk(_: *const Device) bool {
    return false;
}
