//! Tests with small modules that ask for much: memory or time that the
//! length of the file does not show, or a sleep with no end. Each module
//! is made here, byte by byte, as most of them are too long as text.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const exec = @import("exec.zig");
const module = @import("module.zig");
const testing = std.testing;
const gpa = testing.allocator;
const List = std.ArrayList(u8);

fn num(l: *List, value: usize) !void {
    var n = value;
    while (n > 127) : (n >>= 7) try l.append(gpa, @as(u8, @truncate(n & 127)) | 128);
    try l.append(gpa, @intCast(n));
}

/// Adds section `id` with a count and the bytes of `body`.
fn section(l: *List, id: u8, count: usize, body: []const u8) !void {
    var b: List = .empty;
    defer b.deinit(gpa);
    try num(&b, count);
    try b.appendSlice(gpa, body);
    try l.append(gpa, id);
    try num(l, b.items.len);
    try l.appendSlice(gpa, b.items);
}

fn begin() !List {
    var l: List = .empty;
    try l.appendSlice(gpa, "\x00asm\x01\x00\x00\x00");
    return l;
}

const no_type = "\x60\x00\x00";
const run_export = "\x03run\x00\x00";

fn decode(bytes: []const u8, a: std.mem.Allocator, diag: *module.Diag) !*module.Module {
    return module.decode(a, bytes, diag);
}

/// Adds `n` types that each have two params of the type before.
fn chain(b: *List, first: usize, n: usize) !void {
    for (first..first + n) |i| {
        try b.appendSlice(gpa, "\x60\x02");
        for (0..2) |_| {
            // A signed number: a last byte with its bit 6 set is negative.
            try b.append(gpa, 0x63);
            try b.appendSlice(gpa, &.{ @as(u8, @intCast((i - 1) & 127)) | 128, @intCast((i - 1) >> 7) });
        }
        try b.append(gpa, 0);
    }
}

test "a chain of types that each name the one before two times has short keys" {
    var types: List = .empty;
    defer types.deinit(gpa);
    // Two chains with the same types, and a third from another start.
    try types.appendSlice(gpa, no_type);
    try chain(&types, 1, 40);
    try types.appendSlice(gpa, no_type);
    try chain(&types, 42, 40);
    try types.appendSlice(gpa, "\x60\x01\x7f\x00");
    try chain(&types, 83, 40);
    var m = try begin();
    defer m.deinit(gpa);
    try section(&m, 1, 123, types.items);
    // The keys fit in this memory only when each one is short.
    const room = try gpa.alloc(u8, 4 << 20);
    defer gpa.free(room);
    var fixed: std.heap.FixedBufferAllocator = .init(room);
    var diag: module.Diag = .{};
    const x = try decode(m.items, fixed.allocator(), &diag);
    defer x.deinit();
    for (0..41) |i| {
        try testing.expect(x.types[i].eql(x.types[41 + i]));
        try testing.expect(!x.types[i].eql(x.types[82 + i]));
        if (i > 0) try testing.expect(!x.types[i].eql(x.types[i - 1]));
    }
}

test "a count that the section can not hold takes no memory" {
    for ([_][]const u8{ "\x01", "\x02", "\x03", "\x04", "\x05", "\x06", "\x07", "\x09", "\x0a", "\x0b", "\x0d" }) |id| {
        // 100,000,000 items, and no byte of one. The section of elements
        // has it a second time, as the count of its first segment.
        for ([_][]const u8{ "", "\x01\x00\x80\xc2\xd7\x2f" }, [_]usize{ 100_000_000, 1 }) |body, count| {
            var m = try begin();
            defer m.deinit(gpa);
            try section(&m, id[0], count, body);
            const room = try gpa.alloc(u8, 256 << 10);
            defer gpa.free(room);
            var fixed: std.heap.FixedBufferAllocator = .init(room);
            var diag: module.Diag = .{};
            if (decode(m.items, fixed.allocator(), &diag)) |x| x.deinit() else |e| try testing.expect(e != error.OutOfMemory);
        }
    }
}

test "the locals of all functions together have a limit" {
    // Each body states 50,000 locals in 7 bytes.
    const body = "\x06\x01\xd0\x86\x03\x7f\x0b";
    for ([_]usize{ 199, 201 }) |n| {
        var m = try begin();
        defer m.deinit(gpa);
        var funcs: List = .empty;
        defer funcs.deinit(gpa);
        var code: List = .empty;
        defer code.deinit(gpa);
        for (0..n) |_| {
            try funcs.append(gpa, 0);
            try code.appendSlice(gpa, body);
        }
        try section(&m, 1, 1, no_type);
        try section(&m, 3, n, funcs.items);
        try section(&m, 10, n, code.items);
        var diag: module.Diag = .{};
        if (n < 200) {
            const x = try decode(m.items, gpa, &diag);
            x.deinit();
        } else {
            try testing.expectError(error.Invalid, decode(m.items, gpa, &diag));
            try testing.expectEqualStrings("too many locals for the engine", diag.msg);
        }
    }
}

test "each function keeps the types of its own locals" {
    var m = try begin();
    defer m.deinit(gpa);
    try section(&m, 1, 1, no_type);
    try section(&m, 3, 2, "\x00\x00");
    // The JIT reads the types after all bodies: one i64, then two v128.
    try section(&m, 10, 2, "\x04\x01\x01\x7e\x0b" ++ "\x04\x01\x02\x7b\x0b");
    var diag: module.Diag = .{};
    const x = try decode(m.items, gpa, &diag);
    defer x.deinit();
    try testing.expectEqualSlices(module.ValType, &.{.i64}, x.funcs[0].local_types);
    try testing.expectEqualSlices(module.ValType, &.{ .v128, .v128 }, x.funcs[1].local_types);
}

fn no(_: ?*anyopaque, more: usize) bool {
    return more < 1 << 20;
}

test "the memory hook is asked for the table of a new instance" {
    var m = try begin();
    defer m.deinit(gpa);
    // One table with 10,000,000 places: 80 MB from 5 bytes.
    try section(&m, 4, 1, "\x70\x00\x80\xad\xe2\x04");
    var diag: module.Diag = .{};
    const x = try decode(m.items, gpa, &diag);
    defer x.deinit();
    var s: exec.Store = .init(gpa);
    s.fixUnits();
    defer s.deinit();
    s.grow_hook = .{ .ctx = null, .fits = no };
    try testing.expectError(error.OutOfMemory, s.instantiate(x, &.{}));
}

fn give(p: ?*anyopaque) u64 {
    const left: *u32 = @ptrCast(@alignCast(p.?));
    if (left.* == 0) return 0;
    left.* -= 1;
    return 1000;
}

test "a wait with no end asks for more units, so it ends as a loop does" {
    if (!@import("../thread.zig").supported) return error.SkipZigTest;
    var m = try begin();
    defer m.deinit(gpa);
    try section(&m, 1, 1, no_type);
    try section(&m, 3, 1, "\x00");
    try section(&m, 5, 1, "\x03\x01\x01"); // a shared memory of one page
    try section(&m, 7, 1, run_export);
    // memory.atomic.wait32 on address 0, which has 0, with the timeout -1
    try section(&m, 10, 1, "\x0d\x00\x41\x00\x41\x00\x42\x7f\xfe\x01\x02\x00\x1a\x0b");
    var diag: module.Diag = .{};
    const x = try decode(m.items, gpa, &diag);
    defer x.deinit();
    var s: exec.Store = .init(gpa);
    s.fixUnits();
    defer s.deinit();
    var left: u32 = 3;
    s.more_units = .{ .ctx = &left, .give = give };
    s.units.* = 0;
    const inst = try s.instantiate(x, &.{});
    // The wait is in the table of waiters of the process: twice, so that
    // the first one left it.
    for (0..2) |_| {
        left = 3;
        s.units.* = 0;
        try testing.expectError(error.ComputeLimit, s.invoke(inst.exportOf("run").?.func, &.{}, &.{}));
    }
}

test "a new object uses units for its bytes" {
    var m = try begin();
    defer m.deinit(gpa);
    // An array type, and a function that makes an array of 1,000,000.
    try section(&m, 1, 2, no_type ++ "\x5e\x78\x01");
    try section(&m, 3, 1, "\x00");
    try section(&m, 7, 1, run_export);
    try section(&m, 10, 1, "\x0a\x00\x41\xc0\x84\x3d\xfb\x07\x01\x1a\x0b");
    var diag: module.Diag = .{};
    const x = try decode(m.items, gpa, &diag);
    defer x.deinit();
    var s: exec.Store = .init(gpa);
    s.fixUnits();
    defer s.deinit();
    const inst = try s.instantiate(x, &.{});
    const f = inst.exportOf("run").?.func;
    s.units.* = 1000;
    try testing.expectError(error.ComputeLimit, s.invoke(f, &.{}, &.{}));
    s.units.* = 3000;
    try s.invoke(f, &.{}, &.{});
}
