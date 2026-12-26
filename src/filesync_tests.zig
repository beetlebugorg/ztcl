//! Tests of `ztcl::file sync` (`filesync.zig`) in a root folder below
//! `.zig-cache`, on each platform with `file`.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const tcl = @import("ztcl.zig");
const cap = tcl.interp.Capability;

const ev = @import("testkit.zig").eval;

/// Runs `script` in an interpreter with the files of the host, and
/// copies its result to `buf`.
fn host(script: []const u8, buf: []u8) ![]const u8 {
    var h: tcl.Interp = undefined;
    try h.init(std.testing.allocator);
    defer h.deinit();
    try tcl.fsroot.setHost(&h);
    try h.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    const r = try ev(&h, script);
    @memcpy(buf[0..r.len], r);
    return buf[0..r.len];
}

fn pid() u32 {
    if (comptime builtin.os.tag == .windows) return GetCurrentProcessId();
    return @intCast(tcl.sys.os.getpid());
}
extern "kernel32" fn GetCurrentProcessId() callconv(.winapi) u32;

/// Makes the empty folder `.zig-cache/<name>-<pid>` and gives its full
/// path.
fn fresh(name: []const u8, buf: []u8) ![]const u8 {
    var script: [160]u8 = undefined;
    return host(try std.fmt.bufPrint(&script, "set d [file normalize .zig-cache/{s}-{d}]; file delete -force $d; file mkdir $d; set d", .{ name, pid() }), buf);
}

fn remove(dir: []const u8) void {
    var script: [400]u8 = undefined;
    var out: [8]u8 = undefined;
    _ = host(std.fmt.bufPrint(&script, "file delete -force {{{s}}}", .{dir}) catch return, &out) catch {};
}

/// An interpreter with the root folder `.zig-cache/ztcl-file-sync-<pid>`.
fn jail(it: *tcl.Interp, buf: []u8) ![]const u8 {
    const root = try fresh("ztcl-file-sync", buf);
    try it.init(std.testing.allocator);
    try tcl.fsroot.setRoot(it, root);
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    return root;
}

test "ztcl::file is absent without file" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try std.testing.expect(it.findCommand("ztcl::file") == null);
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.event));
    try std.testing.expect(it.findCommand("ztcl::file") == null);
    if (comptime tcl.fsroot.supported) {
        try it.allow(@backingInt(cap.file));
        try std.testing.expect(it.findCommand("ztcl::file") != null);
    }
}

test "ztcl::file sync flushes and syncs a file" {
    var it: tcl.Interp = undefined;
    var buf: [400]u8 = undefined;
    const root = try jail(&it, &buf);
    defer {
        _ = it.eval("file delete -force /a.txt") catch {};
        it.deinit();
        remove(root);
    }
    try std.testing.expectEqualStrings("", try ev(&it, "set f [open /a.txt w]; puts -nonewline $f hello; ztcl::file sync $f"));
    // The data is in the file before the channel closes.
    try std.testing.expectEqualStrings("hello", try ev(&it, "set g [open /a.txt r]; set d [read $g]; close $g; set d"));
    _ = try ev(&it, "close $f");
    // A channel that reads a file has no buffer to flush. POSIX syncs
    // it, and Windows has no write access for `FlushFileBuffers`.
    if (comptime builtin.os.tag != .windows) {
        try std.testing.expectEqualStrings("", try ev(&it, "set g [open /a.txt r]; ztcl::file sync $g; close $g"));
    }
}

test "ztcl::file sync -dir syncs a folder" {
    var it: tcl.Interp = undefined;
    var buf: [400]u8 = undefined;
    const root = try jail(&it, &buf);
    defer {
        _ = it.eval("file delete -force /d") catch {};
        it.deinit();
        remove(root);
    }
    try std.testing.expectEqualStrings("", try ev(&it, "file mkdir /d; set f [open /d/a.txt w]; puts $f x; close $f; file rename /d/a.txt /d/b.txt; ztcl::file sync -dir /d"));
    if (comptime builtin.os.tag != .windows) {
        try std.testing.expectEqualStrings("{could not sync folder: no such file or directory} {POSIX ENOENT {no such file or directory}}", try ev(&it, "catch {ztcl::file sync -dir /missing} m o; list $m [dict get $o -errorcode]"));
        try std.testing.expectEqualStrings("{could not sync folder: not a directory} {POSIX ENOTDIR {not a directory}}", try ev(&it, "catch {ztcl::file sync -dir /d/b.txt} m o; list $m [dict get $o -errorcode]"));
    } else {
        // Windows syncs no folder, and gives no error.
        try std.testing.expectEqualStrings("", try ev(&it, "ztcl::file sync -dir /missing"));
    }
    try std.testing.expectEqualStrings("{couldn't access \"/../..\": permission denied} {POSIX EACCES {permission denied}}", try ev(&it, "catch {ztcl::file sync -dir /../..} m o; list $m [dict get $o -errorcode]"));
}

test "ztcl::file sync errors" {
    var it: tcl.Interp = undefined;
    var buf: [400]u8 = undefined;
    const root = try jail(&it, &buf);
    defer {
        it.deinit();
        remove(root);
    }
    try std.testing.expectEqualStrings("{can not find channel named \"nosuch\"} {TCL LOOKUP CHANNEL nosuch}", try ev(&it, "catch {ztcl::file sync nosuch} m o; list $m [dict get $o -errorcode]"));
    _ = try ev(&it, "lassign [chan pipe] ::r ::w");
    try std.testing.expectEqualStrings("1 {ZTCL FILE SYNC CHANNEL}", try ev(&it, "catch {ztcl::file sync $::r} m o; list [string match {channel \"file*\" is not a file} $m] [dict get $o -errorcode]"));
    _ = try ev(&it, "close $::r; close $::w");
    try std.testing.expectEqualStrings("{unknown subcommand \"bogus\": must be sync} {TCL LOOKUP SUBCOMMAND bogus}", try ev(&it, "catch {ztcl::file bogus} m o; list $m [dict get $o -errorcode]"));
    try std.testing.expectEqualStrings("{wrong # args: should be \"ztcl::file sync ?-dir? channel\"} {TCL WRONGARGS}", try ev(&it, "catch {ztcl::file} m o; list $m [dict get $o -errorcode]"));
    try std.testing.expectEqualStrings("{wrong # args: should be \"ztcl::file sync ?-dir? channel\"} {TCL WRONGARGS}", try ev(&it, "catch {ztcl::file sync} m o; list $m [dict get $o -errorcode]"));
    try std.testing.expectEqualStrings("{wrong # args: should be \"ztcl::file sync -dir path\"} {TCL WRONGARGS}", try ev(&it, "catch {ztcl::file sync -dir} m o; list $m [dict get $o -errorcode]"));
}

test "file sync is the same command, and only the whole word" {
    var it: tcl.Interp = undefined;
    var buf: [400]u8 = undefined;
    const root = try jail(&it, &buf);
    defer {
        _ = it.eval("file delete -force /s.txt") catch {};
        it.deinit();
        remove(root);
    }
    try std.testing.expectEqualStrings("", try ev(&it, "set f [open /s.txt w]; puts -nonewline $f hi; file sync $f"));
    try std.testing.expectEqualStrings("", try ev(&it, "file sync -dir /"));
    _ = try ev(&it, "close $f");
    try std.testing.expectEqualStrings("wrong # args: should be \"file sync ?-dir? channel\"", try ev(&it, "catch {file sync} m; set m"));
    // A prefix is no abbreviation, and the list of the error has no `sync`.
    try std.testing.expectEqualStrings("1", try ev(&it, "catch {file syn x}"));
    try std.testing.expectEqualStrings("-1", try ev(&it, "catch {file bogus} m; string first sync $m"));
}

test "a sync that a drive does not have is no fault of the drive (#2672)" {
    if (comptime builtin.os.tag == .windows or !@hasField(tcl.sys.Errno, "OPNOTSUPP")) return error.SkipZigTest;
    // Linux has one number for ENOTSUP and EOPNOTSUPP, and Tcl names it
    // ENOTSUP. macOS has two.
    const op = if (@hasField(tcl.sys.Errno, "NOTSUP")) "EOPNOTSUPP" else "ENOTSUP";
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const E = tcl.sys.Errno;
    for ([_]struct { E, []const u8 }{ .{ .OPNOTSUPP, op }, .{ .NOTTY, "ENOTTY" }, .{ .DQUOT, "EDQUOT" }, .{ .STALE, "ESTALE" }, .{ .ROFS, "EROFS" }, .{ .IO, "EIO" } }) |c| {
        try std.testing.expectEqual(error.TclError, tcl.fsroot.posixError(&it, c[0], "sync: "));
        const code = try it.str(it.err.code);
        try std.testing.expect(std.mem.startsWith(u8, code[6..], c[1]) and code[6 + c[1].len] == ' ');
        // A channel gives the same name.
        try std.testing.expectEqualStrings(c[1], tcl.sys.failOf(c[0]).name);
    }
}
