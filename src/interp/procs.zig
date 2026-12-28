//! The frames of the call stack, and the calls of a proc, a method, and a lambda.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const I = @import("interp.zig");
const state = @import("state.zig");
const Interp = I.Interp;
const std = @import("std");
const Allocator = std.mem.Allocator;
const value = @import("../value.zig");
const vm = @import("../vm.zig");
const aot = @import("../wasm_aot/rt.zig");
const trace = @import("../trace.zig");
const features = @import("../features.zig");
const gc = @import("../gc.zig");
const Value = I.Value;
const Error = I.Error;
const Cmd = I.Cmd;
const Level = I.Level;
const Frame = I.Frame;
const Proc = I.Proc;
const host_margin: usize = 128;
const start = Interp.start;
const list = Interp.list;
const compile = Interp.compile;
const resolve = Interp.resolve;
const call = Interp.call;

pub fn pushFrame(it: *Interp, argv: []const Value) Error!*Frame {
    const f = try it.takeFrame(argv);
    it.releaseOwn(f);
    f.lv.proc = null;
    return f;
}

/// Makes the frame `f` of the proc `p` the newest level of `info
/// frame`. `site` is the command of the call.
pub inline fn linkLevel(it: *Interp, f: *Frame, p: *Proc, site: ?*const Cmd, kind: Level.Kind) void {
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
pub inline fn enterCompiled(it: *Interp) Error!void {
    const lv = it.level();
    if (lv != it.cn_lev) {
        it.cn_lev = lv;
        it.cnest = 0;
    }
    it.cnest += 1;
    if (@as(u64, lv) + it.cnest > (it.max_depth / 4) *| 5 +| 5) return it.compileFail();
}

pub noinline fn compileFail(it: *Interp) Error {
    @branchHint(.cold);
    return it.failCode("TCL LIMIT STACK", "too many nested compilations (infinite loop?)", .{});
}

/// The error of a call above the recursion limit. Tcl checks the
/// level at each command that it does not compile, so a limit that
/// went down below the level stops the next such command.
pub noinline fn levelFail(it: *Interp) Error {
    @branchHint(.cold);
    return it.failCode("TCL LIMIT STACK", "too many nested evaluations (infinite loop?)", .{});
}

/// A frame from the free list, with its own entries kept.
pub inline fn takeFrame(it: *Interp, argv: []const Value) Error!*Frame {
    if (it.level() > it.max_depth) return it.levelFail();
    // The count comes after the allocation: when it fails, no `popFrame`
    // takes the count back.
    const f = it.free_frames orelse try it.newFrame();
    it.depth += 1;
    it.free_frames = f.next_free;
    f.next_free = null;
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
pub fn releaseOwn(it: *Interp, f: *Frame) void {
    for (f.vars.items.ptr[0..f.own]) |e| {
        e.cell.next_free = it.free_vars;
        it.free_vars = e.cell;
    }
    f.own = 0;
    f.own_code = null;
}

pub fn newFrame(it: *Interp) Allocator.Error!*Frame {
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
    if (it.spaces.leaving) {
        @branchHint(.cold);
        @import("../nsended.zig").frameEnds(it, f);
        @import("../nsended.zig").leftDying(it, it.ns);
    }
}

/// A proc call with a compiled body and exactly one word for each
/// parameter, and no `args`. It makes the cells of the frame in one
/// pass. Each other call goes through `callProc`. The frame, the
/// cells, the namespace, and the result are the same on both paths.
pub fn callProcFast(it: *Interp, p: *Proc, argv: []const Value, site: ?*const Cmd) Error!Value {
    const bc = p.code orelse return it.callProc(p, argv, site);
    if (p.has_args or argv.len - 1 != p.params.len) return it.callProc(p, argv, site);
    return it.procTail(it.runProcFast(p, bc, argv, site), site, argv);
}

/// `callProcFast` from a frame that runs on after the call. When the call
/// reached a memory check, the native stack that it used gets zeros: a
/// later call at that depth has slots that it did not write yet, and an
/// old word there kept a dead value of this call alive. A child was so
/// stopped at its memory limit for a list of a call that had ended
/// (ztcl#2624). The check comes at most once for each MiB that the
/// script takes, so a call that takes little memory pays one test.
pub inline fn callProcEnd(it: *Interp, p: *Proc, argv: []const Value, site: ?*const Cmd) Error!Value {
    const r = it.callProcFast(p, argv, site);
    it.scrubEnd();
    return r;
}

/// The end of a proc call with the result `r`: a tail call that the
/// proc scheduled runs in the frame of the caller, but only after a
/// result with no error (Tcl: `TclNRTailcallEval`). `argv` has the words
/// of the call.
pub inline fn procTail(it: *Interp, r: Error!Value, site: ?*const Cmd, argv: []const Value) Error!Value {
    if (it.tail_words == null) return r;
    return it.tailEnd(r, site, argv);
}

pub noinline fn tailEnd(it: *Interp, r: Error!Value, site: ?*const Cmd, argv: []const Value) Error!Value {
    if (r) |_| {
        if (it.traces.keep != @intFromPtr(argv.ptr)) return it.runTail(site);
        // The leave traces of this call run first (`trace.HeldTail`).
        it.traces.held = .{ .words = it.tail_words.?, .space = it.tail_ns, .name = it.tail_name };
    } else |_| {}
    it.tail_words = null;
    return r;
}

pub inline fn runProcFast(it: *Interp, p: *Proc, bc: *vm.Code, argv: []const Value, site: ?*const Cmd) Error!Value {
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
    return it.procTail(it.runMethodFast(p, bc, argv, skip, site, method), site, argv);
}

pub inline fn runMethodFast(it: *Interp, p: *Proc, bc: *vm.Code, argv: []const Value, skip: usize, site: ?*const Cmd, method: *const anyopaque) Error!Value {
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
    if (comptime features.on("oo")) try @import("../oo.zig").bindMethod(it, method);
    return vm.run(it, bc) catch |e| it.procEnd(e, argv, null);
}

/// Makes the cells of the frame `f` for the body `bc`: one cell for
/// each name, and the words of `args` in the cells of the parameters.
pub inline fn bindFast(it: *Interp, f: *Frame, bc: *vm.Code, args: []const Value) Error!void {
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
    return it.procTail(v, site, argv);
}

pub fn callProc(it: *Interp, p: *Proc, argv: []const Value, site: ?*const Cmd) Error!Value {
    return it.procTail(it.runProc(p, argv, argv[1..], null, site, null), site, argv);
}

pub fn setTail(it: *Interp, h: state.Held) void {
    it.tail_words = h.words;
    it.tail_ns = h.space;
    it.tail_name = h.name;
}

/// Runs pending tail calls in a loop, in the frame of the caller
/// (`TclNRTailcallEval` of generic/tclBasic.c).
/// `site` is the command of the call of the proc that ran `tailcall`:
/// the levels of `info frame` of the new command start there.
pub noinline fn runTail(it: *Interp, site: ?*const Cmd) Error!Value {
    while (true) {
        const words = it.tail_words orelse unreachable;
        it.tail_words = null;
        const space = it.tail_ns;
        if (space.len > 0 and !it.spaces.names.contains(space)) return it.fail("namespace \"::{s}\" not found", .{space});
        if (it.compute_limit == 0) try it.limitOut();
        it.compute_limit -= 1;
        const name = try it.str(it.tail_name);
        // A name that did not resolve yet resolves in the namespace of
        // the proc that scheduled it.
        const home = it.ns;
        it.setNs(space);
        const command = it.findCommand(name) orelse &it.missing;
        it.setNs(home);
        // A tail call of the new command comes back to this loop also
        // after its leave traces, so a loop of tail calls uses no stack.
        const keep = it.traces.keep;
        defer it.traces.keep = keep;
        it.traces.keep = @intFromPtr(words.ptr);
        const r = if (it.traces.hooks.items.len != 0) trace.callHooked(it, command, words, null) else switch (command.impl) {
            .proc => |p| it.runProc(if (p.template) try @import("../proctmpl.zig").own(it, command) else p, words, words[1..], null, site, null),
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
                it.traces.keep = @intFromPtr(full.ptr);
                break :native it.call(command, full, null);
            },
        };
        if (it.traces.held) |h| {
            it.traces.held = null;
            it.setTail(h);
        }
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
    return it.procTail(it.runProc(p, argv, argv[skip..], null, site, method), site, argv);
}

/// Runs a lambda of `apply`. The frame has all the words of the call.
pub fn callLambda(it: *Interp, p: *Proc, argv: []const Value, site: ?*const Cmd) Error!Value {
    return it.procTail(it.runProc(p, argv, argv[2..], argv[1], site, null), site, argv);
}

pub inline fn runProc(it: *Interp, given: *Proc, argv: []const Value, args: []const Value, lambda: ?Value, site: ?*const Cmd, method: ?*const anyopaque) Error!Value {
    // A template is not written: a path that did not give its command a
    // private copy runs one of its own (`proctmpl.zig`).
    const p = if (given.template) try @import("../proctmpl.zig").copy(it, given) else given;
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
    if (comptime features.on("oo")) if (method) |mi| try @import("../oo.zig").bindMethod(it, mi);
    return vm.run(it, bc) catch |e| it.procEnd(e, argv, lambda);
}

/// The result of a proc body that ended with a return code: `return`
/// gives its value or its code, and an error gets the line of the
/// proc in the error trace.
pub noinline fn procEnd(it: *Interp, e: Error, argv: []const Value, lambda: ?Value) Error!Value {
    switch (e) {
        error.TclReturn => {
            if (it.ret_level > 1) {
                it.ret_level -= 1;
                return error.TclReturn;
            }
            const code = it.ret_code;
            it.ret_code = .ok;
            if (code == .ok) it.ok_opts = it.ret_opts else it.code_opts = it.ret_opts;
            if (code == .@"error") it.giveOpts(it.ret_opts);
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
                it.addStep("CALL", value.newList(it.alloc(), argv) catch return e) catch {};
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

/// The default value of a last parameter `args`, or null. The proc does
/// not use it, so only the text of the parameters has it.
pub fn argsDefault(it: *Interp, p: *const Proc) Error!?Value {
    if (!p.has_args) return null;
    const plist = try it.list(p.params_text);
    if (plist.len == 0) return null;
    const last = try it.list(plist[plist.len - 1]);
    return if (last.len == 2) last[1] else null;
}

/// The end of a usage message for the parameter `args`. Tcl shows one with
/// a default value as any other parameter.
pub fn restUsage(it: *Interp, p: *const Proc) Error![]const u8 {
    if (!p.has_args) return "";
    return if (try it.argsDefault(p) != null) " ?args?" else " ?arg ...?";
}

pub fn usageOf(it: *Interp, p: *Proc, argv: []const Value, lambda: ?Value) Error {
    if (lambda == null) return it.procUsage(p, argv[0]);
    const a = it.alloc();
    var out: std.ArrayList(u8) = .empty;
    try out.print(a, "wrong # args: should be \"{s} lambdaExpr", .{try it.str(argv[0])});
    for (p.params) |prm| {
        if (prm.default != null) try out.print(a, " ?{s}?", .{prm.name}) else try out.print(a, " {s}", .{prm.name});
    }
    try out.appendSlice(a, try it.restUsage(p));
    try out.append(a, '"');
    it.result = .{ .str = out.items };
    it.err.code = .{ .str = "TCL WRONGARGS" };
    return error.TclError;
}

pub fn procUsage(it: *Interp, p: *Proc, name: Value) Error {
    var out: std.ArrayList(u8) = .empty;
    const a = it.alloc();
    try out.appendSlice(a, "wrong # args: should be \"");
    try value.appendElement(a, &out, try it.str(name), false);
    for (p.params) |prm| {
        if (prm.default != null) try out.print(a, " ?{s}?", .{prm.name}) else try out.print(a, " {s}", .{prm.name});
    }
    try out.appendSlice(a, try it.restUsage(p));
    try out.append(a, '"');
    it.result = .{ .str = out.items };
    it.err.code = .{ .str = "TCL WRONGARGS" };
    return error.TclError;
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
pub fn tclCompiles(c: ?*Cmd) bool {
    const cmd = c orelse return false;
    if (cmd.words.len == 0 or cmd.words[0].kind != .lit or cmd.words[0].kind.lit != .str) return false;
    const name = cmd.words[0].kind.lit.str;
    return tcl_compiled.has(if (std.mem.startsWith(u8, name, "::")) name[2..] else name);
}
