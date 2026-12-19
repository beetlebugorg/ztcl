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
