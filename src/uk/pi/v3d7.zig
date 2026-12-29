//! The lists of commands for the V3D 7.1 block of the Raspberry Pi 5, which
//! fill rectangles of one color each into an image. This part only writes
//! memory, so it runs on any computer: `build` gives the places of the two
//! lists, and a caller hands them to the hardware (registers without Linux,
//! or the DRM driver of Linux in `v3d7try.zig`).
//!
//! The chip renders in tiles of 64 by 64 pixels, in two passes. The binner
//! sorts the triangles into a list for each tile. The renderer clears each
//! tile, draws its list, and stores it to the image.
//!
//! Broadcom has no public manual of this block. The numbers of the packets
//! come from the open Mesa driver (MIT), from the lists that it printed for
//! one box on a Pi 5, and so do the words of the three shaders.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

/// A rectangle (x0, y0) to (x1, y1), x1 and y1 not included, and its color:
/// the 4 bytes R, G, B, A.
pub const Fill = extern struct { x0: u16, y0: u16, x1: u16, y1: u16, rgba: [4]u8 };

pub const Target = struct {
    /// The address that the chip uses.
    addr: u32,
    width: u32,
    height: u32,
    /// The bytes of a row.
    stride: u32,
    /// The image has B, G, R, A in memory.
    bgra: bool = false,
    /// The tiles to draw, each as its row * columns + its column, or null for
    /// all. The others keep their pixels. The image then has at most 255 tiles.
    only: ?[]const u16 = null,
};

/// What the chip needs for a job.
pub const Job = struct { bin: [2]u32, render: [2]u32, tile_memory: u32, tile_memory_size: u32, tile_state: u32 };

/// The three programs of the chip: a pixel, a vertex, and a vertex for the
/// binner.
const fill_fs = [_]u64{
    0x39013186bb03f000,
    0x5501d146bb103000,
    0x55228206051c3005,
    0x552342c905283008,
    0x5400038c0534300b,
    0x3800218f0503f00e,
    0x382031873503f189,
    0x380031873503f30f,
    0x38003186bb03f000,
    0x0000000000000000,
};
const fill_vs = [_]u64{
    0x39813186bb03f000,
    0x38403186bb03f000,
    0x38402185bc03f000,
    0x3981e186bc03f000,
    0x39826188bc03f1c0,
    0x3983218abc03f240,
    0x3840218bbc03f100,
    0x5440038dbc2c0300,
    0x544003c0be3401c5,
    0x38002180be03f246,
    0x38402180be03f008,
    0x38402180be03f00a,
    0x3984a190f503f387,
    0x38002191f503f3c7,
    0x38402180be03f010,
    0x3984e180be03f311,
    0x38602180be03f012,
    0x38002180be03f013,
    0x38003186bb03f000,
    0x0000000000000000,
};
const fill_cs = [_]u64{
    0x39813186bb03f000,
    0x39817186bb03f000,
    0x3981e186bc03f140,
    0x38402188bc03f1c0,
    0x54400240be180146,
    0x54400280be2001c8,
    0x39832180be03f004,
    0x3840218bf503f247,
    0x38402180be03f00c,
    0x38602180be03f00b,
    0x3800218df503f287,
    0x38002180be03f00d,
};

/// A program of the chip: its words, and the constants in the order in which
/// it reads them. An input is a word of the item.
pub const Program = struct {
    code: []const u64,
    consts: []const Const,
    /// Bits of the shader record.
    flags: u32 = 0,

    pub const Const = union(enum) { value: u32, input: u8, half_width, half_height };
};
/// Programs in the memory of the chip.
pub const Loaded = struct { list: []const Program, vertex: *const Program, bin_vertex: *const Program, at: [32]u32, vertex_at: u32, bin_vertex_at: u32 };

/// Puts the pixel programs LIST and the two for corners into MEM, which the
/// chip sees at BASE. They read x and y of a corner, and nothing else.
pub fn load(mem: []u8, base: u32, list: []const Program, vertex: *const Program, bin_vertex: *const Program) Loaded {
    var l: List = .{ .mem = mem, .base = base };
    var r: Loaded = .{ .list = list, .vertex = vertex, .bin_vertex = bin_vertex, .at = @splat(0), .vertex_at = 0, .bin_vertex_at = 0 };
    for (list, r.at[0..list.len]) |p, *a| a.* = l.program(p.code);
    r.vertex_at = l.program(vertex.code);
    r.bin_vertex_at = l.program(bin_vertex.code);
    l.put(&@as([128]u8, @splat(0)));
    return r;
}

/// A rectangle for a program, with the words that it reads.
pub const Item = struct { rect: [4]u16, program: u8, uniforms: []const u32 };

const List = struct {
    mem: []u8,
    base: u32,
    at: usize = 0,

    fn put(l: *List, b: []const u8) void {
        @memcpy(l.mem[l.at..][0..b.len], b);
        l.at += b.len;
    }
    fn op(l: *List, code: u8, comptime T: type, v: T) void {
        l.put(&.{code});
        l.int(T, v);
    }
    fn int(l: *List, comptime T: type, v: T) void {
        std.mem.writeInt(T, l.mem[l.at..][0..@divExact(@bitSizeOf(T), 8)], v, .little);
        l.at += @divExact(@bitSizeOf(T), 8);
    }
    fn float(l: *List, v: f32) void {
        l.int(u32, @bitCast(v));
    }
    /// Stores the tile as rows of 32-bit pixels.
    fn store(l: *List, t: Target, kind: Kind) void {
        l.put(&.{ 0x1d, 0x00 });
        l.put(if (kind == .fills) &.{ 0xb0, if (t.bgra) 0x11 else 0x01 } else &.{ 0x20, if (t.bgra) 0x12 else 0x02 });
        // The stride begins at bit 28, and the height (0) at bit 48.
        l.int(u40, @as(u40, t.stride) << 4);
        l.int(u32, t.addr);
    }
    fn program(l: *List, code: []const u64) u32 {
        const at = l.alignTo(16);
        for (code) |x| l.int(u64, x);
        return at;
    }
    fn constants(l: *List, p: *const Program, in: []const u32, t: Target) u32 {
        const at = l.alignTo(4);
        for (p.consts) |c| switch (c) {
            .value => |v| l.int(u32, v),
            .input => |i| l.int(u32, in[i]),
            .half_width => l.float(@as(f32, @floatFromInt(t.width)) * 32),
            .half_height => l.float(@as(f32, @floatFromInt(t.height)) * 32),
        };
        return at;
    }
    fn alignTo(l: *List, n: usize) u32 {
        while ((l.base + l.at) % n != 0) {
            l.mem[l.at] = 0;
            l.at += 1;
        }
        return l.here();
    }
    fn here(l: *const List) u32 {
        return l.base + @as(u32, @intCast(l.at));
    }
};

/// The tile memory has fractions for `fills`, and whole numbers for `items`,
/// whose programs read it.
const Kind = enum { fills, items };

fn tiles(n: u32) u32 {
    return (n + 63) / 64;
}
/// The bytes of memory for a job with N rectangles.
pub fn size(t: Target, n: usize) usize {
    const all = tiles(t.width) * tiles(t.height);
    return 0x4000 + n * 72 + 8192 + tileMemory(t) + @as(usize, all) * 256 + 8192;
}
fn tileMemory(t: Target) u32 {
    // 128 bytes for each tile, and blocks of 64 for the tiles with more.
    return std.mem.alignForward(u32, tiles(t.width) * tiles(t.height) * 128, 4096) + 512 * 1024;
}

/// Writes a job into MEM, which the chip sees at BASE (a multiple of 4096):
/// a clear with the color CLEAR (R, G, B, A), then FILLS in their order.
/// MEM has `size` bytes.
pub fn build(mem: []u8, base: u32, t: Target, clear: [4]u8, fills: []const Fill) Job {
    std.debug.assert(base % 4096 == 0 and mem.len >= size(t, fills.len));
    std.debug.assert(t.width > 0 and t.height > 0 and t.width <= 4096 and t.height <= 4096);
    var l: List = .{ .mem = mem, .base = base };
    const w: f32 = @floatFromInt(t.width);
    const h: f32 = @floatFromInt(t.height);

    // The programs. The chip reads some words ahead, so zeros follow.
    const fs = l.alignTo(16);
    for (fill_fs) |x| l.int(u64, x);
    const vs = l.alignTo(16);
    for (fill_vs) |x| l.int(u64, x);
    const cs = l.alignTo(16);
    for (fill_cs) |x| l.int(u64, x);
    l.put(&@as([128]u8, @splat(0)));

    // Their constants, in the order in which the programs read them: numbers
    // of inputs and outputs, and half the size of the view in 1/64 pixel.
    const half: f32 = 0.5;
    const one: f32 = 1;
    const vs_const = l.alignTo(16);
    for ([_]u32{ 0, 2, 3, 4, 5, 1, @bitCast(w * 32), @bitCast(h * 32), 6, 7, 0, @bitCast(half), 2, @bitCast(one), 3 }) |x| l.int(u32, x);
    const cs_const = l.here();
    for ([_]u32{ 0, 0, 1, @bitCast(w * 32), @bitCast(h * 32), 2, @bitCast(one), 3, 4, 5 }) |x| l.int(u32, x);

    // The corners: x and y from -1 to 1, and the color.
    const corners = l.alignTo(16);
    for (fills) |f| {
        const x0 = @as(f32, @floatFromInt(f.x0)) * 2 / w - 1;
        const y0 = @as(f32, @floatFromInt(f.y0)) * 2 / h - 1;
        const x1 = @as(f32, @floatFromInt(f.x1)) * 2 / w - 1;
        const y1 = @as(f32, @floatFromInt(f.y1)) * 2 / h - 1;
        for ([_][2]f32{ .{ x0, y0 }, .{ x1, y0 }, .{ x0, y1 }, .{ x1, y0 }, .{ x1, y1 }, .{ x0, y1 } }) |c| {
            l.float(c[0]);
            l.float(c[1]);
            l.put(&f.rgba);
        }
    }

    // The shader record, and its two inputs.
    const record = l.alignTo(32);
    l.put(&.{ 0x02, 0x80, 0x20, 0x04, 0x01, 0x00, 0x01, 0x00 });
    for ([_]u32{ fs | 1, vs_const, vs | 3, vs_const, cs | 3, cs_const }) |x| l.int(u32, x);
    l.int(u32, corners);
    l.put(&.{ 0x0a, 0x22, 0, 0, 12, 0, 0, 0, 0xff, 0xff, 0xff, 0 });
    l.int(u32, corners + 8);
    l.put(&.{ 0x50, 0x40, 0, 0, 12, 0, 0, 0, 0xff, 0xff, 0xff, 0 });

    return lists(&l, t, .fills, clear, record | 2, fills.len);
}

/// The bytes of memory for a job with N items.
pub fn itemsSize(t: Target, n: usize) usize {
    return size(t, 0) + n * 384;
}

/// Writes a job into MEM as `build` does, which draws ITEMS in their order
/// with their programs. MEM has `itemsSize` bytes.
pub fn buildItems(mem: []u8, base: u32, t: Target, clear: [4]u8, programs: *const Loaded, items: []const Item) Job {
    std.debug.assert(base % 4096 == 0 and mem.len >= itemsSize(t, items.len));
    std.debug.assert(t.width > 0 and t.height > 0 and t.width <= 4096 and t.height <= 4096);
    var l: List = .{ .mem = mem, .base = base };
    const w: f32 = @floatFromInt(t.width);
    const h: f32 = @floatFromInt(t.height);
    const vs_const = l.constants(programs.vertex, &.{}, t);
    const cs_const = l.constants(programs.bin_vertex, &.{}, t);
    const first = l.alignTo(record_step);
    // The records come first, one after the other.
    var rec = l;
    l.at += items.len * record_step;
    for (items) |it| {
        const p = &programs.list[it.program];
        const consts = l.constants(p, it.uniforms, t);
        const corners = l.here();
        const x0 = @as(f32, @floatFromInt(it.rect[0])) * 2 / w - 1;
        const y0 = @as(f32, @floatFromInt(it.rect[1])) * 2 / h - 1;
        const x1 = @as(f32, @floatFromInt(it.rect[2])) * 2 / w - 1;
        const y1 = @as(f32, @floatFromInt(it.rect[3])) * 2 / h - 1;
        for ([_]f32{ x0, y0, x1, y0, x0, y1, x1, y1 }) |v| l.float(v);
        rec.int(u32, 0x00203002 | p.flags);
        rec.int(u32, 0x00010001);
        for ([_]u32{ programs.at[it.program] | 1, consts, programs.vertex_at | 3, vs_const, programs.bin_vertex_at | 3, cs_const }) |x| rec.int(u32, x);
        rec.int(u32, corners);
        rec.put(&.{ 0x0a, 0x22, 0, 0, 8, 0, 0, 0, 0xff, 0xff, 0xff, 0 });
        rec.put(&@as([record_step - 48]u8, @splat(0)));
    }
    return lists(&l, t, .items, clear, first | 1, items.len);
}
const record_step = 64;

/// The lists of the binner and the renderer. RECORD is the first shader
/// record and its count of inputs, and N the count of rectangles.
fn lists(l: *List, t: Target, kind: Kind, clear: [4]u8, record: u32, n: usize) Job {
    const mem = l.mem;
    const w: f32 = @floatFromInt(t.width);
    const h: f32 = @floatFromInt(t.height);
    const tw = tiles(t.width);
    const th = tiles(t.height);

    // What the renderer does for each tile.
    const each = l.here();
    l.put(&.{ 0x7d, 0x1a }); // its place, and nothing to load
    l.put(&.{ 0x38, 0x02 }); // triangles
    l.op(0x36, u32, 0); // instance 0
    l.put(&.{ 0x15, 0x00 }); // the list of the binner
    l.store(t, kind);
    l.put(&.{ 0x19, 0x1b, 0x12 }); // clear, end of the tile, return
    const each_end = l.here();

    const tile_memory = l.alignTo(4096);
    l.at += tileMemory(t);
    const tile_state = l.alignTo(4096);
    @memset(mem[l.at..][0 .. tw * th * 256], 0);
    l.at += tw * th * 256;

    // The binner.
    const bin = l.alignTo(64);
    l.put(&.{ 0x77, 0 }); // one layer
    l.put(&.{ 0x78, 0x04, 0x1b, 0, 0 }); // tiles of 64 by 64, blocks of 128 and 64 bytes
    l.int(u16, @intCast(t.width - 1));
    l.int(u16, @intCast(t.height - 1));
    l.put(&.{0x13}); // empty the cache of corners
    l.op(0x5c, u32, 0);
    l.put(&.{0x06}); // start
    l.op(0x6b, u32, 0); // the clip window
    l.int(u16, @intCast(t.width));
    l.int(u16, @intCast(t.height));
    l.put(&.{ 0x60, 0x03, 0x70, 0x40 }); // both faces, no depth, no blend
    l.put(&.{0x68});
    l.float(1);
    l.put(&.{0x69});
    l.float(1);
    l.put(&.{0x6e}); // half the size of the view
    l.float(w * 32);
    l.float(h * 32);
    l.put(&.{0x6f});
    l.float(0.5);
    l.float(0.5);
    l.put(&.{0x6d});
    l.float(0);
    l.float(1);
    l.op(0x6c, u32, t.width * 128); // its center, in 1/256 pixel
    l.int(u32, t.height * 128);
    l.put(&.{ 0x53, 0 });
    l.op(0x57, u32, 0);
    l.op(0x56, u64, 0);
    l.put(&.{ 0x61, 0x63, 0x58, 0x4a, 0 });
    l.op(0x5c, u32, 0);
    l.put(&.{ 0x5b, 0x0f, 0x00, 0x80, 0x3f }); // all samples
    if (n > 0) l.put(&.{ 0x47, 0x44 });
    if (kind == .items) {
        for (0..n) |i| {
            l.op(0x40, u32, record + @as(u32, @intCast(i)) * record_step);
            l.put(&.{ 0x24, 5 }); // a strip of two triangles
            l.int(u32, 4);
            l.int(u32, 0);
        }
    } else if (n > 0) {
        l.op(0x40, u32, record);
        l.put(&.{ 0x24, 4 }); // triangles
        l.int(u32, @intCast(n * 6));
        l.int(u32, 0);
    }
    l.put(&.{0x04}); // flush
    const bin_end = l.here();

    // The renderer.
    const render = l.alignTo(64);
    l.put(&.{ 0x79, 0x00 });
    l.int(u16, @intCast(t.width));
    l.int(u16, @intCast(t.height));
    l.put(&.{ 0x40, 0xb0, 0x01 });
    l.put(&.{ 0x79, 0x02, 0x00, 0x7c, if (kind == .fills) 0x40 else 0xa0 }); // 8 bits for each color
    l.put(&clear);
    l.put(&.{ 0x79, 0x01, 0, 0, 0, 0, 0, 0, 0 });
    l.put(&.{ 0x7e, 0x05 });
    l.op(0x7b, u32, tile_memory);
    // The chip takes at most 256 groups of tiles.
    var g: u32 = 1;
    while (up(tw, g) * up(th, g) > 255) g += 1;
    const gw = up(tw, g);
    const gh = up(th, g);
    l.put(&.{ 0x7a, @intCast(g - 1), @intCast(g - 1), @intCast(gw), @intCast(gh) });
    l.int(u32, tw | th << 12);
    // Two tiles with no store: the first clear of the tile memory.
    for (0..2) |i| {
        l.put(&.{ 0x7c, 0, 0, 0, 0x1a, 0x1d, 0x08 });
        l.put(&@as([11]u8, @splat(0)));
        if (i == 0) l.put(&.{0x19});
        l.put(&.{0x1b});
    }
    l.put(&.{0x13});
    l.op(0x14, u32, each);
    l.int(u32, each_end);
    if (t.only) |list| {
        std.debug.assert(g == 1);
        for (list) |i| l.put(&.{ 0x17, @intCast(i % tw), @intCast(i / tw) });
    } else for (0..gh) |y| for (0..gw) |x| l.put(&.{ 0x17, @intCast(x), @intCast(y) });
    l.put(&.{0x0d}); // end
    return .{
        .bin = .{ bin, bin_end },
        .render = .{ render, l.here() },
        .tile_memory = tile_memory,
        .tile_memory_size = tileMemory(t),
        .tile_state = tile_state,
    };
}
fn up(a: u32, b: u32) u32 {
    return (a + b - 1) / b;
}

test "the lists for the box of Mesa are the lists of Mesa" {
    const t: Target = .{ .addr = 0x2335000, .width = 1920, .height = 1080, .stride = 7680 };
    const mem = try std.testing.allocator.alignedAlloc(u8, .fromByteUnits(4096), size(t, 1));
    defer std.testing.allocator.free(mem);
    const j = build(mem, 0x100000, t, .{ 0x1a, 0x33, 0x4c, 0xff }, &.{.{ .x0 = 480, .y0 = 270, .x1 = 1440, .y1 = 810, .rgba = .{ 0xff, 0x80, 0x40, 0xff } }});
    const bin = [_]u8{
        0x77, 0x00, 0x78, 0x04, 0x1b, 0x00, 0x00, 0x7f, 0x07, 0x37, 0x04, 0x13, 0x5c, 0x00, 0x00, 0x00,
        0x00, 0x06, 0x6b, 0x00, 0x00, 0x00, 0x00, 0x80, 0x07, 0x38, 0x04, 0x60, 0x03, 0x70, 0x40, 0x68,
        0x00, 0x00, 0x80, 0x3f, 0x69, 0x00, 0x00, 0x80, 0x3f, 0x6e, 0x00, 0x00, 0x70, 0x47, 0x00, 0x00,
        0x07, 0x47, 0x6f, 0x00, 0x00, 0x00, 0x3f, 0x00, 0x00, 0x00, 0x3f, 0x6d, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x80, 0x3f, 0x6c, 0x00, 0xc0, 0x03, 0x00, 0x00, 0x1c, 0x02, 0x00, 0x53, 0x00, 0x57,
        0x00, 0x00, 0x00, 0x00, 0x56, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x61, 0x63, 0x58,
        0x4a, 0x00, 0x5c, 0x00, 0x00, 0x00, 0x00, 0x5b, 0x0f, 0x00, 0x80, 0x3f, 0x47, 0x44, 0x40, 0x82,
        0xd0, 0x36, 0x08, 0x24, 0x04, 0x06, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x04,
    };
    const got = mem[j.bin[0] - 0x100000 .. j.bin[1] - 0x100000];
    try std.testing.expectEqual(bin.len, got.len);
    // The address of the record is our own.
    for (bin, got, 0..) |a, b, i| if (i < 111 or i >= 111 + 4) try std.testing.expectEqual(a, b);
    try std.testing.expect(j.render[1] - 0x100000 <= mem.len);
}
