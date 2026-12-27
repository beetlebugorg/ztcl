//! Tests of the host paths of the folder jail in host mode, ztcl::open,
//! ztcl::notify, the Windows registry, credentials, and known folders,
//! and the keychain and the defaults of macOS.
//! The tests moved from tests.zig with no change (#537, item 3 of the
//! review); tests.zig imports this file.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("ztcl.zig");
const testkit = @import("testkit.zig");

test "fsroot: the absolute host paths of host mode, for POSIX and Windows" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const fs = tcl.fsroot;
    try std.testing.expectEqualStrings("/home/u/x", (try fs.joinPosix(a, "/home/u", "x")).?);
    try std.testing.expectEqualStrings("/etc/hosts", (try fs.joinPosix(a, "/home/u", "/etc/./hosts")).?);
    try std.testing.expectEqualStrings("/", (try fs.joinPosix(a, "/home", "../../..")).?);
    try std.testing.expectEqualStrings("/home/v", (try fs.joinPosix(a, "/home/u", "../v/")).?);
    try std.testing.expect((try fs.joinPosix(a, "/", "a\x00b")) == null);
    try std.testing.expectEqualStrings("C:/Users/u/x.txt", (try fs.joinWindows(a, "C:/Users/u", "x.txt")).?);
    try std.testing.expectEqualStrings("D:/a/c", (try fs.joinWindows(a, "C:/Users/u", "D:\\a\\b\\..\\c")).?);
    try std.testing.expectEqualStrings("C:/Windows", (try fs.joinWindows(a, "C:/Users/u", "/Windows")).?);
    try std.testing.expectEqualStrings("C:/", (try fs.joinWindows(a, "C:/Users", "../..")).?);
    try std.testing.expectEqualStrings("//srv/share/a", (try fs.joinWindows(a, "C:/x", "\\\\srv\\share\\a")).?);
    try std.testing.expectEqualStrings("//srv/share/b", (try fs.joinWindows(a, "//srv/share/a", "../b")).?);
    try std.testing.expectEqualStrings("E:/x", (try fs.joinWindows(a, "C:/", "E:x")).?);
    // `c:x` counts from the current folder on drive C (#2612).
    try std.testing.expectEqualStrings("C:/Users/x", (try fs.joinWindows(a, "C:/Users", "c:x")).?);
    try std.testing.expectEqualStrings("C:/Users", (try fs.joinWindows(a, "C:/Users", "c:")).?);
    try std.testing.expectEqualStrings("C:/x", (try fs.joinWindows(a, "C:/Users", "c:../x")).?);
    // The drive letter of the normal form is in upper case, as in tclsh (#2438).
    try std.testing.expectEqualStrings("C:/Users", (try fs.joinWindows(a, "C:/x", "c:/windows/../Users")).?);
    try std.testing.expectEqualStrings("D:/x/y", (try fs.joinWindows(a, "d:/x", "y")).?);
}

test "fsroot: host mode uses the real paths of the host, and a root ends it" {
    if (comptime !tcl.fsroot.supported or @import("builtin").os.tag == .wasi) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    try tcl.fsroot.setHost(&it);
    const v = try it.eval(try testkit.own(it.alloc(),
        \\set d [file normalize [file join [pwd] .zig-cache ztcl-host-test]]
        \\file delete -force $d
        \\file mkdir $d/sub
        \\set f [open $d/sub/a.txt w]; puts -nonewline $f hello; close $f
        \\set f [open $d/sub/a.txt]; set got [read $f]; close $f
        \\cd $d
        \\set r [list $got [glob sub/*.txt] [string equal [pwd] $d] [file exists $d/sub/a.txt]]
        \\lappend r [string equal [file normalize sub/../sub/a.txt] $d/sub/a.txt]
        \\file rename sub/a.txt sub/b.txt
        \\lappend r [file exists sub/b.txt]
        \\cd ..
        \\file delete -force $d
        \\lappend r [file exists $d]
    ));
    try std.testing.expectEqualStrings("hello sub/a.txt 1 1 1 1 0", try it.str(v));
    // A root after host mode puts the interpreter in the jail again.
    try tcl.fsroot.setRoot(&it, ".");
    try std.testing.expect(!it.fs.host);
    // On Windows the root is the drive of the real root folder.
    const top = if (@import("builtin").os.tag == .windows) try std.fmt.allocPrint(std.testing.allocator, "{c}:/", .{it.fs.drive}) else try std.testing.allocator.dupe(u8, "/");
    defer std.testing.allocator.free(top);
    try std.testing.expectEqualStrings(top, try it.str(try it.eval("pwd")));
}

var launch_buf: [512]u8 = undefined;
var launched: []const u8 = "";

fn recordOpen(_: ?*anyopaque, target: []const u8) bool {
    @memcpy(launch_buf[0..target.len], target);
    launched = launch_buf[0..target.len];
    return true;
}

test "ztcl::open gives a URL or the host path of a file to the opener" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.hosts.launch = .{ .open = recordOpen };
    try it.allow(@backingInt(tcl.interp.Capability.launch));
    _ = try it.eval("ztcl::open https://example.com/a?b=1");
    try std.testing.expectEqualStrings("https://example.com/a?b=1", launched);
    _ = try it.eval("ztcl::open MAILTO:a@example.com");
    try std.testing.expectEqualStrings("{ZTCL OPEN SCHEME} {ZTCL OPEN SCHEME} {ZTCL OPEN URL}", try it.str(try it.eval(
        \\set r {}
        \\foreach u [list file:///etc/passwd javascript:x "http://a\nb"] { catch {ztcl::open $u}; lappend r $::errorCode }
        \\set r
    )));
    // A file needs `file` too.
    try std.testing.expectEqualStrings("ZTCL OPEN NOFILE", try it.str(try it.eval("catch {ztcl::open a.txt}; set ::errorCode")));
    if (comptime !tcl.fsroot.supported or @import("builtin").os.tag == .wasi) return;
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    try tcl.fsroot.setHost(&it);
    _ = try it.eval(try testkit.own(it.alloc(),
        \\set d [file join [pwd] .zig-cache ztcl-open-test]
        \\file delete -force $d
        \\file mkdir $d/sub
        \\file mkdir $d/sub/Tool.app
        \\foreach n {a.txt b.EXE c.ps1 d.command e.desktop run} { set f [open $d/sub/$n w]; close $f }
    ));
    // In host mode the opener gets the normal host path. `.zig-cache` can
    // be a link to a shared cache, as in the worktrees of the lander, and
    // the host path is the real one: only the end from the folder of the
    // test is sure.
    _ = try it.eval("ztcl::open $d/sub/../sub/a.txt");
    try std.testing.expect(std.mem.endsWith(u8, launched, try testkit.ownIn(it.alloc(), "/.zig-cache/ztcl-open-test/sub/a.txt")));
    const os = @import("builtin").os.tag;
    if (os != .windows and os != .macos and os != .linux) {
        // Only Windows, macOS, and Linux have the host path of a file in
        // the jail.
        _ = try it.eval("file delete -force $d");
        return;
    }
    try tcl.fsroot.setRoot(&it, try testkit.own(it.alloc(), ".zig-cache/ztcl-open-test"));
    launched = "";
    _ = try it.eval("ztcl::open sub/../sub/a.txt");
    try std.testing.expect(std.mem.endsWith(u8, launched, try testkit.ownIn(it.alloc(), "/.zig-cache/ztcl-open-test/sub/a.txt")));
    try std.testing.expect(launched[0] == '/' or launched[1] == ':');
    _ = try it.eval("ztcl::open sub");
    try std.testing.expect(std.mem.endsWith(u8, launched, try testkit.ownIn(it.alloc(), "/.zig-cache/ztcl-open-test/sub")));
    if (@import("builtin").os.tag == .windows) {
        try std.testing.expectEqualStrings("{ZTCL OPEN BLOCKED} {ZTCL OPEN BLOCKED} {POSIX ENOENT {no such file or directory}}", try it.str(try it.eval(
            \\set r {}
            \\foreach p {sub/b.EXE /sub/c.ps1 sub/none.txt} { catch {ztcl::open $p}; lappend r $::errorCode }
            \\set r
        )));
    }
    if (@import("builtin").os.tag == .macos) {
        try std.testing.expectEqualStrings("{ZTCL OPEN BLOCKED} {ZTCL OPEN BLOCKED} {POSIX ENOENT {no such file or directory}}", try it.str(try it.eval(
            \\set r {}
            \\foreach p {sub/d.command /sub/Tool.app sub/none.txt} { catch {ztcl::open $p}; lappend r $::errorCode }
            \\set r
        )));
    }
    if (@import("builtin").os.tag == .linux) {
        _ = try it.eval("file attributes sub/run -permissions 0755");
        try std.testing.expectEqualStrings("{ZTCL OPEN BLOCKED} {ZTCL OPEN BLOCKED} {POSIX ENOENT {no such file or directory}}", try it.str(try it.eval(
            \\set r {}
            \\foreach p {sub/e.desktop /sub/run sub/none.txt} { catch {ztcl::open $p}; lappend r $::errorCode }
            \\set r
        )));
    }
    // The jail holds: a path out of the root is an error.
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("catch {ztcl::open ../../build.zig}")));
    try tcl.fsroot.setHost(&it);
    _ = try it.eval(try testkit.own(it.alloc(), "file delete -force [file join [pwd] .zig-cache ztcl-open-test]"));
}

test "ztcl::open: the scheme of a URL, and the blocked file types" {
    const l = tcl.launch;
    try std.testing.expectEqualStrings("https", l.schemeOf("https://a").?);
    try std.testing.expect(l.schemeOf("C:/a.txt") == null);
    try std.testing.expect(l.schemeOf("a/b:c") == null);
    try std.testing.expect(l.isBlocked("C:/x/setup.Exe"));
    try std.testing.expect(l.isBlocked("run.bat"));
    try std.testing.expect(!l.isBlocked("C:/x.exe/notes.txt"));
    try std.testing.expect(!l.isBlocked("README"));
}

test "ztcl::open: the shell of Windows fails on a missing file, with no dialog" {
    if (@import("builtin").os.tag != .windows) return error.SkipZigTest;
    try std.testing.expect(!(try tcl.launch.win.shellOpen(std.testing.allocator, "C:/ztcl-no-such-folder/none.txt")));
}

test "ztcl::win::registry: the keys of the allow list" {
    const r = tcl.winreg;
    const a = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const aa = arena.allocator();
    const k = (try r.parseKey(aa, "hkcu/Software//App/x")).?;
    try std.testing.expectEqual(@as(usize, 1), k.root);
    try std.testing.expect(std.mem.eql(u8, k.path, "Software" ++ [_]u8{'\x5c'} ++ "App" ++ [_]u8{'\x5c'} ++ "x"));
    try std.testing.expect((try r.parseKey(aa, "HKEY_NOWHERE/a")) == null);
    const list = [_][]const u8{"HKEY_CURRENT_USER/Software/App"};
    try std.testing.expect(try r.allowed(aa, &list, (try r.parseKey(aa, "HKCU/software/app")).?));
    try std.testing.expect(try r.allowed(aa, &list, (try r.parseKey(aa, "HKCU/Software/App/Sub")).?));
    try std.testing.expect(!try r.allowed(aa, &list, (try r.parseKey(aa, "HKCU/Software/AppX")).?));
    try std.testing.expect(!try r.allowed(aa, &list, (try r.parseKey(aa, "HKLM/Software/App")).?));
    try std.testing.expect(!try r.allowed(aa, &.{}, (try r.parseKey(aa, "HKCU/Software/App")).?));
}

test "ztcl::win::registry: set, get, type, keys, values, and delete" {
    if (!tcl.winreg.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const list = [_][]const u8{"HKEY_CURRENT_USER/Software/ztcl-test"};
    it.hosts.registry_allow = &list;
    try it.allow(@backingInt(tcl.interp.Capability.registry));
    const ev = struct {
        fn f(i: *tcl.Interp, s: []const u8) ![]const u8 {
            return i.str(try i.eval(s));
        }
    }.f;
    _ = try ev(&it, "catch {ztcl::win::registry delete HKCU/Software/ztcl-test}");
    _ = try ev(&it, "set k HKCU/Software/ztcl-test/a");
    _ = try ev(&it, "ztcl::win::registry set $k s {hello world}");
    _ = try ev(&it, "ztcl::win::registry set $k n 42 dword");
    _ = try ev(&it, "ztcl::win::registry set $k q -5 qword");
    _ = try ev(&it, "ztcl::win::registry set $k m {one {two three}} multi_sz");
    _ = try ev(&it, "ztcl::win::registry set $k b [binary format c3 {1 255 0}] binary");
    _ = try ev(&it, "ztcl::win::registry set $k/sub");
    try std.testing.expectEqualStrings("{hello world} 42 -5 {one {two three}} sz dword multi_sz binary 3 1", try ev(&it, "list [ztcl::win::registry get $k s] [ztcl::win::registry get $k n] [ztcl::win::registry get $k q] [ztcl::win::registry get $k m] [ztcl::win::registry type $k s] [ztcl::win::registry type $k n] [ztcl::win::registry type $k m] [ztcl::win::registry type $k b] [string length [ztcl::win::registry get $k b]] [string equal [ztcl::win::registry get $k b] [binary format c3 {1 255 0}]]"));
    try std.testing.expectEqualStrings("b m n q s", try ev(&it, "lsort [ztcl::win::registry values $k]"));
    try std.testing.expectEqualStrings("sub", try ev(&it, "ztcl::win::registry keys $k"));
    try std.testing.expectEqualStrings("s", try ev(&it, "ztcl::win::registry values $k {[s]*}"));
    _ = try ev(&it, "ztcl::win::registry delete $k s");
    try std.testing.expectEqualStrings("ZTCL REGISTRY NOENT", try ev(&it, "catch {ztcl::win::registry get $k s}; set ::errorCode"));
    try std.testing.expectEqualStrings("ZTCL REGISTRY DENIED", try ev(&it, "catch {ztcl::win::registry get HKCU/Software/Microsoft x}; set ::errorCode"));
    _ = try ev(&it, "ztcl::win::registry delete HKCU/Software/ztcl-test");
    try std.testing.expectEqualStrings("ZTCL REGISTRY NOENT", try ev(&it, "catch {ztcl::win::registry keys HKCU/Software/ztcl-test}; set ::errorCode"));
}

test "package registry: the registry command of Tcl on the keys of the allow list" {
    if (!tcl.winreg.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const list = [_][]const u8{"HKEY_CURRENT_USER\\Software\\ztcl-test-tcl"};
    it.hosts.registry_allow = &list;
    try it.setTclVersion(.v9_1);
    try it.allow(@backingInt(tcl.interp.Capability.registry) | @backingInt(tcl.interp.Capability.package));
    const ev = struct {
        fn f(i: *tcl.Interp, s: []const u8) ![]const u8 {
            return i.str(try i.eval(s));
        }
    }.f;
    // Tcl 9.1 has `tcl::registry` with no package, and the version 1.4
    // of the package `registry`; Tcl 8.6 has 1.3.5.
    try std.testing.expectEqualStrings("1.4 9.1.0", try ev(&it, "list [package require registry] [package require tcl::registry]"));
    try std.testing.expectEqualStrings("wrong # args: should be \"tcl::registry -32bit delete keyName ?valueName?\"", try ev(&it, "catch {tcl::registry -32bit d} m; set m"));
    _ = try ev(&it, "set k {HKEY_CURRENT_USER\\Software\\ztcl-test-tcl}; registry delete $k");
    _ = try ev(&it, "registry set $k\\\\a s hello; registry set $k\\\\a d 0x20 dword_big_endian; registry set $k\\\\a m {x {} y} multi_sz; registry set $k\\\\a n 1 24");
    try std.testing.expectEqualStrings("hello 32 x 24 1 dword_big_endian", try ev(&it, "list [registry get $k\\\\a s] [registry get $k\\\\a d] [registry get $k\\\\a m] [registry type $k\\\\a n] [registry get $k\\\\a n] [registry type $k\\\\a d]"));
    // A name with no pattern character needs only the key below.
    try std.testing.expectEqualStrings("ztcl-test-tcl", try ev(&it, "registry keys {HKEY_CURRENT_USER\\Software} ztcl-test-tcl"));
    try std.testing.expectEqualStrings("unable to open key: Access is denied.", try ev(&it, "catch {registry keys {HKEY_CURRENT_USER\\Software} ztcl-test*} m; set m"));
    try std.testing.expectEqualStrings("unable to open key: Access is denied.", try ev(&it, "catch {registry get {\\\\host\\HKEY_CURRENT_USER\\Software\\ztcl-test-tcl} x} m; set m"));
    try std.testing.expectEqualStrings("bad root name \"HKEY_C\": must be HKEY_LOCAL_MACHINE, HKEY_USERS, HKEY_CLASSES_ROOT, HKEY_CURRENT_USER, HKEY_CURRENT_CONFIG, HKEY_PERFORMANCE_DATA, or HKEY_DYN_DATA", try ev(&it, "catch {registry get HKEY_C x} m; set m"));
    try std.testing.expectEqualStrings("ZTCL REGISTRY DENIED", try ev(&it, "catch {registry broadcast Environment}; set ::errorCode"));
    _ = try ev(&it, "registry delete $k; registry delete $k");
    try std.testing.expectEqualStrings("", try ev(&it, "registry keys {HKEY_CURRENT_USER\\Software} ztcl-test-tcl"));
}

test "package dde: a server, a client of the allow list, a safe child, and the strict flag" {
    if (!tcl.dde.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const ev = struct {
        fn f(i: *tcl.Interp, s: []const u8) ![]const u8 {
            return i.str(try i.eval(s));
        }
    }.f;
    const C = tcl.interp.Capability;
    try it.setTclVersion(.v9_1);
    // No command and no package without the capability.
    try it.allow(@backingInt(C.package) | @backingInt(C.interp));
    try std.testing.expectEqualStrings("1 {can't find package dde} {TCL PACKAGE UNFOUND}", try ev(&it, "list [catch {package require dde} m o] $m [dict get $o -errorcode]"));
    try std.testing.expectEqualStrings("no library with prefix \"Dde\" is loaded statically", try ev(&it, "catch {load {} Dde} m; set m"));
    try it.allow(@backingInt(C.dde));
    try std.testing.expectEqualStrings("1.5.0 {{{} Dde}} {}", try ev(&it, "list [package require dde] [info loaded {}] [info loaded {} Dde]"));
    const name = try std.fmt.allocPrint(std.testing.allocator, "ztcl-unit-{d}", .{std.os.windows.GetCurrentProcessId()});
    defer std.testing.allocator.free(name);
    try it.setVar("::n", .{ .str = name });
    try std.testing.expectEqualStrings(name, try ev(&it, "dde servername -- $n"));
    try std.testing.expectEqualStrings("{TclEval $n}", try ev(&it, "string map [list $n {$n}] [dde services TclEval $n]"));
    // An empty allow list reaches no service.
    try std.testing.expectEqualStrings("ZTCL DDE DENIED", try ev(&it, "catch {dde eval $n set n}; set ::errorCode"));
    const list = [_][]const u8{"TclEval"};
    it.hosts.dde_allow = &list;
    try std.testing.expectEqualStrings("6 1 boom 7", try ev(&it, "set v 7; list [dde eval $n expr 2*3] [catch {dde eval $n error boom} m] $m [dde request TclEval $n v]"));
    // A safe child has `dde` as a hidden command, and its handler gets
    // each script.
    _ = try ev(&it, "interp create -safe c; c invokehidden load {} Dde; c eval {proc H {s} {return \"got $s\"}}");
    try std.testing.expectEqualStrings("1 {got puts hi} 1", try ev(&it, "list [catch {c eval dde}] [dde eval [c invokehidden dde servername -handler H $n.c] puts hi] [catch {dde request TclEval $n.c v}]"));
    _ = try ev(&it, "interp delete c");
    // The strict flag makes -handler a need of servername.
    it.dde_strict = true;
    try std.testing.expectEqualStrings("ZTCL DDE HANDLER", try ev(&it, "catch {dde servername $n.s}; set ::errorCode"));
}

test "ztcl::open: the open program of macOS fails on a missing file" {
    if (@import("builtin").os.tag != .macos) return error.SkipZigTest;
    try std.testing.expect(!tcl.launch.mac.open(std.testing.allocator, "/ztcl-no-such-folder/none.txt"));
}

test "ztcl::win::credential: the allow list, the arguments, and the structure of an item" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.credential));
    try std.testing.expectEqualStrings("ZTCL WIN DENIED", try it.str(try it.eval("catch {ztcl::win::credential get org.example.app me}; set ::errorCode")));
    const list = [_][]const u8{"org.example.app"};
    it.hosts.credential_allow = &list;
    try std.testing.expectEqualStrings("a service is a name with no \"/\"", try it.str(try it.eval("catch {ztcl::win::credential get a/b me} m; set m")));
    try std.testing.expectEqualStrings("bad option \"read\": must be delete, get, or set", try it.str(try it.eval("catch {ztcl::win::credential read org.example.app me} m; set m")));
    try std.testing.expectEqualStrings("ZTCL WIN LENGTH", try it.str(try it.eval("catch {ztcl::win::credential set org.example.app me [string repeat x 3000]}; set ::errorCode")));
    if (@import("builtin").os.tag != .windows) {
        try std.testing.expectEqualStrings("ZTCL WIN UNAVAILABLE", try it.str(try it.eval("catch {ztcl::win::credential get org.example.app me}; set ::errorCode")));
        return;
    }
    const wc = @import("wincred.zig");
    try std.testing.expectEqual(@as(usize, 80), @sizeOf(wc.CREDENTIALW));
    const target = try wc.targetName(std.testing.allocator, "org.example.app", "me");
    defer std.testing.allocator.free(target);
    try std.testing.expectEqualSlices(u16, std.unicode.utf8ToUtf16LeStringLiteral("org.example.app/me"), target);
    const c = wc.credentialOf(target.ptr, target.ptr, "s3cret");
    try std.testing.expectEqual(@as(u32, 6), c.CredentialBlobSize);
    try std.testing.expectEqual(@as(u32, 1), c.Type);
    // A missing item: a read of the store, with no write.
    try std.testing.expectEqualStrings("ZTCL WIN NOTFOUND", try it.str(try it.eval("catch {ztcl::win::credential get org.example.app no-such-account-of-the-tests} m; set ::errorCode")));
}

test "ztcl::win::credential writes, reads, and deletes an item with ZTCL_TEST_CREDENTIAL=1" {
    // A write changes the credential store of the user, so it runs only
    // when the environment asks for it.
    if (@import("builtin").os.tag != .windows) return error.SkipZigTest;
    const W = struct {
        extern "kernel32" fn GetEnvironmentVariableW(name: [*:0]const u16, buf: [*]u16, size: u32) callconv(.winapi) u32;
    };
    var buf: [8]u16 = undefined;
    if (W.GetEnvironmentVariableW(std.unicode.utf8ToUtf16LeStringLiteral("ZTCL_TEST_CREDENTIAL"), &buf, buf.len) == 0) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.credential));
    const list = [_][]const u8{"org.ztcl.test"};
    it.hosts.credential_allow = &list;
    _ = try it.eval("ztcl::win::credential set org.ztcl.test me {a secret}");
    try std.testing.expectEqualStrings("a secret", try it.str(try it.eval("ztcl::win::credential get org.ztcl.test me")));
    _ = try it.eval("ztcl::win::credential delete org.ztcl.test me");
    try std.testing.expectEqualStrings("ZTCL WIN NOTFOUND", try it.str(try it.eval("catch {ztcl::win::credential get org.ztcl.test me}; set ::errorCode")));
}

test "ztcl::win::folder gives the known folders of the user" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.env));
    try std.testing.expect(std.mem.startsWith(u8, try it.str(try it.eval("catch {ztcl::win::folder trash} m; set m")), "bad folder \"trash\": must be appdata, desktop,"));
    if (@import("builtin").os.tag != .windows) {
        try std.testing.expectEqualStrings("ZTCL WIN UNAVAILABLE", try it.str(try it.eval("catch {ztcl::win::folder documents}; set ::errorCode")));
        return;
    }
    const local = try it.str(try it.eval("ztcl::win::folder localappdata"));
    try std.testing.expect(std.mem.indexOf(u8, local, "/AppData/Local") != null);
    try std.testing.expect(std.mem.indexOfScalar(u8, local, '\\') == null);
    try std.testing.expect((try it.str(try it.eval("ztcl::win::folder programfiles"))).len > 3);
}

test "ztcl::mac: the allow lists of the keychain and of the defaults" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.keychain) | @backingInt(tcl.interp.Capability.defaults));
    // An empty list reaches no service and no domain.
    try std.testing.expectEqualStrings("ZTCL MAC DENIED", try it.str(try it.eval("catch {ztcl::mac::keychain get org.example.app me}; set ::errorCode")));
    try std.testing.expectEqualStrings("ZTCL MAC DENIED", try it.str(try it.eval("catch {ztcl::mac::defaults get org.example.app k}; set ::errorCode")));
    const list = [_][]const u8{"org.ztcl.test"};
    it.hosts.keychain_allow = &list;
    it.hosts.defaults_allow = &list;
    try std.testing.expectEqualStrings("ZTCL MAC DENIED", try it.str(try it.eval("catch {ztcl::mac::keychain get org.ztcl.test.other me}; set ::errorCode")));
    try std.testing.expectEqualStrings("bad option \"read\": must be delete, get, or set", try it.str(try it.eval("catch {ztcl::mac::defaults read org.ztcl.test k} m; set m")));
    if (@import("builtin").os.tag != .macos) {
        try std.testing.expectEqualStrings("ZTCL MAC UNAVAILABLE", try it.str(try it.eval("catch {ztcl::mac::defaults get org.ztcl.test k}; set ::errorCode")));
        return;
    }
    // The calls of the system run only with ZTCL_TEST_MAC=1, as in CI:
    // a keychain can ask the user on a desktop.
    const v = std.c.getenv("ZTCL_TEST_MAC") orelse return error.SkipZigTest;
    if (v[0] != '1') return error.SkipZigTest;
    _ = try it.eval("ztcl::mac::defaults set org.ztcl.test greeting {héllo}");
    try std.testing.expectEqualStrings("héllo", try it.str(try it.eval("ztcl::mac::defaults get org.ztcl.test greeting")));
    _ = try it.eval("ztcl::mac::defaults delete org.ztcl.test greeting");
    try std.testing.expectEqualStrings("", try it.str(try it.eval("ztcl::mac::defaults get org.ztcl.test greeting")));
    _ = try it.eval("ztcl::mac::keychain set org.ztcl.test tester s3cret");
    _ = try it.eval("ztcl::mac::keychain set org.ztcl.test tester s3cret2");
    try std.testing.expectEqualStrings("s3cret2", try it.str(try it.eval("ztcl::mac::keychain get org.ztcl.test tester")));
    _ = try it.eval("ztcl::mac::keychain delete org.ztcl.test tester");
    try std.testing.expectEqualStrings("ZTCL MAC NOTFOUND", try it.str(try it.eval("catch {ztcl::mac::keychain get org.ztcl.test tester}; set ::errorCode")));
}

var notified: [3][128]u8 = undefined;
var notified_len: [3]usize = .{ 0, 0, 0 };

fn recordNote(_: ?*anyopaque, note: *const tcl.notify.Note) bool {
    for ([_][]const u8{ note.title, note.subtitle, note.body }, 0..) |s, k| {
        @memcpy(notified[k][0..s.len], s);
        notified_len[k] = s.len;
    }
    return !std.mem.eql(u8, note.title, "fail");
}

test "ztcl::notify gives the texts to the notifier" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.notify));
    it.hosts.notify = .{ .show = recordNote };
    _ = try it.eval("ztcl::notify Build -subtitle ztcl -body {all \"tests\" pass}");
    try std.testing.expectEqualStrings("Build", notified[0][0..notified_len[0]]);
    try std.testing.expectEqualStrings("ztcl", notified[1][0..notified_len[1]]);
    try std.testing.expectEqualStrings("all \"tests\" pass", notified[2][0..notified_len[2]]);
    try std.testing.expectEqualStrings("ZTCL NOTIFY FAILED", try it.str(try it.eval("catch {ztcl::notify fail}; set ::errorCode")));
    try std.testing.expectEqualStrings("ZTCL NOTIFY TEXT", try it.str(try it.eval("catch {ztcl::notify {}}; set ::errorCode")));
    try std.testing.expectEqualStrings("ZTCL NOTIFY LENGTH", try it.str(try it.eval("catch {ztcl::notify [string repeat x 300]}; set ::errorCode")));
    try std.testing.expectEqualStrings("bad option \"-icon\": must be -body or -subtitle", try it.str(try it.eval("catch {ztcl::notify a -icon b} m; set m")));
}

test "ztcl::notify: the texts are arguments of the script of osascript" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const argv = try tcl.notify.osascriptArgs(arena.allocator(), &.{ .title = "a\" & (do shell script \"x\")", .body = "b", .subtitle = "c" });
    try std.testing.expectEqualStrings("/usr/bin/osascript", std.mem.span(argv[0].?));
    // The script is the fixed lines, and the texts come after them.
    try std.testing.expectEqualStrings("on run argv", std.mem.span(argv[2].?));
    try std.testing.expectEqualStrings("a\" & (do shell script \"x\")", std.mem.span(argv[7].?));
    try std.testing.expectEqualStrings("b", std.mem.span(argv[8].?));
    try std.testing.expectEqualStrings("c", std.mem.span(argv[9].?));
    try std.testing.expect(argv[10] == null);
}

test "ztcl::notify: the body of freedesktop has the subtitle first" {
    const a = std.testing.allocator;
    const cases = [_]struct { tcl.notify.Note, bool, []const u8 }{
        .{ .{ .title = "t" }, false, "" },
        .{ .{ .title = "t", .body = "b" }, false, "b" },
        .{ .{ .title = "t", .subtitle = "s" }, false, "s" },
        .{ .{ .title = "t", .subtitle = "s", .body = "b" }, false, "s\nb" },
        .{ .{ .title = "t", .body = "<a & b>" }, true, "&lt;a &amp; b&gt;" },
    };
    for (cases) |c| {
        const got = try tcl.notify.freedesktopBody(a, &c[0], c[1]);
        defer a.free(got);
        try std.testing.expectEqualStrings(c[2], got);
    }
}
