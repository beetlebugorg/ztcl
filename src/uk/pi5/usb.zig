//! The USB plugs of the Raspberry Pi 5, for one HID device such as a touch
//! panel, by polling and with no hub. The plugs are on the RP1 chip behind
//! PCIe, with two controllers after the xHCI standard. The firmware starts the
//! PCIe link; with `pciex4_reset=0` in its settings it does not stop it again.
//!
//! `start` finds the device and reads its descriptors. The controller then
//! writes each report into memory by itself, up to 32 of them, so that a slow
//! picture loses none. `take` gives them out in their order. After a pulled
//! plug, `poll` finds the device again.
//!
//! The layout of the rings and contexts is from the xHCI specification 1.1 of
//! Intel. The two places for the PCIe bridge are facts from the Linux driver.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const board = @import("board.zig");

const bridge = 0x10_0012_0000;
/// The place of the RP1 in the memory of the ARM, and on the PCIe side.
const rp1 = 0x1c_0000_0000;
const rp1_bus = 0x8000_0000;
/// The memory for the rings, which the ARM does not cache. The chip uses the
/// same addresses.
const memory = board.shared + 0x60_0000;

fn at(a: usize) *volatile u32 {
    return @ptrFromInt(a);
}
fn sleep(us: u64) void {
    const t0 = board.nowUs();
    while (board.nowUs() - t0 < us) {}
}

pub const Error = error{ NoLink, NoChip, NotReady, NoDevice, Failed, NoHid };

/// Opens the way to the RP1.
fn open() Error!void {
    // The link is up, and the window of the ARM leads to `rp1_bus`.
    if (at(bridge + 0x4068).* & 0x30 != 0x30) return error.NoLink;
    if (at(bridge + 0x400c).* != rp1_bus or at(bridge + 0x4080).* != rp1 >> 32) return error.NoLink;
    at(bridge + 0x18).* = 0x0001_0100;
    at(bridge + 0x9000).* = 1 << 20;
    board.barrier();
    const chip = bridge + 0x8000;
    if (at(chip).* != 0x0001_1de4) return error.NoChip;
    at(chip + 0x10).* = rp1_bus + 0x80_0000;
    at(chip + 0x14).* = rp1_bus;
    at(chip + 0x18).* = rp1_bus + 0x40_0000;
    at(chip + 0x04).* = at(chip + 0x04).* & 0xffff | 6;
    board.barrier();
    if (at(rp1).* & 0xffff != 0x1927) return error.NoChip;
}

const Trb = extern struct { low: u32, high: u32, status: u32, control: u32 };

/// A ring of 64 orders, the last of them the link to the first.
const Ring = struct {
    base: usize,
    n: u32 = 0,
    cycle: u32 = 1,

    const len = 64;
    fn put(r: *Ring, t: Trb) usize {
        const p = r.base + r.n * 16;
        write(p, t, r.cycle);
        r.n += 1;
        if (r.n == len - 1) {
            write(r.base + r.n * 16, .{ .low = @intCast(r.base), .high = 0, .status = 0, .control = 6 << 10 | 2 }, r.cycle);
            r.n = 0;
            r.cycle ^= 1;
        }
        return p;
    }
    /// The word with the cycle bit goes last: it gives the order to the chip.
    fn write(p: usize, t: Trb, cycle: u32) void {
        at(p).* = t.low;
        at(p + 4).* = t.high;
        at(p + 8).* = t.status;
        board.barrier();
        at(p + 12).* = t.control | cycle;
        board.barrier();
    }
};

/// What `start` learned from the descriptors of a device.
pub const Hid = struct {
    config: u8,
    interface: u8,
    endpoint: u8,
    packet: u16,
    interval: u8,

    /// The first HID interface with an interrupt endpoint to the host.
    pub fn of(c: []const u8) ?Hid {
        if (c.len < 9 or c[1] != 2) return null;
        var i: usize = 0;
        var face: ?u8 = null;
        while (i + 2 <= c.len) {
            const n = c[i];
            if (n < 2 or i + n > c.len) return null;
            if (c[i + 1] == 4 and n >= 9) face = if (c[i + 5] == 3) c[i + 2] else null;
            if (c[i + 1] == 5 and n >= 7) if (face) |h| if (c[i + 2] & 0x80 != 0 and c[i + 3] & 3 == 3) {
                const packet = std.mem.readInt(u16, c[i + 4 ..][0..2], .little) & 0x7ff;
                if (packet == 0 or c[i + 2] & 15 == 0) return null;
                return .{ .config = c[5], .interface = h, .endpoint = c[i + 2] & 15, .packet = packet, .interval = c[i + 6] };
            };
            i += n;
        }
        return null;
    }
    /// The time between two questions, as a power of two of 125 us.
    fn period(h: Hid, speed: u32) u32 {
        // High speed and faster give the power itself.
        if (speed >= 3) return std.math.clamp(h.interval, 1, 16) - 1;
        return @as(u32, 3) + std.math.log2_int(u8, @max(h.interval, 1));
    }
};

const report_max = 64;
/// The places for reports that the chip fills, and those that wait for `take`.
const waiting = 32;
const queue_len = 256;
pub const Report = struct { bytes: [report_max]u8, len: usize, us: u64 };

const Device = struct {
    regs: usize,
    op: usize,
    port: usize,
    slot: u32 = 0,
    speed: u32 = 0,
    commands: Ring,
    control: Ring,
    input: Ring,
    events: u32 = 0,
    events_cycle: u32 = 1,
    dci: u32 = 0,
    size: u32 = 0,
    /// The last answer to a command, and to a transfer of endpoint 0.
    done: ?struct { code: u32, slot: u32 } = null,
    moved: ?struct { code: u32, left: u32 } = null,

    fn doorbell(d: *Device, n: u32, what: u32) void {
        board.barrier();
        at(d.regs + (at(d.regs + 0x14).* & ~@as(u32, 3)) + n * 4).* = what;
    }
};
var dev: ?Device = null;
var queue: [queue_len]Report = undefined;
var queue_in: u32 = 0;
var queue_out: u32 = 0;
pub var id: u32 = 0;
pub var hid: ?Hid = null;
var look_again: u64 = 0;

// The places in `memory`.
const contexts = memory;
const event_table = memory + 0x400;
const spare_list = memory + 0x440;
const command_ring = memory + 0x800;
const event_ring = memory + 0x1000;
const control_ring = memory + 0x2000;
const input_ring = memory + 0x2800;
const output_context = memory + 0x3000;
const input_context = memory + 0x4000;
const buffer = memory + 0x5000;
const reports = memory + 0x6000;
const spare = memory + 0x8000;
const event_len = 256;

/// Finds the device and starts its reports.
pub fn start() Error!void {
    dev = null;
    look_again = board.nowUs() + 1_000_000;
    try open();
    var last: Error = error.NoDevice;
    // Each try begins with a reset, because a device that fails leaves its
    // orders in the rings.
    for ([_]usize{ rp1 + 0x20_0000, rp1 + 0x30_0000 }) |regs| for (0..4) |nth| {
        begin(regs, nth) catch |e| {
            dev = null;
            if (e == error.NoDevice) break;
            last = e;
            continue;
        };
        return;
    };
    return last;
}

fn until(a: usize, mask: u32, want: u32, us: u64) Error!void {
    const t0 = board.nowUs();
    while (at(a).* & mask != want) if (board.nowUs() - t0 > us) return error.NotReady;
}

/// Starts the controller, and the device number NTH on its ports.
fn begin(regs: usize, nth: usize) Error!void {
    const op = regs + (at(regs).* & 0xff);
    if (at(regs).* >> 16 < 0x100 or at(regs).* == 0xdead_dead) return error.NoChip;
    // Stop, reset, and clear memory.
    at(op).* &= ~@as(u32, 1);
    try until(op + 4, 1, 1, 100_000);
    at(op).* |= 2;
    try until(op, 2, 0, 500_000);
    try until(op + 4, 1 << 11, 0, 500_000);
    @memset(@as([*]volatile u32, @ptrFromInt(memory))[0..0x8000], 0);
    const params = at(regs + 8).*;
    const spares = (params >> 21 & 31) << 5 | params >> 27;
    if (spares > 16 or at(op + 8).* & 1 == 0) return error.NotReady;
    for (0..spares) |i| at(spare_list + i * 8).* = @intCast(spare + i * 4096);
    if (spares != 0) at(contexts).* = spare_list;
    at(event_table).* = event_ring;
    at(event_table + 8).* = event_len;
    board.barrier();
    at(op + 0x38).* = at(regs + 4).* & 0xff;
    pair(op + 0x30, contexts);
    pair(op + 0x18, command_ring | 1);
    const run = regs + (at(regs + 0x18).* & ~@as(u32, 31)) + 0x20;
    at(run + 0x08).* = 1;
    pair(run + 0x18, event_ring);
    pair(run + 0x10, event_table);
    at(op).* |= 1;
    try until(op + 4, 1, 0, 100_000);
    sleep(120_000);
    const ports = at(regs + 4).* >> 24;
    var k: usize = 0;
    for (0..ports) |i| {
        const port = op + 0x400 + i * 16;
        if (at(port).* & 1 == 0) continue;
        k += 1;
        if (k <= nth) continue;
        dev = .{ .regs = regs, .op = op, .port = port, .commands = .{ .base = command_ring }, .control = .{ .base = control_ring }, .input = .{ .base = input_ring } };
        return enumerate(&dev.?, @intCast(i + 1));
    }
    return error.NoDevice;
}
fn pair(a: usize, v: usize) void {
    at(a).* = @truncate(v);
    at(a + 4).* = @truncate(v >> 32);
}

fn command(d: *Device, t: Trb) Error!u32 {
    d.done = null;
    _ = d.commands.put(t);
    d.doorbell(0, 0);
    const t0 = board.nowUs();
    while (d.done == null) {
        events(d);
        if (board.nowUs() - t0 > 500_000) return error.NotReady;
    }
    return if (d.done.?.code == 1) d.done.?.slot else error.Failed;
}

/// A question or an order to endpoint 0. Gives the count of bytes in `buffer`.
fn control(d: *Device, kind: u8, request: u8, value: u16, index: u16, len: u16) Error!u32 {
    const in = kind & 0x80 != 0;
    d.moved = null;
    _ = d.control.put(.{ .low = kind | @as(u32, request) << 8 | @as(u32, value) << 16, .high = index | @as(u32, len) << 16, .status = 8, .control = 2 << 10 | 1 << 6 | if (len == 0) @as(u32, 0) else 3 << 16 });
    // The bit for a short answer also gives an event; the end comes after it.
    if (len != 0) _ = d.control.put(.{ .low = buffer, .high = 0, .status = len, .control = 3 << 10 | 1 << 16 | 1 << 2 });
    _ = d.control.put(.{ .low = 0, .high = 0, .status = 0, .control = 4 << 10 | 1 << 5 | if (in and len != 0) @as(u32, 0) else 1 << 16 });
    d.doorbell(d.slot, 1);
    var left: u32 = 0;
    const t0 = board.nowUs();
    while (true) {
        events(d);
        if (d.moved) |m| {
            d.moved = null;
            if (m.code == 1) return len - left;
            if (m.code != 13) return error.Failed;
            left = m.left;
        }
        if (board.nowUs() - t0 > 500_000) return error.NotReady;
    }
}

fn enumerate(d: *Device, port: u32) Error!void {
    // The reset of the port; the bits that a 1 clears stay out.
    const keep = 0x0e00_c200;
    at(d.port).* = at(d.port).* & keep | 1 << 4;
    try until(d.port, 1 << 21 | 1 << 1, 1 << 21 | 1 << 1, 300_000);
    at(d.port).* = at(d.port).* & keep | 1 << 21 | 1 << 17;
    sleep(20_000);
    d.speed = at(d.port).* >> 10 & 15;
    d.slot = try command(d, .{ .low = 0, .high = 0, .status = 0, .control = 9 << 10 });
    const context = @as(usize, 32) << @intCast(at(d.regs + 0x10).* >> 2 & 1);
    const slot = input_context + context;
    const ep0 = slot + context;
    at(contexts + d.slot * 8).* = output_context;
    at(input_context + 4).* = 3;
    at(slot).* = d.speed << 20 | 1 << 27;
    at(slot + 4).* = port << 16;
    at(ep0 + 4).* = 3 << 1 | 4 << 3 | @as(u32, switch (d.speed) {
        1, 2 => 8,
        3 => 64,
        else => 512,
    }) << 16;
    at(ep0 + 8).* = control_ring | 1;
    at(ep0 + 16).* = 8;
    _ = try command(d, .{ .low = input_context, .high = 0, .status = 0, .control = 11 << 10 | d.slot << 24 });
    sleep(10_000);
    const b: [*]volatile u8 = @ptrFromInt(buffer);
    if (try control(d, 0x80, 6, 0x0100, 0, 8) < 8) return error.Failed;
    if (d.speed == 1 and b[7] != 8) {
        if (b[7] < 8 or b[7] > 64) return error.Failed;
        at(input_context + 4).* = 2;
        at(ep0 + 4).* = 3 << 1 | 4 << 3 | @as(u32, b[7]) << 16;
        _ = try command(d, .{ .low = input_context, .high = 0, .status = 0, .control = 13 << 10 | d.slot << 24 });
    }
    if (try control(d, 0x80, 6, 0x0100, 0, 18) < 18) return error.Failed;
    id = @as(u32, b[9]) << 24 | @as(u32, b[8]) << 16 | @as(u32, b[11]) << 8 | b[10];
    const n = try control(d, 0x80, 6, 0x0200, 0, 512);
    var bytes: [512]u8 = undefined;
    for (bytes[0..n], 0..) |*x, i| x.* = b[i];
    const h = Hid.of(bytes[0..n]) orelse return error.NoHid;
    hid = h;
    d.dci = @as(u32, h.endpoint) * 2 + 1;
    d.size = @min(h.packet, report_max);
    const ep = input_context + context * (d.dci + 1);
    at(input_context + 4).* = @as(u32, 1) << @intCast(d.dci) | 1;
    at(slot).* = d.speed << 20 | d.dci << 27;
    at(ep).* = h.period(d.speed) << 16;
    at(ep + 4).* = 3 << 1 | 7 << 3 | @as(u32, h.packet) << 16;
    at(ep + 8).* = input_ring | 1;
    at(ep + 16).* = @as(u32, h.packet) << 16 | h.packet;
    _ = try command(d, .{ .low = input_context, .high = 0, .status = 0, .control = 12 << 10 | d.slot << 24 });
    _ = try control(d, 0x00, 9, h.config, 0, 0);
    // A report only after a change. A device may refuse it.
    _ = control(d, 0x21, 10, 0, h.interface, 0) catch {};
    for (0..waiting) |i| ask(d, @intCast(i));
    d.doorbell(d.slot, d.dci);
}

/// Gives the chip the place I for one more report.
fn ask(d: *Device, i: u32) void {
    _ = d.input.put(.{ .low = reports + i * report_max, .high = 0, .status = d.size, .control = 1 << 10 | 1 << 5 | 1 << 2 });
}

/// Takes all events of the controller.
fn events(d: *Device) void {
    var some = false;
    while (true) {
        const p = event_ring + d.events * 16;
        const c = at(p + 12).*;
        if (c & 1 != d.events_cycle) break;
        board.barrier();
        some = true;
        const low = at(p).*;
        const status = at(p + 8).*;
        const code = status >> 24;
        switch (c >> 10 & 63) {
            32 => if (c >> 16 & 31 == d.dci and d.dci != 0) {
                // The order of the report names its place.
                const order = low;
                if (order >= input_ring and order < input_ring + Ring.len * 16) {
                    const from = at(order).*;
                    const len = d.size -| (status & 0xff_ffff);
                    if ((code == 1 or code == 13) and queue_in -% queue_out < queue_len) {
                        const r = &queue[queue_in % queue_len];
                        for (r.bytes[0..len], 0..) |*x, i| x.* = @as(*volatile u8, @ptrFromInt(from + i)).*;
                        r.len = len;
                        r.us = board.nowUs();
                        queue_in +%= 1;
                    }
                    if (code == 1 or code == 13) {
                        ask(d, (from - reports) / report_max);
                        d.doorbell(d.slot, d.dci);
                    } else gone = true;
                }
            } else {
                d.moved = .{ .code = code, .left = status & 0xff_ffff };
            },
            33 => d.done = .{ .code = code, .slot = c >> 24 },
            else => {},
        }
        d.events += 1;
        if (d.events == event_len) {
            d.events = 0;
            d.events_cycle ^= 1;
        }
    }
    if (some) pair(d.regs + (at(d.regs + 0x18).* & ~@as(u32, 31)) + 0x20 + 0x18, event_ring + d.events * 16 | 8);
}
var gone = false;

/// Reads the new reports. Looks for the device again after a pulled plug, one
/// time each second.
pub fn poll() void {
    if (dev) |*d| {
        events(d);
        if (gone or at(d.port).* & 3 != 3) {
            gone = false;
            dev = null;
            look_again = board.nowUs() + 1_000_000;
        }
    } else if (watched != 0 and board.nowUs() > look_again) {
        look_again = board.nowUs() + 1_000_000;
        // A start takes 0.2 s, so only with a device on a port.
        const op = watched + (at(watched).* & 0xff);
        for (0..at(watched + 4).* >> 24) |i| if (at(op + 0x400 + i * 16).* & 1 != 0) {
            start() catch {};
            break;
        };
    }
}
/// The controller of the device that was found first.
var watched: usize = 0;

pub fn take() ?Report {
    if (queue_out == queue_in) return null;
    defer queue_out +%= 1;
    return queue[queue_out % queue_len];
}
/// Starts, and remembers the controller for a pulled plug.
pub fn init() Error!void {
    try start();
    watched = dev.?.regs;
}

test "the descriptors of a touch panel" {
    const c = [_]u8{ 9, 2, 41, 0, 1, 1, 0, 0xe0, 50, 9, 4, 0, 0, 2, 3, 0, 0, 0, 9, 33, 0x11, 1, 0, 1, 34, 76, 0, 7, 5, 0x81, 3, 64, 0, 1, 7, 5, 1, 3, 64, 0, 1 };
    const h = Hid.of(&c).?;
    try std.testing.expectEqual(Hid{ .config = 1, .interface = 0, .endpoint = 1, .packet = 64, .interval = 1 }, h);
    try std.testing.expectEqual(@as(u32, 3), h.period(1));
    for (0..c.len) |n| _ = Hid.of(c[0..n]);
    var wrong = c;
    wrong[14] = 8;
    try std.testing.expectEqual(@as(?Hid, null), Hid.of(&wrong));
    wrong = c;
    wrong[18] = 0;
    try std.testing.expectEqual(@as(?Hid, null), Hid.of(&wrong));
}
