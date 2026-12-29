//! The store, the instances, and the interpreter of the wasm engine.
//!
//! A `Store` holds the functions, tables, memories, and globals of its
//! instances, as in the abstract machine of the specification. A
//! function has an address: its index in `Store.funcs`. A reference of
//! a function is the address plus 1, and 0 is the null reference. An
//! external reference is the value of the host plus 1.
//!
//! The interpreter runs the internal code of `module.zig`. It keeps
//! the values of all frames on one stack of 64-bit slots: the locals of
//! a frame first, then its operands. A call to a wasm function puts no
//! frame on the native stack. A call has the arguments on top of the
//! stack, and they become the first locals of the new frame. A return
//! moves the results to the start of the frame. A call of a host
//! function copies the arguments out, so the host function can call
//! into the store again, and the stack can grow.
//!
//! Limits: each call, each pass of a loop, and each 64 instructions with
//! no other unit between them use one compute unit from `Store.units`, and
//! the work of a bulk instruction uses one unit for each 4,096 bytes or
//! elements. A memory grows only when `grow_hook`
//! accepts the new bytes. The count of frames and the count of stack
//! slots have a maximum, and a deeper call traps.
//!
//! Exceptions: `throw` keeps the values of the exception in
//! `Store.exns` and unwinds. The innermost handler of the function whose
//! range has the pc and whose clause matches the tag takes it: its values
//! go to the height of the target label, as with a branch. Else the frame
//! goes and the search goes on in the caller, up to the frame where the
//! run began. A trap does not unwind to a handler.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Allocator = std.mem.Allocator;
const mod = @import("module.zig");
const Module = mod.Module;
const ValType = mod.ValType;
const FuncType = mod.FuncType;
const Ins = mod.Ins;
const op = mod.op;
const jit = @import("jit.zig");
const shared_mem = @import("shared_mem.zig");
const guard = @import("guard.zig");
const cont = @import("cont.zig");

pub const Trap = error{
    Unreachable,
    DivByZero,
    IntOverflow,
    InvalidConversion,
    OutOfBoundsMemory,
    OutOfBoundsTable,
    UndefinedElement,
    UninitializedElement,
    IndirectCallMismatch,
    NullFunctionReference,
    NullReference,
    NullStruct,
    NullArray,
    NullI31,
    OutOfBoundsArray,
    UnalignedAtomic,
    ExpectedShared,
    NullContinuation,
    ContinuationConsumed,
    UnhandledTag,
    TooManyContinuations,
    CastFailure,
    /// A struct or an array would pass the memory limit of the host.
    MemoryLimit,
    StackExhausted,
    ComputeLimit,
    /// A call into the store from `MoreUnits.give`, while a function waits
    /// for its units.
    AskingForUnits,
    InstanceDeleted,
    /// A WASI program called `proc_exit`; `Store.exit_code` has the code.
    Exit,
    /// A wasm exception that no handler caught; `Store.pending` has it.
    Exception,
    /// `throw_ref` of a null reference.
    NullExnRef,
};

pub const Error = Trap || error{
    OutOfMemory,
    /// A host function failed. The host keeps its own error.
    HostError,
};

/// The text of a trap, as the spec tests write it.
pub fn trapText(e: anyerror) []const u8 {
    return switch (e) {
        error.Unreachable => "unreachable",
        error.DivByZero => "integer divide by zero",
        error.IntOverflow => "integer overflow",
        error.InvalidConversion => "invalid conversion to integer",
        error.OutOfBoundsMemory => "out of bounds memory access",
        error.OutOfBoundsTable => "out of bounds table access",
        error.UndefinedElement => "undefined element",
        error.UninitializedElement => "uninitialized element",
        error.IndirectCallMismatch => "indirect call type mismatch",
        error.NullFunctionReference => "null function reference",
        error.NullReference => "null reference",
        error.NullStruct => "null structure reference",
        error.NullArray => "null array reference",
        error.NullI31 => "null i31 reference",
        error.OutOfBoundsArray => "out of bounds array access",
        error.UnalignedAtomic => "unaligned atomic",
        error.ExpectedShared => "expected shared memory",
        error.NullContinuation => "null continuation reference",
        error.ContinuationConsumed => "continuation already consumed",
        error.UnhandledTag => "unhandled tag",
        error.TooManyContinuations => "too many continuations",
        error.CastFailure => "cast failure",
        error.MemoryLimit => "memory limit exceeded",
        error.StackExhausted => "call stack exhausted",
        error.ComputeLimit => "compute limit reached",
        error.AskingForUnits => "a call into the engine while a function waits for its compute units",
        error.InstanceDeleted => "the instance of the function is deleted",
        error.Exit => "exit",
        error.Exception => "uncaught exception",
        error.NullExnRef => "null exception reference",
        error.OutOfMemory => "out of memory",
        else => "host error",
    };
}

pub const page = 65536;

pub const Host = struct {
    ctx: ?*anyopaque,
    call: *const fn (ctx: ?*anyopaque, s: *Store, args: []const u64, results: []u64) Error!void,
};

pub const FuncInst = struct {
    type: FuncType,
    kind: union(enum) {
        wasm: struct { inst: *Instance, func: *const mod.Func },
        host: Host,
    },
};

pub const Table = struct {
    elem: ValType,
    /// The types of the module of the table, for a concrete `elem`.
    types: []const FuncType = &.{},
    refs: std.ArrayList(u64) = .empty,
    /// A table64: its addresses are i64.
    is64: bool = false,
    max: ?u64,

    /// The value of an address or a count of this table in its slot.
    pub inline fn addr(t: *const Table, x: u64) u64 {
        return if (t.is64) x else x & 0xffff_ffff;
    }
};

pub const Memory = struct {
    bytes: []u8 = &.{},
    max: u64,
    /// A memory of memory64: its addresses are i64.
    is64: bool = false,
    /// The log2 of the size of a page: 16, or 0 for pages of 1 byte.
    page_log2: u6 = 16,
    /// A shared memory of the threads. Its bytes do not move: they are
    /// the start of `room`, the bytes of its maximum size, so another
    /// thread can read them while it grows.
    shared: bool = false,
    room: []u8 = &.{},
    /// The bytes are the start of a reservation with guard pages
    /// (`guard.zig`).
    guarded: bool = false,
    /// A shared memory: the instances that hold it, the largest size in
    /// bytes in the memory limits of their stores, the lock of a grow,
    /// and the number of its handle, or 0 (`shared_mem.zig`).
    refs: std.atomic.Value(u32) = .init(1),
    cap: u64 = std.math.maxInt(u64),
    grow_lock: @import("../thread.zig").Lock = .{},
    id: u64 = 0,

    pub fn pages(m: *const Memory) u64 {
        return m.bytes.len >> m.page_log2;
    }

    /// The address of `n` bytes at `base` plus `off`, or a trap. An i32
    /// address is the low 32 bits of its slot.
    pub inline fn at(m: *const Memory, base: u64, off: u64, n: usize) Trap![*]u8 {
        const b = if (m.is64) base else base & 0xffff_ffff;
        const ea = std.math.add(u64, b, off) catch return error.OutOfBoundsMemory;
        if (ea > m.bytes.len or m.bytes.len - ea < n) return error.OutOfBoundsMemory;
        return m.bytes.ptr + @as(usize, @intCast(ea));
    }

    /// The value of an address or a count of this memory in its slot.
    pub inline fn addr(m: *const Memory, x: u64) u64 {
        return if (m.is64) x else x & 0xffff_ffff;
    }
};

/// A global. A v128 keeps its upper 64 bits in `hi`. `types` are the
/// types of its module, for a concrete reference type.
pub const Global = struct { type: mod.GlobalType, val: u64, hi: u64 = 0, types: []const FuncType = &.{} };

pub const Extern = union(mod.ExternKind) {
    func: u32,
    table: *Table,
    mem: *Memory,
    global: *Global,
    /// The address of a tag in `Store.tags`.
    tag: u32,
};

/// An exception: the address of its tag and the values of its params.
pub const Exn = struct { tag: u32, vals: []u64 };

pub const Instance = struct {
    module: *const Module,
    funcs: []u32,
    tables: []*Table,
    mems: []*Memory,
    globals: []*Global,
    /// The address of each tag in `Store.tags`, imports first.
    tags: []u32 = &.{},
    /// The references of each element segment. A drop makes it empty.
    elems: [][]const u64,
    datas: [][]const u8,
    /// True after `Store.release`.
    dead: bool = false,
    /// The inline caches of call_indirect in the JIT (`jit_rt.run`).
    jit_ic: []u64 = &.{},
    /// The count of other instances that import a part of this one.
    users: u32 = 0,
    /// The instances that this one imports from.
    deps: []*Instance = &.{},
    /// The tables, memories, and globals of this instance (not imported).
    own_tables: []*Table = &.{},
    own_mems: []*Memory = &.{},
    /// The imported shared memories, which this instance holds. An
    /// imported memory that is not shared can be freed first.
    shared_imports: std.ArrayList(*Memory) = .empty,
    own_globals: []*Global = &.{},
    /// How many of the own tables, memories, and globals are there. An
    /// instance that could not start has fewer than its lists have places.
    made_tables: usize = 0,
    made_mems: usize = 0,
    made_globals: usize = 0,
    freed: bool = false,
    /// A value for the host, such as the WASI state.
    host_data: ?*anyopaque = null,

    pub fn exportOf(inst: *const Instance, name: []const u8) ?Extern {
        const e = inst.module.findExport(name) orelse return null;
        return switch (e.kind) {
            .func => .{ .func = inst.funcs[e.index] },
            .table => .{ .table = inst.tables[e.index] },
            .mem => .{ .mem = inst.mems[e.index] },
            .global => .{ .global = inst.globals[e.index] },
            .tag => .{ .tag = inst.tags[e.index] },
        };
    }

    pub fn memory(inst: *const Instance) ?*Memory {
        return if (inst.mems.len > 0) inst.mems[0] else null;
    }
};

pub const Frame = struct { func: *const mod.Func, pc: u32, fp: usize, inst: *Instance };

pub const GrowHook = struct {
    ctx: ?*anyopaque,
    /// True when the store can take `more` bytes.
    fits: *const fn (ctx: ?*anyopaque, more: usize) bool,
    /// The bytes that the store has room for, for a shared memory.
    room: ?*const fn (ctx: ?*anyopaque) usize = null,
    /// Adds bytes to the memory count, or takes them away, with the
    /// same check as an allocation: for the bytes of a memory with guard
    /// pages, which are not an allocation of the store.
    charge: ?*const fn (ctx: ?*anyopaque, len: usize, add: bool) bool = null,
};

/// For the tests: how often the code of the JIT asked for compute units.
pub const jit_test = struct {
    pub threadlocal var asks: usize = 0;
};

/// Gives a call that runs its compute units in parts. So a program looks from
/// time to time if the call may go on, also when a loop calls nothing.
pub const MoreUnits = struct {
    ctx: ?*anyopaque,
    /// The next units, or 0 to end the call with `error.ComputeLimit`.
    give: *const fn (ctx: ?*anyopaque) u64,
    /// False when `give` has no units to give now. A call then runs in the
    /// JIT also on a processor where the JIT cannot ask (`jit.asks_for_units`
    /// is false), and stops when the units are used. Null: `give` can always
    /// have units.
    active: ?*const fn (ctx: ?*anyopaque) bool = null,
};

pub const Store = struct {
    gpa: Allocator,
    funcs: std.ArrayList(FuncInst) = .empty,
    instances: std.ArrayList(*Instance) = .empty,
    stack: []u64 = &.{},
    sp: usize = 0,
    frames: std.ArrayList(Frame) = .empty,
    /// The compute units left.
    units: *u64,
    own_units: u64 = std.math.maxInt(u64),
    /// Asked for more compute units when none are left. The interpreter
    /// asks, and the JIT of x86-64 and of arm64. A call does not use the
    /// JIT while `asksForUnits` is true.
    more_units: ?MoreUnits = null,
    /// True while `more_units.give` runs. A function of the store stands at
    /// a place where it expects no change of the store, so `invoke` and
    /// `instantiate` fail with `error.AskingForUnits`.
    asking: bool = false,
    grow_hook: ?GrowHook = null,
    exit_code: u32 = 0,
    /// The structs and arrays of the GC types (`gc.zig`).
    objs: std.ArrayList(@import("gc.zig").Obj) = .empty,
    /// The freed slots of `objs`, the bytes of objects made since the
    /// last collection, the bytes of the live objects after it, and the
    /// count of collections.
    obj_free: std.ArrayList(u32) = .empty,
    gc_new: usize = 0,
    gc_live: usize = 0,
    gc_runs: u64 = 0,
    /// The objects that Tcl holds, and the address of the instance of
    /// each (`gc.pin`).
    pins: std.AutoArrayHashMapUnmanaged(u64, usize) = .empty,
    /// References that a Zig function holds while it makes an object.
    gc_extra: []const u64 = &.{},
    /// The fiber of a continuation that runs, or the entry fiber of the
    /// run, and each fiber of the store (`cont.zig`).
    fiber: ?*cont.Fiber = null,
    fibers: std.ArrayList(*cont.Fiber) = .empty,
    live_fibers: usize = 0,
    max_frames: usize = 20_000,
    max_slots: usize = 1 << 20,
    /// The count of nested runs of the interpreter (host calls inside).
    nest: u32 = 0,
    max_nest: u32 = 100,
    /// True when calls run in the JIT code of `jit.zig`. The default is
    /// on where the JIT is supported.
    jit_on: bool = jit.supported,
    /// The lowest native stack address of the JIT frames of the outermost run.
    jit_rsp_limit: usize = 0,
    /// The reason of the last link error.
    link_msg: []const u8 = "",
    link_index: usize = 0,
    /// The type of each tag. A tag has the address of its index.
    tags: std.ArrayList(FuncType) = .empty,
    /// The exceptions that `throw` made. An `exnref` is the index plus 1,
    /// and 0 is the null reference.
    exns: std.ArrayList(Exn) = .empty,
    /// The `exnref` of the exception that unwinds now, or of the last
    /// one that left the store with `error.Exception`.
    pending: u64 = 0,
    /// The shared memories that the instances hold: how many times, and the
    /// bytes of each that count in the memory count of the store.
    shared: std.AutoHashMapUnmanaged(*Memory, struct { holds: usize, bytes: usize }) = .empty,

    pub fn init(gpa: Allocator) Store {
        var s: Store = .{ .gpa = gpa, .units = undefined };
        s.units = &s.own_units;
        return s;
    }

    /// Fixes `units` after the store moves, when it uses its own count.
    pub fn fixUnits(s: *Store) void {
        s.units = &s.own_units;
    }

    pub fn deinit(s: *Store) void {
        for (s.instances.items) |inst| {
            s.freeParts(inst);
            s.gpa.destroy(inst);
        }
        s.instances.deinit(s.gpa);
        s.shared.deinit(s.gpa);
        s.funcs.deinit(s.gpa);
        for (s.tags.items) |t| {
            s.gpa.free(t.params);
            s.gpa.free(t.key);
        }
        s.tags.deinit(s.gpa);
        for (s.exns.items) |x| s.gpa.free(x.vals);
        s.exns.deinit(s.gpa);
        s.gpa.free(s.stack);
        s.frames.deinit(s.gpa);
        @import("gc.zig").deinit(s);
        cont.deinit(s);
    }

    fn freeParts(s: *Store, inst: *Instance) void {
        if (inst.freed) return;
        inst.freed = true;
        for (inst.own_tables[0..inst.made_tables]) |t| {
            t.refs.deinit(s.gpa);
            s.gpa.destroy(t);
        }
        for (inst.shared_imports.items) |m| s.dropShared(m);
        inst.shared_imports.deinit(s.gpa);
        for (inst.own_mems[0..inst.made_mems]) |m| {
            if (m.shared) {
                s.dropShared(m);
                continue;
            }
            s.freeBytes(m);
            s.gpa.destroy(m);
        }
        for (inst.own_globals[0..inst.made_globals]) |g| s.gpa.destroy(g);
        for (inst.elems) |e| s.gpa.free(e);
        s.gpa.free(inst.elems);
        s.gpa.free(inst.datas);
        s.gpa.free(inst.jit_ic);
        s.gpa.free(inst.funcs);
        s.gpa.free(inst.tables);
        s.gpa.free(inst.mems);
        s.gpa.free(inst.globals);
        s.gpa.free(inst.tags);
        s.gpa.free(inst.own_tables);
        s.gpa.free(inst.own_mems);
        s.gpa.free(inst.own_globals);
        s.gpa.free(inst.deps);
        inst.funcs = &.{};
        inst.tables = &.{};
        inst.mems = &.{};
        inst.globals = &.{};
        inst.tags = &.{};
        inst.elems = &.{};
        inst.datas = &.{};
    }

    /// Marks an instance dead. Its memory goes back when no other
    /// instance imports from it. A call of one of its functions then traps.
    pub fn release(s: *Store, inst: *Instance) void {
        if (inst.dead) return;
        inst.dead = true;
        s.collect(inst);
    }

    fn collect(s: *Store, inst: *Instance) void {
        if (!inst.dead or inst.users > 0 or inst.freed) return;
        const deps = inst.deps;
        inst.deps = &.{};
        defer s.gpa.free(deps);
        s.freeParts(inst);
        for (deps) |d| {
            d.users -= 1;
            s.collect(d);
        }
    }

    /// Makes a tag with the params `params`, and gives its address.
    /// Adds a tag of type `t`. The tag keeps copies of the params and of
    /// the key of the rec group of `t`, which an import compares.
    pub fn addTag(s: *Store, t: FuncType) Allocator.Error!u32 {
        const p = try s.gpa.dupe(ValType, t.params);
        errdefer s.gpa.free(p);
        const key = try s.gpa.dupe(u8, t.key);
        errdefer s.gpa.free(key);
        try s.tags.append(s.gpa, .{ .params = p, .results = &.{}, .key = key, .pos = t.pos, .super = t.super, .final = t.final });
        return @intCast(s.tags.items.len - 1);
    }

    /// Makes an exception of tag `tag` with `vals`, and gives its `exnref`.
    pub fn addExn(s: *Store, tag: u32, vals: []const u64) Error!u64 {
        if (!s.fits(vals.len * 8 + @sizeOf(Exn))) return error.OutOfMemory;
        const v = try s.gpa.dupe(u64, vals);
        errdefer s.gpa.free(v);
        try s.exns.append(s.gpa, .{ .tag = tag, .vals = v });
        return s.exns.items.len;
    }

    pub fn addHost(s: *Store, t: FuncType, h: Host) Allocator.Error!u32 {
        try s.funcs.append(s.gpa, .{ .type = t, .kind = .{ .host = h } });
        return @intCast(s.funcs.items.len - 1);
    }

    /// The bytes that the store has room for.
    pub fn room(s: *Store) usize {
        const h = s.grow_hook orelse return std.math.maxInt(usize);
        const f = h.room orelse return std.math.maxInt(usize);
        return f(h.ctx);
    }

    pub fn fitsPub(s: *Store, more: usize) bool {
        return s.fits(more);
    }

    /// Adds `len` bytes to the memory count of the store, or takes them
    /// away, for the bytes of a memory that are not an allocation of
    /// `gpa` (`guard.zig`). False when they do not fit.
    fn charge(s: *Store, len: usize, add: bool) bool {
        const h = s.grow_hook orelse return true;
        const f = h.charge orelse return true;
        return f(h.ctx, len, add);
    }

    /// Counts a shared memory of an instance, one time for the store.
    fn holdShared(s: *Store, m: *Memory) Allocator.Error!void {
        const e = try s.shared.getOrPut(s.gpa, m);
        if (!e.found_existing) {
            const n = m.bytes.len;
            if (!s.charge(n, true)) {
                _ = s.shared.remove(m);
                return error.OutOfMemory;
            }
            e.value_ptr.* = .{ .holds = 0, .bytes = n };
        }
        e.value_ptr.holds += 1;
    }

    fn dropShared(s: *Store, m: *Memory) void {
        if (s.shared.getPtr(m)) |h| {
            h.holds -= 1;
            if (h.holds == 0) {
                _ = s.charge(h.bytes, false);
                _ = s.shared.remove(m);
            }
        }
        shared_mem.release(m);
    }

    /// Grows a shared memory. The bytes that this store adds count in it.
    fn growShared(s: *Store, m: *Memory, bytes: usize, more: usize) bool {
        if (!s.charge(more, true)) return false;
        if (!shared_mem.grow(m, bytes)) {
            _ = s.charge(more, false);
            return false;
        }
        if (s.shared.getPtr(m)) |h| h.bytes += more else _ = s.charge(more, false);
        return true;
    }

    /// Frees the bytes of the memory `m` of the store.
    fn freeBytes(s: *Store, m: *Memory) void {
        if (m.guarded) {
            _ = s.charge(m.bytes.len, false);
            guard.free(m.bytes);
        } else s.gpa.free(m.bytes);
    }

    fn fits(s: *Store, more: usize) bool {
        const h = s.grow_hook orelse return true;
        return h.fits(h.ctx, more);
    }

    pub fn tickPub(s: *Store) Trap!void {
        return s.tick();
    }

    fn tick(s: *Store) Trap!void {
        if (s.units.* == 0) try s.moreUnits();
        s.units.* -= 1;
    }

    /// True when a call has to ask for units while it runs and the JIT
    /// cannot do that: such a call runs in the interpreter.
    fn asksForUnits(s: *const Store) bool {
        const h = s.more_units orelse return false;
        // A hook with no `active` can stop a call from another thread. It
        // makes the count of the store zero, and the code of the JIT has its
        // count in a register.
        const on = h.active orelse return true;
        if (jit.asks_for_units) return false;
        return on(h.ctx);
    }

    /// For the code of the JIT, when its count is used: the new count, or 0
    /// when the call has to stop.
    pub fn askUnits(s: *Store) u64 {
        jit_test.asks += 1;
        s.units.* = 0;
        s.moreUnits() catch return 0;
        return s.units.*;
    }

    fn moreUnits(s: *Store) Trap!void {
        @branchHint(.cold);
        const h = s.more_units orelse return error.ComputeLimit;
        s.asking = true;
        defer s.asking = false;
        s.units.* = h.give(h.ctx);
        if (s.units.* == 0) return error.ComputeLimit;
    }

    /// Uses one compute unit for each 4,096 items of a bulk instruction.
    pub fn bulk(s: *Store, n: u64) Trap!void {
        const units = n / 4096;
        if (units != 0) try s.spend(units);
    }

    /// Uses `count` compute units at once.
    pub fn spend(s: *Store, count: u64) Trap!void {
        var units = count;
        while (s.units.* < units) {
            units -= s.units.*;
            s.units.* = 0;
            try s.moreUnits();
        }
        s.units.* -= units;
    }

    pub fn ensureStack(s: *Store, need: usize) Error!void {
        if (need <= s.stack.len) return;
        if (need > s.max_slots) return error.StackExhausted;
        // A small first stack: each continuation has its own.
        var n = @max(s.stack.len * 2, 256);
        while (n < need) n *= 2;
        n = @min(n, s.max_slots);
        // The first stack of a new continuation that does not fit is a
        // memory limit; a deeper call that does not fit is a deep stack.
        if (!s.fits((n - s.stack.len) * 8))
            return if (s.stack.len == 0) error.MemoryLimit else error.StackExhausted;
        s.stack = try s.gpa.realloc(s.stack, n);
    }

    /// Grows a memory by `delta` pages. Gives the old count or null.
    pub fn growMemory(s: *Store, m: *Memory, delta: u64) ?u64 {
        const old = m.pages();
        const want = std.math.add(u64, old, delta) catch return null;
        if (want > m.max) return null;
        if (delta == 0) return old;
        if (want > @as(u64, std.math.maxInt(usize)) >> m.page_log2) return null;
        const bytes: usize = @intCast(want << m.page_log2);
        if (!s.fits(bytes - m.bytes.len)) return null;
        // The room of a shared memory has the maximum: its bytes are
        // zero already.
        if (m.shared) return if (s.growShared(m, bytes, bytes - m.bytes.len)) old else null;
        if (m.guarded) {
            if (!s.charge(bytes - m.bytes.len, true)) return null;
            if (!guard.grow(m.bytes.ptr, m.bytes.len, bytes)) {
                _ = s.charge(bytes - m.bytes.len, false);
                return null;
            }
            m.bytes = m.bytes.ptr[0..bytes];
            return old;
        }
        const nb = s.gpa.realloc(m.bytes, bytes) catch return null;
        @memset(nb[m.bytes.len..], 0);
        m.bytes = nb;
        return old;
    }

    pub fn growTable(s: *Store, t: *Table, delta: u64, fill: u64) ?u64 {
        const old: u64 = t.refs.items.len;
        if (delta > mod.max_table) return null;
        const want = old + delta;
        if (want > (t.max orelse mod.max_table) or want > mod.max_table) return null;
        if (!s.fits(@intCast(delta * 8))) return null;
        t.refs.appendNTimes(s.gpa, fill, @intCast(delta)) catch return null;
        return old;
    }

    // ---- Instantiation ----

    pub const LinkError = error{ LinkFailed, OutOfMemory };

    fn linkFail(s: *Store, i: usize, msg: []const u8) LinkError {
        s.link_msg = msg;
        s.link_index = i;
        return error.LinkFailed;
    }

    /// Checks the imports against the module. `imports` has one entry
    /// for each import of the module, in order.
    pub fn checkImports(s: *Store, m: *const Module, imports: []const Extern) LinkError!void {
        if (imports.len != m.imports.len) return s.linkFail(0, "wrong count of imports");
        for (m.imports, imports, 0..) |want, got, i| {
            if (@as(mod.ExternKind, want.desc) != @as(mod.ExternKind, got)) return s.linkFail(i, "incompatible import type");
            switch (want.desc) {
                .func => |ti| {
                    if (!s.funcs.items[got.func].type.subOf(&m.types[ti])) return s.linkFail(i, "incompatible import type");
                },
                .table => |t| {
                    const g = got.table;
                    if (!mod.valSub2(g.types, g.elem, m.types, t.elem) or !mod.valSub2(m.types, t.elem, g.types, g.elem)) return s.linkFail(i, "incompatible import type");
                    if (g.is64 != t.limits.is64 or !limitsMatch(g.refs.items.len, g.max, t.limits)) return s.linkFail(i, "incompatible import type");
                },
                .mem => |l| {
                    const g = got.mem;
                    if (g.is64 != l.is64 or g.shared != l.shared or g.page_log2 != l.page_log2 or !limitsMatch(g.pages(), if (g.max == mod.max_pages and !memHasMax(g)) null else g.max, l)) return s.linkFail(i, "incompatible import type");
                },
                .global => |t| {
                    const g = got.global;
                    if (g.type.mutable != t.mutable or !mod.valSub2(g.types, g.type.val, m.types, t.val) or (t.mutable and !mod.valSub2(m.types, t.val, g.types, g.type.val))) return s.linkFail(i, "incompatible import type");
                },
                .tag => |ti| {
                    if (!m.types[ti].eql(s.tags.items[got.tag])) return s.linkFail(i, "incompatible import type");
                },
            }
        }
    }

    pub fn instantiate(s: *Store, m: *const Module, imports: []const Extern) (LinkError || Error)!*Instance {
        if (s.asking) return error.AskingForUnits;
        try s.checkImports(m, imports);
        const a = s.gpa;
        try s.instances.ensureUnusedCapacity(a, 1);
        const inst = try a.create(Instance);
        inst.* = .{ .module = m, .funcs = &.{}, .tables = &.{}, .mems = &.{}, .globals = &.{}, .elems = &.{}, .datas = &.{} };
        // The store owns the instance from here on.
        s.instances.appendAssumeCapacity(inst);
        // After the first segment, a function of the instance can be in a
        // table of another instance, so the instance stays alive.
        var segments = false;
        errdefer if (!segments) {
            inst.dead = true;
            s.collect(inst);
        };
        inst.funcs = try a.alloc(u32, m.func_types.len);
        inst.tables = try a.alloc(*Table, m.tables.len);
        inst.mems = try a.alloc(*Memory, m.mems.len);
        inst.globals = try a.alloc(*Global, m.globals.len);
        inst.tags = try a.alloc(u32, m.tags.len);
        inst.elems = try a.alloc([]const u64, m.elems.len);
        for (inst.elems) |*e| e.* = &.{};
        inst.datas = try a.alloc([]const u8, m.datas.len);
        inst.own_tables = try a.alloc(*Table, m.tables.len - m.import_tables);
        inst.own_mems = try a.alloc(*Memory, m.mems.len - m.import_mems);
        inst.own_globals = try a.alloc(*Global, m.globals.len - m.import_globals);
        // The instances of the imports.
        var deps: std.ArrayList(*Instance) = .empty;
        defer deps.deinit(a);
        var fi: usize = 0;
        var ti: usize = 0;
        var mi: usize = 0;
        var gi: usize = 0;
        var tgi: usize = 0;
        for (imports) |e| switch (e) {
            .func => |f| {
                inst.funcs[fi] = f;
                fi += 1;
                if (s.funcs.items[f].kind == .wasm) {
                    const d = s.funcs.items[f].kind.wasm.inst;
                    if (std.mem.indexOfScalar(*Instance, deps.items, d) == null) try deps.append(a, d);
                }
            },
            .table => |t| {
                inst.tables[ti] = t;
                ti += 1;
            },
            .mem => |x| {
                if (x.shared) {
                    try inst.shared_imports.ensureUnusedCapacity(s.gpa, 1);
                    if (!shared_mem.attach(x, s.room())) return error.OutOfMemory;
                    s.holdShared(x) catch |err| {
                        shared_mem.release(x);
                        return err;
                    };
                    inst.shared_imports.appendAssumeCapacity(x);
                }
                inst.mems[mi] = x;
                mi += 1;
            },
            .global => |g| {
                inst.globals[gi] = g;
                gi += 1;
            },
            .tag => |t| {
                inst.tags[tgi] = t;
                tgi += 1;
            },
        };
        // Owners of imported tables, memories, and globals.
        for (imports) |e| {
            const owner: ?*Instance = switch (e) {
                .func, .tag => null,
                .table => |t| s.ownerOf(.table, t),
                .mem => |x| s.ownerOf(.mem, x),
                .global => |g| s.ownerOf(.global, g),
            };
            if (owner) |d| if (std.mem.indexOfScalar(*Instance, deps.items, d) == null) try deps.append(a, d);
        }
        inst.deps = try deps.toOwnedSlice(a);
        for (inst.deps) |d| d.users += 1;

        for (m.funcs, 0..) |*f, i| {
            try s.funcs.append(a, .{ .type = m.types[f.type], .kind = .{ .wasm = .{ .inst = inst, .func = f } } });
            inst.funcs[fi + i] = @intCast(s.funcs.items.len - 1);
        }
        for (m.tags[m.import_tags..], 0..) |t, i| inst.tags[tgi + i] = try s.addTag(m.types[t]);
        for (m.tables[m.import_tables..], 0..) |t, i| {
            const tab = try a.create(Table);
            tab.* = .{ .elem = t.elem, .max = t.limits.max, .types = m.types, .is64 = t.limits.is64 };
            inst.own_tables[i] = tab;
            inst.made_tables += 1;
            if (t.limits.min > mod.max_table) return error.OutOfMemory;
            if (!s.fits(@intCast(t.limits.min * 8))) return error.OutOfMemory;
            const fill: u64 = if (t.init) |e| @truncate(try s.evalConst(inst, e)) else 0;
            try tab.refs.appendNTimes(a, fill, @intCast(t.limits.min));
            inst.tables[ti + i] = tab;
        }
        for (m.mems[m.import_mems..], 0..) |l, i| {
            const mem = try a.create(Memory);
            const most: u64 = if (l.is64) (if (l.page_log2 == 0) std.math.maxInt(u64) else mod.max_pages64) else if (l.page_log2 == 0) std.math.maxInt(u32) else mod.max_pages;
            mem.* = .{ .max = l.max orelse most, .is64 = l.is64, .page_log2 = l.page_log2, .shared = l.shared };
            inst.own_mems[i] = mem;
            inst.made_mems += 1;
            if (l.shared) {
                // In place of `mem`: a memory of the page allocator. The
                // bytes of the minimum count in the memory limit.
                const max = mem.max;
                inst.made_mems -= 1;
                a.destroy(mem);
                if (max > @as(u64, std.math.maxInt(usize)) >> l.page_log2) return error.OutOfMemory;
                if (!s.fits(@intCast(l.min << l.page_log2))) return error.OutOfMemory;
                const sm = try shared_mem.create(l, max, s.room());
                s.holdShared(sm) catch |e| {
                    shared_mem.release(sm);
                    return e;
                };
                inst.own_mems[i] = sm;
                inst.made_mems += 1;
                inst.mems[mi + i] = sm;
                continue;
            } else if (guard.active() and !l.is64 and l.page_log2 == 16 and l.min <= mod.max_pages) {
                // Guard pages: a reservation, and the bytes of the minimum
                // in the memory count, as an allocation.
                const bytes: usize = @intCast(l.min << l.page_log2);
                if (!s.fits(bytes)) return error.OutOfMemory;
                if (guard.reserve(bytes)) |b| {
                    if (!s.charge(bytes, true)) {
                        guard.free(b);
                        return error.OutOfMemory;
                    }
                    mem.bytes = b;
                    mem.guarded = true;
                } else if (bytes > 0) {
                    mem.bytes = try a.alloc(u8, bytes);
                    @memset(mem.bytes, 0);
                }
            } else if (l.min > 0) {
                if (l.min > @as(u64, std.math.maxInt(usize)) >> l.page_log2) return error.OutOfMemory;
                const bytes: usize = @intCast(l.min << l.page_log2);
                if (!s.fits(bytes)) return error.OutOfMemory;
                mem.bytes = try a.alloc(u8, bytes);
                @memset(mem.bytes, 0);
            }
            inst.mems[mi + i] = mem;
        }
        for (m.global_inits, 0..) |gexpr, i| {
            const v = try s.evalConst(inst, gexpr);
            const g = try a.create(Global);
            g.* = .{ .type = m.globals[gi + i], .val = @truncate(v), .hi = @truncate(v >> 64), .types = m.types };
            inst.own_globals[i] = g;
            inst.made_globals += 1;
            inst.globals[gi + i] = g;
        }
        for (m.elems, 0..) |e, i| {
            const refs = try a.alloc(u64, e.init.len);
            errdefer a.free(refs);
            for (e.init, refs) |x, *r| r.* = @truncate(try s.evalConst(inst, x));
            inst.elems[i] = refs;
        }
        for (m.datas, 0..) |d, i| inst.datas[i] = d.bytes;
        // The active segments, in order.
        segments = true;
        for (m.elems, 0..) |e, i| switch (e.mode) {
            .active => |act| {
                const off = inst.tables[act.table].addr(@truncate(try s.evalConst(inst, act.offset)));
                try tableInit(s, inst, act.table, @intCast(i), off, 0, @intCast(inst.elems[i].len));
                s.dropElem(inst, @intCast(i));
            },
            .declarative => s.dropElem(inst, @intCast(i)),
            .passive => {},
        };
        for (m.datas, 0..) |d, i| switch (d.mode) {
            .active => |act| {
                const off: u64 = @truncate(try s.evalConst(inst, act.offset));
                try memoryInit(inst.mems[act.mem], inst.datas[i], off, 0, @intCast(d.bytes.len));
                inst.datas[i] = &.{};
            },
            .passive => {},
        };
        if (m.start) |st| try s.invoke(inst.funcs[st], &.{}, &.{});
        return inst;
    }

    fn ownerOf(s: *Store, comptime kind: mod.ExternKind, p: anytype) ?*Instance {
        for (s.instances.items) |inst| {
            const list = switch (kind) {
                .table => inst.own_tables[0..inst.made_tables],
                .mem => inst.own_mems[0..inst.made_mems],
                .global => inst.own_globals[0..inst.made_globals],
                .func, .tag => unreachable,
            };
            for (list) |x| if (x == p) return inst;
        }
        return null;
    }

    fn dropElem(s: *Store, inst: *Instance, i: u32) void {
        s.gpa.free(inst.elems[i]);
        inst.elems[i] = &.{};
    }

    pub fn evalConst(s: *Store, inst: *Instance, e: mod.ConstExpr) Error!u128 {
        switch (e) {
            .func => |f| return @as(u64, inst.funcs[f]) + 1,
            .code => |code| {
                var stack: [64]u128 = undefined;
                var n: usize = 0;
                var r: mod.ConstReader = .{ .bytes = code };
                while (r.next()) |x| {
                    switch (x.op) {
                        0x0b => break,
                        // A GC instruction: the opcode after 0xFB in the
                        // low byte, the type above it, and the count of
                        // array.new_fixed from bit 40.
                        0xfb => {
                            const sub: u16 = @as(u8, @truncate(x.imm));
                            const ins: Ins = .{ .op = op.fb + sub, .a = @truncate(x.imm >> 8), .b = @truncate(x.imm >> 40) };
                            // The operands: one entry of the stack each, a
                            // v128 in two slots.
                            const types = inst.module.types;
                            var ops: usize = 1;
                            var wide = false;
                            switch (sub) {
                                0 => ops = types[ins.a].fields.len,
                                1 => ops = 0,
                                6 => ops = 2,
                                8 => ops = @intCast(ins.b),
                                else => {},
                            }
                            if (sub == 6 or sub == 8) wide = types[ins.a].fields[0].pack == 0 and types[ins.a].fields[0].val == .v128;
                            var slots: [130]u64 = undefined;
                            var sp: usize = 0;
                            for (stack[n - ops .. n], 0..) |v, i| {
                                const w = if (sub == 0) types[ins.a].fields[i].pack == 0 and types[ins.a].fields[i].val == .v128 else wide and !(sub == 6 and i == 1);
                                slots[sp] = @truncate(v);
                                sp += 1;
                                if (w) {
                                    slots[sp] = @truncate(v >> 64);
                                    sp += 1;
                                }
                            }
                            const top = try @import("gc.zig").run(s, inst, &slots, sp, ins);
                            n -= ops;
                            stack[n] = slots[top - 1];
                            n += 1;
                        },
                        0x41, 0x42, 0x43, 0x44, 0xfd => {
                            stack[n] = x.imm;
                            n += 1;
                        },
                        0xd0 => {
                            stack[n] = 0;
                            n += 1;
                        },
                        0xd2 => {
                            stack[n] = @as(u64, inst.funcs[@intCast(x.imm)]) + 1;
                            n += 1;
                        },
                        0x23 => {
                            const g = inst.globals[@intCast(x.imm)];
                            stack[n] = @as(u128, g.hi) << 64 | g.val;
                            n += 1;
                        },
                        0x6a, 0x6b, 0x6c => {
                            const b: u32 = @truncate(stack[n - 1]);
                            const av: u32 = @truncate(stack[n - 2]);
                            n -= 1;
                            stack[n - 1] = switch (x.op) {
                                0x6a => av +% b,
                                0x6b => av -% b,
                                else => av *% b,
                            };
                        },
                        0x7c, 0x7d, 0x7e => {
                            const b: u64 = @truncate(stack[n - 1]);
                            const av: u64 = @truncate(stack[n - 2]);
                            n -= 1;
                            stack[n - 1] = switch (x.op) {
                                0x7c => av +% b,
                                0x7d => av -% b,
                                else => av *% b,
                            };
                        },
                        else => unreachable,
                    }
                }
                return stack[0];
            },
        }
    }

    // ---- Calls ----

    /// Calls the function at `addr` with `args`, and writes `results`.
    pub fn invoke(s: *Store, addr: u32, args: []const u64, results: []u64) Error!void {
        if (s.asking) return error.AskingForUnits;
        const f = &s.funcs.items[addr];
        std.debug.assert(args.len == mod.slots(f.type.params) and results.len == mod.slots(f.type.results));
        switch (f.kind) {
            .host => |h| return h.call(h.ctx, s, args, results),
            .wasm => {},
        }
        if (s.nest >= s.max_nest) return error.StackExhausted;
        s.nest += 1;
        defer s.nest -= 1;
        const sp0 = s.sp;
        const frames0 = s.frames.items.len;
        defer {
            s.sp = sp0;
            s.frames.items.len = frames0;
        }
        try s.ensureStack(s.sp + args.len + 1);
        @memcpy(s.stack[s.sp .. s.sp + args.len], args);
        s.sp += args.len;
        try run(s, addr);
        @memcpy(results, s.stack[s.sp - results.len .. s.sp]);
    }
};

fn memHasMax(m: *const Memory) bool {
    _ = m;
    return true;
}

fn limitsMatch(size: u64, max: ?u64, want: mod.Limits) bool {
    if (size < want.min) return false;
    if (want.max) |wm| {
        const gm = max orelse return false;
        if (gm > wm) return false;
    }
    return true;
}

fn tableInit(s: *Store, inst: *Instance, table: u32, elem: u32, d: u64, src: u32, n: u32) Error!void {
    const t = inst.tables[table];
    const e = inst.elems[elem];
    if (@as(u64, src) + n > e.len or d > t.refs.items.len or t.refs.items.len - d < n) return error.OutOfBoundsTable;
    try s.bulk(n);
    const di: usize = @intCast(d);
    @memcpy(t.refs.items[di .. di + n], e[src .. src + n]);
}

fn memoryInit(m: *Memory, bytes: []const u8, d_in: u64, src: u32, n: u32) Error!void {
    const d = m.addr(d_in);
    if (@as(u64, src) + n > bytes.len or d > m.bytes.len or m.bytes.len - d < n) return error.OutOfBoundsMemory;
    const di: usize = @intCast(d);
    @memcpy(m.bytes[di .. di + n], bytes[src .. src + n]);
}

// ---- Numbers ----

inline fn f32of(x: u64) f32 {
    return @bitCast(@as(u32, @truncate(x)));
}
inline fn f64of(x: u64) f64 {
    return @bitCast(x);
}
inline fn bits32(x: f32) u64 {
    return @as(u32, @bitCast(x));
}
inline fn bits64(x: f64) u64 {
    return @bitCast(x);
}
inline fn u32of(x: u64) u32 {
    return @truncate(x);
}
inline fn i32of(x: u64) i32 {
    return @bitCast(@as(u32, @truncate(x)));
}
inline fn i64of(x: u64) i64 {
    return @bitCast(x);
}
inline fn ofI32(x: i32) u64 {
    return @as(u32, @bitCast(x));
}
inline fn ofI64(x: i64) u64 {
    return @bitCast(x);
}
inline fn ofBool(b: bool) u64 {
    return @intFromBool(b);
}

fn Bits(comptime T: type) type {
    return if (T == f32) u32 else u64;
}

pub fn fmin(comptime T: type, x: T, y: T) T {
    if (std.math.isNan(x) or std.math.isNan(y)) return std.math.nan(T);
    if (x == y) return @bitCast(@as(Bits(T), @bitCast(x)) | @as(Bits(T), @bitCast(y)));
    return if (x < y) x else y;
}

pub fn fmax(comptime T: type, x: T, y: T) T {
    if (std.math.isNan(x) or std.math.isNan(y)) return std.math.nan(T);
    if (x == y) return @bitCast(@as(Bits(T), @bitCast(x)) & @as(Bits(T), @bitCast(y)));
    return if (x > y) x else y;
}

/// Rounds to the nearest integer, with ties to even.
pub fn nearest(comptime T: type, x: T) T {
    if (std.math.isNan(x)) return x + x;
    if (std.math.isInf(x)) return x;
    const r = @round(x);
    if (@abs(x - @trunc(x)) == 0.5) {
        const h = @round(x / 2) * 2;
        return std.math.copysign(h, x);
    }
    return std.math.copysign(r, x);
}

fn copysign(comptime T: type, x: T, y: T) T {
    const B = Bits(T);
    const sign: B = @as(B, 1) << (@bitSizeOf(B) - 1);
    return @bitCast((@as(B, @bitCast(x)) & ~sign) | (@as(B, @bitCast(y)) & sign));
}

fn fabs(comptime T: type, x: T) T {
    const B = Bits(T);
    const sign: B = @as(B, 1) << (@bitSizeOf(B) - 1);
    return @bitCast(@as(B, @bitCast(x)) & ~sign);
}

fn fneg(comptime T: type, x: T) T {
    const B = Bits(T);
    const sign: B = @as(B, 1) << (@bitSizeOf(B) - 1);
    return @bitCast(@as(B, @bitCast(x)) ^ sign);
}

fn truncLimits(comptime F: type, comptime I: type) [2]F {
    const n = @bitSizeOf(I);
    const signed = @typeInfo(I).int.signedness == .signed;
    const hi: F = @floatFromInt(@as(u128, 1) << (if (signed) n - 1 else n));
    return .{ if (signed) -hi else 0, hi };
}

fn truncTrap(comptime I: type, x: anytype) Trap!I {
    const F = @TypeOf(x);
    if (std.math.isNan(x)) return error.InvalidConversion;
    const t = @trunc(x);
    const lim = comptime truncLimits(F, I);
    if (!(t >= lim[0] and t < lim[1])) return error.IntOverflow;
    return @intFromFloat(t);
}

pub fn truncSat(comptime I: type, x: anytype) I {
    const F = @TypeOf(x);
    if (std.math.isNan(x)) return 0;
    const t = @trunc(x);
    const lim = comptime truncLimits(F, I);
    if (t < lim[0]) return std.math.minInt(I);
    if (t >= lim[1]) return std.math.maxInt(I);
    return @intFromFloat(t);
}

fn divS(comptime T: type, x: T, y: T) Trap!T {
    if (y == 0) return error.DivByZero;
    if (x == std.math.minInt(T) and y == -1) return error.IntOverflow;
    return @divTrunc(x, y);
}

fn remS(comptime T: type, x: T, y: T) Trap!T {
    if (y == 0) return error.DivByZero;
    if (y == -1) return 0;
    return @rem(x, y);
}

fn intOp32(comptime o: u16, x: u32, y: u32) Trap!u32 {
    const sx: i32 = @bitCast(x);
    const sy: i32 = @bitCast(y);
    return switch (o) {
        0x6a => x +% y,
        0x6b => x -% y,
        0x6c => x *% y,
        0x6d => @bitCast(try divS(i32, sx, sy)),
        0x6e => if (y == 0) error.DivByZero else x / y,
        0x6f => @bitCast(try remS(i32, sx, sy)),
        0x70 => if (y == 0) error.DivByZero else x % y,
        0x71 => x & y,
        0x72 => x | y,
        0x73 => x ^ y,
        0x74 => x << @truncate(y),
        0x75 => @bitCast(sx >> @truncate(y)),
        0x76 => x >> @truncate(y),
        0x77 => std.math.rotl(u32, x, y),
        0x78 => std.math.rotr(u32, x, y),
        else => unreachable,
    };
}

fn intOp64(comptime o: u16, x: u64, y: u64) Trap!u64 {
    const sx: i64 = @bitCast(x);
    const sy: i64 = @bitCast(y);
    return switch (o) {
        0x7c => x +% y,
        0x7d => x -% y,
        0x7e => x *% y,
        0x7f => @bitCast(try divS(i64, sx, sy)),
        0x80 => if (y == 0) error.DivByZero else x / y,
        0x81 => @bitCast(try remS(i64, sx, sy)),
        0x82 => if (y == 0) error.DivByZero else x % y,
        0x83 => x & y,
        0x84 => x | y,
        0x85 => x ^ y,
        0x86 => x << @truncate(y),
        0x87 => @bitCast(sx >> @truncate(y)),
        0x88 => x >> @truncate(y),
        0x89 => std.math.rotl(u64, x, y),
        0x8a => std.math.rotr(u64, x, y),
        else => unreachable,
    };
}

fn cmp32(comptime o: u16, x: u32, y: u32) bool {
    const sx: i32 = @bitCast(x);
    const sy: i32 = @bitCast(y);
    return switch (o) {
        0x46 => x == y,
        0x47 => x != y,
        0x48 => sx < sy,
        0x49 => x < y,
        0x4a => sx > sy,
        0x4b => x > y,
        0x4c => sx <= sy,
        0x4d => x <= y,
        0x4e => sx >= sy,
        0x4f => x >= y,
        else => unreachable,
    };
}

fn cmp64(comptime o: u16, x: u64, y: u64) bool {
    const sx: i64 = @bitCast(x);
    const sy: i64 = @bitCast(y);
    return switch (o) {
        0x51 => x == y,
        0x52 => x != y,
        0x53 => sx < sy,
        0x54 => x < y,
        0x55 => sx > sy,
        0x56 => x > y,
        0x57 => sx <= sy,
        0x58 => x <= y,
        0x59 => sx >= sy,
        0x5a => x >= y,
        else => unreachable,
    };
}

fn fcmp(comptime T: type, comptime k: u16, x: T, y: T) bool {
    return switch (k) {
        0 => x == y,
        1 => x != y,
        2 => x < y,
        3 => x > y,
        4 => x <= y,
        5 => x >= y,
        else => unreachable,
    };
}

fn funary(comptime T: type, comptime k: u16, x: T) T {
    return switch (k) {
        0 => fabs(T, x),
        1 => fneg(T, x),
        2 => @ceil(x),
        3 => @floor(x),
        4 => @trunc(x),
        5 => nearest(T, x),
        6 => @sqrt(x),
        else => unreachable,
    };
}

fn fbinary(comptime T: type, comptime k: u16, x: T, y: T) T {
    return switch (k) {
        0 => x + y,
        1 => x - y,
        2 => x * y,
        3 => x / y,
        4 => fmin(T, x, y),
        5 => fmax(T, x, y),
        6 => copysign(T, x, y),
        else => unreachable,
    };
}

/// The conversions 0xA7 to 0xC4 and the saturating truncations.
fn convert(comptime o: u16, x: u64) Trap!u64 {
    return switch (o) {
        0xa7 => @as(u32, @truncate(x)),
        0xa8 => ofI32(try truncTrap(i32, f32of(x))),
        0xa9 => @as(u32, try truncTrap(u32, f32of(x))),
        0xaa => ofI32(try truncTrap(i32, f64of(x))),
        0xab => @as(u32, try truncTrap(u32, f64of(x))),
        0xac => ofI64(i32of(x)),
        0xad => @as(u32, @truncate(x)),
        0xae => ofI64(try truncTrap(i64, f32of(x))),
        0xaf => try truncTrap(u64, f32of(x)),
        0xb0 => ofI64(try truncTrap(i64, f64of(x))),
        0xb1 => try truncTrap(u64, f64of(x)),
        0xb2 => bits32(@floatFromInt(i32of(x))),
        0xb3 => bits32(@floatFromInt(u32of(x))),
        0xb4 => bits32(@floatFromInt(i64of(x))),
        0xb5 => bits32(@floatFromInt(x)),
        0xb6 => bits32(@floatCast(f64of(x))),
        0xb7 => bits64(@floatFromInt(i32of(x))),
        0xb8 => bits64(@floatFromInt(u32of(x))),
        0xb9 => bits64(@floatFromInt(i64of(x))),
        0xba => bits64(@floatFromInt(x)),
        0xbb => bits64(@floatCast(f32of(x))),
        0xbc, 0xbe => x & 0xffff_ffff,
        0xbd, 0xbf => x,
        0xc0 => ofI32(@as(i8, @truncate(@as(i32, i32of(x))))),
        0xc1 => ofI32(@as(i16, @truncate(@as(i32, i32of(x))))),
        0xc2 => ofI64(@as(i8, @truncate(i64of(x)))),
        0xc3 => ofI64(@as(i16, @truncate(i64of(x)))),
        0xc4 => ofI64(@as(i32, @truncate(i64of(x)))),
        op.fc + 0 => ofI32(truncSat(i32, f32of(x))),
        op.fc + 1 => @as(u32, truncSat(u32, f32of(x))),
        op.fc + 2 => ofI32(truncSat(i32, f64of(x))),
        op.fc + 3 => @as(u32, truncSat(u32, f64of(x))),
        op.fc + 4 => ofI64(truncSat(i64, f32of(x))),
        op.fc + 5 => truncSat(u64, f32of(x)),
        op.fc + 6 => ofI64(truncSat(i64, f64of(x))),
        op.fc + 7 => truncSat(u64, f64of(x)),
        else => unreachable,
    };
}

inline fn effAddr(m: *const Memory, base: u64, off: u64, comptime n: usize) Trap![*]u8 {
    return m.at(base, off, n);
}

fn load(comptime o: u16, m: *const Memory, base: u64, off: u64) Trap!u64 {
    const n: usize = switch (o) {
        0x28, 0x2a, 0x34, 0x35 => 4,
        0x29, 0x2b => 8,
        0x2c, 0x2d, 0x30, 0x31 => 1,
        0x2e, 0x2f, 0x32, 0x33 => 2,
        else => unreachable,
    };
    const p = try effAddr(m, base, off, n);
    return switch (o) {
        0x28, 0x2a, 0x35 => std.mem.readInt(u32, p[0..4], .little),
        0x29, 0x2b => std.mem.readInt(u64, p[0..8], .little),
        0x2c => ofI32(@as(i8, @bitCast(p[0]))),
        0x2d, 0x31 => p[0],
        0x2e => ofI32(std.mem.readInt(i16, p[0..2], .little)),
        0x2f, 0x33 => std.mem.readInt(u16, p[0..2], .little),
        0x30 => ofI64(@as(i8, @bitCast(p[0]))),
        0x32 => ofI64(std.mem.readInt(i16, p[0..2], .little)),
        0x34 => ofI64(std.mem.readInt(i32, p[0..4], .little)),
        else => unreachable,
    };
}

fn store(comptime o: u16, m: *Memory, base: u64, off: u64, v: u64) Trap!void {
    switch (o) {
        0x36, 0x38, 0x3e => std.mem.writeInt(u32, (try effAddr(m, base, off, 4))[0..4], @truncate(v), .little),
        0x37, 0x39 => std.mem.writeInt(u64, (try effAddr(m, base, off, 8))[0..8], v, .little),
        0x3a, 0x3c => (try effAddr(m, base, off, 1))[0] = @truncate(v),
        0x3b, 0x3d => std.mem.writeInt(u16, (try effAddr(m, base, off, 2))[0..2], @truncate(v), .little),
        else => unreachable,
    }
}

// ---- The interpreter ----

/// The JIT code of a module: compiled at the first call, or null when the
/// JIT cannot compile it.
fn jitCode(m: *const Module) Error!?*const jit.Code {
    const mm = @constCast(m);
    if (mm.jit) |c| return @ptrCast(@alignCast(c));
    if (mm.jit_failed) return null;
    // The JIT has no unwind: the interpreter runs a module with
    // exceptions.
    if (m.features.exceptions) {
        mm.jit_failed = true;
        return null;
    }
    // The compiler asks for the guard pages. Their first use takes the
    // lock below, so they start before it.
    _ = guard.active();
    jit.lock();
    defer jit.unlock();
    // With no memory for the code, as when the system maps no more
    // pages of code, the interpreter runs the module, with the same
    // results, and a later call tries the JIT again.
    const c = jit.compile(mm.arena.child_allocator, m) catch |e| switch (e) {
        error.OutOfMemory => return null,
        else => {
            mm.jit_failed = true;
            return null;
        },
    } orelse {
        mm.jit_failed = true;
        return null;
    };
    mm.jit = c;
    return c;
}

/// Runs the wasm function `addr`. Its arguments are on top of the stack.
/// At the end its results are on top of the stack.
fn run(s: *Store, addr: u32) Error!void {
    var base_frames = s.frames.items.len;
    // The entry fiber: the stack of the caller of this run. A suspend
    // finds no handler below it.
    var entry: cont.Fiber = .{ .state = .running };
    const prev_fiber = s.fiber;
    entry.outer = prev_fiber;
    // The stack of the fiber that this run leaves is in the store.
    const prev_shared = if (prev_fiber) |p| p.shared else false;
    if (prev_fiber) |p| p.shared = true;
    defer if (prev_fiber) |p| {
        p.shared = prev_shared;
    };
    s.fiber = &entry;
    defer s.fiber = prev_fiber;
    errdefer cont.abort(s, &entry);
    var func: *const mod.Func = undefined;
    var inst: *Instance = undefined;
    var st: [*]u64 = undefined;
    var fp: usize = 0;
    var sp: usize = s.sp;
    var code: [*]const Ins = undefined;
    var pc: usize = 0;

    // Enters the first function.
    {
        const fi = &s.funcs.items[addr];
        const w = fi.kind.wasm;
        if (w.inst.dead) return error.InstanceDeleted;
        if (jit.supported and s.jit_on and !s.asksForUnits()) {
            if (try jitCode(w.inst.module)) |c| if (jit.fits(c, w.inst)) {
                const idx = (@intFromPtr(w.func) - @intFromPtr(w.inst.module.funcs.ptr)) / @sizeOf(mod.Func);
                return jit.run(s, c, w.inst, idx);
            };
        }
        try s.tick();
        func = w.func;
        inst = w.inst;
        fp = sp - func.nparams;
        try s.ensureStack(fp + func.max_height);
        st = s.stack.ptr;
        @memset(st[fp + func.nparams .. fp + func.nlocals], 0);
        sp = fp + func.nlocals;
        code = func.code.ptr;
        pc = 0;
    }

    const R: cont.Regs = .{ .func = &func, .inst = &inst, .fp = &fp, .sp = &sp, .code = &code, .pc = &pc, .st = &st, .base = &base_frames };
    while (true) {
        const ins = code[pc];
        pc += 1;
        switch (ins.op) {
            0x00 => return error.Unreachable,
            0xe0 => try cont.new(s, inst, st, sp, ins),
            0xe1 => sp = try cont.bind(s, inst, st, sp, ins),
            0xe2 => try cont.@"suspend"(s, &entry, R, ins),
            0xe3 => try cont.@"resume"(s, R, ins),
            0xe6 => try cont.@"switch"(s, &entry, R, ins),
            0xe5 => {
                const k = st[sp - 1];
                sp -= 1;
                if (st[sp - 1] == 0) return error.NullExnRef;
                s.pending = st[sp - 1];
                st[sp - 1] = k;
                const at = try cont.resumeThrow(s, R, ins);
                try throwAt(s, &entry, R, at);
            },
            0xe4 => {
                // The exception first, from the values under the
                // continuation; then the throw in the continuation.
                const tag = inst.tags[@intCast(ins.b >> 32)];
                const n = s.tags.items[tag].params.len;
                const k = st[sp - 1];
                s.pending = try s.addExn(tag, st[sp - 1 - n .. sp - 1]);
                sp -= n;
                st[sp - 1] = k;
                const at = try cont.resumeThrow(s, R, ins);
                try throwAt(s, &entry, R, at);
            },
            0x08 => {
                const tag = inst.tags[ins.a];
                const n = s.tags.items[tag].params.len;
                s.pending = try s.addExn(tag, st[sp - n .. sp]);
                sp -= n;
                try throwAt(s, &entry, R, pc - 1);
            },
            0x0a => {
                sp -= 1;
                if (st[sp] == 0) return error.NullExnRef;
                s.pending = st[sp];
                try throwAt(s, &entry, R, pc - 1);
            },
            op.tick => try s.tick(),
            op.br => {
                const arity: usize = @intCast(ins.b >> 32);
                const dst = fp + @as(u32, @truncate(ins.b));
                if (dst != sp - arity) std.mem.copyForwards(u64, st[dst .. dst + arity], st[sp - arity .. sp]);
                sp = dst + arity;
                pc = ins.a;
            },
            op.br_if => {
                sp -= 1;
                if (u32of(st[sp]) != 0) {
                    const arity: usize = @intCast(ins.b >> 32);
                    const dst = fp + @as(u32, @truncate(ins.b));
                    if (dst != sp - arity) std.mem.copyForwards(u64, st[dst .. dst + arity], st[sp - arity .. sp]);
                    sp = dst + arity;
                    pc = ins.a;
                }
            },
            op.br_null, op.br_non_null => {
                const is_null = st[sp - 1] == 0;
                if (is_null) sp -= 1;
                if (is_null == (ins.op == op.br_null)) {
                    const arity: usize = @intCast(ins.b >> 32);
                    const dst = fp + @as(u32, @truncate(ins.b));
                    if (dst != sp - arity) std.mem.copyForwards(u64, st[dst .. dst + arity], st[sp - arity .. sp]);
                    sp = dst + arity;
                    pc = ins.a;
                }
            },
            op.br_table => {
                sp -= 1;
                const i = u32of(st[sp]);
                const n: u32 = @intCast(ins.b);
                const t = func.targets[ins.a + @min(i, n - 1)];
                const dst = fp + t.height;
                if (dst != sp - t.arity) std.mem.copyForwards(u64, st[dst .. dst + t.arity], st[sp - t.arity .. sp]);
                sp = dst + t.arity;
                pc = t.pc;
            },
            op.jz => {
                sp -= 1;
                if (u32of(st[sp]) == 0) pc = ins.a;
            },
            op.jmp => pc = ins.a,
            op.ret => {
                const n = func.nresults;
                if (fp != sp - n) std.mem.copyForwards(u64, st[fp .. fp + n], st[sp - n .. sp]);
                sp = fp + n;
                if (s.frames.items.len == base_frames) {
                    if (s.fiber != &entry) {
                        try cont.ret(s, R, n);
                        continue;
                    }
                    s.sp = sp;
                    return;
                }
                const f = s.frames.pop().?;
                func = f.func;
                inst = f.inst;
                fp = f.fp;
                code = func.code.ptr;
                pc = f.pc;
            },
            0x10...0x15 => {
                // 0x12, 0x13, and 0x15 are the tail calls: the callee
                // takes the frame of this function.
                const tail = ins.op == 0x12 or ins.op == 0x13 or ins.op == 0x15;
                var callee: u32 = undefined;
                if (ins.op == 0x10 or ins.op == 0x12) {
                    callee = inst.funcs[ins.a];
                } else if (ins.op >= 0x14) {
                    // call_ref: the validator checked the type.
                    sp -= 1;
                    const r = st[sp];
                    if (r == 0) return error.NullFunctionReference;
                    callee = @intCast(r - 1);
                } else {
                    sp -= 1;
                    const tab = inst.tables[@intCast(ins.b)];
                    const i = tab.addr(st[sp]);
                    if (i >= tab.refs.items.len) return error.UndefinedElement;
                    const r = tab.refs.items[i];
                    if (r == 0) return error.UninitializedElement;
                    callee = @intCast(r - 1);
                    if (!s.funcs.items[callee].type.subOf(&inst.module.types[ins.a])) return error.IndirectCallMismatch;
                }
                const fi = &s.funcs.items[callee];
                switch (fi.kind) {
                    .host => |h| {
                        const np = mod.slots(fi.type.params);
                        const nr = mod.slots(fi.type.results);
                        var abuf: [16]u64 = undefined;
                        var rbuf: [16]u64 = undefined;
                        const args = if (np <= 16) abuf[0..np] else try s.gpa.alloc(u64, np);
                        defer if (np > 16) s.gpa.free(args);
                        const res = if (nr <= 16) rbuf[0..nr] else try s.gpa.alloc(u64, nr);
                        defer if (nr > 16) s.gpa.free(res);
                        @memcpy(args, st[sp - np .. sp]);
                        sp -= np;
                        s.sp = sp;
                        try s.tick();
                        try s.frames.append(s.gpa, .{ .func = func, .pc = @intCast(pc), .fp = fp, .inst = inst });
                        h.call(h.ctx, s, args, res) catch |e| {
                            if (e != error.Exception) return e;
                            _ = s.frames.pop();
                            try throwAt(s, &entry, R, pc - 1);
                            continue;
                        };
                        _ = s.frames.pop();
                        try s.ensureStack(sp + nr);
                        st = s.stack.ptr;
                        @memcpy(st[sp .. sp + nr], res);
                        sp += nr;
                        if (tail) {
                            // The return of this function, as op.ret.
                            if (fp != sp - nr) std.mem.copyForwards(u64, st[fp .. fp + nr], st[sp - nr .. sp]);
                            sp = fp + nr;
                            if (s.frames.items.len == base_frames) {
                                if (s.fiber != &entry) {
                                    try cont.ret(s, R, nr);
                                    continue;
                                }
                                s.sp = sp;
                                return;
                            }
                            const f = s.frames.pop().?;
                            func = f.func;
                            inst = f.inst;
                            fp = f.fp;
                            code = func.code.ptr;
                            pc = f.pc;
                        }
                    },
                    .wasm => |w| {
                        if (w.inst.dead) return error.InstanceDeleted;
                        try s.tick();
                        if (tail) {
                            // The arguments go to the start of this frame.
                            const np = w.func.nparams;
                            if (fp != sp - np) std.mem.copyForwards(u64, st[fp .. fp + np], st[sp - np .. sp]);
                            sp = fp + np;
                        } else {
                            if (s.frames.items.len - base_frames >= s.max_frames) return error.StackExhausted;
                            try s.frames.append(s.gpa, .{ .func = func, .pc = @intCast(pc), .fp = fp, .inst = inst });
                        }
                        func = w.func;
                        inst = w.inst;
                        fp = sp - func.nparams;
                        try s.ensureStack(fp + func.max_height);
                        st = s.stack.ptr;
                        @memset(st[fp + func.nparams .. fp + func.nlocals], 0);
                        sp = fp + func.nlocals;
                        code = func.code.ptr;
                        pc = 0;
                    },
                }
            },
            else => sp = try simple(s, inst, st, fp, sp, ins),
        }
    }
}

/// Throws `s.pending` at the instruction `at`: an exception that leaves
/// a fiber goes on in its parent, at the resume.
fn throwAt(s: *Store, entry: *cont.Fiber, R: cont.Regs, at_in: usize) Error!void {
    var at = at_in;
    while (true) {
        unwind(s, R.base.*, .{ .func = R.func, .inst = R.inst, .fp = R.fp, .sp = R.sp, .code = R.code, .pc = R.pc }, at) catch |e| {
            if (e != error.Exception or s.fiber == entry) return e;
            at = try cont.leave(s, R);
            continue;
        };
        R.st.* = s.stack.ptr;
        return;
    }
}

/// The registers of `run` that an unwind changes.
const Regs = struct {
    func: **const mod.Func,
    inst: **Instance,
    fp: *usize,
    sp: *usize,
    code: *[*]const Ins,
    pc: *usize,
};

/// Unwinds the exception `s.pending` from the instruction `at` of the
/// current function: the innermost `try_table` with a clause for it
/// takes it, in this frame or in a caller of this run. Each frame that
/// the exception leaves uses one compute unit. With no handler, the run
/// ends with `error.Exception`.
fn unwind(s: *Store, base_frames: usize, r: Regs, at_in: usize) Error!void {
    var at = at_in;
    const x = s.exns.items[@intCast(s.pending - 1)];
    try s.tick();
    while (true) {
        const f = r.func.*;
        var hi = f.handlers.len;
        while (hi > 0) {
            hi -= 1;
            const h = f.handlers[hi];
            if (at < h.start or at >= h.end) continue;
            for (f.catches[h.first .. h.first + h.n]) |c| {
                const all = c.kind == .catch_all or c.kind == .catch_all_ref;
                if (!all and r.inst.*.tags[c.tag] != x.tag) continue;
                const t = f.targets[c.target];
                const st = s.stack.ptr;
                var dst = r.fp.* + t.height;
                if (!all) {
                    @memcpy(st[dst .. dst + x.vals.len], x.vals);
                    dst += x.vals.len;
                }
                if (c.kind == .catch_ref or c.kind == .catch_all_ref) {
                    st[dst] = s.pending;
                    dst += 1;
                }
                r.sp.* = dst;
                r.pc.* = t.pc;
                return;
            }
        }
        if (s.frames.items.len == base_frames) return error.Exception;
        try s.tick();
        const fr = s.frames.pop().?;
        r.func.* = fr.func;
        r.inst.* = fr.inst;
        r.fp.* = fr.fp;
        r.code.* = fr.func.code.ptr;
        at = fr.pc - 1;
    }
}

/// The instructions with no control flow: each one changes the values at
/// the top of the stack `st[fp..sp]` and gives the new `sp`. The
/// interpreter inlines it, and the JIT calls `simpleOp` for the
/// instructions that it does not compile itself, so both run one code.
pub inline fn simple(s: *Store, inst: *Instance, st: [*]u64, fp: usize, sp_in: usize, ins: Ins) Error!usize {
    var sp = sp_in;
    switch (ins.op) {
        // `a` of drop and select, and `b` of the local instructions, is
        // the width in slots: 2 for a v128.
        op.fd...op.fd + 0x113 => sp = try @import("simd.zig").run(inst, st, sp, ins),
        op.fb...op.fb + 30 => sp = try @import("gc.zig").run(s, inst, st, sp, ins),
        op.fe...op.fe + 0x4e => sp = try @import("atomics.zig").run(s, inst, st, sp, ins),
        0xd3 => {
            sp -= 1;
            st[sp - 1] = ofBool(st[sp - 1] == st[sp]);
        },
        0x1a => sp -= if (ins.a == 2) 2 else 1,
        0x1b => if (ins.a == 2) {
            sp -= 3;
            if (u32of(st[sp + 2]) == 0) {
                st[sp - 2] = st[sp];
                st[sp - 1] = st[sp + 1];
            }
        } else {
            sp -= 2;
            if (u32of(st[sp + 1]) == 0) st[sp - 1] = st[sp];
        },
        0x20 => {
            st[sp] = st[fp + ins.a];
            sp += 1;
            if (ins.b == 2) {
                st[sp] = st[fp + ins.a + 1];
                sp += 1;
            }
        },
        0x21 => if (ins.b == 2) {
            sp -= 2;
            st[fp + ins.a] = st[sp];
            st[fp + ins.a + 1] = st[sp + 1];
        } else {
            sp -= 1;
            st[fp + ins.a] = st[sp];
        },
        0x22 => if (ins.b == 2) {
            st[fp + ins.a] = st[sp - 2];
            st[fp + ins.a + 1] = st[sp - 1];
        } else {
            st[fp + ins.a] = st[sp - 1];
        },
        0x23 => {
            st[sp] = inst.globals[ins.a].val;
            sp += 1;
            if (ins.b == 2) {
                st[sp] = inst.globals[ins.a].hi;
                sp += 1;
            }
        },
        0x24 => {
            if (ins.b == 2) {
                sp -= 1;
                inst.globals[ins.a].hi = st[sp];
            }
            sp -= 1;
            inst.globals[ins.a].val = st[sp];
        },
        0x25 => {
            const t = inst.tables[ins.a];
            const i = t.addr(st[sp - 1]);
            if (i >= t.refs.items.len) return error.OutOfBoundsTable;
            st[sp - 1] = t.refs.items[@intCast(i)];
        },
        0x26 => {
            sp -= 2;
            const t = inst.tables[ins.a];
            const i = t.addr(st[sp]);
            if (i >= t.refs.items.len) return error.OutOfBoundsTable;
            t.refs.items[@intCast(i)] = st[sp + 1];
        },
        inline 0x28...0x35 => |o| st[sp - 1] = try load(o, inst.mems[ins.a], st[sp - 1], ins.b),
        inline 0x36...0x3e => |o| {
            sp -= 2;
            try store(o, inst.mems[ins.a], st[sp], ins.b, st[sp + 1]);
        },
        0x3f => {
            st[sp] = inst.mems[ins.a].pages();
            sp += 1;
        },
        0x40 => {
            const m = inst.mems[ins.a];
            const d = m.addr(st[sp - 1]);
            st[sp - 1] = if (s.growMemory(m, d)) |old| old else if (m.is64) std.math.maxInt(u64) else 0xffff_ffff;
        },
        0x41, 0x42, 0x43, 0x44 => {
            st[sp] = ins.b;
            sp += 1;
        },
        0x45 => st[sp - 1] = ofBool(u32of(st[sp - 1]) == 0),
        inline 0x46...0x4f => |o| {
            sp -= 1;
            st[sp - 1] = ofBool(cmp32(o, u32of(st[sp - 1]), u32of(st[sp])));
        },
        0x50 => st[sp - 1] = ofBool(st[sp - 1] == 0),
        inline 0x51...0x5a => |o| {
            sp -= 1;
            st[sp - 1] = ofBool(cmp64(o, st[sp - 1], st[sp]));
        },
        inline 0x5b...0x60 => |o| {
            sp -= 1;
            st[sp - 1] = ofBool(fcmp(f32, o - 0x5b, f32of(st[sp - 1]), f32of(st[sp])));
        },
        inline 0x61...0x66 => |o| {
            sp -= 1;
            st[sp - 1] = ofBool(fcmp(f64, o - 0x61, f64of(st[sp - 1]), f64of(st[sp])));
        },
        0x67 => st[sp - 1] = @clz(u32of(st[sp - 1])),
        0x68 => st[sp - 1] = @ctz(u32of(st[sp - 1])),
        0x69 => st[sp - 1] = @popCount(u32of(st[sp - 1])),
        inline 0x6a...0x78 => |o| {
            sp -= 1;
            st[sp - 1] = try intOp32(o, u32of(st[sp - 1]), u32of(st[sp]));
        },
        0x79 => st[sp - 1] = @clz(st[sp - 1]),
        0x7a => st[sp - 1] = @ctz(st[sp - 1]),
        0x7b => st[sp - 1] = @popCount(st[sp - 1]),
        inline 0x7c...0x8a => |o| {
            sp -= 1;
            st[sp - 1] = try intOp64(o, st[sp - 1], st[sp]);
        },
        inline 0x8b...0x91 => |o| st[sp - 1] = bits32(funary(f32, o - 0x8b, f32of(st[sp - 1]))),
        inline 0x92...0x98 => |o| {
            sp -= 1;
            st[sp - 1] = bits32(fbinary(f32, o - 0x92, f32of(st[sp - 1]), f32of(st[sp])));
        },
        inline 0x99...0x9f => |o| st[sp - 1] = bits64(funary(f64, o - 0x99, f64of(st[sp - 1]))),
        inline 0xa0...0xa6 => |o| {
            sp -= 1;
            st[sp - 1] = bits64(fbinary(f64, o - 0xa0, f64of(st[sp - 1]), f64of(st[sp])));
        },
        inline 0xa7...0xc4, op.fc + 0...op.fc + 7 => |o| st[sp - 1] = try convert(o, st[sp - 1]),
        0xd0 => {
            st[sp] = 0;
            sp += 1;
        },
        0xd1 => st[sp - 1] = ofBool(st[sp - 1] == 0),
        0xd4 => if (st[sp - 1] == 0) return error.NullReference,
        0xd2 => {
            st[sp] = @as(u64, inst.funcs[ins.a]) + 1;
            sp += 1;
        },
        op.fc + 19, op.fc + 20 => {
            const x = @as(u128, st[sp - 3]) << 64 | st[sp - 4];
            const y = @as(u128, st[sp - 1]) << 64 | st[sp - 2];
            const z = if (ins.op == op.fc + 19) x +% y else x -% y;
            sp -= 2;
            st[sp - 2] = @truncate(z);
            st[sp - 1] = @truncate(z >> 64);
        },
        op.fc + 21 => {
            const z: i128 = @as(i128, @as(i64, @bitCast(st[sp - 2]))) * @as(i64, @bitCast(st[sp - 1]));
            const u: u128 = @bitCast(z);
            st[sp - 2] = @truncate(u);
            st[sp - 1] = @truncate(u >> 64);
        },
        op.fc + 22 => {
            const z = @as(u128, st[sp - 2]) * st[sp - 1];
            st[sp - 2] = @truncate(z);
            st[sp - 1] = @truncate(z >> 64);
        },
        op.fc + 8 => {
            sp -= 3;
            try memoryInit(inst.mems[@intCast(ins.b)], inst.datas[ins.a], st[sp], u32of(st[sp + 1]), u32of(st[sp + 2]));
            try s.bulk(u32of(st[sp + 2]));
        },
        op.fc + 9 => inst.datas[ins.a] = &.{},
        op.fc + 10 => {
            sp -= 3;
            const md = inst.mems[ins.a];
            const ms = inst.mems[@intCast(ins.b)];
            const d = md.addr(st[sp]);
            const src = ms.addr(st[sp + 1]);
            // The count is i64 only when both memories are of memory64.
            const n = if (md.is64 and ms.is64) st[sp + 2] else st[sp + 2] & 0xffff_ffff;
            if (src > ms.bytes.len or ms.bytes.len - src < n or d > md.bytes.len or md.bytes.len - d < n) return error.OutOfBoundsMemory;
            try s.bulk(n);
            const di: usize = @intCast(d);
            const si: usize = @intCast(src);
            const nn: usize = @intCast(n);
            if (md != ms) {
                @memcpy(md.bytes[di .. di + nn], ms.bytes[si .. si + nn]);
            } else @memmove(md.bytes[di .. di + nn], md.bytes[si .. si + nn]);
        },
        op.fc + 11 => {
            sp -= 3;
            const m = inst.mems[ins.a];
            const d = m.addr(st[sp]);
            const v: u8 = @truncate(st[sp + 1]);
            const n = m.addr(st[sp + 2]);
            if (d > m.bytes.len or m.bytes.len - d < n) return error.OutOfBoundsMemory;
            try s.bulk(n);
            const di: usize = @intCast(d);
            @memset(m.bytes[di .. di + @as(usize, @intCast(n))], v);
        },
        op.fc + 12 => {
            sp -= 3;
            try tableInit(s, inst, @intCast(ins.b), ins.a, inst.tables[@intCast(ins.b)].addr(st[sp]), u32of(st[sp + 1]), u32of(st[sp + 2]));
        },
        op.fc + 13 => s.dropElem(inst, ins.a),
        op.fc + 14 => {
            sp -= 3;
            const td = inst.tables[ins.a];
            const ts = inst.tables[@intCast(ins.b)];
            const d = td.addr(st[sp]);
            const src = ts.addr(st[sp + 1]);
            const n = if (td.is64 and ts.is64) st[sp + 2] else u32of(st[sp + 2]);
            if (src > ts.refs.items.len or ts.refs.items.len - src < n or d > td.refs.items.len or td.refs.items.len - d < n) return error.OutOfBoundsTable;
            try s.bulk(n);
            const di: usize = @intCast(d);
            const si: usize = @intCast(src);
            const ni: usize = @intCast(n);
            @memmove(td.refs.items[di .. di + ni], ts.refs.items[si .. si + ni]);
        },
        op.fc + 15 => {
            sp -= 1;
            const t = inst.tables[ins.a];
            const n = t.addr(st[sp]);
            st[sp - 1] = if (s.growTable(t, n, st[sp - 1])) |old| old else if (t.is64) std.math.maxInt(u64) else 0xffff_ffff;
        },
        op.fc + 16 => {
            st[sp] = inst.tables[ins.a].refs.items.len;
            sp += 1;
        },
        op.fc + 17 => {
            sp -= 3;
            const t = inst.tables[ins.a];
            const d = t.addr(st[sp]);
            const n = t.addr(st[sp + 2]);
            if (d > t.refs.items.len or t.refs.items.len - d < n) return error.OutOfBoundsTable;
            try s.bulk(n);
            const di: usize = @intCast(d);
            @memset(t.refs.items[di .. di + @as(usize, @intCast(n))], st[sp + 1]);
        },
        else => unreachable,
    }
    return sp;
}
