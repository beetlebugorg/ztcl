//! The annotations of a page (ISO 32000-2, 12.5): read them, add them,
//! change them, and remove them, with an appearance stream for each
//! type that this file draws.
//!
//! An annotation is a dictionary in the array `/Annots` of its page. A
//! change goes through the keys of the dictionary: `Spec` gives the keys
//! to set, and the model of the annotation (`Model`) is read back from
//! the dictionary, so an appearance comes from the same values whether
//! the annotation is new or changed. Each appearance is a form whose
//! `/BBox` is the `/Rect` of the annotation with the identity matrix, so
//! its content is in the space of the page (12.5.5).
//!
//! The appearances: a note of `Text` is a filled square with lines of
//! text; `FreeText` is its text in Helvetica of WinAnsiEncoding, broken
//! into lines at the spaces to fit the width of the box, over its
//! background color; `Square` and `Circle` are a rectangle and an
//! ellipse inside the box by half the width of the border; `Line`,
//! `Polygon`, `PolyLine`, and `Ink` are their points; `Highlight` fills
//! each quadrilateral of `/QuadPoints` with the blend mode Multiply;
//! `Underline`, `StrikeOut`, and `Squiggly` draw a line under each
//! quadrilateral, through its middle, or as a wave under it. A `Link`
//! has no appearance: a viewer draws its border from `/Border`.
//!
//! The points of a quadrilateral are in the order of most files: the
//! upper left, the upper right, the lower left, and the lower right.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const obj = @import("obj.zig");
const doc_mod = @import("doc.zig");
const edit = @import("edit.zig");
const text = @import("text.zig");
const fonts = @import("fonts.zig");
const fontdata = @import("fontdata.zig");

const Document = doc_mod.Document;
const Object = obj.Object;
const Dict = obj.Dict;
const Ref = obj.Ref;

pub const Error = edit.Error || error{ NoAnnot, NoRect };

pub const Type = enum { text, freetext, line, square, circle, polygon, polyline, highlight, underline, squiggly, strikeout, ink, link };

/// The `/Subtype` of each type.
pub const subtypes = [_][]const u8{ "Text", "FreeText", "Line", "Square", "Circle", "Polygon", "PolyLine", "Highlight", "Underline", "Squiggly", "StrikeOut", "Ink", "Link" };

pub fn typeOf(subtype: []const u8) ?Type {
    for (subtypes, 0..) |s, i| if (std.mem.eql(u8, s, subtype)) return @fromBackingInt(@intCast(i));
    return null;
}

/// The keys to set. Null keeps a key; an empty color removes it.
pub const Spec = struct {
    rect: ?[4]f64 = null,
    /// UTF-8.
    contents: ?[]const u8 = null,
    author: ?[]const u8 = null,
    /// 0 numbers (none) or 3 (RGB from 0 to 1).
    color: ?[]const f64 = null,
    interior: ?[]const f64 = null,
    width: ?f64 = null,
    opacity: ?f64 = null,
    quads: ?[]const f64 = null,
    line: ?[4]f64 = null,
    vertices: ?[]const f64 = null,
    ink: ?[]const []const f64 = null,
    uri: ?[]const u8 = null,
    /// The page of the destination of a link, from 0.
    page: ?usize = null,
    icon: ?[]const u8 = null,
    open: ?bool = null,
    /// The size of the text of a FreeText.
    size: ?f64 = null,
};

/// The values of an annotation that its appearance needs.
pub const Model = struct {
    type: ?Type = null,
    rect: [4]f64 = .{ 0, 0, 0, 0 },
    color: ?[3]f64 = null,
    interior: ?[3]f64 = null,
    width: f64 = 1,
    opacity: f64 = 1,
    quads: []const f64 = &.{},
    line: ?[4]f64 = null,
    vertices: []const f64 = &.{},
    ink: []const []const f64 = &.{},
    contents: []const u8 = "",
    size: f64 = 12,
};

/// An annotation as `list` gives it.
pub const Info = struct {
    ref: ?Ref,
    subtype: []const u8,
    model: Model,
    author: []const u8,
    flags: i64,
    uri: []const u8,
    /// The page of the destination of a link, from 0.
    dest: ?usize,
    icon: []const u8,
    open: bool,
};

fn num(d: *Document, o: ?Object) ?f64 {
    const v = (d.resolve(o orelse return null)).number() orelse return null;
    return if (std.math.isFinite(v)) v else null;
}

fn nums(d: *Document, a: std.mem.Allocator, o: ?Object) error{OutOfMemory}![]const f64 {
    const x = d.resolve(o orelse return &.{});
    if (x != .array) return &.{};
    var out: std.ArrayList(f64) = .empty;
    for (x.array) |v| try out.append(a, num(d, v) orelse 0);
    return out.items;
}

fn rgbOf(d: *Document, a: std.mem.Allocator, o: ?Object) error{OutOfMemory}!?[3]f64 {
    const v = try nums(d, a, o);
    return switch (v.len) {
        1 => .{ v[0], v[0], v[0] },
        3 => .{ v[0], v[1], v[2] },
        4 => .{ (1 - v[0]) * (1 - v[3]), (1 - v[1]) * (1 - v[3]), (1 - v[2]) * (1 - v[3]) },
        else => null,
    };
}

fn textOf(d: *Document, a: std.mem.Allocator, o: ?Object) error{OutOfMemory}![]const u8 {
    const x = d.resolve(o orelse return "");
    if (x != .string) return "";
    return text.decode(a, x.string);
}

/// The model of an annotation dictionary.
pub fn model(d: *Document, a: std.mem.Allocator, ad: Dict) error{OutOfMemory}!Model {
    var m: Model = .{};
    const st = d.resolve(ad.get("Subtype") orelse Object.null);
    if (st == .name) m.type = typeOf(st.name);
    const r = try nums(d, a, ad.get("Rect"));
    if (r.len == 4) m.rect = .{ @min(r[0], r[2]), @min(r[1], r[3]), @max(r[0], r[2]), @max(r[1], r[3]) };
    m.color = try rgbOf(d, a, ad.get("C"));
    m.interior = try rgbOf(d, a, ad.get("IC"));
    const bs = d.resolve(ad.get("BS") orelse Object.null);
    if (bs == .dict) {
        if (num(d, bs.dict.get("W"))) |w| m.width = @max(w, 0);
    } else {
        const b = try nums(d, a, ad.get("Border"));
        if (b.len >= 3) m.width = @max(b[2], 0);
    }
    if (num(d, ad.get("CA"))) |x| m.opacity = std.math.clamp(x, 0, 1);
    m.quads = try nums(d, a, ad.get("QuadPoints"));
    const l = try nums(d, a, ad.get("L"));
    if (l.len == 4) m.line = .{ l[0], l[1], l[2], l[3] };
    m.vertices = try nums(d, a, ad.get("Vertices"));
    const ink = d.resolve(ad.get("InkList") orelse Object.null);
    if (ink == .array) {
        var out: std.ArrayList([]const f64) = .empty;
        for (ink.array) |p| try out.append(a, try nums(d, a, p));
        m.ink = out.items;
    }
    m.contents = try textOf(d, a, ad.get("Contents"));
    const da = d.resolve(ad.get("DA") orelse Object.null);
    if (da == .string) if (daSize(da.string)) |s| {
        m.size = s;
    };
    return m;
}

/// The size of `/name size Tf` in a default appearance string.
fn daSize(da: []const u8) ?f64 {
    var it = std.mem.tokenizeAny(u8, da, " \t\r\n");
    var prev: []const u8 = "";
    while (it.next()) |w| {
        if (std.mem.eql(u8, w, "Tf")) {
            const s = std.fmt.parseFloat(f64, prev) catch return null;
            return if (s > 0 and s < 1000) s else null;
        }
        prev = w;
    }
    return null;
}

/// The annotations of page `index` (from 0), in the order of `/Annots`.
pub fn list(d: *Document, a: std.mem.Allocator, index: usize) Error![]Info {
    const pages = d.pageList() catch return error.Damaged;
    if (index >= pages.len) return error.NoPage;
    const arr = d.resolve(pages[index].dict.get("Annots") orelse return &.{});
    if (arr != .array) return &.{};
    var out: std.ArrayList(Info) = .empty;
    for (arr.array) |ao| {
        const ad = d.resolve(ao).dictOf() orelse continue;
        const st = d.resolve(ad.get("Subtype") orelse Object.null);
        var info: Info = .{
            .ref = if (ao == .ref) ao.ref else null,
            .subtype = if (st == .name) st.name else "",
            .model = try model(d, a, ad),
            .author = try textOf(d, a, ad.get("T")),
            .flags = if (num(d, ad.get("F"))) |f| @intFromFloat(std.math.clamp(f, 0, 1 << 31)) else 0,
            .uri = "",
            .dest = null,
            .icon = "",
            .open = false,
        };
        const act = d.resolve(ad.get("A") orelse Object.null);
        if (act == .dict) {
            const u = d.resolve(act.dict.get("URI") orelse Object.null);
            if (u == .string) info.uri = u.string;
            if (act.dict.get("D")) |dst| info.dest = destPage(d, pages, dst);
        }
        if (ad.get("Dest")) |dst| info.dest = destPage(d, pages, dst);
        const nm = d.resolve(ad.get("Name") orelse Object.null);
        if (nm == .name) info.icon = nm.name;
        const op = d.resolve(ad.get("Open") orelse Object.null);
        info.open = op == .boolean and op.boolean;
        try out.append(a, info);
    }
    return out.items;
}

fn destPage(d: *Document, pages: []const doc_mod.Page, dst: Object) ?usize {
    const x = d.resolve(dst);
    if (x != .array or x.array.len == 0) return null;
    const p = x.array[0];
    if (p == .ref) {
        for (pages, 0..) |pg, i| if (pg.ref) |r| if (r.num == p.ref.num) return i;
    }
    if (p == .int and p.int >= 0 and p.int < pages.len) return @intCast(p.int);
    return null;
}

/// The array of references of the annotations of a page, and the
/// reference of the page.
fn annots(d: *Document, index: usize) Error!struct { page: Ref, items: []const Object } {
    const t = try edit.flatPages(d);
    if (index >= t.pages.len) return error.NoPage;
    const r = t.pages[index];
    const pd = (d.load(r) orelse return error.Damaged).dictOf() orelse return error.Damaged;
    const arr = d.resolve(pd.get("Annots") orelse Object.null);
    return .{ .page = r, .items = if (arr == .array) arr.array else &.{} };
}

fn arrayOf(a: std.mem.Allocator, v: []const f64) error{OutOfMemory}!Object {
    const out = try a.alloc(Object, v.len);
    for (v, out) |x, *o| o.* = .{ .real = x };
    return .{ .array = out };
}

fn put(a: std.mem.Allocator, dd: *Dict, key: []const u8, v: ?Object) error{OutOfMemory}!void {
    dd.* = try doc_mod.dictWith(a, dd.*, key, v);
}

/// The keys of `s` on `dd`.
fn apply(d: *Document, dd: *Dict, ty: ?Type, s: Spec, pages: []const Ref) Error!void {
    const a = d.arena();
    if (s.rect) |r| try put(a, dd, "Rect", try arrayOf(a, &.{ @min(r[0], r[2]), @min(r[1], r[3]), @max(r[0], r[2]), @max(r[1], r[3]) }));
    if (s.contents) |c| try put(a, dd, "Contents", .{ .string = try edit.textString(a, c) });
    if (s.author) |c| try put(a, dd, "T", if (c.len == 0) null else .{ .string = try edit.textString(a, c) });
    if (s.color) |c| try put(a, dd, "C", if (c.len == 0) null else try arrayOf(a, c));
    if (s.interior) |c| try put(a, dd, "IC", if (c.len == 0) null else try arrayOf(a, c));
    if (s.width) |w| {
        if (ty == .link) {
            try put(a, dd, "Border", try arrayOf(a, &.{ 0, 0, w }));
        } else {
            try put(a, dd, "BS", .{ .dict = .{ .keys = try a.dupe([]const u8, &.{"W"}), .vals = try a.dupe(Object, &.{.{ .real = w }}) } });
            try put(a, dd, "Border", null);
        }
    }
    if (s.opacity) |o| try put(a, dd, "CA", if (o >= 1) null else .{ .real = o });
    if (s.quads) |q| try put(a, dd, "QuadPoints", try arrayOf(a, q));
    if (s.line) |l| try put(a, dd, "L", try arrayOf(a, &l));
    if (s.vertices) |v| try put(a, dd, "Vertices", try arrayOf(a, v));
    if (s.ink) |ink| {
        const out = try a.alloc(Object, ink.len);
        for (ink, out) |p, *o| o.* = try arrayOf(a, p);
        try put(a, dd, "InkList", .{ .array = out });
    }
    if (s.uri) |u| {
        const act: Dict = .{ .keys = try a.dupe([]const u8, &.{ "S", "URI" }), .vals = try a.dupe(Object, &.{ .{ .name = "URI" }, .{ .string = try a.dupe(u8, u) } }) };
        try put(a, dd, "A", .{ .dict = act });
        try put(a, dd, "Dest", null);
    }
    if (s.page) |p| {
        if (p >= pages.len) return error.NoPage;
        try put(a, dd, "Dest", .{ .array = try a.dupe(Object, &.{ .{ .ref = pages[p] }, .{ .name = "Fit" } }) });
        try put(a, dd, "A", null);
    }
    if (s.icon) |n| try put(a, dd, "Name", .{ .name = try a.dupe(u8, n) });
    if (s.open) |o| try put(a, dd, "Open", .{ .boolean = o });
    if (s.size) |z| try put(a, dd, "DA", .{ .string = try std.fmt.allocPrint(a, "/Helv {d} Tf 0 g", .{z}) });
}

/// The rectangle around the points of the model, wider by the border,
/// for an annotation with no `/Rect`.
fn pointsBox(m: Model) ?[4]f64 {
    var b: [4]f64 = .{ std.math.inf(f64), std.math.inf(f64), -std.math.inf(f64), -std.math.inf(f64) };
    var any = false;
    const lists = [_][]const f64{ m.quads, m.vertices, if (m.line) |*l| l else &.{} };
    for (lists) |v| addPoints(&b, &any, v);
    for (m.ink) |v| addPoints(&b, &any, v);
    if (!any) return null;
    const w = m.width / 2 + 1;
    return .{ b[0] - w, b[1] - w, b[2] + w, b[3] + w };
}

fn addPoints(b: *[4]f64, any: *bool, v: []const f64) void {
    var i: usize = 0;
    while (i + 1 < v.len) : (i += 2) {
        b[0] = @min(b[0], v[i]);
        b[1] = @min(b[1], v[i + 1]);
        b[2] = @max(b[2], v[i]);
        b[3] = @max(b[3], v[i + 1]);
        any.* = true;
    }
}

/// Adds an annotation of type `ty` to page `index` (from 0), and gives
/// its number on the page, from 1.
pub fn add(d: *Document, index: usize, ty: Type, s: Spec) Error!usize {
    const a = d.arena();
    const t = try edit.flatPages(d);
    const cur = try annots(d, index);
    var dd: Dict = .{};
    try put(a, &dd, "Type", .{ .name = "Annot" });
    try put(a, &dd, "Subtype", .{ .name = subtypes[@backingInt(ty)] });
    // Print.
    try put(a, &dd, "F", .{ .int = 4 });
    try put(a, &dd, "P", .{ .ref = cur.page });
    if (ty == .link) try put(a, &dd, "Border", try arrayOf(a, &.{ 0, 0, 0 }));
    if (ty == .highlight) try put(a, &dd, "C", try arrayOf(a, &.{ 1, 1, 0 }));
    if (ty == .text) try put(a, &dd, "C", try arrayOf(a, &.{ 1, 0.9, 0.3 }));
    if (ty == .freetext) try put(a, &dd, "DA", .{ .string = "/Helv 12 Tf 0 g" });
    try apply(d, &dd, ty, s, t.pages);
    try finish(d, &dd);
    const r = try d.newObject(.{ .dict = dd });
    const items = try a.alloc(Object, cur.items.len + 1);
    @memcpy(items[0..cur.items.len], cur.items);
    items[cur.items.len] = .{ .ref = r };
    try edit.setPageKey(d, index, "Annots", .{ .array = items });
    return items.len;
}

/// Changes the annotation `n` (from 0) of page `index`.
pub fn set(d: *Document, index: usize, n: usize, s: Spec) Error!void {
    const a = d.arena();
    const t = try edit.flatPages(d);
    const cur = try annots(d, index);
    if (n >= cur.items.len) return error.NoAnnot;
    const ao = cur.items[n];
    var dd = d.resolve(ao).dictOf() orelse return error.NoAnnot;
    const st = d.resolve(dd.get("Subtype") orelse Object.null);
    try apply(d, &dd, if (st == .name) typeOf(st.name) else null, s, t.pages);
    try finish(d, &dd);
    if (ao == .ref) return d.setObject(ao.ref.num, .{ .dict = dd });
    const items = try a.dupe(Object, cur.items);
    items[n] = .{ .dict = dd };
    try edit.setPageKey(d, index, "Annots", .{ .array = items });
}

/// Removes the annotation `n` (from 0) of page `index`, and its popup.
pub fn delete(d: *Document, index: usize, n: usize) Error!void {
    const a = d.arena();
    const cur = try annots(d, index);
    if (n >= cur.items.len) return error.NoAnnot;
    const ad = d.resolve(cur.items[n]).dictOf();
    const popup: ?Object = if (ad) |x| x.get("Popup") else null;
    var items: std.ArrayList(Object) = .empty;
    for (cur.items, 0..) |o, i| {
        if (i == n) continue;
        if (popup) |p| if (p == .ref and o == .ref and o.ref.num == p.ref.num) continue;
        try items.append(a, o);
    }
    try edit.setPageKey(d, index, "Annots", .{ .array = items.items });
}

/// The `/Rect` from the points when it has none, and the appearance of a
/// type that this file draws.
fn finish(d: *Document, dd: *Dict) Error!void {
    const a = d.arena();
    var m = try model(d, a, dd.*);
    if (dd.get("Rect") == null) {
        const b = pointsBox(m) orelse return error.NoRect;
        try put(a, dd, "Rect", try arrayOf(a, &b));
        m.rect = b;
    }
    const ty = m.type orelse return;
    if (ty == .link) return;
    const ap = try appearance(a, ty, m);
    const r = try d.newObject(.{ .stream = ap });
    const apd: Dict = .{ .keys = try a.dupe([]const u8, &.{"N"}), .vals = try a.dupe(Object, &.{.{ .ref = r }}) };
    try put(a, dd, "AP", .{ .dict = apd });
}

const kappa = 0.5522847498;

const Out = struct {
    a: std.mem.Allocator,
    b: std.ArrayList(u8) = .empty,

    fn print(o: *Out, comptime f: []const u8, args: anytype) error{OutOfMemory}!void {
        try o.b.print(o.a, f, args);
    }

    fn n(o: *Out, x: f64) error{OutOfMemory}!void {
        const v = if (std.math.isFinite(x)) std.math.round(x * 1000) / 1000 else 0;
        try o.b.print(o.a, "{d} ", .{v});
    }

    fn pts(o: *Out, v: []const f64, close: bool) error{OutOfMemory}!void {
        var i: usize = 0;
        while (i + 1 < v.len) : (i += 2) {
            try o.n(v[i]);
            try o.n(v[i + 1]);
            try o.b.appendSlice(o.a, if (i == 0) "m " else "l ");
        }
        if (close and v.len >= 4) try o.b.appendSlice(o.a, "h ");
    }

    fn rgb(o: *Out, c: [3]f64, op: []const u8) error{OutOfMemory}!void {
        for (c) |x| try o.n(std.math.clamp(x, 0, 1));
        try o.print("{s}\n", .{op});
    }
};

/// The appearance stream of a model: a form with its box, its graphics
/// state of opacity, and the font of a FreeText.
pub fn appearance(a: std.mem.Allocator, ty: Type, m: Model) error{OutOfMemory}!obj.Stream {
    var o: Out = .{ .a = a };
    const r = m.rect;
    const w = m.width;
    const blend = ty == .highlight;
    const gstate = m.opacity < 1 or blend;
    if (gstate) try o.print("/GS0 gs\n", .{});
    const stroke = if (m.color) |c| c else [3]f64{ 0, 0, 0 };
    switch (ty) {
        .square, .circle => {
            const fill = m.interior != null;
            const line = m.color != null and w > 0;
            if (fill) try o.rgb(m.interior.?, "rg");
            if (line) {
                try o.rgb(stroke, "RG");
                try o.print("{d} w\n", .{w});
            }
            const x0 = r[0] + w / 2;
            const y0 = r[1] + w / 2;
            const x1 = r[2] - w / 2;
            const y1 = r[3] - w / 2;
            if (ty == .square) {
                for ([_]f64{ x0, y0, x1 - x0, y1 - y0 }) |x| try o.n(x);
                try o.print("re\n", .{});
            } else {
                const cx = (x0 + x1) / 2;
                const cy = (y0 + y1) / 2;
                const rx = (x1 - x0) / 2;
                const ry = (y1 - y0) / 2;
                const kx = rx * kappa;
                const ky = ry * kappa;
                try o.pts(&.{ cx + rx, cy }, false);
                for ([_][6]f64{
                    .{ cx + rx, cy + ky, cx + kx, cy + ry, cx, cy + ry },
                    .{ cx - kx, cy + ry, cx - rx, cy + ky, cx - rx, cy },
                    .{ cx - rx, cy - ky, cx - kx, cy - ry, cx, cy - ry },
                    .{ cx + kx, cy - ry, cx + rx, cy - ky, cx + rx, cy },
                }) |seg| {
                    for (seg) |x| try o.n(x);
                    try o.print("c\n", .{});
                }
            }
            try o.print("{s}\n", .{if (fill and line) "b" else if (fill) "f" else if (line) "s" else "n"});
        },
        .line, .polyline, .polygon, .ink => {
            if (w > 0) {
                try o.rgb(stroke, "RG");
                try o.print("{d} w 1 J 1 j\n", .{w});
                const closed = ty == .polygon;
                const fill = closed and m.interior != null;
                if (fill) try o.rgb(m.interior.?, "rg");
                switch (ty) {
                    .line => if (m.line) |l| try o.pts(&l, false),
                    .ink => for (m.ink) |p| try o.pts(p, false),
                    else => try o.pts(m.vertices, closed),
                }
                try o.print("{s}\n", .{if (fill) "B" else "S"});
            }
        },
        .highlight, .underline, .strikeout, .squiggly => {
            const c = if (m.color) |x| x else [3]f64{ 1, 1, 0 };
            try o.rgb(c, if (ty == .highlight) "rg" else "RG");
            var q: []const f64 = m.quads;
            const whole = [8]f64{ r[0], r[3], r[2], r[3], r[0], r[1], r[2], r[1] };
            if (q.len < 8) q = &whole;
            var i: usize = 0;
            while (i + 8 <= q.len) : (i += 8) {
                const ul = [2]f64{ q[i], q[i + 1] };
                const ur = [2]f64{ q[i + 2], q[i + 3] };
                const ll = [2]f64{ q[i + 4], q[i + 5] };
                const lr = [2]f64{ q[i + 6], q[i + 7] };
                const h = @sqrt((ul[0] - ll[0]) * (ul[0] - ll[0]) + (ul[1] - ll[1]) * (ul[1] - ll[1]));
                // The unit vector up the quadrilateral, from its left side.
                const ux = if (h > 0) (ul[0] - ll[0]) / h else 0;
                const uy = if (h > 0) (ul[1] - ll[1]) / h else 1;
                const lw = @max(0.5, h / 14);
                switch (ty) {
                    .highlight => {
                        try o.pts(&.{ ul[0], ul[1], ur[0], ur[1], lr[0], lr[1], ll[0], ll[1] }, true);
                        try o.print("f\n", .{});
                    },
                    .underline, .strikeout => {
                        const up = if (ty == .underline) lw else h / 2;
                        try o.print("{d} w\n", .{lw});
                        try o.pts(&.{ ll[0] + ux * up, ll[1] + uy * up, lr[0] + ux * up, lr[1] + uy * up }, false);
                        try o.print("S\n", .{});
                    },
                    else => {
                        // A wave of a period of h/2 and a height of h/8.
                        try o.print("{d} w 1 J 1 j\n", .{lw});
                        const len = @sqrt((lr[0] - ll[0]) * (lr[0] - ll[0]) + (lr[1] - ll[1]) * (lr[1] - ll[1]));
                        const step = @max(h / 4, 1);
                        // A length that is not finite, from points of NaN or of an
                        // infinity, draws no wave.
                        const n_f = @ceil(len / step);
                        const count: usize = if (std.math.isFinite(n_f)) @intFromFloat(std.math.clamp(n_f, 0, 4096)) else 0;
                        var v: std.ArrayList(f64) = .empty;
                        for (0..count + 1) |k| {
                            const t = if (count == 0) 0 else @as(f64, @floatFromInt(k)) / @as(f64, @floatFromInt(count));
                            const lift = if (k % 2 == 0) lw else lw + h / 8;
                            try v.appendSlice(a, &.{ ll[0] + (lr[0] - ll[0]) * t + ux * lift, ll[1] + (lr[1] - ll[1]) * t + uy * lift });
                        }
                        try o.pts(v.items, false);
                        try o.print("S\n", .{});
                    },
                }
            }
        },
        .text => {
            // A note: a filled square with a border and three lines.
            const c = if (m.color) |x| x else [3]f64{ 1, 0.9, 0.3 };
            try o.rgb(c, "rg");
            try o.print("0 G 1 w\n", .{});
            for ([_]f64{ r[0] + 0.5, r[1] + 0.5, r[2] - r[0] - 1, r[3] - r[1] - 1 }) |x| try o.n(x);
            try o.print("re B\n", .{});
            const hh = r[3] - r[1];
            for (1..4) |k| {
                const y = r[3] - hh * @as(f64, @floatFromInt(k)) / 4;
                try o.pts(&.{ r[0] + (r[2] - r[0]) * 0.2, y, r[2] - (r[2] - r[0]) * 0.2, y }, false);
                try o.print("S\n", .{});
            }
        },
        .freetext => {
            if (m.color) |c| {
                try o.rgb(c, "rg");
                for ([_]f64{ r[0], r[1], r[2] - r[0], r[3] - r[1] }) |x| try o.n(x);
                try o.print("re f\n", .{});
            }
            if (w > 0) {
                try o.print("0 G {d} w\n", .{w});
                for ([_]f64{ r[0] + w / 2, r[1] + w / 2, r[2] - r[0] - w, r[3] - r[1] - w }) |x| try o.n(x);
                try o.print("re S\n", .{});
            }
            try freeText(&o, m);
        },
        .link => {},
    }
    return stream(a, m, gstate, blend, ty == .freetext, o.b.items);
}

fn stream(a: std.mem.Allocator, m: Model, gstate: bool, blend: bool, font: bool, data: []const u8) error{OutOfMemory}!obj.Stream {
    var res: Dict = .{};
    if (gstate) {
        var g: Dict = .{};
        try put(a, &g, "Type", .{ .name = "ExtGState" });
        try put(a, &g, "CA", .{ .real = m.opacity });
        try put(a, &g, "ca", .{ .real = m.opacity });
        if (blend) try put(a, &g, "BM", .{ .name = "Multiply" });
        var gs: Dict = .{};
        try put(a, &gs, "GS0", .{ .dict = g });
        try put(a, &res, "ExtGState", .{ .dict = gs });
    }
    if (font) {
        var f: Dict = .{};
        try put(a, &f, "Type", .{ .name = "Font" });
        try put(a, &f, "Subtype", .{ .name = "Type1" });
        try put(a, &f, "BaseFont", .{ .name = "Helvetica" });
        try put(a, &f, "Encoding", .{ .name = "WinAnsiEncoding" });
        var fd: Dict = .{};
        try put(a, &fd, "Helv", .{ .dict = f });
        try put(a, &res, "Font", .{ .dict = fd });
    }
    var sd: Dict = .{};
    try put(a, &sd, "Type", .{ .name = "XObject" });
    try put(a, &sd, "Subtype", .{ .name = "Form" });
    try put(a, &sd, "BBox", try arrayOf(a, &m.rect));
    try put(a, &sd, "Resources", .{ .dict = res });
    return .{ .dict = sd, .raw = data };
}

/// The WinAnsiEncoding byte of a code point, or `?`.
fn winAnsi(cp: u21) u8 {
    if ((cp >= 0x20 and cp < 0x7F) or (cp >= 0xA0 and cp <= 0xFF)) return @intCast(cp);
    for (fonts.win_ansi_high, 0..) |c, i| if (c == cp and c != 0) return @intCast(0x80 + i);
    return '?';
}

/// The width of a code point in Helvetica, in units of 1000.
fn helvWidth(cp: u21) f64 {
    const ws = fontdata.fonts[0].widths;
    var lo: usize = 0;
    var hi: usize = ws.len;
    while (lo < hi) {
        const mid = (lo + hi) / 2;
        const c = ws[mid] >> 11;
        if (c == cp) return @floatFromInt(ws[mid] & 0x7FF);
        if (c < cp) lo = mid + 1 else hi = mid;
    }
    return 556;
}

/// The text of a FreeText: lines broken at the newlines and at the
/// spaces to fit the box, from its top, cut at its bottom.
fn freeText(o: *Out, m: Model) error{OutOfMemory}!void {
    const a = o.a;
    const pad = 2 + m.width;
    const room = m.rect[2] - m.rect[0] - 2 * pad;
    const lead = m.size * 1.15;
    var lines: std.ArrayList([]const u21) = .empty;
    var paras = std.mem.splitScalar(u8, m.contents, '\n');
    while (paras.next()) |para| {
        var cps: std.ArrayList(u21) = .empty;
        var view = std.unicode.Utf8View.init(para) catch std.unicode.Utf8View.initUnchecked("?");
        var it = view.iterator();
        while (it.nextCodepoint()) |cp| try cps.append(a, cp);
        // Greedy breaks at spaces; a word wider than the box breaks
        // where it must.
        var start: usize = 0;
        while (start < cps.items.len or (start == 0 and cps.items.len == 0)) {
            var width: f64 = 0;
            var end = start;
            var last_space: ?usize = null;
            while (end < cps.items.len) : (end += 1) {
                const cw = helvWidth(cps.items[end]) * m.size / 1000;
                if (width + cw > room and end > start) break;
                if (cps.items[end] == ' ') last_space = end;
                width += cw;
            }
            if (end < cps.items.len) if (last_space) |sp| if (sp > start) {
                end = sp;
            };
            try lines.append(a, cps.items[start..end]);
            if (cps.items.len == 0) break;
            start = end;
            while (start < cps.items.len and cps.items[start] == ' ') start += 1;
        }
    }
    try o.print("BT /Helv {d} Tf 0 g\n", .{m.size});
    var y = m.rect[3] - pad - m.size * 0.8;
    var first = true;
    for (lines.items) |ln| {
        if (y < m.rect[1] + pad - m.size * 0.2) break;
        if (first) {
            try o.n(m.rect[0] + pad);
            try o.n(y);
            try o.print("Td\n", .{});
            first = false;
        } else try o.print("0 {d} Td\n", .{-std.math.round(lead * 1000) / 1000});
        try o.b.append(a, '(');
        for (ln) |cp| {
            const b = winAnsi(cp);
            if (b == '(' or b == ')' or b == '\\') try o.b.append(a, '\\');
            try o.b.append(a, b);
        }
        try o.print(") Tj\n", .{});
        y -= lead;
    }
    try o.print("ET\n", .{});
}

const testing = std.testing;

test "add, change, list, and delete annotations, with their appearances" {
    const src = try testPdf(testing.allocator);
    defer testing.allocator.free(src);
    const d = try Document.open(testing.allocator, src, .{});
    defer d.deinit();
    const a = d.arena();
    try testing.expectEqual(@as(usize, 1), try add(d, 0, .square, .{ .rect = .{ 10, 10, 110, 60 }, .color = &.{ 1, 0, 0 }, .interior = &.{ 0, 0, 1 }, .width = 2, .contents = "Box" }));
    try testing.expectEqual(@as(usize, 2), try add(d, 0, .highlight, .{ .quads = &.{ 10, 100, 90, 100, 10, 88, 90, 88 }, .opacity = 0.5 }));
    try testing.expectEqual(@as(usize, 3), try add(d, 0, .freetext, .{ .rect = .{ 0, 0, 60, 40 }, .contents = "one two three four (x)", .size = 10 }));
    try testing.expectEqual(@as(usize, 4), try add(d, 0, .link, .{ .rect = .{ 0, 0, 5, 5 }, .uri = "https://example.org" }));
    var l = try list(d, a, 0);
    try testing.expectEqual(@as(usize, 4), l.len);
    try testing.expectEqualStrings("Square", l[0].subtype);
    try testing.expectEqualStrings("Box", l[0].model.contents);
    try testing.expectEqual(@as(f64, 2), l[0].model.width);
    try testing.expectEqual([3]f64{ 0, 0, 1 }, l[0].model.interior.?);
    // The box of the highlight comes from its points, wider by half the
    // width of the border and 1.
    try testing.expectEqual([4]f64{ 8.5, 86.5, 91.5, 101.5 }, l[1].model.rect);
    try testing.expectEqual(@as(f64, 0.5), l[1].model.opacity);
    try testing.expectEqualStrings("https://example.org", l[3].uri);
    // The appearance of the square: filled and stroked inside its box.
    const ad = d.resolve(.{ .ref = l[0].ref.? }).dictOf().?;
    const n = d.resolve(d.resolve(ad.get("AP").?).dict.get("N").?);
    try testing.expect(std.mem.indexOf(u8, n.stream.raw, "11 11 98 48 re") != null);
    try testing.expect(std.mem.indexOf(u8, n.stream.raw, "\nb\n") != null);
    // The text breaks into lines in the box, and its parentheses are
    // escaped.
    const fd = d.resolve(.{ .ref = l[2].ref.? }).dictOf().?;
    const fs = d.resolve(d.resolve(fd.get("AP").?).dict.get("N").?).stream.raw;
    try testing.expect(std.mem.count(u8, fs, "Tj") >= 2);
    try testing.expect(std.mem.indexOf(u8, fs, "\\(x\\)") != null);
    // A change keeps the other keys and draws again.
    try set(d, 0, 0, .{ .interior = &.{}, .rect = .{ 0, 0, 50, 50 } });
    l = try list(d, a, 0);
    try testing.expect(l[0].model.interior == null);
    try testing.expectEqualStrings("Box", l[0].model.contents);
    const n2 = d.resolve(d.resolve(d.resolve(.{ .ref = l[0].ref.? }).dictOf().?.get("AP").?).dict.get("N").?);
    try testing.expect(std.mem.indexOf(u8, n2.stream.raw, "\ns\n") != null);
    try delete(d, 0, 1);
    l = try list(d, a, 0);
    try testing.expectEqual(@as(usize, 3), l.len);
    try testing.expectEqualStrings("FreeText", l[1].subtype);
    try testing.expectError(error.NoAnnot, delete(d, 0, 9));
    try testing.expectError(error.NoRect, add(d, 0, .ink, .{}));
}

fn testPdf(a: std.mem.Allocator) ![]u8 {
    var b: std.ArrayList(u8) = .empty;
    try b.appendSlice(a, "%PDF-1.7\n");
    var offs: [3]usize = undefined;
    offs[0] = b.items.len;
    try b.appendSlice(a, "1 0 obj << /Type /Catalog /Pages 2 0 R >> endobj\n");
    offs[1] = b.items.len;
    try b.appendSlice(a, "2 0 obj << /Type /Pages /Kids [3 0 R] /Count 1 >> endobj\n");
    offs[2] = b.items.len;
    try b.appendSlice(a, "3 0 obj << /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] >> endobj\n");
    const x = b.items.len;
    try b.appendSlice(a, "xref\n0 4\n0000000000 65535 f \n");
    for (offs) |o| try b.print(a, "{d:0>10} 00000 n \n", .{o});
    try b.print(a, "trailer << /Size 4 /Root 1 0 R >>\nstartxref\n{d}\n%%EOF\n", .{x});
    return b.toOwnedSlice(a);
}
