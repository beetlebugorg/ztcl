//! The errors of an interpreter: the messages of a failed command, the usage messages, the error info and the error line, and the result of an unexpected code.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const I = @import("interp.zig");
const Interp = I.Interp;
const std = @import("std");
const Allocator = std.mem.Allocator;
const value = @import("../value.zig");
const trace = @import("../trace.zig");
const Value = I.Value;
const Error = I.Error;
const Cmd = I.Cmd;
const Script = I.Script;
const Parser = I.Parser;
const host_margin: usize = 128;
const textPieces = I.textPieces;
const ReadFail = Interp.ReadFail;
const evalBody = Interp.evalBody;
const start = Interp.start;
const list = Interp.list;
const eval = Interp.eval;
const call = Interp.call;
const level = Interp.level;
const lookup = Interp.lookup;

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
pub noinline fn failJoin(it: *Interp, code: []const u8, pieces: []const []const u8, vals: []const []const u8) Error {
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
    const overflow = "integer value too large to represent";
    if (v != .double and @import("../bigint.zig").isIntegerText(try it.str(v)))
        return it.failCode("ARITH IOVERFLOW {" ++ overflow ++ "}", overflow, .{});
    const code = if (v == .double) "TCL VALUE INTEGER" else "TCL VALUE NUMBER";
    return it.failCode(code, "expected integer but got {s}", .{try gotTextNumber(it, v)});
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

/// The error of a read of the variable `name`, with the `-errorcode`
/// of Tcl. Tcl gives `TCL READ VARNAME` for a variable that it found,
/// and a local variable of a proc is always found. A lookup that
/// finds no variable gives `TCL LOOKUP VARNAME NAME`, with no NAME
/// for a local name of a proc. The names `errorCode` and `errorInfo`,
/// plain or with a leading `::`, are always found (Tcl 8.6 and 9.1).
pub fn readFail(it: *Interp, kind: ReadFail, name: []const u8, comptime fmt: []const u8, args: anytype) Error {
    const a = it.alloc();
    const local = it.frame != &it.global and it.frame.ns == null and std.mem.indexOf(u8, name, "::") == null;
    const bare = if (std.mem.startsWith(u8, name, "::")) name[2..] else name;
    const special = kind == .lookup and (std.mem.eql(u8, bare, "errorCode") or std.mem.eql(u8, bare, "errorInfo"));
    it.result = .{ .str = try std.fmt.allocPrint(a, fmt, args) };
    const read = kind == .read or (kind == .lookup and (local or special));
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
    return gotTextCut(it, v, null);
}

fn gotTextCut(it: *Interp, v: Value, cut: ?usize) Allocator.Error![]const u8 {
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
    var s = try it.str(v);
    if (cut) |max| if (s.len > max) {
        var n = max;
        while (n > 0 and (s[n] & 0xC0) == 0x80) n -= 1;
        s = s[0..n];
    };
    return std.fmt.allocPrint(it.alloc(), "\"{s}\"", .{s});
}

/// The value in quotes for a message of a number parser. Tcl shows at
/// most 50 bytes of it, and stops at a character boundary: `format %d`
/// of 60 a shows 50, of 60 é shows 25, of 60 中 shows 16. The messages of
/// the C-int reader (`cInt`) do not cut, and use `gotText`.
pub fn gotTextNumber(it: *Interp, v: Value) Allocator.Error![]const u8 {
    return gotTextCut(it, v, 50);
}

pub fn wrongArgs(it: *Interp, comptime usage: []const u8) Error {
    // Tcl 9.1 names the argument `channel`, Tcl 8.6 `channelId`.
    if (comptime std.mem.indexOf(u8, usage, "channelId") != null) {
        if (it.tcl9()) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"" ++ comptime channelWord(usage) ++ "\"", .{});
    }
    return it.failCode("TCL WRONGARGS", "wrong # args: should be \"" ++ usage ++ "\"", .{});
}

pub fn channelWord(comptime usage: []const u8) []const u8 {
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

pub fn unexpected(it: *Interp, comptime fmt: []const u8, args: anytype) Error {
    const err = it.fail(fmt, args);
    if (it.err.exc_cmd) |c| {
        it.err.exc_cmd = null;
        it.err.proc_line = c.line;
        it.err.log_cmd = c;
        it.addErrorInfo(@constCast(c)) catch {};
    }
    return err;
}

/// The script of a text with a syntax error, as Tcl compiles it: the
/// commands before the error run, then a command fails with the
/// message of the parser. That command has the text from the start
/// of the bad command to the delimiter of the error, so the trace
/// shows it with the line of an evaluation, such as `("eval" body
/// line 2)`.
pub fn syntaxScript(it: *Interp, p: *Parser) Error!*Script {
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

pub fn syntaxError(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    return it.fail("{s}", .{try it.str(argv[1])});
}

/// The error of the memory limit in place of an allocation error
/// after a refused request. An allocation error with no failed request
/// is the error of a value that is too large, and `catch` catches it
/// (#2616). Each other error stays.
pub inline fn limitError(it: *Interp, e: Error) Error {
    if (e != error.OutOfMemory) return e;
    return allocError(it);
}

noinline fn allocError(it: *Interp) Error {
    if (it.counter.refused) return it.memError();
    if (it.counter.failed) return error.OutOfMemory;
    const long = value.Series.too_long;
    value.Series.too_long = false;
    it.result = .{ .str = if (long) "max length of a Tcl list exceeded" else "not enough memory" };
    it.err.code = .{ .str = "TCL MEMORY" };
    return error.TclError;
}

/// True when the command `cmd` at `pc` runs in a body that the level
/// stack does not show (`inBody`), so the command adds
/// no frame and the body adds its own context line. The bytecode keeps
/// such a body in the level of its command: the range of the body names
/// its command in `loop`, and that command is not `cmd` for a command
/// in the body. It holds for the body of a loop, the body of `if`, and
/// the condition of `while` and `for`.
pub fn inBodyRange(code: *const @import("../vm.zig").Code, pc: u32, cmd: *Cmd) bool {
    for (code.ranges) |r| {
        if (r.cmd() != null) continue;
        if (pc < r.start or pc >= r.end) continue;
        if (r.info().loop) |owner| if (owner != cmd) return true;
    }
    return false;
}

/// Writes the trace of the error `err` at `pc`: a frame for each command that
/// holds `pc`, and the context line of each body, from the inside out.
pub fn noteRanges(it: *Interp, code: *const @import("../vm.zig").Code, pc: u32, err: Error) void {
    const cmds = @import("../cmds.zig");
    for (code.ranges) |r| {
        if (pc < r.start or pc >= r.end) continue;
        if (r.cmd()) |cmd| {
            it.err.in_loop_body = inBodyRange(code, pc, cmd);
            _ = it.noteLine(cmd, err) catch {};
            it.err.in_loop_body = false;
        } else if (r.info().loop) |lc| {
            const last = lc.words.len - 1;
            // The result is `err`.
            switch (r.info().ctx) {
                .none => {},
                .foreach => cmds.bodyContext(it, err, lc, last, true, "(\"foreach\" body line {d})") catch {},
                .lmap => cmds.bodyContext(it, err, lc, last, true, "(\"lmap\" body line {d})") catch {},
                .dict_for => cmds.bodyContext(it, err, lc, last, true, "(\"dict for\" body line {d})") catch {},
                .while_body => cmds.bodyContext(it, err, lc, 2, false, "(\"while\" body line {d})") catch {},
                .for_body => cmds.bodyContext(it, err, lc, 4, false, "(\"for\" body line {d})") catch {},
                .for_start => cmds.bodyContext(it, err, lc, 1, false, "(\"for\" initial command)") catch {},
                .for_next => cmds.bodyContext(it, err, lc, 3, false, "(\"for\" loop-end command)") catch {},
                .if_body => cmds.ifBodyContext(it, lc, r.info().word),
                // A condition adds no context line: it is a body only for
                // the frame of a command in it (`inBodyRange`).
                .cond => {},
            }
        }
    }
}

/// True when the command that runs now is in a body of a command: a proc,
/// `eval`, `namespace eval`, or a loop body. Tcl logs a frame for a command
/// at the top level of a file or of a command substitution whose argument
/// failed, and no frame for a command in a body: the body adds its own
/// context line, such as `(procedure "p" line 1)`. The levels of a command
/// substitution are not a body, so a command there logs.
fn inBody(it: *const Interp) bool {
    // A body that the bytecode keeps in the level of the loop (`while`,
    // `for`, `foreach`, `if`) has no level of its own: `vm.zig` marks the
    // range of the command that failed there.
    if (it.err.in_loop_body) return true;
    var lv = it.levels;
    while (lv) |l| : (lv = l.next) {
        switch (l.kind) {
            .proc, .lambda, .method, .words => return true,
            .script => {
                const s = l.script orelse return true;
                switch (s.origin) {
                    // The top level of a file: a command there logs, also
                    // when a wrapper of the shell runs the file.
                    .file => return false,
                    // A command substitution: not a body. A command of it
                    // logs, unless an enclosing command of the same level
                    // holds it (`in_loop_body`).
                    .part => {},
                    // An expression of `expr` or of a condition: a body.
                    .expr => return true,
                    .slot, .plain => return true,
                }
            },
        }
    }
    return false;
}

pub fn noteLine(it: *Interp, c: *Cmd, raw: Error) Error {
    const e = it.limitError(raw);
    if (e != error.TclError) {
        if (e == error.TclBreak or e == error.TclContinue or e == error.TclReturn or e == error.TclCustom) it.err.exc_cmd = c;
        return e;
    }
    if (it.err.line == 0) it.err.line = c.line;
    if (it.err.active and it.err.info.items.len == it.err.logged_len and inBody(it)) {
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
    // The memory limit leaves no trace, as there is no room for one. The
    // compute limit leaves one: each entry is one call that paid a unit.
    if (!it.overLimit()) it.addErrorInfo(c) catch {};
    return e;
}

/// The line in the script of `c` of the last command of the unwind.
/// A command in a literal body word of `c` has its line in that body. A
/// command in a literal expression has the line of the place of its text
/// in that word: its own `line` is the one of the first token there.
pub fn outerLine(it: *Interp, c: *const Cmd) u32 {
    const inner = it.err.log_cmd orelse return c.line;
    const at = @intFromPtr(inner);
    for (c.caches(), 0..) |slot, k| {
        if (k >= c.words.len) continue;
        if (slot.getExpr() != null) {
            const w = c.words[k];
            if (w.kind != .lit or w.kind.lit != .str) continue;
            const text = w.kind.lit.str;
            const at_word = @intFromPtr(inner.text.ptr) -% @intFromPtr(text.ptr);
            if (at_word >= text.len) continue;
            const before: u32 = @intCast(std.mem.count(u8, text[0..at_word], "\n"));
            return w.line + before + (it.err.proc_line -| inner.line);
        }
        const sc = slot.getScript() orelse continue;
        if (sc.cmds.len == 0) continue;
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
    if (!it.err.active) {
        if (!it.err.keep_stack) it.err.stack = .empty;
        if (!it.err.keep_opts) it.err.opts = &.{};
    }
    it.err.keep_stack = false;
    it.err.keep_opts = false;
    // A trace of its own counts as the log of this command.
    const own = it.err.skip_info and it.err.own_info;
    it.err.own_info = false;
    if (own) it.err.stack_skip = true;
    if (!own and it.err.stack.items.len == 0) try it.err.stack.appendSlice(a, &.{ .{ .str = "INNER" }, .{ .str = text } });
    if (it.err.skip_info) {
        it.err.skip_info = false;
        return;
    }
    if (!it.err.active) {
        // After the compute limit, the script of a probe has no unit left.
        if (@import("../probe.zig").enabled and it.compute_limit != 0 and it.traces.probes != null) @import("../probe.zig").fireError(it, text);
        it.err.active = true;
        it.err.info = .empty;
        // The trace keeps the text of the message, so a child with a memory
        // limit makes only a text that fits.
        @import("../interplimit.zig").textCheck(it, it.result) catch {
            it.err.active = true;
        };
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

/// Adds a step to `-errorstack` for a frame that the error leaves: "CALL"
/// and the words of a proc, or "UP" and a count of levels.
pub fn addStep(it: *Interp, kind: []const u8, v: Value) Allocator.Error!void {
    if (!it.err.active) return;
    if (it.err.stack_skip) {
        it.err.stack_skip = false;
        return;
    }
    try it.err.stack.appendSlice(it.alloc(), &.{ .{ .str = kind }, v });
}

/// Keeps the options that the command of a new error gave.
pub fn giveOpts(it: *Interp, opts: []const Value) void {
    it.err.opts = opts;
    it.err.keep_opts = true;
}

/// `giveOpts` for an error that a command raises again, such as `try` or
/// the error of a child: Tcl gives the whole options dict to it, so the
/// keys of the dict come before -code and -level. The catch fills in
/// their values.
pub fn giveAgain(it: *Interp, opts: []const Value, during: bool) Allocator.Error!void {
    const a = it.alloc();
    var out: std.ArrayList(Value) = .empty;
    try out.appendSlice(a, opts);
    const keys = [_][]const u8{ "-errorstack", "-errorcode", "-errorinfo", "-errorline", "-during" };
    for (keys[0..if (during) 5 else 4]) |key| {
        var k: usize = 0;
        while (k < opts.len) : (k += 2) {
            if (std.mem.eql(u8, it.str(opts[k]) catch "", key)) break;
        }
        if (k >= opts.len) try out.appendSlice(a, &.{ .{ .str = key }, Value.empty });
    }
    it.giveOpts(out.items);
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
    it.err.stack_skip = false;
    it.err.own_info = false;
    it.err.keep_stack = false;
    it.err.keep_opts = false;
    it.last_info = info;
    const code = it.err.code;
    try it.storeGlobal("errorInfo", info);
    it.err.skip_info = false;
    try it.storeGlobal("errorCode", code);
    it.err.code = code;
}
