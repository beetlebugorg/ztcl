//! A test of the memory that a child interpreter pays for (heapowner.zig,
//! ztcl#2659). In a precise build the collector reads some blocks word by
//! word, and a number can equal an address inside a large string. The test
//! puts such words into a root and compares what the child pays for.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("ztcl.zig");

test "a child pays for no string that only a number names, and the string stays (#2659)" {
    // In a precise build a word inside a large string counts only when the
    // word after it is a length that fits there.
    const gc = @import("gc.zig");
    if (!gc.precise) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.interp));
    _ = try it.eval("interp create c; interp limit c memory -value 64000000; c eval {set s [string repeat x 7000000]}");
    const c = try @import("child.zig").resolve(&it, .{ .str = "c" });
    const at = @intFromPtr((try c.eval("set s")).str.ptr);
    _ = try it.eval("c eval {unset s; set b 2}");
    const isFree = @import("heap.zig").isFree;
    var words = [2]usize{ at + 100, 0 };
    try it.gc.roots.append(it.heap.backing, std.mem.asBytes(&words));
    // The word and the length after it: a text, a number, a length past the
    // end, a number again, and the address of the first byte.
    const cases = [_]struct { usize, usize, bool }{
        .{ at + 100, 5, true },          .{ at + 100, 0, false }, .{ at + 100, 6_999_900, true },
        .{ at + 100, 7_000_000, false }, .{ at, 0, true },
    };
    for (cases) |k| {
        words = .{ k[0], k[1] };
        it.collect();
        try std.testing.expect(!isFree(it.heap, at));
        try std.testing.expectEqual(k[2], c.mem_own.?.held() > 7_000_000);
    }
    words = .{ 0, 0 };
    it.collect();
    try std.testing.expect(isFree(it.heap, at));
}
