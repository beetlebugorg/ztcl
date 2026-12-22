//! Hyphenation with the patterns of Liang ("Word Hy-phen-a-tion by
//! Com-put-er", Stanford, 1983).
//!
//! A pattern is a string of letters with a digit between some of them,
//! such as `.ach4` or `a1b`. The dot marks the start or the end of a
//! word. To hyphenate a word, put a dot at each end, find each pattern
//! that matches a part of it, and keep the largest digit at each place
//! between two letters. An odd digit is a place where a hyphen can go.
//! A list of exceptions gives the places for single words.
//!
//! The patterns go in a trie: each node has its first child and its next
//! sibling, and the digits of a pattern that ends at the node. The walk
//! from each letter of the word visits at most one node for each letter
//! of the longest pattern, with a scan of the siblings at each level.
//! The patterns of each language of `langs` are in the binary, and a
//! script gives the text of others (`Hyphenator.init`), as German,
//! Dutch, and Norwegian are too large for the binary (#1565).
//! docs/references/typeset.md has their licenses. The trie works on the
//! bytes of UTF-8, so a letter such as `ä` is two steps of the walk. A
//! word may have the ASCII letters and the letters of Latin-1 and Latin
//! Extended-A (U+00C0 to U+017F); its capitals become small letters, and
//! the fewest letters before and after a hyphen count characters.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

pub const en_us_patterns = @embedFile("data/hyph-en-us.pat.txt");
pub const en_us_exceptions = @embedFile("data/hyph-en-us.hyp.txt");

/// A language with patterns: its tags, its pattern and exception files,
/// and the fewest letters before and after a hyphen of its header.
pub const Lang = struct {
    tags: []const []const u8,
    patterns: []const u8,
    exceptions: []const u8 = "",
    left_min: u8 = 2,
    right_min: u8 = 2,
};

pub const langs = [_]Lang{
    .{ .tags = &.{ "en-us", "en" }, .patterns = en_us_patterns, .exceptions = en_us_exceptions, .right_min = 3 },
    .{ .tags = &.{ "da", "da-dk" }, .patterns = @embedFile("data/hyph-da.pat.txt") },
    .{ .tags = &.{ "es", "es-es" }, .patterns = @embedFile("data/hyph-es.pat.txt") },
    .{ .tags = &.{ "fr", "fr-fr" }, .patterns = @embedFile("data/hyph-fr.pat.txt") },
    .{ .tags = &.{ "it", "it-it" }, .patterns = @embedFile("data/hyph-it.pat.txt") },
    .{ .tags = &.{ "pt", "pt-br", "pt-pt" }, .patterns = @embedFile("data/hyph-pt.pat.txt"), .exceptions = @embedFile("data/hyph-pt.hyp.txt"), .right_min = 3 },
};

/// The first tag of each language, for an error message.
pub const lang_names = "da, en-us, es, fr, it, or pt";

/// The index in `langs` of a tag such as `de` or `en-US`, or null.
pub fn findLang(tag: []const u8) ?usize {
    for (langs, 0..) |l, i| for (l.tags) |t| if (std.ascii.eqlIgnoreCase(t, tag)) return i;
    return null;
}

/// The length in bytes of the letter at `s[i]`, or 0 when it is not a
/// letter: an ASCII letter, or a letter of U+00C0 to U+017F in UTF-8.
pub fn letterLen(s: []const u8, i: usize) usize {
    const c = s[i];
    if (std.ascii.isAlphabetic(c)) return 1;
    if (c < 0xC3 or c > 0xC5 or i + 1 >= s.len or s[i + 1] & 0xC0 != 0x80) return 0;
    const cp = (@as(u21, c & 0x1F) << 6) | (s[i + 1] & 0x3F);
    if (cp < 0xC0 or cp == 0xD7 or cp == 0xF7) return 0;
    return 2;
}

/// The small letter of the letter `cp` of U+00C0 to U+017F.
fn lowerCp(cp: u21) u21 {
    if (cp >= 0xC0 and cp <= 0xDE and cp != 0xD7) return cp + 0x20;
    if ((cp >= 0x100 and cp <= 0x137) or (cp >= 0x14A and cp <= 0x177)) return cp | 1;
    if ((cp >= 0x139 and cp <= 0x148) or (cp >= 0x179 and cp <= 0x17E)) return if (cp & 1 == 1) cp + 1 else cp;
    if (cp == 0x178) return 0xFF;
    return cp;
}

/// Writes the small letter of the letter of `len` bytes at `s[i]` to `out`.
fn lowerAt(s: []const u8, i: usize, len: usize, out: []u8) void {
    if (len == 1) {
        out[0] = std.ascii.toLower(s[i]);
        return;
    }
    const cp = lowerCp((@as(u21, s[i] & 0x1F) << 6) | (s[i + 1] & 0x3F));
    out[0] = @intCast(0xC0 | (cp >> 6));
    out[1] = @intCast(0x80 | (cp & 0x3F));
}

/// The part of `word` from its first letter to the end of its last letter,
/// without the punctuation at each end.
pub fn coreSpan(word: []const u8) [2]usize {
    var a: usize = 0;
    while (a < word.len and letterLen(word, a) == 0) a += 1;
    var b = word.len;
    while (b > a) {
        if (letterLen(word, b - 1) == 1) break;
        if (b >= a + 2 and letterLen(word, b - 2) == 2) break;
        b -= 1;
    }
    return .{ a, b };
}

const max_word = 64;
const none: u32 = std.math.maxInt(u32);

const Node = struct {
    ch: u8,
    child: u32 = none,
    sibling: u32 = none,
    /// The offset of the digits in `Hyphenator.digits`, or `none`.
    digits: u32 = none,
    len: u8 = 0,
};

pub const Hyphenator = struct {
    gpa: std.mem.Allocator,
    nodes: std.ArrayList(Node) = .empty,
    digits: std.ArrayList(u8) = .empty,
    exceptions: std.StringHashMapUnmanaged([]u8) = .empty,
    /// The fewest letters before and after a hyphen.
    left_min: u8 = 2,
    right_min: u8 = 3,

    /// The hyphenator of `langs[index]`.
    pub fn initLang(gpa: std.mem.Allocator, index: usize) !Hyphenator {
        const l = langs[index];
        var h = try init(gpa, l.patterns, l.exceptions);
        h.left_min = l.left_min;
        h.right_min = l.right_min;
        return h;
    }

    /// The hyphenator of one text with patterns and exceptions: a word
    /// with a hyphen and no digit is an exception.
    pub fn initText(gpa: std.mem.Allocator, text: []const u8) !Hyphenator {
        var h = try init(gpa, "", "");
        errdefer h.deinit();
        var it = std.mem.tokenizeAny(u8, text, " \t\r\n");
        while (it.next()) |w| {
            const digit = std.mem.findAny(u8, w, "0123456789") != null;
            if (!digit and std.mem.findScalar(u8, w, '-') != null) try h.addException(w) else try h.addPattern(w);
        }
        return h;
    }

    pub fn init(gpa: std.mem.Allocator, patterns: []const u8, exceptions: []const u8) !Hyphenator {
        var h: Hyphenator = .{ .gpa = gpa };
        errdefer h.deinit();
        try h.nodes.append(gpa, .{ .ch = 0 });
        var it = std.mem.tokenizeAny(u8, patterns, " \t\r\n");
        while (it.next()) |p| try h.addPattern(p);
        var ex = std.mem.tokenizeAny(u8, exceptions, " \t\r\n");
        while (ex.next()) |w| try h.addException(w);
        return h;
    }

    pub fn deinit(h: *Hyphenator) void {
        h.nodes.deinit(h.gpa);
        h.digits.deinit(h.gpa);
        var it = h.exceptions.iterator();
        while (it.next()) |e| {
            h.gpa.free(e.key_ptr.*);
            h.gpa.free(e.value_ptr.*);
        }
        h.exceptions.deinit(h.gpa);
    }

    fn addPattern(h: *Hyphenator, p: []const u8) !void {
        var letters: [max_word]u8 = undefined;
        var vals: [max_word + 1]u8 = @splat(0);
        var n: usize = 0;
        for (p) |c| {
            if (c >= '0' and c <= '9') {
                vals[n] = c - '0';
            } else {
                if (n == max_word) return;
                letters[n] = std.ascii.toLower(c);
                n += 1;
            }
        }
        if (n == 0) return;
        var node: u32 = 0;
        for (letters[0..n]) |c| node = try h.childOf(node, c, true);
        const off: u32 = @intCast(h.digits.items.len);
        try h.digits.appendSlice(h.gpa, vals[0 .. n + 1]);
        h.nodes.items[node].digits = off;
        h.nodes.items[node].len = @intCast(n + 1);
    }

    fn childOf(h: *Hyphenator, node: u32, c: u8, make: bool) !u32 {
        var k = h.nodes.items[node].child;
        while (k != none) : (k = h.nodes.items[k].sibling) {
            if (h.nodes.items[k].ch == c) return k;
        }
        if (!make) return none;
        const id: u32 = @intCast(h.nodes.items.len);
        try h.nodes.append(h.gpa, .{ .ch = c, .sibling = h.nodes.items[node].child });
        h.nodes.items[node].child = id;
        return id;
    }

    fn find(h: *const Hyphenator, node: u32, c: u8) u32 {
        var k = h.nodes.items[node].child;
        while (k != none) : (k = h.nodes.items[k].sibling) {
            if (h.nodes.items[k].ch == c) return k;
        }
        return none;
    }

    fn addException(h: *Hyphenator, w: []const u8) !void {
        if (w.len > max_word) return;
        var word: [max_word]u8 = undefined;
        var marks: [max_word]u8 = @splat(0);
        var n: usize = 0;
        var i: usize = 0;
        while (i < w.len) {
            if (w[i] == '-') {
                if (n > 0) marks[n - 1] = 1;
                i += 1;
            } else {
                const len = @max(letterLen(w, i), 1);
                if (len == 1) word[n] = std.ascii.toLower(w[i]) else lowerAt(w, i, len, word[n..]);
                n += len;
                i += len;
            }
        }
        const key = try h.gpa.dupe(u8, word[0..n]);
        errdefer h.gpa.free(key);
        const val = try h.gpa.dupe(u8, marks[0..n]);
        errdefer h.gpa.free(val);
        const gop = try h.exceptions.getOrPut(h.gpa, key);
        if (gop.found_existing) {
            h.gpa.free(key);
            h.gpa.free(gop.value_ptr.*);
        }
        gop.value_ptr.* = val;
    }

    /// Sets `out[i]` to true when a hyphen can go after byte `i` of
    /// `word`, at the end of a letter. A word with a character that is not
    /// a letter (`letterLen`), or with more than 64 bytes, gets no hyphen.
    /// Returns the count of hyphens.
    pub fn hyphenate(h: *const Hyphenator, word: []const u8, out: []bool) usize {
        @memset(out, false);
        const n = word.len;
        if (n < @as(usize, h.left_min) + h.right_min or n > max_word or out.len < n) return 0;
        var buf: [max_word + 2]u8 = undefined;
        // chars[i] is the count of letters up to the end of byte i, or 0
        // when byte i is not the last byte of a letter.
        var chars: [max_word]u8 = @splat(0);
        buf[0] = '.';
        var i: usize = 0;
        var total: u8 = 0;
        while (i < n) {
            const len = letterLen(word, i);
            if (len == 0) return 0;
            lowerAt(word, i, len, buf[i + 1 ..]);
            total += 1;
            chars[i + len - 1] = total;
            i += len;
        }
        buf[n + 1] = '.';
        if (total < @as(usize, h.left_min) + h.right_min) return 0;
        if (h.exceptions.get(buf[1 .. n + 1])) |marks| {
            var count: usize = 0;
            for (marks, 0..) |m, j| if (m != 0 and chars[j] >= h.left_min and total - chars[j] >= h.right_min) {
                out[j] = true;
                count += 1;
            };
            return count;
        }
        const w = buf[0 .. n + 2];
        var vals: [max_word + 3]u8 = @splat(0);
        for (0..w.len) |start| {
            var node: u32 = 0;
            for (w[start..], 0..) |c, k| {
                node = h.find(node, c);
                if (node == none) break;
                const nd = h.nodes.items[node];
                if (nd.digits != none) {
                    // The digits are at the places before, between, and after
                    // letters start..start+k.
                    for (h.digits.items[nd.digits..][0..nd.len], 0..) |v, j| {
                        if (v > vals[start + j]) vals[start + j] = v;
                    }
                }
                _ = k;
            }
        }
        // vals[j] is the place before letter j of `w`. A hyphen after
        // letter i of the word is the place before w[i + 2].
        var count: usize = 0;
        for (0..n - 1) |j| {
            if (vals[j + 2] % 2 == 1 and chars[j] != 0 and chars[j] >= h.left_min and total - chars[j] >= h.right_min) {
                out[j] = true;
                count += 1;
            }
        }
        return count;
    }
};

test "hyph: words of the paper and the exceptions" {
    const gpa = std.testing.allocator;
    var h = try Hyphenator.init(gpa, en_us_patterns, en_us_exceptions);
    defer h.deinit();
    const cases = [_][2][]const u8{
        .{ "hyphenation", "hy-phen-ation" },
        .{ "computer", "com-puter" },
        .{ "table", "ta-ble" },
        .{ "project", "project" },
        .{ "typesetting", "type-set-ting" },
        .{ "the", "the" },
    };
    for (cases) |c| {
        var marks: [64]bool = undefined;
        _ = h.hyphenate(c[0], &marks);
        var got: [80]u8 = undefined;
        var n: usize = 0;
        for (c[0], 0..) |ch, i| {
            got[n] = ch;
            n += 1;
            if (marks[i]) {
                got[n] = '-';
                n += 1;
            }
        }
        try std.testing.expectEqualStrings(c[1], got[0..n]);
    }
}

test "hyph: the patterns of each language" {
    const gpa = std.testing.allocator;
    const cases = [_][3][]const u8{
        .{ "fr", "ordinateur", "or-di-na-teur" },
        .{ "es", "ordenador", "or-de-na-dor" },
        .{ "it", "calcolatore", "cal-co-la-to-re" },
        .{ "pt", "computador", "com-pu-ta-dor" },
        .{ "da", "orddeling", "ord-de-ling" },
        .{ "EN", "typesetting", "type-set-ting" },
    };
    for (cases) |c| {
        var h = try Hyphenator.initLang(gpa, findLang(c[0]).?);
        defer h.deinit();
        var marks: [64]bool = undefined;
        _ = h.hyphenate(c[1], &marks);
        var got: [80]u8 = undefined;
        var n: usize = 0;
        for (c[1], 0..) |ch, i| {
            got[n] = ch;
            n += 1;
            if (marks[i]) {
                got[n] = '-';
                n += 1;
            }
        }
        std.testing.expectEqualStrings(c[2], got[0..n]) catch |e| {
            std.debug.print("lang {s}\n", .{c[0]});
            return e;
        };
    }
    try std.testing.expect(findLang("xx") == null);
}

test "hyph: a text with patterns and exceptions" {
    var h = try Hyphenator.initText(std.testing.allocator, "a1b b1ä\r\nab-ba 1-c");
    defer h.deinit();
    h.right_min = 2;
    var marks: [64]bool = undefined;
    try std.testing.expectEqual(@as(usize, 1), h.hyphenate("abba", &marks));
    try std.testing.expect(marks[1]);
    try std.testing.expectEqual(@as(usize, 1), h.hyphenate("BBÄÄ", &marks));
    try std.testing.expect(marks[1]);
}

test "hyph: letters of UTF-8 and the core of a word" {
    try std.testing.expectEqual(@as(usize, 2), letterLen("ä", 0));
    try std.testing.expectEqual(@as(usize, 0), letterLen("×", 0));
    try std.testing.expectEqual(@as(usize, 0), letterLen("«", 0));
    const w = "«Größe»";
    const a, const b = coreSpan(w);
    try std.testing.expectEqualStrings("Größe", w[a..b]);
}
