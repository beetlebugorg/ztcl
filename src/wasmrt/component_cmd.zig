//! The components of `ztcl::wasm`: the handles, the links, and the calls.
//!
//! `component` decodes the bytes (`component.zig`) and gives a handle
//! `wasmcompN`. `instantiate` makes the core instances of the component in
//! their order and gives a handle `wasmcinstN`. The host gives each import
//! as a Tcl command prefix, and a component gets nothing else: no WASI
//! function, no memory of another program, and no handle. A missing import
//! is an error before the first core instance is made.
//!
//! A call checks its arguments before the code of the component runs. An
//! error after that point, such as a trap, a used limit, or an error of a
//! Tcl command, leaves the memory of the component in an unknown state, so
//! the instance takes no more calls. While a call runs, the instance cannot
//! be called again and cannot be deleted, as the component model asks.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("../interp/interp.zig");
const Interp = interp.Interp;
const Error = interp.Error;
const value = @import("../value.zig");
const dict = @import("../dict.zig");
const Value = value.Value;
const more = @import("../more.zig");
const mod = @import("module.zig");
const exec = @import("exec.zig");
const component = @import("component.zig");
const Component = component.Component;
const Ty = component.Ty;
const Pass = @import("component_values.zig").Pass;
const cmds = @import("cmd.zig");
const Check = @import("component_wit.zig").Check;
const nameOf = @import("component_wit.zig").nameOf;
const State = cmds.State;

pub const CompRec = struct {
    c: *Component,
    /// For each type, its names as Tcl values: the fields of a record, or
    /// the cases. A call uses these and makes no name.
    names: []const []const Value = &.{},
    /// The list that keeps the names in the heap of the interpreter.
    kept: Value = Value.empty,
    /// The count of instances, alive or deleted.
    uses: u32 = 0,
    deleted: bool = false,
};

/// A lowered import: the core function that calls a Tcl command.
const Host = struct {
    inst: *InstRec,
    lower: *const component.Lower,
    /// The command prefix, as in `TclHost` of `cmd.zig`.
    prefix: []u8 = &.{},
};

pub const InstRec = struct {
    st: *State,
    it: *Interp,
    comp: *CompRec,
    /// The core instances, one for each `Component.made` that is ready.
    insts: std.ArrayList(*exec.Instance) = .empty,
    /// One for each `Component.lowers`.
    hosts: []Host = &.{},
    /// A call runs.
    busy: bool = false,
    /// A call ended in the middle of the code.
    broken: bool = false,
    /// The most bytes of the values of a call, and the bytes that the call
    /// has left.
    most: u64 = default_most,
    left: u64 = 0,
    /// The code may not call an import now: its post-return function or its
    /// realloc function runs.
    closed: bool = false,
    next: ?*InstRec = null,
};

/// The most bytes that the values of one call have in the memory of the
/// component, in and out. `-most` changes it.
const default_most = 1 << 20;

const comp_prefix = "wasmcomp";
const inst_prefix = "wasmcinst";

pub fn isComponent(name: []const u8) bool {
    return std.mem.startsWith(u8, name, comp_prefix);
}

pub fn isInstance(name: []const u8) bool {
    return std.mem.startsWith(u8, name, inst_prefix);
}

/// Frees the records of `st`, after its store.
pub fn closeAll(gpa: std.mem.Allocator, st: *State) void {
    for (st.cinsts.items) |r| if (r) |x| freeInst(gpa, x);
    st.cinsts.deinit(gpa);
    while (st.czombies) |x| {
        st.czombies = x.next;
        freeInst(gpa, x);
    }
    for (st.comps.items) |r| if (r) |x| {
        freeComp(gpa, x);
    };
    st.comps.deinit(gpa);
}

fn freeComp(gpa: std.mem.Allocator, r: *CompRec) void {
    gpa.free(r.names);
    r.c.deinit();
    gpa.destroy(r);
}

fn freeInst(gpa: std.mem.Allocator, r: *InstRec) void {
    for (r.hosts) |h| gpa.free(h.prefix);
    gpa.free(r.hosts);
    r.insts.deinit(gpa);
    gpa.destroy(r);
}

/// Releases the core instances, the last one first. The record stays until
/// the end, because the store has functions that point to it.
fn retire(st: *State, r: *InstRec) void {
    var i = r.insts.items.len;
    while (i > 0) {
        i -= 1;
        st.store.release(r.insts.items[i]);
    }
    r.next = st.czombies;
    st.czombies = r;
}

// ---- Handles ----

fn find(comptime T: type, items: []const ?*T, name: []const u8, prefix: []const u8) ?*T {
    if (!std.mem.startsWith(u8, name, prefix)) return null;
    const i = std.fmt.parseInt(usize, name[prefix.len..], 10) catch return null;
    return if (i < items.len) items[i] else null;
}

fn findComp(it: *Interp, v: Value) Error!*CompRec {
    const name = try it.str(v);
    if (find(CompRec, (try cmds.state(it)).comps.items, name, comp_prefix)) |r| if (!r.deleted) return r;
    return it.failCode("ZTCL WASM HANDLE", "can not find wasm component \"{s}\"", .{name});
}

fn findInst(it: *Interp, v: Value) Error!*InstRec {
    const name = try it.str(v);
    return find(InstRec, (try cmds.state(it)).cinsts.items, name, inst_prefix) orelse
        it.failCode("ZTCL WASM HANDLE", "can not find wasm component instance \"{s}\"", .{name});
}

pub fn delete(it: *Interp, v: Value) Error!void {
    const st = try cmds.state(it);
    const gpa = cmds.storeAlloc(st);
    if (isComponent(try it.str(v))) {
        const r = try findComp(it, v);
        if (r.uses > 0) {
            r.deleted = true;
            return;
        }
        for (st.comps.items) |*x| if (x.* == r) {
            x.* = null;
        };
        it.release(r.kept);
        freeComp(gpa, r);
        return;
    }
    const r = try findInst(it, v);
    if (r.busy) return it.failCode("ZTCL WASM BUSY", "a call of the component instance runs", .{});
    for (st.cinsts.items) |*x| if (x.* == r) {
        x.* = null;
    };
    retire(st, r);
}

// ---- component ----

const wasi_help = "In Rust, build the plugin for the target wasm32-unknown-unknown";

pub fn cmdComponent(it: *Interp, argv: []const Value) Error!Value {
    if (argv.len < 3) return it.wrongArgs("ztcl::wasm component bytes ?-wit text? ?-world name?");
    const bytes = try more.bytesOf(it, argv[2]);
    var wit_text: ?[]const u8 = null;
    var world: []const u8 = "";
    var i: usize = 3;
    while (i < argv.len) : (i += 2) {
        const k = try it.str(argv[i]);
        if (i + 1 >= argv.len) return it.fail("missing value for option \"{s}\"", .{k});
        if (std.mem.eql(u8, k, "-wit")) {
            wit_text = try it.str(argv[i + 1]);
        } else if (std.mem.eql(u8, k, "-world")) {
            world = try it.str(argv[i + 1]);
        } else return it.failCode("TCL LOOKUP INDEX option", "bad option \"{s}\": must be -wit or -world", .{k});
    }
    if (world.len > 0 and wit_text == null) return it.failCode("ZTCL WASM WIT", "-world needs -wit", .{});
    const st = try cmds.state(it);
    const gpa = cmds.storeAlloc(st);
    var diag: mod.Diag = .{};
    const c = component.decode(gpa, bytes, &diag) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Malformed => return it.failCode("ZTCL WASM MALFORMED", "malformed component: {s} at byte {d}", .{ diag.msg, diag.offset }),
        error.Invalid => return it.failCode("ZTCL WASM INVALID", "invalid component: {s} at byte {d}", .{ diag.msg, diag.offset }),
        error.Unsupported => {
            const names = try component.wasiNames(it.alloc(), bytes);
            if (names.len > 0) return it.failCode("ZTCL WASM COMPONENT WASI", "the component imports WASI, which ztcl does not give to a component: {s}. " ++ wasi_help, .{try std.mem.join(it.alloc(), ", ", names[0..@min(names.len, 40)])});
            return it.failCode("ZTCL WASM COMPONENT UNSUPPORTED", "the component has {s} at byte {d}, which ztcl does not read", .{ diag.msg, diag.offset });
        },
    };
    errdefer c.deinit();
    if (wit_text) |text| try checkWorld(it, c, text, world);
    const r = try gpa.create(CompRec);
    errdefer gpa.destroy(r);
    r.* = .{ .c = c };
    const names = try gpa.alloc([]const Value, c.defs.items.len);
    errdefer gpa.free(names);
    r.kept = try typeNames(it, c, names);
    r.names = names;
    try st.comps.ensureUnusedCapacity(gpa, 1);
    try it.hold(r.kept);
    st.comps.appendAssumeCapacity(r);
    return .{ .str = try std.fmt.allocPrint(it.alloc(), comp_prefix ++ "{d}", .{st.comps.items.len - 1}) };
}

/// Checks the component against the world of `-wit`, before any code runs.
fn checkWorld(it: *Interp, c: *const Component, text: []const u8, world: []const u8) Error!void {
    try it.spendUnits(1 + text.len / 64);
    var k: Check = .{ .a = it.alloc(), .c = c };
    k.run(text, world) catch |e| return switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.Wit => it.failCode("ZTCL WASM WIT", "wrong WIT text: {s}", .{k.msg}),
        error.World => it.failCode("ZTCL WASM COMPONENT WORLD", "{s}", .{k.msg}),
        error.Unsupported => it.failCode("ZTCL WASM COMPONENT UNSUPPORTED", "{s}, which ztcl does not support", .{k.msg}),
    };
}

/// Fills `out` with the names of each type of `c`. The result is the list
/// that has them all.
fn typeNames(it: *Interp, c: *const Component, out: [][]const Value) Error!Value {
    const a = it.alloc();
    const all = try a.alloc(Value, out.len);
    for (c.defs.items, all, out) |def, *v, *o| {
        const l = try a.alloc(Value, switch (def.kind) {
            .record => |fs| fs.len,
            .variant => |cs| cs.len,
            .@"enum", .flags => |ns| ns.len,
            .result => 2,
            else => 0,
        });
        switch (def.kind) {
            .record => |fs| for (fs, l) |f, *x| {
                x.* = try nameValue(it, f.name);
            },
            .variant => |cs| for (cs, l) |f, *x| {
                x.* = try nameValue(it, f.name);
            },
            .@"enum", .flags => |ns| for (ns, l) |n, *x| {
                x.* = try nameValue(it, n);
            },
            .result => @memcpy(l, &[_]Value{ .{ .str = "ok" }, .{ .str = "error" } }),
            else => {},
        }
        v.* = try value.wrapList(a, l);
        o.* = if (l.len == 0) &.{} else v.list.items();
    }
    return value.wrapList(a, all);
}

// ---- instantiate ----

const MakeCtx = struct {
    st: *State,
    r: *InstRec,
    a: std.mem.Allocator,

    fn run(x: *MakeCtx) !void {
        const r = x.r;
        const c = r.comp.c;
        // The core functions of the imports, one for each canon lower.
        const lowered = try x.a.alloc(u32, c.lowers.items.len);
        for (c.lowers.items, r.hosts, lowered) |l, *h, *o|
            o.* = try x.st.store.addHost(.{ .params = l.params, .results = l.results }, .{ .ctx = h, .call = hostCall });
        for (c.made.items) |made| {
            const imports = try x.a.alloc(exec.Extern, made.imports.len);
            for (made.imports, imports) |item, *o| o.* = switch (item) {
                .func => |f| .{ .func = switch (f.src) {
                    .lower => |i| lowered[i],
                    .place => |p| externOf(r, p).func,
                } },
                .table, .mem, .global, .tag => |p| externOf(r, p),
            };
            try r.insts.ensureUnusedCapacity(cmds.storeAlloc(x.st), 1);
            r.insts.appendAssumeCapacity(try x.st.store.instantiate(c.modules.items[made.module], imports));
        }
    }
};

pub fn externOf(r: *const InstRec, p: component.Place) exec.Extern {
    const inst = r.insts.items[p.inst];
    const e = inst.module.exports[p.at];
    return switch (e.kind) {
        .func => .{ .func = inst.funcs[e.index] },
        .table => .{ .table = inst.tables[e.index] },
        .mem => .{ .mem = inst.mems[e.index] },
        .global => .{ .global = inst.globals[e.index] },
        .tag => .{ .tag = inst.tags[e.index] },
    };
}

/// The command prefixes of the imports of `c`, from the dict of `-imports`.
fn prefixes(it: *Interp, c: *const Component, given: ?Value) Error![]const Value {
    const a = it.alloc();
    const top = if (given) |v| try dict.flatPairs(it, v) else &.{};
    const out = try a.alloc(Value, c.imports.items.len);
    var missing: std.ArrayList(u8) = .empty;
    var count: usize = 0;
    var has_wasi = false;
    // The imports of one interface are together.
    var module: []const u8 = "";
    var inner: []const Value = &.{};
    for (c.imports.items, out) |imp, *o| {
        if (!std.mem.eql(u8, imp.module, module)) {
            module = imp.module;
            inner = if (try cmds.lookupPair(it, top, module)) |v| try dict.flatPairs(it, v) else &.{};
        }
        if (try cmds.lookupPair(it, if (imp.module.len == 0) top else inner, imp.name)) |p| {
            if ((try it.list(p)).len == 0) return it.failCode("ZTCL WASM LINK", "the command for the import \"{s}\" is empty", .{try nameOf(a, imp)});
            o.* = p;
            continue;
        }
        count += 1;
        if (std.mem.startsWith(u8, imp.module, "wasi:")) has_wasi = true;
        if (count <= 20) {
            if (count > 1) try missing.appendSlice(a, ", ");
            try missing.appendSlice(a, try std.fmt.allocPrint(a, "\"{s}\"", .{try nameOf(a, imp)}));
        }
    }
    if (count == 0) return out;
    if (count > 20) try missing.appendSlice(a, try std.fmt.allocPrint(a, ", and {d} more", .{count - 20}));
    return it.failCode("ZTCL WASM LINK", "missing import{s} {s}{s}", .{ if (count == 1) "" else "s", missing.items, if (has_wasi) ". " ++ wasi_help else "" });
}

pub fn cmdInstantiate(it: *Interp, argv: []const Value) Error!Value {
    const cr = try findComp(it, argv[2]);
    const st = try cmds.state(it);
    const gpa = cmds.storeAlloc(st);
    var imports: ?Value = null;
    var limit: ?u64 = null;
    var most: u64 = default_most;
    var i: usize = 3;
    while (i < argv.len) : (i += 2) {
        const k = try it.str(argv[i]);
        if (i + 1 >= argv.len) return it.fail("missing value for option \"{s}\"", .{k});
        if (std.mem.eql(u8, k, "-imports")) {
            imports = argv[i + 1];
        } else if (std.mem.eql(u8, k, "-limit")) {
            limit = try cmds.limitOf(it, argv[i + 1]);
        } else if (std.mem.eql(u8, k, "-most")) {
            most = try mostOf(it, argv[i + 1]);
        } else return it.failCode("TCL LOOKUP INDEX option", "bad option \"{s}\" for a component: must be -imports, -limit, or -most", .{k});
    }
    const c = cr.c;
    const words = try prefixes(it, c, imports);
    const r = try gpa.create(InstRec);
    r.* = .{ .st = st, .it = it, .comp = cr, .most = most, .left = most };
    // The store can point to the record from here on. The component stays
    // for it, also after an error.
    cr.uses += 1;
    var done = false;
    errdefer if (!done) retire(st, r);
    r.hosts = try gpa.alloc(Host, c.lowers.items.len);
    for (r.hosts, c.lowers.items) |*h, *l| h.* = .{ .inst = r, .lower = l };
    for (r.hosts) |*h| h.prefix = try gpa.dupe(u8, try it.str(words[h.lower.import]));
    var ctx: MakeCtx = .{ .st = st, .r = r, .a = it.alloc() };
    r.busy = true;
    defer r.busy = false;
    try enter(it, st, limit, &ctx, MakeCtx.run);
    // Not before the code ran: a Tcl command can make instances too.
    try st.cinsts.append(gpa, r);
    done = true;
    return .{ .str = try std.fmt.allocPrint(it.alloc(), inst_prefix ++ "{d}", .{st.cinsts.items.len - 1}) };
}

fn mostOf(it: *Interp, v: Value) Error!u64 {
    const n = try it.int(v);
    if (n < 0 or n > std.math.maxInt(i32)) return it.failCode("ZTCL WASM MOST", "the value of -most must be from 0 to 2147483647", .{});
    return @intCast(n);
}

/// Runs code of a component under the limit `limit`.
fn enter(it: *Interp, st: *State, limit: ?u64, ctx: anytype, comptime f: anytype) Error!void {
    // The counts of `State.cur` are for the instances of plain modules.
    const outer = st.cur;
    st.cur = null;
    defer st.cur = outer;
    return cmds.withLimit(void, it, st, limit, ctx, f);
}

// ---- Calls ----

const CallCtx = struct {
    st: *State,
    r: *InstRec,
    f: component.FuncDef,
    lift: component.Lift,
    args: []const Value,
    result: Value = Value.empty,

    fn run(x: *CallCtx) !void {
        const r = x.r;
        var p = Pass.init(r, x.lift.opts);
        var slots: [component.max_flat_params]u64 = @splat(0);
        const params = slots[0..x.lift.core.params.len];
        try p.lowerParams(x.f, x.args, params);
        defer cmds.holdBelowFloor(r.it, x.st);
        // The code of the function runs from here on. An error leaves its
        // memory in an unknown state.
        r.broken = true;
        var one: [component.max_flat_results]u64 = @splat(0);
        const results = one[0..x.lift.core.results.len];
        try x.st.store.invoke(coreFunc(r, x.lift.core), params, results);
        x.result = try p.liftResult(x.f, results);
        if (x.lift.opts.post) |post| {
            r.closed = true;
            defer r.closed = false;
            try x.st.store.invoke(coreFunc(r, post), results, &.{});
        }
        r.broken = false;
    }
};

pub fn coreFunc(r: *const InstRec, f: component.CoreFunc) u32 {
    return externOf(r, f.src.place).func;
}

pub fn cmdCall(it: *Interp, argv: []const Value) Error!Value {
    const r = try findInst(it, argv[2]);
    const c = r.comp.c;
    const name = try it.str(argv[3]);
    const e = c.findExport(name) orelse return it.failCode("ZTCL WASM EXPORT", "the component has no function \"{s}\"", .{name});
    var limit: ?u64 = null;
    var most = r.most;
    var i: usize = 4;
    while (i < argv.len) {
        const s = try it.str(argv[i]);
        if (std.mem.eql(u8, s, "--")) {
            i += 1;
            break;
        }
        const is_limit = std.mem.eql(u8, s, "-limit");
        if (!is_limit and !std.mem.eql(u8, s, "-most")) break;
        if (i + 1 >= argv.len) return it.fail("missing value for option \"{s}\"", .{s});
        if (is_limit) limit = try cmds.limitOf(it, argv[i + 1]) else most = try mostOf(it, argv[i + 1]);
        i += 2;
    }
    const f = c.funcs.items[e.func.type];
    const args = argv[i..];
    if (args.len != f.params.len) return it.failCode("ZTCL WASM ARGS", "the function \"{s}\" has {d} parameters and got {d} arguments", .{ name, f.params.len, args.len });
    if (r.busy) return it.failCode("ZTCL WASM BUSY", "a call of the component instance runs", .{});
    if (r.broken) return it.failCode("ZTCL WASM BROKEN", "an earlier call of the component instance ended with an error: make a new instance", .{});
    r.busy = true;
    defer r.busy = false;
    r.left = most;
    var ctx: CallCtx = .{ .st = r.st, .r = r, .f = f, .lift = e.func.src.lift, .args = args };
    try enter(it, r.st, limit, &ctx, CallCtx.run);
    return ctx.result;
}

fn hostCall(ctx: ?*anyopaque, s: *exec.Store, args: []const u64, results: []u64) exec.Error!void {
    _ = s;
    const h: *Host = @ptrCast(@alignCast(ctx.?));
    const r = h.inst;
    const it = r.it;
    defer cmds.holdBelowFloor(it, r.st);
    var p = Pass.init(r, h.lower.opts);
    if (r.closed) return p.trap("cannot leave component instance");
    const f = r.comp.c.funcs.items[r.comp.c.imports.items[h.lower.import].type];
    const words = try p.tcl(hostWords(it, h, f.params.len));
    try p.liftParams(f, args, words[words.len - f.params.len ..]);
    const v = try p.tcl(it.evalWords(words));
    try p.lowerResult(f, v, args, results);
}

/// The words of the command prefix, and room for `n` more.
fn hostWords(it: *Interp, h: *const Host, n: usize) Error![]Value {
    const a = it.alloc();
    const prefix = try it.list(.{ .str = try a.dupe(u8, h.prefix) });
    const words = try a.alloc(Value, prefix.len + n);
    @memcpy(words[0..prefix.len], prefix);
    @memset(words[prefix.len..], Value.empty);
    return words;
}

// ---- Introspection ----

/// A copy of a name of a component, because `delete` frees the component.
fn nameValue(it: *Interp, name: []const u8) Error!Value {
    return .{ .str = try it.alloc().dupe(u8, name) };
}

/// The Tcl form of a type: the name of a primitive type, or a list of the
/// kind and its parts.
fn typeValue(it: *Interp, c: *const Component, ty: Ty) Error!Value {
    try it.spendUnits(1);
    const a = it.alloc();
    const def = c.defs.items[ty];
    var out: std.ArrayList(Value) = .empty;
    if (def.kind == .prim) return .{ .str = @tagName(def.kind.prim) };
    try out.append(a, .{ .str = @tagName(def.kind) });
    switch (def.kind) {
        .prim => unreachable,
        .list, .option => |x| try out.append(a, try typeValue(it, c, x)),
        .result => |x| {
            try out.append(a, try optType(it, c, x.ok));
            try out.append(a, try optType(it, c, x.err));
        },
        .tuple => |ts| {
            const l = try a.alloc(Value, ts.len);
            for (ts, l) |x, *o| o.* = try typeValue(it, c, x);
            try out.append(a, try value.wrapList(a, l));
        },
        .record => |fs| try out.append(a, try fieldsValue(it, c, fs)),
        .variant => |cs| {
            const l = try a.alloc(Value, 2 * cs.len);
            for (cs, 0..) |x, i| {
                l[2 * i] = try nameValue(it, x.name);
                l[2 * i + 1] = try optType(it, c, x.ty);
            }
            try out.append(a, try value.wrapList(a, l));
        },
        .@"enum", .flags => |ns| {
            const l = try a.alloc(Value, ns.len);
            for (ns, l) |n, *o| o.* = try nameValue(it, n);
            try out.append(a, try value.wrapList(a, l));
        },
    }
    return value.wrapList(a, out.items);
}

fn optType(it: *Interp, c: *const Component, ty: ?Ty) Error!Value {
    return if (ty) |x| typeValue(it, c, x) else Value.empty;
}

fn fieldsValue(it: *Interp, c: *const Component, fs: []const component.Field) Error!Value {
    const l = try it.alloc().alloc(Value, 2 * fs.len);
    for (fs, 0..) |f, i| {
        l[2 * i] = try nameValue(it, f.name);
        l[2 * i + 1] = try typeValue(it, c, f.ty);
    }
    return value.wrapList(it.alloc(), l);
}

/// `{PARAMS RESULT}`: a dict of the parameters, and the type of the result.
fn funcValue(it: *Interp, c: *const Component, f: component.FuncDef) Error!Value {
    const out = try it.alloc().alloc(Value, 2);
    out[0] = try fieldsValue(it, c, f.params);
    out[1] = try optType(it, c, f.result);
    return value.wrapList(it.alloc(), out);
}

pub fn exports(it: *Interp, v: Value) Error!Value {
    const c = if (isInstance(try it.str(v))) (try findInst(it, v)).comp.c else (try findComp(it, v)).c;
    const out = try it.alloc().alloc(Value, 3 * c.exports.items.len);
    for (c.exports.items, 0..) |e, i| {
        out[3 * i] = try nameValue(it, e.name);
        out[3 * i + 1] = .{ .str = "func" };
        out[3 * i + 2] = try funcValue(it, c, c.funcs.items[e.func.type]);
    }
    return value.wrapList(it.alloc(), out);
}

pub fn imports_(it: *Interp, v: Value) Error!Value {
    const c = (try findComp(it, v)).c;
    const out = try it.alloc().alloc(Value, 4 * c.imports.items.len);
    for (c.imports.items, 0..) |e, i| {
        out[4 * i] = try nameValue(it, e.module);
        out[4 * i + 1] = try nameValue(it, e.name);
        out[4 * i + 2] = .{ .str = "func" };
        out[4 * i + 3] = try funcValue(it, c, c.funcs.items[e.type]);
    }
    return value.wrapList(it.alloc(), out);
}

pub fn info(it: *Interp, v: Value) Error!Value {
    const c = (try findComp(it, v)).c;
    const out = try it.alloc().alloc(Value, 8);
    const names = [_][]const u8{ "modules", "instances", "imports", "exports" };
    const counts = [_]usize{ c.modules.items.len, c.made.items.len, c.imports.items.len, c.exports.items.len };
    for (names, counts, 0..) |n, k, i| {
        out[2 * i] = .{ .str = n };
        out[2 * i + 1] = .{ .int = @intCast(k) };
    }
    return value.wrapList(it.alloc(), out);
}
