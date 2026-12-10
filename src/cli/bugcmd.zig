//! `ztcl bug`: a new issue of the ztcl repository with the settings of
//! `ztcl env` in its text, as `go bug` does for Go.
//!
//!   ztcl bug           opens the page of the new issue in the browser
//!   ztcl bug --print   prints the text and the address, and opens no page
//!
//! `body` makes the text: three empty sections for the reporter, and the
//! lines of `ztcl env` in a code block. `url` puts the text in the query
//! of the address of a new issue, with percent encoding. The text has
//! the settings of `envcmd.zig` and no other value: no file, no path,
//! and no variable of the environment.
//!
//! `opener` gives the program of the system that opens an address:
//! `rundll32 url.dll,FileProtocolHandler` on Windows, which reads the
//! address as one argument with no shell, `open` on macOS, and `xdg-open`
//! on the other systems. `main.zig` starts it. When it does not start, or
//! ends with an error, the command prints the text to copy.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const envcmd = @import("envcmd.zig");

/// The page of a new issue.
pub const new_issue = "https://github.com/beetlebugorg/ztcl/issues/new";

/// The text of the issue for the settings of `ztcl env`.
pub fn body(a: Allocator, list: []const envcmd.Setting) Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, "### What did you do?\n\n\n### What did you expect?\n\n\n### What happened?\n\n\n### ztcl env\n\n```\n");
    for (list) |s| try out.print(a, "{s}={s}\n", .{ s.name, s.value });
    try out.appendSlice(a, "```\n");
    return out.items;
}

/// The address of a new issue with `text` as its body. Each byte that
/// is not a letter, a digit, `-`, `.`, `_`, or `~` has its percent form.
pub fn url(a: Allocator, text: []const u8) Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, new_issue ++ "?body=");
    for (text) |c| {
        if (std.ascii.isAlphanumeric(c) or c == '-' or c == '.' or c == '_' or c == '~') {
            try out.append(a, c);
        } else try out.print(a, "%{X:0>2}", .{c});
    }
    return out.items;
}

/// The command of the system that opens `address` in the browser, in
/// memory of `a`.
pub fn opener(a: Allocator, address: []const u8) Allocator.Error![]const []const u8 {
    const words: []const []const u8 = switch (builtin.os.tag) {
        .windows => &.{ "rundll32", "url.dll,FileProtocolHandler", address },
        .macos => &.{ "open", address },
        else => &.{ "xdg-open", address },
    };
    return a.dupe([]const u8, words);
}

test "bugcmd: the text of an issue and its address" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const list = [_]envcmd.Setting{ .{ .name = "ZTCL_VERSION", .value = "1.0.0" }, .{ .name = "ZTCL_MODULES", .value = "ztcl::json ztcl::vt" } };
    const text = try body(a, &list);
    try std.testing.expect(std.mem.startsWith(u8, text, "### What did you do?\n"));
    try std.testing.expect(std.mem.endsWith(u8, text, "### ztcl env\n\n```\nZTCL_VERSION=1.0.0\nZTCL_MODULES=ztcl::json ztcl::vt\n```\n"));
    // The address has the text with no space, no newline, and no `#`.
    const address = try url(a, "a b\n#=&:é");
    try std.testing.expectEqualStrings(new_issue ++ "?body=a%20b%0A%23%3D%26%3A%C3%A9", address);
    const full = try url(a, text);
    try std.testing.expect(std.mem.indexOfAny(u8, full[new_issue.len + 6 ..], " \n#&=`:") == null);
    try std.testing.expect(std.mem.indexOf(u8, full, "ZTCL_VERSION%3D1.0.0%0A") != null);
    // The last word of the opener is the address.
    const words = try opener(a, address);
    try std.testing.expectEqualStrings(address, words[words.len - 1]);
    // The text of the real settings has each name of `ztcl env` and no
    // other line in its code block.
    const real = try envcmd.settings(a, .{});
    const real_text = try body(a, real);
    const block = real_text[std.mem.indexOf(u8, real_text, "```\n").? + 4 ..];
    var lines = std.mem.tokenizeScalar(u8, block[0 .. block.len - 4], '\n');
    var n: usize = 0;
    while (lines.next()) |line| : (n += 1) try std.testing.expect(std.mem.startsWith(u8, line, real[n].name));
    try std.testing.expectEqual(real.len, n);
}
