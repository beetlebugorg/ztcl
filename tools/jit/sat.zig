//! An and-inverter graph and a SAT solver, for the proofs of the rules
//! of the JIT (`jit-prove.zig`).
//!
//! The graph has one node for each two-input AND. A literal is a node
//! number times two, plus one for the negation. Node 0 is the constant
//! false. A table of the nodes by their two inputs makes each AND once,
//! and `and2` folds the constants and the cases `x & x` and `x & ~x`. So
//! two computations of the same function from the same inputs with the
//! same structure give the same literal, and their compare folds to the
//! constant false with no search.
//!
//! A bit vector is a slice of literals, bit 0 first. The adders are
//! ripple-carry adders, and the multiplier adds shifted partial
//! products, so a 64-bit graph has the size of the textbook circuits.
//!
//! The solver is a CDCL solver: unit propagation with two watched
//! literals, the first unique implication point for each conflict, a
//! learned clause for each conflict, activity scores for the choice of
//! the next variable, and restarts on the Luby sequence. The input is
//! the graph in the encoding of Tseitin: three clauses for each AND
//! node.
//!
//! `simulate` evaluates the graph on 64 inputs at once, one bit of a
//! word for each input. A random simulation finds most differences
//! before the solver runs, and a simulation of each input at a reduced
//! width is a proof by exhaustion at that width.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Lit = u32;
pub const f: Lit = 0;
pub const t: Lit = 1;

pub fn not(x: Lit) Lit {
    return x ^ 1;
}

const input_mark: Lit = std.math.maxInt(Lit);

pub const Node = struct { l: Lit, r: Lit };

pub const Aig = struct {
    a: Allocator,
    nodes: std.ArrayList(Node) = .empty,
    table: std.AutoHashMapUnmanaged(u64, u32) = .empty,
    inputs: std.ArrayList(u32) = .empty,

    pub fn init(a: Allocator) !Aig {
        var g: Aig = .{ .a = a };
        try g.nodes.append(a, .{ .l = 0, .r = 0 });
        return g;
    }

    pub fn deinit(g: *Aig) void {
        g.nodes.deinit(g.a);
        g.table.deinit(g.a);
        g.inputs.deinit(g.a);
    }

    pub fn input(g: *Aig) !Lit {
        const n: u32 = @intCast(g.nodes.items.len);
        try g.nodes.append(g.a, .{ .l = input_mark, .r = input_mark });
        try g.inputs.append(g.a, n);
        return n << 1;
    }

    pub fn isInput(g: *const Aig, x: Lit) bool {
        return g.nodes.items[x >> 1].l == input_mark;
    }

    pub fn and2(g: *Aig, x0: Lit, y0: Lit) !Lit {
        var x = x0;
        var y = y0;
        if (x > y) std.mem.swap(Lit, &x, &y);
        if (x == f) return f;
        if (x == t) return y;
        if (x == y) return x;
        if (x == not(y)) return f;
        const key = (@as(u64, x) << 32) | y;
        if (g.table.get(key)) |n| return n << 1;
        const n: u32 = @intCast(g.nodes.items.len);
        try g.nodes.append(g.a, .{ .l = x, .r = y });
        try g.table.put(g.a, key, n);
        return n << 1;
    }

    pub fn or2(g: *Aig, x: Lit, y: Lit) !Lit {
        return not(try g.and2(not(x), not(y)));
    }

    pub fn xor2(g: *Aig, x: Lit, y: Lit) !Lit {
        if (x == f) return y;
        if (y == f) return x;
        if (x == t) return not(y);
        if (y == t) return not(x);
        if (x == y) return f;
        if (x == not(y)) return t;
        const p = try g.and2(x, not(y));
        const q = try g.and2(not(x), y);
        return g.or2(p, q);
    }

    /// `c ? x : y`.
    pub fn mux(g: *Aig, c: Lit, x: Lit, y: Lit) !Lit {
        if (c == t) return x;
        if (c == f) return y;
        if (x == y) return x;
        return g.or2(try g.and2(c, x), try g.and2(not(c), y));
    }

    // ---- Bit vectors ----

    pub fn vec(g: *Aig, w: usize) ![]Lit {
        return g.a.alloc(Lit, w);
    }

    pub fn inputVec(g: *Aig, w: usize) ![]Lit {
        const v = try g.vec(w);
        for (v) |*b| b.* = try g.input();
        return v;
    }

    pub fn constVec(g: *Aig, w: usize, value: u64) ![]Lit {
        const v = try g.vec(w);
        for (v, 0..) |*b, i| b.* = if (i < 64 and (value >> @intCast(i)) & 1 != 0) t else f;
        return v;
    }

    pub fn notVec(g: *Aig, x: []const Lit) ![]Lit {
        const v = try g.vec(x.len);
        for (v, x) |*b, xb| b.* = not(xb);
        return v;
    }

    pub const Op2 = enum { @"and", @"or", xor };

    pub fn bitwise(g: *Aig, op: Op2, x: []const Lit, y: []const Lit) ![]Lit {
        const v = try g.vec(x.len);
        for (v, x, y) |*b, xb, yb| b.* = switch (op) {
            .@"and" => try g.and2(xb, yb),
            .@"or" => try g.or2(xb, yb),
            .xor => try g.xor2(xb, yb),
        };
        return v;
    }

    pub const Sum = struct { v: []Lit, carry: Lit, over: Lit };

    /// `x + y + cin`, with the carry out of the top bit and the signed
    /// overflow.
    pub fn add(g: *Aig, x: []const Lit, y: []const Lit, cin: Lit) !Sum {
        const v = try g.vec(x.len);
        var c = cin;
        var c_top: Lit = f;
        for (v, x, y, 0..) |*b, xb, yb, i| {
            if (i + 1 == x.len) c_top = c;
            const s = try g.xor2(xb, yb);
            b.* = try g.xor2(s, c);
            c = try g.or2(try g.and2(xb, yb), try g.and2(s, c));
        }
        return .{ .v = v, .carry = c, .over = try g.xor2(c, c_top) };
    }

    /// The low `w` bits of `x * y`.
    pub fn mulLow(g: *Aig, x: []const Lit, y: []const Lit) ![]Lit {
        var acc = try g.constVec(x.len, 0);
        for (y, 0..) |yb, i| {
            if (yb == f) continue;
            const part = try g.vec(x.len);
            for (part, 0..) |*b, j| b.* = if (j < i) f else try g.and2(x[j - i], yb);
            acc = (try g.add(acc, part, f)).v;
        }
        return acc;
    }

    pub fn signExtend(g: *Aig, x: []const Lit, w: usize) ![]Lit {
        const v = try g.vec(w);
        for (v, 0..) |*b, i| b.* = if (i < x.len) x[i] else x[x.len - 1];
        return v;
    }

    pub fn zeroExtend(g: *Aig, x: []const Lit, w: usize) ![]Lit {
        const v = try g.vec(w);
        for (v, 0..) |*b, i| b.* = if (i < x.len) x[i] else f;
        return v;
    }

    /// True when the signed product of `x` and `y` does not fit in their
    /// width.
    pub fn mulOverflow(g: *Aig, x: []const Lit, y: []const Lit) !Lit {
        const w = x.len;
        const p = try g.mulLow(try g.signExtend(x, 2 * w), try g.signExtend(y, 2 * w));
        var bad: Lit = f;
        for (p[w..]) |b| bad = try g.or2(bad, try g.xor2(b, p[w - 1]));
        return bad;
    }

    /// `x < y` as unsigned values: the borrow of `x - y`.
    pub fn ult(g: *Aig, x: []const Lit, y: []const Lit) !Lit {
        return not((try g.add(x, try g.notVec(y), t)).carry);
    }

    pub fn isZero(g: *Aig, x: []const Lit) !Lit {
        var any: Lit = f;
        for (x) |b| any = try g.or2(any, b);
        return not(any);
    }

    /// The even parity of `x`.
    pub fn parityEven(g: *Aig, x: []const Lit) !Lit {
        var p: Lit = f;
        for (x) |b| p = try g.xor2(p, b);
        return not(p);
    }

    pub fn eqVec(g: *Aig, x: []const Lit, y: []const Lit) !Lit {
        var diff: Lit = f;
        for (x, y) |xb, yb| diff = try g.or2(diff, try g.xor2(xb, yb));
        return not(diff);
    }

    pub fn muxVec(g: *Aig, c: Lit, x: []const Lit, y: []const Lit) ![]Lit {
        const v = try g.vec(x.len);
        for (v, x, y) |*b, xb, yb| b.* = try g.mux(c, xb, yb);
        return v;
    }

    // ---- Simulation ----

    /// The value of each node for 64 inputs at once: `in[k]` is the
    /// word of input `k` of `inputs`.
    pub fn simulate(g: *const Aig, a: Allocator, in: []const u64) ![]u64 {
        const vals = try a.alloc(u64, g.nodes.items.len);
        vals[0] = 0;
        var k: usize = 0;
        for (g.nodes.items[1..], 1..) |n, i| {
            if (n.l == input_mark) {
                vals[i] = in[k];
                k += 1;
            } else vals[i] = litVal(vals, n.l) & litVal(vals, n.r);
        }
        return vals;
    }

    pub fn litVal(vals: []const u64, x: Lit) u64 {
        const v = vals[x >> 1];
        return if (x & 1 != 0) ~v else v;
    }
};

// ---- The solver ----

pub const Result = enum { sat, unsat, unknown };

const Clause = struct { start: u32, len: u32 };

/// A CDCL solver over the variables 0 to n-1. A literal of the solver
/// is the variable times two, plus one for the negation, as in the graph.
pub const Solver = struct {
    a: Allocator,
    n: u32,
    lits: std.ArrayList(Lit) = .empty,
    clauses: std.ArrayList(Clause) = .empty,
    watches: []std.ArrayList(u32),
    /// 0 unassigned, 1 true, 2 false, for each variable.
    value: []u8,
    level: []u32,
    reason: []?u32,
    trail: std.ArrayList(Lit) = .empty,
    lim: std.ArrayList(u32) = .empty,
    qhead: usize = 0,
    activity: []f64,
    inc: f64 = 1.0,
    seen: []bool,
    phase: []bool,
    empty: bool = false,
    conflicts: u64 = 0,
    limit: u64 = 20_000_000,

    pub fn init(a: Allocator, n: u32) !Solver {
        const w = try a.alloc(std.ArrayList(u32), 2 * n);
        for (w) |*x| x.* = .empty;
        const s: Solver = .{
            .a = a,
            .n = n,
            .watches = w,
            .value = try a.alloc(u8, n),
            .level = try a.alloc(u32, n),
            .reason = try a.alloc(?u32, n),
            .activity = try a.alloc(f64, n),
            .seen = try a.alloc(bool, n),
            .phase = try a.alloc(bool, n),
        };
        @memset(s.value, 0);
        @memset(s.level, 0);
        @memset(s.reason, null);
        @memset(s.activity, 0);
        @memset(s.seen, false);
        @memset(s.phase, false);
        return s;
    }

    fn litValue(s: *const Solver, x: Lit) u8 {
        const v = s.value[x >> 1];
        if (v == 0) return 0;
        const pos = v == 1;
        return if (pos == (x & 1 == 0)) 1 else 2;
    }

    fn assign(s: *Solver, x: Lit, why: ?u32) !void {
        const v = x >> 1;
        s.value[v] = if (x & 1 == 0) 1 else 2;
        s.level[v] = @intCast(s.lim.items.len);
        s.reason[v] = why;
        try s.trail.append(s.a, x);
    }

    /// Adds a clause at level 0.
    pub fn addClause(s: *Solver, c: []const Lit) !void {
        if (s.empty) return;
        // Drop false literals and duplicates; a true literal or `x | ~x`
        // makes the clause true.
        var buf: std.ArrayList(Lit) = .empty;
        defer buf.deinit(s.a);
        outer: for (c) |x| {
            const v = s.litValue(x);
            if (v == 1) return;
            if (v == 2) continue;
            for (buf.items) |y| {
                if (y == x) continue :outer;
                if (y == not(x)) return;
            }
            try buf.append(s.a, x);
        }
        if (buf.items.len == 0) {
            s.empty = true;
            return;
        }
        if (buf.items.len == 1) {
            try s.assign(buf.items[0], null);
            if (try s.propagate() != null) s.empty = true;
            return;
        }
        _ = try s.store(buf.items);
    }

    fn store(s: *Solver, c: []const Lit) !u32 {
        const id: u32 = @intCast(s.clauses.items.len);
        const start: u32 = @intCast(s.lits.items.len);
        try s.lits.appendSlice(s.a, c);
        try s.clauses.append(s.a, .{ .start = start, .len = @intCast(c.len) });
        try s.watches[not(c[0])].append(s.a, id);
        try s.watches[not(c[1])].append(s.a, id);
        return id;
    }

    /// Unit propagation. The conflict clause, or null.
    fn propagate(s: *Solver) !?u32 {
        while (s.qhead < s.trail.items.len) {
            const p = s.trail.items[s.qhead];
            s.qhead += 1;
            // The clauses that watch `~p`: each is in the list of `p`.
            const ws = &s.watches[p];
            var i: usize = 0;
            var j: usize = 0;
            while (i < ws.items.len) : (i += 1) {
                const id = ws.items[i];
                const cl = s.clauses.items[id];
                const c = s.lits.items[cl.start..][0..cl.len];
                const fl = not(p);
                if (c[0] == fl) std.mem.swap(Lit, &c[0], &c[1]);
                if (s.litValue(c[0]) == 1) {
                    ws.items[j] = id;
                    j += 1;
                    continue;
                }
                var moved = false;
                for (c[2..], 2..) |x, k| if (s.litValue(x) != 2) {
                    c[1] = x;
                    c[k] = fl;
                    try s.watches[not(c[1])].append(s.a, id);
                    moved = true;
                    break;
                };
                if (moved) continue;
                ws.items[j] = id;
                j += 1;
                if (s.litValue(c[0]) == 2) {
                    while (i + 1 < ws.items.len) {
                        i += 1;
                        ws.items[j] = ws.items[i];
                        j += 1;
                    }
                    ws.shrinkRetainingCapacity(j);
                    return id;
                }
                try s.assign(c[0], id);
            }
            ws.shrinkRetainingCapacity(j);
        }
        return null;
    }

    fn bump(s: *Solver, v: u32) void {
        s.activity[v] += s.inc;
        if (s.activity[v] > 1e100) {
            for (s.activity) |*x| x.* *= 1e-100;
            s.inc *= 1e-100;
        }
    }

    /// The learned clause of the conflict `confl`, with the asserting
    /// literal first, and the level to go back to.
    fn analyze(s: *Solver, confl0: u32, out: *std.ArrayList(Lit)) !u32 {
        out.clearRetainingCapacity();
        try out.append(s.a, 0);
        var counter: u32 = 0;
        var p: ?Lit = null;
        var confl = confl0;
        var idx = s.trail.items.len;
        const cur: u32 = @intCast(s.lim.items.len);
        while (true) {
            const cl = s.clauses.items[confl];
            const c = s.lits.items[cl.start..][0..cl.len];
            for (c) |x| {
                if (p != null and x == p.?) continue;
                const v = x >> 1;
                if (s.seen[v] or s.level[v] == 0) continue;
                s.seen[v] = true;
                s.bump(v);
                if (s.level[v] == cur) counter += 1 else try out.append(s.a, x);
            }
            while (true) {
                idx -= 1;
                if (s.seen[s.trail.items[idx] >> 1]) break;
            }
            p = s.trail.items[idx];
            s.seen[p.? >> 1] = false;
            counter -= 1;
            if (counter == 0) break;
            confl = s.reason[p.? >> 1].?;
        }
        out.items[0] = not(p.?);
        var back: u32 = 0;
        var best: usize = 1;
        for (out.items[1..], 1..) |x, k| {
            s.seen[x >> 1] = false;
            if (s.level[x >> 1] > back) {
                back = s.level[x >> 1];
                best = k;
            }
        }
        if (out.items.len > 1) std.mem.swap(Lit, &out.items[1], &out.items[best]);
        s.inc *= 1.0 / 0.95;
        return back;
    }

    fn cancel(s: *Solver, lvl: u32) void {
        if (s.lim.items.len <= lvl) return;
        const to = s.lim.items[lvl];
        var i = s.trail.items.len;
        while (i > to) {
            i -= 1;
            const v = s.trail.items[i] >> 1;
            s.phase[v] = s.value[v] == 1;
            s.value[v] = 0;
            s.reason[v] = null;
        }
        s.trail.shrinkRetainingCapacity(to);
        s.lim.shrinkRetainingCapacity(lvl);
        s.qhead = to;
    }

    fn pick(s: *Solver) ?Lit {
        var best: ?u32 = null;
        for (0..s.n) |v| {
            if (s.value[v] != 0) continue;
            if (best == null or s.activity[v] > s.activity[best.?]) best = @intCast(v);
        }
        const v = best orelse return null;
        return (v << 1) | @as(u32, if (s.phase[v]) 0 else 1);
    }

    fn luby(start: u64) u64 {
        var i = start;
        var size: u64 = 1;
        var seq: u64 = 0;
        while (size < i + 1) {
            seq += 1;
            size = 2 * size + 1;
        }
        while (size - 1 != i) {
            size = (size - 1) >> 1;
            seq -= 1;
            i = i % size;
        }
        return @as(u64, 1) << @intCast(seq);
    }

    pub fn solve(s: *Solver) !Result {
        if (s.empty) return .unsat;
        if (try s.propagate() != null) return .unsat;
        var learnt: std.ArrayList(Lit) = .empty;
        defer learnt.deinit(s.a);
        var restarts: u64 = 0;
        while (true) {
            const budget = 100 * luby(restarts);
            var n: u64 = 0;
            while (true) {
                if (try s.propagate()) |confl| {
                    s.conflicts += 1;
                    n += 1;
                    if (s.lim.items.len == 0) return .unsat;
                    if (s.conflicts > s.limit) return .unknown;
                    const back = try s.analyze(confl, &learnt);
                    s.cancel(back);
                    if (learnt.items.len == 1) {
                        try s.assign(learnt.items[0], null);
                    } else {
                        const id = try s.store(learnt.items);
                        try s.assign(learnt.items[0], id);
                    }
                    continue;
                }
                if (n >= budget) break;
                const d = s.pick() orelse return .sat;
                try s.lim.append(s.a, @intCast(s.trail.items.len));
                try s.assign(d, null);
            }
            restarts += 1;
            s.cancel(0);
        }
    }

    /// The value of variable `v` in the model of `.sat`.
    pub fn model(s: *const Solver, v: u32) bool {
        return s.value[v] == 1;
    }
};

/// True when literal `root` of `g` can be true: the solver runs on the
/// cone of `root`. `model` gets the value of each input of the graph in
/// the order of `g.inputs` on `.sat`.
pub fn satisfiable(a: Allocator, g: *const Aig, root: Lit, model: ?[]bool) !Result {
    if (root == f) return .unsat;
    if (root == t) return .sat;
    var s = try Solver.init(a, @intCast(g.nodes.items.len));
    try s.addClause(&.{not(t)}); // variable 0 is false
    // The cone of `root`.
    const in_cone = try a.alloc(bool, g.nodes.items.len);
    @memset(in_cone, false);
    in_cone[root >> 1] = true;
    var i = g.nodes.items.len;
    while (i > 1) {
        i -= 1;
        if (!in_cone[i]) continue;
        const n = g.nodes.items[i];
        if (n.l == input_mark) continue;
        in_cone[n.l >> 1] = true;
        in_cone[n.r >> 1] = true;
        const o: Lit = @intCast(i << 1);
        try s.addClause(&.{ not(o), n.l });
        try s.addClause(&.{ not(o), n.r });
        try s.addClause(&.{ o, not(n.l), not(n.r) });
    }
    try s.addClause(&.{root});
    const r = try s.solve();
    if (r == .sat) if (model) |m| {
        for (g.inputs.items, 0..) |n, k| m[k] = s.model(n);
    };
    return r;
}

test "sat: x + y - y is x at 16 bits, and x + y is not x" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var g = try Aig.init(a);
    const x = try g.inputVec(16);
    const y = try g.inputVec(16);
    const s = (try g.add(x, y, f)).v;
    const d = (try g.add(s, try g.notVec(y), t)).v;
    try std.testing.expectEqual(Result.unsat, try satisfiable(a, &g, not(try g.eqVec(d, x)), null));
    try std.testing.expectEqual(Result.sat, try satisfiable(a, &g, not(try g.eqVec(s, x)), null));
}
