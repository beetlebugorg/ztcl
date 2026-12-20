//! The tests of the stack switching of `ztcl::wasm`: a generator, the
//! limits of a runaway module (the count and the memory of the live
//! continuations, and the depth of the resumes), an unhandled tag, and
//! the JIT, which does not take a module with continuations. The hex
//! text came from `wasm-tools parse` of the text in the comment.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("../ztcl.zig");
const mod = @import("module.zig");
const jit = @import("jit.zig");
const testing = std.testing;

// (module
//  (type $f (func)) (type $c (cont $f)) (tag $yield (param i32))
//  (func $gen (local $i i32)  ;; suspends 1 to 10
//    (loop $l (local.set $i (i32.add (local.get $i) (i32.const 1)))
//      (suspend $yield (local.get $i))
//      (br_if $l (i32.lt_u (local.get $i) (i32.const 10)))))
//  (func $one (suspend $yield (i32.const 0)))
//  (func $rec (resume $c (cont.new $c (ref.func $rec))))
//  (elem declare func $gen $one $rec)
//  (func (export "sum") (result i32) ...)  ;; resumes $gen to its end, adds the values
//  (func (export "leak") ...)  ;; resumes new continuations of $one, keeps each
//  (func (export "deep") (call $rec))
//  (func (export "unhandled") (suspend $yield (i32.const 1))))
const gen_mod = "0061736d010000000114056000005d0060017f006000017f6000027f6401030807000000030000000d030100020721040373756d0003046c65616b00040464656570000509756e68616e646c656400060907010300030001020a7d071901017f0340200041016a21002000e2002000410a490d000b0b06004100e2000b0900d202e001e301000b2b02016301017fd200e00121000240034002042000e301010000000c020b210020016a21010c000b0b20010b180003400204d201e001e301010000000c010b1a1a0c000b0b040010020b06004101e2000b0058046e616d65011003000367656e01036f6e650203726563020e020001000169030200016b010173031c03000100016c03030004646f6e6501016c020179040200016c0101790407020001660101630b080100057969656c64";

fn run(script: []const u8, mem_limit: usize) ![]const u8 {
    var it: tcl.Interp = undefined;
    try it.init(testing.allocator);
    defer it.deinit();
    it.compute_limit = 100_000_000;
    it.mem_limit = mem_limit;
    const text = try std.mem.concat(testing.allocator, u8, &.{ "package require ztcl::wasm\nset g [ztcl::wasm instantiate [ztcl::wasm new [binary decode hex " ++ gen_mod ++ "]]]\n", script });
    defer testing.allocator.free(text);
    const out = if (it.eval(text)) |v| try it.str(v) else |e| blk: {
        if (e != error.TclError) return e;
        break :blk try std.fmt.allocPrint(it.alloc(), "!{s}", .{try it.str(it.result)});
    };
    return testing.allocator.dupe(u8, out);
}

fn expect(script: []const u8, mem_limit: usize, want: []const u8) !void {
    const got = try run(script, mem_limit);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(want, got);
}

test "ztcl::wasm: a generator of continuations (#2553)" {
    try expect("list [ztcl::wasm call $g sum] [ztcl::wasm call $g sum]", 64 << 20, "55 55");
    try expect("lsearch -inline [dict get [ztcl::wasm info [ztcl::wasm new [binary decode hex " ++ gen_mod ++ "]]] features] stack_switching", 64 << 20, "stack_switching");
}

test "ztcl::wasm: an unhandled tag traps (#2553)" {
    try expect("catch {ztcl::wasm call $g unhandled} msg; set msg", 64 << 20, "wasm trap: unhandled tag");
}

test "ztcl::wasm: the limits of continuations (#2553)" {
    // Each continuation of the loop stays: the memory limit stops it.
    try expect("ztcl::wasm call $g leak", 8 << 20, "!the script used too much memory");
    // With room in memory, the cap of live continuations stops it.
    try expect("catch {ztcl::wasm call $g leak} msg; set msg", 512 << 20, "wasm trap: too many continuations");
    // Each resume nests one more: the depth limit stops it.
    try expect("catch {ztcl::wasm call $g deep} msg; set msg", 256 << 20, "wasm trap: call stack exhausted");
}

test "the JIT does not take a module with continuations (#2553)" {
    if (!jit.supported) return error.SkipZigTest;
    var bytes: [gen_mod.len / 2]u8 = undefined;
    _ = try std.fmt.hexToBytes(&bytes, gen_mod);
    var diag: mod.Diag = .{};
    const m = try mod.decode(testing.allocator, &bytes, &diag);
    defer m.deinit();
    try testing.expect(m.features.stack_switching);
    try testing.expect(try jit.compile(testing.allocator, m) == null);
}
