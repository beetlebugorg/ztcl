//! The shared memories of the threads of WebAssembly, which instances in
//! the interpreters of several threads hold at once.
//!
//! A shared memory and its bytes come from the page allocator of the
//! process, not from the allocator of one store, so the last holder on
//! any thread frees them. Each instance that makes or imports one adds a
//! reference, and drops it when the store frees the instance. The bytes
//! of the maximum size are there from the start, so a grow on one thread
//! moves no byte that another thread reads.
//!
//! `share` gives a memory a number in one table of the process, and the
//! handle `wasmmemN` names it. `lookup` finds the memory of a handle and
//! adds a reference, under the lock of the table, and the last `release`
//! takes the memory from the table under the same lock: a handle is good
//! while some instance holds its memory.
//!
//! The memory limit: each store that takes a memory gives the bytes it
//! has room for, and the memory keeps the smallest sum of its size and
//! that room as `cap`. A grow past `cap` fails, so a grow fails at the
//! lowest limit of the interpreters that hold the memory.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const exec = @import("exec.zig");
const thread = @import("../thread.zig");
const Memory = exec.Memory;

const pages = std.heap.page_allocator;

var lock: thread.Lock = .{};
var table: std.AutoHashMapUnmanaged(u64, *Memory) = .empty;
var next_id: u64 = 1;

/// Makes a shared memory of `min` and `max` bytes, with `room` bytes of
/// room in the store, and one reference.
pub fn create(l: anytype, max: u64, room: u64) error{OutOfMemory}!*Memory {
    const bytes: usize = @intCast(l.min << l.page_log2);
    const m = try pages.create(Memory);
    errdefer pages.destroy(m);
    m.* = .{ .max = max, .is64 = l.is64, .page_log2 = l.page_log2, .shared = true };
    // The page allocator gives zero bytes, and maps a page at its
    // first write.
    // rawAlloc: `alloc` of a safe build would write each byte.
    const len: usize = @intCast(max << l.page_log2);
    if (len > 0) {
        const p = pages.rawAlloc(len, .@"16", @returnAddress()) orelse return error.OutOfMemory;
        m.room = p[0..len];
    }
    m.bytes = m.room[0..bytes];
    m.cap = bytes +| room;
    return m;
}

/// Adds a reference of a store with `room` bytes of room. Fails when the
/// memory is larger than the room.
pub fn attach(m: *Memory, room: u64) bool {
    m.grow_lock.lock();
    defer m.grow_lock.unlock();
    if (m.bytes.len > room) return false;
    m.cap = @min(m.cap, m.bytes.len +| room);
    _ = m.refs.fetchAdd(1, .acq_rel);
    return true;
}

/// Drops a reference; the last one frees the memory.
pub fn release(m: *Memory) void {
    lock.lock();
    if (m.refs.fetchSub(1, .acq_rel) != 1) {
        lock.unlock();
        return;
    }
    if (m.id != 0) _ = table.remove(m.id);
    lock.unlock();
    if (m.room.len > 0) pages.rawFree(m.room, .@"16", @returnAddress());
    pages.destroy(m);
}

/// Grows a shared memory to `bytes`, or gives false past its cap.
pub fn grow(m: *Memory, bytes: usize) bool {
    m.grow_lock.lock();
    defer m.grow_lock.unlock();
    if (bytes > m.cap or bytes > m.room.len) return false;
    if (bytes > m.bytes.len) m.bytes = m.room[0..bytes];
    return true;
}

/// The number of the handle of `m`, which it gets at the first call.
pub fn share(m: *Memory) error{OutOfMemory}!u64 {
    lock.lock();
    defer lock.unlock();
    if (m.id == 0) {
        try table.put(pages, next_id, m);
        m.id = next_id;
        next_id += 1;
    }
    return m.id;
}

/// The memory of handle number `id`, with a reference that the caller
/// drops, or null when no instance holds it.
pub fn lookup(id: u64) ?*Memory {
    lock.lock();
    defer lock.unlock();
    const m = table.get(id) orelse return null;
    _ = m.refs.fetchAdd(1, .acq_rel);
    return m;
}
