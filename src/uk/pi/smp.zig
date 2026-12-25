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
//! The jobs: `run(ctx, job, count)` calls `job(ctx, i)` once for each i
//! below count and returns when each call ended (`uk/pool.zig`). The
//! caller and each core in `idle` take the jobs.
//!
//! The wait: a core with no work calls `idle`, which takes a job of an
//! open run or waits with WFE. `wake` ends the WFE of each core. The
//! event stream of the generic timer ends it too, about each 0.1 ms, so a
//! wait with a time limit needs no interrupt, and no lost wake can hold a
//! core. `rest` waits for a time in this way.
//!
//! The tasks: `spawn` gives core 1 a task that does not return, such as
//! the drawing of the frames. The task waits in `idle` too, so core 1
//! helps the other cores while it has no work of its own.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const mmu = @import("../a64/mmu.zig");
const timer = @import("../a64/timer.zig");
const heap = @import("../heap.zig");
const pool = @import("../pool.zig");
const probe = @import("probe.zig");
const linux = @import("linux.zig");

pub const max_cores = 4;
const stack_size = 256 * 1024;

pub const Job = pool.Job;

/// The stack top of each core, read by the start code with no cache.
export var tclos_core_sp: [max_cores]u64 = .{ 0, 0, 0, 0 };

/// The cores that take jobs: 1 until `start`.
pub var cores: u32 = 1;

/// A core with a service of its own (`own`) runs it and takes no job: the
/// driver of the Wi-Fi.
var own_task: [max_cores]?*const fn () void = .{ null, null, null, null };

/// Gives core `core` (1 to 3) a service of its own. Call it before `start`.
pub fn own(core: u32, service: *const fn () void) void {
    own_task[core] = service;
}

var up: u32 = 1;
var pool_up: u32 = 1;

/// True when core `core` has a service of its own, and takes no job.
pub fn owned(core: u32) bool {
    return own_task[core] != null;
}

/// The count of the cores 1 to 3 that run.
pub fn others() u32 {
    return @atomicLoad(u32, &up, .acquire) - 1;
}

const Task = struct { ctx: *anyopaque, run: *const fn (ctx: *anyopaque) void };
/// The core that takes the task of `spawn`.
const task_core = 1;
var task: Task = undefined;
/// 0: no task. 1: a task waits. 2: core 1 has it.
var task_state = std.atomic.Value(u32).init(0);

/// Gives core 1 a task that does not return and that waits only with
/// `idle`. False when the core does not run or has a task.
pub fn spawn(ctx: *anyopaque, run_task: *const fn (ctx: *anyopaque) void) bool {
    if (cores == 1 or own_task[task_core] != null or task_state.load(.acquire) != 0) return false;
    task = .{ .ctx = ctx, .run = run_task };
    task_state.store(1, .release);
    wake();
    return true;
}

/// The number of this core, 0 to 3.
pub fn id() u32 {
    return @truncate(asm volatile ("mrs %[v], mpidr_el1"
        : [v] "=r" (-> u64),
    ) & 3);
}

/// Ends the wait of each core.
pub fn wake() void {
    asm volatile ("dsb ish\n sev" ::: .{ .memory = true });
}

/// Takes the jobs of an open run, or waits for a wake, 0.1 ms at most.
pub fn idle() void {
    if (jobs.help()) return;
    asm volatile ("wfe" ::: .{ .memory = true });
    if (id() != 0) @import("chain.zig").parkPoint();
}

/// Waits MICROS microseconds and takes jobs in that time.
pub fn rest(micros: i64) void {
    const end = timer.monoNow(null) + micros;
    while (timer.monoNow(null) < end) idle();
}

/// The event stream of the virtual count for this core: an event each time
/// bit 10 of the count goes from 0 to 1.
fn eventStream() void {
    var v = asm volatile ("mrs %[v], cntkctl_el1"
        : [v] "=r" (-> u64),
    );
    v = (v & ~@as(u64, 0xf8)) | (10 << 4) | (1 << 2);
    asm volatile ("msr cntkctl_el1, %[v]\n isb"
        :
        : [v] "r" (v),
    );
}

var jobs: pool.Pool = .{ .wake = wake };

/// Calls `job(ctx, i)` for each i below `count` on the cores that have
/// time, and returns when each call ended.
pub fn run(ctx: *anyopaque, job: Job, count: u32) void {
    jobs.run(ctx, job, count);
}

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
    heap.shared = true;
    eventStream();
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
    if (own_task[core & 3]) |service| {
        _ = @atomicRmw(u32, &up, .Add, 1, .acq_rel);
        service();
        while (true) asm volatile ("wfe");
    }
    eventStream();
    probe.start(probe.rate);
    _ = @atomicRmw(u32, &pool_up, .Add, 1, .acq_rel);
    _ = @atomicRmw(u32, &up, .Add, 1, .acq_rel);
    while (true) {
        if (core == task_core and task_state.cmpxchgStrong(1, 2, .acq_rel, .monotonic) == null) task.run(task.ctx);
        // Core 2 runs a program for Linux when there is one (`linux.zig`).
        if (core == linux.core) linux.step();
        idle();
    }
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
