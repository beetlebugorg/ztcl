//! The waits of a channel that blocks, and the end of a background connect.
//!
//! A read or a write of a socket, a pipe, or a terminal can stand still in
//! the system. With no limit it has no end, as in Tcl. Three things can end
//! it: the time limit of the interpreter or of one above it (`interp
//! limit`), the wait limit of the embedder (`Interp.wait_limit`), and a
//! cancel. `waitUntil` polls the descriptor in short parts and looks at the
//! three between the parts. The callers ask `timed` first, so a channel
//! with no time limit reads and writes with no poll before.
//!
//! While a channel waits, its `in_wait` is set: the command of a time limit
//! is a script, and `waitErr` is its error when it uses the same channel.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const sys = @import("sys.zig");
const event = @import("event.zig");
const interp = @import("interp/interp.zig");
const chan = @import("chan.zig");
const Interp = interp.Interp;
const Error = interp.Error;
const Channel = chan.Channel;
const outFd = chan.outFd;
const interplimit = @import("interplimit.zig");

/// True when an interpreter with a time limit runs: each wait of a channel
/// that blocks then goes through `waitUntil`.
pub fn timed(it: *Interp) bool {
    if (comptime !sys.supported) return false;
    return it.chans.end_by != null or interplimit.timeLeftUs(it) != null;
}

/// Keeps the time limit of `it` for its last flushes, before its limits go:
/// the output that is left must not hold the interpreter that deletes `it`.
/// The limits of its ancestors count as well.
pub fn endWaits(it: *Interp) void {
    if (comptime !sys.supported) return;
    var best: ?i64 = null;
    var x: ?*Interp = it;
    while (x) |i| : (x = i.parent) {
        const left = interplimit.timeLeftUs(i) orelse continue;
        best = @min(best orelse left, left);
    }
    it.chans.end_by = awakeMs() +| @divFloor(best orelse return, 1000);
}

/// The most time in ms that a layer takes for its last bytes: a second, and
/// no more than the time limit of `it` leaves.
pub fn closeMs(it: *Interp) i64 {
    var ms: i64 = 1000;
    if (it.chans.end_by) |e| ms = @min(ms, e - awakeMs());
    if (interplimit.timeLeftUs(it)) |us| ms = @min(ms, @divFloor(us, 1000));
    return @max(ms, 1);
}

/// Waits until the descriptor of `w` is ready. An interpreter with a time
/// limit waits no longer than to the end of it: then the check of the
/// limit runs, as in a sleep of `after`, and the wait ends with the error
/// of the limit. So a child cannot hold its parent with a peer that sends
/// nothing, or that reads nothing. With no time limit the wait has no end.
///
/// The command of a limit is a script. The caller of a wait can hold a part
/// of a TLS record or of a compressed block, so no script can use the
/// channel while it waits (`Channel.in_wait`).
///
/// `Interp.wait_limit` and a cancel end each of these waits as well.
pub fn waitIo(it: *Interp, c: *Channel, w: *[1]sys.Want) Error!void {
    if (!try waitUntil(it, c, w, null)) return it.failCode("TCL LIMIT TIME", "time limit exceeded", .{});
}

/// `waitIo` that also ends at `end_ms` of the awake clock. Gives false when
/// that time ends with no ready descriptor, and at `end_by`.
pub fn waitUntil(it: *Interp, c: *Channel, w: *[1]sys.Want, end_ms: ?i64) Error!bool {
    if (comptime !sys.supported) {
        // No clock of the system: only the limit of the embedder ends it.
        try event.waitOn(it, w[0].fd, w[0].write);
        return true;
    }
    // A close takes the channel out of the table before its last flush.
    const listed = it.chans.table.get(c.name) == c;
    const outer = c.in_wait;
    c.in_wait = true;
    defer c.in_wait = outer;
    var host_ms = @divFloor(event.waitLimit(it) +| 999, 1000);
    const hosted = host_ms > 0;
    // The time counts first: a peer that always has data ready must not
    // hold the interpreter past it.
    while (true) {
        if (hosted) try event.waitCancel(it);
        const own: ?i64 = if (end_ms) |e| e - awakeMs() else null;
        if (own) |o| if (o <= 0) return false;
        const last: ?i64 = if (it.chans.end_by) |e| @max(e - awakeMs(), 0) else null;
        const left = interplimit.timeLeftUs(it);
        if (left == 0) {
            if (interplimit.fire(it)) try it.limitOut();
            // The command of the limit can delete an interpreter, with its
            // channels.
            if (listed and it.chans.table.get(c.name) != c or c.fd < 0) return it.fail("can not find channel named \"{s}\"", .{c.name});
        }
        // At most one second at a time with a limit, so a limit that a
        // script sets lower in a handler of another interpreter is seen.
        const lim_ms: ?i64 = if (left) |us| std.math.clamp(@divFloor(us +| 999, 1000), 1, 1000) else null;
        var ms: i64 = std.math.maxInt(i64);
        for ([_]?i64{ own, last, lim_ms }) |x| ms = @min(ms, x orelse ms);
        // A look at a cancel each 50 ms, as in the waits of `event.zig`.
        if (hosted) ms = @min(ms, host_ms, 50);
        sys.poll(it.alloc(), w, if (ms == std.math.maxInt(i64)) -1 else @intCast(@min(ms, std.math.maxInt(i32))));
        if (w[0].can_read or w[0].can_write) return true;
        // The output that is left goes out as far as there is room.
        if (last) |l| if (l == 0) return false;
        if (hosted) {
            host_ms -= ms;
            if (host_ms <= 0) return event.waitOver(it);
        } else if (own == null and last == null and left == null) return true;
    }
}

/// The clock of the system, or 0 on a target that has none, such as
/// wasm32-freestanding: `std.Io.Threaded` does not compile there.
fn awakeMs() i64 {
    if (comptime !sys.supported) return 0;
    // A component of WASI 0.3 has no import of preview 1, which `std.Io` uses.
    if (comptime sys.wasi_p3) return @intCast(sys.wasi3.monoNanos() / std.time.ns_per_ms);
    return @intCast(@divFloor(std.Io.Clock.awake.now(@import("procio.zig").io()).toNanoseconds(), std.time.ns_per_ms));
}

/// True when a read or a write of the descriptor `fd` of `c` can stand still
/// in the system, past a time limit of `it`.
fn canStand(it: *Interp, c: *const Channel, fd: i32) bool {
    if (!c.blocking or fd < 0 or c.mem or c.kind == .server or !timed(it)) return false;
    if (c.kind != .file) return true;
    // A standard channel has the kind of a file, and can be a pipe or a
    // terminal. A file on the disk can seek, and does not wait.
    if (comptime builtin.os.tag == .windows) return false;
    return sys.seek(fd, 0, 1) == .err;
}

/// The wait of a channel that blocks, before a read of its descriptor
/// that would block in the system. Only with a time limit.
pub fn waitRead(it: *Interp, c: *Channel) Error!void {
    if (!canStand(it, c, c.fd)) return;
    var w = [_]sys.Want{.{ .fd = c.fd, .read = true }};
    try waitIo(it, c, &w);
}

/// The largest write that a descriptor takes with no wait when `poll` says
/// that it has room: `PIPE_BUF` for a pipe, and the low mark of a socket.
pub const room_size: usize = if (builtin.os.tag == .linux) 4096 else 512;

/// The wait before a write of a channel that blocks, with a time limit.
/// Gives the count of bytes to write at most after it.
pub fn waitWrite(it: *Interp, c: *Channel) Error!usize {
    const fd = outFd(c);
    if (!canStand(it, c, fd)) return std.math.maxInt(usize);
    var w = [_]sys.Want{.{ .fd = fd, .write = true }};
    try waitIo(it, c, &w);
    return room_size;
}

/// The wait for the end of a background connect, before a read or a
/// write of a channel that blocks, with a time limit. `settle` does not know it.
pub fn waitConnect(it: *Interp, c: *Channel) Error!void {
    if (comptime !sys.supported) return;
    if (!c.connecting or !c.blocking) return;
    while (c.connecting) {
        if (!timed(it)) return;
        var w = [_]sys.Want{if (c.dns_job != null) .{ .fd = c.fd, .read = true } else .{ .fd = c.fd, .write = true }};
        try waitIo(it, c, &w);
        progress(it, c);
    }
}

/// Waits for the end of a background connect.
pub fn settle(it: *Interp, c: *Channel) Error!void {
    if (!c.connecting) return;
    if (!c.blocking) {
        // A non-blocking channel does not wait, but a connect that has
        // ended counts now, with no turn of the event loop
        // (socket.test 14.8.2).
        progress(it, c);
        return;
    }
    if (c.dns_job != null) {
        // A signal can end the wait early (EINTR): the job is done only
        // when its pipe is ready.
        var r = [_]sys.Want{.{ .fd = c.fd, .read = true }};
        while (!r[0].can_read) {
            try event.waitFd(it, c.fd, false);
            sys.poll(it.alloc(), &r, -1);
        }
        @import("sock.zig").finishLookup(it, c);
        if (!c.connecting) return;
    }
    // A failed address goes on to the next one, so the wait can be
    // for more than one connect.
    while (c.connecting) {
        try event.waitOn(it, c.fd, true);
        connected(c);
    }
}

/// The end of a background connect. A failed connect with more
/// addresses of the host starts the connect to the next one, as Tcl
/// tries each address (socket.test 14.0.1).
pub fn connected(c: *Channel) void {
    c.connecting = false;
    c.fail = sys.connectError(c.fd);
    if (c.fail != null and c.later.len > 0 and @import("sock.zig").retry(c)) return;
    if (c.blocking) sys.setBlocking(c.fd, true);
}

/// Checks the end of a background connect with no wait.
pub fn progress(it: *Interp, c: *Channel) void {
    if (c.dns_job != null) {
        var r = [_]sys.Want{.{ .fd = c.fd, .read = true }};
        sys.poll(it.alloc(), &r, 0);
        if (!r[0].can_read) return;
        @import("sock.zig").finishLookup(it, c);
        if (!c.connecting) return;
    }
    var w = [_]sys.Want{.{ .fd = c.fd, .write = true }};
    sys.poll(it.alloc(), &w, 0);
    if (w[0].can_write) connected(c);
}

/// The error of a script that uses a channel in its wait (`waitUntil`).
pub fn waitErr(it: *Interp, c: *const Channel) Error {
    return it.failCode("ZTCL CHANNEL WAITS", "channel \"{s}\" waits in a read or a write", .{c.name});
}
