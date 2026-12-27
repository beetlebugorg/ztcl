//! A static instance of a variable TrueType font: the font of one point
//! of its design space, such as `wght` 700. The PDF writer embeds the
//! instance, as a reader of a PDF has no variation tables.
//!
//! The steps follow the OpenType specification (the chapter "OpenType
//! font variations overview", and the tables fvar, avar, and gvar):
//!
//! 1. Each axis value goes to the normalized scale from -1 to 1 of fvar,
//!    with the default at 0, then through the segment maps of avar, and
//!    rounds to the F2Dot14 grid of the tables at the end. A round before
//!    the map too moved a point by one unit at some values, where the
//!    instancer of fontTools does not.
//! 2. Each tuple of the gvar data of a glyph has a scalar: the product of
//!    the factor of each axis on its region. A tuple with a scalar above
//!    zero adds its deltas times the scalar. A tuple with a list of
//!    points infers the deltas of the other points of a simple glyph
//!    from their neighbors on the contour ("Inferred deltas for
//!    un-referenced point numbers").
//! 3. A delta of a composite glyph moves the offset of a component.
//! 4. The four phantom points at the end of the points of a glyph carry
//!    the change of the advance: the new advance is the distance of the
//!    first two after the deltas.
//!
//! The coordinates round to whole units at the end. The output has new
//! glyf, loca (long form), hmtx (a pair for each glyph), hhea, head,
//! and OS/2 tables, the other tables of the font as they are, and none
//! of the variation tables. The glyphs lose their instructions, as the
//! instructions of the default instance do not fit the new outlines.
//! The changes of MVAR to the line metrics, of HVAR, and of the device
//! tables of GPOS are left out: the advances come from the phantom
//! points, which gvar has for each glyph.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const ttf = @import("ttf.zig");

const be16 = ttf.be16;
const be16s = ttf.be16s;
const be32 = ttf.be32;
const Allocator = std.mem.Allocator;

pub const Error = error{ BadFont, Unsupported, BadAxis, OutOfMemory };

/// The value of one axis, in the units of fvar, such as 700 for `wght`.
pub const Axis = struct { tag: [4]u8, value: f32 };

const max_axes = 16;
const max_points = 16384;
const max_components = 64;
/// The most tables of an instance. The directory of a font file has its
/// search range as a number of 16 bits: 16 times the largest power of
/// two that is not more than the count of the tables.
const max_tables = 4095;

/// The work that an instance can do, as a count of point visits: one
/// for each point of a glyph, and one for each point that a tuple of
/// gvar or a component moves. The counts of a font file are no limit on
/// this work: a glyph of 16,384 points has 142 bytes in glyf, and 4,095
/// tuples of one block of gvar can serve each glyph. A real
/// font of 900 KiB with two axes has 0.3 visits for each byte of its
/// file. The limit is `per_byte` visits for each byte, with `floor` more
/// for a small font. This keeps the time of an instance in proportion to
/// the bytes of the file, as the compute units of `ztcl::pdf font` are.
const Work = struct {
    left: u64,

    const per_byte = 64;
    const floor = 1 << 20;

    fn init(file_len: usize) Work {
        return .{ .left = @as(u64, file_len) * per_byte + floor };
    }

    /// Counts `n` visits. A font that needs more visits than the limit
    /// is a bad font.
    fn spend(w: *Work, n: usize) Error!void {
        if (n > w.left) return error.BadFont;
        w.left -= n;
    }
};

/// The tables of variations. The instance leaves them out.
const drop_tables = [_]*const [4]u8{ "avar", "cvar", "fvar", "gvar", "HVAR", "MVAR", "STAT", "VVAR" };

/// The tables that the instance writes again.
const new_tables = [_]*const [4]u8{ "glyf", "head", "hhea", "hmtx", "loca", "OS/2" };

/// True when the font has an fvar table.
pub fn isVariable(data: []const u8) bool {
    return (ttf.Face.table(data, "fvar") catch return false) != null;
}

/// One axis of fvar.
pub const AxisInfo = struct { tag: [4]u8, min: f32, default: f32, max: f32 };

/// The axes of the fvar table of a variable font.
pub fn axes(data: []const u8, out: *[max_axes]AxisInfo) Error![]AxisInfo {
    const fvar = (try ttf.Face.table(data, "fvar")) orelse return error.BadFont;
    const at = try be16(fvar, 4);
    const n = try be16(fvar, 8);
    const size = try be16(fvar, 10);
    if (n > max_axes) return error.Unsupported;
    if (size < 20) return error.BadFont;
    for (0..n) |i| {
        const rec = @as(usize, at) + i * size;
        if (rec + 20 > fvar.len) return error.BadFont;
        out[i] = .{
            .tag = fvar[rec..][0..4].*,
            .min = fixed(try be32(fvar, rec + 4)),
            .default = fixed(try be32(fvar, rec + 8)),
            .max = fixed(try be32(fvar, rec + 12)),
        };
        if (out[i].min > out[i].default or out[i].default > out[i].max) return error.BadFont;
    }
    return out[0..n];
}

fn fixed(v: u32) f32 {
    return @as(f32, @floatFromInt(@as(i32, @bitCast(v)))) / 65536.0;
}

fn f2dot14(d: []const u8, at: usize) ttf.Err!f64 {
    return @as(f64, @floatFromInt(try be16s(d, at))) / 16384.0;
}

/// Rounds to the grid of F2Dot14.
fn grid(v: f64) f64 {
    return @round(v * 16384.0) / 16384.0;
}

/// The normalized coordinate of each axis of the font. An axis that
/// `want` does not name stays at its default. A tag of `want` that the
/// font does not have gives `error.BadAxis`.
fn normalize(data: []const u8, want: []const Axis, out: *[max_axes]f64) Error![]f64 {
    var info: [max_axes]AxisInfo = undefined;
    const list = try axes(data, &info);
    for (want) |w| {
        for (list) |a| {
            if (std.mem.eql(u8, &a.tag, &w.tag)) break;
        } else return error.BadAxis;
    }
    for (list, 0..) |a, i| {
        var v: f64 = a.default;
        for (want) |w| if (std.mem.eql(u8, &a.tag, &w.tag)) {
            v = w.value;
        };
        if (std.math.isNan(v)) return error.BadAxis;
        v = std.math.clamp(v, a.min, a.max);
        const def: f64 = a.default;
        var n: f64 = 0;
        if (v < def and def > a.min) n = (v - def) / (def - a.min);
        if (v > def and a.max > def) n = (v - def) / (a.max - def);
        out[i] = std.math.clamp(n, -1, 1);
    }
    const coords = out[0..list.len];
    if (try ttf.Face.table(data, "avar")) |avar| try mapAvar(avar, coords);
    for (coords) |*c| c.* = grid(c.*);
    return coords;
}

/// The segment maps of avar: a list of pairs (from, to) for each axis,
/// and a linear map between two pairs.
fn mapAvar(avar: []const u8, coords: []f64) Error!void {
    if (try be16(avar, 0) != 1) return;
    const n = try be16(avar, 6);
    if (n != coords.len) return error.BadFont;
    var at: usize = 8;
    for (coords) |*c| {
        const count = try be16(avar, at);
        at += 2;
        const pairs = at;
        at += @as(usize, count) * 4;
        if (at > avar.len) return error.BadFont;
        if (count == 0) continue;
        const v = c.*;
        var out = try f2dot14(avar, pairs + (@as(usize, count) - 1) * 4 + 2);
        for (0..count) |k| {
            const from = try f2dot14(avar, pairs + k * 4);
            const to = try f2dot14(avar, pairs + k * 4 + 2);
            if (v > from) continue;
            if (k == 0 or v == from) {
                out = to;
            } else {
                const from0 = try f2dot14(avar, pairs + (k - 1) * 4);
                const to0 = try f2dot14(avar, pairs + (k - 1) * 4 + 2);
                out = to0 + (to - to0) * (v - from0) / (from - from0);
            }
            break;
        }
        c.* = out;
    }
}

/// The gvar table.
const Gvar = struct {
    d: []const u8,
    axis_count: u16,
    shared: usize,
    shared_count: u16,
    long: bool,
    array: usize,
    glyph_count: u16,

    fn init(d: []const u8, axis_count: usize) Error!Gvar {
        const g: Gvar = .{
            .d = d,
            .axis_count = try be16(d, 4),
            .shared_count = try be16(d, 6),
            .shared = try be32(d, 8),
            .glyph_count = try be16(d, 12),
            .long = (try be16(d, 14)) & 1 != 0,
            .array = try be32(d, 16),
        };
        if (g.axis_count != axis_count) return error.BadFont;
        if (try ttf.offset(g.shared, @as(usize, g.shared_count) * g.axis_count * 2) > d.len) return error.BadFont;
        return g;
    }

    /// The variation data of a glyph, or an empty slice.
    fn glyph(g: Gvar, id: usize) Error![]const u8 {
        if (id >= g.glyph_count) return &.{};
        const a: usize, const b: usize = if (g.long)
            .{ try be32(g.d, 20 + id * 4), try be32(g.d, 24 + id * 4) }
        else
            .{ @as(usize, try be16(g.d, 20 + id * 2)) * 2, @as(usize, try be16(g.d, 22 + id * 2)) * 2 };
        if (b <= a) return &.{};
        if (try ttf.offset(g.array, b) > g.d.len) return error.BadFont;
        return g.d[g.array + a .. g.array + b];
    }
};

/// The factor of a tuple at the coordinates: the product of the factor
/// of each axis on the region from `start` to `end` with its peak.
fn scalar(coords: []const f64, peak: []const f64, start: []const f64, end: []const f64) f64 {
    var s: f64 = 1;
    for (coords, peak, start, end) |c, p, a, b| {
        if (p == 0) continue;
        // A region that does not hold its peak, or that crosses zero,
        // has no effect on the axis.
        if (a > p or p > b or (a < 0 and b > 0)) continue;
        if (c == 0 or c < a or c > b) return 0;
        if (c == p) continue;
        s *= if (c < p) (c - a) / (p - a) else (b - c) / (b - p);
    }
    return s;
}

/// Reads packed point numbers. Gives null for the form with all points.
fn readPoints(gpa: Allocator, d: []const u8, pos: *usize) Error!?[]u16 {
    if (pos.* >= d.len) return error.BadFont;
    var count: usize = d[pos.*];
    pos.* += 1;
    if (count == 0) return null;
    if (count & 0x80 != 0) {
        if (pos.* >= d.len) return error.BadFont;
        count = ((count & 0x7f) << 8) | d[pos.*];
        pos.* += 1;
    }
    if (count > max_points) return error.BadFont;
    const out = try gpa.alloc(u16, count);
    errdefer gpa.free(out);
    var i: usize = 0;
    var last: u16 = 0;
    while (i < count) {
        if (pos.* >= d.len) return error.BadFont;
        const ctl = d[pos.*];
        pos.* += 1;
        const run = @as(usize, ctl & 0x7f) + 1;
        if (i + run > count) return error.BadFont;
        for (0..run) |_| {
            const step: u16 = if (ctl & 0x80 != 0) blk: {
                const v = try be16(d, pos.*);
                pos.* += 2;
                break :blk v;
            } else blk: {
                if (pos.* >= d.len) return error.BadFont;
                pos.* += 1;
                break :blk d[pos.* - 1];
            };
            last +%= step;
            out[i] = last;
            i += 1;
        }
    }
    return out;
}

/// Reads `out.len` packed deltas.
fn readDeltas(d: []const u8, pos: *usize, out: []f64) Error!void {
    var i: usize = 0;
    while (i < out.len) {
        if (pos.* >= d.len) return error.BadFont;
        const ctl = d[pos.*];
        pos.* += 1;
        const run = @as(usize, ctl & 0x3f) + 1;
        if (i + run > out.len) return error.BadFont;
        for (out[i .. i + run]) |*o| {
            switch (ctl & 0xc0) {
                0x80 => o.* = 0,
                0x40 => {
                    o.* = @floatFromInt(try be16s(d, pos.*));
                    pos.* += 2;
                },
                0xc0 => {
                    o.* = @floatFromInt(@as(i32, @bitCast(try be32(d, pos.*))));
                    pos.* += 4;
                },
                else => {
                    if (pos.* >= d.len) return error.BadFont;
                    o.* = @floatFromInt(@as(i8, @bitCast(d[pos.*])));
                    pos.* += 1;
                },
            }
        }
        i += run;
    }
}

/// The points of a glyph: the points of a simple glyph or the offsets of
/// the components of a composite glyph, then the four phantom points.
const Shape = struct {
    x: []f64,
    y: []f64,
    /// The index of the last point of each contour of a simple glyph.
    ends: []const u16 = &.{},
};

/// Infers the deltas of the points of a contour that a tuple does not
/// list, from the nearest listed points before and after each one, for
/// one coordinate. `orig` has the coordinates of the default instance.
fn infer(orig: []const f64, delta: []f64, touched: []const bool, first: usize, last: usize) void {
    var any: ?usize = null;
    for (first..last + 1) |i| if (touched[i]) {
        any = i;
        break;
    };
    const start = any orelse return;
    const len = last + 1 - first;
    // Walk the contour once from a listed point. Each run of points that
    // are not listed lies between the listed points `a` and `b`.
    var a = start;
    var step: usize = 1;
    while (step <= len) : (step += 1) {
        const i = first + (start - first + step) % len;
        if (!touched[i]) continue;
        const b = i;
        var j = first + (a - first + 1) % len;
        while (j != b) : (j = first + (j - first + 1) % len) {
            delta[j] = between(orig[j], orig[a], delta[a], orig[b], delta[b]);
        }
        a = b;
    }
}

fn between(x: f64, xa: f64, da: f64, xb: f64, db: f64) f64 {
    if (xa == xb) return if (da == db) da else 0;
    const lo_x, const lo_d, const hi_x, const hi_d = if (xa < xb) .{ xa, da, xb, db } else .{ xb, db, xa, da };
    if (x <= lo_x) return lo_d;
    if (x >= hi_x) return hi_d;
    return lo_d + (x - lo_x) * (hi_d - lo_d) / (hi_x - lo_x);
}

/// Adds the deltas of the tuples of one glyph to `dx` and `dy`.
fn applyTuples(gpa: Allocator, gv: Gvar, vd: []const u8, coords: []const f64, shape: Shape, dx: []f64, dy: []f64, work: *Work) Error!void {
    if (vd.len < 4) return;
    const n = dx.len;
    const head = try be16(vd, 0);
    const count = head & 0x0fff;
    var data_at: usize = try be16(vd, 2);
    var shared_points: ?[]u16 = null;
    defer if (shared_points) |p| gpa.free(p);
    if (head & 0x8000 != 0) shared_points = try readPoints(gpa, vd, &data_at);
    if (shared_points) |p| try work.spend(p.len);
    const tx = try gpa.alloc(f64, n);
    defer gpa.free(tx);
    const ty = try gpa.alloc(f64, n);
    defer gpa.free(ty);
    const touched = try gpa.alloc(bool, n);
    defer gpa.free(touched);
    const axis_n = coords.len;
    var peak: [max_axes]f64 = undefined;
    var start: [max_axes]f64 = undefined;
    var end: [max_axes]f64 = undefined;
    var at: usize = 4;
    for (0..count) |_| {
        try work.spend(1);
        const size = try be16(vd, at);
        const index = try be16(vd, at + 2);
        at += 4;
        if (index & 0x8000 != 0) {
            for (0..axis_n) |i| peak[i] = try f2dot14(vd, at + i * 2);
            at += axis_n * 2;
        } else {
            const k = index & 0x0fff;
            if (k >= gv.shared_count) return error.BadFont;
            for (0..axis_n) |i| peak[i] = try f2dot14(gv.d, gv.shared + (@as(usize, k) * axis_n + i) * 2);
        }
        if (index & 0x4000 != 0) {
            for (0..axis_n) |i| start[i] = try f2dot14(vd, at + i * 2);
            for (0..axis_n) |i| end[i] = try f2dot14(vd, at + (axis_n + i) * 2);
            at += axis_n * 4;
        } else for (0..axis_n) |i| {
            start[i] = @min(peak[i], 0);
            end[i] = @max(peak[i], 0);
        }
        const this_at = data_at;
        data_at += size;
        if (data_at > vd.len) return error.BadFont;
        const s = scalar(coords, peak[0..axis_n], start[0..axis_n], end[0..axis_n]);
        if (s == 0) continue;
        try work.spend(n);
        const body = vd[0..data_at];
        var pos = this_at;
        var private: ?[]u16 = null;
        defer if (private) |p| gpa.free(p);
        if (index & 0x2000 != 0) private = try readPoints(gpa, body, &pos);
        if (private) |p| try work.spend(p.len);
        const points = if (index & 0x2000 != 0) private else shared_points;
        if (points) |list| {
            const vx = try gpa.alloc(f64, list.len);
            defer gpa.free(vx);
            const vy = try gpa.alloc(f64, list.len);
            defer gpa.free(vy);
            try readDeltas(body, &pos, vx);
            try readDeltas(body, &pos, vy);
            @memset(tx, 0);
            @memset(ty, 0);
            @memset(touched, false);
            for (list, vx, vy) |p, x, y| {
                if (p >= n) continue;
                tx[p] = x;
                ty[p] = y;
                touched[p] = true;
            }
            var first: usize = 0;
            for (shape.ends) |e| {
                if (e < first or e >= n) break;
                infer(shape.x, tx, touched, first, e);
                infer(shape.y, ty, touched, first, e);
                first = @as(usize, e) + 1;
            }
        } else {
            try readDeltas(body, &pos, tx);
            try readDeltas(body, &pos, ty);
        }
        for (dx, dy, tx, ty) |*a, *b, x, y| {
            a.* += s * x;
            b.* += s * y;
        }
    }
}

fn round(v: f64) i32 {
    return @intFromFloat(std.math.clamp(@floor(v + 0.5), -32768, 32767));
}

/// The point data of a simple glyph of the default instance.
const Simple = struct {
    ends: []u16,
    x: []f64,
    y: []f64,
    on: []bool,
    overlap: bool,

    fn deinit(s: Simple, gpa: Allocator) void {
        gpa.free(s.ends);
        gpa.free(s.x);
        gpa.free(s.y);
        gpa.free(s.on);
    }
};

/// Reads a simple glyph. `extra` more places follow the points in `x`
/// and `y`, for the phantom points.
fn readSimple(gpa: Allocator, d: []const u8, contours: usize, extra: usize) Error!Simple {
    const ends = try gpa.alloc(u16, contours);
    errdefer gpa.free(ends);
    var n: usize = 0;
    for (0..contours) |i| {
        ends[i] = try be16(d, 10 + i * 2);
        if (i > 0 and ends[i] < ends[i - 1]) return error.BadFont;
        n = @as(usize, ends[i]) + 1;
    }
    if (n > max_points) return error.BadFont;
    const ins = try be16(d, 10 + contours * 2);
    var pos = 12 + contours * 2 + ins;
    const flags = try gpa.alloc(u8, n);
    defer gpa.free(flags);
    var i: usize = 0;
    while (i < n) {
        if (pos >= d.len) return error.BadFont;
        const f = d[pos];
        pos += 1;
        flags[i] = f;
        i += 1;
        if (f & 0x08 != 0) {
            if (pos >= d.len) return error.BadFont;
            const r = d[pos];
            pos += 1;
            if (i + r > n) return error.BadFont;
            @memset(flags[i .. i + r], f);
            i += r;
        }
    }
    const x = try gpa.alloc(f64, n + extra);
    errdefer gpa.free(x);
    const y = try gpa.alloc(f64, n + extra);
    errdefer gpa.free(y);
    const on = try gpa.alloc(bool, n);
    errdefer gpa.free(on);
    inline for (.{ .{ x, 0x02, 0x10 }, .{ y, 0x04, 0x20 } }) |c| {
        var v: i32 = 0;
        for (flags, 0..) |f, k| {
            if (f & c[1] != 0) {
                if (pos >= d.len) return error.BadFont;
                const b: i32 = d[pos];
                pos += 1;
                v += if (f & c[2] != 0) b else -b;
            } else if (f & c[2] == 0) {
                v += try be16s(d, pos);
                pos += 2;
            }
            c[0][k] = @floatFromInt(v);
        }
    }
    for (flags, on) |f, *o| o.* = f & 1 != 0;
    return .{ .ends = ends, .x = x, .y = y, .on = on, .overlap = n > 0 and flags[0] & 0x40 != 0 };
}

fn put16(list: *std.ArrayList(u8), gpa: Allocator, v: anytype) Error!void {
    const u: u16 = @bitCast(@as(i16, @intCast(v)));
    try list.appendSlice(gpa, &.{ @intCast(u >> 8), @intCast(u & 0xff) });
}

fn putU16(list: *std.ArrayList(u8), gpa: Allocator, v: u16) Error!void {
    try list.appendSlice(gpa, &.{ @intCast(v >> 8), @intCast(v & 0xff) });
}

/// Writes a simple glyph with the points `x` and `y`, with no
/// instructions.
fn writeSimple(gpa: Allocator, out: *std.ArrayList(u8), s: Simple, x: []const i32, y: []const i32) Error!void {
    const n = s.on.len;
    var box: [4]i32 = .{ 0, 0, 0, 0 };
    if (n > 0) box = .{ x[0], y[0], x[0], y[0] };
    for (x[0..n], y[0..n]) |a, b| box = .{ @min(box[0], a), @min(box[1], b), @max(box[2], a), @max(box[3], b) };
    try put16(out, gpa, s.ends.len);
    for (box) |v| try put16(out, gpa, v);
    for (s.ends) |e| try putU16(out, gpa, e);
    try putU16(out, gpa, 0);
    var px: i32 = 0;
    var py: i32 = 0;
    for (0..n) |i| {
        var f: u8 = if (s.on[i]) 1 else 0;
        if (i == 0 and s.overlap) f |= 0x40;
        const ddx = x[i] - px;
        const ddy = y[i] - py;
        if (ddx == 0) f |= 0x10 else if (@abs(ddx) < 256) f |= 0x02 | @as(u8, if (ddx > 0) 0x10 else 0);
        if (ddy == 0) f |= 0x20 else if (@abs(ddy) < 256) f |= 0x04 | @as(u8, if (ddy > 0) 0x20 else 0);
        try out.append(gpa, f);
        px = x[i];
        py = y[i];
    }
    inline for (.{ .{ x, 0x02 }, .{ y, 0x04 } }) |c| {
        var p: i32 = 0;
        for (c[0][0..n]) |v| {
            const dv = v - p;
            if (dv != 0) {
                // A step of more than 16 bits wraps, as in the reader
                // of a font that adds a 16-bit step to a 16-bit number.
                if (@abs(dv) < 256) try out.append(gpa, @intCast(@abs(dv))) else try putU16(out, gpa, @truncate(@as(u32, @bitCast(dv))));
            }
            p = v;
        }
    }
}

/// One component of a composite glyph.
const Component = struct {
    flags: u16,
    glyph: u16,
    arg1: i32,
    arg2: i32,
    /// The bytes of the transform: 0, 2, 4, or 8.
    transform: []const u8,
};

fn readComposite(d: []const u8, out: *[max_components]Component) Error![]Component {
    var pos: usize = 10;
    var n: usize = 0;
    while (true) {
        if (n == max_components) return error.BadFont;
        const flags = try be16(d, pos);
        const g = try be16(d, pos + 2);
        pos += 4;
        var a1: i32 = undefined;
        var a2: i32 = undefined;
        const xy = flags & 0x0002 != 0;
        if (flags & 0x0001 != 0) {
            a1 = if (xy) try be16s(d, pos) else try be16(d, pos);
            a2 = if (xy) try be16s(d, pos + 2) else try be16(d, pos + 2);
            pos += 4;
        } else {
            if (pos + 2 > d.len) return error.BadFont;
            a1 = if (xy) @as(i8, @bitCast(d[pos])) else d[pos];
            a2 = if (xy) @as(i8, @bitCast(d[pos + 1])) else d[pos + 1];
            pos += 2;
        }
        const tlen: usize = if (flags & 0x0008 != 0) 2 else if (flags & 0x0040 != 0) 4 else if (flags & 0x0080 != 0) 8 else 0;
        if (pos + tlen > d.len) return error.BadFont;
        out[n] = .{ .flags = flags, .glyph = g, .arg1 = a1, .arg2 = a2, .transform = d[pos .. pos + tlen] };
        pos += tlen;
        n += 1;
        if (flags & 0x0020 == 0) break;
    }
    return out[0..n];
}

fn writeComposite(gpa: Allocator, out: *std.ArrayList(u8), header: []const u8, comps: []const Component, x: []const i32, y: []const i32) Error!void {
    // The box is the box of the default instance until `fixBoxes`.
    try out.appendSlice(gpa, header[0..10]);
    for (comps, 0..) |c, i| {
        const xy = c.flags & 0x0002 != 0;
        try putU16(out, gpa, (c.flags | 0x0001) & ~@as(u16, 0x0100));
        try putU16(out, gpa, c.glyph);
        if (xy) {
            try put16(out, gpa, x[i]);
            try put16(out, gpa, y[i]);
        } else {
            try putU16(out, gpa, @intCast(c.arg1));
            try putU16(out, gpa, @intCast(c.arg2));
        }
        try out.appendSlice(gpa, c.transform);
    }
}

/// The new outlines and metrics of each glyph.
const Glyphs = struct {
    glyf: std.ArrayList(u8) = .empty,
    /// The start of each glyph in `glyf`, and its end.
    loca: []u32,
    advance: []u16,
    /// The x of the origin, the first phantom point, after the deltas.
    /// It does not round: the left side bearing rounds the distance from
    /// it to the box.
    origin: []f64,
    composite: []bool,

    fn deinit(g: *Glyphs, gpa: Allocator) void {
        g.glyf.deinit(gpa);
        gpa.free(g.loca);
        gpa.free(g.advance);
        gpa.free(g.origin);
        gpa.free(g.composite);
    }
};

fn lsbOf(face: *const ttf.Face, g: usize) i32 {
    const m: usize = face.num_hmetrics;
    const at = if (g < m) g * 4 + 2 else m * 4 + (g - m) * 2;
    return be16s(face.hmtx, at) catch 0;
}

fn buildGlyphs(gpa: Allocator, face: *const ttf.Face, gv: ?Gvar, coords: []const f64, work: *Work) Error!Glyphs {
    const count: usize = face.glyph_count;
    var out: Glyphs = .{
        .loca = try gpa.alloc(u32, count + 1),
        .advance = undefined,
        .origin = undefined,
        .composite = undefined,
    };
    errdefer gpa.free(out.loca);
    out.advance = try gpa.alloc(u16, count);
    errdefer gpa.free(out.advance);
    out.origin = try gpa.alloc(f64, count);
    errdefer gpa.free(out.origin);
    out.composite = try gpa.alloc(bool, count);
    errdefer gpa.free(out.composite);
    errdefer out.glyf.deinit(gpa);
    @memset(out.composite, false);
    for (0..count) |g| {
        out.loca[g] = std.math.cast(u32, out.glyf.items.len) orelse return error.BadFont;
        const d = try face.glyphData(@intCast(g));
        const contours: i16 = if (d.len >= 10) try be16s(d, 0) else 0;
        const x_min: f64 = if (d.len >= 10) @floatFromInt(try be16s(d, 2)) else 0;
        const origin = x_min - @as(f64, @floatFromInt(lsbOf(face, g)));
        var simple: ?Simple = null;
        defer if (simple) |s| s.deinit(gpa);
        var comp_buf: [max_components]Component = undefined;
        var comps: []Component = &.{};
        var shape: Shape = undefined;
        var n: usize = 0;
        if (d.len >= 10 and contours >= 0) {
            simple = try readSimple(gpa, d, @intCast(contours), 4);
            n = simple.?.on.len;
            shape = .{ .x = simple.?.x, .y = simple.?.y, .ends = simple.?.ends };
        } else {
            if (d.len >= 10) comps = try readComposite(d, &comp_buf);
            n = comps.len;
            out.composite[g] = comps.len > 0;
            const sx = try gpa.alloc(f64, n + 4);
            errdefer gpa.free(sx);
            shape = .{ .x = sx, .y = try gpa.alloc(f64, n + 4) };
            for (comps, 0..) |c, i| {
                shape.x[i] = @floatFromInt(c.arg1);
                shape.y[i] = @floatFromInt(c.arg2);
            }
        }
        defer if (simple == null) {
            gpa.free(shape.x);
            gpa.free(shape.y);
        };
        try work.spend(n + 4);
        const adv: f64 = @floatFromInt(face.advance(@intCast(g)));
        shape.x[n] = origin;
        shape.y[n] = 0;
        shape.x[n + 1] = origin + adv;
        shape.y[n + 1] = 0;
        shape.x[n + 2] = 0;
        shape.y[n + 2] = @floatFromInt(face.ascent);
        shape.x[n + 3] = 0;
        shape.y[n + 3] = @floatFromInt(face.descent);
        const dx = try gpa.alloc(f64, n + 4);
        defer gpa.free(dx);
        const dy = try gpa.alloc(f64, n + 4);
        defer gpa.free(dy);
        @memset(dx, 0);
        @memset(dy, 0);
        if (gv) |v| try applyTuples(gpa, v, try v.glyph(g), coords, shape, dx, dy, work);
        const x = try gpa.alloc(i32, n + 4);
        defer gpa.free(x);
        const y = try gpa.alloc(i32, n + 4);
        defer gpa.free(y);
        for (x, y, shape.x[0 .. n + 4], shape.y[0 .. n + 4], dx, dy) |*a, *b, ox, oy, ddx, ddy| {
            a.* = round(ox + ddx);
            b.* = round(oy + ddy);
        }
        const left = shape.x[n] + dx[n];
        out.origin[g] = left;
        out.advance[g] = @intCast(std.math.clamp(round(shape.x[n + 1] + dx[n + 1] - left), 0, 65535));
        if (simple) |s| {
            if (n > 0) try writeSimple(gpa, &out.glyf, s, x, y);
        } else if (comps.len > 0) try writeComposite(gpa, &out.glyf, d, comps, x, y);
        if (out.glyf.items.len % 2 != 0) try out.glyf.append(gpa, 0);
    }
    out.loca[count] = std.math.cast(u32, out.glyf.items.len) orelse return error.BadFont;
    return out;
}

/// The box of the glyph at `at` in `glyf`: the four numbers of its header.
fn boxOf(glyf: []const u8, at: u32, end: u32) [4]i32 {
    if (end - at < 10) return .{ 0, 0, 0, 0 };
    var b: [4]i32 = undefined;
    for (&b, 0..) |*v, i| v.* = be16s(glyf, at + 2 + i * 2) catch 0;
    return b;
}

const Table = struct { tag: [4]u8, data: []const u8 };

/// Writes a font file of the tables, with their checksums and the
/// checksum adjustment of head.
fn writeFont(gpa: Allocator, list: []const Table) Error![]u8 {
    const n = list.len;
    if (n > max_tables) return error.BadFont;
    // A font file has offsets of 32 bits. The tables of a damaged font
    // can share their bytes, so the sum of their lengths can be more
    // than the length of the font, and more than a usize holds.
    var size: u64 = 12 + n * 16;
    for (list) |t| size += std.mem.alignForward(u64, t.data.len, 4);
    if (size > std.math.maxInt(u32)) return error.BadFont;
    const tables = try gpa.dupe(Table, list);
    defer gpa.free(tables);
    std.mem.sort(Table, tables, {}, struct {
        fn lt(_: void, a: Table, b: Table) bool {
            return std.mem.order(u8, &a.tag, &b.tag) == .lt;
        }
    }.lt);
    const out = try gpa.alloc(u8, @intCast(size));
    @memset(out, 0);
    var p: u5 = 0;
    while ((@as(usize, 1) << (p + 1)) <= n) p += 1;
    const range: u16 = @intCast((@as(usize, 1) << p) * 16);
    std.mem.writeInt(u32, out[0..4], 0x00010000, .big);
    std.mem.writeInt(u16, out[4..6], @intCast(n), .big);
    std.mem.writeInt(u16, out[6..8], range, .big);
    std.mem.writeInt(u16, out[8..10], p, .big);
    std.mem.writeInt(u16, out[10..12], @intCast(n * 16 - range), .big);
    var at: usize = 12 + n * 16;
    var head_at: ?usize = null;
    for (tables, 0..) |t, i| {
        const rec = out[12 + i * 16 ..][0..16];
        @memcpy(out[at..][0..t.data.len], t.data);
        if (std.mem.eql(u8, &t.tag, "head")) {
            head_at = at;
            if (t.data.len >= 12) @memset(out[at + 8 ..][0..4], 0);
        }
        const padded = std.mem.alignForward(usize, t.data.len, 4);
        @memcpy(rec[0..4], &t.tag);
        std.mem.writeInt(u32, rec[4..8], checksum(out[at..][0..padded]), .big);
        std.mem.writeInt(u32, rec[8..12], @intCast(at), .big);
        std.mem.writeInt(u32, rec[12..16], @intCast(t.data.len), .big);
        at += padded;
    }
    if (head_at) |h| std.mem.writeInt(u32, out[h + 8 ..][0..4], 0xB1B0AFBA -% checksum(out), .big);
    return out;
}

fn checksum(d: []const u8) u32 {
    var sum: u32 = 0;
    var i: usize = 0;
    while (i + 4 <= d.len) : (i += 4) sum +%= std.mem.readInt(u32, d[i..][0..4], .big);
    return sum;
}

/// The tables of `data` that the instance takes over as they are. Each
/// entry of the directory is one search through the directory, so the
/// count is looked at first. The tables of a damaged font can share their
/// bytes, and the instance has a copy of each. A good font shares no
/// table, or few, so all of them together are not much longer than the
/// file.
fn keptTables(gpa: Allocator, data: []const u8) !std.ArrayList(Table) {
    const n_tables = try be16(data, 4);
    if (n_tables > max_tables + drop_tables.len) return error.BadFont;
    if (12 + @as(usize, n_tables) * 16 > data.len) return error.BadFont;
    var tables: std.ArrayList(Table) = .empty;
    errdefer tables.deinit(gpa);
    var bytes: u64 = 0;
    for (0..n_tables) |i| {
        const tag = data[12 + i * 16 ..][0..4];
        const skip = for (drop_tables ++ new_tables) |t| {
            if (std.mem.eql(u8, t, tag)) break true;
        } else false;
        if (skip) continue;
        const t = (try ttf.Face.table(data, tag)) orelse continue;
        bytes += t.len;
        if (bytes > 2 * @as(u64, data.len)) return error.BadFont;
        try tables.append(gpa, .{ .tag = tag.*, .data = t });
    }
    return tables;
}

/// The font of the instance at `want`, as the bytes of a TrueType file
/// that the caller frees. A font with no fvar gives a copy of its bytes.
pub fn instance(gpa: Allocator, data: []const u8, want: []const Axis) Error![]u8 {
    if (!isVariable(data)) {
        if (want.len > 0) return error.BadAxis;
        return gpa.dupe(u8, data);
    }
    const face = try ttf.Face.initVariable(data);
    // A variable font with cubic outlines has them in CFF2.
    if (face.isCff()) return error.BadFont;
    var coord_buf: [max_axes]f64 = undefined;
    const coords = try normalize(data, want, &coord_buf);
    const gv: ?Gvar = if (try ttf.Face.table(data, "gvar")) |t| try Gvar.init(t, coords.len) else null;
    var work: Work = .init(data.len);
    var gl = try buildGlyphs(gpa, &face, gv, coords, &work);
    defer gl.deinit(gpa);
    const count: usize = face.glyph_count;

    var tables = try keptTables(gpa, data);
    defer tables.deinit(gpa);

    var loca = try gpa.alloc(u8, (count + 1) * 4);
    defer gpa.free(loca);
    for (gl.loca, 0..) |v, i| std.mem.writeInt(u32, loca[i * 4 ..][0..4], v, .big);
    const head = try gpa.dupe(u8, (try ttf.Face.table(data, "head")) orelse return error.BadFont);
    defer gpa.free(head);
    if (head.len < 54) return error.BadFont;
    std.mem.writeInt(i16, head[50..52], 1, .big);
    const hhea = try gpa.dupe(u8, (try ttf.Face.table(data, "hhea")) orelse return error.BadFont);
    defer gpa.free(hhea);
    if (hhea.len < 36) return error.BadFont;
    std.mem.writeInt(u16, hhea[34..36], @intCast(count), .big);
    const hmtx = try gpa.alloc(u8, count * 4);
    defer gpa.free(hmtx);
    var os2: ?[]u8 = null;
    defer if (os2) |o| gpa.free(o);
    if (try ttf.Face.table(data, "OS/2")) |o| {
        os2 = try gpa.dupe(u8, o);
        try setClasses(data, want, os2.?);
    }

    // Two passes: the first font gives the outlines of the composite
    // glyphs, and so their boxes, and the second has them.
    var font: []u8 = &.{};
    for (0..2) |pass| {
        var box: [4]i32 = .{ 32767, 32767, -32768, -32768 };
        var adv_max: u16 = 0;
        var lsb_min: i32 = 32767;
        var rsb_min: i32 = 32767;
        var extent: i32 = -32768;
        for (0..count) |g| {
            const b = boxOf(gl.glyf.items, gl.loca[g], gl.loca[g + 1]);
            const lsb = round(@as(f64, @floatFromInt(b[0])) - gl.origin[g]);
            std.mem.writeInt(u16, hmtx[g * 4 ..][0..2], gl.advance[g], .big);
            std.mem.writeInt(i16, hmtx[g * 4 + 2 ..][0..2], @intCast(std.math.clamp(lsb, -32768, 32767)), .big);
            adv_max = @max(adv_max, gl.advance[g]);
            if (gl.loca[g + 1] - gl.loca[g] < 10) continue;
            box = .{ @min(box[0], b[0]), @min(box[1], b[1]), @max(box[2], b[2]), @max(box[3], b[3]) };
            lsb_min = @min(lsb_min, lsb);
            rsb_min = @min(rsb_min, @as(i32, gl.advance[g]) - lsb - (b[2] - b[0]));
            extent = @max(extent, lsb + (b[2] - b[0]));
        }
        if (box[0] > box[2]) box = .{ 0, 0, 0, 0 };
        for (box, 0..) |v, i| std.mem.writeInt(i16, head[36 + i * 2 ..][0..2], @intCast(v), .big);
        std.mem.writeInt(u16, hhea[10..12], adv_max, .big);
        if (lsb_min <= extent) {
            std.mem.writeInt(i16, hhea[12..14], @intCast(std.math.clamp(lsb_min, -32768, 32767)), .big);
            std.mem.writeInt(i16, hhea[14..16], @intCast(std.math.clamp(rsb_min, -32768, 32767)), .big);
            std.mem.writeInt(i16, hhea[16..18], @intCast(std.math.clamp(extent, -32768, 32767)), .big);
        }
        const keep = tables.items.len;
        defer tables.shrinkRetainingCapacity(keep);
        try tables.appendSlice(gpa, &.{
            .{ .tag = "glyf".*, .data = gl.glyf.items },
            .{ .tag = "loca".*, .data = loca },
            .{ .tag = "head".*, .data = head },
            .{ .tag = "hhea".*, .data = hhea },
            .{ .tag = "hmtx".*, .data = hmtx },
        });
        if (os2) |o| try tables.append(gpa, .{ .tag = "OS/2".*, .data = o });
        font = try writeFont(gpa, tables.items);
        if (pass == 1) break;
        defer gpa.free(font);
        try fixBoxes(gpa, font, &gl, &work);
    }
    return font;
}

/// Writes the box of each composite glyph of `gl` from its outline in
/// the font `font`.
fn fixBoxes(gpa: Allocator, font: []const u8, gl: *Glyphs, work: *Work) Error!void {
    const face = ttf.Face.init(font) catch return error.BadFont;
    for (gl.composite, 0..) |c, g| {
        if (!c) continue;
        const o = face.outline(gpa, @intCast(g)) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return error.BadFont,
        };
        defer o.deinit(gpa);
        try work.spend(o.points.len + 1);
        var b: [4]f32 = .{ 0, 0, 0, 0 };
        if (o.points.len > 0) b = .{ o.points[0].x, o.points[0].y, o.points[0].x, o.points[0].y };
        for (o.points) |p| b = .{ @min(b[0], p.x), @min(b[1], p.y), @max(b[2], p.x), @max(b[3], p.y) };
        const at = gl.loca[g];
        const v: [4]i16 = .{ boxEdge(@floor(b[0])), boxEdge(@floor(b[1])), boxEdge(@ceil(b[2])), boxEdge(@ceil(b[3])) };
        for (v, 0..) |x, i| std.mem.writeInt(i16, gl.glyf.items[at + 2 + i * 2 ..][0..2], x, .big);
    }
}

/// One number of the box of a glyph. The scales of nested components
/// can put a point past the numbers of 16 bits, and past those of 32
/// bits. The number takes the nearest end of the 16 bits before the
/// cast, and 0 when it is not a number.
fn boxEdge(v: f32) i16 {
    if (std.math.isNan(v)) return 0;
    return @intFromFloat(std.math.clamp(v, -32768, 32767));
}

/// Sets the weight class and the width class of OS/2 from the `wght`
/// and `wdth` axes.
fn setClasses(data: []const u8, want: []const Axis, os2: []u8) Error!void {
    if (os2.len < 8) return;
    var info: [max_axes]AxisInfo = undefined;
    for (try axes(data, &info)) |a| {
        var v = a.default;
        for (want) |w| if (std.mem.eql(u8, &w.tag, &a.tag)) {
            v = w.value;
        };
        v = std.math.clamp(v, a.min, a.max);
        if (std.mem.eql(u8, &a.tag, "wght")) {
            std.mem.writeInt(u16, os2[4..6], @intFromFloat(std.math.clamp(@round(v), 1, 1000)), .big);
        } else if (std.mem.eql(u8, &a.tag, "wdth")) {
            // The width classes 1 to 9 of OS/2 and their percent.
            const percent = [_]f32{ 50, 62.5, 75, 87.5, 100, 112.5, 125, 150, 200 };
            var best: u16 = 1;
            for (percent, 1..) |p, k| {
                if (@abs(p - v) < @abs(percent[best - 1] - v)) best = @intCast(k);
            }
            std.mem.writeInt(u16, os2[6..8], best, .big);
        }
    }
}

// ---- tests ----

/// A font of four glyphs with one axis, `wght` from 100 to 900, made
/// for these tests with the FontBuilder of fontTools: `A` is a box with a
/// counter, `B` is `A` as a component, and `space` is empty. Its gvar has
/// tuples with lists of points and inferred deltas, a region inside the
/// axis, and phantom points, and its avar maps 0.5 to 0.25. The values
/// that the tests expect are those of the instancer of fontTools.
const test_font = @embedFile("data/vary-test.ttf");

fn expectInstance(value: f32, a: []const [2]f32, b_box: ?[4]i16, metrics: []const [2]i32) !void {
    const gpa = std.testing.allocator;
    const out = try instance(gpa, test_font, &.{.{ .tag = "wght".*, .value = value }});
    defer gpa.free(out);
    try std.testing.expect(!isVariable(out));
    const face = try ttf.Face.init(out);
    const o = try face.outline(gpa, face.glyphIndex('A'));
    defer o.deinit(gpa);
    try std.testing.expectEqual(a.len, o.points.len);
    for (a, o.points) |want, got| try std.testing.expectEqual(want, [2]f32{ got.x, got.y });
    // B is A, 100 to 130 units to the right, and 40 to 50 units up.
    const ob = try face.outline(gpa, face.glyphIndex('B'));
    defer ob.deinit(gpa);
    try std.testing.expectEqual(a.len, ob.points.len);
    if (b_box) |box| {
        const d = try face.glyphData(face.glyphIndex('B'));
        for (box, 0..) |v, i| try std.testing.expectEqual(v, try be16s(d, 2 + i * 2));
    }
    for (metrics, [_]u21{ 'A', 'B', ' ' }) |m, c| {
        const g = face.glyphIndex(c);
        try std.testing.expectEqual(m[0], face.advance(g));
        try std.testing.expectEqual(m[1], lsbOf(&face, g));
    }
}

test "vary: an instance has the outlines and the advances of the instancer of fontTools" {
    try expectInstance(100, &.{ .{ 110, 0 }, .{ 110, 700 }, .{ 490, 700 }, .{ 490, 0 }, .{ 180, 80 }, .{ 420, 80 }, .{ 420, 620 }, .{ 180, 620 } }, .{ 210, 50, 590, 750 }, &.{ .{ 580, 100 }, .{ 700, 210 }, .{ 250, 0 } });
    // 775 is 0.75 of the positive side, which avar maps to 0.625: the
    // region from 0.25 to 0.75 adds half of its deltas.
    try expectInstance(775, &.{ .{ 88, 15 }, .{ 88, 715 }, .{ 488, 715 }, .{ 488, 15 }, .{ 225, 125 }, .{ 375, 125 }, .{ 375, 575 }, .{ 225, 575 } }, .{ 207, 59, 607, 759 }, &.{ .{ 650, 101 }, .{ 731, 207 }, .{ 275, 0 } });
    try expectInstance(900, &.{ .{ 80, 0 }, .{ 80, 700 }, .{ 480, 700 }, .{ 480, 0 }, .{ 240, 140 }, .{ 360, 140 }, .{ 360, 560 }, .{ 240, 560 } }, .{ 210, 40, 610, 740 }, &.{ .{ 680, 100 }, .{ 750, 210 }, .{ 290, 0 } });
    // The default instance has the outlines of the font.
    try expectInstance(400, &.{ .{ 100, 0 }, .{ 100, 700 }, .{ 500, 700 }, .{ 500, 0 }, .{ 200, 100 }, .{ 400, 100 }, .{ 400, 600 }, .{ 200, 600 } }, null, &.{ .{ 600, 100 }, .{ 700, 200 }, .{ 250, 0 } });
}

test "vary: an axis that the font does not have is an error" {
    const gpa = std.testing.allocator;
    try std.testing.expectError(error.BadAxis, instance(gpa, test_font, &.{.{ .tag = "wdth".*, .value = 100 }}));
    // A value outside the axis takes its end.
    const out = try instance(gpa, test_font, &.{.{ .tag = "wght".*, .value = 5000 }});
    defer gpa.free(out);
    const top = try instance(gpa, test_font, &.{.{ .tag = "wght".*, .value = 900 }});
    defer gpa.free(top);
    try std.testing.expectEqualSlices(u8, top, out);
}

test "vary: a changed byte of a font gives an error or a font, and no crash" {
    const gpa = std.testing.allocator;
    var prng = std.Random.DefaultPrng.init(2131);
    const r = prng.random();
    const buf = try gpa.dupe(u8, test_font);
    defer gpa.free(buf);
    for (0..3000) |_| {
        @memcpy(buf, test_font);
        for (0..r.intRangeAtMost(usize, 1, 4)) |_| buf[r.uintLessThan(usize, buf.len)] = r.int(u8);
        const out = instance(gpa, buf, &.{.{ .tag = "wght".*, .value = r.float(f32) * 1000 }}) catch continue;
        gpa.free(out);
    }
}

/// The test font with the largest number of 32 bits at byte `at` of its
/// gvar table. The caller frees it.
fn fontWithGvarOffset(gpa: Allocator, at: usize) ![]u8 {
    const buf = try gpa.dupe(u8, test_font);
    errdefer gpa.free(buf);
    const gvar = (try ttf.Face.table(buf, "gvar")).?;
    std.mem.writeInt(u32, buf[@intFromPtr(gvar.ptr) - @intFromPtr(buf.ptr) + at ..][0..4], 0xffffffff, .big);
    return buf;
}

// A sum of the largest offset and a count does not fit in the usize of a
// 32-bit target, and it is past the table on each target.
test "vary: the offset of the shared tuples of gvar past the table is a bad font" {
    const gpa = std.testing.allocator;
    const buf = try fontWithGvarOffset(gpa, 8);
    defer gpa.free(buf);
    try std.testing.expectError(error.BadFont, instance(gpa, buf, &.{.{ .tag = "wght".*, .value = 900 }}));
}

test "vary: the offset of the glyph data of gvar past the table is a bad font" {
    const gpa = std.testing.allocator;
    const buf = try fontWithGvarOffset(gpa, 16);
    defer gpa.free(buf);
    try std.testing.expectError(error.BadFont, instance(gpa, buf, &.{.{ .tag = "wght".*, .value = 900 }}));
}

/// The test font with `count` more tables in its directory, each with
/// the first `len` bytes of the file. The file has `len` bytes or more.
/// The caller frees it.
fn fontWithMoreTables(gpa: Allocator, count: usize, len: usize) ![]u8 {
    const n: usize = try be16(test_font, 4);
    // The tables of the test font follow its directory. They move to
    // the end of the new records.
    const dir = 12 + n * 16;
    const shift = count * 16;
    const out = try gpa.alloc(u8, @max(test_font.len + shift, len));
    @memset(out, 0);
    @memcpy(out[0..dir], test_font[0..dir]);
    @memcpy(out[dir + shift ..][0 .. test_font.len - dir], test_font[dir..]);
    std.mem.writeInt(u16, out[4..6], @intCast(n + count), .big);
    for (0..n) |i| {
        const off = out[12 + i * 16 + 8 ..][0..4];
        std.mem.writeInt(u32, off, std.mem.readInt(u32, off, .big) + @as(u32, @intCast(shift)), .big);
    }
    for (0..count) |i| {
        const rec = out[dir + i * 16 ..][0..16];
        rec[0..4].* = "more".*;
        std.mem.writeInt(u32, rec[12..16], @intCast(len), .big);
    }
    return out;
}

/// The count of the tables of the instance of `font` at a weight of 900.
fn tablesOfInstance(font: []const u8) !u16 {
    const gpa = std.testing.allocator;
    const out = try instance(gpa, font, &.{.{ .tag = "wght".*, .value = 900 }});
    defer gpa.free(out);
    return be16(out, 4);
}

test "vary: tables that share their bytes, with more than 4 GiB in all, are a bad font" {
    const gpa = std.testing.allocator;
    // The instance of the test font has 10 tables. It keeps each table
    // that is not a part of the variations.
    {
        const buf = try fontWithMoreTables(gpa, 3, 64);
        defer gpa.free(buf);
        try std.testing.expectEqual(13, try tablesOfInstance(buf));
    }
    // 2,100 tables of 2 MiB each in a file of 2 MiB. An instance has a
    // copy of each, so it has 4.1 GiB. A font file has offsets of 32
    // bits, and the sum does not fit in the usize of a 32-bit target.
    const buf = try fontWithMoreTables(gpa, 2100, 1 << 21);
    defer gpa.free(buf);
    try std.testing.expectError(error.BadFont, tablesOfInstance(buf));
}

test "vary: an instance of 4,096 tables or more is a bad font" {
    const gpa = std.testing.allocator;
    // The directory of a font file has its search range as a number of
    // 16 bits: 16 times the largest power of two that is not more than
    // the count of the tables. 4,095 tables have 16 times 2,048. The
    // instance of the test font has 10 tables.
    {
        const buf = try fontWithMoreTables(gpa, 4085, 0);
        defer gpa.free(buf);
        const out = try instance(gpa, buf, &.{.{ .tag = "wght".*, .value = 900 }});
        defer gpa.free(out);
        try std.testing.expectEqual(4095, try be16(out, 4));
        try std.testing.expectEqual(16 * 2048, try be16(out, 6));
    }
    const buf = try fontWithMoreTables(gpa, 4086, 0);
    defer gpa.free(buf);
    try std.testing.expectError(error.BadFont, tablesOfInstance(buf));
}

/// A font file with one axis, `wght` from 100 to 900, the glyphs of
/// `glyphs`, and the gvar table `gvar`. Each glyph has an advance of 500.
/// The caller frees the file.
fn fontOfGlyphs(gpa: Allocator, glyphs: []const []const u8, gvar: ?[]const u8) ![]u8 {
    var head: [54]u8 = @splat(0);
    head[18..20].* = .{ 0x03, 0xe8 }; // 1,000 units for each em
    head[51] = 1; // loca has offsets of 32 bits
    var hhea: [36]u8 = @splat(0);
    hhea[4..8].* = .{ 0x03, 0x20, 0xff, 0x38 }; // an ascent of 800 and a descent of -200
    hhea[35] = 1; // one advance in hmtx
    var maxp = [_]u8{ 0, 1, 0, 0, 0, 0 };
    std.mem.writeInt(u16, maxp[4..6], @intCast(glyphs.len), .big);
    const hmtx = [_]u8{ 0x01, 0xf4, 0, 0 };
    // One subtable of format 4 with only the last segment.
    const cmap = [_]u8{ 0, 0, 0, 1, 0, 3, 0, 1, 0, 0, 0, 12 } ++
        [_]u8{ 0, 4, 0, 24, 0, 0, 0, 2, 0, 2, 0, 0, 0, 0 } ++
        [_]u8{ 0xff, 0xff, 0, 0, 0xff, 0xff, 0, 1, 0, 0 };
    const fvar = [_]u8{ 0, 1, 0, 0, 0, 16, 0, 2, 0, 1, 0, 20, 0, 0, 0, 4 } ++ "wght".* ++
        [_]u8{ 0, 100, 0, 0, 0x01, 0x90, 0, 0, 0x03, 0x84, 0, 0, 0, 0, 0x01, 0 };
    var glyf: std.ArrayList(u8) = .empty;
    defer glyf.deinit(gpa);
    const loca = try gpa.alloc(u8, (glyphs.len + 1) * 4);
    defer gpa.free(loca);
    for (glyphs, 0..) |g, i| {
        std.mem.writeInt(u32, loca[i * 4 ..][0..4], @intCast(glyf.items.len), .big);
        try glyf.appendSlice(gpa, g);
        while (glyf.items.len % 4 != 0) try glyf.append(gpa, 0);
    }
    std.mem.writeInt(u32, loca[glyphs.len * 4 ..][0..4], @intCast(glyf.items.len), .big);
    // The tables are in the order of their tags.
    var list: [9]Table = undefined;
    var n: usize = 0;
    for ([_]Table{
        .{ .tag = "cmap".*, .data = &cmap },
        .{ .tag = "fvar".*, .data = &fvar },
        .{ .tag = "glyf".*, .data = glyf.items },
        .{ .tag = "gvar".*, .data = gvar orelse "" },
        .{ .tag = "head".*, .data = &head },
        .{ .tag = "hhea".*, .data = &hhea },
        .{ .tag = "hmtx".*, .data = &hmtx },
        .{ .tag = "loca".*, .data = loca },
        .{ .tag = "maxp".*, .data = &maxp },
    }) |t| {
        if (gvar == null and std.mem.eql(u8, &t.tag, "gvar")) continue;
        list[n] = t;
        n += 1;
    }
    return writeFont(gpa, list[0..n]);
}

/// A file with a directory of `n` tables and one block of `len` bytes that
/// all of them share. The caller frees the file.
fn fontOfSharedBlock(gpa: Allocator, n: u16, len: u32) ![]u8 {
    const at: u32 = 12 + @as(u32, n) * 16;
    const data = try gpa.alloc(u8, at + len);
    @memset(data, 0);
    std.mem.writeInt(u32, data[0..4], 0x00010000, .big);
    std.mem.writeInt(u16, data[4..6], n, .big);
    for (0..n) |i| {
        const r = data[12 + i * 16 ..][0..16];
        _ = std.fmt.bufPrint(r[0..4], "{x:0>4}", .{i}) catch unreachable;
        std.mem.writeInt(u32, r[8..12], at, .big);
        std.mem.writeInt(u32, r[12..16], len, .big);
    }
    return data;
}

test "a directory with too many tables is a bad font before the first search" {
    const gpa = std.testing.allocator;
    const data = try fontOfSharedBlock(gpa, max_tables + drop_tables.len + 1, 4);
    defer gpa.free(data);
    // It asks for no memory, so it did not look at one table.
    try std.testing.expectError(error.BadFont, keptTables(std.testing.failing_allocator, data));
}

test "tables that share their bytes are a bad font when they are longer than the file" {
    const gpa = std.testing.allocator;
    const many = try fontOfSharedBlock(gpa, 40, 4096);
    defer gpa.free(many);
    try std.testing.expectError(error.BadFont, keptTables(gpa, many));
    // Two tables with the same bytes are good.
    const two = try fontOfSharedBlock(gpa, 2, 4096);
    defer gpa.free(two);
    var tables = try keptTables(gpa, two);
    defer tables.deinit(gpa);
    try std.testing.expectEqual(@as(usize, 2), tables.items.len);
}

/// A font of `pairs` pairs of glyphs. The first glyph of a pair has
/// 16,384 points in 142 bytes, and the second glyph is empty. One block
/// of gvar with 256 tuples serves the first glyph of each pair. Each
/// tuple has a delta of zero for each point, in 514 bytes. The caller
/// frees the file.
fn fontOfSharedTuples(gpa: Allocator, pairs: usize) ![]u8 {
    const points = max_points;
    const tuples = 256;
    // One contour. Each pair of bytes is a flag and its repeat count:
    // 256 points on the curve at the place of the point before.
    var simple: [14 + points / 128]u8 = undefined;
    simple[0..14].* = [_]u8{ 0, 1, 0, 0, 0, 0, 0, 0, 0, 0 } ++ [_]u8{ 0x3f, 0xff, 0, 0 };
    for (0..points / 256) |i| simple[14 + i * 2 ..][0..2].* = .{ 0x39, 255 };
    const glyphs = try gpa.alloc([]const u8, pairs * 2);
    defer gpa.free(glyphs);
    for (glyphs, 0..) |*g, i| g.* = if (i % 2 == 0) &simple else "";
    // The deltas of the points and of the 4 phantom points, for x and
    // for y: runs of 64 zeros, and one run of 4.
    var runs: [points / 64 + 1]u8 = @splat(0x80 | 63);
    runs[points / 64] = 0x80 | 3;
    const deltas = runs ++ runs;
    var vd: std.ArrayList(u8) = .empty;
    defer vd.deinit(gpa);
    try putU16(&vd, gpa, tuples);
    try putU16(&vd, gpa, 4 + tuples * 6);
    // Each tuple has its own peak, which is 0: the tuple applies at
    // each place of the axis.
    for (0..tuples) |_| {
        try putU16(&vd, gpa, deltas.len);
        try putU16(&vd, gpa, 0x8000);
        try putU16(&vd, gpa, 0);
    }
    for (0..tuples) |_| try vd.appendSlice(gpa, &deltas);
    var gvar: std.ArrayList(u8) = .empty;
    defer gvar.deinit(gpa);
    const data_at: u32 = @intCast(20 + (glyphs.len + 1) * 4);
    try gvar.appendSlice(gpa, &.{ 0, 1, 0, 0, 0, 1, 0, 0 }); // one axis and no shared tuples
    var word: [4]u8 = undefined;
    std.mem.writeInt(u32, &word, data_at, .big);
    try gvar.appendSlice(gpa, &word);
    try putU16(&gvar, gpa, @intCast(glyphs.len));
    try putU16(&gvar, gpa, 1); // offsets of 32 bits
    try gvar.appendSlice(gpa, &word);
    // The block is from 0 to its length for the first glyph of each pair.
    for (0..glyphs.len + 1) |i| {
        std.mem.writeInt(u32, &word, if (i % 2 == 0) 0 else @intCast(vd.items.len), .big);
        try gvar.appendSlice(gpa, &word);
    }
    try gvar.appendSlice(gpa, vd.items);
    return fontOfGlyphs(gpa, glyphs, gvar.items);
}

test "vary: tuples that serve many glyphs of many points are a bad font" {
    const gpa = std.testing.allocator;
    // One pair needs 4.2 million point visits: 256 tuples for 16,388
    // points. The font has 131 KiB, so its limit is 9.6 million.
    {
        const buf = try fontOfSharedTuples(gpa, 1);
        defer gpa.free(buf);
        try std.testing.expect(@as(u64, 256) * 16388 < Work.init(buf.len).left);
        const out = try instance(gpa, buf, &.{.{ .tag = "wght".*, .value = 900 }});
        defer gpa.free(out);
        const face = try ttf.Face.init(out);
        const o = try face.outline(gpa, 0);
        defer o.deinit(gpa);
        try std.testing.expectEqual(max_points, o.points.len);
    }
    // 40 pairs need 168 million point visits, and the font has 6 KiB
    // more. With no limit, a font of 2.1 MiB with 50 pairs and 4,095
    // tuples kept the WebAssembly build busy for 30 seconds.
    const buf = try fontOfSharedTuples(gpa, 40);
    defer gpa.free(buf);
    try std.testing.expect(@as(u64, 40) * 256 * 16388 > Work.init(buf.len).left);
    try std.testing.expectError(error.BadFont, instance(gpa, buf, &.{.{ .tag = "wght".*, .value = 900 }}));
    try std.testing.expectError(error.BadFont, instance(gpa, buf, &.{}));
}

test "vary: nested components with a scale that puts a point past 32 bits give a font" {
    const gpa = std.testing.allocator;
    // Glyph 1 has one point at -32,768. Each of the 8 glyphs after it is
    // the glyph before it as a component, with a scale of -2.0 and an
    // offset of 32,767 or -32,768. The point of the last glyph is past
    // 2^31, which the cast of a float to 32 bits does not hold.
    const simple = [_]u8{ 0, 1, 0, 0, 0, 0, 0, 0, 0, 0 } ++ [_]u8{ 0, 0, 0, 0, 0x01 } ++ [_]u8{ 0x80, 0, 0x80, 0 };
    var nested: [8][26]u8 = undefined;
    var glyphs: [10][]const u8 = undefined;
    glyphs[0] = "";
    glyphs[1] = &simple;
    for (&nested, 0..) |*g, level| {
        const off: [2]u8 = if (level % 2 == 0) .{ 0x7f, 0xff } else .{ 0x80, 0 };
        // The arguments are words and offsets, and a 2 by 2 scale follows.
        g.* = [_]u8{ 0xff, 0xff, 0, 0, 0, 0, 0, 0, 0, 0 } ++ [_]u8{ 0, 0x83, 0, @intCast(1 + level) } ++ off ++ off ++ [_]u8{ 0x80, 0, 0x80, 0, 0x80, 0, 0x80, 0 };
        glyphs[2 + level] = g;
    }
    const buf = try fontOfGlyphs(gpa, &glyphs, null);
    defer gpa.free(buf);
    const out = try instance(gpa, buf, &.{});
    defer gpa.free(out);
    // The box of the last glyph has the ends of the numbers of 16 bits.
    const face = try ttf.Face.init(out);
    const d = try face.glyphData(9);
    var all_ends = true;
    for (0..4) |i| {
        const v = try be16s(d, 2 + i * 2);
        if (v != -32768 and v != 32767) all_ends = false;
    }
    try std.testing.expect(all_ends);
    try std.testing.expectEqual(0, boxEdge(std.math.nan(f32)));
    try std.testing.expectEqual(32767, boxEdge(std.math.inf(f32)));
    try std.testing.expectEqual(-32768, boxEdge(-3.0e38));
}
