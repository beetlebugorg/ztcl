//! The suite runner: the `ztcl` program with the test commands of
//! src/cli/testcmds.zig on at all times, for a run of the suite on
//! another system, such as Android (docs/android.md).
//!
//! Only `zig build suite-runner` builds this file. `./dev suite run`
//! uses `ztcl --test-commands` of the Debug build in its place.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("ztcl");
const runner = @import("runner");

pub const std_options: std.Options = .{ .page_size_max = tcl.sys.page_size_max };
const Interp = tcl.Interp;

pub fn main(init: std.process.Init) !void {
    return runner.runWith(init, setup);
}

fn setup(it: *Interp) anyerror!void {
    try runner.testcmds.register(it);
}
