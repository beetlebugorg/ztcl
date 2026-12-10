//! Tests of the commands of `ztcl::speech` that need no model files: the
//! families, the capability `file` of `load`, and the errors of a bad
//! model folder.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const tcl = @import("../ztcl.zig");

const on = @import("build_options").mod_speech and @import("build_options").mod_tensor;

fn run(it: *tcl.Interp, script: []const u8) ![]const u8 {
    if (it.eval(script)) |v| return it.str(v) else |e| {
        if (e != error.TclError) return e;
        return std.fmt.allocPrint(it.alloc(), "!{s}", .{try it.str(it.result)});
    }
}

test "speech: families, and load needs the capability file" {
    if (!on) return error.SkipZigTest;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval("package require ztcl::speech");
    try std.testing.expectEqualStrings("cohere_asr_v2 whisper", try run(&it, "ztcl::speech families"));
    try std.testing.expectEqualStrings("!ztcl::speech load: a file needs the capability \"file\"", try run(&it, "ztcl::speech load /x"));
    try std.testing.expectEqualStrings("!wrong # args: should be \"ztcl::speech load path ?-weights file|int8?\"", try run(&it, "ztcl::speech load"));
}
