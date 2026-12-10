//! The escape of `{{x}}` in `ztcl::template`: the bytes & < > " ' ` =
//! become HTML entities, as the Tcl form of the package had them. A scan
//! tests a vector of bytes at a time (src/bytescan.zig), and the runs
//! between the escaped bytes are copied whole.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const bytescan = @import("bytescan");

pub fn entity(c: u8) ?[]const u8 {
    return switch (c) {
        '&' => "&amp;",
        '<' => "&lt;",
        '>' => "&gt;",
        '"' => "&quot;",
        '\'' => "&#x27;",
        '`' => "&#x60;",
        '=' => "&#x3D;",
        else => null,
    };
}

/// The index of the first byte of `s` at or after `from` that `{{x}}`
/// escapes, or s.len.
pub fn nextSpecial(s: []const u8, from: usize) usize {
    return bytescan.find(comptime bytescan.Set.of("&<>\"'`="), s, from);
}

/// ztcl::template::esc TEXT: TEXT with the escapes of `{{x}}`, the same
/// as the `string map` of a built file. A text with nothing to escape is
/// the same value, with no copy. The runs between the escaped bytes go
/// in with one copy each.
/// Appends `s` to `out` with each special byte as its entity.
pub fn append(a: std.mem.Allocator, out: *std.ArrayList(u8), s: []const u8) std.mem.Allocator.Error!void {
    var from: usize = 0;
    var at = nextSpecial(s, 0);
    while (at < s.len) {
        try out.appendSlice(a, s[from..at]);
        try out.appendSlice(a, entity(s[at]).?);
        from = at + 1;
        at = nextSpecial(s, from);
    }
    try out.appendSlice(a, s[from..]);
}
