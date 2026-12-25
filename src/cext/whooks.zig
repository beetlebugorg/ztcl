//! The hooks of the channels of a package in the WebAssembly library
//! (#2445), on the side of the package: the form of the native hooks
//! (`native.zig`) for a package in its own module.
//!
//! Each hook is a host operation of ztcl (`host.Op.link_*`), which makes
//! or moves the channel of ztcl of a layer. That channel calls the procs
//! of the layer back through `chanops.zig`. A layer crosses as its
//! address in the memory of the package, in decimal.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const host = @import("host.zig");
const obj = @import("obj.zig");
const cchan = @import("chan.zig");

const gpa = std.heap.c_allocator;
const can_seek = @import("chanops.zig").can_seek;

/// Sets the hooks of `chan.zig`. The library has no descriptors, so a
/// channel of a descriptor stays the package's own.
pub fn install() void {
    if (cchan.hooks != null) return;
    cchan.hooks = .{ .register = &register, .unregister = &unregister, .stack = &stack, .unstack = &unstack, .adopt = &adopt, .create = &create, .rename = &rename, .notify = &notify };
}

/// The text of the last `replyText`.
var name_buf: std.ArrayList(u8) = .empty;

/// The text of the reply of the last host operation. It stays until the
/// next hook, and `chan.zig` copies it before that (`Hooks`).
fn replyText() ?[]const u8 {
    const o = host.objOf(host.reply);
    obj.incr(o);
    defer obj.decr(o);
    name_buf.clearRetainingCapacity();
    name_buf.appendSlice(gpa, obj.text(o)) catch return null;
    return name_buf.items;
}

fn num(buf: []u8, n: anytype) []const u8 {
    return std.fmt.bufPrint(buf, "{d}", .{n}) catch unreachable;
}

/// The events that the layer can have, and `can_seek` when its type has
/// a seek proc: a read of ztcl then flushes the output first.
fn maskOf(c: *cchan.Channel) i64 {
    const seeks = c.type.seek != null or (cchan.versionOf(c.type) >= 3 and c.type.wide_seek != null);
    return @as(i64, c.mask) | if (seeks) @as(i64, can_seek) else 0;
}

fn make(handle: u32, op: host.Op, name: []const u8, c: *cchan.Channel) ?[]const u8 {
    var b1: [24]u8 = undefined;
    var b2: [24]u8 = undefined;
    if (host.callHandle(handle, op, &.{ name, num(&b1, @intFromPtr(c)), num(&b2, maskOf(c)) }) != 0) return null;
    return replyText();
}

fn create(handle: u32, name: []const u8, c: *cchan.Channel) ?[]const u8 {
    return make(handle, .link_create, name, c);
}

fn register(handle: u32, name: []const u8, st: *cchan.State) ?[]const u8 {
    return make(handle, .link_create, name, st.top);
}

fn stack(handle: u32, name: []const u8, top: *cchan.Channel) ?[]const u8 {
    return make(handle, .link_stack, name, top);
}

fn rename(handle: u32, old: []const u8, new: []const u8) bool {
    if (host.callHandle(handle, .link_rename, &.{ old, new }) != 0) return false;
    const t = replyText() orelse return false;
    return std.mem.eql(u8, t, "1");
}

fn unregister(handle: u32, name: []const u8) void {
    _ = host.callHandle(handle, .link_drop, &.{name});
}

fn unstack(handle: u32, name: []const u8, hidden: []const u8) void {
    _ = host.callHandle(handle, .link_unstack, &.{ name, hidden });
}

fn notify(c: *cchan.Channel, mask: c_int) void {
    const l = c.link orelse return;
    var b: [24]u8 = undefined;
    _ = host.callHandle(l.handle, .link_notify, &.{ l.name, num(&b, mask) });
}

fn adopt(_: u32, _: c_int, _: c_int, _: bool) ?[]const u8 {
    return null;
}
