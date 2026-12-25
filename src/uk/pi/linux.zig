//! One program for Linux on a core of the board, beside TclOS: a static
//! file for `aarch64-linux-musl`, such as `tile57`, as it is.
//!
//! The program runs at EL0 on core 2, with page tables of its own. It sees
//! its memory from `base`, and an access to anything else is a fault. A
//! fault ends the program with a message, and the other cores go on. The
//! core helps to draw the frames again when the program ends.
//!
//! The program asks its kernel with `svc 0`, and `call` answers. It has one
//! thread, memory, a clock, the files of `Job.files`, and one output file.
//! What it writes to the standard output and the standard error comes back
//! as `Job.said`. There is no other file, no network, and no second program.
//!
//!     var job: linux.Job = .{ .elf = elf, .args = &.{ "tile57", "version" } };
//!     try linux.start(&job);
//!     while (!job.done()) {}
//!     defer job.free();
//!
//! Core 0 owns the job until `start` and after `done`.
//!
//! A program that never asks and never ends keeps its core: no interrupt
//! stops it. The other cores do not wait for it, but a new kernel over the
//! Wi-Fi does, for the time of `chain.zig`.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const elf = std.elf;
const mmu = @import("../a64/mmu.zig");
const timer = @import("../a64/timer.zig");
const heap = @import("../heap.zig");
const smp = @import("smp.zig");
const E = std.os.linux.E;
const Sys = std.os.linux.syscalls.Arm64;

/// The core that runs the program.
pub const core = 2;
/// Where the memory of the program begins: entry 2 of the level 1 table. The
/// file must be linked for an address in the first 1 GB from here.
pub const base = 0x8000_0000;
const page = 4096;
const block = mmu.block2m;
const stack_size = 16 << 20;
/// The top of the stack, in a part of its own. Below it nothing is mapped, so
/// a stack that is full is a fault.
const stack_top = base + (1 << 30);

pub const File = struct { name: []const u8, data: []const u8 };

pub const Job = struct {
    elf: []const u8,
    args: []const []const u8,
    /// The files that the program can read. The program and its files stay as
    /// they are until `done`, as it reads them in place.
    files: []const File = &.{},
    /// The name of the file that the program can write, and what it wrote
    out_name: []const u8 = "",
    out: std.ArrayList(u8) = .empty,
    /// The most that the program can write into its file
    out_most: usize = 16 << 20,
    /// The most memory that the program can ask for, with its stack
    memory: usize = 128 << 20,

    /// What the program wrote to its standard output and its standard error
    said: std.ArrayList(u8) = .empty,
    /// The exit code. A program that a fault or a missing answer ended has 255,
    /// and the reason is the last line of `said`.
    code: u8 = 255,
    /// The most memory that the program had, in bytes
    most: usize = 0,
    /// The time of the program, in microseconds
    us: i64 = 0,
    ready: std.atomic.Value(bool) = .init(false),

    pub fn done(j: *const Job) bool {
        return j.ready.load(.acquire);
    }
    pub fn free(j: *Job) void {
        j.out.deinit(heap.allocator);
        j.said.deinit(heap.allocator);
    }
};

/// The job that waits for the core or runs on it
var asked = std.atomic.Value(?*Job).init(null);

/// Gives JOB to the core. One program runs at a time.
pub fn start(job: *Job) error{ Busy, NoCore }!void {
    if (smp.others() < core or smp.owned(core)) return error.NoCore;
    if (asked.cmpxchgStrong(null, job, .acq_rel, .acquire) != null) return error.Busy;
    smp.wake();
}

/// Runs a job that waits. Core 2 calls it when it has no other work.
pub fn step() void {
    const job = asked.load(.acquire) orelse return;
    const t0 = timer.monoNow(null);
    run(job) catch |e| tell(job, "linux: {s}\n", .{@errorName(e)});
    job.us = timer.monoNow(null) - t0;
    asked.store(null, .release);
    job.ready.store(true, .release);
    smp.wake();
}

/// The most that a program writes to its standard output and standard error
const said_most = 1 << 20;

/// The last line of a job
fn tell(job: *Job, comptime form: []const u8, args: anytype) void {
    job.said.print(heap.allocator, form, args) catch {};
}
/// A line while the program runs. A program can cause it again and again.
fn note(job: *Job, comptime form: []const u8, args: anytype) void {
    if (job.said.items.len < said_most) tell(job, form, args);
}

// ---- The memory ----

var l1: [4]u64 align(4096) = @splat(0);
var l2: [512]u64 align(4096) = @splat(0);
/// Table bits for the memory of TclOS: EL0 can not read, write, or run it.
const no_el0: u64 = 1 << 60 | 1 << 61;
/// Page bits for the memory of the program: EL0 and EL1 read and write, or
/// both only read.
const el0_write: u64 = 1 << 6;
const el0_read: u64 = 3 << 6;
/// The 16 pages of a piece are one block of 64 KB for the TLB.
const joined: u64 = 1 << 52;
/// A bit that the MMU ignores: the piece is of a file and not of the program.
const lent: u64 = 1 << 55;
/// EL1 never runs the memory of the program.
const no_el1: u64 = 1 << 53;
const place: u64 = 0x0000_ffff_ffff_f000;

/// The memory comes in pieces: one on the first use of an address in it.
const piece = 64 << 10;
const each = piece / page;
const Pages = *[each]u64;
const Spare = struct { next: ?*align(piece) Spare };

/// The memory that the app always has beside the program
pub const for_the_app = 32 << 20;

/// The memory of the program, at the addresses of the program. A call only
/// keeps the addresses (`claim`). The memory comes when the program touches
/// them (`need`), in pieces that are cut from blocks of the heap, and `give`
/// keeps a piece for the next use. The full pieces of a file that the program
/// only reads are the memory of the file (`lend`). Only core 2 sees the
/// pages, while `l1` is its table.
const Mem = struct {
    /// The most pages that the program can have, with its stack. A piece
    /// counts whole when the program keeps one page of it.
    limit: usize,
    /// A bit for each page that the program keeps
    taken: []u16,
    /// No page below this one is free.
    low: usize = 0,
    /// The pieces below the stack with pages that the program keeps, without
    /// the lent ones. Each has memory or is owed it, so they are the true
    /// memory of the program.
    held: usize = 0,
    /// The pieces below the stack with pages that the program keeps, and with
    /// no memory yet
    owed: usize = 0,
    /// The blocks of the heap, the tables, and the pieces that no address has
    blocks: [stack_top / block - base / block]?*align(block) [block]u8 = @splat(null),
    count: usize = 0,
    tables: usize = 0,
    spare: ?*align(piece) Spare = null,
    spares: usize = 0,

    /// The pages below the stack, with 2 MB between them where nothing is
    const pages = (stack_top - stack_size - block - base) / page;
    const all = (stack_top - base) / page;

    /// The bits of the pages from FIRST to STOP in piece I
    fn part(first: usize, stop: usize, i: usize) u16 {
        const from = @max(first, i * each) - i * each;
        const to = @min(stop, (i + 1) * each) - i * each;
        return @truncate((@as(u32, 1) << @intCast(to)) - (@as(u32, 1) << @intCast(from)));
    }
    /// The 16 entries of piece I, or null when there is no table for them
    fn entries(m: *Mem, i: usize, make: bool) ?Pages {
        const e = &l2[i * piece / block];
        if (e.* == 0) {
            if (!make) return null;
            const t = heap.allocator.alignedAlloc(u64, .fromByteUnits(page), page / 8) catch return null;
            @memset(t, 0);
            // The MMU sees the zeros before the table.
            asm volatile ("dsb ishst" ::: .{ .memory = true });
            e.* = @intFromPtr(t.ptr) | 0b11;
            m.tables += 1;
        }
        const t: [*]u64 = @ptrFromInt(e.* & place);
        return t[i * each % (page / 8) ..][0..each];
    }
    /// The address of piece I in the memory of TclOS, or null
    fn where(m: *Mem, i: usize) ?struct { at: [*]u8, lent: bool } {
        const e = m.entries(i, false) orelse return null;
        if (e[0] == 0) return null;
        return .{ .at = @ptrFromInt(e[0] & place), .lent = e[0] & lent != 0 };
    }
    fn map(e: Pages, at: usize, bits: u64) void {
        const more = if (at % piece == 0) bits | joined else bits;
        for (e, 0..) |*x, k| x.* = (at + k * page) | mmu.l2Entry(0, block) | 0b10 | no_el1 | more;
        asm volatile ("dsb ishst\n isb" ::: .{ .memory = true });
    }
    /// The TLB forgets the pages from FIRST to STOP, whose entries are 0.
    fn forget(first: usize, stop: usize) void {
        asm volatile ("dsb ishst" ::: .{ .memory = true });
        if (stop - first > 512) {
            asm volatile ("tlbi vmalle1" ::: .{ .memory = true });
        } else for (first..stop) |p| asm volatile ("tlbi vaae1, %[a]"
            :
            : [a] "r" ((base + p * page) >> 12),
            : .{ .memory = true });
        asm volatile ("dsb nsh\n isb" ::: .{ .memory = true });
    }

    /// Gets blocks until N pieces have no address. False when the app would
    /// have too little left.
    fn gather(m: *Mem, n: usize) bool {
        while (m.spares < n) {
            if (heap.left() < block + for_the_app or m.count == m.blocks.len) return false;
            // `alloc` of Zig writes over the memory in a safe build, and so
            // does `free`. Each piece gets its zeros later.
            const b: [*]align(block) u8 = @alignCast(heap.allocator.rawAlloc(block, .fromByteUnits(block), @returnAddress()) orelse return false);
            m.blocks[m.count] = b[0..block];
            m.count += 1;
            var at: usize = block;
            while (at > 0) {
                at -= piece;
                m.keep(@alignCast(b + at));
            }
        }
        return true;
    }
    /// A piece with any bytes in it, after `gather`
    fn new(m: *Mem) [*]align(piece) u8 {
        const s = m.spare.?;
        m.spare = s.next;
        m.spares -= 1;
        return @ptrCast(s);
    }
    fn keep(m: *Mem, at: [*]align(piece) u8) void {
        const s: *align(piece) Spare = @ptrCast(at);
        s.next = m.spare;
        m.spare = s;
        m.spares += 1;
    }
    /// Gives memory to the addresses from AT to STOP. It is full of zeros, as
    /// it can have a secret of TclOS from before. With OVER, the caller writes
    /// over all of them, and a piece that is only theirs needs no zeros.
    fn need(m: *Mem, at: u64, stop: u64, over: bool) bool {
        const first = (at - base) / piece;
        const end = (stop - base + piece - 1) / piece;
        // All of the memory or none: no piece without zeros stays behind.
        var n: usize = 0;
        for (first..end) |i| {
            const e = m.entries(i, true) orelse return m.none(stop - at);
            if (e[0] == 0) n += 1;
        }
        if (!m.gather(n)) return m.none(n * piece);
        for (first..end) |i| {
            const e = m.entries(i, false).?;
            if (e[0] != 0) continue;
            const mem = m.new();
            if (i < pages / each) m.owed -= 1;
            const from = base + i * piece;
            if (!over or at > from or stop < from + piece) @memset(mem[0..piece], 0);
            map(e, @intFromPtr(mem), el0_write);
        }
        return true;
    }
    fn none(m: *const Mem, more: usize) bool {
        note(now.job, "linux: no memory. The program has {d} MB and wants {d} KB more, and {d} MB are free\n", .{ m.count * block >> 20, more >> 10, heap.left() >> 20 });
        return false;
    }
    /// Gives all blocks back to the heap.
    fn free(m: *Mem) void {
        for (&l2) |*e| if (e.* != 0) {
            const t: [*]align(page) u64 = @ptrFromInt(e.* & place);
            e.* = 0;
            heap.allocator.free(t[0 .. page / 8]);
        };
        for (m.blocks[0..m.count]) |b| heap.allocator.rawFree(b.?, .fromByteUnits(block), @returnAddress());
        heap.allocator.free(m.taken);
    }

    /// True when the program can keep the free pages from FIRST to STOP, of
    /// which LENT_N pieces are of a file. The memory for all that it keeps must
    /// be there, also for the pages with no use yet: else NOMEM comes now, and
    /// not a fault later.
    fn room(m: *const Mem, first: usize, stop: usize, lent_n: usize) bool {
        var more: usize = 0;
        for (first / each..(stop + each - 1) / each) |i| {
            if (m.taken[i] == 0) more += 1;
        }
        more -|= lent_n;
        const there = m.spares + (heap.left() -| for_the_app) / block * (block / piece);
        // The limit counts pieces and not pages: one page that the program
        // keeps holds the 64 KB of its piece.
        if (m.owed + more <= there and (m.held + more) * each + stack_size / page <= m.limit) return true;
        return m.none((stop - first) * page);
    }
    /// The first of N free pages. A large part begins with a piece.
    fn find(m: *Mem, n: usize) ?usize {
        while (m.low < pages and m.taken[m.low / each] >> @intCast(m.low % each) & 1 != 0) m.low += 1;
        const step_by: usize = if (n >= each) each else 1;
        var first = std.mem.alignForward(usize, m.low, step_by);
        var p = first;
        while (p < pages) {
            const i = p / each;
            const bits = m.taken[i];
            if (bits == 0) {
                p = (i + 1) * each;
            } else if (bits == 0xffff) {
                p = (i + 1) * each;
                first = p;
            } else if (bits >> @intCast(p % each) & 1 != 0) {
                p += 1;
                first = std.mem.alignForward(usize, p, step_by);
                p = first;
            } else p += 1;
            if (p >= first + n) return if (first + n <= pages) first else null;
        }
        return null;
    }
    fn isFree(m: *const Mem, first: usize, stop: usize) bool {
        if (stop > pages) return false;
        for (first / each..(stop + each - 1) / each) |i| if (m.taken[i] & part(first, stop, i) != 0) return false;
        return true;
    }
    fn keeps(m: *const Mem, first: usize, stop: usize) bool {
        for (first / each..(stop + each - 1) / each) |i| if (~m.taken[i] & part(first, stop, i) != 0) return false;
        return true;
    }
    /// Keeps the pages from FIRST to STOP. The ones that have memory from
    /// before get zeros.
    fn claim(m: *Mem, first: usize, stop: usize) void {
        for (first / each..(stop + each - 1) / each) |i| {
            const mask = part(first, stop, i);
            const more = mask & ~m.taken[i];
            if (m.taken[i] == 0) {
                m.held += 1;
                if (m.where(i) == null) m.owed += 1;
            }
            m.taken[i] |= mask;
            const w = m.where(i) orelse continue;
            for (0..each) |k| if (more >> @intCast(k) & 1 != 0) @memset(w.at[k * page ..][0..page], 0);
        }
    }
    /// Takes the pages from FIRST to STOP back, and keeps the pieces that have
    /// no other page.
    fn give(m: *Mem, first: usize, stop: usize) bool {
        const from = first / each;
        const to = (stop + each - 1) / each;
        // What stays of a lent piece becomes memory of the program.
        for ([_]usize{ from, to - 1 }) |i| if (m.taken[i] & ~part(first, stop, i) != 0) {
            if (!m.own(i)) return false;
        };
        for (from..to) |i| {
            const mask = part(first, stop, i);
            const w = m.where(i);
            const before = m.taken[i];
            m.taken[i] &= ~mask;
            if (before == 0 or m.taken[i] != 0) continue;
            if (w == null or !w.?.lent) m.held -= 1;
            if (w == null) {
                m.owed -= 1;
                continue;
            }
            @memset(m.entries(i, false).?, 0);
            if (!w.?.lent) m.keep(@alignCast(w.?.at));
        }
        forget(first / each * each, to * each);
        m.low = @min(m.low, first);
        return true;
    }
    /// Shows the memory of a file at piece I, which the program keeps and only
    /// reads.
    fn lend(m: *Mem, i: usize, data: []const u8) bool {
        const e = m.entries(i, true) orelse return false;
        if (e[0] != 0) return false;
        map(e, @intFromPtr(data.ptr), el0_read | lent);
        m.owed -= 1;
        m.held -= 1;
        return true;
    }
    /// Makes a lent piece one of the program, with the same bytes.
    fn own(m: *Mem, i: usize) bool {
        const w = m.where(i) orelse return true;
        if (!w.lent) return true;
        if (!m.gather(1)) return m.none(piece);
        const mem = m.new();
        @memcpy(mem[0..piece], w.at[0..piece]);
        const e = m.entries(i, false).?;
        @memset(e, 0);
        forget(i * each, (i + 1) * each);
        map(e, @intFromPtr(mem), el0_write);
        m.held += 1;
        return true;
    }

    /// Free addresses for BYTES, which read as zeros
    fn take(m: *Mem, bytes: usize) ?usize {
        const n = std.math.divCeil(usize, bytes, page) catch return null;
        const first = m.find(n) orelse return null;
        if (!m.room(first, first + n, 0)) return null;
        m.claim(first, first + n);
        return base + first * page;
    }
    /// Free addresses for BYTES that begin with DATA. A full piece of DATA is
    /// not copied when the program only reads it.
    fn takeFile(m: *Mem, bytes: usize, data: []const u8, only_read: bool) ?usize {
        const n = std.math.divCeil(usize, bytes, page) catch return null;
        const some = data[0..@min(data.len, bytes)];
        const whole = if (only_read and @intFromPtr(data.ptr) % page == 0) some.len / piece else 0;
        const first = m.find(n) orelse return null;
        if (!m.room(first, first + n, whole)) return null;
        m.claim(first, first + n);
        const at = base + first * page;
        for (0..whole) |k| if (!m.lend(first / each + k, some[k * piece ..][0..piece])) {
            _ = m.give(first, first + n);
            return null;
        };
        const rest = some[whole * piece ..];
        if (rest.len > 0) {
            const to = m.fill(at + whole * piece, rest.len) orelse {
                _ = m.give(first, first + n);
                return null;
            };
            @memcpy(to, rest);
        }
        return at;
    }
    /// Makes the part at AT, from OLD to N pages. With MOVE, it can get another
    /// address. Its pieces go there with no copy.
    fn grow(m: *Mem, at: u64, old: usize, n: usize, move: bool) ?u64 {
        const first = (at - base) / page;
        if (n <= old) return if (n == old or m.give(first + n, first + old)) at else null;
        if (m.isFree(first + old, first + n)) {
            if (!m.room(first + old, first + n, 0)) return null;
            m.claim(first + old, first + n);
            return at;
        }
        // Else the pieces go to another address with no copy, when each of them
        // is of this part alone.
        const last = (old - 1) / each;
        if (!move or first % each != 0 or m.taken[first / each + last] & ~part(first, first + old, first / each + last) != 0) return null;
        const to = m.find(n) orelse return null;
        if (to % each != 0 or m.taken[to / each + last] != 0) return null;
        // The pieces that move are not new.
        const far = @max(to + old, to + (last + 1) * each);
        if (!m.room(@min(far, to + n), to + n, 0)) return null;
        for (0..last + 1) |k| if (m.entries(to / each + k, true) == null) return null;
        for (0..last + 1) |k| {
            const i = first / each + k;
            const j = to / each + k;
            m.taken[j] = m.taken[i];
            m.taken[i] = 0;
            const e = m.entries(i, false) orelse continue;
            @memcpy(m.entries(j, false).?, e);
            @memset(e, 0);
        }
        forget(first, first + old);
        m.low = @min(m.low, first);
        m.claim(to + old, to + n);
        return base + to * page;
    }

    /// True when the program keeps all pages of the part, and each has memory:
    /// to read, or with WRITE to write
    fn reach(m: *Mem, at: u64, len: u64, write_: bool, over: bool) bool {
        if (at < base or at > stack_top or len > stack_top - at) return false;
        if (len == 0) return true;
        const first = (at - base) / page;
        const stop = (at - base + len + page - 1) / page;
        if (!m.keeps(first, stop)) return false;
        for (first / each..(stop + each - 1) / each) |i| {
            if (write_) if (m.where(i)) |w| if (w.lent) return false;
        }
        return m.need(at, at + len, over);
    }
    /// The bytes at an address of the program, or null when a part of them is
    /// not in its memory
    fn look(m: *Mem, at: u64, len: u64) ?[]const u8 {
        return if (m.reach(at, len, false, false)) @as([*]const u8, @ptrFromInt(at))[0..len] else null;
    }
    /// The same for the kernel to write, or null when the program only reads
    /// a part of them
    fn slice(m: *Mem, at: u64, len: u64) ?[]u8 {
        return if (m.reach(at, len, true, false)) @as([*]u8, @ptrFromInt(at))[0..len] else null;
    }
    /// The same when the kernel writes over all of them
    fn fill(m: *Mem, at: u64, len: u64) ?[]u8 {
        return if (m.reach(at, len, true, true)) @as([*]u8, @ptrFromInt(at))[0..len] else null;
    }
};

// ---- The program ----

const Open = struct { file: ?*const File = null, out: bool = false, at: usize = 0 };

/// What the running program has. Only core 2 uses it.
const Now = struct { job: *Job, mem: Mem, open: [8]?Open = @splat(null) };
var now: Now = undefined;

fn run(job: *Job) !void {
    const gpa = heap.allocator;
    const h = try head(job.elf);
    const taken = try gpa.alloc(u16, Mem.all / each);
    @memset(taken, 0);
    @memset(taken[(Mem.all - stack_size / page) / each ..], 0xffff);
    now = .{ .job = job, .mem = .{ .limit = @min(@max(job.memory, stack_size + block), stack_top - base) / page, .taken = taken } };
    const m = &now.mem;
    defer m.free();

    // The tables: entries 0 and 1 are those of TclOS, for EL1 alone.
    const shared: *const [4]u64 = @ptrFromInt(mmu.shared[2]);
    @memset(&l2, 0);
    l1 = .{ shared[0] | no_el0, shared[1], @intFromPtr(&l2) | 0b11, 0 };
    const before = use(@intFromPtr(&l1));
    defer _ = use(before);

    // The start of the program reads its headers in its memory: in their own
    // part, or in the one that has them.
    var table: u64 = 0;
    for (h.heads) |p| {
        if (p.type == .PHDR) table = p.vaddr;
        if (p.type != .LOAD) continue;
        if (table == 0 and p.offset <= h.at and h.at - p.offset < p.filesz) table = p.vaddr +% (h.at - p.offset);
        const most = Mem.pages * page;
        if (p.vaddr < base or p.vaddr - base >= most or p.memsz > most - (p.vaddr - base)) return error.TheProgramIsNotForThisAddress;
        if (p.filesz > p.memsz or p.offset > job.elf.len or p.filesz > job.elf.len - p.offset) return error.BadProgram;
        if (p.memsz == 0) continue;
        const first = (p.vaddr - base) / page;
        const stop = (p.vaddr - base + p.memsz + page - 1) / page;
        // A full piece that the program does not write is the one of the file.
        const file = job.elf[p.offset..][0..p.filesz];
        const reads = !p.flags.W and (@intFromPtr(file.ptr) -% p.vaddr) % page == 0;
        const whole = (p.vaddr - base + file.len) / piece -| (p.vaddr - base + piece - 1) / piece;
        if (!m.room(first, stop, if (reads) whole else 0)) return error.OutOfMemory;
        m.claim(first, stop);
        var at: usize = 0;
        while (at < file.len) {
            const to = p.vaddr + at;
            const n = @min(file.len - at, piece - to % piece);
            if (!(reads and n == piece and m.lend((to - base) / piece, file[at..][0..piece])))
                @memcpy(m.fill(to, n) orelse return error.OutOfMemory, file[at..][0..n]);
            at += n;
        }
        if (p.flags.X and file.len > 0) fresh(@as([*]const u8, @ptrFromInt(p.vaddr))[0..file.len]);
    }
    asm volatile ("dsb ish\n ic ialluis\n dsb ish\n isb" ::: .{ .memory = true });
    const sp = try startStack(job, h, table);
    tclos_linux_enter(h.entry, sp, @intFromPtr(&l1));
    job.most = m.count * block + m.tables * page;
}

/// Changes the table of this core, and gives the one before.
fn use(tables: u64) u64 {
    return asm volatile (
        \\  mrs %[old], ttbr0_el1
        \\  dsb ishst
        \\  msr ttbr0_el1, %[new]
        \\  isb
        \\  tlbi vmalle1
        \\  dsb nsh
        \\  isb
        : [old] "=&r" (-> u64),
        : [new] "r" (tables),
        : .{ .memory = true });
}

/// The new instructions leave the data cache of this core.
fn fresh(bytes: []const u8) void {
    var a = @intFromPtr(bytes.ptr) & ~@as(usize, 63);
    while (a < @intFromPtr(bytes.ptr) + bytes.len) : (a += 64) asm volatile ("dc cvau, %[a]"
        :
        : [a] "r" (a),
        : .{ .memory = true });
}

const Head = struct { entry: u64, at: u64, heads: []align(1) const elf.Elf64.Phdr };

fn head(file: []const u8) error{BadProgram}!Head {
    if (file.len < @sizeOf(elf.Elf64.Ehdr) or !std.mem.eql(u8, file[0..6], "\x7fELF\x02\x01")) return error.BadProgram;
    const h: *align(1) const elf.Elf64.Ehdr = @ptrCast(file.ptr);
    const size = @sizeOf(elf.Elf64.Phdr);
    if (h.machine != .AARCH64 or h.type != .EXEC or h.phentsize != size) return error.BadProgram;
    if (h.phoff > file.len or @as(usize, h.phnum) * size > file.len - h.phoff) return error.BadProgram;
    return .{ .entry = h.entry, .at = h.phoff, .heads = @as([*]align(1) const elf.Elf64.Phdr, @ptrCast(file[h.phoff..].ptr))[0..h.phnum] };
}

/// What Linux puts on the stack: the words of the command, no variable, and the
/// numbers that the start of the program reads.
fn startStack(job: *const Job, h: Head, table: u64) !u64 {
    const m = &now.mem;
    var top: u64 = stack_top;
    var words: std.ArrayList(u64) = .empty;
    defer words.deinit(heap.allocator);
    const a = heap.allocator;
    try words.append(a, job.args.len);
    for (job.args) |w| {
        top -= w.len + 1;
        const to = m.slice(top, w.len + 1) orelse return error.TooManyWords;
        @memcpy(to[0..w.len], w);
        to[w.len] = 0;
        try words.append(a, top);
    }
    top = (top - 16) & ~@as(u64, 15);
    const chance = m.slice(top, 16) orelse return error.TooManyWords;
    std.mem.writeInt(u128, chance[0..16], @as(u128, @bitCast([2]u64{ ticks(), ticks() *% 0x9e3779b97f4a7c15 })), .little);
    const PHDR = 3;
    const PHENT = 4;
    const PHNUM = 5;
    const PAGESZ = 6;
    const ENTRY = 9;
    const RANDOM = 25;
    try words.appendSlice(a, &.{ 0, 0, PHDR, table, PHENT, @sizeOf(elf.Elf64.Phdr), PHNUM, h.heads.len, PAGESZ, page, ENTRY, h.entry, RANDOM, top, 0, 0 });
    const n = words.items.len * 8;
    top = (top - n) & ~@as(u64, 15);
    const to = m.slice(top, n) orelse return error.TooManyWords;
    @memcpy(to, std.mem.sliceAsBytes(words.items));
    return top;
}

fn ticks() u64 {
    return asm volatile ("mrs %[x], cntvct_el0"
        : [x] "=r" (-> u64),
    );
}

// ---- The calls of the program ----

fn no(e: E) i64 {
    return -@as(i64, @backingInt(e));
}

/// The name at an address of the program, up to its 0
fn text(at: u64) ?[]const u8 {
    const m = &now.mem;
    var n: usize = 0;
    while (n < 4096) : (n += 1) {
        const b = m.look(at + n, 1) orelse return null;
        if (b[0] == 0) return m.look(at, n);
    }
    return null;
}

fn find(name: []const u8) ?*const File {
    for (now.job.files) |*f| if (std.mem.eql(u8, f.name, name)) return f;
    return null;
}

fn opened(fd: u64) ?*Open {
    if (fd < 3 or fd - 3 >= now.open.len) return null;
    return if (now.open[fd - 3]) |*o| o else null;
}

fn write(fd: u64, bytes: []const u8) i64 {
    const job = now.job;
    const list = if (fd == 1 or fd == 2) &job.said else if ((opened(fd) orelse return no(.BADF)).out) &job.out else return no(.BADF);
    const most = if (list == &job.said) said_most else job.out_most;
    if (bytes.len > most -| list.items.len) return no(.NOSPC);
    // The list grows by a half. The app keeps its memory, and has room for two
    // copies when it takes the bytes over.
    const len = list.items.len + bytes.len;
    if (len > list.capacity) {
        const more = len + len / 2;
        if (heap.left() < more + 2 * len + for_the_app) return no(.NOSPC);
        list.ensureTotalCapacityPrecise(heap.allocator, more) catch return no(.NOSPC);
    }
    list.appendSliceAssumeCapacity(bytes);
    return @intCast(bytes.len);
}

fn read(o: *Open, to: []u8, at: u64) usize {
    const data = (o.file orelse return 0).data;
    const from = data[@min(at, data.len)..];
    const n = @min(from.len, to.len);
    @memcpy(to[0..n], from[0..n]);
    return n;
}

/// The first page of a part below the stack, and the page after it
fn pagesOf(at: u64, bytes: u64) ?[2]usize {
    const n = std.mem.alignForward(u64, @min(bytes, 1 << 40), page);
    if (n == 0 or at % page != 0 or at < base or at >= base + Mem.pages * page or n > base + Mem.pages * page - at) return null;
    return .{ (at - base) / page, (at - base + n) / page };
}

const prot_write = 2;

const Regs = [32]u64;
/// The code of an exit, or null while the program runs
fn call(r: *Regs) ?u8 {
    r[0] = @bitCast(answer(r) orelse return @truncate(r[0]));
    return null;
}

fn answer(r: *const Regs) ?i64 {
    const m = &now.mem;
    // A number that is in no list must not stop TclOS.
    switch (std.enums.fromInt(Sys, r[8]) orelse {
        note(now.job, "linux: no answer for call {d}\n", .{r[8]});
        return no(.NOSYS);
    }) {
        .exit, .exit_group => return null,
        .mmap => {
            const fixed = r[3] & 0x10 != 0;
            const no_file = r[3] & 0x20 != 0;
            if (fixed or r[1] == 0) return no(.INVAL);
            const o = if (no_file) null else opened(r[4]) orelse return no(.BADF);
            const at = (if (o) |f| blk: {
                const data = (f.file orelse return no(.ACCES)).data;
                if (r[5] % page != 0) return no(.INVAL);
                break :blk m.takeFile(r[1], data[@min(r[5], data.len)..], r[2] & prot_write == 0);
            } else m.take(r[1])) orelse return no(.NOMEM);
            return @bitCast(at);
        },
        .munmap => {
            const p = pagesOf(r[0], r[1]) orelse return no(.INVAL);
            return if (m.give(p[0], p[1])) 0 else no(.NOMEM);
        },
        .mremap => {
            const p = pagesOf(r[0], r[1]) orelse return no(.INVAL);
            const n = std.mem.alignForward(u64, @min(r[2], 1 << 40), page) / page;
            if (n == 0 or r[3] & ~@as(u64, 1) != 0) return no(.INVAL); // 1 is MREMAP_MAYMOVE
            if (!m.keeps(p[0], p[1])) return no(.FAULT);
            // After NOMEM, the program takes new memory and copies.
            return @bitCast(m.grow(r[0], p[1] - p[0], n, r[3] & 1 != 0) orelse return no(.NOMEM));
        },
        .mprotect => {
            // A piece of a file that the program wants to write becomes its own.
            const p = pagesOf(r[0], r[1]) orelse return 0;
            if (r[2] & prot_write != 0) for (p[0] / each..(p[1] + each - 1) / each) |i| if (!m.own(i)) return no(.NOMEM);
            return 0;
        },
        .madvise, .rt_sigprocmask, .sigaltstack => return 0,
        // No signal comes, so the old action is always the default.
        .rt_sigaction => {
            if (r[2] != 0) @memset(m.slice(r[2], 32) orelse return no(.FAULT), 0);
            return 0;
        },
        .prlimit64 => {
            if (r[3] == 0) return 0;
            const to = m.slice(r[3], 16) orelse return no(.FAULT);
            const all = std.math.maxInt(u64);
            const limit: u64 = if (r[1] == 3) stack_size else all; // 3 is the stack
            std.mem.writeInt(u64, to[0..8], limit, .little);
            std.mem.writeInt(u64, to[8..16], limit, .little);
            return 0;
        },
        .clock_gettime => {
            const to = m.slice(r[1], 16) orelse return no(.FAULT);
            const us: u64 = @intCast(timer.monoNow(null));
            std.mem.writeInt(u64, to[0..8], us / 1_000_000, .little);
            std.mem.writeInt(u64, to[8..16], us % 1_000_000 * 1000, .little);
            return 0;
        },
        .openat => {
            const name = text(r[1]) orelse return no(.FAULT);
            const o: Open = if (r[2] & 3 == 0)
                .{ .file = find(name) orelse return no(.NOENT) }
            else if (now.job.out_name.len > 0 and std.mem.eql(u8, name, now.job.out_name))
                .{ .out = true }
            else
                return no(.ACCES);
            for (&now.open, 0..) |*slot, i| if (slot.* == null) {
                if (o.out) now.job.out.clearRetainingCapacity();
                slot.* = o;
                return @intCast(i + 3);
            };
            return no(.MFILE);
        },
        .close => {
            if (opened(r[0]) == null) return no(.BADF);
            now.open[r[0] - 3] = null;
            return 0;
        },
        .statx => {
            const name = text(r[1]) orelse return no(.FAULT);
            const f = if (name.len > 0) find(name) orelse return no(.NOENT) else blk: {
                const o = opened(r[0]) orelse return no(.BADF);
                break :blk o.file;
            };
            const size = if (f) |x| x.data.len else now.job.out.items.len;
            const to = m.slice(r[4], 256) orelse return no(.FAULT);
            @memset(to, 0);
            std.mem.writeInt(u32, to[0..4], 0x7ff, .little); // each basic field
            std.mem.writeInt(u32, to[4..8], page, .little);
            std.mem.writeInt(u32, to[16..20], 1, .little);
            std.mem.writeInt(u16, to[28..30], 0o100444, .little); // a file to read
            std.mem.writeInt(u64, to[40..48], size, .little);
            std.mem.writeInt(u64, to[48..56], std.math.divCeil(u64, size, 512) catch unreachable, .little);
            return 0;
        },
        .read, .pread64 => {
            const o = opened(r[0]) orelse return no(.BADF);
            const from = if (r[8] == @backingInt(Sys.pread64)) r[3] else o.at;
            const size = if (o.file) |f| f.data.len else 0;
            const to = m.fill(r[1], @min(r[2], size - @min(from, size))) orelse return no(.FAULT);
            const n = read(o, to, from);
            if (r[8] == @backingInt(Sys.read)) o.at += n;
            return @intCast(n);
        },
        .write => return write(r[0], m.look(r[1], r[2]) orelse return no(.FAULT)),
        .writev => {
            if (r[2] > 1024) return no(.INVAL);
            const parts = m.look(r[1], r[2] * 16) orelse return no(.FAULT);
            var all: i64 = 0;
            for (0..r[2]) |i| {
                const at = std.mem.readInt(u64, parts[i * 16 ..][0..8], .little);
                const len = std.mem.readInt(u64, parts[i * 16 + 8 ..][0..8], .little);
                if (len == 0) continue;
                const n = write(r[0], m.look(at, len) orelse return no(.FAULT));
                if (n < 0) return n;
                all += n;
            }
            return all;
        },
        .ioctl => return no(.NOTTY),
        .set_tid_address, .gettid, .getpid => return 1,
        .sched_getaffinity => {
            const to = m.slice(r[2], 8) orelse return no(.FAULT);
            if (r[1] < 8) return no(.INVAL);
            std.mem.writeInt(u64, to[0..8], 1, .little);
            return 8;
        },
        else => {
            note(now.job, "linux: no answer for call {d}\n", .{r[8]});
            return no(.NOSYS);
        },
    }
}

/// Each exception of the program. True goes back to it, false ends it.
export fn tclos_linux_exception(r: *Regs, kind: u64, why: u64, at: u64, address: u64) callconv(.c) bool {
    if (kind == 8 and why >> 26 == 0x15) {
        now.job.code = call(r) orelse return true;
        return false;
    }
    const low = stack_top - stack_size;
    // The first use of an address that the program keeps: a read or a write
    // (0x24) with no page yet
    if (kind == 8 and why >> 26 == 0x24 and why & 0x3c == 4 and address >= base and address < stack_top) {
        const p = (address - base) / page;
        if (now.mem.taken[p / each] >> @intCast(p % each) & 1 != 0 and now.mem.need(address, address + 1, false)) return true;
    }
    // A fault of the kernel itself is not one of the program.
    if (kind < 8) @import("pi.zig").tclos_exception(kind, why, at, address);
    tell(now.job, "linux: the program stopped at 0x{x}, reason 0x{x}, address 0x{x}{s}\n", .{ at, why, address, if (address < low and address >= low - block) ", its stack is full" else "" });
    return false;
}

/// Runs the program from ENTRY with the stack SP and the tables at TABLES, and
/// comes back when it ends.
extern fn tclos_linux_enter(entry: u64, sp: u64, tables: u64) callconv(.c) void;

comptime {
    asm (enter ++ vectors());
}

const enter =
    \\.section .text
    \\.globl tclos_linux_enter
    \\.balign 8
    \\tclos_linux_enter:
    \\  sub sp, sp, #192
    \\  stp x19, x20, [sp]
    \\  stp x21, x22, [sp, #16]
    \\  stp x23, x24, [sp, #32]
    \\  stp x25, x26, [sp, #48]
    \\  stp x27, x28, [sp, #64]
    \\  stp x29, x30, [sp, #80]
    \\  stp d8, d9, [sp, #96]
    \\  stp d10, d11, [sp, #112]
    \\  stp d12, d13, [sp, #128]
    \\  stp d14, d15, [sp, #144]
    \\  mrs x9, ttbr0_el1
    \\  mrs x10, vbar_el1
    \\  mrs x11, daif
    \\  mrs x12, fpcr
    \\  stp x9, x10, [sp, #160]
    \\  stp x11, x12, [sp, #176]
    \\  msr daifset, #0xf
    \\  dsb ishst
    \\  msr ttbr0_el1, x2
    \\  isb
    \\  tlbi vmalle1
    \\  dsb nsh
    \\  adrp x9, tclos_linux_vectors
    \\  add x9, x9, :lo12:tclos_linux_vectors
    \\  msr vbar_el1, x9
    \\  msr sp_el0, x1
    \\  msr elr_el1, x0
    \\  mov x9, #0x3c0
    \\  msr spsr_el1, x9
    \\  msr tpidr_el0, xzr
    \\  msr fpcr, xzr
    \\  msr fpsr, xzr
    \\  isb
++ zero() ++
    \\
    \\  eret
    \\tclos_linux_leave:
    \\  ldp x9, x10, [sp, #160]
    \\  ldp x11, x12, [sp, #176]
    \\  msr ttbr0_el1, x9
    \\  isb
    \\  tlbi vmalle1
    \\  dsb nsh
    \\  msr vbar_el1, x10
    \\  msr fpcr, x12
    \\  isb
    \\  ldp x19, x20, [sp]
    \\  ldp x21, x22, [sp, #16]
    \\  ldp x23, x24, [sp, #32]
    \\  ldp x25, x26, [sp, #48]
    \\  ldp x27, x28, [sp, #64]
    \\  ldp x29, x30, [sp, #80]
    \\  ldp d8, d9, [sp, #96]
    \\  ldp d10, d11, [sp, #112]
    \\  ldp d12, d13, [sp, #128]
    \\  ldp d14, d15, [sp, #144]
    \\  add sp, sp, #192
    \\  msr daif, x11
    \\  ret
    \\
;

/// The program gets no value of TclOS in a register.
fn zero() []const u8 {
    comptime {
        var s: []const u8 = "";
        for (0..31) |i| s = s ++ std.fmt.comptimePrint("\n  mov x{d}, xzr", .{i});
        for (0..32) |i| s = s ++ std.fmt.comptimePrint("\n  movi v{d}.2d, #0", .{i});
        return s;
    }
}

/// The vectors of the core while the program runs. The frame has x0 to x30,
/// the floating point registers, and their state: 800 bytes.
fn vectors() []const u8 {
    comptime {
        var s: []const u8 =
            \\.section .text.vectors, "ax"
            \\.balign 2048
            \\tclos_linux_vectors:
            \\
        ;
        for (0..16) |i| s = s ++ std.fmt.comptimePrint(
            \\.balign 128
            \\  sub sp, sp, #800
            \\  stp x0, x1, [sp]
            \\  mov x1, #{d}
            \\  b tclos_linux_saved
            \\
        , .{i});
        s = s ++ "tclos_linux_saved:\n";
        for (1..15) |i| s = s ++ std.fmt.comptimePrint("  stp x{d}, x{d}, [sp, #{d}]\n", .{ 2 * i, 2 * i + 1, 16 * i });
        s = s ++ "  str x30, [sp, #240]\n";
        for (0..16) |i| s = s ++ std.fmt.comptimePrint("  stp q{d}, q{d}, [sp, #{d}]\n", .{ 2 * i, 2 * i + 1, 256 + 32 * i });
        s = s ++
            \\  mrs x9, fpcr
            \\  mrs x10, fpsr
            \\  str x9, [sp, #768]
            \\  str x10, [sp, #776]
            \\  mov x0, sp
            \\  mrs x2, esr_el1
            \\  mrs x3, elr_el1
            \\  mrs x4, far_el1
            \\  bl tclos_linux_exception
            \\  tbnz w0, #0, 1f
            \\  add sp, sp, #800
            \\  b tclos_linux_leave
            \\1:
            \\  ldr x9, [sp, #768]
            \\  ldr x10, [sp, #776]
            \\  msr fpcr, x9
            \\  msr fpsr, x10
            \\
        ;
        for (0..16) |i| s = s ++ std.fmt.comptimePrint("  ldp q{d}, q{d}, [sp, #{d}]\n", .{ 2 * i, 2 * i + 1, 256 + 32 * i });
        for (1..15) |i| s = s ++ std.fmt.comptimePrint("  ldp x{d}, x{d}, [sp, #{d}]\n", .{ 2 * i, 2 * i + 1, 16 * i });
        return s ++
            \\  ldr x30, [sp, #240]
            \\  ldp x0, x1, [sp]
            \\  add sp, sp, #800
            \\  eret
            \\
        ;
    }
}
