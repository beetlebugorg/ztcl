//! The native renderer of `ztcl::template`. `_compile` parses a template
//! and compiles the tree of `parse.zig` to ops; `_run` runs the ops and
//! appends the output to one buffer, with no Tcl code in between.
//! `compile` and `render` use it; `build` keeps the Tcl code of
//! `gen.zig`, so that a built file runs in tclsh.
//!
//! The compile resolves what the scope fixes, as `gen.zig` does: each
//! path gets the number of its slot in the frame of a run (the data, the
//! value of a `#with` or an `#each`, a block parameter, a key), or of its
//! loop for `@index`, `@first`, and `@last`; each block gets its kind;
//! a name with no arguments is a path when a block parameter has that
//! name, else a helper or a path, as the helpers are at the render.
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
//! - A helper is the command in `::ztcl::template::rt::helpers(NAME)`.
//!   The first render reads it, and the renderer keeps it for that place
//!   of the tree until `ztcl::template helper` changes a helper, as the
//!   procs of the Tcl back end kept it until they compiled again. The
//!   built-in helpers `eq`, `ne`, `not`, `and`, `or`, `default`,
//!   `lookup`, and `len` run here, with the rules of their procs; each
//!   other helper is a call of its command, found again only when a
//!   command or the namespace changes.
//! - A partial is a template of the table of this interp, by name.
//!
//! `_compile` checks the text with `gen.zig` first, so a template that
//! the Tcl back end refuses gives the same error here. The ops live in
//! the backing allocator of the heap, with no GC, until `Interp.deinit`.
//! Each op and each step of a loop spends one compute unit, and a
//! partial counts as one level of the nesting limit.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("../interp/interp.zig");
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
    prog: Prog,
};

/// The templates and the partials of one interp.
pub const State = struct {
    tpls: std.ArrayList(*Tpl) = .empty,
    partials: std.StringHashMapUnmanaged(u32) = .empty,
    /// The command of each helper name of a tree, by the address of the
    /// name in the tree, or null for no helper. `_helpers` empties it
    /// when a helper changes. The commands are copies in `cmds`.
    helpers: std.AutoHashMapUnmanaged(usize, ?*Helper) = .empty,
    cmds: ?std.heap.ArenaAllocator = null,

    pub fn deinit(s: *State, a: Allocator) void {
        for (s.tpls.items) |t| {
            t.arena.deinit();
            a.destroy(t);
        }
        s.tpls.deinit(a);
        var keys = s.partials.keyIterator();
        while (keys.next()) |k| a.free(k.*);
        s.partials.deinit(a);
        s.helpers.deinit(a);
        if (s.cmds) |*c| c.deinit();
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
    try it.register("ztcl::template::_helpers", cmdHelpers);
}

/// `_helpers`: a helper changed, so each name resolves again.
fn cmdHelpers(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 1) return it.wrongArgs("ztcl::template::_helpers");
    const s = try state(it);
    s.helpers.clearRetainingCapacity();
    if (s.cmds) |*c| _ = c.reset(.retain_capacity);
    return Value.empty;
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
    t.* = .{ .arena = .init(backing), .prog = .{ .ops = &.{}, .nslots = 1, .nloops = 0 } };
    errdefer {
        t.arena.deinit();
        backing.destroy(t);
    }
    const a = t.arena.allocator();
    var d: parse.Diag = .{};
    const tree = parse.parse(a, &d, try a.dupe(u8, text)) catch |e| switch (e) {
        error.Template => return it.failCode("ZTCL TEMPLATE", "{s}", .{d.msg}),
        error.OutOfMemory => return error.OutOfMemory,
    };
    t.prog = try compileTree(a, tree);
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
    try r.run(&t.prog, argv[2]);
    return .{ .str = try r.out.toOwnedSlice(it.alloc()) };
}

/// The built-in helpers of `rt.tcl` that the renderer runs itself, with
/// the rules of their procs. A call with another count of arguments, or
/// with a hash, goes to the proc for its error.
const Builtin = enum { none, eq, ne, not, @"and", @"or", default, lookup, len };

/// A helper as the cache keeps it.
const Helper = struct {
    /// The words of the command, in the arena of the cache.
    words: []const Value,
    builtin: Builtin,
    /// The command of the first word, valid for `epoch` and `ns`.
    found: ?*interp.Command = null,
    epoch: u32 = 0,
    ns: []const u8 = "",
};

fn isInteger(s: []const u8) bool {
    var t = s;
    if (t.len > 0 and (t[0] == '-' or t[0] == '+')) t = t[1..];
    if (t.len == 0) return false;
    for (t) |c| if (!std.ascii.isDigit(c)) return false;
    return true;
}

/// The result of the built-in helper `b` for the arguments `args`, or
/// null when the proc must run.
fn builtin(it: *Interp, b: Builtin, args: []const Value) Error!?Value {
    switch (b) {
        .none => return null,
        .eq, .ne => {
            if (args.len != 2) return null;
            const same = std.mem.eql(u8, try it.str(args[0]), try it.str(args[1]));
            return boolValue(same == (b == .eq));
        },
        .not => {
            if (args.len != 1) return null;
            return boolValue(!try truthy(it, args[0]));
        },
        .@"and" => {
            for (args) |x| if (!try truthy(it, x)) return boolValue(false);
            return boolValue(true);
        },
        .@"or" => {
            for (args) |x| if (try truthy(it, x)) return boolValue(true);
            return boolValue(false);
        },
        .default => {
            if (args.len != 2) return null;
            return if ((try it.str(args[0])).len == 0) args[1] else args[0];
        },
        .lookup => {
            if (args.len != 2) return null;
            return try dict.getIfExists(it, args[0], args[1]) orelse Value.empty;
        },
        .len => {
            if (args.len != 1) return null;
            const items = it.list(args[0]) catch |e| {
                if (e != error.TclError) return e;
                return null;
            };
            return .{ .int = @intCast(items.len) };
        },
    }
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

/// The value is not "", "0", or "false". A list needs no string: a list
/// of two or more elements has a space, and a list of one element is
/// false only when that element is "0" or "false", which need no quotes.
fn truthy(it: *Interp, v: Value) Allocator.Error!bool {
    switch (v) {
        .int => |n| return n != 0,
        .list => |l| {
            const items = l.items();
            if (items.len != 1) return items.len > 1;
            const e = try it.str(items[0]);
            return !(std.mem.eql(u8, e, "0") or std.mem.eql(u8, e, "false"));
        },
        else => {},
    }
    const s = try it.str(v);
    return !(s.len == 0 or std.mem.eql(u8, s, "0") or std.mem.eql(u8, s, "false"));
}

fn boolValue(b: bool) Value {
    return .{ .int = @intFromBool(b) };
}

/// Where the value of a path starts.
const Src = union(enum) {
    /// No value: the path gives "".
    empty,
    /// A slot of the frame: the data, the value of a `#with` or an
    /// `#each`, or the key of an `#each pairs`.
    slot: u32,
    root,
    /// `@index`, `@first`, and `@last` of the loop with this number.
    index: u32,
    first: u32,
    last: u32,
};

/// A path with its start and steps resolved when the template compiles.
const Path = struct {
    src: Src,
    steps: []const []const u8,
    /// A step is an integer, so each step reads a key or an element.
    ints: bool,
};

const Pair = struct { key: []const u8, e: Expr };

const Expr = union(enum) {
    lit: []const u8,
    path: Path,
    /// A name with no arguments: the helper, when one exists at the time
    /// of the render, else the path.
    maybe: struct { name: []const u8, path: Path },
    /// A call of the helper `name`: "no helper" when none exists.
    call: struct { name: []const u8, args: []const Expr, hash: []const Pair, has_hash: bool },
};

const Op = union(enum) {
    text: []const u8,
    out: struct { e: Expr, esc: bool },
    partial: struct { name: []const u8, ctx: Expr },
    cond: struct { e: Expr, neg: bool, yes: []const Op, no: []const Op },
    with: struct { e: Expr, slot: u32, yes: []const Op, no: []const Op },
    each: struct { e: Expr, pairs: bool, loop: u32, slot: u32, key: u32, body: []const Op, inv: []const Op },
};

/// A compiled template: the ops, and the sizes of its frame.
const Prog = struct {
    ops: []const Op,
    nslots: u32,
    nloops: u32,
};

const CParam = struct { name: []const u8, src: Src };

/// What the code can see at one place of the template, as `gen.Env`.
const CEnv = struct {
    stack: []const u32,
    params: []const CParam = &.{},
    loop: ?u32 = null,
    key: ?u32 = null,

    fn param(e: CEnv, name: []const u8) ?Src {
        var i = e.params.len;
        while (i > 0) {
            i -= 1;
            if (std.mem.eql(u8, e.params[i].name, name)) return e.params[i].src;
        }
        return null;
    }
};

/// The compile of a tree to ops, with the rules of `gen.zig`. `gen.zig`
/// checked the tree before, so the errors of gen.zig do not occur here.
const Compiler = struct {
    a: Allocator,
    env: CEnv,
    nslots: u32 = 1,
    nloops: u32 = 0,

    fn slot(c: *Compiler) u32 {
        c.nslots += 1;
        return c.nslots - 1;
    }

    fn path(c: *Compiler, p: parse.Path) Path {
        var steps = p.steps;
        var src: Src = .empty;
        switch (p.kind) {
            .root => src = .root,
            .data => {
                const first: []const u8 = if (steps.len > 0) steps[0] else "";
                if (steps.len > 0) steps = steps[1..];
                if (std.mem.eql(u8, first, "key")) {
                    if (c.env.key) |k| src = .{ .slot = k };
                } else if (c.env.loop) |l| {
                    if (std.mem.eql(u8, first, "index")) {
                        src = .{ .index = l };
                    } else if (std.mem.eql(u8, first, "first")) {
                        src = .{ .first = l };
                    } else if (std.mem.eql(u8, first, "last")) {
                        src = .{ .last = l };
                    }
                }
            },
            .ctx => {
                const stack = c.env.stack;
                if (p.depth < stack.len) {
                    src = .{ .slot = stack[stack.len - 1 - p.depth] };
                    if (p.depth == 0 and steps.len > 0) {
                        if (c.env.param(steps[0])) |ps| {
                            src = ps;
                            steps = steps[1..];
                        }
                    }
                }
            },
        }
        var ints = false;
        for (steps) |s| ints = ints or isInteger(s);
        return .{ .src = src, .steps = steps, .ints = ints };
    }

    fn word(c: *Compiler, w: Word) Allocator.Error!Expr {
        return switch (w) {
            .lit => |s| .{ .lit = s },
            .path => |p| .{ .path = c.path(p) },
            .sub => |ws| c.call(ws),
            .hash, .params => .{ .lit = "" },
        };
    }

    fn call(c: *Compiler, ws: []const Word) Allocator.Error!Expr {
        const head = ws[0];
        if (head == .path and head.path.kind == .ctx and head.path.depth == 0 and head.path.steps.len == 1) {
            const name = head.path.steps[0];
            var args: std.ArrayList(Expr) = .empty;
            var hash: std.ArrayList(Pair) = .empty;
            var has_hash = false;
            for (ws[1..]) |w| switch (w) {
                .hash => |h| {
                    has_hash = true;
                    try hash.append(c.a, .{ .key = h.key, .e = try c.word(h.word.*) });
                },
                .params => {},
                else => try args.append(c.a, try c.word(w)),
            };
            if (args.items.len > 0 or has_hash)
                return .{ .call = .{ .name = name, .args = args.items, .hash = hash.items, .has_hash = has_hash } };
            if (c.env.param(name) != null) return .{ .path = c.path(head.path) };
            return .{ .maybe = .{ .name = name, .path = c.path(head.path) } };
        }
        return c.word(head);
    }

    fn nodes(c: *Compiler, list: []const Node) Allocator.Error![]const Op {
        const ops = try c.a.alloc(Op, list.len);
        for (list, ops) |node, *op| op.* = switch (node) {
            .text => |t| .{ .text = t },
            .expr => |e| .{ .out = .{ .e = try c.call(e.words), .esc = e.esc } },
            .partial => |pw| .{ .partial = .{
                .name = switch (pw[0]) {
                    .lit => |s| s,
                    .path => |p| try std.mem.join(c.a, ".", p.steps),
                    else => "",
                },
                .ctx = if (pw.len > 1) try c.word(pw[1]) else .{ .path = .{ .src = .{ .slot = c.env.stack[c.env.stack.len - 1] }, .steps = &.{}, .ints = false } },
            } },
            .block => |b| try c.block(b),
        };
        return ops;
    }

    fn block(c: *Compiler, b: parse.Block) Allocator.Error!Op {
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
        const e = try c.call(ws);
        const outer = c.env;
        defer c.env = outer;
        const neg = !std.mem.eql(u8, b.name, "if");
        if (!neg or std.mem.eql(u8, b.name, "unless") or std.mem.eql(u8, b.name, "^"))
            return .{ .cond = .{ .e = e, .neg = neg, .yes = try c.nodes(b.body), .no = try c.nodes(b.inv) } };
        const s = c.slot();
        c.env.stack = try std.mem.concat(c.a, u32, &.{ outer.stack, &.{s} });
        if (std.mem.eql(u8, b.name, "with")) {
            if (params.len > 0) c.env.params = try std.mem.concat(c.a, CParam, &.{ outer.params, &.{.{ .name = params[0], .src = .{ .slot = s } }} });
            const yes = try c.nodes(b.body);
            c.env = outer;
            return .{ .with = .{ .e = e, .slot = s, .yes = yes, .no = try c.nodes(b.inv) } };
        }
        // #each; gen.zig refused each other name.
        const l = c.nloops;
        c.nloops += 1;
        const k = if (pairs) c.slot() else 0;
        c.env.loop = l;
        if (pairs) c.env.key = k;
        var ps: std.ArrayList(CParam) = .empty;
        try ps.appendSlice(c.a, outer.params);
        if (params.len > 0) try ps.append(c.a, .{ .name = params[0], .src = .{ .slot = s } });
        if (params.len > 1) try ps.append(c.a, .{ .name = params[1], .src = if (pairs) .{ .slot = k } else .{ .index = l } });
        c.env.params = ps.items;
        const body = try c.nodes(b.body);
        c.env = outer;
        return .{ .each = .{ .e = e, .pairs = pairs, .loop = l, .slot = s, .key = k, .body = body, .inv = try c.nodes(b.inv) } };
    }
};

fn compileTree(a: Allocator, tree: []const Node) Allocator.Error!Prog {
    var c: Compiler = .{ .a = a, .env = .{ .stack = &.{0} } };
    const ops = try c.nodes(tree);
    return .{ .ops = ops, .nslots = c.nslots, .nloops = c.nloops };
}

const Loop = struct { i: i64 = 0, n: i64 = 0 };

const Render = struct {
    it: *Interp,
    root: Value,
    out: std.ArrayList(u8) = .empty,
    slots: []Value = &.{},
    loops: []Loop = &.{},

    fn a(r: *Render) Allocator {
        return r.it.alloc();
    }

    fn run(r: *Render, p: *const Prog, data: Value) Error!void {
        const slots = try r.a().alloc(Value, p.nslots);
        @memset(slots, Value.empty);
        slots[0] = data;
        const loops = try r.a().alloc(Loop, p.nloops);
        @memset(loops, .{});
        const os = r.slots;
        const ol = r.loops;
        r.slots = slots;
        r.loops = loops;
        defer {
            r.slots = os;
            r.loops = ol;
        }
        try r.ops(p.ops);
    }

    /// `rt::Get`: each step reads a key of a dict, or else an element of
    /// a list.
    fn get(r: *Render, v: Value, steps: []const []const u8) Error!Value {
        var cur = v;
        for (steps) |s| {
            if (try dict.getIfExists(r.it, cur, .{ .str = s })) |x| {
                cur = x;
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

    fn path(r: *Render, p: *const Path) Error!Value {
        const v: Value = switch (p.src) {
            .empty => return Value.empty,
            .slot => |k| r.slots[k],
            .root => r.root,
            .index => |l| .{ .int = r.loops[l].i },
            .first => |l| boolValue(r.loops[l].i == 0),
            .last => |l| boolValue(r.loops[l].i == r.loops[l].n - 1),
        };
        if (p.steps.len == 0) return v;
        if (p.ints) return r.get(v, p.steps);
        var cur = v;
        for (p.steps) |s| cur = try dict.getIfExists(r.it, cur, .{ .str = s }) orelse return Value.empty;
        return cur;
    }

    fn eval(r: *Render, e: *const Expr) Error!Value {
        switch (e.*) {
            .lit => |s| return .{ .str = s },
            .path => |*p| return r.path(p),
            .maybe => |*m| {
                if (try r.helper(m.name)) |h| return r.callHelper(h, &.{}, &.{}, false);
                return r.path(&m.path);
            },
            .call => |*c| {
                const h = try r.helper(c.name) orelse
                    return r.it.failCode("ZTCL TEMPLATE", "no helper \"{s}\"", .{c.name});
                return r.callHelper(h, c.args, c.hash, c.has_hash);
            },
        }
    }

    /// The helper `name`, a name of the tree.
    fn helper(r: *Render, name: []const u8) Error!?*Helper {
        const it = r.it;
        const s = try state(it);
        const backing = it.heap.backing;
        const gop = try s.helpers.getOrPut(backing, @intFromPtr(name.ptr));
        if (gop.found_existing) return gop.value_ptr.*;
        errdefer s.helpers.removeByPtr(gop.key_ptr);
        const full = try std.fmt.allocPrint(r.a(), "::ztcl::template::rt::helpers({s})", .{name});
        const v = try it.getVarQuiet(full) orelse {
            gop.value_ptr.* = null;
            return null;
        };
        if (s.cmds == null) s.cmds = .init(backing);
        const ca = s.cmds.?.allocator();
        const text = try it.str(v);
        const parsed = if (plainWord(text)) &[_]Value{v} else try it.list(v);
        const words = try ca.alloc(Value, parsed.len);
        for (words, parsed) |*w, p| w.* = .{ .str = try ca.dupe(u8, try it.str(p)) };
        var b: Builtin = .none;
        const pre = "::ztcl::template::rt::h::";
        if (words.len == 1 and std.mem.startsWith(u8, words[0].str, pre))
            b = std.meta.stringToEnum(Builtin, words[0].str[pre.len..]) orelse .none;
        const h = try ca.create(Helper);
        h.* = .{ .words = words, .builtin = b };
        gop.value_ptr.* = h;
        return h;
    }

    fn callHelper(r: *Render, h: *Helper, args: []const Expr, hash: []const Pair, has_hash: bool) Error!Value {
        const it = r.it;
        var buf: [8]Value = undefined;
        const n = h.words.len + args.len + 1;
        const words = if (n <= buf.len) buf[0..n] else try r.a().alloc(Value, n);
        @memcpy(words[0..h.words.len], h.words);
        for (args, h.words.len..) |*e, i| words[i] = try r.eval(e);
        var len = h.words.len + args.len;
        if (!has_hash) {
            if (try builtin(it, h.builtin, words[h.words.len..len])) |v| return v;
        } else {
            const kv = try r.a().alloc(Value, 2 * hash.len);
            for (hash, 0..) |*p, i| {
                kv[2 * i] = .{ .str = p.key };
                kv[2 * i + 1] = try r.eval(&p.e);
            }
            words[len] = try value.newList(r.a(), kv);
            len += 1;
        }
        const ns = it.ns;
        if (h.found == null or h.epoch != it.epoch or h.ns.ptr != ns.ptr or h.ns.len != ns.len or it.spaces.path_count != 0) {
            h.found = it.findCommand(h.words[0].str);
            h.epoch = it.epoch;
            h.ns = ns;
            if (h.found == null or it.spaces.path_count != 0) return it.evalWords(words[0..len]);
        }
        return it.evalWordsOf(words[0..len], h.found);
    }

    fn ops(r: *Render, list: []const Op) Error!void {
        const it = r.it;
        for (list) |*op| {
            try it.spendUnits(1);
            switch (op.*) {
                .text => |t| try r.out.appendSlice(r.a(), t),
                .out => |*o| {
                    const s = try it.str(try r.eval(&o.e));
                    if (o.esc) try esc.append(r.a(), &r.out, s) else try r.out.appendSlice(r.a(), s);
                },
                .partial => |*p| try r.partial(p.name, &p.ctx),
                .cond => |*c| {
                    const t = try truthy(it, try r.eval(&c.e));
                    try r.ops(if (t != c.neg) c.yes else c.no);
                },
                .with => |*w| {
                    const v = try r.eval(&w.e);
                    if (!try truthy(it, v)) {
                        try r.ops(w.no);
                    } else {
                        r.slots[w.slot] = v;
                        try r.ops(w.yes);
                    }
                },
                .each => |*e| try r.each(e),
            }
        }
    }

    fn each(r: *Render, e: anytype) Error!void {
        const it = r.it;
        const v = try r.eval(&e.e);
        // The count first, as the code of gen.zig: `dict size` or
        // `llength`, with their errors.
        const n: i64 = if (e.pairs) (try dict.sizeOf(it, v)).int else @intCast((try it.list(v)).len);
        const items = try it.list(v);
        const step: usize = if (e.pairs) 2 else 1;
        const lp = &r.loops[e.loop];
        const saved = lp.*;
        defer lp.* = saved;
        var i: i64 = 0;
        var at: usize = 0;
        while (at < items.len) : (at += step) {
            try it.spendUnits(1);
            if (e.pairs) {
                r.slots[e.key] = items[at];
                r.slots[e.slot] = if (at + 1 < items.len) items[at + 1] else Value.empty;
            } else r.slots[e.slot] = items[at];
            lp.* = .{ .i = i, .n = n };
            try r.ops(e.body);
            i += 1;
        }
        if (n == 0) try r.ops(e.inv);
    }

    fn partial(r: *Render, name: []const u8, ctx: *const Expr) Error!void {
        const it = r.it;
        const c = try r.eval(ctx);
        const s = try state(it);
        const id = s.partials.get(name) orelse
            return it.failCode("ZTCL TEMPLATE", "no partial \"{s}\"", .{name});
        try it.checkNative();
        if (it.nest >= it.max_nest) return it.fail("too many nested evaluations (infinite loop?)", .{});
        it.nest += 1;
        defer it.nest -= 1;
        try r.run(&s.tpls.items[id].prog, c);
    }
};
