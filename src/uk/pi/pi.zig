//! The board layer of the Raspberry Pi for an image with no operating
//! system (ztcl#2440): the Tcl OS of `src/tclos.zig`, and an embedder
//! such as the image of ztk, which imports it as `ztcl.pi`.
//!
//! `init` turns on the UART and the MMU, gives the RAM above the image
//! to the heap of the unikernel (`uk/heap.zig`, ztcl#471) up to the end
//! that the firmware gives, and starts the generic timer. The start code
//! of `uk/a64/boot.zig` calls `tclos_main`, which the root of the image
//! exports. The root also takes `panic`, `log`, and `os` from here:
//!
//!     pub const panic = std.debug.FullPanic(pi.panic);
//!     pub const std_options: std.Options = .{ .logFn = pi.log, .page_size_min = 4096, .page_size_max = 4096 };
//!     pub const os = pi.os;
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
pub const board = @import("board.zig");
pub const uart = @import("pl011.zig");
pub const mailbox = @import("mailbox.zig");
pub const fb = @import("fb.zig");
pub const v3d = @import("v3d.zig");
pub const v3d7 = @import("v3d7.zig");
pub const qpu = @import("../../qpu/enc.zig");
pub const smp = @import("smp.zig");
pub const linux = @import("linux.zig");
pub const pool = @import("../pool.zig");
pub const sdio = @import("sdio.zig");
pub const wifi = @import("wifi.zig");
pub const pwm = @import("pwm.zig");
pub const chain = @import("chain.zig");
pub const abboot = @import("abboot.zig");
pub const rng = @import("rng.zig");
pub const tcp = @import("tcp.zig");
pub const netfd = @import("netfd.zig");
pub const osstore = @import("osstore.zig");
pub const usb = @import("usb.zig");
pub const wifiset = @import("wifiset.zig");
pub const cursor = @import("cursor.zig");
pub const files = @import("files.zig");
pub const store = @import("store.zig");
pub const sdcard = @import("sdcard.zig");
pub const bootfile = @import("bootfile.zig");
pub const watchdog = @import("watchdog.zig");
pub const probe = @import("probe.zig");
pub const mmu = @import("../a64/mmu.zig");
pub const timer = @import("../a64/timer.zig");
pub const boot = @import("../a64/boot.zig");
pub const heap = @import("../heap.zig");
pub const stages = @import("stages.zig");

pub const class = @import("../class.zig");

/// The drivers of the board, one for each class. The build stops when a
/// driver lacks a function of its class (`class.zig`).
pub const drivers = struct {
    pub const console = uart;
    pub const display = fb;
    pub const net = wifi;
    pub const servo = pwm;
    pub const dog = watchdog;
};

comptime {
    _ = boot;
    class.check(.console, drivers.console);
    class.check(.display, drivers.display);
    class.check(.net, drivers.net);
    class.check(.servo, drivers.servo);
    class.check(.watchdog, drivers.dog);
}

/// `std.heap.page_allocator` of the image: the board has no pages of an
/// operating system, so the root sets `os` to this.
pub const os = struct {
    pub const heap = struct {
        pub const page_allocator = @import("../heap.zig").allocator;
    };
};

extern const __image_end: u8;

pub fn printf(comptime fmt: []const u8, args: anytype) void {
    var buf: [512]u8 = undefined;
    uart.write(std.fmt.bufPrint(&buf, fmt, args) catch &buf);
}

pub fn log(comptime level: std.log.Level, comptime scope: @EnumLiteral(), comptime fmt: []const u8, args: anytype) void {
    _ = scope;
    printf("[" ++ @tagName(level) ++ "] " ++ fmt ++ "\n", args);
}

pub fn panic(msg: []const u8, ra: ?usize) noreturn {
    uart.direct();
    printf("tclos: panic: {s} at 0x{x}\n", .{ msg, ra orelse @returnAddress() });
    halt(70);
}

/// With true, `halt` ends QEMU with the semihosting call SYS_EXIT (Arm,
/// "Semihosting for AArch32 and AArch64"), for the tests. The board
/// has no semihosting, so an image for the board keeps it false.
pub var qemu_exit = false;

/// The clock of the ARM after `init`, in Hz, or 0 when the firmware gave none.
pub var arm_hz: u32 = 0;

/// Stops the core. With `qemu_exit`, ends QEMU with the exit code.
pub fn halt(code: u32) noreturn {
    if (qemu_exit) {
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

// The Pi 5 has its own (`pi5/pi5.zig`), and uses the IP code of this folder.
comptime {
    if (@import("builtin").cpu.model != &std.Target.aarch64.cpu.cortex_a76) @export(&tclos_exception, .{ .name = "tclos_exception" });
}

pub fn tclos_exception(index: u64, esr: u64, elr: u64, far: u64) callconv(.c) noreturn {
    uart.direct();
    printf("tclos: {s} exception from {s}: ESR 0x{x} ELR 0x{x} FAR 0x{x}\n", .{ boot.kinds[index & 3], boot.groups[(index >> 2) & 3], esr, elr, far });
    halt(71);
}

/// Starts the board: the UART with `banner`, the MMU, the heap, and the
/// timer.
pub fn init(banner: []const u8) void {
    uart.init();
    uart.write(banner);
    stages.mark("uart");
    mmu.enable(board.peri_base, board.local_base);
    stages.mark("mmu");
    // The firmware gives the end of the RAM of the ARM. Without an
    // answer, the end of the board table holds.
    var end: usize = board.ram_end;
    if (mailbox.armMemory()) |m| {
        if (m.base == 0 and m.size > @intFromPtr(&__image_end)) end = m.size;
    }
    // The top of the RAM takes a new kernel image from the host
    // (`net.kernel_buf`, `chain`).
    const kres: usize = 48 * 1024 * 1024;
    const zres: usize = 24 * 1024 * 1024;
    wifi.net.kernel_buf = @as([*]u8, @ptrFromInt(end - kres))[0..kres];
    wifi.net.zip_buf = @as([*]u8, @ptrFromInt(end - kres - zres))[0..zres];
    // The sockets of ztcl go to the TCP of the board.
    netfd.install();
    heap.init(@intFromPtr(&__image_end), end - kres - zres);
    timer.init();
    watchdog.handOver();
    board.routeTimer();
    stages.mark("memory");
    arm_hz = mailbox.armClockMax();
    stages.mark("clock");
}
