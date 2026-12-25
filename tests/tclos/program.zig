//! A program for Linux that `tclos.zig` runs on core 2, to test the memory of
//! `uk/pi/linux.zig` (`-Dtclos-linux-test=true`). The first word names the
//! test. The exit code is 0 when all is right, and else the line of the check
//! that failed goes to the standard error.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const linux = std.os.linux;
const page = 4096;
const piece = 64 << 10;

/// Constant data of more than two pieces, which the kernel lends to the
/// program with no copy
const table: [50_000]u32 = blk: {
    @setEvalBranchQuota(200_000);
    var t: [50_000]u32 = undefined;
    for (&t, 0..) |*v, i| v.* = i *% 2654435761 % (1 << 32);
    break :blk t;
};

fn check(ok: bool, src: std.builtin.SourceLocation) void {
    if (ok) return;
    std.debug.print("program.zig:{d}: wrong\n", .{src.line});
    linux.exit_group(1);
}
fn bad(r: usize, e: linux.E) bool {
    return linux.errno(r) == e;
}
fn map(len: usize) [*]u8 {
    const r = linux.mmap(null, len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
    check(linux.errno(r) == .SUCCESS, @src());
    return @ptrFromInt(r);
}
fn all(bytes: []const u8, v: u8) bool {
    for (bytes) |b| if (b != v) return false;
    return true;
}

/// Memory is full of zeros, also where a part before it had other bytes.
fn zeros() void {
    var prng = std.Random.DefaultPrng.init(57);
    const rnd = prng.random();
    var held: [40]?[]u8 = @splat(null);
    for (0..3000) |k| {
        const h = &held[rnd.uintLessThan(usize, held.len)];
        if (h.*) |b| {
            check(all(b, b[0]), @src());
            // One end goes back first, and the rest later.
            const cut = rnd.uintLessThan(usize, b.len / page) * page;
            if (cut > 0) check(linux.munmap(b.ptr, cut) == 0, @src());
            check(all(b[cut..], b[cut]), @src());
            check(linux.munmap(b.ptr + cut, b.len - cut) == 0, @src());
            h.* = null;
        } else {
            const len = (1 + rnd.uintLessThan(usize, 60)) * page;
            const b = map(len)[0..len];
            check(all(b, 0), @src());
            @memset(b, @truncate(k | 1));
            h.* = b;
        }
    }
}

/// A part grows and gets smaller, with its bytes and with zeros after them.
fn remap() void {
    for ([_]usize{ 1, 5, 16, 17, 40, 100 }) |n| for ([_]usize{ 2, 16, 33, 200 }) |more| {
        const a = map(n * page);
        const wall = map(page); // Nothing grows over it.
        @memset(a[0 .. n * page], 0xaa);
        wall[0] = 1;
        const r = linux.mremap(a, n * page, (n + more) * page, .{ .MAYMOVE = true }, null);
        if (linux.errno(r) == .SUCCESS) {
            const b: [*]u8 = @ptrFromInt(r);
            check(all(b[0 .. n * page], 0xaa), @src());
            check(all(b[n * page .. (n + more) * page], 0), @src());
            @memset(b[0 .. (n + more) * page], 0xbb);
            check(linux.mremap(b, (n + more) * page, n * page, .{}, null) == r, @src());
            const c = map(more * page);
            check(all(c[0 .. more * page], 0), @src());
            check(all(b[0 .. n * page], 0xbb), @src());
            check(linux.munmap(c, more * page) == 0, @src());
            check(linux.munmap(b, n * page) == 0, @src());
        } else {
            // The program copies. A large part always moves.
            check(bad(r, .NOMEM) and n < 16, @src());
            check(all(a[0 .. n * page], 0xaa), @src());
            check(linux.munmap(a, n * page) == 0, @src());
        }
        check(wall[0] == 1, @src());
        check(linux.munmap(wall, page) == 0, @src());
    };
    const a = map(20 * page);
    check(bad(linux.mremap(a, 21 * page, 40 * page, .{ .MAYMOVE = true }, null), .FAULT), @src());
}

/// A file in memory is the file, and zeros after its end.
fn file(name: [*:0]const u8) void {
    const size = 270_001;
    const fd: i32 = @intCast(linux.open(name, .{}, 0));
    const byte = struct {
        fn at(i: usize) u8 {
            return @truncate(i *% 31 +% i / 256);
        }
    }.at;
    for ([_]linux.PROT{ .{ .READ = true }, .{ .READ = true, .WRITE = true } }) |prot| for ([_]usize{ 0, page, piece, 3 * piece }) |from| {
        const r = linux.mmap(null, size - from, prot, .{ .TYPE = .PRIVATE }, fd, @intCast(from));
        check(linux.errno(r) == .SUCCESS, @src());
        const b = @as([*]u8, @ptrFromInt(r));
        for (b[0 .. size - from], from..) |v, i| check(v == byte(i), @src());
        const end = std.mem.alignForward(usize, size - from, page);
        check(all(b[size - from .. end], 0), @src());
        if (prot.WRITE) @memset(b[0 .. size - from], 0);
        // The first page goes, and the rest stays.
        check(linux.munmap(b, page) == 0, @src());
        const small = map(page);
        check(all(small[0..page], 0), @src());
        small[0] = 7;
        if (!prot.WRITE) for (b[page .. size - from], from + page..) |v, i| check(v == byte(i), @src());
        check(linux.munmap(small, page) == 0, @src());
        check(linux.munmap(b + page, end - page) == 0, @src());
    };
    // The kernel does not write into a part that the program only reads.
    const r = linux.mmap(null, size, .{ .READ = true }, .{ .TYPE = .PRIVATE }, fd, 0);
    const b: [*]u8 = @ptrFromInt(r);
    check(bad(linux.pread(fd, b, 100, 5), .FAULT), @src());
    check(bad(linux.pread(fd, @ptrCast(@constCast(&table)), 100, 0), .FAULT), @src());
    // After mprotect it can, and the file stays.
    check(linux.mprotect(b, piece, .{ .READ = true, .WRITE = true }) == 0, @src());
    check(linux.pread(fd, b, 100, 5) == 100 and b[0] == byte(5), @src());
    b[1] = 99;
    var one: [2]u8 = undefined;
    check(linux.pread(fd, &one, 2, 0) == 2 and one[0] == byte(0) and one[1] == byte(1), @src());
    check(b[piece] == byte(piece), @src());
}

/// Memory that the program does not touch costs nothing, and memory that it
/// gives back is there again: 100 parts of 50 MB, and 2,000 of 1 MB.
fn again() void {
    for (0..100) |_| {
        const a = map(50 << 20);
        a[25 << 20] = 1;
        check(linux.munmap(a, 50 << 20) == 0, @src());
    }
    for (0..2000) |k| {
        const a = map(1 << 20);
        a[k * 509] = 1;
        check(linux.munmap(a, 1 << 20) == 0, @src());
    }
}

/// The memory has an end, and NOMEM comes there, after FROM to TO MB.
fn most(from: usize, to: usize) void {
    var n: usize = 0;
    while (true) : (n += 1) {
        const r = linux.mmap(null, 1 << 20, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
        if (linux.errno(r) != .SUCCESS) {
            check(bad(r, .NOMEM), @src());
            break;
        }
        const b: [*]u8 = @ptrFromInt(r);
        check(all(b[0 .. 1 << 20], 0), @src());
        @memset(b[0 .. 1 << 20], 0xff);
    }
    check(n >= from and n < to, @src());
}

/// One page that the program keeps holds the 64 KB of its piece. So the limit
/// counts the piece, and NOMEM comes after FROM to TO pieces.
fn sparse(from: usize, to: usize) void {
    var n: usize = 0;
    while (true) : (n += 1) {
        const r = linux.mmap(null, piece, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
        if (linux.errno(r) != .SUCCESS) {
            check(bad(r, .NOMEM), @src());
            break;
        }
        const b: [*]u8 = @ptrFromInt(r);
        b[0] = 1;
        check(linux.munmap(b + page, piece - page) == 0, @src());
    }
    check(n >= from and n < to, @src());
}

pub fn main(init: std.process.Init.Minimal) void {
    var it = init.args.iterate();
    _ = it.next();
    const what = it.next() orelse "";
    var sum: u32 = 0;
    for (&table, 0..) |*v, i| {
        const t: *const volatile u32 = v;
        if (t.* != @as(u32, @truncate(i *% 2654435761))) sum += 1;
    }
    check(sum == 0, @src());
    if (std.mem.eql(u8, what, "zeros")) return zeros();
    if (std.mem.eql(u8, what, "remap")) return remap();
    if (std.mem.eql(u8, what, "file")) return file(it.next().?);
    if (std.mem.eql(u8, what, "again")) return again();
    if (std.mem.eql(u8, what, "most")) return most(100, 128);
    if (std.mem.eql(u8, what, "tight")) return most(20, 28);
    if (std.mem.eql(u8, what, "sparse")) return sparse(1600, 2048);
    if (std.mem.eql(u8, what, "wild")) {
        // An address that was given back is a fault.
        const a = map(piece);
        a[0] = 1;
        _ = linux.munmap(a, piece);
        @as(*volatile u8, @ptrCast(a)).* = 1;
    }
    if (std.mem.eql(u8, what, "write")) @as(*volatile u32, @constCast(&table[30_000])).* = 1;
    linux.exit_group(9);
}
