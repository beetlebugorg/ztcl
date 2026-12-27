//! The ICC profile of sRGB, for the output intent of a PDF/A file.
//!
//! The build computes the profile from the numbers of IEC 61966-2-1: the
//! chromaticities of the primaries, the white point D65, and the curve.
//! The colors of a profile are relative to the white point D50, so the
//! Bradford matrix adapts the primaries (ICC.1:2010, annex E). The result
//! is a display profile of version 4.2 with a matrix and one curve of
//! three channels (ICC.1:2010, 8.3.3). No file of another party is in it.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

const M3 = [3][3]f64;
const V3 = [3]f64;

/// The white point of the profile connection space (ICC.1:2010, 7.2.16).
const d50: V3 = .{ 0.9642, 1.0, 0.8249 };
const d65 = xyz(0.3127, 0.3290);

/// The matrix from XYZ to the cone responses of Bradford.
const bradford: M3 = .{
    .{ 0.8951, 0.2664, -0.1614 },
    .{ -0.7502, 1.7135, 0.0367 },
    .{ 0.0389, -0.0685, 1.0296 },
};

/// The XYZ of a chromaticity, with Y = 1.
fn xyz(x: f64, y: f64) V3 {
    return .{ x / y, 1, (1 - x - y) / y };
}

fn apply(m: M3, v: V3) V3 {
    var r: V3 = undefined;
    for (&r, m) |*o, row| o.* = row[0] * v[0] + row[1] * v[1] + row[2] * v[2];
    return r;
}

fn mul(a: M3, b: M3) M3 {
    var r: M3 = undefined;
    for (0..3) |i| for (0..3) |j| {
        r[i][j] = a[i][0] * b[0][j] + a[i][1] * b[1][j] + a[i][2] * b[2][j];
    };
    return r;
}

fn inverse(m: M3) M3 {
    var r: M3 = undefined;
    // The cofactor of each entry, with the indexes modulo 3.
    for (0..3) |i| for (0..3) |j| {
        const p = m[(j + 1) % 3][(i + 1) % 3] * m[(j + 2) % 3][(i + 2) % 3];
        const q = m[(j + 1) % 3][(i + 2) % 3] * m[(j + 2) % 3][(i + 1) % 3];
        r[i][j] = p - q;
    };
    const det = m[0][0] * r[0][0] + m[0][1] * r[1][0] + m[0][2] * r[2][0];
    for (&r) |*row| for (row) |*v| {
        v.* /= det;
    };
    return r;
}

/// The matrix with `v` on its diagonal.
fn diagonal(v: V3) M3 {
    return .{ .{ v[0], 0, 0 }, .{ 0, v[1], 0 }, .{ 0, 0, v[2] } };
}

/// The Bradford adaptation from D65 to D50.
fn adaptation() M3 {
    const from = apply(bradford, d65);
    const to = apply(bradford, d50);
    return mul(inverse(bradford), mul(diagonal(.{ to[0] / from[0], to[1] / from[1], to[2] / from[2] }), bradford));
}

/// The XYZ of the red, green, and blue primaries in the columns, relative
/// to D50.
fn primaries() M3 {
    const r = xyz(0.64, 0.33);
    const g = xyz(0.30, 0.60);
    const b = xyz(0.15, 0.06);
    const p: M3 = .{ .{ r[0], g[0], b[0] }, .{ r[1], g[1], b[1] }, .{ r[2], g[2], b[2] } };
    return mul(adaptation(), mul(p, diagonal(apply(inverse(p), d65))));
}

fn be32(v: u32) [4]u8 {
    return .{ @truncate(v >> 24), @truncate(v >> 16), @truncate(v >> 8), @truncate(v) };
}

/// An s15Fixed16Number.
fn fixed(v: f64) [4]u8 {
    return be32(@bitCast(@as(i32, @intFromFloat(@round(v * 65536)))));
}

fn xyzTag(v: V3) []const u8 {
    return "XYZ \x00\x00\x00\x00" ++ fixed(v[0]) ++ fixed(v[1]) ++ fixed(v[2]);
}

/// A multiLocalizedUnicode tag of one string of ASCII, for en-US.
fn text(comptime s: []const u8) []const u8 {
    var u: []const u8 = "mluc\x00\x00\x00\x00" ++ be32(1) ++ be32(12) ++ "enUS" ++ be32(2 * s.len) ++ be32(28);
    for (s) |c| u = u ++ [2]u8{ 0, c };
    return u;
}

/// The profile: the header, the table of the tags, and the tags, each
/// from a multiple of 4.
pub const srgb: []const u8 = blk: {
    @setEvalBranchQuota(20_000);
    const m = primaries();
    const c = adaptation();
    var chad: []const u8 = "sf32\x00\x00\x00\x00";
    for (c) |row| for (row) |v| {
        chad = chad ++ fixed(v);
    };
    // The curve of type 3: (a x + b) ^ g from d on, and c x below d.
    const curve = "para\x00\x00\x00\x00\x00\x03\x00\x00" ++ fixed(2.4) ++ fixed(1.0 / 1.055) ++ fixed(0.055 / 1.055) ++ fixed(1.0 / 12.92) ++ fixed(0.04045);
    const Tag = struct { names: []const *const [4]u8, data: []const u8 };
    const tags = [_]Tag{
        .{ .names = &.{"desc"}, .data = text("sRGB IEC61966-2.1") },
        .{ .names = &.{"cprt"}, .data = text("No copyright, use freely") },
        .{ .names = &.{"wtpt"}, .data = xyzTag(d50) },
        .{ .names = &.{"chad"}, .data = chad },
        .{ .names = &.{"rXYZ"}, .data = xyzTag(.{ m[0][0], m[1][0], m[2][0] }) },
        .{ .names = &.{"gXYZ"}, .data = xyzTag(.{ m[0][1], m[1][1], m[2][1] }) },
        .{ .names = &.{"bXYZ"}, .data = xyzTag(.{ m[0][2], m[1][2], m[2][2] }) },
        .{ .names = &.{ "rTRC", "gTRC", "bTRC" }, .data = curve },
    };
    var count: u32 = 0;
    for (tags) |t| count += t.names.len;
    var table: []const u8 = &be32(count);
    var body: []const u8 = "";
    const start = 128 + 4 + 12 * count;
    for (tags) |t| {
        for (t.names) |n| table = table ++ n.* ++ be32(start + body.len) ++ be32(t.data.len);
        body = body ++ t.data;
        while (body.len % 4 != 0) body = body ++ [1]u8{0};
    }
    const head = be32(start + body.len) ++ "\x00\x00\x00\x00\x04\x20\x00\x00" ++ "mntrRGB XYZ " ++
        // The date 2026-12-21, then the signature.
        "\x07\xea\x00\x0c\x00\x15\x00\x00\x00\x00\x00\x00" ++ "acsp" ++
        // The platform, the flags, the maker, the model, the attributes,
        // and the intent (perceptual).
        @as([28]u8, @splat(0)) ++
        fixed(d50[0]) ++ fixed(d50[1]) ++ fixed(d50[2]) ++
        // The creator, the ID, and the reserved bytes.
        @as([48]u8, @splat(0));
    std.debug.assert(head.len == 128);
    break :blk head ++ table ++ body;
};

fn tagOf(name: *const [4]u8) ?[]const u8 {
    const n = std.mem.readInt(u32, srgb[128..132], .big);
    for (0..n) |i| {
        const e = srgb[132 + 12 * i ..][0..12];
        if (!std.mem.eql(u8, e[0..4], name)) continue;
        return srgb[std.mem.readInt(u32, e[4..8], .big)..][0..std.mem.readInt(u32, e[8..12], .big)];
    }
    return null;
}

test "icc: the sRGB profile has the primaries of sRGB relative to D50" {
    try std.testing.expectEqual(srgb.len, std.mem.readInt(u32, srgb[0..4], .big));
    // The primaries of the sRGB matrix for D50, to 3 places.
    const want = [_]struct { *const [4]u8, V3 }{
        .{ "rXYZ", .{ 0.4361, 0.2225, 0.0139 } },
        .{ "gXYZ", .{ 0.3851, 0.7169, 0.0971 } },
        .{ "bXYZ", .{ 0.1431, 0.0606, 0.7141 } },
    };
    var sum: V3 = .{ 0, 0, 0 };
    for (want) |w| {
        const data = tagOf(w[0]).?;
        for (w[1], &sum, 0..) |v, *s, i| {
            const got = @as(f64, @floatFromInt(std.mem.readInt(i32, data[8 + 4 * i ..][0..4], .big))) / 65536;
            try std.testing.expectApproxEqAbs(v, got, 0.0005);
            s.* += got;
        }
    }
    // White is the sum of the three.
    for (d50, sum) |v, s| try std.testing.expectApproxEqAbs(v, s, 0.0001);
    try std.testing.expectEqualStrings("para", tagOf("bTRC").?[0..4]);
}
