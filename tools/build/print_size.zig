//! Prints the size of each file of a build, for the log.
//!
//! The arguments are pairs of a name and a path. `zig build
//! edge-runtimes` runs the tool on its runtimes (ztcl#1387). Each line of
//! the output is `NAME: N bytes`.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var buf: [256]u8 = undefined;
    var out: std.Io.File.Writer = .initStreaming(.stdout(), init.io, &buf);
    var i: usize = 1;
    while (i + 1 < args.len) : (i += 2) {
        const file = try std.Io.Dir.cwd().openFile(init.io, args[i + 1], .{});
        defer file.close(init.io);
        try out.interface.print("{s}: {d} bytes\n", .{ args[i], try file.length(init.io) });
    }
    try out.interface.flush();
}
