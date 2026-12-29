//! Tests of `ztcl::watch` (`watch.zig`) in a root folder below
//! `.zig-cache`, on each platform of `watch.supported`.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("ztcl.zig");
const cap = tcl.interp.Capability;

const ev = @import("testkit.zig").eval;

/// The changes of the watcher `$w` once they settle. FSEvents on macOS
/// delivers a change some milliseconds after it, so this polls until a
/// poll after the first change brings no more, for at most 2 seconds.
fn nap() void {
    // Linux and Windows have the sleep of the `ztcl` program; macOS has no
    // poll of a null list, so it uses nanosleep.
    if (@import("builtin").os.tag != .macos) return tcl.proc.sleepMs(20);
    const ts: std.c.timespec = .{ .sec = 0, .nsec = 20 * std.time.ns_per_ms };
    _ = std.c.nanosleep(&ts, null);
}

fn settled(it: *tcl.Interp) ![]const u8 {
    _ = try ev(it, "set ::acc {}");
    var last: usize = 0;
    var quiet: u32 = 0;
    var k: u32 = 0;
    while (k < 100) : (k += 1) {
        const n = try std.fmt.parseInt(usize, try ev(it, "lappend ::acc {*}[ztcl::watch changes $w]; llength $::acc"), 10);
        if (n > 0 and n == last) quiet += 1 else quiet = 0;
        last = n;
        if (quiet >= 3) break;
        nap();
    }
    return ev(it, "set ::acc");
}

/// Runs `script` in an interpreter with the files of the host, and
/// copies its result to `buf`.
fn host(script: []const u8, buf: []u8) ![]const u8 {
    var h: tcl.Interp = undefined;
    try h.init(std.testing.allocator);
    defer h.deinit();
    try tcl.fsroot.setHost(&h);
    try h.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    const r = try ev(&h, script);
    @memcpy(buf[0..r.len], r);
    return buf[0..r.len];
}

/// Makes the empty folder `.zig-cache/<name>-<pid>` and gives its full
/// path. The pid keeps two runs of the tests in one tree at once out of
/// each other's folder: with one name, the start or the end of one
/// deleted the folder of the other.
fn fresh(name: []const u8, buf: []u8) ![]const u8 {
    var script: [160]u8 = undefined;
    return host(try std.fmt.bufPrint(&script, "set d [file normalize .zig-cache/{s}-{d}]; file delete -force $d; file mkdir $d; set d", .{ name, pid() }), buf);
}

fn pid() u32 {
    if (@import("builtin").os.tag == .windows) return GetCurrentProcessId();
    return @intCast(tcl.sys.os.getpid());
}
extern "kernel32" fn GetCurrentProcessId() callconv(.winapi) u32;

fn remove(dir: []const u8) void {
    var script: [400]u8 = undefined;
    var out: [8]u8 = undefined;
    _ = host(std.fmt.bufPrint(&script, "file delete -force {{{s}}}", .{dir}) catch return, &out) catch {};
}

/// An interpreter with the root folder `.zig-cache/ztcl-watch-<pid>`.
fn jail(it: *tcl.Interp, buf: []u8) ![]const u8 {
    const root = try fresh("ztcl-watch", buf);
    try it.init(std.testing.allocator);
    try tcl.fsroot.setRoot(it, root);
    // The paths of POSIX on each host, so the lists are the same.
    tcl.fsroot.setWindowsPaths(it, false);
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    return root;
}

test "ztcl::watch is absent without file" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.event));
    try std.testing.expect(it.findCommand("ztcl::watch") == null);
}

test "ztcl::watch reports the changes of a folder" {
    if (!tcl.watch.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    var buf: [400]u8 = undefined;
    const root = try jail(&it, &buf);
    defer {
        _ = it.eval("file delete -force /src /a.tcl /b.tcl /c.tcl") catch {};
        it.deinit();
        remove(root);
    }
    _ = try ev(&it, "file mkdir /src; set w [ztcl::watch add -recursive /]");
    try std.testing.expectEqualStrings("", try ev(&it, "ztcl::watch changes $w"));
    // The new files are empty: a write after the creation is a second change,
    // and the watcher reports it when it looks between the two (#2656).
    _ = try ev(&it, "close [open /a.tcl w]; close [open /src/b.tcl w]");
    try std.testing.expectEqualStrings("{created /a.tcl} {created /src/b.tcl}", try settled(&it));
    _ = try ev(&it, "set f [open /a.tcl a]; puts $f y; close $f");
    try std.testing.expectEqualStrings("{modified /a.tcl}", try settled(&it));
    _ = try ev(&it, "file rename /a.tcl /c.tcl; file delete /src/b.tcl");
    try std.testing.expectEqualStrings("{moved /a.tcl} {created /c.tcl} {deleted /src/b.tcl}", try settled(&it));
    // A new folder gets a watch.
    _ = try ev(&it, "file mkdir /src/new");
    _ = try settled(&it);
    _ = try ev(&it, "set f [open /src/new/d.tcl w]; close $f");
    try std.testing.expectEqualStrings("{created /src/new/d.tcl}", try settled(&it));
    // A path outside the root and a bad name are errors.
    try std.testing.expectEqualStrings("1", try ev(&it, "catch {ztcl::watch add /../..}"));
    try std.testing.expectEqualStrings("{can not find watcher named \"watch99\"} {ZTCL WATCH HANDLE}", try ev(&it, "catch {ztcl::watch changes watch99} m o; list $m [dict get $o -errorcode]"));
    // The name of the subcommand is checked before the count and the
    // handle (#725).
    for ([_][]const u8{ "ztcl::watch bogus", "ztcl::watch bogus watch9", "ztcl::watch bogus $w" }) |c| {
        const script = try std.fmt.allocPrint(it.alloc(), "catch {{{s}}} m o; list $m [dict get $o -errorcode]", .{c});
        try std.testing.expectEqualStrings("{unknown subcommand \"bogus\": must be add, changes, fd, or remove} {TCL LOOKUP SUBCOMMAND bogus}", try ev(&it, script));
    }
    _ = try ev(&it, "ztcl::watch remove $w");
    try std.testing.expectEqualStrings("1", try ev(&it, "catch {ztcl::watch changes $w}"));
}

test "ztcl::watch gives host paths in host mode" {
    if (!tcl.watch.supported) return error.SkipZigTest;
    var buf: [400]u8 = undefined;
    const dir = try fresh("ztcl-watch-host", &buf);
    defer remove(dir);
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer {
        _ = it.eval("file delete -force $d") catch {};
        it.deinit();
    }
    try tcl.fsroot.setHost(&it);
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    var script: [600]u8 = undefined;
    _ = try ev(&it, try std.fmt.bufPrint(&script, "set d {{{s}}}; file mkdir $d/src; set w [ztcl::watch add -recursive $d]", .{dir}));
    _ = try ev(&it, "set f [open $d/a.tcl w]; close $f; set f [open $d/src/b.tcl w]; close $f");
    _ = try settled(&it);
    try std.testing.expectEqualStrings("1", try ev(&it, "expr {$::acc eq [list [list created $d/a.tcl] [list created $d/src/b.tcl]]}"));
    _ = try ev(&it, "file mkdir $d/src/new");
    _ = try settled(&it);
    _ = try ev(&it, "set f [open $d/src/new/c.tcl w]; close $f");
    _ = try settled(&it);
    try std.testing.expectEqualStrings("1", try ev(&it, "expr {$::acc eq [list [list created $d/src/new/c.tcl]]}"));
    _ = try ev(&it, "ztcl::watch remove $w");
}

test "ztcl::watch gives the one pair of an overflow" {
    // FSEvents delivers the changes in parts, so a read on macOS can
    // have fewer than 4,096 pairs.
    if (!tcl.watch.supported or @import("builtin").os.tag == .macos) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    var buf: [400]u8 = undefined;
    const root = try jail(&it, &buf);
    defer {
        _ = it.eval("file delete -force /q") catch {};
        it.deinit();
        remove(root);
    }
    // 4,200 new files are more than 4,096 pairs on Linux, and more than
    // the buffer of a read on Windows, where the changes of the reads
    // before the lost buffer stayed in the list (#725).
    _ = try ev(&it, "file mkdir /q; set w [ztcl::watch add /q]");
    _ = try ev(&it, "for {set i 0} {$i < 4200} {incr i} {set f [open /q/[format %04d $i] w]; puts -nonewline $f x; close $f}");
    try std.testing.expectEqualStrings("{overflow /}", try ev(&it, "ztcl::watch changes $w"));
    // The next read starts a new list.
    _ = try ev(&it, "ztcl::watch changes $w; set f [open /q/after w]; close $f");
    try std.testing.expectEqualStrings("{created /q/after}", try settled(&it));
}

test "ztcl::watch changes -wait gives the changes of one step in one list" {
    if (!tcl.watch.supported) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    var buf: [400]u8 = undefined;
    const root = try jail(&it, &buf);
    defer {
        _ = it.eval("file delete -force /w") catch {};
        it.deinit();
        remove(root);
    }
    _ = try ev(&it, "file mkdir /w; set w [ztcl::watch add /w]");
    // No change: an empty list after the time.
    const t0 = @import("meter.zig").monoNs();
    try std.testing.expectEqualStrings("", try ev(&it, "ztcl::watch changes -wait 60 $w"));
    try std.testing.expect(@import("meter.zig").monoNs() - t0 >= 50 * std.time.ns_per_ms);
    // The changes of one step, with no other read: a create and a delete
    // of one file merge, and the other file stays created.
    _ = try ev(&it, "set f [open /w/a w]; close $f; set f [open /w/b w]; close $f; file delete /w/a");
    // FSEvents gives the merged events of /w/a after /w/b, so the order
    // of the list is that of the system.
    try std.testing.expectEqualStrings("{created /w/b} {deleted /w/a}", try ev(&it, "lsort -index 1 -decreasing [ztcl::watch changes -wait 3000 $w]"));
    try std.testing.expectEqualStrings("", try ev(&it, "ztcl::watch changes $w"));
    try std.testing.expectEqualStrings("expected a time from 0 to 10000 ms but got \"-1\"", try ev(&it, "catch {ztcl::watch changes -wait -1 $w} m; set m"));
}
