//! The work of the hooks of the channels of a package on the side of
//! ztcl, for both paths: the native hooks (`native.zig`, with the
//! driver `cdrv.zig`) and the host operations of the WebAssembly
//! library (`zside.zig`, with the driver `wdrv.zig`, #2445).
//!
//! A name of the package is in modified UTF-8. Each function takes it
//! and gives back a name in the same form. `make` is the driver of the
//! path: a value with `fn make(self, it, name) Error!*zchan.Channel`
//! that makes the channel of ztcl of one layer.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const zchan = @import("../chan.zig");
const zside = @import("zside.zig");
const interp_mod = @import("../interp/interp.zig");
const Interp = interp_mod.Interp;
const Error = interp_mod.Error;

/// Makes the channel of ztcl of a layer with the name `name`. Gives
/// its name.
pub fn create(it: *Interp, name: []const u8, make: anytype) Error![]const u8 {
    const n = try zside.fromModified(it, name, true);
    const zc = try make.make(it, n);
    return zside.toModified(it, zc.name);
}

/// Gives channel `old` the name `new`. False when `new` is taken.
pub fn rename(it: *Interp, old: []const u8, new: []const u8) Error!bool {
    const o = try zside.fromModified(it, old, true);
    const n = try zside.fromModified(it, new, true);
    if (zchan.lookup(it, n) != null) return false;
    const c = zchan.release(it, o) orelse return false;
    c.name = n;
    try zchan.install(it, c);
    zchan.takeStd(it, c) catch {};
    return true;
}

pub fn unregister(it: *Interp, name: []const u8) Error!void {
    _ = zchan.release(it, try zside.fromModified(it, name, true));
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

/// The channel `name` goes to the name "\x00cext:" and the name, which
/// no script can give, and the new top layer gets a channel of ztcl
/// with the name and the options. Gives the hidden name.
pub fn stack(it: *Interp, name: []const u8, make: anytype) Error![]const u8 {
    const n = try zside.fromModified(it, name, true);
    const c = zchan.release(it, n) orelse return it.fail("can not find channel named \"{s}\"", .{n});
    const hidden = try std.fmt.allocPrint(it.alloc(), "\x00cext:{s}", .{n});
    c.name = hidden;
    try zchan.install(it, c);
    const zc = try make.make(it, n);
    copyOptions(c, zc);
    return zside.toModified(it, hidden);
}

/// The channel `name` of the top layer closes, and the channel `hidden`
/// below takes its name and its options.
pub fn unstack(it: *Interp, name: []const u8, hidden: []const u8) Error!void {
    const n = try zside.fromModified(it, name, true);
    const low = zchan.release(it, try zside.fromModified(it, hidden, true)) orelse return;
    if (zchan.lookup(it, n)) |top| {
        copyOptions(top, low);
        zchan.closeChan(it, top) catch {};
    }
    low.name = n;
    try zchan.install(it, low);
}

/// The record that `it` has of the channel of the name `name` of the
/// package. The state can be in the record of another heap.
pub fn peek(it: *Interp, name: []const u8) ?*zchan.Channel {
    return zchan.peek(it, zside.fromModified(it, name, true) catch return null);
}

/// The channel of ztcl of the name `name` of the package, with its state.
pub fn lookup(it: *Interp, name: []const u8) ?*zchan.Channel {
    return zchan.lookup(it, zside.fromModified(it, name, true) catch return null);
}
