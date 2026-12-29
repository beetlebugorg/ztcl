//! The first image for the Raspberry Pi 5 with no operating system. It asks
//! the firmware for a picture on HDMI, writes what it finds there and to the
//! debug UART, starts the V3D, and draws moving boxes with it. The watchdog
//! ends each step that hangs, and the end: the board then starts its usual
//! system again. `pi5/tryboot.txt` tells how to start it.
//!
//!     zig build-exe first5.zig -target aarch64-freestanding-none \
//!         -mcpu cortex_a76+strict_align -O ReleaseSafe -fstrip -T pi/link.ld
//!     zig objcopy -O binary first5 first5.img
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const board = @import("pi5/board.zig");
const hw = @import("pi5/v3d7hw.zig");
const v3d7 = @import("pi/v3d7.zig");

comptime {
    _ = @import("a64/boot.zig");
}
pub const panic = std.debug.FullPanic(fail);
fn fail(msg: []const u8, ra: ?usize) noreturn {
    say("panic: {s} at {x}", .{ msg, ra orelse 0 });
    hold();
}
/// Leaves the text on the screen until the watchdog. With no screen, the time
/// until the usual system is back tells the result: a fault ends at once, a
/// hang takes 15 seconds, a wrong pixel 70, and a chip that works 20 seconds
/// and one more for each 50 microseconds of a picture.
fn hold() noreturn {
    if (screen == null) board.watchdog(100_000);
    while (true) asm volatile ("wfe");
}

pub export fn tclos_exception(index: u64, esr: u64, elr: u64, far: u64) callconv(.c) noreturn {
    say("exception {d}: esr {x} elr {x} far {x}", .{ index, esr, elr, far });
    hold();
}

var screen: ?board.Screen = null;
var row: u32 = 0;

/// Letters of 3 by 5 points, 15 bits from the top left.
const letters = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ:.-,";
const points = [_]u15{
    0b111101101101111, 0b010110010010111, 0b111001111100111, 0b111001111001111, 0b101101111001001, 0b111100111001111, 0b111100111101111, 0b111001001001001, 0b111101111101111, 0b111101111001111,
    0b010101111101101, 0b110101110101110, 0b011100100100011, 0b110101101101110, 0b111100110100111, 0b111100110100100, 0b011100101101011, 0b101101111101101, 0b111010010010111, 0b001001001101010,
    0b101101110101101, 0b100100100100111, 0b101111111101101, 0b110101101101101, 0b010101101101010, 0b110101110100100, 0b010101101110011, 0b110101110101101, 0b011100010001110, 0b111010010010010,
    0b101101101101111, 0b101101101101010, 0b101101111111101, 0b101101010101101, 0b101101010010010, 0b111001010100111, 0b000010000010000, 0b000000000000010, 0b000000111000000, 0b000000000010100,
};
comptime {
    std.debug.assert(points.len == letters.len);
}
const dot = 4;

/// Sets one point, with a color 0xffRRGGBB.
fn point(f: board.Screen, x: usize, y: usize, c: u32) void {
    if (f.depth == 32) {
        @as([*]volatile u32, @ptrFromInt(f.base + y * f.pitch))[x] = c;
    } else {
        @as([*]volatile u16, @ptrFromInt(f.base + y * f.pitch))[x] = @truncate((c >> 8 & 0xf800) | (c >> 5 & 0x07e0) | (c >> 3 & 0x001f));
    }
}

/// A line on the screen and on the UART.
fn say(comptime fmt: []const u8, args: anytype) void {
    var buf: [200]u8 = undefined;
    const s = std.fmt.bufPrint(&buf, fmt, args) catch return;
    board.write(s);
    board.write("\r\n");
    const f = screen orelse return;
    for (s, 0..) |c, i| {
        const g = std.mem.findScalar(u8, letters, std.ascii.toUpper(c)) orelse continue;
        for (0..15) |b| if (points[g] >> @intCast(14 - b) & 1 != 0) {
            const x = 20 + i * 4 * dot + b % 3 * dot;
            const y = 20 + row * 7 * dot + b / 3 * dot;
            if (x + dot > f.width or y + dot > f.height) continue;
            for (y..y + dot) |yy| {
                for (x..x + dot) |xx| point(f, xx, yy, 0xffffffff);
            }
        };
    }
    row += 1;
    board.barrier();
}

const table: *align(4096) [1 << 20]u32 = @ptrFromInt(board.shared + 0x10_0000);
const job_at = board.shared + 0x80_0000;

export fn tclos_main() callconv(.c) noreturn {
    // First: a step that hangs brings Linux back.
    board.watchdog(15_000_000);
    board.write("\r\nfirst image of the Pi 5\r\n");
    board.mmu();
    board.write("mmu on\r\n");
    screen = board.screen();
    if (screen) |f| {
        for (0..f.height) |y| for (0..f.width) |x| point(f, x, y, 0xff203040);
        say("TclOS on the Pi 5", .{});
        say("{d} by {d}, {d} bits, at {x}", .{ f.width, f.height, f.depth, f.base });
    } else board.write("no picture from the firmware\r\n");
    say("arm {d} MHz", .{board.clockMax(3) / 1_000_000});
    hw.init(table) catch |e| {
        say("graphics chip: {s}", .{@errorName(e)});
        say("ident {x} {x}", .{ hw.ident[0], hw.ident[1] });
        hold();
    };
    say("graphics chip on, {d} MHz", .{hw.clock_hz / 1_000_000});
    draw();
}

const count = 200;
fn draw() noreturn {
    // With no screen, the picture goes to memory: the UART tells the times.
    const f = screen orelse board.Screen{ .base = board.shared + 0x400_0000, .width = 1920, .height = 1080, .pitch = 7680, .depth = 32 };
    // The text stays: the chip draws below it.
    const top = 210;
    // The chip draws 32 bits. With another depth, its picture is copied.
    const direct = f.depth == 32;
    const t: v3d7.Target = .{ .addr = @intCast(if (direct) f.base + top * f.pitch else board.shared + 0x400_0000), .width = f.width, .height = f.height - top, .stride = if (direct) f.pitch else f.width * 4, .bgra = true };
    const mem = @as([*]u8, @ptrFromInt(job_at))[0..v3d7.size(t, count)];
    var fills: [count]v3d7.Fill = undefined;
    var n: u32 = 0;
    var sum: u64 = 0;
    const start = board.nowUs();
    board.watchdog(15_000_000);
    while (true) : (n += 1) {
        for (&fills, 0..) |*b, i| {
            const k: u32 = @intCast(i);
            const x = (k * 97 + n * (1 + k % 7)) % (t.width - 80);
            const y = (k * 53 + n * (1 + k % 3)) % (t.height - 60);
            b.* = .{ .x0 = @intCast(x), .y0 = @intCast(y), .x1 = @intCast(x + 80), .y1 = @intCast(y + 60), .rgba = .{ @truncate(k * 41), @truncate(k * 83 + 60), @truncate(k * 19 + 90), 255 } };
        }
        const j = v3d7.build(mem, job_at, t, .{ 0x10, 0x20, 0x30, 0xff }, &fills);
        const t0 = board.nowUs();
        hw.run(j) catch |e| {
            say("job {d}: {s}", .{ n, @errorName(e) });
            const s = hw.state();
            say("state {x} {x} {x} {x}", .{ s[0], s[1], s[2], s[3] });
            say("state {x} {x} {x} {x}", .{ s[4], s[5], s[6], s[7] });
            hold();
        };
        sum += board.nowUs() - t0;
        if (!direct) for (0..t.height) |y| {
            const p: [*]volatile u32 = @ptrFromInt(t.addr + y * t.stride);
            for (0..t.width) |x| point(f, x, y + top, p[x]);
        };
        // On a screen, two minutes.
        if (screen != null and board.nowUs() - start < 115_000_000) board.watchdog(5_000_000);
        if (n == 100) {
            const bad = wrong(t, &fills);
            say("{d} wrong pixels", .{bad});
            if (screen == null) {
                const end = start + if (bad > 0) 70_000_000 else 20_000_000 + sum / 101 * 20_000;
                while (board.nowUs() < end) board.watchdog(1_000_000);
                hold();
            }
        }
        if (n == 100) say("200 boxes: {d} us", .{sum / 101});
        // About 60 pictures a second.
        while (board.nowUs() < start + @as(u64, n) * 16_667) {}
    }
}

/// How many pixels of the picture are not as FILLS say.
fn wrong(t: v3d7.Target, fills: []const v3d7.Fill) u32 {
    var bad: u32 = 0;
    for (0..t.height) |y| {
        const p: [*]volatile u32 = @ptrFromInt(t.addr + y * t.stride);
        for (0..t.width) |x| {
            var want: [4]u8 = .{ 0x30, 0x20, 0x10, 0xff };
            var i = fills.len;
            while (i > 0) : (i -= 1) {
                const f = &fills[i - 1];
                if (x < f.x0 or x >= f.x1 or y < f.y0 or y >= f.y1) continue;
                want = .{ f.rgba[2], f.rgba[1], f.rgba[0], 255 };
                break;
            }
            if (p[x] != @as(u32, @bitCast(want))) bad += 1;
        }
        if (y % 50 == 0) board.watchdog(15_000_000);
    }
    return bad;
}
