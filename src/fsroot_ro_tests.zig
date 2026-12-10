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
