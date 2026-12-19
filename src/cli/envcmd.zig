//! `ztcl env`: the settings of the host and of the build that change how
//! the `ztcl` program runs a script. A script cannot read them: `tcl_platform`
//! hides the host. The command is for a bug report and for tools.
//!
//!   ztcl env             each setting as a line `NAME=value`
//!   ztcl env NAME ...    only the values of the names, one on each line
//!   ztcl env -json       one JSON object, each value a string
//!
//! `settings` makes the list from the build options, the target, the
//! module table, and the facts of the `ztcl` program that `main.zig` gives: the
//! Tcl release and the JIT state after `ZTCL_TCL` and `ZTCL_JIT` of the
//! environment. `render` writes one of the three forms. The order of the
//! settings is fixed, so two runs give the same text.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const TclVersion = @import("../interp/interp.zig").TclVersion;
const modules = @import("../modules.zig");
const jit = @import("../jit.zig");

/// The memory limit of the `ztcl` program with no `--mem`: 2 GiB.
pub const default_mem: usize = 2 << 30;

pub const Setting = struct { name: []const u8, value: []const u8 };

/// The facts that only the `ztcl` program has.
pub const Facts = struct {
    /// The Tcl release of a script with no `--tcl`.
    tcl: TclVersion = TclVersion.host_default,
    /// True when the JIT compiles procs: the build has it, the target has
    /// it, and `ZTCL_JIT` is not `off`.
    jit: bool = false,
};

/// The settings in their fixed order, in memory of `a`, which is an
/// arena of the caller.
pub fn settings(a: Allocator, facts: Facts) Allocator.Error![]Setting {
    const options = @import("build_options");
    const version: []const u8 = if (@hasDecl(options, "version")) options.version else "unknown";
    const commit: []const u8 = if (@hasDecl(options, "commit")) options.commit else "";
    var names: std.ArrayList(u8) = .empty;
    for (modules.table, 0..) |m, i| {
        if (i > 0) try names.append(a, ' ');
        try names.appendSlice(a, m.name);
    }
    const defaults: jit.Options = .{};
    const list = [_]Setting{
        .{ .name = "ZTCL_VERSION", .value = version },
        .{ .name = "ZTCL_COMMIT", .value = commit },
        .{ .name = "ZTCL_TARGET", .value = @tagName(builtin.cpu.arch) ++ "-" ++ @tagName(builtin.os.tag) ++ "-" ++ @tagName(builtin.abi) },
        .{ .name = "ZTCL_MODE", .value = @tagName(builtin.mode) },
        .{ .name = "ZTCL_TCL", .value = facts.tcl.patchLevel() },
        .{ .name = "ZTCL_JIT", .value = if (facts.jit) "on" else "off" },
        .{ .name = "ZTCL_JIT_THRESHOLD", .value = try std.fmt.allocPrint(a, "{d}", .{defaults.threshold}) },
        // The `ztcl` program has no compute limit with no `--compute`.
        .{ .name = "ZTCL_COMPUTE", .value = "unlimited" },
        .{ .name = "ZTCL_MEM", .value = try std.fmt.allocPrint(a, "{d}", .{default_mem}) },
        // The `ztcl` program turns on no capability with no `--allow`.
        .{ .name = "ZTCL_ALLOW", .value = "" },
        .{ .name = "ZTCL_MODULES", .value = names.items },
    };
    return a.dupe(Setting, &list);
}

pub const Error = error{ UnknownSetting, Usage } || Allocator.Error;

/// The text of `ztcl env` for the words after `env`. With
/// `error.UnknownSetting`, `bad.*` is the name that no setting has.
pub fn render(a: Allocator, list: []const Setting, words: []const []const u8, bad: *[]const u8) Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    if (words.len == 0) {
        for (list) |s| try out.print(a, "{s}={s}\n", .{ s.name, s.value });
        return out.items;
    }
    if (std.mem.eql(u8, words[0], "-json")) {
        if (words.len != 1) return error.Usage;
        try out.append(a, '{');
        for (list, 0..) |s, i| {
            if (i > 0) try out.append(a, ',');
            try jsonString(a, &out, s.name);
            try out.append(a, ':');
            try jsonString(a, &out, s.value);
        }
        try out.appendSlice(a, "}\n");
        return out.items;
    }
    for (words) |w| {
        if (w.len > 0 and w[0] == '-') return error.Usage;
        const s = for (list) |s| {
            if (std.mem.eql(u8, s.name, w)) break s;
        } else {
            bad.* = w;
            return error.UnknownSetting;
        };
        try out.print(a, "{s}\n", .{s.value});
    }
    return out.items;
}

fn jsonString(a: Allocator, out: *std.ArrayList(u8), text: []const u8) Allocator.Error!void {
    try out.append(a, '"');
    for (text) |c| switch (c) {
        '"' => try out.appendSlice(a, "\\\""),
        '\\' => try out.appendSlice(a, "\\\\"),
        0...0x1f => try out.print(a, "\\u{x:0>4}", .{c}),
        else => try out.append(a, c),
    };
    try out.append(a, '"');
}

test "envcmd: the three forms of ztcl env" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var bad: []const u8 = "";
    const list = try settings(a, .{ .tcl = .v8_6, .jit = true });
    try std.testing.expectEqualStrings("ZTCL_VERSION", list[0].name);
    // Each setting is one line `NAME=value`, and each name is there once.
    const text = try render(a, list, &.{}, &bad);
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    var count: usize = 0;
    while (lines.next()) |line| : (count += 1) {
        try std.testing.expect(std.mem.startsWith(u8, line, "ZTCL_"));
        try std.testing.expect(std.mem.indexOfScalar(u8, line, '=') != null);
    }
    try std.testing.expectEqual(list.len, count);
    try std.testing.expect(std.mem.indexOf(u8, text, "ZTCL_JIT=on\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "ZTCL_MEM=2147483648\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, try std.fmt.allocPrint(a, "ZTCL_TCL={s}\n", .{TclVersion.v8_6.patchLevel()})) != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "ZTCL_TARGET=" ++ @tagName(builtin.cpu.arch) ++ "-" ++ @tagName(builtin.os.tag)) != null);
    // The names give only the values, in the order of the words.
    try std.testing.expectEqualStrings("on\n2147483648\n", try render(a, list, &.{ "ZTCL_JIT", "ZTCL_MEM" }, &bad));
    try std.testing.expectError(error.UnknownSetting, render(a, list, &.{ "ZTCL_JIT", "ZTCL_NOPE" }, &bad));
    try std.testing.expectEqualStrings("ZTCL_NOPE", bad);
    try std.testing.expectError(error.Usage, render(a, list, &.{"-bogus"}, &bad));
    try std.testing.expectError(error.Usage, render(a, list, &.{ "-json", "ZTCL_JIT" }, &bad));
    // The JSON form is one object of strings.
    const two = [_]Setting{ .{ .name = "A", .value = "x \"y\" \\ z" }, .{ .name = "B", .value = "" } };
    try std.testing.expectEqualStrings("{\"A\":\"x \\\"y\\\" \\\\ z\",\"B\":\"\"}\n", try render(a, &two, &.{"-json"}, &bad));
    const parsed = try std.json.parseFromSliceLeaky(std.json.Value, a, try render(a, list, &.{"-json"}, &bad), .{});
    try std.testing.expectEqual(list.len, parsed.object.count());
    try std.testing.expectEqualStrings("off", (try std.json.parseFromSliceLeaky(std.json.Value, a, try render(a, try settings(a, .{}), &.{"-json"}, &bad), .{})).object.get("ZTCL_JIT").?.string);
}
