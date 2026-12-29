//! The network plug of the Raspberry Pi 5: the Ethernet controller (GEM of
//! Cadence) in the RP1 chip, and the Broadcom chip that drives the cable, by
//! polling. `usb.zig` opens the way to the RP1.
//!
//! `start` returns at once. The cable needs 2 to 4 s to agree on a speed, and
//! `poll` starts the frames after that. It gives each frame to `take`, and `send`
//! puts one into the queue. The firmware leaves the clocks on, and the cable chip
//! in reset.
//!
//! The registers of the controller are as in the FreeBSD driver if_cgem.c
//! (two-clause BSD). Pin 32 for the reset, the value at 0x54 for the bursts, and
//! the two delays of the cable chip are facts from the Linux drivers.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const board = @import("board.zig");

const rp1 = 0x1c_0000_0000;
const gem = rp1 + 0x10_0000;
/// Not cached by the ARM. The chip uses the same addresses.
const memory = board.shared + 0x700_0000;
const rx_count = 256;
const tx_count = 64;
const size = 1536;
const rx_ring = memory;
const tx_ring = memory + 0x1000;
const rx_data = memory + 0x1_0000;
const tx_data = rx_data + rx_count * size;

const used: u32 = 1 << 31;
const wrap: u32 = 1 << 30;

fn at(a: usize) *volatile u32 {
    return @ptrFromInt(a);
}

pub const State = enum { off, waits, up };
pub var state: State = .off;
/// 10, 100, or 1000 Mbit/s when `state` is `up`.
pub var speed: u32 = 0;
pub var mac: [6]u8 = @splat(0);
pub var got: u32 = 0;
/// Frames that the chip threw away because the ring was full, or that were too
/// large for a place.
pub var lost: u32 = 0;
var rx_next: u32 = 0;
var tx_next: u32 = 0;
var look_at: u64 = 0;

pub const Error = error{ NoChip, NoAddress, NoCableChip };

/// Reads (WRITE null) or writes a register of the cable chip.
fn phy(reg: u32, value: ?u16) ?u16 {
    const op: u32 = if (value == null) 2 << 28 else 1 << 28;
    at(gem + 0x34).* = 1 << 30 | op | 1 << 23 | reg << 18 | 2 << 16 | @as(u32, value orelse 0);
    board.barrier();
    const t0 = board.nowUs();
    while (at(gem + 0x08).* & 4 == 0) if (board.nowUs() - t0 > 5_000) return null;
    return @truncate(at(gem + 0x34).*);
}

/// Starts the controller and the cable chip. After `usb.init`, which opens the
/// way to the RP1, also when it finds no USB device.
pub fn start() Error!void {
    state = .off;
    if (at(rp1).* & 0xffff != 0x1927) return error.NoChip;
    var b = [_]u32{ 32, 0, 0x0001_0003, 8, 0, 0, 0, 0 };
    if (!board.property(&b)) return error.NoAddress;
    std.mem.writeInt(u32, mac[0..4], b[5], .little);
    std.mem.writeInt(u16, mac[4..6], @truncate(b[6]), .little);
    if (std.mem.allEqual(u8, &mac, 0) or mac[0] & 1 != 0) return error.NoAddress;
    // Pin 32 of the RP1 is the reset of the cable chip: low for 10 ms.
    const pins = rp1 + 0xe_4000;
    at(pins + 0x3000).* = 1 << 4;
    at(pins + 0x2004).* = 1 << 4;
    at(rp1 + 0xf_4014).* = 0x56;
    at(rp1 + 0xd_4024).* = 0x85;
    pause(10_000);
    at(pins + 0x2000).* = 1 << 4;
    pause(20_000);
    // All off, then only the way to the cable chip.
    at(gem).* = 1 << 5;
    at(gem + 0x2c).* = 0x7ff_ffff;
    at(gem + 0x14).* = 0x1ff;
    at(gem + 0x20).* = 0xf;
    at(gem + 0x04).* = 2 << 21 | 5 << 18;
    at(gem).* = 1 << 4;
    board.barrier();
    if ((phy(2, null) orelse 0xffff) != 0x600d) return error.NoCableChip;
    // The clock of both ways comes 2 ns later than the data. The first write
    // names the register behind number 0x18 that the read gives.
    _ = phy(0x18, 7 << 12 | 7);
    const misc = phy(0x18, null) orelse return error.NoCableChip;
    _ = phy(0x18, misc & 0x0ff8 | 1 << 15 | 1 << 8 | 7);
    _ = phy(0x1c, 3 << 10);
    const clock = phy(0x1c, null) orelse return error.NoCableChip;
    _ = phy(0x1c, clock & 0x03ff | 1 << 15 | 3 << 10 | 1 << 9);
    // Agree on the speed again.
    _ = phy(0, 0x1340);
    look_at = board.nowUs() + 200_000;
    state = .waits;
}

fn pause(us: u64) void {
    const t0 = board.nowUs();
    while (board.nowUs() - t0 < us) {}
}

/// The speed that both ends of the cable have, from the registers 5, 9, and 10
/// of the cable chip, and if both send at the same time.
pub fn agreed(theirs: u16, ours_fast: u16, theirs_fast: u16) struct { speed: u32, both: bool } {
    if (ours_fast & 1 << 9 != 0 and theirs_fast & 1 << 11 != 0) return .{ .speed = 1000, .both = true };
    if (theirs & 1 << 8 != 0) return .{ .speed = 100, .both = true };
    if (theirs & 1 << 7 != 0) return .{ .speed = 100, .both = false };
    return .{ .speed = 10, .both = theirs & 1 << 6 != 0 };
}

fn look() void {
    // The first read gives a loss of the link since the last one.
    _ = phy(1, null);
    const s = phy(1, null) orelse return;
    const on = s & 0x24 == 0x24;
    if (on == (state == .up)) return;
    if (!on) {
        state = .waits;
        at(gem).* = 1 << 4;
        return;
    }
    const a = agreed(phy(5, null) orelse 0, phy(9, null) orelse 0, phy(10, null) orelse 0);
    speed = a.speed;
    begin(a.both);
    state = .up;
}

/// Makes both rings empty and turns the frames on.
fn begin(both: bool) void {
    at(gem).* = 1 << 4;
    for (0..rx_count) |i| {
        at(rx_ring + i * 8 + 4).* = 0;
        at(rx_ring + i * 8).* = @as(u32, @intCast(rx_data + i * size)) | (if (i == rx_count - 1) @as(u32, 2) else 0);
    }
    for (0..tx_count) |i| {
        at(tx_ring + i * 8).* = @intCast(tx_data + i * size);
        at(tx_ring + i * 8 + 4).* = used | (if (i == tx_count - 1) wrap else 0);
    }
    rx_next = 0;
    tx_next = 0;
    board.barrier();
    at(gem + 0x18).* = rx_ring;
    at(gem + 0x1c).* = tx_ring;
    // Places of 1536 bytes, all of the buffer in the chip, bursts of 16.
    at(gem + 0x10).* = size / 64 << 16 | 1 << 10 | 3 << 8 | 16;
    at(gem + 0x54).* = 1 << 16 | 8 << 8 | 8;
    at(gem + 0x88).* = std.mem.readInt(u32, mac[0..4], .little);
    at(gem + 0x8c).* = std.mem.readInt(u16, mac[4..6], .little);
    // The chip takes the check sum off, and throws away frames with a wrong one.
    var cfg: u32 = 1 << 24 | 2 << 21 | 5 << 18 | 1 << 17 | 1 << 8;
    if (both) cfg |= 1 << 1;
    if (speed == 1000) cfg |= 1 << 10;
    if (speed == 100) cfg |= 1;
    at(gem + 0x04).* = cfg;
    at(gem + 0x14).* = 0x1ff;
    at(gem + 0x20).* = 0xf;
    board.barrier();
    at(gem).* = 1 << 4 | 1 << 3 | 1 << 2;
}

/// Looks at the cable two times in a second, and gives up to MOST frames to TAKE.
/// Gives the count.
pub fn poll(take: *const fn (frame: []const u8) void, most: u32) u32 {
    if (state == .off) return 0;
    const t = board.nowUs();
    if (t >= look_at) {
        look_at = t + 500_000;
        look();
    }
    if (state != .up) return 0;
    var n: u32 = 0;
    while (n < most) : (n += 1) {
        const d = rx_ring + rx_next * 8;
        const word = at(d).*;
        if (word & 1 == 0) break;
        board.barrier();
        const s = at(d + 4).*;
        const len = s & 0x1fff;
        // The first and the last part of a frame, so all of it.
        if (s >> 14 & 3 == 3 and len >= 14 and len <= size) {
            var copy: [size]u8 = undefined;
            const from: [*]const volatile u32 = @ptrFromInt(rx_data + rx_next * size);
            const words: *[size / 4]u32 = @ptrCast(@alignCast(&aligned));
            for (0..(len + 3) / 4) |i| words[i] = from[i];
            @memcpy(copy[0..len], aligned[0..len]);
            give(d, word);
            got +%= 1;
            take(copy[0..len]);
        } else {
            lost +%= 1;
            give(d, word);
        }
    }
    const status = at(gem + 0x20).*;
    if (status & 1 != 0) {
        lost +%= 1;
        at(gem + 0x20).* = 1;
    }
    return n;
}
var aligned: [size]u8 align(8) = undefined;

/// Gives a place back to the chip.
fn give(d: usize, word: u32) void {
    at(d + 4).* = 0;
    board.barrier();
    at(d).* = word & ~@as(u32, 1);
    rx_next = (rx_next + 1) % rx_count;
}

/// Puts a frame into the queue. False when the cable is not up or the queue is
/// full: the sender then tries again.
pub fn send(frame: []const u8) bool {
    if (state != .up or frame.len > size or frame.len < 14) return false;
    const d = tx_ring + tx_next * 8;
    if (at(d + 4).* & used == 0) return false;
    const to = tx_data + tx_next * size;
    @memcpy(aligned[0..frame.len], frame);
    // A frame has 60 bytes at least, and the chip adds the check sum.
    const len = @max(frame.len, 60);
    if (frame.len < 60) @memset(aligned[frame.len..60], 0);
    const words: *const [size / 4]u32 = @ptrCast(@alignCast(&aligned));
    for (0..(len + 3) / 4) |i| at(to + i * 4).* = words[i];
    board.barrier();
    at(d + 4).* = @as(u32, @intCast(len)) | 1 << 15 | (if (tx_next == tx_count - 1) wrap else 0);
    board.barrier();
    at(gem).* = 1 << 9 | 1 << 4 | 1 << 3 | 1 << 2;
    tx_next = (tx_next + 1) % tx_count;
    return true;
}

test "eth: the speed is the best that both ends have" {
    try std.testing.expectEqual(@as(u32, 1000), agreed(0xcde1, 0x0200, 0x7800).speed);
    // The other end has no 1000.
    const a = agreed(0x41e1, 0x0200, 0);
    try std.testing.expect(a.speed == 100 and a.both);
    const b = agreed(0x40a1, 0x0200, 0);
    try std.testing.expect(b.speed == 100 and !b.both);
    try std.testing.expectEqual(@as(u32, 10), agreed(0x4061, 0x0200, 0).speed);
}
