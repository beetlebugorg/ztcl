//! The own size of the screen on an HDMI plug of the Raspberry Pi 5. The
//! firmware starts the plug, but only with a size that it knows, such as 640 by
//! 480. This takes the first timing of the screen's own data (EDID), sets the
//! clock and the times for it, and gives two pictures to the display chip, so
//! that a new one appears between two frames.
//!
//! The places of the registers and the order of the steps are facts from the
//! Linux driver for these blocks; Broadcom has no public manual. The other
//! values stay as the firmware sets them.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const board = @import("board.zig");

/// The parts of one plug.
const Plug = struct { core: usize, phy: usize, rate: usize, valve: usize, ddc: usize };
const plugs = [2]Plug{
    .{ .core = 0x10_7c70_1400, .phy = 0x10_7c70_1d00, .rate = 0x10_7c70_2000, .valve = 0x10_7c41_0000, .ddc = 0x10_7d50_8200 },
    .{ .core = 0x10_7c70_6400, .phy = 0x10_7c70_6d00, .rate = 0x10_7c70_7000, .valve = 0x10_7c41_1000, .ddc = 0x10_7d50_8280 },
};
const hvs = 0x10_7c58_0000;
const lists = hvs + 0x4000;
/// The places of my two lists, in words.
const my_list = [2]u32{ 0x200, 0x240 };

fn at(a: usize) *volatile u32 {
    return @ptrFromInt(a);
}

pub const Timing = struct {
    khz: u32,
    width: u32,
    h_front: u32,
    h_sync: u32,
    h_back: u32,
    height: u32,
    v_front: u32,
    v_sync: u32,
    v_back: u32,

    /// Reads the first detailed timing of a block of EDID.
    pub fn of(e: *const [128]u8) ?Timing {
        if (!std.mem.eql(u8, e[0..8], "\x00\xff\xff\xff\xff\xff\xff\x00")) return null;
        var sum: u8 = 0;
        for (e) |x| sum +%= x;
        const d = e[54..72];
        const khz = (@as(u32, d[1]) << 8 | d[0]) * 10;
        // A timing with two half pictures is not for this driver.
        if (sum != 0 or khz == 0 or d[17] & 0x80 != 0) return null;
        const w = @as(u32, d[4] >> 4) << 8 | d[2];
        const hb = @as(u32, d[4] & 15) << 8 | d[3];
        const h = @as(u32, d[7] >> 4) << 8 | d[5];
        const vb = @as(u32, d[7] & 15) << 8 | d[6];
        const hf = @as(u32, d[11] >> 6) << 8 | d[8];
        const hs = @as(u32, d[11] >> 4 & 3) << 8 | d[9];
        const vf = @as(u32, d[11] >> 2 & 3) << 4 | d[10] >> 4;
        const vs = @as(u32, d[11] & 3) << 4 | d[10] & 15;
        if (w == 0 or h == 0 or hf + hs >= hb or vf + vs >= vb) return null;
        return .{ .khz = khz, .width = w, .h_front = hf, .h_sync = hs, .h_back = hb - hf - hs, .height = h, .v_front = vf, .v_sync = vs, .v_back = vb - vf - vs };
    }
    /// The chip sends two pixels at a time, and this plug has a clock for
    /// screens up to 1920 by 1200.
    fn fits(t: Timing) bool {
        return (t.width | t.h_front | t.h_sync | t.h_back) % 2 == 0 and t.width <= 1920 and t.height <= 1200 and t.khz >= 25_000 and t.khz <= 165_000;
    }
    /// The divider of the main clock of the plug (8 to 12 GHz), in the middle of
    /// those that fit, and its rate against 54 MHz with 21 bits of fraction.
    pub fn divider(t: Timing) struct { div: u32, rate: u32 } {
        const bits = @as(u64, t.khz) * 10_000;
        const low = (8_000_000_000 + bits - 1) / bits;
        const high = (12_000_000_000 - 1) / bits;
        const div = (low + high) / 2;
        return .{ .div = @intCast(div), .rate = @intCast((bits * div << 21) / 54_000_000) };
    }
};

pub const Error = error{ NoPlug, NoList, Size, NotStopped, NoLock };
pub const Picture = struct {
    width: u32,
    height: u32,
    /// Two pictures with 32 bits a pixel, blue in the low bits, and no gap
    /// between the rows.
    base: [2]usize,
    channel: usize,

    /// Shows the picture I from the next frame on.
    pub fn show(p: Picture, i: u1) void {
        board.barrier();
        at(p.channel + 0x10).* = my_list[i];
    }
    /// True when the screen shows the picture I, and not the other one.
    pub fn shows(p: Picture, i: u1) bool {
        return at(p.channel + 0x1c).* & 0xfff == my_list[i];
    }
    /// The count of frames, from 0 to 63.
    pub fn frame(p: Picture) u6 {
        return @truncate(at(p.channel + 0x18).* >> 16);
    }
};

/// The first 128 bytes of the screen's own data, over the I2C lines of the plug
/// that runs. Null with no answer.
pub fn edid() ?[128]u8 {
    const n = running() orelse return null;
    const b = plugs[n].ddc;
    // 97.5 kHz, and four bytes in each data register.
    at(b + 0x28).* = 0x80 | 1 << 4;
    at(b + 0x50).* = 0x40;
    var out: [128]u8 = undefined;
    for (0..4) |i| {
        at(b).* = 0xa0;
        at(b + 0x04).* = @intCast(i * 32);
        if (!transfer(b, 1, 0)) return null;
        at(b).* = 0xa1;
        if (!transfer(b, 32, 1)) return null;
        for (0..8) |k| std.mem.writeInt(u32, out[i * 32 + k * 4 ..][0..4], at(b + 0x30 + k * 4).*, .little);
        at(b + 0x24).* = 0;
        at(b + 0x2c).* = 0;
    }
    return out;
}
/// The state of the last transfer, and its time in us from bit 8 on.
pub var ddc_state: u32 = 0;
/// One transfer of N bytes with a start and a stop: a write (0) or a read (1).
fn transfer(b: usize, n: u32, way: u32) bool {
    at(b + 0x24).* = 0;
    at(b + 0x2c).* = 0;
    at(b + 0x28).* = at(b + 0x28).* & ~@as(u32, 3) | 0x40 | way;
    at(b + 0x24).* = n;
    at(b + 0x2c).* = 1;
    const t0 = board.nowUs();
    var s: u32 = 0;
    while (s & 2 == 0 and board.nowUs() - t0 < 50_000) s = at(b + 0x2c).*;
    ddc_state = s | @as(u32, @intCast(board.nowUs() - t0)) << 8;
    return s & 6 == 2;
}
/// The plug with a screen on it, which the firmware started. It also starts
/// the other one.
fn running() ?usize {
    return for (plugs, 0..) |p, i| {
        if (at(p.core + 0x1c8).* & 1 != 0 and at(p.valve).* & 1 != 0 and at(p.valve + 4).* & 1 != 0) break i;
    } else null;
}

fn sleep(us: u64) void {
    const t0 = board.nowUs();
    while (board.nowUs() - t0 < us) {}
}

/// Gives the screen the timing T. OLD is the picture of the firmware, and
/// ROOM the memory for the two new ones, which the ARM does not cache.
pub fn start(t: Timing, old: board.Screen, room: [2]usize) Error!Picture {
    if (!t.fits()) return error.Size;
    const n = running() orelse return error.NoPlug;
    const p = plugs[n];
    const channel = hvs + 0x100 + n * 0x40;
    if (at(channel).* >> 31 == 0) return error.NoPlug;
    // The list of the firmware for its picture is the pattern for mine.
    const from = lists + @as(usize, at(channel + 0x10).* & 0xfff) * 4;
    // Eight words: the format, the place, the alpha, the size, one for the chip
    // itself, its line memory, the address, and the bytes of a row.
    var list: [9]u32 = undefined;
    for (list[0..8], 0..) |*w, i| w.* = at(from + i * 4).*;
    if (list[0] >> 30 != 1 or list[3] != (old.height - 1) << 16 | (old.width - 1)) return error.NoList;
    if (list[6] & 0x3fff_ffff != old.base or list[7] & 0x1_ffff != old.pitch) return error.NoList;
    list[0] = list[0] & ~@as(u32, 0x3f << 24) | 8 << 24;
    list[3] = (t.height - 1) << 16 | (t.width - 1);
    list[4] = 0xc0c0_c0c0;
    list[7] = t.width * 4;
    list[8] = 1 << 31;
    const high = list[6] & 0xc000_0000;
    for (my_list, room) |to, base| {
        list[6] = high | @as(u32, @intCast(base));
        for (list, 0..) |w, i| at(lists + (@as(usize, to) + i) * 4).* = w;
    }

    // Stop: the picture lines, then the plug, then the channel.
    at(p.valve + 4).* &= ~@as(u32, 1);
    const t0 = board.nowUs();
    while (at(p.valve + 4).* & 1 != 0) if (board.nowUs() - t0 > 50_000) return error.NotStopped;
    sleep(20_000);
    at(p.valve).* &= ~@as(u32, 1);
    at(p.valve).* |= 2;
    at(channel).* |= 1 << 30;
    at(channel).* &= ~@as(u32, 1 << 31);

    // The clock.
    const d = t.divider();
    at(p.phy).* = 0;
    at(p.phy + 0x04).* = 0;
    at(p.phy + 0x28).* = 1 << 4;
    at(p.phy).* = 0x7f;
    at(p.rate + 0x18).* = 1 << 31 | d.rate;
    at(p.phy + 0x2c).* = 1 << 10 | d.div;
    at(p.phy + 0x28).* = 2 << 2 | 1;
    at(p.phy + 0x04).* = 0x1cf;
    at(p.phy + 0x194).* = 1;
    at(p.phy + 0x190).* &= ~@as(u32, 1);
    at(p.phy + 0x190).* |= 1;
    sleep(2000);

    // The times of the lines and rows.
    at(p.core + 0xec).* = t.h_front << 16 | t.width;
    at(p.core + 0xf0).* = t.h_back << 16 | t.h_sync;
    for ([_]usize{ 0xf4, 0x100 }) |o| at(p.core + o).* = t.v_sync << 24 | t.v_front << 16 | t.height;
    for ([_]usize{ 0xf8, 0x104 }) |o| at(p.core + o).* = t.v_back;
    at(p.valve + 0x0c).* = t.h_back / 2 << 16 | t.h_sync / 2;
    at(p.valve + 0x10).* = t.h_front / 2 << 16 | t.width / 2;
    at(p.valve + 0x14).* = t.v_back << 16 | t.v_sync;
    at(p.valve + 0x18).* = t.v_front << 16 | t.height;

    // Start: the channel, the plug, and then the picture lines.
    at(channel + 0x10).* = my_list[0];
    at(channel).* = 1 << 30;
    at(channel).* = 1 << 31 | (t.width - 1) << 16 | (t.height - 1);
    at(p.valve).* |= 2;
    at(p.valve).* |= 1;
    at(p.valve + 4).* |= 1;
    // The queue between the two clocks goes to its middle.
    const fifo = at(p.core + 0x7c).* & 0xefff & ~@as(u32, 1 << 14);
    for (0..2) |_| {
        at(p.core + 0x7c).* = fifo & ~@as(u32, 1 << 6);
        at(p.core + 0x7c).* = fifo | 1 << 6;
        sleep(1000);
    }
    const pic: Picture = .{ .width = t.width, .height = t.height, .base = room, .channel = channel };
    const f0 = pic.frame();
    const t1 = board.nowUs();
    while (pic.frame() == f0) if (board.nowUs() - t1 > 200_000) return error.NoLock;
    return pic;
}

test "the timing and the clock of a screen with 800 by 480 points" {
    var e: [128]u8 = @splat(0);
    e[0..8].* = "\x00\xff\xff\xff\xff\xff\xff\x00".*;
    e[54..72].* = .{ 0x80, 0x0c, 0x20, 0x80, 0x30, 0xe0, 0x2d, 0x10, 0x28, 0x30, 0xd3, 0x00, 0x6c, 0x44, 0, 0, 0, 0x18 };
    var sum: u8 = 0;
    for (e) |x| sum +%= x;
    e[127] = 0 -% sum;
    const t = Timing.of(&e).?;
    try std.testing.expectEqual(Timing{ .khz = 32000, .width = 800, .h_front = 40, .h_sync = 48, .h_back = 40, .height = 480, .v_front = 13, .v_sync = 3, .v_back = 29 }, t);
    try std.testing.expectEqual(@as(u32, 31), t.divider().div);
    try std.testing.expectEqual(@as(u32, 0x16f684bd), t.divider().rate);
    e[127] +%= 1;
    try std.testing.expectEqual(@as(?Timing, null), Timing.of(&e));
}
