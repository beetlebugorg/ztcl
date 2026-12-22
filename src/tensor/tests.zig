//! Tests of the tensor value and of `ztcl::tensor`: the string form, the
//! value semantics, the checks of each entry point, the compute limit,
//! the memory limit, the copy to another thread, and `compact`.
//!
//! Each test runs Tcl scripts in a new interpreter and compares the
//! result text.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("../ztcl.zig");
const value = @import("../value.zig");
const thread = @import("../thread.zig");

const on = @import("build_options").mod_tensor;

fn run(it: *tcl.Interp, script: []const u8) ![]const u8 {
    if (it.eval(script)) |v| return it.str(v) else |e| {
        if (e != error.TclError) return e;
        return std.fmt.allocPrint(it.alloc(), "!{s}", .{try it.str(it.result)});
    }
}

fn evalAll(cases: []const [2][]const u8) !void {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.compute_limit = 50_000_000;
    _ = try it.eval("package require ztcl::tensor");
    for (cases) |c| {
        // The script runs in the namespace of the commands, so `add` is
        // `ztcl::tensor::add`.
        var text: std.ArrayList(u8) = .empty;
        try text.appendSlice(it.alloc(), "namespace eval ::ztcl::tensor ");
        try value.appendElement(it.alloc(), &text, c[0], false);
        const got = try run(&it, text.items);
        std.testing.expectEqualStrings(c[1], got) catch |e| {
            std.debug.print("script: {s}\n", .{c[0]});
            return e;
        };
    }
}

test "the string form of a tensor reads back to the same bits" {
    if (!on) return;
    try evalAll(&.{
        .{ "set a [of {{1 2 3} {4 5 6}}]", "tensor f32 {2 3} {1.0 2.0 3.0 4.0 5.0 6.0}" },
        .{ "list [llength $a] [lindex $a 1] [lindex $a 2]", "4 f32 {2 3}" },
        .{ "equal $a [string trim \" $a \"]", "1" },
        .{ "of 0.1", "tensor f32 {} 0.1" },
        .{ "flat [of 0.1]", "0.10000000149011612" },
        .{ "div [of {1 -1 0}] [of {0 0 0}]", "tensor f32 3 {Inf -Inf NaN}" },
        .{ "set n [div [of {0} -dtype f64] [of {0} -dtype f64]]; equal $n [string range $n 0 end]", "1" },
        .{ "set r [rand {50 7} -seed 4 -dtype f64 -lo -1e300 -hi 1e300]; equal $r \"$r\"", "1" },
        .{ "set r [randn {300} -seed 5]; equal $r [lrange $r 0 end]", "1" },
        .{ "of {7 -8} -dtype i32", "tensor i32 2 {7 -8}" },
        .{ "of {010 0x10 1e2}", "tensor f32 3 {8.0 16.0 100.0}" },
        .{ "shape [of {}]", "0" },
        .{ "check {tensor f32 {2 2} {1 2 3}}", "!tensor: the shape {2 2} of f32 needs 4 values (16 bytes), and the value has 3" },
        .{ "check {tensor q8 {} 1}", "!tensor: unknown dtype \"q8\": use f32, f64, or i32" },
        .{ "check {tensor f32 {1 1 1 1 1 1 1 1 1} 1}", "!tensor: the rank limit is 8" },
        .{ "check {tensor f32 {-1} {}}", "!tensor: bad shape \"-1\"" },
        .{ "check {a b c}", "!not a tensor" },
        .{ "check \"{\"", "!not a tensor" },
        .{ "check {tensor i32 1 2.5}", "!tensor: expected an integer but got \"2.5\"" },
        .{ "check {tensor i32 1 9999999999}", "!tensor: the integer 9999999999 is out of the range of i32" },
    });
}

test "a seed is a pattern of 64 bits (#2599)" {
    if (!on) return;
    for ([_]tcl.interp.TclVersion{ .v8_6, .v9_1 }) |v| {
        var it: tcl.Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        try it.setTclVersion(v);
        try std.testing.expectEqualStrings("1 1 1 1", try run(&it,
            \\package require ztcl::tensor
            \\namespace eval ::ztcl::tensor {
            \\    set r {}
            \\    foreach s {14695981039346656037 -3750763034362895579} {
            \\        lappend r [equal [rand 4 -seed 0xcbf29ce484222325] [rand 4 -seed $s]]
            \\        lappend r [equal [perm 9 0xcbf29ce484222325] [perm 9 $s]]
            \\    }
            \\    set r
            \\}
        ));
    }
}

test "a command gives a new tensor and does not change its operands" {
    if (!on) return;
    try evalAll(&.{
        .{ "set a [of {{1 2 3} {4 5 6}}]; set b $a; set c [add $a 1]; list [equal $a $b] [flat $a] [flat $c]", "1 {1.0 2.0 3.0 4.0 5.0 6.0} {2.0 3.0 4.0 5.0 6.0 7.0}" },
        .{ "set r [reshape $a {3 -1}]; set s [neg $r]; list [shape $a] [flat $a] [shape $r]", "{2 3} {1.0 2.0 3.0 4.0 5.0 6.0} {3 2}" },
        .{ "flat [matmul $a [transpose $a]]", "14.0 32.0 32.0 77.0" },
        .{ "tolist [mul $a [of {1 10 100}]]", "{1.0 20.0 300.0} {4.0 50.0 600.0}" },
        .{ "tolist [sub $a [of {1 4} -shape {2 1}]]", "{0.0 1.0 2.0} {0.0 1.0 2.0}" },
        .{ "flat [div [of {7 -7 5} -dtype i32] [of {2 2 0} -dtype i32]]", "3 -3 0" },
        .{ "flat [sum $a -axis 0]", "5.0 7.0 9.0" },
        .{ "list [flat [max $a -axis 1]] [flat [argmax $a -axis -1]] [dtype [argmax $a]]", "{3.0 6.0} {2 2} i32" },
        .{ "tolist [sumto $a {1 3}]", "{5.0 7.0 9.0}" },
        .{ "tolist [expand [of {1 2 3}] {2 3}]", "{1.0 2.0 3.0} {1.0 2.0 3.0}" },
        .{ "flat [pick $a [of {2 0} -dtype i32]]", "3.0 4.0" },
        .{ "tolist [unpick [of {7 8}] {2 0} {2 3}]", "{0.0 0.0 7.0} {8.0 0.0 0.0}" },
        .{ "tolist [onehot {1 0} 3 i32]", "{0 1 0} {1 0 0}" },
        .{ "tolist [slice $a * {1 2}]", "{2.0 3.0} {5.0 6.0}" },
        .{ "tolist [slice $a end end-1]", "5.0" },
        .{ "tolist [rows $a 1 1]", "{4.0 5.0 6.0}" },
        .{ "tolist [gather $a [of {1 0 1} -dtype i32]]", "{4.0 5.0 6.0} {1.0 2.0 3.0} {4.0 5.0 6.0}" },
        .{ "shape [concat $a $a]", "4 3" },
        .{ "flat [cast [of {1.7 -1.7 1e30}] i32]", "1 -1 2147483647" },
        .{ "equal [axpby 2 $a -0.5 $a] [sub [mul $a 2] [mul $a 0.5]]", "1" },
        .{ "equal [fromrows f32 3 [rowbytes $a]] $a", "1" },
        .{ "equal [raw f32 {2 3} [bytes $a]] $a", "1" },
        .{ "flat [frombytes [binary format c3 {0 -1 2}] 3 0.5]", "0.0 127.5 1.0" },
        .{ "item [rand 1 -seed 0 -dtype f64]", "0.8833108082136426" },
        .{ "lsort -integer [flat [perm 10 1]]", "0 1 2 3 4 5 6 7 8 9" },
        .{ "item [sum [of {1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17} -dtype f64] -fast]", "153.0" },
    });
}

test "each entry point checks its shapes, indices, and dtypes" {
    if (!on) return;
    try evalAll(&.{
        .{ "set a [of {{1 2 3} {4 5 6}}]; add $a [of {1 2}]", "!tensor: the shapes {2 3} and {2} do not broadcast" },
        .{ "add $a [ones {2 3} f64]", "!tensor add: the dtypes f32 and f64 differ" },
        .{ "add 1 2", "!tensor add: one operand must be a tensor" },
        .{ "matmul $a $a", "!tensor matmul: the shapes {2 3} and {2 3} do not match" },
        .{ "exp [ones 2 i32]", "!tensor exp: the operation needs a float dtype" },
        .{ "pick $a {3 0}", "!tensor pick: index out of range" },
        .{ "pick $a {-1 0}", "!tensor pick: index out of range" },
        .{ "pick $a {0}", "!tensor pick: the command needs a matrix and one i32 index for each row" },
        .{ "unpick [of {7 8}] {2 3} {2 3}", "!tensor unpick: index out of range" },
        .{ "onehot {5} 3", "!tensor onehot: index out of range" },
        .{ "gather $a {2}", "!tensor gather: row 2 is outside 0..1" },
        .{ "slice $a 2", "!tensor slice: range \"2\" is outside axis 0 of size 2" },
        .{ "slice $a 0 0 0", "!tensor slice: 3 ranges for rank 2" },
        .{ "rows $a 1 2", "!tensor rows: 1..2 is outside 0..1" },
        .{ "reshape $a {4 2}", "!tensor reshape: {2 3} has 6 elements, and {4 2} has 8" },
        .{ "reshape $a {4 -1}", "!tensor reshape: {2 3} does not fit {4 -1}" },
        .{ "max [of {}]", "!tensor max: the axis is empty" },
        .{ "sum $a -axis 2", "!tensor sum: axis is outside the rank 2" },
        .{ "sum $a -axis 0 -fast", "!tensor sum: -fast needs the sum of all elements" },
        .{ "zeros {65536 65536 65536 65536 65536}", "!tensor: the shape {65536 65536 65536 65536 65536} is too large" },
        .{ "raw f32 2 abc", "!tensor raw: the shape {2} of f32 needs 8 bytes, and the value has 3" },
        .{ "frombytes abc 4", "!tensor frombytes: the shape {4} needs 4 bytes" },
        .{ "fromrows f32 3 {abc}", "!tensor fromrows: row 0 has 3 bytes, and a row needs 12" },
        .{ "softmax [ones 3]", "!tensor softmax: the command needs rank 2 or more" },
        .{ "softmax [ones {2 0}]", "!tensor softmax: the rows are empty" },
        .{ "item $a", "!tensor item: the tensor has 6 elements" },
        .{ "perm -1 0", "!tensor perm: the count -1 is out of range" },
        .{ "concat $a [ones {2 2}]", "!tensor concat: the tensors differ in dtype or row shape" },
        .{ "shape [matmul [zeros {0 3}] [zeros {3 0}]]", "0 0" },
        .{ "flat [add [zeros 0] 1]", "" },
    });
}

test "a kernel gives the same bits on the reference path and the compiled path" {
    if (!on) return;
    try evalAll(&.{
        .{ "set x [randn {3000} -seed 9 -dtype f32]; set y [rand {3000} -seed 3 -dtype f32]; set e {$x / (1 + exp(-$x)) + 0.5 * $y * $y}", "$x / (1 + exp(-$x)) + 0.5 * $y * $y" },
        .{ "equal [map -interp {x y} $e $x $y] [map -compiled {x y} $e $x $y]", "1" },
        .{ "equal [map -interp -dtype f64 {x y} $e $x $y] [map -compiled -dtype f64 {x y} $e $x $y]", "1" },
        .{ "set m [of {{1 2 3} {4 5 6}}]; map {a b} {$a > 2 ? $a * $b : -$a} $m [of {10 20 30}]", "tensor f32 {2 3} {-1.0 -2.0 90.0 40.0 100.0 180.0}" },
        .{ "map -interp {a b} {$a > 2 ? $a * $b : -$a} $m [of {10 20 30}]", "tensor f32 {2 3} {-1.0 -2.0 90.0 40.0 100.0 180.0}" },
        .{ "map {a} {clamp($a, 2, 5)} $m", "tensor f32 {2 3} {2.0 2.0 3.0 4.0 5.0 5.0}" },
        .{ "kernel swish {x} {$x / (1 + exp(-$x))}; equal [swish $x] [map -interp {x} {$x / (1 + exp(-$x))} $x]", "1" },
        .{ "kernel axpy {a x y} {$a * $x + $y} -dtype f64; axpy 2 [of {1 2}] [of {3 4}]", "tensor f64 2 {5.0 8.0}" },
        .{ "map -compiled {x} {[string length $x]} $m", "!tensor kernel map, line 1: \"string\" is not allowed in a point proc" },
        .{ "map {x} {[string length $x]} [of {1.5 20}]", "tensor f32 2 {3.0 4.0}" },
        .{ "map {x y} {$x} $m", "!tensor map: 2 parameters and 1 arguments" },
        .{ "map {x} {$x} 1", "!tensor map: one argument must be a tensor" },
        .{ "map {x y} {$x + $y} $m [of {1 2}]", "!tensor: the shapes {2 3} and {2} do not broadcast" },
    });
}

test "a kernel charges compute units by the shape" {
    if (!on) return;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval("package require ztcl::tensor; set a [ztcl::tensor zeros {64 64}]");
    it.compute_limit = 1_000_000;
    _ = try it.eval("ztcl::tensor shape $a");
    const base = 1_000_000 - it.compute_limit;
    it.compute_limit = 1_000_000;
    _ = try it.eval("ztcl::tensor matmul $a $a");
    const used = 1_000_000 - it.compute_limit - base;
    // 64 * 64 * 64 + 64 * 64 operations of 8 bytes each, in units of
    // 4,096 bytes, more than a command with no kernel.
    const w = value.tensor.work;
    try std.testing.expectEqual(@as(u64, (64 * 64 * 64 * w.madd + 64 * 64 * w.copy) / 4096), used);
    it.compute_limit = 100;
    try std.testing.expectError(error.TclError, it.eval("ztcl::tensor matmul $a $a"));
    try std.testing.expectEqualStrings("compute limit reached", try it.str(it.result));
}

test "the memory limit counts the elements of a tensor" {
    if (!on) return;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval("package require ztcl::tensor");
    const before = it.memUsed();
    _ = try it.eval("set big [ztcl::tensor zeros {1024 1024} f64]");
    try std.testing.expect(it.memUsed() >= before + 8 * 1024 * 1024);
    it.mem_limit = it.memUsed() + (1 << 20);
    try std.testing.expectError(error.TclError, it.eval("set l {}; while 1 {lappend l [ztcl::tensor zeros {1024 1024} f64]}"));
    try std.testing.expectEqualStrings("the script used too much memory", try it.str(it.result));
}

test "a tensor goes to another thread as data and compact keeps it" {
    if (!on) return;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const v = try it.eval("package require ztcl::tensor; ztcl::tensor randn {3 5} -seed 2 -dtype f64");
    const text = try std.testing.allocator.dupe(u8, try it.str(v));
    defer std.testing.allocator.free(text);
    var s = try thread.share(std.testing.allocator, &it, v);
    defer s.deinit(std.testing.allocator);
    try std.testing.expect(s == .tensor);
    var other: tcl.Interp = undefined;
    try other.init(std.testing.allocator);
    defer other.deinit();
    const back = try thread.unshare(&other, s);
    try std.testing.expect(back == .tensor);
    try std.testing.expectEqualStrings(text, try other.str(back));
    // The bytes of the isolation protocol read back to the same tensor.
    const iso = @import("../isoproto.zig");
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(std.testing.allocator);
    try iso.encodeValue(std.testing.allocator, &out, v, 0, &it, struct {
        fn f(i: *tcl.Interp, x: value.Value) std.mem.Allocator.Error![]const u8 {
            return i.str(x);
        }
    }.f);
    var r: iso.Reader = .{ .b = out.items };
    const dec = try iso.decodeValue(other.alloc(), &r, 0);
    try std.testing.expectEqualStrings(text, try other.str(dec));
    // A byte count that is not the count of the shape is an error.
    out.items[11] ^= 1;
    var r2: iso.Reader = .{ .b = out.items };
    try std.testing.expectError(error.Protocol, iso.decodeValue(other.alloc(), &r2, 0));
    // `compact` copies a tensor in a variable and a tensor in a root.
    _ = try it.eval("set keep [ztcl::tensor of {1 2 3} -dtype i32]");
    var roots = [_]value.Value{v};
    try it.compact(&roots, .{});
    try std.testing.expect(roots[0] == .tensor);
    try std.testing.expectEqualStrings(text, try it.str(roots[0]));
    try std.testing.expectEqualStrings("tensor i32 3 {1 2 3}", try it.str(try it.eval("set keep")));
}

test "a shape with a 0 and large sizes is too large (review 1)" {
    if (!on) return;
    try evalAll(&.{
        .{ "zeros {0 4294967295 4294967295 4294967295}", "!tensor: the shape {0 4294967295 4294967295 4294967295} is too large" },
        .{ "rowbytes {tensor f32 {0 4294967295 4294967295 4294967295} {}}", "!tensor: the shape {0 4294967295 4294967295 4294967295} is too large" },
        .{ "gather [zeros {0 4294967295 4294967295}] {}", "!tensor: the shape {0 4294967295 4294967295} is too large" },
        .{ "shape [zeros {0 4294967295 1000}]", "0 4294967295 1000" },
        .{ "shape [transpose [zeros {4294967295 0}]]", "0 4294967295" },
        .{ "shape [sum [zeros {0 4294967295 1000}] -axis 1]", "0 1000" },
        .{ "llength [rowbytes [zeros {0 4294967295 1000}]]", "0" },
    });
    const iso = @import("../isoproto.zig");
    // dtype f32, rank 4, the sizes, and a byte count of 0.
    var b: [3 + 16 + 8]u8 = @splat(0);
    b[0] = 't';
    b[2] = 4;
    for (0..3) |i| @memset(b[7 + 4 * i ..][0..4], 0xff);
    var r: iso.Reader = .{ .b = &b };
    try std.testing.expectError(error.Protocol, iso.decodeValue(std.testing.allocator, &r, 0));
}

test "an end index with a large offset is an error (review 2)" {
    if (!on) return;
    try evalAll(&.{
        .{ "slice [zeros 4] {end--9223372036854775808}", "!tensor slice: bad index \"end--9223372036854775808\"" },
        .{ "slice [zeros 4] {end+9223372036854775807}", "!tensor slice: bad index \"end+9223372036854775807\"" },
        .{ "flat [slice [of {1 2 3 4}] {end-1}]", "3.0" },
    });
}

test "the text of a tensor is kept only in the heap of its interpreter (review 3)" {
    if (!on) return;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const v = try it.eval("package require ztcl::tensor; ztcl::tensor of {1 2 3}");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    const s1 = try value.listToString(arena.allocator(), &.{v});
    try std.testing.expectEqualStrings("{tensor f32 3 {1.0 2.0 3.0}}", s1);
    try std.testing.expect(v.tensor.str == null);
    arena.deinit();
    try std.testing.expectEqualStrings("tensor f32 3 {1.0 2.0 3.0}", try it.str(v));
    try std.testing.expect(v.tensor.str != null);
}

test "each operation has its own cost (review 4)" {
    if (!on) return;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval("package require ztcl::tensor; set a [ztcl::tensor rand 100000 -dtype f64]");
    const w = value.tensor.work;
    const Case = struct { []const u8, u64 };
    for ([_]Case{
        .{ "ztcl::tensor add $a $a", 100000 * w.cheap },
        .{ "ztcl::tensor pow $a $a", 100000 * w.pow },
        .{ "ztcl::tensor exp $a", 100000 * w.math },
        .{ "ztcl::tensor map {x} {sin($x)} $a", 100000 * (3 * w.copy + w.math) },
        .{ "ztcl::tensor sqrt $a", 100000 * w.div },
        .{ "ztcl::tensor zeros 100000", 100000 * w.copy },
    }) |c| {
        it.compute_limit = 1 << 40;
        _ = try it.eval("ztcl::tensor shape $a");
        const base = (1 << 40) - it.compute_limit;
        it.compute_limit = 1 << 40;
        _ = try it.eval(c[0]);
        try std.testing.expectEqual(c[1] / 4096, (1 << 40) - it.compute_limit - base);
    }
    try std.testing.expect(w.math > w.cheap);
}

test "compact keeps one copy of a tensor and of the elements of a view (review 5)" {
    if (!on) return;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval("package require ztcl::tensor; set z [ztcl::tensor zeros 100000]; set l [lrepeat 1000 $z]; set r [ztcl::tensor reshape $z {1000 100}]");
    try it.compact(&.{}, .{});
    const used = it.memUsed();
    // 1,000 copies of 400,000 bytes would need 400 MB.
    try std.testing.expect(used < 8 << 20);
    const l = try it.eval("set l");
    const items = try it.list(l);
    try std.testing.expect(items[0].tensor == items[999].tensor);
    const z = try it.eval("set z");
    const r = try it.eval("set r");
    try std.testing.expect(z.tensor.data == r.tensor.data);
}

test "a NaN that a kernel makes is the plain NaN (review 6)" {
    if (!on) return;
    try evalAll(&.{
        .{ "sqrt {tensor f32 1 -1}", "tensor f32 1 NaN" },
        .{ "sub [of {Inf} -dtype f64] [of {Inf} -dtype f64]", "tensor f64 {} NaN" },
        .{ "binary encode hex [bytes [log {tensor f32 1 -1}]]", "0000c07f" },
        .{ "cast [div [of 0 -dtype f64] [of 0 -dtype f64]] f32", "tensor f32 {} NaN" },
        .{ "check {tensor f32 1 NaN(0xffc00001)}", "tensor f32 1 NaN(0xffc00001)" },
        .{ "add {tensor f32 1 NaN(0xffc00001)} 0", "tensor f32 1 NaN" },
    });
}

test "map gives the domain error of Tcl on each path, with one charge (review 7)" {
    if (!on) return;
    try evalAll(&.{
        .{ "map -compiled {a} {sqrt($a)} [of {-1 4}]", "!domain error: argument not in valid range" },
        .{ "map -interp {a} {sqrt($a)} [of {-1 4}]", "!domain error: argument not in valid range" },
        .{ "map {a} {pow(-8, 1.0 / 3) + $a} [of {1}]", "!domain error: argument not in valid range" },
        .{ "map {a} {$a > 0 ? sqrt($a) : 0} [of {-1 4}]", "tensor f32 2 {0.0 2.0}" },
        .{ "map {a} {1 / 0 + $a} [of {1}]", "!divide by zero" },
    });
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval("package require ztcl::tensor; set a [ztcl::tensor rand 20000 -dtype f64]");
    var used: [2]u64 = undefined;
    for ([_][]const u8{ "ztcl::tensor map -compiled {x} {sin($x) + $x} $a", "ztcl::tensor map -interp {x} {sin($x) + $x} $a" }, 0..) |script, i| {
        it.compute_limit = 1 << 40;
        _ = try it.eval(script);
        used[i] = (1 << 40) - it.compute_limit;
    }
    try std.testing.expectEqual(used[0], used[1]);
}

test "tensor is is gone, and a number has one sign (reviews 8 and 9)" {
    if (!on) return;
    try evalAll(&.{
        .{ "catch {ztcl::tensor is [zeros 1]} m; string match {unknown or ambiguous subcommand ?is?*} $m", "1" },
        .{ "check {tensor f32 {} ++1}", "!tensor: expected a number but got \"++1\"" },
        .{ "check {tensor f32 {} +-inf}", "!tensor: expected a number but got \"+-inf\"" },
        .{ "check {tensor f32 {} -inf}", "tensor f32 {} -Inf" },
    });
}

test "an i32 mean over a long axis does not overflow (review 10)" {
    const k = @import("kernels.zig");
    try std.testing.expectEqual(@as(i32, 0), k.meanInt(2147483647, 3_000_000_000));
    try std.testing.expectEqual(@as(i32, -1), k.meanInt(-2147483648, 2147483648));
    try std.testing.expectEqual(@as(i32, 3), k.meanInt(7, 2));
}

test "linear has the bits of matmul with the transpose, on each count of threads" {
    if (!on) return;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.compute_limit = 500_000_000;
    _ = try it.eval("package require ztcl::tensor; namespace path ::ztcl::tensor");
    // Shapes with a tail of columns (k % 16) and of the inner size (m % 8),
    // and one large enough for more than one thread part.
    const script =
        \\set out {}
        \\foreach {n m k} {1 1 1  1 7 3  2 9 17  3 33 40  1 288 768  1 768 288  4 64 100  1 300 4100  0 5 5  2 0 3} {
        \\    foreach dt {f32 f64 i32} {
        \\        if {$dt eq "i32"} {
        \\            set x [cast [rand [list $n $m] -seed 1 -lo -50 -hi 50 -dtype f64] i32]
        \\            set w [cast [rand [list $k $m] -seed 2 -lo -50 -hi 50 -dtype f64] i32]
        \\        } else {
        \\            set x [randn [list $n $m] -seed 1 -dtype $dt]
        \\            set w [randn [list $k $m] -seed 2 -dtype $dt]
        \\        }
        \\        lappend out [equal [linear $x $w] [matmul $x [transpose $w]]]
        \\    }
        \\}
        \\lsort -unique $out
    ;
    for ([_]u32{ 1, 2, 4, 7 }) |t| {
        it.tensor_threads = t;
        try std.testing.expectEqualStrings("1", try run(&it, script));
    }
    try std.testing.expectEqualStrings("tensor f32 {1 2} {3.0 7.0}", try run(&it, "linear [of {{1 1}}] [of {{1 2} {3 4}}]"));
    try std.testing.expectEqualStrings("!tensor linear: the shapes {1 2} and {2 3} do not match", try run(&it, "linear [of {{1 1}}] [of {{1 2 3} {4 5 6}}]"));
    try std.testing.expectEqualStrings("!tensor linear: the dtypes f32 and f64 differ", try run(&it, "linear [of {{1 1}}] [of {{1 2}} -dtype f64]"));
    // The charge depends on the shapes only.
    const w = value.tensor.work;
    _ = try it.eval("set a [zeros {1 512}]; set b [zeros {256 512}]");
    var used: [2]u64 = undefined;
    for ([_]u32{ 1, 4 }, 0..) |t, i| {
        it.tensor_threads = t;
        it.compute_limit = 1_000_000;
        _ = try it.eval("linear $a $b");
        used[i] = 1_000_000 - it.compute_limit;
    }
    try std.testing.expectEqual(used[0], used[1]);
    it.compute_limit = 1_000_000;
    _ = try it.eval("shape $a");
    const base = 1_000_000 - it.compute_limit;
    try std.testing.expectEqual(@as(u64, (512 * 256 * w.madd + 256 * w.copy) / 4096), used[0] - base);
}

test "matmul, tmatmul, and the element ops give the same bits on each count of threads" {
    if (!on) return;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.compute_limit = 2_000_000_000;
    _ = try it.eval("package require ztcl::tensor; namespace path ::ztcl::tensor");
    // Large enough for several thread parts, with tails of rows and of
    // elements that do not divide by the parts.
    _ = try it.eval(
        \\set a [randn {301 257} -seed 1]
        \\set b [randn {257 263} -seed 2]
        \\set c [randn {301 263} -seed 3]
        \\set e [randn {700001} -seed 4]
        \\set f [randn {700001} -seed 5]
    );
    const script = "set cur [list [matmul $a $b] [tmatmul $a $c] [sigmoid $e] [mul $e $f] [sub $e $f] [div $e $f]]";
    var used: [4]u64 = undefined;
    for ([_]u32{ 1, 2, 3, 8 }, 0..) |t, i| {
        it.tensor_threads = t;
        const before = it.compute_limit;
        _ = try it.eval(script);
        used[i] = before - it.compute_limit;
        if (i == 0) {
            _ = try it.eval("set ref $cur");
        } else {
            try std.testing.expectEqualStrings("1", try run(&it, "lsort -unique [lmap x $cur y $ref {equal $x $y}]"));
        }
    }
    for (used[1..]) |u| try std.testing.expectEqual(used[0], u);
    try std.testing.expectEqualStrings("1", try run(&it, "equal [tmatmul $a $c] [matmul [transpose $a] $c]"));
}

test "tensor read puts the bytes of a channel into a tensor" {
    if (!on) return;
    if (!tcl.fsroot.supported or @import("builtin").os.tag == .windows) return error.SkipZigTest;
    const linux = tcl.sys.os;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval("package require ztcl::tensor");
    // With no channels, no name finds a channel.
    try std.testing.expectEqualStrings("!can not find channel named \"stdin\"", try run(&it, "ztcl::tensor read stdin f32 1"));
    const rc = if (@import("builtin").os.tag == .macos)
        linux.openat(tmp.dir.handle, ".", .{ .DIRECTORY = true, .CLOEXEC = true }, 0)
    else
        linux.openat(tmp.dir.handle, ".", .{ .DIRECTORY = true, .PATH = true, .CLOEXEC = true }, 0);
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(rc));
    it.fs.fd = @intCast(rc);
    try it.allow(@backingInt(tcl.interp.Capability.file) | @backingInt(tcl.interp.Capability.channels));
    _ = try it.eval(
        \\set f [open w.bin wb]
        \\puts -nonewline $f [binary format f3i2 {1.5 -2 0.1} {7 -9}]
        \\puts -nonewline $f [string repeat \xff\x00\x80\x7f 5000]
        \\close $f
    );
    const cases = [_][2][]const u8{
        .{ "set f [open w.bin rb]; ztcl::tensor read $f f32 3", "tensor f32 3 {1.5 -2.0 0.1}" },
        .{ "ztcl::tensor read $f i32 {2 1}", "tensor i32 {2 1} {7 -9}" },
        // A read that the buffer of the channel has in part.
        .{ "read $f 3; set t [ztcl::tensor read $f i32 4999]; list [ztcl::tensor shape $t] [binary encode hex [ztcl::tensor bytes [ztcl::tensor slice $t 0]]] [binary encode hex [read $f]]", "4999 7fff0080 7f" },
        .{ "seek $f 0; ztcl::tensor read $f f64 3000", "!tensor read: the shape {3000} of f64 needs 24000 bytes, and the channel gave 20020" },
        .{ "eof $f", "1" },
        .{ "close $f; set f [open w.bin r]; catch {ztcl::tensor read $f f32 1} m; string map [list $f CH] $m", "channel \"CH\" needs -translation binary" },
        .{ "fconfigure $f -translation binary; ztcl::tensor read $f f32 2", "tensor f32 2 {1.5 -2.0}" },
        .{ "close $f; catch {ztcl::tensor read $f f32 1} m; string map [list $f CH] $m", "can not find channel named \"CH\"" },
        .{ "set f [open w.bin wb]; catch {ztcl::tensor read $f f32 1} m; string map [list $f CH] $m", "channel \"CH\" wasn't opened for reading" },
        .{ "close $f; set f [open w.bin rb]; ztcl::tensor read $f q8 1", "!tensor: unknown dtype \"q8\": use f32, f64, or i32" },
    };
    for (cases) |c| {
        const got = try run(&it, c[0]);
        std.testing.expectEqualStrings(c[1], got) catch |e| {
            std.debug.print("script: {s}\n", .{c[0]});
            return e;
        };
    }
    // The memory limit counts the tensor before the read.
    it.mem_limit = it.memUsed() + (1 << 20);
    try std.testing.expectEqualStrings("!the script used too much memory", try run(&it, "seek $f 0; ztcl::tensor read $f f32 {4096 4096}"));
    try std.testing.expectEqualStrings("0", try run(&it, "tell $f"));
}

test "reserve and concat append in place and keep each value" {
    if (!on) return;
    try evalAll(&.{
        .{ "set k [reserve [zeros {0 3}] 4]; list [shape $k] [equal $k [zeros {0 3}]]", "{0 3} 1" },
        .{ "set k1 [concat $k [of {{1 2 3}}]]; set k2 [concat $k1 [of {{4 5 6}}]]; list [flat $k1] [flat $k2]", "{1.0 2.0 3.0} {1.0 2.0 3.0 4.0 5.0 6.0}" },
        // A second append to k1 copies: k2 already ends past it.
        .{ "set k2b [concat $k1 [of {{7 8 9}}]]; list [flat $k2] [flat $k2b]", "{1.0 2.0 3.0 4.0 5.0 6.0} {1.0 2.0 3.0 7.0 8.0 9.0}" },
        // Past the room, the block grows and keeps room.
        .{ "set c $k2; for {set i 0} {$i < 20} {incr i} {set c [concat $c [of [list [list $i $i $i]]]]}; list [shape $c] [flat [rows $c 21 21]] [flat $k2]", "{22 3} {19.0 19.0 19.0} {1.0 2.0 3.0 4.0 5.0 6.0}" },
        .{ "flat [concat $k1 [of {{1 2 3}}] [of {{4 5 6}}]]", "1.0 2.0 3.0 1.0 2.0 3.0 4.0 5.0 6.0" },
        .{ "reserve [zeros {2 3}] 1", "!tensor reserve: the count of rows 1 is outside 2..4294967295" },
        .{ "reserve [scalar 1] 1", "!tensor reserve: the tensor has rank 0" },
        .{ "concat $k1 [of {{1 2}}]", "!tensor concat: the tensors differ in dtype or row shape" },
    });
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval("package require ztcl::tensor; namespace path ::ztcl::tensor");
    // The charge is the charge of a copy of the result.
    _ = try it.eval("set a [reserve [zeros {100 64}] 200]; set b [zeros {1 64}]; set plain [zeros {100 64}]");
    var used: [2]u64 = undefined;
    for ([_][]const u8{ "concat $a $b", "concat $plain $b" }, 0..) |sc, i| {
        it.compute_limit = 1_000_000;
        _ = try it.eval(sc);
        used[i] = 1_000_000 - it.compute_limit;
    }
    try std.testing.expectEqual(used[0], used[1]);
    // compact keeps two tensors on one block with their own counts.
    const short = try it.eval("set s [concat $a $b]");
    _ = short;
    _ = try it.eval("set l [concat $s $b]");
    var roots = [_]value.Value{ try it.eval("set s"), try it.eval("set l") };
    try it.compact(&roots, .{});
    try std.testing.expectEqualStrings("101 64 102 64", try run(&it, "list {*}[shape $s] {*}[shape $l]"));
    try std.testing.expectEqualStrings("1 1", try run(&it, "list [equal $s [rows $l 0 100]] [equal [rows $l 101 101] $b]"));
}

test "attention has the bits of the separate commands" {
    if (!on) return;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.compute_limit = 500_000_000;
    _ = try it.eval("package require ztcl::tensor; namespace path ::ztcl::tensor");
    const script =
        \\proc ref {q K V scale H Hk hs} {
        \\    set T [lindex [shape $K] 0]
        \\    set rep [expr {$H / $Hk}]
        \\    set K3 [reshape [expand [reshape $K [list $T $Hk 1 $hs]] [list $T $Hk $rep $hs]] [list $T $H $hs]]
        \\    set V3 [reshape [expand [reshape $V [list $T $Hk 1 $hs]] [list $T $Hk $rep $hs]] [list $T $H $hs]]
        \\    set sc [mul [sum [mul $K3 $q] -axis 2] $scale]
        \\    set att [transpose [softmax [transpose $sc]]]
        \\    sum [mul [reshape $att [list $T $H 1]] $V3] -axis 0
        \\}
        \\set out {}
        \\foreach {T H Hk hs} {1 1 1 1  5 4 4 8  17 6 2 12  40 8 1 9  3 2 2 33} {
        \\    foreach dt {f32 f64} {
        \\        set q [randn [list $H $hs] -seed $T -dtype $dt -std 2]
        \\        set K [randn [list $T $Hk $hs] -seed 7 -dtype $dt -std 3]
        \\        set V [randn [list $T $Hk $hs] -seed 8 -dtype $dt]
        \\        set s [expr {1.0 / sqrt($hs)}]
        \\        lappend out [equal [attention $q $K $V $s] [ref $q $K $V $s $H $Hk $hs]]
        \\    }
        \\}
        \\lsort -unique $out
    ;
    try std.testing.expectEqualStrings("1", try run(&it, script));
    try std.testing.expectEqualStrings("!tensor attention: the cache is empty", try run(&it, "attention [zeros {2 3}] [zeros {0 1 3}] [zeros {0 1 3}] 1"));
    try std.testing.expectEqualStrings("!tensor attention: the shapes {3 2}, {1 2 2}, and {1 2 2} do not match: the command needs q {H hs} and k and v {n Hk hs}, with H a multiple of Hk", try run(&it, "attention [zeros {3 2}] [zeros {1 2 2}] [zeros {1 2 2}] 1"));
    try std.testing.expectEqualStrings("!tensor attention: the operation needs a float dtype", try run(&it, "attention [zeros {2 2} i32] [zeros {1 2 2} i32] [zeros {1 2 2} i32] 1"));
}

test "sum over an outer axis and argsort, cumsum, where, above" {
    if (!on) return;
    try evalAll(&.{
        .{ "set a [randn {300 700} -seed 1]; list [equal [sum $a -axis 0] [sum [transpose $a] -axis 1]] [equal [mean $a -axis 0] [mean [transpose $a] -axis 1]]", "1 1" },
        .{ "set x [of {{1 2} {3 4} {5 6}} -dtype i32]; list [flat [sum $x -axis 0]] [flat [mean $x -axis 0]]", "{9 12} {3 4}" },
        .{ "argsort [of {3 1 2 1 NaN 0}]", "tensor i32 6 {5 1 3 2 0 4}" },
        .{ "argsort [of {3 1 2 1 NaN 0}] -decreasing", "tensor i32 6 {0 2 1 3 5 4}" },
        .{ "argsort [of {} -dtype i32]", "tensor i32 0 {}" },
        .{ "argsort [of {1 2}] -up", "!tensor argsort: unknown option \"-up\"" },
        .{ "cumsum [of {1 2 3} -dtype i32]", "tensor i32 3 {1 3 6}" },
        .{ "cumsum [zeros {2 0}]", "tensor f32 {2 0} {}" },
        .{ "where [of {0 1 0 NaN -2}]", "tensor i32 3 {1 3 4}" },
        .{ "list [above [of {1 2 3}] 2] [above [of {1 2 3}] 3] [above [of {} -dtype i32] 0]", "2 3 0" },
        .{ "above [zeros {1 1}] 0", "!tensor above: the tensor has rank 2, and the command needs rank 1" },
    });
}

test "rmsnorm and rope have the bits of the separate commands" {
    if (!on) return;
    try evalAll(&.{
        .{
            \\proc rref {x w} {
            \\    set s [item [mean [square $x]]]
            \\    mul [mul $x [expr {1.0 / sqrt($s + 1e-5)}]] $w
            \\}
            \\set out {}
            \\foreach d {1 2 7 288} {
            \\    foreach dt {f32 f64} {
            \\        set x [randn [list 1 $d] -seed $d -dtype $dt -std 3]
            \\        set w [randn [list $d] -seed 9 -dtype $dt]
            \\        lappend out [equal [rmsnorm $x $w 1e-5] [rref $x $w]]
            \\        set x2 [randn [list 3 $d] -seed 4 -dtype $dt]
            \\        lappend out [equal [rows [rmsnorm $x2 $w 1e-5] 2 2] [rref [rows $x2 2 2] $w]]
            \\    }
            \\}
            \\lsort -unique $out
            ,
            "1",
        },
        .{
            \\set out {}
            \\foreach d {2 8 288} {
            \\    foreach dt {f32 f64} {
            \\        set x [randn [list 1 $d] -seed 1 -dtype $dt]
            \\        set c [randn [list 1 $d] -seed 2 -dtype $dt]
            \\        set s [randn [list 1 $d] -seed 3 -dtype $dt]
            \\        set sw {}
            \\        for {set i 0} {$i < $d} {incr i 2} {lappend sw [expr {$i + 1}] $i}
            \\        set xs [reshape [gather [reshape $x [list $d 1]] [of $sw -dtype i32]] [list 1 $d]]
            \\        lappend out [equal [rope $x $c $s] [add [mul $x $c] [mul $xs $s]]]
            \\    }
            \\}
            \\lsort -unique $out
            ,
            "1",
        },
        .{ "rmsnorm [zeros {1 3}] [zeros 2] 1e-5", "!tensor rmsnorm: the shapes {1 3} and {2} do not match: W is one row of X" },
        .{ "rope [zeros {1 3}] [zeros {1 3}] [zeros {1 3}]", "!tensor rope: the shapes {1 3}, {1 3}, and {1 3} do not match: the three need one shape with an even last axis" },
        .{ "rope [zeros 2 i32] [zeros 2 i32] [zeros 2 i32]", "!tensor rope: the operation needs a float dtype" },
    });
}

test "layernorm, l2norm, dequant, and topk have the bits of the separate commands" {
    if (!on) return;
    try evalAll(&.{
        .{
            \\proc lref {x w b} {
            \\    set c [sub $x [item [mean $x]]]
            \\    set v [item [mean [square $c]]]
            \\    add [mul [mul $c [expr {1.0 / sqrt($v + 1e-5)}]] $w] $b
            \\}
            \\proc nref {x} {
            \\    mul $x [expr {1.0 / max(sqrt([item [sum [square $x]]]), 1e-12)}]
            \\}
            \\set out {}
            \\foreach d {1 2 7 288} {
            \\    foreach dt {f32 f64} {
            \\        set x [randn [list 3 $d] -seed $d -dtype $dt -std 3]
            \\        set w [randn [list $d] -seed 9 -dtype $dt]
            \\        set b [randn [list $d] -seed 8 -dtype $dt]
            \\        set ok 1
            \\        set ln [layernorm $x $w $b 1e-5]
            \\        set l2 [l2norm $x]
            \\        foreach r {0 1 2} {
            \\            set xr [rows $x $r $r]
            \\            if {![equal [rows $ln $r $r] [lref $xr $w $b]]} {set ok 0}
            \\            if {![equal [rows $l2 $r $r] [nref $xr]]} {set ok 0}
            \\        }
            \\        lappend out $ok
            \\    }
            \\}
            \\set out
            ,
            "1 1 1 1 1 1 1 1",
        },
        .{ "flat [l2norm [of {{0 0}}]]", "0.0 0.0" },
        .{
            \\set q [binary format c* {-128 -1 0 1 127 5}]
            \\set s [of {0.1 3.3}]
            \\set want [mul [cast [of {-128 -1 0 1 127 5} -shape {2 3} -dtype i32] f32] [reshape $s {2 1}]]
            \\list [equal [dequant $q {2 3} $s] $want] [dtype [dequant $q {2 3} $s f64]]
            ,
            "1 f64",
        },
        .{ "dequant abc {2 2} {tensor f32 2 {1 1}}", "!tensor dequant: the shape {2 2} needs 4 bytes" },
        .{ "dequant abcd {2 2} {tensor i32 2 {1 1}}", "!tensor dequant: the scales need a float dtype" },
        .{ "dequant abcd {2 2} {tensor f32 2 {1 1}} i32", "!tensor dequant: the result needs a float dtype" },
        .{ "dequant {} {} {tensor f32 {} 1}", "!tensor dequant: the shape needs rank 1 or more" },
        .{
            \\set out {}
            \\foreach n {0 1 5 16 17 100 3000} {
            \\    set a [cast [rand $n -seed $n -lo 0 -hi 9] i32]
            \\    set l [flat $a]
            \\    lappend out [expr {[flat [argsort $a]] eq [lsort -integer -indices $l]}]
            \\    lappend out [expr {[flat [argsort $a -decreasing]] eq [lsort -integer -decreasing -indices $l]}]
            \\    foreach k {0 1 10 5000} {
            \\        set m [expr {min($k, $n) - 1}]
            \\        lappend out [expr {[flat [topk $a $k]] eq [lrange [flat [argsort $a -decreasing]] 0 $m]}]
            \\        lappend out [expr {[flat [topk $a $k -smallest]] eq [lrange [flat [argsort $a]] 0 $m]}]
            \\    }
            \\}
            \\lsort -unique $out
            ,
            "1",
        },
        .{ "flat [topk [of {1 NaN 3 3 -1}] 5]", "2 3 0 4 1" },
        .{ "flat [topk [of {1 NaN 3 3 -1}] 5 -smallest]", "4 0 2 3 1" },
        .{ "topk [of {1 2}] -1", "!tensor topk: K is -1, and it needs 0 or more" },
        .{ "topk [of {1 2}] 1 -big", "!tensor topk: unknown option \"-big\"" },
        .{ "layernorm [of {{1 2}}] [of {1 1}] [of {1 1}] 0 x", "!wrong # args: should be \"ztcl::tensor layernorm x w b eps\"" },
    });
}

// ---- The GPU (docs/dev/tensor-gpu.md) ----

const gpu = @import("gpu.zig");

/// Runs the cases in an interpreter with the capability `gpu` and a GPU
/// memory limit of `limit` bytes. With `none`, the state has no GPU.
fn evalGpu(cases: []const [2][]const u8, limit: usize, none: ?[]const u8) !void {
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.compute_limit = 500_000_000;
    it.gpu_memory_limit = limit;
    try it.allow(@backingInt(tcl.interp.Capability.gpu));
    if (none) |r| try gpu.fakeNone(&it, r);
    _ = try it.eval("package require ztcl::tensor");
    for (cases) |c| {
        var text: std.ArrayList(u8) = .empty;
        try text.appendSlice(it.alloc(), "namespace eval ::ztcl::tensor ");
        try value.appendElement(it.alloc(), &text, c[0], false);
        const got = try run(&it, text.items);
        std.testing.expectEqualStrings(c[1], got) catch |e| {
            std.debug.print("script: {s}\n", .{c[0]});
            return e;
        };
    }
}

/// True when this build has the backend and the host has a usable GPU.
fn haveGpu() !bool {
    if (!on or !gpu.enabled) return false;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    return gpu.available(&it) catch false;
}

test "the capability gpu is off by default" {
    if (!on) return;
    try evalAll(&.{
        .{ "info commands ::ztcl::tensor::gpu", "" },
        .{ "to gpu [of {1 2}]", "!tensor to: the capability gpu is off" },
        .{ "device [to auto [of {1 2}]]", "cpu" },
        .{ "device", "cpu" },
        .{ "to cpu [of {1 2}]", "tensor f32 2 {1.0 2.0}" },
        .{ "to tpu [of {1 2}]", "!tensor to: unknown device \"tpu\": must be cpu, gpu, or auto" },
    });
}

test "with no GPU, to gpu gives the reason and to auto stays on the cpu" {
    if (!on) return;
    const msg = if (gpu.enabled) "!tensor to: no GPU: a test with no GPU" else "!tensor to: no GPU: this build has no GPU backend: build with -Dgpu=true";
    try evalGpu(&.{
        .{ "info commands ::ztcl::tensor::gpu", "::ztcl::tensor::gpu" },
        .{ "gpu available", "0" },
        .{ "dict get [gpu info] available", "0" },
        .{ "to gpu [of {1 2}]", msg },
        .{ "device [to auto [of {1 2}]]", "cpu" },
        .{ "device", "cpu" },
    }, 1 << 20, "a test with no GPU");
}

test "the commands on the gpu give the bits of the cpu" {
    if (!try haveGpu()) return;
    try evalGpu(&.{
        .{ "set a [randn {67 45} -seed 1]; set b [randn {45 133} -seed 2]; set ga [to gpu $a]; set gb [to gpu $b]; device $ga", "gpu" },
        .{ "set c [matmul $ga $gb]; list [device $c] [shape $c]", "gpu {67 133}" },
        .{ "equal [matmul $a $b] [to cpu $c]", "1" },
        .{ "set w [randn {29 45} -seed 3]; equal [linear $a $w] [to cpu [linear $ga [to gpu $w]]]", "1" },
        .{ "set x [randn {67 29} -seed 4]; equal [tmatmul $a $x] [to cpu [tmatmul $ga [to gpu $x]]]", "1" },
        // Metal has no f64 (msl.zig).
        .{ "set d [randn {300 300} -seed 5 -dtype f64]; set e [randn {300 7} -seed 6 -dtype f64]; equal [matmul $d $e] [to cpu [matmul [to gpu $d] [to gpu $e]]]", if (gpu.is_metal) "!ztcl::tensor: the Metal GPU has no f64: use f32" else "1" },
        .{ "set i [of {{1 -2 3} {4 5 -6}} -dtype i32]; equal [matmul $i [transpose $i]] [to cpu [matmul [to gpu $i] [to gpu [transpose $i]]]]", "1" },
        .{
            \\set out {}
            \\set p [randn {5 1 7} -seed 7]
            \\set q [randn {3 7} -seed 8]
            \\set q [div $q [of 0.0]]
            \\foreach op {add sub mul div maximum minimum gt lt ge le eq} {
            \\    lappend out [equal [$op $p $q] [to cpu [$op [to gpu $p] [to gpu $q]]]]
            \\    lappend out [equal [$op $p 0.5] [to cpu [$op [to gpu $p] 0.5]]]
            \\    lappend out [equal [$op 2 $q] [to cpu [$op 2 [to gpu $q]]]]
            \\}
            \\foreach op {neg abs relu step square sign sqrt recip} {
            \\    lappend out [equal [$op $q] [to cpu [$op [to gpu $q]]]]
            \\}
            \\lsort -unique $out
            ,
            "1",
        },
        .{
            \\set out {}
            \\set p [of {7 -7 0 -2147483648 5} -dtype i32]
            \\set q [of {2 0 -1 -1 -3} -dtype i32]
            \\foreach op {add sub mul div maximum minimum gt eq} {
            \\    lappend out [equal [$op $p $q] [to cpu [$op [to gpu $p] [to gpu $q]]]]
            \\}
            \\foreach op {neg abs relu step square sign} {
            \\    lappend out [equal [$op $p] [to cpu [$op [to gpu $p]]]]
            \\}
            \\lsort -unique $out
            ,
            "1",
        },
        .{ "set t [to gpu [of {{1 2} {3 4}}]]; list $t [flat $t] [shape [reshape $t {4}]] [item [reshape [to gpu [of 5]] {}]]", "{tensor f32 {2 2} {1.0 2.0 3.0 4.0}} {1.0 2.0 3.0 4.0} 4 5.0" },
        .{ "sin [to gpu [of {1 2}]]", "!tensor sin: no GPU kernel" },
        .{ "add [to gpu [of {1 2}]] [of {1 2}]", "!tensor add: the tensors are on cpu and gpu" },
        .{ "argmax [to gpu [of {1 2}]]", "!tensor: the command has no GPU kernel: move the tensor with \"ztcl::tensor to cpu\"" },
    }, 1 << 30, null);
}

/// `set metal 1` on the Metal driver, which has no f64 and computes the
/// f64 steps of the CPU in f32 (msl.zig).
const metal_line = if (gpu.is_metal) "set metal 1\n" else "set metal 0\n";

test "the training commands on the gpu agree with the cpu" {
    if (!try haveGpu()) return;
    try evalGpu(&.{
        .{
            metal_line ++
                \\set out {}
                \\foreach dt [expr {$metal ? {f32} : {f32 f64}}] {
                \\    set x [randn {67 1029} -seed 1 -dtype $dt]
                \\    set y [randn {67 1029} -seed 2 -dtype $dt]
                \\    set w [randn {1029} -seed 3 -dtype $dt]
                \\    set gx [to gpu $x]
                \\    set gy [to gpu $y]
                \\    set gw [to gpu $w]
                \\    set lab [cast [mul [rand {67} -seed 5] 1029] i32]
                \\    set gi [cast [mul [rand {300} -seed 6] 67] i32]
                \\    set gg [randn {300 1029} -seed 7 -dtype $dt]
                \\    set m [randn {67 1029} -seed 8 -dtype $dt]
                \\    set v [abs $y]
                \\    foreach {c g} [list \
                \\        [sum $x -axis 0] [sum $gx -axis 0] \
                \\        [max $x -axis 0] [max $gx -axis 0] \
                \\        [min $x] [min $gx] \
                \\        [sumto $x {1029}] [sumto $gx {1029}] \
                \\        [sumto $x {67 1}] [sumto $gx {67 1}] \
                \\        [expand $w {5 1029}] [expand $gw {5 1029}] \
                \\        [transpose $x] [transpose $gx] \
                \\        [rows $x 3 9] [rows $gx 3 9] \
                \\        [concat $x [rows $x 1 2]] [concat $gx [rows $gx 1 2]] \
                \\        [gather $x {5 0 66 5}] [gather $gx {5 0 66 5}] \
                \\        [pick $x $lab] [pick $gx $lab] \
                \\        [unpick [rows $w 0 66] $lab {67 1029}] [unpick [to gpu [rows $w 0 66]] $lab {67 1029}] \
                \\        [onehot $lab 1029 $dt] [onehot [to gpu $lab] 1029 $dt] \
                \\        [ungather $gg $gi 67] [ungather [to gpu $gg] $gi 67] \
                \\    ] {
                \\        lappend out [equal $c [to cpu $g]]
                \\    }
                \\    set ca [lindex [adam $x $y $m $v 3 -lr 0.01 -decay 0.1] 0]
                \\    set ga [lindex [adam $gx $gy [to gpu $m] [to gpu $v] 3 -lr 0.01 -decay 0.1] 0]
                \\    set cs [lindex [sgd $x $y $m -momentum 0.9 -nesterov 1] 0]
                \\    set gs [lindex [sgd $gx $gy [to gpu $m] -momentum 0.9 -nesterov 1] 0]
                \\    if {$dt eq "f32"} {
                \\        foreach {c g} [list [sum $x] [sum $gx] [mean $x -axis 1] [mean $gx -axis 1]] {
                \\            lappend out [equal $c [to cpu $g]]
                \\        }
                \\    }
                \\    if {!$metal} {
                \\        lappend out [equal $ca [to cpu $ga]] [equal $cs [to cpu $gs]]
                \\        if {$dt eq "f32"} {
                \\            foreach {c g} [list [layernorm $x $w $w 1e-5] [layernorm $gx $gw $gw 1e-5] [gelu $x] [gelu $gx] \
                \\                [gelugrad $y $x] [gelugrad $gy $gx]] {
                \\                lappend out [equal $c [to cpu $g]]
                \\            }
                \\        }
                \\    } else {
                \\        # Metal computes these f64 steps of the CPU in f32: |gpu - cpu| <= 8 u s,
                \\        # with u = 2^-24 and s the scale of the inputs and the result.
                \\        set ew [expand $w {67 1029}]
                \\        set cl [layernorm $x $w $w 1e-5]
                \\        foreach {c g sc} [list $ca $ga [add [abs $ca] [abs $x]] $cs $gs [add [abs $cs] [abs $x]] \
                \\            $cl [layernorm $gx $gw $gw 1e-5] [add [abs $cl] [mul [abs $ew] 4]] \
                \\            [gelu $x] [gelu $gx] [add [abs [gelu $x]] [abs $x]] \
                \\            [gelugrad $y $x] [gelugrad $gy $gx] [add [abs [gelugrad $y $x]] [abs $y]]] {
                \\            lappend out [expr {[item [max [sub [abs [sub [to cpu $g] $c]] [mul $sc [expr {8 * pow(2, -24)}]]]]] <= 0}]
                \\        }
                \\    }
                \\}
                \\lsort -unique $out
            ,
            "1",
        },
        .{
            metal_line ++
                \\set out {}
                \\foreach {dt u} [expr {$metal ? {f32 1.2e-7} : {f32 1.2e-7 f64 2.3e-16}}] {
                \\    set x [randn {67 1029} -seed 1 -dtype $dt]
                \\    set gx [to gpu $x]
                \\    foreach {op r} {exp 4 tanh 4 sigmoid 4 gelu 4 softmax 32 logsoftmax 32 log 4} {
                \\        set a [expr {$op eq "log" ? [abs $x] : $x}]
                \\        set c [$op $a]
                \\        set d [sub [to cpu [$op [to gpu $a]]] $c]
                \\        set s [expr {$op eq "gelu" ? [add [abs $c] [abs $x]] : [abs $c]}]
                \\        lappend out [expr {[item [max [sub [abs $d] [mul $s [expr {$r * $u}]]]]] <= 0}]
                \\    }
                \\}
                \\lsort -unique $out
            ,
            "1",
        },
        .{ "list [exp [to gpu [of {-Inf Inf NaN 0 -800 800}]]] [log [to gpu [of {0 -1 Inf}]]]", "{tensor f32 6 {0.0 Inf NaN 1.0 0.0 Inf}} {tensor f32 3 {-Inf NaN Inf}}" },
        .{ "set i [to gpu [of {1 2 3 -4} -dtype i32]]; list [sum $i] [mean $i] [max $i]", "{tensor i32 {} 2} {tensor i32 {} 0} {tensor i32 {} 3}" },
        .{ "pick [to gpu [of {{1 2}}]] {2}", "!tensor pick: index out of range" },
        .{ "layernorm [to gpu [of {{1 2}}]] [of {1 1}] [of {0 0}] 1e-5", "!tensor layernorm: the tensors are on cpu and gpu" },
    }, 1 << 30, null);
}

test "matmul, linear, and tmatmul take a batch of matrices, and the tape too" {
    try evalAll(&.{
        .{ "set a [randn {3 5 6} -seed 5]; set b [randn {3 6 4} -seed 6]; set m [randn {6 4} -seed 7]; shape [matmul $a $b]", "3 5 4" },
        .{ "equal [reshape [rows [matmul $a $b] 1 1] {5 4}] [matmul [reshape [rows $a 1 1] {5 6}] [reshape [rows $b 1 1] {6 4}]]", "1" },
        .{ "equal [reshape [matmul $a $m] {15 4}] [matmul [reshape $a {15 6}] $m]", "1" },
        .{ "list [shape [linear $a [randn {3 4 6}]]] [shape [linear $a [randn {4 6}]]] [shape [tmatmul $a [randn {3 5 2}]]] [shape [matmul [randn {2 5}] $a]]", "{3 5 4} {3 5 4} {3 6 2} {3 2 6}" },
        .{ "matmul $a [randn {2 6 4}]", "!tensor matmul: the shapes {3 5 6} and {2 6 4} do not match" },
        .{ "equal [reshape [softmax $a] {15 6}] [softmax [reshape $a {15 6}]]", "1" },
        .{
            \\proc f {H W} { item [sum [square [softmax [linear [matmul $H $W] $H]]]] }
            \\set H [randn {3 5 6} -seed 11 -dtype f64]
            \\set W [randn {6 6} -seed 12 -dtype f64]
            \\set T [tape]
            \\set h [$T param $H]
            \\set w [$T param $W]
            \\$T backward [$T sum [$T square [$T softmax [$T linear [$T matmul $h $w] $h]]]]
            \\set e 1e-6
            \\set dw [expr {([f $H [add $W [reshape [mul [onehot {7} 36 f64] $e] {6 6}]]] - [f $H $W]) / $e}]
            \\set dh [expr {([f [add $H [reshape [mul [onehot {40} 90 f64] $e] {3 5 6}]] $W] - [f $H $W]) / $e}]
            \\list [expr {abs($dw - [lindex [flat [$T grad $w]] 7]) < 1e-5}] [expr {abs($dh - [lindex [flat [$T grad $h]] 40]) < 1e-5}] [shape [$T grad $w]]
            ,
            "1 1 {6 6}",
        },
    });
}

test "window, unwindow, scatter, and the batches on the gpu agree with the cpu" {
    if (!try haveGpu()) return;
    try evalGpu(&.{
        .{
            \\set out {}
            \\set x [randn {40 7} -seed 1]
            \\lappend out [equal [window $x 3] [to cpu [window [to gpu $x] 3]]]
            \\set w [randn {38 21} -seed 2]
            \\lappend out [equal [unwindow $w 3] [to cpu [unwindow [to gpu $w] 3]]]
            \\set t [randn {10 4} -seed 3]
            \\set r [randn {5 4} -seed 4]
            \\lappend out [equal [scatter $t {2 7 2 0 9} $r] [to cpu [scatter [to gpu $t] {2 7 2 0 9} [to gpu $r]]]]
            \\set a [randn {3 5 6} -seed 5]
            \\set b [randn {3 6 4} -seed 6]
            \\set m [randn {6 4} -seed 7]
            \\lappend out [equal [matmul $a $b] [to cpu [matmul [to gpu $a] [to gpu $b]]]]
            \\lappend out [equal [matmul $a $m] [to cpu [matmul [to gpu $a] [to gpu $m]]]]
            \\lappend out [equal [linear $a [randn {3 4 6}]] [to cpu [linear [to gpu $a] [to gpu [randn {3 4 6}]]]]]
            \\lappend out [equal [tmatmul $a [randn {3 5 2}]] [to cpu [tmatmul [to gpu $a] [to gpu [randn {3 5 2}]]]]]
            \\lappend out [expr {[item [max [abs [sub [softmax $a] [to cpu [softmax [to gpu $a]]]]]]] < 1e-6}]
            \\lsort -unique $out
            ,
            "1",
        },
    }, 1 << 30, null);
}

test "a tape trains a causal transformer on the gpu as on the cpu" {
    if (!try haveGpu()) return;
    try evalGpu(&.{
        .{
            \\proc run {dev} {
            \\    set P [dict create]
            \\    set s 0
            \\    foreach {name sh} {emb {37 16} pos {12 16} wq {16 16} wk {16 16} wv {16 16} w1 {16 64} w2 {64 16} out {37 16}} {
            \\        dict set P $name [mul [randn $sh -seed [incr s]] 0.1]
            \\    }
            \\    dict set P g [ones {16}]
            \\    dict set P b [zeros {16}]
            \\    if {$dev eq "gpu"} { set P [dict map {k x} $P { to gpu $x }] }
            \\    set opt [optimizer adamw -lr 0.01 -clip 1.0]
            \\    set toks [cast [mul [rand {13} -seed 99] 37] i32]
            \\    set x [rows $toks 0 11]
            \\    set y [rows $toks 1 12]
            \\    set losses {}
            \\    for {set i 0} {$i < 5} {incr i} {
            \\        set t [tape]
            \\        set p [$t params $P]
            \\        set h [$t add [$t gather [dict get $p emb] $x] [dict get $p pos]]
            \\        set a [$t layernorm $h [dict get $p g] [dict get $p b] 1e-5]
            \\        set h [$t add $h [$t causal [$t matmul $a [dict get $p wq]] [$t matmul $a [dict get $p wk]] [$t matmul $a [dict get $p wv]]]]
            \\        set h [$t add $h [$t matmul [$t gelu [$t matmul $h [dict get $p w1]]] [dict get $p w2]]]
            \\        set loss [$t xent [$t linear $h [dict get $p out]] $y]
            \\        $t backward $loss
            \\        lappend losses [item [$t value $loss]]
            \\        lassign [update $opt $P [$t grads $p]] opt P
            \\        $t destroy
            \\    }
            \\    list $losses [dict get $P out]
            \\}
            \\lassign [run cpu] lc pc
            \\lassign [run gpu] lg pg
            \\set ok [expr {[lindex $lc end] < [lindex $lc 0]}]
            \\foreach a $lc b $lg { if {abs($a - $b) > 1e-5} { set ok 0 } }
            \\list $ok [expr {[item [max [abs [sub [to cpu $pg] $pc]]]] < 1e-5}] [device $pg]
            ,
            "1 1 gpu",
        },
    }, 1 << 30, null);
}

test "causal and causalgrad on the gpu agree with the cpu" {
    if (!try haveGpu()) return;
    // CUDA: within 2e-6 of the largest output; Metal: the steps, NOKERNEL.
    try evalGpu(&.{
        .{
            \\set out {}
            \\foreach {d spans} {32 {5} 64 {1 64 65 200} 128 {33 300 7}} {
            \\    set n [tcl::mathop::+ {*}$spans]
            \\    foreach {nm s} {q 1 k 2 v 3 g 4} { set $nm [randn [list $n $d] -seed [expr {$s + $n}]] }
            \\    set o [causal $q $k $v -spans $spans]
            \\    set cg [causalgrad $q $k $v $g -spans $spans]
            \\    if {[catch {causal [to gpu $q] [to gpu $k] [to gpu $v] -spans $spans -stats} r opts]} {
            \\        lappend out [lindex [dict get $opts -errorcode] end]
            \\        continue
            \\    }
            \\    lassign $r go gs
            \\    set gg [causalgrad [to gpu $q] [to gpu $k] [to gpu $v] [to gpu $g] -spans $spans -out $go -stats $gs]
            \\    foreach a [list $o {*}$cg] b [list $go {*}$gg] {
            \\        set m [item [max [abs $a]]]
            \\        lappend out [expr {[item [max [abs [sub [to cpu $b] $a]]]] <= 2e-6 * $m}]
            \\    }
            \\}
            \\expr {[lsort -unique $out] in {1 NOKERNEL}}
            ,
            "1",
        },
        .{
            \\set x [randn {3600 256} -seed 3]
            \\set y [randn {7 5 3} -seed 4]
            \\list [equal [sumto $x {256}] [to cpu [sumto [to gpu $x] {256}]]] [equal [sumto $y {5 3}] [to cpu [sumto [to gpu $y] {5 3}]]]
            ,
            "1 1",
        },
    }, 1 << 30, null);
}

test "a graph of a training step on the gpu has the bits of the step" {
    if (!try haveGpu()) return;
    // On CUDA the graph captures; on Metal it runs the body each time.
    try evalGpu(&.{
        .{
            \\proc body {P opt x y} {
            \\    set t [tape]
            \\    set p [$t params $P]
            \\    set h [$t gelu [$t matmul [$t gather [dict get $p emb] $x] [dict get $p w1]]]
            \\    set loss [$t xent [$t linear $h [dict get $p out]] $y]
            \\    $t backward $loss
            \\    set gr [$t grads $p]
            \\    set lv [$t value $loss]
            \\    $t destroy
            \\    lassign [update $opt $P $gr] opt P
            \\    list $P $opt $lv
            \\}
            \\proc fresh {} {
            \\    set P [dict create emb [mul [randn {11 8} -seed 1] 0.3] w1 [mul [randn {8 16} -seed 2] 0.3] out [mul [randn {11 16} -seed 3] 0.3]]
            \\    set P [dict map {k v} $P { to gpu $v }]
            \\    set opt [optimizer adamw -lr 0.01 -clip 0.5]
            \\    dict set opt step [to gpu [of {0} -dtype i32]]
            \\    list $P $opt
            \\}
            \\set ::x {1 2 3 4 5 6}
            \\set ::y {2 3 4 5 6 7}
            \\lassign [fresh] P opt
            \\set ld {}
            \\for {set i 0} {$i < 4} {incr i} { lassign [body $P $opt $::x $::y] P opt l; lappend ld [item $l] }
            \\set Pd $P
            \\lassign [fresh] P opt
            \\set g [graph {P opt} { body $P $opt $::x $::y }]
            \\set lg {}
            \\for {set i 0} {$i < 4} {incr i} { lassign [$g run $P $opt] P opt l; lappend lg [item $l] }
            \\set same [expr {$ld eq $lg}]
            \\dict for {k v} $Pd { if {![equal [to cpu $v] [to cpu [dict get $P $k]]]} { set same 0 } }
            \\set caps [$g captures]
            \\$g destroy
            \\list $same [expr {$caps <= 2}] [item [dict get $opt step]]
            ,
            "1 1 4",
        },
        .{
            \\set a [randn {5 3} -seed 4]
            \\set out {}
            \\foreach dt {f64} { if {[catch {lappend out [equal [cast $a $dt] [to cpu [cast [to gpu $a] $dt]]]}]} { lappend out metal } }
            \\set i [cast [of {3 -2 7}] i32]
            \\if {[catch {lappend out [equal [cast $i f32] [to cpu [cast [to gpu $i] f32]]]}]} { lappend out metal }
            \\expr {[lsort -unique $out] in {1 {1 metal} metal}}
            ,
            "1",
        },
    }, 1 << 30, null);
}

test "ztcl::train trains on the gpu as on the cpu" {
    if (!try haveGpu()) return;
    try evalGpu(&.{
        .{
            \\package require ztcl::train
            \\namespace path ::ztcl::train
            \\set text [string repeat "the cat sat on the mat. the dog sat on the log. " 6]
            \\set ids [bpe encode [bpe learn $text -vocab 280] $text]
            \\proc run {ids dev prec} {
            \\    set tr [trainer create [model create -vocab 280 -ctx 8 -dim 16 -heads 2 -layers 2 -device $dev] -lr 0.01 -warmup 1 -precision $prec]
            \\    set ls {}
            \\    for {set s 0} {$s < 4} {incr s} {
            \\        lassign [trainer step $tr [sample $ids 8 2 $s]] tr l
            \\        lappend ls $l
            \\    }
            \\    list $ls [model device [trainer model $tr]] [model loss [trainer model $tr] [sample $ids 8 2 9]]
            \\}
            \\lassign [run $ids cpu fp32] lc dc ec
            \\lassign [run $ids gpu fp32] lg dg eg
            \\lassign [run $ids gpu bf16] lb db eb
            \\set ok 1
            \\foreach a $lc b $lg { if {abs($a - $b) > 1e-5} { set ok 0 } }
            \\list $ok [expr {abs($ec - $eg) < 1e-5}] [expr {abs($ec - $eb) < 0.05}] $dc $dg
            ,
            "1 1 1 cpu gpu",
        },
    }, 1 << 30, null);
}

test "the precisions fma, bf16, and fp16 stay within their bounds" {
    if (!try haveGpu()) return;
    // |gpu - cpu| <= (2 r + 2 K u) (|A| |B|), with K = 300 and u = 2^-24.
    try evalGpu(&.{
        .{ "set a [randn {150 300} -seed 1]; set b [randn {300 70} -seed 2]; set c [matmul $a $b]; set ab [matmul [abs $a] [abs $b]]; llength $ab", "4" },
        .{
            \\set out {}
            \\foreach {p r} {fma 0 bf16 0.00390625 fp16 0.00048828125} {
            \\    gpu configure -matmul $p
            \\    set g [to cpu [matmul [to gpu $a] [to gpu $b]]]
            \\    set bound [mul $ab [expr {2 * $r + 2 * 300 * pow(2, -24)}]]
            \\    lappend out [expr {[item [max [sub [abs [sub $g $c]] $bound]]] <= 0}]
            \\}
            \\lsort -unique $out
            ,
            "1",
        },
    }, 1 << 30, null);
}

// The collector frees the buffers of unreachable tensors inside a
// command, so a loop in a proc keeps to the limit (ztcl#2287). The test
// runs in each build: a native build with the JIT keeps to the limit too
// (ztcl#2333).
test "the GPU memory limit holds in a proc" {
    if (!try haveGpu()) return;
    try evalGpu(&.{
        .{ "proc gpuLoop {} { set h [zeros {100000}]; for {set i 0} {$i < 300} {incr i} { set g [to gpu $h]; set g [add $g 1] }; lindex [flat [to cpu $g]] 0 }; gpuLoop", "1.0" },
    }, 4 << 20, null);
}

test "the GPU memory limit holds and the collector frees GPU memory" {
    if (!try haveGpu()) return;
    try evalGpu(&.{
        .{ "to gpu [zeros {1200000}]", "!ztcl::tensor: GPU memory limit of 4194304 bytes" },
        .{ "set h [zeros {100000}]; for {set i 0} {$i < 300} {incr i} { set g [to gpu $h]; set g [add $g 1] }; lindex [flat [to cpu $g]] 0", "1.0" },
        .{ "expr {[dict get [gpu stats] peak] <= 4194304}", "1" },
        .{ "gpu configure -memory 1000; to gpu [zeros {1000}]", "!ztcl::tensor: GPU memory limit of 1000 bytes" },
    }, 4 << 20, null);
}
