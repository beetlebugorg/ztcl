//! The LLVM IR form of the tier 1 code of a `Code`, for the AOT target
//! of `ztcl build --aot` in a build with `-Dllvm-aot` (a spike, see
//! docs/dev/llvm-aot-results.md).
//!
//! Each `Code` gives one function `i32 (ptr ctx)` with the C calling
//! convention, as the function of `tier1_x64.zig` has. The function
//! loads the interpreter, the `Code`, the frame, the value stack, and the
//! helper table from the context, and then switches on `ctx.pc` to the
//! block of the entry instruction. So each entry of the AOT table is
//! offset 0, the start of the function.
//!
//! Each instruction has one block, and the blocks follow the templates
//! of `tier1_x64.zig` one for one: the same loads and stores of the
//! layout offsets, the same checks in the same order, the same helper
//! calls with the context, the address, and the static depth, the same
//! decrement of the compute limit, and the same compare of the memory
//! trip with the memory limit. A failed check goes to the slow block of
//! the instruction, which calls the helper of the whole instruction. A
//! helper result above 1 goes to the error block of the instruction,
//! which writes the address and the depth to the context and returns
//! status 1. An instruction with no inline form here calls its helper.
//! No value of a script is a constant of the IR: the code reads each
//! literal, each step of `incr`, and each site from the `Code`.
//!
//! The memory of the interpreter changes only through these loads and
//! stores and through the helper calls. A helper is an opaque call
//! through a pointer, so LLVM keeps each store that a helper can read.
//!
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const vm = @import("../vm.zig");
const verify = @import("verify.zig");
const layout = @import("layout.zig");
const helpers = @import("helpers.zig");
const jit = @import("../jit.zig");
const expr = @import("../expr.zig");
const options = @import("build_options");

const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const Helper = helpers.Helper;

pub const Error = Writer.Error || Allocator.Error || error{Layout};

/// The declarations of the module: the intrinsics and the attributes.
pub fn header(w: *Writer) Writer.Error!void {
    try w.writeAll(
        \\declare void @llvm.trap()
        \\declare { i64, i1 } @llvm.sadd.with.overflow.i64(i64, i64)
        \\declare { i64, i1 } @llvm.ssub.with.overflow.i64(i64, i64)
        \\declare { i64, i1 } @llvm.smul.with.overflow.i64(i64, i64)
        \\attributes #0 = { nounwind "frame-pointer"="all" "no-jump-tables"="true" }
        \\!1 = !{!"branch_weights", i32 1, i32 2000}
        \\!2 = !{!"branch_weights", i32 2000, i32 1}
        \\!9 = !{!"ztcl"}
        \\
    );
    // One type node and one access tag for each `Tag`.
    inline for (@typeInfo(Tag).@"enum".field_names, 0..) |name, k| {
        try w.print("!{d} = !{{!\"{s}\", !9, i64 0}}\n!{d} = !{{!{d}, !{d}, i64 0}}\n", .{ k + type_base, name, k + tag_base, k + type_base, k + type_base });
    }
}

/// The memory of each load and store, for the type-based alias analysis
/// of LLVM (`--aot-llvm-tbaa`). Two accesses with other tags never reach
/// the same bytes: the context, the fields of the interpreter, the frame
/// with its entries and the tag and the link of each cell, the words of
/// each Value (on the stack, in a cell, in a literal, in a list buffer),
/// the header of a list object, and the instructions and sites of the
/// `Code` with their commands.
const Tag = enum { ctx, it, frame, value, obj, code };
const tag_base = 10;
const type_base = 20;

const off_it = @offsetOf(jit.EnterCtx, "it");
const off_code = @offsetOf(jit.EnterCtx, "code");
const off_frame = @offsetOf(jit.EnterCtx, "frame");
const off_stack = @offsetOf(jit.EnterCtx, "stack");
const off_helpers = @offsetOf(jit.EnterCtx, "helpers");
const off_pc = @offsetOf(jit.EnterCtx, "pc");
const off_sp = @offsetOf(jit.EnterCtx, "sp");
const off_empty = @offsetOf(jit.EnterCtx, "empty");

/// Writes the function `name` for `code`. `info` is the result of the
/// verifier for `code`.
pub fn function(a: Allocator, w: *Writer, name: []const u8, code: *const vm.Code, info: *const verify.Info, l: layout.Layout, tbaa_on: bool) Error!void {
    const words_ok = (l.value_payload == 0 and l.value_len == 8) or (l.value_payload == 8 and l.value_len == 0);
    if (!words_ok or l.value_tag < 16 or l.value_tag >= l.value_size) return error.Layout;
    const n = code.ins.len;
    const slows = try a.alloc(bool, n);
    defer a.free(slows);
    @memset(slows, false);
    const errs = try a.alloc(bool, n);
    defer a.free(errs);
    @memset(errs, false);
    var e: E = .{ .w = w, .code = code, .info = info, .l = l, .slows = slows, .errs = errs, .tbaa_on = tbaa_on };
    try w.print("define i32 @{s}(ptr %ctx) #0 {{\nentry:\n", .{name});
    try w.print("  %it = load ptr, ptr %ctx\n", .{});
    try e.loadField("code", off_code);
    try e.loadField("frame", off_frame);
    try e.loadField("stack", off_stack);
    try e.loadField("hp", off_helpers);
    try w.print("  %pc.p = getelementptr i8, ptr %ctx, i64 {d}\n  %pc0 = load i32, ptr %pc.p\n", .{off_pc});
    // The entry of a proc call is address 0: one compare before the
    // switch.
    try w.writeAll("  %pc.z = icmp eq i32 %pc0, 0\n");
    if (info.reachable[0]) {
        try w.writeAll("  br i1 %pc.z, label %i0, label %sw, !prof !2\nsw:\n");
    } else try w.writeAll("  br label %sw\nsw:\n");
    try w.writeAll("  switch i32 %pc0, label %bad [\n");
    for (0..n) |pc| if (info.reachable[pc]) try w.print("    i32 {d}, label %i{d}\n", .{ pc, pc });
    try w.writeAll("  ]\nbad:\n  ret i32 2\n");
    for (0..n) |pc| {
        e.pc = @intCast(pc);
        try w.print("i{d}:\n", .{pc});
        if (!info.reachable[pc]) {
            try w.writeAll("  call void @llvm.trap()\n  unreachable\n");
            continue;
        }
        try e.instruction(@intCast(pc));
    }
    try w.print("i{d}:\n  call void @llvm.trap()\n  unreachable\n", .{n});
    for (0..n) |pc| if (slows[pc]) try e.slowBlock(@intCast(pc));
    for (0..n) |pc| if (errs[pc]) try w.print("e{d}:\n  store i32 {d}, ptr %pc.p\n  %sp.e{d} = getelementptr i8, ptr %ctx, i64 {d}\n  store i32 {d}, ptr %sp.e{d}\n  ret i32 1\n", .{ pc, pc, pc, off_sp, info.depth[pc], pc });
    try w.writeAll("}\n");
}

/// A value of the IR: an SSA number, or a fixed name.
const V = union(enum) {
    id: u32,
    name: []const u8,

    pub fn format(v: V, w: *Writer) Writer.Error!void {
        switch (v) {
            .id => |k| try w.print("%v{d}", .{k}),
            .name => |s| try w.print("%{s}", .{s}),
        }
    }
};

const it_v: V = .{ .name = "it" };
const code_v: V = .{ .name = "code" };
const frame_v: V = .{ .name = "frame" };
const stack_v: V = .{ .name = "stack" };
const ctx_v: V = .{ .name = "ctx" };

/// A block label: `i` for an instruction, `s` for a slow path, `e` for
/// an error stub, `b` for each other block.
const B = struct {
    kind: u8,
    n: u32,

    pub fn format(b: B, w: *Writer) Writer.Error!void {
        try w.print("%{c}{d}", .{ b.kind, b.n });
    }
};

const E = struct {
    w: *Writer,
    code: *const vm.Code,
    info: *const verify.Info,
    l: layout.Layout,
    slows: []bool,
    errs: []bool,
    tbaa_on: bool,
    pc: u32 = 0,
    next_id: u32 = 0,
    next_b: u32 = 0,

    fn loadField(e: *E, name: []const u8, off: usize) Error!void {
        try e.w.print("  %{s}.p = getelementptr i8, ptr %ctx, i64 {d}\n  %{s} = load ptr, ptr %{s}.p\n", .{ name, off, name, name });
    }

    fn id(e: *E) V {
        e.next_id += 1;
        return .{ .id = e.next_id };
    }

    fn block(e: *E) B {
        e.next_b += 1;
        return .{ .kind = 'b', .n = e.next_b };
    }

    fn bind(e: *E, b: B) Error!void {
        try e.w.print("{c}{d}:\n", .{ b.kind, b.n });
    }

    fn ins(pc: u32) B {
        return .{ .kind = 'i', .n = pc };
    }

    fn slow(e: *E, pc: u32) B {
        e.slows[pc] = true;
        return .{ .kind = 's', .n = pc };
    }

    fn errAt(e: *E, pc: u32) B {
        e.errs[pc] = true;
        return .{ .kind = 'e', .n = pc };
    }

    fn depth(e: *E) i64 {
        return e.info.depth[e.pc];
    }

    /// `base + off` as a pointer.
    fn at(e: *E, base: V, off: i64) Error!V {
        if (off == 0) return base;
        const v = e.id();
        try e.w.print("  {f} = getelementptr i8, ptr {f}, i64 {d}\n", .{ v, base, off });
        return v;
    }

    fn load(e: *E, tag: Tag, ty: []const u8, base: V, off: i64) Error!V {
        const p = try e.at(base, off);
        const v = e.id();
        try e.w.print("  {f} = load {s}, ptr {f}", .{ v, ty, p });
        try e.tbaa(tag);
        return v;
    }

    fn store(e: *E, tag: Tag, ty: []const u8, val: anytype, base: V, off: i64) Error!void {
        const p = try e.at(base, off);
        switch (@TypeOf(val)) {
            V => try e.w.print("  store {s} {f}, ptr {f}", .{ ty, val, p }),
            else => try e.w.print("  store {s} {d}, ptr {f}", .{ ty, val, p }),
        }
        try e.tbaa(tag);
    }

    /// Ends a load or a store: with `tbaa` on, its access tag.
    fn tbaa(e: *E, tag: Tag) Error!void {
        if (e.tbaa_on) try e.w.print(", !tbaa !{d}", .{@as(u32, @backingInt(tag)) + tag_base});
        try e.w.writeAll("\n");
    }

    fn br(e: *E, b: B) Error!void {
        try e.w.print("  br label {f}\n", .{b});
    }

    /// Goes to `yes` when `cond` (an icmp of `ty`) of `x` and `y` holds,
    /// else to a new block that comes next.
    fn brIf(e: *E, cond: []const u8, ty: []const u8, x: V, y: anytype, yes: B) Error!void {
        const c = e.id();
        switch (@TypeOf(y)) {
            V => try e.w.print("  {f} = icmp {s} {s} {f}, {f}\n", .{ c, cond, ty, x, y }),
            else => try e.w.print("  {f} = icmp {s} {s} {f}, {d}\n", .{ c, cond, ty, x, y }),
        }
        const no = e.block();
        // A slow path and an error stub are cold.
        const cold = yes.kind == 's' or yes.kind == 'e';
        try e.w.print("  br i1 {f}, label {f}, label {f}{s}\n", .{ c, yes, no, if (cold) ", !prof !1" else "" });
        try e.bind(no);
    }

    /// A helper call for instruction `pc` with its depth: the result.
    fn call(e: *E, h: Helper, pc: u32) Error!V {
        const f = try e.load(.ctx, "ptr", .{ .name = "hp" }, 8 * @as(i64, @backingInt(h)));
        const r = e.id();
        try e.w.print("  {f} = call i32 {f}(ptr %ctx, i32 {d}, i32 {d})\n", .{ r, f, pc, e.info.depth[pc] });
        return r;
    }

    fn checkError(e: *E, r: V, pc: u32) Error!void {
        try e.brIf("ugt", "i32", r, helpers.yes, e.errAt(pc));
    }

    fn plain(e: *E, h: Helper, pc: u32) Error!void {
        const r = try e.call(h, pc);
        try e.checkError(r, pc);
        try e.br(ins(pc + 1));
    }

    fn branch(e: *E, h: Helper, pc: u32, target: u32) Error!void {
        const r = try e.call(h, pc);
        try e.checkError(r, pc);
        try e.brIf("eq", "i32", r, helpers.yes, ins(target));
        try e.br(ins(pc + 1));
    }

    /// The slow block of `pc`: the helper of the whole instruction.
    fn slowBlock(e: *E, pc: u32) Error!void {
        e.pc = pc;
        const i = e.code.ins[pc];
        const target: ?u32 = switch (i.op) {
            .jump_false, .jump_true => i.a,
            .jf_vv, .jf_vi => i.c,
            .foreach_next, .foreach_next_lists, .str_eq_jump => i.b,
            else => null,
        };
        try e.w.print("s{d}:\n", .{pc});
        if (target) |t| try e.branch(helpers.helperOf(i), pc, t) else try e.plain(helpers.helperOf(i), pc);
    }

    fn instruction(e: *E, pc: u32) Error!void {
        const i = e.code.ins[pc];
        if (e.code.named) switch (i.op) {
            .load, .store, .store_pop, .incr, .incr_drop, .incr_value, .bin_vv, .bin_vi => return e.plain(helpers.helperOf(i), pc),
            .jf_vv, .jf_vi => return e.branch(helpers.helperOf(i), pc, i.c),
            else => {},
        };
        switch (i.op) {
            .pop => try e.br(ins(pc + 1)),
            .jump => try e.br(ins(i.a)),
            .ret => {
                try e.store(.ctx, "i32", e.depth(), ctx_v, off_sp);
                try e.w.writeAll("  ret i32 0\n");
            },
            .step => {
                try e.stepTo(e.slow(pc));
                try e.br(ins(pc + 1));
            },
            .guard => try e.guard(pc),
            .push => {
                const lits = try e.load(.code, "ptr", code_v, e.l.code_lits);
                try e.copy(stack_v, e.depth() * e.l.value_size, lits, @as(i64, i.a) * e.l.value_size);
                try e.br(ins(pc + 1));
            },
            .push_empty => {
                const p = try e.load(.ctx, "ptr", ctx_v, off_empty);
                try e.copy(stack_v, e.depth() * e.l.value_size, p, 0);
                try e.br(ins(pc + 1));
            },
            .load => try e.loadIns(pc),
            .store, .store_pop => {
                const c = try e.cell(i.a, e.l.var_val, e.slow(pc));
                try e.copy(c, e.l.var_payload, stack_v, (e.depth() - 1) * e.l.value_size);
                try e.br(ins(pc + 1));
            },
            .jump_false, .jump_true => {
                const x = try e.stackInt(e.depth() - 1, e.slow(pc));
                try e.brIf(if (i.op == .jump_false) "eq" else "ne", "i64", x, 0, ins(i.a));
                try e.br(ins(pc + 1));
            },
            .to_bool => {
                const d = e.depth();
                const x = try e.stackInt(d - 1, e.slow(pc));
                const c = e.id();
                const z = e.id();
                try e.w.print("  {f} = icmp ne i64 {f}, 0\n  {f} = zext i1 {f} to i64\n", .{ c, x, z, c });
                try e.store(.value, "i64", z, stack_v, (d - 1) * e.l.value_size + e.l.value_payload);
                try e.br(ins(pc + 1));
            },
            .bin_vv, .bin_vi => try e.binSlots(pc),
            .binary => try e.binary(pc),
            .jf_vv, .jf_vi => try e.jfSlots(pc),
            .incr, .incr_drop, .incr_value => try e.incr(pc),
            .str_eq_jump => try e.branch(.str_eq_jump, pc, i.b),
            .foreach_next => try e.foreachNext(pc),
            .foreach_next_lists => try e.branch(.foreach_next_lists, pc, i.b),
            .lappend => try e.lappend(pc),
            .invoke => try e.invoke(pc),
            .lset_drop => try e.plain(.lset_drop, pc),
            .lassign_drop => try e.plain(.lassign_drop, pc),
            .access => switch (i.x) {
                0 => try e.llength(pc),
                1 => try e.lindex(pc),
                else => try e.plain(helpers.accessHelper(i.x), pc),
            },
            inline else => |op| try e.plain(@field(Helper, @tagName(op)), pc),
        }
    }

    // ---- The parts of the fast paths ----

    /// The cell of `slot` with the tag `want`. A link goes to its target,
    /// and each other tag goes to `slow_b`.
    fn cell(e: *E, slot: u32, want: u8, slow_b: B) Error!V {
        const l = e.l;
        const items = try e.load(.frame, "ptr", frame_v, l.frame_items);
        const c0 = try e.load(.frame, "ptr", items, @as(i64, slot) * l.entry_size + l.entry_cell);
        const pre = e.block();
        try e.br(pre);
        try e.bind(pre);
        const check = e.block();
        const link = e.block();
        const follow = e.block();
        const ok = e.block();
        try e.br(check);
        try e.bind(check);
        const c = e.id();
        const next = e.id();
        try e.w.print("  {f} = phi ptr [ {f}, {f} ], [ {f}, {f} ]\n", .{ c, c0, pre, next, follow });
        const t = try e.load(.frame, "i8", c, l.var_tag);
        const eq = e.id();
        try e.w.print("  {f} = icmp eq i8 {f}, {d}\n  br i1 {f}, label {f}, label {f}, !prof !2\n", .{ eq, t, @as(i8, @bitCast(want)), eq, ok, link });
        try e.bind(link);
        const is_link = e.id();
        try e.w.print("  {f} = icmp eq i8 {f}, {d}\n  br i1 {f}, label {f}, label {f}\n", .{ is_link, t, @as(i8, @bitCast(l.var_link)), is_link, follow, slow_b });
        try e.bind(follow);
        const p = try e.at(c, l.var_payload);
        try e.w.print("  {f} = load ptr, ptr {f}", .{ next, p });
        try e.tbaa(.frame);
        try e.br(check);
        try e.bind(ok);
        return c;
    }

    /// The integer of the value of cell `c`, or `slow_b`.
    fn cellInt(e: *E, c: V, slow_b: B) Error!V {
        const t = try e.load(.value, "i8", c, e.l.var_payload + e.l.value_tag);
        try e.brIf("ne", "i8", t, @as(i8, @bitCast(e.l.tag_int)), slow_b);
        return e.load(.value, "i64", c, e.l.var_payload + e.l.value_payload);
    }

    fn stackOff(e: *E, k: i64, off: i64) i64 {
        return k * e.l.value_size + off;
    }

    fn stackTag(e: *E, k: i64, tag: u8, b: B) Error!void {
        const t = try e.load(.value, "i8", stack_v, e.stackOff(k, e.l.value_tag));
        try e.brIf("ne", "i8", t, @as(i8, @bitCast(tag)), b);
    }

    fn stackInt(e: *E, k: i64, slow_b: B) Error!V {
        try e.stackTag(k, e.l.tag_int, slow_b);
        return e.load(.value, "i64", stack_v, e.stackOff(k, e.l.value_payload));
    }

    fn putInt(e: *E, k: i64, x: V) Error!void {
        try e.store(.value, "i64", x, stack_v, e.stackOff(k, e.l.value_payload));
        try e.store(.value, "i8", @as(i8, @bitCast(e.l.tag_int)), stack_v, e.stackOff(k, e.l.value_tag));
    }

    /// Copies a Value: the words at 0 and 8 and the tag byte.
    fn copy(e: *E, dst: V, dst_off: i64, src: V, src_off: i64) Error!void {
        const w0 = try e.load(.value, "i64", src, src_off);
        const w1 = try e.load(.value, "i64", src, src_off + 8);
        const t = try e.load(.value, "i8", src, src_off + e.l.value_tag);
        try e.store(.value, "i64", w0, dst, dst_off);
        try e.store(.value, "i64", w1, dst, dst_off + 8);
        try e.store(.value, "i8", t, dst, dst_off + e.l.value_tag);
    }

    /// The address of item `idx` (an i64) of the buffer of the list
    /// object `obj`.
    fn item(e: *E, obj: V, idx: V) Error!V {
        const buf = try e.load(.obj, "ptr", obj, e.l.obj_buf);
        const off = e.id();
        const p = e.id();
        try e.w.print("  {f} = mul i64 {f}, {d}\n  {f} = getelementptr i8, ptr {f}, i64 {f}\n", .{ off, idx, e.l.value_size, p, buf, off });
        return p;
    }

    /// The step check with the slow path `slow_b`.
    fn stepTo(e: *E, slow_b: B) Error!void {
        const l = e.l;
        const cl = try e.load(.it, "i64", it_v, l.it_compute_limit);
        try e.brIf("eq", "i64", cl, 0, slow_b);
        const dec = e.id();
        try e.w.print("  {f} = sub i64 {f}, 1\n", .{ dec, cl });
        try e.store(.it, "i64", dec, it_v, l.it_compute_limit);
        const trip = try e.load(.it, "i64", it_v, l.it_mem_trip);
        const lim = try e.load(.it, "i64", it_v, l.it_mem_limit);
        const restore = e.block();
        const ok = e.block();
        const c = e.id();
        try e.w.print("  {f} = icmp uge i64 {f}, {f}\n  br i1 {f}, label {f}, label {f}, !prof !1\n", .{ c, trip, lim, c, restore, ok });
        try e.bind(restore);
        const x = try e.load(.it, "i64", it_v, l.it_compute_limit);
        const inc = e.id();
        try e.w.print("  {f} = add i64 {f}, 1\n", .{ inc, x });
        try e.store(.it, "i64", inc, it_v, l.it_compute_limit);
        try e.br(slow_b);
        try e.bind(ok);
    }

    fn guard(e: *E, pc: u32) Error!void {
        const l = e.l;
        const ep = try e.load(.it, "i32", it_v, l.it_epoch);
        const safe = try e.load(.it, "i32", it_v, l.it_safe_epoch);
        const recheck = e.block();
        const back = e.block();
        const c = e.id();
        try e.w.print("  {f} = icmp ne i32 {f}, {f}\n  br i1 {f}, label {f}, label {f}, !prof !1\n", .{ c, ep, safe, c, recheck, back });
        try e.bind(recheck);
        const r = try e.call(.recheck, pc);
        try e.brIf("eq", "i32", r, helpers.yes, ins(e.code.ins[pc].a));
        try e.br(back);
        try e.bind(back);
        // The step of the guard has the helper `step` as its slow path.
        const st = e.block();
        const go = e.block();
        try e.stepTo(st);
        try e.br(go);
        try e.bind(st);
        const r2 = try e.call(.step, pc);
        try e.checkError(r2, pc);
        try e.br(go);
        try e.bind(go);
        try e.br(ins(pc + 1));
    }

    fn loadIns(e: *E, pc: u32) Error!void {
        const i = e.code.ins[pc];
        const d = e.depth();
        const l = e.l;
        if (i.x != 1) {
            const c = try e.cell(i.a, l.var_val, e.slow(pc));
            try e.copy(stack_v, d * l.value_size, c, l.var_payload);
            try e.br(ins(pc + 1));
            return;
        }
        const owned = e.block();
        const c = try e.cell(i.a, l.var_val, owned);
        try e.copy(stack_v, d * l.value_size, c, l.var_payload);
        try e.br(ins(pc + 1));
        try e.bind(owned);
        const c2 = try e.cell(i.a, l.var_owned, e.slow(pc));
        try e.copy(stack_v, d * l.value_size, c2, l.var_payload);
        try e.br(ins(pc + 1));
    }

    /// `x op y` with the checks of the template: an overflow, and a
    /// divisor of 0 or -1, go to `slow_b`. A compare gives 0 or 1.
    fn arith(e: *E, op: expr.BinOp, x: V, y: V, slow_b: B, planted: bool) Error!V {
        const w = e.w;
        if (op == .div or op == .mod) {
            try e.brIf("eq", "i64", y, 0, slow_b);
            try e.brIf("eq", "i64", y, -1, slow_b);
            const q = e.id();
            const r = e.id();
            try w.print("  {f} = sdiv i64 {f}, {f}\n  {f} = srem i64 {f}, {f}\n", .{ q, x, y, r, x, y });
            // A remainder with the sign opposite to the divisor moves the
            // quotient down by one and the remainder up by the divisor.
            const nz = e.id();
            const xr = e.id();
            const neg = e.id();
            const adj = e.id();
            const fixed = e.id();
            const out = e.id();
            try w.print("  {f} = icmp ne i64 {f}, 0\n  {f} = xor i64 {f}, {f}\n  {f} = icmp slt i64 {f}, 0\n  {f} = and i1 {f}, {f}\n", .{ nz, r, xr, r, y, neg, xr, adj, nz, neg });
            if (op == .div) {
                try w.print("  {f} = sub i64 {f}, 1\n", .{ fixed, q });
                try w.print("  {f} = select i1 {f}, i64 {f}, i64 {f}\n", .{ out, adj, fixed, q });
            } else {
                try w.print("  {f} = add i64 {f}, {f}\n", .{ fixed, r, y });
                try w.print("  {f} = select i1 {f}, i64 {f}, i64 {f}\n", .{ out, adj, fixed, r });
            }
            return out;
        }
        const name: ?[]const u8 = switch (op) {
            .add => "sadd",
            .sub => "ssub",
            .mul => "smul",
            else => null,
        };
        if (name) |nm| {
            const out = e.id();
            if (planted) {
                const ir: []const u8 = switch (op) {
                    .add => "add",
                    .sub => "sub",
                    else => "mul",
                };
                try w.print("  {f} = {s} i64 {f}, {f}\n", .{ out, ir, x, y });
                return out;
            }
            const pair = e.id();
            const ov = e.id();
            try w.print("  {f} = call {{ i64, i1 }} @llvm.{s}.with.overflow.i64(i64 {f}, i64 {f})\n", .{ pair, nm, x, y });
            try w.print("  {f} = extractvalue {{ i64, i1 }} {f}, 0\n  {f} = extractvalue {{ i64, i1 }} {f}, 1\n", .{ out, pair, ov, pair });
            const ok = e.block();
            try w.print("  br i1 {f}, label {f}, label {f}, !prof !1\n", .{ ov, slow_b, ok });
            try e.bind(ok);
            return out;
        }
        const c = e.id();
        const out = e.id();
        try w.print("  {f} = icmp {s} i64 {f}, {f}\n  {f} = zext i1 {f} to i64\n", .{ c, cmpName(op), x, y, out, c });
        return out;
    }

    fn cmpName(op: expr.BinOp) []const u8 {
        return switch (op) {
            .lt => "slt",
            .le => "sle",
            .gt => "sgt",
            .ge => "sge",
            .eq => "eq",
            .ne => "ne",
            else => unreachable,
        };
    }

    fn negName(op: expr.BinOp) []const u8 {
        return switch (op) {
            .lt => "sge",
            .le => "sgt",
            .gt => "sle",
            .ge => "slt",
            .eq => "ne",
            .ne => "eq",
            else => unreachable,
        };
    }

    fn litInt(e: *E, index: u32) Error!V {
        const lits = try e.load(.code, "ptr", code_v, e.l.code_lits);
        return e.load(.value, "i64", lits, @as(i64, index) * e.l.value_size + e.l.value_payload);
    }

    /// The two operands of `bin_vv`, `bin_vi`, `jf_vv`, and `jf_vi`.
    fn slotOperands(e: *E, i: vm.Ins, slow_b: B) Error![2]V {
        const c1 = try e.cell(i.a, e.l.var_val, slow_b);
        const x = try e.cellInt(c1, slow_b);
        const y = if (i.op == .bin_vv or i.op == .jf_vv) blk: {
            const c2 = try e.cell(i.b, e.l.var_val, slow_b);
            break :blk try e.cellInt(c2, slow_b);
        } else try e.litInt(i.b);
        return .{ x, y };
    }

    fn binSlots(e: *E, pc: u32) Error!void {
        const i = e.code.ins[pc];
        const op: expr.BinOp = @fromBackingInt(@intCast(i.x));
        if (!helpers.fastOp(op)) return e.plain(helpers.helperOf(i), pc);
        const slow_b = e.slow(pc);
        const xy = try e.slotOperands(i, slow_b);
        const r = try e.arith(op, xy[0], xy[1], slow_b, options.jit_bug and i.op == .bin_vv);
        try e.putInt(e.depth(), r);
        try e.br(ins(pc + 1));
    }

    fn binary(e: *E, pc: u32) Error!void {
        const i = e.code.ins[pc];
        const op: expr.BinOp = @fromBackingInt(@intCast(i.x));
        if (!helpers.fastOp(op)) return e.plain(.binary, pc);
        const d = e.depth();
        const slow_b = e.slow(pc);
        const x = try e.stackInt(d - 2, slow_b);
        const y = try e.stackInt(d - 1, slow_b);
        const r = try e.arith(op, x, y, slow_b, false);
        try e.store(.value, "i64", r, stack_v, e.stackOff(d - 2, e.l.value_payload));
        try e.br(ins(pc + 1));
    }

    fn jfSlots(e: *E, pc: u32) Error!void {
        const i = e.code.ins[pc];
        const op: expr.BinOp = @fromBackingInt(@intCast(i.x));
        const slow_b = e.slow(pc);
        const xy = try e.slotOperands(i, slow_b);
        try e.brIf(negName(op), "i64", xy[0], xy[1], ins(i.c));
        try e.br(ins(pc + 1));
    }

    fn incr(e: *E, pc: u32) Error!void {
        const i = e.code.ins[pc];
        const d = e.depth();
        const l = e.l;
        const slow_b = e.slow(pc);
        const c = try e.cell(i.a, l.var_val, slow_b);
        const x = try e.cellInt(c, slow_b);
        const y = if (i.op == .incr_value) try e.stackInt(d - 1, slow_b) else blk: {
            // The step is in the instruction, never in the code.
            const insp = try e.load(.code, "ptr", code_v, l.code_ins);
            const s32 = try e.load(.code, "i32", insp, @as(i64, pc) * l.ins_size + 8);
            const s64 = e.id();
            try e.w.print("  {f} = sext i32 {f} to i64\n", .{ s64, s32 });
            break :blk s64;
        };
        const r = try e.arith(.add, x, y, slow_b, false);
        try e.store(.value, "i64", r, c, l.var_payload + l.value_payload);
        switch (i.op) {
            .incr => try e.putInt(d, r),
            .incr_value => try e.store(.value, "i64", r, stack_v, e.stackOff(d - 1, l.value_payload)),
            else => {},
        }
        try e.br(ins(pc + 1));
    }

    fn llength(e: *E, pc: u32) Error!void {
        const d = e.depth();
        try e.stackTag(d - 1, e.l.tag_list, e.slow(pc));
        const n = try e.load(.value, "i64", stack_v, e.stackOff(d - 1, e.l.value_len));
        try e.putInt(d - 1, n);
        try e.br(ins(pc + 1));
    }

    fn lindex(e: *E, pc: u32) Error!void {
        const d = e.depth();
        const l = e.l;
        const slow_b = e.slow(pc);
        try e.stackTag(d - 2, l.tag_list, slow_b);
        try e.stackTag(d - 1, l.tag_int, slow_b);
        // An unsigned compare: a negative index is out of range.
        const idx = try e.load(.value, "i64", stack_v, e.stackOff(d - 1, l.value_payload));
        const len = try e.load(.value, "i64", stack_v, e.stackOff(d - 2, l.value_len));
        try e.brIf("uge", "i64", idx, len, slow_b);
        const obj = try e.load(.value, "ptr", stack_v, e.stackOff(d - 2, l.value_payload));
        const p = try e.item(obj, idx);
        try e.copy(stack_v, (d - 2) * l.value_size, p, 0);
        // An item that is a list now has a second holder: its stamp goes
        // to 0, as in `vm.opLindex`.
        try e.stackTag(d - 2, l.tag_list, ins(pc + 1));
        const obj2 = try e.load(.value, "ptr", stack_v, e.stackOff(d - 2, l.value_payload));
        try e.store(.obj, "i64", 0, obj2, l.obj_own_stamp);
        try e.br(ins(pc + 1));
    }

    fn lappend(e: *E, pc: u32) Error!void {
        if (e.code.named) return e.plain(.lappend, pc);
        const i = e.code.ins[pc];
        const d = e.depth();
        const l = e.l;
        const slow_b = e.slow(pc);
        const c = try e.cell(i.a, l.var_val, slow_b);
        const t = try e.load(.value, "i8", c, l.var_payload + l.value_tag);
        try e.brIf("ne", "i8", t, @as(i8, @bitCast(l.tag_list)), slow_b);
        const obj = try e.load(.value, "ptr", c, l.var_payload + l.value_payload);
        const len = try e.load(.value, "i64", c, l.var_payload + l.value_len);
        const used = try e.load(.obj, "i64", obj, l.obj_used);
        try e.brIf("ne", "i64", len, used, slow_b);
        const cap = try e.load(.obj, "i64", obj, l.obj_buf_len);
        try e.brIf("uge", "i64", len, cap, slow_b);
        const p = try e.item(obj, len);
        try e.copy(p, 0, stack_v, (d - 1) * l.value_size);
        const u = try e.load(.obj, "i64", obj, l.obj_used);
        const used1 = e.id();
        try e.w.print("  {f} = add i64 {f}, 1\n", .{ used1, u });
        try e.store(.obj, "i64", used1, obj, l.obj_used);
        const n = try e.load(.value, "i64", c, l.var_payload + l.value_len);
        const n1 = e.id();
        try e.w.print("  {f} = add i64 {f}, 1\n", .{ n1, n });
        try e.store(.value, "i64", n1, c, l.var_payload + l.value_len);
        try e.copy(stack_v, (d - 1) * l.value_size, c, l.var_payload);
        try e.br(ins(pc + 1));
    }

    fn foreachNext(e: *E, pc: u32) Error!void {
        const i = e.code.ins[pc];
        const table = e.code.tables[i.a];
        if (e.code.named or table.len > 4) return e.branch(.foreach_next, pc, i.b);
        const l = e.l;
        const d = e.depth();
        const slow_b = e.slow(pc);
        try e.stackTag(d - 2, l.tag_list, slow_b);
        try e.stackTag(d - 1, l.tag_int, slow_b);
        const idx = try e.load(.value, "i64", stack_v, e.stackOff(d - 1, l.value_payload));
        const len = try e.load(.value, "i64", stack_v, e.stackOff(d - 2, l.value_len));
        try e.brIf("uge", "i64", idx, len, ins(i.b));
        var cells: [4]V = undefined;
        for (table, 0..) |slot, k| cells[k] = try e.cell(slot, l.var_val, slow_b);
        try e.stepTo(slow_b);
        for (table, 0..) |_, k| {
            const x = try e.load(.value, "i64", stack_v, e.stackOff(d - 1, l.value_payload));
            const xk = e.id();
            try e.w.print("  {f} = add i64 {f}, {d}\n", .{ xk, x, k });
            const n = try e.load(.value, "i64", stack_v, e.stackOff(d - 2, l.value_len));
            const empty = e.block();
            const have = e.block();
            const join = e.block();
            const c = e.id();
            try e.w.print("  {f} = icmp uge i64 {f}, {f}\n  br i1 {f}, label {f}, label {f}\n", .{ c, xk, n, c, empty, have });
            try e.bind(have);
            const obj = try e.load(.value, "ptr", stack_v, e.stackOff(d - 2, l.value_payload));
            const p = try e.item(obj, xk);
            const have_end = e.block();
            try e.br(have_end);
            try e.bind(have_end);
            try e.br(join);
            try e.bind(empty);
            const ep = try e.load(.ctx, "ptr", ctx_v, off_empty);
            try e.br(join);
            try e.bind(join);
            const src = e.id();
            try e.w.print("  {f} = phi ptr [ {f}, {f} ], [ {f}, {f} ]\n", .{ src, p, have_end, ep, empty });
            try e.copy(cells[k], l.var_payload, src, 0);
        }
        const x = try e.load(.value, "i64", stack_v, e.stackOff(d - 1, l.value_payload));
        const x2 = e.id();
        try e.w.print("  {f} = add i64 {f}, {d}\n", .{ x2, x, table.len });
        try e.store(.value, "i64", x2, stack_v, e.stackOff(d - 1, l.value_payload));
        try e.br(ins(pc + 1));
    }

    fn invoke(e: *E, pc: u32) Error!void {
        const l = e.l;
        const i = e.code.ins[pc];
        const slow_b = e.slow(pc);
        const sites = try e.load(.code, "ptr", code_v, l.code_sites);
        const cmd = try e.load(.code, "ptr", sites, @as(i64, i.a) * 8);
        const res = try e.load(.code, "i64", cmd, l.cmd_resolved);
        try e.brIf("eq", "i64", res, 0, slow_b);
        const ce = try e.load(.code, "i32", cmd, l.cmd_epoch);
        const ie = try e.load(.it, "i32", it_v, l.it_epoch);
        try e.brIf("ne", "i32", ce, ie, slow_b);
        const cns = try e.load(.code, "i64", cmd, l.cmd_ns);
        const ins_ = try e.load(.it, "i64", it_v, l.it_ns);
        try e.brIf("ne", "i64", cns, ins_, slow_b);
        try e.plain(.call_direct, pc);
    }
};
