//! The limit of the open descriptors of a child interpreter.
//!
//! The descriptors belong to the whole process, so a child that opens
//! channels until the system refuses one also stops its parent: no `open`,
//! no `socket`, and no accept works then. So a safe interpreter has a
//! limit, `default` at first. The parent sets it with `interp limit PATH
//! channels -value N`, and a trusted child has none until the parent sets
//! one, as in Tcl.
//!
//! The limit of an interpreter holds for it and for all interpreters below
//! it together, so more interpreters give no more descriptors. A command
//! asks `room` before it opens anything. `room` goes up to the root, and at
//! each interpreter with a limit it counts the descriptors in the channel
//! tables of that tree. It keeps no counter: a channel can close, move to
//! another interpreter, or lose one of its ends in many places, and a
//! counter that misses one of them is wrong for good. The count is short,
//! as a tree with a limit has few channels.
//!
//! A child with files has its own descriptor of the root folder and of each
//! read-only folder. They count for the interpreters above it, so a child
//! cannot take the descriptors of the process with children of its own. For
//! the limit of the child itself they do not count: its parent gave them.
//!
//! A channel that `interp share` or `interp transfer` gives to a child
//! counts for the child, but the call never fails: the parent chose it.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const chan = @import("chan.zig");
const interp = @import("interp/interp.zig");
const Interp = interp.Interp;
const Error = interp.Error;

/// The limit of a new safe interpreter.
pub const default = 64;

/// The descriptors that `c` keeps open.
fn heldBy(c: *const chan.Channel) usize {
    if (c.mem or c.fd < 0) return 0;
    var n: usize = 0;
    if (!c.read_closed or c.wfd < 0) n += 1;
    if (c.wfd >= 0 and !c.write_closed) n += 1;
    if (c.err_fd >= 0) n += 1;
    // The other end of the pipe of a lookup (`dnsjob.zig`).
    if (c.dns_job != null) n += 1;
    return n;
}

/// The descriptors of the root folder and the read-only folders of `it`.
fn folders(it: *const Interp) usize {
    const root = it.fs.fd >= 0 and !@import("memfs.zig").isMem(it.fs.fd);
    return @intFromBool(root) + it.fs.ro.len;
}

/// An error of `it` when a new child of `parent` would pass a limit with
/// its own descriptors of the folders of `parent`.
pub fn roomForChild(it: *Interp, parent: *Interp) Error!void {
    const x = over(parent, folders(parent)) orelse return;
    return full(it, x, "couldn't create interpreter");
}

/// The descriptors of the channels of `it`, and all those of the
/// interpreters below it.
pub fn count(it: *Interp) usize {
    var n: usize = 0;
    for (it.chans.table.values()) |c| n += heldBy(c);
    var kids = it.children.valueIterator();
    while (kids.next()) |k| n += folders(k.*.it) + count(k.*.it);
    return n;
}

/// The interpreter whose limit `more` new descriptors of `it` would pass,
/// or null.
fn over(it: *Interp, more: usize) ?*Interp {
    var at: ?*Interp = it;
    while (at) |x| : (at = x.parent) {
        const max = x.chans.limit orelse continue;
        if (count(x) + more > max) return x;
    }
    return null;
}

/// True when `it` can open `more` descriptors.
pub fn has(it: *Interp, more: usize) bool {
    return over(it, more) == null;
}

/// An error that starts with `what` when `it` cannot open `more`
/// descriptors.
pub fn room(it: *Interp, more: usize, comptime what: []const u8, args: anytype) Error!void {
    const x = over(it, more) orelse return;
    const why = try std.fmt.allocPrint(it.alloc(), what, args);
    return full(it, x, why);
}

fn full(it: *Interp, x: *const Interp, why: []const u8) Error {
    return it.failCode("ZTCL LIMIT CHANNELS", "{s}: the interpreter has at most {d} open descriptors", .{ why, x.chans.limit.? });
}
