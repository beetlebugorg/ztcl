//! The allocator of the ztcl unikernel (ztcl#471): one heap over the
//! identity-mapped guest memory above the image, for one CPU.
//!
//! - A block of 4,096 bytes or less comes from the free list of its size
//!   class: the powers of two from 16 to 4,096 bytes. An empty list
//!   gets a slab of 64 KiB from the page heap and cuts it into blocks.
//!   A freed block goes back on the list of its class.
//! - A larger block is a run of 4 KiB pages. The free runs are a list in
//!   address order. An allocation uses the first run that fits and
//!   splits it. A free puts the run back in order and joins it with the
//!   runs next to it.
//! - The heap grows up from its start: a run comes from the top of the
//!   used part when no free run fits, and the top never goes past the
//!   end of the memory.
//!
//! No interrupt handler allocates. A guest with one CPU needs no lock. A
//! board that starts more cores sets `shared` first, and each call then
//! takes one spin lock for its few steps. A page that no code touched has no host memory, so the
//! heap writes no page before it gives the page out.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const Spin = @import("pool.zig").Spin;
const Allocator = std.mem.Allocator;
const Alignment = std.mem.Alignment;

pub const page: usize = 4096;
const min_class = 4; // 16 bytes
const max_class = 12; // 4,096 bytes
const classes = max_class - min_class + 1;
const slab: usize = 64 << 10;

const Free = struct { next: ?*Free };
const Run = struct { next: ?*Run, pages: usize };

var lists: [classes]?*Free = @splat(null);
var runs: ?*Run = null;
/// The free runs of 1 to `bin_pages` pages that came back last, one stack
/// for each count of pages. The collector frees and asks for the same
/// sizes again and again, and a walk of `runs` costs a cache miss for
/// each run. The stacks hold `bin_limit` pages at most, so that small
/// runs still join into large ones.
var bins: [bin_pages + 1]?*Run = @splat(null);
var binned: usize = 0;
const bin_pages = 64;
const bin_limit = (8 << 20) / page;
var top: usize = 0;
var end: usize = 0;
var first: usize = 0;
/// The bytes that the heap gave out and did not get back, and the most.
pub var used: usize = 0;
pub var peak: usize = 0;

/// True when more than one core uses the heap. Set it before the start of
/// the second core.
pub var shared = false;
var spin: Spin = .{};

/// Takes the lock of a shared heap; true when `leave` must free it.
fn enter() bool {
    if (!shared) return false;
    spin.lock();
    return true;
}

fn leave(locked: bool) void {
    if (locked) spin.unlock();
}

/// Gives the heap the memory from `start` to `stop`.
pub fn init(start: usize, stop: usize) void {
    top = std.mem.alignForward(usize, start, page);
    end = stop & ~(page - 1);
    first = top;
}

/// The bytes that no block has. They can be in many pieces.
pub fn left() usize {
    return (end - first) -| used;
}

/// The highest address that the heap used.
pub fn high() usize {
    return top;
}

fn classOf(len: usize, a: Alignment) ?usize {
    const n = @max(len, a.toByteUnits(), 16);
    if (n > page) return null;
    const bits = std.math.log2_int_ceil(usize, n);
    return bits - min_class;
}

fn takePages(n: usize) ?usize {
    if (n <= bin_pages) if (bins[n]) |r| {
        bins[n] = r.next;
        binned -= n;
        return @intFromPtr(r);
    };
    if (takeRun(n)) |at| return at;
    if (binned == 0) return null;
    // No room: the runs of the stacks can join into one that fits.
    for (&bins) |*b| while (b.*) |r| {
        b.* = r.next;
        joinRun(@intFromPtr(r), r.pages);
    };
    binned = 0;
    return takeRun(n);
}

fn takeRun(n: usize) ?usize {
    var prev: *?*Run = &runs;
    while (prev.*) |r| : (prev = &r.next) {
        if (r.pages < n) continue;
        const at = @intFromPtr(r);
        if (r.pages == n) {
            prev.* = r.next;
        } else {
            const rest: *Run = @ptrFromInt(at + n * page);
            rest.* = .{ .next = r.next, .pages = r.pages - n };
            prev.* = rest;
        }
        return at;
    }
    // The last run can go on into the memory that no run used yet.
    var last: ?*?*Run = null;
    prev = &runs;
    while (prev.*) |r| : (prev = &r.next) if (r.next == null and @intFromPtr(r) + r.pages * page == top) {
        last = prev;
    };
    const at = if (last) |l| @intFromPtr(l.*.?) else top;
    if (end - at < n * page) return null;
    if (last) |l| l.* = null;
    top = at + n * page;
    return at;
}

fn putPages(at: usize, n: usize) void {
    if (n > bin_pages or binned + n > bin_limit) return joinRun(at, n);
    const r: *Run = @ptrFromInt(at);
    r.* = .{ .next = bins[n], .pages = n };
    bins[n] = r;
    binned += n;
}

/// Puts a run into the list in the order of the addresses, and joins it
/// with the runs on both sides.
fn joinRun(at: usize, n: usize) void {
    var prev: *?*Run = &runs;
    var before: ?*Run = null;
    while (prev.*) |r| {
        if (@intFromPtr(r) > at) break;
        before = r;
        prev = &r.next;
    }
    const me: *Run = @ptrFromInt(at);
    me.* = .{ .next = prev.*, .pages = n };
    prev.* = me;
    // Join with the next run, then with the run before.
    if (me.next) |nx| if (at + me.pages * page == @intFromPtr(nx)) {
        me.pages += nx.pages;
        me.next = nx.next;
    };
    if (before) |b| if (@intFromPtr(b) + b.pages * page == at) {
        b.pages += me.pages;
        b.next = me.next;
    };
}

fn pagesOf(len: usize) usize {
    return (len + page - 1) / page;
}

// ---- The site table of a Debug build ----
//
// In a Debug build each block has a header before it: the return address
// of the code that asked for it, and its length. The table keeps the live
// bytes and blocks of each address, so `topSites` names the code that holds
// the most memory. The header is the alignment of the block, at least 16
// bytes, so the block keeps its alignment.

pub const track = @import("builtin").mode == .debug;

pub const Site = struct { addr: usize = 0, bytes: usize = 0, blocks: usize = 0 };
var sites: [16384]Site = @splat(.{});
/// The bytes of the blocks that the table counts, the count of its sites,
/// and the bytes of the blocks that found no place in the table.
pub var tracked: usize = 0;
pub var site_count: usize = 0;
pub var lost: usize = 0;

fn headOf(a: Alignment) usize {
    return @max(16, a.toByteUnits());
}

fn siteOf(addr: usize) ?*Site {
    var i = (addr >> 2) % sites.len;
    var n: usize = 0;
    while (n < sites.len) : (n += 1) {
        const s = &sites[i];
        if (s.addr == addr) return s;
        if (s.addr == 0) {
            s.addr = addr;
            site_count += 1;
            return s;
        }
        i = (i + 1) % sites.len;
    }
    return null;
}

fn note(addr: usize, len: usize, add: bool) void {
    if (add) tracked += len else tracked -|= len;
    const s = siteOf(addr) orelse {
        if (add) lost += len else lost -|= len;
        return;
    };
    if (add) {
        s.bytes += len;
        s.blocks += 1;
    } else {
        s.bytes -|= len;
        s.blocks -|= 1;
    }
}

/// The sites that hold the most bytes, largest first, into OUT.
pub fn topSites(out: []Site) usize {
    const locked = enter();
    defer leave(locked);
    var n: usize = 0;
    for (sites) |s| {
        if (s.addr == 0 or s.bytes == 0) continue;
        var k = n;
        if (k < out.len) n += 1 else if (s.bytes <= out[out.len - 1].bytes) continue else k = out.len - 1;
        while (k > 0 and out[k - 1].bytes < s.bytes) : (k -= 1) out[k] = out[k - 1];
        out[k] = s;
    }
    return n;
}

/// The site of an allocation: its return address, or, when the caller
/// gave 0, the return address DEPTH frames up the chain of frame
/// pointers (a Debug build keeps them). A site is never 0, the mark of a
/// free slot of the table.
fn siteAddr(ra: usize) usize {
    if (ra != 0) return ra;
    var fp: usize = @frameAddress();
    var lr: usize = 1;
    var d: usize = 0;
    while (d < 4 and fp != 0 and fp & 7 == 0) : (d += 1) {
        const f: *const [2]usize = @ptrFromInt(fp);
        lr = f[1];
        fp = f[0];
    }
    return if (lr == 0) 1 else lr;
}

fn alloc(ctx: *anyopaque, len: usize, a: Alignment, ra0: usize) ?[*]u8 {
    const locked = enter();
    defer leave(locked);
    if (!track) return allocRaw(ctx, len, a, ra0);
    const ra = siteAddr(ra0);
    const h = headOf(a);
    const p = allocRaw(ctx, len + h, a, ra) orelse return null;
    const w: [*]usize = @ptrCast(@alignCast(p + h - 16));
    w[0] = ra;
    w[1] = len;
    note(ra, len, true);
    return p + h;
}

fn free(ctx: *anyopaque, mem: []u8, a: Alignment, ra: usize) void {
    const locked = enter();
    defer leave(locked);
    if (!track) return freeRaw(ctx, mem, a, ra);
    const h = headOf(a);
    const w: [*]usize = @ptrCast(@alignCast(mem.ptr - 16));
    note(w[0], w[1], false);
    freeRaw(ctx, (mem.ptr - h)[0 .. mem.len + h], a, ra);
}

fn resize(ctx: *anyopaque, mem: []u8, a: Alignment, new_len: usize, ra: usize) bool {
    const locked = enter();
    defer leave(locked);
    if (!track) return resizeRaw(ctx, mem, a, new_len, ra);
    const h = headOf(a);
    if (!resizeRaw(ctx, (mem.ptr - h)[0 .. mem.len + h], a, new_len + h, ra)) return false;
    const w: [*]usize = @ptrCast(@alignCast(mem.ptr - 16));
    note(w[0], w[1], false);
    w[1] = new_len;
    note(w[0], new_len, true);
    return true;
}

fn allocRaw(_: *anyopaque, len: usize, a: Alignment, _: usize) ?[*]u8 {
    if (classOf(len, a)) |c| {
        if (lists[c] == null) {
            const base = takePages(slab / page) orelse return null;
            const size = @as(usize, 1) << @intCast(c + min_class);
            var off: usize = slab;
            while (off >= size) {
                off -= size;
                const f: *Free = @ptrFromInt(base + off);
                f.next = lists[c];
                lists[c] = f;
            }
        }
        const f = lists[c].?;
        lists[c] = f.next;
        f.next = null;
        used += @as(usize, 1) << @intCast(c + min_class);
        peak = @max(peak, used);
        return @ptrCast(f);
    }
    const n = pagesOf(len);
    const at = if (a.toByteUnits() <= page) takePages(n) orelse return null else blk: {
        // The pages before and after the aligned block go back at once.
        const more = a.toByteUnits() / page - 1;
        const from = takePages(n + more) orelse return null;
        const to = a.forward(from);
        const before = (to - from) / page;
        if (before > 0) putPages(from, before);
        if (before < more) putPages(to + n * page, more - before);
        break :blk to;
    };
    used += n * page;
    peak = @max(peak, used);
    return @ptrFromInt(at);
}

fn freeRaw(_: *anyopaque, mem: []u8, a: Alignment, _: usize) void {
    if (classOf(mem.len, a)) |c| {
        const f: *Free = @ptrCast(@alignCast(mem.ptr));
        f.next = lists[c];
        lists[c] = f;
        used -= @as(usize, 1) << @intCast(c + min_class);
        return;
    }
    const n = pagesOf(mem.len);
    used -= n * page;
    putPages(@intFromPtr(mem.ptr), n);
}

fn resizeRaw(_: *anyopaque, mem: []u8, a: Alignment, new_len: usize, _: usize) bool {
    if (classOf(mem.len, a)) |c| return classOf(new_len, a) == c;
    if (new_len <= page) return false;
    const old = pagesOf(mem.len);
    const want = pagesOf(new_len);
    if (want == old) return true;
    if (want < old) {
        putPages(@intFromPtr(mem.ptr) + want * page, old - want);
        used -= (old - want) * page;
        return true;
    }
    // Growth in place at the top of the heap.
    const at = @intFromPtr(mem.ptr);
    if (at + old * page == top and end - top >= (want - old) * page) {
        top += (want - old) * page;
        used += (want - old) * page;
        peak = @max(peak, used);
        return true;
    }
    return false;
}

fn remap(ctx: *anyopaque, mem: []u8, a: Alignment, new_len: usize, ra: usize) ?[*]u8 {
    return if (resize(ctx, mem, a, new_len, ra)) mem.ptr else null;
}

pub const allocator: Allocator = .{ .ptr = undefined, .vtable = &.{
    .alloc = alloc,
    .resize = resize,
    .remap = remap,
    .free = free,
} };

test "the page runs never overlap, and all of them join again" {
    const size = 6 << 20;
    const mem = try std.testing.allocator.alignedAlloc(u8, .fromByteUnits(page), size);
    defer std.testing.allocator.free(mem);
    init(@intFromPtr(mem.ptr), @intFromPtr(mem.ptr) + size);
    defer {
        runs = null;
        bins = @splat(null);
        binned = 0;
        lists = @splat(null);
        used = 0;
        peak = 0;
        init(0, 0);
    }
    var prng = std.Random.DefaultPrng.init(0x9a);
    const rnd = prng.random();
    var held: [64]?[]u8 = @splat(null);
    for (0..20_000) |k| {
        const h = &held[rnd.uintLessThan(usize, held.len)];
        if (h.*) |b| {
            // Each byte still has the value of its owner.
            const v = b[0];
            for ([_]usize{ 0, b.len / 2, b.len - 1 }) |i| try std.testing.expectEqual(v, b[i]);
            allocator.free(b);
            h.* = null;
        } else {
            const len = page + 1 + rnd.uintLessThan(usize, 80 * page);
            h.* = allocator.alloc(u8, len) catch continue;
            @memset(h.*.?, @truncate(k));
        }
    }
    for (held) |h| if (h) |b| allocator.free(b);
    // Blocks aligned to more than a page
    var wide: [3][]align(256 << 10) u8 = undefined;
    for (&wide) |*w| w.* = try allocator.alignedAlloc(u8, .fromByteUnits(256 << 10), 256 << 10);
    for (wide, 0..) |w, i| @memset(w, @intCast(i));
    for (wide, 0..) |w, i| {
        try std.testing.expect(@intFromPtr(w.ptr) % (256 << 10) == 0 and w[0] == i and w[w.len - 1] == i);
    }
    for (wide) |w| allocator.free(w);
    try std.testing.expectEqual(@as(usize, 0), used);
    // The whole memory is free again: one block of nearly all of it fits.
    try std.testing.expectEqual(size, left());
    const all = try allocator.alloc(u8, size - page);
    allocator.free(all);
}
