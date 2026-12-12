//! Tests of the event loop of `event.zig` that need an interpreter. The
//! tests in `event.zig` itself use no interpreter, because the stub
//! library of C packages (`cext_stubs.zig`) compiles them too.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("interp.zig");
const Interp = interp.Interp;

test "event: vwait of a host that runs the events names the variable" {
    const tk = @import("testkit.zig");
    for ([_]bool{ false, true }) |nine| {
        var it: Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        if (nine) it.tcl = .v9_1;
        try it.allow(@backingInt(interp.Capability.event));
        it.event_host = .{ .now = tk.now, .sleep = null };
        try std.testing.expectEqualStrings("can't wait for variable \"y\": the host runs the events", try tk.eval(&it, "catch {vwait y} m; set m"));
    }
}
