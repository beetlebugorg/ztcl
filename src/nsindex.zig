//! The index of the members of each namespace (`NsIndex`), for the fast
//! path of `namespace delete` in `ns.zig`. It keeps the children, the
//! ensembles, the global variables, and the targets of the paths of each
//! namespace, so the delete of an empty namespace reads only that
//! namespace, and its time does not grow with the size of the process.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Allocator = std.mem.Allocator;
const interp = @import("interp/interp.zig");
const cmds = @import("cmds.zig");
const Ensemble = @import("ns.zig").Ensemble;
const ensembleCall = @import("ns.zig").ensembleCall;
const Interp = interp.Interp;
const Error = interp.Error;

/// The members of each namespace, for the fast path of `namespace
/// delete`. It is made at the first delete, or before the tables have more
/// than `early_size` entries, so no delete reads a large table to make it.
/// Each change of a member changes it after that, also a general delete.
/// A compaction of the heap and a delete of the global namespace make it
/// not valid; the next new member or delete makes it again. The commands
/// have their counts in `Interp.commands` (`Commands.per_ns`).
pub const NsIndex = struct {
    /// The count of entries of the tables at which the index is made. The
    /// built-in commands and namespaces are about 500.
    const early_size = 1024;

    /// The names of the global entries of one namespace. A set, so an
    /// unset in a namespace with many variables stays quick.
    const Names = std.StringArrayHashMapUnmanaged(void);

    valid: bool = false,
    /// The count of the children of each namespace, by its name.
    kids: std.StringHashMapUnmanaged(u32) = .empty,
    /// The namespaces of the ensembles.
    ens: std.StringHashMapUnmanaged(void) = .empty,
    /// The names of the global entries of each namespace, by the name of
    /// the namespace: the names of its own variables, not of a child.
    vars: std.StringHashMapUnmanaged(Names) = .empty,
    /// Each namespace that a namespace path names, kept while the index
    /// lives. A namespace out of this set is in no path, so its delete
    /// needs no scan of the paths: each object of Tcl 9 has a path.
    path_targets: std.StringHashMapUnmanaged(void) = .empty,
    /// The namespaces that have a member in the tables and are in no table
    /// themselves, as `oo` before its first use, or the namespace of an
    /// ensemble that stayed after a delete of a running namespace. A
    /// delete of a namespace above one of them takes the general path,
    /// which finds each member by the start of its name.
    strays: std.ArrayList([]const u8) = .empty,
    /// `strays` can miss a namespace: a trace ran in a delete, or a
    /// namespace ended while it ran. The next general delete reads them
    /// again, and each delete is general until then.
    loose: bool = false,
    /// The removes of each map since its last rehash
    /// (`interp.removeTidy`).
    kids_removed: u32 = 0,
    ens_removed: u32 = 0,
    vars_removed: u32 = 0,
    targets_removed: u32 = 0,

    pub fn spaceOfVar(name: []const u8) ?[]const u8 {
        const i = std.mem.lastIndexOf(u8, name, "::") orelse return null;
        return name[0..i];
    }

    pub fn invalidate(x: *NsIndex) void {
        x.* = .{};
    }

    /// The count of entries that a build reads.
    pub fn size(it: *const Interp) usize {
        return it.spaces.names.count() +| it.commands.count() +| it.global.vars.items.len;
    }

    /// Makes the index when the tables grow to `early_size`. Call it before
    /// a new namespace, command, or global variable goes in its table.
    pub inline fn early(x: *NsIndex, it: *Interp) Allocator.Error!void {
        if (!x.valid and size(it) >= early_size) try x.fill(it);
    }

    /// Makes the index for a delete, which pays for the entries.
    pub fn build(x: *NsIndex, it: *Interp) Error!void {
        try cmds.chargeEntries(it, size(it));
        try x.fill(it);
    }

    /// Makes the index from the tables of `it`: it reads each table once.
    pub fn fill(x: *NsIndex, it: *Interp) Allocator.Error!void {
        const a = it.alloc();
        x.invalidate();
        errdefer x.invalidate();
        for (it.spaces.names.keys()) |k| {
            const i = std.mem.lastIndexOf(u8, k, "::") orelse continue;
            const parent = it.spaces.names.getKey(k[0..i]) orelse k[0..i];
            const gop = try x.kids.getOrPut(a, parent);
            gop.value_ptr.* = if (gop.found_existing) gop.value_ptr.* + 1 else 1;
        }
        var iter = it.commands.iterator();
        while (iter.next()) |e| {
            const c = e.value_ptr.*;
            if (c.impl == .native and c.impl.native == &ensembleCall) {
                const en: *Ensemble = @ptrCast(@alignCast(c.ctx.?));
                try x.ens.put(a, en.ns, {});
            }
        }
        for (it.global.vars.items) |e| {
            const space = spaceOfVar(e.name) orelse continue;
            const gop = try x.vars.getOrPut(a, space);
            if (!gop.found_existing) gop.value_ptr.* = .empty;
            try gop.value_ptr.put(a, e.name, {});
        }
        if (it.spaces.global.path) |path| for (path) |p| try x.path_targets.put(a, p, {});
        for (it.spaces.names.values()) |rec| if (rec.path) |path| for (path) |p| try x.path_targets.put(a, p, {});
        try it.commands.recount(a);
        try x.findStrays(it);
        x.valid = true;
    }

    /// Reads `strays` again. A namespace that ended and still runs can get
    /// more of them.
    pub fn findStrays(x: *NsIndex, it: *Interp) Allocator.Error!void {
        x.strays = .empty;
        var ens = x.ens.keyIterator();
        while (ens.next()) |k| try x.strayIf(it, k.*);
        var vars = x.vars.keyIterator();
        while (vars.next()) |k| try x.strayIf(it, k.*);
        var commands = it.commands.per_ns.keyIterator();
        while (commands.next()) |k| try x.strayIf(it, k.*);
        x.loose = it.spaces.dying.items.len != 0;
    }

    pub fn strayIf(x: *NsIndex, it: *Interp, space: []const u8) Allocator.Error!void {
        if (space.len != 0 and !it.spaces.names.contains(space)) try x.strays.append(it.alloc(), space);
    }

    /// The new command `key` has a namespace that is perhaps in no table.
    pub fn commandAdded(x: *NsIndex, it: *const Interp, key: []const u8) void {
        if (!x.valid) return;
        const space = spaceOfVar(key) orelse return;
        if (!it.spaces.names.contains(space)) x.loose = true;
    }

    /// A namespace path `path` is set.
    pub fn pathSet(x: *NsIndex, it: *Interp, path: []const []const u8) Allocator.Error!void {
        if (!x.valid) return;
        for (path) |p| x.path_targets.put(it.alloc(), p, {}) catch |e| {
            x.invalidate();
            return e;
        };
    }

    pub fn childAdded(x: *NsIndex, it: *Interp, parent: []const u8) Allocator.Error!void {
        if (!x.valid) return;
        const gop = x.kids.getOrPut(it.alloc(), parent) catch |e| {
            x.invalidate();
            return e;
        };
        gop.value_ptr.* = if (gop.found_existing) gop.value_ptr.* + 1 else 1;
    }

    pub fn ensembleAdded(x: *NsIndex, it: *Interp, space: []const u8) Allocator.Error!void {
        if (!x.valid) return;
        if (space.len != 0 and !it.spaces.names.contains(space)) x.loose = true;
        x.ens.put(it.alloc(), space, {}) catch |e| {
            x.invalidate();
            return e;
        };
    }

    /// The global entry `name` is new.
    pub fn varAdded(x: *NsIndex, it: *Interp, name: []const u8) Allocator.Error!void {
        if (!x.valid) return;
        const space = spaceOfVar(name) orelse return;
        const gop = x.vars.getOrPut(it.alloc(), space) catch |e| {
            x.invalidate();
            return e;
        };
        if (!gop.found_existing) {
            gop.value_ptr.* = .empty;
            if (!it.spaces.names.contains(space)) x.loose = true;
        }
        gop.value_ptr.put(it.alloc(), name, {}) catch |e| {
            x.invalidate();
            return e;
        };
    }

    /// The global entry `name` goes.
    pub fn varGone(x: *NsIndex, name: []const u8) void {
        if (!x.valid) return;
        const space = spaceOfVar(name) orelse return;
        const list = x.vars.getPtr(space) orelse return x.invalidate();
        if (!list.swapRemove(name)) x.invalidate();
    }

    /// The global entry `name` goes, and with it each other entry of its
    /// namespace.
    pub fn spaceVarsGone(x: *NsIndex, name: []const u8) void {
        _ = interp.removeTidy(&x.vars, &x.vars_removed, spaceOfVar(name) orelse return);
    }

    /// The namespace `name` left the table of the namespaces.
    pub fn childGone(x: *NsIndex, name: []const u8) void {
        if (!x.valid) return;
        const parent = spaceOfVar(name) orelse return;
        const n = x.kids.getPtr(parent) orelse return x.invalidate();
        n.* -= 1;
        if (n.* == 0) _ = interp.removeTidy(&x.kids, &x.kids_removed, parent);
    }

    /// No path names `name` now. A new namespace of the name can be in one.
    pub fn targetGone(x: *NsIndex, it: *const Interp, name: []const u8) void {
        if (!it.spaces.names.contains(name)) _ = interp.removeTidy(&x.path_targets, &x.targets_removed, name);
    }

    /// Safety builds: the index has each member that the tables have, and
    /// `kids`, `vars`, and the counts of the commands have no other one.
    pub fn check(x: *const NsIndex, it: *const Interp) void {
        if (!x.valid) return;
        var n: usize = 0;
        for (it.spaces.names.keys()) |k| if (spaceOfVar(k)) |parent| {
            n += 1;
            if (!x.kids.contains(parent)) @panic("namespace index: no child");
        };
        var kids = x.kids.valueIterator();
        while (kids.next()) |v| n -%= v.*;
        if (n != 0) @panic("namespace index: the count of children");
        for (it.global.vars.items) |e| if (spaceOfVar(e.name)) |space| {
            n += 1;
            const list = x.vars.getPtr(space) orelse @panic("namespace index: no variables");
            if (!list.contains(e.name)) @panic("namespace index: no variable");
        };
        var vars = x.vars.valueIterator();
        while (vars.next()) |v| n -%= v.count();
        if (n != 0) @panic("namespace index: the count of all variables");
        var iter = it.commands.iterator();
        while (iter.next()) |e| {
            n += 1;
            const c = e.value_ptr.*;
            if (it.commands.per_ns_valid and it.commands.countIn(@TypeOf(it.commands).spaceOf(e.key_ptr.*)) == 0) @panic("namespace index: no command");
            if (c.impl != .native or c.impl.native != &ensembleCall) continue;
            const en: *const Ensemble = @ptrCast(@alignCast(c.ctx.?));
            if (!x.ens.contains(en.ns)) @panic("namespace index: no ensemble");
        }
        if (it.commands.per_ns_valid) {
            var counts = it.commands.per_ns.valueIterator();
            while (counts.next()) |v| n -%= v.*;
            if (n != 0) @panic("namespace index: the count of commands");
        }
        if (it.spaces.global.path) |path| for (path) |p| if (!x.path_targets.contains(p)) @panic("namespace index: no path");
        for (it.spaces.names.values()) |rec| if (rec.path) |path| for (path) |p| if (!x.path_targets.contains(p)) @panic("namespace index: no path");
    }
};
