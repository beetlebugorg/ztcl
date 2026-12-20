//! The store of the read-only parts of compiled code, for each process
//! (ztcl#2534): the interps of one process that compile the same proc
//! body keep one copy of its instructions, jump tables, and slot names.
//!
//! `share` takes the parts of a new `vm.Code`. It hashes their bytes and
//! looks for an entry with the same bytes: the hash only finds the
//! candidates, and the full bytes decide. A match gets one more
//! reference; a miss copies the parts into a new entry. The `Code` then
//! points at the entry, and its own copies in the heap become garbage.
//! The parts hold no pointer into a heap: an instruction is numbers, a
//! table is numbers, and the store copies the text of each name.
//!
//! Each user of an entry is a record in the heap of its interp tree
//! (`Heap.shared`). After the mark of each collection, `sweep` drops the
//! record of each `Code` that the mark did not reach, and the entry goes
//! when its last reference does. `release` drops all records of a heap.
//!
//! The charge of the memory stays with each interp: `share` charges the
//! bytes of the parts to the counter, to the owner of the child, and to
//! the heap, as the copy in the heap did, and the drop of the record gives
//! them back. So the limits, the collections, and each count depend only
//! on the interp, not on what other interps compiled. The store holds at
//! most `cap` bytes; past it, a `Code` keeps its own copy.
//!
//! WebAssembly has one interp tree in its module, so it has no store.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const builtin = @import("builtin");
const vm = @import("vm.zig");
const heap_mod = @import("heap.zig");

pub const supported = !builtin.cpu.arch.isWasm() and !builtin.single_threaded;

/// The most bytes of all entries.
pub const cap: usize = 16 << 20;

const Entry = struct {
    hash: u64,
    refs: u32,
    ins: []const vm.Ins,
    tables: []const []const u32,
    names: []const []const u8,
    /// The one allocation that holds the parts.
    mem: []align(16) u8,
};

/// A use of an entry by a `Code` of a heap.
pub const Use = struct {
    code: *vm.Code,
    entry: *Entry,
    owner: ?*heap_mod.Owner,
    /// The bytes charged for the use.
    size: usize,
};

var lock: std.atomic.Mutex = .unlocked;
var entries: std.AutoHashMapUnmanaged(u64, std.ArrayList(*Entry)) = .empty;
var total: usize = 0;
const gpa = if (supported) std.heap.smp_allocator else std.heap.page_allocator;

fn acquire() void {
    while (!lock.tryLock()) std.atomic.spinLoopHint();
}

fn hashOf(ins: []const vm.Ins, tables: []const []const u32, names: []const []const u8) u64 {
    var h = std.hash.Wyhash.init(0x2534);
    h.update(std.mem.sliceAsBytes(ins));
    for (tables) |t| {
        h.update(std.mem.asBytes(&t.len));
        h.update(std.mem.sliceAsBytes(t));
    }
    for (names) |n| {
        h.update(std.mem.asBytes(&n.len));
        h.update(n);
    }
    return h.final();
}

fn same(e: *const Entry, ins: []const vm.Ins, tables: []const []const u32, names: []const []const u8) bool {
    if (!std.mem.eql(u8, std.mem.sliceAsBytes(e.ins), std.mem.sliceAsBytes(ins))) return false;
    if (e.tables.len != tables.len or e.names.len != names.len) return false;
    for (e.tables, tables) |x, y| if (!std.mem.eql(u32, x, y)) return false;
    for (e.names, names) |x, y| if (!std.mem.eql(u8, x, y)) return false;
    return true;
}

/// The bytes that the parts take in a heap: the charge of a user.
pub fn sizeOf(ins: []const vm.Ins, tables: []const []const u32, names: []const []const u8) usize {
    var n = ins.len * @sizeOf(vm.Ins) + tables.len * @sizeOf([]const u32) + names.len * @sizeOf([]const u8);
    for (tables) |t| n += t.len * @sizeOf(u32);
    for (names) |s| n += s.len;
    return n;
}

/// Copies the parts into one allocation of the store.
fn makeEntry(hash: u64, size: usize, ins: []const vm.Ins, tables: []const []const u32, names: []const []const u8) ?*Entry {
    const mem = gpa.alignedAlloc(u8, .@"16", size) catch return null;
    const e = gpa.create(Entry) catch {
        gpa.free(mem);
        return null;
    };
    var at: usize = 0;
    const take = struct {
        fn f(m: []align(16) u8, pos: *usize, comptime T: type, n: usize) []T {
            pos.* = std.mem.alignForward(usize, pos.*, @alignOf(T));
            const s: [*]T = @ptrCast(@alignCast(m.ptr + pos.*));
            pos.* += n * @sizeOf(T);
            return s[0..n];
        }
    }.f;
    // The slices first, so each part keeps its alignment.
    const t_out = take(mem, &at, []const u32, tables.len);
    const n_out = take(mem, &at, []const u8, names.len);
    const i_out = take(mem, &at, vm.Ins, ins.len);
    @memcpy(i_out, ins);
    for (tables, t_out) |t, *o| {
        const d = take(mem, &at, u32, t.len);
        @memcpy(d, t);
        o.* = d;
    }
    for (names, n_out) |s, *o| {
        const d = take(mem, &at, u8, s.len);
        @memcpy(d, s);
        o.* = d;
    }
    std.debug.assert(at <= size);
    e.* = .{ .hash = hash, .refs = 1, .ins = i_out, .tables = t_out, .names = n_out, .mem = mem };
    return e;
}

/// The size of the one allocation of an entry: `sizeOf` and the room of
/// the alignment of its parts.
fn memSize(ins: []const vm.Ins, tables: []const []const u32, names: []const []const u8) usize {
    return sizeOf(ins, tables, names) + 32;
}

/// Points the parts of `code` at an entry of the store, and charges their
/// bytes to the interp that owns `h`. False, with `code` as it was, when
/// the store is full or the charge fails.
pub fn share(h: *heap_mod.Heap, code: *vm.Code) bool {
    if (comptime !supported) return false;
    if (h.pool == null) return false;
    const size = sizeOf(code.ins, code.tables, code.names);
    if (size == 0) return false;
    if (!h.chargeExtra(size)) return false;
    const owner = h.own;
    h.shared.ensureUnusedCapacity(h.backing, 1) catch {
        h.unchargeExtra(size, owner);
        return false;
    };
    const hash = hashOf(code.ins, code.tables, code.names);
    acquire();
    defer lock.unlock();
    const gop = entries.getOrPut(gpa, hash) catch {
        h.unchargeExtra(size, owner);
        return false;
    };
    if (!gop.found_existing) gop.value_ptr.* = .empty;
    const e = for (gop.value_ptr.items) |x| {
        if (same(x, code.ins, code.tables, code.names)) {
            x.refs += 1;
            break x;
        }
    } else blk: {
        const ms = memSize(code.ins, code.tables, code.names);
        const room = if (gop.value_ptr.ensureUnusedCapacity(gpa, 1)) true else |_| false;
        if (total + ms > cap or !room) {
            if (gop.value_ptr.items.len == 0) _ = entries.remove(hash);
            h.unchargeExtra(size, owner);
            return false;
        }
        const x = makeEntry(hash, ms, code.ins, code.tables, code.names) orelse {
            if (gop.value_ptr.items.len == 0) _ = entries.remove(hash);
            h.unchargeExtra(size, owner);
            return false;
        };
        gop.value_ptr.appendAssumeCapacity(x);
        total += ms;
        break :blk x;
    };
    code.ins = e.ins;
    code.tables = e.tables;
    code.names = e.names;
    h.shared.appendAssumeCapacity(.{ .code = code, .entry = e, .owner = owner, .size = size });
    return true;
}

/// Drops one reference of `e`. The caller holds the lock.
fn unref(e: *Entry) void {
    e.refs -= 1;
    if (e.refs != 0) return;
    if (entries.getPtr(e.hash)) |list| {
        for (list.items, 0..) |x, i| if (x == e) {
            _ = list.swapRemove(i);
            break;
        };
        if (list.items.len == 0) {
            list.deinit(gpa);
            _ = entries.remove(e.hash);
        }
    }
    total -= e.mem.len;
    gpa.free(e.mem);
    gpa.destroy(e);
}

/// After a mark: drops the use of each `Code` that the mark did not
/// reach, and gives its charge back.
pub fn sweep(h: *heap_mod.Heap) void {
    if (comptime !supported) return;
    if (h.shared.items.len == 0) return;
    acquire();
    defer lock.unlock();
    var keep: usize = 0;
    for (h.shared.items) |u| {
        if (heap_mod.isMarked(h, @intFromPtr(u.code))) {
            h.shared.items[keep] = u;
            keep += 1;
            continue;
        }
        h.unchargeExtra(u.size, u.owner);
        unref(u.entry);
    }
    h.shared.shrinkRetainingCapacity(keep);
}

/// Drops each use of `h`, for the free of the heap. The charge goes with
/// the heap.
pub fn release(h: *heap_mod.Heap) void {
    if (comptime !supported) return;
    if (h.shared.items.len == 0) return;
    acquire();
    defer lock.unlock();
    for (h.shared.items) |u| unref(u.entry);
    h.shared.clearRetainingCapacity();
}

/// The bytes and the count of the entries, for the tests.
pub fn stats() struct { bytes: usize, entries: usize } {
    acquire();
    defer lock.unlock();
    var n: usize = 0;
    var it = entries.valueIterator();
    while (it.next()) |l| n += l.items.len;
    return .{ .bytes = total, .entries = n };
}
