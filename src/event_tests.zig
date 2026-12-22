//! Tests of the event loop of `event.zig` that need an interpreter. The
//! tests in `event.zig` itself use no interpreter, because the stub
//! library of C packages (`cext_stubs.zig`) compiles them too.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("interp/interp.zig");
const Interp = interp.Interp;

test "event: vwait of a host that runs the events names the variable" {
    const tk = @import("testkit.zig");
    for ([_]bool{ false, true }) |nine| {
        var it: Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        if (nine) it.tcl = .v9_1;
        try it.allow(@backingInt(interp.Capability.event));
        it.hosts.event = .{ .now = tk.now, .sleep = null };
        try std.testing.expectEqualStrings("can't wait for variable \"y\": the host runs the events", try tk.eval(&it, "catch {vwait y} m; set m"));
    }
}

test "event: after with a time past the end of the clock is an error in Tcl 9 (#2383)" {
    const tk = @import("testkit.zig");
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.tcl = .v9_1;
    try it.allow(@backingInt(interp.Capability.event));
    it.hosts.event = .{ .now = tk.now, .sleep = null };
    // timer-12.9 of Tcl 9.1.
    try std.testing.expectEqualStrings("1 {time too far away} 0", try tk.eval(&it,
        \\set r [list [catch {after 9223372036854776 s {}} m] $m]
        \\lappend r [catch {after 10 {}}]
    ));
}

test "coroutine: a yield in a handler of vwait or update in a coroutine is an error, as in Tcl (ztcl#2383)" {
    const cap = interp.Capability;
    for ([_]interp.TclVersion{ .v8_6, .v9_1 }) |v| {
        var it: Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.allow(@backingInt(cap.event));
        @import("testkit.zig").clock = 0;
        @import("testkit.zig").fakeEvents(&it);
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings("1 {cannot yield: C stack busy} 1 {cannot yield: C stack busy}", try it.str(try it.eval(
            \\coroutine c apply {{} {
            \\    after 0 {set ::r [catch {yield} ::m]}
            \\    vwait ::r
            \\    after 0 {set ::r2 [catch {yieldto string cat x} ::m2]}
            \\    update
            \\    set ::out [list $::r $::m $::r2 $::m2]
            \\}}
            \\set ::out
        )));
    }
}

test "error: an error msg info in an after handler after a caught error at the global level has the line of its own error (ztcl#2383)" {
    const cap = interp.Capability;
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(cap.event));
    @import("testkit.zig").clock = 0;
    @import("testkit.zig").fakeEvents(&it);
    try std.testing.expectEqualStrings("    (\"foreach\" body line 1)", try it.str(try it.eval(
        \\uplevel #0 {
        \\
        \\    catch {error first}
        \\}
        \\after 0 {catch {foreach x 1 {error E EI}}; set ::done 1}
        \\vwait ::done
        \\lindex [split $::errorInfo "\n"] 1
    )));
}

/// Each read of this clock moves it, so the timer ends the wait of a
/// loop that uses no units.
const Tick = struct {
    var us: i64 = 0;
    fn now(_: ?*anyopaque) i64 {
        us += 100;
        return us;
    }
    fn sleep(_: ?*anyopaque, n: i64) void {
        us += n;
    }
};

test "event: a handler with no command uses compute units" {
    if (!@import("fileattr.zig").supported) return error.SkipZigTest;
    const tk = @import("testkit.zig");
    const cap = interp.Capability;
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(cap.event) | @backingInt(cap.channels) | @backingInt(cap.file));
    try @import("fsroot.zig").setHost(&it);
    it.hosts.event = .{ .now = Tick.now, .sleep = Tick.sleep };
    _ = try tk.eval(&it, try tk.own(it.alloc(), "set d [file join [pwd] .zig-cache ztcl-emptyhandler-test]; file mkdir $d; set f [open $d/f w+]; puts $f x; flush $f; seek $f 0"));
    defer tk.removeOwn("ztcl-emptyhandler-test");
    for ([_][]const u8{ "readable", "writable" }) |mode| {
        it.compute_limit = 1000;
        try it.setVar("mode", .{ .str = mode });
        try std.testing.expectError(error.TclError, it.eval("fileevent $f $mode { }; after 2000 {set done 1}; vwait done"));
        try std.testing.expectEqualStrings("compute limit reached", try it.str(it.result));
        it.compute_limit = std.math.maxInt(u64);
        _ = try tk.eval(&it, "fileevent $f $mode {}; foreach i [after info] {after cancel $i}");
    }
}

test "event: a limit callback that deletes the interp of a handler with no command" {
    if (!@import("fileattr.zig").supported) return error.SkipZigTest;
    const tk = @import("testkit.zig");
    const cap = interp.Capability;
    for ([_]bool{ false, true }) |own| {
        var it: Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        it.child_own_heap = own;
        try it.allow(@backingInt(cap.event) | @backingInt(cap.channels) | @backingInt(cap.file) | @backingInt(cap.interp));
        it.hosts.event = .{ .now = Tick.now, .sleep = Tick.sleep };
        try @import("fsroot.zig").setHost(&it);
        _ = try tk.eval(&it, try tk.own(it.alloc(), "set d [file join [pwd] .zig-cache ztcl-handlerlimit-test]; file mkdir $d; set f [open $d/f w+]; puts $f x; flush $f; seek $f 0"));
        defer tk.removeOwn("ztcl-handlerlimit-test");
        // The handlers of B use the units of A, which runs the loop.
        try std.testing.expectEqualStrings("0 done 0 1", try tk.eval(&it,
            \\set stops 0
            \\interp create A
            \\interp create {A B}
            \\interp transfer {} $f {A B}
            \\proc stop {} {
            \\    interp delete {A B}
            \\    interp limit A commands -value {} -command {}
            \\    interp eval A {after 0 {set r done}}
            \\    incr ::stops
            \\}
            \\interp eval {A B} [list fileevent $f readable { }]
            \\interp limit A commands -value [expr {[interp eval A {info cmdcount}] + 200}] -command stop
            \\list [catch {interp eval A {vwait r; set r}} m] $m [interp exists {A B}] $stops
        ));
    }
}

/// An interpreter with a child `k` that `die` in `k` deletes.
fn dyingChild(it: *Interp) !void {
    const C = interp.Capability;
    try it.allow(@backingInt(C.event) | @backingInt(C.interp));
    @import("testkit.zig").clock = 0;
    @import("testkit.zig").fakeEvents(it);
    _ = try it.eval("proc child {} {interp create k; interp alias k die {} interp delete k}; proc wait {} {after 50 {set ::done 1}; list [catch {vwait ::done} m] $m [interp exists k]}");
}

test "event: an event script that deletes its interpreter leaves the vwait of the parent" {
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try dyingChild(&it);
    const tk = @import("testkit.zig");
    try std.testing.expectEqualStrings("0 {} 0", try tk.eval(&it, "child; k eval {after 1 {die; set x 1}}; wait"));
    try std.testing.expectEqualStrings("0 {} 0", try tk.eval(&it, "child; k eval {after 1 {interp create d; d alias die die; d eval die; set x 1}}; wait"));
    if (@import("coro.zig").supported)
        try std.testing.expectEqualStrings("0 {} 0", try tk.eval(&it, "child; k eval {after 1 {coroutine c apply {{} {die; set x 1}}}}; wait"));
}
