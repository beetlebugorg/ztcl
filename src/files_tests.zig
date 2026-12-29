//! Tests of the file commands: `file`, `glob`, `source`, and `open` with
//! its modes.
//!
//! The root folder is in jail_tests.zig, and links are in
//! links_tests.zig.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("ztcl.zig");
const testkit = @import("testkit.zig");
const tmp_base = testkit.tmp_base;
const tmpFolder = testkit.tmpFolder;
const removeFolder = testkit.removeFolder;

test "EISDIR has the text of the Tcl level (#2570)" {
    if (!tcl.proc.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    // The folder `d` of a temp folder of its own: the working folder of
    // the process can be one that another test made, even a mount.
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDir(std.testing.io, "d", .default_dir);
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const linux = tcl.sys.os;
    const rc = if (@import("builtin").os.tag == .macos)
        linux.openat(tmp.dir.handle, ".", .{ .DIRECTORY = true, .CLOEXEC = true }, 0)
    else
        linux.openat(tmp.dir.handle, ".", .{ .DIRECTORY = true, .PATH = true, .CLOEXEC = true }, 0);
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(rc));
    it.fs.fd = @intCast(rc);
    try it.allow(@backingInt(tcl.interp.Capability.file) | @backingInt(tcl.interp.Capability.channels));
    // The end of a directory can be near 2^63, and `read` reserves no
    // buffer of that length: the limit makes such a buffer an error.
    it.mem_limit = 64 << 20;
    errdefer std.debug.print("the last result: {s}\n", .{it.str(it.result) catch "?"});
    const probe = "set f [open d r]; set r [list [catch {read $f} m o] [lindex [dict get $o -errorcode] 2] [regsub {.*: } $m {}]]; close $f; set r";
    try it.setTclVersion(.v8_6);
    try std.testing.expectEqualStrings("1 {illegal operation on a directory} {illegal operation on a directory}", try it.str(try it.eval(probe)));
    try it.setTclVersion(.v9_1);
    try std.testing.expectEqualStrings("1 {is a directory} {is a directory}", try it.str(try it.eval(probe)));
}

/// Makes a fresh folder in /tmp for a test, and an interpreter with
/// `file` in it.
fn fileJail(it: *tcl.Interp, buf: *[64:0]u8, what: []const u8) ![:0]const u8 {
    const linux = tcl.sys.os;
    const root = try std.fmt.bufPrintSentinel(buf, "{s}/ztcl-{s}-{d}", .{ tmp_base, what, linux.getpid() }, 0);
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.mkdirat(linux.AT.FDCWD, root, 0o700)));
    try it.init(std.testing.allocator);
    try tcl.fsroot.setRoot(it, root);
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    return root;
}

/// Deletes the tree of a test and its root folder.
fn fileJailEnd(it: *tcl.Interp, root: [:0]const u8) void {
    const linux = tcl.sys.os;
    it.compute_limit = std.math.maxInt(u64);
    _ = it.eval("foreach f [glob -nocomplain /*] {file delete -force $f}") catch {};
    it.deinit();
    _ = linux.unlinkat(linux.AT.FDCWD, root, linux.AT.REMOVEDIR);
}

test "a delete of a deep tree in a coroutine gives an error and no crash" {
    if (!tcl.coro.supported or !tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var name: [64:0]u8 = undefined;
    var it: tcl.Interp = undefined;
    const root = try fileJail(&it, &name, "deep");
    defer fileJailEnd(&it, root);
    _ = try it.eval("file mkdir /[string repeat d/ 2040]");
    // Before the walk on the heap, a ReleaseSafe build on x86-64 Linux
    // ended with SIGSEGV here: the recursion overflowed the coroutine
    // stack.
    it.compute_limit = 1000;
    const got = it.eval("coroutine c apply {{} {file delete -force /d}}");
    if (got) |_| {} else |_| try std.testing.expectEqualStrings("compute limit reached", try it.str(it.result));
    it.compute_limit = std.math.maxInt(u64);
    _ = try it.eval("coroutine c2 apply {{} {file delete -force /d}}");
    try std.testing.expectEqualStrings("0", try it.str(try it.eval("file exists /d")));
}

test "a walk of a tree opens each folder about one time, and holds few of them" {
    if (!tcl.fsroot.supported or @import("builtin").os.tag == .windows or @import("builtin").os.tag == .wasi) return error.SkipZigTest;
    const Trail = tcl.fsroot.Trail;
    var name: [64:0]u8 = undefined;
    var it: tcl.Interp = undefined;
    const root = try fileJail(&it, &name, "trail");
    defer fileJailEnd(&it, root);
    _ = try it.eval("file mkdir /[string repeat d/ 300]; file mkdir /e/f; close [open /d/d/x w]; close [open /e/f/y w]");
    var deep: [600]u8 = undefined;
    for (&deep, 0..) |*c, i| c.* = if (i % 2 == 0) 'd' else '/';
    var t: Trail = .{ .root = "d" };
    t.begin(&it);
    // Down and up again: each folder is there, and no more than 2 * keep are open.
    var most: usize = 0;
    for ([_]bool{ false, true }) |up| {
        for (0..300) |k| {
            const len = 1 + 2 * (if (up) 299 - k else k);
            const got = try tcl.fsroot.openRel(&it, deep[0..len], .{ .directory = true, .path_only = true }, 0);
            tcl.sys.close(got.fd);
            most = @max(most, t.held);
        }
    }
    try std.testing.expect(most >= Trail.keep and most <= 2 * Trail.keep);
    // The folder that the walk holds stays the same one when somebody puts a
    // link in its place, and a link is never a way down.
    _ = try it.eval("file mkdir /d/d/a/b");
    const held = try tcl.fsroot.openRel(&it, "d/d/a/b", .{ .directory = true, .path_only = true }, 0);
    tcl.sys.close(held.fd);
    const linux = tcl.sys.os;
    const dir: i32 = @intCast(linux.openat(linux.AT.FDCWD, root, .{ .DIRECTORY = true }, 0));
    defer tcl.sys.close(dir);
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.renameat(dir, "d/d/a", dir, "d/d/was")));
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.symlinkat("../../e", dir, "d/d/a")));
    try std.testing.expect(try tcl.fsroot.lstat(&it, "d/d/a/b/y") == .err);
    t.end(&it);
    try std.testing.expectEqual(@as(usize, 0), t.held);
    var t2: Trail = .{ .root = "d" };
    t2.begin(&it);
    defer t2.end(&it);
    try std.testing.expect(try tcl.fsroot.lstat(&it, "d/d/a/f/y") == .err);
    try std.testing.expect(try tcl.fsroot.lstat(&it, "d/d/x") == .ok);
}

test "a copy of a deep tree and of a wide one is the same as its source" {
    if (!tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var name: [64:0]u8 = undefined;
    var it: tcl.Interp = undefined;
    const root = try fileJail(&it, &name, "same");
    defer fileJailEnd(&it, root);
    const script =
        \\proc put {p text} {set f [open $p w]; puts -nonewline $f $text; close $f}
        \\proc tree {top} {
        \\    set out {}
        \\    set todo [list $top]
        \\    while {[llength $todo]} {
        \\        set d [lindex $todo end]; set todo [lrange $todo 0 end-1]
        \\        foreach p [lsort [glob -nocomplain $d/*]] {
        \\            if {[file isdirectory $p]} {lappend todo $p; lappend out [string range $p [string length $top] end]} else {
        \\                set f [open $p]; lappend out [string range $p [string length $top] end] [read $f]; close $f}
        \\        }
        \\    }
        \\    return $out
        \\}
        \\set p /a
        \\for {set i 0} {$i < 150} {incr i} {
        \\    append p /n[expr {$i % 7}]
        \\    file mkdir $p $p/side/x
        \\    put $p/f $i; put $p/side/x/g $i-g
        \\}
        \\file copy /a /b
        \\set same [expr {[tree /a] eq [tree /b]}]
        \\file delete -force /b/n0/n1/n2
        \\lappend same [lsort [glob /b/n0/n1/*]] [file exists $p/f]
        \\file delete -force /a /b
        \\lappend same [glob -nocomplain /*]
    ;
    try std.testing.expectEqualStrings("1 {/b/n0/n1/f /b/n0/n1/side} 1 {}", try it.str(try it.eval(script)));
}

test "a copy of a folder into itself gives an error at once" {
    if (!tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var name: [64:0]u8 = undefined;
    var it: tcl.Interp = undefined;
    const root = try fileJail(&it, &name, "self");
    defer fileJailEnd(&it, root);
    _ = try it.eval("file mkdir /d/e; close [open /d/e/f w]");
    it.compute_limit = 100000;
    for ([_][]const u8{ "file copy /d /d/x", "file copy /d /d/e/x", "file copy -force /d /d", "file copy /d/./e/.. /d/e/x", "cd /d/e; file copy /d x" }) |script| {
        try std.testing.expectError(error.TclError, it.eval(script));
        try std.testing.expect(std.mem.endsWith(u8, try it.str(it.result), "trying to copy a directory into itself"));
        try std.testing.expectEqualStrings("POSIX EINVAL {invalid argument}", try it.str(try it.eval("set ::errorCode")));
    }
    _ = try it.eval("cd /");
    try std.testing.expectEqualStrings("/d/e /d/e/f", try it.str(try it.eval("lsort [concat [glob /d/*] [glob /d/*/*]]")));
}

test "file copy and file delete still work on a deep tree" {
    if (!tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var name: [64:0]u8 = undefined;
    var it: tcl.Interp = undefined;
    const root = try fileJail(&it, &name, "tree");
    defer fileJailEnd(&it, root);
    const script =
        \\set p /a
        \\for {set i 0} {$i < 300} {incr i} {
        \\    append p /n$i
        \\    file mkdir $p
        \\    set f [open $p/f w]; puts -nonewline $f $i; close $f
        \\}
        \\file mkdir /a/n0/empty
        \\file copy /a /b
        \\set f [open [string map {/a/ /b/} $p]/f]; set x [read $f]; close $f
        \\set r [list $x [llength [glob /b/n0/*]]]
        \\file copy -force /a /b
        \\lappend r [file exists /b/a/n0/empty]
        \\file delete -force /a /b
        \\lappend r [glob -nocomplain /*]
    ;
    try std.testing.expectEqualStrings("299 3 1 {}", try it.str(try it.eval(script)));
    try std.testing.expectEqualStrings("1 {error deleting \"/c\": directory not empty}", try it.str(try it.eval("file mkdir /c/d; list [catch {file delete /c} m] $m")));
}

test "file mkdir looks at the parent first, and its errors stay the same (#2649)" {
    if (!tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var name: [64:0]u8 = undefined;
    var it: tcl.Interp = undefined;
    const root = try fileJail(&it, &name, "parent");
    defer fileJailEnd(&it, root);
    const script =
        \\file mkdir /x/y; close [open /x/f w]; file mkdir /x/y /x/y/z/ /q /x/n/m
        \\set r [lsort [concat [glob /*] [glob /x/*] [glob /x/n/*] [glob /x/y/*]]]
        \\foreach p {/x/f /x/f/g /x/f/g/h} {lappend r [catch {file mkdir $p} m] $m}
        \\set r
    ;
    try std.testing.expectEqualStrings("/q /x /x/f /x/n /x/n/m /x/y /x/y/z 1 {can't create directory \"/x/f\": file already exists} 1 {can't create directory \"/x/f/g\": file already exists} 1 {can't create directory \"/x/f/g/h\": file already exists}", try it.str(try it.eval(script)));
}

test "the tree walk has a depth limit" {
    if (!tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var name: [64:0]u8 = undefined;
    var it: tcl.Interp = undefined;
    const root = try fileJail(&it, &name, "depth");
    defer fileJailEnd(&it, root);
    const keep = tcl.filecmd.tree_depth_limit;
    tcl.filecmd.tree_depth_limit = 50;
    defer tcl.filecmd.tree_depth_limit = keep;
    _ = try it.eval("file mkdir /[string repeat d/ 60]");
    try std.testing.expectEqualStrings("1 {error deleting \"/d\": the tree is deeper than 50 levels} {ZTCL TREE DEPTH}", try it.str(try it.eval("list [catch {file delete -force /d} m] $m $::errorCode")));
    try std.testing.expectEqualStrings("1 {error copying \"/d\": the tree is deeper than 50 levels}", try it.str(try it.eval("list [catch {file copy /d /e} m] $m")));
    tcl.filecmd.tree_depth_limit = keep;
}

test "on Windows in host mode, open and the redirections of exec give NUL the null device" {
    if (@import("builtin").os.tag != .windows) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.exec));
    try tcl.fsroot.setHost(&it);
    try std.testing.expectEqualStrings("{} 1", try it.str(try it.eval("set f [open NUL w]; puts $f x; close $f; set f [open nul r]; set r [list [read $f] [eof $f]]; close $f; set r")));
    try std.testing.expectEqualStrings("", try it.str(try it.eval("exec cmd /c echo x >NUL 2>NUL")));
}

test "file in host mode on Windows: the separator, the native names, the drives, and the file system of the host" {
    if (@import("builtin").os.tag != .windows) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.file));
    try tcl.fsroot.setHost(&it);
    try std.testing.expectEqualStrings("absolute volumerelative", try it.str(try it.eval("list [file pathtype C:/a] [file pathtype /a]")));
    try std.testing.expectEqualStrings("1 1", try it.str(try it.eval("list [expr {[file separator] eq \"\\\\\"}] [expr {[file nativename C:/a/b] eq \"C:\\\\a\\\\b\"}]")));
    // The drive of the current folder is one of the drives, and it has a
    // file system with a name.
    const drive = try it.str(try it.eval("string range [pwd] 0 2"));
    const vols = try it.str(try it.eval("file volumes"));
    try std.testing.expect(std.mem.indexOf(u8, vols, drive) != null);
    const sys = try it.str(try it.eval("file system [pwd]"));
    try std.testing.expect(std.mem.startsWith(u8, sys, "native ") and !std.mem.eql(u8, sys, "native root"));
    // In a root the drive is the drive of the real root folder, with the
    // path rules of Windows, and `/` with the paths of POSIX.
    try tcl.fsroot.setRoot(&it, ".");
    const want = try std.fmt.allocPrint(std.testing.allocator, "\\,{c}:/,a\\b,native root", .{it.fs.drive});
    defer std.testing.allocator.free(want);
    try std.testing.expectEqualStrings(want, try it.str(try it.eval("join [list [file separator] [file volumes] [file nativename a/b] [file system a]] ,")));
    tcl.fsroot.setWindowsPaths(&it, false);
    try std.testing.expectEqualStrings("/ / a/b {native root}", try it.str(try it.eval("list [file separator] [file volumes] [file nativename a/b] [file system a]")));
}

test "file split and file join on Windows: a name with a drive inside a path (fileName-18.1)" {
    if (@import("builtin").os.tag != .windows) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.file));
    try tcl.fsroot.setHost(&it);
    try std.testing.expectEqualStrings("{c:/ ./c:d} c:/c:d", try it.str(try it.eval("set x [file split c:/c:d]; list $x [file join {*}$x]")));
    try std.testing.expectEqualStrings("{a ./c:d e} a/c:d/e c:/c:d/e c:d c:d", try it.str(try it.eval("list [file split a/c:d/e] [file join a ./c:d e] [file join c:/ ./c:d/e] [file join c:d] [file join c: d]")));
}

test "glob -types hidden on Windows: the hidden flag of the file, and no dot rule (filename-12.1.4)" {
    if (@import("builtin").os.tag != .windows) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    try tcl.fsroot.setRoot(&it, ".zig-cache");
    _ = try it.eval("file delete -force hid; file mkdir hid; close [open hid/a w]; close [open hid/.b w]; close [open hid/c w]; file attributes hid/c -hidden 1");
    defer _ = it.eval("file attributes hid/c -hidden 0; file delete -force hid") catch {};
    try std.testing.expectEqualStrings("c {}", try it.str(try it.eval("list [glob -nocomplain -tails -types hidden -directory hid *] [glob -nocomplain -types hidden {}]")));
}

test "file extension and file rootname of names with dots, as in tclsh" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.file));
    try tcl.fsroot.setRoot(&it, ".");
    try std.testing.expectEqualStrings(".hidden .hidden .b . . . {} .x", try it.str(try it.eval("lmap p {.hidden a/.hidden .a.b .. . foo. a.b/c /.x} {file extension $p}")));
    try std.testing.expectEqualStrings("{} a/ .a . {} foo a.b/c /", try it.str(try it.eval("lmap p {.hidden a/.hidden .a.b .. . foo. a.b/c /.x} {file rootname $p}")));
}

test "file copy and file rename to a file that exists give the message of tclsh" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    try tcl.fsroot.setRoot(&it, ".zig-cache");
    _ = try it.eval("file delete -force cp; file mkdir cp/d/n.txt; close [open cp/n.txt w]; file copy cp/n.txt cp/m.txt");
    defer _ = it.eval("file delete -force cp") catch {};
    const cases = [_][2][]const u8{
        .{ "file copy cp/n.txt cp/m.txt", "error copying \"cp/n.txt\" to \"cp/m.txt\": file already exists" },
        .{ "file rename cp/n.txt cp/m.txt", "error renaming \"cp/n.txt\" to \"cp/m.txt\": file already exists" },
        .{ "file copy cp/n.txt cp/d", "error copying \"cp/n.txt\" to \"cp/d/n.txt\": file already exists" },
        .{ "file copy cp/n.txt cp/d/", "error copying \"cp/n.txt\" to \"cp/d/n.txt\": file already exists" },
    };
    for (cases) |c| {
        try std.testing.expectError(error.TclError, it.eval(c[0]));
        try std.testing.expectEqualStrings(c[1], try it.str(it.result));
        try std.testing.expectEqualStrings("POSIX EEXIST {file already exists}", try it.str(it.err.code));
    }
}

test "file separator, system, volumes, and tempfile check the count of their arguments" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    try tcl.fsroot.setRoot(&it, ".zig-cache");
    // The paths of POSIX, on each host: the jail test of Windows has the
    // forms of the path rules of Windows.
    tcl.fsroot.setWindowsPaths(&it, false);
    const cases = [_][2][]const u8{
        .{ "file separator a b", "wrong # args: should be \"file separator ?name?\"" },
        .{ "file system a b c d", "wrong # args: should be \"file system name\"" },
        .{ "file volumes a", "wrong # args: should be \"file volumes\"" },
        .{ "file tempfile a b c", "wrong # args: should be \"file tempfile ?nameVar? ?template?\"" },
    };
    for (cases) |c| {
        try std.testing.expectError(error.TclError, it.eval(c[0]));
        try std.testing.expectEqualStrings(c[1], try it.str(it.result));
        try std.testing.expectEqualStrings("TCL WRONGARGS", try it.str(it.err.code));
    }
    try std.testing.expectEqualStrings("/ /", try it.str(try it.eval("list [file separator] [file separator a]")));
}

test "file stat with no variable: an error in Tcl 8.6, a dictionary in Tcl 9.1" {
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{ "{wrong # args: should be \"file stat name varName\"} {TCL WRONGARGS}", "{could not read \"nope.txt\": no such file or directory} {POSIX ENOENT {no such file or directory}}" }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try it.allow(@backingInt(tcl.interp.Capability.file));
        try tcl.fsroot.setRoot(&it, ".");
        try std.testing.expectEqualStrings(want, try it.str(try it.eval("catch {file stat nope.txt} m o; list $m [dict get $o -errorcode]")));
    }
}

test "chan configure -stat: the data of an open file in Tcl 9.1, an unknown option in Tcl 8.6" {
    const script =
        \\set f [open ztcl-chan-stat.txt w]
        \\fconfigure $f -buffering none
        \\puts -nonewline $f abc
        \\set r [list [catch {fconfigure $f -stat} d]]
        \\if {![lindex $r 0]} {lappend r [dict keys $d] [dict get $d size] [dict get $d type] [dict get [chan configure $f -st] size] [lsearch [fconfigure $f] -stat]}
        \\lappend r [catch {fconfigure $f -nope} m] $m [catch {fconfigure $f -stat 1} m] $m
        \\close $f
        \\file delete ztcl-chan-stat.txt
        \\set r
    ;
    const tail = " 1 {bad option \"-stat\": should be one of -blocking, -buffering, -buffersize, -encoding, -eofchar, -profile, or -translation}";
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "1 1 {bad option \"-nope\": should be one of -blocking, -buffering, -buffersize, -encoding, -eofchar, or -translation} 1 {bad option \"-stat\": should be one of -blocking, -buffering, -buffersize, -encoding, -eofchar, or -translation}",
        "0 {dev ino nlink uid gid size atime mtime ctime mode type} 3 file 3 -1 1 {bad option \"-nope\": should be one of -blocking, -buffering, -buffersize, -encoding, -eofchar, -profile, -translation, or -stat}" ++ tail,
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
        try tcl.fsroot.setRoot(&it, ".");
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "open reads a mode with a leading 0 as octal (#2599)" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    const script =
        \\set r {}
        \\foreach v {0600 0o600 384 0x180 { 0600 } 00600 06_00 +0600 0700 08 0800 0600.0 rw {06 00} 040000000600} {
        \\    if {[catch {close [open m.txt w $v]} m o]} {lappend r [lindex [dict get $o -errorcode] 1]} else {
        \\        lappend r [format %o [expr {[file attributes m.txt -permissions] & 0o0700}]]
        \\        file delete m.txt
        \\    }
        \\}
        \\join $r
    ;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "600 600 600 600 600 600 VALUE 600 700 VALUE VALUE VALUE VALUE VALUE IOVERFLOW",
        "600 600 600 600 600 600 600 100 700 0 400 VALUE VALUE VALUE IOVERFLOW",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.allow(@backingInt(tcl.interp.Capability.file) | @backingInt(tcl.interp.Capability.channels));
        var tmp = std.testing.tmpDir(.{});
        defer tmp.cleanup();
        try tcl.fsroot.setRoot(&it, try std.fmt.allocPrint(it.alloc(), ".zig-cache/tmp/{s}", .{tmp.sub_path}));
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

/// Gives a folder of a test the group of the user. macOS gives a new file
/// the group of its folder, such as `wheel` below /private/tmp, and drops
/// the set-group-ID bit of a file whose group the user is not in.
fn ownGroup(dir: []const u8) !void {
    if (comptime !@import("builtin").os.tag.isDarwin()) return;
    const c = struct {
        extern "c" fn chown(path: [*:0]const u8, uid: u32, gid: u32) c_int;
        extern "c" fn getegid() u32;
    };
    var name: [256]u8 = undefined;
    const z = try std.fmt.bufPrintSentinel(&name, "{s}", .{dir}, 0);
    try std.testing.expectEqual(0, c.chown(z.ptr, std.math.maxInt(u32), c.getegid()));
}

test "file attributes reads each form of a mode (#2599)" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    const script =
        \\set r {}
        \\close [open p.txt w]
        \\foreach v {0600 0o600 600 0x180 08 0800 { 0600 } +0600 -0600 0b110 06_00 0_600 0d384 -1 0xffffffffffffffff 18446744073709551616 040000000600 {} 1e2 rw rwsr-Sr-T rwxr-xr-s u=s g= o+t a= u+x, ,u+x u+x-w u+} {
        \\    file attributes p.txt -permissions 07644
        \\    if {[catch {file attributes p.txt -permissions $v} m o]} {lappend r [lindex [dict get $o -errorcode] 2]} else {
        \\        lappend r [format %o [file attributes p.txt -permissions]]
        \\    }
        \\}
        \\file delete p.txt
        \\join $r
    ;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "600 600 1130 600 PERMISSION PERMISSION 600 600 7200 6 PERMISSION PERMISSION PERMISSION 7777 7777 PERMISSION 600 7644 PERMISSION PERMISSION 7744 PERMISSION 7044 5604 7644 0 7744 PERMISSION PERMISSION 7644",
        "600 600 1130 600 10 1440 600 1130 6650 6 600 1130 600 7777 PERMISSION PERMISSION 600 7644 PERMISSION PERMISSION 7744 PERMISSION 7044 5604 7644 0 7744 PERMISSION PERMISSION 7644",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.allow(@backingInt(tcl.interp.Capability.file) | @backingInt(tcl.interp.Capability.channels));
        var tmp = std.testing.tmpDir(.{});
        defer tmp.cleanup();
        const dir = try std.fmt.allocPrint(it.alloc(), ".zig-cache/tmp/{s}", .{tmp.sub_path});
        try ownGroup(dir);
        try tcl.fsroot.setRoot(&it, dir);
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "open keeps the set-user-ID and sticky bits only in host mode (#2599)" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    // An `open` of macOS drops both bits, and Tcl gives 700 and 600 there too.
    const kept = if (@import("builtin").os.tag.isDarwin()) "700 600" else "4700 1600";
    for ([_]bool{ true, false }, [_][]const u8{ kept, "700 600" }) |host, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(.v9_1);
        try it.allow(@backingInt(tcl.interp.Capability.file) | @backingInt(tcl.interp.Capability.channels));
        var tmp = std.testing.tmpDir(.{});
        defer tmp.cleanup();
        const dir = try std.fmt.allocPrint(it.alloc(), ".zig-cache/tmp/{s}", .{tmp.sub_path});
        try ownGroup(dir);
        if (host) try tcl.fsroot.setHost(&it) else try tcl.fsroot.setRoot(&it, dir);
        try it.setVar("d", .{ .str = if (host) dir else "." });
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(
            \\set r {}
            \\foreach {n v} {a 04700 b 0o1600} {
            \\    close [open $d/$n w $v]
            \\    lappend r [format %o [expr {[file attributes $d/$n -permissions] & 0o7700}]]
            \\}
            \\set r
        )));
    }
}

test "a permission string can end with a who and no operator (#2599)" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    const script =
        \\set r {}
        \\close [open p.txt w]
        \\foreach v {u ug ugoa u+x,g g-r,u =,u u=,o u, ,u a,g u+x,,g ux u:x} {
        \\    file attributes p.txt -permissions 07644
        \\    if {[catch {file attributes p.txt -permissions $v} m o]} {lappend r [lindex [dict get $o -errorcode] 2]} else {
        \\        lappend r [format %o [file attributes p.txt -permissions]]
        \\    }
        \\}
        \\file delete p.txt
        \\join $r
    ;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }, [_][]const u8{
        "7644 7644 7644 7744 7604 0 3044 PERMISSION PERMISSION PERMISSION PERMISSION PERMISSION PERMISSION",
        "7644 7644 7644 7744 7604 0 3044 PERMISSION PERMISSION PERMISSION PERMISSION PERMISSION PERMISSION",
    }) |v, want| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.allow(@backingInt(tcl.interp.Capability.file) | @backingInt(tcl.interp.Capability.channels));
        var tmp = std.testing.tmpDir(.{});
        defer tmp.cleanup();
        const dir = try std.fmt.allocPrint(it.alloc(), ".zig-cache/tmp/{s}", .{tmp.sub_path});
        try ownGroup(dir);
        try tcl.fsroot.setRoot(&it, dir);
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    }
}

test "file commands with no root folder give errors and keep running" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.file));
    // The embedder gave no root folder: fs.fd is -1.
    try std.testing.expect(it.fs.fd < 0);
    // Each platform gives its own answer or error; none panics, and the
    // interp runs the next command.
    const r = try it.eval(
        \\foreach s {{file exists /w/a.txt} {file isdirectory /w} {file stat /w/a.txt s} {file attributes /}} {catch $s}
        \\set ok 1
    );
    try std.testing.expectEqualStrings("1", try it.str(r));
    // On Windows a path with no root folder is a path out of the root.
    if (@import("builtin").os.tag == .windows) {
        const w = try it.eval("list [file exists /w/a.txt] [file isdirectory /w]");
        try std.testing.expectEqualStrings("0 0", try it.str(w));
    }
}

test "on Windows glob ignores case and file normalize gives the case on the disk" {
    if (@import("builtin").os.tag != .windows or !tcl.fsroot.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    // The root is a folder of this run alone. unit, unit-gc, and
    // unit-nojit of ./dev check run at once, and the lander links
    // .zig-cache to a cache outside the worktree, so a path under a root
    // at "." can lead out of the root.
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tcl.fsroot.setRoot(&it, try std.fmt.allocPrint(it.alloc(), ".zig-cache/tmp/{s}", .{tmp.sub_path}));
    // With each path rule: the file system ignores case under both.
    for ([_]bool{ false, true }) |rules| {
        tcl.fsroot.setWindowsPaths(&it, rules);
        try it.setVar("base", .{ .str = "ztcl-case" });
        const r = try it.str(try it.eval(try testkit.own(it.alloc(),
            \\file mkdir $base/MixedCase.Dir
            \\close [open $base/MixedCase.Dir/Qxyz.Txt w]
            \\set d [file normalize $base]
            \\set r [list [glob -tails -directory $d/mixedcase.dir QX*] [glob -tails -directory $d/MIXEDCASE.DIR qx*]]
            \\foreach f {mixedcase.dir/QXYZ.TXT MIXEDCASE.DIR/qxyz.txt/x MixedCase.Dir/no/QXYZ.TXT} {lappend r [string range [file normalize $d/$f] [string length $d] end]}
            \\file delete -force $base
            \\set r
        )));
        try std.testing.expectEqualStrings("Qxyz.Txt Qxyz.Txt /MixedCase.Dir/Qxyz.Txt /MixedCase.Dir/Qxyz.Txt/x /MixedCase.Dir/no/QXYZ.TXT", r);
    }
}

test "file normalize on Windows gives the long name of a short name, as tclsh (#2612)" {
    if (@import("builtin").os.tag != .windows or !tcl.fsroot.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.file));
    try tcl.fsroot.setHost(&it);
    // A volume with no short names has no PROGRA~1.
    if (!std.mem.eql(u8, try it.str(try it.eval("file isdirectory C:/PROGRA~1")), "1")) return error.SkipZigTest;
    try std.testing.expectEqualStrings("{C:/Program Files} {C:/Program Files/no/SUCH~1}", try it.str(try it.eval(
        \\list [file normalize C:/PROGRA~1] [file normalize {C:\progra~1\no\SUCH~1}]
    )));
}

test "file normalize in a root on Windows gives the long name, and an open of the short name stays refused (#2612)" {
    if (@import("builtin").os.tag != .windows or !tcl.fsroot.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tcl.fsroot.setRoot(&it, try std.fmt.allocPrint(it.alloc(), ".zig-cache/tmp/{s}", .{tmp.sub_path}));
    _ = try it.eval(
        \\file mkdir LongFolderOfTheTest
        \\close [open LongFolderOfTheTest/a.txt w]
    );
    // A volume with no short names, as a Dev Drive, gives the short name
    // back as it is.
    const n = try it.str(try it.eval("file tail [file normalize LONGFO~1]"));
    if (!std.mem.eql(u8, n, "LongFolderOfTheTest")) return error.SkipZigTest;
    try std.testing.expectEqualStrings("LongFolderOfTheTest/a.txt 1 0", try it.str(try it.eval(
        \\set d [file normalize LONGFO~1/a.txt]
        \\list [join [lrange [file split $d] end-1 end] /] [catch {open LONGFO~1/a.txt}] [catch {close [open LongFolderOfTheTest/a.txt]}]
    )));
}

test "glob on Windows: a folder that ends in a backslash gets no slash more (filename-16.18.2)" {
    if (@import("builtin").os.tag != .windows or !tcl.fsroot.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.file));
    try tcl.fsroot.setHost(&it);
    try std.testing.expectEqualStrings("{C:\\Windows} Windows C:/Windows", try it.str(try it.eval(
        \\list [lindex [glob -dir "C:\\" Windows] 0] [lindex [glob -dir "C:\\" -tails Windows] 0] [lindex [glob -dir C:/ Windows] 0]
    )));
}

test "file tildeexpand on Windows: a backslash ends the name of the user (fCmd-32.15)" {
    if (@import("builtin").os.tag != .windows) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    try it.allow(@backingInt(tcl.interp.Capability.file));
    try tcl.fsroot.setRoot(&it, ".zig-cache");
    // The home folder of a root is the drive of the root: D: on
    // the runners of GitHub.
    try std.testing.expectEqualStrings("1 1 1", try it.str(try it.eval("set h [file home]; list [regexp {^[A-Za-z]:/$} $h] [string equal [file tildeexpand {~\\a}] ${h}a] [string equal [file tildeexpand ~/a] ${h}a]")));
}

test "file home, file tildeexpand, and file tempdir of Tcl 9.1 in the root folder" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    try it.allow(@backingInt(tcl.interp.Capability.file));
    try tcl.fsroot.setRoot(&it, ".zig-cache");
    // The paths of POSIX, on each host: the jail test of Windows has the
    // forms of the path rules of Windows.
    tcl.fsroot.setWindowsPaths(&it, false);
    try std.testing.expectEqualStrings("/ /a/b a/~", try it.str(try it.eval("list [file home] [file tildeexpand ~/a/b] [file tildeexpand a/~]")));
    try std.testing.expectError(error.TclError, it.eval("file home nosuchuserx"));
    try std.testing.expectEqualStrings("user \"nosuchuserx\" doesn't exist", try it.str(it.result));
    try std.testing.expectEqualStrings("TCL VALUE PATH NOUSER", try it.str(it.err.code));
    try std.testing.expectEqualStrings("1 1 1", try it.str(try it.eval("set d [file tempdir]; set r [list [file isdirectory $d] [string match /tmp/tcl_?????? $d] [string match /tmp/x_?????? [set e [file tempdir x]]]]; file delete $d $e; set r")));
    try it.setTclVersion(.v8_6);
    try std.testing.expectError(error.TclError, it.eval("file home"));
    try std.testing.expect(std.mem.startsWith(u8, try it.str(it.result), "unknown or ambiguous subcommand \"home\""));
}

test "readFile, writeFile, and foreachLine exist in 9.1 only, and read and write a file" {
    if (!tcl.fsroot.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    try tcl.fsroot.setRoot(&it, ".zig-cache");
    try it.setTclVersion(.v9_1);
    const cases = [_][2][]const u8{
        .{ "lsort [info commands *File*]", "readFile writeFile" },
        // A new name of the command works too.
        .{ "rename readFile slurp; writeFile tip670.txt x; set r [slurp tip670.txt]; rename slurp readFile; set r", "x" },
        .{ "writeFile tip670.txt \"one\\ntwo\\n\"", "" },
        .{ "readFile tip670.txt", "one\ntwo\n" },
        .{ "readFile tip670.txt t", "one\ntwo\n" },
        .{ "set out {}; foreachLine line tip670.txt {lappend out <$line>}; set out", "<one> <two>" },
        // break ends the loop, continue goes to the next line, and the
        // variable is a variable of the caller.
        .{ "set out {}; foreachLine l tip670.txt {if {$l eq \"one\"} continue; lappend out $l; break}; list $out $l", "two two" },
        .{ "proc p {} {foreachLine x tip670.txt {append r $x}; set r}; p", "onetwo" },
        .{ "proc p {} {foreachLine x tip670.txt {return $x}; return none}; p", "one" },
        // The binary mode writes and reads the bytes with no translation.
        .{ "writeFile tip670.bin binary \\x00\\xff\\r\\n; binary scan [readFile tip670.bin b] H* h; set h", "00ff0d0a" },
        .{ "writeFile tip670.txt text x; readFile tip670.txt", "x" },
        .{ "catch {readFile tip670.txt bogus} m o; list $m [dict get $o -errorcode]", "{bad mode \"bogus\": must be binary or text} {TCL LOOKUP MODE bogus}" },
        .{ "catch {writeFile tip670.txt x y} m; set m", "bad mode \"x\": must be binary or text" },
        .{ "catch {readFile tip670.txt {}} m; set m", "ambiguous mode \"\": must be binary or text" },
        .{ "catch {readFile} m; set m", "wrong # args: should be \"readFile filename ?mode?\"" },
        .{ "catch {writeFile a} m o; list $m [dict get $o -errorcode]", "{wrong # args: should be \"writeFile filename ?mode? data\"} {TCL WRONGARGS}" },
        .{ "catch {foreachLine a b} m; set m", "wrong # args: should be \"foreachLine varName filename body\"" },
        .{ "catch {readFile tip670-none.txt} m; string match {couldn't open \"tip670-none.txt\": *} $m", "1" },
        // An error of the body closes the file: each channel is gone.
        .{ "set before [chan names]; catch {foreachLine l tip670.txt {error boom}} m; list $m [expr {[chan names] eq $before}]", "boom 1" },
        .{ "file delete tip670.txt tip670.bin", "" },
    };
    for (cases) |c| {
        const got = it.str(it.eval(c[0]) catch |e| {
            std.debug.print("{s}: {s}: {s}\n", .{ c[0], @errorName(e), it.str(it.result) catch "" });
            return e;
        }) catch "";
        try std.testing.expectEqualStrings(c[1], got);
    }
    // 8.6 has no such command, and a proc of the script stays.
    _ = try it.eval("proc writeFile {args} {return mine}");
    try it.setTclVersion(.v8_6);
    try std.testing.expectEqualStrings("writeFile", try it.str(try it.eval("lsort [info commands *File*]")));
    try std.testing.expectEqualStrings("", try it.str(try it.eval("info commands foreachLine")));
    try it.setTclVersion(.v9_1);
    try std.testing.expectEqualStrings("mine readFile", try it.str(try it.eval("list [writeFile] [info commands readFile]")));
}

test "file rename and file copy do not put a folder over a file, or a file over a folder, as tclsh 8.6 (#244)" {
    if (!tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var name: [64:0]u8 = undefined;
    const root = try tmpFolder(&name, "overwrite");
    defer removeFolder(root);
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try tcl.fsroot.setRoot(&it, root);
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    const got = try it.str(try it.eval(
        \\file mkdir td1 td2/tf1
        \\close [open tf1 w]
        \\close [open td3 w]
        \\set r {}
        \\lappend r [catch {file rename -force tf1 td2} m] $m [catch {file copy -force td1 td3} m] $m
        \\lappend r [catch {file copy tf1 ""} m o] $m [dict get $o -errorcode] [catch {file rename ""  x} m] $m
    ));
    try std.testing.expectEqualStrings("1 {can't overwrite directory \"td2/tf1\" with file \"tf1\"} 1 {can't overwrite file \"td3\" with directory \"td1\"} 1 {error copying \"tf1\" to \"\": no such file or directory} {POSIX ENOENT {no such file or directory}} 1 {error renaming \"\": no such file or directory}", got);
}

test "file rename of the root, a copy into a missing folder, glob of an empty pattern, and ~user in the root folder follow tclsh 8.6 (#244)" {
    if (!tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var name: [64:0]u8 = undefined;
    const root = try tmpFolder(&name, "fcmd244b");
    defer removeFolder(root);
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v8_6);
    try tcl.fsroot.setRoot(&it, root);
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    const got = try it.str(try it.eval(
        \\file mkdir td1 h
        \\close [open f w]
        \\close [open ./~nobodyhere w]
        \\set r {}
        \\lappend r [catch {file rename / td1} m] $m [catch {file rename -force / tf1} m] $m
        \\lappend r [catch {file copy f no/such/g} m] $m [file exists no]
        \\lappend r [glob -dir h {{}}] [glob -dir h -tails {{}}] [catch {glob -dir nope {{}}}]
        \\lappend r [file exists ~nobodyhere] [file exists ./~nobodyhere] [file owned f]
        \\lappend r [catch {open "f\x00"} m] [string map {\x00 @} $m]
    ));
    try std.testing.expectEqualStrings("1 {error renaming \"/\" to \"td1\": file already exists} 1 {error renaming \"/\" to \"tf1\": trying to rename a volume or move a directory into itself} 1 {error copying \"f\" to \"no/such/g\": no such file or directory} 0 h/ . 1 0 1 1 1 {couldn't open \"f@\": filename is invalid on this platform}", got);
}

test "source applies the code of a return, file attributes checks the value first, and file copy keeps the mode, as tclsh 8.6 (#244)" {
    if (!tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var name: [64:0]u8 = undefined;
    const root = try tmpFolder(&name, "fcmd244c");
    defer removeFolder(root);
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v8_6);
    try tcl.fsroot.setRoot(&it, root);
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file) | @backingInt(cap.env));
    const got = try it.str(try it.eval(
        \\proc put {f text} {set c [open $f w]; puts -nonewline $c $text; close $c}
        \\put s1 {return -code break "Silly result"}
        \\put s2 {return -code error -errorinfo "Simulated stuff" -errorcode {a b c}}
        \\put s3 {return -level 2 up}
        \\set r {}
        \\lappend r [catch {source s1} m] $m
        \\lappend r [catch {source s2} m] $m $::errorInfo $::errorCode
        \\proc p {} {source s3; return no}
        \\lappend r [p]
        \\# A change checks its value before the file.
        \\lappend r [catch {file attributes nope -group foozzz} m] $m [catch {file attributes nope -permissions 0o000} m] $m
        \\# A copy keeps the bits of the mode; a folder shows its type bit.
        \\put f x
        \\file attributes f -permissions 0o472
        \\file mkdir d
        \\file attributes d -permissions 0o751
        \\file copy f g
        \\file copy d e
        \\lappend r [file attributes g -permissions] [file attributes e -permissions]
        \\file attributes f -permissions 0o644
        \\file attributes g -permissions 0o644
        \\# The home folder in glob is a name, not a pattern.
        \\file mkdir {h/a*b}
        \\set env(HOME) {/h/a*b}
        \\lappend r [glob ~] [glob ~\\/]
    ));
    try std.testing.expectEqualStrings("3 {Silly result} 1 {} {Simulated stuff\n    invoked from within\n\"source s2\"} {a b c} up 1 {could not set group for file \"nope\": group \"foozzz\" does not exist} 1 {could not set permissions for file \"nope\": no such file or directory} 00472 040751 /h/a*b /h/a*b/", got);
}

test "file errors and permissions follow Tcl 9.1" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    try tcl.fsroot.setRoot(&it, ".zig-cache");
    it.tcl = .v9_1;
    _ = try it.eval("file delete -force t9e; file mkdir t9e; close [open t9e/a w]; close [open t9e/b w]");
    defer _ = it.eval("file delete -force t9e") catch {};
    try std.testing.expectEqualStrings("error renaming \"t9e/a\" to \"t9e/b\": file exists", try it.str(try it.eval("catch {file rename t9e/a t9e/b} m; set m")));
    try std.testing.expectEqualStrings("POSIX EEXIST {file exists}", try it.str(try it.eval("set ::errorCode")));
    // Windows has no -permissions, as in Tcl.
    if (@import("builtin").os.tag != .windows) {
        _ = try it.eval("file attributes t9e/a -permissions 0472");
        try std.testing.expectEqualStrings("0o472", try it.str(try it.eval("file attributes t9e/a -permissions")));
    }
    try std.testing.expectEqualStrings("wrong # args: should be \"file tildeexpand path\"", try it.str(try it.eval("catch {file tildeexpand} m; set m")));
}

test "glob -directory with an empty name lists the current folder, as tclsh (#2599)" {
    if (!tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var name: [64:0]u8 = undefined;
    const root = try tmpFolder(&name, "globdira");
    defer removeFolder(root);
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v8_6);
    try tcl.fsroot.setHost(&it);
    try it.setVar("dir", .{ .str = root });
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    // The empty -directory of tclsh names the current folder: without the
    // repair the walk starts at "/" and finds nothing.
    try std.testing.expectEqualStrings("a.txt", try it.str(try it.eval(
        \\cd $dir
        \\close [open a.txt w]
        \\glob -nocomplain -directory {} *.txt
    )));
}

test "a path with .. after a name that does not exist is not folded, as tclsh (#2599)" {
    if (!tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var name: [64:0]u8 = undefined;
    const root = try tmpFolder(&name, "dotdot");
    defer removeFolder(root);
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v8_6);
    try tcl.fsroot.setHost(&it);
    try it.setVar("dir", .{ .str = root });
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    _ = try it.eval("cd $dir; close [open a.txt w]");
    // `nope/..` is not `.`: the system resolves it, and `nope` is missing.
    // Without the repair the path folds to `.` and both of these find it.
    try std.testing.expectEqualStrings("0", try it.str(try it.eval("file exists nope/..")));
    try std.testing.expectEqualStrings("", try it.str(try it.eval("glob -nocomplain nope/../*.tcl")));
}

test "file nativename, file system, and glob of a hidden folder follow tclsh (#2599)" {
    if (!tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var name: [64:0]u8 = undefined;
    const root = try tmpFolder(&name, "names");
    defer removeFolder(root);
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v8_6);
    try tcl.fsroot.setHost(&it);
    try it.setVar("dir", .{ .str = root });
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    _ = try it.eval("cd $dir; close [open a.txt w]; file mkdir sub");
    // Tcl on POSIX gives one separator for a run of them.
    try std.testing.expectEqualStrings("a/b", try it.str(try it.eval("file nativename a//b")));
    // A path of the host has the file system `native`, with no second name.
    try std.testing.expectEqualStrings("native", try it.str(try it.eval("file system a.txt")));
    // A trailing slash drops `.` and `..` for a component with no dot,
    // while the same pattern with no slash keeps them.
    try std.testing.expectEqualStrings("", try it.str(try it.eval("glob -nocomplain -types hidden */")));
    try std.testing.expectEqualStrings(". ..", try it.str(try it.eval("glob -nocomplain -types hidden *")));
    try std.testing.expectEqualStrings("sub/", try it.str(try it.eval("glob -nocomplain -types d */")));
}

test "a dot after a name that is no folder fails, and cd keeps a plain path (#2599)" {
    if (!tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var name: [64:0]u8 = undefined;
    const root = try tmpFolder(&name, "dots");
    defer removeFolder(root);
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v8_6);
    try tcl.fsroot.setHost(&it);
    try it.setVar("dir", .{ .str = root });
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    _ = try it.eval("cd $dir; set top [pwd]; close [open a.txt w]; file mkdir sub");
    try std.testing.expectEqualStrings("0 0 0 1", try it.str(try it.eval("list [file exists nope/..] [file exists a.txt/..] [file exists a.txt/.] [file exists sub/../a.txt]")));
    try std.testing.expectEqualStrings("1 1 1", try it.str(try it.eval("cd sub; cd ..; set r [expr {[pwd] eq $top}]; cd sub/../sub/.; lappend r [expr {[pwd] eq \"$top/sub\"}]; cd ..; lappend r [catch {cd nope/..}]")));
    // The .hid folder: only a pattern with a dot at its start gives it.
    _ = try it.eval("file mkdir .hid");
    try std.testing.expectEqualStrings("{} .hid/", try it.str(try it.eval("list [glob -nocomplain -types hidden */] [glob -types hidden .h*/]")));
    // The dot counts at the start of the last name, also after a folder.
    _ = try it.eval("file mkdir sub/.k sub/d");
    try std.testing.expectEqualStrings("sub/.k/ sub/.k/ sub/.k/ {sub/.k/ sub/d/} sub/d/", try it.str(try it.eval("lmap p {sub/.k/ sub/.k*/ */.k*/ sub/{.k,d}/ sub/*/} {lsort [glob $p]}")));
    // `-types hidden` is about the last name only, and `\.` is a dot.
    _ = try it.eval("file mkdir sub/.in/x sub/out");
    try std.testing.expectEqualStrings("sub/.in/ sub/.in/ sub/.in", try it.str(try it.eval("concat [glob -types hidden */.i*/] [glob {sub/\\.i*/}] [glob {*/\\.i*}]")));
}
