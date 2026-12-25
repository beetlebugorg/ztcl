// Copyright (c) 2026 Jeremy Collins
// SPDX-License-Identifier: BSD-2-Clause
//! The WebAssembly engine for a Zig program, with no interpreter of Tcl:
//! the root of the module `wasm`.
//!
//!     const wasm = @import("wasm");
//!     var diag: wasm.Diag = .{};
//!     const m = try wasm.decode(gpa, bytes, &diag);
//!     var store: wasm.Store = .init(gpa);
//!     store.fixUnits();
//!     const inst = try store.instantiate(m, imports);
//!     try store.invoke(inst.exportOf("run").?.func, &.{7}, &results);
//!
//! `Store.addHost` makes a function for `imports`, `Store.grow_hook` limits
//! the memory, and `Store.more_units` ends a call that takes too long. One
//! thread at a time uses a store. The text of an error is `trapText`,
//! `Store.link_msg`, or `Diag`. The file is in `src/`, as the engine imports
//! the JIT of `src/jit/`.

const exec = @import("wasmrt/exec.zig");
const module = @import("wasmrt/module.zig");

pub const decode = module.decode;
pub const Diag = module.Diag;
pub const Module = module.Module;
pub const FuncType = module.FuncType;
pub const ValType = module.ValType;
pub const Store = exec.Store;
pub const Instance = exec.Instance;
pub const Memory = exec.Memory;
pub const Extern = exec.Extern;
pub const Host = exec.Host;
pub const GrowHook = exec.GrowHook;
pub const MoreUnits = exec.MoreUnits;
pub const Error = exec.Error;
pub const trapText = exec.trapText;
pub const page = exec.page;

const std = @import("std");
const testing = std.testing;

// (module (import "env" "cb" (func $cb (param i32) (result i32))) (memory (export "memory") 1 100)
//   (func (export "spin") (loop br 0))
//   (func (export "grow") (param i32) (result i32) local.get 0 memory.grow)
//   (func (export "twice") (param i32) (result i32) local.get 0 call $cb i32.const 2 i32.mul))
const test_module = "0061736d0100000001090260017f017f600000020a0103656e760263620000030403010000050401010164072004066d656d6f72790200047370696e00010467726f77000205747769636500030a1a03070003400c000b0b0600200040000b09002000100041026c0b";

const Watch = struct {
    stop: std.atomic.Value(bool) = .init(false),
    asked: std.atomic.Value(u32) = .init(0),

    fn give(p: ?*anyopaque) u64 {
        const w: *Watch = @ptrCast(@alignCast(p.?));
        _ = w.asked.fetchAdd(1, .monotonic);
        return if (w.stop.load(.acquire)) 0 else 10_000;
    }
    /// Ends the call of the other thread after it asked 3 times.
    fn end(w: *Watch) void {
        while (w.asked.load(.monotonic) < 3) std.atomic.spinLoopHint();
        w.stop.store(true, .release);
    }
};
fn plusOne(_: ?*anyopaque, _: *Store, args: []const u64, results: []u64) Error!void {
    results[0] = args[0] + 1;
}
fn noMore(_: ?*anyopaque, _: usize) bool {
    return false;
}

test "a Zig program runs a module, stops its loop from another thread, and limits its memory" {
    var bytes: [test_module.len / 2]u8 = undefined;
    _ = try std.fmt.hexToBytes(&bytes, test_module);
    var diag: Diag = .{};
    const m = try decode(testing.allocator, &bytes, &diag);
    defer m.deinit();
    var store: Store = .init(testing.allocator);
    store.fixUnits();
    defer store.deinit();
    const cb = try store.addHost(m.types[m.imports[0].desc.func], .{ .ctx = null, .call = plusOne });
    const inst = try store.instantiate(m, &.{.{ .func = cb }});
    var result: [1]u64 = undefined;
    try store.invoke(inst.exportOf("twice").?.func, &.{20}, &result);
    try testing.expectEqual(@as(u64, 42), result[0]);

    try store.invoke(inst.exportOf("grow").?.func, &.{1}, &result);
    try testing.expectEqual(@as(u64, 1), result[0]);
    store.grow_hook = .{ .ctx = null, .fits = noMore };
    try store.invoke(inst.exportOf("grow").?.func, &.{1}, &result);
    try testing.expectEqual(@as(u64, 0xffff_ffff), result[0]);
    try testing.expectEqual(@as(usize, 2 * 65536), inst.memory().?.bytes.len);
    store.grow_hook = null;

    // The loop calls nothing, so only the count of units stops it.
    var watch: Watch = .{};
    store.more_units = .{ .ctx = &watch, .give = Watch.give };
    store.units.* = 0;
    const other = try std.Thread.spawn(.{}, Watch.end, .{&watch});
    defer other.join();
    try testing.expectError(error.ComputeLimit, store.invoke(inst.exportOf("spin").?.func, &.{}, &.{}));
    // The next call runs again.
    watch.stop.store(false, .release);
    try store.invoke(inst.exportOf("twice").?.func, &.{1}, &result);
    try testing.expectEqual(@as(u64, 4), result[0]);
}

test {
    _ = @import("wasmrt/limit_tests.zig");
}
