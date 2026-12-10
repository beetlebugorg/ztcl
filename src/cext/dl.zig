//! The loader of shared libraries of the C package code: dlopen of
//! POSIX, and LoadLibraryW of Windows (ztcl#1368). `err` gives the text
//! of the last failure of this thread: dlerror, or the message of the
//! system for the error code of Windows.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");

const windows = builtin.os.tag == .windows;

const DWORD = u32;
extern "kernel32" fn LoadLibraryW(name: [*:0]const u16) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn GetProcAddress(h: *anyopaque, name: [*:0]const u8) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn FreeLibrary(h: *anyopaque) callconv(.winapi) i32;
extern "kernel32" fn GetLastError() callconv(.winapi) DWORD;
extern "kernel32" fn FormatMessageA(flags: DWORD, source: ?*const anyopaque, id: DWORD, lang: DWORD, buf: [*]u8, size: DWORD, args: ?*anyopaque) callconv(.winapi) DWORD;

/// The error code of the last failure of this thread on Windows.
threadlocal var last: DWORD = 0;
threadlocal var text: [512]u8 = undefined;

/// The mode of dlopen for `load`, as Tcl gives it: RTLD_NOW, with
/// RTLD_GLOBAL for `-global`. On macOS Tcl also gives RTLD_LOCAL with no
/// `-global`, so dlerror names the same mode (0x6). Windows has no mode.
fn mode(global: bool) std.c.RTLD {
    if (comptime builtin.os.tag.isDarwin()) return .{ .NOW = true, .GLOBAL = global, .LOCAL = !global };
    return .{ .NOW = true, .GLOBAL = global };
}

/// Opens the library at `path` (UTF-8), or gives null.
pub fn open(path: [*:0]const u8, global: bool) ?*anyopaque {
    if (comptime !windows) return std.c.dlopen(path, mode(global));
    const a = std.heap.c_allocator;
    const w = std.unicode.utf8ToUtf16LeAllocZ(a, std.mem.span(path)) catch {
        last = 8; // ERROR_NOT_ENOUGH_MEMORY
        return null;
    };
    defer a.free(w);
    // LoadLibraryW needs the separator "\".
    for (w) |*ch| if (ch.* == '/') {
        ch.* = '\\';
    };
    return LoadLibraryW(w.ptr) orelse {
        last = GetLastError();
        return null;
    };
}

pub fn sym(h: *anyopaque, name: [*:0]const u8) ?*anyopaque {
    if (comptime !windows) return std.c.dlsym(h, name);
    return GetProcAddress(h, name) orelse {
        last = GetLastError();
        return null;
    };
}

pub fn close(h: *anyopaque) void {
    if (comptime windows) {
        _ = FreeLibrary(h);
    } else _ = std.c.dlclose(h);
}

/// The text of the last failure of this thread.
pub fn err() []const u8 {
    if (comptime !windows) return if (std.c.dlerror()) |e| std.mem.span(e) else "unknown error";
    const from_system: DWORD = 0x1000;
    const no_inserts: DWORD = 0x200;
    const n = FormatMessageA(from_system | no_inserts, null, last, 0, &text, text.len, null);
    if (n == 0) return std.fmt.bufPrint(&text, "error {d}", .{last}) catch "unknown error";
    // The message of the system ends with a period and CR LF.
    return std.mem.trimEnd(u8, text[0..n], " .\r\n");
}

test "dl: a library that is not there gives null and a text" {
    try std.testing.expect(open("ztcl-no-such-library-1368.dll", false) == null);
    try std.testing.expect(err().len > 0);
}

test "dl: the C library of the system has a symbol" {
    if (comptime !windows) return error.SkipZigTest;
    const h = open("kernel32.dll", false) orelse return error.TestUnexpectedResult;
    defer close(h);
    try std.testing.expect(sym(h, "GetTickCount") != null);
    try std.testing.expect(sym(h, "NoSuchFunction1368") == null);
    try std.testing.expect(err().len > 0);
}
