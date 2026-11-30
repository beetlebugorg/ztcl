//! The hooks of the observe service (`observe.zig`) in the interpreter.
//!
//! The service lives above the core, so the core calls it through this
//! table: `Interp.init` and `Interp.initChild` call `added` at their
//! end, and `Interp.deinit` calls `removed` at its start. With no
//! service, each call is one atomic load of a null pointer and one
//! branch, and no hook runs on the path of a command: the service reads
//! the counters of each interpreter from its own thread.
//!
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Interp = @import("interp.zig").Interp;

pub const Hooks = struct {
    ctx: *anyopaque,
    add: *const fn (ctx: *anyopaque, it: *Interp) void,
    remove: *const fn (ctx: *anyopaque, it: *Interp) void,
};

/// The hooks of the running service, or null.
pub var hooks: std.atomic.Value(?*const Hooks) = .init(null);

pub inline fn added(it: *Interp) void {
    if (hooks.load(.acquire)) |h| h.add(h.ctx, it);
}

pub inline fn removed(it: *Interp) void {
    if (hooks.load(.acquire)) |h| h.remove(h.ctx, it);
}
