//! The words of a text for ztcl::search, with the rules of the tokenizer
//! of the prototype (docs/dev/search-design.md).
//!
//! A word is a run of word units. A unit is an ASCII letter, an ASCII
//! digit, or a valid UTF-8 sequence of a letter: each sequence of two to
//! four bytes, less the punctuation of U+00A0 to U+00BF, U+00D7, U+00F7,
//! U+2000 to U+206F, and U+3000 to U+303F. Each other byte ends a word.
//! The term of a word is its lower case form: A to Z get 0x20, and the
//! capitals of Latin-1 (U+00C0 to U+00DE, less U+00D7) get 0x20 in their
//! second byte. A word of more than `max_len` bytes is not a term: the
//! dictionary keeps the length of a term in one byte.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

pub const max_len = 255;

fn isPunct(cp: u32) bool {
    return (cp >= 0xA0 and cp <= 0xBF) or cp == 0xD7 or cp == 0xF7 or
        (cp >= 0x2000 and cp <= 0x206F) or (cp >= 0x3000 and cp <= 0x303F);
}

/// The length of the word unit at `p`, or 0 for a byte that ends a word.
fn unitAt(s: []const u8, p: usize) usize {
    const c = s[p];
    if (c < 0x80) return if ((c | 0x20) -% 'a' < 26 or c -% '0' < 10) 1 else 0;
    if (c < 0xC0) return 0;
    const len: usize = if (c < 0xE0) 2 else if (c < 0xF0) 3 else if (c < 0xF8) 4 else 0;
    if (len == 0 or p + len > s.len) return 0;
    var cp: u32 = c & (@as(u8, 0x7F) >> @intCast(len));
    for (1..len) |j| {
        if (s[p + j] & 0xC0 != 0x80) return 0;
        cp = (cp << 6) | (s[p + j] & 0x3F);
    }
    return if (isPunct(cp)) 0 else len;
}

/// Gives the terms of a text, one at a time, in a buffer of the caller.
pub const Iter = struct {
    s: []const u8,
    p: usize = 0,
    buf: [max_len]u8 = undefined,

    /// The next term, in lower case, or null at the end. The slice is
    /// valid until the next call.
    pub fn next(it: *Iter) ?[]const u8 {
        const s = it.s;
        while (it.p < s.len) {
            const l = unitAt(s, it.p);
            if (l == 0) {
                it.p += 1;
                continue;
            }
            var n: usize = 0;
            var long = false;
            var q = it.p;
            var u = l;
            while (u > 0) {
                if (n + u > max_len) long = true;
                if (!long) {
                    for (0..u) |j| {
                        var c = s[q + j];
                        if (c -% 'A' < 26) c += 32;
                        it.buf[n + j] = c;
                    }
                    if (u == 2 and s[q] == 0xC3 and s[q + 1] >= 0x80 and s[q + 1] <= 0x9E and s[q + 1] != 0x97) it.buf[n + 1] += 0x20;
                    n += u;
                }
                q += u;
                u = if (q < s.len) unitAt(s, q) else 0;
            }
            it.p = q;
            if (!long) return it.buf[0..n];
        }
        return null;
    }
};

fn expectTerms(text: []const u8, want: []const []const u8) !void {
    var it: Iter = .{ .s = text };
    for (want) |w| try std.testing.expectEqualStrings(w, it.next() orelse return error.TestExpectedEqual);
    try std.testing.expectEqual(@as(?[]const u8, null), it.next());
}

test "search: the terms of a text" {
    try expectTerms("Hello, World! 42x", &.{ "hello", "world", "42x" });
    try expectTerms("ÉCOLE ×  naïve", &.{ "école", "naïve" });
    try expectTerms("a\u{2014}b c\u{00A0}d", &.{ "a", "b", "c", "d" });
    try expectTerms("日本語 テキスト。終わり", &.{ "日本語", "テキスト", "終わり" });
    try expectTerms("bad \xff byte \xc3", &.{ "bad", "byte" });
    var long: [300]u8 = @splat('a');
    try expectTerms(&long, &.{});
    try expectTerms("", &.{});
}
