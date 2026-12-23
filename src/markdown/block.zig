//! The block pass of the Markdown reader: the strategy of appendix A of
//! the CommonMark spec 0.31.2. Each line goes through three steps:
//!
//! 1. Match the open containers (block quotes, list items, code, HTML,
//!    paragraphs) from the root down. Each one that the line continues
//!    eats its prefix: a `>`, the indent of an item, the indent of code.
//! 2. Open new blocks on the rest of the line: block quotes, headings,
//!    fences, HTML blocks, setext underlines, thematic breaks, list
//!    items, indented code, and with GFM the delimiter row of a table.
//! 3. Close the containers that the line did not match, unless the line
//!    is a lazy line of a paragraph, and add the rest of the line to the
//!    deepest open block, or start a paragraph with it.
//!
//! The columns follow tab stops of 4, and a tab that a prefix eats in
//! part leaves its other columns as spaces in the content. The blocks are
//! a tree of nodes in the arena of the read; a leaf keeps its text in a
//! buffer of its own, one line after the other, each with its `\n`. The
//! inline pass reads those buffers after the last line, when each link
//! reference definition is known.
//!
//! When a paragraph closes, the link reference definitions at its start
//! go into the map of the read, and an empty paragraph goes away. When a
//! list closes, it is tight when no item ends with a blank line before
//! the next item and no block of an item ends with one before the next
//! block.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const bytescan = @import("bytescan");
const scan = @import("scan.zig");
const markdown = @import("markdown.zig");

const Allocator = std.mem.Allocator;

pub const Kind = enum { document, quote, list, item, paragraph, heading, code_block, html_block, rule, table };

pub const Align = enum(u8) { none, left, center, right };

pub const ListData = struct {
    ordered: bool = false,
    bullet: u8 = 0,
    delim: u8 = 0,
    start: u32 = 1,
    marker_offset: usize = 0,
    padding: usize = 0,
    tight: bool = true,
};

pub const Node = struct {
    kind: Kind,
    parent: ?*Node = null,
    first: ?*Node = null,
    last: ?*Node = null,
    next: ?*Node = null,
    prev: ?*Node = null,
    open: bool = true,
    /// The count of containers above the node.
    depth: u32 = 0,
    last_line_blank: bool = false,
    start_line: usize = 0,
    /// The byte range of the block in the source.
    start: u32 = 0,
    end: u32 = 0,
    /// The text of a leaf, one line after the other with its `\n`.
    content: std.ArrayList(u8) = .empty,
    /// The map from the offsets of `content` to the source: one entry
    /// at the start of each piece that the source has in one run.
    segs: std.ArrayList(Seg) = .empty,
    list: ListData = .{},
    level: u8 = 0,
    setext: bool = false,
    fenced: bool = false,
    fence_char: u8 = 0,
    fence_len: usize = 0,
    fence_offset: usize = 0,
    info: []const u8 = "",
    html_type: u8 = 0,
    /// A table: the alignment of each column, and the cells of each row,
    /// the head row first.
    aligns: []Align = &.{},
    rows: std.ArrayList(Row) = .empty,
    /// A task of a list item: 0 none, 1 open, 2 done.
    task: u8 = 0,
};

pub const Def = struct { url: []const u8, title: []const u8 };

/// An offset `c` of the text of a leaf is at `s` in the source.
pub const Seg = struct { c: u32, s: u32 };

/// The source offset of the offset `c` of a text with the map `segs`.
pub fn srcPos(segs: []const Seg, c: usize) u32 {
    if (segs.len == 0) return 0;
    var lo: usize = 0;
    var hi: usize = segs.len;
    while (hi - lo > 1) {
        const mid = (lo + hi) / 2;
        if (segs[mid].c <= c) lo = mid else hi = mid;
    }
    const g = segs[lo];
    if (c < g.c) return g.s;
    return g.s + @as(u32, @intCast(c - g.c));
}

/// Removes the first `used` bytes of the text of a leaf and moves its
/// map and its start with them.
pub fn dropFront(n: *Node, used: usize) void {
    if (used == 0) return;
    const rest = n.content.items[used..];
    std.mem.copyForwards(u8, n.content.items[0..rest.len], rest);
    n.content.items.len = rest.len;
    const start = srcPos(n.segs.items, used);
    var k: usize = 0;
    var out: usize = 0;
    while (k < n.segs.items.len) : (k += 1) {
        const g = n.segs.items[k];
        const next_c = if (k + 1 < n.segs.items.len) n.segs.items[k + 1].c else std.math.maxInt(u32);
        if (next_c <= used) continue;
        if (g.c < used) {
            n.segs.items[out] = .{ .c = 0, .s = g.s + @as(u32, @intCast(used - g.c)) };
        } else {
            n.segs.items[out] = .{ .c = g.c - @as(u32, @intCast(used)), .s = g.s };
        }
        out += 1;
    }
    n.segs.items.len = out;
    n.start = start;
}

/// A cell of a table: its text and the source offset of the text.
pub const Cell = struct { text: []const u8, src: u32 };

pub const Row = struct { cells: []Cell, start: u32, end: u32 };

pub const Parser = struct {
    a: Allocator,
    opts: markdown.Options,
    meter: *markdown.Meter,
    root: *Node,
    current: *Node,
    refs: std.StringHashMapUnmanaged(Def) = .empty,
    src: []const u8 = "",
    line: []const u8 = "",
    line_number: usize = 0,
    /// The source range of the line, and the end of the line before it.
    line_start: usize = 0,
    line_end: usize = 0,
    prev_end: usize = 0,
    offset: usize = 0,
    column: usize = 0,
    first_nonspace: usize = 0,
    first_nonspace_column: usize = 0,
    indent: usize = 0,
    blank: bool = false,
    partially_consumed_tab: bool = false,

    pub fn init(a: Allocator, opts: markdown.Options, meter: *markdown.Meter) !Parser {
        const root = try a.create(Node);
        root.* = .{ .kind = .document };
        return .{ .a = a, .opts = opts, .meter = meter, .root = root, .current = root };
    }

    /// Reads the whole source and closes each block.
    pub fn run(p: *Parser, src: []const u8) !void {
        p.src = src;
        p.root.end = @intCast(src.len);
        var i: usize = 0;
        while (i < src.len) {
            var e = bytescan.find(comptime bytescan.Set.of("\n\r"), src, i);
            p.prev_end = p.line_end;
            p.line_start = i;
            p.line_end = e;
            try p.meter.spendBytes(e + 1 - i);
            try p.processLine(src[i..e]);
            if (e < src.len and src[e] == '\r' and e + 1 < src.len and src[e + 1] == '\n') e += 1;
            i = e + 1;
        }
        while (true) {
            const parent = p.current.parent;
            if (parent == null) break;
            try p.finalizeAt(p.current, p.line_end);
            p.current = parent.?;
        }
        p.root.open = false;
    }

    // ---- The state of a line ----

    fn peek(p: *const Parser, i: usize) u8 {
        return if (i < p.line.len) p.line[i] else '\n';
    }

    fn findFirstNonspace(p: *Parser) void {
        var chars_to_tab = 4 - p.column % 4;
        var i = p.offset;
        var col = p.column;
        while (i < p.line.len) {
            const c = p.line[i];
            if (c == ' ') {
                i += 1;
                col += 1;
                chars_to_tab -= 1;
                if (chars_to_tab == 0) chars_to_tab = 4;
            } else if (c == '\t') {
                i += 1;
                col += chars_to_tab;
                chars_to_tab = 4;
            } else break;
        }
        p.first_nonspace = i;
        p.first_nonspace_column = col;
        p.indent = col - p.column;
        p.blank = i >= p.line.len;
    }

    /// Eats `count` columns (a tab can count in part) or `count` bytes.
    fn advance(p: *Parser, count0: usize, columns: bool) void {
        var count = count0;
        while (count > 0 and p.offset < p.line.len) {
            if (p.line[p.offset] == '\t') {
                const chars_to_tab = 4 - p.column % 4;
                if (columns) {
                    p.partially_consumed_tab = chars_to_tab > count;
                    const n = @min(count, chars_to_tab);
                    p.column += n;
                    if (!p.partially_consumed_tab) p.offset += 1;
                    count -= n;
                } else {
                    p.partially_consumed_tab = false;
                    p.column += chars_to_tab;
                    p.offset += 1;
                    count -= 1;
                }
            } else {
                p.partially_consumed_tab = false;
                p.offset += 1;
                p.column += 1;
                count -= 1;
            }
        }
    }

    fn seg(p: *Parser, n: *Node, src_off: usize) !void {
        try n.segs.append(p.a, .{ .c = @intCast(n.content.items.len), .s = @intCast(src_off) });
    }

    fn addLine(p: *Parser, n: *Node) !void {
        if (p.partially_consumed_tab) {
            try p.seg(n, p.line_start + p.offset);
            p.offset += 1;
            const chars_to_tab = 4 - p.column % 4;
            try n.content.appendNTimes(p.a, ' ', chars_to_tab);
        }
        try p.seg(n, p.line_start + @min(p.offset, p.line.len));
        if (p.offset < p.line.len) try n.content.appendSlice(p.a, p.line[p.offset..]);
        try n.content.append(p.a, '\n');
    }

    // ---- The tree ----

    fn canContain(parent: Kind, child: Kind) bool {
        return switch (parent) {
            .document, .quote, .item => child != .item,
            .list => child == .item,
            else => false,
        };
    }

    fn addChild(p: *Parser, parent0: *Node, kind: Kind) !*Node {
        var parent = parent0;
        while (!canContain(parent.kind, kind)) {
            try p.finalize(parent);
            parent = parent.parent.?;
        }
        if (parent.depth + 1 > p.opts.max_nesting) return error.MarkdownNesting;
        const n = try p.a.create(Node);
        n.* = .{ .kind = kind, .parent = parent, .depth = parent.depth + 1, .start_line = p.line_number, .start = @intCast(p.line_start + @min(p.first_nonspace, p.line.len)) };
        if (parent.last) |l| {
            l.next = n;
            n.prev = l;
        } else parent.first = n;
        parent.last = n;
        return n;
    }

    fn unlink(n: *Node) void {
        const parent = n.parent.?;
        if (n.prev) |pr| pr.next = n.next else parent.first = n.next;
        if (n.next) |nx| nx.prev = n.prev else parent.last = n.prev;
    }

    fn endsWithBlankLine(n0: *Node) bool {
        var n = n0;
        while (true) {
            if (n.last_line_blank) return true;
            if (n.kind != .list and n.kind != .item) return false;
            n = n.last orelse return false;
        }
    }

    /// Closes `n` at the end of the line before this one.
    fn finalize(p: *Parser, n: *Node) !void {
        return p.finalizeAt(n, p.prev_end);
    }

    fn finalizeAt(p: *Parser, n: *Node, end: usize) !void {
        if (!n.open) return;
        n.open = false;
        n.end = @intCast(@max(end, n.start));
        // The text of a code block or an HTML block can start before the
        // first nonspace of its line: the indent, or a part of a tab.
        if ((n.kind == .code_block or n.kind == .html_block) and n.segs.items.len > 0) n.start = @min(n.start, n.segs.items[0].s);
        switch (n.kind) {
            .paragraph => {
                dropFront(n, try p.resolveRefs(n));
                if (isBlankText(n.content.items)) unlink(n);
            },
            .code_block => {
                if (!n.fenced) {
                    // Remove the blank lines at the end.
                    var c = n.content.items;
                    while (c.len > 0) {
                        const nl = std.mem.lastIndexOfScalar(u8, c[0 .. c.len - 1], '\n');
                        const start = if (nl) |k| k + 1 else 0;
                        if (!isBlankText(c[start..])) break;
                        c = c[0..start];
                    }
                    n.content.items.len = c.len;
                }
            },
            .list => {
                var tight = true;
                var item = n.first;
                outer: while (item) |it| : (item = it.next) {
                    if (it.last_line_blank and it.next != null) {
                        tight = false;
                        break;
                    }
                    var sub = it.first;
                    while (sub) |s| : (sub = s.next) {
                        if (endsWithBlankLine(s) and (it.next != null or s.next != null)) {
                            tight = false;
                            break :outer;
                        }
                    }
                }
                n.list.tight = tight;
            },
            else => {},
        }
    }

    // ---- Link reference definitions ----

    /// Reads the definitions at the start of the text of a paragraph and
    /// gives the count of bytes that they use.
    fn resolveRefs(p: *Parser, n: *Node) !usize {
        const s = n.content.items;
        var pos: usize = 0;
        while (pos < s.len and s[pos] == '[') {
            const used = try p.refDef(s, pos) orelse break;
            pos = used;
        }
        return pos;
    }

    fn refDef(p: *Parser, s: []const u8, start: usize) !?usize {
        const label = scan.linkLabel(s, start) orelse return null;
        var i = label.end;
        if (i >= s.len or s[i] != ':') return null;
        i = scan.spnl(s, i + 1);
        const dest = scan.linkDest(s, i) orelse return null;
        if (dest.end == i and !(i < s.len and s[i] == '<')) return null;
        i = dest.end;
        const before_title = i;
        var title: []const u8 = "";
        var end: ?usize = null;
        const t0 = scan.spnl(s, i);
        if (t0 > i) {
            if (scan.linkTitle(s, t0)) |t| {
                if (lineEnd(s, t.end)) |e| {
                    title = t.text;
                    end = e;
                }
            }
        }
        if (end == null) {
            end = lineEnd(s, before_title) orelse return null;
        }
        const key = try scan.normalizeLabel(p.a, label.text);
        if (key.len == 0) return null;
        // getOrPut: the parser goes away with the error.
        const gop = try p.refs.getOrPut(p.a, key);
        if (!gop.found_existing) {
            gop.value_ptr.* = .{ .url = try p.a.dupe(u8, try scan.unescape(p.a, dest.text)), .title = try p.a.dupe(u8, try scan.unescape(p.a, title)) };
            // The text of the paragraph moves after this, so the strings are copies.
        }
        return end.?;
    }

    /// The index after the end of the line at `i` when only spaces and
    /// tabs follow `i` on it.
    fn lineEnd(s: []const u8, i: usize) ?usize {
        var j = i;
        while (j < s.len and scan.isSpaceOrTab(s[j])) j += 1;
        if (j >= s.len) return j;
        if (s[j] == '\n') return j + 1;
        return null;
    }

    // ---- The steps of a line ----

    fn processLine(p: *Parser, line: []const u8) !void {
        p.line = line;
        p.line_number += 1;
        p.offset = 0;
        p.column = 0;
        p.blank = false;
        p.partially_consumed_tab = false;

        var all_matched = true;
        const last_matched = try p.checkOpenBlocks(&all_matched) orelse return;
        var container = last_matched;
        try p.openNewBlocks(&container, all_matched);
        try p.addText(container, last_matched);
    }

    /// Step 1. Gives the deepest container that the line matched, or null
    /// when a closing fence used the whole line.
    fn checkOpenBlocks(p: *Parser, all_matched: *bool) !?*Node {
        var container = p.root;
        while (container.last) |child| {
            if (!child.open) break;
            container = child;
            // A line checks each open container: deep containers and many
            // lazy lines cost their work.
            try p.meter.spendBytes(4);
            p.findFirstNonspace();
            const matched = switch (container.kind) {
                .quote => p.quotePrefix(),
                .item => p.itemPrefix(container),
                .code_block => blk: {
                    if (container.fenced) {
                        if (p.closingFence(container)) {
                            try p.finalizeAt(container, p.line_end);
                            p.current = container.parent.?;
                            return null;
                        }
                        var k = container.fence_offset;
                        while (k > 0 and scan.isSpaceOrTab(p.peek(p.offset))) : (k -= 1) p.advance(1, true);
                        break :blk true;
                    }
                    if (p.indent >= 4) {
                        p.advance(4, true);
                        break :blk true;
                    }
                    if (p.blank) {
                        p.advance(p.first_nonspace - p.offset, false);
                        break :blk true;
                    }
                    break :blk false;
                },
                .html_block => container.html_type <= 5 or !p.blank,
                .paragraph, .table => !p.blank,
                .heading, .rule => false,
                .document, .list => true,
            };
            if (!matched) {
                all_matched.* = false;
                return container.parent.?;
            }
        }
        return container;
    }

    fn quotePrefix(p: *Parser) bool {
        if (p.indent <= 3 and p.peek(p.first_nonspace) == '>') {
            p.advance(p.indent + 1, true);
            if (scan.isSpaceOrTab(p.peek(p.offset))) p.advance(1, true);
            return true;
        }
        return false;
    }

    fn itemPrefix(p: *Parser, item: *Node) bool {
        const need = item.list.marker_offset + item.list.padding;
        if (p.indent >= need) {
            p.advance(need, true);
            return true;
        }
        if (p.blank and item.first != null) {
            p.advance(p.first_nonspace - p.offset, false);
            return true;
        }
        return false;
    }

    fn closingFence(p: *Parser, n: *Node) bool {
        if (p.indent > 3) return false;
        var i = p.first_nonspace;
        if (p.peek(i) != n.fence_char) return false;
        const st = i;
        while (i < p.line.len and p.line[i] == n.fence_char) i += 1;
        if (i - st < n.fence_len) return false;
        while (i < p.line.len and scan.isSpaceOrTab(p.line[i])) i += 1;
        return i >= p.line.len;
    }

    /// Step 2.
    fn openNewBlocks(p: *Parser, container: **Node, all_matched: bool) !void {
        var maybe_lazy = p.current.kind == .paragraph;
        while (container.*.kind != .code_block and container.*.kind != .html_block) {
            p.findFirstNonspace();
            const indented = p.indent >= 4;
            const c = p.peek(p.first_nonspace);
            const ck = container.*.kind;
            const fs = p.first_nonspace;
            const atx = if (!indented) atxStart(p.line, fs) else null;
            const fence = if (!indented) fenceStart(p.line, fs) else null;
            const html_t = if (!indented and c == '<') scan.htmlBlockStart(p.line, fs, ck == .paragraph) else null;
            const setext = if (!indented and ck == .paragraph) setextLevel(p.line, fs) else null;
            const marker = if ((!indented or ck == .list) and p.indent < 4) listMarker(p.line, fs, ck == .paragraph) else null;
            if (!indented and c == '>') {
                p.advance(p.first_nonspace + 1 - p.offset, false);
                if (scan.isSpaceOrTab(p.peek(p.offset))) p.advance(1, true);
                container.* = try p.addChild(container.*, .quote);
            } else if (atx) |level| {
                p.advance(p.first_nonspace + level - p.offset, false);
                container.* = try p.addChild(container.*, .heading);
                container.*.level = @intCast(level);
            } else if (fence) |len| {
                const n = try p.addChild(container.*, .code_block);
                n.fenced = true;
                n.fence_char = c;
                n.fence_len = len;
                n.fence_offset = p.first_nonspace - p.offset;
                n.info = std.mem.trim(u8, p.line[p.first_nonspace + len ..], " \t");
                p.advance(p.line.len - p.offset, false);
                container.* = n;
            } else if (html_t) |t| {
                container.* = try p.addChild(container.*, .html_block);
                container.*.html_type = t;
            } else if (setext) |level| {
                const n = container.*;
                dropFront(n, try p.resolveRefs(n));
                if (!isBlankText(n.content.items)) {
                    n.kind = .heading;
                    n.level = level;
                    n.setext = true;
                    p.advance(p.line.len - p.offset, false);
                }
            } else if (!indented and !(ck == .paragraph and !all_matched) and thematicBreak(p.line, p.first_nonspace)) {
                container.* = try p.addChild(container.*, .rule);
                p.advance(p.line.len - p.offset, false);
            } else if (marker) |m| {
                var data = m;
                const marker_len = data.padding;
                p.advance(p.first_nonspace + marker_len - p.offset, false);
                const save_partial = p.partially_consumed_tab;
                const save_offset = p.offset;
                const save_column = p.column;
                while (p.column - save_column <= 5 and scan.isSpaceOrTab(p.peek(p.offset))) p.advance(1, true);
                const spaces = p.column - save_column;
                if (spaces >= 5 or spaces < 1 or p.offset >= p.line.len) {
                    data.padding = marker_len + 1;
                    p.offset = save_offset;
                    p.column = save_column;
                    p.partially_consumed_tab = save_partial;
                    if (spaces > 0) p.advance(1, true);
                } else {
                    data.padding = marker_len + spaces;
                }
                data.marker_offset = p.indent;
                if (ck != .list or !listsMatch(container.*.list, data)) {
                    container.* = try p.addChild(container.*, .list);
                    container.*.list = data;
                }
                container.* = try p.addChild(container.*, .item);
                container.*.list = data;
            } else if (indented and !maybe_lazy and !p.blank) {
                p.advance(4, true);
                container.* = try p.addChild(container.*, .code_block);
            } else if (p.opts.gfm.table and !indented and ck == .paragraph and try p.tableStart(container)) {
                // The table is the container now.
            } else break;
            switch (container.*.kind) {
                .paragraph, .heading, .code_block, .table => break,
                else => {},
            }
            maybe_lazy = false;
        }
    }

    /// Step 3.
    fn addText(p: *Parser, container0: *Node, last_matched: *Node) !void {
        var container = container0;
        p.findFirstNonspace();
        if (p.blank) {
            if (container.last) |l| l.last_line_blank = true;
        }
        const lb = p.blank and switch (container.kind) {
            .quote, .heading, .rule => false,
            .code_block => !container.fenced,
            .item => !(container.first == null and container.start_line == p.line_number),
            else => true,
        };
        container.last_line_blank = lb;
        var up = container.parent;
        while (up) |u| : (up = u.parent) u.last_line_blank = false;

        if (p.current != last_matched and container == last_matched and !p.blank and p.current.kind == .paragraph) {
            try p.addLine(p.current);
            return;
        }
        while (p.current != last_matched) {
            const parent = p.current.parent.?;
            try p.finalize(p.current);
            p.current = parent;
        }
        switch (container.kind) {
            .code_block => {
                // The opening line of a fence gave only the info string.
                if (!(container.fenced and container.start_line == p.line_number)) try p.addLine(container);
            },
            .html_block => {
                try p.addLine(container);
                if (container.html_type <= 5 and scan.htmlBlockEnd(container.html_type, p.line[@min(p.first_nonspace, p.line.len)..])) {
                    try p.finalizeAt(container, p.line_end);
                    container = container.parent.?;
                }
            },
            .heading => {
                if (!container.setext) {
                    const text = atxContent(p.line[p.first_nonspace..]);
                    if (text.len > 0) {
                        try p.seg(container, p.line_start + (@intFromPtr(text.ptr) - @intFromPtr(p.line.ptr)));
                        try container.content.appendSlice(p.a, text);
                    }
                }
            },
            .table => {
                if (!p.blank) try p.tableRow(container, p.line[p.first_nonspace..]);
            },
            .paragraph => if (!p.blank) try p.addLine(container),
            else => {
                if (!p.blank) {
                    container = try p.addChild(container, .paragraph);
                    p.advance(p.first_nonspace - p.offset, false);
                    try p.addLine(container);
                }
            },
        }
        p.current = container;
    }

    // ---- Tables (GFM) ----

    /// A delimiter row under a paragraph whose last line has as many
    /// cells: the last line becomes the head of a new table.
    fn tableStart(p: *Parser, container: **Node) !bool {
        const para = container.*;
        const row = p.line[p.first_nonspace..];
        var aligns: std.ArrayList(Align) = .empty;
        if (!try delimiterRow(p.a, row, &aligns)) return false;
        const c = para.content.items;
        if (c.len == 0) return false;
        const nl = std.mem.lastIndexOfScalar(u8, c[0 .. c.len - 1], '\n');
        const head_start = if (nl) |k| k + 1 else 0;
        const head_line = std.mem.trim(u8, c[head_start .. c.len - 1], " \t");
        // The head line is a copy in the paragraph: its source offset
        // comes from the map of the paragraph.
        const base = srcPos(para.segs.items, head_start);
        const line_ptr = @intFromPtr(c.ptr) + head_start;
        const head = try splitCells(p.a, head_line, base, line_ptr);
        if (head.len != aligns.items.len) return false;
        if (std.mem.indexOfScalar(u8, row, '|') == null and std.mem.indexOfScalar(u8, head_line, '|') == null) return false;
        para.content.items.len = head_start;
        const parent = para.parent.?;
        const head_src: u32 = base + @as(u32, @intCast(@intFromPtr(head_line.ptr) - line_ptr));
        try p.finalizeAt(para, if (head_src > 0) head_src - 1 else 0);
        const t = try p.addChild(parent, .table);
        t.start = head_src;
        t.aligns = aligns.items;
        try t.rows.append(p.a, .{ .cells = head, .start = head_src, .end = head_src + @as(u32, @intCast(head_line.len)) });
        p.advance(p.line.len - p.offset, false);
        container.* = t;
        return true;
    }

    fn tableRow(p: *Parser, t: *Node, line: []const u8) !void {
        const trimmed = std.mem.trim(u8, line, " \t");
        const cells = try splitCells(p.a, trimmed, 0, @intFromPtr(p.src.ptr));
        const end: u32 = @intCast(@intFromPtr(trimmed.ptr) + trimmed.len - @intFromPtr(p.src.ptr));
        const row = try p.a.alloc(Cell, t.aligns.len);
        for (row, 0..) |*cell, k| cell.* = if (k < cells.len) cells[k] else .{ .text = "", .src = end };
        try t.rows.append(p.a, .{ .cells = row, .start = @intCast(@intFromPtr(trimmed.ptr) - @intFromPtr(p.src.ptr)), .end = end });
    }
};

// ---- Line scanners of the block starts ----

fn isBlankText(s: []const u8) bool {
    for (s) |c| if (c != ' ' and c != '\t' and c != '\n') return false;
    return true;
}

/// The level of an ATX heading at `s[i]`, or null.
fn atxStart(s: []const u8, i: usize) ?usize {
    var j = i;
    while (j < s.len and s[j] == '#') j += 1;
    const n = j - i;
    if (n == 0 or n > 6) return null;
    if (j < s.len and !scan.isSpaceOrTab(s[j])) return null;
    return n;
}

/// The text of an ATX heading after its opening sequence, without the
/// closing sequence.
fn atxContent(s0: []const u8) []const u8 {
    var s = std.mem.trim(u8, s0, " \t");
    var e = s.len;
    while (e > 0 and s[e - 1] == '#') e -= 1;
    if (e == 0) return "";
    if (e < s.len and scan.isSpaceOrTab(s[e - 1])) s = std.mem.trimEnd(u8, s[0..e], " \t");
    return s;
}

/// The length of the opening fence at `s[i]`, or null.
fn fenceStart(s: []const u8, i: usize) ?usize {
    if (i >= s.len or (s[i] != '`' and s[i] != '~')) return null;
    const c = s[i];
    var j = i;
    while (j < s.len and s[j] == c) j += 1;
    const n = j - i;
    if (n < 3) return null;
    if (c == '`' and std.mem.indexOfScalar(u8, s[j..], '`') != null) return null;
    return n;
}

/// The level of a setext underline at `s[i]`, or null.
fn setextLevel(s: []const u8, i: usize) ?u8 {
    if (i >= s.len or (s[i] != '=' and s[i] != '-')) return null;
    const c = s[i];
    var j = i;
    while (j < s.len and s[j] == c) j += 1;
    while (j < s.len and scan.isSpaceOrTab(s[j])) j += 1;
    if (j < s.len) return null;
    return if (c == '=') 1 else 2;
}

fn thematicBreak(s: []const u8, i: usize) bool {
    if (i >= s.len) return false;
    const c = s[i];
    if (c != '*' and c != '-' and c != '_') return false;
    var n: usize = 0;
    for (s[i..]) |x| {
        if (x == c) {
            n += 1;
        } else if (!scan.isSpaceOrTab(x)) return false;
    }
    return n >= 3;
}

/// A list marker at `s[i]`. `padding` has the length of the marker.
fn listMarker(s: []const u8, i: usize, interrupts_paragraph: bool) ?ListData {
    if (i >= s.len) return null;
    const c = s[i];
    var d: ListData = .{};
    var j = i;
    if (c == '*' or c == '-' or c == '+') {
        j += 1;
        d.bullet = c;
    } else if (std.ascii.isDigit(c)) {
        var n: u32 = 0;
        while (j < s.len and std.ascii.isDigit(s[j]) and j - i < 9) : (j += 1) n = n * 10 + (s[j] - '0');
        if (j >= s.len or (s[j] != '.' and s[j] != ')')) return null;
        d.ordered = true;
        d.delim = s[j];
        d.start = n;
        j += 1;
        if (interrupts_paragraph and n != 1) return null;
    } else return null;
    if (j < s.len and !scan.isSpaceOrTab(s[j])) return null;
    if (interrupts_paragraph) {
        var k = j;
        while (k < s.len and scan.isSpaceOrTab(s[k])) k += 1;
        if (k >= s.len) return null;
    }
    d.padding = j - i;
    return d;
}

fn listsMatch(a: ListData, b: ListData) bool {
    return a.ordered == b.ordered and a.delim == b.delim and a.bullet == b.bullet;
}

/// A delimiter row of a table: cells of `:?-+:?`, with pipes between.
fn delimiterRow(a: Allocator, row0: []const u8, aligns: *std.ArrayList(Align)) !bool {
    var row = std.mem.trim(u8, row0, " \t");
    if (row.len == 0) return false;
    if (row[0] == '|') row = row[1..];
    if (row.len > 0 and row[row.len - 1] == '|') row = row[0 .. row.len - 1];
    var it = std.mem.splitScalar(u8, row, '|');
    while (it.next()) |cell0| {
        const cell = std.mem.trim(u8, cell0, " \t");
        if (cell.len == 0) return false;
        var s = cell;
        const left = s[0] == ':';
        if (left) s = s[1..];
        const right = s.len > 0 and s[s.len - 1] == ':';
        if (right) s = s[0 .. s.len - 1];
        if (s.len == 0) return false;
        for (s) |x| if (x != '-') return false;
        try aligns.append(a, if (left and right) .center else if (left) .left else if (right) .right else .none);
    }
    return aligns.items.len > 0;
}

/// The cells of a row: split at each pipe that no backslash escapes,
/// without a pipe at the start and at the end. A `\|` stays in the
/// cell: the inline pass reads it as an escape, also in a code span.
/// The source offset of a cell is `base` plus the distance of the cell
/// from the address `from`.
fn splitCells(a: Allocator, row0: []const u8, base: u32, from: usize) ![]Cell {
    var row = row0;
    if (row.len > 0 and row[0] == '|') row = row[1..];
    if (row.len > 0 and row[row.len - 1] == '|' and !(row.len > 1 and row[row.len - 2] == '\\')) row = row[0 .. row.len - 1];
    var cells: std.ArrayList(Cell) = .empty;
    var start: usize = 0;
    var i: usize = 0;
    while (i <= row.len) : (i += 1) {
        if (i < row.len and row[i] == '\\' and i + 1 < row.len) {
            i += 1;
            continue;
        }
        if (i == row.len or row[i] == '|') {
            const cell = std.mem.trim(u8, row[start..i], " \t");
            try cells.append(a, .{ .text = cell, .src = base + @as(u32, @intCast(@intFromPtr(cell.ptr) - from)) });
            start = i + 1;
        }
    }
    return cells.items;
}

test "block: atx content and markers" {
    try std.testing.expectEqualStrings("foo", atxContent(" foo ##"));
    try std.testing.expectEqualStrings("foo#", atxContent(" foo#"));
    try std.testing.expectEqualStrings("", atxContent(" ###"));
    try std.testing.expect(thematicBreak("- - -", 0));
    try std.testing.expectEqual(@as(u32, 3), listMarker("3. x", 0, false).?.start);
    try std.testing.expect(listMarker("2. x", 0, true) == null);
}
