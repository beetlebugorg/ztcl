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
//! A package that needs a feature of `features_table.zig`, such as `http`
//! with `socket`, is in the `packages` of that feature. A build that
//! leaves out the feature (`-Ddrop`) has no entry and no text of the
//! package, so `package require` finds no such package.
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
};

const all = [_]Lib{
    .{ .name = "http", .version = "2.10.2", .script = @embedFile("lib/http.tcl"), .mode = .tcl9 },
    .{ .name = "http", .version = "2.9.8", .script = @embedFile("lib/http8.tcl"), .mode = .tcl8 },
    .{ .name = "http", .version = "1.0", .script = @embedFile("lib/http1.tcl") },
    .{ .name = "tcl::idna", .version = "1.0.1", .script = @embedFile("lib/idna.tcl"), .mode = .tcl9 },
    .{ .name = "cookiejar", .version = "0.2.0", .script = @embedFile("lib/cookiejar.tcl"), .mode = .tcl9 },
    .{ .name = "opt", .version = "0.4.9", .script = @embedFile("lib/opt.tcl"), .mode = .tcl8 },
    .{ .name = "opt", .version = "0.4.10", .script = @embedFile("lib/opt.tcl"), .mode = .tcl9 },
    .{ .name = "safe", .version = "0.10", .script = @embedFile("lib/safe.tcl") },
    .{ .name = "platform", .version = "1.0.19", .script = @embedFile("lib/platform.tcl") },
    .{ .name = "tls", .version = "1.7.22", .script = @embedFile("lib/tls.tcl") },
    // `load {} Dde` of `dde.zig`, on Windows with the capability `dde`.
    .{ .name = "dde", .version = "1.4.4", .script = @embedFile("lib/dde.tcl"), .mode = .tcl8 },
    .{ .name = "dde", .version = "1.5.0", .script = @embedFile("lib/dde.tcl"), .mode = .tcl9 },
    .{ .name = "registry", .version = "1.3.5", .script = @embedFile("lib/registry.tcl"), .mode = .tcl8 },
    .{ .name = "registry", .version = "1.4", .script = @embedFile("lib/registry.tcl"), .mode = .tcl9 },
    .{ .name = "tcl::registry", .version = "9.1.0", .script = @embedFile("lib/tclregistry.tcl"), .mode = .tcl9 },
    .{ .name = "ztcl::websocket", .version = "1.0", .script = @embedFile("lib/websocket.tcl") },
    .{ .name = "ztcl::cdp", .version = "1.0", .script = @embedFile("lib/cdp.tcl") },
    .{ .name = "ztcl::browser", .version = "1.0", .script = @embedFile("lib/browser.tcl") },
};

/// The packages of the build.
pub const table = blk: {
    @setEvalBranchQuota(100_000);
    var list: []const Lib = &.{};
    for (all) |lib| if (features.hasPackage(lib.name)) {
        list = list ++ &[_]Lib{lib};
    };
    break :blk list[0..list.len].*;
};

test "each package of the table has its feature in the build" {
    const std = @import("std");
    for ([_]struct { []const u8, []const u8 }{ .{ "http", "socket" }, .{ "ztcl::websocket", "socket" }, .{ "ztcl::cdp", "exec" }, .{ "opt", "interp" }, .{ "safe", "interp" }, .{ "tls", "tls" }, .{ "platform", "" } }) |c| {
        const want = c[1].len == 0 or features.isOn(c[1]);
        const have = for (table) |lib| {
            if (std.mem.eql(u8, lib.name, c[0])) break true;
        } else false;
        try std.testing.expect(!have or want);
        if (features.full) try std.testing.expect(have);
    }
}
