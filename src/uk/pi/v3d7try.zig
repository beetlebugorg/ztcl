//! Runs the lists of `v3d7.zig` on a Raspberry Pi 5 under Linux, by the DRM
//! driver and with no Mesa: draws boxes, checks each pixel, and measures.
//!
//!     zig build-exe v3d7try.zig -target aarch64-linux-musl -O ReleaseFast
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const v3d = @import("v3d7.zig");
const linux = std.os.linux;
const print = std.debug.print;

const Create = extern struct { size: u32, flags: u32 = 0, handle: u32 = 0, offset: u32 = 0 };
const Map = extern struct { handle: u32, flags: u32 = 0, offset: u64 = 0 };
const Wait = extern struct { handle: u32, pad: u32 = 0, timeout: u64 };
const Submit = extern struct {
    bcl: [2]u32,
    rcl: [2]u32,
    in_bcl: u32 = 0,
    in_rcl: u32 = 0,
    out: u32 = 0,
    qma: u32,
    qms: u32,
    qts: u32,
    handles: u64,
    count: u32,
    flags: u32 = 0,
    perfmon: u32 = 0,
    pad: u32 = 0,
    extensions: u64 = 0,
};
var fd: usize = 0;
fn call(nr: u32, p: anytype) void {
    const T = @TypeOf(p.*);
    const rq = @as(usize, 3) << 30 | @as(usize, @sizeOf(T)) << 16 | 'd' << 8 | (0x40 + nr);
    const r: isize = @bitCast(linux.syscall3(.ioctl, fd, rq, @intFromPtr(p)));
    if (r < 0) {
        print("the kernel refused call {d}: {d}\n", .{ nr, r });
        linux.exit(1);
    }
}
const Bo = struct { handle: u32, addr: u32, mem: []align(4096) u8 };
fn alloc(n: usize) Bo {
    var c: Create = .{ .size = @intCast(std.mem.alignForward(usize, n, 4096)) };
    call(2, &c);
    var m: Map = .{ .handle = c.handle };
    call(3, &m);
    const p = linux.syscall6(.mmap, 0, c.size, 3, 1, fd, m.offset);
    if (@as(isize, @bitCast(p)) < 0 and @as(isize, @bitCast(p)) > -4096) @panic("mmap");
    return .{ .handle = c.handle, .addr = c.offset, .mem = @as([*]align(4096) u8, @ptrFromInt(p))[0..c.size] };
}
fn now() f64 {
    var t: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC, &t);
    return @as(f64, @floatFromInt(t.sec)) * 1e3 + @as(f64, @floatFromInt(t.nsec)) / 1e6;
}
fn run(job: Bo, img: Bo, j: v3d.Job) void {
    const h = [2]u32{ job.handle, img.handle };
    var s: Submit = .{ .bcl = j.bin, .rcl = j.render, .qma = j.tile_memory, .qms = j.tile_memory_size, .qts = j.tile_state, .handles = @intFromPtr(&h), .count = 2 };
    call(0, &s);
    var w: Wait = .{ .handle = img.handle, .timeout = 2_000_000_000 };
    call(1, &w);
}

pub fn main() void {
    const r: isize = @bitCast(linux.syscall4(.openat, @bitCast(@as(isize, -100)), @intFromPtr("/dev/dri/renderD128"), 0o2000002, 0));
    if (r < 0) return print("no /dev/dri/renderD128: {d}\n", .{r});
    fd = @intCast(r);
    var prng = std.Random.DefaultPrng.init(1);
    const rnd = prng.random();
    var fills: [2000]v3d.Fill = undefined;
    for ([_][2]u32{ .{ 128, 128 }, .{ 800, 480 }, .{ 1920, 1080 }, .{ 1366, 768 }, .{ 65, 63 } }) |d| for ([_]bool{ false, true }) |bgra| {
        const stride = std.mem.alignForward(u32, d[0] * 4, 64);
        const img = alloc(stride * d[1]);
        const want = std.heap.page_allocator.alloc(u32, d[0] * d[1]) catch return;
        const job = alloc(v3d.size(.{ .addr = 0, .width = d[0], .height = d[1], .stride = stride }, fills.len));
        const t: v3d.Target = .{ .addr = img.addr, .width = d[0], .height = d[1], .stride = stride, .bgra = bgra };
        for ([_]usize{ 0, 1, 200, 2000 }) |n| {
            const back = [4]u8{ 0x1a, 0x33, 0x4c, 0xff };
            for (want) |*p| p.* = px(back, bgra);
            for (fills[0..n]) |*f| {
                const x = rnd.uintLessThan(u32, d[0]);
                const y = rnd.uintLessThan(u32, d[1]);
                f.* = .{ .x0 = @intCast(x), .y0 = @intCast(y), .x1 = @intCast(x + 1 + rnd.uintLessThan(u32, @min(200, d[0] - x))), .y1 = @intCast(y + 1 + rnd.uintLessThan(u32, @min(100, d[1] - y))), .rgba = @bitCast(rnd.int(u32)) };
                for (f.y0..f.y1) |yy| @memset(want[yy * d[0] + f.x0 .. yy * d[0] + f.x1], px(f.rgba, bgra));
            }
            @memset(img.mem, 0xee);
            run(job, img, v3d.build(job.mem, job.addr, t, back, fills[0..n]));
            var bad: usize = 0;
            var first: ?[4]u32 = null;
            for (0..d[1]) |y| for (0..d[0]) |x| {
                const g = std.mem.readInt(u32, img.mem[y * stride + x * 4 ..][0..4], .little);
                if (g != want[y * d[0] + x]) {
                    bad += 1;
                    if (first == null) first = .{ @intCast(x), @intCast(y), g, want[y * d[0] + x] };
                }
            };
            const t0 = now();
            for (0..100) |_| _ = v3d.build(job.mem, job.addr, t, back, fills[0..n]);
            const t1 = now();
            const j = v3d.build(job.mem, job.addr, t, back, fills[0..n]);
            for (0..100) |_| run(job, img, j);
            print("{d}x{d} {s} {d:>4} boxes: {d} wrong pixels, lists {d:.2} ms, chip {d:.2} ms", .{ d[0], d[1], if (bgra) "BGRA" else "RGBA", n, bad, (t1 - t0) / 100, (now() - t1) / 100 });
            if (first) |f| print("  first at {d},{d}: {x:0>8}, not {x:0>8}", .{ f[0], f[1], f[2], f[3] });
            print("\n", .{});
        }
    };
}
fn px(c: [4]u8, bgra: bool) u32 {
    return @bitCast(if (bgra) [4]u8{ c[2], c[1], c[0], c[3] } else c);
}
