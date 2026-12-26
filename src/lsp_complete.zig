//! Completion and signature help of `ztcl lsp`.
//!
//! `cursorAt` finds the command at the cursor. It reads the text from its
//! start and keeps a stack of the open braces, brackets, and quotes, so
//! it works in a file that is not complete, as a file is while a person
//! types. A closing brace ends each bracket and quote that opened after
//! its open brace, so a missing `]` or `"` does no harm past its block.
//! The stack also gives the namespace and the proc around the cursor.
//!
//! The commands, subcommands, and options come from the table of the
//! reference that the shell uses (`shell/reftable.zig`), and the place of
//! the argument from the usage line of the shell (`shell/usage.zig`). The
//! procs come from the index of the open files and of the workspace. No
//! code of a file runs.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Allocator = std.mem.Allocator;
const json = std.json;
const lsp = @import("lsp.zig");
const reftable = @import("shell/reftable.zig");
const usage = @import("shell/usage.zig");

/// The most items of one answer. With more, the list says that it is not
/// complete, and the editor asks again after the next letter.
const max_items: usize = 500;
/// The words of a command that the scanner keeps.
const max_words: usize = 256;

const Span = struct { s: usize, e: usize };

const Frame = struct {
    kind: enum { top, brace, bracket, quote },
    /// The complete words of the last command of the frame.
    words: std.ArrayList(Span) = .empty,
    /// The start of the open word.
    word: ?usize = null,
    /// The open braces inside a quote.
    inner: usize = 0,
    /// The offset after the character that opens the frame.
    from: usize = 0,

    fn endWord(f: *Frame, a: Allocator, i: usize) !void {
        if (f.word) |w| if (f.words.items.len < max_words) try f.words.append(a, .{ .s = w, .e = i });
        f.word = null;
    }

    fn endCommand(f: *Frame) void {
        f.words.clearRetainingCapacity();
        f.word = null;
    }
};

pub const Cursor = struct {
    /// The complete words of the command before the word at the cursor.
    words: []const []const u8 = &.{},
    /// The start of the word at the cursor.
    start: usize,
    /// The cursor is in a comment.
    comment: bool = false,
    /// The cursor is in a word with quotes.
    quoted: bool = false,
    /// The namespace around the cursor, such as `::a::b`, or empty.
    ns: []const u8 = "",
    /// The parameters and the start of the body of the proc or method
    /// around the cursor.
    params: ?[]const u8 = null,
    body: usize = 0,
};

const Stack = struct {
    a: Allocator,
    frames: std.ArrayList(Frame) = .empty,
    /// The frames in use. The others keep their memory.
    n: usize = 0,
    braces: usize = 0,

    fn top(st: *Stack) *Frame {
        return &st.frames.items[st.n - 1];
    }

    fn push(st: *Stack, kind: @FieldType(Frame, "kind"), from: usize) !void {
        if (st.n == st.frames.items.len) try st.frames.append(st.a, .{ .kind = kind });
        st.n += 1;
        const f = st.top();
        f.endCommand();
        f.kind = kind;
        f.inner = 0;
        f.from = from;
        if (kind == .brace) st.braces += 1;
    }

    /// Ends the frames up to the last open brace.
    fn closeBrace(st: *Stack) void {
        while (st.n > 1) {
            const kind = st.top().kind;
            st.n -= 1;
            if (kind == .brace) {
                st.braces -= 1;
                return;
            }
        }
    }
};

fn isBlank(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\r';
}

/// The command at the byte `off` of `src`. The words are slices of `src`.
pub fn cursorAt(a: Allocator, src: []const u8, off0: usize) !Cursor {
    const off = @min(off0, src.len);
    var st: Stack = .{ .a = a };
    try st.push(.top, 0);
    var i: usize = 0;
    while (i < off) {
        const f = st.top();
        const c = src[i];
        if (c == '\\') {
            var j = i + 1;
            if (j < off and src[j] == '\r') j += 1;
            // A backslash at the end of a line is a blank.
            if (f.kind != .quote and j < off and src[j] == '\n') {
                try f.endWord(a, i);
            } else {
                if (f.word == null) f.word = i;
                j = i + 1;
            }
            i = @min(j + 1, off);
            continue;
        }
        if (c == '{' and st.braces > 0 and f.kind == .quote) {
            f.inner += 1;
        } else if (c == '}' and st.braces > 0) {
            if (f.kind == .quote and f.inner > 0) f.inner -= 1 else st.closeBrace();
        } else if (c == '[') {
            if (f.word == null) f.word = i;
            try st.push(.bracket, i + 1);
        } else if (f.kind == .quote) {
            if (c == '"') st.n -= 1;
        } else if (c == '\n' or c == ';') {
            f.endCommand();
        } else if (isBlank(c)) {
            try f.endWord(a, i);
        } else if (c == ']' and f.kind == .bracket) {
            st.n -= 1;
        } else if (c == '#' and f.word == null and f.words.items.len == 0) {
            while (i < off and src[i] != '\n') i += if (src[i] == '\\') 2 else 1;
            if (i >= off) return .{ .start = off, .comment = true };
            continue;
        } else if (c == '"' and f.word == null) {
            f.word = i;
            try st.push(.quote, i + 1);
        } else if (c == '{' and i > 0 and src[i - 1] == '$') {
            // `${name}`.
            const e = std.mem.findScalarPos(u8, src[0..off], i, '}') orelse off;
            i = @min(e + 1, off);
            continue;
        } else if (c == '{' and (f.word == null or st.braces > 0)) {
            if (f.word == null) f.word = i;
            try st.push(.brace, i + 1);
        } else if (f.word == null) f.word = i;
        i += 1;
    }

    var out: Cursor = .{ .start = off, .quoted = st.top().kind == .quote };
    const f = if (out.quoted) &st.frames.items[st.n - 2] else st.top();
    out.start = f.word orelse off;
    const words = try a.alloc([]const u8, f.words.items.len);
    for (words, f.words.items) |*w, sp| w.* = src[sp.s..sp.e];
    out.words = words;
    // The blocks around the cursor, from the outer one in.
    for (st.frames.items[0..st.n -| 1], 1..) |*p, k| {
        const inner = &st.frames.items[k];
        if (inner.kind != .brace) continue;
        const w = p.words.items;
        if (w.len == 0) continue;
        const cmd = trimNs(src[w[0].s..w[0].e]);
        if (w.len == 3 and std.mem.eql(u8, cmd, "namespace") and std.mem.eql(u8, src[w[1].s..w[1].e], "eval")) {
            const name = src[w[2].s..w[2].e];
            out.ns = if (std.mem.startsWith(u8, name, "::")) name else try std.fmt.allocPrint(a, "{s}::{s}", .{ out.ns, name });
            if (std.mem.eql(u8, out.ns, "::")) out.ns = "";
            out.params = null;
        } else if ((w.len == 3 and (std.mem.eql(u8, cmd, "proc") or std.mem.eql(u8, cmd, "method"))) or
            (w.len == 2 and std.mem.eql(u8, cmd, "constructor")))
        {
            out.params = src[w[w.len - 1].s..w[w.len - 1].e];
            out.body = inner.from;
        }
    }
    return out;
}

fn trimNs(name: []const u8) []const u8 {
    return if (std.mem.startsWith(u8, name, "::")) name[2..] else name;
}

// ---- Completion ----

const Edit = struct { range: lsp.Rng, newText: []const u8 };
const Item = struct {
    label: []const u8,
    kind: u8,
    detail: ?[]const u8 = null,
    documentation: ?[]const u8 = null,
    textEdit: Edit,
};
/// The kinds of the protocol.
const kind_method = 2;
const kind_function = 3;
const kind_variable = 6;
const kind_property = 10;

const Items = struct {
    a: Allocator,
    range: lsp.Rng,
    prefix: []const u8,
    seen: std.StringHashMapUnmanaged(void) = .empty,
    list: std.ArrayList(Item) = .empty,
    /// More items match than the answer has.
    more: bool = false,

    fn add(o: *Items, label: []const u8, kind: u8, detail: ?[]const u8, doc: []const u8) !void {
        if (label.len == 0 or !std.mem.startsWith(u8, label, o.prefix)) return;
        if (o.list.items.len >= max_items) {
            o.more = true;
            return;
        }
        if ((try o.seen.getOrPut(o.a, label)).found_existing) return;
        try o.list.append(o.a, .{
            .label = label,
            .kind = kind,
            .detail = detail,
            .documentation = if (doc.len > 0) doc else null,
            .textEdit = .{ .range = o.range, .newText = label },
        });
    }
};

/// `textDocument/completion`.
pub fn onCompletion(s: *lsp.Server, a: Allocator, params: ?json.ObjectMap) !lsp.Server.Reply {
    const at = lsp.Server.atOf(params) orelse return lsp.Server.bad("no position");
    const f = (try s.indexFor(a, at.uri)) orelse return .{ .ok = "null" };
    const text = f.text orelse return .{ .ok = "null" };
    const off = lsp.offsetAt(text, at.line, at.character);
    const cur = try cursorAt(a, text, off);
    if (cur.comment) return .{ .ok = "null" };
    var out: Items = .{ .a = a, .range = undefined, .prefix = "" };
    const lines = try lsp.Lines.init(a, text);
    if (dollarBefore(text, off)) |from| {
        out.range = lines.rng(from, off);
        out.prefix = text[from..off];
        try variables(&out, f.idx.syms, text, cur, from);
    } else if (!cur.quoted) {
        out.range = lines.rng(cur.start, off);
        out.prefix = text[cur.start..off];
        // A space opens a list for a subcommand, and not at the start of
        // a command: each line starts with spaces.
        const typed = if (lsp.objOf(params, "context")) |c| lsp.strOf(c, "triggerCharacter") else null;
        if (cur.words.len == 0) {
            if (typed == null or out.prefix.len > 0) try commands(s, &out, cur.ns);
        } else try arguments(s, &out, cur);
    }
    return .{ .ok = try json.Stringify.valueAlloc(a, .{ .isIncomplete = out.more, .items = out.list.items }, .{ .emit_null_optional_fields = false }) };
}

/// The start of the name after the `$` or `${` before `off`, or null when
/// the text there is no variable.
fn dollarBefore(text: []const u8, off: usize) ?usize {
    var i = off;
    while (i > 0 and lsp.isWordByte(text[i - 1])) i -= 1;
    var d = i;
    if (d > 0 and text[d - 1] == '{') d -= 1;
    if (d == 0 or text[d - 1] != '$') return null;
    var slashes: usize = 0;
    while (slashes < d - 1 and text[d - 2 - slashes] == '\\') slashes += 1;
    return if (slashes % 2 == 1) null else i;
}

fn commands(s: *lsp.Server, out: *Items, ns: []const u8) !void {
    // The first item with a name stays: a proc of an open file hides the
    // built-in command, and the built-in command hides a proc of another
    // file, which can be a test with a `puts` of its own.
    var di = s.docs.iterator();
    while (di.next()) |e| try procs(out, e.value_ptr.index.syms, ns);
    try builtins(out);
    var wi = s.ws.iterator();
    while (wi.next()) |e| {
        if (s.docs.contains(e.key_ptr.*)) continue;
        if (s.expired()) {
            out.more = true;
            break;
        }
        try procs(out, e.value_ptr.index.syms, ns);
    }
}

fn builtins(out: *Items) !void {
    const absolute = std.mem.startsWith(u8, out.prefix, "::");
    var it = reftable.entries();
    while (it.next()) |e| {
        var syn = reftable.lines(e.body, "syn");
        var does = reftable.lines(e.body, "does");
        const doc = if (does.next()) |d| reftable.firstSentence(d) else "";
        const name = if (absolute) try std.fmt.allocPrint(out.a, "::{s}", .{e.name}) else e.name;
        try out.add(name, kind_function, syn.next(), doc);
    }
}

fn procs(out: *Items, syms: []const lsp.Sym, ns: []const u8) !void {
    for (syms) |*sym| {
        if (sym.kind != .function and sym.kind != .class) continue;
        const q = sym.qname;
        const name = if (std.mem.startsWith(u8, out.prefix, "::"))
            q
        else if (ns.len > 0 and q.len > ns.len + 2 and std.mem.startsWith(u8, q, ns) and std.mem.startsWith(u8, q[ns.len..], "::"))
            q[ns.len + 2 ..]
        else
            trimNs(q);
        try out.add(name, kind_function, sym.sig, sym.doc);
    }
}

/// The proc that the command word `name` calls, or null. A global proc
/// of a file that is not open does not hide a built-in command.
fn procOf(s: *lsp.Server, a: Allocator, name: []const u8, ns: []const u8) !?*const lsp.Sym {
    const chain: []const []const u8 = if (ns.len > 0) &.{ns} else &.{};
    const hits = try s.lookup(a, .{ .name = name, .chain = chain }, true);
    if (hits.len == 0) return null;
    const sym = hits[0].sym;
    if (std.mem.findPos(u8, sym.qname, 2, "::") == null and reftable.entry(sym.qname) != null) {
        for (hits) |h| {
            const path = (try lsp.uriToPath(a, h.uri)) orelse continue;
            if (s.docs.contains(path)) return h.sym;
        }
        return null;
    }
    return sym;
}

/// The subcommands and the options of a built-in command.
fn arguments(s: *lsp.Server, out: *Items, cur: Cursor) !void {
    const cmd = cur.words[0];
    const body = reftable.entry(cmd) orelse return;
    if (try procOf(s, out.a, cmd, cur.ns) != null) return;
    if (out.prefix.len > 0 and out.prefix[0] == '-') {
        var l = reftable.lines(body, "opt");
        while (l.next()) |line| try out.add(reftable.optName(line) orelse continue, kind_property, reftable.syntax(line), describe(line));
        if (cur.words.len < 2) return;
        // The options in the syntax of the subcommand.
        l = reftable.lines(body, "sub");
        while (l.next()) |line| {
            if (!std.mem.eql(u8, reftable.subName(line) orelse continue, cur.words[1])) continue;
            const syn = reftable.syntax(line);
            var words = std.mem.tokenizeAny(u8, syn, " ?");
            while (words.next()) |w| if (w[0] == '-') try out.add(w, kind_property, syn, describe(line));
        }
        return;
    }
    if (cur.words.len != 1) return;
    var l = reftable.lines(body, "sub");
    while (l.next()) |line| try out.add(reftable.subName(line) orelse continue, kind_method, reftable.syntax(line), describe(line));
}

/// The text of a `sub` or `opt` line after its syntax.
fn describe(line: []const u8) []const u8 {
    const n = reftable.syntax(line).len + 3;
    return if (n <= line.len) line[n..] else "";
}

/// The variables that the text names before the cursor: in the body of
/// the proc around the cursor with its parameters, or in the text of the
/// file that is in no proc.
fn variables(out: *Items, syms: []const lsp.Sym, text: []const u8, cur: Cursor, name_start: usize) !void {
    if (cur.params) |p| {
        var it: Params = .{ .text = p };
        while (it.next()) |x| try out.add(x.name, kind_variable, null, "");
        return names(out, text[cur.body..@max(cur.body, name_start)]);
    }
    var i: usize = 0;
    for (syms) |sym| {
        if (sym.kind != .function and sym.kind != .class and sym.kind != .method) continue;
        if (sym.off_s < i or sym.off_e > name_start) continue;
        try names(out, text[i..sym.off_s]);
        i = sym.off_e;
    }
    try names(out, text[i..@max(i, name_start)]);
}

/// The commands with the name of a variable as their first argument.
const setters: std.StaticStringMap(void) = .initComptime(.{
    .{"set"}, .{"variable"}, .{"global"}, .{"incr"}, .{"append"}, .{"lappend"}, .{"foreach"},
});

fn names(out: *Items, text: []const u8) !void {
    var i: usize = 0;
    while (i < text.len) {
        const c = text[i];
        if (c == '$') {
            i += 1;
            if (i < text.len and text[i] == '{') i += 1;
            const from = i;
            while (i < text.len and lsp.isWordByte(text[i])) i += 1;
            try out.add(std.mem.trimEnd(u8, text[from..i], ":"), kind_variable, null, "");
        } else if (lsp.isWordByte(c)) {
            const from = i;
            while (i < text.len and lsp.isWordByte(text[i])) i += 1;
            if (!setters.has(trimNs(text[from..i]))) continue;
            while (i < text.len and isBlank(text[i])) i += 1;
            const s = i;
            while (i < text.len and lsp.isWordByte(text[i])) i += 1;
            if (i > s and !std.ascii.isDigit(text[s])) try out.add(text[s..i], kind_variable, null, "");
        } else i += 1;
    }
}

/// The parameters of a proc: `{a {b 1} args}`.
const Params = struct {
    text: []const u8,
    i: usize = 0,

    const Param = struct { name: []const u8, optional: bool };

    fn next(p: *Params) ?Param {
        const t = p.text;
        if (p.i == 0 and t.len > 0 and t[0] == '{') p.i = 1;
        while (p.i < t.len and (isBlank(t[p.i]) or t[p.i] == '\n')) p.i += 1;
        if (p.i >= t.len or t[p.i] == '}') return null;
        const optional = t[p.i] == '{';
        if (optional) p.i += 1;
        while (p.i < t.len and (isBlank(t[p.i]) or t[p.i] == '\n')) p.i += 1;
        const from = p.i;
        while (p.i < t.len and !isBlank(t[p.i]) and t[p.i] != '\n' and t[p.i] != '}') p.i += 1;
        const name = t[from..p.i];
        if (optional) {
            // To the brace that ends the default value.
            var depth: usize = 1;
            while (p.i < t.len and depth > 0) : (p.i += 1) switch (t[p.i]) {
                '{' => depth += 1,
                '}' => depth -= 1,
                else => {},
            };
        }
        return .{ .name = name, .optional = optional };
    }
};

// ---- Signature help ----

const Parameter = struct { label: [2]u32 };
const Signature = struct {
    label: []const u8,
    documentation: ?[]const u8 = null,
    parameters: []const Parameter,
    activeParameter: ?u32 = null,
};

/// `textDocument/signatureHelp`: the synopsis of the command at the
/// cursor, with the argument at the cursor marked.
pub fn onSignatureHelp(s: *lsp.Server, a: Allocator, params: ?json.ObjectMap) !lsp.Server.Reply {
    const none: lsp.Server.Reply = .{ .ok = "null" };
    const at = lsp.Server.atOf(params) orelse return lsp.Server.bad("no position");
    const f = (try s.indexFor(a, at.uri)) orelse return none;
    const text = f.text orelse return none;
    const off = lsp.offsetAt(text, at.line, at.character);
    const cur = try cursorAt(a, text, off);
    if (cur.comment or cur.words.len == 0) return none;
    const word = text[cur.start..off];
    var sigs: std.ArrayList(Signature) = .empty;
    var active: usize = 0;
    if (try procOf(s, a, cur.words[0], cur.ns)) |sym| {
        const label = try procSyntax(a, cur.words[0], sym);
        const syn = usage.parse(label, 1);
        const p = usage.place(&syn, &.{}, cur.words[1..], word);
        try sigs.append(a, try signature(a, label, &syn, p.slot, sym.doc));
    } else if (reftable.entry(cur.words[0])) |body| {
        var opts: std.ArrayList(usage.Opt) = .empty;
        var l = reftable.lines(body, "opt");
        while (l.next()) |line| {
            const name = reftable.optName(line) orelse continue;
            try opts.append(a, .{ .name = name, .value = reftable.syntax(line).len > name.len });
        }
        var best: usize = 0;
        // The lines of the subcommand, or else each synopsis.
        if (cur.words.len > 1) {
            l = reftable.lines(body, "sub");
            while (l.next()) |line| {
                if (!std.mem.eql(u8, reftable.subName(line) orelse continue, cur.words[1])) continue;
                try addSignature(a, &sigs, &active, &best, reftable.syntax(line), 2, opts.items, cur.words, word, describe(line));
            }
        }
        if (sigs.items.len == 0) {
            var does = reftable.lines(body, "does");
            const doc = if (does.next()) |d| reftable.firstSentence(d) else "";
            l = reftable.lines(body, "syn");
            while (l.next()) |line| try addSignature(a, &sigs, &active, &best, line, 1, opts.items, cur.words, word, doc);
        }
    }
    if (sigs.items.len == 0) return none;
    return .{ .ok = try json.Stringify.valueAlloc(a, .{
        .signatures = sigs.items,
        .activeSignature = active,
        .activeParameter = sigs.items[active].activeParameter,
    }, .{ .emit_null_optional_fields = false }) };
}

/// Adds the signature `syntax`, and makes it the active one when it fits
/// the words better than the ones before it.
fn addSignature(a: Allocator, sigs: *std.ArrayList(Signature), active: *usize, best: *usize, syntax: []const u8, head: usize, opts: []const usage.Opt, words: []const []const u8, word: []const u8, doc: []const u8) !void {
    const syn = usage.parse(syntax, head);
    const p = usage.place(&syn, opts, words[@min(head, words.len)..], word);
    // A place for the word counts one, and each option of the words that
    // the syntax names counts two.
    var fit: usize = @intFromBool(p.slot != null);
    for (words) |w| {
        if (w.len < 2 or w[0] != '-') continue;
        var t = std.mem.tokenizeAny(u8, syntax, " ?");
        while (t.next()) |x| if (std.mem.eql(u8, x, w)) {
            fit += 2;
        };
    }
    if (sigs.items.len == 0 or fit > best.*) {
        active.* = sigs.items.len;
        best.* = fit;
    }
    try sigs.append(a, try signature(a, syntax, &syn, p.slot, doc));
}

fn signature(a: Allocator, label: []const u8, syn: *const usage.Synopsis, slot: ?usize, doc: []const u8) !Signature {
    const documentation = if (doc.len > 0) doc else null;
    // An editor marks the first parameter when the active one is not
    // there. So a word past the end gets a signature with no parameters.
    const k = slot orelse return .{ .label = label, .documentation = documentation, .parameters = &.{} };
    const out = try a.alloc(Parameter, syn.items().len);
    for (out, syn.items()) |*o, x| {
        const from = @intFromPtr(x.text.ptr) - @intFromPtr(label.ptr);
        o.* = .{ .label = .{ lsp.utf16Len(label[0..from]), lsp.utf16Len(label[0 .. from + x.text.len]) } };
    }
    return .{ .label = label, .documentation = documentation, .parameters = out, .activeParameter = @intCast(k) };
}

/// The call of a proc in the form of a synopsis: `NAME a ?b? ?args ...?`.
fn procSyntax(a: Allocator, name: []const u8, sym: *const lsp.Sym) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, name);
    // The signature is `proc NAME ARGS` on one line.
    var rest = sym.sig;
    for (0..2) |_| rest = if (std.mem.findScalar(u8, rest, ' ')) |k| rest[k + 1 ..] else "";
    var it: Params = .{ .text = rest };
    while (it.next()) |p| {
        const marks: [2][]const u8 = if (std.mem.eql(u8, p.name, "args")) .{ "?", " ...?" } else if (p.optional) .{ "?", "?" } else .{ "", "" };
        try out.print(a, " {s}{s}{s}", .{ marks[0], p.name, marks[1] });
    }
    return out.items;
}
