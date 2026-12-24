//! The templates of tier 1 for x86-64.
//!
//! The function of a `Code` has one fixed prologue: it saves `rbp` and
//! the five pinned registers, stores the context pointer at
//! `[rbp - 48]`, loads the pinned registers from the context, and jumps
//! to the target address of the context. The stack pointer is then
//! 16-byte aligned for each call, and the frame is 64 bytes with the
//! return address. One epilogue restores the registers and returns
//! `eax`.
//!
//! Each reachable instruction gets its code in the order of the
//! bytecode, so an instruction falls through to the next one. Its code
//! calls its helper with the context, its address, and its static stack
//! depth. A result above 1 is an error: a stub after the last
//! instruction writes the address and the depth to the context and
//! returns status 1. An instruction with two successors jumps to its
//! target on result 1. An unreachable instruction has no code.
//!
//! No value of a script is an immediate operand. The immediates are
//! bytecode addresses, stack depths, helper numbers, and field offsets,
//! and the verifier bounds each one.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const marks = @import("marks.zig");
const vm = @import("../vm.zig");
const x64 = @import("x64.zig");
const abi = @import("abi.zig");
const verify = @import("verify.zig");
const helpers = @import("helpers.zig");
const layout = @import("layout.zig");
const jit = @import("../jit.zig");
const expr = @import("../expr.zig");
const options = @import("build_options");
const bbv = @import("ctx.zig");
const Ctx = bbv.Ctx;

const Allocator = std.mem.Allocator;
const Asm = x64.Asm;
const Label = x64.Label;
const Mem = x64.Mem;
const Helper = helpers.Helper;

pub const Error = Allocator.Error || error{ Range, UnboundLabel, Layout };

const Reg = x64.Reg;
const Cond = x64.Cond;

/// A piece of code after the last instruction, out of the hot path.
const Cold = union(enum) {
    /// The cell in `cell` is not a plain value. A link goes to its target
    /// and back to `check`. Each other tag goes to `slow`.
    link: struct { at: Label, cell: Reg, check: Label, slow: Label },
    /// The slow path of instruction `pc`: a call of its helper, then a
    /// jump to the next instruction, or to `target` on result 1.
    slow: struct { at: Label, pc: u32, h: Helper, target: ?u32 },
    /// The memory check of a step failed after the decrement: restore
    /// the count, then the slow path.
    restore: struct { at: Label, slow: Label, by: u32 = 1 },
    /// The epoch changed: `vm.guardJumps` decides, then the step.
    recheck: struct { at: Label, pc: u32, cold: u32, back: Label },
    /// The counter of a loop head reached zero: `tier_up` gives the
    /// address of the tier 2 code of the loop, or zero.
    tier_up: struct { at: Label, pc: u32, back: Label },
    /// An operand of the arithmetic `binary` at `pc` is no integer: the
    /// operator on doubles, or `slow` (`Emitter.dblBinary`). `back` is
    /// the units of a checked run that the code after `pc` spends again.
    dbl: struct { at: Label, pc: u32, slow: Label, back: u32 },
};

/// The status values of a function.
pub const status_done = 0;
pub const status_error = 1;
pub const status_exit = 2;

/// The entry offset of an instruction with no code.
pub const no_entry = std.math.maxInt(u32);

const ctx_pc: i32 = @offsetOf(jit.EnterCtx, "pc");
const ctx_sp: i32 = @offsetOf(jit.EnterCtx, "sp");

fn ctxField(comptime name: []const u8) Mem {
    return .{ .base = abi.arg0, .disp = @offsetOf(jit.EnterCtx, name) };
}

// The helpers of tier 1 and tier 2 (`tier2_x64.zig`) that need the
// layout or the ABI and no state of an emitter.

/// Copies a Value from `src + src_off` to `dst + dst_off`, with `rcx`
/// as the one scratch register.
pub fn copyValue(s: *Asm, l: *const layout.Layout, dst: Reg, dst_off: i64, src: Reg, src_off: i64) Error!void {
    try s.movRM(.rcx, try x64.at(src, src_off));
    try s.movMR(try x64.at(dst, dst_off), .rcx);
    try s.movRM(.rcx, try x64.at(src, src_off + 8));
    try s.movMR(try x64.at(dst, dst_off + 8), .rcx);
    try s.movzxRM8(.rcx, try x64.at(src, src_off + l.value_tag));
    try s.movMR8(try x64.at(dst, dst_off + l.value_tag), .rcx);
}

/// `dst = src * value_size`. `dst` and `src` differ.
pub fn scaleBy(s: *Asm, l: *const layout.Layout, dst: Reg, src: Reg) Error!void {
    // One `imul` by the size of a value, a constant of the layout, in
    // place of a chain of adds (the rule `scale-value` of
    // `tools/jit/rules/x64.rules`). Each caller writes the flags before
    // it reads them.
    try s.imulRRI(dst, src, @intCast(l.value_size));
}

/// The fast path of `/` and `%` of `rax` by `rcx`, after the checks of a
/// divisor of 0 and -1: with both in [0, 2^32), the 32-bit `div` gives
/// the quotient in rax and the remainder in rdx, with no sign fix, and
/// the code jumps to `done`. Else it goes on to the 64-bit `idiv` after
/// it. It writes rdx and the flags (the rules `tier1-div-fast` and
/// `tier1-mod-fast` of `tools/jit/rules/x64.rules`).
pub fn divFast(s: *Asm, done: Label) Error!void {
    const big = try s.newLabel();
    try s.movRR32(.rdx, .rax);
    try s.aluRR(.cmp, .rdx, .rax);
    try s.jcc(.ne, big);
    try s.movRR32(.rdx, .rcx);
    try s.aluRR(.cmp, .rdx, .rcx);
    try s.jcc(.ne, big);
    try s.movRI32(.rdx, 0);
    try s.divR32(.rcx);
    try s.jmp(done);
    s.bind(big);
}

/// The literal integer of `bin_vi` and `jf_vi` into `dst`. The
/// verifier proved that the literal is an integer.
pub fn loadLitInt(s: *Asm, l: *const layout.Layout, index: u32, dst: Reg) Error!void {
    try s.movRM(dst, .{ .base = abi.code, .disp = @intCast(l.code_lits) });
    try s.movRM(dst, try x64.at(dst, @as(i64, index) * l.value_size + l.value_payload));
}

/// The counts of the versions of all compiles of the process, for
/// `--jit-stats` and the tests: the tag checks that the templates left
/// out for a fact of a context, the checks that they kept, and the
/// versions.
pub var bbv_stats: struct { removed: u64 = 0, kept: u64 = 0, versions: u64 = 0, capped: u64 = 0 } = .{};

/// A version of instruction `pc` for the facts `ctx`.
const Version = struct { pc: u32, ctx: Ctx, label: Label, next: u32 };
const no_version = std.math.maxInt(u32);

pub const Emitter = struct {
    s: *Asm,
    code: *const vm.Code,
    info: *const verify.Info,
    l: layout.Layout,
    /// The label of each instruction.
    labels: []Label,
    /// The error stub of each instruction, made on first use.
    stubs: []?Label,
    epilogue: Label,
    a: Allocator,
    colds: std.ArrayList(Cold) = .empty,
    /// The instruction of each cold piece, for the marks of a listing.
    cold_pcs: std.ArrayList(u32) = .empty,
    /// The instruction that the main loop emits now.
    pc_now: u32 = marks.none,
    /// The slow path of each instruction, made on first use.
    slows: []?Label,
    /// True when each loop head counts its passes for tier 2.
    tier2: bool = false,
    /// The facts before the instruction that the emitter emits now, and
    /// after it (`ctx.after`).
    ctx: Ctx = .{},
    out: Ctx = .{},
    /// True while the emitter emits a version: a cell with a link or
    /// another tag leaves the version for the generic code of the
    /// instruction (or `leave` in a checked run).
    versioned: bool = false,
    leave: ?Label = null,
    /// The units of the checked run after the instruction, in the copy of
    /// `fastRun`; 0 in other code.
    back: u32 = 0,
    /// The versions, in the order of their creation. The emitter emits
    /// each one after the generic code.
    versions: std.ArrayList(Version) = .empty,
    /// The newest version of each instruction, and the static facts of
    /// `ctx.prune`. Empty in the tests that make an emitter by hand.
    first_version: []u32 = &.{},
    plan: bbv.Plan = .{ .uses = &.{}, .succ = &.{}, .loop = &.{} },

    fn ctxSlot() Mem {
        return .{ .base = abi.fp, .disp = abi.ctx_slot };
    }

    fn prologue(e: *Emitter) Error!void {
        const s = e.s;
        try s.push(.rbp);
        try s.movRR(.rbp, .rsp);
        for (abi.saved) |r| try s.push(r);
        try s.push(abi.arg0);
        try s.movRM(abi.it, ctxField("it"));
        try s.movRM(abi.code, ctxField("code"));
        try s.movRM(abi.frame, ctxField("frame"));
        try s.movRM(abi.stack, ctxField("stack"));
        try s.movRM(abi.helpers, ctxField("helpers"));
        try s.jmpM(ctxField("target"));
    }

    fn emitEpilogue(e: *Emitter) Error!void {
        const s = e.s;
        s.bind(e.epilogue);
        s.mark(marks.none);
        try s.aluRI(.add, .rsp, 8);
        var k: usize = abi.saved.len;
        while (k > 0) {
            k -= 1;
            try s.pop(abi.saved[k]);
        }
        try s.pop(.rbp);
        try s.ret();
    }

    /// The error stub of instruction `pc`.
    fn stub(e: *Emitter, pc: u32) Error!Label {
        if (e.stubs[pc]) |l| return l;
        const l = try e.s.newLabel();
        e.stubs[pc] = l;
        return l;
    }

    fn emitStubs(e: *Emitter) Error!void {
        const s = e.s;
        for (e.stubs, 0..) |maybe, pc| {
            const l = maybe orelse continue;
            s.bind(l);
            s.mark(@intCast(pc));
            try s.movRM(.rcx, ctxSlot());
            try s.movMI32(.{ .base = .rcx, .disp = ctx_pc }, @intCast(pc));
            try s.movMI32(.{ .base = .rcx, .disp = ctx_sp }, e.info.depth[pc]);
            try s.movRI32(.rax, status_error);
            try s.jmp(e.epilogue);
        }
    }

    /// Calls helper `h` for instruction `pc`: the result is in `eax`.
    pub fn call(e: *Emitter, h: Helper, pc: u32) Error!void {
        const s = e.s;
        try s.movRM(abi.arg0, ctxSlot());
        try s.movRI32(abi.arg1, @intCast(pc));
        try s.movRI32(abi.arg2, e.info.depth[pc]);
        try s.callM(try x64.at(abi.helpers, 8 * @as(i64, @backingInt(h))));
    }

    /// Jumps to the error stub of `pc` when `eax` is above 1. A helper
    /// returns `u32`, and the ABI leaves the high half of `rax`
    /// undefined, so the compare reads only `eax`.
    pub fn checkError(e: *Emitter, pc: u32) Error!void {
        try e.s.aluRI32(.cmp, abi.ret, helpers.yes);
        try e.s.jcc(.a, try e.stub(pc));
    }

    /// A helper call with no jump.
    fn plain(e: *Emitter, h: Helper, pc: u32) Error!void {
        try e.call(h, pc);
        try e.checkError(pc);
    }

    /// A helper call that jumps to `target` on result 1.
    fn branch(e: *Emitter, h: Helper, pc: u32, target: u32) Error!void {
        try e.call(h, pc);
        try e.checkError(pc);
        try e.s.jcc(.e, e.labels[target]);
    }

    fn ret(e: *Emitter, pc: u32) Error!void {
        const s = e.s;
        try s.movRM(.rcx, ctxSlot());
        try s.movMI32(.{ .base = .rcx, .disp = ctx_sp }, e.info.depth[pc]);
        try s.movRI32(.rax, status_done);
        try s.jmp(e.epilogue);
    }

    fn instruction(e: *Emitter, pc: u32) Error!void {
        const i = e.code.ins[pc];
        // A named Code reads each variable by its name: a helper call.
        if (e.code.named) switch (i.op) {
            .load, .store, .store_pop, .incr, .incr_drop, .incr_value, .bin_vv, .bin_vi => return e.plain(helpers.helperOf(i), pc),
            .jf_vv, .jf_vi => return e.branch(helpers.helperOf(i), pc, i.c),
            else => {},
        };
        if (isCheck(i.op)) if (e.runAt(pc)) |r| try e.fastRun(pc, r);
        // The generic code needs the facts after an instruction only on
        // an edge that can reach a version: in a loop, or into a loop head.
        const feeds = e.versioned or (pc < e.plan.loop.len and (e.plan.loop[pc] != 0 or (pc + 1 < e.plan.loop.len and e.plan.loop[pc + 1] == 1)));
        var out = if (feeds) bbv.after(e.code, e.info, pc, e.ctx) else Ctx{};
        // The generic code follows a link inline, so its facts after a
        // cell are only the facts of the value.
        if (!e.versioned) for (out.facts[0..out.n]) |*f| {
            f.* &= ~Ctx.direct;
        };
        if (!e.versioned) out = clean(out);
        e.out = out;
        defer e.ctx = e.out;
        switch (i.op) {
            .pop => {},
            .jump => try e.s.jmp(try e.edge(i.a, e.out)),
            .ret => try e.ret(pc),
            .step => try e.step(pc, .step),
            .guard => try e.guard(pc),
            .guard_n => try e.guardN(pc),
            .push => try e.push(pc),
            .push_empty => try e.pushEmpty(pc),
            .load => try e.load(pc),
            .store, .store_pop => try e.store(pc),
            .jump_false, .jump_true => try e.jumpCond(pc),
            .to_bool => try e.toBool(pc),
            .bin_vv, .bin_vi => try e.binSlots(pc),
            .binary => try e.binary(pc),
            .mathfunc => if (i.a == 1 and i.x == @backingInt(expr.Func.sqrt)) try e.sqrt(pc) else try e.plain(.mathfunc, pc),
            .jf_vv, .jf_vi => try e.jfSlots(pc),
            .incr, .incr_drop, .incr_value => try e.incr(pc),
            .str_eq_jump => try e.strEqJump(pc),
            .foreach_next => try e.foreachNext(pc),
            .foreach_next_lists => try e.branch(.foreach_next_lists, pc, i.b),
            .lappend => try e.lappend(pc),
            .invoke => try e.invoke(pc),
            .lset_drop => try e.lsetDrop(pc),
            .lassign_drop => try e.lassignDrop(pc),
            .access => switch (i.x) {
                0 => try e.llength(pc),
                1 => try e.lindex(pc),
                else => try e.plain(helpers.accessHelper(i.x), pc),
            },
            inline else => |op| try e.plain(@field(Helper, @tagName(op)), pc),
        }
    }

    /// A context with no slot of no facts.
    fn clean(c: Ctx) Ctx {
        var r: Ctx = .{ .stack = c.stack };
        for (c.slots[0..c.n], c.facts[0..c.n]) |sl, f| r.setSlot(sl, f);
        return r;
    }

    /// The label of an edge to instruction `t` with the facts `c`: a
    /// version of `t` for `c`, made on first use, or the generic code.
    fn edge(e: *Emitter, t: u32, full: Ctx) Error!Label {
        // The generic code enters a version only at a loop head, and a
        // version goes on only inside a loop.
        const in_loop = if (t < e.plan.loop.len) e.plan.loop[t] else 0;
        if (in_loop == 0 or (!e.versioned and in_loop != 1)) return e.labels[t];
        const c = bbv.prune(&e.plan, t, full);
        if (c.empty()) return e.labels[t];
        var count: usize = 0;
        var k = e.first_version[t];
        while (k != no_version) : (k = e.versions.items[k].next) {
            const v = &e.versions.items[k];
            if (v.ctx.eql(c)) return v.label;
            count += 1;
        }
        if (count >= bbv.max_versions) {
            bbv_stats.capped += 1;
            return e.labels[t];
        }
        const l = try e.s.newLabel();
        try e.versions.append(e.a, .{ .pc = t, .ctx = c, .label = l, .next = e.first_version[t] });
        e.first_version[t] = @intCast(e.versions.items.len - 1);
        bbv_stats.versions += 1;
        return l;
    }

    /// The label where the fast path of the current instruction leaves a
    /// version: the generic code of the instruction.
    fn leaveLabel(e: *const Emitter) Label {
        return e.leave orelse e.labels[e.pc_now];
    }

    // ---- Checked runs ----

    const Run = struct { end: u32, units: u32 };

    fn isCheck(op: vm.Op) bool {
        return op == .step or op == .guard or op == .guard_n;
    }

    /// The checked run that starts at the check `pc`: the checks and the
    /// pure instructions after it, up to the first instruction that can
    /// run a script, spend units, change a cell, or jump, and up to the
    /// next loop head. Null when the run has fewer than two checks.
    fn runAt(e: *const Emitter, pc: u32) ?Run {
        if (e.code.named) return null;
        const ins = e.code.ins;
        var k = pc;
        var units: u32 = 0;
        var sites: u32 = 0;
        while (k < ins.len) {
            if (k != pc and std.mem.indexOfScalar(u32, e.info.loop_heads, k) != null) break;
            const i = ins[k];
            switch (i.op) {
                .step, .guard => {
                    units += 1;
                    sites += 1;
                    k += 1;
                },
                .guard_n => {
                    units += i.b;
                    sites += 1;
                    k += i.b;
                },
                .push, .push_empty, .pop, .load => k += 1,
                .bin_vv, .bin_vi, .binary => {
                    if (!helpers.fastOp(@fromBackingInt(@intCast(i.x)))) break;
                    k += 1;
                },
                else => break,
            }
        }
        if (sites < 2 or k >= ins.len) return null;
        return .{ .end = k, .units = units };
    }

    /// The units of the checks of the run after `pc`, up to `end`.
    fn unitsAfter(e: *const Emitter, pc: u32, end: u32) u32 {
        var k = pc + 1;
        var units: u32 = 0;
        while (k < end) {
            const i = e.code.ins[k];
            switch (i.op) {
                .step, .guard => {
                    units += 1;
                    k += 1;
                },
                .guard_n => {
                    units += i.b;
                    k += i.b;
                },
                else => k += 1,
            }
        }
        return units;
    }

    /// A checked run (docs/dev/tier2-procs.md): one test of the epoch,
    /// the units of all the checks of the run, and the memory trip
    /// point, then a copy of the pure instructions of the run with no
    /// check. The checks that the copy leaves out would pass: no pure
    /// instruction changes the epoch, spends a unit, or allocates. A
    /// failed test goes to the code of each check alone, which follows
    /// the copy, so a limit stops the same command as in the interpreter.
    /// A slow case of an instruction of the copy gives back the units of
    /// the checks after it and goes to the code of that instruction in
    /// the checked code.
    fn fastRun(e: *Emitter, pc: u32, r: Run) Error!void {
        const s = e.s;
        const l = e.l;
        const checked = try s.newLabel();
        const restore = try s.newLabel();
        try e.addCold(.{ .restore = .{ .at = restore, .slow = checked, .by = r.units } });
        try s.movRM32(.rax, itAt(l.it_epoch));
        try s.aluRM32(.cmp, .rax, itAt(l.it_safe_epoch));
        try s.jcc(.ne, checked);
        try s.aluMI(.sub, itAt(l.it_compute_limit), @intCast(r.units));
        try s.jcc(.b, restore);
        try s.movRM(.rax, itAt(l.it_mem_trip));
        try s.aluRM(.cmp, .rax, itAt(l.it_mem_limit));
        try s.jcc(.ae, restore);
        const saved = e.ctx;
        var k = pc;
        while (k < r.end) {
            const i = e.code.ins[k];
            switch (i.op) {
                .step, .guard => k += 1,
                .guard_n => k += i.b,
                else => {
                    s.mark(k);
                    e.pc_now = k;
                    const back = e.unitsAfter(k, r.end);
                    const bail = if (back == 0) e.labels[k] else blk: {
                        const b = try s.newLabel();
                        try e.addCold(.{ .restore = .{ .at = b, .slow = e.labels[k], .by = back } });
                        break :blk b;
                    };
                    const old = e.slows[k];
                    e.slows[k] = bail;
                    e.leave = bail;
                    e.back = back;
                    try e.instruction(k);
                    e.back = 0;
                    e.leave = null;
                    e.slows[k] = old;
                    k += 1;
                },
            }
        }
        try s.jmp(try e.edge(r.end, e.ctx));
        e.ctx = saved;
        s.bind(checked);
        s.mark(pc);
        e.pc_now = pc;
    }

    // ---- The parts of the fast paths ----

    /// The slow path of `pc`: the helper of the whole instruction.
    fn slow(e: *Emitter, pc: u32) Error!Label {
        if (e.slows[pc]) |l| return l;
        const i = e.code.ins[pc];
        const l = try e.s.newLabel();
        e.slows[pc] = l;
        const target: ?u32 = switch (i.op) {
            .jump_false, .jump_true => i.a,
            .jf_vv, .jf_vi => i.c,
            .foreach_next, .foreach_next_lists, .str_eq_jump => i.b,
            else => null,
        };
        try e.addCold(.{ .slow = .{ .at = l, .pc = pc, .h = helpers.helperOf(i), .target = target } });
        return l;
    }

    fn stackAt(e: *Emitter, k: i64, off: i64) Error!Mem {
        return x64.at(abi.stack, k * e.l.value_size + off);
    }

    fn itAt(off: u32) Mem {
        return .{ .base = abi.it, .disp = @intCast(off) };
    }

    /// Loads the cell of `slot` into `r`. A cell that is not a plain
    /// value follows its links in a cold loop, and each other cell goes
    /// to `slow_l`. The tag compare reads the full byte: a byte with high
    /// bits that the mask drops also goes to the slow path.
    fn cell(e: *Emitter, slot: u32, r: Reg, slow_l: Label) Error!void {
        if (!e.versioned) return e.cellTag(slot, r, e.l.var_val, slow_l);
        // In a version, a cell with a link or another tag leaves for the
        // generic code, so a cell that passes is a plain cell of the slot.
        const s = e.s;
        const l = e.l;
        try s.movRM(r, .{ .base = abi.frame, .disp = @intCast(l.frame_items) });
        try s.movRM(r, try x64.at(r, @as(i64, slot) * l.entry_size + l.entry_cell));
        if (e.ctx.get(slot) & Ctx.direct != 0) {
            bbv_stats.removed += 1;
            return;
        }
        bbv_stats.kept += 1;
        try s.cmpMI8(.{ .base = r, .disp = @intCast(l.var_tag) }, @intCast(l.var_val));
        try s.jcc(.ne, e.leaveLabel());
    }

    /// `cell` for a cell with the tag `want`.
    fn cellTag(e: *Emitter, slot: u32, r: Reg, want: u8, slow_l: Label) Error!void {
        const s = e.s;
        const l = e.l;
        try s.movRM(r, .{ .base = abi.frame, .disp = @intCast(l.frame_items) });
        try s.movRM(r, try x64.at(r, @as(i64, slot) * l.entry_size + l.entry_cell));
        const check = try s.newLabel();
        s.bind(check);
        try s.cmpMI8(.{ .base = r, .disp = @intCast(l.var_tag) }, @intCast(want));
        const link = try s.newLabel();
        try s.jcc(.ne, link);
        try e.addCold(.{ .link = .{ .at = link, .cell = r, .check = check, .slow = slow_l } });
    }

    /// Goes to `slow_l` when the value of plain cell `r` is text, bytes,
    /// or a form after the list: `list_shimmer` has work only there
    /// (`vm.load_shimmer`). The tags of the forms after the list are
    /// higher than the tag of the list.
    fn noText(e: *Emitter, r: Reg, slow_l: Label) Error!void {
        const tag = e.cellValue(r, e.l.value_tag);
        try e.s.cmpMI8(tag, @intCast(e.l.tag_str));
        try e.s.jcc(.e, slow_l);
        try e.s.cmpMI8(tag, @intCast(e.l.tag_list));
        try e.s.jcc(.a, slow_l);
    }

    /// The memory operand of a field of the Value of cell `r`.
    fn cellValue(e: *Emitter, r: Reg, off: u32) Mem {
        return .{ .base = r, .disp = @intCast(e.l.var_payload + off) };
    }

    /// Loads the integer of the value of cell `r` of `slot` into `dst`.
    /// Another kind goes to `slow_l`.
    fn cellInt(e: *Emitter, slot: u32, r: Reg, dst: Reg, slow_l: Label) Error!void {
        if (e.ctx.get(slot) & Ctx.int != 0) {
            bbv_stats.removed += 1;
            try e.s.movRM(dst, e.cellValue(r, e.l.value_payload));
            return;
        }
        bbv_stats.kept += 1;
        try e.s.cmpMI8(e.cellValue(r, e.l.value_tag), @intCast(e.l.tag_int));
        try e.s.jcc(.ne, slow_l);
        try e.s.movRM(dst, e.cellValue(r, e.l.value_payload));
    }

    /// Loads the integer of stack place `k` into `dst`. Another kind
    /// goes to `slow_l`.
    fn stackInt(e: *Emitter, k: i64, dst: Reg, slow_l: Label) Error!void {
        if (e.ctx.stackInt(k)) {
            bbv_stats.removed += 1;
            try e.s.movRM(dst, try e.stackAt(k, e.l.value_payload));
            return;
        }
        bbv_stats.kept += 1;
        try e.s.cmpMI8(try e.stackAt(k, e.l.value_tag), @intCast(e.l.tag_int));
        try e.s.jcc(.ne, slow_l);
        try e.s.movRM(dst, try e.stackAt(k, e.l.value_payload));
    }

    /// Writes the integer in `src` to stack place `k`.
    fn putInt(e: *Emitter, k: i64, src: Reg) Error!void {
        try e.s.movMR(try e.stackAt(k, e.l.value_payload), src);
        try e.s.movMI8(try e.stackAt(k, e.l.value_tag), @intCast(e.l.tag_int));
    }

    /// Loads the double, or the integer as a double, of stack place `k`
    /// into `dst` with `rax`. Another kind goes to `slow_l`.
    fn stackDouble(e: *Emitter, k: i64, dst: x64.Xmm, slow_l: Label) Error!void {
        const s = e.s;
        const int = try s.newLabel();
        const have = try s.newLabel();
        try s.cmpMI8(try e.stackAt(k, e.l.value_tag), @intCast(e.l.tag_int));
        try s.jcc(.e, int);
        try e.stackTag(k, e.l.tag_double, slow_l);
        try s.movsdXM(dst, try e.stackAt(k, e.l.value_payload));
        try s.jmp(have);
        s.bind(int);
        try s.movRM(.rax, try e.stackAt(k, e.l.value_payload));
        // The write of the whole register ends its dependency on the old
        // value: `cvtsi2sd` writes only the low half.
        try s.movqXR(dst, .rax);
        try s.cvtsi2sd(dst, .rax);
        s.bind(have);
    }

    /// Writes the double in `src` to stack place `k`.
    fn putDouble(e: *Emitter, k: i64, src: x64.Xmm) Error!void {
        try e.s.movsdMX(try e.stackAt(k, e.l.value_payload), src);
        try e.s.movMI8(try e.stackAt(k, e.l.value_tag), @intCast(e.l.tag_double));
    }

    /// Copies a Value: the two payload words and the tag byte. It uses
    /// `rcx`, `rdx`, and `r10`, and leaves the first word in `rcx`, the
    /// second in `rdx`, and the tag, zero-extended, in `r10`.
    fn copy(e: *Emitter, dst: Reg, dst_off: i64, src: Reg, src_off: i64) Error!void {
        const s = e.s;
        try s.movRM(.rcx, try x64.at(src, src_off));
        try s.movRM(.rdx, try x64.at(src, src_off + 8));
        try s.movzxRM8(.r10, try x64.at(src, src_off + e.l.value_tag));
        try s.movMR(try x64.at(dst, dst_off), .rcx);
        try s.movMR(try x64.at(dst, dst_off + 8), .rdx);
        try s.movMR8(try x64.at(dst, dst_off + e.l.value_tag), .r10);
    }

    fn copyRcx(e: *Emitter, dst: Reg, dst_off: i64, src: Reg, src_off: i64) Error!void {
        try copyValue(e.s, &e.l, dst, dst_off, src, src_off);
    }

    fn scale(e: *Emitter, dst: Reg, src: Reg) Error!void {
        try scaleBy(e.s, &e.l, dst, src);
    }

    /// Jumps to `l` when the tag of stack place `k` is not `tag`.
    fn stackTag(e: *Emitter, k: i64, tag: u8, l: Label) Error!void {
        try e.s.cmpMI8(try e.stackAt(k, e.l.value_tag), @intCast(tag));
        try e.s.jcc(.ne, l);
    }

    /// Loads the address of `Value.empty` into `r`.
    fn emptyAddr(e: *Emitter, r: Reg) Error!void {
        try e.s.movRM(r, ctxSlot());
        try e.s.movRM(r, .{ .base = r, .disp = @offsetOf(jit.EnterCtx, "empty") });
    }

    // ---- The templates ----

    /// The compute limit and the memory limit. `h` is the helper that runs
    /// the whole check on the slow path: it sees the state before the
    /// check.
    fn step(e: *Emitter, pc: u32, comptime h: Helper) Error!void {
        const slow_l = try e.s.newLabel();
        try e.addCold(.{ .slow = .{ .at = slow_l, .pc = pc, .h = h, .target = null } });
        return e.stepTo(slow_l);
    }

    /// The step check with the slow path `slow_l`. It uses `rax`. The
    /// `sub` sets CF when the limit was 0, and the restore stub adds the
    /// step back before the slow path (the rule `tier1-step` of
    /// `tools/jit/rules/x64.rules`).
    fn stepTo(e: *Emitter, slow_l: Label) Error!void {
        const s = e.s;
        const l = e.l;
        const restore = try s.newLabel();
        try s.aluMI(.sub, itAt(l.it_compute_limit), 1);
        try s.jcc(.b, restore);
        try s.movRM(.rax, itAt(l.it_mem_trip));
        try s.aluRM(.cmp, .rax, itAt(l.it_mem_limit));
        try s.jcc(.ae, restore);
        try e.addCold(.{ .restore = .{ .at = restore, .slow = slow_l } });
    }

    fn guard(e: *Emitter, pc: u32) Error!void {
        const s = e.s;
        const l = e.l;
        try s.movRM32(.rax, itAt(l.it_epoch));
        try s.aluRM32(.cmp, .rax, itAt(l.it_safe_epoch));
        const recheck = try s.newLabel();
        const back = try s.newLabel();
        try s.jcc(.ne, recheck);
        try e.addCold(.{ .recheck = .{ .at = recheck, .pc = pc, .cold = e.code.ins[pc].a, .back = back } });
        s.bind(back);
        try e.step(pc, .step);
    }

    /// `guard_n`: one test of the epoch, the compute limit, and the
    /// memory trip point for the `b` checks of the run, then a jump over
    /// the run. The slow path runs the first check alone, with the state
    /// before the instruction.
    fn guardN(e: *Emitter, pc: u32) Error!void {
        const s = e.s;
        const l = e.l;
        const i = e.code.ins[pc];
        const slow_l = try s.newLabel();
        try e.addCold(.{ .slow = .{ .at = slow_l, .pc = pc, .h = helpers.helperOf(i), .target = if (i.x == 1) i.a else null } });
        try s.movRM32(.rax, itAt(l.it_epoch));
        try s.aluRM32(.cmp, .rax, itAt(l.it_safe_epoch));
        try s.jcc(.ne, slow_l);
        // The `sub` sets CF when the limit is below the steps, and the
        // restore stub adds them back before the slow path (the rule
        // `tier1-guard-n` of `tools/jit/rules/x64.rules`).
        const restore = try s.newLabel();
        try s.aluMI(.sub, itAt(l.it_compute_limit), @intCast(i.b));
        try s.jcc(.b, restore);
        try s.movRM(.rax, itAt(l.it_mem_trip));
        try s.aluRM(.cmp, .rax, itAt(l.it_mem_limit));
        try s.jcc(.ae, restore);
        try e.addCold(.{ .restore = .{ .at = restore, .slow = slow_l, .by = i.b } });
        try s.jmp(try e.edge(pc + i.b, e.out));
    }

    fn push(e: *Emitter, pc: u32) Error!void {
        const i = e.code.ins[pc];
        const d: i64 = e.info.depth[pc];
        try e.s.movRM(.rax, .{ .base = abi.code, .disp = @intCast(e.l.code_lits) });
        try e.copy(abi.stack, d * e.l.value_size, .rax, @as(i64, i.a) * e.l.value_size);
    }

    fn pushEmpty(e: *Emitter, pc: u32) Error!void {
        const d: i64 = e.info.depth[pc];
        try e.s.movRM(.rax, ctxSlot());
        try e.s.movRM(.rax, .{ .base = .rax, .disp = @offsetOf(jit.EnterCtx, "empty") });
        try e.copy(abi.stack, d * e.l.value_size, .rax, 0);
    }

    fn load(e: *Emitter, pc: u32) Error!void {
        const i = e.code.ins[pc];
        const d: i64 = e.info.depth[pc];
        if (i.x == 0) {
            try e.cell(i.a, .rax, try e.slow(pc));
            try e.copy(abi.stack, d * e.l.value_size, .rax, e.l.var_payload);
            return;
        }
        // A load for an access: an owned list stays owned, as in
        // `vm.loadSlow`. Both forms have the value at the same offset.
        const owned = try e.s.newLabel();
        const done = try e.s.newLabel();
        try e.cell(i.a, .rax, owned);
        if (i.x == vm.load_shimmer) try e.noText(.rax, try e.slow(pc));
        try e.copy(abi.stack, d * e.l.value_size, .rax, e.l.var_payload);
        try e.s.jmp(done);
        e.s.bind(owned);
        // With a variable trace, a trace script can change the owned list
        // in place: `vm.loadSlow` then ends the ownership (ztcl#2483).
        const slow_l = try e.slow(pc);
        try e.s.aluMI32(.cmp, itAt(e.l.it_var_traces), 0);
        try e.s.jcc(.ne, slow_l);
        try e.cellTag(i.a, .rax, e.l.var_owned, slow_l);
        try e.copy(abi.stack, d * e.l.value_size, .rax, e.l.var_payload);
        e.s.bind(done);
    }

    fn store(e: *Emitter, pc: u32) Error!void {
        const i = e.code.ins[pc];
        const d: i64 = e.info.depth[pc];
        try e.cell(i.a, .rax, try e.slow(pc));
        try e.copy(.rax, e.l.var_payload, abi.stack, (d - 1) * e.l.value_size);
    }

    fn jumpCond(e: *Emitter, pc: u32) Error!void {
        const i = e.code.ins[pc];
        const d: i64 = e.info.depth[pc];
        try e.stackInt(d - 1, .rax, try e.slow(pc));
        try e.s.aluRI(.cmp, .rax, 0);
        try e.s.jcc(if (i.op == .jump_false) .e else .ne, try e.edge(i.a, e.out));
    }

    fn toBool(e: *Emitter, pc: u32) Error!void {
        const d: i64 = e.info.depth[pc];
        try e.stackInt(d - 1, .rax, try e.slow(pc));
        try e.s.aluRI(.cmp, .rax, 0);
        try e.s.setcc(.ne, .rax);
        try e.s.movzxRR8(.rax, .rax);
        try e.s.movMR(try e.stackAt(d - 1, e.l.value_payload), .rax);
    }

    /// The condition of a compare that is true, or null for another
    /// operator.
    fn compareCond(op: expr.BinOp) ?Cond {
        return switch (op) {
            .lt => .l,
            .le => .le,
            .gt => .g,
            .ge => .ge,
            .eq => .e,
            .ne => .ne,
            else => null,
        };
    }

    fn negate(c: Cond) Cond {
        return @fromBackingInt(@intCast(@backingInt(c) ^ 1));
    }

    /// `rax = rax op rcx` with the overflow check, or 0 or 1 for a
    /// compare. The overflow goes to `slow_l`. `/` and `%` send a
    /// divisor of 0 or -1 to `slow_l`, and round the quotient down as
    /// Tcl does. They use `rdx` and `r10`. `planted` is true only for
    /// `bin_vv` in a build with `-Djit_bug=true`: the overflow check is
    /// then left out, so the test of the fuzzer has a bug to find.
    fn arith(e: *Emitter, op: expr.BinOp, slow_l: Label, planted: bool) Error!void {
        const s = e.s;
        if (op == .div or op == .mod) {
            try s.aluRI(.cmp, .rcx, 0);
            try s.jcc(.e, slow_l);
            try s.aluRI(.cmp, .rcx, -1);
            try s.jcc(.e, slow_l);
            const done = try s.newLabel();
            try divFast(s, done);
            try s.cqo();
            try s.idiv(.rcx);
            // A remainder with the sign opposite to the divisor moves the
            // quotient down by one and the remainder up by the divisor.
            try s.aluRI(.cmp, .rdx, 0);
            try s.jcc(.e, done);
            try s.movRR(.r10, .rdx);
            try s.aluRR(.xor, .r10, .rcx);
            try s.jcc(.ns, done);
            if (op == .div) try s.aluRI(.sub, .rax, 1) else try s.aluRR(.add, .rdx, .rcx);
            s.bind(done);
            if (op == .mod) try s.movRR(.rax, .rdx);
            return;
        }
        switch (op) {
            .add => try s.aluRR(.add, .rax, .rcx),
            .sub => try s.aluRR(.sub, .rax, .rcx),
            .mul => try s.imulRR(.rax, .rcx),
            else => {
                try s.aluRR(.cmp, .rax, .rcx);
                try s.setcc(compareCond(op).?, .rax);
                try s.movzxRR8(.rax, .rax);
                return;
            },
        }
        if (!planted) try s.jcc(.o, slow_l);
    }

    fn litInt(e: *Emitter, index: u32, dst: Reg) Error!void {
        try loadLitInt(e.s, &e.l, index, dst);
    }

    fn binSlots(e: *Emitter, pc: u32) Error!void {
        const i = e.code.ins[pc];
        const op: expr.BinOp = @fromBackingInt(@intCast(i.x));
        if (!helpers.fastOp(op)) return e.plain(helpers.helperOf(i), pc);
        const d: i64 = e.info.depth[pc];
        const slow_l = try e.slow(pc);
        try e.cell(i.a, .r8, slow_l);
        try e.cellInt(i.a, .r8, .rax, slow_l);
        if (i.op == .bin_vv) {
            try e.cell(i.b, .r9, slow_l);
            try e.cellInt(i.b, .r9, .rcx, slow_l);
        } else try e.litInt(i.b, .rcx);
        try e.arith(op, slow_l, options.jit_bug and i.op == .bin_vv);
        try e.putInt(d, .rax);
    }

    fn binary(e: *Emitter, pc: u32) Error!void {
        const i = e.code.ins[pc];
        const op: expr.BinOp = @fromBackingInt(@intCast(i.x));
        if (!helpers.fastOp(op)) return e.plain(.binary, pc);
        const d: i64 = e.info.depth[pc];
        const slow_l = try e.slow(pc);
        const other = if (sseOp(op) == null) slow_l else blk: {
            const at = try e.s.newLabel();
            try e.addCold(.{ .dbl = .{ .at = at, .pc = pc, .slow = slow_l, .back = e.back } });
            break :blk at;
        };
        try e.stackInt(d - 2, .rax, other);
        try e.stackInt(d - 1, .rcx, other);
        try e.arith(op, slow_l, false);
        try e.s.movMR(try e.stackAt(d - 2, e.l.value_payload), .rax);
    }

    /// The SSE2 instruction of an operator on doubles, or null.
    fn sseOp(op: expr.BinOp) ?Asm.Sse {
        return switch (op) {
            .add => .addsd,
            .sub => .subsd,
            .mul => .mulsd,
            .div => .divsd,
            else => null,
        };
    }

    /// `binary` with `+`, `-`, `*`, or `/` when an operand is a double:
    /// the same result as `vm.dblFast`. The helper gets another kind of
    /// value and a NaN operand or result, with the stack unchanged. It
    /// goes to the code with the checks, which spends the units of the
    /// checks after `pc`, so it gives `back` units of a checked run back.
    fn dblBinary(e: *Emitter, pc: u32, slow_l: Label, back: u32) Error!void {
        const d: i64 = e.info.depth[pc];
        try e.stackDouble(d - 2, .xmm0, slow_l);
        try e.stackDouble(d - 1, .xmm1, slow_l);
        try e.s.sse(sseOp(@fromBackingInt(@intCast(e.code.ins[pc].x))).?, .xmm0, .xmm1);
        try e.s.ucomisd(.xmm0, .xmm0);
        try e.s.jcc(.p, slow_l);
        try e.putDouble(d - 2, .xmm0);
        if (back != 0) try e.s.aluMI(.add, itAt(e.l.it_compute_limit), @intCast(back));
        try e.s.jmp(e.labels[pc + 1]);
    }

    /// `sqrt` of an integer or a double: the same result as
    /// `expr.applyFunc`. The helper gets another kind of value, a NaN,
    /// and a value below 0. The root of -0.0 is -0.0.
    fn sqrt(e: *Emitter, pc: u32) Error!void {
        const d: i64 = e.info.depth[pc];
        const slow_l = try e.slow(pc);
        try e.stackDouble(d - 1, .xmm0, slow_l);
        try e.s.movRI32(.rax, 0);
        try e.s.movqXR(.xmm1, .rax);
        // An unordered compare sets CF too, so a NaN goes to the helper.
        try e.s.ucomisd(.xmm0, .xmm1);
        try e.s.jcc(.b, slow_l);
        try e.s.sse(.sqrtsd, .xmm0, .xmm0);
        try e.putDouble(d - 1, .xmm0);
    }

    fn jfSlots(e: *Emitter, pc: u32) Error!void {
        const i = e.code.ins[pc];
        const cond = compareCond(@fromBackingInt(@intCast(i.x))).?;
        const slow_l = try e.slow(pc);
        try e.cell(i.a, .r8, slow_l);
        try e.cellInt(i.a, .r8, .rax, slow_l);
        if (i.op == .jf_vv) {
            try e.cell(i.b, .r9, slow_l);
            try e.cellInt(i.b, .r9, .rcx, slow_l);
        } else try e.litInt(i.b, .rcx);
        try e.s.aluRR(.cmp, .rax, .rcx);
        try e.s.jcc(negate(cond), try e.edge(i.c, e.out));
    }

    fn incr(e: *Emitter, pc: u32) Error!void {
        const s = e.s;
        const i = e.code.ins[pc];
        const d: i64 = e.info.depth[pc];
        const slow_l = try e.slow(pc);
        try e.cell(i.a, .r8, slow_l);
        try e.cellInt(i.a, .r8, .rax, slow_l);
        if (i.op == .incr_value) {
            try e.stackInt(d - 1, .rcx, slow_l);
        } else {
            // The step is in the instruction, never in the code.
            try s.movRM(.rcx, .{ .base = abi.code, .disp = @intCast(e.l.code_ins) });
            try s.movsxdRM(.rcx, try x64.at(.rcx, @as(i64, pc) * e.l.ins_size + 8));
        }
        try s.aluRR(.add, .rax, .rcx);
        try s.jcc(.o, slow_l);
        try s.movMR(e.cellValue(.r8, e.l.value_payload), .rax);
        switch (i.op) {
            .incr => try e.putInt(d, .rax),
            .incr_value => try s.movMR(try e.stackAt(d - 1, e.l.value_payload), .rax),
            else => {},
        }
    }

    /// `llength` of a list value: its length.
    fn llength(e: *Emitter, pc: u32) Error!void {
        const d: i64 = e.info.depth[pc];
        const slow_l = try e.slow(pc);
        try e.stackTag(d - 1, e.l.tag_list, slow_l);
        try e.s.movRM(.rax, try e.stackAt(d - 1, e.l.value_len));
        try e.putInt(d - 1, .rax);
    }

    /// `lindex` of a list value and an integer inside the list: the item.
    /// Each other case goes to the helper.
    fn lindex(e: *Emitter, pc: u32) Error!void {
        const s = e.s;
        const l = e.l;
        const d: i64 = e.info.depth[pc];
        const slow_l = try e.slow(pc);
        try e.stackTag(d - 2, l.tag_list, slow_l);
        if (e.ctx.stackInt(d - 1)) {
            bbv_stats.removed += 1;
        } else try e.stackTag(d - 1, l.tag_int, slow_l);
        // An unsigned compare: a negative index is out of range. An index
        // out of range goes to the helper: Tcl 8.6 keeps 32 bits of it.
        try s.movRM(.r9, try e.stackAt(d - 1, l.value_payload));
        try s.aluRM(.cmp, .r9, try e.stackAt(d - 2, l.value_len));
        try s.jcc(.ae, slow_l);
        try e.scale(.rax, .r9);
        try s.movRM(.rdx, try e.stackAt(d - 2, l.value_payload));
        try s.aluRM(.add, .rax, try x64.at(.rdx, l.obj_buf));
        try e.copy(abi.stack, (d - 2) * l.value_size, .rax, 0);
        // An item that is a list now has a second holder: its stamp goes to
        // 0, as in `vm.opLindex`. The copy left the tag in r10 and the
        // payload in rcx or rdx (the rule `tier1-index-tag`).
        const keep = try s.newLabel();
        try s.aluRI(.cmp, .r10, @intCast(l.tag_list));
        try s.jcc(.ne, keep);
        std.debug.assert(l.value_payload == 0 or l.value_payload == 8);
        try s.movMI(try x64.at(if (l.value_payload == 0) .rcx else .rdx, l.obj_own_stamp), 0);
        s.bind(keep);
    }

    /// `lappend` of one value to a list with room at its end: the value
    /// goes to the buffer first, then `used` and the length grow.
    fn lappend(e: *Emitter, pc: u32) Error!void {
        if (e.code.named) return e.plain(.lappend, pc);
        const s = e.s;
        const l = e.l;
        const i = e.code.ins[pc];
        const d: i64 = e.info.depth[pc];
        const slow_l = try e.slow(pc);
        try e.cell(i.a, .r8, slow_l);
        try s.cmpMI8(e.cellValue(.r8, l.value_tag), @intCast(l.tag_list));
        try s.jcc(.ne, slow_l);
        try s.movRM(.r9, e.cellValue(.r8, l.value_payload));
        try s.movRM(.r11, e.cellValue(.r8, l.value_len));
        try s.aluRM(.cmp, .r11, try x64.at(.r9, l.obj_used));
        try s.jcc(.ne, slow_l);
        try s.aluRM(.cmp, .r11, try x64.at(.r9, l.obj_buf_len));
        try s.jcc(.ae, slow_l);
        try e.scale(.rax, .r11);
        try s.aluRM(.add, .rax, try x64.at(.r9, l.obj_buf));
        try e.copy(.rax, 0, abi.stack, (d - 1) * l.value_size);
        try s.incM(try x64.at(.r9, l.obj_used));
        try s.incM(e.cellValue(.r8, l.value_len));
        try e.copy(abi.stack, (d - 1) * l.value_size, .r8, l.var_payload);
    }

    /// `foreach_next` with a list and an index on the stack and at most
    /// four plain cells. The step comes after the bound check and before
    /// the first store, as in the interpreter. Each check is before the
    /// step, so the slow path sees the state before the instruction.
    fn foreachNext(e: *Emitter, pc: u32) Error!void {
        const i = e.code.ins[pc];
        const table = e.code.tables[i.a];
        if (e.code.named or table.len > 4) return e.branch(.foreach_next, pc, i.b);
        const s = e.s;
        const l = e.l;
        const d: i64 = e.info.depth[pc];
        const slow_l = try e.slow(pc);
        // The validator proves that the state is the list and the index
        // of `foreach_init` (docs/dev/spec.md, fact 5), so the code reads
        // them with no tag check.
        try s.movRM(.rax, try e.stackAt(d - 1, l.value_payload));
        try s.aluRM(.cmp, .rax, try e.stackAt(d - 2, l.value_len));
        try s.jcc(.ae, e.labels[i.b]);
        const regs = [_]Reg{ .r8, .r9, .r10, .r11 };
        for (table, 0..) |slot, k| try e.cell(slot, regs[k], slow_l);
        try e.stepTo(slow_l);
        for (table, 0..) |_, k| {
            const empty = try s.newLabel();
            const have = try s.newLabel();
            try s.movRM(.rdx, try e.stackAt(d - 1, l.value_payload));
            if (k > 0) try s.aluRI(.add, .rdx, @intCast(k));
            try s.aluRM(.cmp, .rdx, try e.stackAt(d - 2, l.value_len));
            try s.jcc(.ae, empty);
            try e.scale(.rax, .rdx);
            try s.movRM(.rdx, try e.stackAt(d - 2, l.value_payload));
            try s.aluRM(.add, .rax, try x64.at(.rdx, l.obj_buf));
            try s.jmp(have);
            s.bind(empty);
            try e.emptyAddr(.rax);
            s.bind(have);
            try e.copyRcx(regs[k], l.var_payload, .rax, 0);
        }
        try s.aluMI(.add, try e.stackAt(d - 1, l.value_payload), @intCast(table.len));
    }

    /// `lassign_drop` of a list value to at most four slots with plain
    /// cells: each cell gets its item, or the empty string after the end
    /// of the list. The checks of all cells come before the first store,
    /// so the helper runs from the start when one check fails.
    fn lassignDrop(e: *Emitter, pc: u32) Error!void {
        const i = e.code.ins[pc];
        const table = e.code.tables[i.a];
        if (e.code.named or table.len > 4) return e.plain(.lassign_drop, pc);
        const s = e.s;
        const l = e.l;
        const d: i64 = e.info.depth[pc];
        const slow_l = try e.slow(pc);
        try e.stackTag(d - 1, l.tag_list, slow_l);
        const regs = [_]Reg{ .r8, .r9, .r10, .r11 };
        for (table, 0..) |slot, k| try e.cell(slot, regs[k], slow_l);
        for (table, 0..) |_, k| {
            const empty = try s.newLabel();
            const have = try s.newLabel();
            // The index is a constant: a compare of the length with it,
            // and its offset as a constant (the rules
            // `tier1-lassign-item-N` of `tools/jit/rules/x64.rules`).
            try s.aluMI(.cmp, try e.stackAt(d - 1, l.value_len), @intCast(k));
            try s.jcc(.be, empty);
            try s.movRM(.rdx, try e.stackAt(d - 1, l.value_payload));
            try s.movRM(.rax, try x64.at(.rdx, l.obj_buf));
            if (k > 0) try s.aluRI(.add, .rax, @intCast(k * l.value_size));
            try s.jmp(have);
            s.bind(empty);
            try e.emptyAddr(.rax);
            s.bind(have);
            try e.copyRcx(regs[k], l.var_payload, .rax, 0);
        }
    }

    /// `str_eq_jump` on a string: strings of other lengths differ, and a
    /// compare helper with no error path checks strings of equal length.
    fn strEqJump(e: *Emitter, pc: u32) Error!void {
        const s = e.s;
        const l = e.l;
        const i = e.code.ins[pc];
        // A glob pattern of `switch -glob` (`x` = 1) needs the helper. The
        // head of a chain with a table (`x` = 2) is a plain test here.
        if (i.x == 1) return e.branch(.str_eq_jump, pc, i.b);
        const d: i64 = e.info.depth[pc];
        const slow_l = try e.slow(pc);
        try e.stackTag(d - 1, l.tag_str, slow_l);
        try s.movRM(.rax, .{ .base = abi.code, .disp = @intCast(l.code_lits) });
        try s.movRM(.rax, try x64.at(.rax, @as(i64, i.a) * l.value_size + l.value_len));
        try s.aluRM(.cmp, .rax, try e.stackAt(d - 1, l.value_len));
        try s.jcc(.ne, e.labels[pc + 1]);
        try e.call(.str_bytes_eq, pc);
        try s.aluRI32(.cmp, abi.ret, helpers.yes);
        try s.jcc(.e, e.labels[i.b]);
    }

    /// `lset_drop` on a cell that owns its list, with an integer index in
    /// range: the value goes to the buffer, and the marks of a dict go.
    fn lsetDrop(e: *Emitter, pc: u32) Error!void {
        if (e.code.named or e.code.ins[pc].x != 0) return e.plain(.lset_drop, pc);
        const s = e.s;
        const l = e.l;
        const i = e.code.ins[pc];
        const d: i64 = e.info.depth[pc];
        const slow_l = try e.slow(pc);
        try e.cellTag(i.a, .r8, l.var_owned, slow_l);
        try s.cmpMI8(e.cellValue(.r8, l.value_tag), @intCast(l.tag_list));
        try s.jcc(.ne, slow_l);
        try e.stackTag(d - 2, l.tag_int, slow_l);
        try s.movRM(.r11, try e.stackAt(d - 2, l.value_payload));
        try s.aluRM(.cmp, .r11, e.cellValue(.r8, l.value_len));
        try s.jcc(.ae, slow_l);
        try s.movRM(.r9, e.cellValue(.r8, l.value_payload));
        try e.scale(.rax, .r11);
        try s.aluRM(.add, .rax, try x64.at(.r9, l.obj_buf));
        try e.copy(.rax, 0, abi.stack, (d - 1) * l.value_size);
        try s.movMI(try x64.at(.r9, l.obj_dict_len), 0);
        try s.movMI(try x64.at(.r9, l.obj_index), 0);
    }

    /// `invoke`: the checks of `Interp.resolve` on the site inline. A
    /// valid site calls `call_direct`, and a miss calls the helper of
    /// `invoke`, which resolves the name.
    fn invoke(e: *Emitter, pc: u32) Error!void {
        const s = e.s;
        const l = e.l;
        const i = e.code.ins[pc];
        const slow_l = try e.slow(pc);
        try s.movRM(.rax, .{ .base = abi.code, .disp = @intCast(l.code_sites) });
        try s.movRM(.rax, try x64.at(.rax, @as(i64, i.a) * 8));
        try s.aluMI(.cmp, try x64.at(.rax, l.cmd_resolved), 0);
        try s.jcc(.e, slow_l);
        try s.movRM32(.rcx, try x64.at(.rax, l.cmd_epoch));
        try s.aluRM32(.cmp, .rcx, itAt(l.it_epoch));
        try s.jcc(.ne, slow_l);
        try s.movRM(.rcx, try x64.at(.rax, l.cmd_ns));
        try s.aluRM(.cmp, .rcx, itAt(l.it_ns));
        try s.jcc(.ne, slow_l);
        try e.plain(.call_direct, pc);
    }

    // ---- The cold code ----

    fn addCold(e: *Emitter, c: Cold) Error!void {
        try e.colds.append(e.a, c);
        try e.cold_pcs.append(e.a, e.pc_now);
    }

    fn emitColds(e: *Emitter) Error!void {
        const s = e.s;
        // The list grows while it is read: a slow path of a cold piece
        // can add no other piece, so the index loop ends.
        var k: usize = 0;
        while (k < e.colds.items.len) : (k += 1) {
            s.mark(e.cold_pcs.items[k]);
            switch (e.colds.items[k]) {
                .link => |c| {
                    s.bind(c.at);
                    try s.cmpMI8(.{ .base = c.cell, .disp = @intCast(e.l.var_tag) }, @intCast(e.l.var_link));
                    try s.jcc(.ne, c.slow);
                    try s.movRM(c.cell, .{ .base = c.cell, .disp = @intCast(e.l.var_payload) });
                    try s.jmp(c.check);
                },
                .slow => |c| {
                    s.bind(c.at);
                    try e.call(c.h, c.pc);
                    try e.checkError(c.pc);
                    if (c.target) |t| try s.jcc(.e, e.labels[t]);
                    try s.jmp(e.labels[c.pc + 1]);
                },
                .restore => |c| {
                    s.bind(c.at);
                    if (c.by == 1) try s.incM(itAt(e.l.it_compute_limit)) else try s.aluMI(.add, itAt(e.l.it_compute_limit), @intCast(c.by));
                    try s.jmp(c.slow);
                },
                .tier_up => |c| {
                    s.bind(c.at);
                    try e.call(.tier_up, c.pc);
                    try s.aluRI(.cmp, .rax, 0);
                    try s.jcc(.e, c.back);
                    try s.jmpR(.rax);
                },
                .dbl => |c| {
                    s.bind(c.at);
                    try e.dblBinary(c.pc, c.slow, c.back);
                },
                .recheck => |c| {
                    s.bind(c.at);
                    try e.call(.recheck, c.pc);
                    try s.aluRI32(.cmp, abi.ret, helpers.yes);
                    try s.jcc(.e, e.labels[c.cold]);
                    try s.jmp(c.back);
                },
            }
        }
    }
};

/// Assembles the function of `code`. `entries` gets the offset of the
/// code of each instruction, or `no_entry`.
/// The code at loop head number `k`: the counter of the loop goes down
/// by one, and at zero a cold block calls `tier_up`. The counters are an
/// array of the function, reached through the context.
fn loopCounter(e: *Emitter, pc: u32, k: usize) Error!void {
    const s = e.s;
    try s.movRM(.rax, Emitter.ctxSlot());
    try s.movRM(.rax, .{ .base = .rax, .disp = @offsetOf(jit.EnterCtx, "counters") });
    try s.aluMI32(.sub, try x64.at(.rax, @as(i64, @intCast(k)) * 4), 1);
    const cold = try s.newLabel();
    const back = try s.newLabel();
    try s.jcc(.e, cold);
    s.bind(back);
    try e.addCold(.{ .tier_up = .{ .at = cold, .pc = pc, .back = back } });
}

/// Emits each version of `e.versions`, the new ones too. A version
/// falls through to a new version of the next instruction, and ends with
/// a jump when the facts are gone or the next version exists.
fn emitVersions(e: *Emitter) Error!void {
    const s = e.s;
    const ins = e.code.ins;
    var k: usize = 0;
    while (k < e.versions.items.len) : (k += 1) {
        const v = e.versions.items[k];
        if (s.isBound(v.label)) continue;
        s.bind(v.label);
        e.versioned = true;
        defer e.versioned = false;
        var pc = v.pc;
        e.ctx = v.ctx;
        while (true) {
            s.mark(pc);
            e.pc_now = pc;
            if (e.tier2) if (std.mem.indexOfScalar(u32, e.info.loop_heads, pc)) |h| try loopCounter(e, pc, h);
            try e.instruction(pc);
            if (!bbv.fallsThrough(ins[pc].op)) break;
            const next = try e.edge(pc + 1, e.ctx);
            if (next.id == e.labels[pc + 1].id or s.isBound(next)) {
                try s.jmp(next);
                break;
            }
            s.bind(next);
            pc += 1;
            // The version goes on with its own facts.
            var at = e.first_version[pc];
            while (e.versions.items[at].label.id != next.id) at = e.versions.items[at].next;
            e.ctx = e.versions.items[at].ctx;
        }
    }
}

pub fn assemble(a: Allocator, s: *Asm, code: *const vm.Code, info: *const verify.Info, l: layout.Layout, entries: []u32, tier2: bool) Error!void {
    const n = code.ins.len;
    const labels = try a.alloc(Label, n);
    defer a.free(labels);
    const stubs = try a.alloc(?Label, n);
    defer a.free(stubs);
    @memset(stubs, null);
    const slows = try a.alloc(?Label, n);
    defer a.free(slows);
    @memset(slows, null);
    try s.reserveFor(n, 4 * n + 8);
    for (labels) |*lb| lb.* = try s.newLabel();
    // A copy of a Value moves the words at 0 and 8 and the tag byte.
    const words_ok = (l.value_payload == 0 and l.value_len == 8) or (l.value_payload == 8 and l.value_len == 0);
    if (!words_ok or l.value_tag < 16 or l.value_tag >= l.value_size) return error.Layout;
    var e: Emitter = .{ .s = s, .code = code, .info = info, .l = l, .labels = labels, .stubs = stubs, .epilogue = try s.newLabel(), .a = a, .slows = slows, .tier2 = tier2 };
    defer e.colds.deinit(a);
    defer e.cold_pcs.deinit(a);
    defer e.versions.deinit(a);
    e.first_version = try a.alloc(u32, n);
    defer a.free(e.first_version);
    @memset(e.first_version, no_version);
    // Only a loop gets versions, so code with no loop needs no plan.
    if (info.has_loop) e.plan = try bbv.Plan.init(a, code, info);
    defer if (info.has_loop) e.plan.deinit(a);
    try e.prologue();
    for (0..n) |pc| {
        if (!info.reachable[pc]) {
            entries[pc] = no_entry;
            continue;
        }
        // A loop head starts a block of 32 bytes of the fetch (ztcl#2469).
        if (std.mem.indexOfScalar(u32, info.loop_heads, @intCast(pc)) != null) try s.alignTo(32);
        s.bind(labels[pc]);
        entries[pc] = s.here();
        s.mark(@intCast(pc));
        e.pc_now = @intCast(pc);
        if (tier2) if (std.mem.indexOfScalar(u32, info.loop_heads, @intCast(pc))) |k| try loopCounter(&e, @intCast(pc), k);
        e.ctx = .{};
        try e.instruction(@intCast(pc));
        // A fast path with facts goes to a version of the next
        // instruction. Its generic code follows for the slow paths.
        if (bbv.fallsThrough(code.ins[pc].op) and pc + 1 < n) {
            const next = try e.edge(@intCast(pc + 1), e.ctx);
            if (next.id != labels[pc + 1].id) try s.jmp(next);
        }
    }
    try emitVersions(&e);
    // An unreachable instruction has no code, and no reachable code
    // jumps to it. Its label goes to a trap.
    var trap = false;
    for (labels) |lb| {
        if (s.isBound(lb)) continue;
        s.bind(lb);
        trap = true;
    }
    s.mark(marks.none);
    if (trap) try s.ud2();
    try e.emitColds();
    try e.emitStubs();
    try e.emitEpilogue();
    try s.finish();
}

test {
    _ = bbv;
}
