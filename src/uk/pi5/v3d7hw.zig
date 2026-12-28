//! The V3D 7.1 of the Raspberry Pi 5 with no operating system: its power,
//! its clock, its page table, and its two queues. `pi/v3d7.zig` writes the
//! lists. The places of the registers and the order of the steps are facts
//! from the Linux driver for this block; Broadcom has no public manual.
//!
//! The chip sees memory through its own page table. It is flat here: an
//! address of the chip is the address of the RAM, for the first GB without
//! page 0. The caller keeps lists, textures, and images in memory that the
//! ARM does not cache, or cleans its cache.
//!
//! A Pi 5 ran it, with no screen: see `first5.zig`.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const v3d7 = @import("../pi/v3d7.zig");
const board = @import("board.zig");

const hub = board.v3d;
const core = board.v3d + 0x8000;
const sms = board.v3d + 0x30800;

fn at(a: usize) *volatile u32 {
    return @ptrFromInt(a);
}
fn waitFor(a: usize, mask: u32, value: u32, us: u64) bool {
    const t0 = board.nowUs();
    while (at(a).* & mask != value) if (board.nowUs() - t0 > us) return false;
    return true;
}

pub const Error = error{ NoClock, NoPower, NoReset, WrongChip, PageTable, Binner, Renderer };
/// HUB_IDENT1 and HUB_IDENT3 after `init`.
pub var ident: [2]u32 = .{ 0, 0 };
pub var clock_hz: u32 = 0;

/// Turns the chip on. TABLE is 4 MB of memory that the ARM does not cache, at
/// a multiple of 4096.
pub fn init(table: *align(4096) [1 << 20]u32) Error!void {
    // The reset of the block goes away (PM_GRAFX of the BCM2712, V3DRSTN).
    const grafx = board.pm + 0x304;
    at(grafx).* = 0x5a00_0000 | (at(grafx).* & 0x00ff_ffff) | 1 << 6;
    if (!board.clockOn(5)) return error.NoClock;
    clock_hz = board.clockMax(5);
    // The state machine of the power (SMS): out of "power off", then a reset.
    at(sms + 0x400).* = 1 << 29;
    if (!waitFor(sms + 0x400, 15, 0, 100_000)) return error.NoPower;
    at(sms).* = 4;
    const t0 = board.nowUs();
    while (true) {
        const s = at(sms).* & 15;
        // 4 is "isolates for the reset", and 5 is the reset.
        if (s != 4 and s != 5) break;
        if (board.nowUs() - t0 > 100_000) return error.NoReset;
    }
    ident = .{ at(hub + 0x0c).*, at(hub + 0x14).* };
    if (ident[0] & 0xff != 0x17 and ident[0] & 0xff != 0x71) return error.WrongChip;

    // The whole range of the texture cache at each flush.
    at(core + 0x34).* = 0;
    at(core + 0x38).* = 0xffff_ffff;

    // The page table: valid, writable, and pages of 1 MB from the second MB.
    for (table, 0..) |*e, i| {
        const page: u32 = @intCast(i);
        e.* = if (i == 0 or i >= 1 << 18) 0 else page | 1 << 28 | 1 << 29 | if (i >= 256) @as(u32, 1 << 31) else 0;
    }
    board.barrier();
    at(hub + 0x1204).* = @intCast(@intFromPtr(table) >> 12);
    // On, and an address with no page stops the access.
    at(hub + 0x1200).* = 1 << 0 | 1 << 16 | 1 << 18 | 1 << 19 | 1 << 10 | 1 << 11 | 1 << 25 | 1 << 26;
    at(hub + 0x1000).* = 1;
    at(hub + 0x1000).* = 1 | 2;
    if (!waitFor(hub + 0x1000, 4, 0, 100_000)) return error.PageTable;
    at(hub + 0x1200).* = at(hub + 0x1200).* | 1 << 2;
    if (!waitFor(hub + 0x1200, 1 << 7, 0, 100_000)) return error.PageTable;
}

fn dropCaches() void {
    at(core + 0x30).* = 1; // the texture cache: write back and drop
    at(core + 0x24).* = 0x0f0f_0f0f; // the caches of the slices
}

/// Runs a job to its end.
pub fn run(j: v3d7.Job) Error!void {
    board.barrier();
    at(core + 0x58).* = 0xffff_ffff; // clear the interrupts
    at(core + 0x30c).* = 0; // no more tile memory than the job has
    dropCaches();
    at(core + 0x170).* = j.tile_memory;
    at(core + 0x174).* = j.tile_memory_size;
    at(core + 0x15c).* = j.tile_state | 2;
    at(core + 0x160).* = j.bin[0];
    at(core + 0x168).* = j.bin[1];
    if (!waitFor(core + 0x50, 2, 2, 500_000)) return error.Binner;
    dropCaches();
    at(core + 0x164).* = j.render[0];
    at(core + 0x16c).* = j.render[1];
    if (!waitFor(core + 0x50, 1, 1, 500_000)) return error.Renderer;
    board.barrier();
}

/// The registers that tell why a job stopped.
pub fn state() [8]u32 {
    return .{ at(core + 0x50).*, at(core + 0x100).*, at(core + 0x110).*, at(core + 0x104).*, at(core + 0x114).*, at(hub + 0x1200).*, at(hub + 0x1234).*, at(hub + 0x50).* };
}
