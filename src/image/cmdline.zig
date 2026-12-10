//! The kernel command line of a boot image (`/proc/cmdline`), for the
//! first process `ztinit`: its words, and the value of a parameter.
//!
//! The words follow the rules of the kernel: spaces part the words, and
//! a double quote starts or ends a part with spaces, as in
//! `dm-mod.create="root,,,ro,0 8 verity 1 ..."`. The quotes are no part
//! of the value. A word with no `=` is a flag with no value.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

pub const Param = struct {
    key: []const u8,
    /// The value with no quotes, or null for a flag. The value of a word
    /// with quotes is a slice of `buf` of `Iterator`.
    value: ?[]const u8,
};

pub const Iterator = struct {
    text: []const u8,
    at: usize = 0,
    /// The bytes of a value with its quotes left out.
    buf: []u8,

    /// The next parameter, or null at the end. A value of more than
    /// `buf.len` bytes is cut.
    pub fn next(it: *Iterator) ?Param {
        const t = it.text;
        while (it.at < t.len and isSpace(t[it.at])) it.at += 1;
        if (it.at >= t.len) return null;
        const start = it.at;
        var quoted = false;
        var has_quote = false;
        while (it.at < t.len and (quoted or !isSpace(t[it.at]))) : (it.at += 1) {
            if (t[it.at] == '"') {
                quoted = !quoted;
                has_quote = true;
            }
        }
        const word = t[start..it.at];
        const eq = std.mem.indexOfScalar(u8, word, '=') orelse return .{ .key = std.mem.trim(u8, word, "\""), .value = null };
        const raw = word[eq + 1 ..];
        if (!has_quote) return .{ .key = word[0..eq], .value = raw };
        var n: usize = 0;
        for (raw) |c| {
            if (c == '"') continue;
            if (n == it.buf.len) break;
            it.buf[n] = c;
            n += 1;
        }
        return .{ .key = std.mem.trim(u8, word[0..eq], "\""), .value = it.buf[0..n] };
    }
};

fn isSpace(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\n';
}

pub fn iterator(text: []const u8, buf: []u8) Iterator {
    return .{ .text = text, .buf = buf };
}

/// The value of the last parameter `key` of `text`, as the kernel takes
/// the last of two, or null. A flag gives an empty value.
pub fn get(text: []const u8, key: []const u8, buf: []u8) ?[]const u8 {
    // The start of the last word of the key, then that word alone, so a
    // later word does not reuse `buf`.
    var it = iterator(text, buf);
    var last: ?usize = null;
    while (true) {
        while (it.at < text.len and isSpace(text[it.at])) it.at += 1;
        const start = it.at;
        const p = it.next() orelse break;
        if (std.mem.eql(u8, p.key, key)) last = start;
    }
    var one = iterator(text, buf);
    one.at = last orelse return null;
    const p = one.next().?;
    return p.value orelse "";
}

test "cmdline: the words and the values, with quotes" {
    const line = "console=ttyS0 root=/dev/dm-0 rootfstype=squashfs ro dm-mod.create=\"root,,,ro,0 8 verity 1 /dev/vda /dev/vda 4096 4096 1 1 sha256 abc -\" quiet\n";
    var buf: [256]u8 = undefined;
    var it = iterator(line, &buf);
    var p = it.next().?;
    try std.testing.expectEqualStrings("console", p.key);
    try std.testing.expectEqualStrings("ttyS0", p.value.?);
    _ = it.next();
    _ = it.next();
    p = it.next().?;
    try std.testing.expectEqualStrings("ro", p.key);
    try std.testing.expect(p.value == null);
    p = it.next().?;
    try std.testing.expectEqualStrings("dm-mod.create", p.key);
    try std.testing.expectEqualStrings("root,,,ro,0 8 verity 1 /dev/vda /dev/vda 4096 4096 1 1 sha256 abc -", p.value.?);
    p = it.next().?;
    try std.testing.expectEqualStrings("quiet", p.key);
    try std.testing.expect(it.next() == null);
}

test "cmdline: the value of a key, the last of two, and a flag" {
    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings("/dev/vda2", get("root=/dev/vda1 x=1 root=/dev/vda2", "root", &buf).?);
    try std.testing.expectEqualStrings("", get("a ztinit.debug b", "ztinit.debug", &buf).?);
    try std.testing.expect(get("a=1", "b", &buf) == null);
    try std.testing.expectEqualStrings("a b", get("k=\"a b\" j=\"c d\"", "k", &buf).?);
    try std.testing.expectEqualStrings("c d", get("k=\"a b\" j=\"c d\"", "j", &buf).?);
}
