//! The heap of an interpreter: pages of blocks in size classes.
//!
//! A page has 4 KiB or more and holds blocks of one size class. A request
//! above 8 KiB, or with an alignment above 16, is a large block with a
//! span of its own. Each span has a free bitmap and a mark bitmap. A set
//! free bit means that the block can be handed out. An allocation uses
//! the lowest set free bit of the current page of its class, so it needs
//! no lookup of an address. A sorted table of the spans gives the block
//! of an address in O(log n). A pointer into the middle of a block gives
//! the block.
//!
//! A request with an alignment below 8 cannot hold a pointer. Such a
//! block goes to pages of its own kind, and a scan of the heap does not
//! read it.
//!
//! The function `free` frees no block. Code of the interpreter keeps views of a buffer
//! after the buffer grows. `resize` succeeds only inside the size of the
//! block, and `remap` never moves a block. The mark and the sweep are at
//! the end of the file. They free the blocks that no root reaches.
//!
//! Each span starts on a 4 KiB boundary. At the start of a collection,
//! a hash table of the 4 KiB chunks of the spans gives the span of an
//! address in about one probe. The mark uses it for each candidate word.
//!
//! An allocation does not start a collection. The interpreter starts
//! one at a safe point (see `Interp.memPoint`). Only the stress mode of
//! a native build collects inside an allocation.
//!
//! An optimizing compiler can keep a pointer just outside a block in a
//! native frame: the end of a slice, or one element before the start.
//! So a word of a native stack also keeps the block before it and the
//! block after it. A word in a heap block has no such margin.
//!
//! All memory comes from the backing allocator, so the counting
//! allocator of the interpreter sees each byte. The heap is not thread
//! safe.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Alignment = std.mem.Alignment;
const pagepool = @import("pagepool.zig");

/// The bytes of a page. A small heap uses pages of 4 KiB and at least
/// four blocks, so a short script holds little memory. A larger heap
/// uses 16 KiB and at least eight blocks.
fn pageBytes(size: usize, heap_bytes: usize) usize {
    if (heap_bytes < small_heap) return @max(4096, std.mem.alignForward(usize, size * 4, 4096));
    return @max(16 * 1024, std.mem.alignForward(usize, size * 8, 4096));
}
const small_heap: usize = 2 << 20;
/// The places of `Heap.spare_large`, and the most bytes of the blocks
/// that they keep.
const spare_large_max = 128;
const spare_large_bytes = 32 << 20;

const SpareLarge = struct {
    ptr: ?[*]u8 = null,
    len: usize = 0,
    alignment: Alignment = .@"16",
    /// The block is pages of the page pool.
    pooled: bool = false,
};

/// The largest block of a size class.
pub const max_small: usize = 8192;
const max_small_align = 16;
const chunk_shift = 12;
const span_align: Alignment = .fromByteUnits(1 << chunk_shift);
pub const class_count = 32;
const kinds = 2;

/// The layout of a block of values (#2526). A list sets the bit `vals`
/// of the block of its items (`markValues`), and the mark then reads the
/// block as records of `record_size` bytes, after a head of `values_head`
/// bytes when the bit `vhead` is set too. The byte at `record_tag` of a
/// record is its tag. A record with a tag in `plain_tags` has no
/// address; each other record has its address in its first word. A word
/// after the first is never an address, so the bytes that a variant does
/// not use, which can keep an old value, keep no block alive. The head
/// is read word by word. `value.zig` checks these numbers against
/// `Value` and `ListObj`.
/// The numbers follow the size of an address: 8 bytes, or 4 on wasm32.
const word_size: usize = @sizeOf(usize);
pub const record_size: usize = if (word_size == 8) 24 else 16;
pub const record_tag: usize = record_size - 8;
pub const plain_tags: u64 = 0b11;
pub const values_head: usize = 3 * record_size;

/// The layout of a variable cell (`interp.Var`), which `markCell` marks:
/// the tag of the cell is the byte at `cell_tag`. A tag in
/// `cell_value_tags` holds a value at the start, read as a record; a tag
/// in `cell_ptr_tags` holds an address in the first word. The word at
/// `cell_next` is an address. `interp.zig` checks these numbers.
pub const cell_size: usize = if (word_size == 8) 40 else 32;
pub const cell_tag: usize = cell_next - 8;
pub const cell_value_tags: u64 = 0b110;
pub const cell_ptr_tags: u64 = 0b1111000;
pub const cell_next: usize = if (word_size == 8) 32 else 24;
/// The least heap size for a collection. Below 16 MiB the young blocks stay in the cache (#1654).
pub const min_threshold: usize = 4 * 1024 * 1024;

/// The block size of each class: 16 to 128 in steps of 16, then four
/// classes for each power of two up to 8 KiB.
const class_size: [class_count]u32 = blk: {
    var t: [class_count]u32 = undefined;
    for (0..8) |i| t[i] = 16 * (i + 1);
    for (8..class_count) |c| {
        const octave = (c - 8) / 4;
        const step = (c - 8) % 4;
        t[c] = (128 << octave) + (32 << octave) * (step + 1);
    }
    break :blk t;
};

fn classOf(len: usize) usize {
    if (len <= 128) return (@max(len, 1) + 15) / 16 - 1;
    const n = len - 1;
    const msb: usize = @bitSizeOf(usize) - 1 - @clz(n);
    const shift: std.math.Log2Int(usize) = @intCast(msb - 2);
    return 8 + (msb - 7) * 4 + ((n >> shift) & 3);
}

/// The fill of a freed block in a build with safety checks.
pub const dead_byte: u8 = 0xDD;
const fill_dead = builtin.mode == .debug or builtin.mode == .safe;

/// A span record and its two bitmaps of u64 are one allocation. On wasm32
/// the record can have an alignment of 4 and a size that is not a multiple
/// of 8, so the bitmaps start at the next multiple of 8 after it.
const record_align: std.mem.Alignment = .fromByteUnits(@max(@alignOf(Span), @alignOf(u64)));
const span_bits_at = std.mem.alignForward(usize, @sizeOf(Span), @alignOf(u64));

pub const Span = struct {
    base: usize,
    /// The bytes of the span.
    len: usize,
    /// The bytes of one block. For a large block, the bytes of the block.
    size: u32,
    /// The block of an offset in a span of small blocks: a multiply and a
    /// shift in place of a divide by `size` (`blockAt`).
    recip: u64 = 0,
    count: u32,
    nwords: u32,
    /// The first word of `free` that can have a set bit.
    cursor: u32 = 0,
    class: u8,
    noscan: bool,
    large: bool,
    alignment: Alignment = .@"16",
    /// True for a span of the page pool of the heap.
    pooled: bool = false,
    /// The interpreter that took the span (`Owner`), or null for the root.
    owner: ?*Owner = null,
    next: ?*Span = null,
    /// A set bit: the block is free.
    free: []u64,
    /// A set bit: a root reaches the block.
    mark: []u64,
    /// A set bit: the block holds values (`record_size`).
    vals: []u64 = &.{},
    /// A set bit: the values follow a head (`values_head`). With no bit
    /// of `vals`, the block is a variable cell (`cell_size`).
    vhead: []u64 = &.{},

    fn isFree(s: *const Span, i: usize) bool {
        return s.free[i >> 6] >> @intCast(i & 63) & 1 != 0;
    }

    /// The index of the block at `off` bytes from the base of a span of
    /// small blocks: `off / size`. The mark does this for each word that
    /// names a block, and a divide of 64 bits took tens of cycles. A test
    /// checks each offset of each class and page size.
    inline fn blockAt(s: *const Span, off: usize) usize {
        return @intCast((@as(u64, off) * s.recip) >> recip_shift);
    }
};

/// `recip` is the least integer above 2^48 / size. With an offset below
/// 2^16 (the largest page of small blocks is 64 KiB) and a size of at
/// most 2^13, the error of the product stays below 1 / size, so the
/// result is exact. The product stays below 2^61.
const recip_shift = 48;

fn recipOf(size: usize) u64 {
    return (@as(u64, 1) << recip_shift) / size + 1;
}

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
    /// Past these bytes, a charge calls `Heap.over_fn`.
    limit: usize = std.math.maxInt(usize),
    parent: ?*Owner = null,
    next: ?*Owner = null,
    /// The interpreter is gone (`Heap.dropOwner`).
    dead: bool = false,

    /// Takes the pages of the lists of `x`, a dead sibling. Each moves
    /// its bytes from `x` to `o`; their parent counts them already.
    fn adopt(o: *Owner, x: *Owner) void {
        for (&x.lists.cur, &x.lists.partial, &o.lists.cur, &o.lists.partial) |c, p, *oc, *op| {
            if (c) |s| o.take(x, s);
            oc.* = c;
            var at = p;
            while (at) |s| : (at = s.next) o.take(x, s);
            op.* = p;
        }
        x.lists = .{};
    }

    fn take(o: *Owner, x: *Owner, s: *Span) void {
        s.owner = o;
        x.bytes -|= s.len;
        o.bytes += s.len;
    }

    fn credit(o: ?*Owner, n: usize) void {
        var at = o;
        while (at) |x| : (at = x.parent) x.bytes -|= n;
    }
};

pub const Heap = struct {
    backing: Allocator,
    /// The owner that runs: its pages are in `cur` and `partial`. Null:
    /// the root, with its pages in `root_lists` while a child runs.
    own: ?*Owner = null,
    root_lists: Lists = .{},
    /// The owners of the heap, a list through `Owner.next`.
    owners: ?*Owner = null,
    /// Called when a charge takes an owner past its `limit`, so that the
    /// interpreter checks its limits at its next safe point.
    over_fn: ?*const fn (ctx: *anyopaque) void = null,
    over_ctx: *anyopaque = undefined,
    /// The bytes of the heap at which the next collection starts.
    threshold: usize = min_threshold,
    /// The least bytes of free pages that the pool keeps after a sweep.
    /// A host with little memory, such as a board with 512 MiB, sets a
    /// smaller value: the pages then go back to the system after a peak,
    /// at the cost of more maps after the next one.
    keep_min: usize = 4 << 20,
    /// The spans, sorted by address.
    spans: std.ArrayList(*Span) = .empty,
    lo: usize = std.math.maxInt(usize),
    hi: usize = 0,
    /// The page that serves the allocations of a class and a kind.
    cur: [kinds * class_count]?*Span = @splat(null),
    /// The pages of a class and a kind with free blocks, but not `cur`.
    partial: [kinds * class_count]?*Span = @splat(null),
    /// The bytes that the spans hold.
    bytes: usize = 0,
    /// Called at the start of a collection to mark the roots.
    roots_fn: ?*const fn (ctx: *anyopaque, h: *Heap) bool = null,
    roots_ctx: *anyopaque = undefined,
    /// The work list of the mark. It lives outside the heap.
    work: std.ArrayList(Range) = .empty,
    /// The threads of the pool of the process that help a mark of a large
    /// heap (`par`), with no thread of the interpreter. 0: the mark runs on
    /// the thread of the interpreter alone.
    mark_threads: u32 = 3,
    /// The live bytes of the last collection that a parallel mark needs: a
    /// small heap marks in less time than the threads need to wake.
    par_min_live: usize = 16 << 20,
    /// The marks that ran on more than one thread, for the tests.
    par_marks: u32 = 0,
    /// False when the work list could not grow: the sweep must not run.
    mark_ok: bool = true,
    /// The marks that stopped early: a bad stack range, or no memory for
    /// the work list. Such a collection frees nothing.
    mark_fails: u32 = 0,
    /// The largest threshold, from the embedder, or 0 for no limit. A
    /// board with little RAM sets it, so that the room of 2 or 4 times
    /// the live bytes does not let the heap grow far past the live data.
    /// A live set above it still gets half of its size as room.
    max_threshold: usize = 0,
    live_bytes: usize = 0,
    collections: u64 = 0,
    /// The counts of the collections, for `ztcl::gc stats`.
    stats: Stats = .{},
    /// The pages of the spans, from the system (`pagepool.zig`), when the
    /// embedder gave `charge` (`usePool`). Null: the backing allocator.
    pool: ?pagepool.Pool = null,
    charge: ?Charge = null,
    /// The bytes in use after the last sweep or `resetStats`: the base of
    /// the count of allocated bytes.
    alloc_base: usize = 0,
    /// Above zero, each safe point of this count starts a collection.
    /// The count grows by its own value for each 16 MiB of heap.
    stress: u32 = 0,
    /// The count of host entries that run in this interpreter tree. Only
    /// the first entry can make the native stack scannable.
    scopes: u32 = 0,
    /// True when the stress mode also collects inside an allocation.
    /// This needs a scan of the native stack.
    stress_alloc: bool = false,
    /// The span of each 4 KiB chunk during a mark. Empty when the table
    /// could not grow: the mark then uses the sorted list.
    table: []?*Span = &.{},
    table_on: bool = false,
    table_shift: std.math.Log2Int(usize) = 0,
    /// The span of the last address that the mark found.
    last: ?*Span = null,
    /// The span of a recent address of `resize`, for each slot of a hash
    /// of its 4 KiB chunk. A slot is good while its `gen` is `find_gen`.
    /// A free of a span record increments `find_gen`, so no slot keeps a
    /// freed span.
    find_cache: [find_slots]FindSlot = @splat(.{}),
    find_gen: u32 = 1,
    /// Large blocks with no address in them (`noscan`) that a sweep
    /// freed, for the next large block of the same size and alignment.
    /// A loop that makes a large string in each pass then reuses the
    /// pages, with no new mapping and no page fault. The heap counts no
    /// byte of a kept block (`bytes`), so the memory count of a script
    /// does not change. A block of the page pool is not charged to the
    /// counter while it is kept, and its reuse charges it again, so the
    /// memory limit sees the same bytes as with no list (ztcl#1641).
    spare_large: [spare_large_max]SpareLarge = @splat(.{}),
    stress_left: u32 = 0,
    /// The character counts of the last long strings in heap blocks.
    /// The bytes of a block do not change while the block is live, so
    /// an entry stays true until a sweep or a reset frees blocks.
    counts: [4]Count = @splat(.{}),
    next_count: u8 = 0,
    /// The last place that a character index found in each of the last
    /// long strings with a multi-byte character: a character index and
    /// its byte offset (src/cmds.zig `byteAt`). The next index of the
    /// same string walks from this place and not from the start. An
    /// entry stays true until a sweep or a reset, as for `counts`.
    hints: [4]Hint = @splat(.{}),
    next_hint: u8 = 0,
    /// The bytes of the last long strings that `binary` read or made: the
    /// byte form beside the string (src/more.zig `toBytes`). An entry
    /// stays true until a sweep or a reset, as for `counts`, and a sweep
    /// drops the entries before it frees a block.
    bytes_of: [4]BytesOf = @splat(.{}),
    next_bytes: u8 = 0,
    /// The grapheme marks of the last long strings (src/text/cmd.zig).
    /// The marks are in a heap block, so the same rule holds.
    graphemes: [2]Graphemes = @splat(.{}),
    next_grapheme: u8 = 0,

    const find_slots = 64;
    const FindSlot = struct { chunk: usize = 0, span: ?*Span = null, gen: u32 = 0 };

    pub const Count = struct { ptr: usize = 0, len: usize = 0, n: usize = 0 };
    pub const BytesOf = struct { ptr: usize = 0, len: usize = 0, bytes: []const u8 = &.{} };
    pub const Graphemes = struct { ptr: usize = 0, len: usize = 0, n: usize = 0, marks: []const u32 = &.{} };

    /// The counts of the collections. The times come from a clock that
    /// does not go back (`meter.monoNs`), read only at the start, the end
    /// of the mark, and the end of the sweep, so an allocation costs no
    /// more. The bytes that the program allocated are counted at each
    /// collection: the blocks in use before the sweep, less the live
    /// bytes after the last one.
    pub const Stats = struct {
        gc_ns: u64 = 0,
        mark_ns: u64 = 0,
        sweep_ns: u64 = 0,
        max_pause_ns: u64 = 0,
        /// The pauses of the last `pause_ring` collections, in ns, for the
        /// percentiles.
        pauses: [pause_ring]u32 = @splat(0),
        npauses: u64 = 0,
        /// The bytes that the program allocated up to the last
        /// collection, and the bytes that the sweeps freed.
        allocated: u64 = 0,
        freed: u64 = 0,
        peak_bytes: usize = 0,
        /// The clock at the start of the counts.
        start_ns: u64 = 0,

        pub const pause_ring = 1024;

        fn pause(st: *Stats, ns: u64) void {
            st.pauses[@intCast(st.npauses % pause_ring)] = @intCast(@min(ns, std.math.maxInt(u32)));
            st.npauses += 1;
            st.max_pause_ns = @max(st.max_pause_ns, ns);
        }

        /// The pause at fraction `q` (0.5 for the median) of the pauses in
        /// the ring, in ns. 0 with no collection.
        pub fn percentile(st: *const Stats, q: f64, scratch: *[pause_ring]u32) u64 {
            const n: usize = @intCast(@min(st.npauses, pause_ring));
            if (n == 0) return 0;
            @memcpy(scratch[0..n], st.pauses[0..n]);
            std.mem.sort(u32, scratch[0..n], {}, std.sort.asc(u32));
            const at: usize = @intFromFloat(@floor(q * @as(f64, @floatFromInt(n - 1)) + 0.5));
            return scratch[@min(at, n - 1)];
        }
    };

    /// The bytes of the blocks in use: each block of a size class with a
    /// clear free bit, and each large block.
    pub fn usedBytes(h: *const Heap) usize {
        var used: usize = 0;
        for (h.spans.items) |s| {
            if (s.large) {
                used += s.len;
                continue;
            }
            var nfree: usize = 0;
            for (s.free[0..s.nwords]) |w| nfree += @popCount(w);
            used += (s.count - nfree) * s.size;
        }
        return used;
    }

    /// The bytes that the program allocated since the start of the counts.
    pub fn allocatedBytes(h: *const Heap) u64 {
        return h.stats.allocated + (h.usedBytes() -| h.alloc_base);
    }

    /// Starts the counts again, as at a new heap.
    pub fn resetStats(h: *Heap, now_ns: u64) void {
        h.stats = .{ .start_ns = now_ns, .peak_bytes = h.bytes, .allocated = 0 };
        h.alloc_base = h.usedBytes();
    }

    pub const Range = struct {
        ptr: usize,
        len: usize,
        stack: bool = false,
        vals: Vals = .none,

        /// A range of a block of values: `head` starts at the block and
        /// has its head, `items` has records only. `cell` is a variable
        /// cell.
        pub const Vals = enum(u2) { none, head, items, cell };

        /// The piece of `r` at offset `at`, at most `chunk` bytes.
        fn piece(r: Range, at: usize, chunk: usize) Range {
            const v: Vals = if (r.vals == .head and at > 0) .items else if (r.vals == .cell and at > 0) .none else r.vals;
            return .{ .ptr = r.ptr + at, .len = @min(chunk, r.len - at), .stack = r.stack, .vals = v };
        }

        /// The size of the pieces of `r`: `chunk`, or for values the
        /// multiple of `record_size` below it. A head is a whole number
        /// of records, so each piece starts at a record.
        fn step(r: Range, chunk: usize) usize {
            return if (r.vals == .none) chunk else chunk - chunk % record_size;
        }
    };

    /// Sets the bits of a block of values (`record_size`) at `ptr`, with
    /// a head (`values_head`) when `head` is true. Nothing changes when
    /// `a` is not a heap or when `ptr` is not the start of a block: the
    /// mark then reads the block word by word.
    pub noinline fn markValues(a: Allocator, ptr: usize, head: bool) void {
        if (a.vtable.alloc != &alloc) return;
        const h: *Heap = @ptrCast(@alignCast(a.ptr));
        if (ptr < h.lo or ptr >= h.hi) return;
        const s = h.lookup(ptr) orelse return;
        if (s.noscan) return;
        var idx: usize = 0;
        if (!s.large) {
            idx = s.blockAt(ptr - s.base);
            if (idx >= s.count or s.base + idx * s.size != ptr) return;
        } else if (ptr != s.base) return;
        const bit = @as(u64, 1) << @intCast(idx & 63);
        s.vals[idx >> 6] |= bit;
        if (head) s.vhead[idx >> 6] |= bit else s.vhead[idx >> 6] &= ~bit;
    }

    /// Sets the bit of a variable cell (`cell_size`) at `ptr`, as
    /// `markValues` does for values.
    pub noinline fn markCell(a: Allocator, ptr: usize) void {
        if (a.vtable.alloc != &alloc) return;
        const h: *Heap = @ptrCast(@alignCast(a.ptr));
        if (ptr < h.lo or ptr >= h.hi) return;
        const s = h.lookup(ptr) orelse return;
        if (s.noscan or s.large or s.size < cell_size) return;
        const idx = s.blockAt(ptr - s.base);
        if (idx >= s.count or s.base + idx * s.size != ptr) return;
        const bit = @as(u64, 1) << @intCast(idx & 63);
        s.vals[idx >> 6] &= ~bit;
        s.vhead[idx >> 6] |= bit;
    }

    pub fn init(backing: Allocator) Heap {
        return .{ .backing = backing };
    }

    /// The charge of the bytes of a span of the pool to the counter of the
    /// interpreter: `add` true for a new span, which can fail at the memory
    /// limit, and false for a freed one.
    pub const Charge = struct {
        ctx: *anyopaque,
        func: *const fn (ctx: *anyopaque, len: usize, add: bool) bool,
    };

    /// Gets the pages of the spans from the system, with their bytes
    /// charged to `c`, where the target has a page pool. Call it before the
    /// first allocation.
    ///
    /// `records` holds the arena records of the pool. It must not be the
    /// counted allocator of the interpreter: the count of arenas depends
    /// on the addresses that the system gives, so their records in the
    /// count made `memUsed` differ between two runs of one script.
    pub fn usePool(h: *Heap, c: Charge, records: Allocator) void {
        if (comptime !pagepool.supported) return;
        std.debug.assert(h.spans.items.len == 0);
        h.pool = pagepool.Pool.init(records);
        h.charge = c;
    }

    /// The bytes of free pages that the pool keeps after a sweep: the pages
    /// that the heap fills before its next collection (the threshold less
    /// the bytes of its spans), and at least `keep_min`. A heap at a steady
    /// size then gives back no page, and a heap after a peak gives back
    /// the pages above its new threshold.
    fn keepFree(h: *const Heap) usize {
        return @max(h.keep_min, h.threshold -| h.bytes);
    }

    /// Frees all memory of the heap.
    pub fn deinit(h: *Heap) void {
        h.reset();
        if (h.pool) |*p| p.deinit();
        h.pool = null;
        h.freeOwners(true);
        h.spans.deinit(h.backing);
        h.work.deinit(h.backing);
        h.backing.free(h.table);
        h.table = &.{};
        h.table_on = false;
        h.spans = .empty;
        h.work = .empty;
    }

    /// Frees each span and keeps the heap usable.
    pub fn reset(h: *Heap) void {
        h.dropSpareLarge();
        for (h.spans.items) |s| h.freeSpan(s);
        if (h.pool) |*p| _ = p.trim(h.keep_min);
        h.spans.clearRetainingCapacity();
        h.cur = @splat(null);
        h.partial = @splat(null);
        h.clearOwners();
        h.freeOwners(false);
        h.last = null;
        h.lo = std.math.maxInt(usize);
        h.hi = 0;
        h.bytes = 0;
        h.live_bytes = 0;
        h.threshold = min_threshold;
        h.alloc_base = 0;
        h.counts = @splat(.{});
        h.hints = @splat(.{});
        h.bytes_of = @splat(.{});
        h.graphemes = @splat(.{});
    }

    /// A character index of a string and its byte offset.
    pub const Hint = struct { ptr: usize = 0, len: usize = 0, char: usize = 0, byte: usize = 0 };

    /// The stored place of `s`, or null.
    pub inline fn hintOf(h: *const Heap, s: []const u8) ?Hint {
        for (&h.hints) |*e| {
            if (e.ptr == @intFromPtr(s.ptr) and e.len == s.len) return e.*;
        }
        return null;
    }

    /// Stores a place of `s` when its bytes are in a block of this heap.
    /// A string with an entry keeps its slot.
    pub fn putHint(h: *Heap, s: []const u8, char: usize, byte: usize) void {
        for (&h.hints) |*e| {
            if (e.ptr == @intFromPtr(s.ptr) and e.len == s.len) {
                e.char = char;
                e.byte = byte;
                return;
            }
        }
        if (h.find(@intFromPtr(s.ptr)) == null) return;
        h.hints[h.next_hint] = .{ .ptr = @intFromPtr(s.ptr), .len = s.len, .char = char, .byte = byte };
        h.next_hint = @intCast((h.next_hint + 1) % h.hints.len);
    }

    /// The stored character count of `s`, or null.
    pub inline fn cachedCount(h: *const Heap, s: []const u8) ?usize {
        for (&h.counts) |*c| {
            if (c.ptr == @intFromPtr(s.ptr) and c.len == s.len) return c.n;
        }
        return null;
    }

    /// Stores the character count of `s` when its bytes are in a block
    /// of this heap. Other memory can change, so it gets no entry.
    pub fn putCount(h: *Heap, s: []const u8, n: usize) void {
        if (h.find(@intFromPtr(s.ptr)) == null) return;
        h.counts[h.next_count] = .{ .ptr = @intFromPtr(s.ptr), .len = s.len, .n = n };
        h.next_count = @intCast((h.next_count + 1) % h.counts.len);
    }

    /// The stored byte form of `s`, or null.
    pub inline fn cachedBytes(h: *const Heap, s: []const u8) ?[]const u8 {
        for (&h.bytes_of) |*e| {
            if (e.ptr == @intFromPtr(s.ptr) and e.len == s.len) return e.bytes;
        }
        return null;
    }

    /// Stores `b` as the byte form of `s`, a string in a block of this
    /// heap. `b` must not change while `s` lives.
    pub fn putBytes(h: *Heap, s: []const u8, b: []const u8) void {
        if (h.find(@intFromPtr(s.ptr)) == null) return;
        h.bytes_of[h.next_bytes] = .{ .ptr = @intFromPtr(s.ptr), .len = s.len, .bytes = b };
        h.next_bytes = @intCast((h.next_bytes + 1) % h.bytes_of.len);
    }

    /// The stored grapheme marks of `s`, or null.
    pub fn cachedGraphemes(h: *const Heap, s: []const u8) ?Graphemes {
        for (h.graphemes) |g| {
            if (g.ptr == @intFromPtr(s.ptr) and g.len == s.len) return g;
        }
        return null;
    }

    /// Stores the grapheme marks of `s`, a string in a heap block.
    pub fn putGraphemes(h: *Heap, s: []const u8, n: usize, marks: []const u32) void {
        h.graphemes[h.next_grapheme] = .{ .ptr = @intFromPtr(s.ptr), .len = s.len, .n = n, .marks = marks };
        h.next_grapheme ^= 1;
    }

    pub fn allocator(h: *Heap) Allocator {
        return .{ .ptr = h, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    /// An allocator whose `free` frees a small block at once, for a list
    /// that only its owner reads, such as a list of the parser that
    /// grows. Each step of growth then fills the hole of the last step,
    /// where `free` of `allocator` leaves a hole until a collection
    /// (#2534).
    pub fn eagerAllocator(h: *Heap) Allocator {
        return .{ .ptr = h, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = freeNow } };
    }

    /// Allocates a span record with its two bitmaps after it.
    fn makeSpan(h: *Heap, words: usize, t: Span) ?*Span {
        const raw = h.backing.rawAlloc(span_bits_at + words * 32, record_align, 0) orelse return null;
        const s: *Span = @ptrCast(@alignCast(raw));
        const bits: [*]u64 = @ptrCast(@alignCast(raw + span_bits_at));
        s.* = t;
        s.nwords = @intCast(words);
        s.free = bits[0..words];
        s.mark = bits[words .. words * 2];
        s.vals = bits[words * 2 .. words * 3];
        s.vhead = bits[words * 3 .. words * 4];
        @memset(bits[0 .. words * 4], 0);
        return s;
    }

    fn freeMeta(h: *Heap, s: *Span) void {
        h.find_gen +%= 1;
        if (h.find_gen == 0) {
            h.find_cache = @splat(.{});
            h.find_gen = 1;
        }
        const raw: [*]u8 = @ptrCast(s);
        h.backing.rawFree(raw[0 .. span_bits_at + s.nwords * 32], record_align, 0);
    }

    fn freeSpan(h: *Heap, s: *Span) void {
        h.spanFree(@ptrFromInt(s.base), s.len, s.alignment, s.pooled);
        h.freeMeta(s);
    }

    /// `zero` is true when each byte of the memory is zero: a new mapping
    /// of the system. A large block that a scan reads then needs no clear.
    const SpanMem = struct { mem: [*]u8, pooled: bool, zero: bool = false };

    /// The memory of a span of `len` bytes: from the page pool when the
    /// heap has one and the alignment is at most a page, else from the
    /// backing allocator. The pool rounds the run up to whole pages, and
    /// the span and the counter keep `len`, so the threshold and the memory
    /// limit see the same bytes as with the allocator of the embedder.
    fn spanMem(h: *Heap, len: usize, a: Alignment) ?SpanMem {
        if (h.pool) |*pool| if (a.toByteUnits() <= pagepool.page) {
            const c = h.charge.?;
            if (!c.func(c.ctx, len, true)) return null;
            const mem = pool.alloc(std.mem.alignForward(usize, len, pagepool.page)) orelse {
                _ = c.func(c.ctx, len, false);
                return null;
            };
            return .{ .mem = mem, .pooled = true, .zero = pagepool.Pool.fresh(std.mem.alignForward(usize, len, pagepool.page)) };
        };
        const mem = h.backing.rawAlloc(len, a, 0) orelse return null;
        return .{ .mem = mem, .pooled = false };
    }

    fn spanFree(h: *Heap, mem: [*]u8, len: usize, a: Alignment, pooled: bool) void {
        if (pooled) {
            h.pool.?.free(mem, std.mem.alignForward(usize, len, pagepool.page));
            const c = h.charge.?;
            _ = c.func(c.ctx, len, false);
            return;
        }
        h.backing.rawFree(mem[0..len], a, 0);
    }

    /// A kept large block of `size` bytes and alignment `a`, or null.
    fn takeSpareLarge(h: *Heap, size: usize, a: Alignment) ?SpanMem {
        for (&h.spare_large) |*e| {
            if (e.len == size and e.alignment == a) if (e.ptr) |p| {
                if (e.pooled) {
                    const c = h.charge.?;
                    if (!c.func(c.ctx, size, true)) return null;
                }
                e.ptr = null;
                return .{ .mem = p, .pooled = e.pooled };
            };
        }
        return null;
    }

    /// Frees a dead large span. The block goes to `spare_large` when a
    /// place is free (an empty place, or the place of a smaller block)
    /// and the kept blocks stay within `spare_large_bytes`. A block that
    /// a scan reads goes there too: its next use clears it, as a new
    /// block (`allocLarge`), and the sort of a long list then gets its
    /// buffers again with no new mapping and no page faults. Each
    /// block that leaves the list goes back to the page pool or to the
    /// backing allocator. The pool unmaps a run above 1 MiB at its free and
    /// gives other free pages back to the system at a trim, so without the
    /// list each large string of a loop got new pages (ztcl#1641).
    fn freeLarge(h: *Heap, s: *Span, poison: bool) void {
        if (poison or s.len > spare_large_bytes) return h.freeSpan(s);
        var at: ?*SpareLarge = null;
        for (&h.spare_large) |*e| {
            if (e.ptr == null) {
                at = e;
                break;
            }
            if (e.len < s.len and (at == null or e.len < at.?.len)) at = e;
        }
        const e = at orelse return h.freeSpan(s);
        var total: usize = s.len;
        for (&h.spare_large) |*o| if (o != e and o.ptr != null) {
            total += o.len;
        };
        if (total > spare_large_bytes) return h.freeSpan(s);
        h.dropSpare(e);
        if (s.pooled) {
            const c = h.charge.?;
            _ = c.func(c.ctx, s.len, false);
        }
        e.* = .{ .ptr = @ptrFromInt(s.base), .len = s.len, .alignment = s.alignment, .pooled = s.pooled };
        h.freeMeta(s);
    }

    fn dropSpareLarge(h: *Heap) void {
        for (&h.spare_large) |*e| h.dropSpare(e);
    }

    /// Gives the block of a place of `spare_large` back to the page pool
    /// or to the backing allocator. A kept block of the pool has no
    /// charge, so its free gives back none.
    fn dropSpare(h: *Heap, e: *SpareLarge) void {
        if (e.ptr) |p| {
            if (e.pooled) {
                h.pool.?.free(p, std.mem.alignForward(usize, e.len, pagepool.page));
            } else h.backing.rawFree(p[0..e.len], e.alignment, 0);
        }
        e.* = .{};
    }

    /// The index in `spans` of the first span that ends above `addr`.
    fn lowerBound(h: *const Heap, addr: usize) usize {
        var lo: usize = 0;
        var hi: usize = h.spans.items.len;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            const s = h.spans.items[mid];
            if (s.base + s.len <= addr) lo = mid + 1 else hi = mid;
        }
        return lo;
    }

    /// Builds the chunk table for one mark.
    fn buildTable(h: *Heap) void {
        h.table_on = false;
        var chunks: usize = 0;
        for (h.spans.items) |s| chunks += (s.len + (1 << chunk_shift) - 1) >> chunk_shift;
        if (chunks == 0) return;
        const want = std.math.ceilPowerOfTwo(usize, chunks * 2) catch return;
        if (h.table.len < want) {
            const t = h.backing.alloc(?*Span, want) catch return;
            h.backing.free(h.table);
            h.table = t;
        }
        const size = std.math.ceilPowerOfTwo(usize, h.table.len) catch return;
        const table = h.table[0..size];
        @memset(table, null);
        h.table_shift = @intCast(@bitSizeOf(usize) - @ctz(size));
        for (h.spans.items) |s| {
            var c = s.base >> chunk_shift;
            const end = (s.base + s.len - 1) >> chunk_shift;
            while (c <= end) : (c += 1) {
                var i = chunkHash(c) >> h.table_shift;
                while (table[i] != null) i = (i + 1) & (size - 1);
                table[i] = s;
            }
        }
        h.table_on = true;
    }

    inline fn chunkHash(c: usize) usize {
        return c *% @as(usize, @truncate(0x9e3779b97f4a7c15));
    }

    /// The span of a candidate word during a mark.
    pub inline fn lookup(h: *const Heap, addr: usize) ?*Span {
        if (!h.table_on) return h.find(addr);
        const mask = (@as(usize, 1) << @intCast(@bitSizeOf(usize) - @as(usize, h.table_shift))) - 1;
        var i = chunkHash(addr >> chunk_shift) >> h.table_shift;
        while (h.table[i]) |s| : (i = (i + 1) & mask) {
            if (addr -% s.base < s.len) return s;
        }
        return null;
    }

    /// The span that holds `addr`, or null.
    pub fn find(h: *const Heap, addr: usize) ?*Span {
        if (addr < h.lo or addr >= h.hi) return null;
        const i = h.lowerBound(addr);
        if (i == h.spans.items.len) return null;
        const s = h.spans.items[i];
        if (addr < s.base) return null;
        return s;
    }

    /// Adds `o`, a child of `parent` (null: the root), to the owners.
    /// A new owner, a child of `parent` (null: the root).
    pub fn newOwner(h: *Heap, parent: ?*Owner) Allocator.Error!*Owner {
        const o = try h.backing.create(Owner);
        o.* = .{ .parent = parent, .next = h.owners };
        h.owners = o;
        // A loop that makes and deletes children would else take new
        // pages for each child, and the pages of the old ones would wait
        // for the next collection.
        var at = o.next;
        while (at) |x| : (at = x.next) {
            if (x.dead and x.parent == parent) {
                o.adopt(x);
                break;
            }
        }
        return o;
    }

    /// Ends `o`, which does not run. Its spans pass to its nearest live
    /// ancestor at the next sweep, which visits each span, and the sweep
    /// then frees `o`. Its count is already in its ancestors. A new
    /// sibling takes its lists before then (`newOwner`).
    pub fn dropOwner(h: *Heap, o: *Owner) void {
        std.debug.assert(h.own != o);
        o.dead = true;
        o.limit = std.math.maxInt(usize);
    }

    /// `o`, or its nearest ancestor that is not dead.
    fn liveOwner(o: ?*Owner) ?*Owner {
        var at = o;
        while (at) |x| : (at = x.parent) {
            if (!x.dead) return x;
        }
        return null;
    }

    /// Frees the dead owners, once no span names them. `all` frees
    /// each owner, for `deinit`.
    fn freeOwners(h: *Heap, all: bool) void {
        var at = &h.owners;
        while (at.*) |x| {
            if (all or x.dead) {
                at.* = x.next;
                h.backing.destroy(x);
            } else at = &x.next;
        }
    }

    /// Makes `o` the running owner, and gives the old owner its pages.
    pub fn setOwner(h: *Heap, o: ?*Owner) void {
        if (o == h.own) return;
        const old = h.listsOf(h.own);
        old.cur = h.cur;
        old.partial = h.partial;
        const new = h.listsOf(o);
        h.cur = new.cur;
        h.partial = new.partial;
        new.* = .{};
        h.own = o;
    }

    fn chargeOwner(h: *Heap, o: ?*Owner, n: usize) void {
        var over = false;
        var at = o;
        while (at) |x| : (at = x.parent) {
            x.bytes += n;
            if (x.bytes > x.limit) over = true;
        }
        if (over) if (h.over_fn) |f| f(h.over_ctx);
    }

    fn listsOf(h: *Heap, o: ?*Owner) *Lists {
        return if (o) |x| &x.lists else &h.root_lists;
    }

    fn clearOwners(h: *Heap) void {
        h.root_lists = .{};
        var at = h.owners;
        while (at) |x| : (at = x.next) {
            x.lists = .{};
            if (h.spans.items.len == 0) x.bytes = 0;
        }
    }

    fn insert(h: *Heap, s: *Span) Allocator.Error!void {
        const i = h.lowerBound(s.base);
        try h.spans.insert(h.backing, i, s);
        s.owner = h.own;
        h.chargeOwner(s.owner, s.len);
        h.lo = @min(h.lo, s.base);
        h.hi = @max(h.hi, s.base + s.len);
        h.bytes += s.len;
        h.stats.peak_bytes = @max(h.stats.peak_bytes, h.bytes);
        if (h.stats.start_ns == 0) h.stats.start_ns = @max(1, clock());
    }

    fn newPage(h: *Heap, index: usize) ?*Span {
        const class = index % class_count;
        const size = class_size[class];
        // A child sizes its pages by its own bytes: a small child of a
        // large heap takes small pages.
        const page = pageBytes(size, if (h.own) |o| o.bytes else h.bytes);
        const count: usize = page / size;
        const got = h.spanMem(page, span_align) orelse return null;
        const mem = got.mem;
        const s = h.makeSpan((count + 63) / 64, .{
            .base = @intFromPtr(mem),
            .len = page,
            .pooled = got.pooled,
            .size = size,
            .recip = recipOf(size),
            .count = @intCast(count),
            .nwords = 0,
            .class = @intCast(class),
            .noscan = index >= class_count,
            .large = false,
            .alignment = span_align,
            .free = &.{},
            .mark = &.{},
        }) orelse {
            h.spanFree(mem, page, span_align, got.pooled);
            return null;
        };
        var i: usize = 0;
        while (i < count) : (i += 1) s.free[i >> 6] |= @as(u64, 1) << @intCast(i & 63);
        h.insert(s) catch {
            h.freeSpan(s);
            return null;
        };
        return s;
    }

    /// A large block. A block that a scan reads gets zero bytes from
    /// `keep` on; its user writes the bytes below `keep` (`allocFill`).
    fn allocLarge(h: *Heap, len: usize, alignment: Alignment, keep: usize) ?[*]u8 {
        const a = alignment.max(span_align);
        const size = std.mem.alignForward(usize, len, 16);
        const noscan = alignment.toByteUnits() < @sizeOf(usize);
        const got: SpanMem = h.takeSpareLarge(size, a) orelse
            h.spanMem(size, a) orelse return null;
        const mem = got.mem;
        const s = h.makeSpan(1, .{
            .base = @intFromPtr(mem),
            .len = size,
            .pooled = got.pooled,
            .size = @intCast(@min(size, std.math.maxInt(u32))),
            .count = 1,
            .nwords = 0,
            .class = 0,
            .noscan = noscan,
            .large = true,
            .alignment = a,
            .free = &.{},
            .mark = &.{},
        }) orelse {
            h.spanFree(mem, size, a, got.pooled);
            return null;
        };
        h.insert(s) catch {
            h.freeSpan(s);
            return null;
        };
        if (!noscan and !got.zero) @memset(mem[@min(keep, size)..size], 0);
        return mem;
    }

    fn alloc(ctx: *anyopaque, len: usize, alignment: Alignment, _: usize) ?[*]u8 {
        return allocKeep(@ptrCast(@alignCast(ctx)), len, alignment, 0);
    }

    /// A block of `len` bytes whose first `keep` bytes the caller writes
    /// next, before any other allocation and before any safe point: the
    /// clear of a new block then covers only the bytes from `keep` on, the
    /// slack of the size class included. A collection between the
    /// allocation and the write would read the old words below `keep`,
    /// and the live bytes would depend on the addresses (ztcl#2132), so a
    /// caller that cannot keep that rule uses `alloc`. An allocator that
    /// is not a heap gets a plain allocation, with the same clear.
    pub fn allocFill(a: Allocator, len: usize, alignment: Alignment, keep: usize) ?[*]u8 {
        std.debug.assert(keep <= len);
        if (a.vtable.alloc != &alloc) {
            const p = a.rawAlloc(len, alignment, @returnAddress()) orelse return null;
            @memset(p[keep..len], 0);
            return p;
        }
        return allocKeep(@ptrCast(@alignCast(a.ptr)), len, alignment, keep);
    }

    inline fn allocKeep(h: *Heap, len: usize, alignment: Alignment, keep: usize) ?[*]u8 {
        if (h.stress_alloc) h.stressTick();
        if (len > max_small or alignment.toByteUnits() > max_small_align) return h.allocLarge(len, alignment, keep);
        const kind: usize = @intFromBool(alignment.toByteUnits() < @sizeOf(usize));
        const index = kind * class_count + classOf(len);
        // A block that a scan reads starts with zero words. A block keeps
        // the words of its last use, and its user writes only part of it:
        // the slack of a size class, the capacity of a list. An old
        // pointer there kept a dead block alive, and its old words kept
        // more, so the live bytes after a collection, the next threshold,
        // and the peak of the memory count changed with the addresses of
        // a run (ztcl#2132). The clear here writes a line that the user
        // writes next; a clear at the sweep wrote dead memory and made
        // each pause longer.
        const p = blk: {
            if (h.cur[index]) |s| {
                const w = s.free[s.cursor];
                if (w != 0) {
                    s.free[s.cursor] = w & (w - 1);
                    const bit = s.cursor * 64 + @ctz(w);
                    break :blk @as([*]u8, @ptrFromInt(s.base + bit * s.size));
                }
            }
            break :blk h.allocSlow(index) orelse return null;
        };
        if (kind == 0) @memset(p[keep..class_size[classOf(len)]], 0);
        return p;
    }

    /// Finds a page with a free block for the class, or makes one.
    fn allocSlow(h: *Heap, index: usize) ?[*]u8 {
        while (true) {
            if (h.cur[index]) |s| {
                while (s.cursor < s.nwords) : (s.cursor += 1) {
                    const w = s.free[s.cursor];
                    if (w == 0) continue;
                    s.free[s.cursor] = w & (w - 1);
                    const bit = s.cursor * 64 + @ctz(w);
                    return @ptrFromInt(s.base + bit * s.size);
                }
                h.cur[index] = null;
            }
            if (h.partial[index]) |p| {
                h.partial[index] = p.next;
                p.next = null;
                h.cur[index] = p;
                continue;
            }
            h.cur[index] = h.newPage(index) orelse return null;
        }
    }

    fn stressTick(h: *Heap) void {
        if (h.stressDue()) collect(h);
    }

    /// Counts one stress event. True when a collection is due.
    pub fn stressDue(h: *Heap) bool {
        if (h.stress_left > 1) {
            h.stress_left -= 1;
            return false;
        }
        // A large heap makes a collection slow, so the gap grows with the
        // heap: one more step for each 16 MiB.
        h.stress_left = h.stress * @as(u32, @intCast(@min(1 + (h.bytes >> 24), 1 << 16)));
        return true;
    }

    /// `find` through `find_cache`.
    fn findCached(h: *Heap, addr: usize) ?*Span {
        const c = addr >> chunk_shift;
        const e = &h.find_cache[c & (find_slots - 1)];
        if (e.gen == h.find_gen and e.chunk == c) return e.span;
        const s = h.find(addr) orelse return null;
        e.* = .{ .chunk = c, .span = s, .gen = h.find_gen };
        return s;
    }

    /// A block holds at least the bytes of `memory`, so a shrink needs no
    /// lookup. A growth finds the span of the block through a cache: a
    /// formatted string (`allocPrint`) and a list that grows ask for each
    /// step, and a search of the sorted spans for each ask cost a fifth of
    /// the time of AWFY Queens (ztcl#2469).
    fn resize(ctx: *anyopaque, memory: []u8, _: Alignment, new_len: usize, _: usize) bool {
        const h: *Heap = @ptrCast(@alignCast(ctx));
        if (new_len <= memory.len) return true;
        const s = h.findCached(@intFromPtr(memory.ptr)) orelse return false;
        if (new_len <= (if (s.large) s.len else s.size)) return true;
        return h.growLarge(s, @intFromPtr(memory.ptr), new_len);
    }

    /// Makes the large block at `addr` hold `new_len` bytes at the same
    /// address: its mapping of the page pool has the addresses after it.
    /// A long string of `append` grows so with no copy (ztcl#1641).
    fn growLarge(h: *Heap, s: *Span, addr: usize, new_len: usize) bool {
        if (!s.large or !s.pooled or addr != s.base) return false;
        const size = std.mem.alignForward(usize, new_len, 16);
        const old_pages = std.mem.alignForward(usize, s.len, pagepool.page);
        const new_pages = std.mem.alignForward(usize, size, pagepool.page);
        const c = h.charge.?;
        if (!c.func(c.ctx, size - s.len, true)) return false;
        if (new_pages > old_pages and !h.pool.?.grow(@ptrFromInt(s.base), old_pages, new_pages)) {
            _ = c.func(c.ctx, size - s.len, false);
            return false;
        }
        h.bytes += size - s.len;
        h.chargeOwner(s.owner, size - s.len);
        h.stats.peak_bytes = @max(h.stats.peak_bytes, h.bytes);
        s.len = size;
        s.size = @intCast(@min(size, std.math.maxInt(u32)));
        h.hi = @max(h.hi, s.base + size);
        return true;
    }

    fn remap(ctx: *anyopaque, memory: []u8, alignment: Alignment, new_len: usize, ra: usize) ?[*]u8 {
        return if (resize(ctx, memory, alignment, new_len, ra)) memory.ptr else null;
    }

    fn free(_: *anyopaque, _: []u8, _: Alignment, _: usize) void {}

    fn freeNow(ctx: *anyopaque, memory: []u8, _: Alignment, _: usize) void {
        const h: *Heap = @ptrCast(@alignCast(ctx));
        if (memory.len == 0) return;
        const s = h.find(@intFromPtr(memory.ptr)) orelse return;
        if (s.large) {
            if (@intFromPtr(memory.ptr) != s.base) return;
            _ = h.spans.orderedRemove(h.lowerBound(s.base));
            h.last = null;
            h.bytes -= s.len;
            Owner.credit(s.owner, s.len);
            h.freeSpan(s);
            return;
        }
        const i = (@intFromPtr(memory.ptr) - s.base) / s.size;
        if (fill_dead) @memset(@as([*]u8, @ptrFromInt(s.base + i * s.size))[0..s.size], dead_byte);
        const w = i >> 6;
        s.free[w] |= @as(u64, 1) << @intCast(i & 63);
        if (w < s.cursor) s.cursor = @intCast(w);
    }
};

// ---- The mark and the sweep ----

/// The state of one thread of a mark: the span of its last hit, its work
/// list, and the allocator of the list. The mark on the thread of the
/// interpreter uses the fields of the heap (`marker`). A thread of a
/// parallel mark (`par`) has its own, and `shared` for the work that the
/// other threads can steal.
const Marker = struct {
    h: *Heap,
    last: ?*Span,
    work: *std.ArrayList(Heap.Range),
    gpa: Allocator,
    ok: bool = true,
    shared: ?*par.Shared = null,
};

fn marker(h: *Heap) Marker {
    return .{ .h = h, .last = h.last, .work = &h.work, .gpa = h.backing };
}

fn sync(h: *Heap, m: Marker) void {
    h.last = m.last;
    if (!m.ok) {
        if (h.mark_ok) h.mark_fails +%= 1;
        h.mark_ok = false;
    }
}

/// Marks the block that holds the word `w`, when the word is an address
/// of a live block. The block goes on the work list, unless it holds no
/// pointer.
pub fn markWord(h: *Heap, w: usize) void {
    if (w < h.lo or w >= h.hi) return;
    var m = marker(h);
    markHit(false, &m, w);
    sync(h, m);
}

/// `markWord` for a word inside the bounds of the heap.
inline fn markHit(comptime parallel: bool, m: *Marker, w: usize) void {
    // Pointers cluster, so the span of the last hit often serves.
    const s = if (m.last) |l| (if (w -% l.base < l.len) l else m.h.lookup(w)) else m.h.lookup(w);
    const sp = s orelse return;
    m.last = sp;
    markIn(parallel, m, sp, w);
}

/// `markHit` for a word that is next to a pointer: the word before or
/// after it. Such a word never keeps a coroutine stack. The stacks lie
/// side by side in the heap, and a word near the top or the start of one
/// stack would keep its neighbor, so a row of ended stacks stayed
/// together (ztcl#2412). Only an exact pointer keeps a stack.
inline fn markNear(comptime parallel: bool, m: *Marker, w: usize) void {
    const s = if (m.last) |l| (if (w -% l.base < l.len) l else m.h.lookup(w)) else m.h.lookup(w);
    const sp = s orelse return;
    if (sp.large and sp.len == coro_stack_bytes) return;
    m.last = sp;
    markIn(parallel, m, sp, w);
}

/// Sets the mark bit of the block of `w` in `s`, and puts the block on
/// the work list when it holds pointers. In a parallel mark the bit goes
/// in with an atomic OR, so of two threads that reach one block, only the
/// one that set the bit scans it.
inline fn markIn(comptime parallel: bool, m: *Marker, s: *Span, w: usize) void {
    var idx: usize = 0;
    if (!s.large) {
        idx = s.blockAt(w - s.base);
        if (idx >= s.count) return;
    }
    const word = idx >> 6;
    const bit = @as(u64, 1) << @intCast(idx & 63);
    if (s.free[word] & bit != 0) return;
    if (parallel) {
        // Most hits find the bit set. A plain load first keeps those off
        // the atomic OR, which pulls the cache line away from the other threads:
        // with the OR alone, the mark of the live benchmark took 4 times as
        // long on 4 threads as on one.
        if (@atomicLoad(u64, &s.mark[word], .monotonic) & bit != 0) return;
        if (@atomicRmw(u64, &s.mark[word], .Or, bit, .monotonic) & bit != 0) return;
    } else {
        if (s.mark[word] & bit != 0) return;
        s.mark[word] |= bit;
    }
    if (s.noscan) return;
    const start = if (s.large) s.base else s.base + idx * s.size;
    const is_stack = s.large and s.len == coro_stack_bytes;
    const vals: Heap.Range.Vals = if (s.vals[word] & bit == 0)
        (if (s.vhead[word] & bit != 0) .cell else .none)
    else if (s.vhead[word] & bit != 0) .head else .items;
    push(parallel, m, .{ .ptr = start, .len = if (s.large) s.len else s.size, .stack = is_stack, .vals = vals });
}

/// Puts a range on the work list of `m`. In a parallel mark a large range
/// goes as pieces of `par.chunk` bytes, so other threads can scan parts of
/// one large list, and a long list gives half of its ranges to the others.
fn push(comptime parallel: bool, m: *Marker, r: Heap.Range) void {
    if (parallel and r.len > par.chunk) {
        const chunk = r.step(par.chunk);
        var at: usize = 0;
        while (at < r.len) : (at += chunk) {
            m.work.append(m.gpa, r.piece(at, chunk)) catch {
                m.ok = false;
                return;
            };
        }
    } else {
        m.work.append(m.gpa, r) catch {
            m.ok = false;
            return;
        };
    }
    if (parallel and m.work.items.len >= par.share_at) m.shared.?.share(m);
}

fn scanRange(comptime parallel: bool, m: *Marker, r: Heap.Range) void {
    if (r.stack) {
        scanStack(parallel, m, r.ptr, r.len);
    } else if (r.vals == .cell) {
        scanCell(parallel, m, r.ptr, r.len);
    } else if (r.vals != .none) {
        scanValues(parallel, m, r.ptr, r.len, r.vals == .head);
    } else scan(parallel, m, r.ptr, r.len);
}

/// The scan of a variable cell (`cell_size`): the address of its value
/// or of its link, by its tag, and the word of `cell_next`.
fn scanCell(comptime parallel: bool, m: *Marker, ptr: usize, len: usize) void {
    if (len < cell_size) return scan(parallel, m, ptr, len);
    const lo = m.h.lo;
    const span = m.h.hi -% lo;
    const tag = @as(*const u8, @ptrFromInt(ptr + cell_tag)).*;
    var has = false;
    if (tag < 64 and (cell_value_tags >> @intCast(tag)) & 1 != 0) {
        const t = @as(*const u8, @ptrFromInt(ptr + record_tag)).*;
        has = !(t < 64 and (plain_tags >> @intCast(t)) & 1 != 0);
    } else if (tag < 64 and (cell_ptr_tags >> @intCast(tag)) & 1 != 0) has = true;
    if (has) {
        const w = @as(*const usize, @ptrFromInt(ptr)).*;
        if (w -% lo < span) markHit(parallel, m, w);
    }
    const n = @as(*const usize, @ptrFromInt(ptr + cell_next)).*;
    if (n -% lo < span) markHit(parallel, m, n);
}

/// The scan of a block of values (`record_size`): the head word by word,
/// then the first word of each record whose tag can have an address.
fn scanValues(comptime parallel: bool, m: *Marker, ptr: usize, len: usize, head: bool) void {
    var p = ptr;
    const end = ptr +| len;
    if (head) {
        const n = @min(values_head, len);
        scan(parallel, m, ptr, n);
        p += n;
    }
    const lo = m.h.lo;
    const span = m.h.hi -% lo;
    while (p + record_size <= end) : (p += record_size) {
        const tag = @as(*const u8, @ptrFromInt(p + record_tag)).*;
        if (tag < 64 and (plain_tags >> @intCast(tag)) & 1 != 0) continue;
        const w = @as(*const usize, @ptrFromInt(p)).*;
        if (w -% lo < span) markHit(parallel, m, w);
    }
}

/// True when the block of `addr` has its mark bit. An address outside
/// the heap counts as marked: such memory does not go away.
/// True when the block of `addr` is free in its span, or when no span
/// holds `addr`. A large span is live while it is in the heap. Tests
/// read it to see the result of a sweep with no read of freed bytes.
pub fn isFree(h: *const Heap, addr: usize) bool {
    if (addr < h.lo or addr >= h.hi) return true;
    const s = h.lookup(addr) orelse return true;
    if (s.large) return false;
    const idx = s.blockAt(addr - s.base);
    if (idx >= s.count) return true;
    return s.free[idx >> 6] >> @intCast(idx & 63) & 1 != 0;
}

pub fn isMarked(h: *const Heap, addr: usize) bool {
    if (addr < h.lo or addr >= h.hi) return true;
    const s = h.lookup(addr) orelse return true;
    var idx: usize = 0;
    if (!s.large) {
        idx = s.blockAt(addr - s.base);
        if (idx >= s.count) return true;
    }
    return s.mark[idx >> 6] >> @intCast(idx & 63) & 1 != 0;
}

/// The bytes of a coroutine stack. A block of this size is scanned as a
/// native stack. A list of the same size gets a wider margin, and that
/// is safe. A test checks this number against `coro.zig`.
pub const coro_stack_bytes: usize = if (builtin.mode == .debug) 16 << 20 else 1 << 20;
/// The bytes that a native pointer can be before the start of its block.
/// A stack word also marks the block that holds the address 64 bytes
/// higher: a pointer at most 64 bytes below the start of a block keeps it
/// only if that address falls in the block. This is not a full range scan.
const stack_margin: usize = 64;

/// Reads each aligned word of a native stack as a possible pointer, with
/// the margin for a pointer just outside a block.
pub fn markStack(h: *Heap, ptr: usize, len: usize) void {
    var m = marker(h);
    scanStack(false, &m, ptr, len);
    sync(h, m);
    drain(h);
}

fn scanStack(comptime parallel: bool, m: *Marker, ptr: usize, len: usize) void {
    const first = std.mem.alignForward(usize, ptr, @sizeOf(usize));
    const end = ptr +| len;
    if (end < first + @sizeOf(usize)) return;
    const lo = m.h.lo;
    const span = m.h.hi -% lo;
    var p = first;
    while (p + @sizeOf(usize) <= end) : (p += @sizeOf(usize)) {
        const w = @as(*const usize, @ptrFromInt(p)).*;
        if (w -% lo < span) markHit(parallel, m, w);
        inline for (.{ w -% 1, w +% stack_margin }) |x| {
            if (x -% lo < span) markNear(parallel, m, x);
        }
    }
}

/// Reads each aligned word of the range as a possible pointer and marks
/// what the words reach.
pub fn markRange(h: *Heap, ptr: usize, len: usize) void {
    var m = marker(h);
    scan(false, &m, ptr, len);
    sync(h, m);
    drain(h);
}

fn scan(comptime parallel: bool, m: *Marker, ptr: usize, len: usize) void {
    const first = std.mem.alignForward(usize, ptr, @sizeOf(usize));
    const end = ptr +| len;
    if (end < first + @sizeOf(usize)) return;
    // Most words are not addresses of the heap, so the bound check is
    // inline and the lookup is a call.
    const lo = m.h.lo;
    const span = m.h.hi -% lo;
    var p = first;
    while (p + @sizeOf(usize) <= end) : (p += @sizeOf(usize)) {
        const w = @as(*const usize, @ptrFromInt(p)).*;
        if (w -% lo < span) markHit(parallel, m, w);
    }
}

/// Scans each range of the work list. When a range is large or the list
/// is long, the rest of the work goes to the threads of `par`, if the
/// pool is free.
fn drain(h: *Heap) void {
    var m = marker(h);
    // The stress mode runs each mark on the threads, so its tests cover
    // the parallel mark.
    const stress = h.stress != 0;
    // A target with no threads (`par.enabled`) compiles no part of the
    // parallel mark.
    var try_par = (comptime par.enabled) and h.mark_threads > 0 and (stress or h.live_bytes >= h.par_min_live) and par.ready.load(.acquire);
    if (comptime !par.enabled) _ = &try_par;
    while (m.work.pop()) |r| {
        if (comptime par.enabled) {
            if (try_par and (stress or r.len >= par.min_range or m.work.items.len >= par.min_items)) {
                m.work.appendAssumeCapacity(r);
                sync(h, m);
                if (par.drain(h)) {
                    h.par_marks += 1;
                    m = marker(h);
                    continue;
                }
                // The pool serves another heap: this mark goes on alone.
                try_par = false;
                m = marker(h);
                continue;
            }
        }
        scanRange(false, &m, r);
    }
    sync(h, m);
}

/// The parallel mark: a pool of threads of the process that scan the work
/// of one heap with the thread of its interpreter. Each thread has its
/// own work list. A thread with `share_at` ranges or more gives half of
/// them to the shared queue, and a thread with none steals from it.
///
/// One word (`Shared.state`) holds the count of threads in the mark, the
/// count of those that wait, a bit for the end, and the number of the
/// mark. The mark ends when each thread in it waits: a thread waits only
/// when its list is empty and the queue was empty, and only a thread that
/// does not wait can give ranges to the queue, so no range is left. A
/// worker that wakes after the end does not join, so the thread of the
/// interpreter does not wait for a worker that is slow to wake. A thread
/// of an older mark finds another number in the word, and leaves.
///
/// A mark bit goes in with an atomic OR (`markIn`), so each block is
/// scanned once. The set of marked blocks is the set that the roots reach,
/// in any order of the scans, so a parallel mark keeps the blocks that a
/// mark on one thread keeps.
const par = struct {
    pub const enabled = !builtin.single_threaded and !builtin.cpu.arch.isWasm();
    /// The most threads of the pool, with no thread of an interpreter.
    const max_workers = 7;
    /// A range of this many bytes, or a list of this many ranges, starts a
    /// parallel mark, once the threads run (`ready`).
    pub const min_range: usize = 256 * 1024;
    pub const min_items: usize = 64;
    /// The bytes of the pieces of a large range.
    pub const chunk: usize = 64 * 1024;
    /// The length of a work list that gives half of it.
    pub const share_at: usize = 64;

    const ga = std.heap.smp_allocator;

    // The fields of `Shared.state`.
    const one_idle: u64 = 1;
    const one_joined: u64 = 1 << 16;
    const done_bit: u64 = 1 << 32;
    const gen_shift = 33;

    fn idleOf(s: u64) u64 {
        return s & 0xffff;
    }
    fn joinedOf(s: u64) u64 {
        return s >> 16 & 0xffff;
    }
    fn genOf(s: u64) u64 {
        return s >> gen_shift;
    }

    pub const Shared = struct {
        h: *Heap = undefined,
        /// The threads that can join the mark, with the thread of the
        /// interpreter.
        n: u32 = 1,
        lock: std.atomic.Mutex = .unlocked,
        queue: std.ArrayList(Heap.Range) = .empty,
        /// The count of ranges of `queue`, read with no lock.
        queued: std.atomic.Value(usize) = .init(0),
        ok: std.atomic.Value(bool) = .init(true),
        state: std.atomic.Value(u64) = .init(0),
        /// A new value tells the threads that wait in `run` that the queue
        /// has ranges or that the mark is over. `sleepers` counts the
        /// threads that wait on it, so a signal with none makes no call.
        wake: std.atomic.Value(u32) = .init(0),
        sleepers: std.atomic.Value(u32) = .init(0),

        /// Takes the lock: a short spin, then a yield, so a thread does
        /// not use a processor while the holder waits for one (#1852).
        fn grab(sh: *Shared) void {
            var spins: u32 = 0;
            while (!sh.lock.tryLock()) {
                spins += 1;
                if (spins < 64) std.atomic.spinLoopHint() else std.Thread.yield() catch {};
            }
        }

        /// Wakes the threads that wait in `run`.
        fn signal(sh: *Shared) void {
            _ = sh.wake.fetchAdd(1, .seq_cst);
            if (sh.sleepers.load(.seq_cst) > 0) io().futexWake(u32, &sh.wake.raw, std.math.maxInt(u32));
        }

        /// Moves the older half of the ranges of `m` to the queue, when the
        /// queue is short.
        pub fn share(sh: *Shared, m: *Marker) void {
            if (sh.queued.load(.monotonic) >= share_at * sh.n) return;
            const half = m.work.items.len / 2;
            sh.grab();
            defer sh.lock.unlock();
            sh.queue.appendSlice(ga, m.work.items[0..half]) catch return;
            sh.queued.store(sh.queue.items.len, .release);
            sh.signal();
            const rest = m.work.items.len - half;
            std.mem.copyForwards(Heap.Range, m.work.items[0..rest], m.work.items[half..]);
            m.work.items.len = rest;
        }

        /// Moves a share of the ranges of the queue to `m`, at most
        /// `share_at / 2`. False with none.
        fn steal(sh: *Shared, m: *Marker) bool {
            if (sh.queued.load(.acquire) == 0) return false;
            sh.grab();
            defer sh.lock.unlock();
            // A share for each thread, so one thread does not get all the work
            // of a mark that starts with few ranges.
            const len = sh.queue.items.len;
            if (len == 0) return false;
            const n = std.math.clamp(len / sh.n, 1, share_at / 2);
            const from = sh.queue.items.len - n;
            m.work.appendSlice(m.gpa, sh.queue.items[from..]) catch {
                // The mark fails, and the sweep frees no block: the queue
                // goes, so no thread waits on ranges that none can steal.
                m.ok = false;
                sh.ok.store(false, .release);
                sh.queue.items.len = 0;
                sh.queued.store(0, .release);
                return false;
            };
            sh.queue.items.len = from;
            sh.queued.store(from, .release);
            return true;
        }

        /// Adds this thread to mark `gen`. False when that mark is over.
        fn join(sh: *Shared, gen: u64) bool {
            var s = sh.state.load(.acquire);
            while (true) {
                if (genOf(s) != gen or s & done_bit != 0) return false;
                s = sh.state.cmpxchgWeak(s, s + one_joined, .acq_rel, .acquire) orelse return true;
            }
        }
    };

    /// One heap at a time uses the pool, so one `Shared` serves.
    var shared: Shared = .{};
    var busy: std.atomic.Value(bool) = .init(false);
    var start_lock: std.atomic.Mutex = .unlocked;
    var started = false;
    var nworkers: u32 = 0;
    /// True once `start` has made its threads.
    pub var ready: std.atomic.Value(bool) = .init(false);
    /// A new value wakes the workers for a mark.
    var epoch: std.atomic.Value(u32) = .init(0);

    fn io() std.Io {
        return @import("procio.zig").io();
    }

    fn start(count: u32) void {
        while (!start_lock.tryLock()) std.Thread.yield() catch {};
        defer start_lock.unlock();
        if (started) return;
        started = true;
        const cpus: u32 = @intCast(std.Thread.getCpuCount() catch 1);
        const n = @min(count, @min(max_workers, cpus -| 1));
        for (0..n) |_| {
            // The worker gets the epoch of now: a mark that comes after the
            // spawn has a later one, so the worker does not miss it.
            const t = std.Thread.spawn(.{ .stack_size = 1024 * 1024 }, workerMain, .{epoch.load(.acquire)}) catch break;
            t.detach();
            nworkers += 1;
        }
        ready.store(nworkers > 0, .release);
    }

    fn workerMain(first: u32) void {
        var seen = first;
        while (true) {
            const now = epoch.load(.acquire);
            if (now == seen) {
                io().futexWaitTimeout(u32, &epoch.raw, seen, .{ .duration = .{ .raw = .fromNanoseconds(std.time.ns_per_s), .clock = .awake } }) catch {};
                continue;
            }
            seen = now;
            const sh = &shared;
            const gen = genOf(sh.state.load(.acquire));
            if (sh.join(gen)) run(sh, gen);
        }
    }

    /// Scans the work of `h` on the threads of the pool and this thread.
    /// False when the pool has no thread or serves another heap.
    fn drain(h: *Heap) bool {
        if (nworkers == 0) return false;
        if (busy.cmpxchgStrong(false, true, .acquire, .monotonic) != null) return false;
        defer busy.store(false, .release);
        const sh = &shared;
        {
            sh.grab();
            defer sh.lock.unlock();
            sh.queue.clearRetainingCapacity();
            // The mark on one thread puts a large block on its list whole:
            // it goes to the queue in pieces, for each thread to steal some.
            for (h.work.items) |r| {
                const c = r.step(chunk);
                var at: usize = 0;
                while (at < r.len) : (at += c) {
                    sh.queue.append(ga, r.piece(at, c)) catch return false;
                }
            }
            sh.queued.store(sh.queue.items.len, .release);
        }
        h.work.clearRetainingCapacity();
        sh.h = h;
        sh.n = nworkers + 1;
        sh.ok.store(true, .monotonic);
        // This thread is the first in the mark.
        const gen = genOf(sh.state.load(.monotonic)) + 1;
        sh.state.store(gen << gen_shift | one_joined, .release);
        _ = epoch.fetchAdd(1, .release);
        io().futexWake(u32, &epoch.raw, std.math.maxInt(u32));
        run(sh, gen);
        if (!sh.ok.load(.acquire)) h.mark_ok = false;
        return true;
    }

    /// One thread of mark `gen`: its own ranges, then ranges of the queue,
    /// until each thread in the mark waits.
    fn run(sh: *Shared, gen: u64) void {
        var list: std.ArrayList(Heap.Range) = .empty;
        defer list.deinit(ga);
        var m: Marker = .{ .h = sh.h, .last = null, .work = &list, .gpa = ga, .shared = sh };
        outer: while (true) {
            while (list.pop()) |r| scanRange(true, &m, r);
            if (sh.steal(&m)) continue;
            if (!m.ok) sh.ok.store(false, .release);
            // A thread that does not wait is in the mark of now, so this
            // add needs no check of the number.
            _ = sh.state.fetchAdd(one_idle, .acq_rel);
            var s = sh.state.load(.acquire);
            var spins: u32 = 0;
            while (true) {
                if (genOf(s) != gen or s & done_bit != 0) return;
                if (sh.queued.load(.acquire) > 0) {
                    s = sh.state.cmpxchgWeak(s, s - one_idle, .acq_rel, .acquire) orelse continue :outer;
                    continue;
                }
                if (idleOf(s) == joinedOf(s)) {
                    s = sh.state.cmpxchgWeak(s, s | done_bit, .acq_rel, .acquire) orelse {
                        sh.signal();
                        return;
                    };
                    continue;
                }
                // A short spin, a few yields, then a wait on `wake`: on a
                // host with more runnable threads than processors, a thread
                // with work can wait long for a processor, and a loop of
                // yields used the CPU time of a whole mark (#1852).
                spins += 1;
                if (spins < 64) {
                    std.atomic.spinLoopHint();
                } else if (spins < 80) {
                    std.Thread.yield() catch {};
                } else {
                    const seen = sh.wake.load(.seq_cst);
                    _ = sh.sleepers.fetchAdd(1, .seq_cst);
                    s = sh.state.load(.seq_cst);
                    const idle = genOf(s) == gen and s & done_bit == 0 and sh.queued.load(.seq_cst) == 0 and idleOf(s) != joinedOf(s);
                    if (idle) io().futexWaitTimeout(u32, &sh.wake.raw, seen, .{ .duration = .{ .raw = .fromNanoseconds(std.time.ns_per_ms), .clock = .awake } }) catch {};
                    _ = sh.sleepers.fetchSub(1, .seq_cst);
                }
                s = sh.state.load(.acquire);
            }
        }
    }
};

/// Runs a collection. The roots come from `roots_fn`. The sweep frees
/// each block that no root reached. A failed mark frees no block.
pub fn collect(h: *Heap) void {
    collectOnce(h);
    // The threads of the parallel mark start after the first collection
    // that finds a large heap, so no pause pays for them.
    if (comptime par.enabled) if (h.mark_threads > 0 and (h.stress != 0 or h.live_bytes >= h.par_min_live)) par.start(h.mark_threads);
}

fn collectOnce(h: *Heap) void {
    const roots = h.roots_fn orelse return;
    const t0 = clock();
    defer {
        const t2 = clock();
        h.stats.gc_ns += t2 -| t0;
        h.stats.pause(t2 -| t0);
    }
    h.mark_ok = true;
    h.work.clearRetainingCapacity();
    h.buildTable();
    defer h.table_on = false;
    if (!roots(h.roots_ctx, h)) {
        // A mark that stopped early leaves mark bits.
        h.mark_ok = false;
        h.mark_fails +%= 1;
        h.work.clearRetainingCapacity();
        for (h.spans.items) |s| @memset(s.mark, 0);
        return;
    }
    drain(h);
    h.work.clearRetainingCapacity();
    if (h.mark_ok) h.collections += 1;
    const t1 = clock();
    h.stats.mark_ns += t1 -| t0;
    sweep(h);
    h.stats.sweep_ns += clock() -| t1;
}

/// Marks each block that `roots` reaches and calls `visit` while the
/// mark bits are set, with no sweep: no block is freed, and the mark bits
/// are clear at the end. A mark that stops early calls no `visit`. The
/// GPU allocator of `ztcl::tensor` uses it inside a command, where a
/// precise build cannot sweep (`tensor/gpu.zig`).
pub fn markOnly(h: *Heap, ctx: *anyopaque, roots: *const fn (*anyopaque, *Heap) bool, visit: *const fn (*anyopaque, *Heap) void) void {
    const ok_before = h.mark_ok;
    defer h.mark_ok = ok_before;
    h.mark_ok = true;
    h.work.clearRetainingCapacity();
    h.buildTable();
    defer h.table_on = false;
    defer {
        h.work.clearRetainingCapacity();
        for (h.spans.items) |s| @memset(s.mark, 0);
    }
    if (!roots(ctx, h)) return;
    drain(h);
    if (h.mark_ok) visit(ctx, h);
}

fn clock() u64 {
    return @import("meter.zig").monoNs();
}

fn sweep(h: *Heap) void {
    if (!h.mark_ok) {
        for (h.spans.items) |s| @memset(s.mark, 0);
        return;
    }
    h.cur = @splat(null);
    h.partial = @splat(null);
    h.clearOwners();
    h.last = null;
    h.counts = @splat(.{});
    h.hints = @splat(.{});
    h.bytes_of = @splat(.{});
    h.graphemes = @splat(.{});
    // The stress mode poisons in each build, so a suite run in
    // ReleaseFast also shows a use of a freed block.
    const poison = fill_dead or h.stress != 0;
    const before = h.bytes;
    var live_bytes: usize = 0;
    // The live bytes of the large blocks that a scan does not read, such
    // as the elements of a tensor and a long string.
    var live_flat: usize = 0;
    // The bytes of the blocks in use before the sweep: live and dead.
    var used_before: usize = 0;
    var keep: usize = 0;
    const items = h.spans.items;
    for (items) |s| {
        if (s.large) {
            used_before += s.len;
            if (s.mark[0] == 0) {
                if (poison) @memset(@as([*]u8, @ptrFromInt(s.base))[0..s.len], dead_byte);
                h.bytes -= s.len;
                Owner.credit(s.owner, s.len);
                h.freeLarge(s, poison);
                continue;
            }
            s.mark[0] = 0;
            s.owner = Heap.liveOwner(s.owner);
            live_bytes += s.len;
            if (s.noscan) live_flat += s.len;
            items[keep] = s;
            keep += 1;
            continue;
        }
        var live: usize = 0;
        var any_free = false;
        for (0..s.nwords) |w| {
            var valid: u64 = ~@as(u64, 0);
            const rest = s.count - w * 64;
            if (rest < 64) valid = (@as(u64, 1) << @intCast(rest)) - 1;
            const m = s.mark[w];
            const new_free = ~m & valid;
            used_before += @as(usize, @popCount(~s.free[w] & valid)) * s.size;
            if (poison) {
                var dead = new_free & ~s.free[w];
                while (dead != 0) : (dead &= dead - 1) {
                    const i = w * 64 + @ctz(dead);
                    @memset(@as([*]u8, @ptrFromInt(s.base + i * s.size))[0..s.size], dead_byte);
                }
            }
            s.free[w] = new_free;
            // A freed block holds values no more.
            s.vals[w] &= m;
            s.vhead[w] &= m;
            s.mark[w] = 0;
            live += @popCount(m);
            if (new_free != 0) any_free = true;
        }
        if (live == 0) {
            h.bytes -= s.len;
            Owner.credit(s.owner, s.len);
            h.freeSpan(s);
            continue;
        }
        live_bytes += live * s.size;
        s.cursor = 0;
        s.owner = Heap.liveOwner(s.owner);
        if (any_free) {
            const index = @as(usize, @intFromBool(s.noscan)) * class_count + s.class;
            const pl = if (s.owner == h.own) &h.partial else &h.listsOf(s.owner).partial;
            s.next = pl[index];
            pl[index] = s;
        }
        items[keep] = s;
        keep += 1;
    }
    h.spans.shrinkRetainingCapacity(keep);
    h.freeOwners(false);
    // A collection that frees under half of the heap shows a heap that
    // grows with live data. The next one then waits for four times the
    // live bytes, so the mark cost of a growing structure stays low. A
    // large block that no scan reads costs the mark one bit, so it adds
    // a quarter of its bytes to the room, not one or three times its bytes:
    // a model with 60 MB of tensors does not wait for 120 MB of garbage.
    const grew = live_bytes * 2 > before;
    const scanned = live_bytes - live_flat;
    h.live_bytes = live_bytes;
    h.stats.allocated += used_before -| h.alloc_base;
    h.stats.freed += used_before -| live_bytes;
    h.alloc_base = live_bytes;
    h.threshold = @max(min_threshold, ((if (grew) @as(usize, 4) else 2) *| scanned) +| live_flat +| live_flat / 4);
    if (h.max_threshold != 0) h.threshold = @min(h.threshold, @max(h.max_threshold, live_bytes +| live_bytes / 2));
    // The free pages above what the heap fills before its next collection
    // go back to the system.
    if (h.pool) |*p| _ = p.trim(h.keepFree());
    // The bounds may be wider than the spans. That is safe.
}

test "each size class serves its block size" {
    var h = Heap.init(std.testing.allocator);
    defer h.deinit();
    const a = h.allocator();
    for (class_size, 0..) |size, c| {
        try std.testing.expectEqual(c, classOf(size));
        try std.testing.expectEqual(c, classOf(size - 15 + 0 * c));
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
    collect(&h);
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
    collect(&h);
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
    collect(&h);
    // The dead block is kept and is not charged.
    try std.testing.expectEqual(@as(usize, 0), charge.used);
    // A block of the same size is the kept block, charged again. A build
    // with safety checks fills a dead block and gives it back to the pool
    // (freeLarge), so only the charge is the same there, and the address
    // is the one of a new mapping: on arm64 Linux it differs.
    const again = try a.alloc(u8, 2 << 20);
    if (!fill_dead) try std.testing.expectEqual(first.ptr, again.ptr);
    try std.testing.expectEqual(@as(usize, 2 << 20), charge.used);
    try std.testing.expectEqual(h.bytes, charge.used);
    collect(&h);
    // A charge that fails leaves the block in the list.
    charge.limit = 0;
    try std.testing.expectError(error.OutOfMemory, a.alloc(u8, 2 << 20));
    charge.limit = std.math.maxInt(usize);
    const last = try a.alloc(u8, 2 << 20);
    if (!fill_dead) try std.testing.expectEqual(first.ptr, last.ptr);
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
    collect(&h);
    const again: []usize = @as([*]usize, @ptrCast(@alignCast(a.rawAlloc(n * @sizeOf(usize), .of(usize), 0).?)))[0..n];
    if (!fill_dead) try std.testing.expectEqual(first.ptr, again.ptr);
    for (again) |w| try std.testing.expectEqual(@as(usize, 0), w);
    try std.testing.expectEqual(h.bytes, charge.used);
}

test "the reciprocal of each class gives the block of each offset of a page" {
    for (class_size) |size| {
        const r = recipOf(size);
        const s: Span = .{ .base = 0, .len = 0, .size = size, .recip = r, .count = 0, .nwords = 0, .class = 0, .noscan = false, .large = false, .free = &.{}, .mark = &.{} };
        const page = @max(pageBytes(size, 0), pageBytes(size, small_heap));
        try std.testing.expect(page <= 1 << 16);
        for (0..page) |off| try std.testing.expectEqual(off / size, s.blockAt(off));
    }
}

var test_root: usize = 0;

fn testRoots(_: *anyopaque, h: *Heap) bool {
    markRange(h, @intFromPtr(&test_root), @sizeOf(usize));
    return true;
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
    collect(&h);
    // The same slots again: the old words of `x` name `y2`.
    const y2 = try a.alloc(usize, 4);
    const z: [*]usize = @ptrCast(@alignCast(Heap.allocFill(a, 64, .of(usize), 16).?));
    if (!fill_dead) try std.testing.expectEqual(x, z);
    z[0] = 0;
    z[1] = 0;
    for (z[2..8]) |w| try std.testing.expectEqual(@as(usize, 0), w);
    test_root = @intFromPtr(z);
    collect(&h);
    // Only `z` lives: no old word kept `y2`.
    try std.testing.expect(!isFree(&h, @intFromPtr(z)));
    try std.testing.expect(isFree(&h, @intFromPtr(y2.ptr)));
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
        collect(&h);
        collect(&h);
        try std.testing.expect(h.mark_ok);
        try std.testing.expectEqual(threads > 0, h.par_marks > 0);
        // Each block of the graph is live, with its data, and the garbage
        // is gone: the array, 2 blocks for each slot.
        for (arr, 0..) |p, i| {
            const b: [*]const usize = @ptrFromInt(p);
            try std.testing.expect(!isFree(&h, p));
            try std.testing.expectEqual(i, b[1]);
            const c: [*]const usize = @ptrFromInt(b[0]);
            try std.testing.expect(!isFree(&h, b[0]));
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
