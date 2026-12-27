//! The functions of `host.host` in the native path. A C package calls
//! them through the shared slots of `host.zig`, and they call the
//! interpreter through `zside.zig`, the same functions that the exports
//! of ztcl.wasm call. The handle of an interp is its place in a list of
//! shadows, plus 1. A command of a package is a command of ztcl that
//! fills the arguments of `host.ztcl_cext_args` and calls
//! `host.ztcl_cext_dispatch` with the id of the command.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const abi = @import("abi.zig");
const cext = @import("cext.zig");
const host = @import("host.zig");
const zside = @import("zside.zig");
const interp_mod = @import("../interp/interp.zig");
const Interp = interp_mod.Interp;
const Value = @import("../value.zig").Value;
const Error = interp_mod.Error;
const Arg = host.Arg;

var shadows: std.ArrayList(?*cext.Shadow) = .empty;
var lock: std.atomic.Mutex = .unlocked;

fn grab() void {
    while (!lock.tryLock()) {}
}

/// Gives `sh` a handle and sets the functions of `host.host`.
pub fn register(sh: *cext.Shadow) Error!u32 {
    host.host = .{
        .cmd_create = &cmdCreate,
        .cmd_delete = &cmdDelete,
        .eval = &eval,
        .eval_words = &evalWords,
        .pkg_provide = &pkgProvide,
        .cancel = &cancel,
        .canceled = &canceled,
        .err_get = &errGet,
        .err_set = &errSet,
        .call = &hostCall,
        .interp_ptr = &interpPtr,
    };
    setChannelHooks();
    grab();
    defer lock.unlock();
    for (shadows.items, 0..) |*s, i| {
        if (s.* == null) {
            s.* = sh;
            return @intCast(i + 1);
        }
    }
    try shadows.append(cext.gpa, sh);
    return @intCast(shadows.items.len);
}

pub fn unregister(handle: u32) void {
    grab();
    defer lock.unlock();
    if (handle != 0 and handle <= shadows.items.len) shadows.items[handle - 1] = null;
}

fn interpOf(handle: u32) *Interp {
    grab();
    defer lock.unlock();
    return shadows.items[handle - 1].?.it;
}

/// A command of a package. Its data is the id of the command, plus 1.
pub fn cmdC(it: *Interp, argv: []const Value, call: ?*interp_mod.Cmd) Error!Value {
    // The command of the call site, when the interp has it resolved and
    // current, as `Interp.resolve` checks it. Else the lookup by name.
    if (call) |c| if (c.resolved) |r| {
        if (c.epoch == it.epoch and c.ns == it.ns.ptr and r.impl == .native and r.impl.native == &cmdC) return runC(it, argv, r);
    };
    const self = it.findCommand(try it.str(argv[0])) orelse return it.fail("invalid command name", .{});
    return runC(it, argv, self);
}

fn runC(it: *Interp, argv: []const Value, self: *interp_mod.Command) Error!Value {
    const id: u32 = @intCast(@intFromPtr(self.ctx.?) - 1);
    // The delete proc of the command ran, so its client data can be gone.
    // The end of an interp can still run a script with its name.
    if (!host.commands.items[id].live) return it.fail("invalid command name \"{s}\"", .{try it.str(argv[0])});
    // A native package shares the memory of ztcl, also when a package of
    // the wasm engine runs this command (`zside.copy_only`).
    const saved_copy = zside.copy_only;
    zside.copy_only = false;
    defer zside.copy_only = saved_copy;
    const sh = try cext.shadowOf(it);
    const args = host.ztcl_cext_args(argv.len);
    for (argv, args[0..argv.len]) |v, *a| a.* = try zside.argOf(it, v);
    const code = try cext.callC(sh, i32, host.ztcl_cext_dispatch, .{ id, argv.len });
    return zside.resultOf(it, code, try zside.valueOf(it, host.reply));
}

fn cmdCreate(handle: u32, id: u32, name: [*]const u8, len: usize) callconv(.c) i32 {
    if (interpOf(handle).doomed) return 2;
    const c = zside.command(interpOf(handle), name[0..len], cmdC, @ptrFromInt(@as(usize, id) + 1)) catch return 1;
    c.on_delete = &cmdGone;
    host.follow_rename = &followRename;
    return 0;
}

/// Takes the name of the command of ztcl of `c`, which `rename` changes.
fn followRename(ip: *@import("obj.zig").Interp, c: *host.Command) void {
    if (!c.live) return;
    const id = std.mem.indexOfScalar(*host.Command, host.commands.items, c) orelse return;
    const sh: *cext.Shadow = @ptrCast(@alignCast(ip));
    var iter = sh.it.commands.iterator();
    while (iter.next()) |kv| {
        const z = kv.value_ptr.*;
        if (z.impl == .native and z.impl.native == &cmdC and @intFromPtr(z.ctx) == id + 1) {
            if (std.mem.eql(u8, z.name, c.name)) return;
            const fresh = std.heap.c_allocator.dupeSentinel(u8, z.name, 0) catch return;
            std.heap.c_allocator.free(c.name.ptr[0 .. c.name.len + 1]);
            c.name = fresh;
            return;
        }
    }
}

/// Runs the delete proc of a C command that a script deleted.
fn cmdGone(_: *Interp, c: *interp_mod.Command) void {
    const id = @intFromPtr(c.ctx) - 1;
    if (id < host.commands.items.len) host.forget(host.commands.items[id]);
}

fn cmdDelete(handle: u32, name: [*]const u8, len: usize) callconv(.c) i32 {
    return zside.delete(interpOf(handle), name[0..len], &host.reply);
}

fn eval(handle: u32, script: [*]const u8, len: usize, flags: c_int) callconv(.c) i32 {
    return zside.eval(interpOf(handle), script[0..len], flags, &host.reply);
}

fn evalWords(handle: u32, script: [*]const u8, len: usize, words: *const Arg, flags: c_int) callconv(.c) i32 {
    return zside.evalWords(interpOf(handle), script[0..len], words, flags, &host.reply);
}

fn errGet(handle: u32) callconv(.c) i32 {
    return zside.errGet(interpOf(handle), &host.reply);
}

fn errSet(handle: u32, a: *const Arg) callconv(.c) i32 {
    return zside.errSet(interpOf(handle), a);
}

/// The handles of the interps of ztcl for `zside.call`.
const Handles = struct {
    pub fn handleOf(it: *Interp) Error!u32 {
        return (try cext.shadowOf(it)).core.handle;
    }
    /// The command value of the C command `id`: no name in a namespace.
    pub fn target(it: *Interp, id: u32) Error!*interp_mod.Command {
        const c = try it.alloc().create(interp_mod.Command);
        c.* = .{ .name = "", .impl = .{ .native = cmdC }, .ctx = @ptrFromInt(@as(usize, id) + 1) };
        return c;
    }
    pub fn isTarget(id: u32, c: *interp_mod.Command) bool {
        return c.impl == .native and c.impl.native == &cmdC and @intFromPtr(c.ctx) == @as(usize, id) + 1;
    }
    pub fn interpOf(handle: u32) ?*Interp {
        grab();
        defer lock.unlock();
        if (handle == 0 or handle > shadows.items.len) return null;
        return if (shadows.items[handle - 1]) |sh| sh.it else null;
    }
};

fn hostCall(handle: u32, op: u32, args: [*]const Arg, n: u32) callconv(.c) i32 {
    return zside.call(interpOf(handle), op, args[0..n], &host.reply, Handles);
}

/// The interp of a C package for `handle`: the start of its shadow.
fn interpPtr(handle: u32) callconv(.c) ?*obj.Interp {
    grab();
    defer lock.unlock();
    if (handle == 0 or handle > shadows.items.len) return null;
    return if (shadows.items[handle - 1]) |sh| &sh.core else null;
}

fn pkgProvide(handle: u32, name: [*]const u8, len: usize, version: [*]const u8, vlen: usize) callconv(.c) i32 {
    return zside.provide(interpOf(handle), name[0..len], version[0..vlen], &host.reply);
}

fn cancel(handle: u32, unwind: c_int, text: [*]const u8, len: usize) callconv(.c) i32 {
    interpOf(handle).cancelEval(unwind != 0, if (len == 0) null else text[0..len]) catch return 1;
    return 0;
}

/// The message of the cancel goes to `host.reply`, and its error code
/// to `zside.pending_code`.
fn canceled(handle: u32, unwind_only: c_int) callconv(.c) i32 {
    const it = interpOf(handle);
    const state = it.takeCanceled(unwind_only != 0) catch return 0;
    if (state != 0) {
        zside.pending_code = it.err.code;
        host.reply = zside.argOf(it, it.result) catch host.reply;
    }
    return state;
}

// ---- Channels ----

const chan_ok = @import("../sys.zig").supported and @import("../sys.zig").channels;
const zchan = if (chan_ok) @import("../chan.zig") else struct {};
const cchan = @import("chan.zig");
const event = if (chan_ok) @import("../event.zig") else struct {};
const obj = @import("obj.zig");

const TCL_READABLE: c_int = 1 << 1;
const TCL_WRITABLE: c_int = 1 << 2;

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

/// The hooks of `chan.zig` and the commands of `../chan.zig`.
fn setChannelHooks() void {
    if (comptime !chan_ok) return;
    cchan.hooks = .{ .register = &hookRegister, .unregister = &hookUnregister, .stack = &hookStack, .unstack = &hookUnstack, .adopt = &hookAdopt, .create = &hookCreate, .rename = &hookRename, .notify = &hookNotify };
}

// ---- The channels of a package ----
//
// Each layer of a channel of a package has a channel of ztcl whose
// driver calls its procs (`cdrv.zig`). The commands of a script and the
// slots of the package use the same channel of ztcl.

const cdrv = if (chan_ok) @import("cdrv.zig") else struct {};

fn hookCreate(handle: u32, name: []const u8, c: *cchan.Channel) ?[]const u8 {
    const it = interpOf(handle);
    const n = zside.fromModified(it, name, true) catch return null;
    const zc = cdrv.create(it, c, n) catch return null;
    return zside.toModified(it, zc.name) catch null;
}

fn hookRename(handle: u32, old: []const u8, new: []const u8) bool {
    const it = interpOf(handle);
    const o = zside.fromModified(it, old, true) catch return false;
    const n = zside.fromModified(it, new, true) catch return false;
    if (zchan.lookup(it, n) != null) return false;
    const c = zchan.release(it, o) orelse return false;
    c.name = n;
    zchan.install(it, c) catch return false;
    zchan.takeStd(it, c) catch {};
    return true;
}

/// A channel of a package with no channel of ztcl yet: its top layer
/// gets one.
fn hookRegister(handle: u32, name: []const u8, st: *cchan.State) ?[]const u8 {
    const it = interpOf(handle);
    const n = zside.fromModified(it, name, true) catch return null;
    const zc = cdrv.create(it, st.top, n) catch return null;
    return zside.toModified(it, zc.name) catch null;
}

fn hookUnregister(handle: u32, name: []const u8) void {
    const it = interpOf(handle);
    _ = zchan.release(it, zside.fromModified(it, name, true) catch return);
}

/// The options of the stack that go from one layer to the next.
fn copyOptions(from: *zchan.Channel, to: *zchan.Channel) void {
    to.input = from.input;
    to.output = from.output;
    to.binary = from.binary;
    to.profile = from.profile;
    to.enc = from.enc;
    to.enc_name = from.enc_name;
    to.eof_in = from.eof_in;
    to.eof_out = from.eof_out;
    to.buffering = from.buffering;
    to.buffersize = from.buffersize;
    to.blocking = from.blocking;
}

/// The channel `name` of ztcl goes to the name "\x00cext:" and the
/// name, which no script can give, and the new top layer `top` gets a
/// channel of ztcl with the name and the options. Gives the hidden name.
fn hookStack(handle: u32, name: []const u8, top: *cchan.Channel) ?[]const u8 {
    const it = interpOf(handle);
    const n = zside.fromModified(it, name, true) catch return null;
    const c = zchan.release(it, n) orelse return null;
    const hidden = std.fmt.allocPrint(it.alloc(), "\x00cext:{s}", .{n}) catch return null;
    c.name = hidden;
    zchan.install(it, c) catch return null;
    const zc = cdrv.create(it, top, n) catch return null;
    copyOptions(c, zc);
    return zside.toModified(it, hidden) catch null;
}

/// The channel `name` of the top layer closes, and the channel `hidden`
/// below takes its name and its options.
fn hookUnstack(handle: u32, name: []const u8, hidden: []const u8) void {
    const it = interpOf(handle);
    const n = zside.fromModified(it, name, true) catch return;
    const low = zchan.release(it, zside.fromModified(it, hidden, true) catch return) orelse return;
    if (zchan.lookup(it, n)) |top| {
        copyOptions(top, low);
        zchan.closeChan(it, top) catch {};
    }
    low.name = n;
    zchan.install(it, low) catch {};
}

fn hookNotify(c: *cchan.Channel, mask: c_int) void {
    const l = c.link orelse return;
    const it = interpOf(l.handle);
    const zc = zchan.peek(it, zside.fromModified(it, l.name, true) catch return) orelse return;
    const d = cdrv.driverOf(zc.state()) orelse return;
    // The handlers of the scripts run now, as in Tcl. Those of an
    // interpreter with another heap run in the event loop.
    cdrv.notify(d, mask);
    if (zc.link == null or d.drv.room or zc.on(it).posted != 0) _ = zchan.extServe(it, it, zc.name) catch {};
}

fn hookAdopt(handle: u32, fd: c_int, mask: c_int, sock: bool) ?[]const u8 {
    const it = interpOf(handle);
    const c = zchan.adopt(it, if (sock) "sock" else "file", fd, mask & TCL_READABLE != 0, mask & TCL_WRITABLE != 0) catch return null;
    if (sock) c.kind = .socket;
    return c.name;
}
