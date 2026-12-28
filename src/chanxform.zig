//! Channel transforms: `chan push channel cmdprefix` and
//! `chan pop channel`.
//!
//! A transform is a `Filter` of `chan.zig` on top of the filter of the
//! channel (a TLS channel, a reflected channel, or a lower transform),
//! or on top of the descriptor. The channel keeps one filter, the top
//! of the stack, and each transform has the one below it:
//!
//! - A read of the channel reads the layer below, 4,096 bytes at most,
//!   and gives the bytes to `{*}prefix read rtN BYTES`. The result goes
//!   to the channel. At the end of the data below, `drain rtN` gives
//!   the last bytes, then the transform gives the end of the data.
//! - A write gives the bytes to `write rtN BYTES` and writes the
//!   result to the layer below.
//! - `flush rtN` runs at the close and at `chan pop`, and its result
//!   goes to the layer below. `clear rtN` runs at `seek`, and the
//!   transform drops the bytes that it holds. `finalize rtN` runs at
//!   the close and at `chan pop`.
//!
//! A transform with no `read` method passes the read bytes as they
//! are, and the same for `write`. At `chan pop` the bytes that the
//! transform holds and the result of `drain` go to the read buffer of
//! the channel. The checks and the messages follow tclsh 8.6.16. Two
//! differences: an error of the `read` method is an error of the read
//! (tclsh 8.6.16 gives the end of the data), and the method `limit?`
//! is accepted and not called.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("interp/interp.zig");
const value = @import("value.zig");
const chan = @import("chan.zig");
const chanwait = @import("chanwait.zig");
const zlib = @import("zlib.zig");
const more = @import("more.zig");
const refl = @import("chanrefl.zig");
const child = @import("child.zig");
const Value = value.Value;
const Interp = interp.Interp;
const Error = interp.Error;
const Channel = chan.Channel;

/// The methods of a transform, in the order of the message of Tcl.
const Method = enum { clear, drain, finalize, flush, initialize, @"limit?", read, write };

fn bit(m: Method) u16 {
    return @as(u16, 1) << @backingInt(m);
}

pub const Xform = struct {
    filter: chan.Filter = .{ .read = fRead, .write = fWrite, .closeWrite = fCloseWrite, .deinit = fDeinit },
    /// The interpreter that runs the handler, or null after its delete:
    /// each method then fails with "Owner lost", as in Tcl (ztcl#2579).
    /// `zlib push` has no handler and works on.
    owner: ?*Interp,
    c: *Channel,
    name: []const u8,
    prefix: []const Value,
    methods: u16,
    /// The filter below, or null for the descriptor of the channel.
    below: ?*chan.Filter,
    /// The transform below, for `chan pop`.
    under: ?*Xform,
    /// The result of `read` or `drain` that the channel did not take.
    pending: std.ArrayList(u8) = .empty,
    ppos: usize = 0,
    drained: bool = false,
    finalized: bool = false,
    /// A method of the handler runs: a `chan pop` in it calls no other
    /// method of this transform but `finalize`, as in Tcl.
    busy: bool = false,
    /// The state of `zlib push`: it takes the place of the handler.
    zl: ?*zlib.Push = null,
    /// The last read below found no data yet on a channel that does not
    /// block: it is not the end of the data.
    wait: bool = false,
    /// The bytes that the channel had read and not given at the push:
    /// the transform reads them before the layer below, as in Tcl.
    head: []const u8 = &.{},

    fn has(x: *const Xform, m: Method) bool {
        return x.methods & bit(m) != 0;
    }

    /// Calls the method `m` with the handle and the bytes `data`, if
    /// any, for a command of `it`, and gives the bytes of the result.
    fn call(x: *Xform, it: *Interp, m: Method, data: ?[]const u8) Error![]const u8 {
        if (x.zl) |z| return z.handle(it, @tagName(m), data);
        var words: [3]Value = .{ .{ .str = @tagName(m) }, .{ .str = x.name }, Value.empty };
        if (data) |d| {
            // A copy: the buffers of the channel change after the call.
            words[2] = try more.bytesValue(it, try it.alloc().dupe(u8, d));
        }
        const was = x.busy;
        x.busy = true;
        defer x.busy = was;
        const c = x.c;
        c.calls += 1;
        defer c.calls -= 1;
        const got = try refl.callMethod(it, x.owner, x.prefix, words[0..if (data != null) 3 else 2], @tagName(m));
        return more.bytesOf(it, got);
    }

    fn readBelow(x: *Xform, it: *Interp, buf: []u8) Error!usize {
        if (x.head.len > 0) {
            const n = @min(buf.len, x.head.len);
            @memcpy(buf[0..n], x.head[0..n]);
            x.head = x.head[n..];
            return n;
        }
        // The read of the descriptor waits for data. On a channel that
        // does not block, a `zlib push` with no data yet reads nothing
        // and is not at the end, as in Tcl (zlib-8.3).
        if (x.zl != null and !x.c.blocking and x.below == null and !x.c.mem) {
            var w = [_]@import("sys.zig").Want{.{ .fd = x.c.fd, .read = true }};
            @import("sys.zig").poll(it.alloc(), &w, 0);
            if (!w[0].can_read) {
                x.wait = true;
                return 0;
            }
        }
        if (x.below) |b| {
            b.ch = x.c;
            return b.read(b, it, x.c.fd, buf);
        }
        return chan.rawRead(it, x.c, buf);
    }

    fn writeBelow(x: *Xform, it: *Interp, data: []const u8) Error!void {
        if (data.len == 0) return;
        const b = x.below orelse return chan.rawWrite(it, x.c, data);
        var rest = data;
        while (true) {
            b.ch = x.c;
            try b.write(b, it, chan.writeFd(x.c), rest);
            if (b.left == 0) return;
            // TLS of `-blocking 0` with no room: a transform waits.
            rest = rest[rest.len - b.left ..];
            const sys = @import("sys.zig");
            var w = [_]sys.Want{.{ .fd = chan.writeFd(x.c), .write = true }};
            try chanwait.waitIo(it, x.c, &w);
        }
    }

    /// `flush`, with its result written below, on a channel that can
    /// write.
    fn flushLayer(x: *Xform, it: *Interp) Error!void {
        if (!x.has(.flush)) return;
        const out = try x.call(it, .flush, null);
        if (x.c.writable) try x.writeBelow(it, out);
    }

    /// `drain` at the close of a channel, before `flush`: its result
    /// goes. tclsh calls it for each transform that has it, also on a
    /// channel that does not read (the result goes to no read buffer).
    fn drainAtClose(x: *Xform, it: *Interp) void {
        if (x.drained or x.finalized or !x.has(.drain)) return;
        x.drained = true;
        _ = x.call(it, .drain, null) catch {};
    }

    fn finalize(x: *Xform, it: *Interp) Error!void {
        if (x.finalized) return;
        x.finalized = true;
        // The handler can delete the interpreter that it runs in.
        const owner = x.owner;
        if (owner) |o| child.hold(o);
        defer if (owner) |o| child.unhold(o);
        defer if (x.owner) |o| dropHandler(o, x.name);
        _ = try x.call(it, .finalize, null);
    }

    /// `clear` at a seek and a write: the held bytes go. Tcl drops the
    /// result and the error of `clear`.
    pub fn clear(x: *Xform, it: *Interp) Error!void {
        x.pending.clearRetainingCapacity();
        x.ppos = 0;
        x.drained = false;
        if (x.has(.clear)) _ = x.call(it, .clear, null) catch |e| {
            if (e == error.OutOfMemory) return e;
            it.err.active = false;
            it.result = Value.empty;
        };
    }
};

fn of(f: *chan.Filter) *Xform {
    return @alignCast(@fieldParentPtr("filter", f));
}

fn fRead(f: *chan.Filter, it: *Interp, _: i32, buf: []u8) Error!usize {
    const x = of(f);
    while (true) {
        if (x.ppos < x.pending.items.len) {
            const n = @min(buf.len, x.pending.items.len - x.ppos);
            @memcpy(buf[0..n], x.pending.items[x.ppos .. x.ppos + n]);
            x.ppos += n;
            return n;
        }
        x.pending.clearRetainingCapacity();
        x.ppos = 0;
        if (x.drained) return 0;
        // A read below takes the buffer size of the channel at most, or
        // less when `limit?` gives a smaller count, as in Tcl.
        var tmp: [4096]u8 = undefined;
        var size: usize = @min(tmp.len, @as(usize, @intCast(@max(x.c.buffersize, 1))));
        if (x.has(.@"limit?")) {
            const got = try x.call(it, .@"limit?", null);
            const lim = std.fmt.parseInt(i64, std.mem.trim(u8, got, " \t\n"), 10) catch 0;
            if (lim > 0 and lim < size) size = @intCast(lim);
        }
        const n = try x.readBelow(it, tmp[0..size]);
        if (n == 0 and x.wait) {
            x.wait = false;
            f.again = true;
            return 0;
        }
        if (n == 0) {
            x.drained = true;
            if (x.has(.drain)) try x.pending.appendSlice(it.alloc(), try x.call(it, .drain, null));
            continue;
        }
        const out = if (x.has(.read)) try x.call(it, .read, tmp[0..n]) else tmp[0..n];
        // A handler that popped its transform in `read` drops these
        // bytes, and the read goes on through the new top of the stack.
        if (x.finalized) {
            if (x.c.filter) |nf| if (nf != f) return nf.read(nf, it, x.c.fd, buf);
            return chan.rawRead(it, x.c, buf);
        }
        try x.pending.appendSlice(it.alloc(), out);
    }
}

fn fWrite(f: *chan.Filter, it: *Interp, _: i32, data: []const u8) Error!void {
    const x = of(f);
    // A write drops the read side, as a seek does.
    x.clear(it) catch {};
    try x.writeBelow(it, if (x.has(.write)) try x.call(it, .write, data) else data);
}

/// The close of the write side: `flush`, then the layer below.
fn fCloseWrite(f: *chan.Filter, it: *Interp, fd: i32) void {
    const x = of(f);
    x.drainAtClose(it);
    x.flushLayer(it) catch {};
    if (x.below) |b| b.closeWrite(b, it, fd);
}

fn fDeinit(f: *chan.Filter, it: *Interp) void {
    const x = of(f);
    x.drainAtClose(it);
    x.finalize(it) catch |e| {
        if (e == error.TclError) it.chans.close_error = .{ .result = it.result, .code = it.err.code };
    };
    if (x.below) |b| b.deinit(b, it);
}

/// `chan push channel cmdprefix`.
pub fn push(it: *Interp, argv: []const Value) Error!Value {
    if (argv.len != 4) return it.wrongArgs("chan push channel cmdprefix");
    const c = try chan.findChannel(it, argv[2]);
    if (it.chans.ending) return it.fail("cannot push a transform: the interpreter ends", .{});
    const prefix = try it.alloc().dupe(Value, try it.list(argv[3]));
    const text = try it.str(argv[3]);
    const name = try std.fmt.allocPrint(it.alloc(), "rt{d}", .{chan.State.number(it, .next_rt)});
    it.chans.handles = true;

    var mode: std.ArrayList(Value) = .empty;
    if (c.readable) try mode.append(it.alloc(), .{ .str = "read" });
    if (c.writable) try mode.append(it.alloc(), .{ .str = "write" });
    const words = try it.alloc().alloc(Value, prefix.len + 3);
    @memcpy(words[0..prefix.len], prefix);
    words[prefix.len] = .{ .str = "initialize" };
    words[prefix.len + 1] = .{ .str = name };
    words[prefix.len + 2] = try value.wrapList(it.alloc(), mode.items);
    const got = try refl.callInitialize(it, words);

    var methods: u16 = 0;
    const listed = it.list(got) catch |e| {
        if (e != error.TclError) return e;
        return it.fail("chan handler \"{s} initialize\" returned non-list: {s}", .{ text, try it.str(it.result) });
    };
    // The last bad name is the one of the message, as in Tcl.
    var k_m = listed.len;
    while (k_m > 0) {
        k_m -= 1;
        const m = try it.str(listed[k_m]);
        const k = std.meta.stringToEnum(Method, m) orelse
            return it.failWord("TCL LOOKUP INDEX method", m, "chan handler \"{s} initialize\" returned bad method \"{s}\": must be clear, drain, finalize, flush, initialize, limit?, read, or write", .{ text, m });
        methods |= bit(k);
    }
    const need = bit(.initialize) | bit(.finalize);
    if (methods & need != need) return it.fail("chan handler \"{s}\" does not support all required methods", .{text});
    if (methods & bit(.drain) != 0 and methods & bit(.read) == 0) return it.fail("chan handler \"{s}\" supports \"drain\" but not \"read\"", .{text});
    if (methods & bit(.flush) != 0 and methods & bit(.write) == 0) return it.fail("chan handler \"{s}\" supports \"flush\" but not \"write\"", .{text});
    const reads = c.readable and methods & bit(.read) != 0;
    const writes = c.writable and methods & bit(.write) != 0;
    if (!reads and !writes) return it.fail("chan handler \"{s}\" makes the channel inaccessible", .{text});

    // The output so far goes below the new transform.
    try @import("chanout.zig").flushWhole(it, c);
    const x = try it.alloc().create(Xform);
    x.* = .{ .owner = it, .c = c, .name = name, .prefix = prefix, .methods = methods, .below = c.filter, .under = c.xform };
    try takeBuffered(it, c, x);
    c.filter = &x.filter;
    c.xform = x;
    if (c.link != null) try keepHandlers(c);
    return .{ .str = c.name };
}

/// The bytes that the channel read and did not give go below the new
/// transform `x`: it reads them first (zlib-13.2 of Tcl 9.1).
fn takeBuffered(it: *Interp, c: *Channel, x: *Xform) Error!void {
    if (!c.readable or c.rpos >= c.rbuf.items.len) return;
    x.head = try it.alloc().dupe(u8, c.rbuf.items[c.rpos..]);
    c.rbuf.clearRetainingCapacity();
    c.rpos = 0;
}

/// `zlib push`: a transform with the state `z` in place of a handler.
pub fn pushNative(it: *Interp, c: *Channel, z: *zlib.Push) Error!Value {
    const name = try std.fmt.allocPrint(it.alloc(), "rt{d}", .{chan.State.number(it, .next_rt)});
    it.chans.handles = true;
    var methods: u16 = bit(.initialize) | bit(.finalize);
    if (c.readable) methods |= bit(.read) | bit(.drain);
    if (c.writable) methods |= bit(.write) | bit(.flush);
    try @import("chanout.zig").flushWhole(it, c);
    const x = try it.alloc().create(Xform);
    x.* = .{ .owner = it, .c = c, .name = name, .prefix = &.{}, .methods = methods, .below = c.filter, .under = c.xform, .zl = z };
    try takeBuffered(it, c, x);
    c.filter = &x.filter;
    c.xform = x;
    if (c.link != null) try keepHandlers(c);
    return .{ .str = c.name };
}

/// The options of `fconfigure` of a `zlib push` channel: `-checksum`,
/// `-dictionary`, and `-header` of a gunzip channel.
pub fn zlibGet(c: *Channel, o: []const u8) ?Value {
    const z = (c.xform orelse return null).zl orelse return null;
    if (std.mem.eql(u8, o, "-checksum")) return .{ .int = z.checksum(c.writable) };
    // gzip has no dictionary: a channel that writes gzip lists only
    // -checksum (zlib-8.7).
    if (std.mem.eql(u8, o, "-dictionary")) return if (c.writable and z.wr.mode == .gzip) null else .{ .str = z.dict };
    if (std.mem.eql(u8, o, "-header") and c.readable and z.rd.mode == .gunzip) return z.rd.head_value;
    return null;
}

/// `fconfigure -dictionary` and `-flush` of a `zlib push` channel.
pub fn zlibSet(it: *Interp, c: *Channel, o: []const u8, v: Value) Error!bool {
    const x = c.xform orelse return false;
    const z = x.zl orelse return false;
    if (std.mem.eql(u8, o, "-dictionary")) {
        z.dict = try it.alloc().dupe(u8, try it.str(v));
        return true;
    }
    if (std.mem.eql(u8, o, "-flush")) {
        const f = try it.str(v);
        if (!std.mem.eql(u8, f, "sync") and !std.mem.eql(u8, f, "full"))
            return it.fail("bad value for -flush: must be one of full or sync", .{});
        if (c.writable) {
            try chan.flushChannel(it, c);
            try x.writeBelow(it, try z.syncFlush(it));
        }
        return true;
    }
    return false;
}

/// `chan pop channel`: removes the top transform. A channel with no
/// transform stays as it is.
pub fn pop(it: *Interp, argv: []const Value) Error!Value {
    if (argv.len != 3) return it.wrongArgs("chan pop channel");
    const c = try chan.findChannel(it, argv[2]);
    const x = c.xform orelse return Value.empty;
    if (x.busy) {
        // A pop from a method of the transform: the output of the
        // channel goes out, and of the methods only `finalize` runs.
        try chan.flushChannel(it, c);
        c.filter = x.below;
        c.xform = x.under;
        try x.finalize(it);
        return Value.empty;
    }
    if (x.owner == null and x.zl == null) {
        // The handler is gone: the layer goes with no method, and the
        // error is the result, as in Tcl.
        c.filter = x.below;
        c.xform = x.under;
        x.finalized = true;
        return .{ .str = "Owner lost" };
    }
    // tclsh calls `drain` before `flush`, and for each transform that
    // has it, also on a channel that does not read.
    if (!x.drained and x.has(.drain)) {
        x.drained = true;
        const d = try x.call(it, .drain, null);
        if (c.readable) try c.rbuf.appendSlice(it.alloc(), d);
    }
    try chan.flushChannel(it, c);
    try x.flushLayer(it);
    if (c.readable) {
        // The bytes of the transform go to the read buffer, after the
        // bytes that the channel read through it before.
        try c.rbuf.appendSlice(it.alloc(), x.pending.items[x.ppos..]);
        // The bytes after the end of a stream of zlib push are data of
        // the channel: they are read again after the pop (zlib-13.2).
        if (x.zl) |z| if (z.rd.done and z.rd.used < z.rd.input.items.len) {
            try c.rbuf.appendSlice(it.alloc(), z.rd.input.items[z.rd.used..]);
            // The end of the stream is no end of the channel.
            c.at_eof = false;
            c.hit_eof = false;
        };
    }
    c.filter = x.below;
    c.xform = x.under;
    // An error of `finalize` is the result of the pop, with no error,
    // as in Tcl (iortrans-ea69b0258a9833cb).
    x.finalize(it) catch |e| {
        if (e != error.TclError or it.uncatchable()) return e;
        try it.finishError();
        return it.result;
    };
    return Value.empty;
}

/// The words of each handler of `c`, which goes to another heap, stay in
/// the interpreter that runs them.
pub fn keepHandlers(c: *Channel) Error!void {
    if (refl.ofDriver(c.drv)) |r| if (r.owner) |o| try keep(o, c.name, r.prefix);
    var x = c.xform;
    while (x) |t| : (x = t.under) if (t.zl == null) if (t.owner) |o| try keep(o, t.name, t.prefix);
}

fn keep(o: *Interp, name: []const u8, prefix: []const Value) Error!void {
    if (o.chans.handlers.contains(name)) return;
    try o.chans.handlers.put(o.alloc(), try o.alloc().dupe(u8, name), prefix);
}

pub fn dropHandler(o: *Interp, name: []const u8) void {
    _ = o.chans.handlers.swapRemove(name);
}

/// Copies the driver and the transforms of `old` to the record
/// `n`, which goes to the place `c` in the heap of `it`. The words of a
/// handler stay where they are (`keepHandlers`). A TLS layer is in no
/// heap, and stays too. `from` owns the heap of `old`.
pub fn copyLayers(it: *Interp, from: *Interp, old: *Channel, n: *Channel, c: *Channel) Error!void {
    var base = old.filter;
    if (old.drv) |d| {
        const l = try d.vt.copy(d, it, c);
        n.drv = l.drv;
        base = l.filter;
        n.filter = base;
    }
    const top = old.xform orelse return;
    if (n.drv == null) {
        var x = top;
        while (x.under) |u| x = u;
        base = x.below;
    }
    const nx = try copyXform(it, from, top, base, c);
    n.xform = nx;
    n.filter = &nx.filter;
}

fn copyXform(it: *Interp, from: *Interp, x: *const Xform, base: ?*chan.Filter, c: *Channel) Error!*Xform {
    const a = it.alloc();
    const under = if (x.under) |u| try copyXform(it, from, u, base, c) else null;
    const n = try a.create(Xform);
    n.* = x.*;
    n.c = c;
    n.under = under;
    n.below = if (under) |u| &u.filter else base;
    n.name = try a.dupe(u8, x.name);
    n.head = try a.dupe(u8, x.head);
    n.pending = .empty;
    try n.pending.appendSlice(a, x.pending.items[x.ppos..]);
    n.ppos = 0;
    if (x.zl) |z| n.zl = try z.copy(it, from);
    return n;
}

/// The interpreter `gone` ends: the transforms of the channel `c`, which
/// another interpreter holds, lose the handlers that ran in it.
pub fn ownerGone(c: *Channel, gone: *Interp) void {
    if (c.link != null and c.state() != c) ownerGone(c.state(), gone);
    var x = c.xform;
    while (x) |t| : (x = t.under) if (t.owner == gone) {
        t.owner = null;
    };
}

/// True for a channel with a `zlib push`. A place in its text is no place
/// in the file, so it has no position: `tell` gives -1 and `seek` fails,
/// as in Tcl (ztcl#2641).
pub fn noPlace(c: *const Channel) bool {
    var x = c.xform;
    while (x) |t| : (x = t.under) if (t.zl != null) return true;
    return false;
}

/// A seek: each transform runs `flush`, whose result goes, then `clear`.
pub fn clearAll(it: *Interp, c: *Channel) Error!void {
    var x = c.xform;
    while (x) |t| : (x = t.under) {
        if (t.has(.flush)) _ = try t.call(it, .flush, null);
        // A handler that popped its transform in `flush` ends the walk.
        if (t.finalized) return;
        try t.clear(it);
    }
}

/// The end of the data was read: the next read asks the layers below
/// again, so an end that goes away gives data again, as in Tcl.
pub fn reopen(c: *Channel) void {
    var x = c.xform;
    while (x) |t| : (x = t.under) {
        if (t.ppos >= t.pending.items.len) t.drained = false;
    }
}
