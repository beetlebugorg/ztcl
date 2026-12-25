//! The links of variables: `upvar` and `global` links, the links to an element of an array, and their end.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const I = @import("interp.zig");
const Interp = I.Interp;
const std = @import("std");
const Allocator = std.mem.Allocator;
const value = @import("../value.zig");
const trace = @import("../trace.zig");
const features = @import("../features.zig");
const Value = I.Value;
const Error = I.Error;
const newArray = I.newArray;
const elemOrDefault = I.elemOrDefault;
const Var = I.Var;
const ElemLink = I.ElemLink;
const Frame = I.Frame;
const host_margin: usize = 128;
const compact = Interp.compact;
const call = Interp.call;
const lookup = Interp.lookup;
const linkVar = Interp.linkVar;
const splitName = Interp.splitName;

/// Removes a variable. Returns false when there is none.
/// Makes `name` in the current proc frame a link to `target`, a cell
/// that `pinCell` counts, when `name` is a local of the frame with no
/// value. The link has no count of its own: `next_free` of the link
/// cell is `&I.uncounted`, so the end of the frame and `relink` do not
/// take it out of the count. False when the frame needs the general
/// path, `linkVar`.
pub fn linkFast(it: *Interp, name: []const u8, target: *Var) bool {
    const f = it.frame;
    if (f.ns != null or f == &it.global or target.v == .elem) return false;
    // The declared variables that wait in another frame (`oo.flushLazy`)
    // do not change this frame. A frame of a method links its bound
    // names before its own names wait.
    if (comptime features.on("oo")) if (it.lazy_links != 0 and @import("../oo.zig").lazyPending(it, f)) return false;
    if (name.len == 0 or name[name.len - 1] == ')' or std.mem.indexOfScalar(u8, name, ':') != null) return false;
    const i = f.find(it.alloc(), name) orelse return false;
    const cell = f.vars.items[i].cell;
    if (cell.v != .undef) return false;
    cell.v = .{ .link = target };
    cell.next_free = &I.uncounted;
    return true;
}

/// Counts one link to `cell` for its owner, as the cells of an
/// object (`oo.Object.cells`): an unset then keeps its global entry.
pub fn pinCell(it: *Interp, cell: *Var) Allocator.Error!void {
    try it.noteLink(null, cell);
}

/// Takes the count of `pinCell` away.
pub fn unpinCell(it: *Interp, cell: *Var) void {
    it.dropLink(cell);
}

/// Counts a link to `target` from a cell of the frame `f`.
pub fn noteLink(it: *Interp, f: ?*Frame, target: *Var) Allocator.Error!void {
    if (f) |fr| fr.links = true;
    const gop = try it.var_links.getOrPut(it.alloc(), target);
    if (!gop.found_existing) {
        gop.value_ptr.* = 1;
        return;
    }
    if (gop.value_ptr.* == 0) it.var_link_zeros -= 1;
    gop.value_ptr.* += 1;
}

/// Makes the cell `cell` of the frame `f` a link to `target`.
pub fn relink(it: *Interp, f: *Frame, cell: *Var, target: *Var) Allocator.Error!void {
    if (cell.v == .link and cell.next_free != &I.uncounted) it.dropLink(cell.v.link);
    cell.v = .{ .link = target };
    cell.next_free = null;
    try it.noteLink(f, target);
}

pub fn dropLink(it: *Interp, target: *Var) void {
    const n = it.var_links.getPtr(target) orelse return;
    if (n.* == 0) return;
    n.* -= 1;
    if (n.* != 0) return;
    if (target.v == .undef) it.var_link_strays +|= 1;
    // The entry stays with the count 0, so the next link of the same
    // cell, as at each call of a method or a proc with `global`, finds
    // it. A remove at each end of a call left a tombstone, and the
    // tombstones filled the table: each lookup probed most of it.
    // When half of the entries are 0, they go, and a rehash takes the
    // tombstones out.
    it.var_link_zeros += 1;
    if (it.var_link_zeros < 64 or it.var_link_zeros * 2 < it.var_links.count()) return;
    var keys: std.ArrayList(*Var) = .empty;
    defer keys.deinit(it.counter.child);
    var e = it.var_links.iterator();
    while (e.next()) |kv| if (kv.value_ptr.* == 0) keys.append(it.counter.child, kv.key_ptr.*) catch return;
    for (keys.items) |k| _ = it.var_links.remove(k);
    it.var_links.rehash(std.hash_map.AutoContext(*Var){});
    it.var_link_zeros = 0;
}

/// True when a link names the cell `cell`.
pub fn linked(it: *Interp, cell: *Var) bool {
    return (it.var_links.get(cell) orelse 0) != 0;
}

/// Takes the links of the cells of a frame that ends out of the
/// count.
pub noinline fn frameLinksGone(it: *Interp, f: *Frame) void {
    for (f.vars.items) |e| if (e.cell.v == .link and e.cell.next_free != &I.uncounted) it.dropLink(e.cell.v.link);
    f.links = false;
}

/// Counts again the links that live after `compact`: those of the
/// global frame and the element links.
pub fn countLinks(it: *Interp) Allocator.Error!void {
    it.var_links = .empty;
    it.var_link_zeros = 0;
    it.var_link_strays = 0;
    it.global.links = false;
    for (it.global.vars.items) |e| if (e.cell.v == .link) try it.noteLink(&it.global, e.cell.v.link);
    for (it.elem_list.items) |e| try it.noteLink(null, e.array);
}

/// Removes the entry of the global variable `name` after its unset,
/// so that a script that makes and unsets many names keeps no memory
/// for each one (ztcl#2460). The entry stays when a link or a
/// declaration still names it, or when `name` does not name the
/// entry of `cell` itself.
pub fn dropGlobal(it: *Interp, name: []const u8, cell: *Var) Allocator.Error!void {
    if (it.var_links_lost or it.linked(cell)) return;
    const full = if (std.mem.startsWith(u8, name, "::"))
        std.mem.trimStart(u8, name, ":")
    else if (it.frame == &it.global and std.mem.indexOf(u8, name, "::") == null)
        name
    else
        return;
    if (it.declared.contains(full)) return;
    const g = &it.global;
    const i = g.find(it.alloc(), full) orelse return;
    if (g.vars.items[i].cell != cell) return;
    it.spaces.index.varGone(g.vars.items[i].name);
    it.removeGlobalAt(i);
    it.global_drops +%= 1;
}

/// Removes the entries of the global variables with no value that no link and
/// no declaration names. `unset data` after `upvar #0 $name data` cannot
/// remove the entry of `$name`: the link still names it, and it ends later
/// (ztcl#2627). The next unset does it here, when the count of such links is
/// at least half of the entries, so the walk costs constant time for each.
fn sweepGlobals(it: *Interp) void {
    if (it.var_links_lost or it.var_link_strays < 64) return;
    const g = &it.global;
    if (it.var_link_strays < g.vars.items.len / 2) return;
    it.var_link_strays = 0;
    var i = g.vars.items.len;
    while (i > 0) {
        i -= 1;
        const e = g.vars.items[i];
        if (e.cell.v != .undef or it.linked(e.cell) or it.declared.contains(e.name)) continue;
        it.spaces.index.varGone(e.name);
        it.removeGlobalAt(i);
        it.global_drops +%= 1;
    }
}

/// Removes the entry `i` of the global frame: the last entry takes
/// its place.
pub fn removeGlobalAt(it: *Interp, i: usize) void {
    const g = &it.global;
    const last = g.vars.items.len - 1;
    if (g.indexed != 0) {
        if (g.index.remove(g.vars.items[i].name)) g.tidy();
        if (i != last) {
            const moved = g.vars.items[last].name;
            if (last < g.indexed) {
                if (g.index.getPtr(moved)) |p| p.* = @intCast(i);
            } else if (i < g.indexed) {
                g.index.put(it.alloc(), moved, @intCast(i)) catch g.dropIndex();
            }
        }
        if (g.indexed != 0 and last < g.indexed) g.indexed -= 1;
    }
    _ = g.vars.swapRemove(i);
}

pub fn unsetVar(it: *Interp, full: []const u8) Error!bool {
    it.dropElem();
    const name, const idx = splitName(full);
    const cell = try it.findVar(it.frame, name, false) orelse return false;
    if (cell.v == .traced) {
        // A trace that runs on the variable can unset it, and the command
        // that started the trace uses the cell after it.
        const busy = cell.v.traced.busy != null;
        const existed = try trace.unset(it, cell, name, idx);
        // The entry goes too, but not when an unset trace set the variable
        // again or put a trace on it.
        if (idx == null and !busy and cell.v == .undef) try forget(it, name, cell);
        return existed;
    }
    if (cell.v == .elem) {
        const e = cell.v.elem;
        if (e.array.v == .traced) {
            it.traces.shown = name;
            defer it.traces.shown = null;
            return trace.unset(it, e.array, e.name, e.index);
        }
        return e.array.v == .arr and e.array.v.arr.orderedRemove(e.index);
    }
    if (idx) |i| {
        if (cell.v != .arr) return false;
        return cell.v.arr.orderedRemove(i);
    }
    if (cell.v == .undef) return false;
    if (cell.v == .arr) it.arrayGone(cell);
    cell.v = .undef;
    try forget(it, name, cell);
    return true;
}

/// A declared variable that `unset` removes is no longer declared, and its
/// entry goes (`dropGlobal`).
fn forget(it: *Interp, name: []const u8, cell: *Var) Error!void {
    _ = it.declared.swapRemove(name);
    if (it.ns.len > 0) _ = it.declared.swapRemove(try it.qualify(name));
    try it.dropGlobal(name, cell);
    sweepGlobals(it);
}

pub fn elemValue(it: *Interp, e: *ElemLink) Error!?Value {
    it.dropElem();
    if (e.dead) return null;
    return switch (e.array.v) {
        .arr => |m| elemOrDefault(m, e.index),
        .traced => |t| if (t.inner == .arr) elemOrDefault(t.inner.arr, e.index) else null,
        else => null,
    };
}

pub fn readElemLink(it: *Interp, e: *ElemLink, local: []const u8) Error!Value {
    it.dropElem();
    if (e.dead) return it.readFail(.lookup, local, "can't read \"{s}\": no such variable", .{local});
    if (e.array.v == .traced) {
        it.traces.shown = local;
        defer it.traces.shown = null;
        return trace.read(it, e.array, e.name, e.index);
    }
    if (e.array.v == .arr) {
        if (elemOrDefault(e.array.v.arr, e.index)) |v| return v;
    }
    // The link is a variable of its own: Tcl names the local name.
    return it.readFail(.lookup, local, "can't read \"{s}\": no such variable", .{local});
}

pub fn writeElemLink(it: *Interp, e: *ElemLink, v: Value, local: []const u8) Error!void {
    it.dropElem();
    if (e.dead) return it.failWords(&.{ "TCL", "WRITE", "VARNAME" }, "can't set \"{s}\": upvar refers to element in deleted array", .{local});
    const cell = e.array;
    if (cell.v == .traced) {
        it.traces.shown = local;
        defer it.traces.shown = null;
        return trace.write(it, cell, e.name, e.index, v);
    }
    if (cell.v == .undef) {
        const m = try newArray(it.alloc());
        cell.v = .{ .arr = m };
    }
    if (cell.v != .arr) return it.failWords(&.{ "TCL", "LOOKUP", "VARNAME", e.name }, "can't set \"{s}({s})\": variable isn't array", .{ e.name, e.index });
    const gop = try cell.v.arr.getOrPut(it.alloc(), e.index);
    if (!gop.found_existing) gop.key_ptr.* = try it.alloc().dupe(u8, e.index);
    gop.value_ptr.* = v;
}

/// Marks dead each link to an element of the array `cell`, which
/// goes away.
pub fn arrayGone(it: *Interp, cell: *Var) void {
    var k: usize = 0;
    while (k < it.elem_list.items.len) {
        const e = it.elem_list.items[k];
        if (e.array != cell) {
            k += 1;
            continue;
        }
        e.dead = true;
        _ = it.elem_list.swapRemove(k);
        // A dead link does not use the cell again.
        it.dropLink(cell);
    }
}

/// The links to array elements of the frame `f` end with it. An
/// array that has no value yet becomes an empty array, as the array
/// that a link to an element makes in Tcl.
pub fn elemLinksGone(it: *Interp, f: *Frame) void {
    for (f.vars.items) |e| {
        const c = if (e.cell.v == .link) e.cell.v.link else e.cell;
        if (c.v != .elem) continue;
        const link = c.v.elem;
        // The variable of a deeper frame that linked to the same cell
        // ends first: the link counts until the frame that made it
        // ends (ztcl#2459).
        if (link.owner != f) continue;
        link.owner = null;
        it.traces.vars -= 1;
        // The inline forms check the count once for each epoch.
        it.epoch += 1;
        const at = std.mem.indexOfScalar(*ElemLink, it.elem_list.items, link) orelse continue;
        _ = it.elem_list.swapRemove(at);
        it.dropLink(link.array);
    }
}

/// Makes a cell that links to an element of an array.
pub fn elemCell(it: *Interp, array: *Var, name: []const u8, index: []const u8) Allocator.Error!*Var {
    it.dropElem();
    // A link to an element makes the array, as in Tcl.
    switch (array.v) {
        .undef => array.v = .{ .arr = try newArray(it.alloc()) },
        .traced => |t| if (t.inner == .undef) {
            t.inner = .{ .arr = try newArray(it.alloc()) };
        },
        else => {},
    }
    const e = try it.alloc().create(ElemLink);
    e.* = .{ .array = array, .name = try it.alloc().dupe(u8, name), .index = try it.alloc().dupe(u8, index), .owner = if (it.frame == &it.global or it.frame.ns != null) null else it.frame };
    // The link leaves the count with its place in `elem_list`: at the end of
    // its frame, or of the array.
    try it.noteLink(null, array);
    const c = try it.newCell();
    c.v = .{ .elem = e };
    try it.elem_list.append(it.alloc(), e);
    // The count also turns the inline stores off for element links.
    it.traces.vars += 1;
    it.epoch += 1;
    return c;
}
