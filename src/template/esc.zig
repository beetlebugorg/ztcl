//! The escape of `{{x}}` in `ztcl::template`: the bytes & < > " ' ` =
//! become HTML entities, as the Tcl form of the package had them. A scan
//! tests 16 bytes at a time with a vector compare, and the runs between
//! the escaped bytes are copied whole.
//!
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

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

const V = @Vector(16, u8);

/// A mask of the bytes of `v` that `{{x}}` escapes: bit i for byte i.
inline fn specials(v: V) u16 {
    var m: u16 = 0;
    inline for ("&<>\"'`=") |c| m |= @as(u16, @bitCast(v == @as(V, @splat(c))));
    return m;
}

/// The index of the first byte of `s` at or after `from` that `{{x}}`
/// escapes, or s.len. It tests 16 bytes at a time.
pub fn nextSpecial(s: []const u8, from: usize) usize {
    var i = from;
    while (i + 16 <= s.len) : (i += 16) {
        const m = specials(s[i..][0..16].*);
        if (m != 0) return i + @ctz(m);
    }
    while (i < s.len) : (i += 1) if (entity(s[i]) != null) return i;
    return s.len;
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
