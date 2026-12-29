//! The check of a component against a world of a WIT text
//! (docs/dev/wasm-component.md).
//!
//! The text is of the author of the script, and the component can be of a
//! stranger. The check allows a component whose imports are all in the
//! world, and that has each export of the world, all with equal types.
//!
//! 1. `wit.zig` parses the text.
//! 2. `checkTypes` visits each type of the text one time, in depth first
//!    order. It finds a name with no definition, and a type inside itself.
//! 3. `gather` makes one list of the imports and one of the exports, also
//!    of the worlds of the `include` lines.
//! 4. `same` compares a type of the text with a type of the component. The
//!    decoder keeps equal types one time, so a definition of the text is
//!    equal to one number of the component at most. The check keeps this
//!    number, and compares each definition one time. The time grows with
//!    the size of the two files.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Allocator = std.mem.Allocator;
const component = @import("component.zig");
const Component = component.Component;
const wit = @import("wit.zig");

pub const Error = error{
    /// The text is wrong.
    Wit,
    /// The component does not match the world.
    World,
    /// The world has a part that ztcl does not support.
    Unsupported,
    OutOfMemory,
};

/// The levels of types inside types, with the names between them.
const max_depth = 200;
/// The names in one message.
const max_shown = 20;

/// A function of the world, and the scope of the names in its types.
const Item = struct { func: wit.Func, scope: *const wit.Iface };
const Items = std.StringArrayHashMapUnmanaged(Item);

pub const Check = struct {
    /// An arena.
    a: Allocator,
    c: *const Component,
    /// The cause of an error.
    msg: []const u8 = "",

    ifaces: wit.Ifaces = .empty,
    worlds: wit.Worlds = .empty,
    /// The levels below each checked definition. 0 means that the check is
    /// not at its end yet.
    levels: std.AutoHashMapUnmanaged(*const wit.Def, u32) = .empty,
    imports: Items = .empty,
    iface_imports: std.StringArrayHashMapUnmanaged([]const u8) = .empty,
    exports: Items = .empty,
    joined: std.AutoArrayHashMapUnmanaged(*const wit.World, void) = .empty,
    /// The type of the component that is equal to a definition.
    equal: std.AutoHashMapUnmanaged(*const wit.Def, component.Ty) = .empty,
    /// The place in the function that `same` compares.
    place: std.ArrayList([]const u8) = .empty,

    fn fail(k: *Check, e: Error, comptime fmt: []const u8, args: anytype) Error {
        k.msg = try std.fmt.allocPrint(k.a, fmt, args);
        return e;
    }

    /// Checks the component against the world `world` of `text`. An empty
    /// name means the only world of the text.
    pub fn run(k: *Check, text: []const u8, world: []const u8) Error!void {
        var diag: wit.Diag = .{};
        k.parse(text, &diag) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Syntax => return k.fail(error.Wit, "line {d}: {s}{s}", .{ diag.line, diag.msg, try k.near(diag.near) }),
        };
        for (k.ifaces.values()) |it| try k.checkTypes(it);
        for (k.worlds.values()) |w| {
            try k.checkTypes(&w.scope);
            for (w.exports.values()) |f| try k.checkFunc(&w.scope, f);
        }
        const w = try k.pick(world);
        try k.gather(w, 0);
        try k.compare(w.scope.name);
    }

    fn parse(k: *Check, text: []const u8, diag: *wit.Diag) wit.Error!void {
        const toks = try wit.lex(k.a, text, diag);
        const pkg = wit.package(toks) orelse {
            diag.* = .{ .msg = "the text has no \"package\" line", .line = 1 };
            return error.Syntax;
        };
        var p: wit.Parser = .{ .a = k.a, .text = text, .toks = toks, .pkg = pkg, .ifaces = &k.ifaces, .worlds = &k.worlds, .diag = diag };
        try p.file();
    }

    /// The text at an error: the end, or at most 40 printed characters.
    fn near(k: *Check, s: []const u8) Error![]const u8 {
        if (s.len == 0) return "";
        if (!std.ascii.isPrint(s[0])) return std.fmt.allocPrint(k.a, " at the byte 0x{x:0>2}", .{s[0]});
        return std.fmt.allocPrint(k.a, " at \"{s}\"", .{s[0..@min(s.len, 40)]});
    }

    fn pick(k: *Check, name: []const u8) Error!*const wit.World {
        const all = k.worlds.values();
        if (name.len == 0) {
            if (all.len == 1) return all[0];
            if (all.len == 0) return k.fail(error.Wit, "the text has no world", .{});
            return k.fail(error.Wit, "the text has {d} worlds, so -world must have the name of one: {s}", .{ all.len, try k.worldNames() });
        }
        for (all) |w| if (std.mem.eql(u8, w.scope.name, name)) return w;
        return k.fail(error.Wit, "the text has no world \"{s}\". It has: {s}", .{ name, try k.worldNames() });
    }

    fn worldNames(k: *Check) Error![]const u8 {
        var names: List = .{};
        for (k.worlds.values()) |w| try names.add(k.a, w.scope.name);
        return names.text(k.a);
    }

    // ---- The types of the text ----

    fn checkTypes(k: *Check, it: *const wit.Iface) Error!void {
        for (it.uses.keys()) |n| _ = try k.find(it, n);
        for (it.defs.values()) |*d| _ = try k.checkDef(it, d, 1);
        for (it.funcs.values()) |f| try k.checkFunc(it, f);
    }

    fn checkFunc(k: *Check, it: *const wit.Iface, f: wit.Func) Error!void {
        for (f.params) |p| _ = try k.checkType(it, p.ty, 1);
        if (f.result) |t| _ = try k.checkType(it, t, 1);
    }

    fn find(k: *Check, it: *const wit.Iface, n: []const u8) Error!wit.Ref {
        if (wit.resolve(&k.ifaces, it, n)) |r| return r;
        const why = if (k.longChain(it, n)) std.fmt.comptimePrint(" within {d} \"use\" lines", .{wit.max_uses}) else "";
        return k.fail(error.Wit, "\"{s}\" has no type \"{s}\"{s}", .{ it.id, n, why });
    }

    /// True when the `use` lines of the name go on after `max_uses` of them.
    fn longChain(k: *Check, it: *const wit.Iface, n: []const u8) bool {
        var at = it;
        var nm = n;
        for (0..wit.max_uses + 1) |_| {
            const u = at.uses.get(nm) orelse return false;
            at = k.ifaces.get(u.iface) orelse return false;
            nm = u.name;
        }
        return true;
    }

    /// The levels of a definition and of the types in it.
    fn checkDef(k: *Check, it: *const wit.Iface, d: *const wit.Def, depth: u32) Error!u32 {
        if (k.levels.get(d)) |n| {
            if (n == 0) return k.fail(error.Wit, "a type of \"{s}\" has itself inside", .{it.id});
            return n;
        }
        try k.levels.put(k.a, d, 0);
        var n: u32 = 0;
        switch (d.*) {
            .alias => |t| n = try k.checkType(it, t, depth + 1),
            .record => |fs| for (fs) |f| {
                n = @max(n, try k.checkType(it, f.ty, depth + 1));
            },
            .variant => |cs| for (cs) |c| if (c.ty) |t| {
                n = @max(n, try k.checkType(it, t, depth + 1));
            },
            .@"enum", .flags, .resource => {},
        }
        try k.levels.put(k.a, d, n + 1);
        return n + 1;
    }

    fn checkType(k: *Check, it: *const wit.Iface, t: wit.Type, depth: u32) Error!u32 {
        if (depth > max_depth) return k.fail(error.Wit, "the types nest more than 200 levels", .{});
        const n: u32 = switch (t) {
            .prim, .string => 0,
            .list, .option => |e| try k.checkType(it, e.*, depth + 1),
            .stream, .future => |e| if (e) |x| try k.checkType(it, x.*, depth + 1) else 0,
            .result => |r| @max(
                if (r.ok) |x| try k.checkType(it, x.*, depth + 1) else 0,
                if (r.err) |x| try k.checkType(it, x.*, depth + 1) else 0,
            ),
            .tuple => |ts| blk: {
                var most: u32 = 0;
                for (ts) |x| most = @max(most, try k.checkType(it, x, depth + 1));
                break :blk most;
            },
            .handle, .named => |name| blk: {
                const r = try k.find(it, name);
                break :blk try k.checkDef(r.iface, r.def, depth + 1);
            },
        };
        if (depth + n > max_depth) return k.fail(error.Wit, "the types nest more than 200 levels", .{});
        return n + 1;
    }

    // ---- The world ----

    fn gather(k: *Check, w: *const wit.World, depth: u32) Error!void {
        if (k.joined.contains(w)) return;
        if (depth > max_depth) return k.fail(error.Wit, "the \"include\" lines nest more than 200 levels", .{});
        try k.joined.put(k.a, w, {});
        if (w.export_iface) |n| return k.fail(error.Unsupported, "the world \"{s}\" exports the interface \"{s}\"", .{ w.scope.name, n });
        for (w.scope.funcs.keys(), w.scope.funcs.values()) |n, f| try k.addItem(&k.imports, n, .{ .func = f, .scope = &w.scope });
        for (w.exports.keys(), w.exports.values()) |n, f| try k.addItem(&k.exports, n, .{ .func = f, .scope = &w.scope });
        for (w.ifaces.keys(), w.ifaces.values()) |n, id| {
            if (!k.ifaces.contains(id)) return k.fail(error.Wit, "the text has no interface \"{s}\"", .{id});
            if (k.iface_imports.get(n)) |old| if (!std.mem.eql(u8, old, id)) return k.twoWorlds(n);
            try k.iface_imports.put(k.a, n, id);
        }
        for (w.includes.items) |id| {
            const x = k.worlds.get(id) orelse return k.fail(error.Wit, "the text has no world \"{s}\"", .{id});
            try k.gather(x, depth + 1);
        }
    }

    fn addItem(k: *Check, items: *Items, name: []const u8, item: Item) Error!void {
        if (items.contains(name)) return k.twoWorlds(name);
        try items.put(k.a, name, item);
    }

    fn twoWorlds(k: *Check, name: []const u8) Error {
        return k.fail(error.Wit, "two worlds of the \"include\" lines have the name \"{s}\"", .{name});
    }

    fn importOf(k: *Check, imp: component.Import) ?Item {
        if (imp.module.len == 0) return k.imports.get(imp.name);
        const it = k.ifaces.get(k.iface_imports.get(imp.module) orelse return null).?;
        return .{ .func = it.funcs.get(imp.name) orelse return null, .scope = it };
    }

    fn compare(k: *Check, world: []const u8) Error!void {
        const c = k.c;
        var extra: List = .{};
        for (c.imports.items) |imp| if (k.importOf(imp) == null) try extra.add(k.a, try nameOf(k.a, imp));
        if (extra.count > 0) return k.fail(error.World, "the component imports what the world \"{s}\" does not have: {s}", .{ world, try extra.text(k.a) });
        var missing: List = .{};
        for (k.exports.keys()) |n| if (c.findExport(n) == null) try missing.add(k.a, n);
        if (missing.count > 0) return k.fail(error.World, "the component does not export what the world \"{s}\" has: {s}", .{ world, try missing.text(k.a) });
        for (c.imports.items) |imp| try k.func("import", try nameOf(k.a, imp), k.importOf(imp).?, c.funcs.items[imp.type], world);
        for (k.exports.keys(), k.exports.values()) |n, item| try k.func("export", n, item, c.funcs.items[c.findExport(n).?.func.type], world);
    }

    // ---- The types of a function ----

    fn func(k: *Check, kind: []const u8, name: []const u8, item: Item, f: component.FuncDef, world: []const u8) Error!void {
        if (item.func.is_async) return k.fail(error.Unsupported, "the world \"{s}\" has the async function \"{s}\"", .{ world, name });
        const both = k.funcDiff(item, f) catch |e| switch (e) {
            error.Handle => return k.fail(error.Unsupported, "the function \"{s}\" of the world \"{s}\" has a resource, a stream, or a future", .{ name, world }),
            error.OutOfMemory => return error.OutOfMemory,
        } orelse return;
        var at: std.ArrayList(u8) = .empty;
        for (k.place.items) |s| {
            if (at.items.len > 0) try at.appendSlice(k.a, ", ");
            try at.appendSlice(k.a, s);
        }
        return k.fail(error.World, "the {s} \"{s}\" has another type than in the world \"{s}\": {s}: the component has {s}, and the world has {s}", .{ kind, name, world, at.items, both.got, both.want });
    }

    /// The two sides of the first difference.
    const Diff = struct { got: []const u8, want: []const u8 };
    const SameError = error{ Handle, OutOfMemory };

    fn funcDiff(k: *Check, item: Item, f: component.FuncDef) SameError!?Diff {
        k.place.clearRetainingCapacity();
        const want = item.func.params;
        for (want, 0..) |p, i| {
            try k.push("parameter", p.name);
            if (i >= f.params.len) return .{ .got = "none", .want = "one" };
            if (!std.mem.eql(u8, p.name, f.params[i].name)) return .{ .got = try k.quoted(f.params[i].name), .want = try k.quoted(p.name) };
            if (try k.same(item.scope, p.ty, f.params[i].ty)) |d| return d;
            _ = k.place.pop();
        }
        if (f.params.len > want.len) {
            try k.push("parameter", f.params[want.len].name);
            return .{ .got = "one", .want = "none" };
        }
        try k.place.append(k.a, "result");
        return k.sameOpt(item.scope, item.func.result, f.result);
    }

    fn push(k: *Check, kind: []const u8, name: []const u8) Allocator.Error!void {
        try k.place.append(k.a, try std.fmt.allocPrint(k.a, "{s} \"{s}\"", .{ kind, name }));
    }

    fn quoted(k: *Check, s: []const u8) Allocator.Error![]const u8 {
        return std.fmt.allocPrint(k.a, "\"{s}\"", .{s});
    }

    fn sameOpt(k: *Check, it: *const wit.Iface, t: ?wit.Type, ty: ?component.Ty) SameError!?Diff {
        if (t == null and ty == null) return null;
        if (t != null and ty != null) return k.same(it, t.?, ty.?);
        return .{
            .got = if (ty) |x| kindName(k.c.defs.items[x].kind) else "no value",
            .want = if (t) |x| k.wantName(it, x) else "no value",
        };
    }

    /// Null when the two types are equal. The depth is the depth of the type
    /// of the component, because the names of the text need no level.
    fn same(k: *Check, scope: *const wit.Iface, first: wit.Type, ty: component.Ty) SameError!?Diff {
        const got = k.c.defs.items[ty].kind;
        var it = scope;
        var t = first;
        var def: ?*const wit.Def = null;
        while (t == .named) {
            const r = wit.resolve(&k.ifaces, it, t.named).?;
            if (k.equal.get(r.def)) |x| if (x == ty) return null;
            def = def orelse r.def;
            if (r.def.* != .alias) {
                const d = try k.sameDef(r.iface, r.def, got);
                if (d == null) {
                    try k.equal.put(k.a, r.def, ty);
                    try k.equal.put(k.a, def.?, ty);
                }
                return d;
            }
            it = r.iface;
            t = r.def.alias;
        }
        const d: ?Diff = switch (t) {
            .named => unreachable,
            .handle, .stream, .future => return error.Handle,
            .prim => |p| if (got == .prim and std.mem.eql(u8, @tagName(got.prim), @tagName(p))) null else k.other(it, t, got),
            .string => if (got == .prim and got.prim == .string) null else k.other(it, t, got),
            .list => |e| if (got != .list) k.other(it, t, got) else try k.inside("item", it, e.*, got.list),
            .option => |e| if (got != .option) k.other(it, t, got) else try k.inside("value of the option", it, e.*, got.option),
            .result => |r| blk: {
                if (got != .result) break :blk k.other(it, t, got);
                if (try k.inside("ok", it, if (r.ok) |x| x.* else null, got.result.ok)) |d| break :blk d;
                break :blk try k.inside("error", it, if (r.err) |x| x.* else null, got.result.err);
            },
            .tuple => |ts| blk: {
                if (got != .tuple) break :blk k.other(it, t, got);
                if (got.tuple.len != ts.len) break :blk .{ .got = try k.many(got.tuple.len, "values"), .want = try k.many(ts.len, "values") };
                for (ts, got.tuple, 0..) |x, y, i| {
                    if (try k.inside(try std.fmt.allocPrint(k.a, "value {d}", .{i}), it, x, y)) |d| break :blk d;
                }
                break :blk null;
            },
        };
        if (d == null) if (def) |x| try k.equal.put(k.a, x, ty);
        return d;
    }

    fn sameDef(k: *Check, it: *const wit.Iface, def: *const wit.Def, got: component.Kind) SameError!?Diff {
        switch (def.*) {
            .alias => unreachable,
            .resource => return error.Handle,
            .record => |fs| {
                if (got != .record) return k.otherDef(def, got);
                for (fs, 0..) |f, i| {
                    const have = if (i < got.record.len) got.record[i].name else return try k.lacks("field", f.name);
                    if (!std.mem.eql(u8, have, f.name)) return .{ .got = try k.named("the field", have), .want = try k.named("the field", f.name) };
                }
                if (got.record.len > fs.len) return try k.tooMany("field", got.record[fs.len].name);
                for (fs, got.record) |f, x| {
                    try k.push("field", f.name);
                    if (try k.same(it, f.ty, x.ty)) |d| return d;
                    _ = k.place.pop();
                }
            },
            .variant => |cs| {
                if (got != .variant) return k.otherDef(def, got);
                for (cs, 0..) |f, i| {
                    const have = if (i < got.variant.len) got.variant[i].name else return try k.lacks("case", f.name);
                    if (!std.mem.eql(u8, have, f.name)) return .{ .got = try k.named("the case", have), .want = try k.named("the case", f.name) };
                }
                if (got.variant.len > cs.len) return try k.tooMany("case", got.variant[cs.len].name);
                for (cs, got.variant) |f, x| {
                    try k.push("case", f.name);
                    if (try k.sameOpt(it, f.ty, x.ty)) |d| return d;
                    _ = k.place.pop();
                }
            },
            .@"enum" => |ns| return if (got != .@"enum") k.otherDef(def, got) else k.sameNames("case", ns, got.@"enum"),
            .flags => |ns| return if (got != .flags) k.otherDef(def, got) else k.sameNames("flag", ns, got.flags),
        }
        return null;
    }

    fn sameNames(k: *Check, comptime what: []const u8, want: []const []const u8, got: []const []const u8) SameError!?Diff {
        for (want, 0..) |n, i| {
            if (i >= got.len) return try k.lacks(what, n);
            if (!std.mem.eql(u8, n, got[i])) return .{ .got = try k.named("the " ++ what, got[i]), .want = try k.named("the " ++ what, n) };
        }
        return if (got.len > want.len) try k.tooMany(what, got[want.len]) else null;
    }

    fn inside(k: *Check, where: []const u8, it: *const wit.Iface, t: ?wit.Type, ty: ?component.Ty) SameError!?Diff {
        try k.place.append(k.a, where);
        if (try k.sameOpt(it, t, ty)) |d| return d;
        _ = k.place.pop();
        return null;
    }

    fn named(k: *Check, what: []const u8, name: []const u8) Allocator.Error![]const u8 {
        return std.fmt.allocPrint(k.a, "{s} \"{s}\"", .{ what, name });
    }

    fn many(k: *Check, n: usize, what: []const u8) Allocator.Error![]const u8 {
        return std.fmt.allocPrint(k.a, "{d} {s}", .{ n, what });
    }

    fn lacks(k: *Check, comptime what: []const u8, name: []const u8) Allocator.Error!Diff {
        return .{ .got = try k.named("no " ++ what, name), .want = "it" };
    }

    fn tooMany(k: *Check, comptime what: []const u8, name: []const u8) Allocator.Error!Diff {
        return .{ .got = try k.named("the " ++ what, name), .want = "no such " ++ what };
    }

    fn other(k: *Check, it: *const wit.Iface, t: wit.Type, got: component.Kind) Diff {
        return .{ .got = kindName(got), .want = k.wantName(it, t) };
    }

    fn otherDef(_: *Check, def: *const wit.Def, got: component.Kind) Diff {
        return .{ .got = kindName(got), .want = @tagName(def.*) };
    }

    fn wantName(k: *Check, scope: *const wit.Iface, first: wit.Type) []const u8 {
        var it = scope;
        var t = first;
        while (t == .named) {
            const r = wit.resolve(&k.ifaces, it, t.named).?;
            if (r.def.* != .alias) return @tagName(r.def.*);
            it = r.iface;
            t = r.def.alias;
        }
        return if (t == .prim) @tagName(t.prim) else @tagName(t);
    }
};

/// The name of an import, for a message.
pub fn nameOf(a: Allocator, i: component.Import) Allocator.Error![]const u8 {
    return if (i.module.len == 0) i.name else std.fmt.allocPrint(a, "{s} {s}", .{ i.module, i.name });
}

fn kindName(kind: component.Kind) []const u8 {
    return if (kind == .prim) @tagName(kind.prim) else @tagName(kind);
}

/// Names for a message: at most 20, and the count of the rest.
const List = struct {
    out: std.ArrayList(u8) = .empty,
    count: usize = 0,

    fn add(l: *List, a: Allocator, name: []const u8) Allocator.Error!void {
        l.count += 1;
        if (l.count > max_shown) return;
        if (l.count > 1) try l.out.appendSlice(a, ", ");
        try l.out.append(a, '"');
        try l.out.appendSlice(a, name);
        try l.out.append(a, '"');
    }

    fn text(l: *List, a: Allocator) Allocator.Error![]const u8 {
        if (l.count > max_shown) try l.out.appendSlice(a, try std.fmt.allocPrint(a, ", and {d} more", .{l.count - max_shown}));
        return l.out.items;
    }
};
