//! The HTML of a list of Markdown events, in the form of the reference
//! implementation of CommonMark, so the output of the spec examples
//! matches byte for byte. A block tag starts on a new line (`cr` writes a
//! line feed when the output does not end with one). The paragraphs of an
//! item of a tight list have no `<p>`. In the alt text of an image, only
//! the text of the events inside goes out.
//!
//! Text escapes `&`, `<`, `>`, and `"`. A URL keeps the bytes that are
//! safe in an `href` and percent-encodes the others; `&` and `'` become
//! character references. With the option `html escape`, raw HTML goes out
//! as text. With the GFM tag filter, `<` of the tags `title`, `textarea`,
//! `style`, `xmp`, `iframe`, `noembed`, `noframes`, `script`, and
//! `plaintext` in raw HTML becomes `&lt;`.
//!
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const markdown = @import("markdown.zig");

const Allocator = std.mem.Allocator;
const Event = markdown.Event;

const Frame = struct { kind: markdown.Kind, tight: bool };

const R = struct {
    a: Allocator,
    out: *std.ArrayList(u8),
    opts: markdown.Options,
    stack: std.ArrayList(Frame) = .empty,
    /// The depth of images: inside one, only text goes out.
    alt: usize = 0,
    /// The title of the image whose alt text goes out.
    pending_title: []const u8 = "",

    fn w(r: *R, s: []const u8) !void {
        try r.out.appendSlice(r.a, s);
    }

    fn cr(r: *R) !void {
        const o = r.out.items;
        if (o.len > 0 and o[o.len - 1] != '\n') try r.out.append(r.a, '\n');
    }

    fn esc(r: *R, s: []const u8) !void {
        var start: usize = 0;
        for (s, 0..) |c, i| {
            const rep: []const u8 = switch (c) {
                '&' => "&amp;",
                '<' => "&lt;",
                '>' => "&gt;",
                '"' => "&quot;",
                else => continue,
            };
            try r.w(s[start..i]);
            try r.w(rep);
            start = i + 1;
        }
        try r.w(s[start..]);
    }

    fn href(r: *R, s: []const u8) !void {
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

    fn event(r: *R, e: Event) !void {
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
                .text, .code => try r.esc(e.text),
                .softbreak, .hardbreak => try r.w("\n"),
                else => {},
            }
            return;
        }
        switch (e.kind) {
            .document => {},
            .quote => if (e.exit) {
                _ = r.stack.pop();
                try r.cr();
                try r.w("</blockquote>\n");
            } else {
                try r.stack.append(r.a, .{ .kind = .quote, .tight = false });
                try r.cr();
                try r.w("<blockquote>\n");
            },
            .list => if (e.exit) {
                _ = r.stack.pop();
                try r.cr();
                try r.w(if (e.flags & markdown.ordered != 0) "</ol>\n" else "</ul>\n");
            } else {
                try r.stack.append(r.a, .{ .kind = .list, .tight = e.flags & markdown.tight != 0 });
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
                try r.stack.append(r.a, .{ .kind = .item, .tight = t });
                try r.cr();
                try r.w("<li>");
                if (e.n == 1) try r.w("<input disabled=\"\" type=\"checkbox\"> ");
                if (e.n == 2) try r.w("<input checked=\"\" disabled=\"\" type=\"checkbox\"> ");
            },
            .paragraph => {
                if (r.inTightItem()) return;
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
                    try r.w(try std.fmt.bufPrint(&buf, "<h{d}>", .{e.n}));
                }
            },
            .code_block => if (!e.exit) {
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
                try r.esc(e.text);
                try r.w("</code></pre>\n");
            },
            .html_block => if (!e.exit) {
                try r.cr();
                try r.raw(e.text);
                try r.cr();
            },
            .rule => if (!e.exit) {
                try r.cr();
                try r.w("<hr />\n");
            },
            .table => {
                try r.cr();
                try r.w(if (e.exit) "</table>\n" else "<table>\n");
            },
            .table_head => try r.w(if (e.exit) "</thead>\n" else "<thead>\n"),
            .table_body => try r.w(if (e.exit) "</tbody>\n" else "<tbody>\n"),
            .row => try r.w(if (e.exit) "</tr>\n" else "<tr>\n"),
            .cell => {
                const tag = if (e.flags & markdown.head_cell != 0) "th" else "td";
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
            .text => try r.esc(e.text),
            .softbreak => try r.w("\n"),
            .hardbreak => try r.w("<br />\n"),
            .code => {
                try r.w("<code>");
                try r.esc(e.text);
                try r.w("</code>");
            },
            .html => try r.raw(e.text),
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

/// Appends the HTML of `events` to `out`.
pub fn render(a: Allocator, out: *std.ArrayList(u8), events: []const Event, opts: markdown.Options) !void {
    var r: R = .{ .a = a, .out = out, .opts = opts };
    defer r.stack.deinit(a);
    for (events) |e| try r.event(e);
}
