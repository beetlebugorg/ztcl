//! The startup slots of an application for the native path:
//! `Tcl_Init`, `Tcl_StaticPackage`, and `Tcl_FindExecutable`. The
//! package slots are in `host.zig`, and `Tcl_GetVersion` is in
//! `obj.zig`.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const cext = @import("cext.zig");
const Shadow = cext.Shadow;

pub const slots = struct {
    /// ztcl has its own startup, so `Tcl_Init` has no script to run.
    pub fn Tcl_Init(_: *Shadow) callconv(.c) c_int {
        return cext.TCL_OK;
    }

    pub fn Tcl_SourceRCFile(_: *Shadow) callconv(.c) void {}

    /// Adds a package that is linked into the program. `load {} Name`
    /// then calls its init function. A null interp only records it.
    pub fn Tcl_StaticPackage(sh: ?*Shadow, name: [*:0]const u8, init: ?cext.InitFn, safe_init: ?cext.InitFn) callconv(.c) void {
        _ = safe_init;
        const prefix = cext.gpa.dupe(u8, std.mem.span(name)) catch return;
        for (prefix, 0..) |*c, j| c.* = if (j == 0) std.ascii.toUpper(c.*) else std.ascii.toLower(c.*);
        cext.lockPkgs();
        cext.pkgs.append(cext.gpa, .{ .path = "", .prefix = prefix, .handle = null, .init = init }) catch {};
        cext.pkgs_lock.unlock();
        // A package of an interp is in that interp already.
        if (sh) |s| s.state.loaded.put(cext.gpa, cext.gpa.dupe(u8, prefix) catch return, {}) catch {};
    }

    /// Keeps the absolute path of the program, as Tcl does: a name with a
    /// `/` is taken from the current folder, and a name with none is
    /// looked up in `PATH`. A name that is not found leaves no name.
    pub fn Tcl_FindExecutable(argv0: ?[*:0]const u8) callconv(.c) void {
        const a = std.mem.span(argv0 orelse {
            exe_name = null;
            return;
        });
        var buf: [4096]u8 = undefined;
        // A name that is not found gives no name, as in Tcl.
        exe_name = if (findExe(a, &buf)) |p| cext.keep(p) catch null else null;
    }

    pub fn Tcl_GetNameOfExecutable() callconv(.c) ?[*:0]const u8 {
        return exe_name;
    }
};

pub var exe_name: ?[*:0]const u8 = null;

extern "kernel32" fn GetModuleFileNameW(module: ?*anyopaque, buf: [*]u16, size: u32) callconv(.winapi) u32;

/// The path of the program of this process on Windows, as Tcl gives it
/// there whatever argv0 is, with "/" (ztcl#1439).
fn exeOfProcess(buf: *[4096]u8) ?[]const u8 {
    var w: [1024]u16 = undefined;
    const n = GetModuleFileNameW(null, &w, w.len);
    if (n == 0 or n >= w.len) return null;
    const len = std.unicode.utf16LeToUtf8(buf[0 .. buf.len - 1], w[0..n]) catch return null;
    std.mem.replaceScalar(u8, buf[0..len], '\\', '/');
    buf[len] = 0;
    return buf[0..len];
}

fn findExe(a: []const u8, buf: *[4096]u8) ?[]const u8 {
    return if (comptime @import("builtin").os.tag == .windows) exeOfProcess(buf) else findExePosix(a, buf);
}

/// Whether `p` is not a folder: a folder opens with O_DIRECTORY.
fn isFile(p: [:0]const u8) bool {
    const fd = std.c.open(p.ptr, .{ .DIRECTORY = true });
    if (fd < 0) return true;
    _ = std.c.close(fd);
    return false;
}

fn findExePosix(a: []const u8, buf: *[4096]u8) ?[]const u8 {
    if (a.len == 0) return null;
    if (std.mem.indexOfScalar(u8, a, '/') != null) {
        var z: [4096]u8 = undefined;
        if (a.len >= z.len) return null;
        @memcpy(z[0..a.len], a);
        z[a.len] = 0;
        const r = std.c.realpath(@ptrCast(&z), buf) orelse return null;
        return std.mem.span(@as([*:0]u8, @ptrCast(r)));
    }
    // An empty element is the current folder, as in Tcl. Only a file
    // that can run counts, not a folder.
    var dirs = std.mem.splitScalar(u8, std.mem.span(std.c.getenv("PATH") orelse return null), ':');
    while (dirs.next()) |d| {
        var z: [4096]u8 = undefined;
        const p = std.fmt.bufPrintSentinel(&z, "{s}/{s}", .{ if (d.len == 0) "." else d, a }, 0) catch continue;
        if (std.c.access(p.ptr, 1) == 0 and isFile(p)) {
            const r = std.c.realpath(p.ptr, buf) orelse continue;
            return std.mem.span(@as([*:0]u8, @ptrCast(r)));
        }
    }
    return null;
}
