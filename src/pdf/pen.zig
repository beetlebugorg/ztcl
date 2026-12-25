//! The pen of the outlines of glyphs: the parsers of the font programs
//! (glyph.zig, cff.zig, type1.zig) draw with it in the space of the
//! glyph, and it puts each point in the space of the page by its matrix,
//! as a segment of the display list. A move closes the open subpath
//! first, since a glyph fills each contour as closed. A quadratic of
//! TrueType becomes the cubic with the same curve: its controls are at
//! two thirds of the way from each end to the control point.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

pub const M = [6]f64;

pub const Seg = union(enum) {
    move: [2]f64,
    line: [2]f64,
    curve: [6]f64,
    close,
};

/// The most segments of one glyph.
pub const max_segs = 1 << 16;

pub const Error = error{ OutOfMemory, BadFont };

pub const Pen = struct {
    a: std.mem.Allocator,
    out: std.ArrayList(Seg) = .empty,
    /// The glyph space to the page.
    m: M,
    open: bool = false,
    /// The current point, in the space of the glyph.
    x: f64 = 0,
    y: f64 = 0,
    /// The work of the parser: the operators of a charstring, or the
    /// contours, points, and components of a TrueType glyph.
    ops: u64 = 0,

    fn put(p: *Pen, s: Seg) Error!void {
        if (p.out.items.len >= max_segs) return error.BadFont;
        try p.out.append(p.a, s);
    }

    pub fn at(p: *const Pen, x: f64, y: f64) [2]f64 {
        const m = p.m;
        return .{ x * m[0] + y * m[2] + m[4], x * m[1] + y * m[3] + m[5] };
    }

    pub fn move(p: *Pen, x: f64, y: f64) Error!void {
        try p.close();
        p.x = x;
        p.y = y;
        try p.put(.{ .move = p.at(x, y) });
        p.open = true;
    }

    pub fn line(p: *Pen, x: f64, y: f64) Error!void {
        if (!p.open) try p.move(p.x, p.y);
        p.x = x;
        p.y = y;
        try p.put(.{ .line = p.at(x, y) });
    }

    pub fn curve(p: *Pen, x1: f64, y1: f64, x2: f64, y2: f64, x3: f64, y3: f64) Error!void {
        if (!p.open) try p.move(p.x, p.y);
        const a = p.at(x1, y1);
        const b = p.at(x2, y2);
        const c = p.at(x3, y3);
        p.x = x3;
        p.y = y3;
        try p.put(.{ .curve = .{ a[0], a[1], b[0], b[1], c[0], c[1] } });
    }

    /// A quadratic from the current point.
    pub fn quad(p: *Pen, qx: f64, qy: f64, x: f64, y: f64) Error!void {
        const k = 2.0 / 3.0;
        try p.curve(p.x + k * (qx - p.x), p.y + k * (qy - p.y), x + k * (qx - x), y + k * (qy - y), x, y);
    }

    pub fn close(p: *Pen) Error!void {
        if (!p.open) return;
        p.open = false;
        try p.put(.close);
    }
};

test "a quadratic becomes a cubic with controls at two thirds" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var p: Pen = .{ .a = arena.allocator(), .m = .{ 1, 0, 0, 1, 10, 0 } };
    try p.move(0, 0);
    try p.quad(3, 3, 6, 0);
    try p.move(1, 1);
    try std.testing.expectEqual(@as(usize, 4), p.out.items.len);
    try std.testing.expectEqual([6]f64{ 12, 2, 14, 2, 16, 0 }, p.out.items[1].curve);
    try std.testing.expect(p.out.items[2] == .close);
}
