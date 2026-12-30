//! The usage text of each subcommand, for the `ztcl` program.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("ztcl");

/// The usage text for `ztcl --help`, `ztcl -h`, and a subcommand with
/// `--help` or `-h` as its first word, or null for each other command
/// line.
pub fn helpText(args: []const [:0]const u8) ?[]const u8 {
    if (tcl.usage.isHelp(args[1])) return tcl.usage.main;
    if (args.len < 3 or !tcl.usage.isHelp(args[2])) return null;
    const subs = [_]struct { []const u8, []const u8 }{
        .{ "version", "usage: ztcl version\n" },
        .{ "env", "usage: ztcl env ?-json | NAME ...?\n" },
        .{ "bug", "usage: ztcl bug ?--print?\n" },
        .{ "init", tcl.initcmd.usage },
        .{ "run", tcl.runcmd.usage },
        .{ "test", tcl.testcmd.usage },
        .{ "serve", tcl.servecmd.usage },
        .{ "build", @import("buildcmd.zig").usage },
        .{ "avr", @import("avr.zig").usage },
        .{ "c64", @import("c64.zig").usage },
        .{ "nes", @import("c64.zig").nes_usage },
        .{ "firmware", @import("firmware.zig").usage },
        .{ "runtime", tcl.runtimecmd.usage },
        .{ "sdk", tcl.sdkcmd.usage },
        .{ "doc", tcl.doccmd.usage },
        .{ "compile", @import("compile.zig").usage ++ @import("compilecmd.zig").usage },
        .{ "bench", tcl.benchcmd.usage },
        .{ "top", tcl.topcmd.usage },
        .{ "debug", tcl.debug.help },
        .{ "lsp", tcl.lsp.usage },
        .{ "vet", tcl.vetcmd.usage },
        .{ "fmt", tcl.fmtcmd.usage },
    };
    for (subs) |s| if (std.mem.eql(u8, args[1], s[0])) return s[1];
    return null;
}
