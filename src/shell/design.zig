//! The pictures of the design of the shell (docs/dev/shell-design.md),
//! round 1: each state of the shell, drawn on the cell grid of
//! `tui/screen.zig` from a fixture, as SVG in a light and a dark theme,
//! and as text. `ztcl --shell-shots DIR` writes them.
//!
//! Each picture has the same frame: the scrollback above (the output of
//! earlier commands), the prompt line, and the fixed region under the
//! prompt, where the transient parts draw: the completion menu, the usage
//! line, the proposals of the assistant, and the watches. The prompt line
//! keeps its row in each state of one command, and an overlay (the help,
//! the search of the history) covers the region and the rows above it,
//! and gives them back when it closes.
//!
//! The roles of `Pal` are the roles of the real shell: a color for each
//! kind of word of Tcl and for each kind of entry of a menu, the faint
//! color of a hint, and the mark of a proposal of a model. The pictures
//! of 16 colors, of no color, and of ASCII come from the same fixtures.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const tui = @import("../tui/screen.zig");
const Screen = tui.Screen;
const Style = tui.Style;

/// The colors of the roles, for a light and a dark terminal.
pub const Pal = struct {
    fg: u24,
    bg: u24,
    accent: u24,
    cmd: u24,
    sub: u24,
    opt: u24,
    variable: u24,
    str: u24,
    num: u24,
    comment: u24,
    brace: u24,
    err: u24,
    ok: u24,
    hint: u24,
    panel: u24,
    sel: u24,
    model: u24,
    warn: u24,
    line: u24,
    match: u24,

    pub const light: Pal = .{
        .fg = 0x2b2a27,
        .bg = 0xf7f3ea,
        .accent = 0x2f6f9f,
        .cmd = 0x1d5d8a,
        .sub = 0x6b4fa0,
        .opt = 0x8a5a00,
        .variable = 0x2e7d4f,
        .str = 0x9a4b1c,
        .num = 0x8a3fa0,
        .comment = 0x8a857a,
        .brace = 0x6b675e,
        .err = 0xb3261e,
        .ok = 0x2e7d4f,
        .hint = 0xa39d8f,
        .panel = 0xebe5d6,
        .sel = 0xd3e3ef,
        .model = 0x7a4fb0,
        .warn = 0x9a6a00,
        .line = 0xc9c2b2,
        .match = 0xd06a00,
    };
    pub const dark: Pal = .{
        .fg = 0xe8e4da,
        .bg = 0x1d1c1a,
        .accent = 0x7fb4e0,
        .cmd = 0x8cc4f0,
        .sub = 0xc3a6ff,
        .opt = 0xe0b464,
        .variable = 0x8fd19e,
        .str = 0xe8a37a,
        .num = 0xd59be6,
        .comment = 0x8f8a80,
        .brace = 0xb5b0a5,
        .err = 0xff7a6b,
        .ok = 0x8fd19e,
        .hint = 0x6f6a61,
        .panel = 0x2a2926,
        .sel = 0x2f4357,
        .model = 0xc3a6ff,
        .warn = 0xe0b464,
        .line = 0x45423d,
        .match = 0xffa24c,
    };
};

/// The roles of a span of text.
const Role = enum { plain, dim, hint, cmd, sub, opt, variable, str, num, comment, brace, err, ok, accent, model, warn, bold, match, unclosed, pair };

fn styleOf(p: *const Pal, r: Role) Style {
    return switch (r) {
        .plain => .{ .fg = p.fg },
        .dim => .{ .fg = p.comment },
        .hint => .{ .fg = p.hint },
        .cmd => .{ .fg = p.cmd, .bold = true },
        .sub => .{ .fg = p.sub },
        .opt => .{ .fg = p.opt },
        .variable => .{ .fg = p.variable },
        .str => .{ .fg = p.str },
        .num => .{ .fg = p.num },
        .comment => .{ .fg = p.comment },
        .brace => .{ .fg = p.brace },
        .err => .{ .fg = p.err, .bold = true },
        .ok => .{ .fg = p.ok },
        .accent => .{ .fg = p.accent, .bold = true },
        .model => .{ .fg = p.model },
        .warn => .{ .fg = p.warn },
        .bold => .{ .fg = p.fg, .bold = true },
        .match => .{ .fg = p.match, .bold = true },
        .unclosed => .{ .fg = p.bg, .bg = p.err, .bold = true },
        .pair => .{ .fg = p.fg, .bg = p.sel, .bold = true },
    };
}

const Span = struct { []const u8, Role };

/// The drawing of one picture.
const D = struct {
    s: *Screen,
    p: *const Pal,

    fn spans(d: D, x0: u16, y: u16, list: []const Span) u16 {
        var x = x0;
        for (list) |sp| x += d.s.put(x, y, sp[0], styleOf(d.p, sp[1]));
        return x;
    }

    fn text(d: D, x: u16, y: u16, t: []const u8, r: Role) u16 {
        return x + d.s.put(x, y, t, styleOf(d.p, r));
    }

    /// Fills a row from `x` to the right edge with the panel color.
    fn band(d: D, x: u16, y: u16, w: u16, bg: u24) void {
        var i: u16 = 0;
        while (i < w and x + i < d.s.w) : (i += 1) {
            const c = d.s.at(x + i, y).?;
            c.style.bg = bg;
        }
    }

    /// The prompt: the context, the mode mark, and `%`, with the meter of
    /// the limits on the right of the row.
    fn prompt(d: D, y: u16, ctx: []const u8, mode: []const u8, line: []const Span, meter: bool) u16 {
        var x: u16 = 0;
        if (ctx.len > 0) x = d.text(x, y, ctx, .accent);
        if (mode.len > 0) {
            x = d.text(x, y, " ", .plain);
            x = d.text(x, y, mode, .warn);
        }
        x = d.text(x, y, if (ctx.len > 0 or mode.len > 0) " % " else "% ", .accent);
        const end = d.spans(x, y, line);
        if (meter) {
            const m = "◔ 12.4k cu · 3.1/64 MB";
            _ = d.text(d.s.w - @as(u16, @intCast(std.unicode.utf8CountCodepoints(m) catch m.len)) - 1, y, m, .hint);
        }
        return end;
    }

    /// A continuation row of a command of many lines.
    fn cont(d: D, y: u16, line: []const Span) u16 {
        _ = d.text(0, y, "  │ ", .hint);
        return d.spans(4, y, line);
    }

    /// The thin rule at the top of the fixed region, with a title.
    fn rule(d: D, y: u16, title: []const u8) void {
        d.s.fill(0, y, d.s.w, 1, '─', styleOf(d.p, .hint));
        if (title.len > 0) {
            _ = d.text(2, y, " ", .hint);
            _ = d.text(3, y, title, .hint);
            _ = d.text(3 + @as(u16, @intCast(std.unicode.utf8CountCodepoints(title) catch title.len)), y, " ", .hint);
        }
    }

    /// The row of keys at the bottom of a region: each key in the accent
    /// color, then what it does.
    fn keys(d: D, y: u16, list: []const [2][]const u8) void {
        var x: u16 = 1;
        for (list, 0..) |k, i| {
            if (i > 0) x = d.text(x, y, "  ", .hint);
            x = d.text(x, y, k[0], .accent);
            x = d.text(x, y, " ", .hint);
            x = d.text(x, y, k[1], .hint);
        }
    }

    fn cursor(d: D, x: u16, y: u16) void {
        const c = d.s.at(x, y) orelse return;
        c.style.reverse = true;
        if (c.ch == ' ') c.style.fg = d.p.fg;
    }
};

const Kind = enum { command, subcommand, option, variable, proc, namespace, file, widget };

fn glyph(k: Kind) []const u8 {
    return switch (k) {
        .command => "ƒ",
        .subcommand => "›",
        .option => "-",
        .variable => "$",
        .proc => "λ",
        .namespace => ":",
        .file => "/",
        .widget => "▣",
    };
}

fn kindRole(k: Kind) Role {
    return switch (k) {
        .command, .proc => .cmd,
        .subcommand => .sub,
        .option => .opt,
        .variable => .variable,
        .namespace => .accent,
        .file => .str,
        .widget => .num,
    };
}

const Entry = struct {
    kind: Kind,
    name: []const u8,
    /// The positions of the letters that the typed text matched.
    hit: []const u8 = &.{},
    desc: []const u8,
    /// The text on the right: a current value, a kind name.
    right: []const u8 = "",
};

/// The completion menu, anchored at column `x` (the start of the word),
/// from row `y`: each row is the glyph of the kind, the name with the
/// matched letters marked, the description, and the right text.
fn menu(d: D, x: u16, y: u16, w: u16, list: []const Entry, sel: usize, footer: []const u8) u16 {
    var row = y;
    for (list, 0..) |e, i| {
        d.band(x, row, w, if (i == sel) d.p.sel else d.p.panel);
        var cx = x + 1;
        cx = d.text(cx, row, glyph(e.kind), kindRole(e.kind));
        cx += 1;
        for (e.name, 0..) |ch, k| {
            const hit = std.mem.indexOfScalar(u8, e.hit, @intCast(k)) != null;
            cx = d.text(cx, row, &.{ch}, if (hit) .match else if (i == sel) .bold else .plain);
        }
        // The description stops two columns before the right text.
        const dx = @max(cx + 1, x + 14);
        const stop = x + w - 1 - @as(u16, @intCast(e.right.len)) - @as(u16, if (e.right.len > 0) 2 else 0);
        const room: usize = if (stop > dx) stop - dx else 0;
        const desc = if (e.desc.len > room) e.desc[0..room -| 1] else e.desc;
        const after = d.text(dx, row, desc, if (i == sel) .plain else .dim);
        if (e.desc.len > room and room > 0) _ = d.text(after, row, "…", .hint);
        if (e.right.len > 0) _ = d.text(x + w - 1 - @as(u16, @intCast(e.right.len)), row, e.right, .hint);
        d.band(x, row, w, if (i == sel) d.p.sel else d.p.panel);
        row += 1;
    }
    d.band(x, row, w, d.p.panel);
    _ = d.text(x + 1, row, footer, .hint);
    d.band(x, row, w, d.p.panel);
    return row + 1;
}

/// The scrollback of the pictures: two earlier commands and their
/// results, in the colors they had.
fn scrollback(d: D, y0: u16) u16 {
    var y = y0;
    _ = d.prompt(y, "", "", &.{ .{ "set", .cmd }, .{ " words ", .plain }, .{ "{alpha beta gamma}", .str } }, false);
    y += 1;
    _ = d.text(0, y, "alpha beta gamma", .plain);
    _ = d.text(d.s.w - 18, y, "list · 3 · 0.1 ms", .hint);
    y += 1;
    _ = d.prompt(y, "", "", &.{ .{ "llength", .cmd }, .{ " ", .plain }, .{ "$words", .variable } }, false);
    y += 1;
    _ = d.text(0, y, "3", .num);
    _ = d.text(d.s.w - 17, y, "int · 0.02 ms", .hint);
    y += 1;
    return y;
}

// ---- The states

fn shotComplete(d: D) void {
    var y = scrollback(d, 0);
    const end = d.prompt(y, "", "", &.{ .{ "string", .cmd }, .{ " ", .plain }, .{ "ma", .plain } }, true);
    d.cursor(end, y);
    y += 1;
    _ = menu(d, 9, y, 70, &.{
        .{ .kind = .subcommand, .name = "map", .hit = &.{ 0, 1 }, .desc = "Replaces substrings by the pairs of a list" },
        .{ .kind = .subcommand, .name = "match", .hit = &.{ 0, 1 }, .desc = "Tests a string against a glob pattern" },
        .{ .kind = .subcommand, .name = "is", .hit = &.{}, .desc = "Tests the class of a string: digit, alpha, list…", .right = "close" },
        .{ .kind = .proc, .name = "tomatch", .hit = &.{ 2, 3 }, .desc = "Your proc: tomatch pattern text", .right = "::util" },
    }, 0, "4 of 4 · fuzzy · Tab next  ⇧Tab back  ⏎ take  Esc close");
}

fn shotCompleteOption(d: D) void {
    var y = scrollback(d, 0);
    const end = d.prompt(y, "", "", &.{ .{ "lsort", .cmd }, .{ " ", .plain }, .{ "-", .opt } }, true);
    d.cursor(end, y);
    y += 1;
    _ = menu(d, 6, y, 66, &.{
        .{ .kind = .option, .name = "-integer", .desc = "Compares the elements as integers" },
        .{ .kind = .option, .name = "-decreasing", .desc = "Sorts from the largest to the smallest" },
        .{ .kind = .option, .name = "-unique", .desc = "Keeps the last of each run of equal elements" },
        .{ .kind = .option, .name = "-index", .desc = "Sorts on an element of each sublist", .right = "index" },
        .{ .kind = .option, .name = "-command", .desc = "Compares with a command of yours", .right = "cmd" },
        .{ .kind = .option, .name = "-dictionary", .desc = "Compares as a dictionary: case off, numbers as numbers" },
        .{ .kind = .option, .name = "-nocase", .desc = "Compares with no case" },
        .{ .kind = .option, .name = "-stride", .desc = "Sorts groups of N elements", .right = "N" },
    }, 0, "8 of 14 · ↓ for more · type to filter");
}

fn shotUsage(d: D) void {
    var y = scrollback(d, 0);
    const end = d.prompt(y, "", "", &.{ .{ "regsub", .cmd }, .{ " ", .plain }, .{ "-all", .opt }, .{ " ", .plain }, .{ "{[aeiou]}", .str }, .{ " ", .plain }, .{ "$text", .variable }, .{ " ", .plain } }, true);
    d.cursor(end, y);
    y += 1;
    d.rule(y, "");
    y += 1;
    var x = d.spans(1, y, &.{ .{ "regsub", .cmd }, .{ " ?switches? exp string ", .dim }, .{ "subSpec", .bold }, .{ " ?varName?", .dim } });
    _ = d.text(x + 3, y, "argument 4 of 4–5", .hint);
    y += 1;
    x = d.text(1, y, "subSpec", .accent);
    _ = d.text(x + 1, y, "The replacement: & is the match, \\1 to \\9 are the groups.", .plain);
    y += 1;
    _ = d.text(1, y, "-all ✓  -nocase  -expanded  -line  -start index  --", .hint);
}

fn shotHelp(d: D) void {
    // The overlay covers the rows above the prompt and the region; Esc
    // gives them back as they were.
    const w = d.s.w;
    var y: u16 = 0;
    d.s.fill(0, 0, w, d.s.h - 1, ' ', .{ .bg = d.p.panel });
    var x = d.text(1, y, "lsort", .cmd);
    x = d.text(x, y, "  list · commands", .hint);
    _ = d.text(w - 22, y, "F1 · reference 9.1", .hint);
    for (0..w) |i| d.s.at(@intCast(i), y).?.style.bg = d.p.panel;
    y += 1;
    _ = d.text(1, y, "lsort ?options? list", .bold);
    y += 1;
    _ = d.text(1, y, "Sorts the elements of a list, and gives the sorted list.", .plain);
    y += 2;
    const opts = [_][2][]const u8{
        .{ "-ascii", "Compares as strings, by Unicode code point (the default)" },
        .{ "-dictionary", "Compares as a dictionary: case off, numbers as numbers" },
        .{ "-integer", "Compares the elements as integers" },
        .{ "-real", "Compares the elements as floating-point numbers" },
        .{ "-command cmd", "Compares with a command that gives -1, 0, or 1" },
        .{ "-index index", "Sorts on an element of each sublist" },
    };
    for (opts) |o| {
        _ = d.text(3, y, o[0], .opt);
        _ = d.text(18, y, o[1], .plain);
        y += 1;
    }
    y += 1;
    _ = d.text(1, y, "Examples", .bold);
    y += 1;
    _ = d.spans(3, y, &.{ .{ "lsort", .cmd }, .{ " ", .plain }, .{ "-integer", .opt }, .{ " ", .plain }, .{ "{10 9 100}", .str } });
    _ = d.text(40, y, "→ 9 10 100", .ok);
    y += 1;
    _ = d.spans(3, y, &.{ .{ "lsort", .cmd }, .{ " ", .plain }, .{ "-index", .opt }, .{ " 1 ", .num }, .{ "{{a 3} {b 1}}", .str } });
    _ = d.text(40, y, "→ {b 1} {a 3}", .ok);
    y += 1;
    for (0..d.s.h - 1) |r| for (0..w) |i| {
        d.s.at(@intCast(i), @intCast(r)).?.style.bg = d.p.panel;
    };
    _ = d.text(w - 9, 3, "▲", .hint);
    _ = d.text(w - 9, 4, "█", .accent);
    _ = d.text(w - 9, 5, "│", .hint);
    _ = d.text(w - 9, 6, "▼", .hint);
    d.keys(d.s.h - 1, &.{ .{ "↑↓", "scroll" }, .{ "/", "search" }, .{ "⏎", "insert example" }, .{ "Tab", "see also: lsearch, lmap" }, .{ "Esc", "back to the line" } });
}

fn shotEdit(d: D) void {
    var y = scrollback(d, 0);
    _ = d.prompt(y, "", "", &.{ .{ "proc", .cmd }, .{ " ", .plain }, .{ "count", .plain }, .{ " ", .plain }, .{ "{path}", .brace }, .{ " ", .plain }, .{ "{", .unclosed } }, true);
    y += 1;
    _ = d.cont(y, &.{ .{ "    ", .plain }, .{ "# lines of a file", .comment } });
    y += 1;
    _ = d.cont(y, &.{ .{ "    ", .plain }, .{ "set", .cmd }, .{ " f ", .plain }, .{ "[", .brace }, .{ "open", .cmd }, .{ " ", .plain }, .{ "$path", .variable }, .{ "]", .brace } });
    y += 1;
    _ = d.cont(y, &.{ .{ "    ", .plain }, .{ "set", .cmd }, .{ " n ", .plain }, .{ "0", .num } });
    y += 1;
    _ = d.cont(y, &.{ .{ "    ", .plain }, .{ "while", .cmd }, .{ " ", .plain }, .{ "{", .brace }, .{ "[", .brace }, .{ "gets", .cmd }, .{ " ", .plain }, .{ "$f", .variable }, .{ " line", .plain }, .{ "]", .brace }, .{ " >= ", .plain }, .{ "0", .num }, .{ "}", .brace }, .{ " ", .plain }, .{ "{", .pair } });
    y += 1;
    const e = d.cont(y, &.{ .{ "        ", .plain }, .{ "incr", .cmd }, .{ " n", .plain } });
    d.cursor(e, y);
    y += 1;
    _ = d.cont(y, &.{ .{ "    ", .plain }, .{ "}", .pair } });
    y += 1;
    _ = d.cont(y, &.{ .{ "    ", .plain }, .{ "close", .cmd }, .{ " ", .plain }, .{ "$f", .variable }, .{ "; ", .plain }, .{ "return", .cmd }, .{ " ", .plain }, .{ "$n", .variable } });
    y += 1;
    d.rule(y, "");
    y += 1;
    _ = d.spans(1, y, &.{ .{ "{", .unclosed }, .{ " of line 1 has no close yet  ", .warn }, .{ "⏎", .accent }, .{ " new line until the command is whole  ", .hint }, .{ "Alt-⏎", .accent }, .{ " always a line", .hint } });
}

fn shotHistory(d: D) void {
    var y = scrollback(d, 0);
    const end = d.prompt(y, "", "", &.{ .{ "lsearch", .cmd }, .{ " ", .plain }, .{ "-all", .opt } }, true);
    d.cursor(end, y);
    _ = d.text(end + 1, y, "-inline $words *a*", .hint);
    y += 1;
    d.rule(y, "");
    y += 1;
    _ = d.spans(1, y, &.{ .{ "→", .accent }, .{ " take   ", .hint }, .{ "Alt-→", .accent }, .{ " one word   ", .hint }, .{ "from 2 minutes ago in this folder", .hint } });
}

fn shotHistorySearch(d: D) void {
    var y: u16 = 0;
    const w = d.s.w;
    d.s.fill(0, 0, w, 9, ' ', .{ .bg = d.p.panel });
    const rows = [_]struct { []const u8, []const u8, []const u8 }{
        .{ "lsort -integer -decreasing [dict values $counts]", "here · 2 h", "ldi" },
        .{ "lsearch -all -inline $words *a*", "here · 2 min", "l" },
        .{ "dict for {k v} $counts {puts \"$k $v\"}", "~/proj · yesterday", "" },
        .{ "lmap w $words {string length $w}", "global · 3 d", "l" },
        .{ "llength [glob -nocomplain *.tcl]", "global · 5 d", "l" },
    };
    for (rows, 0..) |r, i| {
        const sel = i == 0;
        if (sel) d.band(0, y, w, d.p.sel);
        var x: u16 = 2;
        var k: usize = 0;
        while (k < r[0].len) : (k += 1) {
            const ch = r[0][k .. k + 1];
            const hit = (k == 0) or (sel and (k == 15 or k == 27));
            x = d.text(x, y, ch, if (hit) .match else if (sel) .bold else .plain);
        }
        _ = d.text(w - 22, y, r[1], .hint);
        if (sel) d.band(0, y, w, d.p.sel) else d.band(0, y, w, d.p.panel);
        y += 1;
    }
    y += 1;
    d.band(0, y, w, d.p.panel);
    _ = d.spans(1, y, &.{ .{ "history ", .hint }, .{ "ldi", .bold }, .{ "▏", .accent }, .{ "    5 of 1,284 · this folder first", .hint } });
    d.band(0, y, w, d.p.panel);
    y += 1;
    d.keys(y, &.{ .{ "↑↓", "move" }, .{ "⏎", "put in the editor" }, .{ "Tab", "this folder / all" }, .{ "Esc", "back" } });
    d.band(0, y, w, d.p.panel);
    y += 2;
    _ = d.prompt(y, "", "", &.{.{ "lsort -integer -decreasing [dict values $counts]", .hint }}, true);
}

fn shotResult(d: D) void {
    var y: u16 = 0;
    _ = d.prompt(y, "", "", &.{ .{ "dict", .cmd }, .{ " ", .plain }, .{ "create", .sub }, .{ " name ztcl tags ", .plain }, .{ "{tcl zig wasm vm tui}", .str }, .{ " deps ", .plain }, .{ "[", .brace }, .{ "info", .cmd }, .{ " ", .plain }, .{ "commands", .sub }, .{ "]", .brace } }, false);
    y += 1;
    _ = d.text(0, y, "dict · 3 keys", .accent);
    _ = d.text(d.s.w - 23, y, "1.8 ms · 4.1k cu · 9 KB", .hint);
    y += 1;
    _ = d.spans(2, y, &.{ .{ "name ", .variable }, .{ "ztcl", .plain } });
    y += 1;
    _ = d.spans(2, y, &.{ .{ "tags ", .variable }, .{ "list · 5  ", .hint }, .{ "tcl zig wasm vm tui", .plain } });
    y += 1;
    _ = d.spans(2, y, &.{ .{ "deps ", .variable }, .{ "list · 612  ", .hint }, .{ "after append apply array binary break catch cd chan clock close concat", .plain } });
    y += 1;
    _ = d.spans(7, y, &.{.{ "continue coroutine dict encoding eof error eval exec exit expr fblocked", .plain }});
    y += 1;
    _ = d.spans(7, y, &.{ .{ "… 590 more  ", .hint }, .{ "Alt-↓", .accent }, .{ " expand  ", .hint }, .{ "Alt-C", .accent }, .{ " copy as Tcl", .hint } });
    y += 2;
    _ = d.prompt(y, "", "", &.{}, true);
    d.cursor(2, y);
}

fn shotError(d: D) void {
    var y: u16 = 0;
    _ = d.prompt(y, "", "", &.{ .{ "proc", .cmd }, .{ " avg {xs} {expr {[tcl::mathop::+ {*}$xs] / [llength $xs]}}", .plain } }, false);
    y += 1;
    _ = d.prompt(y, "", "", &.{ .{ "avg", .cmd }, .{ " ", .plain }, .{ "{}", .str } }, false);
    y += 1;
    _ = d.spans(0, y, &.{ .{ "✗ ", .err }, .{ "divide by zero", .err }, .{ "   ARITH DIVZERO", .hint } });
    _ = d.text(d.s.w - 16, y, "0.05 ms · 61 cu", .hint);
    y += 1;
    _ = d.spans(2, y, &.{ .{ "in avg, line 1: ", .hint }, .{ "expr {[tcl::mathop::+ {*}$xs] / [llength $xs]}", .plain } });
    y += 1;
    _ = d.text(2 + 16 + 31, y, "^", .err);
    y += 1;
    _ = d.spans(2, y, &.{ .{ "▸ ", .accent }, .{ "errorInfo · 3 levels  ", .hint }, .{ "Alt-E", .accent }, .{ " open  ", .hint }, .{ "Alt-F", .accent }, .{ " propose a fix", .hint } });
    y += 2;
    _ = d.prompt(y, "", "", &.{}, true);
    d.cursor(2, y);
}

fn shotAssistFix(d: D) void {
    var y = scrollback(d, 0);
    _ = d.prompt(y, "", "", &.{ .{ "lsrot", .err }, .{ " ", .plain }, .{ "-integer", .opt }, .{ " ", .plain }, .{ "$counts", .variable } }, false);
    y += 1;
    _ = d.spans(0, y, &.{ .{ "✗ ", .err }, .{ "invalid command name \"lsrot\"", .err } });
    y += 1;
    const end = d.prompt(y, "", "", &.{ .{ "lsrot", .err }, .{ " ", .plain }, .{ "-integer", .opt }, .{ " ", .plain }, .{ "$counts", .variable } }, true);
    d.cursor(end, y);
    y += 1;
    d.rule(y, "did you mean");
    y += 1;
    d.band(0, y, d.s.w, d.p.sel);
    _ = d.text(30, d.spans(1, y, &.{ .{ "1 ", .accent }, .{ "lsort", .cmd }, .{ " -integer $counts", .plain } }) * 0 + y, "sorts a list · 2 letters swapped", .hint);
    d.band(0, y, d.s.w, d.p.sel);
    y += 1;
    _ = d.text(30, d.spans(1, y, &.{ .{ "2 ", .accent }, .{ "lset", .cmd }, .{ " -integer $counts", .plain } }) * 0 + y, "sets an element of a list · 2 edits", .hint);
    y += 1;
    _ = d.text(30, d.spans(1, y, &.{ .{ "3 ", .accent }, .{ "lsearch", .cmd }, .{ " -integer $counts", .plain } }) * 0 + y, "finds in a list · 3 edits", .hint);
    y += 1;
    d.keys(y, &.{ .{ "⏎/1–3", "put in the editor" }, .{ "Esc", "keep mine" }, .{ "offline", "no model" } });
}

fn shotAssistSearch(d: D) void {
    var y = scrollback(d, 0);
    const end = d.prompt(y, "", "", &.{.{ "?? count lines in a file", .accent }}, true);
    d.cursor(end, y);
    y += 1;
    d.rule(y, "the reference · 4 entries");
    y += 1;
    const rows = [_]struct { []const u8, []const u8, []const u8 }{
        .{ "ztcl::code wc", "Counts the lines, words, and bytes of files", "ztcl::code wc -l notes.txt" },
        .{ "split", "Splits a string into a list at characters", "llength [split [read $f] \\n]" },
        .{ "gets", "Reads one line of a channel", "while {[gets $f l] >= 0} {incr n}" },
        .{ "file size", "Gives the size of a file in bytes", "file size notes.txt" },
    };
    for (rows, 0..) |r, i| {
        if (i == 0) d.band(0, y, d.s.w, d.p.sel);
        var x = d.text(1, y, r[0], .cmd);
        x = @max(x + 1, 16);
        x = d.text(x, y, r[1], .dim);
        y += 1;
        _ = d.text(4, y, r[2], .ok);
        if (i == 0) {
            d.band(0, y - 1, d.s.w, d.p.sel);
        }
        y += 1;
        if (i == 1) break;
    }
    d.keys(y, &.{ .{ "↑↓", "entries" }, .{ "⏎", "put the example in the editor" }, .{ "F1", "the entry" }, .{ "Esc", "close" } });
}

fn shotAssistAsk(d: D) void {
    var y = scrollback(d, 0);
    _ = d.prompt(y, "", "", &.{ .{ "?? ", .hint }, .{ "every word of a file that has a digit, sorted, no repeats", .plain } }, true);
    y += 1;
    d.rule(y, "✦ local model · ollama qwen2.5-coder");
    y += 1;
    _ = d.spans(1, y, &.{ .{ "✦ ", .model }, .{ "lsort", .cmd }, .{ " ", .plain }, .{ "-unique", .opt }, .{ " ", .plain }, .{ "[", .brace }, .{ "lsearch", .cmd }, .{ " ", .plain }, .{ "-all -inline -regexp", .opt }, .{ " ", .plain }, .{ "[", .brace }, .{ "split", .cmd }, .{ " ", .plain }, .{ "[", .brace }, .{ "read", .cmd }, .{ " ", .plain }, .{ "$f", .variable }, .{ "]]", .brace }, .{ " ", .plain }, .{ "{\\d}", .str }, .{ "]", .brace } });
    y += 1;
    _ = d.text(3, y, "split makes a list of words, lsearch -regexp keeps the words with a digit,", .model);
    y += 1;
    _ = d.text(3, y, "lsort -unique drops the repeats. $f is an open channel of yours.", .model);
    y += 1;
    d.keys(y, &.{ .{ "⏎", "put in the editor (it does not run)" }, .{ "Alt-R", "again" }, .{ "Esc", "cancel" }, .{ "sent", "1 line, 3 names" } });
}

fn shotAssistConsent(d: D) void {
    var y: u16 = 0;
    const w = d.s.w;
    d.s.fill(0, 0, w, d.s.h - 1, ' ', .{ .bg = d.p.panel });
    for (0..d.s.h - 1) |r| for (0..w) |i| {
        d.s.at(@intCast(i), @intCast(r)).?.style.bg = d.p.panel;
    };
    _ = d.text(1, y, "✦ The first question to a model", .model);
    y += 2;
    _ = d.text(1, y, "The shell sends this to the program of your setting, and nothing more:", .plain);
    y += 2;
    const lines = [_]struct { []const u8, []const u8 }{
        .{ "provider", "a local program: ollama run qwen2.5-coder (JSON lines on stdin)" },
        .{ "kind", "ask" },
        .{ "words", "every word of a file that has a digit, sorted, no repeats" },
        .{ "names", "variables f, words · procs count · packages none" },
        .{ "reference", "lsort, lsearch, split, read" },
        .{ "values", "none: no value of a variable leaves the shell" },
    };
    for (lines) |l| {
        _ = d.text(3, y, l[0], .accent);
        _ = d.text(15, y, l[1], .plain);
        y += 1;
    }
    y += 1;
    _ = d.text(1, y, "Each answer has the mark ✦. It goes in the editor and runs only on your Enter.", .hint);
    y += 1;
    _ = d.text(1, y, "The setting stays off until you say yes; scripts never see it.", .hint);
    d.keys(d.s.h - 1, &.{ .{ "Y", "send, and ask me no more" }, .{ "O", "send this one" }, .{ "N", "no" }, .{ "F1", "how it works" } });
}

fn shotSystem(d: D) void {
    var y: u16 = 0;
    _ = d.prompt(y, "", "", &.{.{ ":ps", .accent }}, false);
    y += 1;
    const head = [_][]const u8{ "NODE", "STATE", "USE", "MEM / LIMIT", "CAPS" };
    const cols = [_]u16{ 0, 34, 46, 58, 76 };
    for (head, cols) |h, c| _ = d.text(c, y, h, .hint);
    y += 1;
    const rows = [_]struct { []const u8, Role, []const u8, []const u8, []const u8, []const u8 }{
        .{ "● main", .accent, "here", "12.4k cu", "3.1 / 64 MB", "file socket" },
        .{ "├─ ◆ child1  (interp)", .plain, "idle", "102 cu", "0.2 / 8 MB", "none" },
        .{ "├─ ◆ worker3  (thread)", .plain, "run", "88.0k cu/s", "6.4 / 32 MB", "socket" },
        .{ "│  └─ ◆ sandbox  (interp)", .plain, "wait", "1.2k cu", "0.4 / 4 MB", "none" },
        .{ "├─ ◆ crunch  (isolated)", .plain, "run", "410k cu/s", "21 / 128 MB", "none" },
        .{ "├─ ▣ vm1  (vm · ztcl-guest)", .plain, "run", "1 cpu", "96 / 256 MB", "net nat" },
        .{ "└─ ◇ image.wasm  (wasm)", .plain, "idle", "3.1M fuel", "2.0 / 16 MB", "wasi" },
    };
    for (rows, 0..) |r, i| {
        _ = d.text(cols[0], y, r[0], if (i == 0) r[1] else .plain);
        _ = d.text(cols[1], y, r[2], if (std.mem.eql(u8, r[2], "run")) .ok else .dim);
        _ = d.text(cols[2], y, r[3], .num);
        _ = d.text(cols[3], y, r[4], .plain);
        _ = d.text(cols[4], y, r[5], .opt);
        y += 1;
    }
    y += 1;
    const end = d.prompt(y, "", "", &.{ .{ ":enter", .accent }, .{ " w", .plain } }, true);
    d.cursor(end, y);
    y += 1;
    _ = menu(d, 7, y, 50, &.{
        .{ .kind = .namespace, .name = "worker3", .hit = &.{0}, .desc = "thread · eval through thread::send" },
    }, 0, "a context never gains a capability");
}

fn shotContext(d: D) void {
    var y: u16 = 0;
    _ = d.prompt(y, "main/worker3", "", &.{ .{ ":vars", .accent }, .{ " ::queue::*", .plain } }, false);
    y += 1;
    const rows = [_]struct { []const u8, []const u8, []const u8 }{
        .{ "::queue::items", "list · 41", "job7 job8 job9 job10 job11 job12 … 35 more" },
        .{ "::queue::head", "int", "7" },
        .{ "::queue::stats", "dict · 4", "done 6 failed 0 busy 1 wait 34" },
        .{ "::queue::lock", "array · 2", "(owner) worker3 (since) 12:04:31" },
    };
    for (rows) |r| {
        _ = d.text(2, y, r[0], .variable);
        _ = d.text(20, y, r[1], .hint);
        _ = d.text(32, y, r[2], .plain);
        y += 1;
    }
    y += 1;
    const end = d.prompt(y, "main/worker3", "", &.{ .{ "set", .cmd }, .{ " ::queue::head", .plain } }, true);
    d.cursor(end, y);
    y += 1;
    d.rule(y, "watch");
    y += 1;
    _ = d.spans(1, y, &.{ .{ "◉ ", .ok }, .{ "::queue::head", .variable }, .{ "  6 → 7", .num }, .{ "  12:04:33.120  write in worker3", .hint } });
    y += 1;
    _ = d.spans(1, y, &.{ .{ "◉ ", .ok }, .{ "proc next", .cmd }, .{ "  called 3× in 1 s, last: next job10 → job11", .hint } });
    y += 1;
    d.keys(y, &.{ .{ ":leave", "back to main" }, .{ ":unwatch", "stop a watch" }, .{ ":limits", "of this context" } });
}

fn shotZtk(d: D) void {
    var y: u16 = 0;
    _ = d.text(0, y, "wish-like: a window of ztk is live while you type", .hint);
    y += 1;
    const end = d.prompt(y, "", "", &.{ .{ ".tools.save", .num }, .{ " ", .plain }, .{ "configure", .sub }, .{ " -", .opt } }, true);
    d.cursor(end, y);
    y += 1;
    _ = menu(d, 22, y, 60, &.{
        .{ .kind = .option, .name = "-text", .desc = "The text of the button", .right = "\"Save\"" },
        .{ .kind = .option, .name = "-command", .desc = "The script of a press", .right = "save::now" },
        .{ .kind = .option, .name = "-state", .desc = "normal, active, or disabled", .right = "normal" },
        .{ .kind = .option, .name = "-image", .desc = "An image of the button", .right = "img::disk" },
        .{ .kind = .option, .name = "-width", .desc = "The width in characters", .right = "0" },
    }, 0, "current values from the widget · ztk provider");
}

/// The keys of the round 1 pictures, with their size and the depth.
const Shot = struct {
    name: []const u8,
    w: u16 = 92,
    h: u16 = 12,
    draw: *const fn (D) void,
    depth: enum { color, c16, mono, ascii } = .color,
};

pub const shots = [_]Shot{
    .{ .name = "complete", .draw = shotComplete },
    .{ .name = "complete-option", .h = 16, .draw = shotCompleteOption },
    .{ .name = "usage", .h = 9, .draw = shotUsage },
    .{ .name = "help", .h = 18, .draw = shotHelp },
    .{ .name = "edit", .h = 14, .draw = shotEdit },
    .{ .name = "history", .h = 8, .draw = shotHistory },
    .{ .name = "history-search", .h = 10, .draw = shotHistorySearch },
    .{ .name = "result", .h = 10, .draw = shotResult },
    .{ .name = "error", .h = 8, .draw = shotError },
    .{ .name = "assist-fix", .h = 12, .draw = shotAssistFix },
    .{ .name = "assist-search", .h = 11, .draw = shotAssistSearch },
    .{ .name = "assist-ask", .h = 10, .draw = shotAssistAsk },
    .{ .name = "assist-consent", .h = 15, .draw = shotAssistConsent },
    .{ .name = "system", .h = 13, .draw = shotSystem },
    .{ .name = "context", .h = 12, .draw = shotContext },
    .{ .name = "ztk", .h = 9, .draw = shotZtk },
    .{ .name = "complete-16", .draw = shotComplete, .depth = .c16 },
    .{ .name = "complete-mono", .draw = shotComplete, .depth = .mono },
    .{ .name = "complete-ascii", .draw = shotComplete, .depth = .ascii },
};

/// The 16 colors of a terminal, in the order of their index.
const ansi16 = [16]u24{ 0x000000, 0xaa3333, 0x338833, 0xaa7722, 0x3355aa, 0x8844aa, 0x338899, 0xbbbbbb, 0x666666, 0xdd5555, 0x55bb55, 0xddaa44, 0x5588dd, 0xbb77dd, 0x55bbcc, 0xffffff };

fn to16(c: ?u24) ?u24 {
    const v = c orelse return null;
    return ansi16[tui.index16(@intCast(v >> 16), @intCast((v >> 8) & 0xff), @intCast(v & 0xff))];
}

/// Writes NAME-light.svg, NAME-dark.svg, and NAME.txt of each shot.
pub fn writeShots(gpa: std.mem.Allocator, io: std.Io, dir: std.Io.Dir) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    for (shots) |shot| {
        for ([_]struct { []const u8, tui.Theme, *const Pal }{ .{ "light", tui.Theme.light, &Pal.light }, .{ "dark", tui.Theme.dark, &Pal.dark } }, 0..) |t, k| {
            var s = try Screen.init(a, shot.w, shot.h);
            s.clear(.{});
            shot.draw(.{ .s = &s, .p = t[2] });
            // The background of the theme is no fill of a cell.
            for (s.cells) |*c| if (c.style.bg) |bg| if (bg == t[2].bg) {
                c.style.bg = null;
            };
            switch (shot.depth) {
                .color => {},
                .c16 => for (s.cells) |*c| {
                    c.style.fg = to16(c.style.fg);
                    c.style.bg = to16(c.style.bg);
                },
                .mono, .ascii => for (s.cells) |*c| {
                    // With no color, a selected or marked cell is reverse.
                    const marked = c.style.bg != null and c.style.bg.? != t[2].panel;
                    c.style.fg = null;
                    c.style.bg = null;
                    c.style.reverse = c.style.reverse or marked;
                    if (shot.depth == .ascii) c.ch = tui.asciiOf(c.ch);
                },
            }
            var out: std.Io.Writer.Allocating = .init(a);
            if (k == 0) {
                try s.plain(&out.writer, shot.depth == .ascii);
                try dir.writeFile(io, .{ .sub_path = try std.fmt.allocPrint(a, "{s}.txt", .{shot.name}), .data = out.written() });
                out.clearRetainingCapacity();
            }
            try s.svg(&out.writer, t[1]);
            try dir.writeFile(io, .{ .sub_path = try std.fmt.allocPrint(a, "{s}-{s}.svg", .{ shot.name, t[0] }), .data = out.written() });
        }
    }
}

test "each picture of the design draws in each theme" {
    const a = std.testing.allocator;
    for (shots) |shot| for ([_]*const Pal{ &Pal.light, &Pal.dark }) |p| {
        var s = try Screen.init(a, shot.w, shot.h);
        defer s.deinit();
        shot.draw(.{ .s = &s, .p = p });
        var blank = true;
        for (s.cells) |c| if (c.ch != ' ') {
            blank = false;
        };
        try std.testing.expect(!blank);
    };
}
