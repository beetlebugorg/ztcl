//! The MMU of the AArch64 unikernel (ztcl#471, ztcl#2440): an identity
//! map of the first 2 GB at EL1, with the caches on. The Tcl OS on the
//! Raspberry Pi uses it first.
//!
//! With the MMU off, each data access is to Device memory: an unaligned
//! access faults and the exclusive loads and stores have no defined
//! result. The interpreter needs Normal memory, so the start code turns
//! the MMU on before the first allocation.
//!
//! The map has a 4 KB granule and a 32-bit address space (TCR_EL1.T0SZ
//! = 32), so the walk starts at level 1 with 4 entries of 1 GB (Arm
//! Architecture Reference Manual, D8, the VMSAv8-64 translation):
//!
//! - Entry 0 points to a level 2 table of 512 blocks of 2 MB. The blocks
//!   below the peripherals are Normal memory, write-back and inner
//!   shareable. The blocks from the peripherals to 1 GB are Device
//!   memory and never execute.
//! - Entry 1 is one Device block of 1 GB for the local peripherals.
//! - Entries 2 and 3 are invalid, so an access there faults.
//!
//! MAIR_EL1 has attribute 0 for Normal memory (0xff), attribute 1 for
//! Device-nGnRnE memory (0x00), and attribute 2 for Normal memory with no
//! caches (0x44). `setUncached` moves blocks to attribute 2 after the
//! start: the memory that the GPU reads, such as a framebuffer, then
//! needs no cache maintenance.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");

const valid_block: u64 = 0b01;
const valid_table: u64 = 0b11;
const attr_normal: u64 = 0 << 2;
const attr_device: u64 = 1 << 2;
const attr_uncached: u64 = 2 << 2;
const inner_shareable: u64 = 0b11 << 8;
const access_flag: u64 = 1 << 10;
const pxn: u64 = 1 << 53;
const uxn: u64 = 1 << 54;

pub const block2m: usize = 2 << 20;

/// The level 2 entry `i` of the first 1 GB.
pub fn l2Entry(i: usize, peri_base: usize) u64 {
    const addr: u64 = i * block2m;
    if (addr >= peri_base) return addr | valid_block | attr_device | access_flag | pxn | uxn;
    return addr | valid_block | attr_normal | inner_shareable | access_flag;
}

/// The level 2 entry of the 2 MB block at `addr`, as Normal memory with
/// no caches.
pub fn l2Uncached(addr: u64) u64 {
    return addr | valid_block | attr_uncached | inner_shareable | access_flag | pxn | uxn;
}

/// The level 1 block of the device memory at `addr` (1 GB aligned).
pub fn l1Device(addr: u64) u64 {
    return addr | valid_block | attr_device | access_flag | pxn | uxn;
}

pub const mair: u64 = 0x44_00_ff;
/// T0SZ = 32, IRGN0 and ORGN0 write-back, SH0 inner shareable, a 4 KB
/// granule, no walks for TTBR1 (EPD1), and a 32-bit physical space.
pub const tcr: u64 = 32 | (1 << 8) | (1 << 10) | (3 << 12) | (1 << 23);

var l1: [4]u64 align(4096) = undefined;
/// MAIR, TCR, and TTBR0 of the boot core, for the other cores
/// (`pi/smp.zig`), which turn on the MMU with the same tables.
pub export var tclos_mmu_shared: [3]u64 = .{ 0, 0, 0 };
pub const shared = &tclos_mmu_shared;
var l2: [512]u64 align(4096) = undefined;

/// Writes the tables and turns on the MMU and the caches. The caches
/// are off until then, so the writes go to the RAM that the walk reads.
pub fn enable(peri_base: usize, local_base: usize) void {
    const t1: [*]volatile u64 = &l1;
    const t2: [*]volatile u64 = &l2;
    for (0..512) |i| t2[i] = l2Entry(i, peri_base);
    tclos_mmu_shared = .{ mair, tcr, @intFromPtr(&l1) };
    t1[0] = @intFromPtr(&l2) | valid_table;
    t1[1] = l1Device(local_base);
    t1[2] = 0;
    t1[3] = 0;
    asm volatile (
        \\  dsb sy
        \\  msr mair_el1, %[mair]
        \\  msr tcr_el1, %[tcr]
        \\  msr ttbr0_el1, %[ttbr]
        \\  isb
        \\  tlbi vmalle1
        \\  ic iallu
        \\  dsb ish
        \\  isb
        \\  mrs x9, sctlr_el1
        \\  orr x9, x9, #(1 << 0)
        \\  orr x9, x9, #(1 << 2)
        \\  orr x9, x9, #(1 << 12)
        \\  bic x9, x9, #(1 << 1)
        \\  msr sctlr_el1, x9
        \\  isb
        :
        : [mair] "r" (mair),
          [tcr] "r" (tcr),
          [ttbr] "r" (@intFromPtr(&l1)),
        : .{ .x9 = true, .memory = true });
}

/// Maps the blocks from `from` to `to` (below the peripherals) as Normal
/// memory with no caches. The code uses no address in the range before
/// the call, so the change needs no break of the old entries.
pub fn setUncached(from: usize, to: usize) void {
    const t2: [*]volatile u64 = &l2;
    var a = from & ~(block2m - 1);
    while (a < to and a / block2m < 512) : (a += block2m) t2[a / block2m] = l2Uncached(a);
    asm volatile (
        \\  dsb ishst
        \\  tlbi vmalle1is
        \\  dsb ish
        \\  isb
        ::: .{ .memory = true });
}

test "the identity map of the BCM2710" {
    const board = @import("../pi/board.zig");
    const e0 = l2Entry(0, board.peri_base);
    try std.testing.expectEqual(@as(u64, 0x701), e0);
    const ram_top = l2Entry(board.ram_end / block2m - 1, board.peri_base);
    try std.testing.expectEqual(@as(u64, board.ram_end - block2m) | 0x701, ram_top);
    const dev = l2Entry(board.peri_base / block2m, board.peri_base);
    try std.testing.expectEqual(@as(u64, board.peri_base) | 0x405 | pxn | uxn, dev);
    try std.testing.expectEqual(@as(u64, 0x4000_0000) | 0x405 | pxn | uxn, l1Device(board.local_base));
    try std.testing.expectEqual(@as(u64, 0x803520), tcr);
    try std.testing.expectEqual(@as(u64, 0x3c00_0000) | 0x709 | pxn | uxn, l2Uncached(0x3c00_0000));
}
