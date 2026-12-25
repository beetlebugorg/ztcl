//! The side of ztcl of the calls of `host.zig`: the functions that run a
//! script, read and write a variable, and make and delete a command for
//! a C package. The native path (`native.zig`) calls them directly, and
//! the WebAssembly path (`src/wasm_cext.zig`) calls them from the
//! exports of ztcl.wasm. Each one gives the code of Tcl and puts the
//! value or the message in an `Arg`. Text in an `Arg` is in the memory
//! of the interpreter until the next call.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const value = @import("../value.zig");
const interp_mod = @import("../interp/interp.zig");
const Interp = interp_mod.Interp;
const Value = value.Value;
const Error = interp_mod.Error;
pub const Arg = @import("host.zig").Arg;

/// The native path: ztcl and the packages share memory (`vobj.zig`).
const native = blk: {
    const o = @import("build_options");
    break :blk @hasDecl(o, "cext") and o.cext and !@import("builtin").cpu.arch.isWasm();
};
const vobj = if (native) @import("vobj.zig") else struct {};

/// True while a package in its own linear memory calls (`wasmrt/cext.zig`):
/// its `Arg`s are copies, as on the WebAssembly path, also in a build
/// with the native path. An object of the native path is an address of
/// the host, which the package cannot read (#2377).
pub threadlocal var copy_only: bool = false;

pub const TCL_EVAL_GLOBAL: c_int = 0x20000;
/// A flag of libztcl only, from `Tcl_AllowExceptions`: the next top-level
/// eval gives a break, a continue, or a return as its code.
pub const ALLOW_EXCEPTIONS: c_int = 0x4000_0000;

/// The `Arg` of `v`. A list keeps its elements: `len` is the count and
/// `bits` the address of an array of `Arg`s. Text goes out in the
/// modified UTF-8 of Tcl, where U+0000 is the two bytes C0 80.
pub fn argOf(it: *Interp, v: Value) Error!Arg {
    if (native and !copy_only) switch (v) {
        // A list, a byte array, or a tensor crosses as an object that
        // holds it, and text that holds an object of a package as that
        // object (`vobj.zig`).
        .list, .bytes, .tensor => return .{ .kind = 4, .len = 0, .bits = @intFromPtr(vobj.objOf(it, v)) },
        .str => |s| if (vobj.heldOf(it, s)) |o| return .{ .kind = 4, .len = 0, .bits = @intFromPtr(o) },
        else => {},
    };
    return switch (v) {
        .int => |i| .{ .kind = 1, .len = 0, .bits = @bitCast(i) },
        .double => |d| .{ .kind = 2, .len = 0, .bits = @bitCast(d) },
        .list => |l| blk: {
            const items = l.items();
            const out = try it.alloc().alloc(Arg, items.len);
            for (items, out) |e, *a| a.* = try argOf(it, e);
            break :blk .{ .kind = 3, .len = @intCast(items.len), .bits = @intFromPtr(out.ptr) };
        },
        else => blk: {
            const s = try toModified(it, try it.str(v));
            break :blk .{ .kind = 0, .len = @intCast(s.len), .bits = @intFromPtr(s.ptr) };
        },
    };
}

/// The value of an `Arg`. Text is copied into the interp.
pub fn valueOf(it: *Interp, a: Arg) Error!Value {
    if (native and !copy_only and a.kind == 4) {
        const o: *vobj.Obj = @ptrFromInt(@as(usize, @intCast(a.bits)));
        return vobj.valueOf(it, o) orelse vobj.hold(it, o, vobj.text(o));
    }
    return switch (a.kind) {
        1 => .{ .int = @bitCast(a.bits) },
        2 => .{ .double = @bitCast(a.bits) },
        3 => blk: {
            if (a.len == 0) break :blk value.newList(it.alloc(), &.{});
            const p: [*]const Arg = @ptrFromInt(@as(usize, @intCast(a.bits)));
            const vals = try it.alloc().alloc(Value, a.len);
            for (p[0..a.len], vals) |e, *v| v.* = try valueOf(it, e);
            break :blk value.newList(it.alloc(), vals);
        },
        else => blk: {
            // A copy of 0 bytes has no valid address for the host.
            if (a.len == 0) break :blk Value.empty;
            const p: [*]const u8 = @ptrFromInt(@as(usize, @intCast(a.bits)));
            break :blk .{ .str = try fromModified(it, p[0..a.len], true) };
        },
    };
}

/// `s` with each U+0000 as C0 80. Text with no U+0000 is not copied.
pub fn toModified(it: *Interp, s: []const u8) Error![]const u8 {
    const n = std.mem.count(u8, s, "\x00");
    if (n == 0) return s;
    const out = try it.alloc().alloc(u8, s.len + n);
    var j: usize = 0;
    for (s) |c| {
        if (c == 0) {
            out[j] = 0xC0;
            out[j + 1] = 0x80;
            j += 2;
        } else {
            out[j] = c;
            j += 1;
        }
    }
    return out;
}

/// `s` with each C0 80 as U+0000. With `copy`, the text is always a
/// copy in the interp; else only text with a C0 80 is copied.
pub fn fromModified(it: *Interp, s: []const u8, copy: bool) Error![]const u8 {
    @import("../stringcmd.zig").noteForeignText();
    if (std.mem.indexOf(u8, s, "\xc0\x80") == null) return if (copy) try it.alloc().dupe(u8, s) else s;
    const out = try it.alloc().alloc(u8, s.len);
    var n: usize = 0;
    var i: usize = 0;
    while (i < s.len) : (i += 1) {
        out[n] = s[i];
        if (s[i] == 0xC0 and i + 1 < s.len and s[i + 1] == 0x80) {
            out[n] = 0;
            i += 1;
        }
        n += 1;
    }
    return out[0..n];
}

/// The error code of the command of a package that runs, when a slot
/// such as `Tcl_Canceled` gives one. `resultOf` takes it.
pub threadlocal var pending_code: ?Value = null;

/// The error state that a command of a package gives with its error
/// or its return (`errSet`). `resultOf` takes it.
const ErrState = struct {
    info: ?[]const u8,
    line: u32,
    ret_code: i64,
    ret_level: i64,
};
threadlocal var pending_err: ?ErrState = null;

/// The value of a command of a package with code `code` and result `r`,
/// or the error of ztcl for the code.
pub fn resultOf(it: *Interp, code: i32, r: Value) Error!Value {
    const pc = pending_code;
    pending_code = null;
    const pe = pending_err;
    pending_err = null;
    return switch (code) {
        0 => r,
        2 => blk: {
            it.result = r;
            if (pe) |e| {
                it.ret_code = @fromBackingInt(@intCast(@as(u32, @intCast(std.math.clamp(e.ret_code, 0, std.math.maxInt(u32))))));
                it.ret_level = @intCast(std.math.clamp(e.ret_level, 0, std.math.maxInt(u32)));
                if (e.ret_code == 1) setInfo(it, pc, e) catch {};
            }
            break :blk error.TclReturn;
        },
        // Tcl keeps the result of a break or a continue.
        3 => blk: {
            it.result = r;
            break :blk error.TclBreak;
        },
        4 => blk: {
            it.result = r;
            break :blk error.TclContinue;
        },
        // A code of its own, such as 7, stays that code, as in Tcl.
        5...std.math.maxInt(i32) => blk: {
            it.result = r;
            it.err.custom_code = @intCast(code);
            break :blk error.TclCustom;
        },
        else => blk: {
            it.result = r;
            it.err.code = pc orelse .{ .str = "NONE" };
            if (pe) |e| try setInfo(it, pc, e);
            break :blk error.TclError;
        },
    };
}

/// The error info and the error line of a package. With no error info,
/// the error info of ztcl starts again from the result.
fn setInfo(it: *Interp, pc: ?Value, e: ErrState) Error!void {
    if (pc) |c| it.err.code = c;
    if (e.line != 0) it.err.line = e.line;
    it.err.info = .empty;
    it.err.active = false;
    if (e.info) |t| {
        try it.err.info.appendSlice(it.alloc(), t);
        it.err.active = true;
    }
}

/// The error state of ztcl after an error, for the package: the list
/// {errorCode errorInfo errorLine}.
pub fn errGet(it: *Interp, out: *Arg) i32 {
    const info: []const u8 = if (it.err.active) it.err.info.items else it.str(it.result) catch "";
    const items = [_]Value{ it.err.code, .{ .str = info }, .{ .int = it.err.line } };
    const l = value.newList(it.alloc(), &items) catch return codeOf(it, error.OutOfMemory, out);
    put(it, l, out);
    return 0;
}

/// Takes the error state of a command of a package: the list
/// {errorCode errorInfo hasInfo errorLine returnCode returnLevel}.
pub fn errSet(it: *Interp, a: *const Arg) i32 {
    const v = valueOf(it, a.*) catch return 1;
    const items = if (v == .list) v.list.items() else return 1;
    if (items.len != 6) return 1;
    const int = struct {
        fn f(x: *Interp, y: Value) i64 {
            return x.int(y) catch 0;
        }
    }.f;
    const empty = if (items[0] == .str) items[0].str.len == 0 else false;
    if (!empty) pending_code = items[0];
    pending_err = .{
        .info = if (int(it, items[2]) != 0) (it.str(items[1]) catch null) else null,
        .line = @intCast(std.math.clamp(int(it, items[3]), 0, std.math.maxInt(u32))),
        .ret_code = int(it, items[4]),
        .ret_level = int(it, items[5]),
    };
    return 0;
}

/// Sets `out` to `v`.
fn put(it: *Interp, v: Value, out: *Arg) void {
    out.* = argOf(it, v) catch .{ .kind = 0, .len = 13, .bits = @intFromPtr("out of memory".ptr) };
}

/// The code of Tcl of `e`, with the result of the interp in `out`.
pub fn codeOf(it: *Interp, e: Error, out: *Arg) i32 {
    return switch (e) {
        error.TclReturn => blk: {
            put(it, it.result, out);
            break :blk 2;
        },
        // Tcl keeps the result of a break, a continue, and a code of a
        // script's own, such as 7.
        error.TclBreak => blk: {
            put(it, it.result, out);
            break :blk 3;
        },
        error.TclContinue => blk: {
            put(it, it.result, out);
            break :blk 4;
        },
        error.TclCustom => blk: {
            put(it, it.result, out);
            break :blk @intCast(it.customCode());
        },
        error.TclError => blk: {
            put(it, it.result, out);
            break :blk 1;
        },
        else => blk: {
            const n = @errorName(e);
            out.* = .{ .kind = 0, .len = @intCast(n.len), .bits = @intFromPtr(n.ptr) };
            break :blk 1;
        },
    };
}

/// Makes command `name` with the function `f` and the data `ctx`.
/// Makes the C command `name`. A name is from the global namespace, as
/// in `Tcl_CreateObjCommand` of Tcl (tclBasic.c): "::a::b" and "a::b" are
/// the same command, and the namespace `a` is made when it is new. The
/// table keeps the name without the leading `::`, the key of
/// `commandKey`.
pub fn command(it: *Interp, qualified: []const u8, f: interp_mod.NativeFn, ctx: ?*anyopaque) Error!*interp_mod.Command {
    const a = it.alloc();
    const name = std.mem.trimStart(u8, qualified, ":");
    if (std.mem.lastIndexOf(u8, name, "::")) |i| _ = try it.internNs(name[0..i]);
    const n = try a.dupe(u8, name);
    const c = try a.create(interp_mod.Command);
    c.* = .{ .name = n, .impl = .{ .native = f }, .ctx = ctx };
    const prev = it.commands.get(n);
    try it.commands.put(a, n, c);
    it.epoch += 1;
    // The command that the new one replaces is deleted, as in Tcl: its
    // delete proc runs.
    if (prev) |old| if (old.on_delete) |od| od(it, old);
    return c;
}

/// Each eval in a deleted interp fails. A cancel ends one eval only, so
/// each eval sets it again.
fn refuseDeleted(it: *Interp) void {
    if (it.doomed) it.cancelEval(true, Interp.deleted_text) catch {};
}

/// Runs a script in the current frame, or at the global level with
/// TCL_EVAL_GLOBAL. The compiled script of the same text comes from the
/// text cache of the interp.
pub fn eval(it: *Interp, text: []const u8, flags: c_int, out: *Arg) i32 {
    const run = struct {
        fn f(i: *Interp, t0: []const u8, global: bool) Error!Value {
            // The text is in the memory of the package, and the next call
            // can write over it. The text cache keeps a copy, but a script
            // longer than the cache compiles in place, and its procs keep
            // slices of the text. So a long script gets its own copy. A
            // U+0000 of the script comes as C0 80.
            const t1 = try fromModified(i, t0, false);
            const t = if (t1.ptr == t0.ptr and t0.len > interp_mod.text_cache_max) try i.alloc().dupe(u8, t0) else t1;
            // A call of a program of libztcl with no script of ztcl
            // running is a top-level eval: it sets the scan range of the
            // collector, and an error ends there and sets errorInfo.
            if (i.heap.scopes == 0) return i.evalTop(try i.scriptOfText(t));
            if (global) {
                var buf: std.ArrayList(u8) = .empty;
                try buf.appendSlice(i.alloc(), "uplevel #0 ");
                try value.appendElement(i.alloc(), &buf, t, false);
                return i.evalScript(try i.scriptOfText(buf.items));
            }
            return i.evalScript(try i.scriptOfText(t));
        }
    }.f;
    if (flags & ALLOW_EXCEPTIONS != 0 and it.heap.scopes == 0) it.allow_exceptions = true;
    defer it.allow_exceptions = false;
    refuseDeleted(it);
    if (run(it, text, flags & TCL_EVAL_GLOBAL != 0)) |v| {
        put(it, v, out);
        return 0;
    } else |e| return codeOf(it, e, out);
}

/// `eval` of `text`, the words of one command, where each word of
/// `words` that is not text keeps its value: an int, a double, or a list
/// (`Tcl_EvalObjv`, ztcl#1974). The text gives the other words and the
/// trace of an error. `TCL_EVAL_GLOBAL` inside a running script runs
/// `uplevel #0` with the list of the words, as `_tkinter` asks in a
/// callback; at the top level the frame is the global one.
pub fn evalWords(it: *Interp, text: []const u8, words: *const Arg, flags: c_int, out: *Arg) i32 {
    const run = struct {
        fn f(i: *Interp, t0: []const u8, w: Arg, global: bool) Error!Value {
            if (global and i.heap.scopes != 0) {
                const g = try i.compile(try i.alloc().dupe(u8, "uplevel #0 {}"));
                g.cmds[0].words[2].kind = .{ .lit = try valueOf(i, w) };
                return i.evalScript(g);
            }
            // A script of its own: the cache of text can have a script of
            // the same text, and this one gets other words.
            const s = try i.compile(try i.alloc().dupe(u8, try fromModified(i, t0, false)));
            if (s.cmds.len == 1 and !s.cmds[0].has_expand and s.cmds[0].words.len == w.len) {
                const p: [*]const Arg = @ptrFromInt(@as(usize, @intCast(w.bits)));
                for (s.cmds[0].words, p[0..w.len]) |*word, a| {
                    if (a.kind != 0 and word.kind == .lit) word.kind = .{ .lit = try valueOf(i, a) };
                }
            }
            if (i.heap.scopes == 0) return i.evalTop(s);
            return i.evalScript(s);
        }
    }.f;
    refuseDeleted(it);
    if (run(it, text, words.*, flags & TCL_EVAL_GLOBAL != 0)) |v| {
        put(it, v, out);
        return 0;
    } else |e| return codeOf(it, e, out);
}

/// Deletes command `name`.
pub fn delete(it: *Interp, name: []const u8, out: *Arg) i32 {
    // A delete proc can delete another command of its deleted interp: the
    // `rename` is no eval of the script.
    // The script that runs in the interp still ends after it.
    const stops = if (it.doomed) blk: {
        var msg: [Interp.cancel_max]u8 = undefined;
        break :blk it.takeCancel(&msg).bits != 0;
    } else false;
    defer if (stops) it.cancelEval(true, Interp.deleted_text) catch {};
    var buf: std.ArrayList(u8) = .empty;
    buf.appendSlice(it.alloc(), "rename ") catch |e| return codeOf(it, e, out);
    value.appendElement(it.alloc(), &buf, name, false) catch |e| return codeOf(it, e, out);
    buf.appendSlice(it.alloc(), " {}") catch |e| return codeOf(it, e, out);
    // A delete of the C API runs no execution trace.
    it.traces.quiet += 1;
    defer it.traces.quiet -= 1;
    _ = it.eval(buf.items) catch |e| return codeOf(it, e, out);
    return 0;
}

/// Provides package `name` at `version`.
pub fn provide(it: *Interp, name: []const u8, version: []const u8, out: *Arg) i32 {
    // An interp with no command `package` keeps no versions.
    if (it.findCommand("package") == null) return 0;
    var buf: std.ArrayList(u8) = .empty;
    buf.appendSlice(it.alloc(), "package provide ") catch |e| return codeOf(it, e, out);
    value.appendElement(it.alloc(), &buf, name, false) catch |e| return codeOf(it, e, out);
    buf.append(it.alloc(), ' ') catch |e| return codeOf(it, e, out);
    value.appendElement(it.alloc(), &buf, version, false) catch |e| return codeOf(it, e, out);
    _ = it.eval(buf.items) catch |e| return codeOf(it, e, out);
    return 0;
}

pub const Op = @import("host.zig").Op;

/// The commands that `Tcl_MakeSafe` hides, as the safe interps of Tcl 8.6
/// do.
const unsafe_commands = [_][]const u8{ "cd", "exec", "exit", "fconfigure", "file", "glob", "load", "open", "pwd", "socket", "source", "unload" };

/// Runs operation `op` (`Op`) of the typed call `host.call` for a C
/// package with the arguments `args`. `H` maps an interp to its handle
/// (`handleOf`) and a handle to its interp (`interpOf`). Gives the code
/// of Tcl, and the value or the message in `out`.
pub fn call(it: *Interp, op: u32, args: []const Arg, out: *Arg, comptime H: type) i32 {
    // An operation can run a script, such as the setup of a child. The
    // scan of the collector starts at this frame, so the values of the
    // operation stay alive during it.
    it.enterHost();
    defer it.leaveHost();
    const r = callRun(it, op, args, H) catch |e| return codeOf(it, e, out);
    put(it, r, out);
    return 0;
}

fn callRun(it: *Interp, op: u32, args: []const Arg, comptime H: type) Error!Value {
    const vals = try it.alloc().alloc(Value, args.len);
    for (args, vals) |a, *v| v.* = try valueOf(it, a);
    const info = @typeInfo(Op).@"enum";
    inline for (info.field_names, info.field_values) |name, val| {
        if (op == val) {
            const F = @field(ops, name);
            const P = @typeInfo(@TypeOf(F)).@"fn".param_types[1].?;
            // A fixed array takes that count of arguments, and a slice
            // takes them all.
            const need = if (@typeInfo(P) == .array) @typeInfo(P).array.len else 0;
            if (vals.len < need) return it.fail("the operation {s} needs {d} arguments", .{ name, need });
            return F(it, if (@typeInfo(P) == .array) vals[0..need].* else vals, H);
        }
    }
    return it.fail("unknown host operation {d}", .{op});
}

/// The namespace key of the full name `v` ("::a::b" is "a::b", "::" is
/// ""), or null for an empty word: the current namespace.
fn spaceOf(it: *Interp, v: Value) Error!?[]const u8 {
    const t = try it.str(v);
    if (t.len == 0) return null;
    return std.mem.trimStart(u8, t, ":");
}

/// The namespace of the first argument of a namespace operation.
fn spaceArg(it: *Interp, args: []const Value) Error![]const u8 {
    if (args.len == 0) return it.fail("the operation needs a namespace", .{});
    return try spaceOf(it, args[0]) orelse it.ns;
}

/// Calls the native command `name` of the interp with the words `args`,
/// with no script. The interp has the command only with its capability.
fn callNative(it: *Interp, comptime name: []const u8, args: []const Value) Error!Value {
    try needCommand(it, name, true);
    const c = it.findCommand(name).?;
    if (c.impl != .native) return it.fail("\"{s}\" is not a command of ztcl", .{name});
    const argv = try it.alloc().alloc(Value, args.len + 1);
    argv[0] = .{ .str = name };
    @memcpy(argv[1..], args);
    return c.impl.native(it, argv, null);
}

/// True in the WebAssembly library of C packages, where a layer of a
/// package has a channel of ztcl with the driver `wdrv.zig` (#2445).
const linked = @import("../sys.zig").cext_wasm;

fn zhooks() type {
    return if (linked) @import("zhooks.zig") else struct {};
}

fn wdrv() type {
    return if (linked) @import("wdrv.zig") else struct {};
}

/// The driver `wdrv.zig` of the layer LAYER of the package of the
/// running call, for `zhooks.zig`.
fn Linked(comptime H: type) type {
    return struct {
        layer: u32,
        mask: i64,
        const Self = @This();
        fn of(it: *Interp, layer: Value, mask: Value) Error!Self {
            if (comptime !linked) return it.fail("no channels of packages", .{});
            return .{ .layer = @intCast(try it.int(layer)), .mask = try it.int(mask) };
        }
        pub fn make(self: Self, it: *Interp, name: []const u8) Error!*@import("../chan.zig").Channel {
            return wdrv().create(it, H.pkg(), self.layer, self.mask, name);
        }
    };
}

/// The typed channel functions of the core, or `NoChan` in a build with
/// no channels, and in the WebAssembly library, whose `puts` goes to the
/// embedder until its packages have channels of ztcl (#2445).
fn chanMod() type {
    const sys = @import("../sys.zig");
    if (comptime linked) return Mix;
    return if (sys.channels) @import("../chan.zig") else NoChan;
}

/// With linked channels, a channel of a package goes to the channels of
/// ztcl, and each other name to the commands of the embedder, as with
/// no channels: stdout of a package reaches the page.
const Mix = struct {
    const C = @import("../chan.zig");
    fn ours(it: *Interp, name: []const u8) bool {
        const zc = zhooks().lookup(it, name) orelse return false;
        return wdrv().driverOf(zc) != null;
    }
    fn Fwd(comptime f: []const u8) type {
        return struct {
            fn call(it: *Interp, name: []const u8, rest: anytype) @typeInfo(@TypeOf(@field(C, f))).@"fn".return_type.? {
                return if (ours(it, name)) @call(.auto, @field(C, f), .{ it, name } ++ rest) else @call(.auto, @field(NoChan, f), .{ it, name } ++ rest);
            }
        };
    }
    fn slotRead(it: *Interp, name: []const u8, n: ?i64) Error!Value {
        return Fwd("slotRead").call(it, name, .{n});
    }
    fn slotWrite(it: *Interp, name: []const u8, t: []const u8) Error!Value {
        return Fwd("slotWrite").call(it, name, .{t});
    }
    fn slotClose(it: *Interp, name: []const u8) Error!void {
        return Fwd("slotClose").call(it, name, .{});
    }
    fn slotGets(it: *Interp, name: []const u8) Error!Value {
        return Fwd("slotGets").call(it, name, .{});
    }
    fn slotFlush(it: *Interp, name: []const u8) Error!void {
        return Fwd("slotFlush").call(it, name, .{});
    }
    fn slotSeek(it: *Interp, name: []const u8, o: i64, w: []const u8) Error!void {
        return Fwd("slotSeek").call(it, name, .{ o, w });
    }
    fn slotTell(it: *Interp, name: []const u8) Error!Value {
        return Fwd("slotTell").call(it, name, .{});
    }
    fn slotEof(it: *Interp, name: []const u8) Error!Value {
        return Fwd("slotEof").call(it, name, .{});
    }
    fn slotBlocked(it: *Interp, name: []const u8) Error!Value {
        return Fwd("slotBlocked").call(it, name, .{});
    }
    fn slotConfigure(it: *Interp, name: []const u8, w: []const Value) Error!Value {
        return Fwd("slotConfigure").call(it, name, .{w});
    }
    fn slotUngets(it: *Interp, name: []const u8, t: []const u8, e: bool) Error!Value {
        return Fwd("slotUngets").call(it, name, .{ t, e });
    }
    fn slotState(it: *Interp, name: []const u8) Error!Value {
        return Fwd("slotState").call(it, name, .{});
    }
    fn slotPending(it: *Interp, dir: []const u8, name: []const u8) Error!Value {
        return if (ours(it, name)) C.slotPending(it, dir, name) else NoChan.slotPending(it, dir, name);
    }
    const channelNames = C.channelNames;
    const slotPipe = NoChan.slotPipe;
};

/// The channel functions of a build with no channels: each one calls
/// the native command of the interp with the words of the command, as
/// `puts` to stdout of the embedder.
const NoChan = struct {
    fn str(s: []const u8) Value {
        return .{ .str = s };
    }
    fn slotRead(it: *Interp, name: []const u8, n: ?i64) Error!Value {
        if (n) |k| return callNative(it, "read", &.{ str(name), .{ .int = k } });
        return callNative(it, "read", &.{str(name)});
    }
    fn slotWrite(it: *Interp, name: []const u8, text: []const u8) Error!Value {
        _ = try callNative(it, "puts", &.{ str("-nonewline"), str(name), str(text) });
        return .{ .int = @intCast(text.len) };
    }
    fn slotClose(it: *Interp, name: []const u8) Error!void {
        _ = try callNative(it, "close", &.{str(name)});
    }
    fn slotGets(it: *Interp, name: []const u8) Error!Value {
        const line = try callNative(it, "gets", &.{str(name)});
        const eof = try it.int(try callNative(it, "eof", &.{str(name)}));
        const t = try it.str(line);
        return value.newList(it.alloc(), &.{ .{ .int = if (t.len == 0 and eof != 0) -1 else @intCast(@import("../cmds.zig").charCount(t)) }, line });
    }
    fn slotFlush(it: *Interp, name: []const u8) Error!void {
        _ = try callNative(it, "flush", &.{str(name)});
    }
    fn slotSeek(it: *Interp, name: []const u8, offset: i64, whence: []const u8) Error!void {
        _ = try callNative(it, "seek", &.{ str(name), .{ .int = offset }, str(whence) });
    }
    fn slotTell(it: *Interp, name: []const u8) Error!Value {
        return callNative(it, "tell", &.{str(name)});
    }
    fn slotEof(it: *Interp, name: []const u8) Error!Value {
        return callNative(it, "eof", &.{str(name)});
    }
    fn slotBlocked(it: *Interp, name: []const u8) Error!Value {
        return callNative(it, "fblocked", &.{str(name)});
    }
    fn slotPending(it: *Interp, dir: []const u8, name: []const u8) Error!Value {
        return callNative(it, "chan", &.{ str("pending"), str(dir), str(name) });
    }
    fn slotConfigure(it: *Interp, name: []const u8, words: []const Value) Error!Value {
        const argv = try it.alloc().alloc(Value, words.len + 1);
        argv[0] = str(name);
        @memcpy(argv[1..], words);
        return callNative(it, "fconfigure", argv);
    }
    fn slotUngets(it: *Interp, _: []const u8, _: []const u8, _: bool) Error!Value {
        return it.fail("Tcl_Ungets needs the channel commands of ztcl", .{});
    }
    fn slotState(it: *Interp, name: []const u8) Error!Value {
        _ = slotConfigure(it, name, &.{str("-blocking")}) catch |e| {
            if (e == error.OutOfMemory or it.uncatchable()) return e;
            return value.newList(it.alloc(), &.{ .{ .int = 1 }, .{ .int = -1 }, .{ .int = -1 } });
        };
        return value.newList(it.alloc(), &.{ .{ .int = 0 }, try slotPending(it, "input", name), try slotPending(it, "output", name) });
    }
    fn channelNames(it: *Interp, pat: ?[]const u8) Error!Value {
        return callNative(it, "chan", &.{ str("names"), str(pat orelse "*") });
    }
    fn slotPipe(it: *Interp) Error!Value {
        return callNative(it, "chan", &.{str("pipe")});
    }
};

/// Fails as an eval of the command `name` would when the interp has no
/// such command, such as an interp with no channels. `ok` is false for
/// a call with too few arguments.
/// `needCommand`, but a channel of a package in the WebAssembly library
/// needs no capability: it is the package's own (#2445).
fn needChan(it: *Interp, comptime name: []const u8, ok: bool, chan: Value) Error!void {
    if (comptime linked) if (ok) if (zhooks().lookup(it, try it.str(chan))) |zc| if (wdrv().driverOf(zc) != null) return;
    return needCommand(it, name, ok);
}

fn needCommand(it: *Interp, comptime name: []const u8, ok: bool) Error!void {
    if (!ok) return it.fail("the operation needs a channel name", .{});
    if (it.findCommand(name) == null) return it.failWords(&.{ "TCL", "LOOKUP", "COMMAND", name }, "invalid command name \"{s}\"", .{name});
}

/// The options of the `TCL_REG_*` bits of `flags`. The bits of the
/// syntax are a prefix of the pattern.
fn reOptions(it: *Interp, flags: Value) Error!@import("../regex.zig").Options {
    const f = try it.int(flags);
    return .{ .nocase = f & 0o10 != 0, .expanded = f & 0o40 != 0, .linestop = f & 0o100 != 0, .lineanchor = f & 0o200 != 0 };
}

fn handleValue(comptime H: type, x: ?*Interp) Error!Value {
    const p = x orelse return .{ .int = 0 };
    return .{ .int = try H.handleOf(p) };
}

/// The operations of `call`, one for each name of `Op`. Each one takes
/// the interp, a fixed array of the arguments that it needs, and `H`.
pub const ops = struct {
    pub fn child(it: *Interp, args: [1]Value, comptime H: type) Error!Value {
        var cur = it;
        for (try it.list(args[0])) |w| {
            const c = cur.children.get(try it.str(w)) orelse return .{ .int = 0 };
            cur = c.it;
        }
        return handleValue(H, cur);
    }
    pub fn parent(it: *Interp, _: [0]Value, comptime H: type) Error!Value {
        return handleValue(H, it.parent);
    }
    pub fn path(it: *Interp, args: [1]Value, comptime H: type) Error!Value {
        const target = H.interpOf(@intCast(try it.int(args[0]))) orelse return it.fail("", .{});
        // The names from `it` down to `target`, last first.
        var names: std.ArrayList(Value) = .empty;
        var cur = target;
        while (cur != it) {
            const p = cur.parent orelse return it.fail("", .{});
            var iter = p.children.iterator();
            const name = while (iter.next()) |e| {
                if (e.value_ptr.*.it == cur) break e.key_ptr.*;
            } else return it.fail("", .{});
            try names.append(it.alloc(), .{ .str = name });
            cur = p;
        }
        std.mem.reverse(Value, names.items);
        return value.newList(it.alloc(), names.items);
    }
    pub fn is_safe(it: *Interp, _: [0]Value, comptime _: type) Error!Value {
        return .{ .int = @intFromBool(it.is_safe) };
    }
    pub fn make_safe(it: *Interp, _: [0]Value, comptime _: type) Error!Value {
        const child_mod = @import("../child.zig");
        it.is_safe = true;
        for (unsafe_commands) |n| {
            if (it.commands.get(n) != null) _ = try child_mod.hideCmd(it, it, n, n);
        }
        return Value.empty;
    }
    /// {name targetHandle word ...}
    pub fn alias(it: *Interp, args: []const Value, comptime H: type) Error!Value {
        if (args.len < 3) return it.fail("the operation alias needs 3 arguments", .{});
        const target = H.interpOf(@intCast(try it.int(args[1]))) orelse return it.fail("target interpreter not found", .{});
        return @import("../child.zig").makeAlias(it, it, try it.str(args[0]), target, args[2..]);
    }
    pub fn get_alias(it: *Interp, args: [1]Value, comptime H: type) Error!Value {
        const name = try it.str(args[0]);
        const al = try @import("../child.zig").aliasOf(it, name) orelse return it.fail("alias \"{s}\" not found", .{name});
        const items = try it.alloc().alloc(Value, al.words.len + 1);
        items[0] = try handleValue(H, al.target);
        @memcpy(items[1..], al.words);
        return value.newList(it.alloc(), items);
    }
    pub fn hide(it: *Interp, args: [2]Value, comptime _: type) Error!Value {
        return @import("../child.zig").hideCmd(it, it, try it.str(args[0]), try it.str(args[1]));
    }
    pub fn expose(it: *Interp, args: [2]Value, comptime _: type) Error!Value {
        return @import("../child.zig").exposeCmd(it, it, try it.str(args[0]), try it.str(args[1]));
    }
    pub fn recursion(it: *Interp, args: [1]Value, comptime _: type) Error!Value {
        const old = it.max_depth;
        const n = try it.int(args[0]);
        // Tcl_SetRecursionLimit: any limit above 0, as in Tcl.
        if (n > 0) it.max_depth = @intCast(n);
        return .{ .int = @intCast(old) };
    }
    pub fn active(it: *Interp, _: [0]Value, comptime _: type) Error!Value {
        // A script runs, also a top-level one, which has no level. The
        // host call of this op is one level of `nest` (`hostNative`).
        return .{ .int = @intFromBool(it.active > 0 or it.depth > 0 or it.nest > 1) };
    }
    /// {add name ops id} or {remove name ops id}: `H.target` makes the
    /// command value of the C command `id`, and `H.isTarget` finds it.
    pub fn var_trace(it: *Interp, args: [4]Value, comptime H: type) Error!Value {
        const trace = @import("../trace.zig");
        const name = try it.str(args[1]);
        const bits: u8 = @intCast(try it.int(args[2]) & 15);
        const id: u32 = @intCast(try it.int(args[3]));
        if (std.mem.eql(u8, try it.str(args[0]), "add")) {
            try trace.addTarget(it, name, bits, try H.target(it, id));
        } else _ = try trace.removeTarget(it, name, bits, id, H.isTarget);
        return Value.empty;
    }
    /// {add name ops id} or {remove name ops id}.
    pub fn cmd_trace(it: *Interp, args: [4]Value, comptime H: type) Error!Value {
        const trace = @import("../trace.zig");
        const name = try it.str(args[1]);
        const bits: u8 = @intCast(try it.int(args[2]) & 3);
        const id: u32 = @intCast(try it.int(args[3]));
        if (std.mem.eql(u8, try it.str(args[0]), "add")) {
            try trace.addCommandTarget(it, name, bits, try H.target(it, id));
        } else try trace.removeCommandTarget(it, name, bits, id, H.isTarget);
        return Value.empty;
    }
    /// {add id level strict} or {remove id}.
    pub fn exec_target(it: *Interp, args: []const Value, comptime H: type) Error!Value {
        const trace = @import("../trace.zig");
        if (args.len < 2) return it.fail("the operation exec_target needs 2 arguments", .{});
        const id: u32 = @intCast(try it.int(args[1]));
        if (std.mem.eql(u8, try it.str(args[0]), "add")) {
            if (args.len < 4) return it.fail("the operation exec_target needs 4 arguments", .{});
            const level = try it.int(args[2]);
            // A level of 0 or less traces each level, as in Tcl.
            try trace.addExecTarget(it, try H.target(it, id), if (level <= 0) std.math.maxInt(u32) else @intCast(@min(level, std.math.maxInt(u32))), try it.int(args[3]) != 0);
        } else _ = trace.removeExecTarget(it, id, H.isTarget);
        return Value.empty;
    }
    /// {add name level strict} or {remove name}.
    pub fn exec_hook(it: *Interp, args: []const Value, comptime _: type) Error!Value {
        const trace = @import("../trace.zig");
        if (args.len < 2) return it.fail("the operation exec_hook needs 2 arguments", .{});
        const name = try it.str(args[1]);
        if (std.mem.eql(u8, try it.str(args[0]), "remove")) return .{ .int = @intFromBool(trace.removeExecHook(it, name)) };
        if (args.len < 4) return it.fail("the operation exec_hook needs 4 arguments", .{});
        const level = try it.int(args[2]);
        // The namespace of the hidden command, with no trace.
        it.traces.quiet += 1;
        defer it.traces.quiet -= 1;
        _ = try it.eval("namespace eval ::tcl::cext {}");
        try trace.addExecHook(it, name, @intCast(std.math.clamp(level, 0, std.math.maxInt(u32))), try it.int(args[3]) != 0);
        return Value.empty;
    }
    pub fn var_get(it: *Interp, args: [1]Value, comptime _: type) Error!Value {
        return it.getVar(try it.str(args[0]));
    }
    pub fn var_set(it: *Interp, args: [2]Value, comptime _: type) Error!Value {
        try it.setVar(try it.str(args[0]), args[1]);
        return Value.empty;
    }
    pub fn var_unset(it: *Interp, args: [2]Value, comptime _: type) Error!Value {
        try @import("../cmds.zig").unsetVar(it, try it.str(args[0]), try it.int(args[1]) != 0);
        return Value.empty;
    }
    pub fn re_about(it: *Interp, args: [2]Value, comptime _: type) Error!Value {
        const regex = @import("../regex.zig");
        const re = try regex.compile(it, try it.str(args[0]), try reOptions(it, args[1]));
        return (try it.list(try regex.aboutValue(it, re)))[0];
    }
    pub fn re_exec(it: *Interp, args: [4]Value, comptime _: type) Error!Value {
        const regex = @import("../regex.zig");
        const re = try regex.compile(it, try it.str(args[0]), try reOptions(it, args[1]));
        const s = try it.str(args[2]);
        var m = try regex.Matcher.init(it, re, s);
        // The byte offset of character `start`.
        var at: usize = 0;
        var k = try it.int(args[3]);
        while (k > 0 and at < s.len) : (k -= 1) at += @import("../ucd.zig").next(s, at).len;
        if (!try m.search(at)) return value.newList(it.alloc(), &.{});
        const out = try it.alloc().alloc(Value, re.ncap);
        for (out, 0..) |*o, j| o.* = try regex.capValue(it, &m, j, true);
        return value.newList(it.alloc(), out);
    }
    pub fn math_funcs(it: *Interp, args: []const Value, comptime _: type) Error!Value {
        return @import("../cmds.zig").mathFuncs(it, if (args.len > 0) try it.str(args[0]) else null);
    }
    pub fn cmd_count(it: *Interp, _: [0]Value, comptime _: type) Error!Value {
        return .{ .int = @import("../cmds.zig").cmdCount(it) };
    }
    pub fn child_create(it: *Interp, args: [2]Value, comptime _: type) Error!Value {
        // A child needs the capability `interp`, as the command does.
        if (it.capabilities & @backingInt(interp_mod.Capability.interp) == 0)
            return it.failWords(&.{ "TCL", "LOOKUP", "COMMAND", "::interp" }, "invalid command name \"::interp\"", .{});
        return @import("../child.zig").createPath(it, args[0], try it.int(args[1]) != 0, false, it.tcl, null, null);
    }
    pub fn ns_find(it: *Interp, args: [2]Value, comptime _: type) Error!Value {
        const ns = @import("../ns.zig");
        const space = (try ns.findSpace(it, try it.str(args[0]), try spaceOf(it, args[1]) orelse it.ns)) orelse return Value.empty;
        return ns.fullName(it, space);
    }
    pub fn ns_current(it: *Interp, _: [0]Value, comptime _: type) Error!Value {
        return @import("../ns.zig").fullName(it, it.ns);
    }
    pub fn ns_create(it: *Interp, args: [1]Value, comptime _: type) Error!Value {
        const ns = @import("../ns.zig");
        return ns.fullName(it, try ns.createSpace(it, try it.str(args[0])));
    }
    pub fn ns_delete(it: *Interp, args: [1]Value, comptime _: type) Error!Value {
        return @import("../ns.zig").deleteSpaces(it, &args);
    }
    pub fn ns_export(it: *Interp, args: []const Value, comptime _: type) Error!Value {
        return @import("../ns.zig").exportIn(it, try spaceArg(it, args), args[1..]);
    }
    pub fn ns_import(it: *Interp, args: []const Value, comptime _: type) Error!Value {
        return @import("../ns.zig").importIn(it, try spaceArg(it, args), args[1..]);
    }
    pub fn ns_forget(it: *Interp, args: []const Value, comptime _: type) Error!Value {
        return @import("../ns.zig").forgetIn(it, try spaceArg(it, args), args[1..]);
    }
    pub fn ns_unknown(it: *Interp, args: []const Value, comptime _: type) Error!Value {
        return @import("../ns.zig").unknownIn(it, try spaceArg(it, args), args[1..]);
    }
    pub fn limit_self(it: *Interp, args: [6]Value, comptime _: type) Error!Value {
        const lim = @import("../interplimit.zig");
        const v: ?u64 = if ((try it.str(args[0])).len == 0) null else @intCast(@max(try it.int(args[0]), 0));
        const end: ?i64 = if ((try it.str(args[1])).len == 0) null else try it.int(args[1]);
        const f: usize = @intCast(try it.int(args[4]));
        const ctx: usize = @intCast(try it.int(args[5]));
        try lim.setSelf(it, v, end, @intCast(@max(try it.int(args[2]), 1)), @intCast(@max(try it.int(args[3]), 1)), if (f == 0) null else @ptrFromInt(f), if (ctx == 0) null else @ptrFromInt(ctx));
        return Value.empty;
    }
    pub fn limit_out(it: *Interp, _: [0]Value, comptime _: type) Error!Value {
        return .{ .int = @import("../interplimit.zig").selfOut(it) };
    }
    pub fn ens_exists(it: *Interp, args: [1]Value, comptime _: type) Error!Value {
        return .{ .int = @intFromBool(try @import("../ns.zig").ensembleExists(it, try it.str(args[0]))) };
    }
    pub fn ens_create(it: *Interp, args: [3]Value, comptime _: type) Error!Value {
        return @import("../ns.zig").ensembleCreate(it, try spaceOf(it, args[0]) orelse it.ns, try it.str(args[1]), try it.int(args[2]) != 0);
    }
    pub fn ens_get(it: *Interp, args: [2]Value, comptime _: type) Error!Value {
        return @import("../ns.zig").ensembleGet(it, try it.str(args[0]), try it.str(args[1]));
    }
    pub fn ens_set(it: *Interp, args: [3]Value, comptime _: type) Error!Value {
        try @import("../ns.zig").ensembleSet(it, try it.str(args[0]), try it.str(args[1]), args[2]);
        return Value.empty;
    }
    pub fn chan_read(it: *Interp, args: []const Value, comptime _: type) Error!Value {
        try needChan(it, "read", args.len >= 1, if (args.len >= 1) args[0] else Value.empty);
        return chanMod().slotRead(it, try it.str(args[0]), if (args.len > 1) try it.int(args[1]) else null);
    }
    pub fn chan_write(it: *Interp, args: [2]Value, comptime _: type) Error!Value {
        try needChan(it, "puts", true, args[0]);
        return chanMod().slotWrite(it, try it.str(args[0]), try it.str(args[1]));
    }
    pub fn chan_close(it: *Interp, args: [1]Value, comptime _: type) Error!Value {
        try needChan(it, "close", true, args[0]);
        try chanMod().slotClose(it, try it.str(args[0]));
        return Value.empty;
    }
    pub fn chan_gets(it: *Interp, args: [1]Value, comptime _: type) Error!Value {
        try needChan(it, "gets", true, args[0]);
        return chanMod().slotGets(it, try it.str(args[0]));
    }
    pub fn chan_flush(it: *Interp, args: [1]Value, comptime _: type) Error!Value {
        // A library with no `flush` writes each `puts` at once.
        if (comptime !linked) if (it.findCommand("flush") == null) return Value.empty;
        try chanMod().slotFlush(it, try it.str(args[0]));
        return Value.empty;
    }
    pub fn chan_seek(it: *Interp, args: [3]Value, comptime _: type) Error!Value {
        try needChan(it, "seek", true, args[0]);
        try chanMod().slotSeek(it, try it.str(args[0]), try it.int(args[1]), try it.str(args[2]));
        return Value.empty;
    }
    pub fn chan_tell(it: *Interp, args: [1]Value, comptime _: type) Error!Value {
        try needChan(it, "tell", true, args[0]);
        return chanMod().slotTell(it, try it.str(args[0]));
    }
    pub fn chan_eof(it: *Interp, args: [1]Value, comptime _: type) Error!Value {
        try needChan(it, "eof", true, args[0]);
        return chanMod().slotEof(it, try it.str(args[0]));
    }
    pub fn chan_blocked(it: *Interp, args: [1]Value, comptime _: type) Error!Value {
        try needChan(it, "fblocked", true, args[0]);
        return chanMod().slotBlocked(it, try it.str(args[0]));
    }
    pub fn chan_pending(it: *Interp, args: [2]Value, comptime _: type) Error!Value {
        try needChan(it, "chan", true, args[1]);
        return chanMod().slotPending(it, try it.str(args[0]), try it.str(args[1]));
    }
    pub fn chan_configure(it: *Interp, args: []const Value, comptime _: type) Error!Value {
        try needChan(it, "fconfigure", args.len >= 1, if (args.len >= 1) args[0] else Value.empty);
        return chanMod().slotConfigure(it, try it.str(args[0]), args[1..]);
    }
    pub fn chan_ungets(it: *Interp, args: [3]Value, comptime _: type) Error!Value {
        try needChan(it, "chan", true, args[0]);
        return chanMod().slotUngets(it, try it.str(args[0]), try it.str(args[1]), try it.int(args[2]) != 0);
    }
    pub fn chan_state(it: *Interp, args: [1]Value, comptime _: type) Error!Value {
        try needChan(it, "fconfigure", true, args[0]);
        try needChan(it, "chan", true, args[0]);
        return chanMod().slotState(it, try it.str(args[0]));
    }
    pub fn chan_names(it: *Interp, args: []const Value, comptime _: type) Error!Value {
        if (comptime !linked) try needCommand(it, "chan", true);
        return chanMod().channelNames(it, if (args.len > 0) try it.str(args[0]) else null);
    }
    pub fn chan_pipe(it: *Interp, _: [0]Value, comptime _: type) Error!Value {
        try needCommand(it, "chan", true);
        return chanMod().slotPipe(it);
    }
    pub fn chan_open(it: *Interp, args: []const Value, comptime _: type) Error!Value {
        return callNative(it, "open", args);
    }
    pub fn chan_socket(it: *Interp, args: []const Value, comptime _: type) Error!Value {
        return callNative(it, "socket", args);
    }
    pub fn link_create(it: *Interp, args: [3]Value, comptime H: type) Error!Value {
        if (comptime !linked) return it.fail("no channels of packages", .{});
        const L = try Linked(H).of(it, args[1], args[2]);
        return .{ .str = try zhooks().create(it, try it.str(args[0]), L) };
    }
    pub fn link_rename(it: *Interp, args: [2]Value, comptime _: type) Error!Value {
        if (comptime !linked) return it.fail("no channels of packages", .{});
        return .{ .int = @intFromBool(try zhooks().rename(it, try it.str(args[0]), try it.str(args[1]))) };
    }
    pub fn link_drop(it: *Interp, args: [1]Value, comptime _: type) Error!Value {
        if (comptime !linked) return it.fail("no channels of packages", .{});
        try zhooks().unregister(it, try it.str(args[0]));
        return Value.empty;
    }
    pub fn link_stack(it: *Interp, args: [3]Value, comptime H: type) Error!Value {
        if (comptime !linked) return it.fail("no channels of packages", .{});
        const L = try Linked(H).of(it, args[1], args[2]);
        return .{ .str = try zhooks().stack(it, try it.str(args[0]), L) };
    }
    pub fn link_unstack(it: *Interp, args: [2]Value, comptime _: type) Error!Value {
        if (comptime !linked) return it.fail("no channels of packages", .{});
        try zhooks().unstack(it, try it.str(args[0]), try it.str(args[1]));
        return Value.empty;
    }
    pub fn link_notify(it: *Interp, args: [2]Value, comptime _: type) Error!Value {
        if (comptime !linked) return it.fail("no channels of packages", .{});
        const zc = zhooks().peek(it, try it.str(args[0])) orelse return Value.empty;
        const d = wdrv().driverOf(zc.state()) orelse return Value.empty;
        // The handlers of the scripts run now, as in Tcl. Those of an
        // interpreter with another heap run in the event loop.
        wdrv().notify(d, try it.int(args[1]));
        if (zc.link == null or zc.on(it).posted != 0) _ = @import("../chan.zig").extServe(it, it, zc.name) catch {};
        return Value.empty;
    }
    pub fn var_upvar(it: *Interp, args: [3]Value, comptime _: type) Error!Value {
        const cmds = @import("../cmds.zig");
        try cmds.upvar(it, try cmds.levelFrame(it, try it.str(args[0])), try it.str(args[1]), try it.str(args[2]));
        return Value.empty;
    }
};
