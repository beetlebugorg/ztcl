//! Tests of the heap of `heap.zig`: the size classes, the spans, the
//! large blocks, the collector, the page pool, and the owners of the
//! child interpreters.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const heap = @import("heap.zig");
const Heap = heap.Heap;
const Allocator = std.mem.Allocator;
const pagepool = @import("pagepool.zig");

test "each size class serves its block size" {
    var h = Heap.init(std.testing.allocator);
    defer h.deinit();
    const a = h.allocator();
    for (heap.class_size, 0..) |size, c| {
        try std.testing.expectEqual(c, heap.classOf(size));
        try std.testing.expectEqual(c, heap.classOf(size - 15 + 0 * c));
        const p = try a.alloc(u64, size / 8);
        @memset(p, 7);
        const s = h.find(@intFromPtr(p.ptr)).?;
        try std.testing.expectEqual(size, s.size);
        try std.testing.expect(!s.noscan);
    }
    // A block of bytes goes to a page that a scan skips.
    const bytes = try a.alloc(u8, 100);
    try std.testing.expect(h.find(@intFromPtr(bytes.ptr)).?.noscan);
}

test "blocks do not overlap and keep their data" {
    var h = Heap.init(std.testing.allocator);
    defer h.deinit();
    const a = h.allocator();
    var ptrs: [2000][]u64 = undefined;
    for (&ptrs, 0..) |*p, i| {
        p.* = try a.alloc(u64, 1 + i % 40);
        @memset(p.*, i);
    }
    for (ptrs, 0..) |p, i| for (p) |w| try std.testing.expectEqual(i, w);
}

test "large blocks and the address lookup" {
    var h = Heap.init(std.testing.allocator);
    defer h.deinit();
    const a = h.allocator();
    const big = try a.alloc(u64, 5000);
    const s = h.find(@intFromPtr(big.ptr) + 20000).?;
    try std.testing.expect(s.large);
    try std.testing.expectEqual(@intFromPtr(big.ptr), s.base);
    // A request with a large alignment is a large block.
    const al = try a.alignedAlloc(u8, .@"64", 100);
    try std.testing.expect(h.find(@intFromPtr(al.ptr)).?.large);
    try std.testing.expect(std.mem.isAligned(@intFromPtr(al.ptr), 64));
    // An address inside a page gives the page.
    const small = try a.alloc(u64, 3);
    try std.testing.expect(h.find(@intFromPtr(small.ptr) + 8) != null);
    // Addresses outside the heap give null.
    var local: u64 = 0;
    try std.testing.expect(h.find(@intFromPtr(&local)) == null);
    try std.testing.expect(h.find(0) == null);
    try std.testing.expect(h.find(std.math.maxInt(usize)) == null);
}

test "resize stays inside the block and remap never moves" {
    var h = Heap.init(std.testing.allocator);
    defer h.deinit();
    const a = h.allocator();
    var buf = try a.alloc(u64, 5);
    // The class of 40 bytes has 48 bytes.
    try std.testing.expect(a.resize(buf, 6));
    buf = buf.ptr[0..6];
    try std.testing.expect(!a.resize(buf, 7));
    const grown = try a.realloc(buf, 100);
    try std.testing.expect(grown.ptr != buf.ptr);
}

fn failMark(_: *anyopaque, h: *Heap) bool {
    // Marks one block, then reports a mark that did not finish.
    const first = h.spans.items[0];
    first.mark[0] |= 1;
    return false;
}

test "the span cache of resize forgets a freed span" {
    var h = Heap.init(std.testing.allocator);
    defer h.deinit();
    const a = h.allocator();
    const buf = try a.alloc(u64, 5);
    // A shrink needs no lookup, and a growth inside the 48 bytes holds.
    try std.testing.expect(a.resize(buf, 2));
    try std.testing.expect(a.resize(buf, 6));
    h.reset();
    // A block of the class of 16 bytes, maybe at the same chunk: the old
    // span of 48 bytes must not answer for it.
    const small = try a.alloc(u64, 2);
    try std.testing.expect(!a.resize(small, 3));
    try std.testing.expect(a.resize(small, 1));
}

test "a failed mark frees no block and leaves no mark bit" {
    var h = Heap.init(std.testing.allocator);
    defer h.deinit();
    const a = h.allocator();
    const p = try a.alloc(u64, 4);
    @memset(p, 0x1234);
    const bytes = h.bytes;
    var ctx: u8 = 0;
    h.roots_ctx = &ctx;
    h.roots_fn = failMark;
    heap.collect(&h);
    try std.testing.expect(!h.mark_ok);
    try std.testing.expectEqual(@as(u64, 0), h.collections);
    try std.testing.expectEqual(bytes, h.bytes);
    for (h.spans.items) |s| for (s.mark) |w| try std.testing.expectEqual(@as(u64, 0), w);
    for (p) |w| try std.testing.expectEqual(@as(u64, 0x1234), w);
}

test "reset frees all pages" {
    var h = Heap.init(std.testing.allocator);
    defer h.deinit();
    const a = h.allocator();
    for (0..1000) |_| _ = try a.alloc(u8, 70);
    _ = try a.alloc(u8, 100_000);
    try std.testing.expect(h.bytes > 100_000);
    h.reset();
    try std.testing.expectEqual(@as(usize, 0), h.bytes);
    _ = try a.alloc(u64, 4);
}

fn noRoots(_: *anyopaque, _: *Heap) bool {
    return true;
}

const TestCharge = struct {
    used: usize = 0,
    limit: usize = std.math.maxInt(usize),
    fn func(ctx: *anyopaque, len: usize, add: bool) bool {
        const c: *TestCharge = @ptrCast(@alignCast(ctx));
        if (add) {
            if (c.used + len > c.limit) return false;
            c.used += len;
        } else c.used -= len;
        return true;
    }
};

test "keep_min sets the least free pages that a sweep keeps" {
    var h = Heap.init(std.testing.allocator);
    defer h.deinit();
    // A heap of flat strings: the next collection is a quarter above the
    // live bytes, less than the 4 MiB of the default.
    h.threshold = 10 << 20;
    h.bytes = 9 << 20;
    try std.testing.expectEqual(@as(usize, 4 << 20), h.keepFree());
    h.keep_min = 256 << 10;
    try std.testing.expectEqual(@as(usize, 1 << 20), h.keepFree());
    h.bytes = 10 << 20;
    try std.testing.expectEqual(@as(usize, 256 << 10), h.keepFree());
}

test "the page pool charges each span, and a sweep gives the free pages back" {
    if (!pagepool.supported) return error.SkipZigTest;
    var h = Heap.init(std.testing.allocator);
    defer h.deinit();
    var charge: TestCharge = .{};
    h.usePool(.{ .ctx = &charge, .func = TestCharge.func }, std.testing.allocator);
    const a = h.allocator();
    // 64 MiB of blocks of 1,000 bytes, and one large block.
    for (0..64 * 1024) |_| {
        const p = try a.alloc(u8, 1000);
        @memset(p, 0x5a);
    }
    _ = try a.alloc(u8, 3 << 20);
    try std.testing.expectEqual(h.bytes, charge.used);
    // No root: the sweep frees each span, and the pool keeps at most the
    // pages of the next threshold.
    var ctx: u8 = 0;
    h.roots_ctx = &ctx;
    h.roots_fn = noRoots;
    heap.collect(&h);
    try std.testing.expectEqual(@as(usize, 0), h.bytes);
    try std.testing.expectEqual(@as(usize, 0), charge.used);
    const pool = &h.pool.?;
    try std.testing.expect(pool.returned >= 32 << 20);
    try std.testing.expect(pool.free_committed <= h.keepFree());
    // The pages come again and hold data.
    for (0..1024) |_| {
        const p = try a.alloc(u8, 1000);
        @memset(p, 0x77);
        try std.testing.expectEqual(@as(u8, 0x77), p[999]);
    }
    try std.testing.expectEqual(h.bytes, charge.used);
    // A charge that fails is an allocation that fails.
    charge.limit = charge.used;
    try std.testing.expectError(error.OutOfMemory, a.alloc(u8, 5 << 20));
}

test "a large block of the page pool grows at its address, with its charge" {
    if (!pagepool.supported or @sizeOf(usize) != 8) return error.SkipZigTest;
    var h = Heap.init(std.testing.allocator);
    defer h.deinit();
    var charge: TestCharge = .{};
    h.usePool(.{ .ctx = &charge, .func = TestCharge.func }, std.testing.allocator);
    const a = h.allocator();
    const buf = try a.alloc(u8, 2 << 20);
    buf[0] = 3;
    try std.testing.expect(a.resize(buf, 5 << 20));
    const grown = buf.ptr[0 .. 5 << 20];
    grown[grown.len - 1] = 4;
    try std.testing.expectEqual(@as(u8, 3), grown[0]);
    try std.testing.expectEqual(@as(usize, 5 << 20), charge.used);
    try std.testing.expectEqual(h.bytes, charge.used);
    try std.testing.expectEqual(@intFromPtr(buf.ptr), h.find(@intFromPtr(grown.ptr) + grown.len - 1).?.base);
    // Past the reserved addresses, or past the limit, it stays.
    try std.testing.expect(!a.resize(grown, 9 << 20));
    charge.limit = charge.used;
    try std.testing.expect(!a.resize(grown, 6 << 20));
    try std.testing.expectEqual(@as(usize, 5 << 20), charge.used);
    charge.limit = std.math.maxInt(usize);
}

test "a large string block of the page pool comes again with no charge while it is kept" {
    if (!pagepool.supported) return error.SkipZigTest;
    var h = Heap.init(std.testing.allocator);
    defer h.deinit();
    var charge: TestCharge = .{};
    h.usePool(.{ .ctx = &charge, .func = TestCharge.func }, std.testing.allocator);
    const a = h.allocator();
    var ctx: u8 = 0;
    h.roots_ctx = &ctx;
    h.roots_fn = noRoots;
    // A run above 1 MiB is a mapping of its own in the pool.
    const first = try a.alloc(u8, 2 << 20);
    @memset(first, 0x5a);
    heap.collect(&h);
    // The dead block is kept and is not charged.
    try std.testing.expectEqual(@as(usize, 0), charge.used);
    // A block of the same size is the kept block, charged again. A build
    // with safety checks fills a dead block and gives it back to the pool
    // (freeLarge), so only the charge is the same there, and the address
    // is the one of a new mapping: on arm64 Linux it differs.
    const again = try a.alloc(u8, 2 << 20);
    if (!heap.fill_dead) try std.testing.expectEqual(first.ptr, again.ptr);
    try std.testing.expectEqual(@as(usize, 2 << 20), charge.used);
    try std.testing.expectEqual(h.bytes, charge.used);
    heap.collect(&h);
    // A charge that fails leaves the block in the list.
    charge.limit = 0;
    try std.testing.expectError(error.OutOfMemory, a.alloc(u8, 2 << 20));
    charge.limit = std.math.maxInt(usize);
    const last = try a.alloc(u8, 2 << 20);
    if (!heap.fill_dead) try std.testing.expectEqual(first.ptr, last.ptr);
}

test "a large block of addresses comes again from the kept blocks with only zero words" {
    if (!pagepool.supported) return error.SkipZigTest;
    var h = Heap.init(std.testing.allocator);
    defer h.deinit();
    var charge: TestCharge = .{};
    h.usePool(.{ .ctx = &charge, .func = TestCharge.func }, std.testing.allocator);
    const a = h.allocator();
    var ctx: u8 = 0;
    h.roots_ctx = &ctx;
    h.roots_fn = noRoots;
    // A new mapping of the pool is zero, so the heap does not clear it.
    // `rawAlloc` shows the bytes of the heap: `alloc` of a build with
    // safety checks fills them.
    const n = (2 << 20) / @sizeOf(usize);
    const first: []usize = @as([*]usize, @ptrCast(@alignCast(a.rawAlloc(n * @sizeOf(usize), .of(usize), 0).?)))[0..n];
    for (first) |w| try std.testing.expectEqual(@as(usize, 0), w);
    // Old addresses in the dead block: its next use must not show them.
    const small = try a.alloc(usize, 4);
    @memset(first, @intFromPtr(small.ptr));
    heap.collect(&h);
    const again: []usize = @as([*]usize, @ptrCast(@alignCast(a.rawAlloc(n * @sizeOf(usize), .of(usize), 0).?)))[0..n];
    if (!heap.fill_dead) try std.testing.expectEqual(first.ptr, again.ptr);
    for (again) |w| try std.testing.expectEqual(@as(usize, 0), w);
    try std.testing.expectEqual(h.bytes, charge.used);
}

test "the reciprocal of each class gives the block of each offset of a page" {
    for (heap.class_size) |size| {
        const r = heap.recipOf(size);
        const s: heap.Span = .{ .base = 0, .len = 0, .size = size, .recip = r, .count = 0, .nwords = 0, .class = 0, .noscan = false, .large = false, .free = &.{}, .mark = &.{} };
        const page = @max(heap.pageBytes(size, 0), heap.pageBytes(size, heap.small_heap));
        try std.testing.expect(page <= 1 << 16);
        for (0..page) |off| try std.testing.expectEqual(off / size, s.blockAt(off));
    }
}

var test_root: usize = 0;

fn testRoots(_: *anyopaque, h: *Heap) bool {
    heap.markRange(h, @intFromPtr(&test_root), @sizeOf(usize));
    return true;
}

test "only its first address keeps the stack of a coroutine, and any address keeps another block (#2582)" {
    var h = Heap.init(std.testing.allocator);
    defer h.deinit();
    const a = h.allocator();
    var ctx: u8 = 0;
    h.roots_ctx = &ctx;
    h.roots_fn = testRoots;
    defer test_root = 0;
    // A block of the same size that is no stack, such as a large list.
    for ([_]bool{ true, false }) |is_stack| {
        const s = try a.alignedAlloc(u8, .@"16", heap.coro_stack_bytes);
        const at = @intFromPtr(s.ptr);
        if (is_stack) Heap.setCoroStack(a, s);
        test_root = at;
        heap.collect(&h);
        try std.testing.expect(!heap.isFree(&h, at));
        test_root = at + s.len / 2;
        heap.collect(&h);
        try std.testing.expectEqual(is_stack, heap.isFree(&h, at));
        test_root = 0;
        heap.collect(&h);
        try std.testing.expect(heap.isFree(&h, at));
    }
}

test "the mark reads the stack of a coroutine only from the address in its first word" {
    var h = Heap.init(std.testing.allocator);
    defer h.deinit();
    const a = h.allocator();
    var ctx: u8 = 0;
    h.roots_ctx = &ctx;
    h.roots_fn = testRoots;
    defer test_root = 0;
    const s = try a.alignedAlloc(u8, .@"16", heap.coro_stack_bytes);
    Heap.setCoroStack(a, s);
    const words: [*]usize = @ptrCast(@alignCast(s.ptr));
    const n = s.len / @sizeOf(usize);
    const base = @intFromPtr(s.ptr);
    const top = base + s.len;
    test_root = base;
    // `low` is a word of a frame that returned, and `high` a live word.
    const low = n / 4;
    const high = n - 8;
    const from = base + (n / 2) * @sizeOf(usize);
    // The first word, the word that names the block, and if it stays.
    const Case = struct { usize, usize, bool };
    for ([_]Case{
        // A suspended coroutine: live from the middle to the top.
        .{ from, low, false },
        .{ from, high, true },
        .{ from, n / 2, true },
        // A stack of the pool, and a running coroutine: no word is read.
        .{ top, low, false },
        .{ top, high, false },
        // A precise build keeps a 0: the whole block is read.
        .{ 0, low, true },
        // An address that is not of the block reads the whole block.
        .{ base, low, true },
        .{ top + 8, low, true },
    }) |c| {
        const block = try a.alloc(u8, 64);
        const at = @intFromPtr(block.ptr);
        @memset(s, 0);
        words[c[1]] = at;
        words[0] = c[0];
        heap.collect(&h);
        errdefer std.debug.print("first word {x} of {x}..{x}, word {d}\n", .{ c[0], base, top, c[1] });
        try std.testing.expectEqual(c[2], !heap.isFree(&h, at));
        try std.testing.expect(!heap.isFree(&h, base));
    }
}

test "allocFill clears the old addresses past the bytes that its caller writes" {
    var h = Heap.init(std.testing.allocator);
    defer h.deinit();
    const a = h.allocator();
    var ctx: u8 = 0;
    h.roots_ctx = &ctx;
    h.roots_fn = testRoots;
    test_root = 0;
    defer test_root = 0;
    // A dead block full of the address of a second block.
    const y = try a.alloc(usize, 4);
    const x: [*]usize = @ptrCast(@alignCast(a.rawAlloc(64, .of(usize), 0).?));
    @memset(x[0..8], @intFromPtr(y.ptr));
    heap.collect(&h);
    // The same slots again: the old words of `x` name `y2`.
    const y2 = try a.alloc(usize, 4);
    const z: [*]usize = @ptrCast(@alignCast(Heap.allocFill(a, 64, .of(usize), 16).?));
    if (!heap.fill_dead) try std.testing.expectEqual(x, z);
    z[0] = 0;
    z[1] = 0;
    for (z[2..8]) |w| try std.testing.expectEqual(@as(usize, 0), w);
    test_root = @intFromPtr(z);
    heap.collect(&h);
    // Only `z` lives: no old word kept `y2`.
    try std.testing.expect(!heap.isFree(&h, @intFromPtr(z)));
    try std.testing.expect(heap.isFree(&h, @intFromPtr(y2.ptr)));
}

/// A heap with a large array of pointers to small blocks, each of which
/// points to a second block, and as many blocks of garbage. Gives the
/// array.
fn buildGraph(a: Allocator, n: usize) ![]usize {
    const arr = try a.alloc(usize, n);
    for (arr, 0..) |*slot, i| {
        const b = try a.alloc(usize, 4);
        const c = try a.alloc(usize, 2);
        c[0] = i;
        c[1] = 0;
        b[0] = @intFromPtr(c.ptr);
        b[1] = i;
        b[2] = 0;
        b[3] = 0;
        slot.* = @intFromPtr(b.ptr);
        const junk = try a.alloc(usize, 4);
        @memset(junk, 0);
    }
    return arr;
}

test "a parallel mark keeps what a mark on one thread keeps" {
    const n = 64 * 1024;
    var results: [2]usize = undefined;
    for ([_]u32{ 0, 3 }, 0..) |threads, k| {
        var h = Heap.init(std.testing.allocator);
        defer h.deinit();
        h.mark_threads = threads;
        h.par_min_live = 0;
        const a = h.allocator();
        const arr = try buildGraph(a, n);
        test_root = @intFromPtr(arr.ptr);
        var ctx: u8 = 0;
        h.roots_ctx = &ctx;
        h.roots_fn = testRoots;
        // The first collection starts the threads, and the second uses them.
        heap.collect(&h);
        heap.collect(&h);
        try std.testing.expect(h.mark_ok);
        try std.testing.expectEqual(threads > 0, h.par_marks > 0);
        // Each block of the graph is live, with its data, and the garbage
        // is gone: the array, 2 blocks for each slot.
        for (arr, 0..) |p, i| {
            const b: [*]const usize = @ptrFromInt(p);
            try std.testing.expect(!heap.isFree(&h, p));
            try std.testing.expectEqual(i, b[1]);
            const c: [*]const usize = @ptrFromInt(b[0]);
            try std.testing.expect(!heap.isFree(&h, b[0]));
            try std.testing.expectEqual(i, c[0]);
        }
        results[k] = h.live_bytes;
        test_root = 0;
    }
    try std.testing.expectEqual(results[0], results[1]);
}

test "the memory count of a heap with a page pool does not depend on the arenas" {
    if (!pagepool.supported) return error.SkipZigTest;
    // Two heaps make the same blocks. The pool of the second one has a
    // full arena first, as when the system gives addresses in another
    // order, so it needs one more arena. The bytes that each heap gets
    // from its backing allocator and charges are the same.
    var counts: [2]usize = undefined;
    var charged: [2]usize = undefined;
    var arenas: [2]usize = undefined;
    for (0..2) |k| {
        var backing = std.testing.FailingAllocator.init(std.testing.allocator, .{});
        var h = Heap.init(backing.allocator());
        defer h.deinit();
        var charge: TestCharge = .{};
        h.usePool(.{ .ctx = &charge, .func = TestCharge.func }, std.testing.allocator);
        var held: [4][*]u8 = undefined;
        if (k == 1) for (&held) |*r| {
            r.* = h.pool.?.alloc(pagepool.max_run * pagepool.page).?;
        };
        const a = h.allocator();
        for (0..6 * 1024) |_| _ = try a.alloc(u8, 1000);
        counts[k] = backing.allocated_bytes - backing.freed_bytes;
        charged[k] = charge.used;
        arenas[k] = h.pool.?.arenas.items.len;
        if (k == 1) for (held) |r| h.pool.?.free(r, pagepool.max_run * pagepool.page);
    }
    try std.testing.expectEqual(arenas[0] + 1, arenas[1]);
    try std.testing.expectEqual(counts[0], counts[1]);
    try std.testing.expectEqual(charged[0], charged[1]);
}

test "after giveBack a sweep keeps no free page (#2567)" {
    if (!pagepool.supported) return error.SkipZigTest;
    var h = Heap.init(std.testing.allocator);
    defer h.deinit();
    var charge: TestCharge = .{};
    h.usePool(.{ .ctx = &charge, .func = TestCharge.func }, std.testing.allocator);
    const a = h.allocator();
    for (0..8 * 1024) |_| {
        const p = try a.alloc(u8, 1000);
        @memset(p, 0x5a);
    }
    // A child of a quarter of the heap asks for a collection; a small one
    // does not.
    try std.testing.expect(!h.giveBack(h.bytes / 8));
    try std.testing.expect(h.giveBack(h.bytes / 8));
    var ctx: u8 = 0;
    h.roots_ctx = &ctx;
    h.roots_fn = noRoots;
    heap.collect(&h);
    try std.testing.expectEqual(@as(usize, 0), h.pool.?.free_committed);
    try std.testing.expect(!h.give_back);
    try std.testing.expectEqual(@as(usize, 0), h.dropped);
    // The next sweep keeps its pages again.
    try std.testing.expectEqual(h.keep_min, h.keepFree());
}
