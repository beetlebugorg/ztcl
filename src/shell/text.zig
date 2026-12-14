//! Text helpers of the line editor: UTF-8 clusters, display width, and
//! word boundaries.
//!
//! The editor moves the cursor by clusters: the grapheme clusters of
//! UAX #29 from `text/seg.zig`, so an accent, an emoji sequence, a flag,
//! or a conjunct of an Indic script moves and deletes as one character
//! (ztcl#2423). The width of a cluster is `seg.clusterWidth`: 2 for East
//! Asian scripts and emoji, 0 for a control code, and 1 for the rest. A
//! byte that is not valid UTF-8 is one cluster.
//!
//! Words follow two rules. A vim `word` is a run of letters, digits, and
//! `_`, or a run of other characters that are not spaces. A `WORD` is a
//! run of characters that are not spaces. The Emacs word motions use the
//! vim `word` and skip the other characters.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

/// The code point at `i` and its length, or the byte as a code point of
/// length 1 when it is not valid UTF-8.
pub fn decode(s: []const u8, i: usize) struct { cp: u21, len: u3 } {
    const n = std.unicode.utf8ByteSequenceLength(s[i]) catch return .{ .cp = s[i], .len = 1 };
    if (i + n > s.len) return .{ .cp = s[i], .len = 1 };
    const cp = std.unicode.utf8Decode(s[i .. i + n]) catch return .{ .cp = s[i], .len = 1 };
    return .{ .cp = cp, .len = n };
}

const seg = @import("../text/seg.zig");

/// The end of the cluster that starts at `i`: a grapheme cluster of
/// UAX #29 (`text/seg.zig`).
pub fn nextCluster(s: []const u8, i: usize) usize {
    if (i >= s.len) return s.len;
    return @max(seg.graphemeEnd(s, i), i + 1);
}

/// The start of the cluster that ends at `i`.
pub fn prevCluster(s: []const u8, i: usize) usize {
    if (i == 0) return 0;
    return seg.graphemeBefore(s, @min(i, s.len));
}

/// The columns of the cluster at `i`: the widths of `seg.clusterWidth`,
/// so a flag or an emoji with VS16 takes 2 columns, and a conjunct of
/// an Indic script the columns of its parts.
pub fn clusterWidth(s: []const u8, i: usize) usize {
    if (i >= s.len) return 0;
    if (s[i] == '\t') return 1;
    return seg.clusterWidth(s[i..nextCluster(s, i)], .narrow);
}

/// The columns of `s`.
pub fn width(s: []const u8) usize {
    var w: usize = 0;
    var i: usize = 0;
    while (i < s.len) {
        w += clusterWidth(s, i);
        i = nextCluster(s, i);
    }
    return w;
}

/// The columns of `s` with the bytes of ANSI escape sequences left out.
pub fn visibleWidth(s: []const u8) usize {
    var w: usize = 0;
    var i: usize = 0;
    while (i < s.len) {
        if (s[i] == 0x1B) {
            i = skipEscape(s, i);
            continue;
        }
        w += clusterWidth(s, i);
        i = nextCluster(s, i);
    }
    return w;
}

/// The end of the escape sequence at `i`: CSI (`ESC [` ... final byte) or
/// OSC (`ESC ]` ... BEL or ST), or two bytes for another escape.
pub fn skipEscape(s: []const u8, i: usize) usize {
    if (i + 1 >= s.len) return s.len;
    var j = i + 2;
    switch (s[i + 1]) {
        '[' => {
            while (j < s.len and (s[j] < 0x40 or s[j] > 0x7E)) j += 1;
            return @min(s.len, j + 1);
        },
        ']' => {
            while (j < s.len) : (j += 1) {
                if (s[j] == 0x07) return j + 1;
                if (s[j] == 0x1B and j + 1 < s.len and s[j + 1] == '\\') return j + 2;
            }
            return s.len;
        },
        else => return j,
    }
}

// ---- Words ----

pub const Class = enum { space, word, punct };

fn classAt(s: []const u8, i: usize, big: bool) Class {
    const cp = decode(s, i).cp;
    if (cp == ' ' or cp == '\t' or cp == '\n') return .space;
    if (big) return .word;
    if (cp == '_' or (cp < 128 and std.ascii.isAlphanumeric(@intCast(cp))) or cp >= 128) return .word;
    return .punct;
}

/// `w`: the start of the next word after `i`, or the end.
pub fn nextWordStart(s: []const u8, i: usize, big: bool) usize {
    if (i >= s.len) return s.len;
    var j = i;
    const c = classAt(s, j, big);
    if (c != .space) {
        while (j < s.len and classAt(s, j, big) == c) j = nextCluster(s, j);
    }
    while (j < s.len and classAt(s, j, big) == .space) j = nextCluster(s, j);
    return j;
}

/// `e`: the last character of the word at or after `i + 1`.
pub fn wordEnd(s: []const u8, i: usize, big: bool) usize {
    if (s.len == 0) return 0;
    var j = nextCluster(s, i);
    while (j < s.len and classAt(s, j, big) == .space) j = nextCluster(s, j);
    if (j >= s.len) return prevCluster(s, s.len);
    const c = classAt(s, j, big);
    var last = j;
    while (j < s.len and classAt(s, j, big) == c) {
        last = j;
        j = nextCluster(s, j);
    }
    return last;
}

/// `b`: the start of the word before `i`.
pub fn prevWordStart(s: []const u8, i: usize, big: bool) usize {
    var j = i;
    while (j > 0) {
        const p = prevCluster(s, j);
        if (classAt(s, p, big) != .space) break;
        j = p;
    }
    if (j == 0) return 0;
    const c = classAt(s, prevCluster(s, j), big);
    while (j > 0) {
        const p = prevCluster(s, j);
        if (classAt(s, p, big) != c) break;
        j = p;
    }
    return j;
}

/// Emacs `Alt-F`: the end of the next run of word characters.
pub fn emacsForward(s: []const u8, i: usize) usize {
    var j = i;
    while (j < s.len and classAt(s, j, false) != .word) j = nextCluster(s, j);
    while (j < s.len and classAt(s, j, false) == .word) j = nextCluster(s, j);
    return j;
}

/// Emacs `Alt-B`: the start of the run of word characters before `i`.
pub fn emacsBackward(s: []const u8, i: usize) usize {
    var j = i;
    while (j > 0 and classAt(s, prevCluster(s, j), false) != .word) j = prevCluster(s, j);
    while (j > 0 and classAt(s, prevCluster(s, j), false) == .word) j = prevCluster(s, j);
    return j;
}

/// The start of the line of the buffer that holds `i`.
pub fn lineStart(s: []const u8, i: usize) usize {
    var j = @min(i, s.len);
    while (j > 0 and s[j - 1] != '\n') j -= 1;
    return j;
}

/// The end of the line of the buffer that holds `i`: its newline or the
/// end of the buffer.
pub fn lineEnd(s: []const u8, i: usize) usize {
    var j = @min(i, s.len);
    while (j < s.len and s[j] != '\n') j += 1;
    return j;
}

/// The first character of the line that is not a space (`^`).
pub fn firstNonBlank(s: []const u8, i: usize) usize {
    var j = lineStart(s, i);
    const e = lineEnd(s, i);
    while (j < e and (s[j] == ' ' or s[j] == '\t')) j += 1;
    return j;
}

/// The column of `i` in its line, in clusters.
pub fn columnOf(s: []const u8, i: usize) usize {
    var j = lineStart(s, i);
    var n: usize = 0;
    while (j < i) {
        j = nextCluster(s, j);
        n += 1;
    }
    return n;
}

/// The byte offset of cluster column `col` of the line that starts at
/// `start`, or its end.
pub fn atColumn(s: []const u8, start: usize, col: usize) usize {
    var j = start;
    const e = lineEnd(s, start);
    var n: usize = 0;
    while (j < e and n < col) {
        j = nextCluster(s, j);
        n += 1;
    }
    return j;
}

test "clusters and widths" {
    const t = std.testing;
    const s = "e\u{301}x\u{4E2D}\u{1F468}\u{200D}\u{1F469}";
    try t.expectEqual(@as(usize, 3), nextCluster(s, 0));
    try t.expectEqual(@as(usize, 4), nextCluster(s, 3));
    try t.expectEqual(@as(usize, 7), nextCluster(s, 4));
    try t.expectEqual(s.len, nextCluster(s, 7));
    try t.expectEqual(@as(usize, 7), prevCluster(s, s.len));
    try t.expectEqual(@as(usize, 1 + 1 + 2 + 2), width(s));
    try t.expectEqual(@as(usize, 3), visibleWidth("\x1b[31mabc\x1b[0m"));
}

test "words" {
    const t = std.testing;
    const s = "set foo(bar) [list a.b]";
    try t.expectEqual(@as(usize, 4), nextWordStart(s, 0, false));
    try t.expectEqual(@as(usize, 7), nextWordStart(s, 4, false));
    try t.expectEqual(@as(usize, 13), nextWordStart(s, 4, true));
    try t.expectEqual(@as(usize, 6), wordEnd(s, 4, false));
    try t.expectEqual(@as(usize, 11), wordEnd(s, 4, true));
    try t.expectEqual(@as(usize, 8), prevWordStart(s, 11, false));
    try t.expectEqual(@as(usize, 4), prevWordStart(s, 13, true));
    try t.expectEqual(@as(usize, 7), emacsForward(s, 3));
    try t.expectEqual(@as(usize, 21), emacsBackward(s, 22));
}

test "a flag, an emoji with VS16, and an Indic conjunct are one cluster (ztcl#2423)" {
    const t = std.testing;
    const flag = "\u{1F1EF}\u{1F1F5}";
    try t.expectEqual(flag.len, nextCluster(flag, 0));
    try t.expectEqual(@as(usize, 0), prevCluster(flag, flag.len));
    try t.expectEqual(@as(usize, 2), width(flag));
    const smile = "\u{263A}\u{FE0F}x";
    try t.expectEqual(@as(usize, 6), nextCluster(smile, 0));
    try t.expectEqual(@as(usize, 3), width(smile));
    const ksi = "\u{0915}\u{094D}\u{0937}\u{093F}";
    try t.expectEqual(ksi.len, nextCluster(ksi, 0));
    try t.expectEqual(@as(usize, 0), prevCluster(ksi, ksi.len));
    // A byte that is not UTF-8 is a cluster of its own.
    try t.expectEqual(@as(usize, 1), nextCluster("\xffa", 0));
}
