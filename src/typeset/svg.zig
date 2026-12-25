//! Draws a small subset of SVG as vectors on a page of a PDF document.
//!
//! The subset is the one of the pictures of the website: `svg` with
//! `width`, `height`, and `viewBox`; `g` and `a` (their attributes pass to
//! their children); `rect` (with `rx` and a stroke); `line`; `circle`;
//! `path` with the path data of `pathdata.zig`; `image` with a PNG or a
//! JPEG in a `data:` address; and `text` with `x`, `y`, `fill`,
//! `font-size`, `font-family`, `font-weight`, `text-anchor`, and
//! `textLength`. A `clip-path` names a `clipPath` of the same shapes. A
//! `style` sheet has rules for a tag or for one class, and an attribute
//! `style` comes after them.
//!
//! The reader is a scan of the tags: it does not build a tree. Each tag,
//! attribute, and rule that changes the picture and that it does not draw
//! goes into a list, and the book gives a message with it.
//!
//! Each coordinate maps from the box of the picture (y goes down) to the
//! page (y goes up) with one scale. A text uses the mono faces of the book
//! when its family names a mono font, else the sans faces; a weight of
//! `bold` or 600 or more takes the bold face. `textLength` scales the text
//! across with the operator `cm`, as `lengthAdjust="spacingAndGlyphs"`
//! asks.
// Copyright (c) 2026 Jeremy Collins
// SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const pathdata = @import("pathdata.zig");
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
    /// The value of `clip-path`. It is for the tag alone and not for its children.
    clip: []const u8 = "",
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

/// A rule of a style sheet: the properties `body` for a tag, or for a class.
const Rule = struct { name: []const u8, class: bool, body: []const u8 };
const Clip = struct { id: []const u8, body: []const u8 };

/// What the picture says one time for all of its shapes, and the list of
/// what the reader does not draw.
const Look = struct {
    a: std.mem.Allocator,
    rules: std.ArrayList(Rule) = .empty,
    clips: std.ArrayList(Clip) = .empty,
    missed: *std.ArrayList([]const u8),
    /// The steps that are left: a small file can ask for each rule at each
    /// shape, and for a long clip path again and again.
    left: usize = 4_000_000,

    fn miss(l: *Look, comptime fmt: []const u8, args: anytype) Error!void {
        // Twenty names tell enough.
        if (l.missed.items.len >= 20) return;
        var what = try std.fmt.allocPrint(l.a, fmt, args);
        if (what.len > 60) {
            // The cut stands before a letter and not inside it.
            var n: usize = 60;
            while (n > 0 and what[n] & 0xc0 == 0x80) n -= 1;
            what = what[0..n];
        }
        for (l.missed.items) |m| if (std.mem.eql(u8, m, what)) return;
        try l.missed.append(l.a, what);
    }

    /// The length `v`, or `else_` when the reader does not know its unit.
    fn length(l: *Look, v: []const u8, else_: f32) Error!f32 {
        if (num(v)) |n| return n;
        if (!std.mem.eql(u8, v, "inherit")) try l.miss("the length {s}", .{v});
        return else_;
    }

    fn spend(l: *Look, steps: usize) Error!void {
        if (steps > l.left) return error.BadSvg;
        l.left -= steps;
    }

    /// Finds the style sheets and the clip paths, which can stand anywhere.
    fn read(l: *Look, src: []const u8) Error!void {
        var i: usize = 0;
        while (nextTag(src, &i)) |t| {
            if (t.closes or t.empty) continue;
            const is_style = std.mem.eql(u8, t.name, "style");
            if (!is_style and !std.mem.eql(u8, t.name, "clipPath")) continue;
            const body = inner(src, &i, t.name);
            if (is_style) {
                try l.sheet(body);
            } else {
                if (attr(t.text, "clipPathUnits")) |u| if (!std.mem.eql(u8, u, "userSpaceOnUse")) try l.miss("clipPathUnits", .{});
                try l.clips.append(l.a, .{ .id = attr(t.text, "id") orelse "", .body = body });
            }
        }
    }

    fn sheet(l: *Look, body: []const u8) Error!void {
        var css: std.ArrayList(u8) = .empty;
        var i: usize = 0;
        while (std.mem.indexOfPos(u8, body, i, "/*")) |at| {
            try css.appendSlice(l.a, body[i..at]);
            i = if (std.mem.indexOfPos(u8, body, at + 2, "*/")) |e| e + 2 else body.len;
        }
        try css.appendSlice(l.a, body[i..]);
        const s = css.items;
        i = 0;
        while (std.mem.indexOfAnyPos(u8, s, i, "{;")) |open| {
            var names = std.mem.trim(u8, s[i..open], white);
            if (std.mem.startsWith(u8, names, "<![CDATA[")) names = std.mem.trim(u8, names[9..], white);
            if (names.len > 0 and names[0] == '@') {
                // A rule for a dark screen has nothing to say on paper.
                if (std.mem.indexOf(u8, names, "dark") == null) try l.miss("{s}", .{names[0 .. std.mem.indexOfAny(u8, names, white) orelse names.len]});
                i = if (s[open] == ';') open + 1 else blockEnd(s, open);
                continue;
            }
            if (s[open] == ';') {
                i = open + 1;
                continue;
            }
            const close = std.mem.indexOfScalarPos(u8, s, open, '}') orelse s.len;
            i = @min(close + 1, s.len);
            var it = std.mem.splitScalar(u8, names, ',');
            while (it.next()) |raw| {
                const n = std.mem.trim(u8, raw, white);
                const class = n.len > 0 and n[0] == '.';
                const word = if (class) n[1..] else n;
                const plain = word.len > 0 and for (word) |c| {
                    if (!std.ascii.isAlphanumeric(c) and c != '-' and c != '_') break false;
                } else true;
                if (!plain) {
                    try l.miss("the rule {s}", .{n});
                } else try l.rules.append(l.a, .{ .name = word, .class = class, .body = s[open + 1 .. close] });
            }
        }
    }

    /// The style of a tag over the style `base` of its parent: first its
    /// attributes, then the rules for the tag, the rules for its classes,
    /// and its attribute `style`.
    fn style(l: *Look, base: Style, t: Tag) Error!Style {
        var st = base;
        st.clip = "";
        var it: Attrs = .{ .s = t.text };
        while (it.next()) |at| try l.set(&st, t.name, at.name, at.value);
        const classes = attr(t.text, "class") orelse "";
        try l.spend(l.rules.items.len * (1 + classes.len / 16));
        for ([_]bool{ false, true }) |class| for (l.rules.items) |r| {
            if (r.class != class) continue;
            const fits = if (class) hasWord(classes, r.name) else std.mem.eql(u8, r.name, t.name);
            if (!fits) continue;
            try l.spend(r.body.len);
            try l.properties(&st, t.name, r.body);
        };
        if (attr(t.text, "style")) |s| try l.properties(&st, t.name, s);
        return st;
    }

    fn properties(l: *Look, st: *Style, tag: []const u8, body: []const u8) Error!void {
        var it = std.mem.splitScalar(u8, body, ';');
        while (it.next()) |one| {
            const colon = std.mem.indexOfScalar(u8, one, ':') orelse continue;
            var value = std.mem.trim(u8, one[colon + 1 ..], white);
            if (std.mem.endsWith(u8, value, "!important")) value = std.mem.trimEnd(u8, value[0 .. value.len - 10], white);
            const name = std.mem.trim(u8, one[0..colon], white);
            // A shape reads its place and its size from its attributes alone.
            if (lengths.has(name) and !std.mem.eql(u8, tag, "svg")) try l.miss("{s} in a style", .{name}) else try l.set(st, tag, name, value);
        }
    }

    /// Sets the property or attribute `name`. One that the picture needs and
    /// that is not drawn goes into the list.
    fn set(l: *Look, st: *Style, tag: []const u8, name: []const u8, v: []const u8) Error!void {
        const Known = enum { fill, stroke, font, @"stroke-width", @"font-size", @"font-family", @"font-weight", @"text-anchor", @"clip-path" };
        if (std.meta.stringToEnum(Known, name)) |k| switch (k) {
            .fill, .stroke => {
                const c: ?pdf.Rgb = if (std.mem.eql(u8, v, "none") or std.mem.eql(u8, v, "transparent")) null else color(v) orelse unknown: {
                    try l.miss("the color {s}", .{v});
                    break :unknown seeThrough(v) orelse .{ 0, 0, 0 };
                };
                if (k == .fill) st.fill = c else st.stroke = c;
            },
            // `font: 600 15px Inter, sans-serif`: the words before the size,
            // the size, which can have a line height after it, and the family.
            .font => {
                var it = std.mem.tokenizeAny(u8, v, white);
                while (it.next()) |w| {
                    const size_word = w[0 .. std.mem.indexOfScalar(u8, w, '/') orelse w.len];
                    if (std.mem.endsWith(u8, size_word, "px")) {
                        try l.set(st, tag, "font-size", size_word);
                        return l.set(st, tag, "font-family", it.rest());
                    }
                    if (std.mem.eql(u8, w, "italic") or std.mem.eql(u8, w, "oblique")) try l.miss("font-style", .{}) else try l.set(st, tag, "font-weight", w);
                }
                try l.miss("font", .{});
            },
            .@"stroke-width" => st.stroke_width = try l.length(v, st.stroke_width),
            .@"font-size" => st.font_size = try l.length(v, st.font_size),
            .@"font-family" => st.mono = std.mem.indexOf(u8, v, "mono") != null or std.mem.indexOf(u8, v, "Menlo") != null or std.mem.indexOf(u8, v, "Consolas") != null,
            .@"font-weight" => st.bold = std.mem.eql(u8, v, "bold") or std.mem.eql(u8, v, "bolder") or (num(v) orelse 400) >= 600,
            .@"text-anchor" => st.anchor = if (std.mem.eql(u8, v, "middle")) .middle else if (std.mem.eql(u8, v, "end")) .end else .start,
            .@"clip-path" => st.clip = v,
        } else if (lengths.has(name)) {
            // The figure has the size of the page, so `100%` of the whole picture is no loss.
            if (!std.mem.eql(u8, tag, "svg")) _ = try l.length(v, 0);
        } else if (!plain_names.has(name) and !std.mem.startsWith(u8, name, "xmlns") and
            !std.mem.startsWith(u8, name, "aria-") and !std.mem.startsWith(u8, name, "data-"))
        {
            // The value that a picture has with no such attribute changes nothing.
            const normal = defaults.get(name) orelse "none";
            if (std.mem.eql(u8, v, normal) or std.mem.eql(u8, v, "none")) return;
            try l.miss("{s}", .{name});
        }
    }

    /// The shapes of the clip path that `value` names, as a path in `buf`.
    /// False when there is none.
    fn clip(l: *Look, buf: *std.ArrayList(u8), m: Map, value: []const u8) Error!bool {
        const v = std.mem.trim(u8, value, white);
        if (std.mem.eql(u8, v, "none")) return false;
        try l.spend(l.clips.items.len);
        const id = if (std.mem.startsWith(u8, v, "url(") and v[v.len - 1] == ')') std.mem.trim(u8, v[4 .. v.len - 1], "\"'# ") else "";
        for (l.clips.items) |c| {
            if (id.len == 0 or !std.mem.eql(u8, c.id, id)) continue;
            try l.spend(c.body.len);
            var i: usize = 0;
            while (nextTag(c.body, &i)) |t| {
                if (t.closes) continue;
                const st = try l.style(.{}, t);
                if (st.clip.len > 0 and !std.mem.eql(u8, st.clip, "none")) try l.miss("clip-path in a clipPath", .{});
                if (!try shape(l.a, buf, m, t)) try l.miss("<{s}> in a clipPath", .{t.name});
            }
            // With no shape inside, nothing can be seen.
            try buf.appendSlice(l.a, if (buf.items.len == 0) "0 0 0 0 re W n\n" else "W n\n");
            return true;
        }
        try l.miss("clip-path", .{});
        return false;
    }

    /// Draws one shape, picture, or text. `words` is what stands in it.
    fn element(l: *Look, doc: *pdf.Doc, pg: u32, faces: Faces, m: Map, st: Style, t: Tag, words: []const u8) Error!void {
        const a = l.a;
        var buf: std.ArrayList(u8) = .empty;
        if (std.mem.eql(u8, t.name, "text")) return l.text(doc, pg, faces, m, st, t, words);
        if (std.mem.eql(u8, t.name, "image")) return l.picture(doc, pg, m, t);
        _ = try shape(a, &buf, m, t);
        if (buf.items.len == 0) return;
        var s = st;
        if (std.mem.eql(u8, t.name, "line")) s.fill = null;
        try paint(a, doc, pg, &buf, s, m);
    }

    fn picture(l: *Look, doc: *pdf.Doc, pg: u32, m: Map, t: Tag) Error!void {
        const href = attr(t.text, "href") orelse attr(t.text, "xlink:href") orelse "";
        const comma = std.mem.indexOfScalar(u8, href, ',') orelse 0;
        if (!std.mem.startsWith(u8, href, "data:image/") or !std.mem.endsWith(u8, href[0..comma], ";base64")) return l.miss("<image> with no PNG or JPEG inside", .{});
        const b64 = std.base64.standard.decoderWithIgnore(white);
        const src = href[comma + 1 ..];
        const bytes = try l.a.alloc(u8, b64.calcSizeUpperBound(src.len));
        const len = b64.decode(bytes, src) catch return l.miss("<image> with broken data", .{});
        const img = doc.addImage(bytes[0..len]) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return l.miss("<image> with no PNG or JPEG inside", .{}),
        };
        const px = doc.imageSize(img);
        const iw: f32 = @floatFromInt(@max(px[0], 1));
        const ih: f32 = @floatFromInt(@max(px[1], 1));
        const w = len0(t, "width") orelse if (len0(t, "height")) |h| h * iw / ih else iw;
        const h = len0(t, "height") orelse w * ih / iw;
        if (w <= 0 or h <= 0) return;
        // The whole picture in the middle of its box, as SVG has it.
        const k = @min(w / iw, h / ih);
        const x = (len0(t, "x") orelse 0) + (w - iw * k) / 2;
        const y = (len0(t, "y") orelse 0) + (h - ih * k) / 2;
        try doc.image(pg, img, m.x(x), m.y(y + ih * k), iw * k * m.k, ih * k * m.k);
    }

    fn text(l: *Look, doc: *pdf.Doc, pg: u32, faces: Faces, m: Map, st: Style, t: Tag, words: []const u8) Error!void {
        const a = l.a;
        var plain = words;
        if (std.mem.indexOfScalar(u8, words, '<') != null) {
            var out: std.ArrayList(u8) = .empty;
            var i: usize = 0;
            while (true) {
                const at = std.mem.indexOfScalarPos(u8, words, i, '<') orelse words.len;
                try out.appendSlice(a, words[i..at]);
                i = at;
                const in = nextTag(words, &i) orelse break;
                if (!in.closes) try l.miss("<{s}>", .{in.name});
            }
            plain = out.items;
        }
        const line = try unescape(a, plain);
        if (line.len == 0 or st.fill == null) return;
        const face = if (st.mono) (if (st.bold) faces.mono_bold else faces.mono) else (if (st.bold) faces.sans_bold else faces.sans);
        const fs = st.font_size * m.k;
        var tx = len0(t, "x") orelse 0;
        const ty = len0(t, "y") orelse 0;
        const natural = try doc.measure(face, fs, line);
        var scale: f32 = 1;
        if (len0(t, "textLength")) |want| if (natural > 0 and want > 0) {
            scale = want * m.k / natural;
        };
        const width = natural * scale;
        switch (st.anchor) {
            .start => {},
            .middle => tx -= width / 2 / m.k,
            .end => tx -= width / m.k,
        }
        if (@abs(scale - 1) > 0.001) {
            var buf: std.ArrayList(u8) = .empty;
            try buf.print(a, "q {d:.4} 0 0 1 0 0 cm\n", .{scale});
            try doc.raw(pg, buf.items);
            _ = try doc.text(pg, face, fs, m.x(tx) / scale, m.y(ty), line, st.fill.?, false);
            try doc.raw(pg, "Q\n");
        } else {
            _ = try doc.text(pg, face, fs, m.x(tx), m.y(ty), line, st.fill.?, false);
        }
    }
};

const white = " \t\r\n";

/// Attributes that a shape reads by itself, or that nobody sees on paper.
const plain_names = std.StaticStringMap(void).initComptime(.{
    .{"d"},             .{"id"},        .{"class"},     .{"style"},  .{"href"},    .{"role"},    .{"xlink:href"},  .{"lang"},
    .{"xml:lang"},      .{"xml:space"}, .{"target"},    .{"rel"},    .{"version"}, .{"viewBox"}, .{"baseProfile"}, .{"lengthAdjust"},
    .{"clipPathUnits"}, .{"tabindex"},  .{"focusable"}, .{"cursor"},
});
/// The attributes with the place and the size of a shape. A corner has one radius.
const lengths = std.StaticStringMap(void).initComptime(.{
    .{"x"}, .{"y"}, .{"x1"}, .{"y1"}, .{"x2"}, .{"y2"}, .{"cx"}, .{"cy"}, .{"r"}, .{"rx"}, .{"ry"}, .{"width"}, .{"height"}, .{"textLength"},
});
/// The value of an attribute that is the same as none.
const defaults = std.StaticStringMap([]const u8).initComptime(.{
    .{ "opacity", "1" },                         .{ "fill-opacity", "1" },      .{ "stroke-opacity", "1" },   .{ "stroke-linecap", "butt" },
    .{ "stroke-linejoin", "miter" },             .{ "fill-rule", "nonzero" },   .{ "clip-rule", "nonzero" },  .{ "font-style", "normal" },
    .{ "visibility", "visible" },                .{ "display", "inline" },      .{ "paint-order", "normal" }, .{ "dominant-baseline", "auto" },
    .{ "preserveAspectRatio", "xMidYMid meet" }, .{ "stroke-miterlimit", "4" },
});
const drawn = std.StaticStringMap(void).initComptime(.{ .{"rect"}, .{"line"}, .{"circle"}, .{"path"}, .{"text"}, .{"image"} });
/// Tags whose content is no part of the picture where it stands.
const hidden = std.StaticStringMap(void).initComptime(.{
    .{"title"}, .{"desc"},   .{"metadata"}, .{"defs"},   .{"style"},  .{"clipPath"}, .{"script"}, .{"linearGradient"}, .{"radialGradient"},
    .{"mask"},  .{"marker"}, .{"pattern"},  .{"filter"}, .{"symbol"},
});

/// Draws the picture `src` on page `pg` of `doc` in the box with its top
/// left corner at (`x0`, `top`) and the width `w`. `a` holds the work data,
/// and the names in `missed` of what the picture has and the page does not.
pub fn draw(a: std.mem.Allocator, doc: *pdf.Doc, pg: u32, src: []const u8, faces: Faces, x0: f32, top: f32, w: f32, missed: *std.ArrayList([]const u8)) Error!void {
    const sz = size(src) orelse return error.BadSvg;
    var i: usize = std.mem.indexOf(u8, src, "<svg") orelse return error.BadSvg;
    const root = nextTag(src, &i) orelse return error.BadSvg;
    const vb = box(root.text) orelse [4]f32{ 0, 0, sz[0], sz[1] };
    const m: Map = .{ .k = w / vb[2], .x0 = x0, .top = top, .vx = vb[0], .vy = vb[1] };
    var look: Look = .{ .a = a, .missed = missed };
    try look.read(src[i..]);
    const Open = struct { st: Style, clipped: bool = false };
    var stack: std.ArrayList(Open) = .empty;
    try stack.append(a, .{ .st = try look.style(.{}, root) });
    if (stack.items[0].st.clip.len > 0 and !std.mem.eql(u8, stack.items[0].st.clip, "none")) try look.miss("clip-path of the whole picture", .{});
    // A picture that stops on the way leaves no clip for the rest of the page.
    var clips: usize = 0;
    errdefer for (0..clips) |_| doc.raw(pg, "Q\n") catch {};
    while (nextTag(src, &i)) |t| {
        const group = std.mem.eql(u8, t.name, "g") or std.mem.eql(u8, t.name, "a");
        if (t.closes) {
            if (group and stack.items.len > 1) if (stack.pop().?.clipped) {
                try doc.raw(pg, "Q\n");
                clips -= 1;
            };
            continue;
        }
        if (hidden.has(t.name)) {
            if (!t.empty) _ = inner(src, &i, t.name);
            continue;
        }
        if (!group and !drawn.has(t.name)) {
            try look.miss("<{s}>", .{t.name});
            continue;
        }
        const st = try look.style(stack.items[stack.items.len - 1].st, t);
        const words = if (std.mem.eql(u8, t.name, "text") and !t.empty) inner(src, &i, "text") else "";
        if (group and t.empty) continue;
        var clip: std.ArrayList(u8) = .empty;
        const clipped = if (st.clip.len > 0) try look.clip(&clip, m, st.clip) else false;
        if (clipped) {
            try doc.raw(pg, "q\n");
            clips += 1;
            try doc.raw(pg, clip.items);
        }
        if (group) {
            try stack.append(a, .{ .st = st, .clipped = clipped });
            continue;
        }
        try look.element(doc, pg, faces, m, st, t, words);
        if (clipped) {
            try doc.raw(pg, "Q\n");
            clips -= 1;
        }
    }
    while (clips > 0) : (clips -= 1) try doc.raw(pg, "Q\n");
}

/// The path of a shape in `buf`: empty when nothing of it can be seen.
/// False for a tag that is no shape.
fn shape(a: std.mem.Allocator, buf: *std.ArrayList(u8), m: Map, t: Tag) Error!bool {
    const Shape = enum { rect, line, circle, path };
    switch (std.meta.stringToEnum(Shape, t.name) orelse return false) {
        .rect => {
            const x = len0(t, "x") orelse 0;
            const y = len0(t, "y") orelse 0;
            const w = len0(t, "width") orelse 0;
            const h = len0(t, "height") orelse 0;
            if (w <= 0 or h <= 0) return true;
            const r = @min(len0(t, "rx") orelse len0(t, "ry") orelse 0, @min(w, h) / 2);
            if (r > 0) {
                try roundRect(a, buf, m, x, y, w, h, r);
            } else try buf.print(a, "{d:.3} {d:.3} {d:.3} {d:.3} re\n", .{ m.x(x), m.y(y + h), w * m.k, h * m.k });
        },
        .line => try buf.print(a, "{d:.3} {d:.3} m {d:.3} {d:.3} l\n", .{ m.x(len0(t, "x1") orelse 0), m.y(len0(t, "y1") orelse 0), m.x(len0(t, "x2") orelse 0), m.y(len0(t, "y2") orelse 0) }),
        .circle => {
            const r = len0(t, "r") orelse 0;
            if (r > 0) try roundRect(a, buf, m, (len0(t, "cx") orelse 0) - r, (len0(t, "cy") orelse 0) - r, 2 * r, 2 * r, r);
        },
        .path => try pathOps(a, buf, m, attr(t.text, "d") orelse return true),
    }
    return true;
}

/// One tag: its name, and its text with the name and no brackets.
const Tag = struct { name: []const u8, text: []const u8, closes: bool, empty: bool };

/// The next tag of `src` at or after `i`, with no comment and no
/// declaration, and `i` after it.
fn nextTag(src: []const u8, i: *usize) ?Tag {
    while (std.mem.indexOfScalarPos(u8, src, i.*, '<')) |lt| {
        for ([_][2][]const u8{ .{ "<!--", "-->" }, .{ "<![CDATA[", "]]>" } }) |c| {
            if (!std.mem.startsWith(u8, src[lt..], c[0])) continue;
            i.* = (std.mem.indexOfPos(u8, src, lt, c[1]) orelse return null) + 3;
            break;
        } else {
            // A value in quotes can hold '>'.
            var q: u8 = 0;
            const gt = for (src[lt..], lt..) |c, at| {
                if (q != 0) {
                    if (c == q) q = 0;
                } else if (c == '"' or c == '\'') {
                    q = c;
                } else if (c == '>') break at;
            } else return null;
            i.* = gt + 1;
            var s = src[lt + 1 .. gt];
            if (s.len == 0 or s[0] == '!' or s[0] == '?') continue;
            const closes = s[0] == '/';
            if (closes) s = s[1..];
            const empty = s.len > 0 and s[s.len - 1] == '/';
            if (empty) s = s[0 .. s.len - 1];
            return .{ .name = s[0 .. std.mem.indexOfAny(u8, s, white) orelse s.len], .text = s, .closes = closes, .empty = empty };
        }
    }
    return null;
}

/// What stands between the tag `name` before `i` and its end, and `i` after it.
fn inner(src: []const u8, i: *usize, name: []const u8) []const u8 {
    const start = i.*;
    var at = start;
    while (std.mem.indexOfPos(u8, src, at, "</")) |c| {
        at = c + 2;
        if (!std.mem.startsWith(u8, src[at..], name)) continue;
        const after = at + name.len;
        if (after < src.len and src[after] != '>' and !std.ascii.isWhitespace(src[after])) continue;
        i.* = if (std.mem.indexOfScalarPos(u8, src, after, '>')) |gt| gt + 1 else src.len;
        return src[start..c];
    }
    i.* = src.len;
    return src[start..];
}

/// The end of the block that opens at `open`, with the blocks inside it.
fn blockEnd(s: []const u8, open: usize) usize {
    var depth: usize = 0;
    for (s[open..], open..) |c, i| {
        if (c == '{') depth += 1;
        if (c != '}') continue;
        depth -= 1;
        if (depth == 0) return i + 1;
    }
    return s.len;
}

fn hasWord(s: []const u8, word: []const u8) bool {
    var it = std.mem.tokenizeAny(u8, s, white);
    while (it.next()) |w| if (std.mem.eql(u8, w, word)) return true;
    return false;
}

/// The attributes of a tag, one after the other.
const Attrs = struct {
    s: []const u8,
    i: usize = 0,
    fn next(it: *Attrs) ?struct { name: []const u8, value: []const u8 } {
        const eq = std.mem.indexOfScalarPos(u8, it.s, it.i, '=') orelse return null;
        const before = std.mem.trimEnd(u8, it.s[it.i..eq], white);
        const from = if (std.mem.lastIndexOfAny(u8, before, white)) |w| w + 1 else 0;
        const q = std.mem.indexOfAnyPos(u8, it.s, eq, "\"'") orelse return null;
        const close = std.mem.indexOfScalarPos(u8, it.s, q + 1, it.s[q]) orelse return null;
        it.i = close + 1;
        return .{ .name = before[from..], .value = it.s[q + 1 .. close] };
    }
};

/// The attribute `name` of a tag as a length.
fn len0(t: Tag, name: []const u8) ?f32 {
    return num(attr(t.text, name) orelse return null);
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
/// The path data `d`, with each point mapped by `m`. A path with an error
/// draws up to the error, as in SVG.
fn pathOps(a: std.mem.Allocator, buf: *std.ArrayList(u8), m: Map, d: []const u8) !void {
    pathdata.toPdf(a, buf, d, .{ m.k, 0, 0, -m.k, m.x0 - m.vx * m.k, m.top + m.vy * m.k }, null) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.BadPath, error.Range => {},
    };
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
    const n = std.fmt.parseFloat(f32, t) catch return null;
    return if (std.math.isFinite(n)) n else null;
}

fn box(tag: []const u8) ?[4]f32 {
    var n: Num = .{ .s = attr(tag, "viewBox") orelse return null };
    var v: [4]f32 = undefined;
    for (&v) |*x| x.* = n.next() orelse return null;
    if (v[2] <= 0 or v[3] <= 0) return null;
    return v;
}

/// A color of the form #rgb or #rrggbb, or one of a few names. Null for a
/// color that the reader does not know.
fn color(s: []const u8) ?pdf.Rgb {
    if (std.mem.eql(u8, s, "white")) return .{ 1, 1, 1 };
    if (std.mem.eql(u8, s, "black") or std.mem.eql(u8, s, "currentColor")) return .{ 0, 0, 0 };
    if (s.len == 7 and s[0] == '#') {
        var v: [3]f32 = undefined;
        for (&v, 0..) |*x, k| x.* = @as(f32, @floatFromInt(std.fmt.parseInt(u8, s[1 + 2 * k .. 3 + 2 * k], 16) catch return null)) / 255;
        return v;
    }
    if (s.len == 4 and s[0] == '#') {
        var v: [3]f32 = undefined;
        for (&v, 0..) |*x, k| x.* = @as(f32, @floatFromInt(std.fmt.parseInt(u8, s[1 + k .. 2 + k], 16) catch return null)) / 15;
        return v;
    }
    return null;
}

/// The color #rrggbbaa as it looks on white paper.
fn seeThrough(s: []const u8) ?pdf.Rgb {
    if (s.len != 9) return null;
    var c = color(s[0..7]) orelse return null;
    const alpha = @as(f32, @floatFromInt(std.fmt.parseInt(u8, s[7..9], 16) catch return null)) / 255;
    for (&c) |*v| v.* = 1 - (1 - v.*) * alpha;
    return c;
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
    try std.testing.expect(color("url(#sky)") == null);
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
