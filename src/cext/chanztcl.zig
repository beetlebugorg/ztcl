//! The type of a channel of ztcl in the channel layer of C packages: `stdout`,
//! or a channel of `open`, as a package sees it (`chan.zig`).
//!
//! Each operation of the type is a call to the interp of ztcl through
//! `host.zig` (`run`), and its reply is a text. The bytes of a channel go
//! both ways as a text with one character for each byte (`bytesOfText`,
//! `textOfBytes`), as `-translation binary` has them.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const obj = @import("obj.zig");
const host = @import("host.zig");
const chan = @import("chan.zig");
const Interp = obj.Interp;
const OK = obj.OK;
const ChannelType = chan.ChannelType;
const Link = chan.Link;
const EAGAIN = chan.EAGAIN;
const EIO = chan.EIO;
const decodeOne = chan.decodeOne;
const appendCp = chan.appendCp;
const oom = chan.oom;

const gpa = std.heap.c_allocator;

/// Runs the channel operation `o` of ztcl (`chan.zig`) in the interp of
/// ztcl `handle` with the typed call, with no script. Gives the code,
/// with the result in `host.reply`.
pub fn run(handle: u32, o: host.Op, words: []const []const u8) c_int {
    return host.callHandle(handle, o, words);
}

/// The text of the reply of the last call to ztcl, in C memory.
pub fn replyText() []u8 {
    const o = host.objOf(host.reply);
    obj.incr(o);
    defer obj.decr(o);
    return gpa.dupe(u8, obj.text(o)) catch oom();
}

pub fn replyInt() i64 {
    const t = replyText();
    defer gpa.free(t);
    return std.fmt.parseInt(i64, t, 10) catch -1;
}

/// The bytes of text where each character is one byte (`binary`).
pub fn bytesOfText(t: []const u8) []u8 {
    const out = gpa.alloc(u8, t.len) catch oom();
    var n: usize = 0;
    var i: usize = 0;
    while (i < t.len) {
        const cp = decodeOne(t[i..]);
        out[n] = @truncate(cp.cp);
        n += 1;
        i += cp.len;
    }
    return out[0..n];
}

/// The text with one character for each byte.
pub fn textOfBytes(b: []const u8) std.ArrayList(u8) {
    var out: std.ArrayList(u8) = .empty;
    out.ensureTotalCapacity(gpa, b.len * 2) catch oom();
    for (b) |x| appendCp(&out, x);
    return out;
}

pub fn ztclInput(d: ?*anyopaque, buf: [*]u8, n: c_int, err: *c_int) callconv(.c) c_int {
    const l: *Link = @ptrCast(@alignCast(d));
    var nb: [24]u8 = undefined;
    const ns = std.fmt.bufPrint(&nb, "{d}", .{n}) catch unreachable;
    if (run(l.handle, .chan_read, &.{ l.name, ns }) != OK) {
        err.* = EIO;
        return -1;
    }
    const t = replyText();
    defer gpa.free(t);
    const b = bytesOfText(t);
    defer gpa.free(b);
    @memcpy(buf[0..b.len], b);
    if (b.len == 0 and run(l.handle, .chan_blocked, &.{l.name}) == OK and replyInt() == 1) {
        err.* = EAGAIN;
        return -1;
    }
    return @intCast(b.len);
}

pub fn ztclOutput(d: ?*anyopaque, buf: [*]const u8, n: c_int, err: *c_int) callconv(.c) c_int {
    const l: *Link = @ptrCast(@alignCast(d));
    var t = textOfBytes(buf[0..@intCast(n)]);
    defer t.deinit(gpa);
    if (run(l.handle, .chan_write, &.{ l.name, t.items }) != OK) {
        err.* = EIO;
        return -1;
    }
    return n;
}

fn ztclClose(d: ?*anyopaque, _: ?*Interp) callconv(.c) c_int {
    const l: *Link = @ptrCast(@alignCast(d));
    const rc = run(l.handle, .chan_close, &.{l.name});
    gpa.free(l.name);
    gpa.destroy(l);
    return rc;
}

fn ztclBlock(_: ?*anyopaque, _: c_int) callconv(.c) c_int {
    return 0;
}

/// The type of a channel of ztcl. Its name is the name of the type of a
/// file channel of Tcl.
pub const ztcl_type: ChannelType = .{
    .name = "file",
    .version = @ptrFromInt(5),
    .close = &ztclClose,
    .input = &ztclInput,
    .output = &ztclOutput,
    .seek = null,
    .set_option = null,
    .get_option = null,
    .watch = null,
    .get_handle = null,
    .close2 = null,
    .block_mode = &ztclBlock,
    .flush = null,
    .handler = null,
    .wide_seek = null,
    .thread_action = null,
    .truncate = null,
};
