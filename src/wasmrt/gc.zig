//! The GC types of WebAssembly 3.0 at run time: structs, arrays, and
//! i31 references, and the casts between reference types.
//!
//! A reference is one slot of 64 bits. 0 is null. The two top bits give
//! the kind: 0 is a function (its address plus 1) or a reference of the
//! host, 1 is an i31 (the low 31 bits), 2 is an object (its index in
//! `Store.objs`), and 3 is a reference of the host made internal by
//! `any.convert_extern`. `extern.convert_any` gives the reference of
//! the host back, and keeps an i31 or an object as it is.
//!
//! An object keeps its type and its fields in slots: a v128 field takes
//! two slots, and a packed field keeps its i8 or i16 in the low bits of
//! its slot. The store keeps each object until it is freed; there is no
//! collection yet.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const mod = @import("module.zig");
const exec = @import("exec.zig");
const ValType = mod.ValType;
const FuncType = mod.FuncType;
const Ins = mod.Ins;
const op = mod.op;
const Store = exec.Store;
const Instance = exec.Instance;
const Error = exec.Error;

pub const tag_mask: u64 = 3 << 62;
pub const tag_i31: u64 = 1 << 62;
pub const tag_obj: u64 = 2 << 62;
pub const tag_ext: u64 = 3 << 62;

pub const Obj = struct {
    type: *const FuncType,
    /// The fields of a struct, or the elements of an array, in slots.
    vals: []u64,
    /// The count of elements of an array.
    len: u32 = 0,
    /// A continuation: its top and bottom fibers, null after a resume
    /// took it (`cont.zig`), and in `vals` the values of `cont.bind`.
    top: ?*@import("cont.zig").Fiber = null,
    bottom: ?*@import("cont.zig").Fiber = null,
};

/// The count of slots of a field.
pub fn fieldSlots(f: mod.Field) u32 {
    return if (f.pack == 0 and f.val == .v128) 2 else 1;
}

/// The first slot of field `y` of a struct type.
pub fn fieldSlot(t: *const FuncType, y: u32) u32 {
    var n: u32 = 0;
    for (t.fields[0..y]) |f| n += fieldSlots(f);
    return n;
}

pub fn obj(s: *Store, r: u64) *Obj {
    return &s.objs.items[@intCast(r & ~tag_mask)];
}

pub fn newObj(s: *Store, t: *const FuncType, nslots: usize, len: u32) Error!u64 {
    if (s.grow_hook) |h| if (!h.fits(h.ctx, nslots * 8 + @sizeOf(Obj))) return error.MemoryLimit;
    const vals = try s.gpa.alloc(u64, nslots);
    @memset(vals, 0);
    s.objs.append(s.gpa, .{ .type = t, .vals = vals, .len = len }) catch |e| {
        s.gpa.free(vals);
        return e;
    };
    return tag_obj | (s.objs.items.len - 1);
}

/// The value of a packed field as it is kept.
fn wrap(f: mod.Field, v: u64) u64 {
    return switch (f.pack) {
        0x78 => v & 0xff,
        0x77 => v & 0xffff,
        else => v,
    };
}

/// The value of a packed field on the stack: `signed` extends its sign.
fn unwrap(f: mod.Field, v: u64, signed: bool) u64 {
    return switch (f.pack) {
        0x78 => if (signed) @as(u32, @bitCast(@as(i32, @as(i8, @bitCast(@as(u8, @truncate(v))))))) else v,
        0x77 => if (signed) @as(u32, @bitCast(@as(i32, @as(i16, @bitCast(@as(u16, @truncate(v))))))) else v,
        else => v,
    };
}

/// True when reference `r` has heap type `h` of the types of `inst`.
pub fn refHas(s: *Store, types: []const FuncType, r: u64, h: u32) bool {
    const tag = r & tag_mask;
    if (h & ValType.idx_bit != 0) {
        const want = &types[h & ~ValType.idx_bit];
        if (tag == tag_obj) return obj(s, r).type.subOf(want);
        if (tag == 0 and want.kind == .func) return s.funcs.items[@intCast(r - 1)].type.subOf(want);
        return false;
    }
    return switch (h) {
        ValType.any_heap => tag != 0,
        ValType.eq_heap => tag == tag_i31 or tag == tag_obj,
        ValType.i31_heap => tag == tag_i31,
        ValType.struct_heap => tag == tag_obj and obj(s, r).type.kind == .@"struct",
        ValType.cont_heap => tag == tag_obj and obj(s, r).type.kind == .cont,
        ValType.array_heap => tag == tag_obj and obj(s, r).type.kind == .array,
        ValType.func_heap, ValType.extern_heap, ValType.exn_heap => true,
        else => false,
    };
}

/// The result of ref.test: `ins.a` is the heap type, `ins.b` 1 when
/// null passes.
fn testRef(s: *Store, inst: *Instance, r: u64, ins: Ins) bool {
    if (r == 0) return ins.b & 1 != 0;
    return refHas(s, inst.module.types, r, ins.a);
}

fn arrayIndex(o: *const Obj, i: u64, n: u64) Error!void {
    if (i > o.len or o.len - i < n) return error.OutOfBoundsArray;
}

/// Runs one GC instruction (op.fb plus the opcode after 0xFB) and
/// gives the new height of the stack.
pub fn run(s: *Store, inst: *Instance, st: [*]u64, sp_in: usize, ins: Ins) Error!usize {
    var sp = sp_in;
    const types = inst.module.types;
    switch (ins.op - op.fb) {
        // struct.new, struct.new_default
        0, 1 => {
            const t = &types[ins.a];
            var n: usize = 0;
            for (t.fields) |f| n += fieldSlots(f);
            const r = try newObj(s, t, n, 0);
            if (ins.op == op.fb) {
                sp -= n;
                const o = obj(s, r);
                var j: usize = 0;
                for (t.fields) |f| {
                    o.vals[j] = wrap(f, st[sp + j]);
                    if (fieldSlots(f) == 2) o.vals[j + 1] = st[sp + j + 1];
                    j += fieldSlots(f);
                }
            }
            st[sp] = r;
            sp += 1;
        },
        // struct.get, struct.get_s, struct.get_u
        2, 3, 4 => {
            const r = st[sp - 1];
            if (r == 0) return error.NullStruct;
            const t = &types[ins.a];
            const f = t.fields[@intCast(ins.b >> 32)];
            const slot: u32 = @truncate(ins.b);
            const o = obj(s, r);
            st[sp - 1] = unwrap(f, o.vals[slot], ins.op == op.fb + 3);
            if (fieldSlots(f) == 2) {
                st[sp] = o.vals[slot + 1];
                sp += 1;
            }
        },
        // struct.set
        5 => {
            const t = &types[ins.a];
            const f = t.fields[@intCast(ins.b >> 32)];
            const slot: u32 = @truncate(ins.b);
            const n = fieldSlots(f);
            sp -= n + 1;
            const r = st[sp];
            if (r == 0) return error.NullStruct;
            const o = obj(s, r);
            o.vals[slot] = wrap(f, st[sp + 1]);
            if (n == 2) o.vals[slot + 1] = st[sp + 2];
        },
        // array.new, array.new_default
        6, 7 => {
            const t = &types[ins.a];
            const f = t.fields[0];
            const w = fieldSlots(f);
            sp -= 1;
            const len = @as(u32, @truncate(st[sp]));
            const r = try newObj(s, t, @as(usize, len) * w, len);
            const o = obj(s, r);
            if (ins.op == op.fb + 6) {
                sp -= w;
                var i: usize = 0;
                while (i < len) : (i += 1) {
                    o.vals[i * w] = wrap(f, st[sp]);
                    if (w == 2) o.vals[i * w + 1] = st[sp + 1];
                }
            }
            st[sp] = r;
            sp += 1;
        },
        // array.new_fixed
        8 => {
            const t = &types[ins.a];
            const f = t.fields[0];
            const w = fieldSlots(f);
            const len: u32 = @intCast(ins.b);
            const r = try newObj(s, t, @as(usize, len) * w, len);
            const o = obj(s, r);
            sp -= len * w;
            for (0..len * w) |i| o.vals[i] = if (w == 2) st[sp + i] else wrap(f, st[sp + i]);
            st[sp] = r;
            sp += 1;
        },
        // array.new_data, array.new_elem
        9, 10 => {
            const t = &types[ins.a];
            sp -= 2;
            const off: u64 = @as(u32, @truncate(st[sp]));
            const len: u32 = @truncate(st[sp + 1]);
            if (ins.op == op.fb + 9) {
                const bytes = inst.datas[@intCast(ins.b)];
                const need = @as(u64, len) * dataSize(t.fields[0]);
                if (off > bytes.len or bytes.len - off < need) return error.OutOfBoundsMemory;
            } else {
                const refs = inst.elems[@intCast(ins.b)];
                if (off > refs.len or refs.len - off < len) return error.OutOfBoundsTable;
            }
            const r = try newObj(s, t, @as(usize, len) * fieldSlots(t.fields[0]), len);
            if (ins.op == op.fb + 9) try fromData(obj(s, r), inst.datas[@intCast(ins.b)], off, 0, len) else try fromElem(obj(s, r), inst.elems[@intCast(ins.b)], off, 0, len);
            st[sp] = r;
            sp += 1;
        },
        // array.get, array.get_s, array.get_u
        11, 12, 13 => {
            sp -= 1;
            const i: u64 = @as(u32, @truncate(st[sp]));
            const r = st[sp - 1];
            if (r == 0) return error.NullArray;
            const o = obj(s, r);
            try arrayIndex(o, i, 1);
            const f = types[ins.a].fields[0];
            const w = fieldSlots(f);
            st[sp - 1] = unwrap(f, o.vals[@intCast(i * w)], ins.op == op.fb + 12);
            if (w == 2) {
                st[sp] = o.vals[@intCast(i * w + 1)];
                sp += 1;
            }
        },
        // array.set
        14 => {
            const f = types[ins.a].fields[0];
            const w = fieldSlots(f);
            sp -= w + 2;
            const r = st[sp];
            if (r == 0) return error.NullArray;
            const o = obj(s, r);
            const i: u64 = @as(u32, @truncate(st[sp + 1]));
            try arrayIndex(o, i, 1);
            o.vals[@intCast(i * w)] = wrap(f, st[sp + 2]);
            if (w == 2) o.vals[@intCast(i * w + 1)] = st[sp + 3];
        },
        // array.len
        15 => {
            const r = st[sp - 1];
            if (r == 0) return error.NullArray;
            st[sp - 1] = obj(s, r).len;
        },
        // array.fill
        16 => {
            const f = types[ins.a].fields[0];
            const w = fieldSlots(f);
            sp -= w + 3;
            const r = st[sp];
            if (r == 0) return error.NullArray;
            const o = obj(s, r);
            const d: u64 = @as(u32, @truncate(st[sp + 1]));
            const n: u64 = @as(u32, @truncate(st[sp + 2 + w]));
            try arrayIndex(o, d, n);
            var i = d;
            while (i < d + n) : (i += 1) {
                o.vals[@intCast(i * w)] = wrap(f, st[sp + 2]);
                if (w == 2) o.vals[@intCast(i * w + 1)] = st[sp + 3];
            }
        },
        // array.copy
        17 => {
            sp -= 5;
            const rd = st[sp];
            const d: u64 = @as(u32, @truncate(st[sp + 1]));
            const rs = st[sp + 2];
            const so: u64 = @as(u32, @truncate(st[sp + 3]));
            const n: u64 = @as(u32, @truncate(st[sp + 4]));
            if (rd == 0 or rs == 0) return error.NullArray;
            const od = obj(s, rd);
            const os = obj(s, rs);
            try arrayIndex(od, d, n);
            try arrayIndex(os, so, n);
            const w = fieldSlots(types[ins.a].fields[0]);
            const dst = od.vals[@intCast(d * w)..@intCast((d + n) * w)];
            const src = os.vals[@intCast(so * w)..@intCast((so + n) * w)];
            if (@intFromPtr(dst.ptr) <= @intFromPtr(src.ptr)) std.mem.copyForwards(u64, dst, src) else std.mem.copyBackwards(u64, dst, src);
        },
        // array.init_data, array.init_elem
        18, 19 => {
            sp -= 4;
            const r = st[sp];
            const d: u64 = @as(u32, @truncate(st[sp + 1]));
            const off: u64 = @as(u32, @truncate(st[sp + 2]));
            const n: u32 = @truncate(st[sp + 3]);
            if (r == 0) return error.NullArray;
            const o = obj(s, r);
            try arrayIndex(o, d, n);
            if (ins.op == op.fb + 18) try fromData(o, inst.datas[@intCast(ins.b >> 32)], off, d, n) else try fromElem(o, inst.elems[@intCast(ins.b >> 32)], off, d, n);
        },
        // ref.test
        20 => st[sp - 1] = @intFromBool(testRef(s, inst, st[sp - 1], ins)),
        // ref.cast
        22 => if (!testRef(s, inst, st[sp - 1], ins)) return error.CastFailure,
        // The tests of br_on_cast and br_on_cast_fail: the ref stays,
        // and an i32 for the br_if after it.
        24, 25 => {
            const ok = testRef(s, inst, st[sp - 1], ins);
            st[sp] = @intFromBool(ok == (ins.op == op.fb + 24));
            sp += 1;
        },
        // any.convert_extern
        26 => {
            const r = st[sp - 1];
            if (r != 0 and r & tag_mask == 0) st[sp - 1] = r | tag_ext;
        },
        // extern.convert_any
        27 => {
            const r = st[sp - 1];
            if (r & tag_mask == tag_ext) st[sp - 1] = r & ~tag_mask;
        },
        // ref.i31
        28 => st[sp - 1] = tag_i31 | (st[sp - 1] & 0x7fff_ffff),
        // i31.get_s, i31.get_u
        29, 30 => {
            const r = st[sp - 1];
            if (r == 0) return error.NullI31;
            const v: u32 = @truncate(r & 0x7fff_ffff);
            st[sp - 1] = if (ins.op == op.fb + 29) @as(u32, @bitCast(@as(i32, @bitCast(v << 1)) >> 1)) else v;
        },
        else => unreachable,
    }
    return sp;
}

/// The count of bytes of an element of an array in a data segment.
fn dataSize(f: mod.Field) u64 {
    return switch (f.pack) {
        0x78 => 1,
        0x77 => 2,
        else => switch (f.val) {
            .i32, .f32 => 4,
            .i64, .f64 => 8,
            .v128 => 16,
            else => unreachable,
        },
    };
}

fn fromData(o: *Obj, bytes: []const u8, off: u64, d: u64, n: u32) Error!void {
    const f = o.type.fields[0];
    const size = dataSize(f);
    const total = size * n;
    if (off > bytes.len or bytes.len - off < total) return error.OutOfBoundsMemory;
    const w = fieldSlots(f);
    for (0..n) |i| {
        const p = bytes[@intCast(off + i * size)..];
        const at: usize = @intCast((d + i) * w);
        switch (size) {
            1 => o.vals[at] = p[0],
            2 => o.vals[at] = std.mem.readInt(u16, p[0..2], .little),
            4 => o.vals[at] = std.mem.readInt(u32, p[0..4], .little),
            8 => o.vals[at] = std.mem.readInt(u64, p[0..8], .little),
            else => {
                o.vals[at] = std.mem.readInt(u64, p[0..8], .little);
                o.vals[at + 1] = std.mem.readInt(u64, p[8..16], .little);
            },
        }
    }
}

fn fromElem(o: *Obj, refs: []const u64, off: u64, d: u64, n: u32) Error!void {
    if (off > refs.len or refs.len - off < n) return error.OutOfBoundsTable;
    for (0..n) |i| o.vals[@intCast(d + i)] = refs[@intCast(off + i)];
}

/// Frees each object of the store.
pub fn deinit(s: *Store) void {
    for (s.objs.items) |o| s.gpa.free(o.vals);
    s.objs.deinit(s.gpa);
}
