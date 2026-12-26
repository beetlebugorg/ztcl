//! The library packages of Tcl that ztcl has as embedded Tcl scripts,
//! such as `http`.
//!
//! Each entry is a name, a version, and the text of a script that
//! defines the commands and provides the package. `package require`
//! looks in this table when no `package ifneeded` script of the name
//! fits: it adds an `ifneeded` script for each version of the table
//! that has none yet, and then picks a version as it does for any
//! `ifneeded` script. So `package versions` and `package ifneeded`
//! show the versions after the first `require`, and a script of the
//! user for the same version stays in place. The table needs the full
//! `package` command (capability `package`). The scripts are text in
//! the binary, and no file is read.
//!
//! A stripped build has only the packages whose features are in it, so
//! `package require http` in a build with no `socket` gives the error of
//! a package that does not exist (ztcl#1390).
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const features = @import("features.zig");

pub const Lib = struct {
    name: []const u8,
    version: []const u8,
    script: []const u8,
    /// Which mode of ztcl offers the version: Tcl 9.1 (the default), Tcl 8.6, or both.
    mode: enum { any, tcl8, tcl9 } = .any,
    /// The features that must be in the build, or the package is not in it.
    features: []const []const u8 = &.{},
};

/// The packages of the build.
pub const table = blk: {
    var kept: []const Lib = &.{};
    for (all) |lib| {
        for (lib.features) |f| {
            if (!features.on(f)) break;
        } else kept = kept ++ .{lib};
    }
    break :blk kept[0..kept.len].*;
};

const all = [_]Lib{
    .{ .name = "http", .version = "2.10.2", .script = @embedFile("lib/http.tcl"), .mode = .tcl9, .features = &.{ "http", "socket" } },
    .{ .name = "http", .version = "2.9.8", .script = @embedFile("lib/http8.tcl"), .mode = .tcl8, .features = &.{ "http", "socket" } },
    .{ .name = "http", .version = "1.0", .script = @embedFile("lib/http1.tcl"), .features = &.{ "http", "socket" } },
    .{ .name = "tcl::idna", .version = "1.0.1", .script = @embedFile("lib/idna.tcl"), .mode = .tcl9, .features = &.{"cookiejar"} },
    .{ .name = "cookiejar", .version = "0.2.0", .script = @embedFile("lib/cookiejar.tcl"), .mode = .tcl9, .features = &.{"cookiejar"} },
    .{ .name = "opt", .version = "0.4.9", .script = @embedFile("lib/opt.tcl"), .mode = .tcl8, .features = &.{"opt"} },
    .{ .name = "opt", .version = "0.4.10", .script = @embedFile("lib/opt.tcl"), .mode = .tcl9, .features = &.{"opt"} },
    .{ .name = "safe", .version = "0.10", .script = @embedFile("lib/safe.tcl"), .features = &.{ "safe", "interp" } },
    .{ .name = "platform", .version = "1.0.19", .script = @embedFile("lib/platform.tcl") },
    .{ .name = "tls", .version = "1.7.22", .script = @embedFile("lib/tls.tcl"), .features = &.{"tls"} },
    // `load {} Dde` of `dde.zig`, on Windows with the capability `dde`.
    .{ .name = "dde", .version = "1.4.4", .script = @embedFile("lib/dde.tcl"), .mode = .tcl8 },
    .{ .name = "dde", .version = "1.5.0", .script = @embedFile("lib/dde.tcl"), .mode = .tcl9 },
    .{ .name = "registry", .version = "1.3.5", .script = @embedFile("lib/registry.tcl"), .mode = .tcl8 },
    .{ .name = "registry", .version = "1.4", .script = @embedFile("lib/registry.tcl"), .mode = .tcl9 },
    .{ .name = "tcl::registry", .version = "9.1.0", .script = @embedFile("lib/tclregistry.tcl"), .mode = .tcl9 },
    .{ .name = "ztcl::websocket", .version = "1.0", .script = @embedFile("lib/websocket.tcl"), .features = &.{ "websocket", "socket" } },
    .{ .name = "ztcl::cdp", .version = "1.0", .script = @embedFile("lib/cdp.tcl"), .features = &.{ "cdp", "socket" } },
    .{ .name = "ztcl::browser", .version = "1.0", .script = @embedFile("lib/browser.tcl"), .features = &.{ "browser", "socket" } },
};
