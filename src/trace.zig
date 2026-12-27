//! The `trace` command: variable, command, and execution traces.
//!
//! A traced variable has the cell form `.traced`. The fast paths of the
//! bytecode test for `.val`, so a read of a traced cell goes to the
//! general path, and the general path runs the traces. While any
//! variable has a trace, the inline forms of the bytecode are off.
//!
//! A command with an execution trace has a wrapper as its function.
//! A call of an untraced command has no added cost.
//!
//! An `enterstep` or `leavestep` trace is a hook of the interp (see
//! `ExecHook`) for the time of a call of its command: each command
//! inside the call runs the trace before it and after it, at each
//! level. `Interp.compact` drops all traces.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("interp/interp.zig");
const state = @import("interp/state.zig");
const value = @import("value.zig");
const Value = value.Value;
const Interp = interp.Interp;
const Cmd = interp.Cmd;
const Error = interp.Error;
const Var = interp.Var;
const cmds = @import("cmds.zig");
const coro = @import("coro.zig");
const probe = @import("probe.zig");

pub const op_read: u8 = 1;
pub const op_write: u8 = 2;
pub const op_unset: u8 = 4;
pub const op_array: u8 = 8;

pub const VarTrace = struct {
    ops: u8,
    cmd: Value,
    /// The index of a trace on one element, or null.
    elem: ?[]const u8 = null,
    /// The letters of a trace from `trace variable`, or null.
    old: ?[]const u8 = null,
    /// A trace of `vwait`: a write or an unset sets the flag and runs
    /// no script. `trace info` does not list it.
    flag: ?*Flag = null,
    /// A probe (`probe.Probe`): an operation runs the probe and no
    /// script. `trace info` does not list it, and it uses no compute
    /// units.
    probe: ?*anyopaque = null,
    /// A command value (`interp.callTarget`): the trace calls it with
    /// the words of the operation, with no script. A trace of a C
    /// package has one. `trace info` does not list it, as Tcl does not
    /// list a trace of C.
    target: ?*interp.Command = null,
    /// `Traced.changes` at the insert: it names the trace in its list.
    born: u32 = 0,
};

const Active = struct {
    idx: ?[]const u8,
    next: ?*Active,
    /// A trace of the event unset the whole variable.
    wiped: bool = false,
    /// The event is the unset of an element with no value.
    unset: bool = false,

    /// Whether the event is one of `idx`, or `idx` is the whole variable.
    fn meets(l: *const Active, idx: ?[]const u8) bool {
        const i = idx orelse return true;
        return l.idx != null and eql(l.idx.?, i);
    }
};

pub const Traced = struct {
    inner: union(enum) { undef, val: Value, arr: *interp.ArrayMap } = .undef,
    list: std.ArrayList(VarTrace) = .empty,
    /// Goes up at each change of `list`. A run of the traces checks that
    /// a trace is still in the list only after a change.
    changes: u32 = 0,
    /// The runs of traces that are active now, newest first. A trace
    /// does not run again for the same element, or for the whole
    /// variable, while one runs for it. A trace of another element runs,
    /// as in Tcl, where each element has its own flag (tclTrace.c,
    /// TclCallVarTraces).
    busy: ?*Active = null,
    /// `wiped` of the event that ended last. A read and a write check it
    /// after their traces (trace-16.7, trace-16.14).
    wiped: bool = false,
    /// The cell of `tcl_precision`. A write sets the print precision,
    /// and an unset keeps the value. It does not turn the inline forms
    /// off, because a store to a `.traced` cell uses the general path.
    precision: bool = false,
    /// The print precision of the cell. A child reads and writes the
    /// value of the cell of its root interp (`from_parent`).
    prec: u8 = 0,
    /// The cell of a child: the value is the one of the root interp,
    /// and the variable has no value until its first read or write, as
    /// a variable of Tcl that only a trace makes.
    from_parent: bool = false,
    /// The cell counts in `Interp.traces.vars`. A cell with only probe
    /// entries does not count, so the inline forms stay on. A store to
    /// a `.traced` cell uses the general path.
    counted: bool = true,
    /// The count of probe entries in `list`.
    probes: u32 = 0,
    /// The family of the array `env` (`envshare.zig`): a write or an
    /// unset of an element reaches the other interps of the family.
    env: ?*@import("envshare.zig").Family = null,
    /// A constant of `const` (TIP 677). A write is an error. The cell
    /// keeps the form `.traced` with an empty `list`, so each store
    /// uses the general path and finds this flag.
    constant: bool = false,
};

/// Makes the variable `tcl_precision`.
pub fn installPrecision(it: *Interp) std.mem.Allocator.Error!void {
    const cell = (try it.findVar(&it.global, "tcl_precision", true)).?;
    const t = try it.alloc().create(Traced);
    // A child has its own variable with the value of its root interp,
    // so each sees the writes of the other. The variable shows in
    // `info globals` only after a read or a write, as in Tcl.
    if (it.parent) |p| if (try p.findVar(&p.global, "tcl_precision", false)) |pc| {
        if (pc.v == .traced and pc.v.traced.precision) {
            t.* = .{ .precision = true, .from_parent = true };
            cell.v = .{ .traced = t };
            return;
        }
    };
    t.* = .{ .inner = .{ .val = .{ .int = 0 } }, .precision = true };
    cell.v = .{ .traced = t };
}

fn setPrecision(it: *Interp, t: *Traced, old: @FieldType(Traced, "inner"), v: Value) Error!void {
    if (it.is_safe) {
        t.inner = old;
        return it.fail("can't set \"tcl_precision\": can't modify precision from a safe interpreter", .{});
    }
    const n: ?i64 = v.asInt();
    if (n == null or n.? < 0 or n.? > 17) {
        t.inner = old;
        return it.fail("can't set \"tcl_precision\": improper value for precision", .{});
    }
    t.prec = @intCast(n.?);
    if (t.from_parent) rootCell(it).prec = t.prec;
    it.precision = t.prec;
    value.precision = t.prec;
}

/// The cell of `tcl_precision` that holds the value for `it`: the one
/// of the nearest interp up the parents whose cell is its own.
fn rootCell(it: *Interp) *Traced {
    var at: ?*Interp = it;
    var last: ?*Traced = null;
    while (at) |x| : (at = x.parent) {
        const c = (x.findVar(&x.global, "tcl_precision", false) catch null) orelse break;
        if (c.v != .traced or !c.v.traced.precision) break;
        last = c.v.traced;
        if (!c.v.traced.from_parent) return c.v.traced;
    }
    return last.?;
}

/// The print precision of the interp. It comes from the shared cell of
/// `tcl_precision`, so a write in a child shows in the parent.
pub fn currentPrecision(it: *Interp) u8 {
    const c = (it.findVar(&it.global, "tcl_precision", false) catch return it.precision) orelse return it.precision;
    if (c.v == .traced and c.v.traced.precision) {
        const t = c.v.traced;
        return if (t.from_parent) rootCell(it).prec else t.prec;
    }
    return it.precision;
}

/// A command or an execution trace. `target` is a command value
/// (`interp.callTarget`) of a C package, which runs in place of `cmd`.
/// A run of the traces of a list keeps the addresses of its traces, and
/// a script of a trace can remove each of them.
const ExecTrace = struct {
    ops: u8,
    cmd: Value,
    target: ?*interp.Command = null,
    /// The script runs now, or the hook of a step trace does. A trace
    /// does not run inside itself, but another trace of the command does.
    busy: bool = false,
    /// The trace is no longer on the command.
    gone: bool = false,
    /// The place of the trace in the order of `trace add`.
    order: u32 = 0,
};
pub const CmdTraces = struct {
    /// Rename (1) and delete (2) traces, newest first.
    cmds: std.ArrayList(*ExecTrace) = .empty,
    /// Enter (1), leave (2), enterstep (4), and leavestep (8) traces.
    execs: std.ArrayList(*ExecTrace) = .empty,
    /// The function of the command under the wrapper.
    orig: ?@FieldType(interp.Command, "impl") = null,
    /// The events of `cmds` that run now, with the bits of `ops`.
    busy: u8 = 0,
    /// The count of probes on the command (`probe.zig`).
    probes: u32 = 0,
};

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

fn opName(op: u8) []const u8 {
    return switch (op) {
        op_read => "read",
        op_write => "write",
        op_unset => "unset",
        else => "array",
    };
}

fn oldLetter(op: u8) []const u8 {
    return switch (op) {
        op_read => "r",
        op_write => "w",
        op_unset => "u",
        else => "a",
    };
}

/// The result, the return code, and the error of the interpreter. A trace
/// can run while a command returns a code or an error, such as the unset
/// trace of a local, and its script must not change them.
pub const State = struct {
    result: Value,
    ret_code: interp.ReturnCode,
    ret_level: u32,
    ret_opts: []const Value,
    ok_opts: []const Value,
    err: @FieldType(Interp, "err"),

    /// Saves the state, and gives the script a state with no error.
    pub fn take(it: *Interp) State {
        const s: State = .{ .result = it.result, .ret_code = it.ret_code, .ret_level = it.ret_level, .ret_opts = it.ret_opts, .ok_opts = it.ok_opts, .err = it.err };
        it.result = Value.empty;
        it.err.active = false;
        it.err.info = .empty;
        it.err.stack = .empty;
        it.err.skip_info = false;
        it.endEvaluation();
        return s;
    }

    /// `back` for an error that no script can catch, such as the end of the
    /// compute limit: the message and the code stay.
    fn stop(s: *const State, it: *Interp, e: Error) Error {
        const result = it.result;
        const code = it.err.code;
        s.back(it);
        it.result = result;
        it.err.code = code;
        return e;
    }

    pub fn back(s: *const State, it: *Interp) void {
        it.result = s.result;
        it.ret_code = s.ret_code;
        it.ret_level = s.ret_level;
        it.ret_opts = s.ret_opts;
        it.ok_opts = s.ok_opts;
        it.err = s.err;
    }
};

/// Runs the script `cmd word...` in the current frame, with no change of
/// the state of the interpreter around it.
fn runScript(it: *Interp, cmd: Value, words: []const []const u8) Error!void {
    // The caller keeps state on this native stack, so a coroutine cannot
    // yield in the script, as in Tcl.
    coro.hold(it, 1);
    defer coro.hold(it, -1);
    const a = it.alloc();
    var text: std.ArrayList(u8) = .empty;
    var held: ?Value = null;
    if (it.holdsCommandValue(cmd)) {
        // A command value runs with the trace words as more words of a
        // list, so its text is never parsed (#2400).
        var items: std.ArrayList(Value) = .empty;
        if (cmd == .list) try items.appendSlice(a, cmd.list.items()) else try items.append(a, cmd);
        for (words) |w| try items.append(a, .{ .str = w });
        held = try value.newList(a, items.items);
    } else {
        try text.appendSlice(a, try it.str(cmd));
        for (words) |w| {
            try text.append(a, ' ');
            try value.appendElement(a, &text, w, true);
        }
    }
    const script = if (held) |h| try it.listScript(h) else try it.compile(text.items);
    it.result = try it.evalScript(script);
}

/// The error trace of a trace script that ended with the code of `e`: its
/// `errorInfo`, or its result when the code is not an error.
fn scriptInfo(it: *Interp, e: Error) Error![]const u8 {
    if (e == error.TclError and it.err.active and it.err.info.items.len > 0) return it.alloc().dupe(u8, it.err.info.items);
    return it.str(it.result);
}

/// Runs the script `cmd word...` of a trace of a variable or of a rename.
/// Keeps the state of the interpreter. Returns null for the code ok. Each
/// other code, such as `break`, is an error of the trace, as in Tcl: the
/// return value is the result of the script, and `Traces.info` has its
/// error trace.
fn runHook(it: *Interp, cmd: Value, words: []const []const u8) Error!?[]const u8 {
    const saved: State = .take(it);
    runScript(it, cmd, words) catch |e| {
        if (e == error.OutOfMemory or (e == error.TclError and it.uncatchable())) return saved.stop(it, e);
        const msg = try it.str(it.result);
        it.traces.info = try scriptInfo(it, e);
        saved.back(it);
        return msg;
    };
    saved.back(it);
    return null;
}

/// Runs the script of the execution trace `tr` for the command `text`,
/// with the step traces off. Gives the result of the script, and keeps the
/// state of the interpreter. Each code but ok goes to the caller of the
/// command, as in Tcl: `continue` in an `enter` trace skips the command and
/// goes on with the loop around it. The error trace is the one of the
/// script and the line `(enter trace on "foo")`.
fn execScript(it: *Interp, tr: *ExecTrace, kind: enum { enter, leave }, text: []const u8, words: []const []const u8) Error!Value {
    const saved: State = .take(it);
    it.traces.quiet += 1;
    tr.busy = true;
    defer {
        it.traces.quiet -= 1;
        tr.busy = false;
    }
    runScript(it, tr.cmd, words) catch |e| {
        if (e == error.OutOfMemory or (e == error.TclError and it.uncatchable())) return saved.stop(it, e);
        if (e != error.TclError) return e;
        const info = try scriptInfo(it, e);
        const a = it.alloc();
        it.err.info = .empty;
        try it.err.info.appendSlice(a, info);
        try it.err.info.print(a, "\n    ({s} trace on \"{s}\")", .{ @tagName(kind), text });
        it.err.active = true;
        it.endEvaluation();
        // The traced command adds no line of its own.
        it.err.skip_info = true;
        return e;
    };
    const out = it.result;
    saved.back(it);
    return out;
}

/// The number of the return code of `e`, or null for an error that is no
/// return code.
fn codeOf(it: *Interp, e: Error) ?i64 {
    return switch (e) {
        error.TclError => 1,
        error.TclReturn => 2,
        error.TclBreak => 3,
        error.TclContinue => 4,
        error.TclCustom => it.err.custom_code,
        else => null,
    };
}

/// Runs the command value `c` with the words `words`, as `runHook` runs
/// a script: it keeps the result of the interpreter, and gives the
/// error message, or null.
fn runTarget(it: *Interp, c: *interp.Command, words: []const []const u8) Error!?[]const u8 {
    coro.hold(it, 1);
    defer coro.hold(it, -1);
    const a = it.alloc();
    const argv = try a.alloc(Value, words.len + 1);
    argv[0] = .{ .str = c.name };
    for (words, argv[1..]) |w, *v| v.* = .{ .str = w };
    const saved = it.result;
    const saved_code = it.err.code;
    _ = interp.callTarget(it, c, argv) catch |e| switch (e) {
        error.OutOfMemory => return e,
        error.TclError => {
            const msg = try it.str(it.result);
            if (it.uncatchable()) return e;
            it.result = saved;
            it.err.code = saved_code;
            return msg;
        },
        else => {},
    };
    it.result = saved;
    it.err.code = saved_code;
    return null;
}

/// Adds a trace with the command value `c` (`interp.callTarget`) to the
/// variable `name`, for the operations `ops`. A C package makes such a
/// trace with `Tcl_TraceVar2`.
pub fn addTarget(it: *Interp, name: []const u8, ops: u8, c: *interp.Command) Error!void {
    try varAdd(it, name, ops, Value.empty, null);
    const target = (try targetOf(it, name, false)).?;
    target.cell.v.traced.list.items[0].target = c;
}

/// Removes the trace of `addTarget` with the operations `ops` and the
/// command value that `match` accepts. Gives the command value, or
/// null when the variable has no such trace.
pub fn removeTarget(it: *Interp, name: []const u8, ops: u8, ctx: anytype, comptime match: fn (@TypeOf(ctx), *interp.Command) bool) Error!?*interp.Command {
    const target = try targetOf(it, name, false) orelse return null;
    const cell = target.cell;
    if (cell.v != .traced) return null;
    const t = cell.v.traced;
    for (t.list.items, 0..) |tr, k| {
        const c = tr.target orelse continue;
        if (tr.ops != ops or (tr.elem == null) != (target.idx == null)) continue;
        if (target.idx) |i| if (!eql(tr.elem.?, i)) continue;
        if (!match(ctx, c)) continue;
        _ = t.list.orderedRemove(k);
        t.changes +%= 1;
        settle(it, cell);
        return c;
    }
    return null;
}

/// Runs the traces of an operation, newest first: the traces of the
/// whole array, then those of the element, as in Tcl. An error of an
/// unset trace does not stop the others.
fn fire(it: *Interp, t: *Traced, name: []const u8, idx: ?[]const u8, op: u8) Error!?[]const u8 {
    return fireOf(it, t, name, idx, op, false);
}

/// `fire`. With `elem_only`, the traces of the whole array do not run.
fn fireOf(it: *Interp, t: *Traced, name: []const u8, idx: ?[]const u8, op: u8, elem_only: bool) Error!?[]const u8 {
    it.dropElem();
    // The name of an element link applies to this event only. A script
    // that the trace runs starts with no such name.
    const shown = it.traces.shown;
    it.traces.shown = null;
    // `TCL_GLOBAL_ONLY` of a C call looks at the global level. The scripts
    // of the traces run in the frame of the caller.
    const home = it.traces.home;
    const level = .{ .frame = it.frame, .space = it.ns };
    if (home) |h| {
        it.traces.home = null;
        it.frame = h.frame;
        it.setNs(h.space);
    }
    defer if (home != null) {
        it.traces.home = home;
        it.frame = level.frame;
        it.setNs(level.space);
    };
    t.wiped = false;
    // While the traces of the whole array run, an element access skips
    // the traces of the array, as in TclCallVarTraces (generic/tclTrace.c).
    var skip_whole = false;
    // Tcl 8.6 does not know the array of an element link, so the link runs
    // only the traces of the element.
    const alone = elem_only or (shown != null and !it.tcl9());
    var link = t.busy;
    while (link) |l| : (link = l.next) {
        if (l.idx == null) {
            if (idx == null) return null;
            skip_whole = true;
        } else if (idx != null and !l.unset and eql(l.idx.?, idx.?)) return null;
    }
    var mine: Active = .{ .idx = idx, .next = t.busy };
    t.busy = &mine;
    defer {
        t.busy = mine.next;
        t.wiped = mine.wiped;
    }
    try cmds.chargeEntries(it, t.list.items.len - t.probes);
    var snapshot = try it.alloc().dupe(VarTrace, t.list.items);
    var changes = t.changes;
    var meter: cmds.Meter = .{};
    for ([_]bool{ false, true }) |elem_pass| {
        // A trace of the array can add a trace of the element. It runs for
        // the same event, as in Tcl.
        if (elem_pass and t.changes != changes) {
            try cmds.chargeEntries(it, t.list.items.len - t.probes);
            snapshot = try it.alloc().dupe(VarTrace, t.list.items);
            changes = t.changes;
        }
        for (snapshot) |tr| {
            if (tr.ops & op == 0) continue;
            if ((tr.elem != null) != elem_pass) continue;
            if ((skip_whole or alone) and tr.elem == null and tr.flag == null and tr.probe == null) continue;
            if (tr.elem) |e| {
                const i = idx orelse continue;
                if (!eql(e, i)) continue;
            }
            // A trace can remove a later trace of the same variable. With no
            // change of the list, each trace of the snapshot is still there.
            if (tr.probe) |p| {
                // A probe uses no compute units, so it skips the meter.
                if (t.changes != changes and !stillProbe(t, p)) continue;
                probe.fireVar(it, p, name, idx, op, if (op == op_unset) null else innerValue(t, idx));
                continue;
            }
            if (t.changes != changes) {
                try meter.add(it, t.list.items.len *| cmds.entry_units);
                if (!still(t, tr)) continue;
            }
            if (tr.flag) |f| {
                f.set();
                continue;
            }
            // A trace with an empty command runs no script, as in Tcl.
            if (tr.target == null and (try it.str(tr.cmd)).len == 0) continue;
            const word = if (tr.old != null) oldLetter(op) else opName(op);
            const words = [_][]const u8{ shown orelse name, if (shown != null and !it.tcl9()) "" else idx orelse "", word };
            const out = if (tr.target) |c| try runTarget(it, c, &words) else try runHook(it, tr.cmd, &words);
            if (out) |msg| {
                if (op != op_unset) return msg;
                it.traces.info = null;
            }
        }
    }
    return null;
}

/// Whether the unset traces of element `i`, which has no value, run now.
fn unsetting(t: *const Traced, i: []const u8) bool {
    var link = t.busy;
    while (link) |l| : (link = l.next) if (l.unset and l.meets(i)) return true;
    return false;
}

/// Whether element `i` has an array trace of its own.
fn hasArrayTrace(t: *const Traced, i: []const u8) bool {
    for (t.list.items) |tr| if (tr.ops & op_array != 0) if (tr.elem) |e| if (eql(e, i)) return true;
    return false;
}

fn stillProbe(t: *const Traced, p: *anyopaque) bool {
    for (t.list.items) |x| if (x.probe == p) return true;
    return false;
}

/// The value of a traced cell, or of its element `idx`, with no trace.
fn innerValue(t: *const Traced, idx: ?[]const u8) ?Value {
    return switch (t.inner) {
        .val => |v| if (idx == null) v else null,
        .arr => |m| if (idx) |i| m.get(i) else null,
        .undef => null,
    };
}

fn still(t: *const Traced, tr: VarTrace) bool {
    for (t.list.items) |x| {
        if (x.born == tr.born) return true;
    }
    return false;
}

fn fullName(it: *Interp, name: []const u8, idx: ?[]const u8) Error![]const u8 {
    if (idx) |i| return std.fmt.allocPrint(it.alloc(), "{s}({s})", .{ name, i });
    return name;
}

// ---- The variable operations of the interpreter ----

pub fn read(it: *Interp, cell: *Var, name: []const u8, idx: ?[]const u8) Error!Value {
    it.dropElem();
    const t = cell.v.traced;
    const shown = it.traces.shown;
    if (t.precision and idx == null) {
        // The value of the root interp, as the read trace of Tcl gives.
        t.inner = .{ .val = .{ .int = rootCell(it).prec } };
    }
    // An element of a variable that is not an array has no trace to run.
    if (idx != null and t.inner != .arr) return peek(it, cell, name, idx, shown);
    if (try fire(it, t, name, idx, op_read)) |msg| {
        return traceFail(it, "read", "can't read", shown orelse name, if (shown == null) idx else null, msg);
    }
    // A trace that unset the array and made the element again leaves the
    // reader with the old element, which is gone (trace-16.7). An element
    // that a trace unset alone is the same variable when it is made again.
    // This
    // follows TclPtrGetVarIdx (generic/tclVar.c), which checks the Var
    // after the read traces.
    const gone = idx != null and t.wiped;
    const remade = gone and cell.v != .traced and blk: {
        const now = (it.findVar(it.frame, name, false) catch null) orelse break :blk false;
        break :blk now.v == .arr or now.v == .traced;
    };
    if (gone and ((cell.v == .traced and t.inner == .arr) or remade)) {
        return it.readFail(.read, name, "can't read \"{s}({s})\": no such element in array", .{ name, idx.? });
    }
    return peek(it, cell, name, idx, shown);
}

/// `info exists` of a cell with traces, or of a link to an element of an
/// array with traces. The read traces run first, as in Tcl: they can make
/// or unset the variable. An error of a trace is dropped.
pub noinline fn exists(it: *Interp, cell: *Var, name: []const u8, idx: ?[]const u8) Error!bool {
    if (cell.v == .elem) {
        const e = cell.v.elem;
        if (e.dead or e.array.v != .traced or idx != null) return idx == null and cell.exists();
        it.traces.shown = name;
        defer it.traces.shown = null;
        // Through a link, only the traces of the element run, as in Tcl.
        // The trace can delete the array of the link.
        return try existsIn(it, e.array, e.name, e.index, true) and !e.dead;
    }
    return existsIn(it, cell, name, idx, false);
}

fn existsIn(it: *Interp, cell: *Var, name: []const u8, idx: ?[]const u8, elem_only: bool) Error!bool {
    const t = cell.v.traced;
    // The read trace of `tcl_precision` makes the variable.
    if (t.precision and t.inner == .undef) _ = try read(it, cell, name, null);
    if (idx == null or t.inner == .arr) {
        _ = try fireOf(it, t, name, idx, op_read, elem_only);
        it.traces.info = null;
    }
    // The script can end the traced form of the cell, so the test reads the
    // cell again.
    const i = idx orelse return cell.exists();
    return switch (cell.v) {
        .arr => |m| m.contains(i),
        .traced => |now| now.inner == .arr and now.inner.arr.contains(i),
        else => false,
    };
}

/// The value after the traces, with no trace run.
fn peek(it: *Interp, cell: *Var, name: []const u8, idx: ?[]const u8, shown: ?[]const u8) Error!Value {
    it.dropElem();
    if (cell.v != .traced) {
        if (idx) |i| {
            if (shown) |l| if (cell.v != .arr or interp.elemOrDefault(cell.v.arr, i) == null) {
                return it.readFail(.lookup, l, "can't read \"{s}\": no such variable", .{l});
            };
            if (cell.v == .arr) {
                if (interp.elemOrDefault(cell.v.arr, i)) |v| return v;
                return it.readFail(.read, name, "can't read \"{s}({s})\": no such element in array", .{ name, i });
            }
            return it.readFail(.lookup_elem, name, "can't read \"{s}({s})\": no such variable", .{ name, i });
        }
        if (cell.v == .val) return cell.v.val;
        if (cell.v == .arr) return it.readFail(.read, name, "can't read \"{s}\": variable is array", .{name});
        // A cell with no value and no trace is a variable that Tcl
        // removes, so the read is a lookup that finds no variable.
        return it.readFail(.lookup, name, "can't read \"{s}\": no such variable", .{name});
    }
    const t = cell.v.traced;
    if (idx) |i| switch (t.inner) {
        .arr => |m| {
            if (interp.elemOrDefault(m, i)) |v| return v;
            if (shown) |l| return it.readFail(.lookup, l, "can't read \"{s}\": no such variable", .{l});
            if (t.env != null) {
                // The names of the environment of Windows have no case, so
                // env(windir) finds WINDIR there, as in Tcl (cmdAH-25.3.1).
                if (comptime @import("builtin").os.tag == .windows) {
                    var iter = m.iterator();
                    while (iter.next()) |kv| if (std.ascii.eqlIgnoreCase(kv.key_ptr.*, i)) return kv.value_ptr.*;
                }
                // A name that the environment does not have is no variable,
                // as the trace of `env` says in Tcl (env-11.0).
                return it.readFail(.read, name, "can't read \"{s}({s})\": no such variable", .{ name, i });
            }
            return it.readFail(.read, name, "can't read \"{s}({s})\": no such element in array", .{ name, i });
        },
        .val => return it.readFail(.lookup_elem, name, "can't read \"{s}({s})\": variable isn't array", .{ name, i }),
        .undef => return it.readFail(.lookup_elem, name, "can't read \"{s}({s})\": no such variable", .{ name, i }),
    };
    return switch (t.inner) {
        .val => |v| v,
        .arr => it.readFail(.read, name, "can't read \"{s}\": variable is array", .{name}),
        .undef => it.readFail(.read, name, "can't read \"{s}\": no such variable", .{name}),
    };
}

/// A read for `incr`, `lappend`, and the commands of `dict`: a variable
/// with no value gives null, and so does a read trace that fails. The read
/// of an element makes the array, as in Tcl.
pub fn readForChange(it: *Interp, cell: *Var, name: []const u8, idx: ?[]const u8) Error!?Value {
    it.dropElem();
    const t = cell.v.traced;
    // A scalar has no element, so no trace runs.
    if (idx != null and t.inner == .val) return null;
    if (idx != null and t.inner == .undef) t.inner = .{ .arr = try interp.newArray(it.alloc()) };
    if (try fire(it, t, name, idx, op_read)) |_| {
        it.traces.info = null;
        return null;
    }
    return optional(cell, t, idx);
}

/// A read that gives null for a variable with no value.
pub fn readOpt(it: *Interp, cell: *Var, name: []const u8, idx: ?[]const u8) Error!?Value {
    it.dropElem();
    const t = cell.v.traced;
    if (try fire(it, t, name, idx, op_read)) |msg| {
        return traceFail(it, "read", "can't read", name, idx, msg);
    }
    return optional(cell, t, idx);
}

fn optional(cell: *const Var, t: *const Traced, idx: ?[]const u8) ?Value {
    if (cell.v != .traced) return null;
    return switch (t.inner) {
        .val => |v| if (idx == null) v else null,
        .arr => |m| if (idx) |i| interp.elemOrDefault(m, i) else null,
        .undef => null,
    };
}

pub fn write(it: *Interp, cell: *Var, name: []const u8, idx: ?[]const u8, v: Value) Error!void {
    it.dropElem();
    const t = cell.v.traced;
    if (t.constant and idx == null) return it.failCode("TCL WRITE VARNAME", "can't set \"{s}\": variable is a constant", .{name});
    if (idx) |i| {
        switch (t.inner) {
            .undef => {
                const m = try interp.newArray(it.alloc());
                t.inner = .{ .arr = m };
            },
            .arr => {},
            .val => return it.failWords(&.{ "TCL", "LOOKUP", "VARNAME", name }, "can't set \"{s}({s})\": variable isn't array", .{ name, i }),
        }
        try interp.setElem(t.inner.arr, it.alloc(), i, v);
        if (t.env) |fam| {
            // Windows keeps no variable with an empty name or an empty
            // value, so such a write unsets the element, as in Tcl there
            // (env-5.5, env-11.0).
            const windows = comptime @import("builtin").os.tag == .windows;
            if (windows and (i.len == 0 or (try it.str(v)).len == 0)) {
                _ = try unsetElem(it, t, name, i, false);
            } else try @import("envshare.zig").wrote(it, fam, i, v);
        }
    } else {
        if (t.inner == .arr) return it.failCode("TCL WRITE VARNAME", "can't set \"{s}\": variable is array", .{name});
        const old = t.inner;
        t.inner = .{ .val = v };
        if (t.precision) try setPrecision(it, t, old, v);
    }
    const shown = it.traces.shown;
    if (try fire(it, t, name, idx, op_write)) |msg| {
        return traceFail(it, "write", "can't set", shown orelse name, if (shown == null) idx else null, msg);
    }
    const empty_now = cell.v == .undef or (cell.v == .traced and cell.v.traced.inner == .undef);
    it.traces.write_wiped = t.wiped and (idx != null or empty_now);
}

/// The value of a traced variable after a write, for the result of `set`.
pub fn after(it: *Interp, cell: *Var, name: []const u8, idx: ?[]const u8) Error!Value {
    // A write trace that unsets the variable leaves no value: the
    // command that wrote gives the empty string (trace-16.8), as in
    // TclPtrSetVarIdx (generic/tclVar.c).
    if (cell.v != .traced) return peek(it, cell, name, idx, null) catch |e| {
        if (e == error.TclError and cell.v == .undef) return Value.empty;
        return e;
    };
    const t = cell.v.traced;
    if (innerValue(t, idx) == null and !(t.inner == .arr and idx == null)) return Value.empty;
    return peek(it, cell, name, idx, null);
}

pub fn unset(it: *Interp, cell: *Var, name: []const u8, idx: ?[]const u8) Error!bool {
    it.dropElem();
    const t = cell.v.traced;
    if (t.precision) return true;
    if (idx) |i| return unsetElem(it, t, name, i, false);
    var link = t.busy;
    while (link) |l| : (link = l.next) l.wiped = true;
    const existed = t.inner != .undef;
    // `unset env` removes the interp from the family of `env` (env-5.2).
    if (t.env) |fam| {
        t.env = null;
        @import("envshare.zig").leave(it, fam);
    }
    // All traces go away before they run. A trace can add a new one.
    var gone: Traced = .{ .inner = t.inner };
    gone.list = t.list;
    t.list = .empty;
    t.changes +%= 1;
    // A link to an element of the array now refers to a deleted array
    // (trace-16.6).
    if (t.inner == .arr) it.arrayGone(cell);
    t.inner = .undef;
    drop(it, cell);
    gone.inner = .undef;
    // The traces of the array run first, then the unset traces of each
    // traced element, with the name of the element, as in Tcl. The
    // elements go in the order of their first trace. The names come
    // from a copy, as each run takes the traces of its element out of
    // the list.
    var names: std.ArrayList([]const u8) = .empty;
    var k = gone.list.items.len;
    while (k > 0) {
        k -= 1;
        const tr = gone.list.items[k];
        const e = tr.elem orelse continue;
        if (tr.ops & op_unset == 0) continue;
        var dup = false;
        for (names.items) |x| if (eql(x, e)) {
            dup = true;
        };
        if (!dup) try names.append(it.alloc(), e);
    }
    _ = try fire(it, &gone, name, null, op_unset);
    for (names.items) |e| try fireElemUnset(it, &gone, name, e, false);
    return existed;
}

/// Unsets element `i` of the array `t`. With `swap`, the last element takes
/// its place, so the cost does not grow with the array.
pub fn unsetElem(it: *Interp, t: *Traced, name: []const u8, i: []const u8, swap: bool) Error!bool {
    if (t.inner != .arr) return false;
    if (!if (swap) t.inner.arr.swapRemove(i) else t.inner.arr.orderedRemove(i)) {
        // A missing element with a trace still runs its unset traces,
        // as in Tcl, where the trace keeps a place for the element.
        try fireElemUnset(it, t, name, i, true);
        return false;
    }
    if (t.env) |fam| @import("envshare.zig").removed(it, fam, i);
    // The traces of the element go away before they run. The first
    // pass can fail, and it changes no state. The second pass keeps the
    // other traces in one pass.
    try cmds.chargeEntries(it, t.list.items.len);
    var gone: Traced = .{ .inner = .undef };
    for (t.list.items) |tr| {
        if (tr.elem == null or eql(tr.elem.?, i)) try gone.list.append(it.alloc(), tr);
    }
    var keep: usize = 0;
    for (t.list.items) |tr| {
        if (tr.elem != null and eql(tr.elem.?, i)) continue;
        t.list.items[keep] = tr;
        keep += 1;
    }
    if (keep != t.list.items.len) t.changes +%= 1;
    t.list.shrinkRetainingCapacity(keep);
    _ = try fire(it, &gone, name, i, op_unset);
    return true;
}

/// Whether Tcl keeps a place for element `i` of `t` with no trace of its
/// own: a variable links to it, or an event of it runs.
fn placed(it: *Interp, t: *const Traced, i: []const u8) bool {
    var link = t.busy;
    while (link) |l| : (link = l.next) if (l.meets(i)) return true;
    for (it.elem_list.items) |e| {
        if (!e.dead and e.array.v == .traced and e.array.v.traced == t and eql(e.index, i)) return true;
    }
    return false;
}

/// Runs and removes the unset traces of element `i` of `t`. With `whole`,
/// the traces of the array run first, when the element has a trace or a
/// place in Tcl.
fn fireElemUnset(it: *Interp, t: *Traced, name: []const u8, i: []const u8, whole: bool) Error!void {
    var only: Traced = .{ .inner = .undef };
    var keep: usize = 0;
    for (t.list.items) |tr| {
        if (tr.elem != null and eql(tr.elem.?, i)) {
            try only.list.append(it.alloc(), tr);
            continue;
        }
        t.list.items[keep] = tr;
        keep += 1;
    }
    if (only.list.items.len == 0 and !(whole and placed(it, t, i))) return;
    const again = unsetting(t, i);
    var mine: Active = .{ .idx = i, .next = t.busy, .unset = true };
    t.busy = &mine;
    defer t.busy = mine.next;
    if (whole) for (t.list.items[0..keep]) |tr| {
        if (tr.elem == null) try only.list.append(it.alloc(), tr);
    };
    t.list.shrinkRetainingCapacity(keep);
    t.changes +%= 1;
    // A script that unsets the element again runs no trace. In Tcl it runs
    // until the limit of nested calls.
    if (again) return;
    _ = try fire(it, &only, name, i, op_unset);
}

/// Removes the traces of a cell. The cell keeps its value.
fn drop(it: *Interp, cell: *Var) void {
    if (cell.v != .traced) return;
    const t = cell.v.traced;
    if (t.precision) return;
    if (t.constant and t.inner != .undef) {
        // A constant with no trace left stays `.traced`.
        if (t.counted) {
            t.counted = false;
            it.traces.vars -= 1;
            it.epoch += 1;
        }
        return;
    }
    switch (t.inner) {
        .undef => cell.v = .undef,
        .val => |v| cell.v = .{ .val = v },
        .arr => |m| cell.v = .{ .arr = m },
    }
    if (t.counted) it.traces.vars -= 1;
    it.epoch += 1;
}

/// Unsets the traced locals of a frame that ends, as Tcl does: the unset
/// traces of the elements run too, and those of a variable with no value.
/// `f` is not the current frame, so a trace script adds no local to it.
pub fn frameGone(it: *Interp, f: *interp.Frame) void {
    for (f.vars.items) |e| {
        if (e.cell.v != .traced) continue;
        const c = coro.unwindPause(it);
        defer coro.unwindOn(c);
        _ = unset(it, e.cell, e.name, null) catch {};
    }
}

/// The error of a read or a write that a trace stopped. The error trace
/// starts with the one of the trace script and the line `(write trace on
/// "x")`, as in Tcl.
fn traceFail(it: *Interp, op: []const u8, what: []const u8, name: []const u8, idx: ?[]const u8, msg: []const u8) Error {
    const full = try fullName(it, name, idx);
    const info = it.traces.info;
    it.traces.info = null;
    const code = if (op[0] == 'r') "TCL READ VARNAME" else if (op[0] == 'w') "TCL WRITE VARNAME" else "NONE";
    const e = it.failCode(code, "{s} \"{s}\": {s}", .{ what, full, msg });
    if (info) |text| if (!it.err.active) {
        const a = it.alloc();
        it.err.info = .empty;
        try it.err.info.appendSlice(a, text);
        try it.err.info.print(a, "\n    ({s} trace on \"{s}\")", .{ op, full });
        it.err.active = true;
        it.endEvaluation();
    };
    return e;
}

/// Runs the `array` traces of a variable.
pub fn arrayOp(it: *Interp, cell: *Var, name: []const u8) Error!void {
    const t = cell.v.traced;
    if (try fire(it, t, name, null, op_array)) |msg| {
        return traceFail(it, "array", "can't trace array", name, null, msg);
    }
}

/// Runs the `array` traces of an element with no value. Tcl runs none for
/// an element that has one, and none for an element with no array trace of
/// its own. With `elem_only`, the traces of the whole array do not run.
pub fn arrayElemOp(it: *Interp, cell: *Var, name: []const u8, idx: []const u8, elem_only: bool) Error!void {
    const t = cell.v.traced;
    if (t.inner == .val or (t.inner == .arr and t.inner.arr.contains(idx))) return;
    if (!hasArrayTrace(t, idx)) return;
    const shown = it.traces.shown;
    if (try fireOf(it, t, name, idx, op_array, elem_only)) |msg| {
        return traceFail(it, "array", "can't trace array", shown orelse name, if (shown == null) idx else null, msg);
    }
}

/// Whether the unset of an element of `t` runs a trace or removes one.
pub fn watchesUnset(t: *const Traced) bool {
    for (t.list.items) |tr| if (tr.elem != null or tr.ops & op_unset != 0) return true;
    return false;
}

/// Whether the cell is an array, with or with no traces.
pub fn isArray(cell: *const Var) bool {
    return switch (cell.v) {
        .arr => true,
        .traced => |t| t.inner == .arr,
        else => false,
    };
}

// ---- The command ----

fn parseVarOps(it: *Interp, v: Value) Error!u8 {
    const words = try it.list(v);
    if (words.len == 0) return it.fail("bad operation list \"\": must be one or more of array, read, unset, or write", .{});
    var ops: u8 = 0;
    for (words) |w| {
        const s = try it.str(w);
        if (eql(s, "read")) {
            ops |= op_read;
        } else if (eql(s, "write")) {
            ops |= op_write;
        } else if (eql(s, "unset")) {
            ops |= op_unset;
        } else if (eql(s, "array")) {
            ops |= op_array;
        } else return it.failWord("TCL LOOKUP INDEX operation", s, "bad operation \"{s}\": must be array, read, unset, or write", .{s});
    }
    return ops;
}

fn parseOldOps(it: *Interp, text: []const u8) Error!u8 {
    var ops: u8 = 0;
    if (text.len == 0) return it.fail("bad operations \"\": should be one or more of rwua", .{});
    for (text) |c| {
        ops |= switch (c) {
            'r' => op_read,
            'w' => op_write,
            'u' => op_unset,
            'a' => op_array,
            else => return it.fail("bad operations \"{s}\": should be one or more of rwua", .{text}),
        };
    }
    return ops;
}

/// The cell and index that a trace on `name` applies to. A name that is
/// an element link (`upvar a(i) x`) means that element of the array.
const Target = struct { cell: *Var, idx: ?[]const u8 };

fn targetOf(it: *Interp, name: []const u8, make: bool) Error!?Target {
    const base, const idx = Interp.splitName(name);
    const cell = try it.findVar(it.frame, base, false) orelse new: {
        if (!make) return null;
        if (std.mem.indexOf(u8, base, "::") != null and !it.parentNsExists(base)) return cmds.noParent(it, "trace", name, base);
        break :new (try it.findVar(it.frame, base, true)).?;
    };
    if (idx == null and cell.v == .elem) return .{ .cell = cell.v.elem.array, .idx = cell.v.elem.index };
    return .{ .cell = cell, .idx = idx };
}

/// The cell at the end of the links of the variable `full`, or null.
fn cellNamed(it: *Interp, full: []const u8) Error!?*Var {
    const name, const idx = Interp.splitName(full);
    if (idx != null) return null;
    var cell = try it.findVar(it.frame, name, false) orelse return null;
    while (cell.v == .link) cell = cell.v.link;
    return cell;
}

/// True when the variable `full` is a constant of `const`.
pub fn isConstant(it: *Interp, full: []const u8) Error!bool {
    const cell = try cellNamed(it, full) orelse return false;
    return cell.v == .traced and cell.v.traced.constant and cell.v.traced.inner == .val;
}

/// Makes the variable `full`, which has a value, a constant.
pub fn makeConstant(it: *Interp, full: []const u8) Error!void {
    const cell = try cellNamed(it, full) orelse return;
    const t = if (cell.v == .traced) cell.v.traced else try tracedNew(it, cell, false);
    t.constant = true;
}

fn tracedOf(it: *Interp, cell: *Var) Error!*Traced {
    if (cell.v == .traced) {
        const t = cell.v.traced;
        if (!t.counted) {
            t.counted = true;
            it.traces.vars += 1;
            it.epoch += 1;
        }
        return t;
    }
    return tracedNew(it, cell, true);
}

fn tracedNew(it: *Interp, cell: *Var, counted: bool) Error!*Traced {
    const t = try it.alloc().create(Traced);
    t.* = .{ .counted = counted };
    switch (cell.v) {
        .val => |v| t.inner = .{ .val = v },
        .owned => |v| t.inner = .{ .val = v },
        .arr => |m| t.inner = .{ .arr = m },
        else => {},
    }
    cell.v = .{ .traced = t };
    if (counted) it.traces.vars += 1;
    it.epoch += 1;
    return t;
}

fn opsList(it: *Interp, ops: u8) Error!Value {
    var out: std.ArrayList(Value) = .empty;
    const a = it.alloc();
    if (ops & op_array != 0) try out.append(a, .{ .str = "array" });
    if (ops & op_read != 0) try out.append(a, .{ .str = "read" });
    if (ops & op_write != 0) try out.append(a, .{ .str = "write" });
    if (ops & op_unset != 0) try out.append(a, .{ .str = "unset" });
    return value.wrapList(a, out.items);
}

/// The letters of `trace variable` for the operations `ops`, in the
/// order of Tcl: r, w, u, a.
fn oldLetters(it: *Interp, ops: u8) Error![]const u8 {
    var buf: [4]u8 = undefined;
    var n: usize = 0;
    for ([_]struct { u8, u8 }{ .{ op_read, 'r' }, .{ op_write, 'w' }, .{ op_unset, 'u' }, .{ op_array, 'a' } }) |p| {
        if (ops & p[0] != 0) {
            buf[n] = p[1];
            n += 1;
        }
    }
    return it.alloc().dupe(u8, buf[0..n]);
}

fn varInfo(it: *Interp, name: []const u8, old_form: bool) Error!Value {
    const a = it.alloc();
    const target = try targetOf(it, name, false) orelse return Value.empty;
    const cell = target.cell;
    const idx = target.idx;
    if (cell.v != .traced) return Value.empty;
    var out: std.ArrayList(Value) = .empty;
    for (cell.v.traced.list.items) |tr| {
        if (idx) |i| {
            if (tr.elem == null or !eql(tr.elem.?, i)) continue;
        } else if (tr.elem != null) continue;
        if (tr.flag != null or tr.probe != null or tr.target != null) continue;
        // As in Tcl 8.6, `trace vinfo` shows each trace, also one from
        // `trace add`, with the letters of its operations.
        const ops: Value = if (old_form) .{ .str = try oldLetters(it, tr.ops) } else try opsList(it, tr.ops);
        try out.append(a, try value.newList(a, &.{ ops, .{ .str = try it.str(tr.cmd) } }));
    }
    return value.wrapList(a, out.items);
}

fn varRemove(it: *Interp, name: []const u8, ops: u8, cmd: Value) Error!void {
    const target = try targetOf(it, name, false) orelse return;
    const cell = target.cell;
    const idx = target.idx;
    if (cell.v != .traced) return;
    const t = cell.v.traced;
    const text = try it.str(cmd);
    try cmds.chargeEntries(it, t.list.items.len);
    for (t.list.items, 0..) |tr, k| {
        // A trace matches by its operations and command, whichever form
        // made it, as in Tcl.
        if (tr.ops != ops or tr.target != null) continue;
        if ((tr.elem == null) != (idx == null)) continue;
        if (idx) |i| if (!eql(tr.elem.?, i)) continue;
        if (!eql(try it.str(tr.cmd), text)) continue;
        _ = t.list.orderedRemove(k);
        t.changes +%= 1;
        break;
    }
    settle(it, cell);
}

/// Ends the traced form of a cell with no entry, and stops the count of
/// a cell with only probe entries.
fn settle(it: *Interp, cell: *Var) void {
    const t = cell.v.traced;
    if (t.list.items.len == 0) return drop(it, cell);
    if (t.counted and t.probes == t.list.items.len and !t.precision) {
        t.counted = false;
        it.traces.vars -= 1;
        it.epoch += 1;
    }
}

/// Adds the entry of a probe to a variable. The variable is made when
/// it does not exist, as for `trace add variable`.
pub fn addProbeVar(it: *Interp, name: []const u8, ops: u8, p: *anyopaque) Error!void {
    const target = (try targetOf(it, name, true)).?;
    const cell = target.cell;
    const t = if (cell.v == .traced) cell.v.traced else try tracedNew(it, cell, false);
    const copy: ?[]const u8 = if (target.idx) |i| try it.alloc().dupe(u8, i) else null;
    try t.list.insert(it.alloc(), 0, .{ .ops = ops | op_unset, .cmd = Value.empty, .elem = copy, .probe = p, .born = t.changes });
    t.probes += 1;
    t.changes +%= 1;
}

pub fn removeProbeVar(it: *Interp, name: []const u8, p: *anyopaque) void {
    const target = (targetOf(it, name, false) catch return) orelse return;
    const cell = target.cell;
    if (cell.v != .traced) return;
    const t = cell.v.traced;
    for (t.list.items, 0..) |tr, k| {
        if (tr.probe == p) {
            _ = t.list.orderedRemove(k);
            t.probes -= 1;
            t.changes +%= 1;
            break;
        }
    }
    settle(it, cell);
}

/// Puts the wrapper on a command for a probe.
pub fn addProbeCommand(it: *Interp, c: *interp.Command) Error!void {
    const t = try traceData(it, c);
    t.probes += 1;
    if (t.orig == null) {
        t.orig = c.impl;
        c.impl = .{ .native = execCall };
        it.epoch += 1;
    }
}

pub fn removeProbeCommand(it: *Interp, c: *interp.Command) void {
    const t = c.traces orelse return;
    t.probes -= 1;
    if (t.probes == 0 and t.execs.items.len == 0 and t.orig != null) {
        c.impl = t.orig.?;
        t.orig = null;
        it.epoch += 1;
    }
}

fn varAdd(it: *Interp, name: []const u8, ops: u8, cmd: Value, old: ?[]const u8) Error!void {
    const target = (try targetOf(it, name, true)).?;
    if (target.idx != null) {
        // A trace on an element needs an array, and makes one, as in Tcl.
        const scalar = switch (target.cell.v) {
            .val, .owned => true,
            .traced => |x| x.inner == .val,
            else => false,
        };
        if (scalar) return it.failWord("TCL LOOKUP VARNAME", Interp.splitName(name)[0], "can't trace \"{s}\": variable isn't array", .{name});
    }
    const t = try tracedOf(it, target.cell);
    if (target.idx != null and t.inner == .undef) t.inner = .{ .arr = try interp.newArray(it.alloc()) };
    // In Tcl a trace on a missing element makes the element, which
    // stops each search of the array (set-old-9.10).
    if (target.idx) |i| if (t.inner == .arr and !t.inner.arr.contains(i)) {
        var k: usize = it.searches.items.len;
        while (k > 0) {
            k -= 1;
            if (it.searches.items[k].map == t.inner.arr) _ = it.searches.orderedRemove(k);
        }
    };
    const copy: ?[]const u8 = if (target.idx) |i| try it.alloc().dupe(u8, i) else null;
    // The insert moves each trace of the list.
    try cmds.chargeEntries(it, t.list.items.len);
    try t.list.insert(it.alloc(), 0, .{ .ops = ops, .cmd = cmd, .elem = copy, .old = old, .born = t.changes });
    t.changes +%= 1;
}

/// Adds the trace of `vwait` to a variable of the current frame.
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
    const target = (try targetOf(it, name, true)).?;
    // A flag runs no script: it only marks a write or an unset. So, as a
    // probe entry, it does not count in `Interp.traces.vars`, and the
    // compiled code of each other script stays on while `vwait` waits
    // (ztcl#2483). A store to the `.traced` cell takes the general path,
    // which sets the flag.
    const t = if (target.cell.v == .traced) target.cell.v.traced else try tracedNew(it, target.cell, false);
    const copy: ?[]const u8 = if (target.idx) |i| try it.alloc().dupe(u8, i) else null;
    try t.list.insert(it.alloc(), 0, .{ .ops = op_write | op_unset, .cmd = Value.empty, .elem = copy, .flag = flag, .born = t.changes });
    t.changes +%= 1;
}

pub fn removeFlag(it: *Interp, name: []const u8, flag: *Flag) void {
    const target = (targetOf(it, name, false) catch return) orelse return;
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
    if (t.list.items.len == 0) drop(it, cell);
}

/// The rename and delete traces of the command `c` of the key `key`: the
/// traces of the import when the key is an import, else those of `c`.
/// The traces of an import follow a rename (bit 1) to `new` and go with
/// a delete (bit 2).
fn cmdTracesOf(it: *Interp, c: *interp.Command, key: []const u8, new: []const u8, bit: u8) Error!?*CmdTraces {
    if (it.import_from.count() == 0 and it.traces.imports.count() == 0) return c.traces;
    if (!it.import_from.contains(key) and !it.traces.imports.contains(key)) return c.traces;
    const kv = it.traces.imports.fetchRemove(key) orelse return null;
    if (bit == 1 and new.len > 0) try it.traces.imports.put(it.alloc(), try it.alloc().dupe(u8, std.mem.trimStart(u8, new, ":")), kv.value);
    return kv.value;
}

/// The traces of `trace add command`, `trace remove command`, and `trace
/// info command` for the name `name` of the command `c`: those of the
/// import when the name is an import.
fn commandTraces(it: *Interp, c: *interp.Command, name: []const u8, make: bool) Error!?*CmdTraces {
    if (it.import_from.count() != 0) if (it.commandKey(name)) |key| if (it.import_from.contains(key)) {
        if (it.traces.imports.get(key)) |t| return t;
        if (!make) return null;
        const t = try it.alloc().create(CmdTraces);
        t.* = .{};
        try it.traces.imports.put(it.alloc(), key, t);
        return t;
    };
    if (!make) return c.traces;
    return try traceData(it, c);
}

fn traceData(it: *Interp, c: *interp.Command) Error!*CmdTraces {
    if (c.traces) |t| return t;
    const t = try it.alloc().create(CmdTraces);
    t.* = .{};
    c.traces = t;
    return t;
}

fn parseCmdOps(it: *Interp, v: Value) Error!u8 {
    const words = try it.list(v);
    if (words.len == 0) return it.fail("bad operation list \"\": must be one or more of delete or rename", .{});
    var ops: u8 = 0;
    for (words) |w| {
        const s = try it.str(w);
        if (eql(s, "rename")) {
            ops |= 1;
        } else if (eql(s, "delete")) {
            ops |= 2;
        } else return it.failWord("TCL LOOKUP INDEX operation", s, "bad operation \"{s}\": must be delete or rename", .{s});
    }
    return ops;
}

fn parseExecOps(it: *Interp, v: Value) Error!u8 {
    const words = try it.list(v);
    if (words.len == 0) return it.fail("bad operation list \"\": must be one or more of enter, leave, enterstep, or leavestep", .{});
    var ops: u8 = 0;
    for (words) |w| {
        const s = try it.str(w);
        if (eql(s, "enter")) {
            ops |= 1;
        } else if (eql(s, "leave")) {
            ops |= 2;
        } else if (eql(s, "enterstep")) {
            ops |= 4;
        } else if (eql(s, "leavestep")) {
            ops |= 8;
        } else return it.failWord("TCL LOOKUP INDEX operation", s, "bad operation \"{s}\": must be enter, leave, enterstep, or leavestep", .{s});
    }
    return ops;
}

fn cmdOpsList(it: *Interp, ops: u8, exec: bool) Error!Value {
    var out: std.ArrayList(Value) = .empty;
    const a = it.alloc();
    if (exec) {
        if (ops & 1 != 0) try out.append(a, .{ .str = "enter" });
        if (ops & 2 != 0) try out.append(a, .{ .str = "leave" });
        if (ops & 4 != 0) try out.append(a, .{ .str = "enterstep" });
        if (ops & 8 != 0) try out.append(a, .{ .str = "leavestep" });
    } else {
        if (ops & 1 != 0) try out.append(a, .{ .str = "rename" });
        if (ops & 2 != 0) try out.append(a, .{ .str = "delete" });
    }
    return value.wrapList(a, out.items);
}

fn needCommand(it: *Interp, name: []const u8) Error!*interp.Command {
    return it.findCommand(name) orelse it.failCode(try std.fmt.allocPrint(it.alloc(), "TCL LOOKUP COMMAND {s}", .{name}), "unknown command \"{s}\"", .{name});
}

/// The wrapper of a command with an execution trace.
fn execCall(it: *Interp, argv: []const Value, c: ?*Cmd) Error!Value {
    return execCallNamed(it, try it.str(argv[0]), argv, c);
}

/// Holds a tail call that a proc of the call with the words `argv`
/// schedules until the leave traces of the call are done, as in Tcl: they
/// get the code 0 and an empty result (TclNRTailcallEval).
const HeldTail = struct {
    keep: usize,

    fn begin(it: *Interp, argv: []const Value) HeldTail {
        defer it.traces.keep = @intFromPtr(argv.ptr);
        return .{ .keep = it.traces.keep };
    }

    /// Ends the hold after the call. Gives the tail call, or null.
    fn end(h: HeldTail, it: *Interp) ?state.Held {
        it.traces.keep = h.keep;
        defer it.traces.held = null;
        return it.traces.held;
    }

    /// Runs the tail call after the leave traces. When a trace around this
    /// call holds the tail calls of the same words, it runs after its traces.
    fn run(it: *Interp, tail: state.Held, argv: []const Value, c: ?*Cmd) Error!Value {
        if (it.traces.keep == @intFromPtr(argv.ptr)) {
            it.traces.held = tail;
            return Value.empty;
        }
        it.setTail(tail);
        return it.runTail(c);
    }
};

/// The hold of a call with the words `from` also holds the tail calls of the
/// call with the words `to`, which a command such as an alias makes of
/// them. The caller sets the result as `Traces.keep` after that call.
pub fn passKeep(it: *Interp, from: []const Value, to: []const Value) usize {
    const keep = it.traces.keep;
    if (keep == @intFromPtr(from.ptr)) it.traces.keep = @intFromPtr(to.ptr);
    return keep;
}

/// Whether `c` has the wrapper of an execution trace.
fn wrapped(c: *const interp.Command) bool {
    return c.impl == .native and c.impl.native == &execCall;
}

/// The proc of the command `c`, also under the wrapper of an execution
/// trace, or null. A trace does not change what `info` says (ztcl#2638).
pub fn procOf(c: *const interp.Command) ?*interp.Proc {
    var impl = c.impl;
    if (wrapped(c)) if (c.traces) |t| if (t.orig) |o| {
        impl = o;
    };
    return if (impl == .proc) impl.proc else null;
}

/// `procOf` of the command that `name` finds.
pub fn procNamed(it: *Interp, name: []const u8) ?*interp.Proc {
    return procOf(it.findCommand(name) orelse return null);
}

/// Calls the target `command` of an alias with the words `argv`, with the
/// execution hooks. A command with an execution trace finds itself by
/// `lname`, which differs from the first word. No state outlives the call.
pub fn callNamed(it: *Interp, command: *interp.Command, lname: []const u8, argv: []const Value, c: ?*Cmd) Error!Value {
    if (it.traces.hooks.items.len != 0) return hookedRun(it, command, lname, argv, c);
    return callPlain(it, command, lname, argv, c);
}

fn callPlain(it: *Interp, command: *interp.Command, lname: []const u8, argv: []const Value, c: ?*Cmd) Error!Value {
    if (wrapped(command)) return execCallNamed(it, lname, argv, c);
    return it.call(command, argv, c);
}

fn execCallNamed(it: *Interp, lname: []const u8, argv: []const Value, c: ?*Cmd) Error!Value {
    const hidden = if (it.hidden_call) |h| (if (h.argv == argv.ptr) h.cmd else null) else null;
    const self = hidden orelse it.findCommand(lname) orelse return it.call(&it.missing, argv, c);
    return execRun(it, self, lname, argv, c, true);
}

/// The call of `self`, a command with the wrapper. With `enter` false, the
/// enter traces do not run.
fn execRun(it: *Interp, self: *interp.Command, lname: []const u8, argv: []const Value, c: ?*Cmd, enter: bool) Error!Value {
    var tail: ?state.Held = null;
    const out = try execTraced(it, self, lname, argv, c, enter, &tail);
    // The step traces of the call are off now.
    if (tail) |x| return HeldTail.run(it, x, argv, c);
    return out;
}

fn execTraced(it: *Interp, self: *interp.Command, lname: []const u8, argv: []const Value, c: ?*Cmd, enter: bool, held: *?state.Held) Error!Value {
    const t = self.traces.?;
    const under: interp.Command = .{ .name = self.name, .impl = t.orig.?, .ctx = self.ctx };
    var inner = under;
    const a = it.alloc();
    const text = try value.listToString(a, argv);
    try cmds.chargeEntries(it, t.execs.items.len);
    const snapshot = try a.dupe(*ExecTrace, t.execs.items);
    if (enter) for (snapshot) |tr| {
        if (tr.ops & 1 == 0 or tr.busy or tr.gone or !onCommand(it, self)) continue;
        it.next_site = c;
        _ = try execScript(it, tr, .enter, text, &.{ text, "enter" });
    };
    // An enter trace can delete the command, or put a new command in its
    // place. The new one then runs with its leave traces and no enter
    // trace, as in Tcl.
    const hidden = if (it.hidden_call) |h| h.argv == argv.ptr else false;
    const now = if (hidden and onCommand(it, self)) self else it.findCommand(lname) orelse &it.missing;
    if (now != self) {
        if (wrapped(now)) return execTraced(it, now, lname, argv, c, false, held);
        return it.call(now, argv, c);
    }
    if (t.probes != 0) probe.fireCommand(it, self, argv, null);
    // The step traces watch each command inside the call. The room comes
    // first: a failed allocation leaves no hook in the list of `it`.
    var steps: std.ArrayList(*ExecHook) = .empty;
    defer if (steps.items.len > 0) {
        for (steps.items) |h| {
            h.dead = true;
            it.traces.strict -= 1;
            if (std.mem.indexOfScalar(*ExecHook, it.traces.hooks.items, h)) |i| _ = it.traces.hooks.orderedRemove(i);
        }
        it.epoch += 1;
    };
    if (enter) for (snapshot) |tr| {
        if (tr.ops & 12 == 0 or tr.busy or tr.gone or stepping(it, tr)) continue;
        const h = try a.create(ExecHook);
        h.* = .{ .cmd = "", .level = std.math.maxInt(u32), .strict = true, .step = tr, .of = self };
        try steps.ensureUnusedCapacity(a, 1);
        try it.traces.hooks.append(a, h);
        it.traces.strict += 1;
        steps.appendAssumeCapacity(h);
    };
    if (steps.items.len > 0) it.epoch += 1;
    var code: i64 = 0;
    var failure: ?Error = null;
    var out: Value = Value.empty;
    const hold: HeldTail = .begin(it, argv);
    const r = it.call(&inner, argv, c);
    held.* = hold.end(it);
    if (r) |v| {
        out = v;
        it.result = v;
    } else |e| {
        failure = e;
        code = codeOf(it, e) orelse return e;
    }
    if (t.probes != 0) probe.fireCommand(it, self, argv, .{ .code = code, .result = it.result });
    // A leave trace after another one gets the result of the script of
    // that one, as in Tcl. The command keeps its result.
    var shown = try it.str(it.result);
    const code_text = try std.fmt.allocPrint(a, "{d}", .{code});
    // The leave traces run oldest first, and not after a delete of the
    // command or while its delete traces run. A trace that the call added
    // runs too.
    const leave = try a.dupe(*ExecTrace, t.execs.items);
    var li = if (t.busy & 2 != 0) 0 else leave.len;
    while (li > 0) {
        li -= 1;
        const tr = leave[li];
        if (tr.ops & 2 == 0 or tr.busy or tr.gone or !onCommand(it, self)) continue;
        it.next_site = c;
        shown = try it.str(try execScript(it, tr, .leave, text, &.{ text, code_text, shown, "leave" }));
    }
    if (failure) |e| return e;
    return out;
}

/// Whether `c` is still a command: a trace or the call can delete it, and
/// its traces go with it. After a rename, `c` has its new name.
fn onCommand(it: *Interp, c: *const interp.Command) bool {
    if (it.commands.get(c.name) == c) return true;
    // `interp invokehidden` runs a command with another table.
    if (it.hidden_call) |h| if (h.cmd == c) {
        var hidden = it.hidden.valueIterator();
        while (hidden.next()) |v| if (v.* == c) return true;
    };
    return false;
}

/// Runs the rename or delete traces of a command. While they run, a
/// rename of the command runs no trace, but a delete does, once, as in
/// Tcl.
pub fn commandEvent(it: *Interp, c: *interp.Command, old: []const u8, new: []const u8, bit: u8) Error!void {
    const t = (try cmdTracesOf(it, c, std.mem.trimStart(u8, old, ":"), new, bit)) orelse return;
    if (t.busy & bit != 0 or (bit == 1 and t.busy != 0)) return;
    const saved_busy = t.busy;
    t.busy |= bit;
    defer t.busy = saved_busy;
    const a = it.alloc();
    const old_full = try std.fmt.allocPrint(a, "::{s}", .{std.mem.trimStart(u8, old, ":")});
    const new_full = if (new.len == 0) "" else try std.fmt.allocPrint(a, "::{s}", .{std.mem.trimStart(u8, new, ":")});
    try cmds.chargeEntries(it, t.cmds.items.len);
    const snapshot = try a.dupe(*ExecTrace, t.cmds.items);
    const made = it.traces.made;
    for (snapshot) |tr| {
        if (tr.gone) continue;
        // A delete takes the traces off one by one, newest first, so the
        // script of a delete trace finds only the older ones, as in Tcl.
        if (bit == 2) for ([_]*std.ArrayList(*ExecTrace){ &t.cmds, &t.execs }) |list| {
            var keep: usize = 0;
            for (list.items) |x| {
                x.gone = x.order > tr.order and x.order <= made;
                if (x.gone) continue;
                list.items[keep] = x;
                keep += 1;
            }
            list.shrinkRetainingCapacity(keep);
        };
        if (tr.ops & bit == 0) continue;
        if (tr.target == null and (try it.str(tr.cmd)).len == 0) continue;
        const words = [_][]const u8{ old_full, new_full, if (bit == 1) "rename" else "delete" };
        _ = if (tr.target) |x| try runTarget(it, x, &words) else try runHook(it, tr.cmd, &words);
        it.traces.info = null;
    }
}

pub fn cmdTrace(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("trace option ?arg ...?");
    const a = it.alloc();
    const sub = try it.str(argv[1]);
    const Sub = enum { add, info, remove, variable, vdelete, vinfo };
    var which: ?Sub = std.meta.stringToEnum(Sub, sub);
    if (which == null and sub.len > 0) {
        var hits: usize = 0;
        inline for (@typeInfo(Sub).@"enum".field_names, @typeInfo(Sub).@"enum".field_values) |f_name, f_value| {
            if (std.mem.startsWith(u8, f_name, sub)) {
                which = @fromBackingInt(@intCast(f_value));
                hits += 1;
            }
        }
        if (hits != 1) which = null;
    }
    // Tcl 9 has no `variable`, `vdelete`, and `vinfo` (TIP 673).
    if (it.tcl9()) {
        if (which) |w| if (w == .variable or w == .vdelete or w == .vinfo) {
            which = null;
        };
        if (which == null) {
            // Tcl 9 puts the word in the error code.
            return it.failWord("TCL LOOKUP INDEX option", sub, "bad option \"{s}\": must be add, info, or remove", .{sub});
        }
    }
    const op = which orelse return it.failCode("TCL LOOKUP INDEX option", "bad option \"{s}\": must be add, info, remove, variable, vdelete, or vinfo", .{sub});
    switch (op) {
        .variable => {
            if (argv.len != 5) return it.wrongArgs("trace variable name ops command");
            const text = try it.str(argv[3]);
            try varAdd(it, try it.str(argv[2]), try parseOldOps(it, text), argv[4], text);
            return Value.empty;
        },
        .vdelete => {
            if (argv.len != 5) return it.wrongArgs("trace vdelete name ops command");
            try varRemove(it, try it.str(argv[2]), try parseOldOps(it, try it.str(argv[3])), argv[4]);
            return Value.empty;
        },
        .vinfo => {
            if (argv.len != 3) return it.wrongArgs("trace vinfo name");
            return varInfo(it, try it.str(argv[2]), true);
        },
        else => {},
    }
    if (argv.len < 3) {
        return switch (op) {
            .add => it.wrongArgs("trace add type ?arg ...?"),
            .remove => it.wrongArgs("trace remove type ?arg ...?"),
            else => it.wrongArgs("trace info type name"),
        };
    }
    const type_word = try it.str(argv[2]);
    const Kind = enum { command, execution, variable };
    var kind: ?Kind = std.meta.stringToEnum(Kind, type_word);
    if (kind == null and type_word.len > 0) {
        inline for (@typeInfo(Kind).@"enum".field_names, @typeInfo(Kind).@"enum".field_values) |f_name, f_value| {
            if (std.mem.startsWith(u8, f_name, type_word)) kind = @fromBackingInt(@intCast(f_value));
        }
    }
    const k = kind orelse return it.failWord("TCL LOOKUP INDEX option", type_word, "bad option \"{s}\": must be execution, command, or variable", .{type_word});
    if (op == .info) {
        if (argv.len != 4) {
            return switch (k) {
                .variable => it.wrongArgs("trace info variable name"),
                .command => it.wrongArgs("trace info command name"),
                .execution => it.wrongArgs("trace info execution name"),
            };
        }
        const name = try it.str(argv[3]);
        if (k == .variable) return varInfo(it, name, false);
        const c = try needCommand(it, name);
        const t = (if (k == .command) try commandTraces(it, c, name, false) else c.traces) orelse return Value.empty;
        var out: std.ArrayList(Value) = .empty;
        for (if (k == .command) t.cmds.items else t.execs.items) |tr| {
            if (tr.target != null) continue;
            try out.append(a, try value.newList(a, &.{ try cmdOpsList(it, tr.ops, k == .execution), .{ .str = try it.str(tr.cmd) } }));
        }
        return value.wrapList(a, out.items);
    }
    if (argv.len != 6) {
        if (op == .add) {
            return switch (k) {
                .variable => it.wrongArgs("trace add variable name opList command"),
                .command => it.wrongArgs("trace add command name opList command"),
                .execution => it.wrongArgs("trace add execution name opList command"),
            };
        }
        return switch (k) {
            .variable => it.wrongArgs("trace remove variable name opList command"),
            .command => it.wrongArgs("trace remove command name opList command"),
            .execution => it.wrongArgs("trace remove execution name opList command"),
        };
    }
    const name = try it.str(argv[3]);
    if (k == .variable) {
        const ops = try parseVarOps(it, argv[4]);
        if (op == .add) {
            try varAdd(it, name, ops, argv[5], null);
        } else try varRemove(it, name, ops, argv[5]);
        return Value.empty;
    }
    const ops = if (k == .command) try parseCmdOps(it, argv[4]) else try parseExecOps(it, argv[4]);
    // A command of the shared table of a safe child gets its own copy.
    const c = try it.ownCommand(try needCommand(it, name));
    const t = if (k == .command) (try commandTraces(it, c, name, true)).? else try traceData(it, c);
    const list = if (k == .command) &t.cmds else &t.execs;
    // An insert or a remove moves each trace of the list.
    try cmds.chargeEntries(it, list.items.len);
    if (op == .add) {
        try list.insert(a, 0, try newTrace(it, .{ .ops = ops, .cmd = argv[5] }));
        if (k == .execution and t.orig == null) {
            // A command of the map of a built-in ensemble, such as
            // `::tcl::string::equal`: the ensemble becomes one of a
            // script, so `string equal` calls the command and its trace
            // (trace-39.1).
            try @import("builtinens.zig").replaced(it, c);
            t.orig = c.impl;
            c.impl = .{ .native = execCall };
            it.epoch += 1;
        }
    } else {
        const text = try it.str(argv[5]);
        for (list.items, 0..) |tr, i| {
            if (tr.ops == ops and tr.target == null and eql(try it.str(tr.cmd), text)) {
                tr.gone = true;
                _ = list.orderedRemove(i);
                break;
            }
        }
        if (k == .execution and t.execs.items.len == 0 and t.probes == 0 and t.orig != null) {
            c.impl = t.orig.?;
            t.orig = null;
            it.epoch += 1;
        }
    }
    return Value.empty;
}

// ---- The execution hooks of the interpreter ----
//
// A hook runs before each command, as `Tcl_CreateObjTrace` of a C
// package asks (`src/cext/interps.zig`). With no hook, the code of this
// part does not run: `Interp.resolve` checks the count only on a miss
// of the cache of a site, and it keeps no cache while a hook exists.
// Each call then goes through `hookedCall`. A strict hook also counts in
// `Interp.traces.strict`, which turns the inline forms off, so the
// inlined core commands run as calls too.

pub const ExecHook = struct {
    /// The command that runs as `cmd level text name words`.
    cmd: []const u8,
    /// A command value (`interp.callTarget`) of a C package, which runs
    /// in place of the command `cmd`.
    target: ?*interp.Command = null,
    /// The hook runs only for a command at this level or lower.
    level: u32,
    strict: bool,
    busy: bool = false,
    dead: bool = false,
    /// The trace of an `enterstep` (4) or `leavestep` (8) trace, for the
    /// time of a call of its command. `cmd` is then not used.
    step: ?*ExecTrace = null,
    /// The command of a step trace. Its delete ends the trace.
    of: ?*const interp.Command = null,

    /// Whether the step trace of the hook can run now.
    fn steps(h: *const ExecHook, it: *Interp) bool {
        const st = h.step orelse return false;
        return !h.dead and !st.busy and !st.gone and onCommand(it, h.of.?);
    }
};

fn newTrace(it: *Interp, tr: ExecTrace) Error!*ExecTrace {
    const p = try it.alloc().create(ExecTrace);
    p.* = tr;
    it.traces.made +%= 1;
    p.order = it.traces.made;
    return p;
}

/// Whether the step trace `tr` watches a call now: a recursive call
/// adds no second hook.
fn stepping(it: *Interp, tr: *const ExecTrace) bool {
    for (it.traces.hooks.items) |h| if (h.step == tr and !h.dead) return true;
    return false;
}

/// Adds a hook that runs command `cmd`. A strict hook also runs for
/// the commands that the bytecode inlines.
pub fn addExecHook(it: *Interp, cmd: []const u8, level: u32, strict: bool) Error!void {
    const h = try it.alloc().create(ExecHook);
    h.* = .{ .cmd = try it.alloc().dupe(u8, cmd), .level = level, .strict = strict };
    try it.traces.hooks.append(it.alloc(), h);
    if (strict) it.traces.strict += 1;
    it.epoch += 1;
}

/// Adds an execution hook whose target is the command value `c`
/// (`interp.callTarget`): the hook of `Tcl_CreateObjTrace` of a C
/// package, with no command name.
pub fn addExecTarget(it: *Interp, c: *interp.Command, level: u32, strict: bool) Error!void {
    const h = try it.alloc().create(ExecHook);
    h.* = .{ .cmd = "", .target = c, .level = level, .strict = strict };
    try it.traces.hooks.append(it.alloc(), h);
    if (strict) it.traces.strict += 1;
    it.epoch += 1;
}

/// Removes the hook of `addExecTarget` whose command value `match`
/// accepts. Returns false when there is none.
pub fn removeExecTarget(it: *Interp, ctx: anytype, comptime match: fn (@TypeOf(ctx), *interp.Command) bool) bool {
    for (it.traces.hooks.items, 0..) |h, i| {
        const c = h.target orelse continue;
        if (!match(ctx, c)) continue;
        h.dead = true;
        if (h.strict) it.traces.strict -= 1;
        _ = it.traces.hooks.orderedRemove(i);
        it.epoch += 1;
        return true;
    }
    return false;
}

/// Adds a rename or delete trace (`ops`: 1 rename, 2 delete) whose
/// target is the command value `target` to the command `name`: a trace
/// of `Tcl_TraceCommand` of a C package. `trace info` does not list it.
pub fn addCommandTarget(it: *Interp, name: []const u8, ops: u8, target: *interp.Command) Error!void {
    const c = try it.ownCommand(try needCommand(it, name));
    const t = try traceData(it, c);
    try cmds.chargeEntries(it, t.cmds.items.len);
    try t.cmds.insert(it.alloc(), 0, try newTrace(it, .{ .ops = ops, .cmd = Value.empty, .target = target }));
}

/// Removes the trace of `addCommandTarget` with the operations `ops` and
/// the command value that `match` accepts.
pub fn removeCommandTarget(it: *Interp, name: []const u8, ops: u8, ctx: anytype, comptime match: fn (@TypeOf(ctx), *interp.Command) bool) Error!void {
    const c = it.findCommand(name) orelse return;
    const t = c.traces orelse return;
    for (t.cmds.items, 0..) |tr, i| {
        const x = tr.target orelse continue;
        if (tr.ops != ops or !match(ctx, x)) continue;
        tr.gone = true;
        _ = t.cmds.orderedRemove(i);
        return;
    }
}

/// Removes the hook that runs `cmd`. Returns false when no hook runs it.
pub fn removeExecHook(it: *Interp, cmd: []const u8) bool {
    for (it.traces.hooks.items, 0..) |h, i| {
        if (h.target != null or !eql(h.cmd, cmd)) continue;
        h.dead = true;
        if (h.strict) it.traces.strict -= 1;
        _ = it.traces.hooks.orderedRemove(i);
        it.epoch += 1;
        return true;
    }
    return false;
}

/// The function of `Interp.hooked`, the command that `resolve` gives
/// while a hook exists. It finds the command of the name again.
pub fn hookedCall(it: *Interp, argv: []const Value, c: ?*Cmd) Error!Value {
    const command = it.findCommand(try it.str(argv[0])) orelse &it.missing;
    return callHooked(it, command, argv, c);
}

/// Runs the hooks for the call of `command` with `argv`, then the call.
/// An error or another code of a hook stops the call.
pub fn callHooked(it: *Interp, command: *interp.Command, argv: []const Value, c: ?*Cmd) Error!Value {
    return hookedRun(it, command, try it.str(argv[0]), argv, c);
}

fn hookedRun(it: *Interp, command: *interp.Command, lname: []const u8, argv: []const Value, c: ?*Cmd) Error!Value {
    if (command == &it.missing or it.traces.quiet != 0) return callPlain(it, command, lname, argv, c);
    const known = it.findCommand(lname) == command;
    const epoch = it.epoch;
    try runExecHooks(it, command, argv, c, false);
    // A hook can delete or replace the command, as an enter trace can.
    const now = if (known and it.epoch != epoch) it.findCommand(lname) orelse &it.missing else command;
    return stepRun(it, now, argv, .{ .command = now, .lname = lname, .argv = argv, .c = c });
}

/// The call that `stepRun` makes.
const Run = struct { command: *interp.Command, lname: []const u8, argv: []const Value, c: ?*Cmd };

/// Makes the call `run`, then runs the `leavestep` traces for the words
/// `argv` of `command`. A built-in ensemble runs its subcommand itself. In
/// Tcl it calls the command of its map, such as `::tcl::string::length`, so
/// the step traces see that command too.
fn stepRun(it: *Interp, command: *interp.Command, argv: []const Value, run: Run) Error!Value {
    const steps = for (it.traces.hooks.items) |h| {
        if (h.steps(it)) break true;
    } else false;
    if (!steps) return callPlain(it, run.command, run.lname, run.argv, run.c);
    const sub = try @import("builtinens.zig").mapped(it, command, argv);
    var code: i64 = 0;
    var failure: ?Error = null;
    var out: Value = Value.empty;
    const there = onCommand(it, command);
    const hold: HeldTail = .begin(it, argv);
    const r = if (sub) |words| stepSub(it, words, run) else callPlain(it, run.command, run.lname, run.argv, run.c);
    const tail = hold.end(it);
    if (r) |v| {
        out = v;
        it.result = v;
    } else |e| {
        failure = e;
        code = codeOf(it, e) orelse return e;
    }
    // The end of a command that its call deleted is no step, as in Tcl.
    if (!there or onCommand(it, command)) try runLeaveSteps(it, argv, code);
    if (failure) |e| return e;
    if (tail) |x| return HeldTail.run(it, x, argv, run.c);
    return out;
}

/// The steps of the command of a map with the words `words`.
fn stepSub(it: *Interp, words: []const Value, run: Run) Error!Value {
    const command = it.findCommand(try it.str(words[0])) orelse &it.missing;
    try runExecHooks(it, command, words, null, true);
    return stepRun(it, command, words, run);
}

/// The text of a command for a step trace: its source text, or the
/// list of its words.
fn stepText(it: *Interp, argv: []const Value) Error![]const u8 {
    return value.listToString(it.alloc(), argv);
}

/// Runs the `leavestep` traces after a command with the code `code`.
fn runLeaveSteps(it: *Interp, argv: []const Value, code: i64) Error!void {
    const a = it.alloc();
    const snapshot = try a.dupe(*ExecHook, it.traces.hooks.items);
    var shown = try it.str(it.result);
    const code_text = try std.fmt.allocPrint(a, "{d}", .{code});
    const text = try stepText(it, argv);
    var i = snapshot.len;
    while (i > 0) {
        i -= 1;
        const h = snapshot[i];
        const st = h.step orelse continue;
        if (st.ops & 8 == 0 or !h.steps(it)) continue;
        shown = try it.str(try execScript(it, st, .leave, text, &.{ text, code_text, shown, "leavestep" }));
    }
}

/// Runs a command substitution while a hook exists. Tcl compiles a
/// substitution into the bytecode of its script, so the substitution
/// adds no level. Here a substitution is a script with one more nest,
/// so `execLevel` subtracts the count of these scripts from the nest.
/// Tcl adds a level for a substitution only at the top level of `source`
/// and of `Tcl_EvalEx`, where it does not compile the script.
pub fn evalSubst(it: *Interp, s: *interp.Script) Error!Value {
    it.traces.subst += 1;
    defer it.traces.subst -= 1;
    return it.evalScript(s);
}

/// The level of a command for a hook, as in Tcl: 1 for a command of the
/// top level, one more for each script inside it.
fn execLevel(it: *Interp) u32 {
    return it.nest -| it.traces.subst;
}

/// Runs the hooks before the call of `command`. With `only_steps`, the
/// hooks of the C packages do not run.
fn runExecHooks(it: *Interp, command: *interp.Command, argv: []const Value, c: ?*Cmd, only_steps: bool) Error!void {
    const level = execLevel(it);
    const a = it.alloc();
    const snapshot = try a.dupe(*ExecHook, it.traces.hooks.items);
    var words: ?[5]Value = null;
    for (snapshot) |h| {
        if (h.dead or h.busy or level > h.level) continue;
        if (h.step) |st| {
            if (st.ops & 4 == 0 or !h.steps(it)) continue;
            const text = try stepText(it, argv);
            _ = try execScript(it, st, .enter, text, &.{ text, "enterstep" });
            continue;
        }
        if (only_steps) continue;
        const hook = h.target orelse it.findCommand(h.cmd) orelse continue;
        if (words == null) {
            const text: Value = if (c != null and c.?.text.len > 0) .{ .str = c.?.text } else try value.newList(a, argv);
            words = .{
                .{ .str = h.cmd },
                .{ .int = level },
                text,
                .{ .str = try std.fmt.allocPrint(a, "::{s}", .{std.mem.trimStart(u8, command.name, ":")}) },
                try value.newList(a, argv),
            };
        }
        words.?[0] = .{ .str = h.cmd };
        h.busy = true;
        defer h.busy = false;
        coro.hold(it, 1);
        defer coro.hold(it, -1);
        // A proc of the hook gets the traced command as the command of its
        // call, for `info frame`.
        _ = try if (h.target != null) interp.callTarget(it, hook, &words.?) else switch (hook.impl) {
            .proc => |p| it.callProcFast(if (p.template) try @import("proctmpl.zig").own(it, hook) else p, &words.?, c),
            .native => it.call(hook, &words.?, null),
        };
    }
}
