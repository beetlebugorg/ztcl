//! The node store of the HTML parser: the tree that the tree builder
//! (builder.zig) makes from a document.
//!
//! A `Document` has one array of nodes, and a node is its index in it
//! (`Id`). Each node has its parent, its first and last child, and its
//! siblings, so an insertion before a child, a removal, and a move of
//! all the children of a node are each a few stores. The strings of the
//! nodes live in the arena of the document, and the array of the nodes in
//! its allocator, so `deinit` frees all of it
//! at once. The text of a text node, a comment, and a processing
//! instruction can grow: the builder appends to the text node before
//! the place of an insertion, as "flush pending text" (13.2.6.1) says.
//!
//! An element has its namespace (HTML, SVG, or MathML), its local name
//! as the DOM has it (`foreignObject`, with its case), and its `Tag`: the
//! tag name of the token in lower case, as one value of an enum, for the
//! names that the parser rules name, else `.other`. The rules compare
//! tags, never strings. A `template` element has its content as a
//! document fragment node (`content`).
//!
//! `dump` writes the tree in the form of the tree-construction tests of
//! html5lib-tests (docs/references/html.md).
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Id = u32;
pub const none: Id = std.math.maxInt(Id);

pub const Kind = enum(u8) { document, fragment, doctype, element, text, comment, pi };

pub const Ns = enum(u8) {
    html,
    svg,
    mathml,

    pub fn uri(ns: Ns) []const u8 {
        return switch (ns) {
            .html => "http://www.w3.org/1999/xhtml",
            .svg => "http://www.w3.org/2000/svg",
            .mathml => "http://www.w3.org/1998/Math/MathML",
        };
    }
};

/// The namespace of an attribute: none, or one of the namespaces of
/// "adjust foreign attributes" (13.2.6.1).
pub const AttrNs = enum(u8) { none, xlink, xml, xmlns };

pub const Attr = struct {
    ns: AttrNs = .none,
    /// The local name, such as `href` for `xlink:href` in the XLink
    /// namespace.
    name: []const u8,
    value: []const u8,
};

pub const Quirks = enum(u8) { no_quirks, quirks, limited_quirks };

/// The tag names that the rules of the parser name. `annotation_xml` is
/// `annotation-xml`.
pub const Tag = enum(u8) {
    other,
    a,
    address,
    annotation_xml,
    applet,
    area,
    article,
    aside,
    b,
    base,
    basefont,
    bgsound,
    big,
    blockquote,
    body,
    br,
    button,
    caption,
    center,
    code,
    col,
    colgroup,
    dd,
    desc,
    details,
    dialog,
    dir,
    div,
    dl,
    dt,
    em,
    embed,
    fieldset,
    figcaption,
    figure,
    font,
    footer,
    foreignobject,
    form,
    frame,
    frameset,
    h1,
    h2,
    h3,
    h4,
    h5,
    h6,
    head,
    header,
    hgroup,
    hr,
    html,
    i,
    iframe,
    image,
    img,
    input,
    keygen,
    li,
    link,
    listing,
    main,
    malignmark,
    marquee,
    math,
    menu,
    meta,
    mglyph,
    mi,
    mn,
    mo,
    ms,
    mtext,
    nav,
    nobr,
    noembed,
    noframes,
    noscript,
    object,
    ol,
    optgroup,
    option,
    p,
    param,
    plaintext,
    pre,
    rb,
    rp,
    rt,
    rtc,
    ruby,
    s,
    script,
    search,
    section,
    select,
    small,
    source,
    span,
    strike,
    strong,
    style,
    sub,
    summary,
    sup,
    svg,
    table,
    tbody,
    td,
    template,
    textarea,
    tfoot,
    th,
    thead,
    title,
    tr,
    track,
    tt,
    u,
    ul,
    @"var",
    wbr,
    xmp,

    const map = blk: {
        @setEvalBranchQuota(20_000);
        const names = @typeInfo(Tag).@"enum".field_names;
        var kvs: [names.len - 1]struct { []const u8, Tag } = undefined;
        for (names[1..], 0..) |n, i| {
            const key = if (std.mem.eql(u8, n, "annotation_xml")) "annotation-xml" else n;
            kvs[i] = .{ key, @field(Tag, n) };
        }
        break :blk std.StaticStringMap(Tag).initComptime(kvs);
    };

    /// The tag of a tag name in lower case.
    pub fn of(name: []const u8) Tag {
        return map.get(name) orelse .other;
    }
};

pub const Node = struct {
    kind: Kind,
    ns: Ns = .html,
    tag: Tag = .other,
    parent: Id = none,
    first: Id = none,
    last: Id = none,
    prev: Id = none,
    next: Id = none,
    /// The local name of an element, the name of a doctype, or the
    /// target of a processing instruction.
    name: []const u8 = "",
    attrs: []Attr = &.{},
    /// The text of a text node, a comment, or a processing instruction.
    data: std.ArrayList(u8) = .empty,
    /// The public and the system identifiers of a doctype.
    public_id: []const u8 = "",
    system_id: []const u8 = "",
    /// The content of a `template` element: a fragment node.
    content: Id = none,
    /// An `annotation-xml` element whose `encoding` makes it an HTML
    /// integration point (13.2.6).
    html_point: bool = false,
};

pub const Document = struct {
    /// The strings and the texts of the nodes.
    arena: std.heap.ArenaAllocator,
    /// The nodes, in the allocator of the document: an array in the
    /// arena leaves each old copy behind when it grows.
    nodes: std.ArrayList(Node) = .empty,
    quirks: Quirks = .no_quirks,
    /// The bytes that new nodes may still take: `add` charges the size
    /// of a node and the length of its text. A parse can make more nodes
    /// than its input has bytes (the adoption agency and the active
    /// formatting elements clone elements, a `selectedcontent` clones an
    /// option), so the parser sets a budget from the size of the input.
    /// Past it, and past the last id, `add` sets `over_budget` and fails
    /// with `error.OutOfMemory`.
    budget: usize = std.math.maxInt(usize),
    over_budget: bool = false,

    /// A document with its document node, 0.
    pub fn init(gpa: Allocator) Allocator.Error!Document {
        var d: Document = .{ .arena = .init(gpa) };
        _ = try d.add(.{ .kind = .document });
        return d;
    }

    pub fn deinit(d: *Document) void {
        d.nodes.deinit(d.arena.child_allocator);
        d.arena.deinit();
    }

    pub fn allocator(d: *Document) Allocator {
        return d.arena.allocator();
    }

    pub fn add(d: *Document, n: Node) Allocator.Error!Id {
        const cost = @sizeOf(Node) + n.data.items.len;
        if (cost > d.budget or d.nodes.items.len >= none) {
            d.over_budget = true;
            return error.OutOfMemory;
        }
        const id: Id = @intCast(d.nodes.items.len);
        try d.nodes.append(d.arena.child_allocator, n);
        d.budget -= cost;
        return id;
    }

    pub fn get(d: *const Document, id: Id) *Node {
        return &d.nodes.items[id];
    }

    pub fn dupe(d: *Document, s: []const u8) Allocator.Error![]const u8 {
        return d.arena.allocator().dupe(u8, s);
    }

    /// Inserts `child`, which has no parent, into `parent` before `ref`,
    /// or at the end when `ref` is `none`.
    pub fn insertBefore(d: *Document, parent: Id, child: Id, ref: Id) void {
        const c = d.get(child);
        const p = d.get(parent);
        c.parent = parent;
        c.next = ref;
        if (ref == none) {
            c.prev = p.last;
            if (p.last != none) d.get(p.last).next = child else p.first = child;
            p.last = child;
        } else {
            const r = d.get(ref);
            c.prev = r.prev;
            if (r.prev != none) d.get(r.prev).next = child else p.first = child;
            r.prev = child;
        }
    }

    pub fn append(d: *Document, parent: Id, child: Id) void {
        d.insertBefore(parent, child, none);
    }

    /// Takes `child` out of its parent.
    pub fn remove(d: *Document, child: Id) void {
        const c = d.get(child);
        if (c.parent == none) return;
        const p = d.get(c.parent);
        if (c.prev != none) d.get(c.prev).next = c.next else p.first = c.next;
        if (c.next != none) d.get(c.next).prev = c.prev else p.last = c.prev;
        c.parent = none;
        c.prev = none;
        c.next = none;
    }

    /// Moves all the children of `from` to the end of `to`, in order.
    pub fn moveChildren(d: *Document, from: Id, to: Id) void {
        var c = d.get(from).first;
        while (c != none) {
            const nxt = d.get(c).next;
            d.remove(c);
            d.append(to, c);
            c = nxt;
        }
    }

    /// The value of the attribute `name` (no namespace) of an element.
    pub fn attr(d: *const Document, id: Id, name: []const u8) ?[]const u8 {
        for (d.get(id).attrs) |a| {
            if (a.ns == .none and std.mem.eql(u8, a.name, name)) return a.value;
        }
        return null;
    }

    /// Writes the tree below `root` in the form of the tree-construction
    /// tests: a line for each node, `| ` and two spaces for each level.
    /// The walk keeps a list of frames on the heap, one for each level:
    /// a deep tree needs no deep call stack.
    pub fn dump(d: *const Document, gpa: Allocator, root: Id, out: *std.ArrayList(u8)) Allocator.Error!void {
        // The next node to write at a depth: a child, then its siblings.
        const Frame = struct { id: Id, depth: usize };
        var todo: std.ArrayList(Frame) = .empty;
        defer todo.deinit(gpa);
        try todo.append(gpa, .{ .id = d.get(root).first, .depth = 0 });
        while (todo.items.len > 0) {
            const top = &todo.items[todo.items.len - 1];
            if (top.id == none) {
                _ = todo.pop();
                continue;
            }
            const id = top.id;
            const depth = top.depth;
            top.id = d.get(id).next;
            try d.dumpNode(gpa, id, depth, out);
            // The content of a template comes before its children.
            try todo.append(gpa, .{ .id = d.get(id).first, .depth = depth + 1 });
            const content = d.get(id).content;
            if (content != none) try todo.append(gpa, .{ .id = d.get(content).first, .depth = depth + 2 });
        }
    }

    fn indent(gpa: Allocator, out: *std.ArrayList(u8), depth: usize) Allocator.Error!void {
        try out.appendSlice(gpa, "| ");
        try out.appendNTimes(gpa, ' ', depth * 2);
    }

    fn attrLess(_: void, x: Attr, y: Attr) bool {
        const xp = attrPrefix(x.ns);
        const yp = attrPrefix(y.ns);
        // The names compare with their prefix, as one string.
        var bx: [256]u8 = undefined;
        var by: [256]u8 = undefined;
        const sx = std.fmt.bufPrint(&bx, "{s}{s}", .{ xp, x.name }) catch x.name;
        const sy = std.fmt.bufPrint(&by, "{s}{s}", .{ yp, y.name }) catch y.name;
        return lessUtf16(sx, sy);
    }

    /// Writes the line of one node, with its attributes, and `content`
    /// for a template.
    fn dumpNode(d: *const Document, gpa: Allocator, id: Id, depth: usize, out: *std.ArrayList(u8)) Allocator.Error!void {
        const n = d.get(id);
        try indent(gpa, out, depth);
        switch (n.kind) {
            .element => {
                try out.append(gpa, '<');
                switch (n.ns) {
                    .html => {},
                    .svg => try out.appendSlice(gpa, "svg "),
                    .mathml => try out.appendSlice(gpa, "math "),
                }
                try out.appendSlice(gpa, n.name);
                try out.appendSlice(gpa, ">\n");
                const sorted = try gpa.dupe(Attr, n.attrs);
                defer gpa.free(sorted);
                std.mem.sort(Attr, sorted, {}, attrLess);
                for (sorted) |a| {
                    try indent(gpa, out, depth + 1);
                    try out.appendSlice(gpa, attrPrefix(a.ns));
                    try out.print(gpa, "{s}=\"{s}\"\n", .{ a.name, a.value });
                }
                if (n.content != none) {
                    try indent(gpa, out, depth + 1);
                    try out.appendSlice(gpa, "content\n");
                }
            },
            .text => try out.print(gpa, "\"{s}\"\n", .{n.data.items}),
            .comment => try out.print(gpa, "<!-- {s} -->\n", .{n.data.items}),
            .pi => try out.print(gpa, "<?{s} {s}?>\n", .{ n.name, n.data.items }),
            .doctype => {
                try out.print(gpa, "<!DOCTYPE {s}", .{n.name});
                if (n.public_id.len > 0 or n.system_id.len > 0) {
                    try out.print(gpa, " \"{s}\" \"{s}\"", .{ n.public_id, n.system_id });
                }
                try out.appendSlice(gpa, ">\n");
            },
            .document, .fragment => {},
        }
    }
};

fn attrPrefix(ns: AttrNs) []const u8 {
    return switch (ns) {
        .none => "",
        .xlink => "xlink ",
        .xml => "xml ",
        .xmlns => "xmlns ",
    };
}

/// The order of UTF-16 code units: the order of the code points, but a
/// code point past U+FFFF sorts before U+E000 to U+FFFF.
fn lessUtf16(x: []const u8, y: []const u8) bool {
    const vx = std.unicode.Utf8View.initUnchecked(x);
    const vy = std.unicode.Utf8View.initUnchecked(y);
    var ix = vx.iterator();
    var iy = vy.iterator();
    while (true) {
        const cx = ix.nextCodepoint() orelse return iy.nextCodepoint() != null;
        const cy = iy.nextCodepoint() orelse return false;
        if (cx == cy) continue;
        return unit(cx) < unit(cy);
    }
}

fn unit(c: u21) u32 {
    return if (c >= 0x10000) 0xd800 + ((c - 0x10000) >> 10) else c;
}

test "tree: insert, remove, and move children" {
    var d = try Document.init(std.testing.allocator);
    defer d.deinit();
    const a = try d.add(.{ .kind = .element, .name = "a", .tag = .a });
    const b = try d.add(.{ .kind = .element, .name = "b", .tag = .b });
    const c = try d.add(.{ .kind = .element, .name = "c" });
    d.append(0, a);
    d.append(a, c);
    d.insertBefore(a, b, c);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(std.testing.allocator);
    try d.dump(std.testing.allocator, 0, &out);
    try std.testing.expectEqualStrings("| <a>\n|   <b>\n|   <c>\n", out.items);
    d.remove(b);
    d.moveChildren(a, 0);
    out.clearRetainingCapacity();
    try d.dump(std.testing.allocator, 0, &out);
    try std.testing.expectEqualStrings("| <a>\n| <c>\n", out.items);
    try std.testing.expectEqual(Tag.annotation_xml, Tag.of("annotation-xml"));
    try std.testing.expectEqual(Tag.other, Tag.of("blink"));
}
