//! Tests of a command value: a command with a native target and no name
//! in a namespace (`interp.callTarget`), as the target of a variable
//! trace (`trace.addTarget`). The trace calls the target with the words
//! of the operation, and no script runs.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("ztcl.zig");
const testing = std.testing;
const interp = tcl.interp;
const trace = tcl.trace;

var seen: [256]u8 = undefined;
var seen_len: usize = 0;

/// Keeps the words of each call, and fails for a write of "bad".
fn record(it: *tcl.Interp, argv: []const tcl.Value, call: ?*interp.Cmd) interp.Error!tcl.Value {
    // The target finds itself through its call site, with no name.
    if (call == null or call.?.resolved == null) return it.fail("no call site", .{});
    for (argv[1..]) |w| {
        const s = try it.str(w);
        @memcpy(seen[seen_len..][0..s.len], s);
        seen_len += s.len;
        seen[seen_len] = ' ';
        seen_len += 1;
    }
    const v = try it.getVar("x");
    if (std.mem.eql(u8, try it.str(v), "bad")) return it.fail("no bad", .{});
    return tcl.Value.empty;
}

fn isRecord(_: u32, c: *interp.Command) bool {
    return c.impl.native == &record;
}

test "a command value is the target of a variable trace" {
    var it: tcl.Interp = undefined;
    try it.init(testing.allocator);
    defer it.deinit();
    seen_len = 0;
    const c = try it.alloc().create(interp.Command);
    c.* = .{ .name = "", .impl = .{ .native = record } };
    _ = try it.eval("set x 1");
    try trace.addTarget(&it, "x", trace.op_write, c);
    _ = try it.eval("set x 2");
    try testing.expectEqualStrings("x  write ", seen[0..seen_len]);
    // trace info does not list it, and no command has its name.
    try testing.expectEqualStrings("", try it.str(try it.eval("trace info variable x")));
    // The message of the target is the error of the write.
    try testing.expectEqualStrings("can't set \"x\": no bad", try it.str(try it.eval("catch {set x bad} m; set m")));
    try testing.expectEqual(c, (try trace.removeTarget(&it, "x", trace.op_write, @as(u32, 0), isRecord)).?);
    seen_len = 0;
    _ = try it.eval("set x 3");
    try testing.expectEqual(@as(usize, 0), seen_len);
}

var calls: u32 = 0;

fn count(_: *tcl.Interp, _: []const tcl.Value, _: ?*interp.Cmd) interp.Error!tcl.Value {
    calls += 1;
    return tcl.Value.empty;
}

fn isCount(_: u32, c: *interp.Command) bool {
    return c.impl.native == &count;
}

test "a command value is the target of a command trace and an execution hook" {
    var it: tcl.Interp = undefined;
    try it.init(testing.allocator);
    defer it.deinit();
    const c = try it.alloc().create(interp.Command);
    c.* = .{ .name = "", .impl = .{ .native = count } };
    _ = try it.eval("proc p {} {return 1}");
    calls = 0;
    try trace.addCommandTarget(&it, "p", 1, c);
    try testing.expectEqualStrings("", try it.str(try it.eval("trace info command p")));
    _ = try it.eval("rename p q");
    try testing.expectEqual(@as(u32, 1), calls);
    try trace.removeCommandTarget(&it, "q", 1, @as(u32, 0), isCount);
    _ = try it.eval("rename q p");
    try testing.expectEqual(@as(u32, 1), calls);
    calls = 0;
    try trace.addExecTarget(&it, c, 100, true);
    _ = try it.eval("p; p");
    try testing.expect(calls >= 2);
    try testing.expect(trace.removeExecTarget(&it, @as(u32, 0), isCount));
    calls = 0;
    _ = try it.eval("p");
    try testing.expectEqual(@as(u32, 0), calls);
}
