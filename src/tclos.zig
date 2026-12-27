//! The Tcl OS (ztcl#2440): ztcl as the only program of a Raspberry Pi,
//! with no operating system. docs/dev/tclos-plan.md has the plan.
//!
//! The firmware loads `kernel8.img` at 0x80000 and starts it at
//! `_start` (`uk/a64/boot.zig`), which drops to EL1 and calls
//! `tclos_main`. `tclos_main` starts the board (`uk/pi/pi.zig`: the
//! UART, the MMU, the heap, and the timer),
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
const Interp = @import("interp/interp.zig").Interp;
const Capability = @import("caps.zig").Capability;
const pi = @import("uk/pi/pi.zig");
const uart = pi.uart;
const fb = pi.fb;
const printf = pi.printf;
const halt = pi.halt;

pub const panic = std.debug.FullPanic(pi.panic);

pub const std_options: std.Options = .{
    .logFn = pi.log,
    .page_size_min = 4096,
    .page_size_max = 4096,
};

pub const os = pi.os;

const script = @embedFile("tclos_script");

fn write(_: ?*anyopaque, bytes: []const u8) void {
    uart.write(bytes);
}

export fn tclos_main(first: u64, bss: u64) callconv(.c) noreturn {
    pi.stages.begin(first, bss);
    pi.qemu_exit = build_options.tclos_qemu_exit;
    pi.init("tclos: ztcl " ++ build_options.version ++ " on " ++ @tagName(pi.board.board) ++ "\n");
    if (build_options.tclos_boot_test) bootTest();
    const code = run();
    if (build_options.tclos_sd_test) sdTest();
    if (build_options.tclos_fb_test) fbTest();
    if (build_options.tclos_linux_test) linuxTest();
    halt(code);
}

/// The test of `-Dtclos-sd-test=true` (ztcl#2573): attaches the SD card,
/// reads one block, gives the host back to the Wi-Fi chip, and does this
/// three times, as each `wifi.withCard` does. It prints the CRC-32 of the
/// block for `tools/tclos/qemu-sd.tcl`. It writes nothing to the card.
fn sdTest() noreturn {
    var buf: [pi.sdcard.block_size]u8 = undefined;
    for (1..4) |round| {
        const ok = pi.sdcard.attach() and pi.sdcard.read(sd_test_block, &buf);
        if (!ok) {
            printf("tclos: sd round {d}: {s}\n", .{ round, pi.sdcard.lastError() });
            halt(73);
        }
        pi.sdcard.detach();
        if (!pi.sdio.resumeHost()) {
            printf("tclos: sd round {d}: {s}\n", .{ round, pi.sdio.err });
            halt(74);
        }
        printf("tclos: sd round {d}: block {d} crc32 {x:0>8}\n", .{ round, sd_test_block, std.hash.Crc32.hash(&buf) });
        @memset(&buf, 0);
    }
    halt(0);
}

/// The test of `-Dtclos-boot-test=true` (ztcl#2440): the start of an app
/// with each device of the board, in the order that the drivers ask for:
/// the state of the last boot and the store on the card, the USB port, the
/// GPU, the interpreter, the script, and the first screen. It writes the
/// time of each stage (`uk/pi/stages.zig`) after the first screen, and the
/// states of the devices. `tests/tclos/start.tcl` has the commands.
fn bootTest() noreturn {
    const mark = pi.stages.mark;
    pi.abboot.atStart();
    mark("card-state");
    pi.osstore.openAtBoot(pi.heap.allocator);
    mark("card-store");
    pi.usb.begin() catch {};
    mark("usb");
    pi.v3d.init();
    mark("gpu");
    const code = run();
    const f = fb.open(fb.default_width, fb.default_height) orelse {
        uart.write("tclos: no framebuffer\n");
        halt(72);
    };
    mark("framebuffer");
    drawBars(f);
    mark("draw");
    // An app polls the port in its loop.
    while (pi.usb.starting()) pi.usb.step();
    mark("usb-after");
    pi.stages.report(&uart.write, pi.timer.freq);
    var buf: [96]u8 = undefined;
    printf("tclos: {s}\n", .{pi.usb.status(&buf)});

    printf("tclos: card: {s}, store: {s}, {d} files\n", .{ pi.abboot.note, pi.osstore.status, if (pi.osstore.main) |*s| s.index.count() else 0 });
    printf("tclos: gpu: {s}\n", .{pi.v3d.status});
    printf("tclos: fb {d}x{d} {s} ready, code {d}\n", .{ f.width, f.height, @tagName(f.format), code });
    while (true) asm volatile ("wfe");
}

/// The block that `sdTest` reads: past the first MiB, so a wrong unit of
/// the address gives another block.
const sd_test_block = 2049;

/// The test of `-Dtclos-fb-test=true`: draws eight vertical bars on a
/// framebuffer of 800 by 480 pixels, prints a line on the UART, and
/// waits, so that `tools/tclos/qemu-fb.tcl` can take a picture of the
/// screen and compare it with the same bars.
fn fbTest() noreturn {
    const f = fb.open(fb.default_width, fb.default_height) orelse {
        uart.write("tclos: no framebuffer\n");
        halt(72);
    };
    drawBars(f);
    printf("tclos: fb {d}x{d} {s} ready\n", .{ f.width, f.height, @tagName(f.format) });
    while (true) asm volatile ("wfe");
}

/// Eight vertical bars.
fn drawBars(f: fb.Framebuffer) void {
    const bars = [8][3]u32{
        .{ 255, 255, 255 }, .{ 255, 255, 0 }, .{ 0, 255, 255 }, .{ 0, 255, 0 },
        .{ 255, 0, 255 },   .{ 255, 0, 0 },   .{ 0, 0, 255 },   .{ 0, 0, 0 },
    };
    for (0..f.height) |y| {
        const row: [*]u32 = @ptrFromInt(f.base + y * f.pitch);
        for (0..f.width) |x| {
            const c = bars[@min(7, x * 8 / f.width)];
            row[x] = switch (f.format) {
                .xrgb8888 => c[0] << 16 | c[1] << 8 | c[2],
                .xbgr8888 => c[2] << 16 | c[1] << 8 | c[0],
            };
        }
    }
}

/// The test of `-Dtclos-linux-test=true`: runs `tests/tclos/program.zig` on
/// core 2 one time for each test of the memory of `uk/pi/linux.zig`, and prints
/// a line for each. A test has the exit code of the program, a part of what it
/// says, and the most memory in MB.
fn linuxTest() noreturn {
    const program = @embedFile("tclos_program");
    const tests = [_]struct { []const u8, u8, []const u8, usize }{
        // First, while the free memory is one piece: the app of this test takes
        // most of it as one block.
        .{ "tight", 0, "linux: no memory", 28 },
        .{ "zeros", 0, "", 12 },
        .{ "remap", 0, "", 4 },
        .{ "file", 0, "", 4 },
        .{ "again", 0, "", 4 },
        .{ "most", 0, "linux: no memory", 128 },
        .{ "sparse", 0, "linux: no memory", 128 },
        .{ "wild", 255, "linux: the program stopped", 4 },
        .{ "write", 255, "linux: the program stopped", 4 },
    };
    const gpa = pi.heap.allocator;
    _ = pi.smp.start();
    const elf = gpa.dupe(u8, program) catch halt(1);
    const file = gpa.alloc(u8, 270_001) catch halt(1);
    for (file, 0..) |*b, i| b.* = @truncate(i *% 31 +% i / 256);
    const used = pi.heap.used;
    var bad: u32 = 0;
    for (tests) |t| {
        var job: pi.linux.Job = .{ .elf = elf, .args = &.{ "program", t[0], "bytes" }, .files = &.{.{ .name = "bytes", .data = file }} };
        // The app leaves 27.5 MB for the program in the test `tight`.
        const app: ?[]u8 = if (std.mem.eql(u8, t[0], "tight")) gpa.alloc(u8, pi.heap.left() - pi.linux.for_the_app - (55 << 19)) catch halt(1) else null;
        pi.linux.start(&job) catch halt(1);
        while (!job.done()) asm volatile ("wfe");
        if (app) |b| gpa.free(b);
        const said = job.said.items;
        const ok = job.code == t[1] and std.mem.startsWith(u8, said, t[2]) and (t[2].len > 0 or said.len == 0) and job.most <= t[3] << 20;
        printf("tclos: linux {s}: {s}\n", .{ t[0], if (ok) "ok" else "FAIL" });
        if (!ok) printf("  code {d}, {d} KB: {s}\n", .{ job.code, job.most >> 10, said[0..@min(said.len, 300)] });
        job.free();
        // The heap has all of the memory again, and the file is as before.
        const back = pi.heap.used == used and for (file, 0..) |b, i| {
            if (b != @as(u8, @truncate(i *% 31 +% i / 256))) break false;
        } else true;
        if (!back) printf("tclos: linux {s}: FAIL: the memory of TclOS changed\n", .{t[0]});
        if (!ok or !back) bad += 1;
    }
    halt(bad);
}

/// Runs the script. Gives 0, or 1 after an error.
fn run() u32 {
    var it: Interp = undefined;
    it.init(pi.heap.allocator) catch {
        uart.write("tclos: no memory for the interpreter\n");
        return 1;
    };
    it.output = .{ .write = write };
    it.hosts.clock = pi.timer.clock;
    it.hosts.event = pi.timer.event;
    // The bytes of `ztcl::crypto random` come from the hardware RNG.
    it.hosts.random = .{ .fill = pi.rng.hostFill };
    it.allow(@backingInt(Capability.clock) | @backingInt(Capability.event) | @backingInt(Capability.random)) catch {
        uart.write("tclos: no memory for the capabilities\n");
        return 1;
    };
    pi.stages.mark("interpreter");
    defer pi.stages.mark("script");
    _ = it.eval(script) catch |e| {
        const msg = if (e == error.TclError) it.str(it.result) catch "out of memory" else @errorName(e);
        printf("tclos: error: {s}\n", .{msg});
        return 1;
    };
    return 0;
}
