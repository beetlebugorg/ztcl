//! The tests of the AVR back end: scripts of the subset, compiled and run
//! in the simulator, with the output that tclsh gives for each.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const gen = @import("gen.zig");
const board = @import("board.zig");
const front = @import("../subset/front.zig");
const rt = @import("rt.zig");

fn run(b: *const board.Board, text: []const u8) !struct { []const u8, gen.RunResult } {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var d: front.Diag = .{};
    const img = gen.compile(arena.allocator(), b, text, &d) catch |e| {
        std.debug.print("line {d}: {s}\n", .{ d.line, d.msg });
        return e;
    };
    const r = try gen.simulate(std.testing.allocator, b, img.words, .{});
    return .{ r.out, r };
}

fn expectOut(text: []const u8, want: []const u8) !void {
    for ([_]*const board.Board{ &board.mega2560, &board.uno }) |b| {
        const out, const r = try run(b, text);
        defer std.testing.allocator.free(out);
        std.testing.expectEqualStrings(want, out) catch |e| {
            std.debug.print("board {s}, stop {s}, code {d}\n", .{ b.name, @tagName(r.stop), r.code });
            return e;
        };
        try std.testing.expectEqual(@as(u8, 0), r.code);
    }
}

fn expectStop(text: []const u8, code: rt.Code, line: u32) !void {
    const out, const r = try run(&board.mega2560, text);
    defer std.testing.allocator.free(out);
    try std.testing.expectEqual(@backingInt(code), r.code);
    var buf: [128]u8 = undefined;
    const want = try std.fmt.bufPrint(&buf, "error: {s} at line {d}\n", .{ code.text(), line });
    std.testing.expect(std.mem.endsWith(u8, out, want)) catch |e| {
        std.debug.print("output: {s}\n", .{out});
        return e;
    };
}

test "puts, arithmetic, and the division of Tcl" {
    try expectOut(
        \\puts "hello"
        \\set x 7
        \\set y -2
        \\puts "[expr {$x + $y}] [expr {$x - $y}] [expr {$x * $y}]"
        \\puts "[expr {$x / $y}] [expr {$x % $y}] [expr {-7 / 2}] [expr {-7 % 2}] [expr {-7 / -2}] [expr {-7 % -2}]"
        \\puts "[expr {1 << 10}] [expr {-256 >> 4}] [expr {5 & 3}] [expr {5 | 3}] [expr {5 ^ 3}] [expr {~5}]"
        \\puts "[expr {2147483647}] [expr {-2147483647 - 1}] [expr {-$x}] [expr {!$x}] [expr {!0}]"
        \\puts "[expr {3 < 4}] [expr {3 > 4}] [expr {4 <= 4}] [expr {5 >= 6}] [expr {3 == 3}] [expr {3 != 3}]"
        \\puts "[expr {1 && 0}] [expr {0 || 7}] [expr {$x > 3 ? 10 : 20}] [expr {abs(-9)}] [expr {min(4, 2, 8)}] [expr {max(4, 2, 8)}]"
        \\puts -nonewline "no newline"
    ,
        \\hello
        \\5 9 -14
        \\-4 -1 -4 1 3 -1
        \\1024 -16 1 7 6 -6
        \\2147483647 -2147483648 -7 0 1
        \\1 0 1 0 1 0
        \\0 1 10 9 2 8
        \\no newline
    );
}

test "loops, procs, recursion, globals, and arrays" {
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
        \\puts "fact [fact 12] gcd [gcd 1071 462] fib $fib(19) count $count"
        \\set sum 0
        \\for {set i 0} {$i < 100} {incr i} {
        \\    if {$i % 2 == 0} continue
        \\    if {$i > 50} break
        \\    incr sum $i
        \\}
        \\puts "sum $sum"
    ,
        \\fact 479001600 gcd 21 fib 4181 count 18
        \\sum 625
        \\
    );
}

test "the stops print the line" {
    try expectStop("set x 2147483647\nincr x", .overflow, 2);
    try expectStop("set x 0\nputs [expr {5 / $x}]", .divide, 2);
    try expectStop("ztcl::board::array a 4\nset i 4\nset a($i) 1", .index, 3);
    try expectStop("proc f {n} {\n  if {$n < 0} { return 0 }\n  return [f $n]\n}\nf 1", .stack, 1);
    try expectStop("set x 100000\nputs [expr {$x * $x}]", .overflow, 2);
    try expectStop("ztcl::board::pin write 99 1", .pin, 1);
}

test "the board: pins, the ADC, the EEPROM, millis, and the UART" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var d: front.Diag = .{};
    const img = try gen.compile(arena.allocator(), &board.mega2560,
        \\ztcl::board::pin mode 13 out
        \\ztcl::board::pin write 13 1
        \\ztcl::board::pin mode 2 pullup
        \\puts "pin [ztcl::board::pin read 2] adc [ztcl::board::adc 3]"
        \\ztcl::board::eeprom write 10 42
        \\puts "eeprom [ztcl::board::eeprom read 10]"
        \\set t [clock milliseconds]
        \\after 5
        \\set dt [expr {[clock milliseconds] - $t}]
        \\puts "waited [expr {$dt >= 5 && $dt <= 6}]"
        \\set c [ztcl::board::uart read]
        \\ztcl::board::uart write $c
        \\ztcl::board::uart write 10
    , &d);
    var adc: [16]u16 = @splat(0);
    adc[3] = 777;
    var trace: std.ArrayList(@import("sim.zig").Write) = .empty;
    defer trace.deinit(std.testing.allocator);
    const r = try gen.simulate(std.testing.allocator, &board.mega2560, img.words, .{ .in = "Z", .adc = adc, .trace = &trace });
    defer std.testing.allocator.free(r.out);
    // An input with its pull-up and nothing outside reads 1.
    try std.testing.expectEqualStrings("pin 1 adc 777\neeprom 42\nwaited 1\nZ\n", r.out);
    try std.testing.expectEqual(@as(u8, 0), r.code);
    // Pin 13 is PB7: DDRB (0x24) and PORTB (0x25) get bit 7.
    var ddr = false;
    var port = false;
    for (trace.items) |w| {
        if (w.addr == 0x24 and w.value & 0x80 != 0) ddr = true;
        if (w.addr == 0x25 and w.value & 0x80 != 0) port = true;
    }
    try std.testing.expect(ddr and port);
}

test "a reserved pin of the CR-10 V3" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var d: front.Diag = .{};
    try std.testing.expectError(error.Subset, gen.compile(arena.allocator(), &board.cr10v3, "ztcl::board::pin write 10 1", &d));
    try std.testing.expect(std.mem.indexOf(u8, d.msg, "the heater of the hot end") != null);
    // A pin from a variable stops at run time.
    const img = try gen.compile(arena.allocator(), &board.cr10v3, "set p 8\nztcl::board::pin write $p 1", &d);
    const r = try gen.simulate(std.testing.allocator, &board.cr10v3, img.words, .{});
    defer std.testing.allocator.free(r.out);
    try std.testing.expectEqual(@backingInt(rt.Code.reserved), r.code);
}

test "the display of the CR-10 V3: puts lcd, goto, clear, and a stop" {
    const out, const r = try run(&board.cr10v3,
        \\ztcl::board::lcd clear
        \\puts lcd "temp [expr {200 + 5}]"
        \\ztcl::board::lcd goto 2 3
        \\puts -nonewline lcd "x"
        \\puts "serial"
        \\ztcl::board::lcd goto 4 0
    );
    defer std.testing.allocator.free(out);
    try std.testing.expectEqualStrings("serial\n\nerror: no such place on the display: row 0 to 3, column 0 to 15 at line 6\n", out);
    try std.testing.expectEqual(@backingInt(rt.Code.lcd), r.code);
    try std.testing.expectEqual(@as(u32, 0), r.lcd_bad);
    const lines = r.lcd.?;
    try std.testing.expectEqualStrings("temp 205        ", &lines[0]);
    try std.testing.expectEqualStrings("   x            ", &lines[2]);
}
