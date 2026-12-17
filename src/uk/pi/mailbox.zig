//! The mailbox of the VideoCore firmware for the Tcl OS (ztcl#2440):
//! the property interface on channel 8.
//!
//! A call is a buffer of 32-bit words, aligned to 16 bytes: the size of
//! the buffer, a request code of 0, then tags, each with its id, the size
//! of its value buffer, a request code, and the value buffer, and an end
//! tag of 0. The firmware writes the answers in place and sets the code
//! of the buffer to 0x80000000 on success.
//!
//! The ARM writes the bus address of the buffer, with the channel in the
//! low 4 bits, to the write register of mailbox 1 when its status has no
//! FULL bit (31). It reads mailbox 0 while its status has no EMPTY bit
//! (30), until a word with the same address and channel comes. The
//! buffer is in cached memory, so the ARM cleans its lines to the RAM
//! before the call and invalidates them after it. The bus address is
//! the ARM address in the uncached alias at 0xC0000000.
//!
//! Sources: the wiki of the firmware of the Raspberry Pi, "Mailboxes",
//! "Accessing mailboxes", and "Mailbox property interface".
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const board = @import("board.zig");
const timer = @import("../a64/timer.zig");

const base = board.peri_base + 0xb880;
const READ = 0x00;
const STATUS0 = 0x18;
const WRITE1 = 0x20;
const STATUS1 = 0x38;
const full: u32 = 1 << 31;
const empty: u32 = 1 << 30;
const channel_props: u32 = 8;

pub const tag_arm_memory: u32 = 0x0001_0005;

fn reg(off: usize) *volatile u32 {
    return @ptrFromInt(base + off);
}

const line: usize = 64;

fn clean(buf: []align(16) u32) void {
    var a = @intFromPtr(buf.ptr) & ~(line - 1);
    const end = @intFromPtr(buf.ptr) + buf.len * 4;
    while (a < end) : (a += line) asm volatile ("dc civac, %[a]"
        :
        : [a] "r" (a),
        : .{ .memory = true });
    asm volatile ("dsb sy" ::: .{ .memory = true });
}

/// The buffer that the firmware reads and writes. It has its cache lines
/// for itself. A buffer on the stack shares its lines with other
/// variables: a write to one of them during the wait made the line dirty,
/// and the clean after the wait then wrote the old line over the answer.
var shared: [64]u32 align(line) = @splat(0);
const limit_us = 2_000_000;
/// Core 0 and the core of the Wi-Fi use the mailbox.
var busy = std.atomic.Value(bool).init(false);

/// Sends a property buffer and waits for the answer. Gives false when
/// the firmware gives no success code or no answer in `limit_us`, or when
/// the buffer is too long.
pub fn call(buf: []align(16) u32) bool {
    if (buf.len > shared.len) return false;
    while (busy.swap(true, .acquire)) std.atomic.spinLoopHint();
    defer busy.store(false, .release);
    @memcpy(shared[0..buf.len], buf);
    clean(&shared);
    const addr: u32 = @intCast(@intFromPtr(&shared) | 0xC000_0000);
    const t0 = timer.monoNow(null);
    while (reg(STATUS1).* & full != 0) if (timer.monoNow(null) - t0 > limit_us) return false;
    reg(WRITE1).* = addr | channel_props;
    while (true) {
        while (reg(STATUS0).* & empty != 0) if (timer.monoNow(null) - t0 > limit_us) return false;
        if (reg(READ).* == addr | channel_props) break;
    }
    clean(&shared);
    @memcpy(buf, shared[0..buf.len]);
    return buf[1] == 0x8000_0000;
}

/// The base and the size of the RAM of the ARM.
pub fn armMemory() ?struct { base: usize, size: usize } {
    var buf: [8]u32 align(16) = .{ 8 * 4, 0, tag_arm_memory, 8, 0, 0, 0, 0 };
    if (!call(&buf)) return null;
    if (buf[4] & 0x8000_0000 == 0) return null;
    return .{ .base = buf[5], .size = buf[6] };
}

/// Sets the ARM to the highest clock that the firmware allows, and gives
/// the clock in Hz, or 0. With no OS, nothing else asks for more than the
/// clock of the boot (tags 0x00030004 and 0x00038002, clock id 3).
pub fn armClockMax() u32 {
    var g: [8]u32 align(16) = .{ 8 * 4, 0, 0x0003_0004, 8, 0, 3, 0, 0 };
    if (!call(&g) or g[6] == 0) return 0;
    var s: [9]u32 align(16) = .{ 9 * 4, 0, 0x0003_8002, 12, 0, 3, g[6], 0, 0 };
    if (!call(&s)) return 0;
    return s[6];
}

/// The rate of a clock of the firmware in Hz (tag 0x00030002), or 0.
/// Clock id 1 is the EMMC host.
pub fn clockRate(id: u32) u32 {
    var g: [8]u32 align(16) = .{ 8 * 4, 0, 0x0003_0002, 8, 0, id, 0, 0 };
    if (!call(&g)) return 0;
    return g[6];
}

/// Turns a clock of the firmware on (tag 0x00038001). Clock id 1 is the
/// EMMC host. Gives false when the firmware did not answer.
pub fn clockOn(id: u32) bool {
    var g: [8]u32 align(16) = .{ 8 * 4, 0, 0x0003_8001, 8, 0, id, 1, 0 };
    return call(&g);
}
