//! The counting allocator of an interpreter: it charges each allocation to the memory limit.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const I = @import("interp.zig");
const Interp = I.Interp;
const std = @import("std");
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
    /// heap root of its parent, and the heap owner of its parent. Each
    /// change of `used` goes to both, so the limits of the parent and of
    /// `interp limit memory` of each ancestor count the child.
    up: ?*Counting = null,
    up_owner: ?*@import("../heap.zig").Owner = null,
    /// The bytes that `up` and `up_owner` count for this counter.
    sent: usize = 0,
    /// The limit of `interp limit memory` on an interpreter with a heap
    /// of its own: past it, a safe point is due, which checks the limit.
    lim: usize = std.math.maxInt(usize),
    /// True after the counter refused a request above the hard cap. The
    /// next limit check then stops the script, and `catch` cannot catch
    /// the error. `evalTop` clears the flag.
    refused: bool = false,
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
        if (c.used > c.lim) c.gc_at = 0;
        c.trip = c.tripOf();
        var f = c.followers;
        while (f) |x| : (f = x.next_follower) {
            x.used = c.used;
            x.trip = if (@atomicLoad(bool, &x.poke, .monotonic)) std.math.maxInt(usize) else c.trip;
            x.refused = c.refused;
            x.over_start = c.over_start;
        }
        if (c.up != null and c.used != c.sent) c.send();
    }

    /// Gives the change of `used` since the last call to `up` and to the
    /// owners of `up_owner`. An owner past its limit makes the next safe
    /// point of this counter check the limits.
    fn send(c: *Counting) void {
        const u = c.up.?;
        var over = false;
        var at = c.up_owner;
        if (c.used > c.sent) {
            const d = c.used - c.sent;
            u.used += d;
            while (at) |o| : (at = o.parent) {
                o.bytes += d;
                if (o.bytes > o.limit) over = true;
            }
        } else {
            const d = c.sent - c.used;
            u.used -|= d;
            while (at) |o| : (at = o.parent) o.bytes -|= d;
        }
        c.sent = c.used;
        u.sync();
        var x: ?*Counting = u;
        while (x) |y| : (x = y.up) if (y.used > y.lim) {
            over = true;
        };
        if (over) {
            c.gc_at = 0;
            c.trip = c.tripOf();
        }
    }

    /// Ends the link of `up`: the parent no longer counts this counter.
    pub fn detach(c: *Counting) void {
        if (c.up == null) return;
        const keep = c.used;
        c.used = 0;
        c.send();
        c.used = keep;
        c.up = null;
        c.up_owner = null;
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
        if (c.up) |u| if (!u.fits(more)) {
            c.refused = true;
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

    /// Clears `refused` after the error reached the top level.
    pub fn clearRefused(c: *Counting) void {
        if (!c.refused) return;
        c.refused = false;
        c.sync();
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
        const p = c.child.rawAlloc(len, alignment, ra) orelse return null;
        c.used += len;
        c.sync();
        return p;
    }

    fn resize(ctx: *anyopaque, memory: []u8, alignment: Alignment, new_len: usize, ra: usize) bool {
        const c: *Counting = @ptrCast(@alignCast(ctx));
        if (new_len > memory.len and !c.fitsGrowth(new_len)) return false;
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
