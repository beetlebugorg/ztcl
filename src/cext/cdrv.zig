//! The channel types of a C package as drivers of the channels of ztcl,
//! in the native path.
//!
//! Each layer of a channel of a package (`chan.zig` of this folder) has
//! a channel of `../chan.zig`. That channel has no descriptor. Its
//! `Filter` calls the input and output procs of the layer, and its
//! `Driver` calls the seek, block mode, option, and watch procs. So the
//! buffers, the translations, the encodings, `gets`, `read`, `fcopy`,
//! and `eof` of a channel of a package are the ones of each channel of
//! ztcl, as with a reflected channel (`../chanrefl.zig`).
//!
//! A stack has one channel of ztcl for each layer. The channel of the
//! top layer has the name of the stack. Each lower one has a hidden
//! name and reads and writes bytes (`-translation binary`), and
//! `Tcl_ReadRaw` and `Tcl_WriteRaw` of a layer go to its channel.
//!
//! The procs report an error with an errno. An error of `EAGAIN` is a
//! channel with no data or no room yet. The watch proc gets the events
//! that have a handler, and the driver calls `Tcl_NotifyChannel` when
//! one is ready: the posted events run the handlers in the next pass
//! of the loop.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const zchan = @import("../chan.zig");
const interp_mod = @import("../interp/interp.zig");
const Value = @import("../value.zig").Value;
const cchan = @import("chan.zig");
const cext = @import("cext.zig");
const zside = @import("zside.zig");
const obj = @import("obj.zig");
const Interp = interp_mod.Interp;
const Error = interp_mod.Error;

const TCL_READABLE: c_int = 1 << 1;
const TCL_WRITABLE: c_int = 1 << 2;
const TCL_CLOSE_WRITE: c_int = 1 << 2;
const EAGAIN: c_int = if (builtin.os.tag == .macos) 35 else 11;

pub const CDrv = struct {
    filter: zchan.Filter = .{ .read = fRead, .write = fWrite, .closeWrite = fCloseWrite, .deinit = fDeinit },
    drv: zchan.Driver = .{ .vt = &vtable },
    it: *Interp,
    zc: *zchan.Channel,
    ch: *cchan.Channel,
    /// The events of `Tcl_NotifyChannel` that wait for the loop.
    posted: c_int = 0,
    /// The events of the last call of the watch proc.
    watching: c_int = 0,
    /// The bytes at the end of the last write that the output proc did
    /// not take because it failed with `EAGAIN`.
    wleft: usize = 0,
    closed: bool = false,
};

const vtable: zchan.Driver.VTable = .{
    .ready = dReady,
    .serve = dServe,
    .rewatch = dRewatch,
    .left = dLeft,
    .seek = dSeek,
    .blocking = dBlocking,
    .cget = dCget,
    .cgetall = dCgetall,
    .configure = dConfigure,
};

fn of(f: *zchan.Filter) *CDrv {
    return @alignCast(@fieldParentPtr("filter", f));
}

fn ofD(d: *zchan.Driver) *CDrv {
    return @alignCast(@fieldParentPtr("drv", d));
}

/// The driver of the channel `zc` of ztcl, or null when the channel
/// is not the layer of a package.
pub fn driverOf(zc: *zchan.Channel) ?*CDrv {
    const d = zc.drv orelse return null;
    return if (d.vt == &vtable) ofD(d) else null;
}

/// The interp of the package for the options procs.
fn cInterp(it: *Interp) Error!*obj.Interp {
    return &(try cext.shadowOf(it)).core;
}

/// The error of an errno for the operation `what` on the channel.
fn errnoFail(it: *Interp, err: c_int, comptime what: []const u8, name: []const u8) Error {
    cchan.Tcl_SetErrno(err);
    const msg = std.mem.span(cchan.Tcl_ErrnoMsg(err));
    return it.fail(what ++ " \"{s}\": {s}", .{ name, msg });
}

/// The message of the interp of the package, as the error of ztcl.
fn resultFail(it: *Interp, ip: *obj.Interp) Error {
    const t = zside.fromModified(it, obj.text(obj.result(ip)), true) catch |e| return e;
    return it.fail("{s}", .{t});
}

fn fRead(f: *zchan.Filter, it: *Interp, _: i32, buf: []u8) Error!usize {
    const d = of(f);
    const input = d.ch.type.input orelse return 0;
    var err: c_int = 0;
    // A read asks for `-buffersize` bytes at most, as in Tcl.
    const want = @min(buf.len, @as(usize, @intCast(@max(d.zc.buffersize, 1))), std.math.maxInt(c_int));
    const n = input(d.ch.data, buf.ptr, @intCast(want), &err);
    if (n >= 0) return @intCast(n);
    if (err == EAGAIN) {
        d.drv.again = true;
        return 0;
    }
    return errnoFail(it, err, "error reading", d.zc.name);
}

fn fWrite(f: *zchan.Filter, it: *Interp, _: i32, data: []const u8) Error!void {
    const d = of(f);
    const output = d.ch.type.output orelse return it.fail("channel \"{s}\" wasn't opened for writing", .{d.zc.name});
    const had = d.wleft;
    d.wleft = 0;
    var at: usize = 0;
    while (at < data.len) {
        const rest = data[at..];
        var err: c_int = 0;
        const n = output(d.ch.data, rest.ptr, @intCast(@min(rest.len, std.math.maxInt(c_int))), &err);
        if (n < 0) {
            if (err == EAGAIN) {
                d.wleft = rest.len;
                try rewatch(d);
                return;
            }
            return errnoFail(it, err, "error writing", d.zc.name);
        }
        at += @intCast(n);
    }
    if (had > 0) try rewatch(d);
}

fn fCloseWrite(f: *zchan.Filter, it: *Interp, _: i32) void {
    const d = of(f);
    const t = d.ch.type;
    if (cchan.versionOf(t) < 2) return;
    const close2 = t.close2 orelse return;
    const ip = cInterp(it) catch return;
    _ = close2(d.ch.data, ip, TCL_CLOSE_WRITE);
}

/// The end of the channel: the close procs of the layer and the close
/// handlers (`cchan.layerClosed`). An error of the close proc stays in
/// `close_error` for `close`.
fn fDeinit(f: *zchan.Filter, it: *Interp) void {
    const d = of(f);
    if (d.closed) return;
    d.closed = true;
    const ip = cInterp(it) catch return;
    obj.Tcl_ResetResult(ip);
    const err = cchan.layerClosed(d.ch, ip);
    if (err != 0) {
        const t = zside.fromModified(it, obj.text(obj.result(ip)), true) catch return;
        const msg = if (t.len > 0) t else std.fmt.allocPrint(it.alloc(), "error closing \"{s}\": {s}", .{ d.zc.name, std.mem.span(cchan.Tcl_ErrnoMsg(err)) }) catch return;
        it.chans.close_error = .{ .result = .{ .str = msg }, .code = Value.empty };
    }
}

/// Makes the channel of ztcl for the layer `ch` of a package, with the
/// name `name`, in the interp `it`.
pub fn create(it: *Interp, ch: *cchan.Channel, name: []const u8) Error!*zchan.Channel {
    const a = it.alloc();
    const zc = try a.create(zchan.Channel);
    zc.* = .{ .name = try a.dupe(u8, name), .fd = -1, .readable = ch.mask & TCL_READABLE != 0, .writable = ch.mask & TCL_WRITABLE != 0, .mem = true };
    const d = try a.create(CDrv);
    d.* = .{ .it = it, .zc = zc, .ch = ch };
    zc.drv = &d.drv;
    zc.filter = &d.filter;
    try zchan.install(it, zc);
    return zc;
}

/// `Tcl_NotifyChannel` of the layer: the events go to the handlers of
/// the scripts in the next pass of the loop.
pub fn notify(d: *CDrv, mask: c_int) void {
    d.posted |= mask & (TCL_READABLE | TCL_WRITABLE);
}

/// Calls the watch proc when the events with a handler change.
pub fn rewatch(d: *CDrv) Error!void {
    const c = d.zc;
    var now: c_int = 0;
    if (c.wants(.read)) now |= TCL_READABLE;
    if (c.wants(.write) or d.wleft > 0) now |= TCL_WRITABLE;
    if (now == d.watching) return;
    d.watching = now;
    const watch = d.ch.type.watch orelse return;
    watch(d.ch.data, now);
}

fn dReady(x: *zchan.Driver, it: *Interp) bool {
    const d = ofD(x);
    const c = d.zc;
    const h = c.on(it);
    const buffered = h.read != null and c.rpos < c.rbuf.items.len and !c.blocked;
    return (d.posted & TCL_READABLE != 0 and h.read != null) or (d.posted & TCL_WRITABLE != 0 and h.write != null) or buffered;
}

fn dServe(x: *zchan.Driver, cur: *Interp, it: *Interp) Error!bool {
    const d = ofD(x);
    const c = d.zc;
    const h = c.on(it);
    const buffered = h.read != null and c.rpos < c.rbuf.items.len and !c.blocked;
    const rd = d.posted & TCL_READABLE != 0 or buffered;
    const wr = d.posted & TCL_WRITABLE != 0;
    // An event with no script of `it` waits for the interp that has one.
    if (h.read != null or !c.wants(.read)) d.posted &= ~TCL_READABLE;
    if (h.write != null or !c.wants(.write)) d.posted &= ~TCL_WRITABLE;
    return zchan.serve(cur, it, c.name, rd, wr);
}

fn dRewatch(x: *zchan.Driver, _: *Interp) Error!void {
    return rewatch(ofD(x));
}

fn dLeft(x: *const zchan.Driver) usize {
    const d: *const CDrv = @alignCast(@fieldParentPtr("drv", x));
    return d.wleft;
}

fn dSeek(x: *zchan.Driver, it: *Interp, off: i64, whence: usize) Error!?i64 {
    const d = ofD(x);
    const t = d.ch.type;
    var err: c_int = 0;
    const w: c_int = @intCast(whence);
    const at: i64 = if (cchan.versionOf(t) >= 3 and t.wide_seek != null)
        t.wide_seek.?(d.ch.data, off, w, &err)
    else if (t.seek) |s|
        s(d.ch.data, std.math.cast(c_long, off) orelse return errnoFail(it, cchan.EINVAL, "error during seek on", d.zc.name), w, &err)
    else
        return null;
    if (at < 0) return errnoFail(it, err, "error during seek on", d.zc.name);
    return at;
}

fn dBlocking(x: *zchan.Driver, it: *Interp, on: bool) Error!void {
    const d = ofD(x);
    const f = cchan.blockModeOf(d.ch.type) orelse return;
    const rc = f(d.ch.data, if (on) 0 else 1);
    if (rc != 0) return errnoFail(it, rc, "error setting blocking mode of", d.zc.name);
}

fn dCget(x: *zchan.Driver, it: *Interp, name: []const u8) Error!?Value {
    const d = ofD(x);
    const f = d.ch.type.get_option orelse return null;
    const ip = try cInterp(it);
    obj.Tcl_ResetResult(ip);
    const opt = try zside.toModified(it, name);
    const z = try it.alloc().dupeSentinel(u8, opt, 0);
    var ds: obj.DString = undefined;
    obj.Tcl_DStringInit(&ds);
    defer obj.Tcl_DStringFree(&ds);
    if (f(d.ch.data, ip, z.ptr, &ds) != obj.OK) return resultFail(it, ip);
    return .{ .str = try zside.fromModified(it, ds.string[0..@intCast(ds.length)], true) };
}

fn dCgetall(x: *zchan.Driver, it: *Interp) Error!?Value {
    const d = ofD(x);
    const f = d.ch.type.get_option orelse return null;
    const ip = try cInterp(it);
    obj.Tcl_ResetResult(ip);
    var ds: obj.DString = undefined;
    obj.Tcl_DStringInit(&ds);
    defer obj.Tcl_DStringFree(&ds);
    if (f(d.ch.data, ip, null, &ds) != obj.OK) return resultFail(it, ip);
    return .{ .str = try zside.fromModified(it, ds.string[0..@intCast(ds.length)], true) };
}

fn dConfigure(x: *zchan.Driver, it: *Interp, name: []const u8, v: Value) Error!bool {
    const d = ofD(x);
    const f = d.ch.type.set_option orelse return false;
    const ip = try cInterp(it);
    obj.Tcl_ResetResult(ip);
    const a = it.alloc();
    const zn = try a.dupeSentinel(u8, try zside.toModified(it, name), 0);
    const zv = try a.dupeSentinel(u8, try zside.toModified(it, try it.str(v)), 0);
    if (f(d.ch.data, ip, zn.ptr, zv.ptr) != obj.OK) return resultFail(it, ip);
    return true;
}
