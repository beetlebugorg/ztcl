//! The optional `ztcl::appdata` command: the data folder of an app for
//! the user (capability `file`), with no read of the `env` capability.
//!
//! In host mode the folder follows the system: `$XDG_DATA_HOME/NAME`, or
//! `~/.local/share/NAME`, on Linux, `~/Library/Application Support/NAME`
//! on macOS, and `%APPDATA%\NAME`, or `~/AppData/Roaming/NAME`, on
//! Windows. The command reads the environment of the process itself, so
//! a script needs no `env` capability and the array `env` stays absent.
//! In a root folder the folder is `/.local/share/NAME` on each system,
//! as `file home` is `/` there. The command gives the path and makes no
//! folder.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const interp = @import("interp/interp.zig");
const value = @import("value.zig");
const Value = value.Value;
const Interp = interp.Interp;
const Cmd = interp.Cmd;
const Error = interp.Error;

const on_win = builtin.os.tag == .windows;
const on_mac = builtin.os.tag == .macos;

/// The environment of host mode in the tests: `NAME=VALUE` strings, or
/// null for the environment of the process.
pub var test_env: ?[]const [:0]const u8 = null;

pub fn register(it: *Interp) std.mem.Allocator.Error!void {
    try it.register("ztcl::appdata", cmdAppData);
}

/// True when `name` is one path element: not empty, no slash of either
/// system, and not `.` or `..`.
fn validName(name: []const u8) bool {
    if (name.len == 0) return false;
    if (std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) return false;
    return std.mem.indexOfAny(u8, name, "/\\") == null;
}

/// `ztcl::appdata NAME`: the data folder of the app `NAME` for the user.
/// In a root folder it is `/.local/share/NAME` on each system. In host
/// mode the system gives it: `$XDG_DATA_HOME/NAME`, else
/// `~/.local/share/NAME`, on Linux, `~/Library/Application Support/NAME`
/// on macOS, and `%APPDATA%\NAME`, else `~/AppData/Roaming/NAME`, on
/// Windows. The command makes no folder.
fn cmdAppData(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2) return it.wrongArgs("ztcl::appdata name");
    const name = try it.str(argv[1]);
    if (!validName(name)) return it.failCode("TCL VALUE PATH NAME", "bad name \"{s}\": must be one path element", .{name});
    if (!it.fs.host) return .{ .str = try std.fmt.allocPrint(it.alloc(), "/.local/share/{s}", .{name}) };
    const base = if (comptime on_win) try windowsBase(it) else if (comptime on_mac) try macBase(it) else try linuxBase(it);
    return .{ .str = try join(it.alloc(), base, name, if (comptime on_win) '\\' else '/') };
}

/// The data folder above the app folder on Linux.
fn linuxBase(it: *Interp) Error![]const u8 {
    if (try envValue(it, "XDG_DATA_HOME")) |dir| if (dir.len > 0) return dir;
    const home = try homeDir(it);
    return std.fmt.allocPrint(it.alloc(), "{s}/.local/share", .{std.mem.trimEnd(u8, home, "/")});
}

/// The data folder above the app folder on macOS.
fn macBase(it: *Interp) Error![]const u8 {
    const home = try homeDir(it);
    return std.fmt.allocPrint(it.alloc(), "{s}/Library/Application Support", .{std.mem.trimEnd(u8, home, "/")});
}

/// The data folder above the app folder on Windows.
fn windowsBase(it: *Interp) Error![]const u8 {
    if (try envValue(it, "APPDATA")) |dir| if (dir.len > 0) return dir;
    const home = try homeDir(it);
    return std.fmt.allocPrint(it.alloc(), "{s}\\AppData\\Roaming", .{std.mem.trimEnd(u8, home, "\\/")});
}

/// `HOME` of the process, or the error of `file home` when it has none.
fn homeDir(it: *Interp) Error![]const u8 {
    if (try envValue(it, "HOME")) |home| if (home.len > 0) return home;
    return it.failCode("TCL VALUE PATH HOMELESS", "couldn't find HOME environment variable to expand path", .{});
}

/// `base` and `name` with `sep` between them, with no double separator
/// at the join. A base of only separators gives one leading separator.
fn join(a: std.mem.Allocator, base: []const u8, name: []const u8, sep: u8) Error![]const u8 {
    const cut = if (sep == '\\') "\\/" else "/";
    const head = std.mem.trimEnd(u8, base, cut);
    if (head.len == 0) return std.fmt.allocPrint(a, "{c}{s}", .{ sep, name });
    return std.fmt.allocPrint(a, "{s}{c}{s}", .{ head, sep, name });
}

/// The value of the environment variable `name` of the process, in the
/// memory of the interpreter, or null. The tests put `test_env` first.
fn envValue(it: *Interp, name: []const u8) Error!?[]const u8 {
    if (comptime builtin.is_test) {
        if (test_env) |env| return envIn(it, env, name);
    }
    if (comptime on_win) return windowsEnv(it, name);
    if (comptime on_mac) return cEnv(it, name);
    if (comptime builtin.os.tag == .linux) return linuxEnv(it, name);
    return null;
}

/// The value of `name` in a `NAME=VALUE` list.
fn envIn(it: *Interp, env: []const [:0]const u8, name: []const u8) Error!?[]const u8 {
    for (env) |entry| {
        if (entry.len <= name.len or entry[name.len] != '=') continue;
        if (std.mem.eql(u8, entry[0..name.len], name)) return try it.alloc().dupe(u8, entry[name.len + 1 ..]);
    }
    return null;
}

/// The environment through the C library, on a system that has it.
fn cEnv(it: *Interp, name: []const u8) Error!?[]const u8 {
    const key = try std.fmt.allocPrintSentinel(it.alloc(), "{s}", .{name}, 0);
    const val = std.c.getenv(key) orelse return null;
    return try it.alloc().dupe(u8, std.mem.span(val));
}

/// The environment of Linux. With no C library, `/proc/self/environ`
/// holds the `NAME=VALUE` strings of the process, with a NUL after each.
fn linuxEnv(it: *Interp, name: []const u8) Error!?[]const u8 {
    if (comptime builtin.link_libc) return cEnv(it, name);
    const fd = @import("linux_calls.zig").open("/proc/self/environ", .{ .ACCMODE = .RDONLY }, 0);
    if (std.os.linux.errno(fd) != .SUCCESS) return null;
    defer _ = std.os.linux.close(@intCast(fd));
    var text: std.ArrayList(u8) = .empty;
    var buf: [4096]u8 = undefined;
    while (true) {
        const n = std.os.linux.read(@intCast(fd), &buf, buf.len);
        switch (std.os.linux.errno(n)) {
            .SUCCESS => {
                if (n == 0) break;
                try text.appendSlice(it.alloc(), buf[0..n]);
            },
            .INTR => continue,
            else => return null,
        }
    }
    var entries = std.mem.splitScalar(u8, text.items, 0);
    while (entries.next()) |entry| {
        if (entry.len <= name.len or entry[name.len] != '=') continue;
        if (std.mem.eql(u8, entry[0..name.len], name)) return try it.alloc().dupe(u8, entry[name.len + 1 ..]);
    }
    return null;
}

/// The environment of Windows, in UTF-8, through `GetEnvironmentVariableW`.
fn windowsEnv(it: *Interp, name: []const u8) Error!?[]const u8 {
    const key = std.unicode.utf8ToUtf16LeAllocZ(it.alloc(), name) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidUtf8 => return null,
    };
    const buf = try it.alloc().alloc(u16, 32768);
    const n = GetEnvironmentVariableW(key, buf.ptr, @intCast(buf.len));
    if (n == 0 or n >= buf.len) return null;
    return std.unicode.utf16LeToUtf8Alloc(it.alloc(), buf[0..n]) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return null,
    };
}

extern "kernel32" fn GetEnvironmentVariableW(name: [*:0]const u16, buf: [*]u16, size: u32) callconv(.winapi) u32;
