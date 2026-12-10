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
//! diagnostic at the position of the open delimiter.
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

pub const usage =
    \\usage: ztcl lsp
    \\
    \\Serves the Language Server Protocol on stdin and stdout, for an editor.
    \\It gives diagnostics, document symbols, go to definition, hover, and
    \\workspace symbols for Tcl files. It never runs the code of a file.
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
fn utf16Len(s: []const u8) u32 {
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
const Lines = struct {
    starts: []const usize,
    src: []const u8,

    fn init(a: Allocator, src: []const u8) !Lines {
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

    fn rng(l: Lines, s: usize, e: usize) Rng {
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
pub fn uriToPath(a: Allocator, uri: []const u8) !?[]u8 {
    const pre = "file://";
    if (!std.mem.startsWith(u8, uri, pre)) return null;
    var rest = uri[pre.len..];
    // A host part, such as `localhost`, ends at the first slash.
    const slash = std.mem.indexOfScalar(u8, rest, '/') orelse return null;
    rest = rest[slash..];
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < rest.len) : (i += 1) {
        if (rest[i] == '%' and i + 2 < rest.len + 0 and hexVal(rest[i + 1]) != null and hexVal(rest[i + 2]) != null) {
            try out.append(a, hexVal(rest[i + 1]).? * 16 + hexVal(rest[i + 2]).?);
            i += 2;
        } else try out.append(a, rest[i]);
    }
    return try out.toOwnedSlice(a);
}

pub fn pathToUri(a: Allocator, path: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, "file://");
    if (path.len == 0 or path[0] != '/') try out.append(a, '/');
    for (path) |c| {
        if (std.ascii.isAlphanumeric(c) or std.mem.indexOfScalar(u8, "-._~/", c) != null) {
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

pub const Diag = struct { range: Rng, message: []const u8 };

pub const Index = struct {
    arena: std.heap.ArenaAllocator,
    syms: []const Sym,
    diags: []const Diag,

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
        try b.scan(0, src.len, "", null, false, 0);
        return .{ .arena = arena, .syms = b.syms.items, .diags = b.diags.items };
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

    /// Reads the commands of `src[lo..hi]`. `ns` is the qualified
    /// namespace, or the qualified class when `in_class` is true.
    fn scan(b: *Builder, lo: usize, hi: usize, ns: []const u8, parent: ?u32, in_class: bool, depth: u32) !void {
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
            var words: [6]Word = undefined;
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
            if (n == 0 or !words[0].lit or words[0].braced) continue;
            const cmd = b.text(words[0]);
            if (std.mem.eql(u8, cmd, "proc") and n == 4 and words[1].lit and words[1].ce > words[1].cs) {
                _ = try b.add(.function, ns, parent, words[1], cmd_s, last_e, words[2].e);
                if (words[3].braced) try b.check(words[3].cs, words[3].ce);
            } else if (std.mem.eql(u8, cmd, "namespace") and n == 4 and words[1].lit and std.mem.eql(u8, b.text(words[1]), "eval") and words[2].lit and words[2].ce > words[2].cs) {
                const id = try b.add(.namespace, ns, parent, words[2], cmd_s, last_e, words[2].e);
                if (words[3].braced and id != null) try b.scan(words[3].cs, words[3].ce, b.syms.items[id.?].qname, id, false, depth + 1);
            } else if (std.mem.eql(u8, cmd, "oo::class") and n == 4 and words[1].lit and std.mem.eql(u8, b.text(words[1]), "create") and words[2].lit and words[2].ce > words[2].cs) {
                const id = try b.add(.class, ns, parent, words[2], cmd_s, last_e, words[2].e);
                if (words[3].braced and id != null) try b.scan(words[3].cs, words[3].ce, b.syms.items[id.?].qname, id, true, depth + 1);
            } else if (in_class and std.mem.eql(u8, cmd, "method") and n == 4 and words[1].lit and words[1].ce > words[1].cs) {
                _ = try b.add(.method, ns, parent, words[1], cmd_s, last_e, words[2].e);
                if (words[3].braced) try b.check(words[3].cs, words[3].ce);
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

const WsFile = struct { uri: []u8, index: Index };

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

    /// Adds a file of the workspace from its text.
    pub fn addWorkspaceText(s: *Server, path: []const u8, src: []const u8) !void {
        if (s.ws.count() >= max_files) return;
        var idx = try Index.build(s.gpa, src);
        errdefer idx.deinit();
        const uri = try pathToUri(s.gpa, path);
        errdefer s.gpa.free(uri);
        const key = try s.gpa.dupe(u8, path);
        errdefer s.gpa.free(key);
        const old = try s.ws.fetchPut(s.gpa, key, .{ .uri = uri, .index = idx });
        if (old) |o| {
            s.gpa.free(o.key);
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
            const data = dir.readFileAlloc(io, e.path, s.gpa, .limited(max_file)) catch continue;
            defer s.gpa.free(data);
            const full = try std.fs.path.join(s.gpa, &.{ root, e.path });
            defer s.gpa.free(full);
            s.addWorkspaceText(full, data) catch continue;
        }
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

    const Reply = union(enum) {
        ok: []const u8,
        err: struct { code: i32, msg: []const u8 },
    };

    fn bad(msg: []const u8) Reply {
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
        if (std.mem.eql(u8, method, "shutdown")) {
            s.shut = true;
            s.exit_code = 0;
            return .{ .ok = "null" };
        }
        if (std.mem.eql(u8, method, "textDocument/documentSymbol")) return s.onDocumentSymbol(a, params);
        if (std.mem.eql(u8, method, "textDocument/definition")) return s.onDefinition(a, params);
        if (std.mem.eql(u8, method, "textDocument/hover")) return s.onHover(a, params);
        if (std.mem.eql(u8, method, "workspace/symbol")) return s.onWorkspaceSymbol(a, params);
        return .{ .err = .{ .code = -32601, .msg = "method not found" } };
    }

    fn notify(s: *Server, a: Allocator, w: *std.Io.Writer, method: []const u8, params: ?json.ObjectMap) !bool {
        if (std.mem.eql(u8, method, "exit")) return false;
        if (std.mem.eql(u8, method, "initialized")) {
            s.scanRoots();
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
        try publish(a, w, uri, idx.diags);
    }

    fn publish(a: Allocator, w: *std.Io.Writer, uri: []const u8, diags: []const Diag) !void {
        const D = struct { range: Rng, severity: u8, source: []const u8, message: []const u8 };
        const list = try a.alloc(D, diags.len);
        for (diags, list) |d, *o| o.* = .{ .range = d.range, .severity = 1, .source = "ztcl", .message = d.message };
        const params = try json.Stringify.valueAlloc(a, .{ .uri = uri, .diagnostics = list }, .{});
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
        return .{ .ok =
            \\{"capabilities":{"textDocumentSync":{"openClose":true,"change":1},"documentSymbolProvider":true,"definitionProvider":true,"hoverProvider":true,"workspaceSymbolProvider":true},"serverInfo":{"name":"ztcl lsp"}}
        };
    }

    fn addRoot(s: *Server, a: Allocator, uri: []const u8) !bool {
        const p = (try uriToPath(a, uri)) orelse return false;
        if (s.roots.items.len >= 32) return false;
        try s.roots.append(s.gpa, try s.gpa.dupe(u8, p));
        return true;
    }

    const At = struct { uri: []const u8, line: u32, character: u32 };

    fn atOf(params: ?json.ObjectMap) ?At {
        const uri = strOf(objOf(params, "textDocument"), "uri") orelse return null;
        const p = objOf(params, "position") orelse return null;
        const l = intOf(p, "line") orelse return null;
        const c = intOf(p, "character") orelse return null;
        if (l < 0 or c < 0 or l > std.math.maxInt(u32) or c > std.math.maxInt(u32)) return null;
        return .{ .uri = uri, .line = @intCast(l), .character = @intCast(c) };
    }

    fn indexFor(s: *Server, a: Allocator, uri: []const u8) !?struct { idx: *const Index, text: ?[]const u8, path: []const u8 } {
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
                .kind = @intFromEnum(sym.kind),
                .range = sym.range,
                .selectionRange = sym.sel,
                .children = try dsTree(a, syms, @intCast(i)),
            });
        }
        return out.toOwnedSlice(a);
    }

    /// The name under the cursor and the namespaces around it.
    const Target = struct { name: []const u8, chain: []const []const u8 };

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

    fn lookup(s: *Server, a: Allocator, t: Target, want_proc: bool) ![]const Hit {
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
        const Loc = struct { uri: []const u8, range: Rng };
        const locs = try a.alloc(Loc, hits.len);
        for (hits, locs) |h, *o| o.* = .{ .uri = h.uri, .range = h.sym.sel };
        return .{ .ok = try json.Stringify.valueAlloc(a, locs, .{}) };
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
            if (does.next()) |d| try md.print(a, "\n\n{s}", .{firstSentence(d)});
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
                .kind = @intFromEnum(sym.kind),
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

fn isWordByte(c: u8) bool {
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

fn firstSentence(s: []const u8) []const u8 {
    if (std.mem.indexOf(u8, s, ". ")) |k| return s[0 .. k + 1];
    return s;
}

fn log(comptime fmt: []const u8, args: anytype) void {
    if (@import("builtin").is_test) return;
    std.debug.print("ztcl lsp: " ++ fmt ++ "\n", args);
}

fn strOf(o: ?json.ObjectMap, key: []const u8) ?[]const u8 {
    const v = (o orelse return null).get(key) orelse return null;
    return if (v == .string) v.string else null;
}

fn intOf(o: ?json.ObjectMap, key: []const u8) ?i64 {
    const v = (o orelse return null).get(key) orelse return null;
    return if (v == .integer) v.integer else null;
}

fn objOf(o: ?json.ObjectMap, key: []const u8) ?json.ObjectMap {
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
fn run(s: *Server, a: Allocator, msgs: []const []const u8) ![]u8 {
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
    const u = try pathToUri(a, "/tmp/a b/é.tcl");
    defer a.free(u);
    try testing.expectEqualStrings("file:///tmp/a%20b/%C3%A9.tcl", u);
    const p = (try uriToPath(a, u)).?;
    defer a.free(p);
    try testing.expectEqualStrings("/tmp/a b/é.tcl", p);
    try testing.expect((try uriToPath(a, "http://x/y")) == null);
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
