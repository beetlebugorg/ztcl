//! The decoder and the validator of the WebAssembly binary format.
//!
//! `decode` reads the sections of a module in the order of the
//! specification (core 2.0 with the bulk memory, sign extension,
//! multi-value, reference type, and extended constant features, and
//! the exception handling of 3.0). It
//! checks each LEB128 number, each name, and each section size. The
//! code of each function goes through the validation algorithm of the
//! appendix of the specification: a stack of operand types and a stack
//! of control frames. The same pass writes the internal code of the
//! function for `exec.zig`.
//!
//! The internal code is an array of `Ins`. A numeric instruction keeps
//! its opcode (an opcode after the prefix 0xFC is 0x100 plus the second
//! opcode). `block`, `loop`, and `end` give no instruction. A branch
//! has the index of its target instruction and the height of the target
//! label, so the interpreter moves the values of the branch with no
//! search. The height of a frame counts the locals first: a slot index
//! is the index of a local or of an operand, from the start of the frame.
//! A `loop` gives a `tick` instruction: each pass of a loop and each call
//! uses one compute unit. A `try_table` gives no instruction either: it
//! gives a handler, the range of pcs of its body and its catch clauses,
//! whose targets are branch targets.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Allocator = std.mem.Allocator;
const types_mod = @import("types.zig");
pub const ValType = types_mod.ValType;
pub const Field = types_mod.Field;
pub const TypeKind = types_mod.TypeKind;
pub const FuncType = types_mod.FuncType;
pub const heapTop = types_mod.heapTop;
pub const heapSub = types_mod.heapSub;
pub const heapSub2 = types_mod.heapSub2;
pub const valSub = types_mod.valSub;
pub const valSub2 = types_mod.valSub2;
const readRecGroup = types_mod.readRecGroup;
const compileFb = @import("gc_compile.zig").compileFb;

/// The type of an operand during validation: a value type or 0 for the
/// unknown type of unreachable code.
const Unknown: u32 = 0;
/// The second slot of a v128 on the stack of the validator: a v128 takes
/// two slots of 64 bits, so the heights count slots.
const Hi: u32 = 1;

/// The slots of a list of types: two for a v128, one for each other type.
pub fn slots(ts: []const ValType) u32 {
    var n: u32 = 0;
    for (ts) |t| n += if (t == .v128) 2 else 1;
    return n;
}

/// The limits of a table or a memory. `is64` marks a memory of
/// memory64, with i64 addresses. `page_log2` is the log2 of the size of
/// a page of a memory: 16, or 0 for the custom page size of 1 byte.
pub const Limits = struct { min: u64, max: ?u64, is64: bool = false, page_log2: u6 = 16 };
/// A table type. `init`, when set, gives the value of each element at
/// the start: a table of a type with no null needs it.
pub const TableType = struct { elem: ValType, limits: Limits, init: ?ConstExpr = null };
pub const GlobalType = struct { val: ValType, mutable: bool };

pub const ExternKind = enum(u8) { func = 0, table = 1, mem = 2, global = 3, tag = 4 };

pub const ImportDesc = union(ExternKind) {
    func: u32,
    table: TableType,
    mem: Limits,
    global: GlobalType,
    /// The type index of the tag.
    tag: u32,
};

pub const Import = struct { module: []const u8, name: []const u8, desc: ImportDesc };
pub const Export = struct { name: []const u8, kind: ExternKind, index: u32 };

/// A constant expression: its bytes up to and with the final `end`,
/// or the reference of a function index in an element segment.
pub const ConstExpr = union(enum) {
    code: []const u8,
    func: u32,
};

pub const Global = struct { type: GlobalType, init: ConstExpr };

pub const ElemMode = union(enum) {
    passive,
    declarative,
    active: struct { table: u32, offset: ConstExpr },
};

pub const Elem = struct { type: ValType, mode: ElemMode, init: []const ConstExpr };

pub const DataMode = union(enum) {
    passive,
    active: struct { mem: u32, offset: ConstExpr },
};

pub const Data = struct { mode: DataMode, bytes: []const u8 };

/// One instruction of the internal code.
pub const Ins = struct {
    op: u16,
    a: u32 = 0,
    b: u64 = 0,
};

/// The target of an entry of `br_table` or of a catch clause.
pub const Target = struct { pc: u32, arity: u32, height: u32 };

/// The kinds of the catch clauses of `try_table`, as the binary format
/// numbers them.
pub const CatchKind = enum(u8) { catch_ = 0, catch_ref = 1, catch_all = 2, catch_all_ref = 3 };

/// A catch clause: its kind, its tag index (for `catch_` and
/// `catch_ref`), and its target in `Func.targets`.
pub const Catch = struct { kind: CatchKind, tag: u32, target: u32 };

/// The handler of one `try_table`: the pcs of its body, from `start` up
/// to `end`, and its clauses `catches[first .. first + n]`. The handlers
/// of a function are in the order of their `try_table`, so the last one
/// whose body has a pc is the innermost one.
pub const Handler = struct { start: u32, end: u32, first: u32, n: u32 };

pub const Func = struct {
    type: u32,
    /// The count of the params and the declared locals.
    nlocals: u32 = 0,
    nparams: u32 = 0,
    nresults: u32 = 0,
    /// The most slots of a frame: the locals and the operands.
    max_height: u32 = 0,
    code: []Ins = &.{},
    targets: []Target = &.{},
    /// The height of the frame before each instruction of `code`, for the
    /// JIT: the slot of the top operand is `heights[i] - 1`.
    heights: []u32 = &.{},
    handlers: []Handler = &.{},
    catches: []Catch = &.{},
};

/// The internal opcodes after the opcodes of WebAssembly.
pub const op = struct {
    pub const br: u16 = 0x200;
    pub const br_if: u16 = 0x201;
    pub const br_table: u16 = 0x202;
    /// Jumps to `a` when the popped i32 is zero (the `if` instruction).
    pub const jz: u16 = 0x203;
    pub const jmp: u16 = 0x204;
    pub const ret: u16 = 0x205;
    pub const tick: u16 = 0x206;
    /// br_on_null: branches with the ref popped when it is null.
    pub const br_null: u16 = 0x207;
    /// br_on_non_null: branches with the ref when it is not null, else
    /// pops it.
    pub const br_non_null: u16 = 0x208;
    pub const fc: u16 = 0x100;
    /// The SIMD instructions: 0x300 plus the opcode after 0xFD.
    pub const fd: u16 = 0x300;
    /// The GC instructions: 0x500 plus the opcode after 0xFB.
    pub const fb: u16 = 0x500;
};

pub const Module = struct {
    arena: std.heap.ArenaAllocator,
    types: []const FuncType = &.{},
    imports: []const Import = &.{},
    /// The type index of each function, imports first.
    func_types: []const u32 = &.{},
    /// The defined functions, after the imported ones.
    funcs: []Func = &.{},
    tables: []const TableType = &.{},
    mems: []const Limits = &.{},
    globals: []const GlobalType = &.{},
    /// The type index of each tag, imports first.
    tags: []const u32 = &.{},
    /// The init expression of each defined global.
    global_inits: []const ConstExpr = &.{},
    exports: []const Export = &.{},
    start: ?u32 = null,
    elems: []const Elem = &.{},
    datas: []const Data = &.{},
    import_funcs: u32 = 0,
    import_tables: u32 = 0,
    import_mems: u32 = 0,
    import_globals: u32 = 0,
    import_tags: u32 = 0,
    /// The features that the code uses, for `ztcl::wasm info`.
    features: Features = .{},
    /// The 16 bytes of each `v128.const` and `i8x16.shuffle`, by the
    /// index in `a` of the instruction.
    v128s: []const u128 = &.{},
    /// The machine code of `jit.zig`, after the first call, or null.
    jit: ?*anyopaque = null,
    /// True when the JIT could not compile the module.
    jit_failed: bool = false,

    /// Frees the module and its arena.
    pub fn deinit(m: *Module) void {
        const gpa = m.arena.child_allocator;
        if (m.jit) |c| @import("jit.zig").freeCode(gpa, @ptrCast(@alignCast(c)));
        m.arena.deinit();
        gpa.destroy(m);
    }

    pub fn funcType(m: *const Module, idx: u32) FuncType {
        return m.types[m.func_types[idx]];
    }

    pub fn findExport(m: *const Module, name: []const u8) ?Export {
        for (m.exports) |e| if (std.mem.eql(u8, e.name, name)) return e;
        return null;
    }
};

pub const Features = struct {
    bulk_memory: bool = false,
    sign_ext: bool = false,
    multi_value: bool = false,
    reference_types: bool = false,
    sat_trunc: bool = false,
    extended_const: bool = false,
    exceptions: bool = false,
    tail_call: bool = false,
    wide_arithmetic: bool = false,
    /// A v128 in a type, a local, a global, or an instruction.
    simd: bool = false,
    relaxed_simd: bool = false,
    multi_memory: bool = false,
    memory64: bool = false,
    custom_page_sizes: bool = false,
    /// call_ref, return_call_ref, ref.as_non_null, br_on_null, or
    /// br_on_non_null of the typed function references.
    typed_refs: bool = false,
    gc: bool = false,
};

pub const DecodeError = error{ Malformed, Invalid, OutOfMemory };

/// The text of the last error and the offset in the bytes.
pub const Diag = struct {
    msg: []const u8 = "",
    offset: usize = 0,
};

/// The limits of the engine, below the limits of the specification.
pub const max_funcs = 1_000_000;
pub const max_locals = 50_000;
pub const max_pages = 65536;
/// The most pages of a memory of memory64: 2^48, the 2^64 bytes of its
/// addresses.
pub const max_pages64: u64 = 1 << 48;
pub const max_table = 10_000_000;
pub const max_params = 1000;

pub const Reader = struct {
    bytes: []const u8,
    pos: usize = 0,
    diag: *Diag,
    base: usize = 0,
    /// The count of the types: a concrete heap type must be below it.
    ntypes: u32 = std.math.maxInt(u32),

    pub fn fail(r: *Reader, msg: []const u8) DecodeError {
        r.diag.* = .{ .msg = msg, .offset = r.base + r.pos };
        return error.Malformed;
    }

    fn eof(r: *const Reader) bool {
        return r.pos >= r.bytes.len;
    }

    pub fn byte(r: *Reader) DecodeError!u8 {
        if (r.pos >= r.bytes.len) return r.fail("unexpected end");
        const b = r.bytes[r.pos];
        r.pos += 1;
        return b;
    }

    fn take(r: *Reader, n: usize) DecodeError![]const u8 {
        if (n > r.bytes.len - r.pos) return r.fail("unexpected end");
        const s = r.bytes[r.pos .. r.pos + n];
        r.pos += n;
        return s;
    }

    fn unsigned(r: *Reader, comptime bits: u7) DecodeError!u64 {
        const max_bytes = (bits + 6) / 7;
        var result: u64 = 0;
        var i: u7 = 0;
        while (i < max_bytes) : (i += 1) {
            const b = try r.byte();
            const shift: u6 = @intCast(@as(u32, i) * 7);
            if (i == max_bytes - 1) {
                const used = bits - @as(u7, i) * 7;
                if (b & 0x80 != 0) return r.fail("integer representation too long");
                if (used < 7 and (b >> @intCast(used)) != 0) return r.fail("integer too large");
            }
            result |= @as(u64, b & 0x7f) << shift;
            if (b & 0x80 == 0) return result;
        }
        unreachable;
    }

    fn signed(r: *Reader, comptime bits: u7) DecodeError!i64 {
        const max_bytes = (bits + 6) / 7;
        var result: u64 = 0;
        var i: u7 = 0;
        while (i < max_bytes) : (i += 1) {
            const b = try r.byte();
            const shift: u7 = i * 7;
            if (i == max_bytes - 1) {
                if (b & 0x80 != 0) return r.fail("integer representation too long");
                const used = bits - shift;
                if (used < 7) {
                    // The unused bits must repeat the sign bit.
                    const sign = (b >> @intCast(used - 1)) & 1;
                    const rest = b >> @intCast(used);
                    const want: u8 = if (sign == 1) @as(u8, 0x7f) >> @intCast(used) else 0;
                    if (rest != want) return r.fail("integer too large");
                }
            }
            if (shift < 64) result |= @as(u64, b & 0x7f) << @intCast(shift);
            if (b & 0x80 == 0) {
                const total = shift + 7;
                if (total < 64 and b & 0x40 != 0) result |= ~@as(u64, 0) << @intCast(total);
                return @bitCast(result);
            }
        }
        unreachable;
    }

    pub fn u32_(r: *Reader) DecodeError!u32 {
        return @intCast(try r.unsigned(32));
    }

    fn name(r: *Reader) DecodeError![]const u8 {
        const n = try r.u32_();
        const s = try r.take(n);
        if (!std.unicode.utf8ValidateSlice(s)) return r.fail("malformed UTF-8 encoding");
        return s;
    }

    pub fn valType(r: *Reader) DecodeError!ValType {
        const b = try r.byte();
        return switch (b) {
            0x7f, 0x7e, 0x7d, 0x7c, 0x7b => @fromBackingInt(b),
            0x63, 0x64, 0x69...0x74 => r.refRest(b),
            else => r.fail("malformed value type"),
        };
    }

    fn refType(r: *Reader) DecodeError!ValType {
        const b = try r.byte();
        return switch (b) {
            0x63, 0x64, 0x69...0x74 => r.refRest(b),
            else => r.fail("malformed reference type"),
        };
    }

    /// The rest of a reference type after its first byte `b`: a short
    /// form (funcref, externref, nullfuncref, nullexternref), or 0x64
    /// (ref ht) or 0x63 (ref null ht) and a heap type.
    fn refRest(r: *Reader, b: u8) DecodeError!ValType {
        if (b != 0x63 and b != 0x64) return ValType.ref(true, b);
        return ValType.ref(b == 0x63, try r.heapType());
    }

    /// A heap type: an abstract one as a negative s33, or a type index.
    pub fn heapType(r: *Reader) DecodeError!u32 {
        const at = r.pos;
        const v = try r.signed(33);
        if (v < 0) {
            const code: u32 = @intCast(v + 0x80);
            return switch (code) {
                0x69...0x74 => code,
                else => {
                    r.pos = at;
                    return r.fail("malformed heap type");
                },
            };
        }
        if (v >= r.ntypes) {
            r.diag.* = .{ .msg = "unknown type", .offset = r.base + at };
            return error.Invalid;
        }
        return ValType.idx_bit | @as(u32, @intCast(v));
    }

    fn limits(r: *Reader, comptime bits: u7) DecodeError!Limits {
        const flag = try r.byte();
        return switch (flag) {
            0 => .{ .min = try r.unsigned(bits), .max = null },
            1 => .{ .min = try r.unsigned(bits), .max = try r.unsigned(bits) },
            else => r.fail("integer too large"),
        };
    }
};

pub const Ctx = struct {
    a: Allocator,
    m: *Module,
    diag: *Diag,
    /// The functions that `ref.func` can name.
    refs: std.DynamicBitSetUnmanaged = .{},
    data_count: ?u32 = null,
    v128s: std.ArrayList(u128) = .empty,

    fn invalid(c: *Ctx, offset: usize, msg: []const u8) DecodeError {
        c.diag.* = .{ .msg = msg, .offset = offset };
        return error.Invalid;
    }

    fn funcCount(c: *const Ctx) usize {
        return c.m.func_types.len;
    }

    /// The type of `ref.func f`: a reference to the type of `f`, not
    /// null.
    fn funcRef(c: *const Ctx, f: u32) ValType {
        const ti = c.m.func_types[f];
        if (ti >= c.m.types.len) return ValType.ref(false, ValType.func_heap);
        return ValType.ref(false, ValType.idx_bit | ti);
    }

    fn markRef(c: *Ctx, idx: u32, count: usize) DecodeError!void {
        if (c.refs.bit_length < count) try c.refs.resize(c.a, count, false);
        c.refs.set(idx);
    }
};

/// Decodes and validates a module. The module has its own arena, and its
/// slices stay valid until `deinit`. The bytes are copied.
pub fn decode(gpa: Allocator, input: []const u8, diag: *Diag) DecodeError!*Module {
    const m = try gpa.create(Module);
    m.* = .{ .arena = std.heap.ArenaAllocator.init(gpa) };
    errdefer {
        m.arena.deinit();
        gpa.destroy(m);
    }
    const a = m.arena.allocator();
    const bytes = try a.dupe(u8, input);
    var r: Reader = .{ .bytes = bytes, .diag = diag };
    var c: Ctx = .{ .a = a, .m = m, .diag = diag };
    if (bytes.len < 4 or !std.mem.eql(u8, bytes[0..4], "\x00asm")) return r.fail("magic header not detected");
    r.pos = 4;
    if (bytes.len < 8) return r.fail("unexpected end");
    if (!std.mem.eql(u8, bytes[4..8], "\x01\x00\x00\x00")) return r.fail("unknown binary version");
    r.pos = 8;

    var func_decls: []const u32 = &.{};
    var last_rank: u8 = 0;
    // The offset of a function of an unknown type: invalid, and reported
    // after the decode of the sections that come before its first use.
    var bad_type: ?usize = null;
    var saw_code = false;
    var types: std.ArrayList(FuncType) = .empty;
    var imports: std.ArrayList(Import) = .empty;
    var ftypes: std.ArrayList(u32) = .empty;
    var tables: std.ArrayList(TableType) = .empty;
    var mems: std.ArrayList(Limits) = .empty;
    var globals: std.ArrayList(GlobalType) = .empty;
    var tags: std.ArrayList(u32) = .empty;

    while (!r.eof()) {
        const id = try r.byte();
        const size = try r.u32_();
        const start = r.pos;
        if (size > bytes.len - start) return r.fail("section size mismatch: unexpected end");
        var s: Reader = .{ .bytes = bytes[start .. start + size], .diag = diag, .base = start, .ntypes = @intCast(types.items.len) };
        if (id != 0) {
            // The tag section (13) comes after the memories.
            const rank: u8 = switch (id) {
                1...5 => id * 2,
                13 => 11,
                6...9 => id * 2,
                12 => 20,
                10 => 22,
                11 => 24,
                else => return r.fail("malformed section id"),
            };
            if (rank <= last_rank) return r.fail("unexpected content after last section");
            last_rank = rank;
        }
        switch (id) {
            0 => {
                _ = try s.name();
                s.pos = s.bytes.len;
            },
            1 => {
                const n = try s.u32_();
                for (0..n) |_| try readRecGroup(&s, a, &types, m);
                for (types.items) |*t| t.owner = types.items;
                s.ntypes = @intCast(types.items.len);
                m.types = types.items;
            },
            2 => {
                const n = try s.u32_();
                for (0..n) |_| {
                    const mod = try s.name();
                    const nm = try s.name();
                    const kind = try s.byte();
                    const desc: ImportDesc = switch (kind) {
                        0 => blk: {
                            const t = try s.u32_();
                            if (t >= m.types.len) return c.invalid(start + s.pos, "unknown type");
                            try ftypes.append(a, t);
                            m.import_funcs += 1;
                            break :blk .{ .func = t };
                        },
                        1 => blk: {
                            const t = try tableType(&s);
                            try tables.append(a, t);
                            m.import_tables += 1;
                            break :blk .{ .table = t };
                        },
                        2 => blk: {
                            const l = try memType(&s, &c);
                            try mems.append(a, l);
                            m.import_mems += 1;
                            break :blk .{ .mem = l };
                        },
                        3 => blk: {
                            const g = try globalType(&s);
                            try globals.append(a, g);
                            m.import_globals += 1;
                            break :blk .{ .global = g };
                        },
                        4 => blk: {
                            const t = try tagType(&s, &c);
                            try tags.append(a, t);
                            m.import_tags += 1;
                            break :blk .{ .tag = t };
                        },
                        else => return s.fail("malformed import kind"),
                    };
                    try imports.append(a, .{ .module = mod, .name = nm, .desc = desc });
                }
                m.imports = imports.items;
            },
            3 => {
                const n = try s.u32_();
                if (n > max_funcs) return s.fail("too many functions");
                const d = try a.alloc(u32, n);
                for (d) |*t| {
                    t.* = try s.u32_();
                    // A malformed later section is the error before this one.
                    if (t.* >= m.types.len and bad_type == null) bad_type = start + s.pos;
                }
                func_decls = d;
                try ftypes.appendSlice(a, d);
            },
            4 => {
                const n = try s.u32_();
                m.globals = globals.items;
                m.func_types = ftypes.items;
                for (0..n) |_| {
                    // 0x40 0x00: a table type and its init expression.
                    if (s.pos < s.bytes.len and s.bytes[s.pos] == 0x40) {
                        s.pos += 1;
                        if (try s.byte() != 0) return s.fail("malformed table type");
                        var t = try tableType(&s);
                        t.init = try constExpr(&s, &c, t.elem, @intCast(globals.items.len));
                        try tables.append(a, t);
                    } else {
                        const t = try tableType(&s);
                        if (!t.elem.defaultable()) return c.invalid(start + s.pos, "type mismatch");
                        try tables.append(a, t);
                    }
                }
            },
            5 => {
                const n = try s.u32_();
                for (0..n) |_| try mems.append(a, try memType(&s, &c));
            },
            13 => {
                const n = try s.u32_();
                for (0..n) |_| try tags.append(a, try tagType(&s, &c));
                m.tags = tags.items;
            },
            6 => {
                m.tables = tables.items;
                m.mems = mems.items;
                m.func_types = ftypes.items;
                const n = try s.u32_();
                const inits = try a.alloc(ConstExpr, n);
                for (inits) |*e| {
                    const g = try globalType(&s);
                    m.globals = globals.items;
                    e.* = try constExpr(&s, &c, g.val, @intCast(globals.items.len));
                    try globals.append(a, g);
                }
                m.global_inits = inits;
            },
            7 => {
                m.tables = tables.items;
                m.mems = mems.items;
                m.globals = globals.items;
                m.func_types = ftypes.items;
                const n = try s.u32_();
                const ex = try a.alloc(Export, n);
                for (ex, 0..) |*e, i| {
                    const nm = try s.name();
                    const kind = try s.byte();
                    if (kind > 4) return s.fail("malformed export kind");
                    const idx = try s.u32_();
                    const count: usize = switch (kind) {
                        0 => ftypes.items.len,
                        1 => tables.items.len,
                        2 => mems.items.len,
                        3 => globals.items.len,
                        else => tags.items.len,
                    };
                    if (idx >= count) return c.invalid(start + s.pos, switch (kind) {
                        0 => "unknown function",
                        1 => "unknown table",
                        2 => "unknown memory",
                        3 => "unknown global",
                        else => "unknown tag",
                    });
                    for (ex[0..i]) |prev| if (std.mem.eql(u8, prev.name, nm)) return c.invalid(start + s.pos, "duplicate export name");
                    e.* = .{ .name = nm, .kind = @fromBackingInt(@intCast(kind)), .index = idx };
                    if (kind == 0) try c.markRef(idx, ftypes.items.len);
                }
                m.exports = ex;
            },
            8 => {
                const idx = try s.u32_();
                if (idx >= ftypes.items.len) return c.invalid(start + s.pos, "unknown function");
                // A function of an unknown type is reported at the end.
                const ti = ftypes.items[idx];
                const t = if (ti < m.types.len) m.types[ti] else FuncType{ .params = &.{}, .results = &.{} };
                if (t.params.len != 0 or t.results.len != 0) return c.invalid(start + s.pos, "start function");
                m.start = idx;
            },
            9 => {
                m.tables = tables.items;
                m.mems = mems.items;
                m.globals = globals.items;
                m.func_types = ftypes.items;
                m.elems = try elemSection(&s, &c);
            },
            12 => {
                c.data_count = try s.u32_();
            },
            10 => {
                if (bad_type) |at| return c.invalid(at, "unknown type");
                saw_code = true;
                m.tags = tags.items;
                m.tables = tables.items;
                m.mems = mems.items;
                m.globals = globals.items;
                m.func_types = ftypes.items;
                const n = try s.u32_();
                if (n != func_decls.len) return s.fail("function and code section have inconsistent lengths");
                const funcs = try a.alloc(Func, n);
                for (funcs, 0..) |*f, i| {
                    const body_size = try s.u32_();
                    const body_start = s.pos;
                    if (body_size > s.bytes.len - body_start) return s.fail("unexpected end");
                    var b: Reader = .{ .bytes = s.bytes[body_start .. body_start + body_size], .diag = diag, .base = s.base + body_start, .ntypes = s.ntypes };
                    f.* = .{ .type = func_decls[i] };
                    try compileBody(&b, &c, f);
                    s.pos = body_start + body_size;
                }
                m.funcs = funcs;
            },
            11 => {
                m.mems = mems.items;
                m.globals = globals.items;
                m.func_types = ftypes.items;
                const n = try s.u32_();
                if (c.data_count) |dc| if (dc != n) return s.fail("data count and data section have inconsistent lengths");
                const ds = try a.alloc(Data, n);
                for (ds) |*d| {
                    const flag = try s.u32_();
                    switch (flag) {
                        0, 2 => {
                            const mem: u32 = if (flag == 2) try s.u32_() else 0;
                            if (mem >= mems.items.len) return c.invalid(start + s.pos, "unknown memory");
                            const off = try constExpr(&s, &c, if (mems.items[mem].is64) .i64 else .i32, @intCast(globals.items.len));
                            const len = try s.u32_();
                            d.* = .{ .mode = .{ .active = .{ .mem = mem, .offset = off } }, .bytes = try s.take(len) };
                        },
                        1 => {
                            const len = try s.u32_();
                            d.* = .{ .mode = .passive, .bytes = try s.take(len) };
                        },
                        else => return s.fail("malformed data segment kind"),
                    }
                }
                m.datas = ds;
            },
            else => unreachable,
        }
        if (s.pos != s.bytes.len) return s.fail("section size mismatch");
        r.pos = start + size;
    }
    if (func_decls.len != 0 and !saw_code) return r.fail("function and code section have inconsistent lengths");
    if (c.data_count) |dc| if (dc != 0 and m.datas.len == 0) return r.fail("data count and data section have inconsistent lengths");
    if (bad_type) |at| return c.invalid(at, "unknown type");
    m.types = types.items;
    m.imports = imports.items;
    m.func_types = ftypes.items;
    m.tables = tables.items;
    m.mems = mems.items;
    m.globals = globals.items;
    m.tags = tags.items;
    m.v128s = c.v128s.items;
    if (mems.items.len > 1) m.features.multi_memory = true;
    return m;
}

fn tableType(s: *Reader) DecodeError!TableType {
    const t = try s.refType();
    const l = try s.limits(32);
    if (l.max) |mx| if (mx < l.min) {
        s.diag.* = .{ .msg = "size minimum must not be greater than maximum", .offset = s.base + s.pos };
        return error.Invalid;
    };
    return .{ .elem = t, .limits = l };
}

fn memType(s: *Reader, c: *Ctx) DecodeError!Limits {
    const flag = try s.byte();
    // Bit 0: a maximum. Bit 2: memory64. Bit 3: a custom page size
    // after the limits. Bit 1 (shared) is of threads.
    if (flag & ~@as(u8, 0xd) != 0) return s.fail("integer too large");
    const is64 = flag & 4 != 0;
    if (is64) c.m.features.memory64 = true;
    // With a custom page size the limits of an i32 memory can pass 2^32
    // pages (of 1 byte), which validation, not decoding, refuses.
    const wide = is64 or flag & 8 != 0;
    const min = if (wide) try s.unsigned(64) else try s.unsigned(32);
    const max: ?u64 = if (flag & 1 != 0) (if (wide) try s.unsigned(64) else try s.unsigned(32)) else null;
    var log2: u6 = 16;
    if (flag & 8 != 0) {
        const at = s.base + s.pos;
        const n = try s.u32_();
        if (n >= 64) return s.fail("invalid custom page size");
        if (n != 0 and n != 16) return c.invalid(at, "invalid custom page size");
        log2 = @intCast(n);
        c.m.features.custom_page_sizes = true;
    }
    // The most pages: 65536 of 64 KiB or 2^32 - 1 of 1 byte for an i32
    // memory, 2^48 or 2^64 - 1 for memory64.
    const most: u64 = if (is64) (if (log2 == 0) std.math.maxInt(u64) else max_pages64) else if (log2 == 0) std.math.maxInt(u32) else max_pages;
    const msg = if (is64) "memory size must be at most 2^48 pages" else if (log2 == 0) "memory size must be at most 2^32 - 1 bytes" else "memory size must be at most 65536 pages (4GiB)";
    if (min > most) return c.invalid(s.base + s.pos, msg);
    if (max) |mx| {
        if (mx > most) return c.invalid(s.base + s.pos, msg);
        if (mx < min) return c.invalid(s.base + s.pos, "size minimum must not be greater than maximum");
    }
    return .{ .min = min, .max = max, .is64 = is64, .page_log2 = log2 };
}

/// A tag type: the attribute 0 and the index of a function type with no
/// results.
fn tagType(s: *Reader, c: *Ctx) DecodeError!u32 {
    if (try s.byte() != 0) return s.fail("malformed tag attribute");
    const t = try s.u32_();
    if (t >= c.m.types.len) return c.invalid(s.base + s.pos, "unknown type");
    if (c.m.types[t].results.len != 0) return c.invalid(s.base + s.pos, "non-empty tag result type");
    c.m.features.exceptions = true;
    return t;
}

fn globalType(s: *Reader) DecodeError!GlobalType {
    const t = try s.valType();
    const mut = try s.byte();
    if (mut > 1) return s.fail("malformed mutability");
    return .{ .val = t, .mutable = mut == 1 };
}

/// Reads and checks a constant expression of type `want`. `nglobals` is
/// the count of globals that it can read.
fn constExpr(s: *Reader, c: *Ctx, want: ValType, nglobals: u32) DecodeError!ConstExpr {
    const begin = s.pos;
    var stack: [64]u32 = undefined;
    var n: usize = 0;
    while (true) {
        const at = s.base + s.pos;
        const b = try s.byte();
        switch (b) {
            0x0b => break,
            0x41 => {
                _ = try s.signed(32);
                if (n == stack.len) return c.invalid(at, "constant expression too deep");
                stack[n] = @backingInt(ValType.i32);
                n += 1;
            },
            0x42 => {
                _ = try s.signed(64);
                if (n == stack.len) return c.invalid(at, "constant expression too deep");
                stack[n] = @backingInt(ValType.i64);
                n += 1;
            },
            0x43, 0x44 => {
                _ = try s.take(if (b == 0x43) 4 else 8);
                if (n == stack.len) return c.invalid(at, "constant expression too deep");
                stack[n] = @backingInt(if (b == 0x43) ValType.f32 else ValType.f64);
                n += 1;
            },
            0xfd => {
                if (try s.u32_() != 12) return c.invalid(at, "constant expression required");
                _ = try s.take(16);
                if (n == stack.len) return c.invalid(at, "constant expression too deep");
                stack[n] = @backingInt(ValType.v128);
                n += 1;
                c.m.features.simd = true;
            },
            0xd0 => {
                const h = try s.heapType();
                if (n == stack.len) return c.invalid(at, "constant expression too deep");
                stack[n] = @backingInt(ValType.ref(true, h));
                n += 1;
            },
            0xd2 => {
                const f = try s.u32_();
                if (f >= c.funcCount()) return c.invalid(at, "unknown function");
                try c.markRef(f, c.funcCount());
                if (n == stack.len) return c.invalid(at, "constant expression too deep");
                stack[n] = @backingInt(c.funcRef(f));
                n += 1;
            },
            0x23 => {
                const g = try s.u32_();
                // WebAssembly 3.0 reads each earlier global, imported or
                // not (core 2.0 read only the imported ones).
                if (g >= nglobals) return c.invalid(at, "unknown global");
                if (c.m.globals[g].mutable) return c.invalid(at, "constant expression required");
                if (n == stack.len) return c.invalid(at, "constant expression too deep");
                stack[n] = @backingInt(c.m.globals[g].val);
                n += 1;
            },
            0xfb => {
                c.m.features.gc = true;
                const sub = try s.u32_();
                const ts = c.m.types;
                switch (sub) {
                    0, 1, 6, 7, 8 => {
                        const x = try s.u32_();
                        const nf = if (sub == 8) try s.u32_() else 0;
                        if (x >= ts.len) return c.invalid(at, "unknown type");
                        const t = &ts[x];
                        if (t.kind != (if (sub < 2) TypeKind.@"struct" else TypeKind.array)) return c.invalid(at, "type mismatch");
                        var want_list: [1]Field = undefined;
                        const fs: []const Field = switch (sub) {
                            0 => t.fields,
                            6 => blk: {
                                if (n == 0 or stack[n - 1] != @backingInt(ValType.i32)) return c.invalid(at, "type mismatch");
                                n -= 1;
                                want_list[0] = t.fields[0];
                                break :blk want_list[0..1];
                            },
                            7 => blk: {
                                if (n == 0 or stack[n - 1] != @backingInt(ValType.i32)) return c.invalid(at, "type mismatch");
                                n -= 1;
                                break :blk &.{};
                            },
                            else => &.{},
                        };
                        if (sub == 8) {
                            if (nf > n) return c.invalid(at, "type mismatch");
                            for (0..nf) |_| {
                                if (!valSub(ts, @fromBackingInt(stack[n - 1]), t.fields[0].unpacked())) return c.invalid(at, "type mismatch");
                                n -= 1;
                            }
                        }
                        var i = fs.len;
                        while (i > 0) {
                            i -= 1;
                            if (n == 0 or !valSub(ts, @fromBackingInt(stack[n - 1]), fs[i].unpacked())) return c.invalid(at, "type mismatch");
                            n -= 1;
                        }
                        if (sub == 1 or sub == 7) for (t.fields) |f| if (!f.unpacked().defaultable()) return c.invalid(at, "type mismatch");
                        stack[n] = @backingInt(ValType.ref(false, ValType.idx_bit | x));
                        n += 1;
                    },
                    26, 27, 28 => {
                        if (n == 0) return c.invalid(at, "type mismatch");
                        const v: ValType = @fromBackingInt(stack[n - 1]);
                        if (sub == 28) {
                            if (v != .i32) return c.invalid(at, "type mismatch");
                            stack[n - 1] = @backingInt(ValType.ref(false, ValType.i31_heap));
                        } else {
                            const from: u32 = if (sub == 26) ValType.extern_heap else ValType.any_heap;
                            if (!valSub(ts, v, ValType.ref(true, from))) return c.invalid(at, "type mismatch");
                            stack[n - 1] = @backingInt(ValType.ref(v.nullable(), if (sub == 26) ValType.any_heap else ValType.extern_heap));
                        }
                    },
                    else => return c.invalid(at, "constant expression required"),
                }
            },
            0x6a, 0x6b, 0x6c, 0x7c, 0x7d, 0x7e => {
                const t: ValType = if (b < 0x70) .i32 else .i64;
                if (n < 2 or stack[n - 1] != @backingInt(t) or stack[n - 2] != @backingInt(t)) return c.invalid(at, "type mismatch");
                n -= 1;
                c.m.features.extended_const = true;
            },
            else => {
                if (!isOpcode(b)) return s.fail("illegal opcode");
                return c.invalid(at, "constant expression required");
            },
        }
    }
    if (n != 1 or !valSub(c.m.types, @fromBackingInt(stack[0]), want)) return c.invalid(s.base + s.pos, "type mismatch");
    return .{ .code = s.bytes[begin..s.pos] };
}

/// True for a first byte of an instruction of the engine.
fn isOpcode(b: u8) bool {
    return switch (b) {
        0x00...0x05, 0x0b...0x15, 0x1a...0x1c, 0x20...0x26, 0x28...0xc4, 0xd0...0xd6, 0xfb...0xfd => true,
        else => false,
    };
}

fn elemSection(s: *Reader, c: *Ctx) DecodeError![]const Elem {
    const a = c.a;
    const n = try s.u32_();
    const out = try a.alloc(Elem, n);
    for (out) |*e| {
        const at = s.base + s.pos;
        const flag = try s.u32_();
        if (flag > 7) return s.fail("malformed elements segment kind");
        const passive_or_decl = flag & 1 != 0;
        const explicit_table = flag & 2 != 0;
        const exprs = flag & 4 != 0;
        var mode: ElemMode = undefined;
        if (!passive_or_decl) {
            const table: u32 = if (explicit_table) try s.u32_() else 0;
            if (table >= c.m.tables.len) return c.invalid(at, "unknown table");
            const off = try constExpr(s, c, .i32, @intCast(c.m.globals.len));
            mode = .{ .active = .{ .table = table, .offset = off } };
        } else {
            mode = if (explicit_table) .declarative else .passive;
        }
        // A list of function indices has the type (ref func): no null.
        var t: ValType = if (exprs) .funcref else ValType.ref(false, ValType.func_heap);
        if (passive_or_decl or explicit_table) {
            if (exprs) {
                t = try s.refType();
            } else {
                if (try s.byte() != 0) return s.fail("malformed element kind");
            }
        }
        const count = try s.u32_();
        const init = try a.alloc(ConstExpr, count);
        for (init) |*x| {
            if (exprs) {
                x.* = try constExpr(s, c, t, @intCast(c.m.globals.len));
            } else {
                const f = try s.u32_();
                if (f >= c.funcCount()) return c.invalid(s.base + s.pos, "unknown function");
                try c.markRef(f, c.funcCount());
                x.* = .{ .func = f };
            }
        }
        if (mode == .active) {
            const tt = c.m.tables[mode.active.table].elem;
            if (!valSub(c.m.types, t, tt)) return c.invalid(at, "type mismatch");
        }
        e.* = .{ .type = t, .mode = mode, .init = init };
    }
    return out;
}

// ---- Function bodies ----

const CtrlKind = enum { block, loop, @"if", @"else", func, try_table };
const none: u32 = std.math.maxInt(u32);

const Ctrl = struct {
    kind: CtrlKind,
    params: []const ValType,
    results: []const ValType,
    height: u32,
    unreachable_: bool = false,
    /// The pc of a loop start.
    start: u32 = 0,
    /// The first patch of the branches to the end, or `none`.
    patch: u32 = none,
    /// The `jz` of an `if`, until its `else`.
    jz: u32 = none,
    /// The index of the handler of a `try_table` in `Compiler.handlers`.
    handler: u32 = none,
    /// The length of the log of set locals at the start.
    init_mark: u32 = 0,

    pub fn labelTypes(f: Ctrl) []const ValType {
        return if (f.kind == .loop) f.params else f.results;
    }
};

const Patch = struct { next: u32, at: u32, target: bool };

/// A memarg: the memory, the offset, and the address type of the memory.
const MemArg = struct { mem: u32, off: u64, addr: ValType };

pub const Compiler = struct {
    c: *Ctx,
    r: *Reader,
    f: *Func,
    locals: []const ValType,
    /// The first slot of each local, and the slots of all the locals.
    local_slot: []const u32,
    nslots: u32,
    vals: std.ArrayList(u32) = .empty,
    /// The locals that are set, for the locals with no default value, and
    /// the log of the sets since the start of each block.
    inited: []bool = &.{},
    init_log: std.ArrayList(u32) = .empty,
    ctrls: std.ArrayList(Ctrl) = .empty,
    code: std.ArrayList(Ins) = .empty,
    targets: std.ArrayList(Target) = .empty,
    patches: std.ArrayList(Patch) = .empty,
    max_vals: usize = 0,
    at: usize = 0,
    heights: std.ArrayList(u32) = .empty,
    handlers: std.ArrayList(Handler) = .empty,
    catches: std.ArrayList(Catch) = .empty,
    /// The height before the instruction that the loop reads now.
    cur_h: u32 = 0,

    pub fn err(k: *Compiler, msg: []const u8) DecodeError {
        return k.c.invalid(k.at, msg);
    }

    fn push(k: *Compiler, t: u32) DecodeError!void {
        try k.vals.append(k.c.a, t);
        if (t == @backingInt(ValType.v128)) try k.vals.append(k.c.a, Hi);
        if (k.vals.items.len > k.max_vals) k.max_vals = k.vals.items.len;
    }

    pub fn pushT(k: *Compiler, t: ValType) DecodeError!void {
        return k.push(@backingInt(t));
    }

    fn popAny(k: *Compiler) DecodeError!u32 {
        const top = &k.ctrls.items[k.ctrls.items.len - 1];
        if (k.vals.items.len == top.height) {
            if (top.unreachable_) return Unknown;
            return k.err("type mismatch");
        }
        const t = k.vals.pop().?;
        if (t == Hi) _ = k.vals.pop();
        return if (t == Hi) @backingInt(ValType.v128) else t;
    }

    pub fn pop(k: *Compiler, want: ValType) DecodeError!void {
        const t = try k.popAny();
        if (t != Unknown and !k.sub(@fromBackingInt(t), want)) return k.err("type mismatch");
    }

    pub fn sub(k: *const Compiler, a: ValType, b: ValType) bool {
        return valSub(k.c.m.types, a, b);
    }

    /// Pops a reference and gives its type, or null for the unknown
    /// type of unreachable code.
    pub fn popRef(k: *Compiler) DecodeError!?ValType {
        const t = try k.popAny();
        if (t == Unknown) return null;
        const v: ValType = @fromBackingInt(t);
        if (!v.isRef()) return k.err("type mismatch");
        return v;
    }

    pub fn pops(k: *Compiler, ts: []const ValType) DecodeError!void {
        var i = ts.len;
        while (i > 0) {
            i -= 1;
            try k.pop(ts[i]);
        }
    }

    pub fn pushes(k: *Compiler, ts: []const ValType) DecodeError!void {
        for (ts) |t| try k.pushT(t);
    }

    fn pushCtrl(k: *Compiler, kind: CtrlKind, params: []const ValType, results: []const ValType) DecodeError!void {
        try k.ctrls.append(k.c.a, .{ .kind = kind, .params = params, .results = results, .height = @intCast(k.vals.items.len), .start = @intCast(k.code.items.len), .init_mark = @intCast(k.init_log.items.len) });
        try k.pushes(params);
    }

    fn popCtrl(k: *Compiler) DecodeError!Ctrl {
        if (k.ctrls.items.len == 0) return k.err("type mismatch");
        const top = k.ctrls.items[k.ctrls.items.len - 1];
        try k.pops(top.results);
        if (k.vals.items.len != top.height) return k.err("type mismatch");
        k.ctrls.items.len -= 1;
        // The locals set in the block are not set after it.
        for (k.init_log.items[top.init_mark..]) |i| k.inited[i] = false;
        k.init_log.items.len = top.init_mark;
        return top;
    }

    fn setUnreachable(k: *Compiler) void {
        const top = &k.ctrls.items[k.ctrls.items.len - 1];
        k.vals.items.len = top.height;
        top.unreachable_ = true;
    }

    pub fn emit(k: *Compiler, ins: Ins) DecodeError!void {
        try k.code.append(k.c.a, ins);
        try k.heights.append(k.c.a, k.cur_h);
    }

    pub fn pc(k: *const Compiler) u32 {
        return @intCast(k.code.items.len);
    }

    /// The height of the frame now, with the locals.
    fn height(k: *const Compiler, n: usize) u32 {
        return @intCast(k.nslots + n);
    }

    pub fn label(k: *Compiler, depth: u32) DecodeError!*Ctrl {
        if (depth >= k.ctrls.items.len) return k.err("unknown label");
        return &k.ctrls.items[k.ctrls.items.len - 1 - depth];
    }

    /// The target fields of a branch to `depth`. A branch to a block end
    /// adds a patch.
    pub fn branchTo(k: *Compiler, depth: u32, at: u32, target: bool) DecodeError!Target {
        const l = try k.label(depth);
        const arity: u32 = slots(l.labelTypes());
        const h = k.height(l.height);
        if (l.kind == .loop) return .{ .pc = l.start, .arity = arity, .height = h };
        try k.patches.append(k.c.a, .{ .next = l.patch, .at = at, .target = target });
        l.patch = @intCast(k.patches.items.len - 1);
        return .{ .pc = none, .arity = arity, .height = h };
    }

    fn resolve(k: *Compiler, f: Ctrl, end_pc: u32) void {
        var p = f.patch;
        while (p != none) {
            const e = k.patches.items[p];
            if (e.target) k.targets.items[e.at].pc = end_pc else k.code.items[e.at].a = end_pc;
            p = e.next;
        }
    }

    fn blockType(k: *Compiler) DecodeError!FuncType {
        const r = k.r;
        const b = if (r.pos < r.bytes.len) r.bytes[r.pos] else return r.fail("unexpected end");
        if (b == 0x40) {
            r.pos += 1;
            return .{ .params = &.{}, .results = &.{} };
        }
        if ((b >= 0x7b and b <= 0x7f) or (b >= 0x69 and b <= 0x74) or b == 0x63 or b == 0x64) {
            const one = try k.c.a.alloc(ValType, 1);
            one[0] = try r.valType();
            return .{ .params = &.{}, .results = one };
        }
        const idx = try r.signed(33);
        if (idx < 0 or idx >= k.c.m.types.len) return k.err("unknown type");
        if (k.c.m.types[@intCast(idx)].kind != .func) return k.err("type mismatch");
        k.c.m.features.multi_value = true;
        return k.c.m.types[@intCast(idx)];
    }

    /// Reads a memarg: the flags, the memory index when bit 6 of the
    /// flags is set, and the offset, of 64 bits for memory64.
    fn memarg(k: *Compiler, natural: u32) DecodeError!MemArg {
        const r = k.r;
        // Flags below 64: the alignment. From 64 to 127: the alignment
        // plus 64, and a memory index follows.
        const flags = try r.u32_();
        if (flags >= 128) return r.fail("malformed memop flags");
        const idx: u32 = if (flags & 0x40 != 0) try r.u32_() else 0;
        const align_ = flags & 0x3f;
        const t = try k.mem(idx);
        const offset: u64 = if (t == .i64) try r.unsigned(64) else try r.unsigned(32);
        if (align_ > natural) return k.err("alignment must not be larger than natural");
        return .{ .mem = idx, .off = offset, .addr = t };
    }

    /// The address type of memory `idx`: i32, or i64 for memory64.
    fn mem(k: *Compiler, idx: u32) DecodeError!ValType {
        if (idx >= k.c.m.mems.len) return k.err(if (idx == 0) "unknown memory 0" else "unknown memory");
        if (idx != 0) k.c.m.features.multi_memory = true;
        return if (k.c.m.mems[idx].is64) .i64 else .i32;
    }

    /// The type index of tag `idx`.
    fn tag(k: *Compiler, idx: u32) DecodeError!u32 {
        if (idx >= k.c.m.tags.len) return k.err("unknown tag");
        k.c.m.features.exceptions = true;
        return k.c.m.tags[idx];
    }

    fn table(k: *Compiler, idx: u32) DecodeError!ValType {
        if (idx >= k.c.m.tables.len) return k.err("unknown table");
        return k.c.m.tables[idx].elem;
    }
};

const I = ValType.i32;
const L = ValType.i64;
const F = ValType.f32;
const D = ValType.f64;

/// The operand types and the result type of a plain numeric opcode.
const Sig = struct { in: [2]ValType = undefined, n: u8 = 0, out: ValType = I, ok: bool = false };

fn sigOf(code: u8) Sig {
    const un = struct {
        fn f(x: ValType, o: ValType) Sig {
            return .{ .in = .{ x, x }, .n = 1, .out = o, .ok = true };
        }
        fn g(x: ValType, o: ValType) Sig {
            return .{ .in = .{ x, x }, .n = 2, .out = o, .ok = true };
        }
    };
    return switch (code) {
        0x45 => un.f(I, I),
        0x46...0x4f => un.g(I, I),
        0x50 => un.f(L, I),
        0x51...0x5a => un.g(L, I),
        0x5b...0x60 => un.g(F, I),
        0x61...0x66 => un.g(D, I),
        0x67...0x69 => un.f(I, I),
        0x6a...0x78 => un.g(I, I),
        0x79...0x7b => un.f(L, L),
        0x7c...0x8a => un.g(L, L),
        0x8b...0x91 => un.f(F, F),
        0x92...0x98 => un.g(F, F),
        0x99...0x9f => un.f(D, D),
        0xa0...0xa6 => un.g(D, D),
        0xa7 => un.f(L, I),
        0xa8, 0xa9 => un.f(F, I),
        0xaa, 0xab => un.f(D, I),
        0xac, 0xad => un.f(I, L),
        0xae, 0xaf => un.f(F, L),
        0xb0, 0xb1 => un.f(D, L),
        0xb2, 0xb3 => un.f(I, F),
        0xb4, 0xb5 => un.f(L, F),
        0xb6 => un.f(D, F),
        0xb7, 0xb8 => un.f(I, D),
        0xb9, 0xba => un.f(L, D),
        0xbb => un.f(F, D),
        0xbc => un.f(F, I),
        0xbd => un.f(D, L),
        0xbe => un.f(I, F),
        0xbf => un.f(L, D),
        0xc0, 0xc1 => un.f(I, I),
        0xc2...0xc4 => un.f(L, L),
        else => .{},
    };
}

const load_types = [_]ValType{ I, L, F, D, I, I, I, I, L, L, L, L, L, L };
const load_align = [_]u32{ 2, 3, 2, 3, 0, 0, 1, 1, 0, 0, 1, 1, 2, 2 };
const store_types = [_]ValType{ I, L, F, D, I, I, L, L, L };
const store_align = [_]u32{ 2, 3, 2, 3, 0, 1, 0, 1, 2 };

fn compileBody(r: *Reader, c: *Ctx, f: *Func) DecodeError!void {
    const a = c.a;
    const ft = c.m.types[f.type];
    // The locals.
    var locals: std.ArrayList(ValType) = .empty;
    try locals.appendSlice(a, ft.params);
    const groups = try r.u32_();
    var total: u64 = ft.params.len;
    var too_many = false;
    for (0..groups) |_| {
        const n = try r.u32_();
        total += n;
        if (total > std.math.maxInt(u32)) return r.fail("too many locals");
        const t = try r.valType();
        if (total > max_locals) too_many = true;
        if (!too_many) try locals.appendNTimes(a, t, n);
    }
    if (too_many) return c.invalid(r.base + r.pos, "too many locals for the engine");
    for (locals.items) |t| if (t == .v128) {
        c.m.features.simd = true;
    };
    for (ft.results) |t| if (t == .v128) {
        c.m.features.simd = true;
    };
    const local_slot = try a.alloc(u32, locals.items.len);
    var nslots: u32 = 0;
    for (locals.items, local_slot) |t, *o| {
        o.* = nslots;
        nslots += if (t == .v128) 2 else 1;
    }
    var k: Compiler = .{ .c = c, .r = r, .f = f, .locals = locals.items, .local_slot = local_slot, .nslots = nslots };
    // A param is set; a declared local with no default is not, until a
    // local.set or local.tee.
    k.inited = try a.alloc(bool, locals.items.len);
    for (k.inited, locals.items, 0..) |*x, t, i| x.* = i < ft.params.len or t.defaultable();
    f.nlocals = nslots;
    f.nparams = slots(ft.params);
    f.nresults = slots(ft.results);
    try k.ctrls.append(a, .{ .kind = .func, .params = &.{}, .results = ft.results, .height = 0 });

    while (k.ctrls.items.len > 0) {
        k.at = r.base + r.pos;
        k.cur_h = k.height(k.vals.items.len);
        if (r.eof()) return r.fail("unexpected end of section or function");
        const b = try r.byte();
        switch (b) {
            0x00 => {
                try k.emit(.{ .op = 0x00 });
                k.setUnreachable();
            },
            0x01 => {},
            0x02, 0x03 => {
                const bt = try k.blockType();
                try k.pops(bt.params);
                try k.pushCtrl(if (b == 0x02) .block else .loop, bt.params, bt.results);
                if (b == 0x03) try k.emit(.{ .op = op.tick });
            },
            0x04 => {
                const bt = try k.blockType();
                try k.pop(I);
                try k.pops(bt.params);
                try k.pushCtrl(.@"if", bt.params, bt.results);
                k.ctrls.items[k.ctrls.items.len - 1].jz = k.pc();
                try k.emit(.{ .op = op.jz });
            },
            0x05 => {
                const top = k.ctrls.items[k.ctrls.items.len - 1];
                if (top.kind != .@"if") return r.fail("else without if");
                var fr = try k.popCtrl();
                // The end of the `then` part jumps to the end.
                const j = k.pc();
                try k.emit(.{ .op = op.jmp, .a = none });
                try k.patches.append(a, .{ .next = fr.patch, .at = j, .target = false });
                fr.patch = @intCast(k.patches.items.len - 1);
                k.code.items[fr.jz].a = k.pc();
                fr.jz = none;
                fr.kind = .@"else";
                fr.unreachable_ = false;
                fr.height = @intCast(k.vals.items.len);
                try k.ctrls.append(a, fr);
                try k.pushes(fr.params);
            },
            0x0b => {
                const fr = try k.popCtrl();
                if (fr.kind == .@"if") {
                    // An `if` with no `else` passes its params on.
                    if (!std.mem.eql(ValType, fr.params, fr.results)) return k.err("type mismatch");
                    k.code.items[fr.jz].a = k.pc();
                }
                if (fr.kind == .try_table) k.handlers.items[fr.handler].end = k.pc();
                if (fr.kind == .func) {
                    k.resolve(fr, k.pc());
                    // A branch to the end leaves the results at the label.
                    k.cur_h = k.height(fr.height + fr.results.len);
                    try k.emit(.{ .op = op.ret });
                } else {
                    k.resolve(fr, k.pc());
                    try k.pushes(fr.results);
                }
            },
            0x08 => {
                const ti = try r.u32_();
                const t = try k.tag(ti);
                try k.pops(c.m.types[t].params);
                try k.emit(.{ .op = 0x08, .a = ti });
                k.setUnreachable();
            },
            0x0a => {
                try k.pop(.exnref);
                try k.emit(.{ .op = 0x0a });
                k.setUnreachable();
            },
            0x1f => {
                const bt = try k.blockType();
                const n = try r.u32_();
                if (n > 100_000) return r.fail("try_table too long");
                const first: u32 = @intCast(k.catches.items.len);
                // The labels of the clauses are outside the try_table.
                for (0..n) |_| {
                    const kind = try r.byte();
                    if (kind > 3) return r.fail("malformed catch clause");
                    const ck: CatchKind = @fromBackingInt(@intCast(kind));
                    var tg: u32 = 0;
                    var want: std.ArrayList(ValType) = .empty;
                    if (ck == .catch_ or ck == .catch_ref) {
                        tg = try r.u32_();
                        const t = try k.tag(tg);
                        try want.appendSlice(a, c.m.types[t].params);
                    }
                    if (ck == .catch_ref or ck == .catch_all_ref) try want.append(a, .exnref);
                    const d = try r.u32_();
                    const lt = (try k.label(d)).labelTypes();
                    if (!std.mem.eql(ValType, lt, want.items)) return k.err("type mismatch");
                    const idx: u32 = @intCast(k.targets.items.len);
                    try k.targets.append(a, undefined);
                    k.targets.items[idx] = try k.branchTo(d, idx, true);
                    try k.catches.append(a, .{ .kind = ck, .tag = tg, .target = idx });
                }
                try k.pops(bt.params);
                try k.pushCtrl(.try_table, bt.params, bt.results);
                const h: u32 = @intCast(k.handlers.items.len);
                try k.handlers.append(a, .{ .start = k.pc(), .end = k.pc(), .first = first, .n = @intCast(n) });
                k.ctrls.items[k.ctrls.items.len - 1].handler = h;
                c.m.features.exceptions = true;
            },
            0x0c => {
                const d = try r.u32_();
                const at = k.pc();
                const t = try k.branchTo(d, at, false);
                try k.pops((try k.label(d)).labelTypes());
                try k.emit(.{ .op = op.br, .a = t.pc, .b = (@as(u64, t.arity) << 32) | t.height });
                k.setUnreachable();
            },
            0x0d => {
                const d = try r.u32_();
                try k.pop(I);
                const at = k.pc();
                const t = try k.branchTo(d, at, false);
                const lt = (try k.label(d)).labelTypes();
                try k.pops(lt);
                try k.pushes(lt);
                try k.emit(.{ .op = op.br_if, .a = t.pc, .b = (@as(u64, t.arity) << 32) | t.height });
            },
            0x0e => {
                const n = try r.u32_();
                if (n > 100_000) return r.fail("br_table too long");
                const first: u32 = @intCast(k.targets.items.len);
                const depths = try a.alloc(u32, n + 1);
                for (depths) |*d| d.* = try r.u32_();
                try k.pop(I);
                const arity = slots((try k.label(depths[n])).labelTypes());
                var popped: std.ArrayList(u32) = .empty;
                for (depths) |d| {
                    const lt = (try k.label(d)).labelTypes();
                    if (slots(lt) != arity) return k.err("type mismatch");
                    // Pop the label types, then push the popped types again.
                    popped.clearRetainingCapacity();
                    var i = lt.len;
                    while (i > 0) {
                        i -= 1;
                        const t = try k.popAny();
                        if (t != Unknown and !k.sub(@fromBackingInt(t), lt[i])) return k.err("type mismatch");
                        try popped.append(a, t);
                    }
                    i = popped.items.len;
                    while (i > 0) {
                        i -= 1;
                        try k.push(popped.items[i]);
                    }
                    const idx: u32 = @intCast(k.targets.items.len);
                    try k.targets.append(a, undefined);
                    k.targets.items[idx] = try k.branchTo(d, idx, true);
                }
                try k.pops((try k.label(depths[n])).labelTypes());
                try k.emit(.{ .op = op.br_table, .a = first, .b = n + 1 });
                k.setUnreachable();
            },
            0x0f => {
                try k.pops(ft.results);
                try k.emit(.{ .op = op.ret });
                k.setUnreachable();
            },
            0x10 => {
                const idx = try r.u32_();
                if (idx >= c.funcCount()) return k.err("unknown function");
                const t = c.m.types[c.m.func_types[idx]];
                try k.pops(t.params);
                try k.pushes(t.results);
                try k.emit(.{ .op = 0x10, .a = idx });
            },
            0x11 => {
                const ti = try r.u32_();
                const tab = try r.u32_();
                if (!k.sub(try k.table(tab), .funcref)) return k.err("type mismatch");
                if (ti >= c.m.types.len) return k.err("unknown type");
                if (c.m.types[ti].kind != .func) return k.err("type mismatch");
                if (tab != 0) c.m.features.reference_types = true;
                try k.pop(I);
                const t = c.m.types[ti];
                try k.pops(t.params);
                try k.pushes(t.results);
                try k.emit(.{ .op = 0x11, .a = ti, .b = tab });
            },
            // return_call and return_call_indirect: the callee gives the
            // results of this function, and its frame takes this one.
            0x12 => {
                const idx = try r.u32_();
                if (idx >= c.funcCount()) return k.err("unknown function");
                const t = c.m.types[c.m.func_types[idx]];
                if (!std.mem.eql(ValType, t.results, ft.results)) return k.err("type mismatch");
                try k.pops(t.params);
                try k.emit(.{ .op = 0x12, .a = idx });
                c.m.features.tail_call = true;
                k.setUnreachable();
            },
            // call_ref and return_call_ref: a reference to a function of
            // type ti on the stack.
            0x14, 0x15 => {
                const ti = try r.u32_();
                if (ti >= c.m.types.len) return k.err("unknown type");
                if (c.m.types[ti].kind != .func) return k.err("type mismatch");
                try k.pop(ValType.ref(true, ValType.idx_bit | ti));
                const t = c.m.types[ti];
                if (b == 0x15 and !std.mem.eql(ValType, t.results, ft.results)) {
                    // The results of the callee must match the results of
                    // this function.
                    if (t.results.len != ft.results.len) return k.err("type mismatch");
                    for (t.results, ft.results) |x, y| if (!k.sub(x, y)) return k.err("type mismatch");
                }
                try k.pops(t.params);
                c.m.features.typed_refs = true;
                try k.emit(.{ .op = b, .a = ti });
                if (b == 0x15) {
                    c.m.features.tail_call = true;
                    k.setUnreachable();
                } else try k.pushes(t.results);
            },
            0x13 => {
                const ti = try r.u32_();
                const tab = try r.u32_();
                if (!k.sub(try k.table(tab), .funcref)) return k.err("type mismatch");
                if (ti >= c.m.types.len) return k.err("unknown type");
                if (c.m.types[ti].kind != .func) return k.err("type mismatch");
                if (tab != 0) c.m.features.reference_types = true;
                try k.pop(I);
                const t = c.m.types[ti];
                if (!std.mem.eql(ValType, t.results, ft.results)) return k.err("type mismatch");
                try k.pops(t.params);
                try k.emit(.{ .op = 0x13, .a = ti, .b = tab });
                c.m.features.tail_call = true;
                k.setUnreachable();
            },
            0x1a => {
                const t = try k.popAny();
                try k.emit(.{ .op = 0x1a, .a = if (t == @backingInt(ValType.v128)) 2 else 1 });
            },
            0x1b => {
                try k.pop(I);
                const t1 = try k.popAny();
                const t2 = try k.popAny();
                const num1 = t1 == Unknown or !(@as(ValType, @fromBackingInt(t1))).isRef();
                const num2 = t2 == Unknown or !(@as(ValType, @fromBackingInt(t2))).isRef();
                if (!num1 or !num2) return k.err("type mismatch");
                if (t1 != t2 and t1 != Unknown and t2 != Unknown) return k.err("type mismatch");
                const t = if (t1 == Unknown) t2 else t1;
                try k.push(t);
                try k.emit(.{ .op = 0x1b, .a = if (t == @backingInt(ValType.v128)) 2 else 1 });
            },
            0x1c => {
                const n = try r.u32_();
                if (n != 1) return k.err("invalid result arity");
                const t = try r.valType();
                try k.pop(I);
                try k.pop(t);
                try k.pop(t);
                try k.pushT(t);
                c.m.features.reference_types = true;
                try k.emit(.{ .op = 0x1b, .a = if (t == .v128) 2 else 1 });
            },
            0x20, 0x21, 0x22 => {
                const idx = try r.u32_();
                if (idx >= k.locals.len) return k.err("unknown local");
                const t = k.locals[idx];
                switch (b) {
                    0x20 => {
                        if (!k.inited[idx]) return k.err("uninitialized local");
                        try k.pushT(t);
                    },
                    0x21 => try k.pop(t),
                    else => {
                        try k.pop(t);
                        try k.pushT(t);
                    },
                }
                if (b != 0x20 and !k.inited[idx]) {
                    k.inited[idx] = true;
                    try k.init_log.append(a, idx);
                }
                // The slot of the local, and its width in slots.
                try k.emit(.{ .op = b, .a = k.local_slot[idx], .b = if (t == .v128) 2 else 1 });
            },
            0x23, 0x24 => {
                const idx = try r.u32_();
                if (idx >= c.m.globals.len) return k.err("unknown global");
                const g = c.m.globals[idx];
                if (b == 0x23) {
                    try k.pushT(g.val);
                } else {
                    if (!g.mutable) return k.err("global is immutable");
                    try k.pop(g.val);
                }
                try k.emit(.{ .op = b, .a = idx, .b = if (g.val == .v128) 2 else 1 });
            },
            0x25, 0x26 => {
                const tab = try r.u32_();
                const t = try k.table(tab);
                c.m.features.reference_types = true;
                if (b == 0x25) {
                    try k.pop(I);
                    try k.pushT(t);
                } else {
                    try k.pop(t);
                    try k.pop(I);
                }
                try k.emit(.{ .op = b, .a = tab });
            },
            0x28...0x35 => {
                const i = b - 0x28;
                const ma = try k.memarg(load_align[i]);
                try k.pop(ma.addr);
                try k.pushT(load_types[i]);
                try k.emit(.{ .op = b, .a = ma.mem, .b = ma.off });
            },
            0x36...0x3e => {
                const i = b - 0x36;
                const ma = try k.memarg(store_align[i]);
                try k.pop(store_types[i]);
                try k.pop(ma.addr);
                try k.emit(.{ .op = b, .a = ma.mem, .b = ma.off });
            },
            0x3f, 0x40 => {
                const idx = try r.u32_();
                const t = try k.mem(idx);
                if (b == 0x40) try k.pop(t);
                try k.pushT(t);
                try k.emit(.{ .op = b, .a = idx });
            },
            0x41 => {
                const v = try r.signed(32);
                try k.pushT(I);
                try k.emit(.{ .op = b, .b = @as(u32, @bitCast(@as(i32, @intCast(v)))) });
            },
            0x42 => {
                const v = try r.signed(64);
                try k.pushT(L);
                try k.emit(.{ .op = b, .b = @bitCast(v) });
            },
            0x43 => {
                const bits = std.mem.readInt(u32, (try r.take(4))[0..4], .little);
                try k.pushT(F);
                try k.emit(.{ .op = b, .b = bits });
            },
            0x44 => {
                const bits = std.mem.readInt(u64, (try r.take(8))[0..8], .little);
                try k.pushT(D);
                try k.emit(.{ .op = b, .b = bits });
            },
            0x45...0xc4 => {
                const s = sigOf(b);
                if (!s.ok) return r.fail("illegal opcode");
                if (b >= 0xc0) c.m.features.sign_ext = true;
                if (s.n == 2) try k.pop(s.in[1]);
                try k.pop(s.in[0]);
                try k.pushT(s.out);
                try k.emit(.{ .op = b });
            },
            0xd0 => {
                const h = try r.heapType();
                try k.pushT(ValType.ref(true, h));
                c.m.features.reference_types = true;
                try k.emit(.{ .op = b });
            },
            // ref.as_non_null
            0xd4 => {
                const t = try k.popRef();
                if (t) |v| try k.pushT(ValType.ref(false, v.heap())) else try k.push(Unknown);
                c.m.features.typed_refs = true;
                try k.emit(.{ .op = b });
            },
            // br_on_null: the label gets the values under the ref; the
            // ref stays, not null, when there is no branch.
            0xd5 => {
                const d = try r.u32_();
                const t = try k.popRef();
                const at = k.pc();
                const tg = try k.branchTo(d, at, false);
                const lt = (try k.label(d)).labelTypes();
                try k.pops(lt);
                try k.pushes(lt);
                if (t) |v| try k.pushT(ValType.ref(false, v.heap())) else try k.push(Unknown);
                c.m.features.typed_refs = true;
                try k.emit(.{ .op = op.br_null, .a = tg.pc, .b = (@as(u64, tg.arity) << 32) | tg.height });
            },
            // br_on_non_null: the last type of the label takes the ref,
            // not null.
            0xd6 => {
                const d = try r.u32_();
                const t = try k.popRef();
                const lt = (try k.label(d)).labelTypes();
                if (lt.len == 0) return k.err("type mismatch");
                const last = lt[lt.len - 1];
                if (t) |v| {
                    if (!k.sub(ValType.ref(false, v.heap()), last)) return k.err("type mismatch");
                } else if (!last.isRef()) return k.err("type mismatch");
                const at = k.pc();
                const tg = try k.branchTo(d, at, false);
                try k.pops(lt[0 .. lt.len - 1]);
                try k.pushes(lt[0 .. lt.len - 1]);
                c.m.features.typed_refs = true;
                try k.emit(.{ .op = op.br_non_null, .a = tg.pc, .b = (@as(u64, tg.arity) << 32) | tg.height });
            },
            0xd1 => {
                const t = try k.popAny();
                if (t != Unknown and !(@as(ValType, @fromBackingInt(t))).isRef()) return k.err("type mismatch");
                try k.pushT(I);
                try k.emit(.{ .op = b });
            },
            0xd2 => {
                const idx = try r.u32_();
                if (idx >= c.funcCount()) return k.err("unknown function");
                if (idx >= c.refs.bit_length or !c.refs.isSet(idx)) return k.err("undeclared function reference");
                try k.pushT(c.funcRef(idx));
                try k.emit(.{ .op = b, .a = idx });
            },
            0xfc => try compileFc(&k),
            0xfd => try compileFd(&k),
            0xfb => try compileFb(&k),
            0xd3 => {
                try k.pop(ValType.ref(true, ValType.eq_heap));
                try k.pop(ValType.ref(true, ValType.eq_heap));
                try k.pushT(I);
                c.m.features.gc = true;
                try k.emit(.{ .op = b });
            },
            else => return r.fail("illegal opcode"),
        }
    }
    if (!r.eof()) return r.fail("section size mismatch");
    f.code = k.code.items;
    f.targets = k.targets.items;
    f.heights = k.heights.items;
    f.handlers = k.handlers.items;
    f.catches = k.catches.items;
    f.max_height = @intCast(nslots + k.max_vals + 1);
}

const V = ValType.v128;

/// The natural alignment of the SIMD loads and stores 0 to 11, as a
/// power of two.
const fd_align = [_]u32{ 4, 3, 3, 3, 3, 3, 3, 0, 1, 2, 3, 4 };

fn compileFd(k: *Compiler) DecodeError!void {
    const r = k.r;
    const c = k.c;
    const sub = try r.u32_();
    if (sub > 0x113) return r.fail("illegal opcode");
    const code: u16 = @intCast(op.fd + sub);
    c.m.features.simd = true;
    switch (sub) {
        0...10, 92, 93 => {
            const ma = try k.memarg(if (sub <= 10) fd_align[sub] else if (sub == 92) 2 else 3);
            try k.pop(ma.addr);
            try k.pushT(V);
            try k.emit(.{ .op = code, .a = ma.mem, .b = ma.off });
        },
        11 => {
            const ma = try k.memarg(4);
            try k.pop(V);
            try k.pop(ma.addr);
            try k.emit(.{ .op = code, .a = ma.mem, .b = ma.off });
        },
        12, 13 => {
            const bytes = try r.take(16);
            const v = std.mem.readInt(u128, bytes[0..16], .little);
            if (sub == 13) {
                for (bytes) |l| if (l >= 32) return k.err("invalid lane index");
                try k.pop(V);
                try k.pop(V);
            }
            try c.v128s.append(c.a, v);
            try k.pushT(V);
            try k.emit(.{ .op = code, .a = @intCast(c.v128s.items.len - 1) });
        },
        15...20 => {
            try k.pop(([_]ValType{ I, I, I, L, F, D })[sub - 15]);
            try k.pushT(V);
            try k.emit(.{ .op = code });
        },
        21...34 => {
            const lane = try r.byte();
            const shapes = [_]struct { ValType, u8, bool }{
                .{ I, 16, false }, .{ I, 16, false }, .{ I, 16, true },
                .{ I, 8, false },  .{ I, 8, false },  .{ I, 8, true },
                .{ I, 4, false },  .{ I, 4, true },   .{ L, 2, false },
                .{ L, 2, true },   .{ F, 4, false },  .{ F, 4, true },
                .{ D, 2, false },  .{ D, 2, true },
            };
            const sh = shapes[sub - 21];
            if (lane >= sh[1]) return k.err("invalid lane index");
            if (sh[2]) try k.pop(sh[0]);
            try k.pop(V);
            if (sh[2]) try k.pushT(V) else try k.pushT(sh[0]);
            try k.emit(.{ .op = code, .b = lane });
        },
        84...91 => {
            const i = (sub - 84) % 4;
            const ma = try k.memarg(i);
            const lane = try r.byte();
            if (lane >= @as(u32, 16) >> @intCast(i)) return k.err("invalid lane index");
            try k.pop(V);
            try k.pop(ma.addr);
            if (sub < 88) try k.pushT(V);
            // The lane goes in the top byte of `a`, above the memory.
            try k.emit(.{ .op = code, .a = ma.mem | @as(u32, lane) << 24, .b = ma.off });
        },
        83, 99, 100, 131, 132, 163, 164, 195, 196 => {
            try k.pop(V);
            try k.pushT(I);
            try k.emit(.{ .op = code });
        },
        107...109, 139...141, 171...173, 203...205 => {
            try k.pop(I);
            try k.pop(V);
            try k.pushT(V);
            try k.emit(.{ .op = code });
        },
        82 => {
            try k.pops(&.{ V, V, V });
            try k.pushT(V);
            try k.emit(.{ .op = code });
        },
        77, 94...98, 103...106, 116, 117, 122, 124...129, 135...138, 148, 160, 161, 167...170, 192, 193, 199...202, 224, 225, 227, 236, 237, 239, 248...255 => {
            try k.pop(V);
            try k.pushT(V);
            try k.emit(.{ .op = code });
        },
        14, 35...76, 78...81, 101, 102, 110...115, 118...121, 123, 130, 133, 134, 142...147, 149...153, 155...159, 174, 177, 181...186, 188...191, 206, 209, 213...223, 228...235, 240...247 => {
            try k.pops(&.{ V, V });
            try k.pushT(V);
            try k.emit(.{ .op = code });
        },
        // The relaxed SIMD of WebAssembly 3.0.
        0x101...0x104 => {
            c.m.features.relaxed_simd = true;
            try k.pop(V);
            try k.pushT(V);
            try k.emit(.{ .op = code });
        },
        0x100, 0x10d...0x112 => {
            c.m.features.relaxed_simd = true;
            try k.pops(&.{ V, V });
            try k.pushT(V);
            try k.emit(.{ .op = code });
        },
        0x105...0x10c, 0x113 => {
            c.m.features.relaxed_simd = true;
            try k.pops(&.{ V, V, V });
            try k.pushT(V);
            try k.emit(.{ .op = code });
        },
        else => return r.fail("illegal opcode"),
    }
}

fn compileFc(k: *Compiler) DecodeError!void {
    const r = k.r;
    const c = k.c;
    const sub = try r.u32_();
    const code: u16 = @intCast(op.fc + @min(sub, 0xff));
    switch (sub) {
        0...7 => {
            const in: ValType = if (sub & 2 == 0) F else D;
            const out: ValType = if (sub < 4) I else L;
            try k.pop(in);
            try k.pushT(out);
            c.m.features.sat_trunc = true;
            try k.emit(.{ .op = code });
        },
        8 => {
            const d = try r.u32_();
            const idx = try r.u32_();
            const t = try k.mem(idx);
            const dc = c.data_count orelse return r.fail("data count section required");
            if (d >= dc) return k.err("unknown data segment");
            try k.pop(I);
            try k.pop(I);
            try k.pop(t);
            c.m.features.bulk_memory = true;
            try k.emit(.{ .op = code, .a = d, .b = idx });
        },
        9 => {
            const d = try r.u32_();
            const dc = c.data_count orelse return r.fail("data count section required");
            if (d >= dc) return k.err("unknown data segment");
            c.m.features.bulk_memory = true;
            try k.emit(.{ .op = code, .a = d });
        },
        10 => {
            // memory.copy: the memory of the destination, then of the source.
            const dst = try r.u32_();
            const src = try r.u32_();
            const td = try k.mem(dst);
            const ts = try k.mem(src);
            // The count is i64 only when both memories are of memory64.
            try k.pop(if (td == .i64 and ts == .i64) L else I);
            try k.pop(ts);
            try k.pop(td);
            c.m.features.bulk_memory = true;
            try k.emit(.{ .op = code, .a = dst, .b = src });
        },
        11 => {
            const idx = try r.u32_();
            const t = try k.mem(idx);
            try k.pop(t);
            try k.pop(I);
            try k.pop(t);
            c.m.features.bulk_memory = true;
            try k.emit(.{ .op = code, .a = idx });
        },
        12 => {
            const e = try r.u32_();
            const tab = try r.u32_();
            const tt = try k.table(tab);
            if (e >= c.m.elems.len) return k.err("unknown elem segment");
            if (!k.sub(c.m.elems[e].type, tt)) return k.err("type mismatch");
            try k.pop(I);
            try k.pop(I);
            try k.pop(I);
            c.m.features.bulk_memory = true;
            try k.emit(.{ .op = code, .a = e, .b = tab });
        },
        13 => {
            const e = try r.u32_();
            if (e >= c.m.elems.len) return k.err("unknown elem segment");
            c.m.features.bulk_memory = true;
            try k.emit(.{ .op = code, .a = e });
        },
        14 => {
            const dst = try r.u32_();
            const src = try r.u32_();
            const td = try k.table(dst);
            const ts = try k.table(src);
            if (!k.sub(ts, td)) return k.err("type mismatch");
            try k.pop(I);
            try k.pop(I);
            try k.pop(I);
            c.m.features.bulk_memory = true;
            try k.emit(.{ .op = code, .a = dst, .b = src });
        },
        15 => {
            const tab = try r.u32_();
            const t = try k.table(tab);
            try k.pop(I);
            try k.pop(t);
            try k.pushT(I);
            c.m.features.reference_types = true;
            try k.emit(.{ .op = code, .a = tab });
        },
        16 => {
            const tab = try r.u32_();
            _ = try k.table(tab);
            try k.pushT(I);
            c.m.features.reference_types = true;
            try k.emit(.{ .op = code, .a = tab });
        },
        17 => {
            const tab = try r.u32_();
            const t = try k.table(tab);
            try k.pop(I);
            try k.pop(t);
            try k.pop(I);
            c.m.features.reference_types = true;
            try k.emit(.{ .op = code, .a = tab });
        },
        // The wide arithmetic of WebAssembly 3.0: i64.add128 and
        // i64.sub128 take two 128-bit numbers as low and high halves,
        // i64.mul_wide_s and i64.mul_wide_u give the full product of two
        // i64 as low and high halves.
        19, 20 => {
            for (0..4) |_| try k.pop(L);
            try k.pushT(L);
            try k.pushT(L);
            c.m.features.wide_arithmetic = true;
            try k.emit(.{ .op = code });
        },
        21, 22 => {
            try k.pop(L);
            try k.pop(L);
            try k.pushT(L);
            try k.pushT(L);
            c.m.features.wide_arithmetic = true;
            try k.emit(.{ .op = code });
        },
        else => return r.fail("illegal opcode"),
    }
}

/// Reads one constant expression of `code` for `exec.zig`. The module
/// validated it, so each read succeeds.
pub const ConstReader = struct {
    bytes: []const u8,
    pos: usize = 0,

    pub fn next(cr: *ConstReader) ?struct { op: u8, imm: u128 } {
        var diag: Diag = .{};
        var r: Reader = .{ .bytes = cr.bytes, .pos = cr.pos, .diag = &diag };
        const b = r.byte() catch return null;
        const imm: u128 = switch (b) {
            0xfd => blk: {
                _ = r.unsigned(32) catch unreachable;
                break :blk std.mem.readInt(u128, (r.take(16) catch unreachable)[0..16], .little);
            },
            0x41 => @as(u32, @bitCast(@as(i32, @intCast(r.signed(32) catch unreachable)))),
            0x42 => @as(u64, @bitCast(r.signed(64) catch unreachable)),
            0x43 => std.mem.readInt(u32, (r.take(4) catch unreachable)[0..4], .little),
            0x44 => std.mem.readInt(u64, (r.take(8) catch unreachable)[0..8], .little),
            0xd0 => blk: {
                _ = r.signed(33) catch unreachable;
                break :blk 0;
            },
            0xd2, 0x23 => r.unsigned(32) catch unreachable,
            0xfb => blk: {
                const sub = r.u32_() catch unreachable;
                var v: u128 = sub;
                switch (sub) {
                    0, 1, 6, 7 => v |= @as(u128, r.u32_() catch unreachable) << 8,
                    8 => {
                        v |= @as(u128, r.u32_() catch unreachable) << 8;
                        v |= @as(u128, r.u32_() catch unreachable) << 40;
                    },
                    else => {},
                }
                break :blk v;
            },
            else => 0,
        };
        cr.pos = r.pos;
        return .{ .op = b, .imm = imm };
    }
};
