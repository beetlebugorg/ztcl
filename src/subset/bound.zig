//! The bound of each list of a subset program: the most elements that the
//! list can hold at any point of a run. The back end gives the list that
//! many slots, so `lappend` needs no heap.
//!
//! The pass walks the typed tree and gives each statement an effect on
//! the length of each list (`Eff`): whether the statement empties the
//! list (`set l {}`), how many elements it adds after that, and the
//! highest length it reaches on the way, relative to the length at the
//! start (`pin`) or absolute after an empty (`pabs`). Effects compose in
//! sequence; an `if` takes the larger effect of its arms; a loop repeats
//! the effect of its body as many times as it runs. A `for` with a start,
//! a limit, and a step that are constants runs a known number of times,
//! and a `foreach` runs once for each element of its list. A loop with no
//! known count that adds to a list gives the list no bound, which is an
//! error with the line of the loop. A body with `break`, `continue`, or
//! `return` may stop part way, so its empty does not count.
//!
//! A `foreach` over a list whose count depends on another list repeats
//! the pass until the bounds stop growing. A call adds the effect of the
//! proc; a recursive call that can add to a list gives it no bound.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const front = @import("front.zig");
const Stmt = front.Stmt;
const Expr = front.Expr;

const inf: u64 = std.math.maxInt(u64);

fn add(a: u64, b: u64) u64 {
    return std.math.add(u64, a, b) catch inf;
}

fn mul(a: u64, b: u64) u64 {
    return std.math.mul(u64, a, b) catch inf;
}

/// The effect of code on the length of one list.
pub const Eff = struct {
    /// The code always empties the list.
    reset: bool = false,
    /// The elements added after the last empty, or from the start.
    add: u64 = 0,
    /// The highest length, above the length at the start.
    pin: u64 = 0,
    /// The highest length after an empty.
    pabs: u64 = 0,
    /// The code changes the list: lappend, lset, or an empty.
    touched: bool = false,
    /// The line of the loop or the proc that gave no bound.
    inf_line: u32 = 0,

    fn seq(x: Eff, y: Eff) Eff {
        var r: Eff = .{ .touched = x.touched or y.touched, .inf_line = if (x.inf_line != 0) x.inf_line else y.inf_line };
        r.reset = x.reset or y.reset;
        r.add = if (y.reset) y.add else add(x.add, y.add);
        if (x.reset) {
            r.pin = x.pin;
            r.pabs = @max(x.pabs, add(x.add, y.pin), y.pabs);
        } else {
            r.pin = @max(x.pin, add(x.add, y.pin));
            r.pabs = @max(x.pabs, y.pabs);
        }
        return r;
    }

    fn join(x: Eff, y: Eff) Eff {
        return .{
            .reset = x.reset and y.reset,
            .add = @max(x.add, y.add),
            .pin = @max(x.pin, y.pin),
            .pabs = @max(x.pabs, y.pabs),
            .touched = x.touched or y.touched,
            .inf_line = if (x.inf_line != 0) x.inf_line else y.inf_line,
        };
    }

    /// The code may stop part way: its empty may not run.
    fn weak(x: Eff) Eff {
        if (!x.reset) return x;
        const hi = @max(x.add, x.pin, x.pabs);
        return .{ .add = hi, .pin = hi, .touched = x.touched, .inf_line = x.inf_line };
    }

    /// The code runs 0 to `trips` times; null: no known count.
    fn repeat(x: Eff, trips: ?u64, line: u32) Eff {
        var r: Eff = .{ .touched = x.touched, .inf_line = x.inf_line };
        if (x.reset) {
            // Each pass after the first starts from the empty list.
            r.add = x.add;
            r.pin = x.pin;
            r.pabs = @max(x.pabs, add(x.add, x.pin));
            return r;
        }
        if (x.add == 0) {
            r.pin = x.pin;
            r.pabs = x.pabs;
            return r;
        }
        const t = trips orelse {
            r.add = inf;
            r.pin = inf;
            if (r.inf_line == 0) r.inf_line = line;
            return r;
        };
        if (t == 0) return r;
        r.add = mul(t, x.add);
        r.pin = add(mul(t - 1, x.add), x.pin);
        r.pabs = x.pabs;
        return r;
    }

    fn top(x: Eff) u64 {
        return @max(x.pin, x.pabs);
    }
};

const Var = union(enum) { local: u16, global: u16 };

pub const Error = error{ Unbounded, OutOfMemory };

pub const Failure = struct { line: u32 = 0, list: u16 = 0, why: enum { loop, grows, foreach } = .loop };

const Pass = struct {
    a: std.mem.Allocator,
    prog: *const front.Program,
    /// The ids of the lists, by array id; null for an array.
    nlists: usize,
    index: []?u16,
    caps: []u64,
    memo: []?[]Eff,
    busy: []bool,
    may: [][]bool,
    gconst: []?i64,
    /// The constant locals of the proc that is walked.
    lconst: []?i64,
    cur_proc: u16 = 0,
    fail: Failure = .{},

    fn zero(p: *Pass) Error![]Eff {
        const v = try p.a.alloc(Eff, p.nlists);
        @memset(v, .{});
        return v;
    }

    fn seqInto(dst: []Eff, src: []const Eff) void {
        for (dst, src) |*d, s| d.* = d.seq(s);
    }

    fn stmts(p: *Pass, list: []const Stmt) Error![]Eff {
        const out = try p.zero();
        for (list) |*s| seqInto(out, try p.stmt(s));
        return out;
    }

    fn exitIn(list: []const Stmt, depth: u32) bool {
        for (list) |s| switch (s.k) {
            .brk, .cont => if (depth == 0) return true,
            .ret => return true,
            .@"if" => |x| {
                for (x.arms) |arm| if (exitIn(arm.body, depth)) return true;
                if (exitIn(x.els, depth)) return true;
            },
            .loop => |x| if (exitIn(x.body, depth + 1) or exitIn(x.step, depth + 1)) return true,
            else => {},
        };
        return false;
    }

    fn stmt(p: *Pass, s: *const Stmt) Error![]Eff {
        switch (s.k) {
            .set_local => |x| return p.expr(x.e),
            .set_global => |x| {
                const v = try p.expr(x.e);
                if (p.listOfLen(x.id)) |l| {
                    // set l {}: the length goes to 0.
                    v[l] = v[l].seq(.{ .reset = true, .touched = true });
                }
                return v;
            },
            .set_elem => |x| {
                const v = try p.expr(x.index);
                seqInto(v, try p.expr(x.e));
                if (p.index[x.array]) |l| v[l].touched = true;
                return v;
            },
            .append => |x| {
                const v = try p.expr(x.e);
                const l = p.index[x.array].?;
                v[l] = v[l].seq(.{ .add = 1, .pin = 1, .touched = true });
                return v;
            },
            .@"if" => |x| {
                // The conditions run in order; each arm follows its own.
                const out = try p.zero();
                const conds = try p.zero();
                var any: ?[]Eff = null;
                var sure = false;
                for (x.arms) |arm| {
                    // A constant condition: the front end makes blocks
                    // with `if 1`.
                    if (arm.cond.k == .int and arm.cond.k.int == 0) continue;
                    seqInto(conds, try p.expr(arm.cond));
                    const path = try p.a.dupe(Eff, conds);
                    seqInto(path, try p.stmts(arm.body));
                    any = if (any) |old| blk: {
                        for (old, path) |*o, n| o.* = o.join(n);
                        break :blk old;
                    } else path;
                    if (arm.cond.k == .int) {
                        sure = true;
                        break;
                    }
                }
                if (sure) {
                    seqInto(out, any.?);
                    return out;
                }
                const els = try p.a.dupe(Eff, conds);
                seqInto(els, try p.stmts(x.els));
                if (any) |old| {
                    for (old, els) |*o, n| o.* = o.join(n);
                    seqInto(out, old);
                } else seqInto(out, els);
                return out;
            },
            .loop => |x| {
                const body = try p.expr(x.cond);
                seqInto(body, try p.stmts(x.body));
                seqInto(body, try p.stmts(x.step));
                const exits = exitIn(x.body, 0);
                const trips: ?u64 = if (x.over) |ov| blk: {
                    const l = p.index[ov].?;
                    if (body[l].touched) {
                        p.fail = .{ .line = s.line, .list = l, .why = .foreach };
                        return error.Unbounded;
                    }
                    break :blk if (p.caps[l] == inf) null else p.caps[l];
                } else p.tripsOf(x, s);
                const out = try p.zero();
                for (out, body) |*o, b| o.* = (if (exits) b.weak() else b).repeat(trips, s.line);
                // The condition runs once more at the end.
                seqInto(out, try p.expr(x.cond));
                return out;
            },
            .ret => |e| return if (e) |x| p.expr(x) else p.zero(),
            .eval => |e| return p.expr(e),
            .puts => |x| {
                const out = try p.zero();
                for (x.parts) |part| switch (part) {
                    .text => {},
                    .value => |e| seqInto(out, try p.expr(e)),
                };
                return out;
            },
            .brk, .cont => return p.zero(),
        }
    }

    fn listOfLen(p: *Pass, global: u16) ?u16 {
        for (p.prog.arrays, 0..) |ar, i| if (ar.len) |g| if (g == global) return p.index[i];
        return null;
    }

    fn expr(p: *Pass, e: *const Expr) Error![]Eff {
        const out = try p.zero();
        switch (e.k) {
            .int, .wide, .dbl, .local, .global => {},
            .elem => |x| seqInto(out, try p.expr(x.index)),
            .un => |x| seqInto(out, try p.expr(x.a)),
            .bin => |x| {
                seqInto(out, try p.expr(x.a));
                seqInto(out, try p.expr(x.b));
            },
            .cond => |x| {
                seqInto(out, try p.expr(x[0]));
                const a = try p.expr(x[1]);
                const b = try p.expr(x[2]);
                for (a, b) |*o, n| o.* = o.join(n);
                seqInto(out, a);
            },
            .call => |x| {
                for (x.args) |arg| seqInto(out, try p.expr(arg));
                seqInto(out, try p.procEff(x.proc));
            },
            .builtin => |x| for (x.args) |arg| seqInto(out, try p.expr(arg)),
            .func => |x| for (x.args) |arg| seqInto(out, try p.expr(arg)),
        }
        return out;
    }

    fn procEff(p: *Pass, id: u16) Error![]Eff {
        if (p.memo[id]) |m| return p.a.dupe(Eff, m);
        const proc = &p.prog.procs[id];
        if (p.busy[id]) {
            // A recursive call: no count of the calls is known.
            const out = try p.zero();
            for (out, p.may[id]) |*o, m| if (m) {
                o.* = .{ .add = inf, .pin = inf, .touched = true, .inf_line = proc.line };
            };
            return out;
        }
        p.busy[id] = true;
        defer p.busy[id] = false;
        const saved = .{ p.cur_proc, p.lconst };
        defer p.cur_proc, p.lconst = saved;
        p.cur_proc = id;
        p.lconst = try p.localConsts(id);
        var v = try p.stmts(proc.body);
        if (exitIn(proc.body, 1)) for (v) |*x| {
            x.* = x.weak();
        };
        p.memo[id] = v;
        v = try p.a.dupe(Eff, v);
        return v;
    }

    // ---- Constants and loop counts ----

    /// The locals of a proc that its body sets once, at its top, to a
    /// constant, and never again.
    fn localConsts(p: *Pass, id: u16) Error![]?i64 {
        const proc = &p.prog.procs[id];
        const out = try p.a.alloc(?i64, proc.slots.items.len);
        @memset(out, null);
        const count = try p.a.alloc(u32, proc.slots.items.len);
        @memset(count, 0);
        countSets(proc.body, count, null);
        for (proc.body) |s| if (s.k == .set_local) {
            const x = s.k.set_local;
            if (x.slot >= proc.nargs and count[x.slot] == 1) out[x.slot] = p.constOf(x.e, out);
        };
        return out;
    }

    fn countSets(list: []const Stmt, locals: ?[]u32, globals: ?[]u32) void {
        for (list) |s| switch (s.k) {
            .set_local => |x| if (locals) |c| {
                c[x.slot] += 1;
            },
            .set_global => |x| if (globals) |c| {
                c[x.id] += 1;
            },
            .@"if" => |x| {
                for (x.arms) |arm| countSets(arm.body, locals, globals);
                countSets(x.els, locals, globals);
            },
            .loop => |x| {
                countSets(x.body, locals, globals);
                countSets(x.step, locals, globals);
            },
            else => {},
        };
    }

    fn constOf(p: *Pass, e: *const Expr, locals: []const ?i64) ?i64 {
        return switch (e.k) {
            .int => |v| v,
            .wide => |v| v,
            .local => |s| if (s < locals.len) locals[s] else null,
            .global => |g| p.gconst[g],
            .un => |x| if (x.op == .neg) (if (p.constOf(x.a, locals)) |v| -v else null) else null,
            .bin => |x| blk: {
                const a = p.constOf(x.a, locals) orelse break :blk null;
                const b = p.constOf(x.b, locals) orelse break :blk null;
                break :blk switch (x.op) {
                    .add => a + b,
                    .sub => a - b,
                    .mul => a * b,
                    .div => if (b == 0) null else @divFloor(a, b),
                    else => null,
                };
            },
            else => null,
        };
    }

    /// The count of a `for` with a constant start, limit, and step, and a
    /// variable that its body does not set.
    fn tripsOf(p: *Pass, x: anytype, s: *const Stmt) ?u64 {
        const t = x.trip orelse return null;
        const v: Var = switch (t.v) {
            .local => |l| .{ .local = l },
            .global => |g| .{ .global = g },
        };
        if (p.writes(x.body, v)) return null;
        const start = p.constOf(t.init, p.lconst) orelse return null;
        const limit = p.constOf(t.limit, p.lconst) orelse return null;
        const step: i64 = t.step;
        _ = s;
        const n: i64 = switch (t.op) {
            .lt => if (step > 0) @divFloor(limit - start + step - 1, step) else return null,
            .le => if (step > 0) @divFloor(limit - start, step) + 1 else return null,
            .gt => if (step < 0) @divFloor(start - limit + (-step) - 1, -step) else return null,
            .ge => if (step < 0) @divFloor(start - limit, -step) + 1 else return null,
            .ne => blk: {
                const d = limit - start;
                if (step == 0 or @rem(d, step) != 0 or (d != 0 and (d > 0) != (step > 0))) return null;
                break :blk @divExact(d, step);
            },
            else => return null,
        };
        return @intCast(@max(n, 0));
    }

    /// The code sets the variable, here or in a proc that it calls.
    fn writes(p: *Pass, list: []const Stmt, v: Var) bool {
        var seen = std.DynamicBitSetUnmanaged.initEmpty(p.a, p.prog.procs.len) catch return true;
        return p.writesIn(list, v, &seen);
    }

    fn writesIn(p: *Pass, list: []const Stmt, v: Var, seen: *std.DynamicBitSetUnmanaged) bool {
        for (list) |s| {
            switch (s.k) {
                .set_local => |x| if (v == .local and v.local == x.slot) return true,
                .set_global => |x| if (v == .global and v.global == x.id) return true,
                .@"if" => |x| {
                    for (x.arms) |arm| if (p.writesIn(arm.body, v, seen) or p.callsWrite(arm.cond, v, seen)) return true;
                    if (p.writesIn(x.els, v, seen)) return true;
                    continue;
                },
                .loop => |x| {
                    if (p.writesIn(x.body, v, seen) or p.writesIn(x.step, v, seen) or p.callsWrite(x.cond, v, seen)) return true;
                    continue;
                },
                else => {},
            }
            if (v == .global) {
                // A proc that the statement calls may set the global.
                const es: []const *Expr = switch (s.k) {
                    .set_local => |x| &.{x.e},
                    .set_global => |x| &.{x.e},
                    .set_elem => |x| &.{ x.index, x.e },
                    .append => |x| &.{x.e},
                    .eval => |e| &.{e},
                    .ret => |e| if (e) |x| &.{x} else &.{},
                    else => &.{},
                };
                for (es) |e| if (p.callsWrite(e, v, seen)) return true;
                if (s.k == .puts) for (s.k.puts.parts) |part| if (part == .value and p.callsWrite(part.value, v, seen)) return true;
            }
        }
        return false;
    }

    fn callsWrite(p: *Pass, e: *const Expr, v: Var, seen: *std.DynamicBitSetUnmanaged) bool {
        if (v != .global) return false;
        switch (e.k) {
            .call => |x| {
                for (x.args) |arg| if (p.callsWrite(arg, v, seen)) return true;
                if (seen.isSet(x.proc)) return false;
                seen.set(x.proc);
                return p.writesIn(p.prog.procs[x.proc].body, v, seen);
            },
            .elem => |x| return p.callsWrite(x.index, v, seen),
            .un => |x| return p.callsWrite(x.a, v, seen),
            .bin => |x| return p.callsWrite(x.a, v, seen) or p.callsWrite(x.b, v, seen),
            .cond => |x| return p.callsWrite(x[0], v, seen) or p.callsWrite(x[1], v, seen) or p.callsWrite(x[2], v, seen),
            .builtin => |x| {
                for (x.args) |arg| if (p.callsWrite(arg, v, seen)) return true;
                return false;
            },
            .func => |x| {
                for (x.args) |arg| if (p.callsWrite(arg, v, seen)) return true;
                return false;
            },
            else => return false,
        }
    }

    // ---- The procs that may add to a list ----

    fn mayAdd(p: *Pass) Error!void {
        for (p.may) |*m| {
            m.* = try p.a.alloc(bool, p.nlists);
            @memset(m.*, false);
        }
        var changed = true;
        while (changed) {
            changed = false;
            for (p.prog.procs, 0..) |proc, id| {
                if (p.mayIn(proc.body, p.may[id])) changed = true;
            }
        }
    }

    fn mayIn(p: *Pass, list: []const Stmt, m: []bool) bool {
        var changed = false;
        for (list) |s| switch (s.k) {
            .append => |x| {
                const l = p.index[x.array].?;
                if (!m[l]) {
                    m[l] = true;
                    changed = true;
                }
                if (p.mayExpr(x.e, m)) changed = true;
            },
            .@"if" => |x| {
                for (x.arms) |arm| {
                    if (p.mayExpr(arm.cond, m)) changed = true;
                    if (p.mayIn(arm.body, m)) changed = true;
                }
                if (p.mayIn(x.els, m)) changed = true;
            },
            .loop => |x| {
                if (p.mayExpr(x.cond, m)) changed = true;
                if (p.mayIn(x.body, m)) changed = true;
                if (p.mayIn(x.step, m)) changed = true;
            },
            .set_local => |x| changed = p.mayExpr(x.e, m) or changed,
            .set_global => |x| changed = p.mayExpr(x.e, m) or changed,
            .set_elem => |x| changed = (p.mayExpr(x.index, m) or p.mayExpr(x.e, m)) or changed,
            .eval => |e| changed = p.mayExpr(e, m) or changed,
            .ret => |e| if (e) |x| {
                changed = p.mayExpr(x, m) or changed;
            },
            .puts => |x| for (x.parts) |part| if (part == .value) {
                changed = p.mayExpr(part.value, m) or changed;
            },
            .brk, .cont => {},
        };
        return changed;
    }

    fn mayExpr(p: *Pass, e: *const Expr, m: []bool) bool {
        var changed = false;
        switch (e.k) {
            .call => |x| {
                for (x.args) |arg| changed = p.mayExpr(arg, m) or changed;
                for (m, p.may[x.proc]) |*d, s| if (s and !d.*) {
                    d.* = true;
                    changed = true;
                };
            },
            .elem => |x| changed = p.mayExpr(x.index, m),
            .un => |x| changed = p.mayExpr(x.a, m),
            .bin => |x| changed = p.mayExpr(x.a, m) or changed or p.mayExpr(x.b, m),
            .cond => |x| for (x) |y| {
                changed = p.mayExpr(y, m) or changed;
            },
            .builtin => |x| for (x.args) |arg| {
                changed = p.mayExpr(arg, m) or changed;
            },
            .func => |x| for (x.args) |arg| {
                changed = p.mayExpr(arg, m) or changed;
            },
            else => {},
        }
        return changed;
    }
};

/// Sets the size of each list of `prog` to its bound. `a` is an arena.
pub fn solve(a: std.mem.Allocator, prog: *front.Program, fail: *Failure) Error!void {
    var nlists: usize = 0;
    const index = try a.alloc(?u16, prog.arrays.len);
    for (prog.arrays, 0..) |ar, i| {
        index[i] = if (ar.len != null) @intCast(nlists) else null;
        if (ar.len != null) nlists += 1;
    }
    if (nlists == 0) return;
    var p: Pass = .{
        .a = a,
        .prog = prog,
        .nlists = nlists,
        .index = index,
        .caps = try a.alloc(u64, nlists),
        .memo = try a.alloc(?[]Eff, prog.procs.len),
        .busy = try a.alloc(bool, prog.procs.len),
        .may = try a.alloc([]bool, prog.procs.len),
        .gconst = try a.alloc(?i64, prog.globals.len),
        .lconst = &.{},
    };
    @memset(p.caps, 0);
    @memset(p.busy, false);
    try p.mayAdd();
    // The globals that the top level sets once, at its top, to a
    // constant, and nothing else sets.
    @memset(p.gconst, null);
    const gcount = try a.alloc(u32, prog.globals.len);
    @memset(gcount, 0);
    for (prog.procs) |proc| Pass.countSets(proc.body, null, gcount);
    for (prog.procs[0].body) |s| if (s.k == .set_global) {
        const x = s.k.set_global;
        if (gcount[x.id] == 1) p.gconst[x.id] = p.constOf(x.e, &.{});
    };
    // A foreach over one list can bound another: repeat until no bound
    // grows. A bound that grows each pass has no limit.
    var pass: usize = 0;
    while (true) : (pass += 1) {
        @memset(p.memo, null);
        const top = p.procEff(0) catch |err| {
            if (err == error.Unbounded) fail.* = p.fail;
            return err;
        };
        var changed = false;
        for (top, 0..) |t, l| {
            if (t.top() == inf) {
                fail.* = .{ .line = t.inf_line, .list = @intCast(l), .why = .loop };
                return error.Unbounded;
            }
            if (t.top() > p.caps[l]) {
                p.caps[l] = t.top();
                changed = true;
                if (pass > nlists + 1) {
                    fail.* = .{ .line = t.inf_line, .list = @intCast(l), .why = .grows };
                    return error.Unbounded;
                }
            }
        }
        if (!changed) break;
    }
    for (prog.arrays, 0..) |*ar, i| if (index[i]) |l| {
        ar.size = @intCast(@max(1, @min(p.caps[l], std.math.maxInt(u32))));
    };
}

/// The array id of list number `l`.
pub fn arrayOf(prog: *const front.Program, l: u16) u16 {
    var n: u16 = 0;
    for (prog.arrays, 0..) |ar, i| if (ar.len != null) {
        if (n == l) return @intCast(i);
        n += 1;
    };
    return 0;
}
