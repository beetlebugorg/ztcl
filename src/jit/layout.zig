//! The layout probe: the byte offsets and tag numbers that machine code
//! reads.
//!
//! `Value` and the cell of a variable are Zig tagged unions, and Zig
//! does not fix their layout. The probe finds the tag byte of a union
//! from two values that differ only in the tag: exactly one byte must
//! differ. It then checks that each tag is the full byte of its number,
//! and that the payloads of the kinds share their offsets. Struct fields
//! use `@offsetOf`, and a slice shows its two words through a known
//! pointer and length. `probe` returns null when a check fails, and the
//! JIT then stays off.
//!
//! Machine code writes a tag as the full byte with the tag number, and
//! reads a tag with the mask.
//!
//! The layout record (`encode`, `decode`) is the form of a `Layout` in
//! a file, for the code of the AOT target (docs/dev/aot-tasks/): the
//! marker `ZTCLLAY` and a version byte, then each field of `Layout` in
//! the order of its declaration, a `u32` as 4 bytes in little endian and
//! a `u8` as one byte. A build makes the code of a target from the
//! record of the runtime of that target, and the runtime compares the
//! record with its own probe at start.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("../interp/interp.zig");
const value = @import("../value.zig");
const vm = @import("../vm.zig");

const Value = value.Value;
const Var = interp.Var;
const Interp = interp.Interp;

pub const Layout = struct {
    value_size: u32,
    /// The offset of the tag byte.
    value_tag: u32,
    value_mask: u8,
    tag_int: u8,
    tag_double: u8,
    tag_str: u8,
    tag_list: u8,
    /// The offset of the integer, the double, the string pointer, and the
    /// list object. `value_len` is the offset of the two lengths.
    value_payload: u32,
    value_len: u32,
    /// The offset of the tag byte of `Var.v`, from the start of the `Var`.
    var_tag: u32,
    var_mask: u8,
    var_undef: u8,
    var_val: u8,
    var_owned: u8,
    var_link: u8,
    /// The offset of the `Value` or the link pointer in a `Var`.
    var_payload: u32,
    /// `VarEntry`.
    entry_size: u32,
    entry_cell: u32,
    /// The offsets of the pointer and the length of `Frame.vars.items`.
    frame_items: u32,
    frame_len: u32,
    slice_ptr: u32,
    slice_len: u32,
    /// `List` in a `Value`, and `ListObj`.
    list_obj: u32,
    list_len: u32,
    obj_buf: u32,
    obj_buf_len: u32,
    obj_used: u32,
    obj_dict_len: u32,
    obj_index: u32,
    obj_own_stamp: u32,
    // Offsets in `Interp`.
    it_epoch: u32,
    it_safe_epoch: u32,
    it_compute_limit: u32,
    it_mem_used: u32,
    /// `counter.trip`: the count that the limit check of a step reads.
    it_mem_trip: u32,
    it_mem_limit: u32,
    /// `Interp.ns.ptr`.
    it_ns: u32,
    /// The fields of a command site that `Interp.resolve` checks.
    cmd_resolved: u32,
    cmd_epoch: u32,
    cmd_ns: u32,
    /// The tag of `Command.impl` and its byte for a proc, the place of
    /// the pointer of a proc, and the place of `Proc.id`.
    command_tag: u32,
    /// The fields of `Interp` that the call of a proc checks first:
    /// `depth`, `lev`, `lev_base`, `max_depth` (64 bits), `nest`,
    /// `max_nest`, and `var_traces`, each 32 bits but `max_depth`.
    it_depth: u32,
    it_lev: u32,
    it_lev_base: u32,
    it_max_depth: u32,
    it_nest: u32,
    it_max_nest: u32,
    it_var_traces: u32,
    command_proc: u8,
    command_impl: u32,
    proc_id: u32,
    code_sites: u32,
    // The offsets of the pointers of `Code.lits` and `Code.ins`.
    code_lits: u32,
    code_ins: u32,
    ins_size: u32,
};

const max_offset = 65535;

/// The offset of the one byte that differs, or null.
fn oneDiff(a: []const u8, b: []const u8) ?u32 {
    var at: ?u32 = null;
    for (a, b, 0..) |x, y, i| {
        if (x == y) continue;
        if (at != null) return null;
        at = @intCast(i);
    }
    return at;
}

fn zeroed(comptime T: type) T {
    var v: T = undefined;
    @memset(std.mem.asBytes(&v), 0);
    return v;
}

fn offset(base: anytype, field: anytype) u32 {
    return @intCast(@intFromPtr(field) - @intFromPtr(base));
}

/// The bytes of a pointer: 8 on a 64-bit target, 4 on wasm32.
const word: u32 = @sizeOf(usize);

/// The two words of a slice: the offset of the pointer and of the length.
fn sliceWords() ?[2]u32 {
    const bytes: [8]u8 = @splat(0);
    const s: []const u8 = bytes[0..5];
    var words: [2]usize = undefined;
    @memcpy(std.mem.asBytes(&words), std.mem.asBytes(&s));
    if (words[0] == @intFromPtr(&bytes) and words[1] == 5) return .{ 0, word };
    if (words[1] == @intFromPtr(&bytes) and words[0] == 5) return .{ word, 0 };
    return null;
}

pub fn probe() ?Layout {
    var l: Layout = undefined;
    if (@sizeOf([]const u8) != 2 * word) return null;
    const sw = sliceWords() orelse return null;
    l.slice_ptr = sw[0];
    l.slice_len = sw[1];

    // The tag of a Value.
    l.value_size = @sizeOf(Value);
    if (l.value_size > 32) return null;
    const VTag = std.meta.Tag(Value);
    var obj = zeroed(value.ListObj);
    const text: []const u8 = @as([*]const u8, @ptrCast(&obj))[0..3];
    var vs = zeroed(Value);
    vs = .{ .str = text };
    var vl = zeroed(Value);
    vl = .{ .list = .{ .obj = &obj, .len = 3 } };
    l.value_tag = oneDiff(std.mem.asBytes(&vs), std.mem.asBytes(&vl)) orelse return null;
    l.value_mask = @intCast((1 << @bitSizeOf(VTag)) - 1);
    var vi = zeroed(Value);
    vi = .{ .int = -2 };
    var vd = zeroed(Value);
    vd = .{ .double = 1.5 };
    const kinds = [_]*const Value{ &vi, &vd, &vs, &vl };
    const tags = [_]VTag{ .int, .double, .str, .list };
    for (kinds, tags) |v, t| {
        const b = std.mem.asBytes(v)[l.value_tag];
        if (b != @backingInt(t) or b & l.value_mask != @backingInt(t)) return null;
    }
    l.tag_int = @backingInt(VTag.int);
    l.tag_double = @backingInt(VTag.double);
    l.tag_str = @backingInt(VTag.str);
    l.tag_list = @backingInt(VTag.list);

    // The payloads of a Value.
    l.value_payload = offset(&vi, &vi.int);
    if (offset(&vd, &vd.double) != l.value_payload) return null;
    l.list_obj = offset(&vl.list, &vl.list.obj);
    l.list_len = offset(&vl.list, &vl.list.len);
    const str_ptr = offset(&vs, &vs.str) + l.slice_ptr;
    const str_len = offset(&vs, &vs.str) + l.slice_len;
    if (str_ptr != l.value_payload) return null;
    if (offset(&vl, &vl.list) + l.list_obj != l.value_payload) return null;
    l.value_len = str_len;
    if (offset(&vl, &vl.list) + l.list_len != l.value_len) return null;
    // The payload words come before the tag.
    if (l.value_payload + 8 > l.value_tag or l.value_len + word > l.value_tag) return null;

    // The tag of a cell.
    const CTag = std.meta.Tag(@TypeOf(@as(Var, undefined).v));
    var cv = zeroed(Var);
    cv.v = .{ .val = vi };
    var co = zeroed(Var);
    co.v = .{ .owned = vi };
    l.var_tag = oneDiff(std.mem.asBytes(&cv), std.mem.asBytes(&co)) orelse return null;
    l.var_mask = @intCast((1 << @bitSizeOf(CTag)) - 1);
    l.var_payload = offset(&cv, &cv.v.val);
    if (offset(&co, &co.v.owned) != l.var_payload) return null;
    var ck = zeroed(Var);
    ck.v = .{ .link = &cv };
    if (offset(&ck, &ck.v.link) != l.var_payload) return null;
    var cu = zeroed(Var);
    cu.v = .undef;
    var array = zeroed(interp.ArrayMap);
    var ca = zeroed(Var);
    ca.v = .{ .arr = &array };
    const cells = [_]*const Var{ &cu, &cv, &co, &ck, &ca };
    const ctags = [_]CTag{ .undef, .val, .owned, .link, .arr };
    for (cells, ctags) |c, t| {
        const b = std.mem.asBytes(c)[l.var_tag];
        if (b != @backingInt(t) or b & l.var_mask != @backingInt(t)) return null;
    }
    // The tag byte is outside the Value of the cell.
    if (l.var_tag >= l.var_payload and l.var_tag < l.var_payload + l.value_size) return null;
    l.var_undef = @backingInt(CTag.undef);
    l.var_val = @backingInt(CTag.val);
    l.var_owned = @backingInt(CTag.owned);
    l.var_link = @backingInt(CTag.link);

    // Structs.
    l.entry_size = @sizeOf(interp.VarEntry);
    l.entry_cell = @offsetOf(interp.VarEntry, "cell");
    const vars = @offsetOf(interp.Frame, "vars") + @offsetOf(std.ArrayList(interp.VarEntry), "items");
    l.frame_items = vars + l.slice_ptr;
    l.frame_len = vars + l.slice_len;
    l.obj_buf = @offsetOf(value.ListObj, "buf") + l.slice_ptr;
    l.obj_buf_len = @offsetOf(value.ListObj, "buf") + l.slice_len;
    l.obj_used = @offsetOf(value.ListObj, "used");
    l.obj_dict_len = @offsetOf(value.ListObj, "dict_len");
    l.obj_index = @offsetOf(value.ListObj, "index");
    l.obj_own_stamp = @offsetOf(value.ListObj, "own_stamp");
    if (@sizeOf(@FieldType(value.ListObj, "index")) != word or @sizeOf(@FieldType(value.ListObj, "dict_len")) != word or @sizeOf(@FieldType(value.ListObj, "own_stamp")) != 8) return null;
    l.it_epoch = @offsetOf(Interp, "epoch");
    l.it_safe_epoch = @offsetOf(Interp, "safe_epoch");
    l.it_compute_limit = @offsetOf(Interp, "compute_limit");
    const counter = @offsetOf(Interp, "counter");
    l.it_mem_used = counter + @offsetOf(interp.Counting, "used");
    l.it_mem_trip = counter + @offsetOf(interp.Counting, "trip");
    l.it_mem_limit = @offsetOf(Interp, "mem_limit");
    l.it_ns = @offsetOf(Interp, "ns") + l.slice_ptr;
    l.cmd_resolved = @offsetOf(interp.Cmd, "resolved");
    l.cmd_epoch = @offsetOf(interp.Cmd, "epoch");
    l.cmd_ns = @offsetOf(interp.Cmd, "ns");
    if (@sizeOf(@FieldType(interp.Cmd, "epoch")) != 4 or @sizeOf(@FieldType(Interp, "epoch")) != 4) return null;
    if (@sizeOf(@FieldType(interp.Cmd, "resolved")) != word) return null;
    // The same pointer in both forms: only the tag differs. The address
    // is aligned for each pointer type.
    var cn = zeroed(interp.Command);
    cn.impl = .{ .native = @ptrFromInt(4096) };
    var cp = zeroed(interp.Command);
    cp.impl = .{ .proc = @ptrFromInt(4096) };
    l.command_tag = oneDiff(std.mem.asBytes(&cn), std.mem.asBytes(&cp)) orelse return null;
    l.command_proc = std.mem.asBytes(&cp)[l.command_tag];
    l.command_impl = offset(&cp, &cp.impl.proc);
    if (offset(&cn, &cn.impl.native) != l.command_impl) return null;
    if (l.command_tag >= l.command_impl and l.command_tag < l.command_impl + word) return null;
    l.proc_id = @offsetOf(interp.Proc, "id");
    l.it_depth = @offsetOf(Interp, "depth");
    l.it_lev = @offsetOf(Interp, "lev");
    l.it_lev_base = @offsetOf(Interp, "lev_base");
    l.it_max_depth = @offsetOf(Interp, "max_depth");
    l.it_nest = @offsetOf(Interp, "nest");
    l.it_max_nest = @offsetOf(Interp, "max_nest");
    l.it_var_traces = @offsetOf(Interp, "traces") + @offsetOf(interp.Traces, "vars");
    if (@sizeOf(@FieldType(interp.Traces, "vars")) != 4) return null;
    inline for (.{ "depth", "lev", "lev_base", "nest", "max_nest" }) |f| {
        if (@sizeOf(@FieldType(Interp, f)) != 4) return null;
    }
    if (@sizeOf(@FieldType(Interp, "max_depth")) != 8) return null;
    if (@sizeOf(@FieldType(interp.Proc, "id")) != 8) return null;
    l.code_sites = @offsetOf(vm.Code, "sites") + l.slice_ptr;
    l.code_lits = @offsetOf(vm.Code, "lits") + l.slice_ptr;
    l.code_ins = @offsetOf(vm.Code, "ins") + l.slice_ptr;
    l.ins_size = @sizeOf(vm.Ins);
    if (l.ins_size != 12 or @offsetOf(vm.Ins, "b") != 8) return null;

    inline for (comptime std.meta.fieldNames(Layout)) |name| {
        if (@FieldType(Layout, name) == u32 and @field(l, name) > max_offset) return null;
    }
    return l;
}

/// The marker and the version of a layout record.
const record_magic = "ZTCLLAY";
const record_version: u8 = 2;

/// The bytes of a layout record.
pub const record_len = blk: {
    var n: usize = record_magic.len + 1;
    for (std.meta.fieldNames(Layout)) |name| n += @sizeOf(@FieldType(Layout, name));
    break :blk n;
};

/// The record of a layout.
pub fn encode(l: Layout) [record_len]u8 {
    var out: [record_len]u8 = undefined;
    @memcpy(out[0..record_magic.len], record_magic);
    out[record_magic.len] = record_version;
    var at: usize = record_magic.len + 1;
    inline for (comptime std.meta.fieldNames(Layout)) |name| {
        const T = @FieldType(Layout, name);
        const v = @field(l, name);
        switch (T) {
            u32 => std.mem.writeInt(u32, out[at..][0..4], v, .little),
            u8 => out[at] = v,
            else => @compileError("a field of Layout is a u32 or a u8"),
        }
        at += @sizeOf(T);
    }
    return out;
}

/// The layout of a record, or null for bytes of another form or version.
pub fn decode(bytes: []const u8) ?Layout {
    if (bytes.len != record_len) return null;
    if (!std.mem.eql(u8, bytes[0..record_magic.len], record_magic) or bytes[record_magic.len] != record_version) return null;
    var l: Layout = undefined;
    var at: usize = record_magic.len + 1;
    inline for (comptime std.meta.fieldNames(Layout)) |name| {
        const T = @FieldType(Layout, name);
        @field(l, name) = switch (T) {
            u32 => std.mem.readInt(u32, bytes[at..][0..4], .little),
            u8 => bytes[at],
            else => unreachable,
        };
        at += @sizeOf(T);
    }
    return l;
}

test "layout: a record gives the layout back" {
    const l = probe() orelse return error.SkipZigTest;
    const r = encode(l);
    const back = decode(&r) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqualDeep(l, back);
    try std.testing.expectEqualSlices(u8, &r, &encode(back));
    // Another version, another length, or another marker gives null.
    var other = r;
    other[record_magic.len] +%= 1;
    try std.testing.expect(decode(&other) == null);
    try std.testing.expect(decode(r[0 .. r.len - 1]) == null);
    other = r;
    other[0] = 'X';
    try std.testing.expect(decode(&other) == null);
}
