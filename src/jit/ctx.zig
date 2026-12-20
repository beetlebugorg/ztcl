//! The type context of lazy basic block versioning in tier 1.
//!
//! A context holds the facts that the fast paths of the instructions
//! before a point proved: a stack place holds an integer, the value of
//! the cell of a slot is an integer, and the slot has a plain cell with
//! no link. A template reads the context and leaves out each tag check
//! that a fact proves. `after` gives the context after an instruction on
//! its fast path, for the next instruction and for its jump target.
//!
//! The code of each instruction at its label (the generic version)
//! starts with no facts: each slow path, each entry of `jit.enter`, and
//! each exit of tier 2 goes there. An edge with facts goes to a version
//! of its target for those facts, made on first use, at most
//! `max_versions` for each instruction. A version ends at the first
//! instruction where the facts are gone, with a jump to the generic
//! code.
//!
//! A fact holds only while no script runs: each instruction that calls a
//! helper on its fast path clears the context. A helper can grow the
//! frame, link a slot, add a trace, or write a cell. The validator of
//! the bytecode (`docs/dev/spec.md`) proves the kinds of the state of a
//! `foreach` loop, so those two checks need no fact.
//!
//! The idea of the versions is from the papers and the talks of Maxime
//! Chevalier-Boisvert and Marc Feeley on basic block versioning
//! (`docs/references/`). The code is our own.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const vm = @import("../vm.zig");
const verify = @import("verify.zig");
const helpers = @import("helpers.zig");
const expr = @import("../expr.zig");

/// The most versions of one instruction, after its generic code.
pub const max_versions = 4;

/// The most slots with facts in one context.
const max_slots = 4;

/// The look ahead of `prune`, in instructions.
const look = 6;

pub const Ctx = struct {
    /// Bit k: stack place k holds an integer. Places at 32 and above
    /// have no facts.
    stack: u32 = 0,
    n: u8 = 0,
    /// The slots with facts, in ascending order. The entries at `n` and
    /// above are 0.
    slots: [max_slots]u32 = @splat(0),
    /// Bit 0: the cell of the slot is a plain value cell with no link.
    /// Bit 1: the value of the cell (after its links) is an integer.
    facts: [max_slots]u8 = @splat(0),

    pub const direct: u8 = 1;
    pub const int: u8 = 2;

    pub fn empty(c: Ctx) bool {
        return c.stack == 0 and c.n == 0;
    }

    pub fn eql(a: Ctx, b: Ctx) bool {
        return std.meta.eql(a, b);
    }

    pub fn stackInt(c: Ctx, k: i64) bool {
        return k >= 0 and k < 32 and (c.stack >> @intCast(k)) & 1 != 0;
    }

    pub fn setStack(c: *Ctx, k: i64) void {
        if (k >= 0 and k < 32) c.stack |= @as(u32, 1) << @intCast(k);
    }

    /// Clears the facts of stack place k and the places above it.
    pub fn clearFrom(c: *Ctx, k: i64) void {
        if (k <= 0) {
            c.stack = 0;
        } else if (k < 32) c.stack &= (@as(u32, 1) << @intCast(k)) - 1;
    }

    fn find(c: Ctx, slot: u32) ?usize {
        for (c.slots[0..c.n], 0..) |s, k| if (s == slot) return k;
        return null;
    }

    pub fn get(c: Ctx, s: u32) u8 {
        return if (c.find(s)) |k| c.facts[k] else 0;
    }

    /// Sets the facts of slot `s`. With all slots in use, a new slot gets
    /// no facts.
    pub fn setSlot(c: *Ctx, s: u32, f: u8) void {
        if (c.find(s)) |k| {
            if (f == 0) return c.dropAt(k);
            c.facts[k] = f;
            return;
        }
        if (f == 0 or c.n == max_slots) return;
        var k: usize = c.n;
        while (k > 0 and c.slots[k - 1] > s) : (k -= 1) {
            c.slots[k] = c.slots[k - 1];
            c.facts[k] = c.facts[k - 1];
        }
        c.slots[k] = s;
        c.facts[k] = f;
        c.n += 1;
    }

    fn dropAt(c: *Ctx, k: usize) void {
        var j = k;
        while (j + 1 < c.n) : (j += 1) {
            c.slots[j] = c.slots[j + 1];
            c.facts[j] = c.facts[j + 1];
        }
        c.n -= 1;
        c.slots[c.n] = 0;
        c.facts[c.n] = 0;
    }

    /// Clears the integer fact of each slot: a store through one slot can
    /// write the cell of another slot through a link.
    fn dropInts(c: *Ctx) void {
        var k: usize = 0;
        while (k < c.n) {
            c.facts[k] &= ~int;
            if (c.facts[k] == 0) c.dropAt(k) else k += 1;
        }
    }
};

/// The kind of a literal that a `push` copies. A literal never changes
/// its kind: `bin_vi` and `jf_vi` read its integer with no check.
fn litInt(code: *const vm.Code, k: u32) bool {
    return code.lits[k] == .int;
}

/// True when the fast path of `pc` falls through to `pc + 1`.
pub fn fallsThrough(op: vm.Op) bool {
    return switch (op) {
        .jump, .ret, .guard_n => false,
        else => true,
    };
}

/// The context after the fast path of instruction `pc`, on each edge.
/// Each instruction that is not in the list clears the context.
pub fn after(code: *const vm.Code, info: *const verify.Info, pc: u32, in: Ctx) Ctx {
    if (code.named) return .{};
    const i = code.ins[pc];
    const d: i64 = info.depth[pc];
    var c = in;
    switch (i.op) {
        .step, .guard, .guard_n, .jump => {},
        .pop => c.clearFrom(d - 1),
        .push => {
            c.clearFrom(d);
            if (litInt(code, i.a)) c.setStack(d);
        },
        .push_empty => c.clearFrom(d),
        .load => {
            c.clearFrom(d);
            if (i.x == 1) {
                c.setSlot(i.a, 0);
            } else {
                c.setSlot(i.a, c.get(i.a) | Ctx.direct);
                if (c.get(i.a) & Ctx.int != 0) c.setStack(d);
            }
        },
        .store, .store_pop => {
            const is_int = c.stackInt(d - 1);
            if (!is_int) c.dropInts();
            c.setSlot(i.a, if (is_int) Ctx.direct | Ctx.int else Ctx.direct);
            if (i.op == .store_pop) c.clearFrom(d - 1);
        },
        .bin_vv, .bin_vi => {
            if (!helpers.fastOp(@fromBackingInt(@intCast(i.x)))) return .{};
            c.setSlot(i.a, Ctx.direct | Ctx.int);
            if (i.op == .bin_vv) c.setSlot(i.b, Ctx.direct | Ctx.int);
            c.clearFrom(d);
            c.setStack(d);
        },
        .binary => {
            if (!helpers.fastOp(@fromBackingInt(@intCast(i.x)))) return .{};
            c.clearFrom(d - 2);
            c.setStack(d - 2);
        },
        .jf_vv, .jf_vi => {
            c.setSlot(i.a, Ctx.direct | Ctx.int);
            if (i.op == .jf_vv) c.setSlot(i.b, Ctx.direct | Ctx.int);
        },
        .jump_false, .jump_true => c.clearFrom(d - 1),
        .to_bool => c.setStack(d - 1),
        .incr, .incr_drop, .incr_value => {
            c.setSlot(i.a, Ctx.direct | Ctx.int);
            switch (i.op) {
                .incr => {
                    c.clearFrom(d);
                    c.setStack(d);
                },
                .incr_value => c.setStack(d - 1),
                else => {},
            }
        },
        .access => switch (i.x) {
            0 => {
                c.clearFrom(d - 1);
                c.setStack(d - 1);
            },
            1 => c.clearFrom(d - 2),
            else => return .{},
        },
        else => return .{},
    }
    return c;
}

/// The places that one instruction reads with a check that a fact can
/// replace, and the places that it writes.
pub const Use = struct {
    slots: [2]u32 = .{ 0, 0 },
    n_slots: u8 = 0,
    stack: u32 = 0,
    /// The slots and the stack places that get new facts or lose them.
    def_slots: [2]u32 = .{ 0, 0 },
    n_defs: u8 = 0,
    def_stack: u32 = 0,

    fn slot(u: *Use, s: u32) void {
        u.slots[u.n_slots] = s;
        u.n_slots += 1;
    }
    fn def(u: *Use, s: u32) void {
        u.def_slots[u.n_defs] = s;
        u.n_defs += 1;
    }
    fn st(m: *u32, k: i64) void {
        if (k >= 0 and k < 32) m.* |= @as(u32, 1) << @intCast(k);
    }
};

fn useOf(code: *const vm.Code, info: *const verify.Info, pc: u32) Use {
    const i = code.ins[pc];
    const d: i64 = info.depth[pc];
    var u: Use = .{};
    switch (i.op) {
        .load => {
            u.slot(i.a);
            u.def(i.a);
            Use.st(&u.def_stack, d);
        },
        .store, .store_pop => {
            u.slot(i.a);
            u.def(i.a);
            Use.st(&u.stack, d - 1);
            if (i.op == .store_pop) Use.st(&u.def_stack, d - 1);
        },
        .bin_vv, .jf_vv => {
            u.slot(i.a);
            u.slot(i.b);
            u.def(i.a);
            u.def(i.b);
            if (i.op == .bin_vv) Use.st(&u.def_stack, d);
        },
        .bin_vi, .jf_vi, .incr, .incr_drop => {
            u.slot(i.a);
            u.def(i.a);
            if (i.op == .bin_vi or i.op == .incr) Use.st(&u.def_stack, d);
        },
        .incr_value => {
            u.slot(i.a);
            u.def(i.a);
            Use.st(&u.stack, d - 1);
            Use.st(&u.def_stack, d - 1);
        },
        .binary => {
            Use.st(&u.stack, d - 2);
            Use.st(&u.stack, d - 1);
            Use.st(&u.def_stack, d - 2);
            Use.st(&u.def_stack, d - 1);
        },
        .jump_false, .jump_true, .to_bool => {
            Use.st(&u.stack, d - 1);
            Use.st(&u.def_stack, d - 1);
        },
        .pop => Use.st(&u.def_stack, d - 1),
        .push, .push_empty => Use.st(&u.def_stack, d),
        .access => switch (i.x) {
            0 => Use.st(&u.def_stack, d - 1),
            1 => {
                Use.st(&u.stack, d - 1);
                Use.st(&u.def_stack, d - 2);
                Use.st(&u.def_stack, d - 1);
            },
            else => {},
        },
        else => {},
    }
    return u;
}

/// False for an instruction where `after` clears the context.
fn keeps(code: *const vm.Code, pc: u32) bool {
    const i = code.ins[pc];
    return switch (i.op) {
        .step, .guard, .guard_n, .jump, .pop, .push, .push_empty, .load, .store, .store_pop => true,
        .jf_vv, .jf_vi, .jump_false, .jump_true, .to_bool, .incr, .incr_drop, .incr_value => true,
        .bin_vv, .bin_vi, .binary => helpers.fastOp(@fromBackingInt(@intCast(i.x))),
        .access => i.x <= 1,
        else => false,
    };
}

/// The static facts of each instruction that `prune` reads, made once
/// for each compile, so the walk of `prune` reads no instruction.
pub const Plan = struct {
    uses: []Use,
    /// The next instruction on the path of the fall through and of each
    /// `jump`, or `none` when the walk ends there: an instruction that
    /// clears the context, a `ret`, or an unreachable instruction.
    succ: []u32,
    /// 1 for a loop head, 2 for another instruction of a loop: from a
    /// loop head to the last backward jump to it. 0 outside each loop.
    /// Only an instruction of a loop gets versions, so the code outside
    /// the loops compiles as before.
    loop: []u8,

    pub const none = std.math.maxInt(u32);

    pub fn init(a: std.mem.Allocator, code: *const vm.Code, info: *const verify.Info) std.mem.Allocator.Error!Plan {
        const n = code.ins.len;
        const uses = try a.alloc(Use, n);
        errdefer a.free(uses);
        const succ = try a.alloc(u32, n);
        errdefer a.free(succ);
        const loop = try a.alloc(u8, n);
        @memset(loop, 0);
        for (0..n) |k| {
            const i = code.ins[k];
            const t: ?u32 = switch (i.op) {
                .jump => i.a,
                .jump_false, .jump_true => i.a,
                .jf_vv, .jf_vi => i.c,
                else => null,
            };
            if (t) |h| if (h <= k and info.reachable[k]) {
                for (h..k + 1) |j| if (loop[j] == 0) {
                    loop[j] = 2;
                };
                loop[h] = 1;
            };
        }
        for (0..n) |k| {
            const pc: u32 = @intCast(k);
            uses[k] = if (code.named or !info.reachable[k]) .{} else useOf(code, info, pc);
            const i = code.ins[k];
            const kill = code.named or !info.reachable[k] or !keeps(code, pc);
            succ[k] = if (kill) none else switch (i.op) {
                .jump => i.a,
                .guard_n => pc + i.b,
                .ret => none,
                else => pc + 1,
            };
            if (succ[k] != none and succ[k] >= n) succ[k] = none;
        }
        return .{ .uses = uses, .succ = succ, .loop = loop };
    }

    pub fn deinit(p: *Plan, a: std.mem.Allocator) void {
        a.free(p.uses);
        a.free(p.succ);
        a.free(p.loop);
    }
};

/// The facts of `in` that a version of `start` reads: each fact that an
/// instruction of the first `look` instructions on the path of the fall
/// through and of each `jump` reads before a write of its place. Two
/// edges with facts that differ only in facts that no instruction reads
/// get one version. Empty when a version reads no fact.
pub fn prune(plan: *const Plan, start: u32, in: Ctx) Ctx {
    var keep: Ctx = .{};
    if (in.empty()) return keep;
    var pc = start;
    var def_slots: [2 * look]u32 = undefined;
    var n_def: usize = 0;
    var def_stack: u32 = 0;
    for (0..look) |_| {
        if (pc >= plan.uses.len) break;
        const u = &plan.uses[pc];
        for (u.slots[0..u.n_slots]) |sl| {
            if (std.mem.indexOfScalar(u32, def_slots[0..n_def], sl) != null) continue;
            const f = in.get(sl);
            if (f != 0) keep.setSlot(sl, f);
        }
        keep.stack |= u.stack & ~def_stack & in.stack;
        for (u.def_slots[0..u.n_defs]) |sl| {
            def_slots[n_def] = sl;
            n_def += 1;
        }
        def_stack |= u.def_stack;
        pc = plan.succ[pc];
        if (pc == Plan.none) break;
    }
    return keep;
}

test "a context keeps its slots in order and drops the integer facts on a store" {
    var c: Ctx = .{};
    c.setSlot(5, Ctx.direct | Ctx.int);
    c.setSlot(2, Ctx.int);
    try std.testing.expectEqual(@as(u32, 2), c.slots[0]);
    try std.testing.expectEqual(Ctx.direct | Ctx.int, c.get(5));
    c.dropInts();
    try std.testing.expectEqual(@as(u8, 1), c.n);
    try std.testing.expectEqual(Ctx.direct, c.get(5));
    c.setStack(3);
    c.setStack(1);
    c.clearFrom(2);
    try std.testing.expect(c.stackInt(1) and !c.stackInt(3));
    var d: Ctx = .{};
    d.setSlot(5, Ctx.direct);
    d.setStack(1);
    try std.testing.expect(c.eql(d));
}
