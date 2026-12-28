//! The evaluation of a script: `eval`, the top level, the stack of words, and the run of one command.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const I = @import("interp.zig");
const Interp = I.Interp;
const std = @import("std");
const Allocator = std.mem.Allocator;
const value = @import("../value.zig");
const vm = @import("../vm.zig");
const trace = @import("../trace.zig");
const infoframe = @import("../infoframe.zig");
const Heap = @import("../heap.zig").Heap;
const gc = @import("../gc.zig");
const proc_mod = if (@import("builtin").os.tag == .windows) @import("../proc_windows.zig") else @import("../proc.zig");
const check_caches = I.check_caches;
const Value = I.Value;
const Error = I.Error;
const parse = @import("../parse.zig");
const Word = I.Word;
const Cache = I.Cache;
const Cmd = I.Cmd;
const Script = I.Script;
const Level = I.Level;
const Counting = I.Counting;
const host_margin: usize = 128;
const hasTopLoop = I.hasTopLoop;
const chunk_size = Interp.chunk_size;
const TopBody = Interp.TopBody;
const StackMark = Interp.StackMark;
const scrubBase = Interp.scrubBase;
const hold = Interp.hold;
const release = Interp.release;
const list = Interp.list;
const int = Interp.int;
const inBracedExpand = Interp.inBracedExpand;
const call = Interp.call;
const pin = Interp.pin;
const level = Interp.level;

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
    // The ^Z character ends a script, as in `source`.
    const end = std.mem.indexOfScalar(u8, text, 0x1a) orelse text.len;
    const s = try it.compile(try it.alloc().dupe(u8, try scriptLines(it.alloc(), text[0..end])));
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

pub fn evalTopBody(it: *Interp, body: TopBody) Error!Value {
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
    if (it.heap.entry == @TypeOf(it.heap.*).entry_next) it.heap.entry = @frameAddress() + host_margin;
    if (outer) try it.startTop(bodyWord(body));
    it.heap.scopes += 1;
    defer it.heap.scopes -= 1;
    // A child with a heap of its own can run inside a call of its parent.
    // The end of the scan stays the one of the parent, which `child.enter`
    // gave it, and a call back gives it on: a `lsort -command` of the parent
    // that called the child has its items above this frame (ztcl#2569). For
    // the values of the child, an `interp eval` ends the scan here
    // (`Heap.entry`).
    const scope = it.gc.scope;
    if (outer) {
        if (scope == 0) it.native_base = @frameAddress() + host_margin;
        scrubBase(it);
        it.gc.scope = 1;
        if (gc.precise) {
            // The top level runs as bytecode, so a long loop reaches
            // the safe points of `vm.exec`. The program of the
            // debugger stays on the tree path, which calls the line
            // hook for each command (`probe.fireTop`).
            if (body == .script) {
                const s = body.script;
                const debugged = @import("../probe.zig").enabled and if (it.traces.probes) |st| st.top == s else false;
                if (!debugged) s.runs = @max(s.runs, 1);
            }
            it.gc.token = true;
        }
    }
    defer if (outer) {
        it.gc.scope = scope;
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
        // A cancel that a child gave is one of this script, and not of
        // the next one. `child.leave` does this for a child.
        if (it.parent == null) {
            it.cancel_unwinding = false;
            @import("limits.zig").dropCancel(it);
        }
    };
    // The limits of an embedder on the interpreter itself (libztcl).
    const self_lim = own and !it.self_limited and @import("../interplimit.zig").enterSelf(it);
    defer if (self_lim) @import("../interplimit.zig").leaveSelf(it);
    // A child over its limit of `interp limit memory` (ztcl#2543) fails
    // before it runs, and at the end of a run, after a collection.
    // A child with a heap of its own collects first, outside a script:
    // its count then has no garbage, so it stops at the same step as a
    // count of its live pages (ztcl#2569).
    const lim = @import("../interplimit.zig");
    const own_heap = it.parent != null and it.isRoot();
    // A precise build collects at the start and at the end too, when each
    // frame up to here is clean. `collect` alone does nothing there, as no
    // safe point of `vm.exec` runs, and the garbage counted (ztcl#2569,
    // ztcl#2624).
    const clean = gc.precise and it.gc.token;
    if (gc.precise) it.gc.token = false;
    if (clean and lim.memOver(it)) try collectTop(it, bodyWord(body));
    // The scan of a heap of its own ends a margin above this frame, and the
    // caller keeps the script in its frame: on Windows x86-64 `body` comes as
    // a pointer to a copy there. So the script stays pinned while it runs.
    const pin_mark = it.gc.pins.items.len;
    if (own_heap) try it.gc.pins.append(it.heap.backing, bodyWord(body));
    defer if (own_heap) {
        it.gc.pins.items.len = pin_mark;
    };
    if (own_heap and lim.memOver(it)) {
        it.collect();
        // The collection starts the count of `Owner.stray` again, so the
        // check needs a new look, as in `memPointBody` (ztcl#2695).
        lim.strayBytes(it);
        @import("limits.zig").scrubCollect(it);
    }
    // A child on the heap of its parent collects in `memPointBody`: with no
    // collection, the values that it dropped in an earlier run stopped it
    // here (ztcl#2630).
    var r = if (if (!lim.memOver(it)) {} else if (own_heap) it.memCheck() else it.memPointBody(false)) |_| blk: {
        if (gc.precise) it.gc.token = clean;
        defer if (gc.precise) {
            it.gc.token = false;
        };
        break :blk it.evalTopInner(body);
    } else |e| e;
    // The caller reads the result of a child as text. The child makes that
    // text here, so the check below counts it.
    if (it.parent != null) r = lim.resultText(it, r);
    if (r) |v| {
        if (clean and lim.memOver(it)) try collectTop(it, v.addressOf());
        if (own_heap and lim.memOver(it)) it.collect();
        if (lim.memOver(it)) r = if (it.memPointBody(false)) v else |e| e;
    } else |_| {}
    // A refused request becomes the error of the memory limit, also
    // when a command did not pass the allocation error on.
    const refused = it.counter.refused;
    if (refused) {
        r = it.memError();
        // The leave of a child clears a request that its own cap refused.
        if (outer and it.heap.capped == null) it.rootCounter().clearRefused();
    }
    // A limit that stops the script of the embedder ends the guests of
    // `-isolation vm`: no script runs that can close them (ztcl#1330).
    if (comptime proc_mod.supported) if (outer and it.parent == null) {
        if (r) |_| {} else |_| {
            if (refused or it.stoppedByLimit()) @import("../guestend.zig").abandonFresh(it);
        }
    };
    return r catch |raw| {
        const e = it.limitError(raw);
        if (e == error.TclError) {
            const c = it.rootCounter();
            c.reporting = true;
            defer c.reporting = false;
            try it.finishError();
        }
        return e;
    };
}

/// Precise builds: a collection at the start or the end of `evalTopBody`
/// of a child, for a caller with the token of the clean chain. `keep` is
/// the one address that only this frame holds.
fn collectTop(it: *Interp, keep: usize) Allocator.Error!void {
    if (it.coro != null or it.coro_count != 0) return;
    try it.pin(keep);
    const outer = it.gc.clean_nest;
    it.gc.clean_nest = it.nest;
    it.gc.vm_point = true;
    defer {
        it.gc.vm_point = false;
        it.gc.clean_nest = outer;
        it.gc.pins.items.len -= 1;
    }
    it.collect();
}

/// The word of `body` that keeps its script or its words.
fn bodyWord(body: TopBody) usize {
    return switch (body) {
        .script => |s| @intFromPtr(s),
        .words => |w| @intFromPtr(w.ptr),
    };
}

/// Prepares the memory limit of a top-level eval. A memory error can
/// leave live data above the limit, up to the hard cap. When `used`
/// is above the limit, a collection runs first. When the live data
/// stays above the limit, the eval runs with the hard cap only, so
/// the script can free the data. The script `s` is a pin during the
/// collection, because no other root holds it.
pub fn startTop(it: *Interp, keep: usize) Allocator.Error!void {
    const root = it.heapRoot();
    const c = &root.counter;
    c.setOverStart(false);
    if (c.used <= root.mem_limit) return;
    try it.gc.pins.append(it.heap.backing, keep);
    it.collect();
    it.gc.pins.items.len -= 1;
    c.setOverStart(c.used > root.mem_limit);
}

/// The counter of the root interpreter. Only it counts allocations.
pub fn rootCounter(it: *Interp) *Counting {
    return &it.heapRoot().counter;
}

/// The top-level eval of `interp eval`, which passes codes on as with
/// `Tcl_AllowExceptions` in Tcl. It has its own frame, so the frame
/// of `evalTopInner` stays as it was.
pub noinline fn evalAllowing(it: *Interp, body: TopBody) Error!Value {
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

pub fn evalTopInner(it: *Interp, body: TopBody) Error!Value {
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

/// Fails when the nested scripts use too much native stack. The
/// stack grows down. The outermost script sets the base.
pub inline fn checkNative(it: *Interp) Error!void {
    const here = @frameAddress();
    if (it.nest == 0 and it.gc.scope == 0) it.native_base = here;
    if (it.native_base -| here > it.max_native) {
        return it.levelFail();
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

pub fn evalScriptAs(it: *Interp, s: *Script, drop: bool) Error!Value {
    const host = it.nest == 0 and it.heap.scopes == 0;
    if (host) it.heap.scopes = 1;
    defer if (host) {
        it.heap.scopes = 0;
        it.cancel_unwinding = false;
        @import("limits.zig").dropCancel(it);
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
    if (@import("../probe.zig").enabled and s.runs == 0 and it.traces.probes != null and @import("../probe.zig").topBase(it, s) != null) s.runs = 1;
    // A script that runs one time stays on the general path, but for
    // a loop at its top: a loop of the top level of a program runs
    // once and does each pass on the general path (#629).
    // The debugger stops in such a loop on the general path.
    if (s.runs == 0 and !(@import("../probe.zig").enabled and it.traces.probes != null) and hasTopLoop(s)) s.runs = 1;
    if (s.runs > 0) {
        s.code = try vm.compileNamed(it, s);
        if (drop) {
            s.code.?.dropped = try vm.compileDropped(it, s);
            return vm.run(it, s.code.?.dropped.?);
        }
        return vm.run(it, s.code.?);
    }
    s.runs = 1;
    // As in `vm.run`: a caller that sets the token keeps the chain clean. The
    // first run of a script of `interp eval` comes here, and a proc that it
    // calls then collects (ztcl#2624). This frame holds only the script and
    // the result of the last command, which the next command replaces.
    const clean = gc.precise and it.gc.token;
    if (gc.precise) it.gc.token = false;
    // Each script in a script is one level: `eval`, a loop body, a
    // command substitution. The limit keeps the native stack safe.
    if (it.nest >= it.max_nest) return it.levelFail();
    it.nest += 1;
    defer it.nest -= 1;
    const outer_clean = it.gc.clean_nest;
    const pin_mark = if (gc.precise) it.gc.pins.items.len else 0;
    defer if (clean) {
        it.gc.clean_nest = outer_clean;
        it.gc.pins.items.len = pin_mark;
    };
    if (clean) {
        try it.pin(@intFromPtr(s));
        it.gc.clean_nest = it.nest;
    }
    var res: Value = Value.empty;
    const probe = @import("../probe.zig");
    const top = if (probe.enabled) (if (it.traces.probes) |st| st.top == s else false) else false;
    for (s.cmds) |*c| {
        if (probe.enabled and top) probe.fireTop(it, c);
        if (clean) it.gc.from_exec = true;
        res = try it.evalCmd(c);
    }
    return res;
}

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

pub inline fn stackAlloc(it: *Interp, n: usize) Allocator.Error![]Value {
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

pub fn stackGrow(it: *Interp, n: usize) Allocator.Error![]Value {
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

pub noinline fn expandItems(it: *Interp, w: *const Word, v: Value, slot: ?*Cache) Error![]const Value {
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
