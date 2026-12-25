//! The types of the wasm engine: the value types, the defined types
//! (function, struct, and array types) and their sub typing.
//!
//! A value type is a u32: a number type is its byte of the binary
//! format; a reference type has a bit, a bit for null, and its heap
//! type. The type section of WebAssembly 3.0 has rec groups: each type
//! of a group gets the canonical bytes of the whole group, where a type
//! of the same group is its place in the group and an earlier type is
//! the key of its own group: its bytes, or a hash of them when they are
//! long. Two types are the same when they have the
//! same bytes and the same place, in one module or in two
//! (iso-recursive equivalence). A sub type names one super type, which
//! must be open and match it field by field.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Allocator = std.mem.Allocator;
const mod = @import("module.zig");
const Reader = mod.Reader;
const Module = mod.Module;
const DecodeError = mod.DecodeError;
const max_params = mod.max_params;

/// A value type. A number type is its byte of the binary format. A
/// reference type has `ref_bit`, `null_bit` when it is nullable, and its
/// heap type in the low bits: the byte of an abstract heap type (0x70
/// func, 0x6f extern, ...), or `idx_bit` and the index of a type.
pub const ValType = enum(u32) {
    i32 = 0x7f,
    i64 = 0x7e,
    f32 = 0x7d,
    f64 = 0x7c,
    v128 = 0x7b,
    funcref = ref_bit | null_bit | 0x70,
    externref = ref_bit | null_bit | 0x6f,
    /// The reference of an exception (`exnref`), as `throw_ref` takes it.
    exnref = ref_bit | null_bit | 0x69,
    _,

    pub const ref_bit: u32 = 0x8000_0000;
    pub const null_bit: u32 = 0x4000_0000;
    pub const idx_bit: u32 = 0x2000_0000;
    pub const heap_mask: u32 = 0x3fff_ffff & ~null_bit;

    /// The abstract heap types.
    pub const func_heap: u32 = 0x70;
    pub const extern_heap: u32 = 0x6f;
    pub const nofunc_heap: u32 = 0x73;
    pub const noextern_heap: u32 = 0x72;
    pub const any_heap: u32 = 0x6e;
    pub const eq_heap: u32 = 0x6d;
    pub const i31_heap: u32 = 0x6c;
    pub const struct_heap: u32 = 0x6b;
    pub const array_heap: u32 = 0x6a;
    pub const none_heap: u32 = 0x71;
    pub const exn_heap: u32 = 0x69;
    pub const noexn_heap: u32 = 0x74;
    /// The continuations of the stack switching, and their bottom.
    pub const cont_heap: u32 = 0x68;
    pub const nocont_heap: u32 = 0x75;
    /// The heap type of a reference of unreachable code: below each
    /// heap type, and of no hierarchy.
    pub const bot_heap: u32 = 0x7f;

    /// True for the byte of an abstract heap type.
    pub fn isAbstract(b: u32) bool {
        return b >= 0x68 and b <= 0x75;
    }

    pub fn isRef(t: ValType) bool {
        return @backingInt(t) & ref_bit != 0;
    }

    pub fn nullable(t: ValType) bool {
        return @backingInt(t) & null_bit != 0;
    }

    /// The heap type of a reference type.
    pub fn heap(t: ValType) u32 {
        return @backingInt(t) & heap_mask;
    }

    pub fn ref(is_null: bool, h: u32) ValType {
        return @fromBackingInt(ref_bit | (if (is_null) null_bit else 0) | h);
    }

    /// The type index of a concrete reference type, or null.
    pub fn index(t: ValType) ?u32 {
        if (!t.isRef() or t.heap() & idx_bit == 0) return null;
        return t.heap() & ~idx_bit;
    }

    /// True when a local of this type has a default value: a number or a
    /// nullable reference.
    pub fn defaultable(t: ValType) bool {
        return !t.isRef() or t.nullable();
    }

    pub fn name(t: ValType) []const u8 {
        return switch (t) {
            .i32 => "i32",
            .i64 => "i64",
            .f32 => "f32",
            .f64 => "f64",
            .v128 => "v128",
            .funcref => "funcref",
            .externref => "externref",
            .exnref => "exnref",
            _ => if (t.isRef()) (if (t.heap() == extern_heap or t.heap() == noextern_heap) "externref" else "funcref") else "unknown",
        };
    }
};

/// The top of the hierarchy of a heap type: func, extern, exn, or any.
pub fn heapTop(types: []const FuncType, h: u32) u32 {
    if (h == ValType.bot_heap) return h;
    if (h & ValType.idx_bit != 0) {
        const x = h & ~ValType.idx_bit;
        if (x < types.len and types[x].kind == .cont) return ValType.cont_heap;
        if (x < types.len and types[x].kind != .func) return ValType.any_heap;
        return ValType.func_heap;
    }
    return switch (h) {
        ValType.func_heap, ValType.nofunc_heap => ValType.func_heap,
        ValType.extern_heap, ValType.noextern_heap => ValType.extern_heap,
        ValType.exn_heap, ValType.noexn_heap => ValType.exn_heap,
        ValType.cont_heap, ValType.nocont_heap => ValType.cont_heap,
        else => ValType.any_heap,
    };
}

/// True when heap type `a` is a sub type of heap type `b`. A concrete
/// type is below its declared super types, and below func, struct, or
/// array by its kind; struct, array, and i31 are below eq, which is
/// below any. none, nofunc, noextern, and noexn are the bottoms. Two
/// concrete types are the same when their rec groups are the same
/// (`FuncType.eql`).
pub fn heapSub(types: []const FuncType, a: u32, b: u32) bool {
    return heapSub2(types, a, types, b);
}

/// `heapSub` for heap types of two modules: `a` names a type of `ta`
/// and `b` a type of `tb`.
pub fn heapSub2(ta_: []const FuncType, a: u32, tb_: []const FuncType, b: u32) bool {
    const types = ta_;
    if (a == ValType.bot_heap) return true;
    if (a == b and (a & ValType.idx_bit == 0 or ta_.ptr == tb_.ptr)) return true;
    const ia = a & ValType.idx_bit != 0;
    const ib = b & ValType.idx_bit != 0;
    if (ia) {
        const xa = a & ~ValType.idx_bit;
        if (xa >= types.len) return false;
        const ta = &types[xa];
        if (ib) {
            const xb = b & ~ValType.idx_bit;
            if (xb >= tb_.len) return false;
            return ta.subOf(&tb_[xb]);
        }
        return switch (ta.kind) {
            .func => b == ValType.func_heap,
            .cont => b == ValType.cont_heap,
            .@"struct" => b == ValType.struct_heap or b == ValType.eq_heap or b == ValType.any_heap,
            .array => b == ValType.array_heap or b == ValType.eq_heap or b == ValType.any_heap,
        };
    }
    switch (a) {
        ValType.none_heap, ValType.nofunc_heap, ValType.noextern_heap, ValType.noexn_heap, ValType.nocont_heap => {
            return heapTop(tb_, b) == heapTop(types, a);
        },
        ValType.i31_heap, ValType.struct_heap, ValType.array_heap => return b == ValType.eq_heap or b == ValType.any_heap,
        ValType.eq_heap => return b == ValType.any_heap,
        else => return false,
    }
}

/// True when value type `a` matches value type `b`.
pub fn valSub(types: []const FuncType, a: ValType, b: ValType) bool {
    return valSub2(types, a, types, b);
}

/// `valSub` for value types of two modules.
pub fn valSub2(ta: []const FuncType, a: ValType, tb: []const FuncType, b: ValType) bool {
    if (a == b and (a.index() == null or ta.ptr == tb.ptr)) return true;
    if (!a.isRef() or !b.isRef()) return false;
    if (a.nullable() and !b.nullable()) return false;
    return heapSub2(ta, a.heap(), tb, b.heap());
}

/// A field of a struct or the element of an array: a value type, or
/// a packed type (`pack` 0x78 for i8, 0x77 for i16) that reads as i32.
pub const Field = struct {
    val: ValType,
    pack: u8 = 0,
    mutable: bool = false,

    /// The type of the field on the stack.
    pub fn unpacked(f: Field) ValType {
        return if (f.pack != 0) .i32 else f.val;
    }
};

pub const TypeKind = enum(u8) { func, @"struct", array, cont };

/// A defined type: a function type, or with the GC types a struct or an
/// array type. A type of a module has `key`, the canonical bytes of its
/// rec group, and `pos`, its place in the group: two types are the same
/// when both are the same (iso-recursive equivalence). `owner` is the
/// list of types of its module, where `super` is an index.
pub const FuncType = struct {
    params: []const ValType,
    results: []const ValType,
    kind: TypeKind = .func,
    fields: []const Field = &.{},
    super: ?u32 = null,
    final: bool = true,
    key: []const u8 = "",
    pos: u32 = 0,
    owner: []const FuncType = &.{},
    /// A continuation type: the index of its function type.
    cont_fn: u32 = 0,

    pub fn eql(x: FuncType, y: FuncType) bool {
        if (x.key.len != 0 and y.key.len != 0) {
            if (x.key.ptr == y.key.ptr and x.key.len == y.key.len) return x.pos == y.pos;
            return x.pos == y.pos and std.mem.eql(u8, x.key, y.key);
        }
        if (x.kind != .func or y.kind != .func or !x.final or !y.final or x.super != null or y.super != null) return false;
        return std.mem.eql(ValType, x.params, y.params) and std.mem.eql(ValType, x.results, y.results);
    }

    /// True when `x` is `y` or has `y` in its chain of super types.
    pub fn subOf(x: *const FuncType, y: *const FuncType) bool {
        var t = x;
        while (true) {
            if (t.eql(y.*)) return true;
            const sx = t.super orelse return false;
            if (sx >= t.owner.len) return false;
            t = &t.owner[sx];
        }
    }
};

/// Reads a rec group of the type section: 0x4e and a list of sub
/// types, or one sub type. A type of the group can name each type of
/// the group, also a later one. At the end each type gets the key of
/// the group, and its declared super type is checked.
pub fn readRecGroup(s: *Reader, a: Allocator, types: *std.ArrayList(FuncType), m: *Module) DecodeError!void {
    const gs: u32 = @intCast(types.items.len);
    var gl: u32 = 1;
    if (s.pos < s.bytes.len and s.bytes[s.pos] == 0x4e) {
        s.pos += 1;
        gl = try s.u32_();
        if (gl != 1) m.features.gc = true;
    }
    if (gl > 1_000_000) return s.fail("too many types");
    s.ntypes = gs + gl;
    for (0..gl) |_| {
        var t = try readSubType(s, a, m);
        const at = s.base + s.pos;
        if (t.super) |sx| if (sx >= types.items.len) {
            s.diag.* = .{ .msg = "unknown type", .offset = at };
            return error.Invalid;
        };
        t.pos = @intCast(types.items.len - gs);
        try types.append(a, t);
    }
    var key: std.ArrayList(u8) = .empty;
    try keyU32(a, &key, gl);
    for (types.items[gs..]) |t| try keyType(a, &key, types.items, gs, gl, t);
    // The earlier types get a new list only when it moved: a module of
    // many groups would set each type once for each group.
    const moved = gs > 0 and types.items[0].owner.ptr != types.items.ptr;
    for (types.items[if (moved) 0 else gs..]) |*t| t.owner = types.items;
    const short = try shortKey(a, key.items);
    for (types.items[gs..]) |*t| t.key = short;
    for (types.items[gs..]) |*t| if (t.kind == .cont and types.items[t.cont_fn].kind != .func) {
        s.diag.* = .{ .msg = "non-function type", .offset = s.base + s.pos };
        return error.Invalid;
    };
    for (types.items[gs..]) |*t| {
        const sx = t.super orelse continue;
        const sup = &types.items[sx];
        if (sup.final or !typeMatches(types.items, t, sup)) {
            s.diag.* = .{ .msg = "sub type", .offset = s.base + s.pos };
            return error.Invalid;
        }
    }
}

/// Reads a sub type: 0x50 (open) or 0x4f (final) with a list of at most
/// one super type, then a composite type; or a composite type alone,
/// which is final.
fn readSubType(s: *Reader, a: Allocator, m: *Module) DecodeError!FuncType {
    const b = s.bytes[s.pos..];
    var final = true;
    var super: ?u32 = null;
    if (b.len > 0 and (b[0] == 0x50 or b[0] == 0x4f)) {
        m.features.gc = true;
        final = b[0] == 0x4f;
        s.pos += 1;
        const n = try s.u32_();
        if (n > 1) {
            s.diag.* = .{ .msg = "multiple supertypes", .offset = s.base + s.pos };
            return error.Invalid;
        }
        if (n == 1) super = try s.u32_();
    }
    var t = try readCompType(s, a, m);
    t.final = final;
    t.super = super;
    return t;
}

fn readCompType(s: *Reader, a: Allocator, m: *Module) DecodeError!FuncType {
    switch (try s.byte()) {
        0x60 => {
            const np = try s.u32_();
            if (np > max_params) return s.fail("too many params");
            const ps = try a.alloc(ValType, np);
            for (ps) |*p| p.* = try s.valType();
            const nr = try s.u32_();
            if (nr > max_params) return s.fail("too many results");
            const rs = try a.alloc(ValType, nr);
            for (rs) |*p| p.* = try s.valType();
            if (nr > 1) m.features.multi_value = true;
            return .{ .params = ps, .results = rs };
        },
        0x5f => {
            m.features.gc = true;
            const n = try s.u32_();
            if (n > 10_000) return s.fail("too many fields");
            const fs = try a.alloc(Field, n);
            for (fs) |*f| f.* = try readField(s);
            return .{ .params = &.{}, .results = &.{}, .kind = .@"struct", .fields = fs };
        },
        0x5e => {
            m.features.gc = true;
            const fs = try a.alloc(Field, 1);
            fs[0] = try readField(s);
            return .{ .params = &.{}, .results = &.{}, .kind = .array, .fields = fs };
        },
        0x5d => {
            // A continuation type of the stack switching: a function
            // type index, which validation checks.
            m.features.stack_switching = true;
            const x = try s.u32_();
            if (x >= s.ntypes) {
                s.diag.* = .{ .msg = "unknown type", .offset = s.base + s.pos };
                return error.Invalid;
            }
            return .{ .params = &.{}, .results = &.{}, .kind = .cont, .cont_fn = x };
        },
        else => return s.fail("integer representation too long"),
    }
}

fn readField(s: *Reader) DecodeError!Field {
    var f: Field = .{ .val = .i32 };
    if (s.pos < s.bytes.len and (s.bytes[s.pos] == 0x78 or s.bytes[s.pos] == 0x77)) {
        f.pack = s.bytes[s.pos];
        s.pos += 1;
    } else f.val = try s.valType();
    f.mutable = switch (try s.byte()) {
        0 => false,
        1 => true,
        else => return s.fail("malformed mutability"),
    };
    return f;
}

/// True when type `t` matches its declared super type `sup`: the same
/// kind; for a function, wider params and narrower results; for a
/// struct, a prefix of the fields of `t`; each immutable field may be
/// narrower, each mutable field is the same.
fn typeMatches(types: []const FuncType, t: *const FuncType, sup: *const FuncType) bool {
    if (t.kind != sup.kind) return false;
    switch (t.kind) {
        .func => {
            if (t.params.len != sup.params.len or t.results.len != sup.results.len) return false;
            for (t.params, sup.params) |x, y| if (!valSub(types, y, x)) return false;
            for (t.results, sup.results) |x, y| if (!valSub(types, x, y)) return false;
            return true;
        },
        .cont => return heapSub(types, ValType.idx_bit | t.cont_fn, ValType.idx_bit | sup.cont_fn),
        .@"struct", .array => {
            if (t.fields.len < sup.fields.len) return false;
            for (t.fields[0..sup.fields.len], sup.fields) |x, y| if (!fieldMatches(types, x, y)) return false;
            return true;
        },
    }
}

fn fieldMatches(types: []const FuncType, x: Field, y: Field) bool {
    if (x.mutable != y.mutable or x.pack != y.pack) return false;
    if (x.pack != 0) return true;
    if (x.mutable) return valSub(types, x.val, y.val) and valSub(types, y.val, x.val);
    return valSub(types, x.val, y.val);
}

/// The key of a rec group from its canonical bytes: the bytes, or their
/// SHA-256 when they are longer than that. A type that names an earlier
/// type has the key of its group in its own bytes, so each key is short.
fn shortKey(a: Allocator, bytes: []const u8) Allocator.Error![]const u8 {
    const Sha = std.crypto.hash.sha2.Sha256;
    // The bytes start with the count of the types, which is 1,000,000 at
    // most, so no key of bytes starts as a hash does.
    const mark = [4]u8{ 0xff, 0xff, 0xff, 0xff };
    if (bytes.len <= mark.len + Sha.digest_length) return bytes;
    const out = try a.alloc(u8, mark.len + Sha.digest_length);
    out[0..mark.len].* = mark;
    Sha.hash(bytes, out[mark.len..][0..Sha.digest_length], .{});
    return out;
}

fn keyU32(a: Allocator, out: *std.ArrayList(u8), v: u32) Allocator.Error!void {
    var b: [4]u8 = undefined;
    std.mem.writeInt(u32, &b, v, .little);
    try out.appendSlice(a, &b);
}

fn keyHeap(a: Allocator, out: *std.ArrayList(u8), types: []const FuncType, gs: u32, gl: u32, h: u32) Allocator.Error!void {
    if (h & ValType.idx_bit == 0) return out.append(a, @truncate(h));
    const x = h & ~ValType.idx_bit;
    if (x >= gs and x < gs + gl) {
        try out.append(a, 'L');
        try keyU32(a, out, x - gs);
    } else {
        try out.append(a, 'X');
        try keyU32(a, out, @intCast(types[x].key.len));
        try out.appendSlice(a, types[x].key);
        try keyU32(a, out, types[x].pos);
    }
}

fn keyVal(a: Allocator, out: *std.ArrayList(u8), types: []const FuncType, gs: u32, gl: u32, t: ValType) Allocator.Error!void {
    if (!t.isRef()) return out.append(a, @truncate(@backingInt(t)));
    try out.append(a, if (t.nullable()) 'n' else 'r');
    try keyHeap(a, out, types, gs, gl, t.heap());
}

/// Appends the canonical bytes of a type of a rec group: a reference to
/// a type of the same group is its place in the group, and a reference
/// to an earlier type is the key of its group and its place.
fn keyType(a: Allocator, out: *std.ArrayList(u8), types: []const FuncType, gs: u32, gl: u32, t: FuncType) Allocator.Error!void {
    try out.append(a, if (t.final) 'F' else 'O');
    if (t.super) |sx| {
        try out.append(a, 'S');
        try keyHeap(a, out, types, gs, gl, ValType.idx_bit | sx);
    } else try out.append(a, 'N');
    try out.append(a, @backingInt(t.kind));
    switch (t.kind) {
        .cont => try keyHeap(a, out, types, gs, gl, ValType.idx_bit | t.cont_fn),
        .func => {
            try keyU32(a, out, @intCast(t.params.len));
            for (t.params) |v| try keyVal(a, out, types, gs, gl, v);
            try keyU32(a, out, @intCast(t.results.len));
            for (t.results) |v| try keyVal(a, out, types, gs, gl, v);
        },
        .@"struct", .array => {
            try keyU32(a, out, @intCast(t.fields.len));
            for (t.fields) |f| {
                try out.append(a, f.pack);
                try out.append(a, @intFromBool(f.mutable));
                try keyVal(a, out, types, gs, gl, f.val);
            }
        },
    }
}
