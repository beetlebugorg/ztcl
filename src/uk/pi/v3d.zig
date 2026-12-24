//! The driver of the VideoCore IV 3D block (V3D) of the Pi Zero 2 W, from
//! the VideoCore IV 3D Architecture Reference Guide of Broadcom. It fills
//! rectangles of one color into an image in the RAM of the ARM: a clear
//! of the whole image, then each rectangle in order. A renderer gives
//! the GPU these fills and draws the rest with the CPU. `drawScene` draws
//! many triangles that stay in memory, such as the shapes of a map.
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
const kbus = @import("../bus.zig");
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
/// The part of `last_us` in which the binner sorts the triangles.
pub var last_bin_us: i64 = 0;

var on = false;
/// This kernel turned the power of the V3D on and not off since. Its
/// registers then answer, and a job that does not end clears with the
/// reset line; a power off then on with such a job makes the firmware
/// refuse the V3D (board, 2026-12-17).
var powered = false;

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
const PCS = 0x130;
const BFC = 0x134;
const RFC = 0x138;
const BPOA = 0x308;
const DBGE = 0xf00;
const ERRSTAT = 0xf20;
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
const off_test = 0x0000_3000; // 64 x 64 pixels
const off_tile_state = 0x0000_8000; // 48 bytes for each tile
const off_bin_cl = 0x0002_0000;
const off_render_cl = 0x0003_0000;
const off_records = 0x0004_0000; // 16 bytes for each fill
const off_uniforms = 0x0004_4000; // 4 bytes for each fill
const off_vertices = 0x0004_8000; // 6 vertices of 12 bytes for each fill
const off_overflow = 0x0008_0000;
const size_overflow = 0x0008_0000;
/// The uniforms of the primitives of a tile job, `prim_uni` bytes for
/// each.
const off_prims_uni = 0x0010_0000;
const prim_uni = 128;
/// The programs of the tile jobs (`loadPrograms`), `prim_room` bytes
/// for each.
const off_prim_shaders = 0x0012_0000;
const prim_room = 0x4000;
const off_tile_alloc = 0x0020_0000;
const size_tile_alloc = mem_size - off_tile_alloc;
const max_tiles = (off_bin_cl - off_tile_state) / 48;

const tile = 64;
const timeout_us: i64 = 1_000_000;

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
    // The V3D turns on and off only through the firmware: mailbox tag
    // 0x00030012 (enable the QPUs), as `qpu_enable` of hello_fft does
    // (raspberrypi/userland, BSD-3-Clause). The call powers and clocks the
    // block. A powered V3D goes off first, so it starts from its reset
    // state (docs/dev/pi-hw-rules.md).
    if (powered) {
        _ = setQpu(0);
        const t0 = timer.monoNow(null);
        while (timer.monoNow(null) - t0 < 2000) {}
    }
    const code = setQpu(1);
    if (code != 0) return fail(std.fmt.bufPrint(&fail_buf, "the firmware did not turn on the V3D (code {x})", .{code}) catch "the firmware did not turn on the V3D");
    powered = true;
    // IDENT0 (0x0000) reads "V3D" and the version, 0x0244_3356, on a V3D
    // that runs (3D guide, Table 79). After a cold power on it can need
    // more time and a second call (board, pipe36 and pipe41).
    var ident: u32 = 0;
    for (0..100) |k| {
        if (k > 0 and k % 10 == 0) _ = setQpu(1);
        ident = reg(IDENT0).*;
        if (ident == 0x0244_3356) break;
        const t2 = timer.monoNow(null);
        while (timer.monoNow(null) - t2 < 10_000) {}
    }
    if (ident != 0x0244_3356) return fail(std.fmt.bufPrint(&fail_buf, "no V3D at its address (ident {x})", .{ident}) catch "no V3D at its address");
    // The control lists stop, and their counters go to zero.
    reg(CT0CS).* = 1 << 15;
    reg(CT1CS).* = 1 << 15;
    reg(BFC).* = 1;
    reg(RFC).* = 1;
    reg(INTCTL).* = 0xf;
    if (mem_handle != 0) {
        // A second init (`tclos::gpu reset`) keeps the memory.
        if (!loadShader(off_shader, off_test_shaders - off_shader, @embedFile("../../qpu/shaders/fill.tcl"), .one)) return;
        if (!selfTest()) return;
        on = true;
        status = "on";
        return;
    }
    const m = allocMemory(mem_size) orelse return fail("the firmware gave no memory");
    mem_bus = m;
    mem_arm = m & 0x3fff_ffff;
    mmu.setUncached(mem_arm, mem_arm + mem_size);
    if (!loadShader(off_shader, off_test_shaders - off_shader, @embedFile("../../qpu/shaders/fill.tcl"), .one)) return;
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
    if (powered) {
        // The power goes off only when the binner and the renderer are
        // idle (V3D_PCS bits 0 to 3: BMACTIVE, BMBUSY, RMACTIVE, RMBUSY;
        // 3D guide, Table 55), after a wait of at most 200 ms: a power off
        // during a job that hangs made the firmware refuse the next power
        // on (board, the bisect after pipe35). A job that does not end
        // keeps the power, and the next kernel turns it off and on (`init`).
        const t0 = timer.monoNow(null);
        while (reg(PCS).* & 0xf != 0 and timer.monoNow(null) - t0 < 200_000) {}
        if (reg(PCS).* & 0xf == 0) _ = setQpu(0);
        powered = false;
    }
    on = false;
}

var fail_buf: [400]u8 = undefined;

/// The registers of the register map of the 3D guide (section 10, the
/// register map), with no performance counter: their offsets.
const map_regs = [_]u16{ 0x000, 0x004, 0x008, 0x010, 0x020, 0x024, 0x030, 0x034, 0x038, 0x100, 0x104, 0x108, 0x10c, 0x110, 0x114, 0x118, 0x11c, 0x120, 0x124, 0x128, 0x12c, 0x130, 0x134, 0x138, 0x300, 0x304, 0x308, 0x30c, 0x310, 0x410, 0x414, 0x418, 0x430, 0x434, 0x438, 0x43c, 0x500, 0x504, 0xf00, 0xf04, 0xf08, 0xf0c, 0xf10, 0xf20 };

/// The text "OFFSET=VALUE ..." of each register of `map_regs`, for a diff
/// of two states (docs/dev/pi-hw-rules.md, the method). Empty while the
/// V3D has no power: a read then can hang the bus (board, pipe38).
pub fn regsText(out: []u8) []const u8 {
    if (!powered) return "";
    var n: usize = 0;
    for (map_regs) |off| {
        const t = std.fmt.bufPrint(out[n..], "{x:0>3}={x:0>8} ", .{ off, reg(off).* }) catch break;
        n += t.len;
    }
    return out[0..n];
}

/// Compiles the shader TEXT (`qpu/gen.zig`) into the memory of the
/// driver at OFF, which has ROOM bytes. False when it does not compile
/// or fit: the status gives the reason.
fn loadShader(off: usize, room: usize, text: []const u8, samples: qgen.Samples) bool {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    var diag: @import("../../subset/front.zig").Diag = .{};
    const sh = qgen.compileFor(arena.allocator(), text, samples, &diag) catch {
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

/// Mailbox tag 0x00030012: turns the QPUs and the V3D on (1) or off (0).
/// Gives the answer of the firmware: 0 when it did, else its code.
fn setQpu(v: u32) u32 {
    var buf: [7]u32 align(16) = .{ 7 * 4, 0, 0x0003_0012, 4, 0, v, 0 };
    if (!mailbox.call(&buf)) return 0xffff_ffff;
    return buf[5];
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

const Op = enum { clean_invalidate, invalidate, clean };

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
        .clean => while (a < addr + len) : (a += line) asm volatile ("dc cvac, %[a]"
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
    const uni: [*]volatile u32 = @ptrFromInt(at(off_uniforms));
    for (fills, 0..) |f, i| {
        if (unis) |u| {
            if (i == 0) for (u, 0..) |v, k| {
                uni[k] = v;
            };
        } else uni[i] = pack(f.rgba);
        record(i, shader, off_uniforms + if (unis == null) @as(u32, @intCast(i * 4)) else 0, .{ f.x0, f.y0, f.x1, f.y1 }, width, height);
    }
    return start(target, width, height, clear, .{ .rects = fills.len }, null, true);
}

/// Writes the shader record and the two triangles of draw I: the code at
/// SHADER, the uniforms at UNI (offsets in the memory of the driver), and
/// the rectangle R of pixels, cut to the image.
fn record(i: usize, shader: u32, uni: u32, r: [4]u16, width: u32, height: u32) void {
    const rec: [*]volatile u32 = @ptrFromInt(at(off_records));
    // Single-threaded fragment shader, 12 bytes for each vertex, no
    // varyings; then the code, the uniforms, and the vertices.
    rec[i * 4 + 0] = 0x01 | (12 << 8);
    rec[i * 4 + 1] = mem_bus + shader;
    rec[i * 4 + 2] = mem_bus + uni;
    rec[i * 4 + 3] = mem_bus + off_vertices + @as(u32, @intCast(i * 72));
    const x0: u16 = @min(r[0], width);
    const y0: u16 = @min(r[1], height);
    const x1: u16 = @min(r[2], width);
    const y1: u16 = @min(r[3], height);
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

/// What a job draws: the first records of `record`, or a scene.
const What = union(enum) { rects: usize, scene: *const Scene };

/// Writes the binning list of WHAT and the render list of the tiles
/// TILES (the index row * columns + column of each, in order), or of all
/// tiles for null, then runs the binning and starts the render. With
/// SYNC it waits for the render; else `pending` keeps the start time for
/// `waitTiles`.
fn start(target: u32, width: u32, height: u32, clear: [4]u8, what: What, tiles: ?[]const u16, sync: bool) bool {
    // With 4 samples for each pixel, a tile has half the side.
    const smooth = what == .scene and what.scene.smooth;
    const side: u32 = if (smooth) tile / 2 else tile;
    const wt = (width + side - 1) / side;
    const ht = (height + side - 1) / side;
    var bl = List{ .p = @ptrFromInt(at(off_bin_cl)) };
    bl.b(op_bin_config);
    bl.w(mem_bus + off_tile_alloc);
    bl.w(size_tile_alloc);
    bl.w(mem_bus + off_tile_state);
    bl.b(@intCast(wt));
    bl.b(@intCast(ht));
    // The binner sets up the tile state itself; bit 0: 4 samples.
    bl.b(0x04 | @as(u8, @intFromBool(smooth)));
    bl.b(op_start_binning);
    // The binner keeps the primitive list format from job to job, so each
    // list sets it, as Mesa does: 16-bit indexes, triangles.
    bl.b(56);
    bl.b(0x32);
    var c: Commands = .{ .bl = &bl, .width = width, .height = height };
    c.place(.{ 0, 0 }, null);
    bl.b(op_config_bits);
    // Front and back faces; bits 6 and 7: the samples of an edge, 1 for 4.
    bl.b(0x03 | @as(u8, @intFromBool(smooth)) << 6);
    bl.b(0x70); // depth test: always
    bl.b(0x00);
    if (!switch (what) {
        .rects => |n| c.rects(n),
        .scene => |x| c.all(x),
    }) return false;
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
    rl.h(0x0004 | @as(u16, @intFromBool(smooth))); // RGBA8888, linear; bit 0: 4 samples
    // A store of no buffer at the first tile, so that the clear takes
    // effect.
    const first: u32 = if (tiles) |t| t[0] else 0;
    rl.b(op_tile_coords);
    rl.b(@intCast(first % wt));
    rl.b(@intCast(first / wt));
    rl.b(op_store_general);
    rl.h(0);
    rl.w(0);
    const count: u32 = if (tiles) |t| @intCast(t.len) else wt * ht;
    for (0..count) |k| {
        const idx: u32 = if (tiles) |t| t[k] else @intCast(k);
        rl.b(op_tile_coords);
        rl.b(@intCast(idx % wt));
        rl.b(@intCast(idx / wt));
        rl.b(op_branch_sub);
        rl.w(mem_bus + off_tile_alloc + idx * 32);
        rl.b(if (k + 1 == count) op_store_ms_end else op_store_ms);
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
    last_bin_us = timer.monoNow(null) - t0;
    reg(CT1CA).* = mem_bus + off_render_cl;
    reg(CT1EA).* = mem_bus + off_render_cl + @as(u32, @intCast(rl.n));
    if (!sync) {
        pending_t0 = t0;
        return true;
    }
    if (!wait(RFC, t0)) return false;
    jobs += 1;
    last_us = timer.monoNow(null) - t0;
    return true;
}

/// A corner of a triangle in memory, as the V3D reads it: the place from
/// the origin of its part in 1/16 of a pixel, up to 2047 pixels to each
/// side, then Z and 1/W.
pub const Vertex = extern struct { x: i16, y: i16, z: f32 = 0, w: f32 = 1 };

/// A corner of a triangle of a picture: a `Vertex` with a place on the
/// picture in texels, as the two varyings of the program. A picture of 1
/// to 1 lies on whole pixels: at the center of a pixel, U and V are then
/// the texel and a half.
pub const PictureVertex = extern struct { x: i16, y: i16, z: f32 = 0, w: f32 = 1, u: f32, v: f32 };

/// COUNT vertices from FIRST, 3 for each triangle, in the color of index
/// COLOR.
pub const Draw = struct { first: u32, count: u32, color: u16 };

/// Triangles that stay in memory from image to image. Other colors change
/// `Scene.colors`, and a drag changes `offset`: neither touches a vertex.
pub const Mesh = struct {
    vertices: []const Vertex,
    /// In the order of the paint.
    draws: []const Draw,
    /// The place of the origin of the vertices, in 1/16 of a pixel.
    offset: [2]i16 = .{ 0, 0 },
    /// X0 Y0 X1 Y1 in pixels: no pixel outside changes. Null for the image.
    clip: ?[4]u16 = null,
};

/// Many small pictures from one page of memory, in one draw: the program of
/// index `program` of `loadPrograms`, which reads the two varyings.
/// Each picture is two triangles. A pixel in the middle, where they meet,
/// runs the program for each of them. So a program writes no color for a
/// texel that shows nothing (`qpu writeif`), and a texel that mixes with
/// the pixel mixes a part of it two times there.
pub const Pictures = struct {
    vertices: []const PictureVertex,
    program: u8,
    uniforms: []const u32,
    offset: [2]i16 = .{ 0, 0 },
    clip: ?[4]u16 = null,
};

/// A part of a scene.
pub const Part = union(enum) { mesh: Mesh, pictures: Pictures, items: []const Item };

/// An image: the clear, then each part over the ones before it.
pub const Scene = struct {
    clear: [4]u8,
    /// The colors of the draws of all meshes.
    colors: []const [4]u8 = &.{},
    parts: []const Part,
    /// 4 samples for each pixel, so the edges are smooth.
    smooth: bool = true,
};

/// The state of a draw in memory: the code, its uniforms, and its vertices.
const Record = extern struct { flags: u32, shader: u32, uniforms: u32, vertices: u32 };

/// The records of the meshes and the pictures, after the vertices of the
/// items.
const off_mesh_records = off_vertices + max_prims * 72;
/// The most changes of the state in a scene, by the room of the binning
/// list: 15 bytes for a change and its draw.
const max_steps = (off_render_cl - off_bin_cl - 256) / 15;
comptime {
    std.debug.assert(off_mesh_records + max_steps * @sizeOf(Record) <= off_table);
}
pub const max_colors = 1024;

/// The draws of a mesh as commands of the binner. The binner counts the
/// vertices of a list with 16 bits, so a draw behind vertex 65535 of its
/// record would take others: it gets a record that starts at its first
/// vertex, and a longer draw becomes several.
const Steps = struct {
    draws: []const Draw,
    i: usize = 0,
    done: u32 = 0,
    color: ?u16 = null,
    base: u32 = 0,

    /// Whole triangles, so 3 of them divide it.
    const most = 65535;
    const Step = struct {
        /// A new record before the draw, or null for the last one.
        state: ?struct { color: u16, base: u32 },
        first: u32,
        count: u32,
    };

    fn next(s: *Steps) ?Step {
        while (s.i < s.draws.len and s.done >= s.draws[s.i].count) {
            s.i += 1;
            s.done = 0;
        }
        if (s.i == s.draws.len) return null;
        const d = s.draws[s.i];
        const first = d.first + s.done;
        const count = @min(d.count - s.done, most);
        s.done += count;
        if (s.color == d.color and first >= s.base and first - s.base + count <= most) {
            return .{ .state = null, .first = first - s.base, .count = count };
        }
        s.color = d.color;
        s.base = first;
        return .{ .state = .{ .color = d.color, .base = first }, .first = 0, .count = count };
    }
};

/// Draws SCENE into the image at the ARM address PIXELS (`width` by
/// `height` pixels of 4 bytes, no gap between rows), and waits for the
/// end. The caller calls `cleanRange` for the vertices after it writes
/// them, and for the memory that the programs load. False when the V3D is
/// off, the scene is too large, or the job fails: the image then has no
/// defined pixels.
pub fn drawScene(pixels: usize, width: u32, height: u32, scene: *const Scene) bool {
    if (!on or pending_t0 != null) return false;
    // A vertex has a place below 2048.
    if (width == 0 or height == 0 or width >= 2048 or height >= 2048) return false;
    const side: u32 = if (scene.smooth) tile / 2 else tile;
    const wt = (width + side - 1) / side;
    const ht = (height + side - 1) / side;
    if (wt > 255 or ht > 255 or wt * ht > max_tiles) return false;
    if (!fits(scene, width, height)) return false;
    const len = @as(usize, width) * height * 4;
    flushRange(pixels, len);
    const ok = start(bus(pixels), width, height, scene.clear, .{ .scene = scene }, null, true);
    cacheRange(.invalidate, pixels, len);
    if (!ok) fail("a scene of the V3D failed");
    return ok;
}

/// Checks the numbers of SCENE, and writes the uniforms of all of its
/// parts and the records of its items.
fn fits(scene: *const Scene, width: u32, height: u32) bool {
    if (scene.colors.len > max_colors) return false;
    const uni: [*]volatile u32 = @ptrFromInt(at(off_uniforms));
    for (scene.colors, 0..) |c, i| uni[i] = pack(c);
    // The place N of the uniforms of a program, and for an item of its
    // record.
    var n: usize = 0;
    for (scene.parts) |p| switch (p) {
        .mesh => |m| for (m.draws) |d| {
            if (d.color >= scene.colors.len or d.first > m.vertices.len or d.count > m.vertices.len - d.first) return false;
        },
        .pictures => |x| {
            if (x.vertices.len % 3 != 0 or n == max_prims or x.program >= programs or x.uniforms.len > max_uniforms) return false;
            writeUniforms(n, x.uniforms);
            n += 1;
        },
        .items => |list| {
            if (list.len > max_prims - n) return false;
            for (list) |it| {
                if (it.program >= programs or it.uniforms.len > max_uniforms) return false;
                writeUniforms(n, it.uniforms);
                boxRecord(n, programAt(it.program, scene.smooth), @intCast(off_prims_uni + n * prim_uni), it.rect, width, height);
                n += 1;
            }
        },
    };
    return true;
}

/// `record` with one triangle around the rectangle R, which the clip of
/// the item then cuts. Two triangles meet in the middle of the rectangle:
/// with 4 samples, a program that mixes with the pixel would mix a pixel
/// there two times. The right angle is at the corner from which the
/// triangle stays in the range of a vertex.
fn boxRecord(i: usize, shader: u32, uni: u32, r: [4]u16, width: u32, height: u32) void {
    record(i, shader, uni, r, width, height);
    const b = cut(r, width, height);
    var corner: [2]i32 = undefined;
    var far: [2]i32 = undefined;
    for (0..2) |k| {
        const lo: i32 = b[k];
        const hi: i32 = b[k + 2];
        const up = lo + 2 * (hi - lo) <= 2047;
        corner[k] = if (up) lo else hi;
        far[k] = if (up) lo + 2 * (hi - lo) else hi - 2 * (hi - lo);
    }
    const v: [*]volatile Vertex = @ptrFromInt(at(off_vertices + i * 72));
    for ([3][2]i32{ corner, .{ far[0], corner[1] }, .{ corner[0], far[1] } }, 0..) |c, k| v[k] = .{ .x = @intCast(c[0] * 16), .y = @intCast(c[1] * 16) };
}

/// The rectangle R inside the image, with no side below 0.
fn cut(r: [4]u16, width: u32, height: u32) [4]u16 {
    const x0: u16 = @min(r[0], width);
    const y0: u16 = @min(r[1], height);
    return .{ x0, y0, @max(@min(r[2], width), x0), @max(@min(r[3], height), y0) };
}

fn writeUniforms(n: usize, list: []const u32) void {
    const u: [*]volatile u32 = @ptrFromInt(at(off_prims_uni + n * prim_uni));
    for (list, 0..) |v, k| u[k] = v;
}

/// The place of the code of program K: after the codes for one sample are
/// those for 4 samples.
fn programAt(k: usize, smooth: bool) u32 {
    return @intCast(off_prim_shaders + (if (smooth) k + max_programs else k) * prim_room);
}

/// The commands of the binner for a part of a scene.
const Commands = struct {
    bl: *List,
    width: u32,
    height: u32,
    /// The records of meshes and pictures, and the uniforms and the
    /// records of items, that the parts before took.
    records: u32 = 0,
    prims: u32 = 0,
    offset: ?[2]i16 = null,
    clip: ?[4]u16 = null,

    /// The place and the clip of the next draws, when they are others.
    fn place(c: *Commands, offset: [2]i16, clip_in: ?[4]u16) void {
        const r = cut(clip_in orelse .{ 0, 0, @intCast(c.width), @intCast(c.height) }, c.width, c.height);
        const clip = [4]u16{ r[0], r[1], r[2] - r[0], r[3] - r[1] };
        if (c.clip == null or !std.meta.eql(c.clip.?, clip)) {
            c.bl.b(op_clip_window);
            for (clip) |v| c.bl.h(v);
            c.clip = clip;
        }
        if (c.offset == null or !std.meta.eql(c.offset.?, offset)) {
            c.bl.b(op_viewport_offset);
            c.bl.h(@bitCast(offset[0]));
            c.bl.h(@bitCast(offset[1]));
            c.offset = offset;
        }
    }

    /// Room for the longest commands of one draw: a place, a record, and
    /// a list of vertices, with the flush at the end.
    fn room(c: *const Commands) bool {
        return c.bl.n + 32 <= off_render_cl - off_bin_cl;
    }

    fn state(c: *Commands, r: Record) bool {
        if (c.records == max_steps) return false;
        const records: [*]volatile Record = @ptrFromInt(at(off_mesh_records));
        records[c.records] = r;
        c.bl.b(op_nv_shader);
        c.bl.w(mem_bus + off_mesh_records + c.records * @sizeOf(Record));
        c.records += 1;
        return true;
    }

    fn triangles(c: *Commands, first: u32, count: u32) void {
        c.bl.b(op_vertex_array);
        c.bl.b(4); // triangles
        c.bl.w(count);
        c.bl.w(first);
    }

    fn mesh(c: *Commands, m: *const Mesh) bool {
        c.place(m.offset, m.clip);
        var steps: Steps = .{ .draws = m.draws };
        while (steps.next()) |step| {
            if (!c.room()) return false;
            if (step.state) |st| if (!c.state(.{
                // One thread, the size of a vertex, no varyings.
                .flags = 0x01 | (@sizeOf(Vertex) << 8),
                .shader = mem_bus + off_shader,
                .uniforms = mem_bus + off_uniforms + @as(u32, st.color) * 4,
                .vertices = bus(@intFromPtr(m.vertices.ptr)) + st.base * @sizeOf(Vertex),
            })) return false;
            c.triangles(step.first, step.count);
        }
        return true;
    }

    fn pictures(c: *Commands, x: *const Pictures, smooth: bool) bool {
        c.place(x.offset, x.clip);
        const uni = mem_bus + off_prims_uni + c.prims * prim_uni;
        c.prims += 1;
        var at_v: usize = 0;
        while (at_v < x.vertices.len) {
            if (!c.room()) return false;
            const count = @min(x.vertices.len - at_v, Steps.most);
            if (!c.state(.{
                // One thread, the size of a vertex, two varyings.
                .flags = 0x01 | (@sizeOf(PictureVertex) << 8) | (2 << 24),
                .shader = mem_bus + programAt(x.program, smooth),
                .uniforms = uni,
                .vertices = bus(@intFromPtr(x.vertices[at_v..].ptr)),
            })) return false;
            c.triangles(0, @intCast(count));
            at_v += count;
        }
        return true;
    }

    /// The first N records of `record`, each of two triangles.
    fn rects(c: *Commands, n: usize) bool {
        c.place(.{ 0, 0 }, null);
        for (0..n) |i| {
            if (!c.room()) return false;
            c.bl.b(op_nv_shader);
            c.bl.w(mem_bus + off_records + @as(u32, @intCast(i)) * 16);
            c.triangles(0, 6);
        }
        return true;
    }

    fn items(c: *Commands, list: []const Item) bool {
        for (list) |it| {
            if (!c.room()) return false;
            const n = c.prims;
            c.prims += 1;
            const b = cut(it.rect, c.width, c.height);
            if (b[2] == b[0] or b[3] == b[1]) continue;
            c.place(.{ 0, 0 }, b);
            c.bl.b(op_nv_shader);
            c.bl.w(mem_bus + off_records + n * 16);
            c.triangles(0, 3);
        }
        return true;
    }

    fn all(c: *Commands, scene: *const Scene) bool {
        for (scene.parts) |*p| if (!switch (p.*) {
            .mesh => |*m| c.mesh(m),
            .pictures => |*x| c.pictures(x, scene.smooth),
            .items => |list| c.items(list),
        }) return false;
        return true;
    }
};

/// The most primitives of a tile job.
pub const max_prims = 1024;

/// The start time of a tile job that runs, or null.
var pending_t0: ?i64 = null;
var pending_tiles: [max_tiles]u16 = undefined;
var pending_n: usize = 0;
var pending_pixels: usize = 0;
var pending_width: u32 = 0;
var pending_height: u32 = 0;

/// The address of the bus of an ARM address of memory, for the loads of
/// a shader.
pub fn busOf(addr: u64) u32 {
    return bus(@intCast(addr));
}

/// Writes the dirty lines of LEN bytes at the ARM address ADDR to
/// memory, where the QPU reads them: the masks and the textures that a
/// program of a tile job loads.
pub fn cleanRange(addr: usize, len: usize) void {
    opRange(.clean, addr, len);
}

/// For each byte of a pixel in memory, the bit of the color word of the
/// V3D that goes there (after `init`): the programs place their channels
/// with it.
pub fn lanes() [4]u5 {
    return lane;
}

/// The cache operation OP on the pixels of each tile of TILES.
fn tileLines(op: Op, pixels: usize, width: u32, height: u32, tiles: []const u16) void {
    const wt = (width + tile - 1) / tile;
    const pitch = @as(usize, width) * 4;
    for (tiles) |t| {
        const tx = t % wt;
        const ty = t / wt;
        const x0 = @as(usize, tx) * tile * 4;
        const x1 = @min(x0 + tile * 4, pitch);
        var y: usize = @as(usize, ty) * tile;
        const y1 = @min(y + tile, height);
        while (y < y1) : (y += 1) opRange(op, pixels + y * pitch + x0, x1 - x0);
    }
}

/// The most programs of `loadPrograms`.
pub const max_programs = (off_tile_alloc - off_prim_shaders) / prim_room / 2;
/// The most uniforms of one item of a tile job.
pub const max_uniforms = prim_uni / 4;
var programs: usize = 0;
/// The items of each program in the last tile job, for the reason of a
/// job that does not end.
var job_counts: [16]u16 = @splat(0);

/// Compiles the shader TEXTS (`qpu/gen.zig`) as the programs of the
/// tile jobs: an item of `submitTiles` names its program by its index in
/// TEXTS. False when one does not compile or fit: the status gives the
/// reason, and the driver is off.
pub fn loadPrograms(texts: []const []const u8) bool {
    if (!on) return false;
    if (texts.len > max_programs) {
        fail("too many programs for the tile jobs");
        return false;
    }
    for (texts, 0..) |text, k| {
        if (!loadShader(programAt(k, false), prim_room, text, .one)) return false;
        if (!loadShader(programAt(k, true), prim_room, text, .four)) return false;
    }
    programs = texts.len;
    return true;
}

/// One item of a tile job: the program of index `program` of
/// `loadPrograms` over the pixels X0 Y0 X1 Y1, with its uniforms. The
/// caller cleans the memory that the program loads (`cleanRange`).
pub const Item = struct {
    rect: [4]u16,
    program: u8,
    uniforms: []const u32,
};

/// Starts the draw of TILES of the image at the ARM address PIXELS
/// (`width` by `height` pixels of 4 bytes, no gap between rows): the
/// clear, then each item of ITEMS in order, in each tile. The memory
/// that the items load stays in place until `waitTiles`. It returns
/// before the GPU ends; `waitTiles` joins it. The caller draws no pixel
/// of TILES until then. Gives false when the job does not start: the
/// caller then draws the tiles itself.
pub fn submitTiles(pixels: usize, width: u32, height: u32, clear: [4]u8, items: []const Item, tiles: []const u16) bool {
    if (!on or pending_t0 != null or tiles.len == 0 or tiles.len > max_tiles or items.len > max_prims) return false;
    const wt = (width + tile - 1) / tile;
    const ht = (height + tile - 1) / tile;
    if (width == 0 or height == 0 or width > 2048 or height > 2048 or wt * ht > max_tiles) return false;
    // A tile must own whole cache lines, so that no line has pixels of
    // the GPU and of a core.
    if (pixels % line != 0 or (@as(usize, width) * 4) % line != 0) return false;
    var n: usize = 0;
    @memset(&job_counts, 0);
    for (items) |it| {
        if (it.program >= programs or it.uniforms.len > max_uniforms) return false;
        if (it.program < job_counts.len) job_counts[it.program] +|= 1;
        const u: [*]volatile u32 = @ptrFromInt(at(off_prims_uni + n * prim_uni));
        for (it.uniforms, 0..) |v, k| u[k] = v;
        const shader: u32 = @intCast(off_prim_shaders + @as(usize, it.program) * prim_room);
        record(n, shader, @intCast(off_prims_uni + n * prim_uni), it.rect, width, height);
        n += 1;
    }
    @memcpy(pending_tiles[0..tiles.len], tiles);
    pending_n = tiles.len;
    pending_pixels = pixels;
    pending_width = width;
    pending_height = height;
    // Before: the dirty lines of the tiles go to memory, so that no later
    // write-back covers the pixels of the GPU.
    tileLines(.clean_invalidate, pixels, width, height, tiles);
    if (!start(bus(pixels), width, height, clear, .{ .rects = n }, tiles, false)) {
        pending_t0 = null;
        fail("a tile job of the V3D failed");
        return false;
    }
    return true;
}

/// Waits for the tile job of `submitTiles`, with a limit. False when the
/// job failed: the caller then draws its tiles. True when no job runs.
pub fn waitTiles() bool {
    const t0 = pending_t0 orelse return true;
    pending_t0 = null;
    const ok = wait(RFC, t0);
    // After: a drop of the lines that a prefetch can have read meanwhile.
    tileLines(.invalidate, pending_pixels, pending_width, pending_height, pending_tiles[0..pending_n]);
    if (!ok) {
        var w = std.Io.Writer.fixed(&fail_buf);
        w.print("a tile job of the V3D did not end: items of each program", .{}) catch {};
        for (job_counts[0..@min(programs, job_counts.len)]) |c| w.print(" {d}", .{c}) catch {};
        w.print("; ct0cs {x} ct1cs {x} ct1ca {x} pcs {x} bfc {x} rfc {x} errstat {x} dbge {x} srqcs {x} fdbg {x} {x} {x} {x}", .{ stuck[0], stuck[1], stuck[3], stuck[4], stuck[5], stuck[6], stuck[7], stuck[8], stuck[9], stuck[10], stuck[11], stuck[12], stuck[13] }) catch {};
        fail(w.buffered());
        return false;
    }
    jobs += 1;
    last_us = timer.monoNow(null) - t0;
    return true;
}

/// The state registers of the V3D at the last job that did not end:
/// CT0CS CT1CS CT0CA CT1CA PCS BFC RFC ERRSTAT DBGE, then SRQCS and the
/// debug registers of the front end: FDBGO FDBGB FDBGR FDBGS. A QPU that
/// waits on a read of memory and a stop in a control list differ there.
var stuck: [14]u32 = @splat(0);
const SRQCS = 0x418;
const FDBGO = 0xf04;
const FDBGB = 0xf08;
const FDBGR = 0xf0c;
const FDBGS = 0xf10;

fn wait(count: usize, t0: i64) bool {
    while (reg(count).* & 0xff == 0) {
        if (timer.monoNow(null) - t0 > timeout_us) {
            inline for (.{ CT0CS, CT1CS, CT0CA, CT1CA, PCS, BFC, RFC, ERRSTAT, DBGE, SRQCS, FDBGO, FDBGB, FDBGR, FDBGS }, 0..) |r, k| stuck[k] = reg(r).*;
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
        fail(std.fmt.bufPrint(&fail_buf, "the test job of the V3D did not end: ct0cs {x} ct1cs {x} ct0ca {x} ct1ca {x} pcs {x} bfc {x} rfc {x} errstat {x} dbge {x}", .{
            stuck[0], stuck[1], stuck[2], stuck[3], stuck[4], stuck[5], stuck[6], stuck[7], stuck[8],
        }) catch "the test job of the V3D did not end");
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
    if (!loadShader(off_test_shaders, off_test - off_test_shaders, @embedFile("../../qpu/shaders/blendtest.tcl"), .one)) return status;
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

test "the draws of a mesh share a record until the color changes or the vertices are too far" {
    const draws = [_]Draw{
        .{ .first = 0, .count = 6, .color = 1 },
        .{ .first = 6, .count = 3, .color = 1 },
        .{ .first = 9, .count = 0, .color = 3 },
        .{ .first = 9, .count = 3, .color = 2 },
        // The last vertex of the record of color 2, and one triangle more.
        .{ .first = 65535 + 6, .count = 3, .color = 2 },
        .{ .first = 65535 + 9, .count = 3, .color = 2 },
        .{ .first = 100_000, .count = 65535 + 3, .color = 2 },
        // Before the start of the record.
        .{ .first = 0, .count = 3, .color = 2 },
    };
    const want = [_]struct { ?[2]u32, u32, u32 }{
        .{ .{ 1, 0 }, 0, 6 },
        .{ null, 6, 3 },
        .{ .{ 2, 9 }, 0, 3 },
        .{ null, 65532, 3 },
        .{ .{ 2, 65544 }, 0, 3 },
        .{ .{ 2, 100_000 }, 0, 65535 },
        .{ .{ 2, 165_535 }, 0, 3 },
        .{ .{ 2, 0 }, 0, 3 },
    };
    var steps: Steps = .{ .draws = &draws };
    for (want) |w| {
        const got = steps.next().?;
        try std.testing.expectEqual(w[0] != null, got.state != null);
        if (w[0]) |st| try std.testing.expectEqual(st, [2]u32{ got.state.?.color, got.state.?.base });
        try std.testing.expectEqual(w[1], got.first);
        try std.testing.expectEqual(w[2], got.count);
    }
    try std.testing.expectEqual(null, steps.next());
    try std.testing.expectEqual(12, @sizeOf(Vertex));
}

/// A V3D for the tests: it reads the commands of a scene and the records
/// from the memory of the driver, finds the pixels of each triangle, and
/// runs the programs in the emulator (`qpu/sim.zig`).
const Fake = struct {
    const sim = @import("../../qpu/sim.zig");
    const w = 48;
    const h = 40;
    const room = 1 << 16;
    const shift = [4][2]i32{ .{ 6, 2 }, .{ 14, 6 }, .{ 2, 10 }, .{ 10, 14 } };

    mem: []align(4096) u8,
    px: [h][w][4]u32,

    /// The driver has addresses of 32 bits, so the memory is below 2 GB.
    /// The last `room` bytes are for the test.
    fn open(f: *Fake) !void {
        if (@import("builtin").os.tag != .linux or @import("builtin").cpu.arch != .x86_64) return error.SkipZigTest;
        const linux = std.os.linux;
        const got = linux.mmap(null, mem_size + room, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true, .@"32BIT" = true }, -1, 0);
        if (linux.errno(got) != .SUCCESS) return error.SkipZigTest;
        f.mem = @as([*]align(4096) u8, @ptrFromInt(got))[0 .. mem_size + room];
        mem_arm = got;
        mem_bus = bus(got);
        on = true;
    }

    fn close(f: *Fake) void {
        _ = std.os.linux.munmap(f.mem.ptr, f.mem.len);
        mem_arm = 0;
        mem_bus = 0;
        on = false;
        programs = 0;
    }

    /// N values of T in the room of the test, from the byte FROM.
    fn space(f: *Fake, comptime T: type, from: usize, n: usize) []T {
        return @as([*]T, @ptrCast(@alignCast(f.mem[mem_size + from ..].ptr)))[0..n];
    }

    fn word(f: *const Fake, addr: u32) u32 {
        return std.mem.readInt(u32, f.mem[addr - mem_bus ..][0..4], .little);
    }

    fn draw(f: *Fake, scene: *const Scene) !void {
        try std.testing.expect(fits(scene, w, h));
        f.px = @splat(@splat(@splat(pack(scene.clear))));
        var list = List{ .p = @ptrFromInt(at(off_bin_cl)) };
        var c: Commands = .{ .bl = &list, .width = w, .height = h };
        try std.testing.expect(c.all(scene));
        const cl = f.mem[off_bin_cl..][0..list.n];
        var i: usize = 0;
        var clip: [4]i32 = undefined;
        var offset: [2]i32 = undefined;
        var rec: u32 = 0;
        const half = struct {
            fn get(p: []const u8) u16 {
                return std.mem.readInt(u16, p[0..2], .little);
            }
        };
        while (i < cl.len) switch (cl[i]) {
            op_clip_window => {
                const x0: i32 = half.get(cl[i + 1 ..]);
                const y0: i32 = half.get(cl[i + 3 ..]);
                clip = .{ x0, y0, x0 + half.get(cl[i + 5 ..]), y0 + half.get(cl[i + 7 ..]) };
                i += 9;
            },
            op_viewport_offset => {
                for (&offset, 0..) |*v, k| v.* = @as(i16, @bitCast(half.get(cl[i + 1 + k * 2 ..])));
                i += 5;
            },
            op_nv_shader => {
                rec = std.mem.readInt(u32, cl[i + 1 ..][0..4], .little);
                i += 5;
            },
            op_vertex_array => {
                try std.testing.expectEqual(4, cl[i + 1]);
                const count = std.mem.readInt(u32, cl[i + 2 ..][0..4], .little);
                const first = std.mem.readInt(u32, cl[i + 6 ..][0..4], .little);
                var k: u32 = 0;
                while (k < count) : (k += 3) try f.triangle(rec, first + k, offset, clip, scene.smooth);
                i += 10;
            },
            else => return error.UnknownCommand,
        };
        try std.testing.expectEqual(cl.len, i);
    }

    fn triangle(f: *Fake, rec: u32, first: u32, offset: [2]i32, clip: [4]i32, smooth: bool) !void {
        const flags = f.word(rec);
        const stride = flags >> 8 & 255;
        const varyings = flags >> 24;
        const code_at = f.word(rec + 4) - mem_bus;
        const uni_at = f.word(rec + 8) - mem_bus;
        const code: [*]const u64 = @ptrCast(@alignCast(f.mem[code_at..].ptr));
        const uni: [*]const u32 = @ptrCast(@alignCast(f.mem[uni_at..].ptr));
        var p: [3][2]i32 = undefined;
        var vary: [3][2]f32 = undefined;
        for (0..3) |k| {
            const v = f.word(rec + 12) + (first + @as(u32, @intCast(k))) * stride;
            const xy = f.word(v);
            p[k] = .{ @as(i16, @bitCast(@as(u16, @truncate(xy)))) + offset[0], @as(i16, @bitCast(@as(u16, @truncate(xy >> 16)))) + offset[1] };
            try std.testing.expectEqual(@as(u32, @bitCast(@as(f32, 1))), f.word(v + 8));
            for (0..varyings) |n| vary[k][n] = @bitCast(f.word(v + 12 + @as(u32, @intCast(n)) * 4));
        }
        const side = struct {
            fn of(a: [2]i32, b: [2]i32, x: i32, y: i32) i64 {
                return @as(i64, b[0] - a[0]) * (y - a[1]) - @as(i64, b[1] - a[1]) * (x - a[0]);
            }
        };
        const area = side.of(p[0], p[1], p[2][0], p[2][1]);
        if (area == 0) return;
        for (0..h) |y| for (0..w) |x| {
            const px: i32 = @intCast(x);
            const py: i32 = @intCast(y);
            if (px < clip[0] or px >= clip[2] or py < clip[1] or py >= clip[3]) continue;
            var covered: [4]bool = undefined;
            for (&covered, shift) |*c, d| {
                const at_x = px * 16 + if (smooth) d[0] else 8;
                const at_y = py * 16 + if (smooth) d[1] else 8;
                c.* = true;
                for (0..3) |k| {
                    const e = side.of(p[k], p[(k + 1) % 3], at_x, at_y);
                    if (if (area > 0) e < 0 else e > 0) c.* = false;
                    // A sample on an edge belongs to one of the two
                    // triangles that share the edge.
                    const dx = (p[(k + 1) % 3][0] - p[k][0]) * std.math.sign(area);
                    const dy = (p[(k + 1) % 3][1] - p[k][1]) * std.math.sign(area);
                    if (e == 0 and !(dy < 0 or (dy == 0 and dx > 0))) c.* = false;
                }
            }
            if (std.mem.findScalar(bool, &covered, true) == null) continue;
            var parts: [2]sim.Varying = undefined;
            for (0..varyings) |n| {
                var sum: f64 = 0;
                for (0..3) |k| sum += @as(f64, vary[k][n]) * @as(f64, @floatFromInt(side.of(p[(k + 1) % 3], p[(k + 2) % 3], px * 16 + 8, py * 16 + 8)));
                parts[n] = .{ .part = @splat(@bitCast(@as(f32, @floatCast(sum / @as(f64, @floatFromInt(area)) - 3)))), .constant = 3 };
            }
            var samples: [4]sim.Vec = undefined;
            for (&samples, f.px[y][x]) |*s, c| s.* = @splat(c);
            var b: sim.Batch = .{
                .x = @splat(@intCast(x)),
                .y = @splat(@intCast(y)),
                .color = samples[0],
                .samples = if (smooth) &samples else null,
                .uniforms = uni[0..max_uniforms],
                .vary = parts[0..varyings],
                .mem = f.mem,
                .mem_base = mem_bus,
            };
            var n: usize = 0;
            // The end of the thread is two instructions before the end.
            while (code[n] >> 60 != 3) n += 1;
            sim.run(code[0 .. n + 3], &b) catch |e| {
                std.debug.print("{s} at {d}\n", .{ b.why, b.at });
                return e;
            };
            if (b.wrote == 0) continue;
            for (&f.px[y][x], covered) |*s, c| if (c or !smooth) {
                s.* = b.color[0];
            };
        };
    }

    /// The pixel as the V3D stores it: the mean of its samples.
    fn pixel(f: *const Fake, x: usize, y: usize) [4]u8 {
        var out: [4]u8 = undefined;
        for (&out, lane) |*o, l| {
            var sum: u32 = 2;
            for (f.px[y][x]) |s| sum += (s >> l) & 255;
            o.* = @intCast(sum / 4);
        }
        return out;
    }
};

/// Two triangles for X0 Y0 X1 Y1 in pixels.
fn testRect(comptime V: type, out: []V, r: [4]i16) void {
    const corners = [6][2]i16{ .{ r[0], r[1] }, .{ r[2], r[1] }, .{ r[2], r[3] }, .{ r[0], r[1] }, .{ r[2], r[3] }, .{ r[0], r[3] } };
    for (out[0..6], corners) |*v, c| {
        v.* = if (V == Vertex) .{ .x = c[0] * 16, .y = c[1] * 16 } else .{ .x = c[0] * 16, .y = c[1] * 16, .u = @floatFromInt(c[0] - r[0]), .v = @floatFromInt(c[1] - r[1]) };
    }
}

test "the parts of a scene lie one over the other, each at its place and in its clip" {
    var f: Fake = undefined;
    try f.open();
    defer f.close();
    try std.testing.expect(loadShader(off_shader, off_test_shaders - off_shader, @embedFile("../../qpu/shaders/fill.tcl"), .one));
    // The mean of the pixel and the color, then a page of 8 by 8 texels
    // where a texel of 0 leaves the pixel.
    try std.testing.expect(loadPrograms(&.{
        "set c [qpu uniform]\nset d [qpu tile]\nqpu write [expr {(($c >> 1) & 0x7f7f7f7f) + (($d >> 1) & 0x7f7f7f7f)}]",
        "set page [qpu uniform]\nset u [qpu vary]\nset v [qpu vary]\nset c [qpu load [expr {$page + (int($v) * 8 + int($u)) * 4}]]\nqpu writeif [expr {$c != 0}] $c",
    }));
    const clear = [4]u8{ 10, 20, 30, 255 };
    const red = [4]u8{ 200, 0, 0, 255 };
    const blue = [4]u8{ 0, 0, 240, 255 };
    const verts = f.space(Vertex, 0, 15);
    testRect(Vertex, verts[0..], .{ -4, -4, 20, 20 });
    testRect(Vertex, verts[6..], .{ 0, 0, 10, 10 });
    // A slope through many pixels.
    verts[12] = .{ .x = 0, .y = 30 * 16 };
    verts[13] = .{ .x = 47 * 16, .y = 33 * 16 };
    verts[14] = .{ .x = 0, .y = 40 * 16 };
    const page = f.space(u32, 1024, 64);
    for (page, 0..) |*t, i| t.* = if (i % 3 == 0) 0 else pack(.{ @intCast(i), 99, 7, 255 });
    const pics = f.space(PictureVertex, 2048, 18);
    testRect(PictureVertex, pics[0..], .{ 0, 0, 8, 8 });
    testRect(PictureVertex, pics[6..], .{ 12, 3, 20, 11 });
    testRect(PictureVertex, pics[12..], .{ 0, 25, 8, 33 });
    const page_bus = [1]u32{bus(@intFromPtr(page.ptr))};
    const half_of = [1]u32{pack(.{ 100, 100, 100, 255 })};
    const items = [2]Item{
        .{ .rect = .{ 0, 0, 6, 40 }, .program = 0, .uniforms = &half_of },
        .{ .rect = .{ 30, 6, 48, 9 }, .program = 0, .uniforms = &half_of },
    };
    const slope: Part = .{ .mesh = .{ .vertices = verts, .draws = &.{.{ .first = 12, .count = 3, .color = 1 }} } };
    const parts = [_]Part{
        .{ .mesh = .{ .vertices = verts, .draws = &.{ .{ .first = 0, .count = 6, .color = 0 }, .{ .first = 6, .count = 6, .color = 1 } }, .offset = .{ 5 * 16, 3 * 16 }, .clip = .{ 3, 2, 18, 60 } } },
        slope,
        .{ .pictures = .{ .vertices = pics, .program = 1, .uniforms = &page_bus, .offset = .{ 32, 16 }, .clip = .{ 0, 0, 48, 34 } } },
        .{ .items = &items },
        .{ .mesh = .{ .vertices = verts, .draws = &.{.{ .first = 6, .count = 6, .color = 0 }}, .offset = .{ -16, 7 * 16 } } },
    };
    var alone: Fake = undefined;
    alone.mem = f.mem;
    for ([_]bool{ true, false }) |smooth| {
        try alone.draw(&.{ .clear = clear, .colors = &.{ red, blue }, .parts = &.{slope}, .smooth = smooth });
        try f.draw(&.{ .clear = clear, .colors = &.{ red, blue }, .parts = &parts, .smooth = smooth });
        var mixed: u32 = 0;
        for (0..Fake.h) |y| for (0..Fake.w) |x| {
            var want = clear;
            if (x >= 3 and x < 18 and y >= 2 and y < 23) {
                want = if (x >= 5 and x < 15 and y >= 3 and y < 13) blue else red;
            }
            if (y >= 28) {
                want = alone.pixel(x, y);
                mixed += @intFromBool(want[2] != clear[2] and want[2] != blue[2]);
            }
            for ([_][2]usize{ .{ 2, 1 }, .{ 14, 4 }, .{ 2, 26 } }) |o| {
                if (y >= 34 or x < o[0] or y < o[1] or x >= o[0] + 8 or y >= o[1] + 8) continue;
                const i = (y - o[1]) * 8 + x - o[0];
                if (i % 3 != 0) want = .{ @intCast(i), 99, 7, 255 };
            }
            if (x < 6 or (x >= 30 and y >= 6 and y < 9)) for (&want, [4]u8{ 100, 100, 100, 255 }) |*c, k| {
                c.* = c.* / 2 + k / 2;
            };
            if (x < 9 and y >= 7 and y < 17) want = red;
            std.testing.expectEqual(want, f.pixel(x, y)) catch |e| {
                std.debug.print("pixel {d} {d}, smooth {}, {any} not {any}\n", .{ x, y, smooth, f.pixel(x, y), want });
                return e;
            };
        };
        try std.testing.expectEqual(smooth, mixed > 10);
    }
}

test "the triangle of an item holds its rectangle and stays in the range of a vertex" {
    var f: Fake = undefined;
    try f.open();
    defer f.close();
    for ([_][4]u16{ .{ 0, 0, 2047, 2047 }, .{ 2046, 0, 2047, 3 }, .{ 1000, 1023, 2047, 2046 }, .{ 0, 0, 1023, 1024 }, .{ 5, 6, 5000, 7 }, .{ 9, 9, 3, 3 } }) |rect| {
        boxRecord(3, 0, 0, rect, 2047, 2047);
        const b = cut(rect, 2047, 2047);
        const v = @as([*]const Vertex, @ptrFromInt(at(off_vertices + 3 * 72)))[0..3];
        // The coordinates of a corner on the two sides at the right
        // angle: inside when both are 0 or more, with a sum of 1 or less.
        for ([2]usize{ 0, 2 }) |i| for ([2]usize{ 1, 3 }) |j| {
            if (b[2] == b[0] or b[3] == b[1]) continue;
            const s = @as(f64, @floatFromInt(@as(i32, b[i]) * 16 - v[0].x)) / @as(f64, @floatFromInt(@as(i32, v[1].x) - v[0].x));
            const t = @as(f64, @floatFromInt(@as(i32, b[j]) * 16 - v[0].y)) / @as(f64, @floatFromInt(@as(i32, v[2].y) - v[0].y));
            try std.testing.expect(s >= 0 and t >= 0 and s + t <= 1);
        };
    }
}

test "a scene with a number out of its range is refused" {
    var f: Fake = undefined;
    try f.open();
    defer f.close();
    const verts = f.space(Vertex, 0, 6);
    const pics = f.space(PictureVertex, 1024, 6);
    const one = [1]Item{.{ .rect = .{ 0, 0, 1, 1 }, .program = 0, .uniforms = &.{} }};
    const colors: []const [4]u8 = &.{.{ 1, 2, 3, 4 }};
    programs = 1;
    const good = [_]Part{ .{ .mesh = .{ .vertices = verts, .draws = &.{.{ .first = 3, .count = 3, .color = 0 }} } }, .{ .pictures = .{ .vertices = pics, .program = 0, .uniforms = &.{} } }, .{ .items = &one } };
    try std.testing.expect(fits(&.{ .clear = @splat(0), .colors = colors, .parts = &good }, 48, 40));
    for ([_]Part{
        .{ .mesh = .{ .vertices = verts, .draws = &.{.{ .first = 4, .count = 3, .color = 0 }} } },
        .{ .mesh = .{ .vertices = verts, .draws = &.{.{ .first = 7, .count = 0, .color = 0 }} } },
        .{ .mesh = .{ .vertices = verts, .draws = &.{.{ .first = 0, .count = 3, .color = 1 }} } },
        .{ .pictures = .{ .vertices = pics, .program = 1, .uniforms = &.{} } },
        .{ .pictures = .{ .vertices = pics[0..5], .program = 0, .uniforms = &.{} } },
        .{ .pictures = .{ .vertices = pics, .program = 0, .uniforms = &@as([max_uniforms + 1]u32, @splat(0)) } },
        .{ .items = &@as([max_prims + 1]Item, @splat(one[0])) },
    }) |p| try std.testing.expect(!fits(&.{ .clear = @splat(0), .colors = colors, .parts = &.{p} }, 48, 40));
    // The items and the pictures share the room of the uniforms.
    const many: [max_prims]Item = @splat(one[0]);
    try std.testing.expect(fits(&.{ .clear = @splat(0), .parts = &.{.{ .items = &many }} }, 48, 40));
    try std.testing.expect(!fits(&.{ .clear = @splat(0), .parts = &.{ .{ .items = &many }, good[1] } }, 48, 40));
}

test "the size of a fill" {
    try std.testing.expectEqual(@as(usize, 12), @sizeOf(Fill));
}
