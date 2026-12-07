//! The native renderer of `ztcl::template`: it walks the tree of
//! `parse.zig` and appends the output to one buffer, with no Tcl code in
//! between. `compile` and `render` use it; `build` keeps the Tcl code of
//! `gen.zig`, so that a built file runs in tclsh.
//!
//! The rules are those of the code that `gen.zig` writes, so both give
//! the same text and the same errors:
//!
//! - A path reads a value of the context stack (`this`, `../x`), of a
//!   block parameter, of `@root`, or of the data of an `#each` (`@index`,
//!   `@first`, `@last`, `@key`). Its steps read a dict with `dict exists`
//!   and `dict get`. When a step is an integer, each step reads a key of a
//!   dict, or else an element of a list (`rt::Get`).
//! - A value is false when it is "", "0", or "false".
//! - A helper is the command in `::ztcl::template::rt::helpers(NAME)`,
//!   read at the time of the render. `eq` and `ne` compare the strings
//!   here; the other helpers are calls of their commands.
//! - A partial is a template of the table of this interp, by name.
//!
//! `_compile` checks the text with `gen.zig` first, so a template that
//! the Tcl back end refuses gives the same error here. The trees live in
//! the backing allocator of the heap, with no GC, until `Interp.deinit`.
//! Each node and each step of a loop spends one compute unit, and a
//! partial counts as one level of the nesting limit.
//!
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("../interp.zig");
const dict = @import("../dict.zig");
const value = @import("../value.zig");
const parse = @import("parse.zig");
const gen = @import("gen.zig");
const esc = @import("esc.zig");

const Interp = interp.Interp;
const Value = interp.Value;
const Cmd = interp.Cmd;
const Error = interp.Error;
const Allocator = std.mem.Allocator;
const Word = parse.Word;
const Node = parse.Node;

const Tpl = struct {
    arena: std.heap.ArenaAllocator,
    tree: []const Node,
};

/// The templates and the partials of one interp.
pub const State = struct {
    tpls: std.ArrayList(*Tpl) = .empty,
    partials: std.StringHashMapUnmanaged(u32) = .empty,

    pub fn deinit(s: *State, a: Allocator) void {
        for (s.tpls.items) |t| {
            t.arena.deinit();
            a.destroy(t);
        }
        s.tpls.deinit(a);
        var keys = s.partials.keyIterator();
        while (keys.next()) |k| a.free(k.*);
        s.partials.deinit(a);
        a.destroy(s);
    }
};

fn state(it: *Interp) Allocator.Error!*State {
    if (it.template) |s| return s;
    const s = try it.heap.backing.create(State);
    s.* = .{};
    it.template = s;
    return s;
}

pub fn register(it: *Interp) Error!void {
    try it.register("ztcl::template::_compile", cmdCompile);
    try it.register("ztcl::template::_run", cmdRun);
    try it.register("ztcl::template::_partial", cmdPartial);
}

/// `_compile TEXT`: the id of the tree of TEXT.
fn cmdCompile(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2) return it.wrongArgs("ztcl::template::_compile text");
    const text = try it.str(argv[1]);
    try it.spendUnits(text.len / 256 + 1);
    {
        var check: std.heap.ArenaAllocator = .init(it.heap.backing);
        defer check.deinit();
        var d: parse.Diag = .{};
        var g: gen.Gen = .{ .a = check.allocator(), .d = &d };
        _ = g.body(text) catch |e| switch (e) {
            error.Template => return it.failCode("ZTCL TEMPLATE", "{s}", .{d.msg}),
            error.OutOfMemory => return error.OutOfMemory,
        };
    }
    const s = try state(it);
    const backing = it.heap.backing;
    const t = try backing.create(Tpl);
    t.* = .{ .arena = .init(backing), .tree = &.{} };
    errdefer {
        t.arena.deinit();
        backing.destroy(t);
    }
    const a = t.arena.allocator();
    var d: parse.Diag = .{};
    t.tree = parse.parse(a, &d, try a.dupe(u8, text)) catch |e| switch (e) {
        error.Template => return it.failCode("ZTCL TEMPLATE", "{s}", .{d.msg}),
        error.OutOfMemory => return error.OutOfMemory,
    };
    try s.tpls.append(backing, t);
    return .{ .int = @intCast(s.tpls.items.len - 1) };
}

fn tplOf(it: *Interp, v: Value) Error!*Tpl {
    const s = try state(it);
    const id = try it.int(v);
    if (id < 0 or id >= s.tpls.items.len) return it.failCode("ZTCL TEMPLATE", "no template {d}", .{id});
    return s.tpls.items[@intCast(id)];
}

/// `_partial NAME ID`: the partial NAME is the template ID.
fn cmdPartial(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 3) return it.wrongArgs("ztcl::template::_partial name id");
    const s = try state(it);
    const name = try it.str(argv[1]);
    const id = try it.int(argv[2]);
    if (id < 0 or id >= s.tpls.items.len) return it.failCode("ZTCL TEMPLATE", "no template {d}", .{id});
    const backing = it.heap.backing;
    const gop = try s.partials.getOrPut(backing, name);
    if (!gop.found_existing) gop.key_ptr.* = backing.dupe(u8, name) catch |e| {
        s.partials.removeByPtr(gop.key_ptr);
        return e;
    };
    gop.value_ptr.* = @intCast(id);
    return Value.empty;
}

/// `_run ID DATA ?ROOT?`: the text of the template ID for DATA.
fn cmdRun(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 3 or argv.len > 4) return it.wrongArgs("ztcl::template::_run id data ?root?");
    const t = try tplOf(it, argv[1]);
    var r: Render = .{ .it = it, .root = if (argv.len == 4) argv[3] else argv[2] };
    try r.run(t.tree, argv[2]);
    return .{ .str = try r.out.toOwnedSlice(it.alloc()) };
}

const Param = struct { name: []const u8, v: Value };

/// What the code can see at one place of the template, as `gen.Env`.
const Env = struct {
    stack: []const Value,
    params: []const Param = &.{},
    /// The index and the count of the inner `#each`, when there is one.
    each: ?struct { i: i64, n: i64 } = null,
    /// The key of the inner `#each pairs`, or null for "".
    key: ?Value = null,

    fn param(e: Env, name: []const u8) ?Value {
        var i = e.params.len;
        while (i > 0) {
            i -= 1;
            if (std.mem.eql(u8, e.params[i].name, name)) return e.params[i].v;
        }
        return null;
    }
};

fn isInteger(s: []const u8) bool {
    var t = s;
    if (t.len > 0 and (t[0] == '-' or t[0] == '+')) t = t[1..];
    if (t.len == 0) return false;
    for (t) |c| if (!std.ascii.isDigit(c)) return false;
    return true;
}

/// A word that is its own one-element list.
fn plainWord(s: []const u8) bool {
    if (s.len == 0) return false;
    for (s) |c| switch (c) {
        ' ', '\t', '\n', '\r', '\x0b', '\x0c', '{', '}', '"', '\\', '[', ']', '$', ';' => return false,
        else => {},
    };
    return true;
}

fn truthy(it: *Interp, v: Value) Allocator.Error!bool {
    const s = try it.str(v);
    return !(s.len == 0 or std.mem.eql(u8, s, "0") or std.mem.eql(u8, s, "false"));
}

fn boolValue(b: bool) Value {
    return .{ .int = @intFromBool(b) };
}

const Render = struct {
    it: *Interp,
    root: Value,
    out: std.ArrayList(u8) = .empty,
    env: Env = .{ .stack = &.{} },
    /// The cell of the array of the helpers. Only Tcl code can change
    /// it, so the renderer finds it again after each call of a helper.
    helpers: ?*interp.Var = null,
    found: bool = false,

    fn a(r: *Render) Allocator {
        return r.it.alloc();
    }

    fn run(r: *Render, tree: []const Node, data: Value) Error!void {
        r.env = .{ .stack = try r.a().dupe(Value, &.{data}) };
        try r.nodes(tree);
    }

    /// A literal of the tree. The tree lives until `Interp.deinit`.
    fn lit(_: *Render, s: []const u8) Allocator.Error!Value {
        return .{ .str = s };
    }

    /// `dict exists` of the keys `steps` in `v`, then `dict get`.
    fn dictPath(r: *Render, v: Value, steps: []const []const u8) Error!Value {
        var cur = v;
        for (steps) |s| {
            const k: Value = .{ .str = s };
            const e = try dict.existsOne(r.it, cur, k);
            if (e.int == 0) return Value.empty;
            cur = try dict.getOne(r.it, cur, k);
        }
        return cur;
    }

    /// `rt::Get`: each step reads a key of a dict, or else an element of
    /// a list.
    fn get(r: *Render, v: Value, steps: []const []const u8) Error!Value {
        var cur = v;
        for (steps) |s| {
            const k: Value = .{ .str = s };
            const e = try dict.existsOne(r.it, cur, k);
            if (e.int != 0) {
                cur = try dict.getOne(r.it, cur, k);
                continue;
            }
            if (!isInteger(s)) return Value.empty;
            const n = std.fmt.parseInt(i64, s, 10) catch return Value.empty;
            const items = r.it.list(cur) catch |err| {
                if (err != error.TclError) return err;
                return Value.empty;
            };
            if (n < 0 or n >= items.len) return Value.empty;
            cur = items[@intCast(n)];
        }
        return cur;
    }

    fn path(r: *Render, p: parse.Path) Error!Value {
        var steps = p.steps;
        var src: ?Value = null;
        switch (p.kind) {
            .root => src = r.root,
            .data => {
                const first: []const u8 = if (steps.len > 0) steps[0] else "";
                if (steps.len > 0) steps = steps[1..];
                if (std.mem.eql(u8, first, "key")) {
                    src = r.env.key;
                } else if (r.env.each) |e| {
                    if (std.mem.eql(u8, first, "index")) {
                        src = .{ .int = e.i };
                    } else if (std.mem.eql(u8, first, "first")) {
                        src = boolValue(e.i == 0);
                    } else if (std.mem.eql(u8, first, "last")) {
                        src = boolValue(e.i == e.n - 1);
                    }
                }
            },
            .ctx => {
                const stack = r.env.stack;
                if (p.depth >= stack.len) return Value.empty;
                src = stack[stack.len - 1 - p.depth];
                if (p.depth == 0 and steps.len > 0) {
                    if (r.env.param(steps[0])) |v| {
                        src = v;
                        steps = steps[1..];
                    }
                }
            },
        }
        const v = src orelse return Value.empty;
        if (steps.len == 0) return v;
        for (steps) |s| if (isInteger(s)) return r.get(v, steps);
        return r.dictPath(v, steps);
    }

    fn word(r: *Render, w: Word) Error!Value {
        return switch (w) {
            .lit => |s| r.lit(s),
            .path => |p| r.path(p),
            .sub => |ws| r.call(ws),
            // `_compile` refused these with the error of gen.zig.
            .hash, .params => Value.empty,
        };
    }

    fn helper(r: *Render, name: []const u8) Error!?Value {
        if (!r.found) {
            r.helpers = try r.it.findVar(r.it.frame, "::ztcl::template::rt::helpers", false);
            r.found = true;
        }
        if (r.helpers) |cell| if (cell.v == .arr) return interp.elemOrDefault(cell.v.arr, name);
        var buf: [256]u8 = undefined;
        const full = std.fmt.bufPrint(&buf, "::ztcl::template::rt::helpers({s})", .{name}) catch
            try std.fmt.allocPrint(r.a(), "::ztcl::template::rt::helpers({s})", .{name});
        return r.it.getVarQuiet(full);
    }

    /// The value of an expression: a helper call when the first word
    /// names a helper or has arguments, else a path.
    fn call(r: *Render, ws: []const Word) Error!Value {
        const head = ws[0];
        if (head == .path and head.path.kind == .ctx and head.path.depth == 0 and head.path.steps.len == 1) {
            const name = head.path.steps[0];
            var nargs: usize = 0;
            var has_hash = false;
            for (ws[1..]) |w| switch (w) {
                .hash => has_hash = true,
                .params => {},
                else => nargs += 1,
            };
            const cmd = try r.helper(name);
            if (cmd) |c| if (r.env.param(name) == null or nargs > 0 or has_hash)
                return r.callHelper(c, ws[1..], nargs, has_hash);
            if (nargs > 0 or has_hash)
                return r.it.failCode("ZTCL TEMPLATE", "no helper \"{s}\"", .{name});
            return r.path(head.path);
        }
        return r.word(head);
    }

    fn callHelper(r: *Render, cmd: Value, rest: []const Word, nargs: usize, has_hash: bool) Error!Value {
        const it = r.it;
        const cw = if (cmd == .str and plainWord(cmd.str)) &[_]Value{cmd} else try it.list(cmd);
        if (!has_hash and nargs == 2 and cw.len == 1) {
            const c = try it.str(cw[0]);
            const eq = std.mem.eql(u8, c, "::ztcl::template::rt::h::eq");
            if (eq or std.mem.eql(u8, c, "::ztcl::template::rt::h::ne")) {
                const x = try it.str(try r.word(rest[0]));
                const y = try it.str(try r.word(rest[1]));
                return boolValue(std.mem.eql(u8, x, y) == eq);
            }
        }
        var words: std.ArrayList(Value) = .empty;
        try words.appendSlice(r.a(), cw);
        var hash: std.ArrayList(Value) = .empty;
        for (rest) |w| switch (w) {
            .hash => |h| {
                try hash.append(r.a(), try r.lit(h.key));
                try hash.append(r.a(), try r.word(h.word.*));
            },
            .params => {},
            else => try words.append(r.a(), try r.word(w)),
        };
        if (has_hash) try words.append(r.a(), try value.newList(r.a(), hash.items));
        r.found = false;
        return it.evalWords(words.items);
    }

    fn nodes(r: *Render, list: []const Node) Error!void {
        const it = r.it;
        for (list) |node| {
            try it.spendUnits(1);
            switch (node) {
                .text => |t| try r.out.appendSlice(r.a(), t),
                .expr => |e| {
                    const s = try it.str(try r.call(e.words));
                    if (e.esc) try esc.append(r.a(), &r.out, s) else try r.out.appendSlice(r.a(), s);
                },
                .partial => |pw| try r.partial(pw),
                .block => |b| try r.block(b),
            }
        }
    }

    fn partial(r: *Render, pw: []const Word) Error!void {
        const it = r.it;
        const name = switch (pw[0]) {
            .lit => |s| s,
            .path => |p| try std.mem.join(r.a(), ".", p.steps),
            else => "",
        };
        var c = r.env.stack[r.env.stack.len - 1];
        if (pw.len > 1) c = try r.word(pw[1]);
        const s = try state(it);
        const id = s.partials.get(name) orelse
            return it.failCode("ZTCL TEMPLATE", "no partial \"{s}\"", .{name});
        try it.checkNative();
        if (it.nest >= it.max_nest) return it.fail("too many nested evaluations (infinite loop?)", .{});
        it.nest += 1;
        defer it.nest -= 1;
        const outer = r.env;
        defer r.env = outer;
        try r.run(s.tpls.items[id].tree, c);
    }

    fn block(r: *Render, b: parse.Block) Error!void {
        const it = r.it;
        var ws = b.words;
        var params: []const []const u8 = &.{};
        if (ws.len > 0 and ws[ws.len - 1] == .params) {
            params = ws[ws.len - 1].params;
            ws = ws[0 .. ws.len - 1];
        }
        var pairs = false;
        if (std.mem.eql(u8, b.name, "each") and ws.len == 2 and ws[0] == .path and ws[0].path.kind == .ctx and
            ws[0].path.depth == 0 and ws[0].path.steps.len == 1 and std.mem.eql(u8, ws[0].path.steps[0], "pairs"))
        {
            pairs = true;
            ws = ws[1..];
        }
        const v = try r.call(ws);
        const outer = r.env;
        defer r.env = outer;
        if (std.mem.eql(u8, b.name, "if") or std.mem.eql(u8, b.name, "unless") or std.mem.eql(u8, b.name, "^")) {
            const t = try truthy(it, v);
            const yes = if (std.mem.eql(u8, b.name, "if")) t else !t;
            return r.nodes(if (yes) b.body else b.inv);
        }
        if (std.mem.eql(u8, b.name, "with")) {
            if (!try truthy(it, v)) return r.nodes(b.inv);
            r.env.stack = try std.mem.concat(r.a(), Value, &.{ outer.stack, &.{v} });
            if (params.len > 0) r.env.params = try std.mem.concat(r.a(), Param, &.{ outer.params, &.{.{ .name = params[0], .v = v }} });
            return r.nodes(b.body);
        }
        // #each: the count first, as the code of gen.zig: `dict size`
        // or `llength`, with their errors.
        const n: i64 = if (pairs) (try dict.sizeOf(it, v)).int else @intCast((try it.list(v)).len);
        const items = try it.list(v);
        const stack = try r.a().alloc(Value, outer.stack.len + 1);
        @memcpy(stack[0..outer.stack.len], outer.stack);
        const np = @min(params.len, 2);
        const ps = try r.a().alloc(Param, outer.params.len + np);
        @memcpy(ps[0..outer.params.len], outer.params);
        var i: i64 = 0;
        const step: usize = if (pairs) 2 else 1;
        var at: usize = 0;
        while (at < items.len) : (at += step) {
            try it.spendUnits(1);
            const elem = if (pairs) (if (at + 1 < items.len) items[at + 1] else Value.empty) else items[at];
            stack[outer.stack.len] = elem;
            r.env = .{ .stack = stack, .params = ps, .each = .{ .i = i, .n = n }, .key = if (pairs) items[at] else outer.key };
            if (np > 0) ps[outer.params.len] = .{ .name = params[0], .v = elem };
            if (np > 1) ps[outer.params.len + 1] = .{ .name = params[1], .v = if (pairs) items[at] else .{ .int = i } };
            try r.nodes(b.body);
            i += 1;
        }
        r.env = outer;
        if (n == 0) try r.nodes(b.inv);
    }
};
