//! `ztcl firmware`: uploads a HEX file to a board through the STK500v2
//! bootloader of the Arduino Mega and the boards made from it, such as
//! the CR-10 V3, with no avrdude (src/avr/stk500v2.zig).
//!
//! In the folder of a firmware project with no FILE, it builds the
//! project first (`ztcl build`) and uploads build/NAME.hex to the board
//! of the project. It opens the serial port raw at the baud rate of the
//! bootloader, drops DTR and raises it again to reset the board, signs
//! on, checks the signature against the chip of the board, writes the
//! pages, reads them back, and leaves the bootloader, which starts the
//! program. `-read FILE` saves the flash of the board as a HEX file.
//! With no `-port`, it takes the one serial port of a USB adapter in
//! /dev (ttyUSB*, ttyACM*).
//!
//! The serial code is for Linux; another system gets an error.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const tcl = @import("ztcl");
const avr = tcl.avr;
const stk = avr.stk500v2;
const runcmd = tcl.runcmd;

pub const usage =
    \\usage: ztcl firmware ?FILE.hex? ?-board NAME? ?-port DEVICE? ?-baud N?
    \\       ztcl firmware -read FILE.hex ?-board NAME? ?-port DEVICE?
    \\
    \\Uploads FILE.hex to the board through its STK500v2 bootloader, then
    \\reads it back to check it. With no FILE in the folder of a firmware
    \\project, it builds the project and uploads build/NAME.hex. -read
    \\saves the flash of the board. The default port is the one serial
    \\port of /dev/ttyUSB* and /dev/ttyACM*; the default board is the
    \\board of the project, else mega2560; the default baud is 115200.
    \\
;

const is_linux = builtin.os.tag == .linux;

pub fn run(io: Io, a: std.mem.Allocator, args: []const [:0]const u8, out: *Io.Writer) !u8 {
    var file: ?[]const u8 = null;
    var board: ?*const avr.board.Board = null;
    var port: ?[]const u8 = null;
    var save: ?[]const u8 = null;
    var baud: u32 = 115200;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        const has = i + 1 < args.len;
        if ((std.mem.eql(u8, arg, "-h") or std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "help"))) {
            try out.writeAll(usage);
            return 0;
        } else if (std.mem.eql(u8, arg, "-board") and has) {
            i += 1;
            board = avr.board.find(args[i]) orelse {
                try out.print("ztcl firmware: no board {s}: see ztcl avr boards\n", .{args[i]});
                return 2;
            };
        } else if (std.mem.eql(u8, arg, "-port") and has) {
            i += 1;
            port = args[i];
        } else if (std.mem.eql(u8, arg, "-read") and has) {
            i += 1;
            save = args[i];
        } else if (std.mem.eql(u8, arg, "-baud") and has) {
            i += 1;
            baud = std.fmt.parseInt(u32, args[i], 10) catch 0;
            if (speedOf(baud) == null) {
                try out.print("ztcl firmware: -baud must be 57600, 115200, or 230400\n", .{});
                return 2;
            }
        } else if (arg.len > 0 and arg[0] == '-' or file != null) {
            try out.writeAll(usage);
            return 2;
        } else file = arg;
    }
    if (!is_linux) {
        try out.writeAll("ztcl firmware: the serial port works only on Linux for now\n");
        return 1;
    }

    // The project of this folder: build it, then upload its HEX file.
    if (file == null and save == null) {
        const cwd = Io.Dir.cwd();
        _ = cwd.access(io, runcmd.file_name, .{}) catch {
            try out.writeAll("ztcl firmware: no FILE.hex, and no ztcl.project in this folder\n");
            return 2;
        };
        const proj = try runcmd.readProject(io, a, cwd, "ztcl firmware", out) orelse return 1;
        if (proj.kind != .firmware) {
            try out.writeAll("ztcl firmware: the project of this folder is not of kind firmware\n");
            return 2;
        }
        const b = avr.board.find(proj.board.?) orelse {
            try out.print("ztcl firmware: no board {s}: see ztcl avr boards\n", .{proj.board.?});
            return 1;
        };
        if (board == null) board = b;
        cwd.createDirPath(io, "build") catch {};
        const dest = try std.fmt.allocPrint(a, "build/{s}.hex", .{proj.name.?});
        if (try @import("avr.zig").buildHex(io, a, b, proj.main.?, dest, false, out) != 0) return 1;
        file = dest;
    }
    const b = board orelse &avr.board.mega2560;

    // The image, before the port: an error in the file needs no board.
    const size = b.mcu.flash_words * 2;
    var image: []u8 = &.{};
    if (file) |f| {
        const text = Io.Dir.cwd().readFileAlloc(io, f, a, .limited(16 << 20)) catch |e| {
            try out.print("ztcl firmware: cannot read {s}: {s}\n", .{ f, @errorName(e) });
            return 1;
        };
        const flash = try a.alloc(u8, size);
        @memset(flash, 0xff);
        const end = avr.hex.read(text, flash) catch |e| {
            try out.print("ztcl firmware: {s}: bad HEX file: {s}\n", .{ f, @errorName(e) });
            return 1;
        };
        image = flash[0..end];
    }

    const dev = port orelse (try findPort(io, a, out)) orelse return 1;
    var ser = Serial.open(a, dev, baud) catch |e| {
        try out.print("ztcl firmware: cannot open {s}: {s}\n", .{ dev, @errorName(e) });
        return 1;
    };
    defer ser.close();
    ser.reset();

    var p: stk.Prog = .{ .link = ser.link() };
    // The bootloader waits about a second after the reset; try a few
    // times while it starts.
    const name = blk: {
        var tries: u32 = 0;
        while (true) : (tries += 1) {
            p.timeout = 300;
            if (p.signOn()) |n| break :blk n else |e| if (tries == 8) {
                try out.print("ztcl firmware: no answer from the bootloader on {s} ({s}): is the board on, and is it the port of the board?\n", .{ dev, @errorName(e) });
                return 1;
            }
        }
    };
    p.timeout = 1000;
    try out.print("{s}: bootloader {s}\n", .{ dev, name });
    try p.enter();
    const sig = try p.signature();
    if (!std.mem.eql(u8, &sig, &b.mcu.sig)) {
        try out.print("ztcl firmware: the chip has the signature {x:0>2} {x:0>2} {x:0>2}, not the one of {s} ({s}): use -board\n", .{ sig[0], sig[1], sig[2], b.mcu.name, b.name });
        p.leave() catch {};
        return 1;
    }
    progress_out = out;
    defer progress_out = null;

    if (save) |dest| {
        const flash = try a.alloc(u8, size);
        try out.print("reading {d} bytes\n", .{size});
        try p.readFlash(flash, b.mcu.page, &progress);
        try p.leave();
        var end = flash.len;
        while (end > 0 and flash[end - 1] == 0xff) end -= 1;
        var w: Io.Writer.Allocating = .init(a);
        try avr.hex.write(&w.writer, flash[0..end]);
        Io.Dir.cwd().writeFile(io, .{ .sub_path = dest, .data = w.written() }) catch |e| {
            try out.print("ztcl firmware: cannot write {s}: {s}\n", .{ dest, @errorName(e) });
            return 1;
        };
        try out.print("{s}: {d} bytes of the flash\n", .{ dest, end });
        return 0;
    }

    try out.print("writing {d} bytes\n", .{image.len});
    try p.writeFlash(image, b.mcu.page, &progress);
    const back = try a.alloc(u8, image.len);
    try out.writeAll("checking\n");
    try p.readFlash(back, b.mcu.page, &progress);
    try p.leave();
    if (std.mem.indexOfDiff(u8, image, back)) |at| {
        try out.print("ztcl firmware: the flash differs at 0x{x}: wrote {x:0>2}, read {x:0>2}\n", .{ at, image[at], back[at] });
        return 1;
    }
    try out.print("{s}: {d} bytes written and checked; the program runs\n", .{ file.?, image.len });
    return 0;
}

var progress_out: ?*Io.Writer = null;
var progress_step: usize = 0;

/// A line at each quarter.
fn progress(done: usize, all: usize) void {
    const w = progress_out orelse return;
    const q = done * 4 / @max(all, 1);
    if (done == all or q != progress_step) {
        w.print("  {d}%\n", .{done * 100 / @max(all, 1)}) catch {};
        w.flush() catch {};
    }
    progress_step = if (done == all) 0 else q;
}

/// The one serial port of a USB adapter, or an error that lists them.
fn findPort(io: Io, a: std.mem.Allocator, out: *Io.Writer) !?[]const u8 {
    var found: std.ArrayList([]const u8) = .empty;
    if (Io.Dir.cwd().openDir(io, "/dev", .{ .iterate = true })) |d| {
        var dir = d;
        defer dir.close(io);
        var it = dir.iterate();
        while (try it.next(io)) |e| {
            if (std.mem.startsWith(u8, e.name, "ttyUSB") or std.mem.startsWith(u8, e.name, "ttyACM"))
                try found.append(a, try std.fmt.allocPrint(a, "/dev/{s}", .{e.name}));
        }
    } else |_| {}
    if (found.items.len == 1) return found.items[0];
    if (found.items.len == 0) {
        try out.writeAll("ztcl firmware: no serial port in /dev (ttyUSB*, ttyACM*): is the board on USB? Name it with -port\n");
    } else {
        try out.writeAll("ztcl firmware: more than one serial port; name one with -port:");
        for (found.items) |f| try out.print(" {s}", .{f});
        try out.writeAll("\n");
    }
    return null;
}

fn speedOf(baud: u32) ?u32 {
    // The CBAUD bits of Linux.
    return switch (baud) {
        57600 => 0o010001,
        115200 => 0o010002,
        230400 => 0o010003,
        else => null,
    };
}

const Serial = struct {
    fd: i32,

    const linux = std.os.linux;

    fn open(a: std.mem.Allocator, path: []const u8, baud: u32) !Serial {
        const z = try a.dupeSentinel(u8, path, 0);
        const r = linux.open(z, .{ .ACCMODE = .RDWR, .NOCTTY = true, .CLOEXEC = true }, 0);
        if (linux.errno(r) != .SUCCESS) return switch (linux.errno(r)) {
            .NOENT => error.NoSuchPort,
            .ACCES, .PERM => error.AccessDenied,
            .BUSY => error.PortBusy,
            else => error.CannotOpen,
        };
        const fd: i32 = @intCast(r);
        errdefer _ = linux.close(fd);
        const term = tcl.shell_term;
        var t = try term.getAttr(fd);
        t.iflag = .{};
        t.oflag = .{};
        t.lflag = .{};
        t.cflag = .{ .CSIZE = .CS8, .CREAD = true, .CLOCAL = true, .HUPCL = true };
        const cbaud: u32 = 0o010017;
        const bits: u32 = @bitCast(t.cflag);
        t.cflag = @bitCast((bits & ~cbaud) | speedOf(baud).?);
        t.cc[@backingInt(linux.V.MIN)] = 0;
        t.cc[@backingInt(linux.V.TIME)] = 0;
        try term.setAttr(fd, t);
        return .{ .fd = fd };
    }

    fn close(s: *Serial) void {
        _ = linux.close(s.fd);
    }

    fn sleep(ms: u32) void {
        var ts: linux.timespec = .{ .sec = ms / 1000, .nsec = @as(isize, ms % 1000) * std.time.ns_per_ms };
        _ = linux.nanosleep(&ts, null);
    }

    /// Drops DTR and RTS, then raises them: the edge resets the board.
    fn reset(s: *Serial) void {
        // TIOCM_DTR and TIOCM_RTS.
        var bits: c_int = 0x002 | 0x004;
        _ = linux.ioctl(s.fd, linux.T.IOCMBIC, @intFromPtr(&bits));
        sleep(100);
        _ = linux.ioctl(s.fd, linux.T.IOCMBIS, @intFromPtr(&bits));
        sleep(50);
        // Drop what came in before the reset.
        _ = linux.ioctl(s.fd, linux.T.CFLSH, 2);
    }

    fn link(s: *Serial) stk.Link {
        return .{ .ctx = s, .readFn = read, .writeFn = write };
    }

    fn read(ctx: *anyopaque, buf: []u8, ms: u32) stk.Error!usize {
        const s: *Serial = @ptrCast(@alignCast(ctx));
        var p = [_]linux.pollfd{.{ .fd = s.fd, .events = linux.POLL.IN, .revents = 0 }};
        const n = linux.poll(&p, 1, @intCast(ms));
        if (linux.errno(n) != .SUCCESS) return error.Io;
        if (n == 0) return 0;
        const r = linux.read(s.fd, buf.ptr, buf.len);
        if (linux.errno(r) != .SUCCESS) return error.Io;
        return r;
    }

    fn write(ctx: *anyopaque, bytes: []const u8) stk.Error!void {
        const s: *Serial = @ptrCast(@alignCast(ctx));
        var at: usize = 0;
        while (at < bytes.len) {
            const r = linux.write(s.fd, bytes[at..].ptr, bytes.len - at);
            if (linux.errno(r) != .SUCCESS) return error.Io;
            at += r;
        }
    }
};
