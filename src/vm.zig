//! The bytecode of the Tcl interpreter.
//!
//! `compileProc` turns the parsed body of a proc into a flat list of
//! instructions, one time. `run` executes the list on a small stack of
//! values. A local variable has a slot: its index in the frame.
//!
//! A command with an inline form starts with a `guard`. The guard checks
//! that the core commands are the original commands. When a script
//! renames or replaces one, the guard jumps to `eval_cmd`, and the
//! general path of the interpreter runs the command.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const vm_switch = @import("vm_switch.zig");
const switchFind = vm_switch.find;
const switchTable = vm_switch.makeTable;
pub const textHash = vm_switch.textHash;
const builtin = @import("builtin");
const interp = @import("interp/interp.zig");
const gc = @import("gc.zig");
const expr = @import("expr.zig");
const value = @import("value.zig");
const cmds = @import("cmds.zig");
const dict = @import("dict.zig");
const more = @import("more.zig");
const listcmd = @import("listcmd.zig");
const jit = @import("jit.zig");
const aot = @import("wasm_aot/rt.zig");

const Allocator = std.mem.Allocator;
const Value = value.Value;
const Interp = interp.Interp;
const Error = interp.Error;
const Cmd = interp.Cmd;
const Frame = interp.Frame;
const Var = interp.Var;
const Word = interp.Word;
const Part = interp.Part;
const Node = expr.Node;

pub const Op = enum(u8) {
    /// Pushes literal `a`.
    push,
    push_empty,
    pop,
    /// Pushes the value of slot `a`. With `x` 1, a list that the cell
    /// owns stays owned: an `access` reads the value at once, and no
    /// instruction between can run a script or write a cell.
    load,
    /// Writes the top of the stack to slot `a`. The value stays.
    store,
    /// Runs the read form `x` (`Access`) on the top values of the stack.
    access,
    /// Jumps to `a` when a core command changed. Uses one step of the compute limit.
    guard,
    /// Uses one step of the compute limit. A loop pass runs this.
    step,
    jump,
    /// Pops a condition. Jumps to `a` when it is false.
    jump_false,
    /// Pops a condition. Jumps to `a` when it is true.
    jump_true,
    /// Replaces the top of the stack with 0 or 1.
    to_bool,
    /// Calls command site `a` with the top `b` values as its words.
    invoke,
    /// Runs command site `a` on the general path.
    eval_cmd,
    /// Evaluates word `a` on the general path.
    word,
    /// Evaluates expression node `a` on the general path.
    node,
    /// Replaces the top `a` values with their joined string.
    concat,
    /// A binary operator. `x` is the operator.
    binary,
    /// A unary operator. `x` is the operator.
    unary,
    /// Makes the result of `expr`: a numeric string becomes a number.
    number_form,
    /// Adds the signed number `b` to slot `a`.
    incr,
    /// Adds the top of the stack to slot `a`. The sum replaces the top.
    incr_value,
    /// Appends the top of the stack to the list in slot `a`.
    lappend,
    /// Appends the top `x` values of the stack to the list in slot `a`,
    /// or with `x` 0 each item of the list at the top, as `{*}` does. A
    /// list that the cell owns stays owned (#2487).
    lappend_items,
    /// Ends the proc with the top of the stack.
    ret,
    /// Makes the top of the stack a list and pushes the index 0.
    foreach_init,
    /// Writes the next values to the slots of table `a`, or jumps to `b`.
    foreach_next,
    /// `store`, then `pop`.
    store_pop,
    /// `incr`, with no result on the stack.
    incr_drop,
    /// Pushes operator `x` of slot `a` and slot `b`.
    bin_vv,
    /// Pushes operator `x` of slot `a` and the integer literal `b`.
    bin_vi,
    /// Jumps to `c` when compare `x` of slot `a` and slot `b` is false.
    jf_vv,
    /// Jumps to `c` when compare `x` of slot `a` and literal `b` is false.
    jf_vi,
    /// `dict incr` (`x` 0) or `dict set` (`x` 1) on slot `a`, for command
    /// site `b`. The key, and the value of `dict set`, are on the stack.
    dict_update,
    /// `dict_update` with no result. The cell can then own the dict.
    dict_update_drop,
    /// Appends the top `b` values to the string in slot `a`.
    append,
    /// Jumps to `b` when the string form of the top of the stack equals
    /// literal `a`. The value stays on the stack.
    str_eq_jump,
    /// Takes the list on the top of the stack and writes its items to the
    /// slots of table `a`. The top becomes the list of the items left.
    lassign,
    /// `lassign` with no result: the list leaves the stack.
    lassign_drop,
    /// `lset` on slot `a` with `x + 1` index words and the value on the
    /// stack, for command site `b`. The result is the new list.
    lset,
    /// `lset` with no result. The cell then owns the list.
    lset_drop,
    /// `set x [lreplace $x ...]` or `set x [linsert $x ...]` on slot `a`,
    /// also with `[K $x [set x {}]]` in place of `$x`: the `x` words
    /// after the list are on the stack. `b` is the site of the inner
    /// command and `c` the site of `set`. The result is the new list
    /// (`opLsplice`, #1657).
    lsplice,
    /// `lsplice` with no result. The cell then owns the list.
    lsplice_drop,
    /// Before a list read of slot `a` (`llength`, `lindex`, `dict get`,
    /// `dict exists`, `dict size`): a plain cell with text that is a list
    /// gets the list, with the text as its string form (`opListShimmer`,
    /// #284). No stack change.
    list_shimmer,
    /// Pops a value and appends it to the list of `lmap` below the
    /// `foreach` state.
    lmap_add,
    /// `set name(index) value` on the array in slot `a`, with the index
    /// and the value on the stack. The value replaces the index.
    store_elem,
    /// `$name(index)` of the array in slot `a`, with the index on the
    /// stack: the element replaces the index.
    load_elem,
    /// Runs the probes of line `a` of the proc body (`probe.zig`). Line
    /// 0 is the entry. Uses no compute unit and changes no value.
    probe,
    /// `info exists name` of slot `a`: pushes 1 when the variable is
    /// there, 0 when it is not. Reads no trace.
    var_exists,
    /// `global name` in a proc body: makes slot `a` a link to the global
    /// variable with the name of slot `a` (`Interp.linkGlobalSlot`). No
    /// stack change.
    global_link,
    /// The built-in function `x` (`expr.Func`) of `expr` on the `a`
    /// values on the stack: pops them and pushes the result. The parser
    /// made the call a built-in only when no script replaced the
    /// function, as for the `func` node.
    mathfunc,
    /// `foreach` and `lmap` with `a` lists (2 or more): pops the top `a`
    /// values, makes each a list, and pushes the list of these lists and
    /// the pass 0.
    foreach_init_lists,
    /// Writes the values of the next pass to the slots of table `a`, or
    /// jumps to `b`. The table has the count of lists, then for each list
    /// its count of variables and their slots. `x` is 1 for `lmap`.
    foreach_next_lists,
    /// `lindex` with `a` indexes (2 to `max_indexes`): pops the list and
    /// the indexes and pushes the item.
    lindex_multi,
    /// `lindex` of a variable with indexes that are variables or
    /// literals: table `a` has the slot of the list, then for each index
    /// its slot, or `lit_bit` and the literal. Pushes the item.
    lindex_slots,
    /// The first of `b` checks in a row (`b` 2 or more): each instruction
    /// from here to `pc + b - 1` is a `step` or a `guard`, and the others
    /// stay in their places. With `x` 1, the first check is a `guard`
    /// with its cold block at `a`; with `x` 0 it is a `step`. When the
    /// epoch is current, the compute limit has `b` units, and the memory
    /// count is below its trip point, the instruction uses `b` compute
    /// units and goes to `pc + b`. Else it runs the first check alone and
    /// goes to `pc + 1`.
    guard_n,
};

/// The `x` of a `load` that peeks (`loadSlow`): an owned list stays
/// owned.
pub const load_peek: u8 = 1;
/// The `x` of a `load` that peeks after the work of `list_shimmer` on the
/// cell: one instruction in place of two for each inline `lindex`,
/// `llength`, and `dict get` of a variable (#2560). A cell whose value
/// is a list or a number has no such work, so the JIT copies it inline.
pub const load_shimmer: u8 = 2;

/// The mark of a literal in the table of `lindex_slots`.
pub const lit_bit: u32 = 1 << 31;

/// One instruction in 12 bytes. `c` has 16 bits: it is the target of
/// `jf_vv` and `jf_vi`, the outer site of `lsplice`, or the table of a
/// `str_eq_jump`. A compile that needs more bits runs again with no
/// such form (`Compiler.wide`). The third operand of 32 bits made each
/// instruction 16 bytes, and only a few of them use it (#2555). `b`
/// stays at the offset 8, where the JIT reads the step of `incr`.
pub const Ins = extern struct {
    op: Op,
    x: u8 = 0,
    c: u16 = 0,
    a: u32 = 0,
    b: u32 = 0,
};

const no_target = std.math.maxInt(u32);

/// A part of the instructions that belongs to a command or a loop: 16
/// bytes. `ref` is the command for the error trace, or the address of
/// the `LoopRange` of a loop body with its low bit set. Most ranges are of a
/// command, so the fields of a loop take no room in them: 48 bytes for
/// each range were 7% of the live bytes of a compiled script (#2534).
pub const Range = struct {
    start: u32,
    end: u32,
    ref: usize = 0,

    pub fn ofCmd(start: u32, end: u32, c: *Cmd) Range {
        return .{ .start = start, .end = end, .ref = @intFromPtr(c) };
    }

    pub fn ofLoop(start: u32, end: u32, l: *LoopRange) Range {
        return .{ .start = start, .end = end, .ref = @intFromPtr(l) | 1 };
    }

    /// The command of the range, or null for a loop body.
    pub fn cmd(r: Range) ?*Cmd {
        if (r.ref & 1 != 0) return null;
        return @ptrFromInt(r.ref);
    }

    /// The loop of the range. A range of a command has no target.
    pub fn info(r: Range) *LoopRange {
        if (r.ref & 1 == 0) return @constCast(&no_loop);
        return @ptrFromInt(r.ref & ~@as(usize, 1));
    }
};

/// The targets of `break` and `continue` in a loop body, and its context.
pub const LoopRange = struct {
    brk: u32 = no_target,
    cont: u32 = no_target,
    depth: u32 = 0,
    /// The loop of a body that Tcl does not compile outside a proc, with
    /// its command in `loop`. An error that leaves the body gets the
    /// context line of the general command (`cmds.bodyContext`).
    ctx: enum(u8) { none, foreach, lmap, dict_for, while_body, for_body, for_start, for_next, if_body } = .none,
    loop: ?*Cmd = null,
    /// The word of `loop` with the body, for `if_body`.
    word: u32 = 0,
};

const no_loop: LoopRange = .{};

pub const Code = struct {
    ins: []const Ins,
    lits: []const Value,
    sites: []const *Cmd,
    words: []const *const Word,
    nodes: []const *const Node,
    tables: []const []const u32,
    /// Inner ranges come first.
    ranges: []const Range,
    /// The name of each slot. The parameters come first.
    names: []const []const u8,
    max_stack: u32,
    /// The slots that the call makes before the body runs.
    params: u32,
    /// True for a script outside a proc body. Its slots are names, and
    /// each name has a hint for the search in the current frame.
    named: bool = false,
    hints: []u32 = &.{},
    /// The compiled function (`jit.Fn`), valid only when `jit_gen` equals
    /// the generation of the JIT state of the interpreter.
    jit: ?*anyopaque = null,
    jit_gen: u64 = 0,
    /// The calls of the code before the JIT compiles it.
    jit_calls: u32 = 0,
    jit_state: enum(u8) { untried, failed, ready } = .untried,
    /// The proc of a body with `probe` instructions. The JIT does not
    /// compile such a body.
    probed: ?*interp.Proc = null,
    /// A body of the top level of the program of the debugger, with a
    /// `probe` instruction at each line (`probe.topBase`).
    probe_top: bool = false,
    /// The code of the same script for a caller that drops its result,
    /// such as the body of a loop (`compileDropped`).
    dropped: ?*Code = null,
};

// ---- The guard ----

const inline_names = [_][]const u8{
    "set",     "incr",   "expr",     "if",       "while",   "for",
    "foreach", "return", "break",    "continue", "lappend", "dict",
    "append",  "lindex", "llength",  "string",   "switch",  "lassign",
    "lset",    "lmap",   "lreplace", "linsert",  "info",    "lrange",
    "global",
};

/// The read forms of the `access` instruction.
/// `lrange_assign` is `lrange` before a `lassign_drop`: the interpreter
/// writes the items of the range to the slots of the `lassign_drop`, with
/// no new list, and steps over it (#2487). The JIT runs it too, and then
/// runs the `lassign_drop`, which has no work (#2534).
pub const Access = enum(u8) { llength, lindex, string_length, string_index, dict_get, dict_exists, dict_size, lrange, lrange_assign };

/// True when each inlined name is the original core command, in the
/// global namespace, and the current namespace reaches no other command
/// of the same name. Runs one time for each change of the epoch, and
/// one time after each change of the namespace while a namespace has a
/// command with an inlined name (`Interp.setNs`).
///
/// The check has two parts. The global part does one lookup for each
/// inlined name, and runs one time for each epoch (`base_epoch`). The
/// part of the namespace runs only when the command table has a key in
/// a namespace with an inlined name. It looks up each inlined name in
/// the current namespace and in each namespace of its path, the same
/// places as the lookup of a command (`Interp.resolveKey`). A command
/// such as `::foo::string` thus turns off the inline forms only for code
/// that runs in `::foo`, or in a namespace with `::foo` in its path.
fn recheck(it: *Interp) bool {
    if (it.unsafe_epoch == it.epoch or it.ns_unsafe_epoch == it.epoch) return false;
    if (it.base_epoch != it.epoch) {
        if (!baseSafe(it)) {
            it.unsafe_epoch = it.epoch;
            return false;
        }
        it.base_epoch = it.epoch;
    }
    if (it.commands.shadowCount() != 0 and shadowReached(it)) {
        it.ns_unsafe_epoch = it.epoch;
        return false;
    }
    it.safe_epoch = it.epoch;
    return true;
}

/// The global part of `recheck`.
fn baseSafe(it: *Interp) bool {
    if (it.traces.strict != 0 or it.no_inline) return false;
    inline for (inline_names) |name| {
        const c = it.commands.get(name);
        const original = c != null and c.?.impl == .native and c.?.impl.native == comptime cmds.coreFn(name).?;
        if (!original) {
            // The one inline form of `info` is `info exists`. A change of
            // the map of the ensemble `info` that keeps its `exists`, such
            // as the `loaded` of ztk, keeps each inline form. Else each
            // loop of the program ran on the general path, and a precise
            // build then reached no collection in a loop (ztcl#2316).
            if (comptime !std.mem.eql(u8, name, "info")) return false;
            if (c == null or !@import("ns.zig").keepsInfoExists(it, c.?)) return false;
        }
    }
    return true;
}

/// True when the current namespace, or a namespace of its path, has a
/// command with an inlined name. The interpreter keeps the last two
/// results (`Interp.shadow_seen`).
fn shadowReached(it: *Interp) bool {
    if (it.ns.len == 0 and it.spaces.path_count == 0) return false;
    for (&it.shadow_seen) |*e| {
        if (e.epoch == it.epoch and e.len == it.ns.len and e.ns == it.ns.ptr) return e.reached;
    }
    const reached = findShadow(it);
    it.shadow_seen[it.shadow_next] = .{ .ns = it.ns.ptr, .len = it.ns.len, .epoch = it.epoch, .reached = reached };
    it.shadow_next +%= 1;
    return reached;
}

/// `shadowReached` with no cache.
fn findShadow(it: *Interp) bool {
    if (it.ns.len != 0 and spaceShadows(it, it.ns)) return true;
    if (it.nsPath(it.ns)) |path| {
        for (path) |space| if (space.len != 0 and spaceShadows(it, space)) return true;
    }
    return false;
}

const longest_inline = blk: {
    var n: usize = 0;
    for (inline_names) |name| n = @max(n, name.len);
    break :blk n;
};

/// True when the namespace `space` has a command with an inlined name.
/// A name too long for the buffer counts as a shadow.
fn spaceShadows(it: *Interp, space: []const u8) bool {
    var buf: [256]u8 = undefined;
    if (space.len + 2 + longest_inline > buf.len) return true;
    @memcpy(buf[0..space.len], space);
    buf[space.len] = ':';
    buf[space.len + 1] = ':';
    const at = space.len + 2;
    inline for (inline_names) |name| {
        @memcpy(buf[at..][0..name.len], name);
        const key = buf[0 .. at + name.len];
        if (it.commands.get(key)) |c| {
            if (interp.Commands.shadowOf(key, c)) return true;
        }
    }
    return false;
}

/// The inlined names as a table that compares only the names of the
/// same length.
const inline_table = blk: {
    var pairs: [inline_names.len]struct { []const u8 } = undefined;
    for (inline_names, 0..) |n, k| pairs[k] = .{n};
    break :blk std.StaticStringMap(void).initComptime(pairs);
};

/// For each byte, a bit for each length of an inlined name that ends
/// with the byte.
pub const inline_lens: [256]u16 = blk: {
    var t: [256]u16 = @splat(0);
    for (inline_names) |n| t[n[n.len - 1]] |= 1 << n.len;
    break :blk t;
};

pub fn isInlineName(s: []const u8) bool {
    return inline_table.has(s);
}

// ---- The compiler ----

const max_nest = 64;
/// The most parts of a word that `append` joins with no temporary.
const max_append = 8;
/// The most lists of a compiled `foreach` or `lmap`
/// (`foreach_init_lists`). A command with more runs the general command.
pub const max_lists = 64;
/// The most indexes of a compiled `lindex` (`lindex_multi`).
pub const max_indexes = 16;
/// The most index words of a compiled `lset`.
pub const max_lset = 8;
/// The most words after the list of a compiled `set x [lreplace $x ...]`
/// or `set x [linsert $x ...]` (`lsplice`).
pub const max_splice = 16;

const Loop = struct {
    body_depth: u32,
    breaks: std.ArrayList(u32) = .empty,
    conts: std.ArrayList(u32) = .empty,
    /// In the `next` script of `for`, `continue` leaves the loop.
    in_next: bool = false,
};

/// The general path of an inline form. It goes after the end of the
/// code, so the hot path has no jump over it.
const Cold = struct {
    guard: u32,
    site: u32,
    back: u32,
    /// The hot path dropped the result, so the cold block drops it too.
    drop: bool = false,
};

/// Tests only: false makes code with no `guard_n`, to compare the two.
pub var join_checks = true;

/// Makes the first instruction of each run of two or more `step` and
/// `guard` instructions a `guard_n` for the run. The instructions keep
/// their places, so each jump target, range, and cold block stays.
fn joinChecks(ins: []Ins) void {
    var pc: usize = 0;
    while (pc < ins.len) {
        if (!isCheck(ins[pc].op)) {
            pc += 1;
            continue;
        }
        var end = pc + 1;
        while (end < ins.len and isCheck(ins[end].op)) end += 1;
        if (end - pc >= 2 and end < ins.len) {
            const first = ins[pc];
            ins[pc] = .{ .op = .guard_n, .x = @intFromBool(first.op == .guard), .a = first.a, .b = @intCast(end - pc) };
        }
        pc = end;
    }
}

/// True for an instruction that `guard_n` can count: `step` or `guard`.
pub fn isCheck(op: Op) bool {
    return op == .step or op == .guard;
}

const Compiler = struct {
    it: *Interp,
    /// True for the second compile of a script whose first compile had
    /// a `c` operand over 16 bits (`Ins`): no form with `c` then.
    wide: bool = false,
    /// Set when a `c` operand does not fit in 16 bits.
    too_wide: bool = false,
    /// The scratch memory of the compile, outside the heap: its lists grow
    /// there, and `Code` gets an exact copy of each (`keepParts`), so a
    /// compile leaves no garbage between the blocks that it keeps (#2534).
    a: Allocator,
    /// The heap, for the literals: a literal is a value that the collector
    /// must see while the compile runs.
    keep: Allocator,
    /// The allocator of the lists of `Code` while they grow: an outgrown
    /// buffer goes back at once, and `freeLists` frees the rest.
    big: Allocator,
    ins: std.ArrayList(Ins) = .empty,
    lits: std.ArrayList(Value) = .empty,
    sites: std.ArrayList(*Cmd) = .empty,
    words: std.ArrayList(*const Word) = .empty,
    nodes: std.ArrayList(*const Node) = .empty,
    tables: std.ArrayList([]const u32) = .empty,
    ranges: std.ArrayList(Range) = .empty,
    names: std.ArrayList([]const u8) = .empty,
    loops: std.ArrayList(*Loop) = .empty,
    depth: u32 = 0,
    max: u32 = 1,
    nest: u32 = 0,
    /// The code runs in a frame that the compiler does not know.
    named: bool = false,
    colds: std.ArrayList(Cold) = .empty,
    /// The last address that a jump goes to.
    label: u32 = no_target,
    /// The command that compiles now is the last command of an arm of
    /// an `if` or a `switch` whose result no code reads. An inline
    /// `lset` or `lassign` then drops its result itself.
    arm_drop: bool = false,
    /// The result of the command that compiles now is dropped.
    dropped: bool = false,
    /// The lines of the body with a probe, and the line in the body of
    /// line 1 of the script that compiles now. `bases` has that line for
    /// each nested script that an inline form compiles.
    probe_lines: []const u32 = &.{},
    line_base: u32 = 1,
    /// The line of the command that compiles now. A command in it on
    /// the same line gets no second probe.
    outer_line: u32 = 0,
    bases: std.AutoHashMapUnmanaged(*interp.Script, u32) = .empty,

    fn here(c: *Compiler) u32 {
        return @intCast(c.ins.items.len);
    }

    fn emit(c: *Compiler, i: Ins) Allocator.Error!u32 {
        const at = c.here();
        try c.ins.append(c.big, i);
        return at;
    }

    fn push(c: *Compiler, n: u32) void {
        c.depth += n;
        c.max = @max(c.max, c.depth);
    }

    fn patch(c: *Compiler, at: u32) void {
        const i = &c.ins.items[at];
        if (i.op == .jf_vv or i.op == .jf_vi) {
            const to = c.here();
            if (to > std.math.maxInt(u16)) c.too_wide = true;
            i.c = @truncate(to);
        } else i.a = c.here();
        c.label = c.here();
    }

    /// Drops the top of the stack. A `set` or an `incr` just before it
    /// becomes the form with no result.
    fn emitPop(c: *Compiler) Allocator.Error!void {
        c.depth -= 1;
        const n = c.ins.items.len;
        if (n > 0 and c.label != c.here() and c.colds.items.len > 0) {
            const cold = &c.colds.items[c.colds.items.len - 1];
            const last = &c.ins.items[n - 1];
            if (cold.back == c.here() and (last.op == .store or last.op == .incr or last.op == .dict_update or last.op == .lassign or last.op == .lset or last.op == .lsplice)) {
                last.op = switch (last.op) {
                    .store => .store_pop,
                    .incr => .incr_drop,
                    .lassign => blk: {
                        c.fuseRange(n - 1);
                        break :blk .lassign_drop;
                    },
                    .lset => .lset_drop,
                    .lsplice => .lsplice_drop,
                    else => .dict_update_drop,
                };
                cold.drop = true;
                return;
            }
        }
        // The command of an `invoke` just before the pop can keep the
        // ownership of the variable that it writes.
        if (n > 0 and c.label != c.here() and c.ins.items[n - 1].op == .invoke) c.ins.items[n - 1].x = 1;
        _ = try c.emit(.{ .op = .pop });
    }

    /// Adds the cold blocks after the last instruction.
    fn finish(c: *Compiler) Allocator.Error!void {
        for (c.colds.items) |cold| {
            c.ins.items[cold.guard].a = c.here();
            _ = try c.emit(.{ .op = .eval_cmd, .x = 1, .a = cold.site, .b = cold.guard });
            if (cold.drop) _ = try c.emit(.{ .op = .pop });
            _ = try c.emit(.{ .op = .jump, .a = cold.back });
        }
        if (!builtin.is_test or join_checks) joinChecks(c.ins.items);
    }

    /// The slot of a plain variable node, or null.
    fn varNode(c: *Compiler, n: *const Node) Allocator.Error!?u32 {
        if (n.* != .variable or n.variable.index != null or !plain(n.variable.name)) return null;
        return try c.slot(n.variable.name);
    }

    fn isVarNode(n: *const Node) bool {
        return n.* == .variable and n.variable.index == null and plain(n.variable.name);
    }

    fn isIntNode(n: *const Node) bool {
        return n.* == .constant and n.constant == .int;
    }

    fn intLit(c: *Compiler, n: *const Node) Allocator.Error!u32 {
        try c.lits.append(c.keep, n.constant);
        return @intCast(c.lits.items.len - 1);
    }

    /// Adds a table of slots and gives its index. A command takes the index
    /// here, before it compiles its words: a nested command in a word adds
    /// tables of its own, so the last table is not the table of the command
    /// after that (ztcl#1230).
    fn freeLists(c: *Compiler) void {
        c.ins.deinit(c.big);
        c.tables.deinit(c.big);
        c.sites.deinit(c.big);
        c.names.deinit(c.big);
        c.words.deinit(c.big);
        c.nodes.deinit(c.big);
        for (c.ranges.items) |r| if (r.cmd() == null) c.big.destroy(r.info());
        c.ranges.deinit(c.big);
        c.colds.deinit(c.big);
        c.loops.deinit(c.big);
    }

    /// An exact copy of each table on the heap, for `Code`.
    fn keepTables(c: *Compiler, a: Allocator) Allocator.Error![]const []const u32 {
        const out = try a.alloc([]const u32, c.tables.items.len);
        for (out, c.tables.items) |*o, t| o.* = try a.dupe(u32, t);
        return out;
    }

    fn addTable(c: *Compiler, table: []const u32) Allocator.Error!u32 {
        try c.tables.append(c.big, table);
        return @intCast(c.tables.items.len - 1);
    }

    /// Emits a binary operator on a variable and a variable or an
    /// integer literal. Returns false for other operands.
    fn fusedBinary(c: *Compiler, op: expr.BinOp, x: *const Node, y: *const Node) Allocator.Error!bool {
        if (!isVarNode(x) or !(isVarNode(y) or isIntNode(y))) return false;
        const a = (try c.varNode(x)).?;
        if (isVarNode(y)) {
            _ = try c.emit(.{ .op = .bin_vv, .x = @backingInt(op), .a = a, .b = (try c.varNode(y)).? });
        } else {
            _ = try c.emit(.{ .op = .bin_vi, .x = @backingInt(op), .a = a, .b = try c.intLit(y) });
        }
        c.push(1);
        return true;
    }

    /// Compiles a condition and a jump for the false case. Returns the
    /// address of the jump for `patch`. The stack depth stays the same.
    fn jumpFalse(c: *Compiler, n: *const Node) Error!u32 {
        if (n.* == .binary) {
            const b = n.binary;
            const compare = switch (b.op) {
                .lt, .gt, .le, .ge, .eq, .ne => true,
                else => false,
            };
            if (compare and !c.wide and isVarNode(b.a) and (isVarNode(b.b) or isIntNode(b.b))) {
                const a = (try c.varNode(b.a)).?;
                if (isVarNode(b.b)) {
                    return c.emit(.{ .op = .jf_vv, .x = @backingInt(b.op), .a = a, .b = (try c.varNode(b.b)).? });
                }
                return c.emit(.{ .op = .jf_vi, .x = @backingInt(b.op), .a = a, .b = try c.intLit(b.b) });
            }
        }
        try c.compileNode(n);
        const at = try c.emit(.{ .op = .jump_false });
        c.depth -= 1;
        return at;
    }

    fn site(c: *Compiler, cmd: *Cmd) Allocator.Error!u32 {
        try c.sites.append(c.big, cmd);
        return @intCast(c.sites.items.len - 1);
    }

    fn lit(c: *Compiler, v: Value) Allocator.Error!void {
        try c.lits.append(c.keep, v);
        _ = try c.emit(.{ .op = .push, .a = @intCast(c.lits.items.len - 1) });
        c.push(1);
    }

    fn slot(c: *Compiler, name: []const u8) Allocator.Error!u32 {
        for (c.names.items, 0..) |n, i| if (std.mem.eql(u8, n, name)) return @intCast(i);
        try c.names.append(c.big, name);
        return @intCast(c.names.items.len - 1);
    }

    fn plain(name: []const u8) bool {
        return name.len > 0 and std.mem.indexOfAny(u8, name, "(:") == null;
    }

    fn fallbackWord(c: *Compiler, w: *const Word) Allocator.Error!void {
        try c.words.append(c.big, w);
        _ = try c.emit(.{ .op = .word, .a = @intCast(c.words.items.len - 1) });
        c.push(1);
    }

    fn simplePart(p: *const Part) bool {
        return switch (p.*) {
            .lit, .script => true,
            .variable => |v| plain(v.name) and (v.index == null or simpleIndex(v.index.?)),
        };
    }

    /// The index of an element that compiles: literals, scalars, and
    /// scripts, with no element inside.
    fn simpleIndex(parts: []const Part) bool {
        for (parts) |*p| switch (p.*) {
            .lit, .script => {},
            .variable => |v| if (v.index != null or !plain(v.name)) return false,
        };
        return parts.len > 0;
    }

    fn allSimple(parts: []const Part) bool {
        for (parts) |*p| if (!simplePart(p)) return false;
        return true;
    }

    fn compilePart(c: *Compiler, p: *const Part) Error!void {
        switch (p.*) {
            .lit => |s| try c.lit(.{ .str = s }),
            .variable => |v| {
                if (v.index) |parts| return c.compileElem(v.name, parts);
                _ = try c.emit(.{ .op = .load, .a = try c.slot(v.name) });
                c.push(1);
            },
            .script => |s| try c.compileScript(s),
        }
    }

    /// `$name(index)`: the index, then `load_elem` on the slot of the
    /// array. `simpleIndex` holds for the parts.
    fn compileElem(c: *Compiler, name: []const u8, parts: []const Part) Error!void {
        for (parts) |*p| try c.compilePart(p);
        if (parts.len > 1) {
            _ = try c.emit(.{ .op = .concat, .a = @intCast(parts.len) });
            c.depth -= @intCast(parts.len);
            c.push(1);
        }
        _ = try c.emit(.{ .op = .load_elem, .a = try c.slot(name) });
    }

    fn compileWord(c: *Compiler, w: *const Word) Error!void {
        if (c.nest >= max_nest) return c.fallbackWord(w);
        switch (w.kind) {
            // In 9.1, a literal word with the text of a double is the
            // double: the string form is the same text, and a list such as
            // `lrepeat $n 0.0` then has doubles for the kinds of tier 2.
            .lit => |v| try c.lit(if (v == .str) if (canonicalDouble(c.it, v.str)) |d| .{ .double = d } else v else v),
            .single => |*p| {
                if (!simplePart(p)) return c.fallbackWord(w);
                try c.compilePart(p);
            },
            .multi => |parts| {
                for (parts) |*p| if (!simplePart(p)) return c.fallbackWord(w);
                for (parts) |*p| try c.compilePart(p);
                _ = try c.emit(.{ .op = .concat, .a = @intCast(parts.len) });
                c.depth -= @intCast(parts.len);
                c.push(1);
            },
        }
    }

    fn compileScript(c: *Compiler, s: *interp.Script) Error!void {
        return c.compileScriptAs(s, .used);
    }

    /// `used`: the code reads the result of the script. `pop`: a `pop`
    /// follows the script. `arm`: the script is an arm of a command
    /// whose result is dropped.
    const ScriptUse = enum { used, pop, arm };

    fn compileScriptAs(c: *Compiler, s: *interp.Script, use: ScriptUse) Error!void {
        c.nest += 1;
        defer c.nest -= 1;
        const base = c.line_base;
        defer c.line_base = base;
        if (probe_on and c.probe_lines.len != 0) {
            if (c.bases.get(s)) |b| c.line_base = b;
        }
        if (s.cmds.len == 0) {
            _ = try c.emit(.{ .op = .push_empty });
            c.push(1);
            return;
        }
        for (s.cmds, 0..) |*cmd, i| {
            if (i > 0) try c.emitPop();
            const last = i + 1 == s.cmds.len;
            c.dropped = !last or use != .used;
            c.arm_drop = last and use == .arm;
            try c.compileCmd(cmd);
        }
    }

    /// The use of the arms of the command that compiles now.
    fn armUse(c: *Compiler) ScriptUse {
        return if (c.dropped) .arm else .used;
    }

    /// Ends an inline `lset` or `lassign` that dropped its result: the
    /// cold block drops the result of the general command too, and an
    /// empty string stands for the result.
    fn armDropped(c: *Compiler) Allocator.Error!void {
        c.colds.items[c.colds.items.len - 1].drop = true;
        _ = try c.emit(.{ .op = .push_empty });
    }

    fn compileNode(c: *Compiler, n: *const Node) Error!void {
        if (c.nest >= max_nest) return c.fallbackNode(n);
        c.nest += 1;
        defer c.nest -= 1;
        switch (n.*) {
            .constant => |v| try c.lit(v),
            .variable => |r| {
                if (!plain(r.name)) return c.fallbackNode(n);
                if (r.index) |parts| {
                    if (!simpleIndex(parts)) return c.fallbackNode(n);
                    return c.compileElem(r.name, parts);
                }
                _ = try c.emit(.{ .op = .load, .a = try c.slot(r.name) });
                c.push(1);
            },
            .script => |s| try c.compileScript(s),
            .unary => |*u| {
                try c.compileNode(u.a);
                _ = try c.emit(.{ .op = .unary, .x = @backingInt(u.op) });
            },
            .binary => |*b| switch (b.op) {
                .land, .lor => {
                    try c.compileNode(b.a);
                    const short = try c.emit(.{ .op = if (b.op == .land) .jump_false else .jump_true });
                    c.depth -= 1;
                    try c.compileNode(b.b);
                    _ = try c.emit(.{ .op = .to_bool });
                    const end = try c.emit(.{ .op = .jump });
                    c.patch(short);
                    c.depth -= 1;
                    try c.lit(.{ .int = @intFromBool(b.op == .lor) });
                    c.patch(end);
                },
                else => {
                    if (try c.fusedBinary(b.op, b.a, b.b)) return;
                    try c.compileNode(b.a);
                    try c.compileNode(b.b);
                    _ = try c.emit(.{ .op = .binary, .x = @backingInt(b.op) });
                    c.depth -= 1;
                },
            },
            .ternary => |*t| {
                try c.compileNode(t[0]);
                const other = try c.emit(.{ .op = .jump_false });
                c.depth -= 1;
                try c.compileNode(t[1]);
                const end = try c.emit(.{ .op = .jump });
                c.patch(other);
                c.depth -= 1;
                try c.compileNode(t[2]);
                c.patch(end);
            },
            .func => |*fc| {
                // The arguments as bytecode and one instruction for the
                // function: no tree walk for each run, and the JIT sees
                // the call.
                if (fc.args.len == 0 or fc.args.len > 64) return c.fallbackNode(n);
                for (fc.args) |arg| try c.compileNode(arg);
                _ = try c.emit(.{ .op = .mathfunc, .a = @intCast(fc.args.len), .x = @intCast(@backingInt(fc.f)) });
                c.depth -= @intCast(fc.args.len);
                c.push(1);
            },
            .parts, .call => try c.fallbackNode(n),
        }
    }

    fn fallbackNode(c: *Compiler, n: *const Node) Allocator.Error!void {
        try c.nodes.append(c.big, n);
        _ = try c.emit(.{ .op = .node, .a = @intCast(c.nodes.items.len - 1) });
        c.push(1);
    }

    /// The parsed expression of a literal word, or null when it does not
    /// parse. The error then comes from the general path, at run time.
    fn exprNode(c: *Compiler, cmd: *Cmd, i: usize) Error!?*Node {
        if (cmd.cache[i].getExpr()) |n| return n;
        const it = c.it;
        const r, const code, const line = .{ it.result, it.err.code, it.err.line };
        const text = try it.str(cmd.words[i].kind.lit);
        const n = expr.compile(it, text) catch |e| {
            if (e == error.OutOfMemory) return e;
            it.result, it.err.code, it.err.line = .{ r, code, line };
            return null;
        };
        cmd.cache[i].setExpr(n);
        return n;
    }

    fn bodyScript(c: *Compiler, cmd: *Cmd, i: usize) Error!?*interp.Script {
        const s = try c.bodyScriptOf(cmd, i) orelse return null;
        if (probe_on and c.probe_lines.len != 0) {
            const at = c.line_base + cmd.line - 1;
            try c.bases.put(@import("probe.zig").embedderAlloc(c.it), s, at + cmd.words[i].line - cmd.line);
        }
        return s;
    }

    /// Parses each literal word with a space, a semicolon, or a newline
    /// as a script, and the scripts in it, so that each gets its line in
    /// the body (`bases`). A general command such as `catch` runs such a
    /// script with `evalScript`, and `compileNamed` then puts the probes
    /// in it. A word that is not a script gets a parsed form that no
    /// code runs.
    fn walk(c: *Compiler, s: *interp.Script, depth: u32) Error!void {
        if (depth > 64) return;
        const base = c.line_base;
        defer c.line_base = base;
        if (c.bases.get(s)) |b| c.line_base = b;
        for (s.cmds) |*cmd| {
            for (cmd.words, 0..) |w, i| {
                if (i == 0 or w.kind != .lit or w.kind.lit != .str) continue;
                if (std.mem.indexOfAny(u8, w.kind.lit.str, " \n;") == null) continue;
                const inner = try c.bodyScript(cmd, i) orelse continue;
                try c.walk(inner, depth + 1);
            }
        }
    }

    fn bodyScriptOf(c: *Compiler, cmd: *Cmd, i: usize) Error!?*interp.Script {
        if (cmd.cache[i].getScript()) |s| return s;
        const it = c.it;
        const r, const code, const line = .{ it.result, it.err.code, it.err.line };
        const text = try it.str(cmd.words[i].kind.lit);
        const s = it.compile(text) catch |e| {
            if (e == error.OutOfMemory) return e;
            it.result, it.err.code, it.err.line = .{ r, code, line };
            return null;
        };
        cmd.cache[i].setScript(s);
        s.own(cmd, i);
        return s;
    }

    fn compileCmd(c: *Compiler, cmd: *Cmd) Error!void {
        const outer = c.outer_line;
        defer c.outer_line = outer;
        if (probe_on and c.probe_lines.len != 0) {
            const line = c.line_base + cmd.line - 1;
            if (line != outer and @import("probe.zig").wantsLine(c.probe_lines, line)) _ = try c.emit(.{ .op = .probe, .a = line });
            c.outer_line = line;
        }
        if (cmd.has_expand) {
            if (c.nest < max_nest and try c.compileLappendExpand(cmd)) return;
            _ = try c.emit(.{ .op = .eval_cmd, .a = try c.site(cmd) });
            c.push(1);
            return;
        }
        if (c.nest < max_nest and cmd.words.len > 0 and cmd.words[0].kind == .lit and cmd.words[0].kind.lit == .str) {
            if (try c.compileInline(cmd, cmd.words[0].kind.lit.str)) return;
        }
        const start = c.here();
        const base = c.depth;
        // The last command of an arm whose result the command of the arm
        // drops, such as `lset` at the end of the body of an `if` in a
        // loop, keeps the ownership of its variable as before a `pop`.
        // A script in a word sets `arm_drop` again, so it is read first.
        const drop = c.arm_drop;
        for (cmd.words) |*w| try c.compileWord(w);
        _ = try c.emit(.{ .op = .invoke, .a = try c.site(cmd), .b = @intCast(cmd.words.len), .x = @intFromBool(drop) });
        c.depth = base;
        c.push(1);
        try c.ranges.append(c.big, .ofCmd(start, c.here(), cmd));
    }

    /// `set name(index) value`, where the word of the name starts with a
    /// literal plain name and "(", and ends with ")". The index is the
    /// text between, as `Interp.splitName` cuts it from the full name.
    fn compileSetElem(c: *Compiler, cmd: *Cmd) Error!bool {
        const w = &cmd.words[1];
        if (w.expand or c.nest >= max_nest) return false;
        var parts: []const Part = undefined;
        var one: [1]Part = undefined;
        switch (w.kind) {
            .lit => |v| {
                if (v != .str) return false;
                one[0] = .{ .lit = v.str };
                parts = &one;
            },
            .multi => |m| parts = m,
            .single => return false,
        }
        const first = parts[0];
        const last = parts[parts.len - 1];
        if (first != .lit or last != .lit) return false;
        const open = std.mem.indexOfScalar(u8, first.lit, '(') orelse return false;
        if (!plain(first.lit[0..open])) return false;
        if (last.lit.len == 0 or last.lit[last.lit.len - 1] != ')') return false;
        if (parts.len == 1 and last.lit.len < open + 2) return false;
        for (parts) |*p| if (!simplePart(p)) return false;
        const base = c.depth;
        const g = try c.emit(.{ .op = .guard });
        const start = c.here();
        // The pieces of the index: the rest of the first literal, the
        // parts between, and the last literal with no ")".
        var count: u32 = 0;
        if (parts.len == 1) {
            const text = first.lit[open + 1 .. first.lit.len - 1];
            if (text.len > 0) {
                try c.lit(.{ .str = text });
                count += 1;
            }
        } else {
            if (first.lit.len > open + 1) {
                try c.lit(.{ .str = first.lit[open + 1 ..] });
                count += 1;
            }
            for (parts[1 .. parts.len - 1]) |*p| {
                try c.compilePart(p);
                count += 1;
            }
            if (last.lit.len > 1) {
                try c.lit(.{ .str = last.lit[0 .. last.lit.len - 1] });
                count += 1;
            }
        }
        if (count == 0) {
            _ = try c.emit(.{ .op = .push_empty });
            c.push(1);
        } else if (count > 1) {
            _ = try c.emit(.{ .op = .concat, .a = count });
            c.depth -= count;
            c.push(1);
        }
        try c.compileWord(&cmd.words[2]);
        _ = try c.emit(.{ .op = .store_elem, .a = try c.slot(first.lit[0..open]) });
        try c.closeGuard(cmd, base, g, start);
        return true;
    }

    /// The word is one literal plain variable name.
    fn nameWord(cmd: *Cmd, i: usize) ?[]const u8 {
        const w = &cmd.words[i];
        if (w.kind != .lit or w.kind.lit != .str or !plain(w.kind.lit.str)) return null;
        return w.kind.lit.str;
    }

    fn allLiteral(cmd: *Cmd) bool {
        for (cmd.words) |w| if (w.kind != .lit) return false;
        return true;
    }

    /// `llength list`, `lindex list index`, `string length s`, and
    /// `string index s i`. Other forms use the general path.
    fn compileAccess(c: *Compiler, cmd: *Cmd, name: []const u8) Error!bool {
        const n = cmd.words.len;
        const eql = std.mem.eql;
        var kind: Access = undefined;
        var first: usize = 1;
        if (eql(u8, name, "dict") and n > 4 and isWord(cmd.words[1], "get")) {
            // `dict get $d a b ...` runs the general command. The text in
            // a plain variable first gets its list, as for one key, so
            // `dict.getIn` can keep the dict form of each inner level in
            // its slot.
            if (plainVarOf(cmd, 2)) |name_| _ = try c.emit(.{ .op = .list_shimmer, .a = try c.slot(name_) });
            return false;
        }
        if (eql(u8, name, "llength") and n == 2) {
            kind = .llength;
        } else if (eql(u8, name, "lindex") and n == 3) {
            kind = .lindex;
        } else if (eql(u8, name, "lrange") and n == 4) {
            kind = .lrange;
        } else if (eql(u8, name, "string") and n >= 3 and isWord(cmd.words[1], "length") and n == 3) {
            kind = .string_length;
            first = 2;
        } else if (eql(u8, name, "string") and n == 4 and isWord(cmd.words[1], "index")) {
            kind = .string_index;
            first = 2;
        } else if (eql(u8, name, "dict") and n == 4 and isWord(cmd.words[1], "get")) {
            kind = .dict_get;
            first = 2;
        } else if (eql(u8, name, "dict") and n == 4 and isWord(cmd.words[1], "exists")) {
            kind = .dict_exists;
            first = 2;
        } else if (eql(u8, name, "dict") and n == 3 and isWord(cmd.words[1], "size")) {
            kind = .dict_size;
            first = 2;
        } else return false;
        const base = c.depth;
        const g = try c.emit(.{ .op = .guard });
        const start = c.here();
        const keeps = switch (kind) {
            .string_length, .string_index => false,
            else => true,
        };
        // The last index of `lrange` must be a load word too.
        const peek = keeps and try c.peekable(cmd, first) and
            (kind != .lrange or try c.loadWord(&cmd.words[3]));
        if (peek) {
            // The list in an owned cell stays owned. While a variable has
            // a trace, the load of an index or a key can run a script, so
            // the peek then ends the ownership (`loadSlow`, ztcl#2483).
            const v = cmd.words[first].kind.single.variable;
            // The text of the cell gets its list, and the load peeks.
            _ = try c.emit(.{ .op = .load, .x = load_shimmer, .a = try c.slot(v.name) });
            c.push(1);
            for (cmd.words[first + 1 ..]) |*w| try c.compileWord(w);
        } else {
            // A key with a command in it can change the variable, so
            // there is no peek. The text in a plain variable still gets
            // its list one time: that changes no value, and a loop of
            // `dict get $d [key]` then parses the dict one time.
            if (keeps) if (plainVarOf(cmd, first)) |name_| {
                _ = try c.emit(.{ .op = .list_shimmer, .a = try c.slot(name_) });
            };
            for (cmd.words[first..]) |*w| try c.compileWord(w);
        }
        _ = try c.emit(.{ .op = .access, .x = @backingInt(kind) });
        try c.closeGuard(cmd, base, g, start);
        return true;
    }

    /// `lindex list i j ...` with two or more indexes. The words run in
    /// their order, as for the general command. A list
    /// in a plain variable and indexes with only literal text and plain
    /// variables give a peek of the cell (`load` with `x` 1), so an owned
    /// list stays owned.
    fn compileLindexMulti(c: *Compiler, cmd: *Cmd, name: []const u8) Error!bool {
        const n = cmd.words.len;
        if (!std.mem.eql(u8, name, "lindex") or n < 4 or n - 2 > max_indexes) return false;
        const base = c.depth;
        const g = try c.emit(.{ .op = .guard });
        const start = c.here();
        if (try c.lindexSlots(cmd)) {
            try c.closeGuard(cmd, base, g, start);
            return true;
        }
        var peek = try c.peekable(cmd, 1);
        if (peek) for (cmd.words[3..]) |*w| {
            if (!try c.loadWord(w)) peek = false;
        };
        if (peek) {
            const v = cmd.words[1].kind.single.variable;
            _ = try c.emit(.{ .op = .load, .x = load_shimmer, .a = try c.slot(v.name) });
            c.push(1);
            for (cmd.words[2..]) |*w| try c.compileWord(w);
        } else {
            for (cmd.words[1..]) |*w| try c.compileWord(w);
        }
        _ = try c.emit(.{ .op = .lindex_multi, .a = @intCast(n - 2) });
        c.depth -= @intCast(n - 2);
        try c.closeGuard(cmd, base, g, start);
        return true;
    }

    /// `lindex_slots` for `lindex $m $i $j` with plain variables and
    /// literals. False for each other form, with no instruction.
    fn lindexSlots(c: *Compiler, cmd: *Cmd) Error!bool {
        const w = cmd.words;
        const plainVar = struct {
            fn f(word: Word) ?[]const u8 {
                if (word.kind != .single or word.kind.single != .variable) return null;
                const v = word.kind.single.variable;
                if (v.index != null or !plain(v.name)) return null;
                return v.name;
            }
        }.f;
        const list = plainVar(w[1]) orelse return false;
        for (w[2..]) |word| if (word.kind != .lit and plainVar(word) == null) return false;
        const table = try c.a.alloc(u32, w.len - 1);
        table[0] = try c.slot(list);
        for (w[2..], table[1..]) |word, *t| {
            if (word.kind == .lit) {
                try c.lits.append(c.keep, word.kind.lit);
                t.* = lit_bit | @as(u32, @intCast(c.lits.items.len - 1));
            } else t.* = try c.slot(plainVar(word).?);
        }
        _ = try c.emit(.{ .op = .lindex_slots, .a = try c.addTable(table) });
        c.push(1);
        return true;
    }

    /// `info exists name` with a literal plain name in a proc: a test of
    /// the slot. The guard runs the general command when `info` changed.
    fn compileInfoExists(c: *Compiler, cmd: *Cmd, name: []const u8) Error!bool {
        if (c.named or cmd.words.len != 3 or !std.mem.eql(u8, name, "info")) return false;
        if (!isWord(cmd.words[1], "exists") or cmd.words[2].kind != .lit or cmd.words[2].kind.lit != .str) return false;
        const v = cmd.words[2].kind.lit.str;
        if (!plain(v)) return false;
        const base = c.depth;
        const g = try c.emit(.{ .op = .guard });
        const start = c.here();
        _ = try c.emit(.{ .op = .var_exists, .a = try c.slot(v) });
        try c.closeGuard(cmd, base, g, start);
        return true;
    }

    /// `global a b ...` with literal plain names in a proc: one
    /// `global_link` for each name, with no text of a qualified name and
    /// no search of the frame. The guard runs the general command when
    /// `global` changed.
    fn compileGlobal(c: *Compiler, cmd: *Cmd, name: []const u8) Error!bool {
        if (c.named or cmd.words.len < 2 or !std.mem.eql(u8, name, "global")) return false;
        for (cmd.words[1..]) |w| if (w.kind != .lit or w.kind.lit != .str or !plain(w.kind.lit.str)) return false;
        const base = c.depth;
        const g = try c.emit(.{ .op = .guard });
        const start = c.here();
        for (cmd.words[1..]) |w| _ = try c.emit(.{ .op = .global_link, .a = try c.slot(w.kind.lit.str) });
        _ = try c.emit(.{ .op = .push_empty });
        try c.closeGuard(cmd, base, g, start);
        return true;
    }

    /// The name of the plain variable of word `at`, or null.
    fn plainVarOf(cmd: *const Cmd, at: usize) ?[]const u8 {
        const w = cmd.words[at];
        if (w.kind != .single or w.kind.single != .variable) return null;
        const v = w.kind.single.variable;
        if (v.index != null or !plain(v.name)) return null;
        return v.name;
    }

    /// The list or dict word `at` is one plain variable, and the word
    /// after it (the index of `lindex`, the key of `dict get` and `dict
    /// exists`) has only literal text, plain variables, such as `$x,$y`,
    /// and expressions of them, such as `[expr {$v + 1}]`. So the loads
    /// between the peek and the access run no script while no variable
    /// has a trace.
    fn peekable(c: *Compiler, cmd: *Cmd, at: usize) Error!bool {
        const w = cmd.words[at];
        if (w.kind != .single or w.kind.single != .variable) return false;
        const v = w.kind.single.variable;
        if (v.index != null or !plain(v.name)) return false;
        if (cmd.words.len == at + 1) return true;
        return c.loadWord(&cmd.words[at + 1]);
    }

    /// A word of `loadPart` parts only.
    fn loadWord(c: *Compiler, w: *const Word) Error!bool {
        return switch (w.kind) {
            .lit => true,
            .single => |*p| c.loadPart(p),
            .multi => |parts| for (parts) |*p| {
                if (!try c.loadPart(p)) break false;
            } else true,
        };
    }

    /// A literal part, a plain variable with no index, or a script of
    /// one `expr` of a braced expression with only constants, plain
    /// variables, and operators: no function, which a proc of
    /// `tcl::mathfunc` can be, and no command.
    fn loadPart(c: *Compiler, p: *const Part) Error!bool {
        return switch (p.*) {
            .lit => true,
            .variable => |v| v.index == null and plain(v.name),
            .script => |s| {
                if (s.cmds.len != 1) return false;
                const cmd = &s.cmds[0];
                if (cmd.words.len != 2 or !isWord(cmd.words[0], "expr") or cmd.words[1].kind != .lit) return false;
                const n = try c.exprNode(cmd, 1) orelse return false;
                return pureExpr(n);
            },
        };
    }

    fn pureExpr(n: *const Node) bool {
        return switch (n.*) {
            .constant => true,
            .variable => |v| v.index == null and plain(v.name),
            .unary => |u| pureExpr(u.a),
            .binary => |b| pureExpr(b.a) and pureExpr(b.b),
            .ternary => |t| pureExpr(t[0]) and pureExpr(t[1]) and pureExpr(t[2]),
            .script, .parts, .func, .call => false,
        };
    }

    fn compileInline(c: *Compiler, cmd: *Cmd, name: []const u8) Error!bool {
        if (try c.compileAccess(cmd, name)) return true;
        if (try c.compileLindexMulti(cmd, name)) return true;
        if (try c.compileInfoExists(cmd, name)) return true;
        if (try c.compileGlobal(cmd, name)) return true;
        const n = cmd.words.len;
        const eql = std.mem.eql;
        if (eql(u8, name, "set")) {
            if (n == 3 and try c.compileSplice(cmd)) return true;
            if (n == 3 and nameWord(cmd, 1) == null) return c.compileSetElem(cmd);
            if ((n != 2 and n != 3) or nameWord(cmd, 1) == null) return false;
        } else if (eql(u8, name, "incr")) {
            if ((n != 2 and n != 3) or nameWord(cmd, 1) == null) return false;
        } else if (eql(u8, name, "lappend")) {
            if (n < 3 or n - 2 > max_lappend or nameWord(cmd, 1) == null) return false;
        } else if (eql(u8, name, "append")) {
            if (n != 3 or nameWord(cmd, 1) == null) return false;
        } else if (eql(u8, name, "expr")) {
            if (n != 2 or cmd.words[1].kind != .lit) return false;
            if (try c.exprNode(cmd, 1) == null) return false;
        } else if (eql(u8, name, "return")) {
            // Outside a proc, the general path gives the return code.
            if (n > 2 or c.named) return false;
        } else if (eql(u8, name, "break") or eql(u8, name, "continue")) {
            if (n != 1 or c.loops.items.len == 0) return false;
            const loop = c.loops.items[c.loops.items.len - 1];
            if (c.depth != loop.body_depth) return false;
            if (name[0] == 'c' and loop.in_next) return false;
        } else if (eql(u8, name, "dict") and n == 5 and isWord(cmd.words[1], "for")) {
            return c.compileForeach(cmd, false, true);
        } else if (eql(u8, name, "dict")) {
            // Slots of a proc only: a named cell has no owned form.
            if (c.named or n < 4 or cmd.words[1].kind != .lit or cmd.words[1].kind.lit != .str) return false;
            const sub = cmd.words[1].kind.lit.str;
            if (!((eql(u8, sub, "incr") and n == 4) or (eql(u8, sub, "set") and n == 5))) return false;
            if (nameWord(cmd, 2) == null) return false;
        } else if (eql(u8, name, "if")) {
            return c.compileIf(cmd);
        } else if (eql(u8, name, "while")) {
            return c.compileWhile(cmd);
        } else if (eql(u8, name, "for")) {
            return c.compileFor(cmd);
        } else if (eql(u8, name, "foreach")) {
            return c.compileForeach(cmd, false, false);
        } else if (eql(u8, name, "lmap")) {
            return c.compileForeach(cmd, true, false);
        } else if (eql(u8, name, "switch")) {
            if (try c.compileSwitch(cmd)) return true;
            try c.listSwitchBody(cmd);
            return false;
        } else if (eql(u8, name, "lassign")) {
            return c.compileLassign(cmd);
        } else if (eql(u8, name, "lset")) {
            // Slots of a proc only. At the top level the command keeps the
            // list of a named cell owned itself (`more.lsetPlain`).
            // One index word, or up to `max_lset` index words.
            if (c.named or n < 4 or n - 3 > max_lset or nameWord(cmd, 1) == null) return false;
            const drop = c.arm_drop;
            const base = c.depth;
            const g = try c.emit(.{ .op = .guard });
            const start = c.here();
            const s = try c.slot(nameWord(cmd, 1).?);
            for (cmd.words[2..]) |*w| try c.compileWord(w);
            _ = try c.emit(.{ .op = if (drop) .lset_drop else .lset, .x = @intCast(n - 4), .a = s, .b = try c.site(cmd) });
            try c.closeGuard(cmd, base, g, start);
            if (drop) try c.armDropped();
            return true;
        } else return false;

        // A nested script in a word sets `arm_drop` again.
        const arm_drop = c.arm_drop;
        const base = c.depth;
        const g = try c.emit(.{ .op = .guard });
        const start = c.here();
        switch (name[0]) {
            's' => {
                const s = try c.slot(nameWord(cmd, 1).?);
                if (n == 3) {
                    try c.compileWord(&cmd.words[2]);
                    _ = try c.emit(.{ .op = .store, .a = s });
                } else {
                    _ = try c.emit(.{ .op = .load, .a = s });
                    c.push(1);
                }
            },
            'i' => {
                const s = try c.slot(nameWord(cmd, 1).?);
                var imm: ?i32 = if (n == 2) 1 else null;
                if (n == 3 and cmd.words[2].kind == .lit and cmd.words[2].kind.lit == .int) {
                    imm = std.math.cast(i32, cmd.words[2].kind.lit.int);
                }
                if (imm) |by| {
                    _ = try c.emit(.{ .op = .incr, .a = s, .b = @bitCast(by) });
                    c.push(1);
                } else {
                    try c.compileWord(&cmd.words[2]);
                    _ = try c.emit(.{ .op = .incr_value, .a = s });
                }
            },
            'l' => {
                const s = try c.slot(nameWord(cmd, 1).?);
                for (cmd.words[2..]) |*w| try c.compileWord(w);
                if (n == 3) {
                    _ = try c.emit(.{ .op = .lappend, .a = s });
                } else {
                    _ = try c.emit(.{ .op = .lappend_items, .x = @intCast(n - 2), .a = s });
                    c.depth -= @intCast(n - 3);
                }
                // In an arm whose result is dropped, a `pop` after the op
                // lets the cell own its list, as for a statement (#2487).
                if (arm_drop) _ = try c.emit(.{ .op = .pop });
            },
            'a' => {
                const s = try c.slot(nameWord(cmd, 1).?);
                const w = &cmd.words[2];
                var count: u32 = 1;
                if (w.kind == .multi and w.kind.multi.len <= max_append and allSimple(w.kind.multi)) {
                    for (w.kind.multi) |*p| try c.compilePart(p);
                    count = @intCast(w.kind.multi.len);
                } else try c.compileWord(w);
                _ = try c.emit(.{ .op = .append, .a = s, .b = count });
                c.depth = base;
                c.push(1);
            },
            'd' => {
                const s = try c.slot(nameWord(cmd, 2).?);
                for (cmd.words[3..]) |*w| try c.compileWord(w);
                // In an arm whose result is dropped, the cell can own
                // the dict, as for a statement.
                _ = try c.emit(.{ .op = if (arm_drop) .dict_update_drop else .dict_update, .x = @intFromBool(n == 5), .a = s, .b = try c.site(cmd) });
                c.depth = base;
                c.push(1);
            },
            'e' => {
                const node = (try c.exprNode(cmd, 1)).?;
                try c.compileNode(node);
                // A binary operator always gives a number.
                if (node.* != .binary) _ = try c.emit(.{ .op = .number_form });
            },
            'r' => {
                if (n == 2) {
                    try c.compileWord(&cmd.words[1]);
                } else {
                    _ = try c.emit(.{ .op = .push_empty });
                    c.push(1);
                }
                _ = try c.emit(.{ .op = .ret });
            },
            'b', 'c' => {
                const loop = c.loops.items[c.loops.items.len - 1];
                const j = try c.emit(.{ .op = .jump });
                if (name[0] == 'b') try loop.breaks.append(c.a, j) else try loop.conts.append(c.a, j);
                c.push(1);
            },
            else => unreachable,
        }
        try c.closeGuard(cmd, base, g, start);
        if ((name[0] == 'd' or name[0] == 'l') and arm_drop) try c.armDropped();
        return true;
    }

    /// Adds the range of a loop body. Its `LoopRange` stays with the
    /// list of ranges until `keepRanges`.
    fn loopRange(c: *Compiler, start: u32, end: u32, l: LoopRange) Error!void {
        const p = try c.big.create(LoopRange);
        errdefer c.big.destroy(p);
        p.* = l;
        try c.ranges.append(c.big, .ofLoop(start, end, p));
    }

    /// The ranges in `a`, each `LoopRange` with them: the collector
    /// reads no block of `big`.
    fn keepRanges(c: *Compiler, a: Allocator) Allocator.Error![]const Range {
        const out = try a.dupe(Range, c.ranges.items);
        for (out) |*r| if (r.cmd() == null) {
            const l = try a.create(LoopRange);
            l.* = r.info().*;
            r.* = .ofLoop(r.start, r.end, l);
        };
        return out;
    }

    /// Ends an inline form: adds its range and its general path.
    fn closeGuard(c: *Compiler, cmd: *Cmd, base: u32, g: u32, start: u32) Error!void {
        try c.ranges.append(c.big, .ofCmd(start, c.here(), cmd));
        try c.colds.append(c.big, .{ .guard = g, .site = try c.site(cmd), .back = c.here() });
        c.depth = base;
        c.push(1);
    }

    /// `set x [lreplace LIST ...]` or `set x [linsert LIST ...]` on a
    /// slot of a proc, where LIST is `$x` or `[K $x [set x {}]]` (#1657):
    /// one `lsplice` op, which changes the list of the cell in place.
    /// The words after the list must be `spliceWord`s. The op evaluates
    /// them and writes its own trace, so no range holds it.
    fn compileSplice(c: *Compiler, cmd: *Cmd) Error!bool {
        if (c.named) return false;
        const name = nameWord(cmd, 1) orelse return false;
        const inner = onlyCmd(cmd.words[2]) orelse return false;
        if (inner.has_expand or inner.words.len < 3 or inner.words.len - 2 > max_splice) return false;
        const cname = nameWord(inner, 0) orelse return false;
        const insert = std.mem.eql(u8, cname, "linsert");
        const range = std.mem.eql(u8, cname, "lrange");
        if (!insert and !range and !std.mem.eql(u8, cname, "lreplace")) return false;
        if (!insert and inner.words.len < 4) return false;
        if (range and inner.words.len != 4) return false;
        const k = spliceSource(inner.words[1], name) orelse return false;
        for (inner.words[2..]) |w| if (!spliceWord(w, if (k) name else null)) return false;
        const drop = c.arm_drop;
        const base = c.depth;
        // The outer site goes in `c`, which has 16 bits.
        if (c.sites.items.len + 2 > std.math.maxInt(u16)) return false;
        const g = try c.emit(.{ .op = .guard });
        const s = try c.slot(name);
        _ = try c.emit(.{ .op = if (drop) .lsplice_drop else .lsplice, .a = s, .b = try c.site(inner), .c = @intCast(try c.site(cmd)) });
        try c.colds.append(c.big, .{ .guard = g, .site = try c.site(cmd), .back = c.here() });
        c.depth = base;
        c.push(1);
        if (drop) try c.armDropped();
        return true;
    }

    /// The one command of a word that is one command substitution.
    fn onlyCmd(w: Word) ?*Cmd {
        if (w.expand or w.kind != .single or w.kind.single != .script) return null;
        const s = w.kind.single.script;
        if (s.cmds.len != 1) return null;
        return &s.cmds[0];
    }

    /// True for the word `$name`.
    fn readOf(w: Word, name: []const u8) bool {
        if (w.expand or w.kind != .single or w.kind.single != .variable) return false;
        const v = w.kind.single.variable;
        return v.index == null and std.mem.eql(u8, v.name, name);
    }

    /// The form of the list word of a splice: false for `$name`, true for
    /// `[K $name [set name {}]]` with any plain name in place of `K`
    /// (the op checks at each run that it is the identity), null else.
    fn spliceSource(w: Word, name: []const u8) ?bool {
        if (readOf(w, name)) return false;
        const k = onlyCmd(w) orelse return null;
        if (k.has_expand or k.words.len != 3 or nameWord(k, 0) == null or !readOf(k.words[1], name)) return null;
        const clear = onlyCmd(k.words[2]) orelse return null;
        if (clear.has_expand or clear.words.len != 3 or !isWord(clear.words[0], "set") or !isWord(clear.words[1], name)) return null;
        const e = clear.words[2];
        if (e.expand or e.kind != .lit or e.kind.lit != .str or e.kind.lit.str.len != 0) return null;
        return true;
    }

    /// True for a word that changes no variable: a literal, a read of a
    /// scalar, or `[lindex ...]` or `[llength ...]` of such words. With
    /// `not`, the word must not read that variable.
    fn spliceWord(w: Word, not: ?[]const u8) bool {
        if (w.expand) return false;
        switch (w.kind) {
            .lit => return true,
            .single => |p| switch (p) {
                .lit => return true,
                .variable => |v| return v.index == null and !(not != null and std.mem.eql(u8, v.name, not.?)),
                .script => {
                    const cmd = onlyCmd(w) orelse return false;
                    if (cmd.has_expand or cmd.words.len < 2) return false;
                    if (!isWord(cmd.words[0], "lindex") and !isWord(cmd.words[0], "llength")) return false;
                    for (cmd.words[1..]) |x| if (!spliceWord(x, not)) return false;
                    return true;
                },
            },
            .multi => return false,
        }
    }

    /// The script of the text of a body, or null when it does not compile.
    fn textScript(c: *Compiler, text: []const u8) Error!?*interp.Script {
        const it = c.it;
        const r, const code, const line = .{ it.result, it.err.code, it.err.line };
        return it.compile(text) catch |e| {
            if (e == error.OutOfMemory) return e;
            it.result, it.err.code, it.err.line = .{ r, code, line };
            return null;
        };
    }

    /// A `switch` that the compiler does not compile, such as one with
    /// `-regexp`, runs the command. When its patterns and bodies are one
    /// literal word, that word becomes a list value here, so the command
    /// does not parse the list at each call. Tcl keeps the list form of
    /// the literal in the same way.
    fn listSwitchBody(c: *Compiler, cmd: *Cmd) Error!void {
        const w = cmd.words;
        var i: usize = 1;
        while (i < w.len) : (i += 1) {
            if (w[i].kind != .lit or w[i].kind.lit != .str) return;
            const opt = w[i].kind.lit.str;
            if (opt.len == 0 or opt[0] != '-') break;
            if (std.mem.eql(u8, opt, "--")) {
                i += 1;
                break;
            }
            const known = [_][]const u8{ "-exact", "-glob", "-regexp", "-nocase" };
            const takes_arg = std.mem.eql(u8, opt, "-matchvar") or std.mem.eql(u8, opt, "-indexvar");
            if (takes_arg) {
                i += 1;
                continue;
            }
            for (known) |k| {
                if (std.mem.eql(u8, opt, k)) break;
            } else return;
        }
        // The subject and one word of patterns and bodies.
        if (w.len != i + 2 or w[i + 1].expand or w[i + 1].kind != .lit or w[i + 1].kind.lit != .str) return;
        const items = w[i + 1].kind.lit.asList(c.it.alloc()) catch return;
        if (items.len < 2 or items.len % 2 != 0) return;
        w[i + 1].kind = .{ .lit = try value.newList(c.it.alloc(), items) };
    }

    /// `switch ?-exact|-glob? ?--? string {pattern body ...}`, also with the
    /// patterns and bodies as separate literal words. Each pattern and
    /// each body is literal. Without `--`, the string must be a literal
    /// that does not start with "-", because the general command reads
    /// such a value as an option. The code tests each pattern with
    /// `str_eq_jump` (with `x` = 1 for `-glob`), and each body ends with
    /// a jump to the end.
    fn compileSwitch(c: *Compiler, cmd: *Cmd) Error!bool {
        const it = c.it;
        const w = cmd.words;
        var i: usize = 1;
        var glob = false;
        if (i < w.len and isWord(w[i], "-exact")) {
            i += 1;
        } else if (i < w.len and isWord(w[i], "-glob")) {
            glob = true;
            i += 1;
        }
        const dashes = i < w.len and isWord(w[i], "--");
        if (dashes) i += 1;
        if (i + 1 >= w.len) return false;
        const subject = i;
        // The options of `switch` end two words before the end. So with
        // one list of arms, the word before the list is the subject for
        // each value, also a value that starts with "-", as in tclsh.
        if (!dashes and subject + 2 != w.len) {
            if (w[subject].kind != .lit) return false;
            const s = try it.str(w[subject].kind.lit);
            if (s.len > 0 and s[0] == '-') return false;
        }
        i += 1;
        const Arm = struct { pat: []const u8, body: ?*interp.Script };
        var arms: std.ArrayList(Arm) = .empty;
        if (w.len - i == 1) {
            if (w[i].kind != .lit) return false;
            const items = try it.list(w[i].kind.lit);
            if (items.len == 0 or items.len % 2 != 0) return false;
            var k: usize = 0;
            while (k < items.len) : (k += 2) {
                const body = try it.str(items[k + 1]);
                const s: ?*interp.Script = if (std.mem.eql(u8, body, "-")) null else try c.textScript(body) orelse return false;
                try arms.append(c.a, .{ .pat = try it.str(items[k]), .body = s });
            }
        } else {
            // Tcl compiles arms in separate words only after "--". Each
            // other form adds the line of the arm to an error trace.
            if (!dashes) return false;
            if ((w.len - i) % 2 != 0) return false;
            if (!allLiteral(cmd)) return false;
            var k = i;
            while (k < w.len) : (k += 2) {
                const body = try it.str(w[k + 1].kind.lit);
                const s: ?*interp.Script = if (std.mem.eql(u8, body, "-")) null else try c.bodyScript(cmd, k + 1) orelse return false;
                try arms.append(c.a, .{ .pat = try it.str(w[k].kind.lit), .body = s });
            }
        }
        const last = arms.items.len - 1;
        if (arms.items[last].body == null) return false;
        const has_default = std.mem.eql(u8, arms.items[last].pat, "default");

        const use = c.armUse();
        const base = c.depth;
        const g = try c.emit(.{ .op = .guard });
        const start = c.here();
        try c.compileWord(&w[subject]);
        // The tests. The jump targets are set after the bodies.
        const tests = try c.a.alloc(u32, arms.items.len);
        for (arms.items, 0..) |arm, k| {
            if (has_default and k == last) {
                tests[k] = no_target;
                continue;
            }
            try c.lits.append(c.keep, .{ .str = arm.pat });
            tests[k] = try c.emit(.{ .op = .str_eq_jump, .x = @intFromBool(glob), .a = @intCast(c.lits.items.len - 1) });
        }
        // A long exact chain: the head gets the hashes of the patterns.
        const count = arms.items.len - @intFromBool(has_default);
        if (!glob and count >= switch_table and c.tables.items.len < std.math.maxInt(u16)) {
            const head = &c.ins.items[tests[0]];
            head.x = 2;
            head.c = @intCast(try c.addTable(try switchTable(c.a, arms.items[0..count])));
        }
        var ends: std.ArrayList(u32) = .empty;
        var default_jump: u32 = no_target;
        if (has_default) {
            default_jump = try c.emit(.{ .op = .jump });
        } else {
            _ = try c.emit(.{ .op = .pop });
            _ = try c.emit(.{ .op = .push_empty });
            try ends.append(c.a, try c.emit(.{ .op = .jump }));
        }
        // The bodies. A "-" body shares the body of the next arm.
        const labels = try c.a.alloc(u32, arms.items.len);
        for (arms.items, 0..) |arm, k| {
            const body = arm.body orelse {
                labels[k] = no_target;
                continue;
            };
            labels[k] = c.here();
            c.label = c.here();
            _ = try c.emit(.{ .op = .pop });
            c.depth = base;
            try c.compileScriptAs(body, use);
            if (k != last) try ends.append(c.a, try c.emit(.{ .op = .jump }));
        }
        var next: u32 = no_target;
        var k = arms.items.len;
        while (k > 0) {
            k -= 1;
            if (labels[k] != no_target) next = labels[k] else labels[k] = next;
        }
        for (tests, 0..) |t, n| {
            if (t != no_target) c.ins.items[t].b = labels[n];
        }
        if (default_jump != no_target) c.ins.items[default_jump].a = labels[last];
        const end = c.here();
        c.label = end;
        for (ends.items) |e| c.ins.items[e].a = end;
        try c.closeGuard(cmd, base, g, start);
        return true;
    }

    /// Makes the `lrange` just before `at`, where a `lassign_drop` goes,
    /// a `lrange_assign` (#2487).
    fn fuseRange(c: *Compiler, at: usize) void {
        if (at == 0) return;
        const prev = &c.ins.items[at - 1];
        if (prev.op == .access and prev.x == @backingInt(Access.lrange)) prev.x = @backingInt(Access.lrange_assign);
    }

    /// `lappend name {*}WORD`: one `lappend_items` with `x` 0 (#2487).
    fn compileLappendExpand(c: *Compiler, cmd: *Cmd) Error!bool {
        if (cmd.words.len != 3 or cmd.words[0].expand or cmd.words[1].expand or !cmd.words[2].expand) return false;
        if (!isWord(cmd.words[0], "lappend")) return false;
        const name = nameWord(cmd, 1) orelse return false;
        const arm_drop = c.arm_drop;
        const base = c.depth;
        const g = try c.emit(.{ .op = .guard });
        const start = c.here();
        const s = try c.slot(name);
        try c.compileWord(&cmd.words[2]);
        _ = try c.emit(.{ .op = .lappend_items, .a = s, .b = @intFromBool(cmd.words[2].kind == .lit) });
        if (arm_drop) _ = try c.emit(.{ .op = .pop });
        try c.closeGuard(cmd, base, g, start);
        if (arm_drop) try c.armDropped();
        return true;
    }

    /// `lassign list name ...` with 1 to 8 literal plain names.
    fn compileLassign(c: *Compiler, cmd: *Cmd) Error!bool {
        const n = cmd.words.len;
        if (n < 3 or n > 10) return false;
        for (1..n) |k| {
            if (k > 1 and (nameWord(cmd, k) == null or std.mem.eql(u8, nameWord(cmd, k).?, "tcl_precision"))) return false;
        }
        const table = try c.a.alloc(u32, n - 2);
        for (table, 2..) |*t, k| t.* = try c.slot(nameWord(cmd, k).?);
        // Before the list word, which can add tables of its own.
        const ti = try c.addTable(table);
        const drop = c.arm_drop;
        const base = c.depth;
        const g = try c.emit(.{ .op = .guard });
        const start = c.here();
        try c.compileWord(&cmd.words[1]);
        // `lassign [lrange ...] name ...` with no result: one op writes the
        // range to the names (#2487).
        if (drop and c.here() > start) c.fuseRange(c.here());
        _ = try c.emit(.{ .op = if (drop) .lassign_drop else .lassign, .a = ti });
        try c.closeGuard(cmd, base, g, start);
        if (drop) try c.armDropped();
        return true;
    }

    fn compileIf(c: *Compiler, cmd: *Cmd) Error!bool {
        if (!allLiteral(cmd)) return false;
        const w = cmd.words;
        const Clause = struct { cond: *Node, body: *interp.Script, word: u32 };
        var clauses: std.ArrayList(Clause) = .empty;
        var other: ?*interp.Script = null;
        var i: usize = 1;
        while (true) {
            if (i >= w.len) return false;
            const cond = try c.exprNode(cmd, i) orelse return false;
            i += 1;
            if (i < w.len and isWord(w[i], "then")) i += 1;
            if (i >= w.len) return false;
            const body = try c.bodyScript(cmd, i) orelse return false;
            try clauses.append(c.a, .{ .cond = cond, .body = body, .word = @intCast(i) });
            i += 1;
            if (i >= w.len) break;
            if (isWord(w[i], "elseif")) {
                i += 1;
                continue;
            }
            if (isWord(w[i], "else")) {
                i += 1;
                if (i >= w.len) return false;
            }
            if (i != w.len - 1) return false;
            other = try c.bodyScript(cmd, i) orelse return false;
            break;
        }
        const use = c.armUse();
        const base = c.depth;
        const g = try c.emit(.{ .op = .guard });
        const start = c.here();
        var ends: std.ArrayList(u32) = .empty;
        for (clauses.items) |cl| {
            const next = try c.jumpFalse(cl.cond);
            c.depth = base;
            const at = c.here();
            try c.compileScriptAs(cl.body, use);
            try c.loopRange(at, c.here(), .{ .ctx = .if_body, .loop = cmd, .word = cl.word });
            try ends.append(c.a, try c.emit(.{ .op = .jump }));
            c.patch(next);
            c.depth = base;
        }
        if (other) |s| {
            const at = c.here();
            try c.compileScriptAs(s, use);
            try c.loopRange(at, c.here(), .{ .ctx = .if_body, .loop = cmd, .word = @intCast(w.len - 1) });
        } else {
            _ = try c.emit(.{ .op = .push_empty });
            c.push(1);
        }
        for (ends.items) |e| c.patch(e);
        try c.closeGuard(cmd, base, g, start);
        return true;
    }

    fn isWord(w: Word, s: []const u8) bool {
        return w.kind == .lit and w.kind.lit == .str and std.mem.eql(u8, w.kind.lit.str, s);
    }

    /// Compiles a loop body with its range. Inner jumps go in `loop`.
    fn loopBody(c: *Compiler, loop: *Loop, s: *interp.Script) Error!void {
        try c.loops.append(c.big, loop);
        defer _ = c.loops.pop();
        try c.compileScriptAs(s, .pop);
        try c.emitPop();
    }

    fn compileWhile(c: *Compiler, cmd: *Cmd) Error!bool {
        if (cmd.words.len != 3 or !allLiteral(cmd)) return false;
        const cond = try c.exprNode(cmd, 1) orelse return false;
        const body = try c.bodyScript(cmd, 2) orelse return false;
        const base = c.depth;
        const g = try c.emit(.{ .op = .guard });
        const start = c.here();
        const top = c.here();
        c.label = top;
        const exit = try c.jumpFalse(cond);
        c.depth = base;
        _ = try c.emit(.{ .op = .step });
        var loop: Loop = .{ .body_depth = base };
        const body_start = c.here();
        try c.loopBody(&loop, body);
        const body_end = c.here();
        _ = try c.emit(.{ .op = .jump, .a = top });
        c.patch(exit);
        const end = c.here();
        for (loop.breaks.items) |j| c.ins.items[j].a = end;
        for (loop.conts.items) |j| c.ins.items[j].a = top;
        try c.loopRange(body_start, body_end, .{ .brk = end, .cont = top, .depth = base, .ctx = .while_body, .loop = cmd });
        _ = try c.emit(.{ .op = .push_empty });
        c.push(1);
        try c.closeGuard(cmd, base, g, start);
        return true;
    }

    fn compileFor(c: *Compiler, cmd: *Cmd) Error!bool {
        if (cmd.words.len != 5 or !allLiteral(cmd)) return false;
        const first = try c.bodyScript(cmd, 1) orelse return false;
        const cond = try c.exprNode(cmd, 2) orelse return false;
        const next = try c.bodyScript(cmd, 3) orelse return false;
        const body = try c.bodyScript(cmd, 4) orelse return false;
        const base = c.depth;
        const g = try c.emit(.{ .op = .guard });
        const start = c.here();
        try c.compileScript(first);
        try c.loopRange(start, c.here(), .{ .ctx = .for_start, .loop = cmd });
        try c.emitPop();
        c.depth = base;
        const top = c.here();
        c.label = top;
        const exit = try c.jumpFalse(cond);
        c.depth = base;
        _ = try c.emit(.{ .op = .step });
        var loop: Loop = .{ .body_depth = base };
        const body_start = c.here();
        try c.loopBody(&loop, body);
        const body_end = c.here();
        const next_at = c.here();
        c.label = next_at;
        loop.in_next = true;
        try c.loopBody(&loop, next);
        const next_end = c.here();
        _ = try c.emit(.{ .op = .jump, .a = top });
        c.patch(exit);
        const end = c.here();
        for (loop.breaks.items) |j| c.ins.items[j].a = end;
        for (loop.conts.items) |j| c.ins.items[j].a = next_at;
        try c.loopRange(body_start, body_end, .{ .brk = end, .cont = next_at, .depth = base, .ctx = .for_body, .loop = cmd });
        try c.loopRange(next_at, next_end, .{ .brk = end, .depth = base, .ctx = .for_next, .loop = cmd });
        _ = try c.emit(.{ .op = .push_empty });
        c.push(1);
        try c.closeGuard(cmd, base, g, start);
        return true;
    }

    /// `foreach`, or `lmap` with `collect`, or `dict for` with `pairs`.
    /// The list of `lmap` is on the stack below the state of the loop,
    /// and `lmap_add` appends the result of each pass that ends with no
    /// `continue`. `dict for {k v} d body` is `foreach {k v}` on the pairs
    /// of the dict (`dict.forPairs`): the same passes, compute units,
    /// break, continue, and empty result.
    ///
    /// With two or more lists, `foreach_init_lists` keeps the lists in
    /// one list, and the index of the state counts the passes. The loop
    /// has the passes of the longest list, as the general command.
    fn compileForeach(c: *Compiler, cmd: *Cmd, collect: bool, comptime pairs: bool) Error!bool {
        const w0: usize = if (pairs) 2 else 1;
        const nw = cmd.words.len;
        if (pairs and nw != w0 + 3) return false;
        if (nw < w0 + 3 or (nw - w0 - 1) % 2 != 0 or cmd.words[nw - 1].kind != .lit) return false;
        const lists = (nw - w0 - 1) / 2;
        if (lists > max_lists) return false;
        const it = c.it;
        // The table of the general form: the count of lists, then for
        // each list its count of variables and their slots.
        var parts: std.ArrayList(u32) = .empty;
        if (lists > 1) try parts.append(c.a, @intCast(lists));
        for (0..lists) |k| {
            const w = cmd.words[w0 + 2 * k];
            if (w.kind != .lit) return false;
            const r, const code = .{ it.result, it.err.code };
            const names = it.list(w.kind.lit) catch |e| {
                if (e == error.OutOfMemory) return e;
                it.result, it.err.code = .{ r, code };
                return false;
            };
            if (names.len == 0 or (pairs and names.len != 2)) return false;
            for (names) |v| if (v != .str or !plain(v.str) or std.mem.eql(u8, v.str, "tcl_precision")) return false;
            if (lists > 1) try parts.append(c.a, @intCast(names.len));
            for (names) |v| try parts.append(c.a, try c.slot(v.str));
        }
        const body = try c.bodyScript(cmd, nw - 1) orelse return false;
        // Before the list words, which can add tables of their own.
        const ti = try c.addTable(parts.items);
        const base = c.depth;
        const g = try c.emit(.{ .op = .guard });
        const start = c.here();
        const state: u32 = if (collect) base + 3 else base + 2;
        if (collect) {
            _ = try c.emit(.{ .op = .push_empty });
            c.push(1);
        }
        for (0..lists) |k| try c.compileWord(&cmd.words[w0 + 1 + 2 * k]);
        if (lists > 1) {
            _ = try c.emit(.{ .op = .foreach_init_lists, .a = @intCast(lists) });
            c.depth -= @intCast(lists);
            c.push(2);
        } else {
            _ = try c.emit(.{ .op = .foreach_init, .b = @intFromBool(pairs) });
            c.push(1);
        }
        c.label = c.here();
        const top = try c.emit(.{
            .op = if (lists > 1) .foreach_next_lists else .foreach_next,
            .x = if (pairs) 2 else @intFromBool(collect),
            .a = ti,
        });
        var loop: Loop = .{ .body_depth = state };
        const body_start = c.here();
        if (collect) {
            try c.loops.append(c.big, &loop);
            defer _ = c.loops.pop();
            try c.compileScriptAs(body, .used);
            _ = try c.emit(.{ .op = .lmap_add });
            c.depth -= 1;
        } else try c.loopBody(&loop, body);
        const body_end = c.here();
        _ = try c.emit(.{ .op = .jump, .a = top });
        const end = c.here();
        c.label = end;
        c.ins.items[top].b = end;
        for (loop.breaks.items) |j| c.ins.items[j].a = end;
        for (loop.conts.items) |j| c.ins.items[j].a = top;
        try c.loopRange(body_start, body_end, .{ .brk = end, .cont = top, .depth = state, .ctx = if (pairs) .dict_for else if (collect) .lmap else .foreach, .loop = cmd });
        _ = try c.emit(.{ .op = .pop });
        _ = try c.emit(.{ .op = .pop });
        c.depth = base;
        if (!collect) _ = try c.emit(.{ .op = .push_empty });
        c.push(1);
        try c.closeGuard(cmd, base, g, start);
        return true;
    }
};

/// Compiles the body of a proc. The slots of the parameters come first.
/// A build without the module `ztcl::probe` compiles no probe code.
const probe_on = @import("probe.zig").enabled;

pub fn compileProc(it: *Interp, p: *interp.Proc, s: *interp.Script) Error!*Code {
    if (try compileProcAs(it, p, s, false)) |code| return code;
    return (try compileProcAs(it, p, s, true)).?;
}

/// `compileProc`, or null when the code needs `wide` and `wide` is false.
fn compileProcAs(it: *Interp, p: *interp.Proc, s: *interp.Script, wide: bool) Error!?*Code {
    const a = it.alloc();
    var scratch: std.heap.ArenaAllocator = .init(it.heap.backing);
    defer scratch.deinit();
    var c: Compiler = .{ .it = it, .a = scratch.allocator(), .keep = a, .big = it.heap.backing, .wide = wide };
    defer c.freeLists();
    for (p.params) |prm| try c.names.append(c.big, prm.name);
    if (p.has_args) try c.names.append(c.big, "args");
    const params: u32 = @intCast(c.names.items.len);
    const lines = if (probe_on and it.traces.probes != null) try @import("probe.zig").linesFor(it, p) else null;
    defer if (lines) |l| {
        @import("probe.zig").embedderAlloc(it).free(l);
        c.bases.deinit(@import("probe.zig").embedderAlloc(it));
    };
    if (lines) |l| {
        c.probe_lines = l;
        try c.walk(s, 0);
        if (@import("probe.zig").wantsLine(l, 0)) _ = try c.emit(.{ .op = .probe, .a = 0 });
    }
    try c.compileScript(s);
    _ = try c.emit(.{ .op = .ret });
    try c.finish();
    if (c.too_wide) return null;
    if (lines != null) try @import("probe.zig").noteScripts(it, p, &c.bases);
    const code = try a.create(Code);
    code.* = .{
        .ins = try a.dupe(Ins, c.ins.items),
        .lits = c.lits.items,
        .sites = try a.dupe(*Cmd, c.sites.items),
        .words = try a.dupe(*const Word, c.words.items),
        .nodes = try a.dupe(*const Node, c.nodes.items),
        .tables = try c.keepTables(a),
        .ranges = try c.keepRanges(a),
        .names = try a.dupe([]const u8, c.names.items),
        .max_stack = c.max + 1,
        .params = params,
        .probed = if (lines != null) p else null,
    };
    // The interps of the process keep one copy of the read-only parts.
    _ = @import("codestore.zig").share(it.heap, code);
    // Test builds only: the JIT verifier checks each proc body.
    if (@import("builtin").is_test) @import("jit/verify.zig").testHook(code);
    if (compile_hook) |h| h(it, code);
    return code;
}

/// A function that gets each new `Code`: `--spec-dump` of the `ztcl`
/// program writes its raw form for the validator of the spec
/// (docs/dev/spec.md). Null in each other run.
pub var compile_hook: ?*const fn (*Interp, *const Code) void = null;

/// Compiles a script that runs in any frame. Its variables use names.
pub fn compileNamed(it: *Interp, s: *interp.Script) Error!*Code {
    return compileNamedAs(it, s, false);
}

/// `compileNamed` for a caller that drops the result of the script. The
/// last command then drops its result too, so a `dict` or `lset` on a
/// variable can keep the ownership of its value and write it in place,
/// as in the loop of a proc body. The result of the code is empty.
pub fn compileDropped(it: *Interp, s: *interp.Script) Error!*Code {
    return compileNamedAs(it, s, true);
}

fn compileNamedAs(it: *Interp, s: *interp.Script, drop: bool) Error!*Code {
    if (try compileNamedWide(it, s, drop, false)) |code| return code;
    return (try compileNamedWide(it, s, drop, true)).?;
}

/// `compileNamedAs`, or null when the code needs `wide` and `wide` is
/// false.
fn compileNamedWide(it: *Interp, s: *interp.Script, drop: bool, wide: bool) Error!?*Code {
    const a = it.alloc();
    var scratch: std.heap.ArenaAllocator = .init(it.heap.backing);
    defer scratch.deinit();
    var c: Compiler = .{ .it = it, .a = scratch.allocator(), .keep = a, .big = it.heap.backing, .named = true, .wide = wide };
    defer c.freeLists();
    // A script of a proc body with probes gets the probes of its lines.
    const of = if (probe_on and it.traces.probes != null) @import("probe.zig").scriptOf(it, s) else null;
    const lines = if (of) |e| try @import("probe.zig").linesFor(it, e.proc) else null;
    // A body of the top level of the program of the debugger.
    const top_base = if (probe_on and of == null and it.traces.probes != null) @import("probe.zig").topBase(it, s) else null;
    defer if (lines != null or top_base != null) {
        if (lines) |l| @import("probe.zig").embedderAlloc(it).free(l);
        c.bases.deinit(@import("probe.zig").embedderAlloc(it));
    };
    if (lines) |l| {
        c.probe_lines = l;
        c.line_base = of.?.base;
        c.outer_line = @import("probe.zig").outerLine(s, of.?.base);
    } else if (top_base) |b| {
        c.probe_lines = &top_lines;
        c.line_base = b;
        c.outer_line = @import("probe.zig").outerLine(s, b);
    }
    if (drop) {
        try c.compileScriptAs(s, .pop);
        try c.emitPop();
        _ = try c.emit(.{ .op = .push_empty });
        c.push(1);
    } else try c.compileScript(s);
    _ = try c.emit(.{ .op = .ret });
    try c.finish();
    if (c.too_wide) return null;
    const hints = try a.alloc(u32, c.names.items.len);
    @memset(hints, 0);
    const code = try a.create(Code);
    code.* = .{
        .ins = try a.dupe(Ins, c.ins.items),
        .lits = c.lits.items,
        .sites = try a.dupe(*Cmd, c.sites.items),
        .words = try a.dupe(*const Word, c.words.items),
        .nodes = try a.dupe(*const Node, c.nodes.items),
        .tables = try c.keepTables(a),
        .ranges = try c.keepRanges(a),
        .names = try a.dupe([]const u8, c.names.items),
        .max_stack = c.max + 1,
        .params = 0,
        .named = true,
        .hints = hints,
        .probed = if (lines != null) of.?.proc else null,
        .probe_top = top_base != null,
    };
    if (compile_hook) |h| h(it, code);
    return code;
}

/// The lines of a body of the top level: each line.
const top_lines = [_]u32{std.math.maxInt(u32)};

// ---- The executor ----

inline fn cellAt(f: *Frame, slot: u32) *Var {
    return f.vars.items[slot].cell.settle();
}

/// Runs `dict incr` or `dict set` with the general command.
/// Inline: the JIT helpers also call it, and a call from `exec` made
/// bench/dictgrow.tcl 2 % longer.
inline fn dictSlow(it: *Interp, cmd: *Cmd, args: []const Value) Error!Value {
    var argv: [5]Value = undefined;
    for (cmd.words[0..3], 0..) |w, k| argv[k] = w.kind.lit;
    @memcpy(argv[3..][0..args.len], args);
    return dict.cmdDict(it, argv[0 .. 3 + args.len], cmd);
}

/// The cell of a slot for a read, or null when the name has no cell.
inline fn readCell(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, slot: u32) ?*Var {
    if (isNamed(named, code)) return it.slotCell(code.names[slot], &code.hints[slot]);
    return cellAt(f, slot);
}

/// The cell of a slot for a write. A name with no cell gets one.
inline fn writeCell(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, slot: u32) Allocator.Error!*Var {
    if (isNamed(named, code)) return it.cellOf(code.names[slot], &code.hints[slot]);
    return cellAt(f, slot);
}

/// A store to a cell that is an array, has traces, or links to an
/// element. It stays out of line to keep the registers of the loop.
noinline fn slowStore(it: *Interp, name: []const u8, v: *const Value) Error!void {
    @branchHint(.cold);
    return it.setVar(name, v.*);
}

/// The stores of one `foreach` pass from the first cell that is not
/// plain. `kind` is the `x` of `foreach_next`.
noinline fn slowForeach(it: *Interp, code: *const Code, table: []const u32, items: []const Value, at: usize, from: usize, kind: u8) Error!void {
    @branchHint(.cold);
    for (table[from..], from..) |slot, k| {
        try slowLoopStore(it, code.names[slot], if (at + k < items.len) items[at + k] else Value.empty, kind);
    }
}

pub inline fn step(it: *Interp) Error!void {
    if (it.compute_limit == 0) try it.limitOut();
    it.compute_limit -= 1;
    // Each value of this run is on the value stack or in a cell here.
    if (it.counter.trip >= it.mem_limit) try it.memPoint(true);
}

/// The integer of a slot, or null for any other content.
inline fn intSlot(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, slot: u32) ?i64 {
    const cell = readCell(named, it, f, code, slot) orelse return null;
    if (cell.v == .val and cell.v.val == .int) return cell.v.val.int;
    return null;
}

/// A plain cell that holds the text of an integer or of a double in its
/// canonical form gets the number. The string form stays the same, and
/// the next read of the cell needs no parse. An argument such as `2.5`
/// arrives as text, and a loop that multiplies with it parsed the text
/// on each pass.
fn shimmer(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, slot: u32) void {
    const cell = readCell(named, it, f, code, slot) orelse return;
    if (cell.v != .val or cell.v.val != .str) return;
    const text = cell.v.val.str;
    if (text.len == 0 or text.len > 24) return;
    if (value.parseInt(text)) |n| {
        var buf: [24]u8 = undefined;
        if (!std.mem.eql(u8, value.writeInt(&buf, n), text)) return;
        cell.v = .{ .val = .{ .int = n } };
        loopItem(it, text, .{ .int = n });
        return;
    }
    shimmerDouble(it, cell, text);
}

/// The number of a `shimmer` goes to the item of the last `foreach`
/// pass too, when the item still has the same text: the same bytes at
/// the same address. The text is canonical, so each view of the list
/// keeps the same string form (#287).
inline fn loopItem(it: *Interp, text: []const u8, n: Value) void {
    const item = it.loop_item orelse return;
    if (item.* != .str or item.str.ptr != text.ptr or item.str.len != text.len) return;
    item.* = n;
}

/// The double part of `shimmer`, out of line: most text is no number.
/// The text must be what the double prints as, so `1e3`, `2.50`, and
/// ` 2.5` stay text. In 8.6, `tcl_precision` changes what a double
/// prints as, at any later time, so the cell stays text there. 9.1 has
/// no `tcl_precision`.
/// `list_shimmer`: a plain cell of slot `i.a` that holds text gets the
/// list of the text, with the text as its string form, as a Tcl object
/// keeps both forms (#284). The string form stays the exact text, so
/// `{a  b}` keeps its two spaces. The next list read needs no parse,
/// and `lindex $l end` takes the fast path. Text that is no list stays
/// text, for the error of the command. The JIT calls this function too.
pub inline fn opListShimmer(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    _ = .{ stack, sp };
    // The target of the cell, with no settle: `slotCell` and `cellAt`
    // settle an owned list, which ends the ownership, and the next
    // `lset` after `lindex` then copied the whole list, at the top level
    // and in a proc. Only a cell with text changes here.
    const cell: *Var = if (isNamed(named, code)) it.slotTarget(code.names[i.a], &code.hints[i.a]) orelse return else f.vars.items[i.a].cell.target();
    if (cell.v != .val or (cell.v.val != .str and cell.v.val != .bytes)) return;
    return listShimmer(it, cell);
}

/// True for a value that `list_shimmer` changes: text or bytes.
inline fn shimmers(v: Value) bool {
    return v == .str or v == .bytes;
}

noinline fn listShimmer(it: *Interp, cell: anytype) Error!void {
    // Bytes, such as a file read with `rb`, have the text of their
    // string form: the list keeps that text, as for text.
    const text = if (cell.v.val == .str) cell.v.val.str else try it.str(cell.v.val);
    const items = value.Value.asList(.{ .str = text }, it.alloc()) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.BadList => return,
    };
    // A list of one item reads as the number of its item, and one of no
    // items as empty (`Value.asInt`, `isEmpty`), but the text `{5}` is
    // no number and `" "` is not empty. Such text stays text.
    if (items.len < 2) return;
    const l = try value.wrapList(it.alloc(), @constCast(items));
    l.list.obj.str = text;
    l.list.obj.str_for = items.len;
    cell.v = .{ .val = l };
}

noinline fn shimmerDouble(it: *Interp, cell: anytype, text: []const u8) void {
    const d = canonicalDouble(it, text) orelse return;
    cell.v = .{ .val = .{ .double = d } };
    loopItem(it, text, .{ .double = d });
}

/// The double of a text of 1 to 24 bytes that is what the double prints
/// as, in 9.1 only, as for `shimmerDouble`. A text that starts with no
/// digit and no minus sign, such as `Inf`, stays text.
fn canonicalDouble(it: *Interp, text: []const u8) ?f64 {
    if (!it.tcl9() or value.precision != 0) return null;
    if (text.len == 0 or text.len > 24) return null;
    const c = text[0];
    if (c != '-' and (c < '0' or c > '9')) return null;
    const d = value.parseDouble(text) orelse return null;
    // The text is at most 24 bytes; the list of the formatter grows in steps.
    var buf: [1024]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const back = value.formatDouble(fba.allocator(), d) catch return null;
    if (!std.mem.eql(u8, back, text)) return null;
    return d;
}

/// Reads a slot on the slow path. An unset variable is an error.
noinline fn readSlot(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, slot: u32) Error!Value {
    if (readCell(named, it, f, code, slot)) |cell| {
        if (cell.v == .val) return cell.v.val;
    }
    const r: interp.VarRef = .{ .name = code.names[slot] };
    return it.readRef(&r);
}

/// The result of a common operator on two integers, or null for an
/// overflow or another operator. The integer needs no 32-byte value on
/// the way, so the common path stays short.
inline fn intFast(op: expr.BinOp, a: i64, b: i64) ?i64 {
    const r = switch (op) {
        .add => @addWithOverflow(a, b),
        .sub => @subWithOverflow(a, b),
        .mul => @mulWithOverflow(a, b),
        .lt => return @intFromBool(a < b),
        .le => return @intFromBool(a <= b),
        .gt => return @intFromBool(a > b),
        .ge => return @intFromBool(a >= b),
        .eq => return @intFromBool(a == b),
        .ne => return @intFromBool(a != b),
        else => return null,
    };
    if (r[1] != 0) {
        @branchHint(.cold);
        return null;
    }
    return r[0];
}

/// True when `a + b` fits in 64 bits.
inline fn addFits(a: i64, b: i64) bool {
    if (@addWithOverflow(a, b)[1] != 0) {
        @branchHint(.cold);
        return false;
    }
    return true;
}

inline fn intCompare(op: expr.BinOp, a: i64, b: i64) bool {
    return switch (op) {
        .lt => a < b,
        .le => a <= b,
        .gt => a > b,
        .ge => a >= b,
        .eq => a == b,
        else => a != b,
    };
}

/// The arithmetic and the compares of `expr.binaryOp` on two numbers
/// when one is a double and the other is a double or an integer, with
/// no call and with no copy of a value: a copy of the whole value right
/// after a write of its number and tag waits for the store. The result is
/// the result of `binaryOp`, bit for bit. Null
/// for each other case: a NaN operand or result (the errors of
/// `binaryOp`), another operator, or another kind of value (#2471).
inline fn dblFast(op: expr.BinOp, x: *const Value, y: *const Value) ?Value {
    const fx: f64 = switch (x.*) {
        .double => |d| d,
        .int => |n| if (y.* == .double and exact(n)) @floatFromInt(n) else return null,
        else => return null,
    };
    const fy: f64 = switch (y.*) {
        .double => |d| d,
        .int => |n| if (exact(n)) @floatFromInt(n) else return null,
        else => return null,
    };
    if (std.math.isNan(fx) or std.math.isNan(fy)) return null;
    const r: f64 = switch (op) {
        .add => fx + fy,
        .sub => fx - fy,
        .mul => fx * fy,
        .div => fx / fy,
        .lt => return .{ .int = @intFromBool(fx < fy) },
        .le => return .{ .int = @intFromBool(fx <= fy) },
        .gt => return .{ .int = @intFromBool(fx > fy) },
        .ge => return .{ .int = @intFromBool(fx >= fy) },
        .eq => return .{ .int = @intFromBool(fx == fy) },
        .ne => return .{ .int = @intFromBool(fx != fy) },
        else => return null,
    };
    if (std.math.isNan(r)) return null;
    return .{ .double = r };
}

/// True when `n` converts to a double with no rounding: |n| <= 2^53.
/// A larger integer goes to `binaryOp`.
inline fn exact(n: i64) bool {
    return n >= -(1 << 53) and n <= (1 << 53);
}

/// The operator on two values that are not both integers.
noinline fn slowBinary(it: *Interp, op: expr.BinOp, x: Value, y: Value) Error!Value {
    if (x == .int and y == .int) return expr.intOp(it, op, x.int, y.int);
    if (dblFast(op, &x, &y)) |r| return r;
    return expr.binaryOp(it, op, x, y);
}

noinline fn slowIncr(it: *Interp, name: []const u8, by: Value) Error!Value {
    const argv = [_]Value{ .{ .str = "incr" }, .{ .str = name }, by };
    return cmds.cmdIncr(it, &argv, null);
}

/// `lappend` by the general path. In a proc the read of the variable runs
/// no read trace, as the compiled `lappend` of Tcl reads it; at the top
/// level it runs the trace, as in Tcl. Code that finds its variables by
/// name, such as the script of `catch`, can run in both.
noinline fn slowLappend(it: *Interp, name: []const u8, v: Value, quiet: bool) Error!Value {
    const argv = [_]Value{ .{ .str = "lappend" }, .{ .str = name }, v };
    if (quiet or cmds.inProc(it)) return listcmd.lappendQuiet(it, &argv);
    return cmds.cmdLappend(it, &argv, null);
}

/// Appends values to a slot. A string in the cell grows in place, and
/// an integer part makes no string of its own.
/// Inline: the JIT helpers also call it, and a call from `exec` made
/// bench/strbuild.tcl 3.5 % longer.
inline fn appendValues(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, slot: u32, vals: []const Value) Error!Value {
    const found = readCell(named, it, f, code, slot);
    if (found != null and found.?.v == .val) {
        if (try cmds.appendBytes(it, found.?.v.val, vals)) |out| {
            found.?.v = .{ .val = out };
            return out;
        }
    }
    if (found == null or found.?.v != .val or found.?.v.val != .str) {
        if (it.traces.vars > 0 and vals.len > 1) {
            // A traced variable gets one write for each value (ztcl#2490).
            var res = Value.empty;
            for (vals) |v| res = try cmds.cmdAppend(it, &.{ .{ .str = "append" }, .{ .str = code.names[slot] }, v }, null);
            return res;
        }
        const one = if (vals.len == 1) vals[0] else try concatValues(it, vals);
        const argv = [_]Value{ .{ .str = "append" }, .{ .str = code.names[slot] }, one };
        return cmds.cmdAppend(it, &argv, null);
    }
    var nums: [max_append][24]u8 = undefined;
    var texts: [max_append][]const u8 = undefined;
    for (vals, 0..) |v, k| {
        texts[k] = if (v == .int) value.writeInt(&nums[k], v.int) else try it.str(v);
    }
    const out: Value = .{ .str = try it.appendStr(found.?.v.val.str, texts[0..vals.len]) };
    found.?.v = .{ .val = out };
    return out;
}

fn concatValues(it: *Interp, vals: []const Value) Error!Value {
    // An integer formats in a small buffer, so it makes no string of
    // its own in the arena.
    var nums: [8][24]u8 = undefined;
    var small: [8][]const u8 = undefined;
    const texts = if (vals.len <= small.len) small[0..vals.len] else try it.alloc().alloc([]const u8, vals.len);
    var total: usize = 0;
    for (vals, texts, 0..) |v, *t, k| {
        if (v == .int and k < nums.len) {
            t.* = value.writeInt(&nums[k], v.int);
        } else t.* = try it.str(v);
        total += t.len;
    }
    const out = try it.alloc().alloc(u8, total);
    var at: usize = 0;
    for (texts) |t| {
        @memcpy(out[at .. at + t.len], t);
        at += t.len;
    }
    return .{ .str = out };
}

/// Runs the code of a proc in the current frame.
pub fn run(it: *Interp, code: *Code) Error!Value {
    return runInline(it, code);
}

/// `run` inline, for the fast proc call.
pub inline fn runInline(it: *Interp, code: *Code) Error!Value {
    // A call from a script with machine code that is ready takes the
    // short entry. A host entry (nest 0) takes the full path.
    if (jit.built and it.jit != null and it.nest != 0 and code.jit_state == .ready) {
        if (jit.readyFn(it, code)) |f| return runReady(it, code, f, false);
    }
    return runFull(it, code);
}

/// `runInline` for a proc body in a new frame that has each name of the
/// body: the machine code starts at address 0 with no check of the
/// entry table.
pub inline fn runStart(it: *Interp, code: *Code) Error!Value {
    if (jit.built and it.jit != null and it.nest != 0 and code.jit_state == .ready) {
        if (jit.readyFn(it, code)) |f| return runReady(it, code, f, true);
    }
    return runFull(it, code);
}

/// `run` for machine code that is ready, not at a host entry. The
/// checks and the limits are those of `runFull`.
inline fn runReady(it: *Interp, code: *Code, f: *jit.Fn, comptime start: bool) Error!Value {
    const clean = gc.precise and it.gc.token;
    if (gc.precise) it.gc.token = false;
    try it.checkNative();
    if (it.nest >= it.max_nest) return it.levelFail();
    it.nest += 1;
    defer it.nest -= 1;
    // The clean chain of a precise build, as in `runFull`: the code of
    // the JIT keeps each value on the word stack or in a cell (#2526).
    const outer_clean = it.gc.clean_nest;
    const pin_mark = if (gc.precise) it.gc.pins.items.len else 0;
    defer if (clean) {
        it.gc.clean_nest = outer_clean;
        it.gc.pins.items.len = pin_mark;
    };
    if (clean) {
        try it.pin(@intFromPtr(code));
        it.gc.clean_nest = it.nest;
    }
    const mark = it.stackMark();
    defer it.stackRelease(mark);
    const stack = try it.stackAllocPub(code.max_stack);
    var pc: u32 = 0;
    var sp: u32 = 0;
    const st = if (start) jit.enterStart(it, f, code, stack.ptr, &pc, &sp) else @call(.always_inline, jit.enter, .{ it, f, code, stack.ptr, &pc, &sp });
    if (st == .done) return stack[sp - 1];
    return runRest(it, code, f, stack.ptr, pc, sp, st);
}

fn runFull(it: *Interp, code: *Code) Error!Value {
    const host = it.nest == 0 and it.heap.scopes == 0;
    if (host) it.heap.scopes = 1;
    defer if (host) {
        it.heap.scopes = 0;
    };
    // Each path into this function that does not set the token ends the
    // clean chain, so a new caller is safe with no change.
    const clean = gc.precise and it.gc.token;
    if (gc.precise) it.gc.token = false;
    try it.checkNative();
    if (it.nest >= it.max_nest) return it.levelFail();
    it.nest += 1;
    defer it.nest -= 1;
    const outer_clean = it.gc.clean_nest;
    const pin_mark = if (gc.precise) it.gc.pins.items.len else 0;
    defer if (clean) {
        it.gc.clean_nest = outer_clean;
        it.gc.pins.items.len = pin_mark;
    };
    if (clean) {
        try it.pin(@intFromPtr(code));
        it.gc.clean_nest = it.nest;
    }
    const mark = it.stackMark();
    defer it.stackRelease(mark);
    const stack = try it.stackAllocPub(code.max_stack);
    // The machine code of the JIT, when it has a function for the code.
    const jf: ?*jit.Fn = if (jit.built and it.jit != null) jit.prepare(it, code) else null;
    // The function of a module from `ztcl compile --wasm`.
    const af: ?u32 = if (aot.built) aot.prepare(it, code) else null;
    return runLoop(it, code, jf, af, stack.ptr, 0, 0, null);
}

/// `runLoop` after a short entry that did not end with a result.
pub noinline fn runRest(it: *Interp, code: *Code, f: *jit.Fn, stack: [*]Value, pc: u32, sp: u32, st: jit.Status) Error!Value {
    return runLoop(it, code, f, null, stack, pc, sp, st);
}

/// The loop of `run`: the machine code or `exec`, then the error trace,
/// `break`, and `continue` of the ranges. `first` is the status of an
/// entry that already ran.
inline fn runLoop(it: *Interp, code: *Code, jf: ?*jit.Fn, af: ?u32, stack: [*]Value, pc_in: u32, sp_in: u32, first: ?jit.Status) Error!Value {
    var pc = pc_in;
    var sp = sp_in;
    var status = first;
    while (true) {
        const out: Error!Value = blk: {
            if (jit.built) if (jf) |f| {
                const st = status orelse jit.enter(it, f, code, stack, &pc, &sp);
                status = null;
                switch (st) {
                    .done => break :blk stack[sp - 1],
                    .failed => break :blk jit.lastError(it),
                    .fallback => {},
                }
            };
            if (aot.built) if (af) |f| {
                switch (aot.enter(it, f, code, stack, &pc, &sp)) {
                    .done => break :blk stack[sp - 1],
                    .failed => break :blk aot.lastError(),
                    .fallback => {},
                }
            };
            break :blk if (one_exec)
                exec(.runtime, it, code, stack, &pc, &sp)
            else if (code.named)
                exec(.yes, it, code, stack, &pc, &sp)
            else
                exec(.no, it, code, stack, &pc, &sp);
        };
        return out catch |e| {
            // A cold block counts as the place of its guard.
            if (code.ins[pc].op == .eval_cmd and code.ins[pc].x == 1) pc = code.ins[pc].b;
            switch (e) {
                error.TclError, error.OutOfMemory => {
                    const err = it.limitError(e);
                    if (err != error.TclError) return err;
                    for (code.ranges) |r| {
                        if (pc < r.start or pc >= r.end) continue;
                        if (r.cmd()) |cmd| {
                            _ = it.noteLine(cmd, err) catch {};
                        } else if (r.info().loop) |lc| {
                            const last = lc.words.len - 1;
                            // The result is `err`.
                            switch (r.info().ctx) {
                                .none => {},
                                .foreach => cmds.bodyContext(it, err, lc, last, true, "(\"foreach\" body line {d})") catch {},
                                .lmap => cmds.bodyContext(it, err, lc, last, true, "(\"lmap\" body line {d})") catch {},
                                .dict_for => cmds.bodyContext(it, err, lc, last, true, "(\"dict for\" body line {d})") catch {},
                                .while_body => cmds.bodyContext(it, err, lc, 2, false, "(\"while\" body line {d})") catch {},
                                .for_body => cmds.bodyContext(it, err, lc, 4, false, "(\"for\" body line {d})") catch {},
                                .for_start => cmds.bodyContext(it, err, lc, 1, false, "(\"for\" initial command)") catch {},
                                .for_next => cmds.bodyContext(it, err, lc, 3, false, "(\"for\" loop-end command)") catch {},
                                .if_body => cmds.ifBodyContext(it, lc, r.info().word),
                            }
                        }
                    }
                    return err;
                },
                error.TclBreak, error.TclContinue => {
                    for (code.ranges) |r| {
                        if (pc >= r.start and pc < r.end) if (r.cmd()) |cmd| {
                            it.err.exc_cmd = cmd;
                            break;
                        };
                    }
                    const target = for (code.ranges) |r| {
                        if (pc < r.start or pc >= r.end or r.cmd() != null) continue;
                        const l = r.info();
                        const t = if (e == error.TclBreak) l.brk else l.cont;
                        if (t == no_target) continue;
                        sp = l.depth;
                        break t;
                    } else return e;
                    // A loop caught it: no command keeps the trace of it.
                    it.err.exc_cmd = null;
                    pc = target;
                    continue;
                },
                error.TclReturn, error.TclCustom => {
                    for (code.ranges) |r| {
                        if (pc >= r.start and pc < r.end) if (r.cmd()) |cmd| {
                            it.err.exc_cmd = cmd;
                            break;
                        };
                    }
                    return e;
                },
            }
        };
    }
}

// ---- The instructions ----
//
// Each function runs one instruction. It reads and writes the value
// stack at the offsets of `sp`, and it changes neither `sp` nor `pc`.
// `exec` applies the stack effect and the jump. The helpers of the JIT
// call the same functions, so each instruction has one implementation.
// A function for an instruction with two successors returns true for the
// jump. `ret` has no function: `exec` returns the top of the stack.

pub inline fn opPush(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    _ = .{ named, it, f };
    stack[sp] = code.lits[i.a];
}

pub inline fn opPushEmpty(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    _ = .{ named, it, f, code, i };
    stack[sp] = Value.empty;
}

pub inline fn opPop(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    _ = .{ named, it, f, code, stack, sp, i };
}

pub inline fn opLoad(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    if (!isNamed(named, code)) {
        const raw = f.vars.items[i.a].cell;
        if (raw.v == .val and (i.x != load_shimmer or !shimmers(raw.v.val))) {
            stack[sp] = raw.v.val;
            return;
        }
        return loadSlow(it, f, code, stack, sp, i);
    }
    // A peek (`x` 1) of a list that the cell owns keeps it owned, as in a
    // proc (`loadSlow`): `lset` at the top level of a script then
    // changes the list in place after `lindex $l $i` read it.
    // `slotCell` settles the cell, which ends the ownership.
    if (i.x == load_shimmer) try opListShimmer(named, it, f, code, stack, sp, i);
    if (i.x != 0 and it.traces.vars == 0) if (it.slotTarget(code.names[i.a], &code.hints[i.a])) |t| switch (t.v) {
        .owned => |v| {
            stack[sp] = v;
            return;
        },
        .val => |v| {
            stack[sp] = v;
            return;
        },
        else => {},
    };
    const cell = readCell(named, it, f, code, i.a);
    if (cell != null and cell.?.v == .val) {
        stack[sp] = cell.?.v.val;
        return;
    }
    const r: interp.VarRef = .{ .name = code.names[i.a] };
    stack[sp] = try it.readRef(&r);
}

/// `load` of a slot of a proc with no plain value in the cell: a link,
/// an owned list, or another form.
noinline fn loadSlow(it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    if (i.x == load_shimmer) try opListShimmer(.no, it, f, code, stack, sp, i);
    const raw = f.vars.items[i.a].cell;
    if (i.x != 0 and it.traces.vars == 0) {
        const t = raw.target();
        if (t.v == .owned) {
            stack[sp] = t.v.owned;
            return;
        }
    }
    const cell = raw.settle();
    if (cell.v == .val) {
        stack[sp] = cell.v.val;
    } else {
        const r: interp.VarRef = .{ .name = code.names[i.a] };
        stack[sp] = try it.readRef(&r);
    }
}

/// Writes `stack[sp - 1]` to slot `i.a`.
inline fn storeTop(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    const cell = try writeCell(named, it, f, code, i.a);
    if (cell.v == .val) {
        cell.v.val = stack[sp - 1];
    } else try storeOther(it, cell, code.names[i.a], &stack[sp - 1]);
}

/// A store to a cell with no value: a plain store gives the cell its
/// value, and each other form goes to `setVar`. The value on the stack
/// becomes the result of `set`: a write trace can change it or unset
/// the variable (ztcl#2483).
noinline fn storeOther(it: *Interp, cell: *Var, name: []const u8, v: *Value) Error!void {
    if (!cell.plainStore()) {
        v.* = try it.setVarResult(name, v.*);
        return;
    }
    cell.v = .{ .val = v.* };
}

pub inline fn opStore(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    return storeTop(named, it, f, code, stack, sp, i);
}

pub inline fn opStorePop(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    return storeTop(named, it, f, code, stack, sp, i);
}

pub inline fn opLlength(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    _ = .{ named, f, code, i };
    const v = stack[sp - 1];
    const n = if (v == .list) v.list.len else try lengthOf(it, v);
    stack[sp - 1] = .{ .int = @intCast(n) };
}

pub inline fn opLindex(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    _ = .{ named, f, code, i };
    const l = stack[sp - 2];
    const at = stack[sp - 1];
    // An index out of the list in 8.6 runs the general command, for the
    // 32-bit rule of `cmds.index`. A series of `lseq` goes to the command
    // too, which reads it with no list (#2519).
    if (at == .int and l != .series and (it.tcl9() or (at.int >= 0 and at.int < (try it.list(l)).len))) {
        const items = try it.list(l);
        stack[sp - 2] = if (at.int >= 0 and at.int < items.len) items[@intCast(at.int)] else Value.empty;
    } else if (try lindexText(it, l, at)) |item| {
        stack[sp - 2] = item;
    } else {
        const argv = [_]Value{ .{ .str = "lindex" }, l, at };
        stack[sp - 2] = try cmds.cmdLindex(it, &argv, null);
    }
    // The item now has a second holder.
    value.dropStamp(stack[sp - 2]);
}

/// The length of a value that is no list value. A series of `lseq` makes
/// no list (#2519). Not inline, as `seriesCmd`.
noinline fn lengthOf(it: *Interp, v: Value) Error!usize {
    if (v == .series) return @intCast(v.series.len);
    return (try it.list(v)).len;
}

/// Puts the list of the series at `v` in its place (#2519). Not inline,
/// as `seriesCmd`.
noinline fn seriesToList(it: *Interp, v: *Value) Error!void {
    @branchHint(.cold);
    const l = try it.seriesList(v.series);
    v.* = .{ .list = l };
}

/// Runs the command `f` on a series of `lseq` (#2519). Not inline: the
/// words of the call would make the frame of `exec` larger, and a deep
/// recursion would end at another depth than with the JIT.
noinline fn seriesCmd(it: *Interp, f: *const fn (*Interp, []const Value, ?*Cmd) Error!Value, name: []const u8, args: []const Value) Error!Value {
    @branchHint(.cold);
    var argv: [4]Value = undefined;
    argv[0] = .{ .str = name };
    @memcpy(argv[1 .. 1 + args.len], args);
    return f(it, argv[0 .. 1 + args.len], null);
}

/// The item of a list value `l` at an index text `at`, such as `end` or
/// `end-1`, as `lindex` reads it. Null for each other case: an index
/// out of the list, a text that is no index, or a value that is no list
/// yet. The general command then gives the empty result of 8.6 or 9.1,
/// or the error.
fn lindexText(it: *Interp, l: Value, at: Value) Error!?Value {
    if (l != .list or at != .str) return null;
    const n = listcmd.index(it, at, l.list.len) catch |e| switch (e) {
        error.TclError => return null,
        else => return e,
    };
    if (n < 0 or n >= l.list.len) return null;
    return l.list.items()[@intCast(n)];
}

/// `lindex` with `i.a` indexes. Integer indexes inside lists walk the
/// items with no copy. Each other case runs the general command from
/// the start, so the errors and the checks of the later indexes are
/// those of `cmds.cmdLindex`.
pub inline fn opLindexMulti(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    _ = .{ named, f, code };
    const vals = stack[sp - 1 - i.a .. sp];
    vals[0] = try lindexMulti(it, vals);
    // The item now has a second holder.
    value.dropStamp(vals[0]);
}

/// `lindex_slots`: the reads in the order of the words, then the rules
/// of `lindex_multi`. The list of an owned cell stays owned, as with
/// `load` with `x` 1.
pub inline fn opLindexSlots(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    stack[sp] = try lindexSlots(named, it, f, code, code.tables[i.a]);
    value.dropStamp(stack[sp]);
}

noinline fn lindexSlots(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, table: []const u32) Error!Value {
    var vals: [max_indexes + 1]Value = undefined;
    for (table, 0..) |t, k| {
        if (t & lit_bit != 0) {
            vals[k] = code.lits[t & ~lit_bit];
            continue;
        }
        if (k == 0) {
            // The list stays owned: the result is an item, and `lset` at
            // the top level of a script then writes in place.
            const raw: ?*Var = if (isNamed(named, code)) it.slotTarget(code.names[t], &code.hints[t]) else f.vars.items[t].cell.target();
            if (raw) |r| if (r.v == .owned and it.traces.vars == 0) {
                vals[0] = r.v.owned;
                continue;
            };
        }
        vals[k] = try readSlot(named, it, f, code, t);
    }
    return lindexMulti(it, vals[0..table.len]);
}

noinline fn lindexMulti(it: *Interp, vals: []const Value) Error!Value {
    var cur = vals[0];
    for (vals[1..]) |at| {
        if (cur != .list or at != .int or at.int < 0 or at.int >= cur.list.len) break;
        cur = cur.list.items()[@intCast(at.int)];
    } else return cur;
    var argv: [max_indexes + 2]Value = undefined;
    argv[0] = .{ .str = "lindex" };
    @memcpy(argv[1..][0..vals.len], vals);
    return cmds.cmdLindex(it, argv[0 .. vals.len + 1], null);
}

pub inline fn opStringLength(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    _ = .{ named, f, code, i };
    // A copy first: the new union overlaps the old one.
    const v = stack[sp - 1];
    const n = try cmds.lengthOf(it, v);
    stack[sp - 1] = .{ .int = @intCast(n) };
}

pub inline fn opStringIndex(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    _ = .{ named, f, code, i };
    const argv = [_]Value{ .{ .str = "string" }, .{ .str = "index" }, stack[sp - 2], stack[sp - 1] };
    stack[sp - 2] = try cmds.cmdString(it, &argv, null);
}

/// `dict get $d $key`: the result, the error text, and the error code
/// of `cmdDict`. The result is a copy of an item, so it holds no part of
/// the buffer of an owned dict.
pub inline fn opDictGet(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    _ = .{ named, f, code, i };
    stack[sp - 2] = try dict.getOne(it, stack[sp - 2], stack[sp - 1]);
    // The item now has a second holder.
    value.dropStamp(stack[sp - 2]);
}

pub inline fn opDictExists(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    _ = .{ named, f, code, i };
    stack[sp - 2] = try @call(.never_inline, dict.existsOne, .{ it, stack[sp - 2], stack[sp - 1] });
}

pub inline fn opDictSize(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    _ = .{ named, f, code, i };
    stack[sp - 1] = try @call(.never_inline, dict.sizeOf, .{ it, stack[sp - 1] });
}

/// `lrange list first last` on the top three values. After a peek of an
/// owned list (`load` with `x` 1) the cell stays the owner, and the
/// result is a copy: a later write in place changes no item of the
/// result (#2487). A list that no cell owns can give a view, as the
/// command does.
/// `lrange_assign`: the items of the range go to the slots of the next
/// instruction, a `lassign_drop`, as `lrange` then `lassign_drop` would
/// write them, and the integer 0 takes the place of the list. A series or
/// a long `lassign` leaves the range on the stack, as `lrange` does.
pub inline fn opLrangeAssign(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    const l = stack[sp - 3];
    const next = &@as([*]const Ins, @ptrCast(i))[1];
    std.debug.assert(next.op == .lassign_drop);
    const table = code.tables[next.a];
    if (l == .series or table.len > max_assign) {
        return opLrange(named, it, f, code, stack, sp, i);
    }
    const items = try it.list(l);
    const first = try listcmd.index(it, stack[sp - 2], items.len);
    const last = try listcmd.index(it, stack[sp - 1], items.len);
    const r = listcmd.clampRange(first, last, items.len);
    // A copy first: a store with a trace can run a script that changes
    // the list of an owned cell.
    var vals: [max_assign]Value = undefined;
    for (vals[0..table.len], 0..) |*v, k| {
        v.* = if (r != null and r.?[0] + k <= r.?[1]) items[r.?[0] + k] else Value.empty;
        // The item now has a second holder.
        value.dropStamp(v.*);
    }
    for (table, vals[0..table.len]) |slot, *v| {
        const cell = try writeCell(named, it, f, code, slot);
        if (cell.v == .val) {
            cell.v.val = v.*;
        } else if (cell.plainStore()) {
            cell.v = .{ .val = v.* };
        } else {
            try slowStore(it, code.names[slot], v);
        }
    }
    stack[sp - 3] = .{ .int = 0 };
}

/// The most names of a `lassign` of the compiler (`compileLassign`).
const max_assign = 8;

pub inline fn opLrange(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    _ = .{ named, f, code, i };
    const l = stack[sp - 3];
    if (l == .series) {
        stack[sp - 3] = try seriesCmd(it, listcmd.cmdLrange, "lrange", &.{ l, stack[sp - 2], stack[sp - 1] });
        return;
    }
    const items = try it.list(l);
    const first = try listcmd.index(it, stack[sp - 2], items.len);
    const last = try listcmd.index(it, stack[sp - 1], items.len);
    const r = listcmd.clampRange(first, last, items.len) orelse {
        stack[sp - 3] = Value.empty;
        return;
    };
    stack[sp - 3] = if (l == .list and l.list.obj.own_stamp == 0)
        try value.sublist(it.alloc(), l.list, r[0], r[1] + 1)
    else
        try value.newList(it.alloc(), items[r[0] .. r[1] + 1]);
}

/// True when a core command changed: the guard then jumps to the
/// general path, and uses no step.
pub inline fn guardJumps(it: *Interp) bool {
    const jumps = it.epoch != it.safe_epoch and !recheck(it);
    if (comptime interp.check_caches) {
        if (!jumps and !freshSafe(it)) std.debug.panic("check-caches: an inline form runs, but a core command changed (safe_epoch {d}, epoch {d})", .{ it.safe_epoch, it.epoch });
    }
    return jumps;
}

/// `-Dcheck-caches`: the condition of `recheck` with no epoch.
fn freshSafe(it: *Interp) bool {
    if (!baseSafe(it)) return false;
    return !(it.commands.shadowCount() != 0 and findShadow(it));
}

/// True: a core command changed, so the general path runs. `exec` runs
/// the two parts, `guardJumps` and `step`, as two calls, because the
/// joined form made the loop of the interpreter longer.
pub inline fn opGuard(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!bool {
    _ = .{ named, f, code, stack, sp, i };
    if (guardJumps(it)) return true;
    try step(it);
    return false;
}

/// The fast path of `guard_n` with `n` checks: true when no check of
/// the run needs its slow path. The epoch is current, the compute limit
/// has `n` units, and the memory count is below its trip point. No
/// instruction of the run allocates, so the count stays below the trip
/// point at each check, and the `n` checks only use `n` units.
pub inline fn checksPass(it: *Interp, n: u32) bool {
    if (it.epoch != it.safe_epoch or it.compute_limit < n or it.counter.trip >= it.mem_limit) return false;
    if (comptime interp.check_caches) _ = guardJumps(it);
    it.compute_limit -= n;
    return true;
}

/// The slow path of `guard_n`: its first check alone, as `guard` or
/// `step`. True when the guard jumps to its cold block.
pub noinline fn firstCheck(it: *Interp, i: *const Ins) Error!bool {
    @branchHint(.cold);
    if (i.x != 0 and guardJumps(it)) return true;
    try step(it);
    return false;
}

pub inline fn opProbe(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    _ = .{ named, f, stack, sp };
    if (code.probed) |p| @import("probe.zig").fireLine(it, p, i.a) else @import("probe.zig").fireTopLine(it, i.a);
}

pub inline fn opStep(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    _ = .{ named, f, code, stack, sp, i };
    try step(it);
}

pub inline fn opJump(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    _ = .{ named, it, f, code, stack, sp, i };
}

inline fn lassignOp(comptime named: Named, comptime drop: bool, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    const table = code.tables[i.a];
    const items = try it.list(stack[sp - 1]);
    for (table, 0..) |slot, k| {
        const v = if (k < items.len) &items[k] else &Value.empty;
        const cell = try writeCell(named, it, f, code, slot);
        if (cell.v == .val) {
            cell.v.val = v.*;
        } else if (cell.plainStore()) {
            cell.v = .{ .val = v.* };
        } else {
            try slowStore(it, code.names[slot], v);
        }
    }
    if (!drop) stack[sp - 1] = try value.newList(it.alloc(), items[@min(items.len, table.len)..]);
}

pub inline fn opLassign(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    return lassignOp(named, false, it, f, code, stack, sp, i);
}

pub inline fn opLassignDrop(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    // The integer of a `lrange_assign` marks the names as written. The
    // interpreter steps over this instruction; the JIT runs it, and it
    // has no work. The JIT then makes no list, as the interpreter, and
    // the memory counts agree (#2534).
    if (stack[sp - 1] == .int) {
        const prev = (@as([*]const Ins, @ptrCast(i)) - 1)[0];
        if (prev.op == .access and prev.x == @backingInt(Access.lrange_assign)) return;
    }
    return lassignOp(named, true, it, f, code, stack, sp, i);
}

inline fn lsetOp(comptime drop: bool, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    if (i.x != 0) return lsetPath(drop, it, f, code, stack, sp, i);
    const cell = f.vars.items[i.a].cell.target();
    if (try more.lsetOwned(it, cell, stack[sp - 2], stack[sp - 1])) {
        if (!drop) {
            const out = cell.v.owned;
            if (!tailDropped(f, code, i)) cell.v = .{ .val = out };
            stack[sp - 2] = out;
        }
    } else {
        const r = try lsetGeneral(it, code.sites[i.b], stack[sp - 2], stack[sp - 1]);
        if (!drop) stack[sp - 2] = r;
    }
}

/// `lset` with one index by the general command.
noinline fn lsetGeneral(it: *Interp, site: *Cmd, list: Value, v: Value) Error!Value {
    const argv = [4]Value{ site.words[0].kind.lit, site.words[1].kind.lit, list, v };
    return more.cmdLset(it, &argv, site);
}

/// `lset` with `i.x + 1` index words: `more.lsetOwnedPath` writes in
/// place, with the copy rules of the general command, and each other
/// case runs the general command.
noinline fn lsetPath(comptime drop: bool, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    const n: u32 = @as(u32, i.x) + 1;
    const vals = stack[sp - n - 1 .. sp];
    const cell = f.vars.items[i.a].cell.target();
    if (try more.lsetOwnedPath(it, cell, vals[0..n], vals[n])) {
        if (!drop) {
            const out = cell.v.owned;
            if (!tailDropped(f, code, i)) cell.v = .{ .val = out };
            vals[0] = out;
        }
    } else {
        const site = code.sites[i.b];
        var argv: [max_lset + 3]Value = undefined;
        argv[0] = site.words[0].kind.lit;
        argv[1] = site.words[1].kind.lit;
        @memcpy(argv[2..][0 .. n + 1], vals);
        const r = try more.cmdLset(it, argv[0 .. n + 3], site);
        if (!drop) vals[0] = r;
    }
}

pub inline fn opVarExists(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    _ = named;
    const cell = f.vars.items[i.a].cell.target();
    const there = if (cell.v == .traced or cell.v == .elem) try @import("trace.zig").exists(it, cell, code.names[i.a], null) else cell.exists();
    stack[sp] = .{ .int = @intFromBool(there) };
}

/// A read of an element of a plain array needs one lookup of the index,
/// and an integer index makes no string. Each other cell, a missing
/// element, and the default of an array go through `Interp.getElem`, with
/// its traces and its errors, as the read of `readRef` does.
pub inline fn opLoadElem(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    it.dropElem();
    var buf: [24]u8 = undefined;
    const key = stack[sp - 1];
    const idx = if (key == .int) value.writeInt(&buf, key.int) else try it.str(key);
    if (readCell(named, it, f, code, i.a)) |cell| if (cell.v == .arr) {
        if (cell.v.arr.get(idx)) |v| {
            stack[sp - 1] = v;
            return;
        }
    };
    stack[sp - 1] = try loadElemSlow(it, code.names[i.a], idx);
}

noinline fn loadElemSlow(it: *Interp, name: []const u8, idx: []const u8) Error!Value {
    @branchHint(.cold);
    // The index of an integer is in a buffer of the caller.
    return it.getElem(name, try it.alloc().dupe(u8, idx));
}

pub inline fn opGlobalLink(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    _ = .{ named, stack, sp };
    // `b` keeps the index of the entry in the global frame at the last
    // call: a guess that `linkGlobalSlot` checks by the name.
    return it.linkGlobalSlot(f, f.vars.items[i.a].cell, code.names[i.a], &@constCast(i).b);
}

/// A write to an element of a plain array, or of an unset variable,
/// needs no full name. Other cells go through `Interp.setVar`.
pub inline fn opStoreElem(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    it.dropElem();
    const v = stack[sp - 1];
    // An integer index gets its text on the native stack, as in
    // `opLoadElem`: a new key is a copy, and a key that is there needs
    // no text on the heap (#2487).
    var buf: [24]u8 = undefined;
    const key = stack[sp - 2];
    const idx = if (key == .int) value.writeInt(&buf, key.int) else try it.str(key);
    const cell = try writeCell(named, it, f, code, i.a);
    switch (cell.v) {
        .undef => {
            const m = try interp.newArray(it.alloc());
            cell.v = .{ .arr = m };
        },
        .arr => {},
        else => return storeElemSlow(it, code.names[i.a], idx, stack, sp),
    }
    const gop = try cell.v.arr.getOrPut(it.alloc(), idx);
    if (!gop.found_existing) gop.key_ptr.* = it.alloc().dupe(u8, idx) catch |e| {
        // The new entry is the last one, and its key is on the stack.
        _ = cell.v.arr.pop();
        return e;
    };
    gop.value_ptr.* = v;
    stack[sp - 2] = v;
}

/// `store_elem` on a cell with traces, a link to an element, or a
/// scalar value: the general write of the full name.
noinline fn storeElemSlow(it: *Interp, name: []const u8, idx: []const u8, stack: [*]Value, sp: u32) Error!void {
    @branchHint(.cold);
    const full = try std.fmt.allocPrint(it.alloc(), "{s}({s})", .{ name, idx });
    // The result after the write traces, as for `set` (ztcl#2483).
    stack[sp - 2] = try it.setVarResult(full, stack[sp - 1]);
}

pub inline fn opLset(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    _ = named;
    return lsetOp(false, it, f, code, stack, sp, i);
}

pub inline fn opLsetDrop(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    _ = named;
    return lsetOp(true, it, f, code, stack, sp, i);
}

pub inline fn opLsplice(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    _ = named;
    return lspliceOp(false, it, f, code, stack, sp, i);
}

pub inline fn opLspliceDrop(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    _ = named;
    return lspliceOp(true, it, f, code, stack, sp, i);
}

/// True when the inner command of an `lsplice` site reads its list as
/// `[K $x [set x {}]]` (the compiler checked the form of the words).
fn spliceK(site: *const Cmd) bool {
    const w = site.words[1].kind;
    return w == .single and w.single == .script;
}

/// True when the proc `name` returns its first argument and does
/// nothing more: `proc K {x y} {set x}`, or a body of `return $x` or
/// `return -level 0 $x`, with two arguments and no defaults. Then
/// `[K $x [set x {}]]` gives the value of `x` and leaves `x` empty.
fn isK(it: *Interp, name: []const u8) bool {
    const c = it.findCommand(name) orelse return false;
    if (c.impl != .proc) return false;
    const p = c.impl.proc;
    if (p.has_args or p.params.len != 2 or p.params[0].default != null or p.params[1].default != null) return false;
    if (p.body != .str) return false;
    const body = std.mem.trim(u8, p.body.str, " \t\r\n;");
    const a = p.params[0].name;
    for ([_][]const u8{ "set ", "return $", "return -level 0 $" }) |head| {
        if (body.len == head.len + a.len and std.mem.startsWith(u8, body, head) and std.mem.eql(u8, body[head.len..], a)) return true;
    }
    return false;
}

/// The compute units of the general form of an `lsplice` site past the
/// guard (one for `set`): one for the inner command, and with `K`, one
/// for each of `K`, its body, and `set x {}`.
fn spliceUnits(k: bool) u32 {
    return if (k) 4 else 1;
}

/// `set x [lreplace $x first last ?v ...?]` and `set x [linsert $x at
/// ?v ...?]`, and their forms with `[K $x [set x {}]]` (#1657). In Tcl
/// the list has no other holder there, and the command changes it in
/// place. Here the cell owns the list (`Interp.ownList`: one copy when
/// it does not), and the change goes in place in its buffer: the items
/// after the part move, and the buffer grows by doubling.
///
/// The op runs the steps of Tcl in their order. It reads `x`; with `K`,
/// it empties `x`, as `[set x {}]` does. Then it evaluates the words
/// after the list. The compiler checked that they are literals, plain
/// reads, and `lindex` or `llength` of such words, so they change no
/// variable, and with `K` they do not read `x`. An error of a word
/// leaves `x` as Tcl leaves it, and the op writes the lines of the
/// trace of the inner command and of `set` itself, as the range of a
/// command does: no range holds the op.
///
/// Each other case (no list in `x`, an index that does not parse, a `K`
/// that is not the identity, too few compute units) gives back the unit
/// of the guard and runs the `set` command of site `c` by the general
/// path before any word, so each error and side effect is that of Tcl.
noinline fn lspliceOp(comptime drop: bool, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    const site = code.sites[i.b];
    const outer = code.sites[i.c];
    const insert = site.words[0].kind.lit.str[1] == 'i';
    const k = spliceK(site);
    const first_cell = f.vars.items[i.a].cell.target();
    const units = spliceUnits(k);
    const cur: ?Value = blk: {
        if (it.compute_limit < units or it.traces.vars != 0) break :blk null;
        if (k and !isK(it, site.words[1].kind.single.script.cmds[0].words[0].kind.lit.str)) break :blk null;
        const v = switch (first_cell.v) {
            .val => |v| v,
            .owned => |v| v,
            else => break :blk null,
        };
        if (v != .list) _ = it.list(v) catch break :blk null;
        break :blk v;
    };
    if (cur == null) {
        // The general path charges the unit of `set` again.
        it.compute_limit += 1;
        const r = try it.evalCmd(outer);
        if (!drop) stack[sp] = r;
        return;
    }
    const was_owned = first_cell.v == .owned;
    it.compute_limit -= units;
    if (k) first_cell.v = .{ .val = Value.empty };
    // The words after the list.
    const words = site.words[2..];
    var args: [max_splice]Value = undefined;
    for (words, 0..) |*w, n| {
        args[n] = it.evalWord(w) catch |e| return it.noteLine(outer, it.noteLine(site, e));
    }
    const list = cur.?;
    // A word can add a variable to the frame, which moves the cells.
    const cell = f.vars.items[i.a].cell.target();
    const items = try it.list(list);
    // `set x [lrange $x first last]`: the start of the buffer moves to
    // the first item and the length drops, so a pop at either end of a
    // queue or a stack copies no item, and a next `lappend` grows in
    // place. Each square loop of pops and pushes was a copy of the list
    // for each pop (H31).
    if (site.words[0].kind.lit.str[2] == 'a') {
        const a0 = listcmd.index(it, args[0], items.len) catch |e| return it.noteLine(outer, it.noteLine(site, e));
        const a1 = listcmd.index(it, args[1], items.len) catch |e| return it.noteLine(outer, it.noteLine(site, e));
        if (k) cell.v = if (was_owned) .{ .owned = list } else .{ .val = list };
        const r = listcmd.clampRange(a0, a1, items.len) orelse {
            cell.v = .{ .val = Value.empty };
            if (!drop) stack[sp] = Value.empty;
            if (it.counter.trip >= it.mem_limit) try it.memPoint(true);
            return;
        };
        const own = (try it.ownList(cell)).?;
        const obj = cell.v.owned.list.obj;
        const keep = r[1] + 1 - r[0];
        // The items that go are zeros: an old item in the block kept its
        // value alive for the collector.
        @memset(std.mem.sliceAsBytes(obj.buf[0..r[0]]), 0);
        @memset(std.mem.sliceAsBytes(obj.buf[r[1] + 1 .. @max(obj.used, own.len)]), 0);
        obj.buf = obj.buf[r[0]..];
        obj.used = keep;
        return spliceDone(drop, it, f, code, stack, sp, i, cell, obj, keep);
    }
    const s = listcmd.spliceOf(it, insert, items.len, args[0..words.len]) catch |e| return it.noteLine(outer, it.noteLine(site, e));
    const vals = args[s.vals..words.len];
    // With `K`, the cell is empty now. Its list goes back, owned when no
    // other place holds it.
    if (k) cell.v = if (was_owned) .{ .owned = list } else .{ .val = list };
    const own = (try it.ownList(cell)).?;
    var obj = cell.v.owned.list.obj;
    const len = own.len;
    const new_len = len - (s.after - s.first) + vals.len;
    if (new_len <= obj.buf.len) {
        const tail = len - s.after;
        const to = s.first + vals.len;
        if (to < s.after) {
            std.mem.copyForwards(Value, obj.buf[to .. to + tail], obj.buf[s.after .. s.after + tail]);
        } else if (to > s.after) {
            std.mem.copyBackwards(Value, obj.buf[to .. to + tail], obj.buf[s.after .. s.after + tail]);
        }
        @memcpy(obj.buf[s.first..to], vals);
        obj.used = new_len;
    } else {
        const l = try value.allocListFill(it.alloc(), @max(new_len, 2 * len), new_len);
        @memcpy(l.obj.buf[0..s.first], own[0..s.first]);
        @memcpy(l.obj.buf[s.first .. s.first + vals.len], vals);
        @memcpy(l.obj.buf[s.first + vals.len .. new_len], own[s.after..]);
        l.obj.used = new_len;
        l.obj.own_stamp = value.newOwnStamp();
        obj = l.obj;
    }
    return spliceDone(drop, it, f, code, stack, sp, i, cell, obj, new_len);
}

/// The end of `lspliceOp`: the cell owns the changed list.
inline fn spliceDone(comptime drop: bool, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins, cell: *Var, obj: *value.ListObj, new_len: usize) Error!void {
    // The keys of a dict changed.
    obj.dict_len = 0;
    obj.index = null;
    const out: Value = .{ .list = .{ .obj = obj, .len = new_len } };
    if (drop) {
        cell.v = .{ .owned = out };
    } else {
        // The result of a body whose caller drops it goes nowhere too.
        cell.v = if (tailDropped(f, code, i)) .{ .owned = out } else .{ .val = out };
        stack[sp] = out;
    }
    if (it.counter.trip >= it.mem_limit) try it.memPoint(true);
}

/// True: the string form of the top equals literal `i.a`.
pub inline fn opStrEqJump(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!bool {
    _ = .{ named, f };
    const top = stack[sp - 1];
    const lit = code.lits[i.a].str;
    if (i.x != 1 and top == .str) return sameText(top.str, lit);
    var buf: [24]u8 = undefined;
    const s: []const u8 = if (top == .int) value.writeInt(&buf, top.int) else try it.str(top);
    // `switch -glob`: the match of the command, with its compute units.
    if (i.x == 1) return @import("cmds.zig").globSteps(it, lit, s, false);
    return sameText(s, lit);
}

/// The head of a chain of exact tests (`str_eq_jump` with `x` 2): the
/// count of instructions to skip to the one test of the chain whose
/// pattern can equal the string at the top, or past the chain when none
/// can. Table `c` has the hash of each pattern (`textHash`), and the tests
/// follow the head. 0 runs the test of the head. Only the interpreter
/// reads the table; the JIT runs the head as a plain test (#2487).
noinline fn strSwitch(it: *Interp, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) u32 {
    _ = it;
    const top = stack[sp - 1];
    if (top != .str) return 0;
    return switchFind(code.tables[i.c], top.str);
}

/// The fewest exact tests of a `switch` that get a table (`strSwitch`).
const switch_table = 4;

/// True when the two strings have the same bytes. A pattern of `switch`
/// is short, so the bytes compare inline.
const sameText = Interp.sameName;

/// True: the top of the stack is false.
pub inline fn opJumpFalse(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!bool {
    _ = .{ named, f, code, i };
    const v = stack[sp - 1];
    const t = if (v == .int) v.int != 0 else try expr.truthy(it, v);
    return !t;
}

/// True: the top of the stack is true.
pub inline fn opJumpTrue(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!bool {
    _ = .{ named, f, code, i };
    const v = stack[sp - 1];
    return if (v == .int) v.int != 0 else try expr.truthy(it, v);
}

pub inline fn opToBool(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    _ = .{ named, f, code, i };
    const v = stack[sp - 1];
    const t = if (v == .int) v.int != 0 else try expr.truthy(it, v);
    stack[sp - 1] = .{ .int = @intFromBool(t) };
}

pub inline fn opInvoke(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    _ = .{ named, f };
    try step(it);
    const c = code.sites[i.a];
    const argv = stack[sp - i.b .. sp];
    // The cached command of the site, checked here as in `resolve`.
    const command = if (!interp.check_caches and c.resolved != null and c.epoch == it.epoch and it.sameNs(c.ns)) c.resolved.? else try it.resolve(c, argv);
    // A proc call keeps its values in the frame and the word
    // stack. A native command can hold values in locals.
    if (gc.precise) it.markDirect(command, argv.ptr);
    dropHint(it, command, argv, i);
    const count = it.scrub_count;
    const called = switch (command.impl) {
        .proc => |p| it.callProcEnd(if (p.template) try @import("proctmpl.zig").own(it, command) else p, argv, c),
        .native => it.call(command, argv, c),
    };
    it.drop_argv = 0;
    it.drop_proc = 0;
    if (gc.precise) it.clearDirect();
    // A method runs in a native command, so `callProcEnd` does not see its end.
    it.scrubNative(count);
    stack[sp - i.b] = try called;
}

/// Tells `dict` and `lset` that the bytecode drops the result of the
/// call (`x` 1 on `invoke`). A command with traces gets no hint, because
/// a trace runs a script before the command.
inline fn dropHint(it: *Interp, command: *const interp.Command, argv: []const Value, i: *const Ins) void {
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
inline fn appendDropped(f: *Frame, code: *const Code, i: *const Ins) bool {
    const next: [*]const Ins = @ptrCast(i);
    return next[1].op == .pop or tailDropped(f, code, i);
}

/// The cell at the end of the links of a slot, with no settle, or null.
inline fn targetCell(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, slot: u32) ?*Var {
    if (isNamed(named, code)) return it.slotTarget(code.names[slot], &code.hints[slot]);
    return f.vars.items[slot].cell.target();
}

/// True for an `lset` whose result the proc returns at once (the next
/// instruction is `ret` of the body) when the caller drops the result
/// of the proc (`Frame.drop_code`). The cell can then keep its list
/// owned: the list on the stack goes to the caller, which pops it.
inline fn tailDropped(f: *Frame, code: *const Code, i: *const Ins) bool {
    if (f.drop_code != code) return false;
    const next: [*]const Ins = @ptrCast(i);
    return next[1].op == .ret;
}

/// `opInvoke` for a site whose cached command is valid: the JIT checks
/// `resolved`, `epoch`, and `ns` of the site inline, as `resolve` does.
/// A build with precise roots takes the full path of `opInvoke`, which
/// keeps the clean chain (`Interp.markDirect`). A shared inline part made `exec` longer: 1.3 % more
/// instructions for bench/foreach.tcl.
pub fn opInvokeCached(it: *Interp, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    if (gc.precise) return opInvoke(.no, it, it.frame, code, stack, sp, i);
    try step(it);
    const c = code.sites[i.a];
    const argv = stack[sp - i.b .. sp];
    if (comptime interp.check_caches) it.checkSite(c.resolved.?, argv[0], "a site of the JIT");
    // Machine code runs at a nest above 0, so a native command needs no
    // host wrapper of `Interp.call`.
    dropHint(it, c.resolved.?, argv, i);
    const count = it.scrub_count;
    const called = switch (c.resolved.?.impl) {
        .proc => |p| it.callProcEnd(if (p.template) try @import("proctmpl.zig").own(it, c.resolved.?) else p, argv, c),
        .native => |f| f(it, argv, c),
    };
    it.drop_argv = 0;
    it.drop_proc = 0;
    it.scrubNative(count);
    stack[sp - i.b] = try called;
}

pub inline fn opEvalCmd(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    _ = .{ named, f };
    if (gc.precise) it.gc.from_exec = gc.isClean(it);
    stack[sp] = try it.evalCmd(code.sites[i.a]);
}

pub inline fn opWord(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    _ = .{ named, f };
    const w = code.words[i.a];
    stack[sp] = try if (gc.precise and gc.isClean(it)) @call(.never_inline, Interp.evalWordClean, .{ it, w }) else @call(.never_inline, Interp.evalWord, .{ it, w });
}

pub inline fn opNode(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    _ = .{ named, f };
    stack[sp] = try expr.eval(it, code.nodes[i.a]);
}

pub inline fn opMathFunc(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    _ = .{ named, f, code };
    stack[sp - i.a] = try expr.applyFunc(it, @fromBackingInt(@intCast(i.x)), stack[sp - i.a .. sp]);
}

pub inline fn opConcat(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    _ = .{ named, f, code };
    stack[sp - i.a] = try concatValues(it, stack[sp - i.a .. sp]);
}

pub inline fn opBinary(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    _ = .{ named, f, code };
    const op: expr.BinOp = @fromBackingInt(@intCast(i.x));
    const x = &stack[sp - 2];
    const y = &stack[sp - 1];
    if (x.* == .int and y.* == .int) {
        const a = x.int;
        const b = y.int;
        x.* = if (intFast(op, a, b)) |r| .{ .int = r } else try expr.intOp(it, op, a, b);
    } else if (dblFast(op, x, y)) |r| {
        x.* = r;
    } else {
        x.* = try expr.binaryOp(it, op, x.*, y.*);
    }
}

pub inline fn opUnary(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    _ = .{ named, f, code };
    stack[sp - 1] = try expr.unaryOp(it, @fromBackingInt(@intCast(i.x)), stack[sp - 1]);
}

pub inline fn opNumberForm(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    _ = .{ named, f, code, i };
    const v = stack[sp - 1];
    if (v == .str or v == .double) stack[sp - 1] = try @call(.never_inline, expr.numberForm, .{ it, v });
}

/// Adds `i.b` to slot `i.a` and gives the sum.
inline fn incrBy(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, i: *const Ins) Error!Value {
    const found = readCell(named, it, f, code, i.a);
    const by: i32 = @bitCast(i.b);
    if (found != null and found.?.v == .val and found.?.v.val == .int and addFits(found.?.v.val.int, by)) {
        const cell = found.?;
        const out: Value = .{ .int = cell.v.val.int + by };
        cell.v = .{ .val = out };
        return out;
    }
    return slowIncr(it, code.names[i.a], .{ .int = by });
}

pub inline fn opIncr(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    stack[sp] = try incrBy(named, it, f, code, i);
}

pub inline fn opIncrDrop(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    _ = .{ stack, sp };
    _ = try incrBy(named, it, f, code, i);
}

pub inline fn opIncrValue(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    const found = readCell(named, it, f, code, i.a);
    // A string step, such as an item of `split`, gets its integer here,
    // so a plain cell needs no lookup by name. A step that is no integer
    // goes to `cmdIncr`, which gives the error of Tcl.
    const by = if (stack[sp - 1] == .str) (try @call(.never_inline, expr.incrQuiet, .{ it, stack[sp - 1] })) orelse stack[sp - 1] else stack[sp - 1];
    if (by == .int and found != null and found.?.v == .val and found.?.v.val == .int and addFits(found.?.v.val.int, by.int)) {
        const cell = found.?;
        const out: Value = .{ .int = cell.v.val.int + by.int };
        cell.v = .{ .val = out };
        stack[sp - 1] = out;
    } else {
        stack[sp - 1] = try slowIncr(it, code.names[i.a], by);
    }
}

pub inline fn opLappend(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    // A list that the cell owns grows in place when the result goes
    // nowhere: the next `lset` then needs no copy.
    if (appendDropped(f, code, i)) if (targetCell(named, it, f, code, i.a)) |cell| {
        if (cell.v == .owned and cell.v.owned == .list) {
            const old = cell.v.owned.list.obj;
            const l = try cell.v.owned.list.append(it.alloc(), stack[sp - 1]);
            // A new buffer holds the same inner lists: it keeps the stamp.
            l.obj.own_stamp = old.own_stamp;
            cell.v = .{ .owned = .{ .list = l } };
            stack[sp - 1] = .{ .list = l };
            return;
        }
    };
    const found = readCell(named, it, f, code, i.a);
    if (found != null and found.?.v == .val and found.?.v.val == .list) {
        const cell = found.?;
        const old = cell.v.val.list.obj;
        const out: Value = .{ .list = try cell.v.val.list.append(it.alloc(), stack[sp - 1]) };
        // A new buffer has no other holder: the cell owns it when the
        // result goes nowhere. A buffer that grew in place can have other
        // views, so it stays shared.
        if (out.list.obj != old and appendDropped(f, code, i)) {
            out.list.obj.own_stamp = value.newOwnStamp();
            cell.v = .{ .owned = out };
        } else cell.v = .{ .val = out };
        stack[sp - 1] = out;
    } else {
        stack[sp - 1] = try slowLappend(it, code.names[i.a], stack[sp - 1], !isNamed(named, code));
    }
}

/// The most values of a `lappend` with `lappend_items`.
const max_lappend = 16;

/// `lappend_items`: as `lappend`, with each value of `x`, or with `x` 0
/// each item of the list at the top. The result takes the place of the
/// first value.
pub inline fn opLappendItems(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    const n: u32 = @max(i.x, 1);
    const vals: []const Value = if (i.x == 0) try it.list(stack[sp - 1]) else stack[sp - n .. sp];
    // tclsh reads the variable with its read traces, as the general command
    // does. It reads it with none for `{*}` and a literal of one item, as
    // for `lappend` with one value (`b`).
    const general = it.traces.vars != 0 and (i.x != 0 or i.b == 0 or vals.len != 1);
    if (!general) if (appendDropped(f, code, i)) if (targetCell(named, it, f, code, i.a)) |cell| {
        if (cell.v == .owned and cell.v.owned == .list) {
            const stamp = cell.v.owned.list.obj.own_stamp;
            var l = cell.v.owned.list;
            for (vals) |v| l = try l.append(it.alloc(), v);
            // A new buffer holds the same inner lists: it keeps the stamp.
            l.obj.own_stamp = stamp;
            cell.v = .{ .owned = .{ .list = l } };
            stack[sp - n] = .{ .list = l };
            return;
        }
    };
    const found = if (general) null else readCell(named, it, f, code, i.a);
    if (found != null and found.?.v == .val and found.?.v.val == .list) {
        const cell = found.?;
        const old = cell.v.val.list.obj;
        var l = cell.v.val.list;
        for (vals) |v| l = try l.append(it.alloc(), v);
        const out: Value = .{ .list = l };
        // As `opLappend`: a new buffer has no other holder.
        if (out.list.obj != old and appendDropped(f, code, i)) {
            out.list.obj.own_stamp = value.newOwnStamp();
            cell.v = .{ .owned = out };
        } else cell.v = .{ .val = out };
        stack[sp - n] = out;
        return;
    }
    var argv: [2 + max_lappend]Value = undefined;
    var big: ?[]Value = null;
    defer if (big) |b| it.alloc().free(b);
    const all: []Value = if (vals.len <= max_lappend) argv[0 .. 2 + vals.len] else blk: {
        big = try it.alloc().alloc(Value, 2 + vals.len);
        break :blk big.?;
    };
    all[0] = .{ .str = "lappend" };
    all[1] = .{ .str = code.names[i.a] };
    @memcpy(all[2..], vals);
    stack[sp - n] = if (!general and (!isNamed(named, code) or cmds.inProc(it))) try listcmd.lappendQuiet(it, all) else try cmds.cmdLappend(it, all, null);
}

/// The stack has the list of `lmap`, the list and the index of the loop,
/// and the result of the pass. The list starts as the empty string, and
/// only this instruction sees it, so it grows in place.
pub inline fn opLmapAdd(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    _ = .{ named, f, code, i };
    const acc = &stack[sp - 4];
    if (acc.* != .list) {
        var l = try value.allocList(it.alloc(), 8);
        l.obj.used = 0;
        l.len = 0;
        acc.* = .{ .list = l };
    }
    acc.* = .{ .list = try acc.list.append(it.alloc(), stack[sp - 1]) };
}

pub inline fn opBinVv(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    const op: expr.BinOp = @fromBackingInt(@intCast(i.x));
    const x = intSlot(named, it, f, code, i.a);
    const y = intSlot(named, it, f, code, i.b);
    if (x != null and y != null) {
        stack[sp] = if (intFast(op, x.?, y.?)) |r| .{ .int = r } else try expr.intOp(it, op, x.?, y.?);
    } else {
        shimmer(named, it, f, code, i.a);
        shimmer(named, it, f, code, i.b);
        const vx = try readSlot(named, it, f, code, i.a);
        const vy = try readSlot(named, it, f, code, i.b);
        stack[sp] = try slowBinary(it, op, vx, vy);
    }
}

/// The integer result of `bin_vv` when both slots hold integers and the
/// operator needs no call, else null.
inline fn intVv(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, i: *const Ins) ?i64 {
    const x = intSlot(named, it, f, code, i.a) orelse return null;
    const y = intSlot(named, it, f, code, i.b) orelse return null;
    return intFast(@fromBackingInt(@intCast(i.x)), x, y);
}

/// The integer result of `bin_vi` when the slot holds an integer and the
/// operator needs no call, else null.
inline fn intVi(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, i: *const Ins) ?i64 {
    const x = intSlot(named, it, f, code, i.a) orelse return null;
    return intFast(@fromBackingInt(@intCast(i.x)), x, code.lits[i.b].int);
}

/// `exec` runs the `store_pop` after a `bin_vv` or a `bin_vi` with an
/// integer result in the same step when its cell holds a plain value: the
/// integer goes to the cell with no write to the value stack and no
/// dispatch (#2472). A read of the whole value right after a write of its
/// number and its tag waits for the store, so the stack form costs more
/// than the dispatch. True when the store ran. The bytecode stays the
/// same, so the JIT and a jump to the `store_pop` see no change. Each
/// other cell takes the handler of the `store_pop`, and an error has the
/// address of the `store_pop`.
inline fn storeInt(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, slot: u32, n: i64) Error!bool {
    const cell = try writeCell(named, it, f, code, slot);
    if (cell.v != .val) return false;
    cell.v.val = .{ .int = n };
    return true;
}

pub inline fn opBinVi(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    const op: expr.BinOp = @fromBackingInt(@intCast(i.x));
    const y = code.lits[i.b].int;
    if (intSlot(named, it, f, code, i.a)) |x| {
        stack[sp] = if (intFast(op, x, y)) |r| .{ .int = r } else try expr.intOp(it, op, x, y);
    } else {
        shimmer(named, it, f, code, i.a);
        const vx = try readSlot(named, it, f, code, i.a);
        stack[sp] = try slowBinary(it, op, vx, .{ .int = y });
    }
}

/// True: compare `i.x` of slot `i.a` and slot `i.b` is false.
pub inline fn opJfVv(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!bool {
    _ = .{ stack, sp };
    const op: expr.BinOp = @fromBackingInt(@intCast(i.x));
    const x = intSlot(named, it, f, code, i.a);
    const y = intSlot(named, it, f, code, i.b);
    if (x != null and y != null) return !intCompare(op, x.?, y.?);
    shimmer(named, it, f, code, i.a);
    shimmer(named, it, f, code, i.b);
    const vx = try readSlot(named, it, f, code, i.a);
    const vy = try readSlot(named, it, f, code, i.b);
    return !try expr.truthy(it, try slowBinary(it, op, vx, vy));
}

/// True: compare `i.x` of slot `i.a` and literal `i.b` is false.
pub inline fn opJfVi(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!bool {
    _ = .{ stack, sp };
    const op: expr.BinOp = @fromBackingInt(@intCast(i.x));
    const y = code.lits[i.b].int;
    if (intSlot(named, it, f, code, i.a)) |x| return !intCompare(op, x, y);
    shimmer(named, it, f, code, i.a);
    const vx = try readSlot(named, it, f, code, i.a);
    return !try expr.truthy(it, try slowBinary(it, op, vx, .{ .int = y }));
}

pub inline fn opDictUpdate(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    _ = .{ named, f };
    const nv: u32 = 1 + @as(u32, i.x);
    stack[sp - nv] = try dictSlow(it, code.sites[i.b], stack[sp - nv .. sp]);
}

pub inline fn opDictUpdateDrop(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    _ = named;
    const nv: u32 = 1 + @as(u32, i.x);
    const cell = f.vars.items[i.a].cell.target();
    const new: ?Value = if (i.x == 1) stack[sp - 1] else null;
    if (cell.v != .owned or !dict.isMarked(cell.v.owned) or !try dict.updateOwned(it, cell.v.owned, stack[sp - nv], 1, new)) {
        const old: ?*value.ListObj = switch (cell.v) {
            .owned => |v| v.list.obj,
            .val => |v| if (v == .list) v.list.obj else null,
            else => null,
        };
        const was_owned = cell.v == .owned;
        if (was_owned) {
            const v = cell.v.owned;
            cell.v = .{ .val = v };
        }
        _ = try dictSlow(it, code.sites[i.b], stack[sp - nv .. sp]);
        // A new buffer has only this cell as a holder. An
        // owned buffer that got a new key also has only
        // this cell.
        const now = f.vars.items[i.a].cell.target();
        if (now.v == .val and dict.isMarked(now.v.val) and (was_owned or now.v.val.list.obj != old)) {
            const v = now.v.val;
            // The general write can give an inner buffer to another
            // place, so the stamps of the inner buffers end.
            v.list.obj.own_stamp = value.newOwnStamp();
            now.v = .{ .owned = v };
        }
    }
}

pub inline fn opAppend(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    stack[sp - i.b] = try appendValues(named, it, f, code, i.a, stack[sp - i.b .. sp]);
}

pub inline fn opForeachInit(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    _ = .{ named, f, code };
    if (i.b != 0) {
        // `dict for`: the pairs of the dict, each key one time.
        stack[sp - 1] = try @call(.never_inline, @import("dict.zig").forPairs, .{ it, stack[sp - 1] });
    } else if (stack[sp - 1] == .series) {
        // A series of `lseq` makes its list once and keeps it (#2519).
        try seriesToList(it, &stack[sp - 1]);
    } else {
        const items = try it.list(stack[sp - 1]);
        if (stack[sp - 1] != .list) stack[sp - 1] = try value.newList(it.alloc(), items);
    }
    stack[sp] = .{ .int = 0 };
}

/// The error of a `foreach` state that is not a list and an index. The
/// verifier makes this case unreachable.
noinline fn badLoopState(it: *Interp) Error {
    @branchHint(.cold);
    return it.fail("internal error: bad loop state", .{});
}

/// True: the loop is done. The function checks the kinds of the list
/// and the index first.
pub inline fn opForeachNext(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!bool {
    if (stack[sp - 2] != .list or stack[sp - 1] != .int) return badLoopState(it);
    return foreachAdvance(named, it, f, code, stack, sp, i);
}

/// `opForeachNext` with no check of the kinds. `exec` calls it
/// directly: the check costs 5 % of the instructions of
/// bench/foreach.tcl, and the compiler of this file emits
/// `foreach_next` only on the two places of `foreach_init`.
pub inline fn foreachAdvance(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!bool {
    const table = code.tables[i.a];
    const items = stack[sp - 2].list.items();
    const at: usize = @intCast(stack[sp - 1].int);
    if (at >= items.len) return true;
    try step(it);
    if (table.len == 1) it.loop_item = @constCast(&items[at]);
    for (table, 0..) |slot, k| {
        const cell = try writeCell(named, it, f, code, slot);
        const src: *const Value = if (at + k < items.len) &items[at + k] else &Value.empty;
        // A cell with a value needs no new tag.
        if (cell.v == .val) {
            cell.v.val = src.*;
            continue;
        }
        // An array, a traced cell, or an element link.
        if (!cell.plainStore()) {
            @branchHint(.cold);
            try slowForeach(it, code, table, items, at, k, i.x);
            stack[sp - 1] = .{ .int = @intCast(at + table.len) };
            return false;
        }
        cell.v = .{ .val = src.* };
    }
    stack[sp - 1] = .{ .int = @intCast(at + table.len) };
    return false;
}

/// `foreach` with `i.a` lists. Each value becomes its list form in its
/// stack place first, so each list stays on the value stack while the
/// list of the lists is new. The list of the lists has the list values
/// and shares their items.
pub inline fn opForeachInitLists(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    _ = .{ named, f, code };
    const vals = stack[sp - i.a .. sp];
    for (vals) |*v| {
        const items = try it.list(v.*);
        if (v.* != .list) v.* = try value.newList(it.alloc(), items);
    }
    const all = try value.newList(it.alloc(), vals);
    vals[0] = all;
    vals[1] = .{ .int = 0 };
}

/// True: the loop is done. The state is the list of the lists and the
/// count of the passes. A pass with an item left in one of the lists
/// counts one compute unit and writes each variable in the order of the
/// command: an item, or the empty string after the end of its list. An
/// error of a write outside a proc gets the context line of the general
/// command (`cmds.loop`).
pub inline fn opForeachNextLists(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!bool {
    return foreachNextLists(named, it, f, code, stack, sp, i);
}

/// The body of `opForeachNextLists`, out of line to keep `exec` small.
noinline fn foreachNextLists(comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!bool {
    const table = code.tables[i.a];
    if (stack[sp - 2] != .list or stack[sp - 1] != .int or stack[sp - 1].int < 0) return badLoopState(it);
    const lists = stack[sp - 2].list.items();
    if (table.len == 0 or lists.len != table[0]) return badLoopState(it);
    const pass: usize = @intCast(stack[sp - 1].int);
    var left = false;
    var t: usize = 1;
    for (lists) |l| {
        if (l != .list or t >= table.len) return badLoopState(it);
        const nv = table[t];
        if (pass * nv < l.list.len) left = true;
        t += 1 + nv;
    }
    if (!left) return true;
    try step(it);
    t = 1;
    for (lists) |l| {
        const items = l.list.items();
        const nv = table[t];
        for (table[t + 1 ..][0..nv], 0..) |slot, j| {
            const at = pass * nv + j;
            const src: *const Value = if (at < items.len) &items[at] else &Value.empty;
            const cell = try writeCell(named, it, f, code, slot);
            if (cell.v == .val) {
                cell.v.val = src.*;
            } else if (cell.plainStore()) {
                cell.v = .{ .val = src.* };
            } else {
                // An array, a traced cell, or an element link.
                @branchHint(.cold);
                try slowLoopStore(it, code.names[slot], src.*, i.x);
            }
        }
        t += 1 + nv;
    }
    stack[sp - 1] = .{ .int = @intCast(pass + 1) };
    return false;
}

/// A store of `foreach_next` or `foreach_next_lists` to a cell that is
/// not plain. `kind` is 0 for `foreach`, 1 for `lmap`, and 2 for `dict
/// for`. Outside a proc, the general `foreach` and `lmap` add the line
/// of the variable.
noinline fn slowLoopStore(it: *Interp, name: []const u8, v: Value, kind: u8) Error!void {
    @branchHint(.cold);
    it.setVar(name, v) catch |e| {
        if (e == error.TclError and kind < 2 and !cmds.inProc(it)) {
            it.startContext("\n    (setting {s} loop variable \"{s}\")", .{ if (kind == 1) "lmap" else "foreach", name });
        }
        return e;
    };
}

/// Whether the code reads its variables by name (`Code.named`): known
/// when the loop compiles, or read from the code at each use.
pub const Named = enum {
    no,
    yes,
    runtime,

    /// The form that is known when the loop compiles.
    pub fn of(comptime named: bool) Named {
        return if (named) .yes else .no;
    }
};

/// The wasm builds have one loop for both kinds of code: the two forms
/// of the loop were 33,000 bytes each (ztcl#1306, stage F). A native
/// build keeps a loop for each kind, for its speed.
const one_exec = builtin.cpu.arch.isWasm();

inline fn isNamed(comptime named: Named, code: *const Code) bool {
    return switch (named) {
        .no => false,
        .yes => true,
        .runtime => code.named,
    };
}

/// Runs a rare operation of `exec` out of line. Each temporary of an
/// operation inlined in `exec` takes its own slot in the frame of
/// `exec`, and that frame is on the native stack once for each Tcl
/// level; out of line, the temporaries are on the stack only during
/// the call (ztcl#1276).
noinline fn outOfLine(comptime op: anytype, comptime named: Named, it: *Interp, f: *Frame, code: *const Code, stack: [*]Value, sp: u32, i: *const Ins) Error!void {
    return op(named, it, f, code, stack, sp, i);
}

fn exec(comptime named: Named, it: *Interp, code: *const Code, stack: [*]Value, pc_out: *u32, sp_out: *u32) Error!Value {
    // The address of the instruction, not its index: the step to the
    // next instruction is one add. Only a jump reads the base.
    const ins = code.ins.ptr;
    var ip: [*]const Ins = ins + pc_out.*;
    var sp = sp_out.*;
    errdefer {
        pc_out.* = @intCast((@intFromPtr(ip) - @intFromPtr(ins)) / @sizeOf(Ins));
        sp_out.* = sp;
    }
    const f = it.frame;
    while (true) {
        var i = &ip[0];
        sw: switch (i.op) {
            .push => {
                try opPush(named, it, f, code, stack, sp, i);
                sp += 1;
                ip += 1;
                i = &ip[0];
                continue :sw i.op;
            },
            .push_empty => {
                try opPushEmpty(named, it, f, code, stack, sp, i);
                sp += 1;
                ip += 1;
                i = &ip[0];
                continue :sw i.op;
            },
            .pop => {
                sp -= 1;
                ip += 1;
                i = &ip[0];
                continue :sw i.op;
            },
            .load => {
                try opLoad(named, it, f, code, stack, sp, i);
                sp += 1;
                ip += 1;
                i = &ip[0];
                continue :sw i.op;
            },
            .store => {
                try opStore(named, it, f, code, stack, sp, i);
                ip += 1;
                i = &ip[0];
                continue :sw i.op;
            },
            .access => switch (@as(Access, @fromBackingInt(@intCast(i.x)))) {
                .llength => try opLlength(named, it, f, code, stack, sp, i),
                .lindex => {
                    try opLindex(named, it, f, code, stack, sp, i);
                    sp -= 1;
                },
                .string_length => try opStringLength(named, it, f, code, stack, sp, i),
                .string_index => {
                    try outOfLine(opStringIndex, named, it, f, code, stack, sp, i);
                    sp -= 1;
                },
                .dict_get => {
                    try opDictGet(named, it, f, code, stack, sp, i);
                    sp -= 1;
                },
                .dict_exists => {
                    try outOfLine(opDictExists, named, it, f, code, stack, sp, i);
                    sp -= 1;
                },
                .dict_size => try outOfLine(opDictSize, named, it, f, code, stack, sp, i),
                .lrange => {
                    try outOfLine(opLrange, named, it, f, code, stack, sp, i);
                    sp -= 2;
                },
                .lrange_assign => {
                    try outOfLine(opLrangeAssign, named, it, f, code, stack, sp, i);
                    sp -= 2;
                    // An integer, which no range is, marks the names as
                    // written: the `lassign_drop` has no work.
                    if (stack[sp - 1] == .int) {
                        sp -= 1;
                        ip += 1;
                    }
                },
            },
            .guard => {
                // The two parts of `opGuard`.
                if (guardJumps(it)) {
                    ip = ins + i.a;
                    continue;
                }
                try opStep(named, it, f, code, stack, sp, i);
                ip += 1;
                i = &ip[0];
                continue :sw i.op;
            },
            .guard_n => {
                if (checksPass(it, i.b)) {
                    ip += i.b;
                } else if (try firstCheck(it, i)) {
                    ip = ins + i.a;
                    continue;
                } else ip += 1;
                i = &ip[0];
                continue :sw i.op;
            },
            .step => try opStep(named, it, f, code, stack, sp, i),
            .probe => if (code.probed) |p| @import("probe.zig").fireLine(it, p, i.a) else @import("probe.zig").fireTopLine(it, i.a),
            .jump => {
                ip = ins + i.a;
                continue;
            },
            .lassign => {
                try outOfLine(opLassign, named, it, f, code, stack, sp, i);
                ip += 1;
                i = &ip[0];
                continue :sw i.op;
            },
            .lassign_drop => {
                try outOfLine(opLassignDrop, named, it, f, code, stack, sp, i);
                sp -= 1;
                ip += 1;
                i = &ip[0];
                continue :sw i.op;
            },
            .lset => {
                try outOfLine(opLset, named, it, f, code, stack, sp, i);
                sp -= 1 + @as(u32, i.x);
                ip += 1;
                i = &ip[0];
                continue :sw i.op;
            },
            .load_elem => {
                try outOfLine(opLoadElem, named, it, f, code, stack, sp, i);
                ip += 1;
                i = &ip[0];
                continue :sw i.op;
            },
            .var_exists => {
                try outOfLine(opVarExists, named, it, f, code, stack, sp, i);
                sp += 1;
                ip += 1;
                i = &ip[0];
                continue :sw i.op;
            },
            .global_link => {
                try outOfLine(opGlobalLink, named, it, f, code, stack, sp, i);
                ip += 1;
                i = &ip[0];
                continue :sw i.op;
            },
            .store_elem => {
                try outOfLine(opStoreElem, named, it, f, code, stack, sp, i);
                sp -= 1;
                ip += 1;
                i = &ip[0];
                continue :sw i.op;
            },
            .lset_drop => {
                try outOfLine(opLsetDrop, named, it, f, code, stack, sp, i);
                sp -= 2 + @as(u32, i.x);
                ip += 1;
                i = &ip[0];
                continue :sw i.op;
            },
            .lsplice => {
                try outOfLine(opLsplice, named, it, f, code, stack, sp, i);
                sp += 1;
                ip += 1;
                i = &ip[0];
                continue :sw i.op;
            },
            .lsplice_drop => {
                try outOfLine(opLspliceDrop, named, it, f, code, stack, sp, i);
                ip += 1;
                i = &ip[0];
                continue :sw i.op;
            },
            .list_shimmer => {
                try opListShimmer(named, it, f, code, stack, sp, i);
                ip += 1;
                i = &ip[0];
                continue :sw i.op;
            },
            .str_eq_jump => {
                if (i.x == 2) {
                    const skip = strSwitch(it, code, stack, sp, i);
                    if (skip != 0) {
                        ip += skip;
                        i = &ip[0];
                        continue :sw i.op;
                    }
                }
                if (try opStrEqJump(named, it, f, code, stack, sp, i)) {
                    ip = ins + i.b;
                } else ip += 1;
                i = &ip[0];
                continue :sw i.op;
            },
            .jump_false => {
                const jump = try opJumpFalse(named, it, f, code, stack, sp, i);
                sp -= 1;
                if (jump) {
                    ip = ins + i.a;
                    continue;
                }
                ip += 1;
                i = &ip[0];
                continue :sw i.op;
            },
            .jump_true => {
                const jump = try opJumpTrue(named, it, f, code, stack, sp, i);
                sp -= 1;
                if (jump) {
                    ip = ins + i.a;
                    continue;
                }
                ip += 1;
                i = &ip[0];
                continue :sw i.op;
            },
            .to_bool => {
                try opToBool(named, it, f, code, stack, sp, i);
                ip += 1;
                i = &ip[0];
                continue :sw i.op;
            },
            .invoke => {
                try opInvoke(named, it, f, code, stack, sp, i);
                sp = sp - i.b + 1;
                ip += 1;
                i = &ip[0];
                continue :sw i.op;
            },
            .eval_cmd => {
                try outOfLine(opEvalCmd, named, it, f, code, stack, sp, i);
                sp += 1;
                ip += 1;
                i = &ip[0];
                continue :sw i.op;
            },
            .word => {
                try opWord(named, it, f, code, stack, sp, i);
                sp += 1;
                ip += 1;
                i = &ip[0];
                continue :sw i.op;
            },
            .node => {
                try outOfLine(opNode, named, it, f, code, stack, sp, i);
                sp += 1;
                ip += 1;
                i = &ip[0];
                continue :sw i.op;
            },
            .mathfunc => {
                try opMathFunc(named, it, f, code, stack, sp, i);
                sp = sp - i.a + 1;
                ip += 1;
                i = &ip[0];
                continue :sw i.op;
            },
            .concat => {
                try opConcat(named, it, f, code, stack, sp, i);
                sp = sp - i.a + 1;
                ip += 1;
                i = &ip[0];
                continue :sw i.op;
            },
            .binary => {
                try opBinary(named, it, f, code, stack, sp, i);
                sp -= 1;
                ip += 1;
                i = &ip[0];
                continue :sw i.op;
            },
            .unary => try outOfLine(opUnary, named, it, f, code, stack, sp, i),
            .number_form => {
                try outOfLine(opNumberForm, named, it, f, code, stack, sp, i);
                ip += 1;
                i = &ip[0];
                continue :sw i.op;
            },
            .incr => {
                try opIncr(named, it, f, code, stack, sp, i);
                sp += 1;
                ip += 1;
                i = &ip[0];
                continue :sw i.op;
            },
            .incr_value => {
                try opIncrValue(named, it, f, code, stack, sp, i);
                ip += 1;
                i = &ip[0];
                continue :sw i.op;
            },
            .lappend => {
                try opLappend(named, it, f, code, stack, sp, i);
                ip += 1;
                i = &ip[0];
                continue :sw i.op;
            },
            .lappend_items => {
                try outOfLine(opLappendItems, named, it, f, code, stack, sp, i);
                sp -= @max(i.x, 1) - 1;
                ip += 1;
                i = &ip[0];
                continue :sw i.op;
            },
            .lmap_add => {
                try outOfLine(opLmapAdd, named, it, f, code, stack, sp, i);
                sp -= 1;
                ip += 1;
                i = &ip[0];
                continue :sw i.op;
            },
            .store_pop => {
                try opStorePop(named, it, f, code, stack, sp, i);
                sp -= 1;
                ip += 1;
                i = &ip[0];
                continue :sw i.op;
            },
            .incr_drop => {
                try opIncrDrop(named, it, f, code, stack, sp, i);
                ip += 1;
                i = &ip[0];
                continue :sw i.op;
            },
            .bin_vv => {
                if (ip[1].op == .store_pop) if (intVv(named, it, f, code, i)) |n| {
                    ip += 1;
                    i = &ip[0];
                    if (try storeInt(named, it, f, code, i.a, n)) {
                        ip += 1;
                        i = &ip[0];
                        continue :sw i.op;
                    }
                    stack[sp] = .{ .int = n };
                    sp += 1;
                    continue :sw i.op;
                };
                try opBinVv(named, it, f, code, stack, sp, i);
                sp += 1;
                ip += 1;
                i = &ip[0];
                continue :sw i.op;
            },
            .bin_vi => {
                if (ip[1].op == .store_pop) if (intVi(named, it, f, code, i)) |n| {
                    ip += 1;
                    i = &ip[0];
                    if (try storeInt(named, it, f, code, i.a, n)) {
                        ip += 1;
                        i = &ip[0];
                        continue :sw i.op;
                    }
                    stack[sp] = .{ .int = n };
                    sp += 1;
                    continue :sw i.op;
                };
                try opBinVi(named, it, f, code, stack, sp, i);
                sp += 1;
                ip += 1;
                i = &ip[0];
                continue :sw i.op;
            },
            .jf_vv => {
                if (try opJfVv(named, it, f, code, stack, sp, i)) {
                    ip = ins + i.c;
                    continue;
                }
                ip += 1;
                i = &ip[0];
                continue :sw i.op;
            },
            .jf_vi => {
                if (try opJfVi(named, it, f, code, stack, sp, i)) {
                    ip = ins + i.c;
                    continue;
                }
                ip += 1;
                i = &ip[0];
                continue :sw i.op;
            },
            .dict_update => {
                try opDictUpdate(named, it, f, code, stack, sp, i);
                sp = sp - (1 + @as(u32, i.x)) + 1;
                ip += 1;
                i = &ip[0];
                continue :sw i.op;
            },
            .dict_update_drop => {
                try opDictUpdateDrop(named, it, f, code, stack, sp, i);
                sp -= 1 + @as(u32, i.x);
                ip += 1;
                i = &ip[0];
                continue :sw i.op;
            },
            .append => {
                try opAppend(named, it, f, code, stack, sp, i);
                sp = sp - i.b + 1;
                ip += 1;
                i = &ip[0];
                continue :sw i.op;
            },
            .ret => return stack[sp - 1],
            .foreach_init => {
                try outOfLine(opForeachInit, named, it, f, code, stack, sp, i);
                sp += 1;
                ip += 1;
                i = &ip[0];
                continue :sw i.op;
            },
            .lindex_slots => {
                try outOfLine(opLindexSlots, named, it, f, code, stack, sp, i);
                sp += 1;
                ip += 1;
                i = &ip[0];
                continue :sw i.op;
            },
            .lindex_multi => {
                try outOfLine(opLindexMulti, named, it, f, code, stack, sp, i);
                sp -= i.a;
                ip += 1;
                i = &ip[0];
                continue :sw i.op;
            },
            .foreach_init_lists => {
                try outOfLine(opForeachInitLists, named, it, f, code, stack, sp, i);
                sp = sp - i.a + 2;
                ip += 1;
                i = &ip[0];
                continue :sw i.op;
            },
            .foreach_next_lists => {
                if (try opForeachNextLists(named, it, f, code, stack, sp, i)) {
                    ip = ins + i.b;
                    continue;
                }
                ip += 1;
                i = &ip[0];
                continue :sw i.op;
            },
            .foreach_next => {
                // `opForeachNext` with no check of the kinds.
                if (try foreachAdvance(named, it, f, code, stack, sp, i)) {
                    ip = ins + i.b;
                    continue;
                }
                ip += 1;
                i = &ip[0];
                continue :sw i.op;
            },
        }
        ip += 1;
    }
}
