//! Tests of `exec`, `pid`, and pipeline channels on Windows
//! (`proc_windows.zig`). The programs are `cmd.exe`, `findstr.exe`,
//! `whoami.exe`, and `ping.exe` of the system folder, and no test opens
//! a window or a network connection to another machine.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const tcl = @import("ztcl.zig");
const testkit = @import("testkit.zig");
const pw = @import("proc_windows.zig");
const t = std.testing;

const on = builtin.os.tag == .windows and pw.supported;
const env = [_][:0]const u8{ "PATH=C:\\Windows\\System32", "SystemRoot=C:\\Windows" };

fn setup(it: *tcl.Interp, allow: ?[]const []const u8) !void {
    try it.init(t.allocator);
    it.hosts.exec = .{ .env = &env, .allow = allow };
    try it.allow(@backingInt(tcl.interp.Capability.exec) | @backingInt(tcl.interp.Capability.channels));
}

const ev = @import("testkit.zig").eval;

extern "shell32" fn CommandLineToArgvW(line: [*:0]const u16, n: *c_int) callconv(.winapi) ?[*][*:0]u16;
extern "kernel32" fn LocalFree(p: ?*anyopaque) callconv(.winapi) ?*anyopaque;

fn collect(ctx: ?*anyopaque, bytes: []const u8) void {
    const out: *std.ArrayList(u8) = @ptrCast(@alignCast(ctx.?));
    out.appendSlice(t.allocator, bytes) catch {};
}

test "exec on Windows: -ignorestderr gives the error output of the program to puts stderr" {
    if (!on) return error.SkipZigTest;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(t.allocator);
    var it: tcl.Interp = undefined;
    try setup(&it, null);
    defer it.deinit();
    it.output = .{ .ctx = &out, .write = collect };
    try t.expectEqualStrings("0 out", try ev(&it, "list [catch {exec -ignorestderr cmd.exe /c {echo oops 1>&2& echo out}} m] $m"));
    try t.expectEqualStrings("oops", std.mem.trim(u8, out.items, " \r\n"));
}

test "exec on Windows: the command line gives each argument back to CommandLineToArgvW" {
    if (!on) return error.SkipZigTest;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const words = [_][]const u8{ "C:\\Program Files\\x.exe", "plain", "two words", "", "say \"hi\"", "end\\", "dir with\\", "a\\\\\"b", "tab\there", "\"", "\"\"", "a=\"b\"", "x\\\"y\\" };
    const line = try pw.commandLine(a, &words);
    const w = try std.unicode.utf8ToUtf16LeAllocZ(a, line);
    var n: c_int = 0;
    const argv = CommandLineToArgvW(w.ptr, &n) orelse return error.NoArgv;
    defer _ = LocalFree(@ptrCast(argv));
    try t.expectEqual(@as(c_int, words.len), n);
    for (words, 0..) |want, i| {
        const got = try std.unicode.utf16LeToUtf8Alloc(a, std.mem.span(argv[i]));
        try t.expectEqualStrings(want, got);
    }
}

test "exec on Windows: programs, a pipeline, redirections, and the status" {
    if (!on) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try setup(&it, null);
    defer it.deinit();
    try t.expectEqualStrings("hello", try ev(&it, "exec cmd.exe /c echo hello"));
    // A pipeline, and the text of << for the first program.
    try t.expectEqualStrings("a b", try ev(&it, "exec cmd.exe /c {echo a b} | findstr a"));
    try t.expectEqualStrings("two", try ev(&it, "exec findstr w << \"one\\ntwo\\n\""));
    // The status and the error output.
    try t.expectEqualStrings("1 CHILDSTATUS", try ev(&it, "list [catch {exec cmd.exe /c exit 3}] [lindex $::errorCode 0]"));
    try t.expectEqualStrings("3", try ev(&it, "lindex $::errorCode 2"));
    try t.expectEqualStrings("1 oops", try ev(&it, "list [catch {exec cmd.exe /c {echo oops 1>&2}} m] [string trim $m]"));
    try t.expectEqualStrings("0 oops", try ev(&it, "list [catch {exec cmd.exe /c {echo oops 1>&2} 2>@1} m] [string trim $m]"));
    try t.expectEqualStrings("0", try ev(&it, "catch {exec -ignorestderr cmd.exe /c {echo oops 1>&2}}"));
    // A background program gives its pid, and pid gives this process.
    try t.expectEqualStrings("1 1", try ev(&it, "list [llength [exec cmd.exe /c exit 0 &]] [string is integer [pid]]"));
    // A program that does not exist.
    try t.expectEqualStrings("ENOENT", try ev(&it, "catch {exec nosuchprogram}; lindex $::errorCode 1"));
}

test "exec -encoding on Windows: the output in an encoding in Tcl 9.1" {
    if (!on) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try setup(&it, null);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    try t.expectEqualStrings("abc", try ev(&it, "exec -encoding ascii cmd.exe /c echo abc"));
    try t.expectEqualStrings("1 {unknown encoding \"nosuch\"}", try ev(&it, "list [catch {exec -encoding nosuch cmd.exe /c echo x} m] $m"));
    try t.expectEqualStrings("bad option \"-bogus\": must be -ignorestderr, -keepnewline, -encoding, or --", try ev(&it, "catch {exec -bogus x} m; set m"));
    try it.setTclVersion(.v8_6);
    try t.expectEqualStrings("bad option \"-encoding\": must be -ignorestderr, -keepnewline, or --", try ev(&it, "catch {exec -encoding ascii cmd.exe /c echo x} m; set m"));
}

test "exec on Windows: Tcl 9.1 writes << and reads the output in the system encoding" {
    if (!on) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try setup(&it, null);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    // One byte E9 goes to findstr and comes back: one character. UTF-8 in
    // one of the two ways gives two characters.
    try t.expectEqualStrings("233", try ev(&it, "encoding system iso8859-1; set x [exec findstr.exe ^ << \\xe9]; encoding system utf-8; scan $x %c"));
}

test "exec on Windows: a program gets SYSTEMROOT when the list of the embedder has none" {
    if (!on) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    // With no SYSTEMROOT, Winsock of the program can not open a socket.
    const bare = [_][:0]const u8{"PATH=C:\\Windows\\System32"};
    it.hosts.exec = .{ .env = &bare };
    try it.allow(@backingInt(tcl.interp.Capability.exec) | @backingInt(tcl.interp.Capability.channels));
    const dir = try ev(&it, "exec cmd.exe /c echo %SYSTEMROOT%");
    try t.expect(std.ascii.endsWithIgnoreCase(dir, "\\Windows"));
    // A SYSTEMROOT of the list stays, with no second one.
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const block = try pw.envBlockOf(arena.allocator(), &.{ "PATH=x", "SystemRoot=D:\\W" });
    const text = try std.unicode.wtf16LeToWtf8Alloc(arena.allocator(), block);
    try t.expectEqualStrings("PATH=x\x00SystemRoot=D:\\W\x00\x00", text);
}

test "exec on Windows: >@stdout and 2>@stderr give the standard handles of the process" {
    if (!on) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try setup(&it, null);
    defer it.deinit();
    // The descriptors 1 and 2 of the standard channels are no handles:
    // the program gets the standard handles of the process.
    try tcl.chan.useStdio(&it);
    try t.expectEqualStrings("0 0", try ev(&it, "list [catch {exec cmd.exe /c exit 0 >@stdout}] [catch {exec cmd.exe /c exit 0 2>@stderr}]"));
}

test "exec on Windows: the allowlist, batch files, and the PATH" {
    if (!on) return error.SkipZigTest;
    const allow = [_][]const u8{ "whoami", "C:/Windows/System32/cmd.exe" };
    var it: tcl.Interp = undefined;
    try setup(&it, &allow);
    defer it.deinit();
    try t.expect((try ev(&it, "exec whoami")).len > 0);
    // A full path of the list matches the bare name of the same file.
    try t.expectEqualStrings("hi", try ev(&it, "exec C:/Windows/System32/cmd.exe /c echo hi"));
    try t.expectEqualStrings("ZTCL EXEC DENIED", try ev(&it, "catch {exec findstr x << x}; set ::errorCode"));
    try t.expectEqualStrings("ZTCL EXEC DENIED", try ev(&it, "catch {exec relative/cmd.exe}; set ::errorCode"));
    it.hosts.exec.allow = null;
    // A batch file is refused before any process starts.
    const dir = try testkit.own(t.allocator, ".zig-cache/ztcl-exec-test");
    defer t.allocator.free(dir);
    const bat = try std.fmt.allocPrint(t.allocator, "{s}/x.bat", .{dir});
    defer t.allocator.free(bat);
    std.Io.Dir.cwd().createDirPath(t.io, dir) catch {};
    try std.Io.Dir.cwd().writeFile(t.io, .{ .sub_path = bat, .data = "@echo hi\r\n" });
    defer std.Io.Dir.cwd().deleteTree(t.io, dir) catch {};
    const full = try std.process.currentPathAlloc(t.io, t.allocator);
    defer t.allocator.free(full);
    const script = try std.fmt.allocPrint(t.allocator, "catch {{exec {{{s}/{s}/x.bat}}}} m; list $::errorCode $m", .{ full, dir });
    defer t.allocator.free(script);
    const got = try ev(&it, script);
    try t.expect(std.mem.startsWith(u8, got, "{ZTCL EXEC DENIED}"));
    try t.expect(std.mem.indexOf(u8, got, "cmd.exe") != null);
    // A program of the system folder runs with no PATH that names it, as
    // in Tcl (exec-win-7.3 of exec.test).
    const none = [_][:0]const u8{"PATH=C:\\NoSuchDir"};
    it.hosts.exec.env = &none;
    try t.expectEqualStrings("0", try ev(&it, "catch {exec whoami}"));
    // A copy of whoami as zprog.exe in the folder of the test: the search
    // finds it through a full entry of PATH, and skips an empty or a
    // relative entry and the working folder.
    const prog = try std.fmt.allocPrint(t.allocator, "{s}/zprog.exe", .{dir});
    defer t.allocator.free(prog);
    try std.Io.Dir.cwd().copyFile("C:/Windows/System32/whoami.exe", std.Io.Dir.cwd(), prog, t.io, .{});
    const full_dir = try std.fmt.allocPrintSentinel(t.allocator, "PATH=bin;;.\\x;{s}\\{s}", .{ full, dir }, 0);
    defer t.allocator.free(full_dir);
    const mixed = [_][:0]const u8{full_dir};
    it.hosts.exec.env = &mixed;
    try t.expectEqualStrings("0", try ev(&it, "catch {exec zprog}"));
    const rel_dir = try std.fmt.allocPrintSentinel(t.allocator, "PATH=.;{s}", .{dir}, 0);
    defer t.allocator.free(rel_dir);
    const rel = [_][:0]const u8{rel_dir};
    it.hosts.exec.env = &rel;
    try t.expectEqualStrings("1 POSIX", try ev(&it, "list [catch {exec zprog}] [lindex $::errorCode 0]"));
}

test "exec on Windows: the time limit ends the job with each process in it" {
    if (!on) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try setup(&it, null);
    defer it.deinit();
    it.hosts.exec.timeout_ms = 500;
    const t0 = pw.nowMs();
    // cmd.exe starts ping.exe, and the kill of the job ends both.
    try t.expectEqualStrings("1 CHILDKILLED SIGKILL", try ev(&it, "list [catch {exec cmd.exe /c ping -n 30 127.0.0.1}] [lindex $::errorCode 0] [lindex $::errorCode 2]"));
    try t.expect(pw.nowMs() - t0 < 10_000);
    try t.expectEqual(@as(usize, 0), it.execs.groups.items.len);
}

test "exec on Windows: a pipeline channel reads the output and gives the status at close" {
    if (!on) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try setup(&it, null);
    defer it.deinit();
    try t.expectEqualStrings("first second 1", try ev(&it,
        \\set f [open "|cmd.exe /c {echo first& echo second}" r]
        \\set a [string trim [gets $f]]
        \\set b [string trim [gets $f]]
        \\set n [llength [pid $f]]
        \\close $f
        \\list $a $b $n
    ));
    try t.expectEqualStrings("1 CHILDSTATUS", try ev(&it, "set f [open {|cmd.exe /c exit 2} r]; read $f; list [catch {close $f}] [lindex $::errorCode 0]"));
}

test "exec on Windows: auto_execok gives the path that exec runs, or an empty string" {
    if (!on) return error.SkipZigTest;
    const allow = [_][]const u8{"whoami"};
    var it: tcl.Interp = undefined;
    try setup(&it, &allow);
    defer it.deinit();
    // The extension comes from the lookup, and the result is a list of one path.
    try t.expectEqualStrings("1 1", try ev(&it, "set p [auto_execok whoami]; list [llength $p] [string match -nocase {C:*System32*whoami.exe} [lindex $p 0]]"));
    // No program, a program outside the allowlist, and a relative path.
    try t.expectEqualStrings("{} {} {} {}", try ev(&it, "list [auto_execok nosuchprogram] [auto_execok findstr] [auto_execok relative/cmd.exe] [auto_execok {}]"));
    // A lookup with no result leaves the error state of the script.
    try t.expectEqualStrings("A B", try ev(&it, "catch {error x {} {A B}}; auto_execok nosuchprogram; set ::errorCode"));
    try t.expectEqualStrings("0", try ev(&it, "info exists ::auto_execs"));
    try t.expectEqualStrings("wrong # args: should be \"auto_execok name\"", try ev(&it, "catch {auto_execok} m; set m"));
    // With no allowlist, `exec` runs the path.
    it.hosts.exec.allow = null;
    try t.expect((try ev(&it, "exec {*}[auto_execok whoami]")).len > 0);
    // The library of `package` keeps the command of `exec`.
    try it.allow(@backingInt(tcl.interp.Capability.package));
    try t.expectEqualStrings("1", try ev(&it, "llength [auto_execok whoami]"));
}

test "exec on Windows: a pipeline opened with the flag b is binary, as in tclsh" {
    if (!on) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try setup(&it, null);
    defer it.deinit();
    try t.expectEqualStrings("{lf binary} 1", try ev(&it,
        \\set f [open "|cmd.exe /c echo first" rb]
        \\set c [list [fconfigure $f -translation] [fconfigure $f -encoding]]
        \\set d [read $f]
        \\close $f
        \\list $c [string equal $d "first\r\n"]
    ));
}

test "tcl::process on Windows: list, status, purge, autopurge, and the exit codes" {
    if (!on) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try setup(&it, null);
    defer it.deinit();
    try it.setTclVersion(.v8_6);
    try t.expectEqualStrings("0", try ev(&it, "llength [info commands tcl::process]"));
    try it.setTclVersion(.v9_1);
    try t.expectEqualStrings("1 {}", try ev(&it, "list [tcl::process autopurge] [tcl::process list]"));
    try t.expectEqualStrings("0 1 {}", try ev(&it, "tcl::process autopurge 0; set pid [exec cmd.exe /c exit 0 &]; set s [lindex [tcl::process status -wait $pid] 1]; set l [llength [tcl::process list]]; tcl::process purge; list $s $l [tcl::process list]"));
    try t.expectEqualStrings("1", try ev(&it, "set pid [exec cmd.exe /c exit 3 &]; string match {1 {child process exited abnormally} {CHILDSTATUS * 3}} [lindex [tcl::process status -wait $pid] 1]"));
    // An exit code with the high bit is a kill, as in Tcl (process-7.3).
    try t.expectEqualStrings("1", try ev(&it, "set pid [exec cmd.exe /c exit -1 &]; string match {1 {child killed: unknown signal} {CHILDKILLED * {unknown signal} {unknown signal}}} [lindex [tcl::process status -wait $pid] 1]"));
    // The processes of a pipeline channel count too.
    try t.expectEqualStrings("1 0", try ev(&it, "tcl::process purge; set f [open {|cmd.exe /c exit 0}]; set p [pid $f]; set r [list [llength [tcl::process list]] [lindex [tcl::process status -wait $p] 1]]; close $f; set r"));
    try t.expectEqualStrings("{}", try ev(&it, "tcl::process purge; list [tcl::process list]"));
}

test "exec on Windows: auto_execok has the separators of the Tcl level (#2576)" {
    if (!on) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try setup(&it, null);
    defer it.deinit();
    const script =
        \\set r {}
        \\foreach n {whoami dir} {
        \\    set p [lindex [auto_execok $n] 0]
        \\    lappend r [string match */* $p] [string match {*\\*} $p]
        \\}
        \\lappend r [expr {[string length [exec {*}[auto_execok whoami]]] > 0}]
    ;
    try it.setTclVersion(.v8_6);
    try t.expectEqualStrings("1 0 1 0 1", try ev(&it, script));
    try it.setTclVersion(.v9_1);
    try t.expectEqualStrings("0 1 0 1 1", try ev(&it, script));
}

test "file executable on Windows: a file with the extension of a program (#2575)" {
    if (!on) return error.SkipZigTest;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file));
    try tcl.fsroot.setHost(&it);
    const dir = try std.fmt.allocPrint(t.allocator, "cd [file normalize .zig-cache/tmp/{s}]", .{tmp.sub_path});
    defer t.allocator.free(dir);
    _ = try ev(&it, dir);
    // The values of tclsh 8.6.16 and 9.1.0.
    try t.expectEqualStrings("a.exe 1 777 b.COM 1 777 c.cmd 1 777 d.Bat 1 777 e.ps1 0 666 f.exe.txt 0 666 .exe 0 666", try ev(&it,
        \\set r {}
        \\foreach n {a.exe b.COM c.cmd d.Bat e.ps1 f.exe.txt .exe} {
        \\    close [open $n w]
        \\    file stat $n s
        \\    lappend r $n [file executable $n] [format %o [expr {$s(mode) & 0o777}]]
        \\}
        \\set r
    ));
    try t.expectEqualStrings("a.exe b.COM c.cmd d.Bat", try ev(&it, "lsort [glob -types {f x} *]"));
    try t.expectEqualStrings("555", try ev(&it, "file attributes a.exe -readonly 1; file stat a.exe s; file attributes a.exe -readonly 0; format %o [expr {$s(mode) & 0o777}]"));
    // A folder keeps its bits.
    try t.expectEqualStrings("40777", try ev(&it, "file mkdir g.exe; file stat g.exe s; format %o $s(mode)"));
}

test "exec on Windows: a program that is missing is named with the separators of Windows (#2612)" {
    if (!on) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try setup(&it, null);
    defer it.deinit();
    try t.expectEqualStrings(
        "1 {couldn't execute \"C:\\no\\such\\x.exe\": no such file or directory} ENOENT",
        try ev(&it, "list [catch {exec C:/no/such/x.exe} m] $m [lindex $::errorCode 1]"),
    );
    try t.expectEqualStrings(
        "couldn't execute \"nosuchprogram\": no such file or directory",
        try ev(&it, "catch {exec nosuchprogram} m; set m"),
    );
}
