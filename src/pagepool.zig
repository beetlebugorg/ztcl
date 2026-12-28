//! The pages of the spans of the heap, from the system, so a page that
//! the heap frees can go back to the system (ztcl#526, step 2). The
//! allocator of an embedder keeps the memory that it frees for its next
//! requests, so a process that freed a peak of 200 MB held all of it.
//!
//! The pool gets arenas of 4 MiB of addresses from the system and gives
//! runs of 4 KiB pages. Each arena has two bitmaps of its pages: `used`,
//! the pages of a span, and `committed`, the pages that can hold memory
//! of the process (on Windows, committed; on Linux and macOS, touched
//! since the last advice). A request gets the first run of free pages
//! of the lowest arena that has one, so the live pages stay at low
//! addresses and the high arenas empty first. A run above 1 MiB is a
//! mapping of its own, and its free gives it back to the system at once.
//!
//! `trim` gives back the free pages above a number of bytes that the
//! heap keeps for its next spans: first each arena with no page in use,
//! then the free pages of the other arenas, from the top. Windows
//! decommits them (`VirtualFree` with `MEM_DECOMMIT`) and commits them
//! again at their next use. Linux drops them with `MADV_DONTNEED`, and
//! macOS with `MADV_FREE_REUSABLE`, and the next write gets zero pages.
//! The pages of the system can be larger than 4 KiB (16 KiB on Apple
//! silicon), so the advice covers only system pages that are free in
//! full.
//!
//! On Linux the first arenas, up to `small_heap` bytes, get
//! `MADV_NOHUGEPAGE` (ztcl#1401). An arena is 4 MiB and starts on a
//! 2 MiB boundary, so with transparent huge pages set to `always` the
//! first write to it gets a page of 2 MiB: a `puts hi` used 2 MiB more
//! memory than it needs. A larger heap gets the arenas past the first
//! ones with the default of the system, and so can use huge pages.
//!
//! No run lies next to a multiple of 4 GiB (`nearBorder`, ztcl#2695). A
//! stack slot can hold the upper half of an old address and a small
//! number in its lower half: a struct with a 32-bit field wrote only a
//! part of the slot. The collector reads each word of the stack as an
//! address, and such a word is an address a little above a multiple of
//! 4 GiB. A dead list there stayed in the count of the memory limit.
//!
//! The pool counts no bytes: the heap charges the bytes of each span to
//! the counter of the interpreter, so the memory limit sees the same
//! bytes as with the allocator of the embedder. The records of the
//! arenas come from an allocator that the counter does not see (272
//! bytes for each 4 MiB): the count of arenas depends on the addresses
//! of the system. WebAssembly has no
//! mapping of pages, so there the heap keeps that allocator.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;

pub const supported = switch (builtin.os.tag) {
    .windows, .linux, .macos => !builtin.cpu.arch.isWasm(),
    else => false,
};

pub const page: usize = 4096;
const arena_pages = 1024;
pub const arena_bytes: usize = arena_pages * page;
const words = arena_pages / 64;
/// The bytes of arenas with no huge pages (Linux).
pub const small_heap: usize = 16 << 20;
/// The longest run of an arena. A longer run is a mapping of its own.
pub const max_run: usize = 256;

/// The bytes above a multiple of 4 GiB that no run gets. A lower half
/// that is a count, a line, or a small code is less than this.
const above_border: u64 = 16 << 20;
/// The bytes below it, for a lower half that is a small negative number.
const below_border: u64 = 64 << 10;

/// True when a part of the `len` bytes at `base` is next to a multiple of
/// 4 GiB, where the half of an old address and a small number point.
fn nearBorder(base: u64, len: u64) bool {
    const low = (base +% below_border) & 0xffff_ffff;
    return low < above_border + below_border or low + len > 1 << 32;
}

const Arena = struct {
    base: usize,
    used: [words]u64 = @splat(0),
    committed: [words]u64 = @splat(0),
    nused: u32 = 0,
    /// The least run length that `findRun` did not find since the last
    /// free in the arena. A run of this length or longer is not there.
    miss: u32 = std.math.maxInt(u32),

    fn bit(bits: *const [words]u64, i: usize) bool {
        return bits[i >> 6] >> @intCast(i & 63) & 1 != 0;
    }
    fn set(bits: *[words]u64, i: usize, on: bool) void {
        const m = @as(u64, 1) << @intCast(i & 63);
        if (on) bits[i >> 6] |= m else bits[i >> 6] &= ~m;
    }

    /// The first page of a run of `n` free pages, or null.
    fn findRun(a: *const Arena, n: usize) ?usize {
        var i: usize = 0;
        while (i + n <= arena_pages) {
            const w = a.used[i >> 6];
            // A word with no free page: the next word.
            if (i & 63 == 0 and w == std.math.maxInt(u64)) {
                i += 64;
                continue;
            }
            if (bit(&a.used, i)) {
                i += 1;
                continue;
            }
            var k: usize = 1;
            while (k < n and !bit(&a.used, i + k)) k += 1;
            if (k == n) return i;
            i += k + 1;
        }
        return null;
    }
};

pub const Pool = struct {
    gpa: Allocator,
    /// The arenas, by address.
    arenas: std.ArrayList(*Arena) = .empty,
    /// The bytes of committed pages that no span uses.
    free_committed: usize = 0,
    /// The bytes of the mappings of their own (runs above `max_run`).
    big_bytes: usize = 0,
    /// The bytes that `trim` gave back to the system, for the counts.
    returned: u64 = 0,
    /// Each mapping of its own, with the addresses after its run that
    /// `grow` can use (ztcl#1641).
    bigs: std.ArrayList(Big) = .empty,
    /// The ranges next to a multiple of 4 GiB that `reserve` keeps from
    /// use. They have no memory, only addresses.
    border: std.ArrayList(Big) = .empty,

    const Big = struct { base: usize, reserved: usize };

    pub fn init(gpa: Allocator) Pool {
        return .{ .gpa = gpa };
    }

    /// `len` bytes of addresses that are not next to a multiple of 4 GiB.
    /// The system gives a range again after its free, so the pool keeps
    /// each range that does not fit. A range above 64 MiB stays only until
    /// the next one is there. A range of 1 GiB or more, and the last try,
    /// stay where the system puts them.
    fn reserve(p: *Pool, len: usize) ?usize {
        if (@sizeOf(usize) < 8 or len >= 1 << 30) return os.reserve(len);
        var long: ?usize = null;
        defer if (long) |b| os.release(b, len);
        // More tries than the arenas of the way over a border.
        for (0..8) |_| {
            const base = os.reserve(len) orelse return null;
            if (!nearBorder(base, len) or long != null) return base;
            if (len > 64 << 20) {
                long = base;
                continue;
            }
            p.border.append(p.gpa, .{ .base = base, .reserved = len }) catch return base;
        }
        return os.reserve(len);
    }

    /// Gives each arena back to the system. Each span must be free, or
    /// its memory goes with the arena.
    pub fn deinit(p: *Pool) void {
        for (p.arenas.items) |a| {
            os.release(a.base, arena_bytes);
            p.gpa.destroy(a);
        }
        p.arenas.deinit(p.gpa);
        p.arenas = .empty;
        p.bigs.deinit(p.gpa);
        p.bigs = .empty;
        for (p.border.items) |b| os.release(b.base, b.reserved);
        p.border.deinit(p.gpa);
        p.border = .empty;
        p.free_committed = 0;
    }

    /// True when `alloc` of `len` bytes gives a new mapping of its own,
    /// whose bytes are all zero. A run of an arena can hold the bytes of
    /// its last use.
    pub fn fresh(len: usize) bool {
        return len / page > max_run;
    }

    /// `len` bytes, a multiple of `page`, at an address that is a multiple
    /// of `page`, or null.
    pub fn alloc(p: *Pool, len: usize) ?[*]u8 {
        std.debug.assert(len % page == 0 and len > 0);
        const n = len / page;
        if (n > max_run) return p.allocBig(len);
        for (p.arenas.items) |a| {
            // An arena with free pages in short runs, after a sweep, failed
            // the scan of each new span: a tenth of the time of AWFY Havlak
            // (ztcl#2469). `miss` skips it until a free.
            if (arena_pages - a.nused < n or n >= a.miss) continue;
            const at = a.findRun(n) orelse {
                a.miss = @intCast(n);
                continue;
            };
            if (p.take(a, at, n)) return @ptrFromInt(a.base + at * page);
            return null;
        }
        const a = p.newArena() orelse return null;
        if (p.take(a, 0, n)) return @ptrFromInt(a.base);
        return null;
    }

    /// A mapping of its own. On a 64-bit host it reserves 4 times `len`
    /// of addresses, so `grow` can make a long string longer with no copy:
    /// a reserved page holds no memory until its first write (Linux and
    /// macOS) or its commit (Windows).
    fn allocBig(p: *Pool, len: usize) ?[*]u8 {
        const reserved = if (@sizeOf(usize) == 8) len * 4 else len;
        p.bigs.ensureUnusedCapacity(p.gpa, 1) catch return null;
        const mem = p.reserve(reserved) orelse return null;
        if (!os.commit(mem, len)) {
            os.release(mem, reserved);
            return null;
        }
        p.bigs.appendAssumeCapacity(.{ .base = mem, .reserved = reserved });
        p.big_bytes += len;
        return @ptrFromInt(mem);
    }

    fn bigOf(p: *Pool, addr: usize) ?usize {
        for (p.bigs.items, 0..) |b, i| if (b.base == addr) return i;
        return null;
    }

    /// Makes the mapping of its own at `ptr` of `len` bytes `new_len`
    /// bytes long at the same address, within the addresses that it
    /// reserved. False when it has no room or is no such mapping.
    pub fn grow(p: *Pool, ptr: [*]u8, len: usize, new_len: usize) bool {
        std.debug.assert(len % page == 0 and new_len % page == 0 and new_len > len);
        const addr = @intFromPtr(ptr);
        if (len / page <= max_run) return false;
        const i = p.bigOf(addr) orelse return false;
        if (new_len > p.bigs.items[i].reserved) return false;
        if (!os.commit(addr + len, new_len - len)) return false;
        p.big_bytes += new_len - len;
        return true;
    }

    /// Marks the run used, and commits each page of it that is not.
    fn take(p: *Pool, a: *Arena, at: usize, n: usize) bool {
        var need = false;
        var had: usize = 0;
        for (at..at + n) |i| {
            if (Arena.bit(&a.committed, i)) had += 1 else need = true;
        }
        if (need and !os.commit(a.base + at * page, n * page)) return false;
        for (at..at + n) |i| {
            Arena.set(&a.used, i, true);
            Arena.set(&a.committed, i, true);
        }
        a.nused += @intCast(n);
        p.free_committed -= had * page;
        return true;
    }

    fn newArena(p: *Pool) ?*Arena {
        const base = p.reserve(arena_bytes) orelse return null;
        if (p.arenas.items.len * arena_bytes < small_heap) os.noHugePages(base, arena_bytes);
        const a = p.gpa.create(Arena) catch {
            os.release(base, arena_bytes);
            return null;
        };
        a.* = .{ .base = base };
        // Keep the list by address.
        var i: usize = 0;
        while (i < p.arenas.items.len and p.arenas.items[i].base < base) i += 1;
        p.arenas.insert(p.gpa, i, a) catch {
            os.release(base, arena_bytes);
            p.gpa.destroy(a);
            return null;
        };
        return a;
    }

    fn arenaOf(p: *const Pool, addr: usize) ?*Arena {
        var lo: usize = 0;
        var hi: usize = p.arenas.items.len;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            const a = p.arenas.items[mid];
            if (addr < a.base) {
                hi = mid;
            } else if (addr >= a.base + arena_bytes) {
                lo = mid + 1;
            } else return a;
        }
        return null;
    }

    /// Frees a run of `alloc`. The pages stay committed until `trim`.
    pub fn free(p: *Pool, ptr: [*]u8, len: usize) void {
        const n = len / page;
        const addr = @intFromPtr(ptr);
        if (n > max_run) {
            const i = p.bigOf(addr) orelse unreachable;
            os.release(addr, p.bigs.items[i].reserved);
            _ = p.bigs.swapRemove(i);
            p.big_bytes -= len;
            p.returned += len;
            return;
        }
        const a = p.arenaOf(addr) orelse unreachable;
        const at = (addr - a.base) / page;
        for (at..at + n) |i| Arena.set(&a.used, i, false);
        a.nused -= @intCast(n);
        a.miss = std.math.maxInt(u32);
        p.free_committed += n * page;
    }

    /// Gives free committed pages back to the system until at most `keep`
    /// bytes of them stay: the arenas with no page in use first, then
    /// the free pages from the highest arena down. Gives the bytes that
    /// went back.
    pub fn trim(p: *Pool, keep: usize) usize {
        if (p.free_committed <= keep) return 0;
        var back: usize = 0;
        // Empty arenas, from the top. The lowest arena stays, so a small
        // heap does not map and free an arena at each collection.
        var i = p.arenas.items.len;
        while (i > 1 and p.free_committed > keep) {
            i -= 1;
            const a = p.arenas.items[i];
            if (a.nused != 0) continue;
            var committed: usize = 0;
            for (a.committed) |w| committed += @popCount(w);
            releaser.later(a.base, arena_bytes);
            p.free_committed -= committed * page;
            back += committed * page;
            _ = p.arenas.orderedRemove(i);
            p.gpa.destroy(a);
        }
        // The free pages of the other arenas, in whole system pages.
        const sys_page = @max(page, os.pageSize());
        const per = sys_page / page;
        i = p.arenas.items.len;
        while (i > 0 and p.free_committed > keep) {
            i -= 1;
            const a = p.arenas.items[i];
            // A run of system pages to give back, as [run_lo, run_hi) in
            // pages of the arena, with one call of the system for each run.
            var run_lo: usize = 0;
            var run_hi: usize = 0;
            var g: usize = arena_pages / per;
            while (g > 0 and p.free_committed > keep) {
                g -= 1;
                const first = g * per;
                var any = false;
                var ok = true;
                for (first..first + per) |k| {
                    if (Arena.bit(&a.used, k)) ok = false;
                    if (Arena.bit(&a.committed, k)) any = true;
                }
                if (!ok or !any) {
                    if (run_hi > run_lo) os.decommit(a.base + run_lo * page, (run_hi - run_lo) * page);
                    run_hi = run_lo;
                    continue;
                }
                var gone: usize = 0;
                for (first..first + per) |k| {
                    if (Arena.bit(&a.committed, k)) gone += 1;
                    Arena.set(&a.committed, k, false);
                }
                if (run_hi == run_lo) run_hi = first + per;
                run_lo = first;
                p.free_committed -= gone * page;
                back += gone * page;
            }
            if (run_hi > run_lo) os.decommit(a.base + run_lo * page, (run_hi - run_lo) * page);
        }
        p.returned += back;
        return back;
    }
};

/// The release of empty arenas on a thread of its own, so a collection
/// after a peak does not pause while the system unmaps the pages: 200 MB
/// of arenas took 16 ms on Windows. An arena leaves its pool before it
/// goes here, so no span can use its pages again. A full ring, or a build
/// with one thread, releases at once.
const releaser = struct {
    var lock: std.atomic.Mutex = .unlocked;
    var ring: [256][2]usize = undefined;
    var head: usize = 0;
    var len: usize = 0;
    var started = false;
    var seq: std.atomic.Value(u32) = .init(0);

    fn io() std.Io {
        return @import("procio.zig").io();
    }

    fn grab() void {
        while (!lock.tryLock()) std.Thread.yield() catch {};
    }

    fn later(base: usize, n: usize) void {
        // A target with no pool (`supported`) compiles no thread here: wasm32
        // with shared memory has threads, and no std.Thread or futex.
        if (comptime builtin.single_threaded or !supported) return os.release(base, n);
        grab();
        if (!started) {
            const t = std.Thread.spawn(.{ .stack_size = 1024 * 1024 }, run, .{}) catch {
                lock.unlock();
                return os.release(base, n);
            };
            t.detach();
            started = true;
        }
        if (len == ring.len) {
            lock.unlock();
            return os.release(base, n);
        }
        ring[(head + len) % ring.len] = .{ base, n };
        len += 1;
        lock.unlock();
        _ = seq.fetchAdd(1, .release);
        io().futexWake(u32, &seq.raw, 1);
    }

    fn run() void {
        while (true) {
            const s = seq.load(.acquire);
            grab();
            const got: ?[2]usize = if (len > 0) blk: {
                const r = ring[head];
                head = (head + 1) % ring.len;
                len -= 1;
                break :blk r;
            } else null;
            lock.unlock();
            if (got) |r| {
                os.release(r[0], r[1]);
                continue;
            }
            io().futexWaitTimeout(u32, &seq.raw, s, .{ .duration = .{ .raw = .fromNanoseconds(std.time.ns_per_s), .clock = .awake } }) catch {};
        }
    }
};

/// The calls of the system for pages. A target with no pool (`supported`)
/// compiles none of them: the heap there never makes a pool.
const os = struct {
    const windows = builtin.os.tag == .windows;
    const mem_commit: u32 = 0x1000;
    const mem_reserve: u32 = 0x2000;
    const mem_decommit: u32 = 0x4000;
    const mem_release: u32 = 0x8000;
    const page_readwrite: u32 = 0x04;
    const page_noaccess: u32 = 0x01;

    extern "kernel32" fn VirtualAlloc(addr: ?*anyopaque, size: usize, kind: u32, protect: u32) callconv(.winapi) ?*anyopaque;
    extern "kernel32" fn VirtualFree(addr: *anyopaque, size: usize, kind: u32) callconv(.winapi) i32;

    /// Addresses with no memory yet: on Windows reserved, elsewhere a
    /// mapping that the system fills on the first write.
    fn reserve(len: usize) ?usize {
        if (comptime !supported) unreachable;
        if (windows) {
            const p = VirtualAlloc(null, len, mem_reserve, page_noaccess) orelse return null;
            return @intFromPtr(p);
        }
        return posixMap(len);
    }

    fn posixMap(len: usize) ?usize {
        if (windows) unreachable;
        const m = std.posix.mmap(null, len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0) catch return null;
        return @intFromPtr(m.ptr);
    }

    /// Asks Linux for pages of 4 KiB only in a mapping. Elsewhere, and
    /// on a kernel with no transparent huge pages, it does nothing.
    fn noHugePages(addr: usize, len: usize) void {
        if (builtin.os.tag != .linux) return;
        std.posix.madvise(@ptrFromInt(addr), len, std.posix.MADV.NOHUGEPAGE) catch {};
    }

    fn commit(addr: usize, len: usize) bool {
        if (comptime !supported) unreachable;
        if (windows) return VirtualAlloc(@ptrFromInt(addr), len, mem_commit, page_readwrite) != null;
        return true;
    }

    fn decommit(addr: usize, len: usize) void {
        if (comptime !supported) unreachable;
        if (windows) {
            _ = VirtualFree(@ptrFromInt(addr), len, mem_decommit);
            return;
        }
        const advice: u32 = if (builtin.os.tag == .macos) std.c.MADV.FREE_REUSABLE else std.posix.MADV.DONTNEED;
        std.posix.madvise(@ptrFromInt(addr), len, advice) catch {};
    }

    fn release(addr: usize, len: usize) void {
        if (comptime !supported) unreachable;
        if (windows) {
            _ = VirtualFree(@ptrFromInt(addr), 0, mem_release);
            return;
        }
        const m: [*]align(std.heap.page_size_min) u8 = @ptrFromInt(addr);
        std.posix.munmap(m[0..len]);
    }

    fn pageSize() usize {
        return std.heap.pageSize();
    }
};

test "pagepool: runs, reuse, and trim" {
    if (!supported) return error.SkipZigTest;
    var p = Pool.init(std.testing.allocator);
    defer p.deinit();
    const a = p.alloc(4 * page).?;
    @memset(a[0 .. 4 * page], 0xab);
    const b = p.alloc(16 * page).?;
    @memset(b[0 .. 16 * page], 0xcd);
    try std.testing.expect(@intFromPtr(b) >= @intFromPtr(a) + 4 * page or @intFromPtr(b) + 16 * page <= @intFromPtr(a));
    try std.testing.expectEqual(@as(usize, 0), p.free_committed);
    p.free(a, 4 * page);
    try std.testing.expectEqual(4 * page, p.free_committed);
    // A run of the same size gets the free pages again.
    const c = p.alloc(4 * page).?;
    try std.testing.expectEqual(@intFromPtr(a), @intFromPtr(c));
    try std.testing.expectEqual(@as(usize, 0), p.free_committed);
    p.free(c, 4 * page);
    p.free(b, 16 * page);
    // Trim to 0: each free committed page goes back, and a page that
    // comes again can be written.
    _ = p.trim(0);
    try std.testing.expectEqual(@as(usize, 0), p.free_committed);
    const d = p.alloc(8 * page).?;
    @memset(d[0 .. 8 * page], 0x11);
    try std.testing.expectEqual(@as(u8, 0x11), d[8 * page - 1]);
    p.free(d, 8 * page);
}

test "pagepool: a large run is a mapping of its own, and arenas go back" {
    if (!supported) return error.SkipZigTest;
    var p = Pool.init(std.testing.allocator);
    defer p.deinit();
    const big = p.alloc(2 << 20).?;
    big[(2 << 20) - 1] = 7;
    try std.testing.expectEqual(@as(usize, 2 << 20), p.big_bytes);
    p.free(big, 2 << 20);
    try std.testing.expectEqual(@as(usize, 0), p.big_bytes);
    // Fill two arenas with runs of 256 pages, free them, and trim.
    var runs: [8][*]u8 = undefined;
    for (&runs) |*r| {
        r.* = p.alloc(max_run * page).?;
        r.*[0] = 1;
    }
    try std.testing.expectEqual(@as(usize, 2), p.arenas.items.len);
    for (runs) |r| p.free(r, max_run * page);
    const back = p.trim(0);
    try std.testing.expectEqual(8 * max_run * page, back);
    // The lowest arena stays for the next spans.
    try std.testing.expectEqual(@as(usize, 1), p.arenas.items.len);
}

test "an arena with no run of a length is skipped until a free" {
    if (!supported) return error.SkipZigTest;
    var p = Pool.init(std.testing.allocator);
    defer p.deinit();
    // Fill one arena with runs of one page, then free each second one:
    // 512 free pages, and no run of two.
    var one: [arena_pages][*]u8 = undefined;
    for (&one) |*r| r.* = p.alloc(page).?;
    try std.testing.expectEqual(@as(usize, 1), p.arenas.items.len);
    var i: usize = 0;
    while (i < arena_pages) : (i += 2) p.free(one[i], page);
    const a = p.arenas.items[0];
    const two = p.alloc(2 * page).?;
    try std.testing.expectEqual(@as(u32, 2), a.miss);
    try std.testing.expect(@intFromPtr(two) < a.base or @intFromPtr(two) >= a.base + arena_bytes);
    // A longer run is not looked for there, and a shorter one is.
    const four = p.alloc(4 * page).?;
    try std.testing.expectEqual(@as(u32, 2), a.miss);
    // A free can make a run of two, so the arena is scanned again.
    p.free(one[1], page);
    try std.testing.expectEqual(std.math.maxInt(u32), a.miss);
    p.free(four, 4 * page);
    p.free(two, 2 * page);
    i = 3;
    while (i < arena_pages) : (i += 2) p.free(one[i], page);
}

/// The `VmFlags` line of the mapping at `addr` in /proc/self/smaps.
fn vmFlags(buf: []u8, addr: usize) ![]const u8 {
    const l = std.os.linux;
    const fd = l.open("/proc/self/smaps", .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    if (l.errno(fd) != .SUCCESS) return error.NotFound;
    defer _ = l.close(@intCast(fd));
    var len: usize = 0;
    while (len < buf.len) {
        const r = l.read(@intCast(fd), buf[len..].ptr, buf.len - len);
        if (l.errno(r) != .SUCCESS or r == 0) break;
        len += r;
    }
    const text = buf[0..len];
    var key: [32]u8 = undefined;
    const start = try std.fmt.bufPrint(&key, "{x}-", .{addr});
    var it = std.mem.splitScalar(u8, text, '\n');
    var in = false;
    while (it.next()) |line| {
        if (line.len > 0 and std.ascii.isHex(line[0]) and std.mem.indexOfScalar(u8, line, '-') != null) in = std.mem.startsWith(u8, line, start);
        if (in and std.mem.startsWith(u8, line, "VmFlags:")) return line;
    }
    return error.NotFound;
}

test "pagepool: no run lies next to a multiple of 4 GiB (ztcl#2695)" {
    const border: u64 = 0x7f54_0000_0000;
    // The words that a stack held in a wrong count: the upper half of an
    // old address and a zero, a line, and a small number.
    for ([_]u64{ 0, 0x3c, 0x7f3d, 0x00ff_ffff }) |low| {
        try std.testing.expect(nearBorder((border + low) & ~@as(u64, page - 1), page));
    }
    // A lower half of -1, and a range across the border.
    try std.testing.expect(nearBorder(border + 0xffff_f000, page));
    try std.testing.expect(nearBorder(border - arena_bytes, arena_bytes + page));
    try std.testing.expect(nearBorder(border - (1 << 20), 2 << 20));
    // The ranges right after and right before it are good.
    try std.testing.expect(!nearBorder(border + above_border, arena_bytes));
    try std.testing.expect(!nearBorder(border - below_border - arena_bytes, arena_bytes));
    if (!supported or @sizeOf(usize) < 8) return error.SkipZigTest;
    var p = Pool.init(std.testing.allocator);
    defer p.deinit();
    // 6 GiB of addresses in arenas, so one border at least is on the way.
    // The pool writes to no page, so they hold no memory.
    for (0..6 << 30 >> 22) |_| {
        const a = p.newArena() orelse return error.SkipZigTest;
        try std.testing.expect(!nearBorder(a.base, arena_bytes));
    }
}

test "pagepool: a mapping of its own grows at its address" {
    if (comptime !supported) return error.SkipZigTest;
    var p = Pool.init(std.testing.allocator);
    defer p.deinit();
    const len: usize = 2 << 20;
    const big = p.alloc(len).?;
    big[len - 1] = 7;
    // A run of an arena does not grow.
    const small = p.alloc(page).?;
    try std.testing.expect(!p.grow(small, page, 2 * page));
    p.free(small, page);
    if (@sizeOf(usize) == 8) {
        try std.testing.expect(p.grow(big, len, 2 * len));
        try std.testing.expectEqual(2 * len, p.big_bytes);
        big[2 * len - 1] = 9;
        try std.testing.expectEqual(@as(u8, 7), big[len - 1]);
        try std.testing.expectEqual(@as(u8, 0), big[len]);
        try std.testing.expect(!p.grow(big, 2 * len, 5 * len));
        p.free(big, 2 * len);
    } else p.free(big, len);
    try std.testing.expectEqual(@as(usize, 0), p.big_bytes);
    try std.testing.expectEqual(@as(usize, 0), p.bigs.items.len);
}

test "pagepool: the arenas of a small heap get no huge pages on Linux" {
    if (comptime !supported or builtin.os.tag != .linux) return error.SkipZigTest;
    var p = Pool.init(std.testing.allocator);
    defer p.deinit();
    // Five arenas: four of the small heap and one past it.
    var runs: [20][*]u8 = undefined;
    for (&runs) |*r| {
        r.* = p.alloc(max_run * page).?;
        r.*[0] = 1;
    }
    defer for (runs) |r| p.free(r, max_run * page);
    try std.testing.expectEqual(@as(usize, 5), p.arenas.items.len);
    const buf = try std.testing.allocator.alloc(u8, 4 << 20);
    defer std.testing.allocator.free(buf);
    var no_huge: usize = 0;
    for (p.arenas.items) |a| {
        const flags = vmFlags(buf, a.base) catch return error.SkipZigTest;
        if (std.mem.indexOf(u8, flags, " nh") != null) no_huge += 1;
    }
    try std.testing.expectEqual(small_heap / arena_bytes, no_huge);
}
