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
const sim = @import("sim.zig");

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

fn pixelAt(g: *const [64][16]u8, x: usize, y: usize) bool {
    return (g[y][x / 8] >> @intCast(7 - x % 8)) & 1 != 0;
}

test "the shapes of the display: rect, circle, arc, invert, clipped at the edge" {
    const out, const r = try run(&board.cr10v3,
        \\ztcl::board::lcd rect 2 2 10 5
        \\ztcl::board::lcd circle 40 20 8 -fill
        \\ztcl::board::lcd circle 125 60 10
        \\ztcl::board::lcd arc 90 30 10 0 90
        \\ztcl::board::lcd invert 0 0 4 4
        \\ztcl::board::lcd show
    );
    defer std.testing.allocator.free(out);
    try std.testing.expectEqualStrings("", out);
    const g = &r.gdram.?;
    // The corner of the rect, inverted, and the inside of the rect.
    try std.testing.expect(!pixelAt(g, 2, 2));
    try std.testing.expect(pixelAt(g, 1, 1));
    try std.testing.expect(pixelAt(g, 11, 6));
    try std.testing.expect(!pixelAt(g, 6, 4));
    // The filled circle, the arc at 0 and 90 degrees, and not at 180.
    try std.testing.expect(pixelAt(g, 40, 20));
    try std.testing.expect(pixelAt(g, 100, 30));
    try std.testing.expect(pixelAt(g, 90, 20));
    try std.testing.expect(!pixelAt(g, 80, 30));
    // The circle at the corner, clipped.
    try std.testing.expect(pixelAt(g, 115, 60));
}

test "text in the graphics: the small and the big font, and an int" {
    const out, const r = try run(&board.cr10v3,
        \\set n 7
        \\ztcl::board::lcd text 0 0 "A$n"
        \\ztcl::board::lcd text 0 10 "A" -font big
        \\ztcl::board::lcd show
    );
    defer std.testing.allocator.free(out);
    try std.testing.expectEqualStrings("", out);
    const g = &r.gdram.?;
    // The bar of the A on row 3, the 7 after a column of space, and the
    // big A at 2 times: its bar on rows 16 and 17.
    for (0..5) |x| try std.testing.expect(pixelAt(g, x, 3));
    try std.testing.expect(!pixelAt(g, 5, 0));
    try std.testing.expect(pixelAt(g, 6, 0));
    for (0..10) |x| try std.testing.expect(pixelAt(g, x, 16) and pixelAt(g, x, 17));
}

test "pwm: the timer of the pin, a duty in OCR, and 0 and 255 as plain levels" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var d: front.Diag = .{};
    // Pin 9 is OC2B, pin 7 is OC4B, on the fans of the CR-10 V3.
    const img = try gen.compile(arena.allocator(), &board.cr10v3,
        \\ztcl::board::claim fan
        \\ztcl::board::pwm 9 128
        \\ztcl::board::pwm 7 255
        \\set d 300
        \\ztcl::board::pwm 9 $d
    , &d);
    var trace: std.ArrayList(@import("sim.zig").Write) = .empty;
    defer trace.deinit(std.testing.allocator);
    const r = try gen.simulate(std.testing.allocator, &board.cr10v3, img.words, .{ .trace = &trace });
    defer std.testing.allocator.free(r.out);
    try std.testing.expectEqual(@backingInt(rt.Code.pwm), r.code);
    var ocr2b: ?u8 = null;
    var tccr2a: u8 = 0;
    var tccr4a: u8 = 0;
    var porth: u8 = 0;
    for (trace.items) |w| switch (w.addr) {
        0xb4 => ocr2b = w.value,
        0xb0 => tccr2a = w.value,
        0xa0 => tccr4a = w.value,
        0x102 => porth = w.value,
        else => {},
    };
    // OCR2B 128 with COM2B1 and fast PWM; timer 4 off and PH4 high.
    try std.testing.expectEqual(@as(?u8, 128), ocr2b);
    try std.testing.expectEqual(@as(u8, 0x23), tccr2a);
    try std.testing.expectEqual(@as(u8, 0), tccr4a & 0x20);
    try std.testing.expect(porth & 0x10 != 0);
}

/// The net steps on the pins of the Y driver of the CR-10 V3 in a
/// trace: each rise of STEP, by the level of DIR at the rise.
fn netSteps(trace: []const sim.Write, invert: bool) i64 {
    const b = &board.cr10v3;
    const sp = b.pins[60];
    const dp = b.pins[61];
    const s_addr = @backingInt(sp.port) + 2;
    const d_addr = @backingInt(dp.port) + 2;
    var level: u8 = 0;
    var dir: u8 = 0;
    var net: i64 = 0;
    for (trace) |w| {
        if (w.addr == d_addr) dir = (w.value >> dp.bit) & 1;
        if (w.addr == s_addr) {
            const now = (w.value >> sp.bit) & 1;
            if (now == 1 and level == 0) net += if ((dir == 1) != invert) 1 else -1;
            level = now;
        }
    }
    return net;
}

test "a stepper runs in the background, turns back in the middle of a move, and its pulses match its place" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var d: front.Diag = .{};
    const img = gen.compile(arena.allocator(), &board.cr10v3,
        \\namespace import ztcl::board::*
        \\stepper y -axis y -speed 5000 -accel 50000 -invert-dir 1 -idle-off 10
        \\y moveto 1000
        \\after 30
        \\set mid [y position]
        \\y moveto -200
        \\while {[y busy]} {}
        \\puts "[expr {$mid > 0 && $mid < 1000}] [y position] [y target]"
        \\y move 37
        \\while {[y busy]} {}
        \\y zero
        \\puts "[y position] [y busy]"
    , &d) catch |e| {
        std.debug.print("line {d}: {s}\n", .{ d.line, d.msg });
        return e;
    };
    var trace: std.ArrayList(sim.Write) = .empty;
    defer trace.deinit(std.testing.allocator);
    const r = try gen.simulate(std.testing.allocator, &board.cr10v3, img.words, .{ .trace = &trace, .max_cycles = 200_000_000 });
    defer std.testing.allocator.free(r.out);
    try std.testing.expectEqualStrings("1 -200 -200\n0 0\n", r.out);
    try std.testing.expectEqual(@as(i64, -163), netSteps(trace.items, true));
}

test "an encoder counts the clicks of the knob and the presses of its button" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var d: front.Diag = .{};
    const img = try gen.compile(arena.allocator(), &board.cr10v3,
        \\ztcl::board::encoder knob -a 33 -b 31 -button 35
        \\after 50
        \\puts "[knob count] [knob pressed]"
        \\after 100
        \\puts "[knob count] [knob pressed] [knob pressed]"
        \\knob zero
        \\puts [knob count]
    , &d);
    // A click up from 10 ms (A, pin 33, ahead of B), a press at 60 ms, then two clicks down.
    const drive = [_]gen.Drive{
        .{ .pin = 33, .level = 0, .at = 10 },  .{ .pin = 31, .level = 0, .at = 20 },
        .{ .pin = 33, .level = 1, .at = 30 },  .{ .pin = 31, .level = 1, .at = 40 },
        .{ .pin = 35, .level = 0, .at = 60 },  .{ .pin = 35, .level = 1, .at = 120 },
        .{ .pin = 31, .level = 0, .at = 70 },  .{ .pin = 33, .level = 0, .at = 75 },
        .{ .pin = 31, .level = 1, .at = 80 },  .{ .pin = 33, .level = 1, .at = 85 },
        .{ .pin = 31, .level = 0, .at = 90 },  .{ .pin = 33, .level = 0, .at = 95 },
        .{ .pin = 31, .level = 1, .at = 100 }, .{ .pin = 33, .level = 1, .at = 105 },
    };
    const r = try gen.simulate(std.testing.allocator, &board.cr10v3, img.words, .{ .drive = &drive, .max_cycles = 100_000_000 });
    defer std.testing.allocator.free(r.out);
    try std.testing.expectEqualStrings("1 0\n-1 1 0\n0\n", r.out);
    // With 2 changes a click, the same turns count twice.
    const img2 = try gen.compile(arena.allocator(), &board.cr10v3, "ztcl::board::encoder knob -a 33 -b 31 -steps-per-detent 2\nafter 50\nputs [knob count]", &d);
    const r2 = try gen.simulate(std.testing.allocator, &board.cr10v3, img2.words, .{ .drive = drive[0..4], .max_cycles = 100_000_000 });
    defer std.testing.allocator.free(r2.out);
    try std.testing.expectEqualStrings("2\n", r2.out);
}

test "the errors of a stepper and an encoder" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const cases = [_]struct { []const u8, []const u8 }{
        .{ "ztcl::board::stepper y -axis q", "has no axis \"q\"; the axes are: x y z e" },
        .{ "ztcl::board::stepper y -step 10 -dir 61", "pin 10 is the heater of the hot end" },
        .{ "ztcl::board::stepper y -axis y -speed 20000", "-speed of y: 20000 is outside 1 to 10000" },
        .{ "ztcl::board::stepper y -axis y\ny moveto", "usage: y moveto POS" },
        .{ "ztcl::board::stepper y -axis y\ny spin", "no such form of y" },
        .{ "ztcl::board::stepper y -axis y -fast 1", "bad option \"-fast\"" },
        .{ "proc p {} {ztcl::board::stepper y -axis y}\np", "goes at the top level" },
        .{ "set s 5\nztcl::board::stepper y -axis y -speed $s", "must be known before the run" },
        .{ "ztcl::board::encoder k -a 33", "needs -a PIN and -b PIN" },
        .{ "ztcl::board::encoder k -a 33 -b 31 -steps-per-detent 3", "2 or 4" },
        .{ "ztcl::board::lcd rect 1 2 3", "usage: ztcl::board::lcd rect X Y W H ?-fill?" },
        .{ "ztcl::board::pwm 9 10", "pin 9 is the part fan" },
        .{ "ztcl::board::claim fan\nztcl::board::pwm 13 10", "pin 13 has no PWM on cr10v3; the PWM pins are: 10 9 5" },
        .{ "ztcl::board::claim fan\nset p 9\nztcl::board::pwm $p 10", "the pin of pwm is a number" },
        .{ "ztcl::board::lcd text 0 0 hi -font huge", "no font \"huge\"" },
        .{ "ztcl::board::lcd circle 1 2 3 -empty", "usage: ztcl::board::lcd circle X Y R ?-fill?" },
    };
    for (cases) |c| {
        var d: front.Diag = .{};
        try std.testing.expectError(error.Subset, gen.compile(arena.allocator(), &board.cr10v3, c[0], &d));
        if (std.mem.indexOf(u8, d.msg, c[1]) == null) {
            std.debug.print("{s}: {s}\n", .{ c[0], d.msg });
            return error.TestUnexpectedResult;
        }
    }
}

test "moves of many lengths at many speeds end on the target with no overshoot" {
    // Four motors, each with its own speed and acceleration, each moving
    // forward only: a pass of the target and a return would change the
    // dir pin. Each move waits on the end of the last.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var d: front.Diag = .{};
    const img = gen.compile(arena.allocator(), &board.cr10v3,
        \\namespace import ztcl::board::*
        \\stepper x -axis x -speed 10000 -accel 10000000
        \\stepper y -axis y -speed 8000 -accel 40000
        \\stepper z -axis z -speed 1000 -accel 400000
        \\stepper e -axis e -speed 3000 -accel 2000
        \\foreach n [list 1 2 3 5 7 10 33 100 1000] {
        \\    x move $n
        \\    y move $n
        \\    z move $n
        \\    e move $n
        \\    while {[x busy] || [y busy] || [z busy] || [e busy]} {}
        \\    puts "[x position] [y position] [z position] [e position]"
        \\}
    , &d) catch |e| {
        std.debug.print("line {d}: {s}\n", .{ d.line, d.msg });
        return e;
    };
    var trace: std.ArrayList(sim.Write) = .empty;
    defer trace.deinit(std.testing.allocator);
    const r = try gen.simulate(std.testing.allocator, &board.cr10v3, img.words, .{ .trace = &trace, .max_cycles = 400_000_000 });
    defer std.testing.allocator.free(r.out);
    try std.testing.expectEqual(sim.Stop.sleep, r.stop);
    try std.testing.expectEqualStrings(
        \\1 1 1 1
        \\3 3 3 3
        \\6 6 6 6
        \\11 11 11 11
        \\18 18 18 18
        \\28 28 28 28
        \\61 61 61 61
        \\161 161 161 161
        \\1161 1161 1161 1161
        \\
    , r.out);
    for (board.cr10v3.axes) |ax| {
        const sp = board.cr10v3.pins[ax.step];
        const dp = board.cr10v3.pins[ax.dir];
        const s_addr = @backingInt(sp.port) + 2;
        const d_addr = @backingInt(dp.port) + 2;
        var level: u8 = 0;
        var dir: ?u8 = null;
        var rises: i64 = 0;
        for (trace.items) |w| {
            if (w.addr == d_addr) {
                const now = (w.value >> dp.bit) & 1;
                if (dir != null and rises > 0 and now != dir.?) {
                    std.debug.print("axis {s}: the dir pin changed after {d} steps\n", .{ ax.name, rises });
                    return error.TestUnexpectedResult;
                }
                dir = now;
            }
            if (w.addr == s_addr) {
                const now = (w.value >> sp.bit) & 1;
                if (now == 1 and level == 0) rises += 1;
                level = now;
            }
        }
        try std.testing.expectEqual(@as(i64, 1161), rises);
    }
}
