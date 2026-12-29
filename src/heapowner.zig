//! The account of the memory of a child interpreter: the spans that it took
//! from the heap of its tree, and the part of them that counts for its limit.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const heap = @import("heap.zig");
const Heap = heap.Heap;
const Span = heap.Span;
const kinds = heap.kinds;
const class_count = heap.class_count;

/// The pages of each class and kind of one owner: `cur` serves the
/// allocations, and `partial` has the other pages with free blocks.
pub const Lists = struct {
    cur: [kinds * class_count]?*Span = @splat(null),
    partial: [kinds * class_count]?*Span = @splat(null),
};

/// The spans of a child interpreter in the heap of its tree (ztcl#2543).
/// A span belongs to the owner that ran when the heap took it, and a
/// small block comes only from a page of the running owner, so `bytes`
/// is the memory of the owner and of its descendants: a span charges its
/// bytes to its owner and to each ancestor, and its free gives them
/// back. At the delete of a child, its spans pass to its parent. The
/// root has no owner: its count is `Heap.bytes`.
pub const Owner = struct {
    lists: Lists = .{},
    bytes: usize = 0,
    /// The part of `bytes` that only the native stack above the first call
    /// into the interpreter reaches (`interplimit.strayBytes`). In a
    /// precise build: the large strings that only a word which can be a
    /// number names (`heap.sliceHit`). It does not count for the limit.
    /// Each collection counts it again.
    stray: usize = 0,
    /// The bytes of the owner and of its descendants that are not spans of
    /// the heap: the memories, the tables, and the objects of the stores of
    /// `ztcl::wasm`. They count for the limit as the spans do.
    outside: usize = 0,
    /// Past these bytes, a charge calls `Heap.over_fn`.
    limit: usize = std.math.maxInt(usize),
    parent: ?*Owner = null,
    next: ?*Owner = null,
    /// The interpreter is gone (`Heap.dropOwner`).
    dead: bool = false,

    /// Takes the pages of the lists of `x`, a dead sibling. Each moves
    /// its bytes from `x` to `o`; their parent counts them already.
    pub fn adopt(o: *Owner, x: *Owner) void {
        for (&x.lists.cur, &x.lists.partial, &o.lists.cur, &o.lists.partial) |c, p, *oc, *op| {
            if (c) |s| o.take(x, s);
            oc.* = c;
            var at = p;
            while (at) |s| : (at = s.next) o.take(x, s);
            op.* = p;
        }
        x.lists = .{};
    }

    pub fn take(o: *Owner, x: *Owner, s: *Span) void {
        s.owner = o;
        x.bytes -|= s.len;
        o.bytes += s.len;
    }

    pub fn credit(o: ?*Owner, n: usize) void {
        var at = o;
        while (at) |x| : (at = x.parent) x.bytes -|= n;
    }

    /// Counts `n` stray bytes in `o` and in each ancestor.
    pub fn addStray(o: ?*Owner, n: usize) void {
        var at = o;
        while (at) |x| : (at = x.parent) x.stray += n;
    }

    /// The bytes that count for the limit. The stray bytes come from a look
    /// at words that can be numbers, so they hide no more than
    /// the room between the limit and its hard cap.
    pub fn held(o: *const Owner) usize {
        return (o.bytes -| @min(o.stray, o.room())) +| o.outside;
    }

    /// Counts `n` bytes that are not a span of the heap in `o` and in each
    /// ancestor. True when one of them is over its limit now.
    pub fn addOutside(o: ?*Owner, n: usize) bool {
        var over = false;
        var at = o;
        while (at) |x| : (at = x.parent) {
            x.outside += n;
            if (x.held() > x.limit) over = true;
        }
        return over;
    }

    /// True when `n` bytes fit below twice the limit of `o` and of each
    /// ancestor, the hard cap of one allocation, as for a root
    /// (`Counting.fits`): a list that grows holds its old block for a moment.
    pub fn admits(o: ?*const Owner, n: usize) bool {
        var at = o;
        while (at) |x| : (at = x.parent) if (x.held() +| n > x.limit +| x.limit) return false;
        return true;
    }

    pub fn dropOutside(o: ?*Owner, n: usize) void {
        var at = o;
        while (at) |x| : (at = x.parent) x.outside -= n;
    }

    /// The bytes that `o` and each ancestor can take below their limits.
    pub fn roomLeft(o: ?*const Owner) usize {
        var least: usize = std.math.maxInt(usize);
        var at = o;
        while (at) |x| : (at = x.parent) least = @min(least, x.limit -| x.held());
        return least;
    }

    /// The bytes between the limit and its hard cap.
    fn room(o: *const Owner) usize {
        return @max(o.limit, cap_room);
    }

    /// The first owner, from `o` up, that `more` bytes take past the hard
    /// cap of its limit: twice the limit, and the limit and `cap_room` for
    /// a small one. Null when they fit in each.
    pub fn capped(o: ?*const Owner, more: usize) ?*const Owner {
        var at = o;
        while (at) |x| : (at = x.parent) {
            if (x.limit == std.math.maxInt(usize)) continue;
            if (x.held() +| more > x.limit +| x.room()) return x;
        }
        return null;
    }

    /// The least room between a limit and its hard cap.
    pub const cap_room: usize = 1 << 20;

    /// True when the owner is `top` or below it.
    pub fn below(o: ?*const Owner, top: *const Owner) bool {
        var at = o;
        while (at) |x| : (at = x.parent) if (x == top) return true;
        return false;
    }
};

/// The bytes of the spans of `o` and its descendants with no mark, for a
/// `visit` of `markOnly`.
pub fn unmarkedBytes(h: *const Heap, o: *const Owner) usize {
    var n: usize = 0;
    for (h.spans.items) |s| {
        if (Owner.below(s.owner, o) and std.mem.allEqual(u64, s.mark, 0)) n += s.len;
    }
    return n;
}
