//! The core commands of the interpreter.
//!
//! No command opens a file, a socket, or a process, and no command reads
//! a clock. `puts` writes to the output callback of the interpreter.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("interp/interp.zig");
const value = @import("value.zig");
const bigint = @import("bigint.zig");
const expr = @import("expr.zig");
const infoframe = @import("infoframe.zig");
const format = @import("format.zig");
const noise = @import("noise.zig");
const more = @import("more.zig");
const regex = @import("regex.zig");
const features = @import("features.zig");
const ns = @import("ns.zig");
const ucd = @import("ucd.zig");
const trace = @import("trace.zig");
const coro = @import("coro.zig");
const Value = value.Value;
const Interp = interp.Interp;
const Cmd = interp.Cmd;
const Error = interp.Error;

pub fn register(it: *Interp) std.mem.Allocator.Error!void {
    try it.register("tcl::pkgconfig", cmdPkgconfig);
    const table = .{
        .{ "set", cmdSet },              .{ "unset", cmdUnset },        .{ "incr", cmdIncr },
        .{ "append", cmdAppend },        .{ "if", cmdIf },              .{ "while", cmdWhile },
        .{ "for", cmdFor },              .{ "foreach", cmdForeach },    .{ "lmap", cmdForeach },
        .{ "break", cmdBreak },          .{ "continue", cmdContinue },  .{ "proc", cmdProc },
        .{ "return", cmdReturn },        .{ "error", cmdError },        .{ "catch", cmdCatch },
        .{ "uplevel", cmdUplevel },      .{ "upvar", cmdUpvar },        .{ "global", cmdGlobal },
        .{ "expr", cmdExpr },            .{ "eval", cmdEval },          .{ "list", cmdList },
        .{ "lindex", cmdLindex },        .{ "llength", cmdLlength },    .{ "lappend", cmdLappend },
        .{ "lrange", cmdLrange },        .{ "lsearch", cmdLsearch },    .{ "lsort", more.cmdLsort },
        .{ "lreverse", cmdLreverse },    .{ "linsert", cmdLinsert },    .{ "lreplace", cmdLreplace },
        .{ "lassign", cmdLassign },      .{ "lrepeat", cmdLrepeat },    .{ "join", cmdJoin },
        .{ "split", cmdSplit },          .{ "concat", cmdConcat },      .{ "string", cmdString },
        .{ "format", format.cmdFormat }, .{ "info", cmdInfo },          .{ "puts", cmdPuts },
        .{ "switch", cmdSwitch },        .{ "rename", cmdRename },      .{ "apply", cmdApply },
        .{ "noise3", cmdNoise3 },        .{ "subst", cmdSubst },        .{ "lset", more.cmdLset },
        .{ "scan", more.cmdScan },       .{ "variable", cmdVariable },  .{ "namespace", ns.cmdNamespace },
        .{ "try", cmdTry },              .{ "throw", cmdThrow },        .{ "dict", @import("dict.zig").cmdDict },
        .{ "trace", trace.cmdTrace },    .{ "unknown", ns.cmdUnknown },
    };
    inline for (table) |t| try it.register(t[0], t[1]);
    if (comptime features.on("binary")) try it.register("binary", more.cmdBinary);
    if (comptime features.on("zlib")) try it.register("zlib", @import("zlib.zig").cmdZlib);
    if (comptime features.on("zlib")) try it.register("zlib::pkgconfig", @import("zlib.zig").cmdPkgconfig);
    if (comptime features.on("regexp")) {
        try it.register("regexp", regex.cmdRegexp);
        try it.register("regsub", regex.cmdRegsub);
    }
    try @import("mathns.zig").register(it);
    try @import("extra.zig").register(it);
    try coro.register(it);
    // The small `package` of the built-in modules.
    try @import("pkg.zig").registerBuiltin(it);
}

/// The direct form of a command site, or `.none`. The site must have a
/// literal name and no `{*}` word.
pub fn classify(command: *interp.Command, c: *Cmd) interp.Fast {
    if (command.impl != .native) return .none;
    const f = command.impl.native;
    const w = c.words;
    if (f == &cmdSet or f == &cmdIncr) {
        if (w.len < 2 or w[1].kind != .lit or w[1].kind.lit != .str) return .none;
        const name = w[1].kind.lit.str;
        // A plain local name: no array element and no namespace.
        if (name.len == 0 or std.mem.indexOfAny(u8, name, "(:") != null) return .none;
        if (f == &cmdSet) return if (w.len == 3) .set else .none;
        if (w.len == 2) {
            c.by = 1;
            return .incr;
        }
        if (w.len == 3 and w[2].kind == .lit and w[2].kind.lit == .int) {
            c.by = std.math.cast(i32, w[2].kind.lit.int) orelse return .none;
            return .incr;
        }
        return .none;
    }
    if (f == &cmdExpr) return if (w.len == 2 and w[1].kind == .lit) .expr else .none;
    if (f == &cmdIf) {
        for (w) |x| if (x.kind != .lit) return .none;
        if (w.len == 3) return .if_then;
        if (w.len == 5 and w[3].kind.lit == .str and eql(w[3].kind.lit.str, "else")) return .if_else;
    }
    return .none;
}

/// The function of a core command that the bytecode inlines.
pub fn coreFn(name: []const u8) ?interp.NativeFn {
    // The inline forms of vm.zig call this at comptime for each name.
    @setEvalBranchQuota(4000);
    const table = [_]struct { []const u8, interp.NativeFn }{
        .{ "set", cmdSet },                       .{ "incr", cmdIncr },       .{ "expr", cmdExpr },
        .{ "if", cmdIf },                         .{ "while", cmdWhile },     .{ "for", cmdFor },
        .{ "foreach", cmdForeach },               .{ "return", cmdReturn },   .{ "break", cmdBreak },
        .{ "continue", cmdContinue },             .{ "lappend", cmdLappend }, .{ "append", cmdAppend },
        .{ "dict", @import("dict.zig").cmdDict }, .{ "lindex", cmdLindex },   .{ "llength", cmdLlength },
        .{ "string", cmdString },                 .{ "switch", cmdSwitch },   .{ "lassign", cmdLassign },
        .{ "lset", more.cmdLset },                .{ "lmap", cmdForeach },    .{ "lreplace", cmdLreplace },
        .{ "linsert", cmdLinsert },               .{ "info", cmdInfo },       .{ "lrange", cmdLrange },
        .{ "global", cmdGlobal },
    };
    for (table) |e| if (eql(e[0], name)) return e[1];
    return null;
}

pub fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

// ---- Variables ----

fn cmdSet(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len == 3) {
        const name = try it.str(argv[1]);
        const res = try it.setVarResult(name, argv[2]);
        // A write trace can change the value, or unset the variable.
        return res;
    }
    if (argv.len == 2) return it.getVar(try it.str(argv[1]));
    return it.wrongArgs("set varName ?newValue?");
}

fn cmdUnset(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    var complain = true;
    var i: usize = 1;
    // As in Tcl: an optional -nocomplain, then one optional --.
    if (i < argv.len and eql(try it.str(argv[i]), "-nocomplain")) {
        complain = false;
        i += 1;
    }
    if (i < argv.len and eql(try it.str(argv[i]), "--")) i += 1;
    while (i < argv.len) : (i += 1) try unsetVar(it, try it.str(argv[i]), complain);
    return Value.empty;
}

/// Unsets variable `name` of the current frame, as `unset` does. With
/// `complain`, a variable that does not exist or a constant is an error.
/// The C slot `Tcl_UnsetVar2` calls it too.
pub fn unsetVar(it: *Interp, name: []const u8, complain: bool) Error!void {
    if (try trace.isConstant(it, name)) {
        if (complain) return it.failCode("TCL UNSET CONST", "can't unset \"{s}\": variable is a constant", .{name});
    } else if (!try it.unsetVar(name) and complain) {
        return unsetFail(it, name);
    }
}

/// The text of an `-errorcode` list of the words `words`.
fn codeText(it: *Interp, words: []const []const u8) Error![]const u8 {
    const vals = try it.alloc().alloc(Value, words.len);
    for (words, vals) |w, *v| v.* = .{ .str = w };
    return it.str(try value.newList(it.alloc(), vals));
}

/// The error of an `unset` that found nothing, with the message and the
/// `-errorcode` of Tcl. A local name of a proc gives a code with no name.
fn unsetFail(it: *Interp, full: []const u8) Error {
    const name, const idx = Interp.splitName(full);
    const local = it.frame != &it.global and it.frame.ns == null and std.mem.indexOf(u8, name, "::") == null;
    const lookup = if (local) "TCL LOOKUP VARNAME" else try codeText(it, &.{ "TCL", "LOOKUP", "VARNAME", name });
    if (idx) |at| if (try it.findVar(it.frame, name, false)) |cell| {
        const arr = switch (cell.v) {
            .arr => true,
            .traced => |t| t.inner == .arr,
            else => false,
        };
        const val = switch (cell.v) {
            .val => true,
            .traced => |t| t.inner == .val,
            else => false,
        };
        if (arr) return it.failCode(try codeText(it, &.{ "TCL", "LOOKUP", "ELEMENT", at }), "can't unset \"{s}\": no such element in array", .{full});
        if (val) return it.failCode(lookup, "can't unset \"{s}\": variable isn't array", .{full});
    };
    if (local and idx == null) return it.failCode("TCL UNSET VARNAME", "can't unset \"{s}\": no such variable", .{full});
    return it.failCode(lookup, "can't unset \"{s}\": no such variable", .{full});
}

pub fn cmdIncr(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2 and argv.len != 3) return it.wrongArgs("incr varName ?increment?");
    const name = try it.str(argv[1]);
    const by: Value = if (argv.len == 3) argv[2] else .{ .int = 1 };
    // Tcl reads the variable first, so a missing namespace is an error of
    // the read.
    if (std.mem.indexOf(u8, name, "::") != null and !it.parentNsExists(Interp.splitName(name)[0]))
        return it.failWords(&.{ "TCL", "LOOKUP", "VARNAME", Interp.splitName(name)[0] }, "can't read \"{s}\": parent namespace doesn't exist", .{name});
    const cur: Value = (try it.getVarOpt(name)) orelse blk: {
        const base, const elem = Interp.splitName(name);
        if (elem != null) if (try it.findVar(it.frame, base, false)) |c| {
            if (c.exists() and !trace.isArray(c)) return it.getVar(name);
        };
        break :blk .{ .int = 0 };
    };
    var fault: expr.IncrFault = .none;
    const out = expr.incrSum(it, cur, by, &fault) catch |e| {
        if (e == error.TclError and fault == .increment) it.startContext("\n    (reading increment)", .{});
        return e;
    };
    if (try trace.isConstant(it, name)) return it.failCode("TCL WRITE CONST", "can't incr \"{s}\": variable is a constant", .{name});
    return it.setVarResult(name, out);
}

pub fn cmdAppend(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("append varName ?value ...?");
    const name = try it.str(argv[1]);
    if (argv.len == 2) return it.getVar(name);
    // With a variable trace, each value is one write, as in Tcl: a write
    // trace runs once for each value and sees each step (ztcl#2490).
    if (argv.len > 3 and it.traces.vars > 0) {
        var res = Value.empty;
        for (argv[2..]) |v| res = try cmdAppend(it, &.{ argv[0], argv[1], v }, null);
        return res;
    }
    // Tcl runs no read trace for `append`.
    const old = try it.getVarQuiet(name);
    // One value to an unset or empty variable: the variable gets the
    // value with no copy, as in Tcl (ztcl#1641). A later `append` to it
    // copies, as `Interp.appendStr` grows in place only the string of
    // its own last append.
    if (argv.len == 3 and (old == null or (old.? == .str and old.?.str.len == 0))) {
        return it.setVarResult(name, argv[2]);
    }
    if (try appendBytes(it, old orelse Value.empty, argv[2..])) |res| {
        return it.setVarResult(name, res);
    }
    const cur = if (old) |v| try it.str(v) else "";
    var small: [8][]const u8 = undefined;
    const parts = if (argv.len - 2 <= small.len) small[0 .. argv.len - 2] else try it.alloc().alloc([]const u8, argv.len - 2);
    for (argv[2..], parts) |v, *s| s.* = try it.str(v);
    const res: Value = .{ .str = try it.appendStr(cur, parts) };
    return it.setVarResult(name, res);
}

/// `append` of byte arrays to a byte array or to an empty string: a byte
/// array, which writes after the bytes as `Interp.appendStr` does. Null
/// for other values.
pub fn appendBytes(it: *Interp, cur: Value, parts: []const Value) Error!?Value {
    if (cur != .bytes and !(cur == .str and cur.str.len == 0)) return null;
    var small: [8][]const u8 = undefined;
    if (parts.len == 0 or parts.len > small.len) return null;
    for (parts, small[0..parts.len]) |v, *d| {
        if (v != .bytes) return null;
        d.* = v.bytes.data;
    }
    const data = if (cur == .bytes) cur.bytes.data else "";
    return try value.newBytes(it.alloc(), try it.appendStr(data, small[0..parts.len]));
}

fn cmdGlobal(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    // Outside a proc, as in a namespace body, global does nothing.
    if (it.frame == &it.global or it.frame.ns != null) return Value.empty;
    for (argv[1..]) |v| {
        const name = try it.str(v);
        const base = Interp.splitName(name)[0];
        const space = stripNs(ns.qualifiers(base));
        if (!try ns.known(it, "::", space)) return it.failCode(try codeText(it, &.{ "TCL", "LOOKUP", "VARNAME", base }), "can't access \"{s}\": parent namespace doesn't exist", .{name});
        // A qualified name is relative to the global namespace, and not
        // to the namespace of the proc (Tcl_GlobalObjCmd of tclVar.c).
        // A name with one leading colon is the plain name: "::" + ":v"
        // would read as the global "v".
        // A name with no colon is the same name in the global frame, so
        // it needs no copy with "::".
        const full = if (std.mem.indexOfScalar(u8, name, ':') == null or name[0] == ':') name else try std.fmt.allocPrint(it.alloc(), "::{s}", .{name});
        const target = try it.linkTarget(&it.global, full);
        try it.linkVar(ns.tail(name), target);
    }
    return Value.empty;
}

/// `variable name ?value? ...`: there is one namespace, so the name is
/// a global variable.
fn cmdVariable(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    var i: usize = 1;
    while (i < argv.len) : (i += 2) {
        const given = try it.str(argv[i]);
        if (Interp.splitName(given)[1] != null) return it.failCode("TCL UPVAR LOCAL_ELEMENT", "can't define \"{s}\": name refers to an element in an array", .{given});
        // A qualified name needs its namespace: a relative one below the
        // current namespace (Tcl_VariableObjCmd of tclVar.c). Tcl says
        // "define" in a namespace body and "access" in a proc.
        if (std.mem.indexOf(u8, given, "::") != null and !it.parentNsExists(given)) {
            const verb = if (it.frame != &it.global and it.frame.ns == null) "access" else "define";
            return it.failCode(try codeText(it, &.{ "TCL", "LOOKUP", "VARNAME", given }), "can't {s} \"{s}\": parent namespace doesn't exist", .{ verb, given });
        }
        // The variable of the current namespace is a global cell with
        // the full name.
        const name = try it.qualify(given);
        const target = try it.globalVar(name);
        if (i + 1 == argv.len and target.v == .undef) try it.declared.put(it.alloc(), name, {});
        if (i + 1 < argv.len) {
            if (target.v == .arr) return it.failCode("TCL WRITE VARNAME", "can't set \"{s}\": variable is array", .{name});
            if (target.v == .traced) {
                try @import("trace.zig").write(it, target, name, null, argv[i + 1]);
            } else target.v = .{ .val = argv[i + 1] };
        }
        if (it.frame != &it.global and it.frame.ns == null) try it.linkVar(ns.tail(given), target);
    }
    return Value.empty;
}

fn cmdUpvar(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    const usage = "upvar ?level? otherVar localVar ?otherVar localVar ...?";
    if (argv.len < 3) return it.wrongArgs(usage);
    var i: usize = 1;
    var frame = it.frame.parent orelse it.frame;
    if (argv.len % 2 == 0) {
        frame = try it.frameAtValue(argv[1]) orelse {
            // A word that is not a level is a name, and the level is 1,
            // which the global scope does not have.
            // A word of digits names a level too large; Tcl 8.6 takes
            // each word that starts with a digit as a level.
            const lw = try it.str(argv[1]);
            const digits = lw.len > 0 and std.ascii.isDigit(lw[0]) and (!it.tcl9() or for (lw) |ch| {
                if (!std.ascii.isDigit(ch)) break false;
            } else true);
            if (it.frame == &it.global and !digits) return it.failCode("TCL LOOKUP LEVEL 1", "bad level \"1\"", .{});
            return it.failCode(try codeText(it, &.{ "TCL", "LOOKUP", "LEVEL", try it.str(argv[1]) }), "bad level \"{s}\"", .{try it.str(argv[1])});
        };
        i = 2;
    } else if (it.frame == &it.global) {
        return it.failCode("TCL LOOKUP LEVEL 1", "bad level \"1\"", .{});
    }
    while (i + 1 < argv.len) : (i += 2) try upvar(it, frame, try it.str(argv[i]), try it.str(argv[i + 1]));
    return Value.empty;
}

/// Links variable `local` of the current frame to variable `other` of
/// `frame`, as `upvar` does. The C slot `Tcl_UpVar2` calls it too.
pub fn upvar(it: *Interp, frame: *interp.Frame, other: []const u8, local: []const u8) Error!void {
    const base, const elem = Interp.splitName(other);
    // A name with `::` counts from the namespace of the frame.
    const saved = it.ns;
    const spaced = Interp.qualified(base);
    const moved = spaced and !eql(saved, frame.space);
    if (moved) it.setNs(frame.space);
    if (spaced and !it.parentNsExists(base) and try it.findVar(frame, base, false) == null) {
        if (moved) it.setNs(saved);
        return noParent(it, "access", other, base);
    }
    const target = if (elem == null) it.linkTarget(frame, base) else it.findVar(frame, base, true);
    if (moved) it.setNs(saved);
    const cell = (try target).?;
    // A variable of a namespace lives longer than the frame of a
    // procedure, so it cannot link to a local, as in Tcl.
    if (it.inNamespace(local) and isLocal(frame, if (cell.v == .elem) cell.v.elem.array else cell, &it.global))
        return it.failCode("TCL UPVAR INVERTED", "bad variable name \"{s}\": can't create namespace variable that refers to procedure variable", .{local});
    const at = elem orelse return it.linkVar(local, cell);
    switch (cell.v) {
        .undef, .arr => {},
        .traced => |t| if (t.inner == .val) return notArray(it, other, base),
        else => return notArray(it, other, base),
    }
    try it.linkVar(local, try it.elemCell(cell, base, at));
}

/// The error of a variable `name` whose name `base` has a namespace that
/// does not exist.
pub fn noParent(it: *Interp, verb: []const u8, name: []const u8, base: []const u8) Error {
    return it.failWord("TCL LOOKUP VARNAME", base, "can't {s} \"{s}\": parent namespace doesn't exist", .{ verb, name });
}

fn notArray(it: *Interp, name: []const u8, base: []const u8) Error {
    return it.failWord("TCL LOOKUP VARNAME", base, "can't access \"{s}\": variable isn't array", .{name});
}

/// Whether `cell`, the end of the links of a variable of `frame`, is a local
/// of the proc of `frame` or of a proc that called it.
fn isLocal(frame: *interp.Frame, cell: *const interp.Var, global: *const interp.Frame) bool {
    var at: ?*interp.Frame = frame;
    while (at) |f| : (at = f.parent) {
        if (f == global or f.ns != null) continue;
        for (f.vars.items) |e| if (e.cell == cell) return true;
    }
    return false;
}

/// The frame of level word `word`, such as `1` or `#0`, or the error of
/// `upvar` for a bad level.
pub fn levelFrame(it: *Interp, word: []const u8) Error!*interp.Frame {
    return try it.frameAt(word) orelse
        it.failCode(try codeText(it, &.{ "TCL", "LOOKUP", "LEVEL", word }), "bad level \"{s}\"", .{word});
}

/// `uplevel` for a native caller.
pub const uplevel = cmdUplevel;

pub fn cmdUplevel(it: *Interp, argv: []const Value, cmd: ?*Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("uplevel ?level? command ?arg ...?");
    var i: usize = 1;
    var frame = it.frame.parent orelse it.frame;
    if (try it.frameAtValue(argv[1])) |f| {
        if (argv.len == 2) return it.wrongArgs("uplevel ?level? command ?arg ...?");
        frame = f;
        i = 2;
    } else if (it.frame == &it.global) {
        // The default level is 1, which the global scope does not have.
        return it.failCode("TCL LOOKUP LEVEL 1", "bad level \"1\"", .{});
    }
    const saved = it.frame;
    const saved_ns = it.ns;
    it.frame = frame;
    it.setNs(frame.space);
    defer {
        it.frame = saved;
        it.setNs(saved_ns);
    }
    // The frame of the caller is not in the chain of `frame`.
    const keep = [_]usize{ @intFromPtr(saved), @intFromPtr(saved_ns.ptr) };
    const saved_up = it.up_from;
    // `uplevel 0` stays in the frame, so the stack gets no UP for it.
    if (it.up_from == null and frame != saved) it.up_from = saved;
    defer it.up_from = saved_up;
    return evalContext(it, upRun(it, argv, cmd, i, &keep), "uplevel");
}

/// The words of `eval` or `uplevel` with more than one word when the
/// first holds a command value: its words, then the items of each other
/// word, with no text to parse (ztcl#2398). Null for other words.
fn commandWords(it: *Interp, args: []const Value) Error!?[]const Value {
    if (!it.holdsCommandValue(args[0])) return null;
    var words: std.ArrayList(Value) = .empty;
    if (args[0] == .list) try words.appendSlice(it.alloc(), args[0].list.items()) else try words.append(it.alloc(), args[0]);
    for (args[1..]) |v| try words.appendSlice(it.alloc(), try it.list(v));
    return words.items;
}

fn upRun(it: *Interp, argv: []const Value, cmd: ?*Cmd, i: usize, keep: []const usize) Error!Value {
    if (i == argv.len - 1 and isPureList(argv[i]) and it.nest != 0) return it.evalWordsAt(argv[i].list.items(), cmd);
    if (i == argv.len - 1) return it.evalBody(try it.scriptOf(argv, i, cmd), argv, keep);
    if (try commandWords(it, argv[i..])) |words| return it.evalWordsAt(words, cmd);
    if (it.nest != 0) if (try joinWords(it, argv[i..])) |words| return it.evalWordsAt(words, cmd);
    const s = try it.scriptOfValue(.{ .str = try concat(it, argv[i..]) }, null);
    it.next_site = cmd;
    return it.evalBody(s, argv, keep);
}

/// The words of the `concat` of `args` when each one is a list, an
/// integer, or a double: the items of the lists and the numbers, in
/// order. A number has the string form of one word. Null when an
/// argument is a string, or when the result has no word. The text path
/// then parses the `concat` of the texts.
fn joinWords(it: *Interp, args: []const Value) Error!?[]const Value {
    var n: usize = 0;
    for (args) |v| n += switch (v) {
        .list => |l| l.len,
        .int, .double => 1,
        .str, .tensor, .bytes, .series => return null,
    };
    if (n == 0) return null;
    const words = try it.alloc().alloc(Value, n);
    var k: usize = 0;
    for (args) |v| {
        if (v == .list) {
            @memcpy(words[k..][0..v.list.len], v.list.items());
            k += v.list.len;
        } else {
            words[k] = v;
            k += 1;
        }
    }
    return words;
}

/// True for a native command whose frame keeps each value across its
/// body in `argv` or in the `keep` list of `Interp.evalBody`. Add a
/// command here only after a check of its locals. A stress run of a
/// precise build shows a missed value.
pub fn isBodyCommand(f: interp.NativeFn) bool {
    if (f == &cmdCatch or f == &cmdTry or f == &cmdEval or f == &cmdUplevel or f == &cmdApply or
        f == &cmdFor or f == &cmdWhile or f == &cmdForeach or f == &cmdLfilter or f == &cmdIf or f == &cmdSwitch or
        f == &@import("dict.zig").cmdDict or f == &more.cmdLsort or
        f == &ns.cmdNamespace or ((comptime features.on("oo")) and f == &@import("oo.zig").objCmd)) return true;
    if ((comptime @import("sys.zig").channels) and f == &@import("chan.zig").cmdSource) return true;
    for (more_body) |m| if (m == f) return true;
    return false;
}

/// The body commands of a module whose function has one copy for each
/// build of a generic type, as `source` of `wasmfiles.zig`. The module
/// adds its function with `addBodyCommand` when it registers the
/// command. WebAssembly runs one thread, the one target of these.
var more_body: [2]?interp.NativeFn = .{ null, null };

pub fn addBodyCommand(f: interp.NativeFn) void {
    for (&more_body) |*m| {
        if (m.* == null or m.* == f) {
            m.* = f;
            return;
        }
    }
}

// ---- Control flow ----

fn cmdIf(it: *Interp, argv: []const Value, cmd: ?*Cmd) Error!Value {
    var i: usize = 1;
    // The body to run. The scan goes on after a true condition, so that
    // a wrong word after it is still an error.
    var chosen: ?usize = null;
    var done = false;
    while (true) {
        if (i >= argv.len) return it.fail("wrong # args: no expression after \"{s}\" argument", .{try it.str(argv[i - 1])});
        const cond = !done and try expr.truthy(it, try expr.eval(it, try it.exprOf(argv, i, cmd)));
        i += 1;
        if (i < argv.len and argv[i] == .str and eql(argv[i].str, "then")) i += 1;
        if (i >= argv.len) return it.fail("wrong # args: no script following \"{s}\" argument", .{try it.str(argv[i - 1])});
        if (cond) {
            chosen = i;
            done = true;
        }
        i += 1;
        if (i >= argv.len) break;
        const word = try it.str(argv[i]);
        if (eql(word, "elseif")) {
            i += 1;
            continue;
        }
        if (eql(word, "else")) {
            i += 1;
            if (i >= argv.len) return it.fail("wrong # args: no script following \"else\" argument", .{});
        }
        if (i != argv.len - 1) return it.fail("wrong # args: extra words after \"else\" clause in \"if\" command", .{});
        if (!done) chosen = i;
        break;
    }
    if (chosen) |k| return it.evalBody(try it.scriptOf(argv, k, cmd), argv, &.{}) catch |e| {
        if (e == error.TclError) ifBodyContext(it, cmd, k);
        return e;
    };
    return Value.empty;
}

/// The trace of an error that leaves body word `k` of `if`: a body that
/// Tcl does not compile into the bytecode of the caller is an evaluation
/// with no line. The bytecode of `vm.zig` calls it too.
pub fn ifBodyContext(it: *Interp, cmd: ?*Cmd, k: usize) void {
    if (inBytecode(cmd, k)) return;
    noteFileLine(it, cmd, k);
    it.endEvaluation();
}

/// True when the frame is the frame of a proc: Tcl compiles a body
/// that needs variables of a frame only there.
pub fn inProc(it: *Interp) bool {
    return it.frame != &it.global and it.frame.ns == null;
}

/// True when Tcl compiles word `i` of the command into the bytecode of
/// the caller: the name of the command and the word are literals.
pub fn literalWord(cmd: ?*Cmd, i: usize) bool {
    const c = cmd orelse return false;
    return !c.has_expand and i < c.words.len and c.words[0].kind == .lit and c.words[i].kind == .lit;
}

/// `literalWord` for a command that Tcl compiles: a command of the top
/// level of a file runs with no bytecode, so its body is an evaluation
/// of its own.
fn inBytecode(cmd: ?*Cmd, i: usize) bool {
    return literalWord(cmd, i) and !cmd.?.direct;
}

/// Keeps the line of the file of an error that leaves word `i` of a
/// command of the top level of a file. The innermost body sets it.
fn noteFileLine(it: *Interp, cmd: ?*Cmd, i: usize) void {
    const c = cmd orelse return;
    if (!c.direct or it.err.file_line != 0 or i >= c.words.len) return;
    it.err.file_line = c.words[i].line + it.err.proc_line -| 1;
}

/// Adds the context line of a body that Tcl does not compile into the
/// bytecode of the caller: a word that is not a literal, or a body of a
/// command that needs a proc (`need_proc`) outside one. `line` is a
/// format with one `{d}` for the line of the body.
pub fn bodyContext(it: *Interp, e: Error, cmd: ?*Cmd, i: usize, need_proc: bool, comptime line: []const u8) Error {
    if (e != error.TclError) return e;
    if (!inBytecode(cmd, i) or (need_proc and !inProc(it))) {
        noteFileLine(it, cmd, i);
        if (comptime std.mem.indexOf(u8, line, "{d}") != null) {
            it.addContext("\n    " ++ line, .{it.err.proc_line});
        } else it.addContext("\n    " ++ line, .{});
    }
    return e;
}

pub fn step(it: *Interp) Error!void {
    if (it.compute_limit == 0) try it.limitOut();
    it.compute_limit -= 1;
    try it.checkMem();
}

fn cmdWhile(it: *Interp, argv: []const Value, cmd: ?*Cmd) Error!Value {
    if (argv.len != 3) return it.wrongArgs("while test command");
    const cond = try it.exprOf(argv, 1, cmd);
    const body = try it.scriptOf(argv, 2, cmd);
    const mark = try it.beginBodies(argv, &.{ @intFromPtr(cond), @intFromPtr(body) });
    defer it.endBodies(mark);
    while (try expr.truthy(it, try expr.eval(it, cond))) {
        try step(it);
        _ = it.runBody(mark, body, true) catch |e| switch (e) {
            error.TclBreak => {
                it.err.exc_cmd = null;
                break;
            },
            error.TclContinue => {
                it.err.exc_cmd = null;
                continue;
            },
            else => return bodyContext(it, e, cmd, 2, false, "(\"while\" body line {d})"),
        };
    }
    return Value.empty;
}

fn cmdFor(it: *Interp, argv: []const Value, cmd: ?*Cmd) Error!Value {
    if (argv.len != 5) return it.wrongArgs("for start test next command");
    _ = it.evalScript(try it.scriptOf(argv, 1, cmd)) catch |e| return bodyContext(it, e, cmd, 1, false, "(\"for\" initial command)");
    const cond = try it.exprOf(argv, 2, cmd);
    const next = try it.scriptOf(argv, 3, cmd);
    const body = try it.scriptOf(argv, 4, cmd);
    const mark = try it.beginBodies(argv, &.{ @intFromPtr(cond), @intFromPtr(next), @intFromPtr(body) });
    defer it.endBodies(mark);
    while (try expr.truthy(it, try expr.eval(it, cond))) {
        try step(it);
        _ = it.runBody(mark, body, true) catch |e| switch (e) {
            error.TclBreak => {
                it.err.exc_cmd = null;
                break;
            },
            error.TclContinue => {
                it.err.exc_cmd = null;
            },
            else => return bodyContext(it, e, cmd, 4, false, "(\"for\" body line {d})"),
        };
        _ = it.runBody(mark, next, true) catch |e| switch (e) {
            error.TclBreak => {
                it.err.exc_cmd = null;
                break;
            },
            else => return bodyContext(it, e, cmd, 3, false, "(\"for\" loop-end command)"),
        };
    }
    return Value.empty;
}

/// `foreach` and `lmap`: the name of the command selects the result.
fn cmdForeach(it: *Interp, argv: []const Value, cmd: ?*Cmd) Error!Value {
    return loop(it, argv, cmd, if (eql(try it.str(argv[0]), "lmap")) .map else .each);
}

/// lfilter varList list ?varList list ...? command (Tcl 9.1): the values
/// of the first variable for the passes where the command gives true.
pub fn cmdLfilter(it: *Interp, argv: []const Value, cmd: ?*Cmd) Error!Value {
    return loop(it, argv, cmd, .filter);
}

fn loop(it: *Interp, argv: []const Value, cmd: ?*Cmd, mode: enum { each, map, filter }) Error!Value {
    const is_map = mode != .each;
    if (argv.len < 4 or argv.len % 2 != 0) {
        return switch (mode) {
            .map => it.wrongArgs("lmap varList list ?varList list ...? command"),
            .filter => it.wrongArgs("lfilter varList list ?varList list ...? command"),
            .each => it.wrongArgs("foreach varList list ?varList list ...? command"),
        };
    }
    const a = it.alloc();
    const n = (argv.len - 2) / 2;
    const names = try a.alloc([]const Value, n);
    const lists = try a.alloc([]const Value, n);
    var passes: usize = 0;
    for (0..n) |k| {
        names[k] = try it.list(argv[1 + 2 * k]);
        lists[k] = try it.list(argv[2 + 2 * k]);
        if (names[k].len == 0) return switch (mode) {
            .each => it.failCode("TCL OPERATION FOREACH NEEDVARS", "foreach varlist is empty", .{}),
            .map => it.failCode("TCL OPERATION LMAP NEEDVARS", "lmap varlist is empty", .{}),
            .filter => it.failCode("TCL OPERATION LFILTER NEEDVARS", "lfilter varlist is empty", .{}),
        };
        passes = @max(passes, (lists[k].len + names[k].len - 1) / names[k].len);
    }
    const body = try it.scriptOf(argv, argv.len - 1, cmd);
    var out: std.ArrayList(Value) = .empty;
    // The results of `lmap` and `lfilter` are address 3: it moves when
    // the list grows.
    const mark = try it.beginBodies(argv, &.{ @intFromPtr(names.ptr), @intFromPtr(lists.ptr), @intFromPtr(body), 0 });
    defer it.endBodies(mark);
    var pass: usize = 0;
    while (pass < passes) : (pass += 1) {
        try step(it);
        for (0..n) |k| {
            for (names[k], 0..) |name, j| {
                const idx = pass * names[k].len + j;
                it.setVar(try it.str(name), if (idx < lists[k].len) lists[k][idx] else Value.empty) catch |e| {
                    // A compiled loop in a proc adds no line.
                    if (e == error.TclError and !(inProc(it) and literalWord(cmd, argv.len - 1))) it.startContext("\n    (setting {s} loop variable \"{s}\")", .{ try it.str(argv[0]), try it.str(name) });
                    return e;
                };
            }
        }
        // `foreach` drops the result of its body.
        const got: Error!Value = it.runBody(mark, body, mode == .each);
        const v = got catch |e| switch (e) {
            error.TclBreak => {
                it.err.exc_cmd = null;
                break;
            },
            error.TclContinue => {
                it.err.exc_cmd = null;
                continue;
            },
            else => return switch (mode) {
                .each => bodyContext(it, e, cmd, argv.len - 1, true, "(\"foreach\" body line {d})"),
                .map => bodyContext(it, e, cmd, argv.len - 1, true, "(\"lmap\" body line {d})"),
                .filter => bodyContext(it, e, cmd, argv.len - 1, true, "(\"lfilter\" body line {d})"),
            },
        };
        switch (mode) {
            .map => try out.append(a, v),
            .filter => if (try @import("expr.zig").truthy(it, v)) try out.append(a, if (lists[0].len > pass * names[0].len) lists[0][pass * names[0].len] else Value.empty),
            .each => {},
        }
        if (is_map) it.moveKept(mark, 3, @intFromPtr(out.items.ptr));
    }
    if (is_map) return value.wrapList(a, out.items);
    return Value.empty;
}

fn cmdBreak(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 1) return it.wrongArgs("break");
    it.result = Value.empty;
    return error.TclBreak;
}

fn cmdContinue(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 1) return it.wrongArgs("continue");
    it.result = Value.empty;
    return error.TclContinue;
}

/// A value of `switch -integer` as a 64-bit integer, as Tcl 9.1 reads it.
fn switchInt(it: *Interp, v: Value) Error!i64 {
    if (v == .int) return v.int;
    const s = try it.str(v);
    if (value.parseIntStrict(s)) |n| return n;
    if (bigint.isIntegerText(s)) return it.failCode("ARITH IOVERFLOW {integer value too large to represent}", "integer value too large to represent", .{});
    return it.failCode("TCL VALUE NUMBER", "expected integer but got \"{s}\"", .{s});
}

/// The text of the arm `n` of the list `text`, as a part of `text`.
/// The parse cache gives the items of the first equal text, which has
/// another address, so `info frame` finds the place of the arm in
/// `text` by a scan.
fn armWithin(word: Value, arm: []const u8, n: usize) []const u8 {
    // A list value keeps the slices of its first parse.
    if (word != .str) return arm;
    const text = word.str;
    const lo = @intFromPtr(text.ptr);
    const at = @intFromPtr(arm.ptr);
    if (at >= lo and at + arm.len <= lo + text.len) return arm;
    var from: usize = 0;
    var k: usize = 0;
    while (value.nextElement(text, from, null) catch null) |e| : (k += 1) {
        if (k == n) return if (e.escaped) arm else text[e.start..e.end];
        from = e.next;
    }
    return arm;
}

fn cmdSwitch(it: *Interp, argv: []const Value, cmd: ?*Cmd) Error!Value {
    var i: usize = 1;
    const Match = enum { exact, glob, regexp, integer };
    const t9 = it.tcl9();
    var match: Match = .exact;
    var nocase = false;
    var match_var: ?Value = null;
    var index_var: ?Value = null;
    var mode_word: ?[]const u8 = null;
    var dashes = false;
    // As in Tcl, the options end two words before the end, so the last
    // two words are always the string and the patterns.
    while (i + 2 < argv.len) : (i += 1) {
        const s = try it.str(argv[i]);
        if (s.len == 0 or s[0] != '-') break;
        if (eql(s, "--")) {
            i += 1;
            dashes = true;
            break;
        }
        var opt: []const u8 = s;
        var hits: usize = 0;
        // Tcl 9.1 adds -integer (TIP 730).
        const names8 = [_][]const u8{ "-exact", "-glob", "-indexvar", "-matchvar", "-nocase", "-regexp" };
        const names9 = [_][]const u8{ "-exact", "-glob", "-indexvar", "-integer", "-matchvar", "-nocase", "-regexp" };
        const names: []const []const u8 = if (t9) &names9 else &names8;
        for (names) |n| {
            if (s.len > 1 and std.mem.startsWith(u8, n, s)) {
                opt = n;
                hits += 1;
            }
            if (eql(n, s)) {
                opt = n;
                hits = 1;
                break;
            }
        }
        if (hits != 1) {
            const head = if (hits > 1) "ambiguous" else "bad";
            if (t9) return it.failWord("TCL LOOKUP INDEX option", s, "{s} option \"{s}\": must be -exact, -glob, -indexvar, -integer, -matchvar, -nocase, -regexp, or --", .{ head, s });
            return it.failCode("TCL LOOKUP INDEX option", "{s} option \"{s}\": must be -exact, -glob, -indexvar, -matchvar, -nocase, -regexp, or --", .{ head, s });
        }
        if (eql(opt, "-glob") or eql(opt, "-exact") or eql(opt, "-regexp") or eql(opt, "-integer")) {
            if (mode_word) |prev| return it.failCode("TCL OPERATION SWITCH DOUBLEOPT", "bad option \"{s}\": {s} option already found", .{ s, prev });
            mode_word = opt;
            match = if (eql(opt, "-glob")) .glob else if (eql(opt, "-exact")) .exact else if (eql(opt, "-integer")) .integer else .regexp;
        } else if (eql(opt, "-nocase")) {
            nocase = true;
        } else {
            i += 1;
            if (i + 2 >= argv.len) return it.fail("missing variable name argument to {s} option", .{opt});
            if (eql(opt, "-matchvar")) match_var = argv[i] else index_var = argv[i];
        }
    }
    if (match == .integer and nocase) return it.failCode("TCL OPERATION SWITCH MODERESTRICTION", "-nocase option cannot be used with -integer option", .{});
    if (match != .regexp and match_var != null) return it.fail("-matchvar option requires -regexp option", .{});
    if (match != .regexp and index_var != null) return it.fail("-indexvar option requires -regexp option", .{});
    if (i + 1 >= argv.len) return it.wrongArgs("switch ?-option ...? string ?pattern body ...? ?default body?");
    const subject = try it.str(argv[i]);
    const subject_int: i64 = if (match == .integer) try switchInt(it, argv[i]) else 0;
    i += 1;
    var arms = argv[i..];
    const one_list = arms.len == 1;
    if (one_list) arms = try it.list(arms[0]);
    if (arms.len == 0) return it.wrongArgs("switch ?-option ...? string {{?pattern body ...? ?default body?}}");
    if (arms.len % 2 != 0) {
        // A comment in a braced body is a common cause of this error.
        if (one_list) for (arms) |w| {
            if ((try it.str(w)).len > 0 and (try it.str(w))[0] == '#') {
                return it.fail("extra switch pattern with no body, this may be due to a comment incorrectly placed outside of a switch body - see the \"switch\" documentation", .{});
            }
        };
        return it.fail("extra switch pattern with no body", .{});
    }
    if (eql(try it.str(arms[arms.len - 1]), "-")) {
        return it.fail("no body specified for pattern \"{s}\"", .{try it.str(arms[arms.len - 2])});
    }
    var k: usize = 0;
    while (k < arms.len) : (k += 2) {
        const pat = try it.str(arms[k]);
        var hit = k == arms.len - 2 and eql(pat, "default");
        if (hit) {
            if (index_var) |iv| try it.setVar(try it.str(iv), Value.empty);
            if (match_var) |mv| try it.setVar(try it.str(mv), Value.empty);
        } else switch (match) {
            .exact => hit = if (nocase) std.ascii.eqlIgnoreCase(pat, subject) else eql(pat, subject),
            .glob => hit = try globSteps(it, pat, subject, nocase),
            .integer => hit = try switchInt(it, arms[k]) == subject_int,
            .regexp => {
                if (comptime !features.on("regexp")) return features.fail(it, "regexp", "switch -regexp");
                const re = try regex.compile(it, pat, .{ .nocase = nocase });
                var m = try regex.Matcher.init(it, re, subject);
                hit = try m.search(0);
                if (hit) {
                    var texts: std.ArrayList(Value) = .empty;
                    var spans: std.ArrayList(Value) = .empty;
                    for (0..re.ncap) |g| {
                        const lo = m.caps[2 * g];
                        const hi = m.caps[2 * g + 1];
                        const have = lo != null and hi != null;
                        try texts.append(it.alloc(), if (have) .{ .str = subject[lo.?..hi.?] } else Value.empty);
                        // The indexes count characters, and `caps` counts bytes.
                        if (index_var != null) try spans.append(it.alloc(), try regex.capValue(it, &m, g, true));
                    }
                    // The index variable is set first, as in Tcl (switch-13.5).
                    if (index_var) |iv| try it.setVar(try it.str(iv), try value.wrapList(it.alloc(), spans.items));
                    if (match_var) |mv| try it.setVar(try it.str(mv), try value.wrapList(it.alloc(), texts.items));
                }
            },
        }
        if (!hit) continue;
        // A body of "-" means the body of the next arm.
        while (k + 2 < arms.len and eql(try it.str(arms[k + 1]), "-")) k += 2;
        const r = if (one_list) arm: {
            const s = try it.scriptAt(arms[k + 1]);
            it.next_site = cmd;
            it.next_within = armWithin(argv[i], try it.str(arms[k + 1]), k + 1);
            break :arm it.evalBody(s, argv, &.{@intFromPtr(arms.ptr)});
        } else it.evalBody(try it.scriptOf(argv, i + k + 1, cmd), argv, &.{});
        return r catch |e| {
            // Tcl compiles an exact match of a literal list, or of literal
            // arms after "--". Each other form adds the line of the arm.
            const compiled = match == .exact and !nocase and (one_list or dashes) and literalWord(cmd, if (one_list) i else i + k + 1);
            if (e == error.TclError and !compiled) it.addContext("\n    (\"{s}\" arm line {d})", .{ try it.str(arms[k]), it.err.proc_line });
            return e;
        };
    }
    return Value.empty;
}

// ---- Procedures, results, and errors ----

pub fn makeProc(it: *Interp, params_v: Value, body: Value) Error!*interp.Proc {
    const a = it.alloc();
    const plist = try it.list(params_v);
    var params: std.ArrayList(interp.Param) = .empty;
    var has_args = false;
    for (plist, 0..) |pv, i| {
        const parts = try it.list(pv);
        if (parts.len == 0) return it.failCode("TCL OPERATION PROC FORMALARGUMENTFORMAT", "argument with no name", .{});
        if (parts.len > 2) return it.failCode("TCL OPERATION PROC FORMALARGUMENTFORMAT", "too many fields in argument specifier \"{s}\"", .{try it.str(pv)});
        const name = try it.str(parts[0]);
        if (Interp.splitName(name)[1] != null) return it.failCode("TCL OPERATION PROC FORMALARGUMENTFORMAT", "formal parameter \"{s}\" is an array element", .{name});
        if (std.mem.indexOf(u8, name, "::") != null) return it.failCode("TCL OPERATION PROC FORMALARGUMENTFORMAT", "formal parameter \"{s}\" is not a simple name", .{name});
        if (i == plist.len - 1 and eql(name, "args") and parts.len == 1) {
            has_args = true;
        } else {
            try params.append(a, .{ .name = name, .default = if (parts.len == 2) parts[1] else null });
        }
    }
    const p = try a.create(interp.Proc);
    p.* = .{ .params = params.items, .has_args = has_args, .body = body, .params_text = params_v, .id = interp.Proc.newId() };
    return p;
}

/// The end of the command `c` with the key `key`: its delete proc runs
/// one time, while the command is still there, as in Tcl. The delete of an
/// import leaves the command under its own name.
pub fn endCommand(it: *Interp, key: []const u8, c: *interp.Command) void {
    if (c.dying or (!eql(c.name, key) and it.commands.get(c.name) == c)) return;
    c.dying = true;
    if (c.on_delete) |f| f(it, c);
    if (comptime features.on("oo")) @import("oo.zig").commandGone(it, c);
}

/// Deletes the command with the key `name`, which a new command replaces,
/// as Tcl_CreateObjCommand does: the delete traces and the delete proc
/// run. Gives the last command that had the key, for `takeImports`.
pub fn replace(it: *Interp, name: []const u8) Error!?*interp.Command {
    const old = it.commands.get(name) orelse return null;
    try trace.commandEvent(it, old, name, "", 2);
    // A trace can delete the command or put another one in its place.
    const last = it.commands.get(name) orelse return null;
    endCommand(it, name, last);
    return last;
}

/// `replace` with the scripts of the delete in the global namespace.
pub fn replaceGlobal(it: *Interp, name: []const u8) Error!?*interp.Command {
    const frame = it.frame;
    const space = it.ns;
    it.frame = &it.global;
    it.setNs("");
    defer {
        it.frame = frame;
        it.setNs(space);
    }
    return replace(it, name);
}

/// `replace` in the interpreter `x`, for a command of `it`. False when a
/// script deleted `x`: its memory is free then.
pub fn replaceIn(it: *Interp, x: *Interp, name: []const u8, last: *?*interp.Command) Error!bool {
    if (!x.commands.contains(name)) return true;
    last.* = (if (it == x) try replace(x, name) else try @import("event.zig").within(it, x, replaceGlobal, .{ x, name }) orelse return false);
    return true;
}

/// The new command `c` with the key `name` takes the imports of the
/// command `prev` that it replaces, as in Tcl: the key of each import gets
/// the new command. `name` itself is no import any more.
pub fn takeImports(it: *Interp, name: []const u8, prev: ?*interp.Command, c: *interp.Command) Error!void {
    _ = it.import_from.remove(name);
    const old = prev orelse return;
    it.epoch += 1;
    if (!old.imported or !eql(old.name, name)) return;
    c.imported = true;
    try chargeEntries(it, it.commands.count());
    var iter = it.commands.iterator();
    while (iter.next()) |e| if (e.value_ptr.* == old) {
        e.value_ptr.* = c;
    };
}

fn cmdProc(it: *Interp, argv: []const Value, cmd: ?*Cmd) Error!Value {
    if (argv.len != 4) return it.wrongArgs("proc name args body");
    const a = it.alloc();
    const given = try it.str(argv[1]);
    const name = try it.qualify(given);
    const space = ns.qualifiers(name);
    if (!try ns.known(it, given, space)) return it.failCode("TCL VALUE COMMAND", "can't create procedure \"{s}\": unknown namespace", .{given});
    try it.reviveNs(space, name);
    const tmpl = try @import("proctmpl.zig").find(it, argv[2], argv[3], cmd, space);
    const p = tmpl orelse own: {
        const q = try makeProc(it, argv[2], argv[3]);
        if (cmd) |c| try infoframe.procOrigin(it, q, c);
        // The proc runs in the namespace of its name.
        q.ns = try it.internNs(space);
        break :own q;
    };
    try @import("builtinens.zig").defining(it, name);
    var prev: ?*interp.Command = null;
    if (it.commands.contains(name)) {
        prev = try replace(it, name);
        // The delete trace can delete the namespace of the proc. The new
        // proc keeps it (Bug 0e4d88b650, Tcl_CreateObjCommand). A
        // template has the name already and is not written.
        const again = try it.internNs(space);
        if (!p.template) p.ns = again;
    }
    const c = try a.create(interp.Command);
    c.* = .{ .name = name, .impl = .{ .proc = p } };
    // A new key changes the epoch only when a cached lookup can change
    // (`Interp.addCommand`). A replaced proc changes it below.
    try it.addCommand(name, c, false);
    if (it.spaces.dying.items.len != 0) try ns.madeInOld(it, name, c);
    if (tmpl) |tp| try @import("proctmpl.zig").used(it, c, tp);
    try takeImports(it, name, prev, c);
    if (@import("probe.zig").enabled and it.traces.probes != null) @import("probe.zig").procDefined(it, name, p);
    return Value.empty;
}

fn stripNs(name: []const u8) []const u8 {
    return if (std.mem.startsWith(u8, name, "::")) name[2..] else name;
}

fn cmdApply(it: *Interp, argv: []const Value, cmd: ?*Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("apply lambdaExpr ?arg ...?");
    const p = try lambdaProc(it, argv[1]);
    if (cmd) |c| try infoframe.lambdaOrigin(it, p, c);
    const mark = try it.beginProcBody(argv, &.{@intFromPtr(p)});
    defer it.endProcBody(mark);
    return it.callLambda(p, argv, cmd);
}

/// The proc of a lambda, from `caches.lambda` or new. The key of a list
/// is its items, and a hit also needs the same first two items, because
/// a write in place can change an item. A string does not change. The
/// namespace check runs on each call, because a script can delete the
/// namespace. A bad lambda does not go in the table. `makeProc` uses no
/// compute unit, so a hit and a miss use the same units.
fn lambdaProc(it: *Interp, lam: Value) Error!*interp.Proc {
    const key: Interp.SliceKey = switch (lam) {
        .list => |l| .{ .ptr = @intFromPtr(l.obj.buf.ptr), .len = l.len | Interp.lambda_list_bit | (it.textKey("").len) },
        .str => |t| it.textKey(t),
        else => .{ .ptr = 0, .len = 0 },
    };
    var ns_word: ?Value = null;
    const p = hit: {
        if (key.len != 0) if (it.caches.lambda.get(key)) |p| {
            if (lam != .list) {
                ns_word = p.lambda_ns;
                break :hit p;
            }
            const items = lam.list.items();
            if (sameValue(items[0], p.params_text) and sameValue(items[1], p.body)) {
                if (items.len == 3) ns_word = items[2];
                break :hit p;
            }
        };
        const lambda = try it.list(lam);
        if (lambda.len < 2 or lambda.len > 3) return it.fail("can't interpret \"{s}\" as a lambda expression", .{try it.str(lam)});
        const p = makeProc(it, lambda[0], lambda[1]) catch |e| {
            if (e == error.TclError) {
                it.err.active = true;
                it.err.info = .empty;
                try it.err.info.print(it.alloc(), "{s}\n    (parsing lambda expression \"{s}\")", .{ try it.str(it.result), try it.str(lam) });
            }
            return e;
        };
        if (lambda.len == 3) ns_word = lambda[2];
        p.lambda_ns = ns_word;
        if (key.len != 0) try it.caches.lambda.put(it.heap.backing, key, p);
        break :hit p;
    };
    p.ns = "";
    if (ns_word) |w| {
        const raw = try it.str(w);
        const space = std.mem.trim(u8, raw, ":");
        if (!try ns.known(it, "::", space)) {
            // Tcl names the namespace of a lambda from the global one.
            const given = if (std.mem.startsWith(u8, raw, "::")) raw else try std.fmt.allocPrint(it.alloc(), "::{s}", .{raw});
            return it.failCode(try std.fmt.allocPrint(it.alloc(), "TCL LOOKUP NAMESPACE {s}", .{given}), "namespace \"{s}\" not found", .{given});
        }
        p.ns = try it.internNs(space);
    }
    return p;
}

/// True when two values are the same bits: the same number, or the same
/// bytes or items at the same address.
fn sameValue(a: Value, b: Value) bool {
    return switch (a) {
        .int => |x| b == .int and b.int == x,
        .double => |x| b == .double and @as(u64, @bitCast(b.double)) == @as(u64, @bitCast(x)),
        .str => |x| b == .str and b.str.ptr == x.ptr and b.str.len == x.len,
        .list => |x| b == .list and b.list.obj == x.obj and b.list.len == x.len,
        .tensor => |x| b == .tensor and b.tensor == x,
        .bytes => |x| b == .bytes and b.bytes == x,
        .series => |x| b == .series and b.series == x,
    };
}

fn noRename(it: *Interp, argv: []const Value) Error {
    const given = try it.str(argv[1]);
    return it.failCode(try codeText(it, &.{ "TCL", "LOOKUP", "COMMAND", given }), "can't {s} \"{s}\": command doesn't exist", .{ if ((try it.str(argv[2])).len == 0) "delete" else "rename", given });
}

fn cmdRename(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 3) return it.wrongArgs("rename oldName newName");
    var old = it.commandKey(try it.str(argv[1])) orelse stripNs(try it.str(argv[1]));
    // A command of an ended namespace has no name from outside.
    if (it.inDying(old) and it.commandKey(try it.str(argv[1])) == null) return noRename(it, argv);
    const new_given = try it.str(argv[2]);
    const new = if (new_given.len == 0) new_given else try it.qualify(new_given);
    // A delete of the command of an object that ends already runs no
    // trace a second time.
    if (comptime features.on("oo")) if (new.len == 0) if (it.commands.get(old)) |c| if (@import("oo.zig").ending(c)) {
        @import("oo.zig").commandGone(it, c);
        return Value.empty;
    };
    // A rename to the name that the command has fails, as in Tcl: the
    // target exists.
    if (new.len != 0 and it.commands.contains(old) and it.commands.contains(new))
        return it.failCode("TCL OPERATION RENAME TARGET_EXISTS", "can't rename to \"{s}\": command already exists", .{new_given});
    if (new.len == 0) if (it.commands.get(old)) |c| {
        const own = !it.import_from.contains(old);
        // The delete traces run while the command is still there, as in
        // Tcl (Tcl_DeleteCommandFromToken), so a trace can call it. A
        // trace can also delete it, which runs no trace again, rename it,
        // or put a new command in its place, which stays.
        // The traces get the name of the command: the new name in
        // a rename trace.
        try trace.commandEvent(it, c, if (own) c.name else old, "", 2);
        if (it.commands.get(old) != c) {
            if (!own or it.commands.get(c.name) != c) return Value.empty;
            old = c.name;
        }
        endCommand(it, old, c);
        // The end of an object removes its command. A script of the end can
        // put a new command in its place, which stays.
        if (it.commands.get(old)) |now| {
            if (now != c) return Value.empty;
        } else try it.commands.put(it.alloc(), old, c);
    };
    const kv = it.commands.fetchRemove(old) orelse
        return noRename(it, argv);
    it.epoch += 1;
    try @import("builtinens.zig").replaced(it, kv.value);
    if (new.len == 0) {
        // The imports of a deleted command go away.
        if (eql(kv.value.name, old)) {
            var gone: std.ArrayList([]const u8) = .empty;
            try chargeEntries(it, it.commands.count());
            var iter = it.commands.iterator();
            while (iter.next()) |e| if (e.value_ptr.* == kv.value) try gone.append(it.alloc(), e.key_ptr.*);
            for (gone.items) |k| {
                _ = it.commands.remove(k);
                try ns.dropImportsOf(it, k);
            }
        }
        // The imports that came from the key, also an import of an import.
        try ns.dropImportsOf(it, old);
        return Value.empty;
    }
    if (!it.ens_made and @import("builtinens.zig").wanted(it, new)) try @import("builtinens.zig").make(it);
    if (it.commands.contains(new)) {
        try it.commands.put(it.alloc(), kv.key, kv.value);
        return it.failCode("TCL OPERATION RENAME TARGET_EXISTS", "can't rename to \"{s}\": command already exists", .{new_given});
    }
    // An alias must not get a name that makes it call itself.
    if (comptime @import("features.zig").on("interp")) {
        @import("child.zig").checkRename(it, kv.value, new_given) catch |e| {
            try it.commands.put(it.alloc(), kv.key, kv.value);
            return e;
        };
    }
    const new_key = try it.alloc().dupe(u8, new);
    try it.commands.put(it.alloc(), new_key, kv.value);
    // An import shares the command of its origin: a rename of the import
    // changes neither the name nor the namespace of the origin.
    const origin = eql(kv.value.name, old);
    if (origin) kv.value.name = new_key;
    if (kv.value.traces != null) {
        // The rename traces run while the command has both names, as in
        // Tcl. A trace can delete or rename the command, and the rename
        // then has nothing left to do.
        try it.commands.put(it.alloc(), kv.key, kv.value);
        try trace.commandEvent(it, kv.value, old, new, 1);
        const still_old = it.commands.get(kv.key) == kv.value;
        if (still_old) _ = it.commands.remove(kv.key);
        if (it.commands.get(new_key) != kv.value) return Value.empty;
        if (!still_old) {
            _ = it.commands.remove(new_key);
            it.epoch += 1;
            return Value.empty;
        }
        it.epoch += 1;
    }
    if (comptime features.on("oo")) if (origin) @import("oo.zig").commandRenamed(kv.value, new_key);
    // A proc runs in the namespace of its new name, as in Tcl.
    if (origin and kv.value.impl == .proc) (try @import("proctmpl.zig").own(it, kv.value)).ns = try it.internNs(ns.qualifiers(new_key));
    try ns.renameImportKey(it, old, new_key);
    return Value.empty;
}

fn codeOf(it: *Interp, v: Value) Error!interp.ReturnCode {
    const s = try it.str(v);
    if (std.meta.stringToEnum(interp.ReturnCode, s)) |c| return c;
    // A code is a 32-bit int, as in Tcl, and reads as signed: -1 and
    // 4294967295 are the same code. Tcl takes each value of 32 bits
    // with a sign, from -0xFFFFFFFF up, and wraps it. Tcl 9.1 takes
    // no code below -2147483648.
    const low: i64 = if (it.tcl9()) std.math.minInt(i32) else -@as(i64, std.math.maxInt(u32));
    if (v.asInt()) |n| if (n >= low and n <= std.math.maxInt(u32)) return @fromBackingInt(@as(u32, @truncate(@as(u64, @bitCast(n)))));
    return it.failCode("TCL RESULT ILLEGAL_CODE", "bad completion code \"{s}\": must be ok, error, return, break, continue, or an integer", .{s});
}

fn expandOptions(it: *Interp, pairs: *std.ArrayList(Value), opts: Value, short: bool) Error!void {
    try it.checkNative();
    const l = it.list(opts) catch |e| if (e == error.TclError) null else return e;
    if (l == null or l.?.len % 2 != 0) {
        const text = try it.str(opts);
        if (short) return it.failCode("TCL RESULT ILLEGAL_OPTIONS", "expected dict but got \"{s}\"", .{text});
        return it.failCode("TCL RESULT ILLEGAL_OPTIONS", "bad -options value: expected dictionary but got \"{s}\"", .{text});
    }
    var q: usize = 0;
    while (q < l.?.len) : (q += 2) {
        if (eql(try it.str(l.?[q]), "-options")) {
            try expandOptions(it, pairs, l.?[q + 1], false);
        } else try pairs.appendSlice(it.alloc(), l.?[q .. q + 2]);
    }
}

fn cmdReturn(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    var code: interp.ReturnCode = .ok;
    var level: u32 = 1;
    var ecode: ?Value = null;
    var einfo: ?Value = null;
    var eline: ?Value = null;
    var estack: ?Value = null;
    var code_v: ?Value = null;
    var i: usize = 1;
    // The pairs of the options. `-options` adds the pairs of its dict.
    var pairs: std.ArrayList(Value) = .empty;
    while (i + 1 < argv.len) : (i += 2) {
        const opt = try it.str(argv[i]);
        if (opt.len == 0 or opt[0] != '-') break;
        if (eql(opt, "-options")) {
            // The pairs of the dict go in first, then the pairs of an
            // -options key inside it, as in Tcl.
            var opts = argv[i + 1];
            if (it.tcl9()) {
                // ExpandedOptions (tclResult.c, Tcl 9.1): a nested
                // -options expands in its place, at any depth.
                try expandOptions(it, &pairs, opts, argv.len == 4);
                continue;
            }
            while (true) {
                const l = it.list(opts) catch |e| if (e == error.TclError) null else return e;
                if (l == null or l.?.len % 2 != 0) {
                    // Tcl compiles `return -options X VALUE` and gives a
                    // shorter message there.
                    const text = try it.str(opts);
                    if (argv.len == 4) return it.failCode("TCL RESULT ILLEGAL_OPTIONS", "expected dict but got \"{s}\"", .{text});
                    return it.failCode("TCL RESULT ILLEGAL_OPTIONS", "bad -options value: expected dictionary but got \"{s}\"", .{text});
                }
                var nested: ?Value = null;
                var q: usize = 0;
                while (q < l.?.len) : (q += 2) {
                    if (eql(try it.str(l.?[q]), "-options")) {
                        nested = l.?[q + 1];
                    } else try pairs.appendSlice(it.alloc(), l.?[q .. q + 2]);
                }
                opts = nested orelse break;
            }
        } else try pairs.appendSlice(it.alloc(), argv[i .. i + 2]);
    }
    // The options other than -code and -level, as a dict: a key keeps
    // the place of its first pair and the value of its last pair.
    var extra: std.ArrayList(Value) = .empty;
    var k: usize = 0;
    while (k + 1 < pairs.items.len) : (k += 2) {
        const opt = try it.str(pairs.items[k]);
        const v = pairs.items[k + 1];
        if (!eql(opt, "-code") and !eql(opt, "-level")) {
            var j: usize = 0;
            while (j < extra.items.len) : (j += 2) {
                if (eql(try it.str(extra.items[j]), opt)) break;
            }
            if (j < extra.items.len) extra.items[j + 1] = v else try extra.appendSlice(it.alloc(), &.{ pairs.items[k], v });
        }
        if (eql(opt, "-code")) {
            // Only the last -code counts, as in a dict.
            code_v = v;
        } else if (eql(opt, "-level")) {
            const n = v.asInt() orelse -1;
            if (n < 0) return it.fail("bad -level value: expected non-negative integer but got \"{s}\"", .{try it.str(v)});
            // A level above 32 bits is above each depth of the stack, as the
            // largest 32-bit number is.
            level = @intCast(@min(n, std.math.maxInt(u32)));
        } else if (eql(opt, "-errorcode")) {
            ecode = v;
        } else if (eql(opt, "-errorinfo")) {
            einfo = v;
        } else if (eql(opt, "-errorline")) {
            eline = v;
        } else if (eql(opt, "-errorstack")) {
            estack = v;
        }
    }
    // TclMergeReturnOptions (tclResult.c): -errorcode and -errorstack
    // must be lists, and -errorstack has an even size.
    if (ecode) |v| {
        _ = it.list(v) catch return it.failCode("TCL RESULT ILLEGAL_ERRORCODE", "bad -errorcode value: expected a list but got \"{s}\"", .{try it.str(v)});
    }
    if (estack) |v| {
        const l = it.list(v) catch return it.failCode("TCL RESULT NONLIST_ERRORSTACK", "bad -errorstack value: expected a list but got \"{s}\"", .{try it.str(v)});
        if (l.len % 2 != 0) return it.failCode("TCL RESULT ODDSIZEDLIST_ERRORSTACK", "forbidden odd-sized list for -errorstack: \"{s}\"", .{try it.str(v)});
    }
    if (code_v) |v| code = try codeOf(it, v);
    it.result = if (i < argv.len) argv[i] else Value.empty;
    if (code == .@"error") {
        it.err.code = ecode orelse .{ .str = "NONE" };
        if (einfo) |info| try startInfo(it, info);
        // A given -errorline is the line of the error (TclProcessReturn,
        // tclResult.c), and the line of the proc in the trace comes from
        // it.
        if (eline) |v| if (v.asInt()) |n| if (n > 0 and n <= std.math.maxInt(u32)) {
            it.err.proc_line = @intCast(n);
            it.err.line_fixed = it.frame;
        };
        if (estack) |v| {
            // A given -errorstack replaces the stack of the error.
            it.err.stack = .empty;
            try it.err.stack.appendSlice(it.alloc(), try it.list(v));
            it.err.keep_stack = true;
            it.err.stack_given = true;
            it.err.last_stack = v;
        }
    }
    if (level == 0) {
        // The code applies to the `return` command itself.
        return switch (code) {
            .ok => blk: {
                it.ok_opts = extra.items;
                break :blk it.result;
            },
            .@"error" => error.TclError,
            .@"return" => blk: {
                it.ret_code = .ok;
                it.ret_level = 1;
                it.ret_opts = &.{};
                break :blk error.TclReturn;
            },
            .@"break" => error.TclBreak,
            .@"continue" => error.TclContinue,
            _ => blk: {
                it.err.custom_code = @backingInt(code);
                break :blk error.TclCustom;
            },
        };
    }
    // `-code return` with a level of n is the code ok with a level of
    // n + 1, as in Tcl.
    if (code == .@"return") {
        code = .ok;
        level += 1;
    }
    it.ret_code = code;
    it.ret_level = level;
    it.ret_opts = extra.items;
    return error.TclReturn;
}

/// Starts the trace of an error with a given text.
fn startInfo(it: *Interp, info: Value) Error!void {
    const text = try it.str(info);
    if (text.len == 0) return;
    it.err.active = true;
    it.err.info = .empty;
    try it.err.info.appendSlice(it.alloc(), text);
    it.err.skip_info = true;
    it.endEvaluation();
}

fn cmdError(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 2 or argv.len > 4) return it.wrongArgs("error message ?errorInfo? ?errorCode?");
    it.result = argv[1];
    it.err.code = if (argv.len == 4) argv[3] else .{ .str = "NONE" };
    if (argv.len >= 3) try startInfo(it, argv[2]);
    return error.TclError;
}

fn cmdThrow(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 3) return it.wrongArgs("throw type message");
    if ((try it.list(argv[1])).len == 0) return it.failCode("TCL OPERATION THROW BADEXCEPTION", "type must be non-empty list", .{});
    it.result = argv[2];
    it.err.code = argv[1];
    return error.TclError;
}

/// The end of a script that ran under `catch` or `try`.
pub const Caught = struct {
    code: i64 = 0,
    res: Value = Value.empty,
    /// The code and the level of a caught `return`.
    ret_code: interp.ReturnCode = .ok,
    ret_level: u32 = 1,
    /// The other options of a caught `return`, as pairs.
    ret_opts: []const Value = &.{},
    /// The other options of a `return` that ended with ok in the script.
    ok_opts: []const Value = &.{},
    error_code: Value = .{ .str = "NONE" },
    error_info: Value = Value.empty,
    error_stack: Value = Value.empty,
    error_line: u32 = 0,
    /// The options of the exception that this one replaced in `try`.
    during: ?Value = null,
    /// The text that a read decoded before its encoding error (-data).
    data: ?Value = null,

    /// The options dict: the third argument of `catch`.
    pub fn options(c: Caught, it: *Interp) Error!Value {
        // A caught `return -code error` has `-errorcode NONE` with no
        // other option too (init.test 5.0).
        if (c.code == 2 and (c.ret_opts.len > 0 or c.ret_code == .@"error")) return c.returnOptions(it);
        if (c.code == 0 and c.ok_opts.len > 0) {
            const a = it.alloc();
            var o: std.ArrayList(Value) = .empty;
            try o.appendSlice(a, c.ok_opts);
            try o.appendSlice(a, &.{ .{ .str = "-code" }, .{ .int = 0 }, .{ .str = "-level" }, .{ .int = 0 } });
            return value.newList(a, o.items);
        }
        var o: [16]Value = undefined;
        o[0] = .{ .str = "-code" };
        o[1] = .{ .int = if (c.code == 2) @as(i32, @bitCast(@backingInt(c.ret_code))) else c.code };
        o[2] = .{ .str = "-level" };
        o[3] = .{ .int = if (c.code == 2) c.ret_level else 0 };
        if (c.code != 1) return value.newList(it.alloc(), o[0..4]);
        o[4] = .{ .str = "-errorstack" };
        o[5] = c.error_stack;
        o[6] = .{ .str = "-errorcode" };
        o[7] = c.error_code;
        o[8] = .{ .str = "-errorinfo" };
        o[9] = c.error_info;
        o[10] = .{ .str = "-errorline" };
        o[11] = .{ .int = c.error_line };
        var n: usize = 12;
        if (c.during) |d| {
            o[12] = .{ .str = "-during" };
            o[13] = d;
            n = 14;
        }
        if (c.data) |d| {
            o[n] = .{ .str = "-data" };
            o[n + 1] = d;
            n += 2;
        }
        return value.newList(it.alloc(), o[0..n]);
    }

    /// The options dict of a caught `return` with options: its options
    /// in their order, then `-code` and `-level`. With `-code error` and
    /// `-errorinfo`, Tcl also adds `-errorline 1` when it is absent, and
    /// with `-code error` `-errorcode NONE`.
    fn returnOptions(c: Caught, it: *Interp) Error!Value {
        const a = it.alloc();
        var o: std.ArrayList(Value) = .empty;
        try o.appendSlice(a, c.ret_opts);
        try o.appendSlice(a, &.{ .{ .str = "-code" }, .{ .int = @as(i32, @bitCast(@backingInt(c.ret_code))) }, .{ .str = "-level" }, .{ .int = c.ret_level } });
        if (c.ret_code == .@"error") {
            if (!try hasKey(it, c.ret_opts, "-errorcode")) try o.appendSlice(a, &.{ .{ .str = "-errorcode" }, .{ .str = "NONE" } });
        }
        if (c.ret_code == .@"error" and try hasKey(it, c.ret_opts, "-errorinfo")) {
            if (!try hasKey(it, c.ret_opts, "-errorline")) try o.appendSlice(a, &.{ .{ .str = "-errorline" }, .{ .int = 1 } });
        }
        return value.newList(a, o.items);
    }

    /// Sets the error state of a caught `return -code error` again, as
    /// `return` set it: a script that ran after the catch can change it.
    fn returnError(c: Caught, it: *Interp) Error!void {
        it.err.code = c.error_code;
        var k: usize = 0;
        while (k + 1 < c.ret_opts.len) : (k += 2) {
            const opt = try it.str(c.ret_opts[k]);
            const v = c.ret_opts[k + 1];
            if (eql(opt, "-errorinfo")) {
                try startInfo(it, v);
            } else if (eql(opt, "-errorstack")) {
                it.err.stack = .empty;
                try it.err.stack.appendSlice(it.alloc(), try it.list(v));
                it.err.keep_stack = true;
                it.err.stack_given = true;
                it.err.last_stack = v;
            }
        }
    }

    fn hasKey(it: *Interp, pairs: []const Value, key: []const u8) Error!bool {
        var k: usize = 0;
        while (k + 1 < pairs.len) : (k += 2) {
            if (eql(try it.str(pairs[k]), key)) return true;
        }
        return false;
    }

    /// Gives the end of the script again to the caller.
    pub fn raise(c: Caught, it: *Interp) Error!Value {
        it.result = c.res;
        switch (c.code) {
            0 => {
                // The options of a `return -level 0` go on to the caller.
                it.ok_opts = c.ok_opts;
                return c.res;
            },
            1 => {
                it.err.code = c.error_code;
                try startInfo(it, c.error_info);
                it.err.skip_info = false;
                // The trace is complete for this evaluation.
                it.err.logged_len = it.err.info.items.len;
                it.err.stack = .empty;
                try it.err.stack.appendSlice(it.alloc(), try it.list(c.error_stack));
                it.err.proc_line = c.error_line;
                it.err.log_cmd = null;
                it.pending_during = c.during;
                return error.TclError;
            },
            2 => {
                it.ret_code = c.ret_code;
                it.ret_level = c.ret_level;
                it.ret_opts = c.ret_opts;
                if (c.ret_code == .@"error") try c.returnError(it);
                return error.TclReturn;
            },
            3 => return error.TclBreak,
            4 => return error.TclContinue,
            else => {
                it.err.custom_code = @truncate(@as(u64, @bitCast(c.code)));
                return error.TclCustom;
            },
        }
    }
};

/// Runs a script and catches its end. The end of the compute limit is not
/// caught: it stays an error.
pub fn runCaught(it: *Interp, script: Error!*interp.Script) Error!Caught {
    return runCaughtBody(it, script, &.{}, null);
}

/// `runCaught` for the body of a command with the words `argv`.
/// With `site`, an error gets that command in its trace before the catch.
fn runCaughtBody(it: *Interp, script: Error!*interp.Script, argv: []const Value, site: ?*Cmd) Error!Caught {
    // The body can yield and resume from another level (ztcl#1321).
    const depth = coro.ownDepth(it);
    const frame = it.frame;
    var c: Caught = .{};
    it.ok_opts = &.{};
    const r = if (script) |sc| it.evalBody(sc, argv, &.{}) else |e| e;
    if (r) |v| {
        c.res = v;
        c.ok_opts = it.ok_opts;
        it.ok_opts = &.{};
    } else |e| {
        c.code = switch (e) {
            error.OutOfMemory => return e,
            error.TclError => 1,
            error.TclReturn => 2,
            error.TclBreak => 3,
            error.TclContinue => 4,
            error.TclCustom => it.customCode(),
        };
        // `break` and `continue` leave an empty result, and
        // `return -level 0 -code break VALUE` leaves VALUE.
        c.res = it.result;
        if (c.code == 2) {
            c.ret_code = it.ret_code;
            c.ret_level = it.ret_level;
            c.ret_opts = it.ret_opts;
            it.ret_opts = &.{};
            // The error code of `return -code error` stays in the
            // interp. A later `catch` replaces it, so keep it here.
            if (c.ret_code == .@"error") c.error_code = it.err.code;
        }
    }
    if (c.code == 1) {
        // A script cannot catch the end of its compute limit or of its memory.
        if (it.uncatchable() or coro.unwinding(it)) return error.TclError;
        c.error_line = it.err.proc_line;
        if (it.err.data) |d| if (it.result == .str and it.result.str.ptr == it.err.data_msg) {
            c.data = d;
        };
        it.err.data = null;
        // A catch in the frame of an `uplevel` ends the stack with the
        // count of levels up, as in Tcl.
        if (it.up_from) |from| if (it.err.active and !it.err.stack_given and from.level > it.frame.level) {
            try it.err.stack.appendSlice(it.alloc(), &.{ .{ .str = "UP" }, .{ .int = @as(i64, from.level) - @as(i64, it.frame.level) } });
        };
        if (site) |s| if (it.err.active) {
            it.endEvaluation();
            try it.addErrorInfo(s);
        };
        try it.finishError();
        c.error_code = it.err.code;
        c.error_info = it.last_info;
        c.error_stack = it.err.last_stack;
        c.during = it.last_during;
    }
    std.debug.assert(coro.ownDepth(it) == depth and it.frame == frame);
    it.err.line = 0;
    return c;
}

/// The debugger counts the open bodies that catch an error, for its
/// exception filter `uncaught`. With no debugger, it costs one test.
fn enterCatch(it: *Interp) bool {
    const probe = @import("probe.zig");
    if (comptime !probe.enabled) return false;
    const s = it.traces.probes orelse return false;
    if (s.line_hook == null) return false;
    s.catching += 1;
    return true;
}

fn leaveCatch(it: *Interp, on: bool) void {
    if (!on) return;
    if (it.traces.probes) |s| s.catching -|= 1;
}

fn cmdCatch(it: *Interp, argv: []const Value, cmd: ?*Cmd) Error!Value {
    if (argv.len < 2 or argv.len > 4) return it.wrongArgs("catch script ?resultVarName? ?optionVarName?");
    // Tcl compiles `catch` in a proc body, and also outside one when it
    // has no variables. A compiled `catch` of a script that is not a
    // literal word adds the `catch` command to the error trace.
    var site: ?*Cmd = null;
    if (cmd) |c| {
        const in_proc = it.frame != &it.global and it.frame.ns == null;
        const literal = !c.has_expand and c.words.len > 1 and c.words[1].kind == .lit;
        if (!literal and (in_proc or argv.len == 2)) site = c;
    }
    const counted = enterCatch(it);
    const r = runCaughtBody(it, it.scriptOf(argv, 1, cmd), argv, site);
    leaveCatch(it, counted);
    var c = try r;
    // The line of the error stays for a later `error msg info`, as a
    // line of the script around the `catch`.
    if (c.code == 1 and literalWord(cmd, 1)) {
        it.err.proc_line = cmd.?.words[1].line + c.error_line -| 1;
        it.err.caught_frame = it.frame;
        it.err.caught_nest = it.nest;
        // Tcl compiles a `catch` of a literal script in a proc body into
        // the body (TclCompileCatchCmd, tclCompCmds.c), so -errorline
        // counts from the first line of the body, not of the script.
        if (it.frame != &it.global and it.frame.ns == null) {
            const at = @import("infoframe.zig").bodyLine(it, cmd.?) orelse cmd.?.line;
            c.error_line = at + (cmd.?.words[1].line -| cmd.?.line) + c.error_line -| 1;
        }
    } else if (c.code == 1 and cmd != null and it.frame != &it.global and it.frame.ns == null) {
        // A computed script has no lines in the proc body: Tcl gives the
        // line of the `catch` in the body, as tclsh 8.6 and 9.1 do
        // (execute-8.5).
        c.error_line = @import("infoframe.zig").bodyLine(it, cmd.?) orelse cmd.?.line;
    }
    if (argv.len >= 3) try it.setVar(try it.str(argv[2]), c.res);
    if (argv.len == 4) try it.setVar(try it.str(argv[3]), try c.options(it));
    return .{ .int = c.code };
}

/// `try body ?on code vars script ...? ?trap pattern vars script ...?
/// ?finally script?`
/// The checks of the words of `try` before its body runs. It returns
/// whether a handler catches an error, or null when the words are
/// wrong and the error is set. It is not inline: a deep nest of `try`
/// keeps only the small frame of `cmdTry` on the native stack.
noinline fn tryCheck(it: *Interp, argv: []const Value, end: usize) Error!bool {
    const usage = "try body ?handler ...? ?finally script?";
    if ((end - 2) % 4 != 0) {
        if (end == argv.len - 0 and (end - 2) % 4 == 1 and eql(try it.str(argv[end - 1]), "finally"))
            return it.fail("wrong # args to finally clause: must be \"... finally script\"", .{});
        // The first clause with too few words names the error.
        var k: usize = 2;
        while (k + 4 <= end) k += 4;
        if (k < end) {
            const kind = try it.str(argv[k]);
            if (eql(kind, "on")) return it.fail("wrong # args to on clause: must be \"... on code variableList script\"", .{});
            if (eql(kind, "trap")) return it.fail("wrong # args to trap clause: must be \"... trap pattern variableList script\"", .{});
        }
        return it.wrongArgs(usage);
    }
    // Check the handlers before the body runs. A `trap` or an `on
    // error` handler catches an error, for the debugger.
    var catches = false;
    var h: usize = 2;
    while (h < end) : (h += 4) {
        const kind = try it.str(argv[h]);
        if (eql(kind, "on")) {
            catches = catches or (try tryCode(it, argv[h + 1])) == 1;
        } else if (eql(kind, "trap")) {
            catches = true;
            _ = it.list(argv[h + 1]) catch return it.fail("bad prefix '{s}': must be a list", .{try it.str(argv[h + 1])});
        } else return it.fail("bad handler \"{s}\": must be finally, on, or trap", .{kind});
        if ((try it.list(argv[h + 2])).len > 2 and !it.tcl9()) return it.fail("wrong # args to {s} clause: must be \"... {s} {s} variableList script\"", .{ kind, kind, if (eql(kind, "on")) "code" else "pattern" });
    }
    if (end > 2 and eql(try it.str(argv[end - 1]), "-")) return it.fail("last non-finally clause must not have a body of \"-\"", .{});
    return catches;
}

fn cmdTry(it: *Interp, argv: []const Value, cmd: ?*Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("try body ?handler ...? ?finally script?");
    var finally: ?usize = null;
    var end = argv.len;
    if (argv.len >= 4 and eql(try it.str(argv[argv.len - 2]), "finally")) {
        finally = argv.len - 1;
        end = argv.len - 2;
    }
    const catches = try tryCheck(it, argv, end);
    const counted = catches and enterCatch(it);
    // A body that is not a literal word adds the `try` command.
    const first = runCaughtBody(it, it.scriptOf(argv, 1, cmd), argv, if (literalWord(cmd, 1)) null else cmd);
    leaveCatch(it, counted);
    return tryFinish(it, argv, cmd, try first, end, finally);
}

/// The handlers and the finally script of `try`, after its body.
noinline fn tryFinish(it: *Interp, argv: []const Value, cmd: ?*Cmd, first: Caught, end: usize, finally: ?usize) Error!Value {
    var out = first;
    // An error of a literal body has its line in the script of `try`, as
    // in Tcl, unless a handler or the finally script replaces it.
    var body_line = false;
    if (out.code == 1 and literalWord(cmd, 1)) {
        out.error_line = cmd.?.words[1].line + out.error_line -| 1;
        body_line = true;
    }
    var h: usize = 2;
    while (h < end) : (h += 4) {
        const kind = try it.str(argv[h]);
        var hit = false;
        if (eql(kind, "on")) {
            hit = (try tryCode(it, argv[h + 1])) == out.code;
        } else if (out.code == 1) {
            const pat = try it.list(argv[h + 1]);
            const code = it.list(out.error_code) catch &[_]Value{};
            hit = pat.len <= code.len;
            if (hit) for (pat, code[0..pat.len]) |x, y| {
                if (!eql(try it.str(x), try it.str(y))) hit = false;
            };
        }
        if (!hit) continue;
        const vars = try it.list(argv[h + 2]);
        const opts = try out.options(it);
        // A body of "-" uses the body of the next handler.
        var body = h + 3;
        while (eql(try it.str(argv[body]), "-")) body += 4;
        const res = out.res;
        out = blk: {
            if (vars.len >= 1) it.setVar(try it.str(vars[0]), res) catch |e| break :blk try runCaught(it, e);
            if (vars.len >= 2) it.setVar(try it.str(vars[1]), opts) catch |e| break :blk try runCaught(it, e);
            var next = try runCaught(it, it.scriptOf(argv, body, cmd));
            if (next.code == 1) {
                next.during = opts;
                if (!literalWord(cmd, body) or !inProc(it)) {
                    next.error_info = .{ .str = try std.fmt.allocPrint(it.alloc(), "{s}\n    (\"try ... {s}\" handler line {d})", .{ try it.str(next.error_info), kind, next.error_line }) };
                }
            }
            break :blk next;
        };
        body_line = false;
        break;
    }
    if (finally) |f| {
        var fin = try runCaught(it, it.scriptOf(argv, f, cmd));
        if (fin.code != 0) {
            if (fin.code == 1) fin.during = try out.options(it);
            out = fin;
            body_line = false;
        }
    }
    const r = out.raise(it);
    if (body_line) it.err.line_known = true;
    return r;
}

fn tryCode(it: *Interp, v: Value) Error!i64 {
    const s = try it.str(v);
    if (std.meta.stringToEnum(interp.ReturnCode, s)) |c| return @backingInt(c);
    // A code is a 32-bit int, as in Tcl.
    if (v.asInt()) |n| if (n >= std.math.minInt(i32) and n <= std.math.maxInt(i32)) return n;
    return it.failCode("TCL RESULT ILLEGAL_CODE", "bad completion code \"{s}\": must be ok, error, return, break, continue, or an integer", .{s});
}

fn cmdExpr(it: *Interp, argv: []const Value, cmd: ?*Cmd) Error!Value {
    if (argv.len == 2) return expr.numberForm(it, try expr.eval(it, try it.exprOf(argv, 1, cmd)));
    if (argv.len < 2) return it.wrongArgs("expr arg ?arg ...?");
    // As in Tcl, a call with the literal name joins the words with one
    // space each; a call with a computed name joins them as concat does.
    const literal = if (cmd) |c| c.words.len > 0 and c.words[0].kind == .lit else false;
    if (!literal) return expr.numberForm(it, try expr.eval(it, try expr.compile(it, try listcmd.concat(it, argv[1..]))));
    var out: std.ArrayList(u8) = .empty;
    for (argv[1..], 0..) |v, i| {
        if (i > 0) try out.append(it.alloc(), ' ');
        try out.appendSlice(it.alloc(), try it.str(v));
    }
    return expr.numberForm(it, try expr.eval(it, try expr.compile(it, out.items)));
}

fn cmdEval(it: *Interp, argv: []const Value, cmd: ?*Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("eval arg ?arg ...?");
    return evalContext(it, evalRun(it, argv, cmd), "eval");
}

/// Adds the context line `("NAME" body line N)` to an error that leaves
/// the body of `eval`, `uplevel`, or a loop that Tcl does not compile.
pub fn evalContext(it: *Interp, r: Error!Value, comptime name: []const u8) Error!Value {
    return r catch |e| {
        if (e == error.TclError) it.addContext("\n    (\"" ++ name ++ "\" body line {d})", .{it.err.proc_line});
        return e;
    };
}

/// A list that runs as one command with its items as the words, with
/// no parse: a pure list, with no string form, as in Tcl. A list with a
/// string, such as the text of a script that `list_shimmer` gave a list
/// (#284), runs its string: the text `puts a; puts b` is two commands
/// but one list.
fn isPureList(v: Value) bool {
    return v == .list and v.list.obj.str_for != v.list.len;
}

fn evalRun(it: *Interp, argv: []const Value, cmd: ?*Cmd) Error!Value {
    // A list value has its words already, as in Tcl: no text, no parse.
    if (argv.len == 2 and isPureList(argv[1]) and it.nest != 0) return it.evalWordsBody(argv, argv[1].list.items(), cmd);
    if (argv.len == 2) return it.evalBody(try it.scriptOf(argv, 1, cmd), argv, &.{});
    // A first word with a command value keeps it: the words are its
    // words and the items of each other word, with no text to parse
    // (ztcl#2398).
    if (try commandWords(it, argv[1..])) |words| return it.evalWordsAt(words, cmd);
    if (it.nest != 0) if (try joinWords(it, argv[1..])) |words| return it.evalWordsAt(words, cmd);
    const s = try it.scriptOfValue(.{ .str = try concat(it, argv[1..]) }, null);
    it.next_site = cmd;
    return it.evalBody(s, argv, &.{});
}

fn cmdSubst(it: *Interp, argv: []const Value, site: ?*Cmd) Error!Value {
    // Tcl 9.1 has the options that turn one substitution on (TIP 712).
    const nine = it.tcl9();
    if (argv.len < 2) {
        if (nine) return it.wrongArgs("subst ?-backslashes? ?-commands? ?-variables? ?-nobackslashes? ?-nocommands? ?-novariables? string");
        return it.wrongArgs("subst ?-nobackslashes? ?-nocommands? ?-novariables? string");
    }
    // A substituted command can call `subst`, so each call is one level.
    try it.checkNative();
    if (it.nest >= it.max_nest) return it.levelFail();
    it.nest += 1;
    defer it.nest -= 1;
    const a = it.alloc();
    // Bit 0 is backslashes, bit 1 is commands, and bit 2 is variables.
    var on: u3 = 0;
    var off: u3 = 0;
    for (argv[1 .. argv.len - 1]) |v| {
        const o = try it.str(v);
        const all_names = [_][]const u8{ "-nobackslashes", "-nocommands", "-novariables", "-backslashes", "-commands", "-variables" };
        const names: []const []const u8 = if (nine) &all_names else all_names[0..3];
        var hit: ?usize = null;
        var count: usize = 0;
        for (names, 0..) |n, k| {
            if (o.len > 0 and std.mem.startsWith(u8, n, o)) {
                hit = k;
                count += 1;
            }
        }
        if (count != 1) {
            const args = .{ if (count > 1 or o.len == 0) "ambiguous" else "bad", o, if (nine) "-backslashes, -commands, -variables, " else "" };
            // Tcl 9 puts the word in the error code.
            if (nine) return it.failWord("TCL LOOKUP INDEX option", o, "{s} option \"{s}\": must be {s}-nobackslashes, -nocommands, or -novariables", args);
            return it.failCode("TCL LOOKUP INDEX option", "{s} option \"{s}\": must be {s}-nobackslashes, -nocommands, or -novariables", args);
        }
        const bit = @as(u3, 1) << @intCast(hit.? % 3);
        if (hit.? < 3) off |= bit else on |= bit;
    }
    if (on != 0 and off != 0) return it.fail("cannot combine positive and negative options", .{});
    const kinds: u3 = if (on != 0) on else ~off;
    const do_bs = kinds & 1 != 0;
    const do_cmd = kinds & 2 != 0;
    const do_var = kinds & 4 != 0;
    const s = try it.str(argv[argv.len - 1]);
    var out: std.ArrayList(u8) = .empty;
    const flags: u64 = @as(u64, @intFromBool(do_bs)) | @as(u64, @intFromBool(do_cmd)) << 1 | @as(u64, @intFromBool(do_var)) << 2;
    if (s.len > 0) if (try (try it.fixedCaches()).subst.find(it, s, flags, substParts)) |parts| {
        for (parts) |*part| switch (part.*) {
            .lit => |b| try out.appendSlice(a, b),
            .variable => |ref| {
                var one: [1]interp.Part = undefined;
                const v = substVar(it, site, argv.len, s, ref, &one) catch |e| switch (substCode(it, e)) {
                    .stop => return .{ .str = out.items },
                    .skip => continue,
                    .use => it.result,
                    .fail => return e,
                };
                try out.appendSlice(a, try it.str(v));
            },
            .script => |sc| {
                // Each command substitution is a level of `info frame`.
                var lv: interp.Level = undefined;
                substLevel(it, site, argv.len, s, sc, &lv);
                defer it.levels = lv.next;
                var res: Value = Value.empty;
                var skip = false;
                for (sc.cmds) |*one| {
                    res = it.evalCmd(one) catch |e| switch (substCode(it, e)) {
                        .stop => return .{ .str = out.items },
                        .skip => {
                            skip = true;
                            break;
                        },
                        .use => {
                            res = it.result;
                            break;
                        },
                        .fail => return e,
                    };
                }
                if (!skip) try out.appendSlice(a, try it.str(res));
            },
        };
        return .{ .str = out.items };
    };
    var i: usize = 0;
    while (i < s.len) {
        const c = s[i];
        if (c == '\\' and do_bs) {
            i = try value.backslashHalves(a, s, i, &out, it.tcl == .v8_6);
        } else if (c == '$' and do_var) {
            var q: interp.Parser = .{ .a = a, .src = s, .pos = i, .join_halves = it.tcl == .v8_6, .tcl9 = it.tcl != .v8_6 };
            const r = q.parseVar() catch |e| switch (e) {
                error.OutOfMemory => return error.OutOfMemory,
                error.TclError => return it.fail("{s}", .{q.message}),
            };
            if (r) |ref| {
                i = q.pos;
                var one: [1]interp.Part = undefined;
                const v = substVar(it, site, argv.len, s, &ref, &one) catch |e| switch (substCode(it, e)) {
                    .stop => return .{ .str = out.items },
                    .skip => continue,
                    .use => it.result,
                    .fail => return e,
                };
                try out.appendSlice(a, try it.str(v));
            } else {
                try out.append(a, '$');
                i += 1;
            }
        } else if (c == '[' and do_cmd) {
            var q: interp.Parser = .{ .a = a, .src = s, .pos = i + 1, .join_halves = it.tcl == .v8_6, .tcl9 = it.tcl != .v8_6 };
            var bad = false;
            var whole: ?*interp.Script = null;
            const cmd_list: []interp.Cmd = if (q.parseScript(true)) |sc| blk: {
                whole = sc;
                break :blk sc.cmds;
            } else |e| blk: {
                if (e == error.OutOfMemory) return error.OutOfMemory;
                bad = true;
                // A command that the end of the text cut off does not run.
                var done = q.partial;
                if (done.len > 0) {
                    const last = done[done.len - 1].text;
                    if (@intFromPtr(last.ptr) + last.len >= @intFromPtr(s.ptr) + s.len) done = done[0 .. done.len - 1];
                }
                break :blk done;
            };
            var lv: interp.Level = undefined;
            if (whole) |sc| substLevel(it, site, argv.len, s, sc, &lv);
            defer if (whole != null) {
                it.levels = lv.next;
            };
            var res: Value = Value.empty;
            var skip = false;
            for (cmd_list) |*one| {
                res = it.evalCmd(one) catch |e| switch (substCode(it, e)) {
                    .stop => return .{ .str = out.items },
                    .skip => {
                        skip = true;
                        break;
                    },
                    .use => {
                        res = it.result;
                        break;
                    },
                    .fail => return e,
                };
            }
            if (bad) return it.fail("{s}", .{q.message});
            i = q.pos;
            if (!skip) try out.appendSlice(a, try it.str(res));
        } else {
            try out.append(a, c);
            i += 1;
        }
    }
    return .{ .str = out.items };
}

/// Makes the script `sc` of a command substitution of the text `s` of
/// `subst` the level `lv` of `info frame`. Tcl compiles the subst of a
/// literal word into the code of the level that runs it
/// (`infoframe.ruleOf`).
/// The reference `ref` of `subst` with its index as one literal when
/// the index has a command. Each command of the index is a level of
/// `info frame` at its line in the text, as a command of the text is
/// (info-30.46).
/// The value of one variable of `subst`. A break, a continue, or a
/// return in a command of its index acts on the whole variable, as in
/// Tcl: `subst {a $v([return x]) b}` is `a x b`.
fn substVar(it: *Interp, site: ?*Cmd, argc: usize, s: []const u8, ref: *const interp.VarRef, one: *[1]interp.Part) Error!Value {
    const flat = try substIndex(it, site, argc, s, ref, one);
    return it.readRef(&flat);
}

fn substIndex(it: *Interp, site: ?*Cmd, argc: usize, s: []const u8, ref: *const interp.VarRef, one: *[1]interp.Part) Error!interp.VarRef {
    const ix = ref.index orelse return ref.*;
    for (ix) |ip| {
        if (ip == .script) break;
    } else return ref.*;
    const a = it.alloc();
    var idx: std.ArrayList(u8) = .empty;
    for (ix) |*q| switch (q.*) {
        .lit => |b| try idx.appendSlice(a, b),
        .variable => |r2| try idx.appendSlice(a, try it.str(try it.readRef(r2))),
        .script => |sc| {
            var lv: interp.Level = undefined;
            substLevel(it, site, argc, s, sc, &lv);
            defer it.levels = lv.next;
            var res: Value = Value.empty;
            for (sc.cmds) |*c1| res = try it.evalCmd(c1);
            try idx.appendSlice(a, try it.str(res));
        },
    };
    one[0] = .{ .lit = idx.items };
    var flat = ref.*;
    flat.index = one;
    return flat;
}

fn substLevel(it: *Interp, site: ?*Cmd, argc: usize, s: []const u8, sc: *interp.Script, lv: *interp.Level) void {
    it.next_site = site;
    it.next_within = if (site) |c| (if (c.words.len == argc and c.words[c.words.len - 1].kind == .lit) s else "") else "";
    @import("infoframe.zig").enter(it, lv, sc);
}

/// The parts of the text `s` of `subst` with the options `flags` (bit 0
/// backslashes, bit 1 commands, bit 2 variables), for the parse cache.
/// A text with a syntax error gets null: it runs on the slow path of
/// `cmdSubst`, which runs the parts before the error. The parse charges
/// no compute units, so a hit and a miss count the same.
fn substParts(it: *Interp, s: []const u8, flags: u64) Error!?[]const interp.Part {
    const a = it.alloc();
    var parts: std.ArrayList(interp.Part) = .empty;
    var lit: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < s.len) {
        const c = s[i];
        if (c == '\\' and flags & 1 != 0) {
            i = try value.backslashHalves(a, s, i, &lit, it.tcl == .v8_6);
            continue;
        }
        if (c == '$' and flags & 4 != 0) {
            var q: interp.Parser = .{ .a = a, .src = s, .pos = i, .join_halves = it.tcl == .v8_6, .tcl9 = it.tcl != .v8_6 };
            const r = q.parseVar() catch |e| switch (e) {
                error.OutOfMemory => return error.OutOfMemory,
                error.TclError => return null,
            };
            if (r) |ref| {
                i = q.pos;
                try flushLit(a, &parts, &lit);
                try parts.append(a, .{ .variable = try interp.boxVar(a, ref) });
                continue;
            }
        } else if (c == '[' and flags & 2 != 0) {
            var q: interp.Parser = .{ .a = a, .src = s, .pos = i + 1, .join_halves = it.tcl == .v8_6, .tcl9 = it.tcl != .v8_6 };
            const sc = q.parseScript(true) catch |e| switch (e) {
                error.OutOfMemory => return error.OutOfMemory,
                error.TclError => return null,
            };
            i = q.pos;
            try flushLit(a, &parts, &lit);
            try parts.append(a, .{ .script = sc });
            continue;
        }
        try lit.append(a, c);
        i += 1;
    }
    try flushLit(a, &parts, &lit);
    return parts.items;
}

fn flushLit(a: std.mem.Allocator, parts: *std.ArrayList(interp.Part), lit: *std.ArrayList(u8)) !void {
    if (lit.items.len == 0) return;
    try parts.append(a, .{ .lit = lit.items });
    lit.* = .empty;
}

const SubstAction = enum { stop, skip, use, fail };

/// What `subst` does with the code of a substitution.
fn substCode(it: *Interp, e: Error) SubstAction {
    switch (e) {
        error.TclBreak => return .stop,
        error.TclContinue => return .skip,
        error.TclReturn => {
            it.ret_code = .ok;
            it.ret_level = 1;
            it.ret_opts = &.{};
            return .use;
        },
        error.TclCustom => return .use,
        else => return .fail,
    }
}

// The list commands (`listcmd.zig`).
const listcmd = @import("listcmd.zig");
pub const index = listcmd.index;
pub const checkSelect = listcmd.checkSelect;
pub const cmdLindex = listcmd.cmdLindex;
pub const cmdLappend = listcmd.cmdLappend;
pub const clampRange = listcmd.clampRange;
pub const cmdLreplace = listcmd.cmdLreplace;
pub const isGrapheme = listcmd.isGrapheme;
pub const text_cmd = listcmd.text_cmd;
pub const concat = listcmd.concat;
const cmdList = listcmd.cmdList;
const cmdLlength = listcmd.cmdLlength;
const cmdLrange = listcmd.cmdLrange;
const cmdLreverse = listcmd.cmdLreverse;
const cmdLinsert = listcmd.cmdLinsert;
const cmdLassign = listcmd.cmdLassign;
const cmdLrepeat = listcmd.cmdLrepeat;
const cmdLsearch = listcmd.cmdLsearch;
const cmdJoin = listcmd.cmdJoin;
const cmdSplit = listcmd.cmdSplit;
const cmdConcat = listcmd.cmdConcat;

// The command `string` (`stringcmd.zig`).
const stringcmd = @import("stringcmd.zig");
pub const globMatch = stringcmd.globMatch;
pub const bytes_per_unit = stringcmd.bytes_per_unit;
pub const entry_units = stringcmd.entry_units;
pub const chargeWork = stringcmd.chargeWork;
pub const chargeEntries = stringcmd.chargeEntries;
pub const Meter = stringcmd.Meter;
pub const globSteps = stringcmd.globSteps;
pub const charCount = stringcmd.charCount;
pub const lengthOf = stringcmd.lengthOf;
pub const charCountOf = stringcmd.charCountOf;
pub const byteOf = stringcmd.byteOf;
pub const byteAt = stringcmd.byteAt;
pub const charAt = stringcmd.charAt;
pub const cmdString = stringcmd.cmdString;
const siteSub = stringcmd.siteSub;
const noteSub = stringcmd.noteSub;
const StringSub = stringcmd.StringSub;

// ---- info, puts, array ----

fn namesList(it: *Interp, frame: *interp.Frame, pattern: ?[]const u8, links: bool) Error!Value {
    var out: std.ArrayList(Value) = .empty;
    try it.flushLazyOf(frame);
    try chargeEntries(it, frame.vars.items.len);
    for (frame.vars.items) |e| {
        // The global frame also has the variables of the namespaces, by
        // their qualified names. They are not global variables.
        if (frame == &it.global and std.mem.indexOf(u8, e.name, "::") != null) continue;
        if (!isSet(e.cell, links)) continue;
        if (pattern) |p| if (!try globSteps(it, p, e.name, false)) continue;
        try out.append(it.alloc(), .{ .str = e.name });
    }
    return value.wrapList(it.alloc(), out.items);
}

fn isSet(cell: *interp.Var, links: bool) bool {
    // A link is a variable of its frame, set or not, as in Tcl, whose
    // `info vars` lists each link.
    if (cell.v == .link) return links;
    return !(cell.v == .undef or cell.v == .dead or (cell.v == .traced and cell.v.traced.inner == .undef));
}

/// The variables of the namespace `space` (no leading "::", "" for the
/// global namespace) whose names match `pattern`. With `full`, each name
/// has the full form "::space::name".
fn nsVarNames(it: *Interp, space: []const u8, pattern: []const u8, full: bool, out: *std.ArrayList(Value)) Error!void {
    try chargeEntries(it, it.global.vars.items.len);
    for (it.global.vars.items) |e| {
        var name = e.name;
        if (space.len > 0) {
            if (!std.mem.startsWith(u8, name, space) or !std.mem.startsWith(u8, name[space.len..], "::")) continue;
            name = name[space.len + 2 ..];
        }
        if (std.mem.indexOf(u8, name, "::") != null) continue;
        if (!isSet(e.cell, true) and !it.declared.contains(e.name)) continue;
        if (!try globSteps(it, pattern, name, false)) continue;
        const v: Value = if (!full) .{ .str = name } else if (space.len > 0) .{ .str = try std.fmt.allocPrint(it.alloc(), "::{s}::{s}", .{ space, name }) } else .{ .str = try std.fmt.allocPrint(it.alloc(), "::{s}", .{name}) };
        try out.append(it.alloc(), v);
    }
}

/// `info vars`: a pattern with "::" lists the variables of that
/// namespace by their full names. In a frame of `namespace eval`, the
/// list has the variables of the namespace, and in Tcl 8.6 also the
/// global variables. Tcl 9 lists only the variables of the namespace
/// (InfoVarsCmd of generic/tclVar.c at core-9-1-0).
fn infoVars(it: *Interp, pattern: ?[]const u8) Error!Value {
    var out: std.ArrayList(Value) = .empty;
    if (pattern) |p| if (std.mem.indexOf(u8, p, "::") != null) {
        const q = ns.qualifiers(p);
        var space: []const u8 = undefined;
        if (std.mem.startsWith(u8, p, "::")) {
            space = std.mem.trim(u8, q, ":");
        } else if (it.ns.len > 0) {
            space = try std.fmt.allocPrint(it.alloc(), "{s}::{s}", .{ it.ns, q });
            if (!it.spaces.names.contains(space)) space = q;
        } else space = q;
        // From outside, no name finds a variable of an ended namespace.
        const inside = !std.mem.startsWith(u8, p, "::") and it.ns.len > 0;
        const probe = try std.mem.concat(it.alloc(), u8, &.{ space, "::*" });
        if (if (inside) ns.unseen(it, probe, null) else ns.hidesMember(it, probe, null)) return Value.empty;
        try nsVarNames(it, space, ns.tail(p), true, &out);
        return value.wrapList(it.alloc(), out.items);
    };
    if (it.frame.ns) |space| {
        const pat = pattern orelse "*";
        try nsVarNames(it, space, pat, false, &out);
        if (it.tcl9()) return value.wrapList(it.alloc(), out.items);
        var globals: std.ArrayList(Value) = .empty;
        // Tcl 9 (TIP 278): no global variable resolves in a namespace.
        if (!it.tcl9()) try nsVarNames(it, "", pat, false, &globals);
        for (globals.items) |g| {
            for (out.items) |o| {
                if (eql(o.str, g.str)) break;
            } else try out.append(it.alloc(), g);
        }
        return value.wrapList(it.alloc(), out.items);
    }
    return namesList(it, it.frame, pattern, true);
}

/// The subcommand of `info` that `word` names or is a unique prefix of.
fn infoSub(word: []const u8) ?InfoSub {
    if (std.meta.stringToEnum(InfoSub, word)) |w| return w;
    if (word.len == 0) return null;
    var found: ?InfoSub = null;
    inline for (comptime std.meta.fieldNames(InfoSub)) |name| {
        if (std.mem.startsWith(u8, name, word)) {
            if (found != null) return null;
            found = @field(InfoSub, name);
        }
    }
    return found;
}

/// The name of the host, as `info hostname` gives it. The name of the
/// machine is a fact of the host, so only an interpreter with the
/// capability `socket` or `env` gets it: such a script reaches the
/// network or the environment already. Each other interpreter gets
/// `localhost`, so its output is the same on each machine, as with
/// `tcl_platform`. On Windows the name is the DNS name of the machine
/// in lower case, as tclsh gives it (#2479).
fn hostName(it: *Interp) Error!Value {
    const builtin = @import("builtin");
    const cap = interp.Capability;
    const open = it.capabilities & (@backingInt(cap.socket) | @backingInt(cap.env)) != 0;
    if (open and comptime (builtin.os.tag == .linux or builtin.os.tag.isDarwin() or builtin.os.tag == .freebsd)) {
        const u = std.posix.uname();
        const name = std.mem.sliceTo(&u.nodename, 0);
        return .{ .str = try it.alloc().dupe(u8, name) };
    }
    if (open and comptime builtin.os.tag == .windows) {
        if (try windowsHostName(it)) |name| return .{ .str = name };
    }
    return .{ .str = "localhost" };
}

extern "kernel32" fn GetComputerNameExW(kind: u32, buf: ?[*]u16, size: *u32) callconv(.winapi) i32;

/// The DNS host name of Windows (ComputerNameDnsHostname) in lower case,
/// or null.
fn windowsHostName(it: *Interp) Error!?[]const u8 {
    var buf: [256]u16 = undefined;
    var n: u32 = buf.len;
    if (GetComputerNameExW(1, &buf, &n) == 0 or n == 0) return null;
    const name = std.unicode.utf16LeToUtf8Alloc(it.alloc(), buf[0..n]) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return null,
    };
    for (name) |*c| c.* = std.ascii.toLower(c.*);
    return name;
}

/// `info cmdtype commandName` of Tcl 9 (TIP 426), or null for another
/// subcommand: the kind of the implementation of a command. Each kind
/// has its own native function, so the function tells it; an imported
/// command is the command of another name under a second key.
fn infoCmdtype(it: *Interp, argv: []const Value, word: []const u8) Error!?Value {
    // `cmd` is ambiguous in Tcl 9 (cmdcount, cmdtype).
    if (eql(word, "cmd")) return it.failCode("TCL LOOKUP INDEX subcommand", "unknown or ambiguous subcommand \"{s}\": must be " ++ info_subs9, .{word});
    if (word.len < 4 or !std.mem.startsWith(u8, "cmdtype", word)) return null;
    if (argv.len != 3) return it.wrongArgs("info cmdtype commandName");
    // A safe interp hides `info cmdtype` (Tcl 9, tclBasic.c).
    if (it.file_guard) return it.fail("not allowed to invoke subcommand cmdtype of info", .{});
    const name = try it.str(argv[2]);
    const key = it.commandKey(name) orelse return it.failCode("TCL LOOKUP COMMAND", "unknown command \"{s}\"", .{name});
    const c = it.commands.get(key).?;
    if (!eql(std.mem.trimStart(u8, c.name, ":"), key)) return .{ .str = "import" };
    const f = switch (c.impl) {
        .proc => return .{ .str = "proc" },
        .native => |f| f,
    };
    const child = @import("child.zig");
    const kind: []const u8 = if (f == &child.aliasCall)
        "alias"
    else if (f == &child.childCmd)
        "interp"
    else if (f == &ns.ensembleCall)
        "ensemble"
    else if (f == &coro.resumeCmd)
        "coroutine"
    else if ((comptime features.on("oo")) and f == &@import("oo.zig").objCmd)
        "object"
    else if ((comptime features.on("oo")) and f == &@import("oo.zig").myCmd)
        "privateObject"
    else if ((comptime features.on("zlib")) and f == &@import("zlib.zig").streamCmd)
        "zlibStream"
    else
        "native";
    return .{ .str = kind };
}

/// The subcommands of `info` in Tcl 9.1, for the message of a bad one.
const info_subs9 = "args, body, class, cmdcount, cmdtype, commands, complete, constant, consts, coroutine, default, errorstack, exists, frame, functions, globals, hostname, level, library, loaded, locals, nameofexecutable, object, patchlevel, procs, script, sharedlibextension, tclversion, or vars";

/// `info constant varName` and `info consts ?pattern?` of Tcl 9.1
/// (TIP 677), or null for another subcommand. `consts` gives the names
/// of `info vars` that are constants.
fn infoConst(it: *Interp, argv: []const Value, word: []const u8) Error!?Value {
    if (word.len > 5 and std.mem.startsWith(u8, "constant", word)) {
        if (argv.len != 3) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"info constant varName\"", .{});
        return .{ .int = @intFromBool(try trace.isConstant(it, try it.str(argv[2]))) };
    }
    if (!eql(word, "consts")) return null;
    if (argv.len > 3) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"info consts ?pattern?\"", .{});
    const all = try it.list(try infoVars(it, if (argv.len > 2) try it.str(argv[2]) else null));
    var out: std.ArrayList(Value) = .empty;
    for (all) |name| {
        if (try trace.isConstant(it, try it.str(name))) try out.append(it.alloc(), name);
    }
    return try value.wrapList(it.alloc(), out.items);
}

const InfoSub = enum { args, body, class, cmdcount, commands, complete, coroutine, default, errorstack, exists, frame, functions, globals, hostname, level, library, loaded, locals, nameofexecutable, object, patchlevel, procs, script, sharedlibextension, tclversion, vars };

fn cmdInfo(it: *Interp, argv: []const Value, cmd: ?*Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("info subcommand ?arg ...?");
    const a = it.alloc();
    const word = try it.str(argv[1]);
    if (it.tcl9()) if (try infoConst(it, argv, word)) |v| return v;
    if (it.tcl9()) if (try infoCmdtype(it, argv, word)) |v| return v;
    const which: ?InfoSub = siteSub(InfoSub, &cmdInfo, argv, cmd) orelse infoSub(word);
    if (which) |w| noteSub(InfoSub, &cmdInfo, argv, cmd, w);
    const sub: []const u8 = if (which) |w| @tagName(w) else word;
    const pattern: ?[]const u8 = if (argv.len > 2) try it.str(argv[2]) else null;
    if (which) |w| switch (w) {
        .commands, .globals, .locals, .procs, .vars => if (argv.len > 3) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"info {s} ?pattern?\"", .{sub}),
        .cmdcount, .nameofexecutable, .patchlevel, .sharedlibextension, .tclversion, .library => if (argv.len != 2) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"info {s}\"", .{sub}),
        else => {},
    };
    if (which == .cmdcount) {
        // Tcl runs `info cmdcount` through the ensemble: its subcommand
        // is a second command, which counts after the read. A fresh
        // interpreter gives 1, and two reads with two commands between
        // them differ by 4 (info-3.1 of Tcl 8.6 and 9.1).
        const n = cmdCount(it);
        it.info_extra +%= 1;
        return .{ .int = n };
    }
    if (which == .coroutine) {
        if (argv.len != 2) return it.wrongArgs("info coroutine");
        return coro.current(it);
    }
    if (which == .sharedlibextension) return .{ .str = ".so" };
    if (which == .hostname) {
        if (argv.len != 2) return it.wrongArgs("info hostname");
        return hostName(it);
    }
    if (which == .errorstack) {
        if (argv.len > 3) return it.wrongArgs("info errorstack ?interp?");
        if (argv.len == 3) {
            const t = try @import("child.zig").resolve(it, argv[2]);
            // The value of a child is a copy in the arena of this one.
            if (t != it) return .{ .str = try a.dupe(u8, try t.str(t.err.last_stack)) };
        }
        return it.err.last_stack;
    }
    if (which == .frame) return infoframe.infoFrame(it, argv, cmd);
    if (which == .library) {
        return (try it.getVarOpt("::tcl_library")) orelse it.fail("no library has been specified for Tcl", .{});
    }
    if (which == .loaded) {
        if (argv.len > (if (it.tcl9()) @as(usize, 4) else 3)) return if (it.tcl9()) it.wrongArgs("info loaded ?interp? ?prefix?") else it.wrongArgs("info loaded ?interp?");
        const t = if (argv.len >= 3) try @import("child.zig").resolve(it, argv[2]) else it;
        // The static package `Dde` of `load {} Dde` (`dde.zig`) is the
        // one package of `load`. With a prefix, the result is the file of
        // the package: empty for a static one.
        if (argv.len == 4) return Value.empty;
        if (!t.dde_loaded) return Value.empty;
        const pair = [_]Value{ Value.empty, .{ .str = "Dde" } };
        return value.newList(a, &.{try value.newList(a, &pair)});
    }
    if (which == .functions) {
        if (argv.len > 3) return it.wrongArgs("info functions ?pattern?");
        return mathFuncs(it, pattern);
    }
    if (which == .exists) {
        if (argv.len != 3) return it.wrongArgs("info exists varName");
        const name, const idx = Interp.splitName(pattern.?);
        const cell = try it.findVar(it.frame, name, false) orelse return .{ .int = 0 };
        if (cell.v == .elem or cell.v == .traced) return .{ .int = @intFromBool(try trace.exists(it, cell, name, idx)) };
        if (idx) |i| return .{ .int = @intFromBool(cell.v == .arr and cell.v.arr.contains(i)) };
        return .{ .int = @intFromBool(cell.exists()) };
    } else if (which == .commands or which == .procs) {
        // A list of a namespace of the maps of the built-in ensembles has
        // their commands, such as ::tcl::dict::get.
        if (which == .commands and !it.ens_made and @import("builtinens.zig").wanted(it, pattern orelse "")) try @import("builtinens.zig").make(it);
        var out: std.ArrayList(Value) = .empty;
        const only_procs = which == .procs;
        // A qualified pattern lists one namespace with full names. A
        // plain pattern lists the current and the global namespace.
        const qualified = if (pattern) |p| std.mem.indexOf(u8, p, "::") != null else false;
        const space = if (qualified) std.mem.trim(u8, ns.qualifiers(pattern.?), ":") else it.ns;
        const pat: ?[]const u8 = if (qualified) ns.tail(pattern.?) else pattern;
        if (comptime features.on("oo")) if (qualified) try @import("oo.zig").wake(it, space);
        try chargeEntries(it, it.commands.count());
        var iter = it.commands.iterator();
        while (iter.next()) |e| {
            if (only_procs and e.value_ptr.*.impl != .proc) continue;
            const key = e.key_ptr.*;
            // A qualified pattern does not find a command of a namespace
            // that a script deleted while it ran, as in Tcl.
            if (qualified and it.spaces.dying.items.len != 0 and it.inDying(key)) continue;
            const local = eql(ns.qualifiers(key), space);
            const global = !qualified and std.mem.indexOf(u8, key, "::") == null;
            if (!local and !global) continue;
            if (!local and only_procs) continue;
            if (!local and it.ns.len > 0) {
                const mine = try std.fmt.allocPrint(a, "{s}::{s}", .{ it.ns, key });
                if (it.commands.contains(mine)) continue;
            }
            if (pat) |p| if (!try globSteps(it, p, ns.tail(key), false)) continue;
            var shown: []const u8 = key;
            if (qualified) {
                shown = try std.fmt.allocPrint(a, "::{s}", .{key});
            } else if (local and it.ns.len > 0) {
                // A plain pattern gives plain names, as InfoCommandsCmd of Tcl.
                shown = ns.tail(key);
            }
            try out.append(a, .{ .str = shown });
        }
        // A fixed order, for determinism.
        const S = struct {
            fn less(_: void, x: Value, y: Value) bool {
                return std.mem.order(u8, x.str, y.str) == .lt;
            }
        };
        std.mem.sort(Value, out.items, {}, S.less);
        // A plain pattern also lists the namespaces of the path, after the
        // current namespace and before the global one, with no repeat, as
        // InfoCommandsCmd of generic/tclNamesp.c in Tcl 8.6.16.
        if (which == .commands and !qualified and it.ns.len > 0) if (it.nsPath(it.ns)) |path| if (path.len > 0) {
            var locals: std.ArrayList(Value) = .empty;
            var globals: std.ArrayList(Value) = .empty;
            for (out.items) |v| {
                const mine = try std.fmt.allocPrint(a, "{s}::{s}", .{ it.ns, v.str });
                try (if (it.commands.contains(mine)) &locals else &globals).append(a, v);
            }
            var all: std.ArrayList(Value) = .empty;
            try all.appendSlice(a, locals.items);
            for (path) |pn| {
                if (pn.len == 0) continue;
                const start = all.items.len;
                var it2 = it.commands.iterator();
                while (it2.next()) |e| {
                    const key = e.key_ptr.*;
                    if (!eql(ns.qualifiers(key), pn)) continue;
                    if (pat) |pp| if (!try globSteps(it, pp, ns.tail(key), false)) continue;
                    const nm = ns.tail(key);
                    var seen = false;
                    for (all.items) |x| {
                        if (eql(x.str, nm)) seen = true;
                    }
                    if (!seen) try all.append(a, .{ .str = nm });
                }
                std.mem.sort(Value, all.items[start..], {}, S.less);
            }
            for (globals.items) |g| {
                var seen = false;
                for (all.items) |x| {
                    if (eql(x.str, g.str)) seen = true;
                }
                if (!seen) try all.append(a, g);
            }
            return value.wrapList(a, all.items);
        };
        return value.wrapList(a, out.items);
    } else if (which == .default) {
        if (argv.len != 5) return it.wrongArgs("info default procname arg varname");
        const c = it.findCommand(pattern.?);
        if (c == null or c.?.impl != .proc) return it.fail("\"{s}\" isn't a procedure", .{pattern.?});
        const want = try it.str(argv[3]);
        for (c.?.impl.proc.params) |prm| {
            if (!eql(prm.name, want)) continue;
            try it.setVar(try it.str(argv[4]), prm.default orelse Value.empty);
            return .{ .int = @intFromBool(prm.default != null) };
        }
        if (c.?.impl.proc.has_args and eql(want, "args")) {
            try it.setVar(try it.str(argv[4]), Value.empty);
            return .{ .int = 0 };
        }
        return it.fail("procedure \"{s}\" doesn't have an argument \"{s}\"", .{ pattern.?, want });
    } else if (which == .object) {
        if (comptime !features.on("oo")) return features.fail(it, "oo", "info object");
        return @import("oo.zig").infoObject(it, argv);
    } else if (which == .class) {
        if (comptime !features.on("oo")) return features.fail(it, "oo", "info class");
        return @import("oo.zig").infoClass(it, argv);
    } else if (which == .args or which == .body) {
        if (argv.len != 3) return it.fail("wrong # args: should be \"info {s} procname\"", .{sub});
        const c = it.findCommand(pattern.?);
        if (c == null or c.?.impl != .proc) return it.fail("\"{s}\" isn't a procedure", .{pattern.?});
        const p = c.?.impl.proc;
        if (which == .body) return p.body;
        var out: std.ArrayList(Value) = .empty;
        for (p.params) |prm| try out.append(a, .{ .str = prm.name });
        if (p.has_args) try out.append(a, .{ .str = "args" });
        return value.wrapList(a, out.items);
    } else if (which == .level) {
        if (argv.len > 3) return it.wrongArgs("info level ?number?");
        if (argv.len == 2) return .{ .int = it.frame.level };
        const n = try it.int86(argv[2]);
        const target: i64 = if (n <= 0) @as(i64, it.frame.level) + n else n;
        if (target <= 0 or target > it.frame.level) return it.fail("bad level \"{s}\"", .{pattern.?});
        var f = it.frame;
        while (f.level > target) f = f.parent.?;
        if (comptime features.on("oo")) if (try @import("oo.zig").levelWords(it, f)) |words| return value.newList(a, words);
        return value.newList(a, f.argv);
    } else if (which == .vars) {
        return infoVars(it, pattern);
    } else if (which == .locals) {
        if (it.frame == &it.global) return Value.empty;
        return namesList(it, it.frame, pattern, false);
    } else if (which == .globals) {
        // A pattern can name the global namespace: "::x" and ":::x" are "x".
        var pat = pattern;
        if (pat) |q| {
            if (std.mem.startsWith(u8, q, "::")) pat = std.mem.trimStart(u8, q[2..], ":");
        }
        return namesList(it, &it.global, pat, true);
    } else if (which == .complete) {
        if (argv.len != 3) return it.wrongArgs("info complete command");
        // A backslash and a newline at the end continue the command.
        const text = pattern.?;
        if (text.len >= 2 and text[text.len - 1] == '\n') {
            var k = text.len - 1;
            var slashes: usize = 0;
            while (k > 0 and text[k - 1] == '\\') : (k -= 1) slashes += 1;
            if (slashes % 2 == 1) return .{ .int = 0 };
        }
        var p: interp.Parser = .{ .a = a, .src = pattern.?, .tcl9 = it.tcl9() };
        if (p.parseScript(false)) |_| return .{ .int = 1 } else |e| {
            if (e == error.OutOfMemory) return error.OutOfMemory;
            return .{ .int = @intFromBool(std.mem.indexOf(u8, p.message, "missing") == null) };
        }
    } else if (which == .tclversion) {
        // The message names the variable with no `::`, as in Tcl.
        return (try it.getVarOpt("::tcl_version")) orelse it.fail("can't read \"tcl_version\": no such variable", .{});
    } else if (which == .patchlevel) {
        return (try it.getVarOpt("::tcl_patchLevel")) orelse it.fail("can't read \"tcl_patchLevel\": no such variable", .{});
    } else if (which == .script) {
        if (argv.len > 3) return it.wrongArgs("info script ?filename?");
        if (argv.len == 3) it.script_name = try a.dupe(u8, pattern.?);
        return .{ .str = it.script_name };
    } else if (which == .nameofexecutable) {
        // A safe interp of Tcl 9 hides it as `tcl:info:nameofexecutable`.
        if (it.file_guard and it.tcl9()) return it.fail("not allowed to invoke subcommand nameofexecutable of info", .{});
        return .{ .str = it.exe_name };
    }
    if (it.tcl9()) return it.failCode("TCL LOOKUP INDEX subcommand", "unknown or ambiguous subcommand \"{s}\": must be " ++ info_subs9, .{word});
    return it.failCode("TCL LOOKUP INDEX subcommand", "unknown or ambiguous subcommand \"{s}\": must be args, body, class, cmdcount, commands, complete, coroutine, default, errorstack, exists, frame, functions, globals, hostname, level, library, loaded, locals, nameofexecutable, object, patchlevel, procs, script, sharedlibextension, tclversion, or vars", .{word});
}

pub fn cmdPuts(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    var args = argv[1..];
    var newline = true;
    if (args.len > 0 and eql(try it.str(args[0]), "-nonewline")) {
        newline = false;
        args = args[1..];
    }
    var std_name: []const u8 = "stdout";
    if (args.len == 2) {
        const chan = try it.str(args[0]);
        if (!eql(chan, "stdout") and !eql(chan, "stderr")) {
            if (comptime @import("sys.zig").channels) {
                if (try @import("chan.zig").putsValue(it, chan, args[1], newline)) return Value.empty;
            }
            if (it.soft_chans) |sc| {
                if (try sc.puts(it, chan, try it.str(args[1]), newline)) return Value.empty;
            }
            return it.fail("can not find channel named \"{s}\"", .{chan});
        }
        if (eql(chan, "stderr")) std_name = "stderr";
        args = args[1..];
    }
    if (args.len != 1) return if (it.tcl9()) it.wrongArgs("puts ?-nonewline? ?channel? string") else it.wrongArgs("puts ?-nonewline? ?channelId? string");
    if (comptime @import("sys.zig").channels) {
        // A `ztcl` program that acts as `tclsh` has real standard channels.
        if (it.chans.table.count() > 0) {
            if (try @import("chan.zig").putsValue(it, std_name, args[0], newline)) return Value.empty;
        }
        // A standard channel that the script closed is gone (interp-15.1).
        const bit: u3 = if (eql(std_name, "stderr")) 4 else 2;
        if (it.chans.std_closed & bit != 0) return it.fail("can not find channel named \"{s}\"", .{std_name});
    }
    if (it.output) |out| {
        // One call for each `puts`, so a host that shows each call sees
        // the line and its newline together.
        const s = try it.str(args[0]);
        const text = if (newline) try std.mem.concat(it.alloc(), u8, &.{ s, "\n" }) else s;
        if (eql(std_name, "stderr")) if (out.err) |f| {
            f(out.err_ctx, text);
            return Value.empty;
        };
        out.write(out.ctx, text);
    }
    return Value.empty;
}

fn cmdNoise3(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 4) return it.wrongArgs("noise3 x y z");
    var c: [3]f64 = undefined;
    for (argv[1..], 0..) |v, i| {
        c[i] = try it.real(v);
    }
    return .{ .double = noise.noise3Seed(it.noise_seed, c[0], c[1], c[2]) };
}

/// Keys of `::tcl::pkgconfig`, as in Tcl (tclPkgConfig.c, `Tcl_RegisterConfig`):
/// the names of the build, with the value of each. Paths of an install
/// are empty here: ztcl is one program with no install folder.
const pkgconfig_keys = [_][2][]const u8{
    .{ "64bit", "1" },             .{ "bindir,install", "" },    .{ "bindir,runtime", "" },
    .{ "compile_debug", "0" },     .{ "compile_stats", "0" },    .{ "debug", "0" },
    .{ "docdir,install", "" },     .{ "docdir,runtime", "" },    .{ "includedir,install", "" },
    .{ "includedir,runtime", "" }, .{ "libdir,install", "" },    .{ "libdir,runtime", "" },
    .{ "mem_debug", "0" },         .{ "optimized", "1" },        .{ "profiled", "0" },
    .{ "scriptdir,install", "" },  .{ "scriptdir,runtime", "" }, .{ "threaded", "1" },
};

/// `::tcl::pkgconfig list|get key`. Follows `Tcl_PkgConfigObjCmd` of
/// tclPkgConfig.c in Tcl 8.6.16. The subcommand takes a unique prefix, as
/// `Tcl_GetIndexFromObj` does. More than one argument gives the general
/// message first, as in Tcl; then each subcommand checks its own count.
fn cmdPkgconfig(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 2 or argv.len > 3) return it.wrongArgs("::tcl::pkgconfig subcommand ?arg?");
    const sub = try it.str(argv[1]);
    const names = [_][]const u8{ "get", "list" };
    var hit: ?usize = null;
    var count: usize = 0;
    for (names, 0..) |n, i| {
        if (std.mem.eql(u8, n, sub)) {
            hit = i;
            count = 1;
            break;
        }
        if (sub.len > 0 and std.mem.startsWith(u8, n, sub)) {
            hit = i;
            count += 1;
        }
    }
    if (count != 1) return it.fail("{s} subcommand \"{s}\": must be get or list", .{ if (count > 1) "ambiguous" else "bad", sub });
    if (hit.? == 1) {
        if (argv.len != 2) return it.wrongArgs("::tcl::pkgconfig list");
        var out: std.ArrayList(Value) = .empty;
        for (pkgconfig_keys) |kv| try out.append(it.alloc(), .{ .str = kv[0] });
        return value.wrapList(it.alloc(), out.items);
    }
    if (argv.len != 3) return it.wrongArgs("::tcl::pkgconfig get key");
    const key = try it.str(argv[2]);
    for (pkgconfig_keys) |kv| if (std.mem.eql(u8, kv[0], key)) return .{ .str = kv[1] };
    return it.failWords(&.{ "TCL", "LOOKUP", "CONFIG", key }, "key not known", .{});
}

/// The count of `info cmdcount`.
pub fn cmdCount(it: *Interp) i64 {
    return @bitCast((it.cmd_base -| (it.compute_limit + it.lim_hold)) +% it.info_extra);
}

/// The names of the math functions, as `info functions ?pattern?` gives
/// them. The C slot `Tcl_ListMathFuncs` calls it too.
pub fn mathFuncs(it: *Interp, pattern: ?[]const u8) Error!Value {
    const a = it.alloc();
    var out: std.ArrayList(Value) = .empty;
    try chargeEntries(it, it.commands.count());
    var iter = it.commands.keyIterator();
    while (iter.next()) |k| {
        if (!std.mem.startsWith(u8, k.*, "tcl::mathfunc::")) continue;
        const name = k.*["tcl::mathfunc::".len..];
        if (pattern) |p| if (!try globSteps(it, p, name, false)) continue;
        try out.append(a, .{ .str = name });
    }
    std.mem.sort(Value, out.items, {}, struct {
        fn less(_: void, x: Value, y: Value) bool {
            return std.mem.order(u8, x.str, y.str) == .lt;
        }
    }.less);
    return value.wrapList(a, out.items);
}
