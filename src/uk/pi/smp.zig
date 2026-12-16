//! The other three cores of the Pi Zero 2 W, and a pool of jobs on them.
//!
//! The firmware holds cores 1 to 3 in a loop that reads a word of the
//! spin table (0xe0, 0xe8, 0xf0) and waits with WFE. `start` writes the
//! address of `tclos_secondary_entry` there and wakes the cores with SEV.
//! Each core leaves EL2 for EL1 as the boot core does, takes its stack
//! from `tclos_core_sp`, turns on the MMU with the tables of the boot
//! core (`mmu.shared`), and runs `secondaryMain`. The caches of a core
//! are off until its MMU is on, so the boot core cleans each word that a
//! new core reads before that point.
//!
//! The pool: `run(ctx, job, count)` calls `job(ctx, i)` once for each i
//! below count, on all cores, the caller too, and returns when each call
//! ended. A core takes the next index with an atomic add, so a slow job
//! does not hold the others. Between runs a core waits with WFE; `run`
//! wakes it with SEV. A job must not allocate: the heap has no lock.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const mmu = @import("../a64/mmu.zig");
const timer = @import("../a64/timer.zig");
const heap = @import("../heap.zig");

pub const max_cores = 4;
const stack_size = 256 * 1024;

pub const Job = *const fn (ctx: *anyopaque, index: u32) void;

/// The stack top of each core, read by the start code with no cache.
export var tclos_core_sp: [max_cores]u64 = .{ 0, 0, 0, 0 };

/// The cores that run jobs of the pool: 1 until `start`.
pub var cores: u32 = 1;

/// A core with a task of its own (`own`) runs that task and takes no job
/// of the pool: a service such as the driver of the Wi-Fi.
var own_task: [max_cores]?*const fn () void = .{ null, null, null, null };

/// Gives core `core` (1 to 3) a task of its own. Call it before `start`.
pub fn own(core: u32, task: *const fn () void) void {
    own_task[core] = task;
}

var up: u32 = 1;

/// The count of the cores 1 to 3 that run.
pub fn others() u32 {
    return @atomicLoad(u32, &up, .acquire) - 1;
}
var pool_up: u32 = 1;
var generation: u32 = 0;
var next: u32 = 0;
var done: u32 = 0;
var job_fn: ?Job = null;
var job_ctx: *anyopaque = undefined;
var job_count: u32 = 0;

const line = 64;

fn clean(addr: usize, len: usize) void {
    var a = addr & ~@as(usize, line - 1);
    while (a < addr + len) : (a += line) asm volatile ("dc civac, %[a]"
        :
        : [a] "r" (a),
        : .{ .memory = true });
    asm volatile ("dsb sy" ::: .{ .memory = true });
}

/// Starts cores 1 to 3. Gives the count of the cores that run.
pub fn start() u32 {
    for (1..max_cores) |c| {
        const s = heap.allocator.alignedAlloc(u8, .fromByteUnits(16), stack_size) catch return cores;
        tclos_core_sp[c] = @intFromPtr(s.ptr) + stack_size;
    }
    clean(@intFromPtr(&tclos_core_sp), @sizeOf(@TypeOf(tclos_core_sp)));
    clean(@intFromPtr(&mmu.shared), @sizeOf(@TypeOf(mmu.shared)));
    const entry = @intFromPtr(&tclos_secondary_entry);
    for (1..max_cores) |c| {
        const slot: *volatile u64 = @ptrFromInt(0xd8 + c * 8);
        slot.* = entry;
        clean(0xd8 + c * 8, 8);
    }
    asm volatile ("sev" ::: .{ .memory = true });
    const t0 = timer.monoNow(null);
    while (@atomicLoad(u32, &up, .acquire) < max_cores and timer.monoNow(null) - t0 < 200_000) {}
    // A core that came up later would take part in a run that does not
    // count it; only the cores up now take jobs.
    cores = @atomicLoad(u32, &pool_up, .acquire);
    return cores;
}

extern fn tclos_secondary_entry() callconv(.naked) noreturn;

export fn tclos_secondary_main(core: u64) callconv(.c) noreturn {
    // A pool core counts itself in `pool_up` before `up`, so that `start`,
    // which waits for `up`, reads the final count of the pool.
    if (own_task[core & 3]) |task| {
        _ = @atomicRmw(u32, &up, .Add, 1, .acq_rel);
        task();
        while (true) asm volatile ("wfe");
    }
    _ = @atomicRmw(u32, &pool_up, .Add, 1, .acq_rel);
    _ = @atomicRmw(u32, &up, .Add, 1, .acq_rel);
    var seen: u32 = @atomicLoad(u32, &generation, .acquire);
    while (true) {
        while (@atomicLoad(u32, &generation, .acquire) == seen) {
            asm volatile ("wfe");
            @import("chain.zig").parkPoint();
        }
        seen = @atomicLoad(u32, &generation, .acquire);
        work();
        _ = @atomicRmw(u32, &done, .Add, 1, .acq_rel);
        asm volatile ("sev");
    }
}

fn work() void {
    while (true) {
        const i = @atomicRmw(u32, &next, .Add, 1, .acq_rel);
        if (i >= job_count) return;
        job_fn.?(job_ctx, i);
    }
}

/// Calls `job(ctx, i)` for each i below `count`, on all the cores, and
/// returns when each call ended.
pub fn run(ctx: *anyopaque, job: Job, count: u32) void {
    if (cores == 1) {
        for (0..count) |i| job(ctx, @intCast(i));
        return;
    }
    job_fn = job;
    job_ctx = ctx;
    job_count = count;
    @atomicStore(u32, &next, 0, .release);
    @atomicStore(u32, &done, 0, .release);
    _ = @atomicRmw(u32, &generation, .Add, 1, .acq_rel);
    asm volatile ("dsb sy\n sev" ::: .{ .memory = true });
    work();
    while (@atomicLoad(u32, &done, .acquire) < cores - 1) asm volatile ("yield");
}

comptime {
    asm (
        \\.section .text
        \\.globl tclos_secondary_entry
        \\.balign 8
        \\tclos_secondary_entry:
        \\  mrs x19, mpidr_el1
        \\  and x19, x19, #3
        \\  mrs x0, CurrentEL
        \\  ubfx x0, x0, #2, #2
        \\  cmp x0, #3
        \\  b.ne 1f
        \\  mov x1, #0x5b1
        \\  msr scr_el3, x1
        \\  msr cptr_el3, xzr
        \\  mov x1, #0x3c9
        \\  msr spsr_el3, x1
        \\  adr x1, 1f
        \\  msr elr_el3, x1
        \\  eret
        \\1:
        \\  mrs x0, CurrentEL
        \\  ubfx x0, x0, #2, #2
        \\  cmp x0, #2
        \\  b.ne 2f
        \\  mov x1, #(1 << 31)
        \\  msr hcr_el2, x1
        \\  mov x1, #0x33ff
        \\  msr cptr_el2, x1
        \\  msr hstr_el2, xzr
        \\  mrs x1, cnthctl_el2
        \\  orr x1, x1, #3
        \\  msr cnthctl_el2, x1
        \\  msr cntvoff_el2, xzr
        \\  mov x1, #0x0800
        \\  movk x1, #0x30d0, lsl #16
        \\  msr sctlr_el1, x1
        \\  mov x1, #0x3c5
        \\  msr spsr_el2, x1
        \\  adr x1, 2f
        \\  msr elr_el2, x1
        \\  eret
        \\2:
        \\  adrp x1, tclos_core_sp
        \\  add x1, x1, :lo12:tclos_core_sp
        \\  ldr x2, [x1, x19, lsl #3]
        \\  mov sp, x2
        \\  mov x1, #(3 << 20)
        \\  msr cpacr_el1, x1
        \\  isb
        \\  adrp x1, tclos_vectors
        \\  add x1, x1, :lo12:tclos_vectors
        \\  msr vbar_el1, x1
        \\  adrp x1, tclos_mmu_shared
        \\  add x1, x1, :lo12:tclos_mmu_shared
        \\  ldr x2, [x1]
        \\  msr mair_el1, x2
        \\  ldr x2, [x1, #8]
        \\  msr tcr_el1, x2
        \\  ldr x2, [x1, #16]
        \\  msr ttbr0_el1, x2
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
        \\  mov x0, x19
        \\  bl tclos_secondary_main
        \\3:
        \\  wfe
        \\  b 3b
    );
}
