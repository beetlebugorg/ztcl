//! Packs a folder of TZif files of `zic` into the zone data of the build
//! (`src/tzdata.zig`): each file under DIR is a zone, and its path with
//! `/` is its name.
//!
//!   zig build tzpack -- DIR VERSION OUT
//!
//! `tools/fetch/tzdata-update.tcl` runs it. The same folder gives the same
//! bytes.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tzdata = @import("ztcl").tzdata;

pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(a);
    if (args.len != 4) {
        std.debug.print("usage: tzpack DIR VERSION OUT\n", .{});
        std.process.exit(2);
    }
    const cwd = std.Io.Dir.cwd();
    var dir = try cwd.openDir(io, args[1], .{ .iterate = true });
    defer dir.close(io);
    var entries: std.ArrayList(tzdata.Entry) = .empty;
    var walk = try dir.walk(a);
    defer walk.deinit();
    while (try walk.next(io)) |e| {
        if (e.kind != .file) continue;
        const bytes = try dir.readFileAlloc(io, e.path, a, .limited(1 << 20));
        // zic writes only TZif files, and each one is a zone.
        if (!std.mem.startsWith(u8, bytes, "TZif")) continue;
        const name = try a.dupe(u8, e.path);
        std.mem.replaceScalar(u8, name, '\\', '/');
        try entries.append(a, .{ .name = name, .data = bytes });
    }
    const out = try tzdata.pack(a, args[2], entries.items);
    try cwd.writeFile(io, .{ .sub_path = args[3], .data = out });
    std.debug.print("tzpack: {d} names, {d} bytes\n", .{ entries.items.len, out.len });
}
