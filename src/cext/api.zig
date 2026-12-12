//! The Tcl C API level of libztcl: 8.6, 9.0, or 9.1 (ztcl#1359,
//! `-Dtcl-api`). The default is 8.6. The level gives the file name of
//! the library (build.zig), the C ABI of its slots (`abi.zig`), and the
//! release of an interp of `Tcl_CreateInterp`.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const opts = @import("build_options");
const TclVersion = @import("../caps.zig").TclVersion;

pub const Level = enum { v8_6, v9_0, v9_1 };

/// The level of this build. A module with no `tcl_api` option, such as
/// the C packages in WebAssembly, has 8.6.
pub const level: Level = if (@hasDecl(opts, "tcl_api"))
    parse(opts.tcl_api) orelse @compileError("-Dtcl-api must be 8.6, 9.0, or 9.1")
else
    .v8_6;

/// The level of the text of `-Dtcl-api`: "8.6", "9.0", or "9.1".
/// The stubs table of a C package in WebAssembly (`wasm_stubs.zig`),
/// which has no interp of ztcl.
pub const stubs_module = @hasDecl(opts, "cext_stubs") and opts.cext_stubs;

pub fn parse(text: []const u8) ?Level {
    const r = TclVersion.parse(text) orelse return null;
    return switch (r) {
        .v8_6 => .v8_6,
        .v9_0 => .v9_0,
        .v9_1 => .v9_1,
    };
}

/// The major version of the level: 8 or 9.
/// The patch level of Tcl that the level gives as the version of the
/// package `Tcl` and of `tcl::tommath` to C code.
pub const patch_level = switch (level) {
    .v8_6 => "8.6.16",
    .v9_0 => "9.0.4",
    .v9_1 => "9.1.0",
};

pub fn major() u8 {
    return if (level == .v8_6) 8 else 9;
}

/// The release that an interp of `Tcl_CreateInterp` follows.
pub const release: TclVersion = switch (level) {
    .v8_6 => .v8_6,
    .v9_0 => .v9_0,
    .v9_1 => .v9_1,
};

test "cext: api parses the three levels" {
    try std.testing.expectEqual(Level.v8_6, parse("8.6").?);
    try std.testing.expectEqual(Level.v9_0, parse("9.0").?);
    try std.testing.expectEqual(Level.v9_1, parse("9.1").?);
    try std.testing.expect(parse("8.7") == null);
}
