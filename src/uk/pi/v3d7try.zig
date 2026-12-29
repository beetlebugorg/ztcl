//! Runs the lists of `v3d7.zig` on a Raspberry Pi 5 under Linux, by the DRM
//! driver and with no Mesa: draws boxes, checks each pixel, and measures.
//!
//!     zig build-exe v3d7try.zig -target aarch64-linux-musl -O ReleaseFast
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const drm = @import("v3d7drm.zig");
const v3d = drm.v3d;
const print = std.debug.print;

pub fn main() void {
    drm.open();
    var prng = std.Random.DefaultPrng.init(1);
    const rnd = prng.random();
    var fills: [2000]v3d.Fill = undefined;
    for ([_][2]u32{ .{ 128, 128 }, .{ 800, 480 }, .{ 1920, 1080 }, .{ 1366, 768 }, .{ 65, 63 } }) |d| for ([_]bool{ false, true }) |bgra| {
        const stride = std.mem.alignForward(u32, d[0] * 4, 64);
        const img = drm.alloc(stride * d[1]);
        const want = std.heap.page_allocator.alloc(u32, d[0] * d[1]) catch return;
        const job = drm.alloc(v3d.size(.{ .addr = 0, .width = d[0], .height = d[1], .stride = stride }, fills.len));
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
            drm.run(&.{ job, img }, img, v3d.build(job.mem, job.addr, t, back, fills[0..n]));
            var bad: usize = 0;
            var first: ?[4]u32 = null;
            for (0..d[1]) |y| for (0..d[0]) |x| {
                const g = std.mem.readInt(u32, img.mem[y * stride + x * 4 ..][0..4], .little);
                if (g != want[y * d[0] + x]) {
                    bad += 1;
                    if (first == null) first = .{ @intCast(x), @intCast(y), g, want[y * d[0] + x] };
                }
            };
            const t0 = drm.now();
            for (0..100) |_| _ = v3d.build(job.mem, job.addr, t, back, fills[0..n]);
            const t1 = drm.now();
            const j = v3d.build(job.mem, job.addr, t, back, fills[0..n]);
            for (0..100) |_| drm.run(&.{ job, img }, img, j);
            print("{d}x{d} {s} {d:>4} boxes: {d} wrong pixels, lists {d:.2} ms, chip {d:.2} ms", .{ d[0], d[1], if (bgra) "BGRA" else "RGBA", n, bad, (t1 - t0) / 100, (drm.now() - t1) / 100 });
            if (first) |f| print("  first at {d},{d}: {x:0>8}, not {x:0>8}", .{ f[0], f[1], f[2], f[3] });
            print("\n", .{});
        }
    };
}
fn px(c: [4]u8, bgra: bool) u32 {
    return @bitCast(if (bgra) [4]u8{ c[2], c[1], c[0], c[3] } else c);
}
