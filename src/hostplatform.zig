//! The array `tcl_platform` of the host, as tclsh gives it: the `ztcl` program
//! (`src/cli/main.zig`) and libztcl (`src/cext/app.zig`) set it for an
//! interp of a tclsh. Each other interpreter has the fixed values of
//! `startVars`.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const Interp = @import("interp/interp.zig").Interp;

/// The name of the user that runs ztcl: on Linux the name of the user
/// ID in /etc/passwd, else `fallback`.
pub fn userName(it: *Interp, fallback: []const u8) ![]const u8 {
    if (comptime builtin.os.tag != .linux) return fallback;
    return (try @import("sysinfo_linux.zig").userName(it.alloc(), std.os.linux.getuid())) orelse fallback;
}

/// Sets the platform, the system, the machine, the path separator, and
/// the version of the system of the host, and the user. On Linux the
/// user is the name of the user ID in /etc/passwd, as in tclsh, which
/// does not read $USER; `user` is the name when the file has none.
pub fn set(it: *Interp, user: []const u8) !void {
    const name = try userName(it, user);
    const tag = builtin.os.tag;
    const arch = builtin.cpu.arch;
    try it.setVar("::tcl_platform(platform)", .{ .str = if (tag == .windows) "windows" else "unix" });
    try it.setVar("::tcl_platform(os)", .{ .str = switch (tag) {
        .linux => "Linux",
        .macos => "Darwin",
        .windows => "Windows NT",
        .freebsd => "FreeBSD",
        .openbsd => "OpenBSD",
        .netbsd => "NetBSD",
        else => @tagName(tag),
    } });
    try it.setVar("::tcl_platform(machine)", .{ .str = switch (arch) {
        .x86_64 => if (tag == .windows) "amd64" else "x86_64",
        .aarch64 => if (tag == .linux) "aarch64" else "arm64",
        else => @tagName(arch),
    } });
    try it.setVar("::tcl_platform(user)", .{ .str = name });
    // A tclsh gives the engine Tcl.
    try it.setVar("::tcl_platform(engine)", .{ .str = "Tcl" });
    try it.setVar("::tcl_platform(pathSeparator)", .{ .str = if (tag == .windows) ";" else ":" });
    if (comptime tag != .windows and tag != .wasi) {
        const u = std.posix.uname();
        try it.setVar("::tcl_platform(osVersion)", .{ .str = try it.alloc().dupe(u8, std.mem.sliceTo(&u.release, 0)) });
    }
}
