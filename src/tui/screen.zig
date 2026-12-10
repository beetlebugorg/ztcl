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
//! A cell holds one code point of one column; the kit has no wide
//! characters.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Writer = std.Io.Writer;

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
        if (y >= s.h) return 0;
        var col = x;
        var i: usize = 0;
        while (i < text.len) {
            if (col >= s.w) break;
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
            i += len;
            const control = c < 0x20 or (c >= 0x7f and c <= 0x9f);
            s.cells[@as(usize, y) * s.w + col] = .{ .ch = if (control) ' ' else c, .style = style };
            col += 1;
        }
        return col - x;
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
            while (c < @min(x +| w, s.w)) : (c += 1) s.cells[@as(usize, r) * s.w + c] = .{ .ch = ch, .style = style };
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
                if (!s.fresh and c.ch == s.prev[i].ch and c.style.eql(s.prev[i].style)) continue;
                // A write in the last cell makes many terminals wrap and
                // scroll the screen up one row, so that cell stays as it is.
                if (y + 1 == s.h and x + 1 == s.w) continue;
                if (x != cx or y != cy) try out.print("\x1b[{d};{d}H", .{ y + 1, x + 1 });
                if (cur == null or !cur.?.eql(c.style)) {
                    try sgr(out, c.style, depth);
                    cur = c.style;
                }
                var b: [4]u8 = undefined;
                const ch = if (ascii) asciiOf(c.ch) else c.ch;
                const n = std.unicode.utf8Encode(ch, &b) catch 1;
                try out.writeAll(b[0..n]);
                cx = x + 1;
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
            while (end > 0 and row[end - 1].ch == ' ') end -= 1;
            for (row[0..end]) |c| {
                var b: [4]u8 = undefined;
                const n = std.unicode.utf8Encode(if (ascii) asciiOf(c.ch) else c.ch, &b) catch 1;
                try out.writeAll(b[0..n]);
            }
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
                if (cell.ch == ' ') {
                    x += 1;
                    continue;
                }
                var e = x + 1;
                while (e < row.len and row[e].ch != ' ' and block(row[e].ch) == null and row[e].style.eql(cell.style)) e += 1;
                try out.print("<text x=\"{d}\" y=\"{d}\" fill=\"#{x:0>6}\" textLength=\"{d}\" lengthAdjust=\"spacingAndGlyphs\"{s}>", .{
                    pad + x * cw, top + 14, fg, (e - x) * cw, if (cell.style.bold) " font-weight=\"bold\"" else "",
                });
                for (row[x..e]) |c| try xmlChar(out, c.ch);
                try out.writeAll("</text>\n");
                x = e;
            }
        }
        try out.writeAll("</g>\n</svg>\n");
    }
};

const pad = 10;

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
