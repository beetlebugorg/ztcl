//! Tests of the core of the capability `thread` (`thread.zig`).
//!
//! Each test starts a host interpreter with the capability, uses the Zig
//! calls of the core, and ends the host. `std.testing.allocator` finds
//! each leak of a thread, a message, or the group.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("ztcl.zig");
const thread = tcl.thread;
const testing = std.testing;

fn host(it: *tcl.Interp) !void {
    try it.init(testing.allocator);
    errdefer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.thread));
}

test "the default interpreter has no thread commands" {
    var it: tcl.Interp = undefined;
    try it.init(testing.allocator);
    defer it.deinit();
    try testing.expect(it.findCommand("thread::create") == null);
    try testing.expect(it.findCommand("tsv::set") == null);
    try testing.expect(it.worker == null);
}

test "a host sends a script to a thread and gets the result" {
    if (!thread.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try host(&it);
    defer it.deinit();
    const id = try thread.create(&it, "", false, false);
    const v = try thread.sendWait(&it, id, "set x 6; expr {$x * 7}", false);
    try testing.expectEqualStrings("42", try it.str(v));
    // The thread keeps its interpreter between messages.
    const v2 = try thread.sendWait(&it, id, "incr x", false);
    try testing.expectEqualStrings("7", try it.str(v2));
}

test "a thread gets the zip mounts of its creator (ztcl#1480)" {
    if (!thread.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try host(&it);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.embedded));
    try tcl.vfs.mountBytes(&it, "app", "", @embedFile("testdata/zip/python-deflate.zip"));
    const id = try thread.create(&it, "", false, false);
    const v = try thread.sendWait(&it, id, "source //zipfs:/app/lib/util.tcl; list [hello] [file exists //zipfs:/app/data/big.txt] [zipfs mount]", false);
    try testing.expectEqualStrings("{hello from zip} 1 {//zipfs:/app {}}", try it.str(v));
    // A thread gets no capability that its creator has not: no `zipfs
    // mount` of a file with no `file`.
    try testing.expectError(error.TclError, thread.sendWait(&it, id, "zipfs mount x.zip //zipfs:/x", false));
}

test "a thread has the program list, the time limit, and the environment of exec of its creator (#1370)" {
    if (!thread.supported or !tcl.proc.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try host(&it);
    defer it.deinit();
    it.hosts.exec = .{ .allow = &.{ "sh", "sleep" }, .timeout_ms = 300, .env = &.{ "PATH=/usr/bin:/bin", "ZT_A=7" } };
    try it.allow(@backingInt(tcl.interp.Capability.exec));
    const id = try thread.create(&it, "", false, false);
    // A program that is not in the list does not start.
    const no = try thread.sendWait(&it, id, "list [catch {exec ls /} m] [string match {couldn't execute \"ls\"*} $m]", false);
    try testing.expectEqualStrings("1 1", try it.str(no));
    // A program gets the environment of the embedder, and no other variable.
    const env = try thread.sendWait(&it, id, "set env(ZT_B) 8; exec sh -c {echo ${ZT_A-unset} ${ZT_B-unset}}", false);
    try testing.expectEqualStrings("7 unset", try it.str(env));
    // A program that runs longer than the time limit stops.
    const late = try thread.sendWait(&it, id, "list [catch {exec sleep 30} m] $m", false);
    try testing.expectEqualStrings("1 {child killed: the time limit of 300 ms ended}", try it.str(late));
}

test "the programs of a thread get its own array env when its creator has no fixed environment" {
    if (!thread.supported or !tcl.proc.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try host(&it);
    defer it.deinit();
    it.hosts.env = &.{ "PATH=/usr/bin:/bin", "ZT_A=7" };
    try it.allow(@backingInt(tcl.interp.Capability.exec));
    try testing.expectEqualStrings("7", try it.str(try it.eval("exec sh -c {echo ${ZT_A-unset}}")));
    const id = try thread.create(&it, "", false, false);
    const v = try thread.sendWait(&it, id, "set env(ZT_B) 8; exec /bin/sh -c {echo ${ZT_A-unset} ${ZT_B-unset}}", false);
    try testing.expectEqualStrings("unset 8", try it.str(v));
}

test "a thread gets a copy of a zip mount of a file" {
    if (!thread.supported or !tcl.fsroot.supported) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "a.zip", .data = @embedFile("testdata/zip/python-stored.zip") });
    var it: tcl.Interp = undefined;
    try host(&it);
    defer it.deinit();
    var buf: [256]u8 = undefined;
    const root = try std.fmt.bufPrint(&buf, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    try tcl.fsroot.setRoot(&it, root);
    try it.allow(@backingInt(tcl.interp.Capability.file) | @backingInt(tcl.interp.Capability.channels));
    _ = try it.eval("zipfs mount /a.zip //zipfs:/z");
    const id = try thread.create(&it, "", false, false);
    // The mount goes away in the creator, and the thread keeps its copy.
    _ = try it.eval("zipfs unmount //zipfs:/z");
    const v = try thread.sendWait(&it, id, "set f [open //zipfs:/z/lib/util.tcl]; set d [read $f]; close $f; string length $d", false);
    try testing.expect((try it.int(v)) > 0);
}

test "a thread on Windows has the path rules of the root of its creator" {
    if (!thread.supported or @import("builtin").os.tag != .windows) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var it: tcl.Interp = undefined;
    try host(&it);
    defer it.deinit();
    var buf: [256]u8 = undefined;
    const root = try std.fmt.bufPrint(&buf, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    try tcl.fsroot.setRoot(&it, root);
    try it.allow(@backingInt(tcl.interp.Capability.file) | @backingInt(tcl.interp.Capability.channels));
    const want = try std.fmt.allocPrint(testing.allocator, "{c}:/", .{it.fs.drive});
    defer testing.allocator.free(want);
    const id = try thread.create(&it, "", false, false);
    try testing.expectEqualStrings(want, try it.str(try thread.sendWait(&it, id, "pwd", false)));
    // With the paths of POSIX in the creator, a new thread has them too.
    tcl.fsroot.setWindowsPaths(&it, false);
    const id2 = try thread.create(&it, "", false, false);
    try testing.expectEqualStrings("/", try it.str(try thread.sendWait(&it, id2, "pwd", false)));
}

test "an error of a thread goes back to the sender" {
    if (!thread.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try host(&it);
    defer it.deinit();
    const id = try thread.create(&it, "", false, false);
    try testing.expectError(error.TclError, thread.sendWait(&it, id, "error boom", false));
    try testing.expectEqualStrings("boom", try it.str(it.result));
}

test "a list of integers and doubles crosses with its kinds" {
    if (!thread.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try host(&it);
    defer it.deinit();
    const id = try thread.create(&it, "", false, false);
    const v = try thread.sendWait(&it, id, "list [expr {3}] [expr {2.5}] [list [expr {-7}] abc]", false);
    try testing.expect(v == .list);
    const items = v.list.items();
    try testing.expectEqual(@as(usize, 3), items.len);
    try testing.expect(items[0] == .int and items[0].int == 3);
    try testing.expect(items[1] == .double and items[1].double == 2.5);
    try testing.expect(items[2] == .list);
    const inner = items[2].list.items();
    try testing.expect(inner[0] == .int and inner[0].int == -7);
    try testing.expectEqualStrings("abc", try it.str(inner[1]));
}

test "a deep list crosses as its string form" {
    if (!thread.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try host(&it);
    defer it.deinit();
    const id = try thread.create(&it, "", false, false);
    const v = try thread.sendWait(&it, id, "set l x; for {set i 0} {$i < 300} {incr i} {set l [list $l]}; set l", false);
    const want = try it.eval("set l x; for {set i 0} {$i < 300} {incr i} {set l [list $l]}; set l");
    try testing.expectEqualStrings(try it.str(want), try it.str(v));
}

test "deinit of the host ends a thread in an endless loop" {
    if (!thread.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try host(&it);
    _ = try thread.create(&it, "while 1 {}", false, false);
    _ = try thread.create(&it, "proc f {} {while 1 {}}; f", false, false);
    _ = try thread.create(&it, "", false, false);
    it.deinit();
}

test "deinit of the host ends a thread in a loop of tier 2" {
    if (!thread.supported or comptime !tcl.jit.built) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try host(&it);
    // The deinit ends the thread. Without a check of `mem_limit` in the
    // steps of tier 2, it waits for the thread forever.
    defer it.deinit();
    // The loop passes the count of tier 2 (1,000) before it tells the
    // host, and then runs with no call: only the step checks of tier 2
    // can see the stop.
    _ = it.eval("thread::create {set i 0; while 1 {incr i; if {$i == 5000} {tsv::set hot x 1}}}") catch |e| {
        std.debug.print("tcl error: {s}\n", .{it.str(it.result) catch ""});
        return e;
    };
    var k: usize = 0;
    while (k < 10_000_000) : (k += 1) {
        if (std.mem.eql(u8, try it.str(try it.eval("tsv::exists hot x")), "1")) break;
    }
    try testing.expect(k < 10_000_000);
}

test "deinit of the host ends a thread in a loop of tier 2 with doubles" {
    if (!thread.supported or comptime !tcl.jit.built) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try host(&it);
    // The stop stores zero in `mem_limit`, and the memory check of a
    // loop of tier 2 with no call must still end the loop.
    defer it.deinit();
    _ = it.eval("thread::create {set i 0; set s 0.0; while 1 {incr i; set s [expr {$s + $i * 0.5}]; if {$i == 5000} {tsv::set hot x 1}}}") catch |e| {
        std.debug.print("tcl error: {s}\n", .{it.str(it.result) catch ""});
        return e;
    };
    var k: usize = 0;
    while (k < 10_000_000) : (k += 1) {
        if (std.mem.eql(u8, try it.str(try it.eval("tsv::exists hot x")), "1")) break;
    }
    try testing.expect(k < 10_000_000);
}

test "reset of the host ends its threads and keeps the limits" {
    if (!thread.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try host(&it);
    defer it.deinit();
    var lim = it.thread_limits;
    lim.max_threads = 1;
    thread.setLimits(&it, lim);
    _ = try thread.create(&it, "while 1 {}", false, false);
    try testing.expectError(error.TclError, thread.create(&it, "", false, false));
    try it.reset();
    try testing.expectEqual(@as(u32, 1), it.thread_limits.max_threads);
}

test "the compute limit of a thread stops only that thread" {
    if (!thread.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try host(&it);
    defer it.deinit();
    var lim = it.thread_limits;
    lim.compute_limit = 10_000;
    thread.setLimits(&it, lim);
    const id = try thread.create(&it, "", false, false);
    try testing.expectError(error.TclError, thread.sendWait(&it, id, "while 1 {}", false));
    const v = try it.eval("expr {1 + 1}");
    try testing.expectEqualStrings("2", try it.str(v));
}

test "the compute limit of a thread gives its trace to the sender and to the errorproc" {
    if (!thread.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try host(&it);
    defer it.deinit();
    _ = try it.eval(
        \\set body {
        \\    proc sum {n} {
        \\        while 1 {incr s $n}
        \\    }
        \\}
        \\proc ep {id info} {set ::got $info}
        \\thread::errorproc ep
    );
    try testing.expectEqualStrings("1 {compute limit reached} 1 {THREAD STOPPED}", try it.str(try it.eval(
        \\set t [thread::create -compute 5000 "$body; thread::wait"]
        \\set code [catch {thread::send $t {sum 3}} msg opts]
        \\set in [string match {*while executing*(procedure "sum" line 2)*"sum 3"*} [dict get $opts -errorinfo]]
        \\list $code $msg $in [dict get $opts -errorcode]
    )));
    // The script of `thread::create` has no sender. The error of a script
    // with no limit has its trace too.
    inline for (.{ .{ "sum 3", "compute limit reached" }, .{ "error boom", "boom" } }) |c| {
        _ = try it.eval("set t [thread::create -joinable -compute 5000 \"$body; proc run {} {" ++ c[0] ++ "}; run\"]; thread::join $t");
        // The thread queued its error before the join came back.
        _ = try thread.serve(&it, 100);
        try testing.expectEqualStrings("1", try it.str(try it.eval("string match {" ++ c[1] ++ "*while executing*(procedure \"run\" line 1)*} $got")));
    }
}

test "the total steps bound the sum of the steps of the threads" {
    if (!thread.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try host(&it);
    defer it.deinit();
    var lim = it.thread_limits;
    lim.compute_limit = 600;
    lim.total_compute = 1000;
    thread.setLimits(&it, lim);
    const a = try thread.create(&it, "", false, false);
    // The second thread gets the 400 steps that are left.
    const b = try thread.create(&it, "", false, false);
    try testing.expectError(error.TclError, thread.sendWait(&it, b, "for {set i 0} {$i < 1000} {incr i} {}", false));
    try testing.expectEqualStrings("compute limit reached", try it.str(it.result));
    _ = try thread.sendWait(&it, a, "for {set i 0} {$i < 100} {incr i} {}", false);
}

test "the memory limit of a thread stops only that thread" {
    if (!thread.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try host(&it);
    defer it.deinit();
    var lim = it.thread_limits;
    lim.mem_limit = 4 << 20;
    thread.setLimits(&it, lim);
    const id = try thread.create(&it, "", false, false);
    try testing.expectError(error.TclError, thread.sendWait(&it, id, "set s x; while 1 {append s $s}", false));
    try testing.expectEqualStrings("the thread used too much memory: its limit is -memory of thread::create, or --thread-mem", try it.str(it.result));
}

test "the total memory of the group fails the allocation of a thread" {
    if (!thread.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try host(&it);
    defer it.deinit();
    var lim = it.thread_limits;
    lim.total_mem = 8 << 20;
    thread.setLimits(&it, lim);
    const id = try thread.create(&it, "", false, false);
    try testing.expectError(error.TclError, thread.sendWait(&it, id, "set s x; while 1 {append s $s}", false));
    const g = it.worker.?.group;
    try testing.expect(g.memUsed() <= 8 << 20);
    // The memory of the ended thread goes back to the group.
    const id2 = try thread.create(&it, "", false, false);
    const v = try thread.sendWait(&it, id2, "string length [string repeat x 1000]", false);
    try testing.expectEqualStrings("1000", try it.str(v));
}

test "the tsv commands keep the inline forms of the core commands" {
    if (!thread.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try host(&it);
    defer it.deinit();
    _ = try it.eval("proc f {} {set x 1; incr x; lappend l a; llength $l}; f");
    try testing.expect(it.unsafe_epoch != it.epoch);
    try testing.expect(it.safe_epoch == it.epoch);
    // A proc of the same name in another namespace turns them off only
    // for the code of that namespace.
    _ = try it.eval("namespace eval other {proc set {args} {}}; f");
    try testing.expect(it.safe_epoch == it.epoch);
    const v = try it.eval("namespace eval other {proc g {} {set y 5}}; other::g");
    try testing.expectEqualStrings("", try it.str(v));
}

test "deinit of the host ends the pools and their jobs" {
    if (!thread.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try host(&it);
    _ = try it.eval("set p [tpool::create -minworkers 2 -maxworkers 4]; tpool::post $p {while 1 {}}; tpool::post $p {expr 1}; tpool::post -detached $p {while 1 {}}");
    _ = try it.eval("set q [tpool::create -minworkers 1]; tpool::release $q");
    it.deinit();
}

test "a later capability adds the thread commands that need it" {
    if (!@import("tchan.zig").supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try host(&it);
    defer it.deinit();
    try testing.expect(it.findCommand("thread::transfer") == null);
    try it.allow(@backingInt(tcl.interp.Capability.channels));
    try testing.expect(it.findCommand("thread::transfer") != null);
}

/// Starts a host, runs `setup`, and ends the host. The threads of the
/// script are in a wait or a loop at the end.
fn teardown(setup: []const u8) !void {
    var it: tcl.Interp = undefined;
    try host(&it);
    try it.allow(@backingInt(tcl.interp.Capability.event));
    _ = try it.eval(setup);
    it.deinit();
}

test "teardown of the host with threads in each kind of wait" {
    if (!thread.supported) return error.SkipZigTest;
    // A bytecode loop, a native loop, and vwait.
    try teardown("thread::create {while 1 {}}; thread::create {time {set x 1} 1000000000}; thread::create {vwait ::never}");
    // A mutex wait and a condition wait. The host holds the mutex.
    try teardown(
        \\set m [thread::mutex create]; thread::mutex lock $m
        \\thread::create [list thread::mutex lock $m]
        \\set c [thread::cond create]; set cm [thread::mutex create]
        \\thread::create [list apply {{c cm} {thread::mutex lock $cm; thread::cond wait $c $cm}} $c $cm]
        \\for {set i 0} {$i < 200000} {incr i} {}
    );
    // A tsv lock wait while the host holds the lock.
    try teardown("tsv::lock a {thread::create {tsv::set a x 1}; for {set i 0} {$i < 200000} {incr i} {}}");
    // Sends in the queues of busy threads, a join that waits, and a pool.
    try teardown(
        \\set t [thread::create {while 1 {}}]
        \\for {set i 0} {$i < 100} {incr i} {thread::send -async $t {set x 1}}
        \\set j [thread::create -joinable {after 100000}]
        \\set p [tpool::create -minworkers 2]; tpool::post $p {while 1 {}}
    );
}

test "teardown while a thread sends to the host" {
    if (!thread.supported) return error.SkipZigTest;
    try teardown("thread::create [list thread::send [thread::id] {while 1 {}}]; for {set i 0} {$i < 200000} {incr i} {}");
    try teardown("for {set i 0} {$i < 8} {incr i} {thread::create [list while 1 [list thread::send -async [thread::id] {set y 1}]]}; for {set i 0} {$i < 200000} {incr i} {}");
}

var hook_calls = std.atomic.Value(u32).init(0);
fn countHook(ctx: ?*anyopaque) void {
    _ = ctx;
    _ = hook_calls.fetchAdd(1, .acq_rel);
}

test "the message hook of the embedder runs for each message to its thread" {
    if (!thread.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try host(&it);
    defer it.deinit();
    hook_calls.store(0, .release);
    try testing.expect(thread.setMessageHook(&it, countHook, null));
    const id = try thread.create(&it, "", false, false);
    // The thread sends to the host, which waits in no loop of ztcl: the
    // hook is the only wake that an embedder loop gets.
    const me = try std.fmt.allocPrint(it.alloc(), "thread::send -async tid0x{x} {{set ::got 1}}", .{it.worker.?.id});
    _ = try thread.sendWait(&it, id, me, false);
    try testing.expect(hook_calls.load(.acquire) >= 1);
    _ = try thread.serve(&it, 64);
    try testing.expectEqualStrings("1", try it.str(try it.eval("set ::got")));
    try testing.expect(thread.setMessageHook(&it, null, null));
}

test "thread::cancel -unwind ends a thread in a loop, also in a catch (ztcl#2467)" {
    if (!thread.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try host(&it);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    // A loop with no catch, a loop in a catch, and a loop that tier 2
    // runs: the unwind goes through each catch and ends the thread.
    const bodies = [_][]const u8{
        "while 1 {}",
        "catch {while 1 {}}",
        "set i 0; catch {while 1 {incr i}}",
        // A loop in a child, and in a child of a child.
        "interp create c; interp eval c {catch {while 1 {}}}",
        "interp create c; interp create {c d}; interp eval c {catch {interp eval d {while 1 {catch {incr i}}}}}; while 1 {}",
    };
    for (bodies, 0..) |body, n| {
        const start = try std.fmt.allocPrint(testing.allocator,
            \\proc ep {{id info}} {{}}
            \\thread::errorproc ep
            \\set t [thread::create -joinable]
            \\thread::send -async $t {{tsv::set s go{d} 1; {s}}} r
            \\while {{![tsv::exists s go{d}]}} {{}}
            \\thread::cancel -unwind $t
        , .{ n, body, n });
        defer testing.allocator.free(start);
        _ = try it.eval(start);
        // The thread ends: before the fix of #2467 it ran on forever. The
        // wait is a loop with a bound, as the host has no event clock.
        try testing.expectEqualStrings("0", try it.str(try it.eval(
            \\for {set k 0} {$k < 20000000 && [thread::exists $t]} {incr k} {}
            \\thread::exists $t
        )));
        try testing.expectEqualStrings("1", try it.str(try it.eval("thread::join $t")));
    }
}

test "thread::create -caps gives the exact set: no clock in an empty list (ztcl#2556)" {
    if (!thread.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try host(&it);
    defer it.deinit();
    try testing.expectEqualStrings("{} {}", try it.str(try it.eval("set t [thread::create -caps {}]; thread::send $t {list [info commands clock] [info commands after]}")));
    try testing.expectEqualStrings("clock", try it.str(try it.eval("set t [thread::create]; thread::send $t {info commands clock}")));
}

test "tsv::lpop and lpush read an index with no call of a script (ztcl#2597)" {
    if (!thread.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try host(&it);
    defer it.deinit();
    // A `lindex` of the script that empties the list in use.
    const v = try it.eval(
        \\proc ::lindex args {incr ::calls; tsv::set a k {}; return 3}
        \\set calls 0
        \\foreach x {1 2 3 4} {tsv::lpush a k $x end}
        \\set r [tsv::lpop a k end-0]
        \\tsv::lpush a k z 0+1
        \\lappend r [tsv::get a k] $calls [catch {tsv::lpop a k x} m] $m
    );
    try testing.expectEqualStrings("4 {1 z 2 3} 0 1 {bad index \"x\": must be integer?[+-]integer? or end?[+-]integer?}", try it.str(v));
}

test "the list commands of tsv call no procedure of the script (ztcl#2622)" {
    if (!thread.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try host(&it);
    defer it.deinit();
    const v = try it.eval(
        \\tsv::set a k {a b c}
        \\foreach n {lindex lrange lsearch linsert lreplace lset apply} {
        \\    proc ::$n args {incr ::calls; tsv::unset a k; return mine}
        \\}
        \\set calls 0
        \\set r [list [tsv::lindex a k end] [tsv::lrange a k 0 end-1] [tsv::lsearch a k b]]
        \\tsv::linsert a k 1 x y
        \\lappend r [tsv::get a k]
        \\tsv::lreplace a k 0 1 z
        \\lappend r [tsv::get a k] [tsv::lset a k end {p q}] [tsv::lset a k {3 0} s] [tsv::lset a k 3 1 t]
        \\lappend r [tsv::get a k] [catch {tsv::lset a k 9 u} m] $m $calls
    );
    try testing.expectEqualStrings("c {a b} 1 {a x y b c} {z y b c} {z y b {p q}} {z y b {s q}} {z y b {s t}} {z y b {s t}} 1 {list index out of range} 0", try it.str(v));
}

test "tpool::cancel sets its variable with no lock held (ztcl#2597)" {
    if (!thread.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try host(&it);
    defer it.deinit();
    // The trace posts to the same pool.
    const v = try it.eval(
        \\set p [tpool::create -minworkers 0 -maxworkers 1]
        \\trace add variable v write {apply {args {set ::j [tpool::post $::p {expr 2}]}}}
        \\set r [tpool::cancel $p {} v]
        \\tpool::wait $p $j
        \\list $r $v [tpool::get $p $j]
    );
    try testing.expectEqualStrings("{} {} 2", try it.str(v));
}

/// The lowest free descriptor of the process.
fn freeFd() !i32 {
    const linux = std.os.linux;
    const rc = linux.fcntl(1, linux.F.DUPFD_CLOEXEC, 3);
    if (linux.errno(rc) != .SUCCESS) return error.SkipZigTest;
    _ = linux.close(@intCast(rc));
    return @intCast(rc);
}

test "a thread::create that fails closes its copy of the root folder (ztcl#2597)" {
    if (!thread.supported or @import("builtin").os.tag != .linux) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var it: tcl.Interp = undefined;
    try host(&it);
    defer it.deinit();
    const linux = std.os.linux;
    const rc = linux.openat(tmp.dir.handle, ".", .{ .DIRECTORY = true, .PATH = true, .CLOEXEC = true }, 0);
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(rc));
    it.fs.fd = @intCast(rc);
    try it.allow(@backingInt(tcl.interp.Capability.file) | @backingInt(tcl.interp.Capability.thread));
    const g = it.worker.?.group;
    const fd = try freeFd();

    // The count limit of the level.
    const li = @backingInt(thread.Isolation.interp);
    const running = g.level_running[li];
    g.level_running[li] = std.math.maxInt(u32);
    try testing.expectError(error.TclError, thread.create(&it, "", false, false));
    g.level_running[li] = running;
    try testing.expectEqual(fd, try freeFd());

    // The end of the group.
    g.stopping = true;
    try testing.expectError(error.TclError, thread.create(&it, "", false, false));
    g.stopping = false;
    try testing.expectEqual(fd, try freeFd());

    // The memory of the worker, of the list of workers, and of the start
    // of the OS thread.
    const gpa = g.gpa;
    var n: usize = 0;
    while (n < 3) : (n += 1) {
        g.workers.shrinkAndFree(gpa, g.workers.items.len);
        var fa = testing.FailingAllocator.init(gpa, .{ .fail_index = n });
        g.gpa = fa.allocator();
        const r = thread.create(&it, "", false, false);
        g.gpa = gpa;
        if (r) |_| break else |_| {}
        try testing.expectEqual(fd, try freeFd());
    }
    try testing.expect(n >= 2);
}
