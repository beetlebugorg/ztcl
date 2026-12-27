//! The variables: the cells, the lookup of a name, the read, the write, and the unset of a variable, and the frame of a level.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const I = @import("interp.zig");
const Interp = I.Interp;
const std = @import("std");
const ns_mod = @import("../ns.zig");
const Allocator = std.mem.Allocator;
const value = @import("../value.zig");
const trace = @import("../trace.zig");
const Heap = @import("../heap.zig").Heap;
const Value = I.Value;
const Error = I.Error;
const VarRef = I.VarRef;
const newArray = I.newArray;
const elemOrDefault = I.elemOrDefault;
const Var = I.Var;
const ElemPlace = I.ElemPlace;
const VarEntry = I.VarEntry;
const Frame = I.Frame;
const host_margin: usize = 128;
const StrTail = Interp.StrTail;
const reset = Interp.reset;
const compact = Interp.compact;
const list = Interp.list;
const int = Interp.int;
const eval = Interp.eval;
const sameName = Interp.sameName;
const call = Interp.call;
const level = Interp.level;

/// The string `cur` with the parts after it. When `cur` ends at the
/// used part of a growth buffer, the parts go after it, so a loop of
/// `append` is linear. Other views of the buffer stay correct,
/// because the bytes that they see do not change.
pub fn appendStr(it: *Interp, cur: []const u8, parts: []const []const u8) Allocator.Error![]const u8 {
    var extra: usize = 0;
    for (parts) |s| extra += s.len;
    const cur_end = @intFromPtr(cur.ptr) + cur.len;
    var buf: [*]u8 = undefined;
    var tail: *StrTail = undefined;
    for (&it.tails) |*t| {
        if (cur.len == 0 or t.end != cur_end) continue;
        if (t.limit - t.end >= extra) {
            buf = @constCast(cur.ptr);
            tail = t;
            break;
        }
        // A buffer of a large block can grow at its address: the
        // bytes that other views see stay (ztcl#1641).
        const cap = (cur_end - t.base + extra) * 2;
        const old: [*]u8 = @ptrFromInt(t.base);
        if (it.alloc().resize(old[0 .. t.limit - t.base], cap)) {
            t.limit = t.base + cap;
            buf = @constCast(cur.ptr);
            tail = t;
            break;
        }
    } else {
        const cap = @max(64, (cur.len + extra) * 2);
        const fresh = try it.alloc().alloc(u8, cap);
        @memcpy(fresh[0..cur.len], cur);
        buf = fresh.ptr;
        tail = &it.tails[it.next_tail];
        it.next_tail = @intCast((it.next_tail + 1) % it.tails.len);
        tail.base = @intFromPtr(fresh.ptr);
        tail.limit = tail.base + cap;
    }
    var at = cur.len;
    for (parts) |s| {
        // A short part copies in a loop: a call of `memcpy` costs
        // more than the bytes of a number or a separator.
        if (s.len <= 8) {
            for (s, 0..) |c, k| buf[at + k] = c;
        } else @memcpy(buf[at .. at + s.len], s);
        at += s.len;
    }
    tail.end = @intFromPtr(buf) + at;
    return buf[0..at];
}

pub fn newCell(it: *Interp) Allocator.Error!*Var {
    if (it.free_vars) |c| {
        it.free_vars = c.next_free;
        // A cell in use names no free one. Else a global variable that a
        // coroutine made kept each cell of its free list (ztcl#2679).
        c.next_free = null;
        c.v = .undef;
        return c;
    }
    return it.makeCell();
}

/// A new cell from the heap, which the mark reads by its tag
/// (`Heap.markCell`). Out of line, so the frames of the calls keep
/// their size.
pub noinline fn makeCell(it: *Interp) Allocator.Error!*Var {
    const c = try it.alloc().create(Var);
    c.* = .{};
    Heap.markCell(it.alloc(), @intFromPtr(c));
    // A debug build for a plain x86-64 CPU stores the number of the bit
    // over one byte of an old address of the heap. The body of the call has
    // that slot in its frame and does not write it, and by chance the word
    // was an address inside a dead list (ztcl#2624).
    if (std.debug.runtime_safety) @import("limits.zig").scrubTop();
    return c;
}

/// Adds an entry to the current frame. A frame from the free list
/// has the capacity of its last call, so the check almost always
/// passes.
pub inline fn addEntry(it: *Interp, e: VarEntry) Allocator.Error!void {
    const vars = &it.frame.vars;
    if (vars.items.len < vars.capacity) {
        vars.appendAssumeCapacity(e);
    } else try vars.append(it.alloc(), e);
}

pub fn newLocal(it: *Interp, name: []const u8, v: Value) Allocator.Error!void {
    const cell = try it.newCell();
    cell.v = .{ .val = v };
    try it.addEntry(.{ .name = name, .cell = cell });
}

/// Finds the cell of a name in a frame. Follows links. A cell that
/// owns its dict or list gets a plain value first.
pub fn findVar(it: *Interp, frame: *Frame, name_in: []const u8, create: bool) Allocator.Error!?*Var {
    return it.findVarIn(false, frame, name_in, create);
}

/// `findVar` with no `create` that keeps the ownership of the cell:
/// for a write in place whose result the bytecode drops.
/// Ends the ownership of the owned array element: a read or a write
/// of an element can give its buffer to another place.
pub inline fn dropElem(it: *Interp) void {
    it.owned_elem = null;
}

/// The place of the element "a(i)" for a write whose result the
/// bytecode drops, or null when the name is not an element of an
/// array with no traces, or the element is not there.
pub fn elemPlace(it: *Interp, full: []const u8) Allocator.Error!?ElemPlace {
    const name, const idx = splitName(full);
    const i = idx orelse return null;
    const cell = (try it.findOwnedVar(it.frame, name)) orelse return null;
    const c = cell.target();
    if (c.v != .arr) return null;
    const m = c.v.arr;
    const slot = m.getPtr(i) orelse return null;
    const own = if (it.owned_elem) |o| o.map == m and o.collections == it.heap.collections and slot.* == .list and slot.list.obj == o.obj else false;
    it.owned_elem = null;
    return .{ .map = m, .slot = slot, .cell = .{ .v = if (own) .{ .owned = slot.* } else .{ .val = slot.* } } };
}

pub fn findOwnedVar(it: *Interp, frame: *Frame, name: []const u8) Allocator.Error!?*Var {
    return it.findVarIn(true, frame, name, false);
}

/// The cell that `upvar` or `global` links to, made when it is not
/// there. It keeps the ownership of the cell: a link copies no value,
/// so a list that the cell owns can stay owned, and `lset` through the
/// link writes in place. `findVar` settles the cell, so each call of a
/// proc that took a list by `upvar` made the next `lset` copy it.
pub fn linkTarget(it: *Interp, frame: *Frame, name: []const u8) Allocator.Error!*Var {
    return (try it.findVarIn(true, frame, name, true)).?;
}

pub fn findVarIn(it: *Interp, comptime keep: bool, frame: *Frame, name_in: []const u8, create: bool) Allocator.Error!?*Var {
    var f = frame;
    var name = name_in;
    if (std.mem.indexOfScalar(u8, name, ':')) |colon| {
        if (std.mem.startsWith(u8, name, "::")) {
            f = &it.global;
            name = try ns_mod.squeeze(it.alloc(), std.mem.trimStart(u8, name, ":"));
            // The full name of a variable of a namespace that ended while
            // it ran finds nothing.
            if (!create and ns_mod.hidesMember(it, name, null)) return null;
        } else if (colon + 1 < name.len and name[colon + 1] == ':' and colon < (std.mem.indexOfScalar(u8, name, '(') orelse name.len)) {
            // A relative name with a namespace: first the current
            // namespace, then, in Tcl 8.6, the global namespace.
            f = &it.global;
            name = try ns_mod.squeeze(it.alloc(), name);
            if (it.ns.len > 0) {
                const full = try it.qualify(name);
                if (!ns_mod.unseen(it, full, null)) if (it.liveGlobal(keep, full)) |c| return c;
                if (!it.tcl9() and !ns_mod.hidesMember(it, name, null)) if (it.liveGlobal(keep, name)) |c| return c;
                name = full;
            }
            if (!create and ns_mod.unseen(it, name, null)) return null;
        }
    }
    // In a frame of `namespace eval`, a name whose variable was unset
    // is looked up again: Tcl 8.6 then finds the global variable
    // (namespace-17.7).
    if (it.lookupIn(keep, f, name)) |c| {
        if (f.ns == null or c.target().v != .undef) return c;
    }
    if (f.ns) |space| {
        // A frame of `namespace eval`: the variable of the namespace,
        // then, in Tcl 8.6, the global variable.
        // The global namespace has the plain name.
        const full = if (space.len == 0) name else try std.mem.concat(it.alloc(), u8, &.{ space, "::", name });
        var target = it.liveGlobal(keep, full);
        if (target == null and !it.tcl9()) target = it.liveGlobal(keep, name);
        if (target == null and !create) return null;
        if (target == null) {
            // The entry of the namespace variable, or a new one. The
            // entry of an unset variable is used again.
            // A variable of the global namespace has the plain name.
            const e = try it.globalEntry(if (space.len == 0) name else full);
            target = if (keep) e.target() else e.settle();
        }
        const link = try it.newCell();
        link.v = .{ .link = target.? };
        link.next_free = null;
        try it.noteLink(f, target.?);
        try f.vars.append(it.alloc(), .{ .name = try it.alloc().dupe(u8, name), .cell = link });
        return target;
    }
    if (!create) return null;
    // A new entry of the global frame goes in the namespace index too
    // (`globalEntry`): `set ::ns::v` makes a variable of `ns`.
    if (f == &it.global) return try it.globalEntry(name);
    const cell = try it.newCell();
    try f.vars.append(it.alloc(), .{ .name = try it.alloc().dupe(u8, name), .cell = cell });
    return cell;
}

/// The global cell with exactly this full name, made when it is
/// not there.
pub fn globalVar(it: *Interp, full: []const u8) Allocator.Error!*Var {
    return (try it.globalEntry(full)).settle();
}

/// The cell of the entry of the global frame with exactly this full
/// name, made when it is not there. The cell can be a link: the
/// caller follows it. An entry of the global frame is never removed
/// while the interpreter lives (`compact` and `reset` make a new
/// frame), so the cell of a name stays the same.
pub fn globalEntry(it: *Interp, full: []const u8) Allocator.Error!*Var {
    if (it.global.find(it.alloc(), full)) |i| return it.global.vars.items[i].cell;
    try it.spaces.index.early(it);
    const cell = try it.newCell();
    const owned = try it.alloc().dupe(u8, full);
    try it.global.vars.append(it.alloc(), .{ .name = owned, .cell = cell });
    try it.spaces.index.varAdded(it, owned);
    return cell;
}

pub inline fn lookup(it: *Interp, f: *Frame, name: []const u8) ?*Var {
    return it.lookupIn(false, f, name);
}

/// The global variable `name` when it exists in Tcl: a cell with a
/// value, or one that `variable` declared. The cell of an unset
/// variable stays in the global frame, and Tcl 8.6 skips it in the
/// lookup of a name in a namespace (ztcl#1237). A link that
/// `upvar`, `namespace upvar`, `global`, or the `variable` of an
/// object made exists in Tcl even when its target has no value.
pub fn liveGlobal(it: *Interp, comptime keep: bool, name: []const u8) ?*Var {
    const i = it.global.find(it.alloc(), name) orelse return null;
    const entry = it.global.vars.items[i].cell;
    const c = if (keep) entry.target() else entry.settle();
    if (entry.v != .link and c.v == .undef and !it.declared.contains(name)) return null;
    return c;
}

pub inline fn lookupIn(it: *Interp, comptime keep: bool, f: *Frame, name: []const u8) ?*Var {
    const i = f.find(it.alloc(), name) orelse return it.lazyLookup(keep, f, name);
    const cell = f.vars.items[i].cell;
    return if (keep) cell.target() else cell.settle();
}

/// A miss of `lookupIn`: links the declared variables that wait in
/// the frame (`oo.flushLazy`), and looks again.
pub noinline fn lazyLookup(it: *Interp, comptime keep: bool, f: *Frame, name: []const u8) ?*Var {
    if (it.lazy_links == 0 or !it.lazyWaits(f, name)) return null;
    it.flushLazyOf(f) catch return null;
    const i = f.find(it.alloc(), name) orelse return null;
    const cell = f.vars.items[i].cell;
    return if (keep) cell.target() else cell.settle();
}

/// `global name` for the cell of the slot of `name` in the proc frame
/// `f`, the current frame: the cell links to the global variable
/// `name`. A plain name of a proc frame needs no qualified name and no
/// search of `f`. A cell with a value or a trace goes to `linkVar`,
/// which gives the error of the general command.
pub fn linkGlobalSlot(it: *Interp, f: *Frame, cell: *Var, name: []const u8, hint: *u32) Error!void {
    if (f == &it.global or f.ns != null) return;
    // The entry at the index of the last call, when it still has the
    // name: no hash of the name. Else the search of the global frame.
    const g = &it.global;
    const h = hint.*;
    const found: ?usize = if (h < g.vars.items.len and sameName(g.vars.items[h].name, name)) h else g.find(it.alloc(), name);
    const target = if (found) |k| blk: {
        hint.* = @intCast(k);
        break :blk g.vars.items[k].cell.target();
    } else try it.linkTarget(g, name);
    switch (cell.v) {
        .undef => {
            cell.v = .{ .link = target };
            try it.noteLink(f, target);
        },
        .link => |t| if (t != target) try it.relink(f, cell, target),
        else => try it.linkVar(name, target),
    }
}

/// True when the variable `name` of the current frame is one of a
/// namespace: a `namespace eval` has no variables of its own, and a name
/// with `::` names a namespace in each frame.
pub fn inNamespace(it: *Interp, name: []const u8) bool {
    return it.frame.ns != null or it.frame == &it.global or qualified(name);
}

/// Whether `name` has `::`. Each `upvar` asks, and most names are short
/// with no colon, so a plain loop finds that first.
pub inline fn qualified(name: []const u8) bool {
    for (name) |c| {
        if (c == ':') return std.mem.indexOf(u8, name, "::") != null;
    }
    return false;
}

/// Makes `name` in the current frame a link to `target`. A link that
/// `upvar`, `namespace upvar`, or `global` makes in a `namespace eval`, or
/// for a name with `::`, is a variable of the namespace, as in Tcl: it
/// stays after the end of the frame.
pub fn linkVar(it: *Interp, name: []const u8, target: *Var) Error!void {
    if (splitName(name)[1] != null) return it.failCode("TCL UPVAR LOCAL_ELEMENT", "bad variable name \"{s}\": can't create a scalar variable that looks like an array element", .{name});
    const space = it.inNamespace(name);
    // A variable that can outlive the frame of the link keeps it
    // counted while the interpreter lives.
    if (target.v == .elem and space) target.v.elem.owner = null;
    if (space and !it.parentNsExists(name)) return it.failWord("TCL LOOKUP VARNAME", name, "can't create \"{s}\": parent namespace doesn't exist", .{name});
    if (!space and it.lazy_links != 0) try it.flushLazyOf(it.frame);
    const f = if (space) &it.global else it.frame;
    const cell = if (space) try it.globalEntry(try it.qualify(name)) else if (f.find(it.alloc(), name)) |i| f.vars.items[i].cell else {
        const cell = try it.newCell();
        cell.v = .{ .link = target };
        cell.next_free = null;
        try it.noteLink(f, target);
        return f.vars.append(it.alloc(), .{ .name = try it.alloc().dupe(u8, name), .cell = cell });
    };
    if (cell == target) return it.failCode("TCL UPVAR SELF", "can't upvar from variable to itself", .{});
    switch (cell.v) {
        .link, .undef => return it.relink(f, cell, target),
        .traced => |t| if (!t.constant) return it.failCode("TCL UPVAR TRACED", "variable \"{s}\" has traces: can't use for upvar", .{name}),
        else => {},
    }
    return it.failCode("TCL UPVAR EXISTS", "variable \"{s}\" already exists", .{name});
}

/// Splits "a(i)" into the array name and the index.
pub fn splitName(name: []const u8) struct { []const u8, ?[]const u8 } {
    if (name.len > 0 and name[name.len - 1] == ')') {
        if (std.mem.indexOfScalar(u8, name, '(')) |open| {
            return .{ name[0..open], name[open + 1 .. name.len - 1] };
        }
    }
    return .{ name, null };
}

pub fn readRef(it: *Interp, r: *const VarRef) Error!Value {
    if (r.index) |parts| {
        it.dropElem();
        // An index of one part needs no copy of its string.
        const idx = if (parts.len == 1 and parts[0] == .lit) parts[0].lit else if (parts.len == 1) try it.str(try it.evalPart(&parts[0])) else try it.concatParts(parts);
        // A local array goes through the slot hint, as a scalar does.
        if (it.slotCell(r.name, &@constCast(r).hint)) |c| {
            if (c.v == .arr) if (c.v.arr.get(idx)) |v| return v;
        }
        return it.getElem(r.name, idx);
    }
    if (it.slotCell(r.name, &@constCast(r).hint)) |c| {
        if (c.v == .val) return c.v.val;
    }
    const cell = try it.findVar(it.frame, r.name, false);
    if (cell) |c| switch (c.v) {
        .val => |v| return v,
        .arr => return it.readFail(.read, r.name, "can't read \"{s}\": variable is array", .{r.name}),
        .traced => return trace.read(it, c, r.name, null),
        .elem => |e| return it.readElemLink(e, r.name),
        // A cell with no value is a variable that `variable` declared, or
        // one that a link names: Tcl found it, so the read gives TCL READ
        // VARNAME (as in tclsh: `namespace eval n {variable v}; set n::v`).
        // A cell that an `unset` left behind is not found: a lookup.
        .undef => {
            if (it.declared.contains(try it.qualify(r.name)) or it.linked(c)) {
                return it.readFail(.read, r.name, "can't read \"{s}\": no such variable", .{r.name});
            }
        },
        else => {},
    };
    return it.readFail(.lookup, r.name, "can't read \"{s}\": no such variable", .{r.name});
}

pub fn getElem(it: *Interp, name: []const u8, idx: []const u8) Error!Value {
    it.dropElem();
    const cell = try it.findVar(it.frame, name, false);
    if (cell) |c| switch (c.v) {
        .arr => |m| {
            if (elemOrDefault(m, idx)) |v| return v;
            return it.readFail(.read, name, "can't read \"{s}({s})\": no such element in array", .{ name, idx });
        },
        .val => return it.readFail(.lookup_elem, name, "can't read \"{s}({s})\": variable isn't array", .{ name, idx }),
        .traced => return trace.read(it, c, name, idx),
        else => {},
    };
    return it.readFail(.lookup_elem, name, "can't read \"{s}({s})\": no such variable", .{ name, idx });
}

/// Reads a variable by its full name ("a" or "a(i)").
pub fn getVar(it: *Interp, full: []const u8) Error!Value {
    const name, const idx = splitName(full);
    if (idx) |i| return it.getElem(name, i);
    const r: VarRef = .{ .name = name };
    return it.readRef(&r);
}

/// Reads a variable and runs no read trace.
pub fn getVarPlain(it: *Interp, full: []const u8) Error!Value {
    const name, const idx = splitName(full);
    const cell = try it.findVar(it.frame, name, false);
    if (cell != null and cell.?.v == .traced) return trace.after(it, cell.?, name, idx);
    if (idx == null and cell != null and cell.?.v == .elem) {
        const e = cell.?.v.elem;
        if (e.array.v == .traced) return trace.after(it, e.array, e.name, e.index);
    }
    return it.getVar(full);
}

/// As `getVarOpt`, with no read trace.
pub fn getVarQuiet(it: *Interp, full: []const u8) Error!?Value {
    it.dropElem();
    const name, const idx = splitName(full);
    const cell = try it.findVar(it.frame, name, false) orelse return null;
    if (cell.v == .traced) {
        return switch (cell.v.traced.inner) {
            .val => |v| if (idx == null) v else null,
            .arr => |m| if (idx) |i| elemOrDefault(m, i) else null,
            .undef => null,
        };
    }
    if (idx == null and cell.v == .elem) return it.elemValue(cell.v.elem);
    return it.getVarOpt(full);
}

/// The value of a variable for a command that changes it, such as `incr`,
/// `lappend`, and `dict set`: null when it has none, and as in Tcl also
/// when a read trace fails.
pub fn getVarOpt(it: *Interp, full: []const u8) Error!?Value {
    it.dropElem();
    const name, const idx = splitName(full);
    const cell = try it.findVar(it.frame, name, false) orelse return null;
    if (idx == null and cell.v == .val) return cell.v.val;
    if (cell.v == .traced) return trace.readForChange(it, cell, name, idx);
    if (cell.v == .elem and idx == null) {
        const e = cell.v.elem;
        if (e.array.v == .traced) {
            it.traces.shown = name;
            defer it.traces.shown = null;
            return trace.readForChange(it, e.array, e.name, e.index);
        }
        return it.elemValue(e);
    }
    if (idx) |i| return if (cell.v == .arr) elemOrDefault(cell.v.arr, i) else null;
    return if (cell.v == .val) cell.v.val else null;
}

/// Writes a variable and gives the result of the command that wrote:
/// `v`, or the empty string when a write trace unset the variable. Tcl
/// does the same in TclPtrSetVarIdx (generic/tclVar.c): it returns the
/// empty object when the Var is undefined after the write traces ran.
/// `set`, `append`, `lappend`, and `incr` all take this path.
pub fn setVarResult(it: *Interp, full: []const u8, v: Value) Error!Value {
    it.traces.write_wiped = false;
    // The count comes before the write: a trace can remove the last trace.
    const traced = it.traces.vars != 0;
    try it.setVar(full, v);
    if (it.traces.write_wiped) {
        it.traces.write_wiped = false;
        return Value.empty;
    }
    // A write trace can change the value: Tcl gives the value of the
    // variable after the traces (varPtr->value.objPtr).
    // A trace can unset the variable, or make it an array: the result is
    // then empty.
    if (traced) return it.getVarPlain(full) catch |e| if (e == error.TclError) Value.empty else e;
    return v;
}

/// Writes a variable by its full name ("a" or "a(i)").
pub fn setVar(it: *Interp, full: []const u8, v: Value) Error!void {
    it.dropElem();
    const name, const idx = splitName(full);
    const cell = if (std.mem.indexOf(u8, name, "::") == null)
        (try it.findVar(it.frame, name, true)).?
    else if (try it.findVar(it.frame, name, false)) |c| c else blk: {
        if (!it.parentNsExists(name)) return it.failWords(&.{ "TCL", "LOOKUP", "VARNAME", name }, "can't set \"{s}\": parent namespace doesn't exist", .{full});
        break :blk (try it.findVar(it.frame, name, true)).?;
    };
    if (idx == null and cell.plainStore()) {
        cell.v = .{ .val = v };
        return;
    }
    if (cell.v == .traced) return trace.write(it, cell, name, idx, v);
    if (cell.v == .dead) {
        const what = if (cell.v.dead == .namespace) "variable in deleted namespace" else "element in deleted array";
        if (idx != null) return it.failWords(&.{ "TCL", "LOOKUP", "VARNAME", name }, "can't set \"{s}\": upvar refers to {s}", .{ full, what });
        return it.failWords(&.{ "TCL", "WRITE", "VARNAME" }, "can't set \"{s}\": upvar refers to {s}", .{ full, what });
    }
    if (cell.v == .elem) {
        if (idx != null) return it.readFail(.lookup_elem, name, "can't set \"{s}\": variable isn't array", .{full});
        return it.writeElemLink(cell.v.elem, v, name);
    }
    if (idx) |i| {
        switch (cell.v) {
            .undef => {
                const m = try newArray(it.alloc());
                cell.v = .{ .arr = m };
            },
            .arr => {},
            else => return it.readFail(.lookup_elem, name, "can't set \"{s}\": variable isn't array", .{full}),
        }
        return I.setElem(cell.v.arr, it.alloc(), i, v);
    }
    if (cell.v == .arr) return it.failCode("TCL WRITE VARNAME", "can't set \"{s}\": variable is array", .{full});
    cell.v = .{ .val = v };
}

/// True when the namespace of a new qualified variable exists. A
/// relative name is below the current namespace.
pub fn parentNsExists(it: *Interp, name: []const u8) bool {
    const at = std.mem.lastIndexOf(u8, name, "::") orelse return true;
    // A run of more than two colons is one separator.
    var space = ns_mod.squeeze(it.alloc(), std.mem.trimEnd(u8, name[0..at], ":")) catch return false;
    if (std.mem.startsWith(u8, name, "::")) {
        space = std.mem.trimStart(u8, space, ":");
        return ns_mod.known(it, "::", space) catch false;
    }
    // A relative name makes its variable below the current namespace
    // only: the fall-back to the global namespace is for a lookup, not
    // for a new variable (TclLookupSimpleVar of tclVar.c, Tcl 8.6.16:
    // TclGetNamespaceForQualName gives varNsPtr from the current
    // namespace).
    if (it.ns.len == 0) return it.spaces.names.contains(space);
    var buf: [512]u8 = undefined;
    const full = std.fmt.bufPrint(&buf, "{s}::{s}", .{ it.ns, space }) catch return true;
    return it.spaces.names.contains(full);
}

/// A level as Tcl reads an int: any form of `value.parseInt` within
/// 32 bits, signed or unsigned, taken as a signed 32-bit number, so
/// -0xffffffff is 1.
pub fn levelInt(text: []const u8) ?i64 {
    const n = value.parseIntStrict(text) orelse return null;
    if (n < -0xffffffff or n > 0xffffffff) return null;
    return @as(i32, @bitCast(@as(u32, @truncate(@as(u64, @bitCast(n))))));
}

/// The error of a level word that names no frame.
pub fn badLevel(it: *Interp, spec: []const u8) Error {
    const code = try value.newList(it.alloc(), &.{ .{ .str = "TCL" }, .{ .str = "LOOKUP" }, .{ .str = "LEVEL" }, .{ .str = spec } });
    return it.failCode(try it.str(code), "bad level \"{s}\"", .{spec});
}

/// The frame at a level word of `uplevel` and `upvar` ("1", "#0").
/// Returns null when the word is not a level.
/// `frameAt` of a value. A level that is an integer in range, such as
/// the literal 1 of `upvar 1 x y`, needs no string form: a call of
/// such a proc made a string "1" at each call (ztcl#2469).
pub fn frameAtValue(it: *Interp, v: Value) Error!?*Frame {
    if (v == .int and v.int >= 0 and v.int <= it.frame.level) {
        const target = it.frame.level - @as(u32, @intCast(v.int));
        var f = it.frame;
        while (f.level > target) f = f.parent.?;
        return f;
    }
    return it.frameAt(try it.str(v));
}

pub fn frameAt(it: *Interp, spec: []const u8) Error!?*Frame {
    var target: u32 = undefined;
    if (it.tcl9()) {
        // TclObjGetFrame (tclProc.c, Tcl 9.1): a level is an int in 32
        // bits, with no wrap, and a number that is no level is bad.
        if (spec.len > 0 and spec[0] == '#') {
            const n = value.parseIntStrict(spec[1..]) orelse return it.badLevel(spec);
            if (n < 0 or n > it.frame.level) return it.badLevel(spec);
            target = @intCast(n);
        } else if (value.parseIntStrict(spec)) |up| {
            if (up < 0 or up > it.frame.level) return it.badLevel(spec);
            target = it.frame.level - @as(u32, @intCast(up));
        } else return null;
        var f9 = it.frame;
        while (f9.level > target) f9 = f9.parent.?;
        return f9;
    }
    if (spec.len > 0 and spec[0] == '#') {
        const n = levelInt(spec[1..]) orelse return it.badLevel(spec);
        if (n < 0 or n > it.frame.level) return it.badLevel(spec);
        target = @intCast(n);
    } else if (levelInt(spec)) |up| {
        // A negative number is not a level: it is the first word of
        // the script, unless it starts with a digit (0xffffffff).
        if (up < 0) return if (std.ascii.isDigit(spec[0])) it.badLevel(spec) else null;
        if (up > it.frame.level) return it.badLevel(spec);
        target = it.frame.level - @as(u32, @intCast(up));
    } else if (spec.len > 0 and std.ascii.isDigit(spec[0])) {
        // A word that starts with a digit is a level, as in Tcl.
        return it.badLevel(spec);
    } else return null;
    var f = it.frame;
    while (f.level > target) f = f.parent.?;
    return f;
}
