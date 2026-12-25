//! Tests of the root folder: no path, link, drive, or `..` leaves it, on
//! each system.
//!
//! files_tests.zig has the results of the file commands, and
//! links_tests.zig the links in host mode.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("ztcl.zig");
const testkit = @import("testkit.zig");
const WinFs = testkit.WinFs;
const subst = testkit.subst;

test "file and channels cannot leave the root folder" {
    if (!tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    const linux = tcl.sys.os;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const base: i32 = tmp.dir.handle;
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.mkdirat(base, "root", 0o777)));
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.mkdirat(base, "root/sub", 0o777)));
    const secret = linux.openat(base, "secret", .{ .ACCMODE = .WRONLY, .CREAT = true }, 0o666);
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(secret));
    _ = linux.write(@intCast(secret), "hidden", 6);
    _ = linux.close(@intCast(secret));
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.symlinkat("../secret", base, "root/out")));
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.symlinkat("..", base, "root/sub/up")));
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.symlinkat("/etc", base, "root/etc")));
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const rc = if (@import("builtin").os.tag == .macos)
        linux.openat(base, "root", .{ .DIRECTORY = true, .CLOEXEC = true }, 0)
    else
        linux.openat(base, "root", .{ .DIRECTORY = true, .PATH = true, .CLOEXEC = true }, 0);
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(rc));
    it.fs.fd = @intCast(rc);
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    for ([_][]const u8{
        "open ../secret",           "open /../secret",     "open sub/../../secret",      "open out",                 "open sub/up/../secret",
        "open etc/passwd",          "open out w",          "source ../secret",           "source out",               "cd ..",
        "cd etc",                   "file size ../secret", "file delete ../secret",      "file mkdir ../made",       "file rename sub ../moved",
        "file copy ../secret here", "file copy out here",  "file link -symbolic x /etc", "file readlink out",
        // Case variants of a symlink name: on a file system that ignores
        // case (APFS), they name the same symlink.
               "open OUT",
        "open Sub/UP/../secret",    "source OUT",          "cd ETC",                     "file copy -force sub out",
    }) |script| {
        if (it.eval(script)) |_| {
            std.debug.print("escaped: {s}\n", .{script});
            return error.TestUnexpectedResult;
        } else |e| try std.testing.expectEqual(error.TclError, e);
    }
    // The file outside still has its text, and no new name exists there.
    const kept = linux.openat(base, "secret", .{}, 0);
    var buf: [16]u8 = undefined;
    const n = linux.read(@intCast(kept), &buf, buf.len);
    _ = linux.close(@intCast(kept));
    try std.testing.expectEqualStrings("hidden", buf[0..n]);
    try std.testing.expectEqual(linux.E.NOENT, linux.errno(linux.openat(base, "made", .{}, 0)));
    try std.testing.expectEqualStrings("ok", try it.str(try it.eval("set f [open sub/a.txt w]; puts $f ok; close $f; set f [open sub/a.txt]; set l [gets $f]; close $f; set l")));
    // /dev/null is the null device below the root too, as in Tcl; no
    // other name of /dev is there.
    if (@import("builtin").os.tag != .windows) {
        try std.testing.expectEqualStrings("characterSpecial |", try it.str(try it.eval("set f [open /dev/null r+]; puts $f x; flush $f; set d [read $f]; close $f; list [file type /dev/null] |$d")));
        for ([_][]const u8{ "open /dev/zero", "open /dev/../secret", "open dev/null/x", "glob -directory /dev *" }) |script| {
            if (it.eval(script)) |_| {
                std.debug.print("escaped: {s}\n", .{script});
                return error.TestUnexpectedResult;
            } else |e| try std.testing.expectEqual(error.TclError, e);
        }
    }
}

test "the parent of a path refuses a last name that is not a plain entry" {
    if (!tcl.fsroot.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    for ([_][]const u8{ "", ".", "..", "sub/.", "sub/..", "sub/", "a\x00b", "sub/a\x00b" }) |rel| {
        switch (try tcl.fsroot.parentOf(&it, rel)) {
            .ok => return error.TestUnexpectedResult,
            .err => |e| try std.testing.expectEqual(tcl.sys.Errno.ACCES, e),
        }
    }
}

test "a folder swapped for a symlink during an open stays in the root" {
    if (!tcl.fsroot.supported or @import("builtin").os.tag != .macos) return error.SkipZigTest;
    const linux = tcl.sys.os;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const base: i32 = tmp.dir.handle;
    for ([_][*:0]const u8{ "root", "root/d", "root/keep", "outside" }) |d| {
        try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.mkdirat(base, d, 0o777)));
    }
    for ([_][*:0]const u8{ "outside/f", "root/d/f" }) |f| {
        const rc = linux.openat(base, f, .{ .ACCMODE = .WRONLY, .CREAT = true }, 0o666);
        try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(rc));
        const text: []const u8 = if (f[0] == 'o') "hidden" else "inside";
        _ = linux.write(@intCast(rc), text.ptr, text.len);
        _ = linux.close(@intCast(rc));
    }
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.symlinkat("../outside", base, "root/link")));
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.fs.fd = @intCast(linux.openat(base, "root", .{ .DIRECTORY = true, .CLOEXEC = true }, 0));
    const Swap = struct {
        fn run(dir: i32, stop: *std.atomic.Value(bool)) void {
            while (!stop.load(.monotonic)) {
                _ = linux.renameat(dir, "root/d", dir, "root/keep/d");
                _ = linux.renameat(dir, "root/link", dir, "root/d");
                _ = linux.renameat(dir, "root/d", dir, "root/link");
                _ = linux.renameat(dir, "root/keep/d", dir, "root/d");
            }
        }
    };
    var stop = std.atomic.Value(bool).init(false);
    const t = try std.Thread.spawn(.{}, Swap.run, .{ base, &stop });
    defer t.join();
    defer stop.store(true, .monotonic);
    var opened: usize = 0;
    for (0..20000) |_| {
        switch (try tcl.fsroot.openRel(&it, "d/f", .{}, 0)) {
            .fd => |fd| {
                var buf: [8]u8 = undefined;
                const n = linux.read(fd, &buf, buf.len);
                _ = linux.close(fd);
                try std.testing.expectEqualStrings("inside", buf[0..n]);
                opened += 1;
            },
            .err => {},
        }
    }
    try std.testing.expect(opened > 0);
}

/// A folder `root` with links that leave it, beside the folder `outside`
/// with the file `f`, and an interpreter with `file` in `root`.
const LinkJail = struct {
    tmp: std.testing.TmpDir,
    it: tcl.Interp,

    fn init(j: *LinkJail) !void {
        const linux = tcl.sys.os;
        j.tmp = std.testing.tmpDir(.{});
        errdefer j.tmp.cleanup();
        const base: i32 = j.tmp.dir.handle;
        for ([_][*:0]const u8{ "outside", "outside/sub", "root", "root/sub", "root/sub/in", "root/sub/sub" }) |d| {
            try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.mkdirat(base, d, 0o777)));
        }
        for ([_][*:0]const u8{ "outside/f", "root/plain" }) |f| {
            const rc = linux.openat(base, f, .{ .ACCMODE = .WRONLY, .CREAT = true }, 0o666);
            try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(rc));
            _ = linux.close(@intCast(rc));
        }
        for ([_][2][*:0]const u8{
            .{ "../outside", "root/out" },
            .{ "../..", "root/sub/up" },
            .{ "/tmp", "root/abs" },
            .{ "../outside/new", "root/dangling" },
            .{ "sub", "root/inner" },
            .{ "loop", "root/loop" },
        }) |l| try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.symlinkat(l[0], base, l[1])));
        try j.it.init(std.testing.allocator);
        errdefer j.it.deinit();
        try j.it.allow(@backingInt(tcl.interp.Capability.file) | @backingInt(tcl.interp.Capability.channels));
        const rc = if (@import("builtin").os.tag == .macos)
            linux.openat(base, "root", .{ .DIRECTORY = true, .CLOEXEC = true }, 0)
        else
            linux.openat(base, "root", .{ .DIRECTORY = true, .PATH = true, .CLOEXEC = true }, 0);
        try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(rc));
        j.it.fs.fd = @intCast(rc);
    }

    fn deinit(j: *LinkJail) void {
        j.it.deinit();
        j.tmp.cleanup();
    }

    /// `outside` has its first two names only, and `made` is in no
    /// folder above the root.
    fn untouched(j: *LinkJail) !void {
        const linux = tcl.sys.os;
        const base: i32 = j.tmp.dir.handle;
        for ([_][*:0]const u8{ "made", "outside/made", "outside/new", "outside/sub/made", "outside/in", "outside/deep" }) |gone| {
            try std.testing.expectEqual(linux.E.NOENT, linux.errno(linux.openat(base, gone, .{}, 0)));
        }
    }
};

test "file mkdir makes no folder outside the root (#2649)" {
    const os = @import("builtin").os.tag;
    if (!tcl.fsroot.supported or os == .windows or os == .wasi) return error.SkipZigTest;
    var j: LinkJail = undefined;
    try j.init();
    defer j.deinit();
    const denied = "POSIX EACCES {permission denied}";
    const exists = "POSIX EEXIST {file already exists}";
    for ([_][2][]const u8{
        // `..` above the root.
        .{ "..", denied },
        .{ "../made", denied },
        .{ "/../made", denied },
        .{ "sub/../../made", denied },
        .{ "out/../../made", denied },
        // A link as the last name, and a link above it: to a folder
        // outside, to `..`, with an absolute path, and to no file.
        .{ "out", exists },
        .{ "out/made", exists },
        .{ "out/sub/made", exists },
        .{ "sub/up", exists },
        .{ "sub/up/made", exists },
        .{ "sub/up/outside/made", exists },
        .{ "abs/ztcl-made", exists },
        .{ "dangling", exists },
        .{ "dangling/made", exists },
        // The walk follows no link, also one that stays in the root.
        .{ "inner", exists },
        .{ "inner/made", exists },
        .{ "loop/made", exists },
        // A file, and the null device, are no folder.
        .{ "plain", exists },
        .{ "plain/made", exists },
        .{ "/dev/null", exists },
        .{ "/dev/null/made", exists },
    }) |case| {
        try j.it.setVar("p", .{ .str = case[0] });
        errdefer std.debug.print("file mkdir {s}\n", .{case[0]});
        try std.testing.expectError(error.TclError, j.it.eval("file mkdir $p"));
        try std.testing.expectEqualStrings(case[1], try j.it.str(try j.it.eval("set ::errorCode")));
    }
    try j.untouched();
    try std.testing.expectEqualStrings("0 0", try j.it.str(try j.it.eval("list [file exists sub/made] [file exists /made]")));
    // `out/..` is the root as text, so this folder is in the root.
    try std.testing.expectEqualStrings("1", try j.it.str(try j.it.eval("file mkdir out/../made; file isdirectory /made")));
    try j.untouched();
}

test "a link that takes the place of a folder stops the walk of file mkdir (#2649)" {
    const os = @import("builtin").os.tag;
    if (!tcl.fsroot.supported or os == .windows or os == .wasi) return error.SkipZigTest;
    const linux = tcl.sys.os;
    const E = tcl.sys.Errno;
    var j: LinkJail = undefined;
    try j.init();
    defer j.deinit();
    const base: i32 = j.tmp.dir.handle;
    const isRefused = struct {
        fn f(e: ?E) !void {
            // Linux gives ELOOP. macOS gives ELOOP or ENOTDIR.
            try std.testing.expect(e != null and (e.? == .LOOP or e.? == .NOTDIR));
        }
    }.f;
    const swap = struct {
        fn f(dir: i32) !void {
            try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.renameat(dir, "root/sub", dir, "root/kept")));
            try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.symlinkat("../outside", dir, "root/sub")));
        }
        fn back(dir: i32) !void {
            try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.unlinkat(dir, "root/sub", 0)));
            try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.renameat(dir, "root/kept", dir, "root/sub")));
        }
    };
    // Between the look at a folder and its open: the open is the check.
    {
        var w = tcl.fsroot.byName(&j.it, "sub/made", 0, j.it.fs.fd);
        defer w.close();
        try std.testing.expect(tcl.fsroot.isDir((try w.stat()).ok.mode));
        try swap.f(base);
        try isRefused(w.enter());
        // A walk that goes on after the error is still in the root.
        try std.testing.expectEqual(w.base, w.dir);
        try swap.back(base);
    }
    // Between the open and the new folder: `mkdir` opens the parent from
    // the root again, and finds the link.
    {
        var w = tcl.fsroot.byName(&j.it, "sub/made", 0, j.it.fs.fd);
        defer w.close();
        try std.testing.expectEqual(null, w.enter());
        try swap.f(base);
        try isRefused(try w.mkdir());
        try swap.back(base);
        try std.testing.expectEqualStrings("0", try j.it.str(try j.it.eval("file exists sub/made")));
    }
    // A folder that goes out of the root while the walk holds it gets no
    // new folder.
    {
        var w = tcl.fsroot.byName(&j.it, "sub/in/made", 0, j.it.fs.fd);
        defer w.close();
        try std.testing.expectEqual(null, w.enter());
        try std.testing.expectEqual(null, w.enter());
        try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.renameat(base, "root/sub", base, "outside/moved")));
        try std.testing.expectEqual(E.NOENT, (try w.mkdir()).?);
        try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.renameat(base, "outside/moved", base, "root/sub")));
        try std.testing.expectEqualStrings("0", try j.it.str(try j.it.eval("file exists sub/in/made")));
    }
    // The walk that `file mkdir` uses opens `sub/in` from the root first. A
    // link in its place later does not count: the new folder goes into the
    // open folder. A link that is there before gives a walk by names, which
    // stops at the link.
    {
        var w = (try tcl.fsroot.descend(&j.it, "sub/in/made")).?;
        defer w.close();
        try std.testing.expect(w.last() and w.fresh);
        try swap.f(base);
        try std.testing.expectEqual(null, try w.mkdir());
        var again = (try tcl.fsroot.descend(&j.it, "sub/in/made")).?;
        defer again.close();
        try std.testing.expect(!again.last());
        try std.testing.expect(tcl.fsroot.isLink((try again.stat()).ok.mode));
        try isRefused(again.enter());
        try swap.back(base);
        try std.testing.expectEqualStrings("1", try j.it.str(try j.it.eval("set r [file isdirectory sub/in/made]; file delete sub/in/made; set r")));
    }
    // A link that comes at the name of a folder that is not there yet:
    // `mkdir` does not follow it, and its open is refused.
    {
        var w = tcl.fsroot.byName(&j.it, "fresh/made", 0, j.it.fs.fd);
        defer w.close();
        try std.testing.expectEqual(E.NOENT, (try w.stat()).err);
        try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.symlinkat("../outside", base, "root/fresh")));
        try std.testing.expectEqual(E.EXIST, (try w.mkdir()).?);
        try isRefused(w.enter());
    }
    // The same for a link to no file: `mkdir` does not make its target.
    {
        var w = tcl.fsroot.byName(&j.it, "dangling/made", 0, j.it.fs.fd);
        defer w.close();
        try std.testing.expectEqual(E.EXIST, (try w.mkdir()).?);
        try isRefused(w.enter());
    }
    // A name that is no plain entry of a folder gets to no system call,
    // also when a caller gives a path that is not normal.
    for ([_][]const u8{ "..", "../made", ".", "./made", "/made", "a\x00b", "a\x00b/made" }) |rel| {
        var w = tcl.fsroot.byName(&j.it, rel, 0, j.it.fs.fd);
        defer w.close();
        try std.testing.expectEqual(E.ACCES, (try w.stat()).err);
        try std.testing.expectEqual(E.ACCES, (try w.mkdir()).?);
        try std.testing.expectEqual(E.ACCES, w.enter().?);
    }
    {
        var w = tcl.fsroot.byName(&j.it, "sub/../../made", 0, j.it.fs.fd);
        defer w.close();
        try std.testing.expectEqual(null, w.enter());
        try std.testing.expectEqual(E.ACCES, w.enter().?);
    }
    try j.untouched();
}

test "file mkdir stays in the root while links and folders change places (#2649)" {
    const os = @import("builtin").os.tag;
    if (!tcl.fsroot.supported or os == .windows or os == .wasi) return error.SkipZigTest;
    var j: LinkJail = undefined;
    try j.init();
    defer j.deinit();
    const Swap = struct {
        fn run(dir: i32, stop: *std.atomic.Value(bool)) void {
            const linux = tcl.sys.os;
            while (!stop.load(.monotonic)) {
                _ = linux.renameat(dir, "root/sub", dir, "root/kept");
                _ = linux.renameat(dir, "root/out", dir, "root/sub");
                _ = linux.renameat(dir, "root/sub", dir, "root/out");
                _ = linux.renameat(dir, "root/kept", dir, "root/sub");
            }
        }
    };
    var stop = std.atomic.Value(bool).init(false);
    const t = try std.Thread.spawn(.{}, Swap.run, .{ j.tmp.dir.handle, &stop });
    // `sub/in` is in the root only, so its new folders are the walk by
    // names. `sub/sub` is a folder of both sides, so an open of the whole
    // path that follows the link makes `outside/sub/made`.
    const got = j.it.eval(
        \\set made 0; set refused 0
        \\for {set i 0} {$i < 4000 || (($made == 0 || $refused == 0) && $i < 400000)} {incr i} {
        \\    if {[catch {file mkdir sub/in/deep/made}]} {incr refused} else {incr made}
        \\    catch {file delete -force sub/in/deep}
        \\    if {[catch {file mkdir sub/sub/made}]} {incr refused} else {incr made}
        \\    catch {file delete -force sub/sub/made}
        \\}
        \\list [expr {$made > 0}] [expr {$refused > 0}]
    );
    stop.store(true, .monotonic);
    t.join();
    try std.testing.expectEqualStrings("1 1", try j.it.str(try got));
    // No new folder is in `outside`: no walk went through the link.
    try j.untouched();
}

test "file mkdir follows no magic link of /proc (#2649)" {
    const builtin = @import("builtin");
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.file));
    try tcl.fsroot.setRoot(&it, "/proc");
    const pid = tcl.sys.os.getpid();
    var buf: [128]u8 = undefined;
    // `self` is a symlink. `PID/root` and `PID/cwd` are magic links: the
    // kernel goes to their target with no look at a path.
    for ([_][]const u8{ "self/made", "{d}/root/tmp/ztcl-made", "{d}/cwd/ztcl-made", "{d}/root" }) |form| {
        const at = std.mem.indexOf(u8, form, "{d}");
        const path = if (at == null) form else try std.fmt.bufPrint(&buf, "{d}{s}", .{ pid, form[3..] });
        try it.setVar("p", .{ .str = path });
        errdefer std.debug.print("file mkdir {s}\n", .{path});
        try std.testing.expectError(error.TclError, it.eval("file mkdir $p"));
        try std.testing.expectEqualStrings("POSIX EEXIST {file already exists}", try it.str(try it.eval("set ::errorCode")));
    }
    // The open of the walk refuses them too, with no look before it.
    var w = tcl.fsroot.byName(&it, try std.fmt.bufPrint(&buf, "{d}/root/tmp", .{pid}), 0, it.fs.fd);
    defer w.close();
    try std.testing.expectEqual(null, w.enter());
    const e = w.enter() orelse return error.TestUnexpectedResult;
    try std.testing.expect(e == .LOOP or e == .NOTDIR);
}

test "the Windows jail gives an error for each escape" {
    const builtin = @import("builtin");
    if (builtin.os.tag != .windows or !tcl.fsroot.supported) return error.SkipZigTest;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // A worktree built with --cache-dir elsewhere has no .zig-cache yet.
    _ = WinFs.CreateDirectoryW((try WinFs.w(a, ".zig-cache")).ptr, null);
    _ = WinFs.CreateDirectoryW((try WinFs.w(a, ".zig-cache\\tmp")).ptr, null);
    var full: [1024]u16 = undefined;
    const name = try std.fmt.allocPrint(a, ".zig-cache\\tmp\\ztcl-jail-{d}-{d}", .{ WinFs.GetCurrentProcessId(), WinFs.GetTickCount64() });
    const n = WinFs.GetFullPathNameW((try WinFs.w(a, name)).ptr, full.len, &full, null);
    try std.testing.expect(n > 0 and n < full.len);
    const base = try std.unicode.utf16LeToUtf8Alloc(a, full[0..n]);
    const at = struct {
        fn p(x: std.mem.Allocator, dir: []const u8, rest: []const u8) ![]const u8 {
            return std.fmt.allocPrint(x, "{s}\\{s}", .{ dir, rest });
        }
    }.p;
    const root = try at(a, base, "root");
    try std.testing.expect(WinFs.CreateDirectoryW((try WinFs.w(a, base)).ptr, null) != 0);
    try std.testing.expect(WinFs.CreateDirectoryW((try WinFs.w(a, root)).ptr, null) != 0);
    try std.testing.expect(WinFs.CreateDirectoryW((try WinFs.w(a, try at(a, root, "sub"))).ptr, null) != 0);
    try WinFs.writeNew(a, try at(a, base, "secret"), "hidden");
    const long_name = try at(a, root, "longfilename-for-short.txt");
    try WinFs.writeNew(a, long_name, "long");
    // `out` and `sub\up` lead to a folder of this test. `win` is the real
    // Windows folder, so only the scripts that read go through it.
    try WinFs.junction(a, try at(a, root, "out"), base);
    try WinFs.junction(a, try at(a, root, "sub\\up"), base);
    try WinFs.junction(a, try at(a, root, "win"), "C:\\Windows");
    defer {
        _ = WinFs.RemoveDirectoryW((WinFs.w(a, at(a, root, "out") catch "") catch unreachable).ptr);
        _ = WinFs.RemoveDirectoryW((WinFs.w(a, at(a, root, "sub\\up") catch "") catch unreachable).ptr);
        _ = WinFs.RemoveDirectoryW((WinFs.w(a, at(a, root, "win") catch "") catch unreachable).ptr);
    }
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try tcl.fsroot.setRoot(&it, root);
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file) | @backingInt(tcl.interp.Capability.interp));
    var scripts: std.ArrayList([]const u8) = .empty;
    try scripts.appendSlice(a, &.{
        "open ../secret",                   "open /../secret",               "open sub/../../secret",                  "open out",
        "open out/secret",                  "open sub/up/secret",            "open out/secret w",                      "open out/new w",
        "open win/win.ini",                 "open win/system.ini",           "source ../secret",                       "source out/secret",
        "source win/win.ini",               "cd ..",                         "cd out",                                 "cd win",
        "file size ../secret",              "file size out/secret",          "file size win/win.ini",                  "file delete ../secret",
        "file delete out/secret",           "file delete -force out",        "file mkdir ../made",                     "file mkdir out/made",
        "file rename sub ../moved",         "file rename sub out/moved",     "file copy ../secret here",               "file copy out/secret here",
        "file link -symbolic x C:/Windows", "file readlink out",             "glob -directory out *",                  "open {plain.txt::$DATA} w",
        "open {plain.txt:hid} w",           "open {..\\..\\x}",              "open {..\\secret}",                      "open C:x",
        "open {C:\\Windows\\win.ini}",      "open {\\\\?\\C:\\x}",           "open {\\\\.\\C:}",                       "open {\\\\localhost\\c$\\x}",
        "open PROGRA~1",                    "open nul",                      "open NUL.txt",                           "open con w",
        "open {COM1.log} w",                "open {LPT9} w",                 "open {AUX .txt} w",                      "open {a*b} w",
        "open {a?b} w",                     "open OUT/secret",               "open Sub/UP/secret",                     "open WIN/win.ini",
        "cd OUT",                           "glob -directory Win *",         "file delete -force OUT",                 "file copy -force sub out",
        "file mkdir OUT/made",              "open {COM\u{b9}} w",            "open {conin$}",                          "open {CONOUT$.txt} w",
        "open {out::$INDEX_ALLOCATION}",    "file mtime out 1700000000",     "file mtime out/secret 1700000000",       "file atime ../secret 1700000000",
        "file attributes out",              "file attributes out -hidden 1", "file attributes out/secret -readonly 1", "file attributes ../secret -hidden 1",
        "file attributes win/win.ini",
    });
    for ([_][]const u8{ "$MFT", "$MFTMirr", "$LogFile", "$Volume", "$AttrDef", "$Bitmap", "$Boot", "$BadClus", "$Secure", "$UpCase", "$Extend" }) |meta| {
        const low = try std.ascii.allocLowerString(a, meta);
        try scripts.append(a, try std.fmt.allocPrint(a, "open {{{s}}}", .{meta}));
        try scripts.append(a, try std.fmt.allocPrint(a, "open {{{s}}} w", .{low}));
        try scripts.append(a, try std.fmt.allocPrint(a, "file size {{{s}}}", .{meta}));
        try scripts.append(a, try std.fmt.allocPrint(a, "file delete {{{s}}}", .{low}));
        try scripts.append(a, try std.fmt.allocPrint(a, "open {{{s}/x}}", .{meta}));
    }
    // The 8.3 name of the long file, on a volume that makes one.
    var short: [1024]u16 = undefined;
    const sn = WinFs.GetShortPathNameW((try WinFs.w(a, long_name)).ptr, &short, short.len);
    if (sn > 0 and sn < short.len) {
        const text = try std.unicode.utf16LeToUtf8Alloc(a, short[0..sn]);
        const leaf = text[(std.mem.lastIndexOfScalar(u8, text, '\\') orelse 0) + 1 ..];
        if (std.mem.indexOfScalar(u8, leaf, '~') != null) try scripts.append(a, try std.fmt.allocPrint(a, "open {s}", .{leaf}));
    }
    // The forms of the path rules of Windows (setWindowsPaths): another
    // drive, a share, a device, and `..` above the drive of the root.
    try std.testing.expect(it.fs.drive != 0);
    const other: u8 = if (it.fs.drive == 'Q') 'R' else 'Q';
    const d = it.fs.drive;
    var win_forms: std.ArrayList([]const u8) = .empty;
    for ([_][]const u8{
        "open @o:/x",                 "open @o:x",                  "open {//?/@o:/x}",              "open {\\\\?\\@o:\\x}",
        "file size @o:/Windows",      "glob -directory @o:/ *",     "file copy @o:/x here",          "file mkdir @o:/made",
        "open //srv/share/x",         "open //localhost/c$/x",      "glob -directory //srv/share *", "open //./COM1 w",
        "open //./@d:",               "open //?/UNC/srv/share/x",   "open @d:/../secret",            "open @d:../secret",
        "open {@d:\\..\\secret}",     "open //?/@d:/../secret",     "file copy @d:/../secret here",  "file delete @d:/../secret",
        "glob -directory @d:/.. *",   "file mkdir @d:/../made",     "open @d:/out/secret",           "open //?/@d:/win/win.ini",
        "open @d:/COM1 w",            "open @d:/sub/NUL",           "file rename sub @d:/../moved",  "file link -symbolic x @d:/../secret",
        // `//?/` keeps a dot or a space at the end of a name, which the
        // jail refuses.
        "open {//?/@d:/trailing.} w", "open {//?/@d:/trailing } w",
    }) |form| try win_forms.append(a, try subst(a, form, other, d));
    // With the path rules of POSIX a name that ends with a dot or a space
    // is an error. The rules of Windows drop them, as Win32 does.
    tcl.fsroot.setWindowsPaths(&it, false);
    for ([_][]const u8{ "open {trailing.} w", "open {trailing } w", "file mkdir {dir. }" }) |script| {
        if (it.eval(script)) |_| {
            std.debug.print("escaped: {s}\n", .{script});
            return error.TestUnexpectedResult;
        } else |e| try std.testing.expectEqual(error.TclError, e);
    }
    for ([_]bool{ false, true }) |rules| {
        tcl.fsroot.setWindowsPaths(&it, rules);
        const extra = if (rules) win_forms.items else &.{};
        for (scripts.items) |script| {
            if (it.eval(script)) |_| {
                std.debug.print("escaped (Windows rules {}): {s}\n", .{ rules, script });
                return error.TestUnexpectedResult;
            } else |e| try std.testing.expectEqual(error.TclError, e);
        }
        for (extra) |script| {
            if (it.eval(script)) |_| {
                std.debug.print("escaped (Windows rules {}): {s}\n", .{ rules, script });
                return error.TestUnexpectedResult;
            } else |e| try std.testing.expectEqual(error.TclError, e);
        }
    }
    tcl.fsroot.setWindowsPaths(&it, false);
    // The file outside still has its text, and no new name exists there.
    var buf: [16]u8 = undefined;
    try std.testing.expectEqualStrings("hidden", try WinFs.readAll(a, try at(a, base, "secret"), &buf));
    for ([_][]const u8{ "made", "moved", "new" }) |gone| {
        try std.testing.expectEqual(~@as(u32, 0), WinFs.GetFileAttributesW((try WinFs.w(a, try at(a, base, gone))).ptr));
    }
    // No flag of the file outside changed.
    try std.testing.expectEqual(@as(u32, 0), WinFs.GetFileAttributesW((try WinFs.w(a, try at(a, base, "secret"))).ptr) & 0x7);
    // The junctions are still there.
    try std.testing.expect(WinFs.GetFileAttributesW((try WinFs.w(a, try at(a, root, "win"))).ptr) & 0x400 != 0);
    try std.testing.expect(WinFs.GetFileAttributesW((try WinFs.w(a, try at(a, root, "out"))).ptr) & 0x400 != 0);
    // Work inside the root still runs.
    for ([_][2][]const u8{
        .{ "set f [open sub/a.txt w]; puts $f ok; close $f; set f [open sub/a.txt]; set x [gets $f]; close $f; set x", "ok" },
        // Two lines with the crlf of Windows: ok and more, 10 bytes.
        .{ "set f [open sub/a.txt a]; puts $f more; close $f; file size sub/a.txt", "10" },
        .{ "set f [open sub/a.txt r+]; seek $f 4; set x [gets $f]; close $f; set x", "more" },
        .{ "set f [open sub/a.txt w]; close $f; file size sub/a.txt", "0" },
        .{ "file rename sub/a.txt sub/b.txt; list [file exists sub/a.txt] [file exists sub/b.txt]", "0 1" },
        .{ "file copy sub/b.txt sub/c.txt; file isfile sub/c.txt", "1" },
        .{ "file mkdir sub/d/e; file isdirectory sub/d/e", "1" },
        .{ "lsort [glob -directory sub -tails *]", "b.txt c.txt d up" },
        .{ "file type out", "link" },
        .{ "file delete -force sub/d sub/b.txt sub/c.txt; file exists sub/d", "0" },
        .{ "set f [open a~1.txt w]; close $f; set x [file exists a~1.txt]; file delete a~1.txt; set x", "1" },
        .{ "set f [open sub/t.txt w]; close $f; list [file mtime sub/t.txt 1700000000] [file mtime sub/t.txt] [file atime sub/t.txt 1600000000]", "1700000000 1700000000 1600000000" },
        .{ "file attributes sub/t.txt -hidden 1 -readonly 1; set x [list [file attributes sub/t.txt -hidden] [file attributes sub/t.txt -readonly]]; file attributes sub/t.txt -readonly 0; file delete sub/t.txt; set x", "1 1" },
        .{ "file mkdir sub/k; cd sub/k; set f [open here w]; close $f; cd /; set x [file exists sub/k/here]; file delete -force sub/k; set x", "1" },
    }) |case| {
        try std.testing.expectEqualStrings(case[1], try it.str(try it.eval(case[0])));
    }
    // With the rules of Windows the drive of the root names the root.
    tcl.fsroot.setWindowsPaths(&it, true);
    for ([_][2][]const u8{
        .{ "set f [open @d:/sub/w.txt w]; puts $f ok; close $f; file size {sub\\w.txt}", "4" },
        .{ "set f [open {sub. /w2. . } w]; close $f; set x [list [file exists sub/w2] [glob -directory sub -tails w2*]]; file delete {sub/w2 .}; lappend x [file exists sub/w2]", "1 w2 0" },
        .{ "list [file exists @d:/sub/w.txt] [file exists //?/@d:/sub/w.txt] [file exists @o:sub/w.txt] [file exists /sub/w.txt]", "1 1 1 1" },
        .{ "cd @d:/sub; set x [file exists @d:w.txt]; cd /; file delete @d:/sub/w.txt; set x", "1" },
        .{ "cd sub; set x [list [pwd] [file normalize ../sub] [file normalize {\\..\\x}]]; cd /; lappend x [pwd]", "@d:/sub @d:/sub @d:/x @d:/" },
        .{ "list [file pathtype @d:/a] [file pathtype /a] [file pathtype @o:a] [file pathtype a]", "absolute volumerelative volumerelative relative" },
        .{ "join [list [file nativename @d:/a/b] [file separator] [file volumes]] ,", "@d:\\a\\b,\\,@d:/" },
        .{ "list [file join @d:/ a b] [file split @d:/a/b] [file dirname @d:/a] [glob -directory @d:/ su*]", "@d:/a/b {@d:/ a b} @d:/ @d:/sub" },
        .{ "list [file pathtype com1] [file pathtype NUL:] [file pathtype null] [file normalize cOm1:] [file normalize ///sub]", "absolute absolute relative COM1 @d:/sub" },
        .{ "list [file normalize //?/@o:/sub/../sub] [file attributes / -hidden] [file attributes @d:/ -system] [catch {file attributes / -hidden 1}]", "//?/@o:/sub 0 0 1" },
    }) |case| {
        const script = try subst(a, case[0], std.ascii.toLower(d), d);
        const got = it.eval(script) catch |e| {
            std.debug.print("{s}: {s}\n", .{ script, try it.str(it.result) });
            return e;
        };
        try std.testing.expectEqualStrings(try subst(a, case[1], std.ascii.toLower(d), d), try it.str(got));
    }
    tcl.fsroot.setWindowsPaths(&it, false);
    // As with `unlinkat`, a delete must match the kind of the object.
    _ = try it.eval("file mkdir sub/kind; set f [open sub/plain w]; close $f");
    const folder = (try tcl.fsroot.parentOf(&it, "sub/kind")).ok;
    defer tcl.sys.close(folder.fd);
    try std.testing.expectEqual(tcl.sys.Errno.ISDIR, tcl.fsroot.removeAt(folder, false).?);
    const plain = (try tcl.fsroot.parentOf(&it, "sub/plain")).ok;
    defer tcl.sys.close(plain.fd);
    try std.testing.expectEqual(tcl.sys.Errno.NOTDIR, tcl.fsroot.removeAt(plain, true).?);
    try std.testing.expectEqualStrings("1 1", try it.str(try it.eval("list [file isdirectory sub/kind] [file isfile sub/plain]")));
    try std.testing.expect(tcl.fsroot.removeAt(folder, true) == null);
    try std.testing.expect(tcl.fsroot.removeAt(plain, false) == null);
    try std.testing.expectEqualStrings("0 0", try it.str(try it.eval("list [file exists sub/kind] [file exists sub/plain]")));
    // A name that only starts like a metafile is a plain name.
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("set f [open {$MFT.txt} w]; close $f; set x [file exists {$MFT.txt}]; file delete {$MFT.txt}; set x")));
    // A child interpreter has the same jail.
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("interp create kid; set x [kid eval {catch {open ../secret}}]; interp delete kid; set x")));
    // The test files go away. The junctions go first, so no delete walks them.
    _ = WinFs.RemoveDirectoryW((try WinFs.w(a, try at(a, root, "out"))).ptr);
    _ = WinFs.RemoveDirectoryW((try WinFs.w(a, try at(a, root, "sub\\up"))).ptr);
    _ = WinFs.RemoveDirectoryW((try WinFs.w(a, try at(a, root, "win"))).ptr);
    _ = WinFs.DeleteFileW((try WinFs.w(a, long_name)).ptr);
    _ = WinFs.RemoveDirectoryW((try WinFs.w(a, try at(a, root, "sub"))).ptr);
    _ = WinFs.DeleteFileW((try WinFs.w(a, try at(a, base, "secret"))).ptr);
}

test "glob keeps the slash after a folder named a: off Windows (#2612)" {
    if (!tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    const linux = tcl.sys.os;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const base: i32 = tmp.dir.handle;
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.mkdirat(base, "root", 0o777)));
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.mkdirat(base, "root/a:", 0o777)));
    const f = linux.openat(base, "root/a:/x", .{ .ACCMODE = .WRONLY, .CREAT = true }, 0o666);
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(f));
    _ = linux.close(@intCast(f));
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const rc = if (@import("builtin").os.tag == .macos)
        linux.openat(base, "root", .{ .DIRECTORY = true, .CLOEXEC = true }, 0)
    else
        linux.openat(base, "root", .{ .DIRECTORY = true, .PATH = true, .CLOEXEC = true }, 0);
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(rc));
    it.fs.fd = @intCast(rc);
    try it.allow(@backingInt(tcl.interp.Capability.file));
    // On Linux and macOS `a:` is a name of a folder, with no drive, as
    // tclsh 9.1 gives it.
    try std.testing.expectEqualStrings("a:/x a:/x", try it.str(try it.eval("list [glob a:/*] [glob -directory a: *]")));
}

test "a command pipe writes the line end of Windows, as in Tcl (#2619)" {
    if (!tcl.proc.supported or @import("builtin").os.tag != .windows) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.exec) | @backingInt(tcl.interp.Capability.channels));
    try std.testing.expectEqualStrings("{auto crlf} crlf", try it.str(try it.eval(
        \\set f [open |[list cmd.exe /c exit] r+]; set g [open |[list cmd.exe /c exit] w]
        \\set r [list [fconfigure $f -translation] [fconfigure $g -translation]]
        \\close $f; close $g; set r
    )));
}

test "drive paths in a root with the path rules of Windows (#2612)" {
    const builtin = @import("builtin");
    if (builtin.os.tag != .windows or !tcl.fsroot.supported) return error.SkipZigTest;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    _ = WinFs.CreateDirectoryW((try WinFs.w(a, ".zig-cache")).ptr, null);
    _ = WinFs.CreateDirectoryW((try WinFs.w(a, ".zig-cache\\tmp")).ptr, null);
    var full: [1024]u16 = undefined;
    const name = try std.fmt.allocPrint(a, ".zig-cache\\tmp\\ztcl-drive-{d}-{d}", .{ WinFs.GetCurrentProcessId(), WinFs.GetTickCount64() });
    const n = WinFs.GetFullPathNameW((try WinFs.w(a, name)).ptr, full.len, &full, null);
    try std.testing.expect(n > 0 and n < full.len);
    const root = try std.unicode.utf16LeToUtf8Alloc(a, full[0..n]);
    try std.testing.expect(WinFs.CreateDirectoryW((try WinFs.w(a, root)).ptr, null) != 0);
    const sub = try std.fmt.allocPrint(a, "{s}\\sub", .{root});
    try std.testing.expect(WinFs.CreateDirectoryW((try WinFs.w(a, sub)).ptr, null) != 0);
    const file = try std.fmt.allocPrint(a, "{s}\\z1.c", .{sub});
    try WinFs.writeNew(a, file, "");
    defer {
        _ = WinFs.DeleteFileW((WinFs.w(a, file) catch unreachable).ptr);
        _ = WinFs.RemoveDirectoryW((WinFs.w(a, sub) catch unreachable).ptr);
        _ = WinFs.RemoveDirectoryW((WinFs.w(a, root) catch unreachable).ptr);
    }
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try tcl.fsroot.setRoot(&it, root);
    try it.setTclVersion(.v9_1);
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file) | @backingInt(tcl.interp.Capability.env));
    const d = it.fs.drive;
    try std.testing.expect(d != 0);
    const other: u8 = if (d == 'Q') 'R' else 'Q';
    for ([_][2][]const u8{
        // A HOME with the drive of the root is a folder of the root.
        .{ "set env(HOME) @d:/sub; file home", "@d:/sub" },
        .{ "set env(HOME) @d:/sub; glob [file home]/z*", "@d:/sub/z1.c" },
        // A HOME on another drive is outside: the home is the root.
        .{ "set env(HOME) @o:/sub; file home", "@d:/" },
        // A pattern from `/` has the drive of the root.
        .{ "glob /", "@d:/" },
        .{ "glob -types d /*", "@d:/sub" },
        // -path keeps the slash after the drive.
        .{ "cd /sub; set x [glob -path @d:/s *]; cd /; set x", "@d:/sub" },
        .{ "file separator //zipfs:/a", "/" },
        // `c:` counts from the current folder of the drive, an escaped
        // backslash is a separator, and `*` matches a name with a dot
        // first (#2612).
        .{ "cd /sub; set x [list [glob @d:] [glob @d:*] [glob {@d:\\\\*}]]; cd /; set x", "@d: @d:z1.c @d:/sub" },
        .{ "glob {\\\\}", "@d:/" },
        .{ "close [open /sub/.dot w]; set x [lsort [glob -tails -directory /sub *]]; file delete /sub/.dot; set x", ".dot z1.c" },
        .{ "llength [concat [glob @o:*] [glob {@d:\\\\..\\\\..\\\\*}] [glob @o:/*]]", "0" },
        .{ "file separator /a", "\\" },
    }) |c| {
        const script = try subst(a, c[0], other, d);
        const want = try subst(a, c[1], other, d);
        const got = it.eval(script) catch |e| {
            std.debug.print("{s}: {s}\n", .{ script, it.str(it.result) catch "" });
            return e;
        };
        try std.testing.expectEqualStrings(want, try it.str(got));
    }
}

test "with a root, a HOME in the root folder is ~ in the jail" {
    // tclsh finds the folder of HOME, so the host path of the root as
    // HOME names the root (#2431). Each OS.
    var host: tcl.Interp = undefined;
    try host.init(std.testing.allocator);
    defer host.deinit();
    try tcl.fsroot.setHost(&host);
    try host.allow(@backingInt(tcl.interp.Capability.file));
    _ = try host.eval("file mkdir .zig-cache/ztcl-home-root/sub");
    const abs = try host.str(try host.eval("file normalize .zig-cache/ztcl-home-root"));
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v8_6);
    try it.allow(@backingInt(tcl.interp.Capability.file) | @backingInt(tcl.interp.Capability.env));
    try tcl.fsroot.setRoot(&it, abs);
    _ = try it.setVar("::env(HOME)", .{ .str = abs });
    try std.testing.expectEqualStrings("1 1", try it.str(try it.eval("list [file isdirectory ~] [file isdirectory ~/sub]")));
    try std.testing.expectEqualStrings(
        "error copying \"~\" to \"this/file/doesnt/exist\": no such file or directory",
        try it.str(try it.eval("catch {file copy ~ [file join this file doesnt exist]} m; set m")),
    );
    _ = try host.eval("file delete -force .zig-cache/ztcl-home-root");
}

test "cd with no folder goes to $env(HOME) in a root folder (#2383)" {
    if (!tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.file) | @backingInt(cap.env));
    try tcl.fsroot.setRoot(&it, ".");
    try std.testing.expectEqualStrings("/src", try it.str(try it.eval("set env(HOME) /src; cd; pwd")));
}
