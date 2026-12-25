//! Tests of symbolic links, hard links, and the junctions of Windows.
//!
//! The escape through a link is in jail_tests.zig.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("ztcl.zig");
const testkit = @import("testkit.zig");
const WinFs = testkit.WinFs;
const tmpFolder = testkit.tmpFolder;
const removeFolder = testkit.removeFolder;

test "file type and file lstat of a symbolic link in host mode give the link, as in tclsh" {
    if (!tcl.fsroot.supported or @import("builtin").os.tag != .linux) return error.SkipZigTest;
    const linux = tcl.sys.os;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    try tcl.fsroot.setHost(&it);
    _ = try it.eval(try testkit.own(it.alloc(), "set d [file join [pwd] .zig-cache ztcl-lstat-test]; file delete -force $d; file mkdir $d; close [open $d/n.txt w]"));
    defer _ = it.eval("file delete -force $d") catch {};
    const lnk = try std.fmt.allocPrintSentinel(std.testing.allocator, "{s}/lnk", .{try it.str(try it.eval("set d"))}, 0);
    defer std.testing.allocator.free(lnk);
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.symlinkat("n.txt", linux.AT.FDCWD, lnk)));
    try std.testing.expectEqualStrings("link file link file", try it.str(try it.eval("file lstat $d/lnk l; file stat $d/lnk s; list [file type $d/lnk] [file type $d/n.txt] $l(type) $s(type)")));
}

test "the file attributes of macOS in the root folder: codes, hidden, copy, glob, and the resource fork" {
    if (@import("builtin").os.tag != .macos) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    try tcl.fsroot.setHost(&it);
    _ = try it.eval(try testkit.own(it.alloc(), "set d [file join [pwd] .zig-cache ztcl-macattr-test]; file delete -force $d; file mkdir $d"));
    defer testkit.removeOwn("ztcl-macattr-test");
    try tcl.fsroot.setRoot(&it, try it.alloc().dupe(u8, try it.str(try it.eval("set d"))));
    // As tclsh 9.1.0 on macOS (macOSXFCmd.test).
    try std.testing.expectEqualStrings("-readonly 0 -creator {} -type {} -hidden 0 -rsrclength 0", try it.str(try it.eval("close [open f w]; lrange [file attributes f] 6 end")));
    try std.testing.expectEqualStrings("WXYZ AB 1", try it.str(try it.eval("file attributes f -creator WXYZ -type AB -hidden 1; list [file attributes f -creator] [file attributes f -type] [file attributes f -hidden]")));
    try std.testing.expectEqualStrings("3 WXYZ 1 3", try it.str(try it.eval("set c [open f/..namedfork/rsrc w]; puts -nonewline $c abc; close $c; file copy f g; list [file attributes f -rsrclength] [file attributes g -creator] [file attributes g -hidden] [file attributes g -rsrclength]")));
    try std.testing.expectEqualStrings("0 {f g} g h", try it.str(try it.eval("file attributes f -rsrclength 0; close [open h w]; file attributes h -hidden 1; list [file attributes f -rsrclength] [lsort [glob -types {{macintosh creator WXYZ}} *]] [glob -types {{macintosh type AB} hidden} g] [glob -types hidden h]")));
    try std.testing.expectEqualStrings("{expected Macintosh OS type but got \"ABCDE\": } {invalid attribute: is a directory}", try it.str(try it.eval("catch {file attributes f -type ABCDE} m1; file mkdir dd; catch {file attributes dd -type} m2; list $m1 $m2")));
}

test "host mode follows a symbolic link to a folder in stat and mkdir, and the root folder does not" {
    if (!tcl.fileattr.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    try tcl.fsroot.setHost(&it);
    _ = try it.eval(try testkit.own(it.alloc(), "set d [file join [pwd] .zig-cache ztcl-follow-test]; file delete -force $d; file mkdir $d/real; cd $d; file link -symbolic lnk real; close [open real/nope-yet w]; file link -symbolic gone real/nope-yet; file delete real/nope-yet"));
    // The test moves its root into the folder, so the delete runs in a
    // host interpreter of its own.
    defer testkit.removeOwn("ztcl-follow-test");
    const top = try std.testing.allocator.dupe(u8, try it.str(try it.eval("file dirname [file dirname $d]")));
    defer std.testing.allocator.free(top);
    // As tclsh: stat follows the link, and lstat and `file type` do not.
    try std.testing.expectEqualStrings("1 link directory link", try it.str(try it.eval("file stat lnk s; file lstat lnk l; list [file isdirectory lnk] [file type lnk] $s(type) $l(type)")));
    // A link with no target does not exist for stat.
    try std.testing.expectEqualStrings("0 link", try it.str(try it.eval("list [file exists gone] [file type gone]")));
    // `file mkdir` goes through the link. macOS has /tmp as such a link.
    try std.testing.expectEqualStrings("1 1", try it.str(try it.eval("file mkdir lnk/a/b; file mkdir lnk; list [file isdirectory real/a/b] [file isdirectory lnk/a]")));
    // `file delete -force` removes a link and keeps its target: the
    // folder `out` and its file stay.
    try std.testing.expectEqualStrings("0 1 0", try it.str(try it.eval("file mkdir out tree; close [open out/keep.txt w]; file link -symbolic tree/to-out [file join $d out]; file link -symbolic tree/dangling [file join $d out keep.txt]; file delete -force tree; set r [list [file exists tree] [file exists out/keep.txt]]; file link -symbolic one out; file delete one; lappend r [file exists one]")));
    // The root folder follows no link.
    // By its name, and not with `..`: .zig-cache can be a link to a shared
    // cache, and a `..` after a link counts from the target (4e8a3485).
    _ = try it.eval("cd [file dirname [file dirname $d]]");
    try std.testing.expectEqualStrings(top, try it.str(try it.eval("pwd")));
    try tcl.fsroot.setRoot(&it, try testkit.own(it.alloc(), ".zig-cache/ztcl-follow-test"));
    try std.testing.expectEqualStrings("0 link", try it.str(try it.eval("file lstat lnk l; list [file isdirectory lnk] $l(type)")));
}

test "file normalize in host mode resolves each link but the last name, as tclsh" {
    if (!tcl.fileattr.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    try tcl.fsroot.setHost(&it);
    _ = try it.eval(try testkit.own(it.alloc(), "set d [file normalize [file join [pwd] .zig-cache ztcl-normalize-test]]; file delete -force $d; file mkdir $d/real/sub $d/real/d2"));
    defer testkit.removeOwn("ztcl-normalize-test");
    const d = try it.str(try it.eval("set d"));
    const linux = tcl.sys.os;
    for ([_][2][]const u8{ .{ "link", "real" }, .{ "link2", "link" }, .{ "sublink", "real/sub" }, .{ "loopa", "loopb" }, .{ "loopb", "loopa" }, .{ "real/up", "../real" } }) |l| {
        const name = try std.fmt.allocPrintSentinel(it.alloc(), "{s}/{s}", .{ d, l[0] }, 0);
        const target = try it.alloc().dupeSentinel(u8, l[1], 0);
        try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.symlinkat(target, linux.AT.FDCWD, name)));
    }
    // The lines of tclsh 8.6.16 for the same tree (ztcl#1322).
    try std.testing.expectEqualStrings(
        "real/sub link real/sub link2 real real real/d2 real/missing/x real/sub/missing loopa/x loopa real/sub real/up real/sub real/sub sublink real/sub/x",
        try it.str(try it.eval(
            \\set out {}
            \\foreach p {link/sub link link2/sub link2 link/../real sublink/.. link/sub/../d2 link/missing/x link/sub/missing loopa/x loopa real/up/sub real/up link/./sub link2/sub/. sublink sublink/x} {
            \\    lappend out [string range [file normalize $d/$p] [string length $d/] end]
            \\}
            \\set out
        )),
    );
}

test "a path with . or .. after a symbolic link names the file of the system in host mode, as tclsh (#2639)" {
    if (!tcl.fileattr.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    try tcl.fsroot.setHost(&it);
    _ = try it.eval(try testkit.own(it.alloc(), "set d [file normalize [file join [pwd] .zig-cache ztcl-dotdot-test]]; file delete -force $d; file mkdir $d/real/sub $d/work"));
    defer testkit.removeOwn("ztcl-dotdot-test");
    const d = try it.str(try it.eval("set d"));
    const linux = tcl.sys.os;
    // work/link names real/sub, and work/link2 names work/link.
    for ([_][2][]const u8{ .{ "work/link", "../real/sub" }, .{ "work/link2", "link" } }) |l| {
        const name = try std.fmt.allocPrintSentinel(it.alloc(), "{s}/{s}", .{ d, l[0] }, 0);
        const target = try it.alloc().dupeSentinel(u8, l[1], 0);
        try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.symlinkat(target, linux.AT.FDCWD, name)));
    }
    // The files that the system names for these paths, as in tclsh.
    try std.testing.expectEqualStrings(
        "{in real} 1 directory directory 1 0 {in real} 0 {in work} 1",
        try it.str(try it.eval(
            \\proc put {p t} { set f [open $p w]; puts -nonewline $f $t; close $f }
            \\proc get {p} { set f [open $p]; set t [read $f]; close $f; return $t }
            \\put $d/real/name.txt "in real"
            \\put $d/work/name.txt "in work"
            \\put $d/real/only.txt x
            \\set out [list [get $d/work/link/../name.txt] [file exists $d/work/link/../only.txt]]
            \\lappend out [file type $d/work/link/.] [file type $d/work/link2/.]
            \\put $d/work/link2/../new.txt y
            \\lappend out [file exists $d/real/new.txt] [file exists $d/work/new.txt]
            \\lappend out [get $d/work/link/../sub/../name.txt]
            \\file delete $d/work/link/../name.txt
            \\lappend out [file exists $d/real/name.txt] [get $d/work/name.txt]
            \\set old [pwd]
            \\cd $d/work
            \\set r [file exists link/../only.txt]
            \\cd $old
            \\lappend out $r
        )),
    );
}

test "file link, readlink, attributes, and a new mtime and atime in host mode and the root folder" {
    if (!tcl.fileattr.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    try tcl.fsroot.setHost(&it);
    _ = try it.eval(try testkit.own(it.alloc(), "set d [file join [pwd] .zig-cache ztcl-attr-test]; file delete -force $d; file mkdir $d; close [open $d/n.txt w]"));
    // The test moves its root into the folder, so the delete runs in a
    // host interpreter of its own.
    defer testkit.removeOwn("ztcl-attr-test");
    const top = try std.testing.allocator.dupe(u8, try it.str(try it.eval("pwd")));
    defer std.testing.allocator.free(top);
    try std.testing.expectEqualStrings("1700000000 1600000000 1700000000", try it.str(try it.eval("list [file mtime $d/n.txt 1700000000] [file atime $d/n.txt 1600000000] [file mtime $d/n.txt]")));
    try std.testing.expectEqualStrings("00600 00640 00744", try it.str(try it.eval("file attributes $d/n.txt -permissions 0600; set r [file attributes $d/n.txt -perm]; file attributes $d/n.txt -permissions rw-r-----; lappend r [file attributes $d/n.txt -permissions]; file attributes $d/n.txt -permissions u+wx,o+r; lappend r [file attributes $d/n.txt -permissions]")));
    try std.testing.expectEqualStrings(if (@import("builtin").os.tag == .macos) "-group -owner -permissions -readonly -creator -type -hidden -rsrclength" else "-group -owner -permissions", try it.str(try it.eval("dict keys [file attributes $d/n.txt]")));
    try std.testing.expectEqualStrings("n.txt n.txt n.txt", try it.str(try it.eval("cd $d; list [file link -symbolic lnk n.txt] [file readlink lnk] [file link lnk]")));
    // The SELinux policy of Android refuses a hard link to the shell and to an app.
    if (comptime !@import("builtin").abi.isAndroid()) try std.testing.expectEqualStrings("n.txt 2", try it.str(try it.eval("list [file link -hard h n.txt] [file stat n.txt s; set s(nlink)]")));
    // A relative target of a symbolic link is a path from the folder of
    // the link, and of a hard link from the current folder (fCmd-28.21).
    if (comptime @import("builtin").os.tag != .windows) try std.testing.expectEqualStrings("../n.txt 1 0", try it.str(try it.eval("file mkdir sub; list [file link -symbolic sub/up ../n.txt] [catch {file link -symbolic sub/l3 n.txt}] [catch {file link -hard sub/h2 n.txt}]")));
    const errs = [_][3][]const u8{
        .{ "file link -symbolic lnk n.txt", "could not create new link \"lnk\": that path already exists", "POSIX EEXIST {file already exists}" },
        .{ "file link -symbolic l2 nope.txt", "could not create new link \"l2\": target \"nope.txt\" doesn't exist", "POSIX ENOENT {no such file or directory}" },
        .{ "file readlink n.txt", "could not read link \"n.txt\": invalid argument", "POSIX EINVAL {invalid argument}" },
        .{ "file link -bogus a b", "bad option \"-bogus\": must be -symbolic or -hard", "TCL LOOKUP INDEX option -bogus" },
        .{ "file attributes n.txt -bogus", if (@import("builtin").os.tag == .macos) "bad option \"-bogus\": must be -group, -owner, -permissions, -readonly, -creator, -type, -hidden, or -rsrclength" else "bad option \"-bogus\": must be -group, -owner, or -permissions", "TCL LOOKUP INDEX option -bogus" },
        .{ "file attributes n.txt -permissions zz", "unknown permission string format \"zz\"", "TCL VALUE PERMISSION" },
        .{ "file attributes n.txt -owner nosuchuserx", "could not set owner for file \"n.txt\": user \"nosuchuserx\" does not exist", "TCL OPERATION SETOWN NO_USER" },
        .{ "file mtime nope.txt 5", "could not read \"nope.txt\": no such file or directory", "POSIX ENOENT {no such file or directory}" },
    };
    for (errs) |c| {
        try std.testing.expectError(error.TclError, it.eval(c[0]));
        try std.testing.expectEqualStrings(c[1], try it.str(it.result));
        try std.testing.expectEqualStrings(c[2], try it.str(it.err.code));
    }
    // A symbolic link of the host in a root folder, to a file outside it.
    _ = try it.eval("close [open out.txt w]; file attributes out.txt -permissions 0644; file mkdir jail; file link -symbolic jail/esc [file join [pwd] out.txt]");
    // The root folder makes no links and shows the text of none.
    _ = try it.eval("set ::own [list [file attributes n.txt -owner] [file attributes n.txt -group]]; cd ../..");
    try tcl.fsroot.setRoot(&it, try testkit.own(it.alloc(), ".zig-cache/ztcl-attr-test"));
    // The names of the owner and the group come from the lists of the
    // host below a root folder too, as Tcl gives them.
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("expr {[list [file attributes n.txt -owner] [file attributes n.txt -group]] eq $::own}")));
    try std.testing.expectError(error.TclError, it.eval("file link -symbolic l3 n.txt"));
    try std.testing.expectEqualStrings("could not create new link \"l3\": links are not available in the root folder", try it.str(it.result));
    try std.testing.expectError(error.TclError, it.eval("file readlink lnk"));
    try std.testing.expectEqualStrings("could not read link \"lnk\": invalid argument", try it.str(it.result));
    try std.testing.expectEqualStrings("1700000000", try it.str(try it.eval("file mtime n.txt 1700000000")));
    // A change through a symbolic link of the host stays inside the root.
    try tcl.fsroot.setRoot(&it, try testkit.own(it.alloc(), ".zig-cache/ztcl-attr-test/jail"));
    try std.testing.expectError(error.TclError, it.eval("file attributes esc -permissions 0600"));
    try std.testing.expect(std.mem.endsWith(u8, try it.str(it.result), ": permission denied"));
    // The path of a kernel with no fchmodat2: a descriptor with O_PATH
    // and O_NOFOLLOW, and the /proc/self/fd name of it.
    if (@import("builtin").os.tag == .linux) {
        tcl.fileattr.test_no_fchmodat2 = true;
        defer tcl.fileattr.test_no_fchmodat2 = false;
        try std.testing.expectError(error.TclError, it.eval("file attributes esc -permissions 0600"));
        try std.testing.expect(std.mem.endsWith(u8, try it.str(it.result), ": permission denied"));
        try std.testing.expectEqualStrings("00700", try it.str(try it.eval("close [open in.txt w]; file attributes in.txt -permissions 0700; file attributes in.txt -permissions")));
    }
    // A new time goes to the link itself.
    try std.testing.expectEqualStrings("5", try it.str(try it.eval("file mtime esc 5")));
    try tcl.fsroot.setRoot(&it, try testkit.own(it.alloc(), ".zig-cache/ztcl-attr-test"));
    try std.testing.expectEqualStrings("00644", try it.str(try it.eval("file attributes out.txt -permissions")));
    try std.testing.expect(!std.mem.eql(u8, "5", try it.str(try it.eval("file mtime out.txt"))));
}

test "file readlink on Windows gives the target of a junction, as tclsh does" {
    const builtin = @import("builtin");
    if (builtin.os.tag != .windows or !tcl.fsroot.supported) return error.SkipZigTest;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    _ = WinFs.CreateDirectoryW((try WinFs.w(a, ".zig-cache")).ptr, null);
    _ = WinFs.CreateDirectoryW((try WinFs.w(a, ".zig-cache\\tmp")).ptr, null);
    var full: [1024]u16 = undefined;
    const name = try std.fmt.allocPrint(a, ".zig-cache\\tmp\\ztcl-readlink-{d}-{d}", .{ WinFs.GetCurrentProcessId(), WinFs.GetTickCount64() });
    const n = WinFs.GetFullPathNameW((try WinFs.w(a, name)).ptr, full.len, &full, null);
    try std.testing.expect(n > 0 and n < full.len);
    const base = try std.unicode.utf16LeToUtf8Alloc(a, full[0..n]);
    const target = try std.fmt.allocPrint(a, "{s}\\target", .{base});
    try std.testing.expect(WinFs.CreateDirectoryW((try WinFs.w(a, base)).ptr, null) != 0);
    try std.testing.expect(WinFs.CreateDirectoryW((try WinFs.w(a, target)).ptr, null) != 0);
    try WinFs.writeNew(a, try std.fmt.allocPrint(a, "{s}\\f.txt", .{target}), "x");
    try WinFs.junction(a, try std.fmt.allocPrint(a, "{s}\\junc", .{base}), target);
    defer {
        _ = WinFs.RemoveDirectoryW((WinFs.w(a, std.fmt.allocPrint(a, "{s}\\junc", .{base}) catch unreachable) catch unreachable).ptr);
        _ = WinFs.DeleteFileW((WinFs.w(a, std.fmt.allocPrint(a, "{s}\\f.txt", .{target}) catch unreachable) catch unreachable).ptr);
        _ = WinFs.RemoveDirectoryW((WinFs.w(a, target) catch unreachable).ptr);
        _ = WinFs.RemoveDirectoryW((WinFs.w(a, base) catch unreachable).ptr);
    }

    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    try tcl.fsroot.setHost(&it);
    const script = try std.fmt.allocPrint(a,
        \\set d {{{s}}}
        \\set out {{}}
        \\foreach n {{junc target target/f.txt nope}} {{
        \\    set r [catch {{file readlink $d/$n}} m o]
        \\    lappend out $r [expr {{$r ? [lindex [dict get $o -errorcode] 1] : $m}}]
        \\}}
        \\set out
    , .{base});
    const got = try it.str(try it.eval(script));
    const want = try std.fmt.allocPrint(a, "0 {{{s}}} 1 EINVAL 1 ENOTDIR 1 ENOENT", .{target});
    try std.testing.expectEqualStrings(want, got);

    // In a root folder, a junction reads as a folder that is no link.
    var jail: tcl.Interp = undefined;
    try jail.init(std.testing.allocator);
    defer jail.deinit();
    try jail.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    try tcl.fsroot.setRoot(&jail, base);
    try std.testing.expectEqualStrings("1 {POSIX EINVAL {invalid argument}}", try jail.str(try jail.eval("list [catch {file readlink junc} m o] [dict get $o -errorcode]")));
}

test "file link on Windows makes a junction, a hard link, and a symbolic link, as tclsh does" {
    const builtin = @import("builtin");
    if (builtin.os.tag != .windows or !tcl.fsroot.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    try tcl.fsroot.setHost(&it);
    // A folder of this run alone: unit, unit-gc, and unit-nojit of
    // ./dev check run at once in the same folder.
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try it.setVar("sub", .{ .str = &tmp.sub_path });
    _ = try it.eval(try testkit.own(it.alloc(), "set d [file join [pwd] .zig-cache tmp $sub ztcl-link-test]; file delete -force $d; file mkdir $d/dir; set f [open $d/dir/in.txt w]; puts -nonewline $f in; close $f; set f [open $d/n.txt w]; puts -nonewline $f x; close $f; set top [pwd]; cd $d"));
    defer _ = it.eval("cd $top") catch {};
    // A folder gets a junction with the absolute path of the folder, also
    // with -symbolic; a file gets a hard link. The junction has the real
    // path: in the lander .zig-cache is a link, so only the end of the
    // path is the same as $d/dir.
    try std.testing.expectEqualStrings("dir link 1 1 dir 1 n.txt 2 file x", try it.str(try it.eval(
        \\list [file link j dir] [file type j] [file isdirectory j] \
        \\    [expr {[lrange [file split [file readlink j]] end-2 end] eq [list $sub ztcl-link-test dir]}] \
        \\    [file link -symbolic j2 dir] [file exists j2/in.txt] \
        \\    [file link h n.txt] [file stat n.txt s; set s(nlink)] [file type h] \
        \\    [set f [open h]; set x [read $f]; close $f; set x]
    )));
    const errs = [_][3][]const u8{
        .{ "file link -hard j3 dir", "could not create new link \"j3\" pointing to \"dir\": illegal operation on a directory", "POSIX EISDIR {illegal operation on a directory}" },
        .{ "file link h n.txt", "could not create new link \"h\": that path already exists", "POSIX EEXIST {file already exists}" },
        .{ "file link x.txt nope.txt", "could not create new link \"x.txt\": target \"nope.txt\" doesn't exist", "POSIX ENOENT {no such file or directory}" },
        .{ "file readlink h", "could not read link \"h\": not a directory", "POSIX ENOTDIR {not a directory}" },
    };
    for (errs) |c| {
        try std.testing.expectError(error.TclError, it.eval(c[0]));
        try std.testing.expectEqualStrings(c[1], try it.str(it.result));
        try std.testing.expectEqualStrings(c[2], try it.str(it.err.code));
    }
    // A delete of the junction keeps the files of the folder.
    try std.testing.expectEqualStrings("0 1", try it.str(try it.eval("file delete j j2; list [file exists j] [file exists dir/in.txt]")));
    // A symbolic link to a file needs the privilege or the developer
    // mode of Windows: with neither, the test skips this part.
    if (it.eval("file link -symbolic s n.txt")) |_| {
        try std.testing.expectEqualStrings("link x 1", try it.str(try it.eval("list [file type s] [set f [open s]; set x [read $f]; close $f; set x] [catch {file readlink s}]")));
    } else |_| {
        try std.testing.expectEqualStrings("POSIX EACCES {permission denied}", try it.str(it.err.code));
    }
}

test "file delete on Windows removes a junction and keeps its target, as tclsh does" {
    const builtin = @import("builtin");
    if (builtin.os.tag != .windows or !tcl.fsroot.supported) return error.SkipZigTest;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    _ = WinFs.CreateDirectoryW((try WinFs.w(a, ".zig-cache")).ptr, null);
    _ = WinFs.CreateDirectoryW((try WinFs.w(a, ".zig-cache\\tmp")).ptr, null);
    var full: [1024]u16 = undefined;
    const name = try std.fmt.allocPrint(a, ".zig-cache\\tmp\\ztcl-deljunc-{d}-{d}", .{ WinFs.GetCurrentProcessId(), WinFs.GetTickCount64() });
    const n = WinFs.GetFullPathNameW((try WinFs.w(a, name)).ptr, full.len, &full, null);
    try std.testing.expect(n > 0 and n < full.len);
    const base = try std.unicode.utf16LeToUtf8Alloc(a, full[0..n]);
    const at = struct {
        fn p(x: std.mem.Allocator, dir: []const u8, rest: []const u8) ![]const u8 {
            return std.fmt.allocPrint(x, "{s}\\{s}", .{ dir, rest });
        }
    }.p;
    const mkdir = struct {
        fn f(x: std.mem.Allocator, path: []const u8) !void {
            if (WinFs.CreateDirectoryW((try WinFs.w(x, path)).ptr, null) == 0) return error.TestUnexpectedResult;
        }
    }.f;
    // base\outside\keep.txt, and the trees of each case.
    const outside = try at(a, base, "outside");
    try mkdir(a, base);
    try mkdir(a, outside);
    try WinFs.writeNew(a, try at(a, outside, "keep.txt"), "keep");
    // A junction to the outside folder.
    try mkdir(a, try at(a, base, "one"));
    try WinFs.junction(a, try at(a, base, "one\\j"), outside);
    // A junction two folders down.
    try mkdir(a, try at(a, base, "nested"));
    try mkdir(a, try at(a, base, "nested\\a"));
    try mkdir(a, try at(a, base, "nested\\a\\b"));
    try WinFs.junction(a, try at(a, base, "nested\\a\\b\\j"), outside);
    // A junction to its own parent: a loop.
    try mkdir(a, try at(a, base, "loop"));
    try mkdir(a, try at(a, base, "loop\\sub"));
    try WinFs.junction(a, try at(a, base, "loop\\sub\\up"), try at(a, base, "loop"));
    // A junction in a root folder.
    try mkdir(a, try at(a, base, "root"));
    try mkdir(a, try at(a, base, "root\\sub"));
    try WinFs.junction(a, try at(a, base, "root\\sub\\j"), outside);
    defer {
        for ([_][]const u8{ "root\\sub\\j", "root\\sub", "root", "outside" }) |rest| {
            const p = at(a, base, rest) catch unreachable;
            _ = WinFs.RemoveDirectoryW((WinFs.w(a, p) catch unreachable).ptr);
        }
        _ = WinFs.DeleteFileW((WinFs.w(a, at(a, base, "outside\\keep.txt") catch unreachable) catch unreachable).ptr);
        _ = WinFs.RemoveDirectoryW((WinFs.w(a, at(a, base, "outside") catch unreachable) catch unreachable).ptr);
        _ = WinFs.RemoveDirectoryW((WinFs.w(a, base) catch unreachable).ptr);
    }

    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    try tcl.fsroot.setHost(&it);
    const script = try std.fmt.allocPrint(a,
        \\set d {{{s}}}
        \\set out [list [file type $d/one/j] [file isdirectory $d/one/j]]
        \\foreach t {{one nested loop}} {{
        \\    lappend out [catch {{file delete -force $d/$t}} m] [file exists $d/$t] [file exists $d/outside/keep.txt]
        \\}}
        \\set out
    , .{base});
    // tclsh 8.6.16 on Windows gives the same.
    try std.testing.expectEqualStrings("link 1 0 0 1 0 0 1 0 0 1", try it.str(try it.eval(script)));

    // In a root folder a junction stays an error, and its target stays.
    var jail: tcl.Interp = undefined;
    try jail.init(std.testing.allocator);
    defer jail.deinit();
    try jail.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    try tcl.fsroot.setRoot(&jail, try at(a, base, "root"));
    try std.testing.expectEqualStrings("1 1", try jail.str(try jail.eval("list [catch {file delete -force sub}] [file exists sub]")));
    try std.testing.expectEqualStrings("1", try it.str(try it.eval(try std.fmt.allocPrint(a, "file exists {{{s}/outside/keep.txt}}", .{base}))));
}

test "file copy copies a symbolic link as a link in host mode, as tclsh does" {
    const builtin = @import("builtin");
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    var name: [64:0]u8 = undefined;
    const dir = try tmpFolder(&name, "copylinks");
    defer removeFolder(dir);
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    try tcl.fsroot.setHost(&it);
    const script = try std.fmt.allocPrint(it.alloc(),
        \\set d {{{s}}}
        \\file mkdir $d/outside $d/tree/sub
        \\set f [open $d/outside/keep.txt w]; puts $f keep; close $f
        \\file link -symbolic $d/tree/l $d/outside
        \\file link -symbolic $d/tree/fl $d/outside/keep.txt
        \\file link -symbolic $d/tree/sub/up $d/tree
        \\file copy $d/tree $d/copy
        \\file copy $d/tree/l $d/copyl
        \\list [file type $d/copy/l] [expr {{[file readlink $d/copy/l] eq "$d/outside"}}] [file type $d/copy/fl] [file type $d/copy/sub/up] [file type $d/copyl] [llength [glob -directory $d/outside *]]
    , .{dir});
    try std.testing.expectEqualStrings("link 1 link link link 1", try it.str(try it.eval(script)));
}

test "file copy on Windows copies a junction as a junction to the same target, as tclsh does" {
    const builtin = @import("builtin");
    if (builtin.os.tag != .windows or !tcl.fsroot.supported) return error.SkipZigTest;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    _ = WinFs.CreateDirectoryW((try WinFs.w(a, ".zig-cache")).ptr, null);
    _ = WinFs.CreateDirectoryW((try WinFs.w(a, ".zig-cache\\tmp")).ptr, null);
    var full: [1024]u16 = undefined;
    const name = try std.fmt.allocPrint(a, ".zig-cache\\tmp\\ztcl-copyjunc-{d}-{d}", .{ WinFs.GetCurrentProcessId(), WinFs.GetTickCount64() });
    const n = WinFs.GetFullPathNameW((try WinFs.w(a, name)).ptr, full.len, &full, null);
    try std.testing.expect(n > 0 and n < full.len);
    const base = try std.unicode.utf16LeToUtf8Alloc(a, full[0..n]);
    const at = struct {
        fn p(x: std.mem.Allocator, d: []const u8, rest: []const u8) ![]const u8 {
            return std.fmt.allocPrint(x, "{s}\\{s}", .{ d, rest });
        }
    }.p;
    for ([_][]const u8{ "", "outside", "tree", "tree\\sub" }) |rest| {
        const p = if (rest.len == 0) base else try at(a, base, rest);
        if (WinFs.CreateDirectoryW((try WinFs.w(a, p)).ptr, null) == 0) return error.TestUnexpectedResult;
    }
    try WinFs.writeNew(a, try at(a, base, "outside\\keep.txt"), "keep");
    try WinFs.junction(a, try at(a, base, "tree\\j"), try at(a, base, "outside"));
    try WinFs.junction(a, try at(a, base, "tree\\sub\\up"), try at(a, base, "tree"));

    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    try tcl.fsroot.setHost(&it);
    const script = try std.fmt.allocPrint(a,
        \\set d {{{s}}}
        \\file copy $d/tree $d/copy
        \\file copy $d/tree/j $d/copyj
        \\set out [list [file type $d/copy/j] [file readlink $d/copy/j] [file type $d/copy/sub/up] [file type $d/copyj] [llength [glob -directory $d/outside *]]]
        \\file delete -force $d/copy $d/copyj $d/tree
        \\lappend out [file exists $d/outside/keep.txt]
    , .{base});
    const want = try std.fmt.allocPrint(a, "link {{{s}\\outside}} link link 1 1", .{base});
    try std.testing.expectEqualStrings(want, try it.str(try it.eval(script)));
    _ = WinFs.DeleteFileW((try WinFs.w(a, try at(a, base, "outside\\keep.txt"))).ptr);
    _ = WinFs.RemoveDirectoryW((try WinFs.w(a, try at(a, base, "outside"))).ptr);
    _ = WinFs.RemoveDirectoryW((try WinFs.w(a, base)).ptr);
}

test "file link, file copy, file delete, and ~ in the root folder give the errors of tclsh 8.6 (#244)" {
    if (!tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var name: [64:0]u8 = undefined;
    const root = try tmpFolder(&name, "fcmd244");
    defer removeFolder(root);
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v8_6);
    try tcl.fsroot.setRoot(&it, root);
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file) | @backingInt(cap.env) | @backingInt(cap.interp));
    const got = try it.str(try it.eval(
        \\file mkdir d1/x d2/d1 h/sub e
        \\close [open f w]
        \\set r {}
        \\# The link errors of a name or a target come first.
        \\lappend r [catch {file link f d1} m] $m [catch {file link l nope} m] $m [catch {file link no/l f} m] $m [catch {file link l f} m] $m
        \\# A copy puts no folder over a folder.
        \\lappend r [catch {file copy -force d1 d2} m] $m
        \\# A folder with no permissions: rmdir alone for an empty one, and -force opens the top.
        \\file attributes e -permissions 0
        \\file mkdir p/q
        \\file attributes p -permissions 0
        \\lappend r [catch {file delete e}] [file exists e] [catch {file delete -force p}] [file exists p]
        \\# ~ is $env(HOME), a path of the root; ~ with no HOME is an error.
        \\set env(HOME) /h
        \\lappend r [glob -tails -directory ~ *] [file normalize ~/sub]
        \\unset env(HOME)
        \\lappend r [catch {file mkdir ~/a} m] $m [file exists ~]
        \\# A child has the standard channels in file channels, as in chan names.
        \\interp create c
        \\lappend r [lsort [c eval {file channels}]]
    ));
    try std.testing.expectEqualStrings("1 {could not create new link \"f\": that path already exists} 1 {could not create new link \"l\": target \"nope\" doesn't exist} 1 {could not create new link \"no/l\": no such file or directory} 1 {could not create new link \"l\": links are not available in the root folder} 1 {error copying \"d1\" to \"d2/d1\": file already exists} 0 0 0 0 sub /h/sub 1 {couldn't find HOME environment variable to expand path} 0 {stderr stdin stdout}", got);
}

test "glob -types l matches a symbolic link, also one that names no file, as tclsh (#1708)" {
    if (!tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var name: [64:0]u8 = undefined;
    const root = try tmpFolder(&name, "glob1708");
    defer removeFolder(root);
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v8_6);
    // Host mode, as tclsh: a root folder follows no link at all.
    try tcl.fsroot.setHost(&it);
    try it.setVar("dir", .{ .str = root });
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    // `file link` needs its target, so the test makes the links here.
    const linux = tcl.sys.os;
    const dir: i32 = @intCast(linux.open(root, .{ .DIRECTORY = true }, 0));
    defer _ = linux.close(dir);
    for ([_][2][:0]const u8{ .{ "f", "lf" }, .{ "d", "ld" }, .{ "gone", "dangling" } }) |l| {
        try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.symlinkat(l[0], dir, l[1])));
    }
    const got = try it.str(try it.eval(
        \\cd $dir
        \\file mkdir d
        \\close [open f w]
        \\set r {}
        \\foreach t {l {d l} d f {f l} r} { lappend r [lsort [glob -nocomplain -types $t *]] }
        \\lappend r [catch {glob ~nouser/*} m] $m
    ));
    // The values of tclsh 8.6.16 and 9.1.0 for the same folder. A link
    // that names no file matches only `l`.
    try std.testing.expectEqualStrings("{dangling ld lf} {d dangling ld lf} {d ld} {f lf} {dangling f ld lf} {d f ld lf} 1 {user \"nouser\" doesn't exist}", got);
}

test "an empty path names no file in host mode, as tclsh (#2617)" {
    // tmpFolder makes a folder in /tmp with the calls of POSIX.
    if (!tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var name: [64:0]u8 = undefined;
    const root = try tmpFolder(&name, "empty2617");
    defer removeFolder(root);
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v8_6);
    try tcl.fsroot.setHost(&it);
    try it.setVar("dir", .{ .str = root });
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    const got = try it.str(try it.eval(
        \\cd $dir
        \\set r {}
        \\foreach s {{file stat "" a} {file mtime ""} {file type ""} {file copy "" zz} {file rename "" zz} {cd ""}} {
        \\    lappend r [catch $s m] $m [lrange $::errorCode 0 1]
        \\}
        \\lappend r [catch {file delete ""} m] $m [file exists ""] [file normalize ""]
    ));
    // The values of tclsh 8.6.14.
    const no = "no such file or directory";
    const code = "{POSIX ENOENT}";
    const read = "1 {could not read \"\": " ++ no ++ "} " ++ code ++ " ";
    try std.testing.expectEqualStrings(read ++ read ++ read ++
        "1 {error copying \"\": " ++ no ++ "} " ++ code ++ " 1 {error renaming \"\": " ++ no ++ "} " ++ code ++
        " 1 {couldn't change working directory to \"\": " ++ no ++ "} " ++ code ++ " 0 {} 0 {}", got);
}

test "file rename and file copy take a link itself, also one with no target, as tclsh (#2617)" {
    if (!tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var name: [64:0]u8 = undefined;
    const root = try tmpFolder(&name, "broken2617");
    defer removeFolder(root);
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v8_6);
    try tcl.fsroot.setHost(&it);
    try it.setVar("dir", .{ .str = root });
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    const got = try it.str(try it.eval(
        \\cd $dir
        \\proc broken name { file mkdir gone; file link -symbolic $name gone; file delete gone }
        \\proc text {name args} { set c [open $name {*}[expr {[llength $args] ? "w" : "r"}]]; if {[llength $args]} { puts -nonewline $c [lindex $args 0] } else { set args [list [read $c]] }; close $c; lindex $args 0 }
        \\set r {}
        \\broken l
        \\file rename l b
        \\file copy b c
        \\lappend r [file type b] [file type c] [file readlink c] [catch {file type l}]
        \\# A link with no target is there: only -force takes its place.
        \\text f new
        \\lappend r [catch {file rename f b} m] $m [catch {file copy f b} m] $m [file exists gone]
        \\file copy -force f b
        \\file rename -force f c
        \\lappend r [file type b] [file type c] [text b] [text c]
        \\# A copy over a link leaves the target of the link as it was.
        \\text t old
        \\file link -symbolic lt t
        \\file copy -force b lt
        \\lappend r [file type lt] [text t] [text lt]
        \\# A link to a folder is a name and no folder.
        \\file mkdir d
        \\file link -symbolic ld d
        \\file rename -force ld t
        \\lappend r [file type t] [file readlink t] [file isdirectory d]
    ));
    // The values of tclsh 8.6.14.
    try std.testing.expectEqualStrings("link link gone 1 1 {error renaming \"f\" to \"b\": file already exists} 1 {error copying \"f\" to \"b\": file already exists} 0 file file new new file old new link d 1", got);
}

test "file copy and file rename do not leave the root folder through a link (#2617)" {
    if (!tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var name: [64:0]u8 = undefined;
    const root = try tmpFolder(&name, "leave2617");
    defer removeFolder(root);
    const linux = tcl.sys.os;
    const dir: i32 = @intCast(linux.open(root, .{ .DIRECTORY = true }, 0));
    defer _ = linux.close(dir);
    // `jail` is the root folder, and `secret` stands beside it.
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.mkdirat(dir, "jail", 0o755)));
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.symlinkat("../secret", dir, "jail/out")));
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.symlinkat("../missing", dir, "jail/none")));
    var path: [96]u8 = undefined;
    const cap = tcl.interp.Capability;
    const caps = @backingInt(cap.channels) | @backingInt(cap.file);
    var host: tcl.Interp = undefined;
    try host.init(std.testing.allocator);
    defer host.deinit();
    try tcl.fsroot.setHost(&host);
    try host.setVar("dir", .{ .str = root });
    try host.allow(caps);
    _ = try host.eval("set c [open $dir/secret w]; puts -nonewline $c hidden; close $c");
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v8_6);
    try tcl.fsroot.setRoot(&it, try std.fmt.bufPrint(&path, "{s}/jail", .{root}));
    try it.allow(caps);
    const got = try it.str(try it.eval(
        \\set c [open f w]; puts -nonewline $c mine; close $c
        \\set r {}
        \\lappend r [catch {file copy out x} m] $m [file exists x]
        \\lappend r [catch {file copy f out} m] $m
        \\file rename none moved
        \\file copy -force f out
        \\lappend r [file type moved] [file type out] [file size out]
    ));
    try std.testing.expectEqualStrings("1 {error copying \"out\": permission denied} 0 1 {error copying \"f\" to \"out\": file already exists} link file 4", got);
    try std.testing.expectEqualStrings("hidden 0", try host.str(try host.eval("set c [open $dir/secret]; set r [list [read $c] [file exists $dir/missing]]; close $c; set r")));
}
