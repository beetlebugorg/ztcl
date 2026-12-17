//! The shader compiler of the QPU: a back end of the subset compiler
//! (`subset/front.zig`) for the fragment shaders of the VideoCore IV 3D
//! block (docs/dev/tclos-drivers.md, "A shader language").
//!
//! A shader is a script of the subset. It runs once for each pixel; the
//! QPU runs it for 16 pixels at a time, one in each lane. The commands
//! of the profile:
//!
//!     qpu x, qpu y        the pixel                         int
//!     qpu uniform         the next uniform, as an int       int
//!     qpu uniformf        the next uniform, as a float      double
//!     qpu load ADDR       32 bits of memory at a bus address  int
//!     qpu loadf ADDR      the same, as a float              double
//!     qpu tile            the color of the tile buffer      int
//!     qpu write COLOR     the color of the pixel; the last command
//!     qpu bits DOUBLE     the 32 bits of the float, as an int
//!
//! An int has 32 bits and wraps. A double is a float of 32 bits. `*` of
//! two ints uses the low 24 bits of each. `/`, `%`, `sqrt`, and arrays
//! are not in the language: the QPU has no exact division. A proc ends
//! with `return VALUE`; each call
//! puts its code in place. A comparison of two ints subtracts them, so
//! the two must differ by less than 2**31. `round` rounds half away from
//! zero, as `@round` and Tcl do.
//!
//! The steps:
//!
//! 1. Lowering: the typed tree of the front end becomes a list of ops on
//!    virtual values, each written once (a conditional `set` writes its
//!    value twice: the old value, then the new under the condition). A
//!    `set` outside an `if` only binds the name to the value. An `if`
//!    runs both arms on each lane; its `set` commands write under the
//!    flags of the condition of the lane, so an `if` has no branch. A
//!    loop (`while`, `for`) is the one branch: each turn tests its
//!    condition on each lane, and the code leaves the loop when no lane
//!    holds it. The body runs under the mask of the condition, as an
//!    arm of an `if`, so a lane that is done keeps its values. A name
//!    that the loop sets gets a value of its own before the loop, which
//!    each `set` in the loop writes again. A value from before the loop
//!    that the loop reads lives to the end of the loop. A loop has no
//!    `qpu uniform`, `qpu tile`, or `qpu write`, and no loop in it.
//! 2. Allocation: a value lives from its first write to its last read.
//!    It gets an accumulator r0 to r2 when one is free, else a register
//!    of file A or B. r3 is the scratch register of the emission.
//!    Register 14 is not used (a rule of the end of a program).
//! 3. Emission: one op for each instruction. An op whose two inputs need
//!    the same file, or the read port of a small immediate, first moves
//!    one input to r3. A read of a register of a file that the
//!    instruction before wrote gets a nop before it. The wait on the
//!    scoreboard comes before the first access of the tile buffer, and
//!    not in the first two instructions.
//!
//! The emulator (`sim.zig`) runs the code in the tests, and checks the
//! rules of the guide on the order of the instructions.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const enc = @import("enc.zig");
const front = @import("../subset/front.zig");
const Interp = @import("../interp.zig").Interp;

pub const Cmd = enum { x, y, uniform, uniformf, load, loadf, tile, write, bits };

pub const profile: front.Profile = .{
    .name = "the QPU",
    .doubles = true,
    .funcs = &.{ .int, .double, .abs, .min, .max, .round },
    .builtins = &.{
        .{ .cmd = "qpu", .sub = "x", .result = .int, .usage = "qpu x" },
        .{ .cmd = "qpu", .sub = "y", .result = .int, .usage = "qpu y" },
        .{ .cmd = "qpu", .sub = "uniform", .result = .int, .usage = "qpu uniform" },
        .{ .cmd = "qpu", .sub = "uniformf", .result = .double, .usage = "qpu uniformf" },
        .{ .cmd = "qpu", .sub = "load", .args = &.{.{ .value = .int }}, .result = .int, .usage = "qpu load ADDR" },
        .{ .cmd = "qpu", .sub = "loadf", .args = &.{.{ .value = .int }}, .result = .double, .usage = "qpu loadf ADDR" },
        .{ .cmd = "qpu", .sub = "tile", .result = .int, .usage = "qpu tile" },
        .{ .cmd = "qpu", .sub = "write", .args = &.{.{ .value = .int }}, .usage = "qpu write COLOR" },
        .{ .cmd = "qpu", .sub = "bits", .args = &.{.{ .value = .double }}, .result = .int, .usage = "qpu bits DOUBLE" },
    },
    .hints = &.{
        .{ .cmd = "foreach", .text = "a shader has no lists: use for with a count" },
        .{ .cmd = "puts", .text = "a shader has no output other than qpu write" },
    },
};

comptime {
    std.debug.assert(profile.builtins.len == std.enums.values(Cmd).len);
}

pub const Error = front.Error;

pub const Shader = struct {
    code: []const u64,
    /// The uniforms that one run of the shader reads.
    uniforms: u32,
};

/// Checks and compiles the shader TEXT. `a` is an arena: the code lives
/// in it.
pub fn compile(a: std.mem.Allocator, text: []const u8, diag: *front.Diag) Error!Shader {
    const it = try a.create(Interp);
    try it.init(a);
    defer it.deinit();
    const prog = try front.check(it, a, &profile, text, diag);
    return build(a, prog, diag);
}

/// A virtual value.
const V = u16;

/// The input of an op.
const Src = union(enum) {
    v: V,
    /// A small immediate: its code in `raddr_b`.
    imm: u6,
    /// A read of file A or B with a fixed meaning: the uniform, the X
    /// of the pixel (file A), or its Y (file B).
    uni,
    px,
    py,
    r4,
};

const Dst = union(enum) { none, v: V, tlb, tmu };

const Op = struct {
    /// `top`, `exit`, and `back` mark a loop: its start, the branch out
    /// when no lane holds the condition (the flags of the op before),
    /// and the branch back to the start.
    unit: enum { add, mul, ldi, top, exit, back } = .add,
    add: enc.AddOp = .nop,
    mul: enc.MulOp = .nop,
    dst: Dst = .none,
    a: Src = .{ .imm = 0 },
    b: Src = .{ .imm = 0 },
    imm32: u32 = 0,
    cond: enc.Cond = .always,
    sf: bool = false,
    sig: enc.Sig = .none,
    line: u32 = 0,
};

/// The code of the small immediate with the bits V, or null.
fn immCode(v: u32) ?u6 {
    var c: u6 = 0;
    while (c < 48) : (c += 1) {
        const x: u32 = switch (c) {
            0...15 => c,
            16...31 => @bitCast(@as(i32, c) - 32),
            32...39 => @bitCast(std.math.ldexp(@as(f32, 1), @as(i32, c) - 32)),
            else => @bitCast(std.math.ldexp(@as(f32, 1), @as(i32, c) - 48)),
        };
        if (x == v) return c;
    }
    return null;
}

const Gen = struct {
    a: std.mem.Allocator,
    prog: front.Program,
    diag: *front.Diag,
    ops: std.ArrayList(Op) = .empty,
    nv: V = 0,
    /// The value of each global and of each local of the top level.
    globals: []?Src,
    locals: []?Src,
    /// The values that are 0 or 1.
    bools: std.AutoHashMapUnmanaged(V, void) = .empty,
    /// The mask of the current `if`: a value that is 1 on the lanes that
    /// run the arm, or null for all lanes.
    mask: ?Src = null,
    line: u32 = 0,
    uniforms: u32 = 0,
    wrote: bool = false,
    depth: u32 = 0,
    /// The values of the names that the current loop sets: each `set`
    /// writes the value again in place of a new value.
    carried: std.AutoHashMapUnmanaged(V, void) = .empty,
    in_loop: bool = false,

    fn fail(g: *Gen, comptime fmt: []const u8, args: anytype) Error {
        g.diag.line = g.line;
        g.diag.msg = std.fmt.allocPrint(g.a, fmt, args) catch "out of memory";
        return error.Subset;
    }

    fn newV(g: *Gen) Error!V {
        if (g.nv == std.math.maxInt(V)) return g.fail("the shader is too large", .{});
        g.nv += 1;
        return g.nv - 1;
    }

    fn push(g: *Gen, op: Op) Error!void {
        var o = op;
        o.line = g.line;
        try g.ops.append(g.a, o);
    }

    fn addOp(g: *Gen, op: enc.AddOp, x: Src, y: Src) Error!Src {
        const v = try g.newV();
        try g.push(.{ .add = op, .dst = .{ .v = v }, .a = x, .b = y });
        return .{ .v = v };
    }

    fn mulOp(g: *Gen, op: enc.MulOp, x: Src, y: Src) Error!Src {
        const v = try g.newV();
        try g.push(.{ .unit = .mul, .mul = op, .dst = .{ .v = v }, .a = x, .b = y });
        return .{ .v = v };
    }

    /// The constant with the bits K: a small immediate, or a load.
    fn konst(g: *Gen, k: u32) Error!Src {
        if (immCode(k)) |c| return .{ .imm = c };
        const v = try g.newV();
        try g.push(.{ .unit = .ldi, .dst = .{ .v = v }, .imm32 = k });
        return .{ .v = v };
    }

    /// A copy of S into a new value: for the reads with a fixed meaning,
    /// whose order matters.
    fn copy(g: *Gen, s: Src) Error!Src {
        return g.addOp(.@"or", s, s);
    }

    fn setFlags(g: *Gen, s: Src) Error!void {
        try g.push(.{ .add = .@"or", .a = s, .b = s, .sf = true });
    }

    /// A value that is 1 where the flags of the op before meet COND,
    /// else 0. The op before set the flags.
    fn boolOf(g: *Gen, cond: enc.Cond) Error!Src {
        const r = try g.newV();
        try g.push(.{ .add = .@"or", .dst = .{ .v = r }, .a = .{ .imm = 0 }, .b = .{ .imm = 0 } });
        try g.push(.{ .add = .@"or", .dst = .{ .v = r }, .a = .{ .imm = 1 }, .b = .{ .imm = 1 }, .cond = cond });
        try g.bools.put(g.a, r, {});
        return .{ .v = r };
    }

    fn isBool(g: *Gen, s: Src) bool {
        return switch (s) {
            .v => |v| g.bools.contains(v),
            .imm => |c| c <= 1,
            else => false,
        };
    }

    /// S as 0 or 1.
    fn truth(g: *Gen, s: Src) Error!Src {
        if (g.isBool(s)) return s;
        try g.setFlags(s);
        return g.boolOf(.zc);
    }

    fn compare(g: *Gen, op: front.BinOp, x: Src, y: Src, dbl: bool) Error!Src {
        const sub: enc.AddOp = if (dbl) .fsub else .sub;
        // lt: x - y < 0. gt: y - x < 0. ge: x - y >= 0. le: y - x >= 0.
        const swap = op == .gt or op == .le;
        try g.push(.{ .add = sub, .a = if (swap) y else x, .b = if (swap) x else y, .sf = true });
        return g.boolOf(switch (op) {
            .lt, .gt => .ns,
            .ge, .le => .nc,
            .eq => .zs,
            .ne => .zc,
            else => unreachable,
        });
    }

    fn expr(g: *Gen, e: *const front.Expr) Error!Src {
        if (e.line != 0) g.line = e.line;
        const dbl = e.ty == .double;
        switch (e.k) {
            .int => |i| return g.konst(@bitCast(i)),
            .dbl => |d| return g.konst(@bitCast(@as(f32, @floatCast(d)))),
            .global => |id| return g.globals[id] orelse g.fail("\"{s}\" has no value here", .{g.prog.globals[id].name}),
            .local => |slot| return g.locals[slot] orelse g.fail("a variable has no value here", .{}),
            .elem => return g.fail("a shader has no arrays", .{}),
            .call => |c| return g.call(c.proc, c.args),
            .un => |u| {
                const x = try g.expr(u.a);
                return switch (u.op) {
                    .neg => if (dbl) g.addOp(.xor, x, try g.konst(0x8000_0000)) else g.addOp(.sub, .{ .imm = 0 }, x),
                    .not => blk: {
                        try g.setFlags(x);
                        break :blk g.boolOf(.zs);
                    },
                    .bitnot => g.addOp(.not, x, x),
                };
            },
            .bin => |b| {
                const x = try g.expr(b.a);
                const y = try g.expr(b.b);
                const fl = b.a.ty == .double;
                return switch (b.op) {
                    .add => if (dbl) g.addOp(.fadd, x, y) else g.addOp(.add, x, y),
                    .sub => if (dbl) g.addOp(.fsub, x, y) else g.addOp(.sub, x, y),
                    .mul => if (dbl) g.mulOp(.fmul, x, y) else g.mulOp(.mul24, x, y),
                    .div, .mod => g.fail("the QPU has no exact division: multiply by a uniform that holds the inverse", .{}),
                    .shl => g.addOp(.shl, x, y),
                    .shr => g.addOp(.asr, x, y),
                    .band => g.addOp(.@"and", x, y),
                    .bor => g.addOp(.@"or", x, y),
                    .bxor => g.addOp(.xor, x, y),
                    .lt, .gt, .le, .ge, .eq, .ne => g.compare(b.op, x, y, fl),
                    .land, .lor => blk: {
                        const r = try g.addOp(if (b.op == .land) .@"and" else .@"or", try g.truth(x), try g.truth(y));
                        try g.bools.put(g.a, r.v, {});
                        break :blk r;
                    },
                };
            },
            .cond => |c| {
                const t = try g.truth(try g.expr(c[0]));
                const x = try g.expr(c[1]);
                const y = try g.expr(c[2]);
                const r = try g.newV();
                try g.push(.{ .add = .@"or", .dst = .{ .v = r }, .a = y, .b = y });
                try g.setFlags(t);
                try g.push(.{ .add = .@"or", .dst = .{ .v = r }, .a = x, .b = x, .cond = .zc });
                return .{ .v = r };
            },
            .func => |fc| return g.func(fc.f, fc.args, dbl),
            .builtin => |bi| return g.builtin(@fromBackingInt(@intCast(bi.id)), bi.args),
        }
    }

    /// A call of a proc: its code in place. The body ends with `return
    /// VALUE`; other statements before it set the locals of the proc.
    fn call(g: *Gen, id: u16, args: []*front.Expr) Error!Src {
        const p = &g.prog.procs[id];
        if (g.depth > 16) return g.fail("the calls of {s} go too deep", .{p.name});
        var vals = try g.a.alloc(Src, args.len);
        for (args, 0..) |e, i| {
            vals[i] = try g.expr(e);
            // A parameter gets its own value: a set of it must not write
            // the value of a name of the loop.
            if (vals[i] == .v and g.carried.contains(vals[i].v)) vals[i] = try g.copy(vals[i]);
        }
        const saved = g.locals;
        defer g.locals = saved;
        g.locals = try g.a.alloc(?Src, p.slots.items.len);
        @memset(g.locals, null);
        for (vals, 0..) |v, i| g.locals[i] = v;
        g.depth += 1;
        defer g.depth -= 1;
        const body = p.body;
        if (body.len == 0 or body[body.len - 1].k != .ret) return g.fail("{s}: a proc of a shader ends with return", .{p.name});
        try g.stmts(body[0 .. body.len - 1], false);
        g.line = body[body.len - 1].line;
        const e = body[body.len - 1].k.ret orelse return g.fail("{s}: return needs a value", .{p.name});
        return g.expr(e);
    }

    fn func(g: *Gen, f: front.Func, args: []*front.Expr, dbl: bool) Error!Src {
        const x = try g.expr(args[0]);
        const in_dbl = args[0].ty == .double;
        switch (f) {
            .int => return if (in_dbl) g.addOp(.ftoi, x, x) else x,
            .double => return if (in_dbl) x else g.addOp(.itof, x, x),
            .abs => return if (dbl) g.addOp(.@"and", x, try g.konst(0x7fff_ffff)) else g.addOp(.max, x, try g.addOp(.sub, .{ .imm = 0 }, x)),
            .min, .max => {
                var r = x;
                for (args[1..]) |e| {
                    const y = try g.expr(e);
                    r = try g.addOp(if (dbl) (if (f == .min) .fmin else .fmax) else (if (f == .min) .min else .max), r, y);
                }
                return r;
            },
            .round => {
                if (!in_dbl) return x;
                // t = trunc(x); d = x - t, exact. Then t + 1 where d >= 0.5,
                // and t - 1 where d <= -0.5: half away from zero.
                const t = try g.addOp(.ftoi, x, x);
                const d = try g.addOp(.fsub, x, try g.addOp(.itof, t, t));
                const r = try g.newV();
                try g.push(.{ .add = .@"or", .dst = .{ .v = r }, .a = t, .b = t });
                try g.push(.{ .add = .fsub, .a = d, .b = .{ .imm = 47 }, .sf = true });
                try g.push(.{ .add = .add, .dst = .{ .v = r }, .a = .{ .v = r }, .b = .{ .imm = 1 }, .cond = .nc });
                try g.push(.{ .add = .fadd, .a = d, .b = .{ .imm = 47 }, .sf = true });
                try g.push(.{ .add = .sub, .dst = .{ .v = r }, .a = .{ .v = r }, .b = .{ .imm = 1 }, .cond = .ns });
                try g.push(.{ .add = .sub, .dst = .{ .v = r }, .a = .{ .v = r }, .b = .{ .imm = 1 }, .cond = .zs });
                return .{ .v = r };
            },
            .sqrt => return g.fail("the QPU has no exact sqrt", .{}),
        }
    }

    fn builtin(g: *Gen, cmd: Cmd, args: []*front.Expr) Error!Src {
        switch (cmd) {
            .x => return g.copy(.px),
            .y => return g.copy(.py),
            .uniform, .uniformf => {
                if (g.in_loop) return g.fail("qpu uniform goes before the loop: each uniform is read once", .{});
                g.uniforms += 1;
                return g.copy(.uni);
            },
            .load, .loadf => {
                const addr = try g.expr(args[0]);
                try g.push(.{ .add = .@"or", .dst = .tmu, .a = addr, .b = addr });
                try g.push(.{ .sig = .tmu0_load });
                return g.copy(.r4);
            },
            .tile => {
                if (g.in_loop) return g.fail("qpu tile goes before the loop", .{});
                try g.push(.{ .sig = .color_load });
                return g.copy(.r4);
            },
            .write => return g.fail("qpu write is a command, and the last one of the shader", .{}),
            // The same register: only the type changes.
            .bits => return g.expr(args[0]),
        }
    }

    fn stmts(g: *Gen, body: []const front.Stmt, top: bool) Error!void {
        for (body, 0..) |*s, i| {
            g.line = s.line;
            if (g.wrote) return g.fail("qpu write must be the last command of the shader", .{});
            switch (s.k) {
                .set_global => |x| g.globals[x.id] = try g.set(g.globals[x.id], x.e),
                .set_local => |x| g.locals[x.slot] = try g.set(g.locals[x.slot], x.e),
                .@"if" => |x| try g.ifStmt(x.arms, x.els),
                .eval => |e| {
                    if (e.k == .builtin and @as(Cmd, @fromBackingInt(@intCast(e.k.builtin.id))) == .write) {
                        if (!top or i + 1 != body.len) return g.fail("qpu write must be the last command of the shader", .{});
                        const c = try g.expr(e.k.builtin.args[0]);
                        try g.push(.{ .add = .@"or", .dst = .tlb, .a = c, .b = c, .sig = .thread_end });
                        g.wrote = true;
                    } else _ = try g.expr(e);
                },
                .loop => |l| try g.loopStmt(l.cond, l.body, l.step),
                .brk, .cont => return g.fail("a loop of a shader has no break or continue: put the test in the condition", .{}),
                .ret => return g.fail("return goes only at the end of a proc", .{}),
                .set_elem, .append => return g.fail("a shader has no arrays", .{}),
                .puts => return g.fail("a shader has no output other than qpu write", .{}),
            }
        }
    }

    fn set(g: *Gen, old: ?Src, e: *const front.Expr) Error!Src {
        const x = try g.expr(e);
        if (old) |o| if (o == .v and g.carried.contains(o.v)) {
            // A name of the loop: write its value again, under the mask
            // of the loop.
            if (g.mask) |m| try g.setFlags(m);
            try g.push(.{ .add = .@"or", .dst = .{ .v = o.v }, .a = x, .b = x, .cond = if (g.mask != null) .zc else .always });
            return o;
        };
        const m = g.mask orelse return x;
        // Under a mask: the old value on all lanes, then the new one on
        // the lanes of the mask.
        const r = try g.newV();
        const o = old orelse Src{ .imm = 0 };
        try g.push(.{ .add = .@"or", .dst = .{ .v = r }, .a = o, .b = o });
        try g.setFlags(m);
        try g.push(.{ .add = .@"or", .dst = .{ .v = r }, .a = x, .b = x, .cond = .zc });
        return .{ .v = r };
    }

    /// The names that BODY sets, in the globals G and the locals L.
    fn setsOf(body: []const front.Stmt, gl: []bool, lo: []bool) void {
        for (body) |*s| switch (s.k) {
            .set_global => |x| gl[x.id] = true,
            .set_local => |x| lo[x.slot] = true,
            .@"if" => |x| {
                for (x.arms) |arm| setsOf(arm.body, gl, lo);
                setsOf(x.els, gl, lo);
            },
            .loop => |l| {
                setsOf(l.body, gl, lo);
                setsOf(l.step, gl, lo);
            },
            else => {},
        };
    }

    fn loopStmt(g: *Gen, cond: *const front.Expr, body: []const front.Stmt, step: []const front.Stmt) Error!void {
        if (g.in_loop) return g.fail("a loop of a shader has no loop in it", .{});
        if (g.mask != null) return g.fail("a loop of a shader goes outside each if", .{});
        const gl = try g.a.alloc(bool, g.globals.len);
        const lo = try g.a.alloc(bool, g.locals.len);
        @memset(gl, false);
        @memset(lo, false);
        setsOf(body, gl, lo);
        setsOf(step, gl, lo);
        // A value of its own for each name that the loop sets.
        for (gl, g.globals) |on, *v| if (on) {
            v.* = try g.copy(v.* orelse .{ .imm = 0 });
            try g.carried.put(g.a, v.*.?.v, {});
        };
        for (lo, g.locals) |on, *v| if (on) {
            v.* = try g.copy(v.* orelse .{ .imm = 0 });
            try g.carried.put(g.a, v.*.?.v, {});
        };
        const before_g = try g.a.dupe(?Src, g.globals);
        const before_l = try g.a.dupe(?Src, g.locals);
        try g.push(.{ .unit = .top });
        g.line = cond.line;
        if (cond.ty != .int) return g.fail("a condition must be an int: compare the value", .{});
        const m = try g.truth(try g.expr(cond));
        try g.setFlags(m);
        try g.push(.{ .unit = .exit });
        g.mask = m;
        g.in_loop = true;
        try g.stmts(body, false);
        try g.stmts(step, false);
        g.mask = null;
        g.in_loop = false;
        try g.push(.{ .unit = .back });
        // Each name keeps the value of before the loop or its own value:
        // a proc that the loop calls must not set a global.
        for (before_g, g.globals, 0..) |b, v, k| if (!std.meta.eql(b, v))
            return g.fail("a proc in the loop sets the global {s}: set it in the loop", .{g.prog.globals[k].name});
        for (before_l, g.locals) |b, v| if (!std.meta.eql(b, v))
            return g.fail("the loop sets a name in a way that the shader cannot carry", .{});
        g.carried.clearRetainingCapacity();
    }

    fn ifStmt(g: *Gen, arms: []const front.Arm, els: []const front.Stmt) Error!void {
        // An arm that is always true (the front end puts the start and
        // the loop of a for in one) runs with no mask of its own.
        if (arms.len != 0 and arms[0].cond.k == .int and arms[0].cond.k.int != 0) {
            g.line = arms[0].cond.line;
            return g.stmts(arms[0].body, false);
        }
        const outer = g.mask;
        // The lanes that no arm before took.
        var rest = outer;
        for (arms) |arm| {
            g.line = arm.cond.line;
            if (arm.cond.ty != .int) return g.fail("a condition must be an int: compare the value", .{});
            const c = try g.truth(try g.expr(arm.cond));
            const m = if (rest) |r| try g.addOp(.@"and", r, c) else c;
            const not_c = try g.addOp(.xor, c, .{ .imm = 1 });
            rest = if (rest) |r| try g.addOp(.@"and", r, not_c) else not_c;
            g.mask = m;
            try g.stmts(arm.body, false);
        }
        if (els.len != 0) {
            g.mask = rest;
            try g.stmts(els, false);
        }
        g.mask = outer;
    }
};

pub fn build(a: std.mem.Allocator, prog: front.Program, diag: *front.Diag) Error!Shader {
    const g = try lowerProg(a, prog, diag);
    return .{ .code = try emit(a, g.ops.items, g.nv, diag), .uniforms = g.uniforms };
}

/// The ops of the program PROG, before the places of the values.
fn lowerProg(a: std.mem.Allocator, prog: front.Program, diag: *front.Diag) Error!Gen {
    if (prog.arrays.len != 0) {
        diag.line = prog.arrays[0].line;
        diag.msg = "a shader has no arrays";
        return error.Subset;
    }
    var g: Gen = .{
        .a = a,
        .prog = prog,
        .diag = diag,
        .globals = try a.alloc(?Src, prog.globals.len),
        .locals = try a.alloc(?Src, prog.procs[0].slots.items.len),
    };
    @memset(g.globals, null);
    @memset(g.locals, null);
    try g.stmts(prog.procs[0].body, true);
    if (!g.wrote) {
        diag.line = g.line;
        diag.msg = "a shader ends with qpu write COLOR";
        return error.Subset;
    }
    return g;
}

/// The support code of the Zig that `compileZig` writes.
pub const lanes_src = @embedFile("lanes.zig");

/// Writes the shader TEXT as a Zig function NAME of 16 lanes, for the
/// CPU, in OUT:
///
///     pub fn NAME(u: []const u32, x: V, y: V, tile: V, mem: Mem) V
///
/// with the uniforms U, the pixel X and Y of each lane, the tile color
/// of each lane, and the memory of `qpu load`. It gives the color that
/// `qpu write` writes. The ops are those of the QPU code, in the same
/// order, with the functions of `lanes.zig`: the same bits as the QPU.
/// The file needs `lanes_src` before the functions, one time.
pub fn compileZig(a: std.mem.Allocator, text: []const u8, name: []const u8, out: *std.ArrayList(u8), diag: *front.Diag) Error!void {
    const it = try a.create(Interp);
    try it.init(a);
    defer it.deinit();
    const prog = try front.check(it, a, &profile, text, diag);
    const g = try lowerProg(a, prog, diag);
    try out.print(a, "pub fn {s}(u: []const u32, x: V, y: V, tile: V, mem: Mem) V {{\n", .{name});
    // A long shader has more inline ops than the default quota of
    // compile-time branches.
    try out.appendSlice(a, "    @setEvalBranchQuota(1 << 20);\n");
    try out.print(a, "    var v: [{d}]V = undefined;\n    var z: B = @splat(false);\n    var n: B = @splat(false);\n    var r4: V = @splat(0);\n    var tmu: V = @splat(0);\n    var res: V = @splat(0);\n", .{@max(g.nv, 1)});
    var uni: u32 = 0;
    for (g.ops.items) |o| {
        switch (o.unit) {
            .top => {
                try out.appendSlice(a, "    while (true) {\n");
                continue;
            },
            .exit => {
                try out.appendSlice(a, "    if (@reduce(.And, z)) break;\n");
                continue;
            },
            .back => {
                try out.appendSlice(a, "    }\n");
                continue;
            },
            else => {},
        }
        var srcs: [2][]const u8 = undefined;
        for ([2]Src{ o.a, o.b }, 0..) |src, k| {
            srcs[k] = switch (src) {
                .v => |i| try std.fmt.allocPrint(a, "v[{d}]", .{i}),
                .imm => |c| try std.fmt.allocPrint(a, "splat(0x{x})", .{sim.smallImm(c).?}),
                // One read of the uniform for each op, as on the QPU.
                .uni => try std.fmt.allocPrint(a, "splat(u[{d}])", .{uni}),
                .px => "x",
                .py => "y",
                .r4 => "r4",
            };
        }
        if (o.a == .uni or o.b == .uni) uni += 1;
        const busy = switch (o.unit) {
            .add => o.add != .nop,
            .mul => o.mul != .nop,
            .ldi => true,
            .top, .exit, .back => unreachable,
        };
        if (busy) {
            const expr = switch (o.unit) {
                .add => try std.fmt.allocPrint(a, "@\"{s}\"({s}, {s})", .{ @tagName(o.add), srcs[0], srcs[1] }),
                .mul => try std.fmt.allocPrint(a, "@\"{s}\"({s}, {s})", .{ @tagName(o.mul), srcs[0], srcs[1] }),
                .ldi => try std.fmt.allocPrint(a, "splat(0x{x})", .{o.imm32}),
                .top, .exit, .back => unreachable,
            };
            const dst: []const u8 = switch (o.dst) {
                .none => "_",
                .v => |i| try std.fmt.allocPrint(a, "v[{d}]", .{i}),
                .tlb => "res",
                .tmu => "tmu",
            };
            const cond: ?[]const u8 = switch (o.cond) {
                .always => null,
                .zs => "z",
                .zc => "!z",
                .ns => "n",
                .nc => "!n",
                else => {
                    diag.line = o.line;
                    diag.msg = "the CPU writer has no such condition";
                    return error.Subset;
                },
            };
            if (o.sf or cond != null) {
                try out.print(a, "    {{\n        const t = {s};\n", .{expr});
                if (cond) |c| {
                    if (o.dst != .none) try out.print(a, "        {s} = @select(u32, {s}{s}, t, {s});\n", .{ dst, if (c[0] == '!') "!" else "", c[if (c[0] == '!') 1 else 0..], dst });
                } else if (o.dst != .none) try out.print(a, "        {s} = t;\n", .{dst});
                if (o.sf) {
                    const float = switch (o.unit) {
                        .add => switch (o.add) {
                            .fadd, .fsub, .fmin, .fmax, .itof => true,
                            else => false,
                        },
                        .mul => o.mul == .fmul,
                        .ldi, .top, .exit, .back => false,
                    };
                    try out.print(a, "        z = zero(t, {});\n        n = neg(t);\n", .{float});
                }
                try out.print(a, "    }}\n", .{});
            } else if (o.dst != .none) {
                try out.print(a, "    {s} = {s};\n", .{ dst, expr });
            }
        }
        switch (o.sig) {
            .tmu0_load => try out.print(a, "    r4 = load(mem, tmu);\n", .{}),
            .color_load => try out.print(a, "    r4 = tile;\n", .{}),
            else => {},
        }
    }
    try out.print(a, "    _ = &v;\n    _ = &z;\n    _ = &n;\n    _ = &r4;\n    _ = &tmu;\n    _ = .{{ u, x, y, tile, mem }};\n    return res;\n}}\n", .{});
}

/// The place of a value.
const Loc = union(enum) { acc: u2, a: u5, b: u5 };

const scratch: enc.Waddr = .r3;

fn emit(a: std.mem.Allocator, ops: []const Op, nv: V, diag: *front.Diag) Error![]const u64 {
    // The last op that reads each value.
    const last = try a.alloc(usize, nv);
    @memset(last, 0);
    const first = try a.alloc(usize, nv);
    @memset(first, std.math.maxInt(usize));
    var top_at: ?usize = null;
    for (ops, 0..) |o, i| {
        for ([2]Src{ o.a, o.b }) |s| if (s == .v) {
            last[s.v] = i;
        };
        if (o.dst == .v and first[o.dst.v] == std.math.maxInt(usize)) first[o.dst.v] = i;
        switch (o.unit) {
            .top => top_at = i,
            // A value from before the loop that the loop reads lives to
            // the end of the loop: the next turn reads it again.
            .back => {
                const t = top_at.?;
                for (ops[t..i]) |q| for ([2]Src{ q.a, q.b }) |s| if (s == .v and first[s.v] < t) {
                    last[s.v] = @max(last[s.v], i);
                };
            },
            else => {},
        }
    }
    const loc = try a.alloc(?Loc, nv);
    // The loop: the index of the code of its start, and of its branch out.
    var loop_top: usize = 0;
    var loop_exit: usize = 0;
    @memset(loc, null);
    // The value in each place, or null.
    var acc_by: [3]?V = @splat(null);
    var a_by: [32]?V = @splat(null);
    var b_by: [32]?V = @splat(null);
    var flip = false;

    var out: std.ArrayList(u64) = .empty;
    // The registers of the files that the last instruction wrote.
    var wrote_a: ?u5 = null;
    var wrote_b: ?u5 = null;
    var waited = false;

    for (ops, 0..) |o, i| {
        // Free the places of the values that no later op reads.
        for (&acc_by) |*p| if (p.*) |v| if (last[v] < i and !writes(o, v)) {
            p.* = null;
        };
        for (&a_by) |*p| if (p.*) |v| if (last[v] < i and !writes(o, v)) {
            p.* = null;
        };
        for (&b_by) |*p| if (p.*) |v| if (last[v] < i and !writes(o, v)) {
            p.* = null;
        };
        switch (o.unit) {
            .top => {
                loop_top = out.items.len;
                continue;
            },
            .exit => {
                // A nop between the op that sets the flags and the branch.
                try out.append(a, enc.nop(.none));
                loop_exit = out.items.len;
                try out.append(a, enc.nop(.none));
                for (0..3) |_| try out.append(a, enc.nop(.none));
                wrote_a = null;
                wrote_b = null;
                continue;
            },
            .back => {
                const at = out.items.len;
                try out.append(a, enc.branch(.always, (@as(i32, @intCast(loop_top)) - @as(i32, @intCast(at + 4))) * 8));
                for (0..3) |_| try out.append(a, enc.nop(.none));
                const end = out.items.len;
                out.items[loop_exit] = enc.branch(.all_zs, (@as(i32, @intCast(end)) - @as(i32, @intCast(loop_exit + 4))) * 8);
                wrote_a = null;
                wrote_b = null;
                continue;
            },
            else => {},
        }
        // A place for a new value.
        if (o.dst == .v and loc[o.dst.v] == null) {
            const v = o.dst.v;
            loc[v] = blk: {
                for (&acc_by, 0..) |*p, k| if (p.* == null) {
                    p.* = v;
                    break :blk Loc{ .acc = @intCast(k) };
                };
                flip = !flip;
                const order = if (flip) [2]bool{ true, false } else [2]bool{ false, true };
                for (order) |file_a| {
                    const regs = if (file_a) &a_by else &b_by;
                    for (regs, 0..) |*p, k| if (k != 14 and p.* == null) {
                        p.* = v;
                        break :blk if (file_a) Loc{ .a = @intCast(k) } else Loc{ .b = @intCast(k) };
                    };
                }
                diag.line = o.line;
                diag.msg = "the shader has too many values at once";
                return error.Subset;
            };
        }

        // The wait on the scoreboard before the first access of the tile.
        const tile = o.dst == .tlb or o.sig == .color_load;
        if (tile and !waited) {
            while (out.items.len < 2) try out.append(a, enc.nop(.none));
            try out.append(a, enc.nop(.scoreboard_wait));
            wrote_a = null;
            wrote_b = null;
            waited = true;
        }

        // The inputs: each needs a mux, and at most one read of each
        // file. A conflict moves an input to r3 first.
        var raddr_a: enc.Raddr = .nop;
        var raddr_b: enc.Raddr = .nop;
        var small = false;
        var muxes: [2]enc.Mux = .{ .r0, .r0 };
        const srcs = [2]Src{ o.a, o.b };
        for (srcs, 0..) |s, k| {
            if (k == 1 and std.meta.eql(s, srcs[0])) {
                muxes[1] = muxes[0];
                break;
            }
            var m = try place(s, loc, &raddr_a, &raddr_b, &small, o.sig);
            if (m == null) {
                // Move S to r3 with an instruction of its own.
                var ra: enc.Raddr = .nop;
                var rb: enc.Raddr = .nop;
                var sm = false;
                const mm = (try place(s, loc, &ra, &rb, &sm, .none)).?;
                if (readsWritten(ra, rb, sm, wrote_a, wrote_b)) try out.append(a, enc.nop(.none));
                try out.append(a, enc.alu(.{ .sig = if (sm) .small_imm else .none, .cond_add = .always, .op_add = .@"or", .waddr_add = scratch, .add_a = mm, .add_b = mm, .raddr_a = ra, .raddr_b = rb }));
                wrote_a = null;
                wrote_b = null;
                m = .r3;
            }
            muxes[k] = m.?;
        }
        if (readsWritten(raddr_a, raddr_b, small, wrote_a, wrote_b)) try out.append(a, enc.nop(.none));

        // The destination.
        var waddr: enc.Waddr = .nop;
        var file_b = false;
        switch (o.dst) {
            .none => {},
            .tlb => waddr = .tlb_color_all,
            .tmu => waddr = .tmu0_s,
            .v => |v| switch (loc[v].?) {
                .acc => |k| waddr = @fromBackingInt(@intCast(32 + @as(u6, k))),
                .a => |r| waddr = @fromBackingInt(@intCast(r)),
                .b => |r| {
                    waddr = @fromBackingInt(@intCast(r));
                    file_b = true;
                },
            },
        }
        const sig: enc.Sig = if (small) .small_imm else o.sig;
        const word = switch (o.unit) {
            .top, .exit, .back => unreachable,
            .ldi => enc.loadImm(waddr, file_b, o.cond, o.imm32),
            .add => if (o.add == .nop and o.dst == .none and !o.sf)
                enc.nop(o.sig)
            else
                enc.alu(.{ .sig = sig, .cond_add = o.cond, .sf = @intFromBool(o.sf), .ws = @intFromBool(file_b), .op_add = o.add, .waddr_add = waddr, .add_a = muxes[0], .add_b = muxes[1], .raddr_a = raddr_a, .raddr_b = raddr_b }),
            // The multiply writes file B, or file A with `ws`.
            .mul => enc.alu(.{ .sig = sig, .cond_mul = o.cond, .sf = @intFromBool(o.sf), .ws = @intFromBool(o.dst == .v and loc[o.dst.v].? == .a), .op_mul = o.mul, .waddr_mul = waddr, .mul_a = muxes[0], .mul_b = muxes[1], .raddr_a = raddr_a, .raddr_b = raddr_b }),
        };
        try out.append(a, word);
        wrote_a = null;
        wrote_b = null;
        if (o.dst == .v) switch (loc[o.dst.v].?) {
            .a => |r| wrote_a = r,
            .b => |r| wrote_b = r,
            .acc => {},
        };
        if (o.sig == .thread_end) {
            try out.append(a, enc.nop(.none));
            try out.append(a, enc.nop(.scoreboard_unlock));
        }
    }
    return out.items;
}

/// True when op O writes the value V (the second write of a value).
fn writes(o: Op, v: V) bool {
    return o.dst == .v and o.dst.v == v;
}

fn readsWritten(ra: enc.Raddr, rb: enc.Raddr, small: bool, wa: ?u5, wb: ?u5) bool {
    if (wa) |r| if (@backingInt(ra) == r) return true;
    if (!small) if (wb) |r| if (@backingInt(rb) == r) return true;
    return false;
}

/// The mux of S, with the read ports that it takes, or null when a port
/// is taken by another input.
fn place(s: Src, loc: []const ?Loc, ra: *enc.Raddr, rb: *enc.Raddr, small: *bool, sig: enc.Sig) Error!?enc.Mux {
    switch (s) {
        .r4 => return .r4,
        .imm => |c| {
            if (sig != .none) return null;
            if (small.*) return if (@backingInt(rb.*) == c) .rb else null;
            if (rb.* != .nop) return null;
            small.* = true;
            rb.* = @fromBackingInt(@intCast(c));
            return .rb;
        },
        .uni => {
            if (ra.* != .nop) return null;
            ra.* = .uniform;
            return .ra;
        },
        .px => {
            if (ra.* != .nop) return null;
            ra.* = .pixel_coord;
            return .ra;
        },
        .py => {
            if (rb.* != .nop or small.*) return null;
            rb.* = .pixel_coord;
            return .rb;
        },
        .v => |v| switch (loc[v].?) {
            .acc => |k| return @fromBackingInt(@intCast(k)),
            .a => |r| {
                if (ra.* != .nop) return if (@backingInt(ra.*) == r) .ra else null;
                ra.* = @fromBackingInt(@intCast(r));
                return .ra;
            },
            .b => |r| {
                if (small.*) return null;
                if (rb.* != .nop) return if (@backingInt(rb.*) == r) .rb else null;
                rb.* = @fromBackingInt(@intCast(r));
                return .rb;
            },
        },
    }
}

const sim = @import("sim.zig");

fn testCompile(a: std.mem.Allocator, text: []const u8) !Shader {
    var diag: front.Diag = .{};
    return compile(a, text, &diag) catch |e| {
        std.debug.print("line {d}: {s}\n", .{ diag.line, diag.msg });
        return e;
    };
}

fn lanesOf(base: u32) sim.Vec {
    var v: sim.Vec = undefined;
    for (&v, 0..) |*x, i| x.* = base + @as(u32, @intCast(i));
    return v;
}

test "the fill shader writes its uniform" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const sh = try testCompile(arena.allocator(), "qpu write [qpu uniform]");
    try std.testing.expectEqual(@as(u32, 1), sh.uniforms);
    var b: sim.Batch = .{ .x = lanesOf(0), .y = @splat(0), .color = @splat(0), .uniforms = &.{0x11223344} };
    try sim.run(sh.code, &b);
    try std.testing.expectEqual(@as(u16, 0xffff), b.wrote);
    for (b.color) |c| try std.testing.expectEqual(@as(u32, 0x11223344), c);
}

/// The blend of the CPU raster for one channel (`raster.blend`).
fn cpuBlend(c255: f32, a: f32, d: u8) u32 {
    const o = c255 * a + @as(f32, @floatFromInt(d)) * (1 - a);
    return @intFromFloat(std.math.clamp(@round(o), 0, 255));
}

test "the blend shader gives the bytes of the CPU raster" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const sh = try testCompile(arena.allocator(),
        \\set a [qpu loadf [expr {[qpu uniform] + [qpu x] * 4}]]
        \\set c255 [qpu uniformf]
        \\set d [qpu y]
        \\set o [expr {$c255 * $a + $d * (1.0 - $a)}]
        \\qpu write [expr {min(max(round($o), 0), 255)}]
    );
    var mem: [1024]u8 = undefined;
    const base: u32 = 0xC000_0000;
    for ([_][2]f32{ .{ 1, 1 }, .{ 0.87, 1 }, .{ 0.3, 0.77 } }) |al| {
        var tbl: [256]f32 = undefined;
        for (&tbl, 0..) |*t, cov| {
            t.* = al[0] * (@as(f32, @floatFromInt(cov)) / 255) * al[1];
            std.mem.writeInt(u32, mem[cov * 4 ..][0..4], @bitCast(t.*), .little);
        }
        for ([_]f32{ 1, 0, 0.5, 0.8627451, 0.33333334 }) |c| {
            const c255 = c * 255;
            var cov: u32 = 0;
            while (cov < 256) : (cov += 16) {
                var d: u32 = 0;
                while (d < 256) : (d += 1) {
                    var b: sim.Batch = .{ .x = lanesOf(cov), .y = @splat(d), .color = @splat(0), .uniforms = &.{ base, @bitCast(c255) }, .mem = &mem, .mem_base = base };
                    sim.run(sh.code, &b) catch |e| {
                        std.debug.print("{s} at {d}\n", .{ b.why, b.at });
                        return e;
                    };
                    for (0..16) |l| try std.testing.expectEqual(cpuBlend(c255, tbl[cov + l], @intCast(d)), b.color[l]);
                }
            }
        }
    }
}

test "the board test of the blend gives the CPU result in each mode" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const sh = try testCompile(arena.allocator(), @embedFile("shaders/blendtest.tcl"));
    try std.testing.expectEqual(@as(u32, 3), sh.uniforms);
    var mem: [1024]u8 = undefined;
    const base: u32 = 0xC000_0000;
    var tbl: [256]f32 = undefined;
    for (&tbl, 0..) |*t, cov| {
        t.* = 0.95 * (@as(f32, @floatFromInt(cov)) / 255) * 0.6;
        std.mem.writeInt(u32, mem[cov * 4 ..][0..4], @bitCast(t.*), .little);
    }
    const c255: f32 = 0.7019608 * 255;
    for (0..3) |mode| {
        var cov: u32 = 0;
        while (cov < 256) : (cov += 16) {
            var d: u32 = 0;
            while (d < 256) : (d += 5) {
                var b: sim.Batch = .{ .x = lanesOf(cov), .y = @splat(d), .color = @splat(0), .uniforms = &.{ base, @bitCast(c255), @intCast(mode) }, .mem = &mem, .mem_base = base };
                try sim.run(sh.code, &b);
                for (0..16) |l| {
                    const a = tbl[cov + l];
                    const o = c255 * a + @as(f32, @floatFromInt(d)) * (1 - a);
                    const want: u32 = switch (mode) {
                        0 => @bitCast(o),
                        1 => @bitCast(@as(i32, @intFromFloat(@round(o)))),
                        else => @bitCast(@as(i32, @intFromFloat(@trunc(o)))),
                    };
                    try std.testing.expectEqual(want, b.color[l]);
                }
            }
        }
    }
}

/// The glyph of the CPU raster for one pixel of an opaque target
/// (`raster.drawGlyph` and `raster.blend` of ztk), on the bytes R, G, B.
fn cpuGlyph(px: *[4]u8, rgb: [3]f32, fa: f32, op: f32, cov: u8) void {
    if (cov == 0) return;
    const a = fa * (@as(f32, @floatFromInt(cov)) / 255) * op;
    if (!(a > 0)) return;
    const ia = 1 - a;
    inline for (0..3) |i| {
        const d: f32 = @floatFromInt(px[i]);
        const o = rgb[i] * 255 * a + d * ia;
        px[i] = @intFromFloat(std.math.clamp(@round(o), 0, 255));
    }
}

test "the glyph shader gives the bytes of the CPU raster" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const sh = try testCompile(arena.allocator(), @embedFile("shaders/glyph.tcl"));
    try std.testing.expectEqual(@as(u32, 11), sh.uniforms);
    var prng = std.Random.DefaultPrng.init(2437);
    const rnd = prng.random();
    // Memory: the page of 64 by 64 texels, then the table.
    const base: u32 = 0xC000_0000;
    const size = 64;
    var mem: [size * size + 1024]u8 = undefined;
    for (mem[0 .. size * size]) |*t| t.* = switch (rnd.uintLessThan(u8, 4)) {
        0 => 0,
        1 => 255,
        else => rnd.int(u8),
    };
    // The bytes of a pixel in memory sit at these bits of the word.
    const lanes_of = [_][4]u5{ .{ 0, 8, 16, 24 }, .{ 16, 8, 0, 24 } };
    for (0..200) |round| {
        const rgb = [3]f32{ rnd.float(f32), @as(f32, @floatFromInt(rnd.int(u8))) / 255, if (round % 3 == 0) 1 else 0 };
        const fa: f32 = if (round % 4 == 0) 1 else rnd.float(f32);
        const op: f32 = if (round % 5 == 0) 1 else rnd.float(f32);
        const lane = lanes_of[round % 2];
        for (0..256) |cov| {
            const t = fa * (@as(f32, @floatFromInt(cov)) / 255) * op;
            std.mem.writeInt(u32, mem[size * size + cov * 4 ..][0..4], @bitCast(t), .little);
        }
        const dx = rnd.intRangeAtMost(i32, 0, 40);
        const dy = rnd.intRangeAtMost(i32, 0, 40);
        const x0 = rnd.intRangeAtMost(u32, 0, 7);
        const y = rnd.intRangeAtMost(u32, 0, 23);
        var b: sim.Batch = .{
            .x = lanesOf(x0),
            .y = @splat(y),
            .color = undefined,
            .uniforms = &.{ base, size, @bitCast(dx - @as(i32, 0)), @bitCast(dy), base + size * size, @bitCast(rgb[0] * 255), @bitCast(rgb[1] * 255), @bitCast(rgb[2] * 255), lane[0], lane[1], lane[2] },
            .mem = &mem,
            .mem_base = base,
        };
        var want: [16][4]u8 = undefined;
        for (0..16) |l| {
            for (&want[l]) |*c| c.* = rnd.int(u8);
            var w: u32 = 0;
            for (0..4) |j| w |= @as(u32, want[l][j]) << lane[j];
            b.color[l] = w;
            const tx: usize = @intCast(@as(i32, @intCast(x0 + l)) + dx);
            const ty: usize = @intCast(@as(i32, @intCast(y)) + dy);
            cpuGlyph(&want[l], rgb, fa, op, mem[ty * size + tx]);
        }
        sim.run(sh.code, &b) catch |e| {
            std.debug.print("{s} at {d}\n", .{ b.why, b.at });
            return e;
        };
        for (0..16) |l| {
            var w: u32 = 0;
            for (0..4) |j| w |= @as(u32, want[l][j]) << lane[j];
            try std.testing.expectEqual(w, b.color[l]);
        }
    }
}

// The rules of the integer raster spec (docs/dev/raster-spec.md of the
// UI toolkit), for the tests of the shaders of its primitives.
fn div255(x: u32) u32 {
    const t = x + 128;
    return (t + (t >> 8)) >> 8;
}
fn mix(c: u32, d: u32, w: u32) u32 {
    return div255(c * w + d * (255 - w));
}
fn over(dst: u32, rgb: [3]u32, w: [3]u32, sh: [3]u5) u32 {
    var out = dst;
    for (0..3) |i| {
        const d = (dst >> sh[i]) & 255;
        out = (out & ~(@as(u32, 255) << sh[i])) | (mix(rgb[i], d, w[i]) << sh[i]);
    }
    // The target of the test is opaque (af 0, sa 24): its alpha byte is 255.
    return out | 0xff00_0000;
}

const prim_src = @embedFile("shaders/prim.tcl");

fn sgnStep(m: u32, ng: u32, k: i64) i64 {
    const p = @as(i64, m) * k;
    return if (ng != 0) -p else p;
}

test "the shaders of the primitives follow the integer raster spec" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const A = arena.allocator();
    const fill = try testCompile(A, prim_src ++ @embedFile("shaders/prim_fill.tcl"));
    const mask = try testCompile(A, prim_src ++ @embedFile("shaders/prim_mask.tcl"));
    const lcd = try testCompile(A, prim_src ++ @embedFile("shaders/prim_lcd.tcl"));
    const tex = try testCompile(A, prim_src ++ @embedFile("shaders/prim_tex.tcl"));
    const texmask = try testCompile(A, prim_src ++ @embedFile("shaders/prim_texmask.tcl"));
    var prng = std.Random.DefaultPrng.init(17);
    const rnd = prng.random();
    const base: u32 = 0xC000_0000;
    var mem: [4096]u8 = undefined;
    rnd.bytes(&mem);
    for (mem[0..256]) |*m| m.* = switch (rnd.uintLessThan(u8, 4)) {
        0 => 0,
        1 => 255,
        else => m.*,
    };
    const shs = [_][3]u5{ .{ 0, 8, 16 }, .{ 16, 8, 0 } };
    for (0..300) |n| {
        const sh = shs[n % 2];
        const rgb = [3]u32{ rnd.int(u8), rnd.int(u8), rnd.int(u8) };
        const a: u32 = switch (n % 3) {
            0 => 255,
            1 => 0,
            else => rnd.int(u8),
        };
        const x0 = rnd.intRangeAtMost(u32, 0, 20);
        const y0 = rnd.intRangeAtMost(u32, 0, 20);
        const x = x0 + rnd.intRangeAtMost(u32, 0, 8);
        const y = y0 + rnd.intRangeAtMost(u32, 0, 8);
        var dst: sim.Vec = undefined;
        for (&dst) |*d| d.* = rnd.int(u32);
        const xs = lanesOf(x);
        var want: sim.Vec = undefined;
        var b: sim.Batch = .{ .x = xs, .y = @splat(y), .color = dst, .uniforms = &.{}, .mem = &mem, .mem_base = base };
        switch (n % 5) {
            0 => {
                b.uniforms = try A.dupe(u32, &.{ rgb[0], rgb[1], rgb[2], a, sh[0], sh[1], sh[2], 24, 0 });
                for (0..16) |l| want[l] = over(dst[l], rgb, .{ a, a, a }, sh);
                try sim.run(fill.code, &b);
            },
            1, 2 => {
                const lcd_on = n % 5 == 2 and n % 2 == 0;
                const sx: u32 = if (lcd_on) 3 else if (n % 5 == 1) 1 else 0;
                const sy: u32 = rnd.intRangeAtMost(u32, 0, 64);
                const m0: u32 = rnd.intRangeAtMost(u32, 0, 200);
                b.uniforms = try A.dupe(u32, &.{ rgb[0], rgb[1], rgb[2], a, sh[0], sh[1], sh[2], 24, 0, base + m0, sx, sy, x0, y0 });
                for (0..16) |l| {
                    const at = m0 + (xs[l] - x0) * sx + (y - y0) * sy;
                    if (lcd_on) {
                        const w = [3]u32{ div255(@as(u32, mem[at]) * a), div255(@as(u32, mem[at + 1]) * a), div255(@as(u32, mem[at + 2]) * a) };
                        want[l] = over(dst[l], rgb, w, sh);
                    } else {
                        const w = div255(@as(u32, mem[at]) * a);
                        want[l] = over(dst[l], rgb, .{ w, w, w }, sh);
                    }
                }
                try sim.run(if (lcd_on) lcd.code else mask.code, &b);
            },
            else => {
                const tw = rnd.intRangeAtMost(u32, 1, 8);
                const th = rnd.intRangeAtMost(u32, 1, 8);
                const ts: u32 = 64;
                const t0: u32 = 1024;
                const ua = rnd.intRangeAtMost(i32, -(2 << 16), 9 << 16);
                const va = rnd.intRangeAtMost(i32, -(2 << 16), 9 << 16);
                var st: [8]u32 = undefined;
                for (0..4) |k| {
                    st[2 * k] = rnd.intRangeAtMost(u32, 0, 3 << 16);
                    st[2 * k + 1] = rnd.int(u1);
                }
                const masked: u32 = @intFromBool(n % 5 == 4);
                const m0: u32 = rnd.intRangeAtMost(u32, 0, 200);
                const sy: u32 = rnd.intRangeAtMost(u32, 0, 64);
                b.uniforms = try A.dupe(u32, &.{ a, sh[0], sh[1], sh[2], 24, 0, x0, y0, base + t0, tw, th, ts, @bitCast(ua), @bitCast(va), st[0], st[1], st[2], st[3], st[4], st[5], st[6], st[7], masked, base + m0, 1, sy });
                for (0..16) |l| {
                    const dx: i64 = xs[l] - x0;
                    const dy: i64 = y - y0;
                    const u = @as(i32, @truncate(ua + sgnStep(st[0], st[1], dx) + sgnStep(st[2], st[3], dy))) >> 16;
                    const v = @as(i32, @truncate(va + sgnStep(st[4], st[5], dx) + sgnStep(st[6], st[7], dy))) >> 16;
                    const tu: u32 = @intCast(std.math.clamp(u, 0, @as(i32, @intCast(tw)) - 1));
                    const tv: u32 = @intCast(std.math.clamp(v, 0, @as(i32, @intCast(th)) - 1));
                    const c = mem[t0 + tv * ts + tu * 4 ..][0..4];
                    var w = div255(@as(u32, c[3]) * a);
                    if (masked == 1) w = div255(div255(@as(u32, c[3]) * mem[m0 + @as(u32, @intCast(dx)) + @as(u32, @intCast(dy)) * sy]) * a);
                    want[l] = over(dst[l], .{ c[0], c[1], c[2] }, .{ w, w, w }, sh);
                }
                try sim.run(if (masked == 1) texmask.code else tex.code, &b);
            },
        }
        for (0..16) |l| if (want[l] != b.color[l]) {
            std.debug.print("case {d} kind {d} lane {d}: got {x} want {x}\n", .{ n, n % 5, l, b.color[l], want[l] });
            return error.TestUnexpectedResult;
        };
    }
}

test "an if writes only the lanes of its condition" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const sh = try testCompile(arena.allocator(),
        \\set x [qpu x]
        \\set c [qpu tile]
        \\if {$x < 4} {
        \\    set c 100
        \\} elseif {$x >= 12} {
        \\    set c [expr {$x * 1000}]
        \\} else {
        \\    if {$x == 6} { set c -7 }
        \\}
        \\qpu write $c
    );
    var b: sim.Batch = .{ .x = lanesOf(0), .y = @splat(0), .color = @splat(5), .uniforms = &.{} };
    try sim.run(sh.code, &b);
    for (b.color, 0..) |c, x| {
        const want: u32 = if (x < 4) 100 else if (x >= 12) @intCast(x * 1000) else if (x == 6) @bitCast(@as(i32, -7)) else 5;
        try std.testing.expectEqual(want, c);
    }
}

test "a loop runs on each lane until its own condition ends" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const sh = try testCompile(arena.allocator(),
        \\set n [qpu uniform]
        \\set x [qpu x]
        \\set s 0
        \\set k 1
        \\for {set i 0} {$i < $x + $n} {incr i} {
        \\    set s [expr {$s + $i * $k}]
        \\    if {$i == 3} { set k 2 }
        \\}
        \\qpu write [expr {$s * 100 + $i}]
    );
    var b: sim.Batch = .{ .x = lanesOf(0), .y = @splat(0), .color = @splat(0), .uniforms = &.{2} };
    try sim.run(sh.code, &b);
    for (b.color, 0..) |c, x| {
        var want: u32 = 0;
        var k: u32 = 1;
        for (0..x + 2) |i| {
            want += @as(u32, @intCast(i)) * k;
            if (i == 3) k = 2;
        }
        try std.testing.expectEqual(want * 100 + @as(u32, @intCast(x + 2)), c);
    }
}

test "a loop reads memory with qpu load" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const sh = try testCompile(arena.allocator(),
        \\set base [qpu uniform]
        \\set s 0
        \\for {set i 0} {$i < 4} {incr i} {
        \\    set s [expr {$s + [qpu load [expr {$base + ($i << 2) + ([qpu x] << 4)}]]}]
        \\}
        \\qpu write $s
    );
    var mem: [256]u8 = undefined;
    for (0..64) |w| std.mem.writeInt(u32, mem[w * 4 ..][0..4], @intCast(w * w), .little);
    var b: sim.Batch = .{ .x = lanesOf(0), .y = @splat(0), .color = @splat(0), .uniforms = &.{0x1000}, .mem = &mem, .mem_base = 0x1000 };
    try sim.run(sh.code, &b);
    for (b.color, 0..) |c, x| {
        var want: u32 = 0;
        for (0..4) |i| want += @intCast((x * 4 + i) * (x * 4 + i));
        try std.testing.expectEqual(want, c);
    }
}

test "a loop has no uniform, no tile, and no loop in it" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    for ([_][]const u8{
        "set s 0\nfor {set i 0} {$i < 3} {incr i} { set s [expr {$s + [qpu uniform]}] }\nqpu write $s",
        "set s 0\nfor {set i 0} {$i < 3} {incr i} { set s [qpu tile] }\nqpu write $s",
        "set s 0\nfor {set i 0} {$i < 3} {incr i} { for {set j 0} {$j < 2} {incr j} { incr s } }\nqpu write $s",
    }) |text| {
        var diag: front.Diag = .{};
        try std.testing.expectError(error.Subset, compile(arena.allocator(), text, &diag));
    }
}

test "round, abs, and the comparisons of floats" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const sh = try testCompile(arena.allocator(),
        \\set f [expr {([qpu x] - 8) * 0.25 + [qpu uniformf]}]
        \\set r [expr {round($f) + 100}]
        \\set n [expr {abs($f) > 1.0}]
        \\qpu write [expr {$r | ($n << 16)}]
    );
    for ([_]f32{ 0, 0.125, -0.125, 0.5, 2.0e-8 }) |off| {
        var b: sim.Batch = .{ .x = lanesOf(0), .y = @splat(0), .color = @splat(0), .uniforms = &.{@bitCast(off)} };
        try sim.run(sh.code, &b);
        for (b.color, 0..) |c, x| {
            const f = (@as(f32, @floatFromInt(@as(i32, @intCast(x)) - 8))) * 0.25 + off;
            const r: i32 = @as(i32, @intFromFloat(@round(f))) + 100;
            const n: u32 = @intFromBool(@abs(f) > 1.0);
            try std.testing.expectEqual(@as(u32, @bitCast(r)) | (n << 16), c);
        }
    }
}

test "the errors name the missing parts" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const cases = [_][2][]const u8{
        .{ "set x 1\nwhile {$x} {set x [qpu uniform]}\nqpu write 1", "uniform" },
        .{ "qpu write [expr {[qpu x] / 2}]", "division" },
        .{ "set x [qpu x]", "qpu write" },
        .{ "qpu write 1\nset x 2", "last command" },
    };
    for (cases) |c| {
        var diag: front.Diag = .{};
        try std.testing.expectError(error.Subset, compile(arena.allocator(), c[0], &diag));
        if (std.mem.indexOf(u8, diag.msg, c[1]) == null) {
            std.debug.print("{s}: {s}\n", .{ c[0], diag.msg });
            return error.TestUnexpectedResult;
        }
    }
}
