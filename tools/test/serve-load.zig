//! A load client for `ztcl serve` (ztcl#1394), on the loop of `aio`.
//!
//!   serve-load PORT CONNS SECONDS          each connection sends GET / again
//!                                          and again, and connects again after
//!                                          a close
//!   serve-load PORT CONNS SECONDS --hold   the connections send half of a head
//!                                          and wait, and one good client sends a
//!                                          request on a new connection each 10 ms
//!
//! It prints the answers for each second, the failures, and the median
//! and the worst time of an answer. The client is one thread, and it
//! runs on the machine of the server, so the rate is a lower bound.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const aio = @import("aio");
const sys = aio.sys;

const good = "GET / HTTP/1.1\r\nHost: localhost\r\n\r\n";
const half = "GET / HTTP/1.1\r\nHost: ";

var addr: std.posix.sockaddr.in = undefined;
var gpa: std.mem.Allocator = undefined;
var stop = false;
var answers: u64 = 0;
var failures: u64 = 0;
var closes: u64 = 0;
var times: std.ArrayList(u32) = .empty;

const Conn = struct {
    fd: sys.fd_t = -1,
    c: aio.Completion = .{ .op = undefined, .callback = done },
    hold: bool,
    once: bool,
    idle: bool = true,
    start: u64 = 0,
    buf: [2048]u8 = undefined,
    have: usize = 0,

    fn open(k: *Conn, l: *aio.Loop) void {
        k.idle = false;
        k.have = 0;
        k.start = aio.now();
        k.fd = sys.tcpSocket(std.posix.AF.INET);
        if (k.fd < 0) return k.fail(l);
        k.go(l, .{ .connect = .{ .fd = k.fd, .addr = @ptrCast(&addr), .len = @sizeOf(@TypeOf(addr)) } });
    }
    fn go(k: *Conn, l: *aio.Loop, op: aio.Op) void {
        k.c.op = op;
        l.submit(&k.c) catch k.fail(l);
    }
    fn fail(k: *Conn, l: *aio.Loop) void {
        failures += 1;
        k.shut(l);
    }
    fn shut(k: *Conn, l: *aio.Loop) void {
        if (k.fd >= 0) sys.close(k.fd);
        k.fd = -1;
        k.idle = true;
        // The connections that hold stay closed: the count shows them.
        if (!stop and !k.once and !k.hold and failures < 100_000) k.open(l);
    }
    fn send(k: *Conn, l: *aio.Loop) void {
        k.have = 0;
        k.go(l, .{ .write = .{ .fd = k.fd, .buf = if (k.hold) half else good } });
    }
};

fn done(l: *aio.Loop, c: *aio.Completion) void {
    const k: *Conn = @fieldParentPtr("c", c);
    switch (c.op) {
        .connect => if (c.result < 0) k.fail(l) else k.send(l),
        .write => if (c.result <= 0) k.fail(l) else k.go(l, .{ .read = .{ .fd = k.fd, .buf = &k.buf } }),
        .read => {
            if (c.result <= 0) {
                // The server closes a kept connection between two requests,
                // and a connection that holds at its limit.
                if (k.hold) closes += 1;
                return if (k.hold or k.have == 0) k.shut(l) else k.fail(l);
            }
            k.have += @intCast(c.result);
            const text = k.buf[0..k.have];
            const head = std.mem.indexOf(u8, text, "\r\n\r\n") orelse return k.go(l, .{ .read = .{ .fd = k.fd, .buf = k.buf[k.have..] } });
            if (!std.mem.startsWith(u8, text, "HTTP/1.1 200 ")) return k.fail(l);
            const at = std.mem.indexOf(u8, text, "content-length: ") orelse return k.fail(l);
            const end = std.mem.indexOfScalarPos(u8, text, at, '\r') orelse return k.fail(l);
            const n = std.fmt.parseInt(usize, text[at + 16 .. end], 10) catch return k.fail(l);
            if (text.len < head + 4 + n) return k.go(l, .{ .read = .{ .fd = k.fd, .buf = k.buf[k.have..] } });
            answers += 1;
            const now = aio.now();
            times.append(gpa, @intCast(@min((now - k.start) / 1000, std.math.maxInt(u32)))) catch {};
            k.start = now;
            const last = std.mem.indexOf(u8, text[0..head], "connection: close") != null;
            if (stop or last or k.once) return k.shut(l);
            k.send(l);
        },
        else => unreachable,
    }
}

pub fn main(init: std.process.Init) !void {
    gpa = init.gpa;
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    if (args.len < 4) {
        std.debug.print("usage: serve-load PORT CONNS SECONDS ?--hold?\n", .{});
        std.process.exit(2);
    }
    const port = try std.fmt.parseInt(u16, args[1], 10);
    const count = try std.fmt.parseInt(usize, args[2], 10);
    const seconds = try std.fmt.parseInt(u64, args[3], 10);
    const hold = args.len > 4;
    var lim = try std.posix.getrlimit(.NOFILE);
    lim.cur = @min(lim.max, 65536);
    try std.posix.setrlimit(.NOFILE, lim);
    addr = std.mem.zeroes(@TypeOf(addr));
    addr.family = std.posix.AF.INET;
    addr.port = std.mem.nativeToBig(u16, port);
    addr.addr = std.mem.nativeToBig(u32, 0x7f000001);

    var l = try aio.Loop.init(gpa, .{ .entries = 4096 });
    defer l.deinit();
    const conns = try a.alloc(Conn, count);
    for (conns, 1..) |*k, i| {
        k.* = .{ .hold = hold, .once = false };
        k.open(&l);
        if (i % 256 == 0) _ = try l.run(std.time.ns_per_ms);
    }
    var probe: Conn = .{ .hold = false, .once = true };
    const start = aio.now();
    const end = start + seconds * std.time.ns_per_s;
    answers = 0;
    times.clearRetainingCapacity();
    while (aio.now() < end) {
        if (hold and probe.idle) probe.open(&l);
        _ = try l.run(10 * std.time.ns_per_ms);
    }
    const spent = aio.now() - start;
    std.mem.sort(u32, times.items, {}, std.sort.asc(u32));
    const n = times.items.len;
    std.debug.print("{d} connections, {d} s{s}: {d} answers, {d} a second, {d} failures, {d} closed while they hold, median {d} us, worst {d} us\n", .{
        count,    seconds, if (hold) ", hold" else "",           answers,                              answers * std.time.ns_per_s / spent,
        failures, closes,  if (n > 0) times.items[n / 2] else 0, if (n > 0) times.items[n - 1] else 0,
    });
    std.process.exit(if (answers == 0 or (failures > 0 and !hold)) 1 else 0);
}
