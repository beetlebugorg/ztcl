//! The tests of the collection of the GC objects of `ztcl::wasm`: a
//! loop that makes objects and keeps none runs in a small memory limit,
//! a list in a global and an object that Tcl holds stay, a cycle goes,
//! the reference of a deleted instance gives an error, the pins of Tcl
//! stop at the memory limit, and two runs use the same compute units.
//! The hex text came from `wasm-tools parse` of the text in the comment.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("../ztcl.zig");
const testing = std.testing;

// (module
//   (type $node (struct (field $next (ref null $node)) (field $v i64)))
//   (type $arr (array (mut i64)))
//   (global $keep (mut (ref null $node)) (ref.null $node))
//   (func (export "churn") (param i32) ...)   ;; n arrays of 1 KiB, keeps none
//   (func (export "keep") (param i32) ...)    ;; a list of n nodes in $keep
//   (func (export "sum") (result i64) ...)    ;; the sum of the list
//   (func (export "drop") ...)                ;; $keep to null
//   (func (export "cycles") (param i32) ...)  ;; n pairs of nodes, and an array each
//   (func (export "make") (param i64) (result (ref null $node)) ...)
//   (func (export "get") (param (ref null $node)) (result i64) ...))
const gc_mod = "0061736d010000000122075f026300007e005e7e0160017f006000017e60000060017e01630060016300017e03080702020304020506060701630001d0000b07330705636875726e0000046b65657000010373756d00020464726f700003066379636c65730004046d616b6500050367657400060aa8010717000340418001fb07011a200041016b210020000d000b0b1a00034023002000adfb00002400200041016b210020000d000b0b2d02016300017e23002100024003402000d10d0120012000fb0200017c21012000fb02000021000c000b0b20010b0600d00024000b2b010163000340d0004201fb0000210120014202fb00001a418001fb07011a200041016b210020000d000b0b0900d0002000fb00000b08002000fb0200010b006e046e616d65022506000100016e010100016e0202000170010173040200016e01016105010001760601000170031b04000100016c010100016c02020004646f6e6501016c040100016c040c0200046e6f6465010361727207070100046b6565700a0c01000200046e657874010176";

const Out = struct { text: []const u8, units: u64 };

fn run(script: []const u8, mem_limit: usize) !Out {
    var it: tcl.Interp = undefined;
    try it.init(testing.allocator);
    defer it.deinit();
    it.compute_limit = 100_000_000;
    it.mem_limit = mem_limit;
    const text = try std.mem.concat(testing.allocator, u8, &.{ "package require ztcl::wasm\nproc inst {} {ztcl::wasm instantiate [ztcl::wasm new [binary decode hex " ++ gc_mod ++ "]]}\nset g [inst]\n", script });
    defer testing.allocator.free(text);
    const out = if (it.eval(text)) |v| try it.str(v) else |e| blk: {
        if (e != error.TclError) return e;
        break :blk try std.fmt.allocPrint(it.alloc(), "!{s}", .{try it.str(it.result)});
    };
    return .{ .text = try testing.allocator.dupe(u8, out), .units = 100_000_000 - it.compute_limit };
}

fn expect(script: []const u8, mem_limit: usize, want: []const u8) !void {
    const got = try run(script, mem_limit);
    defer testing.allocator.free(got.text);
    try testing.expectEqualStrings(want, got.text);
}

test "ztcl::wasm: objects that no root reaches are freed (#2565)" {
    // 200 MiB of arrays in a limit of 8 MiB.
    try expect("ztcl::wasm call $g churn 200000; ztcl::wasm call $g cycles 100000; ztcl::wasm call $g churn 1", 8 << 20, "");
    // A list in a global stays, and goes after the global drops it.
    try expect(
        \\ztcl::wasm call $g keep 1000
        \\ztcl::wasm call $g churn 50000
        \\set a [ztcl::wasm call $g sum]
        \\ztcl::wasm call $g drop
        \\ztcl::wasm call $g churn 50000
        \\list $a [ztcl::wasm call $g sum]
    , 8 << 20, "500500 0");
}

test "ztcl::wasm: an object that Tcl holds stays while its instance lives (#2565)" {
    try expect(
        \\set o [ztcl::wasm call $g make 42]
        \\ztcl::wasm call $g churn 50000
        \\set a [ztcl::wasm call $g get $o]
        \\ztcl::wasm delete $g
        \\set h [inst]
        \\ztcl::wasm call $h churn 50000
        \\catch {ztcl::wasm call $h get $o} m
        \\list $a [string match {no object "wasmobj*": its instance was deleted} $m]
    , 8 << 20, "42 1");
    // Each object that Tcl holds counts: a loop stops at the limit.
    try expect("while 1 {lappend l [ztcl::wasm call $g make 1]}", 8 << 20, "!the script used too much memory");
}

test "ztcl::wasm: a collection uses the same compute units in each run (#2565)" {
    const s = "ztcl::wasm call $g keep 100; ztcl::wasm call $g churn 20000; ztcl::wasm call $g sum";
    const a = try run(s, 8 << 20);
    defer testing.allocator.free(a.text);
    const b = try run(s, 8 << 20);
    defer testing.allocator.free(b.text);
    try testing.expectEqualStrings("5050", a.text);
    try testing.expectEqualStrings(a.text, b.text);
    try testing.expectEqual(a.units, b.units);
}
