//! The virtio input device (device ID 18), from section 5.8 of the
//! virtio 1.2 specification of OASIS, for the `vm` target of a boot
//! image (docs/dev/boot-images.md, section 9): the keys and the pointer
//! of the window of `ztk run --vm` go to the evdev of the guest.
//!
//! A device is a keyboard (the codes 1 to 255 of EV_KEY) or a tablet:
//! an absolute pointer with ABS_X and ABS_Y from 0 to 32,767 and the
//! three buttons of a mouse, so the host gives a position in the window
//! with no grab of the pointer. The configuration space has the name,
//! the serial, the IDs, the event bits, and the ranges of the axes, at
//! the `select` and `subsel` that the driver writes.
//!
//! The host puts events in a ring with `push`, `key`, `move`, and
//! `button`, each group with SYN_REPORT at its end, and `deliver` writes
//! them to the buffers of the event queue (0), 8 bytes each. A full ring
//! drops the new event and counts it. The status queue (1) has the LEDs
//! of the driver, which the device consumes with no action.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const queue = @import("queue.zig");
const Mem = queue.Mem;
const Queue = queue.Queue;
const Chain = queue.Chain;

pub const id = 18;

/// The types and codes of evdev that the devices use.
pub const ev_syn = 0;
pub const ev_key = 1;
pub const ev_abs = 3;
pub const syn_report = 0;
pub const abs_x = 0;
pub const abs_y = 1;
pub const btn_left = 0x110;
pub const btn_right = 0x111;
pub const btn_middle = 0x112;
/// The largest position of an axis of the tablet.
pub const abs_max = 32767;

pub const cfg = struct {
    pub const unset: u8 = 0;
    pub const id_name: u8 = 1;
    pub const id_serial: u8 = 2;
    pub const id_devids: u8 = 3;
    pub const prop_bits: u8 = 0x10;
    pub const ev_bits: u8 = 0x11;
    pub const abs_info: u8 = 0x12;
};

pub const Kind = enum { keyboard, tablet };

pub const Event = struct { type: u16, code: u16, value: u32 };

const ring_len = 256;

pub const Input = struct {
    kind: Kind,
    select: u8 = 0,
    subsel: u8 = 0,
    ring: [ring_len]Event = undefined,
    head: usize = 0,
    len: usize = 0,
    /// The events that a full ring dropped.
    dropped: u64 = 0,

    /// The byte at `offset` of the configuration space: select, subsel,
    /// size, 5 reserved bytes, then 128 bytes of the answer to select and
    /// subsel.
    pub fn config(in: *const Input, offset: u64) u8 {
        var data: [128]u8 = @splat(0);
        const size = in.answer(&data);
        return switch (offset) {
            0 => in.select,
            1 => in.subsel,
            2 => size,
            3...7 => 0,
            8...135 => data[@intCast(offset - 8)],
            else => 0,
        };
    }

    /// A write of the driver to the configuration space: select or
    /// subsel. Each other byte is read-only.
    pub fn setConfig(in: *Input, offset: u64, value: u8) void {
        switch (offset) {
            0 => in.select = value,
            1 => in.subsel = value,
            else => {},
        }
    }

    /// The answer to `select` and `subsel` in `data`, and its size.
    fn answer(in: *const Input, data: *[128]u8) u8 {
        switch (in.select) {
            cfg.id_name => return copy(data, switch (in.kind) {
                .keyboard => "ztcl virtio keyboard",
                .tablet => "ztcl virtio tablet",
            }),
            cfg.id_serial => return copy(data, "0"),
            cfg.id_devids => {
                // BUS_VIRTUAL, the vendor and product of no vendor, and
                // version 1.
                std.mem.writeInt(u16, data[0..2], 0x06, .little);
                std.mem.writeInt(u16, data[2..4], 0, .little);
                std.mem.writeInt(u16, data[4..6], @as(u16, @backingInt(in.kind)) + 1, .little);
                std.mem.writeInt(u16, data[6..8], 1, .little);
                return 8;
            },
            cfg.prop_bits => return 0,
            cfg.ev_bits => switch (in.kind) {
                .keyboard => if (in.subsel == ev_key) {
                    // Each key from KEY_ESC (1) to 255.
                    var c: usize = 1;
                    while (c < 256) : (c += 1) setBit(data, c);
                    return 32;
                },
                .tablet => if (in.subsel == ev_key) {
                    setBit(data, btn_left);
                    setBit(data, btn_right);
                    setBit(data, btn_middle);
                    return @intCast(btn_middle / 8 + 1);
                } else if (in.subsel == ev_abs) {
                    setBit(data, abs_x);
                    setBit(data, abs_y);
                    return 1;
                },
            },
            cfg.abs_info => if (in.kind == .tablet and (in.subsel == abs_x or in.subsel == abs_y)) {
                // min, max, fuzz, flat, and res.
                std.mem.writeInt(u32, data[0..4], 0, .little);
                std.mem.writeInt(u32, data[4..8], abs_max, .little);
                return 20;
            },
            else => {},
        }
        return 0;
    }

    /// Puts an event in the ring.
    pub fn push(in: *Input, e: Event) void {
        if (in.len == ring_len) {
            in.dropped += 1;
            return;
        }
        in.ring[(in.head + in.len) % ring_len] = e;
        in.len += 1;
    }

    fn syn(in: *Input) void {
        in.push(.{ .type = ev_syn, .code = syn_report, .value = 0 });
    }

    /// A key of evdev down or up.
    pub fn key(in: *Input, code: u16, down: bool) void {
        in.push(.{ .type = ev_key, .code = code, .value = @intFromBool(down) });
        in.syn();
    }

    /// The pointer of the tablet at `x` by `y` in a window of `w` by `h`.
    pub fn move(in: *Input, x: u32, y: u32, w: u32, h: u32) void {
        in.push(.{ .type = ev_abs, .code = abs_x, .value = scale(x, w) });
        in.push(.{ .type = ev_abs, .code = abs_y, .value = scale(y, h) });
        in.syn();
    }

    /// A button of the tablet down or up.
    pub fn button(in: *Input, code: u16, down: bool) void {
        in.key(code, down);
    }

    /// Writes the events of the ring to the buffers of the event queue.
    /// Gives true when a buffer went to the used ring.
    pub fn deliver(in: *Input, q: *Queue, mem: Mem) bool {
        var any = false;
        while (in.len > 0) {
            const head = q.next(mem) orelse break;
            const c = Chain.read(q, mem, head);
            var n: u32 = 0;
            if (c) |chain| if (chain.n > 0 and chain.writable[0] and chain.bufs[0].len >= 8) {
                const e = in.ring[in.head];
                const b = chain.bufs[0];
                std.mem.writeInt(u16, b[0..2], e.type, .little);
                std.mem.writeInt(u16, b[2..4], e.code, .little);
                std.mem.writeInt(u32, b[4..8], e.value, .little);
                in.head = (in.head + 1) % ring_len;
                in.len -= 1;
                n = 8;
            };
            q.putUsed(mem, head, n);
            any = true;
        }
        return any;
    }

    /// Consumes the buffers of the status queue with no action.
    pub fn status(in: *Input, q: *Queue, mem: Mem) bool {
        _ = in;
        var any = false;
        while (q.next(mem)) |head| {
            q.putUsed(mem, head, 0);
            any = true;
        }
        return any;
    }
};

fn scale(v: u32, size: u32) u32 {
    if (size <= 1) return 0;
    return @intCast(@min(@as(u64, v) * abs_max / (size - 1), abs_max));
}

fn copy(data: *[128]u8, s: []const u8) u8 {
    @memcpy(data[0..s.len], s);
    return @intCast(s.len);
}

fn setBit(data: *[128]u8, bit: usize) void {
    data[bit / 8] |= @as(u8, 1) << @intCast(bit % 8);
}

test "input: the configuration of a keyboard and of a tablet" {
    var k: Input = .{ .kind = .keyboard };
    k.setConfig(0, cfg.id_name);
    try std.testing.expectEqual(@as(u8, 20), k.config(2));
    try std.testing.expectEqual(@as(u8, 'z'), k.config(8));
    k.setConfig(0, cfg.ev_bits);
    k.setConfig(1, ev_key);
    try std.testing.expectEqual(@as(u8, 32), k.config(2));
    // KEY_ESC (1) and KEY_A (30) are bits of the map, 0 is not.
    try std.testing.expectEqual(@as(u8, 0xfe), k.config(8));
    try std.testing.expect(k.config(8 + 30 / 8) & (1 << (30 % 8)) != 0);
    k.setConfig(1, ev_abs);
    try std.testing.expectEqual(@as(u8, 0), k.config(2));
    // The driver cannot write the size or the answer.
    k.setConfig(2, 99);
    k.setConfig(8, 99);
    try std.testing.expectEqual(@as(u8, 0), k.config(2));

    var t: Input = .{ .kind = .tablet };
    t.setConfig(0, cfg.abs_info);
    t.setConfig(1, abs_y);
    try std.testing.expectEqual(@as(u8, 20), t.config(2));
    try std.testing.expectEqual(@as(u8, abs_max & 0xff), t.config(12));
    try std.testing.expectEqual(@as(u8, abs_max >> 8), t.config(13));
    t.setConfig(0, cfg.ev_bits);
    t.setConfig(1, ev_key);
    try std.testing.expect(t.config(8 + btn_left / 8) & (1 << (btn_left % 8)) != 0);
    t.setConfig(0, cfg.id_devids);
    try std.testing.expectEqual(@as(u8, 8), t.config(2));
    try std.testing.expectEqual(@as(u8, 6), t.config(8));
    t.setConfig(0, cfg.unset);
    try std.testing.expectEqual(@as(u8, 0), t.config(2));
}

test "input: the events go to the buffers of the event queue in order" {
    var buf: [1 << 16]u8 align(4096) = @splat(0);
    const mem: Mem = .{ .base = &buf, .size = buf.len };
    var q: Queue = .{ .num = 8, .ready = true, .desc = 0x100, .avail = 0x200, .used = 0x300 };
    // Four buffers of 8 bytes, as the driver of Linux gives them.
    for (0..4) |i| {
        const at = 0x100 + 16 * i;
        mem.put(u64, at, 0x1000 + 8 * i);
        mem.put(u32, at + 8, 8);
        mem.put(u16, at + 12, queue.desc_f_write);
        mem.put(u16, 0x204 + 2 * i, @intCast(i));
    }
    mem.put(u16, 0x202, 4);
    var t: Input = .{ .kind = .tablet };
    try std.testing.expect(!t.deliver(&q, mem));
    // The middle of a window of 801 by 601, then the left button: 6
    // events, and 4 buffers.
    t.move(400, 300, 801, 601);
    t.button(btn_left, true);
    try std.testing.expect(t.deliver(&q, mem));
    try std.testing.expectEqual(@as(u16, 4), mem.ptr(u16, 0x302).?.*);
    try std.testing.expectEqual(@as(u16, ev_abs), mem.ptr(u16, 0x1000).?.*);
    try std.testing.expectEqual(@as(u32, 16383), mem.ptr(u32, 0x1004).?.*);
    try std.testing.expectEqual(@as(u16, abs_y), mem.ptr(u16, 0x1008 + 2).?.*);
    try std.testing.expectEqual(@as(u32, 16383), mem.ptr(u32, 0x1008 + 4).?.*);
    try std.testing.expectEqual(@as(u16, ev_syn), mem.ptr(u16, 0x1010).?.*);
    try std.testing.expectEqual(@as(u16, btn_left), mem.ptr(u16, 0x1018 + 2).?.*);
    // The SYN_REPORT of the button waits for the next buffer.
    try std.testing.expectEqual(@as(usize, 1), t.len);
    try std.testing.expectEqual(@as(u32, 1), mem.ptr(u32, 0x1018 + 4).?.*);
}

test "input: a full ring drops the new events, and the corners of the tablet" {
    var k: Input = .{ .kind = .keyboard };
    for (0..200) |_| k.key(30, true);
    try std.testing.expectEqual(@as(usize, ring_len), k.len);
    try std.testing.expectEqual(@as(u64, 400 - ring_len), k.dropped);
    try std.testing.expectEqual(@as(u32, 0), scale(0, 800));
    try std.testing.expectEqual(@as(u32, abs_max), scale(799, 800));
    try std.testing.expectEqual(@as(u32, abs_max), scale(5000, 800));
    try std.testing.expectEqual(@as(u32, 0), scale(3, 1));
}
