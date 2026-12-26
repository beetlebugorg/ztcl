//! The outlines of the glyphs of a font from its font program (ISO
//! 32000-2, 9.9): TrueType (`FontFile2`, or an OpenType file with a
//! `glyf` table), CFF (`FontFile3` of `Type1C`, `CIDFontType0C`, or an
//! OpenType file with a `CFF ` table, in cff.zig), and Type 1
//! (`FontFile`, in type1.zig). A font with no program, such as one of the
//! 14 standard fonts, and a Type 3 font have no outline here.
//!
//! The glyph of a code (9.6.5, 9.6.6):
//!
//! - A CIDFontType2 maps the CID by `/CIDToGIDMap`: `Identity`, or a
//!   stream of two bytes for each CID.
//! - A CFF with CIDs maps the CID by its charset; another CFF of a Type 0
//!   font takes the CID as the glyph.
//! - A simple TrueType font uses the (3,1) cmap with the Unicode of the
//!   code when the font is not symbolic, else the (3,0) cmap with the
//!   code, 0xF000, 0xF100, and 0xF200 plus the code, else the (1,0) cmap
//!   with the code, else the code as the glyph.
//! - A simple Type 1 or CFF font takes the glyph by its name: the name of
//!   `/Differences`, else each name of the Adobe Glyph List for the
//!   Unicode of the encoding, then `uniXXXX`. A font with the encoding of
//!   its program takes the encoding of the program.
//!
//! A TrueType glyph is simple (contours of points on and off the curve)
//! or composite (other glyphs, each with a matrix), to 8 levels and 64
//! components, and to 1,024 components in all. The glyph space goes to the text space by 1/unitsPerEm.
//! Each read checks its offset, so a bad font gives no outline and never
//! a read outside its data.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const obj = @import("obj.zig");
const fontdata = @import("fontdata.zig");
const pen_mod = @import("pen.zig");
const cff = @import("cff.zig");
const type1 = @import("type1.zig");
const Document = @import("doc.zig").Document;
const Object = obj.Object;
const Dict = obj.Dict;
const Pen = pen_mod.Pen;
const Seg = pen_mod.Seg;
const M = pen_mod.M;
const Error = pen_mod.Error;

const max_points = 16384;
const max_depth = 8;
const max_components = 64;
/// The most components of one glyph over all its levels.
const max_parts = 1024;

pub fn be16(d: []const u8, o: usize) error{BadFont}!u16 {
    if (o > d.len or d.len - o < 2) return error.BadFont;
    return std.mem.readInt(u16, d[o..][0..2], .big);
}

pub fn be32(d: []const u8, o: usize) error{BadFont}!u32 {
    if (o > d.len or d.len - o < 4) return error.BadFont;
    return std.mem.readInt(u32, d[o..][0..4], .big);
}

fn be16s(d: []const u8, o: usize) error{BadFont}!i16 {
    return @bitCast(try be16(d, o));
}

fn mul(m: M, n: M) M {
    return .{
        m[0] * n[0] + m[1] * n[2],        m[0] * n[1] + m[1] * n[3],
        m[2] * n[0] + m[3] * n[2],        m[2] * n[1] + m[3] * n[3],
        m[4] * n[0] + m[5] * n[2] + n[4], m[4] * n[1] + m[5] * n[3] + n[5],
    };
}

/// A table of an sfnt (TrueType or OpenType) file.
pub fn table(data: []const u8, tag: *const [4]u8) ?[]const u8 {
    const n = be16(data, 4) catch return null;
    for (0..n) |i| {
        const r = 12 + 16 * i;
        if (r + 16 > data.len) return null;
        if (!std.mem.eql(u8, data[r..][0..4], tag)) continue;
        const off = be32(data, r + 8) catch return null;
        const len = be32(data, r + 12) catch return null;
        if (off > data.len or len > data.len - off) return null;
        return data[off..][0..len];
    }
    return null;
}

pub const TrueType = struct {
    upem: u16,
    long_loca: bool,
    glyphs: u32,
    loca: []const u8,
    glyf: []const u8,
    cmap31: ?[]const u8 = null,
    cmap30: ?[]const u8 = null,
    cmap10: ?[]const u8 = null,

    fn init(data: []const u8) ?TrueType {
        const head = table(data, "head") orelse return null;
        const maxp = table(data, "maxp") orelse return null;
        const loca = table(data, "loca") orelse return null;
        const glyf = table(data, "glyf") orelse return null;
        var t: TrueType = .{
            .upem = be16(head, 18) catch return null,
            .long_loca = (be16s(head, 50) catch return null) != 0,
            .glyphs = be16(maxp, 4) catch return null,
            .loca = loca,
            .glyf = glyf,
        };
        if (t.upem == 0) t.upem = 1000;
        if (table(data, "cmap")) |cm| {
            const n = be16(cm, 2) catch 0;
            for (0..n) |i| {
                const r = 4 + 8 * i;
                const pid = be16(cm, r) catch break;
                const eid = be16(cm, r + 2) catch break;
                const off = be32(cm, r + 4) catch break;
                if (off >= cm.len) continue;
                const sub = cm[off..];
                if (pid == 3 and (eid == 1 or eid == 10) and t.cmap31 == null) t.cmap31 = sub;
                if (pid == 3 and eid == 0) t.cmap30 = sub;
                if (pid == 1 and eid == 0) t.cmap10 = sub;
            }
        }
        return t;
    }

    fn glyphData(t: *const TrueType, gid: u32) ?[]const u8 {
        if (gid >= t.glyphs) return null;
        const a: u32, const b: u32 = if (t.long_loca)
            .{ be32(t.loca, gid * 4) catch return null, be32(t.loca, gid * 4 + 4) catch return null }
        else
            .{ @as(u32, be16(t.loca, gid * 2) catch return null) * 2, @as(u32, be16(t.loca, gid * 2 + 2) catch return null) * 2 };
        if (b <= a or b > t.glyf.len) return null;
        return t.glyf[a..b];
    }

    fn draw(t: *const TrueType, p: *Pen, gid: u32) Error!void {
        var left: u32 = max_parts;
        return t.drawPart(p, gid, 0, &left);
    }

    /// `left` is the count of components that the whole glyph can still
    /// draw: 64 empty ones in each of 8 levels make 2^48 calls.
    fn drawPart(t: *const TrueType, p: *Pen, gid: u32, depth: u8, left: *u32) Error!void {
        if (depth > max_depth) return error.BadFont;
        const g = t.glyphData(gid) orelse return;
        const nc = try be16s(g, 0);
        if (nc >= 0) return simple(p, g, @intCast(nc));
        var at: usize = 10;
        var count: usize = 0;
        const base = p.m;
        defer p.m = base;
        while (true) {
            count += 1;
            if (count > max_components or left.* == 0) return error.BadFont;
            left.* -= 1;
            p.ops += 1;
            const flags = try be16(g, at);
            const sub = try be16(g, at + 2);
            at += 4;
            var e: f64 = 0;
            var f: f64 = 0;
            if (flags & 1 != 0) {
                if (flags & 2 != 0) {
                    e = @floatFromInt(try be16s(g, at));
                    f = @floatFromInt(try be16s(g, at + 2));
                }
                at += 4;
            } else {
                if (at + 2 > g.len) return error.BadFont;
                if (flags & 2 != 0) {
                    e = @floatFromInt(@as(i8, @bitCast(g[at])));
                    f = @floatFromInt(@as(i8, @bitCast(g[at + 1])));
                }
                at += 2;
            }
            var cm: M = .{ 1, 0, 0, 1, e, f };
            if (flags & 8 != 0) {
                cm[0] = try f2dot14(g, at);
                cm[3] = cm[0];
                at += 2;
            } else if (flags & 0x40 != 0) {
                cm[0] = try f2dot14(g, at);
                cm[3] = try f2dot14(g, at + 2);
                at += 4;
            } else if (flags & 0x80 != 0) {
                cm[0] = try f2dot14(g, at);
                cm[1] = try f2dot14(g, at + 2);
                cm[2] = try f2dot14(g, at + 4);
                cm[3] = try f2dot14(g, at + 6);
                at += 8;
            }
            p.m = mul(cm, base);
            try t.drawPart(p, sub, depth + 1, left);
            if (flags & 0x20 == 0) break;
        }
    }

    /// The glyph of a character code by a cmap subtable of format 0, 4,
    /// 6, or 12, or 0.
    fn lookup(sub: []const u8, c: u32) u32 {
        return lookupIn(sub, c) catch 0;
    }

    fn lookupIn(sub: []const u8, c: u32) error{BadFont}!u32 {
        switch (try be16(sub, 0)) {
            0 => return if (c < 256 and 6 + c < sub.len) sub[6 + c] else 0,
            4 => {
                if (c > 0xFFFF) return 0;
                const segs = (try be16(sub, 6)) / 2;
                for (0..segs) |i| {
                    const end = try be16(sub, 14 + 2 * i);
                    if (end < c) continue;
                    const start = try be16(sub, 16 + 2 * segs + 2 * i);
                    if (start > c) return 0;
                    const delta = try be16(sub, 16 + 4 * segs + 2 * i);
                    const rpos = 16 + 6 * segs + 2 * i;
                    const ro = try be16(sub, rpos);
                    if (ro == 0) return (c +% delta) & 0xFFFF;
                    const g = try be16(sub, rpos + ro + 2 * (c - start));
                    return if (g == 0) 0 else (g +% delta) & 0xFFFF;
                }
                return 0;
            },
            6 => {
                const first = try be16(sub, 6);
                const n = try be16(sub, 8);
                if (c < first or c - first >= n) return 0;
                return try be16(sub, 10 + 2 * (c - first));
            },
            12 => {
                const n = try be32(sub, 12);
                var i: u32 = 0;
                while (i < n) : (i += 1) {
                    const r = 16 + 12 * @as(usize, i);
                    const s = try be32(sub, r);
                    const e = try be32(sub, r + 4);
                    if (c >= s and c <= e) return (try be32(sub, r + 8)) +% (c - s);
                }
                return 0;
            },
            else => return 0,
        }
    }
};

fn f2dot14(g: []const u8, at: usize) error{BadFont}!f64 {
    return @as(f64, @floatFromInt(try be16s(g, at))) / 16384.0;
}

const Pt = struct { x: f64, y: f64, on: bool };

fn simple(p: *Pen, g: []const u8, nc: usize) Error!void {
    if (nc == 0) return;
    const a = p.a;
    p.ops += nc;
    const ends = try a.alloc(u16, nc);
    var prev: i32 = -1;
    for (ends, 0..) |*e, i| {
        e.* = try be16(g, 10 + 2 * i);
        if (@as(i32, e.*) <= prev) return error.BadFont;
        prev = e.*;
    }
    const n = @as(usize, ends[nc - 1]) + 1;
    if (n > max_points) return error.BadFont;
    p.ops += n;
    var at = 10 + 2 * nc;
    at += 2 + @as(usize, try be16(g, at));
    const flags = try a.alloc(u8, n);
    var i: usize = 0;
    while (i < n) {
        if (at >= g.len) return error.BadFont;
        const fl = g[at];
        at += 1;
        flags[i] = fl;
        i += 1;
        if (fl & 8 != 0) {
            if (at >= g.len) return error.BadFont;
            var r = g[at];
            at += 1;
            while (r > 0 and i < n) : (r -= 1) {
                flags[i] = fl;
                i += 1;
            }
        }
    }
    const pts = try a.alloc(Pt, n);
    var v: i32 = 0;
    for (flags, pts) |fl, *pt| {
        if (fl & 2 != 0) {
            if (at >= g.len) return error.BadFont;
            const d: i32 = g[at];
            at += 1;
            v += if (fl & 0x10 != 0) d else -d;
        } else if (fl & 0x10 == 0) {
            v += try be16s(g, at);
            at += 2;
        }
        pt.x = @floatFromInt(v);
        pt.on = fl & 1 != 0;
    }
    v = 0;
    for (flags, pts) |fl, *pt| {
        if (fl & 4 != 0) {
            if (at >= g.len) return error.BadFont;
            const d: i32 = g[at];
            at += 1;
            v += if (fl & 0x20 != 0) d else -d;
        } else if (fl & 0x20 == 0) {
            v += try be16s(g, at);
            at += 2;
        }
        pt.y = @floatFromInt(v);
    }
    var s: usize = 0;
    for (ends) |e| {
        try contour(p, pts[s .. @as(usize, e) + 1]);
        s = @as(usize, e) + 1;
    }
}

/// One contour of points on and off the curve: two points off the curve
/// in a row have a point on the curve at their middle.
fn contour(p: *Pen, c: []const Pt) Error!void {
    if (c.len == 0) return;
    const last = c[c.len - 1];
    var start: Pt = undefined;
    var rest: []const Pt = undefined;
    if (c[0].on) {
        start = c[0];
        rest = c[1..];
    } else if (last.on) {
        start = last;
        rest = c[0 .. c.len - 1];
    } else {
        start = .{ .x = (c[0].x + last.x) / 2, .y = (c[0].y + last.y) / 2, .on = true };
        rest = c;
    }
    try p.move(start.x, start.y);
    var ctrl: ?Pt = null;
    for (rest) |q| {
        if (q.on) {
            if (ctrl) |k| try p.quad(k.x, k.y, q.x, q.y) else try p.line(q.x, q.y);
            ctrl = null;
        } else {
            if (ctrl) |k| try p.quad(k.x, k.y, (k.x + q.x) / 2, (k.y + q.y) / 2);
            ctrl = q;
        }
    }
    if (ctrl) |k| try p.quad(k.x, k.y, start.x, start.y);
    try p.close();
}

pub const Program = struct {
    kind: union(enum) {
        tt: TrueType,
        cff: cff.Font,
        t1: type1.Font,
    },
    /// The glyph space to the text space.
    fm: M,
    /// The glyph of each CID of a CIDFontType2, two bytes each, or null
    /// for Identity.
    cid_to_gid: ?[]const u8 = null,
    /// The glyphs of the codes of a simple font, found once: -2 for not
    /// yet, -1 for none.
    simple: [256]i32 = @splat(-2),
    /// The outline of each glyph that ran, in the space of the glyph, so
    /// that a page runs the program of a glyph once.
    drawn: std.AutoHashMapUnmanaged(u32, []const Seg) = .empty,
    /// The work of all glyphs so far (`Pen.ops`), and its cap: a font
    /// past it is a bad font, and its other glyphs have no outline.
    ops: u64 = 0,
    max_ops: u64,

    const ops_per_byte = 64;
    const ops_floor = 1 << 20;
};

/// The program of a font dictionary, or null for none.
pub fn load(d: *Document, a: std.mem.Allocator, fd: Dict) ?*Program {
    var font = fd;
    const sub = d.resolve(fd.get("Subtype") orelse Object.null);
    if (sub.isName("Type3")) return null;
    var cid_map: ?[]const u8 = null;
    if (sub.isName("Type0")) {
        const dfs = d.resolve(fd.get("DescendantFonts") orelse return null);
        if (dfs != .array or dfs.array.len == 0) return null;
        const cf = d.resolve(dfs.array[0]);
        if (cf != .dict) return null;
        font = cf.dict;
        const m = d.resolve(font.get("CIDToGIDMap") orelse Object.null);
        if (m == .stream) cid_map = d.streamDataIn(a, m.stream) catch null;
    }
    const desc = d.resolve(font.get("FontDescriptor") orelse return null);
    if (desc != .dict) return null;
    const keys = [_][]const u8{ "FontFile2", "FontFile3", "FontFile" };
    for (keys) |key| {
        const s = d.resolve(desc.dict.get(key) orelse continue);
        if (s != .stream) continue;
        const data = d.streamDataIn(a, s.stream) catch return null;
        const p = a.create(Program) catch return null;
        p.* = .{ .kind = undefined, .fm = .{ 0.001, 0, 0, 0.001, 0, 0 }, .cid_to_gid = cid_map, .max_ops = @as(u64, data.len) * Program.ops_per_byte + Program.ops_floor };
        if (std.mem.eql(u8, key, "FontFile")) {
            const len1 = d.resolve(s.stream.dict.get("Length1") orelse Object.null).integer();
            const t = type1.Font.init(a, data, len1) orelse return null;
            p.kind = .{ .t1 = t };
            p.fm = t.fm;
            return p;
        }
        if (data.len >= 4 and data[0] == 1 and data[1] == 0) {
            const c = cff.Font.init(a, data) orelse return null;
            p.kind = .{ .cff = c };
            p.fm = c.fm;
            return p;
        }
        if (table(data, "CFF ")) |t| {
            const c = cff.Font.init(a, t) orelse return null;
            p.kind = .{ .cff = c };
            p.fm = c.fm;
            return p;
        }
        const t = TrueType.init(data) orelse return null;
        const k = 1.0 / @as(f64, @floatFromInt(t.upem));
        p.kind = .{ .tt = t };
        p.fm = .{ k, 0, 0, k, 0, 0 };
        return p;
    }
    return null;
}

/// What a font knows of a code: its encoding, from fonts.zig.
pub const Key = struct {
    code: u32,
    cid: u32,
    type0: bool,
    /// The name of `/Differences`, or empty.
    name: []const u8,
    /// The Unicode of the encoding, or 0.
    uni: u21,
    /// The font takes the encoding of its program.
    builtin: bool,
    symbolic: bool,
};

fn gidOf(p: *Program, a: std.mem.Allocator, k: Key) ?u32 {
    switch (p.kind) {
        .tt => |*t| {
            if (k.type0) {
                const m = p.cid_to_gid orelse return k.cid;
                return @as(u32, be16(m, 2 * @as(usize, k.cid)) catch return null);
            }
            const code = k.code;
            if (!k.symbolic and t.cmap31 != null) {
                const u = if (k.name.len > 0) nameUni(k.name) orelse k.uni else k.uni;
                if (u != 0) {
                    const g = TrueType.lookup(t.cmap31.?, u);
                    if (g != 0) return g;
                }
            }
            if (t.cmap30) |c| {
                for ([_]u32{ 0, 0xF000, 0xF100, 0xF200 }) |base| {
                    const g = TrueType.lookup(c, base + code);
                    if (g != 0) return g;
                }
            }
            if (t.cmap10) |c| {
                const g = TrueType.lookup(c, code);
                if (g != 0) return g;
            }
            if (t.cmap31) |c| if (k.uni != 0) {
                const g = TrueType.lookup(c, k.uni);
                if (g != 0) return g;
            };
            return code;
        },
        .cff => |*c| {
            if (k.type0) return if (c.cid) c.gidOfCid(k.cid) else k.cid;
            if (named(a, k, c, cff.Font.gidOfName)) |g| return g;
            return c.gidOfCode(@intCast(k.code & 0xFF));
        },
        .t1 => |*t| {
            if (named(a, k, t, type1.Font.gidOfName)) |g| return g;
            return t.gidOfCode(@intCast(k.code & 0xFF));
        },
    }
}

/// The glyph of the name of the code: the name of `/Differences`, else
/// the names of the Unicode of the encoding.
fn named(a: std.mem.Allocator, k: Key, font: anytype, comptime f: anytype) ?u32 {
    if (k.name.len > 0) return f(font, k.name);
    if (k.builtin or k.uni == 0) return null;
    var it = std.mem.indexOfScalarPos(u32, &fontdata.agl_codes, 0, k.uni);
    while (it) |i| : (it = std.mem.indexOfScalarPos(u32, &fontdata.agl_codes, i + 1, k.uni)) {
        const s = fontdata.agl_names[fontdata.agl_offsets[i]..fontdata.agl_offsets[i + 1]];
        if (f(font, s)) |g| return g;
    }
    const s = std.fmt.allocPrint(a, "uni{X:0>4}", .{k.uni}) catch return null;
    return f(font, s);
}

/// The Unicode of a glyph name of one character, by the Adobe Glyph List
/// or the form `uniXXXX`.
fn nameUni(name: []const u8) ?u21 {
    var lo: usize = 0;
    var hi: usize = fontdata.agl_codes.len;
    while (lo < hi) {
        const mid = (lo + hi) / 2;
        const s = fontdata.agl_names[fontdata.agl_offsets[mid]..fontdata.agl_offsets[mid + 1]];
        switch (std.mem.order(u8, s, name)) {
            .lt => lo = mid + 1,
            .gt => hi = mid,
            .eq => {
                const c = fontdata.agl_codes[mid];
                return if (c <= 0x10FFFF) @intCast(c) else null;
            },
        }
    }
    if (name.len == 7 and std.mem.startsWith(u8, name, "uni")) {
        return std.fmt.parseInt(u21, name[3..], 16) catch null;
    }
    return null;
}

/// The outline of a glyph in the space of the page, by the matrix of the
/// text space to the page; empty for a glyph with no outline. The work
/// goes to `p.ops`.
pub fn outline(p: *Program, a: std.mem.Allocator, k: Key, trm: M) []const Seg {
    var gid: ?u32 = null;
    if (!k.type0 and k.code < 256) {
        const c = p.simple[k.code];
        if (c == -2) {
            gid = gidOf(p, a, k);
            p.simple[k.code] = if (gid) |g| @intCast(@min(g, std.math.maxInt(i32))) else -1;
        } else if (c >= 0) gid = @intCast(c);
    } else gid = gidOf(p, a, k);
    const g = gid orelse return &.{};
    const shape = p.drawn.get(g) orelse shapeOf(p, a, g);
    if (shape.len == 0) return &.{};
    const out = a.alloc(Seg, shape.len) catch return &.{};
    const pen: Pen = .{ .a = a, .m = mul(p.fm, trm) };
    for (shape, out) |s, *o| o.* = switch (s) {
        .move => |q| .{ .move = pen.at(q[0], q[1]) },
        .line => |q| .{ .line = pen.at(q[0], q[1]) },
        .curve => |q| .{ .curve = pen.at(q[0], q[1]) ++ pen.at(q[2], q[3]) ++ pen.at(q[4], q[5]) },
        .close => .close,
    };
    return out;
}

/// Runs the program of glyph `g` and keeps its outline, in the space of
/// the glyph. A damaged glyph has an empty outline, and it keeps that too.
fn shapeOf(p: *Program, a: std.mem.Allocator, g: u32) []const Seg {
    if (p.ops >= p.max_ops) return &.{};
    var pen: Pen = .{ .a = a, .m = .{ 1, 0, 0, 1, 0, 0 } };
    defer p.ops += pen.ops;
    const shape = drawInto(p, &pen, g) catch |e| switch (e) {
        error.OutOfMemory => return &.{},
        error.BadFont => &.{},
    };
    p.drawn.put(a, g, shape) catch {};
    return shape;
}

fn drawInto(p: *Program, pen: *Pen, g: u32) Error![]const Seg {
    try switch (p.kind) {
        .tt => |*t| t.draw(pen, g),
        .cff => |*c| c.draw(pen, g),
        .t1 => |*t| t.draw(pen, g),
    };
    try pen.close();
    return pen.out.items;
}

/// A TrueType file of the glyphs of the tests: glyph 1 is a square of
/// points on the curve, glyph 2 a circle of four points off the curve,
/// and glyph 3 glyph 1 moved by (100, 0) and scaled by one half.
pub fn testTrueType(a: std.mem.Allocator) ![]u8 {
    var glyf: std.ArrayList(u8) = .empty;
    const w = struct {
        fn u16be(l: *std.ArrayList(u8), al: std.mem.Allocator, v: anytype) !void {
            var b: [2]u8 = undefined;
            std.mem.writeInt(u16, &b, @bitCast(@as(i16, @intCast(v))), .big);
            try l.appendSlice(al, &b);
        }
    };
    var offs: [5]u16 = undefined;
    offs[0] = 0;
    offs[1] = 0;
    // A square: 4 points on the curve, deltas as words.
    try w.u16be(&glyf, a, 1);
    for (0..4) |_| try w.u16be(&glyf, a, 0);
    try w.u16be(&glyf, a, 3);
    try w.u16be(&glyf, a, 0);
    try glyf.appendSlice(a, &.{ 1, 1, 1, 1 });
    for ([_]i16{ 0, 500, 0, -500 }) |x| try w.u16be(&glyf, a, x);
    for ([_]i16{ 0, 0, 500, 0 }) |y| try w.u16be(&glyf, a, y);
    offs[2] = @intCast(glyf.items.len);
    // A circle: 4 points off the curve.
    try w.u16be(&glyf, a, 1);
    for (0..4) |_| try w.u16be(&glyf, a, 0);
    try w.u16be(&glyf, a, 3);
    try w.u16be(&glyf, a, 0);
    try glyf.appendSlice(a, &.{ 0, 0, 0, 0 });
    for ([_]i16{ 0, 100, -100, -100 }) |x| try w.u16be(&glyf, a, x);
    for ([_]i16{ 100, -100, -100, 100 }) |y| try w.u16be(&glyf, a, y);
    offs[3] = @intCast(glyf.items.len);
    // A composite of glyph 1 at (100, 0) with a scale of one half.
    try w.u16be(&glyf, a, -1);
    for (0..4) |_| try w.u16be(&glyf, a, 0);
    try w.u16be(&glyf, a, 1 | 2 | 8);
    try w.u16be(&glyf, a, 1);
    try w.u16be(&glyf, a, 100);
    try w.u16be(&glyf, a, 0);
    try w.u16be(&glyf, a, 8192);
    offs[4] = @intCast(glyf.items.len);
    var loca: std.ArrayList(u8) = .empty;
    for (offs) |o| try w.u16be(&loca, a, o / 2);
    var head: [54]u8 = @splat(0);
    std.mem.writeInt(u16, head[18..20], 1000, .big);
    var maxp: [6]u8 = @splat(0);
    std.mem.writeInt(u16, maxp[4..6], 4, .big);
    // A (3,0) cmap of format 6: 0xF041 to 0xF043 are glyphs 1 to 3.
    var cm: std.ArrayList(u8) = .empty;
    for ([_]u16{ 0, 1, 3, 0 }) |v| try w.u16be(&cm, a, v);
    try w.u16be(&cm, a, 0);
    try w.u16be(&cm, a, 12);
    for ([_]u16{ 6, 16, 0, 0xF041, 3, 1, 2, 3 }) |v| {
        var b: [2]u8 = undefined;
        std.mem.writeInt(u16, &b, v, .big);
        try cm.appendSlice(a, &b);
    }
    const tables = [_]struct { tag: *const [4]u8, data: []const u8 }{
        .{ .tag = "cmap", .data = cm.items },
        .{ .tag = "glyf", .data = glyf.items },
        .{ .tag = "head", .data = &head },
        .{ .tag = "loca", .data = loca.items },
        .{ .tag = "maxp", .data = &maxp },
    };
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, &.{ 0, 1, 0, 0 });
    try w.u16be(&out, a, tables.len);
    try out.appendSlice(a, &@as([6]u8, @splat(0)));
    var off: u32 = 12 + 16 * tables.len;
    for (tables) |t| {
        try out.appendSlice(a, t.tag);
        try out.appendSlice(a, &@as([4]u8, @splat(0)));
        var b: [4]u8 = undefined;
        std.mem.writeInt(u32, &b, off, .big);
        try out.appendSlice(a, &b);
        std.mem.writeInt(u32, &b, @intCast(t.data.len), .big);
        try out.appendSlice(a, &b);
        off += @intCast((t.data.len + 3) / 4 * 4);
    }
    for (tables) |t| {
        try out.appendSlice(a, t.data);
        while (out.items.len % 4 != 0) try out.append(a, 0);
    }
    return out.items;
}

test "TrueType: a simple glyph, a glyph off the curve, a composite, and the (3,0) cmap" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const data = try testTrueType(a);
    var p: Program = .{ .kind = .{ .tt = TrueType.init(data).? }, .fm = .{ 0.001, 0, 0, 0.001, 0, 0 }, .max_ops = Program.ops_floor };
    const key: Key = .{ .code = 0x41, .cid = 0x41, .type0 = false, .name = "", .uni = 'A', .builtin = true, .symbolic = true };
    const sq = outline(&p, a, key, .{ 10, 0, 0, 10, 100, 200 });
    try std.testing.expectEqual(@as(usize, 5), sq.len);
    try std.testing.expectEqual([2]f64{ 100, 200 }, sq[0].move);
    try std.testing.expectEqual([2]f64{ 105, 200 }, sq[1].line);
    try std.testing.expectEqual([2]f64{ 100, 205 }, sq[3].line);
    var k2 = key;
    k2.code = 0x42;
    const circle = outline(&p, a, k2, .{ 1000, 0, 0, 1000, 0, 0 });
    // A move to the middle of the last and the first point, 4 quadratics.
    try std.testing.expectEqual(@as(usize, 6), circle.len);
    try std.testing.expectEqual([2]f64{ -50, 50 }, circle[0].move);
    try std.testing.expectEqual(@as(f64, 50), circle[1].curve[4]);
    var k3 = key;
    k3.code = 0x43;
    const comp = outline(&p, a, k3, .{ 1000, 0, 0, 1000, 0, 0 });
    try std.testing.expectEqual([2]f64{ 100, 0 }, comp[0].move);
    try std.testing.expectEqual([2]f64{ 350, 0 }, comp[1].line);
    // A code with no glyph in the cmap falls to the code as the glyph:
    // glyph 0 is empty.
    var k4 = key;
    k4.code = 0;
    try std.testing.expectEqual(@as(usize, 0), outline(&p, a, k4, .{ 1, 0, 0, 1, 0, 0 }).len);
    // A bad table gives no program.
    try std.testing.expect(TrueType.init(data[0..40]) == null);
}

test "TrueType: a composite of composites with no end of parts gives no outline" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // Glyphs 0 to 7 have 64 parts of the next glyph, and glyph 8 is empty.
    var glyf: std.ArrayList(u8) = .empty;
    var loca: std.ArrayList(u8) = .empty;
    const be = struct {
        fn put(l: *std.ArrayList(u8), al: std.mem.Allocator, v: u16) !void {
            try l.appendSlice(al, &.{ @intCast(v >> 8), @truncate(v) });
        }
    }.put;
    for (0..8) |i| {
        try be(&loca, a, @intCast(glyf.items.len / 2));
        for ([_]u16{ 0xFFFF, 0, 0, 0, 0 }) |v| try be(&glyf, a, v);
        for (0..64) |k| for ([_]u16{ if (k < 63) 0x22 else 2, @intCast(i + 1), 0 }) |v| try be(&glyf, a, v);
    }
    for (0..2) |_| try be(&loca, a, @intCast(glyf.items.len / 2));
    const f: TrueType = .{ .upem = 1000, .long_loca = false, .glyphs = 9, .loca = loca.items, .glyf = glyf.items };
    var p: Pen = .{ .a = a, .m = .{ 1, 0, 0, 1, 0, 0 } };
    try std.testing.expectError(error.BadFont, f.draw(&p, 0));
    // One level of 64 parts is in the limit.
    try f.draw(&p, 7);
}
