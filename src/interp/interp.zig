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
const setup_part = @import("setup.zig");
const limits_part = @import("limits.zig");
pub const mem_message = limits_part.mem_message;
const errors_part = @import("errors.zig");
const convert_part = @import("convert.zig");
const scripts_part = @import("scripts.zig");
const eval_part = @import("eval.zig");
const resolve_part = @import("resolve.zig");
const call_part = @import("call.zig");
const procs_part = @import("procs.zig");
const vars_part = @import("vars.zig");
const links_part = @import("links.zig");
const commands_mod = @import("commands.zig");
pub const Commands = commands_mod.Commands;
pub const ShadowSeen = commands_mod.ShadowSeen;
pub const Output = commands_mod.Output;
pub const Above = commands_mod.Above;
const counting_mod = @import("counting.zig");
pub const Counting = counting_mod.Counting;
const state_mod = @import("state.zig");
pub const SoftChans = state_mod.SoftChans;
pub const caps_mod = state_mod.caps_mod;
pub const TclVersion = state_mod.TclVersion;
pub const Capability = state_mod.Capability;
pub const on_free = state_mod.on_free;
pub const chan_supported = state_mod.chan_supported;
pub const crypto_on = state_mod.crypto_on;
pub const sqlite_on = state_mod.sqlite_on;
pub const fs_supported = state_mod.fs_supported;
pub const exec_supported = state_mod.exec_supported;
pub const cext_mod = state_mod.cext_mod;
pub const FsState = state_mod.FsState;
pub const ProcHost = state_mod.ProcHost;
pub const ProcState = state_mod.ProcState;
pub const ChanState = state_mod.ChanState;
pub const ReturnCode = state_mod.ReturnCode;
pub const list_cache_bits = state_mod.list_cache_bits;
pub const list_cache_size = state_mod.list_cache_size;
pub const list_cache_min = state_mod.list_cache_min;
pub const ParseCache = state_mod.ParseCache;
pub const ListCache = state_mod.ListCache;
pub const SubstCache = state_mod.SubstCache;
pub const text_cache_size = state_mod.text_cache_size;
pub const text_cache_bytes = state_mod.text_cache_bytes;
pub const text_cache_max = state_mod.text_cache_max;
pub const TextCacheEntry = state_mod.TextCacheEntry;
pub const host_margin = state_mod.host_margin;
pub const Gc = state_mod.Gc;
pub const RandomHost = state_mod.RandomHost;
pub const Hosts = state_mod.Hosts;
pub const Traces = state_mod.Traces;
pub const Caches = state_mod.Caches;
pub const Err = state_mod.Err;
test {
    _ = setup_part;
    _ = limits_part;
    _ = errors_part;
    _ = convert_part;
    _ = scripts_part;
    _ = eval_part;
    _ = resolve_part;
    _ = call_part;
    _ = procs_part;
    _ = vars_part;
    _ = links_part;
    _ = commands_mod;
    _ = counting_mod;
    _ = state_mod;
}
/// The process code of the target: `proc_windows.zig` on Windows.
const proc_mod = if (@import("builtin").os.tag == .windows) @import("../proc_windows.zig") else @import("../proc.zig");
const pty_mod = if (@import("builtin").os.tag == .windows) @import("../pty_windows.zig") else @import("../pty.zig");
const Allocator = std.mem.Allocator;
const value = @import("../value.zig");
const expr = @import("../expr.zig");
const cmds = @import("../cmds.zig");
const builtinens = @import("../builtinens.zig");
const vm = @import("../vm.zig");
const aot = @import("../wasm_aot/rt.zig");
const jit_mod = @import("../jit.zig");
const thread_mod = @import("../thread.zig");
const trace = @import("../trace.zig");
const ns_mod = @import("../ns.zig");
const coro = @import("../coro.zig");
const infoframe = @import("../infoframe.zig");
const features = @import("../features.zig");
const Heap = @import("../heap.zig").Heap;
const gc = @import("../gc.zig");

/// True in a build with `-Dcheck-caches`: each hit of a call-site cache
/// is checked against a fresh lookup (docs/dev/design.md, the table of
/// caches).
pub const check_caches = @hasDecl(@import("build_options"), "check_caches") and @import("build_options").check_caches;
pub const Value = value.Value;

/// The return codes of Tcl other than "ok". The result of the
/// interpreter holds the error message or the returned value.
pub const Error = error{ OutOfMemory, TclError, TclReturn, TclBreak, TclContinue, TclCustom };

// The compiled form and the parser (`parse.zig`).
const parse = @import("../parse.zig");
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

/// The elements of an array in the order of their first set. The map
/// keeps the hash of each name, in the form of `heap.hashWord`.
pub const ArrayMap = std.array_hash_map.Custom([]const u8, Value, NameContext, true);

const NameContext = struct {
    pub fn hash(_: NameContext, s: []const u8) u32 {
        return @import("../heap.zig").hashWord(std.array_hash_map.hashString(s));
    }
    pub fn eql(_: NameContext, a: []const u8, b: []const u8, _: usize) bool {
        return std.mem.eql(u8, a, b);
    }
};

/// The block of an array: the elements, and the value of `array default`
/// (Tcl 9.1, TIP 508). Each `*ArrayMap` of a cell points at `map` of a
/// box, so the default is in the same block and the collector frees the
/// two together. Make each array with `newArray`.
pub const ArrayBox = struct {
    map: ArrayMap = .empty,
    default: ?Value = null,
};

/// Sets the element `name` of `m`. A new element owns a copy of its name. When
/// there is no memory for the copy, the element leaves the table again, as a
/// later walk of the array would read its undefined value (#2613).
pub fn setElem(m: *ArrayMap, a: Allocator, name: []const u8, v: Value) Allocator.Error!void {
    const gop = try m.getOrPut(a, name);
    if (!gop.found_existing) {
        errdefer _ = m.pop();
        gop.key_ptr.* = try a.dupe(u8, name);
    }
    gop.value_ptr.* = v;
}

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
            .elem => |e| !e.dead and switch (e.array.v) {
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
    const heap = @import("../heap.zig");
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
    const heap = @import("../heap.zig");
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
            .big => |b| .{ .tag = 7, .a = @intFromPtr(b), .b = 0 },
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

    pub noinline fn dropIndex(f: *Frame) void {
        @branchHint(.cold);
        f.index.clearRetainingCapacity();
        f.indexed = 0;
        f.removed = 0;
    }

    /// Rehashes `index` when the tombstones of removed names fill half
    /// of its free slots.
    pub fn tidy(f: *Frame) void {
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
    /// A template of `proctmpl.zig`, which no interp writes, and the next
    /// template of its hash.
    template: bool = false,
    next_template: ?*Proc = null,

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
    /// True while the traces of a rename run: the old name is then a second
    /// key, which a delete removes. It is no import, so a `proc` with the
    /// new name leaves it.
    renaming: bool = false,
    /// True once the delete of the command started (`cmds.endCommand`).
    dying: bool = false,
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
    if (fetchGone(m, key) == null) return false;
    removed.* +|= 1;
    const room = m.capacity() - m.count();
    if (removed.* < room / 2) return true;
    m.rehash(std.hash_map.StringContext{});
    removed.* = 0;
    return true;
}

/// Takes `key` out of the map `m`, and gives its key and its value. The map
/// of the standard library leaves the old words in the slot, and the
/// collector reads the whole map: they kept the value, and all that it
/// holds, until a new key took the slot. So this writes zeros there.
pub fn fetchGone(m: anytype, key: anytype) ?@TypeOf(m.*).KV {
    const e = m.getEntry(key) orelse return null;
    const kv: @TypeOf(m.*).KV = .{ .key = e.key_ptr.*, .value = e.value_ptr.* };
    m.removeByPtr(e.key_ptr);
    for ([2][]u8{ std.mem.asBytes(e.key_ptr), std.mem.asBytes(e.value_ptr) }) |b| {
        for (b) |*p| @as(*volatile u8, p).* = 0;
    }
    return kv;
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

/// Counts the bytes that the arena holds from the allocator of the
/// embedder. The memory limit of the interpreter reads the count.
/// The limit of the nesting of scripts in scripts of a new interp.
pub const default_max_nest: u32 = 2000;

/// The namespace state of an interpreter, except the current namespace
/// (ztcl#1638).
pub const Spaces = struct {
    /// The record of each namespace but the global one, by full name.
    names: std.StringArrayHashMapUnmanaged(*ns_mod.Namespace) = .empty,
    /// The count of the namespaces that were made (`Namespace.Mark.order`).
    made: u63 = 0,
    /// The record of the global namespace, which `names` does not
    /// have (`nsRecord`).
    global: ns_mod.Namespace = .{ .name = "", .parent = null },
    /// The count of the records with a `namespace path`.
    path_count: u32 = 0,
    /// The count of these paths that name the global namespace.
    global_paths: u32 = 0,
    /// The members of each namespace, for the fast path of `namespace
    /// delete` (`ns.NsIndex`).
    index: ns_mod.NsIndex = .{},
    /// The count of `namespace delete`.
    deletes: u64 = 0,
    /// Set for one lookup: the call of the target of an alias, which
    /// takes the unknown handler of the global namespace (TCL_EVAL_INVOKE).
    unknown_global: bool = false,
    unknown_depth: u32 = 0,
    /// The namespaces that `namespace delete` ended while they ran: their
    /// variables go when the script leaves them (`nsended.leftDying`).
    dying: std.ArrayListUnmanaged(ns_mod.Dying) = .empty,
    /// True when a change of the namespace or the end of a frame can end a
    /// namespace of `dying`. False when a coroutine that waits holds each.
    leaving: bool = false,
    /// The namespace that `namespace delete` deletes while it runs, while
    /// the delete traces of its commands run, or empty. `namespace which`
    /// does not find its commands (trace-34.5).
    hidden: []const u8 = "",
};

pub const Interp = struct {
    counter: Counting,
    /// The heap of this interpreter when it is the root of a tree.
    /// The heap of a root, out of the record: a child uses the heap of
    /// its root and has none.
    own_heap: ?*Heap = null,
    /// A child that `interp create` makes gets a heap of its own, with
    /// an exact memory count (ztcl#2569). A child has the flag of its
    /// parent. Only the embedder sets it.
    child_own_heap: bool = false,
    /// The heap that holds the values of this interpreter. A child
    /// shares the heap of its parent, so a pointer between the two
    /// interpreters keeps its target alive.
    heap: *Heap,
    /// The count of the memory of a child in the heap of its tree
    /// (`Heap.addOwner`). Null for the root. A pointer keeps the offsets
    /// of the fields that the JIT reads small.
    mem_own: ?*@import("../heap.zig").Owner = null,
    /// The address of the native stack at the first call into this child
    /// that still runs (`interplimit.strayBytes`).
    entry_sp: usize = 0,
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
    /// The links that ended on a cell with no value since the last sweep:
    /// each can leave an entry of the global frame that nothing names
    /// (`links.sweepGlobals`). A count can be too high.
    var_link_strays: u32 = 0,
    /// The frames that calls can use again, linked by `next_free`.
    free_frames: ?*Frame = null,
    /// The level of the frame of the last `scrubCall`. `scrubMark` sets it
    /// to `scrub_all`. A call that ends in a frame of a lower level
    /// (`scrubEnd`) has more old words on the native stack.
    scrub_level: u32 = 0,
    /// Counts the calls of `scrubMark` and of `scrubCall`. A native
    /// command such as `my` runs a body at the level of its caller, or a
    /// child, so `scrub_level` does not show that its frames have old words.
    scrub_count: u32 = 0,
    /// The address of the native stack at the last `scrubCall`.
    scrub_at: usize = 0,
    /// `scrubMark` ran since the last `child.leave` of this child.
    scrub_leave: bool = false,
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
    /// The same for a break, a continue, or another code.
    code_opts: []const Value = &.{},
    /// The current error (`Err`).
    err: Err = .{},
    /// The frame of the caller of the outermost running `uplevel`, or
    /// null. A catch in the frame of an `uplevel` adds "UP" and the count
    /// of levels to `-errorstack`.
    up_from: ?*Frame = null,
    /// The most wall time, in microseconds of the event clock, that one
    /// `vwait` or `update` can wait, or 0 for no limit (ztcl#2556). A
    /// wait past it ends with an error, so the host gets its thread back.
    wait_limit: i64 = 0,
    /// The event clock at which the outermost running wait ends, or 0.
    wait_deadline: i64 = 0,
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
    meter: ?*@import("../meter.zig").Meter = null,
    meter_mark: u64 = 0,
    /// The limits of `interp limit` on this child (`interplimit.zig`).
    limits: ?*@import("../interplimit.zig").Limits = null,
    /// The interpreter that called into this one, for the walk of the
    /// limits of the chain.
    lim_prev: ?*Interp = null,
    /// The units below the floor of a limit: the real count left is
    /// `compute_limit + lim_hold`. Zero with no limit.
    lim_hold: u64 = 0,
    /// `info cmdcount` is `cmd_base` less the real count left while the
    /// interpreter runs. `cmd_saved` keeps the count between calls.
    cmd_base: u64 = std.math.maxInt(u64),
    /// True in an eval with limits of the embedder on the interpreter
    /// itself (`interplimit.enterSelf`).
    self_limited: bool = false,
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
    meters: ?*@import("../meter.zig").Registry = null,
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
    /// The length of the words of that unwind in `cancel_buf`, or null.
    unwind_len: ?u16 = null,
    /// In the root interpreter: the interpreters of its tree that run a
    /// call of another one (`child.enter`), the last one first, and the
    /// lock of this list. A cancel from another thread reads the list, so
    /// an interpreter leaves it before it can be freed.
    run_lock: std.atomic.Mutex = .unlocked,
    running: ?*Interp = null,
    run_next: ?*Interp = null,
    run_listed: bool = false,
    /// A cancel can wait in idle interpreters below this one, from
    /// `interp cancel` (`limits.cancelIdleBelow`).
    kids_canceled: bool = false,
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
    /// The full name of the command of a call of words (`callWordsLookup`),
    /// with the words of that call: a native command with data, such as
    /// `my` of an object, finds itself here when the first word of a
    /// coroutine resolves in another namespace than the frame (ztcl#2599).
    word_call: ?struct { name: []const u8, argv: [*]const Value } = null,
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
    /// The seed of `rand()` (`expr.nextRand`). The first `rand()` before
    /// any `srand` takes a seed from the entropy of the host, where Tcl
    /// seeds from the clock (#2116). `expr.setSeed` fixes it, for tests.
    /// A host with no entropy keeps the seed 1.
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
    noise_seed: u32 = @import("../noise.zig").default_seed,
    /// Data of the embedder (for example the point of a point proc).
    /// Called first in `deinit`, while the interpreter still works: an
    /// embedder frees the data of `user` that belongs to this
    /// interpreter, such as the Tk app of a child interpreter. A child
    /// starts with no hook.
    on_deinit: ?*const fn (it: *Interp) void = null,
    user: ?*anyopaque = null,
    /// The point procs. `point.install` sets it.
    points: ?*@import("../point.zig").State = null,
    /// The current namespace: its full name with no leading "::". The
    /// global namespace is "". Each name has one address (`internNs`).
    /// Change it only with `setNs`.
    ns: []const u8 = "",
    /// The namespaces of the interpreter, except the current one (`Spaces`, #1638).
    spaces: Spaces = .{},
    /// The cells that `variable` declared with no value. An unset takes the
    /// mark away, also through a link or another form of the name. An unset
    /// variable keeps its cell in the global frame, so these names tell
    /// a declared variable (which exists in Tcl) from one that `unset`
    /// removed (which does not) in the lookups of `liveGlobal`.
    declared: std.AutoArrayHashMapUnmanaged(*Var, void) = .empty,
    /// The count of global entries that `dropGlobal` removed. A cache of
    /// a global cell, such as the links of an object, is valid only while
    /// this count stays the same.
    global_drops: u32 = 0,
    /// The namespace of the object that `oo` destroys now, while it
    /// deletes the namespace, or "".
    object_ns_ending: []const u8 = "",
    /// An alias can have a name that is not its token, after a `rename`,
    /// an `interp hide`, or an `interp expose`. It never goes back to
    /// false. `findAlias` of `child.zig` reads it.
    alias_moved: bool = false,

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
    /// The coroutines that did not end, linked by `next_live`.
    coro_live: ?*coro.Coro = null,
    /// The count of the frames of waiting coroutines for the hash of each
    /// namespace name (`coro.holdSpaces`), and true when it is not complete.
    coro_spaces: std.AutoHashMapUnmanaged(u64, u32) = .empty,
    coro_uncounted: bool = false,
    /// The coroutines that started to wait after the last count.
    coro_new: std.ArrayListUnmanaged(*coro.Coro) = .empty,
    /// The count of `zlib stream` commands made in this interpreter: it names them.
    zlib_streams: u32 = 0,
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
    clock: @import("../clock.zig").State = .{},
    /// The channels of the embedder outside `chan.zig`, such as the
    /// channels in memory of `wasmfiles.zig`. Null: none.
    soft_chans: ?*const SoftChans = null,
    /// True: `dde servername` needs `-handler`, so no script of another
    /// program runs as it is.
    dde_strict: bool = false,
    /// True once `load {} Dde` made the command `dde` here.
    dde_loaded: bool = false,
    device: ?*@import("../device.zig").State = null,
    /// The templates and the partials of `ztcl::template` (template/render.zig).
    template: ?*@import("../template/render.zig").State = null,
    vm_state: ?*anyopaque = null,
    /// The `ztcl` program of the child process of an isolated thread (ztcl#209):
    /// a `ztcl` program that takes `--iso-fd N`. The CLI sets it to itself.
    iso_runner: ?[]const u8 = null,
    /// A starter of the child in place of the `ztcl` program, for tests.
    iso_spawn: ?@import("../isothread.zig").Spawner = null,
    /// The event loop that this interpreter shares with its parent.
    events: ?*@import("../event.zig").State = null,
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
    enc_tables: std.StringHashMapUnmanaged(@import("../enc.zig").Encoding) = .empty,
    /// The command prefix of `interp bgerror`, or null for the default.
    bg_handler: ?[]const u8 = null,
    /// True when the environment of `exec` came from `host_env`: the
    /// programs get the array `env` (`programEnv`) while
    /// `exec_host.env` is still `host_env`.
    exec_env_array: bool = false,
    /// The family of the array `env` that the interp is in
    /// (`envshare.zig`), or null.
    env_family: ?*@import("../envshare.zig").Family = null,
    /// The shadow `Tcl_Interp` of C packages (`cext/cext.zig`).
    cext: ?*anyopaque = null,
    execs: ProcState = .{},
    /// The root folder and the channels of the file capabilities.
    fs: FsState = .{},
    /// The watchers of `ztcl::watch`.
    watches: @import("../watch.zig").State = .{},
    /// The zip mounts of `vfs.zig`.
    vfs: @import("../vfs.zig").State = .{},
    chans: ChanState = .{},
    temp_next: u32 = 0,
    /// The state of the `package` command.
    pkg: @import("../pkg.zig").State = .{},
    /// The child interpreters of the `interp` command.
    children: std.StringHashMapUnmanaged(*@import("../child.zig").Child) = .empty,
    /// The shared table of the safe children of this interpreter
    /// (`Commands.base`, #2554): made from the first safe child.
    safe_base: ?*Commands = null,
    /// Each interpreter under this one, also a deleted one that still
    /// runs. Only the root has the list. It lives outside the heap.
    kids: std.ArrayList(*Interp) = .empty,
    /// The values that `hold` keeps. The table lives outside the heap.
    held: Holds = .{},
    /// The state of the collector (src/gc.zig).
    gc: Gc = .{},
    parent: ?*Interp = null,
    /// The templates of the procs of the children of a root, by hash
    /// (`proctmpl.zig`). The table holds them weakly.
    proc_templates: std.AutoHashMapUnmanaged(u64, ?*Proc) = .empty,
    is_safe: bool = false,
    /// The Tcl release that the commands follow. `setTclVersion` changes it.
    tcl: TclVersion = .v8_6,
    /// The count of calls into this interpreter that are running.
    active: u32 = 0,
    /// Deleted while it ran. The last call out of it frees it.
    doomed: bool = false,
    /// `interp delete` took the interpreter out of the children of its
    /// parent while it ran. The end of its last call frees it (`child.reap`).
    cut: bool = false,
    /// The children of this kind that are not free yet. They use this
    /// interpreter, so it stays until they are gone.
    leaving: u32 = 0,
    /// In the root interpreter: the interpreters of its tree that are out of
    /// the children of their parent and not free yet (`child.release`). Each
    /// can still have an alias or a handler into an interpreter that ends.
    apart: ?*Interp = null,
    apart_next: ?*Interp = null,
    is_apart: bool = false,
    /// True from the start of `deinit`: nothing frees the interpreter
    /// again, such as the end of a call that an alias makes into it.
    ending: bool = false,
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
    /// The key that each import key came from (`namespace import`): an
    /// import of `::b::f` into `c` gives "c::f" -> "b::f", also when
    /// `b::f` is an import itself. A `namespace forget` with qualifiers
    /// matches this key, and the delete of a key deletes the imports that
    /// came from it (`ns.dropImportsOf`).
    import_from: std.StringHashMapUnmanaged([]const u8) = .empty,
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
    /// The decoders of the module `ztcl::keys` (`keys/cmd.zig`), or null.
    keys_state: ?*anyopaque = null,
    /// The widgets and the bindings of `tui::` (`tui/cmd.zig`), or null.
    tui_state: ?*anyopaque = null,
    /// The input line that is on the terminal now, or null.
    above: ?Above = null,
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
    /// The live links to array elements, so that the unset of an array
    /// marks its links dead.
    elem_list: std.ArrayListUnmanaged(*ElemLink) = .empty,
    /// True turns the inline forms of the bytecode and the direct forms
    /// off for the life of the interpreter: each command runs its plain
    /// form. A test runs a script both ways and compares (`--no-inline`,
    /// ztcl#1241).
    no_inline: bool = @hasDecl(@import("build_options"), "no_inline") and @import("build_options").no_inline,
    /// The active searches of `array startsearch`.
    searches: std.ArrayList(@import("../extra.zig").Search) = .empty,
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
    observe_slot: @import("../observehook.zig").Slot = .{},
    /// The limits of the threads. The embedder sets them before it turns
    /// the capability `thread` on.
    thread_limits: thread_mod.Limits = .{},

    pub const StrTail = struct { base: usize = 0, end: usize = 0, limit: usize = 0 };
    pub const SliceKey = struct { ptr: usize, len: usize };
    pub const lambda_list_bit: usize = 1 << (@bitSizeOf(usize) - 1);
    /// The bit of a cache key of a text that the parser of Tcl 9.x read:
    /// the parsers of 8.6 and 9.x give other scripts for some texts.
    pub const tcl9_key_bit: usize = 1 << (@bitSizeOf(usize) - 2);

    pub const chunk_size = 16 * 1024;
    pub const first_chunk = 256;

    pub const scrub_bytes = 64 * 1024;

    /// The longest message of a cancel, in bytes.
    pub const cancel_max = 512;

    /// The error of each eval in a deleted interpreter, as in Tcl.
    pub const deleted_text = "attempt to call eval in deleted interpreter";

    /// The bits of `cancel_flags`.
    pub const cancel_bits = struct {
        pub const cancel: u32 = 1;
        pub const unwind: u32 = 2;
        /// A stop of the thread: only the way to the next `safePoint`.
        pub const poke: u32 = 4;
        /// The cancel came from an interpreter above this one.
        pub const inherited: u32 = 8;
        /// A child gave the error of this cancel already.
        pub const passed: u32 = 16;
    };

    // ---- Errors ----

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

    // ---- Evaluation ----

    /// What a top-level eval runs: a compiled script, or the words of
    /// one command.
    pub const TopBody = union(enum) {
        script: *Script,
        words: []const Value,

        pub fn run(b: TopBody, it: *Interp) Error!Value {
            return switch (b) {
                .script => |s| it.evalScript(s),
                .words => |w| it.evalWordsAt(w, null),
            };
        }
    };

    pub const StackMark = struct { chunk: usize, top: usize };

    /// The namespace mark of a site for any namespace and for each
    /// namespace of an object (`siteNs`). No namespace name has these
    /// addresses.
    pub const any_ns: [*]const u8 = @ptrCast(&any_ns_mark);
    pub const obj_ns: [*]const u8 = @ptrCast(&obj_ns_mark);

    // ---- Variables ----

    // setup.zig
    pub const init = setup_part.init;
    pub const initBare = setup_part.initBare;
    pub const initChild = setup_part.initChild;
    pub const initChildOwn = setup_part.initChildOwn;
    pub const reset = setup_part.reset;
    pub const start = setup_part.start;
    pub const startVars = setup_part.startVars;
    pub const setTclVersion = setup_part.setTclVersion;
    pub const provideOO = setup_part.provideOO;
    pub const tcl9 = setup_part.tcl9;
    pub const setVersionVars = setup_part.setVersionVars;
    pub const allow = setup_part.allow;
    pub const deny = setup_part.deny;
    pub const fillEnvArray = setup_part.fillEnvArray;
    pub const programEnv = setup_part.programEnv;
    pub const useProgramEnv = setup_part.useProgramEnv;
    pub const allowCommands = setup_part.allowCommands;
    pub const fs_ok = setup_part.fs_ok;
    pub const deinit = setup_part.deinit;
    pub const enableJit = setup_part.enableJit;
    pub const disableJit = setup_part.disableJit;
    pub const jitState = setup_part.jitState;
    pub const alloc = setup_part.alloc;
    pub const register = setup_part.register;
    pub const addCommand = setup_part.addCommand;
    pub const putCommand = setup_part.putCommand;
    // limits.zig
    pub const setGcStress = limits_part.setGcStress;
    pub const gcCount = limits_part.gcCount;
    pub const collect = limits_part.collect;
    pub const memPoint = limits_part.memPoint;
    pub const observeStep = limits_part.observeStep;
    pub const memPointCold = limits_part.memPointCold;
    pub const scrubBase = limits_part.scrubBase;
    pub const scrubStack = limits_part.scrubStack;
    pub const scrubCall = limits_part.scrubCall;
    pub const scrubEnd = limits_part.scrubEnd;
    pub const scrubMark = limits_part.scrubMark;
    pub const scrubNative = limits_part.scrubNative;
    pub const scrub_all = std.math.maxInt(u32);
    pub const memPointBody = limits_part.memPointBody;
    pub const memError = limits_part.memError;
    pub const stoppedByLimit = limits_part.stoppedByLimit;
    pub const memCheck = limits_part.memCheck;
    pub const markDirect = limits_part.markDirect;
    pub const clearDirect = limits_part.clearDirect;
    pub const takeDirect = limits_part.takeDirect;
    pub const evalBody = limits_part.evalBody;
    pub const takeDropped = limits_part.takeDropped;
    pub const beginProcBody = limits_part.beginProcBody;
    pub const endProcBody = limits_part.endProcBody;
    pub const beginBodies = limits_part.beginBodies;
    pub const moveKept = limits_part.moveKept;
    pub const runBody = limits_part.runBody;
    pub const endBodies = limits_part.endBodies;
    pub const checkMem = limits_part.checkMem;
    pub const hold = limits_part.hold;
    pub const release = limits_part.release;
    pub const addRoot = limits_part.addRoot;
    pub const removeRoot = limits_part.removeRoot;
    pub const freeCaches = limits_part.freeCaches;
    pub const fixedCaches = limits_part.fixedCaches;
    pub const dropFixedCaches = limits_part.dropFixedCaches;
    pub const listCache = limits_part.listCache;
    pub const isRoot = limits_part.isRoot;
    pub const heapRoot = limits_part.heapRoot;
    pub const setRoots = limits_part.setRoots;
    pub const compact = limits_part.compact;
    pub const memUsed = limits_part.memUsed;
    pub const cancelEval = limits_part.cancelEval;
    pub const cancelSelf = limits_part.cancelSelf;
    pub const pokeRunning = limits_part.pokeRunning;
    pub const takeCancel = limits_part.takeCancel;
    pub const cancelPoint = limits_part.cancelPoint;
    pub const uncatchable = limits_part.uncatchable;
    pub const limitOut = limits_part.limitOut;
    pub const spendUnits = limits_part.spendUnits;
    pub const limitFail = limits_part.limitFail;
    pub const takeCanceled = limits_part.takeCanceled;
    pub const overLimit = limits_part.overLimit;
    // errors.zig
    pub const fail = errors_part.fail;
    pub const failCode = errors_part.failCode;
    pub const failJoin = errors_part.failJoin;
    pub const failWord = errors_part.failWord;
    pub const failInt = errors_part.failInt;
    pub const failWords = errors_part.failWords;
    pub const readFail = errors_part.readFail;
    pub const gotText = errors_part.gotText;
    pub const gotTextNumber = errors_part.gotTextNumber;
    pub const wrongArgs = errors_part.wrongArgs;
    pub const channelWord = errors_part.channelWord;
    pub const unexpectedCode = errors_part.unexpectedCode;
    pub const unexpectedResult = errors_part.unexpectedResult;
    pub const unexpected = errors_part.unexpected;
    pub const syntaxScript = errors_part.syntaxScript;
    pub const syntaxError = errors_part.syntaxError;
    pub const limitError = errors_part.limitError;
    pub const noteLine = errors_part.noteLine;
    pub const outerLine = errors_part.outerLine;
    pub const endEvaluation = errors_part.endEvaluation;
    pub const addContext = errors_part.addContext;
    pub const startContext = errors_part.startContext;
    pub const addErrorInfo = errors_part.addErrorInfo;
    pub const addErrorText = errors_part.addErrorText;
    pub const addStep = errors_part.addStep;
    pub const giveOpts = errors_part.giveOpts;
    pub const giveAgain = errors_part.giveAgain;
    pub const finishError = errors_part.finishError;
    // convert.zig
    pub const str = convert_part.str;
    pub const strSlow = convert_part.strSlow;
    pub const listStr = convert_part.listStr;
    pub const list = convert_part.list;
    pub const seriesList = convert_part.seriesList;
    pub const listSlow = convert_part.listSlow;
    pub const parseList = convert_part.parseList;
    pub const listError = convert_part.listError;
    pub const cachedList = convert_part.cachedList;
    pub const makeList = convert_part.makeList;
    pub const int = convert_part.int;
    pub const int86 = convert_part.int86;
    pub const bits64 = convert_part.bits64;
    pub const cInt = convert_part.cInt;
    pub const modeValue = convert_part.modeValue;
    pub const real = convert_part.real;
    // scripts.zig
    pub const textKey = scripts_part.textKey;
    pub const compile = scripts_part.compile;
    pub const commandValue = scripts_part.commandValue;
    pub const commandOfValue = scripts_part.commandOfValue;
    pub const commandScript = scripts_part.commandScript;
    pub const listScript = scripts_part.listScript;
    pub const holdsCommandValue = scripts_part.holdsCommandValue;
    pub const heldScript = scripts_part.heldScript;
    pub const subSite = scripts_part.subSite;
    pub const scriptOf = scripts_part.scriptOf;
    pub const inBracedExpand = scripts_part.inBracedExpand;
    pub const slotScript = scripts_part.slotScript;
    pub const slotOf = scripts_part.slotOf;
    pub const scriptOfValue = scripts_part.scriptOfValue;
    pub const scriptAt = scripts_part.scriptAt;
    pub const scriptOfText = scripts_part.scriptOfText;
    pub const textCacheEvict = scripts_part.textCacheEvict;
    pub const exprOf = scripts_part.exprOf;
    // eval.zig
    pub const eval = eval_part.eval;
    pub const evalFile = eval_part.evalFile;
    pub const scriptLines = eval_part.scriptLines;
    pub const enterFileLevel = eval_part.enterFileLevel;
    pub const leaveLevel = eval_part.leaveLevel;
    pub const markFile = eval_part.markFile;
    pub const customCode = eval_part.customCode;
    pub const evalTop = eval_part.evalTop;
    pub const evalTopWords = eval_part.evalTopWords;
    pub const evalTopBody = eval_part.evalTopBody;
    pub const startTop = eval_part.startTop;
    pub const rootCounter = eval_part.rootCounter;
    pub const evalAllowing = eval_part.evalAllowing;
    pub const evalTopInner = eval_part.evalTopInner;
    pub const checkNative = eval_part.checkNative;
    pub const evalScript = eval_part.evalScript;
    pub const evalDropped = eval_part.evalDropped;
    pub const evalScriptAs = eval_part.evalScriptAs;
    pub const stackMark = eval_part.stackMark;
    pub const stackRelease = eval_part.stackRelease;
    pub const stackAllocPub = eval_part.stackAllocPub;
    pub const stackAlloc = eval_part.stackAlloc;
    pub const stackGrow = eval_part.stackGrow;
    pub const evalCmd = eval_part.evalCmd;
    pub const expandItems = eval_part.expandItems;
    // resolve.zig
    pub const siteNs = resolve_part.siteNs;
    pub const sameNs = resolve_part.sameNs;
    pub const resolve = resolve_part.resolve;
    pub const selfCommand = resolve_part.selfCommand;
    pub const siteCommand = resolve_part.siteCommand;
    pub const freshCommand = resolve_part.freshCommand;
    pub const checkSite = resolve_part.checkSite;
    pub const checkFast = resolve_part.checkFast;
    pub const evalFast = resolve_part.evalFast;
    pub const cellOf = resolve_part.cellOf;
    pub const sameName = resolve_part.sameName;
    pub const slotCell = resolve_part.slotCell;
    pub const lazyFind = resolve_part.lazyFind;
    pub const lazyWaits = resolve_part.lazyWaits;
    pub const flushLazyOf = resolve_part.flushLazyOf;
    pub const slotTarget = resolve_part.slotTarget;
    pub const findCommand = resolve_part.findCommand;
    pub const ownCommand = resolve_part.ownCommand;
    pub const wordCommand = resolve_part.wordCommand;
    pub const inDying = resolve_part.inDying;
    pub const commandKey = resolve_part.commandKey;
    pub const setNs = resolve_part.setNs;
    pub const nsMoved = resolve_part.nsMoved;
    pub const builtinTarget = resolve_part.builtinTarget;
    pub const internNs = resolve_part.internNs;
    pub const reviveNs = resolve_part.reviveNs;
    pub const addNs = resolve_part.addNs;
    pub const nsRecord = resolve_part.nsRecord;
    pub const nsPath = resolve_part.nsPath;
    pub const setNsPath = resolve_part.setNsPath;
    pub const qualify = resolve_part.qualify;
    // call.zig
    pub const storeGlobal = call_part.storeGlobal;
    pub const call = call_part.call;
    pub const enterHost = call_part.enterHost;
    pub const leaveHost = call_part.leaveHost;
    pub const hostNative = call_part.hostNative;
    pub const hostCmd = call_part.hostCmd;
    pub const pin = call_part.pin;
    pub const ownList = call_part.ownList;
    pub const callWords = call_part.callWords;
    pub const callWordsLookup = call_part.callWordsLookup;
    pub const callWordsDirect = call_part.callWordsDirect;
    pub const evalWordsBody = call_part.evalWordsBody;
    pub const evalWordsAt = call_part.evalWordsAt;
    pub const evalWords = call_part.evalWords;
    pub const evalWordsOf = call_part.evalWordsOf;
    pub const noteWords = call_part.noteWords;
    pub const evalWord = call_part.evalWord;
    pub const evalWordClean = call_part.evalWordClean;
    pub const evalPart = call_part.evalPart;
    pub const concatParts = call_part.concatParts;
    // procs.zig
    pub const tclCompiles = procs_part.tclCompiles;
    pub const pushFrame = procs_part.pushFrame;
    pub const linkLevel = procs_part.linkLevel;
    pub const level = procs_part.level;
    pub const enterCompiled = procs_part.enterCompiled;
    pub const compileFail = procs_part.compileFail;
    pub const levelFail = procs_part.levelFail;
    pub const takeFrame = procs_part.takeFrame;
    pub const releaseOwn = procs_part.releaseOwn;
    pub const newFrame = procs_part.newFrame;
    pub const popFrame = procs_part.popFrame;
    pub const callProcFast = procs_part.callProcFast;
    pub const callProcEnd = procs_part.callProcEnd;
    pub const procTail = procs_part.procTail;
    pub const tailEnd = procs_part.tailEnd;
    pub const runProcFast = procs_part.runProcFast;
    pub const callMethodFast = procs_part.callMethodFast;
    pub const runMethodFast = procs_part.runMethodFast;
    pub const bindFast = procs_part.bindFast;
    pub const enterProcDirect = procs_part.enterProcDirect;
    pub const leaveProcDirect = procs_part.leaveProcDirect;
    pub const callProc = procs_part.callProc;
    pub const runTail = procs_part.runTail;
    pub const setTail = procs_part.setTail;
    pub const callMethod = procs_part.callMethod;
    pub const callLambda = procs_part.callLambda;
    pub const runProc = procs_part.runProc;
    pub const procEnd = procs_part.procEnd;
    pub const usageOf = procs_part.usageOf;
    pub const argsDefault = procs_part.argsDefault;
    pub const restUsage = procs_part.restUsage;
    pub const procUsage = procs_part.procUsage;
    // vars.zig
    pub const appendStr = vars_part.appendStr;
    pub const newCell = vars_part.newCell;
    pub const makeCell = vars_part.makeCell;
    pub const addEntry = vars_part.addEntry;
    pub const newLocal = vars_part.newLocal;
    pub const findVar = vars_part.findVar;
    pub const dropElem = vars_part.dropElem;
    pub const elemPlace = vars_part.elemPlace;
    pub const findOwnedVar = vars_part.findOwnedVar;
    pub const linkTarget = vars_part.linkTarget;
    pub const findVarIn = vars_part.findVarIn;
    pub const globalVar = vars_part.globalVar;
    pub const globalEntry = vars_part.globalEntry;
    pub const lookup = vars_part.lookup;
    pub const liveGlobal = vars_part.liveGlobal;
    pub const lookupIn = vars_part.lookupIn;
    pub const lazyLookup = vars_part.lazyLookup;
    pub const linkGlobalSlot = vars_part.linkGlobalSlot;
    pub const linkVar = vars_part.linkVar;
    pub const inNamespace = vars_part.inNamespace;
    pub const qualified = vars_part.qualified;
    pub const splitName = vars_part.splitName;
    pub const readRef = vars_part.readRef;
    pub const getElem = vars_part.getElem;
    pub const getVar = vars_part.getVar;
    pub const getVarPlain = vars_part.getVarPlain;
    pub const getVarQuiet = vars_part.getVarQuiet;
    pub const getVarOpt = vars_part.getVarOpt;
    pub const setVarResult = vars_part.setVarResult;
    pub const setVar = vars_part.setVar;
    pub const parentNsExists = vars_part.parentNsExists;
    pub const levelInt = vars_part.levelInt;
    pub const badLevel = vars_part.badLevel;
    pub const frameAtValue = vars_part.frameAtValue;
    pub const frameAt = vars_part.frameAt;
    // links.zig
    pub const linkFast = links_part.linkFast;
    pub const pinCell = links_part.pinCell;
    pub const unpinCell = links_part.unpinCell;
    pub const noteLink = links_part.noteLink;
    pub const relink = links_part.relink;
    pub const dropLink = links_part.dropLink;
    pub const linked = links_part.linked;
    pub const frameLinksGone = links_part.frameLinksGone;
    pub const countLinks = links_part.countLinks;
    pub const dropGlobal = links_part.dropGlobal;
    pub const removeGlobalAt = links_part.removeGlobalAt;
    pub const unsetVar = links_part.unsetVar;
    pub const elemValue = links_part.elemValue;
    pub const readElemLink = links_part.readElemLink;
    pub const writeElemLink = links_part.writeElemLink;
    pub const arrayGone = links_part.arrayGone;
    pub const elemLinksGone = links_part.elemLinksGone;
    pub const elemCell = links_part.elemCell;
};

/// True for a type that `{s}` prints as its bytes: a slice or an array
/// of u8, or a pointer to an array of u8.
pub fn isText(comptime T: type) bool {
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
pub fn textPieces(comptime fmt: []const u8, comptime Args: type) ?[]const []const u8 {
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
pub fn hasTopLoop(s: *const parse.Script) bool {
    for (s.cmds) |*cmd| {
        if (cmd.words.len == 0 or cmd.words[0].kind != .lit or cmd.words[0].kind.lit != .str) continue;
        const n = cmd.words[0].kind.lit.str;
        for ([_][]const u8{ "for", "while", "foreach", "lmap" }) |l| if (std.mem.eql(u8, n, l)) return true;
    }
    return false;
}
