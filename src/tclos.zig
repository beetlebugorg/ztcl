//! The Tcl OS (ztcl#2440): ztcl as the only program of a Raspberry Pi,
//! with no operating system. docs/dev/tclos-plan.md has the plan.
//!
//! The firmware loads `kernel8.img` at 0x80000 and starts it at
//! `_start` (`uk/a64/boot.zig`), which drops to EL1 and calls
//! `tclos_main`. `tclos_main` turns on the UART (`uk/pi/pl011.zig`) and
//! the MMU (`uk/a64/mmu.zig`), gives the RAM above the image to the heap
//! of the unikernel (`uk/heap.zig`, ztcl#471),
//! and runs the script that the build put in the image. `puts` writes to
//! the UART.
//!
//! The heap ends at the end of the RAM of the ARM, from the mailbox of
//! the firmware (`uk/pi/mailbox.zig`). The generic timer
//! (`uk/a64/timer.zig`) gives `clock` and the event loop (`after`,
//! `vwait`, `update`), and these two capabilities are on. No other
//! capability is on.
//! After the script, the core waits in a WFE loop. With
//! `-Dtclos-qemu-exit=true`, it ends QEMU with the semihosting call
//! SYS_EXIT (Arm, "Semihosting for AArch32 and AArch64"), for the tests.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const build_options = @import("build_options");
const Interp = @import("interp.zig").Interp;
const board = @import("uk/pi/board.zig");
const uart = @import("uk/pi/pl011.zig");
const mmu = @import("uk/a64/mmu.zig");
const boot = @import("uk/a64/boot.zig");
const timer = @import("uk/a64/timer.zig");
const mailbox = @import("uk/pi/mailbox.zig");
const Capability = @import("caps.zig").Capability;
const heap = @import("uk/heap.zig");

pub const panic = std.debug.FullPanic(panicFn);

pub const std_options: std.Options = .{
    .logFn = log,
    .page_size_min = 4096,
    .page_size_max = 4096,
};

comptime {
    _ = boot;
}

/// `std.heap.page_allocator` is the heap of the image: the board has no
/// pages of an operating system.
pub const os = struct {
    pub const heap = struct {
        pub const page_allocator = @import("uk/heap.zig").allocator;
    };
};

const script = @embedFile("tclos_script");

extern const __image_end: u8;

fn printf(comptime fmt: []const u8, args: anytype) void {
    var buf: [512]u8 = undefined;
    uart.write(std.fmt.bufPrint(&buf, fmt, args) catch &buf);
}

fn log(comptime level: std.log.Level, comptime scope: @EnumLiteral(), comptime fmt: []const u8, args: anytype) void {
    _ = scope;
    printf("[" ++ @tagName(level) ++ "] " ++ fmt ++ "\n", args);
}

fn panicFn(msg: []const u8, ra: ?usize) noreturn {
    printf("tclos: panic: {s} at 0x{x}\n", .{ msg, ra orelse @returnAddress() });
    halt(70);
}

/// Stops the core. In a test build, ends QEMU with the exit code.
fn halt(code: u32) noreturn {
    if (build_options.tclos_qemu_exit) {
        // SYS_EXIT (0x18) with ADP_Stopped_ApplicationExit (0x20026).
        const block = [2]u64{ 0x20026, code };
        asm volatile ("hlt #0xf000"
            :
            : [op] "{w0}" (@as(u32, 0x18)),
              [arg] "{x1}" (&block),
            : .{ .memory = true });
    }
    while (true) asm volatile ("wfe");
}

export fn tclos_exception(index: u64, esr: u64, elr: u64, far: u64) callconv(.c) noreturn {
    printf("tclos: {s} exception from {s}: ESR 0x{x} ELR 0x{x} FAR 0x{x}\n", .{ boot.kinds[index & 3], boot.groups[(index >> 2) & 3], esr, elr, far });
    halt(71);
}

fn write(_: ?*anyopaque, bytes: []const u8) void {
    uart.write(bytes);
}

export fn tclos_main() callconv(.c) noreturn {
    uart.init();
    uart.write("tclos: ztcl " ++ build_options.version ++ " on " ++ @tagName(board.board) ++ "\n");
    mmu.enable(board.peri_base, board.local_base);
    // The firmware gives the end of the RAM of the ARM. Without an
    // answer, the end of the board table holds.
    var end: usize = board.ram_end;
    if (mailbox.armMemory()) |m| {
        if (m.base == 0 and m.size > @intFromPtr(&__image_end)) end = m.size;
    }
    heap.init(@intFromPtr(&__image_end), end);
    timer.init();
    board.routeTimer();
    halt(run());
}

/// Runs the script. Gives 0, or 1 after an error.
fn run() u32 {
    var it: Interp = undefined;
    it.init(heap.allocator) catch {
        uart.write("tclos: no memory for the interpreter\n");
        return 1;
    };
    it.output = .{ .write = write };
    it.hosts.clock = timer.clock;
    it.hosts.event = timer.event;
    it.allow(@backingInt(Capability.clock) | @backingInt(Capability.event)) catch {
        uart.write("tclos: no memory for the capabilities\n");
        return 1;
    };
    _ = it.eval(script) catch |e| {
        const msg = if (e == error.TclError) it.str(it.result) catch "out of memory" else @errorName(e);
        printf("tclos: error: {s}\n", .{msg});
        return 1;
    };
    return 0;
}
