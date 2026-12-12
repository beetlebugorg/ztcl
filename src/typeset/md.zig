//! The Markdown reader of the typesetter. It reads the blocks of a
//! chapter and the spans of each paragraph into an arena.
//!
//! Blocks: ATX headings (`#` to `####`) with an optional `{#id}` at the
//! end, paragraphs, fenced code blocks, lists (`-`, `*`, or `1.`), block
//! quotes, figures (`![caption](file){#id}` alone on a line), and HTML
//! comments, which the reader drops. A table is a header row, a
//! delimiter row such as `| :-- | :-: | --: |` that gives the alignment
//! of each column, and the body rows. Each row is one line with cells
//! between `|` marks, and `\|` is a `|` in a cell. A row has as many
//! cells as the header: the reader drops the extra cells and adds empty
//! cells. A block quote that starts with
//! `[!NOTE]`, `[!HINT]`, `[!WARNING]`, or `[!MISSING]` is an aside of
//! that kind.
//!
//! The info string of a fence has the language and the flags: `run`
//! (run the block at build time and compare its output), `output` (the
//! expected output of the `run` block before it), and `glob` (each line
//! of the expected output is a pattern, where `*` matches any text).
//!
//! Spans: `*em*` or `_em_`, `**strong**`, `` `code` ``, links
//! `[text](url)`, cross references `[](#id)` (the text comes from the
//! target), index entries `{^term}` (no text), and the escape `\`. The
//! reader makes the typographic quotes and the en dash (`--`).
//!
//! Inline HTML: `<kbd>` is a key of the keyboard, `<sup>` and `<sub>` a
//! smaller raised or lowered text, `<br>` a line break, and `<code>`,
//! `<em>`, `<i>`, `<strong>`, and `<b>` the spans of the same names. Any
//! other tag of HTML goes away and its text stays, with a span `tag` for
//! the message of the layout. A `<` that does not start a tag of HTML,
//! such as `a < b` or `Vec<T>`, is text.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

pub const Style = packed struct(u8) {
    em: bool = false,
    strong: bool = false,
    code: bool = false,
    /// A key of the keyboard, from `<kbd>`: the mono face in a frame.
    kbd: bool = false,
    /// `<sup>` and `<sub>`: a smaller size, raised or lowered.
    sup: bool = false,
    sub: bool = false,
    _: u2 = 0,
};

pub const Span = struct {
    /// `brk` is a line break (`<br>`), and `tag` an HTML tag with no rule
    /// that the reader dropped: its text is the name of the tag.
    kind: enum { text, xref, index, brk, tag } = .text,
    text: []const u8,
    style: Style = .{},
    /// A URL, or `#id` for a place in the book.
    link: []const u8 = "",
};

pub const Kind = enum { heading, para, code, item, aside, figure, table };

pub const Align = enum { left, center, right };

pub const Block = struct {
    kind: Kind,
    line: usize = 0,
    level: u8 = 0,
    id: []const u8 = "",
    spans: []Span = &.{},
    /// The code of a code block, or the file of a figure.
    text: []const u8 = "",
    lang: []const u8 = "",
    run: bool = false,
    output: bool = false,
    glob: bool = false,
    /// The kind of an aside: NOTE, HINT, WARNING, or MISSING.
    aside: []const u8 = "",
    children: []Block = &.{},
    /// The number of an item of an ordered list, or 0 for a bullet.
    ordinal: u32 = 0,
    /// The number of a heading, such as "13.2", from the book.
    number: []const u8 = "",
    /// The rows of a table, the header first. Each cell has its spans.
    rows: []const []const []Span = &.{},
    /// The alignment of each column of a table.
    aligns: []const Align = &.{},
};

pub const Error = error{OutOfMemory};

/// Reads `src`. The result and its strings live in `a` (an arena).
pub fn parse(a: std.mem.Allocator, src: []const u8) Error![]Block {
    var lines: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, src, '\n');
    while (it.next()) |l| try lines.append(a, std.mem.trimEnd(u8, l, "\r"));
    return parseLines(a, lines.items, 1);
}

fn isBlank(l: []const u8) bool {
    return std.mem.trim(u8, l, " \t").len == 0;
}

fn fenceOf(l: []const u8) ?usize {
    const t = std.mem.trimStart(u8, l, " ");
    if (std.mem.startsWith(u8, t, "```")) {
        var n: usize = 0;
        while (n < t.len and t[n] == '`') n += 1;
        return n;
    }
    return null;
}

fn headingLevel(l: []const u8) u8 {
    var n: u8 = 0;
    while (n < l.len and l[n] == '#') n += 1;
    if (n == 0 or n > 6 or n >= l.len or l[n] != ' ') return 0;
    return n;
}

/// The marker length of a list item, and its number (0 for a bullet).
fn listMarker(l: []const u8) ?struct { len: usize, ordinal: u32 } {
    if (l.len >= 2 and (l[0] == '-' or l[0] == '*') and l[1] == ' ') return .{ .len = 2, .ordinal = 0 };
    var n: usize = 0;
    while (n < l.len and n < 9 and std.ascii.isDigit(l[n])) n += 1;
    if (n > 0 and n + 1 < l.len and l[n] == '.' and l[n + 1] == ' ') {
        return .{ .len = n + 2, .ordinal = std.fmt.parseInt(u32, l[0..n], 10) catch 1 };
    }
    return null;
}

/// The cells of a row of a table: the text between the `|` marks that
/// are not escaped, with no `|` at the two ends.
fn splitRow(a: std.mem.Allocator, l: []const u8) Error![]const []const u8 {
    var t = std.mem.trim(u8, l, " \t");
    if (t.len > 0 and t[0] == '|') t = t[1..];
    if (t.len > 0 and t[t.len - 1] == '|' and (t.len < 2 or t[t.len - 2] != '\\')) t = t[0 .. t.len - 1];
    var cells: std.ArrayList([]const u8) = .empty;
    var start: usize = 0;
    var k: usize = 0;
    while (k < t.len) : (k += 1) {
        if (t[k] == '\\') {
            k += 1;
        } else if (t[k] == '|') {
            try cells.append(a, try unbar(a, std.mem.trim(u8, t[start..k], " \t")));
            start = k + 1;
        }
    }
    try cells.append(a, try unbar(a, std.mem.trim(u8, t[start..], " \t")));
    return cells.toOwnedSlice(a);
}

/// A cell with each `\|` as `|`, also in a code span, as in GitHub.
fn unbar(a: std.mem.Allocator, c: []const u8) Error![]const u8 {
    if (std.mem.indexOf(u8, c, "\\|") == null) return c;
    return std.mem.replaceOwned(u8, a, c, "\\|", "|");
}

/// The alignment of a cell of a delimiter row, or null if the cell is
/// not `-` marks with an optional `:` at each end.
fn delimAlign(c: []const u8) ?Align {
    if (c.len == 0) return null;
    const left = c[0] == ':';
    const right = c[c.len - 1] == ':';
    const dashes = c[@intFromBool(left) .. c.len - @intFromBool(right and c.len > 1)];
    if (dashes.len == 0) return null;
    for (dashes) |ch| if (ch != '-') return null;
    if (left and right) return .center;
    if (right) return .right;
    return .left;
}

/// True if line i starts a table: a row with a `|`, then a delimiter row
/// with the same count of cells.
fn tableAt(a: std.mem.Allocator, lines: []const []const u8, i: usize) Error!bool {
    if (i + 1 >= lines.len) return false;
    if (std.mem.indexOfScalar(u8, lines[i], '|') == null or std.mem.indexOfScalar(u8, lines[i + 1], '-') == null) return false;
    const d = try splitRow(a, lines[i + 1]);
    for (d) |c| if (delimAlign(c) == null) return false;
    return d.len == (try splitRow(a, lines[i])).len;
}

fn startsBlock(l: []const u8) bool {
    return headingLevel(l) > 0 or fenceOf(l) != null or std.mem.startsWith(u8, l, ">") or listMarker(l) != null or std.mem.startsWith(u8, l, "<!--");
}

/// Splits a trailing `{#id}` off `s`.
fn takeId(s: []const u8) struct { text: []const u8, id: []const u8 } {
    const t = std.mem.trimEnd(u8, s, " ");
    if (std.mem.endsWith(u8, t, "}")) {
        if (std.mem.lastIndexOf(u8, t, "{#")) |at| {
            return .{ .text = std.mem.trimEnd(u8, t[0..at], " "), .id = t[at + 2 .. t.len - 1] };
        }
    }
    return .{ .text = t, .id = "" };
}

fn parseLines(a: std.mem.Allocator, lines: []const []const u8, first_line: usize) Error![]Block {
    var out: std.ArrayList(Block) = .empty;
    var i: usize = 0;
    while (i < lines.len) {
        const l = lines[i];
        const ln = first_line + i;
        if (isBlank(l)) {
            i += 1;
            continue;
        }
        if (std.mem.startsWith(u8, l, "<!--")) {
            while (i < lines.len and std.mem.indexOf(u8, lines[i], "-->") == null) i += 1;
            i += 1;
            continue;
        }
        const hl = headingLevel(l);
        if (hl > 0) {
            const t = takeId(l[hl + 1 ..]);
            try out.append(a, .{ .kind = .heading, .line = ln, .level = hl, .id = t.id, .spans = try parseSpans(a, t.text) });
            i += 1;
            continue;
        }
        if (fenceOf(l)) |n| {
            const info = std.mem.trim(u8, std.mem.trimStart(u8, l, " ")[n..], " ");
            var b: Block = .{ .kind = .code, .line = ln };
            var words = std.mem.tokenizeScalar(u8, info, ' ');
            if (words.next()) |lang| b.lang = lang;
            while (words.next()) |w| {
                if (std.mem.eql(u8, w, "run")) b.run = true;
                if (std.mem.eql(u8, w, "output")) b.output = true;
                if (std.mem.eql(u8, w, "glob")) b.glob = true;
            }
            if (std.mem.eql(u8, b.lang, "output")) b.output = true;
            i += 1;
            var body: std.ArrayList(u8) = .empty;
            while (i < lines.len) : (i += 1) {
                if (fenceOf(lines[i])) |m| if (m >= n and isBlank(std.mem.trimStart(u8, lines[i], " ")[m..])) break;
                if (body.items.len > 0) try body.append(a, '\n');
                try body.appendSlice(a, lines[i]);
            }
            i += 1;
            b.text = body.items;
            try out.append(a, b);
            continue;
        }
        if (std.mem.startsWith(u8, l, ">")) {
            var inner: std.ArrayList([]const u8) = .empty;
            const start = i;
            while (i < lines.len and std.mem.startsWith(u8, lines[i], ">")) : (i += 1) {
                const s = lines[i][1..];
                try inner.append(a, if (s.len > 0 and s[0] == ' ') s[1..] else s);
            }
            var b: Block = .{ .kind = .aside, .line = first_line + start, .aside = "QUOTE" };
            if (inner.items.len > 0) {
                const f = std.mem.trim(u8, inner.items[0], " ");
                if (std.mem.startsWith(u8, f, "[!") and std.mem.indexOfScalar(u8, f, ']') != null) {
                    const close = std.mem.indexOfScalar(u8, f, ']').?;
                    b.aside = f[2..close];
                    const rest = std.mem.trim(u8, f[close + 1 ..], " ");
                    if (rest.len > 0) inner.items[0] = rest else inner.items = inner.items[1..];
                }
            }
            b.children = try parseLines(a, inner.items, first_line + start + 1);
            try out.append(a, b);
            continue;
        }
        if (listMarker(l)) |m| {
            // An item: the marker line and the lines after it that are
            // indented or that continue its paragraph.
            var inner: std.ArrayList([]const u8) = .empty;
            try inner.append(a, l[m.len..]);
            const start = i;
            i += 1;
            while (i < lines.len) : (i += 1) {
                const x = lines[i];
                if (isBlank(x)) {
                    if (i + 1 < lines.len and std.mem.startsWith(u8, lines[i + 1], "  ")) {
                        try inner.append(a, "");
                        continue;
                    }
                    break;
                }
                if (std.mem.startsWith(u8, x, "  ")) {
                    // Only the indent of the content of the item goes: a
                    // deeper line keeps the rest, so a list in a list in
                    // the item is one level deeper again.
                    var k: usize = 0;
                    while (k < m.len and k < x.len and x[k] == ' ') k += 1;
                    try inner.append(a, x[k..]);
                    continue;
                }
                if (startsBlock(x)) break;
                try inner.append(a, x);
            }
            const kids = try parseLines(a, inner.items, first_line + start);
            try out.append(a, .{ .kind = .item, .line = first_line + start, .ordinal = m.ordinal, .children = kids });
            continue;
        }
        if (try tableAt(a, lines, i)) {
            const head = try splitRow(a, l);
            const delim = try splitRow(a, lines[i + 1]);
            const aligns = try a.alloc(Align, delim.len);
            for (delim, aligns) |c, *al| al.* = delimAlign(c).?;
            var rows: std.ArrayList([]const []Span) = .empty;
            var r = i;
            while (r < lines.len) : (r += 1) {
                if (r == i + 1) continue;
                if (r > i + 1 and (isBlank(lines[r]) or startsBlock(lines[r]) or std.mem.indexOfScalar(u8, lines[r], '|') == null)) break;
                const cells = if (r == i) head else try splitRow(a, lines[r]);
                const row = try a.alloc([]Span, head.len);
                for (row, 0..) |*cell, k| cell.* = try parseSpans(a, if (k < cells.len) cells[k] else "");
                try rows.append(a, row);
            }
            try out.append(a, .{ .kind = .table, .line = ln, .rows = rows.items, .aligns = aligns });
            i = r;
            continue;
        }
        if (std.mem.startsWith(u8, l, "![")) {
            if (std.mem.indexOf(u8, l, "](")) |mid| {
                if (std.mem.indexOfScalarPos(u8, l, mid, ')')) |close| {
                    const t = takeId(l[close + 1 ..]);
                    try out.append(a, .{ .kind = .figure, .line = ln, .spans = try parseSpans(a, l[2..mid]), .text = l[mid + 2 .. close], .id = t.id });
                    i += 1;
                    continue;
                }
            }
        }
        // A paragraph.
        var text: std.ArrayList(u8) = .empty;
        const start = i;
        while (i < lines.len and !isBlank(lines[i]) and (i == start or !(startsBlock(lines[i]) or try tableAt(a, lines, i)))) : (i += 1) {
            if (text.items.len > 0) try text.append(a, ' ');
            try text.appendSlice(a, std.mem.trim(u8, lines[i], " \t"));
        }
        try out.append(a, .{ .kind = .para, .line = first_line + start, .spans = try parseSpans(a, text.items) });
    }
    return out.toOwnedSlice(a);
}

/// Reads the spans of the text of one paragraph.
pub fn parseSpans(a: std.mem.Allocator, s: []const u8) Error![]Span {
    var p: SpanParser = .{ .a = a, .src = s };
    try p.run(s, "", .{});
    try p.flush();
    return p.out.toOwnedSlice(a);
}

const SpanParser = struct {
    a: std.mem.Allocator,
    src: []const u8,
    out: std.ArrayList(Span) = .empty,
    buf: std.ArrayList(u8) = .empty,
    style: Style = .{},
    link: []const u8 = "",
    /// The last character of the text, for the quotes.
    last: u8 = ' ',

    fn flush(p: *SpanParser) Error!void {
        if (p.buf.items.len == 0) return;
        try p.out.append(p.a, .{ .text = try p.a.dupe(u8, p.buf.items), .style = p.style, .link = p.link });
        p.buf.clearRetainingCapacity();
    }

    fn put(p: *SpanParser, s: []const u8) Error!void {
        try p.buf.appendSlice(p.a, s);
        if (s.len > 0) p.last = s[s.len - 1];
    }

    /// Applies the HTML tag `t`.
    fn tag(p: *SpanParser, t: Tag) Error!void {
        const on = !t.close;
        if (eqlAny(t.name, &.{"kbd"})) {
            p.style.kbd = on;
        } else if (eqlAny(t.name, &.{"sup"})) {
            p.style.sup = on;
        } else if (eqlAny(t.name, &.{"sub"})) {
            p.style.sub = on;
        } else if (eqlAny(t.name, &.{"code"})) {
            p.style.code = on;
        } else if (eqlAny(t.name, &.{ "em", "i" })) {
            p.style.em = on;
        } else if (eqlAny(t.name, &.{ "strong", "b" })) {
            p.style.strong = on;
        } else if (eqlAny(t.name, &.{"br"})) {
            try p.out.append(p.a, .{ .kind = .brk, .text = "" });
            p.last = ' ';
        } else if (!t.close) {
            try p.out.append(p.a, .{ .kind = .tag, .text = t.name });
        }
    }

    fn run(p: *SpanParser, s: []const u8, link: []const u8, base: Style) Error!void {
        _ = base;
        _ = link;
        var i: usize = 0;
        while (i < s.len) {
            const c = s[i];
            switch (c) {
                '\\' => {
                    if (i + 1 < s.len) {
                        try p.put(s[i + 1 .. i + 2]);
                        i += 2;
                    } else i += 1;
                },
                '`' => {
                    var n: usize = 0;
                    while (i + n < s.len and s[i + n] == '`') n += 1;
                    const fence = s[i .. i + n];
                    if (std.mem.indexOfPos(u8, s, i + n, fence)) |end| {
                        try p.flush();
                        var code = s[i + n .. end];
                        if (code.len > 1 and code[0] == ' ' and code[code.len - 1] == ' ') code = code[1 .. code.len - 1];
                        var st = p.style;
                        st.code = true;
                        try p.out.append(p.a, .{ .text = code, .style = st, .link = p.link });
                        p.last = 'x';
                        i = end + n;
                    } else {
                        try p.put(fence);
                        i += n;
                    }
                },
                '*', '_' => {
                    const double = i + 1 < s.len and s[i + 1] == c;
                    const prev: u8 = if (i > 0) s[i - 1] else ' ';
                    const next: u8 = if (i + @as(usize, if (double) 2 else 1) < s.len) s[i + @as(usize, if (double) 2 else 1)] else ' ';
                    // `_` inside a word is a letter (snake_case names).
                    if (c == '_' and std.ascii.isAlphanumeric(prev) and std.ascii.isAlphanumeric(next)) {
                        try p.put("_");
                        i += 1;
                        continue;
                    }
                    const opens = next != ' ';
                    const closes = prev != ' ';
                    try p.flush();
                    if (double) {
                        if (p.style.strong and closes) p.style.strong = false else if (opens) p.style.strong = true else try p.put(s[i .. i + 2]);
                        i += 2;
                    } else {
                        if (p.style.em and closes) p.style.em = false else if (opens) p.style.em = true else try p.put(s[i .. i + 1]);
                        i += 1;
                    }
                },
                '[' => {
                    const close = matchBracket(s, i) orelse {
                        try p.put("[");
                        i += 1;
                        continue;
                    };
                    if (close + 1 < s.len and s[close + 1] == '(') {
                        if (std.mem.indexOfScalarPos(u8, s, close + 2, ')')) |end| {
                            const target = s[close + 2 .. end];
                            const inner = s[i + 1 .. close];
                            try p.flush();
                            if (inner.len == 0 and target.len > 1 and target[0] == '#') {
                                try p.out.append(p.a, .{ .kind = .xref, .text = "", .style = p.style, .link = target });
                                p.last = 'x';
                            } else {
                                const saved = p.link;
                                p.link = target;
                                try p.run(inner, target, p.style);
                                try p.flush();
                                p.link = saved;
                            }
                            i = end + 1;
                            continue;
                        }
                    }
                    try p.put("[");
                    i += 1;
                },
                '<' => {
                    if (htmlTag(s[i..])) |t| {
                        try p.flush();
                        try p.tag(t);
                        i += t.len;
                        continue;
                    }
                    try p.put("<");
                    i += 1;
                },
                '{' => {
                    if (i + 1 < s.len and s[i + 1] == '^') {
                        if (std.mem.indexOfScalarPos(u8, s, i, '}')) |end| {
                            try p.flush();
                            try p.out.append(p.a, .{ .kind = .index, .text = s[i + 2 .. end] });
                            i = end + 1;
                            continue;
                        }
                    }
                    try p.put("{");
                    i += 1;
                },
                '"' => {
                    try p.put(if (opensQuote(p.last)) "\u{201c}" else "\u{201d}");
                    p.last = '"';
                    i += 1;
                },
                '\'' => {
                    try p.put(if (opensQuote(p.last)) "\u{2018}" else "\u{2019}");
                    p.last = '\'';
                    i += 1;
                },
                '-' => {
                    if (i + 1 < s.len and s[i + 1] == '-') {
                        try p.put("\u{2013}");
                        i += 2;
                    } else {
                        try p.put("-");
                        i += 1;
                    }
                },
                else => {
                    try p.buf.append(p.a, c);
                    p.last = c;
                    i += 1;
                },
            }
        }
    }
};

fn eqlAny(name: []const u8, list: []const []const u8) bool {
    for (list) |x| if (std.ascii.eqlIgnoreCase(name, x)) return true;
    return false;
}

const Tag = struct { name: []const u8, close: bool, len: usize };

/// The names of the elements of HTML that a tag of a page can have.
const html_names = [_][]const u8{
    "a",       "abbr",    "b",          "bdi",    "bdo",    "br",         "cite",    "code",  "data",  "del",
    "dfn",     "em",      "i",          "img",    "ins",    "kbd",        "mark",    "q",     "s",     "samp",
    "small",   "span",    "strong",     "sub",    "sup",    "time",       "u",       "var",   "wbr",   "font",
    "details", "summary", "div",        "p",      "table",  "tr",         "td",      "th",    "ul",    "ol",
    "li",      "dl",      "dt",         "dd",     "figure", "figcaption", "section", "aside", "nav",   "picture",
    "source",  "video",   "audio",      "iframe", "script", "style",      "button",  "input", "label", "svg",
    "center",  "tt",      "strike",     "big",    "hr",     "h1",         "h2",      "h3",    "h4",    "h5",
    "h6",      "pre",     "blockquote",
};

/// The HTML tag at the start of `s`, such as `<kbd>`, `</sup>`, `<br/>`,
/// or `<a href="x">`: a known name, then attributes on the same line.
fn htmlTag(s: []const u8) ?Tag {
    if (s.len < 3 or s[0] != '<') return null;
    var i: usize = 1;
    const close = s[i] == '/';
    if (close) i += 1;
    const start = i;
    while (i < s.len and std.ascii.isAlphanumeric(s[i])) i += 1;
    const name = s[start..i];
    if (name.len == 0 or !std.ascii.isAlphabetic(name[0])) return null;
    if (!eqlAny(name, &html_names)) return null;
    if (i >= s.len) return null;
    if (s[i] != '>' and s[i] != ' ' and s[i] != '/') return null;
    var quote: u8 = 0;
    while (i < s.len) : (i += 1) {
        const ch = s[i];
        if (ch == '\n') return null;
        if (quote != 0) {
            if (ch == quote) quote = 0;
        } else if (ch == '"' or ch == '\'') {
            quote = ch;
        } else if (ch == '>') {
            return .{ .name = name, .close = close, .len = i + 1 };
        }
    }
    return null;
}

fn opensQuote(last: u8) bool {
    return last == ' ' or last == '(' or last == '[' or last == '\u{0}' or last == '-';
}

fn matchBracket(s: []const u8, open: usize) ?usize {
    var depth: usize = 0;
    var i = open;
    while (i < s.len) : (i += 1) {
        switch (s[i]) {
            '\\' => i += 1,
            '[' => depth += 1,
            ']' => {
                depth -= 1;
                if (depth == 0) return i;
            },
            '`' => {
                const end = std.mem.indexOfScalarPos(u8, s, i + 1, '`') orelse return null;
                i = end;
            },
            else => {},
        }
    }
    return null;
}

test "md: blocks and spans" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\# Title {#ch:t}
        \\
        \\Some *em* and `code` and a [link](https://x.org) "quoted".
        \\
        \\```sh run
        \\$ echo hi
        \\hi
        \\```
        \\
        \\> [!NOTE]
        \\> A note {^term}.
        \\
        \\- one
        \\- two [](#ch:t)
    ;
    const b = try parse(a, src);
    try std.testing.expectEqual(@as(usize, 6), b.len);
    try std.testing.expectEqualStrings("ch:t", b[0].id);
    try std.testing.expect(b[2].run);
    try std.testing.expectEqualStrings("NOTE", b[3].aside);
    try std.testing.expectEqual(.xref, b[5].children[0].spans[1].kind);
}

test "md: a table with alignment, an escaped bar, and short rows" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\Text before
        \\| Name | Count | Note |
        \\| :--- | ---: | :-: |
        \\| `a\|b` | 1 | *x* |
        \\| c | 2 |
        \\| d | 3 | y | extra |
        \\
        \\After.
    ;
    const b = try parse(a, src);
    try std.testing.expectEqual(@as(usize, 3), b.len);
    try std.testing.expectEqual(Kind.para, b[0].kind);
    const t = b[1];
    try std.testing.expectEqual(Kind.table, t.kind);
    try std.testing.expectEqual(@as(usize, 2), t.line);
    try std.testing.expectEqualSlices(Align, &.{ .left, .right, .center }, t.aligns);
    try std.testing.expectEqual(@as(usize, 4), t.rows.len);
    for (t.rows) |row| try std.testing.expectEqual(@as(usize, 3), row.len);
    try std.testing.expectEqualStrings("a|b", t.rows[1][0][0].text);
    try std.testing.expect(t.rows[1][0][0].style.code);
    try std.testing.expectEqual(@as(usize, 0), t.rows[2][2].len);
    try std.testing.expectEqualStrings("y", t.rows[3][2][0].text);
    // A block start ends the table, also with a bar in it.
    const h = try parse(a, "| a |\n| - |\n| b |\n# c | d");
    try std.testing.expectEqual(@as(usize, 2), h.len);
    try std.testing.expectEqual(Kind.heading, h[1].kind);
    // A bar in a paragraph with no delimiter row is text.
    const p = try parse(a, "a | b\nc | d");
    try std.testing.expectEqual(@as(usize, 1), p.len);
    try std.testing.expectEqual(Kind.para, p[0].kind);
}

test "md: a list in a list in a list keeps each level (#1597)" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\- top
        \\  - nested one
        \\  - nested two
        \\    1. deeper
        \\    2. deeper too
        \\- back
    ;
    const b = try parse(a, src);
    try std.testing.expectEqual(@as(usize, 2), b.len);
    // top: its paragraph, then the two nested items.
    const top = b[0].children;
    try std.testing.expectEqual(@as(usize, 3), top.len);
    try std.testing.expectEqual(Kind.item, top[2].kind);
    // nested two: its paragraph, then the two ordered items.
    const two = top[2].children;
    try std.testing.expectEqual(@as(usize, 3), two.len);
    try std.testing.expectEqual(@as(u32, 1), two[1].ordinal);
    try std.testing.expectEqual(@as(u32, 2), two[2].ordinal);
}

test "md: inline HTML: kbd, sup, sub, br, the tags of spans, and other tags (#1598)" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const sp = try parseSpans(a, "Press <kbd>Ctrl</kbd>+<kbd>K</kbd>, x<sup>2</sup> H<sub>2</sub>O<br/>next <span class=\"z\">kept</span> a < b and Vec<T>.");
    var kbd: usize = 0;
    var sup = false;
    var sub = false;
    var brk = false;
    var tag: []const u8 = "";
    var text: std.ArrayList(u8) = .empty;
    for (sp) |x| {
        if (x.style.kbd) kbd += 1;
        if (x.style.sup) sup = std.mem.eql(u8, x.text, "2");
        if (x.style.sub) sub = std.mem.eql(u8, x.text, "2");
        if (x.kind == .brk) brk = true;
        if (x.kind == .tag) tag = x.text;
        if (x.kind == .text) try text.appendSlice(a, x.text);
    }
    try std.testing.expectEqual(@as(usize, 2), kbd);
    try std.testing.expect(sup and sub and brk);
    try std.testing.expectEqualStrings("span", tag);
    try std.testing.expectEqualStrings("Press Ctrl+K, x2 H2Onext kept a < b and Vec<T>.", text.items);
}
