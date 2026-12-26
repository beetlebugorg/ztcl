//! Tests of `exec`: the allowlist, the search in PATH, the time limit,
//! the options, and the commands `tcl::process` and `ztcl::process wait`
//! for its background processes.
//!
//! proc_windows_tests.zig has the start of a program on Windows.
//! launch_tests.zig has `ztcl::open`.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("ztcl.zig");
const testkit = @import("testkit.zig");
const collect = testkit.collect;
const tmpFolder = testkit.tmpFolder;
const removeFolder = testkit.removeFolder;

test "tcl::process of Tcl 9.1: list, status, purge, autopurge" {
    if (!tcl.proc.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.exec) | @backingInt(tcl.interp.Capability.channels));
    try it.setTclVersion(.v8_6);
    try std.testing.expectEqualStrings("0", try it.str(try it.eval("llength [info commands tcl::process]")));
    try it.setTclVersion(.v9_1);
    try std.testing.expectEqualStrings("1 {}", try it.str(try it.eval("list [tcl::process autopurge] [tcl::process list]")));
    try std.testing.expectEqualStrings("0 1 {}", try it.str(try it.eval("tcl::process autopurge 0; set pid [exec /bin/sh -c {exit 0} &]; set s [lindex [tcl::process status -wait $pid] 1]; set l [llength [tcl::process list]]; tcl::process purge; list $s $l [tcl::process list]")));
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("set pid [exec /bin/sh -c {exit 3} &]; string match {1 {child process exited abnormally} {CHILDSTATUS * 3}} [lindex [tcl::process status -wait $pid] 1]")));
    try std.testing.expectEqualStrings("{wrong # args: should be \"tcl::process subcommand ?arg ...?\"}", try it.str(try it.eval("list [catch {tcl::process} m; set m]")));
    try std.testing.expectEqualStrings("1 1 1", try it.str(try it.eval("list [catch {tcl::process purge 99999999999}] [catch {tcl::process status {1 99999999999999999999}}] [catch {tcl::process status -1}]")));
}

test "ztcl::process wait: the end and the peak memory of a background process" {
    if (!tcl.proc.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.exec) | @backingInt(tcl.interp.Capability.channels));
    try it.setTclVersion(.v9_1);
    try std.testing.expectEqualStrings("exited 3 1", try testkit.eval(&it,
        \\set p [exec /bin/sh -c {exit 3} &]
        \\set d [ztcl::process wait $p]
        \\list [dict get $d state] [dict get $d code] [expr {[dict get $d peak] > 65536}]
    ));
    // The process ends before the next `exec`, which drops it from
    // `tcl::process`. The record stays for `wait`.
    try std.testing.expectEqualStrings("7 7 0", try testkit.eval(&it,
        \\set p [exec /bin/sh -c {exit 7} &]
        \\set a [dict get [ztcl::process wait $p] code]
        \\exec /bin/sh -c {exit 0}
        \\list $a [dict get [ztcl::process wait $p] code] [llength [tcl::process list]]
    ));
    // On Linux the peak of a program starts at the memory of this test
    // program, which the program with no work gives. So the other program
    // reads one block that is 64 MiB larger than that.
    try std.testing.expectEqualStrings("1", try testkit.eval(&it,
        \\set small [dict get [ztcl::process wait [exec /bin/sh -c {:} &]] peak]
        \\set n [expr {$small + 67108864}]
        \\set ok 1
        \\if {$n < 1073741824} {
        \\    set large [dict get [ztcl::process wait [exec /bin/sh -c "exec dd if=/dev/zero of=/dev/null bs=$n count=1 2>/dev/null" &]] peak]
        \\    set ok [expr {$large >= $n}]
        \\}
        \\set ok
    ));
    try std.testing.expectEqualStrings("{state running} {killed SIGKILL}", try testkit.eval(&it,
        \\set p [exec /bin/sh -c {exec sleep 30} &]
        \\set a [ztcl::process wait -timeout 20 $p]
        \\exec /bin/sh -c "kill -9 $p"
        \\set d [ztcl::process wait $p]
        \\list $a [list [dict get $d state] [dict get $d signal]]
    ));
    // The wait and the close of a channel give the same end, in each order.
    try std.testing.expectEqualStrings("9 {1 9} 9 {1 9} 9", try testkit.eval(&it,
        \\proc start {} {set c [open "|/bin/sh -c {echo hi; exit 9}"]; read $c; return $c}
        \\proc end {c} {list [catch {close $c} m o] [lindex [dict get $o -errorcode] 2]}
        \\set c [start]; set p [pid $c]
        \\set out [list [dict get [ztcl::process wait $p] code] [end $c]]
        \\set c [start]; set p [pid $c]
        \\lappend out [lindex [tcl::process status -wait $p] 1 2 2] [end $c] [dict get [ztcl::process wait $p] code]
    ));
    // Another wait took the status of the process: before the wait of the
    // script, and before the `exec` that drops the process from
    // `tcl::process`.
    for ([_][]const u8{ "", "exec /bin/sh -c {exit 0}" }) |between| {
        const pid = try std.fmt.parseInt(i32, try testkit.eval(&it, "set p [exec /bin/sh -c {exit 3} &]"), 10);
        _ = tcl.proc.waitPid(pid, true);
        _ = try testkit.eval(&it, between);
        try std.testing.expectEqualStrings("1 {ZTCL PROCESS PID} 1", try testkit.eval(&it,
            \\list [catch {ztcl::process wait $p} m o] [dict get $o -errorcode] [string match {the status of the process * is lost*} $m]
        ));
    }
    // A record is lost after 256 others.
    try std.testing.expectEqualStrings("0 {ZTCL PROCESS PID} 1", try testkit.eval(&it,
        \\set all {}
        \\for {set i 0} {$i < 260} {incr i} {
        \\    lappend all [set p [exec /bin/sh -c {exit 0} &]]
        \\    ztcl::process wait $p
        \\}
        \\exec /bin/sh -c {exit 0}
        \\list [dict get [ztcl::process wait [lindex $all end]] code] \
        \\    [expr {[catch {ztcl::process wait [lindex $all 0]} m o] ? [dict get $o -errorcode] : {}}] [string match {no record of the process *256 others*} $m]
    ));
    try std.testing.expectEqualStrings("{ZTCL PROCESS PID} {TCL LOOKUP INDEX option -x} {TCL VALUE PID}", try testkit.eval(&it,
        \\set out {}
        \\foreach c {{wait 1} {wait -x 1 2} {wait -1}} {catch {ztcl::process {*}$c} m o; lappend out [dict get $o -errorcode]}
        \\set out
    ));
}

test "exec -ignorestderr: the error output of the program goes where puts stderr writes" {
    if (!tcl.proc.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(std.testing.allocator);
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.output = .{ .ctx = &out, .write = collect };
    try it.allow(@backingInt(tcl.interp.Capability.exec) | @backingInt(tcl.interp.Capability.channels));
    try std.testing.expectEqualStrings("0 out", try it.str(try it.eval("list [catch {exec -ignorestderr /bin/sh -c {echo oops >&2; echo out}} m] $m")));
    try std.testing.expectEqualStrings("oops\n", out.items);
}

test "a redirection of an isolated exec needs the file capability, also with a root" {
    // The vm capability needs the KVM monitor, which is x86-64 only
    // (kvm.zig): on arm64, exec gives ZTCL EXEC NOVM before the check.
    if (!tcl.proc.supported or @import("builtin").os.tag != .linux or @import("builtin").cpu.arch != .x86_64) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    // A root folder and no `file`: the check runs at the parse of the
    // pipeline, before a guest starts.
    try it.allow(@backingInt(cap.exec) | @backingInt(cap.vm));
    it.hosts.exec = .{ .allow = &.{ "echo", "/usr/bin/cat" }, .timeout_ms = 5000, .env = &.{"PATH=/usr/bin:/bin"} };
    try tcl.fsroot.setRoot(&it, ".");
    try std.testing.expectEqualStrings("ZTCL EXEC POLICY", try it.str(try it.eval("catch {exec -isolation vm cat < build.zig} m o; dict get $o -errorcode")));
    try std.testing.expectEqualStrings("ZTCL EXEC POLICY", try it.str(try it.eval("catch {exec -isolation vm echo a > x.txt} m o; dict get $o -errorcode")));
}

test "auto_execok gives the path that exec runs, or an empty string" {
    if (!tcl.proc.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.exec));
    it.hosts.exec = .{ .allow = &.{"sh"}, .timeout_ms = 5000, .env = &.{"PATH=/usr/bin:/bin"} };
    try std.testing.expectEqualStrings("1 1", try it.str(try it.eval("set p [auto_execok sh]; list [llength $p] [string match /* [lindex $p 0]]")));
    // No program, a program outside the allowlist, and a relative path.
    try std.testing.expectEqualStrings("{} {} {} {}", try it.str(try it.eval("list [auto_execok nosuchprogram] [auto_execok cat] [auto_execok bin/sh] [auto_execok {}]")));
    // A lookup with no result leaves the error state of the script.
    try std.testing.expectEqualStrings("A B", try it.str(try it.eval("catch {error x {} {A B}}; auto_execok nosuchprogram; set ::errorCode")));
    try std.testing.expectEqualStrings("0", try it.str(try it.eval("info exists ::auto_execs")));
    // With no allowlist, `exec` runs the path.
    it.hosts.exec.allow = null;
    try std.testing.expectEqualStrings("ok", try it.str(try it.eval("exec {*}[auto_execok sh] -c {echo ok}")));
    // The library of `package` keeps the command of `exec`.
    try it.allow(@backingInt(cap.package));
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("llength [auto_execok sh]")));
}

test "pid gives the process id and the ids of a pipeline with exec" {
    if (!tcl.proc.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.exec) | @backingInt(cap.channels));
    try tcl.chan.useStdio(&it);
    it.hosts.exec = .{ .allow = &.{"sleep"}, .timeout_ms = 5000, .env = &.{"PATH=/usr/bin:/bin"} };
    const me = try std.fmt.allocPrint(std.testing.allocator, "{d}", .{tcl.sys.os.getpid()});
    defer std.testing.allocator.free(me);
    try std.testing.expectEqualStrings(me, try it.str(try it.eval("pid")));
    // A channel that is not a pipeline gives an empty list.
    try std.testing.expectEqualStrings("", try it.str(try it.eval("pid stdout")));
    try std.testing.expectEqualStrings("1 {can not find channel named \"nosuch\"}", try it.str(try it.eval("list [catch {pid nosuch} m] $m")));
    try std.testing.expectEqualStrings("1 {wrong # args: should be \"pid ?channelId?\"}", try it.str(try it.eval("list [catch {pid a b} m] $m")));
    // The ids are in the order of the pipeline.
    try std.testing.expectEqualStrings("2 1 1", try it.str(try it.eval(
        \\set f [open {|sleep 60 | sleep 60}]
        \\set ids [pid $f]
        \\list [llength $ids] [string is integer -strict [lindex $ids 0]] [string is integer -strict [lindex $ids 1]]
    )));
}

test "exec has an allowlist and a time limit, and leaves no process" {
    if (!tcl.proc.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    const linux = tcl.sys.os;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    // `file` and channels do not turn on `exec`.
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file) | @backingInt(cap.interp));
    try std.testing.expect(it.findCommand("exec") == null);
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("catch {open |echo}")));
    try std.testing.expectEqualStrings("{}", try it.str(try it.eval("interp create c; list [c eval {info commands exec}]")));
    try it.allow(@backingInt(cap.exec));
    // Android has /bin as a link to /system/bin, and no /usr/bin.
    it.hosts.exec = .{ .allow = &.{ "echo", if (@import("builtin").os.tag == .macos or @import("builtin").abi.isAndroid()) "/bin/cat" else "/usr/bin/cat", "sleep", "sh" }, .timeout_ms = 300, .env = &.{"PATH=/usr/bin:/bin"} };
    try std.testing.expectEqualStrings("a b", try it.str(try it.eval("exec echo a b")));
    try std.testing.expectEqualStrings("A", try it.str(try it.eval("exec echo A | cat")));
    try std.testing.expectEqualStrings("in", try it.str(try it.eval("exec cat << in")));
    // A program that is not in the list does not start.
    try std.testing.expectEqualStrings("1 {couldn't execute \"ls\": the embedder does not allow this program}", try it.str(try it.eval("list [catch {exec ls} m] $m")));
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("catch {exec echo x | tr x y}")));
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("catch {exec /bin/ls}")));
    // The words go to the program as they are. No shell reads them.
    try std.testing.expectEqualStrings("$HOME; ls `id`", try it.str(try it.eval("exec echo {$HOME; ls `id`}")));
    // The program gets only the environment of the embedder. The sh of
    // Android (mksh) marks HOME and SHELL for export with no value, so
    // only the lines with a value count.
    try std.testing.expectEqualStrings("PATH=/usr/bin:/bin", try it.str(try it.eval("exec sh -c {export -p | cut -d' ' -f2- | tr -d \\\"\\' | grep -v -e PWD -e OLDPWD -e SHLVL -e '^_=' | grep = ; true}")));
    // The time limit ends the program and each process that it made.
    const before = linux.getpid();
    _ = before;
    try std.testing.expectEqualStrings("1 {child killed: the time limit of 300 ms ended}", try it.str(try it.eval("list [catch {exec sh -c {sleep 60 & echo $! > /dev/null; wait}} m] $m")));
    // A background process ends with the interpreter.
    const pid_text = try it.str(try it.eval("exec sleep 60 &"));
    const pid = try std.fmt.parseInt(i32, pid_text, 10);
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.kill(pid, @fromBackingInt(@intCast(0)))));
    const pipe_pid = try std.fmt.parseInt(i32, try it.str(try it.eval("set f [open {|sleep 60} r]; pid $f")), 10);
    it.deinit();
    try std.testing.expectEqual(linux.E.SRCH, linux.errno(linux.kill(pid, @fromBackingInt(@intCast(0)))));
    try std.testing.expectEqual(linux.E.SRCH, linux.errno(linux.kill(pipe_pid, @fromBackingInt(@intCast(0)))));
    try it.init(std.testing.allocator);
}

fn execJail(it: *tcl.Interp, root: []const u8) !void {
    try it.init(std.testing.allocator);
    errdefer it.deinit();
    try tcl.fsroot.setRoot(it, root);
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file) | @backingInt(cap.exec));
}

test "a relative program path runs only in the tclsh mode, with no sandbox" {
    if (!tcl.proc.supported or !tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var name: [64:0]u8 = undefined;
    const dir = try tmpFolder(&name, "relexec");
    defer removeFolder(dir);
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file) | @backingInt(cap.exec));
    try tcl.fsroot.setHost(&it);
    const setup = try std.fmt.allocPrint(it.alloc(), "cd {{{s}}}; set f [open prog {{WRONLY CREAT}} 0755]; puts $f {{#!/bin/sh}}; puts $f {{printf ran}}; close $f", .{dir});
    _ = try it.eval(setup);
    const refused = "1 {couldn't execute \"./prog\": a program path must be a full path or a bare name}";
    // ztcl with no tclsh name refuses it.
    it.hosts.exec = .{ .timeout_ms = 5000, .env = &.{"PATH=/usr/bin:/bin"} };
    try std.testing.expectEqualStrings(refused, try it.str(try it.eval("list [catch {exec ./prog} m] $m")));
    // The tclsh mode runs it from the current folder.
    it.hosts.exec.relative = true;
    try std.testing.expectEqualStrings("ran ran", try it.str(try it.eval("list [exec ./prog] [exec ../[file tail [pwd]]/prog]")));
    // An allowlist of programs still refuses it, also in the tclsh mode.
    it.hosts.exec.allow = &.{"/bin/echo"};
    try std.testing.expectEqualStrings(refused, try it.str(try it.eval("list [catch {exec ./prog} m] $m")));
}

test "a relative program path stays refused in a root folder, also in the tclsh mode" {
    if (!tcl.proc.supported or !tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var name: [64:0]u8 = undefined;
    const root = try tmpFolder(&name, "relroot");
    defer removeFolder(root);
    var it: tcl.Interp = undefined;
    try execJail(&it, root);
    defer it.deinit();
    it.hosts.exec = .{ .timeout_ms = 2000, .env = &.{"PATH=/usr/bin:/bin"}, .relative = true };
    _ = try it.eval("set f [open /prog {WRONLY CREAT} 0755]; puts $f {#!/bin/sh}; puts $f {printf planted}; close $f");
    try std.testing.expectEqualStrings("1 {couldn't execute \"./prog\": a program path must be a full path or a bare name}", try it.str(try it.eval("list [catch {exec ./prog} m] $m")));
}

test "the exec allowlist checks the file that runs" {
    if (!tcl.proc.supported or !tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var name: [64:0]u8 = undefined;
    const root = try tmpFolder(&name, "allow");
    defer removeFolder(root);
    var it: tcl.Interp = undefined;
    try execJail(&it, root);
    defer it.deinit();
    it.hosts.exec = .{ .allow = &.{"/bin/echo"}, .timeout_ms = 2000, .env = &.{"PATH=/usr/bin:/bin"} };
    // The script writes a program at the path of the allowed program.
    _ = try it.eval("file mkdir /bin; set f [open /bin/echo {WRONLY CREAT} 0755]; puts $f {#!/bin/sh}; puts $f {printf planted}; close $f");
    // The word is a host path, so the host program runs.
    try std.testing.expectEqualStrings("real", try it.str(try it.eval("exec /bin/echo real")));
    // A relative word names no host file.
    try std.testing.expectEqualStrings("1 {couldn't execute \"bin/echo\": a program path must be a full path or a bare name}", try it.str(try it.eval("list [catch {exec bin/echo} m] $m")));
    // A bare name that the PATH of the embedder finds in the root folder
    // does not run, also with an allowlist that names it.
    const pa = try std.fmt.allocPrintSentinel(it.alloc(), "PATH={s}/bin:/usr/bin", .{root}, 0);
    it.hosts.exec = .{ .allow = &.{ "echo", "/bin/echo" }, .timeout_ms = 2000, .env = &.{pa} };
    try std.testing.expectEqualStrings("1 {couldn't execute \"echo\": the program is in the root folder} {ZTCL EXEC DENIED}", try it.str(try it.eval("list [catch {exec echo x} m] $m $::errorCode")));
    it.hosts.exec.allow = null;
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("catch {exec echo x}")));
    try std.testing.expectEqualStrings("1", try it.str(try it.eval(try std.fmt.allocPrint(it.alloc(), "catch {{exec {s}/bin/echo x}}", .{root}))));
    // `allow_root` lists a file below the root, and the script runs it.
    it.hosts.exec = .{ .allow = &.{}, .allow_root = &.{"/bin/echo"}, .timeout_ms = 2000, .env = &.{"PATH=/usr/bin:/bin"} };
    try std.testing.expectEqualStrings("planted", try it.str(try it.eval("exec /bin/echo")));
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("catch {exec /bin/sh -c {printf x}}")));
}

test "an allowlist entry of a multi-call binary allows only its own command (#931)" {
    if (!tcl.proc.supported or !tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var name: [64:0]u8 = undefined;
    const dir = try tmpFolder(&name, "multicall");
    defer removeFolder(dir);
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file) | @backingInt(cap.exec));
    try tcl.fsroot.setHost(&it);
    // Two names of one program, as the commands of toybox and busybox:
    // links a and b to /bin/sh.
    const setup = try std.fmt.allocPrint(it.alloc(), "set d {{{s}}}; file link -symbolic $d/a /bin/sh; file link -symbolic $d/b /bin/sh", .{dir});
    _ = try it.eval(setup);
    const allow = try std.fmt.allocPrint(it.alloc(), "{s}/a", .{dir});
    const path = try std.fmt.allocPrintSentinel(it.alloc(), "PATH={s}:/usr/bin:/bin", .{dir}, 0);
    it.hosts.exec = .{ .allow = &.{allow}, .timeout_ms = 5000, .env = &.{path} };
    try std.testing.expectEqualStrings("ok ok", try it.str(try it.eval("list [exec $d/a -c {echo ok}] [exec a -c {echo ok}]")));
    try std.testing.expectEqualStrings("1 {couldn't execute \"b\": the embedder does not allow this program}", try it.str(try it.eval("list [catch {exec b -c {echo ok}} m] $m")));
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("catch {exec $d/b -c {echo ok}}")));
    // sh is the same file as the entry, with another base name.
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("catch {exec sh -c {echo ok}}")));
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("catch {exec /bin/sh -c {echo ok}}")));
}

test "a program gets the path of its link in host mode (#2671)" {
    if (!tcl.proc.supported or !tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var name: [64:0]u8 = undefined;
    const dir = try tmpFolder(&name, "shim");
    defer removeFolder(dir);
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file) | @backingInt(cap.exec));
    try tcl.fsroot.setHost(&it);
    // A script gets the path that the system starts as $0, so `shim` is a
    // link that must see its own name.
    _ = try it.eval(try std.fmt.allocPrint(it.alloc(), "set d {{{s}}}; set f [open $d/tool w 0755]; puts $f \"#!/bin/sh\\necho \\$0\"; close $f; file link -symbolic $d/shim tool; cd $d", .{dir}));
    const path = try std.fmt.allocPrintSentinel(it.alloc(), "PATH={s}:/usr/bin:/bin", .{dir}, 0);
    it.hosts.exec = .{ .timeout_ms = 5000, .env = &.{path}, .relative = true };
    try std.testing.expectEqualStrings("shim shim shim tool", try it.str(try it.eval("lmap x [list shim $d/shim ./shim tool] {file tail [exec $x]}")));
    try std.testing.expectEqualStrings("shim", try it.str(try it.eval("set f [open |shim]; set x [gets $f]; close $f; file tail $x")));
    // With an allowlist the child runs the file that the check saw.
    it.hosts.exec = .{ .allow = &.{"shim"}, .timeout_ms = 5000, .env = &.{path} };
    try std.testing.expectEqualStrings("tool", try it.str(try it.eval("file tail [exec shim]")));
}

test "exec skips an empty or relative PATH entry" {
    if (!tcl.proc.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.exec));
    // The search skips the entry, and finds the program in a full one.
    for ([_][:0]const u8{ "PATH=bin:/usr/bin:/bin", "PATH=/usr/bin::/bin", "PATH=/usr/bin:/bin:", "PATH=./bin:/usr/bin:/bin" }) |pa| {
        it.hosts.exec = .{ .allow = &.{"true"}, .timeout_ms = 2000, .env = &.{pa} };
        try std.testing.expectEqualStrings("0", try it.str(try it.eval("catch {exec true}")));
    }
    // A PATH of relative entries only finds no program: the search does
    // not look in the working folder.
    it.hosts.exec = .{ .allow = &.{"true"}, .timeout_ms = 2000, .env = &.{"PATH=.:bin:"} };
    try std.testing.expectEqualStrings("1 POSIX", try it.str(try it.eval("list [catch {exec true}] [lindex $::errorCode 0]")));
    it.hosts.exec = .{ .allow = &.{"true"}, .timeout_ms = 2000, .env = &.{"PATH=/usr/bin:/bin"} };
    try std.testing.expectEqualStrings("0", try it.str(try it.eval("catch {exec true}")));
}

test "exec skips a relative or missing PATH entry (#1227)" {
    if (!tcl.proc.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.exec));

    // A relative entry with a `sh` of its own: the search must skip it.
    const io = std.testing.io;
    var name_buf: [64]u8 = undefined;
    const name = try std.fmt.bufPrint(&name_buf, "ztcl-path-{d}", .{tcl.sys.os.getpid()});
    std.Io.Dir.cwd().deleteTree(io, name) catch {};
    try std.Io.Dir.cwd().createDirPath(io, name);
    defer std.Io.Dir.cwd().deleteTree(io, name) catch {};
    var file_buf: [96]u8 = undefined;
    try std.Io.Dir.cwd().writeFile(io, .{
        .sub_path = try std.fmt.bufPrint(&file_buf, "{s}/sh", .{name}),
        .data = "#!/bin/sh\necho relative\n",
        .flags = .{ .permissions = .executable_file },
    });

    // The report: `--exec-env PATH=relative-dir:/usr/bin:/bin` made
    // `exec sh -c true` fail. A missing full entry is skipped as well.
    var path_buf: [160:0]u8 = undefined;
    for ([_][:0]const u8{
        "PATH=relative-dir:/usr/bin:/bin",
        "PATH=/no/such/dir:/usr/bin:/bin",
        try std.fmt.bufPrintSentinel(&path_buf, "PATH={s}:/no/such/dir:/usr/bin:/bin", .{name}, 0),
    }) |pa| {
        it.hosts.exec = .{ .timeout_ms = 2000, .env = &.{pa} };
        try std.testing.expectEqualStrings("0 {}", try it.str(try it.eval("list [catch {exec sh -c true} m] $m")));
    }
}

test "exec follows symlinks in the root folder to the host file" {
    if (!tcl.proc.supported or !tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    const linux = tcl.sys.os;
    var name: [64:0]u8 = undefined;
    const root = try tmpFolder(&name, "links");
    defer removeFolder(root);
    var it: tcl.Interp = undefined;
    try execJail(&it, root);
    defer it.deinit();
    const a = it.alloc();
    // The embedder makes the links. A script cannot make a link.
    _ = try it.eval("file mkdir /bin; set f [open /planted {WRONLY CREAT} 0755]; puts $f {#!/bin/sh}; puts $f {printf planted}; close $f");
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.symlinkat("/bin/echo", linux.AT.FDCWD, try std.fmt.allocPrintSentinel(a, "{s}/bin/echo", .{root}, 0))));
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.symlinkat("../planted", linux.AT.FDCWD, try std.fmt.allocPrintSentinel(a, "{s}/bin/inside", .{root}, 0))));
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.symlinkat(try std.fmt.allocPrintSentinel(a, "{s}/planted", .{root}, 0), linux.AT.FDCWD, try std.fmt.allocPrintSentinel(a, "{s}/bin/full", .{root}, 0))));
    const pa = try std.fmt.allocPrintSentinel(a, "PATH={s}/bin:/usr/bin:/bin", .{root}, 0);
    it.hosts.exec = .{ .allow = &.{ "echo", "inside", "full", "/bin/echo" }, .timeout_ms = 2000, .env = &.{pa} };
    // A link to an allowed host program runs that host program.
    try std.testing.expectEqualStrings("hi", try it.str(try it.eval("exec echo hi")));
    // A link to a file below the root does not run.
    try std.testing.expectEqualStrings("1 {couldn't execute \"inside\": the program is in the root folder}", try it.str(try it.eval("list [catch {exec inside} m] $m")));
    try std.testing.expectEqualStrings("1 {couldn't execute \"full\": the program is in the root folder}", try it.str(try it.eval("list [catch {exec full} m] $m")));
    try std.testing.expectEqualStrings("x", try it.str(try it.eval(try std.fmt.allocPrint(a, "exec {s}/bin/echo x", .{root}))));
    // A script word is a host path: the link /bin/echo of the root is
    // not read.
    try std.testing.expectEqualStrings("x", try it.str(try it.eval("exec /bin/echo x")));
    // The script replaces the link with its own file. It does not run.
    _ = try it.eval("file delete /bin/echo; set f [open /bin/echo {WRONLY CREAT} 0755]; puts $f {#!/bin/sh}; close $f");
    try std.testing.expectEqualStrings("1 {couldn't execute \"echo\": the program is in the root folder}", try it.str(try it.eval("list [catch {exec echo} m] $m")));
}

/// Gives true when a process with this pid ended within one second. A
/// zombie has ended: its parent is init after a setsid, and an init
/// that does not reap, as in some containers, keeps it.
fn processEnds(pid: i32) bool {
    const linux = tcl.sys.os;
    var n: usize = 0;
    while (n < 100) : (n += 1) {
        if (linux.errno(linux.kill(pid, @fromBackingInt(@intCast(0)))) == .SRCH) return true;
        if (isZombie(pid)) return true;
        // A poll of no descriptor waits 10 ms.
        _ = linux.poll(@ptrFromInt(8), 0, 10);
    }
    _ = linux.kill(pid, linux.SIG.KILL);
    return false;
}

/// True when /proc gives the state Z for this pid. Only Linux has /proc.
fn isZombie(pid: i32) bool {
    if (comptime @import("builtin").os.tag != .linux) return false;
    const linux = std.os.linux;
    var path: [32:0]u8 = undefined;
    const z = std.fmt.bufPrintSentinel(&path, "/proc/{d}/stat", .{pid}, 0) catch return false;
    const rc = linux.open(z, .{ .CLOEXEC = true }, 0);
    if (linux.errno(rc) != .SUCCESS) return false;
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    var buf: [512]u8 = undefined;
    const n = linux.read(fd, &buf, buf.len);
    if (linux.errno(n) != .SUCCESS) return false;
    // The name of the program is in parentheses and can have spaces, so
    // the state is the first field after the last `)`.
    const text = buf[0..n];
    const close = std.mem.lastIndexOfScalar(u8, text, ')') orelse return false;
    return close + 2 < text.len and text[close + 2] == 'Z';
}

/// Runs a script that starts a process that leaves the process group,
/// and checks that the time limit kills it. The process writes its pid
/// to a file of the root folder.
/// The limit is 2 seconds: on a slow host the 300 ms of before could end
/// before the process wrote its pid, so the check had no pid to read.
fn escapeKilled(script: []const u8) !void {
    var name: [64:0]u8 = undefined;
    const root = try tmpFolder(&name, "tree");
    defer removeFolder(root);
    var it: tcl.Interp = undefined;
    try execJail(&it, root);
    defer it.deinit();
    it.hosts.exec = .{ .allow = &.{ "sh", "setsid", "sleep", "perl" }, .timeout_ms = 2000, .env = &.{"PATH=/usr/bin:/bin"} };
    try std.testing.expectEqualStrings("1 {child killed: the time limit of 2000 ms ended}", try it.str(try it.eval(script)));
    const text = try it.str(try it.eval("set f [open /pid]; set p [string trim [read $f]]; close $f; set p"));
    try std.testing.expect(processEnds(try std.fmt.parseInt(i32, text, 10)));
}

test "the time limit of exec kills a process that calls setsid" {
    if (!tcl.proc.supported or !tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    // macOS has no setsid program: perl calls setsid there.
    const setsid = if (@import("builtin").os.tag == .macos)
        "list [catch {exec sh -c {perl -MPOSIX -e 'POSIX::setsid(); exec @ARGV' sh -c 'echo $$ > pid; exec sleep 47' > /dev/null 2>&1 < /dev/null & sleep 5}} m] $m"
    else
        "list [catch {exec sh -c {setsid sh -c 'echo $$ > pid; exec sleep 47' > /dev/null 2>&1 < /dev/null & sleep 5}} m] $m";
    // With no cgroup, the scan finds the process below the shell.
    tcl.proc.test_no_cgroup = true;
    defer tcl.proc.test_no_cgroup = false;
    try escapeKilled(setsid);
    tcl.proc.test_no_cgroup = false;
    if (!tcl.proc.treeAvailable()) return error.SkipZigTest;
    try escapeKilled(setsid);
    // A double fork: the parent of the process ends at once. Only the
    // cgroup finds the process.
    try escapeKilled("list [catch {exec sh -c {(setsid sh -c 'echo $$ > pid; exec sleep 48' > /dev/null 2>&1 < /dev/null &); sleep 5}} m] $m");
}

test "exec -encoding: the output in an encoding in Tcl 9.1, a bad option in Tcl 8.6" {
    if (!tcl.proc.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    try it.allow(@backingInt(tcl.interp.Capability.exec) | @backingInt(tcl.interp.Capability.channels));
    try std.testing.expectEqualStrings("1 4", try it.str(try it.eval("set r [exec -encoding iso8859-1 /bin/sh -c {printf 'caf\\351'}]; list [expr {$r eq \"caf\\u00e9\"}] [string length $r]")));
    try std.testing.expectEqualStrings("1 {unknown encoding \"nosuch\"} {No value given for option -encoding}", try it.str(try it.eval("list [catch {exec -encoding nosuch /bin/true} m] $m [lindex [list [catch {exec -encoding} m2] $m2] 1]")));
    try it.setTclVersion(.v8_6);
    try std.testing.expectError(error.TclError, it.eval("exec -encoding utf-8 /bin/true"));
    try std.testing.expectEqualStrings("bad option \"-encoding\": must be -ignorestderr, -keepnewline, or --", try it.str(it.result));
}

test "exec -vm needs the vm capability, and open |-vm too" {
    if (!tcl.proc.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.exec) | @backingInt(cap.channels));
    try std.testing.expectError(error.TclError, it.eval("exec -vm vm1 /bin/true"));
    try std.testing.expectEqualStrings("exec -vm and -isolation vm need the vm capability", try it.str(it.result));
    try std.testing.expectError(error.TclError, it.eval("open {|-vm vm1 /bin/true}"));
    try std.testing.expectEqualStrings("exec -vm and -isolation vm need the vm capability", try it.str(it.result));
    try std.testing.expectError(error.TclError, it.eval("exec -vm"));
    try std.testing.expectError(error.TclError, it.eval("exec -isolation vm /bin/true"));
    try std.testing.expectEqualStrings("exec -vm and -isolation vm need the vm capability", try it.str(it.result));
    try std.testing.expectError(error.TclError, it.eval("exec -memory 64 /bin/true"));
    try std.testing.expectEqualStrings("option \"-memory\" needs -isolation vm", try it.str(it.result));
    try std.testing.expectError(error.TclError, it.eval("exec -isolation cloud /bin/true"));
    try std.testing.expectEqualStrings("bad isolation \"cloud\": must be none or vm", try it.str(it.result));
    try std.testing.expectEqualStrings("x", try it.str(try it.eval("exec -isolation none /bin/echo x")));
    try std.testing.expectError(error.TclError, it.eval("exec -bogus true"));
    try std.testing.expectEqualStrings("bad option \"-bogus\": must be -ignorestderr, -keepnewline, or --", try it.str(it.result));
}

test "exec and open | give the error codes of Tcl for a bad pipeline (#2599)" {
    if (!tcl.proc.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.exec) | @backingInt(cap.channels));
    // Each of these fails at the parse of the pipeline, before a program
    // starts, so no allowlist is needed.
    const cases = [_][2][]const u8{
        .{ "catch {exec echo |} m o; dict get $o -errorcode", "TCL OPERATION EXEC PIPESYNTAX" },
        .{ "catch {exec echo |&} m o; dict get $o -errorcode", "TCL OPERATION EXEC PIPESYNTAX" },
        .{ "catch {exec echo x 2>@1 | cat} m o; list $m [dict get $o -errorcode]", "{must specify \"2>@1\" as last word in command} {TCL OPERATION EXEC PIPESYNTAX}" },
        .{ "exec echo x | cat 2>@1", "x" },
        .{ "catch {exec echo >} m o; dict get $o -errorcode", "TCL OPERATION EXEC SYNTAX" },
        .{ "catch {exec echo 2>} m o; dict get $o -errorcode", "TCL OPERATION EXEC SYNTAX" },
        .{ "catch {open \"|\"} m o; dict get $o -errorcode", "TCL OPERATION EXEC PIPESYNTAX" },
        .{ "catch {exec echo >@ nosuch} m o; dict get $o -errorcode", "TCL LOOKUP CHANNEL nosuch" },
    };
    for (cases) |c| try std.testing.expectEqualStrings(c[1], try it.str(try it.eval(c[0])));
}

test "a child of exec gets the default SIGPIPE, as tclsh (#2599)" {
    if (!tcl.proc.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.exec) | @backingInt(cap.channels));
    it.hosts.exec = .{ .allow = &.{"sh"}, .timeout_ms = 5000, .env = &.{"PATH=/usr/bin:/bin"} };
    try tcl.fsroot.setHost(&it);
    // The ztcl program ignores SIGPIPE for its own writes at startup
    // (`sys.ignorePipeSignal`), so a test of the child must do the same.
    tcl.sys.ignorePipeSignal();
    // The child sends SIGPIPE to itself. Without the repair it keeps the
    // ignored signal of the parent and exits 0. Tcl gives the child the
    // default signal, so it dies.
    try std.testing.expectEqualStrings("1 {child killed: write on pipe with no readers}", try it.str(try it.eval("list [catch {exec sh -c {kill -PIPE $$}} m] $m")));
}
