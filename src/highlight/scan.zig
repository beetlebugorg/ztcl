//! The scanner of `ztcl::highlight`: a class for each byte of a text.
//!
//! `code` reads most languages from a table (`Lang`, `langs.zig`): the
//! comments, the strings with their escapes, the numbers, and the words
//! with a class. It has no grammar, so a color can be wrong. Diff,
//! Markdown, HTML, CSS, YAML, and Tcl have a scanner of their own.
//!
//! Each scanner writes `out`, one class for each byte, so the ranges
//! that the caller makes from it are in order and do not overlap. The
//! work is linear in the text: a step moves the position, and a search
//! for an end that is not there does not run again on the same line.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("tcl.zig");
const langs = @import("langs.zig");

pub const Class = enum(u8) { plain, keyword, string, comment, number, function, type, operator, punct, variable, builtin, heading, link };

/// A form of a string. With `escape`, a backslash keeps the next byte.
/// A string with no `multiline` ends at the end of the line.
pub const Str = struct {
    open: []const u8,
    close: []const u8,
    escape: bool = true,
    multiline: bool = false,
    class: Class = .string,
    /// Shows `$name` in the string.
    dollar: bool = false,
};

pub const Lang = struct {
    name: []const u8,
    /// The extensions of the file names, with no dot.
    exts: []const []const u8 = &.{},
    /// The programs of a `#!` line, with no version.
    programs: []const []const u8 = &.{},
    scan: *const fn (l: *const Lang, s: []const u8, out: []Class) void = code,
    words: std.StaticStringMap(Class) = .initComptime(.{}),
    /// The words match with no regard to case.
    fold_case: bool = false,
    line_comments: []const []const u8 = &.{},
    /// A line comment starts only at the start of a word.
    comment_at_word: bool = false,
    block_comment: ?[2][]const u8 = null,
    nested_comments: bool = false,
    /// The strings. A longer `open` comes first.
    strings: []const Str = &.{},
    /// The letters that can stand before a string, such as `rb"..."`.
    prefixes: []const u8 = "",
    /// Raw strings with a count or a name in their marks.
    raw: enum { none, rust, cpp } = .none,
    /// `'a'` is a character, and `'a` a lifetime.
    lifetimes: bool = false,
    /// The bytes of a word besides letters, digits, and `_`.
    word_extra: []const u8 = "",
    operators: []const u8 = "+-*/%=<>!&|^~?:",
    /// The class of `@name`.
    at: Class = .plain,
    /// The class of `#name` at the start of a line.
    hash: Class = .plain,
    /// `$name` and `${...}` are variables.
    dollar: bool = false,
    /// `NAME=` at the start of a word is a variable.
    assign: bool = false,
    /// A name in front of `(` is a function.
    calls: bool = true,
    /// A name with a capital letter and a small letter is a type.
    caps: bool = false,
    /// A name that ends in `_t` is a type.
    t_suffix: bool = false,
    /// `/.../` can be a regular expression.
    regex: bool = false,
    /// A string in front of `:` is a key.
    json_keys: bool = false,
    /// `[table]` and `key =` at the start of a line.
    toml_lines: bool = false,
};

fn startsAt(s: []const u8, i: usize, w: []const u8) bool {
    return std.mem.startsWith(u8, s[i..], w);
}

fn lineEnd(s: []const u8, i: usize) usize {
    return std.mem.findScalarPos(u8, s, i, '\n') orelse s.len;
}

fn isBlank(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\r';
}

fn isWord(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_' or c >= 0x80;
}

fn isOneOf(c: u8, set: []const u8) bool {
    return std.mem.findScalar(u8, set, c) != null;
}

/// The end of the string that starts at `i` with the form `f`.
fn stringEnd(s: []const u8, i: usize, f: *const Str) usize {
    var j = i + f.open.len;
    while (j < s.len) {
        if (f.escape and s[j] == '\\') {
            j += 2;
        } else if (s[j] == '\n' and !f.multiline) {
            return j;
        } else if (startsAt(s, j, f.close)) {
            return j + f.close.len;
        } else j += 1;
    }
    return s.len;
}

/// The end of `$name`, `${...}`, or `$1` at `i`, or `i` for a lone `$`.
fn dollarEnd(s: []const u8, i: usize) usize {
    var j = i + 1;
    if (j == s.len) return i;
    if (s[j] == '{') {
        while (j < s.len and s[j] != '}' and s[j] != '\n') j += 1;
        return @min(j + 1, s.len);
    }
    if (std.ascii.isDigit(s[j]) or isOneOf(s[j], "@*#?$!-")) return j + 1;
    while (j < s.len and (std.ascii.isAlphanumeric(s[j]) or s[j] == '_')) j += 1;
    return if (j == i + 1) i else j;
}

/// The end of the number at `i`, which is a digit, or a `.` with a digit
/// after it.
fn numberEnd(s: []const u8, i: usize) usize {
    const hex = s[i] == '0' and i + 1 < s.len and (s[i + 1] | 0x20) == 'x';
    var j = i + 1;
    while (j < s.len) : (j += 1) {
        const c = s[j];
        if (std.ascii.isAlphanumeric(c) or c == '_') continue;
        const digit = j + 1 < s.len and std.ascii.isDigit(s[j + 1]);
        const before = s[j - 1] | 0x20;
        if ((c == '.' or c == '\'') and digit) continue;
        if ((c == '+' or c == '-') and digit and (before == 'p' or (before == 'e' and !hex))) continue;
        break;
    }
    return j;
}

/// The end of a raw string of Rust (`r#"..."#`) or of C++
/// (`R"x(...)x"`) at `i`, or null.
fn rawEnd(s: []const u8, i: usize, kind: @FieldType(Lang, "raw")) ?usize {
    // The longest mark of C++ is 16 bytes, and the same limit serves
    // for the `#` of Rust.
    var mark: [20]u8 = undefined;
    var j = i;
    switch (kind) {
        .none => return null,
        .rust => {
            if (s[j] == 'b' or s[j] == 'c') j += 1;
            if (j >= s.len or s[j] != 'r') return null;
            j += 1;
            const from = j;
            while (j < s.len and s[j] == '#' and j - from < 16) j += 1;
            if (j >= s.len or s[j] != '"') return null;
            mark[0] = '"';
            @memset(mark[1..][0 .. j - from], '#');
            const m = mark[0 .. 1 + j - from];
            return if (std.mem.findPos(u8, s, j + 1, m)) |e| e + m.len else s.len;
        },
        .cpp => {
            if (!startsAt(s, i, "R\"")) return null;
            j += 2;
            const from = j;
            while (j < s.len and s[j] != '(' and j - from < 16) j += 1;
            if (j >= s.len or s[j] != '(') return null;
            mark[0] = ')';
            @memcpy(mark[1..][0 .. j - from], s[from..j]);
            mark[1 + j - from] = '"';
            const m = mark[0 .. 2 + j - from];
            return if (std.mem.findPos(u8, s, j + 1, m)) |e| e + m.len else s.len;
        },
    }
}

/// The end of the regular expression at `i`, or null when it has no end
/// on its line.
fn regexEnd(s: []const u8, i: usize) ?usize {
    var j = i + 1;
    var set = false;
    while (j < s.len and s[j] != '\n') : (j += 1) switch (s[j]) {
        // A regular expression ends on its line, also after a backslash.
        // The caller skips the rest of the line when there is no end.
        '\\' => {
            if (j + 1 < s.len and s[j + 1] == '\n') return null;
            j += 1;
        },
        '[' => set = true,
        ']' => set = false,
        '/' => if (!set) {
            j += 1;
            while (j < s.len and std.ascii.isLower(s[j])) j += 1;
            return j;
        },
        else => {},
    };
    return null;
}

fn wordClass(l: *const Lang, w: []const u8) ?Class {
    if (!l.fold_case) return l.words.get(w);
    var buf: [32]u8 = undefined;
    if (w.len > buf.len) return null;
    return l.words.get(std.ascii.lowerString(&buf, w));
}

/// The bytes that can start a comment, a string, or a variable. The
/// other bytes skip the search for one.
fn starts(l: *const Lang) [256]bool {
    var t: [256]bool = @splat(false);
    for (l.line_comments) |m| t[m[0]] = true;
    if (l.block_comment) |b| t[b[0][0]] = true;
    for (l.strings) |f| t[f.open[0]] = true;
    for (l.prefixes) |c| t[c] = true;
    for (switch (l.raw) {
        .none => "",
        .rust => "rbc",
        .cpp => "R",
    }) |c| t[c] = true;
    if (l.lifetimes) t['\''] = true;
    if (l.dollar) t['$'] = true;
    return t;
}

/// The scanner of the languages that a table describes.
pub fn code(l: *const Lang, s: []const u8, out: []Class) void {
    @memset(out, .plain);
    var i: usize = 0;
    const special = starts(l);
    // True while the line has only blanks before `i`.
    var line_start = true;
    // True where a `/` starts a regular expression.
    var regex_ok = true;
    // No regular expression ends before this offset.
    var no_regex: usize = 0;
    scan: while (i < s.len) {
        const c = s[i];
        if (c == '\n') {
            line_start = true;
            i += 1;
            continue;
        }
        if (isBlank(c)) {
            i += 1;
            continue;
        }
        const first = line_start;
        line_start = false;
        if (first and l.toml_lines) if (tomlLine(s, i, out)) |e| {
            i = e;
            continue;
        };
        if (special[c]) {
            const word_start = i == 0 or !isWord(s[i - 1]);
            // Comments.
            for (l.line_comments) |m| if (startsAt(s, i, m) and (!l.comment_at_word or i == 0 or isBlank(s[i - 1]) or isOneOf(s[i - 1], "\n;(&|"))) {
                const e = lineEnd(s, i);
                @memset(out[i..e], .comment);
                i = e;
                continue :scan;
            };
            if (l.block_comment) |b| if (startsAt(s, i, b[0])) {
                const e = blockEnd(s, i, b, l.nested_comments);
                @memset(out[i..e], .comment);
                i = e;
                continue;
            };
            // Strings.
            if (word_start) if (rawEnd(s, i, l.raw)) |e| {
                @memset(out[i..e], .string);
                i = e;
                regex_ok = false;
                continue;
            };
            var q = i;
            if (word_start) while (q < s.len and q - i < 2 and isOneOf(s[q], l.prefixes)) : (q += 1) {};
            if (q == s.len or !isOneOf(s[q], "\"'`")) q = i;
            for (l.strings) |*f| if (startsAt(s, q, f.open)) {
                const e = @min(stringEnd(s, q, f), s.len);
                var class = f.class;
                if (l.json_keys) {
                    var j = e;
                    while (j < s.len and (isBlank(s[j]) or s[j] == '\n')) j += 1;
                    if (j < s.len and s[j] == ':') class = .variable;
                }
                @memset(out[i..e], class);
                if (f.dollar) dollars(s, i, e, out);
                i = e;
                regex_ok = false;
                continue :scan;
            };
            if (l.lifetimes and c == '\'') {
                const e = lifetimeEnd(s, i);
                @memset(out[i..e.at], if (e.char) .string else .variable);
                i = e.at;
                continue;
            }
            if (l.dollar and c == '$') {
                const e = dollarEnd(s, i);
                @memset(out[i..e], .variable);
                i = @max(e, i + 1);
                continue;
            }
        }
        if (std.ascii.isDigit(c) or (c == '.' and i + 1 < s.len and std.ascii.isDigit(s[i + 1]) and (i == 0 or s[i - 1] != '.'))) {
            const e = numberEnd(s, i);
            @memset(out[i..e], .number);
            i = e;
            regex_ok = false;
            continue;
        }
        if (isWord(c) or isOneOf(c, l.word_extra) or (c == '@' and l.at != .plain) or (c == '#' and first and l.hash != .plain)) {
            var j = i + 1;
            if (c == '#') while (j < s.len and isBlank(s[j])) : (j += 1) {};
            while (j < s.len and (isWord(s[j]) or isOneOf(s[j], l.word_extra))) j += 1;
            const w = s[i..j];
            const class: Class = switch (c) {
                '@' => if (w.len > 1) l.at else .plain,
                '#' => l.hash,
                else => wordClass(l, w) orelse blk: {
                    if (l.assign and c != '-' and j < s.len and s[j] == '=' and (i == 0 or isBlank(s[i - 1]) or s[i - 1] == '\n')) break :blk .variable;
                    if (l.calls and j < s.len and s[j] == '(') break :blk .function;
                    if (l.t_suffix and std.mem.endsWith(u8, w, "_t")) break :blk .type;
                    if (l.caps and std.ascii.isUpper(c) and hasLower(w)) break :blk .type;
                    break :blk .plain;
                },
            };
            @memset(out[i..j], class);
            regex_ok = class == .keyword;
            i = j;
            // The file name of `#include <...>`.
            if (c == '#' and std.mem.endsWith(u8, w, "include")) {
                while (i < s.len and isBlank(s[i])) i += 1;
                if (i < s.len and s[i] == '<') {
                    const e = stringEnd(s, i, &.{ .open = "<", .close = ">", .escape = false });
                    @memset(out[i..e], .string);
                    i = e;
                }
            }
            continue;
        }
        if (l.regex and c == '/' and regex_ok and i >= no_regex) {
            if (regexEnd(s, i)) |e| {
                @memset(out[i..e], .string);
                i = e;
                regex_ok = false;
                continue;
            }
            no_regex = lineEnd(s, i);
        }
        if (isOneOf(c, l.operators)) {
            out[i] = .operator;
            regex_ok = true;
        } else if (isOneOf(c, "(){}[];,.")) {
            out[i] = .punct;
            regex_ok = !isOneOf(c, ")]}");
        }
        i += 1;
    }
}

fn hasLower(w: []const u8) bool {
    for (w) |c| if (std.ascii.isLower(c)) return true;
    return false;
}

fn dollars(s: []const u8, from: usize, to: usize, out: []Class) void {
    var i = from;
    while (i < to) {
        if (s[i] == '\\') {
            i += 2;
        } else if (s[i] == '$') {
            const e = dollarEnd(s[0..to], i);
            // The quote that ends the string is no variable.
            const v = if (e == to and e > i and s[e - 1] == '"') e - 1 else e;
            if (v > i + 1) @memset(out[i..v], .variable);
            i = @max(v, i + 1);
        } else i += 1;
    }
}

fn blockEnd(s: []const u8, i: usize, b: [2][]const u8, nested: bool) usize {
    if (!nested) return if (std.mem.findPos(u8, s, i + b[0].len, b[1])) |e| e + b[1].len else s.len;
    var depth: usize = 0;
    var j = i;
    while (j < s.len) {
        if (startsAt(s, j, b[0])) {
            depth += 1;
            j += b[0].len;
        } else if (startsAt(s, j, b[1])) {
            depth -= 1;
            j += b[1].len;
            if (depth == 0) return j;
        } else j += 1;
    }
    return s.len;
}

/// A character or a lifetime of Rust at `i`.
fn lifetimeEnd(s: []const u8, i: usize) struct { at: usize, char: bool } {
    if (i + 1 < s.len and s[i + 1] == '\\') return .{ .at = stringEnd(s, i, &.{ .open = "'", .close = "'" }), .char = true };
    // One character of up to 4 bytes, then the quote.
    var j = i + 2;
    while (j < s.len and s[j] & 0xC0 == 0x80) j += 1;
    if (j < s.len and s[j] == '\'' and s[i + 1] != '\n') return .{ .at = j + 1, .char = true };
    j = i + 1;
    while (j < s.len and isWord(s[j])) j += 1;
    return .{ .at = j, .char = false };
}

/// A `[table]` or a `key =` of TOML at the start of a line, and the
/// offset after it.
fn tomlLine(s: []const u8, i: usize, out: []Class) ?usize {
    const end = lineEnd(s, i);
    var j = i;
    while (j < end and s[j] == '[') j += 1;
    const table = j > i;
    while (j < end) switch (s[j]) {
        '"', '\'' => j = stringEnd(s, j, if (s[j] == '"') &.{ .open = "\"", .close = "\"" } else &.{ .open = "'", .close = "'", .escape = false }),
        else => |c| {
            if (!isWord(c) and !isOneOf(c, "-. \t")) break;
            j += 1;
        },
    };
    j = @min(j, end);
    if (table) {
        if (j == end or s[j] != ']') return null;
        while (j < end and s[j] == ']') j += 1;
        var k = j;
        while (k < end and isBlank(s[k])) k += 1;
        if (k < end and s[k] != '#') return null;
        @memset(out[i..j], .heading);
        return j;
    }
    if (j == end or s[j] != '=') return null;
    var k = j;
    while (k > i and isBlank(s[k - 1])) k -= 1;
    @memset(out[i..k], .variable);
    return j;
}

pub fn text(_: *const Lang, _: []const u8, out: []Class) void {
    @memset(out, .plain);
}

/// Tcl: the scanner of the shell, with the text in braces as scripts.
pub fn tclCode(l: *const Lang, s: []const u8, out: []Class) void {
    const styles: []tcl.Style = @ptrCast(out);
    tcl.styles(s, styles, .{ .ctx = @constCast(l), .exists = tclWord, .bodies = true });
    var i: usize = 0;
    while (i < s.len) {
        const st = styles[i];
        var j = i + 1;
        while (j < s.len and styles[j] == st) j += 1;
        @memset(out[i..j], switch (st) {
            .plain, .match => .plain,
            .command => l.words.get(s[i..j]) orelse .keyword,
            .unknown => .function,
            .string => .string,
            .brace => .punct,
            .variable => .variable,
            .comment => .comment,
            .number => .number,
        });
        i = j;
    }
}

comptime {
    // `tclCode` uses the bytes of the result for the styles.
    std.debug.assert(@sizeOf(tcl.Style) == @sizeOf(Class));
}

fn tclWord(ctx: ?*anyopaque, name: []const u8) bool {
    const l: *const Lang = @ptrCast(@alignCast(ctx.?));
    return l.words.has(name);
}

/// A unified diff. An added line has the class of a string, a removed
/// line the class of a keyword, `@@` lines are headings, and the lines
/// of the files are comments. The counts of a `@@` line tell a removed
/// line `-- x` from the header `--- x`.
pub fn diff(_: *const Lang, s: []const u8, out: []Class) void {
    @memset(out, .plain);
    var old: usize = 0;
    var new: usize = 0;
    var i: usize = 0;
    while (i < s.len) {
        const e = lineEnd(s, i);
        const line = s[i..e];
        var class: Class = .plain;
        const c: u8 = if (line.len > 0) line[0] else ' ';
        if (old + new > 0 and isOneOf(c, " +-\\")) {
            switch (c) {
                '+' => class = .string,
                '-' => class = .keyword,
                '\\' => class = .comment,
                else => {},
            }
            if (c == ' ' or c == '-') old -|= 1;
            if (c == ' ' or c == '+') new -|= 1;
        } else if (startsAt(s, i, "@@")) {
            class = .heading;
            old, new = hunkCounts(line);
        } else {
            old, new = .{ 0, 0 };
            class = for ([_][]const u8{ "--- ", "+++ ", "diff ", "index ", "Index: ", "===", "old mode ", "new mode ", "new file ", "deleted file ", "similarity ", "dissimilarity ", "rename ", "copy ", "Binary files ", "\\ " }) |p| {
                if (std.mem.startsWith(u8, line, p)) break .comment;
            } else switch (c) {
                '+' => .string,
                '-' => .keyword,
                else => .plain,
            };
        }
        @memset(out[i..e], class);
        i = e + 1;
    }
}

/// The counts of the old and the new lines of `@@ -a,b +c,d @@`.
fn hunkCounts(line: []const u8) struct { usize, usize } {
    var n = [2]usize{ 0, 0 };
    for (&n, [_][]const u8{ " -", " +" }) |*x, mark| {
        const at = (std.mem.find(u8, line, mark) orelse return .{ 0, 0 }) + 2;
        var j = at;
        while (j < line.len and std.ascii.isDigit(line[j])) j += 1;
        if (j == at) return .{ 0, 0 };
        x.* = 1;
        if (j < line.len and line[j] == ',') {
            const from = j + 1;
            j = from;
            while (j < line.len and std.ascii.isDigit(line[j])) j += 1;
            x.* = std.fmt.parseInt(usize, line[from..j], 10) catch return .{ 0, 0 };
            // A count above the text length has no use, and the sum of
            // the two must fit.
            x.* = @min(x.*, 1 << 30);
        }
    }
    return .{ n[0], n[1] };
}

/// YAML, a line at a time: the key, then the value.
pub fn yaml(l: *const Lang, s: []const u8, out: []Class) void {
    @memset(out, .plain);
    var i: usize = 0;
    while (i < s.len) {
        const start = i;
        const end = lineEnd(s, i);
        while (i < end and isBlank(s[i])) i += 1;
        if (i == end) {
            i = end + 1;
            continue;
        }
        if (i == start and end - i >= 3 and (startsAt(s, i, "---") or startsAt(s, i, "..."))) {
            @memset(out[i..][0..3], .punct);
            i += 3;
        }
        // The dashes of a list.
        while (i < end and s[i] == '-' and (i + 1 == end or isBlank(s[i + 1]))) {
            out[i] = .punct;
            i += 1;
            while (i < end and isBlank(s[i])) i += 1;
        }
        const indent = i - start;
        if (yamlKey(s, i, end)) |colon| {
            @memset(out[i..colon], .variable);
            out[colon] = .punct;
            i = colon + 1;
            while (i < end and isBlank(s[i])) i += 1;
        }
        // A tag, an anchor, or an alias.
        while (i < end and isOneOf(s[i], "!&*")) {
            const class: Class = if (s[i] == '!') .type else .variable;
            const from = i;
            while (i < end and !isBlank(s[i])) i += 1;
            @memset(out[from..i], class);
            while (i < end and isBlank(s[i])) i += 1;
        }
        if (i >= end) {
            i = end + 1;
            continue;
        }
        switch (s[i]) {
            '"', '\'' => {
                const e = stringEnd(s, i, if (s[i] == '"') &.{ .open = "\"", .close = "\"", .multiline = true } else &.{ .open = "'", .close = "'", .escape = false, .multiline = true });
                @memset(out[i..e], .string);
                // The rest of the line can have a comment only.
                const rest = lineEnd(s, e);
                code(l, s[e..rest], out[e..rest]);
                i = rest + 1;
            },
            '|', '>' => {
                // The lines of the text have more indent than the key.
                out[i] = .operator;
                var at = end + 1;
                while (at < s.len) {
                    const e = lineEnd(s, at);
                    var k = at;
                    while (k < e and isBlank(s[k])) k += 1;
                    if (k < e and k - at <= indent) break;
                    @memset(out[at..e], .string);
                    at = e + 1;
                }
                i = at;
            },
            '[', '{' => {
                code(l, s[i..end], out[i..end]);
                i = end + 1;
            },
            else => {
                // A plain value ends at a comment.
                var e = i;
                while (e < end and !(s[e] == '#' and (e == start or isBlank(s[e - 1])))) e += 1;
                @memset(out[e..end], .comment);
                while (e > i and isBlank(s[e - 1])) e -= 1;
                const w = s[i..e];
                @memset(out[i..e], if (w.len == 0) .plain else l.words.get(w) orelse if (isNumber(w)) .number else .plain);
                i = end + 1;
            },
        }
    }
}

fn isNumber(w: []const u8) bool {
    const at: usize = if (w.len > 1 and isOneOf(w[0], "+-.")) 1 else 0;
    if (!std.ascii.isDigit(w[at])) return false;
    for (w[at..]) |c| if (!std.ascii.isHex(c) and !isOneOf(c, "xo_.:+-TZ")) return false;
    return true;
}

/// The offset of the `:` after the key at `i`, or null.
fn yamlKey(s: []const u8, i: usize, end: usize) ?usize {
    if (i >= end or isOneOf(s[i], "#[{|>&*!")) return null;
    var j = i;
    if (s[i] == '"' or s[i] == '\'') j = @min(stringEnd(s, i, &.{ .open = "\"", .close = s[i .. i + 1] }), end);
    while (j < end) : (j += 1) {
        if (s[j] == ':' and (j + 1 == end or isBlank(s[j + 1]))) return j;
        if (s[j] == '#' and isBlank(s[j - 1])) return null;
    }
    return null;
}

/// CSS: selectors, then declarations between braces.
pub fn css(_: *const Lang, s: []const u8, out: []Class) void {
    @memset(out, .plain);
    var i: usize = 0;
    var mode: enum { start, selector, property, value } = .start;
    var depth: usize = 0;
    while (i < s.len) {
        const c = s[i];
        if (isBlank(c) or c == '\n') {
            i += 1;
            continue;
        }
        if (startsAt(s, i, "/*")) {
            const e = blockEnd(s, i, .{ "/*", "*/" }, false);
            @memset(out[i..e], .comment);
            i = e;
            continue;
        }
        if (mode == .start) {
            // A declaration ends at `;` or `}`, and a rule has a `{`.
            mode = .selector;
            if (depth > 0) {
                const e = std.mem.findAnyPos(u8, s, i, ";{}") orelse s.len;
                if (e == s.len or s[e] != '{') mode = .property;
            }
        }
        var j = i + 1;
        switch (c) {
            '"', '\'' => {
                j = stringEnd(s, i, &.{ .open = "\"", .close = s[i .. i + 1] });
                @memset(out[i..j], .string);
            },
            '{', '}', ';' => {
                out[i] = .punct;
                if (c == '{') depth += 1 else if (c == '}') depth -|= 1;
                mode = .start;
            },
            '(', ')', ',', '[', ']' => out[i] = .punct,
            ':' => {
                out[i] = .punct;
                if (mode == .property) {
                    mode = .value;
                } else if (mode == .selector) {
                    if (j < s.len and s[j] == ':') j += 1;
                    const from = i;
                    while (j < s.len and isCssName(s[j])) j += 1;
                    @memset(out[from..j], .builtin);
                }
            },
            '>', '+', '~', '*', '=', '/', '|', '^', '$', '%' => out[i] = .operator,
            '!' => {
                while (j < s.len and std.ascii.isAlphabetic(s[j])) j += 1;
                @memset(out[i..j], .keyword);
            },
            '@' => {
                while (j < s.len and isCssName(s[j])) j += 1;
                @memset(out[i..j], .keyword);
                mode = .value;
            },
            '#', '.', '0'...'9', '-', '_', 'a'...'z', 'A'...'Z', '\\', 0x80...0xFF => {
                const digit = std.ascii.isDigit(c) or (isOneOf(c, ".-") and j < s.len and (std.ascii.isDigit(s[j]) or s[j] == '.'));
                while (j < s.len and (isCssName(s[j]) or (digit and (s[j] == '.' or s[j] == '%')))) j += 1;
                const name = s[i..j];
                @memset(out[i..j], switch (mode) {
                    .start => unreachable,
                    .selector => if (c == '#' or c == '.') .type else .keyword,
                    .property => .variable,
                    .value => if (digit or c == '#') .number else if (std.mem.startsWith(u8, name, "--")) .variable else if (j < s.len and s[j] == '(') .function else .plain,
                });
            },
            else => {},
        }
        i = j;
    }
}

fn isCssName(c: u8) bool {
    return isWord(c) or c == '-';
}

/// HTML and XML: tags, attributes, and the scripts and styles inside.
pub fn html(_: *const Lang, s: []const u8, out: []Class) void {
    @memset(out, .plain);
    var i: usize = 0;
    while (i < s.len) {
        const c = s[i];
        if (c == '&') {
            // The longest name of an entity has 31 letters.
            var j = i + 1;
            while (j < s.len and j - i < 34 and (std.ascii.isAlphanumeric(s[j]) or s[j] == '#')) j += 1;
            if (j < s.len and s[j] == ';' and j > i + 1) {
                @memset(out[i .. j + 1], .builtin);
                i = j;
            }
            i += 1;
            continue;
        }
        if (c != '<' or i + 1 == s.len) {
            i += 1;
            continue;
        }
        const mark: ?struct { []const u8, []const u8, Class } = if (startsAt(s, i, "<!--"))
            .{ "<!--", "-->", .comment }
        else if (startsAt(s, i, "<![CDATA["))
            .{ "<![CDATA[", "]]>", .string }
        else if (s[i + 1] == '?')
            .{ "<?", "?>", .builtin }
        else if (s[i + 1] == '!')
            .{ "<!", ">", .builtin }
        else
            null;
        if (mark) |m| {
            const e = blockEnd(s, i, .{ m[0], m[1] }, false);
            @memset(out[i..e], m[2]);
            i = e;
            continue;
        }
        const close = s[i + 1] == '/';
        const from = i + 1 + @as(usize, @intFromBool(close));
        if (from >= s.len or !std.ascii.isAlphabetic(s[from])) {
            i += 1;
            continue;
        }
        @memset(out[i..from], .punct);
        var j = from;
        while (j < s.len and (isCssName(s[j]) or s[j] == ':' or s[j] == '.')) j += 1;
        @memset(out[from..j], .keyword);
        const name = s[from..j];
        i = htmlAttributes(s, j, out);
        if (close or i == s.len or s[i - 1] != '>' or s[i - 2] == '/') continue;
        for ([_][3][]const u8{ .{ "script", "</script", "javascript" }, .{ "style", "</style", "css" } }) |row| {
            if (!std.ascii.eqlIgnoreCase(name, row[0])) continue;
            const e = std.ascii.findIgnoreCasePos(s, i, row[1]) orelse s.len;
            const l = langs.byName(row[2]).?;
            l.scan(l, s[i..e], out[i..e]);
            i = e;
        }
    }
}

/// The attributes of a tag from `at`, and the offset after its `>`.
fn htmlAttributes(s: []const u8, at: usize, out: []Class) usize {
    var i = at;
    // True after `=`: the next word is a value.
    var after_equal = false;
    while (i < s.len) {
        const c = s[i];
        var j = i + 1;
        switch (c) {
            '>' => {
                out[i] = .punct;
                return j;
            },
            // A tag that never ends: the next tag starts here.
            '<' => return i,
            '/' => out[i] = .punct,
            '=' => {
                out[i] = .operator;
                after_equal = true;
                i = j;
                continue;
            },
            '"', '\'' => {
                j = stringEnd(s, i, &.{ .open = "\"", .close = s[i .. i + 1], .escape = false, .multiline = true });
                @memset(out[i..j], .string);
            },
            ' ', '\t', '\r', '\n' => {
                i = j;
                continue;
            },
            else => {
                while (j < s.len and !isBlank(s[j]) and !isOneOf(s[j], "\n=></\"'")) j += 1;
                @memset(out[i..j], if (after_equal) .string else .variable);
            },
        }
        after_equal = false;
        i = j;
    }
    return i;
}

/// Markdown: the lines, then the code and the links in a line.
pub fn markdown(_: *const Lang, s: []const u8, out: []Class) void {
    @memset(out, .plain);
    var i: usize = 0;
    while (i < s.len) {
        const end = lineEnd(s, i);
        var k = i;
        // The marks of quotes and lists.
        while (k < end) {
            if (isBlank(s[k])) {
                k += 1;
            } else if (s[k] == '>' or (isOneOf(s[k], "-*+") and k + 1 < end and isBlank(s[k + 1]))) {
                out[k] = .punct;
                k += 1;
            } else break;
        }
        var d = k;
        while (d < end and d - k < 9 and std.ascii.isDigit(s[d])) d += 1;
        if (d > k and d + 1 < end and isOneOf(s[d], ".)") and isBlank(s[d + 1])) {
            @memset(out[k .. d + 1], .punct);
            k = d + 1;
        }
        if (fenceLen(s[k..end])) |n| {
            i = fence(s, k, end, n, out);
            continue;
        }
        var h = k;
        while (h < end and s[h] == '#') h += 1;
        if (h > k and h - k <= 6 and (h == end or isBlank(s[h]))) {
            @memset(out[k..end], .heading);
        } else inlines(s, k, end, out);
        i = end + 1;
    }
}

/// The length of the fence of a code block that starts the line, or null.
fn fenceLen(line: []const u8) ?usize {
    if (line.len < 3 or !isOneOf(line[0], "`~")) return null;
    var n: usize = 0;
    while (n < line.len and line[n] == line[0]) n += 1;
    if (n < 3 or (line[0] == '`' and std.mem.findScalarPos(u8, line, n, '`') != null)) return null;
    return n;
}

/// The code block with a fence of `n` bytes at `at`, and the offset of
/// the line after it. The word after the fence is the language.
fn fence(s: []const u8, at: usize, end: usize, n: usize, out: []Class) usize {
    @memset(out[at..][0..n], .punct);
    var a = at + n;
    while (a < end and isBlank(s[a])) a += 1;
    var b = a;
    while (b < end and !isBlank(s[b]) and !isOneOf(s[b], "{,")) b += 1;
    @memset(out[a..b], .type);
    const from = @min(end + 1, s.len);
    var i = from;
    var body = s.len;
    var next = s.len;
    while (i < s.len) {
        const e = lineEnd(s, i);
        const line = std.mem.trim(u8, s[i..e], " \t\r>");
        if (line.len >= n and std.mem.allEqual(u8, line, s[at])) {
            const k = i + std.mem.findScalar(u8, s[i..e], s[at]).?;
            @memset(out[k..][0..line.len], .punct);
            body = i;
            next = e + 1;
            break;
        }
        i = e + 1;
    }
    const inner = s[from..body];
    if (langs.byWord(s[a..b])) |l| {
        // Markdown in Markdown has no colors, so the scan stays linear.
        if (l.scan != markdown) {
            l.scan(l, inner, out[from..body]);
            return next;
        }
    }
    @memset(out[from..body], .string);
    return next;
}

/// The code spans and the links of a line.
fn inlines(s: []const u8, from: usize, end: usize, out: []Class) void {
    var i = from;
    // The next `](` at or after `i`, and the lengths of backticks with no
    // second run on the line: no search runs two times over the same text.
    var mid: ?usize = from;
    var no_run: [9]bool = @splat(false);
    while (i < end) {
        const c = s[i];
        if (c == '\\') {
            i += 2;
        } else if (c == '`') {
            var j = i;
            while (j < end and s[j] == '`') j += 1;
            const n = j - i;
            const e = if (n < no_run.len and !no_run[n]) runEnd(s, j, end, n) else null;
            if (e) |x| {
                @memset(out[i..x], .string);
                i = x;
            } else {
                if (n < no_run.len) no_run[n] = true;
                i = j;
            }
        } else if (c == '[' and mid != null) {
            if (mid.? <= i) mid = if (std.mem.find(u8, s[i..end], "](")) |x| i + x else null;
            const m = mid orelse {
                i += 1;
                continue;
            };
            const e = std.mem.findScalarPos(u8, s[0..end], m, ')') orelse {
                mid = null;
                i += 1;
                continue;
            };
            @memset(out[i .. e + 1], .link);
            i = e + 1;
        } else if (c == 'h' and (startsAt(s, i, "http://") or startsAt(s, i, "https://"))) {
            var j = i;
            while (j < end and !isBlank(s[j]) and !isOneOf(s[j], "<>\"'`)")) j += 1;
            while (isOneOf(s[j - 1], ".,;:!?")) j -= 1;
            @memset(out[i..j], .link);
            i = j;
        } else i += 1;
    }
}

/// The end of the next run of exactly `n` backticks, or null.
fn runEnd(s: []const u8, from: usize, end: usize, n: usize) ?usize {
    var i = from;
    while (std.mem.findScalarPos(u8, s[0..end], i, '`')) |at| {
        i = at;
        while (i < end and s[i] == '`') i += 1;
        if (i - at == n) return i;
    }
    return null;
}
