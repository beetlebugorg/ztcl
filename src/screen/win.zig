//! The Windows backend of `ztcl::screen` (ztcl#2378): GDI.
//!
//! The picture of the desktop or of a display is a BitBlt from the DC of
//! the screen into a bitmap of a memory DC, with CAPTUREBLT so that
//! layered windows show; GetDIBits reads it as top-down 32-bit BGRA. The
//! picture of a window is PrintWindow with PW_RENDERFULLCONTENT, which
//! draws a window that others cover. The thread is DPI aware (per monitor,
//! v2) during the call, so each size is in pixels of the device.
//! `displays` comes from EnumDisplayMonitors and GetMonitorInfoW, with the
//! scale from GetDpiForMonitor.
//!
//! Windows.Graphics.Capture, with its picker for `-interactive`, comes
//! later; until then `-interactive` is UNSUPPORTED.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const png = @import("png.zig");

pub const supported = builtin.os.tag == .windows;

pub const Error = error{ OutOfMemory, Failed, NoWindow };

pub const Monitor = struct {
    name: []const u8,
    x: i32,
    y: i32,
    width: u32,
    height: u32,
    scale: f64,
    primary: bool,
};

const HDC = *opaque {};
const HBITMAP = *opaque {};
const HGDIOBJ = *anyopaque;
const HWND = *opaque {};
const HMONITOR = *opaque {};
pub const RECT = extern struct { left: i32, top: i32, right: i32, bottom: i32 };
const MONITORINFOEXW = extern struct {
    cbSize: u32,
    rcMonitor: RECT,
    rcWork: RECT,
    dwFlags: u32,
    szDevice: [32]u16,
};
const BITMAPINFOHEADER = extern struct {
    biSize: u32,
    biWidth: i32,
    biHeight: i32,
    biPlanes: u16,
    biBitCount: u16,
    biCompression: u32,
    biSizeImage: u32 = 0,
    biXPelsPerMeter: i32 = 0,
    biYPelsPerMeter: i32 = 0,
    biClrUsed: u32 = 0,
    biClrImportant: u32 = 0,
};

const w32 = if (supported) struct {
    var GetDC: *const fn (hwnd: ?HWND) callconv(.winapi) ?HDC = undefined;
    var ReleaseDC: *const fn (hwnd: ?HWND, hdc: HDC) callconv(.winapi) i32 = undefined;
    var GetSystemMetrics: *const fn (index: i32) callconv(.winapi) i32 = undefined;
    var EnumDisplayMonitors: *const fn (hdc: ?HDC, clip: ?*const RECT, proc: *const fn (HMONITOR, ?HDC, ?*RECT, isize) callconv(.winapi) i32, data: isize) callconv(.winapi) i32 = undefined;
    var GetMonitorInfoW: *const fn (m: HMONITOR, info: *MONITORINFOEXW) callconv(.winapi) i32 = undefined;
    var IsWindow: *const fn (hwnd: HWND) callconv(.winapi) i32 = undefined;
    var IsWindowVisible: *const fn (hwnd: HWND) callconv(.winapi) i32 = undefined;
    var GetWindowRect: *const fn (hwnd: HWND, r: *RECT) callconv(.winapi) i32 = undefined;
    var PrintWindow: *const fn (hwnd: HWND, hdc: HDC, flags: u32) callconv(.winapi) i32 = undefined;
    var SetThreadDpiAwarenessContext: *const fn (ctx: isize) callconv(.winapi) isize = undefined;
    var CreateCompatibleDC: *const fn (hdc: ?HDC) callconv(.winapi) ?HDC = undefined;
    var CreateCompatibleBitmap: *const fn (hdc: HDC, w: i32, h: i32) callconv(.winapi) ?HBITMAP = undefined;
    var SelectObject: *const fn (hdc: HDC, obj: HGDIOBJ) callconv(.winapi) ?HGDIOBJ = undefined;
    var BitBlt: *const fn (dst: HDC, x: i32, y: i32, w: i32, h: i32, src: HDC, sx: i32, sy: i32, rop: u32) callconv(.winapi) i32 = undefined;
    var GetDIBits: *const fn (hdc: HDC, bmp: HBITMAP, start: u32, lines: u32, bits: ?*anyopaque, info: *BITMAPINFOHEADER, usage: u32) callconv(.winapi) i32 = undefined;
    var DeleteObject: *const fn (obj: HGDIOBJ) callconv(.winapi) i32 = undefined;
    var DeleteDC: *const fn (hdc: HDC) callconv(.winapi) i32 = undefined;
    var GetDpiForMonitor: *const fn (m: HMONITOR, kind: u32, x: *u32, y: *u32) callconv(.winapi) i32 = undefined;

    extern "kernel32" fn LoadLibraryExW(name: [*:0]const u16, file: ?*anyopaque, flags: u32) callconv(.winapi) ?*anyopaque;
    extern "kernel32" fn GetProcAddress(lib: *anyopaque, name: [*:0]const u8) callconv(.winapi) ?*const anyopaque;

    /// Each DLL with the names of its functions.
    const libs = .{
        .{ "user32.dll", .{ "GetDC", "ReleaseDC", "GetSystemMetrics", "EnumDisplayMonitors", "GetMonitorInfoW", "IsWindow", "IsWindowVisible", "GetWindowRect", "PrintWindow", "SetThreadDpiAwarenessContext" } },
        .{ "gdi32.dll", .{ "CreateCompatibleDC", "CreateCompatibleBitmap", "SelectObject", "BitBlt", "GetDIBits", "DeleteObject", "DeleteDC" } },
        .{ "shcore.dll", .{"GetDpiForMonitor"} },
    };

    /// 0 before the load, 1 while one thread loads, 2 loaded, 3 failed.
    var state = std.atomic.Value(u8).init(0);

    /// Loads the DLLs and their functions, once. False when one is
    /// missing.
    fn load() bool {
        while (true) {
            switch (state.load(.acquire)) {
                2 => return true,
                3 => return false,
                1 => std.atomic.spinLoopHint(),
                else => if (state.cmpxchgWeak(0, 1, .acquire, .monotonic) == null) {
                    const ok = loadAll();
                    state.store(if (ok) 2 else 3, .release);
                    return ok;
                },
            }
        }
    }

    fn loadAll() bool {
        inline for (libs) |l| {
            // LOAD_LIBRARY_SEARCH_SYSTEM32
            const lib = LoadLibraryExW(std.unicode.utf8ToUtf16LeStringLiteral(l[0]), null, 0x800) orelse return false;
            inline for (l[1]) |n| @field(@This(), n) = @ptrCast(@alignCast(GetProcAddress(lib, n) orelse return false));
        }
        return true;
    }
} else struct {};

const SM_XVIRTUALSCREEN = 76;
const SM_YVIRTUALSCREEN = 77;
const SM_CXVIRTUALSCREEN = 78;
const SM_CYVIRTUALSCREEN = 79;
const SRCCOPY_CAPTUREBLT: u32 = 0x00CC0020 | 0x40000000;
const PW_RENDERFULLCONTENT: u32 = 2;
/// DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2.
const per_monitor_v2: isize = -4;

/// Loads user32.dll, gdi32.dll, and shcore.dll at the first use, from the
/// folder of the system. A DLL in the import table of the program loads at
/// its start (ci/windows-imports.txt), and a program with no
/// `ztcl::screen` needs none of these three.
pub fn load() Error!void {
    if (!w32.load()) return error.Failed;
}

/// The rectangle of the whole desktop. Call `load` first.
pub fn desktop() RECT {
    const x = w32.GetSystemMetrics(SM_XVIRTUALSCREEN);
    const y = w32.GetSystemMetrics(SM_YVIRTUALSCREEN);
    return .{ .left = x, .top = y, .right = x + w32.GetSystemMetrics(SM_CXVIRTUALSCREEN), .bottom = y + w32.GetSystemMetrics(SM_CYVIRTUALSCREEN) };
}

/// The picture of the part `x y w h` of the desktop, in pixels of the
/// desktop, or of the window `hwnd` when it is not null.
pub fn capture(a: std.mem.Allocator, hwnd_id: ?usize, x0: i32, y0: i32, w0: u32, h0: u32) Error!png.Image {
    const old = w32.SetThreadDpiAwarenessContext(per_monitor_v2);
    defer if (old != 0) {
        _ = w32.SetThreadDpiAwarenessContext(old);
    };
    var x = x0;
    var y = y0;
    var w = w0;
    var h = h0;
    var hwnd: ?HWND = null;
    if (hwnd_id) |id| {
        if (id == 0) return error.NoWindow;
        const hw: HWND = @ptrFromInt(id);
        if (w32.IsWindow(hw) == 0 or w32.IsWindowVisible(hw) == 0) return error.NoWindow;
        var r: RECT = undefined;
        if (w32.GetWindowRect(hw, &r) == 0) return error.NoWindow;
        x = r.left;
        y = r.top;
        w = @intCast(@max(r.right - r.left, 0));
        h = @intCast(@max(r.bottom - r.top, 0));
        hwnd = hw;
    }
    if (w == 0 or h == 0) return error.Failed;
    const screen = w32.GetDC(null) orelse return error.Failed;
    defer _ = w32.ReleaseDC(null, screen);
    const mem = w32.CreateCompatibleDC(screen) orelse return error.Failed;
    defer _ = w32.DeleteDC(mem);
    const bmp = w32.CreateCompatibleBitmap(screen, @intCast(w), @intCast(h)) orelse return error.Failed;
    defer _ = w32.DeleteObject(bmp);
    const prev = w32.SelectObject(mem, bmp);
    const ok = if (hwnd) |hw|
        w32.PrintWindow(hw, mem, PW_RENDERFULLCONTENT) != 0
    else
        w32.BitBlt(mem, 0, 0, @intCast(w), @intCast(h), screen, x, y, SRCCOPY_CAPTUREBLT) != 0;
    if (prev) |p| _ = w32.SelectObject(mem, p);
    if (!ok) return error.Failed;
    var info: BITMAPINFOHEADER = .{ .biSize = @sizeOf(BITMAPINFOHEADER), .biWidth = @intCast(w), .biHeight = -@as(i32, @intCast(h)), .biPlanes = 1, .biBitCount = 32, .biCompression = 0 };
    const px = try a.alloc(u8, @as(usize, w) * h * 4);
    errdefer a.free(px);
    if (w32.GetDIBits(mem, bmp, 0, h, px.ptr, &info, 0) == 0) return error.Failed;
    bgraToRgba(px);
    return .{ .width = w, .height = h, .rgba = px };
}

/// Turns the BGRX pixels of GDI into RGBA in place.
pub fn bgraToRgba(px: []u8) void {
    var i: usize = 0;
    while (i + 4 <= px.len) : (i += 4) {
        const b = px[i];
        px[i] = px[i + 2];
        px[i + 2] = b;
        px[i + 3] = 255;
    }
}

const Collect = struct { a: std.mem.Allocator, list: std.ArrayList(Monitor), failed: bool = false };

fn onMonitor(m: HMONITOR, _: ?HDC, _: ?*RECT, data: isize) callconv(.winapi) i32 {
    const c: *Collect = @ptrFromInt(@as(usize, @bitCast(data)));
    var info: MONITORINFOEXW = undefined;
    info.cbSize = @sizeOf(MONITORINFOEXW);
    if (w32.GetMonitorInfoW(m, &info) == 0) return 1;
    var dx: u32 = 96;
    var dy: u32 = 96;
    if (w32.GetDpiForMonitor(m, 0, &dx, &dy) != 0) dx = 96;
    const name16 = std.mem.sliceTo(&info.szDevice, 0);
    const name = std.unicode.utf16LeToUtf8Alloc(c.a, name16) catch {
        c.failed = true;
        return 0;
    };
    const r = info.rcMonitor;
    c.list.append(c.a, .{
        .name = name,
        .x = r.left,
        .y = r.top,
        .width = @intCast(@max(r.right - r.left, 0)),
        .height = @intCast(@max(r.bottom - r.top, 0)),
        .scale = @as(f64, @floatFromInt(dx)) / 96.0,
        .primary = info.dwFlags & 1 != 0,
    }) catch {
        c.failed = true;
        return 0;
    };
    return 1;
}

/// The displays of the desktop, in pixels of the device.
pub fn monitors(a: std.mem.Allocator) Error![]Monitor {
    const old = w32.SetThreadDpiAwarenessContext(per_monitor_v2);
    defer if (old != 0) {
        _ = w32.SetThreadDpiAwarenessContext(old);
    };
    var c: Collect = .{ .a = a, .list = .empty };
    if (w32.EnumDisplayMonitors(null, null, onMonitor, @bitCast(@intFromPtr(&c))) == 0 and c.list.items.len == 0) return error.Failed;
    if (c.failed) return error.OutOfMemory;
    return c.list.toOwnedSlice(a);
}

test "win: the pixels of GDI become RGBA" {
    var px = [_]u8{ 1, 2, 3, 0, 9, 8, 7, 0 };
    bgraToRgba(&px);
    try std.testing.expectEqualSlices(u8, &.{ 3, 2, 1, 255, 7, 8, 9, 255 }, &px);
}
