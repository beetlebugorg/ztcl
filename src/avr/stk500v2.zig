//! The STK500 version 2 protocol of the bootloader of the Arduino Mega
//! and of the boards made from it, such as the CR-10 V3, for
//! `ztcl firmware`: sign on, read the signature, write and read the
//! flash.
//!
//! A message is the byte 0x1b, a sequence number, the size of the body
//! in 2 bytes (high first), the byte 0x0e, the body, and a checksum: the
//! xor of each byte before it. The answer has the same frame, the same
//! sequence number, and the command again as its first byte, then a
//! status: 0x00 is OK. `LOAD_ADDRESS` takes a word address, high byte
//! first; bit 31 asks the bootloader to load the extended address byte,
//! for the flash past 128 KB. `PROGRAM_FLASH_ISP` writes one page of the
//! address, and the address moves on by the page. `READ_FLASH_ISP` reads
//! from the address in the same way.
//!
//! `Link` is the serial port, as a read with a timeout and a write, so a
//! test runs the protocol against `FakeBoot`, a bootloader in memory.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

pub const cmd = struct {
    pub const sign_on = 0x01;
    pub const load_address = 0x06;
    pub const enter_progmode = 0x10;
    pub const leave_progmode = 0x11;
    pub const program_flash = 0x13;
    pub const read_flash = 0x14;
    pub const read_signature = 0x1b;
};

pub const Error = error{ Timeout, BadFrame, BadAnswer, Failed, Io };

/// The serial port: `read` waits at most `ms` for at least one byte and
/// gives the count, 0 at the timeout.
pub const Link = struct {
    ctx: *anyopaque,
    readFn: *const fn (ctx: *anyopaque, buf: []u8, ms: u32) Error!usize,
    writeFn: *const fn (ctx: *anyopaque, bytes: []const u8) Error!void,
};

pub const Prog = struct {
    link: Link,
    seq: u8 = 1,
    /// The milliseconds to wait for an answer.
    timeout: u32 = 1000,
    buf: [512]u8 = undefined,

    /// Sends `body` and gives the body of the answer, in `p.buf`.
    pub fn call(p: *Prog, body: []const u8) Error![]const u8 {
        var frame: [300]u8 = undefined;
        if (body.len + 6 > frame.len) return error.BadFrame;
        frame[0] = 0x1b;
        frame[1] = p.seq;
        frame[2] = @intCast(body.len >> 8);
        frame[3] = @truncate(body.len);
        frame[4] = 0x0e;
        @memcpy(frame[5..][0..body.len], body);
        var sum: u8 = 0;
        for (frame[0 .. 5 + body.len]) |b| sum ^= b;
        frame[5 + body.len] = sum;
        try p.link.writeFn(p.link.ctx, frame[0 .. 6 + body.len]);
        const answer = try p.receive();
        p.seq +%= 1;
        if (answer.len < 2 or answer[0] != body[0]) return error.BadAnswer;
        if (answer[1] != 0) return error.Failed;
        return answer;
    }

    fn byte(p: *Prog) Error!u8 {
        var b: [1]u8 = undefined;
        if (try p.link.readFn(p.link.ctx, &b, p.timeout) == 0) return error.Timeout;
        return b[0];
    }

    fn receive(p: *Prog) Error![]const u8 {
        // Skip to the start of a frame with our sequence number.
        while (true) {
            if (try p.byte() != 0x1b) continue;
            if (try p.byte() == p.seq) break;
        }
        const hi = try p.byte();
        const lo = try p.byte();
        const size = @as(usize, hi) << 8 | lo;
        if (try p.byte() != 0x0e or size > p.buf.len) return error.BadFrame;
        var sum: u8 = 0x1b ^ p.seq ^ hi ^ lo ^ 0x0e;
        for (p.buf[0..size]) |*b| {
            b.* = try p.byte();
            sum ^= b.*;
        }
        if (try p.byte() != sum) return error.BadFrame;
        return p.buf[0..size];
    }

    /// Signs on; gives the name of the programmer, such as "AVRISP_2".
    pub fn signOn(p: *Prog) Error![]const u8 {
        const a = try p.call(&.{cmd.sign_on});
        if (a.len < 3 or a.len < 3 + a[2]) return error.BadAnswer;
        return a[3..][0..a[2]];
    }

    pub fn enter(p: *Prog) Error!void {
        // The values of avrdude for the ATmega2560; the bootloader reads
        // none of them.
        _ = try p.call(&.{ cmd.enter_progmode, 0xc8, 0x64, 0x19, 0x20, 0x00, 0x53, 0x03, 0xac, 0x53, 0x00, 0x00 });
    }

    pub fn leave(p: *Prog) Error!void {
        _ = try p.call(&.{ cmd.leave_progmode, 0x01, 0x01 });
    }

    /// The 3 bytes of the signature, such as 1e 98 01 for the ATmega2560.
    pub fn signature(p: *Prog) Error![3]u8 {
        var sig: [3]u8 = undefined;
        for (&sig, 0..) |*s, i| {
            const a = try p.call(&.{ cmd.read_signature, 0x04, 0x30, 0x00, @intCast(i), 0x00 });
            if (a.len < 3) return error.BadAnswer;
            s.* = a[2];
        }
        return sig;
    }

    fn load(p: *Prog, byte_addr: u32) Error!void {
        const w = byte_addr / 2;
        // Bit 31: load the extended address too, past 128 KB.
        const v = w | (if (byte_addr >= 0x20000) @as(u32, 0x8000_0000) else 0);
        _ = try p.call(&.{ cmd.load_address, @truncate(v >> 24), @truncate(v >> 16), @truncate(v >> 8), @truncate(v) });
    }

    /// Writes `image` from address 0, a page at a time. Pages of 0xff
    /// only are left out, as they are after the erase of the bootloader.
    /// `progress` gets the bytes done.
    pub fn writeFlash(p: *Prog, image: []const u8, page: u16, progress: ?*const fn (done: usize, all: usize) void) Error!void {
        var at: usize = 0;
        while (at < image.len) : (at += page) {
            const end = @min(at + page, image.len);
            var data: [256]u8 = @splat(0xff);
            @memcpy(data[0 .. end - at], image[at..end]);
            if (std.mem.allEqual(u8, data[0..page], 0xff)) continue;
            try p.load(@intCast(at));
            var body: [10 + 256]u8 = undefined;
            body[0..10].* = .{ cmd.program_flash, @intCast(page >> 8), @truncate(page), 0xc1, 0x0a, 0x40, 0x4c, 0x20, 0x00, 0x00 };
            @memcpy(body[10..][0..page], data[0..page]);
            _ = try p.call(body[0 .. 10 + page]);
            if (progress) |f| f(end, image.len);
        }
    }

    /// Reads `out.len` bytes of the flash from address 0.
    pub fn readFlash(p: *Prog, out: []u8, page: u16, progress: ?*const fn (done: usize, all: usize) void) Error!void {
        var at: usize = 0;
        while (at < out.len) : (at += page) {
            const n: u16 = @intCast(@min(page, out.len - at));
            try p.load(@intCast(at));
            const a = try p.call(&.{ cmd.read_flash, @intCast(n >> 8), @truncate(n), 0x20 });
            // The answer: the command, OK, the bytes, then OK again.
            if (a.len < 2 + n) return error.BadAnswer;
            @memcpy(out[at..][0..n], a[2..][0..n]);
            if (progress) |f| f(at + n, out.len);
        }
    }
};

/// A bootloader in memory, for the tests: it answers each frame that the
/// host writes, with a flash of its own.
pub const FakeBoot = struct {
    flash: []u8,
    sig: [3]u8 = .{ 0x1e, 0x98, 0x01 },
    addr: u32 = 0,
    out: std.ArrayList(u8) = .empty,
    out_at: usize = 0,
    gpa: std.mem.Allocator,

    pub fn link(f: *FakeBoot) Link {
        return .{ .ctx = f, .readFn = read, .writeFn = write };
    }

    fn read(ctx: *anyopaque, buf: []u8, _: u32) Error!usize {
        const f: *FakeBoot = @ptrCast(@alignCast(ctx));
        const n = @min(buf.len, f.out.items.len - f.out_at);
        @memcpy(buf[0..n], f.out.items[f.out_at..][0..n]);
        f.out_at += n;
        return n;
    }

    fn write(ctx: *anyopaque, bytes: []const u8) Error!void {
        const f: *FakeBoot = @ptrCast(@alignCast(ctx));
        if (bytes.len < 6 or bytes[0] != 0x1b or bytes[4] != 0x0e) return error.BadFrame;
        const body = bytes[5 .. bytes.len - 1];
        var ans: std.ArrayList(u8) = .empty;
        defer ans.deinit(f.gpa);
        const add = struct {
            fn s(g: std.mem.Allocator, l: *std.ArrayList(u8), x: []const u8) Error!void {
                l.appendSlice(g, x) catch return error.Io;
            }
        }.s;
        switch (body[0]) {
            cmd.sign_on => try add(f.gpa, &ans, &.{ cmd.sign_on, 0, 8, 'A', 'V', 'R', 'I', 'S', 'P', '_', '2' }),
            cmd.enter_progmode, cmd.leave_progmode => try add(f.gpa, &ans, &.{ body[0], 0 }),
            cmd.read_signature => try add(f.gpa, &ans, &.{ body[0], 0, f.sig[body[4]], 0 }),
            cmd.load_address => {
                const v = std.mem.readInt(u32, body[1..5], .big);
                f.addr = (v & 0x7fff_ffff) * 2;
                try add(f.gpa, &ans, &.{ body[0], 0 });
            },
            cmd.program_flash => {
                const n = std.mem.readInt(u16, body[1..3], .big);
                @memcpy(f.flash[f.addr..][0..n], body[10..][0..n]);
                f.addr += n;
                try add(f.gpa, &ans, &.{ body[0], 0 });
            },
            cmd.read_flash => {
                const n = std.mem.readInt(u16, body[1..3], .big);
                try add(f.gpa, &ans, &.{ body[0], 0 });
                try add(f.gpa, &ans, f.flash[f.addr..][0..n]);
                try add(f.gpa, &ans, &.{0});
                f.addr += n;
            },
            else => try add(f.gpa, &ans, &.{ body[0], 0xc0 }),
        }
        // The frame of the answer.
        const start = f.out.items.len;
        const sz = ans.items.len;
        try add(f.gpa, &f.out, &.{ 0x1b, bytes[1], @intCast(sz >> 8), @truncate(sz), 0x0e });
        try add(f.gpa, &f.out, ans.items);
        var sum: u8 = 0;
        for (f.out.items[start..]) |b| sum ^= b;
        try add(f.gpa, &f.out, &.{sum});
    }
};

test "write and read the flash of a fake bootloader, past 128 KB" {
    const gpa = std.testing.allocator;
    const flash = try gpa.alloc(u8, 256 * 1024);
    defer gpa.free(flash);
    @memset(flash, 0xff);
    var boot: FakeBoot = .{ .flash = flash, .gpa = gpa };
    defer boot.out.deinit(gpa);
    var p: Prog = .{ .link = boot.link() };
    try std.testing.expectEqualStrings("AVRISP_2", try p.signOn());
    try p.enter();
    try std.testing.expectEqual([3]u8{ 0x1e, 0x98, 0x01 }, try p.signature());
    // An image of 130 KB with a gap of 0xff, so a page past 128 KB goes too.
    const image = try gpa.alloc(u8, 130 * 1024 + 10);
    defer gpa.free(image);
    for (image, 0..) |*b, i| b.* = @truncate(i *% 7 + 1);
    @memset(image[1024..2048], 0xff);
    try p.writeFlash(image, 256, null);
    try std.testing.expectEqualSlices(u8, image, flash[0..image.len]);
    const back = try gpa.alloc(u8, image.len);
    defer gpa.free(back);
    try p.readFlash(back, 256, null);
    try std.testing.expectEqualSlices(u8, image, back);
    try p.leave();
}
