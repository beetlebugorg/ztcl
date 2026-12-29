//! The property test of the capabilities of a tree of interpreters.
//!
//! Each round starts a root with a random set of capabilities, then
//! runs random steps: `interp create` (safe and normal, from the root,
//! from inside a child, and through `interp invokehidden`, to a depth of
//! 4), `interp expose`, `interp hide`, `interp alias`, `interp delete`,
//! and `load {} Tk`. A step may fail; after each one the checker walks
//! the tree. For each child, the capabilities that it has (visible and
//! hidden) are a subset of the reach of its parent, and so is the need
//! of each command, visible and hidden. An alias counts as the command
//! that it reaches when its target is the child or a child of it: the
//! commands of the levels above are the gift of a parent.
//!
//! The need of a native command comes from a table: the capabilities
//! whose `allow` registers its function. A command whose function a
//! root with no capability has needs nothing.
//!
//! Both rules of a safe child run: the rule of Tcl (the default) and
//! `-strict` (`Interp.safe_strict` at the root, or `interp create -safe
//! -strict`). In a safe child, a visible command of a capability is one
//! of the visible commands of the safe interpreter of Tcl, not with
//! `-strict`, or one that `interp expose` gave with its capability.
//!
//! The unit test runs fixed seeds. `zig build captree -Dcaptree-seeds=N`
//! runs N seeds.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("ztcl.zig");
const child_mod = @import("child.zig");
const Interp = tcl.Interp;
const Cap = tcl.interp.Capability;
const Command = tcl.interp.Command;

/// The capabilities of a random root. `interp` is always on, so the
/// tree grows.
const pool = [_]Cap{ .package, .clock, .channels, .file, .event, .socket, .exec, .random, .env, .meter, .embedded };

const Table = std.AutoHashMapUnmanaged(usize, u64);

fn fnKey(c: *const Command) ?usize {
    return switch (c.impl) {
        .native => |f| @intFromPtr(f),
        .proc => null,
    };
}

/// The table of needs: for each function of a native command, the
/// capabilities whose `allow` registers it. Functions of a root with no
/// capability are not in it.
fn buildTable(a: std.mem.Allocator) !Table {
    var base: std.AutoHashMapUnmanaged(usize, void) = .empty;
    defer base.deinit(a);
    {
        var it: Interp = undefined;
        try it.init(a);
        defer it.deinit();
        try it.allow(@backingInt(Cap.interp));
        var iter = it.commands.iterator();
        while (iter.next()) |e| if (fnKey(e.value_ptr.*)) |k| try base.put(a, k, {});
    }
    var t: Table = .empty;
    for (pool) |cap| {
        var it: Interp = undefined;
        try it.init(a);
        defer it.deinit();
        try it.allow(@backingInt(Cap.interp) | @backingInt(cap));
        var iter = it.commands.iterator();
        while (iter.next()) |e| {
            const k = fnKey(e.value_ptr.*) orelse continue;
            if (base.contains(k)) continue;
            const g = try t.getOrPut(a, k);
            if (!g.found_existing) g.value_ptr.* = 0;
            g.value_ptr.* |= @backingInt(cap);
        }
    }
    return t;
}

fn reach(x: *const Interp) u64 {
    return x.capabilities | x.hidden_caps;
}

fn inTree(top: *const Interp, x: *const Interp) bool {
    var cur: ?*const Interp = x;
    while (cur) |c| : (cur = c.parent) if (c == top) return true;
    return false;
}

const Fail = error{CapabilityLeak};

/// Checks that the command `c` of `x` needs no capability beyond `top`,
/// the reach of the parent of `x`.
fn checkCommand(t: *const Table, x: *Interp, name: []const u8, c: *const Command, top: u64) Fail!void {
    if (c.needs & ~top != 0) {
        std.debug.print("{s}: needs {x}, parent reach {x}\n", .{ name, c.needs, top });
        return error.CapabilityLeak;
    }
    if (fnKey(c)) |k| if (t.get(k)) |any| if (any & top == 0) {
        std.debug.print("{s}: needs one of {x}, parent reach {x}\n", .{ name, any, top });
        return error.CapabilityLeak;
    };
    if (child_mod.aliasOfCommand(c)) |al| {
        if (al.target == x or !inTree(x, al.target)) return;
        if (al.words.len == 0) return;
        const tname = al.target.str(al.words[0]) catch return;
        const full = std.mem.trimStart(u8, tname, ":");
        if (al.target.commands.get(full)) |tc| try checkCommand(t, al.target, full, tc, top);
    }
}

/// Walks the tree under `p` and checks each child.
fn checkTree(t: *const Table, p: *Interp) Fail!void {
    var iter = p.children.iterator();
    while (iter.next()) |e| {
        const x = e.value_ptr.*.it;
        const top = reach(p);
        if (reach(x) & ~top != 0) {
            std.debug.print("{s}: reach {x}, parent reach {x}\n", .{ e.key_ptr.*, reach(x), top });
            return error.CapabilityLeak;
        }
        var ci = x.commands.iterator();
        while (ci.next()) |c| {
            try checkCommand(t, x, c.key_ptr.*, c.value_ptr.*, top);
            // A visible command of a capability in a safe child: one of
            // the safe interpreter of Tcl (not with -strict), or one that
            // `interp expose` gave with its capability.
            const need = c.value_ptr.*.needs;
            if (x.is_safe and need != 0 and need & ~x.capabilities != 0 and (x.safe_strict or !@import("childsafe.zig").tcl_visible.has(c.key_ptr.*))) {
                std.debug.print("{s}: visible in a safe child{s}, needs {x}\n", .{ c.key_ptr.*, if (x.safe_strict) " (strict)" else "", need });
                return error.CapabilityLeak;
            }
        }
        var hi = x.hidden.iterator();
        while (hi.next()) |c| try checkCommand(t, x, c.key_ptr.*, c.value_ptr.*, top);
        try checkTree(t, x);
    }
}

/// A random word of the Tcl list `v`, or null.
fn pick(it: *Interp, r: std.Random, script: []const u8) ?[]const u8 {
    const v = it.eval(script) catch return null;
    const items = it.list(v) catch return null;
    if (items.len == 0) return null;
    return it.str(items[r.uintLessThan(usize, items.len)]) catch null;
}

/// One round: a root with random capabilities and `steps` random steps.
pub fn round(a: std.mem.Allocator, t: *const Table, seed: u64, steps: usize) !void {
    var prng = std.Random.DefaultPrng.init(seed);
    const r = prng.random();
    var it: Interp = undefined;
    try it.init(a);
    defer it.deinit();
    var caps: u64 = @backingInt(Cap.interp);
    for (pool) |c| if (r.boolean()) {
        caps |= @backingInt(c);
    };
    try it.allow(caps);
    // The rule of the safe children: of Tcl, or strict for the whole tree.
    it.safe_strict = r.uintLessThan(u8, 4) == 0;
    var paths: std.ArrayList([]const u8) = .empty;
    defer {
        for (paths.items) |p| a.free(p);
        paths.deinit(a);
    }
    try paths.append(a, try a.dupe(u8, ""));
    var n: usize = 0;
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(a);
    for (0..steps) |_| {
        n += 1;
        const p = paths.items[r.uintLessThan(usize, paths.items.len)];
        const depth = std.mem.count(u8, p, " ") + @intFromBool(p.len > 0);
        const safe: []const u8 = switch (r.uintLessThan(u8, 4)) {
            0, 1 => "",
            2 => "-safe ",
            else => "-safe -strict ",
        };
        buf.clearRetainingCapacity();
        var new_path: ?[]const u8 = null;
        const step = r.uintLessThan(u8, 10);
        switch (step) {
            // `interp create` from the root, from inside the child, and
            // through a hidden `interp`.
            0, 1, 2 => {
                if (depth >= 4) continue;
                const name = try std.fmt.allocPrint(a, "n{d}", .{n});
                defer a.free(name);
                new_path = if (p.len == 0) try a.dupe(u8, name) else try std.fmt.allocPrint(a, "{s} {s}", .{ p, name });
                if (step == 0 or p.len == 0) {
                    try buf.print(a, "interp create {s}{{{s}}}", .{ safe, new_path.? });
                } else if (step == 1) {
                    try buf.print(a, "interp eval {{{s}}} {{interp create {s}{s}}}", .{ p, safe, name });
                } else {
                    try buf.print(a, "interp invokehidden {{{s}}} interp create {s}{s}", .{ p, safe, name });
                }
            },
            // `interp expose` of a hidden command, by the root or by the
            // parent of the child.
            3, 4 => {
                if (p.len == 0) continue;
                const name = pick(&it, r, try std.fmt.allocPrint(it.alloc(), "interp hidden {{{s}}}", .{p})) orelse continue;
                const cut = std.mem.lastIndexOfScalar(u8, p, ' ');
                if (step == 4 and cut != null) {
                    try buf.print(a, "interp eval {{{s}}} {{interp expose {s} {{{s}}}}}", .{ p[0..cut.?], p[cut.? + 1 ..], name });
                } else try buf.print(a, "interp expose {{{s}}} {{{s}}}", .{ p, name });
            },
            5 => {
                if (p.len == 0) continue;
                const name = pick(&it, r, try std.fmt.allocPrint(it.alloc(), "interp eval {{{s}}} {{info commands}}", .{p})) orelse continue;
                try buf.print(a, "interp hide {{{s}}} {{{s}}}", .{ p, name });
            },
            // An alias from a child to any interpreter of the tree.
            6, 7 => {
                const q = paths.items[r.uintLessThan(usize, paths.items.len)];
                const cmd = pick(&it, r, try std.fmt.allocPrint(it.alloc(), "interp eval {{{s}}} {{info commands}}", .{q})) orelse continue;
                if (r.boolean() and q.len > 0) {
                    const hid = pick(&it, r, try std.fmt.allocPrint(it.alloc(), "interp hidden {{{s}}}", .{q})) orelse continue;
                    try buf.print(a, "interp alias {{{s}}} a{d} {{{s}}} {{{s}}}", .{ p, n, q, hid });
                } else try buf.print(a, "interp alias {{{s}}} a{d} {{{s}}} {{{s}}}", .{ p, n, q, cmd });
            },
            8 => try buf.print(a, "interp eval {{{s}}} {{load {{}} Tk}}", .{p}),
            else => {
                if (p.len == 0 or r.uintLessThan(u8, 3) != 0) continue;
                try buf.print(a, "interp delete {{{s}}}", .{p});
            },
        }
        const ok = if (it.eval(buf.items)) |_| true else |_| false;
        if (ok) {
            if (new_path) |np| try paths.append(a, np);
            if (step == 9) {
                var i: usize = 0;
                while (i < paths.items.len) {
                    const q = paths.items[i];
                    if (std.mem.eql(u8, q, p) or (std.mem.startsWith(u8, q, p) and q.len > p.len and q[p.len] == ' ')) {
                        if (q.ptr != p.ptr) a.free(q);
                        _ = paths.orderedRemove(i);
                    } else i += 1;
                }
                a.free(p);
            }
        } else if (new_path) |np| a.free(np);
        checkTree(t, &it) catch |e| {
            std.debug.print("seed {d}, root caps {x}, step {d}: {s}\n", .{ seed, caps, n, buf.items });
            return e;
        };
    }
}

fn seeds() u64 {
    const bo = @import("build_options");
    return if (@hasDecl(bo, "captree_seeds")) bo.captree_seeds else 0;
}

test "captree: no child reaches a capability that its parent lacks" {
    const a = std.testing.allocator;
    var t = try buildTable(a);
    defer t.deinit(a);
    const n = seeds();
    if (n == 0) {
        for ([_]u64{ 1, 2, 3, 5, 8, 13, 21, 34 }) |s| try round(a, &t, s, 80);
    } else {
        for (0..n) |s| try round(a, &t, s, 120);
    }
}

fn evalStr(it: *Interp, s: []const u8) ![]const u8 {
    return it.str(try it.eval(s));
}

test "captree: a safe child has hidden exec only when its parent has exec" {
    for ([_]bool{ false, true }) |strict| try execCase(strict);
}

fn execCase(strict: bool) !void {
    const a = std.testing.allocator;
    var it: Interp = undefined;
    try it.init(a);
    defer it.deinit();
    try it.allow(@backingInt(Cap.interp));
    it.safe_strict = strict;
    // A safe child has `interp` visible by the rule of Tcl, hidden with -strict.
    const mk = if (strict) "interp invokehidden s interp create -safe g; " else "s eval {interp create -safe g}; ";
    // No exec in the parent: no exec in the child, not even hidden.
    try std.testing.expectEqualStrings("0 {}", try evalStr(&it, "interp create -safe s; list [expr {{exec} in [interp hidden s]}] [s eval {info commands exec}]"));
    try std.testing.expectEqualStrings("unknown hidden command \"exec\"", try evalStr(&it, "catch {interp expose s exec} m; set m"));
    // A grandchild never gets more than its parent.
    try std.testing.expectEqualStrings("0", try evalStr(&it, try std.mem.concat(it.alloc(), u8, &.{ mk, "expr {{exec} in [interp hidden {s g}]}" })));
    _ = try it.eval("interp delete s");
    try it.allow(@backingInt(Cap.exec));
    // With exec in the parent: hidden in the child, and expose works.
    try std.testing.expectEqualStrings("1 {}", try evalStr(&it, "interp create -safe s; list [expr {{exec} in [interp hidden s]}] [s eval {info commands exec}]"));
    try std.testing.expectEqualStrings("1", try evalStr(&it, "expr {{exec} in [interp hidden {s}] && [catch {s eval {exec}}]}"));
    try std.testing.expectEqualStrings("1", try evalStr(&it, try std.mem.concat(it.alloc(), u8, &.{ mk, "expr {{exec} in [interp hidden {s g}]}" })));
    try std.testing.expectEqualStrings("exec", try evalStr(&it, "interp expose s exec; s eval {info commands exec}"));
    try std.testing.expect(it.children.get("s").?.it.capabilities & @backingInt(Cap.exec) != 0);
    _ = try it.eval("interp delete s");
}
