//! The shadings of PDF (ISO 32000-2, 8.7.4.5) for the display list, with
//! the colors in RGB:
//!
//! - Type 1, function-based: the colors of the function on a grid of 16
//!   by 16 points of `/Domain`, with the matrix of the shading.
//! - Types 2 and 3, axial and radial: the coordinates, `/Extend`, and
//!   color stops along t from 0 to 1. The function gives a color at 65
//!   points of `/Domain`, and a stop stays only where the line between
//!   its neighbors misses its color by more than 1/255.
//! - Types 4 and 5, triangle meshes, free or in a lattice: triangles with
//!   a color at each corner.
//! - Types 6 and 7, Coons and tensor patches: patches of 4 by 4 points
//!   with a color at each corner. A Coons patch gets its 4 inner points
//!   from its edges (8.7.4.5.7).
//!
//! The points of a mesh are in the space of the page. The data of a mesh
//! is a stream of bits: each vertex of types 4 and 5, and each patch of
//! types 6 and 7, starts at a byte. With `/Function`, the color of a
//! vertex is the function of its t. The limits are 1 << 20 vertices and
//! 1 << 18 patches.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const obj = @import("obj.zig");
const function = @import("function.zig");
const Document = @import("doc.zig").Document;
const Object = obj.Object;
const Dict = obj.Dict;

pub const M = [6]f64;

pub const Stop = struct { t: f64, rgb: [3]f32 };
pub const Tri = struct { p: [3][2]f64, c: [3][3]f32 };
/// The points p[i][j] of row i and column j at `p[4 * i + j]`, and the
/// colors of the corners p00, p03, p33, and p30.
pub const Patch = struct { p: [16][2]f64, c: [4][3]f32 };

pub const Kind = enum { function, axial, radial, triangles, patches };

pub const Shading = struct {
    kind: Kind,
    /// The space of the shading to the page, for the coordinates of axial
    /// and radial, and the domain of a function.
    matrix: M,
    /// x0 y0 x1 y1 of axial, x0 y0 r0 x1 y1 r1 of radial.
    coords: [6]f64 = @splat(0),
    extend: [2]bool = .{ false, false },
    stops: []const Stop = &.{},
    /// x0 x1 y0 y1 of a function, and its grid of colors, row by row
    /// from y0.
    domain: [4]f64 = .{ 0, 1, 0, 1 },
    grid: []const [3]f32 = &.{},
    triangles: []const Tri = &.{},
    patches: []const Patch = &.{},
    background: ?[3]f32 = null,
};

/// A color space: its count of components and its colors in RGB.
pub const Color = struct {
    ctx: *const anyopaque,
    n: usize,
    rgb: *const fn (*const anyopaque, []const f64) [3]f32,
};

const grid_n = 16;
const samples = 64;
const max_vertices = 1 << 20;
const max_patches = 1 << 18;

fn apply(m: M, x: f64, y: f64) [2]f64 {
    return .{ x * m[0] + y * m[2] + m[4], x * m[1] + y * m[3] + m[5] };
}

fn numbers(d: *Document, o: ?Object, out: []f64) ?usize {
    const v = d.resolve(o orelse return null);
    if (v != .array or v.array.len > out.len) return null;
    for (v.array, 0..) |x, i| out[i] = d.resolve(x).number() orelse return null;
    return v.array.len;
}

/// The color of the components, through the function when there is one.
fn colorOf(col: Color, fns: ?function.Funcs, in: []const f64) [3]f32 {
    if (fns) |f| {
        var out: [function.max_out]f64 = undefined;
        return col.rgb(col.ctx, f.eval(in, &out));
    }
    return col.rgb(col.ctx, in);
}

/// The shading of a dictionary or a stream, with its colors in the space
/// `col`, and `m` from its space to the page; null when it is not valid.
pub fn parse(d: *Document, a: std.mem.Allocator, o: Object, col: Color, m: M) error{OutOfMemory}!?Shading {
    const sd = o.dictOf() orelse return null;
    const ty = d.resolve(sd.get("ShadingType") orelse return null).integer() orelse return null;
    var sh: Shading = .{ .kind = .axial, .matrix = m };
    var buf: [function.max_out]f64 = undefined;
    if (numbers(d, sd.get("Background"), &buf)) |n| sh.background = col.rgb(col.ctx, buf[0..n]);
    const fns: ?function.Funcs = if (sd.get("Function")) |f| function.Funcs.load(d, a, f) else null;
    switch (ty) {
        1 => {
            const f = fns orelse return null;
            sh.kind = .function;
            if (numbers(d, sd.get("Domain"), &buf)) |n| {
                if (n != 4) return null;
                sh.domain = buf[0..4].*;
            }
            var fm: [6]f64 = .{ 1, 0, 0, 1, 0, 0 };
            if (numbers(d, sd.get("Matrix"), &buf)) |n| {
                if (n == 6) fm = buf[0..6].*;
            }
            sh.matrix = mul(fm, m);
            const grid = try a.alloc([3]f32, grid_n * grid_n);
            for (0..grid_n) |i| for (0..grid_n) |j| {
                const x = sh.domain[0] + (sh.domain[1] - sh.domain[0]) * (@as(f64, @floatFromInt(j)) + 0.5) / grid_n;
                const y = sh.domain[2] + (sh.domain[3] - sh.domain[2]) * (@as(f64, @floatFromInt(i)) + 0.5) / grid_n;
                grid[i * grid_n + j] = colorOf(col, f, &.{ x, y });
            };
            sh.grid = grid;
        },
        2, 3 => {
            const f = fns orelse return null;
            sh.kind = if (ty == 2) .axial else .radial;
            const want: usize = if (ty == 2) 4 else 6;
            if ((numbers(d, sd.get("Coords"), &buf) orelse return null) != want) return null;
            @memcpy(sh.coords[0..want], buf[0..want]);
            var dom: [2]f64 = .{ 0, 1 };
            if (numbers(d, sd.get("Domain"), &buf)) |n| {
                if (n == 2) dom = buf[0..2].*;
            }
            const ex = d.resolve(sd.get("Extend") orelse Object.null);
            if (ex == .array and ex.array.len == 2) {
                for (0..2) |k| {
                    const b = d.resolve(ex.array[k]);
                    sh.extend[k] = b == .boolean and b.boolean;
                }
            }
            sh.stops = try stopsOf(a, col, f, dom);
        },
        4, 5, 6, 7 => {
            if (o != .stream) return null;
            const data = d.streamDataIn(a, o.stream) catch return null;
            var mesh: Mesh = .{
                .a = a,
                .col = col,
                .fns = fns,
                .m = m,
                .r = .{ .data = data },
                .bpc = bitsOf(d, sd, "BitsPerCoordinate", &.{ 1, 2, 4, 8, 12, 16, 24, 32 }) orelse return null,
                .bpcomp = bitsOf(d, sd, "BitsPerComponent", &.{ 1, 2, 4, 8, 12, 16 }) orelse return null,
                .ncomp = if (fns != null) 1 else col.n,
            };
            if (ty != 5) mesh.bpf = bitsOf(d, sd, "BitsPerFlag", &.{ 2, 4, 8 }) orelse return null;
            const nd = numbers(d, sd.get("Decode"), &mesh.decode) orelse return null;
            if (nd < 4 + 2 * mesh.ncomp) return null;
            switch (ty) {
                4 => sh.triangles = try mesh.free(),
                5 => {
                    const vpr = d.resolve(sd.get("VerticesPerRow") orelse return null).integer() orelse return null;
                    if (vpr < 2 or vpr > max_vertices) return null;
                    sh.triangles = try mesh.lattice(@intCast(vpr));
                },
                else => sh.patches = try mesh.patches(ty == 7),
            }
            sh.kind = if (ty <= 5) .triangles else .patches;
        },
        else => return null,
    }
    return sh;
}

fn mul(m: M, n: M) M {
    return .{
        m[0] * n[0] + m[1] * n[2],        m[0] * n[1] + m[1] * n[3],
        m[2] * n[0] + m[3] * n[2],        m[2] * n[1] + m[3] * n[3],
        m[4] * n[0] + m[5] * n[2] + n[4], m[4] * n[1] + m[5] * n[3] + n[5],
    };
}

fn bitsOf(d: *Document, sd: Dict, key: []const u8, ok: []const u8) ?u8 {
    const v = d.resolve(sd.get(key) orelse return null).integer() orelse return null;
    for (ok) |b| if (v == b) return b;
    return null;
}

/// The stops of an axial or a radial shading along t from 0 to 1.
fn stopsOf(a: std.mem.Allocator, col: Color, f: function.Funcs, dom: [2]f64) ![]const Stop {
    var all: [samples + 1]Stop = undefined;
    for (&all, 0..) |*s, i| {
        const t = @as(f64, @floatFromInt(i)) / samples;
        s.* = .{ .t = t, .rgb = colorOf(col, f, &.{dom[0] + t * (dom[1] - dom[0])}) };
    }
    var out: std.ArrayList(Stop) = .empty;
    try out.append(a, all[0]);
    var last: usize = 0;
    for (1..samples) |i| {
        // Keep the stop when the line from the last kept stop to the next
        // one misses a color in between.
        const next = all[i + 1];
        const lo = all[last];
        var keep = false;
        for (last + 1..i + 1) |k| {
            const w: f32 = @floatCast((all[k].t - lo.t) / (next.t - lo.t));
            for (0..3) |ch| {
                const want = all[k].rgb[ch];
                const got = lo.rgb[ch] + w * (next.rgb[ch] - lo.rgb[ch]);
                if (@abs(want - got) > 1.0 / 255.0) keep = true;
            }
        }
        if (keep) {
            try out.append(a, all[i]);
            last = i;
        }
    }
    try out.append(a, all[samples]);
    return out.items;
}

const Bits = struct {
    data: []const u8,
    bit: u64 = 0,

    fn read(b: *Bits, n: u8) ?u32 {
        if (b.bit + n > @as(u64, b.data.len) * 8) return null;
        var v: u64 = 0;
        var left = n;
        while (left > 0) {
            const byte = b.data[@intCast(b.bit / 8)];
            const off: u8 = @intCast(b.bit % 8);
            const take: u8 = @min(left, 8 - off);
            const bits = (byte >> @intCast(8 - off - take)) & @as(u8, @intCast((@as(u16, 1) << @intCast(take)) - 1));
            v = v << @intCast(take) | bits;
            left -= take;
            b.bit += take;
        }
        return @intCast(v);
    }

    fn align8(b: *Bits) void {
        b.bit = (b.bit + 7) / 8 * 8;
    }
};

const Vertex = struct { p: [2]f64, c: [3]f32 };

const Mesh = struct {
    a: std.mem.Allocator,
    col: Color,
    fns: ?function.Funcs,
    m: M,
    r: Bits,
    bpc: u8,
    bpcomp: u8,
    bpf: u8 = 0,
    ncomp: usize,
    decode: [4 + 2 * function.max_out]f64 = undefined,

    fn value(me: *Mesh, bits: u8, lo: f64, hi: f64) ?f64 {
        const v = me.r.read(bits) orelse return null;
        const max: f64 = @floatFromInt((@as(u64, 1) << @intCast(bits)) - 1);
        return lo + @as(f64, @floatFromInt(v)) * (hi - lo) / max;
    }

    fn point(me: *Mesh) ?[2]f64 {
        const x = me.value(me.bpc, me.decode[0], me.decode[1]) orelse return null;
        const y = me.value(me.bpc, me.decode[2], me.decode[3]) orelse return null;
        return apply(me.m, x, y);
    }

    fn color(me: *Mesh) ?[3]f32 {
        var comp: [function.max_out]f64 = undefined;
        for (0..me.ncomp) |k| comp[k] = me.value(me.bpcomp, me.decode[4 + 2 * k], me.decode[5 + 2 * k]) orelse return null;
        return colorOf(me.col, me.fns, comp[0..me.ncomp]);
    }

    fn vertex(me: *Mesh) ?Vertex {
        const p = me.point() orelse return null;
        const c = me.color() orelse return null;
        me.r.align8();
        return .{ .p = p, .c = c };
    }

    fn tri(a: Vertex, b: Vertex, c: Vertex) Tri {
        return .{ .p = .{ a.p, b.p, c.p }, .c = .{ a.c, b.c, c.c } };
    }

    /// Type 4: a flag of 0 starts a triangle of three new vertices; 1 and
    /// 2 add a vertex to the edge bc or ac of the last one.
    fn free(me: *Mesh) ![]const Tri {
        var out: std.ArrayList(Tri) = .empty;
        var last: ?[3]Vertex = null;
        var count: usize = 0;
        while (count < max_vertices) : (count += 1) {
            const flag = me.r.read(me.bpf) orelse break;
            const v = me.vertex() orelse break;
            var t: [3]Vertex = undefined;
            switch (flag) {
                0 => {
                    _ = me.r.read(me.bpf) orelse break;
                    const v2 = me.vertex() orelse break;
                    _ = me.r.read(me.bpf) orelse break;
                    const v3 = me.vertex() orelse break;
                    t = .{ v, v2, v3 };
                },
                1 => t = .{ (last orelse break)[1], last.?[2], v },
                2 => t = .{ (last orelse break)[0], last.?[2], v },
                else => break,
            }
            try out.append(me.a, tri(t[0], t[1], t[2]));
            last = t;
        }
        return out.items;
    }

    /// Type 5: rows of `vpr` vertices, two triangles for each cell.
    fn lattice(me: *Mesh, vpr: usize) ![]const Tri {
        var out: std.ArrayList(Tri) = .empty;
        var prev = try me.a.alloc(Vertex, vpr);
        var row = try me.a.alloc(Vertex, vpr);
        var rows: usize = 0;
        while (rows * vpr < max_vertices) : (rows += 1) {
            for (row) |*v| v.* = me.vertex() orelse return out.items;
            if (rows > 0) for (0..vpr - 1) |j| {
                try out.append(me.a, tri(prev[j], prev[j + 1], row[j]));
                try out.append(me.a, tri(prev[j + 1], row[j + 1], row[j]));
            };
            std.mem.swap([]Vertex, &prev, &row);
        }
        return out.items;
    }

    /// Types 6 and 7. The points come in the order of the edges: p00 p01
    /// p02 p03 p13 p23 p33 p32 p31 p30 p20 p10, then for type 7 p11 p12
    /// p22 p21. A flag of 1, 2, or 3 takes the first 4 points and 2
    /// colors from an edge of the last patch.
    fn patches(me: *Mesh, tensor: bool) ![]const Patch {
        const order = [16]u8{ 0, 1, 2, 3, 7, 11, 15, 14, 13, 12, 8, 4, 5, 6, 10, 9 };
        var out: std.ArrayList(Patch) = .empty;
        var last: ?struct { e: [12][2]f64, c: [4][3]f32 } = null;
        while (out.items.len < max_patches) {
            const flag = me.r.read(me.bpf) orelse break;
            var e: [16][2]f64 = undefined;
            var c: [4][3]f32 = undefined;
            var first: usize = 0;
            var firstc: usize = 0;
            if (flag != 0) {
                const l = last orelse break;
                const at: usize = switch (flag) {
                    1 => 3,
                    2 => 6,
                    3 => 9,
                    else => break,
                };
                for (0..4) |k| e[k] = l.e[(at + k) % 12];
                c[0] = l.c[flag % 4];
                c[1] = l.c[(flag + 1) % 4];
                first = 4;
                firstc = 2;
            }
            const np: usize = if (tensor) 16 else 12;
            var bad = false;
            for (first..np) |k| e[k] = me.point() orelse {
                bad = true;
                break;
            };
            if (bad) break;
            for (firstc..4) |k| c[k] = me.color() orelse {
                bad = true;
                break;
            };
            if (bad) break;
            me.r.align8();
            var p: Patch = .{ .p = undefined, .c = c };
            for (0..np) |k| p.p[order[k]] = e[k];
            if (!tensor) coons(&p.p);
            try out.append(me.a, p);
            last = .{ .e = e[0..12].*, .c = c };
        }
        return out.items;
    }
};

/// The inner points of a Coons patch from its edges.
fn coons(p: *[16][2]f64) void {
    const P = struct {
        fn at(q: *const [16][2]f64, i: usize, j: usize, k: usize) f64 {
            return q[4 * i + j][k];
        }
    };
    for (0..2) |k| {
        const g = struct {
            q: *const [16][2]f64,
            k: usize,
            fn v(s: @This(), i: usize, j: usize) f64 {
                return P.at(s.q, i, j, s.k);
            }
        }{ .q = p, .k = k };
        const p11 = (-4 * g.v(0, 0) - g.v(3, 3) + 6 * (g.v(1, 0) + g.v(0, 1)) - 2 * (g.v(3, 0) + g.v(0, 3)) + 3 * (g.v(3, 1) + g.v(1, 3))) / 9;
        const p12 = (-4 * g.v(0, 3) - g.v(3, 0) + 6 * (g.v(0, 2) + g.v(1, 3)) - 2 * (g.v(0, 0) + g.v(3, 3)) + 3 * (g.v(1, 0) + g.v(3, 2))) / 9;
        const p21 = (-4 * g.v(3, 0) - g.v(0, 3) + 6 * (g.v(2, 0) + g.v(3, 1)) - 2 * (g.v(0, 0) + g.v(3, 3)) + 3 * (g.v(2, 3) + g.v(0, 1))) / 9;
        const p22 = (-4 * g.v(3, 3) - g.v(0, 0) + 6 * (g.v(2, 3) + g.v(3, 2)) - 2 * (g.v(3, 0) + g.v(0, 3)) + 3 * (g.v(0, 2) + g.v(2, 0))) / 9;
        p[5][k] = p11;
        p[6][k] = p12;
        p[9][k] = p21;
        p[10][k] = p22;
    }
}

test "a bilinear Coons patch has its inner points at the thirds" {
    var p: [16][2]f64 = undefined;
    for (0..4) |i| for (0..4) |j| {
        p[4 * i + j] = .{ @floatFromInt(j * 3), @floatFromInt(i * 3) };
    };
    p[5] = .{ 0, 0 };
    p[10] = .{ 0, 0 };
    coons(&p);
    try std.testing.expectEqual([2]f64{ 3, 3 }, p[5]);
    try std.testing.expectEqual([2]f64{ 6, 6 }, p[10]);
    try std.testing.expectEqual([2]f64{ 6, 3 }, p[6]);
}

test "the stops of a line keep only its ends" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const e: function.Func = .{ .domain = &.{ 0, 1 }, .range = null, .outs = 3, .kind = .{ .exp = .{ .c0 = &.{ 1, 0, 0 }, .c1 = &.{ 0, 0, 1 }, .n = 1 } } };
    const g = struct {
        fn rgb(_: *const anyopaque, v: []const f64) [3]f32 {
            return .{ @floatCast(v[0]), @floatCast(v[1]), @floatCast(v[2]) };
        }
    };
    const col: Color = .{ .ctx = undefined, .n = 3, .rgb = g.rgb };
    const fs: function.Funcs = .{ .fns = &.{&e} };
    const s = try stopsOf(a, col, fs, .{ 0, 1 });
    try std.testing.expectEqual(@as(usize, 2), s.len);
    // A curve (N 2) keeps more.
    const q: function.Func = .{ .domain = &.{ 0, 1 }, .range = null, .outs = 3, .kind = .{ .exp = .{ .c0 = &.{ 1, 0, 0 }, .c1 = &.{ 0, 0, 1 }, .n = 2 } } };
    const s2 = try stopsOf(a, col, .{ .fns = &.{&q} }, .{ 0, 1 });
    try std.testing.expect(s2.len > 4);
    try std.testing.expectEqual(@as(f64, 1), s2[s2.len - 1].t);
}

test "a free triangle mesh of 8 bits with a shared edge" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const g = struct {
        fn rgb(_: *const anyopaque, v: []const f64) [3]f32 {
            return .{ @floatCast(v[0]), @floatCast(v[0]), @floatCast(v[0]) };
        }
    };
    // flag x y gray, each a byte: a triangle, then a vertex on edge bc.
    const data = [_]u8{ 0, 0, 0, 0, 0, 255, 0, 255, 0, 0, 255, 255, 1, 255, 255, 0 };
    var me: Mesh = .{ .a = a, .col = .{ .ctx = undefined, .n = 1, .rgb = g.rgb }, .fns = null, .m = .{ 1, 0, 0, 1, 0, 0 }, .r = .{ .data = &data }, .bpc = 8, .bpcomp = 8, .bpf = 8, .ncomp = 1 };
    me.decode[0..6].* = .{ 0, 255, 0, 255, 0, 1 };
    const t = try me.free();
    try std.testing.expectEqual(@as(usize, 2), t.len);
    try std.testing.expectEqual([2]f64{ 255, 0 }, t[1].p[0]);
    try std.testing.expectEqual([2]f64{ 255, 255 }, t[1].p[2]);
    try std.testing.expectEqual(@as(f32, 0), t[1].c[2][0]);
    try std.testing.expectEqual(@as(f32, 1), t[1].c[1][0]);
}
