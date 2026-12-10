//! Tests of the isolated threads: the protocol, tsv and the locks
//! through the broker, the transfer of a channel, and the errors.
//! The tests moved from tests.zig with no change (#537, item 3 of the
//! review); tests.zig imports this file.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("ztcl.zig");

fn isoSpawn(_: ?*anyopaque) ?tcl.isothread.Fd {
    if (comptime @import("builtin").os.tag == .windows) {
        // An overlapped pipe pair, as the sandbox makes it.
        const ends = @import("isolate_windows.zig").pipePair(std.heap.page_allocator) catch return null;
        const t = tcl.isoproto.Transport.init(ends.child) catch return null;
        const th = std.Thread.spawn(.{}, isoChild, .{t}) catch return null;
        th.detach();
        return ends.parent;
    }
    var fds: [2]i32 = undefined;
    if (@import("builtin").os.tag == .linux) {
        const l = std.os.linux;
        if (l.errno(l.socketpair(l.AF.UNIX, l.SOCK.STREAM, 0, &fds)) != .SUCCESS) return null;
    } else if (std.c.socketpair(std.c.AF.UNIX, std.c.SOCK.STREAM, 0, &fds) != 0) return null;
    const t = tcl.isoproto.Transport.init(fds[1]) catch return null;
    const th = std.Thread.spawn(.{}, isoChild, .{t}) catch return null;
    th.detach();
    return fds[0];
}

fn isoChild(t: tcl.isoproto.Transport) void {
    _ = tcl.isothread.childMain(std.heap.page_allocator, t, .{});
}

test "isolated threads: send, results, errors, exit, and names across the protocol" {
    if (comptime !tcl.isothread.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.iso_spawn = .{ .spawn = isoSpawn };
    try it.allow(@backingInt(tcl.interp.Capability.thread));
    _ = try it.eval("set t [thread::create -isolation process -joinable {proc sq x {expr {$x*$x}}; thread::wait}]");
    try std.testing.expectEqualStrings("144", try it.str(try it.eval("thread::send $t {sq 12}")));
    try std.testing.expectEqualStrings("a {b c} 3", try it.str(try it.eval("thread::send $t {list a {b c} 3}")));
    // The kinds cross: an integer stays an integer.
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("string is wide -strict [thread::send $t {expr {2**62}}]")));
    try std.testing.expectEqualStrings("boom {MY CODE}", try it.str(try it.eval("catch {thread::send $t {error boom {} {MY CODE}}} m o; list $m [dict get $o -errorcode]")));
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("expr {$t in [thread::names]}")));
    // A send of the child to the parent, and its answer.
    try std.testing.expectEqualStrings("42", try it.str(try it.eval("thread::send $t [list thread::send [thread::id] {set ::back 42}]; set ::back")));
    _ = try it.eval("thread::release $t");
    try std.testing.expectEqualStrings("0", try it.str(try it.eval("thread::join $t")));
    try std.testing.expectEqualStrings("3", try it.str(try it.eval("thread::join [thread::create -isolation process -joinable {thread::exit 3}]")));
    try std.testing.expectEqualStrings("ZTCL ISOLATION LEVEL", try it.str(try it.eval("catch {thread::create -isolation vm {}}; set ::errorCode")));
    try std.testing.expectEqualStrings("bad isolation level \"x\": must be interp, process, or vm", try it.str(try it.eval("catch {thread::create -isolation x {}} m; set m")));
}

test "isolated threads: tsv and the locks through the broker" {
    if (comptime !tcl.isothread.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.iso_spawn = .{ .spawn = isoSpawn };
    try it.allow(@backingInt(tcl.interp.Capability.thread));
    _ = try it.eval("tsv::set a x 1; tsv::set a l {1 2}; set t [thread::create -isolation process -joinable {thread::wait}]");
    try std.testing.expectEqualStrings("6 6", try it.str(try it.eval("list [thread::send $t {tsv::incr a x 5}] [tsv::get a x]")));
    try std.testing.expectEqualStrings("3", try it.str(try it.eval("thread::send $t {tsv::lappend a l 3; tsv::llength a l}")));
    try std.testing.expectEqualStrings("no key a(no)", try it.str(try it.eval("thread::send $t {catch {tsv::get a no} m; set m}")));
    try std.testing.expectEqualStrings("12", try it.str(try it.eval("thread::send $t {tsv::lock a {tsv::set a y [expr {[tsv::get a x] * 2}]}}; tsv::get a y")));
    try std.testing.expectEqualStrings("16", try it.str(try it.eval("thread::send $t {[tsv::object a x] incr 10}")));
    // A mutex that the child holds at its end goes free.
    _ = try it.eval("set m [thread::mutex create]; thread::send $t \"thread::mutex lock $m\"; thread::release $t; thread::join $t");
    try std.testing.expectEqualStrings("ok", try it.str(try it.eval("thread::mutex lock $m; thread::mutex unlock $m; set _ ok")));
}

test "isolated threads: thread::transfer moves a channel across the processes" {
    if (comptime !tcl.isothread.supported) return error.SkipZigTest;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [256]u8 = undefined;
    const root = try std.fmt.bufPrint(&buf, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.iso_spawn = .{ .spawn = isoSpawn };
    try it.allow(@backingInt(tcl.interp.Capability.thread) | @backingInt(tcl.interp.Capability.file) | @backingInt(tcl.interp.Capability.channels));
    try tcl.fsroot.setRoot(&it, root);
    _ = try it.eval("set w [open d.txt w]; puts $w one\\ntwo\\nthree; close $w");
    _ = try it.eval("set t [thread::create -isolation process -joinable {thread::wait}]; set f [open d.txt]; gets $f");
    if (comptime !tcl.isothread.moves_channels) {
        try std.testing.expectEqualStrings("ZTCL ISOLATION TRANSFER", try it.str(try it.eval("catch {thread::transfer $t $f}; set ::errorCode")));
        try std.testing.expectEqualStrings("two", try it.str(try it.eval("gets $f")));
        return;
    }
    // The buffered input goes along with the descriptor.
    try std.testing.expectEqualStrings("0 two", try it.str(try it.eval("thread::transfer $t $f; list [expr {$f in [file channels]}] [thread::send $t \"gets $f\"]")));
    try std.testing.expectEqualStrings("three", try it.str(try it.eval("thread::send $t \"thread::transfer [thread::id] $f\"; gets $f")));
    _ = try it.eval("close $f; thread::release $t; thread::join $t");
}

test "isolated threads: no runner gives an error" {
    if (comptime !tcl.isothread.supported or !tcl.isothread.spawns_runner) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.thread));
    try std.testing.expectEqualStrings("ZTCL ISOLATION RUNNER", try it.str(try it.eval("catch {thread::create -isolation process {}}; set ::errorCode")));
}

test "isolated threads: a creator in host mode with files gets an error" {
    if (comptime !tcl.isothread.supported or !tcl.isothread.spawns_runner) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.iso_runner = "ztcl";
    try it.allow(@backingInt(tcl.interp.Capability.thread) | @backingInt(tcl.interp.Capability.file));
    try tcl.fsroot.setHost(&it);
    try std.testing.expectEqualStrings("ZTCL ISOLATION HOSTFILES", try it.str(try it.eval("catch {thread::create -isolation process {}}; set ::errorCode")));
    try std.testing.expectEqualStrings("host file mode is not available in an isolated thread: give the thread a root folder, or pass -files host", try it.str(try it.eval("catch {thread::create -isolation process {}} m; set m")));
    try std.testing.expectEqualStrings("bad files mode \"x\": must be host or root", try it.str(try it.eval("catch {thread::create -isolation process -files x {}} m; set m")));
    try std.testing.expectEqualStrings("-files host needs -isolation process", try it.str(try it.eval("catch {thread::create -files host {}} m; set m")));
    // A creator with a root folder has no files of the host to give.
    try tcl.fsroot.setRoot(&it, ".zig-cache");
    try std.testing.expectEqualStrings("-files host needs a creator in host mode", try it.str(try it.eval("catch {thread::create -isolation process -files host {}} m; set m")));
}
