//! The AArch64 start code and exception vectors of the unikernel
//! (ztcl#471, ztcl#2440), for the Tcl OS on the Raspberry Pi first.
//!
//! The firmware starts the image at `_start` in AArch64, at EL2 on the
//! board. QEMU can start it at EL3. The start code:
//!
//! 1. Parks each core other than core 0 (MPIDR_EL1.Aff0) in a WFE loop.
//! 2. At EL3, sets SCR_EL3 (EL2 in AArch64, non-secure) and returns to
//!    EL2 with ERET.
//! 3. At EL2, sets HCR_EL2.RW (EL1 in AArch64), turns off the traps of
//!    the FP unit (CPTR_EL2) and of the counter (CNTHCTL_EL2), sets
//!    SCTLR_EL1 to its reset value with the MMU off, and returns to EL1h
//!    with the interrupts masked.
//! 4. At EL1, sets the stack, clears the BSS, turns on the FP and SIMD
//!    unit (CPACR_EL1.FPEN), sets VBAR_EL1, and calls `tclos_main` with
//!    two counts of the timer: at the first instruction, and now
//!    (`pi/stages.zig`). A `tclos_main` with no parameter ignores them.
//!
//! The vector table has 16 entries of 128 bytes at a 2 KB boundary
//! (Arm Architecture Reference Manual, D1, the exception vectors). Each
//! entry calls `tclos_exception` with its index and ESR_EL1, ELR_EL1,
//! and FAR_EL1. Step 1 has no interrupts, so each exception is a fault.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");

comptime {
    asm (
        \\.section .text.boot, "ax"
        \\.globl _start
        \\_start:
        \\  mrs x0, mpidr_el1
        \\  and x0, x0, #0xff
        \\  cbz x0, 2f
        \\1:
        \\  wfe
        \\  b 1b
        \\2:
        \\  mrs x19, cntpct_el0
        \\  mrs x0, CurrentEL
        \\  ubfx x0, x0, #2, #2
        \\  cmp x0, #3
        \\  b.ne 3f
        \\  mov x1, #0x5b1
        \\  msr scr_el3, x1
        \\  msr cptr_el3, xzr
        \\  mov x1, #0x3c9
        \\  msr spsr_el3, x1
        \\  adr x1, 3f
        \\  msr elr_el3, x1
        \\  eret
        \\3:
        \\  mrs x0, CurrentEL
        \\  ubfx x0, x0, #2, #2
        \\  cmp x0, #2
        \\  b.ne 4f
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
        \\  adr x1, 4f
        \\  msr elr_el2, x1
        \\  eret
        \\4:
        \\  adrp x1, __stack_top
        \\  add x1, x1, :lo12:__stack_top
        \\  mov sp, x1
        \\  adrp x1, __bss_start
        \\  add x1, x1, :lo12:__bss_start
        \\  adrp x2, __bss_end
        \\  add x2, x2, :lo12:__bss_end
        \\5:
        \\  cmp x1, x2
        \\  b.hs 6f
        \\  stp xzr, xzr, [x1], #16
        \\  b 5b
        \\6:
        \\  mov x1, #(3 << 20)
        \\  msr cpacr_el1, x1
        \\  isb
        \\  adrp x1, tclos_vectors
        \\  add x1, x1, :lo12:tclos_vectors
        \\  msr vbar_el1, x1
        \\  isb
        \\  mov x0, x19
        \\  mrs x1, cntpct_el0
        \\  bl tclos_main
        \\7:
        \\  wfe
        \\  b 7b
    );
    asm (vectors());
}

fn vectors() []const u8 {
    comptime {
        var s: []const u8 =
            \\.section .text.vectors, "ax"
            \\.balign 2048
            \\.globl tclos_vectors
            \\tclos_vectors:
            \\
        ;
        // Entry 5 is the IRQ of the running code: the probe of the Pi
        // saves the registers and returns (`pi/probe.zig`). A kernel with
        // no probe leaves the weak symbol undefined, so the linker makes
        // the branch go to the next instruction, and entry 5 is a fault.
        // The other entries are faults.
        s = s ++ ".weak tclos_irq_entry\n";
        for (0..16) |i| s = s ++ if (i == 5) ".balign 128\n  b tclos_irq_entry\n  mov x0, #5\n  b tclos_exc_entry\n" else std.fmt.comptimePrint(
            \\.balign 128
            \\  mov x0, #{d}
            \\  b tclos_exc_entry
            \\
        , .{i});
        return s ++
            \\tclos_exc_entry:
            \\  mrs x1, esr_el1
            \\  mrs x2, elr_el1
            \\  mrs x3, far_el1
            \\  b tclos_exception
            \\
        ;
    }
}

/// The names of the four groups of the vector table.
pub const groups = [4][]const u8{ "EL1 with SP_EL0", "EL1 with SP_EL1", "EL0 in AArch64", "EL0 in AArch32" };
/// The names of the four kinds of each group.
pub const kinds = [4][]const u8{ "synchronous", "IRQ", "FIQ", "SError" };
