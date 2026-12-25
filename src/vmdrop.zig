//! When the bytecode drops the result of a call, so a command can keep an
//! owned list or dict owned, with no copy at the next write.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const interp = @import("interp/interp.zig");
const Interp = interp.Interp;
const Frame = interp.Frame;
const vm = @import("vm.zig");
const Code = vm.Code;
const Ins = vm.Ins;
const dict = @import("dict.zig");
const more = @import("more.zig");
const Value = @import("value.zig").Value;

/// Tells `dict` and `lset` that the bytecode drops the result of the
/// call (`x` 1 on `invoke`). A command with traces gets no hint, because
/// a trace runs a script before the command.
pub inline fn dropHint(it: *Interp, command: *const interp.Command, argv: []const Value, i: *const Ins) void {
    if (i.x != 1 or command.traces != null) return;
    switch (command.impl) {
        .native => |f| if (f == &dict.cmdDict or f == &more.cmdLset) {
            it.drop_argv = @intFromPtr(argv.ptr);
        },
        .proc => if (procDropped(it, command, i)) {
            it.drop_proc = @intFromPtr(argv.ptr);
        },
    }
}

/// True when the bytecode drops the result of the call of a proc at
/// `i`, so its body can keep an owned list owned (`tailDropped`). A
/// command trace or a step trace sees the result. The direct call of
/// the JIT (src/jit/call.zig) uses the same rule.
pub inline fn procDropped(it: *const Interp, command: *const interp.Command, i: *const Ins) bool {
    return i.x == 1 and command.traces == null and it.traces.hooks.items.len == 0;
}

/// True when the result of the instruction at `i` goes nowhere: a `pop`
/// comes next, or `ret` of a body whose result the caller drops.
pub inline fn appendDropped(f: *Frame, code: *const Code, i: *const Ins) bool {
    const next: [*]const Ins = @ptrCast(i);
    return next[1].op == .pop or tailDropped(f, code, i);
}

/// True for an `lset` whose result the proc returns at once (the next
/// instruction is `ret` of the body) when the caller drops the result
/// of the proc (`Frame.drop_code`). The cell can then keep its list
/// owned: the list on the stack goes to the caller, which pops it.
pub inline fn tailDropped(f: *Frame, code: *const Code, i: *const Ins) bool {
    if (f.drop_code != code) return false;
    const next: [*]const Ins = @ptrCast(i);
    return next[1].op == .ret;
}
