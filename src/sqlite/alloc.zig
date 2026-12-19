//! The allocator of SQLite (`SQLITE_CONFIG_MALLOC`). Each block comes
//! from the heap of the interpreter that calls SQLite (`current`), so the
//! memory of SQLite, its page cache included, counts in the memory limit
//! of that interpreter. At the limit the allocator gives null, and SQLite
//! gives `SQLITE_NOMEM`. With no current interpreter, as during
//! `sqlite3_initialize`, a block comes from the allocator of the process.
//!
//! A block has a header of 32 bytes before the bytes of SQLite: its
//! length and the allocator that gave it, so a free reaches the same
//! allocator from any interpreter.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const c = @import("c.zig");
const Interp = @import("../interp/interp.zig").Interp;
const Allocator = std.mem.Allocator;

/// The interpreter that calls SQLite on this thread. `enter` sets it.
pub threadlocal var current: ?*Interp = null;

/// Sets the interpreter of the calls of SQLite on this thread. Gives the
/// one before it, for `leave`.
pub fn enter(it: *Interp) ?*Interp {
    const was = current;
    current = it;
    return was;
}

pub fn leave(was: ?*Interp) void {
    current = was;
}

const Header = extern struct {
    len: usize,
    _pad: usize = 0,
    ptr: *anyopaque,
    vtable: *const Allocator.VTable,
};

const header_len = @sizeOf(Header);
const alignment: std.mem.Alignment = .@"16";

comptime {
    std.debug.assert(header_len == 32);
}

fn source() Allocator {
    if (current) |it| return it.heap.backing;
    return std.heap.smp_allocator;
}

fn headerOf(p: *anyopaque) *Header {
    const bytes: [*]u8 = @ptrCast(p);
    return @ptrCast(@alignCast(bytes - header_len));
}

fn get(len: usize) ?*anyopaque {
    const a = source();
    const mem = a.rawAlloc(header_len + len, alignment, @returnAddress()) orelse return null;
    const h: *Header = @ptrCast(@alignCast(mem));
    h.* = .{ .len = len, .ptr = a.ptr, .vtable = a.vtable };
    return mem + header_len;
}

fn put(p: *anyopaque) void {
    const h = headerOf(p);
    const a: Allocator = .{ .ptr = h.ptr, .vtable = h.vtable };
    const mem: [*]u8 = @ptrCast(h);
    a.rawFree(mem[0 .. header_len + h.len], alignment, @returnAddress());
}

pub fn malloc(n: c_int) callconv(.c) ?*anyopaque {
    if (n <= 0) return null;
    return get(@intCast(n));
}

pub fn free(p: ?*anyopaque) callconv(.c) void {
    put(p orelse return);
}

pub fn realloc(p: ?*anyopaque, n: c_int) callconv(.c) ?*anyopaque {
    const old = p orelse return malloc(n);
    if (n <= 0) {
        put(old);
        return null;
    }
    const len: usize = @intCast(n);
    const new = get(len) orelse return null;
    const from: [*]const u8 = @ptrCast(old);
    const to: [*]u8 = @ptrCast(new);
    @memcpy(to[0..@min(len, headerOf(old).len)], from[0..@min(len, headerOf(old).len)]);
    put(old);
    return new;
}

fn size(p: ?*anyopaque) callconv(.c) c_int {
    return @intCast(headerOf(p orelse return 0).len);
}

fn roundup(n: c_int) callconv(.c) c_int {
    return (n + 7) & ~@as(c_int, 7);
}

fn init(_: ?*anyopaque) callconv(.c) c_int {
    return c.OK;
}

fn shutdown(_: ?*anyopaque) callconv(.c) void {}

pub const methods: c.MemMethods = .{
    .malloc = malloc,
    .free = free,
    .realloc = realloc,
    .size = size,
    .roundup = roundup,
    .init = init,
    .shutdown = shutdown,
};
