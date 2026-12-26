//! The memory of `ztcl serve`: a pool for each worker, and one for the
//! server.
//!
//! Each request gives all its memory back at its end, and the next one
//! takes it again. `std.heap.smp_allocator` keeps free blocks in a list
//! for each CPU core, and it changes the list when another thread holds
//! it. So the blocks go from list to list, and the server took 650 MB for
//! requests that need less than 10. A pool has one set of lists: it grows
//! to the most that was in use at one time, and stays.
//!
//! A free block of up to 32 KiB stays in the pool until `deinit`. A
//! larger one goes back to the parent.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Allocator = std.mem.Allocator;
const Alignment = std.mem.Alignment;

pub const Pool = struct {
    parent: Allocator,
    /// Held for a few instructions. In the pool of a worker, only `cancel`
    /// comes from another thread.
    lock: std.atomic.Mutex = .unlocked,
    /// For each class, the first free block. It has the address of the next.
    free_blocks: [classes]?*Free = @splat(null),
    /// For each class, the part of its last slab that no block had yet.
    rest: [classes][]u8 = @splat(&.{}),
    slabs: std.ArrayList(*align(slab_len) [slab_len]u8) = .empty,

    const Free = struct { next: ?*Free };
    const slab_len = 64 * 1024;
    /// The blocks have 16 bytes to 32 KiB, in powers of two.
    const min_shift = 4;
    const max_shift = 15;
    const classes = max_shift - min_shift + 1;

    /// Call it when nothing uses a block of the pool any more.
    pub fn deinit(p: *Pool) void {
        for (p.slabs.items) |s| p.parent.free(s);
        p.slabs.deinit(p.parent);
        p.* = undefined;
    }

    pub fn allocator(p: *Pool) Allocator {
        return .{ .ptr = p, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    /// The class of a block, or null for one of the parent.
    fn class(len: usize, alignment: Alignment) ?usize {
        const size = @max(len, alignment.toByteUnits(), 1 << min_shift);
        if (size > 1 << max_shift) return null;
        return std.math.log2_int_ceil(usize, size) - min_shift;
    }

    fn take(p: *Pool) void {
        while (!p.lock.tryLock()) std.atomic.spinLoopHint();
    }

    fn alloc(ctx: *anyopaque, len: usize, alignment: Alignment, ra: usize) ?[*]u8 {
        const p: *Pool = @ptrCast(@alignCast(ctx));
        const c = class(len, alignment) orelse return p.parent.rawAlloc(len, alignment, ra);
        p.take();
        defer p.lock.unlock();
        if (p.free_blocks[c]) |b| {
            p.free_blocks[c] = b.next;
            return @ptrCast(b);
        }
        const size = @as(usize, 1) << @intCast(c + min_shift);
        if (p.rest[c].len == 0) {
            p.slabs.ensureUnusedCapacity(p.parent, 1) catch return null;
            const s = p.parent.alignedAlloc(u8, .fromByteUnits(slab_len), slab_len) catch return null;
            p.slabs.appendAssumeCapacity(s[0..slab_len]);
            p.rest[c] = s;
        }
        defer p.rest[c] = p.rest[c][size..];
        return p.rest[c].ptr;
    }

    fn resize(ctx: *anyopaque, memory: []u8, alignment: Alignment, new_len: usize, ra: usize) bool {
        const p: *Pool = @ptrCast(@alignCast(ctx));
        const old = class(memory.len, alignment);
        if (old != class(new_len, alignment)) return false;
        return old != null or p.parent.rawResize(memory, alignment, new_len, ra);
    }

    fn remap(ctx: *anyopaque, memory: []u8, alignment: Alignment, new_len: usize, ra: usize) ?[*]u8 {
        const p: *Pool = @ptrCast(@alignCast(ctx));
        const old = class(memory.len, alignment);
        if (old != class(new_len, alignment)) return null;
        return if (old != null) memory.ptr else p.parent.rawRemap(memory, alignment, new_len, ra);
    }

    fn free(ctx: *anyopaque, memory: []u8, alignment: Alignment, ra: usize) void {
        const p: *Pool = @ptrCast(@alignCast(ctx));
        const c = class(memory.len, alignment) orelse return p.parent.rawFree(memory, alignment, ra);
        const b: *Free = @ptrCast(@alignCast(memory.ptr));
        p.take();
        defer p.lock.unlock();
        b.* = .{ .next = p.free_blocks[c] };
        p.free_blocks[c] = b;
    }
};

test "pool: the same requests again take no new memory" {
    var p: Pool = .{ .parent = std.testing.allocator };
    defer p.deinit();
    const a = p.allocator();
    var random = std.Random.DefaultPrng.init(1);
    var slabs: usize = 0;
    for (0..50) |round| {
        random.seed(1);
        var held: [300][]align(64) u8 = undefined;
        for (&held, 0..) |*h, i| {
            h.* = try a.alignedAlloc(u8, .@"64", random.random().uintAtMost(usize, 50_000));
            @memset(h.*, @intCast(i % 251));
        }
        // No block lies on another one, also after it moves.
        for (&held, 0..) |*h, i| {
            const old = h.len;
            h.* = try a.realloc(h.*, old * 2);
            for (h.*[0..old]) |b| try std.testing.expectEqual(@as(u8, @intCast(i % 251)), b);
        }
        for (held) |h| a.free(h);
        if (round == 0) slabs = p.slabs.items.len;
        try std.testing.expectEqual(slabs, p.slabs.items.len);
    }
}

test "pool: the allocator does what std asks" {
    var p: Pool = .{ .parent = std.testing.allocator };
    defer p.deinit();
    try std.heap.testAllocator(p.allocator());
    try std.heap.testAllocatorAligned(p.allocator());
    try std.heap.testAllocatorLargeAlignment(p.allocator());
}
