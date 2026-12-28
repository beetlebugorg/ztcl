//! Tests of child interpreters and what they may do: capabilities,
//! limits, `interp cancel`, the array `env`, and `exit`.
//!
//! child_tests.zig has the faults of the tree of children, and
//! captree_tests.zig its random test.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("ztcl.zig");
const testkit = @import("testkit.zig");
const modules = @import("modules.zig");
const check = testkit.check;
const expectCase = testkit.expectCase;

test "the hidden commands and the aliases of a safe interp of Tcl 8.6 and 9.1 (#2427)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const C = tcl.interp.Capability;
    try it.allow(@backingInt(C.interp) | @backingInt(C.file) | @backingInt(C.channels) | @backingInt(C.clock));
    const probe =
        \\set i [interp create -safe]
        \\set h [interp hidden $i]
        \\set r [list [lsort [interp aliases $i]]]
        \\foreach n {tcl:clock:add tcl:encoding:system tcl:file:home tcl:info:cmdtype tcl:unsupported:corotype} {
        \\    lappend r [expr {$n in $h}]
        \\}
        \\lappend r [catch {interp eval $i {info nameofexecutable}}] [interp eval $i {clock add 0 1 day}]
        \\interp delete $i
        \\set r
    ;
    // Tcl 8.6: three aliases, none of the names of Tcl 9.
    try std.testing.expectEqualStrings("{::tcl::mathfunc::max ::tcl::mathfunc::min clock} 0 0 0 0 0 0 86400", try it.str(try it.eval(probe)));
    it.tcl = .v9_1;
    try std.testing.expectEqualStrings("clock 1 1 1 1 1 1 86400", try it.str(try it.eval(probe)));
}

test "no command reaches the outside world" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    for ([_][]const u8{ "open", "socket", "exec", "file", "source", "exit", "cd", "glob", "load", "after" }) |name| {
        try std.testing.expect(!it.commands.contains(name));
    }
    // `clock` is on by default (ztcl#2556), and `deny` turns it off.
    try std.testing.expect(it.commands.contains("clock"));
    try it.deny(@backingInt(tcl.interp.Capability.clock));
    try std.testing.expect(!it.commands.contains("clock") and !it.commands.contains("time"));
}

test "the optional commands are absent by default" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // A build with modules has the small `package` by default.
    try std.testing.expect((it.findCommand("package") == null) == (modules.table.len == 0));
    for ([_][]const u8{ "tui::frame", "ztcl::sysinfo", "ztcl::sysinfo::sample", "ztcl::sysinfo::signal", "ztcl::sysinfo::nice", "interp", "file", "open", "socket", "exec", "pid", "ztcl::process", "auto_execok", "chan", "encoding", "source", "load", "cd", "pwd", "glob", "after", "vwait", "update", "fileevent", "fblocked", "tcl::Bgerror", "ztcl::open", "ztcl::notify", "ztcl::service", "ztcl::device", "ztcl::location", "ztcl::motion", "ztcl::audio", "ztcl::mac::keychain", "ztcl::mac::defaults", "ztcl::win::registry", "ztcl::win::credential", "ztcl::win::folder", "ztcl::crypto::random" }) |name| {
        try std.testing.expect(it.findCommand(name) == null);
    }
    try std.testing.expectEqualStrings("1 {invalid command name \"pid\"}", try it.str(try it.eval("list [catch {pid} m] $m")));
}

test "each capability but clock is off by default, and allow turns on its own bit" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const clock: u64 = @backingInt(tcl.interp.Capability.clock);
    try std.testing.expectEqual(clock, it.capabilities);
    try std.testing.expectEqual(@as(u64, 0), it.hidden_caps);
    inline for (@typeInfo(tcl.interp.Capability).@"enum".field_values) |v| {
        var one: tcl.Interp = undefined;
        try one.init(std.testing.allocator);
        defer one.deinit();
        try one.allow(v);
        // `exec` includes `env` (ztcl#1179).
        const env: u64 = if (v == @backingInt(tcl.interp.Capability.exec)) @backingInt(tcl.interp.Capability.env) else 0;
        try std.testing.expectEqual(v | env | clock, one.capabilities);
    }
}

test "interp limit commands: the stop, the callback, and no escape" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    it.hosts.clock = null;
    const cases = [_][2][]const u8{
        .{ "interp limit", "!wrong # args: should be \"interp limit path limitType ?-option value ...?\"" },
        .{ "interp limit {} foo", "!bad limit type \"foo\": must be commands or time" },
        .{ "interp limit {} commands -value 10", "!limits on current interpreter inaccessible" },
        .{ "interp create c; interp limit c commands", "-command {} -granularity 1 -value {}" },
        .{ "interp limit c time", "-command {} -granularity 10 -milliseconds {} -seconds {}" },
        .{ "c limit commands -foo", "!bad option \"-foo\": must be -command, -granularity, or -value" },
        .{ "c limit commands -value -1", "!command limit value must be at least 0" },
        .{ "c limit commands -granularity 0", "!granularity must be at least 1" },
        // No clock: a time limit cannot be set.
        .{ "c limit time -seconds 1", "!the embedder gave no clock" },
        // The stop is at the value, in the interpreter and in the JIT.
        .{ "c limit commands -value 1000; list [catch {c eval {while 1 {}}} m o] $m [dict get $o -errorcode]", "1 {command count limit exceeded} {TCL LIMIT COMMANDS}" },
        .{ "c limit commands -value {}; c eval {info cmdcount}", "1001" },
        // `catch` in the child does not stop it, and later commands fail.
        .{ "c limit commands -value 2000; list [catch {c eval {catch {while 1 {}}; set x no}} m] $m [catch {c eval {set y 1}}]", "1 {command count limit exceeded} 1" },
        // A grandchild counts in the child.
        .{ "c limit commands -value {}; interp create {c g}; c limit commands -value 5000; catch {c eval {g eval {while 1 {}}}} m; set m", "command count limit exceeded" },
        // The callback runs in the parent and raises the limit.
        .{ "c limit commands -value {}; set n 0; c limit commands -value 6000 -command {incr n; c limit commands -value [expr {[c limit commands -value] + 300}]}; c eval {set k 0; while {$k < 1000} {incr k}}; list $n [c eval {set k}]", "4 1000" },
        // Units of an alias into the parent do not count in the child.
        .{ "c limit commands -value {} -command {}; proc spin {} {for {set i 0} {$i < 5000} {incr i} {}}; interp alias c spin {} spin; set a [c eval {info cmdcount}]; c eval spin; expr {[c eval {info cmdcount}] - $a < 10}", "1" },
        .{ "interp delete c; interp create d; d limit commands -value 10 -command {interp delete d}; catch {d eval {while 1 {}}} m; list $m [interp exists d]", "{command count limit exceeded} 0" },
    };
    for (cases) |c| try expectCase(&it, c[0], c[1]);
}

var limit_clock_us: i64 = 0;

fn limitClock(_: ?*anyopaque) i64 {
    limit_clock_us += 10_000;
    return limit_clock_us;
}

test "interp limit time with the clock of the embedder" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    limit_clock_us = 0;
    it.hosts.clock = .{ .now = limitClock };
    const cases = [_][2][]const u8{
        .{ "interp create c; c limit time -seconds 1 -milliseconds 1500; list [c limit time -seconds] [c limit time -milliseconds]", "2 500" },
        .{ "list [catch {c eval {while 1 {}}} m o] $m [dict get $o -errorcode]", "1 {time limit exceeded} {TCL LIMIT TIME}" },
        .{ "c limit time -seconds {}; c eval {set a 1}", "1" },
    };
    for (cases) |c| try expectCase(&it, c[0], c[1]);
}

test "interp cancel and the uncatchable unwind" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    try std.testing.expectEqualStrings("1 {eval canceled} {TCL CANCEL ICANCEL {eval canceled}}", try it.str(try it.eval("list [catch {interp cancel; while 1 {}} m o] $m [dict get $o -errorcode]")));
    try std.testing.expectEqualStrings("0 {eval canceled}", try it.str(try it.eval("interp create c; list [catch {c eval {catch {interp cancel; while 1 {}} m; set m}} r] $r")));
    try std.testing.expectEqualStrings("1 {eval unwound} ok", try it.str(try it.eval("list [catch {c eval {interp cancel -unwind; catch {while 1 {}}; set y not}} r] $r [c eval {set z ok}]")));
    try std.testing.expectEqualStrings("1 {could not find interpreter \"nosuch\"}", try it.str(try it.eval("list [catch {interp cancel nosuch} r] $r")));
    // A cancel of an idle child stops its next eval only (#980).
    try std.testing.expectEqualStrings("1 {eval canceled} 2", try it.str(try it.eval("interp create idle; interp cancel idle; list [catch {idle eval {set k 1}} r] $r [idle eval {set k 2}]")));
    // An embedder call from another thread, as `cancelEval` allows. A
    // cancel that comes before the script starts stops it at its first
    // check point, so the test does not catch the error in the script.
    const S = struct {
        fn run(x: *tcl.Interp) void {
            x.cancelEval(false, "from a thread") catch {};
        }
    };
    const th = try std.Thread.spawn(.{}, S.run, .{&it});
    const r = it.eval("while 1 {}");
    th.join();
    try std.testing.expectError(error.TclError, r);
    try std.testing.expectEqualStrings("from a thread", try it.str(it.result));
    // A cancel while the loop runs, after the JIT has compiled it: a
    // loop of tier 2 with no call must read the zero `mem_limit`.
    const L = struct {
        fn run(x: *tcl.Interp) void {
            const t0 = tcl.thread.nowNs();
            while (tcl.thread.nowNs() - t0 < 300 * std.time.ns_per_ms) std.Thread.yield() catch {};
            x.cancelEval(false, "late") catch {};
        }
    };
    const th2 = try std.Thread.spawn(.{}, L.run, .{&it});
    const r2 = it.eval("set i 0; while 1 {incr i}");
    th2.join();
    try std.testing.expectError(error.TclError, r2);
    try std.testing.expectEqualStrings("late", try it.str(it.result));
    // A message longer than `cancel_max` stops at the end of the buffer.
    const long: [tcl.Interp.cancel_max + 10]u8 = @splat('x');
    try it.cancelEval(false, &long);
    try std.testing.expectError(error.TclError, it.eval("while 1 {}"));
    try std.testing.expectEqual(@as(usize, tcl.Interp.cancel_max), (try it.str(it.result)).len);
}

test "a cancel reaches a script that runs in a child of a child" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    const Ev = struct {
        fn is(x: *tcl.Interp, want: []const u8, script: []const u8) !void {
            try std.testing.expectEqualStrings(want, try x.str(try x.eval(script)));
        }
    };
    _ = try it.eval("proc fresh {what} {catch {interp delete s}; interp create s; interp create {s t}; interp alias {s t} A {} {*}$what}");
    // Tcl 9.1 gives the same for the cancel and the delete of an idle parent.
    try Ev.is(&it, "1 {eval canceled}", "fresh {interp cancel s}; list [catch {interp eval {s t} {A; set z 1}} m] $m");
    try Ev.is(&it, "1 {attempt to call eval in deleted interpreter} 0", "fresh {interp delete s}; list [catch {interp eval {s t} {A; set z 1}} m] $m [interp exists s]");
    // An unwind goes through each `catch` of both, and nothing stays for
    // the next script of one of them.
    try Ev.is(&it, "1 {eval unwound}", "fresh {interp cancel -unwind s}; list [catch {interp eval s {catch {interp eval t {catch {A; set z 1}; set z 2}}}} m] $m");
    try Ev.is(&it, "1 1 3", "list [interp eval s {catch {error x}}] [interp eval {s t} {catch {error x}}] [interp eval s {interp eval t {set z 3}}]");
    // A cancel of the child stops only the child.
    try Ev.is(&it, "0 {1 {eval canceled} 5}", "fresh {interp cancel {s t}}; list [catch {interp eval s {list [catch {interp eval t {A; set z 1}} m] $m [set u 5]}} m] $m");
    // The cancel of an idle parent waits for it and for its idle child.
    try Ev.is(&it, "1 {eval canceled} 1 {eval canceled}", "fresh list; interp cancel s; list [catch {interp eval {s t} {set z 1}} m] $m [catch {interp eval s {set z 2}} m] $m");
    // The memory limit comes back after a cancel.
    try Ev.is(&it, "300000", "fresh {interp cancel s}; catch {interp eval s {interp eval t {A; set z 1}}}; interp eval s {interp eval t {string length [string repeat x 300000]}}");
    // From another thread, as a host stops a script that runs too long.
    const L = struct {
        fn run(x: *tcl.Interp) void {
            const t0 = tcl.thread.nowNs();
            while (tcl.thread.nowNs() - t0 < 100 * std.time.ns_per_ms) std.Thread.yield() catch {};
            x.cancelEval(true, "too long") catch {};
        }
    };
    _ = try it.eval("fresh list");
    const th = try std.Thread.spawn(.{}, L.run, .{&it});
    const r = it.eval("interp eval s {interp eval t {while 1 {catch {incr i}}}}");
    th.join();
    try std.testing.expectError(error.TclError, r);
    try std.testing.expectEqualStrings("too long", try it.str(it.result));
    try Ev.is(&it, "1 1", "list [catch {error x}] [interp eval {s t} {catch {error x}}]");
}

test "a child that starts below a deleted interpreter runs, as in Tcl" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    try std.testing.expectEqualStrings("gone one two", try it.str(try it.eval(
        \\proc hit {} {interp delete a; lappend ::L gone}
        \\interp create a; interp create {a b}; interp create {a b c}
        \\interp alias {a b} hit {} hit; interp alias {a b c} say {} lappend L
        \\catch {interp eval a {interp eval b {hit; interp eval c {say one; say two}}}}; set L
    )));
}

test "interpreters that a script deletes while they run are freed, the lower one first" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    _ = try it.eval(
        \\proc round {run goes} {
        \\    interp create a; interp create {a b}; interp create {a b c}
        \\    foreach p {a {a b} {a b c}} {interp alias $p hit {} hit $goes; interp eval $p {set d [string repeat x 20000]}}
        \\    catch $run m
        \\    catch {interp delete a}
        \\    set m
        \\}
        \\proc hit {goes} {foreach g $goes {interp delete $g}}
    );
    const runs = [_][]const u8{
        "interp eval a {interp eval b {interp eval c {hit; set z 1}}}",
        "interp eval {a b c} {hit; set z 1}",
        "interp eval {a b} {interp eval c {hit; set z 1}}",
        "interp eval a {interp eval {b c} {hit; set z 1}}",
        "interp eval a {interp eval b {hit; set z 1}}",
        "interp eval {a b} {hit; set z 1}",
    };
    const goes = [_][]const u8{ "a", "{a b}", "{a b c}", "{a b} a", "{a b c} a", "{a b c} {a b}", "{a b c} {a b} a" };
    var most: usize = 0;
    for (0..12) |n| {
        for (runs) |r| for (goes) |g| {
            var buf: [200]u8 = undefined;
            _ = try it.eval(try std.fmt.bufPrint(&buf, "round {{{s}}} {{{s}}}", .{ r, g }));
            try std.testing.expectEqual(0, it.kids.items.len);
            try std.testing.expectEqual(0, it.leaving);
        };
        it.collect();
        if (n < 4) most = @max(most, it.memUsed()) else try std.testing.expect(it.memUsed() <= most + 100_000);
    }
}

test "cancels from another thread while children start, end, and go" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    const S = struct {
        fn run(x: *tcl.Interp, stop: *std.atomic.Value(bool), n: *std.atomic.Value(u32)) void {
            while (!stop.load(.acquire)) {
                x.cancelEval(n.load(.monotonic) % 2 == 0, null) catch {};
                _ = n.fetchAdd(1, .monotonic);
                // Some rounds end, and others stop at each place.
                const t0 = tcl.thread.nowNs();
                while (tcl.thread.nowNs() - t0 < @as(u64, n.load(.monotonic) % 97) * 200 * std.time.ns_per_us) std.atomic.spinLoopHint();
            }
        }
    };
    var stop: std.atomic.Value(bool) = .init(false);
    var n: std.atomic.Value(u32) = .init(0);
    const th = try std.Thread.spawn(.{}, S.run, .{ &it, &stop, &n });
    var ended: u32 = 0;
    var stopped: u32 = 0;
    for (0..2000) |_| {
        if (it.eval("catch {interp delete s}; interp create s; interp create {s t}; interp alias {s t} up {} interp eval s; interp eval s {interp eval t {set i 0; up {interp eval t {incr i}}; while {$i < 50} {incr i}}}")) |_| {
            ended += 1;
        } else |_| stopped += 1;
    }
    stop.store(true, .release);
    th.join();
    try std.testing.expect(ended > 0 and stopped > 0);
    // One cancel can wait for this script.
    _ = it.eval("set k 1") catch {};
    try std.testing.expectEqualStrings("1 7", try it.str(try it.eval("catch {interp delete s}; interp create s; list [interp eval s {catch {error x}}] [interp eval s {set z 7}]")));
}

test "a child has no more capabilities than its parent" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.deny(@backingInt(tcl.interp.Capability.clock));
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    // The child has no full `package`: `ifneeded` needs the capability.
    try std.testing.expectEqualStrings("1 0", try it.str(try it.eval("interp create c; list [c eval {catch {package ifneeded a 1 {}}}] [interp issafe c]")));
    try std.testing.expectEqualStrings("interp", try it.str(try it.eval("c eval {info commands interp}")));
    // A safe child has `interp` visible, as in Tcl, and hidden with -strict.
    try std.testing.expectEqualStrings("interp", try it.str(try it.eval("interp create -safe s; s eval {info commands interp}")));
    try std.testing.expectEqualStrings("{} interp", try it.str(try it.eval("interp create -safe -strict t; list [t eval {info commands interp}] [interp hidden t]")));
    try std.testing.expectEqualStrings("7", try it.str(try it.eval("interp alias c dbl {} expr 3+; c eval {dbl 4}")));
    _ = try it.eval("interp delete c");
}

test "an alias to a command with a delete trace leaves no stale lookup" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    const script = "proc foo {} {return foo}; proc bar {} {return bar}; trace add command foo delete {apply {args {}}}; " ++
        "trace add execution bar enter {apply {args {lappend ::seen [lindex $args 0]}}}; interp alias {} a {} foo; " ++
        "set ::seen {}; list [a] [bar] $::seen";
    try std.testing.expectEqualStrings("foo bar bar", try it.str(try it.eval(script)));
}

test "an alias to a command with an execution trace runs the trace" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    const script = "proc foo {} {return foo}; set ::seen {}; trace add execution foo enter {apply {args {lappend ::seen [lindex $args 0]}}}; " ++
        "interp alias {} a {} foo; list [a] $::seen";
    try std.testing.expectEqualStrings("foo foo", try it.str(try it.eval(script)));
}

/// The environment of the host of the tests of `env` and `exec`: a
/// variable of the test, and the folder of the system programs.
const env_1179 = if (@import("builtin").os.tag == .windows)
    [_][:0]const u8{ "ZTCL_T1179=one", "PATH=C:\\Windows\\System32", "SystemRoot=C:\\Windows" }
else
    [_][:0]const u8{ "ZTCL_T1179=one", "PATH=/usr/bin:/bin" };

test "env gives the array env and starts no program" {
    if (!@hasField(@FieldType(@FieldType(tcl.Interp, "hosts"), "exec"), "env")) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.hosts.env = &env_1179;
    const cap = tcl.interp.Capability;
    // No capability: no array.
    try std.testing.expectEqualStrings("0", try it.str(try it.eval("array size env")));
    try it.allow(@backingInt(cap.env));
    try std.testing.expectEqualStrings("one", try it.str(try it.eval("set env(ZTCL_T1179)")));
    try std.testing.expectEqualStrings("", try it.str(try it.eval("info commands exec")));
    try std.testing.expectEqual(@as(u64, 0), it.capabilities & @backingInt(cap.exec));
    try std.testing.expectEqual(@as(usize, 0), it.hosts.exec.env.len);
}

test "a child with env shares the array env of its parent, as in Tcl" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.hosts.env = &env_1179;
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.env) | @backingInt(cap.interp));
    const cases = [_][2][]const u8{
        // The child starts with the elements of the parent.
        .{ "set env(A) 1; interp create c; c eval {set env(A)}", "1" },
        .{ "c eval {set env(ZTCL_T1179)}", "one" },
        // A write and an unset in one reach the other (env-1.1, 1.3, 5.3).
        .{ "set env(B) 2; c eval {set env(B)}", "2" },
        .{ "c eval {set env(C) 3}; set env(C)", "3" },
        .{ "unset env(A); c eval {info exists env(A)}", "0" },
        .{ "c eval {array unset env C}; info exists env(C)", "0" },
        // `unset env` removes the child from the family (env-5.2).
        .{ "c eval {unset env; set env(D) 4}; info exists env(D)", "0" },
        .{ "set env(E) 5; c eval {info exists env(E)}", "0" },
        // The parent goes on after the child goes.
        .{ "interp create d; interp delete c; set env(F) 6; d eval {set env(F)}", "6" },
        .{ "interp delete d; set env(G) 7", "7" },
        // A name that the environment does not have is no variable (env-11.0).
        .{ "catch {set env(ZTCL_NONE)} m; set m", "can't read \"env(ZTCL_NONE)\": no such variable" },
    };
    for (cases) |c| try std.testing.expectEqualStrings(c[1], try it.str(try it.eval(c[0])));
}

test "env on Windows keeps no empty name and no empty value, as in Tcl there" {
    if (@import("builtin").os.tag != .windows) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.hosts.env = &env_1179;
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.env) | @backingInt(cap.interp));
    const cases = [_][2][]const u8{
        // env-5.5: the write of an empty name leaves no element.
        .{ "set env() a; info exists env()", "0" },
        .{ "catch {set env()}", "1" },
        // env-11.0: an empty value unsets the element, also in the family.
        .{ "set env(H) foo; interp create c; c eval {set env(H)}", "foo" },
        .{ "list [set env(H) {}] [info exists env(H)] [c eval {info exists env(H)}]", "{} 0 0" },
        .{ "set env(H) bar; c eval {set env(H)}", "bar" },
        // cmdAH-25.3.1: a name of the environment has no case on Windows.
        .{ "set env(ZTCL_Case) v; set env(ztcl_case)", "v" },
    };
    for (cases) |c| try std.testing.expectEqualStrings(c[1], try it.str(try it.eval(c[0])));
}

test "exec includes env, and each program gets the array env as it is" {
    if (!@hasField(@FieldType(@FieldType(tcl.Interp, "hosts"), "exec"), "env")) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.hosts.env = &env_1179;
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.exec));
    try std.testing.expect(it.capabilities & @backingInt(cap.env) != 0);
    try std.testing.expectEqualStrings("one", try it.str(try it.eval("set env(ZTCL_T1179)")));
    try std.testing.expect(it.exec_env_array);
    // The next program gets the array as it is, as in tclsh (ztcl#1205):
    // a changed element, a new one, and an unset one.
    const windows = @import("builtin").os.tag == .windows;
    _ = try it.eval("set env(ZTCL_T1179) two; set env(ZTCL_T1205) new");
    if (tcl.proc.supported or windows) {
        const script = if (windows) "exec cmd.exe /c echo %ZTCL_T1179% %ZTCL_T1205%" else "exec sh -c {printf '%s %s' \"$ZTCL_T1179\" \"${ZTCL_T1205-unset}\"}";
        try std.testing.expectEqualStrings("two new", try it.str(try it.eval(script)));
        _ = try it.eval("unset env(ZTCL_T1205)");
        try std.testing.expectEqualStrings(if (windows) "two %ZTCL_T1205%" else "two unset", try it.str(try it.eval(script)));
        // auto_execok searches the PATH of the array, as exec does. On
        // Windows the system folders come first, so the program there is
        // a copy of whoami with a name of its own.
        const ta = std.testing.allocator;
        const tio = std.testing.io;
        const dir = try testkit.own(ta, ".zig-cache/ztcl-autoexecok-path");
        defer ta.free(dir);
        var folder: []const u8 = "/bin";
        const full = try std.process.currentPathAlloc(tio, ta);
        defer ta.free(full);
        const win_folder = try std.fmt.allocPrint(ta, "{s}\\{s}", .{ full, dir });
        defer ta.free(win_folder);
        if (windows) {
            std.Io.Dir.cwd().createDirPath(tio, dir) catch {};
            const copy = try std.fmt.allocPrint(ta, "{s}/ztclprog.exe", .{dir});
            defer ta.free(copy);
            try std.Io.Dir.cwd().copyFile("C:/Windows/System32/whoami.exe", std.Io.Dir.cwd(), copy, tio, .{});
            folder = win_folder;
        }
        defer if (windows) std.Io.Dir.cwd().deleteTree(tio, dir) catch {};
        const prog = if (windows) "ztclprog" else "sh";
        _ = try it.eval("set path $env(PATH)");
        const set_folder = try std.fmt.allocPrint(it.alloc(), "set env(PATH) {{{s}}}", .{folder});
        if (windows) _ = try it.eval(set_folder);
        try std.testing.expectEqualStrings("1", try it.str(try it.eval("llength [auto_execok " ++ prog ++ "]")));
        _ = try it.eval("set env(PATH) " ++ (if (windows) "C:/ztcl-no-such-folder" else "/ztcl-no-such-folder"));
        try std.testing.expectEqualStrings("", try it.str(try it.eval("auto_execok " ++ prog)));
        if (windows) _ = try it.eval(set_folder) else _ = try it.eval("set env(PATH) $path");
        try std.testing.expectEqualStrings("1", try it.str(try it.eval("llength [auto_execok " ++ prog ++ "]")));
        _ = try it.eval("set env(PATH) $path");
    }
    // The environment of the host stays the same.
    try std.testing.expectEqualStrings("ZTCL_T1179=one", it.hosts.env[0]);
    try std.testing.expectEqual(env_1179[0].ptr, it.hosts.exec.env[0].ptr);

    // An environment of the embedder for the programs (`--exec-env`)
    // stays.
    var it2: tcl.Interp = undefined;
    try it2.init(std.testing.allocator);
    defer it2.deinit();
    it2.hosts.env = &env_1179;
    const own = [_][:0]const u8{"ZTCL_T1179=own"};
    it2.hosts.exec = .{ .env = &own };
    try it2.allow(@backingInt(cap.exec));
    try std.testing.expectEqual(@as(usize, 1), it2.hosts.exec.env.len);
    try std.testing.expect(!it2.exec_env_array);
    try std.testing.expectEqualStrings("one", try it2.str(try it2.eval("set env(ZTCL_T1179)")));
    // The array does not reach a program of an environment of the embedder.
    _ = try it2.eval("set env(ZTCL_T1179) two");
    try std.testing.expectEqual(@as(usize, 1), (try it2.programEnv(std.testing.allocator)).len);
    try std.testing.expectEqualStrings("ZTCL_T1179=own", (try it2.programEnv(std.testing.allocator))[0]);
    // So does an environment that the embedder sets after the capability.
    it.hosts.exec.env = &own;
    try std.testing.expectEqualStrings("ZTCL_T1179=own", (try it.programEnv(std.testing.allocator))[0]);
}

test "an empty environment of the embedder stays empty, also in a child" {
    if (!@hasField(@FieldType(@FieldType(tcl.Interp, "hosts"), "exec"), "env")) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.hosts.env = &env_1179;
    it.hosts.exec = .{ .env_given = true };
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.exec) | @backingInt(cap.interp));
    try std.testing.expectEqualStrings("one", try it.str(try it.eval("set env(ZTCL_T1179)")));
    try std.testing.expectEqual(@as(usize, 0), (try it.programEnv(std.testing.allocator)).len);
    if (tcl.proc.supported) {
        // Windows has no /bin/sh: cmd.exe keeps %NAME% of a name that is
        // not set.
        const windows = @import("builtin").os.tag == .windows;
        const script = if (windows)
            "set s {exec cmd.exe /c {echo %ZTCL_T1179%}}; interp create c; list [eval $s] [c eval $s]"
        else
            "set s {exec /bin/sh -c {echo ${ZTCL_T1179-unset}}}; interp create c; list [eval $s] [c eval $s]";
        try std.testing.expectEqualStrings(if (windows) "%ZTCL_T1179% %ZTCL_T1179%" else "unset unset", try it.str(try it.eval(script)));
    }
}

test "programEnv gives the elements of the array env and leaves out a bad name" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.hosts.env = &env_1179;
    if (!@hasField(@FieldType(@FieldType(tcl.Interp, "hosts"), "exec"), "env")) return error.SkipZigTest;
    try it.allow(@backingInt(tcl.interp.Capability.exec));
    _ = try it.eval("array unset env; set env(A) 1; set env(B) {x y}; set env(=C) 2; set env() 3; set env(D) [binary format c 0]");
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const env = try it.programEnv(arena.allocator());
    try std.testing.expectEqual(@as(usize, 2), env.len);
    try std.testing.expectEqualStrings("A=1", env[0]);
    try std.testing.expectEqualStrings("B=x y", env[1]);
    // An unset array is an empty environment.
    _ = try it.eval("unset env");
    try std.testing.expectEqual(@as(usize, 0), (try it.programEnv(arena.allocator())).len);
}

test "a child has the array env only when its parent has env" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.hosts.env = &env_1179;
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.interp));
    try std.testing.expectEqualStrings("0", try it.str(try it.eval("interp create c; c eval {array size env}")));
    try it.allow(@backingInt(cap.env));
    try std.testing.expectEqualStrings("one", try it.str(try it.eval("interp create d; d eval {set env(ZTCL_T1179)}")));
    // A safe child has no array.
    try std.testing.expectEqualStrings("0", try it.str(try it.eval("interp create -safe s; s eval {array size env}")));
}

test "a child of a plain name has its command in the global namespace" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    _ = try it.eval("namespace eval ::nsx {interp create c1; interp create d::c2; interp create [namespace current]::c3}");
    try std.testing.expectEqualStrings("::c1 {} ::nsx::d::c2 ::nsx::c3", try it.str(try it.eval("list [info commands ::c1] [info commands ::nsx::c1] [info commands ::nsx::d::c2] [info commands ::nsx::c3]")));
}

fn loadOfEmbedder(_: *tcl.Interp, _: []const tcl.Value, _: ?*tcl.interp.Cmd) tcl.Error!tcl.Value {
    return .{ .str = "embedder" };
}

test "a child gets the load of the embedder in place of the load of package" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.interp) | @backingInt(cap.package));
    // With no load of the embedder, a child has the load of package.
    try std.testing.expectError(error.TclError, it.eval("interp create a; a eval {load {} Tk}"));
    // An embedder such as ztk puts its own load for static packages in
    // the place of that load, and a child gets it, as in Tcl.
    try it.register("load", loadOfEmbedder);
    try std.testing.expectEqualStrings("embedder", try it.str(try it.eval("interp create c; c eval {load {} Tk}")));
    try std.testing.expectEqualStrings("embedder", try it.str(try it.eval("interp create -safe s; interp invokehidden s load {} Tk")));
}

test "the delete of a child removes a hidden alias into it" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    _ = try it.eval("interp create c; c eval {proc hi {} {return hi}}; interp alias {} a c hi; interp hide {} a a");
    _ = try it.eval("interp delete c");
    try std.testing.expectEqualStrings("{}", try it.str(try it.eval("list [interp hidden {}]")));
    try std.testing.expectError(error.TclError, it.eval("interp expose {} a a"));
}

test "tcl_platform has fixed values in the sandbox and real values after hostplatform.set (#1692)" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try std.testing.expectEqualStrings("ztcl", try it.str(try it.eval("set tcl_platform(os)")));
    try std.testing.expectEqualStrings("0", try it.str(try it.eval("set tcl_platform(osVersion)")));
    try std.testing.expectEqualStrings("", try it.str(try it.eval("info nameofexecutable")));
    try tcl.hostplatform.set(&it, "me");
    try std.testing.expect(!std.mem.eql(u8, "ztcl", try it.str(try it.eval("set tcl_platform(os)"))));
    // On Linux the name comes from /etc/passwd, as in tclsh, and not
    // from the name that the caller read from $USER.
    const want = try tcl.hostplatform.userName(&it, "me");
    try std.testing.expectEqualStrings(want, try it.str(try it.eval("set tcl_platform(user)")));
}

test "info hostname gives localhost with no capability" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // A script with no capability reads no name of the host.
    try std.testing.expectEqualStrings("localhost", try it.str(try it.eval("info hostname")));
    try std.testing.expectEqualStrings("wrong # args: should be \"info hostname\"", try it.str(try it.eval("catch {info hostname x} m; set m")));
    // A capability that reads no fact of the network or the environment
    // changes no value.
    const cap = tcl.interp.Capability;
    try it.allow(@backingInt(cap.clock) | @backingInt(cap.package));
    try std.testing.expectEqualStrings("localhost", try it.str(try it.eval("info hostname")));
    // With `env`, a system with uname gives its node name, which is no
    // empty text.
    try it.allow(@backingInt(cap.env));
    const name = try it.str(try it.eval("info hostname"));
    try std.testing.expect(name.len > 0);
    // Windows gives the DNS name of the machine in lower case, as tclsh
    // does, so a lock of `./dev land` names the same host (#2479).
    if (@import("builtin").os.tag == .windows) {
        try std.testing.expect(!std.mem.eql(u8, name, "localhost"));
        for (name) |c| try std.testing.expect(!std.ascii.isUpper(c));
    }
}

test "info: cmdcount under a compute limit, and errorstack and loaded of a child (#982)" {
    try check(&.{
        .{ "set a [info cmdcount]; expr {$a >= 0 && $a < 100}", "1" },
        .{ "set a [info cmdcount]; set x 1; expr {[info cmdcount] > $a}", "1" },
        .{ "info errorstack nope", "!could not find interpreter \"nope\"" },
        .{ "info loaded nope", "!could not find interpreter \"nope\"" },
    });
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    const cases = [_][2][]const u8{
        .{ "interp create s; catch {s eval {error boom}}; info errorstack s", "INNER {error boom}" },
        .{ "info loaded s", "" },
        .{ "interp create {s t}; catch {s eval {t eval {set nope}}}; info errorstack {s t}", "INNER {set nope}" },
    };
    for (cases) |c| try expectCase(&it, c[0], c[1]);
}

test "break outside of a loop in a proc, and the codes of an alias at level 0 (#2222)" {
    try check(&.{
        .{ "proc pb {} break; catch pb m o; list $m [dict get $o -errorcode]", "{invoked \"break\" outside of a loop} {TCL RESULT UNEXPECTED}" },
        .{ "proc pc {} continue; catch pc m o; list $m [dict get $o -errorcode]", "{invoked \"continue\" outside of a loop} {TCL RESULT UNEXPECTED}" },
    });
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    const cases = [_][2][]const u8{
        .{ "interp create s; s eval {proc b {} {return -code break}; proc c {} {return -code 7 z}}; interp alias {} b s b; interp alias {} c s c; list [catch b m o] $m [dict get $o -errorcode]", "1 {invoked \"break\" outside of a loop} {TCL UNEXPECTED_RESULT_CODE 3}" },
        .{ "list [catch c m o] $m [dict get $o -errorcode]", "1 {command returned bad code: 7} {TCL UNEXPECTED_RESULT_CODE 7}" },
        .{ "proc lp {} {foreach x {1 2} {b; return no}; return done}; list [catch lp m] $m", "1 {invoked \"break\" outside of a loop}" },
        // The automatic name skips a command of the current namespace.
        .{ "namespace eval ns {proc interp0 {} {}; interp create}", "interp1" },
    };
    for (cases) |c| try expectCase(&it, c[0], c[1]);
}

var deinit_seen: u32 = 0;

fn seeDeinit(it: *tcl.Interp) void {
    // The interpreter still works in the hook.
    _ = it.eval("set x 1") catch return;
    deinit_seen += 1;
}

test "on_deinit runs once when a child is deleted" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    _ = try it.eval("interp create c");
    const c = it.children.get("c").?.it;
    c.on_deinit = seeDeinit;
    deinit_seen = 0;
    _ = try it.eval("interp delete c");
    try std.testing.expectEqual(@as(u32, 1), deinit_seen);
    // A child of a child runs its hook when the root goes.
    _ = try it.eval("interp create d; interp create {d e}");
    it.children.get("d").?.it.children.get("e").?.it.on_deinit = seeDeinit;
}

fn testExitCmd(it: *tcl.Interp, _: []const tcl.Value, _: ?*tcl.interp.Cmd) tcl.Error!tcl.Value {
    return it.fail("exit of the root", .{});
}

test "a child has the exit of its parent, and none when the parent has none" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    const none = try it.eval("interp create a; list [a eval {info commands exit}]");
    try std.testing.expectEqualStrings("{}", try it.str(none));
    try it.register("exit", testExitCmd);
    const got = try it.eval(
        \\interp create b; interp create c -safe
        \\list [b eval {info commands exit}] [catch {b eval exit} m] $m [c eval {info commands exit}] [interp hidden c]
    );
    try std.testing.expectEqualStrings("exit 1 {exit of the root} {} exit", try it.str(got));
}

test "a child of tclsh sources init.tcl of TCL_LIBRARY, and no other" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.channels) | @backingInt(tcl.interp.Capability.file) | @backingInt(tcl.interp.Capability.env) | @backingInt(tcl.interp.Capability.interp));
    try tcl.fsroot.setHost(&it);
    it.tclsh_init = true;
    defer testkit.removeOwn("ztcl-init-test");
    const r = try it.eval(try testkit.own(it.alloc(),
        \\set d [file join [pwd] .zig-cache ztcl-init-test]; file delete -force $d; file mkdir $d
        \\set f [open $d/init.tcl w]; puts $f {set ::TEST_INIT 1}; close $f
        \\set old [pwd]; cd $d; unset -nocomplain ::env(TCL_LIBRARY)
        \\interp create c1; set r [c1 eval {info exists ::TEST_INIT}]; interp delete c1
        \\set ::env(TCL_LIBRARY) .
        \\interp create c2; lappend r [c2 eval {info exists ::TEST_INIT}]; interp delete c2
        \\interp create -safe c3; lappend r [c3 eval {info exists ::TEST_INIT}]; interp delete c3
        \\unset ::env(TCL_LIBRARY); cd $old; set r
    ));
    try std.testing.expectEqualStrings("0 1 0", try it.str(r));
}

test "safe: sync mode, -autoPath, and the library procs of a safe child" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const C = tcl.interp.Capability;
    try it.allow(@backingInt(C.package) | @backingInt(C.interp) | @backingInt(C.file));
    try it.setTclVersion(.v9_1);
    _ = try it.eval("package require safe");
    try std.testing.expectEqualStrings("0", try it.str(try it.eval("safe::setSyncMode")));
    _ = try it.eval("set c [safe::interpCreate -accessPath {/a /b} -autoPath {/b /x}]");
    // The child gets the tokens of the folders of -autoPath in its path.
    try std.testing.expectEqualStrings("{{$p(:1:)}} {/b /x} {/a /b}", try it.str(try it.eval("list [$c eval set auto_path] [lindex [safe::interpConfigure $c -autoPath] 1] [safe::DetokPath $c {{$p(:0:)} {$p(:1:)}}]")));
    // auto_load and the package search run in the child.
    try std.testing.expectEqualStrings("auto_load ::tclPkgUnknown", try it.str(try it.eval("$c eval {list [info commands auto_load] [lindex [package unknown] end]}")));
    try std.testing.expectEqualStrings("cannot set new value while Safe Base child interpreters exist", try it.str(try it.eval("catch {safe::setSyncMode 1} m; set m")));
    _ = try it.eval("safe::interpDelete $c; safe::setSyncMode 1; set c [safe::interpCreate -accessPath {/a /b}]");
    try std.testing.expectEqualStrings("{$p(:0:)} {$p(:1:)} 8", try it.str(try it.eval("list {*}[$c eval set auto_path] [llength [safe::interpConfigure $c]]")));
}

test "info frame of a safe child names no file of the parent" {
    if (!tcl.sys.supported) return error.SkipZigTest;
    const t = std.testing;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    // The text of the child stands in a file of the parent.
    try tmp.dir.writeFile(t.io, .{ .sub_path = "main.tcl", .data =
        \\set c [interp create -safe]
        \\interp eval $c {
        \\    proc hello {} {
        \\        info frame 0
        \\    }
        \\    proc all {} {set r {}; for {set l 9} {$l > -9} {incr l -1} {if {![catch {info frame $l} f]} {lappend r $f}}; set r}
        \\}
        \\set r [list [interp eval $c hello] [interp eval $c {info frame 0}]]
        \\lappend r [string first main.tcl [interp eval $c {list [all] [apply {{} {all}}] [subst {[all]}]}]]
        \\# A child that the parent trusts gets the file and its lines.
        \\interp marktrusted $c
        \\# On Windows the file has a drive letter, so only its name is compared.
        \\set f [interp eval $c hello]
        \\dict set f file [file tail [dict get $f file]]
        \\lappend r $f
        \\
    });
    var it: tcl.Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    const root = try tmp.dir.realPathFileAlloc(t.io, ".", t.allocator);
    defer t.allocator.free(root);
    try tcl.fsroot.setRoot(&it, root);
    const C = tcl.interp.Capability;
    try it.allow(@backingInt(C.interp) | @backingInt(C.file) | @backingInt(C.channels));
    try t.expectEqualStrings("{type proc line 2 cmd {info frame 0} proc ::hello level 0} {type eval line 1 cmd {info frame 0} level 0} -1 {type source line 4 file main.tcl cmd {info frame 0} proc ::hello level 0}", try it.str(try it.eval("source /main.tcl")));
}

test "auto_path starts with TCLLIBPATH when env and package are on (#2626)" {
    if (!@hasField(@FieldType(@FieldType(tcl.Interp, "hosts"), "exec"), "env")) return error.SkipZigTest;
    const env = [_][:0]const u8{"TCLLIBPATH=/opt/a {/opt/b c}"};
    const on = @backingInt(tcl.interp.Capability.env);
    const pkg = @backingInt(tcl.interp.Capability.package);
    // Both at one time, and one after the other.
    for ([_][2]u64{ .{ on | pkg, 0 }, .{ on, pkg }, .{ pkg, on } }) |steps| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        it.hosts.env = &env;
        for (steps) |s| if (s != 0) try it.allow(s);
        try std.testing.expectEqualStrings("/opt/a {/opt/b c}", try it.str(try it.eval("set auto_path")));
        // A safe child does not see the folders of the host.
        if (comptime tcl.features.on("interp")) {
            try it.allow(@backingInt(tcl.interp.Capability.interp));
            try std.testing.expectEqualStrings("0", try it.str(try it.eval("[interp create -safe] eval {info exists auto_path}")));
        }
    }
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.hosts.env = &env;
    try it.allow(pkg);
    try std.testing.expectEqualStrings("", try it.str(try it.eval("set auto_path")));
}
