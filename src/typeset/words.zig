//! Small rules for the words of a book, which need no layout: the roman
//! numbers of the front matter, capitals, the path of a picture beside its
//! page, and the check of the output of an example against the text of the book.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Allocator = std.mem.Allocator;

/// `n` in roman numerals in capitals, as on a part page.
pub fn roman(a: Allocator, n: u32) ![]u8 {
    const vals = [_]u32{ 1000, 900, 500, 400, 100, 90, 50, 40, 10, 9, 5, 4, 1 };
    const syms = [_][]const u8{ "M", "CM", "D", "CD", "C", "XC", "L", "XL", "X", "IX", "V", "IV", "I" };
    var out: std.ArrayList(u8) = .empty;
    var rest = n;
    for (vals, syms) |v, sym| {
        while (rest >= v) : (rest -= v) try out.appendSlice(a, sym);
    }
    return out.toOwnedSlice(a);
}

pub fn upper(a: Allocator, s: []const u8) ![]u8 {
    const out = try a.dupe(u8, s);
    for (out) |*ch| ch.* = std.ascii.toUpper(ch.*);
    return out;
}

/// Compares the output of a run with the expected text, line by line,
/// with the trailing spaces of each line and the last newlines removed.
/// With `glob`, `*` in an expected line matches any text.
pub fn sameOutput(got: []const u8, want: []const u8, glob: bool) bool {
    var g = std.mem.splitScalar(u8, std.mem.trimEnd(u8, got, "\n"), '\n');
    var w = std.mem.splitScalar(u8, std.mem.trimEnd(u8, want, "\n"), '\n');
    while (true) {
        const a = g.next();
        const b = w.next();
        if (a == null and b == null) return true;
        if (a == null or b == null) return false;
        const x = std.mem.trimEnd(u8, a.?, " \t\r");
        const y = std.mem.trimEnd(u8, b.?, " \t\r");
        if (glob) {
            if (!globMatch(y, x)) return false;
        } else if (!std.mem.eql(u8, x, y)) return false;
    }
}

pub fn globMatch(p: []const u8, s: []const u8) bool {
    if (p.len == 0) return s.len == 0;
    if (p[0] == '*') {
        var i: usize = 0;
        while (i <= s.len) : (i += 1) if (globMatch(p[1..], s[i..])) return true;
        return false;
    }
    return s.len > 0 and s[0] == p[0] and globMatch(p[1..], s[1..]);
}

/// `path` relative to the folder `dir`, with each `.` and `..` resolved.
pub fn normPath(a: Allocator, dir: []const u8, path: []const u8) ![]const u8 {
    var parts: std.ArrayList([]const u8) = .empty;
    if (path.len == 0 or path[0] != '/') {
        var it = std.mem.tokenizeScalar(u8, dir, '/');
        while (it.next()) |x| try parts.append(a, x);
    }
    var it = std.mem.tokenizeScalar(u8, path, '/');
    while (it.next()) |x| {
        if (std.mem.eql(u8, x, ".")) continue;
        if (std.mem.eql(u8, x, "..")) {
            if (parts.items.len > 0) _ = parts.pop();
            continue;
        }
        try parts.append(a, x);
    }
    const j = try std.mem.join(a, "/", parts.items);
    return if (path.len > 0 and path[path.len - 1] == '/') try std.fmt.allocPrint(a, "{s}/", .{j}) else j;
}
