//! `info frame` (TIP 280): the levels of the running code, and the
//! dict of each level.
//!
//! A level is a proc body or a script that a command runs: the levels
//! of Tcl, where each run of bytecode, each `Tcl_EvalEx`, and each eval
//! of a list is one level. `Interp.levels` is a list of the levels from
//! the newest. A proc call links the level in its frame (`Frame.lv`).
//! `Interp.evalScriptAs` links a local level for a script, and
//! `Interp.evalWordsAt` one for a list. Only these places, the file
//! level of the `ztcl` program, and a coroutine switch change the list, so the
//! bytecode and the machine code have no cost for it. A level knows
//! only the command that started it (`site`). The command of a level is
//! the site of the level above it, and the command of the newest level
//! is the command `info frame` itself.
//!
//! `classify` follows the rules of the compiler of Tcl. In Tcl the commands
//! of a file run one by one (`Tcl_EvalEx`): a command substitution there
//! has its own level, which hides the level of the file while the words
//! of the command get their values. Other code is bytecode, where the
//! compiler puts the bodies of `if`, `while`, `for`, `switch`, `try`,
//! and a command substitution into the code of the level. `catch` with
//! a variable, `foreach`, `lmap`, and the `dict` loops go into the code
//! only in a proc. Each other script is a level. ztcl runs a script on
//! its first run with no bytecode, so `classify` gives such a body no
//! level when Tcl compiles it into its level. A push writes a few fields
//! only, and `classify` reads the levels below each level when `info
//! frame` asks.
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
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("interp/interp.zig");
const value = @import("value.zig");
const expr = @import("expr.zig");
const fsroot = @import("fsroot.zig");
const features = @import("features.zig");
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

/// Makes the script level `lv` of `s` the newest level. `lv` can be
/// undefined. The push writes only the fields that come from the state
/// of the call. `classify` decides later, from the levels below, whether
/// Tcl has the level (`Mode`), so a script that a command runs costs a
/// few stores.
pub fn enter(it: *Interp, lv: *Level, s: *Script) void {
    lv.next = it.levels;
    lv.kind = .script;
    lv.script = s;
    lv.frame = it.next_frame;
    it.next_frame = null;
    if (s.origin == .plain or s.origin == .file) {
        lv.site = it.next_site;
        it.next_site = null;
        lv.within = it.next_within;
        it.next_within = "";
        if (s.part_of) |c| {
            lv.site = c;
            lv.within = s.text;
        }
        lv.file = if (s.origin == .file) it.script_name else "";
    }
    it.levels = lv;
}

/// Makes the list level `lv` the newest level.
pub fn enterWords(it: *Interp, lv: *Level) void {
    lv.next = it.levels;
    it.levels = lv;
}

/// The frame of the code of a level: the frame of a proc level, the
/// frame of `namespace eval`, or the frame of the level below.
fn frameOf(it: *Interp, level: *const Level) *Frame {
    var lv = level;
    while (true) {
        switch (lv.kind) {
            .proc, .lambda, .method => return @constCast(@as(*const Frame, @alignCast(@fieldParentPtr("lv", lv)))),
            .script, .words => {
                if (lv.frame) |f| return f;
                lv = lv.next orelse return &it.global;
            },
        }
    }
}

/// The command of the level below that started the level.
fn siteOf(lv: *const Level) ?*const Cmd {
    if (lv.kind != .script) return lv.site;
    const s = lv.script.?;
    return switch (s.origin) {
        .slot, .part => s.owner,
        .plain, .file => lv.site,
        .expr => null,
    };
}

/// The text of a script level that is a part of a literal word of its
/// command.
fn withinOf(lv: *const Level) []const u8 {
    if (lv.kind != .script) return "";
    const s = lv.script.?;
    return if (s.origin == .plain or s.origin == .file) lv.within else "";
}

fn inCmds(s: *const Script, c: *const Cmd) bool {
    const lo = @intFromPtr(s.cmds.ptr);
    const at = @intFromPtr(c);
    return at >= lo and at < lo + s.cmds.len * @sizeOf(Cmd);
}

/// True when `c` is a command of the direct level `top`.
fn directCmd(top: ?*const Entry, c: *const Cmd) bool {
    const t = top orelse return false;
    if (!t.direct) return false;
    return inCmds(t.lv.script orelse return false, c);
}

fn isProcLevel(top: ?*const Entry) bool {
    const t = top orelse return false;
    return t.lv.kind == .proc or t.lv.kind == .lambda or t.lv.kind == .method;
}

fn litStr(w: *const interp.Word) ?[]const u8 {
    if (w.kind != .lit or w.kind.lit != .str) return null;
    return w.kind.lit.str;
}

fn isSubst(c: *const Cmd) bool {
    return std.mem.eql(u8, cmdName(c) orelse return false, "subst");
}

fn cmdName(c: *const Cmd) ?[]const u8 {
    if (c.words.len == 0) return null;
    const name = litStr(&c.words[0]) orelse return null;
    return if (std.mem.startsWith(u8, name, "::")) name[2..] else name;
}

/// Where the compiler of Tcl puts the literal body words of a command
/// into the code of the level that runs the command.
const Rule = enum(u8) { never = 1, always, in_proc };

fn ruleOf(o: *const Cmd) Rule {
    const name = cmdName(o) orelse return .never;
    const eql = std.mem.eql;
    if (eql(u8, name, "if") or eql(u8, name, "while") or eql(u8, name, "for") or eql(u8, name, "switch") or eql(u8, name, "try")) return .always;
    if (eql(u8, name, "subst")) return .always;
    if (eql(u8, name, "catch")) return if (o.words.len < 3) .always else .in_proc;
    if (eql(u8, name, "foreach") or eql(u8, name, "lmap")) return .in_proc;
    if (eql(u8, name, "dict") and o.words.len > 1) {
        const sub = litStr(&o.words[1]) orelse return .never;
        if (eql(u8, sub, "for") or eql(u8, sub, "map") or eql(u8, sub, "update") or eql(u8, sub, "with")) return .in_proc;
    }
    // The commands of the ensemble have the compilers of its
    // subcommands, as in Tcl.
    if (std.mem.startsWith(u8, name, "tcl::dict::")) {
        const sub = name["tcl::dict::".len..];
        if (eql(u8, sub, "for") or eql(u8, sub, "map") or eql(u8, sub, "update") or eql(u8, sub, "with")) return .in_proc;
    }
    return .never;
}

/// True when the script `s` counts as a level of the recursion limit:
/// Tcl invokes the command that runs it, and does not put the script
/// inline in the code of the command. A file level runs each command,
/// as `TclEvalEx` of Tcl.
pub fn countsLevel(it: *Interp, s: *Script) bool {
    switch (s.origin) {
        .plain, .file => return true,
        .expr, .part => return false,
        .slot => {},
    }
    const o = s.owner orelse return true;
    if (s.inline_rule == 0) s.inline_rule = @backingInt(ruleOf(o));
    const r: Rule = @fromBackingInt(@intCast(s.inline_rule));
    if (r == .never) return true;
    if (it.levels) |lv| if (lv.kind == .script) if (lv.script) |up| if (up.origin == .file) return true;
    if (r == .always) return false;
    return it.frame == &it.global or it.frame.ns != null;
}

/// True when the rule `r` puts a body into the code of the level `top`.
fn inlined(r: Rule, top: ?*const Entry) bool {
    return switch (r) {
        .never => false,
        .always => true,
        .in_proc => isProcLevel(top),
    };
}

const Type = enum { source, proc, eval };

/// The place of the root script of a level: line 1 of the root is line
/// `base` of the file, or of the proc body, or of the script.
/// The place of a level. `cont_src` is the source text of the braced
/// word that its script comes from, when that word had a
/// backslash-newline, and `cont_val` is the value of that word: the
/// script of the level is in it (`contsIn`). An inner level keeps the
/// pair of its outer level, since the value of the outer word has no
/// backslash-newline in its inner braces.
const Loc = struct { kind: Type, file: []const u8 = "", base: i64 = 1, cont_src: []const u8 = "", cont_val: []const u8 = "", cont_skip: usize = 0 };

/// The source text of the braced word `k` of `c`, when it had a
/// backslash-newline, or empty.
fn contSource(c: *const Cmd, k: usize) []const u8 {
    for (c.conts()) |cw| if (cw.word == k) return cw.source;
    return "";
}

/// What a pushed level is in Tcl.
const Mode = enum {
    /// A level.
    visible,
    /// A command substitution of a direct level. It hides the level
    /// below it, as the frame of `Tcl_EvalEx` does during the
    /// substitution of the words.
    replace,
    /// No level: Tcl compiles the script into the code of the level
    /// below.
    skip,
};

const Entry = struct {
    lv: *Level,
    /// The command that runs in the level.
    cmd: ?*const Cmd = null,
    mode: Mode = .visible,
    /// A level of a file, or of a command substitution of one: in Tcl
    /// the commands of such a script run one by one, with no bytecode.
    direct: bool = false,
    /// A level below a command substitution of a direct level.
    hidden: bool = false,
    /// The command that resumed the coroutine of the levels above, at the
    /// first level of a resumer.
    resumed_by: ?*const Cmd = null,
    loc: ?Loc = null,
    /// The literal word of `subst` that Tcl compiles into this level,
    /// when the command of the level is in it: the copy that `subst`
    /// parsed is not in the root script.
    via: []const u8 = "",
    /// The lines of `via` in the text of the scripts of the skipped
    /// levels between the level and the root script of `via`.
    via_lines: i64 = 0,
};

/// The levels from the newest, through the resumers of the coroutines,
/// in `out`, up to its length. Gives the count of the levels.
/// `interp debug -frame` of the interpreter of the last `gather`: Tcl
/// then keeps the place of each literal word, also for `uplevel`.
threadlocal var full_places: bool = false;

fn gather(it: *Interp, out: []Entry) usize {
    full_places = it.debug_frame;
    var n: usize = 0;
    var cur = it.levels;
    var co = it.coro;
    var resumed_by: ?*const Cmd = null;
    while (true) {
        while (cur) |lv| : (cur = lv.next) {
            if (n < out.len) out[n] = .{ .lv = lv, .resumed_by = resumed_by };
            resumed_by = null;
            n += 1;
        }
        const k = co orelse break;
        if (k.site) |s| resumed_by = s;
        cur = k.saved.levels;
        co = k.prev;
    }
    return n;
}

/// The mode of each level, from the oldest, and the command of each
/// level, from the newest. `c` is the command of the newest level.
fn classify(es: []Entry, c: ?*const Cmd) void {
    var eff: ?usize = null;
    var i = es.len;
    while (i > 0) {
        i -= 1;
        const e = &es[i];
        // The oldest level of a list: the levels below it belong to
        // another coroutine.
        if (e.lv.next == null) eff = null;
        const top: ?*Entry = if (eff) |t| &es[t] else null;
        e.mode = modeOf(e.lv, top);
        e.direct = e.lv.kind == .script and (e.lv.script.?.origin == .file or e.mode == .replace);
        if (e.mode == .replace) if (top) |t| {
            t.hidden = true;
        };
        if (e.mode != .skip) eff = i;
    }
    var pending = c;
    var via: []const u8 = "";
    var via_lines: i64 = 0;
    for (es) |*e| {
        if (e.resumed_by) |s| pending = s;
        if (e.mode == .skip) {
            if (e.lv.kind == .script and e.lv.script.?.origin == .plain) skipVia(e.lv, pending, c, &via, &via_lines);
            continue;
        }
        e.cmd = pending;
        e.via = via;
        e.via_lines = via_lines;
        via = "";
        via_lines = 0;
        pending = siteOf(e.lv);
    }
}

/// A skipped level `lv` is a script that a command runs from a part of
/// a literal word, `within`. Tcl compiles the part into the code of the
/// level below, so the command `x` of the level has its line in the
/// text of that level: the line of `within` there, and the line of `x`
/// in the part. A part inside a part adds the lines of the inner part
/// in the text of the outer one (`switch` in `catch`). `via` is the part
/// that is in the text of the root script, and `lines` the lines
/// between. Tcl: `TclCompileSwitchCmd` and `TclCompileCatchCmd` compile
/// the bodies with the line of their words (`tclCompCmds.c`).
fn skipVia(lv: *const Level, x: ?*const Cmd, c: ?*const Cmd, via: *[]const u8, lines: *i64) void {
    if (lv.within.len == 0) return;
    if (lv.site) |o| if (std.mem.eql(u8, cmdName(o) orelse "", "switch") and !switchCompiled(o)) return;
    const text = lv.script.?.text;
    const lo = @intFromPtr(text.ptr);
    if (via.len == 0) {
        const xc = x orelse return;
        const at = @intFromPtr(xc.text.ptr);
        if (xc == c or (at >= lo and at <= lo + text.len)) via.* = lv.within;
        return;
    }
    const at = @intFromPtr(via.ptr);
    if (at < lo or at + via.len > lo + text.len) return;
    lines.* += @intCast(std.mem.count(u8, text[0 .. at - lo], "\n"));
    via.* = lv.within;
}

/// True when Tcl compiles the arms of the `switch` command `o`: it has
/// no option, or it has `-exact`, `-glob`, `-regexp`, or `-nocase` with
/// a mode other than `-exact`, and then `--`. Each other `switch` runs
/// an arm as a script of its own, with the lines of the arm
/// (`TclCompileSwitchCmd` in `tclCompCmds.c`).
fn switchCompiled(o: *const Cmd) bool {
    var seen = false;
    var nocase = false;
    var exact = true;
    var i: usize = 1;
    while (i + 2 < o.words.len) : (i += 1) {
        const w = litStr(&o.words[i]) orelse return false;
        if (w.len == 0 or w[0] != '-') break;
        if (std.mem.eql(u8, w, "--")) return !(nocase and exact);
        seen = true;
        if (std.mem.eql(u8, w, "-nocase")) {
            nocase = true;
        } else if (std.mem.eql(u8, w, "-glob") or std.mem.eql(u8, w, "-regexp")) {
            exact = false;
        } else if (!std.mem.eql(u8, w, "-exact")) return false;
    }
    return !seen;
}

fn modeOf(lv: *Level, top: ?*const Entry) Mode {
    if (lv.kind != .script) return .visible;
    const s = lv.script.?;
    switch (s.origin) {
        .plain, .file => {
            if (lv.within.len != 0) if (lv.site) |o| if (!directCmd(top, o) and inlined(ruleOf(o), top)) return .skip;
            return .visible;
        },
        .slot => {
            const o = s.owner.?;
            if (s.inline_rule == 0) s.inline_rule = @backingInt(ruleOf(o));
            if (!directCmd(top, o) and inlined(@fromBackingInt(@intCast(s.inline_rule)), top)) return .skip;
            return .visible;
        },
        .part => return if (directCmd(top, s.owner.?)) .replace else .skip,
        .expr => return if (top != null and top.?.direct) .visible else .skip,
    }
}

/// The root script of a level, where its commands are.
fn rootOf(lv: *const Level) ?*const Script {
    return switch (lv.kind) {
        .proc, .lambda, .method => (lv.proc orelse return null).script,
        .script => lv.script,
        .words => null,
    };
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

/// The line of the command `x` of a script that `subst` parsed from a
/// copy of `via`, a part of the text of `s`: the line of `via` in `s`,
/// and the line of `x` in the copy.
fn viaLine(s: *const Script, via: []const u8, extra: i64, x: *const Cmd) i64 {
    const lo = @intFromPtr(s.text.ptr);
    const at = @intFromPtr(via.ptr);
    if (via.len == 0 or at < lo or at + via.len > lo + s.text.len) return x.line;
    return @as(i64, @intCast(std.mem.count(u8, s.text[0 .. at - lo], "\n"))) + extra + x.line;
}

/// The line of the command `x` in the tree of the script `s`, or null.
fn lineIn(s: *const Script, x: *const Cmd, depth: u32) ?i64 {
    if (inCmds(s, x)) return x.line;
    if (depth > 64) return null;
    for (s.cmds) |*c| {
        for (c.words, 0..) |*w, k| {
            const slot = c.cache[k];
            if (slot.getScript()) |inner| if (lineIn(inner, x, depth + 1)) |l| return @as(i64, w.line) - 1 + l + contsBefore(c, k, inner.text, x);
            if (slot.getExpr()) |n| if (lineInNode(n, x, depth + 1)) |l| return @as(i64, w.line) - 1 + l;
            switch (w.kind) {
                .lit => {},
                .single => |p| if (lineInPart(p, x, depth)) |l| return l,
                .multi => |ps| for (ps) |p| if (lineInPart(p, x, depth)) |l| return l,
            }
        }
    }
    return null;
}

/// The count of the backslash-newlines of the braced word `k` of `c`
/// before the command `x`, when the word had one. The script of the word
/// was parsed from its value, `text`, where each backslash-newline with
/// the white space after it is one space, so its lines do not count
/// them. A walk of the source text and of the value side by side counts
/// them up to the place of `x` in the value.
fn contsBefore(c: *const Cmd, k: usize, text: []const u8, x: *const Cmd) i64 {
    const src = for (c.conts()) |cw| {
        if (cw.word == k) break cw.source;
    } else return 0;
    return contsIn(src, text, x);
}

/// The count of the backslash-newlines of the source text `src` before
/// the command `x`, whose text is in `text`, the value of `src`.
fn contsIn(src: []const u8, text: []const u8, x: *const Cmd) i64 {
    if (src.len == 0) return 0;
    const lo = @intFromPtr(text.ptr);
    const at = @intFromPtr(x.text.ptr);
    if (at < lo or at > lo + text.len) return 0;
    return contsAt(src, at - lo);
}

/// `contsIn` for a level whose root script has the text `root`: the
/// command is in the value `val` itself, or in a copy of it, or in a
/// copy of a part of it.
fn contsOfLevel(src: []const u8, val: []const u8, root: []const u8, x: *const Cmd) i64 {
    return contsOfPtr(src, val, root, @intFromPtr(x.text.ptr), 0);
}

/// `contsOfLevel` for a place `at` in the text.
/// `skip` is the place of `val` in the value of `src`, for a `val` that
/// is a part of it.
fn contsOfPtr(src: []const u8, val: []const u8, root: []const u8, at: usize, skip: usize) i64 {
    if (src.len == 0) return 0;
    const lo = @intFromPtr(val.ptr);
    if (at >= lo and at <= lo + val.len) return contsAt(src, skip + at - lo) - contsAt(src, skip);
    const rlo = @intFromPtr(root.ptr);
    if (at < rlo or at > rlo + root.len) return 0;
    const in_root = at - rlo;
    const off = if (std.mem.eql(u8, val, root) or (val.len > 0 and std.mem.startsWith(u8, root, val))) 0 else std.mem.indexOf(u8, val, root) orelse return 0;
    return contsAt(src, skip + off + in_root) - contsAt(src, skip);
}

/// Whether the part of `len` bytes at `skip` of the value of `src` has a
/// backslash-newline: only such a literal can be the start of a script
/// whose lines it moves. A short literal such as `set` is the start of
/// many scripts with no tie to it.
fn hasConts(src: []const u8, skip: usize, len: usize) bool {
    return contsAt(src, skip + len) > contsAt(src, skip);
}

/// The count of the backslash-newlines of `src` before the place `end`
/// of its value. A backslash-newline and the white space after it are
/// one space of the value.
fn contsAt(src: []const u8, end: usize) i64 {
    var i: usize = 0;
    var j: usize = 0;
    var n: i64 = 0;
    while (j < end and i < src.len) {
        if (src[i] == '\\' and i + 1 < src.len and src[i + 1] == '\n') {
            i += 2;
            while (i < src.len and (src[i] == ' ' or src[i] == '\t')) i += 1;
            j += 1;
            n += 1;
        } else if (src[i] == '\\' and i + 1 < src.len) {
            i += 2;
            j += 2;
        } else {
            i += 1;
            j += 1;
        }
    }
    return n;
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
        .raw => |r| return lineInNode(r.a, x, depth + 1),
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
        .script => {},
    }
    const s = lv.script.?;
    if (s.origin == .file) return .{ .kind = .source, .file = lv.file };
    if (s.place_line != 0) return .{ .kind = .source, .file = s.place_file, .base = s.place_line, .cont_src = s.place_cont_src, .cont_val = s.place_cont_val };
    if (s.owner) |o| if (s.origin == .slot or s.origin == .part) {
        // `uplevel` finds the place of its script only as a literal of
        // a command of a file level, as Tcl does with no debug flag.
        const up = if (cmdName(o)) |n| std.mem.eql(u8, n, "uplevel") else false;
        if (!up or s.origin == .part or full_places) {
            if (wordPlace(es, i, o, if (s.origin == .slot) s.word else null)) |l| return l;
        }
    };
    // A part of a literal word of the command of the level.
    // A command substitution of `subst` that Tcl does not compile into
    // its level is a script of `Tcl_EvalEx`, with no place.
    if (s.origin == .plain) if (lv.site) |o| if (isSubst(o)) return .{ .kind = .eval };
    const within = withinOf(lv);
    if (within.len != 0) if (siteOf(lv)) |o| {
        const at = @intFromPtr(within.ptr);
        for (o.words, 0..) |*w, k| {
            const t = litStr(w) orelse continue;
            const lo = @intFromPtr(t.ptr);
            if (at < lo or at + within.len > lo + t.len) continue;
            const extra: i64 = @intCast(std.mem.count(u8, t[0 .. at - lo], "\n"));
            if (wordPlace(es, i, o, @intCast(k))) |l| return .{ .kind = l.kind, .file = l.file, .base = l.base + extra, .cont_src = l.cont_src, .cont_val = l.cont_val };
        }
    };
    // A literal word of a command of a file level with the same text.
    for (es[i + 1 ..], i + 1..) |e, j| {
        const x = e.cmd orelse continue;
        // With `interp debug -frame`, Tcl keeps the place of the
        // literals of each level, not only of a file level.
        if (e.mode == .skip or (!e.direct and !full_places) or e.hidden) continue;
        const root = rootOf(e.lv) orelse continue;
        if (e.direct and !inCmds(root, x)) continue;
        const cl: i64 = if (e.direct) x.line else lineOf(root, x) orelse continue;
        for (x.words[1..], 1..) |*w, k| {
            // A word of `{*}` is no literal of the command in Tcl.
            if (w.expand) continue;
            const text = litStr(w) orelse continue;
            if (!std.mem.eql(u8, text, s.text)) continue;
            const l = locate(es, j);
            const own = contSource(x, k);
            if (!e.direct and l.kind != .source) continue;
            return .{ .kind = l.kind, .file = l.file, .base = l.base - 1 + cl - x.line + w.line, .cont_src = if (own.len > 0) own else l.cont_src, .cont_val = if (own.len > 0) text else l.cont_val };
        }
    }
    // A script that starts with such a literal, as after `append`: no
    // place, but the backslash-newlines of the literal still count, as
    // the continuation lines of a Tcl_Obj stay with its string
    // (tclObj.c, TclContinuationsCopy).
    for (es[i + 1 ..], i + 1..) |e, j| {
        const x = e.cmd orelse continue;
        for (x.words[1..], 1..) |*w, k| {
            if (w.expand) continue;
            const text = litStr(w) orelse continue;
            if (text.len == 0 or !std.mem.startsWith(u8, s.text, text)) continue;
            const own = contSource(x, k);
            if (own.len > 0) {
                if (!hasConts(own, 0, text.len)) continue;
                return .{ .kind = .eval, .cont_src = own, .cont_val = text };
            }
            // A literal inside a braced word of a level below: the
            // backslash-newlines of that word after the start of the literal.
            const l = locate(es, j);
            if (l.cont_src.len == 0) continue;
            const lo = @intFromPtr(l.cont_val.ptr);
            const at = @intFromPtr(text.ptr);
            const skip = if (at >= lo and at + text.len <= lo + l.cont_val.len) at - lo else std.mem.indexOf(u8, l.cont_val, text) orelse continue;
            if (!hasConts(l.cont_src, skip, text.len)) continue;
            return .{ .kind = .eval, .cont_src = l.cont_src, .cont_val = text, .cont_skip = skip };
        }
    }
    // Else the literal inside a braced word with backslash-newlines of a
    // command of a level below, such as the body of a test.
    for (es[i + 1 ..]) |e| {
        const x = e.cmd orelse continue;
        for (x.conts()) |cw| {
            if (cw.word >= x.words.len) continue;
            const outer = litStr(&x.words[cw.word]) orelse continue;
            for (es[i + 1 ..]) |e2| {
                const y = e2.cmd orelse continue;
                for (y.words[1..]) |*w| {
                    if (w.expand) continue;
                    const text = litStr(w) orelse continue;
                    if (text.len == 0 or !std.mem.startsWith(u8, s.text, text)) continue;
                    const skip = std.mem.indexOf(u8, outer, text) orelse continue;
                    if (!hasConts(cw.source, skip, text.len)) continue;
                    return .{ .kind = .eval, .cont_src = cw.source, .cont_val = text, .cont_skip = skip };
                }
            }
        }
    }
    return .{ .kind = .eval };
}

/// The place of the script of word `word` of `o` (or of a command
/// substitution of `o`, for a null `word`), from the level below `i`
/// that has `o`.
fn wordPlace(es: []Entry, i: usize, o: *const Cmd, word: ?u16) ?Loc {
    for (es[i + 1 ..], i + 1..) |e, j| {
        if (e.mode == .skip) continue;
        const root = rootOf(e.lv) orelse continue;
        const ol = lineOf(root, o) orelse continue;
        const l = locate(es, j);
        const first: i64 = if (word) |k| o.words[k].line else 1;
        const own = if (word) |k| contSource(o, k) else "";
        const val = if (word) |k| litStr(&o.words[k]) orelse "" else "";
        return .{ .kind = l.kind, .file = l.file, .base = l.base - 1 + ol - o.line + first, .cont_src = if (own.len > 0) own else l.cont_src, .cont_val = if (own.len > 0) val else l.cont_val };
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

/// The place of the level `i` for a safe interpreter: the line counts in
/// the script or the body itself, and no file has a name. The text of a
/// child can stand in a file of its parent, whose path a script that
/// nobody trusts must not learn. Tcl gives the path.
fn inside(es: []Entry, i: usize) Loc {
    const l = locate(es, i);
    if (l.kind != .source) return l;
    const lv = es[i].lv;
    return .{ .kind = if (lv.proc != null and lv.kind != .script) .proc else .eval };
}

/// The dict of the level `i`.
fn describe(it: *Interp, es: []Entry, i: usize) Error!Value {
    const a = it.alloc();
    const lv = es[i].lv;
    const l = if (it.is_safe) inside(es, i) else locate(es, i);
    var out: std.ArrayList(Value) = .empty;
    const cmd = es[i].cmd;
    var line = l.base;
    if (lv.kind == .words) {
        try out.appendSlice(a, &.{ .{ .str = "type" }, .{ .str = "eval" }, .{ .str = "line" }, .{ .int = 1 }, .{ .str = "cmd" }, try value.newList(a, lv.words) });
    } else if (cmd) |x| {
        const at = if (rootOf(lv)) |root| lineOf(root, x) orelse viaLine(root, es[i].via, es[i].via_lines, x) else x.line;
        line = l.base - 1 + at;
        // The script of a braced word with a backslash-newline: its value
        // has one line less for each of them before the command.
        // The lines of the backslash-newlines before the command, which
        // the parse of a value does not see: from the braced word of the
        // place of the level, or from the source of the body of a proc.
        const root_text = if (rootOf(lv)) |root| root.text else "";
        // A command of a copy that `subst` parsed has the place of the
        // literal word that the copy came from.
        const via = es[i].via;
        const reached = if (rootOf(lv)) |root| lineOf(root, x) != null else true;
        const mark = if (!reached and via.len > 0) @intFromPtr(via.ptr) else @intFromPtr(x.text.ptr);
        line += contsOfPtr(l.cont_src, l.cont_val, root_text, mark, l.cont_skip);
        if (lv.proc) |p| if (lv.kind != .script) {
            line += contsOfPtr(p.body_source, p.body_value, root_text, mark, 0);
        };
    }
    if (lv.kind != .words) {
        try out.appendSlice(a, &.{ .{ .str = "type" }, .{ .str = @tagName(l.kind) }, .{ .str = "line" }, .{ .int = line } });
        if (l.kind == .source) try out.appendSlice(a, &.{ .{ .str = "file" }, .{ .str = try shownPath(it, l.file) } });
        try out.appendSlice(a, &.{ .{ .str = "cmd" }, .{ .str = if (cmd) |x| x.text else "" } });
    }
    const f = frameOf(it, lv);
    if (f != &it.global and f.ns == null) {
        if (f.lv.proc) |p| switch (f.lv.kind) {
            .proc => if (procName(it, p)) |name| {
                try out.appendSlice(a, &.{ .{ .str = "proc" }, .{ .str = try std.fmt.allocPrint(a, "::{s}", .{name}) } });
            },
            .lambda => if (f.argv.len > 1) try out.appendSlice(a, &.{ .{ .str = "lambda" }, f.argv[1] }),
            .method => if (comptime features.on("oo")) if (f.lv.method) |m| try oo.frameInfo(it, m, &out),
            .script, .words => {},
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
    const es = try a.alloc(Entry, gather(it, &.{}));
    _ = gather(it, es);
    classify(es, c);
    var vis: std.ArrayList(usize) = .empty;
    for (es, 0..) |e, k| if (e.mode != .skip and !e.hidden) try vis.append(a, k);
    const top: i64 = @intCast(vis.items.len);
    if (argv.len == 2) return .{ .int = @max(top, 1) };
    const n: i64 = try it.cInt(argv[2]);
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

/// `procOrigin` for the body of a method: word `word` of `c`, when it is
/// a literal word.
pub fn bodyOrigin(it: *Interp, p: *Proc, c: *const Cmd, word: usize) Error!void {
    if (c.has_expand or word >= c.words.len or c.words[word].kind != .lit) return;
    try keepOrigin(it, p, c, word, 0);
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

/// The file and the line of the literal word `word` of the command `c`
/// that runs now, when it is in a file: for `interp eval`.
pub const FileLine = struct { file: []const u8, line: u32, cont_src: []const u8 = "", cont_val: []const u8 = "" };

pub fn wordFileLine(it: *Interp, c: *const Cmd, word: usize) Error!?FileLine {
    if (c.has_expand or word >= c.words.len or c.words[word].kind != .lit) return null;
    var buf: [64]Entry = undefined;
    const n = gather(it, &buf);
    const es = if (n <= buf.len) buf[0..n] else big: {
        const more = try it.alloc().alloc(Entry, n);
        _ = gather(it, more);
        break :big more;
    };
    classify(es, c);
    const top = for (es, 0..) |e, k| {
        if (e.mode != .skip) break k;
    } else return null;
    const l = locate(es, top);
    if (l.kind != .source) return null;
    const root = rootOf(es[top].lv) orelse return null;
    const cl = lineOf(root, c) orelse return null;
    const line = l.base - 1 + cl - c.line + c.words[word].line;
    if (line <= 0) return null;
    // The backslash-newlines of the braced word, which its value does
    // not have, still count for the lines in the child.
    // In a proc, the source of the body has them.
    const own = contSource(c, word);
    const lv = es[top].lv;
    const up: ?*const Proc = if (lv.kind != .script) lv.proc else null;
    return .{
        .file = l.file,
        .line = @intCast(@min(line, std.math.maxInt(u32))),
        .cont_src = if (own.len > 0) own else if (l.cont_src.len > 0) l.cont_src else if (up) |q| q.body_source else "",
        .cont_val = if (own.len > 0) litStr(&c.words[word]) orelse "" else if (l.cont_src.len > 0) l.cont_val else if (up) |q| q.body_value else "",
    };
}

fn keepOrigin(it: *Interp, p: *Proc, c: *const Cmd, word: usize, extra: i64) Error!void {
    var buf: [64]Entry = undefined;
    const n = gather(it, &buf);
    const es = if (n <= buf.len) buf[0..n] else big: {
        const more = try it.alloc().alloc(Entry, n);
        _ = gather(it, more);
        break :big more;
    };
    classify(es, c);
    // The newest level that Tcl has runs the command.
    const top = for (es, 0..) |e, k| {
        if (e.mode != .skip) break k;
    } else return;
    const l = locate(es, top);
    if (l.kind != .source) return;
    const root = rootOf(es[top].lv) orelse return;
    const cl = lineOf(root, c) orelse return;
    const line = l.base - 1 + cl - c.line + c.words[word].line + extra;
    if (line <= 0) return;
    p.file = l.file;
    p.line = @intCast(@min(line, std.math.maxInt(u32)));
    // The source of the body for the lines of its backslash-newlines:
    // the braced body, or the braced word around this command.
    const own = contSource(c, word);
    // A proc defined in the body of a proc: the outer body has the
    // backslash-newlines of its source.
    const outer = es[top].lv;
    const up: ?*const Proc = if (outer.kind != .script) outer.proc else null;
    const osrc = if (l.cont_src.len > 0) l.cont_src else if (up) |q| q.body_source else "";
    const oval = if (l.cont_src.len > 0) l.cont_val else if (up) |q| q.body_value else "";
    p.body_source = if (own.len > 0) own else osrc;
    p.body_value = if (own.len > 0) litStr(&c.words[word]) orelse "" else oval;
}

/// The line of the command `c` in the body of the proc of the current
/// frame, or null when the frame is not a proc or `c` is not in its body.
/// A `catch` of a literal script uses it for `-errorline`, which Tcl
/// counts from the first line of the body (ztcl#2424).
pub fn bodyLine(it: *Interp, c: *const Cmd) ?u32 {
    const lv = &it.frame.lv;
    switch (lv.kind) {
        .proc, .lambda, .method => {},
        .script, .words => return null,
    }
    const root = rootOf(lv) orelse return null;
    const l = lineOf(root, c) orelse return null;
    return if (l > 0) @intCast(l) else null;
}
