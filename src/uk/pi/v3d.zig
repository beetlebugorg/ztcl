//! The driver of the VideoCore IV 3D block (V3D) of the Pi Zero 2 W, from
//! the VideoCore IV 3D Architecture Reference Guide of Broadcom. It fills
//! rectangles of one color into an image in the RAM of the ARM: a clear
//! of the whole image, then each rectangle in order. A renderer gives
//! the GPU these fills and draws the rest with the CPU.
//!
//! The V3D renders in tiles of 64 by 64 pixels, in two passes, and each
//! pass runs a control list (a list of commands in memory):
//!
//! 1. The binner (control thread 0) reads the binning list: the tile
//!    setup, then a shader state and the triangles of each rectangle. It
//!    writes, for each tile, a list of the triangles that touch the tile
//!    into the tile allocation memory.
//! 2. The renderer (control thread 1) reads the rendering list: the clear
//!    color and the target, then for each tile its coordinates, a branch
//!    to the list of the binner, and a store of the tile buffer to the
//!    image.
//!
//! Each rectangle is two triangles of shaded vertices ("NV" mode: no
//! vertex shader), and the fragment shader (`qpu/shaders/fill.tcl`) writes
//! its uniform, the packed color, to the tile buffer.
//!
//! The memory of the lists, the shader, and the tile state comes from the
//! firmware (mailbox tags "allocate memory" and "lock memory"), and is
//! mapped with no caches on the ARM. The V3D reaches the RAM of the ARM
//! at the bus address `phys | 0xC000_0000`, which bypasses the cache of
//! the VideoCore. The image is in cached RAM, so `fill` cleans its lines
//! before the job and drops them after it.
//!
//! `init` turns on the V3D, checks its id, and runs a test job into a
//! small buffer. The test also finds the order of the bytes of the color
//! word in memory. A failure gives `ready() == false` and a reason in
//! `status`; the caller then draws with the CPU. Each wait has a time
//! limit, so a hung GPU cannot stop the board.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const board = @import("board.zig");
const mailbox = @import("mailbox.zig");
const mmu = @import("../a64/mmu.zig");
const timer = @import("../a64/timer.zig");
const qgen = @import("../../qpu/gen.zig");

/// A rectangle (x0, y0) to (x1, y1), x1 and y1 not included, and its
/// color as the 4 bytes of a pixel in memory (R, G, B, A for ztk).
pub const Fill = extern struct { x0: u16, y0: u16, x1: u16, y1: u16, rgba: [4]u8 };

pub const max_fills = 1024;

/// "off" before `init`, "on" after a good test, else the reason.
pub var status: []const u8 = "off";
/// The jobs that ran, and the time of the last one in microseconds.
pub var jobs: u32 = 0;
pub var last_us: i64 = 0;

var on = false;

pub fn ready() bool {
    return on;
}

// The registers (guide, section 10).
const base = board.peri_base + 0x00C0_0000;
const IDENT0 = 0x000;
const L2CACTL = 0x020;
const SLCACTL = 0x024;
const INTCTL = 0x030;
const CT0CS = 0x100;
const CT1CS = 0x104;
const CT0EA = 0x108;
const CT1EA = 0x10c;
const CT0CA = 0x110;
const CT1CA = 0x114;
const BFC = 0x134;
const RFC = 0x138;
const BPOA = 0x308;
const BPOS = 0x30c;

fn reg(off: usize) *volatile u32 {
    return @ptrFromInt(base + off);
}

// The commands of the control lists (guide, section 9).
const op_flush = 4;
const op_start_binning = 6;
const op_branch_sub = 17;
const op_store_ms = 24;
const op_store_ms_end = 25;
const op_store_general = 28;
const op_vertex_array = 33;
const op_nv_shader = 65;
const op_config_bits = 96;
const op_clip_window = 102;
const op_viewport_offset = 103;
const op_bin_config = 112;
const op_render_config = 113;
const op_clear_colors = 114;
const op_tile_coords = 115;

// The layout of the memory of the driver, offsets from its base.
const mem_size = 4 << 20;
const off_shader = 0x0000_0000;
/// The test shader of the blend, up to `off_test`.
const off_test_shaders = 0x0000_0400;
/// The 256 floats of the test of the blend.
const off_table = 0x0007_f000;
const off_test = 0x0000_1000; // 64 x 64 pixels
const off_tile_state = 0x0000_8000; // 48 bytes for each tile
const off_bin_cl = 0x0002_0000;
const off_render_cl = 0x0003_0000;
const off_records = 0x0004_0000; // 16 bytes for each fill
const off_uniforms = 0x0004_4000; // 4 bytes for each fill
const off_vertices = 0x0004_8000; // 6 vertices of 12 bytes for each fill
const off_overflow = 0x0008_0000;
const size_overflow = 0x0008_0000;
const off_tile_alloc = 0x0010_0000;
const size_tile_alloc = mem_size - off_tile_alloc;
const max_tiles = (off_bin_cl - off_tile_state) / 48;

const tile = 64;
const timeout_us: i64 = 250_000;

/// The ARM address and the bus address of the memory of the driver.
var mem_arm: usize = 0;
var mem_bus: u32 = 0;
/// For each byte of a pixel in memory, the byte of the color word that
/// the V3D stores there.
var lane: [4]u5 = .{ 0, 8, 16, 24 };

fn bus(arm: usize) u32 {
    return @intCast(arm | 0xC000_0000);
}

fn at(off: usize) usize {
    return mem_arm + off;
}

/// The handle of the memory of the firmware, or 0.
var mem_handle: u32 = 0;

/// Turns on the V3D and tests it. Call it once, after the MMU is on.
pub fn init() void {
    if (!enableQpu()) return fail("the firmware did not turn on the V3D");
    if (reg(IDENT0).* != 0x0244_3356) return fail("no V3D at its address");
    const m = allocMemory(mem_size) orelse return fail("the firmware gave no memory");
    mem_bus = m;
    mem_arm = m & 0x3fff_ffff;
    mmu.setUncached(mem_arm, mem_arm + mem_size);
    if (!loadShader(off_shader, off_test_shaders - off_shader, @embedFile("../../qpu/shaders/fill.tcl"))) return;
    if (!selfTest()) return;
    on = true;
    status = "on";
}

/// Gives the memory back to the firmware and turns the V3D off, before
/// another kernel starts.
pub fn deinit() void {
    if (mem_handle != 0) {
        var u: [7]u32 align(16) = .{ 7 * 4, 0, 0x0003_000e, 4, 0, mem_handle, 0 };
        _ = mailbox.call(&u);
        var r: [7]u32 align(16) = .{ 7 * 4, 0, 0x0003_000f, 4, 0, mem_handle, 0 };
        _ = mailbox.call(&r);
        mem_handle = 0;
    }
    if (on) {
        var q: [7]u32 align(16) = .{ 7 * 4, 0, 0x0003_0012, 4, 0, 0, 0 };
        _ = mailbox.call(&q);
    }
    on = false;
}

var fail_buf: [160]u8 = undefined;

/// Compiles the shader TEXT (`qpu/gen.zig`) into the memory of the
/// driver at OFF, which has ROOM bytes. False when it does not compile
/// or fit: the status gives the reason.
fn loadShader(off: usize, room: usize, text: []const u8) bool {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    var diag: @import("../../subset/front.zig").Diag = .{};
    const sh = qgen.compile(arena.allocator(), text, &diag) catch {
        fail(std.fmt.bufPrint(&fail_buf, "a shader does not compile: line {d}: {s}", .{ diag.line, diag.msg }) catch "a shader does not compile");
        return false;
    };
    if (sh.code.len * 8 > room) {
        fail("a shader is too large");
        return false;
    }
    const code: [*]volatile u64 = @ptrFromInt(at(off));
    for (sh.code, 0..) |w, i| code[i] = w;
    return true;
}

fn fail(why: []const u8) void {
    status = why;
    on = false;
}

/// Mailbox tag 0x00030012: turns the QPUs and the V3D on or off.
fn enableQpu() bool {
    var buf: [7]u32 align(16) = .{ 7 * 4, 0, 0x0003_0012, 4, 0, 1, 0 };
    return mailbox.call(&buf) and buf[5] == 0;
}

/// Mailbox tags 0x0003000c and 0x0003000d: allocates memory of the
/// VideoCore (with no cache on its side, filled with zeros) and locks it
/// in place. Gives its bus address.
fn allocMemory(size: u32) ?u32 {
    const flags: u32 = (1 << 2) | (1 << 4);
    var a: [9]u32 align(16) = .{ 9 * 4, 0, 0x0003_000c, 12, 0, size, 4096, flags, 0 };
    if (!mailbox.call(&a) or a[5] == 0) return null;
    mem_handle = a[5];
    var l: [7]u32 align(16) = .{ 7 * 4, 0, 0x0003_000d, 4, 0, a[5], 0 };
    if (!mailbox.call(&l) or l[5] == 0) return null;
    return l[5];
}

/// Writes a control list: little-endian fields with no alignment.
const List = struct {
    p: [*]volatile u8,
    n: usize = 0,

    fn b(l: *List, v: u8) void {
        l.p[l.n] = v;
        l.n += 1;
    }
    fn h(l: *List, v: u16) void {
        l.b(@truncate(v));
        l.b(@truncate(v >> 8));
    }
    fn w(l: *List, v: u32) void {
        l.h(@truncate(v));
        l.h(@truncate(v >> 16));
    }
};

fn pack(rgba: [4]u8) u32 {
    var v: u32 = 0;
    for (rgba, 0..) |c, i| v |= @as(u32, c) << lane[i];
    return v;
}

const line: usize = 64;

/// A job of the cores: the embedder sets `parallel` to the pool of
/// `smp.run`, so the cache work of a frame runs on each core. A line
/// operation by address reaches each core of the inner shareable domain.
pub const Job = *const fn (ctx: *anyopaque, index: u32) void;
pub var parallel: ?*const fn (ctx: *anyopaque, job: Job, count: u32) void = null;

const Op = enum { clean_invalidate, invalidate };

fn opRange(op: Op, addr: usize, len: usize) void {
    var a = addr & ~(line - 1);
    switch (op) {
        .clean_invalidate => while (a < addr + len) : (a += line) asm volatile ("dc civac, %[a]"
            :
            : [a] "r" (a),
            : .{ .memory = true }),
        .invalidate => while (a < addr + len) : (a += line) asm volatile ("dc ivac, %[a]"
            :
            : [a] "r" (a),
            : .{ .memory = true }),
    }
    asm volatile ("dsb sy" ::: .{ .memory = true });
}

const Span = struct {
    op: Op,
    addr: usize,
    len: usize,
    parts: u32,

    fn part(ctx: *anyopaque, i: u32) void {
        const s: *const Span = @ptrCast(@alignCast(ctx));
        const step = ((s.len / s.parts) + line - 1) & ~(line - 1);
        const a = s.addr + step * i;
        if (a >= s.addr + s.len) return;
        opRange(s.op, a, @min(step, s.addr + s.len - a));
    }
};

/// The cache operation on a range, split on the cores when it can be.
fn cacheRange(op: Op, addr: usize, len: usize) void {
    if (parallel) |pool| if (len >= 64 * 1024) {
        var s: Span = .{ .op = op, .addr = addr, .len = len, .parts = 8 };
        return pool(&s, Span.part, s.parts);
    };
    opRange(op, addr, len);
}

/// Writes back and drops the cache lines of a range, so that the cache
/// has no old copy of the pixels that the V3D writes.
fn flushRange(addr: usize, len: usize) void {
    cacheRange(.clean_invalidate, addr, len);
}

/// Clears the image at the ARM address `pixels` (`width` by `height`
/// pixels of 4 bytes, no gap between rows) to `clear`, then fills each
/// rectangle in order. Gives false when the V3D is off or the job fails:
/// the image then has no defined pixels, and the caller draws it all.
pub fn fill(pixels: usize, width: u32, height: u32, clear: [4]u8, fills: []const Fill) bool {
    if (!on) return false;
    const len = @as(usize, width) * height * 4;
    // Before: the dirty lines go to memory, so that no later write-back
    // covers the pixels of the V3D. After: only a drop of the lines that a
    // prefetch can have read in the meantime; none is dirty.
    flushRange(pixels, len);
    const ok = run(bus(pixels), width, height, clear, fills, off_shader, null);
    cacheRange(.invalidate, pixels, len);
    if (!ok) fail("a job of the V3D failed");
    return ok;
}

/// Builds the two lists and runs them.
/// SHADER is the offset of the code of the fills; UNIS, when not null,
/// are the uniforms of each fill in place of its color.
fn run(target: u32, width: u32, height: u32, clear: [4]u8, fills_in: []const Fill, shader: u32, unis: ?[]const u32) bool {
    const wt = (width + tile - 1) / tile;
    const ht = (height + tile - 1) / tile;
    if (width == 0 or height == 0 or width > 2048 or height > 2048 or wt * ht > max_tiles) return false;
    const fills = fills_in[0..@min(fills_in.len, max_fills)];

    // The shader records, the uniforms, and the vertices of the fills.
    const rec: [*]volatile u32 = @ptrFromInt(at(off_records));
    const uni: [*]volatile u32 = @ptrFromInt(at(off_uniforms));
    for (fills, 0..) |f, i| {
        if (unis) |u| {
            if (i == 0) for (u, 0..) |v, k| {
                uni[k] = v;
            };
        } else uni[i] = pack(f.rgba);
        // Single-threaded fragment shader, 12 bytes for each vertex, no
        // varyings; then the code, the uniforms, and the vertices.
        rec[i * 4 + 0] = 0x01 | (12 << 8);
        rec[i * 4 + 1] = mem_bus + shader;
        rec[i * 4 + 2] = mem_bus + off_uniforms + if (unis == null) @as(u32, @intCast(i * 4)) else 0;
        rec[i * 4 + 3] = mem_bus + off_vertices + @as(u32, @intCast(i * 72));
        const x0: u16 = @min(f.x0, width);
        const y0: u16 = @min(f.y0, height);
        const x1: u16 = @min(f.x1, width);
        const y1: u16 = @min(f.y1, height);
        const corners = [6][2]u16{ .{ x0, y0 }, .{ x1, y0 }, .{ x1, y1 }, .{ x0, y0 }, .{ x1, y1 }, .{ x0, y1 } };
        var v = List{ .p = @ptrFromInt(at(off_vertices + i * 72)) };
        for (corners) |c| {
            // X and Y in 12.4 fixed point, Z, and 1/W.
            v.h(c[0] * 16);
            v.h(c[1] * 16);
            v.w(@bitCast(@as(f32, 0)));
            v.w(@bitCast(@as(f32, 1)));
        }
    }

    var bl = List{ .p = @ptrFromInt(at(off_bin_cl)) };
    bl.b(op_bin_config);
    bl.w(mem_bus + off_tile_alloc);
    bl.w(size_tile_alloc);
    bl.w(mem_bus + off_tile_state);
    bl.b(@intCast(wt));
    bl.b(@intCast(ht));
    bl.b(0x04); // the binner sets up the tile state itself
    bl.b(op_start_binning);
    bl.b(op_clip_window);
    bl.h(0);
    bl.h(0);
    bl.h(@intCast(width));
    bl.h(@intCast(height));
    bl.b(op_config_bits);
    bl.b(0x03); // front and back faces
    bl.b(0x70); // depth test: always
    bl.b(0x00);
    bl.b(op_viewport_offset);
    bl.h(0);
    bl.h(0);
    for (fills, 0..) |_, i| {
        bl.b(op_nv_shader);
        bl.w(mem_bus + off_records + @as(u32, @intCast(i * 16)));
        bl.b(op_vertex_array);
        bl.b(4); // triangles
        bl.w(6);
        bl.w(0);
    }
    bl.b(op_flush);

    var rl = List{ .p = @ptrFromInt(at(off_render_cl)) };
    const cc = pack(clear);
    rl.b(op_clear_colors);
    rl.w(cc);
    rl.w(cc);
    rl.w(0x00ff_ffff);
    rl.b(0);
    rl.b(op_render_config);
    rl.w(target);
    rl.h(@intCast(width));
    rl.h(@intCast(height));
    rl.h(0x0004); // RGBA8888, linear
    // A store of no buffer at tile 0, 0, so that the clear takes effect.
    rl.b(op_tile_coords);
    rl.b(0);
    rl.b(0);
    rl.b(op_store_general);
    rl.h(0);
    rl.w(0);
    var y: u32 = 0;
    while (y < ht) : (y += 1) {
        var x: u32 = 0;
        while (x < wt) : (x += 1) {
            rl.b(op_tile_coords);
            rl.b(@intCast(x));
            rl.b(@intCast(y));
            rl.b(op_branch_sub);
            rl.w(mem_bus + off_tile_alloc + (y * wt + x) * 32);
            rl.b(if (x + 1 == wt and y + 1 == ht) op_store_ms_end else op_store_ms);
        }
    }
    asm volatile ("dsb sy" ::: .{ .memory = true });

    const t0 = timer.monoNow(null);
    reg(L2CACTL).* = 4;
    reg(SLCACTL).* = 0x0f0f_0f0f;
    reg(CT0CS).* = 1 << 15;
    reg(CT1CS).* = 1 << 15;
    reg(BFC).* = 1;
    reg(RFC).* = 1;
    reg(INTCTL).* = 0xf;
    reg(BPOA).* = mem_bus + off_overflow;
    reg(BPOS).* = size_overflow;
    reg(CT0CA).* = mem_bus + off_bin_cl;
    reg(CT0EA).* = mem_bus + off_bin_cl + @as(u32, @intCast(bl.n));
    if (!wait(BFC, t0)) return false;
    reg(CT1CA).* = mem_bus + off_render_cl;
    reg(CT1EA).* = mem_bus + off_render_cl + @as(u32, @intCast(rl.n));
    if (!wait(RFC, t0)) return false;
    jobs += 1;
    last_us = timer.monoNow(null) - t0;
    return true;
}

fn wait(count: usize, t0: i64) bool {
    while (reg(count).* & 0xff == 0) {
        if (timer.monoNow(null) - t0 > timeout_us) {
            reg(CT0CS).* = 1 << 15;
            reg(CT1CS).* = 1 << 15;
            return false;
        }
    }
    return true;
}

/// A job into the test buffer: a clear and one fill. The bytes of the
/// fill give the order of the bytes of the color word; the clear checks
/// that order.
fn selfTest() bool {
    const px: [*]volatile u8 = @ptrFromInt(at(off_test));
    for (0..64 * 64 * 4) |i| px[i] = 0;
    lane = .{ 0, 8, 16, 24 };
    const f = [1]Fill{.{ .x0 = 0, .y0 = 0, .x1 = 8, .y1 = 8, .rgba = .{ 0x11, 0x22, 0x33, 0x44 } }};
    if (!run(bus(at(off_test)), 64, 64, .{ 0x99, 0xaa, 0xbb, 0xcc }, &f, off_shader, null)) {
        fail("the test job of the V3D did not end");
        return false;
    }
    // The fill wrote the word 0x44332211. Find where each byte went.
    var got: [4]u5 = undefined;
    for (0..4) |i| {
        const v = px[i];
        got[i] = switch (v) {
            0x11 => 0,
            0x22 => 8,
            0x33 => 16,
            0x44 => 24,
            else => {
                fail("the test fill of the V3D gave wrong pixels");
                return false;
            },
        };
    }
    // Byte i of the pixel in memory came from bit got[i] of the word, so
    // a pixel with byte c at i needs c at bit got[i].
    if (got[0] == got[1] or got[0] == got[2] or got[0] == got[3] or got[1] == got[2] or got[1] == got[3] or got[2] == got[3]) {
        fail("the test fill of the V3D gave a byte twice");
        return false;
    }
    // The clear, at a pixel that the fill did not touch, must have moved
    // its bytes in the same way.
    const word: u32 = 0xccbb_aa99;
    const o = (32 * 64 + 32) * 4;
    for (0..4) |i| if (px[o + i] != @as(u8, @truncate(word >> got[i]))) {
        fail("the test clear of the V3D gave wrong pixels");
        return false;
    };
    lane = got;
    return true;
}

/// The test of the float math of the QPU (`qpu/shaders/blendtest.tcl`):
/// for each pair of a color and an alpha, three jobs of 256 by 256 pixels
/// give `o` of each coverage and destination byte as its bits, as
/// `round(o)`, and as `int(o)`, and the CPU compares each with its own.
/// BUF holds 256 * 256 pixels. Gives a line with the count of the pixels
/// that differ in each mode, and the first of each.
pub fn blendTest(buf: []align(64) u8, out: []u8) []const u8 {
    if (!on) return "the V3D is off";
    if (buf.len < 256 * 256 * 4) return "the buffer is too small";
    if (!loadShader(off_test_shaders, off_test - off_test_shaders, @embedFile("../../qpu/shaders/blendtest.tcl"))) return status;
    const colors = [_]f32{ 1, 0, 0.5, 0.2, 0.8627451, 0.33333334, 0.7019608 };
    const alphas = [_][2]f32{ .{ 1, 1 }, .{ 0.87, 1 }, .{ 1, 0.5 }, .{ 0.3, 0.77 }, .{ 0.95, 0.6 } };
    var diff = [3]u32{ 0, 0, 0 };
    var first: [3]?[4]u32 = .{ null, null, null };
    const tbl: [*]volatile f32 = @ptrFromInt(at(off_table));
    const one = [1]Fill{.{ .x0 = 0, .y0 = 0, .x1 = 256, .y1 = 256, .rgba = .{ 0, 0, 0, 0 } }};
    const px: [*]u8 = buf.ptr;
    for (alphas) |al| {
        for (0..256) |cov| tbl[cov] = al[0] * (@as(f32, @floatFromInt(cov)) / 255) * al[1];
        for (colors) |c| {
            const c255 = c * 255;
            for (0..3) |mode| {
                flushRange(@intFromPtr(px), 256 * 256 * 4);
                const unis = [3]u32{ mem_bus + off_table, @bitCast(c255), @intCast(mode) };
                if (!run(bus(@intFromPtr(px)), 256, 256, .{ 0, 0, 0, 0 }, &one, off_test_shaders, &unis)) return "a test job of the V3D failed";
                cacheRange(.invalidate, @intFromPtr(px), 256 * 256 * 4);
                for (0..256) |y| for (0..256) |x| {
                    const p = px[(y * 256 + x) * 4 ..][0..4];
                    var word: u32 = 0;
                    for (0..4) |j| word |= @as(u32, p[j]) << lane[j];
                    const a = tbl[x];
                    const d: f32 = @floatFromInt(y);
                    const o = c255 * a + d * (1 - a);
                    const want: u32 = switch (mode) {
                        0 => @bitCast(o),
                        1 => @bitCast(@as(i32, @intFromFloat(@round(o)))),
                        else => @bitCast(@as(i32, @intFromFloat(@trunc(o)))),
                    };
                    if (word != want) {
                        diff[mode] += 1;
                        if (first[mode] == null) first[mode] = .{ @intCast(x), @intCast(y), word, want };
                    }
                };
            }
        }
    }
    var n = (std.fmt.bufPrint(out, "pixels {d} bits {d} round {d} trunc {d}", .{ alphas.len * colors.len * 65536, diff[0], diff[1], diff[2] }) catch return out).len;
    for (first, 0..) |f, k| if (f) |v| {
        n += (std.fmt.bufPrint(out[n..], " first{d} x {d} y {d} got {x} want {x}", .{ k, v[0], v[1], v[2], v[3] }) catch break).len;
    };
    return out[0..n];
}

test "the size of a fill" {
    try std.testing.expectEqual(@as(usize, 12), @sizeOf(Fill));
}
