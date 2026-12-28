//! The counting allocator of an interpreter: it charges each allocation to the memory limit.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const I = @import("interp.zig");
const Interp = I.Interp;
const std = @import("std");
const Owner = @import("../heap.zig").Owner;
const Allocator = std.mem.Allocator;
const value = @import("../value.zig");
const thread_mod = @import("../thread.zig");
const Heap = @import("../heap.zig").Heap;
const host_margin: usize = 128;

pub const Counting = struct {
    child: Allocator,
    used: usize = 0,
    /// The highest value that `used` had.
    mem_peak: usize = 0,
    /// The value that a limit check reads: `used`, or the largest number
    /// when a collection is due. One compare serves both checks.
    trip: usize = 0,
    /// True while the observe service waits for the interpreter to
    /// publish (`observehook.request`). `sync` then keeps `trip` at the
    /// largest number, so an allocation before the next limit check
    /// does not lose the request (#2578). Another thread sets it.
    poke: bool = false,
    /// The value of `used` at which a collection is due.
    gc_at: usize = @import("../heap.zig").min_threshold,
    /// The counters of the child interpreters. A child shares the heap
    /// of its root, so its `used` follows the count of the root. This
    /// keeps the check of the memory limit one load in each interpreter.
    followers: ?*Counting = null,
    next_follower: ?*Counting = null,
    /// A child with a heap of its own (ztcl#2569): the counter of the
    /// heap root of its parent. Each change of `used` goes to it, so the
    /// memory limit of the parent counts the child.
    up: ?*Counting = null,
    /// The bytes that `up` counts for this counter.
    sent: usize = 0,
    /// True after the counter refused a request above the hard cap. The
    /// next limit check then stops the script, and `catch` cannot catch
    /// the error. `evalTop` clears the flag.
    refused: bool = false,
    /// True after an allocation failed below the cap: the memory of the
    /// system or of the embedder ran out. An error OutOfMemory with this
    /// flag and `refused` off comes from code that gave it for a value
    /// with too many items, and `limitError` makes it an error that
    /// `catch` catches. `clearRefused` clears the flag.
    failed: bool = false,
    /// True while the top level stores an error in `errorInfo` and
    /// `errorCode`. A request can then go `report_grace` bytes above the
    /// hard cap, so the error of the memory limit reaches the caller.
    reporting: bool = false,
    /// True while a top-level eval runs that started with live data
    /// above the memory limit. Only the hard cap then applies, so the
    /// script can free the data. A collection that brings `used` below
    /// the limit clears the flag.
    over_start: bool = false,
    /// The spans that the heap freed, kept for the next span of the same
    /// length. See `Spare`.
    spare: Spare = .{},

    /// Free blocks of 4 KiB to 64 KiB with an alignment of 4 KiB, which
    /// are the pages of the spans of the heap. `free` pushes a block on
    /// the list of its length after the count goes down, and `alloc` pops
    /// one after the count goes up. So `used` is the same as with the
    /// child allocator, and the process does not map and clear the pages
    /// again after each collection. The first word of a free block is the
    /// address of the next block of its list.
    pub const Spare = struct {
        lists: [17]?*Node = @splat(null),
        /// The bytes of the blocks in the lists.
        bytes: usize = 0,
        /// The most bytes that the lists keep. An embedder can set 0.
        max: usize = @import("../heap.zig").min_threshold,

        const Node = struct { next: ?*Node };
        const page = 4096;

        fn index(len: usize, alignment: Alignment) ?usize {
            if (alignment.toByteUnits() != page or len % page != 0 or len > 16 * page) return null;
            return len / page;
        }
    };

    /// Gives each block of the spare lists to the child allocator.
    pub fn releaseSpare(c: *Counting) void {
        for (&c.spare.lists, 0..) |*head, i| {
            while (head.*) |n| {
                head.* = n.next;
                const mem: [*]u8 = @ptrCast(n);
                c.child.rawFree(mem[0 .. i * Spare.page], .fromByteUnits(Spare.page), 0);
            }
        }
        c.spare.bytes = 0;
    }

    /// The value of `trip` for the counts: the largest number when a
    /// collection is due or a request was refused, 0 after a start over
    /// the limit, and `used` otherwise.
    pub fn tripOf(c: *const Counting) usize {
        if (@atomicLoad(bool, &c.poke, .monotonic)) return std.math.maxInt(usize);
        return c.tripOfCounts();
    }

    /// `tripOf` with no request of the observe service: the value that
    /// the counts alone give.
    pub fn tripOfCounts(c: *const Counting) usize {
        return if (c.used >= c.gc_at or c.refused)
            std.math.maxInt(usize)
        else if (c.over_start)
            0
        else
            c.used;
    }

    pub fn sync(c: *Counting) void {
        c.mem_peak = @max(c.mem_peak, c.used);
        c.trip = c.tripOf();
        var f = c.followers;
        while (f) |x| : (f = x.next_follower) {
            x.used = c.used;
            x.trip = if (@atomicLoad(bool, &x.poke, .monotonic)) std.math.maxInt(usize) else c.trip;
            x.refused = c.refused;
            x.failed = c.failed;
            x.over_start = c.over_start;
        }
        if (c.up != null and c.used != c.sent) c.send();
    }

    /// Gives the change of `used` since the last call to `up`.
    fn send(c: *Counting) void {
        const u = c.up.?;
        u.used = u.used +| c.used -| c.sent;
        c.sent = c.used;
        u.sync();
    }

    /// Ends the link of `up`: the parent no longer counts this counter.
    pub fn detach(c: *Counting) void {
        if (c.up == null) return;
        const keep = c.used;
        c.used = 0;
        c.send();
        c.used = keep;
        c.up = null;
    }

    /// The bytes above the hard cap for the report of an error at the top
    /// level (`reporting`).
    pub const report_grace: usize = 64 << 10;

    /// True when `more` bytes fit below the hard cap: twice the memory
    /// limit of the root interpreter. Each growth step of a builder,
    /// such as the string form of a large list, gets its memory through
    /// this check. So the cap holds inside one command, before the next
    /// limit check. A request above the cap sets `refused` and fails.
    fn fits(c: *Counting, more: usize) bool {
        const root: *const Interp = @alignCast(@fieldParentPtr("counter", c));
        // The report of an error at the top level can go `report_grace`
        // bytes above the cap, so the error of the memory limit reaches
        // the caller.
        const grace: usize = if (c.reporting) report_grace else 0;
        if (root.own_heap) |h| if (h.own != null) {
            @branchHint(.unlikely);
            if (c.overCap(h, more -| grace)) return false;
        };
        if (c.up) |u| if (!u.fits(more)) {
            c.refused = true;
            if (root.own_heap) |h| h.capped = u.heapOf().?.capped;
            c.sync();
            return false;
        };
        if (c.used +| more <= (root.mem_limit +| root.mem_limit) +| grace) return true;
        // A cancel stores zero in `mem_limit` until the next check point.
        // The cap then comes from the limit before the cancel.
        if (root.cancel_flags.load(.acquire) != 0) {
            const lim = @atomicLoad(usize, &root.cancel_mem, .acquire);
            if (c.used +| more <= (lim +| lim) +| grace) return true;
        }
        // A stop of a thread stores zero in `mem_limit` for a moment. The
        // cap then comes from the limit of its worker.
        if (comptime thread_mod.supported) {
            const lim = thread_mod.limitOf(root);
            if (c.used +| more <= (lim +| lim) +| grace) return true;
        }
        c.refused = true;
        c.sync();
        return false;
    }

    /// The heap of a heap root. Null for the counter of another child.
    fn heapOf(c: *Counting) ?*@import("../heap.zig").Heap {
        const root: *const Interp = @alignCast(@fieldParentPtr("counter", c));
        return root.own_heap;
    }

    /// Notes a request that takes the child that runs, or a child above it,
    /// past its hard cap. Not inline: a root pays one test in `fits`.
    noinline fn overCap(c: *Counting, h: *@import("../heap.zig").Heap, more: usize) bool {
        h.capped = Owner.capped(h.own, more) orelse return false;
        c.refused = true;
        c.sync();
        return true;
    }

    /// The check of the hard cap for `more` bytes that a value takes
    /// with no allocation, such as a string that two interpreters of
    /// one heap share. It sets `refused` as `fits` does.
    pub fn admits(c: *Counting, more: usize) bool {
        return c.fits(more);
    }

    /// The check of a growth in place to `new_len` bytes. The check uses
    /// the full new length, as the copy to a new block does. The child
    /// allocator grows a block in place only when the next addresses are
    /// free, and the JIT regions and the system change those addresses.
    /// So a check of only the added bytes stops a script at a different
    /// point with the JIT on and off.
    fn fitsGrowth(c: *Counting, new_len: usize) bool {
        if (!c.fits(new_len)) return false;
        c.mem_peak = @max(c.mem_peak, c.used +| new_len);
        return true;
    }

    /// The charge of a span of the page pool of the heap (`Heap.Charge`):
    /// the same count and the same check as an allocation of the bytes.
    pub fn chargeSpan(ctx: *anyopaque, len: usize, add: bool) bool {
        const c: *Counting = @ptrCast(@alignCast(ctx));
        if (add) {
            if (!c.fits(len)) return false;
            c.used += len;
        } else c.used -= len;
        c.sync();
        return true;
    }

    /// Notes in this counter and in each one above it that the memory ran
    /// out: the error can reach an interpreter around this one.
    fn fail(c: *Counting) void {
        c.failed = true;
        c.sync();
        if (c.up) |u| u.fail();
    }

    /// Clears `refused` and `failed` after the error reached the top level.
    pub fn clearRefused(c: *Counting) void {
        if (!c.refused and !c.failed) return;
        c.refused = false;
        if (c.heapOf()) |h| h.capped = null;
        c.failed = false;
        c.sync();
    }

    /// The end of a call into a child: a request that the cap of the child
    /// or of one below it refused does not stop the caller, which runs as
    /// `from`. In a caller below that owner, the request stays refused, also
    /// in `to`, the counter of a caller with another heap.
    pub fn leaveCap(c: *Counting, to: *Counting, from: ?*const Owner) void {
        const o = c.heapOf().?.capped orelse return;
        if (from) |f| if (Owner.below(f, o)) {
            if (c == to) return;
            to.refused = true;
            to.heapOf().?.capped = o;
            to.sync();
            return c.clearRefused();
        };
        var at: ?*Counting = c;
        while (at) |x| : (at = x.up) if (x.heapOf().?.capped == o) x.clearRefused();
    }

    pub fn setOverStart(c: *Counting, on: bool) void {
        if (c.over_start == on) return;
        c.over_start = on;
        c.sync();
    }

    /// A child passed the limit of its heap owner (`Heap.over_fn`): a
    /// collection is due now, and the safe point after it checks the
    /// limit.
    pub fn ownerOver(ctx: *anyopaque) void {
        const c: *Counting = @ptrCast(@alignCast(ctx));
        c.rearm(0);
    }

    /// Sets the value of `used` at which the next collection is due.
    pub fn rearm(c: *Counting, at: usize) void {
        c.gc_at = at;
        c.sync();
    }

    pub fn follow(c: *Counting, x: *Counting) void {
        x.used = c.used;
        x.trip = c.trip;
        x.next_follower = c.followers;
        c.followers = x;
    }

    pub fn unfollow(c: *Counting, x: *Counting) void {
        var link = &c.followers;
        while (link.*) |f| : (link = &f.next_follower) {
            if (f == x) {
                link.* = f.next_follower;
                return;
            }
        }
    }

    const Alignment = std.mem.Alignment;

    pub fn allocator(c: *Counting) Allocator {
        return .{ .ptr = c, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn alloc(ctx: *anyopaque, len: usize, alignment: Alignment, ra: usize) ?[*]u8 {
        const c: *Counting = @ptrCast(@alignCast(ctx));
        if (!c.fits(len)) return null;
        if (Spare.index(len, alignment)) |i| {
            if (c.spare.lists[i]) |n| {
                c.spare.lists[i] = n.next;
                c.spare.bytes -= len;
                c.used += len;
                c.sync();
                return @ptrCast(n);
            }
        }
        const p = c.child.rawAlloc(len, alignment, ra) orelse {
            c.fail();
            return null;
        };
        c.used += len;
        c.sync();
        return p;
    }

    fn resize(ctx: *anyopaque, memory: []u8, alignment: Alignment, new_len: usize, ra: usize) bool {
        const c: *Counting = @ptrCast(@alignCast(ctx));
        // An arena grows its last block with `resize`, or takes a larger new
        // one. A growth in place works only when the next addresses are free,
        // so the count, and the step of the limit, changed with the addresses.
        // A list grows with `remap`, or copies: its count is the same in both.
        if (new_len > memory.len) return false;
        if (!c.child.rawResize(memory, alignment, new_len, ra)) return false;
        c.used = c.used - memory.len + new_len;
        c.sync();
        return true;
    }

    fn remap(ctx: *anyopaque, memory: []u8, alignment: Alignment, new_len: usize, ra: usize) ?[*]u8 {
        const c: *Counting = @ptrCast(@alignCast(ctx));
        if (new_len > memory.len and !c.fitsGrowth(new_len)) return null;
        const p = c.child.rawRemap(memory, alignment, new_len, ra) orelse return null;
        c.used = c.used - memory.len + new_len;
        c.sync();
        return p;
    }

    fn free(ctx: *anyopaque, memory: []u8, alignment: Alignment, ra: usize) void {
        const c: *Counting = @ptrCast(@alignCast(ctx));
        c.used -= memory.len;
        c.sync();
        if (Spare.index(memory.len, alignment)) |i| {
            if (c.spare.bytes + memory.len <= c.spare.max) {
                if (std.debug.runtime_safety) @memset(memory[@sizeOf(Spare.Node)..], @import("../heap.zig").dead_byte);
                const n: *Spare.Node = @ptrCast(@alignCast(memory.ptr));
                n.next = c.spare.lists[i];
                c.spare.lists[i] = n;
                c.spare.bytes += memory.len;
                return;
            }
        }
        c.child.rawFree(memory, alignment, ra);
    }
};
