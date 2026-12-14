//! The screen of the TUI kit: a grid of cells that a program draws into,
//! and three outputs of it.
//!
//! A program clears the screen and draws the whole frame with `put` and
//! `fill` each time, with no I/O. `flush` then compares each cell with
//! the frame before and writes only the cells that changed: a cursor
//! move at the start of each run of changed cells, an SGR sequence when
//! the style changes, and the characters. So a frame with no change
//! writes nothing, and the screen does not flicker. A resize or
//! `invalidate` makes the next flush write each cell.
//!
//! A color is 24-bit RGB or the default of the terminal. `flush` steps
//! it down to the depth of the terminal: the 6x6x6 cube and the gray
//! ramp of 256 colors, the nearest of the 16 ANSI colors, or no color.
//! Bold, dim, and reverse stay in each depth, so a program gives each
//! state a second cue besides its color. With `ascii`, each character of
//! a box, a bar, or a sparkline becomes an ASCII character.
//!
//! `plain` gives the characters of the screen, one line for each row, for
//! a test or a text copy. `svg` gives a picture of the screen: a rect for
//! each run of a background, and a `text` element for each run of a
//! style, stretched to its columns, so the columns stay in place with any
//! monospace font. A theme gives the default colors, so one screen has a
//! light and a dark picture.
//!
//! A cell holds one grapheme cluster (`text/seg.zig`): its first code
//! point and the UTF-8 bytes of the rest, such as a combining mark, a
//! skin tone, or the parts of an emoji sequence. A cluster takes the
//! columns of `seg.clusterWidth`: a wide cluster, such as a Han
//! character or an emoji, fills its cell and the cell after it, which
//! has width 0 and writes nothing. A write over one half of a wide
//! cluster blanks the other half, so a row never holds half of one. A
//! wide cluster that does not fit at the right edge is a space.
//!
//! `put` writes a text with letters of right-to-left scripts in its
//! visual order: the levels of `text/bidi.zig` (UAX #9) with the
//! direction of the first strong letter, the clusters reordered by L2,
//! and a mirrored bracket at an odd level (L4). A cluster keeps its code
//! points in logical order. So a terminal with no bidi of its own shows
//! Hebrew and Arabic as a reader reads them.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Writer = std.Io.Writer;
const seg = @import("../text/seg.zig");
const bidi = @import("../text/bidi.zig");

pub const Style = struct {
    /// 24-bit RGB, or null for the default of the terminal.
    fg: ?u24 = null,
    bg: ?u24 = null,
    bold: bool = false,
    dim: bool = false,
    reverse: bool = false,

    fn eql(a: Style, b: Style) bool {
        return std.meta.eql(a, b);
    }
};

pub const Cell = struct {
    ch: u21 = ' ',
    style: Style = .{},
    /// The UTF-8 bytes of the code points after `ch` in its cluster.
    more: [max_more]u8 = @splat(0),
    more_len: u8 = 0,
    /// 1, 2 for the first cell of a wide cluster, or 0 for the cell
    /// after it.
    width: u2 = 1,

    pub const max_more = 24;

    fn same(a: Cell, b: Cell) bool {
        return a.ch == b.ch and a.width == b.width and a.style.eql(b.style) and
            std.mem.eql(u8, a.more[0..a.more_len], b.more[0..b.more_len]);
    }

    /// The code points after `ch`.
    pub fn rest(c: *const Cell) []const u8 {
        return c.more[0..c.more_len];
    }

    /// Writes the cluster of the cell, or its ASCII form.
    fn write(c: *const Cell, out: *Writer, ascii: bool) Writer.Error!void {
        var b: [4]u8 = undefined;
        if (ascii) {
            const n = std.unicode.utf8Encode(asciiOf(c.ch), &b) catch 1;
            try out.writeAll(b[0..n]);
            if (c.width == 2) try out.writeByte(' ');
            return;
        }
        const n = std.unicode.utf8Encode(c.ch, &b) catch 1;
        try out.writeAll(b[0..n]);
        try out.writeAll(c.rest());
    }
};

pub const Depth = enum { truecolor, c256, c16, mono };

pub const Screen = struct {
    gpa: std.mem.Allocator,
    w: u16,
    h: u16,
    cells: []Cell,
    /// The cells of the last flush.
    prev: []Cell,
    /// True when the next flush writes each cell.
    fresh: bool = true,

    pub fn init(gpa: std.mem.Allocator, w: u16, h: u16) std.mem.Allocator.Error!Screen {
        const n = @as(usize, w) * h;
        const cells = try gpa.alloc(Cell, n);
        errdefer gpa.free(cells);
        const prev = try gpa.alloc(Cell, n);
        @memset(cells, .{});
        @memset(prev, .{});
        return .{ .gpa = gpa, .w = w, .h = h, .cells = cells, .prev = prev };
    }

    pub fn deinit(s: *Screen) void {
        s.gpa.free(s.cells);
        s.gpa.free(s.prev);
    }

    /// A new size: the cells are blank and the next flush writes each one.
    pub fn resize(s: *Screen, w: u16, h: u16) std.mem.Allocator.Error!void {
        if (w == s.w and h == s.h) return;
        const n = @as(usize, w) * h;
        const cells = try s.gpa.alloc(Cell, n);
        errdefer s.gpa.free(cells);
        const prev = try s.gpa.alloc(Cell, n);
        s.gpa.free(s.cells);
        s.gpa.free(s.prev);
        s.cells, s.prev, s.w, s.h = .{ cells, prev, w, h };
        @memset(s.cells, .{});
        @memset(s.prev, .{});
        s.fresh = true;
    }

    pub fn invalidate(s: *Screen) void {
        s.fresh = true;
    }

    pub fn clear(s: *Screen, style: Style) void {
        @memset(s.cells, .{ .style = style });
    }

    pub fn at(s: *Screen, x: u16, y: u16) ?*Cell {
        if (x >= s.w or y >= s.h) return null;
        return &s.cells[@as(usize, y) * s.w + x];
    }

    /// Writes `text` from column `x` of row `y`, cut at the right edge.
    /// Gives the count of columns written. A C0 control, DEL, or C1
    /// control is a space, and a byte that is not UTF-8 is U+FFFD: the
    /// text can come from another program, and a cell goes to the
    /// terminal as it is.
    pub fn put(s: *Screen, x: u16, y: u16, text: []const u8, style: Style) u16 {
        return s.putUpTo(x, y, text, style, s.w);
    }

    /// `put` that stops at column `end`.
    pub fn putUpTo(s: *Screen, x: u16, y: u16, text: []const u8, style: Style, end: u16) u16 {
        if (y >= s.h) return 0;
        if (needsBidi(text)) {
            if (visual(s.gpa, text)) |v| {
                defer s.gpa.free(v);
                return s.putLogical(x, y, v, style, end);
            } else |_| {}
        }
        return s.putLogical(x, y, text, style, end);
    }

    fn putLogical(s: *Screen, x: u16, y: u16, text: []const u8, style: Style, end: u16) u16 {
        const stop = @min(end, s.w);
        var col = x;
        var i: usize = 0;
        while (i < text.len and col < stop) {
            var c: u21 = 0xfffd;
            var len: usize = 1;
            if (std.unicode.utf8ByteSequenceLength(text[i])) |n| {
                if (i + n <= text.len) {
                    if (std.unicode.utf8Decode(text[i..][0..n])) |d| {
                        c = d;
                        len = n;
                    } else |_| {}
                }
            } else |_| {}
            // A byte that is not UTF-8 is a cluster of its own.
            const e = if (c == 0xfffd and len == 1) i + 1 else @max(seg.graphemeEnd(text, i), i + len);
            const g = text[i..e];
            i = e;
            if (c < 0x20 or (c >= 0x7f and c <= 0x9f)) {
                s.set(col, y, .{ .style = style });
                col += 1;
                continue;
            }
            // U+FFFD for a byte that is not UTF-8 is one column.
            var w: usize = if (c == 0xfffd and len == 1) 1 else @min(seg.clusterWidth(g, .narrow), 2);
            if (w == 0) {
                // A mark with no base before it in the text joins the
                // cluster of the cell before, or stands alone.
                if (col > x) if (s.headBefore(col, y)) |h| {
                    appendMore(h, g);
                    continue;
                };
                w = 1;
            }
            if (col + w > stop) {
                s.set(col, y, .{ .style = style });
                col += 1;
                break;
            }
            var cell: Cell = .{ .ch = c, .style = style, .width = @intCast(w) };
            appendMore(&cell, g[len..]);
            s.set(col, y, cell);
            if (w == 2) s.set(col + 1, y, .{ .style = style, .width = 0 });
            col += @intCast(w);
        }
        return col - x;
    }

    /// The first cell of the cluster that ends before column `col`.
    fn headBefore(s: *Screen, col: u16, y: u16) ?*Cell {
        var x = col - 1;
        if (s.cells[@as(usize, y) * s.w + x].width == 0 and x > 0) x -= 1;
        return &s.cells[@as(usize, y) * s.w + x];
    }

    /// Writes a cell, and blanks the other half of a wide cluster that
    /// it covers.
    fn set(s: *Screen, x: u16, y: u16, c: Cell) void {
        const row = @as(usize, y) * s.w;
        const old = s.cells[row + x];
        if (old.width == 0 and x > 0) s.cells[row + x - 1] = .{ .style = s.cells[row + x - 1].style };
        if (old.width == 2 and x + 1 < s.w) s.cells[row + x + 1] = .{ .style = s.cells[row + x + 1].style };
        s.cells[row + x] = c;
    }

    /// `put` of a formatted text of at most 256 bytes.
    pub fn print(s: *Screen, x: u16, y: u16, style: Style, comptime fmt: []const u8, args: anytype) u16 {
        var buf: [256]u8 = undefined;
        const text = std.fmt.bufPrint(&buf, fmt, args) catch buf[0..];
        return s.put(x, y, text, style);
    }

    pub fn fill(s: *Screen, x: u16, y: u16, w: u16, h: u16, ch: u21, style: Style) void {
        var r = y;
        while (r < @min(y +| h, s.h)) : (r += 1) {
            var c = x;
            while (c < @min(x +| w, s.w)) : (c += 1) s.set(c, r, .{ .ch = ch, .style = style });
        }
    }

    /// Sets the style of the cells of a region and keeps their characters.
    pub fn restyle(s: *Screen, x: u16, y: u16, w: u16, style: Style) void {
        if (y >= s.h) return;
        var c = x;
        while (c < @min(x +| w, s.w)) : (c += 1) s.cells[@as(usize, y) * s.w + c].style = style;
    }

    /// Writes the cells that changed since the last flush.
    pub fn flush(s: *Screen, out: *Writer, depth: Depth, ascii: bool) Writer.Error!void {
        var cur: ?Style = null;
        var cx: u16 = std.math.maxInt(u16);
        var cy: u16 = std.math.maxInt(u16);
        if (s.fresh) try out.writeAll("\x1b[0m\x1b[2J");
        for (0..s.h) |yi| {
            const y: u16 = @intCast(yi);
            for (0..s.w) |xi| {
                const x: u16 = @intCast(xi);
                const i = yi * s.w + xi;
                const c = s.cells[i];
                if (!s.fresh and c.same(s.prev[i])) continue;
                // The first cell of a wide cluster writes both columns.
                if (c.width == 0) continue;
                // A write in the last cell makes many terminals wrap and
                // scroll the screen up one row, so that cell stays as it is.
                if (y + 1 == s.h and x + c.width >= s.w) continue;
                if (x != cx or y != cy) try out.print("\x1b[{d};{d}H", .{ y + 1, x + 1 });
                if (cur == null or !cur.?.eql(c.style)) {
                    try sgr(out, c.style, depth);
                    cur = c.style;
                }
                try c.write(out, ascii);
                cx = x + c.width;
                cy = y;
            }
        }
        if (cur != null) try out.writeAll("\x1b[0m");
        @memcpy(s.prev, s.cells);
        s.fresh = false;
    }

    /// The characters of the screen, one line for each row, with no
    /// spaces at the end of a line.
    pub fn plain(s: *const Screen, out: *Writer, ascii: bool) Writer.Error!void {
        for (0..s.h) |y| {
            const row = s.cells[y * s.w ..][0..s.w];
            var end: usize = s.w;
            while (end > 0 and row[end - 1].ch == ' ' and row[end - 1].more_len == 0) end -= 1;
            for (row[0..end]) |*c| if (c.width != 0) try c.write(out, ascii);
            try out.writeByte('\n');
        }
    }

    /// A picture of the screen in SVG, with the default colors of `theme`.
    pub fn svg(s: *const Screen, out: *Writer, theme: Theme) Writer.Error!void {
        const cw = 9;
        const ch = 19;
        const w = @as(u32, s.w) * cw + 2 * pad;
        const h = @as(u32, s.h) * ch + 2 * pad;
        try out.print(
            \\<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {d} {d}" width="{d}" height="{d}" role="img">
            \\<rect width="{d}" height="{d}" rx="6" fill="#{x:0>6}"/>
            \\<g font-family="ui-monospace, SFMono-Regular, Menlo, Consolas, 'DejaVu Sans Mono', monospace" font-size="15" xml:space="preserve">
            \\
        , .{ w, h, w, h, w, h, theme.bg });
        for (0..s.h) |yi| {
            const row = s.cells[yi * s.w ..][0..s.w];
            const top = pad + @as(u32, @intCast(yi)) * ch;
            // The runs of a background.
            var x: usize = 0;
            while (x < row.len) {
                const bg = colors(row[x].style, theme)[1];
                var e = x + 1;
                while (e < row.len and colors(row[e].style, theme)[1] == bg) e += 1;
                if (bg != theme.bg) try out.print("<rect x=\"{d}\" y=\"{d}\" width=\"{d}\" height=\"{d}\" fill=\"#{x:0>6}\"/>\n", .{ pad + x * cw, top, (e - x) * cw, ch, bg });
                x = e;
            }
            // A block element is a rect that fills its part of the cell,
            // so a chart has no gap with any font. Each word of one style
            // is a text, stretched to its columns: a space between two
            // texts keeps its column.
            x = 0;
            while (x < row.len) {
                const cell = row[x];
                const fg = colors(cell.style, theme)[0];
                // A horizontal line is a rect across the cell: 1 px for
                // `─`, 4 px for `━`, so a meter is a bar on a hairline.
                if (cell.ch == '─' or cell.ch == '━') {
                    const thick: u32 = if (cell.ch == '━') 4 else 1;
                    try out.print("<rect x=\"{d}\" y=\"{d}\" width=\"{d}\" height=\"{d}\" fill=\"#{x:0>6}\"/>\n", .{
                        pad + x * cw, top + ch / 2 - thick / 2, cw, thick, fg,
                    });
                    x += 1;
                    continue;
                }
                if (block(cell.ch)) |b| {
                    const bx = pad + x * cw;
                    try out.print("<rect x=\"{d}\" y=\"{d}\" width=\"{d}\" height=\"{d}\" fill=\"#{x:0>6}\"/>\n", .{
                        bx, top + ch - ((ch - 2) * b[1] + 7) / 8, (cw * b[0] + 7) / 8, ((ch - 2) * b[1] + 7) / 8, fg,
                    });
                    x += 1;
                    continue;
                }
                if (cell.ch == ' ' and cell.more_len == 0) {
                    x += 1;
                    continue;
                }
                // A cluster of more than one code point or of two columns
                // is a text of its own, stretched to its columns.
                var e = x + 1;
                if (single(cell)) {
                    while (e < row.len and row[e].ch != ' ' and single(row[e]) and block(row[e].ch) == null and row[e].style.eql(cell.style)) e += 1;
                } else if (cell.width == 2) e += 1;
                try out.print("<text x=\"{d}\" y=\"{d}\" fill=\"#{x:0>6}\" textLength=\"{d}\" lengthAdjust=\"spacingAndGlyphs\"{s}>", .{
                    pad + x * cw, top + 14, fg, (e - x) * cw, if (cell.style.bold) " font-weight=\"bold\"" else "",
                });
                for (row[x..e]) |c| if (c.width != 0) {
                    try xmlChar(out, c.ch);
                    try out.writeAll(c.rest());
                };
                try out.writeAll("</text>\n");
                x = e;
            }
        }
        try out.writeAll("</g>\n</svg>\n");
    }
};

const pad = 10;

/// True when `text` has a code point of a right-to-left class or an
/// explicit control of direction.
fn needsBidi(text: []const u8) bool {
    var i: usize = 0;
    while (i < text.len) {
        if (text[i] < 0x80) {
            i += 1;
            continue;
        }
        const d = seg.decode(text, i);
        i += d.len;
        switch (bidi.classOf(d.cp)) {
            .R, .AL, .AN, .RLE, .RLO, .RLI, .FSI, .LRE, .LRO, .LRI, .PDF, .PDI => return true,
            else => {},
        }
    }
    return false;
}

/// The clusters of `text` in visual order, in new memory of `gpa`.
fn visual(gpa: std.mem.Allocator, text: []const u8) ![]u8 {
    var cps: std.ArrayList(u21) = .empty;
    defer cps.deinit(gpa);
    var at: std.ArrayList(usize) = .empty;
    defer at.deinit(gpa);
    var i: usize = 0;
    while (i < text.len) {
        const d = seg.decode(text, i);
        try cps.append(gpa, d.cp);
        try at.append(gpa, i);
        i += d.len;
    }
    const levels = try gpa.alloc(u8, cps.items.len);
    defer gpa.free(levels);
    _ = try bidi.resolve(gpa, cps.items, .auto, levels);
    // The clusters, each with the level of its first code point.
    var starts: std.ArrayList(usize) = .empty;
    defer starts.deinit(gpa);
    var lv: std.ArrayList(u8) = .empty;
    defer lv.deinit(gpa);
    var k: usize = 0;
    i = 0;
    while (i < text.len) {
        while (at.items[k] < i) k += 1;
        try starts.append(gpa, i);
        try lv.append(gpa, levels[k]);
        i = @max(seg.graphemeEnd(text, i), i + 1);
    }
    try starts.append(gpa, text.len);
    const n = lv.items.len;
    const order = try gpa.alloc(usize, n);
    defer gpa.free(order);
    bidi.reorder(lv.items, order);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    for (order) |c| {
        const g = text[starts.items[c]..starts.items[c + 1]];
        const d = seg.decode(g, 0);
        if (lv.items[c] % 2 == 1) if (bidi.mirror(d.cp)) |m| {
            var b: [4]u8 = undefined;
            const len = std.unicode.utf8Encode(m, &b) catch 0;
            try out.appendSlice(gpa, b[0..len]);
            try out.appendSlice(gpa, g[d.len..]);
            continue;
        };
        try out.appendSlice(gpa, g);
    }
    return out.toOwnedSlice(gpa);
}

/// True for a cell of one code point and one column.
fn single(c: Cell) bool {
    return c.width == 1 and c.more_len == 0;
}

/// Adds the bytes of `g` to the cluster of `c`, when they fit and are
/// UTF-8.
fn appendMore(c: *Cell, g: []const u8) void {
    if (g.len == 0 or !std.unicode.utf8ValidateSlice(g)) return;
    if (c.more_len + g.len > Cell.max_more) return;
    @memcpy(c.more[c.more_len..][0..g.len], g);
    c.more_len += @intCast(g.len);
}

/// The eighths of the width and of the height that a block element
/// fills from the bottom left, or null for another character.
fn block(c: u21) ?[2]u32 {
    return switch (c) {
        '▁'...'█' => .{ 8, c - '▁' + 1 },
        '▉'...'▏' => .{ '▏' - c + 1, 8 },
        else => null,
    };
}

/// The default colors of a picture, and the color of dim text.
pub const Theme = struct {
    fg: u24,
    bg: u24,
    dim: u24,

    pub const light: Theme = .{ .fg = 0x2b2a27, .bg = 0xf7f3ea, .dim = 0x8a857a };
    pub const dark: Theme = .{ .fg = 0xe8e4da, .bg = 0x1d1c1a, .dim = 0x8f8a80 };
};

/// The foreground and the background of a style in a picture.
fn colors(st: Style, theme: Theme) [2]u24 {
    var fg = st.fg orelse (if (st.dim) theme.dim else theme.fg);
    var bg = st.bg orelse theme.bg;
    if (st.reverse) std.mem.swap(u24, &fg, &bg);
    return .{ fg, bg };
}

fn xmlChar(out: *Writer, c: u21) Writer.Error!void {
    switch (c) {
        '<' => try out.writeAll("&lt;"),
        '>' => try out.writeAll("&gt;"),
        '&' => try out.writeAll("&amp;"),
        else => {
            var b: [4]u8 = undefined;
            const n = std.unicode.utf8Encode(c, &b) catch 1;
            try out.writeAll(b[0..n]);
        },
    }
}

fn sgr(out: *Writer, st: Style, depth: Depth) Writer.Error!void {
    try out.writeAll("\x1b[0");
    if (st.bold) try out.writeAll(";1");
    if (st.dim) try out.writeAll(";2");
    if (st.reverse) try out.writeAll(";7");
    if (st.fg) |c| try color(out, c, depth, 30);
    if (st.bg) |c| try color(out, c, depth, 40);
    try out.writeByte('m');
}

fn color(out: *Writer, c: u24, depth: Depth, base: u8) Writer.Error!void {
    const r: u8 = @truncate(c >> 16);
    const g: u8 = @truncate(c >> 8);
    const b: u8 = @truncate(c);
    switch (depth) {
        .truecolor => try out.print(";{d};2;{d};{d};{d}", .{ base + 8, r, g, b }),
        .c256 => try out.print(";{d};5;{d}", .{ base + 8, index256(r, g, b) }),
        .c16 => {
            const i = index16(r, g, b);
            try out.print(";{d}", .{if (i < 8) base + i else base + 60 + i - 8});
        },
        .mono => {},
    }
}

/// The nearest color of the 6x6x6 cube or of the gray ramp of 256.
pub fn index256(r: u8, g: u8, b: u8) u8 {
    const lv = [_]u8{ 0, 95, 135, 175, 215, 255 };
    const q = struct {
        fn f(v: u8) u8 {
            return if (v < 48) 0 else if (v < 115) 1 else @intCast((@as(u16, v) - 35) / 40);
        }
    }.f;
    const ri, const gi, const bi = .{ q(r), q(g), q(b) };
    const cube: u8 = 16 + 36 * ri + 6 * gi + bi;
    const avg: u16 = (@as(u16, r) + g + b) / 3;
    const gray_i: u8 = if (avg > 238) 23 else if (avg < 8) 0 else @intCast((avg - 8) / 10);
    const gray_v: u16 = 8 + 10 * @as(u16, gray_i);
    const dc = dist(r, g, b, lv[ri], lv[gi], lv[bi]);
    const dg = dist(r, g, b, @intCast(gray_v), @intCast(gray_v), @intCast(gray_v));
    return if (dg < dc) 232 + gray_i else cube;
}

/// The nearest of the 16 colors of a VGA palette.
pub fn index16(r: u8, g: u8, b: u8) u8 {
    const pal = [16][3]u8{
        .{ 0, 0, 0 },     .{ 170, 0, 0 },    .{ 0, 170, 0 },    .{ 170, 85, 0 },
        .{ 0, 0, 170 },   .{ 170, 0, 170 },  .{ 0, 170, 170 },  .{ 170, 170, 170 },
        .{ 85, 85, 85 },  .{ 255, 85, 85 },  .{ 85, 255, 85 },  .{ 255, 255, 85 },
        .{ 85, 85, 255 }, .{ 255, 85, 255 }, .{ 85, 255, 255 }, .{ 255, 255, 255 },
    };
    var best: u8 = 0;
    var best_d: u32 = std.math.maxInt(u32);
    for (pal, 0..) |p, i| {
        const d = dist(r, g, b, p[0], p[1], p[2]);
        if (d < best_d) {
            best_d = d;
            best = @intCast(i);
        }
    }
    return best;
}

fn dist(r: u8, g: u8, b: u8, r2: u8, g2: u8, b2: u8) u32 {
    const dr = @as(i32, r) - r2;
    const dg = @as(i32, g) - g2;
    const db = @as(i32, b) - b2;
    return @intCast(dr * dr + dg * dg + db * db);
}

/// The ASCII form of a character of a box, a bar, or a chart.
pub fn asciiOf(c: u21) u21 {
    if (c < 0x80) return c;
    return switch (c) {
        '─', '┄' => '-',
        // A filled part of a thin meter, apart from its empty part.
        '━' => '=',
        '│', '┃' => '|',
        '┌', '┐', '└', '┘', '├', '┤', '┬', '┴', '┼', '╭', '╮', '╰', '╯' => '+',
        '▁', '▂', '▏', '▎' => '.',
        '▃', '▄', '▍', '▌' => ':',
        '▅', '▆', '▋', '▊' => '=',
        '▇', '█', '▉' => '#',
        '›', '»', '→', '▶' => '>',
        '‹', '«', '←' => '<',
        '↑', '▲' => '^',
        '↓', '▼' => 'v',
        '●', '•', '◆' => '*',
        '▸' => '>',
        '▾' => 'v',
        '‖' => '|',
        '·' => '.',
        '○' => 'o',
        '…' => '~',
        '±' => '+',
        else => '?',
    };
}

test "a flush writes only the cells that changed" {
    var s = try Screen.init(std.testing.allocator, 10, 2);
    defer s.deinit();
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    _ = s.put(0, 0, "hello", .{});
    try s.flush(&out.writer, .mono, false);
    try std.testing.expect(std.mem.indexOf(u8, out.written(), "\x1b[2J") != null);
    out.clearRetainingCapacity();
    // The same frame again writes nothing.
    s.clear(.{});
    _ = s.put(0, 0, "hello", .{});
    try s.flush(&out.writer, .mono, false);
    try std.testing.expectEqualStrings("", out.written());
    // One changed cell: one move, one style, one character.
    s.clear(.{});
    _ = s.put(0, 0, "hellO", .{ .bold = true });
    try s.flush(&out.writer, .mono, false);
    try std.testing.expectEqualStrings("\x1b[1;1H\x1b[0;1mhellO\x1b[0m", out.written());
}

test "the depths of a color, ASCII, text, and a picture" {
    try std.testing.expectEqual(@as(u8, 196), index256(255, 0, 0));
    try std.testing.expectEqual(@as(u8, 9), index16(255, 80, 80));
    try std.testing.expectEqual(@as(u21, '#'), asciiOf('█'));
    try std.testing.expectEqual(@as(u21, '+'), asciiOf('┌'));
    var s = try Screen.init(std.testing.allocator, 6, 2);
    defer s.deinit();
    _ = s.put(0, 0, "a<b", .{ .fg = 0x3366cc });
    _ = s.put(0, 1, "▁▄█", .{});
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try s.plain(&out.writer, true);
    try std.testing.expectEqualStrings("a<b\n.:#\n", out.written());
    out.clearRetainingCapacity();
    try s.svg(&out.writer, Theme.dark);
    try std.testing.expect(std.mem.indexOf(u8, out.written(), "fill=\"#3366cc\" textLength=\"27\" lengthAdjust=\"spacingAndGlyphs\">a&lt;b</text>") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.written(), "fill=\"#1d1c1a\"") != null);
}

test "a control code of the text is a space, and a byte that is not UTF-8 is U+FFFD" {
    var s = try Screen.init(std.testing.allocator, 16, 1);
    defer s.deinit();
    // ESC, DEL, the C1 code CSI (U+009B), a lone byte, and a cut sequence.
    const n = s.put(0, 0, "a\x1bb\x7fc\xc2\x9bd\xffe\xe2\x82", .{});
    try std.testing.expectEqual(@as(u16, 11), n);
    const want = [_]u21{ 'a', ' ', 'b', ' ', 'c', ' ', 'd', 0xfffd, 'e', 0xfffd, 0xfffd };
    for (want, 0..) |c, i| try std.testing.expectEqual(c, s.at(@intCast(i), 0).?.ch);
}

test "a grapheme cluster is one cell, and a wide one takes two columns (ztcl#2423)" {
    const t = std.testing;
    var s = try Screen.init(t.allocator, 8, 3);
    defer s.deinit();
    // A Han character, an emoji with a skin tone, and a combining accent.
    try t.expectEqual(@as(u16, 6), s.put(0, 0, "日a👍🏽e\u{301}", .{}));
    try t.expectEqual(@as(u21, '日'), s.at(0, 0).?.ch);
    try t.expectEqual(@as(u2, 2), s.at(0, 0).?.width);
    try t.expectEqual(@as(u2, 0), s.at(1, 0).?.width);
    try t.expectEqual(@as(u21, 'a'), s.at(2, 0).?.ch);
    try t.expectEqualStrings("\u{1F3FD}", s.at(3, 0).?.rest());
    try t.expectEqual(@as(u21, 'e'), s.at(5, 0).?.ch);
    try t.expectEqualStrings("\u{301}", s.at(5, 0).?.rest());
    // A wide cluster that does not fit at the edge is a space.
    try t.expectEqual(@as(u16, 8), s.put(0, 1, "abcdefg日", .{}));
    try t.expectEqual(@as(u21, ' '), s.at(7, 1).?.ch);
    // A write over one half of a wide cluster blanks the other half.
    _ = s.put(1, 0, "x", .{});
    try t.expectEqual(@as(u21, ' '), s.at(0, 0).?.ch);
    try t.expectEqual(@as(u2, 1), s.at(0, 0).?.width);
    _ = s.put(0, 2, "語b", .{});
    s.fill(0, 2, 1, 1, '-', .{});
    try t.expectEqual(@as(u2, 1), s.at(1, 2).?.width);
    var out: std.Io.Writer.Allocating = .init(t.allocator);
    defer out.deinit();
    try s.plain(&out.writer, false);
    try t.expectEqualStrings(" xa👍🏽e\u{301}\nabcdefg\n- b\n", out.written());
}

test "a flush writes a wide cluster once, and a picture gives it two columns" {
    const t = std.testing;
    var s = try Screen.init(t.allocator, 6, 2);
    defer s.deinit();
    _ = s.put(0, 0, "日本x", .{});
    var out: std.Io.Writer.Allocating = .init(t.allocator);
    defer out.deinit();
    try s.flush(&out.writer, .mono, false);
    try t.expect(std.mem.indexOf(u8, out.written(), "\x1b[1;1H\x1b[0m日本x") != null);
    out.clearRetainingCapacity();
    s.clear(.{});
    _ = s.put(0, 0, "日語x", .{});
    try s.flush(&out.writer, .mono, false);
    try t.expectEqualStrings("\x1b[1;3H\x1b[0m語\x1b[0m", out.written());
    out.clearRetainingCapacity();
    try s.svg(&out.writer, Theme.dark);
    try t.expect(std.mem.indexOf(u8, out.written(), "textLength=\"18\" lengthAdjust=\"spacingAndGlyphs\">日</text>") != null);
}

test "a right-to-left text goes into the cells in visual order (ztcl#2423)" {
    const t = std.testing;
    var s = try Screen.init(t.allocator, 24, 3);
    defer s.deinit();
    _ = s.put(0, 0, "abc \u{5E9}\u{5DC}\u{5D5}\u{5DD} 123 def", .{});
    _ = s.put(0, 1, "\u{5E9}\u{5DC}\u{5D5}\u{5DD} (12)", .{});
    _ = s.put(0, 2, "\u{5E9}\u{5B8}\u{5DC}", .{});
    var out: std.Io.Writer.Allocating = .init(t.allocator);
    defer out.deinit();
    try s.plain(&out.writer, false);
    // The Hebrew word reversed, with the number after it in its run (W2,
    // N1), and the Latin words in place;
    // in a right-to-left line the parentheses mirror, and a point
    // (U+05B8) stays on its letter.
    try t.expectEqualStrings("abc 123 \u{5DD}\u{5D5}\u{5DC}\u{5E9} def\n(12) \u{5DD}\u{5D5}\u{5DC}\u{5E9}\n\u{5DC}\u{5E9}\u{5B8}\n", out.written());
}
