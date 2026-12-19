//! The Tcl parser and interpreter.
//!
//! `Parser` reads a script by the 12 rules of the Tcl language (Tcl.n)
//! and makes a `Script`: a list of commands, each a list of words, each
//! a literal, a substitution, or a sequence of both. A script is parsed
//! once. Each word of a command has a cache slot for the compiled script
//! or the compiled expression of its literal text, so a loop body or a
//! braced `expr` is not parsed again.
//!
//! `Interp` runs a script. All memory comes from one arena on the given
//! allocator, and `deinit` frees it in one step. A compute limit stops a
//! script that runs too long. Commands that reach the outside world do
//! not exist; `puts` writes to a callback.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
/// The process code of the target: `proc_windows.zig` on Windows.
const proc_mod = if (@import("builtin").os.tag == .windows) @import("proc_windows.zig") else @import("proc.zig");
const pty_mod = if (@import("builtin").os.tag == .windows) @import("pty_windows.zig") else @import("pty.zig");
const Allocator = std.mem.Allocator;
const value = @import("value.zig");
const expr = @import("expr.zig");
const cmds = @import("cmds.zig");
const builtinens = @import("builtinens.zig");
const vm = @import("vm.zig");
const aot = @import("wasm_aot/rt.zig");
const jit_mod = @import("jit.zig");
const thread_mod = @import("thread.zig");
const trace = @import("trace.zig");
const ns_mod = @import("ns.zig");
const coro = @import("coro.zig");
const infoframe = @import("infoframe.zig");
const features = @import("features.zig");
const Heap = @import("heap.zig").Heap;
const gc = @import("gc.zig");

/// True in a build with `-Dcheck-caches`: each hit of a call-site cache
/// is checked against a fresh lookup (docs/dev/design.md, the table of
/// caches).
pub const check_caches = @hasDecl(@import("build_options"), "check_caches") and @import("build_options").check_caches;
pub const Value = value.Value;

/// The return codes of Tcl other than "ok". The result of the
/// interpreter holds the error message or the returned value.
pub const Error = error{ OutOfMemory, TclError, TclReturn, TclBreak, TclContinue, TclCustom };

// The compiled form and the parser (`parse.zig`).
const parse = @import("parse.zig");
pub const VarRef = parse.VarRef;
pub const boxVar = parse.boxVar;
pub const Part = parse.Part;
pub const Word = parse.Word;
pub const ContWord = parse.ContWord;
pub const Cache = parse.Cache;
pub const Cmd = parse.Cmd;

/// An entry of `Interp.dyn_names`. The name string does not change
/// while it lives, and the entry keeps it alive.
pub const DynName = struct {
    name: []const u8 = "",
    epoch: u32 = 0,
    ns: [*]const u8 = "",
    cmd: ?*Command = null,
};
const dyn_names_len = 64;

/// The bytes at the addresses of `Interp.any_ns` and `Interp.obj_ns`.
var any_ns_mark: u8 = 0;
var obj_ns_mark: u8 = 0;
pub const Fast = parse.Fast;
pub const Script = parse.Script;
pub const Level = parse.Level;
pub const Parser = parse.Parser;
pub const Parts = parse.Parts;

// ---- Variables and frames ----

pub const ArrayMap = std.StringArrayHashMapUnmanaged(Value);

/// The block of an array: the elements, and the value of `array default`
/// (Tcl 9.1, TIP 508). Each `*ArrayMap` of a cell points at `map` of a
/// box, so the default is in the same block and the collector frees the
/// two together. Make each array with `newArray`.
pub const ArrayBox = struct {
    map: ArrayMap = .empty,
    default: ?Value = null,
};

/// A new empty array in a box.
pub fn newArray(a: Allocator) error{OutOfMemory}!*ArrayMap {
    const b = try a.create(ArrayBox);
    b.* = .{};
    return &b.map;
}

/// The default of the array `m`. Null when the array has none.
pub fn arrayDefault(m: *ArrayMap) *?Value {
    // `newArray` makes each map as a field of a box, so the box has its
    // own alignment.
    const b: *ArrayBox = @alignCast(@fieldParentPtr("map", m));
    return &b.default;
}

/// The element `key` of `m`, or the default of the array.
pub fn elemOrDefault(m: *ArrayMap, key: []const u8) ?Value {
    return m.get(key) orelse arrayDefault(m).*;
}

pub const Var = struct {
    v: union(enum) {
        undef,
        val: Value,
        /// A dict that only this cell can see. The bytecode updates it
        /// in place. Each general read makes it a plain value first.
        owned: Value,
        // The forms above take a plain store (`plainStore`).
        arr: *ArrayMap,
        link: *Var,
        /// A variable with traces. Only the general path reads it.
        traced: *trace.Traced,
        /// A link to one element of an array (`upvar a(i) x`).
        elem: *ElemLink,
        /// A variable of a deleted namespace, or an element of a deleted
        /// array, that a link still names. It reads as unset; a write
        /// through the link fails, as in Tcl (var-1.15).
        dead: Dead,
    } = .undef,
    next_free: ?*Var = null,

    /// True when a store can overwrite the cell. One compare of the tag
    /// covers the three plain forms.
    pub inline fn plainStore(cell: *const Var) bool {
        const Tag = std.meta.Tag(@TypeOf(cell.v));
        const tag: Tag = cell.v;
        return @backingInt(tag) <= @backingInt(Tag.owned);
    }

    /// The cell at the end of the links, with a plain value.
    pub inline fn settle(cell: *Var) *Var {
        if (cell.v == .val) return cell;
        return settleSlow(cell);
    }

    fn settleSlow(cell: *Var) *Var {
        var c = cell;
        while (c.v == .link) c = c.v.link;
        if (c.v == .owned) {
            // A copy first: the new union overlaps the old one.
            const v = c.v.owned;
            c.v = .{ .val = v };
        }
        return c;
    }

    /// The cell at the end of the links. An owned dict stays owned.
    pub inline fn target(cell: *Var) *Var {
        var c = cell;
        while (c.v == .link) c = c.v.link;
        return c;
    }

    /// The result of `info exists` for the cell at the end of the links.
    /// Reads no trace and keeps the ownership.
    pub fn exists(c: *const Var) bool {
        return switch (c.v) {
            .undef, .link, .dead => false,
            .val, .owned, .arr => true,
            // `tcl_precision` of a child exists before its first read: the
            // read makes it, as the trace of Tcl does.
            .traced => |t| t.inner != .undef or t.precision,
            .elem => |e| switch (e.array.v) {
                .arr => |m| m.contains(e.index),
                .traced => |t| t.inner == .arr and t.inner.arr.contains(e.index),
                else => false,
            },
        };
    }
};

/// Why a cell is dead: its namespace or its array went away.
pub const Dead = enum { namespace, array };

// The mark reads a cell by its tag (`Heap.markCell`, #2526): the numbers
// of `heap.zig` must be those of `Var`. A test checks the place of the tag.
comptime {
    const heap = @import("heap.zig");
    const Tag = std.meta.Tag(@FieldType(Var, "v"));
    std.debug.assert(@sizeOf(Var) == heap.cell_size);
    std.debug.assert(@offsetOf(Var, "next_free") == heap.cell_next);
    std.debug.assert(@offsetOf(Var, "v") == 0);
    var vt: u64 = 0;
    var pt: u64 = 0;
    for (@typeInfo(Tag).@"enum".field_names, @typeInfo(Tag).@"enum".field_values) |name, val| {
        const bit = @as(u64, 1) << val;
        if (std.mem.eql(u8, name, "val") or std.mem.eql(u8, name, "owned")) vt |= bit;
        if (std.mem.eql(u8, name, "arr") or std.mem.eql(u8, name, "link") or std.mem.eql(u8, name, "traced") or std.mem.eql(u8, name, "elem")) pt |= bit;
    }
    std.debug.assert(vt == heap.cell_value_tags and pt == heap.cell_ptr_tags);
}

test "the tag of a cell is the byte of heap.cell_tag, and its address the first word (#2526)" {
    const heap = @import("heap.zig");
    var other: Var = .{};
    const cells = [_]Var{ .{}, .{ .v = .{ .val = .{ .int = 3 } } }, .{ .v = .{ .link = &other } } };
    for (cells) |c| try std.testing.expectEqual(@as(u8, @backingInt(c.v)), std.mem.asBytes(&c)[heap.cell_tag]);
    const w: *const usize = @ptrCast(@alignCast(std.mem.asBytes(&cells[2])));
    try std.testing.expectEqual(@intFromPtr(&other), w.*);
}

pub const ElemLink = struct {
    /// The cell of the array and its name.
    array: *Var,
    name: []const u8,
    index: []const u8,
    /// The array went away after the link was made (`unset`). A write
    /// fails, as Tcl does for an element of a deleted array.
    dead: bool = false,
    /// The frame of the procedure whose variable holds the link. The
    /// link counts in `Interp.traces.vars` until that frame ends. Null
    /// for a link that a global or namespace variable holds, which
    /// counts while the interpreter lives.
    owner: ?*Frame = null,
};

/// An array element that owns its list: only the element holds the
/// buffer `obj`. `collections` is the count of collections when the
/// element got the buffer: after a collection, the address of `obj` can
/// belong to a new buffer, so the record is no longer valid.
pub const OwnedElem = struct {
    map: *ArrayMap,
    obj: *value.ListObj,
    collections: u64,
};

/// The value of an array element for a write in place whose result the
/// bytecode drops. `cell` is a cell on the native stack with the value
/// of the element: `.owned` when the element owns its list, `.val` in
/// the other case. The write goes through the functions of an owned
/// cell (`more.lsetOwned`, `dict.setOwnedPath`), and `finish` stores the
/// value of the cell back in the element.
pub const ElemPlace = struct {
    map: *ArrayMap,
    slot: *Value,
    cell: Var,

    /// Stores the value of `cell` in the element. When the cell owns a
    /// list, the element now owns it.
    pub fn finish(p: *ElemPlace, it: *Interp) void {
        it.owned_elem = null;
        switch (p.cell.v) {
            .owned => |v| {
                p.slot.* = v;
                if (v == .list) it.owned_elem = .{ .map = p.map, .obj = v.list.obj, .collections = it.heap.collections };
            },
            .val => |v| p.slot.* = v,
            else => unreachable,
        }
    }
};

/// The mark in `next_free` of a link cell whose link has no count in
/// `Interp.var_links` (`Interp.linkFast`). A cell that is a link has no
/// place in the free list, so the field is free for the mark.
pub var uncounted: Var = .{};

pub const VarEntry = struct { name: []const u8, cell: *Var };

/// The values of `Interp.hold`: each value one time in `list`, with its
/// count of holds in `counts`, and its place in `list` in the table `at`.
/// A hold and a release take constant time. The collector marks the
/// words of `list`.
pub const Holds = struct {
    list: std.ArrayList(Value) = .empty,
    counts: std.ArrayList(u32) = .empty,
    at: std.AutoHashMapUnmanaged(Key, u32) = .empty,

    /// The identity of a value: its kind and the bits of its payload. Two
    /// values with the same key are the same value of `std.meta.eql`,
    /// except a double, which compares its bits.
    const Key = struct { tag: u8, a: u64, b: u64 };

    fn keyOf(v: Value) Key {
        return switch (v) {
            .int => |i| .{ .tag = 0, .a = @bitCast(i), .b = 0 },
            .double => |d| .{ .tag = 1, .a = @bitCast(d), .b = 0 },
            .str => |t| .{ .tag = 2, .a = @intFromPtr(t.ptr), .b = t.len },
            .list => |l| .{ .tag = 3, .a = @intFromPtr(l.obj), .b = l.len },
            .tensor => |t| .{ .tag = 4, .a = @intFromPtr(t), .b = 0 },
            .bytes => |b| .{ .tag = 5, .a = @intFromPtr(b), .b = 0 },
            .series => |s| .{ .tag = 6, .a = @intFromPtr(s), .b = 0 },
        };
    }

    pub fn hold(h: *Holds, a: Allocator, v: Value) Allocator.Error!void {
        const g = try h.at.getOrPut(a, keyOf(v));
        if (g.found_existing) {
            h.counts.items[g.value_ptr.*] += 1;
            return;
        }
        errdefer _ = h.at.remove(keyOf(v));
        try h.list.ensureUnusedCapacity(a, 1);
        try h.counts.ensureUnusedCapacity(a, 1);
        g.value_ptr.* = @intCast(h.list.items.len);
        h.list.appendAssumeCapacity(v);
        h.counts.appendAssumeCapacity(1);
    }

    pub fn release(h: *Holds, v: Value) void {
        const k = keyOf(v);
        const i = h.at.get(k) orelse return;
        h.counts.items[i] -= 1;
        if (h.counts.items[i] > 0) return;
        _ = h.at.remove(k);
        const last = h.list.items.len - 1;
        if (i != last) {
            h.list.items[i] = h.list.items[last];
            h.counts.items[i] = h.counts.items[last];
            h.at.putAssumeCapacity(keyOf(h.list.items[i]), i);
        }
        h.list.items.len = last;
        h.counts.items.len = last;
    }

    pub fn clear(h: *Holds) void {
        h.list.clearRetainingCapacity();
        h.counts.clearRetainingCapacity();
        h.at.clearRetainingCapacity();
    }

    pub fn deinit(h: *Holds, a: Allocator) void {
        h.list.deinit(a);
        h.counts.deinit(a);
        h.at.deinit(a);
    }
};

test "Holds counts each hold of a value" {
    const a = std.testing.allocator;
    var h: Holds = .{};
    defer h.deinit(a);
    const s1: Value = .{ .str = "one" };
    const s2: Value = .{ .str = "two" };
    try h.hold(a, s1);
    try h.hold(a, s2);
    try h.hold(a, s1);
    try std.testing.expectEqual(2, h.list.items.len);
    h.release(s1);
    try std.testing.expectEqual(2, h.list.items.len);
    h.release(s1);
    try std.testing.expectEqual(1, h.list.items.len);
    try std.testing.expect(std.meta.eql(h.list.items[0], s2));
    // The moved value keeps its place in the table.
    h.release(s2);
    try std.testing.expectEqual(0, h.list.items.len);
    h.release(s2);
    for (0..1000) |i| try h.hold(a, .{ .int = @intCast(i) });
    for (0..1000) |i| h.release(.{ .int = @intCast(i) });
    try std.testing.expectEqual(0, h.list.items.len);
}

pub const Frame = struct {
    vars: std.ArrayList(VarEntry) = .empty,
    /// A hash index of `vars` for a frame with many variables: the
    /// position of the first entry of each name. It covers the first
    /// `indexed` entries. A frame with few variables has no index.
    index: std.StringHashMapUnmanaged(u32) = .empty,
    indexed: u32 = 0,
    /// The names that left `index` since its last rehash. Each one
    /// leaves a tombstone, which a search must step over, so `tidy`
    /// rehashes the map when they fill half of its free slots, as
    /// `Commands.tidy` does (ztcl#2518).
    removed: u32 = 0,
    /// The words of the call, for `info level`.
    argv: []const Value = &.{},
    parent: ?*Frame = null,
    level: u32 = 0,
    /// The namespace of a `namespace eval` frame, or null. A name that
    /// is not in such a frame is a variable of the namespace.
    ns: ?[]const u8 = null,
    /// The namespace where the code of the frame runs.
    space: []const u8 = "",
    /// The command that `tailcall` scheduled in this frame, and the
    /// namespace of the frame. `popFrame` hands both to the caller.
    tail: ?[]const Value = null,
    tail_ns: []const u8 = "",
    /// The name of the command as `tailcall` resolved it.
    tail_name: Value = Value.empty,
    /// The next frame of the free list.
    next_free: ?*Frame = null,
    /// The first `own` entries of `vars` belong to the frame: their
    /// cells are in no free list, and the entries stay in the buffer
    /// after the frame ends. `own_code` is the Code that named them. A
    /// fast call of the same Code uses the entries again.
    own: u32 = 0,
    own_code: ?*const vm.Code = null,
    /// True when a cell of the frame was made a link: `popFrame` then
    /// takes the links out of `Interp.var_links`.
    links: bool = false,
    /// The body of a proc whose result the caller drops, or null. An
    /// `lset` that is the last instruction of this body before `ret`
    /// keeps the list of its cell owned, as an `lset` whose result the
    /// bytecode drops does (`vm.lsetOp`).
    drop_code: ?*const vm.Code = null,
    /// The level of `info frame` of a proc frame. `lv.next` is the list
    /// of levels at the push of each frame, and the pop sets it back.
    lv: Level = .{},

    /// The frames with at least this many variables use the index.
    const index_from = 32;

    /// The position of the first entry of a name, or null. A frame with
    /// many variables first adds its new entries to the index, so the
    /// cost of a search does not grow with the count of variables. If
    /// the index cannot grow, the search reads each entry.
    pub inline fn find(f: *Frame, a: Allocator, name: []const u8) ?usize {
        if (f.vars.items.len >= index_from) return f.findIndexed(a, name);
        return linear(f.vars.items, name);
    }

    fn linear(items: []const VarEntry, name: []const u8) ?usize {
        for (items, 0..) |e, i| if (Interp.sameName(e.name, name)) return i;
        return null;
    }

    noinline fn findIndexed(f: *Frame, a: Allocator, name: []const u8) ?usize {
        const items = f.vars.items;
        while (f.indexed < items.len) : (f.indexed += 1) {
            const gop = f.index.getOrPut(a, items[f.indexed].name) catch return linear(items, name);
            if (!gop.found_existing) gop.value_ptr.* = f.indexed;
        }
        return if (f.index.get(name)) |i| i else null;
    }

    /// Drops the hash index after entries left `vars`. The next search
    /// makes it again.
    pub fn resetIndex(f: *Frame) void {
        f.dropIndex();
    }

    noinline fn dropIndex(f: *Frame) void {
        @branchHint(.cold);
        f.index.clearRetainingCapacity();
        f.indexed = 0;
        f.removed = 0;
    }

    /// Rehashes `index` when the tombstones of removed names fill half
    /// of its free slots.
    fn tidy(f: *Frame) void {
        f.removed +|= 1;
        const room = f.index.capacity() - f.index.count();
        if (f.removed < room / 2) return;
        f.index.rehash(std.hash_map.StringContext{});
        f.removed = 0;
    }
};

// ---- Commands ----

pub const NativeFn = *const fn (it: *Interp, argv: []const Value, cmd: ?*Cmd) Error!Value;

pub const Param = struct { name: []const u8, default: ?Value = null };

pub const Proc = struct {
    params: []const Param,
    has_args: bool,
    body: Value,
    /// The namespace where the proc runs.
    ns: []const u8 = "",
    script: ?*Script = null,
    /// The bytecode of the body. The first call makes it.
    code: ?*vm.Code = null,
    params_text: Value,
    /// The namespace word of a lambda from a string, for a hit of
    /// `caches.lambda`. A lambda from a list reads its third item.
    lambda_ns: ?Value = null,
    /// The file and the line of the body, when the body is a literal
    /// word of a file (TIP 280). A line of 0 is no place.
    file: []const u8 = "",
    line: u32 = 0,
    /// The source text with backslash-newlines that the body comes from,
    /// and its value, which has the text of the body: the braced body
    /// itself, or a braced word around the command `proc`. `info frame`
    /// counts the lines of the backslash-newlines from them.
    body_source: []const u8 = "",
    body_value: []const u8 = "",
    /// A number of its own for each proc that `proc` makes, from 1. The
    /// inline code of tier 2 compares it to know the body that it copied.
    /// A copy of the interp keeps it: the body is the same.
    id: u64 = 0,

    /// The counter has the size of a pointer: wasm32 has no atomic of 64
    /// bits. Only 64-bit targets inline a proc, and there it has 64 bits.
    var next_id: std.atomic.Value(usize) = .init(0);

    pub fn newId() u64 {
        return next_id.fetchAdd(1, .monotonic) + 1;
    }
};

pub const Command = struct {
    name: []const u8,
    impl: union(enum) { native: NativeFn, proc: *Proc },
    /// Data of the embedder for a native command.
    ctx: ?*anyopaque = null,
    /// The command and execution traces.
    traces: ?*trace.CmdTraces = null,
    /// A command of `tsv.zig` such as `tsv::set`. While its key is in
    /// the namespace `tsv`, the count of shadows of `Commands` does not
    /// count it.
    tsv_op: bool = false,
    /// True once `namespace import` gave the command a second key. A
    /// `proc` of the same name then moves those keys to the new command.
    imported: bool = false,
    /// Runs when a script deletes the command: the delete proc of a
    /// command of a C package.
    on_delete: ?*const fn (it: *Interp, c: *Command) void = null,
    /// The capabilities that a hidden command of a safe child needs: the
    /// child has them only while `interp invokehidden` runs the command,
    /// and for good after `interp expose` (`child.zig`, `hideCaps`).
    needs: u64 = 0,
};

/// Runs a command value: a command with a native target and no name in
/// a namespace, such as the target of a trace of a C package
/// (`trace.addTarget`). The call needs no lookup: the call site that
/// the target gets has the command resolved for the current epoch.
/// `argv[0]` is the name word of the call.
pub fn callTarget(it: *Interp, c: *Command, argv: []const Value) Error!Value {
    var site: Cmd = .{ .words = &.{}, .cache = undefined, .line = 0, .has_expand = false, .resolved = c, .epoch = it.epoch, .ns = it.ns.ptr };
    return switch (c.impl) {
        .native => |f| f(it, argv, &site),
        .proc => it.fail("a command value needs a native target", .{}),
    };
}

/// The command table: a hash map from the full name to the command. It
/// also counts the keys in a namespace whose last part is an inlined
/// name of the bytecode. With the count, the guard of the bytecode
/// checks the table with a fixed number of lookups (`vm.recheck`).
/// The first check counts the keys one time. Each later change of the
/// table then updates the count, so the start of an interpreter does
/// not test each new key.
/// Removes `key` from the string map `m`, and gives true when it was
/// there. A remove leaves a tombstone, and the map of the standard library
/// gives the slot back to its room with no rehash: the map then never
/// grows, and a search for a missing key walks over each tombstone. A map
/// that gains and loses one key for each object fills up with them, and
/// the time of a script grows with the square of its objects (#2518). So
/// the map rehashes in place when the tombstones fill half of its free
/// slots, as `Frame.tidy` and `Commands.tidy` do. `removed` counts the
/// removes since the last rehash.
pub fn removeTidy(m: anytype, removed: *u32, key: []const u8) bool {
    if (!m.remove(key)) return false;
    removed.* +|= 1;
    const room = m.capacity() - m.count();
    if (removed.* < room / 2) return true;
    m.rehash(std.hash_map.StringContext{});
    removed.* = 0;
    return true;
}

test "removeTidy keeps a string map with no tombstones in its way (ztcl#2518)" {
    const a = std.testing.allocator;
    var m: std.StringHashMapUnmanaged(u32) = .empty;
    defer m.deinit(a);
    var removed: u32 = 0;
    var buf: [32]u8 = undefined;
    // One key in, one key out, many times: the room stays as it was, and
    // each search still finds a free slot soon.
    try m.put(a, "keep", 1);
    const cap = m.capacity();
    for (0..10_000) |i| {
        const k = try std.fmt.bufPrint(&buf, "oo::Obj{d}", .{i});
        try m.put(a, k, 1);
        try std.testing.expect(removeTidy(&m, &removed, k));
        try std.testing.expect(removed <= (m.capacity() - m.count()) / 2);
    }
    try std.testing.expectEqual(cap, m.capacity());
    try std.testing.expect(!removeTidy(&m, &removed, "gone"));
    try std.testing.expectEqual(@as(?u32, 1), m.get("keep"));
}

pub const Commands = struct {
    /// The map keeps each key as a full name, with its leading "::", so
    /// a stored name reads as a name from the global namespace (#1905).
    /// The hash and the compare skip the leading "::", so a lookup takes
    /// either form with no copy, and each name gives back the key with
    /// no "::", as before.
    pub const Map = std.HashMapUnmanaged([]const u8, *Command, Ctx, std.hash_map.default_max_load_percentage);
    pub const Ctx = struct {
        pub fn hash(_: Ctx, k: []const u8) u64 {
            return std.hash.Wyhash.hash(0, bare(k));
        }
        pub fn eql(_: Ctx, x: []const u8, y: []const u8) bool {
            return std.mem.eql(u8, bare(x), bare(y));
        }
    };
    map: Map = .empty,
    /// The count of the commands of each namespace, by the name of the
    /// namespace without "::" ("" for the global namespace), for the
    /// fast path of `namespace delete` (`ns.NsIndex`). It is valid only
    /// when `per_ns_valid` is true.
    per_ns: std.StringHashMapUnmanaged(u32) = .empty,
    per_ns_valid: bool = false,
    /// The removes of `per_ns` since its last rehash (`removeTidy`).
    per_ns_removed: u32 = 0,
    /// The keys with "::" whose last part is an inlined name. It is
    /// valid only when `counted` is true.
    shadows: u32 = 0,
    counted: bool = false,
    /// A key that is not of the forms of the commands of an object,
    /// `oo::Obj<digits>` and `oo::Obj<digits>::NAME`, has the text "Obj".
    /// It never goes back to false. `Interp.addCommand` reads it.
    obj_text: bool = false,
    /// The count of keys `oo::Obj<digits>::NAME` with a NAME other than
    /// `my` and `myclass`. `Interp.siteNs` reads it.
    obj_ns_cmds: u32 = 0,
    /// The removals since the last rehash: each leaves a tombstone.
    removed: u32 = 0,

    pub const empty: Commands = .{};

    /// The name without its leading "::".
    pub fn bare(k: []const u8) []const u8 {
        return if (k.len >= 2 and k[0] == ':' and k[1] == ':') k[2..] else k;
    }

    /// True for a key with "::" whose last part is an inlined name. The
    /// test reads only the end of the key: for each length of an
    /// inlined name that ends with the last byte, it checks for "::"
    /// before that many bytes. The leading "::" of a key does not count.
    fn shadow(stored: []const u8) bool {
        const key = bare(stored);
        var lens = vm.inline_lens[if (key.len > 0) key[key.len - 1] else 0];
        while (lens != 0) : (lens &= lens - 1) {
            const k = @ctz(lens);
            if (key.len < k + 2) break;
            const at = key.len - k;
            if (key[at - 1] == ':' and key[at - 2] == ':') return vm.isInlineName(key[at..]);
        }
        return false;
    }

    /// `shadow` for a key and its command. A command of `tsv.zig` such
    /// as `tsv::set` is no shadow while its key is in the namespace
    /// `tsv`, so the inline forms stay on. Compiled code in the
    /// namespace `tsv` runs the core command.
    pub fn shadowOf(key: []const u8, c: *const Command) bool {
        if (!shadow(key)) return false;
        return !(c.tsv_op and std.mem.startsWith(u8, bare(key), "tsv::"));
    }

    /// The count of shadows. The first call reads each key.
    pub fn shadowCount(t: *Commands) u32 {
        if (!t.counted) {
            var n: u32 = 0;
            var iter = t.map.iterator();
            while (iter.next()) |e| {
                if (shadowOf(e.key_ptr.*, e.value_ptr.*)) n += 1;
            }
            t.shadows = n;
            t.counted = true;
        }
        return t.shadows;
    }

    pub fn count(t: *const Commands) u32 {
        return t.map.count();
    }

    pub fn get(t: *const Commands, key: []const u8) ?*Command {
        return t.map.get(key);
    }

    /// The stored key of `key`, without its leading "::".
    pub fn getKey(t: *const Commands, key: []const u8) ?[]const u8 {
        return bare(t.map.getKey(key) orelse return null);
    }

    /// The stored key of `key`: the full name, with "::".
    pub fn fullKey(t: *const Commands, key: []const u8) ?[]const u8 {
        return t.map.getKey(key);
    }

    pub fn contains(t: *const Commands, key: []const u8) bool {
        return t.map.contains(key);
    }

    /// An entry of `iterator`: the key without its leading "::". The
    /// pointer to the key is valid until the next call of `next`.
    pub const Entry = struct { key_ptr: *const []const u8, value_ptr: **Command };

    pub const Iterator = struct {
        inner: Map.Iterator,
        cur: []const u8 = "",
        pub fn next(i: *Iterator) ?Entry {
            const e = i.inner.next() orelse return null;
            i.cur = bare(e.key_ptr.*);
            return .{ .key_ptr = &i.cur, .value_ptr = e.value_ptr };
        }
    };

    pub const KeyIterator = struct {
        inner: Map.KeyIterator,
        cur: []const u8 = "",
        pub fn next(i: *KeyIterator) ?*const []const u8 {
            const k = i.inner.next() orelse return null;
            i.cur = bare(k.*);
            return &i.cur;
        }
    };

    pub fn iterator(t: *const Commands) Iterator {
        return .{ .inner = t.map.iterator() };
    }

    pub fn keyIterator(t: *const Commands) KeyIterator {
        return .{ .inner = t.map.keyIterator() };
    }

    /// The namespace of a key, without "::".
    pub fn spaceOf(key: []const u8) []const u8 {
        const k = bare(key);
        return if (std.mem.lastIndexOf(u8, k, "::")) |i| k[0..i] else "";
    }

    /// The count of the commands of the namespace `space`. Valid only
    /// when `per_ns_valid` is true.
    pub fn countIn(t: *const Commands, space: []const u8) u32 {
        return t.per_ns.get(space) orelse 0;
    }

    /// Counts the commands of each namespace again.
    pub fn recount(t: *Commands, a: Allocator) Allocator.Error!void {
        t.per_ns = .empty;
        t.per_ns_removed = 0;
        t.per_ns_valid = false;
        var iter = t.map.keyIterator();
        while (iter.next()) |k| {
            const gop = try t.per_ns.getOrPut(a, spaceOf(k.*));
            gop.value_ptr.* = if (gop.found_existing) gop.value_ptr.* + 1 else 1;
        }
        t.per_ns_valid = true;
    }

    /// Puts `c` under `key`. A new key is stored with its leading "::".
    pub fn put(t: *Commands, a: Allocator, key: []const u8, c: *Command) Allocator.Error!void {
        t.tidy();
        const gop = try t.map.getOrPut(a, key);
        if (!gop.found_existing) {
            gop.key_ptr.* = try withColons(a, key);
            if (t.per_ns_valid) {
                const n = t.per_ns.getOrPut(a, spaceOf(gop.key_ptr.*)) catch |e| {
                    t.per_ns_valid = false;
                    return e;
                };
                n.value_ptr.* = if (n.found_existing) n.value_ptr.* + 1 else 1;
            }
            if (oddObjText(key)) t.obj_text = true;
            if (objNsExtra(key)) t.obj_ns_cmds += 1;
        }
        if (t.counted) {
            const was = gop.found_existing and shadowOf(key, gop.value_ptr.*);
            const now = shadowOf(key, c);
            if (now and !was) t.shadows += 1;
            if (was and !now) t.shadows -= 1;
        }
        gop.value_ptr.* = c;
    }

    /// True when `key` has the text "Obj" outside the forms
    /// `oo::Obj<digits>` and `oo::Obj<digits>::NAME`, where NAME has no
    /// "Obj".
    fn oddObjText(stored: []const u8) bool {
        const key = bare(stored);
        const rest = if (std.mem.startsWith(u8, key, "oo::Obj")) key["oo::Obj".len..] else key;
        return std.mem.indexOf(u8, rest, "Obj") != null;
    }

    /// The object name `oo::Obj<digits>` of a key of that form, or of
    /// the form `oo::Obj<digits>::NAME`; else null.
    pub fn objPart(stored: []const u8) ?[]const u8 {
        const key = bare(stored);
        if (!std.mem.startsWith(u8, key, "oo::Obj")) return null;
        var i: usize = "oo::Obj".len;
        while (i < key.len and std.ascii.isDigit(key[i])) i += 1;
        if (i == "oo::Obj".len) return null;
        if (i == key.len or std.mem.startsWith(u8, key[i..], "::")) return key[0..i];
        return null;
    }

    /// True for a key `oo::Obj<digits>::NAME` with a NAME other than
    /// `my` and `myclass`.
    fn objNsExtra(stored: []const u8) bool {
        const key = bare(stored);
        const obj = objPart(key) orelse return false;
        if (obj.len == key.len) return false;
        const name = key[obj.len + 2 ..];
        return !std.mem.eql(u8, name, "my") and !std.mem.eql(u8, name, "myclass");
    }

    /// True when `ns` is a namespace name of the form `oo::Obj<digits>`,
    /// other than `oo::Obj1` and `oo::Obj2`, the namespaces of the root
    /// classes, which have no path of `newObject`.
    pub fn isObjNs(ns: []const u8) bool {
        const obj = objPart(ns) orelse return false;
        if (obj.len != ns.len) return false;
        return !(ns.len == "oo::Obj1".len and (ns[ns.len - 1] == '1' or ns[ns.len - 1] == '2'));
    }

    /// Removes the tombstones of the map when they fill half of the slots
    /// that hold no key.
    /// A removal of std leaves a tombstone and gives its slot back to
    /// the count of free slots, so the map does not grow, and a new key
    /// takes a tombstone only when its probe run passes one. A script
    /// that makes and destroys objects in a loop fills each free slot
    /// with a tombstone. A lookup of a name that is not in the map then
    /// reads the whole map, and the interpreter looks up such names on
    /// each call from a namespace. The rehash moves the keys in place
    /// and allocates nothing. An insert can move the keys too, so no
    /// caller keeps a pointer into the map across `put`. The map holds
    /// keys in at most 80% of its slots, so each rehash follows at least
    /// capacity / 10 removals, and its cost for each removal stays
    /// constant.
    fn tidy(t: *Commands) void {
        const room = t.map.capacity() - t.map.count();
        if (t.removed == 0 or t.removed < room / 2) return;
        t.map.rehash(Ctx{});
        t.removed = 0;
    }

    fn withColons(a: Allocator, key: []const u8) Allocator.Error![]const u8 {
        if (key.len >= 2 and key[0] == ':' and key[1] == ':') return key;
        const k = try a.alloc(u8, key.len + 2);
        k[0] = ':';
        k[1] = ':';
        @memcpy(k[2..], key);
        return k;
    }

    pub const KV = struct { key: []const u8, value: *Command };

    pub fn remove(t: *Commands, key: []const u8) bool {
        return t.fetchRemove(key) != null;
    }

    /// Removes `key`, and gives the key without its leading "::".
    pub fn fetchRemove(t: *Commands, key: []const u8) ?KV {
        const kv = t.map.fetchRemove(key) orelse return null;
        t.removed +|= 1;
        if (t.counted and shadowOf(kv.key, kv.value)) t.shadows -= 1;
        if (t.per_ns_valid) {
            const space = spaceOf(kv.key);
            if (t.per_ns.getPtr(space)) |n| {
                n.* -= 1;
                if (n.* == 0) _ = removeTidy(&t.per_ns, &t.per_ns_removed, space);
            } else t.per_ns_valid = false;
        }
        if (objNsExtra(kv.key)) t.obj_ns_cmds -= 1;
        return .{ .key = bare(kv.key), .value = kv.value };
    }

    pub fn ensureTotalCapacity(t: *Commands, a: Allocator, n: u32) Allocator.Error!void {
        return t.map.ensureTotalCapacity(a, n);
    }

    /// For a copy of a table: `key` is a full key of another table.
    pub fn getOrPutAssumeCapacity(t: *Commands, key: []const u8) Map.GetOrPutResult {
        std.debug.assert(key.len >= 2 and key[0] == ':' and key[1] == ':');
        const gop = t.map.getOrPutAssumeCapacity(key);
        if (t.counted and !gop.found_existing and shadow(key)) t.shadows += 1;
        t.per_ns_valid = false;
        if (!gop.found_existing and oddObjText(key)) t.obj_text = true;
        if (!gop.found_existing and objNsExtra(key)) t.obj_ns_cmds += 1;
        return gop;
    }
};

/// One result of `vm.shadowReached`: the namespace, the epoch of the
/// check, and the result. A change of a command or of a namespace path
/// changes the epoch.
pub const ShadowSeen = struct {
    ns: [*]const u8 = undefined,
    len: usize = 0,
    epoch: u32 = 0,
    reached: bool = false,
};

/// Where `puts` writes.
pub const Output = struct {
    ctx: ?*anyopaque = null,
    write: *const fn (ctx: ?*anyopaque, bytes: []const u8) void,
    /// The output of `puts stderr`, with `err_ctx`. With null it goes to
    /// `write`, as the output of `puts stdout` does.
    err: ?*const fn (ctx: ?*anyopaque, bytes: []const u8) void = null,
    err_ctx: ?*anyopaque = null,
};

/// Counts the bytes that the arena holds from the allocator of the
/// embedder. The memory limit of the interpreter reads the count.
pub const Counting = struct {
    child: Allocator,
    used: usize = 0,
    /// The highest value that `used` had.
    mem_peak: usize = 0,
    /// The value that a limit check reads: `used`, or the largest number
    /// when a collection is due. One compare serves both checks.
    trip: usize = 0,
    /// The value of `used` at which a collection is due.
    gc_at: usize = @import("heap.zig").min_threshold,
    /// The counters of the child interpreters. A child shares the heap
    /// of its root, so its `used` follows the count of the root. This
    /// keeps the check of the memory limit one load in each interpreter.
    followers: ?*Counting = null,
    next_follower: ?*Counting = null,
    /// True after the counter refused a request above the hard cap. The
    /// next limit check then stops the script, and `catch` cannot catch
    /// the error. `evalTop` clears the flag.
    refused: bool = false,
    /// True while the top level stores an error in `errorInfo` and
    /// `errorCode`. A request can then go `report_grace` bytes above the
    /// hard cap, so the error of the memory limit reaches the caller.
    reporting: bool = false,
    /// True while a top-level eval runs that started with live data
    /// above the memory limit. Only the hard cap then applies, so the
    /// script can free the data. A collection that brings `used` below
    /// the limit clears the flag.
    over_start: bool = false,
    /// The spans that the heap freed, kept for the next span of the same
    /// length. See `Spare`.
    spare: Spare = .{},

    /// Free blocks of 4 KiB to 64 KiB with an alignment of 4 KiB, which
    /// are the pages of the spans of the heap. `free` pushes a block on
    /// the list of its length after the count goes down, and `alloc` pops
    /// one after the count goes up. So `used` is the same as with the
    /// child allocator, and the process does not map and clear the pages
    /// again after each collection. The first word of a free block is the
    /// address of the next block of its list.
    pub const Spare = struct {
        lists: [17]?*Node = @splat(null),
        /// The bytes of the blocks in the lists.
        bytes: usize = 0,
        /// The most bytes that the lists keep. An embedder can set 0.
        max: usize = @import("heap.zig").min_threshold,

        const Node = struct { next: ?*Node };
        const page = 4096;

        fn index(len: usize, alignment: Alignment) ?usize {
            if (alignment.toByteUnits() != page or len % page != 0 or len > 16 * page) return null;
            return len / page;
        }
    };

    /// Gives each block of the spare lists to the child allocator.
    pub fn releaseSpare(c: *Counting) void {
        for (&c.spare.lists, 0..) |*head, i| {
            while (head.*) |n| {
                head.* = n.next;
                const mem: [*]u8 = @ptrCast(n);
                c.child.rawFree(mem[0 .. i * Spare.page], .fromByteUnits(Spare.page), 0);
            }
        }
        c.spare.bytes = 0;
    }

    /// The value of `trip` for the counts: the largest number when a
    /// collection is due or a request was refused, 0 after a start over
    /// the limit, and `used` otherwise.
    fn tripOf(c: *const Counting) usize {
        return if (c.used >= c.gc_at or c.refused)
            std.math.maxInt(usize)
        else if (c.over_start)
            0
        else
            c.used;
    }

    fn sync(c: *Counting) void {
        c.mem_peak = @max(c.mem_peak, c.used);
        c.trip = c.tripOf();
        var f = c.followers;
        while (f) |x| : (f = x.next_follower) {
            x.used = c.used;
            x.trip = c.trip;
            x.refused = c.refused;
            x.over_start = c.over_start;
        }
    }

    /// The bytes above the hard cap for the report of an error at the top
    /// level (`reporting`).
    pub const report_grace: usize = 64 << 10;

    /// True when `more` bytes fit below the hard cap: twice the memory
    /// limit of the root interpreter. Each growth step of a builder,
    /// such as the string form of a large list, gets its memory through
    /// this check. So the cap holds inside one command, before the next
    /// limit check. A request above the cap sets `refused` and fails.
    fn fits(c: *Counting, more: usize) bool {
        const root: *const Interp = @alignCast(@fieldParentPtr("counter", c));
        // The report of an error at the top level can go `report_grace`
        // bytes above the cap, so the error of the memory limit reaches
        // the caller.
        const grace: usize = if (c.reporting) report_grace else 0;
        if (c.used +| more <= (root.mem_limit +| root.mem_limit) +| grace) return true;
        // A cancel stores zero in `mem_limit` until the next check point.
        // The cap then comes from the limit before the cancel.
        if (root.cancel_flags.load(.acquire) != 0) {
            const lim = @atomicLoad(usize, &root.cancel_mem, .acquire);
            if (c.used +| more <= (lim +| lim) +| grace) return true;
        }
        // A stop of a thread stores zero in `mem_limit` for a moment. The
        // cap then comes from the limit of its worker.
        if (comptime thread_mod.supported) {
            const lim = thread_mod.limitOf(root);
            if (c.used +| more <= (lim +| lim) +| grace) return true;
        }
        c.refused = true;
        c.sync();
        return false;
    }

    /// The check of the hard cap for `more` bytes that a value takes
    /// with no allocation, such as a string that two interpreters of
    /// one heap share. It sets `refused` as `fits` does.
    pub fn admits(c: *Counting, more: usize) bool {
        return c.fits(more);
    }

    /// The check of a growth in place to `new_len` bytes. The check uses
    /// the full new length, as the copy to a new block does. The child
    /// allocator grows a block in place only when the next addresses are
    /// free, and the JIT regions and the system change those addresses.
    /// So a check of only the added bytes stops a script at a different
    /// point with the JIT on and off.
    fn fitsGrowth(c: *Counting, new_len: usize) bool {
        if (!c.fits(new_len)) return false;
        c.mem_peak = @max(c.mem_peak, c.used +| new_len);
        return true;
    }

    /// The charge of a span of the page pool of the heap (`Heap.Charge`):
    /// the same count and the same check as an allocation of the bytes.
    pub fn chargeSpan(ctx: *anyopaque, len: usize, add: bool) bool {
        const c: *Counting = @ptrCast(@alignCast(ctx));
        if (add) {
            if (!c.fits(len)) return false;
            c.used += len;
        } else c.used -= len;
        c.sync();
        return true;
    }

    /// Clears `refused` after the error reached the top level.
    pub fn clearRefused(c: *Counting) void {
        if (!c.refused) return;
        c.refused = false;
        c.sync();
    }

    pub fn setOverStart(c: *Counting, on: bool) void {
        if (c.over_start == on) return;
        c.over_start = on;
        c.sync();
    }

    /// Sets the value of `used` at which the next collection is due.
    pub fn rearm(c: *Counting, at: usize) void {
        c.gc_at = at;
        c.sync();
    }

    pub fn follow(c: *Counting, x: *Counting) void {
        x.used = c.used;
        x.trip = c.trip;
        x.next_follower = c.followers;
        c.followers = x;
    }

    pub fn unfollow(c: *Counting, x: *Counting) void {
        var link = &c.followers;
        while (link.*) |f| : (link = &f.next_follower) {
            if (f == x) {
                link.* = f.next_follower;
                return;
            }
        }
    }

    const Alignment = std.mem.Alignment;

    pub fn allocator(c: *Counting) Allocator {
        return .{ .ptr = c, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn alloc(ctx: *anyopaque, len: usize, alignment: Alignment, ra: usize) ?[*]u8 {
        const c: *Counting = @ptrCast(@alignCast(ctx));
        if (!c.fits(len)) return null;
        if (Spare.index(len, alignment)) |i| {
            if (c.spare.lists[i]) |n| {
                c.spare.lists[i] = n.next;
                c.spare.bytes -= len;
                c.used += len;
                c.sync();
                return @ptrCast(n);
            }
        }
        const p = c.child.rawAlloc(len, alignment, ra) orelse return null;
        c.used += len;
        c.sync();
        return p;
    }

    fn resize(ctx: *anyopaque, memory: []u8, alignment: Alignment, new_len: usize, ra: usize) bool {
        const c: *Counting = @ptrCast(@alignCast(ctx));
        if (new_len > memory.len and !c.fitsGrowth(new_len)) return false;
        if (!c.child.rawResize(memory, alignment, new_len, ra)) return false;
        c.used = c.used - memory.len + new_len;
        c.sync();
        return true;
    }

    fn remap(ctx: *anyopaque, memory: []u8, alignment: Alignment, new_len: usize, ra: usize) ?[*]u8 {
        const c: *Counting = @ptrCast(@alignCast(ctx));
        if (new_len > memory.len and !c.fitsGrowth(new_len)) return null;
        const p = c.child.rawRemap(memory, alignment, new_len, ra) orelse return null;
        c.used = c.used - memory.len + new_len;
        c.sync();
        return p;
    }

    fn free(ctx: *anyopaque, memory: []u8, alignment: Alignment, ra: usize) void {
        const c: *Counting = @ptrCast(@alignCast(ctx));
        c.used -= memory.len;
        c.sync();
        if (Spare.index(memory.len, alignment)) |i| {
            if (c.spare.bytes + memory.len <= c.spare.max) {
                if (std.debug.runtime_safety) @memset(memory[@sizeOf(Spare.Node)..], @import("heap.zig").dead_byte);
                const n: *Spare.Node = @ptrCast(@alignCast(memory.ptr));
                n.next = c.spare.lists[i];
                c.spare.lists[i] = n;
                c.spare.bytes += memory.len;
                return;
            }
        }
        c.child.rawFree(memory, alignment, ra);
    }
};

/// The channels of an embedder outside `chan.zig`. `puts` to a channel
/// name calls `puts`, which gives false for a name that is not one of
/// its channels. The event loop calls `ready` for each channel of
/// `fileevent`, and `serve` for each one that is ready: `serve` runs the
/// handlers with `event.runHandler` and gives true when one ran.
pub const SoftChans = struct {
    puts: *const fn (it: *Interp, name: []const u8, text: []const u8, newline: bool) Error!bool,
    ready: *const fn (it: *Interp, name: []const u8) bool,
    serve: *const fn (cur: *Interp, it: *Interp, name: []const u8) Error!bool,
};

// The release, the capabilities, and the return codes (`caps.zig`).
const caps_mod = @import("caps.zig");
pub const TclVersion = caps_mod.TclVersion;
pub const Capability = caps_mod.Capability;

// Each group of host commands has its own gate. A target gets channels
// and sockets from `sys.zig`, the file commands from the jail of
// `fsroot.zig`, and `exec` from `proc.zig`.
// A system with no files of its own (wasm32-freestanding) gets the
// channels and the file commands for the root in memory of `memfs.zig`.
const on_free = @import("builtin").os.tag == .freestanding;
const chan_supported = @import("sys.zig").channels;
/// True with the module sqlite (`-Dmod-sqlite=true`), on a target with
/// a file system: the command `sqlite3` (src/sqlite/cmd.zig).
const crypto_on = @hasDecl(@import("build_options"), "mod_crypto") and @import("build_options").mod_crypto and !@import("builtin").cpu.arch.isWasm();
const sqlite_on = @hasDecl(@import("build_options"), "mod_sqlite") and @import("build_options").mod_sqlite and !@import("builtin").cpu.arch.isWasm();
const fs_supported = @import("fsroot.zig").files;
const exec_supported = proc_mod.supported;
// The loader of C packages is only in a build with `-Dcext`.
const cext_mod = if ((@hasDecl(@import("build_options"), "cext") and @import("build_options").cext)) @import("cext/cext.zig") else struct {
    pub const supported = false;
    pub fn register(_: *Interp) Allocator.Error!void {}
    pub fn drop(_: *Interp) void {}
    pub const drop_hook: ?*const fn (*Interp) void = null;
};
const FsState = @import("fsroot.zig").State;
const ProcHost = if (exec_supported) proc_mod.Host else struct {};
const ProcState = if (exec_supported) proc_mod.State else struct {};
const ChanState = if (chan_supported) @import("chan.zig").State else struct {};

pub const ReturnCode = caps_mod.ReturnCode;

const list_cache_bits = 8;
const list_cache_size = 1 << list_cache_bits;
/// The empty string parses with no allocation.
const list_cache_min = 1;

/// A parse cache of strings by their text: the lists of
/// `Interp.cachedList`, and the templates of `subst`. The hit or the
/// miss of a string depends only on the bytes of the strings that the
/// script read before, never on an address. So the allocations, and the
/// memory count, are the same in each run of a script, with the JIT on
/// and off. A collection empties each cache (`gc.dropAddressCaches`),
/// so the entries hold no block.
fn ParseCache(comptime T: type) type {
    return struct {
        const C = @This();
        /// The entries by the hash of the text.
        entries: [list_cache_size]Entry = @splat(.{}),
        /// A shortcut by address to an entry: no hash and no compare of
        /// the text. It changes only the speed of a lookup.
        places: [list_cache_size]Place = @splat(.{}),
        /// The count of stores to `entries`, for `Place.gen`.
        gen: u32 = 0,

        const Entry = struct {
            hash: u64 = 0,
            /// The copy of the text, and its parse. A null parse with a
            /// hash marks a text that came one time, or a text with no
            /// parse when `none` is set. The text is null with no parse:
            /// a default of all zero bytes keeps the two caches of the
            /// interpreter out of the data of a wasm module (ztcl#1306).
            text: ?[]const u8 = null,
            val: ?T = null,
            none: bool = false,
            gen: u32 = 0,
        };

        /// A string in a block of the heap that has the text of entry
        /// `slot`, checked after the collection `gc`. Between two
        /// collections no block is freed, and the bytes of a value do
        /// not change, so the same address and length name the same
        /// text, as for `caches.script`.
        const Place = struct {
            ptr: ?[*]const u8 = null,
            len: usize = 0,
            gc: u64 = 0,
            slot: u16 = 0,
            gen: u32 = 0,
        };

        /// The cached parse of `s` with the options `salt`. A text that
        /// comes a second time gets a copy and a parse by `make`. This
        /// gives null at the first read, and for a text that `make`
        /// gives null for. Then the caller parses `s` itself.
        pub fn find(
            c: *C,
            it: *Interp,
            s: []const u8,
            salt: u64,
            comptime make: fn (*Interp, []const u8, u64) Error!?T,
        ) Error!?T {
            const where = ((@as(u64, @intFromPtr(s.ptr)) >> 3 ^ s.len) +% salt) *% 0x9e3779b97f4a7c15;
            const p = &c.places[@intCast(where >> (64 - list_cache_bits))];
            if (p.ptr == s.ptr and p.len == s.len and p.gc == it.heap.collections) {
                const e = &c.entries[p.slot];
                if (e.gen == p.gen) if (e.val) |v| return v;
            }
            const h = std.hash.Wyhash.hash(salt, s);
            const slot: u16 = @intCast(h >> (64 - list_cache_bits));
            const e = &c.entries[slot];
            if (e.hash != h or ((e.val != null or e.none) and !std.mem.eql(u8, e.text.?, s))) {
                e.* = .{ .hash = h };
                return null;
            }
            if (e.none) return null;
            if (e.val == null) {
                const text = try it.alloc().dupe(u8, s);
                const v = try make(it, text, salt) orelse {
                    e.* = .{ .hash = h, .text = text, .none = true };
                    return null;
                };
                c.gen +%= 1;
                e.* = .{ .hash = h, .text = text, .val = v, .gen = c.gen };
            }
            if (it.heap.find(@intFromPtr(s.ptr)) != null) {
                p.* = .{ .ptr = s.ptr, .len = s.len, .gc = it.heap.collections, .slot = slot, .gen = e.gen };
            }
            return e.val.?;
        }
    };
}

const ListCache = ParseCache([]const Value);

/// The parts of the text of `subst`: literal bytes after the
/// backslashes, variables, and command scripts.
pub const SubstCache = ParseCache([]const Part);

/// The count of entries of the text cache.
const text_cache_size = 32;
/// The most bytes of text in the text cache.
const text_cache_bytes = 256 << 10;
/// A longer text does not go in the text cache.
pub const text_cache_max = 64 << 10;

const TextCacheEntry = struct {
    hash: u64 = 0,
    /// A copy of the text in the heap. The script points into it.
    text: []const u8 = &.{},
    script: ?*Script = null,
    /// The bit of the clock: set at each hit, cleared when the hand
    /// goes past.
    used: bool = false,
};

/// The bytes above the frame address that the stack scan also reads. A
/// target can keep locals of a frame above its frame record.
const host_margin: usize = 128;

/// The state of the collector in an interpreter: the switch, the roots
/// of the embedder, and the safe points of precise builds.
pub const Gc = struct {
    /// False turns the collector off. The memory limit is then exact.
    on: bool = true,
    /// Ranges of embedder memory that can hold values. Each range is a
    /// root of the collector.
    roots: std.ArrayList([]const u8) = .empty,
    /// True while `collect` runs, so a collection can run outside a script.
    manual: bool = false,
    /// Above zero, `native_base` is valid and a collection can scan the
    /// native stack. Only `evalTop` and `enterHost` set it. A host call
    /// of `evalCmd`, `call`, or `callWords` at nest 0 leaves it at zero,
    /// so the frames of the host stay safe and no collection runs.
    scope: u32 = 0,
    /// Precise builds: the `nest` of the innermost clean `vm.run`. The
    /// chain is clean only when this equals `nest`, so a frame of any
    /// other kind between two runs ends it. Zero means no clean run.
    clean_nest: u32 = 0,
    /// Precise builds: the next `vm.run` continues a clean chain.
    token: bool = false,
    /// Precise builds: the address of the words of a body command that
    /// `vm.exec` called directly. Zero means no such call.
    direct: usize = 0,
    /// Precise builds: the next `evalCmd` comes from `vm.exec`.
    from_exec: bool = false,
    /// Precise builds: the current safe point is in `vm.exec`.
    vm_point: bool = false,
    /// Precise builds: addresses that only a clean native frame holds.
    pins: std.ArrayList(usize) = .empty,
};

/// The services that the embedder gives an interpreter: the hosts of
/// the clock, the events, the processes, and the devices, the grants
/// of the capabilities, and the network policy (ztcl#1638).
/// Entropy from the embedder: `fill` writes each byte of `buf` and gives
/// true, or gives false when it has no entropy. The threads of a group
/// share the host, so `fill` must be safe to call from each thread.
pub const RandomHost = struct {
    ctx: ?*anyopaque = null,
    fill: *const fn (ctx: ?*anyopaque, buf: []u8) bool,
};

pub const Hosts = struct {
    /// The time and zone callbacks of the `clock` capability.
    clock: ?@import("clock.zig").Host = null,
    /// The clock and the sleep of the event loop, from the embedder.
    event: ?@import("event.zig").Host = null,
    /// The opener of `ztcl::open`, from the embedder. Null: the system.
    launch: ?@import("launch.zig").Host = null,
    /// The source of the bytes of `ztcl::crypto random`, from the
    /// embedder. Null: the command fails. No PRNG takes its place
    /// (ztcl#2536).
    random: ?RandomHost = null,
    /// The registry keys that `ztcl::win::registry` reaches, with the keys
    /// below them. Empty: no key.
    registry_allow: []const []const u8 = &.{},
    /// The services of `ztcl::win::credential`. Empty: none.
    credential_allow: []const []const u8 = &.{},
    /// The keychain services of `ztcl::mac::keychain`. Empty: none.
    keychain_allow: []const []const u8 = &.{},
    /// The services of the client side of `dde` ("*" for each). Empty:
    /// none.
    dde_allow: []const []const u8 = &.{},
    /// The defaults domains of `ztcl::mac::defaults`. Empty: none.
    defaults_allow: []const []const u8 = &.{},
    /// The DNS-SD service types of `ztcl::device services`, such as
    /// `_http._tcp` (#2183). Empty: none.
    services_allow: []const []const u8 = &.{},
    /// The notifier of `ztcl::notify`, from the embedder. Null: the system.
    notify: ?@import("notify.zig").Host = null,
    /// The device services of the embedder for `ztcl::device`, and the
    /// state of its watches.
    device: ?@import("device.zig").Host = null,
    /// The limits of the guests of `ztcl::vm`.
    vm: @import("microvm.zig").Host = .{},
    /// The network policy of `socket`. The embedder sets it.
    net: @import("sock.zig").Policy = .loopback,
    /// Asked when the network policy refuses a connection of the root
    /// interpreter to `host` and `port`, or the DNS lookup of `host`,
    /// with `net_ask_ctx`: the embedder can show a dialog
    /// (beetlebugorg/ztk#1937). When it returns true, it has changed
    /// `net`, and the check runs once again with the new policy. A child
    /// interpreter never asks: its parent gives its policy.
    net_ask: ?*const fn (ctx: ?*anyopaque, it: *Interp, host: []const u8, port: u16) bool = null,
    net_ask_ctx: ?*anyopaque = null,
    /// The name servers of the DNS client of `socket` (`dns.zig`), with
    /// their ports. Null: the servers of the system. The embedder sets
    /// it on the root interpreter; a script cannot change it.
    dns_servers: ?[]const @import("sys.zig").Addr = null,
    /// The address of the mDNS queries of the names below `local`.
    /// Null: the group of RFC 6762. The tests give a server on loopback.
    mdns_target: ?@import("sys.zig").Addr = null,
    /// The longest time of one DNS lookup, in milliseconds.
    dns_timeout_ms: u32 = 5000,
    /// The answers of the DNS client, on the root interpreter
    /// (`dns.Cache`). Its records come from the backing allocator.
    dns_cache: @import("dns.zig").Cache = .{},
    /// The program list, the time limit, and the environment of `exec`.
    exec: ProcHost = .{},
    /// The environment of the host as `NAME=VALUE`, from the embedder:
    /// the capability `env` puts it in the array `env`, and `exec` gives
    /// it to each program when `exec_host.env` has no environment of its
    /// own (ztcl#1179). Empty: the embedder gives no environment.
    env: []const [:0]const u8 = &.{},
    /// The address of the session bus of `ztcl::linux::dbus`, from the
    /// embedder. Null: `DBUS_SESSION_BUS_ADDRESS` of `host_env`, else
    /// `$XDG_RUNTIME_DIR/bus`.
    dbus_session: ?[]const u8 = null,
};

/// The state of the traces of an interpreter: the count of the variables
/// with traces, the execution hooks, the probes, and the tape of a
/// record or a replay (ztcl#1638). The JIT reads `vars` by offset.
pub const Traces = struct {
    /// The count of variables with traces. Above zero, the inline
    /// forms of the bytecode and the direct forms are off.
    vars: u32 = 0,
    /// The execution hooks (`trace.ExecHook`), oldest first. While one
    /// exists, the command sites keep no cache, and each call goes
    /// through `hooked`.
    hooks: std.ArrayList(*trace.ExecHook) = .empty,
    /// The count of strict hooks. Above zero, the inline forms are off.
    strict: u32 = 0,
    /// Above zero, the hooks do not run: the bridge of the C packages
    /// runs a script for a call of the C API, and Tcl traces no command
    /// of such a call.
    quiet: u32 = 0,
    /// The count of the command substitutions that run while a hook
    /// exists (`trace.evalSubst`).
    subst: u32 = 0,
    /// The command that `resolve` gives while a hook exists.
    hooked: Command = .{ .name = "", .impl = .{ .native = trace.hookedCall } },
    /// The error trace of the last trace script that failed, for the
    /// error trace of the command that ran the trace.
    info: ?[]const u8 = null,
    /// The local name of an element link while its trace runs. A trace
    /// callback gets this name with an empty index, as in Tcl.
    shown: ?[]const u8 = null,
    /// A write trace unset the variable: the `set` that wrote gives the
    /// empty string (`trace.after`).
    write_wiped: bool = false,
    /// The rename and delete traces of each import, by its key: an
    /// import has the command of its target, but traces of its own, as
    /// the imported command of Tcl (`trace.commandEvent`).
    imports: std.StringHashMapUnmanaged(*trace.CmdTraces) = .empty,
    /// The probes and their records (`probe.zig`), or null with no
    /// probe. The state lives in the allocator of the embedder.
    probes: ?*@import("probe.zig").State = null,
    /// The tape of a record or a replay (`tape.zig`), or null.
    tape: ?*@import("tape.zig").Tape = null,
};

/// The caches of an interpreter (ztcl#1638).
pub const Caches = struct {
    /// The scripts and expressions of strings that are not literal words.
    /// The tables of the two caches live outside the heap. The collector
    /// keeps an entry while its text is live (see `gc.zig`).
    script: std.AutoHashMapUnmanaged(Interp.SliceKey, *Script) = .empty,
    expr: std.AutoHashMapUnmanaged(Interp.SliceKey, *expr.Node) = .empty,
    /// The procs of the lambdas of `apply`. The key is the bytes of a
    /// string, or the items of a list with `lambda_list_bit` in the
    /// length. The collector keeps an entry while its key is live, as for
    /// `script`.
    lambda: std.AutoHashMapUnmanaged(Interp.SliceKey, *Proc) = .empty,
    /// The scripts of texts that come again at a new address, such as
    /// event scripts and the joined words of `eval`. The key is the text.
    /// The entries are in the interpreter, so a collection marks each
    /// script and its text as a root.
    text: [text_cache_size]TextCacheEntry = @splat(.{}),
    text_hand: u32 = 0,
    text_used: usize = 0,
    /// The parsed form of strings that a read command sees again.
    list: ListCache = .{},
    subst: SubstCache = .{},
    /// The last compiled regular expressions.
    regex: [@import("regex.zig").cache_size]@import("regex.zig").CacheEntry = @splat(.{}),
};

/// The state of the current error of an `Interp` (`Interp.err`): its
/// message trace, code, stack, and lines.
pub const Err = struct {
    /// The text that a read decoded before an encoding error of the
    /// profile strict: the option -data of the error in Tcl 9 (TIP 653).
    /// It goes with the message `data_msg`, so a later error has no
    /// such option.
    data: ?Value = null,
    data_msg: [*]const u8 = "",
    /// The code of error.TclCustom: a return code above 4.
    custom_code: u32 = 5,
    /// The line of the command that failed last.
    line: u32 = 0,
    /// The line of the file of the innermost command of an error that
    /// left a body of a command of the top level of a file, or 0. The
    /// ztcl program prints it.
    file_line: u32 = 0,
    /// The trace of the current error: the value of `errorInfo`.
    info: std.ArrayList(u8) = .empty,
    active: bool = false,
    /// The code of the current error: the value of `errorCode`.
    code: Value = .{ .str = "NONE" },
    /// True after `error msg info`: the trace starts with the given
    /// text, and the `error` command adds no line of its own.
    skip_info: bool = false,
    /// The line of the logged command of the current error, in the
    /// script of the last command of the unwind.
    proc_line: u32 = 0,
    /// The length of `error_info` after the last logged command. Tcl
    /// logs one command for each evaluation, and the commands around it
    /// in the same evaluation add no line. A context line, such as
    /// `(procedure "p" line 1)`, changes the length, so the next command
    /// logs again.
    logged_len: usize = std.math.maxInt(usize),
    /// The last command of the unwind, for the line of `proc_line`.
    log_cmd: ?*const Cmd = null,
    /// The outermost command that a break, continue, or return left, for
    /// the trace of the error that the top level makes of it.
    exc_cmd: ?*const Cmd = null,
    /// True when `proc_line` is already a line of the script around the
    /// command that raised the error again, such as the line of an error
    /// in the literal body of `try`. The next `noteLine` keeps it.
    line_known: bool = false,
    /// The frame of a `return -code error -errorline N`: until the error
    /// leaves that proc, the line of the proc in the trace stays N, as in
    /// Tcl (ztcl#2424).
    line_fixed: ?*Frame = null,
    /// The words of `-errorstack` of the current error: "INNER" and the
    /// failed command, then "CALL" and the words for each proc and "UP"
    /// and the levels for each `uplevel` that the error leaves.
    stack: std.ArrayList(Value) = .empty,
    /// The `-errorstack` of the last error that ended: `info errorstack`.
    last_stack: Value = Value.empty,
    /// True after `return -errorstack`: the next error keeps the stack.
    keep_stack: bool = false,
    /// True while the stack of the current error is one that `return
    /// -errorstack` gave: a catch adds no "UP" to it.
    stack_given: bool = false,
    /// The frame of the last `catch` of an error, for the line of a
    /// later `error msg info` in the same frame.
    caught_frame: ?*Frame = null,
    /// The nesting of scripts at that `catch`: an `error msg info` in a
    /// script nested deeper, or in a later script of the same frame,
    /// such as a body of `uplevel #0` or of an `after` handler, has the
    /// line of its own error (package-3.26).
    caught_nest: u32 = 0,
};

/// The limit of the nesting of scripts in scripts of a new interp.
pub const default_max_nest: u32 = 2000;

pub const Interp = struct {
    counter: Counting,
    /// The heap of this interpreter when it is the root of a tree.
    own_heap: Heap,
    /// The heap that holds the values of this interpreter. A child
    /// shares the heap of its parent, so a pointer between the two
    /// interpreters keeps its target alive.
    heap: *Heap,
    /// The most bytes that the arena can hold. Above the limit, the
    /// next command or loop pass stops the script with an error, and
    /// `catch` cannot catch this error. Call `reset` to free the memory.
    mem_limit: usize = std.math.maxInt(usize),
    commands: Commands = .empty,
    /// Changes when a command is added, renamed, or deleted. A command
    /// site keeps its looked-up command only for the same epoch.
    epoch: u32 = 1,
    /// A namespace `oo::Obj<digits>` that `newObject` did not make
    /// exists, or such a namespace got a path of `namespace path`.
    /// It never goes back to false (`siteNs`).
    obj_ns_odd: bool = false,
    /// True while `newObject` makes the namespace of an object.
    making_obj_ns: bool = false,
    /// The last epoch where the inlined core commands were original.
    safe_epoch: u32 = 0,
    /// The last epoch where a check found a changed core command.
    unsafe_epoch: u32 = 0,
    /// The last epoch where the inlined names in the global namespace
    /// were the original core commands. `safe_epoch` also needs a
    /// current namespace that reaches no shadow of an inlined name.
    base_epoch: u32 = 0,
    /// The last epoch where the current namespace, or its path, had a
    /// command with an inlined name. `setNs` clears it.
    ns_unsafe_epoch: u32 = 0,
    /// The last results of `vm.shadowReached`, so a call between two
    /// namespaces does not look up each inlined name again.
    shadow_seen: [2]ShadowSeen = @splat(.{}),
    shadow_next: u1 = 0,
    global: Frame = .{},
    frame: *Frame = undefined,
    free_vars: ?*Var = null,
    /// The count of the links to each cell that has one: the link cells
    /// of the frames and the element links (ztcl#2460). `unset` removes
    /// the entry of a global variable only when no link names its cell.
    /// A count can be too high, which only keeps an entry; it is never
    /// too low.
    var_links: std.AutoHashMapUnmanaged(*Var, u32) = .empty,
    /// True after a count of the links failed: no entry is removed.
    var_links_lost: bool = false,
    /// The entries of `var_links` with the count 0 (`dropLink`).
    var_link_zeros: u32 = 0,
    /// The frames that calls can use again, linked by `next_free`.
    free_frames: ?*Frame = null,
    /// The result of the last command, or the error message.
    result: Value = Value.empty,
    /// The code and the level of a pending `return`.
    ret_code: ReturnCode = .ok,
    ret_level: u32 = 1,
    /// The other options of the last `return` with a level of 1 or
    /// more, as pairs in their order: `catch` puts them in its options
    /// dict before `-code` and `-level`.
    ret_opts: []const Value = &.{},
    /// The other options of a `return` that ended with the code ok:
    /// `-level 0`, or the end of a proc. A `catch` that ends with ok
    /// shows them, as in Tcl.
    ok_opts: []const Value = &.{},
    /// The current error (`Err`).
    err: Err = .{},
    /// The frame of the caller of the outermost running `uplevel`, or
    /// null. A catch in the frame of an `uplevel` adds "UP" and the count
    /// of levels to `-errorstack`.
    up_from: ?*Frame = null,
    /// The compute units left. Each command and each loop pass uses one
    /// compute unit. Work on large data uses one unit for each 4,096 bytes.
    compute_limit: u64 = std.math.maxInt(u64),
    /// True when a limit failed (ztcl#2454): a charge found no unit left,
    /// or a stop, an unwind, or an exit of the thread, which set the count
    /// to 0 so that no catch stops their error (ztcl#2467). A count of 0 alone is no failed limit: a
    /// charge can end at 0, and the next charge fails.
    limit_failed: bool = false,
    /// The most threads of one kernel of `ztcl::tensor`, with the thread
    /// of the interpreter (`tensor/pool.zig`). The embedder sets it. The
    /// result bits and the compute units do not depend on it.
    tensor_threads: u32 = 1,
    /// The most bytes of GPU memory of the tensors of the tree, with the
    /// capability `gpu` (docs/dev/tensor-gpu.md). The embedder sets it on
    /// the root. 0 gives no GPU memory.
    gpu_memory_limit: usize = 0,
    /// The state of the GPU backend of the tree (`tensor/gpu.zig`), on
    /// the root, or null.
    gpu: ?*anyopaque = null,
    /// The meter of the interpreter (`meter.zig`), or null. A sync adds
    /// `meter_mark - compute_limit` to it and sets the mark again.
    meter: ?*@import("meter.zig").Meter = null,
    meter_mark: u64 = 0,
    /// The limits of `interp limit` on this child (`interplimit.zig`).
    limits: ?*@import("interplimit.zig").Limits = null,
    /// The interpreter that called into this one, for the walk of the
    /// limits of the chain.
    lim_prev: ?*Interp = null,
    /// The units below the floor of a limit: the real count left is
    /// `compute_limit + lim_hold`. Zero with no limit.
    lim_hold: u64 = 0,
    /// `info cmdcount` is `cmd_base` less the real count left while the
    /// interpreter runs. `cmd_saved` keeps the count between calls.
    cmd_base: u64 = std.math.maxInt(u64),
    cmd_saved: u64 = 0,
    /// The subcommands of `info` that ran as a second command, as in the
    /// ensemble of Tcl: `info cmdcount` adds them.
    info_extra: u64 = 0,
    /// The units of the budget of the meter that the interpreter holds.
    meter_resv: u64 = 0,
    /// The clock and the CPU time of the thread at the last sync.
    meter_ns: u64 = 0,
    meter_cpu: u64 = 0,
    /// The meters of a root interpreter with no thread group.
    meters: ?*@import("meter.zig").Registry = null,
    /// The Ed25519 key of the host for `ztcl::meter record -sign`. An
    /// embedder sets it before the first use of a meter.
    meter_key: ?std.crypto.sign.Ed25519.KeyPair = null,
    /// A pending cancel of `interp cancel` or `cancelEval`: the bits of
    /// `cancel_bits`. A request stores zero in `mem_limit`, so the next
    /// memory check point of the interp runs `memPoint`, and `memPoint`
    /// gives the error of the cancel.
    cancel_flags: std.atomic.Value(u32) = .init(0),
    cancel_lock: std.atomic.Mutex = .unlocked,
    /// The message of the cancel in `cancel_buf`, or null for the default
    /// message. Another thread can set it, so it uses no allocator. A
    /// message longer than the buffer stops at its end.
    cancel_len: ?u16 = null,
    cancel_buf: [cancel_max]u8 = undefined,
    /// The value of `mem_limit` before the request.
    cancel_mem: usize = 0,
    /// An unwind of `interp cancel -unwind` runs: `catch` and `try` do
    /// not stop it. The end of the outer script of the interp clears it.
    cancel_unwinding: bool = false,
    depth: u32 = 0,
    max_depth: u64 = 1000,
    /// The scripts that run now and that count as a level of the
    /// recursion limit (`infoframe.countsLevel`), and the count of
    /// `depth + lev` where the count of this interp starts.
    lev: u32 = 0,
    lev_base: u32 = 0,
    /// The bodies that Tcl compiles into the code of the level
    /// `cn_lev` and that run now, one in the other. Tcl counts them as it
    /// compiles them: past 5/4 of the recursion limit, with the level,
    /// a body fails with "too many nested compilations".
    cnest: u32 = 0,
    cn_lev: u32 = 0,
    /// The nesting of scripts in scripts, and its limit.
    nest: u32 = 0,
    max_nest: u32 = default_max_nest,
    /// The hidden command that `interp invokehidden` runs, with the
    /// words of that call: a native command with data finds itself
    /// here, because its name finds the visible command (#2451).
    hidden_call: ?struct { cmd: *Command, argv: [*]const Value } = null,
    /// The native stack that nested scripts can use, in bytes. A frame
    /// of the bytecode loop is large in a debug build, so the count of
    /// `max_nest` alone does not keep the stack safe.
    max_native: usize = 5 << 20,
    /// The address of the stack at the outermost script.
    native_base: usize = 0,
    /// The top of the stack scan that `enterHost` sets, or 0: the scan
    /// reads past `native_base` to it while `native_base` stays on the
    /// same stack (#2513).
    host_top: usize = 0,
    output: ?Output = null,
    /// The command values (`commandValue`): a string of the heap, by its
    /// address and length, and its command. The collector keeps an entry
    /// and its command while the string is live, as for `caches.script`.
    cmd_values: std.AutoHashMapUnmanaged(SliceKey, *Command) = .empty,
    /// The caches of scripts, expressions, lambdas, texts, lists, and
    /// regular expressions (`Caches`).
    caches: Caches = .{},
    /// The command value of the last command of a script with a syntax
    /// error (`syntaxScript`).
    syntax_cmd: ?Value = null,
    /// The stack of command words.
    chunks: std.ArrayList([]Value) = .empty,
    chunk: usize = 0,
    top: usize = 0,
    /// The seed of `rand()` (`expr.nextRand`). A new interpreter has the
    /// seed of `srand(1)`. With the capability `random`, the first
    /// `rand()` before any `srand` takes a seed from the entropy of the
    /// system, where Tcl seeds from the clock (#2116).
    rand_state: u64 = 1,
    /// No `rand()` or `srand()` ran yet.
    rand_fresh: bool = true,
    /// The list item that the last pass of a `foreach` with one variable
    /// stored (`vm.foreachAdvance`). When an operator turns the text of
    /// the variable into a number (`vm.shimmer`) and the item still has
    /// the same text, the item gets the number too, so a second loop
    /// over the list needs no parse (#287). The items of a list that
    /// a loop reads do not change, and the scan of this struct keeps
    /// the buffer alive. The string form of the item stays the same.
    loop_item: ?*Value = null,
    /// The seed of `noise2` and `noise3`. The embedder sets it.
    noise_seed: u32 = @import("noise.zig").default_seed,
    /// Data of the embedder (for example the point of a point proc).
    /// Called first in `deinit`, while the interpreter still works: an
    /// embedder frees the data of `user` that belongs to this
    /// interpreter, such as the Tk app of a child interpreter. A child
    /// starts with no hook.
    on_deinit: ?*const fn (it: *Interp) void = null,
    user: ?*anyopaque = null,
    /// The point procs. `point.install` sets it.
    points: ?*@import("point.zig").State = null,
    /// The current namespace: its full name with no leading "::". The
    /// global namespace is "". Each name has one address (`internNs`).
    /// Change it only with `setNs`.
    ns: []const u8 = "",
    namespaces: std.StringArrayHashMapUnmanaged(*ns_mod.Namespace) = .empty,
    /// The record of the global namespace, which `namespaces` does not
    /// have (`nsRecord`).
    global_ns: ns_mod.Namespace = .{ .name = "", .parent = null },
    /// The count of the records with a `namespace path`.
    ns_path_count: u32 = 0,
    /// The full names that `variable` declared with no value. An unset
    /// variable keeps its cell in the global frame, so these names tell
    /// a declared variable (which exists in Tcl) from one that `unset`
    /// removed (which does not) in the lookups of `liveGlobal`.
    declared: std.StringArrayHashMapUnmanaged(void) = .empty,
    /// The count of global entries that `dropGlobal` removed. A cache of
    /// a global cell, such as the links of an object, is valid only while
    /// this count stays the same.
    global_drops: u32 = 0,
    /// The members of each namespace, for the fast path of `namespace
    /// delete` (`ns.NsIndex`).
    ns_index: ns_mod.NsIndex = .{},
    /// The namespace of the object that `oo` destroys now, while it
    /// deletes the namespace, or "".
    object_ns_ending: []const u8 = "",

    /// The newest level of `info frame` (`Level`).
    levels: ?*Level = null,
    /// The command of the next script level with no place of its own:
    /// `scriptOf` sets it for a word that is not a literal.
    next_site: ?*const Cmd = null,
    /// The frame of the code of the next script level, when the command
    /// that runs it made a frame: `namespace eval`.
    next_frame: ?*Frame = null,
    /// The text of the next script level, when it is a part of a literal
    /// word of `next_site`: an arm of the list of `switch`.
    next_within: []const u8 = "",
    /// The call site of a command of a built-in ensemble map, such as
    /// `::tcl::dict::for`, and the count of words that the map adds
    /// before the arguments (`builtinens.subCall`).
    sub_site: ?struct { cmd: *Cmd, shift: u8 } = null,

    /// The running coroutine, the count of live ones, and free stacks.
    coro: ?*coro.Coro = null,
    coro_count: u32 = 0,
    /// The count of `zlib stream` commands made in this interpreter: it names them.
    zlib_streams: u32 = 0,
    /// For each deleted namespace, the count of `namespace delete` at its
    /// last delete. `yieldto` in a namespace deleted after the start of
    /// its coroutine is an error, as in Tcl, even when a new namespace of
    /// the same name exists.
    ns_gone: std.StringHashMapUnmanaged(u64) = .empty,
    ns_deletes: u64 = 0,
    coro_stacks: std.ArrayList([]u8) = .empty,
    /// The size of a new chunk of the word stack, in values. The first
    /// chunk is small, and each new chunk doubles up to `chunk_size`, so
    /// an idle interpreter holds little memory (ztcl#1276).
    word_chunk: usize = first_chunk,
    /// The command of a pending `tailcall`.
    tail_words: ?[]const Value = null,
    /// The namespace and the resolved name of the frame that scheduled
    /// `tail_words`.
    tail_ns: []const u8 = "",
    tail_name: Value = Value.empty,
    /// The address of the words of a call of `dict` or `lset` whose
    /// result the bytecode drops (see `vm.dropHint`), or 0. The command
    /// reads it with `takeDropped` and can then keep the ownership of
    /// the cell that it writes.
    drop_argv: usize = 0,
    /// The address of the words of a call of a proc whose result the
    /// bytecode drops, or 0. `takeFrame` reads it and clears it, and
    /// `runProcFast` gives the frame `drop_code`.
    drop_proc: usize = 0,
    /// The one array element that owns its list (see `ElemPlace`), or
    /// null. Each read and each other write of an element of any array
    /// sets it to null (`dropElem`).
    owned_elem: ?OwnedElem = null,
    /// The bits of the capabilities that are on.
    capabilities: u64 = 0,
    /// The services of the embedder and the grants of the capabilities.
    hosts: Hosts = .{},
    clock: @import("clock.zig").State = .{},
    /// The channels of the embedder outside `chan.zig`, such as the
    /// channels in memory of `wasmfiles.zig`. Null: none.
    soft_chans: ?*const SoftChans = null,
    /// True: `dde servername` needs `-handler`, so no script of another
    /// program runs as it is.
    dde_strict: bool = false,
    /// True once `load {} Dde` made the command `dde` here.
    dde_loaded: bool = false,
    device: ?*@import("device.zig").State = null,
    /// The templates and the partials of `ztcl::template` (template/render.zig).
    template: ?*@import("template/render.zig").State = null,
    vm_state: ?*anyopaque = null,
    /// The `ztcl` program of the child process of an isolated thread (ztcl#209):
    /// a `ztcl` program that takes `--iso-fd N`. The CLI sets it to itself.
    iso_runner: ?[]const u8 = null,
    /// A starter of the child in place of the `ztcl` program, for tests.
    iso_spawn: ?@import("isothread.zig").Spawner = null,
    /// The event loop that this interpreter shares with its parent.
    events: ?*@import("event.zig").State = null,
    /// The native function of each base of the built-in ensembles that
    /// the interpreter registered (`builtinens.bases`), and whether the
    /// commands of their maps are made (`builtinens.make`).
    ens_base: [builtinens.bases.len]?NativeFn = @splat(null),
    ens_made: bool = false,
    /// The command of each base, and whether `interp hide` hid it: a
    /// command of the map of a hidden base fails (a choice of the sandbox).
    ens_cmd: [builtinens.bases.len]?*const Command = @splat(null),
    ens_hidden: [builtinens.bases.len]bool = @splat(false),
    /// The value of `encoding system` and of `encoding dirs`.
    sys_encoding: []const u8 = "utf-8",
    /// The encoding of `encoding user`: the system encoding until the first `encoding system` change.
    user_encoding: ?[]const u8 = null,
    /// True in the `ztcl` program that acts as tclsh, and in each child
    /// of it: a new child reads `init.tcl` of TCL_LIBRARY, as in Tcl.
    tclsh_init: bool = false,
    enc_dirs: Value = Value.empty,
    /// True after a script sets `encoding dirs`. Before that, the folder
    /// is `$tcl_library/encoding`.
    enc_dirs_set: bool = false,
    /// The encodings of `.enc` files that `enc.zig` loaded, by name.
    enc_tables: std.StringHashMapUnmanaged(@import("enc.zig").Encoding) = .empty,
    /// The command prefix of `interp bgerror`, or null for the default.
    bg_handler: ?[]const u8 = null,
    /// True when the environment of `exec` came from `host_env`: the
    /// programs get the array `env` (`programEnv`) while
    /// `exec_host.env` is still `host_env`.
    exec_env_array: bool = false,
    /// The family of the array `env` that the interp is in
    /// (`envshare.zig`), or null.
    env_family: ?*@import("envshare.zig").Family = null,
    /// The shadow `Tcl_Interp` of C packages (`cext/cext.zig`).
    cext: ?*anyopaque = null,
    execs: ProcState = .{},
    /// The root folder and the channels of the file capabilities.
    fs: FsState = .{},
    /// The watchers of `ztcl::watch`.
    watches: @import("watch.zig").State = .{},
    /// The zip mounts of `vfs.zig`.
    vfs: @import("vfs.zig").State = .{},
    chans: ChanState = .{},
    temp_next: u32 = 0,
    /// The state of the `package` command.
    pkg: @import("pkg.zig").State = .{},
    /// The child interpreters of the `interp` command.
    children: std.StringHashMapUnmanaged(*@import("child.zig").Child) = .empty,
    /// Each interpreter under this one, also a deleted one that still
    /// runs. Only the root has the list. It lives outside the heap.
    kids: std.ArrayList(*Interp) = .empty,
    /// The values that `hold` keeps. The table lives outside the heap.
    held: Holds = .{},
    /// The state of the collector (src/gc.zig).
    gc: Gc = .{},
    parent: ?*Interp = null,
    is_safe: bool = false,
    /// The Tcl release that the commands follow. `setTclVersion` changes it.
    tcl: TclVersion = .v8_6,
    /// The count of calls into this interpreter that are running.
    active: u32 = 0,
    /// Deleted while it ran. The last call out of it frees it.
    doomed: bool = false,
    /// The flag `-frame` of `interp debug`, which only goes on, as in
    /// Tcl. ztcl keeps the frames of `info frame` with it off too.
    debug_frame: bool = false,
    /// The next top-level eval passes `break`, `continue`, and other
    /// codes on in place of an error, for `interp eval`.
    allow_exceptions: bool = false,
    hidden: std.StringHashMapUnmanaged(*Command) = .empty,
    /// The capabilities of the hidden commands of a safe child: a subset
    /// of the capabilities of its parent (`child.zig`, `hideCaps`).
    hidden_caps: u64 = 0,
    /// The rule of the safe children of this interpreter. False: a safe
    /// child has the commands of the safe interpreter of Tcl, the visible
    /// and the hidden ones, as far as the capabilities of its parent
    /// allow. True: it has each command of the capabilities of its
    /// parent, hidden. An embedder sets it; `interp create -safe -strict`
    /// sets it for one child. A child has the value of its parent.
    safe_strict: bool = false,
    /// True in a safe child of the rule of Tcl: `file` refuses the
    /// subcommands that Tcl hides (`tcl:file:atime` and the others).
    file_guard: bool = false,
    /// Set for one lookup: the call of the target of an alias, which
    /// takes the unknown handler of the global namespace (TCL_EVAL_INVOKE).
    unknown_global: bool = false,
    /// The key that each import key came from (`namespace import`): an
    /// import of `::b::f` into `c` gives "c::f" -> "b::f", also when
    /// `b::f` is an import itself. A `namespace forget` with qualifiers
    /// matches this key, and the delete of a key deletes the imports that
    /// came from it (`ns.dropImportsOf`).
    import_from: std.StringHashMapUnmanaged([]const u8) = .empty,
    unknown_depth: u32 = 0,
    /// The command that runs for a name with no command.
    missing: Command = .{ .name = "unknown", .impl = .{ .native = ns_mod.dispatchUnknown } },
    /// The `-during` options of an error that `try` raises again.
    pending_during: ?Value = null,
    /// The trace of the error that `finishError` ended.
    last_info: Value = Value.empty,
    /// The `-during` options of the error that `finishError` ended.
    last_during: ?Value = null,
    /// The value of `info script`. The `ztcl` program does not set it.
    script_name: []const u8 = "",
    /// The state of TclOO. The first use of an `oo::` command makes it.
    oo: ?*anyopaque = null,
    /// The calls of methods that run, from the first to the last (each an
    /// `oo.Call`). Each coroutine has its own list, which the switch
    /// swaps with this one (coro.zig), so a yield in a method does not
    /// mix its call with the calls of the resumer.
    oo_calls: std.ArrayList(*anyopaque) = .empty,
    /// The count of method frames whose declared variables wait for a
    /// lookup by name (`oo.flushLazy`).
    lazy_links: u32 = 0,
    /// The commands of the last dynamic names, such as the name of an
    /// object in a variable, by the address of the name string. A site
    /// keeps one dynamic name (`Cmd.dyn`), and a loop over many objects
    /// gives it a new name at each pass. An entry is valid for the same
    /// epoch and namespace mark (`siteNs`), as the entry of a site. Each
    /// collection clears the table (`gc.dropAddressCaches`).
    dyn_names: [dyn_names_len]DynName = @splat(.{}),
    /// The terminals of the module `ztcl::vt` (`vt.State`).
    vt_state: ?*anyopaque = null,
    /// The widgets and the bindings of `tui::` (`tui/cmd.zig`), or null.
    tui_state: ?*anyopaque = null,
    /// The connections of `sqlite3` (src/sqlite/cmd.zig).
    sqlite_state: ?*anyopaque = null,
    /// The store of `ztcl::wasm` (`wasmrt/cmd.zig`), or null.
    wasm_state: ?*anyopaque = null,
    /// The documents of `ztcl::pdf` (`typeset/cmd.zig`), or null.
    typeset_state: ?*anyopaque = null,
    /// The result of `info nameofexecutable`, from the embedder.
    exe_name: []const u8 = "",
    /// The value of `tcl_precision`.
    precision: u8 = 0,
    /// The traces, the hooks, the probes, and the tape (`Traces`).
    traces: Traces = .{},
    /// The namespaces that `namespace delete` ended while they ran: their
    /// variables go when the script leaves them (`ns.leftDying`).
    ns_dying: std.ArrayListUnmanaged([]const u8) = .empty,
    /// The namespace that `namespace delete` deletes while it runs, while
    /// the delete traces of its commands run, or empty. `namespace which`
    /// does not find its commands (trace-34.5).
    ns_hidden: []const u8 = "",
    /// The live links to array elements, so that the unset of an array
    /// marks its links dead.
    elem_list: std.ArrayListUnmanaged(*ElemLink) = .empty,
    /// True turns the inline forms of the bytecode and the direct forms
    /// off for the life of the interpreter: each command runs its plain
    /// form. A test runs a script both ways and compares (`--no-inline`,
    /// ztcl#1241).
    no_inline: bool = @hasDecl(@import("build_options"), "no_inline") and @import("build_options").no_inline,
    /// The active searches of `array startsearch`.
    searches: std.ArrayList(@import("extra.zig").Search) = .empty,
    /// The failed spans of the current regular expression search.
    re_memo: std.AutoHashMapUnmanaged(u64, void) = .empty,
    /// The same failed spans as a bit table, for a match of a short
    /// span (`regex.Matcher.memoBits`), and the words with a set bit.
    re_bits: std.ArrayList(u64) = .empty,
    re_dirty: std.ArrayList(u32) = .empty,
    /// The strings that `append` can extend in place.
    tails: [4]StrTail = @splat(.{}),
    next_tail: u8 = 0,
    /// The state of the JIT, or null when it is off (`enableJit`).
    jit: ?*jit_mod.State = null,
    /// The thread of this interpreter when the capability `thread` is
    /// on. Only the top interpreter of a thread has it.
    worker: ?*thread_mod.Worker = null,
    /// The text that the interpreter publishes for the observe service:
    /// its stack of procs and its WebAssembly instances (`observehook.zig`).
    observe_slot: @import("observehook.zig").Slot = .{},
    /// The limits of the threads. The embedder sets them before it turns
    /// the capability `thread` on.
    thread_limits: thread_mod.Limits = .{},

    const StrTail = struct { base: usize = 0, end: usize = 0, limit: usize = 0 };
    pub const SliceKey = struct { ptr: usize, len: usize };
    pub const lambda_list_bit: usize = 1 << (@bitSizeOf(usize) - 1);
    /// The bit of a cache key of a text that the parser of Tcl 9.x read:
    /// the parsers of 8.6 and 9.x give other scripts for some texts.
    pub const tcl9_key_bit: usize = 1 << (@bitSizeOf(usize) - 2);

    /// The key of the caches of parsed text for `text` in `it`.
    pub fn textKey(it: *const Interp, text: []const u8) SliceKey {
        return .{ .ptr = @intFromPtr(text.ptr), .len = text.len | if (it.tcl9()) tcl9_key_bit else 0 };
    }
    const chunk_size = 16 * 1024;
    const first_chunk = 256;

    /// Makes an interpreter with the core commands. Call `deinit` to
    /// free all its memory. The interpreter must not move after `init`.
    pub fn init(it: *Interp, gpa: Allocator) Allocator.Error!void {
        it.* = .{ .counter = .{ .child = gpa }, .own_heap = undefined, .heap = undefined };
        it.own_heap = Heap.init(it.counter.allocator());
        it.own_heap.usePool(.{ .ctx = &it.counter, .func = Counting.chargeSpan }, gpa);
        it.heap = &it.own_heap;
        it.setRoots();
        try it.start();
        // The JIT is on by default where the build and the system have it.
        // `disableJit` turns it off.
        _ = jit_mod.enable(it, .{});
        @import("observehook.zig").added(it);
    }

    /// Makes a child interpreter that uses the heap of `parent`.
    pub fn initChild(it: *Interp, parent: *Interp) Allocator.Error!void {
        const backing = parent.heap.backing;
        it.* = .{ .counter = .{ .child = backing }, .own_heap = Heap.init(backing), .heap = parent.heap };
        // The family list makes the child a root of the collector. The
        // child joins it before its first allocation.
        // The collector finds the root through this field, also while
        // the child runs its startup script.
        it.parent = parent;
        var root = parent;
        while (root.parent) |p| root = p;
        try root.kids.append(backing, it);
        root.counter.follow(&it.counter);
        errdefer {
            _ = root.kids.pop();
            root.counter.unfollow(&it.counter);
        }
        try it.start();
        @import("observehook.zig").added(it);
    }

    /// Starts a collection at each Nth allocation. Zero turns the mode off.
    pub fn setGcStress(it: *Interp, n: u32) void {
        it.heap.stress = n;
        it.heap.stress_left = 0;
        it.heap.stress_alloc = n != 0 and gc.native_scan;
        var root = it;
        while (root.parent) |p| root = p;
        root.counter.rearm(if (n != 0) 0 else @import("heap.zig").min_threshold);
    }

    /// The count of collections that the heap ran.
    pub fn gcCount(it: *const Interp) u64 {
        return it.heap.collections;
    }

    /// Runs a collection now. Only the roots of the collector keep a
    /// value: use `hold` for a value of the embedder.
    pub fn collect(it: *Interp) void {
        it.gc.manual = true;
        defer it.gc.manual = false;
        it.heap.roots_ctx = it;
        if (gc.allowed(it)) @import("heap.zig").collect(it.heap);
    }

    /// The limit check of a safe point. `trip` is at or above the limit:
    /// the memory limit is reached, or a collection is due. `vm_point`
    /// is true only in `vm.exec`, where each live value is in memory
    /// that the collector reads.
    pub inline fn memPoint(it: *Interp, vm_point: bool) Error!void {
        const observe = @import("observehook.zig");
        if (observe.hooks.load(.acquire) != null and observe.aside(it, &observeStep)) return;
        return it.memPointCold(vm_point);
    }

    /// The observe service sends the interpreter to `memPoint` to write
    /// its stack: it stores the largest number in `trip`. `sync` sets
    /// `trip` again from the counts. With no other reason for the check,
    /// the result is true, and the check ends there. So the meter, the
    /// threshold of the next collection, and each count stay as with no
    /// service. The function runs on the stack of `observehook.aside`,
    /// not on the native stack of the script. The collector scans each
    /// word of the native stack, and a word that a frame did not write
    /// yet holds the word of an older call at that depth. A frame of a
    /// request, or the zeros of `memPointCold`, changed those old words.
    /// So the live bytes with the service on differed from the live bytes
    /// with it off (rule 10, #2484).
    fn observeStep(p: *anyopaque) callconv(.c) bool {
        const it: *Interp = @ptrCast(@alignCast(p));
        var root = it;
        while (root.parent) |q| root = q;
        @import("observehook.zig").publish(it);
        root.counter.sync();
        // The decision reads the counts: the service can store in `trip`
        // again at any time.
        return root.counter.tripOf() < it.mem_limit and it.cancel_flags.load(.acquire) == 0;
    }

    /// The check of a safe point when `trip` is set and a request of the
    /// observe service is not the only reason. First it writes zeros on
    /// the native stack below this frame, where the frames of the check
    /// and of the collection go. The collector scans each word of those
    /// frames, and a word that a frame did not write yet holds the word
    /// of an older call at that depth, for example of an allocation. An
    /// old word that named a dead list kept it, so the live bytes
    /// depended on the calls before the collection, and the memory count
    /// with the observe service on differed from the count with it off
    /// (rule 10). `max_native` is at most half of each stack (a
    /// coroutine, a thread, the main thread of the host), so a frame
    /// within it has more room below than the zeros need. A frame past it
    /// (the check that fails comes later) writes no zeros (rule 5).
    noinline fn memPointCold(it: *Interp, vm_point: bool) Error!void {
        @branchHint(.cold);
        if (comptime !@import("builtin").cpu.arch.isWasm()) {
            if (it.native_base -| @frameAddress() + scrub_bytes < it.max_native) scrubStack();
        }
        return it.memPointBody(vm_point);
    }

    const scrub_bytes = 64 * 1024;

    /// Writes zeros on the native stack below the base of an outermost
    /// script. Its frames go on stack that the host used before: an
    /// earlier script, maybe of an interpreter that is gone, whose heap
    /// had the same addresses. A word that a frame did not write yet holds
    /// the word of that older call, and a collection reads it as a
    /// pointer. So the live bytes depended on what the thread ran before,
    /// not only on the script (rules 4 and 10, #2484). The check of a safe
    /// point writes zeros only below its own frame, not in the frames of
    /// the script above it.
    inline fn scrubBase(it: *Interp) void {
        if (comptime @import("builtin").cpu.arch.isWasm()) return;
        if (host_margin + scrub_bytes < it.max_native) scrubStack();
    }

    noinline fn scrubStack() void {
        var buf: [scrub_bytes]u8 = undefined;
        @memset(@as(*volatile [scrub_bytes]u8, &buf), 0);
    }

    noinline fn memPointBody(it: *Interp, vm_point: bool) Error!void {
        @branchHint(.cold);
        const heap_mod = @import("heap.zig");
        const h = it.heap;
        var root = it;
        while (root.parent) |p| root = p;
        if (it.meter != null) @import("meter.zig").sync(it);
        if (root != it and root.meter != null) @import("meter.zig").sync(root);
        if (comptime thread_mod.supported) {
            if (root.worker) |w| try thread_mod.safePoint(it, w);
        }
        if (it.cancel_flags.load(.acquire) != 0) try it.cancelPoint();
        const c = &root.counter;
        var want = c.used >= c.gc_at or it.counter.used > it.mem_limit;
        const stress = h.stress != 0;
        if (stress) want = (!gc.precise or vm_point) and h.stressDue() or it.counter.used > it.mem_limit;
        var next = c.used +| (1 << 20);
        var collected = false;
        if (want) {
            it.gc.vm_point = vm_point;
            defer it.gc.vm_point = false;
            h.roots_ctx = it;
            if (gc.allowed(it)) {
                heap_mod.collect(h);
                collected = h.mark_ok;
                // The threshold counts the live bytes of the heap, and the
                // counter all memory of the interpreter: the room before
                // the next collection is the threshold less the live
                // bytes. A counter above the threshold with memory out of
                // the heap would else collect again after 1 MiB (#2518).
                if (collected) next = c.used +| @max(h.threshold -| h.live_bytes, 1 << 20);
                if (collected and c.used <= root.mem_limit) c.over_start = false;
            }
        }
        // A precise build that waits for a clean safe point keeps `trip`
        // high, so the next clean point of `vm.exec` collects.
        const waiting = gc.precise and !collected and root.gc.on and it.gc.scope != 0;
        if (stress) c.rearm(0) else if (!waiting) c.rearm(next);
        if (it.overLimit()) return it.memError();
    }

    /// The error at the memory limit. Its message is static, so the
    /// error needs no allocation. The trace has only the message.
    pub fn memError(it: *Interp) Error {
        var root = it;
        while (root.parent) |p| root = p;
        const in_thread = if (root.worker) |w| !w.is_main else false;
        it.result = .{ .str = if (in_thread) "the thread used too much memory: its limit is -memory of thread::create, or --thread-mem" else "the script used too much memory" };
        it.err.code = .{ .str = "NONE" };
        it.err.active = false;
        return error.TclError;
    }

    /// Precise builds: records a call from `vm.exec`. A proc continues
    /// the clean chain. A native command continues it only when
    /// `cmds.isBodyCommand` lists it.
    pub inline fn markDirect(it: *Interp, command: *const Command, words: [*]const Value) void {
        if (!gc.isClean(it)) return;
        switch (command.impl) {
            .proc => it.gc.token = true,
            .native => |f| if (cmds.isBodyCommand(f)) {
                it.gc.direct = @intFromPtr(words);
            },
        }
    }

    /// Precise builds: ends the record of `markDirect`.
    pub inline fn clearDirect(it: *Interp) void {
        it.gc.token = false;
        it.gc.direct = 0;
    }

    /// True once for the direct call with the words `argv`. The caller
    /// then pins each value that only its frame holds.
    fn takeDirect(it: *Interp, argv: []const Value) bool {
        if (!gc.precise or argv.len == 0) return false;
        if (it.gc.direct != @intFromPtr(argv.ptr) or !gc.isClean(it)) return false;
        it.gc.direct = 0;
        return true;
    }

    /// Runs the body script of a command. In a direct call of a precise
    /// build, the body stays in the clean chain. `keep` has each address
    /// that only the frame of the command holds across the body.
    pub fn evalBody(it: *Interp, s: *Script, argv: []const Value, keep: []const usize) Error!Value {
        if (!it.takeDirect(argv)) return it.evalScript(s);
        const mark = it.gc.pins.items.len;
        defer {
            it.gc.pins.items.len = mark;
            it.gc.token = false;
        }
        try it.gc.pins.append(it.heap.backing, @intFromPtr(argv.ptr));
        try it.gc.pins.appendSlice(it.heap.backing, keep);
        s.runs = @max(s.runs, 1);
        it.gc.token = true;
        return it.evalScript(s);
    }

    /// True when the bytecode drops the result of this call. Clears the
    /// hint.
    pub fn takeDropped(it: *Interp, argv: []const Value) bool {
        const hit = it.drop_argv == @intFromPtr(argv.ptr);
        it.drop_argv = 0;
        return hit;
    }

    /// Prepares a proc call from a body command, as `evalBody` does.
    /// Returns the mark for `endProcBody`, or null.
    pub fn beginProcBody(it: *Interp, argv: []const Value, keep: []const usize) Allocator.Error!?usize {
        if (!it.takeDirect(argv)) return null;
        const mark = it.gc.pins.items.len;
        try it.gc.pins.append(it.heap.backing, @intFromPtr(argv.ptr));
        try it.gc.pins.appendSlice(it.heap.backing, keep);
        it.gc.token = true;
        return mark;
    }

    pub fn endProcBody(it: *Interp, mark: ?usize) void {
        const m = mark orelse return;
        it.gc.pins.items.len = m;
        it.gc.token = false;
    }

    /// Precise builds: a direct call of a command that runs a body many
    /// times, such as a loop, stays in the clean chain for each run of
    /// the body (ztcl#1310). With no clean chain, a collection waits for
    /// the end of the loop. `keep` has each address that only the frame
    /// of the command holds across the runs. Returns the mark for
    /// `endBodies`, or null for a call that is not direct.
    pub fn beginBodies(it: *Interp, argv: []const Value, keep: []const usize) Allocator.Error!?usize {
        if (!it.takeDirect(argv)) return null;
        const mark = it.gc.pins.items.len;
        try it.gc.pins.append(it.heap.backing, @intFromPtr(argv.ptr));
        try it.gc.pins.appendSlice(it.heap.backing, keep);
        return mark;
    }

    /// Replaces address `i` of the `keep` of `beginBodies`, for a block
    /// that moves between the runs, as the list of the results of `lmap`.
    pub fn moveKept(it: *Interp, mark: ?usize, i: usize, addr: usize) void {
        const m = mark orelse return;
        it.gc.pins.items[m + 1 + i] = addr;
    }

    /// Runs one body of a command of `beginBodies`. The result is valid
    /// until the next safe point.
    pub fn runBody(it: *Interp, mark: ?usize, s: *Script, drop: bool) Error!Value {
        if (mark == null) return if (drop) blk: {
            try it.evalDropped(s);
            break :blk Value.empty;
        } else it.evalScript(s);
        defer it.gc.token = false;
        s.runs = @max(s.runs, 1);
        it.gc.token = true;
        if (drop) {
            try it.evalDropped(s);
            return Value.empty;
        }
        return it.evalScript(s);
    }

    pub fn endBodies(it: *Interp, mark: ?usize) void {
        it.endProcBody(mark);
    }

    /// The limit check of each safe point outside `vm.exec`.
    pub inline fn checkMem(it: *Interp) Error!void {
        if (it.counter.trip >= it.mem_limit) try it.memPoint(false);
    }

    /// Keeps `v` and each block that it reaches until `release(v)`. A
    /// value from `eval` is valid until the next call into the
    /// interpreter. `hold` keeps it longer.
    pub fn hold(it: *Interp, v: Value) Allocator.Error!void {
        try it.held.hold(it.heap.backing, v);
    }

    /// Ends one `hold` of `v`.
    pub fn release(it: *Interp, v: Value) void {
        it.held.release(v);
    }

    /// Adds a range of embedder memory that can hold values. Each
    /// aligned word of the range is a possible pointer.
    pub fn addRoot(it: *Interp, bytes: []const u8) Allocator.Error!void {
        try it.gc.roots.append(it.heap.backing, bytes);
    }

    /// Ends `addRoot` for the same range.
    pub fn removeRoot(it: *Interp, bytes: []const u8) void {
        for (it.gc.roots.items, 0..) |r, i| {
            if (r.ptr == bytes.ptr and r.len == bytes.len) {
                _ = it.gc.roots.swapRemove(i);
                return;
            }
        }
    }

    /// Frees the tables of the caches that key a value by its address,
    /// and empties the text cache.
    pub fn freeCaches(it: *Interp) void {
        it.caches.script.deinit(it.heap.backing);
        it.caches.expr.deinit(it.heap.backing);
        it.caches.lambda.deinit(it.heap.backing);
        it.cmd_values.deinit(it.heap.backing);
        it.cmd_values = .empty;
        it.caches.script = .empty;
        it.caches.expr = .empty;
        it.caches.lambda = .empty;
        it.caches.text = @splat(.{});
        it.caches.text_hand = 0;
        it.caches.text_used = 0;
    }

    /// True when this interpreter owns its heap.
    pub fn isRoot(it: *const Interp) bool {
        return it.heap == &it.own_heap;
    }

    /// Tells the heap how to find the roots of a collection.
    pub fn setRoots(it: *Interp) void {
        it.own_heap.roots_ctx = it;
        it.own_heap.roots_fn = gc.markRoots;
    }

    /// Makes the interpreter new again: all commands, variables, and
    /// values of scripts go away, and the arena frees its memory. The
    /// limits, the output, and the data of the embedder stay.
    pub fn reset(it: *Interp) Allocator.Error!void {
        @import("probe.zig").dropAll(it);
        @import("meter.zig").sync(it);
        if (comptime thread_mod.supported) thread_mod.endGroup(it);
        @import("child.zig").destroyAll(it);
        @import("event.zig").forget(it);
        if (comptime chan_supported) @import("chan.zig").closeAll(it);
        @import("watch.zig").closeAll(it);
        @import("device.zig").closeAll(it);
        @import("dde.zig").drop(it);
        if (comptime @import("build_options").mod_vt) @import("vt.zig").closeAll(it);
        if (comptime features.on("tui")) @import("tui/cmd.zig").closeAll(it);
        if (comptime sqlite_on) @import("sqlite/cmd.zig").closeAll(it);
        if (comptime @import("build_options").mod_typeset and !@import("builtin").cpu.arch.isWasm()) @import("typeset/cmd.zig").closeAll(it);
        if (comptime @import("build_options").mod_wasmrt and @import("fsroot.zig").supported and !@import("builtin").cpu.arch.isWasm()) @import("wasmrt/cmd.zig").closeAll(it);
        @import("microvm.zig").closeAll(it);
        if (comptime exec_supported) proc_mod.abandonAll(it);
        if (comptime cext_mod.supported) cext_mod.drop(it);
        if (cext_mod.drop_hook) |f| f(it);
        // The arena frees the memory of the mounts.
        @import("vfs.zig").drop(it);
        it.vfs = .{};
        const fs_keep = it.fs;
        defer it.fs = fs_keep;
        const caps = it.capabilities;
        defer it.capabilities = caps;
        if (it.points) |s| s.programs = .empty;
        it.freeCaches();
        it.tail_words = null;
        if (it.isRoot()) it.own_heap.reset();
        it.counter.releaseSpare();
        const counter = it.counter;
        const own = it.own_heap;
        const heap = it.heap;
        const keep = it.*;
        // No code of the old heap stays, so the machine code goes too.
        jit_mod.flush(it);
        it.* = .{ .counter = counter, .own_heap = own, .heap = heap, .kids = keep.kids, .gc = .{ .on = keep.gc.on, .roots = keep.gc.roots, .pins = keep.gc.pins }, .held = keep.held, .jit = keep.jit };
        it.held.clear();
        it.gc.pins.clearRetainingCapacity();
        it.counter.refused = false;
        it.counter.over_start = false;
        if (it.isRoot()) it.counter.rearm(if (it.heap.stress != 0) 0 else @import("heap.zig").min_threshold);
        it.mem_limit = keep.mem_limit;
        it.compute_limit = keep.compute_limit;
        it.max_depth = keep.max_depth;
        it.max_nest = keep.max_nest;
        it.max_native = keep.max_native;
        it.output = keep.output;
        it.user = keep.user;
        it.noise_seed = keep.noise_seed;
        it.hosts.clock = keep.hosts.clock;
        it.hosts.event = keep.hosts.event;
        it.hosts.launch = keep.hosts.launch;
        it.hosts.random = keep.hosts.random;
        it.hosts.registry_allow = keep.hosts.registry_allow;
        it.hosts.credential_allow = keep.hosts.credential_allow;
        it.hosts.keychain_allow = keep.hosts.keychain_allow;
        it.hosts.dde_allow = keep.hosts.dde_allow;
        it.dde_strict = keep.dde_strict;
        it.hosts.defaults_allow = keep.hosts.defaults_allow;
        it.hosts.services_allow = keep.hosts.services_allow;
        it.hosts.notify = keep.hosts.notify;
        it.hosts.vm = keep.hosts.vm;
        it.hosts.exec = keep.hosts.exec;
        it.hosts.env = keep.hosts.env;
        it.exec_env_array = keep.exec_env_array;
        it.env_family = keep.env_family;
        it.hosts.net = keep.hosts.net;
        it.thread_limits = keep.thread_limits;
        // A meter of the embedder counts on across the reset.
        it.meter = keep.meter;
        it.meter_mark = it.compute_limit;
        it.meter_resv = keep.meter_resv;
        it.meter_ns = keep.meter_ns;
        it.meter_cpu = keep.meter_cpu;
        it.meters = keep.meters;
        it.meter_key = keep.meter_key;
        it.parent = keep.parent;
        it.is_safe = keep.is_safe;
        try it.start();
        try it.allow(caps);
    }

    /// Frees the memory of past evaluations and keeps the commands, the
    /// procs, the namespaces, and the point programs. Call it between
    /// evaluations. Each value in `roots` stays valid at a new address.
    /// All other values from before the call are invalid after it.
    pub fn compact(it: *Interp, roots: []Value, opts: @import("compact.zig").Options) @import("compact.zig").Error!void {
        return @import("compact.zig").run(it, roots, opts);
    }

    /// The bytes that the arena holds now.
    pub fn memUsed(it: *const Interp) usize {
        return it.counter.used;
    }

    /// The longest message of a cancel, in bytes.
    pub const cancel_max = 512;

    /// The bits of `cancel_flags`.
    pub const cancel_bits = struct {
        pub const cancel: u32 = 1;
        pub const unwind: u32 = 2;
    };

    /// Cancels the script that runs in `it`, from any thread. The script
    /// gets an error at its next check point: "eval canceled" with the
    /// error code `TCL CANCEL ICANCEL`, or with `unwind` "eval unwound"
    /// with `TCL CANCEL IUNWIND`, which `catch` does not stop. `text` replaces
    /// the message. A script that waits in the event loop of a thread
    /// wakes.
    pub fn cancelEval(it: *Interp, unwind: bool, text: ?[]const u8) Allocator.Error!void {
        while (!it.cancel_lock.tryLock()) {}
        if (text) |t| {
            const n = @min(t.len, cancel_max);
            @memcpy(it.cancel_buf[0..n], t[0..n]);
            it.cancel_len = @intCast(n);
        } else it.cancel_len = null;
        // `cancel_mem` gets its value before the flags, so a reader that
        // sees the flags in `fits` sees the limit.
        const first = it.cancel_flags.load(.acquire) == 0;
        if (first) @atomicStore(usize, &it.cancel_mem, @atomicLoad(usize, &it.mem_limit, .acquire), .release);
        _ = it.cancel_flags.fetchOr(cancel_bits.cancel | (if (unwind) cancel_bits.unwind else 0), .acq_rel);
        if (first) @atomicStore(usize, &it.mem_limit, 0, .release);
        it.cancel_lock.unlock();
        if (comptime thread_mod.supported) {
            var root = it;
            while (root.parent) |p| root = p;
            if (root.worker) |w| thread_mod.wakeWorker(w);
        }
    }

    /// Takes a pending cancel, and gives back `mem_limit`. Gives the bits.
    /// The message goes to `buf`.
    fn takeCancel(it: *Interp, buf: *[cancel_max]u8) struct { bits: u32, text: ?[]const u8 } {
        while (!it.cancel_lock.tryLock()) {}
        defer it.cancel_lock.unlock();
        const bits = it.cancel_flags.swap(0, .acq_rel);
        if (bits != 0) @atomicStore(usize, &it.mem_limit, it.cancel_mem, .release);
        const len = it.cancel_len orelse return .{ .bits = bits, .text = null };
        it.cancel_len = null;
        @memcpy(buf[0..len], it.cancel_buf[0..len]);
        return .{ .bits = bits, .text = buf[0..len] };
    }

    /// The error of a pending cancel, at a check point.
    fn cancelPoint(it: *Interp) Error!void {
        var buf: [cancel_max]u8 = undefined;
        const c = it.takeCancel(&buf);
        if (c.bits == 0) return;
        const unwind = c.bits & cancel_bits.unwind != 0;
        const msg: []const u8 = c.text orelse if (unwind) "eval unwound" else "eval canceled";
        if (unwind) it.cancel_unwinding = true;
        // A deleted interpreter gives the error code of Tcl.
        if (it.doomed) {
            var code: std.ArrayList(u8) = .empty;
            try code.appendSlice(it.alloc(), "TCL IDELETE ");
            try value.appendElement(it.alloc(), &code, msg, false);
            return it.failCode(code.items, "{s}", .{msg});
        }
        // The error code of Tcl 8.6 has the message as its last word.
        var code: std.ArrayList(u8) = .empty;
        try code.appendSlice(it.alloc(), if (unwind) "TCL CANCEL IUNWIND " else "TCL CANCEL ICANCEL ");
        try value.appendElement(it.alloc(), &code, msg, false);
        return it.failCode(code.items, "{s}", .{msg});
    }

    /// True when the error that unwinds is one that a script cannot
    /// catch: the end of the compute limit or of the memory, or an
    /// unwind of a cancel.
    pub fn uncatchable(it: *Interp) bool {
        // A count above 0 has units again: a failed limit is over.
        if (it.compute_limit > 0) it.limit_failed = false;
        return it.limit_failed or it.overLimit() or it.cancel_unwinding;
    }

    /// `compute_limit` is zero: the end of the compute limit, or the floor
    /// of an `interp limit`. Gives back with units to spend, or fails.
    pub fn limitOut(it: *Interp) Error!void {
        @branchHint(.cold);
        if (it.lim_hold == 0) {
            it.limit_failed = true;
            return it.fail("compute limit reached", .{});
        }
        @import("interplimit.zig").reached(it) catch |e| {
            it.limit_failed = true;
            return e;
        };
        it.limit_failed = false;
    }

    /// Spends `cost` units at once, for work on large data.
    pub fn spendUnits(it: *Interp, cost: u64) Error!void {
        var left = cost;
        while (left > it.compute_limit) {
            left -= it.compute_limit;
            it.compute_limit = 0;
            try it.limitOut();
        }
        it.compute_limit -= left;
    }

    /// The error of a charge that the units left did not cover.
    pub fn limitFail(it: *Interp) Error {
        @branchHint(.cold);
        it.limit_failed = true;
        if (it.lim_hold == 0) return it.fail("compute limit reached", .{});
        return @import("interplimit.zig").failNow(it);
    }

    /// The check of `Tcl_Canceled`: 0 with no cancel, 1 for a cancel, and
    /// 2 for an unwind. With `unwind_only`, a cancel with no unwind gives
    /// 0. A pending cancel that it gives is taken, as at a check point.
    /// `it.result` and `it.err.code` get the message and the code.
    pub fn takeCanceled(it: *Interp, unwind_only: bool) Error!u2 {
        if (it.cancel_unwinding) {
            _ = it.failCode("TCL CANCEL IUNWIND {eval unwound}", "eval unwound", .{}) catch {};
            return 2;
        }
        const bits = it.cancel_flags.load(.acquire);
        if (bits == 0 or (unwind_only and bits & cancel_bits.unwind == 0)) return 0;
        it.cancelPoint() catch |e| {
            if (e != error.TclError) return e;
            return if (it.cancel_unwinding) 2 else 1;
        };
        return 0;
    }

    /// True above the memory limit, or after the counter refused a
    /// request above the hard cap. In a top-level eval that started
    /// above the limit, only the hard cap applies.
    pub fn overLimit(it: *const Interp) bool {
        if (it.counter.refused) return true;
        if (it.counter.used <= it.mem_limit or it.counter.over_start) return false;
        if (it.cancel_flags.load(.acquire) != 0) return it.counter.used > @atomicLoad(usize, &it.cancel_mem, .acquire);
        // A stop of a thread stores zero in `mem_limit` for a moment.
        if (comptime thread_mod.supported) return thread_mod.overLimit(it);
        return true;
    }

    fn start(it: *Interp) Allocator.Error!void {
        it.frame = &it.global;
        try cmds.register(it);
        if (comptime features.on("oo")) try @import("oo.zig").register(it);
        try it.startVars();
    }

    /// Sets the variables that each interpreter has. They have fixed
    /// values on all platforms, so a script gives the same result
    /// everywhere.
    pub fn startVars(it: *Interp) Allocator.Error!void {
        trace.installPrecision(it) catch return error.OutOfMemory;
        _ = it.eval("array set tcl_platform {platform unix os ztcl osVersion 0 machine generic user {} byteOrder littleEndian wordSize 8 pointerSize 8 engine ztcl pathSeparator :}") catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            else => unreachable,
        };
        try it.setVersionVars();
    }

    /// Makes the interpreter follow Tcl release `v`. It sets
    /// `tcl_version`, `tcl_patchLevel`, and the version of the package
    /// `Tcl`. Call it before a script runs. A child interpreter and a
    /// thread start with the release of their parent.
    pub fn setTclVersion(it: *Interp, v: TclVersion) Allocator.Error!void {
        it.tcl = v;
        // The objects made before and after have other paths (`siteNs`).
        if (it.oo != null) {
            it.obj_ns_odd = true;
            it.epoch += 1;
        }
        try it.setVersionVars();
        // Tcl 9 has no `tcl_precision`: a double has the shortest form.
        const prec = it.lookup(&it.global, "tcl_precision");
        if (v != .v8_6) {
            if (prec) |c| if (c.v == .traced and c.v.traced.precision) {
                c.v = .undef;
            };
            it.precision = 0;
        } else if (prec == null or prec.?.v == .undef) {
            trace.installPrecision(it) catch return error.OutOfMemory;
        }
        try @import("tcl9.zig").apply(it);
        try @import("clock.zig").msgcatSync(it);
        if (it.capabilities & @backingInt(Capability.package) != 0) it.provideOO(true);
        @import("pkg.zig").retagTcl(it) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {},
        };
    }

    /// TclOO 1.1.0 of Tcl 8.6.16, or TclOO and tcl::oo 1.3.1 of Tcl 9.1,
    /// and the version variables of ::oo. As tclOO.c, `package ifneeded`
    /// knows each too, so `package versions` lists it. A change of the
    /// version of Tcl provides them again.
    fn provideOO(it: *Interp, again: bool) void {
        // As the setup of a capability, this uses no compute units.
        const left = it.compute_limit;
        const mark = it.meter_mark;
        it.compute_limit = std.math.maxInt(u64);
        it.meter_mark = it.compute_limit;
        defer {
            it.compute_limit = left;
            it.meter_mark = mark;
        }
        // A change of version forgets the packages of the old one, with
        // no script: the package command of a safe interpreter has no
        // forget, and an error sets errorInfo.
        if (again) for ([_][]const u8{ "TclOO", "tcl::oo" }) |n| {
            _ = it.pkg.table.orderedRemove(n);
        };
        _ = it.eval(if (it.tcl9())
            "package provide TclOO 1.3.1; package ifneeded TclOO 1.3.1 {# Already present, OK?}; package provide tcl::oo 1.3.1; package ifneeded tcl::oo 1.3.1 {# Already present, OK?}; namespace eval ::oo {variable patchlevel 1.3.1 version 1.3}"
        else
            "package provide TclOO 1.1.0; package ifneeded TclOO 1.1.0 {# Already present, OK?}; namespace eval ::oo {variable patchlevel 1.1.0 version 1.1.0}") catch {};
    }

    /// True when the interpreter follows Tcl 9.0 or 9.1.
    pub fn tcl9(it: *const Interp) bool {
        return it.tcl != .v8_6;
    }

    fn setVersionVars(it: *Interp) Allocator.Error!void {
        const v = it.tcl;
        it.setVar("::tcl_version", .{ .str = v.version() }) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {},
        };
        it.setVar("::tcl_patchLevel", .{ .str = v.patchLevel() }) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {},
        };
    }

    /// Turns on capabilities: the bits of `Capability`. A capability
    /// adds its commands. The default interpreter has none. The setup of
    /// a capability, such as the script of `msgcat`, uses no compute
    /// units of the interpreter, so the units of a script do not depend
    /// on its capabilities. The setup runs with no compute limit. After
    /// it, the count and the mark of the meter are the same as before.
    pub fn allow(it: *Interp, bits: u64) Allocator.Error!void {
        const left = it.compute_limit;
        const mark = it.meter_mark;
        it.compute_limit = std.math.maxInt(u64);
        it.meter_mark = it.compute_limit;
        defer {
            it.compute_limit = left;
            it.meter_mark = mark;
        }
        try it.allowCommands(bits);
    }

    /// Puts each variable of `host_env` in the array `env`, as tclsh
    /// does. The array is a copy: a write to it changes no environment
    /// of the host. With `exec`, the next program gets it (`programEnv`).
    /// The array `env`: shared with the parent when the parent has one,
    /// as in Tcl (`envshare.zig`), else from the environment of the host.
    fn fillEnvArray(it: *Interp) Allocator.Error!void {
        return @import("envshare.zig").fill(it, it.hosts.env);
    }

    /// The environment of a program that `exec`, `open |`, or `ztcl::pty
    /// spawn` starts. When it came from the host (`exec_env_array`), it
    /// is the array `env` as it is now, as in tclsh (ztcl#1205): a write
    /// or an unset of an element reaches the next program, and the
    /// environment of the ztcl process stays the same. An embedder that
    /// sets `exec_host.env` (`--exec-env`), before or after `exec` is
    /// allowed, gives that environment. An element whose name
    /// is empty or has `=` or a NUL, or whose value has a NUL, is left out.
    pub fn programEnv(it: *Interp, a: Allocator) Allocator.Error![]const [:0]const u8 {
        if (!it.exec_env_array or it.hosts.exec.env.ptr != it.hosts.env.ptr) return it.hosts.exec.env;
        const cell = (try it.globalEntry("env")).target();
        const map: *ArrayMap = switch (cell.v) {
            .arr => |m| m,
            .traced => |t| switch (t.inner) {
                .arr => |m| m,
                else => return &.{},
            },
            else => return &.{},
        };
        const out = try a.alloc([:0]const u8, map.count());
        var n: usize = 0;
        var iter = map.iterator();
        while (iter.next()) |kv| {
            const name = kv.key_ptr.*;
            if (name.len == 0 or std.mem.indexOfAny(u8, name, "=\x00") != null) continue;
            const val = try it.str(kv.value_ptr.*);
            if (std.mem.indexOfScalar(u8, val, 0) != null) continue;
            out[n] = try std.fmt.allocPrintSentinel(a, "{s}={s}", .{ name, val }, 0);
            n += 1;
        }
        return out[0..n];
    }

    /// Points `exec_host.env` at `programEnv` until `restore`, so the
    /// search of `PATH` and the environment of the program read the same
    /// list.
    pub fn useProgramEnv(it: *Interp, a: Allocator) Allocator.Error![]const [:0]const u8 {
        const saved = it.hosts.exec.env;
        it.hosts.exec.env = try it.programEnv(a);
        return saved;
    }

    fn allowCommands(it: *Interp, req: u64) Allocator.Error!void {
        // `exec` includes `env` (ztcl#1179): a program of `exec` reads the
        // environment already, so the array adds no power. A build with no
        // `exec`, such as WASI, keeps `env` off.
        const exec_bit = @backingInt(Capability.exec);
        const env_bit = @backingInt(Capability.env);
        const has_exec = comptime exec_supported and features.on("exec");
        const bits = if (has_exec and req & exec_bit != 0) req | env_bit else req;
        const new = bits & ~it.capabilities;
        it.capabilities |= bits;
        if (new & env_bit != 0) try it.fillEnvArray();
        // The programs of `exec` get the environment of the host, unless
        // the embedder gave them one (`--exec-env`).
        if (comptime @hasField(ProcHost, "env")) {
            if (new & exec_bit != 0 and it.hosts.exec.env.len == 0) {
                it.hosts.exec.env = it.hosts.env;
                it.exec_env_array = true;
            }
        }
        if (new & @backingInt(Capability.package) != 0) {
            try it.register("package", @import("pkg.zig").cmdPackage);
            try it.register("unload", @import("pkg.zig").cmdUnload);
            try it.register("tcl::LibraryScript", @import("pkg.zig").cmdLibraryScript);
            // `load` with no loader of C packages: the checks of Tcl and
            // its errors. The capability `cext` puts the loader in its
            // place.
            try it.register("load", @import("pkg.zig").cmdLoad);
            it.provideOO(false);
            // auto_path, the pkgIndex.tcl search, auto_load, and history.
            _ = it.eval(@embedFile("library.tcl")) catch {};
        }
        if ((comptime features.on("interp")) and (new & @backingInt(Capability.interp) != 0)) try it.register("interp", @import("child.zig").cmdInterp);
        if ((comptime features.on("clock")) and (new & @backingInt(Capability.clock) != 0)) try @import("clock.zig").register(it);
        if ((comptime features.on("event")) and (new & @backingInt(Capability.event) != 0)) try @import("event.zig").register(it);
        if ((comptime features.on("launch")) and (new & @backingInt(Capability.launch) != 0)) try @import("launch.zig").register(it);
        if ((comptime features.on("registry")) and (new & @backingInt(Capability.registry) != 0)) try @import("winreg.zig").register(it);
        if ((comptime features.on("credential")) and (new & @backingInt(Capability.credential) != 0)) try @import("wincred.zig").register(it);
        if ((comptime features.on("folder")) and (new & @backingInt(Capability.env) != 0)) try @import("winfolder.zig").register(it);
        if ((comptime features.on("keychain")) and (new & @backingInt(Capability.keychain) != 0)) try @import("mac.zig").registerKeychain(it);
        if ((comptime features.on("defaults")) and (new & @backingInt(Capability.defaults) != 0)) try @import("mac.zig").registerDefaults(it);
        if ((comptime features.on("linux")) and (new & @backingInt(Capability.linux) != 0)) try @import("linux.zig").register(it);
        if ((comptime features.on("screen")) and (new & @backingInt(Capability.screen) != 0)) try @import("screen/cmd.zig").register(it);
        if ((comptime features.on("notify")) and (new & @backingInt(Capability.notify) != 0)) try @import("notify.zig").register(it);
        if ((comptime features.on("device")) and (new & @backingInt(Capability.device) != 0)) try @import("device.zig").register(it);
        if ((comptime features.on("tui")) and (new & @backingInt(Capability.tui) != 0)) try @import("tui/cmd.zig").register(it);
        if ((comptime sqlite_on) and (new & @backingInt(Capability.sqlite) != 0)) try @import("sqlite/cmd.zig").register(it);
        if ((comptime features.on("sysinfo")) and (new & @backingInt(Capability.sysinfo) != 0)) try @import("sysinfo.zig").register(it);
        if ((comptime features.on("signal")) and (new & @backingInt(Capability.signal) != 0)) try @import("sysinfo_signal.zig").register(it);
        if ((comptime features.on("location")) and (new & @backingInt(Capability.location) != 0)) try @import("location.zig").register(it);
        if ((comptime features.on("motion")) and (new & @backingInt(Capability.sensors) != 0)) try @import("motion.zig").register(it);
        if ((comptime features.on("audio")) and (new & @backingInt(Capability.audio) != 0)) try @import("audio.zig").register(it);
        if ((comptime features.on("mic")) and (new & @backingInt(Capability.mic) != 0)) try @import("audio/mic.zig").register(it);
        if ((comptime features.on("vm")) and (new & @backingInt(Capability.vm) != 0)) try @import("microvm.zig").register(it);
        if ((comptime @import("build_options").mod_tensor) and (new & @backingInt(Capability.gpu) != 0)) try @import("tensor/gpu.zig").register(it);
        if ((comptime features.on("meter")) and (new & @backingInt(Capability.meter) != 0)) try it.register("ztcl::meter", @import("metercmd.zig").cmdMeter);
        if ((comptime features.on("meter")) and (new & @backingInt(Capability.meter) != 0)) try it.register("ztcl::gc", @import("gccmd.zig").cmdGc);
        if (comptime cext_mod.supported) {
            if (new & @backingInt(Capability.cext) != 0) try cext_mod.register(it);
        }
        if (comptime chan_supported) {
            if (new & @backingInt(Capability.channels) != 0) try @import("chan.zig").register(it);
        }
        if (comptime fs_supported) {
            if (new & @backingInt(Capability.file) != 0) {
                try @import("filecmd.zig").register(it);
                if (comptime features.on("appdata")) try @import("appdata.zig").register(it);
                if (comptime features.on("watch")) try @import("watch.zig").register(it);
                if (comptime features.on("filesync")) try @import("filesync.zig").register(it);
            }
            const vfs_bits = @backingInt(Capability.embedded) | @backingInt(Capability.file);
            if (new & vfs_bits != 0) try @import("vfs.zig").register(it);
            if (comptime chan_supported) {
                // The commands check `vfs.gate`, so a path outside a
                // mount needs `channels` or `file`.
                if (new & @backingInt(Capability.embedded) != 0) {
                    try @import("chan.zig").register(it);
                    try @import("filecmd.zig").register(it);
                }
            }
        }
        if (comptime exec_supported and features.on("exec")) {
            if (new & @backingInt(Capability.exec) != 0) {
                try proc_mod.register(it);
                try pty_mod.register(it);
            }
        }
        // WASI preview 1 has no sockets.
        if (comptime chan_supported and @import("builtin").os.tag != .wasi and (!on_free or @import("sys.zig").network_service_build) and features.on("socket")) {
            if (new & @backingInt(Capability.socket) != 0) {
                try it.register("socket", @import("sock.zig").cmdSocket);
                try it.register("ztcl::socket", @import("udp.zig").cmdSocket);
            }
        }
        // The crypto commands are for native builds (`modules.zig`).
        if (comptime crypto_on) {
            if (new & @backingInt(Capability.random) != 0) try it.register("ztcl::crypto::random", @import("crypto/cmd.zig").cmdRandom);
        }
        if (comptime thread_mod.supported and features.on("thread")) {
            // The thread commands depend on the other bits, so each new
            // bit registers them again.
            if (new != 0 and it.capabilities & @backingInt(Capability.thread) != 0) try thread_mod.register(it);
        }
    }

    /// True when the file capabilities have a root folder or host mode.
    pub fn fs_ok(it: *const Interp) bool {
        return it.fs.fd >= 0 or it.fs.host or it.fs.ro.len > 0;
    }

    pub fn deinit(it: *Interp) void {
        if (it.on_deinit) |f| {
            it.on_deinit = null;
            f(it);
        }
        if (it.env_family) |f| @import("envshare.zig").leave(it, f);
        @import("observehook.zig").removed(it);
        @import("observehook.zig").freeAside(it);
        if (comptime @import("build_options").mod_tensor) {
            if (it.isRoot()) @import("tensor/gpu.zig").deinit(it);
        }
        @import("probe.zig").dropAll(it);
        @import("meter.zig").deinitInterp(it);
        if (comptime thread_mod.supported) thread_mod.endGroup(it);
        if (!it.isRoot()) {
            var root = it.parent.?;
            while (root.parent) |p| root = p;
            root.counter.unfollow(&it.counter);
        }
        @import("child.zig").destroyAll(it);
        @import("interplimit.zig").free(it);
        if (comptime chan_supported) @import("chan.zig").closeAll(it);
        @import("vfs.zig").drop(it);
        it.hosts.dns_cache.deinit(it.heap.backing);
        if (it.template) |t| t.deinit(it.heap.backing);
        @import("watch.zig").closeAll(it);
        @import("device.zig").closeAll(it);
        @import("dde.zig").drop(it);
        if (comptime @import("build_options").mod_vt) @import("vt.zig").closeAll(it);
        if (comptime features.on("tui")) @import("tui/cmd.zig").closeAll(it);
        if (comptime sqlite_on) @import("sqlite/cmd.zig").closeAll(it);
        if (comptime @import("build_options").mod_typeset and !@import("builtin").cpu.arch.isWasm()) @import("typeset/cmd.zig").closeAll(it);
        if (comptime @import("build_options").mod_wasmrt and @import("fsroot.zig").supported and !@import("builtin").cpu.arch.isWasm()) @import("wasmrt/cmd.zig").closeAll(it);
        @import("microvm.zig").closeAll(it);
        if (comptime exec_supported) proc_mod.abandonAll(it);
        if (comptime cext_mod.supported) cext_mod.drop(it);
        if (cext_mod.drop_hook) |f| f(it);
        if (comptime fs_supported) {
            if (it.fs.fd >= 0) @import("sys.zig").close(it.fs.fd);
            for (it.fs.ro) |m| @import("sys.zig").close(m.fd);
        } else if (@import("memfs.zig").isMem(it.fs.fd)) @import("memfs.zig").close(it.fs.fd);
        it.freeCaches();
        it.gc.roots.deinit(it.heap.backing);
        it.held.deinit(it.heap.backing);
        it.gc.pins.deinit(it.heap.backing);
        if (it.isRoot()) {
            it.kids.deinit(it.heap.backing);
            it.own_heap.deinit();
        }
        it.counter.releaseSpare();
        jit_mod.destroy(it);
    }

    /// Turns the JIT on. Returns false when the build or the system has
    /// no JIT. Only the embedder calls it: a script cannot turn it on.
    pub fn enableJit(it: *Interp, options: jit_mod.Options) bool {
        return jit_mod.enable(it, options);
    }

    /// Turns the JIT off and frees its code. Call it before a script runs,
    /// or when no script of `it` runs. A child made after the call has no
    /// JIT.
    pub fn disableJit(it: *Interp) void {
        jit_mod.destroy(it);
    }

    /// The state of the JIT, and why it is off.
    pub fn jitState(it: *const Interp) jit_mod.Availability {
        return jit_mod.availability(it);
    }

    pub fn alloc(it: *Interp) Allocator {
        return it.heap.allocator();
    }

    /// Registers the native command `name`. A name is from the global
    /// namespace: `::ztk::photo` and `ztk::photo` are the same command.
    /// The table keeps the name without the leading `::`, the key of
    /// `commandKey`.
    pub fn register(it: *Interp, qualified: []const u8, f: NativeFn) Allocator.Error!void {
        const name = std.mem.trimStart(u8, qualified, ":");
        // The native command of a built-in ensemble of Tcl.
        if (builtinens.baseIndex(name)) |i| it.ens_base[i] = f;
        const c = try it.alloc().create(Command);
        c.* = .{ .name = name, .impl = .{ .native = f } };
        if (builtinens.baseIndex(name)) |i| it.ens_cmd[i] = c;
        try it.commands.put(it.alloc(), name, c);
        it.epoch += 1;
    }

    /// Puts the command `c` at `key`, and changes the epoch only when a
    /// cached lookup can give another command now (ztcl#2469). A `new`
    /// in a loop then keeps the caches of each site and of tier 2.
    /// `fresh_ns` is true when the caller made the namespace of `key`
    /// and no script ran since.
    ///
    /// The proof. A lookup of a name N in the current namespace S tries
    /// S::N, then P::N for each namespace P of the path of S, then the
    /// global N (`commandKey`). A site caches only a found command,
    /// never a miss, and each removal of a key changes the epoch. So a
    /// new key K changes a cached result only when K comes before the
    /// found key in the order of some lookup:
    /// - A key that exists is a replacement: the epoch changes.
    /// - A key with an inlined name changes the result of the guard of
    ///   the inline forms (`vm.recheck`): the epoch changes.
    /// - A global K is the last place of a lookup with no path. A path
    ///   can name the global namespace before another namespace, as
    ///   `{:: ::a}` does (namespace-51.6): so while a namespace has a
    ///   path, a new global K changes the epoch.
    /// - K = `oo::ObjD` (D digits): K is S::N or P::N only for S or P
    ///   `oo` and N = `ObjD`. Each later place of that lookup is a key
    ///   Y::ObjD or ObjD, with the text "Obj" outside the forms of
    ///   `Commands.oddObjText`, and `obj_text` is false.
    /// - K = `oo::ObjD::NAME` in a fresh namespace Q = `oo::ObjD`, NAME
    ///   with no "Obj": S = Q is not possible, because no script ran in
    ///   Q, and a site of a namespace that was deleted saw the change of
    ///   the epoch of the delete. P = Q is not possible, because a path
    ///   names only namespaces that exist (`namespace delete` drops a
    ///   deleted namespace from each path). For S or P = `oo`, N =
    ///   `ObjD::NAME`, and each later place is a key Y::ObjD::NAME or
    ///   ObjD::NAME, again with the odd text "Obj". The global namespace
    ///   as S skips S::N, and as P it gives K as the last place.
    /// The command values of `cmd_values` come before each key, so a new
    /// key does not change them.
    pub fn addCommand(it: *Interp, key: []const u8, c: *Command, fresh_ns: bool) Allocator.Error!void {
        const existed = it.commands.contains(key);
        try it.commands.put(it.alloc(), key, c);
        if (existed or Commands.shadowOf(key, c) or it.commands.obj_text) {
            it.epoch += 1;
            return;
        }
        const name = Commands.bare(key);
        if (std.mem.indexOf(u8, name, "::") == null) {
            // A path can name the global namespace before another one.
            if (it.ns_path_count != 0) it.epoch += 1;
            return;
        }
        if (Commands.objPart(name)) |obj| {
            if (obj.len == name.len) return;
            if (fresh_ns) return;
        }
        it.epoch += 1;
    }

    // ---- Errors ----

    pub fn fail(it: *Interp, comptime fmt: []const u8, args: anytype) Error {
        return it.failCode("NONE", fmt, args);
    }

    /// An error with the given `errorCode` (a list in text form).
    pub fn failCode(it: *Interp, code: []const u8, comptime fmt: []const u8, args: anytype) Error {
        // A message with only text in its places is a join of pieces:
        // one copy of the code for all such messages (ztcl#1306).
        if (comptime textPieces(fmt, @TypeOf(args))) |pieces| {
            const names = @typeInfo(@TypeOf(args)).@"struct".field_names;
            var vals: [names.len][]const u8 = undefined;
            inline for (names, 0..) |name, i| vals[i] = @field(args, name);
            return it.failJoin(code, pieces, &vals);
        }
        it.result = .{ .str = try std.fmt.allocPrint(it.alloc(), fmt, args) };
        it.err.code = .{ .str = code };
        return error.TclError;
    }

    /// The message of `pieces` with `vals` between them, and the code.
    noinline fn failJoin(it: *Interp, code: []const u8, pieces: []const []const u8, vals: []const []const u8) Error {
        var n: usize = 0;
        for (pieces) |p| n += p.len;
        for (vals) |v| n += v.len;
        const out = try it.alloc().alloc(u8, n);
        var at: usize = 0;
        for (pieces, 0..) |p, i| {
            @memcpy(out[at..][0..p.len], p);
            at += p.len;
            if (i < vals.len) {
                @memcpy(out[at..][0..vals[i].len], vals[i]);
                at += vals[i].len;
            }
        }
        it.result = .{ .str = out };
        it.err.code = .{ .str = code };
        return error.TclError;
    }

    /// An error whose `errorCode` is `head` and then `word` as one more
    /// list element, as in `TCL LOOKUP INDEX option -bogus`.
    pub fn failWord(it: *Interp, head: []const u8, word: []const u8, comptime fmt: []const u8, args: anytype) Error {
        const a = it.alloc();
        var code: std.ArrayList(u8) = .empty;
        try code.appendSlice(a, head);
        try code.append(a, ' ');
        try value.appendElement(a, &code, word, false);
        return it.failCode(code.items, fmt, args);
    }

    /// The error of a value that is not an integer. Tcl gives the code
    /// `TCL VALUE INTEGER` for a value that holds a double, and `TCL
    /// VALUE NUMBER` for text, also the text of a double.
    pub fn failInt(it: *Interp, v: Value) Error {
        const code = if (v == .double) "TCL VALUE INTEGER" else "TCL VALUE NUMBER";
        return it.failCode(code, "expected integer but got {s}", .{try it.gotText(v)});
    }

    /// `failCode` with an `-errorcode` of the words of `code`, as a list,
    /// for a code with a word of the script, such as an option.
    pub fn failWords(it: *Interp, code: []const []const u8, comptime fmt: []const u8, args: anytype) Error {
        const a = it.alloc();
        const words = try a.alloc(Value, code.len);
        for (code, words) |w, *v| v.* = .{ .str = w };
        it.result = .{ .str = try std.fmt.allocPrint(a, fmt, args) };
        it.err.code = try value.newList(a, words);
        return error.TclError;
    }

    /// The kind of a failed read of a variable, for its `-errorcode`.
    pub const ReadFail = enum {
        /// The variable exists, or it is a local variable of a proc,
        /// and has no value of the kind that the read needs.
        read,
        /// The lookup of a plain name found no variable.
        lookup,
        /// The lookup of the array of an element found no array.
        lookup_elem,
    };

    /// The error of a read of the variable `name`, with the `-errorcode`
    /// of Tcl. Tcl gives `TCL READ VARNAME` for a variable that it found,
    /// and a local variable of a proc is always found. A lookup that
    /// finds no variable gives `TCL LOOKUP VARNAME NAME`, with no NAME
    /// for a local name of a proc.
    pub fn readFail(it: *Interp, kind: ReadFail, name: []const u8, comptime fmt: []const u8, args: anytype) Error {
        const a = it.alloc();
        const local = it.frame != &it.global and it.frame.ns == null and std.mem.indexOf(u8, name, "::") == null;
        it.result = .{ .str = try std.fmt.allocPrint(a, fmt, args) };
        const read = kind == .read or (kind == .lookup and local);
        if (read) {
            it.err.code = .{ .str = "TCL READ VARNAME" };
        } else if (local) {
            it.err.code = .{ .str = "TCL LOOKUP VARNAME" };
        } else {
            it.err.code = try value.newList(a, &.{ .{ .str = "TCL" }, .{ .str = "LOOKUP" }, .{ .str = "VARNAME" }, .{ .str = name } });
        }
        return error.TclError;
    }

    /// The words of a value that is not a number, for a message such as
    /// "expected integer but got ...": the value in quotes, or in Tcl 9
    /// "a list" for a list of more than one element, as `{0x50 0x51}`.
    /// A pure list or dict with no element is "a list" too, and so is
    /// valid list text with white space inside it. Other text keeps its
    /// quotes.
    pub fn gotText(it: *Interp, v: Value) Allocator.Error![]const u8 {
        if (it.tcl9()) {
            if (v == .list) {
                if (v.list.items().len != 1) return "a list";
            } else if (v == .str and value.listFault(v.str) == null) {
                const items = it.list(v) catch &.{};
                if (items.len > 1) return "a list";
                // One element with white space in it, as `{a b}` or
                // `a\ b`, is "a list" too: Tcl counts the words of the
                // text, not the elements.
                if (items.len == 1 and std.mem.indexOfAny(u8, std.mem.trim(u8, v.str, " \t\n\r\x0b\x0c"), " \t\n\r\x0b\x0c") != null) return "a list";
            }
        }
        return std.fmt.allocPrint(it.alloc(), "\"{s}\"", .{try it.str(v)});
    }

    pub fn wrongArgs(it: *Interp, comptime usage: []const u8) Error {
        // Tcl 9.1 names the argument `channel`, Tcl 8.6 `channelId`.
        if (comptime std.mem.indexOf(u8, usage, "channelId") != null) {
            if (it.tcl9()) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"" ++ comptime channelWord(usage) ++ "\"", .{});
        }
        return it.failCode("TCL WRONGARGS", "wrong # args: should be \"" ++ usage ++ "\"", .{});
    }

    fn channelWord(comptime usage: []const u8) []const u8 {
        comptime {
            var out: []const u8 = "";
            var rest: []const u8 = usage;
            while (std.mem.indexOf(u8, rest, "channelId")) |k| {
                out = out ++ rest[0..k] ++ "channel";
                rest = rest[k + "channelId".len ..];
            }
            return out ++ rest;
        }
    }

    /// The string form of `v`. A string needs no call: the readers of
    /// keys and words call this in their loops.
    pub inline fn str(it: *Interp, v: Value) Allocator.Error![]const u8 {
        if (v == .str) return v.str;
        return it.strSlow(v);
    }

    fn strSlow(it: *Interp, v: Value) Allocator.Error![]const u8 {
        if (v == .list) return it.listStr(v.list);
        if (v == .series) return it.listStr(try v.series.expand(it.alloc()));
        return v.toStr(it.alloc());
    }

    /// The string form of a list, kept on the list object for the next
    /// read, as Tcl keeps the string of a list (#1656). Only a list with
    /// no owner keeps it: an owner can write the items in place. The
    /// string is in the heap of the interp, which a child interp shares.
    fn listStr(it: *Interp, l: value.List) Allocator.Error![]const u8 {
        const o = l.obj;
        if (o.own_stamp != 0) return value.listToString(it.alloc(), l.items());
        if (o.str_for == l.len) return o.str;
        const s = try value.listToString(it.alloc(), l.items());
        o.str = s;
        o.str_for = l.len;
        return s;
    }

    /// The items of `v`. A list value needs no call.
    pub inline fn list(it: *Interp, v: Value) Error![]const Value {
        if (v == .list) return v.list.items();
        return it.listSlow(v);
    }

    /// The items of a series of `lseq`, made at the first call and kept
    /// on the series (#2519). The charge of the items is the one of a
    /// list that `lseq` makes, and comes only once.
    pub noinline fn seriesList(it: *Interp, s: *value.Series) Error!value.List {
        if (s.list) |l| return l;
        if (s.len > value.Series.max_items) return it.failCode("TCL MEMORY", "max length of a Tcl list exceeded", .{});
        try @import("stringcmd.zig").chargeEntries(it, @intCast(s.len));
        return s.expand(it.alloc());
    }

    fn listSlow(it: *Interp, v: Value) Error![]const Value {
        if (v == .series) return (try it.seriesList(v.series)).items();
        if (v == .str and v.str.len >= list_cache_min) return it.cachedList(v.str);
        return it.parseList(v);
    }

    fn parseList(it: *Interp, v: Value) Error![]const Value {
        return v.asList(it.alloc()) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.BadList => return it.listError(v),
        };
    }

    /// The error of a value that is not a list.
    pub fn listError(it: *Interp, v: Value) Error {
        const f = value.listFault(try it.str(v)) orelse return it.fail("unmatched open brace or quote in list", .{});
        return it.failCode(f.code(), "{s}", .{try f.text(it.alloc())});
    }

    /// The items of the string `s` through the parse cache
    /// (`ListCache`). Each caller only reads the items.
    fn cachedList(it: *Interp, s: []const u8) Error![]const Value {
        return try it.caches.list.find(it, s, 0, makeList) orelse it.parseList(.{ .str = s });
    }

    fn makeList(it: *Interp, text: []const u8, _: u64) Error!?[]const Value {
        return try it.parseList(.{ .str = text });
    }

    pub fn int(it: *Interp, v: Value) Error!i64 {
        return v.asInt() orelse it.failInt(v);
    }

    /// `int` for an argument that Tcl 8.6 reads with `Tcl_GetIntFromObj`,
    /// such as the count of `lrepeat`. In Tcl 8.6 a value that is no
    /// integer then gives `TCL VALUE INTEGER`, and an integer of more
    /// than 64 bits gives `ARITH IOVERFLOW`. Tcl 9.1 gives the codes of
    /// `int` there. The range stays the one of `int`.
    pub fn int86(it: *Interp, v: Value) Error!i64 {
        if (v.asInt()) |n| return n;
        const overflow = "integer value too large to represent";
        if (v != .double and @import("bigint.zig").isIntegerText(try it.str(v)))
            return it.failCode("ARITH IOVERFLOW {" ++ overflow ++ "}", overflow, .{});
        if (it.tcl != .v8_6) return it.failInt(v);
        return it.failCode("TCL VALUE INTEGER", "expected integer but got {s}", .{try it.gotText(v)});
    }

    /// The integer of `v` as the C function `Tcl_GetIntFromObj` of the
    /// Tcl release in use gives it, for an argument that Tcl or Tk reads
    /// as a C `int`, such as an option of a widget. A value that is no
    /// integer gives `TCL VALUE INTEGER` in Tcl 8.6, which parses the
    /// number with no error first. Tcl 9.1 reads a long, so it gives
    /// the codes of `int`: `TCL VALUE NUMBER` for text, and `TCL VALUE
    /// INTEGER` for a double. A value outside the 32 bits gives `ARITH
    /// IOVERFLOW`: 8.6 takes -0xFFFFFFFF to 0xFFFFFFFF, 9.1 takes
    /// INT_MIN to 0xFFFFFFFF, and both wrap a value above INT_MAX.
    pub fn cInt(it: *Interp, v: Value) Error!i32 {
        const overflow = "integer value too large to represent";
        const n = v.asInt() orelse {
            // An integer of more than 64 bits.
            if (v != .double and @import("bigint.zig").isIntegerText(try it.str(v)))
                return it.failCode("ARITH IOVERFLOW {" ++ overflow ++ "}", overflow, .{});
            if (it.tcl == .v8_6) return it.failCode("TCL VALUE INTEGER", "expected integer but got {s}", .{try it.gotText(v)});
            return it.failInt(v);
        };
        const lo: i64 = if (it.tcl == .v8_6) -0xFFFFFFFF else std.math.minInt(i32);
        if (n < lo or n > 0xFFFFFFFF) return it.failCode("ARITH IOVERFLOW {" ++ overflow ++ "}", overflow, .{});
        return @bitCast(@as(u32, @truncate(@as(u64, @bitCast(n)))));
    }

    /// The number of `v` as a float: an integer or a floating-point
    /// number, with the error of Tcl for any other value.
    pub fn real(it: *Interp, v: Value) Error!f64 {
        const n = v.asNumber() orelse return it.failCode("TCL VALUE NUMBER", "expected floating-point number but got {s}", .{try it.gotText(v)});
        return if (n == .int) @floatFromInt(n.int) else n.double;
    }

    // ---- Evaluation ----

    /// Runs a script text. Returns the result of the last command.
    /// After error.TclError, `result` is the message.
    pub fn eval(it: *Interp, text: []const u8) Error!Value {
        const s = try it.compile(try it.alloc().dupe(u8, text));
        return it.evalTop(s);
    }

    /// `eval` for the text of a file. Tcl runs the commands of the top
    /// level of a file one by one, with no bytecode, so an error in a
    /// body of `for`, `while`, or `if` there has the context lines of
    /// that command in its trace.
    pub fn evalFile(it: *Interp, text: []const u8) Error!Value {
        const s = try it.compile(try it.alloc().dupe(u8, try scriptLines(it.alloc(), text)));
        markFile(s);
        it.err.file_line = 0;
        return it.evalTop(s);
    }

    /// The text of a script file with the line ends of Tcl: Tcl reads a
    /// script with the translation `auto`, so CR LF and a CR alone are a
    /// newline. A text with no CR comes back as it is.
    pub fn scriptLines(a: Allocator, text: []const u8) Allocator.Error![]const u8 {
        if (std.mem.indexOfScalar(u8, text, '\r') == null) return text;
        const out = try a.alloc(u8, text.len);
        var n: usize = 0;
        var i: usize = 0;
        while (i < text.len) : (i += 1) {
            const c = text[i];
            if (c == '\r') {
                if (i + 1 < text.len and text[i + 1] == '\n') i += 1;
                out[n] = '\n';
            } else out[n] = c;
            n += 1;
        }
        return out[0..n];
    }

    /// Makes `s`, the text of the file `script_name`, the newest level
    /// of `info frame`, for a `ztcl` program that runs the commands of the file
    /// one by one. `leaveLevel` ends the level. The level is in the
    /// heap: the list of levels is then a root of `s`, also where the scan
    /// of the frame of the `ztcl` program does not reach the local of `s`.
    pub fn enterFileLevel(it: *Interp, s: *Script) Allocator.Error!*Level {
        const lv = try it.alloc().create(Level);
        s.origin = .file;
        infoframe.enter(it, lv, s);
        return lv;
    }

    pub fn leaveLevel(it: *Interp, lv: *Level) void {
        it.levels = lv.next;
    }

    /// Marks the commands of `s` as the top level of a file.
    pub fn markFile(s: *Script) void {
        for (s.cmds) |*c| c.direct = true;
        s.origin = .file;
    }

    /// Runs a script at the top level: a `return` ends it with a value.
    /// The code of `error.TclCustom` as a script sees it: a signed
    /// 32-bit int, as in Tcl.
    pub fn customCode(it: *const Interp) i64 {
        return @as(i32, @bitCast(it.err.custom_code));
    }

    pub fn evalTop(it: *Interp, s: *Script) Error!Value {
        if (it.compute_limit > 0) it.limit_failed = false;
        return it.evalTopBody(.{ .script = s });
    }

    /// `evalTop` of the words of a pure list: one command with no text
    /// and no parse, as Tcl_EvalObjEx runs a canonical list. `interp
    /// eval` of a list into a child uses it (ztcl#2114).
    pub fn evalTopWords(it: *Interp, items: []const Value) Error!Value {
        return it.evalTopBody(.{ .words = items });
    }

    /// What a top-level eval runs: a compiled script, or the words of
    /// one command.
    const TopBody = union(enum) {
        script: *Script,
        words: []const Value,

        fn run(b: TopBody, it: *Interp) Error!Value {
            return switch (b) {
                .script => |s| it.evalScript(s),
                .words => |w| it.evalWordsAt(w, null),
            };
        }
    };

    fn evalTopBody(it: *Interp, body: TopBody) Error!Value {
        value.precision = trace.currentPrecision(it);
        // A child of the other release can run inside this call, so the
        // number form of the caller comes back at the end.
        const octal_zero = value.octal_zero;
        value.octal_zero = !it.tcl9();
        defer value.octal_zero = octal_zero;
        const list_join_halves = value.list_join_halves;
        value.list_join_halves = it.tcl == .v8_6;
        defer value.list_join_halves = list_join_halves;
        // Inside any other entry of the tree, the frames above this one
        // can hold values. This call then adds no scan range.
        const outer = it.heap.scopes == 0;
        if (outer) try it.startTop(switch (body) {
            .script => |s| @intFromPtr(s),
            .words => |w| @intFromPtr(w.ptr),
        });
        it.heap.scopes += 1;
        defer it.heap.scopes -= 1;
        if (outer) {
            it.native_base = @frameAddress() + host_margin;
            scrubBase(it);
            it.gc.scope = 1;
            if (gc.precise) {
                // The top level runs as bytecode, so a long loop reaches
                // the safe points of `vm.exec`. The program of the
                // debugger stays on the tree path, which calls the line
                // hook for each command (`probe.fireTop`).
                if (body == .script) {
                    const s = body.script;
                    const debugged = @import("probe.zig").enabled and if (it.traces.probes) |st| st.top == s else false;
                    if (!debugged) s.runs = @max(s.runs, 1);
                }
                it.gc.token = true;
            }
        }
        defer if (outer) {
            it.gc.scope = 0;
            if (gc.precise) it.gc.token = false;
            it.rootCounter().setOverStart(false);
        };
        if (outer) it.rootCounter().clearRefused();
        // `info cmdcount` of an interpreter that no parent entered counts
        // from the limit that the embedder set before this call, as
        // `child.enter` does for a child.
        const own = outer and it.active == 0;
        if (own) it.cmd_base = it.cmd_saved +| (it.compute_limit + it.lim_hold);
        defer if (own) {
            it.cmd_saved = it.cmd_base -| (it.compute_limit + it.lim_hold);
        };
        var r = it.evalTopInner(body);
        // A refused request becomes the error of the memory limit, also
        // when a command did not pass the allocation error on.
        if (it.counter.refused) {
            r = it.memError();
            if (outer) it.rootCounter().clearRefused();
        }
        return r catch |e| {
            if (e == error.TclError) {
                const c = it.rootCounter();
                c.reporting = true;
                defer c.reporting = false;
                try it.finishError();
            }
            return e;
        };
    }

    /// Prepares the memory limit of a top-level eval. A memory error can
    /// leave live data above the limit, up to the hard cap. When `used`
    /// is above the limit, a collection runs first. When the live data
    /// stays above the limit, the eval runs with the hard cap only, so
    /// the script can free the data. The script `s` is a pin during the
    /// collection, because no other root holds it.
    fn startTop(it: *Interp, keep: usize) Allocator.Error!void {
        var root = it;
        while (root.parent) |p| root = p;
        const c = &root.counter;
        c.setOverStart(false);
        if (c.used <= root.mem_limit) return;
        try it.gc.pins.append(it.heap.backing, keep);
        it.collect();
        it.gc.pins.items.len -= 1;
        c.setOverStart(c.used > root.mem_limit);
    }

    /// The counter of the root interpreter. Only it counts allocations.
    fn rootCounter(it: *Interp) *Counting {
        var root = it;
        while (root.parent) |p| root = p;
        return &root.counter;
    }

    /// The top-level eval of `interp eval`, which passes codes on as with
    /// `Tcl_AllowExceptions` in Tcl. It has its own frame, so the frame
    /// of `evalTopInner` stays as it was.
    noinline fn evalAllowing(it: *Interp, body: TopBody) Error!Value {
        it.allow_exceptions = false;
        return body.run(it) catch |e| switch (e) {
            // A return at the top level gives its code, as with
            // `Tcl_AllowExceptions` in Tcl. The top level takes one
            // level off, and a return with levels left stays a
            // return.
            error.TclReturn => {
                if (it.ret_level > 1) {
                    it.ret_level -= 1;
                    return error.TclReturn;
                }
                switch (it.ret_code) {
                    .ok => return it.result,
                    .@"error" => return error.TclError,
                    .@"break" => return error.TclBreak,
                    .@"continue" => return error.TclContinue,
                    .@"return" => return error.TclReturn,
                    else => {
                        it.err.custom_code = @backingInt(it.ret_code);
                        return error.TclCustom;
                    },
                }
            },
            else => e,
        };
    }

    fn evalTopInner(it: *Interp, body: TopBody) Error!Value {
        if (it.allow_exceptions) return it.evalAllowing(body);
        it.err.exc_cmd = null;
        return body.run(it) catch |e| switch (e) {
            error.TclReturn => {
                // Levels left at the top make the code return, as in
                // TclUpdateReturnInfo (generic/tclBasic.c).
                if (it.ret_level > 1) return it.unexpected("command returned bad code: 2", .{});
                if (it.ret_code == .ok) return it.result;
                if (it.ret_code == .@"error") return error.TclError;
                if (it.ret_code == .@"break" or it.ret_code == .@"continue")
                    return it.unexpected("invoked \"{s}\" outside of a loop", .{@tagName(it.ret_code)});
                return it.unexpected("command returned bad code: {d}", .{@backingInt(it.ret_code)});
            },
            error.TclCustom => it.unexpected("command returned bad code: {d}", .{it.customCode()}),
            error.TclBreak => it.unexpected("invoked \"break\" outside of a loop", .{}),
            error.TclContinue => it.unexpected("invoked \"continue\" outside of a loop", .{}),
            else => e,
        };
    }

    /// The error that the top level makes of a break, a continue, or a
    /// return code. The trace has the command that left it, as
    /// `ProcessUnexpectedResult` and `Tcl_LogCommandInfo` give it in Tcl
    /// (generic/tclBasic.c).
    /// `unexpected` for the code that an `evalBody` of a file left.
    pub fn unexpectedCode(it: *Interp, e: Error) Error {
        return switch (e) {
            error.TclBreak => it.unexpected("invoked \"break\" outside of a loop", .{}),
            error.TclContinue => it.unexpected("invoked \"continue\" outside of a loop", .{}),
            error.TclCustom => it.unexpected("command returned bad code: {d}", .{it.customCode()}),
            else => if (it.ret_level > 1) it.unexpected("command returned bad code: 2", .{}) else if (it.ret_code == .@"break" or it.ret_code == .@"continue")
                it.unexpected("invoked \"{s}\" outside of a loop", .{@tagName(it.ret_code)})
            else
                it.unexpected("command returned bad code: {d}", .{@backingInt(it.ret_code)}),
        };
    }

    /// The error of a break, a continue, or another code that the
    /// target of an alias leaves at level 0, with the error code of
    /// `ProcessUnexpectedResult` (generic/tclBasic.c, core-8-6-16) as
    /// tclsh shows it: TCL UNEXPECTED_RESULT_CODE and the code.
    pub fn unexpectedResult(it: *Interp, e: Error) Error {
        const code: i64 = switch (e) {
            error.TclBreak => 3,
            error.TclContinue => 4,
            error.TclCustom => it.customCode(),
            else => @backingInt(it.ret_code),
        };
        const ec = try std.fmt.allocPrint(it.alloc(), "TCL UNEXPECTED_RESULT_CODE {d}", .{code});
        if (code == 3 or code == 4) return it.failCode(ec, "invoked \"{s}\" outside of a loop", .{if (code == 3) "break" else "continue"});
        return it.failCode(ec, "command returned bad code: {d}", .{code});
    }

    fn unexpected(it: *Interp, comptime fmt: []const u8, args: anytype) Error {
        const err = it.fail(fmt, args);
        if (it.err.exc_cmd) |c| {
            it.err.exc_cmd = null;
            it.err.proc_line = c.line;
            it.err.log_cmd = c;
            it.addErrorInfo(@constCast(c)) catch {};
        }
        return err;
    }

    pub fn compile(it: *Interp, text: []const u8) Error!*Script {
        var p: Parser = .{ .a = it.alloc(), .tmp = it.heap.eagerAllocator(), .src = text, .join_halves = it.tcl == .v8_6, .tcl9 = it.tcl != .v8_6 };
        defer p.deinit();
        return p.parseScript(false) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.TclError => return it.syntaxScript(&p),
        };
    }

    /// The script of a text with a syntax error, as Tcl compiles it: the
    /// commands before the error run, then a command fails with the
    /// message of the parser. That command has the text from the start
    /// of the bad command to the delimiter of the error, so the trace
    /// shows it with the line of an evaluation, such as `("eval" body
    /// line 2)`.
    fn syntaxScript(it: *Interp, p: *Parser) Error!*Script {
        const a = it.alloc();
        const name = it.syntax_cmd orelse blk: {
            const v = try it.commandValue("syntax error", syntaxError, null);
            it.syntax_cmd = v;
            break :blk v;
        };
        const one = try it.listScript(try value.newList(a, &.{ name, .{ .str = p.message } }));
        const end = @min(p.term + 1, p.src.len);
        var bad = one.cmds[0];
        bad.text = p.src[@min(p.cmd_start, end)..end];
        bad.line = p.cmd_line;
        const all = try a.alloc(Cmd, p.partial.len + 1);
        @memcpy(all[0..p.partial.len], p.partial);
        all[p.partial.len] = bad;
        const sc = try a.create(Script);
        sc.* = .{ .cmds = all };
        return sc;
    }

    fn syntaxError(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
        return it.fail("{s}", .{try it.str(argv[1])});
    }

    /// A command value: a string whose text is `text` and that names the
    /// native command `c` with no name in a namespace (ztcl#2395). A
    /// script of the string, or a list whose first item is the string,
    /// runs `c` with no lookup: `findCommand` gives `c` for this string
    /// alone, by its address and length. Another string with the same
    /// text is a plain script. `info commands` does not list `c`, and
    /// the collector keeps `c` while the string lives. `argv[0]` of a
    /// call is the string.
    pub fn commandValue(it: *Interp, text: []const u8, f: NativeFn, ctx: ?*anyopaque) Error!Value {
        // A block of its own, so that no other string has its address.
        const own = try it.alloc().alloc(u8, @max(text.len, 1));
        @memcpy(own[0..text.len], text);
        const s = own[0..text.len];
        const c = try it.alloc().create(Command);
        c.* = .{ .name = s, .impl = .{ .native = f }, .ctx = ctx };
        try it.cmd_values.put(it.heap.backing, .{ .ptr = @intFromPtr(s.ptr), .len = s.len }, c);
        return .{ .str = s };
    }

    /// The command of a command value, or null for another value.
    pub fn commandOfValue(it: *Interp, v: Value) ?*Command {
        if (v != .str or it.cmd_values.count() == 0) return null;
        return it.cmd_values.get(.{ .ptr = @intFromPtr(v.str.ptr), .len = v.str.len });
    }

    /// The script of a command value: one command with the expanded
    /// word `{*}[list TEXT]`, so the name word is the string itself and
    /// not a parse of its text.
    fn commandScript(it: *Interp, text: []const u8) Error!*Script {
        return it.listScript(try value.newList(it.alloc(), &.{.{ .str = text }}));
    }

    /// A script of one command with the expanded word `{*}$list`: the
    /// words of the command are the items of `list`, with no parse of
    /// their text. A command value in the first item keeps its command.
    pub fn listScript(it: *Interp, words: Value) Error!*Script {
        const sc = try it.compile("{*}x");
        const w: *Word = @constCast(&sc.cmds[0].words[0]);
        w.kind = .{ .lit = words };
        return sc;
    }

    /// True when `v` is a command value or a list whose first item is
    /// one: its text alone does not give its command.
    pub fn holdsCommandValue(it: *Interp, v: Value) bool {
        if (it.cmd_values.count() == 0) return false;
        if (v == .list) {
            const items = v.list.items();
            return items.len != 0 and it.commandOfValue(items[0]) != null;
        }
        return it.commandOfValue(v) != null;
    }

    /// The script of a value that `holdsCommandValue`.
    pub fn heldScript(it: *Interp, v: Value) Error!*Script {
        if (v == .list) return it.listScript(v);
        return it.scriptOfValue(v, null);
    }

    /// The compiled script of argument `i` of a command. A literal word
    /// keeps its script in the cache slot of the command.
    /// The call site and the index of the word `argv[k]` of a command of
    /// a built-in ensemble map, when the word is the same text as that
    /// word of the call.
    fn subSite(it: *Interp, argv: []const Value, k: usize) ?struct { *Cmd, usize } {
        const s = it.sub_site orelse return null;
        if (k < s.shift or argv[k] != .str) return null;
        const at = k - s.shift;
        if (at >= s.cmd.words.len or s.cmd.words[at].kind != .lit or s.cmd.words[at].kind.lit != .str) return null;
        const t = s.cmd.words[at].kind.lit.str;
        if (t.ptr != argv[k].str.ptr or t.len != argv[k].str.len) return null;
        it.sub_site = null;
        return .{ s.cmd, at };
    }

    pub fn scriptOf(it: *Interp, argv: []const Value, i_given: usize, cmd: ?*Cmd) Error!*Script {
        const c, const i = if (cmd) |c| .{ c, i_given } else if (it.subSite(argv, i_given)) |p| p else return it.scriptOfValue(argv[i_given], null);
        const slot = slotOf(c, i) orelse {
            // A word from `{*}` of a braced literal word is a part of it.
            // Its script is a parse of that text with no copy, so the
            // commands have their place in the word (`infoframe.zig`).
            if (c.has_expand and argv[i_given] == .str and inBracedExpand(c, argv[i_given].str)) {
                const text = argv[i_given].str;
                const key = it.textKey(text);
                const s = it.caches.script.get(key) orelse put: {
                    const sc = try it.compile(text);
                    try it.caches.script.put(it.heap.backing, key, sc);
                    break :put sc;
                };
                it.next_site = c;
                it.next_within = text;
                s.part_of = c;
                return s;
            }
            const s = try it.scriptOfValue(argv[i_given], null);
            it.next_site = c;
            return s;
        };
        const s = try it.scriptOfValue(argv[i_given], slot);
        s.own(c, i);
        return s;
    }

    /// True when `text` is in a literal word of `c` with `{*}` whose text
    /// is in the text of `c`: a braced word.
    fn inBracedExpand(c: *const Cmd, text: []const u8) bool {
        const at = @intFromPtr(text.ptr);
        const lo = @intFromPtr(c.text.ptr);
        for (c.words) |w| {
            if (!w.expand or w.kind != .lit or w.kind.lit != .str) continue;
            const t = w.kind.lit.str;
            const tl = @intFromPtr(t.ptr);
            if (tl < lo or tl + t.len > lo + c.text.len) continue;
            if (at >= tl and at + text.len <= tl + t.len) return true;
        }
        return false;
    }

    /// The script of the literal word `k` of `c`.
    fn slotScript(it: *Interp, c: *Cmd, k: usize) Error!*Script {
        const s = try it.scriptOfValue(c.words[k].kind.lit, &c.cache[k]);
        s.own(c, k);
        return s;
    }

    fn slotOf(c: *Cmd, i: usize) ?*Cache {
        if (c.has_expand or i >= c.words.len or c.words[i].kind != .lit) return null;
        return &c.cache[i];
    }

    pub fn scriptOfValue(it: *Interp, v: Value, slot: ?*Cache) Error!*Script {
        if (slot) |s| if (s.getScript()) |sc| return sc;
        const text = try it.str(v);
        const key = it.textKey(text);
        if (slot == null and v == .str) {
            if (it.caches.script.get(key)) |sc| return sc;
            if (it.cmd_values.count() != 0 and it.cmd_values.contains(.{ .ptr = key.ptr, .len = text.len })) {
                const sc = try it.commandScript(v.str);
                try it.caches.script.put(it.heap.backing, key, sc);
                return sc;
            }
        }
        const sc = if (slot == null) try it.scriptOfText(text) else try it.compile(text);
        if (slot) |s| {
            s.setScript(sc);
        } else if (v == .str) {
            // Strings live in the arena and do not change, so the address
            // and the length name the text.
            try it.caches.script.put(it.heap.backing, key, sc);
        }
        return sc;
    }

    /// The script of the text of `v`, parsed from that text: its
    /// commands point into the text, so `info frame` finds their lines
    /// in the script around it (#2413). The address names the script.
    pub fn scriptAt(it: *Interp, v: Value) Error!*Script {
        if (v != .str) return it.scriptOfValue(v, null);
        const key = it.textKey(v.str);
        if (it.caches.script.get(key)) |sc| if (sc.text.ptr == v.str.ptr) return sc;
        const sc = try it.compile(v.str);
        try it.caches.script.put(it.heap.backing, key, sc);
        return sc;
    }

    /// The compiled script of `text`. A text that ran before at another
    /// address gets the same script from the text cache, so its sub-scripts
    /// and their bytecode are used again. A script keeps no state of one
    /// run: each command site checks the epoch and the namespace before
    /// it uses its looked-up command. The clock of the cache uses only the
    /// order of the calls, so the result does not depend on a collection.
    pub fn scriptOfText(it: *Interp, text: []const u8) Error!*Script {
        if (text.len > text_cache_max) return it.compile(text);
        const h = std.hash.Wyhash.hash(0, text);
        for (&it.caches.text) |*e| {
            const sc = e.script orelse continue;
            if (e.hash == h and std.mem.eql(u8, e.text, text)) {
                e.used = true;
                return sc;
            }
        }
        const copy = try it.alloc().dupe(u8, text);
        const sc = try it.compile(copy);
        var e = it.textCacheEvict();
        while (it.caches.text_used + copy.len > text_cache_bytes) e = it.textCacheEvict();
        e.* = .{ .hash = h, .text = copy, .script = sc };
        it.caches.text_used += copy.len;
        return sc;
    }

    /// Empties the next entry of the clock that has no hit since the hand
    /// went past it, and gives that entry.
    fn textCacheEvict(it: *Interp) *TextCacheEntry {
        while (true) {
            const e = &it.caches.text[it.caches.text_hand];
            it.caches.text_hand = (it.caches.text_hand + 1) % text_cache_size;
            if (e.used) {
                e.used = false;
                continue;
            }
            it.caches.text_used -= e.text.len;
            e.* = .{};
            return e;
        }
    }

    /// The compiled expression of argument `i` of a command.
    pub fn exprOf(it: *Interp, argv: []const Value, i: usize, cmd: ?*Cmd) Error!*expr.Node {
        const slot = if (cmd) |c| slotOf(c, i) else null;
        if (slot) |s| if (s.getExpr()) |n| return n;
        const v = argv[i];
        const text = try it.str(v);
        const key = it.textKey(text);
        if (slot == null and v == .str) {
            if (it.caches.expr.get(key)) |n| return n;
        }
        const n = expr.compile(it, text) catch |e| {
            // As in Tcl, the errorInfo of a syntax error starts with the
            // message and the expression. The check of the arguments of a
            // math function is not a syntax error in Tcl.
            if (e == error.TclError and !it.err.active and std.mem.indexOf(u8, try it.str(it.result), "\nin expression \"") != null) {
                it.err.active = true;
                it.err.info = .empty;
                try it.err.info.appendSlice(it.alloc(), try it.str(it.result));
                try it.err.info.appendSlice(it.alloc(), try expr.parseInfo(it, text));
            }
            return e;
        };
        if (slot) |s| {
            s.setExpr(n);
        } else if (v == .str) {
            try it.caches.expr.put(it.heap.backing, key, n);
        }
        return n;
    }

    /// Fails when the nested scripts use too much native stack. The
    /// stack grows down. The outermost script sets the base.
    pub inline fn checkNative(it: *Interp) Error!void {
        const here = @frameAddress();
        if (it.nest == 0 and it.gc.scope == 0) it.native_base = here;
        if (it.native_base -| here > it.max_native) {
            return it.fail("too many nested evaluations (infinite loop?)", .{});
        }
    }

    pub fn evalScript(it: *Interp, s: *Script) Error!Value {
        return it.evalScriptAs(s, false);
    }

    /// `evalScript` for a caller that drops the result, such as the body
    /// of a loop. The bytecode of the script then drops the result of its
    /// last command too (`vm.compileDropped`). The result is not the
    /// result of the script.
    pub fn evalDropped(it: *Interp, s: *Script) Error!void {
        _ = try it.evalScriptAs(s, true);
    }

    fn evalScriptAs(it: *Interp, s: *Script, drop: bool) Error!Value {
        const host = it.nest == 0 and it.heap.scopes == 0;
        if (host) it.heap.scopes = 1;
        defer if (host) {
            it.heap.scopes = 0;
            it.cancel_unwinding = false;
        };
        try it.checkNative();
        const counted = infoframe.countsLevel(it, s);
        const cn = it.cnest;
        const cl = it.cn_lev;
        if (counted) {
            it.lev += 1;
        } else if (s.origin == .slot) {
            try it.enterCompiled();
        }
        defer {
            if (counted) it.lev -= 1;
            it.cnest = cn;
            it.cn_lev = cl;
        }
        var lv: Level = undefined;
        infoframe.enter(it, &lv, s);
        defer it.levels = lv.next;
        if (s.code) |bc| {
            if (!drop) return vm.run(it, bc);
            // The dropped code goes with `s.code`, so a change that
            // compiles the script again also compiles it again.
            if (bc.dropped == null) bc.dropped = try vm.compileDropped(it, s);
            return vm.run(it, bc.dropped.?);
        }
        // A body of the top level of the program of the debugger compiles
        // at its first run, so its lines get `probe` instructions.
        if (@import("probe.zig").enabled and s.runs == 0 and it.traces.probes != null and @import("probe.zig").topBase(it, s) != null) s.runs = 1;
        // A script that runs one time stays on the general path, but for
        // a loop at its top: a loop of the top level of a program runs
        // once and does each pass on the general path (#629).
        // The debugger stops in such a loop on the general path.
        if (s.runs == 0 and !(@import("probe.zig").enabled and it.traces.probes != null) and hasTopLoop(s)) s.runs = 1;
        if (s.runs > 0) {
            s.code = try vm.compileNamed(it, s);
            if (drop) {
                s.code.?.dropped = try vm.compileDropped(it, s);
                return vm.run(it, s.code.?.dropped.?);
            }
            return vm.run(it, s.code.?);
        }
        s.runs = 1;
        // Each script in a script is one level: `eval`, a loop body, a
        // command substitution. The limit keeps the native stack safe.
        if (it.nest >= it.max_nest) return it.fail("too many nested evaluations (infinite loop?)", .{});
        it.nest += 1;
        defer it.nest -= 1;
        var res: Value = Value.empty;
        const probe = @import("probe.zig");
        const top = if (probe.enabled) (if (it.traces.probes) |st| st.top == s else false) else false;
        for (s.cmds) |*c| {
            if (probe.enabled and top) probe.fireTop(it, c);
            res = try it.evalCmd(c);
        }
        return res;
    }

    pub const StackMark = struct { chunk: usize, top: usize };

    pub fn stackMark(it: *Interp) StackMark {
        return .{ .chunk = it.chunk, .top = it.top };
    }

    pub fn stackRelease(it: *Interp, m: StackMark) void {
        it.chunk = m.chunk;
        it.top = m.top;
    }

    pub inline fn stackAllocPub(it: *Interp, n: usize) Allocator.Error![]Value {
        return it.stackAlloc(n);
    }

    inline fn stackAlloc(it: *Interp, n: usize) Allocator.Error![]Value {
        if (it.chunks.items.len != 0) {
            const c = it.chunks.items[it.chunk];
            if (it.top + n <= c.len) {
                const out = c[it.top .. it.top + n];
                it.top += n;
                return out;
            }
        }
        return it.stackGrow(n);
    }

    fn stackGrow(it: *Interp, n: usize) Allocator.Error![]Value {
        if (it.chunks.items.len == 0 or it.top + n > it.chunks.items[it.chunk].len) {
            if (it.chunks.items.len != 0) it.chunk += 1;
            if (it.chunk >= it.chunks.items.len) {
                const c = try it.alloc().alloc(Value, @max(it.word_chunk, n));
                Heap.markValues(it.alloc(), @intFromPtr(c.ptr), false);
                try it.chunks.append(it.alloc(), c);
                it.word_chunk = @min(it.word_chunk * 2, @max(it.word_chunk, chunk_size));
            } else if (it.chunks.items[it.chunk].len < n) {
                const c = try it.alloc().alloc(Value, n);
                Heap.markValues(it.alloc(), @intFromPtr(c.ptr), false);
                it.chunks.items[it.chunk] = c;
            }
            it.top = 0;
        }
        const out = it.chunks.items[it.chunk][it.top .. it.top + n];
        it.top += n;
        return out;
    }

    pub fn evalCmd(it: *Interp, c: *Cmd) Error!Value {
        if (it.nest == 0) return it.hostCmd(c);
        const from_exec = gc.precise and it.gc.from_exec;
        if (gc.precise) it.gc.from_exec = false;
        if (it.compute_limit == 0) try it.limitOut();
        it.compute_limit -= 1;
        try it.checkMem();
        if (c.fast != .none and c.epoch == it.epoch and it.sameNs(c.ns)) {
            if (comptime check_caches) it.checkFast(c);
            if (it.evalFast(c) catch |e| return it.noteLine(c, e)) |v| return v;
        }
        const mark_chunk = it.chunk;
        const mark_top = it.top;
        defer {
            it.chunk = mark_chunk;
            it.top = mark_top;
        }
        var argv: []Value = undefined;
        if (!c.has_expand) {
            argv = try it.stackAlloc(c.words.len);
            // The words before `i` are on the word stack, a root.
            for (c.words, 0..) |*w, i| {
                argv[i] = (if (from_exec) it.evalWordClean(w) else it.evalWord(w)) catch |e| return it.noteLine(c, e);
            }
        } else {
            var tmp: std.ArrayList(Value) = .empty;
            for (c.words, 0..) |*w, k| {
                const v = it.evalWord(w) catch |e| return it.noteLine(c, e);
                if (w.expand) {
                    // The items of a literal word keep their place in its text
                    // (`inBracedExpand`), so no parse cache copies them. The
                    // command keeps them for its next run.
                    const slot: ?*Cache = if (k < c.words.len) &c.cache[k] else null;
                    try tmp.appendSlice(it.alloc(), try it.expandItems(w, v, slot));
                } else try tmp.append(it.alloc(), v);
            }
            if (tmp.items.len == 0) return Value.empty;
            argv = tmp.items;
        }
        const command = it.resolve(c, argv) catch |e| return it.noteLine(c, e);
        if (from_exec) it.markDirect(command, argv.ptr);
        defer if (from_exec) it.clearDirect();
        return it.call(command, argv, c) catch |e| it.noteLine(c, e);
    }

    noinline fn expandItems(it: *Interp, w: *const Word, v: Value, slot: ?*Cache) Error![]const Value {
        // A command value is one word: its text is no list of words
        // (ztcl#2398).
        if (v == .str and it.commandOfValue(v) != null) {
            const one = try it.alloc().alloc(Value, 1);
            one[0] = v;
            return one;
        }
        if (w.kind == .lit and v == .str) {
            if (slot) |sl| if (sl.getItems()) |items| return items;
            const items = try it.parseList(v);
            if (slot) |sl| try sl.setItems(it.alloc(), items);
            return items;
        }
        return it.list(v);
    }

    /// The namespace mark of a site for any namespace and for each
    /// namespace of an object (`siteNs`). No namespace name has these
    /// addresses.
    pub const any_ns: [*]const u8 = @ptrCast(&any_ns_mark);
    pub const obj_ns: [*]const u8 = @ptrCast(&obj_ns_mark);

    /// The namespace mark that a site keeps with the command of `name`,
    /// found in the current namespace (ztcl#2469). The command of a site
    /// is valid for the same epoch and a namespace where the lookup gives
    /// the same command:
    /// - A name with a leading "::" gives the same command in each
    ///   namespace (`commandKey`): `any_ns`.
    /// - In a namespace `oo::Obj<digits>`, a name other than `my` and
    ///   `myclass` gives the same command in each such namespace while
    ///   no such namespace has another command (`obj_ns_cmds` is 0), and
    ///   each has the path of `newObject` (`obj_ns_odd` is false). The
    ///   lookup tries Q::N, a miss in each such Q, then the same path
    ///   and the global N. A key of that form that is not `my` or
    ///   `myclass` of a fresh namespace changes the epoch
    ///   (`addCommand`), and so does a set of `obj_ns_odd`: `obj_ns`.
    /// - Else the address of the name of the current namespace.
    pub fn siteNs(it: *Interp, name: []const u8) [*]const u8 {
        if (name.len >= 2 and name[0] == ':' and name[1] == ':') return any_ns;
        if (it.commands.obj_ns_cmds == 0 and !it.obj_ns_odd and Commands.isObjNs(it.ns) and
            !std.mem.eql(u8, name, "my") and !std.mem.eql(u8, name, "myclass")) return obj_ns;
        return it.ns.ptr;
    }

    /// True when a site with the namespace mark `ns` is valid in the
    /// current namespace (`siteNs`).
    pub inline fn sameNs(it: *const Interp, ns: [*]const u8) bool {
        if (ns == it.ns.ptr) return true;
        return ns == any_ns or (ns == obj_ns and Commands.isObjNs(it.ns));
    }

    /// The command of a site. A literal name stays in the site for the
    /// same epoch and namespace.
    pub fn resolve(it: *Interp, c: *Cmd, argv: []const Value) Error!*Command {
        if (c.resolved != null and c.epoch == it.epoch and it.sameNs(c.ns)) {
            if (comptime check_caches) it.checkSite(c.resolved.?, argv[0], "the command of a site");
            return c.resolved.?;
        }
        if (argv[0] == .str and c.dyn_epoch == it.epoch and it.sameNs(c.dyn_ns) and
            c.dynIs(argv[0].str))
        {
            if (c.dyn) |d| {
                if (comptime check_caches) it.checkSite(d, argv[0], "the command of a dynamic name");
                return d;
            }
        }
        const name = try it.str(argv[0]);
        if (argv[0] == .str and !c.has_expand and c.words[0].kind != .lit and it.traces.hooks.items.len == 0) {
            const e = &it.dyn_names[(@intFromPtr(name.ptr) >> 4) % dyn_names_len];
            if (e.cmd != null and e.epoch == it.epoch and e.name.ptr == name.ptr and e.name.len == name.len and it.sameNs(e.ns)) {
                if (comptime check_caches) it.checkSite(e.cmd.?, argv[0], "the command of a recent dynamic name");
                c.dyn = e.cmd;
                c.setDyn(name);
                c.dyn_epoch = it.epoch;
                c.dyn_ns = e.ns;
                return e.cmd.?;
            }
        }
        const command = it.findCommand(name) orelse return &it.missing;
        if (it.traces.hooks.items.len != 0) return &it.traces.hooked;
        if (c.words[0].kind == .lit and !c.has_expand) {
            c.resolved = command;
            c.epoch = it.epoch;
            c.ns = it.siteNs(name);
            c.fast = if (it.no_inline) .none else cmds.classify(command, c);
        } else if (argv[0] == .str and !c.has_expand) {
            c.dyn = command;
            c.setDyn(argv[0].str);
            c.dyn_epoch = it.epoch;
            c.dyn_ns = it.siteNs(name);
            it.dyn_names[(@intFromPtr(name.ptr) >> 4) % dyn_names_len] = .{ .name = name, .epoch = it.epoch, .ns = c.dyn_ns, .cmd = command };
        }
        return command;
    }

    /// The command that `resolve` gave for the name `argv[0]` at site
    /// `c`, or null when the site has no valid entry for that exact name
    /// word. A native command uses it to find its own `Command`.
    /// The command that runs with the words ARGV: the hidden command of
    /// `interp invokehidden`, else the command of the name `argv[0]`.
    pub fn selfCommand(it: *Interp, argv: []const Value) Error!?*Command {
        if (it.hidden_call) |h| if (h.argv == argv.ptr) return h.cmd;
        return it.findCommand(try it.str(argv[0]));
    }

    pub fn siteCommand(it: *Interp, c: ?*Cmd, argv: []const Value) ?*Command {
        const s = c orelse return null;
        if (argv.len == 0 or argv[0] != .str) return null;
        const name = argv[0].str;
        if (s.resolved != null and s.epoch == it.epoch and it.sameNs(s.ns) and s.words.len > 0 and
            s.words[0].kind == .lit and s.words[0].kind.lit == .str and !s.has_expand)
        {
            const lit = s.words[0].kind.lit.str;
            if (lit.ptr == name.ptr and lit.len == name.len) {
                if (comptime check_caches) it.checkSite(s.resolved.?, argv[0], "siteCommand");
                return s.resolved.?;
            }
        }
        if (s.dyn != null and s.dyn_epoch == it.epoch and it.sameNs(s.dyn_ns) and
            s.dynIs(name))
        {
            if (comptime check_caches) it.checkSite(s.dyn.?, argv[0], "siteCommand of a dynamic name");
            return s.dyn.?;
        }
        return null;
    }

    /// The command that `resolve` finds for `name` with no cache.
    fn freshCommand(it: *Interp, name: []const u8) *Command {
        const command = it.findCommand(name) orelse return &it.missing;
        if (it.traces.hooks.items.len != 0) return &it.hooked;
        return command;
    }

    /// `-Dcheck-caches`: stops when a cached command differs from a
    /// fresh lookup of its name.
    pub fn checkSite(it: *Interp, cached: *Command, word: Value, what: []const u8) void {
        if (comptime !check_caches) return;
        const name = it.str(word) catch return;
        const fresh = it.freshCommand(name);
        if (fresh != cached) std.debug.panic("check-caches: {s}: the cache gives the command \"{s}\" for \"{s}\", a fresh lookup gives \"{s}\"", .{ what, cached.name, name, fresh.name });
    }

    /// `-Dcheck-caches`: the direct form of a site needs the command of a
    /// fresh lookup, and the form that `cmds.classify` gives for it now.
    fn checkFast(it: *Interp, c: *Cmd) void {
        if (comptime !check_caches) return;
        const cached = c.resolved orelse std.debug.panic("check-caches: a direct form with no command", .{});
        if (c.words.len == 0 or c.words[0].kind != .lit) return;
        it.checkSite(cached, c.words[0].kind.lit, "the command of a direct form");
        const fresh: @TypeOf(c.fast) = cmds.classify(cached, c);
        if (fresh != c.fast) std.debug.panic("check-caches: the direct form of \"{s}\" is {s}, a fresh classify gives {s}", .{ cached.name, @tagName(c.fast), @tagName(fresh) });
    }

    /// Runs a command in its direct form. Returns null when the case
    /// needs the general path (an array, a link to an array, a cache
    /// slot that is still empty).
    fn evalFast(it: *Interp, c: *Cmd) Error!?Value {
        switch (c.fast) {
            .none => return null,
            .set => {
                const v = try it.evalWord(&c.words[2]);
                const cell = try it.cellOf(c.words[1].kind.lit.str, &c.hint);
                if (cell.v == .val) {
                    cell.v.val = v;
                    return v;
                }
                if (!cell.plainStore()) {
                    @branchHint(.cold);
                    // A write trace can change the result (ztcl#2483).
                    return try it.setVarResult(c.words[1].kind.lit.str, v);
                }
                cell.v = .{ .val = v };
                return v;
            },
            .incr => {
                const cell = try it.cellOf(c.words[1].kind.lit.str, &c.hint);
                switch (cell.v) {
                    .val => |v| {
                        if (v != .int) return null;
                        const sum = @addWithOverflow(v.int, c.by);
                        if (sum[1] != 0) return null;
                        const out: Value = .{ .int = sum[0] };
                        cell.v = .{ .val = out };
                        return out;
                    },
                    else => return null,
                }
            },
            .expr => {
                const n = c.cache[1].getExpr() orelse return null;
                const v = try expr.eval(it, n);
                return try expr.numberForm(it, v);
            },
            .if_then, .if_else => {
                const n = c.cache[1].getExpr() orelse return null;
                if (try expr.truthy(it, try expr.eval(it, n))) {
                    return try it.evalScript(try it.slotScript(c, 2));
                }
                if (c.fast == .if_then) return Value.empty;
                return try it.evalScript(try it.slotScript(c, 4));
            },
        }
    }

    /// The cell of a plain local name, made when it is not there. The
    /// hint is the slot of the name at the last call.
    pub fn cellOf(it: *Interp, name: []const u8, hint: *u32) Allocator.Error!*Var {
        if (it.slotCell(name, hint)) |c| return c;
        hint.* = @intCast(it.frame.vars.items.len);
        return (try it.findVar(it.frame, name, true)).?;
    }

    /// True when `a` and `b` have the same bytes. The same slice gives
    /// true with no loop. The executor of vm.zig uses it too.
    pub inline fn sameName(a: []const u8, b: []const u8) bool {
        if (a.len != b.len) return false;
        if (a.ptr == b.ptr) return true;
        for (a, b) |x, y| if (x != y) return false;
        return true;
    }

    /// The cell of a name in the current frame, or null. Tries the slot
    /// of the hint first, then searches and updates the hint.
    pub inline fn slotCell(it: *Interp, name: []const u8, hint: *u32) ?*Var {
        const vars = it.frame.vars.items;
        const h = hint.*;
        var cell: *Var = undefined;
        if (h < vars.len and sameName(vars[h].name, name)) {
            cell = vars[h].cell;
        } else {
            const i = it.frame.find(it.alloc(), name) orelse return it.lazyFind(name, hint, false);
            hint.* = @intCast(i);
            cell = vars[i].cell;
        }
        return cell.settle();
    }

    /// A miss of `slotCell` or `slotTarget`: links the declared variables
    /// that wait in the frame (`oo.flushLazy`), and looks again.
    noinline fn lazyFind(it: *Interp, name: []const u8, hint: *u32, keep: bool) ?*Var {
        if (it.lazy_links == 0 or !it.lazyWaits(it.frame, name)) return null;
        it.flushLazyOf(it.frame) catch return null;
        const i = it.frame.find(it.alloc(), name) orelse return null;
        hint.* = @intCast(i);
        const cell = it.frame.vars.items[i].cell;
        return if (keep) cell.target() else cell.settle();
    }

    /// True when `name` is a declared variable that waits in the frame
    /// `f`: a miss of any other name finds nothing after the links.
    fn lazyWaits(it: *Interp, f: *Frame, name: []const u8) bool {
        if (comptime features.on("oo")) return @import("oo.zig").lazyHas(it, f, name);
        return false;
    }

    /// Links the declared variables of a method that wait in the frame
    /// `f` (`oo.flushLazy`).
    pub fn flushLazyOf(it: *Interp, f: *Frame) Error!void {
        if (comptime features.on("oo")) if (it.lazy_links != 0) try @import("oo.zig").flushLazy(it, f);
    }

    /// `slotCell` with no settle: an owned list stays owned, for a peek
    /// that does not keep the value (`vm.opLoad` with `x` 1).
    pub fn slotTarget(it: *Interp, name: []const u8, hint: *u32) ?*Var {
        const vars = it.frame.vars.items;
        const h = hint.*;
        if (h < vars.len and sameName(vars[h].name, name)) return vars[h].cell.target();
        const i = it.frame.find(it.alloc(), name) orelse return it.lazyFind(name, hint, true);
        hint.* = @intCast(i);
        return vars[i].cell.target();
    }

    /// The command of a name. A leading "::" is allowed.
    pub fn findCommand(it: *Interp, name: []const u8) ?*Command {
        if (it.cmd_values.count() != 0) {
            if (it.cmd_values.get(.{ .ptr = @intFromPtr(name.ptr), .len = name.len })) |c| return c;
        }
        // The places of `commandKey`, with one lookup of the table for
        // each place in place of a lookup of the key and then of the
        // command (ztcl#2469). A miss takes the full path, which also
        // makes the built-in ensembles.
        if (std.mem.indexOf(u8, name, ":::") == null) {
            if (name.len >= 2 and name[0] == ':' and name[1] == ':') {
                if (it.commands.get(name)) |c| {
                    if (it.ns_dying.items.len == 0 or !inDying(it, std.mem.trimStart(u8, name, ":"))) return c;
                    return null;
                }
            } else {
                if (it.ns.len > 0) {
                    var buf: [256]u8 = undefined;
                    if (std.fmt.bufPrint(&buf, "{s}::{s}", .{ it.ns, name })) |full| {
                        if (it.commands.get(full)) |c| return c;
                    } else |_| {}
                }
                if (it.ns_path_count != 0) {
                    if (it.nsPath(it.ns)) |path| {
                        var buf: [256]u8 = undefined;
                        for (path) |space| {
                            const full = if (space.len == 0) name else std.fmt.bufPrint(&buf, "{s}::{s}", .{ space, name }) catch continue;
                            if (it.commands.get(full)) |c| return c;
                        }
                    }
                }
                if (it.commands.get(name)) |c| return c;
            }
        }
        const key = it.commandKey(name) orelse return null;
        return it.commands.get(key);
    }

    /// True when the command key `k` is in a namespace of `ns_dying`.
    fn inDying(it: *const Interp, k: []const u8) bool {
        for (it.ns_dying.items) |d| {
            if (k.len > d.len + 2 and std.mem.startsWith(u8, k, d) and std.mem.startsWith(u8, k[d.len..], "::")) return true;
        }
        return false;
    }

    /// The key of a command name in the table: the name in the current
    /// namespace, or else the name in the global namespace.
    pub fn commandKey(it: *Interp, name: []const u8) ?[]const u8 {
        // A run of more than two colons is one separator, as in Tcl:
        // `a:::b` is `a::b`.
        if (std.mem.indexOf(u8, name, ":::") != null) {
            var buf: [256]u8 = undefined;
            var n: usize = 0;
            var i: usize = 0;
            while (i < name.len) {
                if (n >= buf.len) return null;
                if (i + 1 < name.len and name[i] == ':' and name[i + 1] == ':') {
                    while (i < name.len and name[i] == ':') i += 1;
                    if (n + 2 > buf.len) return null;
                    buf[n] = ':';
                    buf[n + 1] = ':';
                    n += 2;
                    continue;
                }
                buf[n] = name[i];
                n += 1;
                i += 1;
            }
            return it.commandKey(buf[0..n]);
        }
        if (name.len >= 2 and name[0] == ':' and name[1] == ':') {
            const full = std.mem.trimStart(u8, name, ":");
            if (it.commands.getKey(full)) |k| {
                // The full name of a command of a namespace that a
                // script deleted while it ran finds nothing, as in Tcl:
                // the namespace is gone from its parent.
                if (it.ns_dying.items.len != 0 and inDying(it, k)) return null;
                return k;
            }
            return it.builtinTarget(name);
        }
        if (it.ns.len > 0) {
            var buf: [256]u8 = undefined;
            if (std.fmt.bufPrint(&buf, "{s}::{s}", .{ it.ns, name })) |full| {
                if (it.commands.getKey(full)) |k| return k;
            } else |_| {}
        }
        if (it.ns_path_count != 0) {
            if (it.nsPath(it.ns)) |path| {
                var buf: [256]u8 = undefined;
                for (path) |space| {
                    const full = if (space.len == 0) name else std.fmt.bufPrint(&buf, "{s}::{s}", .{ space, name }) catch continue;
                    if (it.commands.getKey(full)) |k| return k;
                }
            }
        }
        if (it.commands.getKey(name)) |k| return k;
        return it.builtinTarget(name);
    }

    /// Makes `space` the current namespace. The result of the guard of
    /// the inline forms (`vm.recheck`) depends on the namespace while a
    /// namespace has a command with an inlined name, so a change of the
    /// namespace then clears that result.
    pub inline fn setNs(it: *Interp, space: []const u8) void {
        if ((it.commands.shadows != 0 or !it.commands.counted) and (space.ptr != it.ns.ptr or space.len != it.ns.len)) it.nsMoved();
        it.ns = space;
        if (it.ns_dying.items.len != 0) @import("ns.zig").leftDying(it, space);
    }

    /// Clears the result of the guard for the namespace. The next guard
    /// checks the current namespace again.
    pub fn nsMoved(it: *Interp) void {
        it.safe_epoch = it.epoch -% 1;
        it.ns_unsafe_epoch = it.epoch -% 1;
    }

    /// The commands of the maps of the built-in ensembles, such as
    /// ::tcl::dict::get, come at the first miss of such a name
    /// (`builtinens.zig`).
    fn builtinTarget(it: *Interp, name: []const u8) ?[]const u8 {
        if (it.ens_made or !builtinens.wanted(it, name)) return null;
        builtinens.make(it) catch return null;
        return it.commandKey(name);
    }

    /// The one copy of a namespace name. Adds the namespace and its
    /// parents when they are new.
    pub fn internNs(it: *Interp, name: []const u8) Allocator.Error![]const u8 {
        if (name.len == 0) return "";
        if (it.namespaces.getKey(name)) |k| return k;
        // A namespace that a script deleted while it ran stays out of
        // the table: its name is the one of `ns_dying`.
        for (it.ns_dying.items) |d| if (std.mem.eql(u8, d, name)) return d;
        return it.addNs(name);
    }

    /// Makes the namespace `name` again when a script deleted it while
    /// it ran, as a proc of a dying namespace does in Tcl 9.1: the
    /// namespace exists after the script leaves it (basic-15.3,
    /// Tcl bug 24d7f1a695). `leftDying` then keeps it.
    pub fn reviveNs(it: *Interp, name: []const u8) Allocator.Error!void {
        if (name.len == 0 or it.namespaces.contains(name)) return;
        _ = try it.addNs(name);
    }

    fn addNs(it: *Interp, name: []const u8) Allocator.Error![]const u8 {
        const copy = try it.alloc().dupe(u8, name);
        const rec = try it.alloc().create(ns_mod.Namespace);
        rec.* = .{ .name = copy, .parent = &it.global_ns };
        try it.namespaces.put(it.alloc(), copy, rec);
        if (!it.making_obj_ns and !it.obj_ns_odd and Commands.isObjNs(copy)) {
            it.obj_ns_odd = true;
            it.epoch += 1;
        }
        if (std.mem.lastIndexOf(u8, copy, "::")) |i| {
            const parent = try it.internNs(copy[0..i]);
            rec.parent = it.namespaces.get(parent);
            try it.ns_index.childAdded(it, parent);
        }
        return copy;
    }

    /// The record of the namespace `name` (no leading "::", "" for the
    /// global namespace), or null when there is none.
    pub fn nsRecord(it: *Interp, name: []const u8) ?*ns_mod.Namespace {
        if (name.len == 0) return &it.global_ns;
        return it.namespaces.get(name);
    }

    /// The `namespace path` of the namespace `name`, or null.
    pub fn nsPath(it: *Interp, name: []const u8) ?[]const []const u8 {
        if (it.ns_path_count == 0) return null;
        const rec = it.nsRecord(name) orelse return null;
        return rec.searchPath();
    }

    /// Sets the `namespace path` of `rec`.
    pub fn setNsPath(it: *Interp, rec: *ns_mod.Namespace, path: ?[]const []const u8) void {
        const old = rec.searchPath();
        if (old == null and path == null) return;
        if (old == null) it.ns_path_count += 1;
        if (path == null) it.ns_path_count -= 1;
        rec.path = path;
    }

    /// The full name of a new command or variable of the current
    /// namespace, with no leading "::".
    pub fn qualify(it: *Interp, name: []const u8) Allocator.Error![]const u8 {
        if (name.len >= 2 and name[0] == ':' and name[1] == ':') return it.alloc().dupe(u8, std.mem.trimStart(u8, name, ":"));
        if (it.ns.len == 0) return it.alloc().dupe(u8, name);
        return std.mem.concat(it.alloc(), u8, &.{ it.ns, "::", name });
    }

    /// The error of the memory limit in place of an allocation error
    /// after a refused request. Each other error stays.
    pub inline fn limitError(it: *Interp, e: Error) Error {
        if (e == error.OutOfMemory and it.counter.refused) return it.memError();
        return e;
    }

    pub fn noteLine(it: *Interp, c: *Cmd, raw: Error) Error {
        const e = it.limitError(raw);
        if (e != error.TclError) {
            if (e == error.TclBreak or e == error.TclContinue or e == error.TclReturn or e == error.TclCustom) it.err.exc_cmd = c;
            return e;
        }
        if (it.err.line == 0) it.err.line = c.line;
        if (it.err.active and it.err.info.items.len == it.err.logged_len) {
            // A command around the logged one in the same evaluation.
            if (!it.err.line_known and it.err.line_fixed != it.frame) it.err.proc_line = it.outerLine(c);
            it.err.line_known = false;
            it.err.log_cmd = c;
            return e;
        }
        // After `error msg info` in the frame of a caught error, the line
        // stays the line of that error, as in Tcl.
        if ((it.err.skip_info and it.err.caught_frame == it.frame and it.err.caught_nest == it.nest) or it.err.line_fixed == it.frame) {
            it.err.log_cmd = null;
        } else {
            it.err.proc_line = c.line;
            it.err.log_cmd = c;
        }
        // The end of the compute limit leaves no trace: the unwind stays cheap.
        if (it.compute_limit != 0 and !it.overLimit()) it.addErrorInfo(c) catch {};
        return e;
    }

    /// The line in the script of `c` of the last command of the unwind.
    /// A command in a literal body word of `c` has its line in that body.
    fn outerLine(it: *Interp, c: *const Cmd) u32 {
        const inner = it.err.log_cmd orelse return c.line;
        const at = @intFromPtr(inner);
        for (c.caches(), 0..) |slot, k| {
            const sc = slot.getScript() orelse continue;
            if (k >= c.words.len or sc.cmds.len == 0) continue;
            const lo = @intFromPtr(sc.cmds.ptr);
            if (at >= lo and at < lo + sc.cmds.len * @sizeOf(Cmd)) return c.words[k].line + it.err.proc_line -| 1;
        }
        return it.err.proc_line;
    }

    /// Makes the next command of the unwind log a line. Call it where an
    /// error leaves an evaluation that adds no context line.
    pub fn endEvaluation(it: *Interp) void {
        it.err.logged_len = std.math.maxInt(usize);
    }

    /// Adds the context line of an evaluation, such as
    /// `("eval" body line 1)`, for an error that leaves it.
    pub fn addContext(it: *Interp, comptime fmt: []const u8, args: anytype) void {
        if (!it.err.active) return;
        it.err.info.print(it.alloc(), fmt, args) catch {};
        it.endEvaluation();
    }

    /// Starts the trace of a new error with the message and a context
    /// line, such as `(reading increment)`. The command logs next.
    pub fn startContext(it: *Interp, comptime fmt: []const u8, args: anytype) void {
        if (it.err.active) return;
        const a = it.alloc();
        it.err.info = .empty;
        it.err.info.appendSlice(a, it.str(it.result) catch return) catch return;
        it.err.info.print(a, fmt, args) catch return;
        it.err.active = true;
        it.endEvaluation();
    }

    /// Adds one command to the trace of the current error.
    pub fn addErrorInfo(it: *Interp, c: *Cmd) Allocator.Error!void {
        return it.addErrorText(c.text);
    }

    /// Adds the text of one command to the trace of the current error.
    pub fn addErrorText(it: *Interp, text: []const u8) Allocator.Error!void {
        const a = it.alloc();
        defer it.err.logged_len = it.err.info.items.len;
        if (!it.err.active and !it.err.keep_stack) {
            it.err.stack = .empty;
            it.err.stack_given = false;
        }
        it.err.keep_stack = false;
        if (it.err.stack.items.len == 0) try it.err.stack.appendSlice(a, &.{ .{ .str = "INNER" }, .{ .str = text } });
        if (it.err.skip_info) {
            it.err.skip_info = false;
            return;
        }
        if (!it.err.active) {
            if (@import("probe.zig").enabled and it.traces.probes != null) @import("probe.zig").fireError(it, text);
            it.err.active = true;
            it.err.info = .empty;
            const msg = try it.str(it.result);
            try it.err.info.appendSlice(a, msg);
            // Tcl starts the trace of a division by zero and of zero to
            // a negative power with "invoked from within": these errors
            // of the bytecode come with an error trace already (tclsh
            // 8.6.16 and 9.1).
            const code = it.str(it.err.code) catch "";
            const inner = std.mem.startsWith(u8, code, "ARITH DIVZERO") or std.mem.eql(u8, msg, "exponentiation of zero by negative power");
            try it.err.info.appendSlice(a, if (inner) "\n    invoked from within\n\"" else "\n    while executing\n\"");
        } else try it.err.info.appendSlice(a, "\n    invoked from within\n\"");
        if (text.len > 150) {
            try it.err.info.appendSlice(a, text[0..150]);
            try it.err.info.appendSlice(a, "...");
        } else try it.err.info.appendSlice(a, text);
        try it.err.info.append(a, '"');
    }

    /// Ends the current error: stores the trace in the global variables
    /// `errorInfo` and `errorCode`. `catch` and the top level call it.
    pub fn finishError(it: *Interp) Allocator.Error!void {
        it.last_during = it.pending_during;
        it.pending_during = null;
        const info: Value = .{ .str = if (it.err.active) it.err.info.items else try it.str(it.result) };
        it.err.active = false;
        it.err.info = .empty;
        it.err.logged_len = std.math.maxInt(usize);
        it.err.log_cmd = null;
        it.err.line_known = false;
        it.err.line_fixed = null;
        it.err.last_stack = try value.newList(it.alloc(), it.err.stack.items);
        it.err.stack = .empty;
        it.last_info = info;
        const code = it.err.code;
        try it.storeGlobal("errorInfo", info);
        it.err.skip_info = false;
        try it.storeGlobal("errorCode", code);
        it.err.code = code;
    }

    /// Writes a global variable of the error state. A trace on it runs,
    /// and the error of a trace does not replace the current error.
    fn storeGlobal(it: *Interp, name: []const u8, v: Value) Allocator.Error!void {
        const cell = (try it.findVar(&it.global, name, true)).?;
        if (cell.v != .traced) {
            cell.v = .{ .val = v };
            return;
        }
        const saved = it.result;
        // Tcl names the variable with its namespace in the trace.
        const full = try std.mem.concat(it.alloc(), u8, &.{ "::", name });
        trace.write(it, cell, full, null, v) catch |e| {
            if (e == error.OutOfMemory) return error.OutOfMemory;
        };
        it.result = saved;
    }

    /// Runs a command with its words. `argv[0]` is the name.
    pub fn call(it: *Interp, command: *Command, argv: []const Value, c: ?*Cmd) Error!Value {
        switch (command.impl) {
            .native => |f| {
                if (it.nest == 0) return it.hostNative(f, argv, c);
                // Tcl checks the level only at a command that it does
                // not compile into bytecode.
                if (it.level() > it.max_depth and !tclCompiles(c)) return it.levelFail();
                return f(it, argv, c);
            },
            .proc => |p| return it.callProcFast(p, argv, c),
        }
    }

    /// Lets the collector run during host calls of `evalCmd`,
    /// `callWords`, or `call`, and scans the frame of the calling
    /// function. Call `leaveHost` before the function returns. With no
    /// `enterHost`, such a call runs with no collection: the frames of
    /// the host stay safe, and the memory limit stops a long script.
    /// `eval` needs neither call. The function is inline, so it records
    /// the frame of the host function.
    pub inline fn enterHost(it: *Interp) void {
        if (it.heap.scopes == 0) {
            it.native_base = @frameAddress() + host_margin;
            it.host_top = @import("gc.zig").scanTop(it.native_base);
            it.gc.scope = 1;
            scrubBase(it);
        }
        it.heap.scopes += 1;
        it.nest += 1;
    }

    pub fn leaveHost(it: *Interp) void {
        it.nest -= 1;
        it.heap.scopes -= 1;
        if (it.heap.scopes == 0) {
            it.gc.scope = 0;
            it.host_top = 0;
        }
    }

    /// Runs a native command that a host calls at nest 0. The frames of
    /// the host are not scanned, so `gc_scope` stays zero and no
    /// collection runs. The count stops a nested `eval` from starting a
    /// scan range below the host frames. A proc call needs no wrapper:
    /// `vm.run` and `evalScript` count the entry.
    noinline fn hostNative(it: *Interp, f: NativeFn, argv: []const Value, c: ?*Cmd) Error!Value {
        @branchHint(.unlikely);
        it.native_base = @frameAddress();
        it.heap.scopes += 1;
        it.nest += 1;
        defer {
            it.nest -= 1;
            it.heap.scopes -= 1;
        }
        return f(it, argv, c);
    }

    /// Runs `evalCmd` for a host at nest 0, as `hostNative` does.
    noinline fn hostCmd(it: *Interp, c: *Cmd) Error!Value {
        @branchHint(.cold);
        it.native_base = @frameAddress();
        it.heap.scopes += 1;
        it.nest += 1;
        defer {
            it.nest -= 1;
            it.heap.scopes -= 1;
        }
        return it.evalCmd(c);
    }

    /// Precise builds: adds one address to the pin list.
    pub inline fn pin(it: *Interp, w: usize) Allocator.Error!void {
        if (it.gc.pins.items.len < it.gc.pins.capacity) {
            it.gc.pins.items.ptr[it.gc.pins.items.len] = w;
            it.gc.pins.items.len += 1;
            return;
        }
        try it.gc.pins.append(it.heap.backing, w);
    }

    /// The items of the list in a plain cell, as a buffer that only the
    /// cell holds. A cell that does not own its list gets a copy and
    /// takes the form `.owned`. Returns null for a cell that is not plain.
    /// A write to the items changes the list of the cell and no other
    /// value. Each general read of the cell ends the ownership.
    pub fn ownList(it: *Interp, cell: *Var) Error!?[]Value {
        const cur = switch (cell.v) {
            .owned => |x| if (x == .list) {
                x.list.obj.edited();
                return @constCast(x.list.items());
            } else x,
            .val => |x| x,
            else => return null,
        };
        const items = try it.list(cur);
        const l = try value.allocListFill(it.alloc(), items.len, items.len);
        @memcpy(l.obj.buf, items);
        l.obj.own_stamp = value.newOwnStamp();
        cell.v = .{ .owned = .{ .list = l } };
        return l.obj.buf;
    }

    /// Runs a command given as a list of words.
    pub fn callWords(it: *Interp, argv: []const Value) Error!Value {
        if (argv.len == 0) return Value.empty;
        if (it.compute_limit == 0) try it.limitOut();
        it.compute_limit -= 1;
        const name = try it.str(argv[0]);
        const command = it.findCommand(name) orelse &it.missing;
        if (it.traces.hooks.items.len != 0) return trace.callHooked(it, command, argv, null);
        return it.call(command, argv, null);
    }

    /// Precise builds: `callWords` as a direct call, as `invoke` of the
    /// bytecode makes it, for a command of `beginBodies` that pins each
    /// value of its frame and `argv`.
    pub fn callWordsDirect(it: *Interp, argv: []const Value) Error!Value {
        if (argv.len == 0 or it.traces.hooks.items.len != 0) return it.callWords(argv);
        if (it.compute_limit == 0) try it.limitOut();
        it.compute_limit -= 1;
        const command = it.findCommand(try it.str(argv[0])) orelse &it.missing;
        it.markDirect(command, argv.ptr);
        defer it.clearDirect();
        return it.call(command, argv, null);
    }

    /// Runs the items of a list value as the words of one command, as
    /// `eval` of the text of the list does, with no text and no compile.
    /// The words go to the value stack first, so a command that changes
    /// the list in place does not change its own words. The trace of an
    /// error has the text of the list.
    /// `evalWords` for the list of `eval` or `uplevel` in the command
    /// `site`. The list is a level of `info frame`, as in Tcl.
    /// `evalWordsAt` for the body of a command, such as `eval` of a pure
    /// list. In a direct call of a precise build, the words stay in the
    /// clean chain, so a loop that they run collects (#2482).
    pub fn evalWordsBody(it: *Interp, argv: []const Value, items: []const Value, site: ?*const Cmd) Error!Value {
        if (!it.takeDirect(argv)) return it.evalWordsAt(items, site);
        const mark = it.gc.pins.items.len;
        defer {
            it.gc.pins.items.len = mark;
            it.gc.token = false;
        }
        try it.gc.pins.append(it.heap.backing, @intFromPtr(argv.ptr));
        it.gc.token = true;
        return it.evalWordsAt(items, site);
    }

    pub fn evalWordsAt(it: *Interp, items: []const Value, site: ?*const Cmd) Error!Value {
        var lv: Level = .{ .kind = .words, .words = items, .site = site orelse it.next_site };
        it.next_site = null;
        infoframe.enterWords(it, &lv);
        defer it.levels = lv.next;
        return it.evalWords(items);
    }

    pub fn evalWords(it: *Interp, items: []const Value) Error!Value {
        return it.evalWordsOf(items, null);
    }

    /// `evalWords` with the command of the first word found before, as
    /// `findCommand` gives it in the same epoch and namespace.
    pub fn evalWordsOf(it: *Interp, items: []const Value, found: ?*Command) Error!Value {
        // As in `vm.run`: a caller that sets the token keeps the chain
        // clean, and each other caller ends it.
        const clean = gc.precise and it.gc.token;
        if (gc.precise) it.gc.token = false;
        try it.checkNative();
        if (it.nest >= it.max_nest) return it.fail("too many nested evaluations (infinite loop?)", .{});
        it.nest += 1;
        defer it.nest -= 1;
        const outer_clean = it.gc.clean_nest;
        defer if (clean) {
            it.gc.clean_nest = outer_clean;
        };
        if (clean) it.gc.clean_nest = it.nest;
        // A list that `eval` or `uplevel` runs is one level, as its
        // script would be.
        it.lev += 1;
        defer it.lev -= 1;
        if (items.len == 0) return Value.empty;
        const mark_chunk = it.chunk;
        const mark_top = it.top;
        defer {
            it.chunk = mark_chunk;
            it.top = mark_top;
        }
        if (it.compute_limit == 0) try it.limitOut();
        it.compute_limit -= 1;
        try it.checkMem();
        const argv = try it.stackAlloc(items.len);
        @memcpy(argv, items);
        const command = found orelse blk: {
            const name = it.str(argv[0]) catch |e| return it.noteWords(argv, e);
            break :blk it.findCommand(name) orelse &it.missing;
        };
        if (it.traces.hooks.items.len != 0) return trace.callHooked(it, command, argv, null) catch |e| it.noteWords(argv, e);
        if (clean) it.markDirect(command, argv.ptr);
        return it.call(command, argv, null) catch |e| it.noteWords(argv, e);
    }

    /// `noteLine` for the command of `evalWords`: line 1, and the text of
    /// the words in the trace.
    fn noteWords(it: *Interp, argv: []const Value, raw: Error) Error {
        const e = it.limitError(raw);
        if (e != error.TclError) return e;
        if (it.err.line == 0) it.err.line = 1;
        it.err.proc_line = 1;
        it.err.log_cmd = null;
        if (it.err.active and it.err.info.items.len == it.err.logged_len) return e;
        if (it.compute_limit != 0 and !it.overLimit()) {
            const text = value.listToString(it.alloc(), argv) catch return e;
            it.addErrorText(text) catch {};
        }
        return e;
    }

    pub fn pushFrame(it: *Interp, argv: []const Value) Error!*Frame {
        const f = try it.takeFrame(argv);
        it.releaseOwn(f);
        f.lv.proc = null;
        return f;
    }

    /// Makes the frame `f` of the proc `p` the newest level of `info
    /// frame`. `site` is the command of the call.
    inline fn linkLevel(it: *Interp, f: *Frame, p: *Proc, site: ?*const Cmd, kind: Level.Kind) void {
        f.lv.site = site;
        f.lv.proc = p;
        f.lv.kind = kind;
        it.levels = &f.lv;
    }

    /// The level of the command that runs now, as Tcl counts the levels
    /// for the recursion limit: each proc call, and each script of a
    /// command that the compiler of Tcl does not put inline.
    pub fn level(it: *const Interp) u32 {
        return (it.depth + it.lev) -| it.lev_base;
    }

    /// Counts a body that Tcl compiles into the code of the level that
    /// runs it: a literal body of `if`, `while`, `try`, `catch`, and the
    /// like. Tcl fails when the level and the nest of the bodies pass
    /// 5/4 of the recursion limit (compile-13.3 of compile.test).
    inline fn enterCompiled(it: *Interp) Error!void {
        const lv = it.level();
        if (lv != it.cn_lev) {
            it.cn_lev = lv;
            it.cnest = 0;
        }
        it.cnest += 1;
        if (@as(u64, lv) + it.cnest > (it.max_depth / 4) *| 5 +| 5) return it.compileFail();
    }

    noinline fn compileFail(it: *Interp) Error {
        @branchHint(.cold);
        return it.fail("too many nested compilations (infinite loop?)", .{});
    }

    /// The commands that the compiler of Tcl 8.6 puts into bytecode
    /// when their name is a literal word (the compile procs of the
    /// table of tclBasic.c).
    const tcl_compiled = std.StaticStringMap(void).initComptime(.{
        .{"append"},  .{"array"},    .{"break"},   .{"catch"},     .{"concat"},   .{"continue"},
        .{"dict"},    .{"error"},    .{"expr"},    .{"for"},       .{"foreach"},  .{"format"},
        .{"global"},  .{"if"},       .{"incr"},    .{"info"},      .{"join"},     .{"lappend"},
        .{"lassign"}, .{"lindex"},   .{"linsert"}, .{"list"},      .{"llength"},  .{"lmap"},
        .{"lrange"},  .{"lreplace"}, .{"lset"},    .{"namespace"}, .{"regexp"},   .{"regsub"},
        .{"return"},  .{"set"},      .{"string"},  .{"subst"},     .{"switch"},   .{"tailcall"},
        .{"throw"},   .{"try"},      .{"unset"},   .{"upvar"},     .{"variable"}, .{"while"},
        .{"yield"},
    });

    /// True when Tcl compiles the call `c`: a literal name in
    /// `tcl_compiled`.
    fn tclCompiles(c: ?*Cmd) bool {
        const cmd = c orelse return false;
        if (cmd.words.len == 0 or cmd.words[0].kind != .lit or cmd.words[0].kind.lit != .str) return false;
        const name = cmd.words[0].kind.lit.str;
        return tcl_compiled.has(if (std.mem.startsWith(u8, name, "::")) name[2..] else name);
    }

    /// The error of a call above the recursion limit. Tcl checks the
    /// level at each command that it does not compile, so a limit that
    /// went down below the level stops the next such command.
    pub noinline fn levelFail(it: *Interp) Error {
        @branchHint(.cold);
        return it.fail("too many nested evaluations (infinite loop?)", .{});
    }

    /// A frame from the free list, with its own entries kept.
    inline fn takeFrame(it: *Interp, argv: []const Value) Error!*Frame {
        if (it.level() > it.max_depth) return it.levelFail();
        it.depth += 1;
        const f = it.free_frames orelse try it.newFrame();
        it.free_frames = f.next_free;
        // The own entries stay in the buffer: a safe build fills the
        // items that `clearRetainingCapacity` drops. The index of the
        // last call goes, and a search makes it again.
        f.vars.items.len = 0;
        if (f.indexed != 0) f.dropIndex();
        f.argv = argv;
        f.parent = it.frame;
        f.drop_code = null;
        it.drop_proc = 0;
        f.ns = null;
        f.level = it.frame.level + 1;
        f.lv.next = it.levels;
        it.frame = f;
        return f;
    }

    /// Gives the cells of the own entries of a frame to the free list.
    fn releaseOwn(it: *Interp, f: *Frame) void {
        for (f.vars.items.ptr[0..f.own]) |e| {
            e.cell.next_free = it.free_vars;
            it.free_vars = e.cell;
        }
        f.own = 0;
        f.own_code = null;
    }

    fn newFrame(it: *Interp) Allocator.Error!*Frame {
        const n = try it.alloc().create(Frame);
        n.* = .{};
        return n;
    }

    pub inline fn popFrame(it: *Interp) void {
        const f = it.frame;
        if (it.traces.vars != 0) {
            @branchHint(.cold);
            // The unset traces of the locals run in the frame of the
            // caller, as in Tcl.
            it.frame = f.parent.?;
            trace.frameGone(it, f);
            it.frame = f;
            it.elemLinksGone(f);
        }
        if (f.links) {
            @branchHint(.cold);
            it.frameLinksGone(f);
        }
        for (f.vars.items[f.own..]) |e| {
            e.cell.next_free = it.free_vars;
            it.free_vars = e.cell;
        }
        if (f.tail != null) {
            @branchHint(.cold);
            it.tail_words = f.tail;
            it.tail_ns = f.tail_ns;
            it.tail_name = f.tail_name;
            f.tail = null;
        }
        it.frame = f.parent.?;
        it.levels = f.lv.next;
        it.depth -= 1;
        f.next_free = it.free_frames;
        it.free_frames = f;
        // A proc gives back its namespace before its frame goes: a
        // namespace that a script deleted while it ran can end now.
        if (it.ns_dying.items.len != 0) {
            @branchHint(.cold);
            @import("ns.zig").leftDying(it, it.ns);
        }
    }

    /// A proc call with a compiled body and exactly one word for each
    /// parameter, and no `args`. It makes the cells of the frame in one
    /// pass. Each other call goes through `callProc`. The frame, the
    /// cells, the namespace, and the result are the same on both paths.
    pub fn callProcFast(it: *Interp, p: *Proc, argv: []const Value, site: ?*const Cmd) Error!Value {
        const bc = p.code orelse return it.callProc(p, argv, site);
        if (p.has_args or argv.len - 1 != p.params.len) return it.callProc(p, argv, site);
        return it.procTail(it.runProcFast(p, bc, argv, site), site);
    }

    /// The end of a proc call with the result `r`: a tail call that the
    /// proc scheduled runs in the frame of the caller, but only after a
    /// result with no error (Tcl: `TclNRTailcallEval`).
    inline fn procTail(it: *Interp, r: Error!Value, site: ?*const Cmd) Error!Value {
        if (it.tail_words == null) return r;
        return it.tailEnd(r, site);
    }

    noinline fn tailEnd(it: *Interp, r: Error!Value, site: ?*const Cmd) Error!Value {
        if (r) |_| return it.runTail(site) else |_| {
            it.tail_words = null;
            return r;
        }
    }

    inline fn runProcFast(it: *Interp, p: *Proc, bc: *vm.Code, argv: []const Value, site: ?*const Cmd) Error!Value {
        const dropped = it.drop_proc == @intFromPtr(argv.ptr);
        const f = try it.takeFrame(argv);
        if (dropped) f.drop_code = bc;
        defer it.popFrame();
        it.linkLevel(f, p, site, .proc);
        const saved_ns = it.ns;
        it.setNs(p.ns);
        f.space = p.ns;
        defer it.setNs(saved_ns);
        // A clean frame holds the name of the old namespace only here, as
        // in `runProc`.
        const pinned = gc.precise and it.gc.token;
        const pin_mark = if (gc.precise) it.gc.pins.items.len else 0;
        defer if (pinned) {
            it.gc.pins.items.len = pin_mark;
        };
        if (pinned) try it.pin(@intFromPtr(saved_ns.ptr));
        try it.bindFast(f, bc, argv[1..]);
        return vm.runStart(it, bc) catch |e| it.procEnd(e, argv, null);
    }

    /// `callMethod` for a method with a compiled body, exactly one word
    /// for each parameter, and no `args`: the frame reuses its cells, as
    /// `runProcFast` does. The frame, the level, the namespace, the
    /// declared variables, and the result are those of `runProc`.
    pub fn callMethodFast(it: *Interp, p: *Proc, argv: []const Value, skip: usize, site: ?*const Cmd, method: *const anyopaque) Error!Value {
        const bc = p.code orelse return it.callMethod(p, argv, skip, site, method);
        if (p.has_args or argv.len - skip != p.params.len) return it.callMethod(p, argv, skip, site, method);
        return it.procTail(it.runMethodFast(p, bc, argv, skip, site, method), site);
    }

    inline fn runMethodFast(it: *Interp, p: *Proc, bc: *vm.Code, argv: []const Value, skip: usize, site: ?*const Cmd, method: *const anyopaque) Error!Value {
        const f = try it.takeFrame(argv);
        defer it.popFrame();
        it.linkLevel(f, p, site, .method);
        f.lv.method = method;
        const saved_ns = it.ns;
        it.setNs(p.ns);
        f.space = p.ns;
        defer it.setNs(saved_ns);
        // A clean frame holds the name of the old namespace only here, as
        // in `runProc`.
        const pinned = gc.precise and it.gc.token;
        const pin_mark = if (gc.precise) it.gc.pins.items.len else 0;
        defer if (pinned) {
            it.gc.pins.items.len = pin_mark;
        };
        if (pinned) try it.pin(@intFromPtr(saved_ns.ptr));
        try it.bindFast(f, bc, argv[skip..]);
        if (comptime features.on("oo")) try @import("oo.zig").bindMethod(it, method);
        return vm.run(it, bc) catch |e| it.procEnd(e, argv, null);
    }

    /// Makes the cells of the frame `f` for the body `bc`: one cell for
    /// each name, and the words of `args` in the cells of the parameters.
    inline fn bindFast(it: *Interp, f: *Frame, bc: *vm.Code, args: []const Value) Error!void {
        const names = bc.names;
        const np = args.len;
        if (f.own_code == bc and f.own == names.len) {
            // The entries of the last call of this Code: the same names
            // and cells. Each cell gets the start value of a call.
            const entries = f.vars.items.ptr[0..names.len];
            for (entries[0..np], args) |e, v| e.cell.* = .{ .v = .{ .val = v } };
            for (entries[np..]) |e| e.cell.* = .{};
            f.vars.items.len = names.len;
        } else {
            it.releaseOwn(f);
            if (f.vars.capacity < names.len) try f.vars.ensureTotalCapacity(it.alloc(), names.len);
            for (names, 0..) |name, k| {
                const cell = try it.newCell();
                if (k < np) cell.v = .{ .val = args[k] };
                f.vars.appendAssumeCapacity(.{ .name = name, .cell = cell });
            }
            f.own = @intCast(names.len);
            f.own_code = bc;
        }
    }

    /// The first part of `runProcFast` for a direct call from machine
    /// code (`jit/call.zig`): the frame, the namespace, and the cells.
    /// The result is the namespace of the caller. On an error, the frame
    /// and the namespace are as before the call.
    pub inline fn enterProcDirect(it: *Interp, p: *Proc, bc: *vm.Code, argv: []const Value, site: ?*const Cmd) Error![]const u8 {
        const f = try it.takeFrame(argv);
        errdefer it.popFrame();
        it.linkLevel(f, p, site, .proc);
        const saved_ns = it.ns;
        it.setNs(p.ns);
        f.space = p.ns;
        errdefer it.setNs(saved_ns);
        try it.bindFast(f, bc, argv[1..]);
        return saved_ns;
    }

    /// The end of `callProcFast` after `enterProcDirect`, with the result
    /// `r` of the body: the return code, the namespace, the frame, and a
    /// pending tail call, in the order of `callProcFast`.
    pub inline fn leaveProcDirect(it: *Interp, saved_ns: []const u8, argv: []const Value, r: Error!Value) Error!Value {
        const v = r catch |e| it.procEnd(e, argv, null);
        it.setNs(saved_ns);
        const site = it.frame.lv.site;
        it.popFrame();
        return it.procTail(v, site);
    }

    fn callProc(it: *Interp, p: *Proc, argv: []const Value, site: ?*const Cmd) Error!Value {
        return it.procTail(it.runProc(p, argv, argv[1..], null, site, null), site);
    }

    /// Runs pending tail calls in a loop, in the frame of the caller
    /// (`TclNRTailcallEval` of generic/tclBasic.c).
    /// `site` is the command of the call of the proc that ran `tailcall`:
    /// the levels of `info frame` of the new command start there.
    noinline fn runTail(it: *Interp, site: ?*const Cmd) Error!Value {
        while (true) {
            const words = it.tail_words orelse unreachable;
            it.tail_words = null;
            const space = it.tail_ns;
            if (space.len > 0 and !it.namespaces.contains(space)) return it.fail("namespace \"::{s}\" not found", .{space});
            if (it.compute_limit == 0) try it.limitOut();
            it.compute_limit -= 1;
            const name = try it.str(it.tail_name);
            // A name that did not resolve yet resolves in the namespace of
            // the proc that scheduled it.
            const home = it.ns;
            it.setNs(space);
            const command = it.findCommand(name) orelse &it.missing;
            it.setNs(home);
            const r = if (it.traces.hooks.items.len != 0) trace.callHooked(it, command, words, null) else switch (command.impl) {
                .proc => |p| it.runProc(p, words, words[1..], null, site, null),
                .native => native: {
                    // A native command of the namespace, such as `my`, reads
                    // its own full name.
                    const full = try it.alloc().dupe(Value, words);
                    it.setNs("");
                    const given = try it.str(words[0]);
                    if (it.findCommand(given) == null) {
                        it.setNs(space);
                        if (it.commandKey(given)) |key| full[0] = .{ .str = try std.fmt.allocPrint(it.alloc(), "::{s}", .{key}) };
                    }
                    it.setNs(home);
                    it.next_site = site;
                    break :native it.call(command, full, null);
                },
            };
            if (it.tail_words != null) {
                if (r) |_| continue else |_| it.tail_words = null;
            }
            // The error trace names the command of the tail call, as Tcl
            // evaluates it in the frame of the caller.
            if (r) |_| return r else |e| {
                const noted = it.noteWords(words, e);
                // The call of the proc that scheduled the tail call logs its
                // own line next (`invoked from within \"p\"`), as in Tcl.
                it.endEvaluation();
                return noted;
            }
        }
    }

    /// Runs the body of a method. The arguments start at `argv[skip]`.
    /// `method` is the data of the method for `info frame`.
    pub fn callMethod(it: *Interp, p: *Proc, argv: []const Value, skip: usize, site: ?*const Cmd, method: *const anyopaque) Error!Value {
        return it.procTail(it.runProc(p, argv, argv[skip..], null, site, method), site);
    }

    /// Runs a lambda of `apply`. The frame has all the words of the call.
    pub fn callLambda(it: *Interp, p: *Proc, argv: []const Value, site: ?*const Cmd) Error!Value {
        return it.procTail(it.runProc(p, argv, argv[2..], argv[1], site, null), site);
    }

    inline fn runProc(it: *Interp, p: *Proc, argv: []const Value, args: []const Value, lambda: ?Value, site: ?*const Cmd, method: ?*const anyopaque) Error!Value {
        const np = p.params.len;
        if (args.len > np and !p.has_args) return it.usageOf(p, argv, lambda);
        // The same rule as `runProcFast`: `takeFrame` clears the hint.
        const dropped = it.drop_proc == @intFromPtr(argv.ptr) and lambda == null and method == null;
        const f = try it.pushFrame(argv);
        defer it.popFrame();
        it.linkLevel(f, p, site, if (lambda != null) .lambda else if (method != null) .method else .proc);
        f.lv.method = method;
        const saved_ns = it.ns;
        it.setNs(p.ns);
        it.frame.space = p.ns;
        defer it.setNs(saved_ns);
        // A clean frame holds the name of the old namespace only here.
        const pinned = gc.precise and it.gc.token;
        const pin_mark = if (gc.precise) it.gc.pins.items.len else 0;
        defer if (pinned) {
            it.gc.pins.items.len = pin_mark;
        };
        if (pinned) try it.pin(@intFromPtr(saved_ns.ptr));
        for (p.params, 0..) |prm, i| {
            if (i < args.len) {
                try it.newLocal(prm.name, args[i]);
            } else if (prm.default) |d| {
                try it.newLocal(prm.name, d);
            } else {
                const e = it.usageOf(p, argv, lambda);
                return e;
            }
        }
        if (p.has_args) {
            const rest = if (args.len > np) args[np..] else &[_]Value{};
            try it.newLocal("args", try value.newList(it.alloc(), rest));
        }
        if (p.script == null) p.script = try it.compile(try it.str(p.body));
        if (p.code == null) {
            p.code = try vm.compileProc(it, p, p.script.?);
            if (aot.built) aot.noteProc(it, p);
        }
        const bc = p.code.?;
        if (dropped) f.drop_code = bc;
        // The other locals of the body start with no value.
        for (bc.names[it.frame.vars.items.len..]) |name| {
            const cell = try it.newCell();
            try it.addEntry(.{ .name = name, .cell = cell });
        }
        // The declared variables of a method link before its body runs.
        if (comptime features.on("oo")) if (method) |mi| try @import("oo.zig").bindMethod(it, mi);
        return vm.run(it, bc) catch |e| it.procEnd(e, argv, lambda);
    }

    /// The result of a proc body that ended with a return code: `return`
    /// gives its value or its code, and an error gets the line of the
    /// proc in the error trace.
    noinline fn procEnd(it: *Interp, e: Error, argv: []const Value, lambda: ?Value) Error!Value {
        switch (e) {
            error.TclReturn => {
                if (it.ret_level > 1) {
                    it.ret_level -= 1;
                    return error.TclReturn;
                }
                const code = it.ret_code;
                it.ret_code = .ok;
                if (code == .ok) it.ok_opts = it.ret_opts;
                it.ret_opts = &.{};
                return switch (code) {
                    .ok => it.result,
                    .@"error" => blk: {
                        // A given -errorinfo ends at the proc: the call logs a line.
                        if (it.err.active) {
                            it.err.skip_info = false;
                            it.endEvaluation();
                        }
                        break :blk error.TclError;
                    },
                    .@"return" => error.TclReturn,
                    .@"break" => error.TclBreak,
                    .@"continue" => error.TclContinue,
                    _ => blk: {
                        it.err.custom_code = @backingInt(code);
                        break :blk error.TclCustom;
                    },
                };
            },
            error.TclBreak, error.TclContinue => {
                // Tcl logs the proc line for this error, as for any other error.
                it.err.proc_line = 1;
                // The message and the error code are those of
                // ProcessProcResultCode and MakeProcError
                // (generic/tclProc.c, core-8-6-16).
                const err = it.failCode("TCL RESULT UNEXPECTED", "invoked \"{s}\" outside of a loop", .{if (e == error.TclBreak) "break" else "continue"});
                it.startContext("", .{});
                return it.procEnd(err, argv, lambda);
            },
            error.TclError => {
                if (it.err.active) {
                    it.err.stack.appendSlice(it.alloc(), &.{ .{ .str = "CALL" }, value.newList(it.alloc(), argv) catch return e }) catch {};
                    if (lambda) |l| {
                        it.err.info.print(it.alloc(), "\n    (lambda term \"{s}\" line {d})", .{ try it.str(l), it.err.proc_line }) catch {};
                    } else it.err.info.print(it.alloc(), "\n    (procedure \"{s}\" line {d})", .{ try it.str(argv[0]), it.err.proc_line }) catch {};
                }
                it.err.line_fixed = null;
                return e;
            },
            else => return e,
        }
    }

    fn usageOf(it: *Interp, p: *Proc, argv: []const Value, lambda: ?Value) Error {
        if (lambda == null) return it.procUsage(p, argv[0]);
        const a = it.alloc();
        var out: std.ArrayList(u8) = .empty;
        try out.print(a, "wrong # args: should be \"{s} lambdaExpr", .{try it.str(argv[0])});
        for (p.params) |prm| {
            if (prm.default != null) try out.print(a, " ?{s}?", .{prm.name}) else try out.print(a, " {s}", .{prm.name});
        }
        if (p.has_args) try out.appendSlice(a, " ?arg ...?");
        try out.append(a, '"');
        it.result = .{ .str = out.items };
        it.err.code = .{ .str = "TCL WRONGARGS" };
        return error.TclError;
    }

    fn procUsage(it: *Interp, p: *Proc, name: Value) Error {
        var out: std.ArrayList(u8) = .empty;
        const a = it.alloc();
        try out.appendSlice(a, "wrong # args: should be \"");
        try value.appendElement(a, &out, try it.str(name), false);
        for (p.params) |prm| {
            if (prm.default != null) try out.print(a, " ?{s}?", .{prm.name}) else try out.print(a, " {s}", .{prm.name});
        }
        if (p.has_args) try out.appendSlice(a, " ?arg ...?");
        try out.append(a, '"');
        it.result = .{ .str = out.items };
        it.err.code = .{ .str = "TCL WRONGARGS" };
        return error.TclError;
    }

    pub fn evalWord(it: *Interp, w: *const Word) Error!Value {
        switch (w.kind) {
            .lit => |v| return v,
            .single => |*p| return it.evalPart(p),
            .multi => |parts| return .{ .str = try it.concatParts(parts) },
        }
    }

    /// Precise builds: `evalWord` from a clean frame. A word that is one
    /// script, such as `[foreach ...]`, holds no value in a native frame,
    /// so the script stays in the clean chain and a loop in it reaches a
    /// collection (ztcl#1310).
    pub fn evalWordClean(it: *Interp, w: *const Word) Error!Value {
        if (w.kind != .single or w.kind.single != .script or it.traces.hooks.items.len != 0) return it.evalWord(w);
        const s = w.kind.single.script;
        s.runs = @max(s.runs, 1);
        it.gc.token = true;
        defer it.gc.token = false;
        return it.evalScript(s);
    }

    pub fn evalPart(it: *Interp, p: *const Part) Error!Value {
        switch (p.*) {
            .lit => |s| return .{ .str = s },
            .variable => |v| return it.readRef(v),
            .script => |s| {
                if (it.traces.hooks.items.len != 0) return trace.evalSubst(it, s);
                return it.evalScript(s);
            },
        }
    }

    pub fn concatParts(it: *Interp, parts: []const Part) Error![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        for (parts) |*p| {
            const v = try it.evalPart(p);
            try out.appendSlice(it.alloc(), try it.str(v));
        }
        return out.items;
    }

    /// The string `cur` with the parts after it. When `cur` ends at the
    /// used part of a growth buffer, the parts go after it, so a loop of
    /// `append` is linear. Other views of the buffer stay correct,
    /// because the bytes that they see do not change.
    pub fn appendStr(it: *Interp, cur: []const u8, parts: []const []const u8) Allocator.Error![]const u8 {
        var extra: usize = 0;
        for (parts) |s| extra += s.len;
        const cur_end = @intFromPtr(cur.ptr) + cur.len;
        var buf: [*]u8 = undefined;
        var tail: *StrTail = undefined;
        for (&it.tails) |*t| {
            if (cur.len == 0 or t.end != cur_end) continue;
            if (t.limit - t.end >= extra) {
                buf = @constCast(cur.ptr);
                tail = t;
                break;
            }
            // A buffer of a large block can grow at its address: the
            // bytes that other views see stay (ztcl#1641).
            const cap = (cur_end - t.base + extra) * 2;
            const old: [*]u8 = @ptrFromInt(t.base);
            if (it.alloc().resize(old[0 .. t.limit - t.base], cap)) {
                t.limit = t.base + cap;
                buf = @constCast(cur.ptr);
                tail = t;
                break;
            }
        } else {
            const cap = @max(64, (cur.len + extra) * 2);
            const fresh = try it.alloc().alloc(u8, cap);
            @memcpy(fresh[0..cur.len], cur);
            buf = fresh.ptr;
            tail = &it.tails[it.next_tail];
            it.next_tail = @intCast((it.next_tail + 1) % it.tails.len);
            tail.base = @intFromPtr(fresh.ptr);
            tail.limit = tail.base + cap;
        }
        var at = cur.len;
        for (parts) |s| {
            // A short part copies in a loop: a call of `memcpy` costs
            // more than the bytes of a number or a separator.
            if (s.len <= 8) {
                for (s, 0..) |c, k| buf[at + k] = c;
            } else @memcpy(buf[at .. at + s.len], s);
            at += s.len;
        }
        tail.end = @intFromPtr(buf) + at;
        return buf[0..at];
    }

    // ---- Variables ----

    fn newCell(it: *Interp) Allocator.Error!*Var {
        if (it.free_vars) |c| {
            it.free_vars = c.next_free;
            c.v = .undef;
            return c;
        }
        return it.makeCell();
    }

    /// A new cell from the heap, which the mark reads by its tag
    /// (`Heap.markCell`). Out of line, so the frames of the calls keep
    /// their size.
    noinline fn makeCell(it: *Interp) Allocator.Error!*Var {
        const c = try it.alloc().create(Var);
        c.* = .{};
        Heap.markCell(it.alloc(), @intFromPtr(c));
        return c;
    }

    /// Adds an entry to the current frame. A frame from the free list
    /// has the capacity of its last call, so the check almost always
    /// passes.
    inline fn addEntry(it: *Interp, e: VarEntry) Allocator.Error!void {
        const vars = &it.frame.vars;
        if (vars.items.len < vars.capacity) {
            vars.appendAssumeCapacity(e);
        } else try vars.append(it.alloc(), e);
    }

    fn newLocal(it: *Interp, name: []const u8, v: Value) Allocator.Error!void {
        const cell = try it.newCell();
        cell.v = .{ .val = v };
        try it.addEntry(.{ .name = name, .cell = cell });
    }

    /// Finds the cell of a name in a frame. Follows links. A cell that
    /// owns its dict or list gets a plain value first.
    pub fn findVar(it: *Interp, frame: *Frame, name_in: []const u8, create: bool) Allocator.Error!?*Var {
        return it.findVarIn(false, frame, name_in, create);
    }

    /// `findVar` with no `create` that keeps the ownership of the cell:
    /// for a write in place whose result the bytecode drops.
    /// Ends the ownership of the owned array element: a read or a write
    /// of an element can give its buffer to another place.
    pub inline fn dropElem(it: *Interp) void {
        it.owned_elem = null;
    }

    /// The place of the element "a(i)" for a write whose result the
    /// bytecode drops, or null when the name is not an element of an
    /// array with no traces, or the element is not there.
    pub fn elemPlace(it: *Interp, full: []const u8) Allocator.Error!?ElemPlace {
        const name, const idx = splitName(full);
        const i = idx orelse return null;
        const cell = (try it.findOwnedVar(it.frame, name)) orelse return null;
        const c = cell.target();
        if (c.v != .arr) return null;
        const m = c.v.arr;
        const slot = m.getPtr(i) orelse return null;
        const own = if (it.owned_elem) |o| o.map == m and o.collections == it.heap.collections and slot.* == .list and slot.list.obj == o.obj else false;
        it.owned_elem = null;
        return .{ .map = m, .slot = slot, .cell = .{ .v = if (own) .{ .owned = slot.* } else .{ .val = slot.* } } };
    }

    pub fn findOwnedVar(it: *Interp, frame: *Frame, name: []const u8) Allocator.Error!?*Var {
        return it.findVarIn(true, frame, name, false);
    }

    /// The cell that `upvar` or `global` links to, made when it is not
    /// there. It keeps the ownership of the cell: a link copies no value,
    /// so a list that the cell owns can stay owned, and `lset` through the
    /// link writes in place. `findVar` settles the cell, so each call of a
    /// proc that took a list by `upvar` made the next `lset` copy it.
    pub fn linkTarget(it: *Interp, frame: *Frame, name: []const u8) Allocator.Error!*Var {
        return (try it.findVarIn(true, frame, name, true)).?;
    }

    fn findVarIn(it: *Interp, comptime keep: bool, frame: *Frame, name_in: []const u8, create: bool) Allocator.Error!?*Var {
        var f = frame;
        var name = name_in;
        if (std.mem.indexOfScalar(u8, name, ':')) |colon| {
            if (std.mem.startsWith(u8, name, "::")) {
                f = &it.global;
                name = std.mem.trimStart(u8, name, ":");
            } else if (colon + 1 < name.len and name[colon + 1] == ':' and colon < (std.mem.indexOfScalar(u8, name, '(') orelse name.len)) {
                // A relative name with a namespace: first the current
                // namespace, then, in Tcl 8.6, the global namespace.
                f = &it.global;
                if (it.ns.len > 0) {
                    const full = try it.qualify(name);
                    if (it.liveGlobal(keep, full)) |c| return c;
                    if (!it.tcl9()) if (it.liveGlobal(keep, name)) |c| return c;
                    name = full;
                }
            }
        }
        // In a frame of `namespace eval`, a name whose variable was unset
        // is looked up again: Tcl 8.6 then finds the global variable
        // (namespace-17.7).
        if (it.lookupIn(keep, f, name)) |c| {
            if (f.ns == null or c.target().v != .undef) return c;
        }
        if (f.ns) |space| {
            // A frame of `namespace eval`: the variable of the namespace,
            // then, in Tcl 8.6, the global variable.
            // The global namespace has the plain name.
            const full = try std.mem.concat(it.alloc(), u8, &.{ space, "::", name });
            var target = it.liveGlobal(keep, full);
            if (target == null and !it.tcl9()) target = it.liveGlobal(keep, name);
            if (target == null and !create) return null;
            if (target == null) {
                // The entry of the namespace variable, or a new one. The
                // entry of an unset variable is used again.
                // A variable of the global namespace has the plain name.
                const e = try it.globalEntry(if (space.len == 0) name else full);
                target = if (keep) e.target() else e.settle();
            }
            const link = try it.newCell();
            link.v = .{ .link = target.? };
            link.next_free = null;
            try it.noteLink(f, target.?);
            try f.vars.append(it.alloc(), .{ .name = try it.alloc().dupe(u8, name), .cell = link });
            return target;
        }
        if (!create) return null;
        // A new entry of the global frame goes in the namespace index too
        // (`globalEntry`): `set ::ns::v` makes a variable of `ns`.
        if (f == &it.global) return try it.globalEntry(name);
        const cell = try it.newCell();
        try f.vars.append(it.alloc(), .{ .name = try it.alloc().dupe(u8, name), .cell = cell });
        return cell;
    }

    /// The global cell with exactly this full name, made when it is
    /// not there.
    pub fn globalVar(it: *Interp, full: []const u8) Allocator.Error!*Var {
        return (try it.globalEntry(full)).settle();
    }

    /// The cell of the entry of the global frame with exactly this full
    /// name, made when it is not there. The cell can be a link: the
    /// caller follows it. An entry of the global frame is never removed
    /// while the interpreter lives (`compact` and `reset` make a new
    /// frame), so the cell of a name stays the same.
    pub fn globalEntry(it: *Interp, full: []const u8) Allocator.Error!*Var {
        if (it.global.find(it.alloc(), full)) |i| return it.global.vars.items[i].cell;
        const cell = try it.newCell();
        const owned = try it.alloc().dupe(u8, full);
        try it.global.vars.append(it.alloc(), .{ .name = owned, .cell = cell });
        try it.ns_index.varAdded(it, owned);
        return cell;
    }

    inline fn lookup(it: *Interp, f: *Frame, name: []const u8) ?*Var {
        return it.lookupIn(false, f, name);
    }

    /// The global variable `name` when it exists in Tcl: a cell with a
    /// value, or one that `variable` declared. The cell of an unset
    /// variable stays in the global frame, and Tcl 8.6 skips it in the
    /// lookup of a name in a namespace (ztcl#1237). A link that
    /// `upvar`, `namespace upvar`, `global`, or the `variable` of an
    /// object made exists in Tcl even when its target has no value.
    pub fn liveGlobal(it: *Interp, comptime keep: bool, name: []const u8) ?*Var {
        const i = it.global.find(it.alloc(), name) orelse return null;
        const entry = it.global.vars.items[i].cell;
        const c = if (keep) entry.target() else entry.settle();
        if (entry.v != .link and c.v == .undef and !it.declared.contains(name)) return null;
        return c;
    }

    inline fn lookupIn(it: *Interp, comptime keep: bool, f: *Frame, name: []const u8) ?*Var {
        const i = f.find(it.alloc(), name) orelse return it.lazyLookup(keep, f, name);
        const cell = f.vars.items[i].cell;
        return if (keep) cell.target() else cell.settle();
    }

    /// A miss of `lookupIn`: links the declared variables that wait in
    /// the frame (`oo.flushLazy`), and looks again.
    noinline fn lazyLookup(it: *Interp, comptime keep: bool, f: *Frame, name: []const u8) ?*Var {
        if (it.lazy_links == 0 or !it.lazyWaits(f, name)) return null;
        it.flushLazyOf(f) catch return null;
        const i = f.find(it.alloc(), name) orelse return null;
        const cell = f.vars.items[i].cell;
        return if (keep) cell.target() else cell.settle();
    }

    /// `global name` for the cell of the slot of `name` in the proc frame
    /// `f`, the current frame: the cell links to the global variable
    /// `name`. A plain name of a proc frame needs no qualified name and no
    /// search of `f`. A cell with a value or a trace goes to `linkVar`,
    /// which gives the error of the general command.
    pub fn linkGlobalSlot(it: *Interp, f: *Frame, cell: *Var, name: []const u8, hint: *u32) Error!void {
        if (f == &it.global or f.ns != null) return;
        // The entry at the index of the last call, when it still has the
        // name: no hash of the name. Else the search of the global frame.
        const g = &it.global;
        const h = hint.*;
        const found: ?usize = if (h < g.vars.items.len and sameName(g.vars.items[h].name, name)) h else g.find(it.alloc(), name);
        const target = if (found) |k| blk: {
            hint.* = @intCast(k);
            break :blk g.vars.items[k].cell.target();
        } else try it.linkTarget(g, name);
        switch (cell.v) {
            .undef => {
                cell.v = .{ .link = target };
                try it.noteLink(f, target);
            },
            .link => |t| if (t != target) try it.relink(f, cell, target),
            else => try it.linkVar(name, target),
        }
    }

    /// Makes `name` in the current frame a link to `target`.
    pub fn linkVar(it: *Interp, name: []const u8, target: *Var) Error!void {
        if (splitName(name)[1] != null) return it.failCode("TCL UPVAR LOCAL_ELEMENT", "bad variable name \"{s}\": can't create a scalar variable that looks like an array element", .{name});
        // A variable that can outlive the frame of the link keeps it
        // counted while the interpreter lives.
        if (target.v == .elem and (it.frame.ns != null or it.frame == &it.global or std.mem.indexOf(u8, name, "::") != null)) target.v.elem.owner = null;
        if (!it.parentNsExists(name)) return it.fail("can't create \"{s}\": parent namespace doesn't exist", .{name});
        // A `namespace eval` has no variables of its own: its names are
        // the variables of the namespace. So a link that `upvar`,
        // `namespace upvar`, or `global` makes there is a variable of the
        // namespace, as in Tcl: the name with the namespace finds it, and
        // it stays after the end of the `namespace eval`.
        if (it.frame.ns != null) {
            const cell = try it.globalEntry(try it.qualify(name));
            if (cell == target) return;
            if (cell.v == .link or cell.v == .undef) {
                try it.relink(&it.global, cell, target);
                return;
            }
            return it.fail("variable \"{s}\" already exists", .{name});
        }
        if (it.lazy_links != 0) try it.flushLazyOf(it.frame);
        if (it.frame.find(it.alloc(), name)) |i| {
            const e = it.frame.vars.items[i];
            if (e.cell == target) return if (it.tcl9()) it.failCode("TCL UPVAR SELF", "can't upvar from variable to itself", .{}) else it.fail("can't upvar from variable to itself", .{});
            if (e.cell.v == .traced) return it.fail("variable \"{s}\" has traces: can't use for upvar", .{name});
            if (e.cell.v == .link or e.cell.v == .undef) {
                try it.relink(it.frame, e.cell, target);
                return;
            }
            return it.fail("variable \"{s}\" already exists", .{name});
        }
        const cell = try it.newCell();
        cell.v = .{ .link = target };
        cell.next_free = null;
        try it.noteLink(it.frame, target);
        try it.frame.vars.append(it.alloc(), .{ .name = try it.alloc().dupe(u8, name), .cell = cell });
    }

    /// Splits "a(i)" into the array name and the index.
    pub fn splitName(name: []const u8) struct { []const u8, ?[]const u8 } {
        if (name.len > 0 and name[name.len - 1] == ')') {
            if (std.mem.indexOfScalar(u8, name, '(')) |open| {
                return .{ name[0..open], name[open + 1 .. name.len - 1] };
            }
        }
        return .{ name, null };
    }

    pub fn readRef(it: *Interp, r: *const VarRef) Error!Value {
        if (r.index) |parts| {
            it.dropElem();
            // An index of one part needs no copy of its string.
            const idx = if (parts.len == 1 and parts[0] == .lit) parts[0].lit else if (parts.len == 1) try it.str(try it.evalPart(&parts[0])) else try it.concatParts(parts);
            // A local array goes through the slot hint, as a scalar does.
            if (it.slotCell(r.name, &@constCast(r).hint)) |c| {
                if (c.v == .arr) if (c.v.arr.get(idx)) |v| return v;
            }
            return it.getElem(r.name, idx);
        }
        if (it.slotCell(r.name, &@constCast(r).hint)) |c| {
            if (c.v == .val) return c.v.val;
        }
        const cell = try it.findVar(it.frame, r.name, false);
        if (cell) |c| switch (c.v) {
            .val => |v| return v,
            .arr => return it.readFail(.read, r.name, "can't read \"{s}\": variable is array", .{r.name}),
            .traced => return trace.read(it, c, r.name, null),
            .elem => |e| return it.readElemLink(e, r.name),
            else => {},
        };
        return it.readFail(.lookup, r.name, "can't read \"{s}\": no such variable", .{r.name});
    }

    pub fn getElem(it: *Interp, name: []const u8, idx: []const u8) Error!Value {
        it.dropElem();
        const cell = try it.findVar(it.frame, name, false);
        if (cell) |c| switch (c.v) {
            .arr => |m| {
                if (elemOrDefault(m, idx)) |v| return v;
                return it.readFail(.read, name, "can't read \"{s}({s})\": no such element in array", .{ name, idx });
            },
            .val => return it.readFail(.lookup_elem, name, "can't read \"{s}({s})\": variable isn't array", .{ name, idx }),
            .traced => return trace.read(it, c, name, idx),
            else => {},
        };
        return it.readFail(.lookup_elem, name, "can't read \"{s}({s})\": no such variable", .{ name, idx });
    }

    /// Reads a variable by its full name ("a" or "a(i)").
    pub fn getVar(it: *Interp, full: []const u8) Error!Value {
        const name, const idx = splitName(full);
        if (idx) |i| return it.getElem(name, i);
        const r: VarRef = .{ .name = name };
        return it.readRef(&r);
    }

    /// Reads a variable and runs no read trace.
    pub fn getVarPlain(it: *Interp, full: []const u8) Error!Value {
        const name, const idx = splitName(full);
        const cell = try it.findVar(it.frame, name, false);
        if (cell != null and cell.?.v == .traced) return trace.after(it, cell.?, name, idx);
        if (idx == null and cell != null and cell.?.v == .elem) {
            const e = cell.?.v.elem;
            if (e.array.v == .traced) return trace.after(it, e.array, e.name, e.index);
        }
        return it.getVar(full);
    }

    /// As `getVarOpt`, with no read trace.
    pub fn getVarQuiet(it: *Interp, full: []const u8) Error!?Value {
        it.dropElem();
        const name, const idx = splitName(full);
        const cell = try it.findVar(it.frame, name, false) orelse return null;
        if (cell.v == .traced) {
            return switch (cell.v.traced.inner) {
                .val => |v| if (idx == null) v else null,
                .arr => |m| if (idx) |i| elemOrDefault(m, i) else null,
                .undef => null,
            };
        }
        if (idx == null and cell.v == .elem) return it.elemValue(cell.v.elem);
        return it.getVarOpt(full);
    }

    pub fn getVarOpt(it: *Interp, full: []const u8) Error!?Value {
        it.dropElem();
        const name, const idx = splitName(full);
        const cell = try it.findVar(it.frame, name, false) orelse return null;
        if (idx == null and cell.v == .val) return cell.v.val;
        if (cell.v == .traced) return trace.readOpt(it, cell, name, idx);
        if (cell.v == .elem and idx == null) {
            const e = cell.v.elem;
            if (e.array.v == .traced) {
                it.traces.shown = name;
                defer it.traces.shown = null;
                return trace.readOpt(it, e.array, e.name, e.index);
            }
            return it.elemValue(e);
        }
        if (idx) |i| return if (cell.v == .arr) elemOrDefault(cell.v.arr, i) else null;
        return if (cell.v == .val) cell.v.val else null;
    }

    /// Writes a variable and gives the result of the command that wrote:
    /// `v`, or the empty string when a write trace unset the variable. Tcl
    /// does the same in TclPtrSetVarIdx (generic/tclVar.c): it returns the
    /// empty object when the Var is undefined after the write traces ran.
    /// `set`, `append`, `lappend`, and `incr` all take this path.
    pub fn setVarResult(it: *Interp, full: []const u8, v: Value) Error!Value {
        it.traces.write_wiped = false;
        try it.setVar(full, v);
        if (it.traces.write_wiped) {
            it.traces.write_wiped = false;
            return Value.empty;
        }
        // A write trace can change the value: Tcl gives the value of the
        // variable after the traces (varPtr->value.objPtr).
        if (it.traces.vars != 0) return it.getVarPlain(full);
        return v;
    }

    /// Writes a variable by its full name ("a" or "a(i)").
    pub fn setVar(it: *Interp, full: []const u8, v: Value) Error!void {
        it.dropElem();
        const name, const idx = splitName(full);
        const cell = if (std.mem.indexOf(u8, name, "::") == null)
            (try it.findVar(it.frame, name, true)).?
        else if (try it.findVar(it.frame, name, false)) |c| c else blk: {
            if (!it.parentNsExists(name)) return it.failWords(&.{ "TCL", "LOOKUP", "VARNAME", name }, "can't set \"{s}\": parent namespace doesn't exist", .{full});
            break :blk (try it.findVar(it.frame, name, true)).?;
        };
        if (idx == null and cell.plainStore()) {
            cell.v = .{ .val = v };
            return;
        }
        if (cell.v == .traced) return trace.write(it, cell, name, idx, v);
        if (cell.v == .dead) {
            const what = if (cell.v.dead == .namespace) "variable in deleted namespace" else "element in deleted array";
            if (idx != null) return it.failWords(&.{ "TCL", "LOOKUP", "VARNAME", name }, "can't set \"{s}\": upvar refers to {s}", .{ full, what });
            return it.failWords(&.{ "TCL", "WRITE", "VARNAME" }, "can't set \"{s}\": upvar refers to {s}", .{ full, what });
        }
        if (cell.v == .elem) {
            if (idx != null) return it.failWords(&.{ "TCL", "LOOKUP", "VARNAME", name }, "can't set \"{s}\": variable isn't array", .{full});
            return it.writeElemLink(cell.v.elem, v, name);
        }
        if (idx) |i| {
            switch (cell.v) {
                .undef => {
                    const m = try newArray(it.alloc());
                    cell.v = .{ .arr = m };
                },
                .arr => {},
                else => return it.failWords(&.{ "TCL", "LOOKUP", "VARNAME", name }, "can't set \"{s}\": variable isn't array", .{full}),
            }
            const gop = try cell.v.arr.getOrPut(it.alloc(), i);
            if (!gop.found_existing) gop.key_ptr.* = try it.alloc().dupe(u8, i);
            gop.value_ptr.* = v;
            return;
        }
        if (cell.v == .arr) return it.fail("can't set \"{s}\": variable is array", .{full});
        cell.v = .{ .val = v };
    }

    /// True when the namespace of a new qualified variable exists. A
    /// relative name is below the current namespace.
    pub fn parentNsExists(it: *Interp, name: []const u8) bool {
        const at = std.mem.lastIndexOf(u8, name, "::") orelse return true;
        var space = std.mem.trimEnd(u8, name[0..at], ":");
        if (std.mem.startsWith(u8, name, "::")) {
            space = std.mem.trimStart(u8, space, ":");
            return space.len == 0 or it.namespaces.contains(space);
        }
        // A relative name makes its variable below the current namespace
        // only: the fall-back to the global namespace is for a lookup, not
        // for a new variable (TclLookupSimpleVar of tclVar.c, Tcl 8.6.16:
        // TclGetNamespaceForQualName gives varNsPtr from the current
        // namespace).
        if (it.ns.len == 0) return it.namespaces.contains(space);
        var buf: [512]u8 = undefined;
        const full = std.fmt.bufPrint(&buf, "{s}::{s}", .{ it.ns, space }) catch return true;
        return it.namespaces.contains(full);
    }

    /// Removes a variable. Returns false when there is none.
    /// Makes `name` in the current proc frame a link to `target`, a cell
    /// that `pinCell` counts, when `name` is a local of the frame with no
    /// value. The link has no count of its own: `next_free` of the link
    /// cell is `&uncounted`, so the end of the frame and `relink` do not
    /// take it out of the count. False when the frame needs the general
    /// path, `linkVar`.
    pub fn linkFast(it: *Interp, name: []const u8, target: *Var) bool {
        const f = it.frame;
        if (f.ns != null or f == &it.global or target.v == .elem) return false;
        // The declared variables that wait in another frame (`oo.flushLazy`)
        // do not change this frame. A frame of a method links its bound
        // names before its own names wait.
        if (comptime features.on("oo")) if (it.lazy_links != 0 and @import("oo.zig").lazyPending(it, f)) return false;
        if (name.len == 0 or name[name.len - 1] == ')' or std.mem.indexOfScalar(u8, name, ':') != null) return false;
        const i = f.find(it.alloc(), name) orelse return false;
        const cell = f.vars.items[i].cell;
        if (cell.v != .undef) return false;
        cell.v = .{ .link = target };
        cell.next_free = &uncounted;
        return true;
    }

    /// Counts one link to `cell` for its owner, as the cells of an
    /// object (`oo.Object.cells`): an unset then keeps its global entry.
    pub fn pinCell(it: *Interp, cell: *Var) Allocator.Error!void {
        try it.noteLink(null, cell);
    }

    /// Takes the count of `pinCell` away.
    pub fn unpinCell(it: *Interp, cell: *Var) void {
        it.dropLink(cell);
    }

    /// Counts a link to `target` from a cell of the frame `f`.
    fn noteLink(it: *Interp, f: ?*Frame, target: *Var) Allocator.Error!void {
        if (f) |fr| fr.links = true;
        const gop = try it.var_links.getOrPut(it.alloc(), target);
        if (!gop.found_existing) {
            gop.value_ptr.* = 1;
            return;
        }
        if (gop.value_ptr.* == 0) it.var_link_zeros -= 1;
        gop.value_ptr.* += 1;
    }

    /// Makes the cell `cell` of the frame `f` a link to `target`.
    fn relink(it: *Interp, f: *Frame, cell: *Var, target: *Var) Allocator.Error!void {
        if (cell.v == .link and cell.next_free != &uncounted) it.dropLink(cell.v.link);
        cell.v = .{ .link = target };
        cell.next_free = null;
        try it.noteLink(f, target);
    }

    fn dropLink(it: *Interp, target: *Var) void {
        const n = it.var_links.getPtr(target) orelse return;
        if (n.* == 0) return;
        n.* -= 1;
        if (n.* != 0) return;
        // The entry stays with the count 0, so the next link of the same
        // cell, as at each call of a method or a proc with `global`, finds
        // it. A remove at each end of a call left a tombstone, and the
        // tombstones filled the table: each lookup probed most of it.
        // When half of the entries are 0, they go, and a rehash takes the
        // tombstones out.
        it.var_link_zeros += 1;
        if (it.var_link_zeros < 64 or it.var_link_zeros * 2 < it.var_links.count()) return;
        var keys: std.ArrayList(*Var) = .empty;
        defer keys.deinit(it.counter.child);
        var e = it.var_links.iterator();
        while (e.next()) |kv| if (kv.value_ptr.* == 0) keys.append(it.counter.child, kv.key_ptr.*) catch return;
        for (keys.items) |k| _ = it.var_links.remove(k);
        it.var_links.rehash(std.hash_map.AutoContext(*Var){});
        it.var_link_zeros = 0;
    }

    /// True when a link names the cell `cell`.
    fn linked(it: *Interp, cell: *Var) bool {
        return (it.var_links.get(cell) orelse 0) != 0;
    }

    /// Takes the links of the cells of a frame that ends out of the
    /// count.
    noinline fn frameLinksGone(it: *Interp, f: *Frame) void {
        for (f.vars.items) |e| if (e.cell.v == .link and e.cell.next_free != &uncounted) it.dropLink(e.cell.v.link);
        f.links = false;
    }

    /// Counts again the links that live after `compact`: those of the
    /// global frame and the element links.
    pub fn countLinks(it: *Interp) Allocator.Error!void {
        it.var_links = .empty;
        it.var_link_zeros = 0;
        it.global.links = false;
        for (it.global.vars.items) |e| if (e.cell.v == .link) try it.noteLink(&it.global, e.cell.v.link);
        for (it.elem_list.items) |e| try it.noteLink(null, e.array);
    }

    /// Removes the entry of the global variable `name` after its unset,
    /// so that a script that makes and unsets many names keeps no memory
    /// for each one (ztcl#2460). The entry stays when a link or a
    /// declaration still names it, or when `name` does not name the
    /// entry of `cell` itself.
    fn dropGlobal(it: *Interp, name: []const u8, cell: *Var) Allocator.Error!void {
        if (it.var_links_lost or it.linked(cell)) return;
        const full = if (std.mem.startsWith(u8, name, "::"))
            std.mem.trimStart(u8, name, ":")
        else if (it.frame == &it.global and std.mem.indexOf(u8, name, "::") == null)
            name
        else
            return;
        if (it.declared.contains(full)) return;
        const g = &it.global;
        const i = g.find(it.alloc(), full) orelse return;
        if (g.vars.items[i].cell != cell) return;
        it.ns_index.varGone(g.vars.items[i].name);
        it.removeGlobalAt(i);
        it.global_drops +%= 1;
    }

    /// Removes the entry `i` of the global frame: the last entry takes
    /// its place.
    pub fn removeGlobalAt(it: *Interp, i: usize) void {
        const g = &it.global;
        const last = g.vars.items.len - 1;
        if (g.indexed != 0) {
            if (g.index.remove(g.vars.items[i].name)) g.tidy();
            if (i != last) {
                const moved = g.vars.items[last].name;
                if (last < g.indexed) {
                    if (g.index.getPtr(moved)) |p| p.* = @intCast(i);
                } else if (i < g.indexed) {
                    g.index.put(it.alloc(), moved, @intCast(i)) catch g.dropIndex();
                }
            }
            if (g.indexed != 0 and last < g.indexed) g.indexed -= 1;
        }
        _ = g.vars.swapRemove(i);
    }

    pub fn unsetVar(it: *Interp, full: []const u8) Error!bool {
        it.dropElem();
        const name, const idx = splitName(full);
        const cell = try it.findVar(it.frame, name, false) orelse return false;
        if (cell.v == .traced) return trace.unset(it, cell, name, idx);
        if (cell.v == .elem) {
            const e = cell.v.elem;
            if (e.array.v == .traced) {
                it.traces.shown = name;
                defer it.traces.shown = null;
                return trace.unset(it, e.array, e.name, e.index);
            }
            return e.array.v == .arr and e.array.v.arr.orderedRemove(e.index);
        }
        if (idx) |i| {
            if (cell.v != .arr) return false;
            return cell.v.arr.orderedRemove(i);
        }
        if (cell.v == .undef) return false;
        if (cell.v == .arr) it.arrayGone(cell);
        cell.v = .undef;
        // A declared variable that `unset` removes is no longer declared.
        _ = it.declared.swapRemove(name);
        if (it.ns.len > 0) _ = it.declared.swapRemove(try it.qualify(name));
        try it.dropGlobal(name, cell);
        return true;
    }

    fn elemValue(it: *Interp, e: *ElemLink) Error!?Value {
        it.dropElem();
        if (e.dead) return null;
        return switch (e.array.v) {
            .arr => |m| elemOrDefault(m, e.index),
            .traced => |t| if (t.inner == .arr) elemOrDefault(t.inner.arr, e.index) else null,
            else => null,
        };
    }

    fn readElemLink(it: *Interp, e: *ElemLink, local: []const u8) Error!Value {
        it.dropElem();
        if (e.dead) return it.readFail(.lookup, local, "can't read \"{s}\": no such variable", .{local});
        if (e.array.v == .traced) {
            it.traces.shown = local;
            defer it.traces.shown = null;
            return trace.read(it, e.array, e.name, e.index);
        }
        if (e.array.v == .arr) {
            if (elemOrDefault(e.array.v.arr, e.index)) |v| return v;
        }
        // The link is a variable of its own: Tcl names the local name.
        return it.readFail(.lookup, local, "can't read \"{s}\": no such variable", .{local});
    }

    fn writeElemLink(it: *Interp, e: *ElemLink, v: Value, local: []const u8) Error!void {
        it.dropElem();
        if (e.dead) return it.failWords(&.{ "TCL", "WRITE", "VARNAME" }, "can't set \"{s}\": upvar refers to element in deleted array", .{local});
        const cell = e.array;
        if (cell.v == .traced) {
            it.traces.shown = local;
            defer it.traces.shown = null;
            return trace.write(it, cell, e.name, e.index, v);
        }
        if (cell.v == .undef) {
            const m = try newArray(it.alloc());
            cell.v = .{ .arr = m };
        }
        if (cell.v != .arr) return it.failWords(&.{ "TCL", "LOOKUP", "VARNAME", e.name }, "can't set \"{s}({s})\": variable isn't array", .{ e.name, e.index });
        const gop = try cell.v.arr.getOrPut(it.alloc(), e.index);
        if (!gop.found_existing) gop.key_ptr.* = try it.alloc().dupe(u8, e.index);
        gop.value_ptr.* = v;
    }

    /// Marks dead each link to an element of the array `cell`, which
    /// goes away.
    pub fn arrayGone(it: *Interp, cell: *Var) void {
        var k: usize = 0;
        while (k < it.elem_list.items.len) {
            const e = it.elem_list.items[k];
            if (e.array != cell) {
                k += 1;
                continue;
            }
            e.dead = true;
            _ = it.elem_list.swapRemove(k);
        }
    }

    /// The links to array elements of the frame `f` end with it. An
    /// array that has no value yet becomes an empty array, as the array
    /// that a link to an element makes in Tcl.
    fn elemLinksGone(it: *Interp, f: *Frame) void {
        for (f.vars.items) |e| {
            const c = if (e.cell.v == .link) e.cell.v.link else e.cell;
            if (c.v != .elem) continue;
            const link = c.v.elem;
            // The variable of a deeper frame that linked to the same cell
            // ends first: the link counts until the frame that made it
            // ends (ztcl#2459).
            if (link.owner != f) continue;
            link.owner = null;
            it.traces.vars -= 1;
            // The inline forms check the count once for each epoch.
            it.epoch += 1;
            const at = std.mem.indexOfScalar(*ElemLink, it.elem_list.items, link) orelse continue;
            _ = it.elem_list.swapRemove(at);
            if (link.array.v == .undef) {
                const m = newArray(it.alloc()) catch continue;
                link.array.v = .{ .arr = m };
            }
        }
    }

    /// Makes a cell that links to an element of an array.
    pub fn elemCell(it: *Interp, array: *Var, name: []const u8, index: []const u8) Allocator.Error!*Var {
        it.dropElem();
        const e = try it.alloc().create(ElemLink);
        e.* = .{ .array = array, .name = try it.alloc().dupe(u8, name), .index = try it.alloc().dupe(u8, index), .owner = if (it.frame == &it.global or it.frame.ns != null) null else it.frame };
        // An element link is never taken out of the count.
        try it.noteLink(null, array);
        const c = try it.newCell();
        c.v = .{ .elem = e };
        try it.elem_list.append(it.alloc(), e);
        // The count also turns the inline stores off for element links.
        it.traces.vars += 1;
        it.epoch += 1;
        return c;
    }

    /// A level as Tcl reads an int: any form of `value.parseInt` within
    /// 32 bits, signed or unsigned, taken as a signed 32-bit number, so
    /// -0xffffffff is 1.
    fn levelInt(text: []const u8) ?i64 {
        const n = value.parseIntStrict(text) orelse return null;
        if (n < -0xffffffff or n > 0xffffffff) return null;
        return @as(i32, @bitCast(@as(u32, @truncate(@as(u64, @bitCast(n))))));
    }

    /// The error of a level word that names no frame.
    fn badLevel(it: *Interp, spec: []const u8) Error {
        const code = try value.newList(it.alloc(), &.{ .{ .str = "TCL" }, .{ .str = "LOOKUP" }, .{ .str = "LEVEL" }, .{ .str = spec } });
        return it.failCode(try it.str(code), "bad level \"{s}\"", .{spec});
    }

    /// The frame at a level word of `uplevel` and `upvar` ("1", "#0").
    /// Returns null when the word is not a level.
    /// `frameAt` of a value. A level that is an integer in range, such as
    /// the literal 1 of `upvar 1 x y`, needs no string form: a call of
    /// such a proc made a string "1" at each call (ztcl#2469).
    pub fn frameAtValue(it: *Interp, v: Value) Error!?*Frame {
        if (v == .int and v.int >= 0 and v.int <= it.frame.level) {
            const target = it.frame.level - @as(u32, @intCast(v.int));
            var f = it.frame;
            while (f.level > target) f = f.parent.?;
            return f;
        }
        return it.frameAt(try it.str(v));
    }

    pub fn frameAt(it: *Interp, spec: []const u8) Error!?*Frame {
        var target: u32 = undefined;
        if (it.tcl9()) {
            // TclObjGetFrame (tclProc.c, Tcl 9.1): a level is an int in 32
            // bits, with no wrap, and a number that is no level is bad.
            if (spec.len > 0 and spec[0] == '#') {
                const n = value.parseIntStrict(spec[1..]) orelse return it.badLevel(spec);
                if (n < 0 or n > it.frame.level) return it.badLevel(spec);
                target = @intCast(n);
            } else if (value.parseIntStrict(spec)) |up| {
                if (up < 0 or up > it.frame.level) return it.badLevel(spec);
                target = it.frame.level - @as(u32, @intCast(up));
            } else return null;
            var f9 = it.frame;
            while (f9.level > target) f9 = f9.parent.?;
            return f9;
        }
        if (spec.len > 0 and spec[0] == '#') {
            const n = levelInt(spec[1..]) orelse return it.badLevel(spec);
            if (n < 0 or n > it.frame.level) return it.badLevel(spec);
            target = @intCast(n);
        } else if (levelInt(spec)) |up| {
            // A negative number is not a level: it is the first word of
            // the script, unless it starts with a digit (0xffffffff).
            if (up < 0) return if (std.ascii.isDigit(spec[0])) it.badLevel(spec) else null;
            if (up > it.frame.level) return it.badLevel(spec);
            target = it.frame.level - @as(u32, @intCast(up));
        } else if (spec.len > 0 and std.ascii.isDigit(spec[0])) {
            // A word that starts with a digit is a level, as in Tcl.
            return it.badLevel(spec);
        } else return null;
        var f = it.frame;
        while (f.level > target) f = f.parent.?;
        return f;
    }
};

/// True for a type that `{s}` prints as its bytes: a slice or an array
/// of u8, or a pointer to an array of u8.
fn isText(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .pointer => |p| switch (p.size) {
            .slice => p.child == u8,
            .one => switch (@typeInfo(p.child)) {
                .array => |a| a.child == u8,
                else => false,
            },
            else => false,
        },
        else => false,
    };
}

/// The pieces of `fmt` around its places, with `{{` and `}}` as one
/// brace, when each place is `{s}` and each argument is text; null for
/// any other format. A message of N places has N + 1 pieces.
fn textPieces(comptime fmt: []const u8, comptime Args: type) ?[]const []const u8 {
    comptime {
        const info = @typeInfo(Args);
        if (info != .@"struct" or !info.@"struct".is_tuple) return null;
        for (info.@"struct".field_types) |T| if (!isText(T)) return null;
        @setEvalBranchQuota(20 * fmt.len + 1000);
        var pieces: []const []const u8 = &.{};
        var cur: []const u8 = "";
        var i: usize = 0;
        while (i < fmt.len) {
            const c = fmt[i];
            if (c == '{' and i + 1 < fmt.len and fmt[i + 1] == '{') {
                cur = cur ++ "{";
                i += 2;
            } else if (c == '}' and i + 1 < fmt.len and fmt[i + 1] == '}') {
                cur = cur ++ "}";
                i += 2;
            } else if (c == '{') {
                if (i + 2 >= fmt.len or fmt[i + 1] != 's' or fmt[i + 2] != '}') return null;
                pieces = pieces ++ [_][]const u8{cur};
                cur = "";
                i += 3;
            } else if (c == '}') {
                return null;
            } else {
                cur = cur ++ fmt[i .. i + 1];
                i += 1;
            }
        }
        pieces = pieces ++ [_][]const u8{cur};
        if (pieces.len != info.@"struct".field_types.len + 1) return null;
        const out = pieces[0..pieces.len].*;
        return &out;
    }
}

/// True when a command of `s` is `for`, `while`, `foreach`, or `lmap`
/// with a literal name: the compiler gives it a loop of bytecode.
fn hasTopLoop(s: *const parse.Script) bool {
    for (s.cmds) |*cmd| {
        if (cmd.words.len == 0 or cmd.words[0].kind != .lit or cmd.words[0].kind.lit != .str) continue;
        const n = cmd.words[0].kind.lit.str;
        for ([_][]const u8{ "for", "while", "foreach", "lmap" }) |l| if (std.mem.eql(u8, n, l)) return true;
    }
    return false;
}
