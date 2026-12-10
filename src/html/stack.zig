//! The stack of open elements of the tree builder (HTML Standard
//! 13.2.4.3), with an index that answers its questions in constant time.
//!
//! The rules ask the stack a few questions again and again: is an
//! element of a tag "in scope" (a walk down the stack to the first
//! element of the tag or the first boundary of the scope), is a node
//! open, is a `template` open, which `li` does an `li` start tag close,
//! which element does "any other end tag" close. A walk for each one
//! makes a deep tree take time in the square of its depth: 10,000 nested
//! `div` elements, each start tag asking for a `p` in button scope.
//!
//! So each entry links to the next entry below it in each chain it is
//! in: the HTML elements of its tag, the boundaries of each scope, the
//! special elements, and the special elements that stop the walk of an
//! `li`, `dd`, or `dt` start tag. The stack keeps the top of each chain
//! and the entry of each open node. A walk that stops at the first X or
//! the first Y becomes a compare of the top X and the top Y. A push and
//! a pop update a few tops. An edit in the middle (the adoption agency,
//! a removal) unlinks the entries from the edit up and links them again
//! after it, at the cost of the walk that the edit makes anyway.
//!
//! The builder gets the entries as a const slice: each change goes
//! through `push`, `pop`, `remove`, or `edit` and `endEdit`, and so
//! through the index.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tree = @import("tree.zig");
const Allocator = std.mem.Allocator;
const Id = tree.Id;
const Tag = tree.Tag;
const Node = tree.Node;

/// The kinds of "has an element in scope" (13.2.4.3).
pub const Scope = enum { default, list_item, button, table };

const n_scopes = @typeInfo(Scope).@"enum".field_names.len;
const n_tags = @typeInfo(Tag).@"enum".field_names.len;

/// No entry: below the bottom of the stack.
const nil = std.math.maxInt(u32);

fn has(tags: []const Tag, tag: Tag) bool {
    for (tags) |x| if (x == tag) return true;
    return false;
}

const special_tags = [_]Tag{
    .address,    .applet,   .area,   .article, .aside,     .base,     .basefont, .bgsound,
    .blockquote, .body,     .br,     .button,  .caption,   .center,   .col,      .colgroup,
    .dd,         .details,  .dir,    .div,     .dl,        .dt,       .embed,    .fieldset,
    .figcaption, .figure,   .footer, .form,    .frame,     .frameset, .h1,       .h2,
    .h3,         .h4,       .h5,     .h6,      .head,      .header,   .hgroup,   .hr,
    .html,       .iframe,   .img,    .input,   .keygen,    .li,       .link,     .listing,
    .main,       .marquee,  .menu,   .meta,    .nav,       .noembed,  .noframes, .noscript,
    .object,     .ol,       .p,      .param,   .plaintext, .pre,      .script,   .search,
    .section,    .select,   .source, .style,   .summary,   .table,    .tbody,    .td,
    .template,   .textarea, .tfoot,  .th,      .thead,     .title,    .tr,       .track,
    .ul,         .wbr,      .xmp,
};

/// The special category (13.2.4.3).
pub fn isSpecial(n: *const Node) bool {
    return kindOf(n).special;
}

fn specialRule(n: *const Node) bool {
    return switch (n.ns) {
        .html => has(&special_tags, n.tag),
        .mathml => has(&.{ .mi, .mo, .mn, .ms, .mtext, .annotation_xml }, n.tag),
        .svg => has(&.{ .foreignobject, .desc, .title }, n.tag),
    };
}

/// An element that ends the walk of "has an element in scope".
fn boundaryRule(n: *const Node, scope: Scope) bool {
    if (scope == .table) return n.ns == .html and has(&.{ .html, .table, .template }, n.tag);
    return switch (n.ns) {
        .html => has(&.{ .applet, .caption, .html, .table, .td, .th, .marquee, .object, .select, .template }, n.tag) or
            (scope == .list_item and (n.tag == .ol or n.tag == .ul)) or
            (scope == .button and n.tag == .button),
        .mathml => has(&.{ .mi, .mo, .mn, .ms, .mtext, .annotation_xml }, n.tag),
        .svg => has(&.{ .foreignobject, .desc, .title }, n.tag),
    };
}

/// A special element that ends the walk of an `li`, `dd`, or `dt` start
/// tag in "in body".
fn itemStopRule(n: *const Node) bool {
    return specialRule(n) and !(n.ns == .html and has(&.{ .address, .div, .p }, n.tag));
}

/// The chains of an element, by its namespace and its tag: a table that
/// the rules above make at compile time, so a push reads one entry.
const Kind = struct {
    special: bool = false,
    item_stop: bool = false,
    scope: [n_scopes]bool = @splat(false),
};

const n_ns = @typeInfo(tree.Ns).@"enum".field_names.len;

const kinds: [n_ns][n_tags]Kind = blk: {
    @setEvalBranchQuota(100_000);
    var t: [n_ns][n_tags]Kind = undefined;
    for (0..n_ns) |ns| for (0..n_tags) |tag| {
        const n: Node = .{ .kind = .element, .ns = @fromBackingInt(@intCast(ns)), .tag = @fromBackingInt(@intCast(tag)) };
        var k: Kind = .{ .special = specialRule(&n), .item_stop = itemStopRule(&n) };
        for (0..n_scopes) |sc| k.scope[sc] = boundaryRule(&n, @fromBackingInt(@intCast(sc)));
        t[ns][tag] = k;
    };
    break :blk t;
};

fn kindOf(n: *const Node) Kind {
    return kinds[@backingInt(n.ns)][@backingInt(n.tag)];
}

/// The next entry below an entry in each chain that it is in.
const Links = struct {
    /// The next HTML element of the tag, or for `.other` of the name.
    tag: u32 = nil,
    scope: [n_scopes]u32 = @splat(nil),
    special: u32 = nil,
    item_stop: u32 = nil,
};

pub const Stack = struct {
    doc: *const tree.Document,
    list: std.ArrayList(Id) = .empty,
    links: std.ArrayList(Links) = .empty,
    top_tag: [n_tags]u32 = @splat(nil),
    /// The tops of the chains of the HTML elements of a name of no tag of
    /// the enum, such as `x-a`, by name.
    top_name: std.StringHashMapUnmanaged(u32) = .empty,
    top_scope: [n_scopes]u32 = @splat(nil),
    top_special: u32 = nil,
    top_item_stop: u32 = nil,
    /// The entry of each open node, by its id, else `nil`.
    at: std.ArrayList(u32) = .empty,

    pub fn init(doc: *const tree.Document) Stack {
        return .{ .doc = doc };
    }

    pub fn deinit(s: *Stack, gpa: Allocator) void {
        s.list.deinit(gpa);
        s.links.deinit(gpa);
        s.at.deinit(gpa);
        s.top_name.deinit(gpa);
    }

    /// The entries, from the bottom (the `html` element) to the current
    /// node.
    pub fn items(s: *const Stack) []const Id {
        return s.list.items;
    }

    pub fn push(s: *Stack, gpa: Allocator, id: Id) Allocator.Error!void {
        try s.list.append(gpa, id);
        try s.endEdit(gpa, s.list.items.len - 1);
    }

    pub fn pop(s: *Stack) Id {
        s.unlinkTop();
        return s.list.pop().?;
    }

    /// Pops entries down to `len` entries.
    pub fn popTo(s: *Stack, len: usize) void {
        while (s.list.items.len > len) _ = s.pop();
    }

    /// The entry of `id`, else null.
    pub fn indexOf(s: *const Stack, id: Id) ?usize {
        if (id >= s.at.items.len or s.at.items[id] == nil) return null;
        return s.at.items[id];
    }

    /// Takes `id` out of the stack, wherever it is.
    pub fn remove(s: *Stack, gpa: Allocator, id: Id) Allocator.Error!void {
        const i = s.indexOf(id) orelse return;
        _ = s.edit(i).orderedRemove(i);
        try s.endEdit(gpa, i);
    }

    /// The list, for edits of the entries from `from` up, which are off
    /// the index until `endEdit(from)`. The questions of the stack and
    /// `indexOf` give no answers about those entries in between.
    pub fn edit(s: *Stack, from: usize) *std.ArrayList(Id) {
        while (s.list.items.len > from and s.links.items.len > from) s.unlinkTop();
        return &s.list;
    }

    /// Links the entries from `from` up again.
    pub fn endEdit(s: *Stack, gpa: Allocator, from: usize) Allocator.Error!void {
        try s.links.ensureTotalCapacity(gpa, s.list.items.len);
        var most: Id = 0;
        for (s.list.items[from..]) |id| most = @max(most, id);
        if (s.at.items.len <= most) try s.at.appendNTimes(gpa, nil, most + 1 - s.at.items.len);
        for (from..s.list.items.len) |i| try s.link(gpa, i);
    }

    /// Puts the entry `i`, above the linked ones, at the top of its
    /// chains.
    fn link(s: *Stack, gpa: Allocator, i: usize) Allocator.Error!void {
        const at: u32 = @intCast(i);
        const id = s.list.items[i];
        const n = s.doc.get(id);
        var l: Links = .{};
        if (n.ns == .html and n.tag == .other) {
            const top = try s.top_name.getOrPut(gpa, n.name);
            l.tag = if (top.found_existing) top.value_ptr.* else nil;
            top.value_ptr.* = at;
        } else if (n.ns == .html) {
            l.tag = s.top_tag[@backingInt(n.tag)];
            s.top_tag[@backingInt(n.tag)] = at;
        }
        const kind = kindOf(n);
        inline for (0..n_scopes) |k| {
            if (kind.scope[k]) {
                l.scope[k] = s.top_scope[k];
                s.top_scope[k] = at;
            }
        }
        if (kind.special) {
            l.special = s.top_special;
            s.top_special = at;
        }
        if (kind.item_stop) {
            l.item_stop = s.top_item_stop;
            s.top_item_stop = at;
        }
        s.links.items.len = i + 1;
        s.links.items[i] = l;
        s.at.items[id] = at;
    }

    /// Takes the top linked entry off its chains.
    fn unlinkTop(s: *Stack) void {
        const i = s.links.items.len - 1;
        const at: u32 = @intCast(i);
        const id = s.list.items[i];
        const l = s.links.items[i];
        const n = s.doc.get(id);
        if (n.ns == .html and n.tag == .other) {
            const top = s.top_name.getPtr(n.name).?;
            if (l.tag == nil) _ = s.top_name.remove(n.name) else top.* = l.tag;
        } else if (n.ns == .html) {
            s.top_tag[@backingInt(n.tag)] = l.tag;
        }
        inline for (0..n_scopes) |k| {
            if (s.top_scope[k] == at) s.top_scope[k] = l.scope[k];
        }
        if (s.top_special == at) s.top_special = l.special;
        if (s.top_item_stop == at) s.top_item_stop = l.item_stop;
        s.links.items.len = i;
        s.at.items[id] = nil;
    }

    /// An entry is at or above `floor`, an entry or `nil` for none.
    fn atOrAbove(at: u32, floor: u32) bool {
        return at != nil and (floor == nil or at >= floor);
    }

    /// The topmost HTML element of one of the tags, else `nil`. The tags
    /// are tags of the enum, never `.other`: the elements of other names
    /// are in chains by name (`endTagTarget`).
    fn topOf(s: *const Stack, tags: []const Tag) u32 {
        var best: u32 = nil;
        for (tags) |t| {
            const at = s.top_tag[@backingInt(t)];
            if (at != nil and (best == nil or at > best)) best = at;
        }
        return best;
    }

    /// An HTML element of the tag is open.
    pub fn has(s: *const Stack, tag: Tag) bool {
        return s.top_tag[@backingInt(tag)] != nil;
    }

    /// "Has an element in scope" for an HTML element of one of the tags.
    /// The walk down the stack stops at the first element of the tags or
    /// the first boundary: the topmost element of the tags is in scope
    /// when it is at or above the topmost boundary.
    pub fn inScope(s: *const Stack, tags: []const Tag, scope: Scope) bool {
        return atOrAbove(s.topOf(tags), s.top_scope[@backingInt(scope)]);
    }

    /// "Has an element in scope" for the node `id`.
    pub fn nodeInScope(s: *const Stack, id: Id, scope: Scope) bool {
        const at: u32 = if (s.indexOf(id)) |i| @intCast(i) else nil;
        return atOrAbove(at, s.top_scope[@backingInt(scope)]);
    }

    /// The element that an `li` start tag (`tags` .li), or a `dd` or `dt`
    /// start tag (`tags` .dd and .dt), closes in "in body": the first of
    /// the tags in the walk down the stack, above the first special
    /// element other than `address`, `div`, and `p`.
    pub fn itemToClose(s: *const Stack, tags: []const Tag) ?Id {
        const at = s.topOf(tags);
        return if (atOrAbove(at, s.top_item_stop)) s.list.items[at] else null;
    }

    /// The element that "any other end tag" closes in "in body": the
    /// first HTML element of the name in the walk down the stack, above
    /// the first special element: the topmost element of the tag, or of
    /// the name for a name of no tag.
    pub fn endTagTarget(s: *const Stack, tag: Tag, name: []const u8) ?Id {
        const at = if (tag == .other) s.top_name.get(name) orelse nil else s.top_tag[@backingInt(tag)];
        return if (atOrAbove(at, s.top_special)) s.list.items[at] else null;
    }
};

/// The questions by a walk down the stack, as the standard words them.
const Walk = struct {
    fn inScope(s: *const Stack, tags: []const Tag, scope: Scope) bool {
        var i = s.list.items.len;
        while (i > 0) {
            i -= 1;
            const n = s.doc.get(s.list.items[i]);
            if (n.ns == .html and has(tags, n.tag)) return true;
            if (boundaryRule(n, scope)) return false;
        }
        return false;
    }

    fn itemToClose(s: *const Stack, tags: []const Tag) ?Id {
        var i = s.list.items.len;
        while (i > 0) {
            i -= 1;
            const n = s.doc.get(s.list.items[i]);
            if (n.ns == .html and has(tags, n.tag)) return s.list.items[i];
            if (itemStopRule(n)) return null;
        }
        return null;
    }

    fn endTagTarget(s: *const Stack, name: []const u8) ?Id {
        var i = s.list.items.len;
        while (i > 0) {
            i -= 1;
            const n = s.doc.get(s.list.items[i]);
            if (n.ns == .html and std.mem.eql(u8, n.name, name)) return s.list.items[i];
            if (specialRule(n)) return null;
        }
        return null;
    }
};

test "stack: the index gives the answers of the walks" {
    const a = std.testing.allocator;
    var d = try tree.Document.init(a);
    defer d.deinit();
    var prng = std.Random.DefaultPrng.init(7);
    const r = prng.random();
    // Elements of a few tags in each namespace, some of them special,
    // some boundaries, and some of no tag of the enum.
    const samples = [_]struct { ns: tree.Ns, tag: Tag, name: []const u8 }{
        .{ .ns = .html, .tag = .div, .name = "div" },           .{ .ns = .html, .tag = .p, .name = "p" },
        .{ .ns = .html, .tag = .li, .name = "li" },             .{ .ns = .html, .tag = .dd, .name = "dd" },
        .{ .ns = .html, .tag = .button, .name = "button" },     .{ .ns = .html, .tag = .table, .name = "table" },
        .{ .ns = .html, .tag = .ul, .name = "ul" },             .{ .ns = .html, .tag = .span, .name = "span" },
        .{ .ns = .html, .tag = .b, .name = "b" },               .{ .ns = .html, .tag = .address, .name = "address" },
        .{ .ns = .html, .tag = .other, .name = "x-a" },         .{ .ns = .html, .tag = .other, .name = "x-b" },
        .{ .ns = .mathml, .tag = .mi, .name = "mi" },           .{ .ns = .svg, .tag = .other, .name = "g" },
        .{ .ns = .html, .tag = .template, .name = "template" },
    };
    var ids: [samples.len]Id = undefined;
    for (samples, &ids) |k, *id| id.* = try d.add(.{ .kind = .element, .ns = k.ns, .tag = k.tag, .name = k.name });
    var s = Stack.init(&d);
    defer s.deinit(a);
    for (0..4000) |_| {
        const op = r.uintLessThan(u8, 10);
        if (op < 5 or s.items().len == 0) {
            // A node is in the stack once: push a copy.
            const k = r.uintLessThan(usize, samples.len);
            const src = d.get(ids[k]).*;
            try s.push(a, try d.add(.{ .kind = .element, .ns = src.ns, .tag = src.tag, .name = src.name }));
        } else if (op < 8) {
            _ = s.pop();
        } else if (op == 8) {
            try s.remove(a, s.items()[r.uintLessThan(usize, s.items().len)]);
        } else {
            // An edit in the middle: swap two entries.
            const i = r.uintLessThan(usize, s.items().len);
            const j = r.uintLessThan(usize, s.items().len);
            const from = @min(i, j);
            const l = s.edit(from);
            std.mem.swap(Id, &l.items[i], &l.items[j]);
            try s.endEdit(a, from);
        }
        for (s.items(), 0..) |id, i| try std.testing.expectEqual(@as(?usize, i), s.indexOf(id));
        for (samples) |k| {
            if (k.ns != .html) continue;
            try std.testing.expectEqual(Walk.endTagTarget(&s, k.name), s.endTagTarget(k.tag, k.name));
            if (k.tag == .other) continue;
            inline for (0..n_scopes) |sc| {
                const scope: Scope = @fromBackingInt(@intCast(sc));
                try std.testing.expectEqual(Walk.inScope(&s, &.{k.tag}, scope), s.inScope(&.{k.tag}, scope));
            }
        }
        try std.testing.expectEqual(Walk.inScope(&s, &.{ .li, .dd }, .button), s.inScope(&.{ .li, .dd }, .button));
        try std.testing.expectEqual(Walk.itemToClose(&s, &.{.li}), s.itemToClose(&.{.li}));
        try std.testing.expectEqual(Walk.itemToClose(&s, &.{ .dd, .dt }), s.itemToClose(&.{ .dd, .dt }));
    }
}
