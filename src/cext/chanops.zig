//! The procs of the channel types of a C package, called from ztcl
//! through the bridge of WebAssembly (#2445), on the side of the
//! package.
//!
//! ztcl runs a command of a package with `ztcl_cext_dispatch(id, argc)`
//! of `host.zig`. An id at or above `base` is no command: `base + op`
//! calls one proc of the layer whose address is the first argument,
//! the int of an `Arg`. So the calls reuse the arguments, the reply,
//! and the glue of the commands, and the glue needs no new code. The
//! driver of the channel of ztcl (`wdrv.zig`) makes the calls.
//!
//! Each op gives the code 0 with its result in the reply, the code 1
//! with the message of the error as text (the message of the errno, or
//! of the interp for an option or a close), or the code `again` when
//! the proc failed with `EAGAIN`:
//!
//!   input LAYER WANT       the bytes that the input proc read
//!   output LAYER BYTES     the count of bytes that it took
//!   seek LAYER OFF WHENCE  the new offset
//!   block LAYER MODE       0, or the errno of the block mode proc
//!   watch LAYER MASK       0
//!   cget LAYER ?NAME?      the text of the get option proc
//!   configure LAYER NAME VALUE
//!   closewrite LAYER       0
//!   close LAYER            0, or the errno and the message
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const host = @import("host.zig");
const obj = @import("obj.zig");
const cchan = @import("chan.zig");
const Arg = host.Arg;

/// The first id of the ops: past each id of a command.
pub const base: u32 = 0xffff_0000;

/// The code of a proc that failed with `EAGAIN`: no data or no room yet.
pub const again: i32 = 5;

/// The bit in the mask of a new layer (`host.Op.link_create` and
/// `link_stack`) that says that its type can seek. No event of Tcl has it.
pub const can_seek: i64 = 1 << 16;

pub const Op = enum(u32) { input, output, seek, block, watch, cget, configure, closewrite, close };

const TCL_CLOSE_WRITE: c_int = 1 << 2;
const ENOMEM: c_int = if (@import("builtin").os.tag == .wasi) 48 else 12;

/// The bytes of the last reply of bytes: the glue copies them out
/// before the next call. A proc can call ztcl, and ztcl can run another
/// op of the package before the proc returns. So an op that gives its
/// proc a buffer has the list to itself during the call (`take`), and a
/// nested op starts with an empty list.
var bytes: std.ArrayList(u8) = .empty;

fn take() std.ArrayList(u8) {
    defer bytes = .empty;
    return bytes;
}

/// Makes `b` the list again, in place of the list of a nested op.
fn give(b: std.ArrayList(u8)) void {
    bytes.deinit(std.heap.c_allocator);
    bytes = b;
}

fn int(n: i64) Arg {
    return .{ .kind = 1, .len = 0, .bits = @bitCast(n) };
}

fn textArg(s: []const u8) Arg {
    return .{ .kind = 0, .len = @intCast(s.len), .bits = @intFromPtr(s.ptr) };
}

fn intOf(a: Arg) i64 {
    return @bitCast(a.bits);
}

fn sliceOf(a: Arg) []const u8 {
    if (a.len == 0) return "";
    const p: [*]const u8 = @ptrFromInt(@as(usize, @intCast(a.bits)));
    return p[0..a.len];
}

/// Runs op `op` with the arguments `args`. Sets `reply`, and gives the
/// code.
pub fn run(op_id: u32, args: []const Arg) i32 {
    if (op_id > @backingInt(Op.close)) return fail(cchan.EINVAL);
    const op: Op = @fromBackingInt(@intCast(op_id));
    if (args.len < 1) return fail(cchan.EINVAL);
    const ch: *cchan.Channel = @ptrFromInt(@as(usize, @intCast(intOf(args[0]))));
    const t = ch.type;
    var err: c_int = 0;
    switch (op) {
        .input => {
            const input = t.input orelse return ok(0);
            const want: usize = @intCast(@max(intOf(args[1]), 0));
            var buf = take();
            defer give(buf);
            buf.ensureTotalCapacity(std.heap.c_allocator, @max(want, 1)) catch return fail(ENOMEM);
            const n = input(ch.data, buf.items.ptr, @intCast(@min(want, std.math.maxInt(c_int))), &err);
            if (n < 0) return fail(err);
            host.reply = textArg(buf.items.ptr[0..@intCast(n)]);
            return 0;
        },
        .output => {
            const output = t.output orelse return fail(cchan.EINVAL);
            // The data is in the exchange buffer, which a call of the proc
            // to ztcl uses again or moves, so the proc gets a copy.
            var data = take();
            defer give(data);
            data.clearRetainingCapacity();
            data.appendSlice(std.heap.c_allocator, sliceOf(args[1])) catch return fail(ENOMEM);
            const n = output(ch.data, data.items.ptr, @intCast(@min(data.items.len, std.math.maxInt(c_int))), &err);
            if (n < 0) return fail(err);
            return ok(n);
        },
        .seek => {
            const off = intOf(args[1]);
            const w: c_int = @intCast(intOf(args[2]));
            const at: i64 = if (cchan.versionOf(t) >= 3 and t.wide_seek != null)
                t.wide_seek.?(ch.data, off, w, &err)
            else if (t.seek) |s|
                s(ch.data, std.math.cast(c_long, off) orelse return fail(cchan.EINVAL), w, &err)
            else
                return fail(cchan.EINVAL);
            if (at < 0) return fail(err);
            return ok(at);
        },
        .block => {
            const f = cchan.blockModeOf(t) orelse return ok(0);
            const rc = f(ch.data, @intCast(intOf(args[1])));
            if (rc != 0) return fail(rc);
            return ok(0);
        },
        .watch => {
            if (t.watch) |w| w(ch.data, @intCast(intOf(args[1])));
            return ok(0);
        },
        .cget, .configure => return option(op, ch, args),
        .closewrite => {
            if (cchan.versionOf(t) >= 2) if (t.close2) |close2| {
                const ip = cchan.anyInterp() orelse return ok(0);
                _ = close2(ch.data, ip, TCL_CLOSE_WRITE);
            };
            return ok(0);
        },
        .close => {
            // A channel that no interp registered closes after the interps
            // of the package. Its close proc gets no interp, as in Tcl.
            const ip = cchan.anyInterp();
            if (ip) |i| obj.Tcl_ResetResult(i);
            const e = cchan.layerClosed(ch, ip);
            if (e == 0) return ok(0);
            if (ip) |i| {
                const msg = obj.text(obj.result(i));
                if (msg.len > 0) {
                    host.reply = textArg(msg);
                    return 1;
                }
            }
            return fail(e);
        },
    }
}

fn ok(n: i64) i32 {
    host.reply = int(n);
    return 0;
}

fn fail(e: c_int) i32 {
    if (e == cchan.EAGAIN) {
        host.reply = int(e);
        return again;
    }
    host.reply = textArg(std.mem.span(cchan.Tcl_ErrnoMsg(e)));
    return 1;
}

/// The get and set option procs. A NAME or VALUE is text with no NUL.
fn option(op: Op, ch: *cchan.Channel, args: []const Arg) i32 {
    const ip = cchan.anyInterp() orelse return fail(cchan.EINVAL);
    obj.Tcl_ResetResult(ip);
    const a = std.heap.c_allocator;
    const name: ?[:0]u8 = if (args.len > 1) a.dupeSentinel(u8, sliceOf(args[1]), 0) catch return fail(ENOMEM) else null;
    defer if (name) |n| a.free(n);
    if (op == .configure) {
        const f = ch.type.set_option orelse return ok(0);
        const v = a.dupeSentinel(u8, sliceOf(args[2]), 0) catch return fail(ENOMEM);
        defer a.free(v);
        if (f(ch.data, ip, name.?.ptr, v.ptr) != obj.OK) return message(ip);
        return ok(1);
    }
    const f = ch.type.get_option orelse {
        host.reply = int(-1);
        return 0;
    };
    var ds: obj.DString = undefined;
    obj.Tcl_DStringInit(&ds);
    defer obj.Tcl_DStringFree(&ds);
    if (f(ch.data, ip, if (name) |n| n.ptr else null, &ds) != obj.OK) return message(ip);
    bytes.clearRetainingCapacity();
    bytes.appendSlice(a, ds.string[0..@intCast(ds.length)]) catch return fail(ENOMEM);
    host.reply = textArg(bytes.items);
    return 0;
}

fn message(ip: *obj.Interp) i32 {
    host.reply = textArg(obj.text(obj.result(ip)));
    return 1;
}
