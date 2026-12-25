//! Tests of the limit of the open descriptors of a child (`chanlimit.zig`):
//! each command that opens a channel, the children of a child, a server at
//! its limit, a shared channel, and the option of `interp limit`.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("ztcl.zig");
const t = std.testing;
const Cap = tcl.interp.Capability;

const host = struct {
    fn now(_: ?*anyopaque) i64 {
        return std.Io.Clock.awake.now(t.io).toMicroseconds();
    }
    fn sleep(_: ?*anyopaque, us: i64) void {
        t.io.sleep(.fromMicroseconds(us), .awake) catch {};
    }
};

const Bench = struct {
    it: tcl.Interp,
    tmp: t.TmpDir,

    fn init(b: *Bench, own_heap: bool) !void {
        if (tcl.sys.pipe()) |p| {
            tcl.sys.close(p[0]);
            tcl.sys.close(p[1]);
        } else return error.SkipZigTest;
        b.tmp = t.tmpDir(.{});
        errdefer b.tmp.cleanup();
        try b.it.init(t.allocator);
        errdefer b.it.deinit();
        var buf: [256]u8 = undefined;
        try tcl.fsroot.setRoot(&b.it, try std.fmt.bufPrint(&buf, ".zig-cache/tmp/{s}", .{b.tmp.sub_path}));
        var caps = @backingInt(Cap.interp) | @backingInt(Cap.file) | @backingInt(Cap.channels);
        caps |= @backingInt(Cap.event) | @backingInt(Cap.socket);
        try b.it.allow(caps);
        b.it.hosts.event = .{ .now = host.now, .sleep = host.sleep };
        b.it.hosts.net = .loopback;
        b.it.child_own_heap = own_heap;
    }

    fn deinit(b: *Bench) void {
        b.it.deinit();
        b.tmp.cleanup();
    }

    fn expect(b: *Bench, script: []const u8, want: []const u8) !void {
        const got = b.it.eval(script) catch {
            std.debug.print("{s}\n  error: {s}\n", .{ script, try b.it.str(b.it.result) });
            return error.TestUnexpectedResult;
        };
        try t.expectEqualStrings(want, try b.it.str(got));
    }
};

/// `fill C SCRIPT` runs SCRIPT in C until it fails: the count, the error,
/// and its code.
const fill =
    \\proc fill {c script} {
    \\    set n 0
    \\    while {$n < 500 && ![catch {$c eval $script} m o]} {incr n}
    \\    list $n $m [dict get $o -errorcode]
    \\}
;

test "chanlimit: a safe child stops at its limit, and the parent goes on" {
    for ([_]bool{ false, true }) |own| {
        var b: Bench = undefined;
        try b.init(own);
        defer b.deinit();
        try b.expect(fill, "");
        try b.expect("interp create -safe c; fill c {chan pipe}", "32 {couldn't create pipe: the interpreter has at most 64 open descriptors} {ZTCL LIMIT CHANNELS}");
        try b.expect("set p [chan pipe]; close [lindex $p 0]; close [lindex $p 1]", "");
        // A closed channel makes room.
        try b.expect("c eval {foreach x [chan names] {close $x}}; fill c {chan pipe}", "32 {couldn't create pipe: the interpreter has at most 64 open descriptors} {ZTCL LIMIT CHANNELS}");
        // A trusted child and the root have no limit.
        try b.expect("interp create d; list [d limit channels] [catch {d eval {for {set i 0} {$i < 80} {incr i} {chan pipe}}}]", "{-value {}} 0");
    }
}

test "chanlimit: each command counts, also in the children of the child" {
    var b: Bench = undefined;
    try b.init(false);
    defer b.deinit();
    try b.expect(fill, "");
    try b.expect("set S [socket -server {apply {{c h p} {}}} -myaddr 127.0.0.1 0]; set port [lindex [fconfigure $S -sockname] 2]; close [open f w]; list", "");
    try b.expect("interp create -safe c; interp expose c open; interp expose c socket; c limit channels -value 6", "");
    try b.expect("fill c {open f}", "6 {couldn't open \"f\": the interpreter has at most 6 open descriptors} {ZTCL LIMIT CHANNELS}");
    try b.expect("c eval {foreach x [chan names] {close $x}}; fill c {socket -server x -myaddr 127.0.0.1 0}", "6 {couldn't open socket: the interpreter has at most 6 open descriptors} {ZTCL LIMIT CHANNELS}");
    try b.expect("c eval {foreach x [chan names] {close $x}}; fill c \"socket 127.0.0.1 $port\"", "6 {couldn't open socket: the interpreter has at most 6 open descriptors} {ZTCL LIMIT CHANNELS}");
    // Two children of the child share its 6, and cannot raise them: each
    // one has a pipe and the descriptor of its root folder.
    try b.expect("c eval {foreach x [chan names] {close $x}; interp create a; interp create b; a limit channels -value 500; a eval {chan pipe}; b eval {chan pipe}}; list [lindex [fill c {a eval {chan pipe}}] 0] [lindex [fill c {b eval {chan pipe}}] 0] [lindex [fill c {open f}] 0]", "0 0 0");
    try b.expect("c eval {interp delete a}; fill c {b eval {chan pipe}}", "1 {couldn't create pipe: the interpreter has at most 6 open descriptors} {ZTCL LIMIT CHANNELS}");
}

test "chanlimit: a server at its limit closes a new connection and goes on" {
    var b: Bench = undefined;
    try b.init(false);
    defer b.deinit();
    try b.expect("interp create -safe c; interp expose c socket; c eval {set got {}; proc take {s h p} {lappend ::got $s}; set S [socket -server take -myaddr 127.0.0.1 0]}; c limit channels -value 2; set port [lindex [c eval {chan configure $S -sockname}] 2]; list", "");
    try b.expect("set k {}; foreach i {1 2 3} {lappend k [socket 127.0.0.1 $port]}; after 200 {set z 1}; vwait z; c eval {llength $got}", "1");
    // The first has its connection, and the two others see the end.
    try b.expect("lmap s [lrange $k 1 2] {read $s}", "{} {}");
    try b.expect("c eval {close [lindex $got 0]}; lappend k [socket 127.0.0.1 $port]; after 200 {set z 1}; vwait z; c eval {llength $got}", "2");
}

test "chanlimit: interp limit channels, and a shared channel" {
    var b: Bench = undefined;
    try b.init(false);
    defer b.deinit();
    try b.expect("interp create -safe c; list [c limit channels] [interp limit c channels -value] [interp limit c ch]", "{-value 64} 64 {-value 64}");
    try b.expect("list [interp limit c channels -value {}] [c limit channels]", "{} {-value {}}");
    // The prefix c stays the type of Tcl.
    try b.expect("c limit c", "-command {} -granularity 1 -value {}");
    try b.expect("list [catch {c limit channels -value -1} m] $m [catch {c limit channels -command x} m] $m [catch {interp limit {} channels} m] $m", "1 {channel limit value must be at least 0} 1 {bad option \"-command\": must be -value} 1 {limits on current interpreter inaccessible}");
    // The parent can pass the limit with a channel of its own.
    try b.expect("c limit channels -value 1; foreach x [chan pipe] {interp transfer {} $x c}; list [llength [c eval {chan names}]] [catch {c eval {chan pipe}}]", "2 1");
}

test "chanlimit: the folder of a child of the child counts" {
    var b: Bench = undefined;
    try b.init(false);
    defer b.deinit();
    try b.expect(fill, "");
    // The folder that the parent gives to c itself is free.
    try b.expect("interp create -safe -capabilities {file channels interp} c; c limit channels -value 6; fill c {interp create -capabilities {file channels}}", "6 {couldn't create interpreter: the interpreter has at most 6 open descriptors} {ZTCL LIMIT CHANNELS}");
    try b.expect("lindex [fill c {chan pipe}] 0", "0");
    // A child without files has no folder, and a deleted one makes room.
    try b.expect("c eval {interp create -capabilities {} x; foreach i [interp children] {interp delete $i}}; lindex [fill c {interp create -capabilities file}] 0", "6");
    // The parent above gets the error when it makes the child.
    try b.expect("list [catch {interp create -capabilities file {c z}} m o] $m [dict get $o -errorcode]", "1 {couldn't create interpreter: the interpreter has at most 6 open descriptors} {ZTCL LIMIT CHANNELS}");
    // `file tempfile` leaves no empty file at the limit.
    try b.expect("interp create d; d limit channels -value 1; list [lindex [fill d {file tempfile n t.x}] 0] [llength [glob -nocomplain t*]]", "1 1");
}
