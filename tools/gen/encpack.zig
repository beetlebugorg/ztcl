//! Packs the `.enc` files of a folder into the encoding tables of the
//! build (`src/encdata.zig`): each file NAME.enc of DIR is the table of
//! the encoding NAME.
//!
//!   zig build encpack -- DIR VERSION OUT
//!
//! For the tables of the build, DIR is `library/encoding` of the Tcl
//! source at a `core-` tag, VERSION is that tag, and OUT is
//! `src/encdata/encodings.bin`. The same folder gives the same bytes.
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
        std.debug.print("usage: encpack DIR VERSION OUT\n", .{});
        std.process.exit(2);
    }
    const cwd = std.Io.Dir.cwd();
    var dir = try cwd.openDir(io, args[1], .{ .iterate = true });
    defer dir.close(io);
    var entries: std.ArrayList(tzdata.Entry) = .empty;
    var it = dir.iterate();
    while (try it.next(io)) |e| {
        if (e.kind != .file or !std.mem.endsWith(u8, e.name, ".enc") or e.name.len == 4) continue;
        const bytes = try dir.readFileAlloc(io, e.name, a, .limited(1 << 20));
        try entries.append(a, .{ .name = try a.dupe(u8, e.name[0 .. e.name.len - 4]), .data = bytes });
    }
    const out = try tzdata.pack(a, args[2], entries.items);
    try cwd.writeFile(io, .{ .sub_path = args[3], .data = out });
    std.debug.print("encpack: {d} tables, {d} bytes\n", .{ entries.items.len, out.len });
}
