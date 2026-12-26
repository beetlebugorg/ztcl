//! The screen of the line editor: the rows of the prompt and the
//! command, and the fixed region under them (docs/dev/shell-design.md):
//! a thin rule and the rows of the usage line, the completion menu, and
//! the notices of the editor. Then the update of a terminal from the last
//! frame to the next with the fewest bytes.
//!
//! The region is part of the frame, so the frame of Enter, which has no
//! region, erases it, and no row of it goes into the scrollback. The
//! completion menu is a panel in the place of the region: its rows start
//! at the column of the word that it completes (`View.panel`), with no
//! rule, and each cell has the background of the panel or of the
//! selected row (`Cell.bg`) under the color of its text.
//! `Screen.reserve` makes room for the region under the prompt at the
//! start of a command, so a region that opens later does not scroll the
//! terminal, and the prompt keeps its row while the user writes.
//!
//! Each style is a role of the design: a color for a light and for a
//! dark terminal in 24 bits, stepped down to 256 or 16 colors at compile
//! time (`Theme.forDepth`). `shell color` sets the SGR text of a role.
//!
//! `build` lays out a frame. Each logical line of the command gets the
//! prompt (the first line) or the continuation prompt (the others), and
//! wraps at the width of the terminal. A wide character that does not fit
//! at the end of a row goes to the next row. The cursor position is the
//! row and the column of the cursor byte. When the cursor is right after
//! a full row, it goes to the start of the next row, and the frame has
//! that row.
//!
//! `Screen.update` compares the cells of each row with the last frame.
//! For a row that changed, it moves to the first cell that differs,
//! writes the cells from there with their colors, and clears the rest of
//! the row. It clears the rows of the last frame below the new frame, and
//! then moves to the cursor. Each move is relative to the row of the
//! cursor, so the frame needs no row number of the terminal.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const text = @import("text.zig");
const seg = @import("../text/seg.zig");
const bidi = @import("../text/bidi.zig");
const hl = @import("../highlight/tcl.zig");

const Allocator = std.mem.Allocator;

pub const Style = enum(u8) { plain, command, unknown, string, brace, variable, comment, number, match, prompt, hint, select, menu, menu_sel, prompt_normal, option, accent, unclosed, rule, warn, key, strong };

/// The background of a cell under the color of its style: none, the
/// panel of the menu, or its selected row.
pub const Bg = enum(u8) { none, panel, sel };

pub fn fromHl(s: hl.Style) Style {
    return @fromBackingInt(@intCast(@backingInt(s)));
}

const n_styles = @typeInfo(Style).@"enum".field_names.len;

/// The color depth of a terminal.
pub const Depth = enum { c16, c256, truecolor };

/// A role: its color on a light and on a dark terminal, its background,
/// and bold. The 16-color form is the SGR text of `sgr16`.
const Role = struct { light: ?u24 = null, dark: ?u24 = null, bg_light: ?u24 = null, bg_dark: ?u24 = null, bold: bool = false, reverse: bool = false, sgr16: []const u8 };

/// The roles of the design (src/shell/design.zig, `Pal`), in the order
/// of `Style`.
const roles = [n_styles]Role{
    .{ .sgr16 = "" }, // plain
    .{ .light = 0x1d5d8a, .dark = 0x8cc4f0, .bold = true, .sgr16 = "1;34" }, // command
    .{ .light = 0xb3261e, .dark = 0xff7a6b, .bold = true, .sgr16 = "1;31" }, // unknown
    .{ .light = 0x9a4b1c, .dark = 0xe8a37a, .sgr16 = "32" }, // string
    .{ .light = 0x6b675e, .dark = 0xb5b0a5, .sgr16 = "35" }, // brace
    .{ .light = 0x2e7d4f, .dark = 0x8fd19e, .sgr16 = "36" }, // variable
    .{ .light = 0x8a857a, .dark = 0x8f8a80, .sgr16 = "2;37" }, // comment
    .{ .light = 0x8a3fa0, .dark = 0xd59be6, .sgr16 = "33" }, // number
    .{ .bg_light = 0xd3e3ef, .bg_dark = 0x2f4357, .bold = true, .sgr16 = "1;7" }, // match: the pair of a bracket
    .{ .light = 0x2f6f9f, .dark = 0x7fb4e0, .bold = true, .sgr16 = "1;32" }, // prompt
    .{ .light = 0xa39d8f, .dark = 0x6f6a61, .sgr16 = "2" }, // hint
    .{ .reverse = true, .sgr16 = "7" }, // select
    .{ .bg_light = 0xebe5d6, .bg_dark = 0x2a2926, .sgr16 = "2" }, // menu
    .{ .bg_light = 0xd3e3ef, .bg_dark = 0x2f4357, .bold = true, .sgr16 = "7" }, // menu_sel
    .{ .light = 0x9a6a00, .dark = 0xe0b464, .bold = true, .sgr16 = "1;33" }, // prompt_normal
    .{ .light = 0x8a5a00, .dark = 0xe0b464, .sgr16 = "33" }, // option
    .{ .light = 0x2f6f9f, .dark = 0x7fb4e0, .bold = true, .sgr16 = "1;36" }, // accent
    .{ .light = 0xf7f3ea, .dark = 0x1d1c1a, .bg_light = 0xb3261e, .bg_dark = 0xff7a6b, .bold = true, .sgr16 = "1;41" }, // unclosed
    .{ .light = 0xc9c2b2, .dark = 0x45423d, .sgr16 = "2" }, // rule
    .{ .light = 0x9a6a00, .dark = 0xe0b464, .sgr16 = "33" }, // warn
    .{ .light = 0x2f6f9f, .dark = 0x7fb4e0, .bold = true, .sgr16 = "1;36" }, // key
    .{ .bold = true, .sgr16 = "1" }, // strong: the current argument of the usage line
};

fn index256(c: u24) u8 {
    return @import("../tui/screen.zig").index256(@intCast(c >> 16), @intCast((c >> 8) & 0xff), @intCast(c & 0xff));
}

fn sgrOf(comptime r: Role, comptime depth: Depth, comptime light: bool) []const u8 {
    if (depth == .c16) return r.sgr16;
    comptime var s: []const u8 = "";
    if (r.bold) s = s ++ ";1";
    if (r.reverse) s = s ++ ";7";
    if (if (light) r.light else r.dark) |c| s = s ++ switch (depth) {
        .truecolor => std.fmt.comptimePrint(";38;2;{d};{d};{d}", .{ c >> 16, (c >> 8) & 0xff, c & 0xff }),
        else => std.fmt.comptimePrint(";38;5;{d}", .{index256(c)}),
    };
    if (if (light) r.bg_light else r.bg_dark) |c| s = s ++ switch (depth) {
        .truecolor => std.fmt.comptimePrint(";48;2;{d};{d};{d}", .{ c >> 16, (c >> 8) & 0xff, c & 0xff }),
        else => std.fmt.comptimePrint(";48;5;{d}", .{index256(c)}),
    };
    return if (s.len > 0) s[1..] else "";
}

/// The SGR text of the backgrounds of `Bg`: the background colors of the
/// roles `menu` and `menu_sel`. With 16 colors the panel has no color
/// and the selected row is reverse.
fn bgTable(comptime depth: Depth, comptime light: bool) [3][]const u8 {
    if (depth == .c16) return .{ "", "", "7" };
    const menu = roles[@backingInt(Style.menu)];
    const sel = roles[@backingInt(Style.menu_sel)];
    return .{ "", comptime bgOf(if (light) menu.bg_light.? else menu.bg_dark.?, depth), comptime bgOf(if (light) sel.bg_light.? else sel.bg_dark.?, depth) };
}

fn bgOf(comptime c: u24, comptime depth: Depth) []const u8 {
    return switch (depth) {
        .truecolor => std.fmt.comptimePrint("48;2;{d};{d};{d}", .{ c >> 16, (c >> 8) & 0xff, c & 0xff }),
        else => std.fmt.comptimePrint("48;5;{d}", .{index256(c)}),
    };
}

fn table(comptime depth: Depth, comptime light: bool) [n_styles][]const u8 {
    @setEvalBranchQuota(100_000);
    comptime var out: [n_styles][]const u8 = undefined;
    inline for (roles, 0..) |r, i| out[i] = comptime sgrOf(r, depth, light);
    return out;
}

const tables = .{
    .c16 = table(.c16, false),
    .c256_dark = table(.c256, false),
    .c256_light = table(.c256, true),
    .true_dark = table(.truecolor, false),
    .true_light = table(.truecolor, true),
};

const bg_tables = .{
    .c16 = bgTable(.c16, false),
    .c256_dark = bgTable(.c256, false),
    .c256_light = bgTable(.c256, true),
    .true_dark = bgTable(.truecolor, false),
    .true_light = bgTable(.truecolor, true),
};

/// The SGR text of each style. An empty text is the default color.
pub const Theme = struct {
    sgr: [n_styles][]const u8 = tables.c16,
    bg: [3][]const u8 = bg_tables.c16,
    on: bool = true,

    /// The roles at a color depth, for a light or a dark terminal.
    pub fn forDepth(depth: Depth, light: bool) Theme {
        return switch (depth) {
            .c16 => .{ .sgr = tables.c16, .bg = bg_tables.c16 },
            .c256 => if (light) .{ .sgr = tables.c256_light, .bg = bg_tables.c256_light } else .{ .sgr = tables.c256_dark, .bg = bg_tables.c256_dark },
            .truecolor => if (light) .{ .sgr = tables.true_light, .bg = bg_tables.true_light } else .{ .sgr = tables.true_dark, .bg = bg_tables.true_dark },
        };
    }

    pub fn get(t: *const Theme, s: Style) []const u8 {
        return if (t.on) t.sgr[@backingInt(s)] else "";
    }

    pub fn getBg(t: *const Theme, b: Bg) []const u8 {
        return if (t.on) t.bg[@backingInt(b)] else "";
    }
};

/// The colors of a style on a light or a dark terminal in 24 bits, for
/// a picture of a frame (`shell.writeShots`).
pub fn colorsOf(s: Style, light: bool) struct { fg: ?u24, bg: ?u24, bold: bool, reverse: bool } {
    const r = roles[@backingInt(s)];
    return .{ .fg = if (light) r.light else r.dark, .bg = if (light) r.bg_light else r.bg_dark, .bold = r.bold, .reverse = r.reverse };
}

/// The color of a background of `Bg` in 24 bits.
pub fn bgColor(b: Bg, light: bool) ?u24 {
    return switch (b) {
        .none => null,
        .panel => colorsOf(.menu, light).bg,
        .sel => colorsOf(.menu_sel, light).bg,
    };
}

/// A run of text of one style, in a row of the region.
pub const Span = struct { text: []const u8, style: Style = .plain };

/// A row of the region.
pub const Line = struct {
    spans: []const Span,
    /// The style of the row to the right edge, for a selected row.
    fill: ?Style = null,
    /// The background of a row of a panel.
    bg: Bg = .none,
};

/// The completion menu: rows that start at the column of the byte
/// `anchor` of the buffer, `width` columns wide, under the command.
pub const Panel = struct {
    anchor: usize,
    width: usize,
    lines: []const Line,
};

pub const Cell = struct {
    bytes: [16]u8 = undefined,
    len: u8 = 0,
    width: u8 = 1,
    style: Style = .plain,
    bg: Bg = .none,

    fn eql(a: Cell, b: Cell) bool {
        return a.len == b.len and a.style == b.style and a.bg == b.bg and std.mem.eql(u8, a.bytes[0..a.len], b.bytes[0..b.len]);
    }
};

pub const Row = std.ArrayList(Cell);

pub const Frame = struct {
    rows: std.ArrayList(Row) = .empty,
    cur_row: usize = 0,
    cur_col: usize = 0,

    pub fn deinit(f: *Frame, a: Allocator) void {
        for (f.rows.items) |*r| r.deinit(a);
        f.rows.deinit(a);
    }

    /// The visible text of row `i`, for the tests.
    pub fn rowText(f: *const Frame, a: Allocator, i: usize) ![]u8 {
        var out: std.ArrayList(u8) = .empty;
        for (f.rows.items[i].items) |c| try out.appendSlice(a, c.bytes[0..c.len]);
        return out.toOwnedSlice(a);
    }
};

/// The input of `build`.
pub const View = struct {
    prompt: []const u8,
    prompt_style: Style = .prompt,
    cont: []const u8 = "> ",
    buf: []const u8,
    cur: usize,
    styles: []const hl.Style,
    /// A selection to show reversed, as a byte span.
    select: ?[2]usize = null,
    match: ?usize = null,
    /// The dim text after the end of the buffer.
    hint: []const u8 = "",
    /// The rows of the region under the command, after a thin rule.
    region: []const Line = &.{},
    /// The completion menu, in the place of the region.
    panel: ?Panel = null,
    /// The byte of an open brace, bracket, or quote with no close.
    unclosed: ?usize = null,
    width: usize,
};

const Builder = struct {
    a: Allocator,
    f: *Frame,
    width: usize,
    col: usize = 0,

    fn row(b: *Builder) *Row {
        return &b.f.rows.items[b.f.rows.items.len - 1];
    }

    fn newRow(b: *Builder) Allocator.Error!void {
        try b.f.rows.append(b.a, .empty);
        b.col = 0;
    }

    fn put(b: *Builder, bytes: []const u8, w: usize, style: Style) Allocator.Error!void {
        if (b.col + w > b.width and b.col > 0) try b.newRow();
        var c: Cell = .{ .width = @intCast(w), .style = style };
        const n = @min(bytes.len, c.bytes.len);
        @memcpy(c.bytes[0..n], bytes[0..n]);
        c.len = @intCast(n);
        try b.row().append(b.a, c);
        b.col += w;
    }

    /// `putText` that stops at column `max` of the row.
    fn putClipped(b: *Builder, s: []const u8, style: Style, max: usize) Allocator.Error!void {
        var i: usize = 0;
        while (i < s.len) {
            const j = text.nextCluster(s, i);
            const w = @max(text.clusterWidth(s, i), 1);
            if (b.col + w > max) return;
            if (s[i] < 0x20 or s[i] == 0x7F) try b.put(" ", 1, style) else try b.put(s[i..j], w, style);
            i = j;
        }
    }

    /// Text with its ANSI sequences left out, one cell for each cluster.
    fn putText(b: *Builder, s: []const u8, style: Style) Allocator.Error!void {
        var i: usize = 0;
        while (i < s.len) {
            if (s[i] == 0x1B) {
                i = text.skipEscape(s, i);
                continue;
            }
            const j = text.nextCluster(s, i);
            if (s[i] == '\t') {
                try b.put(" ", 1, style);
            } else if (s[i] < 0x20 or s[i] == 0x7F) {
                // A control character shows as ^X.
                const cap = [2]u8{ '^', (s[i] +% 64) & 0x7F };
                try b.put(&cap, 2, style);
            } else {
                try b.put(s[i..j], @max(text.clusterWidth(s, i), 1), style);
            }
            i = j;
        }
    }
};

pub fn build(a: Allocator, v: View) Allocator.Error!Frame {
    var f: Frame = .{};
    var b: Builder = .{ .a = a, .f = &f, .width = @max(v.width, 4) };
    try b.newRow();
    try b.putText(v.prompt, v.prompt_style);
    var i: usize = 0;
    var cursor_set = false;
    var anchor_col: usize = 0;
    while (true) {
        if (v.panel) |p| {
            if (i == p.anchor) anchor_col = if (b.col >= b.width) 0 else b.col;
        }
        if (i == v.cur) {
            if (b.col >= b.width) try b.newRow();
            f.cur_row = f.rows.items.len - 1;
            f.cur_col = b.col;
            cursor_set = true;
        }
        if (i >= v.buf.len) break;
        if (v.buf[i] == '\n') {
            try b.newRow();
            try b.putText(v.cont, .hint);
            i += 1;
            continue;
        }
        const j = text.nextCluster(v.buf, i);
        var style = fromHl(if (i < v.styles.len) v.styles[i] else .plain);
        if (v.select) |sel| {
            if (i >= sel[0] and i < sel[1]) style = .select;
        }
        if (v.match) |m| {
            if (m == i) style = .match;
        }
        if (v.unclosed) |u| {
            if (u == i) style = .unclosed;
        }
        try b.putText(v.buf[i..j], style);
        i = j;
    }
    if (!cursor_set) {
        f.cur_row = f.rows.items.len - 1;
        f.cur_col = b.col;
    }
    if (v.hint.len > 0) try b.putText(v.hint, .hint);
    if (v.panel) |p| {
        // The rows of the menu start under the word, and move left as
        // far as the right edge needs.
        const w = @min(p.width, b.width - 1);
        const x = @min(anchor_col, b.width - 1 - w);
        for (p.lines) |line| {
            try b.newRow();
            while (b.col < x) try b.put(" ", 1, .plain);
            const first = b.row().items.len;
            for (line.spans) |sp| {
                if (b.col >= x + w) break;
                try b.putClipped(sp.text, sp.style, x + w);
            }
            while (b.col < x + w) try b.put(" ", 1, .plain);
            for (b.row().items[first..]) |*c| c.bg = line.bg;
        }
        return f;
    }
    if (v.region.len > 0) {
        // The rule: one row, cut at the edge so it never wraps.
        try b.newRow();
        var k: usize = 0;
        while (k + 1 < b.width) : (k += 1) try b.put("\u{2500}", 1, .rule);
    }
    for (v.region) |line| {
        try b.newRow();
        for (line.spans) |sp| {
            // A row of the region is one row: text past the edge is cut.
            if (b.col >= b.width - 1) break;
            try b.putClipped(sp.text, sp.style, b.width - 1);
        }
        if (line.fill) |st| {
            for (b.row().items) |*c| c.style = st;
            while (b.col + 1 < b.width) try b.put(" ", 1, st);
        }
    }
    for (f.rows.items, 0..) |*r, n| try visualRow(a, r, if (n == f.cur_row) &f.cur_col else null);
    return f;
}

/// Puts the cells of a row with a right-to-left letter in visual order
/// (UAX #9, with the left-to-right base of a line of code), as a
/// terminal with no bidi of its own shows them, and mirrors a bracket at
/// an odd level (ztcl#2426). Each cell is one cluster, with the class of
/// its first code point. A cursor at a cell moves with that cell.
fn visualRow(a: Allocator, r: *Row, cur_col: ?*usize) Allocator.Error!void {
    const cells = r.items;
    var any = false;
    for (cells) |c| {
        if (c.len == 0 or c.bytes[0] < 0x80) continue;
        switch (bidi.classOf(seg.decode(c.bytes[0..c.len], 0).cp)) {
            .R, .AL, .AN, .RLE, .RLO, .RLI, .FSI, .LRE, .LRO, .LRI, .PDF, .PDI => any = true,
            else => {},
        }
    }
    if (!any) return;
    const n = cells.len;
    const cps = try a.alloc(u21, n);
    defer a.free(cps);
    for (cells, cps) |c, *cp| cp.* = if (c.len == 0) ' ' else seg.decode(c.bytes[0..c.len], 0).cp;
    const levels = try a.alloc(u8, n);
    defer a.free(levels);
    _ = bidi.resolve(a, cps, .ltr, levels) catch return;
    const order = try a.alloc(usize, n);
    defer a.free(order);
    bidi.reorder(levels, order);
    const old = try a.dupe(Cell, cells);
    defer a.free(old);
    // The column of the cursor in logical order, as a cell index.
    var cur_cell: ?usize = null;
    if (cur_col) |cc| {
        var col: usize = 0;
        for (old, 0..) |c, k| {
            if (col == cc.*) {
                cur_cell = k;
                break;
            }
            col += c.width;
        }
    }
    var col: usize = 0;
    for (order, 0..) |k, v| {
        var c = old[k];
        if (levels[k] % 2 == 1) if (bidi.mirror(cps[k])) |m| {
            c.len = std.unicode.utf8Encode(m, &c.bytes) catch c.len;
        };
        cells[v] = c;
        if (cur_cell == k) cur_col.?.* = col;
        col += c.width;
    }
}

/// The terminal state of the last frame.
pub const Screen = struct {
    a: Allocator,
    last: Frame = .{},
    /// The row of the terminal cursor, from the first row of the frame.
    at_row: usize = 0,
    theme: Theme = .{},

    pub fn init(a: Allocator) Screen {
        return .{ .a = a };
    }

    pub fn deinit(s: *Screen) void {
        s.last.deinit(s.a);
    }

    /// Forgets the last frame, after output of a command: the next frame
    /// starts at the row of the terminal cursor.
    pub fn forget(s: *Screen) void {
        s.last.deinit(s.a);
        s.last = .{};
        s.at_row = 0;
    }

    fn moveRow(out: *std.ArrayList(u8), a: Allocator, from: usize, to: usize) Allocator.Error!void {
        if (to > from) try out.print(a, "\x1b[{d}B", .{to - from});
        if (to < from) try out.print(a, "\x1b[{d}A", .{from - to});
    }

    fn moveCol(out: *std.ArrayList(u8), a: Allocator, col: usize) Allocator.Error!void {
        try out.append(a, '\r');
        if (col > 0) try out.print(a, "\x1b[{d}C", .{col});
    }

    fn writeCells(s: *Screen, out: *std.ArrayList(u8), cells: []const Cell) Allocator.Error!void {
        var style: ?Style = null;
        var bg: Bg = .none;
        for (cells) |c| {
            if (s.theme.on and (style != c.style or bg != c.bg)) {
                try out.appendSlice(s.a, "\x1b[0m");
                const sgr = s.theme.get(c.style);
                if (sgr.len > 0) try out.print(s.a, "\x1b[{s}m", .{sgr});
                const back = s.theme.getBg(c.bg);
                if (back.len > 0) try out.print(s.a, "\x1b[{s}m", .{back});
                style = c.style;
                bg = c.bg;
            }
            try out.appendSlice(s.a, c.bytes[0..c.len]);
        }
        if (s.theme.on and style != null) try out.appendSlice(s.a, "\x1b[0m");
    }

    /// The bytes that change the terminal from the last frame to `f`.
    /// The screen keeps `f`.
    pub fn update(s: *Screen, f: Frame, out: *std.ArrayList(u8)) Allocator.Error!void {
        const a = s.a;
        var row = s.at_row;
        const old = s.last.rows.items;
        for (f.rows.items, 0..) |r, k| {
            const prev: []const Cell = if (k < old.len) old[k].items else &.{};
            var first: usize = 0;
            var col: usize = 0;
            while (first < r.items.len and first < prev.len and r.items[first].eql(prev[first])) : (first += 1) col += r.items[first].width;
            const same = first == r.items.len and first == prev.len and k < old.len;
            if (same) continue;
            if (k >= old.len and k > 0) {
                // A new row: go down from the row above it with a newline,
                // so the terminal scrolls when it must. That row is on the
                // terminal: it is of the last frame, or this loop drew it.
                try moveRow(out, a, row, k - 1);
                try out.appendSlice(a, "\r\n");
                row = k;
            } else {
                try moveRow(out, a, row, k);
                row = k;
            }
            try moveCol(out, a, col);
            try s.writeCells(out, r.items[first..]);
            try out.appendSlice(a, "\x1b[K");
        }
        // Rows of the last frame below the new frame.
        var k = f.rows.items.len;
        while (k < old.len) : (k += 1) {
            try moveRow(out, a, row, k);
            row = k;
            try out.appendSlice(a, "\r\x1b[K");
        }
        try moveRow(out, a, row, f.cur_row);
        try moveCol(out, a, f.cur_col);
        s.at_row = f.cur_row;
        s.last.deinit(a);
        s.last = f;
    }

    /// Makes `n` empty rows under the cursor, and goes back: a region
    /// that opens in them does not scroll the terminal, so the prompt
    /// keeps its row. Call it before the first frame of a command.
    pub fn reserve(s: *Screen, out: *std.ArrayList(u8), n: usize) Allocator.Error!void {
        if (n == 0) return;
        var k: usize = 0;
        while (k < n) : (k += 1) try out.appendSlice(s.a, "\n");
        try out.print(s.a, "\r\x1b[{d}A", .{n});
    }

    /// Moves below the last frame, for the output of a command.
    pub fn finish(s: *Screen, out: *std.ArrayList(u8)) Allocator.Error!void {
        const n = s.last.rows.items.len;
        if (n > 0) try moveRow(out, s.a, s.at_row, n - 1);
        try out.appendSlice(s.a, "\r\n");
        s.forget();
    }
};

test "render: wrap, continuation, cursor, and the update" {
    const t = std.testing;
    const a = t.allocator;
    const buf = "abcdef\nxy";
    const st: [buf.len]hl.Style = @splat(.plain);
    var f = try build(a, .{ .prompt = "% ", .buf = buf, .cur = 8, .styles = &st, .width = 5 });
    try t.expectEqual(@as(usize, 3), f.rows.items.len);
    const r0 = try f.rowText(a, 0);
    defer a.free(r0);
    try t.expectEqualStrings("% abc", r0);
    const r2 = try f.rowText(a, 2);
    defer a.free(r2);
    try t.expectEqualStrings("> xy", r2);
    try t.expectEqual(@as(usize, 2), f.cur_row);
    try t.expectEqual(@as(usize, 3), f.cur_col);
    var s = Screen.init(a);
    defer s.deinit();
    s.theme.on = false;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(a);
    try s.update(f, &out);
    // The same frame again sends only the cursor move.
    out.clearRetainingCapacity();
    const g = try build(a, .{ .prompt = "% ", .buf = buf, .cur = 8, .styles = &st, .width = 5 });
    try s.update(g, &out);
    try t.expectEqualStrings("\r\x1b[3C", out.items);
    // One more character sends that character and the clear. The row is
    // full, so the cursor goes to the start of a new row.
    out.clearRetainingCapacity();
    const buf2 = "abcdef\nxyz";
    const st2: [buf2.len]hl.Style = @splat(.plain);
    const h = try build(a, .{ .prompt = "% ", .buf = buf2, .cur = 10, .styles = &st2, .width = 5 });
    try s.update(h, &out);
    try t.expectEqualStrings("\r\x1b[4Cz\x1b[K\r\n\r\x1b[K\r", out.items);
}

test "render: a line of many rows has one newline for each new row" {
    const t = std.testing;
    const a = t.allocator;
    const buf: [4000]u8 = @splat('Q');
    const st: [buf.len]hl.Style = @splat(.plain);
    var s = Screen.init(a);
    defer s.deinit();
    s.theme.on = false;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(a);
    // From nothing, and from a frame of three rows with the cursor at its top.
    for ([_]usize{ 0, 40 }) |before| {
        s.forget();
        if (before > 0) try s.update(try build(a, .{ .prompt = "% ", .buf = buf[0..before], .cur = 0, .styles = st[0..before], .width = 20 }), &out);
        const had = @max(s.last.rows.items.len, 1);
        out.clearRetainingCapacity();
        try s.update(try build(a, .{ .prompt = "% ", .buf = &buf, .cur = buf.len, .styles = &st, .width = 20 }), &out);
        try t.expectEqual(s.last.rows.items.len - had, std.mem.count(u8, out.items, "\n"));
        // The text, and some bytes for each row.
        try t.expect(out.items.len < buf.len + 20 * s.last.rows.items.len);
    }
}

test "render: a right-to-left word shows in visual order, and the cursor stays on its letter" {
    const t = std.testing;
    const a = t.allocator;
    // "puts {שלום}" with the cursor on the ל, then an Arabic word with a
    // bracket and a number.
    const buf = "puts \u{5e9}\u{5dc}\u{5d5}\u{5dd} (\u{633}\u{644}\u{627}\u{645}) 12";
    const st: [buf.len]hl.Style = @splat(.plain);
    var f = try build(a, .{ .prompt = "% ", .buf = buf, .cur = 7, .styles = &st, .width = 40 });
    defer f.deinit(a);
    const r0 = try f.rowText(a, 0);
    defer a.free(r0);
    try t.expectEqualStrings("% puts 12 (\u{645}\u{627}\u{644}\u{633}) \u{5dd}\u{5d5}\u{5dc}\u{5e9}", r0);
    // A number after an Arabic letter joins the run from right to left,
    // and the brackets mirror. The ל is the third cell of the word.
    try t.expectEqual(@as(usize, 0), f.cur_row);
    try t.expectEqual(@as(usize, 2 + 5 + 10 + 2), f.cur_col);
    // A line with no right-to-left letter keeps its order.
    const st2: [6]hl.Style = @splat(.plain);
    var g = try build(a, .{ .prompt = "% ", .buf = "ab (c)", .cur = 0, .styles = &st2, .width = 40 });
    defer g.deinit(a);
    const r1 = try g.rowText(a, 0);
    defer a.free(r1);
    try t.expectEqualStrings("% ab (c)", r1);
}

test "render: the region has a rule and its rows, cut at the edge" {
    const t = std.testing;
    const a = t.allocator;
    const buf = "set x";
    const st: [buf.len]hl.Style = @splat(.plain);
    const spans = [_]Span{ .{ .text = "set", .style = .command }, .{ .text = " varName ?newValue? and a long tail", .style = .hint } };
    var f = try build(a, .{ .prompt = "% ", .buf = buf, .cur = 5, .styles = &st, .width = 20, .region = &.{.{ .spans = &spans }} });
    defer f.deinit(a);
    try t.expectEqual(@as(usize, 3), f.rows.items.len);
    const r1 = try f.rowText(a, 1);
    defer a.free(r1);
    try t.expectEqual(@as(usize, 19), std.unicode.utf8CountCodepoints(r1) catch 0);
    const r2 = try f.rowText(a, 2);
    defer a.free(r2);
    try t.expectEqualStrings("set varName ?newVal", r2);
    // The cursor stays on the row of the command.
    try t.expectEqual(@as(usize, 0), f.cur_row);
}

test "render: the roles step down to 256 and 16 colors" {
    const t = std.testing;
    try t.expectEqualStrings("1;38;2;140;196;240", Theme.forDepth(.truecolor, false).get(.command));
    try t.expect(std.mem.startsWith(u8, Theme.forDepth(.c256, true).get(.command), "1;38;5;"));
    try t.expectEqualStrings("1;34", Theme.forDepth(.c16, false).get(.command));
    try t.expectEqualStrings("", Theme.forDepth(.truecolor, false).get(.plain));
}

test "render: the menu starts at the column of its word, with the colors of the panel" {
    const t = std.testing;
    const a = t.allocator;
    const buf = "string ma";
    const st: [buf.len]hl.Style = @splat(.plain);
    const rows = [_]Line{
        .{ .spans = &.{.{ .text = "> map", .style = .command }}, .bg = .sel },
        .{ .spans = &.{.{ .text = "> match" }}, .bg = .panel },
    };
    var f = try build(a, .{ .prompt = "% ", .buf = buf, .cur = buf.len, .styles = &st, .width = 30, .panel = .{ .anchor = 7, .width = 10, .lines = &rows } });
    defer f.deinit(a);
    try t.expectEqual(@as(usize, 3), f.rows.items.len);
    const r1 = try f.rowText(a, 1);
    defer a.free(r1);
    // "% string " is 9 columns: the panel starts at column 9.
    try t.expectEqualStrings("         > map     ", r1);
    try t.expectEqual(Bg.none, f.rows.items[1].items[8].bg);
    try t.expectEqual(Bg.sel, f.rows.items[1].items[9].bg);
    try t.expectEqual(Bg.sel, f.rows.items[1].items[18].bg);
    try t.expectEqual(Bg.panel, f.rows.items[2].items[12].bg);
    // At the right edge the panel moves left.
    var g = try build(a, .{ .prompt = "% ", .buf = buf, .cur = buf.len, .styles = &st, .width = 14, .panel = .{ .anchor = 7, .width = 10, .lines = &rows } });
    defer g.deinit(a);
    const r2 = try g.rowText(a, 1);
    defer a.free(r2);
    try t.expectEqualStrings("   > map     ", r2);
    // The bytes of the update give the background after the color of the
    // text.
    var scr = Screen.init(a);
    scr.theme = Theme.forDepth(.truecolor, false);
    defer scr.deinit();
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(a);
    var h = try build(a, .{ .prompt = "% ", .buf = buf, .cur = buf.len, .styles = &st, .width = 30, .panel = .{ .anchor = 7, .width = 10, .lines = &rows } });
    try scr.update(h, &out);
    h = .{};
    try t.expect(std.mem.indexOf(u8, out.items, "\x1b[48;2;47;67;87m> ") != null or std.mem.indexOf(u8, out.items, "m\x1b[48;2;47;67;87m>") != null);
}
