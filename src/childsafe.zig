// Copyright (c) 2026 Jeremy Collins
// SPDX-License-Identifier: BSD-2-Clause

//! What a safe child interpreter (`interp create -safe`) shows and hides:
//! the names of the commands, and of the subcommands of `file`. `giveCaps`
//! of `child.zig` applies them.

const std = @import("std");
const interp = @import("interp/interp.zig");

/// The visible commands of a safe interpreter of Tcl 8.6 that a
/// capability of ztcl gives (`interp create -safe; info commands`).
pub const tcl_visible = std.StaticStringMap(void).initComptime(.{
    .{"chan"},                    .{"close"},                 .{"eof"},              .{"fblocked"},          .{"fcopy"},                   .{"flush"},            .{"gets"},                          .{"read"},           .{"seek"},           .{"tell"},
    .{"clock"},                   .{"time"},                  .{"pid"},              .{"interp"},            .{"after"},                   .{"timer"},            .{"update"},                        .{"vwait"},          .{"fileevent"},      .{"package"},
    // The package msgcat, which a safe interpreter of Tcl can load. Its
    // script is Tcl only, and runs with the commands of the child (ztcl#2634).
    .{"msgcat::mc"},              .{"msgcat::mcexists"},      .{"msgcat::mcflmset"}, .{"msgcat::mcflset"},   .{"msgcat::mcload"},          .{"msgcat::mclocale"}, .{"msgcat::mcloadedlocales"},       .{"msgcat::mcmax"},  .{"msgcat::mcmset"}, .{"msgcat::mcpackageconfig"},
    .{"msgcat::mcpackagelocale"}, .{"msgcat::mcpreferences"}, .{"msgcat::mcset"},    .{"msgcat::mcunknown"}, .{"msgcat::mcforgetpackage"}, .{"msgcat::mcn"},      .{"msgcat::mcpackagenamespaceget"}, .{"msgcat::mcutil"},
});

/// The hidden commands of a safe interpreter of Tcl 8.6
/// (`interp create -safe; interp hidden`), less `tcl:encoding:dirs` and
/// `tcl:file:*`, which `giveCaps` makes.
pub const tcl_hidden = std.StaticStringMap(void).initComptime(.{
    .{"cd"}, .{"encoding"}, .{"exec"}, .{"exit"}, .{"fconfigure"}, .{"file"}, .{"glob"}, .{"load"}, .{"open"}, .{"pwd"}, .{"socket"}, .{"source"}, .{"unload"},
});

/// The subcommands of `file` that Tcl hides in a safe interpreter, as
/// `tcl:file:NAME`. The others (`channels`, `join`, `pathtype`,
/// `separator`, `split`, `system`) read no file.
pub const file_hidden = [_][]const u8{
    "atime",    "attributes", "copy",  "delete", "dirname",    "executable", "exists",  "extension", "isdirectory", "isfile",
    "link",     "lstat",      "mkdir", "mtime",  "nativename", "normalize",  "owned",   "readable",  "readlink",    "rename",
    "rootname", "size",       "stat",  "tail",   "tempfile",   "type",       "volumes", "writable",
};

/// The subcommands of `file` that a safe interpreter of Tcl 9 also hides.
pub const file_hidden9 = [_][]const u8{ "home", "tempdir", "tildeexpand" };

pub fn fileHidden(it: *const interp.Interp, sub: []const u8) bool {
    for (file_hidden) |n| if (std.mem.eql(u8, n, sub)) return true;
    if (it.tcl9()) for (file_hidden9) |n| if (std.mem.eql(u8, n, sub)) return true;
    return false;
}
