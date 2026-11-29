//! `info frame` (TIP 280): the levels of the running code, and the
//! dict of each level.
//!
//! A level is a proc body or a script that a command runs: the levels
//! of Tcl, where each run of bytecode, each `Tcl_EvalEx`, and each eval
//! of a list is one level. `Interp.levels` is a list of the levels from
//! the newest. A proc call links the level in its frame (`Frame.lv`).
//! `Interp.evalScriptAs` links a local level for a script, and
//! `Interp.evalWordsAt` one for a list. Only these places, the file
//! level of the runner, and a coroutine switch change the list, so the
//! bytecode and the machine code have no cost for it. A level knows
//! only the command that started it (`site`). The command of a level is
//! the site of the level above it, and the command of the newest level
//! is the command `info frame` itself.
//!
//! `enter` follows the rules of the compiler of Tcl. In Tcl the commands
//! of a file run one by one (`Tcl_EvalEx`): a command substitution there
//! has its own level, which hides the level of the file while the words
//! of the command get their values. Other code is bytecode, where the
//! compiler puts the bodies of `if`, `while`, `for`, `switch`, `try`,
//! and a command substitution into the code of the level. `catch` with
//! a variable, `foreach`, `lmap`, and the `dict` loops go into the code
//! only in a proc. Each other script is a level. ztcl runs a script on
//! its first run with no bytecode, so `enter` gives such a body no level
//! when Tcl compiles it into its level.
//!
//! The place of a level is found only when `info frame` asks:
//!
//! - A file level: the file, from line 1.
//! - A proc level: the file and the line of the body, which `procOrigin`
//!   keeps when the body is a literal word of a file level. Each other
//!   proc has the type `proc` and lines from 1 in the body.
//! - A script of a literal word of a command (`Script.owner`): the line
//!   of that word in the level below that has the command.
//! - A script that is a part of a literal word of its command, such as
//!   an arm of the list of `switch` or a word of `{*}` of a braced word
//!   (`Level.within`): the line of that part of the word.
//! - Another script: the place of a literal word of a command of a file
//!   level with the same text, as `TclArgumentGet` finds a literal
//!   object of such a command in Tcl. Else the type `eval`, from line 1.
//!
//! The line of a command in a level is the line of the command in the
//! parsed form of the root script of the level: `lineIn` reads the
//! tree, through the scripts of the literal words, the expressions, and
//! the command substitutions, and adds the line of each word on the way.
//! A command that the tree does not reach, such as a command of an arm
//! of a `switch` that the compiler puts into the code, gets the line of
//! its text in the text of the root script.
//!
//! A coroutine has its own list. While it runs, the list of its resumer
//! is in `Coro.saved`, and `collect` goes on there, through each
//! resumer, as Tcl joins the lists in `info frame`.
//!
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("interp.zig");
const value = @import("value.zig");
const expr = @import("expr.zig");
const fsroot = @import("fsroot.zig");
const oo = @import("oo.zig");
const ns = @import("ns.zig");
const Value = value.Value;
const Interp = interp.Interp;
const Cmd = interp.Cmd;
const Script = interp.Script;
const Level = interp.Level;
const Frame = interp.Frame;
const Proc = interp.Proc;
const Error = interp.Error;

/// Fills the level `lv` of the script `s` and makes it the newest
/// level. Gives false, with no level, for a script that Tcl compiles
/// into the code of the level that runs it. `lv` can be undefined: it
/// gets each field only for a new level.
pub fn enter(it: *Interp, lv: *Level, s: *Script) bool {
    const top = it.levels;
    const frame = it.next_frame;
    it.next_frame = null;
    var new: Level = .{ .kind = .script, .script = s, .next = top };
    switch (s.origin) {
        .plain, .file => {
            new.site = it.next_site;
            it.next_site = null;
            new.within = it.next_within;
            it.next_within = "";
            if (new.within.len != 0) if (new.site) |o| if (!directCmd(top, o) and inlined(top, o)) return false;
            if (s.origin == .file) {
                new.direct = true;
                new.file = it.script_name;
            }
        },
        .slot => {
            const o = s.owner.?;
            if (!directCmd(top, o) and inlined(top, o)) return false;
            new.site = o;
        },
        .part => {
            const o = s.owner.?;
            if (!directCmd(top, o)) return false;
            new.kind = .replace;
            new.direct = true;
            new.site = o;
        },
        .expr => if (top == null or !top.?.direct) return false,
    }
    new.frame = frame orelse codeFrame(it, top);
    lv.* = new;
    it.levels = lv;
    return true;
}

/// Makes the list level `lv` the newest level.
pub fn enterWords(it: *Interp, lv: *Level) void {
    lv.frame = codeFrame(it, it.levels);
    lv.next = it.levels;
    it.levels = lv;
}

/// The frame of the code of a new level: the frame of the level below.
fn codeFrame(it: *Interp, top: ?*Level) *Frame {
    return if (top) |t| frameOf(t) else &it.global;
}

fn frameOf(lv: *const Level) *Frame {
    if (lv.frame) |f| return f;
    return @constCast(@as(*const Frame, @fieldParentPtr("lv", lv)));
}

fn inCmds(s: *const Script, c: *const Cmd) bool {
    const lo = @intFromPtr(s.cmds.ptr);
    const at = @intFromPtr(c);
    return at >= lo and at < lo + s.cmds.len * @sizeOf(Cmd);
}

/// True when `c` is a command of the direct level `top`.
fn directCmd(top: ?*Level, c: *const Cmd) bool {
    const t = top orelse return false;
    if (!t.direct) return false;
    return inCmds(t.script orelse return false, c);
}

fn isProcLevel(lv: ?*const Level) bool {
    const l = lv orelse return false;
    return l.kind == .proc or l.kind == .lambda or l.kind == .method;
}

fn litStr(w: *const interp.Word) ?[]const u8 {
    if (w.kind != .lit or w.kind.lit != .str) return null;
    return w.kind.lit.str;
}

fn cmdName(c: *const Cmd) ?[]const u8 {
    if (c.words.len == 0) return null;
    const name = litStr(&c.words[0]) orelse return null;
    return if (std.mem.startsWith(u8, name, "::")) name[2..] else name;
}

/// True when the compiler of Tcl puts the literal body words of `o`
/// into the code of the level `top`.
fn inlined(top: ?*Level, o: *const Cmd) bool {
    const name = cmdName(o) orelse return false;
    const eql = std.mem.eql;
    if (eql(u8, name, "if") or eql(u8, name, "while") or eql(u8, name, "for") or eql(u8, name, "switch") or eql(u8, name, "try")) return true;
    if (eql(u8, name, "catch")) return o.words.len < 3 or isProcLevel(top);
    if (eql(u8, name, "foreach") or eql(u8, name, "lmap")) return isProcLevel(top);
    if (eql(u8, name, "dict") and o.words.len > 1) {
        const sub = litStr(&o.words[1]) orelse return false;
        if (eql(u8, sub, "for") or eql(u8, sub, "map") or eql(u8, sub, "update") or eql(u8, sub, "with")) return isProcLevel(top);
    }
    return false;
}

const Type = enum { source, proc, eval };

/// The place of the root script of a level: line 1 of the root is line
/// `base` of the file, or of the proc body, or of the script.
const Loc = struct { kind: Type, file: []const u8 = "", base: i64 = 1 };

const Entry = struct {
    lv: *Level,
    /// The command that runs in the level.
    cmd: ?*const Cmd,
    /// A level below a command substitution of a direct level.
    hidden: bool,
    loc: ?Loc = null,
};

/// The levels from the newest, through the resumers of the coroutines,
/// in `out`, up to its length. Gives the count of the levels. `c` is the
/// command of the newest level.
fn collect(it: *Interp, c: ?*const Cmd, out: []Entry) usize {
    var n: usize = 0;
    var pending = c;
    var cur = it.levels;
    var co = it.coro;
    var hide = false;
    while (true) {
        while (cur) |lv| : (cur = lv.next) {
            if (n < out.len) out[n] = .{ .lv = lv, .cmd = pending, .hidden = hide };
            n += 1;
            hide = lv.kind == .replace;
            pending = lv.site;
        }
        const k = co orelse break;
        // The command of the resumer is the one that resumed it.
        if (k.site) |s| pending = s;
        cur = k.saved.levels;
        co = k.prev;
        hide = false;
    }
    return n;
}

/// The root script of a level, where its commands are.
fn rootOf(lv: *const Level) ?*const Script {
    if (lv.script) |s| return s;
    return (lv.proc orelse return null).script;
}

/// The line of the command `x` in the root script `s`, or null. A
/// command that the tree does not reach, such as a command of an arm
/// of an inline `switch`, has the line of its text in the text of `s`.
fn lineOf(s: *const Script, x: *const Cmd) ?i64 {
    if (lineIn(s, x, 0)) |l| return l;
    const lo = @intFromPtr(s.text.ptr);
    const at = @intFromPtr(x.text.ptr);
    if (x.text.len == 0 or at < lo or at + x.text.len > lo + s.text.len) return null;
    return 1 + @as(i64, @intCast(std.mem.count(u8, s.text[0 .. at - lo], "\n")));
}

/// The line of the command `x` in the tree of the script `s`, or null.
fn lineIn(s: *const Script, x: *const Cmd, depth: u32) ?i64 {
    if (inCmds(s, x)) return x.line;
    if (depth > 64) return null;
    for (s.cmds) |*c| {
        for (c.words, 0..) |*w, k| {
            const slot = c.cache[k];
            if (slot.script) |inner| if (lineIn(inner, x, depth + 1)) |l| return @as(i64, w.line) - 1 + l;
            if (slot.expr) |n| if (lineInNode(n, x, depth + 1)) |l| return @as(i64, w.line) - 1 + l;
            switch (w.kind) {
                .lit => {},
                .single => |p| if (lineInPart(p, x, depth)) |l| return l,
                .multi => |ps| for (ps) |p| if (lineInPart(p, x, depth)) |l| return l,
            }
        }
    }
    return null;
}

fn lineInPart(p: interp.Part, x: *const Cmd, depth: u32) ?i64 {
    return switch (p) {
        .script => |sc| lineIn(sc, x, depth + 1),
        else => null,
    };
}

fn lineInNode(n: *const expr.Node, x: *const Cmd, depth: u32) ?i64 {
    if (depth > 64) return null;
    switch (n.*) {
        .constant, .variable => return null,
        .script => |sc| return lineIn(sc, x, depth + 1),
        .parts => |ps| {
            for (ps) |p| if (lineInPart(p, x, depth)) |l| return l;
            return null;
        },
        .unary => |u| return lineInNode(u.a, x, depth + 1),
        .binary => |b| return lineInNode(b.a, x, depth + 1) orelse lineInNode(b.b, x, depth + 1),
        .ternary => |t| {
            for (t) |e| if (lineInNode(e, x, depth + 1)) |l| return l;
            return null;
        },
        .func => |f| {
            for (f.args) |e| if (lineInNode(e, x, depth + 1)) |l| return l;
            return null;
        },
        .call => |f| {
            for (f.args) |e| if (lineInNode(e, x, depth + 1)) |l| return l;
            return null;
        },
    }
}

fn locate(es: []Entry, i: usize) Loc {
    if (es[i].loc) |l| return l;
    const l = locateNew(es, i);
    es[i].loc = l;
    return l;
}

fn locateNew(es: []Entry, i: usize) Loc {
    const lv = es[i].lv;
    switch (lv.kind) {
        .proc, .lambda, .method => {
            const p = lv.proc.?;
            if (p.line != 0) return .{ .kind = .source, .file = p.file, .base = p.line };
            return .{ .kind = .proc };
        },
        .words => return .{ .kind = .eval },
        .script, .replace => {},
    }
    const s = lv.script.?;
    if (s.origin == .file) return .{ .kind = .source, .file = lv.file };
    if (s.owner) |o| if (s.origin == .slot or s.origin == .part) {
        // `uplevel` finds the place of its script only as a literal of
        // a command of a file level, as Tcl does with no debug flag.
        const up = if (cmdName(o)) |n| std.mem.eql(u8, n, "uplevel") else false;
        if (!up or s.origin == .part) {
            if (wordPlace(es, i, o, if (s.origin == .slot) s.word else null)) |l| return l;
        }
    };
    // A part of a literal word of the command of the level.
    if (lv.within.len != 0) if (lv.site) |o| {
        const at = @intFromPtr(lv.within.ptr);
        for (o.words, 0..) |*w, k| {
            const t = litStr(w) orelse continue;
            const lo = @intFromPtr(t.ptr);
            if (at < lo or at + lv.within.len > lo + t.len) continue;
            const extra: i64 = @intCast(std.mem.count(u8, t[0 .. at - lo], "\n"));
            if (wordPlace(es, i, o, @intCast(k))) |l| return .{ .kind = l.kind, .file = l.file, .base = l.base + extra };
        }
    };
    // A literal word of a command of a file level with the same text.
    for (es[i + 1 ..], i + 1..) |e, j| {
        const x = e.cmd orelse continue;
        if (!e.lv.direct or e.hidden) continue;
        const root = e.lv.script orelse continue;
        if (!inCmds(root, x)) continue;
        for (x.words[1..]) |*w| {
            const text = litStr(w) orelse continue;
            if (!std.mem.eql(u8, text, s.text)) continue;
            const l = locate(es, j);
            return .{ .kind = l.kind, .file = l.file, .base = l.base - 1 + w.line };
        }
    }
    return .{ .kind = .eval };
}

/// The place of the script of word `word` of `o` (or of a command
/// substitution of `o`, for a null `word`), from the level below `i`
/// that has `o`.
fn wordPlace(es: []Entry, i: usize, o: *const Cmd, word: ?u16) ?Loc {
    for (es[i + 1 ..], i + 1..) |e, j| {
        const root = rootOf(e.lv) orelse continue;
        const ol = lineOf(root, o) orelse continue;
        const l = locate(es, j);
        const first: i64 = if (word) |k| o.words[k].line else 1;
        return .{ .kind = l.kind, .file = l.file, .base = l.base - 1 + ol - o.line + first };
    }
    return null;
}

/// The full name of the command of the proc `p`, or null. An import of
/// the proc into another namespace has the same proc, so the name in
/// the namespace of the proc comes first.
fn procName(it: *Interp, p: *const Proc) ?[]const u8 {
    var other: ?[]const u8 = null;
    var e = it.commands.iterator();
    while (e.next()) |x| {
        switch (x.value_ptr.*.impl) {
            .proc => |q| if (q == p) {
                const name = x.key_ptr.*;
                if (std.mem.eql(u8, ns.qualifiers(name), p.ns)) return name;
                other = name;
            },
            .native => {},
        }
    }
    return other;
}

/// The dict of the level `i`.
fn describe(it: *Interp, es: []Entry, i: usize) Error!Value {
    const a = it.alloc();
    const lv = es[i].lv;
    const l = locate(es, i);
    var out: std.ArrayList(Value) = .empty;
    const cmd = es[i].cmd;
    var line = l.base;
    if (lv.kind == .words) {
        try out.appendSlice(a, &.{ .{ .str = "type" }, .{ .str = "eval" }, .{ .str = "line" }, .{ .int = 1 }, .{ .str = "cmd" }, try value.newList(a, lv.words) });
    } else if (cmd) |x| {
        const at = if (rootOf(lv)) |root| lineOf(root, x) orelse x.line else x.line;
        line = l.base - 1 + at;
    }
    if (lv.kind != .words) {
        try out.appendSlice(a, &.{ .{ .str = "type" }, .{ .str = @tagName(l.kind) }, .{ .str = "line" }, .{ .int = line } });
        if (l.kind == .source) try out.appendSlice(a, &.{ .{ .str = "file" }, .{ .str = try shownPath(it, l.file) } });
        try out.appendSlice(a, &.{ .{ .str = "cmd" }, .{ .str = if (cmd) |x| x.text else "" } });
    }
    const f = frameOf(lv);
    if (f != &it.global and f.ns == null) {
        if (f.lv.proc) |p| switch (f.lv.kind) {
            .proc => if (procName(it, p)) |name| {
                try out.appendSlice(a, &.{ .{ .str = "proc" }, .{ .str = try std.fmt.allocPrint(a, "::{s}", .{name}) } });
            },
            .lambda => if (f.argv.len > 1) try out.appendSlice(a, &.{ .{ .str = "lambda" }, f.argv[1] }),
            .method => if (f.lv.method) |m| try oo.frameInfo(it, m, &out),
            .script, .replace, .words => {},
        };
    }
    // The level of the frame, when the frame is in the chain of the
    // current frame.
    var g: ?*Frame = it.frame;
    while (g) |x| : (g = x.parent) {
        if (x != f) continue;
        try out.appendSlice(a, &.{ .{ .str = "level" }, .{ .int = @as(i64, it.frame.level) - @as(i64, f.level) } });
        break;
    }
    return value.wrapList(a, out.items);
}

/// The path of a file level as `file normalize` gives it.
fn shownPath(it: *Interp, path: []const u8) Error![]const u8 {
    if (path.len == 0) return path;
    const rel = (fsroot.normal(it, path) catch |e| {
        if (e == error.OutOfMemory) return e;
        return path;
    }) orelse return path;
    return fsroot.shown(it, rel);
}

/// `info frame ?number?`. `c` is the command of `info`.
pub fn infoFrame(it: *Interp, argv: []const Value, c: ?*const Cmd) Error!Value {
    if (argv.len > 3) return it.wrongArgs("info frame ?number?");
    const a = it.alloc();
    const es = try a.alloc(Entry, collect(it, c, &.{}));
    _ = collect(it, c, es);
    var vis: std.ArrayList(usize) = .empty;
    for (es, 0..) |e, k| if (!e.hidden) try vis.append(a, k);
    const top: i64 = @intCast(vis.items.len);
    if (argv.len == 2) return .{ .int = @max(top, 1) };
    const n = try it.int(argv[2]);
    // With no level, as for a command that a host calls, level 1 is
    // code with no source, as in Tcl.
    if (top == 0 and (n == 0 or n == 1)) return value.newList(a, &.{ .{ .str = "type" }, .{ .str = "precompiled" } });
    if (n > top or n <= -top) return it.failCode(try std.fmt.allocPrint(a, "TCL LOOKUP LEVEL {s}", .{try it.str(argv[2])}), "bad level \"{s}\"", .{try it.str(argv[2])});
    const k: usize = @intCast(if (n > 0) top - n else -n);
    return describe(it, es, vis.items[k]);
}

/// Keeps the file and the line of the body of `p` from the command `c`
/// of `proc`, when the body is a literal word of a file.
pub fn procOrigin(it: *Interp, p: *Proc, c: *const Cmd) Error!void {
    if (c.words.len != 4 or c.has_expand or c.words[3].kind != .lit) return;
    try keepOrigin(it, p, c, 3, 0);
}

/// `procOrigin` for the lambda of `apply`: the body is the second item
/// of the literal word 1.
pub fn lambdaOrigin(it: *Interp, p: *Proc, c: *const Cmd) Error!void {
    if (p.line != 0 or c.words.len < 2 or c.has_expand) return;
    const word = litStr(&c.words[1]) orelse return;
    const body = it.str(p.body) catch return;
    const lo = @intFromPtr(word.ptr);
    const at = @intFromPtr(body.ptr);
    if (at < lo or at + body.len > lo + word.len) return;
    const before = word[0 .. at - lo];
    try keepOrigin(it, p, c, 1, @intCast(std.mem.count(u8, before, "\n")));
}

fn keepOrigin(it: *Interp, p: *Proc, c: *const Cmd, word: usize, extra: i64) Error!void {
    // The place of the newest level needs only the levels below it that
    // have its script, so a deep stack is cut.
    var buf: [64]Entry = undefined;
    const n = @min(collect(it, c, &buf), buf.len);
    if (n == 0) return;
    const l = locate(buf[0..n], 0);
    if (l.kind != .source) return;
    const root = rootOf(buf[0].lv) orelse return;
    const cl = lineOf(root, c) orelse return;
    const line = l.base - 1 + cl - c.line + c.words[word].line + extra;
    if (line <= 0) return;
    p.file = l.file;
    p.line = @intCast(@min(line, std.math.maxInt(u32)));
}
