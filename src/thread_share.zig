//! The values that cross between the threads of a group. `share`
//! copies a value into the memory of the group, with no pointer into the
//! heap of an interpreter: a number, a string, bytes, a tensor (a copy
//! of its elements, also from the GPU), or a list of them. A list deeper
//! than 200 crosses as its string form. `unshare` makes the value again
//! in the heap of the interpreter that gets it.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("interp/interp.zig");
const value = @import("value.zig");
const Value = value.Value;
const Interp = interp.Interp;
const Error = interp.Error;
const Allocator = std.mem.Allocator;

/// A value in the memory of a group. It has no pointer into a heap.
pub const Shared = union(enum) {
    int: i64,
    double: f64,
    str: []u8,
    list: std.ArrayList(Shared),
    /// A tensor: its dtype, its shape, and a copy of its elements.
    tensor: SharedTensor,
    /// A byte array: a copy of its bytes.
    bytes: []u8,

    pub const empty: Shared = .{ .str = &.{} };

    pub fn deinit(s: *Shared, a: Allocator) void {
        switch (s.*) {
            .str, .bytes => |t| a.free(t),
            .tensor => |t| a.free(t.bytes),
            .list => |*l| {
                for (l.items) |*x| x.deinit(a);
                l.deinit(a);
            },
            else => {},
        }
        s.* = empty;
    }

    pub fn clone(s: Shared, a: Allocator) Allocator.Error!Shared {
        return switch (s) {
            .int, .double => s,
            .str => |t| .{ .str = try a.dupe(u8, t) },
            .bytes => |t| .{ .bytes = try a.dupe(u8, t) },
            .tensor => |t| .{ .tensor = .{ .dtype = t.dtype, .rank = t.rank, .shape = t.shape, .bytes = try a.dupe(u8, t.bytes) } },
            .list => |l| blk: {
                var out: std.ArrayList(Shared) = try .initCapacity(a, l.items.len);
                errdefer {
                    var o: Shared = .{ .list = out };
                    o.deinit(a);
                }
                for (l.items) |x| out.appendAssumeCapacity(try x.clone(a));
                break :blk .{ .list = out };
            },
        };
    }
};

/// A list deeper than this crosses as its string form.
const max_share_depth = 200;

/// A tensor that crosses to another thread: its dtype, its shape, and
/// a copy of its elements.
pub const SharedTensor = struct {
    dtype: value.tensor.DType,
    rank: u8,
    shape: [value.tensor.max_rank]u32,
    bytes: []u8,
};

pub const ShareError = error{ OutOfMemory, GroupFull };

/// Copies `v` to memory of the group allocator `a`. `it` makes the
/// string form of a deep list.
pub fn share(a: Allocator, it: *Interp, v: Value) ShareError!Shared {
    return shareDepth(a, it, v, 0);
}

fn shareDepth(a: Allocator, it: *Interp, v: Value, depth: u32) ShareError!Shared {
    // A series goes to the other thread as its list.
    if (v == .series) return shareDepth(a, it, .{ .list = try v.series.expand(it.alloc()) }, depth);
    switch (v) {
        .int => |i| return .{ .int = i },
        .double => |d| return .{ .double = d },
        // A big integer crosses as its text.
        .big => return .{ .str = a.dupe(u8, try it.str(v)) catch return error.GroupFull },
        .str => |s| return .{ .str = a.dupe(u8, s) catch return error.GroupFull },
        .bytes => |b| return .{ .bytes = a.dupe(u8, b.data) catch return error.GroupFull },
        .series => unreachable,
        // A tensor on the GPU crosses with a copy of its elements.
        .tensor => |t| return .{ .tensor = .{ .dtype = t.dtype, .rank = t.rank, .shape = t.shape, .bytes = a.dupe(u8, try value.tensor.hostBytes(t, it.alloc())) catch return error.GroupFull } },
        .list => |l| {
            if (depth >= max_share_depth) {
                const s = try it.str(v);
                return .{ .str = a.dupe(u8, s) catch return error.GroupFull };
            }
            const items = l.items();
            var out: std.ArrayList(Shared) = std.ArrayList(Shared).initCapacity(a, items.len) catch return error.GroupFull;
            errdefer {
                var o: Shared = .{ .list = out };
                o.deinit(a);
            }
            for (items) |x| out.appendAssumeCapacity(try shareDepth(a, it, x, depth + 1));
            return .{ .list = out };
        },
    }
}

/// Makes a value in the heap of `it` from a shared tree.
pub fn unshare(it: *Interp, s: Shared) Allocator.Error!Value {
    return switch (s) {
        .int => |i| .{ .int = i },
        .double => |d| .{ .double = d },
        .str => |t| .{ .str = try it.alloc().dupe(u8, t) },
        .bytes => |t| try value.newBytes(it.alloc(), try it.alloc().dupe(u8, t)),
        .tensor => |t| blk: {
            const n = value.tensor.create(it.alloc(), t.dtype, t.shape[0..t.rank]) catch return error.OutOfMemory;
            @memcpy(n.bytes(), t.bytes);
            break :blk .{ .tensor = n };
        },
        .list => |l| blk: {
            const buf = try it.alloc().alloc(Value, l.items.len);
            for (l.items, buf) |x, *b| b.* = try unshare(it, x);
            break :blk try value.wrapList(it.alloc(), buf);
        },
    };
}

/// The error of a command whose group allocation failed.
pub fn groupFull(it: *Interp, e: ShareError) Error {
    return switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.GroupFull => it.failCode("THREAD MEMORY", "the threads used too much memory", .{}),
    };
}
