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

/// An interpreter with a child `k` that `die` in `k` deletes.
fn dyingChild(it: *Interp) !void {
    const C = interp.Capability;
    try it.allow(@backingInt(C.event) | @backingInt(C.interp) | @backingInt(C.channels));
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

test "event: a background fcopy whose callback or channel handler deletes its interpreter" {
    if (comptime !interp.chan_supported) return;
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try dyingChild(&it);
    const tk = @import("testkit.zig");
    try std.testing.expectEqualStrings("0 {} 0", try tk.eval(&it,
        \\child
        \\k eval {
        \\    lassign [chan pipe] r w; puts $w hello; close $w
        \\    lassign [chan pipe] r2 w2
        \\    fcopy $r $w2 -command {die ;#}
        \\}
        \\wait
    ));
    for ([_][]const u8{ "read", "write" }) |m| {
        _ = try it.eval("child");
        _ = try it.eval(try std.fmt.allocPrint(it.alloc(), "k eval {{set m {s}}}", .{m}));
        try std.testing.expectEqualStrings("0 {} 0", try tk.eval(&it,
            \\k eval {
            \\    proc h {cmd ch args} {
            \\        if {$cmd eq $::m} {die}
            \\        switch $cmd {
            \\            initialize {return {initialize finalize watch read write}}
            \\            read {return abc}
            \\            write {return [string length [lindex $args 0]]}
            \\        }
            \\    }
            \\    fcopy [chan create read h] [chan create write h] -size 10 -command list
            \\}
            \\wait
        ));
    }
}

test "event: a transform that deletes its interpreter in a write of the event loop" {
    if (comptime !interp.chan_supported) return;
    if (@import("builtin").os.tag == .windows) return;
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try dyingChild(&it);
    try std.testing.expectEqualStrings("0 {} 0", try @import("testkit.zig").eval(&it,
        \\child
        \\k eval {
        \\    proc h {cmd ch args} {
        \\        if {$cmd eq "write"} {die}
        \\        switch $cmd {
        \\            initialize {return {initialize finalize write}}
        \\            write {return [lindex $args 0]}
        \\        }
        \\    }
        \\    lassign [chan pipe] r w
        \\    chan push $w h
        \\    fconfigure $w -blocking 0
        \\    fileevent $w writable {fileevent $w writable {}}
        \\    puts $w hello
        \\}
        \\wait
    ));
}
