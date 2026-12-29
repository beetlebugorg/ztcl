//! The lookup of a command at a call site, the caches of a site, and the current namespace.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const I = @import("interp.zig");
const Interp = I.Interp;
const std = @import("std");
const Allocator = std.mem.Allocator;
const value = @import("../value.zig");
const expr = @import("../expr.zig");
const cmds = @import("../cmds.zig");
const builtinens = @import("../builtinens.zig");
const vm = @import("../vm.zig");
const trace = @import("../trace.zig");
const ns_mod = @import("../ns.zig");
const features = @import("../features.zig");
const check_caches = I.check_caches;
const Value = I.Value;
const Error = I.Error;
const Cmd = I.Cmd;
const dyn_names_len = 64;
const Var = I.Var;
const Frame = I.Frame;
const Command = I.Command;
const Commands = I.Commands;
const host_margin: usize = 128;
const any_ns = Interp.any_ns;
const obj_ns = Interp.obj_ns;
const addCommand = Interp.addCommand;
const list = Interp.list;
const call = Interp.call;
const lookup = Interp.lookup;

/// The namespace mark that a site keeps with the command of `name`,
/// found in the current namespace (ztcl#2469). The command of a site
/// is valid for the same epoch and a namespace where the lookup gives
/// the same command:
/// - A name with a leading "::" gives the same command in each
///   namespace (`commandKey`): `any_ns`.
/// - In a namespace `oo::Obj<digits>`, a name other than `my` and
///   `myclass` gives the same command in each such namespace while
///   no such namespace has another command (`obj_ns_cmds` is 0), and
///   each has the path of `newObject` (`obj_ns_odd` is false). The
///   lookup tries Q::N, a miss in each such Q, then the same path
///   and the global N. A key of that form that is not `my` or
///   `myclass` of a fresh namespace changes the epoch
///   (`addCommand`), and so does a set of `obj_ns_odd`: `obj_ns`.
/// - Else the address of the name of the current namespace.
pub fn siteNs(it: *Interp, name: []const u8) [*]const u8 {
    if (name.len >= 2 and name[0] == ':' and name[1] == ':') return any_ns;
    if (it.commands.obj_ns_cmds == 0 and !it.obj_ns_odd and Commands.isObjNs(it.ns) and
        !std.mem.eql(u8, name, "my") and !std.mem.eql(u8, name, "myclass")) return obj_ns;
    return it.ns.ptr;
}

/// True when a site with the namespace mark `ns` is valid in the
/// current namespace (`siteNs`).
pub inline fn sameNs(it: *const Interp, ns: [*]const u8) bool {
    if (ns == it.ns.ptr) return true;
    return ns == any_ns or (ns == obj_ns and Commands.isObjNs(it.ns));
}

/// The command of a site. A literal name stays in the site for the
/// same epoch and namespace.
pub fn resolve(it: *Interp, c: *Cmd, argv: []const Value) Error!*Command {
    if (c.resolved != null and c.epoch == it.epoch and it.sameNs(c.ns)) {
        if (comptime check_caches) it.checkSite(c.resolved.?, argv[0], "the command of a site");
        return c.resolved.?;
    }
    if (argv[0] == .str) if (c.dynOf(argv[0].str, it.epoch)) |d| if (it.sameNs(d.ns)) {
        if (comptime check_caches) it.checkSite(d.cmd.?, argv[0], "the command of a dynamic name");
        return d.cmd.?;
    };
    const name = try it.str(argv[0]);
    if (argv[0] == .str and !c.has_expand and c.words[0].kind != .lit and it.traces.hooks.items.len == 0) {
        const e = &it.dyn_names[(@intFromPtr(name.ptr) >> 4) % dyn_names_len];
        if (e.cmd != null and e.epoch == it.epoch and e.name.ptr == name.ptr and e.name.len == name.len and it.sameNs(e.ns)) {
            // `setDyn` takes memory, and a collection there empties `dyn_names`.
            const cmd = e.cmd.?;
            if (comptime check_caches) it.checkSite(cmd, argv[0], "the command of a recent dynamic name");
            try c.setDyn(it.alloc(), cmd, name, it.epoch, e.ns);
            return cmd;
        }
    }
    const command = it.findCommand(name) orelse return &it.missing;
    if (it.traces.hooks.items.len != 0) return &it.traces.hooked;
    if (c.words[0].kind == .lit and !c.has_expand) {
        c.resolved = command;
        c.epoch = it.epoch;
        c.ns = it.siteNs(name);
        c.fast = if (it.no_inline) .none else cmds.classify(command, c);
    } else if (argv[0] == .str and !c.has_expand) {
        const ns = it.siteNs(name);
        try c.setDyn(it.alloc(), command, argv[0].str, it.epoch, ns);
        it.dyn_names[(@intFromPtr(name.ptr) >> 4) % dyn_names_len] = .{ .name = name, .epoch = it.epoch, .ns = ns, .cmd = command };
    }
    return command;
}

/// The command that `resolve` gave for the name `argv[0]` at site
/// `c`, or null when the site has no valid entry for that exact name
/// word. A native command uses it to find its own `Command`.
/// The command that runs with the words ARGV: the hidden command of
/// `interp invokehidden`, else the command of the full name of a
/// coroutine, else the command of the name `argv[0]`.
pub fn selfCommand(it: *Interp, argv: []const Value) Error!?*Command {
    if (it.hidden_call) |h| if (h.argv == argv.ptr) return h.cmd;
    if (it.word_call) |d| if (d.argv == argv.ptr) return it.findCommand(d.name);
    return it.findCommand(try it.str(argv[0]));
}

pub fn siteCommand(it: *Interp, c: ?*Cmd, argv: []const Value) ?*Command {
    if (it.word_call) |d| if (d.argv == argv.ptr) return it.findCommand(d.name);
    const s = c orelse return null;
    if (argv.len == 0 or argv[0] != .str) return null;
    const name = argv[0].str;
    if (s.resolved != null and s.epoch == it.epoch and it.sameNs(s.ns) and s.words.len > 0 and
        s.words[0].kind == .lit and s.words[0].kind.lit == .str and !s.has_expand)
    {
        const lit = s.words[0].kind.lit.str;
        if (lit.ptr == name.ptr and lit.len == name.len) {
            if (comptime check_caches) it.checkSite(s.resolved.?, argv[0], "siteCommand");
            return s.resolved.?;
        }
    }
    if (s.dynOf(name, it.epoch)) |d| if (it.sameNs(d.ns)) {
        if (comptime check_caches) it.checkSite(d.cmd.?, argv[0], "siteCommand of a dynamic name");
        return d.cmd.?;
    };
    return null;
}

/// The command of the first word `word` of a call with no site, such as
/// the words of `lsort -command`, `uplevel` of a list, or a callback.
/// A string word uses the table of recent dynamic names of `resolve`:
/// the address and the length of the name, the epoch, and the namespace
/// mark of `siteNs` (ztcl#2469). A collection clears the table, so an
/// address is never the address of another name. Null for no command.
pub fn wordCommand(it: *Interp, word: Value, name: []const u8) ?*Command {
    if (word != .str or it.traces.hooks.items.len != 0 or it.cmd_values.count() != 0) return it.findCommand(name);
    const e = &it.dyn_names[(@intFromPtr(name.ptr) >> 4) % dyn_names_len];
    if (e.cmd != null and e.epoch == it.epoch and e.name.ptr == name.ptr and e.name.len == name.len and it.sameNs(e.ns)) {
        if (comptime check_caches) it.checkSite(e.cmd.?, word, "the command of a recent word");
        return e.cmd.?;
    }
    const command = it.findCommand(name) orelse return null;
    e.* = .{ .name = name, .epoch = it.epoch, .ns = it.siteNs(name), .cmd = command };
    return command;
}

/// The command that `resolve` finds for `name` with no cache.
pub fn freshCommand(it: *Interp, name: []const u8) *Command {
    const command = it.findCommand(name) orelse return &it.missing;
    if (it.traces.hooks.items.len != 0) return &it.hooked;
    return command;
}

/// `-Dcheck-caches`: stops when a cached command differs from a
/// fresh lookup of its name.
pub fn checkSite(it: *Interp, cached: *Command, word: Value, what: []const u8) void {
    if (comptime !check_caches) return;
    const name = it.str(word) catch return;
    const fresh = it.freshCommand(name);
    if (fresh != cached) std.debug.panic("check-caches: {s}: the cache gives the command \"{s}\" for \"{s}\", a fresh lookup gives \"{s}\"", .{ what, cached.name, name, fresh.name });
}

/// `-Dcheck-caches`: the direct form of a site needs the command of a
/// fresh lookup, and the form that `cmds.classify` gives for it now.
pub fn checkFast(it: *Interp, c: *Cmd) void {
    if (comptime !check_caches) return;
    const cached = c.resolved orelse std.debug.panic("check-caches: a direct form with no command", .{});
    if (c.words.len == 0 or c.words[0].kind != .lit) return;
    it.checkSite(cached, c.words[0].kind.lit, "the command of a direct form");
    const fresh: @TypeOf(c.fast) = cmds.classify(cached, c);
    if (fresh != c.fast) std.debug.panic("check-caches: the direct form of \"{s}\" is {s}, a fresh classify gives {s}", .{ cached.name, @tagName(c.fast), @tagName(fresh) });
}

/// Runs a command in its direct form. Returns null when the case
/// needs the general path (an array, a link to an array, a cache
/// slot that is still empty).
pub fn evalFast(it: *Interp, c: *Cmd) Error!?Value {
    switch (c.fast) {
        .none => return null,
        .set => {
            const v = try it.evalWord(&c.words[2]);
            const cell = try it.cellOf(c.words[1].kind.lit.str, &c.hint);
            if (cell.v == .val) {
                cell.v.val = v;
                return v;
            }
            if (!cell.plainStore()) {
                @branchHint(.cold);
                // A write trace can change the result (ztcl#2483).
                return try it.setVarResult(c.words[1].kind.lit.str, v);
            }
            cell.v = .{ .val = v };
            return v;
        },
        .incr => {
            const cell = try it.cellOf(c.words[1].kind.lit.str, &c.hint);
            switch (cell.v) {
                .val => |v| {
                    if (v != .int) return null;
                    const sum = @addWithOverflow(v.int, c.by);
                    if (sum[1] != 0) return null;
                    const out: Value = .{ .int = sum[0] };
                    cell.v = .{ .val = out };
                    return out;
                },
                else => return null,
            }
        },
        .expr => {
            const n = c.cache[1].getExpr() orelse return null;
            return try expr.result(it, n, true);
        },
        .if_then, .if_else => {
            const n = c.cache[1].getExpr() orelse return null;
            if (try expr.truthy(it, try expr.eval(it, n))) {
                return try it.evalScript(try it.slotScript(c, 2));
            }
            if (c.fast == .if_then) return Value.empty;
            return try it.evalScript(try it.slotScript(c, 4));
        },
    }
}

/// The cell of a plain local name, made when it is not there. The
/// hint is the slot of the name at the last call.
pub fn cellOf(it: *Interp, name: []const u8, hint: *u32) Allocator.Error!*Var {
    if (it.slotCell(name, hint)) |c| return c;
    hint.* = @intCast(it.frame.vars.items.len);
    return (try it.findVar(it.frame, name, true)).?;
}

/// True when `a` and `b` have the same bytes. The same slice gives
/// true with no loop. The executor of vm.zig uses it too.
pub inline fn sameName(a: []const u8, b: []const u8) bool {
    if (a.len != b.len) return false;
    if (a.ptr == b.ptr) return true;
    for (a, b) |x, y| if (x != y) return false;
    return true;
}

/// The cell of a name in the current frame, or null. Tries the slot
/// of the hint first, then searches and updates the hint.
pub inline fn slotCell(it: *Interp, name: []const u8, hint: *u32) ?*Var {
    const vars = it.frame.vars.items;
    const h = hint.*;
    var cell: *Var = undefined;
    if (h < vars.len and sameName(vars[h].name, name)) {
        cell = vars[h].cell;
    } else {
        const i = it.frame.find(it.alloc(), name) orelse return it.lazyFind(name, hint, false);
        hint.* = @intCast(i);
        cell = vars[i].cell;
    }
    // A relative name of a variable of an ended namespace.
    if (it.spaces.dying.items.len != 0 and it.frame == &it.global and ns_mod.unseen(it, name, null)) return null;
    return cell.settle();
}

/// A miss of `slotCell` or `slotTarget`: links the declared variables
/// that wait in the frame (`oo.flushLazy`), and looks again.
pub noinline fn lazyFind(it: *Interp, name: []const u8, hint: *u32, keep: bool) ?*Var {
    if (it.lazy_links == 0 or !it.lazyWaits(it.frame, name)) return null;
    it.flushLazyOf(it.frame) catch return null;
    const i = it.frame.find(it.alloc(), name) orelse return null;
    hint.* = @intCast(i);
    const cell = it.frame.vars.items[i].cell;
    return if (keep) cell.target() else cell.settle();
}

/// True when `name` is a declared variable that waits in the frame
/// `f`: a miss of any other name finds nothing after the links.
pub fn lazyWaits(it: *Interp, f: *Frame, name: []const u8) bool {
    if (comptime features.on("oo")) return @import("../oo.zig").lazyHas(it, f, name);
    return false;
}

/// Links the declared variables of a method that wait in the frame
/// `f` (`oo.flushLazy`).
pub fn flushLazyOf(it: *Interp, f: *Frame) Error!void {
    if (comptime features.on("oo")) if (it.lazy_links != 0) try @import("../oo.zig").flushLazy(it, f);
}

/// `slotCell` with no settle: an owned list stays owned, for a peek
/// that does not keep the value (`vm.opLoad` with `x` 1).
pub fn slotTarget(it: *Interp, name: []const u8, hint: *u32) ?*Var {
    const vars = it.frame.vars.items;
    const h = hint.*;
    if (h < vars.len and sameName(vars[h].name, name)) return vars[h].cell.target();
    const i = it.frame.find(it.alloc(), name) orelse return it.lazyFind(name, hint, true);
    hint.* = @intCast(i);
    return vars[i].cell.target();
}

/// The command of a name. A leading "::" is allowed.
pub fn findCommand(it: *Interp, name: []const u8) ?*Command {
    if (it.cmd_values.count() != 0) {
        if (it.cmd_values.get(.{ .ptr = @intFromPtr(name.ptr), .len = name.len })) |c| return c;
    }
    // The places of `commandKey`, with one lookup of the table for
    // each place in place of a lookup of the key and then of the
    // command (ztcl#2469). A miss takes the full path, which also
    // makes the built-in ensembles.
    if (std.mem.indexOf(u8, name, ":::") == null) {
        if (name.len >= 2 and name[0] == ':' and name[1] == ':') {
            if (it.commands.get(name)) |c| {
                if (it.spaces.dying.items.len == 0 or !inDying(it, std.mem.trimStart(u8, name, ":"))) return c;
                return null;
            }
        } else {
            if (it.ns.len > 0) {
                var buf: [256]u8 = undefined;
                if (std.fmt.bufPrint(&buf, "{s}::{s}", .{ it.ns, name })) |full| {
                    if (it.commands.get(full)) |c| if (!ns_mod.unseen(it, full, c)) return c;
                } else |_| {}
            }
            if (it.spaces.path_count != 0) {
                if (it.nsPath(it.ns)) |path| {
                    var buf: [256]u8 = undefined;
                    for (path) |space| {
                        const full = if (space.len == 0) name else std.fmt.bufPrint(&buf, "{s}::{s}", .{ space, name }) catch continue;
                        if (it.commands.get(full)) |c| return c;
                    }
                }
            }
            if (it.commands.get(name)) |c| if (it.spaces.dying.items.len == 0 or !inDying(it, name)) return c;
        }
    }
    const key = it.commandKey(name) orelse return null;
    return it.commands.get(key);
}

/// True when the name from the global namespace of the command key `k` finds nothing: the
/// command is in a namespace that ended while it ran.
pub fn inDying(it: *const Interp, k: []const u8) bool {
    return ns_mod.hidesMember(it, k, it.commands.get(k));
}

/// The key of a command name in the table: the name in the current
/// namespace, or else the name in the global namespace.
pub fn commandKey(it: *Interp, name: []const u8) ?[]const u8 {
    // A run of more than two colons is one separator, as in Tcl:
    // `a:::b` is `a::b`.
    if (std.mem.indexOf(u8, name, ":::") != null) {
        var buf: [256]u8 = undefined;
        var n: usize = 0;
        var i: usize = 0;
        while (i < name.len) {
            if (n >= buf.len) return null;
            if (i + 1 < name.len and name[i] == ':' and name[i + 1] == ':') {
                while (i < name.len and name[i] == ':') i += 1;
                if (n + 2 > buf.len) return null;
                buf[n] = ':';
                buf[n + 1] = ':';
                n += 2;
                continue;
            }
            buf[n] = name[i];
            n += 1;
            i += 1;
        }
        return it.commandKey(buf[0..n]);
    }
    if (name.len >= 2 and name[0] == ':' and name[1] == ':') {
        const full = std.mem.trimStart(u8, name, ":");
        if (it.commands.getKey(full)) |k| {
            // The full name of a command of a namespace that a
            // script deleted while it ran finds nothing, as in Tcl:
            // the namespace is gone from its parent.
            if (it.spaces.dying.items.len != 0 and inDying(it, k)) return null;
            return k;
        }
        return it.builtinTarget(name);
    }
    if (it.ns.len > 0) {
        var buf: [256]u8 = undefined;
        if (std.fmt.bufPrint(&buf, "{s}::{s}", .{ it.ns, name })) |full| {
            if (it.commands.getKey(full)) |k| if (!ns_mod.unseen(it, k, it.commands.get(k))) return k;
        } else |_| {}
    }
    if (it.spaces.path_count != 0) {
        if (it.nsPath(it.ns)) |path| {
            var buf: [256]u8 = undefined;
            for (path) |space| {
                const full = if (space.len == 0) name else std.fmt.bufPrint(&buf, "{s}::{s}", .{ space, name }) catch continue;
                if (it.commands.getKey(full)) |k| return k;
            }
        }
    }
    if (it.commands.getKey(name)) |k| if (it.spaces.dying.items.len == 0 or !inDying(it, k)) return k;
    return it.builtinTarget(name);
}

/// Makes `space` the current namespace. The result of the guard of
/// the inline forms (`vm.recheck`) depends on the namespace while a
/// namespace has a command with an inlined name, so a change of the
/// namespace then clears that result.
pub inline fn setNs(it: *Interp, space: []const u8) void {
    if ((it.commands.shadows != 0 or !it.commands.counted) and (space.ptr != it.ns.ptr or space.len != it.ns.len)) it.nsMoved();
    it.ns = space;
    if (it.spaces.leaving) @import("../nsended.zig").leftDying(it, space);
}

/// Clears the result of the guard for the namespace. The next guard
/// checks the current namespace again.
pub fn nsMoved(it: *Interp) void {
    it.safe_epoch = it.epoch -% 1;
    it.ns_unsafe_epoch = it.epoch -% 1;
}

/// The commands of the maps of the built-in ensembles, such as
/// ::tcl::dict::get, come at the first miss of such a name
/// (`builtinens.zig`).
pub fn builtinTarget(it: *Interp, name: []const u8) ?[]const u8 {
    if (it.ens_made or !builtinens.wanted(it, name)) return null;
    builtinens.make(it) catch return null;
    return it.commandKey(name);
}

/// The one copy of a namespace name. Adds the namespace and its
/// parents when they are new.
pub fn internNs(it: *Interp, name: []const u8) Allocator.Error![]const u8 {
    if (name.len == 0) return "";
    if (it.spaces.names.getKey(name)) |k| return k;
    // A namespace that a script deleted while it ran stays out of
    // the table: its name is the one of `ns_dying`.
    for (it.spaces.dying.items) |d| if (std.mem.eql(u8, d.name, name)) return d.name;
    return it.addNs(name);
}

/// Makes the namespace `name` again when a script deleted it while it ran
/// and the new command `key` replaces one of its commands, as in Tcl
/// (basic-15.3, Tcl bug 24d7f1a695).
pub fn reviveNs(it: *Interp, name: []const u8, key: []const u8) Allocator.Error!void {
    if (name.len == 0 or it.spaces.names.contains(name) or !it.commands.contains(key)) return;
    try ns_mod.startOver(it, name);
}

pub fn addNs(it: *Interp, name: []const u8) Allocator.Error![]const u8 {
    try it.spaces.index.early(it);
    const copy = try it.alloc().dupe(u8, name);
    const rec = try it.alloc().create(ns_mod.Namespace);
    rec.* = .{ .name = copy, .parent = &it.spaces.global, .mark = .{ .order = it.spaces.made } };
    it.spaces.made += 1;
    try it.spaces.names.put(it.alloc(), copy, rec);
    if (!it.making_obj_ns and !it.obj_ns_odd and Commands.isObjNs(copy)) {
        it.obj_ns_odd = true;
        it.epoch += 1;
    }
    if (std.mem.lastIndexOf(u8, copy, "::")) |i| {
        const parent = try it.internNs(copy[0..i]);
        rec.parent = it.spaces.names.get(parent);
        try it.spaces.index.childAdded(it, parent);
    }
    return copy;
}

/// The record of the namespace `name` (no leading "::", "" for the
/// global namespace), or null when there is none.
pub fn nsRecord(it: *Interp, name: []const u8) ?*ns_mod.Namespace {
    // A script of an ended namespace has the address of the old name.
    for (it.spaces.dying.items) |d| for (d.recs, d.names[0..d.recs.len]) |r, n| if (n.ptr == name.ptr and n.len == name.len) return r;
    if (name.len == 0) return &it.spaces.global;
    return it.spaces.names.get(name);
}

/// The `namespace path` of the namespace `name`, or null.
pub fn nsPath(it: *Interp, name: []const u8) ?[]const []const u8 {
    if (it.spaces.path_count == 0) return null;
    const rec = it.nsRecord(name) orelse return null;
    return rec.searchPath();
}

/// 1 for a path that names the global namespace, or 0.
fn hasGlobal(path: []const []const u8) u32 {
    for (path) |p| if (p.len == 0) return 1;
    return 0;
}

/// Sets the `namespace path` of `rec`.
pub fn setNsPath(it: *Interp, rec: *ns_mod.Namespace, path: ?[]const []const u8) void {
    const old = rec.searchPath();
    if (old == null and path == null) return;
    if (old == null) it.spaces.path_count += 1;
    if (path == null) it.spaces.path_count -= 1;
    if (old) |l| it.spaces.global_paths -= hasGlobal(l);
    if (path) |l| it.spaces.global_paths += hasGlobal(l);
    rec.path = path;
}

/// The full name of a new command or variable of the current
/// namespace, with no leading "::". A run of more than two colons in
/// `name` is one separator, as in Tcl.
pub fn qualify(it: *Interp, name: []const u8) Allocator.Error![]const u8 {
    if (name.len >= 2 and name[0] == ':' and name[1] == ':') return it.alloc().dupe(u8, try ns_mod.squeeze(it.alloc(), std.mem.trimStart(u8, name, ":")));
    const rest = try ns_mod.squeeze(it.alloc(), name);
    if (it.ns.len == 0) return it.alloc().dupe(u8, rest);
    return std.mem.concat(it.alloc(), u8, &.{ it.ns, "::", rest });
}

/// The command `c` as an own entry of `it`: a command of the shared table
/// of a safe child (`Commands.base`, #2554) is copied first, and its key
/// gets the copy. Call it before a change of a command that the caller
/// found by its name: a trace, `needs`, or `imported`.
pub fn ownCommand(it: *Interp, c: *Command) Allocator.Error!*Command {
    const b = it.commands.base orelse return c;
    var iter = b.map.iterator();
    while (iter.next()) |e| {
        if (e.value_ptr.* != c or !it.commands.isShared(e.key_ptr.*)) continue;
        const n = try it.alloc().create(Command);
        n.* = c.*;
        try it.putCommand(it.alloc(), e.key_ptr.*, n);
        it.epoch +%= 1;
        return n;
    }
    return c;
}
