//! Draws a small subset of SVG as vectors on a page of a PDF document.
//!
//! The subset is the one of the pictures of the website: `svg` with
//! `width`, `height`, and `viewBox`; `g` (its attributes pass to its
//! children); `rect` (with `rx` and a stroke); `line`; `circle`; `path`
//! with the commands M, L, H, V, C, and Z (and their relative forms); and
//! `text` with `x`, `y`, `fill`, `font-size`, `font-family`,
//! `font-weight`, `text-anchor`, and `textLength`. The reader is a scan
//! of the tags: it does not build a tree, and it skips each tag and
//! attribute that it does not know, such as `title` and `role`.
//!
//! Each coordinate maps from the box of the picture (y goes down) to the
//! page (y goes up) with one scale. A text uses the mono faces of the book
//! when its family names a mono font, else the sans faces; a weight of
//! `bold` or 600 or more takes the bold face. `textLength` scales the text
//! across with the operator `cm`, as `lengthAdjust="spacingAndGlyphs"`
//! asks.
// SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const pdf = @import("pdf.zig");

pub const Error = error{ OutOfMemory, BadSvg } || pdf.Error;

pub const Faces = struct { sans: u32, sans_bold: u32, mono: u32, mono_bold: u32 };

/// The width and height of the picture, from `width` and `height` or
/// else from `viewBox`.
pub fn size(src: []const u8) ?[2]f32 {
    const start = std.mem.indexOf(u8, src, "<svg") orelse return null;
    const end = std.mem.indexOfScalarPos(u8, src, start, '>') orelse return null;
    const tag = src[start..end];
    const w = num(attr(tag, "width") orelse "") orelse 0;
    const h = num(attr(tag, "height") orelse "") orelse 0;
    if (w > 0 and h > 0) return .{ w, h };
    const vb = box(tag) orelse return null;
    return .{ vb[2], vb[3] };
}

/// True when `bytes` look like an SVG file.
pub fn isSvg(bytes: []const u8) bool {
    const head = bytes[0..@min(bytes.len, 512)];
    return std.mem.indexOf(u8, head, "<svg") != null;
}

const Style = struct {
    fill: ?pdf.Rgb = .{ 0, 0, 0 },
    stroke: ?pdf.Rgb = null,
    stroke_width: f32 = 1,
    font_size: f32 = 16,
    mono: bool = false,
    bold: bool = false,
    anchor: enum { start, middle, end } = .start,
};

const Map = struct {
    k: f32,
    x0: f32,
    top: f32,
    vx: f32,
    vy: f32,
    fn x(m: Map, v: f32) f32 {
        return m.x0 + (v - m.vx) * m.k;
    }
    fn y(m: Map, v: f32) f32 {
        return m.top - (v - m.vy) * m.k;
    }
};

/// Draws the picture `src` on page `pg` of `doc` in the box with its top
/// left corner at (`x0`, `top`) and the width `w`. `a` holds the work data.
pub fn draw(a: std.mem.Allocator, doc: *pdf.Doc, pg: u32, src: []const u8, faces: Faces, x0: f32, top: f32, w: f32) Error!void {
    const sz = size(src) orelse return error.BadSvg;
    const start = std.mem.indexOf(u8, src, "<svg") orelse return error.BadSvg;
    const end = std.mem.indexOfScalarPos(u8, src, start, '>') orelse return error.BadSvg;
    const vb = box(src[start..end]) orelse [4]f32{ 0, 0, sz[0], sz[1] };
    const m: Map = .{ .k = w / vb[2], .x0 = x0, .top = top, .vx = vb[0], .vy = vb[1] };
    var stack: std.ArrayList(Style) = .empty;
    try stack.append(a, apply(.{}, src[start..end]));
    var buf: std.ArrayList(u8) = .empty;
    var i = end + 1;
    while (std.mem.indexOfScalarPos(u8, src, i, '<')) |lt| {
        const gt = std.mem.indexOfScalarPos(u8, src, lt, '>') orelse break;
        var tag = src[lt + 1 .. gt];
        i = gt + 1;
        if (tag.len == 0 or tag[0] == '!' or tag[0] == '?') {
            // A comment can hold '>': skip to its end.
            if (std.mem.startsWith(u8, src[lt..], "<!--")) {
                const ce = std.mem.indexOfPos(u8, src, lt, "-->") orelse break;
                i = ce + 3;
            }
            continue;
        }
        if (tag[0] == '/') {
            if (std.mem.startsWith(u8, tag, "/g") and stack.items.len > 1) _ = stack.pop();
            continue;
        }
        const self_close = tag[tag.len - 1] == '/';
        if (self_close) tag = tag[0 .. tag.len - 1];
        const name_end = std.mem.indexOfAny(u8, tag, " \t\r\n") orelse tag.len;
        const name = tag[0..name_end];
        const st = apply(stack.items[stack.items.len - 1], tag);
        if (std.mem.eql(u8, name, "g")) {
            if (!self_close) try stack.append(a, st);
        } else if (std.mem.eql(u8, name, "rect")) {
            const rx = num(attr(tag, "x") orelse "0") orelse 0;
            const ry = num(attr(tag, "y") orelse "0") orelse 0;
            const rw = num(attr(tag, "width") orelse "0") orelse 0;
            const rh = num(attr(tag, "height") orelse "0") orelse 0;
            const r = @min(num(attr(tag, "rx") orelse "0") orelse 0, @min(rw, rh) / 2);
            if (rw <= 0 or rh <= 0) continue;
            buf.clearRetainingCapacity();
            if (r > 0) {
                try roundRect(a, &buf, m, rx, ry, rw, rh, r);
            } else {
                try buf.print(a, "{d:.3} {d:.3} {d:.3} {d:.3} re\n", .{ m.x(rx), m.y(ry + rh), rw * m.k, rh * m.k });
            }
            try paint(a, doc, pg, &buf, st, m);
        } else if (std.mem.eql(u8, name, "line")) {
            const x1 = num(attr(tag, "x1") orelse "0") orelse 0;
            const y1 = num(attr(tag, "y1") orelse "0") orelse 0;
            const x2 = num(attr(tag, "x2") orelse "0") orelse 0;
            const y2 = num(attr(tag, "y2") orelse "0") orelse 0;
            buf.clearRetainingCapacity();
            try buf.print(a, "{d:.3} {d:.3} m {d:.3} {d:.3} l\n", .{ m.x(x1), m.y(y1), m.x(x2), m.y(y2) });
            var ls = st;
            ls.fill = null;
            try paint(a, doc, pg, &buf, ls, m);
        } else if (std.mem.eql(u8, name, "circle")) {
            const cx = num(attr(tag, "cx") orelse "0") orelse 0;
            const cy = num(attr(tag, "cy") orelse "0") orelse 0;
            const r = num(attr(tag, "r") orelse "0") orelse 0;
            if (r <= 0) continue;
            buf.clearRetainingCapacity();
            try roundRect(a, &buf, m, cx - r, cy - r, 2 * r, 2 * r, r);
            try paint(a, doc, pg, &buf, st, m);
        } else if (std.mem.eql(u8, name, "path")) {
            buf.clearRetainingCapacity();
            try pathOps(a, &buf, m, attr(tag, "d") orelse continue);
            try paint(a, doc, pg, &buf, st, m);
        } else if (std.mem.eql(u8, name, "text")) {
            if (self_close) continue;
            const close = std.mem.indexOfPos(u8, src, i, "</text>") orelse break;
            const raw_text = src[i..close];
            i = close + 7;
            const text = try unescape(a, raw_text);
            if (text.len == 0 or st.fill == null) continue;
            const face = if (st.mono) (if (st.bold) faces.mono_bold else faces.mono) else (if (st.bold) faces.sans_bold else faces.sans);
            const fs = st.font_size * m.k;
            var tx = num(attr(tag, "x") orelse "0") orelse 0;
            const ty = num(attr(tag, "y") orelse "0") orelse 0;
            const natural = try doc.measure(face, fs, text);
            var scale: f32 = 1;
            if (attr(tag, "textLength")) |tl| if (num(tl)) |want| if (natural > 0 and want > 0) {
                scale = want * m.k / natural;
            };
            const width = natural * scale;
            switch (st.anchor) {
                .start => {},
                .middle => tx -= width / 2 / m.k,
                .end => tx -= width / m.k,
            }
            if (@abs(scale - 1) > 0.001) {
                buf.clearRetainingCapacity();
                try buf.print(a, "q {d:.4} 0 0 1 0 0 cm\n", .{scale});
                try doc.raw(pg, buf.items);
                _ = try doc.text(pg, face, fs, m.x(tx) / scale, m.y(ty), text, st.fill.?, false);
                try doc.raw(pg, "Q\n");
            } else {
                _ = try doc.text(pg, face, fs, m.x(tx), m.y(ty), text, st.fill.?, false);
            }
        } else if (std.mem.eql(u8, name, "title") or std.mem.eql(u8, name, "desc")) {
            // Their text is not drawn.
            const close_tag = if (name[0] == 't') "</title>" else "</desc>";
            const close = std.mem.indexOfPos(u8, src, i, close_tag) orelse break;
            i = close + close_tag.len;
        }
    }
}

/// Fills and strokes the path in `buf` with the style `st`.
fn paint(a: std.mem.Allocator, doc: *pdf.Doc, pg: u32, buf: *std.ArrayList(u8), st: Style, m: Map) Error!void {
    if (st.fill == null and st.stroke == null) return;
    var pre: std.ArrayList(u8) = .empty;
    try pre.appendSlice(a, "q\n");
    if (st.fill) |f| try pre.print(a, "{d:.3} {d:.3} {d:.3} rg\n", .{ f[0], f[1], f[2] });
    if (st.stroke) |s| try pre.print(a, "{d:.3} {d:.3} {d:.3} RG {d:.3} w\n", .{ s[0], s[1], s[2], st.stroke_width * m.k });
    try pre.appendSlice(a, buf.items);
    const op: []const u8 = if (st.fill != null and st.stroke != null) "B\n" else if (st.fill != null) "f\n" else "S\n";
    try pre.appendSlice(a, op);
    try pre.appendSlice(a, "Q\n");
    try doc.raw(pg, pre.items);
}

/// A rectangle with corners of radius `r`, as four curves: a circle when
/// `r` is half of a square.
fn roundRect(a: std.mem.Allocator, buf: *std.ArrayList(u8), m: Map, x: f32, y: f32, w: f32, h: f32, r: f32) !void {
    const c = r * 0.5523;
    const pts = [_][2]f32{
        .{ x + r, y },         .{ x + w - r, y },         .{ x + w - r + c, y },     .{ x + w, y + r - c }, .{ x + w, y + r },
        .{ x + w, y + h - r }, .{ x + w, y + h - r + c }, .{ x + w - r + c, y + h }, .{ x + w - r, y + h }, .{ x + r, y + h },
        .{ x + r - c, y + h }, .{ x, y + h - r + c },     .{ x, y + h - r },         .{ x, y + r },         .{ x, y + r - c },
        .{ x + r - c, y },     .{ x + r, y },
    };
    try buf.print(a, "{d:.3} {d:.3} m\n", .{ m.x(pts[0][0]), m.y(pts[0][1]) });
    var k: usize = 1;
    while (k < pts.len) {
        // A line, then a curve of three points, four times.
        try buf.print(a, "{d:.3} {d:.3} l\n", .{ m.x(pts[k][0]), m.y(pts[k][1]) });
        try buf.print(a, "{d:.3} {d:.3} {d:.3} {d:.3} {d:.3} {d:.3} c\n", .{ m.x(pts[k + 1][0]), m.y(pts[k + 1][1]), m.x(pts[k + 2][0]), m.y(pts[k + 2][1]), m.x(pts[k + 3][0]), m.y(pts[k + 3][1]) });
        k += 4;
    }
    try buf.appendSlice(a, "h\n");
}

/// The operators of the path data `d`.
fn pathOps(a: std.mem.Allocator, buf: *std.ArrayList(u8), m: Map, d: []const u8) !void {
    var p: Num = .{ .s = d };
    var cx: f32 = 0;
    var cy: f32 = 0;
    var sx: f32 = 0;
    var sy: f32 = 0;
    var cmd: u8 = 'M';
    while (true) {
        p.skip();
        if (p.i >= d.len) break;
        const ch = d[p.i];
        if (std.ascii.isAlphabetic(ch)) {
            cmd = ch;
            p.i += 1;
            if (cmd == 'Z' or cmd == 'z') {
                try buf.appendSlice(a, "h\n");
                cx = sx;
                cy = sy;
            }
            continue;
        }
        const rel = std.ascii.isLower(cmd);
        const bx = if (rel) cx else 0;
        const by = if (rel) cy else 0;
        switch (std.ascii.toUpper(cmd)) {
            'M', 'L' => {
                const x = bx + (p.next() orelse break);
                const y = by + (p.next() orelse break);
                try buf.print(a, "{d:.3} {d:.3} {s}\n", .{ m.x(x), m.y(y), if (std.ascii.toUpper(cmd) == 'M') "m" else "l" });
                if (std.ascii.toUpper(cmd) == 'M') {
                    sx = x;
                    sy = y;
                    // More pairs after a move are lines.
                    cmd = if (rel) 'l' else 'L';
                }
                cx = x;
                cy = y;
            },
            'H' => {
                cx = bx + (p.next() orelse break);
                try buf.print(a, "{d:.3} {d:.3} l\n", .{ m.x(cx), m.y(cy) });
            },
            'V' => {
                cy = by + (p.next() orelse break);
                try buf.print(a, "{d:.3} {d:.3} l\n", .{ m.x(cx), m.y(cy) });
            },
            'C' => {
                var v: [6]f32 = undefined;
                for (&v, 0..) |*x, k| x.* = (if (k % 2 == 0) bx else by) + (p.next() orelse return);
                try buf.print(a, "{d:.3} {d:.3} {d:.3} {d:.3} {d:.3} {d:.3} c\n", .{ m.x(v[0]), m.y(v[1]), m.x(v[2]), m.y(v[3]), m.x(v[4]), m.y(v[5]) });
                cx = v[4];
                cy = v[5];
            },
            else => {
                // An unknown command: skip its numbers.
                _ = p.next() orelse break;
            },
        }
    }
}

const Num = struct {
    s: []const u8,
    i: usize = 0,
    fn skip(n: *Num) void {
        while (n.i < n.s.len and (n.s[n.i] == ' ' or n.s[n.i] == ',' or n.s[n.i] == '\n' or n.s[n.i] == '\t' or n.s[n.i] == '\r')) n.i += 1;
    }
    fn next(n: *Num) ?f32 {
        n.skip();
        const start = n.i;
        if (n.i < n.s.len and (n.s[n.i] == '-' or n.s[n.i] == '+')) n.i += 1;
        var dot = false;
        while (n.i < n.s.len) : (n.i += 1) {
            const ch = n.s[n.i];
            if (std.ascii.isDigit(ch)) continue;
            if (ch == '.' and !dot) {
                dot = true;
                continue;
            }
            break;
        }
        if (n.i == start) return null;
        return std.fmt.parseFloat(f32, n.s[start..n.i]) catch null;
    }
};

/// The style of `tag` over the style `base` of its parent.
fn apply(base: Style, tag: []const u8) Style {
    var st = base;
    if (attr(tag, "fill")) |f| st.fill = color(f);
    if (attr(tag, "stroke")) |s| st.stroke = color(s);
    if (attr(tag, "stroke-width")) |w| st.stroke_width = num(w) orelse st.stroke_width;
    if (attr(tag, "font-size")) |s| st.font_size = num(s) orelse st.font_size;
    if (attr(tag, "font-family")) |f| st.mono = std.mem.indexOf(u8, f, "mono") != null or std.mem.indexOf(u8, f, "Menlo") != null or std.mem.indexOf(u8, f, "Consolas") != null;
    if (attr(tag, "font-weight")) |w| st.bold = std.mem.eql(u8, w, "bold") or std.mem.eql(u8, w, "bolder") or (num(w) orelse 400) >= 600;
    if (attr(tag, "text-anchor")) |t| st.anchor = if (std.mem.eql(u8, t, "middle")) .middle else if (std.mem.eql(u8, t, "end")) .end else .start;
    return st;
}

/// The value of the attribute `name` in `tag`, with no quotes.
fn attr(tag: []const u8, name: []const u8) ?[]const u8 {
    var i: usize = 0;
    while (std.mem.indexOfPos(u8, tag, i, name)) |at| {
        i = at + name.len;
        // The name stands alone: a space before it and '=' after it.
        if (at == 0 or !std.ascii.isWhitespace(tag[at - 1])) continue;
        if (i >= tag.len or tag[i] != '=') continue;
        if (i + 1 >= tag.len) return null;
        const q = tag[i + 1];
        if (q != '"' and q != '\'') continue;
        const close = std.mem.indexOfScalarPos(u8, tag, i + 2, q) orelse return null;
        return tag[i + 2 .. close];
    }
    return null;
}

fn num(s: []const u8) ?f32 {
    var t = std.mem.trim(u8, s, " ");
    if (std.mem.endsWith(u8, t, "px")) t = t[0 .. t.len - 2];
    return std.fmt.parseFloat(f32, t) catch null;
}

fn box(tag: []const u8) ?[4]f32 {
    var n: Num = .{ .s = attr(tag, "viewBox") orelse return null };
    var v: [4]f32 = undefined;
    for (&v) |*x| x.* = n.next() orelse return null;
    if (v[2] <= 0 or v[3] <= 0) return null;
    return v;
}

/// A color of the form #rgb or #rrggbb, a few names, or null for "none".
fn color(s: []const u8) ?pdf.Rgb {
    if (std.mem.eql(u8, s, "none") or std.mem.eql(u8, s, "transparent")) return null;
    if (std.mem.eql(u8, s, "white")) return .{ 1, 1, 1 };
    if (std.mem.eql(u8, s, "black")) return .{ 0, 0, 0 };
    if (s.len == 7 and s[0] == '#') {
        var v: [3]f32 = undefined;
        for (&v, 0..) |*x, k| x.* = @as(f32, @floatFromInt(std.fmt.parseInt(u8, s[1 + 2 * k .. 3 + 2 * k], 16) catch return .{ 0, 0, 0 })) / 255;
        return v;
    }
    if (s.len == 4 and s[0] == '#') {
        var v: [3]f32 = undefined;
        for (&v, 0..) |*x, k| x.* = @as(f32, @floatFromInt(std.fmt.parseInt(u8, s[1 + k .. 2 + k], 16) catch return .{ 0, 0, 0 })) / 15;
        return v;
    }
    return .{ 0, 0, 0 };
}

/// The text with the entities `&lt;`, `&gt;`, `&amp;`, `&quot;`, `&apos;`,
/// and `&#N;` or `&#xN;` replaced.
fn unescape(a: std.mem.Allocator, s: []const u8) ![]const u8 {
    if (std.mem.indexOfScalar(u8, s, '&') == null) return s;
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < s.len) {
        if (s[i] != '&') {
            try out.append(a, s[i]);
            i += 1;
            continue;
        }
        const semi = std.mem.indexOfScalarPos(u8, s, i, ';') orelse {
            try out.append(a, '&');
            i += 1;
            continue;
        };
        const e = s[i + 1 .. semi];
        const named = [_]struct { []const u8, []const u8 }{ .{ "lt", "<" }, .{ "gt", ">" }, .{ "amp", "&" }, .{ "quot", "\"" }, .{ "apos", "'" }, .{ "nbsp", "\u{a0}" } };
        var done = false;
        for (named) |nm| if (std.mem.eql(u8, e, nm[0])) {
            try out.appendSlice(a, nm[1]);
            done = true;
        };
        if (!done and e.len > 1 and e[0] == '#') {
            const cp = if (e[1] == 'x') std.fmt.parseInt(u21, e[2..], 16) catch 0xfffd else std.fmt.parseInt(u21, e[1..], 10) catch 0xfffd;
            var tmp: [4]u8 = undefined;
            const n = std.unicode.utf8Encode(cp, &tmp) catch 0;
            try out.appendSlice(a, tmp[0..n]);
            done = true;
        }
        if (!done) try out.appendSlice(a, s[i .. semi + 1]);
        i = semi + 1;
    }
    return out.items;
}

test "svg: size, colors, attributes, and the numbers of a path" {
    try std.testing.expectEqual([2]f32{ 740, 476 }, size("<svg xmlns=\"x\" viewBox=\"0 0 740 476\" width=\"740\" height=\"476\">").?);
    try std.testing.expectEqual([2]f32{ 10, 20 }, size("<svg viewBox=\"0 0 10 20\">").?);
    try std.testing.expectEqual(pdf.Rgb{ 1, 0, 0 }, color("#ff0000").?);
    try std.testing.expect(color("none") == null);
    try std.testing.expectEqualStrings("3", attr(" x=\"1\" font-size=\"12\" size=\"3\"", "size") orelse "");
    try std.testing.expectEqualStrings("12", attr(" x=\"1\" font-size=\"12\" size=\"3\"", "font-size") orelse "");
    var n: Num = .{ .s = "142.0 57.0L147.0-62.0" };
    try std.testing.expectEqual(@as(f32, 142), n.next().?);
    try std.testing.expectEqual(@as(f32, 57), n.next().?);
    n.i += 1;
    try std.testing.expectEqual(@as(f32, 147), n.next().?);
    try std.testing.expectEqual(@as(f32, -62), n.next().?);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectEqualStrings("a<b & \u{2014}", try unescape(arena.allocator(), "a&lt;b &amp; &#x2014;"));
}
