//! The search of the named character references of HTML for the
//! tokenizer of src/html/ (13.2.5.78): the longest name of the table of
//! entity_table.zig at the start of a text.
//!
//! The rows are sorted by the bytes of the name, and `first` gives the
//! range of the rows of each first byte, so a search starts in about 40
//! rows. A text with a run of letters and digits and then `;` has its
//! answer in one binary search: no name has a `;` before its end, so the
//! name with the `;` is the longest match when the table has it. Each
//! other text goes through `scan`: it reads one byte at a time and keeps
//! the range of the rows that start with the bytes so far. A row whose
//! name is the whole prefix comes first in its range, so each match is
//! found on the way, and the last one is the longest ("consume the
//! maximum number of characters possible").
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const entity_table = @import("entity_table.zig");

pub const Entity = entity_table.Entity;
pub const table = entity_table.table;

/// A match of `longest`: the length of the name in the text, and the
/// UTF-8 bytes of the reference.
pub const Match = struct { len: usize, text: []const u8 };

/// The length of the longest name.
pub const max_name = blk: {
    @setEvalBranchQuota(100_000);
    var m: usize = 0;
    for (table) |e| m = @max(m, e.name.len);
    break :blk m;
};

/// first[c] to first[c + 1]: the rows whose names start with the byte c.
const first: [257]u16 = blk: {
    @setEvalBranchQuota(100_000);
    var f: [257]u16 = undefined;
    var row: usize = 0;
    for (0..257) |c| {
        while (row < table.len and table[row].name[0] < c) row += 1;
        f[c] = row;
    }
    break :blk f;
};

/// The longest name of the table at the start of `s`, or null.
pub fn longest(s: []const u8) ?Match {
    if (s.len == 0) return null;
    const lo: usize = first[s[0]];
    const hi: usize = first[@as(usize, s[0]) + 1];
    if (lo == hi) return null;
    // The run of letters and digits, and a `;` after it.
    var n: usize = 1;
    while (n < s.len and n < max_name and std.ascii.isAlphanumeric(s[n])) n += 1;
    if (n < s.len and s[n] == ';') {
        if (exact(lo, hi, s[0 .. n + 1])) |text| return .{ .len = n + 1, .text = text };
    }
    return scan(lo, hi, s);
}

/// The text of the row named `name` in [lo, hi), or null.
fn exact(lo0: usize, hi0: usize, name: []const u8) ?[]const u8 {
    var lo = lo0;
    var hi = hi0;
    while (lo < hi) {
        const m = lo + (hi - lo) / 2;
        switch (std.mem.order(u8, table[m].name, name)) {
            .lt => lo = m + 1,
            .gt => hi = m,
            .eq => return table[m].text,
        }
    }
    return null;
}

/// The longest name at the start of `s` in the rows [lo, hi), which all
/// start with s[0].
fn scan(lo0: usize, hi0: usize, s: []const u8) ?Match {
    var lo = lo0;
    var hi = hi0;
    var best: ?Match = null;
    var k: usize = 1;
    while (lo < hi) : (k += 1) {
        // All rows of [lo, hi) start with s[0..k]. The shortest is first.
        if (table[lo].name.len == k) {
            best = .{ .len = k, .text = table[lo].text };
            lo += 1;
        }
        if (k == s.len) break;
        const c = s[k];
        // The rows of [lo, hi) are longer than k and sorted by byte k.
        var a = lo;
        var b = hi;
        while (a < b) {
            const m = a + (b - a) / 2;
            if (table[m].name[k] < c) a = m + 1 else b = m;
        }
        lo = a;
        b = hi;
        while (a < b) {
            const m = a + (b - a) / 2;
            if (table[m].name[k] <= c) a = m + 1 else b = m;
        }
        hi = a;
    }
    return best;
}

/// The longest name of the whole table by the byte scan alone, for the
/// test of `longest`.
fn longestRef(s: []const u8) ?Match {
    if (s.len == 0) return null;
    return scan(first[s[0]], first[@as(usize, s[0]) + 1], s);
}

test "entities: the longest name at the start of a text" {
    const t = std.testing;
    try t.expectEqual(@as(usize, 2231), table.len);
    try t.expectEqualStrings("&", longest("amp;x").?.text);
    try t.expectEqual(@as(usize, 4), longest("amp;x").?.len);
    try t.expectEqual(@as(usize, 3), longest("ampx").?.len);
    try t.expectEqual(@as(usize, 3), longest("notit;").?.len);
    try t.expectEqual(@as(usize, 6), longest("notin;").?.len);
    try t.expectEqualStrings("\xe2\x88\x89", longest("notin;").?.text);
    try t.expect(longest("xyz") == null);
    try t.expect(longest("") == null);
    try t.expect(longest("am") == null);
}

test "entities: the fast path agrees with the byte scan on each name" {
    const t = std.testing;
    for (table) |e| {
        // The name, the name with more text, and the name cut short.
        var buf: [64]u8 = undefined;
        for ([_][]const u8{ "", ";", "x", "1;", "=" }) |more| {
            const s = buf[0 .. e.name.len + more.len];
            @memcpy(s[0..e.name.len], e.name);
            @memcpy(s[e.name.len..], more);
            try t.expectEqualDeep(longestRef(s), longest(s));
            try t.expectEqualDeep(longestRef(s[0 .. s.len - 1]), longest(s[0 .. s.len - 1]));
        }
    }
}
