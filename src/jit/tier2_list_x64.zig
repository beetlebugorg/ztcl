//! `lset` and `lappend` of one value in a loop of tier 2 on x86-64: the
//! value goes straight into the buffer of a list that the cell of the slot
//! holds. Each check comes before the first write, and each other case is
//! a call of the helper of tier 1. `e` is the emitter of `tier2_x64.zig`.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const abi = @import("abi.zig");
const x64 = @import("x64.zig");
const Reg = x64.Reg;
const Error = @import("tier2_x64.zig").Error;

/// A scratch register for `lset_drop` and `lappend`, and whether it is
/// saved on the machine stack around them. With no free register it
/// is `rsi`, or `rdi` when the value of the top place is in `rsi`:
/// the value is read after the scratch register is written (#2688).
fn borrowReg(e: anytype, pc: u32) struct { Reg, bool } {
    if (e.freeReg(pc)) |r| return .{ r, false };
    const d = e.depth(pc);
    const top_in_rsi = e.p.kindAt(pc, d - 1) == .int and e.place(d - 1) == .rsi;
    return .{ if (top_in_rsi) .rdi else .rsi, true };
}

/// `lset_drop` on a cell that owns its list, with an integer index in
/// range, as in tier 1: the value goes to the buffer, and the marks of
/// a dict go. Each check comes before the first write. Each other case
/// is a call of the helper, as before.
pub fn lsetDrop(e: anytype, pc: u32) Error!bool {
    const s = e.s;
    const l = e.l;
    const i = e.code.ins[pc];
    const d = e.depth(pc);
    const index = e.p.kindAt(pc, d - 2);
    if (e.code.named or i.x != 0 or e.slotReg(i.a) != null or (index != .int and index != .any)) {
        try e.callOut(pc, .lset_drop, false);
        return false;
    }
    // Two scratch registers, `rax` and `rcx`, and the index: an index
    // of the kind `int` stays in its place, and one from the value
    // stack needs a third register.
    const t, const saved = if (index == .int) .{ e.place(d - 2), false } else borrowReg(e, pc);
    if (saved) try s.push(t);
    const slow_l = try e.slow(pc, if (saved) t else null);
    try e.cellPtr(i.a, .rax);
    try s.cmpMI8(.{ .base = .rax, .disp = @intCast(l.var_tag) }, @intCast(l.var_owned));
    try s.jcc(.ne, slow_l);
    try s.cmpMI8(.{ .base = .rax, .disp = @intCast(l.var_payload + l.value_tag) }, @intCast(l.tag_list));
    try s.jcc(.ne, slow_l);
    if (index != .int) {
        try s.cmpMI8(try e.stackAt(d - 2, l.value_tag), @intCast(l.tag_int));
        try s.jcc(.ne, slow_l);
        try s.movRM(t, try e.stackAt(d - 2, l.value_payload));
    }
    // A negative index is a large one here, and goes to the helper.
    try s.aluRM(.cmp, t, .{ .base = .rax, .disp = @intCast(l.var_payload + l.value_len) });
    try s.jcc(.ae, slow_l);
    // Each check passed. The marks of a dict go first, as the copy
    // of a value writes `rcx`.
    try s.movRM(.rcx, .{ .base = .rax, .disp = @intCast(l.var_payload + l.value_payload) });
    try s.movMI(try x64.at(.rcx, l.obj_dict_len), 0);
    try s.movMI(try x64.at(.rcx, l.obj_index), 0);
    try e.scale(.rax, t);
    try s.aluRM(.add, .rax, try x64.at(.rcx, l.obj_buf));
    if (e.p.kindAt(pc, d - 1) == .int) {
        try s.movMR(try x64.at(.rax, l.value_payload), e.place(d - 1));
        try s.movMI(try x64.at(.rax, l.value_len), 0);
        try s.movMI8(try x64.at(.rax, l.value_tag), @intCast(l.tag_int));
    } else if (e.p.kindAt(pc, d - 1) == .double) {
        try s.movsdMX(try x64.at(.rax, l.value_payload), e.xplace(d - 1));
        try s.movMI(try x64.at(.rax, l.value_len), 0);
        try s.movMI8(try x64.at(.rax, l.value_tag), @intCast(l.tag_double));
    } else {
        try e.copy(.rax, 0, abi.stack, @as(i64, d - 1) * l.value_size);
    }
    if (saved) try s.pop(t);
    return true;
}

/// `lappend` of one value to the list of a plain cell with room at
/// its end, or of a cell that owns its list when the result goes
/// nowhere. Each check comes before the first write. The slow path
/// is a call of the helper.
pub fn lappend(e: anytype, pc: u32) Error!bool {
    const s = e.s;
    const l = e.l;
    const i = e.code.ins[pc];
    const d = e.depth(pc);
    if (e.slotReg(i.a) != null) {
        try e.callOut(pc, .lappend, false);
        return false;
    }
    // Three scratch registers: `rax`, `rcx`, and one more.
    const t, const saved = borrowReg(e, pc);
    if (saved) try s.push(t);
    const slow_l = try e.slow(pc, if (saved) t else null);
    try e.cellPtr(i.a, .rax);
    try s.cmpMI8(.{ .base = .rax, .disp = @intCast(l.var_tag) }, @intCast(l.var_val));
    if (e.p.nextIs(e.code, e.targets, pc, .pop)) {
        // The result goes nowhere: a list that the cell owns grows in
        // place too and stays owned, as in `opLappend` (#2560).
        const plain_l = try s.newLabel();
        try s.jcc(.e, plain_l);
        try s.cmpMI8(.{ .base = .rax, .disp = @intCast(l.var_tag) }, @intCast(l.var_owned));
        try s.jcc(.ne, slow_l);
        s.bind(plain_l);
    } else try s.jcc(.ne, slow_l);
    try s.cmpMI8(.{ .base = .rax, .disp = @intCast(l.var_payload + l.value_tag) }, @intCast(l.tag_list));
    try s.jcc(.ne, slow_l);
    try s.movRM(t, .{ .base = .rax, .disp = @intCast(l.var_payload + l.value_len) });
    try s.movRM(.rcx, .{ .base = .rax, .disp = @intCast(l.var_payload + l.value_payload) });
    try s.aluRM(.cmp, t, try x64.at(.rcx, l.obj_used));
    try s.jcc(.ne, slow_l);
    try s.aluRM(.cmp, t, try x64.at(.rcx, l.obj_buf_len));
    try s.jcc(.ae, slow_l);
    // Each check passed. The value goes to the buffer, then `used`
    // and the length grow.
    try s.incM(try x64.at(.rcx, l.obj_used));
    try s.incM(.{ .base = .rax, .disp = @intCast(l.var_payload + l.value_len) });
    try e.scale(.rax, t);
    try s.aluRM(.add, .rax, try x64.at(.rcx, l.obj_buf));
    if (e.p.kindAt(pc, d - 1) == .int) {
        try s.movMR(try x64.at(.rax, l.value_payload), e.place(d - 1));
        try s.movMI(try x64.at(.rax, l.value_len), 0);
        try s.movMI8(try x64.at(.rax, l.value_tag), @intCast(l.tag_int));
    } else if (e.p.kindAt(pc, d - 1) == .double) {
        try s.movsdMX(try x64.at(.rax, l.value_payload), e.xplace(d - 1));
        try s.movMI(try x64.at(.rax, l.value_len), 0);
        try s.movMI8(try x64.at(.rax, l.value_tag), @intCast(l.tag_double));
    } else {
        try e.copy(.rax, 0, abi.stack, @as(i64, d - 1) * l.value_size);
    }
    if (saved) try s.pop(t);
    // The result is the list. The next `pop` drops it.
    if (e.p.nextIs(e.code, e.targets, pc, .pop)) return true;
    try e.cellPtr(i.a, .rax);
    try e.copy(abi.stack, @as(i64, d - 1) * l.value_size, .rax, l.var_payload);
    return true;
}
