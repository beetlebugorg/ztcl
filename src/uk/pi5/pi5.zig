//! The board layer of the Raspberry Pi 5 for an image with no operating
//! system. It has the console, the memory map, the heap, the timer, the
//! watchdog, the picture of the firmware, and the V3D, and it uses one core.
//! It has no network, no USB, and no card yet.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
pub const board = @import("board.zig");
pub const v3d = @import("v3d7hw.zig");
pub const v3d7 = @import("../pi/v3d7.zig");
pub const heap = @import("../heap.zig");
pub const timer = @import("../a64/timer.zig");
pub const boot = @import("../a64/boot.zig");
pub const cache = @import("cache.zig");
pub const hdmi = @import("hdmi.zig");
pub const usb = @import("usb.zig");
pub const eth = @import("eth.zig");
pub const lan = @import("lan.zig");
pub const rng = @import("rng.zig");

comptime {
    _ = boot;
}

/// `std.heap.page_allocator` of the image.
pub const os = struct {
    pub const heap = struct {
        pub const page_allocator = @import("../heap.zig").allocator;
    };
};

extern const __image_end: u8;

/// The memory that the ARM does not cache, for the V3D: its page table, and
/// `room` for programs and lists. The first MB is for calls of the firmware.
pub const table: *align(4096) [1 << 20]u32 = @ptrFromInt(board.shared + 0x10_0000);
pub const room_at = board.shared + 0x80_0000;
pub const room = @as([*]align(4096) u8, @ptrFromInt(room_at))[0 .. 64 << 20];

/// The memory of the two pictures of `hdmi.start`.
pub const pictures = [2]usize{ board.shared + 0x500_0000, board.shared + 0x600_0000 };

/// Starts the board: the memory map first, so that the code after it can read
/// a word from any address.
pub fn init(banner: []const u8) void {
    board.mmu();
    board.write(banner);
    heap.init(@intFromPtr(&__image_end), board.shared);
    timer.init();
    // An event about each 19 us wakes a core that waits (`sleep`): the
    // interrupt of the timer has no way to the core yet.
    const ctl: u64 = 1 << 2 | 9 << 4 | 3;
    asm volatile ("msr cntkctl_el1, %[v]\n isb"
        :
        : [v] "r" (ctl),
    );
}

pub fn sleep(_: ?*anyopaque, micros: i64) void {
    const end = timer.monoNow(null) + micros;
    while (timer.monoNow(null) < end) asm volatile ("wfe");
}
pub const event: @import("../../event.zig").Host = .{ .now = timer.monoNow, .sleep = sleep };

pub fn printf(comptime fmt: []const u8, args: anytype) void {
    var buf: [512]u8 = undefined;
    board.write(std.fmt.bufPrint(&buf, fmt, args) catch &buf);
}

pub fn log(comptime level: std.log.Level, comptime scope: @EnumLiteral(), comptime fmt: []const u8, args: anytype) void {
    _ = scope;
    printf("[" ++ @tagName(level) ++ "] " ++ fmt ++ "\n", args);
}

pub fn panic(msg: []const u8, ra: ?usize) noreturn {
    printf("tclos: panic: {s} at 0x{x}\n", .{ msg, ra orelse @returnAddress() });
    halt();
}

/// Ends the image: the watchdog starts the board again.
pub fn halt() noreturn {
    board.watchdog(1_000_000);
    while (true) asm volatile ("wfe");
}

pub export fn tclos_exception(index: u64, esr: u64, elr: u64, far: u64) callconv(.c) noreturn {
    printf("tclos: {s} exception from {s}: ESR 0x{x} ELR 0x{x} FAR 0x{x}\n", .{ boot.kinds[index & 3], boot.groups[(index >> 2) & 3], esr, elr, far });
    halt();
}
