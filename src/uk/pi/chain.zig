//! Starts a new kernel image from RAM with no reset (ztcl#2440): the
//! kernel over Wi-Fi.
//!
//! The image comes in the top of the RAM (`net.kernel_buf`), which the
//! heap does not use. `boot` writes two small routines to `park_page`,
//! below the load address 0x80000:
//!
//! - The park loop. A core waits with WFE until its slot of the spin
//!   table (0xd8 + 8 * core) is not zero, then jumps there, as with the
//!   stub of the firmware. The new kernel starts the core again with
//!   `smp.start`.
//! - The copy. It copies the image to 0x80000 and jumps to it.
//!
//! Each core leaves the same way (`tclos_leave`). It masks the
//! interrupts and stops its timers. It turns off the MMU and the caches,
//! then cleans and invalidates each data cache by set and way. Only
//! registers hold its state from there, so no write is lost in a cache.
//! Cores 1 to 3 leave first, at a quiet point (`parkPoint`). Then core 0
//! leaves, copies the image, and jumps to it at EL1. The start code of
//! the kernel takes EL1 as well as EL2 and EL3.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const builtin = @import("builtin");
const std = @import("std");
const timer = @import("../a64/timer.zig");
const watchdog = @import("watchdog.zig");
const v3d = @import("v3d.zig");

/// The page of the park loop and the copy. The stub of the firmware and
/// its spin table end below 0x100, and the image starts at 0x80000.
pub const park_page: usize = 0x7_0000;
/// The copy starts at this offset of `park_page`.
const copy_offset = 64;
/// The Wi-Fi core can wait 1 s for each of three answers of its chip.
const park_us = 5_000_000;
pub const load_address: usize = 0x8_0000;

var park_req = std.atomic.Value(u32).init(0);
var parked = std.atomic.Value(u32).init(0);

extern const tclos_park_blob: u8;
extern const tclos_park_blob_end: u8;
extern fn tclos_leave(target: usize, a: usize, b: usize, c: usize) callconv(.c) noreturn;

/// A core 1 to 3 calls this at a quiet point. When `boot` asks, the
/// core goes to the park loop and does not come back.
pub fn parkPoint() void {
    if (park_req.load(.acquire) == 0) return;
    _ = parked.fetchAdd(1, .acq_rel);
    tclos_leave(park_page, 0, 0, 0);
}

fn cleanRange(addr: usize, len: usize) void {
    var a = addr & ~@as(usize, 63);
    while (a < addr + len) : (a += 64) asm volatile ("dc civac, %[a]"
        :
        : [a] "r" (a),
        : .{ .memory = true });
    asm volatile ("dsb sy" ::: .{ .memory = true });
}

/// Starts IMG, a kernel image for 0x80000, in place of this kernel.
/// OTHERS is the count of the cores 1 to 3 that run. Core 0 calls it.
/// Asks cores 1 to 3 to park (`parkPoint`) and waits for OTHERS of
/// them, at most `park_us`.
fn waitParked(others: u32) void {
    park_req.store(1, .release);
    const t0 = timer.monoNow(null);
    while (parked.load(.acquire) < others and timer.monoNow(null) - t0 < park_us) asm volatile ("sev");
}

/// Parks the other cores with no new kernel: the A/B boot (`abboot.keep`)
/// then has the board to itself, and ends with a reset. The park loop
/// goes to its page first, as in `boot`.
pub fn parkOthers(others: u32) void {
    const start = @intFromPtr(&tclos_park_blob);
    const len = @intFromPtr(&tclos_park_blob_end) - start;
    const dst: [*]u8 = @ptrFromInt(park_page);
    @memcpy(dst[0..len], @as([*]const u8, @ptrFromInt(start))[0..len]);
    cleanRange(park_page, len);
    asm volatile ("ic iallu\n dsb sy\n isb" ::: .{ .memory = true });
    waitParked(others);
    // After the park: no core sends a job to the V3D now.
    v3d.deinit();
}

pub fn boot(img: []const u8, others: u32) noreturn {
    watchdog.handOver();
    const start = @intFromPtr(&tclos_park_blob);
    const len = @intFromPtr(&tclos_park_blob_end) - start;
    const dst: [*]u8 = @ptrFromInt(park_page);
    @memcpy(dst[0..len], @as([*]const u8, @ptrFromInt(start))[0..len]);
    cleanRange(park_page, len);
    for (1..4) |c| {
        const slot: *volatile u64 = @ptrFromInt(0xd8 + c * 8);
        slot.* = 0;
    }
    cleanRange(0xd8, 32);
    asm volatile ("ic iallu\n dsb sy\n isb" ::: .{ .memory = true });
    waitParked(others);
    // A core that still runs would execute the image while the copy
    // overwrites it. The cores that parked do not come back, so a reset
    // is the only clean way on.
    if (parked.load(.acquire) < others and watchdog.running()) watchdog.reset();
    // The new kernel starts the V3D and takes its memory again. After
    // the park, so that no core is in a job of the V3D (`v3d.deinit`).
    v3d.deinit();
    // A core counts itself before it cleans its caches: time for that.
    const t1 = timer.monoNow(null);
    while (timer.monoNow(null) - t1 < 5_000) {}
    tclos_leave(park_page + copy_offset, load_address, @intFromPtr(img.ptr), (img.len + 15) & ~@as(usize, 15));
}

// The code of the board only: the hosts of the unit tests (macOS, x86-64)
// do not assemble it.
comptime {
    if (builtin.cpu.arch == .aarch64 and builtin.os.tag == .freestanding) {
        asm (
            \\.section .text
            \\.globl tclos_leave
            \\.balign 8
            \\tclos_leave:
            \\  msr daifset, #0xf
            \\  mov x19, x0
            \\  mov x20, x1
            \\  mov x21, x2
            \\  mov x22, x3
            \\  msr cntp_ctl_el0, xzr
            \\  msr cntv_ctl_el0, xzr
            \\  mrs x0, sctlr_el1
            \\  mov x1, #0x1005
            \\  bic x0, x0, x1
            \\  msr sctlr_el1, x0
            \\  isb
            \\  mrs x0, clidr_el1
            \\  and x3, x0, #0x07000000
            \\  lsr x3, x3, #23
            \\  cbz x3, 15f
            \\  mov x10, #0
            \\11:
            \\  add x2, x10, x10, lsr #1
            \\  lsr x1, x0, x2
            \\  and x1, x1, #7
            \\  cmp x1, #2
            \\  b.lt 14f
            \\  msr csselr_el1, x10
            \\  isb
            \\  mrs x1, ccsidr_el1
            \\  and x2, x1, #7
            \\  add x2, x2, #4
            \\  ubfx x4, x1, #3, #10
            \\  clz w5, w4
            \\  ubfx x7, x1, #13, #15
            \\12:
            \\  mov x9, x4
            \\13:
            \\  lsl x6, x9, x5
            \\  orr x11, x10, x6
            \\  lsl x6, x7, x2
            \\  orr x11, x11, x6
            \\  dc cisw, x11
            \\  subs x9, x9, #1
            \\  b.ge 13b
            \\  subs x7, x7, #1
            \\  b.ge 12b
            \\14:
            \\  add x10, x10, #2
            \\  cmp x3, x10
            \\  b.gt 11b
            \\15:
            \\  dsb sy
            \\  ic iallu
            \\  tlbi vmalle1
            \\  dsb sy
            \\  isb
            \\  mov x0, x20
            \\  mov x1, x21
            \\  mov x2, x22
            \\  br x19
            \\
            \\.section .rodata.tclos_park, "a"
            \\.balign 64
            \\.globl tclos_park_blob
            \\tclos_park_blob:
            \\  mrs x19, mpidr_el1
            \\  and x19, x19, #3
            \\  mov x1, #0xd8
            \\  add x1, x1, x19, lsl #3
            \\21:
            \\  wfe
            \\  ldr x2, [x1]
            \\  cbz x2, 21b
            \\  mov x0, #0
            \\  br x2
            \\.balign 64, 0
            \\  mov x3, x0
            \\22:
            \\  ldp x4, x5, [x1], #16
            \\  stp x4, x5, [x0], #16
            \\  subs x2, x2, #16
            \\  b.gt 22b
            \\  dsb sy
            \\  ic iallu
            \\  dsb sy
            \\  isb
            \\  mov x0, #0
            \\  br x3
            \\.globl tclos_park_blob_end
            \\tclos_park_blob_end:
            \\.text
        );
    }
}
