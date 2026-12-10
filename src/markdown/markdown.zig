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
//! An event is the enter or the exit of a kind, or a leaf: a text or a
//! break. An enter and a leaf have their byte range in the source; an
//! exit has none. The text of a leaf is a slice of the source, of the
//! table of entities, or of the arena, so it can differ from the bytes
//! of its range (an escape, a reference, the text of a code block
//! without the prefixes of its containers). A code block, an HTML block,
//! a code span, and raw HTML have their text as one text event between
//! their enter and their exit.
//!
//! A read spends the units of a `Meter`: one for each 256 bytes in each
//! pass, and one for each step of the work of the delimiters and the
//! brackets. Past its budget, the read fails with `error.MarkdownCompute`.
//! Past `Options.max_nesting` containers or inlines, it fails with
//! `error.MarkdownNesting`.
//!
//! Copyright (c) 2026 Jeremy Collins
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
    /// The deepest nesting of containers, and of inlines. Past it, a read
    /// fails with `error.MarkdownNesting`, so a deep input cannot use up
    /// the stack of the walk.
    max_nesting: u32 = 1000,
    /// The HTML gives each heading an `id` from its text.
    ids: bool = false,
};

pub const Meter = struct {
    /// The units that the read may still spend.
    left: u64 = std.math.maxInt(u64),
    used: u64 = 0,
    /// The bytes not yet paid for.
    bytes: usize = 0,

    pub fn spend(m: *Meter, n: u64) error{MarkdownCompute}!void {
        if (n > m.left) {
            m.left = 0;
            return error.MarkdownCompute;
        }
        m.left -= n;
        m.used += n;
    }

    pub fn spendBytes(m: *Meter, n: usize) error{MarkdownCompute}!void {
        m.bytes += n;
        if (m.bytes >= 256) {
            const units = m.bytes / 256;
            m.bytes %= 256;
            try m.spend(units);
        }
    }
};

pub const Kind = enum(u8) {
    document,
    quote,
    list,
    item,
    task,
    paragraph,
    heading,
    code_block,
    html_block,
    rule,
    table,
    row,
    cell,
    text,
    softbreak,
    hardbreak,
    /// A code span.
    code,
    /// Raw HTML in a paragraph.
    html,
    emphasis,
    strong,
    strike,
    link,
    image,

    /// True for a leaf: an event with no exit.
    pub fn leaf(k: Kind) bool {
        return k == .text or k == .softbreak or k == .hardbreak;
    }
};

/// The flags of a list.
pub const ordered: u8 = 1;
pub const tight: u8 = 2;
/// The flag of a row and of a cell of the head of a table.
pub const head: u8 = 1;
/// The flag of a fenced code block.
pub const fenced: u8 = 1;

pub const Event = struct {
    kind: Kind,
    exit: bool = false,
    /// The byte range in the source of an enter or a leaf.
    start: u32 = 0,
    end: u32 = 0,
    /// The text of a leaf.
    text: []const u8 = "",
    /// The URL of a link or an image; the info string of a code block.
    url: []const u8 = "",
    title: []const u8 = "",
    /// The level of a heading, the start of a list, the state of a task
    /// (1 open, 2 done), the alignment of a cell (`block.Align`), or the
    /// marker of a list (`-`, `+`, `*`, `.`, or `)`).
    n: u32 = 0,
    flags: u8 = 0,
};

/// The events of `src`, in the arena `a`.
pub fn events(a: Allocator, src0: []const u8, opts: Options, meter: *Meter) ![]Event {
    const src = try clean(a, src0);
    var p = try block.Parser.init(a, opts, meter);
    try p.run(src);
    var w: Walk = .{ .a = a, .opts = opts, .refs = &p.refs, .meter = meter };
    try w.walk(p.root);
    return w.out.items;
}

/// The HTML of `src`, allocated with `gpa`.
pub fn toHtml(gpa: Allocator, src: []const u8, opts: Options) ![]u8 {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    var meter: Meter = .{};
    const ev = try events(arena.allocator(), src, opts, &meter);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try html.render(gpa, &out, ev, opts, null);
    return out.toOwnedSlice(gpa);
}

/// The source with each NUL as U+FFFD, as the spec asks. The offsets of
/// the events count the three bytes of each U+FFFD.
pub fn clean(a: Allocator, s: []const u8) ![]const u8 {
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
    meter: *Meter,
    out: std.ArrayList(Event) = .empty,

    fn add(w: *Walk, e: Event) !void {
        try w.out.append(w.a, e);
    }

    fn inlineText(w: *Walk, n: *block.Node) !void {
        const c = n.content.items;
        const t = std.mem.trim(u8, c, " \t\n");
        const base = @intFromPtr(t.ptr) - @intFromPtr(c.ptr);
        try inlines.parse(.{ .a = w.a, .opts = w.opts, .refs = w.refs, .meter = w.meter, .segs = n.segs.items, .base = base }, t, &w.out);
    }

    /// The events of the tree under `root`, in a loop with no recursion:
    /// the depth of the tree can be the full nesting limit.
    fn walk(w: *Walk, root: *block.Node) !void {
        var n = root;
        while (true) {
            try w.enter(n);
            if (isContainer(n.kind) and n.first != null) {
                n = n.first.?;
                continue;
            }
            while (true) {
                try w.exit(n);
                if (n == root) return;
                if (n.next) |nx| {
                    n = nx;
                    break;
                }
                n = n.parent.?;
            }
        }
    }

    fn isContainer(k: block.Kind) bool {
        return k == .document or k == .quote or k == .list or k == .item;
    }

    fn listFlags(n: *block.Node) u8 {
        var f: u8 = 0;
        if (n.list.ordered) f |= ordered;
        if (n.list.tight) f |= tight;
        return f;
    }

    /// The exit of a container. A leaf has its exit from `enter`.
    fn exit(w: *Walk, n: *block.Node) !void {
        switch (n.kind) {
            .document => try w.add(.{ .kind = .document, .exit = true }),
            .quote => try w.add(.{ .kind = .quote, .exit = true }),
            .list => try w.add(.{ .kind = .list, .exit = true, .flags = listFlags(n) }),
            .item => try w.add(.{ .kind = .item, .exit = true }),
            else => {},
        }
    }

    /// A list and an item end at their last block, without the blank
    /// lines after it. A list can close before its last item, so this
    /// runs after the block pass.
    fn endOf(n0: *block.Node) u32 {
        var n = n0;
        while ((n.kind == .list or n.kind == .item) and n.last != null) n = n.last.?;
        return @max(n0.start, if (n == n0) n.end else @min(n.end, n0.end));
    }

    fn enter(w: *Walk, n: *block.Node) !void {
        const st = n.start;
        const en = endOf(n);
        switch (n.kind) {
            .document => try w.add(.{ .kind = .document, .start = st, .end = en }),
            .quote => try w.add(.{ .kind = .quote, .start = st, .end = en }),
            .list => {
                const marker: u32 = if (n.list.ordered) n.list.delim else n.list.bullet;
                try w.add(.{ .kind = .list, .start = st, .end = en, .n = n.list.start, .flags = listFlags(n), .url = markerText(marker) });
            },
            .item => {
                try w.add(.{ .kind = .item, .start = st, .end = en });
                if (w.opts.gfm.tasklist) {
                    if (n.first) |fc| {
                        if (fc.kind == .paragraph) {
                            if (taskMarker(fc)) |t| {
                                try w.add(.{ .kind = .task, .start = t.start, .end = t.end, .n = t.state });
                                try w.add(.{ .kind = .task, .exit = true });
                            }
                        }
                    }
                }
            },
            .paragraph => {
                try w.add(.{ .kind = .paragraph, .start = st, .end = en });
                try w.inlineText(n);
                try w.add(.{ .kind = .paragraph, .exit = true });
            },
            .heading => {
                try w.add(.{ .kind = .heading, .start = st, .end = en, .n = n.level });
                try w.inlineText(n);
                try w.add(.{ .kind = .heading, .exit = true, .n = n.level });
            },
            .code_block => {
                const info = try scan.unescape(w.a, n.info);
                try w.add(.{ .kind = .code_block, .start = st, .end = en, .url = info, .flags = if (n.fenced) fenced else 0 });
                try w.literal(n);
                try w.add(.{ .kind = .code_block, .exit = true, .flags = if (n.fenced) fenced else 0 });
            },
            .html_block => {
                try w.add(.{ .kind = .html_block, .start = st, .end = en });
                try w.literal(n);
                try w.add(.{ .kind = .html_block, .exit = true });
            },
            .rule => {
                try w.add(.{ .kind = .rule, .start = st, .end = en });
                try w.add(.{ .kind = .rule, .exit = true });
            },
            .table => {
                try w.add(.{ .kind = .table, .start = st, .end = en });
                for (n.rows.items, 0..) |row, r| {
                    const f: u8 = if (r == 0) head else 0;
                    try w.add(.{ .kind = .row, .start = row.start, .end = row.end, .flags = f });
                    for (row.cells, 0..) |cell, k| {
                        const al: u32 = @backingInt(n.aligns[k]);
                        try w.add(.{ .kind = .cell, .start = cell.src, .end = cell.src + @as(u32, @intCast(cell.text.len)), .n = al, .flags = f });
                        const segs = [_]block.Seg{.{ .c = 0, .s = cell.src }};
                        try inlines.parse(.{ .a = w.a, .opts = w.opts, .refs = w.refs, .meter = w.meter, .segs = &segs, .cell = true }, cell.text, &w.out);
                        try w.add(.{ .kind = .cell, .exit = true, .n = al, .flags = f });
                    }
                    try w.add(.{ .kind = .row, .exit = true, .flags = f });
                }
                try w.add(.{ .kind = .table, .exit = true });
            },
        }
    }

    /// The text of a code block or an HTML block as one text event.
    fn literal(w: *Walk, n: *block.Node) !void {
        const c = n.content.items;
        if (c.len == 0) return;
        // The last `\n` of the text can be past the end of the source.
        const end = @min(block.srcPos(n.segs.items, c.len), n.end);
        const start = @min(block.srcPos(n.segs.items, 0), end);
        try w.add(.{ .kind = .text, .text = c, .start = start, .end = end });
    }
};

/// Checks the rules of a list of events of `src`: each enter has its
/// exit, each range is inside the source with its start before its end,
/// the starts of the enters and the leaves do not go back, and each range
/// is inside the range of the enter around it. The fuzzer and the tests
/// use it.
pub fn checkEvents(src_len: usize, ev: []const Event) error{BadEvents}!void {
    var stack: [4096]Event = undefined;
    var depth: usize = 0;
    var last_start: u32 = 0;
    for (ev) |e| {
        if (e.exit) {
            if (depth == 0 or stack[depth - 1].kind != e.kind) return error.BadEvents;
            depth -= 1;
            continue;
        }
        if (e.start > e.end or e.end > src_len) return error.BadEvents;
        if (e.start < last_start) return error.BadEvents;
        last_start = e.start;
        if (depth > 0) {
            const p = stack[depth - 1];
            if (e.start < p.start or e.end > p.end) return error.BadEvents;
        }
        if (!e.kind.leaf()) {
            if (depth == stack.len) return error.BadEvents;
            stack[depth] = e;
            depth += 1;
        }
    }
    if (depth != 0) return error.BadEvents;
}

fn markerText(c: u32) []const u8 {
    return switch (c) {
        '-' => "-",
        '+' => "+",
        '*' => "*",
        '.' => ".",
        ')' => ")",
        else => "",
    };
}

/// The task marker of GFM at the start of the paragraph `p` of an item:
/// `[ ]`, `[x]`, or `[X]` and white space. The marker goes out of the
/// text of the paragraph.
fn taskMarker(p: *block.Node) ?struct { state: u32, start: u32, end: u32 } {
    const s = p.content.items;
    if (s.len < 4 or s[0] != '[' or s[2] != ']') return null;
    const state: u32 = switch (s[1]) {
        ' ' => 1,
        'x', 'X' => 2,
        else => return null,
    };
    if (!(s[3] == ' ' or s[3] == '\t' or s[3] == '\n')) return null;
    const start = block.srcPos(p.segs.items, 0);
    const end = block.srcPos(p.segs.items, 3);
    var k: usize = 3;
    while (k < s.len and (s[k] == ' ' or s[k] == '\t')) k += 1;
    block.dropFront(p, k);
    return .{ .state = state, .start = start, .end = end };
}

test {
    _ = block;
    _ = inlines;
    _ = html;
    _ = scan;
    _ = entities;
    _ = @import("tests.zig");
}
