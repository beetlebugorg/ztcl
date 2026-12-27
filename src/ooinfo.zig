//! `info object` and `info class`.
//!
//! Each subcommand counts its words before it looks for the object, as Tcl
//! does, and then reads the records of `oo.zig`. Nothing here changes an
//! object.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const value = @import("value.zig");
const cmds = @import("cmds.zig");
const Methods = oo.Methods;
const oo = @import("oo.zig");
const Value = oo.Value;
const Interp = oo.Interp;
const Error = oo.Error;
const Object = oo.Object;
const Link = oo.Link;
const Filter = oo.Filter;
const eql = oo.eql;
const full = oo.full;
const fullV = oo.fullV;
const state = oo.state;
const lessStr = oo.lessStr;
const infoProps = oo.infoProps;
const lookup = oo.lookup;
const hasObjCmd = oo.hasObjCmd;
const need = oo.need;
const needClass = oo.needClass;
const inherits = oo.inherits;
const isA = oo.isA;
const isMixed = oo.isMixed;
const implName = oo.implName;
const instanceLinks = oo.instanceLinks;
const classFilters = oo.classFilters;
const chainOf = oo.chainOf;
const byName = oo.byName;
const NameSet = oo.NameSet;
const methodNames = oo.methodNames;
const callList = oo.callList;
const lookupCode = oo.lookupCode;
const nsVars = oo.nsVars;
const defKind = oo.defKind;

// ---- info object and info class ----

fn objNames(it: *Interp, list: []const *Object) Error!Value {
    var out: std.ArrayList(Value) = .empty;
    for (list) |o| try out.append(it.alloc(), try fullV(it, o));
    return value.wrapList(it.alloc(), out.items);
}

pub fn strings(it: *Interp, list: []const []const u8) Error!Value {
    var out: std.ArrayList(Value) = .empty;
    for (list) |s| try out.append(it.alloc(), .{ .str = s });
    return value.wrapList(it.alloc(), out.items);
}

fn pick(it: *Interp, word: []const u8, table: []const []const u8) Error![]const u8 {
    for (table) |s| {
        if (eql(s, word)) return s;
    }
    var hit: ?[]const u8 = null;
    var count: usize = 0;
    for (table) |s| {
        if (word.len > 0 and std.mem.startsWith(u8, s, word)) {
            hit = s;
            count += 1;
        }
    }
    if (count == 1) return hit.?;
    const a = it.alloc();
    var out: std.ArrayList(u8) = .empty;
    try out.print(a, "unknown or ambiguous subcommand \"{s}\": must be ", .{word});
    for (table, 0..) |s, i| {
        if (i > 0) try out.appendSlice(a, ", ");
        if (i == table.len - 1) try out.appendSlice(a, "or ");
        try out.appendSlice(a, s);
    }
    return it.failWord("TCL LOOKUP SUBCOMMAND", word, "{s}", .{out.items});
}

/// The category word of `info object isa`, with the word "category" in
/// its error, as in Tcl.
fn pickCat(it: *Interp, word: []const u8, table: []const []const u8) Error![]const u8 {
    for (table) |s| {
        if (eql(s, word)) return s;
    }
    var hit: ?[]const u8 = null;
    var count: usize = 0;
    for (table) |s| {
        if (std.mem.startsWith(u8, s, word)) {
            hit = s;
            count += 1;
        }
    }
    if (count == 1) return hit.?;
    const a = it.alloc();
    var out: std.ArrayList(u8) = .empty;
    try out.print(a, "{s} category \"{s}\": must be ", .{ if (count == 0) "bad" else "ambiguous", word });
    for (table, 0..) |s, i| {
        if (i > 0) try out.appendSlice(a, ", ");
        if (i == table.len - 1) try out.appendSlice(a, "or ");
        try out.appendSlice(a, s);
    }
    return it.failWord("TCL LOOKUP INDEX category", word, "{s}", .{out.items});
}

fn methodInfo(it: *Interp, map: *const Methods, what: []const u8, name: []const u8, usage_text: []const u8, args: []const Value) Error!Value {
    const a = it.alloc();
    if (args.len != 2) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"{s}\"", .{usage_text});
    const m = map.get(name);
    if (m == null or m.?.kind == .none) return it.failCode(try lookupCode(it, "METHOD", name), "unknown method \"{s}\"", .{name});
    if (eql(what, "methodtype")) return .{ .str = try implName(it, m.?) };
    if (eql(what, "definition")) {
        if (m.?.kind != .proc) return it.failCode(try lookupCode(it, "METHOD", name), "definition not available for this kind of method", .{});
        return value.newList(a, &.{ m.?.params, m.?.body });
    }
    if (m.?.kind != .forward) return it.failCode(try lookupCode(it, "METHOD", name), "prefix argument list not available for this kind of method", .{});
    return value.newList(a, m.?.forward);
}

/// The option of `info class variables` and `info object variables`:
/// `-private` gives the private variables of TIP 500.
const VarsOption = struct {
    private: bool,
    fn pick(self: VarsOption, plain: []const []const u8, private: []const []const u8) []const []const u8 {
        return if (self.private) private else plain;
    }
};

fn varsOption(it: *Interp, args: []const Value, use: []const u8) Error!VarsOption {
    if (args.len < 2) return .{ .private = false };
    // Tcl 8.6 has no option.
    if (!it.tcl9()) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"{s}\"", .{use[0..std.mem.indexOf(u8, use, " ?").?]});
    if (args.len > 2) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"{s}\"", .{use});
    const w = try it.str(args[1]);
    if (!eql(w, "-private")) return it.failCode("TCL OO BAD_ARG", "option \"{s}\" is not exactly \"-private\"", .{w});
    return .{ .private = true };
}

/// `-scope SCOPE` of `info class methods` (TIP 500): the methods of the
/// class or the object itself that are public, unexported, or private.
fn scopeList(it: *Interp, map: *const Methods, scope: []const u8) Error!Value {
    const a = it.alloc();
    const names = [_][]const u8{ "private", "public", "unexported" };
    var hit: ?usize = null;
    for (names, 0..) |n, i| {
        if (scope.len > 0 and std.mem.startsWith(u8, n, scope)) hit = i;
    }
    const k = hit orelse return it.failWord("TCL LOOKUP INDEX scope", scope, "bad scope \"{s}\": must be private, public, or unexported", .{scope});
    var out: std.ArrayList([]const u8) = .empty;
    for (map.keys(), map.values()) |name, m| {
        if (m.kind == .none) continue;
        const want = if (m.private) k == 0 else if (m.exported orelse byName(name)) k == 1 else k == 2;
        if (want) try out.append(a, name);
    }
    return strings(it, out.items);
}

fn methodList(it: *Interp, o: *Object, map: *const Methods, class_side: bool, opts: []const Value) Error!Value {
    const a = it.alloc();
    var all = false;
    var private = false;
    var local = false;
    var scope: ?[]const u8 = null;
    var i: usize = 0;
    while (i < opts.len) : (i += 1) {
        const w = try it.str(opts[i]);
        if (!it.tcl9()) {
            // Tcl 8.6.16 takes -all, -localprivate, and -private, or a
            // prefix of one of them.
            const names = [_][]const u8{ "-all", "-localprivate", "-private" };
            var hit: ?usize = null;
            var count: usize = 0;
            for (names, 0..) |n, j| {
                if (eql(n, w)) {
                    hit = j;
                    count = 1;
                    break;
                }
                if (std.mem.startsWith(u8, n, w)) {
                    hit = j;
                    count += 1;
                }
            }
            if (count != 1) return it.failWord("TCL LOOKUP INDEX option", w, "{s} option \"{s}\": must be -all, -localprivate, or -private", .{ if (count == 0) "bad" else "ambiguous", w });
            switch (hit.?) {
                0 => all = true,
                1 => local = true,
                else => private = true,
            }
            continue;
        }
        const names = [_][]const u8{ "-all", "-localprivate", "-private", "-scope" };
        var hit: ?usize = null;
        var count: usize = 0;
        for (names, 0..) |n, j| {
            if (eql(n, w)) {
                hit = j;
                count = 1;
                break;
            }
            if (w.len > 0 and std.mem.startsWith(u8, n, w)) {
                hit = j;
                count += 1;
            }
        }
        if (count != 1) return it.failWord("TCL LOOKUP INDEX option", w, "{s} option \"{s}\": must be -all, -localprivate, -private, or -scope", .{ if (count == 0) "bad" else "ambiguous", w });
        switch (hit.?) {
            0 => all = true,
            1 => local = true,
            2 => private = true,
            else => {
                i += 1;
                if (i >= opts.len) return it.failCode("TCL ARGUMENT MISSING", "missing option for -scope", .{});
                scope = try it.str(opts[i]);
            },
        }
    }
    if (scope) |sc| return scopeList(it, map, sc);
    // `-localprivate` with no `-all` gives the private methods that the
    // caller sees, and a script outside each method sees none.
    if (local and !all) return Value.empty;
    if (local) private = true;
    if (class_side) {
        var set: NameSet = .{};
        if (all) try set.addClass(a, o, 0) else for (map.values()) |m| try set.add(a, m);
        const out = try set.list(a, private);
        // With -all the names are sorted, as in Tcl.
        if (all) std.mem.sort([]const u8, out, {}, lessStr);
        return strings(it, out);
    }
    return strings(it, try methodNames(it, o, all, private));
}

pub fn infoObject(it: *Interp, argv: []const Value) Error!Value {
    const st = try state(it);
    const a = it.alloc();
    if (argv.len < 3) return it.wrongArgs("info object subcommand ?arg ...?");
    const subs86 = [_][]const u8{ "call", "class", "definition", "filters", "forward", "isa", "methods", "methodtype", "mixins", "namespace", "variables", "vars" };
    const subs91 = [_][]const u8{ "call", "class", "creationid", "definition", "filters", "forward", "isa", "methods", "methodtype", "mixins", "namespace", "properties", "variables", "vars" };
    const s = try pick(it, try it.str(argv[2]), if (it.tcl9()) &subs91 else &subs86);
    const args = argv[3..];
    if (!it.tcl9()) {
        // Tcl 8.6 checks the word count before it resolves the object. `isa`
        // has its own count and message below.
        const subs86x = [_][]const u8{ "call", "class", "definition", "filters", "forward", "methods", "methodtype", "mixins", "namespace", "variables", "vars" };
        const tails86 = [_][]const u8{ " methodName", " ?className?", " methodName", "", " methodName", " ?-option value ...?", " methodName", "", "", "", " ?pattern?" };
        var lo: usize = 1;
        var hi: usize = 1;
        if (eql(s, "call") or eql(s, "definition") or eql(s, "methodtype") or eql(s, "forward")) {
            lo = 2;
            hi = 2;
        } else if (eql(s, "class") or eql(s, "vars")) {
            hi = 2;
        } else if (eql(s, "methods")) {
            hi = std.math.maxInt(usize);
        }
        if (!eql(s, "isa") and (args.len < lo or args.len > hi)) {
            for (subs86x, tails86) |n, t| if (eql(n, s)) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"info object {s} objName{s}\"", .{ s, t });
        }
    } else if (args.len == 0) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"info object {s} objName{s}\"", .{ s, if (eql(s, "call")) " methodName" else if (eql(s, "properties")) " ?options...?" else if (eql(s, "creationid")) "" else " ?arg ...?" });
    if (eql(s, "properties")) return infoProps(it, try need(it, args[0]), true, args[1..]);
    if (eql(s, "creationid")) {
        if (args.len != 1) return it.wrongArgs("info object creationid objName");
        return .{ .int = @intCast((try need(it, args[0])).id) };
    }
    if (eql(s, "isa")) {
        if (args.len < 2) return it.wrongArgs("info object isa category objName ?arg ...?");
        const cats = [_][]const u8{ "class", "metaclass", "mixin", "object", "typeof" };
        const cat = try pickCat(it, try it.str(args[0]), &cats);
        const o = lookup(it, try it.str(args[1]));
        if (eql(cat, "object")) {
            if (args.len != 2) return it.wrongArgs("info object isa object objName");
            // An object in its destroy is still an object while its
            // command is there: the unset traces of its namespace see it,
            // as in Tcl (oo-11.8).
            return .{ .int = @intFromBool(o != null or hasObjCmd(it, try it.str(args[1]))) };
        }
        if (eql(cat, "class") or eql(cat, "metaclass")) {
            if (args.len != 2) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"info object isa {s} objName\"", .{cat});
            const x = o orelse return .{ .int = 0 };
            if (eql(cat, "class")) return .{ .int = @intFromBool(x.cls != null) };
            return .{ .int = @intFromBool(x.cls != null and inherits(x, st.class_class)) };
        }
        if (args.len != 3) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"info object isa {s} objName className\"", .{cat});
        const x = o orelse return .{ .int = 0 };
        const c = lookup(it, try it.str(args[2])) orelse return .{ .int = 0 };
        if (c.cls == null) return .{ .int = 0 };
        if (eql(cat, "mixin")) return .{ .int = @intFromBool(isMixed(x, c)) };
        return .{ .int = @intFromBool(inherits(x.class, c)) };
    }
    if (eql(s, "call") and args.len != 2) return it.wrongArgs("info object call objName methodName");
    const o = try need(it, args[0]);
    if (eql(s, "class")) {
        if (args.len == 1) return fullV(it, o.class);
        if (args.len != 2) return it.wrongArgs("info object class objName ?className?");
        const c = try needClass(it, args[1]);
        return .{ .int = @intFromBool(isA(o, c)) };
    }
    if (eql(s, "namespace")) return .{ .str = try std.mem.concat(a, u8, &.{ "::", o.ns }) };
    if (eql(s, "mixins")) return objNames(it, o.rd().mixins.items);
    if (eql(s, "filters")) return strings(it, o.rd().filters.items);
    if (eql(s, "variables")) return strings(it, (try varsOption(it, args, "info object variables objName ?-private?")).pick(o.rd().vars.items, o.rd().pvars.items));
    if (eql(s, "methods")) return methodList(it, o, &o.rd().methods, false, args[1..]);
    if (eql(s, "vars")) {
        const pat: []const u8 = if (args.len > 1) try it.str(args[1]) else "*";
        var out: std.ArrayList(Value) = .empty;
        for (try nsVars(it, o.ns)) |v| {
            if (cmds.globMatch(pat, v.str, false)) try out.append(a, v);
        }
        return value.wrapList(a, out.items);
    }
    if (eql(s, "call")) {
        var chain: std.ArrayList(Link) = .empty;
        var name = try it.str(args[1]);
        try chainOf(it, o, name, &chain, true);
        var real = false;
        for (chain.items) |l| {
            if (l.by == null) real = true;
        }
        if (!real) {
            chain = .empty;
            try chainOf(it, o, "unknown", &chain, false);
            name = "unknown";
        }
        return callList(it, o, chain.items, name, !real);
    }
    const name: []const u8 = if (args.len > 1) try it.str(args[1]) else "";
    return methodInfo(it, &o.rd().methods, s, name, try std.fmt.allocPrint(a, "info object {s} objName methodName", .{s}), args);
}

pub fn infoClass(it: *Interp, argv: []const Value) Error!Value {
    _ = try state(it);
    const a = it.alloc();
    if (argv.len < 3) return it.wrongArgs("info class subcommand ?arg ...?");
    const subs86 = [_][]const u8{ "call", "constructor", "definition", "destructor", "filters", "forward", "instances", "methods", "methodtype", "mixins", "subclasses", "superclasses", "variables" };
    const subs91 = [_][]const u8{ "call", "constructor", "definition", "definitionnamespace", "destructor", "filters", "forward", "instances", "methods", "methodtype", "mixins", "properties", "subclasses", "superclasses", "variables" };
    const subs: []const []const u8 = if (it.tcl9()) &subs91 else &subs86;
    // The words after the class name of each subcommand, for its usage.
    const tails = [_][]const u8{ " methodName", "", " methodName", " ?kind?", "", "", " methodName", " ?pattern?", " ?-option value ...?", " methodName", "", " ?options...?", " ?pattern?", "", "" };
    const s = try pick(it, try it.str(argv[2]), subs);
    const args = argv[3..];
    if (!it.tcl9()) {
        // Tcl 8.6 checks the word count before it resolves the class, so a
        // bad count wins over a name that is not an object.
        const subs86x = [_][]const u8{ "call", "constructor", "definition", "destructor", "filters", "forward", "instances", "methods", "methodtype", "mixins", "subclasses", "superclasses", "variables" };
        const tails86 = [_][]const u8{ " methodName", "", " methodName", "", "", " methodName", " ?pattern?", " ?-option value ...?", " methodName", "", " ?pattern?", "", "" };
        var lo: usize = 1;
        var hi: usize = 1;
        if (eql(s, "call") or eql(s, "definition") or eql(s, "methodtype") or eql(s, "forward")) {
            lo = 2;
            hi = 2;
        } else if (eql(s, "instances") or eql(s, "subclasses")) {
            hi = 2;
        } else if (eql(s, "methods")) {
            hi = std.math.maxInt(usize);
        }
        if (args.len < lo or args.len > hi) {
            for (subs86x, tails86) |n, t| if (eql(n, s)) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"info class {s} className{s}\"", .{ s, t });
        }
    } else {
        const two = eql(s, "call") or eql(s, "definition") or eql(s, "methodtype") or eql(s, "forward");
        const upto2 = eql(s, "definitionnamespace");
        if (args.len == 0 or (two and args.len != 2) or (upto2 and args.len > 2)) {
            for (subs91, tails) |n, t| if (eql(n, s)) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"info class {s} className{s}\"", .{ s, t });
        }
    }
    const o = lookup(it, try it.str(args[0])) orelse return it.failCode(try lookupCode(it, "OBJECT", try it.str(args[0])), "{s} does not refer to an object", .{try it.str(args[0])});
    const cls = o.cls orelse return it.failCode(try lookupCode(it, "CLASS", try it.str(args[0])), "\"{s}\" is not a class", .{try it.str(args[0])});
    if (eql(s, "superclasses")) return objNames(it, cls.supers.items);
    if (eql(s, "properties")) return infoProps(it, o, false, args[1..]);
    if (eql(s, "definitionnamespace")) {
        const inst = if (args.len == 2) try defKind(it, args[1]) else false;
        const space = (if (inst) cls.def_inst else cls.def_class) orelse return Value.empty;
        return .{ .str = try std.fmt.allocPrint(a, "::{s}", .{space}) };
    }
    if (eql(s, "mixins")) return objNames(it, cls.mixins.items);
    if (eql(s, "filters")) return strings(it, cls.filters.items);
    if (eql(s, "variables")) return strings(it, (try varsOption(it, args, "info class variables className ?-private?")).pick(cls.vars.items, cls.pvars.items));
    if (eql(s, "subclasses") or eql(s, "instances")) {
        // The objects and the classes that mix the class in are users too:
        // an object by the time of its mixin, a class after the subclasses.
        var list: std.ArrayList(*const Object) = .empty;
        if (eql(s, "instances")) {
            var k: usize = 0;
            for (cls.instances.slots.items) |slot| {
                const x = slot orelse continue;
                while (k < cls.mixed.items.len and cls.mixed.items[k].before <= x.id) : (k += 1) try list.append(a, cls.mixed.items[k].obj);
                try list.append(a, x);
            }
            for (cls.mixed.items[k..]) |e| try list.append(a, e.obj);
        } else {
            for (cls.subs.items) |x| try list.append(a, x);
            for (cls.mixed_subs.items) |x| try list.append(a, x);
        }
        var out: std.ArrayList(Value) = .empty;
        for (list.items) |x| {
            if (x.dead) continue;
            const n = try full(it, x);
            if (args.len > 1 and !cmds.globMatch(try it.str(args[1]), n, false)) continue;
            try out.append(a, .{ .str = n });
        }
        return value.wrapList(a, out.items);
    }
    if (eql(s, "methods")) return methodList(it, o, &cls.methods, true, args[1..]);
    if (eql(s, "constructor")) {
        const m = cls.ctor orelse return Value.empty;
        if (m.kind != .proc) return it.failCode("TCL OO METHOD_TYPE", "definition not available for this kind of method", .{});
        return value.newList(a, &.{ m.params, m.body });
    }
    if (eql(s, "destructor")) {
        const m = cls.dtor orelse return Value.empty;
        return m.body;
    }
    if (eql(s, "call")) {
        if (args.len != 2) return it.wrongArgs("info class call className methodName");
        var chain: std.ArrayList(Link) = .empty;
        const name = try it.str(args[1]);
        var filters: std.ArrayList(Filter) = .empty;
        var seen: std.ArrayList([]const u8) = .empty;
        try classFilters(a, o, &seen, &filters, 0, 1);
        try classFilters(a, o, &seen, &filters, 0, 2);
        for (filters.items) |f| try instanceLinks(a, o, f.name, &chain, f.by, .all);
        const before = chain.items.len;
        try instanceLinks(a, o, name, &chain, null, .{ .public = true });
        if (chain.items.len == before) {
            try instanceLinks(a, o, "unknown", &chain, null, .all);
            return callList(it, o, chain.items, "unknown", true);
        }
        return callList(it, o, chain.items, name, false);
    }
    const name: []const u8 = if (args.len > 1) try it.str(args[1]) else "";
    return methodInfo(it, &cls.methods, s, name, try std.fmt.allocPrint(a, "info class {s} className methodName", .{s}), args);
}
