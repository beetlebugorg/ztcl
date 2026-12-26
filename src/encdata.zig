//! The encoding tables of Tcl in the build: the `.enc` files of
//! `library/encoding` of Tcl 9.1.0 (tag `core-9-1-0`), packed in
//! `encdata/encodings.bin` by `tools/gen/encpack.zig` in the format of
//! `tzdata.zig` (a name and its bytes, one deflate stream). The name of
//! an encoding is the name of its file with no `.enc`.
//!
//! `enc.zig` reads a table here when no folder of `encoding dirs` has its
//! file, so a script can still give its own table, and tclsh, which has
//! these files in its zipfs, gives the same encodings. `-Denc-tables=false`
//! leaves the tables out of the build, and then each table encoding
//! needs its file.
//!
//! The tables are files of Tcl under the Tcl/Tk license
//! (`licenses/tcl-license.txt`).
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const options = @import("build_options");
const tzdata = @import("tzdata.zig");

/// A build that does not say leaves the tables out of WebAssembly, as
/// build.zig does.
pub const on = (if (@hasDecl(options, "enc_tables")) options.enc_tables else !@import("builtin").cpu.arch.isWasm()) and @import("features.zig").on("encodings");
pub const data: []const u8 = if (on) @embedFile("encdata/encodings.bin") else "";

/// The names of the tables of the build, in byte order, in a list in
/// memory of `a`.
pub fn names(a: std.mem.Allocator) std.mem.Allocator.Error![]const []const u8 {
    if (comptime !on) return &.{};
    return tzdata.names(a, data);
}

/// The text of the `.enc` file of `name` in memory of `a`, or null when
/// the build has no table of that name.
pub fn file(a: std.mem.Allocator, name: []const u8) std.mem.Allocator.Error!?[]u8 {
    if (comptime !on) return null;
    return tzdata.lookup(a, data, name);
}

test "encdata: the tables of the build" {
    if (comptime !on) return error.SkipZigTest;
    const a = std.testing.allocator;
    const ns = try names(a);
    defer a.free(ns);
    try std.testing.expect(ns.len >= 80);
    const sj = (try file(a, "shiftjis")).?;
    defer a.free(sj);
    try std.testing.expect(std.mem.startsWith(u8, sj, "# Encoding file: shiftjis"));
    try std.testing.expect((try file(a, "no-such-table")) == null);
}
