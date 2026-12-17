//! The services that the kernel gives a driver of TclOS
//! (`docs/dev/tclos-drivers.md`): the registers of one block of the chip,
//! the time, and a wait with a limit. A driver touches the hardware only
//! through a `Bus`, so the same driver runs in the unit tests of the host.
//!
//! In the image, `read` and `write` are one volatile load or store at
//! `base + offset`: the peripherals are device memory in the map of
//! `a64/mmu.zig`, so the accesses stay in order. In a test build, they go
//! to `Fake`: a list of the registers, a log of each access, and a clock
//! that moves by a step at each access, so a wait for a bit that never
//! sets ends at its limit. A test sets the values that the chip gives
//! and checks the log.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const timer = @import("a64/timer.zig");

const fake_on = builtin.is_test;

pub const Bus = struct {
    /// The ARM address of the block of registers.
    base: usize,

    pub fn read(b: Bus, off: usize) u32 {
        if (fake_on) return fake.read(b.base + off);
        return @as(*volatile u32, @ptrFromInt(b.base + off)).*;
    }

    pub fn write(b: Bus, off: usize, v: u32) void {
        if (fake_on) return fake.write(b.base + off, v);
        @as(*volatile u32, @ptrFromInt(b.base + off)).* = v;
    }

    /// The field of WIDTH bits at SHIFT of the register at OFF.
    pub fn field(b: Bus, off: usize, shift: u5, width: u6) u32 {
        return (b.read(off) >> shift) & mask(width);
    }

    /// Sets the field of WIDTH bits at SHIFT of the register at OFF to V,
    /// and keeps its other bits: a read, then a write.
    pub fn setField(b: Bus, off: usize, shift: u5, width: u6, v: u32) void {
        const m = mask(width) << shift;
        b.write(off, (b.read(off) & ~m) | ((v << shift) & m));
    }

    /// Waits until the field at OFF equals V, at most LIMIT_US
    /// microseconds. False at the limit.
    pub fn waitField(b: Bus, off: usize, shift: u5, width: u6, v: u32, limit_us: i64) bool {
        const t0 = nowUs();
        while (b.field(off, shift, width) != v) {
            if (nowUs() - t0 >= limit_us) return false;
        }
        return true;
    }

    fn mask(width: u6) u32 {
        return if (width >= 32) 0xffff_ffff else (@as(u32, 1) << @intCast(width)) - 1;
    }
};

/// The time in microseconds.
pub fn nowUs() i64 {
    if (fake_on) return fake.now;
    return timer.monoNow(null);
}

/// Waits US microseconds.
pub fn sleepUs(us: i64) void {
    const t0 = nowUs();
    while (nowUs() - t0 < us) {
        if (fake_on) fake.now += 1;
    }
}

/// The fake chip of the tests.
pub const Fake = struct {
    pub const Op = struct { write: bool, addr: usize, value: u32 };

    regs: std.AutoHashMapUnmanaged(usize, u32) = .empty,
    log: std.ArrayListUnmanaged(Op) = .empty,
    now: i64 = 0,

    /// Starts a test: no registers, no log, the clock at 0.
    pub fn reset(f: *Fake) void {
        f.regs.clearAndFree(std.testing.allocator);
        f.log.clearAndFree(std.testing.allocator);
        f.now = 0;
    }

    /// The value that the chip gives at ADDR.
    pub fn set(f: *Fake, addr: usize, v: u32) void {
        f.regs.put(std.testing.allocator, addr, v) catch @panic("fake bus: no memory");
    }

    fn read(f: *Fake, addr: usize) u32 {
        f.now += 1;
        const v = f.regs.get(addr) orelse 0;
        f.log.append(std.testing.allocator, .{ .write = false, .addr = addr, .value = v }) catch @panic("fake bus: no memory");
        return v;
    }

    fn write(f: *Fake, addr: usize, v: u32) void {
        f.now += 1;
        f.set(addr, v);
        f.log.append(std.testing.allocator, .{ .write = true, .addr = addr, .value = v }) catch @panic("fake bus: no memory");
    }

    /// The writes of the log, in order.
    pub fn writes(f: *const Fake, out: []Op) []Op {
        var n: usize = 0;
        for (f.log.items) |op| if (op.write and n < out.len) {
            out[n] = op;
            n += 1;
        };
        return out[0..n];
    }
};

pub var fake: Fake = .{};

test "a field keeps the other bits of its register" {
    fake.reset();
    defer fake.reset();
    const b: Bus = .{ .base = 0x1000 };
    fake.set(0x1004, 0xffff_ffff);
    b.setField(4, 24, 3, 2);
    try std.testing.expectEqual(@as(u32, 0xfaff_ffff), fake.regs.get(0x1004).?);
    try std.testing.expectEqual(@as(u32, 2), b.field(4, 24, 3));
}

test "a wait for a bit that never sets ends at its limit" {
    fake.reset();
    defer fake.reset();
    const b: Bus = .{ .base = 0 };
    try std.testing.expect(!b.waitField(8, 7, 1, 1, 50));
    try std.testing.expect(fake.now >= 50);
    fake.set(8, 1 << 7);
    try std.testing.expect(b.waitField(8, 7, 1, 1, 50));
}
