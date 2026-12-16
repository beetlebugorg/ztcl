//! Tests of the case of the names of the disk on macOS, whose file
//! systems ignore case: `file normalize` gives each name with the case
//! of the disk, and glob matches the names with no regard to case, as
//! tclsh does (filesystem-11.x and 12.1 of Tcl 9.1, ztcl#2383).
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const tcl = @import("ztcl.zig");
const cap = tcl.interp.Capability;

const ev = @import("testkit.zig").eval;

test "file normalize and glob take the case of the disk on macOS" {
    if (comptime !builtin.os.tag.isDarwin()) return error.SkipZigTest;
    var h: tcl.Interp = undefined;
    try h.init(std.testing.allocator);
    defer h.deinit();
    try tcl.fsroot.setHost(&h);
    try h.allow(@backingInt(cap.channels) | @backingInt(cap.file));
    const pid = tcl.sys.os.getpid();
    var buf: [256]u8 = undefined;
    const setup = try std.fmt.bufPrint(&buf, "set d [file normalize .zig-cache/diskcase-{d}]; file delete -force $d; file mkdir $d/MixedCase.Dir; close [open $d/MixedCase.File w]; file link -symbolic $d/Link $d/MixedCase.File; set d", .{pid});
    _ = try ev(&h, setup);
    defer _ = ev(&h, "file delete -force $d") catch {};
    try std.testing.expectEqualStrings("MixedCase.File MixedCase.File MixedCase.Dir/x nosuch/A Link", try ev(&h, "lmap p {mixedcase.file MIXEDCASE.FILE mixedcase.dir/x nosuch/A LINK} {string range [file normalize $d/$p] [string length $d/] end}"));
    try std.testing.expectEqualStrings("MixedCase.File", try ev(&h, "file tail [glob $d/mixedcase.f*]"));
}
