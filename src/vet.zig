//! `ztcl vet`: a check of Tcl code that runs none of it (ztcl#567).
//!
//! `Vet` takes the text of each file with `add`, and `run` gives the
//! findings. The first pass finds the names that the files define: procs
//! with their arguments, classes, objects, aliases, and ensembles. The
//! second pass walks the scripts: the file, the body of each proc and
//! method, `[...]`, and the braced scripts of the control commands. A
//! braced word of another command is data, and the walk stays out of it.
//!
//! A finding must be right, or nobody reads the list. So each check stays
//! silent when the text does not show the answer:
//!
//! - `command`: a name that no file defines and that ztcl does not have.
//!   A package that ztcl does not know, a `load`, or a `source` of a file
//!   that is not in the list can define any name. The check is then off,
//!   and `Vet.opaque_at` says where.
//! - `args`: a call with a count of arguments that the command cannot
//!   take. The synopses of the reference give the counts of the built-in
//!   commands. A call with `{*}` has no count.
//! - `expr`: an expression with no braces that has a `$` or a `[`. One
//!   variable alone, as in `expr $formula`, is an expression that the
//!   program made on purpose.
//! - `unset`: a read of a variable that nothing in the proc can set.
//! - `unused`: a `set` in a proc of a name that the proc has nowhere else.
//! - `return`: a `return` in the script of `catch`. `catch` catches it,
//!   and the proc goes on.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Allocator = std.mem.Allocator;
const reftable = @import("shell/reftable.zig");
const eql = std.mem.eql;
const startsWith = std.mem.startsWith;

const max_depth = 64;
const max_findings = 10000;

pub const Check = enum { syntax, command, args, expr, unset, unused, @"return" };

pub const Finding = struct {
    file: []const u8,
    /// From 1. The column counts bytes.
    line: usize,
    column: usize,
    check: Check,
    message: []const u8,
};

const File = struct { path: []const u8, src: []const u8 };

/// The counts of arguments of a proc. `most` is null with `args`.
/// `same` is false when the name has more than one meaning.
const Arity = struct { least: usize, most: ?usize, file: usize, same: bool = true };

const Word = struct {
    /// The whole word, with its delimiters and a leading `{*}`.
    s: usize,
    e: usize,
    /// The content.
    cs: usize,
    ce: usize,
    kind: enum { bare, quoted, braced },
    expand: bool = false,
    /// No `$`, `[`, or backslash: the text is the value.
    lit: bool,
};

// ---- The scanner ----

fn isBlank(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\r' or c == 0x0b or c == 0x0c;
}

fn isName(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_';
}

/// Splits `src` into commands and words by the rules of Tcl. A function
/// gives null when a delimiter has no end.
const Scan = struct {
    src: []const u8,

    /// The offset after a backslash-newline and its blanks, or null.
    fn contAt(s: Scan, i: usize, hi: usize) ?usize {
        if (s.src[i] != '\\') return null;
        var j = i + 1;
        if (j < hi and s.src[j] == '\r') j += 1;
        return if (j < hi and s.src[j] == '\n') j + 1 else null;
    }

    fn braced(s: Scan, from: usize, hi: usize) ?usize {
        var depth: usize = 0;
        var i = from;
        while (i < hi) : (i += 1) switch (s.src[i]) {
            '\\' => i += 1,
            '{' => depth += 1,
            '}' => {
                depth -= 1;
                if (depth == 0) return i + 1;
            },
            else => {},
        };
        return null;
    }

    fn quoted(s: Scan, from: usize, hi: usize, depth: u32) ?usize {
        var i = from + 1;
        while (i < hi) switch (s.src[i]) {
            '\\' => i += 2,
            '[' => i = s.bracket(i, hi, depth + 1) orelse return null,
            '$' => i = s.dollar(i, hi, depth) orelse return null,
            '"' => return i + 1,
            else => i += 1,
        };
        return null;
    }

    /// The offset after the variable at the `$` at `i`.
    fn dollar(s: Scan, i: usize, hi: usize, depth: u32) ?usize {
        var j = i + 1;
        if (j < hi and s.src[j] == '{') return (std.mem.indexOfScalarPos(u8, s.src[0..hi], j, '}') orelse return null) + 1;
        while (j < hi and (isName(s.src[j]) or (s.src[j] == ':' and j + 1 < hi and s.src[j + 1] == ':'))) {
            if (s.src[j] == ':') {
                while (j < hi and s.src[j] == ':') j += 1;
            } else j += 1;
        }
        if (j < hi and s.src[j] == '(') {
            j += 1;
            while (j < hi) switch (s.src[j]) {
                '\\' => j += 2,
                '[' => j = s.bracket(j, hi, depth + 1) orelse return null,
                '$' => j = s.dollar(j, hi, depth + 1) orelse return null,
                ')' => return j + 1,
                else => j += 1,
            };
            return null;
        }
        return j;
    }

    /// The offset after the `]` of the `[` at `from`.
    fn bracket(s: Scan, from: usize, hi: usize, depth: u32) ?usize {
        if (depth > max_depth) return null;
        var i = from + 1;
        while (true) {
            i = s.skipToCommand(i, hi);
            if (i >= hi) return null;
            if (s.src[i] == ']') return i + 1;
            while (true) {
                i = s.skipBlanks(i, hi);
                if (i >= hi) return null;
                const c = s.src[i];
                if (c == '\n' or c == ';' or c == ']') break;
                const w = s.word(i, hi, true, depth) orelse return null;
                i = w.e;
            }
        }
    }

    fn skipBlanks(s: Scan, from: usize, hi: usize) usize {
        var i = from;
        while (i < hi) {
            if (isBlank(s.src[i])) i += 1 else i = s.contAt(i, hi) orelse break;
        }
        return i;
    }

    /// Skips blanks, ends of commands, and comments.
    fn skipToCommand(s: Scan, from: usize, hi: usize) usize {
        var i = from;
        while (i < hi) {
            const c = s.src[i];
            if (isBlank(c) or c == '\n' or c == ';') {
                i += 1;
            } else if (s.contAt(i, hi)) |j| {
                i = j;
            } else if (c == '#') {
                while (i < hi and s.src[i] != '\n') i = s.contAt(i, hi) orelse if (s.src[i] == '\\') i + 2 else i + 1;
            } else break;
        }
        return @min(i, hi);
    }

    fn word(s: Scan, from: usize, hi: usize, in_bracket: bool, depth: u32) ?Word {
        const src = s.src;
        var i = from;
        var expand = false;
        if (i + 3 < hi and startsWith(u8, src[i..], "{*}") and !isBlank(src[i + 3]) and src[i + 3] != '\n' and src[i + 3] != ';' and !(in_bracket and src[i + 3] == ']')) {
            expand = true;
            i += 3;
        }
        if (src[i] == '{') {
            const e = s.braced(i, hi) orelse return null;
            return .{ .s = from, .e = e, .cs = i + 1, .ce = e - 1, .kind = .braced, .expand = expand, .lit = true };
        }
        if (src[i] == '"') {
            const e = s.quoted(i, hi, depth) orelse return null;
            return .{ .s = from, .e = e, .cs = i + 1, .ce = e - 1, .kind = .quoted, .expand = expand, .lit = plain(src[i + 1 .. e - 1]) };
        }
        const cs = i;
        while (i < hi) {
            const c = src[i];
            if (isBlank(c) or c == '\n' or c == ';' or (in_bracket and c == ']')) break;
            if (c == '\\') {
                if (s.contAt(i, hi) != null) break;
                i += 2;
            } else if (c == '[') {
                i = s.bracket(i, hi, depth + 1) orelse return null;
            } else if (c == '$') {
                i = s.dollar(i, hi, depth) orelse return null;
            } else i += 1;
        }
        i = @min(i, hi);
        if (i == from) i += 1;
        return .{ .s = from, .e = i, .cs = cs, .ce = i, .kind = .bare, .expand = expand, .lit = plain(src[cs..i]) };
    }

    /// The words of the command at `i`, which is a start of a command.
    fn command(s: Scan, a: Allocator, i: usize, hi: usize) Allocator.Error!?[]const Word {
        var out: std.ArrayList(Word) = .empty;
        var j = i;
        while (true) {
            j = s.skipBlanks(j, hi);
            if (j >= hi or s.src[j] == '\n' or s.src[j] == ';') break;
            const w = s.word(j, hi, false, 0) orelse return null;
            try out.append(a, w);
            j = w.e;
        }
        return out.items;
    }
};

fn plain(t: []const u8) bool {
    return std.mem.indexOfAny(u8, t, "$[\\") == null;
}

fn tail(name: []const u8) []const u8 {
    return if (std.mem.lastIndexOf(u8, name, "::")) |k| name[k + 2 ..] else name;
}

fn oneOf(w: []const u8, list: []const []const u8) bool {
    for (list) |x| if (eql(u8, w, x)) return true;
    return false;
}

/// True for a file of tests: `x.test`, `x.test.tcl`, or a file below a
/// folder `test` or `tests`.
fn isTest(path: []const u8) bool {
    if (std.mem.endsWith(u8, path, ".test") or std.mem.endsWith(u8, path, ".test.tcl")) return true;
    var it = std.mem.tokenizeAny(u8, std.fs.path.dirname(path) orelse "", "/\\");
    while (it.next()) |d| if (eql(u8, d, "test") or eql(u8, d, "tests")) return true;
    return false;
}

fn simpleName(n: []const u8) bool {
    if (n.len == 0) return false;
    for (n) |c| if (!isName(c)) return false;
    return true;
}

// ---- The counts of the built-in commands ----

/// True when a call with `args` words after the head fits `syntax`.
/// `flags` is true when a word of the call can be an option: then the
/// options of the synopsis count too.
fn fits(syntax: []const u8, head: usize, args: usize, flags: bool) bool {
    var least: usize = 0;
    var most: usize = 0;
    var open = false;
    // The open `?` groups, and the open braces: `{KEYVAR VALUEVAR}` is one
    // argument.
    var group: usize = 0;
    var brace: usize = 0;
    // The group at the outside starts with an option.
    var option = false;
    var it = std.mem.tokenizeScalar(u8, syntax, ' ');
    var k: usize = 0;
    while (it.next()) |w| : (k += 1) {
        if (k < head) continue;
        // `??by? STEP?` opens two groups and closes one, then the other.
        const t = std.mem.trim(u8, w, "?");
        const opens = w.len - std.mem.trimStart(u8, w, "?").len;
        const closes = w.len - std.mem.trimEnd(u8, w, "?").len;
        if (opens > 0 and group == 0) {
            option = startsWith(u8, t, "-") or oneOf(t, &.{ "OPTION", "OPTIONS", "SWITCH", "SWITCHES" });
            if (flags and !startsWith(u8, t, "-") and option) open = true;
        }
        group += opens;
        // `string length -grapheme STRING` needs its option.
        if (group == 0 and startsWith(u8, t, "-") and !flags) return false;
        const dots = std.mem.endsWith(u8, t, "...");
        if (dots and (group == 0 or !option or flags)) open = true;
        if (t.len > 0 and !eql(u8, t, "...") and brace == 0) {
            if (group == 0) least += 1;
            if (group == 0 or !option or flags) most += 1;
        }
        if (startsWith(u8, t, "{")) brace += 1;
        if (std.mem.endsWith(u8, t, "}")) brace -|= 1;
        group -|= closes;
    }
    return args >= least and (open or args <= most);
}

// ---- The check ----

const VarUse = struct { name: []const u8, at: usize };

/// The body of one proc or method.
const Scope = struct {
    lo: usize,
    hi: usize,
    params: []const u8,
    method: bool,
    /// The class takes variables from a class that is not in its body.
    inherits: bool = false,
    /// The body can set or read a name that the text does not show.
    dynamic: bool = false,
    reads: std.ArrayList(VarUse) = .empty,
    /// `set NAME` with no value: a read with no `$`.
    set_reads: std.ArrayList(VarUse) = .empty,
    /// `set NAME VALUE` of which nothing uses the result.
    sets: std.ArrayList(VarUse) = .empty,
};

const Where = struct {
    ns: []const u8 = "",
    scope: ?*Scope = null,
    depth: u32 = 0,
    /// In a script of `catch` of which nobody reads the code.
    in_catch: bool = false,
    /// The last command of this script gives the result of the proc or
    /// of a `[...]`.
    result: bool = false,
};

pub const Vet = struct {
    /// Keeps all memory of the check. An arena fits.
    a: Allocator,
    files: std.ArrayList(File) = .empty,
    findings: std.ArrayList(Finding) = .empty,
    /// More names of commands: the ones that the interpreter has and the
    /// reference does not.
    extra: std.StringHashMapUnmanaged(void) = .empty,
    /// Adds the commands of a package to `extra`, or gives false for a
    /// package that ztcl does not have.
    load: ?*const fn (ctx: *anyopaque, v: *Vet, name: []const u8) Allocator.Error!bool = null,
    ctx: *anyopaque = undefined,
    /// The namespaces of packages of which `extra` has no list.
    spaces: std.ArrayList([]const u8) = .empty,
    /// The entries of the reference by the name of the command (`entry`).
    entries: std.StringHashMapUnmanaged([]const u8) = .empty,
    packages: std.StringHashMapUnmanaged(bool) = .empty,
    /// The first place that can define names that nobody sees here.
    opaque_at: ?Finding = null,
    /// The files are the whole program, so nothing else defines a name.
    whole: bool = false,
    /// The calls of a name that nobody knows while the check is off, and
    /// each name once, in the order of the files.
    unchecked: usize = 0,
    unchecked_names: std.ArrayList([]const u8) = .empty,
    unchecked_seen: std.StringHashMapUnmanaged(void) = .empty,

    /// The qualified name of each proc.
    procs: std.StringHashMapUnmanaged(Arity) = .empty,
    /// The last part of each name that a file defines.
    names: std.StringHashMapUnmanaged(void) = .empty,
    /// The literal start of each proc name with a `$` at its end.
    prefixes: std.ArrayList([]const u8) = .empty,
    /// The variables of `variable` in a class or a namespace.
    shared: std.StringHashMapUnmanaged(void) = .empty,
    /// The words of `upvar` and `uplevel`: a proc can set these names in
    /// its caller.
    lifted: std.StringHashMapUnmanaged(void) = .empty,
    /// The start of such a name that has a `$` in it.
    lifted_prefixes: std.ArrayList([]const u8) = .empty,

    /// The names that `rename`, `interp alias`, `coroutine`, and `create`
    /// make.
    made: std.StringHashMapUnmanaged(void) = .empty,

    file: File = undefined,
    /// A place of a file with its line: where `finding` counted last.
    counted: struct { of: ?[*]const u8 = null, at: usize = 0, line: usize = 1 } = .{},
    file_no: usize = 0,
    pass: enum { names, checks } = .names,
    /// A `proc $name` in the file: it can define any name.
    any_name: bool = false,

    /// `source` stops at a Ctrl-Z, and what follows is data.
    pub fn add(v: *Vet, path: []const u8, src: []const u8) Allocator.Error!void {
        try v.files.append(v.a, .{ .path = path, .src = src[0 .. std.mem.indexOfScalar(u8, src, 0x1a) orelse src.len] });
    }

    pub fn run(v: *Vet) Allocator.Error!void {
        v.pass = .names;
        for (v.files.items, 0..) |f, k| {
            v.file = f;
            v.file_no = k;
            try v.script(0, f.src.len, .{});
        }
        v.pass = .checks;
        for (v.files.items, 0..) |f, k| {
            v.file = f;
            v.file_no = k;
            v.any_name = false;
            try v.script(0, f.src.len, .{});
        }
        v.sort();
    }

    pub fn sort(v: *Vet) void {
        std.mem.sort(Finding, v.findings.items, {}, before);
    }

    fn before(_: void, x: Finding, y: Finding) bool {
        const o = std.mem.order(u8, x.file, y.file);
        if (o != .eq) return o == .lt;
        if (x.line != y.line) return x.line < y.line;
        return x.column < y.column;
    }

    fn scan(v: *Vet) Scan {
        return .{ .src = v.file.src };
    }

    fn text(v: *Vet, w: Word) []const u8 {
        return v.file.src[w.cs..w.ce];
    }

    /// The text of the word `i`, or an empty text when it has a
    /// substitution or does not exist.
    fn lit(v: *Vet, ws: []const Word, i: usize) []const u8 {
        return if (i < ws.len and ws[i].lit and !ws[i].expand) v.text(ws[i]) else "";
    }

    pub fn finding(v: *Vet, file: File, at: usize, check: Check, message: []const u8) Finding {
        const src = file.src[0..@min(at, file.src.len)];
        // The lines count on from the last finding, as most come in order.
        if (v.counted.of != file.src.ptr or v.counted.at > src.len) v.counted = .{ .of = file.src.ptr };
        v.counted.line += std.mem.count(u8, src[v.counted.at..], "\n");
        v.counted.at = src.len;
        const nl = std.mem.lastIndexOfScalar(u8, src, '\n');
        return .{
            .file = file.path,
            .line = v.counted.line,
            .column = if (nl) |k| src.len - k else src.len + 1,
            .check = check,
            .message = message,
        };
    }

    fn report(v: *Vet, at: usize, check: Check, comptime fmt: []const u8, args: anytype) Allocator.Error!void {
        if (v.pass != .checks or v.findings.items.len >= max_findings) return;
        try v.findings.append(v.a, v.finding(v.file, at, check, try std.fmt.allocPrint(v.a, fmt, args)));
    }

    fn qualify(v: *Vet, ns: []const u8, name: []const u8) Allocator.Error![]const u8 {
        if (startsWith(u8, name, "::")) return name;
        return std.fmt.allocPrint(v.a, "{s}::{s}", .{ ns, name });
    }

    // ---- The names ----

    fn defName(v: *Vet, name: []const u8) Allocator.Error!void {
        const t = tail(name);
        if (t.len > 0) try v.names.put(v.a, t, {});
    }

    fn defMade(v: *Vet, w: Word) Allocator.Error!void {
        if (!w.lit) return v.defDynamic(v.text(w));
        try v.defName(v.text(w));
        try v.made.put(v.a, tail(v.text(w)), {});
    }

    /// A name with a substitution: its literal end or start counts.
    fn defDynamic(v: *Vet, name: []const u8) Allocator.Error!void {
        const t = tail(name);
        if (t.len < name.len and plain(t)) return v.defName(t);
        const k = std.mem.indexOfAny(u8, t, "$[\\") orelse 0;
        if (k > 0) try v.prefixes.append(v.a, t[0..k]) else v.any_name = true;
    }

    fn opaqueHere(v: *Vet, at: usize, comptime fmt: []const u8, args: anytype) Allocator.Error!void {
        if (!v.whole) try v.anyCommand(at, fmt, args);
    }

    /// The program itself gives a meaning to each name, also with `whole`.
    fn anyCommand(v: *Vet, at: usize, comptime fmt: []const u8, args: anytype) Allocator.Error!void {
        if (v.opaque_at == null) v.opaque_at = v.finding(v.file, at, .command, try std.fmt.allocPrint(v.a, fmt, args));
    }

    fn arityOf(v: *Vet, params: Word) Allocator.Error!?Arity {
        if (!params.lit) return null;
        var out: Arity = .{ .least = 0, .most = 0, .file = v.file_no };
        const s = v.scan();
        var i = params.cs;
        var n: usize = 0;
        while (true) {
            while (i < params.ce and (isBlank(s.src[i]) or s.src[i] == '\n')) i += 1;
            if (i >= params.ce) break;
            const w = s.word(i, params.ce, false, 0) orelse return null;
            i = w.e;
            n += 1;
            const p = v.text(w);
            if (eql(u8, p, "args") and std.mem.trim(u8, s.src[i..params.ce], " \t\r\n").len == 0) {
                out.most = null;
                break;
            }
            const has_default = w.kind != .bare and std.mem.indexOfAny(u8, std.mem.trim(u8, p, " \t\r\n"), " \t\n") != null;
            if (!has_default) out.least = n;
            out.most = n;
        }
        return out;
    }

    fn hasPackage(v: *Vet, name: []const u8) Allocator.Error!bool {
        if (v.packages.get(name)) |has| return has;
        const has = if (v.load) |f| try f(v.ctx, v, name) else eql(u8, name, "Tcl");
        try v.packages.put(v.a, name, has);
        return has;
    }

    fn defProc(v: *Vet, key: []const u8, ar: Arity) Allocator.Error!void {
        const got = try v.procs.getOrPut(v.a, key);
        if (got.found_existing) {
            const o = got.value_ptr.*;
            if (o.least != ar.least or !std.meta.eql(o.most, ar.most)) got.value_ptr.same = false;
        } else got.value_ptr.* = ar;
    }

    /// The proc `name` for a call in this file. The files of a run can be
    /// more than one program, so a global proc of a file in another folder
    /// gives no counts, and a proc of a test can stand in for the true one.
    fn procFor(v: *Vet, name: []const u8) Allocator.Error!?Arity {
        if (v.procs.get(try std.fmt.allocPrint(v.a, "{d} {s}", .{ v.file_no, name }))) |p| return if (v.made.contains(tail(name))) null else p;
        var p = v.procs.get(name) orelse return null;
        const dir = std.fs.path.dirname;
        const same_dir = eql(u8, dir(v.files.items[p.file].path) orelse "", dir(v.file.path) orelse "");
        const global = std.mem.lastIndexOf(u8, name, "::") == 0;
        if (isTest(v.files.items[p.file].path)) return null;
        if (v.made.contains(tail(name)) or (global and (!same_dir or v.opaque_at != null))) p.same = false;
        return p;
    }

    fn collect(v: *Vet, ws: []const Word, cmd: []const u8, at: Where) Allocator.Error!void {
        const n = ws.len;
        if (eql(u8, cmd, "proc") and n == 4) {
            if (!ws[1].lit) return v.defDynamic(v.text(ws[1]));
            const name = try v.qualify(at.ns, v.text(ws[1]));
            try v.defName(name);
            if (eql(u8, name, "::unknown")) try v.anyCommand(ws[0].s, "the proc unknown finds commands at run time", .{});
            const ar = (try v.arityOf(ws[2])) orelse Arity{ .least = 0, .most = null, .file = v.file_no, .same = false };
            try v.defProc(name, ar);
            // A file calls its own proc before the one of another program.
            try v.defProc(try std.fmt.allocPrint(v.a, "{d} {s}", .{ v.file_no, name }), ar);
        } else if (oneOf(cmd, &.{ "upvar", "uplevel" })) {
            for (ws[1..]) |w| {
                const t0 = v.text(w);
                var it = tokens(t0);
                while (it.next()) |t| try v.lifted.put(v.a, t.text, {});
                // `upvar 1 v$n x` can set v1 and v2 of the caller.
                const k = std.mem.indexOfAny(u8, t0, "$[\\") orelse 0;
                if (k > 0 and simpleName(t0[0..k])) try v.lifted_prefixes.append(v.a, t0[0..k]);
            }
        } else if (eql(u8, cmd, "variable")) {
            for (ws[1..]) |w| if (w.lit) try v.shared.put(v.a, v.text(w), {});
        } else if (eql(u8, cmd, "rename") and n == 3) {
            try v.defMade(ws[2]);
            // The old name can come back with other arguments.
            if (ws[1].lit) try v.made.put(v.a, tail(v.text(ws[1])), {});
        } else if (eql(u8, cmd, "interp") and eql(u8, v.lit(ws, 1), "alias") and n >= 4) {
            try v.defMade(ws[3]);
        } else if (eql(u8, cmd, "coroutine") and n > 2) {
            try v.defMade(ws[1]);
        } else if (eql(u8, cmd, "link")) {
            for (ws[1..]) |w| {
                var it = tokens(v.text(w));
                if (it.next()) |t| try v.defName(t.text);
            }
        } else if (eql(u8, cmd, "namespace")) {
            const sub = v.lit(ws, 1);
            if (eql(u8, sub, "ensemble")) {
                try v.defName(at.ns);
                for (ws, 0..) |_, k| if (eql(u8, v.lit(ws, k), "-command") and k + 1 < n) {
                    if (ws[k + 1].lit) try v.defName(v.text(ws[k + 1])) else try v.defDynamic(v.text(ws[k + 1]));
                };
            } else if (eql(u8, sub, "unknown") and n > 2) try v.anyCommand(ws[0].s, "namespace unknown finds commands at run time", .{});
        } else if (eql(u8, cmd, "load")) {
            try v.opaqueHere(ws[0].s, "load adds the commands of a library", .{});
        } else if (eql(u8, cmd, "source") and n > 1) {
            const t = std.mem.trimEnd(u8, v.text(ws[n - 1]), "]\" ");
            for (v.files.items) |f| {
                const base = std.fs.path.basename(f.path);
                if (std.mem.endsWith(u8, t, base) and (t.len == base.len or std.mem.indexOfScalar(u8, " /\"", t[t.len - base.len - 1]) != null)) return;
            }
            try v.opaqueHere(ws[0].s, "source reads a file that is not in the list", .{});
        } else if (eql(u8, cmd, "package") and eql(u8, v.lit(ws, 1), "require") and n > 2) {
            const k: usize = if (eql(u8, v.lit(ws, 2), "-exact")) 3 else 2;
            const p = v.lit(ws, k);
            if (p.len == 0) return v.opaqueHere(ws[0].s, "package require takes its name from a variable", .{});
            if (!try v.hasPackage(p)) try v.opaqueHere(ws[0].s, "ztcl does not know the commands of the package {s}", .{p});
        }
        // `Class create name`: the name is a command. `dict create` takes a
        // key there, `chan create` a mode, and `font create` a font. The
        // name of an image comes after its type.
        if (n >= 3 and eql(u8, v.lit(ws, 1), "create") and !oneOf(cmd, &.{ "dict", "chan", "font" })) {
            const k: usize = if (eql(u8, cmd, "image")) 3 else 2;
            if (k < n) try v.defMade(ws[k]);
        }
    }

    /// The entry of the reference for a command. The first call reads the
    /// table one time and keeps the place of each name.
    fn entry(v: *Vet, name: []const u8) Allocator.Error!?[]const u8 {
        if (v.entries.count() == 0) {
            var it = reftable.entries();
            while (it.next()) |e| {
                var names = std.mem.tokenizeAny(u8, e.names, " \r");
                while (names.next()) |n| {
                    const got = try v.entries.getOrPut(v.a, n);
                    if (!got.found_existing) got.value_ptr.* = e.body;
                }
            }
        }
        return v.entries.get(if (startsWith(u8, name, "::")) name[2..] else name);
    }

    fn known(v: *Vet, name: []const u8) Allocator.Error!bool {
        const t = tail(name);
        if (v.any_name or v.names.contains(t)) return true;
        for (v.prefixes.items) |p| if (startsWith(u8, t, p)) return true;
        const bare = if (startsWith(u8, name, "::")) name[2..] else name;
        for (v.spaces.items) |p| if (startsWith(u8, bare, p) and startsWith(u8, bare[p.len..], "::")) return true;
        return v.extra.contains(bare) or (try v.entry(bare)) != null;
    }

    // ---- The walk ----

    fn script(v: *Vet, lo: usize, hi: usize, at: Where) Allocator.Error!void {
        if (at.depth > max_depth) return;
        const s = v.scan();
        var i = s.skipToCommand(lo, hi);
        while (i < hi) {
            // A delimiter with no end: the parser reports it.
            const ws = (try s.command(v.a, i, hi)) orelse return;
            if (ws.len == 0) return;
            i = s.skipToCommand(ws[ws.len - 1].e, hi);
            var here = at;
            here.result = at.result and i >= hi;
            try v.one(ws, here);
        }
    }

    fn inner(at: Where) Where {
        var w = at;
        w.depth += 1;
        return w;
    }

    /// The substitutions of `src[lo..hi]`.
    fn subst(v: *Vet, lo: usize, hi: usize, at: Where) Allocator.Error!void {
        if (at.depth > max_depth) return;
        const s = v.scan();
        var i = lo;
        while (i < hi) switch (s.src[i]) {
            '\\' => i += 2,
            '[' => {
                const e = s.bracket(i, hi, 0) orelse return;
                var w = inner(at);
                w.result = true;
                try v.script(i + 1, e - 1, w);
                i = e;
            },
            '$' => {
                const e = s.dollar(i, hi, 0) orelse return;
                var ns = i + 1;
                var ne = e;
                if (ns < e and s.src[ns] == '{') {
                    ns += 1;
                    ne -= 1;
                    if (std.mem.indexOfScalar(u8, s.src[ns..ne], '(')) |k| ne = ns + k;
                } else if (std.mem.indexOfScalar(u8, s.src[ns..e], '(')) |k| {
                    ne = ns + k;
                    try v.subst(ne + 1, e - 1, inner(at));
                }
                if (at.scope) |sc| if (ne > ns) try sc.reads.append(v.a, .{ .name = s.src[ns..ne], .at = i });
                i = @max(e, i + 1);
            },
            else => i += 1,
        };
    }

    /// The substitutions of an expression in braces. A `{...}` in it is a
    /// text with none.
    fn exprText(v: *Vet, lo: usize, hi: usize, at: Where) Allocator.Error!void {
        const s = v.scan();
        var i = lo;
        var from = lo;
        while (i < hi) switch (s.src[i]) {
            '\\' => i += 2,
            '[' => i = s.bracket(i, hi, 0) orelse return,
            '$' => i = @max(s.dollar(i, hi, 0) orelse return, i + 1),
            '"' => i = s.quoted(i, hi, 0) orelse return,
            '{' => {
                try v.subst(from, i, at);
                i = s.braced(i, hi) orelse return;
                from = i;
            },
            else => i += 1,
        };
        try v.subst(from, hi, at);
    }

    /// One word that is an expression.
    fn exprWord(v: *Vet, w: Word, at: Where, cmd: []const u8) Allocator.Error!void {
        if (w.expand) return;
        if (w.kind == .braced) return v.exprText(w.cs, w.ce, at);
        const t = v.text(w);
        if (w.lit or std.mem.indexOfAny(u8, t, "$[") == null) return;
        // One variable or one command alone gives the whole expression.
        const s = v.scan();
        const end = if (t[0] == '$') s.dollar(w.cs, w.ce, 0) else if (t[0] == '[') s.bracket(w.cs, w.ce, 0) else null;
        if (end != null and end.? == w.ce) return;
        // `expr "\$a $op \$b"` keeps the values out of the text itself.
        if (std.mem.indexOf(u8, t, "\\$") != null) return;
        try v.report(w.s, .expr, "put braces around the expression of {s}: with none, Tcl puts in the values before it reads the expression", .{cmd});
    }

    /// One word that is a script.
    fn body(v: *Vet, w: Word, at: Where) Allocator.Error!void {
        if (w.kind == .braced and !w.expand) {
            try v.script(w.cs, w.ce, inner(at));
        } else if (w.kind == .bare and w.lit and !w.expand) {
            try v.script(w.cs, w.ce, inner(at));
        } else if (at.scope) |sc| sc.dynamic = true;
    }

    fn switchList(v: *Vet, w: Word, at: Where) Allocator.Error!void {
        const s = v.scan();
        var i = w.cs;
        var k: usize = 0;
        while (true) : (k += 1) {
            while (i < w.ce and (isBlank(s.src[i]) or s.src[i] == '\n' or s.src[i] == '\\')) i += 1;
            if (i >= w.ce) return;
            const e = s.word(i, w.ce, false, 0) orelse return;
            if (k % 2 == 1 and !eql(u8, v.text(e), "-")) try v.body(e, at);
            i = @max(e.e, i + 1);
        }
    }

    /// Walks the scripts and the expressions of a control command. Gives
    /// false for another command.
    fn control(v: *Vet, cmd: []const u8, ws: []const Word, at: Where) Allocator.Error!bool {
        const n = ws.len;
        for (ws) |w| if (w.expand) return false;
        var plain_at = at;
        plain_at.result = false;
        if (eql(u8, cmd, "if")) {
            var i: usize = 1;
            while (i < n) {
                try v.exprWord(ws[i], at, "if");
                i += 1;
                if (eql(u8, v.lit(ws, i), "then")) i += 1;
                if (i < n) try v.body(ws[i], at);
                i += 1;
                if (eql(u8, v.lit(ws, i), "elseif")) {
                    i += 1;
                    continue;
                }
                if (eql(u8, v.lit(ws, i), "else")) i += 1;
                if (i < n) try v.body(ws[i], at);
                break;
            }
        } else if (eql(u8, cmd, "while") and n == 3) {
            try v.exprWord(ws[1], at, "while");
            try v.body(ws[2], plain_at);
        } else if (eql(u8, cmd, "for") and n == 5) {
            try v.body(ws[1], plain_at);
            try v.exprWord(ws[2], at, "for");
            try v.body(ws[3], plain_at);
            try v.body(ws[4], plain_at);
        } else if (oneOf(cmd, &.{ "foreach", "lmap" }) and n >= 4) {
            var in = plain_at;
            in.result = cmd[0] == 'l';
            try v.body(ws[n - 1], in);
        } else if (eql(u8, cmd, "catch") and n >= 2) {
            var in = at;
            // A `[catch ...]` gives its code to somebody, who can see
            // the 2 of a return.
            in.in_catch = n < 4 and !at.result;
            in.result = n > 2;
            try v.body(ws[1], in);
        } else if (eql(u8, cmd, "time") and n >= 2) {
            try v.body(ws[1], plain_at);
        } else if (eql(u8, cmd, "eval") and n == 2) {
            try v.body(ws[1], at);
        } else if (eql(u8, cmd, "try") and n >= 2) {
            try v.body(ws[1], at);
            var i: usize = 2;
            while (i < n) {
                if (oneOf(v.lit(ws, i), &.{ "on", "trap" })) {
                    if (i + 3 < n and !eql(u8, v.lit(ws, i + 3), "-")) try v.body(ws[i + 3], at);
                    i += 4;
                } else {
                    if (i + 1 < n) try v.body(ws[i + 1], plain_at);
                    i += 2;
                }
            }
        } else if (eql(u8, cmd, "dict") and n == 5 and oneOf(v.lit(ws, 1), &.{ "for", "map" })) {
            // The last result of the body is the new value of `dict map`.
            var in = plain_at;
            in.result = eql(u8, v.lit(ws, 1), "map");
            try v.body(ws[4], in);
        } else if (eql(u8, cmd, "switch")) {
            var i: usize = 1;
            while (i < n) {
                const t = v.lit(ws, i);
                if (t.len < 2 or t[0] != '-') break;
                i += if (oneOf(t, &.{ "-matchvar", "-indexvar" })) 2 else 1;
                if (eql(u8, t, "--")) break;
            }
            i += 1;
            if (i >= n) return true;
            if (i + 1 == n) {
                if (ws[i].kind == .braced) try v.switchList(ws[i], at);
            } else while (i + 1 < n) : (i += 2) {
                if (!eql(u8, v.lit(ws, i + 1), "-")) try v.body(ws[i + 1], at);
            }
        } else return false;
        return true;
    }

    /// The body of a proc or a method.
    fn procBody(v: *Vet, params: Word, w: Word, ns: []const u8, method: bool, inherits: bool, depth: u32) Allocator.Error!void {
        if (w.kind != .braced) return;
        var sc: Scope = .{ .lo = w.cs, .hi = w.ce, .params = v.text(params), .method = method, .inherits = inherits };
        if (!params.lit) sc.dynamic = true;
        try v.script(w.cs, w.ce, .{ .ns = ns, .scope = &sc, .depth = depth + 1, .result = true });
        if (v.pass == .checks) try v.variables(&sc);
    }

    fn classBody(v: *Vet, lo: usize, hi: usize, at: Where) Allocator.Error!void {
        if (at.depth > max_depth) return;
        const s = v.scan();
        var inherits = false;
        for ([_]bool{ true, false }) |look| {
            var i = s.skipToCommand(lo, hi);
            while (i < hi) {
                const ws = (try s.command(v.a, i, hi)) orelse return;
                if (ws.len == 0) return;
                i = s.skipToCommand(ws[ws.len - 1].e, hi);
                if (look) {
                    if (oneOf(v.lit(ws, 0), &.{ "superclass", "mixin" })) inherits = true;
                } else try v.classCommand(ws, at, inherits);
            }
        }
    }

    fn classCommand(v: *Vet, all: []const Word, at: Where, inherits: bool) Allocator.Error!void {
        var ws = all;
        while (ws.len > 1 and oneOf(v.lit(ws, 0), &.{ "private", "self" })) ws = ws[1..];
        const cmd = v.lit(ws, 0);
        const n = ws.len;
        if (oneOf(cmd, &.{ "method", "classmethod" }) and n >= 4) {
            try v.procBody(ws[n - 2], ws[n - 1], at.ns, true, inherits, at.depth);
        } else if (eql(u8, cmd, "constructor") and n == 3) {
            try v.procBody(ws[1], ws[2], at.ns, true, inherits, at.depth);
        } else if (eql(u8, cmd, "destructor") and n == 2) {
            const none: Word = .{ .s = 0, .e = 0, .cs = 0, .ce = 0, .kind = .bare, .lit = true };
            try v.procBody(none, ws[1], at.ns, true, inherits, at.depth);
        } else if (eql(u8, cmd, "variable") and v.pass == .names) {
            for (ws[1..]) |w| if (w.lit) try v.shared.put(v.a, v.text(w), {});
        } else if (n == 1 and ws[0].kind == .braced) try v.classBody(ws[0].cs, ws[0].ce, inner(at));
    }

    /// One command.
    fn one(v: *Vet, ws: []const Word, at: Where) Allocator.Error!void {
        for (ws) |w| if (w.kind != .braced and !w.lit) {
            var in = at;
            in.in_catch = false;
            try v.subst(w.cs, w.ce, in);
        };
        if (!ws[0].lit or ws[0].expand) return;
        const full = v.text(ws[0]);
        const cmd = if (startsWith(u8, full, "::")) full[2..] else full;
        const n = ws.len;
        if (v.pass == .names) try v.collect(ws, cmd, at);
        if (v.pass == .checks) try v.call(ws, full, at);
        if (at.scope) |sc| try v.scopeUse(sc, cmd, ws, at);

        if (eql(u8, cmd, "proc") and n == 4) {
            if (v.pass == .checks and !ws[1].lit) {
                const t = tail(v.text(ws[1]));
                if (std.mem.indexOfAny(u8, t, "$[\\") == 0) v.any_name = true;
            }
            const q = try v.qualify(at.ns, v.text(ws[1]));
            const k = std.mem.lastIndexOf(u8, q, "::") orelse 0;
            return v.procBody(ws[2], ws[3], q[0..k], false, false, at.depth);
        }
        if (eql(u8, cmd, "namespace") and n == 4 and eql(u8, v.lit(ws, 1), "eval")) {
            if (ws[3].kind != .braced) return;
            const ns = if (ws[2].lit) try v.qualify(at.ns, v.text(ws[2])) else at.ns;
            return v.script(ws[3].cs, ws[3].ce, .{ .ns = if (eql(u8, ns, "::")) "" else ns, .depth = at.depth + 1 });
        }
        if (eql(u8, v.lit(ws, 1), "create") and n == 4 and oneOf(cmd, &.{ "oo::class", "oo::abstract", "oo::singleton", "oo::configurable" })) {
            if (ws[3].kind == .braced) try v.classBody(ws[3].cs, ws[3].ce, inner(at));
            return;
        }
        if (oneOf(cmd, &.{ "oo::define", "oo::objdefine" }) and n >= 3) {
            // The class can have variables that this place does not show.
            if (n == 3 and ws[2].kind == .braced) return v.classBody(ws[2].cs, ws[2].ce, inner(at));
            return v.classCommand(ws[2..], at, true);
        }
        if (eql(u8, cmd, "expr") and n >= 2) {
            if (n == 2) return v.exprWord(ws[1], at, "expr");
            for (ws[1..]) |w| if (!w.lit and !w.expand) {
                return v.report(ws[1].s, .expr, "put braces around the expression of expr: with none, Tcl puts in the values before it reads the expression", .{});
            };
            return;
        }
        if (eql(u8, cmd, "return") and at.in_catch and at.scope != null) {
            const opt = v.lit(ws, 1);
            if (!startsWith(u8, opt, "-") and !(n > 1 and !ws[1].lit and n > 2)) try v.report(ws[0].s, .@"return", "catch catches this return, and the proc goes on after the catch", .{});
        }
        _ = try v.control(cmd, ws, at);
    }

    const in_methods = [_][]const u8{ "my", "next", "nextto", "self", "link", "callback", "mymethod", "classvariable", "myclass" };

    /// The checks of the name and of the count of arguments.
    fn call(v: *Vet, ws: []const Word, full: []const u8, at: Where) Allocator.Error!void {
        if (full.len == 0) return;
        const args = ws.len - 1;
        var expands = false;
        var loose = false;
        for (ws[1..]) |w| {
            if (w.expand) expands = true;
            if (!w.lit or startsWith(u8, v.text(w), "-")) loose = true;
        }
        if (at.scope) |sc| if (sc.method and oneOf(full, &in_methods)) return;
        // The proc that the name finds: in the namespace, then global.
        const found = (try v.procFor(try v.qualify(at.ns, full))) orelse try v.procFor(try v.qualify("", full));
        if (found) |p| {
            if (!p.same or expands) return;
            if (args < p.least or (p.most != null and args > p.most.?)) try v.report(ws[0].s, .args, "{s} takes {s}, and this call has {d}", .{ full, try v.amount(p.least, p.most), args });
            return;
        }
        if (!try v.known(full)) {
            if (v.opaque_at == null) return v.report(ws[0].s, .command, "unknown command {s}", .{full});
            v.unchecked += 1;
            if (!(try v.unchecked_seen.getOrPut(v.a, full)).found_existing) try v.unchecked_names.append(v.a, full);
            return;
        }
        if (expands or v.any_name or v.names.contains(tail(full))) return;
        // A file that nobody sees here can have a proc of this name in the
        // namespace.
        if (v.opaque_at != null and at.ns.len > 0) return;
        const ent = (try v.entry(full)) orelse return;
        // A subcommand has its own line in the table.
        if (args > 0) if (reftable.findSub(ent, v.lit(ws, 1))) |_| {
            var l = reftable.lines(ent, "sub");
            var shown: []const u8 = "";
            while (l.next()) |line| if (eql(u8, reftable.subName(line) orelse "", v.lit(ws, 1))) {
                if (shown.len == 0) shown = reftable.syntax(line);
                if (fits(reftable.syntax(line), 2, args - 1, loose)) return;
            };
            return v.report(ws[0].s, .args, "wrong count of arguments: {s}", .{shown});
        };
        var l = reftable.lines(ent, "syn");
        var shown: []const u8 = "";
        while (l.next()) |line| {
            // The entry of an alias has the synopsis of another command.
            const sp = std.mem.indexOfScalar(u8, line, ' ') orelse line.len;
            if (!eql(u8, line[0..sp], if (startsWith(u8, full, "::")) full[2..] else full)) return;
            if (shown.len == 0) shown = line;
            if (fits(line, 1, args, loose)) return;
        }
        if (shown.len > 0) try v.report(ws[0].s, .args, "wrong count of arguments: {s}", .{shown});
    }

    fn amount(v: *Vet, least: usize, most: ?usize) Allocator.Error![]const u8 {
        const m = most orelse return std.fmt.allocPrint(v.a, "{d} or more arguments", .{least});
        if (m == 0) return "no arguments";
        if (m == least) return std.fmt.allocPrint(v.a, "{d} argument{s}", .{ m, if (m == 1) "" else "s" });
        return std.fmt.allocPrint(v.a, "{d} to {d} arguments", .{ least, m });
    }

    // ---- The variables of a proc ----

    fn scopeUse(v: *Vet, sc: *Scope, cmd: []const u8, ws: []const Word, at: Where) Allocator.Error!void {
        const n = ws.len;
        if (eql(u8, cmd, "set") and n >= 2) {
            if (!ws[1].lit or ws[1].expand) {
                // `set a($i) 1` shows its name, and `set $n 1` does not.
                const t = v.text(ws[1]);
                const k = std.mem.indexOfAny(u8, t, "$[\\(") orelse 0;
                if (t.len == 0 or t[k] != '(') sc.dynamic = true;
                return;
            }
            const u: VarUse = .{ .name = v.text(ws[1]), .at = ws[1].cs };
            if (n == 2) try sc.set_reads.append(v.a, u);
            if (n == 3 and !at.result) try sc.sets.append(v.a, u);
            return;
        }
        // Commands that can make or read a variable with a name that the
        // text does not have.
        if (oneOf(cmd, &.{ "eval", "subst", "source", "uplevel", "tailcall", "yieldto", "apply", "vwait" }) or
            (eql(u8, cmd, "dict") and eql(u8, v.lit(ws, 1), "with")) or
            (eql(u8, cmd, "info") and oneOf(v.lit(ws, 1), &.{ "locals", "vars", "frame" })))
        {
            if (!(eql(u8, cmd, "eval") and n == 2 and ws[1].kind == .braced)) sc.dynamic = true;
            return;
        }
        if (oneOf(cmd, &.{ "variable", "global", "upvar", "append", "lappend", "incr", "lset", "lassign", "foreach", "lmap", "array", "gets", "regexp", "regsub", "scan", "binary", "catch", "unset", "namespace" })) {
            const from: usize = if (oneOf(cmd, &.{ "array", "gets", "lassign", "catch", "scan" })) 2 else 1;
            const to: usize = if (oneOf(cmd, &.{ "append", "lappend", "incr", "lset", "unset" })) 2 else n;
            if (oneOf(cmd, &.{ "foreach", "lmap" })) {
                var k: usize = 1;
                while (k + 2 < n) : (k += 2) if (!ws[k].lit or ws[k].expand) {
                    sc.dynamic = true;
                };
                return;
            }
            if (from < n) for (ws[from..@min(to, n)]) |w| {
                if (w.expand) sc.dynamic = true;
                if (w.lit) continue;
                const t = v.text(w);
                // The pattern and the text of regexp are no names.
                if (oneOf(cmd, &.{ "regexp", "regsub", "scan", "binary", "array", "gets" }) and w.s != ws[n - 1].s) continue;
                if (std.mem.indexOfScalar(u8, t, '(')) |k| if (plain(t[0..k])) continue;
                sc.dynamic = true;
            };
        }
    }

    const Token = struct { text: []const u8, at: usize };
    const Tokens = struct {
        src: []const u8,
        i: usize = 0,

        fn next(t: *Tokens) ?Token {
            while (t.i < t.src.len and !isName(t.src[t.i])) t.i += 1;
            if (t.i >= t.src.len) return null;
            const s = t.i;
            while (t.i < t.src.len and isName(t.src[t.i])) t.i += 1;
            return .{ .text = t.src[s..t.i], .at = s };
        }
    };

    fn tokens(src: []const u8) Tokens {
        return .{ .src = src };
    }

    const Offsets = std.AutoHashMapUnmanaged(usize, void);

    /// The places of `list` as a set: `variables` asks for each word of a proc.
    fn offsets(a: Allocator, list: []const VarUse) Allocator.Error!Offsets {
        var set: Offsets = .empty;
        for (list) |u| try set.put(a, u.at, {});
        return set;
    }

    fn isLifted(v: *Vet, name: []const u8) bool {
        for (v.lifted_prefixes.items) |p| if (startsWith(u8, name, p)) return true;
        return v.lifted.contains(name);
    }

    fn variables(v: *Vet, sc: *Scope) Allocator.Error!void {
        if (sc.dynamic or sc.inherits) return;
        const src = v.file.src;
        // For each name: a place that can set it, and a place that is not
        // the target of a `set`.
        var writes: std.StringHashMapUnmanaged(void) = .empty;
        var others: std.StringHashMapUnmanaged(void) = .empty;
        const set_reads = try offsets(v.a, sc.set_reads.items);
        const sets = try offsets(v.a, sc.sets.items);
        var it = tokens(src[sc.lo..sc.hi]);
        while (it.next()) |t| {
            const at = sc.lo + t.at;
            const is_read = (at > 0 and src[at - 1] == '$') or (at > 1 and src[at - 1] == '{' and src[at - 2] == '$');
            if (!is_read and !set_reads.contains(at)) try writes.put(v.a, t.text, {});
            if (is_read or !sets.contains(at)) try others.put(v.a, t.text, {});
        }
        var ps = tokens(sc.params);
        while (ps.next()) |t| {
            try writes.put(v.a, t.text, {});
            try others.put(v.a, t.text, {});
        }
        var told: std.StringHashMapUnmanaged(void) = .empty;
        for ([_][]const VarUse{ sc.reads.items, sc.set_reads.items }) |list| for (list) |u| {
            if (!simpleName(u.name) or writes.contains(u.name) or v.isLifted(u.name)) continue;
            if (sc.method and v.shared.contains(u.name)) continue;
            if ((try told.getOrPut(v.a, u.name)).found_existing) continue;
            try v.report(u.at, .unset, "nothing in this proc sets the variable {s}", .{u.name});
        };
        for (sc.sets.items) |u| {
            if (!simpleName(u.name) or others.contains(u.name) or v.lifted.contains(u.name)) continue;
            if (sc.method and v.shared.contains(u.name)) continue;
            if ((try told.getOrPut(v.a, u.name)).found_existing) continue;
            try v.report(u.at, .unused, "nothing in this proc reads the variable {s}", .{u.name});
        }
    }
};
