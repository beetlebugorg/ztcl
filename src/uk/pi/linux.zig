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
    /// The files that the program can read
    files: []const File = &.{},
    /// The name of the file that the program can write, and what it wrote
    out_name: []const u8 = "",
    out: std.ArrayList(u8) = .empty,
    /// The most that the program can write into its file
    out_most: usize = 16 << 20,
    /// The memory of the program with its stack, a multiple of 2 MB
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
/// Block bits for the memory of the program: EL0 and EL1 read and write.
const el0: u64 = 1 << 6;

/// The memory that the app always has beside the program
pub const for_the_app = 32 << 20;

/// The memory of the program, at the addresses of the program. It is in blocks
/// from anywhere in the heap, and a block comes when the program needs it. Only
/// core 2 sees them, while `l1` is its table.
const Mem = struct {
    /// The length without the stack
    len: usize,
    /// A bit for each page that the program has
    taken: []u64,
    /// No page below this one is free.
    low: usize = 0,
    in_use: usize = 0,
    /// The blocks that the program has
    blocks: usize = 0,

    /// Gives the program the blocks of the addresses from AT to STOP.
    fn need(m: *Mem, at: u64, stop: u64) bool {
        var i = (at - base) / block;
        while (base + i * block < stop) : (i += 1) {
            if (l2[i] != 0) continue;
            const mem = m.new() orelse {
                note(now.job, "linux: no memory. The program has {d} MB and wants {d} KB more, and {d} MB are free\n", .{ m.blocks * block >> 20, stop - at >> 10, heap.left() >> 20 });
                return false;
            };
            m.blocks += 1;
            l2[i] = @intFromPtr(mem) | mmu.l2Entry(0, block) | el0;
            asm volatile ("dsb ishst\n isb" ::: .{ .memory = true });
            // It can have a secret of TclOS from before.
            @memset(@as([*]u8, @ptrFromInt(base + i * block))[0..block], 0);
        }
        return true;
    }
    /// A block from the heap, or null when the app would have too little left
    fn new(_: *const Mem) ?*align(block) [block]u8 {
        if (heap.left() < block + for_the_app) return null;
        return (heap.allocator.alignedAlloc(u8, .fromByteUnits(block), block) catch return null)[0..block];
    }
    /// Gives all blocks back to the heap.
    fn free(m: *Mem) void {
        for (&l2) |*e| if (e.* != 0) {
            const at: [*]align(block) u8 = @ptrFromInt(e.* & 0x0000_ffff_ffe0_0000);
            e.* = 0;
            heap.allocator.free(at[0..block]);
        };
        heap.allocator.free(m.taken);
    }
    fn has(m: *const Mem, p: usize) bool {
        return m.taken[p / 64] >> @intCast(p % 64) & 1 != 0;
    }
    fn mark(m: *Mem, first: usize, n: usize, on: bool) void {
        for (first..first + n) |p| {
            if (m.has(p) == on) continue;
            m.taken[p / 64] ^= @as(u64, 1) << @intCast(p % 64);
            if (on) m.in_use += 1 else m.in_use -= 1;
        }
        if (!on) m.low = @min(m.low, first);
    }
    /// The first free place of BYTES, filled with zeros, as an address of the
    /// program
    fn take(m: *Mem, bytes: usize) ?usize {
        const pages = m.len / page;
        const n = std.math.divCeil(usize, bytes, page) catch return null;
        while (m.low < pages and m.has(m.low)) m.low += 1;
        var first = m.low;
        var p = first;
        while (p < pages) : (p += 1) {
            if (m.has(p)) {
                first = p + 1;
            } else if (p + 1 - first == n) {
                const at = base + first * page;
                if (!m.need(at, at + n * page)) return null;
                m.mark(first, n, true);
                @memset(@as([*]u8, @ptrFromInt(at))[0 .. n * page], 0);
                return at;
            }
        }
        return null;
    }
    /// The bytes at an address of the program, or null when a part of them is
    /// not in its memory
    fn slice(m: *Mem, at: u64, len: u64) ?[]u8 {
        const low = stack_top - stack_size;
        if (at >= low and at <= stack_top and len <= stack_top - at) {
            if (!m.need(at, at + len)) return null;
        } else {
            if (at < base or at - base > m.len or len > m.len - (at - base)) return null;
            var i = (at - base) / block;
            while (base + i * block < at + len) : (i += 1) if (l2[i] == 0) return null;
        }
        return @as([*]u8, @ptrFromInt(at))[0..len];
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
    const len = std.mem.alignForward(usize, @min(@max(job.memory, stack_size + block), stack_top - base), block) - stack_size;
    const taken = try gpa.alloc(u64, len / page / 64 + 1);
    @memset(taken, 0);
    now = .{ .job = job, .mem = .{ .len = len, .taken = taken } };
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
        if (p.vaddr < base or p.vaddr - base >= m.len or p.memsz > m.len - (p.vaddr - base)) return error.TheProgramIsNotForThisAddress;
        if (!m.need(p.vaddr, p.vaddr + p.memsz)) return error.OutOfMemory;
        const to = m.slice(p.vaddr, p.memsz).?;
        if (p.filesz > p.memsz or p.offset > job.elf.len or p.filesz > job.elf.len - p.offset) return error.BadProgram;
        @memcpy(to[0..p.filesz], job.elf[p.offset..][0..p.filesz]);
        @memset(to[p.filesz..], 0);
        const first = (p.vaddr - base) / page;
        m.mark(first, (p.vaddr - base + p.memsz + page - 1) / page - first, true);
        fresh(to);
    }
    asm volatile ("dsb ish\n ic ialluis\n dsb ish\n isb" ::: .{ .memory = true });
    const sp = try startStack(job, h, table);
    tclos_linux_enter(h.entry, sp, @intFromPtr(&l1));
    job.most = m.blocks * block;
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
        const b = m.slice(at + n, 1) orelse return null;
        if (b[0] == 0) return m.slice(at, n);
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
            const at = m.take(r[1]) orelse return no(.NOMEM);
            // The program gets a copy of the file.
            if (o) |f| _ = read(f, m.slice(at, r[1]).?, r[5]);
            return @bitCast(at);
        },
        .munmap => {
            const n = std.mem.alignForward(u64, @min(r[1], 1 << 40), page);
            if (r[0] % page != 0 or r[0] >= base + m.len or m.slice(r[0], n) == null) return no(.INVAL);
            m.mark((r[0] - base) / page, n / page, false);
            return 0;
        },
        // The program then takes new memory and copies.
        .mremap => return no(.NOMEM),
        .mprotect, .madvise, .rt_sigprocmask, .sigaltstack => return 0,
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
            const to = m.slice(r[1], r[2]) orelse return no(.FAULT);
            if (r[8] == @backingInt(Sys.pread64)) return @intCast(read(o, to, r[3]));
            const n = read(o, to, o.at);
            o.at += n;
            return @intCast(n);
        },
        .write => return write(r[0], m.slice(r[1], r[2]) orelse return no(.FAULT)),
        .writev => {
            if (r[2] > 1024) return no(.INVAL);
            const parts = m.slice(r[1], r[2] * 16) orelse return no(.FAULT);
            var all: i64 = 0;
            for (0..r[2]) |i| {
                const at = std.mem.readInt(u64, parts[i * 16 ..][0..8], .little);
                const len = std.mem.readInt(u64, parts[i * 16 + 8 ..][0..8], .little);
                if (len == 0) continue;
                const n = write(r[0], m.slice(at, len) orelse return no(.FAULT));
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
    // A new part of the stack: a read or a write (0x24) with no page yet
    if (kind == 8 and why >> 26 == 0x24 and why & 0x3c == 4 and address >= low and address < stack_top) {
        if (now.mem.need(address, address + 1)) return true;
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
