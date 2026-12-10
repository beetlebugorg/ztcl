//! Our own examples of the Markdown reader. They run offline in `zig
//! build test`; the spec examples run with tools/test/markdown-spec.tcl. Each
//! case gives the Markdown, the options, and the HTML that it must give.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const markdown = @import("markdown.zig");

const cm: markdown.Options = .{ .gfm = markdown.Gfm.none, .html = .keep };
const gfm: markdown.Options = .{ .html = .keep };

fn check(src: []const u8, opts: markdown.Options, want: []const u8) !void {
    const got = try markdown.toHtml(std.testing.allocator, src, opts);
    defer std.testing.allocator.free(got);
    try std.testing.expectEqualStrings(want, got);
}

test "markdown: headings and paragraphs" {
    try check("# Launch notes\n\nThe pad is clear.\nFuel is green.\n", cm, "<h1>Launch notes</h1>\n<p>The pad is clear.\nFuel is green.</p>\n");
    try check("Status\n------\n", cm, "<h2>Status</h2>\n");
    try check("## Closed ##   \n", cm, "<h2>Closed</h2>\n");
    try check("####### seven\n", cm, "<p>####### seven</p>\n");
}

test "markdown: emphasis and code" {
    try check("*soft* and **firm** and ***both***\n", cm, "<p><em>soft</em> and <strong>firm</strong> and <em><strong>both</strong></em></p>\n");
    try check("snake_case_name stays\n", cm, "<p>snake_case_name stays</p>\n");
    try check("run `zig build` now\n", cm, "<p>run <code>zig build</code> now</p>\n");
    try check("`` a ` b ``\n", cm, "<p><code>a ` b</code></p>\n");
    try check("tail  \nnext\\\nlast\n", cm, "<p>tail<br />\nnext<br />\nlast</p>\n");
}

test "markdown: links and images" {
    try check("[docs](/guide \"The guide\")\n", cm, "<p><a href=\"/guide\" title=\"The guide\">docs</a></p>\n");
    try check("[home][h]\n\n[h]: https://example.org/a b\n", cm, "<p>[home][h]</p>\n<p>[h]: https://example.org/a b</p>\n");
    try check("[home][h]\n\n[H]: <https://example.org/a b>\n", cm, "<p><a href=\"https://example.org/a%20b\">home</a></p>\n");
    try check("![a *bold* cat](cat.png \"Cat\")\n", cm, "<p><img src=\"cat.png\" alt=\"a bold cat\" title=\"Cat\" /></p>\n");
    try check("<https://ztcl.dev/x?y=1&z=2>\n", cm, "<p><a href=\"https://ztcl.dev/x?y=1&amp;z=2\">https://ztcl.dev/x?y=1&amp;z=2</a></p>\n");
    try check("[outer [inner](/i)](/o)\n", cm, "<p>[outer <a href=\"/i\">inner</a>](/o)</p>\n");
}

test "markdown: lists" {
    try check("- one\n- two\n", cm, "<ul>\n<li>one</li>\n<li>two</li>\n</ul>\n");
    try check("3. three\n\n4. four\n", cm, "<ol start=\"3\">\n<li>\n<p>three</p>\n</li>\n<li>\n<p>four</p>\n</li>\n</ol>\n");
    try check("- a\n  - b\n", cm, "<ul>\n<li>a\n<ul>\n<li>b</li>\n</ul>\n</li>\n</ul>\n");
    try check("- a\n+ b\n", cm, "<ul>\n<li>a</li>\n</ul>\n<ul>\n<li>b</li>\n</ul>\n");
}

test "markdown: quotes and code blocks" {
    try check("> said\nlazy\n", cm, "<blockquote>\n<p>said\nlazy</p>\n</blockquote>\n");
    try check("```tcl extra\nputs hi\n```\n", cm, "<pre><code class=\"language-tcl\">puts hi\n</code></pre>\n");
    try check("    indented\n\n    more\n", cm, "<pre><code>indented\n\nmore\n</code></pre>\n");
    try check("\tx\n", cm, "<pre><code>x\n</code></pre>\n");
    try check("---\n", cm, "<hr />\n");
}

test "markdown: html and escapes" {
    try check("<div>\n*raw*\n</div>\n", cm, "<div>\n*raw*\n</div>\n");
    try check("a <b>c</b> &amp; &copy; &#65; \\*\n", cm, "<p>a <b>c</b> &amp; © A *</p>\n");
    try check("a <b>c</b>\n", .{ .gfm = markdown.Gfm.none }, "<p>a &lt;b&gt;c&lt;/b&gt;</p>\n");
    try check("x\x00y\n", cm, "<p>x\u{FFFD}y</p>\n");
}

test "markdown: gfm" {
    try check("| a | b |\n|:--|--:|\n| 1 | 2 |\n", gfm, "<table>\n<thead>\n<tr>\n<th align=\"left\">a</th>\n<th align=\"right\">b</th>\n</tr>\n</thead>\n<tbody>\n<tr>\n<td align=\"left\">1</td>\n<td align=\"right\">2</td>\n</tr>\n</tbody>\n</table>\n");
    try check("- [ ] fuel\n- [x] oxygen\n", gfm, "<ul>\n<li><input disabled=\"\" type=\"checkbox\"> fuel</li>\n<li><input checked=\"\" disabled=\"\" type=\"checkbox\"> oxygen</li>\n</ul>\n");
    try check("~~gone~~ ~kept~\n", gfm, "<p><del>gone</del> <del>kept</del></p>\n");
    try check("see www.example.org/x.\n", gfm, "<p>see <a href=\"http://www.example.org/x\">www.example.org/x</a>.</p>\n");
    try check("mail crew@pad.example now\n", gfm, "<p>mail <a href=\"mailto:crew@pad.example\">crew@pad.example</a> now</p>\n");
    try check("<script>x</script>\n", gfm, "&lt;script>x&lt;/script>\n");
}

test "markdown: nesting limit" {
    var buf: [82]u8 = undefined;
    for (0..40) |k| @memcpy(buf[2 * k ..][0..2], "> ");
    @memcpy(buf[80..], "x\n");
    const deep: []const u8 = &buf;
    try std.testing.expectError(error.MarkdownNesting, markdown.toHtml(std.testing.allocator, deep, .{ .max_nesting = 32 }));
    const got = try markdown.toHtml(std.testing.allocator, deep, .{});
    defer std.testing.allocator.free(got);
    try std.testing.expect(std.mem.startsWith(u8, got, "<blockquote>\n<blockquote>"));
}
