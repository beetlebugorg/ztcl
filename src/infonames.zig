//! The names that `info` and `namespace children` list for a pattern:
//! commands, procs, variables, and namespaces.
//!
//! A pattern with a wildcard compares each name of the table. A pattern
//! with none names one entry, and that is a lookup, so its time does not
//! grow with the table (ztcl#2621).
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("interp/interp.zig");
const value = @import("value.zig");
const ns = @import("ns.zig");
const features = @import("features.zig");
const stringcmd = @import("stringcmd.zig");
const trace = @import("trace.zig");
const Interp = interp.Interp;
const Value = value.Value;
const Error = interp.Error;
const chargeEntries = stringcmd.chargeEntries;
const globSteps = stringcmd.globSteps;

fn eql(x: []const u8, y: []const u8) bool {
    return std.mem.eql(u8, x, y);
}

pub fn ofFrame(it: *Interp, frame: *interp.Frame, pattern: ?[]const u8, links: bool) Error!Value {
    var out: std.ArrayList(Value) = .empty;
    try it.flushLazyOf(frame);
    const all = try candidates(it, frame, pattern, "");
    try chargeEntries(it, all.len);
    for (all) |e| {
        // The global frame also has the variables of the namespaces, by
        // their qualified names. They are not global variables.
        if (frame == &it.global and std.mem.indexOf(u8, e.name, "::") != null) continue;
        if (!isSet(e.cell, links)) continue;
        if (pattern) |p| if (!try globSteps(it, p, e.name, false)) continue;
        try out.append(it.alloc(), .{ .str = e.name });
    }
    return value.wrapList(it.alloc(), out.items);
}

/// The variables of `frame` that can match `pattern` in the namespace
/// `space`: each one, or the one that a pattern with no wildcard names.
fn candidates(it: *Interp, frame: *interp.Frame, pattern: ?[]const u8, space: []const u8) Error![]const Named {
    const p = pattern orelse return frame.vars.items;
    if (!plainName(p)) return frame.vars.items;
    const name = if (space.len == 0) p else try std.fmt.allocPrint(it.alloc(), "{s}::{s}", .{ space, p });
    const i = frame.find(it.alloc(), name) orelse return &.{};
    return frame.vars.items[i..][0..1];
}
const Named = std.meta.Child(@FieldType(@FieldType(interp.Frame, "vars"), "items"));

fn isSet(cell: *interp.Var, links: bool) bool {
    // A link is a variable of its frame, set or not, as in Tcl, whose
    // `info vars` lists each link.
    if (cell.v == .link) return links;
    return !(cell.v == .undef or cell.v == .dead or (cell.v == .traced and cell.v.traced.inner == .undef));
}

/// The variables of the namespace `space` (no leading "::", "" for the
/// global namespace) whose names match `pattern`. With `full`, each name
/// has the full form "::space::name".
fn nsVarNames(it: *Interp, space: []const u8, pattern: []const u8, full: bool, out: *std.ArrayList(Value)) Error!void {
    const all = try candidates(it, &it.global, pattern, space);
    try chargeEntries(it, all.len);
    for (all) |e| {
        var name = e.name;
        if (space.len > 0) {
            if (!std.mem.startsWith(u8, name, space) or !std.mem.startsWith(u8, name[space.len..], "::")) continue;
            name = name[space.len + 2 ..];
        }
        if (std.mem.indexOf(u8, name, "::") != null) continue;
        if (!isSet(e.cell, true) and !it.declared.contains(e.cell)) continue;
        if (!try globSteps(it, pattern, name, false)) continue;
        const v: Value = if (!full) .{ .str = name } else if (space.len > 0) .{ .str = try std.fmt.allocPrint(it.alloc(), "::{s}::{s}", .{ space, name }) } else .{ .str = try std.fmt.allocPrint(it.alloc(), "::{s}", .{name}) };
        try out.append(it.alloc(), v);
    }
}

/// `info vars`: a pattern with "::" lists the variables of that
/// namespace by their full names. In a frame of `namespace eval`, the
/// list has the variables of the namespace, and in Tcl 8.6 also the
/// global variables. Tcl 9 lists only the variables of the namespace
/// (InfoVarsCmd of generic/tclVar.c at core-9-1-0).
pub fn vars(it: *Interp, pattern: ?[]const u8) Error!Value {
    var out: std.ArrayList(Value) = .empty;
    if (pattern) |p| if (std.mem.indexOf(u8, p, "::") != null) {
        const q = try ns.squeeze(it.alloc(), ns.qualifiers(p));
        var space: []const u8 = undefined;
        if (std.mem.startsWith(u8, p, "::")) {
            space = std.mem.trim(u8, q, ":");
        } else if (it.ns.len > 0) {
            // A relative qualifier names a namespace of the current one:
            // "a::*" inside "::b" is "::b::a::*", and finds nothing when
            // ::b::a does not exist, as in tclsh.
            space = try std.fmt.allocPrint(it.alloc(), "{s}::{s}", .{ it.ns, q });
        } else space = q;
        // From outside, no name finds a variable of an ended namespace.
        const inside = !std.mem.startsWith(u8, p, "::") and it.ns.len > 0;
        const probe = try std.mem.concat(it.alloc(), u8, &.{ space, "::*" });
        if (if (inside) ns.unseen(it, probe, null) else ns.hidesMember(it, probe, null)) return Value.empty;
        try nsVarNames(it, space, ns.tail(p), true, &out);
        return value.wrapList(it.alloc(), out.items);
    };
    if (it.frame.ns) |space| {
        const pat = pattern orelse "*";
        try nsVarNames(it, space, pat, false, &out);
        if (it.tcl9()) return value.wrapList(it.alloc(), out.items);
        var globals: std.ArrayList(Value) = .empty;
        // Tcl 9 (TIP 278): no global variable resolves in a namespace.
        if (!it.tcl9()) try nsVarNames(it, "", pat, false, &globals);
        for (globals.items) |g| {
            for (out.items) |o| {
                if (eql(o.str, g.str)) break;
            } else try out.append(it.alloc(), g);
        }
        return value.wrapList(it.alloc(), out.items);
    }
    return ofFrame(it, it.frame, pattern, true);
}

/// The commands that `info commands` and `info procs` list for a pattern.
const Listed = struct {
    only_procs: bool,
    /// The pattern has "::", so the names are full.
    qualified: bool,
    space: []const u8,
    pat: ?[]const u8,

    /// The name of the command `key` in the list, or null when it is not
    /// in the list.
    fn shown(l: Listed, it: *Interp, key: []const u8, c: *const interp.Command) Error!?Value {
        if (l.only_procs and trace.procOf(c) == null) return null;
        // A qualified pattern does not find a command of a namespace
        // that a script deleted while it ran, as in Tcl.
        if (l.qualified and it.spaces.dying.items.len != 0 and it.inDying(key)) return null;
        const local = eql(ns.qualifiers(key), l.space);
        const global = !l.qualified and std.mem.indexOf(u8, key, "::") == null;
        if (!local and !global) return null;
        if (!local and l.only_procs) return null;
        if (!local and it.ns.len > 0) {
            const mine = try std.fmt.allocPrint(it.alloc(), "{s}::{s}", .{ it.ns, key });
            if (it.commands.contains(mine)) return null;
        }
        if (l.pat) |p| if (!try globSteps(it, p, ns.tail(key), false)) return null;
        if (l.qualified) return .{ .str = try std.fmt.allocPrint(it.alloc(), "::{s}", .{key}) };
        // A plain pattern gives plain names, as InfoCommandsCmd of Tcl.
        return .{ .str = if (local and it.ns.len > 0) ns.tail(key) else key };
    }
};

/// True when the glob pattern `p`, the last part of a name, matches only
/// itself.
fn plainName(p: []const u8) bool {
    return p.len > 0 and std.mem.indexOfAny(u8, p, "*?[]\\:") == null;
}

/// `info commands` or, with `only_procs`, `info procs`.
pub fn commands(it: *Interp, pattern: ?[]const u8, only_procs: bool) Error!Value {
    const a = it.alloc();
    // A list of a namespace of the maps of the built-in ensembles has
    // their commands, such as ::tcl::dict::get.
    if (!only_procs and !it.ens_made and @import("builtinens.zig").wanted(it, pattern orelse "")) try @import("builtinens.zig").make(it);
    var out: std.ArrayList(Value) = .empty;
    // A qualified pattern lists one namespace with full names. A
    // plain pattern lists the current and the global namespace.
    const qualified = if (pattern) |p| std.mem.indexOf(u8, p, "::") != null else false;
    // A relative pattern such as b::p names a namespace of the current one
    // only, and never a global one.
    const space = if (!qualified) it.ns else blk: {
        const q = std.mem.trim(u8, try ns.squeeze(a, ns.qualifiers(pattern.?)), ":");
        if (it.ns.len == 0 or std.mem.startsWith(u8, pattern.?, "::")) break :blk q;
        break :blk try std.fmt.allocPrint(a, "{s}::{s}", .{ it.ns, q });
    };
    const pat: ?[]const u8 = if (qualified) ns.tail(pattern.?) else pattern;
    if (comptime features.on("oo")) if (qualified) try @import("oo.zig").wake(it, space);
    const want: Listed = .{ .only_procs = only_procs, .qualified = qualified, .space = space, .pat = pat };
    // A name with no wildcard is a lookup, also with many commands.
    const exact: ?[]const u8 = if (pat) |p| if (plainName(p)) p else null else null;
    if (exact) |name| {
        try chargeEntries(it, 1);
        const mine = if (space.len > 0) try std.fmt.allocPrint(a, "{s}::{s}", .{ space, name }) else name;
        if (it.commands.get(mine)) |c| if (try want.shown(it, mine, c)) |v| try out.append(a, v);
        if (space.len > 0 and !qualified) if (it.commands.get(name)) |c| if (try want.shown(it, name, c)) |v| try out.append(a, v);
    } else {
        try chargeEntries(it, it.commands.count());
        var iter = it.commands.iterator();
        while (iter.next()) |e| if (try want.shown(it, e.key_ptr.*, e.value_ptr.*)) |v| try out.append(a, v);
    }
    // A fixed order, for determinism.
    const S = struct {
        fn less(_: void, x: Value, y: Value) bool {
            return std.mem.order(u8, x.str, y.str) == .lt;
        }
    };
    std.mem.sort(Value, out.items, {}, S.less);
    // A plain pattern also lists the namespaces of the path, after the
    // current namespace and before the global one, with no repeat, as
    // InfoCommandsCmd of generic/tclNamesp.c in Tcl 8.6.16.
    if (!only_procs and !qualified and it.ns.len > 0) if (it.nsPath(it.ns)) |path| if (path.len > 0) {
        var locals: std.ArrayList(Value) = .empty;
        var globals: std.ArrayList(Value) = .empty;
        for (out.items) |v| {
            const mine = try std.fmt.allocPrint(a, "{s}::{s}", .{ it.ns, v.str });
            try (if (it.commands.contains(mine)) &locals else &globals).append(a, v);
        }
        var all: std.ArrayList(Value) = .empty;
        try all.appendSlice(a, locals.items);
        for (path) |pn| {
            if (pn.len == 0) continue;
            const start = all.items.len;
            if (exact) |name| {
                const seen = for (all.items) |x| {
                    if (eql(x.str, name)) break true;
                } else false;
                if (!seen and it.commands.contains(try std.fmt.allocPrint(a, "{s}::{s}", .{ pn, name }))) try all.append(a, .{ .str = name });
                continue;
            }
            var it2 = it.commands.iterator();
            while (it2.next()) |e| {
                const key = e.key_ptr.*;
                if (!eql(ns.qualifiers(key), pn)) continue;
                if (pat) |pp| if (!try globSteps(it, pp, ns.tail(key), false)) continue;
                const nm = ns.tail(key);
                var seen = false;
                for (all.items) |x| {
                    if (eql(x.str, nm)) seen = true;
                }
                if (!seen) try all.append(a, .{ .str = nm });
            }
            std.mem.sort(Value, all.items[start..], {}, S.less);
        }
        for (globals.items) |g| {
            var seen = false;
            for (all.items) |x| {
                if (eql(x.str, g.str)) seen = true;
            }
            if (!seen) try all.append(a, g);
        }
        return value.wrapList(a, all.items);
    };
    return value.wrapList(a, out.items);
}

/// `namespace children` of the namespace `space`.
pub fn children(it: *Interp, space: []const u8, given: ?[]const u8) Error!Value {
    const a = it.alloc();
    var out: std.ArrayList(Value) = .empty;
    var pat: ?[]const u8 = null;
    if (given) |p| pat = if (std.mem.startsWith(u8, p, "::")) p else try std.fmt.allocPrint(a, "::{s}{s}{s}", .{ space, if (space.len > 0) "::" else "", p });
    // A name with no wildcard is a lookup, also with many namespaces.
    var one: [1][]const u8 = undefined;
    const keys = if (pat != null and std.mem.indexOfAny(u8, pat.?, "*?[]\\") == null) one: {
        one[0] = it.spaces.names.getKey(pat.?[2..]) orelse break :one one[0..0];
        break :one one[0..1];
    } else it.spaces.names.keys();
    try chargeEntries(it, keys.len);
    // The order of creation. A fast delete moves the last entry of the
    // table (`ns.fastDelete`), so the table alone does not give the order.
    var orders: std.ArrayList(u63) = .empty;
    var sorted = true;
    for (keys) |k| {
        if (!eql(ns.qualifiers(k), space)) continue;
        if (space.len == 0 and std.mem.indexOf(u8, k, "::") != null) continue;
        const shown = try ns.display(it, k);
        if (pat) |p| if (!try globSteps(it, p, shown.str, false)) continue;
        const order = it.spaces.names.get(k).?.mark.order;
        if (orders.items.len > 0 and orders.items[orders.items.len - 1] > order) sorted = false;
        try orders.append(a, order);
        try out.append(a, shown);
    }
    if (!sorted) {
        const Both = struct {
            orders: []u63,
            out: []Value,
            pub fn lessThan(b: @This(), i: usize, j: usize) bool {
                return b.orders[i] < b.orders[j];
            }
            pub fn swap(b: @This(), i: usize, j: usize) void {
                std.mem.swap(u63, &b.orders[i], &b.orders[j]);
                std.mem.swap(Value, &b.out[i], &b.out[j]);
            }
        };
        std.sort.pdqContext(0, out.items.len, Both{ .orders = orders.items, .out = out.items });
    }
    return value.wrapList(a, out.items);
}

test "a name with no wildcard costs the same with 2,000 more names (ztcl#2621)" {
    const tcl = @import("ztcl.zig");
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const scripts = [_][2][]const u8{
        .{ "info commands ::a::here", "::a::here" },
        .{ "info commands here", "here" },
        .{ "info procs ::a::here", "::a::here" },
        .{ "namespace eval ::a {info commands here}", "here" },
        .{ "namespace eval ::c {info commands here}", "here" },
        .{ "info vars ::a::v", "::a::v" },
        .{ "info vars v", "v" },
        .{ "info globals v", "v" },
        .{ "namespace children :: ::a", "::a" },
        .{ "namespace children :: a", "::a" },
        .{ "list [info commands ::a::no] [info vars no] [namespace children :: no]", "{} {} {}" },
    };
    _ = try it.eval("proc here {} {}; set v 1; namespace eval a {proc here {} {}; variable v 1}; namespace eval c {namespace path ::a}");
    var few: [scripts.len]u64 = undefined;
    for ([_]bool{ false, true }) |more| {
        if (more) _ = try it.eval("for {set i 0} {$i < 2000} {incr i} {proc p$i {} {}; set w$i 1; namespace eval n$i {}}");
        for (scripts, &few) |s, *f| {
            // The first run compiles the script.
            _ = try it.eval(s[0]);
            it.compute_limit = 1_000_000;
            try std.testing.expectEqualStrings(s[1], try it.str(try it.eval(s[0])));
            const used = 1_000_000 - it.compute_limit;
            if (more) try std.testing.expectEqual(f.*, used) else f.* = used;
        }
    }
}

test "a relative pattern looks in the current namespace only, as in tclsh" {
    const tcl = @import("ztcl.zig");
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval("namespace eval ::a::b {proc p {} {}; proc p2 {} {}}; namespace eval ::b {proc p {} {}; proc g {} {}}");
    for ([_][2][]const u8{
        .{ "b::p", "::a::b::p" }, .{ "b::p*", "::a::b::p ::a::b::p2" }, .{ "b::g", "" },
        .{ "a::b::p", "" },       .{ "::b::g", "::b::g" },
    }) |c| for ([_][]const u8{ "commands", "procs" }) |list| {
        const script = try std.fmt.allocPrint(it.alloc(), "namespace eval ::a {{info {s} {s}}}", .{ list, c[0] });
        try std.testing.expectEqualStrings(c[1], try it.str(try it.eval(script)));
    };
    try std.testing.expectEqualStrings("::b::g", try it.str(try it.eval("info commands b::g")));
}

test "info vars with a relative qualified pattern uses the current namespace" {
    const tcl = @import("ztcl.zig");
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = try it.eval("namespace eval ::a {variable v 1}; namespace eval ::b {variable v 1}");
    // Outside ::b, "a::*" names ::a.
    try std.testing.expectEqualStrings("::a::v", try it.str(try it.eval("info vars a::*")));
    // Inside ::b, "a::*" names ::b::a, which exists but has no variable.
    try std.testing.expectEqualStrings("", try it.str(try it.eval("namespace eval ::b {info vars a::*}")));
    // A variable of the global ::a is never reached from inside ::b.
    try std.testing.expectEqualStrings("", try it.str(try it.eval("namespace eval ::b {info vars ::a::missing*}")));
    // Once ::b::a exists, that is what "a::*" names inside ::b.
    _ = try it.eval("namespace eval ::b::a {variable w 2}");
    try std.testing.expectEqualStrings("::b::a::w", try it.str(try it.eval("namespace eval ::b {info vars a::*}")));
}
