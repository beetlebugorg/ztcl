//! Namespaces: the `namespace` command.
//!
//! A namespace is a prefix of names. The command `a::b::f` has the key
//! "a::b::f" in the command table, and the variable `a::b::x` is a
//! global cell with the name "a::b::x". The interpreter has a current
//! namespace. A proc runs in the namespace of its name, and
//! `namespace eval` runs a script in a frame of the namespace.
//!
//! An imported command is a second key for the same `Command`, so its
//! `name` field gives the origin. `Interp.import_from` keeps the key that
//! each import key came from, so an import of an import follows the
//! forget or the delete of the import in the middle. A name with no
//! command goes to the unknown handler of the namespace
//! (`dispatchUnknown`).
//!
//! `namespace delete` of an empty namespace, with no child, no ensemble, no
//! command, and no variable, takes the fast path of `NsIndex`: it reads only
//! the members of the namespace. The namespace of an object at its destroy
//! can also have variables and the commands `my` and `myclass`. The general
//! path reads each namespace, command, and global variable, and keeps the
//! index correct.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Allocator = std.mem.Allocator;
const interp = @import("interp/interp.zig");
const value = @import("value.zig");
const cmds = @import("cmds.zig");
const trace = @import("trace.zig");
const builtinens = @import("builtinens.zig");
const ended = @import("nsended.zig");
const Value = value.Value;
const Interp = interp.Interp;
const Cmd = interp.Cmd;
const Error = interp.Error;

/// The record of a namespace: its name, its parent, and the state that
/// belongs to it. `Interp.spaces.names` maps the name to the record, and
/// `Interp.spaces.global` is the record of the global namespace. The record
/// goes with its namespace at `namespace delete` (ztcl#2469).
pub const Namespace = struct {
    /// The key of the namespace: the full name with no leading "::".
    name: []const u8,
    /// The parent namespace, or null for the global namespace.
    parent: ?*Namespace,
    /// The `namespace path`: full names with no leading "::", or null.
    /// Set it only with `Interp.setNsPath`. In Tcl 9.1 each object has one.
    path: ?[]const []const u8 = null,
    /// The exports and the unknown handler, or null when the namespace
    /// has none: most namespaces, as those of objects, have none, and
    /// their record stays small.
    more: ?*NsMore = null,
    mark: Mark = .{},

    pub const Mark = packed struct(u64) {
        /// An object has this namespace, also when a script removed the
        /// command `my`: the delete of the namespace ends the object.
        object: bool = false,
        /// The place of the namespace in the order of creation. A fast
        /// delete moves the last entry of `Spaces.names`, and `namespace
        /// children` lists the namespaces in this order.
        order: u63 = 0,
    };

    pub fn exportList(r: *const Namespace) []const []const u8 {
        return if (r.more) |m| m.exports.items else &.{};
    }

    pub fn searchPath(r: *const Namespace) ?[]const []const u8 {
        return r.path;
    }

    pub fn unknownHandler(r: *const Namespace) ?Value {
        return if (r.more) |m| m.unknown else null;
    }

    /// The part `more`, made when it is not there.
    pub fn moreOf(r: *Namespace, a: Allocator) Allocator.Error!*NsMore {
        if (r.more) |m| return m;
        const m = try a.create(NsMore);
        m.* = .{};
        r.more = m;
        return m;
    }
};

/// The rare state of a namespace (`Namespace.more`).
pub const NsMore = struct {
    /// The patterns of `namespace export`.
    exports: std.ArrayList([]const u8) = .empty,
    /// The handler of `namespace unknown`, or null.
    unknown: ?Value = null,
};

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

    fn spaceOfVar(name: []const u8) ?[]const u8 {
        const i = std.mem.lastIndexOf(u8, name, "::") orelse return null;
        return name[0..i];
    }

    pub fn invalidate(x: *NsIndex) void {
        x.* = .{};
    }

    /// The count of entries that a build reads.
    fn size(it: *const Interp) usize {
        return it.spaces.names.count() +| it.commands.count() +| it.global.vars.items.len;
    }

    /// Makes the index when the tables grow to `early_size`. Call it before
    /// a new namespace, command, or global variable goes in its table.
    pub inline fn early(x: *NsIndex, it: *Interp) Allocator.Error!void {
        if (!x.valid and size(it) >= early_size) try x.fill(it);
    }

    /// Makes the index for a delete, which pays for the entries.
    fn build(x: *NsIndex, it: *Interp) Error!void {
        try cmds.chargeEntries(it, size(it));
        try x.fill(it);
    }

    /// Makes the index from the tables of `it`: it reads each table once.
    fn fill(x: *NsIndex, it: *Interp) Allocator.Error!void {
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
    fn findStrays(x: *NsIndex, it: *Interp) Allocator.Error!void {
        x.strays = .empty;
        var ens = x.ens.keyIterator();
        while (ens.next()) |k| try x.strayIf(it, k.*);
        var vars = x.vars.keyIterator();
        while (vars.next()) |k| try x.strayIf(it, k.*);
        var commands = it.commands.per_ns.keyIterator();
        while (commands.next()) |k| try x.strayIf(it, k.*);
        x.loose = it.spaces.dying.items.len != 0;
    }

    fn strayIf(x: *NsIndex, it: *Interp, space: []const u8) Allocator.Error!void {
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
    fn spaceVarsGone(x: *NsIndex, name: []const u8) void {
        _ = interp.removeTidy(&x.vars, &x.vars_removed, spaceOfVar(name) orelse return);
    }

    /// The namespace `name` left the table of the namespaces.
    fn childGone(x: *NsIndex, name: []const u8) void {
        if (!x.valid) return;
        const parent = spaceOfVar(name) orelse return;
        const n = x.kids.getPtr(parent) orelse return x.invalidate();
        n.* -= 1;
        if (n.* == 0) _ = interp.removeTidy(&x.kids, &x.kids_removed, parent);
    }

    /// No path names `name` now. A new namespace of the name can be in one.
    fn targetGone(x: *NsIndex, it: *const Interp, name: []const u8) void {
        if (!it.spaces.names.contains(name)) _ = interp.removeTidy(&x.path_targets, &x.targets_removed, name);
    }

    /// Safety builds: the index has each member that the tables have, and
    /// `kids`, `vars`, and the counts of the commands have no other one.
    fn check(x: *const NsIndex, it: *const Interp) void {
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

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

/// The part of a name before the last "::".
pub fn qualifiers(name: []const u8) []const u8 {
    const i = std.mem.lastIndexOf(u8, name, "::") orelse return "";
    var end = i;
    while (end > 0 and name[end - 1] == ':') end -= 1;
    return name[0..end];
}

/// The part of a name after the last "::".
pub fn tail(name: []const u8) []const u8 {
    const i = std.mem.lastIndexOf(u8, name, "::") orelse return name;
    return name[i + 2 ..];
}

/// The full name of a namespace word, with no leading "::".
pub fn resolve(it: *Interp, word: []const u8) Error![]const u8 {
    const full = try it.qualify(std.mem.trimEnd(u8, word, ":"));
    if (std.mem.startsWith(u8, word, "::")) return squeeze(it.alloc(), std.mem.trimStart(u8, std.mem.trimEnd(u8, word, ":"), ":"));
    return squeeze(it.alloc(), std.mem.trimEnd(u8, full, ":"));
}

/// A name with each run of two or more colons as one "::", as Tcl reads
/// a namespace path: `a:::::b` is `a::b`. One colon stays a character of
/// a name.
pub fn squeeze(a: std.mem.Allocator, name: []const u8) Allocator.Error![]const u8 {
    if (std.mem.indexOf(u8, name, ":::") == null) return name;
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < name.len) {
        if (name[i] == ':' and i + 1 < name.len and name[i + 1] == ':') {
            while (i < name.len and name[i] == ':') i += 1;
            try out.appendSlice(a, "::");
            continue;
        }
        try out.append(a, name[i]);
        i += 1;
    }
    return out.items;
}

/// The key of the namespace that `text` names, from the current
/// namespace, or the error of a name of no namespace.
pub fn existing(it: *Interp, text: []const u8) Error![]const u8 {
    const space = try resolve(it, text);
    if (!try known(it, text, space)) return notFound(it, text);
    return it.internNs(space);
}

/// The error for a namespace name that names no namespace. A relative
/// name gives the current namespace too.
fn notFound(it: *Interp, text: []const u8) Error {
    const code = try std.fmt.allocPrint(it.alloc(), "TCL LOOKUP NAMESPACE {s}", .{text});
    if (std.mem.startsWith(u8, text, "::")) return it.failCode(code, "namespace \"{s}\" not found", .{text});
    return it.failCode(code, "namespace \"{s}\" not found in \"::{s}\"", .{ text, it.ns });
}

pub fn display(it: *Interp, name: []const u8) Error!Value {
    // The global namespace needs no new string.
    if (name.len == 0) return .{ .str = "::" };
    return .{ .str = try std.fmt.allocPrint(it.alloc(), "::{s}", .{name}) };
}

/// True when the namespace exports the command name.
fn exported(it: *Interp, space: []const u8, name: []const u8) Error!bool {
    const rec = it.nsRecord(space) orelse return false;
    const pats = rec.exportList();
    try cmds.chargeEntries(it, pats.len);
    for (pats) |p| if (try cmds.globSteps(it, p, name, false)) return true;
    return false;
}

const Ensemble = struct {
    ns: []const u8,
    /// Pairs: a subcommand and the words that it stands for.
    map: []const Value = &.{},
    subs: ?[]const Value = null,
    params: []const Value = &.{},
    prefixes: bool = true,
    unknown: ?Value = null,
};

/// True when `c` is an ensemble whose `exists` runs the original
/// `info exists`: no -parameters, no -subcommands, and a map with the
/// word `exists` to `::tcl::info::exists`, the command of the map of
/// `builtinens.zig`. The guard of the bytecode keeps the inline form of
/// `info exists` for such an ensemble (`vm.baseSafe`).
pub fn keepsInfoExists(it: *Interp, c: *const interp.Command) bool {
    if (c.impl != .native or c.impl.native != &ensembleCall) return false;
    const e: *const Ensemble = @ptrCast(@alignCast(c.ctx.?));
    if (e.params.len != 0 or e.subs != null) return false;
    var k: usize = 0;
    const target = while (k + 1 < e.map.len) : (k += 2) {
        const key = it.str(e.map[k]) catch return false;
        if (eql(key, "exists")) break e.map[k + 1];
    } else return false;
    const words = it.list(target) catch return false;
    if (words.len != 1 or !eql(it.str(words[0]) catch return false, "::tcl::info::exists")) return false;
    const sub = it.commands.get("tcl::info::exists") orelse return false;
    return builtinens.isOriginalSub(it, sub, &.{ "info", "exists" }, cmds.coreFn("info").?);
}

fn ensembleOf(it: *Interp, name: []const u8) ?*Ensemble {
    const c = it.findCommand(name) orelse return null;
    if (c.impl != .native or c.impl.native != &ensembleCall) return null;
    return @ptrCast(@alignCast(c.ctx.?));
}

/// The ensemble of the command `name`: an ensemble of a script, or a
/// built-in ensemble of Tcl with the map of `builtinens.zig`. With
/// `own`, a built-in ensemble becomes an ensemble of a script with that
/// map, so a script can change it: the guard of the bytecode then takes
/// the slow path for it.
fn ensembleFor(it: *Interp, name: []const u8, own: bool) Error!?*Ensemble {
    if (ensembleOf(it, name)) |e| return e;
    const c = it.findCommand(name) orelse return null;
    return builtinEnsemble(it, c, own);
}

/// The ensemble of the built-in ensemble `c`, with the map of
/// `builtinens.zig`. With `own`, `c` becomes that ensemble.
pub fn builtinEnsemble(it: *Interp, c: *interp.Command, own: bool) Error!?*Ensemble {
    const b = builtinens.of(it, c) orelse return null;
    const a = it.alloc();
    const map = try a.alloc(Value, b.map.len * 2);
    for (b.map, 0..) |pair, k| {
        map[2 * k] = .{ .str = pair[0] };
        map[2 * k + 1] = .{ .str = try std.fmt.allocPrint(a, "::{s}", .{pair[1]}) };
    }
    const e = try a.create(Ensemble);
    e.* = .{ .ns = try it.internNs(b.ns), .map = map, .prefixes = b.prefixes };
    try it.spaces.index.ensembleAdded(it, e.ns);
    if (own) {
        try builtinens.make(it);
        c.impl = .{ .native = ensembleCall };
        c.ctx = e;
        it.epoch += 1;
    }
    return e;
}

/// Applies one option of `create` or `configure`.
fn ensembleOption(it: *Interp, e: *Ensemble, o: []const u8, v: Value, creating: bool) Error!void {
    if (eql(o, "-map")) {
        const l = try it.list(v);
        if (l.len % 2 != 0) return it.failCode("TCL VALUE DICTIONARY", "missing value to go with key", .{});
        var k: usize = 1;
        while (k < l.len) : (k += 2) {
            if ((try it.list(l[k])).len == 0) return it.failCode("TCL ENSEMBLE EMPTY_TARGET", "ensemble subcommand implementations must be non-empty lists", .{});
        }
        // A target name that is not absolute is qualified in the
        // current namespace, as in Tcl: the namespace of the ensemble
        // for `create`, and the caller's for `configure`.
        const out = try it.alloc().dupe(Value, l);
        k = 1;
        while (k < out.len) : (k += 2) {
            const words = try it.list(out[k]);
            const first = try it.str(words[0]);
            if (std.mem.startsWith(u8, first, "::")) continue;
            const w = try it.alloc().dupe(Value, words);
            w[0] = .{ .str = if (it.ns.len == 0) try std.fmt.allocPrint(it.alloc(), "::{s}", .{first}) else try std.fmt.allocPrint(it.alloc(), "::{s}::{s}", .{ it.ns, first }) };
            out[k] = try value.newList(it.alloc(), w);
        }
        // The map is a dict: a repeated key keeps its place, and the last
        // value wins (namespace-42.10).
        var n: usize = 0;
        k = 0;
        while (k < out.len) : (k += 2) {
            const key = try it.str(out[k]);
            var j: usize = 0;
            var dup = false;
            while (j < n) : (j += 2) {
                if (eql(try it.str(out[j]), key)) {
                    out[j + 1] = out[k + 1];
                    dup = true;
                    break;
                }
            }
            if (!dup) {
                out[n] = out[k];
                out[n + 1] = out[k + 1];
                n += 2;
            }
        }
        e.map = out[0..n];
    } else if (eql(o, "-subcommands")) {
        const l = try it.list(v);
        e.subs = if (l.len == 0) null else l;
    } else if (eql(o, "-parameters")) {
        e.params = try it.list(v);
    } else if (eql(o, "-prefixes")) {
        e.prefixes = try @import("expr.zig").truthy(it, v);
    } else if (eql(o, "-unknown")) {
        e.unknown = if ((try it.list(v)).len == 0) null else v;
    } else if (eql(o, "-namespace") and !creating) {
        return it.failCode("TCL ENSEMBLE READ_ONLY", "option -namespace is read-only", .{});
    } else return badEnsembleOption(it, o, creating);
}

fn badEnsembleOption(it: *Interp, o: []const u8, creating: bool) Error {
    const code = try std.fmt.allocPrint(it.alloc(), "TCL LOOKUP INDEX option {s}", .{o});
    if (creating) return it.failCode(code, "bad option \"{s}\": must be -command, -map, -parameters, -prefixes, -subcommands, or -unknown", .{o});
    return it.failCode(code, "bad option \"{s}\": must be -map, -namespace, -parameters, -prefixes, -subcommands, or -unknown", .{o});
}

fn ensembleOptionName(word: []const u8) []const u8 {
    for ([_][]const u8{ "-map", "-namespace", "-parameters", "-prefixes", "-subcommands", "-unknown", "-command" }) |n| {
        if (word.len > 1 and std.mem.startsWith(u8, n, word)) return n;
    }
    return word;
}

fn ensembleRead(it: *Interp, e: *Ensemble, o: []const u8) Error!Value {
    const a = it.alloc();
    if (eql(o, "-map")) return value.newList(a, e.map);
    if (eql(o, "-namespace")) return display(it, e.ns);
    if (eql(o, "-parameters")) return value.newList(a, e.params);
    if (eql(o, "-prefixes")) return .{ .int = @intFromBool(e.prefixes) };
    if (eql(o, "-subcommands")) return value.newList(a, e.subs orelse &.{});
    if (eql(o, "-unknown")) return e.unknown orelse Value.empty;
    return badEnsembleOption(it, o, false);
}

/// `namespace ensemble create`, `configure`, and `exists`.
fn ensemble(it: *Interp, args: []const Value) Error!Value {
    const a = it.alloc();
    if (args.len < 1) return it.wrongArgs("namespace ensemble subcommand ?arg ...?");
    const word = try it.str(args[0]);
    var sub: []const u8 = word;
    for ([_][]const u8{ "configure", "create", "exists" }) |n| {
        if (word.len >= 2 and std.mem.startsWith(u8, n, word)) sub = n;
    }
    if (eql(sub, "exists")) {
        if (args.len != 2) return it.wrongArgs("namespace ensemble exists cmdname");
        return .{ .int = @intFromBool((try ensembleFor(it, try it.str(args[1]), false)) != null) };
    }
    if (eql(sub, "configure")) {
        if (args.len < 2) return it.wrongArgs("namespace ensemble configure cmdname ?-option value ...?");
        const name = try it.str(args[1]);
        // A read leaves a built-in ensemble native; a change makes it an
        // ensemble of a script.
        const e = (try ensembleFor(it, name, args.len > 3 and args.len % 2 == 0)) orelse {
            if (it.commandKey(name) == null) return it.failCode(try std.fmt.allocPrint(a, "TCL LOOKUP COMMAND {s}", .{name}), "unknown command \"{s}\"", .{name});
            return it.failCode(try std.fmt.allocPrint(a, "TCL LOOKUP ENSEMBLE {s}", .{name}), "\"{s}\" is not an ensemble command", .{name});
        };
        if (args.len == 2) {
            var out: std.ArrayList(Value) = .empty;
            for ([_][]const u8{ "-map", "-namespace", "-parameters", "-prefixes", "-subcommands", "-unknown" }) |o| {
                try out.append(a, .{ .str = o });
                try out.append(a, try ensembleRead(it, e, o));
            }
            return value.wrapList(a, out.items);
        }
        if (args.len == 3) return ensembleRead(it, e, ensembleOptionName(try it.str(args[2])));
        if (args.len % 2 != 0) return it.wrongArgs("namespace ensemble configure cmdname ?-option value ...?");
        var i: usize = 2;
        while (i + 1 < args.len) : (i += 2) try ensembleOption(it, e, ensembleOptionName(try it.str(args[i])), args[i + 1], false);
        it.epoch += 1;
        return Value.empty;
    }
    if (!eql(sub, "create")) return it.failCode("TCL LOOKUP INDEX subcommand", "bad subcommand \"{s}\": must be configure, create, or exists", .{word});
    if (args.len % 2 != 1) return it.wrongArgs("namespace ensemble create ?option value ...?");
    const e = try a.create(Ensemble);
    e.* = .{ .ns = it.ns };
    try it.spaces.index.ensembleAdded(it, e.ns);
    var name: []const u8 = it.ns;
    var i: usize = 1;
    while (i + 1 < args.len) : (i += 2) {
        const o = ensembleOptionName(try it.str(args[i]));
        if (eql(o, "-command")) {
            name = try it.qualify(try it.str(args[i + 1]));
            name = std.mem.trimStart(u8, name, ":");
        } else try ensembleOption(it, e, o, args[i + 1], true);
    }
    if (name.len == 0) return it.fail("an ensemble of the global namespace needs -command", .{});
    try builtinens.defining(it, name);
    const c = try a.create(interp.Command);
    c.* = .{ .name = name, .impl = .{ .native = ensembleCall }, .ctx = e };
    const prev = try cmds.replace(it, name);
    try it.commands.put(a, name, c);
    it.epoch += 1;
    try cmds.takeImports(it, name, prev, c);
    return display(it, name);
}

/// True when a native function is the call of an ensemble.
pub fn isEnsemble(f: interp.NativeFn) bool {
    return f == ensembleCall;
}

/// A copy of the data of an ensemble in the arena of the copier.
/// Deletes the imports that came from the key `key`, and the imports
/// that came from those, and drops the record of `key` itself. The
/// caller removed `key` from the command table.
pub fn dropImportsOf(it: *Interp, key: []const u8) Error!void {
    _ = it.import_from.remove(key);
    if (it.import_from.count() == 0) return;
    const a = it.alloc();
    var work: std.ArrayList([]const u8) = .empty;
    try work.append(a, key);
    while (work.pop()) |k| {
        try cmds.chargeEntries(it, it.import_from.count());
        var gone: std.ArrayList([]const u8) = .empty;
        var iter = it.import_from.iterator();
        while (iter.next()) |e| if (eql(e.value_ptr.*, k)) try gone.append(a, e.key_ptr.*);
        for (gone.items) |g| {
            // The delete traces of the import run, as in Tcl, while the
            // import is still there.
            if (it.traces.imports.contains(g)) if (it.commands.get(g)) |live| {
                trace.commandEvent(it, live, g, "", 2) catch |e| if (e == error.OutOfMemory or it.uncatchable()) return e;
            };
            _ = it.import_from.remove(g);
            _ = it.commands.remove(g);
            try work.append(a, g);
        }
    }
    it.epoch += 1;
}

/// A rename of the key `old` to `new`: the record of the key and the
/// records of the imports that came from it follow the new name.
pub fn renameImportKey(it: *Interp, old: []const u8, new: []const u8) Allocator.Error!void {
    if (it.import_from.count() == 0) return;
    const a = it.alloc();
    if (it.import_from.fetchRemove(old)) |kv| try it.import_from.put(a, new, kv.value);
    var iter = it.import_from.valueIterator();
    while (iter.next()) |v| if (eql(v.*, old)) {
        v.* = new;
    };
}

pub fn copyEnsemble(c: *@import("compact.zig").Copier, ctx: *anyopaque) Allocator.Error!*anyopaque {
    const old: *Ensemble = @ptrCast(@alignCast(ctx));
    const e = try c.a.create(Ensemble);
    e.* = old.*;
    try c.text(&e.ns);
    e.map = try c.vals(old.map);
    e.params = try c.vals(old.params);
    if (old.subs) |l| e.subs = try c.vals(l);
    // The copier records the place of each string and fills it at its
    // end, so the value is copied in its place in the new ensemble: a
    // local copy left the record pointing into the stack (#2140).
    if (e.unknown != null) try c.val(&e.unknown.?);
    return e;
}

/// The subcommand names of an ensemble, sorted.
fn ensembleNames(it: *Interp, e: *Ensemble) Error![]const []const u8 {
    const a = it.alloc();
    var names: std.ArrayList([]const u8) = .empty;
    if (e.subs) |l| {
        for (l) |v| try names.append(a, try it.str(v));
    } else if (e.map.len > 0) {
        var k: usize = 0;
        while (k < e.map.len) : (k += 2) try names.append(a, try it.str(e.map[k]));
    } else {
        const prefix = if (e.ns.len == 0) "" else try std.fmt.allocPrint(a, "{s}::", .{e.ns});
        try cmds.chargeEntries(it, it.commands.count());
        var iter = it.commands.keyIterator();
        while (iter.next()) |k| {
            if (!std.mem.startsWith(u8, k.*, prefix)) continue;
            const rest = k.*[prefix.len..];
            if (std.mem.indexOf(u8, rest, "::") == null and try exported(it, e.ns, rest)) try names.append(a, rest);
        }
    }
    std.mem.sort([]const u8, names.items, {}, struct {
        fn lt(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.order(u8, x, y) == .lt;
        }
    }.lt);
    return names.items;
}

pub fn ensembleCall(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    // A map can name the ensemble itself, so each call is one level.
    try it.checkNative();
    if (it.nest >= it.max_nest) return it.levelFail();
    it.nest += 1;
    defer it.nest -= 1;
    const a = it.alloc();
    const self = try it.selfCommand(argv) orelse return it.fail("invalid command name \"{s}\"", .{try it.str(argv[0])});
    const e: *Ensemble = @ptrCast(@alignCast(self.ctx orelse return it.fail("\"{s}\" is not an ensemble", .{try it.str(argv[0])})));
    var tried_unknown = false;
    // An unknown handler can change the ensemble, such as its
    // -parameters, so the call starts again after it.
    again: while (true) {
        const np = e.params.len;
        if (argv.len < 2 + np) {
            var usage: std.ArrayList(u8) = .empty;
            try usage.appendSlice(a, "wrong # args: should be \"");
            try addWord(a, &usage, try it.str(argv[0]), true);
            for (e.params) |p| try addWord(a, &usage, try it.str(p), false);
            try usage.appendSlice(a, " subcommand ?arg ...?\"");
            it.result = .{ .str = usage.items };
            it.err.code = .{ .str = "TCL WRONGARGS" };
            return error.TclError;
        }
        const params = argv[1 .. 1 + np];
        const sub = try it.str(argv[1 + np]);
        const rest = argv[2 + np ..];
        while (true) {
            var chosen: ?[]const u8 = null;
            var count: usize = 0;
            // An ensemble with no map and no list of subcommands has the
            // exported commands of its namespace. The word is first tried
            // as the exact name of one, with one lookup. The list of the
            // names needs a walk of each command of the interpreter, and a
            // call with an exact name paid for that walk each time.
            if (e.subs == null and e.map.len == 0 and sub.len > 0 and std.mem.indexOf(u8, sub, "::") == null) {
                const key = if (e.ns.len == 0) sub else try std.fmt.allocPrint(a, "{s}::{s}", .{ e.ns, sub });
                if (it.commands.contains(key) and try exported(it, e.ns, sub)) {
                    chosen = sub;
                    count = 1;
                }
            }
            const names: []const []const u8 = if (count == 1) &.{} else try ensembleNames(it, e);
            // An exact name, or the one name that starts with the word.
            for (names) |n| {
                if (eql(n, sub)) {
                    chosen = n;
                    count = 1;
                    break;
                }
                if (e.prefixes and sub.len > 0 and std.mem.startsWith(u8, n, sub)) {
                    chosen = n;
                    count += 1;
                }
            }
            if (count != 1) {
                if (e.unknown != null and !tried_unknown) {
                    tried_unknown = true;
                    var words: std.ArrayList(Value) = .empty;
                    try words.appendSlice(a, try it.list(e.unknown.?));
                    // The handler gets the full name of the ensemble, as in Tcl.
                    try words.append(a, .{ .str = try std.fmt.allocPrint(a, "::{s}", .{std.mem.trimStart(u8, self.name, ":")}) });
                    try words.appendSlice(a, params);
                    try words.append(a, argv[1 + np]);
                    try words.appendSlice(a, rest);
                    // The lines of errorInfo follow TclEnsembleImplementationCmd
                    // of Tcl.
                    const got = it.callWords(words.items) catch |err| switch (err) {
                        error.OutOfMemory => return err,
                        error.TclError => {
                            try it.addErrorText(try it.str(try value.newList(a, words.items)));
                            it.addContext("\n    (ensemble unknown subcommand handler)", .{});
                            return err;
                        },
                        else => {
                            it.result = .{ .str = try std.fmt.allocPrint(a, "unknown subcommand handler returned bad code: {s}", .{codeWord(err)}) };
                            it.err.code = try value.newList(a, &.{ .{ .str = "TCL" }, .{ .str = "ENSEMBLE" }, .{ .str = "UNKNOWN_RESULT" } });
                            it.startContext("\n    result of ensemble unknown subcommand handler: {s}", .{try it.str(try value.newList(a, words.items))});
                            return error.TclError;
                        },
                    };
                    const prefix = it.list(got) catch |err| {
                        if (err == error.TclError) it.startContext("\n    while parsing result of ensemble unknown subcommand handler", .{});
                        return err;
                    };
                    if (prefix.len == 0) continue :again;
                    var run: std.ArrayList(Value) = .empty;
                    try run.appendSlice(a, prefix);
                    try run.appendSlice(a, params);
                    try run.appendSlice(a, rest);
                    return it.callWords(run.items);
                }
                var msg: std.ArrayList(u8) = .empty;
                if (names.len == 0) {
                    try msg.print(a, "unknown subcommand \"{s}\": namespace ::{s} does not export any commands", .{ sub, e.ns });
                } else {
                    try msg.print(a, "unknown {s}subcommand \"{s}\": must be ", .{ if (e.prefixes) "or ambiguous " else "", sub });
                    for (names, 0..) |n, k| {
                        if (k > 0) try msg.appendSlice(a, ", ");
                        if (k > 0 and k == names.len - 1) try msg.appendSlice(a, "or ");
                        try msg.appendSlice(a, n);
                    }
                }
                it.result = .{ .str = msg.items };
                it.err.code = try value.newList(a, &.{ .{ .str = "TCL" }, .{ .str = "LOOKUP" }, .{ .str = "SUBCOMMAND" }, .{ .str = sub } });
                return error.TclError;
            }
            var words: std.ArrayList(Value) = .empty;
            var mapped = false;
            var k: usize = 0;
            while (k < e.map.len) : (k += 2) {
                if (eql(try it.str(e.map[k]), chosen.?)) {
                    try words.appendSlice(a, try it.list(e.map[k + 1]));
                    mapped = true;
                    break;
                }
            }
            // A subcommand of the global namespace is `::foo`; one with no
            // command keeps its plain name, so the error names `foo`, as in Tcl.
            if (!mapped) try words.append(a, .{ .str = if (e.ns.len == 0 and !it.commands.contains(chosen.?)) chosen.? else try std.fmt.allocPrint(a, "{s}{s}::{s}", .{ if (e.ns.len == 0) "" else "::", e.ns, chosen.? }) });
            try words.appendSlice(a, params);
            try words.appendSlice(a, rest);
            // A relative word of the map is a command of the namespace of the
            // ensemble, but the command runs in the namespace of the caller,
            // as in Tcl: `-map {to ::rename}` with `ns to ns foo` makes the
            // command ::foo from the global namespace.
            const saved_ns = it.ns;
            it.setNs(try it.internNs(e.ns));
            const key = it.commandKey(try it.str(words.items[0]));
            it.setNs(saved_ns);
            if (key) |full| words.items[0] = .{ .str = try std.fmt.allocPrint(a, "::{s}", .{full}) };
            const inserted = words.items.len - rest.len;
            const keep = trace.passKeep(it, argv, words.items);
            defer it.traces.keep = keep;
            return it.callWords(words.items) catch |err| {
                if (err == error.TclError) try rewriteWrongArgs(it, words.items[0..inserted], argv[0], params, chosen.?);
                return err;
            };
        }
    }
}

/// The message of a `wrong # args` error of the target of an ensemble,
/// in the words of the call, as Tcl gives it: the target and the
/// parameters that the ensemble inserted (`inserted`) become the name of
/// the ensemble, its parameters, and the full name of the subcommand.
/// `a b` with the map `b {bb foo}` and `proc bb {c d}` gives
/// "wrong # args: should be "a b d"". The usage of the error must start
/// with the name of the target, so the error of a command that the
/// target runs keeps its message.
fn rewriteWrongArgs(it: *Interp, inserted: []const Value, name: Value, params: []const Value, chosen: []const u8) Error!void {
    if (inserted.len == 0) return;
    const code = it.str(it.err.code) catch return;
    if (!eql(code, "TCL WRONGARGS")) return;
    const head = "wrong # args: should be \"";
    const msg = it.str(it.result) catch return;
    if (!std.mem.startsWith(u8, msg, head) or msg.len < head.len + 1 or msg[msg.len - 1] != '"') return;
    const usage = it.list(.{ .str = msg[head.len .. msg.len - 1] }) catch return;
    if (usage.len < inserted.len) return;
    if (!sameCommand(try it.str(usage[0]), try it.str(inserted[0]))) return;
    const a = it.alloc();
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, head);
    try addWord(a, &out, try it.str(name), true);
    // When the target is an ensemble too, a parameter can be its
    // subcommand, which its own rewrite gave in full: the usage has the
    // words of the parameters. Else they have the names of the target.
    const prefix = inserted.len - params.len;
    const target = it.findCommand(try it.str(inserted[0]));
    const inner = if (target) |c| c.impl == .native and c.impl.native == &ensembleCall else false;
    const shown = if (inner) usage[prefix..inserted.len] else params;
    for (shown) |p| try addWord(a, &out, try it.str(p), false);
    try addWord(a, &out, chosen, false);
    for (usage[inserted.len..]) |w| try addWord(a, &out, try it.str(w), false);
    try out.append(a, '"');
    it.result = .{ .str = out.items };
}

/// Appends a word of a usage as a list element, after a space when it
/// is not the first.
pub fn addWord(a: std.mem.Allocator, out: *std.ArrayList(u8), s: []const u8, first: bool) std.mem.Allocator.Error!void {
    if (!first) try out.append(a, ' ');
    try value.appendElement(a, out, s, first);
}

/// True when two names of a command are one command: the same name with
/// no leading "::", or the same last part.
pub fn sameCommand(x: []const u8, y: []const u8) bool {
    const p = std.mem.trimStart(u8, x, ":");
    const q = std.mem.trimStart(u8, y, ":");
    if (eql(p, q)) return true;
    return eql(tail(p), tail(q));
}

fn codeWord(e: Error) []const u8 {
    return switch (e) {
        error.TclBreak => "break",
        error.TclContinue => "continue",
        error.TclReturn => "return",
        else => "error",
    };
}

// ---- unknown ----

/// The default `::unknown` command.
pub fn cmdUnknown(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("unknown commandName ?arg ...?");
    return lookupError(it, try it.str(argv[1]));
}

fn lookupError(it: *Interp, name: []const u8) Error {
    if (@import("features.zig").strippedCommand(it, name)) |f| return @import("features.zig").commandError(it, name, f);
    const a = it.alloc();
    it.result = .{ .str = try std.fmt.allocPrint(a, "invalid command name \"{s}\"", .{name}) };
    it.err.code = try value.newList(a, &.{ .{ .str = "TCL" }, .{ .str = "LOOKUP" }, .{ .str = "COMMAND" }, .{ .str = name } });
    return error.TclError;
}

/// The function of a name with no command. It calls the unknown handler
/// of the current namespace.
pub fn dispatchUnknown(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    const a = it.alloc();
    const name = try it.str(argv[0]);
    var handler: []const Value = &.{.{ .str = "::unknown" }};
    // A namespace with no handler uses the handler of the global
    // namespace, as TclNREvalObjv of Tcl.
    // For the target of an alias, the name of the handler counts from
    // the global namespace, as with TCL_EVAL_INVOKE in TEOV_NotFound
    // (generic/tclBasic.c).
    const invoke = it.spaces.unknown_global;
    it.spaces.unknown_global = false;
    if ((if (it.nsRecord(it.ns)) |r| r.unknownHandler() else null) orelse it.spaces.global.unknownHandler()) |h| handler = try it.list(h);
    if (handler.len == 0) return lookupError(it, name);
    var first = try it.str(handler[0]);
    if (invoke and !std.mem.startsWith(u8, first, "::")) first = try std.mem.concat(a, u8, &.{ "::", first });
    const target = it.findCommand(first) orelse return lookupError(it, name);
    if (target.impl == .native and target.impl.native == &cmdUnknown) return lookupError(it, name);
    try it.checkNative();
    if (it.spaces.unknown_depth >= 64) return it.levelFail();
    it.spaces.unknown_depth += 1;
    defer it.spaces.unknown_depth -= 1;
    const words = try a.alloc(Value, handler.len + argv.len);
    @memcpy(words[0..handler.len], handler);
    @memcpy(words[handler.len..], argv);
    if (invoke) {
        // The handler of an alias target runs from the global frame
        // and namespace, so auto_load looks for the global name
        // (parse-8.12).
        const saved_ns = it.ns;
        const saved_frame = it.frame;
        it.setNs("");
        it.frame = &it.global;
        defer {
            it.setNs(saved_ns);
            it.frame = saved_frame;
        }
        return it.call(target, words, null);
    }
    return it.call(target, words, null);
}

/// Runs a script in a namespace.
pub fn evalIn(it: *Interp, space: []const u8, script: *interp.Script, argv: []const Value) Error!Value {
    const saved_ns = it.ns;
    it.setNs(try it.internNs(space));
    defer it.setNs(saved_ns);
    if (space.len == 0) {
        const saved = it.frame;
        it.frame = &it.global;
        defer it.frame = saved;
        it.next_frame = &it.global;
        return it.evalBody(script, argv, &.{ @intFromPtr(saved), @intFromPtr(saved_ns.ptr) });
    }
    const f = try it.pushFrame(argv);
    defer it.popFrame();
    f.ns = it.ns;
    f.space = it.ns;
    it.next_frame = f;
    return it.evalBody(script, argv, &.{ @intFromPtr(saved_ns.ptr), @intFromPtr(space.ptr) }) catch |e| {
        if (e == error.TclError and it.err.active) {
            it.err.info.print(it.alloc(), "\n    (in namespace eval \"::{s}\" script line {d})", .{ space, it.err.proc_line }) catch {};
        }
        return e;
    };
}

/// `namespace path ?list?`: reads or sets the search path of the
/// current namespace. Each name of a new path must exist.
fn nsPath(it: *Interp, args: []const Value) Error!Value {
    const a = it.alloc();
    if (args.len > 1) return it.wrongArgs("namespace path ?pathList?");
    if (args.len == 0) {
        var out: std.ArrayList(Value) = .empty;
        if (it.nsPath(it.ns)) |path| for (path) |space| try out.append(a, try display(it, space));
        return value.wrapList(a, out.items);
    }
    const words = try it.list(args[0]);
    const path = try a.alloc([]const u8, words.len);
    for (words, path) |w, *out| {
        const text = try it.str(w);
        const space = try resolve(it, text);
        if (!try known(it, text, space)) {
            return notFound(it, text);
        }
        out.* = try it.internNs(space);
    }
    try it.spaces.index.pathSet(it, path);
    if (it.nsRecord(it.ns)) |rec| it.setNsPath(rec, path);
    if (interp.Commands.isObjNs(it.ns)) it.obj_ns_odd = true;
    it.epoch += 1;
    return Value.empty;
}

const ns_sub_names = [_][]const u8{ "children", "code", "current", "delete", "ensemble", "eval", "exists", "export", "forget", "import", "inscope", "origin", "parent", "path", "qualifiers", "tail", "unknown", "upvar", "which" };

/// The full names of the subcommands of `namespace`, each to itself.
const ns_subs = blk: {
    var kvs: [ns_sub_names.len]struct { []const u8, []const u8 } = undefined;
    for (ns_sub_names, 0..) |n, i| kvs[i] = .{ n, n };
    break :blk std.StaticStringMap([]const u8).initComptime(kvs);
};

pub fn cmdNamespace(it: *Interp, argv: []const Value, cmd: ?*Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("namespace subcommand ?arg ...?");
    const a = it.alloc();
    const word = try it.str(argv[1]);
    const args = argv[2..];
    var sub: []const u8 = word;
    var hits: usize = 0;
    // A full name needs one lookup in a table that the compiler builds;
    // a prefix takes the scan.
    if (ns_subs.get(word)) |n| {
        sub = n;
        hits = 1;
    } else for (ns_sub_names) |n| {
        if (eql(n, word)) {
            sub = n;
            hits = 1;
            break;
        }
        if (word.len > 0 and std.mem.startsWith(u8, n, word)) {
            sub = n;
            hits += 1;
        }
    }
    if (hits != 1) sub = word;
    if (eql(sub, "eval")) {
        if (args.len < 2) return it.wrongArgs("namespace eval name arg ?arg...?");
        const name = try it.str(args[0]);
        // Only the global namespace has an empty name (TclGetNamespaceForQualName).
        if (name.len == 0 and it.ns.len > 0) return it.failCode("TCL OPERATION NAMESPACE CREATEGLOBAL", "can't create namespace \"\": only global namespace can have empty name", .{});
        const space = try resolve(it, name);
        if (it.spaces.dying.items.len != 0 and !fromInside(it, name, space)) try startOver(it, space);
        _ = try known(it, name, space);
        if (args.len == 2) return evalIn(it, space, try it.scriptOf(argv, 3, cmd), argv);
        var text: std.ArrayList(u8) = .empty;
        for (args[1..], 0..) |v, i| {
            if (i > 0) try text.append(a, ' ');
            try text.appendSlice(a, try it.str(v));
        }
        return evalIn(it, space, try it.scriptOfValue(.{ .str = text.items }, null), argv);
    }
    if (eql(sub, "inscope")) {
        if (args.len < 2) return it.wrongArgs("namespace inscope name arg ?arg...?");
        const space = try resolve(it, try it.str(args[0]));
        if (!try known(it, try it.str(args[0]), space)) return notFound(it, try it.str(args[0]));
        var text: std.ArrayList(u8) = .empty;
        try text.appendSlice(a, try it.str(args[1]));
        for (args[2..]) |v| {
            try text.append(a, ' ');
            try value.appendElement(a, &text, try it.str(v), true);
        }
        return evalIn(it, space, try it.scriptOfValue(.{ .str = text.items }, null), argv);
    }
    if (eql(sub, "code")) {
        if (args.len != 1) return it.wrongArgs("namespace code arg");
        const text = try it.str(args[0]);
        if (std.mem.startsWith(u8, text, "::namespace inscope ")) return args[0];
        return value.newList(a, &.{ .{ .str = "::namespace" }, .{ .str = "inscope" }, try display(it, it.ns), args[0] });
    }
    if (eql(sub, "current")) {
        if (args.len != 0) return it.wrongArgs("namespace current");
        return display(it, it.ns);
    }
    if (eql(sub, "qualifiers") or eql(sub, "tail")) {
        if (args.len != 1) {
            if (eql(sub, "tail")) return it.wrongArgs("namespace tail string");
            return it.wrongArgs("namespace qualifiers string");
        }
        const s = try it.str(args[0]);
        return .{ .str = if (eql(sub, "tail")) tail(s) else qualifiers(s) };
    }
    if (eql(sub, "exists")) {
        if (args.len != 1) return it.wrongArgs("namespace exists name");
        const space = try resolve(it, try it.str(args[0]));
        return .{ .int = @intFromBool(try known(it, try it.str(args[0]), space) and (it.spaces.dying.items.len == 0 or space.len == 0 or it.spaces.names.contains(space))) };
    }
    if (eql(sub, "parent")) {
        if (args.len > 1) return it.wrongArgs("namespace parent ?name?");
        const space = if (args.len == 1) try resolve(it, try it.str(args[0])) else it.ns;
        if (space.len == 0) return Value.empty;
        // The current namespace can be in its deletion: it still has a parent.
        if (args.len == 1 and !try known(it, try it.str(args[0]), space)) return notFound(it, try it.str(args[0]));
        return display(it, qualifiers(space));
    }
    if (eql(sub, "children")) {
        if (args.len > 2) return it.wrongArgs("namespace children ?name? ?pattern?");
        const space = if (args.len >= 1) try resolve(it, try it.str(args[0])) else it.ns;
        if (args.len >= 1 and !try known(it, try it.str(args[0]), space)) return notFound(it, try it.str(args[0]));
        if (comptime @import("features.zig").on("oo")) if (eql(space, "oo")) try @import("oo.zig").wake(it, "oo::");
        return @import("infonames.zig").children(it, space, if (args.len == 2) try it.str(args[1]) else null);
    }
    if (eql(sub, "delete")) return deleteSpaces(it, args);
    if (eql(sub, "which")) {
        var kind_var = false;
        var i: usize = 0;
        if (args.len == 2) {
            const o = try it.str(args[0]);
            if (o.len > 1 and std.mem.startsWith(u8, "-variable", o)) kind_var = true else if (!(o.len > 1 and std.mem.startsWith(u8, "-command", o))) return it.wrongArgs("namespace which ?-command? ?-variable? name");
            i = 1;
        } else if (args.len != 1) return it.wrongArgs("namespace which ?-command? ?-variable? name");
        const name = try it.str(args[i]);
        if (kind_var) {
            const full = try it.qualify(name);
            if (if (std.mem.startsWith(u8, name, "::")) hidesMember(it, full, null) else unseen(it, full, null)) return Value.empty;
            // An unset variable keeps its cell, and Tcl gives no name
            // for it (ztcl#1237).
            if (it.liveGlobal(true, full) != null) return display(it, full);
            // In Tcl 8.6 a relative name falls back to the global
            // variable. Tcl 9 has no such fallback, as `Interp.findVarIn`.
            if (it.ns.len > 0 and !it.tcl9() and !std.mem.startsWith(u8, name, "::")) {
                if (it.liveGlobal(true, name) != null) return display(it, name);
            }
            return Value.empty;
        }
        const key = it.commandKey(name) orelse return Value.empty;
        // The command of a namespace that is deleted while it runs is not
        // found by name (trace-34.5), though a delete trace can still
        // call it. During the delete of a namespace that does not run, a
        // delete trace finds it (trace-34.4).
        const q = qualifiers(key);
        if (q.len > 0 and !it.spaces.names.contains(q)) {
            const d = it.spaces.hidden;
            if (d.len > 0 and (eql(q, d) or (std.mem.startsWith(u8, q, d) and std.mem.startsWith(u8, q[d.len..], "::")))) return Value.empty;
        }
        return display(it, key);
    }
    if (eql(sub, "origin")) {
        if (args.len != 1) return it.wrongArgs("namespace origin name");
        const text = try it.str(args[0]);
        const key = it.commandKey(text) orelse return it.failCode(try it.str(try value.newList(a, &.{ .{ .str = "TCL" }, .{ .str = "LOOKUP" }, .{ .str = "COMMAND" }, args[0] })), "invalid command name \"{s}\"", .{text});
        return display(it, it.commands.get(key).?.name);
    }
    if (eql(sub, "import")) return importHere(it, args);
    if (eql(sub, "forget")) return forgetHere(it, args);
    if (eql(sub, "unknown")) return unknownHere(it, args);
    if (eql(sub, "upvar")) {
        if (args.len < 1 or args.len % 2 != 1) return it.wrongArgs("namespace upvar ns ?otherVar myVar ...?");
        const space = try resolve(it, try it.str(args[0]));
        if (!try known(it, try it.str(args[0]), space)) return notFound(it, try it.str(args[0]));
        var i: usize = 1;
        while (i + 1 < args.len) : (i += 2) {
            const other = try it.str(args[i]);
            const full = if (space.len > 0) try std.fmt.allocPrint(a, "{s}::{s}", .{ space, other }) else other;
            if (std.mem.indexOf(u8, other, "::") != null and !it.parentNsExists(try std.fmt.allocPrint(a, "::{s}", .{full}))) return cmds.noParent(it, "access", other, Interp.splitName(other)[0]);
            const target = try it.globalVar(full);
            try it.linkVar(try it.str(args[i + 1]), target);
        }
        return Value.empty;
    }
    if (eql(sub, "export")) return exportHere(it, args);
    if (eql(sub, "ensemble")) return ensemble(it, args);
    if (eql(sub, "path")) return nsPath(it, args);
    return it.failCode("TCL LOOKUP INDEX subcommand", "unknown or ambiguous subcommand \"{s}\": must be children, code, current, delete, ensemble, eval, exists, export, forget, import, inscope, origin, parent, path, qualifiers, tail, unknown, upvar, or which", .{word});
}

/// Drops each namespace that is gone from the path of each namespace, as
/// TclTeardownNamespace of Tcl. A path with no gone namespace keeps its
/// list: the scan allocates nothing, so a destroy of an object with many
/// live objects, each with a path, makes no garbage. `only`, the one
/// namespace of a leaf delete, makes the scan compare names in place of
/// a lookup of each entry: the other entries were checked at their own
/// delete.
fn dropGonePaths(it: *Interp, only: ?[]const u8) Error!void {
    if (it.spaces.path_count == 0) return;
    try dropGonePath(it, &it.spaces.global, only);
    for (it.spaces.names.values()) |rec| try dropGonePath(it, rec, only);
}

fn dropGonePath(it: *Interp, rec: *Namespace, only: ?[]const u8) Error!void {
    const a = it.alloc();
    if (rec.path) |*path| {
        const gone = for (path.*) |p| {
            if (p.len == 0) continue;
            if (if (only) |k| std.mem.eql(u8, p, k) else !it.spaces.names.contains(p)) break true;
        } else false;
        if (!gone) return;
        var keep: std.ArrayList([]const u8) = .empty;
        for (path.*) |p| if (p.len == 0 or it.spaces.names.contains(p)) try keep.append(a, p);
        path.* = keep.items;
    }
}

/// `namespace delete ?name ...?`.
pub fn deleteSpaces(it: *Interp, args: []const Value) Error!Value {
    const a = it.alloc();
    // Each name is checked before any namespace goes, as in Tcl.
    for (args) |v| {
        const text = try it.str(v);
        const space = try resolve(it, text);
        if (!try known(it, text, space)) return it.failCode(try std.fmt.allocPrint(a, "TCL LOOKUP NAMESPACE {s}", .{text}), "unknown namespace \"{s}\" in namespace delete command", .{text});
    }
    for (args) |v| {
        const space = try resolve(it, try it.str(v));
        // An earlier name deleted this one as a child.
        if (!try known(it, try it.str(v), space)) continue;
        if (try fastDelete(it, space)) continue;
        // The end of the global namespace makes the tables small, so a new
        // index costs little. A general delete that stops at an error
        // leaves an index that is not complete.
        if (space.len == 0) it.spaces.index.invalidate();
        errdefer it.spaces.index.invalidate();
        // The global namespace loses each command, child, and
        // variable, as TclTeardownNamespace of Tcl; it stays itself.
        const prefix = if (space.len == 0) "" else try std.mem.concat(a, u8, &.{ space, "::" });
        // Each part below is a scan of a whole table.
        try cmds.chargeEntries(it, it.spaces.names.count() +| it.commands.count() +| it.global.vars.items.len);
        // The coroutines of the namespace end before the check of its
        // frames, as in Tcl: one that waits in the namespace would hold it,
        // and the namespace would hold the command.
        if (it.coro_live != null) try dropCoroutines(it, prefix);
        // A namespace that runs now stays until its last frame leaves it.
        const runs_now = space.len > 0 and ended.runs(it, .{ .name = space }, it.ns, null);
        // The object of the namespace ends first. The objects with a
        // command in it do too, or they end with the last frame.
        if (comptime @import("features.zig").on("oo")) try @import("oo.zig").namespaceGone(it, space, if (runs_now) null else prefix);
        // The end of its object deleted the namespace.
        if (space.len > 0 and !it.spaces.names.contains(space)) continue;
        // The namespace, its children, its commands, and its variables.
        var drop: std.ArrayList(usize) = .empty;
        for (it.spaces.names.keys(), 0..) |k, i| {
            if (k.len > 0 and (eql(k, space) or std.mem.startsWith(u8, k, prefix))) try drop.append(a, i);
        }
        // The copy of the name that its frames have.
        const mine = it.spaces.names.getKey(space) orelse space;
        const names = try a.alloc([]const u8, drop.items.len);
        const recs = try a.alloc(*Namespace, drop.items.len);
        const paths = try a.alloc(?[]const []const u8, drop.items.len);
        for (names, recs, paths, drop.items) |*n, *r, *p, i| {
            n.* = it.spaces.names.keys()[i];
            r.* = it.spaces.names.values()[i];
            p.* = r.*.path;
        }
        it.spaces.deletes += 1;
        // The record of each namespace, with its exports, its path, and
        // its unknown handler, goes with it.
        for (drop.items) |i| it.setNsPath(it.spaces.names.values()[i], null);
        try it.spaces.names.orderedRemoveAtMany(a, drop.items);
        for (names) |n| it.spaces.index.childGone(n);
        // The unset traces of the variables of the namespace run after
        // the namespace is gone from the table and before the variables
        // and the commands go, as in tclsh 8.6, which runs them with
        // the full name of the variable. An error of a trace is
        // dropped. A trace can add variables, so the names come first.
        {
            var traced: std.ArrayList([]const u8) = .empty;
            for (it.global.vars.items) |e| {
                if (!std.mem.startsWith(u8, e.name, prefix)) continue;
                if (space.len == 0 and (eql(e.name, "errorInfo") or eql(e.name, "errorCode"))) continue;
                if (e.cell.v == .traced) try traced.append(a, e.name);
            }
            if (traced.items.len != 0) it.spaces.index.loose = true;
            for (traced.items) |name| {
                const at = it.global.find(a, name) orelse continue;
                const cell = it.global.vars.items[at].cell;
                if (cell.v != .traced) continue;
                const full = try std.fmt.allocPrint(a, "::{s}", .{name});
                _ = trace.unset(it, cell, full, null) catch |e| if (e == error.OutOfMemory or it.uncatchable()) return e;
            }
        }
        // A namespace that runs now stays as dying, as the activation
        // count of Tcl: its commands stay, so the script in it can still
        // call them, until the script leaves it (`leftDying`). The
        // commands of a namespace that does not run go now.
        const active = space.len > 0 and ended.runs(it, .{ .name = space }, it.ns, null);
        if (!active) try dropCommands(it, space, prefix, false);
        // A path of another namespace drops a namespace that is gone
        // after its commands go, so a delete trace still finds them by
        // the path (namespace-7.9 of Tcl 9.1, ztcl#2383).
        try dropGonePaths(it, null);
        for (names) |n| it.spaces.index.targetGone(it, n);
        // The entries of the variables go from the global frame, so
        // the table does not grow with each namespace that a script
        // makes and deletes (#1840). A link to a cell keeps the cell,
        // which stays unset, as a variable of a deleted namespace in
        // Tcl. A new variable of the same name gets a new cell.
        // A namespace that runs now, as the namespace of `namespace
        // eval`, keeps its variables until the script leaves it, as
        // the activation count of Tcl (`setNs`).
        if (active) {
            try it.spaces.dying.append(it.alloc(), .{ .name = mine, .names = names, .recs = recs });
            ended.forgetHolders(it, mine);
            for (recs, paths) |r, p| it.setNsPath(r, p);
            it.spaces.leaving = true;
            it.spaces.index.loose = true;
        } else dropVars(it, space);
        it.epoch += 1;
        const x = &it.spaces.index;
        if (x.valid and x.loose and it.spaces.dying.items.len == 0) try x.findStrays(it);
        if (std.debug.runtime_safety and checksNow(it)) it.spaces.index.check(it);
    }
    return Value.empty;
}

/// Deletes the commands of the namespace `space` and its children, and
/// the ensembles of them, as TclTeardownNamespace of Tcl. With `hide`,
/// as for a namespace that ran while a script deleted it, a delete trace
/// does not find the commands by name (trace-34.5); without it, it does
/// (trace-34.4).
fn dropCommands(it: *Interp, space: []const u8, prefix: []const u8, hide: bool) Error!void {
    const a = it.alloc();
    const saved_hidden = it.spaces.hidden;
    if (hide) it.spaces.hidden = space;
    defer it.spaces.hidden = saved_hidden;
    var gone: std.ArrayList([]const u8) = .empty;
    var ens_gone: std.ArrayList([]const u8) = .empty;
    var iter = it.commands.iterator();
    while (iter.next()) |e| {
        const k = e.key_ptr.*;
        const c = e.value_ptr.*;
        // An ensemble of the namespace goes with it, wherever its
        // command is, as in Tcl.
        const ens = c.impl == .native and c.impl.native == &ensembleCall and blk: {
            const en: *Ensemble = @ptrCast(@alignCast(c.ctx.?));
            break :blk eql(en.ns, space) or std.mem.startsWith(u8, en.ns, prefix);
        };
        // An ended namespace of the same name keeps its commands.
        if (ens or (std.mem.startsWith(u8, k, prefix) and !ofOlder(it, null, c))) try gone.append(a, k);
        if (ens) {
            const en: *Ensemble = @ptrCast(@alignCast(c.ctx.?));
            try ens_gone.append(a, en.ns);
        }
    }
    for (gone.items) |k| try dropCommand(it, k);
    if (ens_gone.items.len == 0) return;
    // The ensembles of these namespaces went, so the index loses them. A
    // delete trace can keep one with a rename or an import, or make a new
    // one: these stay in the index.
    const x = &it.spaces.index;
    for (ens_gone.items) |n| _ = interp.removeTidy(&x.ens, &x.ens_removed, n);
    iter = it.commands.iterator();
    while (iter.next()) |e| {
        const c = e.value_ptr.*;
        if (c.impl != .native or c.impl.native != &ensembleCall) continue;
        const en: *Ensemble = @ptrCast(@alignCast(c.ctx.?));
        if (eql(en.ns, space) or std.mem.startsWith(u8, en.ns, prefix)) try x.ensembleAdded(it, en.ns);
    }
}

/// Deletes the commands of the coroutines below `prefix`.
fn dropCoroutines(it: *Interp, prefix: []const u8) Error!void {
    const coro = @import("coro.zig");
    var gone: std.ArrayList([]const u8) = .empty;
    var iter = it.commands.iterator();
    while (iter.next()) |e| if (coro.isCoroutine(e.value_ptr.*) and std.mem.startsWith(u8, e.key_ptr.*, prefix) and !it.import_from.contains(e.key_ptr.*)) try gone.append(it.alloc(), e.key_ptr.*);
    for (gone.items) |k| {
        const c = it.commands.get(k) orelse continue;
        if (!coro.isCoroutine(c)) continue;
        // The delete proc ends the coroutine.
        try dropCommand(it, k);
        it.epoch += 1;
    }
}

fn dropCommand(it: *Interp, k: []const u8) Error!void {
    // As in Tcl, the delete traces run while the command is still
    // there (Tcl_DeleteCommandFromToken), so a trace can call it.
    const live = it.commands.get(k) orelse return;
    if (live.traces != null or it.traces.imports.count() != 0) it.spaces.index.loose = true;
    trace.commandEvent(it, live, k, "", 2) catch |e| if (e == error.OutOfMemory or it.uncatchable()) return e;
    const c = it.commands.fetchRemove(k) orelse return;
    try builtinens.replaced(it, c.value);
    // As in Tcl, the delete proc runs.
    cmds.endCommand(it, k, c.value);
    // The imports of the key in other namespaces go too.
    try dropImportsOf(it, k);
}

/// True when a check of the index that reads each table runs at this
/// delete. The compute units do not count this cost: with large tables the
/// check runs at one delete of 256.
fn checksNow(it: *const Interp) bool {
    return NsIndex.size(it) < 4096 or it.spaces.deletes % 256 == 0;
}

/// The delete of an empty namespace, or of the namespace of an object at
/// its destroy with no child, no ensemble, and no command but `my` and
/// `myclass`: the steps of
/// the general path that change something, with the variables of the
/// namespace from `NsIndex`. The namespace goes from the table with a
/// swap, so `namespace children` reads the order from the records. False
/// when the general path must run.
fn fastDelete(it: *Interp, space: []const u8) Error!bool {
    if (space.len == 0) return false;
    const of_object = eql(space, it.object_ns_ending);
    if (!of_object) {
        // The delete ends the object of the namespace first.
        const rec = it.spaces.names.get(space) orelse return false;
        if (rec.mark.object) return false;
    }
    // A namespace that runs now keeps its variables (`ns_dying`).
    if (ended.runs(it, .{ .name = space }, it.ns, null)) return false;
    const x = &it.spaces.index;
    if (!x.valid) try x.build(it);
    if (!it.commands.per_ns_valid) try it.commands.recount(it.alloc());
    if (x.kids.contains(space) or x.ens.contains(space)) return false;
    if (!of_object) {
        if (x.loose) return false;
        for (x.strays.items) |k| if (within(k, space)) return false;
    }
    const a = it.alloc();
    // The commands that the object keeps in its namespace up to its
    // end, as `myclass` of Tcl 9. Another command takes the general
    // path.
    var own: [2][]const u8 = undefined;
    var n_own: usize = 0;
    const have = it.commands.countIn(space);
    if (have != 0) {
        if (!of_object) return false;
        for ([_][]const u8{ "myclass", "my" }) |tail_name| {
            const k = try std.mem.concat(a, u8, &.{ space, "::", tail_name });
            if (it.commands.contains(k)) {
                own[n_own] = k;
                n_own += 1;
            }
        }
        if (n_own != have) return false;
    }
    const at = it.spaces.names.getIndex(space) orelse return false;
    const key = it.spaces.names.keys()[at];
    const names: []const []const u8 = if (x.vars.get(space)) |l| try a.dupe([]const u8, l.keys()) else &.{};
    // The remove of a variable moves the last entry of the global table, and
    // scripts see the order of that table.
    if (!of_object and names.len != 0) return false;
    const in_paths = x.path_targets.contains(space);
    if (std.debug.runtime_safety and checksNow(it)) {
        checkLeaf(it, space, names, own[0..n_own]);
        if (!in_paths) checkNoPath(it, space);
    }
    try cmds.chargeEntries(it, 1 +| names.len +| n_own);
    it.spaces.deletes += 1;
    it.setNsPath(it.spaces.names.values()[at], null);
    it.spaces.names.swapRemoveAt(at);
    x.childGone(key);
    if (in_paths) {
        try dropGonePaths(it, key);
        x.targetGone(it, key);
    }
    // The unset traces, as in the general path.
    for (names) |name| {
        const i = it.global.find(a, name) orelse continue;
        const cell = it.global.vars.items[i].cell;
        if (cell.v != .traced) continue;
        x.loose = true;
        const full = try std.fmt.allocPrint(a, "::{s}", .{name});
        _ = trace.unset(it, cell, full, null) catch |e| if (e == error.OutOfMemory or it.uncatchable()) return e;
    }
    // The commands, as in the general path.
    for (own[0..n_own]) |k| {
        const live = it.commands.get(k) orelse continue;
        if (live.traces != null) x.loose = true;
        trace.commandEvent(it, live, k, "", 2) catch |e| if (e == error.OutOfMemory or it.uncatchable()) return e;
        const c = it.commands.fetchRemove(k) orelse continue;
        try builtinens.replaced(it, c.value);
        cmds.endCommand(it, k, c.value);
        try dropImportsOf(it, k);
    }
    // The variables, as `dropVars`. A trace can add or remove entries,
    // so the index of each name comes again.
    const g = &it.global;
    const list = if (x.valid) x.vars.get(space) else null;
    const now: []const []const u8 = if (list) |l| try a.dupe([]const u8, l.keys()) else if (x.valid) &.{} else names;
    for (now) |name| {
        const i = g.find(a, name) orelse continue;
        const e = g.vars.items[i];
        if (i < g.own) {
            e.cell.v = .undef;
            continue;
        }
        e.cell.v = .{ .dead = .namespace };
        x.varGone(e.name);
        // The mark of `variable` goes too: a new namespace of the same
        // name does not have the variable (ztcl#2644).
        _ = it.declared.swapRemove(e.name);
        it.removeGlobalAt(i);
    }
    if (x.valid) _ = interp.removeTidy(&x.vars, &x.vars_removed, space);
    // The epochs of `dropVars` and of the general path.
    it.epoch += 2;
    return true;
}

/// Safety builds: no namespace path names `space`.
fn checkNoPath(it: *Interp, space: []const u8) void {
    if (it.spaces.global.path) |path| for (path) |p| if (eql(p, space)) @panic("namespace index: a path");
    for (it.spaces.names.values()) |rec| if (rec.path) |path| for (path) |p| if (eql(p, space)) @panic("namespace index: a path");
}

/// Safety builds: the namespace has no child, no command, no ensemble,
/// and exactly the variables `names`, as the tables say.
fn checkLeaf(it: *Interp, space: []const u8, names: []const []const u8, own: []const []const u8) void {
    const a = it.alloc();
    const prefix = std.fmt.allocPrint(a, "{s}::", .{space}) catch return;
    for (it.spaces.names.keys()) |k| if (std.mem.startsWith(u8, k, prefix)) @panic("namespace index: a child");
    var iter = it.commands.iterator();
    while (iter.next()) |e| {
        if (std.mem.startsWith(u8, e.key_ptr.*, prefix)) {
            for (own) |k| {
                if (eql(k, e.key_ptr.*)) break;
            } else @panic("namespace index: a command");
        }
        const c = e.value_ptr.*;
        if (c.impl == .native and c.impl.native == &ensembleCall) {
            const en: *Ensemble = @ptrCast(@alignCast(c.ctx.?));
            if (eql(en.ns, space) or std.mem.startsWith(u8, en.ns, prefix)) @panic("namespace index: an ensemble");
        }
    }
    var n: usize = 0;
    for (it.global.vars.items) |e| {
        if (!std.mem.startsWith(u8, e.name, prefix)) continue;
        n += 1;
        for (names) |m| {
            if (m.ptr == e.name.ptr and m.len == e.name.len) break;
        } else @panic("namespace index: a variable");
    }
    if (n != names.len) @panic("namespace index: the count of variables");
}

/// `namespace import ?-force? ?pattern ...?` in the current namespace.
fn importHere(it: *Interp, args: []const Value) Error!Value {
    const a = it.alloc();
    if (args.len == 0) {
        var out: std.ArrayList(Value) = .empty;
        try cmds.chargeEntries(it, it.commands.count());
        var iter = it.commands.iterator();
        while (iter.next()) |e| {
            if (!eql(qualifiers(e.key_ptr.*), it.ns) or eql(e.key_ptr.*, e.value_ptr.*.name)) continue;
            try out.append(a, .{ .str = tail(e.key_ptr.*) });
        }
        return value.wrapList(a, out.items);
    }
    var force = false;
    for (args, 0..) |v, n| {
        const text = try it.str(v);
        if (n == 0 and eql(text, "-force")) {
            force = true;
            continue;
        }
        if (text.len == 0) return it.failCode("TCL IMPORT EMPTY", "empty import pattern", .{});
        const tail_pat = tail(text);
        if (tail_pat.len == 0) return it.failCode("TCL IMPORT EMPTY", "empty import pattern", .{});
        // The commands of the pattern can come from auto_index, as in
        // Tcl, which runs `auto_import` first.
        if (it.findCommand("::auto_import") != null) {
            const words = [_]Value{ .{ .str = "::auto_import" }, v };
            _ = try it.callWords(&words);
        }
        // `::name` imports from the global namespace.
        const from = if (std.mem.startsWith(u8, text, "::") and qualifiers(text).len == 0) "" else try resolve(it, qualifiers(text));
        if (std.mem.indexOf(u8, text, "::") == null) return it.failCode("TCL IMPORT ORIGIN", "no namespace specified in import pattern \"{s}\"", .{text});
        if (!try known(it, text, from)) {
            return it.failWord("TCL LOOKUP NAMESPACE", text, "unknown namespace in import pattern \"{s}\"", .{text});
        }
        if (eql(from, it.ns)) return it.failCode("TCL IMPORT SELF", "import pattern \"{s}\" tries to import from namespace \"{s}\" into itself", .{ text, tail(from) });
        const prefix = if (from.len == 0) "" else try std.fmt.allocPrint(a, "{s}::", .{from});
        var found: std.ArrayList([]const u8) = .empty;
        try cmds.chargeEntries(it, it.commands.count());
        var iter = it.commands.keyIterator();
        while (iter.next()) |k| {
            if (!std.mem.startsWith(u8, k.*, prefix)) continue;
            const rest = k.*[prefix.len..];
            if (std.mem.indexOf(u8, rest, "::") != null) continue;
            if (!try exported(it, from, rest)) continue;
            if (try cmds.globSteps(it, tail_pat, rest, false)) try found.append(a, k.*);
        }
        for (found.items) |k| {
            var target = it.commands.get(k).?;
            const name = try it.qualify(k[prefix.len..]);
            if (eql(name, k)) continue;
            if (it.commands.get(name)) |old| {
                if (old == target) {
                    // A loop exists when a link of the chain is the command
                    // at the destination (tclNamesp.c, DoImport).
                    var cur = k;
                    var hops: usize = 0;
                    while (it.import_from.get(cur)) |src| : (hops += 1) {
                        if (hops > it.commands.count()) break;
                        try cmds.chargeEntries(it, 1);
                        if (eql(src, name)) {
                            return it.failCode("TCL IMPORT LOOP", "import pattern \"{s}\" would create a loop containing command \"::{s}\"", .{ text, name });
                        }
                        cur = src;
                    }
                    continue;
                }
                if (eql(old.name, target.name)) continue;
                if (eql(old.name, name) and eql(qualifiers(target.name), it.ns)) {
                    return it.failCode("TCL IMPORT LOOP", "import pattern \"{s}\" would create a loop containing command \"::{s}\"", .{ text, name });
                }
                if (!force) return it.failCode("TCL IMPORT OVERWRITE", "can't import command \"{s}\": already exists", .{k[prefix.len..]});
            }
            if (eql(qualifiers(target.name), it.ns)) {
                return it.failCode("TCL IMPORT LOOP", "import pattern \"{s}\" would create a loop containing command \"::{s}\"", .{ text, name });
            }
            target = try it.ownCommand(target);
            target.imported = true;
            try builtinens.defining(it, name);
            if (it.commands.contains(name)) {
                // A script of the delete can delete the origin too.
                _ = try cmds.replace(it, name);
                if (it.commands.get(k) != target) continue;
            }
            try it.commands.put(a, name, target);
            try it.import_from.put(a, name, k);
        }
        it.epoch += 1;
    }
    return Value.empty;
}

/// `namespace forget ?pattern ...?` in the current namespace.
fn forgetHere(it: *Interp, args: []const Value) Error!Value {
    const a = it.alloc();
    for (args) |v| {
        const text = try it.str(v);
        const has_ns = std.mem.indexOf(u8, text, "::") != null;
        const from = if (has_ns) try resolve(it, qualifiers(text)) else "";
        if (has_ns and !try known(it, text, from)) {
            return it.failWord("TCL LOOKUP NAMESPACE", text, "unknown namespace in namespace forget pattern \"{s}\"", .{text});
        }
        const pat = tail(text);
        var gone: std.ArrayList([]const u8) = .empty;
        try cmds.chargeEntries(it, it.commands.count());
        var iter = it.commands.iterator();
        while (iter.next()) |e| {
            const key = e.key_ptr.*;
            if (!eql(qualifiers(key), it.ns) or eql(key, e.value_ptr.*.name)) continue;
            // The namespace of the import or of the origin: an import
            // of an import goes with a pattern of the middle namespace.
            if (has_ns and !eql(qualifiers(e.value_ptr.*.name), from)) {
                const src = it.import_from.get(key) orelse continue;
                if (!eql(qualifiers(src), from)) continue;
            }
            // Tcl_ForgetImport (tclNamesp.c): match the name of the origin
            // when it is in the pattern namespace, else the first link.
            const org = e.value_ptr.*.name;
            const mname = if (has_ns and !eql(qualifiers(org), from))
                tail(it.import_from.get(key) orelse key)
            else if (has_ns) tail(org) else tail(key);
            if (try cmds.globSteps(it, pat, mname, false)) try gone.append(a, key);
        }
        for (gone.items) |k| {
            // The delete traces of the import run, as in Tcl.
            if (it.traces.imports.contains(k)) if (it.commands.get(k)) |live| {
                trace.commandEvent(it, live, k, "", 2) catch |e| if (e == error.OutOfMemory or it.uncatchable()) return e;
            };
            _ = it.commands.remove(k);
            try dropImportsOf(it, k);
        }
        it.epoch += 1;
    }
    return Value.empty;
}

/// `namespace unknown ?script?` of the current namespace.
fn unknownHere(it: *Interp, args: []const Value) Error!Value {
    if (args.len > 1) return it.wrongArgs("namespace unknown ?script?");
    if (args.len == 0) {
        if (it.nsRecord(it.ns)) |r| if (r.unknownHandler()) |h| return h;
        if (it.ns.len == 0) return .{ .str = "::unknown" };
        return Value.empty;
    }
    if ((try it.list(args[0])).len == 0) {
        if (it.nsRecord(it.ns)) |r| if (r.more) |m| {
            m.unknown = null;
        };
    } else if (it.nsRecord(it.ns)) |r| {
        (try r.moreOf(it.alloc())).unknown = args[0];
    }
    return args[0];
}

/// `namespace export ?-clear? ?pattern ...?` of the current namespace.
fn exportHere(it: *Interp, args: []const Value) Error!Value {
    const a = it.alloc();
    // A namespace that `namespace delete` ended while it runs has no
    // record: its exports go with it.
    var gone: Namespace = .{ .name = it.ns, .parent = null };
    const rec = it.nsRecord(it.ns) orelse &gone;
    const list = &(try rec.moreOf(a)).exports;
    if (args.len == 0) {
        var out: std.ArrayList(Value) = .empty;
        for (list.items) |p| try out.append(a, .{ .str = p });
        return value.wrapList(a, out.items);
    }
    for (args, 0..) |v, n| {
        const pat = try it.str(v);
        if (n == 0 and eql(pat, "-clear")) {
            list.* = .empty;
            continue;
        }
        if (std.mem.indexOf(u8, pat, "::") != null) {
            return it.failCode("TCL EXPORT INVALID", "invalid export pattern \"{s}\": pattern can't specify a namespace", .{pat});
        }
        var seen = false;
        for (list.items) |old| {
            if (eql(old, pat)) seen = true;
        }
        if (!seen) try list.append(a, pat);
    }
    return Value.empty;
}

// ---- Typed functions for the slots of the Tcl C API ----
//
// The slots of `cext/namespaces.zig` call these through the typed call
// `host.call` (`cext/zside.zig`), with no script. A namespace is its
// key: the full name with no leading "::", and "" for the global one.

/// Runs `f` with the namespace `space` as the current namespace. It
/// pushes no frame, as the slot of Tcl that it serves has none.
fn inSpace(it: *Interp, space: []const u8, comptime f: fn (*Interp, []const Value) Error!Value, args: []const Value) Error!Value {
    const saved = it.ns;
    it.setNs(try it.internNs(space));
    defer it.setNs(saved);
    return f(it, args);
}

/// The key of the namespace `name`, read from the namespace `ctx`, or
/// null when it does not exist. It makes no namespace.
pub fn findSpace(it: *Interp, name: []const u8, ctx: []const u8) Error!?[]const u8 {
    const saved = it.ns;
    if (ctx.len > 0 and !it.spaces.names.contains(ctx)) return null;
    it.setNs(try it.internNs(ctx));
    defer it.setNs(saved);
    const space = try resolve(it, name);
    if (space.len > 0 and !it.spaces.names.contains(space)) return null;
    return try it.internNs(space);
}

/// Makes the namespace `name`, read from the current namespace, and its
/// parents. Gives its key.
pub fn createSpace(it: *Interp, name: []const u8) Error![]const u8 {
    if (name.len == 0 and it.ns.len > 0) return it.failCode("TCL OPERATION NAMESPACE CREATEGLOBAL", "can't create namespace \"\": only global namespace can have empty name", .{});
    return it.internNs(try resolve(it, name));
}

/// The full name of a namespace key, with its leading "::".
pub fn fullName(it: *Interp, space: []const u8) Error!Value {
    return display(it, space);
}

pub fn exportIn(it: *Interp, space: []const u8, args: []const Value) Error!Value {
    return inSpace(it, space, exportHere, args);
}

pub fn importIn(it: *Interp, space: []const u8, args: []const Value) Error!Value {
    return inSpace(it, space, importHere, args);
}

pub fn forgetIn(it: *Interp, space: []const u8, args: []const Value) Error!Value {
    return inSpace(it, space, forgetHere, args);
}

pub fn unknownIn(it: *Interp, space: []const u8, args: []const Value) Error!Value {
    return inSpace(it, space, unknownHere, args);
}

/// True when the command `name` is an ensemble.
pub fn ensembleExists(it: *Interp, name: []const u8) Error!bool {
    return (try ensembleFor(it, name, false)) != null;
}

/// Makes the ensemble command `name` of the namespace `space`, as
/// `namespace ensemble create -command name -prefixes prefixes` in that
/// namespace. Gives the full name of the command.
pub fn ensembleCreate(it: *Interp, space: []const u8, name: []const u8, prefixes: bool) Error!Value {
    const words = [_]Value{ .{ .str = "create" }, .{ .str = "-command" }, .{ .str = name }, .{ .str = "-prefixes" }, .{ .int = @intFromBool(prefixes) } };
    return inSpace(it, space, ensemble, &words);
}

/// The value of the option `opt` of the ensemble `name`.
pub fn ensembleGet(it: *Interp, name: []const u8, opt: []const u8) Error!Value {
    const e = (try ensembleFor(it, name, false)) orelse return it.fail("command is not an ensemble", .{});
    return ensembleRead(it, e, opt);
}

/// Sets the option `opt` of the ensemble `name` to `v`.
pub fn ensembleSet(it: *Interp, name: []const u8, opt: []const u8, v: Value) Error!void {
    const e = (try ensembleFor(it, name, true)) orelse return it.fail("command is not an ensemble", .{});
    try ensembleOption(it, e, opt, v, false);
    it.epoch += 1;
}

/// Takes the variables of the namespace `space` and of its children out
/// of the global frame. The entries go, so the table does not grow with
/// each namespace that a script makes and deletes (#1840). A link to a
/// cell keeps the cell, which is dead: a write through the link fails,
/// as for a variable of a deleted namespace in Tcl. A new variable of
/// the same name gets a new cell. The global namespace keeps its cells.
pub fn dropVars(it: *Interp, space: []const u8) void {
    clearVars(it, space, false);
}

/// `dropVars`. With `values`, a cell that a frame links to keeps its value.
fn clearVars(it: *Interp, space: []const u8, values: bool) void {
    const x = &it.spaces.index;
    if (space.len == 0) x.invalidate();
    const g = &it.global;
    var kept: usize = 0;
    for (g.vars.items) |e| {
        const in = space.len == 0 or (std.mem.startsWith(u8, e.name, space) and std.mem.startsWith(u8, e.name[space.len..], "::"));
        if (in) {
            // The global namespace keeps errorInfo and errorCode, so
            // an error that runs the delete keeps its report, as
            // TclTeardownNamespace of Tcl.
            if (space.len == 0 and (eql(e.name, "errorInfo") or eql(e.name, "errorCode"))) {
                g.vars.items[kept] = e;
                kept += 1;
                continue;
            }
            // The mark of `variable` goes too (ztcl#2644).
            _ = it.declared.swapRemove(e.name);
            if (values) {
                x.spaceVarsGone(e.name);
                continue;
            }
            if (space.len > 0 and kept >= g.own) {
                x.spaceVarsGone(e.name);
                e.cell.v = .{ .dead = .namespace };
                continue;
            }
            // The entry stays, and the index can have lost its name.
            x.invalidate();
            e.cell.v = .undef;
        }
        g.vars.items[kept] = e;
        kept += 1;
    }
    if (kept != g.vars.items.len) {
        g.vars.shrinkRetainingCapacity(kept);
        g.resetIndex();
    }
    it.epoch += 1;
}

/// A namespace that `namespace delete` ended while a script ran in it
/// (`Spaces.dying`). It is in no table, so its full name finds nothing. Its
/// commands, its variables, and each thing that its script still makes in it
/// stay in the tables until the last frame leaves it (`leftDying`).
pub const Dying = struct {
    name: []const u8,
    /// The commands of the ended namespace when a new namespace of the same
    /// name exists (`startOver`), or null. The keys are the same, so the
    /// old script sees the new commands too.
    old: ?std.ArrayList(Member) = null,
    /// The names of the namespace and of its children, as its frames have
    /// them: those at the delete, and those that its scripts made up to the
    /// start of a new namespace of the same name.
    names: []const []const u8 = &.{},
    /// The records of the first of `names`. Their paths stay, so the scripts
    /// that still run find `next` and `self`, as in Tcl.
    recs: []const *Namespace = &.{},
    /// A coroutine that waits and has a frame in the namespace. Its frames
    /// do not change until it runs, so no check needs to look before that.
    /// `enter` of the coroutine and `nsended.forgetHolders` clear it.
    holder: ?*@import("coro.zig").Coro = null,
    /// A frame that runs in the namespace, and its coroutine or null. The
    /// frame holds the namespace until `popFrame` takes it off, so no check
    /// needs to look for it before that (ztcl#2599).
    at: ?*const interp.Frame = null,
    at_coro: ?*@import("coro.zig").Coro = null,

    const Member = struct { key: []const u8, cmd: *interp.Command };
};

/// True when a full name does not find `key`, a namespace, a variable, or
/// the command `cmd`: it is in a namespace that ended while it ran.
pub fn hides(it: *const Interp, key: []const u8, cmd: ?*const interp.Command) bool {
    for (it.spaces.dying.items) |d| if (within(key, d.name)) {
        if (!it.spaces.names.contains(d.name)) return true;
        if (cmd) |c| if (d.old) |l| for (l.items) |m| if (m.cmd == c and eql(m.key, key)) return true;
    };
    return false;
}

/// `hides` for the key of a variable or a command. One with no namespace
/// can have the name of the ended namespace.
pub fn hidesMember(it: *const Interp, key: []const u8, cmd: ?*const interp.Command) bool {
    return it.spaces.dying.items.len != 0 and std.mem.indexOf(u8, key, "::") != null and hides(it, key, cmd);
}

/// True when a relative name does not find `key` from the current namespace:
/// `hidesMember`, except for a script in the same ended namespace.
pub fn unseen(it: *const Interp, key: []const u8, cmd: ?*const interp.Command) bool {
    return hidesMember(it, key, cmd) and !fromInside(it, "", key);
}

/// True when `text` is a relative name of `key` that a script gives in an
/// ended namespace that still runs and that has `key`.
fn fromInside(it: *const Interp, text: []const u8, key: []const u8) bool {
    if (std.mem.startsWith(u8, text, "::")) return false;
    for (it.spaces.dying.items) |d| if (within(key, d.name) and (ended.Generation{ .name = d.name, .ended = true }).has(it, it.ns)) return true;
    return false;
}

/// True when the namespace `space`, which the word `text` names, exists for
/// the script that runs.
pub fn known(it: *Interp, text: []const u8, space: []const u8) Error!bool {
    if (space.len == 0) return true;
    if (it.spaces.dying.items.len != 0) {
        if (fromInside(it, text, space)) return eql(space, it.ns) or it.spaces.names.contains(space);
        if (hides(it, space, null)) return false;
    }
    if (it.spaces.names.contains(space)) return true;
    if (comptime !@import("features.zig").on("oo")) return false;
    try @import("oo.zig").wake(it, space);
    return it.spaces.names.contains(space);
}

/// Makes a new namespace `space` while the ended one of the same name, or
/// of a parent, still runs. The variables of the ended one leave the table:
/// its frames keep the cells that they link to.
///
/// All ended namespaces with a name on the way to `space` start over at one
/// time, from the first one that is not in the table. First each one gets
/// what is its own, then the old names go, then the new namespaces come,
/// the parents first.
pub fn startOver(it: *Interp, space: []const u8) Allocator.Error!void {
    const a = it.alloc();
    const dying = it.spaces.dying.items;
    var top: ?[]const u8 = null;
    for (dying) |d| if (within(space, d.name) and !it.spaces.names.contains(d.name) and (top == null or d.name.len < top.?.len)) {
        top = d.name;
    };
    if (top) |first| {
        const olds = try a.alloc(std.ArrayList(Dying.Member), dying.len);
        @memset(olds, .empty);
        const kids = try a.alloc(std.ArrayList([]const u8), dying.len);
        @memset(kids, .empty);
        var iter = it.commands.iterator();
        while (iter.next()) |e| if (within(e.key_ptr.*, first) and !ofOlder(it, null, e.value_ptr.*)) {
            if (ownerOf(dying, e.key_ptr.*)) |k| try olds[k].append(a, .{ .key = e.key_ptr.*, .cmd = e.value_ptr.* });
        };
        for (it.spaces.names.keys()) |n| if (within(n, first)) {
            if (ownerOf(dying, n)) |k| try kids[k].append(a, n);
        };
        for (dying, olds, kids) |*d, old, made| {
            if (d.old != null or !within(space, d.name) or d.name.len < first.len) continue;
            d.old = old;
            d.names = try std.mem.concat(a, []const u8, &.{ d.names, made.items });
        }
        ended.forgetHolders(it, first);
        try dropChildren(it, first);
        clearVars(it, first, true);
        // Each name on the way that an ended namespace had. `internNs`
        // would give the ended one.
        var at: usize = first.len;
        while (true) {
            const name = space[0..at];
            if (!it.spaces.names.contains(name)) _ = try it.addNs(name);
            if (at == space.len) return;
            at = std.mem.indexOfPos(u8, space, at + 2, "::") orelse space.len;
        }
    }
    _ = try it.internNs(space);
}

/// The ended namespace that owns `key`, a command or a namespace that is in
/// the table: the one with the longest name that has no list yet.
fn ownerOf(dying: []const Dying, key: []const u8) ?usize {
    var best: ?usize = null;
    for (dying, 0..) |d, k| if (d.old == null and within(key, d.name) and (best == null or d.name.len > dying[best.?].name.len)) {
        best = k;
    };
    return best;
}

/// True when an ended namespace whose name a new one has holds a command:
/// `what`, or with `native`, the one of this function with the context
/// `what`.
pub fn ofOlder(it: *const Interp, native: ?interp.NativeFn, what: *const anyopaque) bool {
    for (it.spaces.dying.items) |d| if (d.old) |l| for (l.items) |m| {
        if (native) |f| {
            if (m.cmd.impl == .native and m.cmd.impl.native == f and m.cmd.ctx == @as(?*anyopaque, @constCast(what))) return true;
        } else if (@as(*const anyopaque, m.cmd) == what) return true;
    };
    return false;
}

/// Notes the new command `cmd` that a script of an ended namespace makes in
/// it, when a new namespace of the same name exists.
pub fn madeInOld(it: *Interp, key: []const u8, cmd: *interp.Command) Allocator.Error!void {
    // The frames of the ended namespace have its copy of the name.
    for (it.spaces.dying.items) |*d| if (d.name.ptr == it.ns.ptr and within(key, d.name)) if (d.old) |*l| {
        for (l.items) |m| if (eql(m.key, key)) return;
        try l.append(it.alloc(), .{ .key = key, .cmd = cmd });
    };
}

/// Takes the namespaces that a script made in the ended namespace `d` out
/// of the table.
fn dropChildren(it: *Interp, d: []const u8) Allocator.Error!void {
    var drop: std.ArrayList(usize) = .empty;
    for (it.spaces.names.keys(), 0..) |k, i| if (within(k, d)) try drop.append(it.alloc(), i);
    const names = try it.alloc().alloc([]const u8, drop.items.len);
    for (names, drop.items) |*n, i| {
        n.* = it.spaces.names.keys()[i];
        it.setNsPath(it.spaces.names.values()[i], null);
    }
    try it.spaces.names.orderedRemoveAtMany(it.alloc(), drop.items);
    for (names) |n| it.spaces.index.childGone(n);
    it.epoch += 1;
}

/// True when the namespace `space` is `d` or a child of it.
pub fn within(space: []const u8, d: []const u8) bool {
    return eql(space, d) or (std.mem.startsWith(u8, space, d) and std.mem.startsWith(u8, space[d.len..], "::"));
}

/// Ends the parts of an ended namespace that no frame runs in now. As in
/// Tcl, an error of a delete trace goes nowhere.
pub fn endDying(it: *Interp, d: Dying) Error!void {
    errdefer it.spaces.index.invalidate();
    for (d.recs) |r| it.setNsPath(r, null);
    if (d.old) |l| {
        for (l.items) |m| {
            if (it.commands.get(m.key) == m.cmd) try dropCommand(it, m.key);
            // Also an object whose command the new namespace replaced.
            if (comptime @import("features.zig").on("oo")) @import("oo.zig").commandGone(it, m.cmd);
        }
    }
    // A new namespace of the name has the variables and the other commands,
    // also one that ended and still runs. One with a list has only the
    // commands of the list.
    if (it.spaces.names.contains(d.name)) return;
    for (it.spaces.dying.items) |x| if (x.old == null and eql(x.name, d.name)) return;
    const prefix = try std.mem.concat(it.alloc(), u8, &.{ d.name, "::" });
    defer dropVars(it, d.name);
    try dropChildren(it, d.name);
    // The objects that a script made in the ended namespace.
    if (comptime @import("features.zig").on("oo")) if (it.oo != null) {
        const s = trace.State.take(it);
        defer s.back(it);
        @import("coro.zig").hold(it, 1);
        defer @import("coro.zig").hold(it, -1);
        try @import("oo.zig").namespaceGone(it, d.name, prefix);
    };
    try dropCommands(it, d.name, prefix, true);
}

test "the typed namespace functions of the C API work with no script" {
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const a = it.alloc();
    try std.testing.expectEqual(@as(?[]const u8, null), try findSpace(&it, "n1", ""));
    try std.testing.expectEqualStrings("n1::n2", try createSpace(&it, "::n1::n2"));
    try std.testing.expectEqualStrings("n1", (try findSpace(&it, "n1", "")).?);
    try std.testing.expectEqualStrings("n1::n2", (try findSpace(&it, "n2", "n1")).?);
    try std.testing.expectEqual(@as(?[]const u8, null), try findSpace(&it, "n2", ""));
    _ = try it.eval("proc ::n1::p {} {return p}");
    _ = try exportIn(&it, "n1", &.{.{ .str = "p" }});
    try std.testing.expectEqualStrings("p", try it.str(try exportIn(&it, "n1", &.{})));
    _ = try createSpace(&it, "::n3");
    _ = try importIn(&it, "n3", &.{.{ .str = "::n1::p" }});
    try std.testing.expectEqualStrings("p", try it.str(try it.eval("::n3::p")));
    _ = try forgetIn(&it, "n3", &.{.{ .str = "::n1::p" }});
    try std.testing.expectEqualStrings("0", try it.str(try it.eval("llength [info commands ::n3::p]")));
    try std.testing.expectEqualStrings("::n1::e", try it.str(try ensembleCreate(&it, "n1", "e", true)));
    try std.testing.expect(try ensembleExists(&it, "::n1::e"));
    try std.testing.expect(!try ensembleExists(&it, "::n1::p"));
    try ensembleSet(&it, "::n1::e", "-map", try value.newList(a, &.{ .{ .str = "go" }, .{ .str = "::n1::p" } }));
    try std.testing.expectEqualStrings("go ::n1::p", try it.str(try ensembleGet(&it, "::n1::e", "-map")));
    try std.testing.expectEqualStrings("p", try it.str(try it.eval("::n1::e go")));
    _ = try deleteSpaces(&it, &.{.{ .str = "::n1" }});
    try std.testing.expectEqual(@as(?[]const u8, null), try findSpace(&it, "::n1::n2", ""));
}

test "the delete of an empty namespace costs the same with many more members in the process" {
    // The first delete and the later ones, each in a new interpreter: the
    // load must not make the first delete read its table either. A general
    // delete comes between, which reads each table and keeps the index.
    const loads = [_][]const u8{
        "",
        "for {set i 0} {$i < 3000} {incr i} {proc ::p$i {} {}}",
        "oo::class create ::C {}; for {set i 0} {$i < 1500} {incr i} {::C new}",
        "for {set i 0} {$i < 3000} {incr i} {set ::v$i 1}",
        "namespace eval ::w {}; for {set i 0} {$i < 3000} {incr i} {set ::w::v$i 1}",
        "for {set i 0} {$i < 3000} {incr i} {namespace eval ::s$i {}}",
    };
    var none: [3]u64 = undefined;
    for (loads, 0..) |load, l| {
        var it: Interp = undefined;
        try it.init(std.testing.allocator);
        defer it.deinit();
        _ = try it.eval(load);
        _ = try it.eval("namespace eval ::e0 {}; namespace eval ::e1 {}; namespace eval ::e2 {}; namespace eval ::full {proc p {} {}; variable v 1}");
        try std.testing.expectEqual(l != 0, it.spaces.index.valid);
        // With no load, the first delete makes the index.
        if (l == 0) try it.spaces.index.build(&it);
        for (&none, 0..) |*n, i| {
            if (i == 2) {
                _ = try it.eval("namespace delete ::full");
                try std.testing.expect(it.spaces.index.valid);
            }
            const args = [_]Value{.{ .str = try std.fmt.allocPrint(it.alloc(), "::e{d}", .{i}) }};
            it.compute_limit = 1_000_000;
            _ = try deleteSpaces(&it, &args);
            const used = 1_000_000 - it.compute_limit;
            if (l == 0) n.* = used else try std.testing.expectEqual(n.*, used);
            try std.testing.expect(used < 10);
            try std.testing.expect(!it.spaces.names.contains(args[0].str[2..]));
        }
        it.spaces.index.check(&it);
    }
}

test "the deletes of objects with variables keep the index of the global frame small (#2518)" {
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    // Each object leaves a tombstone in the index for its variable; the
    // index rehashes, so the tombstones stay below half of the free
    // slots and the map does not grow with the count of deletes.
    _ = try it.eval("for {set i 0} {$i < 300} {incr i} {set ::g$i $i}; oo::class create C {constructor {} {my variable v; set v $::g7}}");
    _ = try it.eval("for {set i 0} {$i < 5000} {incr i} {[C new] destroy}");
    const g = &it.global;
    const room = g.index.capacity() - g.index.count();
    try std.testing.expect(g.removed <= room / 2);
    try std.testing.expect(g.index.capacity() < 4096);
}
