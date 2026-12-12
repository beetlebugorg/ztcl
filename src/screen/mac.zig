//! The macOS backend of `ztcl::screen` (ztcl#2378): ScreenCaptureKit,
//! with CoreGraphics as the fallback.
//!
//! The functions load with `dlopen` and `dlsym`, so the build needs no
//! SDK, as in `dnssd_darwin.zig`. The Objective-C calls go through
//! `objc_msgSend` with a function type for each call.
//!
//! Before each picture, `CGPreflightScreenCaptureAccess` checks the
//! Screen Recording permission of the process. With no permission the
//! picture is `error.Denied`, and no dialog of the system opens: the user
//! turns the permission on in System Settings.
//!
//! On macOS 14 and later a picture is `SCScreenshotManager
//! captureImageWithFilter:configuration:completionHandler:`. The content
//! of the screen comes first, from `SCShareableContent
//! getShareableContentWithCompletionHandler:`; the filter is one display,
//! or one window with its `windowID` (after `NSApplicationLoad`, since
//! the filter of a window needs a connection to the window server). Both calls are asynchronous: each
//! takes a block, made here by hand as a global block (the flag
//! `BLOCK_IS_GLOBAL`, so `Block_copy` keeps it in place) from a pool that
//! is never freed, since the system reads a block after its handler.
//! The caller waits on a dispatch semaphore of the call until the
//! deadline. A call that times out is left to its handler, which frees
//! it.
//! Before macOS 14, a display is `CGDisplayCreateImage` and a window is
//! `CGWindowListCreateImage`.
//!
//! A `CGImage` becomes RGBA through a bitmap context of 8-bit RGBA in
//! sRGB, with the alpha premultiplied; the pixels with some alpha (the
//! shadow of a window) are divided back for the PNG.
//!
//! The picture of the whole desktop puts the picture of each display at
//! its place, in pixels: the origin of a display in points times the
//! scale of the main display. `displays` gives the size of each display
//! in pixels, its place in those pixels, and its scale.
//!
//! `capture` and `displays` go through `backend`, a table of functions,
//! so the tests give a fake one where CI has no screen and no permission.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const png = @import("png.zig");

pub const supported = builtin.os.tag == .macos;

pub const Error = error{ OutOfMemory, Denied, NoWindow, NoDisplay, Timeout, Unsupported, Failed };

pub const Display = struct {
    id: u32,
    x: i32,
    y: i32,
    width: u32,
    height: u32,
    scale: f64,
    primary: bool,
};

/// The functions of a backend. `display` and `window` give one picture;
/// `granted` tells whether the process may take pictures.
pub const Backend = struct {
    granted: *const fn () bool,
    displays: *const fn (a: std.mem.Allocator) Error![]Display,
    display: *const fn (a: std.mem.Allocator, id: u32, timeout_ms: u32) Error!png.Image,
    window: *const fn (a: std.mem.Allocator, id: u32, timeout_ms: u32) Error!png.Image,
};

/// The backend of the system. Tests put a fake one here.
pub var backend: Backend = .{ .granted = realGranted, .displays = realDisplays, .display = realDisplay, .window = realWindow };

/// One picture: the window `window`, else the display `display` (an id
/// of `displays`), else the whole desktop.
pub fn capture(a: std.mem.Allocator, display: ?u32, window: ?u32, timeout_ms: u32) Error!png.Image {
    if (!backend.granted()) return error.Denied;
    if (window) |w| return backend.window(a, w, timeout_ms);
    const list = try backend.displays(a);
    if (display) |id| {
        for (list) |d| if (d.id == id) return backend.display(a, id, timeout_ms);
        return error.NoDisplay;
    }
    if (list.len == 0) return error.Unsupported;
    if (list.len == 1) return backend.display(a, list[0].id, timeout_ms);
    return desktop(a, list, timeout_ms);
}

/// The pictures of all displays, each at its place in one picture.
fn desktop(a: std.mem.Allocator, list: []const Display, timeout_ms: u32) Error!png.Image {
    var x0: i32 = std.math.maxInt(i32);
    var y0: i32 = std.math.maxInt(i32);
    var x1: i64 = std.math.minInt(i32);
    var y1: i64 = std.math.minInt(i32);
    for (list) |d| {
        x0 = @min(x0, d.x);
        y0 = @min(y0, d.y);
        x1 = @max(x1, @as(i64, d.x) + d.width);
        y1 = @max(y1, @as(i64, d.y) + d.height);
    }
    const w: u32 = @intCast(x1 - x0);
    const h: u32 = @intCast(y1 - y0);
    if (@as(u64, w) * h > png.max_pixels) return error.Unsupported;
    const out = try a.alloc(u8, @as(usize, w) * h * 4);
    @memset(out, 0);
    for (list) |d| {
        const img = try backend.display(a, d.id, timeout_ms);
        defer a.free(img.rgba);
        blit(out, w, h, img, d.x - x0, d.y - y0);
    }
    return .{ .width = w, .height = h, .rgba = out };
}

/// Copies `img` into the picture `dst` of `w` by `h` at (`dx`, `dy`),
/// cut at the edges.
pub fn blit(dst: []u8, w: u32, h: u32, img: png.Image, dx: i32, dy: i32) void {
    var row: u32 = 0;
    while (row < img.height) : (row += 1) {
        const y = @as(i64, dy) + row;
        if (y < 0 or y >= h) continue;
        const left = @max(@as(i64, dx), 0);
        const right = @min(@as(i64, dx) + img.width, @as(i64, w));
        if (right <= left) continue;
        const sx: usize = @intCast(left - @as(i64, dx));
        const n: usize = @intCast(right - left);
        const src = img.rgba[(@as(usize, row) * img.width + sx) * 4 ..][0 .. n * 4];
        @memcpy(dst[(@as(usize, @intCast(y)) * w + @as(usize, @intCast(left))) * 4 ..][0 .. n * 4], src);
    }
}

/// Divides the color of each pixel with some alpha by its alpha: the
/// bitmap context gives premultiplied colors, and a PNG has straight ones.
pub fn unpremultiply(px: []u8) void {
    var i: usize = 0;
    while (i + 4 <= px.len) : (i += 4) {
        const al: u32 = px[i + 3];
        if (al == 0 or al == 255) continue;
        inline for (0..3) |c| px[i + c] = @intCast(@min(255, (@as(u32, px[i + c]) * 255 + al / 2) / al));
    }
}

// ---- The system ----

const Id = ?*anyopaque;
const Sel = ?*anyopaque;
const CGRect = extern struct { x: f64, y: f64, w: f64, h: f64 };

extern "c" fn dlopen(path: [*:0]const u8, mode: c_int) ?*anyopaque;
extern "c" fn dlsym(handle: ?*anyopaque, name: [*:0]const u8) ?*anyopaque;
extern "c" fn dispatch_semaphore_create(value: isize) ?*anyopaque;
extern "c" fn dispatch_semaphore_wait(sem: ?*anyopaque, deadline: u64) isize;
extern "c" fn dispatch_semaphore_signal(sem: ?*anyopaque) isize;
extern "c" fn dispatch_release(obj: ?*anyopaque) void;
extern "c" fn dispatch_time(when: u64, delta: i64) u64;

const Cg = struct {
    preflight: *const fn () callconv(.c) bool,
    active: *const fn (u32, [*]u32, *u32) callconv(.c) i32,
    main_id: *const fn () callconv(.c) u32,
    bounds: *const fn (u32) callconv(.c) CGRect,
    copy_mode: *const fn (u32) callconv(.c) ?*anyopaque,
    mode_px_w: *const fn (?*anyopaque) callconv(.c) usize,
    mode_px_h: *const fn (?*anyopaque) callconv(.c) usize,
    mode_release: *const fn (?*anyopaque) callconv(.c) void,
    display_image: *const fn (u32) callconv(.c) ?*anyopaque,
    list_image: *const fn (CGRect, u32, u32, u32) callconv(.c) ?*anyopaque,
    img_w: *const fn (?*anyopaque) callconv(.c) usize,
    img_h: *const fn (?*anyopaque) callconv(.c) usize,
    img_retain: *const fn (?*anyopaque) callconv(.c) ?*anyopaque,
    img_release: *const fn (?*anyopaque) callconv(.c) void,
    rgb: *const fn () callconv(.c) ?*anyopaque,
    cs_release: *const fn (?*anyopaque) callconv(.c) void,
    bitmap: *const fn (?*anyopaque, usize, usize, usize, usize, ?*anyopaque, u32) callconv(.c) ?*anyopaque,
    draw: *const fn (?*anyopaque, CGRect, ?*anyopaque) callconv(.c) void,
    ctx_release: *const fn (?*anyopaque) callconv(.c) void,
};

const Objc = struct {
    get_class: *const fn ([*:0]const u8) callconv(.c) Id,
    sel: *const fn ([*:0]const u8) callconv(.c) Sel,
    msg: *const anyopaque,
    retain: *const fn (Id) callconv(.c) Id,
    release: *const fn (Id) callconv(.c) void,
    pool_push: *const fn () callconv(.c) ?*anyopaque,
    pool_pop: *const fn (?*anyopaque) callconv(.c) void,
    global_block: *anyopaque,
};

var load_lock: std.atomic.Value(bool) = .init(false);
var loaded = false;
var cg: ?Cg = null;
var objc: ?Objc = null;
/// True when ScreenCaptureKit has SCScreenshotManager (macOS 14).
var sck = false;

fn sym(comptime T: type, lib: ?*anyopaque, name: [*:0]const u8) ?T {
    const p = dlsym(lib, name) orelse return null;
    return @ptrCast(@alignCast(p));
}

fn load() void {
    if (comptime !supported) return;
    while (load_lock.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
    defer load_lock.store(false, .release);
    if (loaded) return;
    loaded = true;
    const lib = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", 1) orelse return;
    const names = .{
        "CGPreflightScreenCaptureAccess", "CGGetActiveDisplayList",     "CGMainDisplayID",             "CGDisplayBounds",
        "CGDisplayCopyDisplayMode",       "CGDisplayModeGetPixelWidth", "CGDisplayModeGetPixelHeight", "CGDisplayModeRelease",
        "CGDisplayCreateImage",           "CGWindowListCreateImage",    "CGImageGetWidth",             "CGImageGetHeight",
        "CGImageRetain",                  "CGImageRelease",             "CGColorSpaceCreateDeviceRGB", "CGColorSpaceRelease",
        "CGBitmapContextCreate",          "CGContextDrawImage",         "CGContextRelease",
    };
    var c: Cg = undefined;
    inline for (@typeInfo(Cg).@"struct".field_names, names) |f, n| {
        @field(c, f) = sym(@FieldType(Cg, f), lib, n) orelse return;
    }
    cg = c;
    const lo = dlopen("/usr/lib/libobjc.A.dylib", 1) orelse return;
    const sys = dlopen("/usr/lib/libSystem.B.dylib", 1) orelse return;
    var o: Objc = undefined;
    o.get_class = sym(@FieldType(Objc, "get_class"), lo, "objc_getClass") orelse return;
    o.sel = sym(@FieldType(Objc, "sel"), lo, "sel_registerName") orelse return;
    o.msg = dlsym(lo, "objc_msgSend") orelse return;
    o.retain = sym(@FieldType(Objc, "retain"), lo, "objc_retain") orelse return;
    o.release = sym(@FieldType(Objc, "release"), lo, "objc_release") orelse return;
    o.pool_push = sym(@FieldType(Objc, "pool_push"), lo, "objc_autoreleasePoolPush") orelse return;
    o.pool_pop = sym(@FieldType(Objc, "pool_pop"), lo, "objc_autoreleasePoolPop") orelse return;
    o.global_block = dlsym(sys, "_NSConcreteGlobalBlock") orelse return;
    objc = o;
    if (dlopen("/System/Library/Frameworks/ScreenCaptureKit.framework/ScreenCaptureKit", 1) != null) {
        sck = o.get_class("SCScreenshotManager") != null;
    }
}

/// `objc_msgSend` with the type `F`.
fn msg(comptime F: type) F {
    return @ptrCast(@alignCast(objc.?.msg));
}

fn send(obj: Id, name: [*:0]const u8) Id {
    return msg(*const fn (Id, Sel) callconv(.c) Id)(obj, objc.?.sel(name));
}

fn realGranted() bool {
    if (comptime !supported) return false;
    load();
    const c = cg orelse return false;
    return c.preflight();
}

fn realDisplays(a: std.mem.Allocator) Error![]Display {
    if (comptime !supported) return error.Unsupported;
    load();
    const c = cg orelse return error.Unsupported;
    var ids: [32]u32 = undefined;
    var n: u32 = 0;
    if (c.active(ids.len, &ids, &n) != 0) return error.Failed;
    const main = c.main_id();
    const main_scale = scaleOf(c, main);
    const out = try a.alloc(Display, n);
    for (ids[0..n], out) |id, *d| {
        const b = c.bounds(id);
        const s = scaleOf(c, id);
        d.* = .{
            .id = id,
            .x = @intFromFloat(@round(b.x * main_scale)),
            .y = @intFromFloat(@round(b.y * main_scale)),
            .width = @intFromFloat(@round(b.w * s)),
            .height = @intFromFloat(@round(b.h * s)),
            .scale = s,
            .primary = id == main,
        };
    }
    return out;
}

/// Pixels for each point of the display `id`.
fn scaleOf(c: Cg, id: u32) f64 {
    const m = c.copy_mode(id) orelse return 1;
    defer c.mode_release(m);
    const b = c.bounds(id);
    if (b.w <= 0) return 1;
    return @as(f64, @floatFromInt(c.mode_px_w(m))) / b.w;
}

/// The scale of the display that has the point (`x`, `y`), in points,
/// or of the main display.
fn scaleAt(c: Cg, x: f64, y: f64) f64 {
    var ids: [32]u32 = undefined;
    var n: u32 = 0;
    if (c.active(ids.len, &ids, &n) == 0) for (ids[0..n]) |id| {
        const b = c.bounds(id);
        if (x >= b.x and x < b.x + b.w and y >= b.y and y < b.y + b.h) return scaleOf(c, id);
    };
    return scaleOf(c, c.main_id());
}

fn realDisplay(a: std.mem.Allocator, id: u32, timeout_ms: u32) Error!png.Image {
    if (comptime !supported) return error.Unsupported;
    load();
    const c = cg orelse return error.Unsupported;
    if (sck) return sckCapture(a, .{ .display = id }, timeout_ms);
    const img = c.display_image(id) orelse return error.NoDisplay;
    defer c.img_release(img);
    return toRgba(a, c, img);
}

fn realWindow(a: std.mem.Allocator, id: u32, timeout_ms: u32) Error!png.Image {
    if (comptime !supported) return error.Unsupported;
    load();
    const c = cg orelse return error.Unsupported;
    if (sck) return sckCapture(a, .{ .window = id }, timeout_ms);
    // CGRectNull: the bounds of the window. kCGWindowListOptionIncludingWindow,
    // and the image of the window with no frame at its best resolution.
    const null_rect: CGRect = .{ .x = std.math.inf(f64), .y = std.math.inf(f64), .w = 0, .h = 0 };
    const img = c.list_image(null_rect, 8, id, 1 | 8) orelse return error.NoWindow;
    defer c.img_release(img);
    return toRgba(a, c, img);
}

/// The pixels of a CGImage as straight RGBA.
fn toRgba(a: std.mem.Allocator, c: Cg, img: ?*anyopaque) Error!png.Image {
    const w = c.img_w(img);
    const h = c.img_h(img);
    if (w == 0 or h == 0) return error.Failed;
    if (@as(u64, w) * h > png.max_pixels) return error.Unsupported;
    const px = try a.alloc(u8, w * h * 4);
    errdefer a.free(px);
    const cs = c.rgb() orelse return error.Failed;
    defer c.cs_release(cs);
    // kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big: R, G, B, A in memory.
    const ctx = c.bitmap(px.ptr, w, h, 8, w * 4, cs, 1 | (4 << 12)) orelse return error.Failed;
    defer c.ctx_release(ctx);
    c.draw(ctx, .{ .x = 0, .y = 0, .w = @floatFromInt(w), .h = @floatFromInt(h) }, img);
    unpremultiply(px);
    return .{ .width = @intCast(w), .height = @intCast(h), .rgba = px };
}

// ---- ScreenCaptureKit ----

const Target = union(enum) { display: u32, window: u32 };

const BLOCK_IS_GLOBAL: i32 = 1 << 28;
const BlockDesc = extern struct { reserved: usize = 0, size: usize };
const block_desc: BlockDesc = .{ .size = @sizeOf(Block) };

/// A block of a completion handler, with the call that it answers. The
/// system still reads the block after the handler returns, so a block is
/// never freed: it goes back to `free_blocks` for the next call. Its
/// fields that the system reads stay the same from call to call.
const Block = extern struct {
    isa: *anyopaque,
    flags: i32,
    reserved: i32 = 0,
    invoke: *const anyopaque,
    desc: *const BlockDesc,
    call: ?*Call,
    next: ?*Block = null,
};

var blocks_lock: std.atomic.Value(bool) = .init(false);
var free_blocks: ?*Block = null;

fn getBlock(invoke: *const anyopaque, c: *Call) Error!*Block {
    while (blocks_lock.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
    const b = free_blocks orelse b: {
        blocks_lock.store(false, .release);
        const n = std.heap.page_allocator.create(Block) catch return error.OutOfMemory;
        while (blocks_lock.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
        n.next = null;
        free_blocks = n;
        break :b n;
    };
    free_blocks = b.next;
    blocks_lock.store(false, .release);
    b.* = .{ .isa = objc.?.global_block, .flags = BLOCK_IS_GLOBAL, .invoke = invoke, .desc = &block_desc, .call = c };
    return b;
}

fn putBlock(b: *Block) void {
    while (blocks_lock.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
    b.next = free_blocks;
    free_blocks = b;
    blocks_lock.store(false, .release);
}

/// An asynchronous call: its block, its result, and its state. The
/// handler runs on a queue of the system.
const Call = struct {
    block: *Block = undefined,
    /// Signaled by the handler.
    done: ?*anyopaque = null,
    /// 0 waits, 1 answered, 2 left by a caller that timed out.
    state: std.atomic.Value(u8) = .init(0),
    result: Id = null,
    err_code: isize = 0,
    err: bool = false,

    fn make(invoke: *const anyopaque) Error!*Call {
        const c = std.heap.page_allocator.create(Call) catch return error.OutOfMemory;
        c.* = .{};
        c.done = dispatch_semaphore_create(0) orelse {
            std.heap.page_allocator.destroy(c);
            return error.Failed;
        };
        c.block = getBlock(invoke, c) catch |e| {
            dispatch_release(c.done);
            std.heap.page_allocator.destroy(c);
            return e;
        };
        return c;
    }

    /// The handler gives `obj` (retained) or the error `e`.
    fn answer(c: *Call, obj: Id, e: Id, release: *const fn (Id) void) void {
        if (e != null) {
            c.err = true;
            c.err_code = msg(*const fn (Id, Sel) callconv(.c) isize)(e, objc.?.sel("code"));
        } else c.result = obj;
        if (c.state.cmpxchgStrong(0, 1, .acq_rel, .acquire) != null) {
            // The caller is gone: free what it would have used.
            if (c.result) |r| release(r);
            c.free();
            return;
        }
        _ = dispatch_semaphore_signal(c.done);
    }

    /// Waits for the answer until `deadline` (a dispatch_time). On a
    /// timeout the call stays with its handler, which frees it.
    fn wait(c: *Call, deadline: u64) Error!void {
        if (dispatch_semaphore_wait(c.done, deadline) == 0) return;
        if (c.state.cmpxchgStrong(0, 2, .acq_rel, .acquire) == null) return error.Timeout;
        // The handler answered at the same time: take its answer.
        _ = dispatch_semaphore_wait(c.done, std.math.maxInt(u64));
    }

    fn free(c: *Call) void {
        putBlock(c.block);
        dispatch_release(c.done);
        std.heap.page_allocator.destroy(c);
    }
};

fn releaseObj(o: Id) void {
    objc.?.release(o);
}

fn releaseImage(o: Id) void {
    cg.?.img_release(o);
}

fn onContent(block: *anyopaque, content: Id, err: Id) callconv(.c) void {
    const c: *Call = @as(*Block, @ptrCast(@alignCast(block))).call.?;
    c.answer(if (content != null) objc.?.retain(content) else null, err, releaseObj);
}

fn onImage(block: *anyopaque, img: Id, err: Id) callconv(.c) void {
    const c: *Call = @as(*Block, @ptrCast(@alignCast(block))).call.?;
    c.answer(if (img != null) cg.?.img_retain(img) else null, err, releaseImage);
}

/// SCStreamErrorUserDeclined.
const sc_user_declined: isize = -3801;

fn sckError(code: isize) Error {
    return if (code == sc_user_declined) error.Denied else error.Failed;
}

var appkit_lock: std.atomic.Value(bool) = .init(false);
var appkit_ok: ?bool = null;

/// Calls NSApplicationLoad of AppKit once.
fn appkitLoaded() bool {
    while (appkit_lock.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
    defer appkit_lock.store(false, .release);
    if (appkit_ok) |ok| return ok;
    const lib = dlopen("/System/Library/Frameworks/AppKit.framework/AppKit", 1);
    const f = sym(*const fn () callconv(.c) bool, lib, "NSApplicationLoad");
    appkit_ok = if (f) |load_app| load_app() else false;
    return appkit_ok.?;
}

fn sckCapture(a: std.mem.Allocator, t: Target, timeout_ms: u32) Error!png.Image {
    const o = objc.?;
    const c = cg.?;
    const pool = o.pool_push();
    defer o.pool_pop(pool);
    // DISPATCH_TIME_NOW plus the timeout: one deadline for both calls.
    const deadline = dispatch_time(0, @as(i64, timeout_ms) * 1_000_000);

    // The displays and the windows.
    const call1 = try Call.make(@ptrCast(&onContent));
    msg(*const fn (Id, Sel, *anyopaque) callconv(.c) void)(o.get_class("SCShareableContent"), o.sel("getShareableContentWithCompletionHandler:"), call1.block);
    try call1.wait(deadline);
    defer call1.free();
    if (call1.err) return sckError(call1.err_code);
    const content = call1.result orelse return error.Failed;
    defer o.release(content);

    const count = msg(*const fn (Id, Sel) callconv(.c) usize);
    const at = msg(*const fn (Id, Sel, usize) callconv(.c) Id);
    const id_of = msg(*const fn (Id, Sel) callconv(.c) u32);
    const alloc_init = struct {
        fn make(cls: [*:0]const u8) Id {
            return send(send(objc.?.get_class(cls), "alloc"), "init");
        }
    };

    var filter: Id = null;
    var px_w: usize = 0;
    var px_h: usize = 0;
    switch (t) {
        .display => |id| {
            const list = send(content, "displays");
            var i: usize = 0;
            const n = count(list, o.sel("count"));
            const d = while (i < n) : (i += 1) {
                const d = at(list, o.sel("objectAtIndex:"), i);
                if (id_of(d, o.sel("displayID")) == id) break d;
            } else return error.NoDisplay;
            const none = send(o.get_class("NSArray"), "array");
            filter = msg(*const fn (Id, Sel, Id, Id) callconv(.c) Id)(send(o.get_class("SCContentFilter"), "alloc"), o.sel("initWithDisplay:excludingWindows:"), d, none);
            const s = scaleOf(c, id);
            const b = c.bounds(id);
            px_w = @intFromFloat(@round(b.w * s));
            px_h = @intFromFloat(@round(b.h * s));
        },
        .window => |id| {
            const list = send(content, "windows");
            var i: usize = 0;
            const n = count(list, o.sel("count"));
            const win = while (i < n) : (i += 1) {
                const w = at(list, o.sel("objectAtIndex:"), i);
                if (id_of(w, o.sel("windowID")) == id) break w;
            } else return error.NoWindow;
            // The filter of one window needs the connection of the
            // process to the window server; NSApplicationLoad opens it, and
            // does nothing more in a program that has an NSApplication.
            if (!appkitLoaded()) return error.Unsupported;
            filter = msg(*const fn (Id, Sel, Id) callconv(.c) Id)(send(o.get_class("SCContentFilter"), "alloc"), o.sel("initWithDesktopIndependentWindow:"), win);
            // The frame of the window in points, and the scale of the
            // display under its top left corner. (The contentRect of the
            // filter needs a connection to the window server, which a
            // program with no NSApplication does not have.)
            const r = msg(*const fn (Id, Sel) callconv(.c) CGRect)(win, o.sel("frame"));
            const s = scaleAt(c, r.x, r.y);
            px_w = @intFromFloat(@round(r.w * s));
            px_h = @intFromFloat(@round(r.h * s));
        },
    }
    if (filter == null) return error.Failed;
    defer o.release(filter);
    if (px_w == 0 or px_h == 0) return error.Failed;

    const config = alloc_init.make("SCStreamConfiguration") orelse return error.Failed;
    defer o.release(config);
    const set_size = msg(*const fn (Id, Sel, usize) callconv(.c) void);
    set_size(config, o.sel("setWidth:"), px_w);
    set_size(config, o.sel("setHeight:"), px_h);
    msg(*const fn (Id, Sel, bool) callconv(.c) void)(config, o.sel("setShowsCursor:"), false);

    const call2 = try Call.make(@ptrCast(&onImage));
    msg(*const fn (Id, Sel, Id, Id, *anyopaque) callconv(.c) void)(o.get_class("SCScreenshotManager"), o.sel("captureImageWithFilter:configuration:completionHandler:"), filter, config, call2.block);
    try call2.wait(deadline);
    defer call2.free();
    if (call2.err) return sckError(call2.err_code);
    const img = call2.result orelse return error.Failed;
    defer c.img_release(img);
    return toRgba(a, c, img);
}

test "mac: blit cuts at the edges, and unpremultiply gives straight colors" {
    const a = std.testing.allocator;
    var dst: [3 * 2 * 4]u8 = @splat(0);
    var src = [_]u8{ 1, 1, 1, 255, 2, 2, 2, 255, 3, 3, 3, 255, 4, 4, 4, 255 };
    blit(&dst, 3, 2, .{ .width = 2, .height = 2, .rgba = &src }, 2, 1);
    // Only the pixel at (2, 1) is in the picture: the first pixel of the
    // first row of the source.
    try std.testing.expectEqualSlices(u8, &.{ 1, 1, 1, 255 }, dst[(1 * 3 + 2) * 4 ..][0..4]);
    try std.testing.expectEqual(@as(u8, 0), dst[0]);
    var p = [_]u8{ 50, 25, 0, 128, 10, 20, 30, 255, 9, 9, 9, 0 };
    unpremultiply(&p);
    try std.testing.expectEqualSlices(u8, &.{ 100, 50, 0, 128, 10, 20, 30, 255, 9, 9, 9, 0 }, &p);
    _ = a;
}
