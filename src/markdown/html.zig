//! The HTML of a list of Markdown events, in the form of the reference
//! implementation of CommonMark, so the output of the spec examples
//! matches byte for byte. A block tag starts on a new line (`cr` writes a
//! line feed when the output does not end with one). The paragraphs of an
//! item of a tight list have no `<p>`. In the alt text of an image, only
//! the text of the events inside goes out. The head row of a table goes
//! in `<thead>`, and the other rows in `<tbody>`.
//!
//! Text escapes `&`, `<`, `>`, and `"`. A URL keeps the bytes that are
//! safe in an `href` and percent-encodes the others; `&` and `'` become
//! character references. With the option `html escape`, raw HTML goes out
//! as text. With the GFM tag filter, `<` of the tags `title`, `textarea`,
//! `style`, `xmp`, `iframe`, `noembed`, `noframes`, `script`, and
//! `plaintext` in raw HTML becomes `&lt;`.
//!
//! With the option `ids`, each heading gets an `id`: the slug of its text
//! as the docs site makes it (Flight Manual), with `-1`, `-2`,
//! ... after a slug that came before. The hooks of an embedder can
//! replace the HTML of a fenced code block, the URL of a link or an
//! image, and the id of a heading.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const bytescan = @import("bytescan");
const markdown = @import("markdown.zig");
const ucd = @import("../ucd.zig");

const Allocator = std.mem.Allocator;
const Event = markdown.Event;

/// The hooks of an embedder. An error of a hook stops the render.
pub const Hooks = struct {
    ctx: *anyopaque,
    /// The info string and the text of a fenced code block. A result
    /// other than null or empty replaces the HTML of the block.
    fence: ?*const fn (ctx: *anyopaque, info: []const u8, text: []const u8) anyerror!?[]const u8 = null,
    /// The URL of a link or an image; the result is the URL to write.
    link: ?*const fn (ctx: *anyopaque, url: []const u8) anyerror![]const u8 = null,
    /// The level, the text, and the id of a heading; the result is the
    /// id to write.
    heading: ?*const fn (ctx: *anyopaque, level: u32, text: []const u8, id: []const u8) anyerror![]const u8 = null,
};

const Frame = struct { kind: markdown.Kind, tight: bool };

const R = struct {
    a: Allocator,
    /// The stack, the slugs, and the ids.
    tmp: Allocator,
    out: *std.ArrayList(u8),
    opts: markdown.Options,
    hooks: ?Hooks,
    stack: std.ArrayList(Frame) = .empty,
    /// The depth of images: inside one, only text goes out.
    alt: usize = 0,
    /// The title of the image whose alt text goes out.
    pending_title: []const u8 = "",
    /// How a text event goes out in a code block, a code span, or HTML.
    literal: enum { none, escape, raw } = .none,
    in_body: bool = false,
    slugs: Slugs = .{},

    fn w(r: *R, s: []const u8) !void {
        try r.out.appendSlice(r.a, s);
    }

    fn cr(r: *R) !void {
        const o = r.out.items;
        if (o.len > 0 and o[o.len - 1] != '\n') try r.out.append(r.a, '\n');
    }

    fn esc(r: *R, s: []const u8) !void {
        var start: usize = 0;
        while (true) {
            const i = bytescan.find(comptime bytescan.Set.of("&<>\""), s, start);
            if (i == s.len) break;
            try r.w(s[start..i]);
            try r.w(switch (s[i]) {
                '&' => "&amp;",
                '<' => "&lt;",
                '>' => "&gt;",
                else => "&quot;",
            });
            start = i + 1;
        }
        try r.w(s[start..]);
    }

    fn href(r: *R, s0: []const u8) !void {
        var s = s0;
        if (r.hooks) |h| {
            if (h.link) |f| s = try f(h.ctx, s0);
        }
        const hex = "0123456789ABCDEF";
        for (s) |c| {
            if (std.ascii.isAlphanumeric(c) or std.mem.indexOfScalar(u8, "-_.!~*()%#@?=;:/,+$", c) != null) {
                try r.out.append(r.a, c);
            } else if (c == '&') {
                try r.w("&amp;");
            } else if (c == '\'') {
                try r.w("&#x27;");
            } else {
                try r.w(&.{ '%', hex[c >> 4], hex[c & 15] });
            }
        }
    }

    fn raw(r: *R, s: []const u8) !void {
        if (r.opts.html == .escape) return r.esc(s);
        if (!r.opts.gfm.tagfilter) return r.w(s);
        var start: usize = 0;
        var i: usize = 0;
        while (std.mem.indexOfScalarPos(u8, s, i, '<')) |lt| {
            i = lt + 1;
            if (filtered(s, lt)) {
                try r.w(s[start..lt]);
                try r.w("&lt;");
                start = lt + 1;
            }
        }
        try r.w(s[start..]);
    }

    fn inTightItem(r: *const R) bool {
        const st = r.stack.items;
        if (st.len == 0 or st[st.len - 1].kind != .item) return false;
        return st[st.len - 1].tight;
    }

    fn listTight(r: *const R) bool {
        var k = r.stack.items.len;
        while (k > 0) : (k -= 1) {
            const f = r.stack.items[k - 1];
            if (f.kind == .list) return f.tight;
        }
        return false;
    }

    /// The id of the heading that starts at `events[i]`.
    fn headingId(r: *R, events: []const Event, i: usize) ![]const u8 {
        const text = try headingText(r.tmp, events, i);
        const id = try r.slugs.next(r.tmp, text);
        if (r.hooks) |h| {
            if (h.heading) |f| return f(h.ctx, events[i].n, text, id);
        }
        return id;
    }

    /// Writes the event `events[i]` and gives the index of the next one.
    fn event(r: *R, events: []const Event, i: usize) !usize {
        const e = events[i];
        if (r.alt > 0) {
            switch (e.kind) {
                .image => {
                    if (e.exit) {
                        r.alt -= 1;
                        if (r.alt == 0) {
                            try r.w("\"");
                            if (r.pending_title.len > 0) {
                                try r.w(" title=\"");
                                try r.esc(r.pending_title);
                                try r.w("\"");
                            }
                            try r.w(" />");
                        }
                    } else r.alt += 1;
                },
                .text => try r.esc(e.text),
                .softbreak, .hardbreak => try r.w("\n"),
                else => {},
            }
            return i + 1;
        }
        switch (e.kind) {
            .document => {},
            .quote => if (e.exit) {
                _ = r.stack.pop();
                try r.cr();
                try r.w("</blockquote>\n");
            } else {
                try r.stack.append(r.tmp, .{ .kind = .quote, .tight = false });
                try r.cr();
                try r.w("<blockquote>\n");
            },
            .list => if (e.exit) {
                _ = r.stack.pop();
                try r.cr();
                try r.w(if (e.flags & markdown.ordered != 0) "</ol>\n" else "</ul>\n");
            } else {
                try r.stack.append(r.tmp, .{ .kind = .list, .tight = e.flags & markdown.tight != 0 });
                try r.cr();
                if (e.flags & markdown.ordered != 0) {
                    if (e.n != 1) {
                        var buf: [32]u8 = undefined;
                        try r.w(try std.fmt.bufPrint(&buf, "<ol start=\"{d}\">\n", .{e.n}));
                    } else try r.w("<ol>\n");
                } else try r.w("<ul>\n");
            },
            .item => if (e.exit) {
                _ = r.stack.pop();
                try r.w("</li>\n");
            } else {
                const t = r.listTight();
                try r.stack.append(r.tmp, .{ .kind = .item, .tight = t });
                try r.cr();
                try r.w("<li>");
            },
            .task => if (!e.exit) {
                try r.w(if (e.n == 2) "<input checked=\"\" disabled=\"\" type=\"checkbox\"> " else "<input disabled=\"\" type=\"checkbox\"> ");
            },
            .paragraph => {
                if (r.inTightItem()) return i + 1;
                if (e.exit) {
                    try r.w("</p>\n");
                } else {
                    try r.cr();
                    try r.w("<p>");
                }
            },
            .heading => {
                var buf: [8]u8 = undefined;
                if (e.exit) {
                    try r.w(try std.fmt.bufPrint(&buf, "</h{d}>\n", .{e.n}));
                } else {
                    try r.cr();
                    try r.w(try std.fmt.bufPrint(&buf, "<h{d}", .{e.n}));
                    const hook = if (r.hooks) |h| h.heading != null else false;
                    if (r.opts.ids or hook) {
                        try r.w(" id=\"");
                        try r.esc(try r.headingId(events, i));
                        try r.w("\"");
                    }
                    try r.w(">");
                }
            },
            .code_block => if (e.exit) {
                r.literal = .none;
                try r.w("</code></pre>\n");
            } else {
                const has_text = i + 1 < events.len and events[i + 1].kind == .text;
                if (e.flags & markdown.fenced != 0) {
                    if (r.hooks) |h| {
                        if (h.fence) |f| {
                            const body = if (has_text) events[i + 1].text else "";
                            if (try f(h.ctx, e.url, body)) |out| {
                                if (out.len > 0) {
                                    try r.cr();
                                    try r.w(out);
                                    try r.cr();
                                    // Skip the text and the exit.
                                    return i + if (has_text) @as(usize, 3) else 2;
                                }
                            }
                        }
                    }
                }
                try r.cr();
                try r.w("<pre><code");
                if (e.url.len > 0) {
                    var end: usize = 0;
                    while (end < e.url.len and e.url[end] != ' ' and e.url[end] != '\t') end += 1;
                    try r.w(" class=\"language-");
                    try r.esc(e.url[0..end]);
                    try r.w("\"");
                }
                try r.w(">");
                r.literal = .escape;
            },
            .html_block => if (e.exit) {
                r.literal = .none;
                try r.cr();
            } else {
                try r.cr();
                r.literal = .raw;
            },
            .rule => if (!e.exit) {
                try r.cr();
                try r.w("<hr />\n");
            },
            .table => if (e.exit) {
                if (r.in_body) try r.w("</tbody>\n");
                r.in_body = false;
                try r.w("</table>\n");
            } else {
                try r.cr();
                try r.w("<table>\n");
            },
            .row => {
                const is_head = e.flags & markdown.head != 0;
                if (e.exit) {
                    try r.w(if (is_head) "</tr>\n</thead>\n" else "</tr>\n");
                } else {
                    if (is_head) {
                        try r.w("<thead>\n");
                    } else if (!r.in_body) {
                        try r.w("<tbody>\n");
                        r.in_body = true;
                    }
                    try r.w("<tr>\n");
                }
            },
            .cell => {
                const tag = if (e.flags & markdown.head != 0) "th" else "td";
                if (e.exit) {
                    try r.w("</");
                    try r.w(tag);
                    try r.w(">\n");
                } else {
                    try r.w("<");
                    try r.w(tag);
                    switch (e.n) {
                        1 => try r.w(" align=\"left\""),
                        2 => try r.w(" align=\"center\""),
                        3 => try r.w(" align=\"right\""),
                        else => {},
                    }
                    try r.w(">");
                }
            },
            .text => switch (r.literal) {
                .raw => try r.raw(e.text),
                else => try r.esc(e.text),
            },
            .softbreak => try r.w("\n"),
            .hardbreak => try r.w("<br />\n"),
            .code => if (e.exit) {
                r.literal = .none;
                try r.w("</code>");
            } else {
                r.literal = .escape;
                try r.w("<code>");
            },
            .html => r.literal = if (e.exit) .none else .raw,
            .emphasis => try r.w(if (e.exit) "</em>" else "<em>"),
            .strong => try r.w(if (e.exit) "</strong>" else "<strong>"),
            .strike => try r.w(if (e.exit) "</del>" else "<del>"),
            .link => if (e.exit) try r.w("</a>") else {
                try r.w("<a href=\"");
                try r.href(e.url);
                try r.w("\"");
                if (e.title.len > 0) {
                    try r.w(" title=\"");
                    try r.esc(e.title);
                    try r.w("\"");
                }
                try r.w(">");
            },
            .image => if (!e.exit) {
                try r.w("<img src=\"");
                try r.href(e.url);
                try r.w("\" alt=\"");
                r.alt = 1;
                r.pending_title = e.title;
            },
        }
        return i + 1;
    }
};

/// True when the `<` at `s[i]` starts a tag of the GFM tag filter.
fn filtered(s: []const u8, i: usize) bool {
    var j = i + 1;
    if (j < s.len and s[j] == '/') j += 1;
    const names = [_][]const u8{ "title", "textarea", "style", "xmp", "iframe", "noembed", "noframes", "script", "plaintext" };
    for (names) |n| {
        if (j + n.len <= s.len and std.ascii.eqlIgnoreCase(s[j .. j + n.len], n)) {
            const k = j + n.len;
            if (k >= s.len) return true;
            switch (s[k]) {
                ' ', '\t', '\n', '>' => return true,
                '/' => return k + 1 < s.len and s[k + 1] == '>',
                else => {},
            }
        }
    }
    return false;
}

/// The text of the heading that starts at `events[i]`, as the docs site
/// takes it for a slug: the text and the code spans, without the alt
/// text of an image and without raw HTML.
pub fn headingText(a: Allocator, events: []const Event, i: usize) ![]const u8 {
    var text: std.ArrayList(u8) = .empty;
    var images: usize = 0;
    var in_html = false;
    var k = i + 1;
    while (k < events.len and !(events[k].kind == .heading and events[k].exit)) : (k += 1) {
        const e = events[k];
        switch (e.kind) {
            .image => {
                if (e.exit) images -= 1 else images += 1;
            },
            .html => in_html = !e.exit,
            .text => if (images == 0 and !in_html) try text.appendSlice(a, e.text),
            else => {},
        }
    }
    return text.items;
}

/// The ids of the headings of one document: the slug of the text, with
/// `-1`, `-2`, ... after a slug that came before.
pub const Slugs = struct {
    seen: std.StringHashMapUnmanaged(u32) = .empty,

    pub fn next(s: *Slugs, a: Allocator, text: []const u8) ![]const u8 {
        const base = try slug(a, text);
        const gop = try s.seen.getOrPut(a, base);
        if (!gop.found_existing) gop.value_ptr.* = 0;
        const n = gop.value_ptr.*;
        gop.value_ptr.* += 1;
        return if (n == 0) base else try std.fmt.allocPrint(a, "{s}-{d}", .{ base, n });
    }
};

/// The slug of the text of a heading, as the docs site makes it:
/// lower case, only word characters, `-`, and spaces, trimmed, and each
/// run of spaces as one `-`.
pub fn slug(a: Allocator, text: []const u8) ![]const u8 {
    var kept: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < text.len) {
        const r = ucd.next(text, i);
        i += r.len;
        const c = ucd.toLower(r.cp);
        if (c == '-' or c == ' ' or ucd.isWordChar(c)) try ucd.appendCp(a, &kept, c);
    }
    const t = std.mem.trim(u8, kept.items, " ");
    var out: std.ArrayList(u8) = .empty;
    var k: usize = 0;
    while (k < t.len) : (k += 1) {
        if (t[k] == ' ') {
            while (k + 1 < t.len and t[k + 1] == ' ') k += 1;
            try out.append(a, '-');
        } else try out.append(a, t[k]);
    }
    return out.items;
}

/// Appends the HTML of `events` to `out`.
pub fn render(a: Allocator, out: *std.ArrayList(u8), events: []const Event, opts: markdown.Options, hooks: ?Hooks) !void {
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    var r: R = .{ .a = a, .tmp = arena.allocator(), .out = out, .opts = opts, .hooks = hooks };
    var i: usize = 0;
    while (i < events.len) i = try r.event(events, i);
}
