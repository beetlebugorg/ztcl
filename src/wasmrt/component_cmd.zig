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
const scalar = @import("../scalar.zig");
const mod = @import("module.zig");
const exec = @import("exec.zig");
const component = @import("component.zig");
const Component = component.Component;
const Ty = component.Ty;
const cmds = @import("cmd.zig");
const State = cmds.State;

pub const CompRec = struct {
    c: *Component,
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
    /// The code may not call an import now: its post-return function runs.
    closed: bool = false,
    next: ?*InstRec = null,
};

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
        x.c.deinit();
        gpa.destroy(x);
    };
    st.comps.deinit(gpa);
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
        r.c.deinit();
        gpa.destroy(r);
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
    if (argv.len != 3) return it.wrongArgs("ztcl::wasm component bytes");
    const bytes = try more.bytesOf(it, argv[2]);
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
    const r = try gpa.create(CompRec);
    r.* = .{ .c = c };
    errdefer gpa.destroy(r);
    try st.comps.append(gpa, r);
    return .{ .str = try std.fmt.allocPrint(it.alloc(), comp_prefix ++ "{d}", .{st.comps.items.len - 1}) };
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

fn externOf(r: *const InstRec, p: component.Place) exec.Extern {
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

fn nameOf(a: std.mem.Allocator, i: component.Import) ![]const u8 {
    return if (i.module.len == 0) i.name else std.fmt.allocPrint(a, "{s} {s}", .{ i.module, i.name });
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
    var i: usize = 3;
    while (i < argv.len) : (i += 2) {
        const k = try it.str(argv[i]);
        if (i + 1 >= argv.len) return it.fail("missing value for option \"{s}\"", .{k});
        if (std.mem.eql(u8, k, "-imports")) {
            imports = argv[i + 1];
        } else if (std.mem.eql(u8, k, "-limit")) {
            limit = try cmds.limitOf(it, argv[i + 1]);
        } else return it.failCode("TCL LOOKUP INDEX option", "bad option \"{s}\" for a component: must be -imports or -limit", .{k});
    }
    const c = cr.c;
    const words = try prefixes(it, c, imports);
    const r = try gpa.create(InstRec);
    r.* = .{ .st = st, .it = it, .comp = cr };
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
    lift: component.Lift,
    args: []const u64,
    results: []u64,

    fn run(x: *CallCtx) !void {
        try x.st.store.invoke(coreFunc(x.r, x.lift.core), x.args, x.results);
        const post = x.lift.opts.post orelse return;
        x.r.closed = true;
        defer x.r.closed = false;
        try x.st.store.invoke(coreFunc(x.r, post), x.results, &.{});
    }
};

fn coreFunc(r: *const InstRec, f: component.CoreFunc) u32 {
    return externOf(r, f.src.place).func;
}

pub fn cmdCall(it: *Interp, argv: []const Value) Error!Value {
    const r = try findInst(it, argv[2]);
    const st = r.st;
    const c = r.comp.c;
    const name = try it.str(argv[3]);
    const e = c.findExport(name) orelse return it.failCode("ZTCL WASM EXPORT", "the component has no function \"{s}\"", .{name});
    var limit: ?u64 = null;
    var i: usize = 4;
    while (i < argv.len) {
        const s = try it.str(argv[i]);
        if (std.mem.eql(u8, s, "--")) {
            i += 1;
            break;
        }
        if (!std.mem.eql(u8, s, "-limit")) break;
        if (i + 1 >= argv.len) return it.fail("missing value for option \"-limit\"", .{});
        limit = try cmds.limitOf(it, argv[i + 1]);
        i += 2;
    }
    const f = c.funcs.items[e.func.type];
    const args = argv[i..];
    if (args.len != f.params.len) return it.failCode("ZTCL WASM ARGS", "the function \"{s}\" has {d} parameters and got {d} arguments", .{ name, f.params.len, args.len });
    if (r.broken) return it.failCode("ZTCL WASM BROKEN", "an earlier call of the component instance ended with an error: make a new instance", .{});
    if (r.busy) return it.failCode("ZTCL WASM BUSY", "a call of the component instance runs", .{});
    const lift = e.func.src.lift;
    const slots = try it.alloc().alloc(u64, lift.core.params.len);
    const results = try it.alloc().alloc(u64, lift.core.results.len);
    try checkPlain(it, c, name, f);
    for (f.params, args, slots) |p, v, *o| o.* = try lower(it, plain(c, p.ty).?, v);
    r.busy = true;
    defer r.busy = false;
    var ctx: CallCtx = .{ .st = st, .r = r, .lift = lift, .args = slots, .results = results };
    errdefer r.broken = true;
    try enter(it, st, limit, &ctx, CallCtx.run);
    const ty = f.result orelse return Value.empty;
    return lift1(it, plain(c, ty).?, results[0]);
}

fn hostCall(ctx: ?*anyopaque, s: *exec.Store, args: []const u64, results: []u64) exec.Error!void {
    _ = s;
    const h: *Host = @ptrCast(@alignCast(ctx.?));
    const it = h.inst.it;
    defer cmds.holdBelowFloor(it, h.inst.st);
    return hostRun(it, h, args, results) catch |e| {
        if (e == error.OutOfMemory) return error.OutOfMemory;
        h.inst.st.pending = e;
        return error.HostError;
    };
}

fn hostRun(it: *Interp, h: *Host, args: []const u64, results: []u64) Error!void {
    if (h.inst.closed) return it.failCode("ZTCL WASM TRAP {call of an import after the return}", "wasm trap: call of an import after the return", .{});
    const c = h.inst.comp.c;
    const imp = c.imports.items[h.lower.import];
    const f = c.funcs.items[imp.type];
    try checkPlain(it, c, imp.name, f);
    const a = it.alloc();
    const prefix = try it.list(.{ .str = try a.dupe(u8, h.prefix) });
    const words = try a.alloc(Value, prefix.len + args.len);
    @memcpy(words[0..prefix.len], prefix);
    for (f.params, args, words[prefix.len..]) |p, x, *w| w.* = try lift1(it, plain(c, p.ty).?, x);
    const v = try it.evalWords(words);
    if (f.result) |ty| results[0] = try lower(it, plain(c, ty).?, v);
}

// ---- Values ----

/// The primitive type of one flat value, or null for another type.
fn plain(c: *const Component, ty: Ty) ?component.Prim {
    return switch (c.defs.items[ty].kind) {
        .prim => |p| if (p == .string) null else p,
        else => null,
    };
}

/// An error when a value of `f` is not a number, a boolean, or a character.
fn checkPlain(it: *Interp, c: *const Component, name: []const u8, f: component.FuncDef) Error!void {
    for (f.params) |p| if (plain(c, p.ty) == null) return notPlain(it, c, name, p.ty);
    if (f.result) |ty| if (plain(c, ty) == null) return notPlain(it, c, name, ty);
}

fn notPlain(it: *Interp, c: *const Component, name: []const u8, ty: Ty) Error {
    return it.failCode("ZTCL WASM COMPONENT UNSUPPORTED", "the function \"{s}\" has a value of the type {s}, which ztcl does not pass yet", .{ name, try it.str(try typeValue(it, c, ty)) });
}

fn wrong(it: *Interp, p: component.Prim, v: Value) Error {
    return it.failCode("ZTCL WASM VALUE", "expected {s} but got \"{s}\"", .{ @tagName(p), try it.str(v) });
}

/// The flat core value of `v`.
fn lower(it: *Interp, p: component.Prim, v: Value) Error!u64 {
    switch (p) {
        .bool => return @intFromBool(scalar.booleanWord(try it.str(v)) orelse return wrong(it, p, v)),
        .s8 => return signed(it, i8, p, v),
        .s16 => return signed(it, i16, p, v),
        .s32 => return signed(it, i32, p, v),
        .s64 => return signed(it, i64, p, v),
        .u8, .u16, .u32 => {
            const n = v.asIntStrict() orelse return wrong(it, p, v);
            const max: i64 = switch (p) {
                .u8 => 0xff,
                .u16 => 0xffff,
                else => 0xffff_ffff,
            };
            if (n < 0 or n > max) return wrong(it, p, v);
            return @intCast(n);
        },
        .u64 => {
            if (v.asIntStrict()) |n| return if (n < 0) wrong(it, p, v) else @intCast(n);
            return std.fmt.parseInt(u64, try it.str(v), 10) catch wrong(it, p, v);
        },
        .f32, .f64 => {
            const d: f64 = switch (v.asNumber() orelse return wrong(it, p, v)) {
                .int => |x| @floatFromInt(x),
                .double => |x| x,
                else => unreachable,
            };
            return if (p == .f32) @as(u32, @bitCast(@as(f32, @floatCast(d)))) else @bitCast(d);
        },
        .char => {
            const s = try it.str(v);
            // Tcl keeps the character NUL as the two bytes C0 80.
            if (std.mem.eql(u8, s, "\xc0\x80")) return 0;
            const n = std.unicode.utf8ByteSequenceLength(if (s.len > 0) s[0] else 0xff) catch return wrong(it, p, v);
            if (n != s.len) return wrong(it, p, v);
            return std.unicode.utf8Decode(s) catch wrong(it, p, v);
        },
        .string => unreachable,
    }
}

fn signed(it: *Interp, comptime T: type, p: component.Prim, v: Value) Error!u64 {
    const n = v.asIntStrict() orelse return wrong(it, p, v);
    const x = std.math.cast(T, n) orelse return wrong(it, p, v);
    if (T == i64) return @bitCast(n);
    return @as(u32, @bitCast(@as(i32, x)));
}

/// The Tcl value of the flat core value `x`. The code of the component made
/// `x`, so the bits above a small type are cut off, as the canonical ABI
/// says.
fn lift1(it: *Interp, p: component.Prim, x: u64) Error!Value {
    const w: u32 = @truncate(x);
    return switch (p) {
        .bool => .{ .int = @intFromBool(w != 0) },
        .s8 => .{ .int = @as(i8, @bitCast(@as(u8, @truncate(w)))) },
        .u8 => .{ .int = w & 0xff },
        .s16 => .{ .int = @as(i16, @bitCast(@as(u16, @truncate(w)))) },
        .u16 => .{ .int = w & 0xffff },
        .s32 => .{ .int = @as(i32, @bitCast(w)) },
        .u32 => .{ .int = w },
        .s64 => .{ .int = @bitCast(x) },
        .u64 => if (x <= std.math.maxInt(i64)) .{ .int = @intCast(x) } else .{ .str = try std.fmt.allocPrint(it.alloc(), "{d}", .{x}) },
        .f32 => .{ .double = @as(f32, @bitCast(w)) },
        .f64 => .{ .double = @bitCast(x) },
        .char => {
            const out = try it.alloc().alloc(u8, 4);
            const n = std.unicode.utf8Encode(std.math.cast(u21, w) orelse return badChar(it), out) catch return badChar(it);
            return .{ .str = out[0..n] };
        },
        .string => unreachable,
    };
}

fn badChar(it: *Interp) Error {
    return it.failCode("ZTCL WASM TRAP {invalid character}", "wasm trap: invalid character", .{});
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
