//! The probe of the Pi: what cores 0 to 2 do, for a host that asks over the
//! Wi-Fi (`net.zig`, "ZTKE" and "ZTKQ").
//!
//! The sampler. The physical timer of each core gives it an IRQ 1,000
//! times a second. The handler (`tclos_irq_entry`) writes the address of the code
//! that the IRQ stopped, and its link register, into the ring of
//! its core. It uses only
//! the registers that it saves, and no floating point. The sleep of the
//! timer uses the virtual timer, whose IRQ the handler only turns off:
//! the IRQ has then ended the WFI of the sleep. The ring is plain memory,
//! so the core of the Wi-Fi can read it when another core hangs.
//!
//! The counters. The performance monitor of the Cortex-A53 counts the
//! cycles and 6 events of its core.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const builtin = @import("builtin");
const std = @import("std");
const board = @import("board.zig");
const timer = @import("../a64/timer.zig");

pub const Sample = extern struct { pc: u64, lr: u64 };
pub const cores = 3;
/// 32 s of samples for each core.
pub const ring_len = 1 << 15;
/// The samples in a second.
pub const rate = 1000;
var rings: [cores][ring_len]Sample align(64) = undefined;

/// The state of the handler for one core: 32 bytes, read by offset.
const State = extern struct { ring: [*]Sample, n: u64 = 0, mask: u64 = ring_len - 1, period: u64 = 0 };
/// The entry of core 3 has no timer and stays as it is.
pub export var tclos_probe_state: [4]State = .{ .{ .ring = &rings[0] }, .{ .ring = &rings[1] }, .{ .ring = &rings[2] }, .{ .ring = &rings[0] } };

/// The count of the samples of a core since its start.
pub fn samples(core: u32) u64 {
    return @atomicLoad(u64, &tclos_probe_state[core].n, .acquire);
}

/// The sample with the number `i` of `samples`.
pub fn sample(core: u32, i: u64) Sample {
    return @as(*volatile Sample, &rings[core][@intCast(i & (ring_len - 1))]).*;
}

/// Starts the sampler and the counters of this core. Cores 0 to 2 call it
/// once each.
pub fn start(hz: u32) void {
    const core = @import("smp.zig").id();
    const period = timer.freq / hz;
    tclos_probe_state[core].period = period;
    // The physical timer in EL1 is bit 1 of the IRQ lines of a core.
    const route: *volatile u32 = @ptrFromInt(board.local_base + 0x40 + 4 * @as(usize, core));
    route.* = route.* | (1 << 1);
    asm volatile (
        \\  msr cntp_tval_el0, %[p]
        \\  msr cntp_ctl_el0, %[on]
        \\  isb
        \\  msr daifclr, #2
        :
        : [p] "r" (period),
          [on] "r" (@as(u64, 1)),
    );
    countersOn();
}

/// The events of the counters, by the numbers of the Arm Cortex-A53
/// Technical Reference Manual, table 12-28.
pub const events = [_]struct { name: []const u8, id: u64 }{
    .{ .name = "instructions", .id = 0x08 },
    .{ .name = "l1d_refill", .id = 0x03 },
    .{ .name = "l1i_refill", .id = 0x01 },
    .{ .name = "l2_refill", .id = 0x17 },
    .{ .name = "branch_miss", .id = 0x10 },
    .{ .name = "mem_access", .id = 0x13 },
};

fn countersOn() void {
    inline for (events, 0..) |e, i| {
        asm volatile (std.fmt.comptimePrint("msr pmevtyper{d}_el0, %[v]", .{i})
            :
            : [v] "r" (e.id),
        );
    }
    asm volatile (
        \\  msr pmccfiltr_el0, xzr
        \\  msr pmcntenset_el0, %[set]
        \\  msr pmcr_el0, %[cr]
        \\  isb
        :
        : [set] "r" (@as(u64, (1 << 31) | ((1 << events.len) - 1))),
          [cr] "r" (@as(u64, 0x47)), // LC, C, P, E
    );
}

/// The cycles, then the count of each event. The events have 32 bits.
pub fn counters() [1 + events.len]u64 {
    var out: [1 + events.len]u64 = undefined;
    out[0] = asm volatile ("mrs %[v], pmccntr_el0"
        : [v] "=r" (-> u64),
    );
    inline for (0..events.len) |i| {
        out[1 + i] = asm volatile (std.fmt.comptimePrint("mrs %[v], pmevcntr{d}_el0", .{i})
            : [v] "=r" (-> u64),
        );
    }
    return out;
}

// The code of the board only: the hosts of the unit tests (macOS, x86-64)
// do not assemble it.
comptime {
    if (builtin.cpu.arch == .aarch64 and builtin.os.tag == .freestanding) {
        asm (
            \\.section .text
            \\.weak tclos_irq_entry
            \\.balign 4
            \\tclos_irq_entry:
            \\  sub sp, sp, #48
            \\  stp x0, x1, [sp]
            \\  stp x2, x3, [sp, #16]
            \\  str x4, [sp, #32]
            \\  mrs x0, cntp_ctl_el0
            \\  tbz x0, #2, 1f
            \\  adrp x0, tclos_probe_state
            \\  add x0, x0, :lo12:tclos_probe_state
            \\  mrs x1, mpidr_el1
            \\  and x1, x1, #3
            \\  add x0, x0, x1, lsl #5
            \\  ldp x1, x2, [x0]
            \\  ldr x3, [x0, #16]
            \\  and x4, x2, x3
            \\  add x1, x1, x4, lsl #4
            \\  mrs x4, elr_el1
            \\  stp x4, x30, [x1]
            \\  add x2, x2, #1
            \\  str x2, [x0, #8]
            \\  ldr x3, [x0, #24]
            \\  msr cntp_tval_el0, x3
            \\1:
            \\  mrs x0, cntv_ctl_el0
            \\  tbz x0, #2, 2f
            \\  msr cntv_ctl_el0, xzr
            \\2:
            \\  isb
            \\  ldp x0, x1, [sp]
            \\  ldp x2, x3, [sp, #16]
            \\  ldr x4, [sp, #32]
            \\  add sp, sp, #48
            \\  eret
        );
    }
}
