//! The 2D virtio GPU (device ID 16), from section 5.7 of the virtio 1.2
//! specification of OASIS, for the `vm` target of a boot image
//! (docs/dev/boot-images.md, section 9): the kernel of the guest draws
//! the console of DRM and its `fbdev` emulation into a resource, and the
//! host shows the scanout in a window (`ztk run --vm`).
//!
//! The device offers no feature bit: no 3D, no EDID, and no blob. It has
//! one scanout of the size of `Gpu.width` and `Gpu.height`. The control
//! queue (0) runs these commands, each with a response in the writable
//! part of its chain:
//!
//! - GET_DISPLAY_INFO: the one scanout, enabled, at its size.
//! - RESOURCE_CREATE_2D and RESOURCE_UNREF: a resource of 4 bytes for
//!   each pixel, in host memory, at most `max_side` pixels on each side,
//!   `max_resources` of them, and `Gpu.budget` bytes for all of them.
//! - RESOURCE_ATTACH_BACKING and RESOURCE_DETACH_BACKING: the pages of
//!   guest memory of a resource, at most `max_entries` ranges.
//! - TRANSFER_TO_HOST_2D: a rectangle of the backing to the host copy, a
//!   row at a time with the stride of the resource.
//! - SET_SCANOUT and RESOURCE_FLUSH: the resource of the scanout, and a
//!   rectangle that changed, which goes to `Host.present`. The rectangle
//!   of SET_SCANOUT is checked, and the scanout shows the whole resource.
//!
//! A command with the fence flag gets the flag and the fence ID in its
//! response, after the work of the command. Each rectangle is checked
//! against its resource, and a bad one gets ERR_INVALID_PARAMETER.
//!
//! Each request is input of the guest. The sizes of the device bound the
//! host memory that a guest can use (`Gpu.budget`) and the work of one
//! command: an attach reads only the bytes of its entries, a transfer
//! reads the backing in one pass over its ranges, and each sum of a guest
//! address or offset is checked for overflow. The
//! cursor queue (1) consumes UPDATE_CURSOR and MOVE_CURSOR with no action
//! in this version: the guest of a boot image has no pointer cursor of
//! its own.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const queue = @import("queue.zig");
const Mem = queue.Mem;
const Queue = queue.Queue;
const Chain = queue.Chain;

pub const id = 16;

pub const max_resources = 64;
/// The most pixels of a side of a resource.
pub const max_side = 16384;
/// The most bytes of the host copies of all the resources of a device,
/// unless the monitor gives another budget: two frames of 4K.
pub const default_budget = 128 << 20;
pub const max_entries = 16384;

pub const cmd = struct {
    pub const get_display_info: u32 = 0x0100;
    pub const resource_create_2d: u32 = 0x0101;
    pub const resource_unref: u32 = 0x0102;
    pub const set_scanout: u32 = 0x0103;
    pub const resource_flush: u32 = 0x0104;
    pub const transfer_to_host_2d: u32 = 0x0105;
    pub const resource_attach_backing: u32 = 0x0106;
    pub const resource_detach_backing: u32 = 0x0107;
    pub const update_cursor: u32 = 0x0300;
    pub const move_cursor: u32 = 0x0301;
};

pub const resp = struct {
    pub const ok_nodata: u32 = 0x1100;
    pub const ok_display_info: u32 = 0x1101;
    pub const err_unspec: u32 = 0x1200;
    pub const err_out_of_memory: u32 = 0x1201;
    pub const err_invalid_scanout_id: u32 = 0x1202;
    pub const err_invalid_resource_id: u32 = 0x1203;
    pub const err_invalid_parameter: u32 = 0x1205;
};

const flag_fence: u32 = 1;
const hdr_size = 24;
const max_scanouts = 16;

/// The formats of a 2D resource: 4 bytes for each pixel, in the order of
/// their names in memory.
pub const Format = enum(u32) {
    b8g8r8a8 = 1,
    b8g8r8x8 = 2,
    a8r8g8b8 = 3,
    x8r8g8b8 = 4,
    r8g8b8a8 = 67,
    x8b8g8r8 = 68,
    a8b8g8r8 = 121,
    r8g8b8x8 = 134,
    _,

    fn known(f: Format) bool {
        return switch (f) {
            .b8g8r8a8, .b8g8r8x8, .a8r8g8b8, .x8r8g8b8, .r8g8b8a8, .x8b8g8r8, .a8b8g8r8, .r8g8b8x8 => true,
            _ => false,
        };
    }
};

pub const Rect = struct {
    x: u32,
    y: u32,
    width: u32,
    height: u32,

    fn read(b: []const u8) Rect {
        return .{ .x = le(b[0..4]), .y = le(b[4..8]), .width = le(b[8..12]), .height = le(b[12..16]) };
    }

    /// True when the rectangle is inside a resource of `w` by `h`.
    fn inside(r: Rect, w: u32, h: u32) bool {
        return @as(u64, r.x) + r.width <= w and @as(u64, r.y) + r.height <= h;
    }
};

/// A frame for the host: the pixels of the resource of the scanout, and
/// the rectangle that changed. `pixels` is valid only during the call of
/// `Host.present`: a later RESOURCE_UNREF frees them.
pub const Frame = struct {
    pixels: []const u8,
    width: u32,
    height: u32,
    /// The bytes of a row: 4 for each pixel.
    stride: u32,
    format: Format,
    dirty: Rect,
};

pub const Host = struct {
    ctx: *anyopaque,
    present: *const fn (ctx: *anyopaque, f: Frame) void,
};

const Range = struct { addr: u64, len: u32 };

const Resource = struct {
    format: Format,
    width: u32,
    height: u32,
    pixels: []u8,
    backing: []Range = &.{},
};

pub const Gpu = struct {
    gpa: std.mem.Allocator,
    host: Host,
    width: u32 = 1280,
    height: u32 = 800,
    resources: std.AutoHashMapUnmanaged(u32, Resource) = .empty,
    /// The resource of the scanout, or 0.
    scanout: u32 = 0,
    /// The most bytes of the host copies of all the resources, and the
    /// bytes of the resources now.
    budget: u64 = default_budget,
    used: u64 = 0,

    pub fn deinit(g: *Gpu) void {
        var it = g.resources.valueIterator();
        while (it.next()) |r| {
            g.gpa.free(r.pixels);
            g.gpa.free(r.backing);
        }
        g.resources.deinit(g.gpa);
    }

    /// The configuration space: events_read, events_clear, num_scanouts,
    /// and num_capsets, each a 32-bit word.
    pub fn config(g: *const Gpu, offset: u64) u32 {
        _ = g;
        return switch (offset) {
            8 => 1,
            else => 0,
        };
    }

    /// Runs each chain of the control queue and writes its response. Gives
    /// true when a chain went to the used ring.
    pub fn control(g: *Gpu, q: *Queue, mem: Mem) bool {
        var any = false;
        while (q.next(mem)) |head| {
            any = true;
            const n = if (Chain.read(q, mem, head)) |c| g.command(mem, &c) else 0;
            q.putUsed(mem, head, n);
        }
        return any;
    }

    /// Consumes each chain of the cursor queue with no action.
    pub fn cursor(g: *Gpu, q: *Queue, mem: Mem) bool {
        _ = g;
        var any = false;
        while (q.next(mem)) |head| {
            any = true;
            q.putUsed(mem, head, 0);
        }
        return any;
    }

    /// Runs the command of a chain and writes its response. Gives the
    /// count of bytes of the response.
    fn command(g: *Gpu, mem: Mem, c: *const Chain) u32 {
        // The request: the readable buffers, the first with the header.
        var req: [hdr_size + 64]u8 = @splat(0);
        var have: usize = 0;
        var first_out: ?usize = null;
        for (c.bufs[0..c.n], c.writable[0..c.n], 0..) |b, w, i| {
            if (w) {
                if (first_out == null) first_out = i;
                continue;
            }
            const k = @min(b.len, req.len - have);
            @memcpy(req[have..][0..k], b[0..k]);
            have += k;
        }
        const out_i = first_out orelse return 0;
        const out = c.bufs[out_i];
        if (have < hdr_size or out.len < hdr_size) return 0;
        const kind = le(req[0..4]);
        const flags = le(req[4..8]);
        var r: Reply = .{ .out = out };
        r.kind = switch (kind) {
            cmd.get_display_info => g.displayInfo(&r),
            cmd.resource_create_2d => g.create(req[hdr_size..]),
            cmd.resource_unref => g.unref(le(req[hdr_size..][0..4])),
            cmd.set_scanout => g.setScanout(req[hdr_size..]),
            cmd.resource_flush => g.flush(req[hdr_size..]),
            cmd.transfer_to_host_2d => g.transfer(mem, req[hdr_size..]),
            cmd.resource_attach_backing => g.attach(c, req[hdr_size..]),
            cmd.resource_detach_backing => g.detach(le(req[hdr_size..][0..4])),
            else => resp.err_unspec,
        };
        // The header of the response, with the fence of the request.
        @memset(out[0..hdr_size], 0);
        std.mem.writeInt(u32, out[0..4], r.kind, .little);
        if (flags & flag_fence != 0) {
            std.mem.writeInt(u32, out[4..8], flag_fence, .little);
            @memcpy(out[8..16], req[8..16]);
            @memcpy(out[16..20], req[16..20]);
        }
        return @intCast(@max(hdr_size, r.len));
    }

    const Reply = struct {
        out: []u8,
        kind: u32 = resp.ok_nodata,
        len: usize = hdr_size,
    };

    fn displayInfo(g: *Gpu, r: *Reply) u32 {
        const size = hdr_size + max_scanouts * 24;
        if (r.out.len < size) return resp.err_unspec;
        @memset(r.out[hdr_size..size], 0);
        const m = r.out[hdr_size..][0..24];
        std.mem.writeInt(u32, m[8..12], g.width, .little);
        std.mem.writeInt(u32, m[12..16], g.height, .little);
        std.mem.writeInt(u32, m[16..20], 1, .little);
        r.len = size;
        return resp.ok_display_info;
    }

    fn create(g: *Gpu, b: []const u8) u32 {
        const rid = le(b[0..4]);
        const format: Format = @fromBackingInt(@intCast(le(b[4..8])));
        const w = le(b[8..12]);
        const h = le(b[12..16]);
        if (rid == 0 or g.resources.contains(rid)) return resp.err_invalid_resource_id;
        if (!format.known() or w == 0 or h == 0 or w > max_side or h > max_side) return resp.err_invalid_parameter;
        const bytes = @as(u64, w) * h * 4;
        if (bytes > g.budget - g.used or g.resources.count() >= max_resources) return resp.err_out_of_memory;
        const pixels = g.gpa.alloc(u8, @intCast(bytes)) catch return resp.err_out_of_memory;
        @memset(pixels, 0);
        g.resources.put(g.gpa, rid, .{ .format = format, .width = w, .height = h, .pixels = pixels }) catch {
            g.gpa.free(pixels);
            return resp.err_out_of_memory;
        };
        g.used += bytes;
        return resp.ok_nodata;
    }

    fn unref(g: *Gpu, rid: u32) u32 {
        const kv = g.resources.fetchRemove(rid) orelse return resp.err_invalid_resource_id;
        g.used -= kv.value.pixels.len;
        g.gpa.free(kv.value.pixels);
        g.gpa.free(kv.value.backing);
        if (g.scanout == rid) g.scanout = 0;
        return resp.ok_nodata;
    }

    fn attach(g: *Gpu, c: *const Chain, b: []const u8) u32 {
        const rid = le(b[0..4]);
        const n = le(b[4..8]);
        const res = g.resources.getPtr(rid) orelse return resp.err_invalid_resource_id;
        if (n == 0 or n > max_entries) return resp.err_invalid_parameter;
        // The entries follow the request of 32 bytes in the readable
        // buffers: 16 bytes each, an address, a length, and padding. Only
        // those bytes are read: the buffers of a chain can name the same
        // guest memory many times.
        const raw = g.gpa.alloc(u8, @as(usize, n) * 16) catch return resp.err_out_of_memory;
        defer g.gpa.free(raw);
        if (!readableAt(c, hdr_size + 8, raw)) return resp.err_invalid_parameter;
        const ranges = g.gpa.alloc(Range, n) catch return resp.err_out_of_memory;
        for (ranges, 0..) |*e, i| {
            const at = i * 16;
            e.* = .{ .addr = std.mem.readInt(u64, raw[at..][0..8], .little), .len = le(raw[at + 8 ..][0..4]) };
        }
        g.gpa.free(res.backing);
        res.backing = ranges;
        return resp.ok_nodata;
    }

    fn detach(g: *Gpu, rid: u32) u32 {
        const res = g.resources.getPtr(rid) orelse return resp.err_invalid_resource_id;
        g.gpa.free(res.backing);
        res.backing = &.{};
        return resp.ok_nodata;
    }

    fn transfer(g: *Gpu, mem: Mem, b: []const u8) u32 {
        const r = Rect.read(b[0..16]);
        const offset = std.mem.readInt(u64, b[16..24], .little);
        const rid = le(b[24..28]);
        const res = g.resources.getPtr(rid) orelse return resp.err_invalid_resource_id;
        if (!r.inside(res.width, res.height) or res.backing.len == 0) return resp.err_invalid_parameter;
        const stride = @as(u64, res.width) * 4;
        const row = @as(usize, r.width) * 4;
        // One pass over the ranges for all the rows: the offset of each
        // row is after the one before.
        var cur: Cursor = .{};
        var h: u32 = 0;
        while (h < r.height) : (h += 1) {
            const src = std.math.add(u64, offset, stride * h) catch return resp.err_invalid_parameter;
            const dst = (@as(usize, r.y) + h) * @as(usize, @intCast(stride)) + @as(usize, r.x) * 4;
            if (!readBacking(mem, res.backing, src, res.pixels[dst..][0..row], &cur)) return resp.err_invalid_parameter;
        }
        return resp.ok_nodata;
    }

    fn setScanout(g: *Gpu, b: []const u8) u32 {
        const r = Rect.read(b[0..16]);
        const sid = le(b[16..20]);
        const rid = le(b[20..24]);
        if (sid != 0) return resp.err_invalid_scanout_id;
        if (rid == 0) {
            // A resource ID of 0 turns the scanout off.
            g.scanout = 0;
            return resp.ok_nodata;
        }
        const res = g.resources.get(rid) orelse return resp.err_invalid_resource_id;
        if (!r.inside(res.width, res.height)) return resp.err_invalid_parameter;
        g.scanout = rid;
        return resp.ok_nodata;
    }

    fn flush(g: *Gpu, b: []const u8) u32 {
        const r = Rect.read(b[0..16]);
        const rid = le(b[16..20]);
        const res = g.resources.get(rid) orelse return resp.err_invalid_resource_id;
        if (!r.inside(res.width, res.height)) return resp.err_invalid_parameter;
        if (rid == g.scanout) g.host.present(g.host.ctx, .{
            .pixels = res.pixels,
            .width = res.width,
            .height = res.height,
            .stride = res.width * 4,
            .format = res.format,
            .dirty = r,
        });
        return resp.ok_nodata;
    }
};

/// A place in a backing: the index of a range and the offset in the
/// backing where that range starts.
const Cursor = struct { i: usize = 0, start: u64 = 0 };

/// Copies `dst.len` bytes from `offset` of the backing, a list of ranges
/// of guest memory read as one run of bytes. The search of the first
/// range starts at `cur`, and `cur` moves to the range of the end, so
/// reads at offsets that grow make one pass over the ranges. False when
/// a byte is past the end of the backing or outside the guest memory.
fn readBacking(mem: Mem, backing: []const Range, offset: u64, dst: []u8, cur: *Cursor) bool {
    if (offset < cur.start) cur.* = .{};
    while (cur.i < backing.len and offset >= cur.start + backing[cur.i].len) {
        cur.start += backing[cur.i].len;
        cur.i += 1;
    }
    var skip = offset - cur.start;
    var i = cur.i;
    var done: usize = 0;
    while (done < dst.len) : (i += 1) {
        if (i >= backing.len) return false;
        const e = backing[i];
        if (skip >= e.len) {
            skip -= e.len;
            continue;
        }
        const k: usize = @intCast(@min(@as(u64, e.len) - skip, dst.len - done));
        const addr = std.math.add(u64, e.addr, skip) catch return false;
        const src = mem.slice(addr, k) orelse return false;
        @memcpy(dst[done..][0..k], src);
        done += k;
        skip = 0;
    }
    return true;
}

/// Copies `dst.len` bytes from `offset` of the readable buffers of a
/// chain, read as one run of bytes. False when the buffers are shorter.
fn readableAt(c: *const Chain, offset: usize, dst: []u8) bool {
    var skip = offset;
    var done: usize = 0;
    for (c.bufs[0..c.n], c.writable[0..c.n]) |b, w| {
        if (done == dst.len) break;
        if (w) continue;
        if (skip >= b.len) {
            skip -= b.len;
            continue;
        }
        const k = @min(b.len - skip, dst.len - done);
        @memcpy(dst[done..][0..k], b[skip..][0..k]);
        done += k;
        skip = 0;
    }
    return done == dst.len;
}

fn le(b: *const [4]u8) u32 {
    return std.mem.readInt(u32, b, .little);
}

// ------------------------------------------------------------- the tests

/// A guest of the tests: its memory, the control queue, and the place of
/// the next request.
const TestGuest = struct {
    buf: []align(4096) u8,
    mem: Mem,
    q: Queue,
    /// The next free descriptor and the next free byte of the data area.
    desc: u16 = 0,
    data: u64 = 0x10000,
    avail: u16 = 0,

    fn init(a: std.mem.Allocator) !TestGuest {
        const buf = try a.alignedAlloc(u8, .fromByteUnits(4096), 1 << 20);
        @memset(buf, 0);
        return .{ .buf = buf, .mem = .{ .base = buf.ptr, .size = buf.len }, .q = .{ .num = 256, .desc = 0x1000, .avail = 0x2000, .used = 0x3000, .ready = true } };
    }

    /// Puts a chain of the request `req` and a response of `out_len`
    /// bytes, and gives the guest address of the response.
    fn send(t: *TestGuest, req: []const u8, out_len: u32) u64 {
        const head = t.desc;
        const in_at = t.data;
        @memcpy(t.buf[in_at..][0..req.len], req);
        t.data += std.mem.alignForward(u64, req.len, 64);
        const out_at = t.data;
        t.data += std.mem.alignForward(u64, out_len, 64);
        t.descriptor(in_at, @intCast(req.len), queue.desc_f_next, head + 1);
        t.descriptor(out_at, out_len, queue.desc_f_write, 0);
        t.mem.put(u16, t.q.avail + 4 + 2 * @as(u64, t.avail % t.q.num), head);
        t.avail += 1;
        t.mem.put(u16, t.q.avail + 2, t.avail);
        return out_at;
    }

    fn descriptor(t: *TestGuest, addr: u64, len: u32, flags: u16, next: u16) void {
        const at = t.q.desc + 16 * @as(u64, t.desc);
        t.mem.put(u64, at, addr);
        t.mem.put(u32, at + 8, len);
        t.mem.put(u16, at + 12, flags);
        t.mem.put(u16, at + 14, next);
        t.desc += 1;
    }

    fn kind(t: *TestGuest, out_at: u64) u32 {
        return t.mem.ptr(u32, out_at).?.*;
    }
};

fn request(buf: []u8, kind: u32, words: []const u32) []u8 {
    @memset(buf, 0);
    std.mem.writeInt(u32, buf[0..4], kind, .little);
    for (words, 0..) |w, i| std.mem.writeInt(u32, buf[hdr_size + 4 * i ..][0..4], w, .little);
    return buf[0 .. hdr_size + 4 * words.len];
}

const Seen = struct {
    frames: u32 = 0,
    last: ?Frame = null,
    copy: [64 * 32 * 4]u8 = undefined,
    fn present(ctx: *anyopaque, f: Frame) void {
        const s: *Seen = @ptrCast(@alignCast(ctx));
        s.frames += 1;
        @memcpy(s.copy[0..f.pixels.len], f.pixels);
        s.last = f;
    }
};

test "gpu: a frame from a resource to the host" {
    const a = std.testing.allocator;
    var t = try TestGuest.init(a);
    defer a.free(t.buf);
    var seen: Seen = .{};
    var g: Gpu = .{ .gpa = a, .host = .{ .ctx = &seen, .present = Seen.present }, .width = 1024, .height = 768 };
    defer g.deinit();
    var rb: [256]u8 = undefined;

    // The display: one scanout of 1024 by 768.
    const info = t.send(request(&rb, cmd.get_display_info, &.{}), hdr_size + max_scanouts * 24);
    try std.testing.expect(g.control(&t.q, t.mem));
    try std.testing.expectEqual(resp.ok_display_info, t.kind(info));
    try std.testing.expectEqual(@as(u32, 1024), t.mem.ptr(u32, info + hdr_size + 8).?.*);
    try std.testing.expectEqual(@as(u32, 1), t.mem.ptr(u32, info + hdr_size + 16).?.*);
    try std.testing.expectEqual(@as(u32, 1), g.config(8));

    // A resource of 64 by 32 with a backing of two ranges, 4 KiB and the
    // rest, so a row crosses from one range to the next.
    const created = t.send(request(&rb, cmd.resource_create_2d, &.{ 7, @backingInt(Format.b8g8r8x8), 64, 32 }), hdr_size);
    const total: u32 = 64 * 32 * 4;
    const back1: u64 = 0x40000;
    const back2: u64 = 0x60000;
    const attach_req = request(&rb, cmd.resource_attach_backing, &.{ 7, 2 });
    var attach_buf: [hdr_size + 8 + 32]u8 = @splat(0);
    @memcpy(attach_buf[0..attach_req.len], attach_req);
    std.mem.writeInt(u64, attach_buf[hdr_size + 8 ..][0..8], back1, .little);
    std.mem.writeInt(u32, attach_buf[hdr_size + 16 ..][0..4], 4096 + 100, .little);
    std.mem.writeInt(u64, attach_buf[hdr_size + 24 ..][0..8], back2, .little);
    std.mem.writeInt(u32, attach_buf[hdr_size + 32 ..][0..4], total - 4096 - 100, .little);
    const attached = t.send(&attach_buf, hdr_size);
    // The pixels of the guest: byte i of the run is i % 251.
    for (0..total) |i| {
        const at = if (i < 4196) back1 + i else back2 + (i - 4196);
        t.buf[at] = @intCast(i % 251);
    }
    // The transfer of a rectangle of 10 by 5 at (3, 2), then the scanout
    // and a flush.
    const offset: u32 = 2 * 64 * 4 + 3 * 4;
    const moved = t.send(request(&rb, cmd.transfer_to_host_2d, &.{ 3, 2, 10, 5, offset, 0, 7, 0 }), hdr_size);
    const scan = t.send(request(&rb, cmd.set_scanout, &.{ 0, 0, 64, 32, 0, 7 }), hdr_size);
    const flushed = t.send(request(&rb, cmd.resource_flush, &.{ 3, 2, 10, 5, 7, 0 }), hdr_size);
    try std.testing.expect(g.control(&t.q, t.mem));
    for ([_]u64{ created, attached, moved, scan, flushed }) |at| try std.testing.expectEqual(resp.ok_nodata, t.kind(at));
    try std.testing.expectEqual(@as(u32, 1), seen.frames);
    const f = seen.last.?;
    try std.testing.expectEqual(@as(u32, 256), f.stride);
    try std.testing.expectEqual(Rect{ .x = 3, .y = 2, .width = 10, .height = 5 }, f.dirty);
    // The pixels of the rectangle are the bytes of the guest, and the
    // ones outside it are still zero.
    for (0..32) |y| for (0..64 * 4) |xb| {
        const i = y * 256 + xb;
        const in = y >= 2 and y < 7 and xb >= 12 and xb < 52;
        try std.testing.expectEqual(if (in) @as(u8, @intCast(i % 251)) else 0, seen.copy[i]);
    };
}

test "gpu: the errors of the commands, and the fence of a response" {
    const a = std.testing.allocator;
    var t = try TestGuest.init(a);
    defer a.free(t.buf);
    var seen: Seen = .{};
    var g: Gpu = .{ .gpa = a, .host = .{ .ctx = &seen, .present = Seen.present } };
    defer g.deinit();
    var rb: [256]u8 = undefined;
    const cases = [_]struct { []const u32, u32, u32 }{
        .{ &.{ 0, 1, 8, 8 }, cmd.resource_create_2d, resp.err_invalid_resource_id },
        .{ &.{ 1, 999, 8, 8 }, cmd.resource_create_2d, resp.err_invalid_parameter },
        .{ &.{ 1, 1, 0, 8 }, cmd.resource_create_2d, resp.err_invalid_parameter },
        .{ &.{ 1, 1, 8000, 8000 }, cmd.resource_create_2d, resp.err_out_of_memory },
        .{ &.{ 1, 1, 1, max_side + 1 }, cmd.resource_create_2d, resp.err_invalid_parameter },
        .{ &.{ 2, 1, 8, 8 }, cmd.resource_create_2d, resp.ok_nodata },
        .{ &.{ 2, 1, 8, 8 }, cmd.resource_create_2d, resp.err_invalid_resource_id },
        // A transfer with no backing, and a rectangle past the edge.
        .{ &.{ 0, 0, 8, 8, 0, 0, 2, 0 }, cmd.transfer_to_host_2d, resp.err_invalid_parameter },
        .{ &.{ 4, 4, 5, 1, 2, 0 }, cmd.resource_flush, resp.err_invalid_parameter },
        .{ &.{ 0, 0, 8, 8, 1, 2 }, cmd.set_scanout, resp.err_invalid_scanout_id },
        .{ &.{ 0, 0, 8, 8, 0, 3 }, cmd.set_scanout, resp.err_invalid_resource_id },
        .{ &.{ 0, 0, 9, 8, 0, 2 }, cmd.set_scanout, resp.err_invalid_parameter },
        .{ &.{3}, cmd.resource_unref, resp.err_invalid_resource_id },
        .{ &.{ 2, 0 }, cmd.resource_attach_backing, resp.err_invalid_parameter },
        .{ &.{ 2, 5 }, cmd.resource_attach_backing, resp.err_invalid_parameter },
        .{ &.{}, 0x0999, resp.err_unspec },
        .{ &.{2}, cmd.resource_unref, resp.ok_nodata },
    };
    var outs: [cases.len]u64 = undefined;
    for (cases, &outs) |cs, *o| o.* = t.send(request(&rb, cs[1], cs[0]), hdr_size);
    try std.testing.expect(g.control(&t.q, t.mem));
    for (cases, outs, 0..) |cs, o, i| {
        if (t.kind(o) != cs[2]) std.debug.print("case {d}: 0x{x}\n", .{ i, t.kind(o) });
        try std.testing.expectEqual(cs[2], t.kind(o));
    }
    try std.testing.expectEqual(@as(u32, 0), g.resources.count());
    // The fence flag and ID come back in the response.
    const req = request(&rb, cmd.get_display_info, &.{});
    std.mem.writeInt(u32, req[4..8], flag_fence, .little);
    std.mem.writeInt(u64, req[8..16], 0x1234567890, .little);
    const o = t.send(req, hdr_size + max_scanouts * 24);
    try std.testing.expect(g.control(&t.q, t.mem));
    try std.testing.expectEqual(flag_fence, t.mem.ptr(u32, o + 4).?.*);
    try std.testing.expectEqual(@as(u64, 0x1234567890), t.mem.ptr(u64, o + 8).?.*);
    try std.testing.expectEqual(@as(u32, 0), seen.frames);
}

test "gpu: a backing past the guest memory and a short transfer fail" {
    var buf: [64]u8 = undefined;
    const mem: Mem = .{ .base = &buf, .size = buf.len };
    var dst: [16]u8 = undefined;
    var cur: Cursor = .{};
    try std.testing.expect(readBacking(mem, &.{ .{ .addr = 0, .len = 8 }, .{ .addr = 32, .len = 8 } }, 0, &dst, &cur));
    cur = .{};
    try std.testing.expect(!readBacking(mem, &.{ .{ .addr = 0, .len = 8 }, .{ .addr = 32, .len = 8 } }, 1, &dst, &cur));
    cur = .{};
    try std.testing.expect(!readBacking(mem, &.{.{ .addr = 60, .len = 16 }}, 0, &dst, &cur));
    // An address at the top of the 64-bit space with an offset in its
    // range overflows: an error, and no panic.
    cur = .{};
    try std.testing.expect(!readBacking(mem, &.{.{ .addr = std.math.maxInt(u64), .len = 32 }}, 4, &dst, &cur));
}

/// An allocator of the tests that gives the size of its largest
/// allocation.
const Largest = struct {
    max: usize = 0,

    fn allocator(l: *Largest) std.mem.Allocator {
        return .{ .ptr = l, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }
    fn alloc(ctx: *anyopaque, len: usize, al: std.mem.Alignment, ra: usize) ?[*]u8 {
        const l: *Largest = @ptrCast(@alignCast(ctx));
        l.max = @max(l.max, len);
        return std.testing.allocator.rawAlloc(len, al, ra);
    }
    fn resize(ctx: *anyopaque, m: []u8, al: std.mem.Alignment, n: usize, ra: usize) bool {
        const l: *Largest = @ptrCast(@alignCast(ctx));
        l.max = @max(l.max, n);
        return std.testing.allocator.rawResize(m, al, n, ra);
    }
    fn remap(ctx: *anyopaque, m: []u8, al: std.mem.Alignment, n: usize, ra: usize) ?[*]u8 {
        const l: *Largest = @ptrCast(@alignCast(ctx));
        l.max = @max(l.max, n);
        return std.testing.allocator.rawRemap(m, al, n, ra);
    }
    fn free(_: *anyopaque, m: []u8, al: std.mem.Alignment, ra: usize) void {
        std.testing.allocator.rawFree(m, al, ra);
    }
};

test "gpu: the bounds and the limits of the device against a hostile guest" {
    const a = std.testing.allocator;
    var t = try TestGuest.init(a);
    defer a.free(t.buf);
    var seen: Seen = .{};
    var largest: Largest = .{};
    var g: Gpu = .{ .gpa = largest.allocator(), .host = .{ .ctx = &seen, .present = Seen.present }, .budget = 3 * 64 * 64 * 4 };
    defer g.deinit();
    var rb: [256]u8 = undefined;

    // The budget of the device: 3 resources of 64 by 64, and an unref
    // gives the bytes back.
    var outs: [6]u64 = undefined;
    outs[0] = t.send(request(&rb, cmd.resource_create_2d, &.{ 1, 1, 64, 64 }), hdr_size);
    outs[1] = t.send(request(&rb, cmd.resource_create_2d, &.{ 2, 1, 64, 64 }), hdr_size);
    outs[2] = t.send(request(&rb, cmd.resource_create_2d, &.{ 3, 1, 64, 64 }), hdr_size);
    outs[3] = t.send(request(&rb, cmd.resource_create_2d, &.{ 4, 1, 64, 64 }), hdr_size);
    outs[4] = t.send(request(&rb, cmd.resource_unref, &.{3}), hdr_size);
    outs[5] = t.send(request(&rb, cmd.resource_create_2d, &.{ 4, 1, 64, 64 }), hdr_size);
    try std.testing.expect(g.control(&t.q, t.mem));
    const want = [_]u32{ resp.ok_nodata, resp.ok_nodata, resp.ok_nodata, resp.err_out_of_memory, resp.ok_nodata, resp.ok_nodata };
    for (want, outs) |w, o| try std.testing.expectEqual(w, t.kind(o));
    try std.testing.expectEqual(@as(u64, 3 * 64 * 64 * 4), g.used);

    // An attach of 2 entries, then 14 readable buffers of 1 MiB
    // each, all on the whole guest memory: the device reads 32 bytes of
    // entries and no more.
    largest.max = 0;
    const attach_req = request(&rb, cmd.resource_attach_backing, &.{ 1, 2 });
    @memcpy(t.buf[0x20000..][0..attach_req.len], attach_req);
    std.mem.writeInt(u64, t.buf[0x20000 + hdr_size + 8 ..][0..8], 0x80000, .little);
    std.mem.writeInt(u32, t.buf[0x20000 + hdr_size + 16 ..][0..4], 8192, .little);
    std.mem.writeInt(u64, t.buf[0x20000 + hdr_size + 24 ..][0..8], 0x90000, .little);
    std.mem.writeInt(u32, t.buf[0x20000 + hdr_size + 32 ..][0..4], 8192, .little);
    const head = t.desc;
    t.descriptor(0x20000, hdr_size + 8 + 32, queue.desc_f_next, head + 1);
    var k: u16 = 1;
    while (k < 15) : (k += 1) t.descriptor(0, 1 << 20, queue.desc_f_next, head + k + 1);
    const resp_at: u64 = 0xf0000;
    t.descriptor(resp_at, hdr_size, queue.desc_f_write, 0);
    t.mem.put(u16, t.q.avail + 4 + 2 * @as(u64, t.avail % t.q.num), head);
    t.avail += 1;
    t.mem.put(u16, t.q.avail + 2, t.avail);
    try std.testing.expect(g.control(&t.q, t.mem));
    try std.testing.expectEqual(resp.ok_nodata, t.kind(resp_at));
    try std.testing.expect(largest.max <= 64);
    try std.testing.expectEqual(@as(usize, 2), g.resources.get(1).?.backing.len);

    // A transfer at the largest offset, and one with an address at the
    // top of the 64-bit space: errors, and no panic.
    const big = t.send(request(&rb, cmd.transfer_to_host_2d, &.{ 0, 0, 4, 4, 0xffffffff, 0xffffffff, 1, 0 }), hdr_size);
    var top_buf: [hdr_size + 8 + 16]u8 = @splat(0);
    const top_req = request(&rb, cmd.resource_attach_backing, &.{ 2, 1 });
    @memcpy(top_buf[0..top_req.len], top_req);
    std.mem.writeInt(u64, top_buf[hdr_size + 8 ..][0..8], std.math.maxInt(u64), .little);
    std.mem.writeInt(u32, top_buf[hdr_size + 16 ..][0..4], 64 * 64 * 4, .little);
    const top = t.send(&top_buf, hdr_size);
    const moved = t.send(request(&rb, cmd.transfer_to_host_2d, &.{ 0, 1, 4, 4, 64 * 4, 0, 2, 0 }), hdr_size);
    try std.testing.expect(g.control(&t.q, t.mem));
    try std.testing.expectEqual(resp.err_invalid_parameter, t.kind(big));
    try std.testing.expectEqual(resp.ok_nodata, t.kind(top));
    try std.testing.expectEqual(resp.err_invalid_parameter, t.kind(moved));
}

test "gpu: a backing of one range for each pixel reads in one pass" {
    const a = std.testing.allocator;
    var t = try TestGuest.init(a);
    defer a.free(t.buf);
    var seen: Seen = .{};
    var g: Gpu = .{ .gpa = a, .host = .{ .ctx = &seen, .present = Seen.present } };
    defer g.deinit();
    var rb: [256]u8 = undefined;
    // A resource of 16 by 8 with 128 ranges of 4 bytes, in the reverse
    // order of the guest memory.
    const n = 16 * 8;
    const created = t.send(request(&rb, cmd.resource_create_2d, &.{ 5, 1, 16, 8 }), hdr_size);
    var req: [hdr_size + 8 + n * 16]u8 = @splat(0);
    const head = request(&rb, cmd.resource_attach_backing, &.{ 5, n });
    @memcpy(req[0..head.len], head);
    for (0..n) |i| {
        const at = hdr_size + 8 + i * 16;
        const addr: u64 = 0x80000 + 4 * (n - 1 - @as(u64, i));
        std.mem.writeInt(u64, req[at..][0..8], addr, .little);
        std.mem.writeInt(u32, req[at + 8 ..][0..4], 4, .little);
        std.mem.writeInt(u32, t.buf[@intCast(addr)..][0..4], @intCast(i), .little);
    }
    const attached = t.send(&req, hdr_size);
    const moved = t.send(request(&rb, cmd.transfer_to_host_2d, &.{ 0, 0, 16, 8, 0, 0, 5, 0 }), hdr_size);
    const scan = t.send(request(&rb, cmd.set_scanout, &.{ 0, 0, 16, 8, 0, 5 }), hdr_size);
    const flushed = t.send(request(&rb, cmd.resource_flush, &.{ 0, 0, 16, 8, 5, 0 }), hdr_size);
    try std.testing.expect(g.control(&t.q, t.mem));
    for ([_]u64{ created, attached, moved, scan, flushed }) |o| try std.testing.expectEqual(resp.ok_nodata, t.kind(o));
    for (0..n) |i| try std.testing.expectEqual(@as(u32, @intCast(i)), std.mem.readInt(u32, seen.copy[i * 4 ..][0..4], .little));
}
