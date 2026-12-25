//! Tests of the read-only folders of `fsroot.zig` (`setReadOnly`,
//! ztcl#1419): reads below a folder work, with the symlinks inside it,
//! and each write, each path outside the list, each `..` above a folder,
//! and each magic link of /proc give "permission denied".
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const tcl = @import("ztcl.zig");
const testing = std.testing;
const Cap = tcl.interp.Capability;

fn eval(it: *tcl.Interp, s: []const u8) ![]const u8 {
    const v = it.eval(s) catch |e| {
        std.debug.print("error of {s}: {s}\n", .{ s, it.str(it.result) catch "?" });
        return e;
    };
    return it.str(v);
}

/// The message of a script that must fail.
fn failure(it: *tcl.Interp, s: []const u8) ![]const u8 {
    if (it.eval(s)) |v| {
        std.debug.print("no error of {s}: {s}\n", .{ s, it.str(v) catch "?" });
        return error.TestUnexpectedResult;
    } else |_| return it.str(it.result);
}

test "fsroot read-only: reads below the folders, and no write" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    const linux = tcl.sys.os;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const base: i32 = tmp.dir.handle;
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.mkdirat(base, "data", 0o777)));
    const f = linux.openat(base, "data/a.txt", .{ .ACCMODE = .WRONLY, .CREAT = true }, 0o666);
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(f));
    _ = linux.write(@intCast(f), "hi", 2);
    _ = linux.close(@intCast(f));
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.symlinkat("a.txt", base, "data/in")));
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.symlinkat("/etc/hostname", base, "data/out")));
    // The absolute path of the temp folder.
    var link: [64]u8 = undefined;
    var buf: [4096]u8 = undefined;
    const n = linux.readlink(try std.fmt.bufPrintSentinel(&link, "/proc/self/fd/{d}", .{base}, 0), &buf, buf.len);
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(n));
    const dir = buf[0..n];
    var dbuf: [4200]u8 = undefined;
    const data = try std.fmt.bufPrint(&dbuf, "{s}/data", .{dir});

    var it: tcl.Interp = undefined;
    try it.init(testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(Cap.file) | @backingInt(Cap.channels) | @backingInt(Cap.interp));
    try tcl.fsroot.setReadOnly(&it, &.{ "/proc", data });
    try it.setVar("d", .{ .str = data });

    try testing.expectEqualStrings("hi", try eval(&it, "set f [open $d/a.txt]; set x [read $f]; close $f; set x"));
    try testing.expectEqualStrings("hi", try eval(&it, "set f [open $d/in]; set x [read $f]; close $f; set x"));
    try testing.expectEqualStrings("2", try eval(&it, "file size $d/a.txt"));
    try testing.expectEqualStrings("link", try eval(&it, "file type $d/in"));
    try testing.expectEqualStrings("a.txt in out", try eval(&it, "lsort [glob -tails -directory $d *]"));
    try testing.expectEqualStrings("1", try eval(&it, "file isdirectory $d"));
    try testing.expectEqualStrings("1", try eval(&it, "file exists /proc/self/status"));
    try testing.expectEqualStrings("Name:", try eval(&it, "set f [open /proc/self/status]; set x [lindex [split [read $f] \\n] 0]; close $f; lindex $x 0"));

    for ([_][]const u8{
        "open $d/a.txt w",         "open $d/a.txt a",                            "open $d/new w",         "open $d/out",
        "open $d/../data/a.txt w", "open $d/../../etc/hostname",                 "open /etc/hostname",    "open /proc/self/root/etc/hostname",
        "open /proc/self/cwd/x",   "file delete $d/a.txt",                       "file mkdir $d/made",    "file rename $d/a.txt $d/b.txt",
        "file copy $d/a.txt $d/c", "file attributes $d/a.txt -permissions 0777", "file mtime $d/a.txt 0", "file stat /proc/self/root st",
    }) |s| {
        const msg = try failure(&it, s);
        if (std.mem.indexOf(u8, msg, "permission denied") == null and std.mem.indexOf(u8, msg, "not available") == null) {
            std.debug.print("{s}: {s}\n", .{ s, msg });
            return error.TestUnexpectedResult;
        }
    }
    try testing.expectEqualStrings("0", try eval(&it, "file exists /etc/hostname"));
    try testing.expectEqualStrings("hi", try eval(&it, "set f [open $d/a.txt]; set x [read $f]; close $f; set x"));
    // A child interp keeps the folders, with its own descriptors.
    try testing.expectEqualStrings("hi", try eval(&it, "interp create c; c eval [list set d $d]; c eval {set f [open $d/a.txt]; set x [read $f]; close $f; set x}"));
}

test "fsroot read-only: a path that is not absolute, or /, is refused" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(testing.allocator);
    defer it.deinit();
    try testing.expectError(error.BadRoot, tcl.fsroot.setReadOnly(&it, &.{"proc"}));
    try testing.expectError(error.BadRoot, tcl.fsroot.setReadOnly(&it, &.{"/"}));
    try testing.expectError(error.BadRoot, tcl.fsroot.setReadOnly(&it, &.{"/proc/.."}));
    try testing.expectError(error.BadRoot, tcl.fsroot.setReadOnly(&it, &.{"/no/such/folder"}));
}

test "fsroot writable folder: writes below it, reads beside it, no way out" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    const linux = tcl.sys.os;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const base: i32 = tmp.dir.handle;
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.mkdirat(base, "tree", 0o777)));
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.mkdirat(base, "tree/out", 0o777)));
    const f = linux.openat(base, "tree/a.txt", .{ .ACCMODE = .WRONLY, .CREAT = true }, 0o666);
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(f));
    _ = linux.write(@intCast(f), "hi", 2);
    _ = linux.close(@intCast(f));
    // A symlink in the writable folder to a file of the read-only folder.
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.symlinkat("../a.txt", base, "tree/out/up")));
    var link: [64]u8 = undefined;
    var buf: [4096]u8 = undefined;
    const n = linux.readlink(try std.fmt.bufPrintSentinel(&link, "/proc/self/fd/{d}", .{base}, 0), &buf, buf.len);
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(n));
    const dir = buf[0..n];
    var tbuf: [4200]u8 = undefined;
    const tree = try std.fmt.bufPrint(&tbuf, "{s}/tree", .{dir});
    var obuf: [4200]u8 = undefined;
    const out = try std.fmt.bufPrint(&obuf, "{s}/tree/out", .{dir});

    var it: tcl.Interp = undefined;
    try it.init(testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(Cap.file) | @backingInt(Cap.channels) | @backingInt(Cap.interp));
    // A read-only folder in a writable folder, or one folder in both
    // lists, is refused.
    try testing.expectError(error.BadRoot, tcl.fsroot.setFolders(&it, &.{out}, &.{tree}));
    try testing.expectError(error.BadRoot, tcl.fsroot.setFolders(&it, &.{tree}, &.{tree}));
    try tcl.fsroot.setFolders(&it, &.{tree}, &.{out});
    try it.setVar("t", .{ .str = tree });
    try it.setVar("o", .{ .str = out });

    try testing.expectEqualStrings("ok", try eval(&it, "set f [open $o/new.txt w]; puts -nonewline $f ok; close $f; set f [open $o/new.txt]; set x [read $f]; close $f; set x"));
    try testing.expectEqualStrings("1", try eval(&it, "file mkdir $o/sub/deep; file isdirectory $o/sub/deep"));
    try testing.expectEqualStrings("1", try eval(&it, "file rename $o/new.txt $o/sub/n.txt; file exists $o/sub/n.txt"));
    try testing.expectEqualStrings("0", try eval(&it, "file delete -force $o/sub; file exists $o/sub"));
    try testing.expectEqualStrings("hi", try eval(&it, "set f [open $t/a.txt]; set x [read $f]; close $f; set x"));
    try testing.expectEqualStrings("link", try eval(&it, "file type $o/up"));

    for ([_][]const u8{
        "open $t/a.txt w",     "open $t/new w",           "file mkdir $t/made",      "file delete $o",
        "file rename $o $t/x", "file rename $o/up $t/up", "file copy $t/a.txt $t/b", "open $o/up w",
        "open $o/up",          "open $o/../a.txt w",      "open /etc/hostname",      "file delete $t/a.txt",
    }) |s| {
        const msg = try failure(&it, s);
        if (std.mem.indexOf(u8, msg, "permission denied") == null and std.mem.indexOf(u8, msg, "too many") == null and std.mem.indexOf(u8, msg, "not available") == null) {
            std.debug.print("{s}: {s}\n", .{ s, msg });
            return error.TestUnexpectedResult;
        }
    }
    try testing.expectEqualStrings("hi", try eval(&it, "set f [open $t/a.txt]; set x [read $f]; close $f; set x"));
    // `file mkdir` goes down from the writable folder: a path above it, a
    // link in it, and the folder beside it get no new folder (#2649).
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.symlinkat("..", base, "tree/out/dir")));
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.symlinkat("/tmp", base, "tree/out/abs")));
    try testing.expectEqualStrings("1 1", try eval(&it, "file mkdir $o/m/n/k; file mkdir $o/m/n $o; list [file isdirectory $o/m/n/k] [file isdirectory $o]"));
    for ([_][2][]const u8{
        .{ "$o/../made", "permission denied" },    .{ "$o/m/../../made", "permission denied" },   .{ "$t/made/x", "permission denied" },
        .{ "$t/../made", "permission denied" },    .{ "/made", "permission denied" },             .{ "$o/dir", "file already exists" },
        .{ "$o/dir/made", "file already exists" }, .{ "$o/dir/out/made", "file already exists" }, .{ "$o/abs/ztcl-made", "file already exists" },
        .{ "$o/up", "file already exists" },       .{ "$o/up/made", "file already exists" },      .{ "$o/new.d/../../made", "permission denied" },
    }) |case| {
        var script: [128]u8 = undefined;
        const msg = try failure(&it, try std.fmt.bufPrint(&script, "file mkdir {s}", .{case[0]}));
        if (std.mem.indexOf(u8, msg, case[1]) == null) {
            std.debug.print("file mkdir {s}: {s}\n", .{ case[0], msg });
            return error.TestUnexpectedResult;
        }
    }
    for ([_][*:0]const u8{ "made", "tree/made", "tree/out/made" }) |gone| {
        try testing.expectEqual(linux.E.NOENT, linux.errno(linux.openat(base, gone, .{}, 0)));
    }
    // A child interp keeps the writable folder.
    try testing.expectEqualStrings("1", try eval(&it, "interp create c; c eval [list set o $o]; c eval {close [open $o/c.txt w]; file exists $o/c.txt}"));
}

test "fsroot folders follow their path: a replaced folder, and no symlink (ztcl#2494)" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    const linux = tcl.sys.os;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const base: i32 = tmp.dir.handle;
    for ([_][:0]const u8{ "g", "h", "elsewhere" }) |n| try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.mkdirat(base, n, 0o777)));
    var link: [64]u8 = undefined;
    var buf: [4096]u8 = undefined;
    const n = linux.readlink(try std.fmt.bufPrintSentinel(&link, "/proc/self/fd/{d}", .{base}, 0), &buf, buf.len);
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(n));
    const dir = buf[0..n];
    var gbuf: [4200]u8 = undefined;
    var hbuf: [4200]u8 = undefined;
    const g = try std.fmt.bufPrint(&gbuf, "{s}/g", .{dir});
    const h = try std.fmt.bufPrint(&hbuf, "{s}/h", .{dir});

    var it: tcl.Interp = undefined;
    try it.init(testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(Cap.file) | @backingInt(Cap.channels));
    try tcl.fsroot.setFolders(&it, &.{}, &.{ g, h });
    try it.setVar("g", .{ .str = g });
    try it.setVar("h", .{ .str = h });

    try testing.expectEqualStrings("", try eval(&it, "set f [open $g/a.txt w]; close $f"));
    // A new folder at the path of G: the grant follows the path.
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.renameat(base, "g", base, "g.old")));
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.mkdirat(base, "g", 0o777)));
    try testing.expectEqualStrings("", try eval(&it, "set f [open $g/b.txt w]; close $f"));
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.faccessat(base, "g/b.txt", 0, 0)));
    try testing.expect(linux.errno(linux.faccessat(base, "g.old/b.txt", 0, 0)) != .SUCCESS);

    // A symlink at the path of H is not followed.
    try testing.expectEqualStrings("", try eval(&it, "set f [open $h/a.txt w]; close $f"));
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.renameat(base, "h", base, "h.old")));
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.symlinkat("elsewhere", base, "h")));
    _ = it.eval("set f [open $h/c.txt w]; close $f") catch {};
    try testing.expect(linux.errno(linux.faccessat(base, "elsewhere/c.txt", 0, 0)) != .SUCCESS);
}

test "fsroot read-only: glob with the folder in its pattern (ztcl#2485)" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    const linux = tcl.sys.os;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const base: i32 = tmp.dir.handle;
    for ([_][*:0]const u8{ "g", "g/a", "g/b" }) |d| try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.mkdirat(base, d, 0o777)));
    for ([_][*:0]const u8{ "g/a/x.txt", "g/b/x.txt" }) |p| {
        const f = linux.openat(base, p, .{ .ACCMODE = .WRONLY, .CREAT = true }, 0o666);
        try testing.expectEqual(linux.E.SUCCESS, linux.errno(f));
        _ = linux.close(@intCast(f));
    }
    var link: [64]u8 = undefined;
    var buf: [4096]u8 = undefined;
    const n = linux.readlink(try std.fmt.bufPrintSentinel(&link, "/proc/self/fd/{d}", .{base}, 0), &buf, buf.len);
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(n));
    var dbuf: [4200]u8 = undefined;
    const g = try std.fmt.bufPrint(&dbuf, "{s}/g", .{buf[0..n]});

    var it: tcl.Interp = undefined;
    try it.init(testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(Cap.file) | @backingInt(Cap.channels));
    try tcl.fsroot.setReadOnly(&it, &.{g});
    try it.setVar("d", .{ .str = g });
    try testing.expectEqualStrings("2 2 2 1", try eval(&it,
        \\list [llength [glob -nocomplain $d/*/x.txt]] [llength [glob -nocomplain $d/*]] [llength [glob -nocomplain -directory $d */x.txt]] [llength [glob -nocomplain $d/a/x.txt]]
    ));
    try testing.expectEqualStrings("0", try eval(&it, "llength [glob -nocomplain $d/../*]"));
}

test "fsroot read-only: the attributes of macOS give no write" {
    if (builtin.os.tag != .macos) return error.SkipZigTest;
    const tk = @import("testkit.zig");
    var host: tcl.Interp = undefined;
    try host.init(testing.allocator);
    defer host.deinit();
    try host.allow(@backingInt(Cap.file) | @backingInt(Cap.channels));
    try tcl.fsroot.setHost(&host);
    _ = try eval(&host, try tk.own(host.alloc(), "set d [file normalize [file join [pwd] .zig-cache ztcl-roattr-test]]; file delete -force $d; file mkdir $d/ro $d/rw; foreach n {ro rw} {close [open $d/$n/f w]; set c [open $d/$n/f/..namedfork/rsrc w]; puts -nonewline $c abc; close $c}"));
    defer tk.removeOwn("ztcl-roattr-test");
    const ro = try eval(&host, "set ro $d/ro");
    const rw = try eval(&host, "set rw $d/rw");

    var it: tcl.Interp = undefined;
    try it.init(testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(Cap.file) | @backingInt(Cap.channels));
    try tcl.fsroot.setFolders(&it, &.{ro}, &.{rw});
    try it.setVar("ro", .{ .str = ro });
    try it.setVar("rw", .{ .str = rw });
    for ([_][]const u8{ "f -rsrclength 0", "f -creator abcd", "f -type abcd", "f -hidden 1", "f -readonly 1", ". -hidden 1", ". -readonly 1" }) |w| {
        try it.setVar("w", .{ .str = w });
        try testing.expectEqualStrings("1 {POSIX EACCES {permission denied}}", try eval(&it, "list [catch {file attributes $ro/[lindex $w 0] {*}[lrange $w 1 end]} m o] [dict get $o -errorcode]"));
    }
    try testing.expectEqualStrings("-readonly 0 -creator {} -type {} -hidden 0 -rsrclength 3", try eval(&host, "lrange [file attributes $ro/f] 6 end"));
    // A writable folder takes the change.
    try testing.expectEqualStrings("1 0", try eval(&it, "file attributes $rw/f -hidden 1 -rsrclength 0; list [file attributes $rw/f -hidden] [file attributes $rw/f -rsrclength]"));
}
