//! reftable: writes the command table of the shell from the command
//! reference (`docs/reference/*.tcl`). The build runs it and embeds the
//! output in `src/shell/reftable.zig`, so the table is never in git and
//! never out of date (ztcl#2365).
//!
//! The algorithm:
//!
//! 1. Each file of the folder, other than `_settings.tcl`, is an entry
//!    in the format of `docs/dev/reference-format.md`: a Tcl script of
//!    the words of `tools/refdoc.tcl`. The program parses the script with
//!    the rules of Tcl for words (braces, quotes, and backslashes) and
//!    keeps the keys that the table needs. A substitution of a variable
//!    or a command is an error, as in the sandbox of `refdoc.tcl`.
//! 2. The entries go in the order of the areas of `AREAS` below, and in
//!    the order of their file names in an area. An entry of another area
//!    is not in the table.
//! 3. Each entry gives the lines of `refdoc::legacy` and
//!    `reference::shell_table` (`tools/docs/reference.tcl`): the names,
//!    the synopsis, the first sentence of the summary, at most 4 examples
//!    of one line, the subcommands, and the options.
//!
//!   reftable OUT DIR
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

/// The areas of the table, in order (`AREAS` of tools/docs/reference.tcl).
const AREAS = [_][]const u8{
    "strings", "lists", "dicts",         "math",    "variables", "control", "procs",  "errors", "io",
    "files",   "time",  "introspection", "interps", "objects",   "threads", "system", "ztcl",
};

const Example = struct { code: []const u8, result: []const u8, output: bool, tcl: bool, platform: bool };

const Node = struct {
    name: []const u8,
    text: std.StringHashMapUnmanaged([]const u8) = .empty,
    synopsis: std.ArrayList([]const u8) = .empty,
    names: std.ArrayList([]const u8) = .empty,
    options: std.ArrayList(*Node) = .empty,
    subs: std.ArrayList(*Node) = .empty,
    examples: std.ArrayList(Example) = .empty,
    file: []const u8 = "",

    fn get(n: *const Node, key: []const u8) []const u8 {
        return n.text.get(key) orelse "";
    }
    fn has(n: *const Node, key: []const u8) bool {
        return n.text.contains(key);
    }
};

const Kind = enum { block, prose, text, repeat, list, flag, special };

/// The words of an entry file and what each one does (KEYS of refdoc.tcl).
const keys = std.StaticStringMap(Kind).initComptime(.{
    .{ "command", .block },   .{ "subcommand", .block },  .{ "option", .block },   .{ "argument", .block },
    .{ "summary", .prose },   .{ "description", .prose }, .{ "returns", .prose },  .{ "noerrors", .prose },
    .{ "since", .text },      .{ "tcl", .text },          .{ "ztcl", .text },      .{ "capability", .text },
    .{ "module", .text },     .{ "cost", .text },         .{ "page", .text },      .{ "area", .text },
    .{ "kind", .text },       .{ "setup", .text },        .{ "type", .text },      .{ "default", .text },
    .{ "value", .text },      .{ "dbname", .text },       .{ "dbclass", .text },   .{ "synopsis", .repeat },
    .{ "release", .repeat },  .{ "difference", .repeat }, .{ "see", .list },       .{ "names", .list },
    .{ "flags", .list },      .{ "values", .list },       .{ "optional", .flag },  .{ "repeats", .flag },
    .{ "example", .special }, .{ "error", .special },     .{ "choice", .special }, .{ "look", .special },
    .{ "binding", .special }, .{ "event", .special },     .{ "state", .special },
});

const Error = error{ Parse, OutOfMemory };

const Parser = struct {
    a: Allocator,
    msg: []const u8 = "",

    fn fail(p: *Parser, comptime f: []const u8, args: anytype) Error {
        p.msg = std.fmt.allocPrint(p.a, f, args) catch "out of memory";
        return error.Parse;
    }

    /// Runs a script: each command is a word of the vocabulary.
    fn script(p: *Parser, text: []const u8, node: ?*Node, top: *?*Node) Error!void {
        var i: usize = 0;
        while (true) {
            // The space and the separators before a command.
            while (i < text.len) : (i += 1) {
                const c = text[i];
                if (c == '\\' and i + 1 < text.len and text[i + 1] == '\n') {
                    i += 1;
                    continue;
                }
                if (!(isSpace(c) or c == '\n' or c == ';')) break;
            }
            if (i >= text.len) return;
            if (text[i] == '#') {
                // A comment ends at a newline with no backslash before it.
                while (i < text.len and text[i] != '\n') : (i += 1) {
                    if (text[i] == '\\' and i + 1 < text.len) i += 1;
                }
                continue;
            }
            var words: std.ArrayList([]const u8) = .empty;
            while (i < text.len) {
                while (i < text.len) {
                    if (isSpace(text[i])) {
                        i += 1;
                    } else if (text[i] == '\\' and i + 1 < text.len and text[i + 1] == '\n') {
                        i += 2;
                    } else break;
                }
                if (i >= text.len or text[i] == '\n' or text[i] == ';') break;
                try words.append(p.a, try p.word(text, &i));
            }
            if (words.items.len > 0) try p.command(words.items, node, top);
        }
    }

    /// One word of a command at text[i.*].
    fn word(p: *Parser, text: []const u8, i: *usize) Error![]const u8 {
        const start = i.*;
        if (text[start] == '{') {
            if (std.mem.startsWith(u8, text[start..], "{*}")) return p.fail("{{*}} is not in the format", .{});
            var depth: usize = 0;
            var j = start;
            while (j < text.len) : (j += 1) {
                switch (text[j]) {
                    '\\' => j += 1,
                    '{' => depth += 1,
                    '}' => {
                        depth -= 1;
                        if (depth == 0) break;
                    },
                    else => {},
                }
            }
            if (j >= text.len) return p.fail("missing close-brace", .{});
            i.* = j + 1;
            try p.wordEnd(text, i.*, "close-brace");
            return try braced(p.a, text[start + 1 .. j]);
        }
        var out: std.ArrayList(u8) = .empty;
        if (text[start] == '"') {
            var j = start + 1;
            while (j < text.len and text[j] != '"') {
                j = try p.subst(text, j, &out);
            }
            if (j >= text.len) return p.fail("missing \"", .{});
            i.* = j + 1;
            try p.wordEnd(text, i.*, "close-quote");
            return out.items;
        }
        var j = start;
        while (j < text.len and !isSpace(text[j]) and text[j] != '\n' and text[j] != ';') {
            if (text[j] == '\\' and j + 1 < text.len and text[j + 1] == '\n') break;
            j = try p.subst(text, j, &out);
        }
        i.* = j;
        return out.items;
    }

    fn wordEnd(p: *Parser, text: []const u8, j: usize, what: []const u8) Error!void {
        if (j < text.len and !isSpace(text[j]) and text[j] != '\n' and text[j] != ';' and
            !(text[j] == '\\' and j + 1 < text.len and text[j + 1] == '\n'))
        {
            return p.fail("extra characters after {s}", .{what});
        }
    }

    /// One character or backslash sequence of a word with substitution.
    fn subst(p: *Parser, text: []const u8, j: usize, out: *std.ArrayList(u8)) Error!usize {
        const c = text[j];
        if (c == '[') return p.fail("a command substitution", .{});
        if (c == '$' and j + 1 < text.len and (std.ascii.isAlphanumeric(text[j + 1]) or text[j + 1] == '_' or text[j + 1] == ':' or text[j + 1] == '{')) {
            return p.fail("a variable substitution", .{});
        }
        if (c != '\\') {
            try out.append(p.a, c);
            return j + 1;
        }
        return try backslash(p.a, text, j, out);
    }

    fn command(p: *Parser, words: []const []const u8, node: ?*Node, top: *?*Node) Error!void {
        const key = words[0];
        const kind = keys.get(key) orelse return p.fail("invalid command name \"{s}\"", .{key});
        const args = words[1..];
        if (std.mem.eql(u8, key, "command")) {
            if (node != null) return p.fail("command inside a node", .{});
        } else if (node == null) return p.fail("{s} outside of command", .{key});
        switch (kind) {
            .block => {
                if (args.len != 2) return p.fail("wrong # args: should be \"{s} NAME BODY\"", .{key});
                const child = try p.a.create(Node);
                child.* = .{ .name = args[0] };
                if (std.mem.eql(u8, key, "command")) {
                    top.* = child;
                } else if (std.mem.eql(u8, key, "subcommand")) {
                    try node.?.subs.append(p.a, child);
                } else if (std.mem.eql(u8, key, "option")) {
                    try node.?.options.append(p.a, child);
                }
                try p.script(args[1], child, top);
            },
            .prose, .text => {
                if (args.len != 1) return p.fail("wrong # args: should be \"{s} TEXT\"", .{key});
                if (node.?.has(key)) return p.fail("a second {s} in {s}", .{ key, node.?.name });
                try node.?.text.put(p.a, key, if (kind == .prose) try dedent(p.a, args[0]) else args[0]);
            },
            .repeat => {
                if (args.len != 1) return p.fail("wrong # args: should be \"{s} TEXT\"", .{key});
                if (std.mem.eql(u8, key, "synopsis")) try node.?.synopsis.append(p.a, args[0]);
            },
            .list => {
                if (args.len != 1) return p.fail("wrong # args: should be \"{s} LIST\"", .{key});
                if (std.mem.eql(u8, key, "names")) try listElements(p, args[0], &node.?.names);
            },
            .flag => {
                if (args.len != 0) return p.fail("wrong # args: should be \"{s}\"", .{key});
                try node.?.text.put(p.a, key, "1");
            },
            .special => {
                const npos: usize = if (std.mem.eql(u8, key, "example") or std.mem.eql(u8, key, "error") or
                    std.mem.eql(u8, key, "choice") or std.mem.eql(u8, key, "binding") or
                    std.mem.eql(u8, key, "event") or std.mem.eql(u8, key, "state")) 2 else 1;
                const pos: usize = if (std.mem.eql(u8, key, "error")) 3 else npos;
                if (args.len < pos or (args.len - pos) % 2 != 0) return p.fail("wrong # args of {s}", .{key});
                if (!std.mem.eql(u8, key, "example")) return;
                var ex: Example = .{ .code = try dedent(p.a, args[0]), .result = args[1], .output = false, .tcl = false, .platform = false };
                var k = pos;
                while (k < args.len) : (k += 2) {
                    if (std.mem.eql(u8, args[k], "-output")) {
                        ex.output = true;
                    } else if (std.mem.eql(u8, args[k], "-tcl")) {
                        ex.tcl = true;
                    } else if (std.mem.eql(u8, args[k], "-platform")) {
                        ex.platform = true;
                    } else if (!std.mem.eql(u8, args[k], "-note")) {
                        return p.fail("bad option \"{s}\" of example", .{args[k]});
                    }
                }
                try node.?.examples.append(p.a, ex);
            },
        }
    }
};

fn isSpace(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\r' or c == 0x0b or c == 0x0c;
}

/// The text of a braced word: each backslash-newline and the space after
/// it become one space, and all else stays.
fn braced(a: Allocator, body: []const u8) Error![]const u8 {
    if (std.mem.indexOf(u8, body, "\\\n") == null) return body;
    var out: std.ArrayList(u8) = .empty;
    var j: usize = 0;
    while (j < body.len) {
        if (body[j] == '\\' and j + 1 < body.len) {
            if (body[j + 1] == '\n') {
                j += 2;
                while (j < body.len and (body[j] == ' ' or body[j] == '\t')) j += 1;
                try out.append(a, ' ');
                continue;
            }
            try out.appendSlice(a, body[j .. j + 2]);
            j += 2;
            continue;
        }
        try out.append(a, body[j]);
        j += 1;
    }
    return out.items;
}

/// One backslash sequence at text[j], the rules of Tcl_UtfBackslash.
fn backslash(a: Allocator, text: []const u8, j: usize, out: *std.ArrayList(u8)) Error!usize {
    if (j + 1 >= text.len) {
        try out.append(a, '\\');
        return j + 1;
    }
    const c = text[j + 1];
    var k = j + 2;
    switch (c) {
        'a' => try out.append(a, 0x07),
        'b' => try out.append(a, 0x08),
        'f' => try out.append(a, 0x0c),
        'n' => try out.append(a, '\n'),
        'r' => try out.append(a, '\r'),
        't' => try out.append(a, '\t'),
        'v' => try out.append(a, 0x0b),
        '\n' => {
            while (k < text.len and (text[k] == ' ' or text[k] == '\t')) k += 1;
            try out.append(a, ' ');
        },
        'x', 'u', 'U' => {
            const max: usize = switch (c) {
                'x' => 2,
                'u' => 4,
                else => 8,
            };
            var v: u32 = 0;
            var n: usize = 0;
            while (n < max and k < text.len and std.ascii.isHex(text[k])) : (n += 1) {
                v = v * 16 + (std.fmt.charToDigit(text[k], 16) catch 0);
                k += 1;
            }
            if (n == 0) {
                try out.append(a, c);
            } else {
                try appendCode(a, out, v);
            }
        },
        '0'...'7' => {
            var v: u32 = c - '0';
            var n: usize = 1;
            while (n < 3 and k < text.len and text[k] >= '0' and text[k] <= '7') : (n += 1) {
                v = v * 8 + (text[k] - '0');
                k += 1;
            }
            try appendCode(a, out, v & 0xff);
        },
        else => {
            // A character of more than one byte stays whole.
            const len = std.unicode.utf8ByteSequenceLength(c) catch 1;
            const end = @min(j + 1 + len, text.len);
            try out.appendSlice(a, text[j + 1 .. end]);
            k = end;
        },
    }
    return k;
}

fn appendCode(a: Allocator, out: *std.ArrayList(u8), v: u32) Error!void {
    var buf: [4]u8 = undefined;
    const cp: u21 = if (v > 0x10ffff or (v >= 0xd800 and v <= 0xdfff)) 0xfffd else @intCast(v);
    const n = std.unicode.utf8Encode(cp, &buf) catch unreachable;
    try out.appendSlice(a, buf[0..n]);
}

/// The elements of a Tcl list.
fn listElements(p: *Parser, text: []const u8, out: *std.ArrayList([]const u8)) Error!void {
    var i: usize = 0;
    while (true) {
        while (i < text.len and (isSpace(text[i]) or text[i] == '\n')) i += 1;
        if (i >= text.len) return;
        if (text[i] == '{') {
            var depth: usize = 0;
            var j = i;
            while (j < text.len) : (j += 1) {
                switch (text[j]) {
                    '\\' => j += 1,
                    '{' => depth += 1,
                    '}' => {
                        depth -= 1;
                        if (depth == 0) break;
                    },
                    else => {},
                }
            }
            if (j >= text.len) return p.fail("unmatched open brace in list", .{});
            try out.append(p.a, text[i + 1 .. j]);
            i = j + 1;
        } else if (text[i] == '"') {
            var buf: std.ArrayList(u8) = .empty;
            var j = i + 1;
            while (j < text.len and text[j] != '"') {
                if (text[j] == '\\') {
                    j = try backslash(p.a, text, j, &buf);
                } else {
                    try buf.append(p.a, text[j]);
                    j += 1;
                }
            }
            if (j >= text.len) return p.fail("unmatched open quote in list", .{});
            try out.append(p.a, buf.items);
            i = j + 1;
        } else {
            var buf: std.ArrayList(u8) = .empty;
            var j = i;
            while (j < text.len and !isSpace(text[j]) and text[j] != '\n') {
                if (text[j] == '\\') {
                    j = try backslash(p.a, text, j, &buf);
                } else {
                    try buf.append(p.a, text[j]);
                    j += 1;
                }
            }
            try out.append(p.a, buf.items);
            i = j;
        }
    }
}

/// The white space of `string trim`.
fn isTrim(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\n' or c == '\r' or c == 0x0b or c == 0x0c or c == 0;
}

fn trim(s: []const u8) []const u8 {
    var a: usize = 0;
    var b = s.len;
    while (a < b and isTrim(s[a])) a += 1;
    while (b > a and isTrim(s[b - 1])) b -= 1;
    return s[a..b];
}

fn trimRight(s: []const u8) []const u8 {
    var b = s.len;
    while (b > 0 and isTrim(s[b - 1])) b -= 1;
    return s[0..b];
}

/// refdoc::dedent: a text of more than one line with no empty first and
/// last lines, and with the indent of its least indented line removed.
fn dedent(a: Allocator, text: []const u8) Error![]const u8 {
    if (std.mem.indexOfScalar(u8, text, '\n') == null) return text;
    var lines: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |l| try lines.append(a, l);
    var first: usize = 0;
    var last = lines.items.len;
    while (first < last and trim(lines.items[first]).len == 0) first += 1;
    while (last > first and trim(lines.items[last - 1]).len == 0) last -= 1;
    const body = lines.items[first..last];
    var indent: ?usize = null;
    for (body) |l| {
        if (trim(l).len == 0) continue;
        var n: usize = 0;
        while (n < l.len and l[n] == ' ') n += 1;
        if (indent == null or n < indent.?) indent = n;
    }
    var out: std.ArrayList(u8) = .empty;
    for (body, 0..) |l, k| {
        if (k > 0) try out.append(a, '\n');
        const from = @min(indent orelse 0, l.len);
        try out.appendSlice(a, trimRight(l[from..]));
    }
    return out.items;
}

/// reference::first_sentence: the text with no backquotes, up to the
/// first `.`, `!`, or `?` before a space or the end.
fn firstSentence(a: Allocator, text: []const u8) Error![]const u8 {
    const plain = try std.mem.replaceOwned(u8, a, text, "`", "");
    for (plain, 0..) |c, i| {
        if ((c == '.' or c == '!' or c == '?') and (i + 1 == plain.len or plain[i + 1] == ' ')) return plain[0 .. i + 1];
    }
    return plain;
}

/// reference::split_sub: the text before the first " | ", and the rest
/// with each part trimmed.
fn splitSub(a: Allocator, text: []const u8) Error!struct { []const u8, []const u8 } {
    var parts: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitSequence(u8, text, " | ");
    while (it.next()) |part| try parts.append(a, trim(part));
    return .{ parts.items[0], try std.mem.join(a, " | ", parts.items[1..]) };
}

/// refdoc::ztsummary: the summary, with the mark of an item of ztcl only.
fn ztSummary(a: Allocator, n: *const Node) Error![]const u8 {
    if (n.has("ztcl")) return std.fmt.allocPrint(a, "ztcl only, since {s}: {s}", .{ n.get("ztcl"), n.get("summary") });
    return n.get("summary");
}

/// The words of a text, split at each space, tab, newline, or return as
/// `split` does.
fn splitHas(text: []const u8, word: []const u8) bool {
    var it = std.mem.splitAny(u8, text, " \t\n\r");
    while (it.next()) |w| if (std.mem.eql(u8, w, word)) return true;
    return false;
}

/// The lines of one entry of the table.
fn entryLines(a: Allocator, e: *const Node, out: *std.ArrayList(u8)) Error!void {
    try out.appendSlice(a, "== ");
    try out.appendSlice(a, e.name);
    for (e.names.items) |el| {
        var it = std.mem.tokenizeAny(u8, el, " \t\n\r\x0b\x0c");
        while (it.next()) |w| {
            try out.append(a, ' ');
            try out.appendSlice(a, w);
        }
    }
    try out.append(a, '\n');
    for (e.synopsis.items) |s| try line(a, out, "syn: ", s, "");
    const does = try firstSentence(a, e.get("summary"));
    if (does.len > 0) try line(a, out, "does: ", try std.mem.replaceOwned(u8, a, does, "\n", " "), "");
    // At most 4 examples of one line each.
    var shown: usize = 0;
    var nodes: std.ArrayList(*const Node) = .empty;
    try nodes.append(a, e);
    for (e.subs.items) |s| try nodes.append(a, s);
    outer: for (nodes.items) |t| {
        for (t.examples.items) |x| {
            if (shown == 4) break :outer;
            if (x.output or x.tcl or x.platform or std.mem.indexOfScalar(u8, x.code, '\n') != null) continue;
            const ex = try std.mem.concat(a, u8, &.{ x.code, " => ", x.result });
            const chars = std.unicode.utf8CountCodepoints(ex) catch ex.len;
            if (std.mem.indexOfScalar(u8, ex, '\n') != null or chars > 100) continue;
            try line(a, out, "ex: ", ex, "");
            shown += 1;
        }
    }
    // The subcommands: a form with an option of its own gets the summary
    // of that option.
    for (e.subs.items) |s| {
        const tail = if (s.has("tcl")) try std.fmt.allocPrint(a, " Tcl {s} only.", .{s.get("tcl")}) else "";
        const first = if (s.synopsis.items.len > 0) s.synopsis.items[0] else "";
        for (s.synopsis.items) |syn| {
            var summary = try ztSummary(a, s);
            for (s.options.items) |o| {
                if (splitHas(syn, o.name) and !splitHas(first, o.name)) {
                    summary = try ztSummary(a, o);
                    if (!o.has("ztcl") and s.has("ztcl")) summary = try std.fmt.allocPrint(a, "ztcl only, since {s}: {s}", .{ s.get("ztcl"), summary });
                    break;
                }
            }
            try subLine(a, out, "sub", try std.mem.concat(a, u8, &.{ syn, " | ", summary, tail }));
        }
    }
    for (e.options.items) |o| {
        const head = if (o.has("value")) try std.mem.concat(a, u8, &.{ o.name, " ", o.get("value") }) else o.name;
        try subLine(a, out, "opt", try std.mem.concat(a, u8, &.{ head, " | ", try ztSummary(a, o) }));
    }
}

fn line(a: Allocator, out: *std.ArrayList(u8), key: []const u8, text: []const u8, tail: []const u8) Error!void {
    try out.appendSlice(a, key);
    try out.appendSlice(a, text);
    try out.appendSlice(a, tail);
    try out.append(a, '\n');
}

fn subLine(a: Allocator, out: *std.ArrayList(u8), key: []const u8, text: []const u8) Error!void {
    const syn, const rest = try splitSub(a, text);
    try out.appendSlice(a, key);
    try out.appendSlice(a, ": ");
    try out.appendSlice(a, syn);
    if (rest.len > 0) {
        try out.appendSlice(a, " | ");
        try out.appendSlice(a, try firstSentence(a, rest));
    }
    try out.append(a, '\n');
}

fn lessStr(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

/// The table of the entries of the files of `dir`.
pub fn generate(a: Allocator, io: Io, dir_path: []const u8) ![]const u8 {
    const cwd = Io.Dir.cwd();
    var names: std.ArrayList([]const u8) = .empty;
    {
        var dir = try cwd.openDir(io, dir_path, .{ .iterate = true });
        defer dir.close(io);
        var it = dir.iterate();
        while (try it.next(io)) |ent| {
            if (ent.kind != .file or !std.mem.endsWith(u8, ent.name, ".tcl") or std.mem.eql(u8, ent.name, "_settings.tcl")) continue;
            try names.append(a, try a.dupe(u8, ent.name));
        }
    }
    std.mem.sort([]const u8, names.items, {}, lessStr);
    var entries: std.ArrayList(*Node) = .empty;
    for (names.items) |name| {
        const path = try std.fs.path.join(a, &.{ dir_path, name });
        const raw = try cwd.readFileAlloc(io, path, a, .limited(16 << 20));
        const text = try std.mem.replaceOwned(u8, a, raw, "\r\n", "\n");
        var p: Parser = .{ .a = a };
        var top: ?*Node = null;
        p.script(text, null, &top) catch |err| switch (err) {
            error.Parse => {
                std.debug.print("reftable: {s}: {s}\n", .{ name, p.msg });
                return error.Parse;
            },
            else => |e| return e,
        };
        const e = top orelse {
            std.debug.print("reftable: {s}: no command\n", .{name});
            return error.Parse;
        };
        if (!e.has("summary")) {
            std.debug.print("reftable: {s}: {s} has no summary\n", .{ name, e.name });
            return error.Parse;
        }
        e.file = name;
        try entries.append(a, e);
    }
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, "# Made by the build (tools/build/reftable.zig) from docs/reference/*.tcl. Do not edit.\n");
    for (AREAS) |area| {
        for (entries.items) |e| {
            if (std.mem.eql(u8, e.get("area"), area)) try entryLines(a, e, &out);
        }
    }
    return out.items;
}

pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(a);
    if (args.len != 3) {
        std.debug.print("usage: reftable OUT DIR\n", .{});
        std.process.exit(2);
    }
    const table = generate(a, io, args[2]) catch |err| switch (err) {
        error.Parse => std.process.exit(1),
        else => |e| return e,
    };
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = args[1], .data = table });
}
