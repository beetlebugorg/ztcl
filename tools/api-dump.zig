//! api-dump: writes the table of the exports of the C API of ztcl
//! (`src/capi.zig`) to the file of its argument. Each line has the
//! surface, the name of the export, its C signature, and the core
//! function that the adapter `cApi` calls, separated by tabs. The table
//! also has the exports of `ztcl::speech` (`src/speech/capi.zig`), the
//! slots of `tclSlot`, and the commands of `tclCommand`. A person
//! can read and search the wrappers of comptime in this table.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const capi = @import("capi");

pub fn main(init: std.process.Init) !void {
    var arena_state = std.heap.ArenaAllocator.init(init.gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const args = try init.minimal.args.toSlice(a);
    if (args.len != 2) return error.Usage;
    var out: std.Io.Writer.Allocating = .init(a);
    try capi.dump(&out.writer);
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = args[1], .data = out.written() });
}
