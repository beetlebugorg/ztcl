//! The primitives of the integer raster spec of ztk (its
//! docs/dev/raster-spec.md) on the QPU: the record of a primitive, the
//! same bytes as `raster.prim.Prim` of ztk, and the uniforms of the
//! shader of each kind (`shaders/prim_*.tcl`). The V3D driver of the Pi
//! and the tests of ztk both build their uniforms here, so the two agree.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

pub const Kind = enum(u8) { fill, mask, lcd, tex, texmask, bilin, erase, rbox };

pub const Step = extern struct { mag: u32 = 0, neg: u32 = 0 };

pub const Prim = extern struct {
    x0: u16,
    y0: u16,
    x1: u16,
    y1: u16,
    kind: Kind,
    a: u8,
    edge: u8 = 0,
    _pad: u8 = 0,
    color: [4]u8 = .{ 0, 0, 0, 0 },
    m_addr: u64 = 0,
    m_sx: u32 = 0,
    m_sy: u32 = 0,
    t_addr: u64 = 0,
    t_w: u16 = 0,
    t_h: u16 = 0,
    t_stride: u32 = 0,
    tu0: i32 = 0,
    tv0: i32 = 0,
    ux: Step = .{},
    uy: Step = .{},
    vx: Step = .{},
    vy: Step = .{},
};

/// The text of each shader: the procs of the spec, then its own.
pub const prelude = @embedFile("shaders/prim.tcl");
pub const texts = struct {
    pub const fill = prelude ++ @embedFile("shaders/prim_fill.tcl");
    pub const mask = prelude ++ @embedFile("shaders/prim_mask.tcl");
    pub const lcd = prelude ++ @embedFile("shaders/prim_lcd.tcl");
    pub const tex = prelude ++ @embedFile("shaders/prim_tex.tcl");
    pub const texmask = prelude ++ @embedFile("shaders/prim_texmask.tcl");
    pub const bilin = prelude ++ @embedFile("shaders/prim_bilin.tcl");
    pub const erase = prelude ++ @embedFile("shaders/prim_erase.tcl");
    pub const rbox = prelude ++ @embedFile("shaders/prim_rbox.tcl");
};

/// The shader of a kind, in the order of `Kind` and of `texts`.
pub fn shaderIndex(k: Kind) usize {
    return @backingInt(k);
}

pub const max_uniforms = 26;

/// The uniforms of P in OUT, and their count. BUS gives the bus address
/// of an address of memory; SH the bit of each channel in the word of the
/// tile (r, g, b, a); AF 1 for a target with alpha.
pub fn uniforms(p: *const Prim, bus: *const fn (u64) u32, sh: [4]u32, af: u32, out: *[max_uniforms]u32) usize {
    const c = p.color;
    const v: []const u32 = switch (p.kind) {
        .erase => &.{ p.a, bus(p.m_addr), p.m_sx, p.m_sy, p.x0, p.y0 },
        .fill => &.{ c[0], c[1], c[2], p.a, sh[0], sh[1], sh[2], sh[3], af },
        .rbox => &.{ c[0], c[1], c[2], c[3], p.m_sx & 255, (p.m_sx >> 8) & 255, (p.m_sx >> 16) & 255, p.m_sx >> 24, sh[0], sh[1], sh[2], sh[3], af, @bitCast(p.tu0), @bitCast(p.tv0), p.ux.mag, p.ux.neg, p.uy.mag, p.uy.neg, p.vx.mag },
        .mask, .lcd => &.{ c[0], c[1], c[2], p.a, sh[0], sh[1], sh[2], sh[3], af, bus(p.m_addr), p.m_sx, p.m_sy, p.x0, p.y0 },
        .tex, .texmask, .bilin => &.{
            p.a,           sh[0],    sh[1],    sh[2],      sh[3],           af,              p.x0,                                                               p.y0,
            bus(p.t_addr), p.t_w,    p.t_h,    p.t_stride, @bitCast(p.tu0), @bitCast(p.tv0), p.ux.mag,                                                           p.ux.neg,
            p.uy.mag,      p.uy.neg, p.vx.mag, p.vx.neg,   p.vy.mag,        p.vy.neg,        if (p.kind == .bilin) p.edge else @intFromBool(p.kind == .texmask), if (p.kind == .texmask) bus(p.m_addr) else 0,
            p.m_sx,        p.m_sy,
        },
    };
    @memcpy(out[0..v.len], v);
    return v.len;
}

test "the size of a primitive" {
    try std.testing.expectEqual(@as(usize, 88), @sizeOf(Prim));
}
