//! The module `ztcl::code`: tools to read, search, edit, and test a
//! source tree, with short output for a coding agent. The module is Tcl
//! code (`codetools.tcl`) on `file`, channels, and `exec`: a search reads
//! each file once and splits it into lines only when the file has a
//! match, an outline is one pass over the lines with a stack of the open
//! definitions, and an edit checks each old text against the file before
//! the one write. `ztcl code` (`src/cli/codecmd.zig`) runs a script with
//! the commands. `docs/modules/code.md` has the commands.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const mods = @import("modules.zig");
const interp = @import("interp/interp.zig");

pub const modules: []const mods.Module = &.{ .{
    .name = "ztcl::code",
    .version = "0.1",
    .needs = @backingInt(interp.Capability.file) | @backingInt(interp.Capability.channels),
    .script = @embedFile("codetools.tcl"),
}, .{
    .name = "ztcl::code::claude",
    .version = "0.1",
    .needs = @backingInt(interp.Capability.file) | @backingInt(interp.Capability.channels) |
        @backingInt(interp.Capability.exec) | @backingInt(interp.Capability.thread),
    .script = @embedFile("codeclaude.tcl"),
} };
