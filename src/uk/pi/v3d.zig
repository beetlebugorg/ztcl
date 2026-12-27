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
        if (!loadShader(off_shader, off_test_shaders - off_shader, @embedFile("../../qpu/shaders/fill.tcl"))) return;
        if (!selfTest()) return;
        on = true;
        status = "on";
        again.reset();
        return;
    }
    const m = allocMemory(mem_size) orelse return fail("the firmware gave no memory");
    mem_bus = m;
    mem_arm = m & 0x3fff_ffff;
    mmu.setUncached(mem_arm, mem_arm + mem_size);
    if (!loadShader(off_shader, off_test_shaders - off_shader, @embedFile("../../qpu/shaders/fill.tcl"))) return;
    if (!selfTest()) return;
    on = true;
    status = "on";
    again.reset();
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

/// How the driver goes on after a job that failed. One job that does not
/// end must not turn the V3D off for the rest of a day: the driver tests
/// the V3D and goes on. `limit` failed jobs within `window_us` turn it
/// off, whatever ran between them: each failed job holds the program for
/// the time of `timeout_us`, so an app with a picture that hangs each
/// time would else stand still again and again, with a good job of a
/// button between two of them.
pub const Again = struct {
    /// The times of the last failed jobs, the newest last.
    at: [limit]i64 = @splat(0),
    /// The failed jobs since the boot or the last `reset`, up to `limit`.
    count: u8 = 0,
    /// The failed jobs after which the driver went on, since the boot.
    total: u32 = 0,

    pub const limit = 3;
    pub const window_us: i64 = 60_000_000;

    /// A job failed at the time NOW_US. True when the driver tests the
    /// V3D and goes on.
    pub fn failed(a: *Again, now_us: i64) bool {
        for (1..limit) |k| a.at[k - 1] = a.at[k];
        a.at[limit - 1] = now_us;
        if (a.count < limit) a.count += 1;
        if (a.count == limit and now_us - a.at[0] <= window_us) return false;
        a.total += 1;
        return true;
    }

    /// The V3D started new (`init`): the failed jobs of before do not
    /// count against it.
    pub fn reset(a: *Again) void {
        a.count = 0;
    }
};

var again: Again = .{};
/// The failed jobs after which the V3D went on, and the text of the last.
pub var recovered: u32 = 0;
pub var last_fail: []const u8 = "";
var last_fail_buf: [400]u8 = undefined;
/// Room for the reason of the test job and of the job before it, each
/// with its registers and up to 8 programs.
var status_buf: [640]u8 = undefined;

/// A job failed for the reason WHY. The caller draws this frame without
/// the V3D. `wait` stopped both control lists already, and each job
/// starts them new; the test job shows whether the V3D draws again. No
/// power off and on here: with a job that hangs, the firmware then
/// refuses the V3D (see `powered`).
fn jobFailed(why: []const u8) void {
    const n = @min(why.len, last_fail_buf.len);
    @memcpy(last_fail_buf[0..n], why[0..n]);
    last_fail = last_fail_buf[0..n];
    if (!again.failed(timer.monoNow(null))) return fail(last_fail);
    const lanes_before = lane;
    if (!selfTest()) {
        // The test job failed too: the status keeps both reasons, as the
        // registers of the first job are what a search needs.
        status = std.fmt.bufPrint(&status_buf, "{s}; the job before it: {s}", .{ status, last_fail }) catch status;
        return;
    }
    lane = lanes_before;
    recovered = again.total;
    status = std.fmt.bufPrint(&status_buf, "on, after {d} failed jobs; the last: {s}", .{ recovered, last_fail }) catch "on, after failed jobs";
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
    if (!ok) jobFailed("a job of the V3D failed");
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
    return start(target, width, height, clear, fills.len, null, true);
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

/// Writes the binning list of N draws and the render list of the tiles
/// TILES (the index row * columns + column of each, in order), or of all
/// tiles for null, then runs the binning and starts the render. With
/// SYNC it waits for the render; else `pending` keeps the start time for
/// `waitTiles`.
fn start(target: u32, width: u32, height: u32, clear: [4]u8, n: usize, tiles: ?[]const u16, sync: bool) bool {
    const wt = (width + tile - 1) / tile;
    const ht = (height + tile - 1) / tile;
    var bl = List{ .p = @ptrFromInt(at(off_bin_cl)) };
    bl.b(op_bin_config);
    bl.w(mem_bus + off_tile_alloc);
    bl.w(size_tile_alloc);
    bl.w(mem_bus + off_tile_state);
    bl.b(@intCast(wt));
    bl.b(@intCast(ht));
    bl.b(0x04); // the binner sets up the tile state itself
    bl.b(op_start_binning);
    // The binner keeps the primitive list format from job to job, so each
    // list sets it, as Mesa does: 16-bit indexes, triangles.
    bl.b(56);
    bl.b(0x32);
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
    for (0..n) |i| {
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
pub const max_programs = (off_tile_alloc - off_prim_shaders) / prim_room;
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
    for (texts, 0..) |text, k| if (!loadShader(off_prim_shaders + k * prim_room, prim_room, text)) return false;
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
    if (!start(bus(pixels), width, height, clear, n, tiles, false)) {
        pending_t0 = null;
        // The sorter of the tiles did not end: the render never started.
        jobFailed(stuckText("the sorter of a tile job of the V3D did not end"));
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
        jobFailed(stuckText("a tile job of the V3D did not end"));
        return false;
    }
    jobs += 1;
    last_us = timer.monoNow(null) - t0;
    return true;
}

/// START, the count of items of each program of the job, and the state
/// registers at the moment when the job was stopped (`stuck`). A read of
/// the registers after that shows a V3D that the driver has reset.
fn stuckText(start_text: []const u8) []const u8 {
    var w = std.Io.Writer.fixed(&fail_buf);
    w.print("{s}: items of each program", .{start_text}) catch {};
    for (job_counts[0..@min(programs, job_counts.len)]) |c| w.print(" {d}", .{c}) catch {};
    w.print("; ct0cs {x} ct1cs {x} ct0ca {x} ct1ca {x} pcs {x} bfc {x} rfc {x} errstat {x} dbge {x} srqcs {x} fdbg {x} {x} {x} {x}", .{ stuck[0], stuck[1], stuck[2], stuck[3], stuck[4], stuck[5], stuck[6], stuck[7], stuck[8], stuck[9], stuck[10], stuck[11], stuck[12], stuck[13] }) catch {};
    return w.buffered();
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

test "one failed job in an hour does not turn the V3D off, three in a minute do" {
    const s_us: i64 = 1_000_000;
    var a: Again = .{};
    // One failed job each hour, for a day: the driver goes on each time.
    for (0..24) |h| try std.testing.expect(a.failed(@as(i64, @intCast(h)) * 3600 * s_us));
    try std.testing.expectEqual(@as(u32, 24), a.total);
    // A picture that hangs each time it is drawn, with good jobs between:
    // the third within a minute turns the V3D off, and it stays off.
    var b: Again = .{};
    try std.testing.expect(b.failed(100 * s_us));
    try std.testing.expect(b.failed(102 * s_us));
    try std.testing.expect(!b.failed(104 * s_us));
    try std.testing.expect(!b.failed(105 * s_us));
    try std.testing.expectEqual(@as(u32, 2), b.total);
    // Two in a minute, and a third much later: on.
    var c: Again = .{};
    try std.testing.expect(c.failed(0));
    try std.testing.expect(c.failed(10 * s_us));
    try std.testing.expect(c.failed(200 * s_us));
    // Exactly at the edge of the minute it is off, one moment later on.
    var d: Again = .{};
    _ = d.failed(0);
    _ = d.failed(1);
    try std.testing.expect(!d.failed(Again.window_us));
    var e: Again = .{};
    _ = e.failed(0);
    _ = e.failed(1);
    try std.testing.expect(e.failed(Again.window_us + 2));
    // After a reset of the V3D the failed jobs of before do not count.
    b.reset();
    try std.testing.expect(b.failed(106 * s_us));
    try std.testing.expect(b.failed(107 * s_us));
    try std.testing.expect(!b.failed(108 * s_us));
}

test "the size of a fill" {
    try std.testing.expectEqual(@as(usize, 12), @sizeOf(Fill));
}
