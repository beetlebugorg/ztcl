//! The channel types of a C package as drivers of the channels of ztcl,
//! in the WebAssembly library (#2445): the form of `cdrv.zig` for a
//! package in its own module.
//!
//! The layer is in the memory of the package, so the driver keeps its
//! address and the index of the package, and calls each proc through
//! the bridge: `call` (`wasm_cext.zig`) runs the op `chanops.base + OP`
//! of the package as a command, with the address as the first argument
//! (`chanops.zig`). The reply is the result of the proc, the text of its
//! error, or the code `chanops.again` for `EAGAIN`.
//!
//! As with `cdrv.zig`, the buffers, translations, encodings, `gets`,
//! `read`, `fcopy`, and `eof` are the ones of the channel of ztcl.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const zchan = @import("../chan.zig");
const interp_mod = @import("../interp/interp.zig");
const Value = @import("../value.zig").Value;
const Arg = @import("host.zig").Arg;
const ops = @import("chanops.zig");
const Interp = interp_mod.Interp;
const Error = interp_mod.Error;

const TCL_READABLE: i64 = 1 << 1;
const TCL_WRITABLE: i64 = 1 << 2;

/// The call of an op of package `pkg` with `args`. Gives the code, with
/// the reply in `reply.*`.
pub var call: *const fn (pkg: u32, id: u32, args: []const Arg) i32 = undefined;
pub var reply: *const Arg = undefined;

pub const WDrv = struct {
    filter: zchan.Filter = .{ .read = fRead, .write = fWrite, .closeWrite = fCloseWrite, .deinit = fDeinit },
    drv: zchan.Driver = .{ .vt = &vtable },
    it: *Interp,
    zc: *zchan.Channel,
    pkg: u32,
    /// The address of the layer in the memory of the package.
    layer: u32,
    posted: i64 = 0,
    watching: i64 = 0,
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

fn of(f: *zchan.Filter) *WDrv {
    return @alignCast(@fieldParentPtr("filter", f));
}

fn ofD(d: *zchan.Driver) *WDrv {
    return @alignCast(@fieldParentPtr("drv", d));
}

pub fn driverOf(zc: *zchan.Channel) ?*WDrv {
    const d = zc.drv orelse return null;
    return if (d.vt == &vtable) ofD(d) else null;
}

fn int(n: i64) Arg {
    return .{ .kind = 1, .len = 0, .bits = @bitCast(n) };
}

fn bytes(s: []const u8) Arg {
    return .{ .kind = 0, .len = @intCast(s.len), .bits = @intFromPtr(s.ptr) };
}

fn replyInt() i64 {
    return @bitCast(reply.bits);
}

fn replyBytes() []const u8 {
    const r = reply.*;
    if (r.len == 0) return "";
    const p: [*]const u8 = @ptrFromInt(@as(usize, @intCast(r.bits)));
    return p[0..r.len];
}

fn run(d: *WDrv, op: ops.Op, rest: []const Arg) i32 {
    var args: [3]Arg = undefined;
    args[0] = int(d.layer);
    @memcpy(args[1 .. 1 + rest.len], rest);
    return call(d.pkg, ops.base + @intFromEnum(op), args[0 .. 1 + rest.len]);
}

/// The error of the op, with the text of the reply.
fn failed(it: *Interp, comptime what: []const u8, name: []const u8) Error {
    return it.fail(what ++ " \"{s}\": {s}", .{ name, replyBytes() });
}

fn fRead(f: *zchan.Filter, it: *Interp, _: i32, buf: []u8) Error!usize {
    const d = of(f);
    const want = @min(buf.len, @as(usize, @intCast(@max(d.zc.buffersize, 1))));
    const rc = run(d, .input, &.{int(@intCast(want))});
    if (rc == ops.again) {
        d.drv.again = true;
        return 0;
    }
    if (rc != 0) return failed(it, "error reading", d.zc.name);
    const got = replyBytes();
    const n = @min(got.len, want);
    @memcpy(buf[0..n], got[0..n]);
    return n;
}

fn fWrite(f: *zchan.Filter, it: *Interp, _: i32, data: []const u8) Error!void {
    const d = of(f);
    const had = d.wleft;
    d.wleft = 0;
    var at: usize = 0;
    while (at < data.len) {
        const rest = data[at..];
        const rc = run(d, .output, &.{bytes(rest)});
        if (rc == ops.again) {
            d.wleft = rest.len;
            try rewatch(d);
            return;
        }
        if (rc != 0) return failed(it, "error writing", d.zc.name);
        at += @intCast(replyInt());
    }
    if (had > 0) try rewatch(d);
}

fn fCloseWrite(f: *zchan.Filter, _: *Interp, _: i32) void {
    _ = run(of(f), .closewrite, &.{});
}

fn fDeinit(f: *zchan.Filter, it: *Interp) void {
    const d = of(f);
    if (d.closed) return;
    d.closed = true;
    if (run(d, .close, &.{}) == 0) return;
    const msg = std.fmt.allocPrint(it.alloc(), "{s}", .{replyBytes()}) catch return;
    it.chans.close_error = .{ .result = .{ .str = msg }, .code = Value.empty };
}

/// Makes the channel of ztcl named `name` for the layer at `layer` of
/// package `pkg`, readable and writable as `mask` says.
pub fn create(it: *Interp, pkg: u32, layer: u32, mask: i64, name: []const u8) Error!*zchan.Channel {
    const a = it.alloc();
    const zc = try a.create(zchan.Channel);
    zc.* = .{ .name = try a.dupe(u8, name), .fd = -1, .readable = mask & TCL_READABLE != 0, .writable = mask & TCL_WRITABLE != 0, .mem = true };
    const d = try a.create(WDrv);
    d.* = .{ .it = it, .zc = zc, .pkg = pkg, .layer = layer };
    zc.drv = &d.drv;
    zc.filter = &d.filter;
    try zchan.install(it, zc);
    return zc;
}

/// `Tcl_NotifyChannel` of the layer.
pub fn notify(d: *WDrv, mask: i64) void {
    d.posted |= mask & (TCL_READABLE | TCL_WRITABLE);
}

pub fn rewatch(d: *WDrv) Error!void {
    const c = d.zc;
    var now: i64 = 0;
    if (c.on_read != null) now |= TCL_READABLE;
    if (c.on_write != null or d.wleft > 0) now |= TCL_WRITABLE;
    if (now == d.watching) return;
    d.watching = now;
    _ = run(d, .watch, &.{int(now)});
}

fn dReady(x: *zchan.Driver) bool {
    const d = ofD(x);
    const c = d.zc;
    const buffered = c.on_read != null and c.rpos < c.rbuf.items.len and !c.blocked;
    return (d.posted & TCL_READABLE != 0 and c.on_read != null) or (d.posted & TCL_WRITABLE != 0 and c.on_write != null) or buffered;
}

fn dServe(x: *zchan.Driver, cur: *Interp, it: *Interp) Error!bool {
    const d = ofD(x);
    const c = d.zc;
    const buffered = c.on_read != null and c.rpos < c.rbuf.items.len and !c.blocked;
    const rd = d.posted & TCL_READABLE != 0 or buffered;
    const wr = d.posted & TCL_WRITABLE != 0;
    d.posted = 0;
    return zchan.serve(cur, it, c.name, rd, wr);
}

fn dRewatch(x: *zchan.Driver, _: *Interp) Error!void {
    return rewatch(ofD(x));
}

fn dLeft(x: *const zchan.Driver) usize {
    const d: *const WDrv = @alignCast(@fieldParentPtr("drv", x));
    return d.wleft;
}

fn dSeek(x: *zchan.Driver, it: *Interp, off: i64, whence: usize) Error!?i64 {
    const d = ofD(x);
    const rc = run(d, .seek, &.{ int(off), int(@intCast(whence)) });
    if (rc != 0) return failed(it, "error during seek on", d.zc.name);
    return replyInt();
}

fn dBlocking(x: *zchan.Driver, it: *Interp, on: bool) Error!void {
    const d = ofD(x);
    if (run(d, .block, &.{int(if (on) 0 else 1)}) != 0) return failed(it, "error setting blocking mode of", d.zc.name);
}

fn dCget(x: *zchan.Driver, it: *Interp, name: []const u8) Error!?Value {
    const d = ofD(x);
    const rc = run(d, .cget, &.{bytes(name)});
    if (rc != 0) return it.fail("{s}", .{replyBytes()});
    if (reply.kind == 1) return null;
    return .{ .str = try it.alloc().dupe(u8, replyBytes()) };
}

fn dCgetall(x: *zchan.Driver, it: *Interp) Error!?Value {
    const d = ofD(x);
    const rc = run(d, .cget, &.{});
    if (rc != 0) return it.fail("{s}", .{replyBytes()});
    if (reply.kind == 1) return null;
    return .{ .str = try it.alloc().dupe(u8, replyBytes()) };
}

fn dConfigure(x: *zchan.Driver, it: *Interp, name: []const u8, v: Value) Error!bool {
    const d = ofD(x);
    const rc = run(d, .configure, &.{ bytes(name), bytes(try it.str(v)) });
    if (rc != 0) return it.fail("{s}", .{replyBytes()});
    return replyInt() != 0;
}
