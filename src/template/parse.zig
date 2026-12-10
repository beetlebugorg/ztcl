//! The parser of `ztcl::template`: Handlebars text to a tree of nodes.
//!
//! 1. Scan. One pass of an Aho-Corasick automaton (`ac.zig`) finds each
//!    `{{`, `}}`, `}}}`, and `--`. The text becomes a list of tokens: text, and tags between
//!    `{{` and `}}`. A tag is an expression (`{{x}}`), a raw expression
//!    (`{{{x}}}` or `{{& x}}`), a block open (`{{#x}}`), an inverse open
//!    (`{{^x}}`), `{{else}}`, a block close (`{{/x}}`), a partial
//!    (`{{> x}}`), or a comment (`{{! x}}` or `{{!-- x --}}`). A `~` next
//!    to the braces removes the white space on that side. `\{{` is text.
//! 2. Trim. A block tag, an `else`, a comment, or a partial that is alone
//!    on its line takes the line with it, as in Handlebars. The rule
//!    looks at the text as it was, so two block tags on two lines that
//!    follow each other are both alone on their lines.
//! 3. Parse. The words of a tag are paths (`a.b`, `this`, `../a`,
//!    `@index`, `@root.a`), strings, numbers, sub-expressions in
//!    parentheses, hash pairs `key=value`, and the block parameters of
//!    `as |a b|`. The tags become a tree of blocks.
//!
//! The tree is the input of the two back ends: `gen.zig` writes Tcl code
//! for `build`, and `render.zig` renders the tree directly for
//! `compile` and `render`. Each error has a message for the error code
//! `ZTCL TEMPLATE`, the same text as the Tcl form of the package had.
//!
//! The tree holds slices of the text of the template and of an arena:
//! free the arena to free the tree.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const ac = @import("ac.zig");
const Allocator = std.mem.Allocator;

pub const Error = error{ Template, OutOfMemory };

/// The message of the last `error.Template`.
pub const Diag = struct {
    msg: []const u8 = "",
};

pub const PathKind = enum { ctx, data, root };

pub const Path = struct {
    kind: PathKind,
    depth: u32,
    steps: []const []const u8,
};

pub const Word = union(enum) {
    path: Path,
    lit: []const u8,
    sub: []const Word,
    hash: struct { key: []const u8, word: *const Word },
    params: []const []const u8,
};

pub const Block = struct {
    name: []const u8,
    words: []const Word,
    body: []const Node,
    inv: []const Node,
};

pub const Node = union(enum) {
    text: []const u8,
    /// `esc` is true for `{{x}}`, false for `{{{x}}}` and `{{& x}}`.
    expr: struct { esc: bool, words: []const Word },
    partial: []const Word,
    block: Block,
};

const TagKind = enum { expr, raw, open, inverse, close, partial, comment, @"else" };

const Token = union(enum) {
    text: []const u8,
    tag: struct { kind: TagKind, body: []const u8, sl: bool, sr: bool },
};

fn fail(a: Allocator, d: *Diag, comptime fmt: []const u8, args: anytype) Error {
    d.msg = try std.fmt.allocPrint(a, fmt, args);
    return error.Template;
}

fn where(text: []const u8, i: usize) usize {
    return std.mem.count(u8, text[0..@min(i + 1, text.len)], "\n") + 1;
}

/// White space as `string is space` and `string trim` see it, for ASCII.
fn isSpace(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\n' or c == '\r' or c == 0x0b or c == 0x0c;
}

fn trimSpace(s: []const u8) []const u8 {
    return std.mem.trim(u8, s, " \t\n\r\x0b\x0c");
}

fn scan(a: Allocator, d: *Diag, text: []const u8) Error![]Token {
    var out: std.ArrayList(Token) = .empty;
    var at: usize = 0;
    const n = text.len;
    var dl = try ac.Delims.find(a, text);
    while (at < n) {
        const i = dl.next(.open, at) orelse {
            try out.append(a, .{ .text = text[at..] });
            break;
        };
        // A backslash before the two open braces makes them text.
        if (i > 0 and text[i - 1] == '\\') {
            try out.append(a, .{ .text = try std.mem.concat(a, u8, &.{ text[at .. i - 1], "{{" }) });
            at = i + 2;
            continue;
        }
        if (i > at) try out.append(a, .{ .text = text[at..i] });
        var j = i + 2;
        var raw = false;
        if (j < n and text[j] == '{') {
            raw = true;
            j += 1;
        }
        var sl = false;
        if (j < n and text[j] == '~') {
            sl = true;
            j += 1;
        }
        if (std.mem.startsWith(u8, text[j..], "!--")) {
            var e = dl.next(.dashes, j + 3);
            while (e) |ev| {
                const k = ev + 2;
                const rest = text[k..];
                if (std.mem.startsWith(u8, rest, "}}") or std.mem.startsWith(u8, rest, "~}}")) break;
                e = dl.next(.dashes, ev + 1);
            }
            const ev = e orelse return fail(a, d, "a comment with no end at line {d}", .{where(text, i)});
            var k = ev + 2;
            var sr = false;
            if (k < n and text[k] == '~') {
                sr = true;
                k += 1;
            }
            try out.append(a, .{ .tag = .{ .kind = .comment, .body = "", .sl = sl, .sr = sr } });
            at = k + 2;
            continue;
        }
        const close: []const u8 = if (raw) "}}}" else "}}";
        const e = dl.next(if (raw) .close3 else .close, j) orelse return fail(a, d, "a tag with no end at line {d}", .{where(text, i)});
        var body = text[j..e];
        var sr = false;
        if (body.len > 0 and body[body.len - 1] == '~') {
            sr = true;
            body = body[0 .. body.len - 1];
        }
        body = trimSpace(body);
        at = e + close.len;
        if (raw) {
            try out.append(a, .{ .tag = .{ .kind = .raw, .body = body, .sl = sl, .sr = sr } });
            continue;
        }
        const c: u8 = if (body.len > 0) body[0] else 0;
        const kind: ?TagKind = switch (c) {
            '#' => .open,
            '/' => .close,
            '^' => .inverse,
            '>' => .partial,
            '!' => .comment,
            '&' => .raw,
            else => null,
        };
        if (kind) |k| {
            try out.append(a, .{ .tag = .{ .kind = k, .body = trimSpace(body[1..]), .sl = sl, .sr = sr } });
        } else if (std.mem.eql(u8, body, "else") or std.mem.startsWith(u8, body, "else ")) {
            try out.append(a, .{ .tag = .{ .kind = .@"else", .body = trimSpace(body[4..]), .sl = sl, .sr = sr } });
        } else {
            try out.append(a, .{ .tag = .{ .kind = .expr, .body = body, .sl = sl, .sr = sr } });
        }
    }
    try trim(a, out.items);
    return out.items;
}

fn standaloneKind(k: TagKind) bool {
    return switch (k) {
        .open, .close, .inverse, .@"else", .comment, .partial => true,
        else => false,
    };
}

/// True when `b` ends in a line of only spaces and tabs: `(?:^|\n)[ \t]*$`.
fn endsBlankLine(b: []const u8) bool {
    const t = std.mem.trimEnd(u8, b, " \t");
    return t.len == 0 or t[t.len - 1] == '\n';
}

/// True when `s` starts with spaces and tabs, then a line end or the end:
/// `^[ \t]*(?:\r?\n|$)`.
fn startsBlankLine(s: []const u8) bool {
    const t = std.mem.trimStart(u8, s, " \t");
    return t.len == 0 or t[0] == '\n' or (t.len >= 2 and t[0] == '\r' and t[1] == '\n');
}

fn trim(a: Allocator, tokens: []Token) Allocator.Error!void {
    const n = tokens.len;
    const alone = try a.alloc(bool, n);
    for (tokens, 0..) |t, i| {
        alone[i] = false;
        if (t != .tag or !standaloneKind(t.tag.kind)) continue;
        const b: []const u8 = if (i > 0 and tokens[i - 1] == .text) tokens[i - 1].text else if (i > 0) continue else "";
        const af: []const u8 = if (i + 1 < n and tokens[i + 1] == .text) tokens[i + 1].text else if (i + 1 < n) continue else "";
        if (endsBlankLine(b) and (std.mem.indexOfScalar(u8, b, '\n') != null or i <= 1) and
            startsBlankLine(af) and (std.mem.indexOfScalar(u8, af, '\n') != null or i + 2 >= n))
            alone[i] = true;
    }
    for (tokens, 0..) |t, i| {
        if (t != .tag) continue;
        if (alone[i]) {
            if (i > 0) tokens[i - 1].text = std.mem.trimEnd(u8, tokens[i - 1].text, " \t");
            if (i + 1 < n) {
                var s = std.mem.trimStart(u8, tokens[i + 1].text, " \t");
                if (s.len > 0 and s[0] == '\r') s = s[1..];
                if (s.len > 0 and s[0] == '\n') s = s[1..];
                tokens[i + 1].text = s;
            }
        }
        if (t.tag.sl and i > 0 and tokens[i - 1] == .text)
            tokens[i - 1].text = std.mem.trimEnd(u8, tokens[i - 1].text, " \t\n\r\x0b\x0c");
        if (t.tag.sr and i + 1 < n and tokens[i + 1] == .text)
            tokens[i + 1].text = std.mem.trimStart(u8, tokens[i + 1].text, " \t\n\r\x0b\x0c");
    }
}

fn isWordChar(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_';
}

fn isNumber(tok: []const u8) bool {
    var s = tok;
    if (s.len > 0 and s[0] == '-') s = s[1..];
    var i: usize = 0;
    while (i < s.len and std.ascii.isDigit(s[i])) i += 1;
    if (i == 0) return false;
    if (i == s.len) return true;
    if (s[i] != '.') return false;
    i += 1;
    const f = i;
    while (i < s.len and std.ascii.isDigit(s[i])) i += 1;
    return i > f and i == s.len;
}

/// The words of the content of a tag.
pub fn words(a: Allocator, d: *Diag, s: []const u8) Error![]const Word {
    var out: std.ArrayList(Word) = .empty;
    var i: usize = 0;
    const n = s.len;
    while (i < n) {
        if (isSpace(s[i])) {
            i += 1;
            continue;
        }
        if (s[i] == ')') return fail(a, d, "a ) with no ( in \"{s}\"", .{s});
        // as |a b|
        if (std.mem.startsWith(u8, s[i..], "as") and i + 2 < n and isSpace(s[i + 2])) {
            var k = i + 2;
            while (k < n and isSpace(s[k])) k += 1;
            if (k < n and s[k] == '|') {
                if (std.mem.indexOfScalarPos(u8, s, k + 1, '|')) |e| {
                    var ps: std.ArrayList([]const u8) = .empty;
                    var it = std.mem.tokenizeAny(u8, s[k + 1 .. e], " \t\n\r\x0b\x0c");
                    while (it.next()) |p| try ps.append(a, p);
                    try out.append(a, .{ .params = ps.items });
                    i = e + 1;
                    continue;
                }
            }
        }
        var key: []const u8 = "";
        if (std.ascii.isAlphabetic(s[i]) or s[i] == '_') {
            var k = i + 1;
            while (k < n and (isWordChar(s[k]) or s[k] == '-')) k += 1;
            if (k < n and s[k] == '=') {
                key = s[i..k];
                i = k + 1;
            }
        }
        var w: Word = undefined;
        const c: u8 = if (i < n) s[i] else 0;
        if (c == '"' or c == '\'') {
            const e = std.mem.indexOfScalarPos(u8, s, i + 1, c) orelse return fail(a, d, "a string with no end in \"{s}\"", .{s});
            w = .{ .lit = s[i + 1 .. e] };
            i = e + 1;
        } else if (c == '(') {
            var depth: i32 = 0;
            var e = i;
            while (e < n) : (e += 1) {
                if (s[e] == '(') depth += 1 else if (s[e] == ')') {
                    depth -= 1;
                    if (depth == 0) break;
                }
            }
            if (depth != 0) return fail(a, d, "a ( with no ) in \"{s}\"", .{s});
            w = .{ .sub = try words(a, d, s[i + 1 .. e]) };
            i = e + 1;
        } else {
            var e = i;
            while (e < n and !isSpace(s[e]) and s[e] != '(' and s[e] != ')') e += 1;
            const tok = s[i..e];
            i = e;
            if (isNumber(tok)) {
                w = .{ .lit = tok };
            } else if (std.mem.eql(u8, tok, "true")) {
                w = .{ .lit = "1" };
            } else if (std.mem.eql(u8, tok, "false")) {
                w = .{ .lit = "0" };
            } else if (std.mem.eql(u8, tok, "null") or std.mem.eql(u8, tok, "undefined")) {
                w = .{ .lit = "" };
            } else {
                w = .{ .path = try path(a, tok) };
            }
        }
        if (key.len > 0) {
            const p = try a.create(Word);
            p.* = w;
            try out.append(a, .{ .hash = .{ .key = key, .word = p } });
        } else try out.append(a, w);
    }
    return out.items;
}

/// The spec of a path: its kind, how many contexts up, and its steps.
pub fn path(a: Allocator, tok0: []const u8) Allocator.Error!Path {
    var tok = tok0;
    var depth: u32 = 0;
    while (std.mem.startsWith(u8, tok, "../")) {
        depth += 1;
        tok = tok[3..];
    }
    var kind: PathKind = .ctx;
    if (std.mem.startsWith(u8, tok, "@root")) {
        kind = .root;
        tok = std.mem.trimStart(u8, tok[5..], "./");
    } else if (tok.len > 0 and tok[0] == '@') {
        kind = .data;
        tok = tok[1..];
    }
    var steps: std.ArrayList([]const u8) = .empty;
    const mapped = try a.dupe(u8, tok);
    std.mem.replaceScalar(u8, mapped, '/', '.');
    var it = std.mem.splitScalar(u8, mapped, '.');
    while (it.next()) |st| {
        if (st.len == 0 or std.mem.eql(u8, st, "this")) continue;
        try steps.append(a, std.mem.trim(u8, st, "[]"));
    }
    return .{ .kind = kind, .depth = depth, .steps = steps.items };
}

const Open = struct {
    outer: std.ArrayList(Node),
    name: []const u8,
    words: []const Word,
    main: []const Node = &.{},
    has_else: bool = false,
    chained: bool = false,
};

/// The tree of the template `text`.
pub fn parse(a: Allocator, d: *Diag, text: []const u8) Error![]const Node {
    const tokens = try scan(a, d, text);
    var stack: std.ArrayList(Open) = .empty;
    var cur: std.ArrayList(Node) = .empty;
    for (tokens) |t| {
        if (t == .text) {
            if (t.text.len > 0) try cur.append(a, .{ .text = t.text });
            continue;
        }
        const body = t.tag.body;
        switch (t.tag.kind) {
            .comment => {},
            .expr => try cur.append(a, .{ .expr = .{ .esc = true, .words = try words(a, d, body) } }),
            .raw => try cur.append(a, .{ .expr = .{ .esc = false, .words = try words(a, d, body) } }),
            .partial => try cur.append(a, .{ .partial = try words(a, d, body) }),
            .open, .inverse => {
                const ws = try words(a, d, body);
                const mark: []const u8 = if (t.tag.kind == .open) "#" else "^";
                if (ws.len == 0 or ws[0] != .path or ws[0].path.steps.len != 1)
                    return fail(a, d, "a block needs a name: {{{{{s}{s}}}}}", .{ mark, body });
                if (t.tag.kind == .inverse) {
                    try stack.append(a, .{ .outer = cur, .name = "^", .words = ws });
                } else {
                    try stack.append(a, .{ .outer = cur, .name = ws[0].path.steps[0], .words = ws[1..] });
                }
                cur = .empty;
            },
            .@"else" => {
                if (stack.items.len == 0) return fail(a, d, "{{{{else}}}} outside a block", .{});
                const top = &stack.items[stack.items.len - 1];
                if (top.has_else) return fail(a, d, "two {{{{else}}}} in the block {s}", .{top.name});
                top.main = cur.items;
                top.has_else = true;
                cur = .empty;
                // An else with a block name (else if x): a block in the
                // else part, which the close of the outer block closes too.
                if (body.len > 0) {
                    const ws = try words(a, d, body);
                    if (ws.len == 0 or ws[0] != .path or ws[0].path.steps.len == 0 or ws[0].path.steps[0].len == 0)
                        return fail(a, d, "a bad {{{{else {s}}}}}", .{body});
                    try stack.append(a, .{ .outer = .empty, .name = ws[0].path.steps[0], .words = ws[1..], .chained = true });
                }
            },
            .close => {
                while (true) {
                    const o = stack.pop() orelse return fail(a, d, "{{{{/{s}}}}} with no open block", .{body});
                    if (!o.chained and !std.mem.eql(u8, o.name, "^") and !std.mem.eql(u8, o.name, body))
                        return fail(a, d, "{{{{/{s}}}}} closes the block {s}", .{ body, o.name });
                    const main = if (o.has_else) o.main else cur.items;
                    const inv: []const Node = if (o.has_else) cur.items else &.{};
                    cur = o.outer;
                    try cur.append(a, .{ .block = .{ .name = o.name, .words = o.words, .body = main, .inv = inv } });
                    if (!o.chained) break;
                }
            },
        }
    }
    if (stack.items.len > 0) {
        const name = stack.items[stack.items.len - 1].name;
        return fail(a, d, "the block {s} has no {{{{/{s}}}}}", .{ name, name });
    }
    return cur.items;
}

test {
    _ = ac;
}
