//! The flag of `vwait`: a trace of a variable that runs no script and only
//! marks a write or an unset.
//!
//! The entry stands first in the list of the traces of the variable
//! (`trace.zig`), so the flag is on before a script of another trace runs.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const interp = @import("interp/interp.zig");
const trace = @import("trace.zig");
const Error = interp.Error;
const Interp = interp.Interp;
const Value = @import("value.zig").Value;

/// The flag of a trace of `vwait`. With `counter`, its first set takes the
/// next number of the counter, so `vwait -extended` gives the events in
/// the order that they came, as the sequence of VwaitVarProc of
/// generic/tclEvent.c (Tcl 9.1) does.
pub const Flag = struct {
    on: bool = false,
    counter: ?*u32 = null,
    seq: u32 = 0,

    pub fn set(f: *Flag) void {
        if (f.on) return;
        f.on = true;
        if (f.counter) |c| {
            f.seq = c.*;
            c.* += 1;
        }
    }
};

/// Adds the trace of `vwait` to a variable of the current frame.
pub fn addFlag(it: *Interp, name: []const u8, flag: *Flag) Error!void {
    const base, const idx = Interp.splitName(name);
    if (idx != null) {
        if (try it.findVar(it.frame, base, false)) |cell| {
            const scalar = switch (cell.target().v) {
                .val, .owned => true,
                .traced => |t| t.inner == .val,
                else => false,
            };
            if (scalar) return it.failWord("TCL LOOKUP VARNAME", base, "can't trace \"{s}\": variable isn't array", .{name});
        }
    }
    const target = (try trace.targetOf(it, name, true)).?;
    // A flag runs no script: it only marks a write or an unset. So, as a
    // probe entry, it does not count in `Interp.traces.vars`, and the
    // compiled code of each other script stays on while `vwait` waits
    // (ztcl#2483). A store to the `.traced` cell takes the general path,
    // which sets the flag.
    const t = if (target.cell.v == .traced) target.cell.v.traced else try trace.tracedNew(it, target.cell, false);
    const copy: ?[]const u8 = if (target.idx) |i| try it.alloc().dupe(u8, i) else null;
    try t.list.insert(it.alloc(), 0, .{ .ops = trace.op_write | trace.op_unset, .cmd = Value.empty, .elem = copy, .flag = flag, .born = t.changes });
    t.changes +%= 1;
}

pub fn removeFlag(it: *Interp, name: []const u8, flag: *Flag) void {
    const target = (trace.targetOf(it, name, false) catch return) orelse return;
    const cell = target.cell;
    if (cell.v != .traced) return;
    const t = cell.v.traced;
    for (t.list.items, 0..) |tr, k| {
        if (tr.flag == flag) {
            _ = t.list.orderedRemove(k);
            t.changes +%= 1;
            break;
        }
    }
    if (t.list.items.len == 0) trace.drop(it, cell);
}
