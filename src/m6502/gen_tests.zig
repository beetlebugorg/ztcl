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
    try expectBuildError("ztcl::board::data 0x0900 {1 2}", "the program and its data need");
    try expectBuildError("ztcl::board::data 0xc000 {1 2}\nztcl::board::data 0xc001 {1 2}", "overlap");
    try expectBuildError("ztcl::board::data 0xc000 {1 256}", "not a byte");
}

test "6502: copy and fill" {
    try expectOut(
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
        \\}
        \\puts $n
    ,
        \\510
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
