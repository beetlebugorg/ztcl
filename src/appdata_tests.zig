//! Tests of `ztcl::appdata` (`appdata.zig`): the command needs the
//! capability `file`, gives `/.local/share/NAME` in a root folder and
//! the folder of the system in host mode, and takes one path element.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("ztcl.zig");
const appdata = @import("appdata.zig");
const cap = tcl.interp.Capability;

const ev = @import("testkit.zig").eval;

test "ztcl::appdata is absent without file" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(cap.channels) | @backingInt(cap.env) | @backingInt(cap.event));
    try std.testing.expect(it.findCommand("ztcl::appdata") == null);
}

test "ztcl::appdata gives /.local/share/NAME in a root folder and makes no folder" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try tcl.fsroot.setRoot(&it, ".");
    try it.allow(@backingInt(cap.file));
    try std.testing.expectEqualStrings("/.local/share/cardbox", try ev(&it, "ztcl::appdata cardbox"));
    try std.testing.expectEqualStrings("0", try ev(&it, "file exists /.local/share/cardbox"));
}

test "ztcl::appdata in host mode on Linux uses XDG_DATA_HOME, else HOME, with no env" {
    if (@import("builtin").os.tag != .linux) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try tcl.fsroot.setHost(&it);
    try it.allow(@backingInt(cap.file));
    const saved = appdata.test_env;
    defer appdata.test_env = saved;
    appdata.test_env = &.{ "XDG_DATA_HOME=/xdg", "HOME=/home/u" };
    try std.testing.expectEqualStrings("/xdg/cardbox", try ev(&it, "ztcl::appdata cardbox"));
    try std.testing.expectEqualStrings("0", try ev(&it, "info exists ::env"));
    appdata.test_env = &.{"HOME=/home/u"};
    try std.testing.expectEqualStrings("/home/u/.local/share/cardbox", try ev(&it, "ztcl::appdata cardbox"));
}

test "ztcl::appdata rejects a NAME that is not one path element" {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try tcl.fsroot.setRoot(&it, ".");
    try it.allow(@backingInt(cap.file));
    for ([_][]const u8{ "", ".", "..", "a/b", "a\\b" }) |name| {
        try it.setVar("name", .{ .str = name });
        try std.testing.expectEqualStrings("1 {TCL VALUE PATH NAME}", try ev(&it, "catch {ztcl::appdata $name} m o; list [string match {bad name*} $m] [dict get $o -errorcode]"));
    }
}
