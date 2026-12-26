//! `ztcl lsp`: a language server for Tcl on stdin and stdout.
//!
//! A message is JSON-RPC 2.0 with the header `Content-Length: N`, an
//! empty line, and N bytes of JSON. `readFrame` reads one message. It
//! drops a message over `max_message` bytes without a copy.
//!
//! The server never runs the code of a file. `Index.build` scans the
//! text of one file with a small scanner: it splits the text into
//! commands and words, and it keeps the byte offsets of each word. It
//! finds `proc`, `namespace eval`, `oo::class create`, and `method`
//! commands, and it descends into the body of a namespace or a class.
//! It keeps the comment lines above a command as the help text of the
//! symbol. The parser of the interpreter (`parse.zig`) reads the text and
//! each body of a proc or method. It only parses. A parse error gives a
//! diagnostic at the position of the open delimiter. A text with no such
//! error gets the findings of `ztcl vet` (`lsp_vet.zig`).
//!
//! A symbol has a qualified name, such as `::a::run`. A name under the
//! cursor resolves against the `namespace eval` blocks that contain the
//! cursor, from the inner one out, then against the global namespace.
//! Open documents come first. The files of the workspace folders follow.
//! The scan of the folders reads at most `max_files` files of at most
//! `max_file` bytes, and only below the folders that the editor names.
//!
//! LSP counts a column in UTF-16 code units. `Lines.pos` and `offsetAt`
//! convert between that count and the byte offsets of the UTF-8 text.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const Allocator = std.mem.Allocator;
const json = std.json;
const parse = @import("parse.zig");
const reftable = @import("shell/reftable.zig");
const complete = @import("lsp_complete.zig");
const lint = @import("lsp_vet.zig");

pub const max_message: usize = 16 << 20;
pub const max_docs: usize = 1000;
pub const max_files: usize = 20000;
pub const max_file: usize = 4 << 20;
/// The total text of the open documents.
pub const max_doc_bytes: usize = 256 << 20;
/// The deepest nesting of arrays and objects in a message.
pub const max_json_depth: usize = 64;
const max_symbols: usize = 20000;
const max_scan_depth: u32 = 64;
const max_results: usize = 500;
const max_walk: usize = 200000;
const max_calls: usize = 200000;
const max_words: usize = 40;

pub const usage =
    \\usage: ztcl lsp
    \\
    \\Serves the Language Server Protocol on stdin and stdout, for an editor.
    \\It gives completion, signature help, diagnostics, symbols, hover, and go
    \\to definition for Tcl files. It never runs the code of a file.
    \\It logs to stderr only. The page docs/lsp.md has the setup of editors.
    \\
;

// ---- The wire ----

pub const Frame = union(enum) {
    body: []u8,
    /// A message over the limit. The bytes are read and dropped.
    skipped,
    eof,
};

/// Reads the next message. The body is in memory of `a`.
pub fn readFrame(in: *std.Io.Reader, a: Allocator, max: usize) error{ BadHeader, OutOfMemory }!Frame {
    var len: ?usize = null;
    while (true) {
        const line = in.takeDelimiterExclusive('\n') catch |e| switch (e) {
            error.StreamTooLong => {
                in.tossBuffered();
                return error.BadHeader;
            },
            else => return .eof,
        };
        _ = in.take(1) catch {};
        const t = std.mem.trimEnd(u8, line, "\r");
        if (t.len == 0) {
            if (len != null) break;
            continue;
        }
        const key = "Content-Length:";
        if (std.ascii.startsWithIgnoreCase(t, key)) {
            len = std.fmt.parseInt(usize, std.mem.trim(u8, t[key.len..], " "), 10) catch return error.BadHeader;
        }
    }
    const n = len.?;
    if (n > max) {
        in.discardAll(n) catch return .eof;
        return .skipped;
    }
    const body = try a.alloc(u8, n);
    in.readSliceAll(body) catch {
        a.free(body);
        return .eof;
    };
    return .{ .body = body };
}

fn writeFrame(w: *std.Io.Writer, body: []const u8) !void {
    try w.print("Content-Length: {d}\r\n\r\n", .{body.len});
    try w.writeAll(body);
    try w.flush();
}

/// True when the arrays and objects of `body` nest at most `max_json_depth`
/// deep. The JSON parser recurses, so a deep message must not reach it.
fn nestingOk(body: []const u8) bool {
    var depth: usize = 0;
    var i: usize = 0;
    while (i < body.len) : (i += 1) {
        switch (body[i]) {
            '"' => {
                i += 1;
                while (i < body.len and body[i] != '"') : (i += 1) {
                    if (body[i] == '\\') i += 1;
                }
            },
            '[', '{' => {
                depth += 1;
                if (depth > max_json_depth) return false;
            },
            ']', '}' => depth -|= 1,
            else => {},
        }
    }
    return true;
}

// ---- Positions ----

pub const Pos = struct { line: u32, character: u32 };
pub const Rng = struct { start: Pos, end: Pos };

/// The UTF-16 length of UTF-8 text: a 4-byte character is two units.
pub fn utf16Len(s: []const u8) u32 {
    var n: u32 = 0;
    for (s) |c| {
        if (c >= 0xF0) {
            n += 2;
        } else if (c < 0x80 or c >= 0xC0) n += 1;
    }
    return n;
}

fn seqLen(c: u8) usize {
    return if (c >= 0xF0) 4 else if (c >= 0xE0) 3 else if (c >= 0xC0) 2 else 1;
}

/// The offsets of the line starts of a text.
pub const Lines = struct {
    starts: []const usize,
    src: []const u8,

    pub fn init(a: Allocator, src: []const u8) !Lines {
        var l: std.ArrayList(usize) = .empty;
        try l.append(a, 0);
        for (src, 0..) |c, i| if (c == '\n') try l.append(a, i + 1);
        return .{ .starts = try l.toOwnedSlice(a), .src = src };
    }

    fn lineOf(l: Lines, off: usize) usize {
        var lo: usize = 0;
        var hi: usize = l.starts.len;
        while (hi - lo > 1) {
            const mid = (lo + hi) / 2;
            if (l.starts[mid] <= off) lo = mid else hi = mid;
        }
        return lo;
    }

    fn pos(l: Lines, off0: usize) Pos {
        const off = @min(off0, l.src.len);
        const ln = l.lineOf(off);
        return .{ .line = @intCast(ln), .character = utf16Len(l.src[l.starts[ln]..off]) };
    }

    pub fn rng(l: Lines, s: usize, e: usize) Rng {
        return .{ .start = l.pos(s), .end = l.pos(e) };
    }
};

/// The byte offset of a line and a UTF-16 column, clamped to the line.
pub fn offsetAt(text: []const u8, line: u32, character: u32) usize {
    var at: usize = 0;
    var ln: u32 = 0;
    while (ln < line) : (ln += 1) {
        const nl = std.mem.indexOfScalarPos(u8, text, at, '\n') orelse return text.len;
        at = nl + 1;
    }
    var units: u32 = 0;
    while (at < text.len and text[at] != '\n' and units < character) {
        const c = text[at];
        units += if (c >= 0xF0) 2 else 1;
        at += seqLen(c);
    }
    return @min(at, text.len);
}

// ---- URIs ----

fn hexVal(c: u8) ?u8 {
    return switch (c) {
        '0'...'9' => c - '0',
        'a'...'f' => c - 'a' + 10,
        'A'...'F' => c - 'A' + 10,
        else => null,
    };
}

/// The path of a `file:` URI, or null for another scheme.
const on_windows = @import("builtin").os.tag == .windows;

pub fn uriToPath(a: Allocator, uri: []const u8) !?[]u8 {
    return uriToPathOn(a, uri, on_windows);
}

/// The path of a file URI. On Windows (`win`), `file:///C:/a/b` is
/// `C:\a\b`, and the host of `file://server/share/x` starts the path
/// `\\server\share\x`.
fn uriToPathOn(a: Allocator, uri: []const u8, win: bool) !?[]u8 {
    const pre = "file://";
    if (!std.mem.startsWith(u8, uri, pre)) return null;
    var rest = uri[pre.len..];
    // A host part, such as `localhost`, ends at the first slash.
    const slash = std.mem.indexOfScalar(u8, rest, '/') orelse return null;
    const host = rest[0..slash];
    rest = rest[slash..];
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    if (win and host.len > 0 and !std.ascii.eqlIgnoreCase(host, "localhost")) {
        try out.appendSlice(a, "//");
        try out.appendSlice(a, host);
    }
    var i: usize = 0;
    while (i < rest.len) : (i += 1) {
        if (rest[i] == '%' and i + 2 < rest.len + 0 and hexVal(rest[i + 1]) != null and hexVal(rest[i + 2]) != null) {
            try out.append(a, hexVal(rest[i + 1]).? * 16 + hexVal(rest[i + 2]).?);
            i += 2;
        } else try out.append(a, rest[i]);
    }
    if (win) {
        // `/C:/a` is the drive path `C:/a`.
        const t = out.items;
        if (t.len >= 3 and t[0] == '/' and std.ascii.isAlphabetic(t[1]) and t[2] == ':') _ = out.orderedRemove(0);
        std.mem.replaceScalar(u8, out.items, '/', '\\');
    }
    return try out.toOwnedSlice(a);
}

pub fn pathToUri(a: Allocator, path: []const u8) ![]u8 {
    return pathToUriOn(a, path, on_windows);
}

/// The file URI of a path. On Windows (`win`), `\` is `/`, the colon of
/// a drive stays, and `\\server\share` gives the host `server`.
fn pathToUriOn(a: Allocator, path: []const u8, win: bool) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    try out.appendSlice(a, "file://");
    var p = path;
    const sep = struct {
        fn is(c: u8, w: bool) bool {
            return c == '/' or (w and c == '\\');
        }
    };
    if (win and p.len > 2 and sep.is(p[0], true) and sep.is(p[1], true)) {
        // A UNC path: its server is the host.
        p = p[2..];
        const end = std.mem.indexOfAny(u8, p, "/\\") orelse p.len;
        try out.appendSlice(a, p[0..end]);
        p = p[end..];
    } else if (p.len == 0 or !sep.is(p[0], win)) try out.append(a, '/');
    for (p, 0..) |c, k| {
        if (sep.is(c, win)) {
            try out.append(a, '/');
        } else if (std.ascii.isAlphanumeric(c) or std.mem.indexOfScalar(u8, "-._~", c) != null or (win and c == ':' and k == 1)) {
            try out.append(a, c);
        } else try out.print(a, "%{X:0>2}", .{c});
    }
    return try out.toOwnedSlice(a);
}

// ---- The index of one file ----

pub const Kind = enum(u8) {
    namespace = 3,
    class = 5,
    method = 6,
    function = 12,
};

pub const Sym = struct {
    /// The qualified name, such as `::a::run`.
    qname: []const u8,
    /// The name as the file writes it.
    label: []const u8,
    kind: Kind,
    /// The `proc NAME ARGS` text on one line.
    sig: []const u8,
    /// The comment lines above the command.
    doc: []const u8,
    parent: ?u32,
    off_s: usize,
    off_e: usize,
    range: Rng,
    sel: Rng,
};

/// `severity`: 1 an error, 2 a warning, 4 a hint. `dead` draws a name
/// that nothing uses in gray. `code` is the name of a check of `ztcl vet`.
pub const Diag = struct { range: Rng, message: []const u8, severity: u8 = 1, code: ?[]const u8 = null, dead: bool = false };

/// A command word at a call site. `meth` is true for `$obj name` and
/// `my name`: `name` is then a method name.
pub const Call = struct {
    name: []const u8,
    /// The namespace in which the name resolves, such as `::a`.
    ns: []const u8,
    range: Rng,
    /// The proc or method that contains the call, or null.
    encl: ?u32,
    meth: bool,
};

pub const Index = struct {
    arena: std.heap.ArenaAllocator,
    syms: []const Sym,
    diags: []const Diag,
    calls: []const Call,

    pub fn deinit(i: *Index) void {
        i.arena.deinit();
    }

    pub fn build(gpa: Allocator, src: []const u8) !Index {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        errdefer arena.deinit();
        var scratch: std.heap.ArenaAllocator = .init(gpa);
        defer scratch.deinit();
        const a = arena.allocator();
        var b: Builder = .{ .a = a, .scratch = scratch.allocator(), .src = src, .lines = try Lines.init(a, src) };
        try b.topCheck();
        try b.scan(0, src.len, "", null, false, 0, null);
        return .{ .arena = arena, .syms = b.syms.items, .diags = b.diags.items, .calls = b.calls.items };
    }
};

const Word = struct {
    /// The whole word, with its delimiters.
    s: usize,
    e: usize,
    /// The content, with no delimiters.
    cs: usize,
    ce: usize,
    /// No `$`, `[`, or backslash: the text is the value.
    lit: bool,
    braced: bool,
};

const Builder = struct {
    a: Allocator,
    scratch: Allocator,
    src: []const u8,
    lines: Lines,
    syms: std.ArrayList(Sym) = .empty,
    diags: std.ArrayList(Diag) = .empty,
    calls: std.ArrayList(Call) = .empty,

    fn text(b: *Builder, w: Word) []const u8 {
        return b.src[w.cs..w.ce];
    }

    fn addDiag(b: *Builder, s: usize, e: usize, msg: []const u8) !void {
        if (b.diags.items.len >= 1000) return;
        try b.diags.append(b.a, .{ .range = b.lines.rng(s, e), .message = try b.a.dupe(u8, msg) });
    }

    /// Parses `text[lo..hi]` and reports the first parse error.
    fn check(b: *Builder, lo: usize, hi: usize) !void {
        var p: parse.Parser = .{ .a = b.scratch, .src = b.src[lo..hi] };
        _ = p.parseScript(false) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.TclError => {
                const at = lo + @min(p.term, hi - lo);
                try b.addDiag(at, @min(at + 1, b.src.len), p.message);
            },
        };
    }

    fn topCheck(b: *Builder) !void {
        try b.check(0, b.src.len);
    }

    fn skipBraced(b: *Builder, from: usize, hi: usize) ?usize {
        var depth: usize = 0;
        var i = from;
        while (i < hi) : (i += 1) {
            switch (b.src[i]) {
                '\\' => i += 1,
                '{' => depth += 1,
                '}' => {
                    depth -= 1;
                    if (depth == 0) return i + 1;
                },
                else => {},
            }
        }
        return null;
    }

    fn skipQuoted(b: *Builder, from: usize, hi: usize) ?usize {
        var i = from + 1;
        while (i < hi) : (i += 1) {
            switch (b.src[i]) {
                '\\' => i += 1,
                '[' => i = (b.skipBracket(i, hi) orelse return null) - 1,
                '"' => return i + 1,
                else => {},
            }
        }
        return null;
    }

    fn skipBracket(b: *Builder, from: usize, hi: usize) ?usize {
        var depth: usize = 0;
        var i = from;
        while (i < hi) : (i += 1) {
            switch (b.src[i]) {
                '\\' => i += 1,
                '{' => i = (b.skipBraced(i, hi) orelse return null) - 1,
                '[' => depth += 1,
                ']' => {
                    depth -= 1;
                    if (depth == 0) return i + 1;
                },
                else => {},
            }
        }
        return null;
    }

    fn isSep(c: u8) bool {
        return c == ' ' or c == '\t' or c == '\r' or c == '\n' or c == ';';
    }

    fn litOf(s: []const u8) bool {
        return std.mem.indexOfAny(u8, s, "$[\\") == null;
    }

    fn word(b: *Builder, i: usize, hi: usize) Word {
        const c = b.src[i];
        if (c == '{') {
            if (b.skipBraced(i, hi)) |j| return .{ .s = i, .e = j, .cs = i + 1, .ce = j - 1, .lit = true, .braced = true };
            return .{ .s = i, .e = hi, .cs = i + 1, .ce = hi, .lit = true, .braced = true };
        }
        if (c == '"') {
            if (b.skipQuoted(i, hi)) |j| return .{ .s = i, .e = j, .cs = i + 1, .ce = j - 1, .lit = litOf(b.src[i + 1 .. j - 1]), .braced = false };
            return .{ .s = i, .e = hi, .cs = i + 1, .ce = hi, .lit = false, .braced = false };
        }
        var j = i;
        while (j < hi) {
            const d = b.src[j];
            if (isSep(d)) break;
            if (d == '\\') {
                if (j + 1 < hi and b.src[j + 1] == '\n') break;
                j += 2;
            } else if (d == '[') {
                j = b.skipBracket(j, hi) orelse hi;
            } else j += 1;
        }
        j = @min(j, hi);
        if (j == i) j = i + 1;
        return .{ .s = i, .e = j, .cs = i, .ce = j, .lit = litOf(b.src[i..j]), .braced = false };
    }

    fn qualify(b: *Builder, ns: []const u8, name: []const u8) ![]const u8 {
        if (std.mem.startsWith(u8, name, "::")) return b.a.dupe(u8, name);
        return std.fmt.allocPrint(b.a, "{s}::{s}", .{ ns, name });
    }

    /// One line of the text from `s` to `e`, with runs of space made one.
    fn oneLine(b: *Builder, s: usize, e: usize) ![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        var space = false;
        for (b.src[s..e]) |c| {
            if (out.items.len >= 400) break;
            if (c == ' ' or c == '\t' or c == '\n' or c == '\r' or c == '\\') {
                if (c == '\\') continue;
                space = true;
            } else {
                if (space and out.items.len > 0) try out.append(b.a, ' ');
                space = false;
                try out.append(b.a, c);
            }
        }
        return out.toOwnedSlice(b.a);
    }

    /// The `#` lines directly above the line of the command.
    fn commentAbove(b: *Builder, cmd_start: usize) ![]const u8 {
        const ln = b.lines.lineOf(cmd_start);
        const ls = b.lines.starts[ln];
        if (std.mem.trim(u8, b.src[ls..cmd_start], " \t").len != 0) return "";
        var first = ln;
        while (first > 0) {
            const p = first - 1;
            const line = std.mem.trim(u8, b.src[b.lines.starts[p]..b.lines.starts[p + 1]], " \t\r\n");
            if (line.len == 0 or line[0] != '#') break;
            first = p;
        }
        var out: std.ArrayList(u8) = .empty;
        var l = first;
        while (l < ln) : (l += 1) {
            var line = std.mem.trim(u8, b.src[b.lines.starts[l]..b.lines.starts[l + 1]], " \t\r\n");
            line = std.mem.trimStart(u8, line, "#");
            line = std.mem.trimStart(u8, line, " ");
            if (out.items.len > 0) try out.append(b.a, '\n');
            try out.appendSlice(b.a, line);
        }
        return out.toOwnedSlice(b.a);
    }

    fn add(b: *Builder, kind: Kind, ns: []const u8, parent: ?u32, name: Word, cmd_s: usize, cmd_e: usize, sig_end: usize) !?u32 {
        if (b.syms.items.len >= max_symbols) return null;
        const label = try b.a.dupe(u8, b.text(name));
        try b.syms.append(b.a, .{
            .qname = try b.qualify(ns, label),
            .label = label,
            .kind = kind,
            .sig = try b.oneLine(cmd_s, sig_end),
            .doc = try b.commentAbove(cmd_s),
            .parent = parent,
            .off_s = cmd_s,
            .off_e = cmd_e,
            .range = b.lines.rng(cmd_s, cmd_e),
            .sel = b.lines.rng(name.cs, name.ce),
        });
        return @intCast(b.syms.items.len - 1);
    }

    fn isCommon(name: []const u8) bool {
        const common = [_][]const u8{
            "puts",      "set",      "if",      "else",    "elseif", "while",  "for",    "foreach",  "return", "expr",
            "incr",      "list",     "lappend", "string",  "dict",   "switch", "break",  "continue", "catch",  "try",
            "proc",      "variable", "global",  "upvar",   "array",  "format", "regexp", "regsub",   "lindex", "llength",
            "lrange",    "lsearch",  "lsort",   "join",    "split",  "append", "info",   "error",    "unset",  "eval",
            "namespace", "uplevel",  "lset",    "lassign", "lmap",   "binary", "file",   "open",     "close",  "gets",
        };
        for (common) |c| if (std.mem.eql(u8, c, name)) return true;
        return false;
    }

    fn addCall(b: *Builder, name: []const u8, w: Word, ns: []const u8, encl: ?u32, meth: bool) !void {
        if (b.calls.items.len >= max_calls) return;
        try b.calls.append(b.a, .{
            .name = try b.a.dupe(u8, name),
            .ns = ns,
            .range = b.lines.rng(w.cs, w.ce),
            .encl = encl,
            .meth = meth,
        });
    }

    /// Scans each `[...]` of `src[lo..hi]` as a script.
    fn brackets(b: *Builder, lo: usize, hi: usize, ns: []const u8, parent: ?u32, depth: u32, encl: ?u32) Allocator.Error!void {
        var j = lo;
        while (j < hi) : (j += 1) {
            switch (b.src[j]) {
                '\\' => j += 1,
                '[' => {
                    const k = b.skipBracket(j, hi) orelse hi;
                    const inner_e = if (k > j + 1 and k <= hi and b.src[k - 1] == ']') k - 1 else k;
                    try b.scan(j + 1, inner_e, ns, parent, false, depth + 1, encl);
                    j = if (k > 0) k - 1 else j;
                },
                else => {},
            }
        }
    }

    /// Scans the pairs of a braced `switch` list: the odd words are scripts.
    fn switchList(b: *Builder, lo: usize, hi: usize, ns: []const u8, parent: ?u32, depth: u32, encl: ?u32) Allocator.Error!void {
        var i = lo;
        var k: usize = 0;
        while (i < hi) {
            while (i < hi and (isSep(b.src[i]) or b.src[i] == '\\')) i += 1;
            if (i >= hi) break;
            const w = b.word(i, hi);
            if (k % 2 == 1) {
                if (w.braced) try b.scan(w.cs, w.ce, ns, parent, false, depth + 1, encl) else try b.brackets(w.cs, w.ce, ns, parent, depth, encl);
            }
            k += 1;
            i = @max(w.e, i + 1);
        }
    }

    /// One body or expression word of a control command.
    fn body(b: *Builder, w: Word, is_expr: bool, ns: []const u8, parent: ?u32, depth: u32, encl: ?u32) Allocator.Error!void {
        if (w.braced and !is_expr) {
            try b.scan(w.cs, w.ce, ns, parent, false, depth + 1, encl);
        } else if (w.braced) {
            try b.brackets(w.cs, w.ce, ns, parent, depth, encl);
        }
    }

    fn txt(b: *Builder, words: []const Word, i: usize) []const u8 {
        if (i >= words.len or !words[i].lit) return "";
        return b.text(words[i]);
    }

    /// Scans the script and expression words of the known control
    /// commands. `words` holds the first words of the command.
    fn control(b: *Builder, cmd: []const u8, words: []const Word, n: usize, ns: []const u8, parent: ?u32, depth: u32, encl: ?u32) Allocator.Error!void {
        const eql = std.mem.eql;
        if (eql(u8, cmd, "if")) {
            if (words.len > 1) try b.body(words[1], true, ns, parent, depth, encl);
            var i: usize = 2;
            while (i < words.len) {
                const t = b.txt(words, i);
                if (eql(u8, t, "then") or eql(u8, t, "else")) {
                    i += 1;
                } else if (eql(u8, t, "elseif")) {
                    if (i + 1 < words.len) try b.body(words[i + 1], true, ns, parent, depth, encl);
                    i += 2;
                } else {
                    try b.body(words[i], false, ns, parent, depth, encl);
                    i += 1;
                }
            }
        } else if (eql(u8, cmd, "while")) {
            if (words.len > 1) try b.body(words[1], true, ns, parent, depth, encl);
            if (words.len > 2) try b.body(words[2], false, ns, parent, depth, encl);
        } else if (eql(u8, cmd, "for")) {
            if (words.len > 1) try b.body(words[1], false, ns, parent, depth, encl);
            if (words.len > 2) try b.body(words[2], true, ns, parent, depth, encl);
            if (words.len > 3) try b.body(words[3], false, ns, parent, depth, encl);
            if (words.len > 4) try b.body(words[4], false, ns, parent, depth, encl);
        } else if ((eql(u8, cmd, "foreach") or eql(u8, cmd, "lmap")) and n >= 4 and n == words.len) {
            try b.body(words[n - 1], false, ns, parent, depth, encl);
        } else if (eql(u8, cmd, "catch") or eql(u8, cmd, "time") or eql(u8, cmd, "eval")) {
            if (words.len > 1) try b.body(words[1], false, ns, parent, depth, encl);
        } else if (eql(u8, cmd, "uplevel") and n >= 2 and n == words.len) {
            try b.body(words[n - 1], false, ns, parent, depth, encl);
        } else if (eql(u8, cmd, "try")) {
            if (words.len > 1) try b.body(words[1], false, ns, parent, depth, encl);
            var i: usize = 2;
            while (i < words.len) {
                const t = b.txt(words, i);
                if (eql(u8, t, "on") or eql(u8, t, "trap")) {
                    if (i + 3 < words.len) try b.body(words[i + 3], false, ns, parent, depth, encl);
                    i += 4;
                } else if (eql(u8, t, "finally")) {
                    if (i + 1 < words.len) try b.body(words[i + 1], false, ns, parent, depth, encl);
                    i += 2;
                } else i += 1;
            }
        } else if (eql(u8, cmd, "dict") and words.len == 5 and n == 5 and eql(u8, b.txt(words, 1), "for")) {
            try b.body(words[4], false, ns, parent, depth, encl);
        } else if (eql(u8, cmd, "switch")) {
            var i: usize = 1;
            while (i < words.len) {
                const t = b.txt(words, i);
                if (eql(u8, t, "--")) {
                    i += 1;
                    break;
                }
                if (t.len > 1 and t[0] == '-') {
                    i += if (eql(u8, t, "-matchvar") or eql(u8, t, "-indexvar")) 2 else 1;
                } else break;
            }
            i += 1; // the string
            if (i >= words.len) return;
            if (i + 1 == words.len and n == words.len) {
                const w = words[i];
                if (w.braced) try b.switchList(w.cs, w.ce, ns, parent, depth, encl);
            } else if (n == words.len) {
                var k = i + 1;
                while (k < words.len) : (k += 2) {
                    try b.body(words[k], false, ns, parent, depth, encl);
                }
            }
        }
    }

    /// Reads the commands of `src[lo..hi]`. `ns` is the qualified
    /// namespace, or the qualified class when `in_class` is true.
    fn scan(b: *Builder, lo: usize, hi: usize, ns: []const u8, parent: ?u32, in_class: bool, depth: u32, encl: ?u32) Allocator.Error!void {
        if (depth > max_scan_depth) return;
        const src = b.src;
        var i = lo;
        while (i < hi) {
            while (i < hi and (isSep(src[i]) or (src[i] == '\\' and i + 1 < hi and src[i + 1] == '\n'))) i += if (src[i] == '\\') 2 else 1;
            if (i >= hi) break;
            if (src[i] == '#') {
                while (i < hi and src[i] != '\n') i += if (src[i] == '\\') 2 else 1;
                continue;
            }
            const cmd_s = i;
            var words: [max_words]Word = undefined;
            var n: usize = 0;
            var last_e = i;
            while (i < hi) {
                while (i < hi and (src[i] == ' ' or src[i] == '\t' or src[i] == '\r' or (src[i] == '\\' and i + 1 < hi and src[i + 1] == '\n'))) i += if (src[i] == '\\') 2 else 1;
                if (i >= hi or src[i] == '\n' or src[i] == ';') break;
                const w = b.word(i, hi);
                if (n < words.len) words[n] = w;
                n += 1;
                i = w.e;
                last_e = w.e;
            }
            if (n == 0) continue;
            const wl = words[0..@min(n, words.len)];
            // Command substitutions in the words that are not scripts.
            for (wl, 0..) |w, k| {
                if (w.braced or w.lit) continue;
                if (k == 0 and !std.mem.startsWith(u8, src[w.cs..w.ce], "[")) continue;
                try b.brackets(w.cs, w.ce, ns, parent, depth, encl);
            }
            if (!words[0].lit or words[0].braced) {
                // `$obj name`: a call of a method.
                if (!words[0].braced and n >= 2 and wl.len >= 2 and src[words[0].cs] == '$' and words[1].lit and !words[1].braced and words[1].ce > words[1].cs)
                    try b.addCall(b.text(words[1]), words[1], ns, encl, true);
                continue;
            }
            const cmd = b.text(words[0]);
            if (cmd.len == 0) continue;
            if (std.mem.eql(u8, cmd, "my") and n >= 2 and wl.len >= 2 and words[1].lit and !words[1].braced) {
                try b.addCall(b.text(words[1]), words[1], ns, encl, true);
            } else if (!isCommon(cmd)) try b.addCall(cmd, words[0], ns, encl, false);
            if (std.mem.eql(u8, cmd, "proc") and n == 4 and words[1].lit and words[1].ce > words[1].cs) {
                const id = try b.add(.function, ns, parent, words[1], cmd_s, last_e, words[2].e);
                if (words[3].braced) {
                    try b.check(words[3].cs, words[3].ce);
                    // The body resolves names in the namespace of the proc.
                    const q = if (id) |x| b.syms.items[x].qname else "";
                    const at = std.mem.lastIndexOf(u8, q, "::") orelse 0;
                    try b.scan(words[3].cs, words[3].ce, q[0..at], parent, false, depth + 1, id);
                }
            } else if (std.mem.eql(u8, cmd, "namespace") and n == 4 and words[1].lit and std.mem.eql(u8, b.text(words[1]), "eval") and words[2].lit and words[2].ce > words[2].cs) {
                const id = try b.add(.namespace, ns, parent, words[2], cmd_s, last_e, words[2].e);
                if (words[3].braced and id != null) try b.scan(words[3].cs, words[3].ce, b.syms.items[id.?].qname, id, false, depth + 1, encl);
            } else if (std.mem.eql(u8, cmd, "oo::class") and n == 4 and words[1].lit and std.mem.eql(u8, b.text(words[1]), "create") and words[2].lit and words[2].ce > words[2].cs) {
                const id = try b.add(.class, ns, parent, words[2], cmd_s, last_e, words[2].e);
                if (words[3].braced and id != null) try b.scan(words[3].cs, words[3].ce, b.syms.items[id.?].qname, id, true, depth + 1, null);
            } else if (in_class and std.mem.eql(u8, cmd, "method") and n == 4 and words[1].lit and words[1].ce > words[1].cs) {
                const id = try b.add(.method, ns, parent, words[1], cmd_s, last_e, words[2].e);
                if (words[3].braced) {
                    try b.check(words[3].cs, words[3].ce);
                    try b.scan(words[3].cs, words[3].ce, ns, parent, false, depth + 1, id);
                }
            } else if (in_class and std.mem.eql(u8, cmd, "constructor") and n == 3 and words[2].braced) {
                try b.scan(words[2].cs, words[2].ce, ns, parent, false, depth + 1, null);
            } else if (in_class and std.mem.eql(u8, cmd, "destructor") and n == 2 and words[1].braced) {
                try b.scan(words[1].cs, words[1].ce, ns, parent, false, depth + 1, null);
            } else {
                try b.control(cmd, wl, n, ns, parent, depth, encl);
            }
        }
    }
};

// ---- The server ----

const Doc = struct {
    uri: []u8,
    text: []u8,
    index: Index,
};

const WsFile = struct {
    uri: []u8,
    index: Index,
    /// The mtime and size of the file when it was read. Zero mtime: unknown.
    mtime: i96 = 0,
    size: u64 = 0,
};

const Hit = struct { uri: []const u8, sym: *const Sym };

pub const Server = struct {
    gpa: Allocator,
    io: ?std.Io = null,
    docs: std.StringHashMapUnmanaged(Doc) = .empty,
    ws: std.StringHashMapUnmanaged(WsFile) = .empty,
    roots: std.ArrayList([]u8) = .empty,
    doc_bytes: usize = 0,
    /// The log has one line for the limit of open documents.
    warned: bool = false,
    initialized: bool = false,
    shut: bool = false,
    /// The client accepts `workspace/didChangeWatchedFiles` registration.
    can_watch: bool = false,
    /// The work of one request stops after this many nanoseconds.
    budget_ns: i96 = 2 * std.time.ns_per_s,
    deadline: i96 = 0,
    /// The exit code after `exit`: 0 when `shutdown` came first.
    exit_code: u8 = 1,

    pub fn init(gpa: Allocator, io: ?std.Io) Server {
        return .{ .gpa = gpa, .io = io };
    }

    pub fn deinit(s: *Server) void {
        var di = s.docs.iterator();
        while (di.next()) |e| {
            s.gpa.free(e.key_ptr.*);
            s.gpa.free(e.value_ptr.uri);
            s.gpa.free(e.value_ptr.text);
            e.value_ptr.index.deinit();
        }
        s.docs.deinit(s.gpa);
        var wi = s.ws.iterator();
        while (wi.next()) |e| {
            s.gpa.free(e.key_ptr.*);
            s.gpa.free(e.value_ptr.uri);
            e.value_ptr.index.deinit();
        }
        s.ws.deinit(s.gpa);
        for (s.roots.items) |r| s.gpa.free(r);
        s.roots.deinit(s.gpa);
    }

    fn nowNs(s: *Server) i96 {
        const io = s.io orelse return 0;
        return std.Io.Clock.awake.now(io).nanoseconds;
    }

    /// True when the request used its time budget. A server with no
    /// `io` has no clock and no budget.
    pub fn expired(s: *Server) bool {
        if (s.io == null) return false;
        return s.nowNs() >= s.deadline;
    }

    /// Adds a file of the workspace from its text.
    pub fn addWorkspaceText(s: *Server, path: []const u8, src: []const u8) !void {
        try s.addWs(path, src, 0, 0);
    }

    fn addWs(s: *Server, path: []const u8, src: []const u8, mtime: i96, size: u64) !void {
        if (s.ws.count() >= max_files and !s.ws.contains(path)) return;
        var idx = try Index.build(s.gpa, src);
        errdefer idx.deinit();
        const uri = try pathToUri(s.gpa, path);
        errdefer s.gpa.free(uri);
        const key = try s.gpa.dupe(u8, path);
        errdefer s.gpa.free(key);
        const old = try s.ws.fetchPut(s.gpa, key, .{ .uri = uri, .index = idx, .mtime = mtime, .size = size });
        if (old) |o| {
            // The map keeps the old key and drops the new one.
            s.gpa.free(key);
            s.gpa.free(o.value.uri);
            var oi = o.value.index;
            oi.deinit();
        }
    }

    /// Reads the files of the folders in `roots`. It never runs them.
    pub fn scanRoots(s: *Server) void {
        const io = s.io orelse return;
        for (s.roots.items) |root| s.scanRoot(io, root) catch |e| log("scan {s}: {s}", .{ root, @errorName(e) });
    }

    fn scanRoot(s: *Server, io: std.Io, root: []const u8) !void {
        var dir = try std.Io.Dir.cwd().openDir(io, root, .{ .iterate = true });
        defer dir.close(io);
        var walk = try dir.walk(s.gpa);
        defer walk.deinit();
        var seen: usize = 0;
        while (try walk.next(io)) |e| {
            seen += 1;
            if (seen > max_walk or s.ws.count() >= max_files) break;
            if (e.kind != .file) continue;
            if (!isTclName(e.basename) or skipPath(e.path)) continue;
            const st = dir.statFile(io, e.path, .{}) catch continue;
            const data = dir.readFileAlloc(io, e.path, s.gpa, .limited(max_file)) catch continue;
            defer s.gpa.free(data);
            const full = try std.fs.path.join(s.gpa, &.{ root, e.path });
            defer s.gpa.free(full);
            s.addWs(full, data, st.mtime.nanoseconds, st.size) catch continue;
        }
    }

    fn dropWs(s: *Server, path: []const u8) void {
        if (s.ws.fetchRemove(path)) |kv| {
            s.gpa.free(kv.key);
            s.gpa.free(kv.value.uri);
            var ix = kv.value.index;
            ix.deinit();
        }
    }

    /// A separator of a path: `/`, and `\` too on Windows.
    fn isSep(c: u8) bool {
        return c == '/' or (on_windows and c == '\\');
    }

    fn underRoot(s: *Server, path: []const u8) bool {
        for (s.roots.items) |r| {
            if (std.mem.startsWith(u8, path, r) and path.len > r.len and (isSep(path[r.len]) or r.len == 0 or isSep(r[r.len - 1]))) return true;
        }
        return false;
    }

    /// Reads the file again from the disk. A file that is gone, or over
    /// the size limit, leaves the index. A file that is open is not read:
    /// the text of the editor is the truth.
    pub fn reloadPath(s: *Server, path: []const u8) void {
        const io = s.io orelse return;
        if (s.docs.contains(path)) return;
        if (!s.ws.contains(path)) {
            if (!isTclName(std.fs.path.basename(path)) or !s.underRoot(path)) return;
        }
        const cwd = std.Io.Dir.cwd();
        const st = cwd.statFile(io, path, .{}) catch {
            s.dropWs(path);
            return;
        };
        if (st.size > max_file or st.kind != .file) {
            s.dropWs(path);
            return;
        }
        const data = cwd.readFileAlloc(io, path, s.gpa, .limited(max_file)) catch {
            s.dropWs(path);
            return;
        };
        defer s.gpa.free(data);
        s.addWs(path, data, st.mtime.nanoseconds, st.size) catch {};
    }

    /// Reads again each workspace file that has a new mtime or size, or
    /// that is gone. It stops at the time budget.
    fn refreshWs(s: *Server) void {
        const io = s.io orelse return;
        var stale: std.ArrayList([]u8) = .empty;
        defer {
            for (stale.items) |p| s.gpa.free(p);
            stale.deinit(s.gpa);
        }
        const cwd = std.Io.Dir.cwd();
        var wi = s.ws.iterator();
        while (wi.next()) |e| {
            if (e.value_ptr.mtime == 0) continue;
            if (s.expired()) break;
            const st = cwd.statFile(io, e.key_ptr.*, .{}) catch {
                stale.append(s.gpa, s.gpa.dupe(u8, e.key_ptr.*) catch continue) catch {};
                continue;
            };
            if (st.mtime.nanoseconds != e.value_ptr.mtime or st.size != e.value_ptr.size)
                stale.append(s.gpa, s.gpa.dupe(u8, e.key_ptr.*) catch continue) catch {};
        }
        for (stale.items) |p| s.reloadPath(p);
    }

    // ---- Dispatch ----

    /// Handles one message and writes the answers to `w`. It returns
    /// false after `exit`.
    pub fn handle(s: *Server, body: []const u8, w: *std.Io.Writer) !bool {
        var arena: std.heap.ArenaAllocator = .init(s.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        if (!nestingOk(body)) {
            try s.fail(a, w, .null, -32600, "message nests too deep");
            return true;
        }
        const v = json.parseFromSliceLeaky(json.Value, a, body, .{}) catch {
            try s.fail(a, w, .null, -32700, "parse error");
            return true;
        };
        if (v != .object) {
            try s.fail(a, w, .null, -32600, "invalid request");
            return true;
        }
        const req = v.object;
        const method = strOf(req, "method") orelse {
            // A response of the client, or a broken message: ignore it.
            return true;
        };
        const params: ?json.ObjectMap = objOf(req, "params");
        if (req.get("id")) |id| {
            if (id != .integer and id != .string) {
                try s.fail(a, w, .null, -32600, "invalid id");
                return true;
            }
            const r = try s.request(a, method, params);
            switch (r) {
                .ok => |raw| try s.succeed(a, w, id, raw),
                .err => |e| try s.fail(a, w, id, e.code, e.msg),
            }
            return true;
        }
        return try s.notify(a, w, method, params);
    }

    pub const Reply = union(enum) {
        ok: []const u8,
        err: struct { code: i32, msg: []const u8 },
    };

    pub fn bad(msg: []const u8) Reply {
        return .{ .err = .{ .code = -32602, .msg = msg } };
    }

    fn succeed(s: *Server, a: Allocator, w: *std.Io.Writer, id: json.Value, raw: []const u8) !void {
        _ = s;
        const idj = try json.Stringify.valueAlloc(a, id, .{});
        const msg = try std.fmt.allocPrint(a, "{{\"jsonrpc\":\"2.0\",\"id\":{s},\"result\":{s}}}", .{ idj, raw });
        try writeFrame(w, msg);
    }

    fn fail(s: *Server, a: Allocator, w: *std.Io.Writer, id: json.Value, code: i32, text_: []const u8) !void {
        _ = s;
        const idj = try json.Stringify.valueAlloc(a, id, .{});
        const mj = try json.Stringify.valueAlloc(a, text_, .{});
        const msg = try std.fmt.allocPrint(a, "{{\"jsonrpc\":\"2.0\",\"id\":{s},\"error\":{{\"code\":{d},\"message\":{s}}}}}", .{ idj, code, mj });
        try writeFrame(w, msg);
    }

    fn request(s: *Server, a: Allocator, method: []const u8, params: ?json.ObjectMap) !Reply {
        if (std.mem.eql(u8, method, "initialize")) return s.onInitialize(a, params);
        if (!s.initialized) return .{ .err = .{ .code = -32002, .msg = "server not initialized" } };
        if (s.shut) return .{ .err = .{ .code = -32600, .msg = "server is shut down" } };
        s.deadline = s.nowNs() + s.budget_ns;
        if (std.mem.eql(u8, method, "shutdown")) {
            s.shut = true;
            s.exit_code = 0;
            return .{ .ok = "null" };
        }
        if (std.mem.eql(u8, method, "textDocument/documentSymbol")) return s.onDocumentSymbol(a, params);
        s.refreshWs();
        if (std.mem.eql(u8, method, "textDocument/references")) return s.onReferences(a, params);
        if (std.mem.eql(u8, method, "textDocument/implementation")) return s.onImplementation(a, params);
        if (std.mem.eql(u8, method, "textDocument/prepareCallHierarchy")) return s.onPrepareCall(a, params);
        if (std.mem.eql(u8, method, "callHierarchy/incomingCalls")) return s.onIncoming(a, params);
        if (std.mem.eql(u8, method, "callHierarchy/outgoingCalls")) return s.onOutgoing(a, params);
        if (std.mem.eql(u8, method, "textDocument/definition")) return s.onDefinition(a, params);
        if (std.mem.eql(u8, method, "textDocument/hover")) return s.onHover(a, params);
        if (std.mem.eql(u8, method, "textDocument/completion")) return complete.onCompletion(s, a, params);
        if (std.mem.eql(u8, method, "textDocument/signatureHelp")) return complete.onSignatureHelp(s, a, params);
        if (std.mem.eql(u8, method, "workspace/symbol")) return s.onWorkspaceSymbol(a, params);
        return .{ .err = .{ .code = -32601, .msg = "method not found" } };
    }

    fn notify(s: *Server, a: Allocator, w: *std.Io.Writer, method: []const u8, params: ?json.ObjectMap) !bool {
        if (std.mem.eql(u8, method, "exit")) return false;
        if (std.mem.eql(u8, method, "initialized")) {
            s.scanRoots();
            if (s.can_watch) try writeFrame(w,
                \\{"jsonrpc":"2.0","id":"ztcl-watch","method":"client/registerCapability","params":{"registrations":[{"id":"ztcl-watch","method":"workspace/didChangeWatchedFiles","registerOptions":{"watchers":[{"globPattern":"**/*.{tcl,tm,test}"}]}}]}}
            );
            return true;
        }
        if (!s.initialized or s.shut) return true;
        const td = objOf(params, "textDocument");
        if (std.mem.eql(u8, method, "textDocument/didOpen")) {
            const uri = strOf(td, "uri") orelse return true;
            const t = strOf(td, "text") orelse return true;
            try s.setDoc(a, w, uri, t);
        } else if (std.mem.eql(u8, method, "textDocument/didChange")) {
            const uri = strOf(td, "uri") orelse return true;
            const ch = listOf(params, "contentChanges");
            if (ch.len == 0) return true;
            const last = if (ch[ch.len - 1] == .object) ch[ch.len - 1].object else return true;
            const t = strOf(last, "text") orelse return true;
            try s.setDoc(a, w, uri, t);
        } else if (std.mem.eql(u8, method, "textDocument/didClose")) {
            const uri = strOf(td, "uri") orelse return true;
            const path = (try uriToPath(a, uri)) orelse return true;
            if (s.docs.fetchRemove(path)) |kv| {
                s.gpa.free(kv.key);
                s.gpa.free(kv.value.uri);
                s.doc_bytes -= kv.value.text.len;
                s.gpa.free(kv.value.text);
                var ix = kv.value.index;
                ix.deinit();
                try publish(a, w, uri, &.{});
                s.reloadPath(path);
            }
        } else if (std.mem.eql(u8, method, "textDocument/didSave")) {
            const uri = strOf(td, "uri") orelse return true;
            const path = (try uriToPath(a, uri)) orelse return true;
            s.reloadPath(path);
        } else if (std.mem.eql(u8, method, "workspace/didChangeWatchedFiles")) {
            for (listOf(params, "changes")) |c| {
                if (c != .object) continue;
                const uri = strOf(c.object, "uri") orelse continue;
                const path = (try uriToPath(a, uri)) orelse continue;
                s.reloadPath(path);
            }
        }
        return true;
    }

    fn setDoc(s: *Server, a: Allocator, w: *std.Io.Writer, uri: []const u8, t: []const u8) !void {
        const path = (try uriToPath(a, uri)) orelse return;
        const had = s.docs.getPtr(path);
        if (had == null and s.docs.count() >= max_docs) {
            if (!s.warned) log("too many open documents: {s} dropped", .{uri});
            s.warned = true;
            return;
        }
        const old_len: usize = if (had) |h| h.text.len else 0;
        if (s.doc_bytes - old_len + t.len > max_doc_bytes) {
            log("open documents too large: {s} dropped", .{uri});
            return;
        }
        var idx = try Index.build(s.gpa, t);
        errdefer idx.deinit();
        const text_copy = try s.gpa.dupe(u8, t);
        errdefer s.gpa.free(text_copy);
        if (had) |h| {
            h.index.deinit();
            s.gpa.free(h.text);
            h.text = text_copy;
            h.index = idx;
        } else {
            const key = try s.gpa.dupe(u8, path);
            errdefer s.gpa.free(key);
            const u = try s.gpa.dupe(u8, uri);
            errdefer s.gpa.free(u);
            try s.docs.put(s.gpa, key, .{ .uri = u, .text = text_copy, .index = idx });
        }
        s.doc_bytes = s.doc_bytes - old_len + t.len;
        // While a brace is open, each later finding would be a guess.
        try publish(a, w, uri, if (idx.diags.len > 0) idx.diags else try lint.diagnostics(a, path, text_copy));
    }

    fn publish(a: Allocator, w: *std.Io.Writer, uri: []const u8, diags: []const Diag) !void {
        const D = struct { range: Rng, severity: u8, source: []const u8, code: ?[]const u8, tags: ?[]const u32, message: []const u8 };
        const list = try a.alloc(D, diags.len);
        for (diags, list) |d, *o| o.* = .{
            .range = d.range,
            .severity = d.severity,
            .source = "ztcl",
            .code = d.code,
            .tags = if (d.dead) &.{1} else null,
            .message = d.message,
        };
        const params = try json.Stringify.valueAlloc(a, .{ .uri = uri, .diagnostics = list }, .{ .emit_null_optional_fields = false });
        const msg = try std.fmt.allocPrint(a, "{{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/publishDiagnostics\",\"params\":{s}}}", .{params});
        try writeFrame(w, msg);
    }

    fn onInitialize(s: *Server, a: Allocator, params: ?json.ObjectMap) !Reply {
        for (s.roots.items) |r| s.gpa.free(r);
        s.roots.clearRetainingCapacity();
        var added = false;
        for (listOf(params, "workspaceFolders")) |f| {
            if (f != .object) continue;
            if (strOf(f.object, "uri")) |u| added = (try s.addRoot(a, u)) or added;
        }
        if (!added) if (strOf(params, "rootUri")) |u| {
            added = try s.addRoot(a, u);
        };
        if (!added) if (strOf(params, "rootPath")) |p| {
            if (p.len > 0) try s.roots.append(s.gpa, try s.gpa.dupe(u8, p));
        };
        s.initialized = true;
        s.can_watch = false;
        if (objOf(objOf(objOf(params, "capabilities"), "workspace"), "didChangeWatchedFiles")) |dw| {
            if (dw.get("dynamicRegistration")) |v| s.can_watch = v == .bool and v.bool;
        }
        return .{ .ok =
        \\{"capabilities":{"textDocumentSync":{"openClose":true,"change":1,"save":{"includeText":false}},"documentSymbolProvider":true,"definitionProvider":true,"referencesProvider":true,"implementationProvider":true,"callHierarchyProvider":true,"hoverProvider":true,"completionProvider":{"triggerCharacters":["$",":","-"," "]},"signatureHelpProvider":{"triggerCharacters":[" "]},"workspaceSymbolProvider":true},"serverInfo":{"name":"ztcl lsp"}}
        };
    }

    fn addRoot(s: *Server, a: Allocator, uri: []const u8) !bool {
        const p = (try uriToPath(a, uri)) orelse return false;
        if (s.roots.items.len >= 32) return false;
        try s.roots.append(s.gpa, try s.gpa.dupe(u8, p));
        return true;
    }

    const At = struct { uri: []const u8, line: u32, character: u32 };

    pub fn atOf(params: ?json.ObjectMap) ?At {
        const uri = strOf(objOf(params, "textDocument"), "uri") orelse return null;
        const p = objOf(params, "position") orelse return null;
        const l = intOf(p, "line") orelse return null;
        const c = intOf(p, "character") orelse return null;
        if (l < 0 or c < 0 or l > std.math.maxInt(u32) or c > std.math.maxInt(u32)) return null;
        return .{ .uri = uri, .line = @intCast(l), .character = @intCast(c) };
    }

    pub fn indexFor(s: *Server, a: Allocator, uri: []const u8) !?struct { idx: *const Index, text: ?[]const u8, path: []const u8 } {
        const path = (try uriToPath(a, uri)) orelse return null;
        if (s.docs.getPtr(path)) |d| return .{ .idx = &d.index, .text = d.text, .path = path };
        if (s.ws.getPtr(path)) |f| return .{ .idx = &f.index, .text = null, .path = path };
        return null;
    }

    fn onDocumentSymbol(s: *Server, a: Allocator, params: ?json.ObjectMap) !Reply {
        const uri = strOf(objOf(params, "textDocument"), "uri") orelse return bad("no textDocument.uri");
        const f = (try s.indexFor(a, uri)) orelse return .{ .ok = "[]" };
        const tree = try dsTree(a, f.idx.syms, null);
        return .{ .ok = try json.Stringify.valueAlloc(a, tree, .{}) };
    }

    const DS = struct {
        name: []const u8,
        detail: []const u8,
        kind: u8,
        range: Rng,
        selectionRange: Rng,
        children: []const DS,
    };

    fn dsTree(a: Allocator, syms: []const Sym, parent: ?u32) Allocator.Error![]const DS {
        var out: std.ArrayList(DS) = .empty;
        for (syms, 0..) |sym, i| {
            if (sym.parent != parent) continue;
            try out.append(a, .{
                .name = sym.label,
                .detail = sym.sig,
                .kind = @backingInt(sym.kind),
                .range = sym.range,
                .selectionRange = sym.sel,
                .children = try dsTree(a, syms, @intCast(i)),
            });
        }
        return out.toOwnedSlice(a);
    }

    /// The name under the cursor and the namespaces around it.
    pub const Target = struct { name: []const u8, chain: []const []const u8 };

    fn targetAt(a: Allocator, f: anytype, text_: []const u8, line: u32, ch: u32) !?Target {
        const off = offsetAt(text_, line, ch);
        const name = wordAt(text_, off) orelse return null;
        // The namespaces that contain the cursor, inner first.
        var chain: std.ArrayList([]const u8) = .empty;
        var best: ?usize = null;
        for (f.idx.syms, 0..) |sym, i| {
            if (sym.kind != .namespace or off < sym.off_s or off >= sym.off_e) continue;
            if (best == null or sym.off_s >= f.idx.syms[best.?].off_s) best = i;
        }
        var cur: ?u32 = if (best) |b| @intCast(b) else null;
        while (cur) |c| {
            try chain.append(a, f.idx.syms[c].qname);
            cur = f.idx.syms[c].parent;
        }
        return .{ .name = name, .chain = try chain.toOwnedSlice(a) };
    }

    pub fn lookup(s: *Server, a: Allocator, t: Target, want_proc: bool) ![]const Hit {
        var cands: std.ArrayList([]const u8) = .empty;
        if (!std.mem.startsWith(u8, t.name, "::")) {
            for (t.chain) |ns| try cands.append(a, try std.fmt.allocPrint(a, "{s}::{s}", .{ ns, t.name }));
            try cands.append(a, try std.fmt.allocPrint(a, "::{s}", .{t.name}));
        } else try cands.append(a, t.name);
        for (cands.items) |q| {
            var hits: std.ArrayList(Hit) = .empty;
            var di = s.docs.iterator();
            while (di.next()) |e| try collect(a, &hits, e.value_ptr.uri, e.value_ptr.index.syms, q, want_proc);
            var wi = s.ws.iterator();
            while (wi.next()) |e| {
                if (s.docs.contains(e.key_ptr.*)) continue;
                if (s.expired()) break;
                try collect(a, &hits, e.value_ptr.uri, e.value_ptr.index.syms, q, want_proc);
            }
            if (hits.items.len > 0) return hits.toOwnedSlice(a);
        }
        return &.{};
    }

    fn collect(a: Allocator, hits: *std.ArrayList(Hit), uri: []const u8, syms: []const Sym, q: []const u8, want_proc: bool) !void {
        for (syms) |*sym| {
            if (hits.items.len >= max_results) return;
            if (want_proc and sym.kind != .function) continue;
            if (std.mem.eql(u8, sym.qname, q)) try hits.append(a, .{ .uri = uri, .sym = sym });
        }
    }

    fn onDefinition(s: *Server, a: Allocator, params: ?json.ObjectMap) !Reply {
        const at = atOf(params) orelse return bad("no position");
        const f = (try s.indexFor(a, at.uri)) orelse return .{ .ok = "null" };
        const t = f.text orelse return .{ .ok = "null" };
        const target = (try targetAt(a, f, t, at.line, at.character)) orelse return .{ .ok = "null" };
        const hits = try s.lookup(a, target, true);
        const locs = try a.alloc(Loc, hits.len);
        for (hits, locs) |h, *o| o.* = .{ .uri = h.uri, .range = h.sym.sel };
        return .{ .ok = try json.Stringify.valueAlloc(a, locs, .{}) };
    }

    // ---- References, implementations, and call hierarchy ----

    const IdxRef = struct { uri: []const u8, idx: *const Index };

    fn allIndexes(s: *Server, a: Allocator) ![]const IdxRef {
        var out: std.ArrayList(IdxRef) = .empty;
        var di = s.docs.iterator();
        while (di.next()) |e| try out.append(a, .{ .uri = e.value_ptr.uri, .idx = &e.value_ptr.index });
        var wi = s.ws.iterator();
        while (wi.next()) |e| {
            if (s.docs.contains(e.key_ptr.*)) continue;
            try out.append(a, .{ .uri = e.value_ptr.uri, .idx = &e.value_ptr.index });
        }
        return out.toOwnedSlice(a);
    }

    /// The procs by qualified name, and the methods by `\x00` and label.
    const Defs = std.StringHashMapUnmanaged(std.ArrayList(Hit));

    fn defKey(a: Allocator, sym: *const Sym) ![]const u8 {
        if (sym.kind == .method) return std.fmt.allocPrint(a, "\x00{s}", .{sym.label});
        return sym.qname;
    }

    fn buildDefs(s: *Server, a: Allocator, all: []const IdxRef) !Defs {
        _ = s;
        var defs: Defs = .empty;
        for (all) |r| {
            for (r.idx.syms) |*sym| {
                if (sym.kind != .function and sym.kind != .method) continue;
                const g = try defs.getOrPut(a, try defKey(a, sym));
                if (!g.found_existing) g.value_ptr.* = .empty;
                try g.value_ptr.append(a, .{ .uri = r.uri, .sym = sym });
            }
        }
        return defs;
    }

    fn tailOf(n: []const u8) []const u8 {
        const i = std.mem.lastIndexOf(u8, n, "::") orelse return n;
        return n[i + 2 ..];
    }

    /// The qualified name that a call resolves to, from the inner
    /// namespace out to the global one.
    fn resolveCall(a: Allocator, defs: *const Defs, c: Call) !?[]const u8 {
        if (std.mem.startsWith(u8, c.name, "::")) return if (defs.contains(c.name)) c.name else null;
        var ns = c.ns;
        while (true) {
            const q = try std.fmt.allocPrint(a, "{s}::{s}", .{ ns, c.name });
            if (defs.contains(q)) return q;
            if (ns.len == 0) return null;
            ns = ns[0 .. std.mem.lastIndexOf(u8, ns, "::") orelse 0];
        }
    }

    fn callMatches(a: Allocator, defs: *const Defs, c: Call, t: *const Sym) !bool {
        if (t.kind == .method) return c.meth and std.mem.eql(u8, c.name, t.label);
        if (c.meth or !std.mem.eql(u8, tailOf(c.name), tailOf(t.qname))) return false;
        const q = (try resolveCall(a, defs, c)) orelse return false;
        return std.mem.eql(u8, q, t.qname);
    }

    fn posLe(x: Pos, y: Pos) bool {
        return x.line < y.line or (x.line == y.line and x.character <= y.character);
    }

    /// True when the word before the cursor word is `my` or `$name`:
    /// the cursor word then is a method name.
    fn afterObject(text_: []const u8, word_s: usize) bool {
        var i = word_s;
        while (i > 0 and (text_[i - 1] == ' ' or text_[i - 1] == '\t')) i -= 1;
        const e = i;
        while (i > 0 and !std.ascii.isWhitespace(text_[i - 1]) and text_[i - 1] != '[' and text_[i - 1] != ';') i -= 1;
        if (i == e) return false;
        const tok = text_[i..e];
        return tok[0] == '$' or std.mem.eql(u8, tok, "my");
    }

    fn methodsNamed(a: Allocator, all: []const IdxRef, label: []const u8) ![]const Hit {
        var out: std.ArrayList(Hit) = .empty;
        for (all) |r| for (r.idx.syms) |*sym| {
            if (out.items.len >= max_results) return out.toOwnedSlice(a);
            if (sym.kind == .method and std.mem.eql(u8, sym.label, label)) try out.append(a, .{ .uri = r.uri, .sym = sym });
        };
        return out.toOwnedSlice(a);
    }

    /// The procs or methods that the cursor names: a definition under the
    /// cursor, or the definitions that the word resolves to.
    fn symsAt(s: *Server, a: Allocator, all: []const IdxRef, at: At) ![]const Hit {
        const f = (try s.indexFor(a, at.uri)) orelse return &.{};
        const t = f.text orelse return &.{};
        const cur: Pos = .{ .line = at.line, .character = at.character };
        for (f.idx.syms) |*sym| {
            if (sym.kind != .function and sym.kind != .method) continue;
            if (posLe(sym.sel.start, cur) and posLe(cur, sym.sel.end)) {
                const h = try a.alloc(Hit, 1);
                h[0] = .{ .uri = at.uri, .sym = sym };
                return h;
            }
        }
        const target = (try targetAt(a, f, t, at.line, at.character)) orelse return &.{};
        const ws = wordAt(t, offsetAt(t, at.line, at.character)).?;
        const w_s = @intFromPtr(ws.ptr) - @intFromPtr(t.ptr);
        if (afterObject(t, w_s)) {
            const m = try methodsNamed(a, all, target.name);
            if (m.len > 0) return m;
        }
        const hits = try s.lookup(a, target, true);
        if (hits.len > 0) return hits;
        return methodsNamed(a, all, target.name);
    }

    const Loc = struct { uri: []const u8, range: Rng };

    fn onReferences(s: *Server, a: Allocator, params: ?json.ObjectMap) !Reply {
        const at = atOf(params) orelse return bad("no position");
        const all = try s.allIndexes(a);
        const targets = try s.symsAt(a, all, at);
        if (targets.len == 0) return .{ .ok = "[]" };
        var defs = try s.buildDefs(a, all);
        var out: std.ArrayList(Loc) = .empty;
        var include = false;
        if (objOf(params, "context")) |c| if (c.get("includeDeclaration")) |v| {
            include = v == .bool and v.bool;
        };
        if (include) {
            const key = try defKey(a, targets[0].sym);
            if (defs.get(key)) |l| for (l.items) |h| try out.append(a, .{ .uri = h.uri, .range = h.sym.sel });
        }
        var n: usize = 0;
        outer: for (all) |r| {
            if (s.expired()) break;
            for (r.idx.calls) |c| {
                n += 1;
                if (n % 256 == 0 and s.expired()) break :outer;
                if (out.items.len >= max_results) break :outer;
                for (targets) |t| {
                    if (try callMatches(a, &defs, c, t.sym)) {
                        try out.append(a, .{ .uri = r.uri, .range = c.range });
                        break;
                    }
                }
            }
        }
        return .{ .ok = try json.Stringify.valueAlloc(a, out.items, .{}) };
    }

    fn onImplementation(s: *Server, a: Allocator, params: ?json.ObjectMap) !Reply {
        const at = atOf(params) orelse return bad("no position");
        const all = try s.allIndexes(a);
        const f = (try s.indexFor(a, at.uri)) orelse return .{ .ok = "null" };
        const t = f.text orelse return .{ .ok = "null" };
        const target = (try targetAt(a, f, t, at.line, at.character)) orelse return .{ .ok = "null" };
        const ws = wordAt(t, offsetAt(t, at.line, at.character)).?;
        const w_s = @intFromPtr(ws.ptr) - @intFromPtr(t.ptr);
        const cur: Pos = .{ .line = at.line, .character = at.character };
        var on_method = afterObject(t, w_s);
        for (f.idx.syms) |sym| {
            if (sym.kind == .method and posLe(sym.sel.start, cur) and posLe(cur, sym.sel.end)) on_method = true;
        }
        const procs = try s.lookup(a, target, true);
        var hits: []const Hit = &.{};
        if (on_method or procs.len == 0) hits = try methodsNamed(a, all, target.name);
        if (hits.len == 0) hits = procs;
        const locs = try a.alloc(Loc, hits.len);
        for (hits, locs) |h, *o| o.* = .{ .uri = h.uri, .range = h.sym.sel };
        return .{ .ok = try json.Stringify.valueAlloc(a, locs, .{}) };
    }

    const Item = struct {
        name: []const u8,
        kind: u8,
        detail: []const u8,
        uri: []const u8,
        range: Rng,
        selectionRange: Rng,
    };

    fn itemOf(h: Hit) Item {
        return .{ .name = h.sym.label, .kind = @backingInt(h.sym.kind), .detail = h.sym.qname, .uri = h.uri, .range = h.sym.range, .selectionRange = h.sym.sel };
    }

    fn onPrepareCall(s: *Server, a: Allocator, params: ?json.ObjectMap) !Reply {
        const at = atOf(params) orelse return bad("no position");
        const all = try s.allIndexes(a);
        const hits = try s.symsAt(a, all, at);
        if (hits.len == 0) return .{ .ok = "null" };
        const items = try a.alloc(Item, hits.len);
        for (hits, items) |h, *o| o.* = itemOf(h);
        return .{ .ok = try json.Stringify.valueAlloc(a, items, .{}) };
    }

    const Found = struct { ref: IdxRef, at: u32 };

    /// The proc or method that an item of the hierarchy names.
    fn findItem(s: *Server, a: Allocator, params: ?json.ObjectMap) !?Found {
        const item = objOf(params, "item") orelse return null;
        const uri = strOf(item, "uri") orelse return null;
        const st = objOf(objOf(item, "selectionRange"), "start") orelse return null;
        const line = intOf(st, "line") orelse return null;
        const ch = intOf(st, "character") orelse return null;
        const f = (try s.indexFor(a, uri)) orelse return null;
        for (f.idx.syms, 0..) |sym, i| {
            if (sym.kind != .function and sym.kind != .method) continue;
            if (sym.sel.start.line == line and sym.sel.start.character == ch)
                return .{ .ref = .{ .uri = uri, .idx = f.idx }, .at = @intCast(i) };
        }
        return null;
    }

    fn onIncoming(s: *Server, a: Allocator, params: ?json.ObjectMap) !Reply {
        const found = (try s.findItem(a, params)) orelse return .{ .ok = "[]" };
        const t = &found.ref.idx.syms[found.at];
        const all = try s.allIndexes(a);
        var defs = try s.buildDefs(a, all);
        const Group = struct { r: IdxRef, encl: u32, ranges: std.ArrayList(Rng) };
        var groups: std.ArrayList(Group) = .empty;
        var n: usize = 0;
        outer: for (all) |r| {
            if (s.expired()) break;
            for (r.idx.calls) |c| {
                n += 1;
                if (n % 256 == 0 and s.expired()) break :outer;
                const encl = c.encl orelse continue;
                if (!try callMatches(a, &defs, c, t)) continue;
                var g: ?*Group = null;
                for (groups.items) |*x| {
                    if (x.r.idx == r.idx and x.encl == encl) g = x;
                }
                if (g == null) {
                    if (groups.items.len >= max_results) break :outer;
                    try groups.append(a, .{ .r = r, .encl = encl, .ranges = .empty });
                    g = &groups.items[groups.items.len - 1];
                }
                if (g.?.ranges.items.len < 200) try g.?.ranges.append(a, c.range);
            }
        }
        const Out = struct { from: Item, fromRanges: []const Rng };
        const outs = try a.alloc(Out, groups.items.len);
        for (groups.items, outs) |g, *o| o.* = .{
            .from = itemOf(.{ .uri = g.r.uri, .sym = &g.r.idx.syms[g.encl] }),
            .fromRanges = g.ranges.items,
        };
        return .{ .ok = try json.Stringify.valueAlloc(a, outs, .{}) };
    }

    fn onOutgoing(s: *Server, a: Allocator, params: ?json.ObjectMap) !Reply {
        const found = (try s.findItem(a, params)) orelse return .{ .ok = "[]" };
        const all = try s.allIndexes(a);
        var defs = try s.buildDefs(a, all);
        const Group = struct { h: Hit, ranges: std.ArrayList(Rng) };
        var groups: std.ArrayList(Group) = .empty;
        var n: usize = 0;
        for (found.ref.idx.calls) |c| {
            n += 1;
            if (n % 256 == 0 and s.expired()) break;
            if (c.encl == null or c.encl.? != found.at) continue;
            const key: ?[]const u8 = if (c.meth) try std.fmt.allocPrint(a, "\x00{s}", .{c.name}) else try resolveCall(a, &defs, c);
            const list = defs.get(key orelse continue) orelse continue;
            for (list.items) |h| {
                var g: ?*Group = null;
                for (groups.items) |*x| {
                    if (x.h.sym == h.sym) g = x;
                }
                if (g == null) {
                    if (groups.items.len >= max_results) break;
                    try groups.append(a, .{ .h = h, .ranges = .empty });
                    g = &groups.items[groups.items.len - 1];
                }
                if (g.?.ranges.items.len < 200) try g.?.ranges.append(a, c.range);
            }
        }
        const Out = struct { to: Item, fromRanges: []const Rng };
        const outs = try a.alloc(Out, groups.items.len);
        for (groups.items, outs) |g, *o| o.* = .{ .to = itemOf(g.h), .fromRanges = g.ranges.items };
        return .{ .ok = try json.Stringify.valueAlloc(a, outs, .{}) };
    }

    fn onHover(s: *Server, a: Allocator, params: ?json.ObjectMap) !Reply {
        const at = atOf(params) orelse return bad("no position");
        const f = (try s.indexFor(a, at.uri)) orelse return .{ .ok = "null" };
        const t = f.text orelse return .{ .ok = "null" };
        const target = (try targetAt(a, f, t, at.line, at.character)) orelse return .{ .ok = "null" };
        var md: std.ArrayList(u8) = .empty;
        const hits = try s.lookup(a, target, true);
        if (hits.len > 0) {
            try md.print(a, "```tcl\n{s}\n```", .{hits[0].sym.sig});
            if (hits[0].sym.doc.len > 0) try md.print(a, "\n\n{s}", .{hits[0].sym.doc});
        } else if (reftable.entry(target.name)) |body| {
            try md.appendSlice(a, "```\n");
            var syn = reftable.lines(body, "syn");
            while (syn.next()) |l| try md.print(a, "{s}\n", .{l});
            try md.appendSlice(a, "```");
            var does = reftable.lines(body, "does");
            if (does.next()) |d| try md.print(a, "\n\n{s}", .{reftable.firstSentence(d)});
        } else return .{ .ok = "null" };
        return .{ .ok = try json.Stringify.valueAlloc(a, .{ .contents = .{ .kind = "markdown", .value = md.items } }, .{}) };
    }

    fn onWorkspaceSymbol(s: *Server, a: Allocator, params: ?json.ObjectMap) !Reply {
        const q = strOf(params, "query") orelse "";
        const Info = struct { name: []const u8, kind: u8, location: struct { uri: []const u8, range: Rng }, containerName: []const u8 };
        var out: std.ArrayList(Info) = .empty;
        var di = s.docs.iterator();
        while (di.next()) |e| try wsCollect(a, &out, e.value_ptr.uri, e.value_ptr.index.syms, q);
        var wi = s.ws.iterator();
        while (wi.next()) |e| {
            if (s.docs.contains(e.key_ptr.*)) continue;
            try wsCollect(a, &out, e.value_ptr.uri, e.value_ptr.index.syms, q);
        }
        return .{ .ok = try json.Stringify.valueAlloc(a, out.items, .{}) };
    }

    fn wsCollect(a: Allocator, out: anytype, uri: []const u8, syms: []const Sym, q: []const u8) !void {
        for (syms) |sym| {
            if (out.items.len >= max_results) return;
            if (sym.kind != .function and sym.kind != .class) continue;
            if (q.len > 0 and std.ascii.findIgnoreCase(sym.qname, q) == null) continue;
            const ns = std.mem.lastIndexOf(u8, sym.qname, "::") orelse 0;
            try out.append(a, .{
                .name = sym.qname[@min(2, sym.qname.len)..],
                .kind = @backingInt(sym.kind),
                .location = .{ .uri = uri, .range = sym.sel },
                .containerName = sym.qname[0..ns],
            });
        }
    }
};

// ---- Helpers ----

fn isTclName(n: []const u8) bool {
    return std.mem.endsWith(u8, n, ".tcl") or std.mem.endsWith(u8, n, ".tm") or std.mem.endsWith(u8, n, ".test");
}

fn skipPath(p: []const u8) bool {
    var it = std.mem.splitAny(u8, p, "/\\");
    while (it.next()) |c| {
        if (c.len > 0 and c[0] == '.') return true;
        if (std.mem.eql(u8, c, "node_modules") or std.mem.eql(u8, c, "zig-out")) return true;
    }
    return false;
}

pub fn isWordByte(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_' or c == ':' or c >= 0x80;
}

/// The command name around byte `off`, or null.
pub fn wordAt(src: []const u8, off: usize) ?[]const u8 {
    var s = @min(off, src.len);
    var e = s;
    while (s > 0 and isWordByte(src[s - 1])) s -= 1;
    while (e < src.len and isWordByte(src[e])) e += 1;
    while (e > s and src[e - 1] == ':') e -= 1;
    while (s < e and src[s] == ':' and !(s + 1 < e and src[s + 1] == ':')) s += 1;
    if (e == s) return null;
    return src[s..e];
}

fn log(comptime fmt: []const u8, args: anytype) void {
    if (@import("builtin").is_test) return;
    std.debug.print("ztcl lsp: " ++ fmt ++ "\n", args);
}

pub fn strOf(o: ?json.ObjectMap, key: []const u8) ?[]const u8 {
    const v = (o orelse return null).get(key) orelse return null;
    return if (v == .string) v.string else null;
}

fn intOf(o: ?json.ObjectMap, key: []const u8) ?i64 {
    const v = (o orelse return null).get(key) orelse return null;
    return if (v == .integer) v.integer else null;
}

pub fn objOf(o: ?json.ObjectMap, key: []const u8) ?json.ObjectMap {
    const v = (o orelse return null).get(key) orelse return null;
    return if (v == .object) v.object else null;
}

fn listOf(o: ?json.ObjectMap, key: []const u8) []const json.Value {
    const v = (o orelse return &.{}).get(key) orelse return &.{};
    return if (v == .array) v.array.items else &.{};
}

/// Serves the protocol on `in` and `out`. It returns the exit code.
pub fn serve(gpa: Allocator, io: std.Io, in: *std.Io.Reader, out: *std.Io.Writer) !u8 {
    var s = Server.init(gpa, io);
    defer s.deinit();
    while (true) {
        const fr = readFrame(in, gpa, max_message) catch |e| switch (e) {
            error.BadHeader => {
                log("bad header", .{});
                continue;
            },
            error.OutOfMemory => {
                log("out of memory", .{});
                continue;
            },
        };
        switch (fr) {
            .eof => return s.exit_code,
            .skipped => log("message over {d} bytes dropped", .{max_message}),
            .body => |b| {
                defer gpa.free(b);
                const go = s.handle(b, out) catch |e| blk: {
                    if (e == error.WriteFailed) return s.exit_code;
                    log("request failed: {s}", .{@errorName(e)});
                    break :blk true;
                };
                if (!go) return s.exit_code;
            },
        }
    }
}

// ---- Tests ----

const testing = std.testing;

fn msgOf(a: Allocator, raw: []const u8) ![]u8 {
    return std.fmt.allocPrint(a, "Content-Length: {d}\r\n\r\n{s}", .{ raw.len, raw });
}

/// Sends the messages and returns what the server writes.
pub fn run(s: *Server, a: Allocator, msgs: []const []const u8) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(a);
    for (msgs) |m| _ = try s.handle(m, &out.writer);
    return out.toOwnedSlice();
}

fn has(hay: []const u8, needle: []const u8) bool {
    return std.mem.indexOf(u8, hay, needle) != null;
}

const init_msg =
    \\{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"rootUri":null}}
;

test "framing reads a message and skips a huge one" {
    const a = testing.allocator;
    var r: std.Io.Reader = .fixed("Content-Length: 2\r\n\r\n{}Content-Length: 5\r\n\r\nabcdeContent-Length: 1\r\n\r\nx");
    const f1 = try readFrame(&r, a, 4);
    defer a.free(f1.body);
    try testing.expectEqualStrings("{}", f1.body);
    const f2 = try readFrame(&r, a, 4);
    try testing.expect(f2 == .skipped);
    const f3 = try readFrame(&r, a, 4);
    defer a.free(f3.body);
    try testing.expectEqualStrings("x", f3.body);
    try testing.expect((try readFrame(&r, a, 4)) == .eof);
}

test "framing survives bad headers" {
    const a = testing.allocator;
    var r: std.Io.Reader = .fixed("Content-Length: abc\r\n\r\nContent-Length: 1\r\n\r\ny");
    try testing.expectError(error.BadHeader, readFrame(&r, a, 100));
    const f = try readFrame(&r, a, 100);
    defer a.free(f.body);
    try testing.expectEqualStrings("y", f.body);
    var short: std.Io.Reader = .fixed("Content-Length: 50\r\n\r\nabc");
    try testing.expect((try readFrame(&short, a, 100)) == .eof);
}

test "bad messages get an error and never stop the server" {
    const a = testing.allocator;
    var s = Server.init(a, null);
    defer s.deinit();
    const deep: [100]u8 = @splat(0x5b);
    const out = try run(&s, a, &.{ "not json", "[1]", &deep, "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"textDocument/hover\",\"params\":{}}", init_msg });
    defer a.free(out);
    try testing.expect(has(out, "-32700"));
    try testing.expect(has(out, "-32600"));
    try testing.expect(has(out, "-32002"));
    try testing.expect(has(out, "documentSymbolProvider"));
}

test "shutdown and exit" {
    const a = testing.allocator;
    var s = Server.init(a, null);
    defer s.deinit();
    const out = try run(&s, a, &.{ init_msg, "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"shutdown\"}" });
    defer a.free(out);
    var sink: std.Io.Writer.Allocating = .init(a);
    defer sink.deinit();
    try testing.expect(!(try s.handle("{\"jsonrpc\":\"2.0\",\"method\":\"exit\"}", &sink.writer)));
    try testing.expectEqual(@as(u8, 0), s.exit_code);
}

const sample =
    \\# Adds two numbers.
    \\# Second line.
    \\proc add {a b} {
    \\    expr {$a + $b}
    \\}
    \\namespace eval util {
    \\    proc helper {x} { return $x }
    \\    proc run {} { helper 1 }
    \\    namespace eval deep {
    \\        proc leaf {} {}
    \\    }
    \\}
    \\oo::class create Counter {
    \\    method bump {} { }
    \\}
    \\add 1 2
;

test "index finds procs, namespaces, and classes with nesting" {
    const a = testing.allocator;
    var idx = try Index.build(a, sample);
    defer idx.deinit();
    try testing.expectEqual(@as(usize, 0), idx.diags.len);
    try testing.expectEqual(@as(usize, 8), idx.syms.len);
    try testing.expectEqualStrings("::add", idx.syms[0].qname);
    try testing.expectEqualStrings("Adds two numbers.\nSecond line.", idx.syms[0].doc);
    try testing.expectEqualStrings("proc add {a b}", idx.syms[0].sig);
    try testing.expectEqualStrings("::util::helper", idx.syms[2].qname);
    try testing.expectEqual(@as(?u32, 1), idx.syms[2].parent);
    try testing.expectEqualStrings("::util::deep::leaf", idx.syms[5].qname);
    try testing.expectEqual(Kind.class, idx.syms[6].kind);
    try testing.expectEqual(Kind.method, idx.syms[7].kind);
    try testing.expectEqual(@as(u32, 2), idx.syms[0].sel.start.line);
}

test "diagnostics for a missing brace, bracket, and quote" {
    const a = testing.allocator;
    const cases = [_][]const u8{
        "proc a {} {\n  puts hi\n",
        "puts [string length abc\n",
        "puts \"abc\nputs def\n",
        "proc f {} {\n  set x \"abc\n}\n",
    };
    for (cases) |c| {
        var idx = try Index.build(a, c);
        defer idx.deinit();
        try testing.expect(idx.diags.len >= 1);
    }
    var ok = try Index.build(a, "proc a {} { puts [x] }\n");
    defer ok.deinit();
    try testing.expectEqual(@as(usize, 0), ok.diags.len);
}

test "UTF-16 positions" {
    const t = "# é😀\nproc é {} {}\n";
    // The emoji is 4 bytes and 2 UTF-16 units.
    var l = try Lines.init(testing.allocator, t);
    defer testing.allocator.free(l.starts);
    const emoji_end = std.mem.indexOf(u8, t, "\n").?;
    try testing.expectEqual(@as(u32, 5), l.pos(emoji_end).character);
    try testing.expectEqual(emoji_end, offsetAt(t, 0, 5));
    const name = std.mem.indexOf(u8, t, "é {").?;
    try testing.expectEqual(name, offsetAt(t, 1, 5));
    try testing.expectEqual(@as(u32, 5), l.pos(name).character);
    try testing.expectEqual(t.len, offsetAt(t, 9, 0));
    var idx = try Index.build(testing.allocator, t);
    defer idx.deinit();
    try testing.expectEqual(@as(u32, 5), idx.syms[0].sel.start.character);
    try testing.expectEqual(@as(u32, 6), idx.syms[0].sel.end.character);
}

test "uri round trip" {
    const a = testing.allocator;
    const u = try pathToUriOn(a, "/tmp/a b/é.tcl", false);
    defer a.free(u);
    try testing.expectEqualStrings("file:///tmp/a%20b/%C3%A9.tcl", u);
    const p = (try uriToPathOn(a, u, false)).?;
    defer a.free(p);
    try testing.expectEqualStrings("/tmp/a b/é.tcl", p);
    try testing.expect((try uriToPath(a, "http://x/y")) == null);
}

test "uri round trip of a Windows path" {
    const a = testing.allocator;
    const cases = [_][2][]const u8{
        .{ "C:\\w\\a b\\x.tcl", "file:///C:/w/a%20b/x.tcl" },
        .{ "\\\\srv\\share\\x.tcl", "file://srv/share/x.tcl" },
    };
    for (cases) |c| {
        const u = try pathToUriOn(a, c[0], true);
        defer a.free(u);
        try testing.expectEqualStrings(c[1], u);
        const p = (try uriToPathOn(a, u, true)).?;
        defer a.free(p);
        try testing.expectEqualStrings(c[0], p);
    }
    // A client can write the colon of the drive as %3A.
    const p = (try uriToPathOn(a, "file:///c%3A/w/x.tcl", true)).?;
    defer a.free(p);
    try testing.expectEqualStrings("c:\\w\\x.tcl", p);
}

test "open, symbols, definition, hover, and workspace symbols" {
    const a = testing.allocator;
    var s = Server.init(a, null);
    defer s.deinit();
    try s.addWorkspaceText("/ws/lib.tcl", "# Library helper.\nproc libfn {n} { return $n }\nnamespace eval util { proc helper {} {} }\n");
    const open = try std.fmt.allocPrint(a,
        \\{{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{{"textDocument":{{"uri":"file:///ws/main.tcl","text":{f}}}}}}}
    , .{json.fmt(
        "namespace eval util {\n    proc run {} { helper }\n}\nlibfn 3\nputs hi\n",
        .{},
    )});
    defer a.free(open);
    const out = try run(&s, a, &.{
        init_msg,
        open,
        "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"textDocument/documentSymbol\",\"params\":{\"textDocument\":{\"uri\":\"file:///ws/main.tcl\"}}}",
        // `helper` inside `util` resolves to the workspace file.
        "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"textDocument/definition\",\"params\":{\"textDocument\":{\"uri\":\"file:///ws/main.tcl\"},\"position\":{\"line\":1,\"character\":22}}}",
        "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"textDocument/definition\",\"params\":{\"textDocument\":{\"uri\":\"file:///ws/main.tcl\"},\"position\":{\"line\":3,\"character\":2}}}",
        "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"textDocument/hover\",\"params\":{\"textDocument\":{\"uri\":\"file:///ws/main.tcl\"},\"position\":{\"line\":3,\"character\":2}}}",
        "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"textDocument/hover\",\"params\":{\"textDocument\":{\"uri\":\"file:///ws/main.tcl\"},\"position\":{\"line\":4,\"character\":1}}}",
        "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"workspace/symbol\",\"params\":{\"query\":\"HELP\"}}",
    });
    defer a.free(out);
    try testing.expect(has(out, "publishDiagnostics"));
    try testing.expect(has(out, "\"name\":\"util\""));
    try testing.expect(has(out, "\"name\":\"run\""));
    try testing.expect(has(out, "\"uri\":\"file:///ws/lib.tcl\""));
    try testing.expect(has(out, "proc libfn {n}"));
    try testing.expect(has(out, "Library helper."));
    try testing.expect(has(out, "puts"));
    try testing.expect(has(out, "\"containerName\":\"::util\""));
}

test "limits on open documents" {
    const a = testing.allocator;
    var s = Server.init(a, null);
    defer s.deinit();
    var sink: std.Io.Writer.Allocating = .init(a);
    defer sink.deinit();
    _ = try s.handle(init_msg, &sink.writer);
    var i: usize = 0;
    while (i < max_docs + 5) : (i += 1) {
        const m = try std.fmt.allocPrint(a, "{{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/didOpen\",\"params\":{{\"textDocument\":{{\"uri\":\"file:///d/{d}.tcl\",\"text\":\"\"}}}}}}", .{i});
        defer a.free(m);
        _ = try s.handle(m, &sink.writer);
    }
    try testing.expectEqual(max_docs, s.docs.count());
}

test "fuzz the message handler" {
    const a = testing.allocator;
    var s = Server.init(a, null);
    defer s.deinit();
    var sink: std.Io.Writer.Allocating = .init(a);
    defer sink.deinit();
    _ = try s.handle(init_msg, &sink.writer);
    var prng = std.Random.DefaultPrng.init(1165);
    const rnd = prng.random();
    const seeds = [_][]const u8{
        "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"textDocument/references\",\"params\":{\"textDocument\":{\"uri\":\"file:///x.tcl\"},\"position\":{\"line\":0,\"character\":1},\"context\":{\"includeDeclaration\":true}}}",
        "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"callHierarchy/incomingCalls\",\"params\":{\"item\":{\"uri\":\"file:///x.tcl\",\"selectionRange\":{\"start\":{\"line\":0,\"character\":5}}}}}",
        "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"textDocument/definition\",\"params\":{\"textDocument\":{\"uri\":\"file:///x.tcl\"},\"position\":{\"line\":0,\"character\":1}}}",
        "{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/didOpen\",\"params\":{\"textDocument\":{\"uri\":\"file:///x.tcl\",\"text\":\"proc a {} {\\n puts {x\"}}}",
    };
    var n: usize = 0;
    while (n < 400) : (n += 1) {
        const m = try a.dupe(u8, seeds[n % seeds.len]);
        defer a.free(m);
        for (0..3) |_| m[rnd.uintLessThan(usize, m.len)] = rnd.int(u8);
        sink.clearRetainingCapacity();
        _ = try s.handle(m, &sink.writer);
    }
    // Random text goes through the index.
    n = 0;
    while (n < 300) : (n += 1) {
        var buf: [64]u8 = undefined;
        const alphabet = "{}[]\"\\ \n;#procnamespaceeval x$";
        for (&buf) |*c| c.* = alphabet[rnd.uintLessThan(usize, alphabet.len)];
        var idx = try Index.build(a, &buf);
        idx.deinit();
    }
}

const nav_src =
    \\namespace eval util {
    \\    proc helper {x} { return $x }
    \\    proc run {} {
    \\        if {[helper 1] > 0} { helper 2 }
    \\        foreach i {1 2} { helper $i }
    \\    }
    \\}
    \\proc top {} { util::run; catch { util::helper 3 } }
    \\oo::class create Counter {
    \\    method bump {} { my step }
    \\    method step {} { }
    \\}
    \\set c [Counter new]
    \\$c bump
    \\util::run
    \\switch $c {
    \\    a { util::helper 4 }
    \\    default { }
    \\}
    \\
;

fn openNav(s: *Server, a: Allocator, uri: []const u8, text_: []const u8) ![]u8 {
    const open = try std.fmt.allocPrint(a,
        \\{{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{{"textDocument":{{"uri":"{s}","text":{f}}}}}}}
    , .{ uri, json.fmt(text_, .{}) });
    defer a.free(open);
    const init = try run(s, a, &.{ init_msg, open });
    return init;
}

fn mkreq(a: Allocator, id: u32, method: []const u8, params: []const u8) ![]u8 {
    return std.fmt.allocPrint(a, "{{\"jsonrpc\":\"2.0\",\"id\":{d},\"method\":\"{s}\",\"params\":{s}}}", .{ id, method, params });
}

fn count(hay: []const u8, needle: []const u8) usize {
    return std.mem.count(u8, hay, needle);
}

const nav_uri = "file:///ws/nav.tcl";
const ntd = "\"textDocument\":{\"uri\":\"file:///ws/nav.tcl\"}";

test "references find each call site of a proc" {
    const a = testing.allocator;
    var s = Server.init(a, null);
    defer s.deinit();
    a.free(try openNav(&s, a, nav_uri, nav_src));
    // `helper` at its definition: 5 calls, in bodies and in nested scripts.
    const r1 = try mkreq(a, 2, "textDocument/references", "{" ++ ntd ++ ",\"position\":{\"line\":1,\"character\":10},\"context\":{\"includeDeclaration\":false}}");
    defer a.free(r1);
    const r2 = try mkreq(a, 3, "textDocument/references", "{" ++ ntd ++ ",\"position\":{\"line\":1,\"character\":10},\"context\":{\"includeDeclaration\":true}}");
    defer a.free(r2);
    // A call site as the cursor: `util::run` on line 14.
    const r3 = try mkreq(a, 4, "textDocument/references", "{" ++ ntd ++ ",\"position\":{\"line\":14,\"character\":3},\"context\":{\"includeDeclaration\":false}}");
    defer a.free(r3);
    const out = try run(&s, a, &.{ r1, r2, r3 });
    defer a.free(out);
    var it = std.mem.splitSequence(u8, out, "Content-Length");
    _ = it.next();
    const o1 = it.next().?;
    const o2 = it.next().?;
    const o3 = it.next().?;
    try testing.expectEqual(@as(usize, 5), count(o1, "\"range\""));
    try testing.expectEqual(@as(usize, 6), count(o2, "\"range\""));
    // `util::run` is called by `top` and at the top level.
    try testing.expectEqual(@as(usize, 2), count(o3, "\"range\""));
}

test "references of a method and implementation" {
    const a = testing.allocator;
    var s = Server.init(a, null);
    defer s.deinit();
    a.free(try openNav(&s, a, nav_uri, nav_src));
    const r1 = try mkreq(a, 2, "textDocument/references", "{" ++ ntd ++ ",\"position\":{\"line\":10,\"character\":11},\"context\":{\"includeDeclaration\":false}}");
    defer a.free(r1);
    // `step` in `my step`.
    const r2 = try mkreq(a, 3, "textDocument/implementation", "{" ++ ntd ++ ",\"position\":{\"line\":9,\"character\":25}}");
    defer a.free(r2);
    // `bump` in `$c bump`.
    const r3 = try mkreq(a, 4, "textDocument/implementation", "{" ++ ntd ++ ",\"position\":{\"line\":13,\"character\":4}}");
    defer a.free(r3);
    // A proc name: the same as definition.
    const r4 = try mkreq(a, 5, "textDocument/implementation", "{" ++ ntd ++ ",\"position\":{\"line\":14,\"character\":9}}");
    defer a.free(r4);
    const out = try run(&s, a, &.{ r1, r2, r3, r4 });
    defer a.free(out);
    var it = std.mem.splitSequence(u8, out, "Content-Length");
    _ = it.next();
    const o1 = it.next().?;
    const o2 = it.next().?;
    const o3 = it.next().?;
    const o4 = it.next().?;
    try testing.expectEqual(@as(usize, 1), count(o1, "\"range\""));
    try testing.expect(has(o1, "\"line\":9"));
    try testing.expect(has(o2, "\"start\":{\"line\":10,\"character\":11}"));
    try testing.expect(has(o3, "\"start\":{\"line\":9,\"character\":11}"));
    try testing.expect(has(o4, "\"start\":{\"line\":2,\"character\":9}"));
}

test "call hierarchy has incoming and outgoing calls" {
    const a = testing.allocator;
    var s = Server.init(a, null);
    defer s.deinit();
    a.free(try openNav(&s, a, nav_uri, nav_src));
    const item_helper = "{\"item\":{\"uri\":\"" ++ nav_uri ++ "\",\"selectionRange\":{\"start\":{\"line\":1,\"character\":9},\"end\":{\"line\":1,\"character\":15}}}}";
    const item_top = "{\"item\":{\"uri\":\"" ++ nav_uri ++ "\",\"selectionRange\":{\"start\":{\"line\":7,\"character\":5},\"end\":{\"line\":7,\"character\":8}}}}";
    const item_step = "{\"item\":{\"uri\":\"" ++ nav_uri ++ "\",\"selectionRange\":{\"start\":{\"line\":10,\"character\":11},\"end\":{\"line\":10,\"character\":15}}}}";
    const m1 = try mkreq(a, 2, "textDocument/prepareCallHierarchy", "{" ++ ntd ++ ",\"position\":{\"line\":7,\"character\":6}}");
    defer a.free(m1);
    const m2 = try mkreq(a, 3, "callHierarchy/incomingCalls", item_helper);
    defer a.free(m2);
    const m3 = try mkreq(a, 4, "callHierarchy/outgoingCalls", item_top);
    defer a.free(m3);
    const m4 = try mkreq(a, 5, "callHierarchy/incomingCalls", item_step);
    defer a.free(m4);
    const out = try run(&s, a, &.{ m1, m2, m3, m4 });
    defer a.free(out);
    var it = std.mem.splitSequence(u8, out, "Content-Length");
    _ = it.next();
    const o1 = it.next().?;
    const o2 = it.next().?;
    const o3 = it.next().?;
    const o4 = it.next().?;
    try testing.expect(has(o1, "\"name\":\"top\"") and has(o1, "\"kind\":12"));
    // `run` calls helper 3 times, `top` once, and the switch at top level once.
    try testing.expectEqual(@as(usize, 2), count(o2, "\"from\""));
    try testing.expect(has(o2, "\"name\":\"run\"") and has(o2, "\"name\":\"top\""));
    try testing.expectEqual(@as(usize, 2), count(o3, "\"to\""));
    try testing.expect(has(o3, "\"name\":\"run\"") and has(o3, "\"name\":\"helper\""));
    try testing.expect(has(o4, "\"name\":\"bump\""));
}

test "a workspace file that changes on disk is read again" {
    const a = testing.allocator;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "lib.tcl", .data = "proc oldname {} {}\n" });
    const root = try tmp.dir.realPathFileAlloc(io, ".", a);
    defer a.free(root);
    const init = try std.fmt.allocPrint(a, "{{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{{\"rootPath\":{f}}}}}", .{json.fmt(root, .{})});
    defer a.free(init);
    var s = Server.init(a, io);
    defer s.deinit();
    a.free(try run(&s, a, &.{init}));
    s.scanRoots();
    const q_old = "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"workspace/symbol\",\"params\":{\"query\":\"oldname\"}}";
    const q_new = "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"workspace/symbol\",\"params\":{\"query\":\"newname\"}}";
    const o1 = try run(&s, a, &.{q_old});
    defer a.free(o1);
    try testing.expect(has(o1, "oldname"));
    // The mtime of the stored file is made older: a tool edited the file.
    try tmp.dir.writeFile(io, .{ .sub_path = "lib.tcl", .data = "proc newname {} {}\n" });
    var wi = s.ws.valueIterator();
    while (wi.next()) |f| f.mtime -= 1;
    const o2 = try run(&s, a, &.{ q_old, q_new });
    defer a.free(o2);
    try testing.expectEqual(@as(usize, 1), count(o2, "newname"));
    try testing.expect(!has(o2, "\"name\":\"oldname\""));
    // A new file comes by a watched-files message.
    try tmp.dir.writeFile(io, .{ .sub_path = "extra.tcl", .data = "proc fromwatch {} {}\n" });
    const extra = try std.fs.path.join(a, &.{ root, "extra.tcl" });
    defer a.free(extra);
    const uri = try pathToUri(a, extra);
    defer a.free(uri);
    const note = try std.fmt.allocPrint(a, "{{\"jsonrpc\":\"2.0\",\"method\":\"workspace/didChangeWatchedFiles\",\"params\":{{\"changes\":[{{\"uri\":\"{s}\",\"type\":1}}]}}}}", .{uri});
    defer a.free(note);
    const o3 = try run(&s, a, &.{ note, "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"workspace/symbol\",\"params\":{\"query\":\"fromwatch\"}}" });
    defer a.free(o3);
    try testing.expect(has(o3, "fromwatch"));
    // A deleted file leaves the index.
    try tmp.dir.deleteFile(io, "extra.tcl");
    const o4 = try run(&s, a, &.{"{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"workspace/symbol\",\"params\":{\"query\":\"fromwatch\"}}"});
    defer a.free(o4);
    try testing.expect(!has(o4, "\"name\":\"fromwatch\""));
    // A save of a file that is not open reads it again.
    try tmp.dir.writeFile(io, .{ .sub_path = "lib.tcl", .data = "proc saved {} {}\n" });
    const lib = try std.fs.path.join(a, &.{ root, "lib.tcl" });
    defer a.free(lib);
    const lib_uri = try pathToUri(a, lib);
    defer a.free(lib_uri);
    const save = try std.fmt.allocPrint(a, "{{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/didSave\",\"params\":{{\"textDocument\":{{\"uri\":\"{s}\"}}}}}}", .{lib_uri});
    defer a.free(save);
    const o5 = try run(&s, a, &.{ save, "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"workspace/symbol\",\"params\":{\"query\":\"saved\"}}" });
    defer a.free(o5);
    try testing.expect(has(o5, "\"name\":\"saved\""));
}

test "a request that uses its time budget returns a partial answer" {
    const a = testing.allocator;
    var s = Server.init(a, testing.io);
    defer s.deinit();
    var i: usize = 0;
    while (i < 200) : (i += 1) {
        const path = try std.fmt.allocPrint(a, "/ws/f{d}.tcl", .{i});
        defer a.free(path);
        const src = try std.fmt.allocPrint(a, "proc p{d} {{}} {{ helper }}\n", .{i});
        defer a.free(src);
        try s.addWorkspaceText(path, src);
    }
    try s.addWorkspaceText("/ws/h.tcl", "proc helper {} {}\n");
    a.free(try openNav(&s, a, "file:///ws/main.tcl", "proc helper {} {}\nhelper\n"));
    const r = try mkreq(a, 2, "textDocument/references", "{\"textDocument\":{\"uri\":\"file:///ws/main.tcl\"},\"position\":{\"line\":1,\"character\":2},\"context\":{\"includeDeclaration\":false}}");
    defer a.free(r);
    const full = try run(&s, a, &.{r});
    defer a.free(full);
    try testing.expect(count(full, "\"range\"") >= 201);
    s.budget_ns = 0;
    const cut = try run(&s, a, &.{r});
    defer a.free(cut);
    try testing.expect(has(cut, "\"result\":["));
    try testing.expect(count(cut, "\"range\"") < count(full, "\"range\""));
}
