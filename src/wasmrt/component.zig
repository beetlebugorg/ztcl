//! The decoder of WebAssembly components: one binary with core modules
//! inside, and a type for each function that it imports and exports.
//!
//! `decode` reads the sections of a component in their order. Each section
//! adds entries to an index space (types, functions, instances, core
//! modules, core instances, core functions, memories, and so on), and an
//! entry can name only an entry before it. The decoder resolves each index
//! and each alias at once. The result has no index space of the file: it is
//! a list of core instances to make (`made`), each with its imports as
//! places in earlier instances, the functions that the host must give
//! (`imports`), and the exported functions (`exports`). All checks run here,
//! before any code of the component: the types of `canon lift` and
//! `canon lower`, the options of the canonical ABI, and the names.
//!
//! A type is an index in `defs`. Equal types get the same index
//! (hash-consing on a key of the kind, the names, and the indices of the
//! parts), so a compare of two types is a compare of two numbers. Each
//! entry has the size, the alignment, and the flat core types that the
//! canonical ABI gives it. `nodes` counts the type as a tree, because a
//! short file can name one type many times: a type of more than
//! `max_nodes` nodes is an error.
//!
//! The decoder reads the part of the component model that a component with
//! plain functions needs. A nested component, an exported interface, a
//! resource, a stream, a future, an async function, a start function, and a
//! text encoding other than UTF-8 give `error.Unsupported` and a message.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Allocator = std.mem.Allocator;
const mod = @import("module.zig");
const ValType = mod.ValType;
const Reader = mod.Reader;

pub const Error = error{Unsupported} || mod.DecodeError;

/// The most flat values of the parameters and of the result of a function.
/// Past them, the values are in memory.
pub const max_flat_params = 16;
pub const max_flat_results = 1;
/// The most nodes of a type, and the deepest nesting.
pub const max_nodes = 10_000;
pub const max_depth = 100;
/// A type with more names than this has an index of them.
const few_names = 16;
/// The most functions of the host, core instances, and links between the
/// core instances. A short file can name one type or module many times.
const max_imports = 10_000;
const max_made = 1_000;
const max_links = 100_000;
/// The size of a value in memory stays below this limit of the component
/// model.
const max_size = 1 << 28;

pub const Prim = enum(u8) { bool, s8, u8, s16, u16, s32, u32, s64, u64, f32, f64, char, string };
const prims = std.enums.values(Prim);

/// The index of a type in `Component.defs`. The first ones are `Prim`.
pub const Ty = u32;

pub const Field = struct { name: []const u8, ty: Ty };
pub const Case = struct { name: []const u8, ty: ?Ty };

pub const Kind = union(enum) {
    prim: Prim,
    record: []const Field,
    tuple: []const Ty,
    variant: []const Case,
    @"enum": []const []const u8,
    flags: []const []const u8,
    option: Ty,
    result: struct { ok: ?Ty, err: ?Ty },
    list: Ty,
};

pub const Def = struct {
    kind: Kind,
    /// The bytes of a value in memory, and their alignment.
    size: u32,
    alignment: u32,
    /// The flat core types: at most 17, where 17 is "more than 16".
    flat: []const ValType,
    /// The offset of each field of a record or a tuple in memory.
    offsets: []const u32 = &.{},
    /// The offset of the value of a case in memory.
    payload: u32 = 0,
    /// The number of each name, for a type with many names.
    index: std.StringHashMapUnmanaged(u32) = .empty,
    /// A string or a list is inside, so a value needs a memory.
    pointers: bool = false,
    nodes: u32 = 1,
    depth: u32 = 1,
};

pub const FuncDef = struct {
    params: []const Field,
    result: ?Ty,
    /// The flat types of all parameters: at most 17.
    flat: []const ValType,
    /// The place of the parameters in memory, as the fields of a record.
    offsets: []const u32,
    size: u32,
    alignment: u32,
};

/// A function that the host gives: `module` is the name of its interface,
/// or empty for a function of the world itself.
pub const Import = struct { module: []const u8, name: []const u8, type: u32 };
pub const Export = struct { name: []const u8, func: Func };

/// The place of an export of a core instance: the index in `made`, and the
/// index in the exports of its module.
pub const Place = struct { inst: u32, at: u32 };

pub const CoreFunc = struct {
    params: []const ValType,
    results: []const ValType,
    src: union(enum) { place: Place, lower: u32 },
};

pub const CoreItem = union(mod.ExternKind) {
    func: CoreFunc,
    table: Place,
    mem: Place,
    global: Place,
    tag: Place,
};

/// The options of `canon lift` and `canon lower`.
pub const Options = struct {
    mem: ?Place = null,
    realloc: ?CoreFunc = null,
    post: ?CoreFunc = null,
};

/// A core function that calls the import `import` of the host.
pub const Lower = struct { import: u32, opts: Options, params: []const ValType, results: []const ValType };
/// An exported function: a core function and its type.
pub const Lift = struct { core: CoreFunc, opts: Options };
pub const Func = struct { type: u32, src: union(enum) { import: u32, lift: Lift } };

/// A core instance to make: its module and one item for each import.
pub const Made = struct { module: u32, imports: []const CoreItem };

pub const Component = struct {
    gpa: Allocator,
    arena: std.heap.ArenaAllocator,
    modules: std.ArrayList(*mod.Module) = .empty,
    defs: std.ArrayList(Def) = .empty,
    funcs: std.ArrayList(FuncDef) = .empty,
    imports: std.ArrayList(Import) = .empty,
    exports: std.ArrayList(Export) = .empty,
    made: std.ArrayList(Made) = .empty,
    lowers: std.ArrayList(Lower) = .empty,

    pub fn deinit(c: *Component) void {
        for (c.modules.items) |m| m.deinit();
        const gpa = c.gpa;
        c.arena.deinit();
        gpa.destroy(c);
    }

    pub fn findExport(c: *const Component, name: []const u8) ?*const Export {
        for (c.exports.items) |*e| if (std.mem.eql(u8, e.name, name)) return e;
        return null;
    }
};

/// True for the first bytes of a component.
pub fn isComponent(bytes: []const u8) bool {
    return std.mem.startsWith(u8, bytes, preamble);
}

const preamble = "\x00asm\x0d\x00\x01\x00";

/// An entry of the index space of types.
const TypeRef = union(enum) { val: Ty, func: u32, inst: u32 };
const Item = union(enum) { func: Func, type: TypeRef };
const Items = std.StringArrayHashMapUnmanaged(Item);
/// The exports of an instance type: a function is its type.
const TypeItem = union(enum) { func: u32, type: TypeRef };
const TypeItems = std.StringArrayHashMapUnmanaged(TypeItem);
const CoreInst = union(enum) { made: u32, items: std.StringHashMapUnmanaged(CoreItem) };
const Names = std.StringHashMapUnmanaged(void);
const Scope = std.ArrayList(TypeRef);

const Decoder = struct {
    c: *Component,
    /// The memory of the component.
    a: Allocator,
    /// The memory of the decoder.
    t: Allocator,
    interned: std.StringHashMapUnmanaged(u32) = .empty,
    types: Scope = .empty,
    inst_types: std.ArrayList(TypeItems) = .empty,
    funcs: std.ArrayList(Func) = .empty,
    insts: std.ArrayList(Items) = .empty,
    core_insts: std.ArrayList(CoreInst) = .empty,
    core_funcs: std.ArrayList(CoreFunc) = .empty,
    tables: std.ArrayList(Place) = .empty,
    mems: std.ArrayList(Place) = .empty,
    globals: std.ArrayList(Place) = .empty,
    tags: std.ArrayList(Place) = .empty,
    /// The exports of each core module by name.
    by_name: std.ArrayList(std.StringHashMapUnmanaged(u32)) = .empty,
    import_names: Names = .empty,
    export_names: Names = .empty,
    links: usize = 0,

    // ---- Names ----

    fn name(d: *Decoder, r: *Reader) Error![]const u8 {
        const s = try r.name();
        return d.a.dupe(u8, s);
    }

    /// Adds `s` to a scope. Two names of a scope must differ also without
    /// their hyphens and in lower case.
    fn unique(d: *Decoder, r: *Reader, names: *Names, s: []const u8) Error!void {
        const key = try d.t.alloc(u8, s.len);
        var n: usize = 0;
        for (s) |ch| if (ch != '-') {
            key[n] = std.ascii.toLower(ch);
            n += 1;
        };
        if ((try names.getOrPut(d.t, key[0..n])).found_existing) return invalid(r, "a name is there two times");
    }

    fn label(d: *Decoder, r: *Reader, names: *Names) Error![]const u8 {
        const s = try d.name(r);
        if (!isLabel(s)) return invalid(r, "malformed label");
        try d.unique(r, names, s);
        return s;
    }

    /// The name of an import or of an export, with its attributes.
    fn externName(d: *Decoder, r: *Reader, names: *Names) Error![]const u8 {
        const s = try d.a.dupe(u8, try rawExternName(r));
        if (s.len > 0 and s[0] == '[') return unsupported(r, "a resource or an async function");
        if (!isLabel(s) and !isInterface(s)) return invalid(r, "malformed name");
        try d.unique(r, names, s);
        return s;
    }

    // ---- Types ----

    /// The index of the type `def`, the same one for an equal type.
    fn intern(d: *Decoder, r: *Reader, kind: Kind) Error!Ty {
        var key: std.ArrayList(u8) = .empty;
        const t = d.t;
        try key.append(t, @intCast(@backingInt(std.meta.activeTag(kind))));
        switch (kind) {
            .prim => |p| try key.append(t, @backingInt(p)),
            .record => |fs| for (fs) |f| try putNamed(t, &key, f.name, f.ty),
            .tuple => |ts| for (ts) |x| try putInt(t, &key, x),
            .variant => |cs| for (cs) |x| try putNamed(t, &key, x.name, x.ty),
            .@"enum", .flags => |ns| for (ns) |x| try putNamed(t, &key, x, null),
            .option, .list => |x| try putInt(t, &key, x),
            .result => |x| {
                try putInt(t, &key, x.ok orelse none);
                try putInt(t, &key, x.err orelse none);
            },
        }
        if (d.interned.get(key.items)) |id| return id;
        const def = try d.layout(r, kind);
        const id: u32 = @intCast(d.c.defs.items.len);
        try d.c.defs.append(d.a, def);
        try d.interned.put(t, key.items, id);
        return id;
    }

    /// Adds the part `ty` to the counts of `o`.
    fn part(d: *Decoder, o: *Def, ty: Ty) *const Def {
        const p = &d.c.defs.items[ty];
        o.nodes +|= p.nodes;
        o.depth = @max(o.depth, p.depth + 1);
        o.pointers = o.pointers or p.pointers;
        return p;
    }

    fn layout(d: *Decoder, r: *Reader, kind: Kind) Error!Def {
        var o: Def = .{ .kind = kind, .size = 0, .alignment = 1, .flat = &.{} };
        var flat: [max_flat_params + 1]ValType = undefined;
        var n: usize = 0;
        switch (kind) {
            .prim => |p| {
                o.size = switch (p) {
                    .bool, .s8, .u8 => 1,
                    .s16, .u16 => 2,
                    .s32, .u32, .f32, .char => 4,
                    .s64, .u64, .f64, .string => 8,
                };
                o.alignment = if (p == .string) 4 else o.size;
                o.pointers = p == .string;
                flat[0] = switch (p) {
                    .s64, .u64 => .i64,
                    .f32 => .f32,
                    .f64 => .f64,
                    else => .i32,
                };
                n = 1;
                if (p == .string) {
                    flat[1] = .i32;
                    n = 2;
                }
            },
            .list => |x| {
                _ = d.part(&o, x);
                o.pointers = true;
                o.size = 8;
                o.alignment = 4;
                flat[0] = .i32;
                flat[1] = .i32;
                n = 2;
            },
            .record => |fs| {
                const offsets = try d.a.alloc(u32, fs.len);
                for (fs, offsets) |f, *at| {
                    at.* = place(&o, d.part(&o, f.ty)) orelse return invalid(r, "the type is too large");
                    n = join(&flat, n, d.c.defs.items[f.ty].flat);
                }
                o.offsets = offsets;
            },
            .tuple => |ts| {
                const offsets = try d.a.alloc(u32, ts.len);
                for (ts, offsets) |x, *at| {
                    at.* = place(&o, d.part(&o, x)) orelse return invalid(r, "the type is too large");
                    n = join(&flat, n, d.c.defs.items[x].flat);
                }
                o.offsets = offsets;
            },
            .flags => |ns| {
                o.nodes +|= @intCast(ns.len);
                o.size = if (ns.len <= 8) 1 else if (ns.len <= 16) 2 else 4;
                o.alignment = o.size;
                flat[0] = .i32;
                n = 1;
            },
            .@"enum" => |ns| {
                o.nodes +|= @intCast(ns.len);
                o.size = discSize(ns.len);
                o.alignment = o.size;
                flat[0] = .i32;
                n = 1;
            },
            .variant => |cs| {
                o.nodes +|= @intCast(cs.len);
                n = 1;
                for (cs) |x| if (x.ty) |ty| {
                    n = d.payload(&o, &flat, n, ty);
                };
                flat[0] = .i32;
                try finishVariant(r, &o, cs.len);
            },
            .option => |x| {
                n = d.payload(&o, &flat, 1, x);
                flat[0] = .i32;
                try finishVariant(r, &o, 2);
            },
            .result => |x| {
                n = 1;
                if (x.ok) |ty| n = d.payload(&o, &flat, n, ty);
                if (x.err) |ty| n = d.payload(&o, &flat, n, ty);
                flat[0] = .i32;
                try finishVariant(r, &o, 2);
            },
        }
        const size = std.mem.alignForward(u32, o.size, o.alignment);
        if (size >= max_size) return invalid(r, "the type is too large");
        o.size = size;
        if (o.nodes > max_nodes) return unsupported(r, "a type of more than 10,000 parts");
        if (o.depth > max_depth) return unsupported(r, "a type with more than 100 levels");
        o.flat = try d.a.dupe(ValType, flat[0..n]);
        switch (kind) {
            .@"enum" => |ns| if (ns.len > few_names) for (ns, 0..) |s, i| try o.index.put(d.a, s, @intCast(i)),
            .variant => |cs| if (cs.len > few_names) for (cs, 0..) |x, i| try o.index.put(d.a, x.name, @intCast(i)),
            else => {},
        }
        return o;
    }

    /// The payload of a case: the largest size and alignment, and the flat
    /// types of all cases after the number of the case, joined.
    fn payload(d: *Decoder, o: *Def, flat: *[max_flat_params + 1]ValType, count: usize, ty: Ty) usize {
        const p = d.part(o, ty);
        o.size = @max(o.size, p.size);
        o.alignment = @max(o.alignment, p.alignment);
        var n = count;
        for (p.flat, 1..) |x, i| {
            if (i >= flat.len) break;
            if (i < n) {
                flat[i] = joinType(flat[i], x);
            } else {
                flat[i] = x;
                n = i + 1;
            }
        }
        return n;
    }

    fn valType(r: *Reader, scope: *const Scope) Error!Ty {
        const v = try r.signed(33);
        if (v >= 0) {
            if (v >= scope.items.len) return invalid(r, "unknown type");
            return switch (scope.items[@intCast(v)]) {
                .val => |x| x,
                else => invalid(r, "the type is not the type of a value"),
            };
        }
        return try primType(r, v + 0x80) orelse r.fail("malformed value type");
    }

    fn optValType(r: *Reader, scope: *const Scope) Error!?Ty {
        return switch (try r.byte()) {
            0 => null,
            1 => try valType(r, scope),
            else => r.fail("malformed option"),
        };
    }

    fn fields(d: *Decoder, r: *Reader, scope: *const Scope) Error![]const Field {
        const n = try r.u32_();
        const out = try r.list(d.a, Field, n);
        var names: Names = .empty;
        for (out) |*f| f.* = .{ .name = try d.label(r, &names), .ty = try valType(r, scope) };
        try r.whole(out, n);
        return out;
    }

    fn labels(d: *Decoder, r: *Reader) Error![]const []const u8 {
        const n = try r.u32_();
        const out = try r.list(d.a, []const u8, n);
        var names: Names = .empty;
        for (out) |*s| s.* = try d.label(r, &names);
        try r.whole(out, n);
        if (n == 0) return invalid(r, "a type with no names");
        return out;
    }

    /// One type of the type section, or of an instance type.
    fn typeDef(d: *Decoder, r: *Reader, scope: *const Scope) Error!TypeRef {
        const at = r.pos;
        const code = try r.byte();
        const kind: Kind = switch (code) {
            0x72 => blk: {
                const fs = try d.fields(r, scope);
                if (fs.len == 0) return invalid(r, "a record with no fields");
                break :blk .{ .record = fs };
            },
            0x71 => blk: {
                const n = try r.u32_();
                const out = try r.list(d.a, Case, n);
                var names: Names = .empty;
                for (out) |*x| {
                    x.* = .{ .name = try d.label(r, &names), .ty = try optValType(r, scope) };
                    if (try r.byte() != 0) return r.fail("malformed variant");
                }
                try r.whole(out, n);
                if (n == 0) return invalid(r, "a variant with no cases");
                break :blk .{ .variant = out };
            },
            0x70 => .{ .list = try valType(r, scope) },
            0x6f => blk: {
                const n = try r.u32_();
                const out = try r.list(d.a, Ty, n);
                for (out) |*x| x.* = try valType(r, scope);
                try r.whole(out, n);
                if (n == 0) return invalid(r, "a tuple with no values");
                break :blk .{ .tuple = out };
            },
            0x6e => blk: {
                const ns = try d.labels(r);
                if (ns.len > 32) return invalid(r, "more than 32 flags");
                break :blk .{ .flags = ns };
            },
            0x6d => .{ .@"enum" = try d.labels(r) },
            0x6b => .{ .option = try valType(r, scope) },
            0x6a => .{ .result = .{ .ok = try optValType(r, scope), .err = try optValType(r, scope) } },
            0x40 => return .{ .func = try d.funcType(r, scope) },
            0x42 => {
                if (scope != &d.types) return unsupported(r, "an instance inside an instance");
                return .{ .inst = try d.instType(r) };
            },
            0x41 => return unsupported(r, "a component inside a component"),
            0x43 => return unsupported(r, "an async function"),
            0x3f, 0x69, 0x68 => return unsupported(r, "a resource"),
            0x66, 0x65 => return unsupported(r, "a stream or a future"),
            0x67 => return unsupported(r, "a list of a fixed length"),
            0x63 => return unsupported(r, "a map"),
            0x62 => return unsupported(r, "a union"),
            else => {
                r.pos = at;
                return .{ .val = try primType(r, try r.byte()) orelse return r.fail("malformed type") };
            },
        };
        return .{ .val = try d.intern(r, kind) };
    }

    fn funcType(d: *Decoder, r: *Reader, scope: *const Scope) Error!u32 {
        const params = try d.fields(r, scope);
        const result: ?Ty = switch (try r.byte()) {
            0 => try valType(r, scope),
            1 => blk: {
                if (try r.byte() != 0) return r.fail("malformed result of a function");
                break :blk null;
            },
            else => return r.fail("malformed result of a function"),
        };
        var key: std.ArrayList(u8) = .empty;
        try key.append(d.t, 0xff);
        for (params) |f| try putNamed(d.t, &key, f.name, f.ty);
        try putInt(d.t, &key, none);
        try putInt(d.t, &key, result orelse none);
        if (d.interned.get(key.items)) |id| return id;
        var o: Def = .{ .kind = undefined, .size = 0, .alignment = 1, .flat = &.{} };
        var flat: [max_flat_params + 1]ValType = undefined;
        var n: usize = 0;
        const offsets = try d.a.alloc(u32, params.len);
        for (params, offsets) |f, *at| {
            at.* = place(&o, d.part(&o, f.ty)) orelse return invalid(r, "the type is too large");
            n = join(&flat, n, d.c.defs.items[f.ty].flat);
        }
        if (o.nodes > max_nodes) return unsupported(r, "a type of more than 10,000 parts");
        try d.c.funcs.append(d.a, .{ .params = params, .result = result, .flat = try d.a.dupe(ValType, flat[0..n]), .offsets = offsets, .size = std.mem.alignForward(u32, o.size, o.alignment), .alignment = o.alignment });
        const id: u32 = @intCast(d.c.funcs.items.len - 1);
        try d.interned.put(d.t, key.items, id);
        return id;
    }

    fn instType(d: *Decoder, r: *Reader) Error!u32 {
        var scope: Scope = .empty;
        var out: TypeItems = .empty;
        var names: Names = .empty;
        for (0..try r.u32_()) |_| switch (try r.byte()) {
            0 => return unsupported(r, "a core type"),
            1 => try scope.append(d.t, try d.typeDef(r, &scope)),
            2 => {
                if (try r.byte() != 3) return unsupported(r, "an alias in a type of an instance that is no type");
                if (try r.byte() != 2) return invalid(r, "unknown instance");
                const outer = try r.u32_();
                const i = try r.u32_();
                const from = switch (outer) {
                    0 => &scope,
                    1 => &d.types,
                    else => return invalid(r, "unknown outer component"),
                };
                if (i >= from.items.len) return invalid(r, "unknown type");
                try scope.append(d.t, from.items[i]);
            },
            4 => {
                const nm = try d.externName(r, &names);
                switch (try externType(r)) {
                    .func => |i| {
                        const ref = try typeAt(r, &scope, i);
                        if (ref != .func) return invalid(r, "the type is not the type of a function");
                        try out.put(d.t, nm, .{ .func = ref.func });
                    },
                    .type => |i| {
                        const ref = try typeAt(r, &scope, i);
                        try scope.append(d.t, ref);
                        try out.put(d.t, nm, .{ .type = ref });
                    },
                    .inst => return unsupported(r, "an instance inside an instance"),
                }
            },
            else => return r.fail("malformed type of an instance"),
        };
        try d.inst_types.append(d.t, out);
        return @intCast(d.inst_types.items.len - 1);
    }

    // ---- Imports and exports ----

    fn hostImport(d: *Decoder, r: *Reader, module: []const u8, nm: []const u8, ty: u32) Error!Func {
        if (d.c.imports.items.len >= max_imports) return unsupported(r, "more than 10,000 imported functions");
        try d.c.imports.append(d.a, .{ .module = module, .name = nm, .type = ty });
        return .{ .type = ty, .src = .{ .import = @intCast(d.c.imports.items.len - 1) } };
    }

    fn import(d: *Decoder, r: *Reader) Error!void {
        const nm = try d.externName(r, &d.import_names);
        switch (try externType(r)) {
            .func => |i| {
                const ref = try typeAt(r, &d.types, i);
                if (ref != .func) return invalid(r, "the type is not the type of a function");
                if (!isLabel(nm)) return invalid(r, "malformed name of a function");
                try d.funcs.append(d.t, try d.hostImport(r, "", nm, ref.func));
            },
            .type => |i| try d.types.append(d.t, try typeAt(r, &d.types, i)),
            .inst => |i| {
                const ref = try typeAt(r, &d.types, i);
                if (ref != .inst) return invalid(r, "the type is not the type of an instance");
                const from = d.inst_types.items[ref.inst];
                d.links += from.count();
                if (d.links > max_links) return unsupported(r, "more than 100,000 links");
                var items: Items = .empty;
                for (from.keys(), from.values()) |k, v| try items.put(d.t, k, switch (v) {
                    .func => |ty| .{ .func = try d.hostImport(r, nm, k, ty) },
                    .type => |x| .{ .type = x },
                });
                try d.insts.append(d.t, items);
            },
        }
    }

    fn exportItem(d: *Decoder, r: *Reader) Error!void {
        const nm = try d.externName(r, &d.export_names);
        const s = try r.byte();
        if (s == 5 or s == 4 or s == 0) return unsupported(r, "an exported interface");
        if (s != 1 and s != 3) return r.fail("malformed sort");
        const i = try r.u32_();
        const has_type = switch (try r.byte()) {
            0 => false,
            1 => true,
            else => return r.fail("malformed option"),
        };
        const want: ?ExternType = if (has_type) try externType(r) else null;
        if (s == 1) {
            const f = try pick(Func, r, d.funcs.items, i, "unknown function");
            if (want) |w| {
                if (w != .func) return invalid(r, "the export has another type");
                const ref = try typeAt(r, &d.types, w.func);
                if (ref != .func or ref.func != f.type) return invalid(r, "the export has another type");
            }
            if (f.src == .import) return unsupported(r, "an export of an import");
            if (!isLabel(nm)) return invalid(r, "malformed name of a function");
            try d.funcs.append(d.t, f);
            try d.c.exports.append(d.a, .{ .name = nm, .func = f });
        } else {
            const x = try typeAt(r, &d.types, i);
            if (want) |w| {
                if (w != .type) return invalid(r, "the export has another type");
                if (!std.meta.eql(x, try typeAt(r, &d.types, w.type))) return invalid(r, "the export has another type");
            }
            try d.types.append(d.t, x);
        }
    }

    fn alias(d: *Decoder, r: *Reader) Error!void {
        const s = try r.byte();
        const core: u8 = if (s == 0) try r.byte() else 0;
        switch (try r.byte()) {
            0 => {
                const inst = try pick(Items, r, d.insts.items, try r.u32_(), "unknown instance");
                const item = inst.get(try r.name()) orelse return invalid(r, "the instance has no such export");
                if (s == 1 and item == .func) {
                    try d.funcs.append(d.t, item.func);
                } else if (s == 3 and item == .type) {
                    try d.types.append(d.t, item.type);
                } else return invalid(r, "the export of the instance has another sort");
            },
            1 => {
                if (s != 0) return r.fail("malformed alias");
                const i = try r.u32_();
                try d.addCore(r, core, try d.coreExport(r, i, try r.name()));
            },
            2 => {
                if (try r.u32_() != 0) return invalid(r, "unknown outer component");
                const i = try r.u32_();
                if (s != 3) return unsupported(r, "an outer alias that is no type");
                try d.types.append(d.t, try typeAt(r, &d.types, i));
            },
            else => return r.fail("malformed alias"),
        }
    }

    // ---- Core modules and instances ----

    fn coreModule(d: *Decoder, r: *Reader, start: usize) Error!void {
        if (d.c.modules.items.len >= max_made) return unsupported(r, "more than 1,000 core modules");
        try d.c.modules.ensureUnusedCapacity(d.a, 1);
        const m = mod.decode(d.c.gpa, r.bytes, r.diag) catch |e| {
            if (e != error.OutOfMemory) r.diag.offset += start;
            return e;
        };
        d.c.modules.appendAssumeCapacity(m);
        r.pos = r.bytes.len;
        var names: std.StringHashMapUnmanaged(u32) = .empty;
        for (m.exports, 0..) |e, i| try names.put(d.t, e.name, @intCast(i));
        try d.by_name.append(d.t, names);
    }

    /// The export `nm` of the core instance `i`.
    fn coreExport(d: *Decoder, r: *Reader, i: u32, nm: []const u8) Error!CoreItem {
        if (i >= d.core_insts.items.len) return invalid(r, "unknown core instance");
        return try d.coreFind(&d.core_insts.items[i], nm) orelse invalid(r, "the core instance has no such export");
    }

    fn coreFind(d: *Decoder, inst: *const CoreInst, nm: []const u8) Error!?CoreItem {
        const k = switch (inst.*) {
            .items => |*items| return items.get(nm),
            .made => |k| k,
        };
        const mi = d.c.made.items[k].module;
        const m = d.c.modules.items[mi];
        const p: Place = .{ .inst = k, .at = d.by_name.items[mi].get(nm) orelse return null };
        const e = m.exports[p.at];
        return switch (e.kind) {
            .func => blk: {
                const t = m.funcType(e.index);
                break :blk .{ .func = .{ .params = t.params, .results = t.results, .src = .{ .place = p } } };
            },
            .table => .{ .table = p },
            .mem => .{ .mem = p },
            .global => .{ .global = p },
            .tag => .{ .tag = p },
        };
    }

    fn addCore(d: *Decoder, r: *Reader, s: u8, item: CoreItem) Error!void {
        const kind = try coreSort(r, s);
        if (kind != @as(mod.ExternKind, item)) return invalid(r, "the core export has another sort");
        switch (item) {
            .func => |x| try d.core_funcs.append(d.t, x),
            .table => |x| try d.tables.append(d.t, x),
            .mem => |x| try d.mems.append(d.t, x),
            .global => |x| try d.globals.append(d.t, x),
            .tag => |x| try d.tags.append(d.t, x),
        }
    }

    fn coreInst(d: *Decoder, r: *Reader) Error!void {
        if (d.core_insts.items.len >= max_made) return unsupported(r, "more than 1,000 core instances");
        switch (try r.byte()) {
            0 => {
                const mi = try r.u32_();
                if (mi >= d.c.modules.items.len) return invalid(r, "unknown core module");
                const m = d.c.modules.items[mi];
                var args: std.StringHashMapUnmanaged(u32) = .empty;
                for (0..try r.u32_()) |_| {
                    const word = try r.name();
                    if (args.contains(word)) return invalid(r, "an argument is there two times");
                    if (try r.byte() != 0x12) return r.fail("malformed argument of a core instance");
                    const inst = try r.u32_();
                    if (inst >= d.core_insts.items.len) return invalid(r, "unknown core instance");
                    try args.put(d.t, word, inst);
                }
                d.links += m.imports.len;
                if (d.links > max_links) return unsupported(r, "more than 100,000 links");
                const items = try d.a.alloc(CoreItem, m.imports.len);
                for (m.imports, items) |imp, *o| {
                    const from = args.get(imp.module) orelse return invalid(r, "a core module misses an import");
                    o.* = try d.coreFind(&d.core_insts.items[from], imp.name) orelse return invalid(r, "a core module misses an import");
                    if (@as(mod.ExternKind, o.*) != @as(mod.ExternKind, imp.desc)) return invalid(r, "an import of a core module has another type");
                    if (imp.desc == .func) {
                        const t = &m.types[imp.desc.func];
                        const same = switch (o.func.src) {
                            .lower => sameTypes(t.params, o.func.params) and sameTypes(t.results, o.func.results),
                            .place => |p| blk: {
                                const from_m = d.c.modules.items[d.c.made.items[p.inst].module];
                                break :blk from_m.types[from_m.func_types[from_m.exports[p.at].index]].subOf(t);
                            },
                        };
                        if (!same) return invalid(r, "an import of a core module has another type");
                    }
                }
                try d.c.made.append(d.a, .{ .module = mi, .imports = items });
                try d.core_insts.append(d.t, .{ .made = @intCast(d.c.made.items.len - 1) });
            },
            1 => {
                var items: std.StringHashMapUnmanaged(CoreItem) = .empty;
                for (0..try r.u32_()) |_| {
                    const word = try d.t.dupe(u8, try r.name());
                    if (items.contains(word)) return invalid(r, "an export is there two times");
                    const kind = try coreSort(r, try r.byte());
                    const i = try r.u32_();
                    const item: CoreItem = switch (kind) {
                        .func => .{ .func = try pick(CoreFunc, r, d.core_funcs.items, i, "unknown core function") },
                        .table => .{ .table = try pick(Place, r, d.tables.items, i, "unknown core table") },
                        .mem => .{ .mem = try pick(Place, r, d.mems.items, i, "unknown core memory") },
                        .global => .{ .global = try pick(Place, r, d.globals.items, i, "unknown core global") },
                        .tag => .{ .tag = try pick(Place, r, d.tags.items, i, "unknown core tag") },
                    };
                    try items.put(d.t, word, item);
                }
                try d.core_insts.append(d.t, .{ .items = items });
            },
            else => return r.fail("malformed core instance"),
        }
    }

    // ---- The canonical ABI ----

    fn options(d: *Decoder, r: *Reader) Error!Options {
        var o: Options = .{};
        var seen: u8 = 0;
        for (0..try r.u32_()) |_| {
            const code = try r.byte();
            if (code > 7) return r.fail("malformed option of the canonical ABI");
            // The three text encodings are one option.
            const bit = @as(u8, 1) << @intCast(if (code < 3) 0 else code);
            if (seen & bit != 0) return invalid(r, "an option of the canonical ABI is there two times");
            seen |= bit;
            switch (code) {
                0 => {},
                1, 2 => return unsupported(r, "a text encoding other than UTF-8"),
                3 => {
                    const p = try pick(Place, r, d.mems.items, try r.u32_(), "unknown core memory");
                    const m = d.c.modules.items[d.c.made.items[p.inst].module];
                    const l = m.mems[m.exports[p.at].index];
                    if (l.is64 or l.shared) return unsupported(r, "a shared memory or a memory of 64 bits");
                    o.mem = p;
                },
                4 => {
                    o.realloc = try d.ownFunc(r);
                    if (!sameTypes(o.realloc.?.params, &.{ .i32, .i32, .i32, .i32 }) or !sameTypes(o.realloc.?.results, &.{.i32})) return invalid(r, "the realloc function has another type");
                },
                5 => o.post = try d.ownFunc(r),
                else => return unsupported(r, "an async function"),
            }
        }
        if (o.realloc != null and o.mem == null) return invalid(r, "a realloc function with no memory");
        return o;
    }

    /// A core function that a core instance exports. A lowered import has no
    /// `Place`, so it cannot be the function of a lift or of an option.
    fn ownFunc(d: *Decoder, r: *Reader) Error!CoreFunc {
        const f = try pick(CoreFunc, r, d.core_funcs.items, try r.u32_(), "unknown core function");
        if (f.src != .place) return unsupported(r, "an import in the place of a function of the component");
        return f;
    }

    fn canon(d: *Decoder, r: *Reader) Error!void {
        const code = try r.byte();
        if (code > 1) return unsupported(r, "a resource, a stream, or an async function");
        if (try r.byte() != 0) return r.fail("malformed canonical function");
        if (code == 0) {
            const core = try d.ownFunc(r);
            const o = try d.options(r);
            const ref = try typeAt(r, &d.types, try r.u32_());
            if (ref != .func) return invalid(r, "the type is not the type of a function");
            const f = d.c.funcs.items[ref.func];
            const params: []const ValType = if (f.flat.len > max_flat_params) &.{.i32} else f.flat;
            const res = d.resultOf(f);
            const results: []const ValType = if (res.flat.len > max_flat_results) &.{.i32} else res.flat;
            if (!sameTypes(core.params, params) or !sameTypes(core.results, results)) return invalid(r, "the core function has another type than its lifted type");
            if ((d.pointers(f) or f.flat.len > max_flat_params) and o.realloc == null) return invalid(r, "the option realloc is missing");
            if ((res.pointers or res.flat.len > max_flat_results) and o.mem == null) return invalid(r, "the option memory is missing");
            if (o.post) |p| if (!sameTypes(p.params, results) or p.results.len != 0) return invalid(r, "the post-return function has another type");
            try d.funcs.append(d.t, .{ .type = ref.func, .src = .{ .lift = .{ .core = core, .opts = o } } });
            return;
        }
        const func = try pick(Func, r, d.funcs.items, try r.u32_(), "unknown function");
        const o = try d.options(r);
        if (func.src != .import) return unsupported(r, "a lowered function of the component itself");
        if (o.post != null) return invalid(r, "a post-return function of a lowered function");
        const f = d.c.funcs.items[func.type];
        const res = d.resultOf(f);
        var params: [max_flat_params + 1]ValType = undefined;
        var n: usize = 0;
        if (f.flat.len > max_flat_params) {
            params[0] = .i32;
            n = 1;
        } else {
            @memcpy(params[0..f.flat.len], f.flat);
            n = f.flat.len;
        }
        const in_memory = res.flat.len > max_flat_results;
        if (in_memory) {
            params[n] = .i32;
            n += 1;
        }
        if ((d.pointers(f) or f.flat.len > max_flat_params or in_memory) and o.mem == null) return invalid(r, "the option memory is missing");
        if (res.pointers and o.realloc == null) return invalid(r, "the option realloc is missing");
        const lower: Lower = .{
            .import = func.src.import,
            .opts = o,
            .params = try d.a.dupe(ValType, params[0..n]),
            .results = if (in_memory) &.{} else res.flat,
        };
        try d.c.lowers.append(d.a, lower);
        try d.core_funcs.append(d.t, .{ .params = lower.params, .results = lower.results, .src = .{ .lower = @intCast(d.c.lowers.items.len - 1) } });
    }

    fn pointers(d: *Decoder, f: FuncDef) bool {
        for (f.params) |p| if (d.c.defs.items[p.ty].pointers) return true;
        return false;
    }

    fn resultOf(d: *Decoder, f: FuncDef) struct { flat: []const ValType, pointers: bool } {
        const ty = f.result orelse return .{ .flat = &.{}, .pointers = false };
        const def = d.c.defs.items[ty];
        return .{ .flat = def.flat, .pointers = def.pointers };
    }

    fn sections(d: *Decoder, input: []const u8, diag: *mod.Diag) Error!void {
        var r: Reader = .{ .bytes = input, .diag = diag };
        if (!isComponent(input)) return r.fail("the bytes do not begin as a component");
        r.pos = preamble.len;
        while (try nextSection(&r)) |x| {
            var s = x.body;
            switch (x.id) {
                0 => {
                    _ = try s.name();
                    continue;
                },
                1 => {
                    try d.coreModule(&s, x.start);
                    continue;
                },
                3 => return unsupported(&s, "a core type"),
                4 => return unsupported(&s, "a component inside a component"),
                5 => return unsupported(&s, "an instance of a component"),
                9 => return unsupported(&s, "a start function"),
                2, 6, 7, 8, 10, 11 => {},
                else => return r.fail("malformed section id"),
            }
            for (0..try s.u32_()) |_| switch (x.id) {
                2 => try d.coreInst(&s),
                6 => try d.alias(&s),
                7 => try d.types.append(d.t, try d.typeDef(&s, &d.types)),
                8 => try d.canon(&s),
                10 => try d.import(&s),
                11 => try d.exportItem(&s),
                else => unreachable,
            };
            if (!s.eof()) return s.fail("section size mismatch");
        }
    }
};

// ---- Parts with no state ----

/// The number of "no type" in a key.
const none: u32 = 0xffff_ffff;

fn putInt(t: Allocator, key: *std.ArrayList(u8), n: u32) Allocator.Error!void {
    try key.appendSlice(t, std.mem.asBytes(&n));
}

fn putNamed(t: Allocator, key: *std.ArrayList(u8), nm: []const u8, ty: ?Ty) Allocator.Error!void {
    try putInt(t, key, @intCast(nm.len));
    try key.appendSlice(t, nm);
    try putInt(t, key, ty orelse none);
}

fn invalid(r: *Reader, msg: []const u8) Error {
    r.diag.* = .{ .msg = msg, .offset = r.base + r.pos };
    return error.Invalid;
}

fn unsupported(r: *Reader, msg: []const u8) Error {
    r.diag.* = .{ .msg = msg, .offset = r.base + r.pos };
    return error.Unsupported;
}

fn pick(comptime T: type, r: *Reader, items: []const T, i: u32, msg: []const u8) Error!T {
    if (i >= items.len) return invalid(r, msg);
    return items[i];
}

fn typeAt(r: *Reader, scope: *const Scope, i: u32) Error!TypeRef {
    return pick(TypeRef, r, scope.items, i, "unknown type");
}

fn sameTypes(x: []const ValType, y: []const ValType) bool {
    return std.mem.eql(ValType, x, y);
}

/// The primitive type of a byte, or null for another byte.
fn primType(r: *Reader, code: i64) Error!?Ty {
    const p: Prim = switch (code) {
        0x7f => .bool,
        0x7e => .s8,
        0x7d => .u8,
        0x7c => .s16,
        0x7b => .u16,
        0x7a => .s32,
        0x79 => .u32,
        0x78 => .s64,
        0x77 => .u64,
        0x76 => .f32,
        0x75 => .f64,
        0x74 => .char,
        0x73 => .string,
        0x64 => return unsupported(r, "an error context"),
        else => return null,
    };
    return @backingInt(p);
}

fn coreSort(r: *Reader, s: u8) Error!mod.ExternKind {
    return switch (s) {
        0 => .func,
        1 => .table,
        2 => .mem,
        3 => .global,
        4 => .tag,
        0x10, 0x11, 0x12 => unsupported(r, "a core module or a core type as a value"),
        else => r.fail("malformed core sort"),
    };
}

/// Puts the part `p` after the bytes of `o`. The result is its offset, or
/// null past the largest size.
fn place(o: *Def, p: *const Def) ?u32 {
    const at = std.mem.alignForward(u32, o.size, p.alignment);
    o.size = at + p.size;
    o.alignment = @max(o.alignment, p.alignment);
    return if (o.size < max_size) at else null;
}

/// Adds the flat types `more` after the first `n`, up to 17.
fn join(flat: *[max_flat_params + 1]ValType, n: usize, more: []const ValType) usize {
    const k = @min(more.len, flat.len - n);
    @memcpy(flat[n .. n + k], more[0..k]);
    return n + k;
}

/// The core type that holds a value of both types.
fn joinType(x: ValType, y: ValType) ValType {
    if (x == y) return x;
    if ((x == .i32 or x == .f32) and (y == .i32 or y == .f32)) return .i32;
    return .i64;
}

/// The bytes of the number of a case.
pub fn discSize(cases: usize) u32 {
    return if (cases <= 1 << 8) 1 else if (cases <= 1 << 16) 2 else 4;
}

/// `o.size` and `o.alignment` have the payload: adds the number of the case
/// before it.
fn finishVariant(r: *Reader, o: *Def, cases: usize) Error!void {
    const disc = discSize(cases);
    o.payload = std.mem.alignForward(u32, disc, o.alignment);
    const size = o.payload + o.size;
    if (size >= max_size) return invalid(r, "the type is too large");
    o.size = size;
    o.alignment = @max(o.alignment, disc);
}

const ExternType = union(enum) { func: u32, type: u32, inst: u32 };

/// The type of an import or of an export of an instance type.
fn externType(r: *Reader) Error!ExternType {
    return switch (try r.byte()) {
        0 => unsupported(r, "an import of a core module"),
        1 => .{ .func = try r.u32_() },
        2 => unsupported(r, "an import of a value"),
        3 => switch (try r.byte()) {
            0 => .{ .type = try r.u32_() },
            1 => unsupported(r, "a resource"),
            else => r.fail("malformed bound of a type"),
        },
        4 => unsupported(r, "an import of a component"),
        5 => .{ .inst = try r.u32_() },
        else => r.fail("malformed type of an import"),
    };
}

fn rawExternName(r: *Reader) Error![]const u8 {
    const form = try r.byte();
    if (form > 2) return r.fail("malformed name");
    const s = try r.name();
    if (form == 2) for (0..try r.u32_()) |_| {
        _ = try r.byte();
        _ = try r.take(try r.u32_());
    };
    return s;
}

/// A label: words of letters and digits with one hyphen between them. A
/// word has letters of one case, and the first one begins with a letter.
fn isLabel(s: []const u8) bool {
    if (s.len == 0 or !std.ascii.isAlphabetic(s[0])) return false;
    var it = std.mem.splitScalar(u8, s, '-');
    while (it.next()) |w| {
        if (w.len == 0) return false;
        var lower = false;
        var upper = false;
        for (w) |ch| switch (ch) {
            'a'...'z' => lower = true,
            'A'...'Z' => upper = true,
            '0'...'9' => {},
            else => return false,
        };
        if (lower and upper) return false;
    }
    return true;
}

/// The name of an interface: `namespace:package/interface@version`.
fn isInterface(s: []const u8) bool {
    const colon = std.mem.indexOfScalar(u8, s, ':') orelse return false;
    if (!isLabel(s[0..colon])) return false;
    const rest = s[colon + 1 ..];
    const slash = std.mem.indexOfScalar(u8, rest, '/') orelse return false;
    if (!isLabel(rest[0..slash])) return false;
    const last = rest[slash + 1 ..];
    const v = std.mem.indexOfScalar(u8, last, '@') orelse return isLabel(last);
    if (!isLabel(last[0..v]) or v + 1 == last.len) return false;
    for (last[v + 1 ..]) |ch| if (!std.ascii.isAlphanumeric(ch) and ch != '.' and ch != '-' and ch != '+') return false;
    return true;
}

const Section = struct { id: u8, start: usize, body: Reader };

fn nextSection(r: *Reader) Error!?Section {
    if (r.eof()) return null;
    const id = try r.byte();
    const size = try r.u32_();
    const start = r.pos;
    const body = try r.take(size);
    return .{ .id = id, .start = start, .body = .{ .bytes = body, .diag = r.diag, .base = start } };
}

/// Decodes and checks a component. The bytes are not needed after it.
pub fn decode(gpa: Allocator, input: []const u8, diag: *mod.Diag) Error!*Component {
    const c = try gpa.create(Component);
    c.* = .{ .gpa = gpa, .arena = .init(gpa) };
    errdefer c.deinit();
    var tmp: std.heap.ArenaAllocator = .init(gpa);
    defer tmp.deinit();
    var d: Decoder = .{ .c = c, .a = c.arena.allocator(), .t = tmp.allocator() };
    var r: Reader = .{ .bytes = "", .diag = diag };
    for (prims, 0..) |p, i| std.debug.assert(try d.intern(&r, .{ .prim = p }) == i);
    try d.sections(input, diag);
    return c;
}

/// The names of the WASI interfaces that a component imports, for the
/// message of a component that `decode` does not read. The list ends at the
/// first damaged byte.
pub fn wasiNames(a: Allocator, input: []const u8) Allocator.Error![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var diag: mod.Diag = .{};
    if (!isComponent(input)) return &.{};
    var r: Reader = .{ .bytes = input, .diag = &diag, .pos = preamble.len };
    while (nextSection(&r) catch null) |x| {
        if (x.id != 10) continue;
        var s = x.body;
        const n = s.u32_() catch break;
        for (0..n) |_| {
            const nm = rawExternName(&s) catch break;
            if (std.mem.startsWith(u8, nm, "wasi:") and isInterface(nm)) try out.append(a, nm);
            _ = externType(&s) catch break;
        }
    }
    return out.items;
}
