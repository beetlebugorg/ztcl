//! The calls of a command with its words, the calls from the host, and the words of a command.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const I = @import("interp.zig");
const Interp = I.Interp;
const tclCompiles = Interp.tclCompiles;
const std = @import("std");
const Allocator = std.mem.Allocator;
const value = @import("../value.zig");
const vm = @import("../vm.zig");
const trace = @import("../trace.zig");
const infoframe = @import("../infoframe.zig");
const gc = @import("../gc.zig");
const Value = I.Value;
const Error = I.Error;
const Part = I.Part;
const Word = I.Word;
const Cmd = I.Cmd;
const Level = I.Level;
const Var = I.Var;
const NativeFn = I.NativeFn;
const Command = I.Command;
const host_margin: usize = 128;
const scrubBase = Interp.scrubBase;
const beginBodies = Interp.beginBodies;
const list = Interp.list;
const eval = Interp.eval;
const compile = Interp.compile;
const evalScript = Interp.evalScript;
const evalCmd = Interp.evalCmd;
const findCommand = Interp.findCommand;
const noteLine = Interp.noteLine;
const level = Interp.level;

/// Writes a global variable of the error state. A trace on it runs,
/// and the error of a trace does not replace the current error.
pub fn storeGlobal(it: *Interp, name: []const u8, v: Value) Allocator.Error!void {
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
            const count = it.scrub_count;
            const r = f(it, argv, c);
            // The command can be a method, or have run a child.
            it.scrubNative(count);
            return r;
        },
        .proc => |p| return it.callProcEnd(if (p.template) try @import("../proctmpl.zig").own(it, command) else p, argv, c),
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
        it.host_top = @import("../gc.zig").scanTop(it.native_base);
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
pub noinline fn hostNative(it: *Interp, f: NativeFn, argv: []const Value, c: ?*Cmd) Error!Value {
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
pub noinline fn hostCmd(it: *Interp, c: *Cmd) Error!Value {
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
    const command = it.wordCommand(argv[0], name) orelse &it.missing;
    if (it.traces.hooks.items.len != 0) return trace.callHooked(it, command, argv, null);
    return it.call(command, argv, null);
}

/// `callWords` that resolves the command with `lookup`, a qualified name
/// of the first word, while the frame keeps `argv`, so `info level 0`
/// reports the word as it was written. The first call of a coroutine
/// needs this: its command resolves in the namespace of `coroutine`, but
/// the frame must show the original word (ztcl#2599).
pub fn callWordsLookup(it: *Interp, lookup: Value, argv: []const Value) Error!Value {
    if (argv.len == 0) return Value.empty;
    if (it.compute_limit == 0) try it.limitOut();
    it.compute_limit -= 1;
    const name = try it.str(lookup);
    const command = it.wordCommand(lookup, name) orelse &it.missing;
    const saved = it.word_call;
    // The name and not the command: a trace can put another one there.
    it.word_call = .{ .name = name, .argv = argv.ptr };
    defer it.word_call = saved;
    return trace.callNamed(it, command, name, argv, null);
}

/// Precise builds: `callWords` as a direct call, as `invoke` of the
/// bytecode makes it, for a command of `beginBodies` that pins each
/// value of its frame and `argv`.
pub fn callWordsDirect(it: *Interp, argv: []const Value) Error!Value {
    if (argv.len == 0 or it.traces.hooks.items.len != 0) return it.callWords(argv);
    if (it.compute_limit == 0) try it.limitOut();
    it.compute_limit -= 1;
    const command = it.wordCommand(argv[0], try it.str(argv[0])) orelse &it.missing;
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
    if (it.nest >= it.max_nest) return it.levelFail();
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
        break :blk it.wordCommand(argv[0], name) orelse &it.missing;
    };
    if (it.traces.hooks.items.len != 0) return trace.callHooked(it, command, argv, null) catch |e| it.noteWords(argv, e);
    if (clean) it.markDirect(command, argv.ptr);
    return it.call(command, argv, null) catch |e| it.noteWords(argv, e);
}

/// `noteLine` for the command of `evalWords`: line 1, and the text of
/// the words in the trace.
pub fn noteWords(it: *Interp, argv: []const Value, raw: Error) Error {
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
