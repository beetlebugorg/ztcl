//! Turns the path data of SVG (the `d` attribute, and the path item of
//! the canvas of ztk) into the path operators of a PDF content stream.
//!
//! The reader follows the grammar of SVG 1.1 (section 8.3.9): the
//! commands M, L, H, V, C, S, Q, T, A, and Z in their absolute and
//! relative forms, numbers with an exponent, numbers with no separator
//! between them (`.5.5` is two numbers), and arc flags with no
//! separator. Pairs after a move are lines. A path must start with a
//! move.
//!
//! PDF has only lines and cubic curves, so each other segment becomes
//! one of them: a quadratic curve becomes the cubic curve of the same
//! shape (its control points at 2/3 of the way to the quadratic control
//! point), and an arc goes from its end points to its center (section
//! F.6.5 of SVG 1.1) and becomes one cubic curve for each part of at
//! most 90 degrees, with the control points at 4/3 tan(t/4) of the
//! radius along the tangents.
//!
//! Each point maps through an affine matrix [a b c d e f] before it goes
//! out, so a caller can turn the y axis of a picture for the page. The
//! curves of an arc come out of the points in the space of the path, so
//! a matrix that scales the two axes apart still gives the right shape.
//!
//! A number goes out with at most three decimals and no trailing zeros.
//! At the first error the output holds the operators of the segments
//! before it, as SVG draws a path up to its first error; `at` gives the
//! index in the data.
// Copyright (c) 2026 Jeremy Collins
// SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

pub const Error = error{ OutOfMemory, BadPath, Range };

/// The affine matrix [a b c d e f] of PDF: a point (x, y) goes to
/// (a x + c y + e, b x + d y + f).
pub const Matrix = [6]f64;

pub const identity: Matrix = .{ 1, 0, 0, 1, 0, 0 };

/// The largest coordinate that goes out, as the commands of `ztcl::pdf`
/// take.
const limit = 1e7;

/// Appends to `buf` the operators of the path `d`, with each point
/// mapped by `m`. On an error, `at` (when given) holds the index in `d`
/// where the reader stopped.
pub fn toPdf(a: std.mem.Allocator, buf: *std.ArrayList(u8), d: []const u8, m: Matrix, at: ?*usize) Error!void {
    var w: Writer = .{ .a = a, .buf = buf, .m = m };
    var lx: Lex = .{ .s = d };
    run(&w, &lx) catch |e| {
        if (at) |p| p.* = lx.i;
        return e;
    };
}

const Writer = struct {
    a: std.mem.Allocator,
    buf: *std.ArrayList(u8),
    m: Matrix,

    fn point(w: *Writer, x: f64, y: f64) Error!void {
        const m = w.m;
        try w.num(m[0] * x + m[2] * y + m[4]);
        try w.buf.append(w.a, ' ');
        try w.num(m[1] * x + m[3] * y + m[5]);
        try w.buf.append(w.a, ' ');
    }

    fn num(w: *Writer, v: f64) Error!void {
        if (!std.math.isFinite(v) or @abs(v) > limit) return error.Range;
        var tmp: [32]u8 = undefined;
        try w.buf.appendSlice(w.a, fmtNum(&tmp, v));
    }

    fn op(w: *Writer, s: []const u8) Error!void {
        try w.buf.appendSlice(w.a, s);
        try w.buf.append(w.a, '\n');
    }

    fn cubic(w: *Writer, x1: f64, y1: f64, x2: f64, y2: f64, x: f64, y: f64) Error!void {
        try w.point(x1, y1);
        try w.point(x2, y2);
        try w.point(x, y);
        try w.op("c");
    }
};

/// `v` with three decimals at most and no trailing zeros, and no minus
/// sign on a zero.
pub fn fmtNum(buf: *[32]u8, v: f64) []const u8 {
    var s: []const u8 = std.fmt.bufPrint(buf, "{d:.3}", .{v}) catch unreachable;
    if (std.mem.indexOfScalar(u8, s, '.') != null) {
        s = std.mem.trimEnd(u8, s, "0");
        s = std.mem.trimEnd(u8, s, ".");
    }
    if (std.mem.eql(u8, s, "-0")) return "0";
    return s;
}

const Lex = struct {
    s: []const u8,
    i: usize = 0,

    fn ws(l: *Lex) void {
        while (l.i < l.s.len) : (l.i += 1) switch (l.s[l.i]) {
            ' ', '\t', '\n', '\r', 0x0c => {},
            else => return,
        };
    }

    /// A comma with white space around it, or white space, or nothing.
    fn sep(l: *Lex) void {
        l.ws();
        if (l.i < l.s.len and l.s[l.i] == ',') {
            l.i += 1;
            l.ws();
        }
    }

    fn atNumber(l: *Lex) bool {
        l.ws();
        if (l.i >= l.s.len) return false;
        return switch (l.s[l.i]) {
            '0'...'9', '+', '-', '.' => true,
            else => false,
        };
    }

    fn number(l: *Lex) Error!f64 {
        l.ws();
        const start = l.i;
        if (l.i < l.s.len and (l.s[l.i] == '+' or l.s[l.i] == '-')) l.i += 1;
        const int = l.digits();
        var frac: usize = 0;
        if (l.i < l.s.len and l.s[l.i] == '.') {
            l.i += 1;
            frac = l.digits();
        }
        if (int + frac == 0) {
            l.i = start;
            return error.BadPath;
        }
        if (l.i < l.s.len and (l.s[l.i] == 'e' or l.s[l.i] == 'E')) {
            const e = l.i;
            l.i += 1;
            if (l.i < l.s.len and (l.s[l.i] == '+' or l.s[l.i] == '-')) l.i += 1;
            // An `e` with no digits is the start of no number: leave it.
            if (l.digits() == 0) l.i = e;
        }
        const v = std.fmt.parseFloat(f64, l.s[start..l.i]) catch {
            l.i = start;
            return error.BadPath;
        };
        if (!std.math.isFinite(v)) {
            l.i = start;
            return error.Range;
        }
        l.sep();
        return v;
    }

    fn digits(l: *Lex) usize {
        const start = l.i;
        while (l.i < l.s.len and std.ascii.isDigit(l.s[l.i])) l.i += 1;
        return l.i - start;
    }

    fn flag(l: *Lex) Error!bool {
        l.ws();
        if (l.i >= l.s.len) return error.BadPath;
        const v = switch (l.s[l.i]) {
            '0' => false,
            '1' => true,
            else => return error.BadPath,
        };
        l.i += 1;
        l.sep();
        return v;
    }
};

fn run(w: *Writer, l: *Lex) Error!void {
    var cmd: u8 = 0;
    // The current point, the start of the subpath, and the control point
    // that S and T reflect.
    var cx: f64 = 0;
    var cy: f64 = 0;
    var sx: f64 = 0;
    var sy: f64 = 0;
    var rx: f64 = 0;
    var ry: f64 = 0;
    while (true) {
        l.ws();
        if (l.i >= l.s.len) return;
        const ch = l.s[l.i];
        const prev = std.ascii.toUpper(cmd);
        if (std.ascii.isAlphabetic(ch)) {
            if (std.mem.indexOfScalar(u8, "MLHVCSQTAZ", std.ascii.toUpper(ch)) == null) return error.BadPath;
            if (cmd == 0 and std.ascii.toUpper(ch) != 'M') return error.BadPath;
            cmd = ch;
            l.i += 1;
        } else if (cmd == 0 or prev == 'Z' or !l.atNumber()) {
            return error.BadPath;
        }
        const rel = std.ascii.isLower(cmd);
        const bx = if (rel) cx else 0;
        const by = if (rel) cy else 0;
        const up = std.ascii.toUpper(cmd);
        // The reflected control point of S and T is the current point
        // after a segment of another kind.
        const smooth_c = prev == 'C' or prev == 'S';
        const smooth_q = prev == 'Q' or prev == 'T';
        switch (up) {
            'Z' => {
                try w.op("h");
                cx = sx;
                cy = sy;
                rx = cx;
                ry = cy;
                continue;
            },
            'M' => {
                cx = bx + try l.number();
                cy = by + try l.number();
                sx = cx;
                sy = cy;
                try w.point(cx, cy);
                try w.op("m");
                cmd = if (rel) 'l' else 'L';
            },
            'L', 'H', 'V' => {
                if (up != 'V') cx = bx + try l.number();
                if (up != 'H') cy = by + try l.number();
                try w.point(cx, cy);
                try w.op("l");
            },
            'C', 'S' => {
                var x1: f64 = undefined;
                var y1: f64 = undefined;
                if (up == 'C') {
                    x1 = bx + try l.number();
                    y1 = by + try l.number();
                } else if (smooth_c) {
                    x1 = 2 * cx - rx;
                    y1 = 2 * cy - ry;
                } else {
                    x1 = cx;
                    y1 = cy;
                }
                const x2 = bx + try l.number();
                const y2 = by + try l.number();
                const x = bx + try l.number();
                const y = by + try l.number();
                try w.cubic(x1, y1, x2, y2, x, y);
                rx = x2;
                ry = y2;
                cx = x;
                cy = y;
            },
            'Q', 'T' => {
                var qx: f64 = undefined;
                var qy: f64 = undefined;
                if (up == 'Q') {
                    qx = bx + try l.number();
                    qy = by + try l.number();
                } else if (smooth_q) {
                    qx = 2 * cx - rx;
                    qy = 2 * cy - ry;
                } else {
                    qx = cx;
                    qy = cy;
                }
                const x = bx + try l.number();
                const y = by + try l.number();
                try w.cubic(cx + 2.0 / 3.0 * (qx - cx), cy + 2.0 / 3.0 * (qy - cy), x + 2.0 / 3.0 * (qx - x), y + 2.0 / 3.0 * (qy - y), x, y);
                rx = qx;
                ry = qy;
                cx = x;
                cy = y;
            },
            'A' => {
                const arx = try l.number();
                const ary = try l.number();
                const phi = try l.number();
                const large = try l.flag();
                const sweep = try l.flag();
                const x = bx + try l.number();
                const y = by + try l.number();
                try arc(w, cx, cy, arx, ary, phi, large, sweep, x, y);
                cx = x;
                cy = y;
            },
            else => unreachable,
        }
        if (up != 'C' and up != 'S' and up != 'Q' and up != 'T') {
            rx = cx;
            ry = cy;
        }
    }
}

/// The arc of an ellipse from (x1, y1) to (x2, y2), as cubic curves
/// (SVG 1.1, sections F.6.5 and F.6.6).
fn arc(w: *Writer, x1: f64, y1: f64, rx0: f64, ry0: f64, phi_deg: f64, large: bool, sweep: bool, x2: f64, y2: f64) Error!void {
    if (x1 == x2 and y1 == y2) return;
    var rx = @abs(rx0);
    var ry = @abs(ry0);
    if (rx == 0 or ry == 0) {
        try w.point(x2, y2);
        return w.op("l");
    }
    const phi = std.math.degreesToRadians(@mod(phi_deg, 360));
    const cos = @cos(phi);
    const sin = @sin(phi);
    const dx = (x1 - x2) / 2;
    const dy = (y1 - y2) / 2;
    const x1p = cos * dx + sin * dy;
    const y1p = -sin * dx + cos * dy;
    // Radii too small for the end points grow to just reach them.
    const lambda = (x1p * x1p) / (rx * rx) + (y1p * y1p) / (ry * ry);
    if (lambda > 1) {
        rx *= @sqrt(lambda);
        ry *= @sqrt(lambda);
    }
    const num = rx * rx * ry * ry - rx * rx * y1p * y1p - ry * ry * x1p * x1p;
    const den = rx * rx * y1p * y1p + ry * ry * x1p * x1p;
    var coef = @sqrt(@max(0, num / den));
    if (large == sweep) coef = -coef;
    const cxp = coef * rx * y1p / ry;
    const cyp = -coef * ry * x1p / rx;
    const ccx = cos * cxp - sin * cyp + (x1 + x2) / 2;
    const ccy = sin * cxp + cos * cyp + (y1 + y2) / 2;
    const ux = (x1p - cxp) / rx;
    const uy = (y1p - cyp) / ry;
    const vx = (-x1p - cxp) / rx;
    const vy = (-y1p - cyp) / ry;
    const t1 = std.math.atan2(uy, ux);
    var dt = std.math.atan2(ux * vy - uy * vx, ux * vx + uy * vy);
    if (!sweep and dt > 0) dt -= 2 * std.math.pi;
    if (sweep and dt < 0) dt += 2 * std.math.pi;
    const n: usize = @intFromFloat(@max(1, @ceil(@abs(dt) / (std.math.pi / 2.0) - 1e-9)));
    const seg = dt / @as(f64, @floatFromInt(n));
    const k = 4.0 / 3.0 * @tan(seg / 4);
    const E = struct {
        cx: f64,
        cy: f64,
        rx: f64,
        ry: f64,
        cos: f64,
        sin: f64,
        fn x(e: @This(), u: f64, v: f64) f64 {
            return e.cx + e.rx * e.cos * u - e.ry * e.sin * v;
        }
        fn y(e: @This(), u: f64, v: f64) f64 {
            return e.cy + e.rx * e.sin * u + e.ry * e.cos * v;
        }
    };
    const e: E = .{ .cx = ccx, .cy = ccy, .rx = rx, .ry = ry, .cos = cos, .sin = sin };
    var a = t1;
    for (0..n) |i| {
        const b = a + seg;
        const ca = @cos(a);
        const sa = @sin(a);
        const cb = @cos(b);
        const sb = @sin(b);
        const p1 = ca - k * sa;
        const q1 = sa + k * ca;
        const p2 = cb + k * sb;
        const q2 = sb - k * cb;
        const last = i == n - 1;
        try w.cubic(e.x(p1, q1), e.y(p1, q1), e.x(p2, q2), e.y(p2, q2), if (last) x2 else e.x(cb, sb), if (last) y2 else e.y(cb, sb));
        a = b;
    }
}

fn check(d: []const u8, want: []const u8) !void {
    const a = std.testing.allocator;
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(a);
    try toPdf(a, &buf, d, identity, null);
    try std.testing.expectEqualStrings(want, buf.items);
}

fn checkError(d: []const u8, want: Error, at: usize, ops: []const u8) !void {
    const a = std.testing.allocator;
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(a);
    var i: usize = 0;
    try std.testing.expectError(want, toPdf(a, &buf, d, identity, &i));
    try std.testing.expectEqual(at, i);
    try std.testing.expectEqualStrings(ops, buf.items);
}

test "lines, moves, and the relative forms" {
    try check("M10 20 L30 40 H50 V60 Z", "10 20 m\n30 40 l\n50 40 l\n50 60 l\nh\n");
    try check("m10,20 l5 5 h-5 v-5 z m1 1 2 2", "10 20 m\n15 25 l\n10 25 l\n10 20 l\nh\n11 21 m\n13 23 l\n");
    try check("M1 2 3 4 5 6", "1 2 m\n3 4 l\n5 6 l\n");
    try check("", "");
}

test "numbers with an exponent and with no separator" {
    try check("M1e1-2L.5.5", "10 -2 m\n0.5 0.5 l\n");
    try check("M0.1234 -0.0001", "0.123 0 m\n");
    try check("M1E+2,1e-1", "100 0.1 m\n");
}

test "curves: C, S reflects, Q and T become cubics" {
    try check("M0 0 C1 2 3 4 5 6 S9 10 11 12", "0 0 m\n1 2 3 4 5 6 c\n7 8 9 10 11 12 c\n");
    try check("M0 0 S3 4 5 6", "0 0 m\n0 0 3 4 5 6 c\n");
    try check("M0 0 Q3 3 6 0", "0 0 m\n2 2 4 2 6 0 c\n");
    try check("M0 0 Q3 3 6 0 T12 0", "0 0 m\n2 2 4 2 6 0 c\n8 -2 10 -2 12 0 c\n");
    try check("M0 0 L6 0 T12 0", "0 0 m\n6 0 l\n6 0 8 0 12 0 c\n");
}

test "an arc becomes cubics of 90 degrees at most" {
    // A quarter of a circle of radius 10 around (0, 0).
    try check("M10 0 A10 10 0 0 1 0 10", "10 0 m\n10 5.523 5.523 10 0 10 c\n");
    // A half circle: two parts; the flags need no separator.
    try check("M0 0a5 5 0 0110 0", "0 0 m\n0 -2.761 2.239 -5 5 -5 c\n7.761 -5 10 -2.761 10 0 c\n");
    // A zero radius is a line, and the same end point is no segment.
    try check("M0 0 A0 5 0 0 1 3 4 A1 1 0 0 0 3 4", "0 0 m\n3 4 l\n");
    // Radii too small grow to reach the end points.
    try check("M0 0 A1 1 0 0 1 10 0", "0 0 m\n0 -2.761 2.239 -5 5 -5 c\n7.761 -5 10 -2.761 10 0 c\n");
}

test "the matrix maps each point" {
    const a = std.testing.allocator;
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(a);
    // Turn the y axis around in a box of height 100, at twice the size.
    try toPdf(a, &buf, "M1 2 L3 4", .{ 2, 0, 0, -2, 0, 100 }, null);
    try std.testing.expectEqualStrings("2 96 m\n6 92 l\n", buf.items);
}

test "an error stops the path where it is" {
    try checkError("L1 2", error.BadPath, 0, "");
    try checkError("M1 2 L3", error.BadPath, 7, "1 2 m\n");
    try checkError("M1 2 Z 3 4", error.BadPath, 7, "1 2 m\nh\n");
    try checkError("M1 2 X", error.BadPath, 5, "1 2 m\n");
    try checkError("M0 0 A1 1 0 2 1 3 4", error.BadPath, 12, "0 0 m\n");
    try checkError("M1e400 0", error.Range, 1, "");
    try checkError("M1e8 0", error.Range, 6, "");
}
