//! The display list of a page (ISO 32000-2, 8): the interpreter of the
//! operators of the content that draw, with the graphics state, form
//! XObjects, and the appearances of the annotations. It gives each
//! fill, stroke, image, and glyph in order, with no pixels: a viewer
//! paints the list.
//!
//! The points of each path are in the default user space of the page,
//! as `pageinfo` gives its boxes: the matrix of the content (`cm`) is
//! applied when a point goes in the path, as PDF asks. A stroke keeps
//! its width in that space: the width times the square root of the
//! determinant of the matrix, which is exact for a matrix that scales
//! both axes the same, and turns.
//!
//! The clips make a tree: each one has the clip around it as its
//! parent, and an item names the innermost clip that holds it. `Q` goes
//! back to the clip of its `q`.
//!
//! A color becomes RGB from DeviceGray, DeviceRGB, DeviceCMYK (with the
//! simple formula of 10.4.2.3), ICCBased by its count of components,
//! Indexed by its table, and CalGray, CalRGB, and Lab by their count.
//! Separation and DeviceN by their tint transforms (function.zig), or
//! gray from their tints when the transform is not valid. A fill with a
//! shading pattern becomes a clip of its path with the shading in it, and
//! `sh` paints a shading in the current clip (shading.zig). A fill with a
//! tiling pattern becomes a clip of its path and an item that names the
//! cell. A stroke or a text with a pattern gives mid gray. The opacities
//! and the blend mode come from `gs`.
//!
//! The groups make a tree too, apart from the clips: a form with a
//! transparency group is a group with the opacity, the blend mode, and
//! the soft mask at its `Do`, and its content starts with none of them.
//! A soft mask of `gs` is a group of its own with the items of its form,
//! made once for each form and matrix, and each item after it names it
//! until `Q`. The cell of a tiling pattern is a group with the items of
//! one tile in the space of the pattern, its box, and its steps, and a
//! viewer repeats it. The items of a mask or of a cell do not show by
//! themselves. The transfer function (`TR`) of a soft mask is not used.
//!
//! Optional content (optional.zig) that is off in the default
//! configuration of the document gives no items: the marked content of
//! `/OC ... BDC` to its `EMC`, a form or an image with `/OC`, and an
//! annotation with `/OC`. The operators in it still change the graphics
//! state.
//!
//! A glyph is its code, its font, and its matrix (the text matrix times
//! the font size, the scale, the rise, and the matrix of the content),
//! with its outline in the space of the page from the font program of
//! TrueType, CFF, or Type 1 (glyph.zig).
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const obj = @import("obj.zig");
const content = @import("content.zig");
const fonts = @import("fonts.zig");
const glyph = @import("glyph.zig");
const pen = @import("pen.zig");
const function = @import("function.zig");
pub const shading = @import("shading.zig");
const optional = @import("optional.zig");
const Document = @import("doc.zig").Document;
const Object = obj.Object;
const Dict = obj.Dict;

pub const PageError = error{ OutOfMemory, TooLarge };

/// `Limit`: the glyphs of the page need more work than `Meter.left`.
pub const Error = PageError || error{Limit};

/// The work of the outline programs of the fonts of a page: the operators
/// of the charstrings, and the points of the TrueType glyphs. A small
/// font can ask for much of it, so a caller with a compute limit gives
/// the most that the page may use, and charges what it used.
pub const Meter = struct {
    left: u64 = std.math.maxInt(u64),
    used: u64 = 0,
};

/// The most operators of a page, forms included, and the most items and
/// path segments.
pub const max_ops = 1 << 23;
pub const max_items = 1 << 21;
pub const max_segs = 1 << 23;
const max_form_depth = 12;
const max_q = 256;

pub const M = [6]f64;
pub const identity: M = .{ 1, 0, 0, 1, 0, 0 };

pub fn mul(m: M, n: M) M {
    return .{
        m[0] * n[0] + m[1] * n[2],        m[0] * n[1] + m[1] * n[3],
        m[2] * n[0] + m[3] * n[2],        m[2] * n[1] + m[3] * n[3],
        m[4] * n[0] + m[5] * n[2] + n[4], m[4] * n[1] + m[5] * n[3] + n[5],
    };
}

fn apply(m: M, x: f64, y: f64) [2]f64 {
    return .{ x * m[0] + y * m[2] + m[4], x * m[1] + y * m[3] + m[5] };
}

fn finite(m: M) bool {
    for (m) |v| if (!std.math.isFinite(v) or @abs(v) > 1e9) return false;
    return true;
}

pub const Seg = pen.Seg;

pub const Cap = enum { butt, round, square };
pub const Join = enum { miter, round, bevel };

pub const Stroke = struct {
    width: f64,
    cap: Cap,
    join: Join,
    miter: f64,
    dash: []const f64,
    phase: f64,
};

/// The blend modes of PDF (11.3.5), by name.
pub const blend_modes = [_][]const u8{ "Normal", "Multiply", "Screen", "Overlay", "Darken", "Lighten", "ColorDodge", "ColorBurn", "HardLight", "SoftLight", "Difference", "Exclusion", "Hue", "Saturation", "Color", "Luminosity" };

pub const Paint = struct {
    rgb: [3]f32,
    alpha: f32,
    /// An index in `blend_modes`.
    blend: u8,
};

pub const Image = struct {
    /// The unit square of the image goes to the page by this matrix.
    matrix: M,
    width: u32,
    height: u32,
    /// The object of the image, or null for an inline image.
    ref: ?obj.Ref,
    /// An image mask paints the fill color where it is set.
    mask: bool,
};

pub const Glyph = struct {
    code: u32,
    /// The text of the glyph, from the font, as UTF-8.
    text: []const u8,
    /// The font by `/BaseFont`, with no subset tag.
    font: []const u8,
    /// The object of the font dictionary, or null.
    font_ref: ?obj.Ref,
    /// The glyph space of 1000 units (or the matrix of a Type 3 font)
    /// goes to the page by the matrix divided by 1000: here the matrix
    /// is for a glyph of size 1.
    matrix: M,
    /// The render mode of `Tr`: 0 fill, 1 stroke, 2 both, 3 none, and 4
    /// to 7 the same with a clip.
    mode: u3,
    /// The outline of the glyph in the space of the page, from the font
    /// program; empty for a font with no program.
    path: []const Seg,
};

pub const Kind = union(enum) {
    fill: struct { path: []const Seg, evenodd: bool },
    stroke: struct { path: []const Seg, style: Stroke },
    image: Image,
    glyph: Glyph,
    shading: shading.Shading,
    /// A fill with a tiling pattern: the group of its cell, as
    /// `Item.group`, in the clip of the path.
    pattern: u32,
};

pub const Item = struct {
    kind: Kind,
    paint: Paint,
    /// The clip that holds it: 0 for none, else the index in `clips`
    /// plus 1.
    clip: u32,
    /// The innermost group that holds it: 0 for the page, else the
    /// index in `groups` plus 1.
    group: u32 = 0,
    /// The soft mask of the graphics state, as a group of kind
    /// `luminosity` or `alpha`: 0 for none.
    smask: u32 = 0,
};

pub const GroupKind = enum { transparency, luminosity, alpha, tiling };

/// A group of items that a viewer paints as one (11.4), a soft mask
/// (11.6.5), or the cell of a tiling pattern (8.7.3). The items of a
/// mask or of a cell do not show on the page by themselves.
pub const Group = struct {
    kind: GroupKind,
    /// The group around this one, as `Item.group`.
    parent: u32,
    isolated: bool = false,
    knockout: bool = false,
    /// The opacity and the blend mode of a transparency group as a whole.
    alpha: f32 = 1,
    blend: u8 = 0,
    /// The soft mask of a transparency group as a whole, as `Item.smask`.
    smask: u32 = 0,
    /// The backdrop of a luminosity mask (`BC`), as RGB.
    backdrop: [3]f32 = .{ 0, 0, 0 },
    /// A cell: its space to the page, its box, and its steps in its
    /// space.
    matrix: M = identity,
    bbox: [4]f64 = .{ 0, 0, 0, 0 },
    xstep: f64 = 0,
    ystep: f64 = 0,
};

pub const Clip = struct {
    /// The clip around this one, as `Item.clip`.
    parent: u32,
    path: []const Seg,
    evenodd: bool,
};

pub const List = struct {
    items: []Item,
    clips: []Clip,
    groups: []Group = &.{},
};

const Space = union(enum) {
    gray,
    rgb,
    cmyk,
    /// The tints of Separation and DeviceN, by the tint transform to the
    /// alternate space, or as gray.
    tint: struct { n: u8, f: ?function.Funcs = null, alt: *const Space = &.gray },
    indexed: struct { base: *const Space, hival: u32, table: []const u8 },
    /// The space of the color of an uncolored pattern, or null.
    pattern: ?*const Space,

    fn count(s: Space) usize {
        return switch (s) {
            .gray, .indexed, .pattern => 1,
            .rgb => 3,
            .cmyk => 4,
            .tint => |t| t.n,
        };
    }

    fn toRgb(s: Space, v: []const f64) [3]f32 {
        const c = struct {
            fn f(x: f64) f32 {
                return @floatCast(std.math.clamp(x, 0, 1));
            }
            fn at(vv: []const f64, i: usize) f64 {
                return if (i < vv.len) vv[i] else 0;
            }
        };
        return switch (s) {
            .gray => .{ c.f(c.at(v, 0)), c.f(c.at(v, 0)), c.f(c.at(v, 0)) },
            .rgb => .{ c.f(c.at(v, 0)), c.f(c.at(v, 1)), c.f(c.at(v, 2)) },
            .cmyk => {
                const k = c.at(v, 3);
                return .{ c.f((1 - c.at(v, 0)) * (1 - k)), c.f((1 - c.at(v, 1)) * (1 - k)), c.f((1 - c.at(v, 2)) * (1 - k)) };
            },
            .tint => |tn| {
                if (tn.f) |f| {
                    var out: [function.max_out]f64 = undefined;
                    return tn.alt.toRgb(f.eval(v, &out));
                }
                var t: f64 = 0;
                for (v) |x| t = @max(t, x);
                return .{ c.f(1 - t), c.f(1 - t), c.f(1 - t) };
            },
            .indexed => |ix| {
                const i: usize = @intFromFloat(std.math.clamp(@round(c.at(v, 0)), 0, @as(f64, @floatFromInt(ix.hival))));
                const n = ix.base.count();
                var comp: [32]f64 = undefined;
                for (0..n) |k| {
                    const at = i * n + k;
                    comp[k] = if (at < ix.table.len) @as(f64, @floatFromInt(ix.table[at])) / 255 else 0;
                }
                return ix.base.toRgb(comp[0..n]);
            },
            .pattern => |b| if (b) |base| base.toRgb(v) else .{ 0.5, 0.5, 0.5 },
        };
    }

    fn initial(s: Space) [3]f32 {
        return switch (s) {
            .cmyk => .{ 0, 0, 0 },
            .tint => |tn| if (tn.f != null) s.toRgb(&.{ 1, 1, 1, 1, 1, 1, 1, 1 }) else .{ 0, 0, 0 },
            else => s.toRgb(&.{0}),
        };
    }
};

const Gs = struct {
    ctm: M = identity,
    fill_space: Space = .gray,
    stroke_space: Space = .gray,
    fill: [3]f32 = .{ 0, 0, 0 },
    stroke: [3]f32 = .{ 0, 0, 0 },
    fill_alpha: f32 = 1,
    stroke_alpha: f32 = 1,
    blend: u8 = 0,
    width: f64 = 1,
    cap: Cap = .butt,
    join: Join = .miter,
    miter: f64 = 10,
    dash: []const f64 = &.{},
    phase: f64 = 0,
    clip: u32 = 0,
    group: u32 = 0,
    smask: u32 = 0,
    /// In the cell of an uncolored tiling pattern, the operators of
    /// color have no effect (8.7.3.3).
    uncolored: bool = false,
    /// The patterns of `scn` and `SCN`, and the space of the patterns:
    /// the matrix at the start of the content.
    fill_pattern: ?Object = null,
    stroke_pattern: ?Object = null,
    base: M = identity,
    // Text.
    font: ?*fonts.Font = null,
    font_ref: ?obj.Ref = null,
    size: f64 = 0,
    tc: f64 = 0,
    tw: f64 = 0,
    th: f64 = 1,
    tl: f64 = 0,
    rise: f64 = 0,
    mode: u3 = 0,
};

const Ctx = struct {
    d: *Document,
    a: std.mem.Allocator,
    items: std.ArrayList(Item) = .empty,
    clips: std.ArrayList(Clip) = .empty,
    groups: std.ArrayList(Group) = .empty,
    /// The soft masks and the cells made so far, by the object of the
    /// form or of the pattern, the matrix, the kind, and the backdrop of
    /// a mask or the color of an uncolored cell, to make each one once.
    made: std.ArrayList(Made) = .empty,
    /// The graphics state of the content that runs, for the group and
    /// the soft mask of each item.
    gs: ?*const Gs = null,
    /// The default configuration of optional content, and the count of
    /// the marked content that it hides around the operator that runs.
    oc: optional.Config = .{},
    hidden: u32 = 0,
    ops: usize = 0,
    segs: usize = 0,
    font_cache: *std.AutoHashMapUnmanaged(u32, *fonts.Font),
    forms: std.ArrayList(u32) = .empty,
    meter: *Meter,
};

fn num(o: Object) f64 {
    return o.number() orelse 0;
}

fn nums(args: []const Object, comptime n: usize) ?[n]f64 {
    if (args.len < n) return null;
    var out: [n]f64 = undefined;
    for (args[args.len - n ..], &out) |a, *o| o.* = a.number() orelse return null;
    return out;
}

/// The numbers at the end of `args`, at most 32.
fn tail(args: []const Object, buf: *[32]f64) []const f64 {
    var n: usize = 0;
    for (args) |a| if (a.number()) |x| {
        if (n == buf.len) break;
        buf[n] = x;
        n += 1;
    };
    return buf[0..n];
}

fn resource(c: *Ctx, res: ?Dict, kind: []const u8, name: []const u8) ?Object {
    const r = res orelse return null;
    const sub = c.d.resolve(r.get(kind) orelse return null);
    if (sub != .dict) return null;
    return sub.dict.get(name);
}

fn fontOf(c: *Ctx, res: ?Dict, name: []const u8, ref_out: *?obj.Ref) ?*fonts.Font {
    const fo = resource(c, res, "Font", name) orelse return null;
    ref_out.* = if (fo == .ref) fo.ref else null;
    if (fo == .ref) if (c.font_cache.get(fo.ref.num)) |f| return f;
    const fd = c.d.resolve(fo);
    if (fd != .dict) return null;
    const f = fonts.load(c.d, c.a, fd.dict) catch return null;
    if (fo == .ref) c.font_cache.put(c.a, fo.ref.num, f) catch {};
    return f;
}

/// The color space of a name or an array (8.6), at a depth of at most 4.
fn space(c: *Ctx, res: ?Dict, o0: Object, depth: usize) Error!Space {
    var o = c.d.resolve(o0);
    if (o == .name) {
        const n = o.name;
        if (std.mem.eql(u8, n, "DeviceGray") or std.mem.eql(u8, n, "G") or std.mem.eql(u8, n, "CalGray")) return .gray;
        if (std.mem.eql(u8, n, "DeviceRGB") or std.mem.eql(u8, n, "RGB") or std.mem.eql(u8, n, "CalRGB")) return .rgb;
        if (std.mem.eql(u8, n, "DeviceCMYK") or std.mem.eql(u8, n, "CMYK")) return .cmyk;
        if (std.mem.eql(u8, n, "Pattern")) return .{ .pattern = null };
        const r = resource(c, res, "ColorSpace", n) orelse return .gray;
        o = c.d.resolve(r);
        if (o == .name) return if (depth < 4) space(c, null, o, depth + 1) else .gray;
    }
    if (o != .array or o.array.len == 0) return .gray;
    const arr = o.array;
    const fam = c.d.resolve(arr[0]);
    if (fam != .name) return .gray;
    const f = fam.name;
    if (std.mem.eql(u8, f, "CalGray")) return .gray;
    if (std.mem.eql(u8, f, "CalRGB") or std.mem.eql(u8, f, "Lab")) return .rgb;
    if (std.mem.eql(u8, f, "Pattern")) {
        if (arr.len < 2 or depth >= 4) return .{ .pattern = null };
        const base = try c.a.create(Space);
        base.* = try space(c, res, arr[1], depth + 1);
        if (base.* == .pattern) return .{ .pattern = null };
        return .{ .pattern = base };
    }
    if (std.mem.eql(u8, f, "ICCBased") and arr.len >= 2) {
        const s = c.d.resolve(arr[1]);
        if (s == .stream) {
            const n = c.d.resolve(s.stream.dict.get("N") orelse Object.null).integer() orelse 3;
            return switch (n) {
                1 => .gray,
                4 => .cmyk,
                else => .rgb,
            };
        }
        return .rgb;
    }
    const sep = std.mem.eql(u8, f, "Separation");
    if (sep or (std.mem.eql(u8, f, "DeviceN") and arr.len >= 2)) {
        const names = c.d.resolve(arr[1]);
        const n: usize = if (sep) 1 else if (names == .array) names.array.len else 1;
        var t: Space = .{ .tint = .{ .n = @intCast(std.math.clamp(n, 1, 32)) } };
        if (arr.len >= 4 and depth < 4) {
            const alt = try c.a.create(Space);
            alt.* = try space(c, res, arr[2], depth + 1);
            const fs = function.Funcs.load(c.d, c.a, arr[3]);
            if (fs != null and alt.* != .pattern and alt.* != .indexed) {
                t.tint.f = fs;
                t.tint.alt = alt;
            }
        }
        return t;
    }
    if ((std.mem.eql(u8, f, "Indexed") or std.mem.eql(u8, f, "I")) and arr.len >= 4 and depth < 4) {
        const base = try c.a.create(Space);
        base.* = try space(c, res, arr[1], depth + 1);
        if (base.* == .indexed or base.* == .pattern) base.* = .rgb;
        const hival: u32 = @intFromFloat(std.math.clamp(c.d.resolve(arr[2]).number() orelse 0, 0, 255));
        const t = c.d.resolve(arr[3]);
        const table: []const u8 = switch (t) {
            .string => |s| s,
            .stream => |s| c.d.streamDataIn(c.a, s) catch "",
            else => "",
        };
        return .{ .indexed = .{ .base = base, .hival = hival, .table = table } };
    }
    return .gray;
}

fn blendIndex(o: Object) ?u8 {
    const n = switch (o) {
        .name => |s| s,
        .array => |a| if (a.len > 0 and a[0] == .name) a[0].name else return null,
        else => return null,
    };
    for (blend_modes, 0..) |b, i| if (std.mem.eql(u8, b, n)) return @intCast(i);
    if (std.mem.eql(u8, n, "Compatible")) return 0;
    return null;
}

/// `gs`: the entries of an ExtGState that draw (8.4.5).
fn extGState(c: *Ctx, res: ?Dict, gs: *Gs, name: []const u8, depth: usize) Error!void {
    const o = c.d.resolve(resource(c, res, "ExtGState", name) orelse return);
    if (o != .dict) return;
    const e = o.dict;
    if (e.get("ca")) |v| if (c.d.resolve(v).number()) |x| {
        gs.fill_alpha = @floatCast(std.math.clamp(x, 0, 1));
    };
    if (e.get("CA")) |v| if (c.d.resolve(v).number()) |x| {
        gs.stroke_alpha = @floatCast(std.math.clamp(x, 0, 1));
    };
    if (e.get("BM")) |v| if (blendIndex(c.d.resolve(v))) |b| {
        gs.blend = b;
    };
    if (e.get("SMask")) |v| {
        const sv = c.d.resolve(v);
        if (sv.isName("None")) gs.smask = 0 else if (sv == .dict) gs.smask = try softMask(c, sv.dict, gs.ctm, depth);
    }
    if (e.get("LW")) |v| if (c.d.resolve(v).number()) |x| {
        if (x >= 0) gs.width = x;
    };
    if (e.get("LC")) |v| if (c.d.resolve(v).number()) |x| {
        gs.cap = capOf(x);
    };
    if (e.get("LJ")) |v| if (c.d.resolve(v).number()) |x| {
        gs.join = joinOf(x);
    };
    if (e.get("ML")) |v| if (c.d.resolve(v).number()) |x| {
        if (x >= 1) gs.miter = x;
    };
    if (e.get("D")) |v| {
        const dv = c.d.resolve(v);
        if (dv == .array and dv.array.len == 2) try setDash(c, gs, c.d.resolve(dv.array[0]), c.d.resolve(dv.array[1]));
    }
}

fn capOf(x: f64) Cap {
    return switch (@as(i64, @intFromFloat(std.math.clamp(x, 0, 2)))) {
        1 => .round,
        2 => .square,
        else => .butt,
    };
}

fn joinOf(x: f64) Join {
    return switch (@as(i64, @intFromFloat(std.math.clamp(x, 0, 2)))) {
        1 => .round,
        2 => .bevel,
        else => .miter,
    };
}

fn setDash(c: *Ctx, gs: *Gs, arr: Object, phase: Object) Error!void {
    if (arr != .array) return;
    var out: std.ArrayList(f64) = .empty;
    var sum: f64 = 0;
    for (arr.array) |x| {
        const v = c.d.resolve(x).number() orelse return;
        if (v < 0 or out.items.len == 32) return;
        sum += v;
        try out.append(c.a, v);
    }
    // All zeros is a solid line.
    gs.dash = if (sum > 0) out.items else &.{};
    gs.phase = phase.number() orelse 0;
}

const Made = struct { num: u32, m: M, kind: GroupKind, rgb: [3]f32, group: u32 };

fn add(c: *Ctx, kind: Kind, paint: Paint, clip: u32) Error!void {
    if (c.hidden > 0) return;
    if (c.items.items.len >= max_items) return error.TooLarge;
    const g = c.gs orelse &Gs{};
    try c.items.append(c.a, .{ .kind = kind, .paint = paint, .clip = clip, .group = g.group, .smask = g.smask });
}

fn addGroup(c: *Ctx, g: Group) Error!u32 {
    if (c.groups.items.len >= max_items) return error.TooLarge;
    try c.groups.append(c.a, g);
    return @intCast(c.groups.items.len);
}

fn made(c: *Ctx, k: Made) ?u32 {
    for (c.made.items) |x| {
        if (x.num == k.num and x.kind == k.kind and std.mem.eql(f64, &x.m, &k.m) and std.mem.eql(f32, &x.rgb, &k.rgb)) return x.group;
    }
    return null;
}

fn matrixOf(c: *Ctx, o: Object) ?M {
    const mo = c.d.resolve(o);
    if (mo != .array or mo.array.len != 6) return null;
    var m: M = undefined;
    for (mo.array, &m) |v, *x| x.* = c.d.resolve(v).number() orelse return null;
    return m;
}

fn rectPath(c: *Ctx, m: M, b: [4]f64) Error![]const Seg {
    const pts = [4][2]f64{ apply(m, b[0], b[1]), apply(m, b[2], b[1]), apply(m, b[2], b[3]), apply(m, b[0], b[3]) };
    return c.a.dupe(Seg, &.{ .{ .move = pts[0] }, .{ .line = pts[1] }, .{ .line = pts[2] }, .{ .line = pts[3] }, .close });
}

fn boxOf(c: *Ctx, o: Object) ?[4]f64 {
    const bb = c.d.resolve(o);
    if (bb != .array or bb.array.len != 4) return null;
    var b: [4]f64 = undefined;
    for (bb.array, &b) |v, *x| x.* = c.d.resolve(v).number() orelse return null;
    return .{ @min(b[0], b[2]), @min(b[1], b[3]), @max(b[0], b[2]), @max(b[1], b[3]) };
}

fn scaleOf(m: M) f64 {
    return @sqrt(@abs(m[0] * m[3] - m[1] * m[2]));
}

fn spaceRgb(ctx: *const anyopaque, v: []const f64) [3]f32 {
    const sp: *const Space = @ptrCast(@alignCast(ctx));
    return sp.toRgb(v);
}

/// A shading item of a shading dictionary or stream, with `m` from its
/// space to the page; nothing for a shading that is not valid.
fn addShading(c: *Ctx, res: ?Dict, so: Object, m: M, alpha: f32, blend: u8, clip: u32) Error!void {
    const sd = so.dictOf() orelse return;
    const sp = try c.a.create(Space);
    sp.* = try space(c, res, sd.get("ColorSpace") orelse Object.null, 0);
    if (sp.* == .pattern) return;
    const col: shading.Color = .{ .ctx = sp, .n = sp.count(), .rgb = spaceRgb };
    const sh = (try shading.parse(c.d, c.a, so, col, m)) orelse return;
    c.segs += sh.triangles.len * 3 + sh.patches.len * 16;
    if (c.segs > max_segs) return error.TooLarge;
    try add(c, .{ .shading = sh }, .{ .rgb = sh.background orelse .{ 0, 0, 0 }, .alpha = alpha, .blend = blend }, clip);
}

/// The soft mask of an `SMask` dictionary (11.6.5.2): a group of kind
/// `luminosity` or `alpha` with the items of the form `G`, in the matrix
/// of the time of `gs` and with no clip. Its index, or 0.
fn softMask(c: *Ctx, sd: Dict, ctm: M, depth: usize) Error!u32 {
    const go = sd.get("G") orelse return 0;
    const gx = c.d.resolve(go);
    if (gx != .stream) return 0;
    const kind: GroupKind = if (c.d.resolve(sd.get("S") orelse Object.null).isName("Alpha")) .alpha else .luminosity;
    var bd: [3]f32 = .{ 0, 0, 0 };
    if (kind == .luminosity) if (sd.get("BC")) |bo| {
        const bc = c.d.resolve(bo);
        const grp = c.d.resolve(gx.stream.dict.get("Group") orelse Object.null);
        const fr = c.d.resolve(gx.stream.dict.get("Resources") orelse Object.null);
        if (bc == .array and grp == .dict) if (grp.dict.get("CS")) |cs| {
            const sp = try space(c, if (fr == .dict) fr.dict else null, cs, 0);
            var buf: [32]f64 = undefined;
            const n = @min(bc.array.len, buf.len);
            for (bc.array[0..n], buf[0..n]) |x, *o| o.* = c.d.resolve(x).number() orelse 0;
            bd = sp.toRgb(buf[0..n]);
        };
    };
    var key: Made = .{ .num = std.math.maxInt(u32), .m = ctm, .kind = kind, .rgb = bd, .group = 0 };
    if (go == .ref) {
        key.num = go.ref.num;
        if (made(c, key)) |g| return g;
    }
    const g = try addGroup(c, .{ .kind = kind, .parent = 0, .isolated = true, .backdrop = bd });
    key.group = g;
    if (go == .ref) try c.made.append(c.a, key);
    // A mask keeps its items in hidden content, for its use after it.
    const hidden = c.hidden;
    c.hidden = 0;
    defer c.hidden = hidden;
    try xobjectOf(c, null, .{ .ctm = ctm, .group = g }, go, depth, false);
    return g;
}

/// A fill with a pattern: for a shading pattern (PatternType 2) a clip
/// of the path and the shading in it, and for a tiling pattern
/// (PatternType 1) a clip of the path and an item of its cell. False for
/// a fill with no pattern.
fn patternFill(c: *Ctx, res: ?Dict, gs: Gs, segs: []const Seg, evenodd: bool, depth: usize) Error!bool {
    if (gs.fill_space != .pattern) return false;
    const pref = gs.fill_pattern orelse return false;
    const po = c.d.resolve(pref);
    const pd = po.dictOf() orelse return false;
    const pt = c.d.resolve(pd.get("PatternType") orelse Object.null).integer() orelse return false;
    if (pt != 1 and pt != 2) return false;
    const m = mul(matrixOf(c, pd.get("Matrix") orelse Object.null) orelse identity, gs.base);
    if (!finite(m)) return true;
    if (pt == 1) {
        const cell = try tilingCell(c, res, gs, pref, m, depth) orelse return true;
        try c.clips.append(c.a, .{ .parent = gs.clip, .path = segs, .evenodd = evenodd });
        try add(c, .{ .pattern = cell }, .{ .rgb = gs.fill, .alpha = gs.fill_alpha, .blend = gs.blend }, @intCast(c.clips.items.len));
        return true;
    }
    try c.clips.append(c.a, .{ .parent = gs.clip, .path = segs, .evenodd = evenodd });
    const clip: u32 = @intCast(c.clips.items.len);
    try addShading(c, res, c.d.resolve(pd.get("Shading") orelse return true), m, gs.fill_alpha, gs.blend, clip);
    return true;
}

/// The cell of a tiling pattern (8.7.3.1): a group of kind `tiling` with
/// the items of its content, in the clip of its box. A colored pattern
/// keeps its colors, and an uncolored one paints with the fill color.
fn tilingCell(c: *Ctx, res: ?Dict, gs: Gs, pref: Object, m: M, depth: usize) Error!?u32 {
    if (depth >= max_form_depth) return null;
    const x = c.d.resolve(pref);
    if (x != .stream) return null;
    const sd = x.stream.dict;
    const uncolored = (c.d.resolve(sd.get("PaintType") orelse Object.null).integer() orelse 1) == 2;
    var key: Made = .{ .num = std.math.maxInt(u32), .m = m, .kind = .tiling, .rgb = if (uncolored) gs.fill else .{ 0, 0, 0 }, .group = 0 };
    if (pref == .ref) {
        key.num = pref.ref.num;
        if (made(c, key)) |g| return g;
    }
    if (pref == .ref) for (c.forms.items) |n| if (n == pref.ref.num) return null;
    const b = boxOf(c, sd.get("BBox") orelse Object.null) orelse return null;
    const xs = c.d.resolve(sd.get("XStep") orelse Object.null).number() orelse return null;
    const ys = c.d.resolve(sd.get("YStep") orelse Object.null).number() orelse return null;
    if (xs == 0 or ys == 0 or !std.math.isFinite(xs) or !std.math.isFinite(ys)) return null;
    const data = c.d.streamDataIn(c.a, x.stream) catch return null;
    const g = try addGroup(c, .{ .kind = .tiling, .parent = 0, .matrix = m, .bbox = b, .xstep = xs, .ystep = ys });
    key.group = g;
    if (pref == .ref) try c.made.append(c.a, key);
    try c.clips.append(c.a, .{ .parent = 0, .path = try rectPath(c, m, b), .evenodd = false });
    var cg: Gs = .{ .ctm = m, .group = g, .clip = @intCast(c.clips.items.len) };
    if (uncolored) {
        cg.uncolored = true;
        cg.fill = gs.fill;
        cg.stroke = gs.fill;
    }
    const fr = c.d.resolve(sd.get("Resources") orelse Object.null);
    try c.forms.append(c.a, if (pref == .ref) pref.ref.num else std.math.maxInt(u32));
    defer _ = c.forms.pop();
    const hidden = c.hidden;
    c.hidden = 0;
    defer c.hidden = hidden;
    try run(c, data, if (fr == .dict) fr.dict else res, cg, depth + 1);
    return g;
}

fn colorOp(n: []const u8) bool {
    const ops = [_][]const u8{ "g", "G", "rg", "RG", "k", "K", "cs", "CS", "sc", "SC", "scn", "SCN" };
    for (ops) |o| if (std.mem.eql(u8, n, o)) return true;
    return false;
}

/// Runs a content stream.
fn run(c: *Ctx, data: []const u8, res: ?Dict, gs0: Gs, depth: usize) Error!void {
    var stack: std.ArrayList(Gs) = .empty;
    var gs = gs0;
    gs.base = gs0.ctm;
    const outer = c.gs;
    c.gs = &gs;
    defer c.gs = outer;
    // The marked content of this stream, true for each that hides; the
    // ones left open at the end close with it.
    var marks: std.ArrayList(bool) = .empty;
    defer for (marks.items) |h| {
        if (h) c.hidden -= 1;
    };
    var tm: M = identity;
    var tlm: M = identity;
    var path: std.ArrayList(Seg) = .empty;
    var cur: [2]f64 = .{ 0, 0 };
    var start: [2]f64 = .{ 0, 0 };
    var pending_clip: ?bool = null;
    var r = content.Reader.init(c.a, data);
    while (r.next()) |op| {
        c.ops += 1;
        if (c.ops > max_ops) return;
        const n = op.name;
        const args = op.args;
        if (n.len == 0 or n.len > 3) continue;
        if (gs.uncolored and colorOp(n)) continue;
        // Path construction (8.5.2).
        if (n.len <= 2) {
            const seg: ?Seg = switch (n[0]) {
                'm' => if (n.len == 1) if (nums(args, 2)) |v| blk: {
                    cur = apply(gs.ctm, v[0], v[1]);
                    start = cur;
                    break :blk Seg{ .move = cur };
                } else null else null,
                'l' => if (n.len == 1) if (nums(args, 2)) |v| blk: {
                    cur = apply(gs.ctm, v[0], v[1]);
                    break :blk Seg{ .line = cur };
                } else null else null,
                'c' => if (n.len == 1) if (nums(args, 6)) |v| blk: {
                    const p1 = apply(gs.ctm, v[0], v[1]);
                    const p2 = apply(gs.ctm, v[2], v[3]);
                    const p3 = apply(gs.ctm, v[4], v[5]);
                    const s: Seg = .{ .curve = .{ p1[0], p1[1], p2[0], p2[1], p3[0], p3[1] } };
                    cur = p3;
                    break :blk s;
                } else null else null,
                'v' => if (n.len == 1) if (nums(args, 4)) |v| blk: {
                    const p2 = apply(gs.ctm, v[0], v[1]);
                    const p3 = apply(gs.ctm, v[2], v[3]);
                    const s: Seg = .{ .curve = .{ cur[0], cur[1], p2[0], p2[1], p3[0], p3[1] } };
                    cur = p3;
                    break :blk s;
                } else null else null,
                'y' => if (n.len == 1) if (nums(args, 4)) |v| blk: {
                    const p1 = apply(gs.ctm, v[0], v[1]);
                    const p3 = apply(gs.ctm, v[2], v[3]);
                    const s: Seg = .{ .curve = .{ p1[0], p1[1], p3[0], p3[1], p3[0], p3[1] } };
                    cur = p3;
                    break :blk s;
                } else null else null,
                'h' => if (n.len == 1) blk: {
                    cur = start;
                    break :blk Seg.close;
                } else null,
                else => null,
            };
            if (seg) |s| {
                c.segs += 1;
                if (c.segs > max_segs) return error.TooLarge;
                try path.append(c.a, s);
                continue;
            }
            if (std.mem.eql(u8, n, "re")) {
                if (nums(args, 4)) |v| {
                    const pts = [4][2]f64{ apply(gs.ctm, v[0], v[1]), apply(gs.ctm, v[0] + v[2], v[1]), apply(gs.ctm, v[0] + v[2], v[1] + v[3]), apply(gs.ctm, v[0], v[1] + v[3]) };
                    c.segs += 5;
                    if (c.segs > max_segs) return error.TooLarge;
                    try path.appendSlice(c.a, &.{ .{ .move = pts[0] }, .{ .line = pts[1] }, .{ .line = pts[2] }, .{ .line = pts[3] }, .close });
                    cur = pts[0];
                    start = pts[0];
                }
                continue;
            }
        }
        // Path painting (8.5.3).
        const paint_op: ?struct { fill: bool, stroke: bool, evenodd: bool, close: bool } = if (n.len <= 2) switch (n[0]) {
            'f', 'F' => if (n.len == 1) .{ .fill = true, .stroke = false, .evenodd = false, .close = false } else if (n[1] == '*') .{ .fill = true, .stroke = false, .evenodd = true, .close = false } else null,
            'S' => if (n.len == 1) .{ .fill = false, .stroke = true, .evenodd = false, .close = false } else null,
            's' => if (n.len == 1) .{ .fill = false, .stroke = true, .evenodd = false, .close = true } else null,
            'B' => if (n.len == 1) .{ .fill = true, .stroke = true, .evenodd = false, .close = false } else if (n[1] == '*') .{ .fill = true, .stroke = true, .evenodd = true, .close = false } else null,
            'b' => if (n.len == 1) .{ .fill = true, .stroke = true, .evenodd = false, .close = true } else if (n[1] == '*') .{ .fill = true, .stroke = true, .evenodd = true, .close = true } else null,
            'n' => if (n.len == 1) .{ .fill = false, .stroke = false, .evenodd = false, .close = false } else null,
            else => null,
        } else null;
        if (paint_op) |po| {
            if (po.close) try path.append(c.a, .close);
            const segs = path.items;
            if (segs.len > 0) {
                if (po.fill) {
                    if (try patternFill(c, res, gs, segs, po.evenodd, depth)) {} else try add(c, .{ .fill = .{ .path = segs, .evenodd = po.evenodd } }, .{ .rgb = gs.fill, .alpha = gs.fill_alpha, .blend = gs.blend }, gs.clip);
                }
                if (po.stroke) try add(c, .{ .stroke = .{ .path = segs, .style = .{
                    .width = gs.width * scaleOf(gs.ctm),
                    .cap = gs.cap,
                    .join = gs.join,
                    .miter = gs.miter,
                    .dash = try scaled(c, gs.dash, scaleOf(gs.ctm)),
                    .phase = gs.phase * scaleOf(gs.ctm),
                } } }, .{ .rgb = gs.stroke, .alpha = gs.stroke_alpha, .blend = gs.blend }, gs.clip);
                if (pending_clip) |eo| {
                    try c.clips.append(c.a, .{ .parent = gs.clip, .path = segs, .evenodd = eo });
                    gs.clip = @intCast(c.clips.items.len);
                }
            }
            pending_clip = null;
            path = .empty;
            continue;
        }
        switch (n[0]) {
            'W' => if (n.len == 1) {
                pending_clip = false;
            } else if (n.len == 2 and n[1] == '*') {
                pending_clip = true;
            },
            'q' => if (n.len == 1 and stack.items.len < max_q) try stack.append(c.a, gs),
            'Q' => if (n.len == 1) {
                if (stack.pop()) |g| gs = g;
            },
            'c' => if (std.mem.eql(u8, n, "cm")) {
                if (nums(args, 6)) |m| {
                    const nc = mul(m, gs.ctm);
                    if (finite(nc)) gs.ctm = nc;
                }
            } else if (std.mem.eql(u8, n, "cs")) {
                if (args.len >= 1) {
                    gs.fill_space = try space(c, res, args[args.len - 1], 0);
                    gs.fill = gs.fill_space.initial();
                }
            },
            'C' => if (std.mem.eql(u8, n, "CS")) {
                if (args.len >= 1) {
                    gs.stroke_space = try space(c, res, args[args.len - 1], 0);
                    gs.stroke = gs.stroke_space.initial();
                }
            },
            'g' => if (n.len == 1) {
                if (nums(args, 1)) |v| {
                    gs.fill_space = .gray;
                    gs.fill = Space.toRgb(.gray, &v);
                }
            } else if (std.mem.eql(u8, n, "gs")) {
                if (args.len >= 1 and args[args.len - 1] == .name) try extGState(c, res, &gs, args[args.len - 1].name, depth);
            },
            'G' => if (n.len == 1) if (nums(args, 1)) |v| {
                gs.stroke_space = .gray;
                gs.stroke = Space.toRgb(.gray, &v);
            },
            'r' => if (std.mem.eql(u8, n, "rg")) if (nums(args, 3)) |v| {
                gs.fill_space = .rgb;
                gs.fill = Space.toRgb(.rgb, &v);
            },
            'R' => if (std.mem.eql(u8, n, "RG")) if (nums(args, 3)) |v| {
                gs.stroke_space = .rgb;
                gs.stroke = Space.toRgb(.rgb, &v);
            },
            'k' => if (n.len == 1) if (nums(args, 4)) |v| {
                gs.fill_space = .cmyk;
                gs.fill = Space.toRgb(.cmyk, &v);
            },
            'K' => if (n.len == 1) if (nums(args, 4)) |v| {
                gs.stroke_space = .cmyk;
                gs.stroke = Space.toRgb(.cmyk, &v);
            },
            's' => if (std.mem.eql(u8, n, "sc") or std.mem.eql(u8, n, "scn")) {
                var buf: [32]f64 = undefined;
                gs.fill = gs.fill_space.toRgb(tail(args, &buf));
                gs.fill_pattern = if (gs.fill_space == .pattern and args.len >= 1 and args[args.len - 1] == .name) resource(c, res, "Pattern", args[args.len - 1].name) else null;
            } else if (std.mem.eql(u8, n, "sh")) {
                if (args.len >= 1 and args[args.len - 1] == .name) {
                    if (resource(c, res, "Shading", args[args.len - 1].name)) |so| {
                        try addShading(c, res, c.d.resolve(so), gs.ctm, gs.fill_alpha, gs.blend, gs.clip);
                    }
                }
            },
            'w' => if (n.len == 1) if (nums(args, 1)) |v| {
                if (v[0] >= 0) gs.width = v[0];
            },
            'J' => if (n.len == 1) if (nums(args, 1)) |v| {
                gs.cap = capOf(v[0]);
            },
            'j' => if (n.len == 1) if (nums(args, 1)) |v| {
                gs.join = joinOf(v[0]);
            },
            'M' => if (n.len == 1) if (nums(args, 1)) |v| {
                if (v[0] >= 1) gs.miter = v[0];
            },
            'd' => if (n.len == 1 and args.len >= 2) {
                try setDash(c, &gs, args[args.len - 2], args[args.len - 1]);
            },
            'B' => if (std.mem.eql(u8, n, "BT")) {
                tm = identity;
                tlm = identity;
            } else if (std.mem.eql(u8, n, "BMC") or std.mem.eql(u8, n, "BDC")) {
                // Optional content (8.11.3.2): `/OC /name BDC` hides
                // what it holds when its group is off.
                var hide = false;
                if (n[1] == 'D' and args.len >= 2 and args[args.len - 2].isName("OC")) {
                    const p = args[args.len - 1];
                    const po: ?Object = if (p == .name) resource(c, res, "Properties", p.name) else p;
                    if (po) |o| hide = !c.oc.visible(c.d, o);
                }
                try marks.append(c.a, hide);
                if (hide) c.hidden += 1;
            } else if (std.mem.eql(u8, n, "BI")) {
                if (args.len >= 1 and args[args.len - 1] == .dict) {
                    const dd = args[args.len - 1].dict;
                    const w = c.d.resolve(dd.get("W") orelse dd.get("Width") orelse Object.null).number() orelse 0;
                    const h = c.d.resolve(dd.get("H") orelse dd.get("Height") orelse Object.null).number() orelse 0;
                    const im = c.d.resolve(dd.get("IM") orelse dd.get("ImageMask") orelse Object.null);
                    try addImage(c, gs, w, h, null, im == .boolean and im.boolean);
                }
            },
            'S' => if (std.mem.eql(u8, n, "SC") or std.mem.eql(u8, n, "SCN")) {
                var buf: [32]f64 = undefined;
                gs.stroke = gs.stroke_space.toRgb(tail(args, &buf));
                gs.stroke_pattern = if (gs.stroke_space == .pattern and args.len >= 1 and args[args.len - 1] == .name) resource(c, res, "Pattern", args[args.len - 1].name) else null;
            },
            'T' => {
                if (n.len != 2) continue;
                switch (n[1]) {
                    'f' => if (args.len >= 2 and args[args.len - 2] == .name) {
                        gs.font = fontOf(c, res, args[args.len - 2].name, &gs.font_ref);
                        gs.size = num(args[args.len - 1]);
                    },
                    'c' => if (nums(args, 1)) |v| {
                        gs.tc = v[0];
                    },
                    'w' => if (nums(args, 1)) |v| {
                        gs.tw = v[0];
                    },
                    'z' => if (nums(args, 1)) |v| {
                        gs.th = v[0] / 100;
                    },
                    'L' => if (nums(args, 1)) |v| {
                        gs.tl = v[0];
                    },
                    's' => if (nums(args, 1)) |v| {
                        gs.rise = v[0];
                    },
                    'r' => if (nums(args, 1)) |v| {
                        gs.mode = @intFromFloat(std.math.clamp(v[0], 0, 7));
                    },
                    'd', 'D' => if (nums(args, 2)) |v| {
                        if (n[1] == 'D') gs.tl = -v[1];
                        tlm = mul(.{ 1, 0, 0, 1, v[0], v[1] }, tlm);
                        tm = tlm;
                    },
                    'm' => if (nums(args, 6)) |m| {
                        if (finite(m)) {
                            tlm = m;
                            tm = m;
                        }
                    },
                    '*' => {
                        tlm = mul(.{ 1, 0, 0, 1, 0, -gs.tl }, tlm);
                        tm = tlm;
                    },
                    'j' => if (args.len >= 1 and args[args.len - 1] == .string) {
                        try show(c, &gs, &tm, args[args.len - 1].string);
                    },
                    'J' => if (args.len >= 1 and args[args.len - 1] == .array) {
                        for (args[args.len - 1].array) |item| switch (item) {
                            .string => |s| try show(c, &gs, &tm, s),
                            .int, .real => tm = mul(.{ 1, 0, 0, 1, -num(item) / 1000 * gs.size * gs.th, 0 }, tm),
                            else => {},
                        };
                    },
                    else => {},
                }
            },
            '\'', '"' => if (n.len == 1) {
                if (n[0] == '"') if (args.len >= 3) {
                    gs.tw = num(args[args.len - 3]);
                    gs.tc = num(args[args.len - 2]);
                };
                tlm = mul(.{ 1, 0, 0, 1, 0, -gs.tl }, tlm);
                tm = tlm;
                if (args.len >= 1 and args[args.len - 1] == .string) try show(c, &gs, &tm, args[args.len - 1].string);
            },
            'E' => if (std.mem.eql(u8, n, "EMC")) {
                if (marks.pop()) |h| if (h) {
                    c.hidden -= 1;
                };
            },
            'D' => if (std.mem.eql(u8, n, "Do") and args.len >= 1 and args[args.len - 1] == .name) {
                try xobject(c, res, gs, args[args.len - 1].name, depth);
            },
            else => {},
        }
    }
}

fn scaled(c: *Ctx, dash: []const f64, k: f64) Error![]const f64 {
    if (dash.len == 0) return &.{};
    const out = try c.a.alloc(f64, dash.len);
    for (dash, out) |x, *o| o.* = x * k;
    return out;
}

/// The pixels of an image XObject (8.9), for a viewer that paints an
/// image item: RGBA in rows from the top, with the colors of the color
/// space of the image by the rules of the items. A DCT image comes back
/// as its JPEG bytes for the viewer to decode, with the count of its
/// components. An image mask is the fill color where a sample paints and
/// clear elsewhere. A soft mask (`SMask`) of the same size gives the
/// alpha. Bits per component of 1, 2, 4, 8, and 16 and the `Decode`
/// array are read. An image that this does not read is `.none`.
pub const Pixels = union(enum) {
    rgba: struct { width: u32, height: u32, data: []u8 },
    jpeg: struct { data: []const u8, components: u8 },
    none,
};

/// The most pixels of one image.
pub const max_pixels = 1 << 26;

pub fn imagePixels(d: *Document, a: std.mem.Allocator, ref: obj.Ref, fill: [3]f32) Error!Pixels {
    const o = d.resolve(.{ .ref = ref });
    if (o != .stream) return .none;
    const sd = o.stream.dict;
    const wf = d.resolve(sd.get("Width") orelse sd.get("W") orelse Object.null).number() orelse return .none;
    const hf = d.resolve(sd.get("Height") orelse sd.get("H") orelse Object.null).number() orelse return .none;
    if (!(wf >= 1 and hf >= 1 and wf * hf <= max_pixels)) return .none;
    const w: usize = @intFromFloat(wf);
    const h: usize = @intFromFloat(hf);
    const im = d.resolve(sd.get("ImageMask") orelse sd.get("IM") orelse Object.null);
    const is_mask = im == .boolean and im.boolean;
    var cache: std.AutoHashMapUnmanaged(u32, *fonts.Font) = .empty;
    var meter: Meter = .{};
    var c: Ctx = .{ .d = d, .a = a, .font_cache = &cache, .meter = &meter };
    const sp: Space = if (is_mask) .gray else try space(&c, null, sd.get("ColorSpace") orelse sd.get("CS") orelse Object.null, 0);
    const n: usize = if (is_mask) 1 else sp.count();
    const r = d.streamDecodeIn(a, o.stream) catch |e| return switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        else => .none,
    };
    if (r.stopped) |f| {
        if (std.mem.eql(u8, f, "DCTDecode") or std.mem.eql(u8, f, "DCT")) return .{ .jpeg = .{ .data = r.data, .components = @intCast(@min(n, 4)) } };
        return .none;
    }
    const bits = d.resolve(sd.get("BitsPerComponent") orelse sd.get("BPC") orelse Object.null);
    const bpc: usize = if (is_mask) 1 else switch (bits.integer() orelse @as(i64, if (bits.number() == null) 8 else 0)) {
        inline 1, 2, 4, 8, 16 => |b| b,
        else => return .none,
    };
    const maxv: f64 = @floatFromInt((@as(u32, 1) << @intCast(bpc)) - 1);
    // The Decode array: a pair for each component.
    var lo: [32]f64 = undefined;
    var hi: [32]f64 = undefined;
    if (n > lo.len) return .none;
    for (0..n) |k| {
        lo[k] = 0;
        hi[k] = if (sp == .indexed) maxv else 1;
    }
    if (is_mask) {
        lo[0] = 0;
        hi[0] = 1;
    }
    const dec = d.resolve(sd.get("Decode") orelse sd.get("D") orelse Object.null);
    if (dec == .array and dec.array.len >= 2 * n) for (0..n) |k| {
        lo[k] = d.resolve(dec.array[2 * k]).number() orelse lo[k];
        hi[k] = d.resolve(dec.array[2 * k + 1]).number() orelse hi[k];
    };
    const row = (w * n * bpc + 7) / 8;
    if (r.data.len < row * h) return .none;
    const out = try a.alloc(u8, w * h * 4);
    var v: [32]f64 = undefined;
    for (0..h) |y| {
        const line = r.data[y * row ..][0..row];
        for (0..w) |x| {
            for (0..n) |k| {
                const bit = (x * n + k) * bpc;
                const raw: u32 = switch (bpc) {
                    16 => @as(u32, line[bit / 8]) << 8 | line[bit / 8 + 1],
                    8 => line[bit / 8],
                    else => (line[bit / 8] >> @intCast(8 - bpc - bit % 8)) & ((@as(u32, 1) << @intCast(bpc)) - 1),
                };
                v[k] = lo[k] + @as(f64, @floatFromInt(raw)) * (hi[k] - lo[k]) / maxv;
            }
            const px = out[(y * w + x) * 4 ..][0..4];
            if (is_mask) {
                // A sample of 0 paints (Decode [0 1]).
                const paints = v[0] < 0.5;
                for (0..3) |k| px[k] = @intFromFloat(@round(fill[k] * 255));
                px[3] = if (paints) 255 else 0;
                continue;
            }
            const rgb = sp.toRgb(v[0..n]);
            for (0..3) |k| px[k] = @intFromFloat(@round(rgb[k] * 255));
            px[3] = 255;
        }
    }
    try imageAlpha(d, a, sd, w, h, out);
    return .{ .rgba = .{ .width = @intCast(w), .height = @intCast(h), .data = out } };
}

/// Sets the alpha of `out` from the `SMask` of an image when it has the
/// size of the image and 8 bits of gray.
fn imageAlpha(d: *Document, a: std.mem.Allocator, sd: Dict, w: usize, h: usize, out: []u8) Error!void {
    const mo = d.resolve(sd.get("SMask") orelse return);
    if (mo != .stream) return;
    const md = mo.stream.dict;
    const mw = d.resolve(md.get("Width") orelse Object.null).number() orelse return;
    const mh = d.resolve(md.get("Height") orelse Object.null).number() orelse return;
    const mb = d.resolve(md.get("BitsPerComponent") orelse Object.null).number() orelse 8;
    if (mw != @as(f64, @floatFromInt(w)) or mh != @as(f64, @floatFromInt(h)) or mb != 8) return;
    const r = d.streamDecodeIn(a, mo.stream) catch |e| return switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        else => {},
    };
    if (r.stopped != null or r.data.len < w * h) return;
    for (0..w * h) |i| out[i * 4 + 3] = r.data[i];
}

fn addImage(c: *Ctx, gs: Gs, w: f64, h: f64, ref: ?obj.Ref, mask: bool) Error!void {
    const wi: u32 = @intFromFloat(std.math.clamp(w, 0, 1 << 30));
    const hi: u32 = @intFromFloat(std.math.clamp(h, 0, 1 << 30));
    try add(c, .{ .image = .{ .matrix = gs.ctm, .width = wi, .height = hi, .ref = ref, .mask = mask } }, .{ .rgb = gs.fill, .alpha = gs.fill_alpha, .blend = gs.blend }, gs.clip);
}

/// `Do`: an image, or the content of a form with its matrix, its box
/// as a clip, and its resources.
fn xobject(c: *Ctx, res: ?Dict, gs: Gs, name: []const u8, depth: usize) Error!void {
    const fo = resource(c, res, "XObject", name) orelse return;
    return xobjectOf(c, res, gs, fo, depth, true);
}

/// With `as_group`, a form with a transparency group (11.6.6) makes a
/// group with the opacity, the blend mode, and the soft mask of `gs`,
/// and its content starts with none of them.
fn xobjectOf(c: *Ctx, res: ?Dict, gs: Gs, fo: Object, depth: usize, as_group: bool) Error!void {
    if (depth >= max_form_depth) return;
    if (fo == .ref) {
        for (c.forms.items) |n| if (n == fo.ref.num) return;
    }
    const x = c.d.resolve(fo);
    if (x != .stream) return;
    const sd = x.stream.dict;
    if (sd.get("OC")) |oc| if (!c.oc.visible(c.d, oc)) return;
    const st = c.d.resolve(sd.get("Subtype") orelse Object.null);
    if (st.isName("Image")) {
        const w = c.d.resolve(sd.get("Width") orelse Object.null).number() orelse 0;
        const h = c.d.resolve(sd.get("Height") orelse Object.null).number() orelse 0;
        const im = c.d.resolve(sd.get("ImageMask") orelse Object.null);
        return addImage(c, gs, w, h, if (fo == .ref) fo.ref else null, im == .boolean and im.boolean);
    }
    if (!st.isName("Form")) return;
    const data = c.d.streamDataIn(c.a, x.stream) catch return;
    var g = gs;
    if (matrixOf(c, sd.get("Matrix") orelse Object.null)) |m| {
        const nc = mul(m, g.ctm);
        if (finite(nc)) g.ctm = nc;
    }
    if (boxOf(c, sd.get("BBox") orelse Object.null)) |b| {
        try c.clips.append(c.a, .{ .parent = g.clip, .path = try rectPath(c, g.ctm, b), .evenodd = false });
        g.clip = @intCast(c.clips.items.len);
    }
    const grp = c.d.resolve(sd.get("Group") orelse Object.null);
    if (as_group and grp == .dict and c.d.resolve(grp.dict.get("S") orelse Object.null).isName("Transparency")) {
        const flag = struct {
            fn of(d: *Document, gd: Dict, key: []const u8) bool {
                const v = d.resolve(gd.get(key) orelse Object.null);
                return v == .boolean and v.boolean;
            }
        }.of;
        g.group = try addGroup(c, .{
            .kind = .transparency,
            .parent = gs.group,
            .isolated = flag(c.d, grp.dict, "I"),
            .knockout = flag(c.d, grp.dict, "K"),
            .alpha = gs.fill_alpha,
            .blend = gs.blend,
            .smask = gs.smask,
        });
        g.fill_alpha = 1;
        g.stroke_alpha = 1;
        g.blend = 0;
        g.smask = 0;
    }
    const fr = c.d.resolve(sd.get("Resources") orelse Object.null);
    try c.forms.append(c.a, if (fo == .ref) fo.ref.num else std.math.maxInt(u32));
    defer _ = c.forms.pop();
    try run(c, data, if (fr == .dict) fr.dict else res, g, depth + 1);
}

/// The glyphs of a string, and the advance of each (9.4.4).
fn show(c: *Ctx, gs: *Gs, tm: *M, s: []const u8) Error!void {
    const f = gs.font orelse return;
    var i: usize = 0;
    while (i < s.len) {
        const g = f.next(s[i..]);
        i += g.len;
        const trm = mul(.{ gs.size * gs.th, 0, 0, gs.size, 0, gs.rise }, mul(tm.*, gs.ctm));
        if (gs.mode != 3 and gs.mode != 7 and finite(trm)) {
            var utf: std.ArrayList(u8) = .empty;
            for (g.text) |cp| {
                var b: [4]u8 = undefined;
                const len = std.unicode.utf8Encode(cp, &b) catch continue;
                try utf.appendSlice(c.a, b[0..len]);
            }
            const paint: Paint = if (gs.mode == 1 or gs.mode == 5)
                .{ .rgb = gs.stroke, .alpha = gs.stroke_alpha, .blend = gs.blend }
            else
                .{ .rgb = gs.fill, .alpha = gs.fill_alpha, .blend = gs.blend };
            const path = try glyphPath(c, f, g, trm);
            c.segs += path.len;
            if (c.segs > max_segs) return error.TooLarge;
            try add(c, .{ .glyph = .{ .code = g.code, .text = utf.items, .font = f.name, .font_ref = gs.font_ref, .matrix = trm, .mode = gs.mode, .path = path } }, paint, gs.clip);
        }
        if (f.vertical) {
            tm.* = mul(.{ 1, 0, 0, 1, 0, -(gs.size + gs.tc + (if (g.space) gs.tw else 0)) }, tm.*);
        } else {
            const tx = (g.width * gs.size + gs.tc + (if (g.space) gs.tw else 0)) * gs.th;
            tm.* = mul(.{ 1, 0, 0, 1, tx, 0 }, tm.*);
        }
    }
}

/// The outline of a glyph from the program of its font, loaded once.
fn glyphPath(c: *Ctx, f: *fonts.Font, g: fonts.Glyph, trm: M) Error![]const Seg {
    if (!f.prog_tried) {
        f.prog_tried = true;
        if (f.dict) |fd| f.prog = glyph.load(c.d, c.a, fd);
    }
    const p = f.prog orelse return &.{};
    const simple = f.kind != .type0 and g.code < 256;
    const uni: u21 = if (simple and f.uni[g.code].len > 0) f.uni[g.code][0] else if (g.text.len == 1) g.text[0] else 0;
    const before = p.ops;
    const path = glyph.outline(p, c.a, .{
        .code = g.code,
        .cid = g.cid,
        .type0 = f.kind == .type0,
        .name = if (simple) f.names[g.code] else "",
        .uni = uni,
        .builtin = f.builtin,
        .symbolic = f.symbolic,
    }, trm);
    const ops = p.ops - before;
    c.meter.used += ops;
    if (ops > c.meter.left) return error.Limit;
    c.meter.left -= ops;
    return path;
}

fn pageContent(d: *Document, a: std.mem.Allocator, pd: Dict) Error![]const u8 {
    const co = d.resolve(pd.get("Contents") orelse return "");
    switch (co) {
        .stream => |s| return d.streamDataIn(a, s) catch "",
        .array => |arr| {
            var out: std.ArrayList(u8) = .empty;
            for (arr) |part| {
                const p = d.resolve(part);
                if (p != .stream) continue;
                const data = d.streamDataIn(a, p.stream) catch continue;
                if (out.items.len + data.len > d.opts.max_stream) return error.TooLarge;
                try out.appendSlice(a, data);
                try out.append(a, '\n');
            }
            return out.items;
        },
        else => return "",
    }
}

/// The normal appearance of each annotation that a viewer shows, as a
/// form on its `/Rect` (12.5.5).
fn annotations(c: *Ctx, pd: Dict) Error!void {
    const ao = c.d.resolve(pd.get("Annots") orelse return);
    if (ao != .array) return;
    for (ao.array) |aref| {
        const an = c.d.resolve(aref);
        if (an != .dict) continue;
        const ad = an.dict;
        const sub = c.d.resolve(ad.get("Subtype") orelse Object.null);
        if (sub.isName("Popup")) continue;
        const flags = c.d.resolve(ad.get("F") orelse Object.null).integer() orelse 0;
        // Invisible, hidden, or no view.
        if (flags & (1 | 2 | 32) != 0) continue;
        if (ad.get("OC")) |oc| if (!c.oc.visible(c.d, oc)) continue;
        const ap = c.d.resolve(ad.get("AP") orelse continue);
        if (ap != .dict) continue;
        // The appearance, by its reference when it has one, so that a
        // loop of forms stops.
        var nref = ap.dict.get("N") orelse continue;
        var nobj = c.d.resolve(nref);
        if (nobj == .dict) {
            const as = c.d.resolve(ad.get("AS") orelse continue);
            if (as != .name) continue;
            nref = nobj.dict.get(as.name) orelse continue;
            nobj = c.d.resolve(nref);
        }
        if (nobj != .stream) continue;
        const ro = c.d.resolve(ad.get("Rect") orelse continue);
        if (ro != .array or ro.array.len != 4) continue;
        var rect: [4]f64 = undefined;
        for (ro.array, &rect) |v, *o| o.* = c.d.resolve(v).number() orelse 0;
        const bo = c.d.resolve(nobj.stream.dict.get("BBox") orelse continue);
        if (bo != .array or bo.array.len != 4) continue;
        var bb: [4]f64 = undefined;
        for (bo.array, &bb) |v, *o| o.* = c.d.resolve(v).number() orelse 0;
        var fm: M = identity;
        const mo = c.d.resolve(nobj.stream.dict.get("Matrix") orelse Object.null);
        if (mo == .array and mo.array.len == 6) for (mo.array, &fm) |v, *o| {
            o.* = c.d.resolve(v).number() orelse 0;
        };
        // The box of the form, through its matrix, maps on the rect
        // (12.5.5, algorithm 8.1).
        const pts = [4][2]f64{ apply(fm, bb[0], bb[1]), apply(fm, bb[2], bb[1]), apply(fm, bb[0], bb[3]), apply(fm, bb[2], bb[3]) };
        var t: [4]f64 = .{ pts[0][0], pts[0][1], pts[0][0], pts[0][1] };
        for (pts[1..]) |p| {
            t[0] = @min(t[0], p[0]);
            t[1] = @min(t[1], p[1]);
            t[2] = @max(t[2], p[0]);
            t[3] = @max(t[3], p[1]);
        }
        const tw = t[2] - t[0];
        const th = t[3] - t[1];
        if (tw == 0 or th == 0) continue;
        const sx = (rect[2] - rect[0]) / tw;
        const sy = (rect[3] - rect[1]) / th;
        const a: M = .{ sx, 0, 0, sy, rect[0] - t[0] * sx, rect[1] - t[1] * sy };
        if (!finite(a)) continue;
        try xobjectOf(c, null, .{ .ctm = a }, nref, 0, true);
    }
}

/// The display list of page `index` (from 0). With `annots`, the
/// appearances of the annotations come after the content.
pub fn page(d: *Document, a: std.mem.Allocator, index: usize, cache: *std.AutoHashMapUnmanaged(u32, *fonts.Font), annots: bool) PageError!List {
    var meter: Meter = .{};
    return pageMetered(d, a, index, cache, annots, &meter) catch |e| switch (e) {
        error.Limit => unreachable, // The meter has no end.
        else => |x| x,
    };
}

/// `page` with a limit for the work of the glyphs. `meter.used` is right
/// after an error too.
pub fn pageMetered(d: *Document, a: std.mem.Allocator, index: usize, cache: *std.AutoHashMapUnmanaged(u32, *fonts.Font), annots: bool, meter: *Meter) Error!List {
    const pages = d.pageList() catch return .{ .items = &.{}, .clips = &.{} };
    if (index >= pages.len) return .{ .items = &.{}, .clips = &.{} };
    const p = pages[index];
    var c: Ctx = .{ .d = d, .a = a, .font_cache = cache, .oc = try optional.Config.load(d, a), .meter = meter };
    const data = try pageContent(d, a, p.dict);
    const ro = if (p.resources) |r| d.resolve(r) else Object.null;
    try run(&c, data, if (ro == .dict) ro.dict else null, .{}, 0);
    if (annots) try annotations(&c, p.dict);
    return .{ .items = c.items.items, .clips = c.clips.items, .groups = c.groups.items };
}

const testing = std.testing;

fn testPdf(a: std.mem.Allocator, body: []const u8) ![]u8 {
    var b: std.ArrayList(u8) = .empty;
    try b.appendSlice(a, "%PDF-1.7\n");
    var offs: [8]usize = undefined;
    offs[1] = b.items.len;
    try b.appendSlice(a, "1 0 obj << /Type /Catalog /Pages 2 0 R >> endobj\n");
    offs[2] = b.items.len;
    try b.appendSlice(a, "2 0 obj << /Type /Pages /Kids [3 0 R] /Count 1 >> endobj\n");
    offs[3] = b.items.len;
    try b.appendSlice(a, "3 0 obj << /Type /Page /Parent 2 0 R /MediaBox [0 0 300 300] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> /XObject << /X1 6 0 R /Im 7 0 R >> /ExtGState << /G1 << /ca 0.5 /CA 0.25 /BM /Multiply /LW 4 >> >> /ColorSpace << /CS0 [/Indexed /DeviceRGB 2 <ff000000ff000000ff>] /CS1 [/Separation /Spot /DeviceCMYK 0 0 R] >> >> >> endobj\n");
    offs[4] = b.items.len;
    try b.print(a, "4 0 obj << /Length {d} >> stream\n{s}\nendstream endobj\n", .{ body.len, body });
    offs[5] = b.items.len;
    try b.appendSlice(a, "5 0 obj << /Type /Font /Subtype /Type1 /BaseFont /Helvetica >> endobj\n");
    offs[6] = b.items.len;
    const form_src = "BT /F1 10 Tf 0 0 Td (ab) Tj ET";
    try b.print(a, "6 0 obj << /Type /XObject /Subtype /Form /BBox [0 0 100 100] /Matrix [1 0 0 1 50 50] /Length {d} >> stream\n{s}\nendstream endobj\n", .{ form_src.len, form_src });
    offs[7] = b.items.len;
    try b.appendSlice(a, "7 0 obj << /Type /XObject /Subtype /Image /Width 4 /Height 2 /ColorSpace /DeviceGray /BitsPerComponent 8 /Length 8 >> stream\n01234567\nendstream endobj\n");
    const xref = b.items.len;
    try b.appendSlice(a, "xref\n0 8\n0000000000 65535 f \n");
    for (1..8) |i| try b.print(a, "{d:0>10} 00000 n \n", .{offs[i]});
    try b.print(a, "trailer << /Size 8 /Root 1 0 R >>\nstartxref\n{d}\n%%EOF\n", .{xref});
    return b.items;
}

fn listOf(a: std.mem.Allocator, body: []const u8) !struct { d: *Document, l: List } {
    const d = try Document.open(testing.allocator, try testPdf(a, body), .{});
    var cache: std.AutoHashMapUnmanaged(u32, *fonts.Font) = .empty;
    return .{ .d = d, .l = try page(d, d.arena(), 0, &cache, true) };
}

test "fills, strokes, the matrix, and the width of a stroke" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const r = try listOf(arena.allocator(), "1 0 0 rg 10 10 m 20 10 l 20 20 l h f 2 0 0 2 0 0 cm 0 0 1 RG 3 w 1 J 2 j [2 1] 0 d 5 5 10 10 re S");
    defer r.d.deinit();
    try testing.expectEqual(@as(usize, 2), r.l.items.len);
    const f = r.l.items[0];
    try testing.expectEqual([3]f32{ 1, 0, 0 }, f.paint.rgb);
    try testing.expectEqual(@as(usize, 4), f.kind.fill.path.len);
    try testing.expectEqual([2]f64{ 20, 20 }, f.kind.fill.path[2].line);
    const s = r.l.items[1].kind.stroke;
    try testing.expectEqual([2]f64{ 10, 10 }, s.path[0].move);
    try testing.expectEqual([2]f64{ 30, 30 }, s.path[2].line);
    try testing.expectEqual(@as(f64, 6), s.style.width);
    try testing.expectEqual(Cap.round, s.style.cap);
    try testing.expectEqual(Join.bevel, s.style.join);
    try testing.expectEqualSlices(f64, &.{ 4, 2 }, s.style.dash);
}

test "clips nest and end at Q, and a form clips to its box" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const r = try listOf(arena.allocator(), "q 0 0 50 50 re W n q 10 10 m 40 10 l 40 40 l h W* n 0 0 100 100 re f Q 0 0 1 1 re f Q 0 0 2 2 re f /X1 Do");
    defer r.d.deinit();
    try testing.expectEqual(@as(usize, 3), r.l.clips.len);
    try testing.expectEqual(@as(u32, 0), r.l.clips[0].parent);
    try testing.expectEqual(@as(u32, 1), r.l.clips[1].parent);
    try testing.expect(r.l.clips[1].evenodd);
    try testing.expectEqual(@as(u32, 2), r.l.items[0].clip);
    try testing.expectEqual(@as(u32, 1), r.l.items[1].clip);
    try testing.expectEqual(@as(u32, 0), r.l.items[2].clip);
    // The form: its box at 50 50, and its two glyphs in it.
    try testing.expectEqual([2]f64{ 150, 150 }, r.l.clips[2].path[2].line);
    try testing.expectEqual(@as(usize, 5), r.l.items.len);
    const g = r.l.items[3];
    try testing.expectEqual(@as(u32, 3), g.clip);
    try testing.expectEqualStrings("a", g.kind.glyph.text);
    try testing.expectEqualStrings("Helvetica", g.kind.glyph.font);
    try testing.expectEqual(M{ 10, 0, 0, 10, 50, 50 }, g.kind.glyph.matrix);
    // b comes after a: the width of a in Helvetica is 0.556.
    try testing.expectApproxEqAbs(@as(f64, 55.56), r.l.items[4].kind.glyph.matrix[4], 1e-9);
}

test "colors of each space, ExtGState, and images" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const r = try listOf(arena.allocator(), "0 0 0 1 k 0 0 1 1 re f /CS0 cs 2 sc 0 0 1 1 re f /CS1 cs 0.25 scn 0 0 1 1 re f /G1 gs 0 0 1 1 re B q 10 0 0 20 5 5 cm /Im Do Q BI /W 2 /H 3 /IM true ID \x00\x00\x00 EI");
    defer r.d.deinit();
    const it = r.l.items;
    try testing.expectEqual([3]f32{ 0, 0, 0 }, it[0].paint.rgb);
    try testing.expectEqual([3]f32{ 0, 0, 1 }, it[1].paint.rgb);
    try testing.expectEqual([3]f32{ 0.75, 0.75, 0.75 }, it[2].paint.rgb);
    try testing.expectEqual(@as(f32, 0.5), it[3].paint.alpha);
    try testing.expectEqual(@as(f32, 0.25), it[4].paint.alpha);
    try testing.expectEqualStrings("Multiply", blend_modes[it[3].paint.blend]);
    try testing.expectEqual(@as(f64, 4), it[4].kind.stroke.style.width);
    const im = it[5].kind.image;
    try testing.expectEqual(M{ 10, 0, 0, 20, 5, 5 }, im.matrix);
    try testing.expectEqual(@as(u32, 4), im.width);
    try testing.expectEqual(@as(u32, 7), im.ref.?.num);
    try testing.expect(it[6].kind.image.mask);
    try testing.expect(it[6].kind.image.ref == null);
}

test "damaged content gives items or none, and no crash" {
    for ([_][]const u8{ "", "f S B n W", "0 0 m 1e308 1e308 l 1e308 0 0 1e308 0 0 cm 0 0 1 1 re f", "/X1 Do /X1 Do q q q Q Q Q Q Q", "/CS9 cs 1 2 3 4 5 6 sc /CS0 cs -5 sc 99 sc f", "/G9 gs [1 -1] 0 d [0 0] 0 d 1e9 w -1 J 9 j 0 M", "BT /F1 12 Tf 7 Tr (x) Tj 3 Tr (y) Tj ET", "BI /W -5 /H 1e20 ID x EI" }) |body| {
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const r = try listOf(arena.allocator(), body);
        r.d.deinit();
    }
}

/// A PDF of the objects 1 to n, with a stream for each object that has
/// data.
/// One object of a file of `pdfOf`: a dictionary, or a stream with data.
const TestObj = struct { dict: []const u8, data: ?[]const u8 = null };

fn pdfOf(a: std.mem.Allocator, objs: []const TestObj) ![]u8 {
    var b: std.ArrayList(u8) = .empty;
    try b.appendSlice(a, "%PDF-1.7\n");
    const offs = try a.alloc(usize, objs.len);
    for (objs, 0..) |o, i| {
        offs[i] = b.items.len;
        if (o.data) |data| {
            try b.print(a, "{d} 0 obj << {s} /Length {d} >> stream\n", .{ i + 1, o.dict, data.len });
            try b.appendSlice(a, data);
            try b.appendSlice(a, "\nendstream endobj\n");
        } else try b.print(a, "{d} 0 obj {s} endobj\n", .{ i + 1, o.dict });
    }
    const xref = b.items.len;
    try b.print(a, "xref\n0 {d}\n0000000000 65535 f \n", .{objs.len + 1});
    for (offs) |o| try b.print(a, "{d:0>10} 00000 n \n", .{o});
    try b.print(a, "trailer << /Size {d} /Root 1 0 R >>\nstartxref\n{d}\n%%EOF\n", .{ objs.len + 1, xref });
    return b.items;
}

test "the outlines of glyphs of TrueType, CFF, and Type 1 programs (#1993)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const body = "BT /F1 10 Tf 100 200 Td (A) Tj /F2 10 Tf (A) Tj /F3 10 Tf (A) Tj /F4 10 Tf (A) Tj ET";
    const data = try pdfOf(a, &.{
        .{ .dict = "<< /Type /Catalog /Pages 2 0 R >>" },
        .{ .dict = "<< /Type /Pages /Kids [3 0 R] /Count 1 >>" },
        .{ .dict = "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 300] /Contents 4 0 R /Resources << /Font << /F1 5 0 R /F2 7 0 R /F3 9 0 R /F4 11 0 R >> >> >>" },
        .{ .dict = "", .data = body },
        .{ .dict = "<< /Type /Font /Subtype /TrueType /BaseFont /T /FontDescriptor 6 0 R >>" },
        .{ .dict = "<< /Type /FontDescriptor /Flags 4 /FontFile2 13 0 R >>" },
        .{ .dict = "<< /Type /Font /Subtype /Type1 /BaseFont /C /Encoding << /Differences [65 /A] >> /FontDescriptor 8 0 R >>" },
        .{ .dict = "<< /Type /FontDescriptor /Flags 32 /FontFile3 14 0 R >>" },
        .{ .dict = "<< /Type /Font /Subtype /Type1 /BaseFont /P /FontDescriptor 10 0 R >>" },
        .{ .dict = "<< /Type /FontDescriptor /Flags 4 /FontFile 15 0 R >>" },
        .{ .dict = "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>" },
        .{ .dict = "null" },
        .{ .dict = "", .data = try glyph.testTrueType(a) },
        .{ .dict = "/Subtype /Type1C", .data = try @import("cff.zig").testCff(a) },
        .{ .dict = "", .data = try @import("type1.zig").testType1(a) },
    });
    const d = try Document.open(testing.allocator, data, .{});
    defer d.deinit();
    var cache: std.AutoHashMapUnmanaged(u32, *fonts.Font) = .empty;
    const l = try page(d, d.arena(), 0, &cache, false);
    try testing.expectEqual(@as(usize, 4), l.items.len);
    // TrueType: the (3,0) cmap, 1000 units to the em, size 10.
    const tt = l.items[0].kind.glyph.path;
    try testing.expectEqual(@as(usize, 5), tt.len);
    try testing.expectEqual([2]f64{ 100, 200 }, tt[0].move);
    try testing.expectEqual([2]f64{ 105, 200 }, tt[1].line);
    // CFF: the name of /Differences.
    const c = l.items[1].kind.glyph.path;
    try testing.expectEqual(@as(usize, 5), c.len);
    try testing.expectEqual([2]f64{ 101, 200 }, c[1].line);
    // Type 1: the encoding of the program and its FontMatrix of 0.002.
    const t1 = l.items[2].kind.glyph.path;
    try testing.expectEqual(@as(usize, 4), t1.len);
    try testing.expectEqual([2]f64{ 101, 200 }, t1[0].move);
    try testing.expectEqual([2]f64{ 103, 202 }, t1[2].line);
    // No program: no outline.
    try testing.expectEqual(@as(usize, 0), l.items[3].kind.glyph.path.len);
}

/// A PDF with one page that shows glyph 1 of a CFF font `shows` times. The
/// charstring calls a subroutine `calls` times, 6 operators for each.
pub fn testHeavyFontPdf(a: std.mem.Allocator, shows: usize, calls: usize) ![]u8 {
    var cs: std.ArrayList(u8) = .empty;
    try cs.appendSlice(a, &.{ 139, 139, 21 });
    for (0..calls) |_| try cs.appendSlice(a, &.{ 139 - 107, 10 });
    try cs.append(a, 14);
    const text = try a.alloc(u8, shows);
    @memset(text, 'A');
    return pdfOf(a, &.{
        .{ .dict = "<< /Type /Catalog /Pages 2 0 R >>" },
        .{ .dict = "<< /Type /Pages /Kids [3 0 R] /Count 1 >>" },
        .{ .dict = "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 300] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>" },
        .{ .dict = "", .data = try std.fmt.allocPrint(a, "BT /F1 10 Tf 10 10 Td ({s}) Tj ET", .{text}) },
        .{ .dict = "<< /Type /Font /Subtype /Type1 /BaseFont /C /Encoding << /Differences [65 /A] >> /FontDescriptor 6 0 R >>" },
        .{ .dict = "<< /Type /FontDescriptor /Flags 32 /FontFile3 7 0 R >>" },
        .{ .dict = "/Subtype /Type1C", .data = try @import("cff.zig").testCffOf(a, cs.items) },
    });
}

test "the outline programs of the fonts count as work, once for each glyph (#2587)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var used: [2]u64 = undefined;
    for ([_]usize{ 1, 500 }, &used) |shows, *u| {
        const d = try Document.open(testing.allocator, try testHeavyFontPdf(a, shows, 5000), .{});
        defer d.deinit();
        var cache: std.AutoHashMapUnmanaged(u32, *fonts.Font) = .empty;
        var m: Meter = .{};
        const l = try pageMetered(d, d.arena(), 0, &cache, false, &m);
        try testing.expectEqual(shows, l.items.len);
        // A move, a line for each call, and the close.
        try testing.expectEqual(@as(usize, 5002), l.items[shows - 1].kind.glyph.path.len);
        u.* = m.used;
        // A limit below the work ends the page.
        var small: Meter = .{ .left = m.used - 1 };
        var cache2: std.AutoHashMapUnmanaged(u32, *fonts.Font) = .empty;
        try testing.expectError(error.Limit, pageMetered(d, d.arena(), 0, &cache2, false, &small));
    }
    try testing.expectEqual(@as(u64, 5000 * 6 + 4), used[0]);
    try testing.expectEqual(used[0], used[1]);
}

test "sh, a fill with a shading pattern, and a tint transform (#1993)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const body = "q 2 0 0 2 0 0 cm /Sh1 sh Q /Pattern cs /P1 scn 0 0 50 50 re f /CS1 cs 0.5 scn 0 0 10 10 re f";
    const red_blue = "<< /FunctionType 2 /Domain [0 1] /C0 [1 0 0] /C1 [0 0 1] /N 1 >>";
    const data = try pdfOf(a, &.{
        .{ .dict = "<< /Type /Catalog /Pages 2 0 R >>" },
        .{ .dict = "<< /Type /Pages /Kids [3 0 R] /Count 1 >>" },
        .{ .dict = "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 300] /Contents 4 0 R /Resources << /Shading << /Sh1 5 0 R >> /Pattern << /P1 << /PatternType 2 /Shading 5 0 R /Matrix [1 0 0 1 10 0] >> >> /ColorSpace << /CS1 [/Separation /Spot /DeviceRGB << /FunctionType 2 /Domain [0 1] /C0 [1 1 1] /C1 [0 1 0] /N 1 >>] >> >> >>" },
        .{ .dict = "", .data = body },
        .{ .dict = try std.fmt.allocPrint(a, "<< /ShadingType 2 /ColorSpace /DeviceRGB /Coords [0 0 100 0] /Extend [true false] /Function {s} >>", .{red_blue}) },
    });
    const d = try Document.open(testing.allocator, data, .{});
    defer d.deinit();
    var cache: std.AutoHashMapUnmanaged(u32, *fonts.Font) = .empty;
    const l = try page(d, d.arena(), 0, &cache, false);
    try testing.expectEqual(@as(usize, 3), l.items.len);
    const s0 = l.items[0].kind.shading;
    try testing.expectEqual(shading.Kind.axial, s0.kind);
    try testing.expectEqual(M{ 2, 0, 0, 2, 0, 0 }, s0.matrix);
    try testing.expectEqual([2]bool{ true, false }, s0.extend);
    try testing.expectEqual(@as(usize, 2), s0.stops.len);
    try testing.expectEqual([3]f32{ 1, 0, 0 }, s0.stops[0].rgb);
    try testing.expectEqual(@as(u32, 0), l.items[0].clip);
    // The pattern: a clip of the square, and the shading in it.
    try testing.expectEqual(@as(usize, 1), l.clips.len);
    try testing.expectEqual(@as(u32, 1), l.items[1].clip);
    try testing.expectEqual(M{ 1, 0, 0, 1, 10, 0 }, l.items[1].kind.shading.matrix);
    // Separation: the tint 0.5 halfway from white to green.
    try testing.expectEqual([3]f32{ 0.5, 1, 0.5 }, l.items[2].paint.rgb);
}

test "soft masks, transparency groups, and tiling patterns (#1993)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const body = "/GS1 gs 0 0 10 10 re f /Pattern cs /T1 scn 0 0 50 50 re f /CS2 cs 0 0 1 /T2 scn 0 0 20 20 re f 0 g q /GS2 gs /Fx Do Q /GS1 gs 0 0 1 1 re f /CS2 cs 0 0 1 /T2 scn 0 0 3 3 re f";
    const data = try pdfOf(a, &.{
        .{ .dict = "<< /Type /Catalog /Pages 2 0 R >>" },
        .{ .dict = "<< /Type /Pages /Kids [3 0 R] /Count 1 >>" },
        .{ .dict = "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 300] /Contents 4 0 R /Resources << /ExtGState << /GS1 << /SMask << /S /Luminosity /G 5 0 R /BC [0.5] >> >> /GS2 << /ca 0.5 /BM /Multiply /SMask /None >> >> /Pattern << /T1 6 0 R /T2 7 0 R >> /ColorSpace << /CS2 [/Pattern /DeviceRGB] >> /XObject << /Fx 8 0 R >> >> >>" },
        .{ .dict = "", .data = body },
        .{ .dict = "/Type /XObject /Subtype /Form /BBox [0 0 100 100] /Group << /S /Transparency /CS /DeviceGray >>", .data = "1 g 0 0 100 100 re f" },
        .{ .dict = "/PatternType 1 /PaintType 1 /TilingType 1 /BBox [0 0 10 10] /XStep 10 /YStep 12 /Matrix [2 0 0 2 0 0] /Resources << >>", .data = "1 0 0 rg 0 0 5 5 re f" },
        .{ .dict = "/PatternType 1 /PaintType 2 /TilingType 1 /BBox [0 0 10 10] /XStep 10 /YStep 10 /Resources << >>", .data = "1 0 0 rg 0 0 5 5 re f" },
        .{ .dict = "/Type /XObject /Subtype /Form /BBox [0 0 50 50] /Group << /S /Transparency /I true >>", .data = "0 0 10 10 re f" },
    });
    const d = try Document.open(testing.allocator, data, .{});
    defer d.deinit();
    var cache: std.AutoHashMapUnmanaged(u32, *fonts.Font) = .empty;
    const l = try page(d, d.arena(), 0, &cache, false);
    try testing.expectEqual(@as(usize, 9), l.items.len);
    try testing.expectEqual(@as(usize, 4), l.groups.len);
    // The mask: its own group with the white square, and the fill after it.
    try testing.expectEqual(GroupKind.luminosity, l.groups[0].kind);
    try testing.expectEqual([3]f32{ 0.5, 0.5, 0.5 }, l.groups[0].backdrop);
    try testing.expectEqual(@as(u32, 1), l.items[0].group);
    try testing.expectEqual(@as(u32, 0), l.clips[l.items[0].clip - 1].parent);
    try testing.expectEqual(@as(u32, 0), l.items[1].group);
    try testing.expectEqual(@as(u32, 1), l.items[1].smask);
    // A colored cell keeps its red; the pattern fill names it.
    try testing.expectEqual(GroupKind.tiling, l.groups[1].kind);
    try testing.expectEqual(M{ 2, 0, 0, 2, 0, 0 }, l.groups[1].matrix);
    try testing.expectEqual(@as(f64, 12), l.groups[1].ystep);
    try testing.expectEqual(@as(u32, 2), l.items[2].group);
    try testing.expectEqual([3]f32{ 1, 0, 0 }, l.items[2].paint.rgb);
    try testing.expectEqual(@as(u32, 0), l.items[2].smask);
    try testing.expectEqual(@as(u32, 2), l.items[3].kind.pattern);
    try testing.expectEqual(@as(u32, 1), l.items[3].smask);
    // An uncolored cell paints with the color of scn.
    try testing.expectEqual([3]f32{ 0, 0, 1 }, l.items[4].paint.rgb);
    try testing.expectEqual(@as(u32, 3), l.items[5].kind.pattern);
    // The group: the opacity and the blend mode of the Do, and none inside.
    const g = l.groups[3];
    try testing.expectEqual(GroupKind.transparency, g.kind);
    try testing.expect(g.isolated and !g.knockout);
    try testing.expectEqual(@as(f32, 0.5), g.alpha);
    try testing.expectEqual(@as(u8, 1), g.blend);
    try testing.expectEqual(@as(u32, 4), l.items[6].group);
    try testing.expectEqual(@as(f32, 1), l.items[6].paint.alpha);
    try testing.expectEqual(@as(u8, 0), l.items[6].paint.blend);
    // The same mask again is the same group, and the same uncolored
    // pattern with the same color is the same cell.
    try testing.expectEqual(@as(u32, 1), l.items[7].smask);
    try testing.expectEqual(@as(u32, 3), l.items[8].kind.pattern);
}

test "a visibility expression of shared references ends in its budget (#1993)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // Objects 7 to 26 are each [/And] of 100 references to the next one,
    // and the last one names the group that is off: 100^20 steps in full.
    var objs: std.ArrayList(TestObj) = .empty;
    try objs.appendSlice(a, &.{
        .{ .dict = "<< /Type /Catalog /Pages 2 0 R /OCProperties << /OCGs [5 0 R] /D << /OFF [5 0 R] >> >> >>" },
        .{ .dict = "<< /Type /Pages /Kids [3 0 R] /Count 1 >>" },
        .{ .dict = "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 300] /Contents 4 0 R /Resources << /Properties << /M 6 0 R >> >> >>" },
        .{ .dict = "", .data = "/OC /M BDC 0 0 1 1 re f EMC" },
        .{ .dict = "<< /Type /OCG /Name (off) >>" },
        .{ .dict = "<< /Type /OCMD /OCGs 5 0 R /VE 7 0 R >>" },
    });
    for (7..27) |k| {
        var b: std.ArrayList(u8) = .empty;
        try b.appendSlice(a, "[/And");
        const next = if (k == 26) 5 else k + 1;
        for (0..100) |_| try b.print(a, " {d} 0 R", .{next});
        try b.append(a, ']');
        try objs.append(a, .{ .dict = b.items });
    }
    const data = try pdfOf(a, objs.items);
    const d = try Document.open(testing.allocator, data, .{});
    defer d.deinit();
    var cache: std.AutoHashMapUnmanaged(u32, *fonts.Font) = .empty;
    const l = try page(d, d.arena(), 0, &cache, false);
    // Past the budget the content is visible.
    try testing.expectEqual(@as(usize, 1), l.items.len);
}

test "optional content of the default configuration (#1993)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const body = "/OC /A BDC 0 0 1 1 re f EMC /OC /B BDC 0 0 2 2 re f /OC /A BDC 0 0 3 3 re f EMC EMC /OC /M BDC 0 0 4 4 re f EMC /OC /V BDC 0 0 5 5 re f EMC /Fo Do /Span BMC 0 0 6 6 re f EMC /OC /B BDC /GS1 gs EMC /GS1 gs 0 0 8 8 re f /OC /B BDC";
    const data = try pdfOf(a, &.{
        .{ .dict = "<< /Type /Catalog /Pages 2 0 R /OCProperties << /OCGs [5 0 R 6 0 R] /D << /OFF [6 0 R] >> >> >>" },
        .{ .dict = "<< /Type /Pages /Kids [3 0 R] /Count 1 >>" },
        .{ .dict = "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 300] /Contents 4 0 R /Resources << /Properties << /A 5 0 R /B 6 0 R /M 7 0 R /V 8 0 R >> /XObject << /Fo 9 0 R >> /ExtGState << /GS1 << /SMask << /S /Alpha /G 10 0 R >> >> >> >> >>" },
        .{ .dict = "", .data = body },
        .{ .dict = "<< /Type /OCG /Name (on) >>" },
        .{ .dict = "<< /Type /OCG /Name (off) >>" },
        .{ .dict = "<< /Type /OCMD /OCGs [5 0 R 6 0 R] /P /AllOn >>" },
        .{ .dict = "<< /Type /OCMD /OCGs 6 0 R /VE [/Or 6 0 R [/Not 6 0 R]] >>" },
        .{ .dict = "/Type /XObject /Subtype /Form /BBox [0 0 50 50] /OC 6 0 R", .data = "0 0 7 7 re f" },
        .{ .dict = "/Type /XObject /Subtype /Form /BBox [0 0 50 50]", .data = "0 0 9 9 re f" },
    });
    const d = try Document.open(testing.allocator, data, .{});
    defer d.deinit();
    var cache: std.AutoHashMapUnmanaged(u32, *fonts.Font) = .empty;
    const l = try page(d, d.arena(), 0, &cache, false);
    // The group on, the expression on, and plain marked content show;
    // the group off, what it holds, AllOn of on and off, and the form of
    // the group off do not.
    // A mask made in hidden content keeps its square for its use after it.
    try testing.expectEqual(@as(usize, 5), l.items.len);
    const want = [_]f64{ 1, 5, 6, 9, 8 };
    for (l.items, want) |it, w| try testing.expectEqual(w, it.kind.fill.path[1].line[0]);
    try testing.expectEqual(@as(u32, 1), l.items[3].group);
    try testing.expectEqual(@as(u32, 1), l.items[4].smask);
}

test "imagePixels reads the gray samples of an image, and gives none for a font" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const r = try listOf(arena.allocator(), "q 10 0 0 20 5 5 cm /Im Do Q");
    defer r.d.deinit();
    const p = try imagePixels(r.d, arena.allocator(), r.l.items[0].kind.image.ref.?, .{ 1, 0, 0 });
    try testing.expectEqual(@as(u32, 4), p.rgba.width);
    try testing.expectEqual(@as(u32, 2), p.rgba.height);
    // The sample '0' is 0x30: 48 of 255 as gray, opaque.
    try testing.expectEqualSlices(u8, &.{ 48, 48, 48, 255 }, p.rgba.data[0..4]);
    try testing.expectEqualSlices(u8, &.{ 55, 55, 55, 255 }, p.rgba.data[28..32]);
    try testing.expectEqual(Pixels.none, try imagePixels(r.d, arena.allocator(), .{ .num = 5, .gen = 0 }, .{ 0, 0, 0 }));
}

test "numbers of a file outside their range give a default" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const big = "99999999999999999999";
    const data = try pdfOf(a, &.{
        .{ .dict = "<< /Type /Catalog /Pages 2 0 R /PageLabels << /Nums [-5 << /S /D /St 9223372036854775807 >>] >> >>" },
        .{ .dict = "<< /Type /Pages /Kids [3 0 R] /Count 1 >>" },
        .{ .dict = "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 300] /Contents 4 0 R /Annots [5 0 R] /Resources << /ColorSpace << /I [/Indexed [/DeviceN [/A /B /C /D /E] /DeviceRGB 7 0 R] 1 <00112233445566778899>] /P [/ICCBased 6 0 R] >> >> >>" },
        .{ .dict = "", .data = "/I cs 1 sc 0 0 1 1 re f /P cs 1 0 0 sc 0 0 1 1 re f" },
        .{ .dict = "<< /Subtype /Square /F " ++ big ++ " >>" },
        .{ .dict = "/N " ++ big, .data = "x" },
        .{ .dict = "null" },
        .{ .dict = "/Subtype /Image /Width 1 /Height 1 /ColorSpace /DeviceGray /BitsPerComponent " ++ big, .data = "x" },
        .{ .dict = "/Subtype /Image /Width 1 /Height 1 /ColorSpace /DeviceGray /BitsPerComponent -8", .data = "x" },
    });
    const d = try Document.open(testing.allocator, data, .{});
    defer d.deinit();
    var cache: std.AutoHashMapUnmanaged(u32, *fonts.Font) = .empty;
    const l = try page(d, d.arena(), 0, &cache, true);
    try testing.expectEqual(@as(usize, 2), l.items.len);
    // No tint transform: the largest of the 5 tints, 0x99, as gray.
    try testing.expectApproxEqAbs(@as(f32, 0.4), l.items[0].paint.rgb[0], 1e-6);
    try testing.expectEqual([3]f32{ 1, 0, 0 }, l.items[1].paint.rgb);
    for ([_]u32{ 8, 9 }) |n| try testing.expect(try imagePixels(d, a, .{ .num = n, .gen = 0 }, .{ 0, 0, 0 }) == .none);
    const label = (try @import("labels.zig").pageLabel(d, a, 0)).?;
    try testing.expectEqualStrings("9223372036854775807", label);
}
