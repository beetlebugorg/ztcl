//! The stack switching of WebAssembly: continuations, with `cont.new`,
//! `cont.bind`, `suspend`, `resume`, `resume_throw`, `resume_throw_ref`,
//! and `switch`.
//!
//! `compile` checks the operands of each instruction on the stack of
//! `Compiler`. The clauses of a `resume`, `on $tag $label` and `on $tag
//! switch`, go in `Func.catches` beside the clauses of `try_table`, with
//! their label in `Func.targets`, so a suspend branches as a catch does.
//!
//! The interpreter runs the calls of wasm in one loop, on one value
//! stack and one list of frames. A continuation runs on a fiber: its own
//! value stack and list of frames, which `resume` puts in the store in
//! place of those of the resumer, and its registers while it does not
//! run. The resumer becomes the parent of the fiber, and the clauses of
//! its `resume` are the handlers of the fiber. A continuation can be a
//! chain of fibers: from the top fiber, where it suspended, down to the
//! bottom fiber, which a handler resumed.
//!
//! `suspend` looks for a clause of its tag in the handlers of each fiber
//! down from the current one. The fibers from the current one down to
//! the fiber of the clause become a new continuation, and the loop goes
//! back to the parent of that fiber, at the label of the clause, with
//! the values of the tag and the new continuation. A return from the
//! first function of a fiber ends the fiber and gives its results to its
//! parent, after its `resume`. An exception that leaves a fiber goes on
//! in its parent at the `resume`. `switch` suspends to a clause `on $tag
//! switch` and resumes the target continuation in the place of the
//! current one, under the same parent.
//!
//! Each run of the interpreter has an entry fiber, the stack of its
//! caller. A suspend finds no clause below the entry fiber, so it never
//! crosses a host function: it traps as an unhandled tag.
//!
//! A continuation is a GC object of its continuation type, with its top
//! and bottom fibers and the values that `cont.bind` gave it. A resume
//! takes them, so a second resume traps. The live fibers have a cap, and
//! their stacks count in the memory limit, as do the depth of resumes.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const mod = @import("module.zig");
const exec = @import("exec.zig");
const gc = @import("gc.zig");
const Compiler = mod.Compiler;
const DecodeError = mod.DecodeError;
const ValType = mod.ValType;
const FuncType = mod.FuncType;
const Ins = mod.Ins;
const Store = exec.Store;
const Instance = exec.Instance;
const Error = exec.Error;

/// The most live fibers of a store.
pub const max_fibers: usize = 10_000;
/// The most fibers in one chain of resumes.
pub const max_depth: usize = 10_000;

pub const State = enum { fresh, suspended, running, done };

pub const Fiber = struct {
    stack: []u64 = &.{},
    frames: std.ArrayList(exec.Frame) = .empty,
    /// The registers of the loop while the fiber does not run.
    func: *const mod.Func = undefined,
    inst: *Instance = undefined,
    fp: usize = 0,
    sp: usize = 0,
    pc: usize = 0,
    base: usize = 0,
    /// The resumer, and the clauses of its resume:
    /// `parent.func.catches[hfirst .. hfirst + hn]`.
    parent: ?*Fiber = null,
    hfirst: u32 = 0,
    hn: u32 = 0,
    /// The function of a fresh fiber: its address in the store.
    fresh: u32 = 0,
    state: State = .fresh,
    /// An entry fiber: the fiber that its run left. `shared`: a nested
    /// run left this fiber, and its stack is the one of the store.
    outer: ?*Fiber = null,
    shared: bool = false,
};

// ---- Validation ----

fn contType(k: *Compiler, x: u32) DecodeError!*const FuncType {
    const ts = k.c.m.types;
    if (x >= ts.len) return k.err("unknown type");
    if (ts[x].kind != .cont) return k.err("non-continuation type");
    return &ts[x];
}

fn funcOf(k: *Compiler, ct: *const FuncType) *const FuncType {
    return &k.c.m.types[ct.cont_fn];
}

/// The continuation type of the reference `t`, or null.
fn contOfRef(k: *Compiler, t: ValType) ?*const FuncType {
    const x = t.index() orelse return null;
    if (x >= k.c.m.types.len or k.c.m.types[x].kind != .cont) return null;
    return &k.c.m.types[x];
}

fn refTo(x: u32, nullable: bool) ValType {
    return ValType.ref(nullable, ValType.idx_bit | x);
}

/// The clauses of a resume, into `Func.catches`. `res` are the results
/// of the continuation. Gives the index of the first one and the count.
fn handlers(k: *Compiler, res: []const ValType) DecodeError!struct { u32, u32 } {
    const r = k.r;
    const a = k.c.a;
    const n = try r.u32_();
    if (n > 100_000) return r.fail("too many handlers");
    const first: u32 = @intCast(k.catches.items.len);
    for (0..n) |_| {
        const kind = try r.byte();
        const tg = try r.u32_();
        const tt = &k.c.m.types[try k.tag(tg)];
        switch (kind) {
            0 => {
                const d = try r.u32_();
                const lt = (try k.label(d)).labelTypes();
                if (lt.len == 0) return k.err("type mismatch");
                const last = lt[lt.len - 1];
                const ct = contOfRef(k, last) orelse return k.err("type mismatch: instruction requires concrete continuation reference type");
                const f = funcOf(k, ct);
                // The continuation of the suspend takes the results of
                // the tag and gives the results of the resumed one.
                if (!k.subs(tt.params, lt[0 .. lt.len - 1])) return k.err("type mismatch");
                if (!k.subs(f.params, tt.results) or !k.subs(res, f.results)) return k.err("type mismatch");
                const idx: u32 = @intCast(k.targets.items.len);
                try k.targets.append(a, undefined);
                k.targets.items[idx] = try k.branchTo(d, idx, true);
                try k.catches.append(a, .{ .kind = .on_label, .tag = tg, .target = idx, .ty = last.index().? });
            },
            1 => {
                if (tt.params.len != 0) return k.err("type mismatch");
                try k.catches.append(a, .{ .kind = .on_switch, .tag = tg, .target = 0 });
            },
            else => return r.fail("malformed handler"),
        }
    }
    return .{ first, @intCast(n) };
}

/// The opcodes 0xE0 to 0xE6.
pub fn compile(k: *Compiler, b: u8) DecodeError!void {
    const r = k.r;
    k.c.m.features.stack_switching = true;
    switch (b) {
        0xe0 => {
            const x = try r.u32_();
            const ct = try contType(k, x);
            try k.pop(refTo(ct.cont_fn, true));
            try k.pushT(refTo(x, false));
            try k.emit(.{ .op = b, .a = x });
        },
        0xe1 => {
            const x = try r.u32_();
            const y = try r.u32_();
            const f1 = funcOf(k, try contType(k, x));
            const f2 = funcOf(k, try contType(k, y));
            if (f1.params.len < f2.params.len) return k.err("type mismatch");
            const n = f1.params.len - f2.params.len;
            if (!k.subs(f2.params, f1.params[n..]) or !k.subs(f1.results, f2.results)) return k.err("type mismatch");
            try k.pop(refTo(x, true));
            try k.pops(f1.params[0..n]);
            try k.pushT(refTo(y, false));
            try k.emit(.{ .op = b, .a = y, .b = mod.slots(f1.params[0..n]) });
        },
        0xe2 => {
            const tg = try r.u32_();
            const tt = &k.c.m.types[try k.tag(tg)];
            try k.pops(tt.params);
            try k.pushes(tt.results);
            try k.emit(.{ .op = b, .a = tg });
        },
        0xe3 => {
            const x = try r.u32_();
            const f = funcOf(k, try contType(k, x));
            const h = try handlers(k, f.results);
            try k.pop(refTo(x, true));
            try k.pops(f.params);
            try k.pushes(f.results);
            try k.emit(.{ .op = b, .a = h[0], .b = h[1] });
        },
        0xe4 => {
            const x = try r.u32_();
            const tg = try r.u32_();
            const tt = &k.c.m.types[try k.tag(tg)];
            const f = funcOf(k, try contType(k, x));
            const h = try handlers(k, f.results);
            try k.pop(refTo(x, true));
            try k.pops(tt.params);
            try k.pushes(f.results);
            try k.emit(.{ .op = b, .a = h[0], .b = h[1] | (@as(u64, tg) << 32) });
        },
        0xe5 => {
            const x = try r.u32_();
            const f = funcOf(k, try contType(k, x));
            const h = try handlers(k, f.results);
            try k.pop(refTo(x, true));
            try k.pop(.exnref);
            try k.pushes(f.results);
            try k.emit(.{ .op = b, .a = h[0], .b = h[1] });
        },
        0xe6 => {
            const x = try r.u32_();
            const tg = try r.u32_();
            const f1 = funcOf(k, try contType(k, x));
            const tt = &k.c.m.types[try k.tag(tg)];
            if (f1.params.len == 0) return k.err("type mismatch");
            const last = f1.params[f1.params.len - 1];
            const ct2 = contOfRef(k, last) orelse return k.err("type mismatch");
            const f2 = funcOf(k, ct2);
            if (tt.params.len != 0 or !k.subs(f1.results, tt.results) or !k.subs(tt.results, f2.results)) return k.err("type mismatch in switch tag");
            try k.pop(refTo(x, true));
            try k.pops(f1.params[0 .. f1.params.len - 1]);
            try k.pushes(f2.params);
            try k.emit(.{ .op = b, .a = tg, .b = last.index().? });
        },
        else => unreachable,
    }
}

// ---- Run ----

/// The registers of the loop of `exec.run`.
pub const Regs = struct {
    func: **const mod.Func,
    inst: **Instance,
    fp: *usize,
    sp: *usize,
    code: *[*]const Ins,
    pc: *usize,
    st: *[*]u64,
    base: *usize,
};

fn save(s: *Store, f: *Fiber, r: Regs) void {
    f.stack = s.stack;
    f.frames = s.frames;
    f.func = r.func.*;
    f.inst = r.inst.*;
    f.fp = r.fp.*;
    f.sp = r.sp.*;
    f.pc = r.pc.*;
    f.base = r.base.*;
}

fn load(s: *Store, f: *Fiber, r: Regs) void {
    s.stack = f.stack;
    s.frames = f.frames;
    s.fiber = f;
    f.state = .running;
    r.func.* = f.func;
    r.inst.* = f.inst;
    r.fp.* = f.fp;
    r.sp.* = f.sp;
    r.pc.* = f.pc;
    r.base.* = f.base;
    r.code.* = f.func.code.ptr;
    r.st.* = s.stack.ptr;
}

/// Pushes `vals` on the stack of the current fiber.
fn push(s: *Store, r: Regs, vals: []const u64) Error!void {
    try s.ensureStack(r.sp.* + vals.len);
    r.st.* = s.stack.ptr;
    @memcpy(r.st.*[r.sp.* .. r.sp.* + vals.len], vals);
    r.sp.* += vals.len;
}

/// The continuation of the reference `v`: a null one and a used one
/// trap.
fn take(s: *Store, v: u64) Error!*gc.Obj {
    if (v == 0) return error.NullContinuation;
    const o = gc.obj(s, v);
    if (o.top == null) return error.ContinuationConsumed;
    return o;
}

fn newFiber(s: *Store) Error!*Fiber {
    // A fiber and its first stack count as new bytes of the collection,
    // and a collection runs before a limit stops a new one.
    const bytes = @sizeOf(Fiber) + 256 * 8;
    if (s.live_fibers >= max_fibers or !s.fitsPub(bytes)) try gc.collectCharged(s);
    if (s.live_fibers >= max_fibers) return error.TooManyContinuations;
    if (!s.fitsPub(bytes)) return error.MemoryLimit;
    s.gc_new += bytes;
    const f = try s.gpa.create(Fiber);
    f.* = .{};
    s.fibers.append(s.gpa, f) catch |e| {
        s.gpa.destroy(f);
        return e;
    };
    s.live_fibers += 1;
    return f;
}

/// Ends the current fiber: frees its stack.
fn finish(s: *Store, f: *Fiber) void {
    s.gpa.free(s.stack);
    s.frames.deinit(s.gpa);
    s.stack = &.{};
    s.frames = .empty;
    f.stack = &.{};
    f.frames = .empty;
    f.state = .done;
    s.live_fibers -= 1;
}

/// A continuation object of type `t` for the fibers `top` to `bottom`.
fn newCont(s: *Store, t: *const FuncType, top: *Fiber, bottom: *Fiber, vals: []const u64) Error!u64 {
    // A collection in `newObj` reads `vals`, and the fibers stay.
    s.gc_extra = vals;
    defer s.gc_extra = &.{};
    const v = try gc.newObj(s, t, vals.len, 0);
    const o = gc.obj(s, v);
    @memcpy(o.vals, vals);
    o.top = top;
    o.bottom = bottom;
    return v;
}

/// `cont.new`: a fresh fiber of the function on the stack.
pub fn new(s: *Store, inst: *Instance, st: [*]u64, sp: usize, ins: Ins) Error!void {
    const fv = st[sp - 1];
    if (fv == 0) return error.NullFunctionReference;
    const f = try newFiber(s);
    f.fresh = @intCast(fv - 1);
    st[sp - 1] = try newCont(s, &inst.module.types[ins.a], f, f, &.{});
}

/// `cont.bind`: a continuation with `ins.b` more values first.
pub fn bind(s: *Store, inst: *Instance, st: [*]u64, sp_in: usize, ins: Ins) Error!usize {
    var sp = sp_in - 1;
    const o = try take(s, st[sp]);
    const n: usize = @intCast(ins.b);
    const top = o.top.?;
    const bottom = o.bottom.?;
    const vals = try s.gpa.alloc(u64, o.vals.len + n);
    defer s.gpa.free(vals);
    @memcpy(vals[0..o.vals.len], o.vals);
    @memcpy(vals[o.vals.len..], st[sp - n .. sp]);
    o.top = null;
    sp -= n;
    // `o` can move when the list of objects grows.
    st[sp] = try newCont(s, &inst.module.types[ins.a], top, bottom, vals);
    return sp + 1;
}

/// The count of fibers below `f` in its chain of resumes.
fn depth(f: *Fiber) usize {
    var n: usize = 0;
    var x: ?*Fiber = f;
    while (x) |y| : (x = y.parent) n += 1;
    return n;
}

/// Starts or goes on with the continuation `o` under `parent`, whose
/// registers are saved, with the clauses `hfirst`, `hn` of its resume,
/// and the values `args` after the values of `cont.bind`.
fn enter(s: *Store, r: Regs, o: *gc.Obj, args: []const u64, parent: *Fiber, hfirst: u32, hn: u32) Error!void {
    const top = o.top.?;
    const bottom = o.bottom.?;
    if (depth(parent) >= max_depth) return error.StackExhausted;
    const all = try s.gpa.alloc(u64, o.vals.len + args.len);
    defer s.gpa.free(all);
    @memcpy(all[0..o.vals.len], o.vals);
    @memcpy(all[o.vals.len..], args);
    o.top = null;
    parent.state = .suspended;
    bottom.parent = parent;
    bottom.hfirst = hfirst;
    bottom.hn = hn;
    if (top.state != .fresh) {
        load(s, top, r);
        return push(s, r, all);
    }
    const fi = &s.funcs.items[top.fresh];
    s.stack = &.{};
    s.frames = .empty;
    s.fiber = top;
    top.state = .running;
    r.base.* = 0;
    r.fp.* = 0;
    r.sp.* = 0;
    try push(s, r, all);
    switch (fi.kind) {
        .host => |h| {
            const nr = mod.slots(fi.type.results);
            const res = try s.gpa.alloc(u64, nr);
            defer s.gpa.free(res);
            try h.call(h.ctx, s, all, res);
            r.sp.* = 0;
            try push(s, r, res);
            return ret(s, r, nr);
        },
        .wasm => |w| {
            if (w.inst.dead) return error.InstanceDeleted;
            try s.tickPub();
            const func = w.func;
            r.func.* = func;
            r.inst.* = w.inst;
            try s.ensureStack(func.max_height);
            r.st.* = s.stack.ptr;
            @memset(r.st.*[func.nparams..func.nlocals], 0);
            r.sp.* = func.nlocals;
            r.code.* = func.code.ptr;
            r.pc.* = 0;
        },
    }
}

/// `resume`: runs the continuation on the stack.
pub fn @"resume"(s: *Store, r: Regs, ins: Ins) Error!void {
    r.sp.* -= 1;
    const o = try take(s, r.st.*[r.sp.*]);
    const n = mod.slots(o.type.owner[o.type.cont_fn].params);
    const args = try s.gpa.dupe(u64, r.st.*[r.sp.* - n .. r.sp.*]);
    defer s.gpa.free(args);
    r.sp.* -= n;
    const cur = s.fiber.?;
    save(s, cur, r);
    try enter(s, r, o, args, cur, ins.a, @truncate(ins.b));
}

/// `resume_throw`: throws the exception `x` in the continuation on the
/// stack. A fresh one throws in the resumer. Gives the pc to throw at.
pub fn resumeThrow(s: *Store, r: Regs, ins: Ins) Error!usize {
    r.sp.* -= 1;
    const o = try take(s, r.st.*[r.sp.*]);
    if (o.top.?.state == .fresh) {
        o.top = null;
        return r.pc.* - 1;
    }
    const cur = s.fiber.?;
    save(s, cur, r);
    try enter(s, r, o, &.{}, cur, ins.a, @truncate(ins.b));
    return r.pc.* - 1;
}

/// The fiber whose handlers have a clause of `kind` for the tag `tag`,
/// from the current fiber down to the entry fiber, and the clause.
fn find(s: *Store, entry: *Fiber, tag: u32, kind: mod.CatchKind) Error!struct { *Fiber, mod.Catch } {
    var f = s.fiber.?;
    while (f != entry) {
        const p = f.parent.?;
        for (p.func.catches[f.hfirst .. f.hfirst + f.hn]) |c| {
            if (c.kind == kind and p.inst.tags[c.tag] == tag) return .{ f, c };
        }
        f = p;
    }
    return error.UnhandledTag;
}

/// `suspend`: goes back to the handler of the tag, with a new
/// continuation of the fibers above it.
pub fn @"suspend"(s: *Store, entry: *Fiber, r: Regs, ins: Ins) Error!void {
    const tag = r.inst.*.tags[ins.a];
    const n = s.tags.items[tag].params.len;
    const found = try find(s, entry, tag, .on_label);
    const f = found[0];
    const c = found[1];
    const cur = s.fiber.?;
    const vals = try s.gpa.dupe(u64, r.st.*[r.sp.* - n .. r.sp.*]);
    defer s.gpa.free(vals);
    r.sp.* -= n;
    save(s, cur, r);
    cur.state = .suspended;
    const p = f.parent.?;
    f.parent = null;
    const k = try newCont(s, &p.inst.module.types[c.ty], cur, f, &.{});
    load(s, p, r);
    const t = p.func.targets[c.target];
    const dst = r.fp.* + t.height;
    try s.ensureStack(dst + n + 1);
    r.st.* = s.stack.ptr;
    @memcpy(r.st.*[dst .. dst + n], vals);
    r.st.*[dst + n] = k;
    r.sp.* = dst + n + 1;
    r.pc.* = t.pc;
}

/// `switch`: suspends to a clause `on $tag switch` and runs the target
/// continuation in the place of the current one.
pub fn @"switch"(s: *Store, entry: *Fiber, r: Regs, ins: Ins) Error!void {
    const tag = r.inst.*.tags[ins.a];
    r.sp.* -= 1;
    const o = try take(s, r.st.*[r.sp.*]);
    const n = mod.slots(o.type.owner[o.type.cont_fn].params) - 1;
    const found = try find(s, entry, tag, .on_switch);
    const f = found[0];
    const cur = s.fiber.?;
    const p = f.parent.?;
    const hfirst = f.hfirst;
    const hn = f.hn;
    const args = try s.gpa.alloc(u64, n + 1);
    defer s.gpa.free(args);
    @memcpy(args[0..n], r.st.*[r.sp.* - n .. r.sp.*]);
    r.sp.* -= n;
    // The current fibers down to `f` become the continuation that the
    // target gets, and the target runs under `p` with the clauses of `f`.
    f.parent = null;
    save(s, cur, r);
    cur.state = .suspended;
    const ty = &r.inst.*.module.types[@intCast(ins.b)];
    const fo = @intFromPtr(o) - @intFromPtr(s.objs.items.ptr);
    args[n] = try newCont(s, ty, cur, f, &.{});
    // The list of objects can move at the new one.
    const to: *gc.Obj = @ptrFromInt(@intFromPtr(s.objs.items.ptr) + fo);
    try enter(s, r, to, args, p, hfirst, hn);
}

/// The return of the first function of the current fiber, with `n`
/// result slots at `fp`: ends the fiber and goes on in its parent.
pub fn ret(s: *Store, r: Regs, n: usize) Error!void {
    const cur = s.fiber.?;
    const res = try s.gpa.dupe(u64, r.st.*[r.fp.* .. r.fp.* + n]);
    defer s.gpa.free(res);
    const p = cur.parent.?;
    finish(s, cur);
    load(s, p, r);
    try push(s, r, res);
}

/// Leaves the current fiber with the pending exception: ends it, and
/// gives the pc of the resume of its parent, to throw at.
pub fn leave(s: *Store, r: Regs) Error!usize {
    const cur = s.fiber.?;
    const p = cur.parent.?;
    finish(s, cur);
    load(s, p, r);
    return r.pc.* - 1;
}

/// After an error of a run: puts back the stack of the entry fiber.
pub fn abort(s: *Store, entry: *Fiber) void {
    const cur = s.fiber orelse return;
    if (cur == entry) return;
    // The stack of the current fiber goes back to it, for `deinit`.
    cur.stack = s.stack;
    cur.frames = s.frames;
    cur.state = .suspended;
    s.stack = entry.stack;
    s.frames = entry.frames;
}

/// Frees the fibers `top` to `bottom` of a continuation that no root
/// reaches.
pub fn drop(s: *Store, top: *Fiber, bottom: *Fiber) void {
    var g: ?*Fiber = top;
    while (g) |f| {
        const next = f.parent;
        if (f.state != .done) {
            s.gpa.free(f.stack);
            f.frames.deinit(s.gpa);
            f.stack = &.{};
            f.frames = .empty;
            f.state = .done;
            s.live_fibers -= 1;
        }
        if (f == bottom) break;
        g = next;
    }
}

/// Frees the fibers that ended.
pub fn sweep(s: *Store) void {
    var j: usize = 0;
    for (s.fibers.items) |f| {
        if (f.state == .done) {
            s.gpa.destroy(f);
        } else {
            s.fibers.items[j] = f;
            j += 1;
        }
    }
    s.fibers.shrinkRetainingCapacity(j);
}

/// Frees the fibers of a store.
pub fn deinit(s: *Store) void {
    for (s.fibers.items) |f| {
        if (f.state != .done) {
            s.gpa.free(f.stack);
            f.frames.deinit(s.gpa);
        }
        s.gpa.destroy(f);
    }
    s.fibers.deinit(s.gpa);
}
