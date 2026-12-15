//! The tests of the Raspberry Pi Zero 2 W back end: scripts of the
//! subset, compiled to AArch64 and run in the simulator of `sim.zig`,
//! with the output that tclsh gives for each.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const gen = @import("gen.zig");
const front = @import("../subset/front.zig");
const sim = @import("sim.zig");

fn run(text: []const u8, opts: gen.RunOptions) !gen.RunResult {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var d: front.Diag = .{};
    const img = gen.compile(arena.allocator(), text, &d) catch |e| {
        std.debug.print("line {d}: {s}\n", .{ d.line, d.msg });
        return e;
    };
    return gen.simulate(std.testing.allocator, img, opts);
}

fn expectOut(text: []const u8, want: []const u8) !void {
    const r = try run(text, .{});
    defer std.testing.allocator.free(r.out);
    std.testing.expectEqualStrings(want, r.out) catch |e| {
        std.debug.print("stop {s}, code {d}\n", .{ @tagName(r.stop), r.code });
        return e;
    };
    try std.testing.expectEqual(sim.Stop.halt, r.stop);
    try std.testing.expectEqual(@as(u64, 0), r.code);
}

fn expectStop(text: []const u8, code: gen.Code, line: u32) !void {
    const r = try run(text, .{});
    defer std.testing.allocator.free(r.out);
    try std.testing.expectEqual(sim.Stop.halt, r.stop);
    try std.testing.expectEqual(@as(u64, @backingInt(code)), r.code);
    var buf: [128]u8 = undefined;
    const want = try std.fmt.bufPrint(&buf, "error: {s} at line {d}\n", .{ code.text(), line });
    std.testing.expect(std.mem.endsWith(u8, r.out, want)) catch |e| {
        std.debug.print("output: {s}\n", .{r.out});
        return e;
    };
}

test "pizero: puts, 64-bit arithmetic, and the division of Tcl" {
    try expectOut(
        \\puts "hello"
        \\set x 7
        \\set y -2
        \\puts "[expr {$x + $y}] [expr {$x - $y}] [expr {$x * $y}]"
        \\puts "[expr {$x / $y}] [expr {$x % $y}] [expr {-7 / 2}] [expr {-7 % 2}] [expr {-7 / -2}] [expr {-7 % -2}]"
        \\puts "[expr {1 << 40}] [expr {-256 >> 4}] [expr {5 & 3}] [expr {5 | 3}] [expr {5 ^ 3}] [expr {~5}]"
        \\puts "[expr {2147483647 * 2147483647}] [expr {-$x}] [expr {!$x}] [expr {!0}] [expr {-1 >> 200}]"
        \\puts "[expr {3 < 4}] [expr {3 > 4}] [expr {4 <= 4}] [expr {5 >= 6}] [expr {3 == 3}] [expr {3 != 3}]"
        \\puts "[expr {1 && 0}] [expr {0 || 7}] [expr {$x > 3 ? 10 : 20}] [expr {abs(-9)}] [expr {min(4, 2, 8)}] [expr {max(4, 2, 8)}]"
        \\set m [expr {-(1 << 62) * 2}]
        \\puts "$m [expr {$m / -3}] [expr {$m % 10}]"
    ,
        \\hello
        \\5 9 -14
        \\-4 -1 -4 1 3 -1
        \\1099511627776 -16 1 7 6 -6
        \\4611686014132420609 -7 0 1 -1
        \\1 0 1 0 1 0
        \\0 1 10 9 2 8
        \\-9223372036854775808 3074457345618258602 2
        \\
    );
}

test "pizero: procs, recursion, loops, and arrays" {
    try expectOut(
        \\ztcl::board::array a 10
        \\proc fib {n} {
        \\    if {$n < 2} { return $n }
        \\    return [expr {[fib [expr {$n - 1}]] + [fib [expr {$n - 2}]]}]
        \\}
        \\proc sum3 {x y z} { return [expr {$x + $y + $z}] }
        \\for {set i 0} {$i < 10} {incr i} { set a($i) [expr {$i * $i}] }
        \\set t 0
        \\set i 0
        \\while 1 {
        \\    incr i
        \\    if {$i % 2} continue
        \\    if {$i > 9} break
        \\    incr t $a($i)
        \\}
        \\puts "[fib 20] [sum3 1 2 3] $t"
    , "6765 6 120\n");
}

test "pizero: the stops" {
    try expectStop("set x 0\nputs [expr {1 / $x}]", .divide, 2);
    try expectStop("set x [expr {1 << 62}]\nset y [expr {$x * 4}]", .overflow, 2);
    try expectStop("ztcl::board::array a 3\nset i 3\nset a($i) 1", .index, 3);
    try expectStop("proc f {n} {\n  if {$n < 0} {return 0}\n  return [f $n]\n}\nf 1", .stack, 1);
    try expectStop("set p 40\nztcl::board::pin write $p 1", .pin, 2);
    try expectStop("set p 14\nztcl::board::pin write $p 1", .reserved, 2);
    try expectStop("set s -1\nputs [expr {1 << $s}]", .shift, 2);
}

test "pizero: the pins, the clock, and the UART" {
    const r = try run(
        \\namespace import ztcl::board::*
        \\pin mode 17 out
        \\pin write 17 1
        \\puts "17: [pin read 17]"
        \\pin toggle 17
        \\puts "17: [pin read 17]"
        \\pin toggle 17
        \\pin mode 4 pullup
        \\pin mode 5 in
        \\pin mode 6 in
        \\puts "4: [pin read 4] 5: [pin read 5] 6: [pin read 6]"
        \\set t [clock milliseconds]
        \\after 20
        \\puts "waited: [expr {[clock milliseconds] - $t >= 20}]"
        \\puts "uart: [uart read] [uart read] [uart read]"
        \\uart write 65
        \\uart write 10
    , .{ .in = "hi", .drive = &.{.{ .pin = 6, .level = 1 }} });
    defer std.testing.allocator.free(r.out);
    try std.testing.expectEqualStrings("17: 1\n17: 0\n4: 1 5: 0 6: 1\nwaited: 1\nuart: 104 105 -1\nA\n", r.out);
    try std.testing.expectEqual(@as(u64, 0), r.code);
    // GPIO 17 is an output, high; 14 and 15 are the UART (ALT0).
    try std.testing.expectEqual(@as(u32, 1), r.fsel[1] >> 21 & 7);
    try std.testing.expectEqual(@as(u32, 4), r.fsel[1] >> 12 & 7);
    try std.testing.expectEqual(@as(u32, 4), r.fsel[1] >> 15 & 7);
    try std.testing.expect(r.level >> 17 & 1 == 1);
}

test "pizero: the errors of the board" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var d: front.Diag = .{};
    try std.testing.expectError(error.Subset, gen.compile(arena.allocator(), "ztcl::board::pin write 14 1", &d));
    try std.testing.expect(std.mem.indexOf(u8, d.msg, "UART") != null);
    try std.testing.expectError(error.Subset, gen.compile(arena.allocator(), "ztcl::board::pin read 30", &d));
    try std.testing.expect(std.mem.indexOf(u8, d.msg, "GPIO 0 to 27") != null);
}

test "pizero: the image starts with the parking of cores 1 to 3" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var d: front.Diag = .{};
    const img = try gen.compile(arena.allocator(), "puts hi", &d);
    try std.testing.expectEqual(@as(u32, 0xD53800A1), std.mem.readInt(u32, img.bytes[0..4], .little));
    try std.testing.expect(img.bytes.len % 16 == 0);
}
