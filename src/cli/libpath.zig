//! The library folder of `--library` in `auto_path`, as init.tcl of Tcl
//! adds it.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("../ztcl.zig");

/// Adds the library folder of `--library` and its parent to `auto_path`,
/// after the names that are there and once each, as init.tcl of Tcl does.
pub fn addLibraryPath(it: *tcl.Interp, lib: []const u8) !void {
    const a = it.alloc();
    var items: std.ArrayList(tcl.Value) = .empty;
    if (it.getVarPlain("::auto_path")) |v| {
        try items.appendSlice(a, try it.list(v));
    } else |_| {}
    const parent = std.fs.path.dirname(lib);
    for ([_]?[]const u8{ lib, parent }) |want| {
        const w = want orelse continue;
        for (items.items) |x| {
            if (std.mem.eql(u8, try it.str(x), w)) break;
        } else try items.append(a, .{ .str = w });
    }
    try it.setVar("::auto_path", try tcl.value.newList(a, items.items));
}

test addLibraryPath {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setVar("::auto_path", .{ .str = "/old /lib/tcl" });
    try addLibraryPath(&it, "/lib/tcl/tcl9.1");
    try addLibraryPath(&it, "/lib/tcl/tcl9.1");
    try std.testing.expectEqualStrings("/old /lib/tcl /lib/tcl/tcl9.1", try it.str(try it.getVarPlain("::auto_path")));
}
