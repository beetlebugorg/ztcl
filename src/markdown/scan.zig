//! The small scanners of the Markdown reader, shared by the block pass
//! and the inline pass: the classes of characters, the starts and ends
//! of HTML blocks, raw HTML, autolinks, the parts of a link (label,
//! destination, title), character references, and the normal form of a
//! link label. Each scanner reads a slice at an index and gives the
//! length that it matched, or null, and copies nothing.
//!
//! The rules are those of the CommonMark spec 0.31.2: sections 4.6
//! (HTML blocks), 6.6 (autolinks), 6.7 (raw HTML), 6.3 (links), and 2.5
//! (entity and numeric character references).
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const ucd = @import("../ucd.zig");
const entities = @import("entities.zig");

pub fn isSpaceOrTab(c: u8) bool {
    return c == ' ' or c == '\t';
}

/// A space, a tab, a line ending, a form feed, or the end.
pub fn isSpaceOrEnd(s: []const u8, i: usize) bool {
    if (i >= s.len) return true;
    return switch (s[i]) {
        ' ', '\t', '\n', '\r', 0x0c, 0x0b => true,
        else => false,
    };
}

pub fn isAsciiPunct(c: u8) bool {
    return switch (c) {
        '!'...'/', ':'...'@', '['...'`', '{'...'~' => true,
        else => false,
    };
}

/// Unicode whitespace of the spec: the Zs category, tab, line feed,
/// form feed, and carriage return.
pub fn isUnicodeSpace(cp: u21) bool {
    return switch (cp) {
        '\t', '\n', 0x0c, '\r', ' ', 0xA0, 0x1680, 0x2000...0x200A, 0x202F, 0x205F, 0x3000 => true,
        else => false,
    };
}

/// Unicode punctuation of the spec 0.31.2: the categories P and S. The
/// table of ucd.zig covers the common punctuation. The ranges here add
/// the symbols of Latin-1, the currency signs, and the blocks of arrows,
/// math, and pictures.
pub fn isUnicodePunct(cp: u21) bool {
    if (cp < 128) return isAsciiPunct(@intCast(cp));
    if (ucd.isPunct(cp)) return true;
    return switch (cp) {
        0xA2...0xA9, 0xAC, 0xAE...0xB1, 0xB4, 0xB8, 0xD7, 0xF7 => true,
        0x2C2...0x2C5, 0x2D2...0x2DF, 0x2E5...0x2EB, 0x2ED, 0x2EF...0x2FF => true,
        0x2044, 0x2052, 0x207A...0x207E, 0x208A...0x208E, 0x20A0...0x20C0 => true,
        0x2100...0x2101, 0x2103...0x2106, 0x2108...0x2109, 0x2114, 0x2116...0x2118, 0x211E...0x2123, 0x2125, 0x2127, 0x2129, 0x212E, 0x213A...0x213B, 0x2140...0x2144, 0x214A...0x214D, 0x214F => true,
        0x2190...0x2307, 0x230C...0x2328, 0x232B...0x2426, 0x2440...0x244A, 0x249C...0x24E9, 0x2500...0x2767, 0x2794...0x27C4, 0x27C7...0x27E5, 0x27F0...0x2982, 0x2999...0x29D7, 0x29DC...0x29FB, 0x29FE...0x2B73, 0x2B76...0x2BFF => true,
        0x2E00...0x2E7F, 0x3001...0x3004, 0x3008...0x3020, 0x3030, 0x303D...0x303F => true,
        0xFE10...0xFE19, 0xFE30...0xFE6B, 0xFF01...0xFF0F, 0xFF1A...0xFF20, 0xFF3B...0xFF40, 0xFF5B...0xFF65, 0xFFE0...0xFFEE => true,
        0x1F000...0x1FAFF => true,
        else => false,
    };
}

/// The code point that ends at `i` (exclusive), or '\n' at the start.
pub fn cpBefore(s: []const u8, i: usize) u21 {
    if (i == 0) return '\n';
    var j = i - 1;
    while (j > 0 and i - j < 4 and (s[j] & 0xC0) == 0x80) j -= 1;
    const r = ucd.next(s, j);
    if (j + r.len != i) return s[i - 1];
    return r.cp;
}

/// The code point at `i`, or '\n' at the end.
pub fn cpAt(s: []const u8, i: usize) u21 {
    if (i >= s.len) return '\n';
    return ucd.next(s, i).cp;
}

fn lower(c: u8) u8 {
    return std.ascii.toLower(c);
}

fn startsIgnoreCase(s: []const u8, i: usize, word: []const u8) bool {
    if (i + word.len > s.len) return false;
    return std.ascii.eqlIgnoreCase(s[i .. i + word.len], word);
}

// ---- HTML blocks (spec 4.6) ----

const block_tags = [_][]const u8{
    "address",  "article",  "aside",   "base",     "basefont", "blockquote", "body",   "caption", "center",   "col",
    "colgroup", "dd",       "details", "dialog",   "dir",      "div",        "dl",     "dt",      "fieldset", "figcaption",
    "figure",   "footer",   "form",    "frame",    "frameset", "h1",         "h2",     "h3",      "h4",       "h5",
    "h6",       "head",     "header",  "hr",       "html",     "iframe",     "legend", "li",      "link",     "main",
    "menu",     "menuitem", "nav",     "noframes", "ol",       "optgroup",   "option", "p",       "param",    "search",
    "section",  "summary",  "table",   "tbody",    "td",       "tfoot",      "th",     "thead",   "title",    "tr",
    "track",    "ul",
};

fn isBlockTag(name: []const u8) bool {
    var buf: [16]u8 = undefined;
    if (name.len > buf.len) return false;
    for (name, 0..) |c, k| buf[k] = lower(c);
    for (block_tags) |t| if (std.mem.eql(u8, t, buf[0..name.len])) return true;
    return false;
}

/// The type (1 to 7) of the HTML block that starts at `s[i]` ('<'), or
/// null. Type 7 cannot interrupt a paragraph.
pub fn htmlBlockStart(s: []const u8, i: usize, in_paragraph: bool) ?u8 {
    if (i >= s.len or s[i] != '<') return null;
    for ([_][]const u8{ "script", "pre", "style", "textarea" }) |t| {
        if (startsIgnoreCase(s, i + 1, t)) {
            const j = i + 1 + t.len;
            if (j >= s.len or s[j] == ' ' or s[j] == '\t' or s[j] == '>' or s[j] == '\n') return 1;
        }
    }
    if (std.mem.startsWith(u8, s[i..], "<!--")) return 2;
    if (std.mem.startsWith(u8, s[i..], "<?")) return 3;
    if (i + 2 < s.len and s[i + 1] == '!' and std.ascii.isAlphabetic(s[i + 2])) return 4;
    if (std.mem.startsWith(u8, s[i..], "<![CDATA[")) return 5;
    var j = i + 1;
    if (j < s.len and s[j] == '/') j += 1;
    const name_start = j;
    while (j < s.len and std.ascii.isAlphanumeric(s[j])) j += 1;
    if (j > name_start and isBlockTag(s[name_start..j])) {
        if (j >= s.len or s[j] == ' ' or s[j] == '\t' or s[j] == '\n' or s[j] == '>') return 6;
        if (s[j] == '/' and j + 1 < s.len and s[j + 1] == '>') return 6;
    }
    if (in_paragraph) return null;
    const n = openTag(s, i) orelse closeTag(s, i) orelse return null;
    // The tag must be alone on its line, and not one of type 1.
    var k = i + n;
    while (k < s.len and isSpaceOrTab(s[k])) k += 1;
    if (k < s.len and s[k] != '\n') return null;
    return 7;
}

/// True when the line `s` ends an HTML block of type `t` (1 to 5).
pub fn htmlBlockEnd(t: u8, s: []const u8) bool {
    return switch (t) {
        1 => containsIgnoreCase(s, "</script>") or containsIgnoreCase(s, "</pre>") or containsIgnoreCase(s, "</style>") or containsIgnoreCase(s, "</textarea>"),
        2 => std.mem.indexOf(u8, s, "-->") != null,
        3 => std.mem.indexOf(u8, s, "?>") != null,
        4 => std.mem.indexOfScalar(u8, s, '>') != null,
        5 => std.mem.indexOf(u8, s, "]]>") != null,
        else => false,
    };
}

fn containsIgnoreCase(s: []const u8, w: []const u8) bool {
    if (w.len > s.len) return false;
    var i: usize = 0;
    while (i + w.len <= s.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(s[i .. i + w.len], w)) return true;
    }
    return false;
}

// ---- Raw HTML (spec 6.7) ----

/// Skips spaces, tabs, and line endings. Gives the new index.
fn skipWs(s: []const u8, i: usize) usize {
    var j = i;
    while (j < s.len and (s[j] == ' ' or s[j] == '\t' or s[j] == '\n')) j += 1;
    return j;
}

fn tagName(s: []const u8, i: usize) ?usize {
    if (i >= s.len or !std.ascii.isAlphabetic(s[i])) return null;
    var j = i + 1;
    while (j < s.len and (std.ascii.isAlphanumeric(s[j]) or s[j] == '-')) j += 1;
    return j;
}

/// An open tag at `s[i]` ('<'): the length, or null.
pub fn openTag(s: []const u8, i: usize) ?usize {
    var j = tagName(s, i + 1) orelse return null;
    while (true) {
        const ws = skipWs(s, j);
        if (ws < s.len and (s[ws] == '>' or (s[ws] == '/' and ws + 1 < s.len and s[ws + 1] == '>'))) {
            return (if (s[ws] == '>') ws + 1 else ws + 2) - i;
        }
        if (ws == j) return null; // an attribute needs white space before it
        var k = ws;
        if (k >= s.len or !(std.ascii.isAlphabetic(s[k]) or s[k] == '_' or s[k] == ':')) return null;
        k += 1;
        while (k < s.len and (std.ascii.isAlphanumeric(s[k]) or s[k] == '_' or s[k] == '.' or s[k] == ':' or s[k] == '-')) k += 1;
        j = k;
        // An optional value.
        const eq = skipWs(s, k);
        if (eq < s.len and s[eq] == '=') {
            var v = skipWs(s, eq + 1);
            if (v >= s.len) return null;
            switch (s[v]) {
                '"', '\'' => |q| {
                    const end = std.mem.indexOfScalarPos(u8, s, v + 1, q) orelse return null;
                    v = end + 1;
                },
                else => {
                    const st = v;
                    while (v < s.len) : (v += 1) {
                        switch (s[v]) {
                            ' ', '\t', '\n', '"', '\'', '=', '<', '>', '`' => break,
                            else => {},
                        }
                    }
                    if (v == st) return null;
                },
            }
            j = v;
        }
    }
}

/// A closing tag at `s[i]` ('<'): the length, or null.
pub fn closeTag(s: []const u8, i: usize) ?usize {
    if (i + 1 >= s.len or s[i + 1] != '/') return null;
    const j = tagName(s, i + 2) orelse return null;
    const k = skipWs(s, j);
    if (k < s.len and s[k] == '>') return k + 1 - i;
    return null;
}

/// Raw HTML at `s[i]` ('<'): an open or closing tag, a comment, a
/// processing instruction, a declaration, or a CDATA section.
pub fn rawHtml(s: []const u8, i: usize) ?usize {
    if (i + 1 >= s.len) return null;
    switch (s[i + 1]) {
        '/' => return closeTag(s, i),
        '?' => {
            const e = std.mem.indexOfPos(u8, s, i + 2, "?>") orelse return null;
            return e + 2 - i;
        },
        '!' => {
            if (std.mem.startsWith(u8, s[i..], "<!-->")) return 5;
            if (std.mem.startsWith(u8, s[i..], "<!--->")) return 6;
            if (std.mem.startsWith(u8, s[i..], "<!--")) {
                const e = std.mem.indexOfPos(u8, s, i + 4, "-->") orelse return null;
                return e + 3 - i;
            }
            if (std.mem.startsWith(u8, s[i..], "<![CDATA[")) {
                const e = std.mem.indexOfPos(u8, s, i + 9, "]]>") orelse return null;
                return e + 3 - i;
            }
            if (i + 2 < s.len and std.ascii.isAlphabetic(s[i + 2])) {
                const e = std.mem.indexOfScalarPos(u8, s, i + 2, '>') orelse return null;
                return e + 1 - i;
            }
            return null;
        },
        else => return openTag(s, i),
    }
}

// ---- Autolinks (spec 6.6) ----

/// A URI autolink at `s[i]` ('<'): the length with the brackets.
pub fn autolinkUri(s: []const u8, i: usize) ?usize {
    var j = i + 1;
    const st = j;
    if (j >= s.len or !std.ascii.isAlphabetic(s[j])) return null;
    while (j < s.len and (std.ascii.isAlphanumeric(s[j]) or s[j] == '+' or s[j] == '.' or s[j] == '-')) j += 1;
    if (j - st < 2 or j - st > 32 or j >= s.len or s[j] != ':') return null;
    j += 1;
    while (j < s.len) : (j += 1) {
        const c = s[j];
        if (c == '>') return j + 1 - i;
        if (c <= ' ' or c == '<' or c == 0x7f) return null;
    }
    return null;
}

/// An email autolink at `s[i]` ('<'): the length with the brackets.
pub fn autolinkEmail(s: []const u8, i: usize) ?usize {
    var j = i + 1;
    const st = j;
    while (j < s.len and (std.ascii.isAlphanumeric(s[j]) or std.mem.indexOfScalar(u8, ".!#$%&'*+/=?^_`{|}~-", s[j]) != null)) j += 1;
    if (j == st or j >= s.len or s[j] != '@') return null;
    j += 1;
    while (true) {
        // A label: alphanumeric at both ends, hyphens inside, 1 to 63 bytes.
        const ls = j;
        if (j >= s.len or !std.ascii.isAlphanumeric(s[j])) return null;
        while (j < s.len and (std.ascii.isAlphanumeric(s[j]) or s[j] == '-')) j += 1;
        if (s[j - 1] == '-' or j - ls > 63) return null;
        if (j < s.len and s[j] == '.') {
            j += 1;
            continue;
        }
        if (j < s.len and s[j] == '>') return j + 1 - i;
        return null;
    }
}

// ---- Character references (spec 2.5) ----

pub const Ref = struct { len: usize, text: []const u8 = "", cp: u21 = 0 };

/// A character reference at `s[i]` ('&'). A named one gives the bytes of
/// the table, and a numeric one gives its code point (0 becomes U+FFFD).
pub fn charRef(s: []const u8, i: usize) ?Ref {
    var j = i + 1;
    if (j < s.len and s[j] == '#') {
        j += 1;
        var cp: u32 = 0;
        if (j < s.len and (s[j] == 'x' or s[j] == 'X')) {
            j += 1;
            const d0 = j;
            while (j < s.len and j - d0 < 7 and std.ascii.isHex(s[j])) : (j += 1) {
                cp = cp * 16 + (std.fmt.charToDigit(s[j], 16) catch 0);
            }
            if (j == d0 or j - d0 > 6) return null;
        } else {
            const d0 = j;
            while (j < s.len and j - d0 < 8 and std.ascii.isDigit(s[j])) : (j += 1) cp = cp * 10 + (s[j] - '0');
            if (j == d0 or j - d0 > 7) return null;
        }
        if (j >= s.len or s[j] != ';') return null;
        var c: u21 = 0xFFFD;
        if (cp != 0 and cp <= 0x10FFFF and !(cp >= 0xD800 and cp <= 0xDFFF)) c = @intCast(cp);
        return .{ .len = j + 1 - i, .cp = c };
    }
    const st = j;
    while (j < s.len and j - st <= entities.max_name and std.ascii.isAlphanumeric(s[j])) j += 1;
    if (j == st or j >= s.len or s[j] != ';') return null;
    const text = entities.lookup(s[st..j]) orelse return null;
    return .{ .len = j + 1 - i, .text = text };
}

/// Appends `s` with its backslash escapes and character references
/// resolved: the form of a link destination, a title, and an info
/// string.
pub fn appendUnescaped(a: std.mem.Allocator, out: *std.ArrayList(u8), s: []const u8) !void {
    var i: usize = 0;
    while (i < s.len) {
        const c = s[i];
        if (c == '\\' and i + 1 < s.len and isAsciiPunct(s[i + 1])) {
            try out.append(a, s[i + 1]);
            i += 2;
        } else if (c == '&') {
            if (charRef(s, i)) |r| {
                if (r.text.len > 0) try out.appendSlice(a, r.text) else try ucd.appendCp(a, out, r.cp);
                i += r.len;
            } else {
                try out.append(a, c);
                i += 1;
            }
        } else {
            try out.append(a, c);
            i += 1;
        }
    }
}

/// `s` with its escapes resolved, or `s` itself when it has none.
pub fn unescape(a: std.mem.Allocator, s: []const u8) ![]const u8 {
    if (std.mem.indexOfAny(u8, s, "\\&") == null) return s;
    var out: std.ArrayList(u8) = .empty;
    try appendUnescaped(a, &out, s);
    return out.items;
}

// ---- Links (spec 6.3 and 4.7) ----

/// Skips spaces and tabs, and at most one line ending.
pub fn spnl(s: []const u8, i: usize) usize {
    var j = i;
    while (j < s.len and isSpaceOrTab(s[j])) j += 1;
    if (j < s.len and s[j] == '\n') {
        j += 1;
        while (j < s.len and isSpaceOrTab(s[j])) j += 1;
    }
    return j;
}

/// A link label at `s[i]` ('['): the end after ']' and the text inside.
pub fn linkLabel(s: []const u8, i: usize) ?struct { end: usize, text: []const u8 } {
    if (i >= s.len or s[i] != '[') return null;
    var j = i + 1;
    var nonspace = false;
    while (j < s.len) : (j += 1) {
        const c = s[j];
        if (j - i - 1 > 999) return null;
        switch (c) {
            '[' => return null,
            ']' => {
                if (!nonspace) return null;
                return .{ .end = j + 1, .text = s[i + 1 .. j] };
            },
            '\\' => {
                nonspace = true;
                if (j + 1 < s.len and isAsciiPunct(s[j + 1])) j += 1;
            },
            ' ', '\t', '\n' => {},
            else => nonspace = true,
        }
    }
    return null;
}

/// A link destination at `s[i]`: the end and the raw text (escapes not
/// resolved). An empty destination in `<>` is valid.
pub fn linkDest(s: []const u8, i: usize) ?struct { end: usize, text: []const u8 } {
    if (i < s.len and s[i] == '<') {
        var j = i + 1;
        while (j < s.len) : (j += 1) {
            switch (s[j]) {
                '>' => return .{ .end = j + 1, .text = s[i + 1 .. j] },
                '<', '\n' => return null,
                '\\' => {
                    if (j + 1 < s.len and isAsciiPunct(s[j + 1])) j += 1;
                },
                else => {},
            }
        }
        return null;
    }
    var j = i;
    var depth: usize = 0;
    while (j < s.len) : (j += 1) {
        const c = s[j];
        if (c == '\\' and j + 1 < s.len and isAsciiPunct(s[j + 1])) {
            j += 1;
            continue;
        }
        if (c <= ' ' or c == 0x7f) break;
        if (c == '(') {
            depth += 1;
            if (depth > 32) return null;
        } else if (c == ')') {
            if (depth == 0) break;
            depth -= 1;
        }
    }
    if (j == i or depth != 0) return null;
    return .{ .end = j, .text = s[i..j] };
}

/// A link title at `s[i]`: the end and the raw text inside the quotes.
pub fn linkTitle(s: []const u8, i: usize) ?struct { end: usize, text: []const u8 } {
    if (i >= s.len) return null;
    const close: u8 = switch (s[i]) {
        '"' => '"',
        '\'' => '\'',
        '(' => ')',
        else => return null,
    };
    var j = i + 1;
    while (j < s.len) : (j += 1) {
        const c = s[j];
        if (c == '\\' and j + 1 < s.len and isAsciiPunct(s[j + 1])) {
            j += 1;
        } else if (c == close) {
            return .{ .end = j + 1, .text = s[i + 1 .. j] };
        } else if (close == ')' and c == '(') {
            return null;
        } else if (c == '\n' and j + 1 < s.len) {
            // A blank line ends the title.
            var k = j + 1;
            while (k < s.len and isSpaceOrTab(s[k])) k += 1;
            if (k < s.len and s[k] == '\n') return null;
        }
    }
    return null;
}

/// The normal form of a label for the map of definitions: trimmed, each
/// run of white space as one space, and case folded (lower case, with ß
/// and ẞ as "ss").
pub fn normalizeLabel(a: std.mem.Allocator, s: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    var space = false;
    while (i < s.len) {
        const r = ucd.next(s, i);
        i += r.len;
        if (isUnicodeSpace(r.cp)) {
            space = out.items.len > 0;
            continue;
        }
        if (space) try out.append(a, ' ');
        space = false;
        if (r.cp == 0xDF or r.cp == 0x1E9E) {
            try out.appendSlice(a, "ss");
        } else {
            try ucd.appendCp(a, &out, ucd.toLower(r.cp));
        }
    }
    return out.items;
}

test "scan: html block starts" {
    try std.testing.expectEqual(@as(?u8, 6), htmlBlockStart("<div>", 0, false));
    try std.testing.expectEqual(@as(?u8, 1), htmlBlockStart("<pre x>", 0, false));
    try std.testing.expectEqual(@as(?u8, 7), htmlBlockStart("<a href=\"x\">", 0, false));
    try std.testing.expectEqual(@as(?u8, null), htmlBlockStart("<a href=\"x\">", 0, true));
    try std.testing.expectEqual(@as(?u8, 2), htmlBlockStart("<!-- x", 0, true));
}

test "scan: raw html, autolinks, references, labels" {
    try std.testing.expectEqual(@as(?usize, 12), rawHtml("<a b='c' d/> x", 0));
    try std.testing.expectEqual(@as(?usize, null), rawHtml("<a b='c>", 0));
    try std.testing.expectEqual(@as(?usize, 20), autolinkUri("<http://foo.bar.baz>", 0));
    try std.testing.expectEqual(@as(?usize, 17), autolinkEmail("<foo@bar.example>", 0));
    try std.testing.expectEqualStrings("&", charRef("&amp;", 0).?.text);
    try std.testing.expectEqual(@as(u21, 0x23), charRef("&#35;", 0).?.cp);
    try std.testing.expectEqual(@as(u21, 0xFFFD), charRef("&#0;", 0).?.cp);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectEqualStrings("foo bar ss", try normalizeLabel(arena.allocator(), "  Foo\n  BAR ẞ "));
}
