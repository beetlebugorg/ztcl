//! The loop plan of tier 2: the loops that tier 2 can compile, and a
//! kind for each value in them. This file makes no machine code.
//!
//! A loop is the range from a loop head of the verifier to the last
//! backward jump to that head. Each jump inside a loop goes forward,
//! except the jump back to the head, and a loop with an inner loop is
//! not eligible. So one pass over the instructions of the range in their
//! order sees each predecessor of an instruction before the instruction.
//! The pass gives each stack place and each slot a kind: `int`,
//! `double`, or `any`. Two paths to one address with different kinds
//! give `any`. A `ret` in the loop has no successor: the code exits to
//! tier 1 before it, and tier 1 returns.
//!
//! The kind of a slot at the head comes from its cell when the plan is
//! made. At the backward jump, each slot must have its kind at the head.
//! When a slot differs, the plan runs again one time with that slot as
//! `any`. When the second plan also differs, the loop is not eligible.
//!
//! A part is a run of instructions with no branch target after its
//! first instruction, no branch before its last instruction, and no
//! call. Tier 2 checks the steps of a part one time at its start. A
//! `guard` is no branch in tier 2: the entry and each call that can run
//! a script check the epoch, so each `guard` of the loop passes.
//!
//! A helper call can change each cell, so the plan gives no kind to a
//! slot that a helper writes: it gets `any`. `foreach_next` and
//! `foreach_next_lists` are the exceptions. Their slots keep their kind.
//! Tier 2 checks the tag of each item of `foreach_next` before the
//! store, and the tag of each slot after the helper call of
//! `foreach_next_lists`.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const vm = @import("../vm.zig");
const expr = @import("../expr.zig");
const verify = @import("verify.zig");

const Allocator = std.mem.Allocator;

pub const Kind = enum(u8) { int, double, any };

pub const SlotUse = struct {
    slot: u32,
    read: bool = false,
    written: bool = false,
    /// The kind at the head of the loop.
    entry: Kind,
    /// The count of instructions that read or write the slot.
    uses: u32 = 0,
};

/// A `lindex $list $i` of a counted loop with no bounds check (#2450):
/// the address of its `access`, the slot of the list, the slot of the
/// counter, and the bound of the loop, a slot or an integer literal. The
/// entry block checks that the list has `bound` items or more and that
/// the counter is not negative.
pub const Bound = struct { pc: u32, list: u32, counter: u32, bound: u32, lit: bool };

pub const Part = struct { first: u32, last: u32, steps: u32 };

/// A call of a small proc that tier 2 runs inline (`inlineBody`): the
/// site index of the `invoke`, the body, and the `id` of the proc.
/// `steps` counts the step of the `invoke` and each check of the body.
pub const InlineSite = struct {
    site: u32,
    code: *const vm.Code,
    id: u64,
    steps: u32,
};

/// The site of `invoke` instruction `i` in `sites`, when the call runs
/// inline: each argument has the kind `int` (`stack`, before `i`).
pub fn inlineOf(i: vm.Ins, stack: []const Kind, sites: []const InlineSite) ?*const InlineSite {
    if (i.op != .invoke) return null;
    for (sites) |*x| if (x.site == i.a) {
        if (i.b < 1 or stack.len < i.b) return null;
        for (stack[stack.len - i.b + 1 ..]) |k| if (k != .int) return null;
        return x;
    };
    return null;
}

/// The count of compute units of instruction `i` in a part of tier 2.
pub fn stepsOf(i: vm.Ins, stack: []const Kind, sites: []const InlineSite) u32 {
    if (isCheck(i.op)) return 1;
    if (inlineOf(i, stack, sites)) |x| return x.steps;
    return 0;
}

/// The facts of the body of a proc that tier 2 can run inline, or null.
/// The body is one run of instructions from address 0 to its first
/// `ret`, with no jump other than the jump of a `guard` to its cold
/// block. Each instruction works on integers: a literal integer, a
/// local that the body stored before or a parameter, `+`, `-`, `*`, and
/// the compares. So the body runs no command, reads no variable outside
/// its frame, and can fail only by an overflow, which goes back to the
/// call (task 44).
pub const Body = struct { steps: u32, end: u32, depth: u32 };

pub const max_inline = 32;

pub fn inlineBody(code: *const vm.Code, params: u32) ?Body {
    if (code.named or params > code.names.len) return null;
    var stored: u64 = 0;
    if (code.names.len > 64) return null;
    if (params > 0) stored = (@as(u64, 1) << @intCast(params)) - 1;
    var steps: u32 = 0;
    var depth: u32 = 0;
    var top: u32 = 0;
    for (code.ins, 0..) |i, pc| {
        if (pc >= max_inline) return null;
        switch (i.op) {
            .guard => {
                if (i.a <= pc) return null;
                steps += 1;
            },
            .push => {
                if (i.a >= code.lits.len or code.lits[i.a] != .int) return null;
                top += 1;
            },
            .load => {
                if (i.x != 0 or i.a >= 64 or stored & (@as(u64, 1) << @intCast(i.a)) == 0) return null;
                top += 1;
            },
            .store, .store_pop => {
                if (i.x != 0 or top < 1 or i.a >= code.names.len) return null;
                stored |= @as(u64, 1) << @intCast(i.a);
                if (i.op == .store_pop) top -= 1;
            },
            .pop => {
                if (top < 1) return null;
                top -= 1;
            },
            .bin_vv, .bin_vi => {
                if (!bodyOp(i.x)) return null;
                if (i.a >= 64 or stored & (@as(u64, 1) << @intCast(i.a)) == 0) return null;
                if (i.op == .bin_vv and (i.b >= 64 or stored & (@as(u64, 1) << @intCast(i.b)) == 0)) return null;
                if (i.op == .bin_vi and (i.b >= code.lits.len or code.lits[i.b] != .int)) return null;
                top += 1;
            },
            .binary => {
                if (!bodyOp(i.x) or top < 2) return null;
                top -= 1;
            },
            .ret => {
                if (top < 1) return null;
                return .{ .steps = steps, .end = @intCast(pc), .depth = depth };
            },
            else => return null,
        }
        depth = @max(depth, top);
    }
    return null;
}

/// `+`, `-`, `*`, and the compares: the operators of an inline body.
fn bodyOp(x: u32) bool {
    const op: expr.BinOp = @fromBackingInt(@intCast(x));
    return isCompare(op) or op == .add or op == .sub or op == .mul;
}

pub const LoopPlan = struct {
    head: u32,
    back: u32,
    /// Each slot of the loop.
    slots: []SlotUse,
    /// For each instruction of the loop, from `head`: the kind of each
    /// stack place before the instruction.
    kinds: []const []const Kind,
    /// For each instruction of the loop: the kind of each slot of `slots`
    /// before the instruction.
    slot_kinds: []const []const Kind,
    /// For each instruction of the loop: the kind of each stack place
    /// after the instruction, for both successors.
    outs: []const []const Kind,
    parts: []const Part,
    /// Each address where a guard can fail.
    exits: []const u32,
    /// The address of the `incr` of the counter of the loop when its add
    /// cannot overflow (`provenIncr`), else null.
    proven: ?u32 = null,
    /// The `lindex` of the loop whose index is in range (`boundedAccesses`).
    bounded: []const Bound = &.{},
    /// True when the proofs of `proven` and `bounded` need that no variable
    /// trace is set: the slow path of a load or a store can run a trace
    /// script. The entry block exits to tier 1 when one is set. No script
    /// of the loop can set one (`Builder.scripts`).
    untraced: bool = false,
    /// The slots whose cells the proofs of `proven` and `bounded` read: the
    /// counter, the bound, and each list.
    fixed: []const u32 = &.{},
    /// The slots that a `store` of the loop writes in their cells, when
    /// `fixed` has slots. Such a slot can reach the cell of a slot of
    /// `fixed` through a link (`upvar`), and the proofs know only the
    /// names. The entry block exits to tier 1 when two of them share a
    /// cell. The loop runs no script, so no link changes in it.
    stored: []const u32 = &.{},
    /// True when the loop calls a helper that tier 2 has no inline form for.
    calls: bool,
    /// True when a call of the loop can run a script (`Builder.scripts`).
    scripts: bool = false,
    /// The calls that may run inline, as `planWith` got them.
    sites: []const InlineSite = &.{},
    /// True for each instruction of the loop that a path from the head
    /// reaches.
    seen: []const bool,
    /// The memory of the plan.
    arena: std.heap.ArenaAllocator,

    pub fn deinit(p: *LoopPlan) void {
        p.arena.deinit();
        p.* = undefined;
    }

    /// The index of `slot` in `slots`.
    pub fn index(p: *const LoopPlan, slot: u32) ?usize {
        for (p.slots, 0..) |u, k| if (u.slot == slot) return k;
        return null;
    }

    /// The index of a slot of the loop in `slots`.
    pub fn slotIndex(p: *const LoopPlan, slot: u32) usize {
        return p.index(slot).?;
    }

    /// The kinds of the stack places before instruction `pc`.
    pub fn stackKinds(p: *const LoopPlan, pc: u32) []const Kind {
        return p.kinds[pc - p.head];
    }

    /// The kind of stack place `k` before instruction `pc`: `any` past
    /// the places that the plan knows.
    pub fn kindAt(p: *const LoopPlan, pc: u32, k: u32) Kind {
        const ks = p.stackKinds(pc);
        return if (k < ks.len) ks[k] else .any;
    }

    /// The kind of stack place `k` after instruction `pc`: the kind that
    /// the instruction makes. `kindAt(pc + 1, k)` is the merge of each
    /// path into `pc + 1`, so it can differ at the join of `?:`, `&&`,
    /// or `||`. `any` past the places that the plan knows.
    pub fn outKind(p: *const LoopPlan, pc: u32, k: u32) Kind {
        const ks = p.outs[pc - p.head];
        return if (k < ks.len) ks[k] else .any;
    }

    /// True when instruction `pc` is in the loop.
    pub fn contains(p: *const LoopPlan, pc: u32) bool {
        return pc >= p.head and pc <= p.back;
    }

    /// True when the instruction after `pc` is `op`, in the loop, and no
    /// jump of the loop goes to it (`targets`, from `head`).
    pub fn nextIs(p: *const LoopPlan, code: *const vm.Code, targets: []const bool, pc: u32, op: vm.Op) bool {
        const nx = pc + 1;
        if (nx > p.back or targets[nx - p.head]) return false;
        return code.ins[nx].op == op;
    }

    /// True when instruction `pc` calls no helper (`noCall`).
    pub fn noCallAt(p: *const LoopPlan, code: *const vm.Code, pc: u32) bool {
        const k = pc - p.head;
        return noCall(code.ins[pc], p.kinds[k], p.slot_kinds[k], p);
    }
};

/// True for an instruction that uses one compute unit in tier 2:
/// `step`, `guard`, and `guard_n`. Tier 2 runs `guard_n` as its first
/// check alone; the other checks of the run follow it, and tier 2 counts
/// each one.
pub fn isCheck(op: vm.Op) bool {
    return op == .guard or op == .guard_n or op == .step;
}

/// The second successor of an instruction, or null.
pub fn targetOf(i: vm.Ins) ?u32 {
    return switch (i.op) {
        .jump, .jump_false, .jump_true, .guard => i.a,
        .guard_n => if (i.x == 1) i.a else null,
        .jf_vv, .jf_vi => i.c,
        .foreach_next, .foreach_next_lists, .str_eq_jump => i.b,
        else => null,
    };
}

fn falls(op: vm.Op) bool {
    return op != .jump and op != .ret;
}

/// The last address before the cold blocks: a cold block is after the
/// last `ret`, and its jump back is no loop.
fn mainEnd(code: *const vm.Code) usize {
    var end: usize = code.ins.len;
    while (end > 0 and code.ins[end - 1].op != .ret) end -= 1;
    return end;
}

/// The last address of the main code with a backward jump to `head`.
pub fn backOf(code: *const vm.Code, head: u32) ?u32 {
    var back: ?u32 = null;
    for (code.ins[0..mainEnd(code)], 0..) |i, pc| {
        if (pc < head) continue;
        if (targetOf(i)) |t| if (t == head) {
            back = @intCast(pc);
        };
    }
    return back;
}

/// The slots that an instruction reads and writes.
fn slotsOf(code: *const vm.Code, i: vm.Ins, out: *std.ArrayList(u32), a: Allocator) Allocator.Error!void {
    switch (i.op) {
        .load, .store, .store_pop, .incr, .incr_drop, .incr_value, .lappend, .lappend_items, .append, .lset, .lset_drop, .lsplice, .lsplice_drop, .list_shimmer, .dict_update, .dict_update_drop, .store_elem => try out.append(a, i.a),
        .bin_vv, .jf_vv => {
            try out.append(a, i.a);
            try out.append(a, i.b);
        },
        .bin_vi, .jf_vi => try out.append(a, i.a),
        .foreach_next, .lassign, .lassign_drop => for (code.tables[i.a]) |s| try out.append(a, s),
        .lindex_slots => for (code.tables[i.a]) |s| {
            if (s & vm.lit_bit == 0) try out.append(a, s);
        },
        .foreach_next_lists => {
            // The count of lists, then the count and the slots of each.
            const t = code.tables[i.a];
            var at: usize = 1;
            for (0..t[0]) |_| {
                for (t[at + 1 ..][0..t[at]]) |s| try out.append(a, s);
                at += 1 + t[at];
            }
        },
        else => {},
    }
}

fn isCompare(op: expr.BinOp) bool {
    return switch (op) {
        .lt, .le, .gt, .ge, .eq, .ne => true,
        else => false,
    };
}

/// The kind of the result of the built-in function `f` of `expr` on
/// arguments of the kinds `args`, or null when tier 2 calls the helper:
/// `sqrt` and `double` of a number give a double, `abs` keeps the kind,
/// and `min` and `max` of two integers give an integer. The other cases
/// (a double in `min` or `max`, with the rules of Tcl for -0.0 and NaN,
/// and each other function) stay in the helper.
pub fn mathKind(f: expr.Func, args: []const Kind) ?Kind {
    for (args) |k| if (k == .any) return null;
    return switch (f) {
        .sqrt, .double => if (args.len == 1) .double else null,
        .abs => if (args.len == 1) args[0] else null,
        .min, .max => if (args.len == 2 and args[0] == .int and args[1] == .int) .int else null,
        else => null,
    };
}

/// True when the inline form of `mathfunc` can leave the loop: `sqrt`
/// of a negative value, and `abs` of the least integer.
pub fn mathExits(f: expr.Func, args: []const Kind) bool {
    return f == .sqrt or (f == .abs and args.len == 1 and args[0] == .int);
}

/// The kind of `x op y`, or null when the operation is a helper call.
pub fn binKind(op: expr.BinOp, x: Kind, y: Kind) ?Kind {
    if (x == .any or y == .any) return null;
    if (isCompare(op)) return .int;
    return switch (op) {
        .add, .sub, .mul, .div => if (x == .int and y == .int) .int else .double,
        .mod => if (x == .int and y == .int) .int else null,
        .bitand, .bitor, .bitxor => if (x == .int and y == .int) .int else null,
        else => null,
    };
}

/// `&`, `|`, and `^`: on two integers, no overflow and no exit.
pub fn isBit(op: expr.BinOp) bool {
    return op == .bitand or op == .bitor or op == .bitxor;
}

const Builder = struct {
    a: Allocator,
    code: *const vm.Code,
    info: *const verify.Info,
    head: u32,
    back: u32,
    slots: []SlotUse,
    kinds: [][]Kind,
    slot_kinds: [][]Kind,
    outs: [][]Kind,
    /// True for each instruction that a path reaches.
    seen: []bool,
    calls: bool = false,
    /// True when the loop calls a helper that can run a script or write a
    /// cell that the loop reads in a register (#2450): a call of
    /// `runsNoScript`, of `list_shimmer`, or of `incr_value` on an integer
    /// slot is not one.
    scripts: bool = false,
    results: ?[]const Kind = null,
    sites: []const InlineSite = &.{},
    /// For the head of each inner loop: the stack places, then the slots,
    /// that a jump back to it gives another kind, so they have the kind
    /// `any` there (#2448).
    wide: []?[]bool = &.{},

    fn slotIndex(b: *const Builder, slot: u32) usize {
        for (b.slots, 0..) |u, k| if (u.slot == slot) return k;
        unreachable;
    }

    /// Merges a state into the state before instruction `pc` of the loop.
    fn merge(b: *Builder, pc: u32, stack: []const Kind, slots: []const Kind) Allocator.Error!void {
        const k = pc - b.head;
        if (!b.seen[k]) {
            b.seen[k] = true;
            b.kinds[k] = try b.a.dupe(Kind, stack);
            b.slot_kinds[k] = try b.a.dupe(Kind, slots);
        } else {
            for (b.kinds[k], stack) |*x, y| if (x.* != y) {
                x.* = .any;
            };
            for (b.slot_kinds[k], slots) |*x, y| if (x.* != y) {
                x.* = .any;
            };
        }
        if (b.wide.len > 0) if (b.wide[k]) |w| {
            const ns = b.kinds[k].len;
            for (w, 0..) |any, j| if (any) {
                if (j < ns) b.kinds[k][j] = .any else b.slot_kinds[k][j - ns] = .any;
            };
        };
    }

    /// A jump back from `pc` to the head `t` of an inner loop: each place
    /// or slot whose kind differs from the kind at `t` gets the kind
    /// `any` at `t`. True when a mark is new, and the pass runs again;
    /// null when the head has another depth, and the loop stays in tier 1.
    fn widen(b: *Builder, t: u32, stack: []const Kind, slots: []const Kind) Allocator.Error!?bool {
        const k = t - b.head;
        if (!b.seen[k] or b.kinds[k].len != stack.len) return null;
        const w = b.wide[k] orelse blk: {
            const w = try b.a.alloc(bool, stack.len + slots.len);
            @memset(w, false);
            b.wide[k] = w;
            break :blk w;
        };
        var new = false;
        for (b.kinds[k], stack, 0..) |x, y, j| if (x != y and x != .any) {
            w[j] = true;
            new = true;
        };
        for (b.slot_kinds[k], slots, 0..) |x, y, j| if (x != y and x != .any) {
            w[stack.len + j] = true;
            new = true;
        };
        return new;
    }

    /// The forward pass, again while a jump back to an inner head gives a
    /// kind that the head does not have. Returns the slot kinds at the
    /// backward jump.
    fn run(b: *Builder) Allocator.Error!?[]Kind {
        // Each pass marks a place or a slot, so a pass for each of them
        // is enough.
        var left: usize = 64;
        while (left > 0) : (left -= 1) {
            var again = false;
            const r = try b.pass(&again);
            if (!again) return r;
        }
        return null;
    }

    fn pass(b: *Builder, again: *bool) Allocator.Error!?[]Kind {
        const code = b.code;
        const n = b.back - b.head + 1;
        @memset(b.seen, false);
        // An instruction that no path from the head reaches keeps empty
        // kinds, so no backend reads undefined memory.
        @memset(b.kinds, &.{});
        @memset(b.slot_kinds, &.{});
        @memset(b.outs, &.{});
        const entry = try b.a.alloc(Kind, b.slots.len);
        for (b.slots, entry) |u, *e| e.* = u.entry;
        try b.merge(b.head, &.{}, entry);
        // The stack depth at the head of a loop is not zero for a loop
        // inside an expression. The places below the loop keep `any`.
        const base = b.info.depth[b.head];
        b.kinds[0] = try b.a.alloc(Kind, base);
        @memset(b.kinds[0], .any);
        var at_back: ?[]Kind = null;
        for (0..n) |k| {
            const pc: u32 = @intCast(b.head + k);
            if (!b.seen[k]) continue;
            const i = code.ins[pc];
            // An instruction that pops or replaces a place below the
            // depth of the head reads a value of the frame that entered
            // the loop. The backends keep no such place. The bytecode
            // compiler makes no such loop, so only a changed Code has
            // one. `foreach_next` keeps its list and index.
            const ef = verify.effectAt(code, pc) orelse return null;
            if (!ef.keeps and b.info.depth[pc] < base + ef.need) return null;
            var stack: std.ArrayList(Kind) = .empty;
            try stack.appendSlice(b.a, b.kinds[k]);
            const slots = try b.a.dupe(Kind, b.slot_kinds[k]);
            const before = b.calls;
            b.calls = false;
            const ok = try b.step(pc, i, &stack, slots);
            if (b.calls and !runsNoScript(i) and i.op != .list_shimmer and i.op != .incr_value) b.scripts = true;
            b.calls = b.calls or before;
            if (!ok) return null;
            b.outs[k] = try b.a.dupe(Kind, stack.items);
            if (pc == b.back) {
                at_back = slots;
                continue;
            }
            if (falls(i.op) and pc + 1 <= b.back) try b.merge(pc + 1, stack.items, slots);
            if (targetOf(i)) |t| {
                if (t > pc and t <= b.back) {
                    try b.merge(t, try b.after(i, stack.items), slots);
                } else if (t <= pc and t != b.head) {
                    // A jump back to the head of an inner loop.
                    if (t <= b.head or b.wide.len == 0 or !isInnerHead(b, t)) return null;
                    const new = (try b.widen(t, try b.after(i, stack.items), slots)) orelse return null;
                    if (new) again.* = true;
                }
            }
        }
        return at_back;
    }

    /// The stack of the second successor. `foreach_next` and
    /// `str_eq_jump` keep their places, and the conditional jumps pop the
    /// condition before both successors.
    fn after(b: *Builder, i: vm.Ins, stack: []const Kind) Allocator.Error![]const Kind {
        _ = b;
        _ = i;
        return stack;
    }

    fn pop(stack: *std.ArrayList(Kind), n: usize) void {
        stack.items.len -= n;
    }

    /// Applies one instruction. False when the loop is not eligible.
    fn step(b: *Builder, pc: u32, i: vm.Ins, stack: *std.ArrayList(Kind), slots: []Kind) Allocator.Error!bool {
        const code = b.code;
        const a = b.a;
        const top = stack.items.len;
        switch (i.op) {
            .foreach_init, .foreach_init_lists => return false,
            // A `ret` exits to tier 1 before it runs: the loop ends there.
            .ret => {},
            .guard, .guard_n, .step, .jump => {},
            .invoke => if (inlineOf(i, stack.items, b.sites) != null) {
                // An inline call gives an integer: each operation of the
                // body gives one.
                pop(stack, i.b - 1);
                stack.items[top - i.b] = .int;
            } else {
                b.calls = true;
                pop(stack, i.b - 1);
                stack.items[top - i.b] = .any;
            },
            .jump_false, .jump_true => pop(stack, 1),
            .jf_vv, .jf_vi => {},
            .to_bool => stack.items[top - 1] = .int,
            .push => try stack.append(a, switch (code.lits[i.a]) {
                .int => .int,
                .double => .double,
                else => .any,
            }),
            .push_empty => try stack.append(a, .any),
            .pop => pop(stack, 1),
            .load => try stack.append(a, slots[b.slotIndex(i.a)]),
            .store => slots[b.slotIndex(i.a)] = stack.items[top - 1],
            .store_pop => {
                slots[b.slotIndex(i.a)] = stack.items[top - 1];
                pop(stack, 1);
            },
            .incr, .incr_drop => {
                const s = &slots[b.slotIndex(i.a)];
                if (s.* != .int) {
                    s.* = .any;
                    b.calls = true;
                }
                if (i.op == .incr) try stack.append(a, s.*);
            },
            .incr_value => {
                // With an integer slot and a value of the kind `any`, the
                // helper leaves an integer in the slot or a value that the
                // check after the call finds. The sum stays `any`.
                const s = &slots[b.slotIndex(i.a)];
                if (s.* != .int) {
                    s.* = .any;
                    b.calls = true;
                    b.scripts = true;
                    stack.items[top - 1] = .any;
                } else if (stack.items[top - 1] != .int) {
                    b.calls = true;
                } else stack.items[top - 1] = .int;
            },
            .bin_vv, .bin_vi => {
                const x = slots[b.slotIndex(i.a)];
                const y = if (i.op == .bin_vv) slots[b.slotIndex(i.b)] else .int;
                const k = binKind(@fromBackingInt(@intCast(i.x)), x, y) orelse blk: {
                    b.calls = true;
                    break :blk .any;
                };
                try stack.append(a, k);
            },
            .binary => {
                const k = binKind(@fromBackingInt(@intCast(i.x)), stack.items[top - 2], stack.items[top - 1]) orelse blk: {
                    b.calls = true;
                    break :blk .any;
                };
                pop(stack, 1);
                stack.items[top - 2] = k;
            },
            .mathfunc => {
                const n = i.a;
                const k = mathKind(@fromBackingInt(@intCast(i.x)), stack.items[top - n .. top]) orelse blk: {
                    b.calls = true;
                    break :blk .any;
                };
                pop(stack, n - 1);
                stack.items[top - n] = k;
            },
            else => {
                // A helper call. Its result has the kind `any`, and a
                // script that it runs can change each slot. The slots
                // that the helper writes get `any`.
                b.calls = true;
                switch (i.op) {
                    .lappend, .lappend_items, .append, .lset, .lset_drop, .lsplice, .lsplice_drop, .list_shimmer, .dict_update, .dict_update_drop, .store_elem => slots[b.slotIndex(i.a)] = .any,
                    .lassign, .lassign_drop => for (code.tables[i.a]) |s| {
                        slots[b.slotIndex(s)] = .any;
                    },
                    else => {},
                }
                const e = verify.effectAt(code, pc) orelse return false;
                pop(stack, e.need);
                if (e.keeps) {
                    try stack.appendNTimes(a, .any, e.need);
                    for (stack.items[top - e.need ..]) |*x| x.* = .any;
                } else try stack.appendNTimes(a, .any, e.push);
                if (i.op == .access and i.x == 0) stack.items[stack.items.len - 1] = .int;
                if (i.op == .lindex_slots) if (b.results) |r| {
                    stack.items[stack.items.len - 1] = r[pc - b.head];
                };
            },
        }
        return true;
    }
};

/// Makes the plan of the loop at `head`, or null when the loop is not
/// eligible. `entry` gives the kind of each slot of the code now.
pub fn plan(a: Allocator, code: *const vm.Code, info: *const verify.Info, head: u32, entry: []const Kind) Allocator.Error!?LoopPlan {
    return planWith(a, code, info, head, entry, null);
}

/// `plan` with a kind for the result of each `lindex_slots` of the loop,
/// by its offset from `head`: the kind of the item that it reads now.
/// The code checks the tag of the result after the call, and exits on
/// another kind.
pub fn planWith(a: Allocator, code: *const vm.Code, info: *const verify.Info, head: u32, entry: []const Kind, results: ?[]const Kind) Allocator.Error!?LoopPlan {
    return planInline(a, code, info, head, entry, results, &.{});
}

/// `planWith` with the calls of `sites`, which run inline when their
/// arguments are integers.
pub fn planInline(a: Allocator, code: *const vm.Code, info: *const verify.Info, head: u32, entry: []const Kind, results: ?[]const Kind, sites: []const InlineSite) Allocator.Error!?LoopPlan {
    const back = backOf(code, head) orelse return null;
    // The code of a loop ends at its jump back, with no fall through. A
    // conditional jump back, as in a changed Code, stays in tier 1.
    if (code.ins[back].op != .jump) return null;
    var arena = std.heap.ArenaAllocator.init(a);
    errdefer arena.deinit();
    const ar = arena.allocator();
    // The slots of the loop.
    var list: std.ArrayList(SlotUse) = .empty;
    var tmp: std.ArrayList(u32) = .empty;
    for (code.ins[head .. back + 1], head..) |i, pc| {
        // The verifier checks the operands of an instruction that a path
        // reaches. Another instruction can have a table index out of
        // range, and no path runs it.
        if (!info.reachable[pc]) continue;
        tmp.clearRetainingCapacity();
        try slotsOf(code, i, &tmp, ar);
        for (tmp.items, 0..) |s, k| {
            const at = for (list.items, 0..) |u, j| {
                if (u.slot == s) break j;
            } else blk: {
                try list.append(ar, .{ .slot = s, .entry = if (s < entry.len) entry[s] else .any });
                break :blk list.items.len - 1;
            };
            const u = &list.items[at];
            u.uses += 1;
            const is_write = switch (i.op) {
                .store, .store_pop, .incr, .incr_drop, .incr_value, .lappend, .lappend_items, .append, .lset, .lset_drop, .lsplice, .lsplice_drop, .list_shimmer, .dict_update, .dict_update_drop, .store_elem, .foreach_next, .foreach_next_lists, .lassign, .lassign_drop => k == 0 or i.op == .foreach_next or i.op == .foreach_next_lists or i.op == .lassign or i.op == .lassign_drop,
                else => false,
            };
            if (is_write) u.written = true else u.read = true;
        }
    }
    const n = back - head + 1;
    var b: Builder = .{
        .a = ar,
        .code = code,
        .info = info,
        .head = head,
        .back = back,
        .slots = list.items,
        .kinds = try ar.alloc([]Kind, n),
        .slot_kinds = try ar.alloc([]Kind, n),
        .outs = try ar.alloc([]Kind, n),
        .seen = try ar.alloc(bool, n),
        .results = results,
        .sites = sites,
        .wide = try ar.alloc(?[]bool, n),
    };
    @memset(b.wide, null);
    var tries: u32 = 0;
    while (true) : (tries += 1) {
        b.calls = false;
        b.scripts = false;
        const at_back = (try b.run()) orelse {
            arena.deinit();
            return null;
        };
        var same = true;
        for (b.slots, at_back) |*u, k| if (u.entry != k) {
            same = false;
            u.entry = .any;
        };
        if (same) break;
        if (tries == 1) {
            arena.deinit();
            return null;
        }
    }
    // The parts and the exits.
    var parts: std.ArrayList(Part) = .empty;
    var exits: std.ArrayList(u32) = .empty;
    const proven = provenIncr(code, &b, head, back);
    const bounded = try boundedAccesses(ar, code, &b, head, back, proven);
    var fixed: std.ArrayList(u32) = .empty;
    var stored: std.ArrayList(u32) = .empty;
    if (proven != null) {
        const h = code.ins[head];
        try fixed.append(ar, h.a);
        if (h.op == .jf_vv) try fixed.append(ar, h.b);
        for (bounded) |x| if (std.mem.indexOfScalar(u32, fixed.items, x.list) == null) try fixed.append(ar, x.list);
        for (code.ins[head .. back + 1], 0..) |i, k| {
            if (!b.seen[k] or (i.op != .store and i.op != .store_pop)) continue;
            if (b.slots[b.slotIndex(i.a)].entry != .any) continue;
            if (std.mem.indexOfScalar(u32, stored.items, i.a) == null) try stored.append(ar, i.a);
        }
    }
    const starts = try ar.alloc(bool, n);
    @memset(starts, false);
    starts[0] = true;
    var helped = false;
    for (0..n) |k| {
        const pc: u32 = @intCast(head + k);
        const i = code.ins[pc];
        // A guard never jumps in tier 2: the epoch changes only in a
        // call, and the entry and each call check it.
        if (targetOf(i)) |t| if (i.op != .guard and i.op != .guard_n) {
            if (t > head and t <= back) starts[t - head] = true;
            if (k + 1 < n) starts[k + 1] = true;
        };
        if (b.seen[k] and !noCall(i, b.kinds[k], b.slot_kinds[k], &b)) {
            helped = true;
            if (k + 1 < n) starts[k + 1] = true;
        }
    }
    var first: u32 = head;
    var steps: u32 = 0;
    for (0..n) |k| {
        const pc: u32 = @intCast(head + k);
        if (k > 0 and starts[k]) {
            try parts.append(ar, .{ .first = first, .last = pc - 1, .steps = steps });
            first = pc;
            steps = 0;
        }
        const i = code.ins[pc];
        // A part that no path from the head reaches has no step check.
        // Its instructions have no kinds, and the verifier gives no
        // depth to an instruction that no path from address 0 reaches.
        if (b.seen[k]) steps += stepsOf(i, b.kinds[k], sites);
        if (b.seen[k] and exitsAt(i, b.kinds[k], b.slot_kinds[k], &b) and pc != proven) try exits.append(ar, pc);
    }
    try parts.append(ar, .{ .first = first, .last = back, .steps = steps });
    return .{
        .head = head,
        .back = back,
        .slots = b.slots,
        .kinds = b.kinds,
        .slot_kinds = b.slot_kinds,
        .outs = b.outs,
        .parts = parts.items,
        .exits = exits.items,
        .proven = proven,
        .bounded = bounded,
        .untraced = helped and proven != null,
        .fixed = fixed.items,
        .stored = stored.items,
        .calls = b.calls,
        .scripts = b.scripts,
        .sites = try ar.dupe(InlineSite, sites),
        .seen = b.seen,
        .arena = arena,
    };
}

/// True for an operator that tier 2 runs inline on two operands of
/// the kinds `x` and `y`: `+`, `-`, `*`, and the compares on integers
/// and doubles, `/` on both, and `%` on integers.
pub fn inlineOp(op: expr.BinOp, x: Kind, y: Kind) bool {
    if (x == .any or y == .any) return false;
    if (isCompare(op)) return true;
    return switch (op) {
        .add, .sub, .mul, .div => true,
        .mod, .bitand, .bitor, .bitxor => x == .int and y == .int,
        else => false,
    };
}

/// True when tier 2 runs the instruction with no helper call on any
/// path. Each other instruction ends its part, because a helper counts
/// its own steps and a script that it runs can use the compute limit.
pub fn noCall(i: vm.Ins, stack: []const Kind, slots: []const Kind, b: anytype) bool {
    const top = stack.len;
    return switch (i.op) {
        .invoke => inlineOf(i, stack, b.sites) != null,
        .guard, .guard_n, .step, .jump, .pop, .push, .push_empty => true,
        .load => slots[b.slotIndex(i.a)] != .any,
        .store, .store_pop => slots[b.slotIndex(i.a)] != .any and stack[top - 1] == slots[b.slotIndex(i.a)],
        .jump_false, .jump_true, .to_bool => stack[top - 1] == .int,
        .jf_vv => inlineOp(@fromBackingInt(@intCast(i.x)), slots[b.slotIndex(i.a)], slots[b.slotIndex(i.b)]),
        .jf_vi => inlineOp(@fromBackingInt(@intCast(i.x)), slots[b.slotIndex(i.a)], .int),
        .incr, .incr_drop => slots[b.slotIndex(i.a)] == .int,
        .incr_value => slots[b.slotIndex(i.a)] == .int and stack[top - 1] == .int,
        .bin_vv => inlineOp(@fromBackingInt(@intCast(i.x)), slots[b.slotIndex(i.a)], slots[b.slotIndex(i.b)]),
        .bin_vi => inlineOp(@fromBackingInt(@intCast(i.x)), slots[b.slotIndex(i.a)], .int),
        .binary => inlineOp(@fromBackingInt(@intCast(i.x)), stack[top - 2], stack[top - 1]),
        .mathfunc => mathKind(@fromBackingInt(@intCast(i.x)), stack[top - i.a .. top]) != null,
        else => false,
    };
}

/// The address of the `incr` of the counter of a loop such as
/// `for {set i 0} {$i < $n} {incr i}` whose add cannot overflow, else
/// null (#2450). The head of the loop jumps out unless `i < n`, with `i`
/// and `n` integers, so `i` is at most the largest integer less 1 there.
/// The `incr i` by 1 is the only instruction of the loop that writes `i`,
/// and the loop has no inner loop and no call of a helper that can write
/// a cell, so `i` at the `incr` is the `i` of the head, and `i + 1` fits.
fn provenIncr(code: *const vm.Code, b: *const Builder, head: u32, back: u32) ?u32 {
    if (b.scripts) return null;
    const h = code.ins[head];
    const op: expr.BinOp = switch (h.op) {
        .jf_vv, .jf_vi => @fromBackingInt(@intCast(h.x)),
        else => return null,
    };
    // The counter: `i < n` or `n > i`.
    const counter = switch (op) {
        .lt => h.a,
        .gt => if (h.op == .jf_vv) h.b else return null,
        else => return null,
    };
    const at_head = b.slot_kinds[0];
    if (at_head[b.slotIndex(h.a)] != .int) return null;
    if (h.op == .jf_vv and at_head[b.slotIndex(h.b)] != .int) return null;
    var found: ?u32 = null;
    for (code.ins[head .. back + 1], head..) |i, pc| {
        if (!b.seen[pc - head]) continue;
        if (!writes(code, i, counter)) continue;
        if (found != null) return null;
        if (i.op != .incr and i.op != .incr_drop) return null;
        if (@as(i32, @bitCast(i.b)) != 1) return null;
        if (b.slot_kinds[pc - head][b.slotIndex(counter)] != .int) return null;
        found = @intCast(pc);
    }
    return found;
}

/// The `lindex $list $i` of a loop with a proven counter whose index is in
/// range (#2450). The head gives `i < n` on each pass, the entry block
/// checks `0 <= i` and `n <= llength $list`, and `i` has the value of the
/// head before the `incr`. So the index is in range when `n` and the list
/// are not written in the loop, and the instructions before the `access`
/// are the loads of the list and of `i`, with no jump to them. The loop
/// calls no helper (`provenIncr`), so no script runs in it.
fn boundedAccesses(ar: Allocator, code: *const vm.Code, b: *const Builder, head: u32, back: u32, proven: ?u32) Allocator.Error![]const Bound {
    const incr = proven orelse return &.{};
    const h = code.ins[head];
    const op: expr.BinOp = @fromBackingInt(@intCast(h.x));
    var counter: u32 = undefined;
    var bound: u32 = undefined;
    var lit = false;
    if (h.op == .jf_vi) {
        if (op != .lt or h.b >= code.lits.len or code.lits[h.b] != .int) return &.{};
        counter = h.a;
        bound = h.b;
        lit = true;
    } else {
        counter = if (op == .lt) h.a else h.b;
        bound = if (op == .lt) h.b else h.a;
    }
    if (!lit and counter == bound) return &.{};
    const n = back - head + 1;
    const targets = try ar.alloc(bool, n);
    @memset(targets, false);
    for (code.ins[head .. back + 1], 0..) |i, k| {
        if (!b.seen[k]) continue;
        if (targetOf(i)) |t| if (t >= head and t <= back) {
            targets[t - head] = true;
        };
    }
    var out: std.ArrayList(Bound) = .empty;
    var pc = head + 2;
    while (pc < incr) : (pc += 1) {
        const k = pc - head;
        const i = code.ins[pc];
        if (i.op != .access or i.x != @backingInt(vm.Access.lindex) or !b.seen[k]) continue;
        const lo = code.ins[pc - 2];
        const hi = code.ins[pc - 1];
        if (lo.op != .load or hi.op != .load or hi.x != 0 or hi.a != counter) continue;
        if (targets[k] or targets[k - 1] or !b.seen[k - 1] or !b.seen[k - 2]) continue;
        if (lo.a == counter or (!lit and lo.a == bound)) continue;
        if (b.slot_kinds[k][b.slotIndex(counter)] != .int) continue;
        if (writtenIn(code, b, head, back, lo.a, true)) continue;
        if (!lit and writtenIn(code, b, head, back, bound, false)) continue;
        try out.append(ar, .{ .pc = pc, .list = lo.a, .counter = counter, .bound = bound, .lit = lit });
    }
    return out.items;
}

/// True when an instruction of the loop can write `slot`. With `list`, a
/// `list_shimmer` of the slot does not count: the entry block checks that
/// the cell holds a list, and the instruction changes only text.
fn writtenIn(code: *const vm.Code, b: *const Builder, head: u32, back: u32, slot: u32, list: bool) bool {
    for (code.ins[head .. back + 1], head..) |i, pc| {
        if (list and i.op == .list_shimmer) continue;
        if (b.seen[pc - head] and writes(code, i, slot)) return true;
    }
    return false;
}

/// True when instruction `i` can write slot `slot`: each instruction of
/// `slotsOf` but the ones that only read.
fn writes(code: *const vm.Code, i: vm.Ins, slot: u32) bool {
    switch (i.op) {
        .load, .bin_vv, .jf_vv, .bin_vi, .jf_vi, .lindex_slots => return false,
        else => {},
    }
    var buf: [64]u32 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(std.mem.sliceAsBytes(&buf));
    var out: std.ArrayList(u32) = .empty;
    // A table too long for the buffer counts as a write.
    slotsOf(code, i, &out, fba.allocator()) catch return true;
    return std.mem.indexOfScalar(u32, out.items, slot) != null;
}

/// True when an inline form of the instruction has a guard that can
/// fail: an overflow of `+`, `-`, `*`, or `incr` on integers, and a NaN
/// result of an operation on doubles.
fn exitsAt(i: vm.Ins, stack: []const Kind, slots: []const Kind, b: *const Builder) bool {
    if (!noCall(i, stack, slots, b)) return false;
    return switch (i.op) {
        .incr, .incr_drop, .incr_value, .invoke => true,
        .bin_vv, .bin_vi, .binary => blk: {
            const op: expr.BinOp = @fromBackingInt(@intCast(i.x));
            break :blk !isCompare(op) and !isBit(op);
        },
        .mathfunc => mathExits(@fromBackingInt(@intCast(i.x)), stack[stack.len - i.a ..]),
        else => false,
    };
}

/// The helpers that run no script and read or write no cell. After a
/// call of one of them, tier 2 loads its registers again with no check
/// of the epoch and of the tags of the cells. Each entry reads only
/// values of the stack. A value can change its form in place, and a
/// helper can allocate, so the memory check after the call stays.
pub fn runsNoScript(i: vm.Ins) bool {
    return switch (i.op) {
        // `llength`, `lindex` with one or more indexes, `string length`,
        // and `string index` of a value: a parse of the value, with no
        // command and no variable.
        .access, .lindex_multi => true,
        // The string of the joined values.
        .concat => true,
        // A built-in function of `expr`: math on values, no command.
        .mathfunc => true,
        // An operator of `expr` on two values or one value. `expr`
        // functions are nodes, so no operator calls a command.
        .binary, .unary => true,
        // The number form of a string.
        .number_form => true,
        // The truth value of a string, and a jump on it.
        .to_bool, .jump_false, .jump_true => true,
        else => false,
    };
}

/// True when `t` is the head of a loop inside the loop of `b` (#2448).
fn isInnerHead(b: *const Builder, t: u32) bool {
    for (b.info.loop_heads) |h| if (h == t and h > b.head and h <= b.back) return true;
    return false;
}
