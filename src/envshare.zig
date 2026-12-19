//! The array `env` that the interps of one family share, as in Tcl,
//! where `env` is the environment of the process. An interp with the
//! capability `env` starts a family, and each child with the capability
//! joins the family of its parent with the elements of the parent at
//! that time (env.test). A write or an unset of an element in one
//! member reaches the array of each other member. `unset env` removes the
//! interp from its family: its next array `env` is its own (env-5.2).
//! An interp with no capability `env` has no array `env`.
//!
//! Each member keeps its own copy of each value, so a member that goes
//! away leaves no value of its memory in the others. The family and its
//! list of members come from the backing allocator, so they outlive a
//! reset of an arena.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("interp/interp.zig");
const trace = @import("trace.zig");

const Interp = interp.Interp;
const Value = interp.Value;
const Allocator = std.mem.Allocator;

pub const Family = struct {
    members: std.ArrayList(*Interp) = .empty,
    gpa: Allocator,
};

/// The family of the array `env` of `it`, or null.
fn familyOf(it: *Interp) ?*Family {
    const cell = (it.findVar(&it.global, "env", false) catch return null) orelse return null;
    if (cell.v != .traced) return null;
    return cell.v.traced.env;
}

/// Fills the array `env` of `it`: from the family of its parent, or else
/// from `pairs`, the environment of the host. The array then belongs to
/// a family.
pub fn fill(it: *Interp, pairs: []const [:0]const u8) Allocator.Error!void {
    const from = if (it.parent) |p| familyOf(p) else null;
    if (from) |fam| {
        const p = it.parent.?;
        const pcell = (p.findVar(&p.global, "env", false) catch null).?;
        if (pcell.v.traced.inner == .arr) {
            var iter = pcell.v.traced.inner.arr.iterator();
            while (iter.next()) |kv| try setOwn(it, kv.key_ptr.*, p.str(kv.value_ptr.*) catch continue);
        }
        return attach(it, fam);
    }
    for (pairs) |pair| {
        const eq = std.mem.indexOfScalar(u8, pair, '=') orelse continue;
        // A name of Windows such as `=C:` starts with `=`.
        if (eq == 0) continue;
        try setOwn(it, pair[0..eq], pair[eq + 1 ..]);
    }
    if (comptime @import("builtin").os.tag == .windows) try windowsHome(it);
    const fam = try it.heap.backing.create(Family);
    fam.* = .{ .gpa = it.heap.backing };
    return attach(it, fam);
}

/// With no HOME, Tcl on Windows sets `env(HOME)` from HOMEDRIVE and
/// HOMEPATH, or else from USERPROFILE (env-9.0, env-9.1).
fn windowsHome(it: *Interp) Allocator.Error!void {
    const map = try ownMap(it);
    if (map.get("HOME") != null) return;
    const drive = if (map.get("HOMEDRIVE")) |v| it.str(v) catch null else null;
    const path = if (map.get("HOMEPATH")) |v| it.str(v) catch null else null;
    if (drive != null and path != null) {
        const home = try std.mem.concat(it.alloc(), u8, &.{ drive.?, path.? });
        defer it.alloc().free(home);
        return setOwn(it, "HOME", home);
    }
    if (map.get("USERPROFILE")) |v| {
        const p = it.str(v) catch return;
        return setOwn(it, "HOME", p);
    }
}

/// Sets `::env(name)` of `it` with no trace and no reach to the family.
fn setOwn(it: *Interp, name: []const u8, val: []const u8) Allocator.Error!void {
    const map = try ownMap(it);
    const a = it.alloc();
    const gop = try map.getOrPut(a, name);
    if (!gop.found_existing) gop.key_ptr.* = try a.dupe(u8, name);
    gop.value_ptr.* = .{ .str = try a.dupe(u8, val) };
}

/// The map of the array `env` of `it`, made when it is missing.
fn ownMap(it: *Interp) Allocator.Error!*interp.ArrayMap {
    const cell = (it.findVar(&it.global, "env", true) catch return error.OutOfMemory).?;
    switch (cell.v) {
        .arr => |m| return m,
        .traced => |t| {
            if (t.inner != .arr) t.inner = .{ .arr = try interp.newArray(it.alloc()) };
            return t.inner.arr;
        },
        else => {
            const m = try interp.newArray(it.alloc());
            cell.v = .{ .arr = m };
            return m;
        },
    }
}

/// Puts the array `env` of `it` in `fam`: the cell becomes a traced cell
/// whose writes and unsets reach the other members.
fn attach(it: *Interp, fam: *Family) Allocator.Error!void {
    const map = try ownMap(it);
    const cell = (it.findVar(&it.global, "env", false) catch return error.OutOfMemory).?;
    if (cell.v == .traced) {
        cell.v.traced.env = fam;
    } else {
        const t = try it.alloc().create(trace.Traced);
        t.* = .{ .inner = .{ .arr = map }, .env = fam, .counted = false };
        cell.v = .{ .traced = t };
    }
    if (it.env_family) |old| leave(it, old);
    try fam.members.append(fam.gpa, it);
    it.env_family = fam;
}

/// Takes `it` out of `fam`, at `unset env` and at the end of the interp.
pub fn leave(it: *Interp, fam: *Family) void {
    for (fam.members.items, 0..) |m, i| if (m == it) {
        _ = fam.members.orderedRemove(i);
        break;
    };
    if (it.env_family == fam) it.env_family = null;
    if (fam.members.items.len == 0) {
        fam.members.deinit(fam.gpa);
        fam.gpa.destroy(fam);
    }
}

/// The map of the array `env` of member `m` while it is still in `fam`.
fn memberMap(m: *Interp, fam: *Family) ?*interp.ArrayMap {
    const cell = (m.findVar(&m.global, "env", false) catch return null) orelse return null;
    if (cell.v != .traced or cell.v.traced.env != fam or cell.v.traced.inner != .arr) return null;
    return cell.v.traced.inner.arr;
}

/// A write of `env(name)` in `it`: each other member gets a copy.
pub fn wrote(it: *Interp, fam: *Family, name: []const u8, v: Value) interp.Error!void {
    const text = try it.str(v);
    for (fam.members.items) |m| {
        if (m == it) continue;
        const map = memberMap(m, fam) orelse continue;
        const a = m.alloc();
        const gop = try map.getOrPut(a, name);
        if (!gop.found_existing) gop.key_ptr.* = try a.dupe(u8, name);
        gop.value_ptr.* = .{ .str = try a.dupe(u8, text) };
    }
}

/// An unset of `env(name)` in `it`: each other member drops it.
pub fn removed(it: *Interp, fam: *Family, name: []const u8) void {
    for (fam.members.items) |m| {
        if (m == it) continue;
        const map = memberMap(m, fam) orelse continue;
        _ = map.orderedRemove(name);
    }
}
