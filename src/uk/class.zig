//! The classes of the drivers of TclOS (`docs/dev/tclos-drivers.md`): for
//! each kind of device, the functions that its driver gives. A driver is a
//! file with these functions as `pub fn`; the board file lists one driver
//! for each class and calls `check`, so a missing function, or one of the
//! wrong type, stops the build with the name of the driver, the class,
//! and the function. The checks cost nothing at run time: the calls go
//! straight to the driver.
//!
//! Each driver of each class has `status`, one line for the stats. The
//! functions of each class:
//!
//! - console: `write` puts bytes on the line, and never waits once
//!   `poll` empties a queue; `direct` writes with no lock and no queue,
//!   for the last words of a board that stops.
//! - display: `open` gives a framebuffer of a size, or null.
//! - net: `send` gives the chip a whole Ethernet frame; `poll` does the
//!   work of the chip and of the stack, and is true when it did some;
//!   `mac` and `link` tell the address and whether the link is up.
//! - servo: `servo` turns to an angle in degrees.
//! - watchdog: `start`, `stop`, `tick` (from the core of the driver
//!   loop), and `beat` (from the core whose hang resets the board).
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

pub const Class = enum { console, display, net, servo, watchdog };

const Need = struct { name: []const u8, T: type };

fn needs(comptime class: Class) []const Need {
    const common = [_]Need{.{ .name = "status", .T = fn () []const u8 }};
    const own: []const Need = switch (class) {
        .console => &.{
            .{ .name = "write", .T = fn ([]const u8) void },
            .{ .name = "direct", .T = fn () void },
            .{ .name = "poll", .T = fn () bool },
        },
        .display => &.{},
        .net => &.{
            .{ .name = "send", .T = fn ([]const u8) bool },
            .{ .name = "poll", .T = fn () bool },
            .{ .name = "mac", .T = fn () [6]u8 },
            .{ .name = "link", .T = fn () bool },
        },
        .servo => &.{
            .{ .name = "servo", .T = fn (f32) void },
        },
        .watchdog => &.{
            .{ .name = "start", .T = fn () void },
            .{ .name = "stop", .T = fn () void },
            .{ .name = "tick", .T = fn () void },
            .{ .name = "beat", .T = fn () void },
        },
    };
    return &common ++ own;
}

/// Stops the build when the driver D lacks a function of CLASS.
pub fn check(comptime class: Class, comptime D: type) void {
    inline for (comptime needs(class)) |n| {
        if (!@hasDecl(D, n.name))
            @compileError(@typeName(D) ++ ": a driver of the class " ++ @tagName(class) ++ " needs `pub fn " ++ n.name ++ "`");
        if (@TypeOf(@field(D, n.name)) != n.T)
            @compileError(@typeName(D) ++ "." ++ n.name ++ ": the class " ++ @tagName(class) ++ " needs the type " ++ @typeName(n.T));
    }
    // A display gives its own type of framebuffer: only the name is fixed.
    if (class == .display and !@hasDecl(D, "open"))
        @compileError(@typeName(D) ++ ": a driver of the class display needs `pub fn open`");
}

test "a driver with each function passes, and the list names each function" {
    const Good = struct {
        pub fn status() []const u8 {
            return "ok";
        }
        pub fn servo(_: f32) void {}
    };
    comptime check(.servo, Good);
    const names = comptime blk: {
        var out: []const u8 = "";
        for (needs(.net)) |n| out = out ++ n.name ++ " ";
        break :blk out;
    };
    try std.testing.expectEqualStrings("status send poll mac link ", names);
}
