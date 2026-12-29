//! The output of a channel that waits: from the buffer of a write to the
//! descriptor, or to the filter of the channel.
//!
//! `wbuf` has the output that no descriptor has yet, in order. A flush
//! (`flushOut`) writes it. A channel with `-blocking 0` can take only a
//! part: then `wpos` counts the bytes at the start of `wbuf` that are
//! written, and the event loop calls `flushOut` again when there is room.
//! `stuck` says that a flush could not write all: output with no flush stays
//! in the buffer, as in Tcl. `Channel.waiting` gives the rest, so each reader of the queue leaves out
//! the written bytes. They leave the buffer when they are half of it
//! (`dropWritten`), so a long queue moves each byte about one time. After a
//! whole write and after an error, `dropOut` empties the two together.
//!
//! A channel with a transform or a driver gives its output to that filter
//! (`flushLayer`). TLS with nothing above it takes the output as the
//! descriptor does (`send`). `Direct` is the place in it for a driver whose
//! handler can write to the same channel.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const chan = @import("chan.zig");
const chanwait = @import("chanwait.zig");
const event = @import("event.zig");
const sys = @import("sys.zig");
const interp = @import("interp/interp.zig");

const Channel = chan.Channel;
const Driver = chan.Driver;
const Error = interp.Error;
const Filter = chan.Filter;
const Interp = interp.Interp;
const Value = @import("value.zig").Value;
const meterIo = chan.meterIo;
const notConn = chan.notConn;
const outFd = chan.outFd;
const settle = chanwait.settle;
const sysError = chan.sysError;

/// The output of a channel with a layer, while its handler runs.
pub const Out = struct {
    /// The bytes that the layer writes now.
    in_write: []const u8 = "",
    /// A flush asked for all that is in `wbuf`, and `flushLayer` has not
    /// taken it yet.
    due: bool = false,
    /// The full buffers in `wbuf`, in bytes, that a flush in the handler has
    /// asked for already (`flushFull`).
    asked: usize = 0,
};

/// Writes the full buffers of `c`: as in Tcl, each `-buffersize` bytes
/// of output go out, and the rest waits for the next write or a flush.
pub fn flushFull(it: *Interp, c: *Channel) Error!void {
    const bs: usize = @intCast(@max(c.buffersize, 1));
    const len = c.waiting().len;
    // A UDP channel sends its buffer as one datagram at the flush.
    if (len < bs or c.kind == .udp) return;
    // A flush that goes on takes the new bytes too, as in tclsh. Else a write
    // of the whole buffers would end it, and leave flushed bytes behind.
    if (c.stuck) return flushOut(it, c);
    if (scripted(c)) |f| if (!c.connecting and c.fail == null) {
        // In a handler, a buffer goes when it gets full, and not again at each
        // write after that: a handler that writes would call itself forever.
        const full = len - len % bs;
        if (c.out.in_write.len > 0) {
            if (full <= c.out.asked) return;
            c.out.asked = full;
        }
        _ = try flushLayer(it, c, f, false);
        c.stuck = c.wbuf.items.len >= bs;
        return;
    };
    const n = c.wpos + len - len % bs;
    const keep = try it.alloc().dupe(u8, c.wbuf.items[n..]);
    c.wbuf.items.len = n;
    try flushOut(it, c);
    try c.wbuf.appendSlice(it.alloc(), keep);
}

/// The filter of a transform or a driver. TLS with nothing above it is null.
fn scripted(c: *const Channel) ?*Filter {
    return if (c.drv != null or c.xform != null) c.filter else null;
}

/// Writes the output that waits to the descriptor, or to TLS.
fn send(it: *Interp, c: *Channel) Error!sys.IoResult {
    const f = c.filter orelse {
        const most = try chanwait.waitWrite(it, c);
        var data = c.waiting();
        data = data[0..@min(most, data.len)];
        // With a limit of the wait: a write of so many bytes does not wait
        // when a poll says that there is room.
        if (c.blocking and chan.waits(c) and !chanwait.timed(it) and event.waitLimit(it) > 0) {
            data = data[0..@min(data.len, 4096)];
            event.waitFd(it, outFd(c), true) catch |e| {
                dropOut(c);
                return e;
            };
        }
        const r = sys.write(outFd(c), data);
        if (r == .n) meterIo(it, c, false, r.n);
        return r;
    };
    const data = c.waiting();
    f.ch = c;
    f.write(f, it, outFd(c), data) catch |e| {
        dropOut(c);
        return e;
    };
    return if (f.left < data.len) .{ .n = data.len - f.left } else .again;
}

/// Flushes `c` and waits until TLS has all, for a transform that goes
/// above it: TLS can have sent a part of a record of the old bytes.
pub fn flushWhole(it: *Interp, c: *Channel) Error!void {
    try flushOut(it, c);
    while (c.filter != null and scripted(c) == null and flushes(c)) {
        var w = [_]sys.Want{.{ .fd = outFd(c), .write = true }};
        try chanwait.waitIo(it, c, &w);
        try flushOut(it, c);
    }
}

/// Gives the output to the layer `f`, as Tcl does: a script handler gets
/// at most `-buffersize` bytes in a call. The layer has the bytes in
/// `in_write`, so a handler can write to its own channel: the new bytes
/// go to `wbuf`, after them. A flush in the handler goes on with
/// `in_write`, which writes the bytes of the outer call again
/// (iortrans-5.11). After `EAGAIN` the rest waits for a write event.
/// With `whole` false, only full buffers go. Of the bytes that a handler
/// writes meanwhile, also only full buffers go, as in Tcl: a handler that
/// writes in each call would make the flush run forever. The others wait for
/// the next flush, and a flush in the handler counts as one. True when output
/// waits for a write event.
fn flushLayer(it: *Interp, c: *Channel, f: *Filter, whole: bool) Error!bool {
    dropWritten(c);
    const nested = c.out.in_write.len > 0;
    const script = c.drv != null or if (c.xform) |x| x.zl == null else false;
    const size: usize = @intCast(@max(c.buffersize, 1));
    defer if (!nested) {
        c.out.in_write = "";
        c.out.due = false;
    };
    // The buffer of the first bytes, for the next output.
    var first: ?std.ArrayList(u8) = null;
    if (whole) c.out.due = true;
    var waits = true;
    while (if (c.drv) |d| !d.waits else true) {
        if (c.out.in_write.len == 0) {
            const len = c.wbuf.items.len;
            const n = if (c.out.due) len else len - len % size;
            c.out.due = false;
            c.out.asked = 0;
            if (n == 0) {
                waits = false;
                break;
            }
            var rest: std.ArrayList(u8) = .empty;
            try rest.appendSlice(it.alloc(), c.wbuf.items[n..]);
            c.out.in_write = c.wbuf.items[0..n];
            if (first == null) first = c.wbuf;
            c.wbuf = rest;
        }
        const all = c.out.in_write;
        const data = if (script) all[0..@min(size, all.len)] else all;
        // A transform that gives no bytes does not call the driver, so the
        // count of an earlier `EAGAIN` must not stay.
        if (c.drv) |d| d.left = 0;
        f.ch = c;
        f.write(f, it, outFd(c), data) catch |e| {
            c.out.in_write = "";
            return e;
        };
        // A handler closed the channel, or took the layer away.
        if (c.filter != f) {
            c.out.in_write = "";
            return c.wbuf.items.len > 0;
        }
        // `Direct` moves `in_write` on for a driver with no transform.
        if (c.drv != null and c.xform == null) continue;
        const left = if (c.drv) |d| @min(d.left, data.len) else 0;
        if (c.out.in_write.ptr == all.ptr and c.out.in_write.len == all.len) c.out.in_write = all[data.len - left ..];
    }
    if (nested) return waits;
    if (c.out.in_write.len > 0) {
        try c.wbuf.insertSlice(it.alloc(), 0, c.out.in_write);
        return true;
    }
    if (first) |*b| if (b.capacity > c.wbuf.capacity) {
        b.items.len = c.wbuf.items.len;
        @memcpy(b.items, c.wbuf.items);
        c.wbuf = b.*;
    };
    return waits and c.wbuf.items.len > 0;
}

/// The place in `data`, the bytes of one write of a driver. When
/// `flushLayer` calls the driver with no transform above it, the place is
/// the one of `in_write`, which a flush in the handler can move.
pub const Direct = struct {
    c: ?*Channel,
    data: []const u8,

    pub fn init(c: *Channel, data: []const u8) Direct {
        if (c.drv) |d| d.left = 0;
        return .{ .c = if (c.out.in_write.len > 0 and c.out.in_write.ptr == data.ptr) c else null, .data = data };
    }

    /// The bytes to write now, or null at the end.
    pub fn rest(w: *const Direct) ?[]const u8 {
        const c = w.c orelse return if (w.data.len > 0) w.data else null;
        const at = @intFromPtr(c.out.in_write.ptr) -% @intFromPtr(w.data.ptr);
        return if (c.out.in_write.len == 0 or at >= w.data.len) null else w.data[at..];
    }

    /// The driver took `n` bytes.
    pub fn took(w: *Direct, n: usize) void {
        const now = w.rest() orelse return;
        const k = @min(n, now.len);
        if (w.c) |c| c.out.in_write = c.out.in_write[k..] else w.data = w.data[k..];
    }

    /// The driver gave `EAGAIN`.
    pub fn wait(w: *const Direct, d: *Driver) void {
        d.waits = true;
        d.left = if (w.c == null) w.data.len else 0;
    }
};

/// Writes the output that waited for a write event of the driver.
pub fn writeWaiting(it: *Interp, c: *Channel) Error!void {
    const d = c.drv orelse return;
    if (!d.room) return;
    d.room = false;
    d.waits = false;
    flushOut(it, c) catch |e| {
        if (e != error.TclError or it.uncatchable()) return e;
        it.err.active = false;
        it.result = Value.empty;
    };
    if (c.drv == d) try d.vt.rewatch(d, it);
}

pub fn flushOut(it: *Interp, c: *Channel) Error!void {
    if (c.wbuf.items.len == 0 and c.out.in_write.len == 0) return;
    try chanwait.waitConnect(it, c);
    try settle(it, c);
    if (c.connecting) {
        // The data waits for the end of the connect.
        c.stuck = true;
        try event.watch(it, c.name);
        return;
    }
    if (c.fail != null) {
        dropOut(c);
        return sysError(it, notConn(it), try whatOf(it, c));
    }
    if (c.kind == .udp) {
        defer dropOut(c);
        return @import("udp.zig").send(it, c, c.waiting());
    }
    if (scripted(c)) |f| {
        // Also after an error: a handler can have written more.
        errdefer c.stuck = c.wbuf.items.len > 0;
        c.stuck = try flushLayer(it, c, f, true);
        return;
    }
    while (c.wpos < c.wbuf.items.len) {
        switch (try send(it, c)) {
            .n => |n| c.wpos += n,
            .again => {
                if (!c.blocking) {
                    // The rest stays in the buffer. The event loop
                    // writes it when the peer has room.
                    if (c.wpos >= c.wbuf.items.len / 2) dropWritten(c);
                    c.stuck = true;
                    try event.watch(it, c.name);
                    return;
                }
                var w = [_]sys.Want{.{ .fd = outFd(c), .write = true }};
                chanwait.waitIo(it, c, &w) catch |e| {
                    if (!chanwait.timed(it)) dropOut(c);
                    return e;
                };
            },
            .err => |f| {
                dropOut(c);
                return sysError(it, f, try whatOf(it, c));
            },
        }
    }
    dropOut(c);
}

/// The event loop has output of a flush to write.
pub fn flushes(c: *const Channel) bool {
    return c.stuck and !c.blocking and c.wbuf.items.len > 0;
}

/// The words before the reason of a failed write.
fn whatOf(it: *Interp, c: *const Channel) Error![]const u8 {
    return if (c.closing) "" else std.fmt.allocPrint(it.alloc(), "error writing \"{s}\": ", .{c.name});
}

/// Takes the bytes that the descriptor has out of the output buffer.
fn dropWritten(c: *Channel) void {
    if (c.wpos == 0) return;
    const rest = c.waiting();
    std.mem.copyForwards(u8, c.wbuf.items[0..rest.len], rest);
    c.wbuf.items.len = rest.len;
    c.wpos = 0;
}

/// Empties the output buffer.
fn dropOut(c: *Channel) void {
    c.wbuf.clearRetainingCapacity();
    c.wpos = 0;
    c.stuck = false;
}

/// Writes the output before a read of the same channel, when the channel
/// can seek: its reads and its writes share one place, so the read must see
/// the output. A pipe, a socket, a serial port, a terminal, and a channel
/// of a handler with no `seek` have two ways. Their output stays in the
/// buffer until a flush, as in Tcl (io-36.1.1).
pub fn flushForRead(it: *Interp, c: *Channel) Error!void {
    if (if (c.drv) |d| d.seeks else (c.kind == .file and !c.port) or c.kind == .udp) try flushOut(it, c);
}
