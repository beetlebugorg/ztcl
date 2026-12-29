//! The V3D of a Raspberry Pi 5 through the DRM driver of Linux: buffers,
//! jobs, and nothing else. The programs that try `v3d7.zig` use it.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
pub const v3d = @import("v3d7.zig");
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
pub const Bo = struct { handle: u32, addr: u32, mem: []align(4096) u8 };
pub fn alloc(n: usize) Bo {
    var c: Create = .{ .size = @intCast(std.mem.alignForward(usize, n, 4096)) };
    call(2, &c);
    var m: Map = .{ .handle = c.handle };
    call(3, &m);
    const p = linux.syscall6(.mmap, 0, c.size, 3, 1, fd, m.offset);
    if (@as(isize, @bitCast(p)) < 0 and @as(isize, @bitCast(p)) > -4096) @panic("mmap");
    return .{ .handle = c.handle, .addr = c.offset, .mem = @as([*]align(4096) u8, @ptrFromInt(p))[0..c.size] };
}
pub fn free(b: Bo) void {
    _ = linux.syscall2(.munmap, @intFromPtr(b.mem.ptr), b.mem.len);
    // DRM_IOCTL_GEM_CLOSE.
    const h = [2]u32{ b.handle, 0 };
    _ = linux.syscall3(.ioctl, fd, 1 << 30 | 8 << 16 | 'd' << 8 | 9, @intFromPtr(&h));
}
pub fn now() f64 {
    var t: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC, &t);
    return @as(f64, @floatFromInt(t.sec)) * 1e3 + @as(f64, @floatFromInt(t.nsec)) / 1e6;
}
/// Gives a job to the chip and waits for its image. ALL are the buffers that
/// it uses.
pub fn run(all: []const Bo, img: Bo, j: v3d.Job) void {
    var h: [8]u32 = undefined;
    for (all, h[0..all.len]) |b, *x| x.* = b.handle;
    var s: Submit = .{ .bcl = j.bin, .rcl = j.render, .qma = j.tile_memory, .qms = j.tile_memory_size, .qts = j.tile_state, .handles = @intFromPtr(&h), .count = @intCast(all.len) };
    call(0, &s);
    var w: Wait = .{ .handle = img.handle, .timeout = 2_000_000_000 };
    call(1, &w);
}
pub fn open() void {
    const r: isize = @bitCast(linux.syscall4(.openat, @bitCast(@as(isize, -100)), @intFromPtr("/dev/dri/renderD128"), 0o2000002, 0));
    if (r < 0) {
        print("no /dev/dri/renderD128: {d}\n", .{r});
        linux.exit(1);
    }
    fd = @intCast(r);
}
