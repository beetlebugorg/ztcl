//! The Markdown reader of ztcl (docs/dev/markdown.md): CommonMark 0.31.2
//! with the GFM extensions (tables, task lists, strike text, extended
//! autolinks, and the filter of raw HTML tags).
//!
//! A read has two passes. The block pass (`block.zig`) reads the lines
//! into a tree of blocks and the map of link reference definitions. Then
//! a walk of the tree gives a flat list of events, and the inline pass
//! (`inline.zig`) gives the events of the text of each leaf. The HTML
//! (`html.zig`) comes from the events, with no tree. Each read uses one
//! arena, and `toHtml` copies only the result out of it.
//!
//! An event is `enter` or `exit` of a kind, or a leaf such as text.
//! The text of an event is a slice of the source, of the table of
//! entities, or of the arena.
//!
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
pub const block = @import("block.zig");
pub const inlines = @import("inline.zig");
pub const html = @import("html.zig");
pub const scan = @import("scan.zig");
pub const entities = @import("entities.zig");

const Allocator = std.mem.Allocator;

pub const Gfm = struct {
    table: bool = true,
    tasklist: bool = true,
    strike: bool = true,
    autolink: bool = true,
    tagfilter: bool = true,

    pub const none: Gfm = .{ .table = false, .tasklist = false, .strike = false, .autolink = false, .tagfilter = false };
};

pub const Options = struct {
    gfm: Gfm = .{},
    /// `escape` writes raw HTML as text, `keep` writes it as it is.
    html: enum { escape, keep } = .escape,
    /// The deepest nesting of containers. Past it, a read fails with
    /// `error.MarkdownNesting`, so a deep input cannot use up the stack
    /// of the walk.
    max_nesting: u32 = 1000,
};

pub const Kind = enum(u8) {
    document,
    quote,
    list,
    item,
    paragraph,
    heading,
    code_block,
    html_block,
    rule,
    table,
    table_head,
    table_body,
    row,
    cell,
    text,
    softbreak,
    hardbreak,
    code,
    html,
    emphasis,
    strong,
    strike,
    link,
    image,
};

/// The flags of a list.
pub const ordered: u8 = 1;
pub const tight: u8 = 2;
/// The flag of a cell of the head of a table.
pub const head_cell: u8 = 1;

pub const Event = struct {
    kind: Kind,
    exit: bool = false,
    /// The text of a leaf; the literal of a code block or an HTML block.
    text: []const u8 = "",
    /// The URL of a link or an image; the info string of a code block.
    url: []const u8 = "",
    title: []const u8 = "",
    /// The level of a heading, the start of a list, the task of an item
    /// (0 none, 1 open, 2 done), or the alignment of a cell.
    n: u32 = 0,
    flags: u8 = 0,
};

/// The events of `src`, in the arena `a`.
pub fn events(a: Allocator, src0: []const u8, opts: Options) ![]Event {
    const src = try clean(a, src0);
    var p = try block.Parser.init(a, opts);
    try p.run(src);
    var w: Walk = .{ .a = a, .opts = opts, .refs = &p.refs };
    try w.node(p.root);
    return w.out.items;
}

/// The HTML of `src`, allocated with `gpa`.
pub fn toHtml(gpa: Allocator, src: []const u8, opts: Options) ![]u8 {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const ev = try events(arena.allocator(), src, opts);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try html.render(gpa, &out, ev, opts);
    return out.toOwnedSlice(gpa);
}

/// The source with each NUL as U+FFFD, as the spec asks.
fn clean(a: Allocator, s: []const u8) ![]const u8 {
    if (std.mem.indexOfScalar(u8, s, 0) == null) return s;
    var out: std.ArrayList(u8) = .empty;
    for (s) |c| {
        if (c == 0) try out.appendSlice(a, "\u{FFFD}") else try out.append(a, c);
    }
    return out.items;
}

const Walk = struct {
    a: Allocator,
    opts: Options,
    refs: *const std.StringHashMapUnmanaged(block.Def),
    out: std.ArrayList(Event) = .empty,

    fn add(w: *Walk, e: Event) !void {
        try w.out.append(w.a, e);
    }

    fn inlineText(w: *Walk, s: []const u8) !void {
        try inlines.parse(.{ .a = w.a, .opts = w.opts, .refs = w.refs }, s, &w.out);
    }

    fn children(w: *Walk, n: *block.Node) !void {
        var c = n.first;
        while (c) |x| : (c = x.next) try w.node(x);
    }

    fn node(w: *Walk, n: *block.Node) anyerror!void {
        switch (n.kind) {
            .document => try w.children(n),
            .quote => {
                try w.add(.{ .kind = .quote });
                try w.children(n);
                try w.add(.{ .kind = .quote, .exit = true });
            },
            .list => {
                var f: u8 = 0;
                if (n.list.ordered) f |= ordered;
                if (n.list.tight) f |= tight;
                try w.add(.{ .kind = .list, .n = n.list.start, .flags = f });
                try w.children(n);
                try w.add(.{ .kind = .list, .exit = true, .flags = f });
            },
            .item => {
                var task: u32 = 0;
                if (w.opts.gfm.tasklist) {
                    if (n.first) |fc| {
                        if (fc.kind == .paragraph) task = taskMarker(fc);
                    }
                }
                try w.add(.{ .kind = .item, .n = task });
                try w.children(n);
                try w.add(.{ .kind = .item, .exit = true });
            },
            .paragraph => {
                try w.add(.{ .kind = .paragraph });
                try w.inlineText(trimBlock(n.content.items));
                try w.add(.{ .kind = .paragraph, .exit = true });
            },
            .heading => {
                try w.add(.{ .kind = .heading, .n = n.level });
                try w.inlineText(trimBlock(n.content.items));
                try w.add(.{ .kind = .heading, .exit = true, .n = n.level });
            },
            .code_block => {
                const info = try scan.unescape(w.a, n.info);
                try w.add(.{ .kind = .code_block, .text = n.content.items, .url = info });
                try w.add(.{ .kind = .code_block, .exit = true });
            },
            .html_block => {
                try w.add(.{ .kind = .html_block, .text = n.content.items });
                try w.add(.{ .kind = .html_block, .exit = true });
            },
            .rule => {
                try w.add(.{ .kind = .rule });
                try w.add(.{ .kind = .rule, .exit = true });
            },
            .table => {
                try w.add(.{ .kind = .table });
                for (n.rows.items, 0..) |row, r| {
                    if (r == 0) try w.add(.{ .kind = .table_head });
                    if (r == 1) try w.add(.{ .kind = .table_body });
                    try w.add(.{ .kind = .row });
                    for (row, 0..) |cell, k| {
                        const f: u8 = if (r == 0) head_cell else 0;
                        const al: u32 = @backingInt(n.aligns[k]);
                        try w.add(.{ .kind = .cell, .n = al, .flags = f });
                        try w.inlineText(cell);
                        try w.add(.{ .kind = .cell, .exit = true, .n = al, .flags = f });
                    }
                    try w.add(.{ .kind = .row, .exit = true });
                    if (r == 0) try w.add(.{ .kind = .table_head, .exit = true });
                }
                if (n.rows.items.len > 1) try w.add(.{ .kind = .table_body, .exit = true });
                try w.add(.{ .kind = .table, .exit = true });
            },
        }
    }
};

/// The text of a paragraph or a heading without the white space at its
/// ends.
fn trimBlock(s: []const u8) []const u8 {
    return std.mem.trim(u8, s, " \t\n");
}

/// The task marker of GFM at the start of the paragraph `p` of an item:
/// `[ ]`, `[x]`, or `[X]` and white space. The marker goes out of the
/// text. Gives 0 for none, 1 for open, 2 for done.
fn taskMarker(p: *block.Node) u32 {
    const s = p.content.items;
    if (s.len < 4 or s[0] != '[' or s[2] != ']') return 0;
    const state: u32 = switch (s[1]) {
        ' ' => 1,
        'x', 'X' => 2,
        else => return 0,
    };
    if (!(s[3] == ' ' or s[3] == '\t' or s[3] == '\n')) return 0;
    var k: usize = 3;
    while (k < s.len and (s[k] == ' ' or s[k] == '\t')) k += 1;
    const rest = s[k..];
    std.mem.copyForwards(u8, p.content.items[0..rest.len], rest);
    p.content.items.len = rest.len;
    return state;
}

test {
    _ = block;
    _ = inlines;
    _ = html;
    _ = scan;
    _ = entities;
    _ = @import("tests.zig");
}
