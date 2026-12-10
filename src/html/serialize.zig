//! The serializer of the HTML parser: the HTML fragment serialization
//! algorithm of the HTML Living Standard, 13.3 "Serializing HTML
//! fragments" (docs/references/html.md), on the tree of tree.zig.
//!
//! `inner` writes the children of a node, as the algorithm does, and
//! `outer` writes the node and then its children. The tree has no shadow
//! roots and no custom elements, so this file has no steps for them.
//!
//! The walk keeps a list of frames on the heap, one for each open
//! element, and writes each node once: the time is linear in the size of
//! the tree, and a deep tree needs no deep call stack. The output is at
//! most 6 times the text of the tree (`"` as `&quot;` in an attribute)
//! plus the tags.
//!
//! As 13.3 warns, the output of a tree does not always parse back into
//! the same tree: a text node with `</script>` in a `script`, or a comment
//! with `-->`, can come from a change of the tree. The trees of the parser
//! have neither, but a parse of the output can still differ (13.3 gives
//! `<a><table><a>`).
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const bytescan = @import("bytescan");
const tree = @import("tree.zig");
const Allocator = std.mem.Allocator;
const Document = tree.Document;
const Id = tree.Id;
const Node = tree.Node;
const none = tree.none;

pub const Options = struct {
    /// The scripting flag of the document: with it, the text of a
    /// `noscript` element goes out as it is.
    scripting: bool = false,
    /// The local names of the HTML elements to leave out, each with its
    /// subtree.
    skip: ?*const std.StringHashMapUnmanaged(void) = null,
};

/// Writes the HTML of the children of `node` to `out`: the HTML fragment
/// serialization algorithm of 13.3.
pub fn inner(d: *const Document, gpa: Allocator, node: Id, opts: Options, out: *std.ArrayList(u8)) Allocator.Error!void {
    if (servesAsVoid(d.get(node))) return;
    try walk(d, gpa, firstChild(d, node), none, opts, out);
}

/// Writes the HTML of `node` itself and then of its children, as the
/// algorithm writes each child.
pub fn outer(d: *const Document, gpa: Allocator, node: Id, opts: Options, out: *std.ArrayList(u8)) Allocator.Error!void {
    const n = d.get(node);
    if (n.kind == .document or n.kind == .fragment) return inner(d, gpa, node, opts, out);
    try walk(d, gpa, node, n.next, opts, out);
}

/// Writes the nodes from `start` up to `stop` (a sibling of `start`, or
/// `none`), with their subtrees.
fn walk(d: *const Document, gpa: Allocator, start: Id, stop: Id, opts: Options, out: *std.ArrayList(u8)) Allocator.Error!void {
    // The next child to write at each level, and the element that the
    // level is the children of: its end tag goes out after them.
    const Frame = struct { next: Id, close: Id };
    var stack: std.ArrayList(Frame) = .empty;
    defer stack.deinit(gpa);
    try stack.append(gpa, .{ .next = start, .close = none });
    while (stack.items.len > 0) {
        const top = &stack.items[stack.items.len - 1];
        if (top.next == none or (stack.items.len == 1 and top.next == stop)) {
            const close = top.close;
            _ = stack.pop();
            if (close != none) try endTag(d.get(close), gpa, out);
            continue;
        }
        const id = top.next;
        const n = d.get(id);
        top.next = n.next;
        switch (n.kind) {
            .element => {
                if (skipped(n, opts)) continue;
                try startTag(n, gpa, out);
                if (servesAsVoid(n)) continue;
                try stack.append(gpa, .{ .next = firstChild(d, id), .close = id });
            },
            .text => {
                if (rawParent(d, n, opts)) {
                    try out.appendSlice(gpa, n.data.items);
                } else try escape(gpa, out, n.data.items, false);
            },
            .comment => {
                try out.appendSlice(gpa, "<!--");
                try out.appendSlice(gpa, n.data.items);
                try out.appendSlice(gpa, "-->");
            },
            .pi => {
                try out.appendSlice(gpa, "<?");
                try out.appendSlice(gpa, n.name);
                try out.append(gpa, ' ');
                try out.appendSlice(gpa, n.data.items);
                try out.appendSlice(gpa, "?>");
            },
            .doctype => {
                try out.appendSlice(gpa, "<!DOCTYPE ");
                try out.appendSlice(gpa, n.name);
                try out.append(gpa, '>');
            },
            // A document or a fragment is never a child.
            .document, .fragment => {},
        }
    }
}

/// The first child of a node, or of the template contents of a
/// `template` element, which the algorithm uses in its place.
pub fn firstChild(d: *const Document, id: Id) Id {
    const n = d.get(id);
    if (n.content != none) return d.get(n.content).first;
    return n.first;
}

fn skipped(n: *const Node, opts: Options) bool {
    const set = opts.skip orelse return false;
    return n.ns == .html and set.contains(n.name);
}

/// An element that serializes as void: a void element, or `basefont`,
/// `bgsound`, `frame`, `keygen`, or `param`.
pub fn servesAsVoid(n: *const Node) bool {
    if (n.kind != .element or n.ns != .html) return false;
    return switch (n.tag) {
        .area, .base, .br, .col, .embed, .hr, .img, .input, .link, .meta, .source, .track, .wbr, .basefont, .bgsound, .frame, .keygen, .param => true,
        else => false,
    };
}

/// A text node whose parent is a `style`, `script`, `xmp`, `iframe`,
/// `noembed`, `noframes`, or `plaintext` element, or a `noscript` element
/// with scripting: its data goes out as it is.
fn rawParent(d: *const Document, n: *const Node, opts: Options) bool {
    if (n.parent == none) return false;
    const p = d.get(n.parent);
    if (p.kind != .element or p.ns != .html) return false;
    return switch (p.tag) {
        .style, .script, .xmp, .iframe, .noembed, .noframes, .plaintext => true,
        .noscript => opts.scripting,
        else => false,
    };
}

fn startTag(n: *const Node, gpa: Allocator, out: *std.ArrayList(u8)) Allocator.Error!void {
    try out.append(gpa, '<');
    try out.appendSlice(gpa, n.name);
    for (n.attrs) |a| {
        try out.append(gpa, ' ');
        switch (a.ns) {
            .none => {},
            .xml => try out.appendSlice(gpa, "xml:"),
            .xlink => try out.appendSlice(gpa, "xlink:"),
            .xmlns => if (!std.mem.eql(u8, a.name, "xmlns")) try out.appendSlice(gpa, "xmlns:"),
        }
        try out.appendSlice(gpa, a.name);
        try out.appendSlice(gpa, "=\"");
        try escape(gpa, out, a.value, true);
        try out.append(gpa, '"');
    }
    try out.append(gpa, '>');
}

fn endTag(n: *const Node, gpa: Allocator, out: *std.ArrayList(u8)) Allocator.Error!void {
    try out.appendSlice(gpa, "</");
    try out.appendSlice(gpa, n.name);
    try out.append(gpa, '>');
}

const text_set = bytescan.Set.of("&<>\xc2");
const attr_set = text_set.with(bytescan.Set.of("\""));

/// "Escaping a string": `&`, U+00A0, `<`, and `>` as references, and in
/// the attribute mode `"` too.
pub fn escape(gpa: Allocator, out: *std.ArrayList(u8), s: []const u8, attr: bool) Allocator.Error!void {
    var i: usize = 0;
    while (i < s.len) {
        const j = if (attr) bytescan.find(attr_set, s, i) else bytescan.find(text_set, s, i);
        try out.appendSlice(gpa, s[i..j]);
        if (j == s.len) return;
        i = j + 1;
        switch (s[j]) {
            '&' => try out.appendSlice(gpa, "&amp;"),
            '<' => try out.appendSlice(gpa, "&lt;"),
            '>' => try out.appendSlice(gpa, "&gt;"),
            '"' => try out.appendSlice(gpa, "&quot;"),
            else => {
                // 0xC2: U+00A0 is C2 A0 in UTF-8.
                if (i < s.len and s[i] == 0xa0) {
                    try out.appendSlice(gpa, "&nbsp;");
                    i += 1;
                } else try out.append(gpa, 0xc2);
            },
        }
    }
}

const builder = @import("builder.zig");

fn expectInner(input: []const u8, want: []const u8) !void {
    const gpa = std.testing.allocator;
    var d = try Document.init(gpa);
    defer d.deinit();
    _ = try builder.parse(gpa, &d, input, .{}, null);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    try inner(&d, gpa, 0, .{}, &out);
    try std.testing.expectEqualStrings(want, out.items);
}

test "serialize: a document" {
    try expectInner("<!DOCTYPE html><title>a&b</title><p class=\"x\" id=y>1 < 2 &amp; 3 > 0", "<!DOCTYPE html><html><head><title>a&amp;b</title></head><body><p class=\"x\" id=\"y\">1 &lt; 2 &amp; 3 &gt; 0</p></body></html>");
}

test "serialize: escapes of an attribute and of text" {
    try expectInner("<p title='a\"b<c>&d\u{a0}e'>\u{a0}\"", "<html><head></head><body><p title=\"a&quot;b&lt;c&gt;&amp;d&nbsp;e\">&nbsp;\"</p></body></html>");
}

test "serialize: void elements and raw text" {
    try expectInner("<br><img src=a><param><script>a<b&c</script><style>&lt;</style><textarea>&lt;</textarea>", "<html><head></head><body><br><img src=\"a\"><param><script>a<b&c</script><style>&lt;</style><textarea>&lt;</textarea></body></html>");
}

test "serialize: template contents, comments, foreign attributes" {
    try expectInner("<template><b>x</b></template><!--c--><svg xlink:href=u xml:lang=en xmlns:xlink=v><foreignObject/></svg>", "<html><head><template><b>x</b></template><!--c--></head><body><svg xlink:href=\"u\" xml:lang=\"en\" xmlns:xlink=\"v\"><foreignObject></foreignObject></svg></body></html>");
}

test "serialize: noscript with and without scripting" {
    const gpa = std.testing.allocator;
    inline for (.{ false, true }) |scripting| {
        var d = try Document.init(gpa);
        defer d.deinit();
        _ = try builder.parse(gpa, &d, "<body><noscript>&</noscript>", .{ .scripting = scripting }, null);
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(gpa);
        try inner(&d, gpa, 0, .{ .scripting = scripting }, &out);
        const want = if (scripting) "<html><head></head><body><noscript>&</noscript></body></html>" else "<html><head></head><body><noscript>&amp;</noscript></body></html>";
        try std.testing.expectEqualStrings(want, out.items);
    }
}

test "serialize: outer, skip, and a deep tree" {
    const gpa = std.testing.allocator;
    var d = try Document.init(gpa);
    defer d.deinit();
    var src: std.ArrayList(u8) = .empty;
    defer src.deinit(gpa);
    for (0..100_000) |_| try src.appendSlice(gpa, "<div>");
    try src.appendSlice(gpa, "<script>x</script>y");
    _ = try builder.parse(gpa, &d, src.items, .{}, null);
    var skip: std.StringHashMapUnmanaged(void) = .empty;
    defer skip.deinit(gpa);
    try skip.put(gpa, "script", {});
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    try inner(&d, gpa, 0, .{ .skip = &skip }, &out);
    try std.testing.expect(std.mem.indexOf(u8, out.items, "script") == null);
    try std.testing.expect(std.mem.indexOf(u8, out.items, "<div>y</div>") != null);
    // `outer` of the first `div`: the div and its subtree, without its
    // siblings.
    const html_el = d.get(0).last;
    const body = d.get(html_el).last;
    out.clearRetainingCapacity();
    const first_div = d.get(body).first;
    try outer(&d, gpa, first_div, .{ .skip = &skip }, &out);
    try std.testing.expect(std.mem.startsWith(u8, out.items, "<div><div>"));
    try std.testing.expect(std.mem.endsWith(u8, out.items, "</div></div>"));
}
