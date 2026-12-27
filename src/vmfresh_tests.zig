//! Tests of the end of a guest of `-isolation vm` (ztcl#1330): the close
//! of its channel, the delete of its interpreter, and a limit stop.
//!
//! The first tests need no hypervisor. A fake start gives a job whose
//! thread writes to the output of the programs until the reader goes away,
//! as a guest with much output does. `live` counts the jobs that no free
//! ended. The last test starts real guests. It needs `bzImage` and
//! `agent.cpio` in `zig-out/vm-guest` (tools/vm-guest/README.md), and a
//! host with KVM or the Windows Hypervisor Platform.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const tcl = @import("ztcl.zig");
const proc = @import("proc.zig");
const sys = @import("sys.zig");
const vmexec = @import("vmexec.zig");
const Interp = tcl.Interp;
const Error = tcl.interp.Error;
const cap = tcl.interp.Capability;
const t = std.testing;
const pa = std.heap.page_allocator;

const on_win = builtin.os.tag == .windows;

var live: usize = 0;

const line: [4096]u8 = @splat('x');

const Fake = struct {
    /// The copy of the output of the programs, or the host end of a PTY.
    out: i32,
    thread: ?std.Thread = null,
    stop: std.atomic.Value(bool) = .init(false),
    end: proc.End = .{ .codes = &.{0}, .pids = &.{7} },

    const vtable: proc.Job.VTable = .{ .detach = detach, .wait = wait, .kill = kill, .done = done, .free = free };
    const ops: proc.Job.PtyOps = .{ .resize = resize, .size = size, .signal = signal, .status = status };

    fn of(ctx: *anyopaque) *Fake {
        return @ptrCast(@alignCast(ctx));
    }
    fn fill(f: *Fake) void {
        if (f.out < 0) return;
        while (!f.stop.load(.acquire)) switch (sys.write(f.out, &line)) {
            .err => return,
            else => {},
        };
    }
    fn detach(ctx: *anyopaque) bool {
        const f = of(ctx);
        f.thread = std.Thread.spawn(.{}, fill, .{f}) catch return false;
        return true;
    }
    fn wait(ctx: *anyopaque) *const proc.End {
        const f = of(ctx);
        if (f.thread) |x| x.join();
        f.thread = null;
        return &f.end;
    }
    fn kill(ctx: *anyopaque) void {
        of(ctx).stop.store(true, .release);
    }
    fn done(_: *anyopaque) bool {
        return false;
    }
    fn free(ctx: *anyopaque) void {
        const f = of(ctx);
        _ = wait(ctx);
        if (f.out >= 0) sys.close(f.out);
        pa.destroy(f);
        live -= 1;
    }
    fn resize(_: *anyopaque, _: u16, _: u16) void {}
    fn size(_: *anyopaque) [2]u16 {
        return .{ 80, 24 };
    }
    fn signal(_: *anyopaque, _: u8) void {}
    fn status(_: *anyopaque) ?i32 {
        return null;
    }
};

fn fakeJob(fd: i32, owner: ?*Interp) Error!proc.Job {
    const f = try pa.create(Fake);
    f.* = .{ .out = fd };
    live += 1;
    return .{ .ctx = f, .pids = &.{7}, .vt = &Fake.vtable, .pty = &Fake.ops, .owner = owner };
}

fn copyFd(fd: i32) i32 {
    const os = sys.os;
    return @intCast(os.fcntl(fd, os.F.DUPFD_CLOEXEC, 3));
}

fn fakeFresh(it: *Interp, _: []const tcl.Value, r: *const proc.Remote) Error!proc.Job {
    // The output of `exec ... &` is stdout, where the test runner has its
    // protocol: `idle` writes nothing.
    const idle = std.mem.eql(u8, r.stages[0].argv[0], "idle");
    return fakeJob(if (idle) -1 else copyFd(r.out_fd), it);
}

fn fakeRemote(_: *Interp, _: []const u8, r: *const proc.Remote) Error!proc.Job {
    return fakeJob(copyFd(r.out_fd), null);
}

fn fakePty(it: *Interp, _: []const tcl.Value, _: *const proc.PtySpec) Error!proc.PtyStart {
    const sp = sys.socketPair() orelse return it.fail("no socket pair", .{});
    return .{ .job = try fakeJob(sp[1], it), .fd = sp[0] };
}

fn setFake(it: *Interp) void {
    if (comptime !on_win) {
        it.execs.fresh = fakeFresh;
        it.execs.remote = fakeRemote;
    }
    it.execs.pty_fresh = fakePty;
}

const caps = @backingInt(cap.channels) | @backingInt(cap.exec) | @backingInt(cap.interp);

fn ev(it: *Interp, s: []const u8) ![]const u8 {
    const v = it.eval(s) catch |e| {
        std.debug.print("tcl error: {s}\n", .{it.str(it.result) catch ""});
        return e;
    };
    return it.str(v);
}

const open_sleep = "set c [open {|-isolation vm sleep 60} r]";

test "guest end: a close that does not block frees the job of its guest" {
    if (comptime on_win or !proc.supported) return error.SkipZigTest;
    var it: Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(caps);
    setFake(&it);
    _ = try ev(&it, open_sleep);
    try t.expectEqual(@as(usize, 1), live);
    try t.expectEqualStrings("", try ev(&it, "fconfigure $c -blocking 0; close $c"));
    try t.expectEqual(@as(usize, 0), live);
}

test "guest end: a guest of the script keeps its programs after a close that does not block" {
    if (comptime on_win or !proc.supported) return error.SkipZigTest;
    {
        var it: Interp = undefined;
        try it.init(t.allocator);
        defer it.deinit();
        try it.allow(caps);
        setFake(&it);
        _ = try ev(&it, "set c [open {|-vm vm1 sleep 60} r]; fconfigure $c -blocking 0; close $c");
        try t.expectEqual(@as(usize, 1), live);
    }
    try t.expectEqual(@as(usize, 0), live);
}

test "guest end: a limit stop frees each guest and leaves the channels open" {
    if (comptime !(on_win or proc.supported)) return error.SkipZigTest;
    var it: Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(caps);
    setFake(&it);
    // A terminal in a guest is for Linux and Windows only (docs/modules/pty.md).
    const has_pty = comptime (on_win or builtin.os.tag == .linux);
    if (comptime has_pty) _ = try ev(&it, "set p [ztcl::pty spawn -isolation vm sh]");
    var want: usize = @intFromBool(has_pty);
    if (comptime !on_win) {
        _ = try ev(&it, open_sleep ++ "; exec -isolation vm idle &");
        want += 2;
    }
    try t.expectEqual(want, live);
    // An error with units left changes no guest.
    try t.expectError(error.TclError, it.eval("error x"));
    try t.expectEqual(want, live);
    it.compute_limit = 100_000;
    try t.expectError(error.TclError, it.eval("while 1 {incr n}"));
    try t.expectEqualStrings("compute limit reached", try it.str(it.result));
    try t.expectEqual(@as(usize, 0), live);
    it.compute_limit = std.math.maxInt(u64);
    if (comptime has_pty) {
        try t.expectEqualStrings("signal KILL", try ev(&it, "ztcl::pty status $p"));
        try t.expectEqualStrings("1", try ev(&it, "read $p; set e [eof $p]; close $p; set e"));
    }
    if (comptime !on_win) try t.expectEqualStrings("-1 1", try ev(&it, "set r [list [gets $c line] [eof $c]]; close $c; set r"));
}

test "guest end: the delete of a child interpreter frees its guests" {
    if (comptime on_win or !proc.supported) return error.SkipZigTest;
    var it: Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(caps);
    for ([_][]const u8{ "", "interp transfer kid $c {}" }) |move| {
        _ = try ev(&it, "interp create kid");
        const kid = it.children.get("kid").?.it;
        try kid.allow(caps);
        setFake(kid);
        _ = try ev(&it, "set c [kid eval {" ++ open_sleep ++ "}]");
        _ = try ev(&it, "kid eval {exec -isolation vm idle &}");
        _ = try ev(&it, move);
        try t.expectEqual(@as(usize, 2), live);
        _ = try ev(&it, "interp delete kid");
        try t.expectEqual(@as(usize, 0), live);
        if (move.len > 0) try t.expectEqualStrings("-1", try ev(&it, "set r [gets $c line]; close $c; set r"));
    }
}

test "guest end: a limit stop frees the guest of a shared channel one time" {
    if (comptime on_win or !proc.supported) return error.SkipZigTest;
    var it: Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(caps);
    it.child_own_heap = true;
    setFake(&it);
    _ = try ev(&it, open_sleep ++ "; interp create kid; interp share {} $c kid");
    try it.children.get("kid").?.it.allow(caps);
    try t.expectEqualStrings("10", try ev(&it, "string length [kid eval [list read $c 10]]"));
    try t.expectEqual(@as(usize, 1), live);
    it.compute_limit = 100_000;
    try t.expectError(error.TclError, it.eval("while 1 {incr n}"));
    try t.expectEqual(@as(usize, 0), live);
    it.compute_limit = std.math.maxInt(u64);
    try t.expectEqualStrings("-1", try ev(&it, "interp delete kid; fconfigure $c -blocking 0; while {[string length [read $c 100000]]} {}; set r [gets $c x]; close $c; set r"));
}

fn pause(ms: i32) void {
    if (comptime on_win) @import("proc_windows.zig").sleepMs(ms) else proc.sleepMs(ms);
}

fn nowUs(_: ?*anyopaque) i64 {
    return vmexec.nowMs() * 1000;
}

test "guest end: real guests of ztcl::vm" {
    if (comptime !((builtin.os.tag == .linux or on_win) and builtin.cpu.arch == .x86_64)) return error.SkipZigTest;
    for ([_][]const u8{ "bzImage", "agent.cpio" }) |f| {
        const path = try std.fmt.allocPrint(t.allocator, "zig-out/vm-guest/{s}", .{f});
        defer t.allocator.free(path);
        std.Io.Dir.cwd().access(t.io, path, .{}) catch return error.SkipZigTest;
    }
    var it: Interp = undefined;
    try it.init(t.allocator);
    defer it.deinit();
    try it.allow(caps | @backingInt(cap.vm) | @backingInt(cap.file) | @backingInt(cap.clock));
    try tcl.fsroot.setRoot(&it, "zig-out/vm-guest");
    it.hosts.clock = .{ .now = nowUs };
    it.hosts.vm.max_guests = 1;
    _ = try ev(&it, "set boot {-kernel bzImage -initrd agent.cpio -cmdline {rdinit=/sbin/agent quiet} -memory 64}; set bb /bin/busybox");
    _ = it.eval("ztcl::vm delete [ztcl::vm create {*}$boot]") catch {
        std.debug.print("skip: {s}\n", .{it.str(it.result) catch ""});
        return error.SkipZigTest;
    };
    try guests(&it, 0);

    // A PTY: the close, then a limit stop.
    _ = try ev(&it, "set p [ztcl::pty spawn -isolation vm {*}$boot $bb sleep 60]");
    try guests(&it, 1);
    _ = try ev(&it, "close $p");
    try guests(&it, 0);
    // The output fills the socket, and no script reads it.
    _ = try ev(&it, "set p [ztcl::pty spawn -isolation vm {*}$boot $bb yes]");
    pause(500);
    try stop(&it);
    try t.expectEqualStrings("signal KILL", try ev(&it, "set r [ztcl::pty status $p]; close $p; set r"));
    if (comptime on_win) return;

    _ = try ev(&it, "proc start {args} {open \"|-isolation vm $::boot $::bb $args\" r+}");
    // A close that does not block, also with a full pipe.
    for ([_][]const u8{ "sleep 60", "yes" }) |cmd| {
        const s = try std.fmt.allocPrint(t.allocator, "set c [start {s}]", .{cmd});
        defer t.allocator.free(s);
        _ = try ev(&it, s);
        pause(300);
        try t.expectEqualStrings("1", try ev(&it, "fconfigure $c -blocking 0; set t [clock milliseconds]; close $c; expr {[clock milliseconds] - $t < 2000}"));
        try guests(&it, 0);
    }
    // A close that blocks waits for the end of the programs.
    _ = try ev(&it, "set c [start cat]; close $c write; close $c");
    try guests(&it, 0);
    try t.expectEqualStrings("1", try ev(&it, "set c [start sleep 2]; set t [clock milliseconds]; close $c; expr {[clock milliseconds] - $t > 1500}"));
    try guests(&it, 0);
    // A limit stop, with a full pipe.
    _ = try ev(&it, "set c [start yes]");
    pause(300);
    try guests(&it, 1);
    try stop(&it);
    try t.expectEqualStrings("-1 1", try ev(&it, "set r [list [gets $c line] [eof $c]]; catch {close $c}; set r"));
    // A guest of the script stays.
    _ = try ev(&it, "set vm [ztcl::vm create {*}$boot]; ztcl::vm start $vm; set c [open \"|-vm $vm $bb sleep 60\" r]; fconfigure $c -blocking 0; close $c");
    try t.expectEqualStrings("running", try ev(&it, "ztcl::vm status $vm"));
    _ = try ev(&it, "ztcl::vm delete $vm");
    try guests(&it, 0);
}

/// Checks the count of guests, which is 0 or 1, by the limit of one guest:
/// a `create` works only with no other guest.
fn guests(it: *Interp, want: u1) !void {
    const s = "if {[catch {ztcl::vm create {*}$boot} v]} {set v} else {ztcl::vm delete $v; set v 0}";
    try t.expectEqualStrings(if (want == 0) "0" else "the interpreter has 1 guests, the limit", try ev(it, s));
}

fn stop(it: *Interp) !void {
    const was = it.compute_limit;
    it.compute_limit = 100_000;
    try t.expectError(error.TclError, it.eval("while 1 {incr n}"));
    it.compute_limit = was;
    try guests(it, 0);
}
