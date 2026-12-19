//! The package `http` built into the program, for a board with no files
//! (TclOS, ztcl#2530). On a host the package comes from `lib/http.tcl` on
//! the disk; a board has no disk for the library, so this module embeds
//! the same script. `http::geturl` opens an https URL with
//! `ztcl::tls socket`, as on a host.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const mods = @import("modules.zig");
const interp = @import("interp/interp.zig");

pub const modules: []const mods.Module = &.{.{
    .name = "http",
    .version = "2.10.2",
    .needs = @backingInt(interp.Capability.socket) | @backingInt(interp.Capability.channels),
    .script = @embedFile("lib/http.tcl"),
}};
