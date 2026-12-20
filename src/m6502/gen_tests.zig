//! The tests of the 6502 back end: scripts of the subset, compiled for
//! the C64 and the C128 and run in the simulator, with the output that
//! tclsh gives for each; the stops; and the writes to the SID.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const gen = @import("gen.zig");
const board = @import("board.zig");
const front = @import("../subset/front.zig");
const rt = @import("rt.zig");
const sim = @import("sim.zig");

const Run = struct { out: []const u8, r: gen.RunResult };

fn run(b: *const board.Board, text: []const u8, opts: gen.RunOptions) !Run {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var d: front.Diag = .{};
    const img = gen.compile(arena.allocator(), b, text, &d) catch |e| {
        std.debug.print("line {d}: {s}\n", .{ d.line, d.msg });
        return e;
    };
    const r = try gen.simulate(std.testing.allocator, img, opts);
    return .{ .out = r.out, .r = r };
}

fn expectOut(text: []const u8, want: []const u8) !void {
    for (board.all) |b| {
        const x = try run(b, text, .{});
        defer std.testing.allocator.free(x.out);
        std.testing.expectEqualStrings(want, x.out) catch |e| {
            std.debug.print("board {s}, stop {s}, code {d}\n", .{ b.name, @tagName(x.r.stop), x.r.code });
            return e;
        };
        try std.testing.expectEqual(sim.Stop.done, x.r.stop);
        try std.testing.expectEqual(@as(u8, 0), x.r.code);
    }
}

fn expectStop(text: []const u8, code: rt.Code, line: u32) !void {
    const x = try run(&board.c64, text, .{});
    defer std.testing.allocator.free(x.out);
    try std.testing.expectEqual(sim.Stop.done, x.r.stop);
    try std.testing.expectEqual(@backingInt(code), x.r.code);
    var buf: [128]u8 = undefined;
    const want = try std.fmt.bufPrint(&buf, "error: {s} at line {d}\n", .{ code.text(), line });
    std.testing.expect(std.mem.endsWith(u8, x.out, want)) catch |e| {
        std.debug.print("output: {s}\n", .{x.out});
        return e;
    };
}

fn expectBuildError(text: []const u8, part: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var d: front.Diag = .{};
    try std.testing.expectError(error.Subset, gen.compile(arena.allocator(), &board.c64, text, &d));
    std.testing.expect(std.mem.indexOf(u8, d.msg, part) != null) catch |e| {
        std.debug.print("message: {s}\n", .{d.msg});
        return e;
    };
}

test "6502: puts, arithmetic, and the division of Tcl" {
    try expectOut(
        \\puts "Hello, C64"
        \\set x 7
        \\set y -2
        \\puts "[expr {$x + $y}] [expr {$x - $y}] [expr {$x * $y}]"
        \\puts "[expr {$x / $y}] [expr {$x % $y}] [expr {-7 / 2}] [expr {-7 % 2}] [expr {-7 / -2}] [expr {-7 % -2}]"
        \\puts "[expr {1 << 10}] [expr {-256 >> 4}] [expr {5 & 3}] [expr {5 | 3}] [expr {5 ^ 3}] [expr {~5}]"
        \\puts "[expr {32767}] [expr {-32767 - 1}] [expr {-$x}] [expr {!$x}] [expr {!0}] [expr {-1 >> 20}]"
        \\puts "[expr {3 < 4}] [expr {3 > 4}] [expr {4 <= 4}] [expr {5 >= 6}] [expr {3 == 3}] [expr {3 != 3}]"
        \\puts "[expr {-3 < 4}] [expr {-300 > 4}] [expr {-32768 < 32767}] [expr {256 == 1}]"
        \\puts "[expr {1 && 0}] [expr {0 || 7}] [expr {$x > 3 ? 10 : 20}] [expr {abs(-9)}] [expr {min(4, 2, 8)}] [expr {max(4, 2, 8)}]"
        \\puts "[expr {181 * 181}] [expr {-128 * 256}] [expr {32767 / 7}] [expr {-32768 % 10}] [expr {-32768 / -2}]"
        \\puts -nonewline "no newline"
    ,
        \\Hello, C64
        \\5 9 -14
        \\-4 -1 -4 1 3 -1
        \\1024 -16 1 7 6 -6
        \\32767 -32768 -7 0 1 -1
        \\1 0 1 0 1 0
        \\1 0 1 0
        \\0 1 10 9 2 8
        \\32761 -32768 4681 2 16384
        \\no newline
    );
}

test "6502: loops, procs, recursion, globals, and arrays" {
    try expectOut(
        \\ztcl::board::array fib 20
        \\proc fact {n} {
        \\    if {$n <= 1} { return 1 }
        \\    return [expr {$n * [fact [expr {$n - 1}]]}]
        \\}
        \\proc gcd {a b} {
        \\    while {$b != 0} {
        \\        set t $b
        \\        set b [expr {$a % $b}]
        \\        set a $t
        \\    }
        \\    return $a
        \\}
        \\proc fill {} {
        \\    global fib count
        \\    set fib(0) 0
        \\    set fib(1) 1
        \\    for {set i 2} {$i < 20} {incr i} {
        \\        set fib($i) [expr {$fib([expr {$i - 1}]) + $fib([expr {$i - 2}])}]
        \\        incr count
        \\    }
        \\}
        \\set count 0
        \\fill
        \\puts "fact [fact 7] gcd [gcd 1071 462] fib $fib(19) count $count"
        \\set sum 0
        \\for {set i 0} {$i < 100} {incr i} {
        \\    if {$i % 2 == 0} continue
        \\    if {$i > 50} break
        \\    incr sum $i
        \\}
        \\puts "sum $sum"
        \\set l {}
        \\foreach v {3 1 4 1 5} { lappend l [expr {$v * 2}] }
        \\set t 0
        \\foreach v $l { incr t $v }
        \\puts "list $t"
    ,
        \\fact 5040 gcd 21 fib 4181 count 18
        \\sum 625
        \\list 28
        \\
    );
}

test "6502: the stops print the line" {
    try expectStop("set x 32767\nincr x", .overflow, 2);
    try expectStop("set x 0\nputs [expr {5 / $x}]", .divide, 2);
    try expectStop("ztcl::board::array a 4\nset i 4\nset a($i) 1", .index, 3);
    try expectStop("ztcl::board::array a 4\nset i -1\nputs $a($i)", .index, 3);
    try expectStop("proc f {n} {\n  if {$n < 0} { return 0 }\n  return [f $n]\n}\nf 1", .stack, 1);
    try expectStop("set x 200\nputs [expr {$x * $x}]", .overflow, 2);
    try expectStop("set x -32768\nputs [expr {$x / -1}]", .overflow, 2);
    try expectStop("set x 1\nputs [expr {$x << -1}]", .shift, 2);
    try expectStop("set x 3\nputs [expr {$x << 14}]", .overflow, 2);
    try expectStop("ztcl::board::sid volume 16", .sid, 1);
    try expectStop("ztcl::board::sid gate 4 1", .sid, 1);
    try expectStop("ztcl::board::sid filter low 2048 1 1", .sid, 1);
    try expectStop("ztcl::board::sid filter low 1 16 1", .sid, 1);
    try expectStop("ztcl::board::sid note 4 440 1", .sid, 1);
}

test "6502: the errors of the build" {
    try expectBuildError("puts [expr {40000}]", "16 bits");
    try expectBuildError("set x 1.5", "double");
    try expectBuildError("puts \"a~b\"", "PETSCII");
    try expectBuildError("ztcl::board::array a 20000", "16384");
    try expectBuildError("ztcl::board::sid filter mid 1 1 1", "low, band, high");
    try expectBuildError("ztcl::board::sid filter low 1 1 4", "1, 2, 3");
    try expectBuildError("ztcl::board::sid note 1 c9 5", "c0 to a#7");
}

test "6502: after waits for its ms in cycles" {
    const x = try run(&board.c64, "after 10", .{});
    defer std.testing.allocator.free(x.out);
    const y = try run(&board.c64, "after 110", .{});
    defer std.testing.allocator.free(y.out);
    // 100 ms at 985248 Hz, within 2%.
    const d = y.r.cycles - x.r.cycles;
    try std.testing.expect(d > 96_500 and d < 100_500);
}

test "6502: the writes of the SID" {
    var w: std.ArrayList(sim.SidWrite) = .empty;
    defer w.deinit(std.testing.allocator);
    const x = try run(&board.c64,
        \\ztcl::board::sid volume 15
        \\ztcl::board::sid adsr 1 0 9 0 0
        \\ztcl::board::sid freq 1 440
        \\ztcl::board::sid pulse 2 2048
        \\ztcl::board::sid wave 1 saw
        \\ztcl::board::sid gate 1 1
        \\ztcl::board::sid wave 3 noise
        \\ztcl::board::sid gate 1 0
    , .{ .sid = &w });
    defer std.testing.allocator.free(x.out);
    try std.testing.expectEqual(@as(u8, 0), x.r.code);
    // 440 Hz on PAL: 440 * 2^24 / 985248 = 7492, as (440 * 4359) >> 8.
    const want = [_][2]u8{
        .{ 0x18, 0x0f },
        .{ 0x05, 0x09 },
        .{ 0x06, 0x00 },
        .{ 0x00, 0x44 },
        .{ 0x01, 0x1d },
        .{ 0x09, 0x00 },
        .{ 0x0a, 0x08 },
        .{ 0x04, 0x20 },
        .{ 0x04, 0x21 },
        .{ 0x12, 0x80 },
        .{ 0x04, 0x20 },
    };
    try std.testing.expectEqual(want.len, w.items.len);
    for (want, w.items) |e, got| {
        try std.testing.expectEqual(e[0], got.reg);
        try std.testing.expectEqual(e[1], got.value);
    }
    // The cycles go up.
    for (w.items[1..], w.items[0 .. w.items.len - 1]) |b, a| try std.testing.expect(b.cycle > a.cycle);
}

test "6502: the SID filter and note" {
    var w: std.ArrayList(sim.SidWrite) = .empty;
    defer w.deinit(std.testing.allocator);
    const x = try run(&board.c64,
        \\ztcl::board::sid volume 5
        \\ztcl::board::sid filter {low high} 1000 8 {1 3}
        \\ztcl::board::sid note 1 a4 1
    , .{ .sid = &w });
    defer std.testing.allocator.free(x.out);
    try std.testing.expectEqual(@as(u8, 0), x.r.code);
    // 1000 = $3e8: low 3 bits 0, high 8 bits $7d. The modes are bits 4 and 6.
    // A4 is 440 Hz: 7493 = $1d45, rounded; `freq` gives 7492.
    const want = [_][2]u8{
        .{ 0x18, 0x05 },
        .{ 0x15, 0x00 },
        .{ 0x16, 0x7d },
        .{ 0x17, 0x85 },
        .{ 0x18, 0x55 },
        .{ 0x00, 0x45 },
        .{ 0x01, 0x1d },
        .{ 0x04, 0x01 },
        .{ 0x04, 0x00 },
    };
    try std.testing.expectEqual(want.len, w.items.len);
    for (want, w.items) |e, got| {
        try std.testing.expectEqual(e[0], got.reg);
        try std.testing.expectEqual(e[1], got.value);
    }
}

test "6502: the .prg starts with the load address and the BASIC line" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var d: front.Diag = .{};
    const img = try gen.compile(arena.allocator(), &board.c64, "puts hi", &d);
    const p = try img.prg(arena.allocator());
    try std.testing.expectEqualSlices(u8, &.{ 0x01, 0x08, 0x0b, 0x08, 10, 0, 0x9e, '2', '0', '6', '1', 0, 0, 0 }, p[0..14]);
}

test "6502: peek and poke" {
    try expectOut(
        \\namespace import ztcl::board::*
        \\poke 1024 81
        \\poke 0xd020 300
        \\set a 1000
        \\poke [expr {$a + 25}] -1
        \\set c [expr {-10240 + 2}]
        \\poke $c 7
        \\puts "[peek 1024] [peek 53280] [peek 0x401] [peek [expr {$a + 24}]] [peek 55298]"
    ,
        \\81 44 255 81 7
        \\
    );
    try expectBuildError("ztcl::board::poke 70000 1", "0 to 65535");
}

test "6502: a list of int constants is a table" {
    try expectOut(
        \\set l {3 -1 4 1 -5 9 2 6}
        \\set t 0
        \\foreach v $l { incr t $v }
        \\set s 0
        \\foreach v {10 20 30 40 50} { incr s $v }
        \\lappend l 7
        \\puts "[llength $l] $t [lindex $l 4] [lindex $l end] $s"
        \\set l {1 2}
        \\puts [llength $l]
    ,
        \\9 19 -5 7 150
        \\2
        \\
    );
}

test "6502: a multiply, a divide, and a remainder by a power of two" {
    try expectOut(
        \\set x -7
        \\set y 300
        \\puts "[expr {$x / 4}] [expr {$x % 4}] [expr {$x * 8}] [expr {4 * $x}] [expr {$x % 16}] [expr {$y / 32}] [expr {$y % 32}]"
        \\set z -32768
        \\puts "[expr {$z / 2}] [expr {$z % 1024}] [expr {$y * 64}] [expr {$y / 3}]"
    ,
        \\-2 1 -56 -28 9 9 12
        \\-16384 0 19200 100
        \\
    );
    try expectStop("set y 5000\nset z [expr {$y * 8}]", .overflow, 2);
    try expectStop("set y -5000\nset z [expr {2 * $y * 4}]", .overflow, 2);
}
