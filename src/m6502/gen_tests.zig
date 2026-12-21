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
    return expectOutOn(&board.all, text, want);
}

/// The boards with RAM at $0400 to $FFFF: the scripts that write there.
const ram_c000 = [_]*const board.Board{ &board.c64, &board.c128 };

fn expectOutOn(boards: []const *const board.Board, text: []const u8, want: []const u8) !void {
    for (boards) |b| {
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

/// The output of a script on the C64 only, for the commands that the
/// C128 does not have.
fn expectOutC64(text: []const u8, want: []const u8) !void {
    const x = try run(&board.c64, text, .{});
    defer std.testing.allocator.free(x.out);
    try std.testing.expectEqualStrings(want, x.out);
    try std.testing.expectEqual(sim.Stop.done, x.r.stop);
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

test "6502: a byte array keeps the low byte of each value" {
    try expectOut(
        \\ztcl::board::array b 300 byte
        \\ztcl::board::array w 2
        \\for {set i 0} {$i < 300} {incr i} { set b($i) [expr {$i * 3}] }
        \\set w(0) 7
        \\set w(1) 9
        \\set b(5) -1
        \\set t 0
        \\for {set i 0} {$i < 100} {incr i} { incr t $b($i) }
        \\puts "$b(0) $b(1) $b(5) $b(86) $b(299) $t $w(0) $w(1)"
    ,
        \\0 3 255 2 129 11506 7 9
        \\
    );
    try expectStop("ztcl::board::array a 4 byte\nset i 4\nset a($i) 1", .index, 3);
    try expectBuildError("ztcl::board::array a 4 word", "int|double|byte");
}

test "6502: peek and poke" {
    try expectOutOn(&ram_c000,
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
    try expectBuildError("ztcl::board::poke 70000 1", "-32768 to 65535");
    try expectBuildError("ztcl::board::poke -40000 1", "-32768 to 65535");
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

test "6502: data at the load, and the raster table" {
    try expectOutC64(
        \\namespace import ztcl::board::*
        \\data 0xc000 {1 2 255}
        \\data 40960 {7}
        \\poke 0xc100 1
        \\poke 0xc101 0x20
        \\poke 0xc102 0xd0
        \\poke 0xc103 5
        \\raster on 0xc100
        \\raster off
        \\puts "[peek 0xc000] [peek 0xc001] [peek 0xc002] [peek 40960] [peek 788] [peek 789]"
    ,
        \\1 2 255 7 49 234
        \\
    );
    try expectBuildError("ztcl::board::data 0xd000 {1 2}", "data memory");
    try expectBuildError("ztcl::board::data 0x0900 {1 2}", "the program, its data, and its stack need");
    try expectBuildError("ztcl::board::data 0xc000 {1 2}\nztcl::board::data 0xc001 {1 2}", "overlap");
    try expectBuildError("ztcl::board::data 0xc000 {1 256}", "not a byte");
}

test "6502: a variable and a constant go to ACC in one pass" {
    try expectOutC64(
        \\namespace import ztcl::board::*
        \\set g 300
        \\proc f {i} {
        \\    global g
        \\    poke [expr {-16384 + $i}] 7
        \\    poke [expr {-16368 + $g}] [expr {$i & 15}]
        \\    poke 0xc020 $i
        \\    return [expr {($g + 256) - ($i | 1) + ($g ^ 1)}]
        \\}
        \\puts "[f 5] [peek 0xc005] [peek 0xc13c] [peek 0xc020] [expr {$g - 44}]"
    ,
        \\852 7 5 5 256
        \\
    );
}

test "6502: copy of each rest of a page, and a shift to the left" {
    try expectOutC64(
        \\namespace import ztcl::board::*
        \\for {set i 0} {$i < 600} {incr i} { poke [expr {-16384 + $i}] [expr {$i & 255}] }
        \\foreach n {1 2 3 4 5 7 255 256 257 513} {
        \\    fill -12288 600 0
        \\    copy -12287 -16381 $n
        \\    set sum 0
        \\    for {set i 0} {$i < 600} {incr i} { incr sum [expr {[peek [expr {-12288 + $i}]] >> 2}] }
        \\    puts -nonewline "$sum "
        \\}
        \\copy -16384 -16383 599
        \\puts "[peek -16384] [peek -15786] [peek -15785]"
    ,
        \\0 1 2 3 4 8 8064 8064 8064 16128 1 87 87
        \\
    );
}

test "6502: copy and fill" {
    try expectOutOn(&ram_c000,
        \\namespace import ztcl::board::*
        \\fill 0xc000 300 7
        \\poke 0xc000 1
        \\poke 0xc001 2
        \\copy 0xc100 0xc000 3
        \\copy 0xc200 0xc000 0
        \\fill 0xc300 -1 9
        \\puts "[peek 0xc100] [peek 0xc101] [peek 0xc102] [peek 0xc12b] [peek 0xc12c] [peek 0xc200] [peek 0xc300]"
    ,
        \\1 2 7 7 0 0 0
        \\
    );
}

test "6502: the globals start at 0, and a set of a constant needs no ACC" {
    try expectOutC64(
        \\set a 0
        \\set b 0
        \\set c -1
        \\set d 258
        \\set n 0
        \\proc p {} {
        \\    global a b c d n
        \\    for {set i 0} {$i < 20} {incr i} { incr n; incr a 2 }
        \\    set b 0
        \\    return [expr {$a + $b + $c + $d + $n}]
        \\}
        \\puts [p]
        \\set a 7
        \\puts "$a $c $d"
    ,
        \\317
        \\7 -1 258
        \\
    );
}

test "6502: a proc that is not recursive has its frame in the static RAM" {
    // f and h share bytes of the static RAM: h calls f in an argument of
    // f, and g calls both. fib is recursive and keeps its frame on the
    // stack.
    try expectOut(
        \\proc f {a b} { set t [expr {$a * 10}]; return [expr {$t + $b}] }
        \\proc h {x} { set y [f $x 1]; return [expr {$y + 1}] }
        \\proc g {x} {
        \\    set k 5
        \\    set r [f $x [h [f 1 2]]]
        \\    return [expr {$r + $k}]
        \\}
        \\proc fib {n} { if {$n < 2} { return $n }; return [expr {[fib [expr {$n - 1}]] + [fib [expr {$n - 2}]]}] }
        \\puts "[g 3] [h 4] [fib 10]"
    ,
        \\157 42 55
        \\
    );
}

test "6502: a compare reads variables in place, in the order of Tcl" {
    // bump changes g in the right side of a compare: the left side is
    // read first. A compare of a variable of a recursive proc goes
    // through ACC and B.
    try expectOut(
        \\set g 5
        \\proc bump {} { global g; incr g 10; return 7 }
        \\proc c {a b} {
        \\    global g
        \\    set n 0
        \\    if {$a < $b} { incr n 1 }
        \\    if {$a >= $b} { incr n 2 }
        \\    if {$a > $g} { incr n 4 }
        \\    if {$g <= $a} { incr n 8 }
        \\    if {$a == $b} { incr n 16 }
        \\    if {$a != $g} { incr n 32 }
        \\    if {$g < [bump]} { incr n 64 }
        \\    return $n
        \\}
        \\proc r {k} { if {$k <= 0} { return 0 }; if {$k > 300} { return [r [expr {$k - 300}]] }; return $k }
        \\puts "[c 3 4] [c 4 4] [c -300 300] [c 30000 -30000] [r 1000] $g"
    ,
        \\97 50 33 46 100 45
        \\
    );
}

test "6502: copy and fill of whole pages and a rest" {
    try expectOutOn(&ram_c000,
        \\namespace import ztcl::board::*
        \\fill 0xc000 600 5
        \\fill 0xc000 256 6
        \\copy 0xc400 0xc0fe 300
        \\puts "[peek 0xc0ff] [peek 0xc100] [peek 0xc257] [peek 0xc258] [peek 0xc401] [peek 0xc402] [peek 0xc52b] [peek 0xc52c]"
    ,
        \\6 5 5 0 6 5 5 0
        \\
    );
}

test "6502: a multiply by a small constant needs no loop of 16 steps" {
    // Each product equals the product of the loop of 16 steps of the
    // runtime, and each overflow stops.
    try expectOut(
        \\set vals {-32768 -10923 -10922 -4096 -128 -127 -3 -1 0 1 2 127 128 10922 10923 16383}
        \\set ok 0
        \\set bad 0
        \\foreach v $vals {
        \\    if {$v >= -10922 && $v <= 10922} {
        \\        if {$v * 3 == 3 * $v && $v * 3 == $v + $v + $v} { incr ok } else { incr bad }
        \\    }
        \\    if {$v >= -128 && $v <= 127} {
        \\        set w 256
        \\        if {$v * 256 == $v * $w && $v * 256 == 256 * $v} { incr ok } else { incr bad }
        \\    }
        \\    if {$v >= -819 && $v <= 819} {
        \\        set w 40
        \\        if {$v * 40 == $v * $w && $v * 24 == $v * 3 * 8 && $v * 12 == $v * 6 * 2} { incr ok } else { incr bad }
        \\    }
        \\    if {$v >= -16 && $v <= 15} {
        \\        set w 2048
        \\        if {$v * 2048 == $v * $w} { incr ok } else { incr bad }
        \\    }
        \\}
        \\puts "$ok $bad [expr {-128 * 256}] [expr {-10922 * 3}] [expr {-16 * 2048}]"
    ,
        \\34 0 -32768 -32766 -32768
        \\
    );
    try expectStop("set v 10923\nputs [expr {$v * 3}]", .overflow, 2);
    try expectStop("set v -10923\nputs [expr {$v * 3}]", .overflow, 2);
    try expectStop("set v 128\nputs [expr {$v * 256}]", .overflow, 2);
    try expectStop("set v -129\nputs [expr {256 * $v}]", .overflow, 2);
    try expectStop("set v 16\nputs [expr {$v * 2048}]", .overflow, 2);
    try expectStop("set v 820\nputs [expr {$v * 40}]", .overflow, 2);
}

test "6502: a compare in a condition branches on the flags" {
    try expectOut(
        \\set vals {-32768 -300 -1 0 1 255 256 32767}
        \\set n 0
        \\foreach a $vals {
        \\    foreach b $vals {
        \\        set r 0
        \\        if {$a < $b} { incr r 1 }
        \\        if {$a <= $b} { incr r 2 }
        \\        if {$a > $b} { incr r 4 }
        \\        if {$a >= $b} { incr r 8 }
        \\        if {$a == $b} { incr r 16 }
        \\        if {$a != $b} { incr r 32 }
        \\        if {$a < $b && $b > 0} { incr r 64 }
        \\        set n [expr {($n * 3 + $r) % 10007}]
        \\    }
        \\}
        \\set i 0
        \\while {$i < 5 && $i != 3} { incr i }
        \\puts "$n $i [expr {$n > 5 ? 1 : 2}]"
    ,
        \\7798 3 1
        \\
    );
}

test "6502: a right shift and a divide by a constant power of two" {
    try expectOut(
        \\set vals {-32768 -32767 -257 -256 -255 -129 -1 0 1 127 255 256 257 32767}
        \\set n 0
        \\foreach a $vals {
        \\    set s [expr {($a >> 1) + ($a >> 3) + ($a >> 7) + ($a >> 8) + ($a >> 9) + ($a >> 15) + ($a / 32) + ($a / 256)}]
        \\    set n [expr {($n * 3 + $s) % 1009}]
        \\    set t [expr {($a >> 2) + ($a >> 10) + ($a / 1024) + ($a / 4)}]
        \\    set n [expr {($n * 3 + $t) % 1009}]
        \\}
        \\puts $n
    ,
        \\49
        \\
    );
}

test "6502: a left shift and a multiply by a constant power of two" {
    try expectOut(
        \\set n 0
        \\foreach a {-16384 -16383 -1 0 1 16382 16383} {
        \\    set n [expr {($n * 3 + ($a << 1) / 64 + ($a * 2) / 128) % 1009}]
        \\}
        \\foreach a {-8192 -8191 -1 0 1 8190 8191} {
        \\    set n [expr {($n * 3 + ($a << 2) / 64 + ($a * 4) / 128) % 1009}]
        \\}
        \\foreach a {-4096 -4095 -1 0 1 4094 4095} {
        \\    set n [expr {($n * 3 + ($a << 3) / 64 + ($a * 8) / 128) % 1009}]
        \\}
        \\foreach a {-2048 -2047 -1 0 1 2046 2047} {
        \\    set n [expr {($n * 3 + ($a << 4) / 64 + ($a * 16) / 128) % 1009}]
        \\}
        \\foreach a {-1024 -1023 -1 0 1 1022 1023} {
        \\    set n [expr {($n * 3 + ($a << 5) / 64 + ($a * 32) / 128) % 1009}]
        \\}
        \\foreach a {-512 -511 -1 0 1 510 511} {
        \\    set n [expr {($n * 3 + ($a << 6) / 64 + ($a * 64) / 128) % 1009}]
        \\}
        \\foreach a {-256 -255 -1 0 1 254 255} {
        \\    set n [expr {($n * 3 + ($a << 7) / 64 + ($a * 128) / 128) % 1009}]
        \\}
        \\puts $n
    ,
        \\963
        \\
    );
    try expectStop("set x 256\nputs [expr {$x << 7}]", .overflow, 2);
    try expectStop("set x -257\nputs [expr {$x * 128}]", .overflow, 2);
    try expectStop("set x 16384\nputs [expr {$x * 2}]", .overflow, 2);
}

test "6502: the arrays and the frames go in the free RAM below the program" {
    try expectOutC64(
        \\ztcl::board::array a 8
        \\proc f {x y} {
        \\    global a
        \\    set z [expr {$x * 10 + $y}]
        \\    set a($x) $z
        \\    return $z
        \\}
        \\set s 0
        \\for {set i 0} {$i < 8} {incr i} { incr s [f $i 3] }
        \\puts "$s $a(0) $a(7)"
    ,
        \\304 3 73
        \\
    );
}

test "6502: the software stack in the free RAM holds a recursion" {
    try expectOutC64(
        \\ztcl::board::array a 4
        \\proc f {n} { if {$n < 2} { return $n }; return [expr {[f [expr {$n - 1}]] + [f [expr {$n - 2}]]}] }
        \\proc g {n} { if {$n == 0} { return 0 }; return [expr {1 + [g [expr {$n - 1}]]}] }
        \\set a(3) 5
        \\puts "[f 12] [g 40] $a(3)"
    ,
        \\144 40 5
        \\
    );
}

test "6502: raster on turns the KERNAL off, and puts still prints" {
    try expectOutC64(
        \\namespace import ztcl::board::*
        \\poke 0xc100 1
        \\poke 0xc101 0x20
        \\poke 0xc102 0xd0
        \\poke 0xc103 5
        \\raster on 0xc100
        \\puts "[peek 1] [expr {[peekw 0xfffe] != 0}] [expr {[peek 789] != 234}]"
        \\raster off
        \\puts "[peek 1] [peek 788] [peek 789]"
    ,
        \\53 1 1
        \\54 49 234
        \\
    );
}

test "6502: peekw reads an int of 2 bytes" {
    try expectOutC64(
        \\namespace import ztcl::board::*
        \\data 0xc000 {0x34 0x12 0xff 0xff 0x00 0x80}
        \\set a -16384
        \\puts "[peekw 0xc000] [peekw 0xc002] [peekw [expr {$a + 4}]]"
    ,
        \\4660 -1 -32768
        \\
    );
}

test "6502: a profile gives the cycles of each proc" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var d: front.Diag = .{};
    const img = try gen.compile(arena.allocator(), &board.c64, "proc slow {} { for {set i 0} {$i < 50} {incr i} {} }\nslow\nputs x", &d);
    const counts = try arena.allocator().alloc(u64, img.marks.len);
    const r = try gen.simulate(arena.allocator(), img, .{ .profile = counts });
    var slow: u64 = 0;
    var sum: u64 = 0;
    for (img.marks, counts) |m, n| {
        if (std.mem.eql(u8, m.name, "slow")) slow = n;
        sum += n;
    }
    try std.testing.expect(slow > 1000);
    try std.testing.expect(sum <= r.cycles);
}

test "6502: a simple left side after the right side keeps the order of Tcl" {
    try expectOut(
        \\set g 5
        \\proc bump {} { global g; incr g; return 1 }
        \\set a [expr {$g + [bump]}]
        \\set b [expr {10 - [bump]}]
        \\set L {4 5 6 7}
        \\set i 1
        \\set c [expr {$i - [lindex $L $i]}]
        \\set d [expr {3 < [lindex $L $i] * 2}]
        \\puts "$a $b $g $c $d"
    ,
        \\6 9 7 -4 1
        \\
    );
}

test "6502: a proc with no variables has no frame and still stops a deep recursion" {
    try expectOut("set n 0\nproc tick {} { global n; incr n }\ntick\ntick\nputs $n", "2\n");
    try expectStop("proc down {} { down }\ndown", .stack, 1);
}

test "6502: a constant operand of + - & | ^ on either side" {
    try expectOut(
        \\set x 300
        \\puts [expr {$x + 5}]
        \\puts [expr {5 + $x}]
        \\puts [expr {$x - 301}]
        \\puts [expr {$x & 255}]
        \\puts [expr {255 & $x}]
        \\puts [expr {$x & -256}]
        \\puts [expr {$x | 3}]
        \\puts [expr {$x ^ 256}]
        \\puts [expr {-16384 + $x}]
    , "305\n305\n-1\n44\n44\n256\n303\n44\n-16084\n");
    try expectStop("set x 32767\nputs [expr {$x + 1}]", .overflow, 2);
    try expectStop("set x -32768\nputs [expr {$x - 1}]", .overflow, 2);
}

test "6502: constants fold, and poke, copy, and fill take the short paths" {
    try expectOutC64(
        \\namespace import ztcl::board::*
        \\set a 3
        \\proc p {b} {
        \\    global a
        \\    poke [expr {-16384 + 40 * 2 + $b}] [expr {$a + 1}]
        \\    poke [expr {-16384 + 1}] $a
        \\    poke [expr {-16384 + 2}] [peek [expr {-16384 + 80 + $b}]]
        \\    set c [expr {$b + 1}]
        \\    poke [expr {-16384 + 3 + $b}] $c
        \\    fill [expr {-16384 + 200}] 4 $a
        \\    copy [expr {-16384 + 300 + $b}] [expr {-16384 + 200}] 4
        \\    puts [expr {-16384 + 40 * 2 + 5 - 3}]
        \\    puts [expr {(7 & 12) | (1 ^ 3) - -4}]
        \\}
        \\p 5
        \\set s 0
        \\foreach i {85 1 2 8 200 201 202 203 305 306 307 308 309} { set s [expr {($s * 3 + [peek [expr {-16384 + $i}]]) & 4095}] }
        \\puts $s
    , "-16302\n6\n1787\n");
}

test "6502: the first constants of the top level are in the image" {
    // A run of `set` of constants: the values go in the image, a later
    // `set` of a global in the run wins, and the arrays and the frames
    // still start at 0.
    try expectOut(
        \\set g0 -9
        \\set g1 -4
        \\set g2 1
        \\set g3 6
        \\set g4 11
        \\set g5 16
        \\set g6 21
        \\set g7 26
        \\set g8 31
        \\set g9 36
        \\set g10 41
        \\set g11 46
        \\set g12 51
        \\set g13 56
        \\set g14 61
        \\set g15 66
        \\set g16 71
        \\set g17 76
        \\set g18 81
        \\set g19 86
        \\set g20 91
        \\set g21 96
        \\set g22 101
        \\set g23 106
        \\set g24 111
        \\set g25 116
        \\set g26 121
        \\set g27 126
        \\set g28 131
        \\set g29 136
        \\set g30 141
        \\set g31 146
        \\set g32 151
        \\set g33 156
        \\set g34 161
        \\set g35 166
        \\set g36 171
        \\set g37 176
        \\set g38 181
        \\set g39 186
        \\set g3 0
        \\set g7 1234
        \\set g0 -1
        \\ztcl::board::array arr 8
        \\proc p {} {
        \\    global g0 g1 g2 g3 g4 g5 g6 g7 g8 g9 g10 g11 g12 g13 g14 g15 g16 g17 g18 g19 g20 g21 g22 g23 g24 g25 g26 g27 g28 g29 g30 g31 g32 g33 g34 g35 g36 g37 g38 g39
        \\    set s 0
        \\    set s [expr {($s * 3 + $g0) & 4095}]
        \\    set s [expr {($s * 3 + $g1) & 4095}]
        \\    set s [expr {($s * 3 + $g2) & 4095}]
        \\    set s [expr {($s * 3 + $g3) & 4095}]
        \\    set s [expr {($s * 3 + $g4) & 4095}]
        \\    set s [expr {($s * 3 + $g5) & 4095}]
        \\    set s [expr {($s * 3 + $g6) & 4095}]
        \\    set s [expr {($s * 3 + $g7) & 4095}]
        \\    set s [expr {($s * 3 + $g8) & 4095}]
        \\    set s [expr {($s * 3 + $g9) & 4095}]
        \\    set s [expr {($s * 3 + $g10) & 4095}]
        \\    set s [expr {($s * 3 + $g11) & 4095}]
        \\    set s [expr {($s * 3 + $g12) & 4095}]
        \\    set s [expr {($s * 3 + $g13) & 4095}]
        \\    set s [expr {($s * 3 + $g14) & 4095}]
        \\    set s [expr {($s * 3 + $g15) & 4095}]
        \\    set s [expr {($s * 3 + $g16) & 4095}]
        \\    set s [expr {($s * 3 + $g17) & 4095}]
        \\    set s [expr {($s * 3 + $g18) & 4095}]
        \\    set s [expr {($s * 3 + $g19) & 4095}]
        \\    set s [expr {($s * 3 + $g20) & 4095}]
        \\    set s [expr {($s * 3 + $g21) & 4095}]
        \\    set s [expr {($s * 3 + $g22) & 4095}]
        \\    set s [expr {($s * 3 + $g23) & 4095}]
        \\    set s [expr {($s * 3 + $g24) & 4095}]
        \\    set s [expr {($s * 3 + $g25) & 4095}]
        \\    set s [expr {($s * 3 + $g26) & 4095}]
        \\    set s [expr {($s * 3 + $g27) & 4095}]
        \\    set s [expr {($s * 3 + $g28) & 4095}]
        \\    set s [expr {($s * 3 + $g29) & 4095}]
        \\    set s [expr {($s * 3 + $g30) & 4095}]
        \\    set s [expr {($s * 3 + $g31) & 4095}]
        \\    set s [expr {($s * 3 + $g32) & 4095}]
        \\    set s [expr {($s * 3 + $g33) & 4095}]
        \\    set s [expr {($s * 3 + $g34) & 4095}]
        \\    set s [expr {($s * 3 + $g35) & 4095}]
        \\    set s [expr {($s * 3 + $g36) & 4095}]
        \\    set s [expr {($s * 3 + $g37) & 4095}]
        \\    set s [expr {($s * 3 + $g38) & 4095}]
        \\    set s [expr {($s * 3 + $g39) & 4095}]
        \\    puts "$g0 $g3 $g7 $g39 $s"
        \\    set g39 5
        \\}
        \\p
        \\puts "$arr(0) $arr(7) $g39"
    , "-1 0 1234 186 1374\n0 0 5\n");
}

test "6502: a compare with a constant in a condition" {
    try expectOut(
        \\set n 0
        \\foreach v {-32768 -5 0 4 5 6 32767} {
        \\    if {$v < 5} { incr n 1 }
        \\    if {$v >= 5} { incr n 10 }
        \\    if {$v > 5} { incr n 100 }
        \\    if {$v <= 5} { incr n 1000 }
        \\    if {5 < $v} { incr n 10000 }
        \\    if {$v == 5} { incr n -1 }
        \\    if {5 != $v} { incr n -2 }
        \\    if {-5 > $v} { incr n -3 }
        \\}
        \\puts $n
    , "25218\n");
}

test "6502: two adds of one line share the stop of an overflow" {
    try expectStop("set x 100\nset y 32700\nputs [expr {$x + 1 + $y}]", .overflow, 3);
    try expectStop("set x 32767\nset y 0\nputs [expr {$y + 1 + $x}]", .overflow, 3);
    try expectOut("set x 100\nputs [expr {$x + 1 + 2 - 3}]", "100\n");
}

test "6502: the globals with the most uses go in the zero page, and BASIC gets its bytes back" {
    try expectOut(
        \\set a 1
        \\set b 2
        \\for {set i 0} {$i < 10} {incr i} { set a [expr {$a + $b}] }
        \\puts "$a $b $i"
    , "21 2 10\n");
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var d: front.Diag = .{};
    const img = try gen.compile(arena.allocator(), &board.c64, "set a 0\nfor {set i 0} {$i < 3} {incr i} { incr a }\nputs $a", &d);
    // The code has LDA $39 or STA $39: a global in the zero page.
    var found = false;
    for (img.bytes[0 .. img.bytes.len - 1], 0..) |op, i| {
        if ((op == 0xa5 or op == 0x85) and img.bytes[i + 1] == 0x39) found = true;
    }
    try std.testing.expect(found);
}

test "nes: the cartridge waits for the vblank, reads the pad, and copies the update list" {
    const text =
        \\namespace import ztcl::board::*
        \\chr 16 {255 255 255 255 255 255 255 255 0 0 0 0 0 0 0 0}
        \\proc waitFrame {} {
        \\    set f [peek 0]
        \\    while {[peek 0] == $f} {}
        \\}
        \\set i 0
        \\foreach b {0x3f 0x00 4 0x0f 0x16 0x2a 0x30 0x21 0x08 0x83 1 1 1 0xff} {
        \\    poke [expr {0x300 + $i}] $b
        \\    incr i
        \\}
        \\poke 1 1
        \\poke 4 0x80
        \\poke 0x2000 0x80
        \\waitFrame
        \\poke 5 0x0a
        \\for {set n 0} {$n < 3} {incr n} {
        \\    waitFrame
        \\    poke 0x401d 1
        \\    puts "pad [peek 2] ready [peek 1]"
        \\    poke 0x401d 0
        \\}
    ;
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var d: front.Diag = .{};
    const img = try gen.compile(arena.allocator(), &board.nes, text, &d);
    const r = try gen.simulate(arena.allocator(), img, .{ .pads = &.{0x41}, .shots = &.{4} });
    try std.testing.expectEqual(sim.Stop.done, r.stop);
    try std.testing.expectEqualStrings("pad 65 ready 0\npad 65 ready 0\npad 65 ready 0\n", r.out);
    try std.testing.expectEqual(@as(u64, 3), r.works);
    try std.testing.expectEqual(@as(u64, 0), r.late);
    try std.testing.expectEqual(@as(u64, 0), r.bad);
    try std.testing.expect(r.vblank_max > 513 and r.vblank_max < 2273);
    try std.testing.expect(r.work_max > 0 and r.work_max < 29781);
    try std.testing.expectEqual(@as(usize, 1), r.pngs.len);
    try std.testing.expect(std.mem.startsWith(u8, r.pngs[0].png, "\x89PNG"));
    // The file: the header, then the PRG ROM with its vectors.
    const f = try img.prg(arena.allocator());
    try std.testing.expectEqual(@as(usize, 16 + 0x8000 + 0x2000), f.len);
    try std.testing.expectEqualSlices(u8, "NES\x1a", f[0..4]);
    try std.testing.expectEqual(@as(u8, 0x00), f[16 + 0x7ffc]);
    try std.testing.expectEqual(@as(u8, 0x80), f[16 + 0x7ffd]);
    try std.testing.expectEqual(@as(u8, 0xff), f[16 + 0x8000 + 16]);
}

test "nes: the errors of the build" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var d: front.Diag = .{};
    try std.testing.expectError(error.Subset, gen.compile(arena.allocator(), &board.nes, "ztcl::board::sid volume 3", &d));
    try std.testing.expect(std.mem.indexOf(u8, d.msg, "no SID") != null);
    try std.testing.expectError(error.Subset, gen.compile(arena.allocator(), &board.c64, "ztcl::board::chr 0 {1 2}", &d));
    try std.testing.expectError(error.Subset, gen.compile(arena.allocator(), &board.nes, "ztcl::board::chr 8190 {1 2 3}", &d));
    try std.testing.expectError(error.Subset, gen.compile(arena.allocator(), &board.nes, "ztcl::board::array a 1000", &d));
    // A byte array takes 1 byte for each element (#2572).
    _ = try gen.compile(arena.allocator(), &board.nes, "ztcl::board::array a 800 byte\nset a(799) 1", &d);
    try std.testing.expectError(error.Subset, gen.compile(arena.allocator(), &board.nes, "ztcl::board::array a 1000 byte", &d));
    try std.testing.expect(std.mem.indexOf(u8, d.msg, "static RAM") != null);
}

test "nes: a UxROM cartridge reads far data, copies the tiles to the CHR RAM, and keeps the bank in the NMI" {
    const text =
        \\namespace import ztcl::board::*
        \\chr 16 {11 22 33}
        \\far 1 0x8000 {1 2 3 4}
        \\far 5 0xbffe {0x34 0x12}
        \\data 0xfe00 {9}
        \\poke 4 0x80
        \\poke 0x2000 0x80
        \\set s 0
        \\for {set n 0} {$n < 2000} {incr n} {
        \\    incr s [farpeek 1 [expr {-32768 + ($n & 3)}]]
        \\}
        \\set b 5
        \\puts "$s [farpeekw $b 0xbffe] [farpeek 1 0x8003] [peek 0xfe00] [peek 0] "
        \\poke 4 0
        \\poke 0x2000 0
        \\peek 0x2002
        \\poke 0x2006 0
        \\poke 0x2006 16
        \\peek 0x2007
        \\puts "[peek 0x2007] [peek 0x2007] [peek 0x2007]"
    ;
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var d: front.Diag = .{};
    const img = gen.compile(arena.allocator(), &board.nes_uxrom, text, &d) catch |e| {
        std.debug.print("line {d}: {s}\n", .{ d.line, d.msg });
        return e;
    };
    const r = try gen.simulate(arena.allocator(), img, .{});
    try std.testing.expectEqual(sim.Stop.done, r.stop);
    try std.testing.expect(std.mem.startsWith(u8, r.out, "5000 4660 4 9 "));
    try std.testing.expect(std.mem.endsWith(u8, r.out, "\n11 22 33\n"));
    try std.testing.expect(r.frames > 2);
    const f = try img.prg(arena.allocator());
    try std.testing.expectEqual(@as(usize, 16 + 0x20000), f.len);
    try std.testing.expectEqualSlices(u8, &.{ 'N', 'E', 'S', 0x1a, 8, 0, 0x21, 0x08 }, f[0..8]);
    try std.testing.expectEqual(@as(u8, 7), f[11]);
    try std.testing.expectEqual(@as(u8, 3), f[16 + 0x4000 + 2]);
    try std.testing.expectEqual(@as(u8, 22), f[16 + 6 * 0x4000 + 17]);
    var d2: front.Diag = .{};
    try std.testing.expectError(error.Subset, gen.compile(arena.allocator(), &board.nes, "ztcl::board::farpeek 1 0x8000", &d2));
    try std.testing.expectError(error.Subset, gen.compile(arena.allocator(), &board.nes_uxrom, "ztcl::board::far 7 0x8000 {1}", &d2));
    try std.testing.expectError(error.Subset, gen.compile(arena.allocator(), &board.nes_uxrom, "ztcl::board::far 6 0x8000 {1}", &d2));
}

test "6502: a variable is the operand of an add, a subtract, or a mask" {
    try expectOutC64(
        \\proc f {a b} {
        \\    return [expr {($a - $b) * 1000 + ($b + $a) * 10 + ($a & $b) + ($a | $b) - ($a ^ $b)}]
        \\}
        \\set x 9
        \\set y 3
        \\puts "[expr {$x - $y}] [expr {$y - $x}] [expr {[f $x $y] + $x}] [expr {($x + 1) & $y}] [expr {$x ^ $y}]"
    ,
        \\6 -6 6131 2 10
        \\
    );
    try expectStop("set x 1\nset y 32767\nset z [expr {$x + 1}]\nset z [expr {$y + $x}]", .overflow, 4);
    try expectStop("set x -2\nset y 32767\nputs [expr {$x - $y}]", .overflow, 3);
}

test "6502: procs with no recursion and a return at the end" {
    try expectOutC64(
        \\proc a {x} { return [expr {$x + 1}] }
        \\proc b {x} { set y [a $x]
        \\    return [expr {$y * 2}] }
        \\proc c {} { puts [b 3]
        \\    return }
        \\c
        \\puts [a [b [a 0]]]
    ,
        \\8
        \\5
        \\
    );
}
