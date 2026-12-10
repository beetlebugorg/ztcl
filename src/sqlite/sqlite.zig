//! SQLite in ztcl, in a build with `-Dmod-sqlite=true`: the amalgamation
//! of SQLite (build.zig.zon, a pinned version with its hash), compiled
//! from source with `SQLITE_OS_OTHER`, and the Zig code that it needs:
//!
//! - `libc.zig`: the C functions of the object, so ztcl links no C
//!   library for SQLite;
//! - `vfs.zig`: the files of SQLite, below the root folder of the
//!   interpreter, with the capability `file`;
//! - `alloc.zig`: the memory of SQLite, in the memory limit of the
//!   interpreter.
//!
//! A caller of SQLite sets its interpreter with `alloc.enter` for each
//! call, and `init` sets the allocator and the VFS once. The module
//! `ztcl::sqlite` (ztcl#1218) comes on top of this file.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
pub const c = @import("c.zig");
pub const alloc = @import("alloc.zig");
pub const vfs = @import("vfs.zig");

comptime {
    _ = @import("libc.zig");
}

var ready = false;

/// Gives SQLite the allocator of ztcl and starts it. The VFS of ztcl is
/// its default VFS. Gives false when SQLite does not start.
pub fn init() bool {
    if (ready) return true;
    if (c.sqlite3_config(c.CONFIG_MALLOC, &alloc.methods) != c.OK) return false;
    if (c.sqlite3_initialize() != c.OK) return false;
    ready = true;
    return true;
}

test {
    _ = @import("libc.zig");
    _ = @import("tests.zig");
}
