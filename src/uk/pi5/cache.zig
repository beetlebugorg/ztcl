//! The data cache of the ARM, by address, for memory that the V3D reads or
//! writes: it does not see the cache.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const line = 64;
pub const Op = enum { clean, clean_invalidate, invalidate };

/// `sync` ends a group of calls.
pub fn range(comptime op: Op, addr: usize, len: usize) void {
    var a = addr & ~@as(usize, line - 1);
    while (a < addr + len) : (a += line) asm volatile (switch (op) {
            .clean => "dc cvac, %[a]",
            .clean_invalidate => "dc civac, %[a]",
            .invalidate => "dc ivac, %[a]",
        }
        :
        : [a] "r" (a),
        : .{ .memory = true });
}

pub fn sync() void {
    asm volatile ("dsb sy" ::: .{ .memory = true });
}

/// The tiles LIST of 64 by 64 pixels of an image with 4 bytes a pixel.
pub fn tiles(comptime op: Op, pixels: usize, width: u32, height: u32, list: []const u16) void {
    const columns = (width + 63) / 64;
    const pitch = @as(usize, width) * 4;
    for (list) |t| {
        const x0 = @as(usize, t % columns) * 256;
        const y0 = @as(usize, t / columns) * 64;
        for (y0..@min(y0 + 64, height)) |y| range(op, pixels + y * pitch + x0, @min(256, pitch - x0));
    }
    sync();
}
