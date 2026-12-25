//! The checks at the entry of a loop of tier 2 on x86-64, for the proofs of
//! the plan: the slots that the loop stores share no cell with the slots
//! that a proof reads, and each index of a proven `lindex` is in range. `e`
//! is the emitter of `tier2_x64.zig`. A failed check goes to tier 1.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const Reg = @import("x64.zig").Reg;
const Error = @import("tier2_x64.zig").Error;

/// The entry checks of the slots of `stored`: none of them reaches
/// the cell of a slot of `fixed`, else a store in the loop changes a
/// value that a proof of the plan holds fixed. A link to a link goes
/// to tier 1 too. It uses `rax` and `rcx`.
pub fn shared(e: anytype) Error!void {
    const s = e.s;
    for (e.p.stored) |w| {
        try e.slotCell(w, .rcx);
        try s.cmpMI8(.{ .base = .rcx, .disp = @intCast(e.l.var_tag) }, @intCast(e.l.var_link));
        try s.jcc(.e, e.head_exit);
        for (e.p.fixed) |f| {
            if (f == w) continue;
            try e.slotCell(f, .rax);
            try s.aluRR(.cmp, .rax, .rcx);
            try s.jcc(.e, e.head_exit);
        }
    }
}

/// The entry checks of the `lindex` with no bounds check: the list is
/// a plain list with `bound` items or more, and the counter is not
/// negative. A failed check goes to tier 1.
pub fn bounds(e: anytype) Error!void {
    const s = e.s;
    const l = e.l;
    for (e.p.bounded) |b| {
        if (e.boundedAt(b.pc) == null) continue;
        try e.cellPtr(b.list, .rax);
        try s.cmpMI8(.{ .base = .rax, .disp = @intCast(l.var_tag) }, @intCast(l.var_val));
        try s.jcc(.ne, e.head_exit);
        try s.cmpMI8(.{ .base = .rax, .disp = @intCast(l.var_payload + l.value_tag) }, @intCast(l.tag_list));
        try s.jcc(.ne, e.head_exit);
        const n: Reg = if (b.lit) blk: {
            try e.litInt(b.bound, .rcx);
            break :blk .rcx;
        } else e.slotReg(b.bound).?;
        try s.aluRM(.cmp, n, .{ .base = .rax, .disp = @intCast(l.var_payload + l.value_len) });
        try s.jcc(.g, e.head_exit);
        try s.aluRI(.cmp, e.slotReg(b.counter).?, 0);
        try s.jcc(.l, e.head_exit);
    }
}
