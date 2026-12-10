//! Optional content (ISO 32000-2, 8.11): whether a group of optional
//! content (OCG) or a membership dictionary (OCMD) is visible in the
//! default configuration of the document, `/OCProperties /D`.
//!
//! The configuration starts each group at `BaseState` (ON when absent),
//! then turns on the groups of `ON` and turns off the groups of `OFF`.
//! A membership dictionary is visible by its visibility expression `VE`
//! when it has one (And, Or, and Not over groups and expressions, to a
//! depth of 16), else by its policy `P` over its groups `OCGs`: AnyOn
//! (the default), AllOn, AnyOff, or AllOff. An object that is neither,
//! or a reference to no object, is visible, as 8.11.2.2 asks for a
//! broken reference.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const obj = @import("obj.zig");
const Document = @import("doc.zig").Document;
const Object = obj.Object;

const max_depth = 16;
/// The objects that one call of `visible` reads at most. References can
/// share an expression, so a depth of 16 alone lets a small file ask for
/// 100^16 steps: past the budget the content is visible.
const max_steps = 4096;

const Budget = error{Budget};

pub const Config = struct {
    base_on: bool = true,
    on: []const u32 = &.{},
    off: []const u32 = &.{},

    /// The default configuration of the catalog, or all groups on.
    pub fn load(d: *Document, a: std.mem.Allocator) error{OutOfMemory}!Config {
        const cat = d.catalog() orelse return .{};
        const ocp = d.resolve(cat.get("OCProperties") orelse return .{});
        const props = ocp.dictOf() orelse return .{};
        const dc = d.resolve(props.get("D") orelse return .{});
        const dd = dc.dictOf() orelse return .{};
        var cfg: Config = .{};
        if (dd.get("BaseState")) |b| cfg.base_on = !d.resolve(b).isName("OFF");
        cfg.on = try refs(d, a, dd.get("ON"));
        cfg.off = try refs(d, a, dd.get("OFF"));
        return cfg;
    }

    fn groupOn(cfg: Config, num: u32) bool {
        if (std.mem.indexOfScalar(u32, cfg.off, num) != null) return false;
        if (std.mem.indexOfScalar(u32, cfg.on, num) != null) return true;
        return cfg.base_on;
    }

    /// Whether the content of `o`, an OCG or an OCMD (or a reference to
    /// one), is visible.
    pub fn visible(cfg: Config, d: *Document, o: Object) bool {
        var left: u32 = max_steps;
        return cfg.eval(d, o, 0, &left) catch true;
    }

    fn eval(cfg: Config, d: *Document, o: Object, depth: usize, left: *u32) Budget!bool {
        if (depth > max_depth) return true;
        try step(left);
        const x = d.resolve(o);
        const dict = x.dictOf() orelse return true;
        const ty = d.resolve(dict.get("Type") orelse Object.null);
        if (ty.isName("OCG")) return if (o == .ref) cfg.groupOn(o.ref.num) else cfg.base_on;
        if (!ty.isName("OCMD")) return true;
        if (dict.get("VE")) |ve| {
            const v = d.resolve(ve);
            if (v == .array and v.array.len > 0) return cfg.expr(d, ve, depth + 1, left);
        }
        const p = d.resolve(dict.get("P") orelse Object.null);
        const all = p.isName("AllOn") or p.isName("AllOff");
        const want_on = !(p.isName("AnyOff") or p.isName("AllOff"));
        const gs = d.resolve(dict.get("OCGs") orelse return true);
        const one = [_]Object{dict.get("OCGs").?};
        const list: []const Object = if (gs == .array) gs.array else &one;
        var any = false;
        var count: usize = 0;
        for (list) |g| {
            if (g != .ref) continue;
            try step(left);
            const gd = d.resolve(g).dictOf() orelse continue;
            if (!d.resolve(gd.get("Type") orelse Object.null).isName("OCG")) continue;
            count += 1;
            const hit = cfg.groupOn(g.ref.num) == want_on;
            if (hit) any = true else if (all) return false;
        }
        if (count == 0) return true;
        return if (all) true else any;
    }

    /// A visibility expression: an OCG, or an array of And, Or, or Not
    /// and its operands.
    fn expr(cfg: Config, d: *Document, o: Object, depth: usize, left: *u32) Budget!bool {
        if (depth > max_depth) return true;
        try step(left);
        const x = d.resolve(o);
        if (x != .array) {
            if (o == .ref) return cfg.groupOn(o.ref.num);
            return true;
        }
        if (x.array.len == 0) return true;
        const op = d.resolve(x.array[0]);
        const args = x.array[1..];
        if (op.isName("Not")) return if (args.len >= 1) !(try cfg.expr(d, args[0], depth + 1, left)) else true;
        if (op.isName("And")) {
            for (args) |a| if (!(try cfg.expr(d, a, depth + 1, left))) return false;
            return true;
        }
        if (op.isName("Or")) {
            for (args) |a| if (try cfg.expr(d, a, depth + 1, left)) return true;
            return args.len == 0;
        }
        return true;
    }
};

fn step(left: *u32) Budget!void {
    if (left.* == 0) return error.Budget;
    left.* -= 1;
}

fn refs(d: *Document, a: std.mem.Allocator, o: ?Object) error{OutOfMemory}![]const u32 {
    const x = d.resolve(o orelse return &.{});
    if (x != .array) return &.{};
    var out: std.ArrayList(u32) = .empty;
    for (x.array) |r| if (r == .ref) try out.append(a, r.ref.num);
    return out.items;
}
