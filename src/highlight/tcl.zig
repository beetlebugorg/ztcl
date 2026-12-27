//! The syntax colors of Tcl, for the line editor as the user types and
//! for `ztcl::highlight`.
//!
//! `styles` gives one style for each byte of a command. The scan follows
//! the rules of Tcl that a reader sees: a command starts at the start of
//! the text, after a newline or a `;`, and after a `[`. Its first word
//! is the command name, and the shell says if a command of that name
//! exists, so a name that does not exist shows in red before Enter. A
//! `#` at the start of a command starts a comment to the end of the
//! line. `"` starts a string, `$` a variable, and a word of digits is a
//! number. Braces and brackets have their own color, and a backslash
//! keeps the next character as text. Inside braces, the text is a body
//! or a list that the shell does not read, so it keeps the plain style,
//! but its variables and brackets still show.
//!
//! `Lookup.bodies` is for a file, where most of the code is in braces.
//! Then the text in braces is a script too: a line, the text after `{`,
//! and the text after `;` start a command. A word there can be data, so a
//! name that does not exist keeps the plain style, unless it has `::`. A
//! `"` opens a string only at the start of a word, because a pattern in
//! braces can have a lone quote.
//!
//! `matchAt` finds the bracket that matches the one at or before the
//! cursor, for the match highlight.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

pub const Style = enum(u8) { plain, command, unknown, string, brace, variable, comment, number, match };

pub const Lookup = struct {
    ctx: ?*anyopaque = null,
    /// True when a command of this name exists.
    exists: *const fn (ctx: ?*anyopaque, name: []const u8) bool = always,
    /// Reads the text in braces as scripts.
    bodies: bool = false,

    fn always(_: ?*anyopaque, _: []const u8) bool {
        return true;
    }
};

fn isVarChar(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_' or c == ':';
}

fn isSpace(c: u8) bool {
    return c == ' ' or c == '\t';
}

/// Fills `out` (one style for each byte of `s`).
pub fn styles(s: []const u8, out: []Style, look: Lookup) void {
    @memset(out, .plain);
    var i: usize = 0;
    var cmd_start = true;
    var depth: usize = 0; // braces
    var quote = false;
    const bodies = look.bodies;
    while (i < s.len) {
        const c = s[i];
        if (c == '\\' and i + 1 < s.len) {
            out[i] = if (quote) .string else .plain;
            out[i + 1] = out[i];
            i += 2;
            continue;
        }
        if ((depth == 0 or bodies) and !quote) {
            if (c == '\n' or c == ';') {
                cmd_start = true;
                i += 1;
                continue;
            }
            if (isSpace(c)) {
                i += 1;
                continue;
            }
            if (cmd_start) {
                cmd_start = false;
                if (c == '#') {
                    while (i < s.len and s[i] != '\n') : (i += 1) out[i] = .comment;
                    continue;
                }
                if (c != '{' and c != '"' and c != '[' and c != '$') {
                    // The command name.
                    var j = i;
                    while (j < s.len and !isSpace(s[j]) and s[j] != '\n' and s[j] != ';' and s[j] != ']' and s[j] != '[' and !(bodies and s[j] == '}')) j += 1;
                    const st: Style = if (look.exists(look.ctx, s[i..j])) .command else if (bodies and depth > 0 and std.mem.find(u8, s[i..j], "::") == null) .plain else .unknown;
                    @memset(out[i..j], st);
                    i = j;
                    continue;
                }
            }
            // A number word.
            if (std.ascii.isDigit(c) or (c == '-' and i + 1 < s.len and std.ascii.isDigit(s[i + 1]))) {
                var j = i + 1;
                while (j < s.len and (std.ascii.isAlphanumeric(s[j]) or s[j] == '.')) j += 1;
                if (j == s.len or isSpace(s[j]) or s[j] == '\n' or s[j] == ';' or s[j] == ']' or (bodies and (s[j] == '}' or s[j] == ')'))) {
                    @memset(out[i..j], .number);
                }
                // The word can be long, so its rest gets no second search.
                i = j;
                continue;
            }
        }
        switch (c) {
            '"' => if (if (bodies) quote or wordStart(s, i) else depth == 0) {
                out[i] = .string;
                quote = !quote;
                i += 1;
                continue;
            },
            '{' => if (!quote) {
                depth += 1;
                out[i] = .brace;
                if (bodies) cmd_start = true;
                i += 1;
                continue;
            },
            '}' => if (!quote and depth > 0) {
                depth -= 1;
                out[i] = .brace;
                i += 1;
                if (bodies) {
                    cmd_start = false;
                    i = clause(s, i, out);
                }
                continue;
            },
            '[' => {
                out[i] = .brace;
                if (if (bodies) !quote else depth == 0) cmd_start = true;
                i += 1;
                continue;
            },
            ']' => {
                out[i] = .brace;
                i += 1;
                continue;
            },
            '$' => {
                var j = i + 1;
                if (j < s.len and s[j] == '{') {
                    while (j < s.len and s[j] != '}') j += 1;
                    j = @min(j + 1, s.len);
                } else {
                    while (j < s.len and isVarChar(s[j])) j += 1;
                    // An array element.
                    if (j < s.len and s[j] == '(') {
                        while (j < s.len and s[j] != ')') j += 1;
                        j = @min(j + 1, s.len);
                    }
                }
                if (j > i + 1) {
                    @memset(out[i..j], .variable);
                    i = j;
                    continue;
                }
            },
            else => {},
        }
        out[i] = if (quote) .string else .plain;
        i += 1;
    }
}

fn wordStart(s: []const u8, i: usize) bool {
    return i == 0 or std.mem.findScalar(u8, " \t\n;{(", s[i - 1]) != null;
}

/// Gives the word after a body, such as `else`, the style of a command,
/// and gives the offset after it.
fn clause(s: []const u8, at: usize, out: []Style) usize {
    var i = at;
    while (i < s.len and isSpace(s[i])) i += 1;
    var j = i;
    while (j < s.len and std.ascii.isLower(s[j])) j += 1;
    if (i > at and (j == s.len or isSpace(s[j]))) for ([_][]const u8{ "else", "elseif", "finally", "on", "then", "trap" }) |w| {
        if (!std.mem.eql(u8, s[i..j], w)) continue;
        @memset(out[i..j], .command);
        return j;
    };
    return i;
}

/// The offset of the bracket that matches the bracket at `cur`, or at
/// `cur - 1`, or null.
pub fn matchAt(s: []const u8, cur: usize) ?usize {
    for ([_]usize{ cur, cur -% 1 }) |p| {
        if (p >= s.len) continue;
        const c = s[p];
        const pair: ?struct { open: u8, close: u8, fwd: bool } = switch (c) {
            '{' => .{ .open = '{', .close = '}', .fwd = true },
            '[' => .{ .open = '[', .close = ']', .fwd = true },
            '(' => .{ .open = '(', .close = ')', .fwd = true },
            '}' => .{ .open = '{', .close = '}', .fwd = false },
            ']' => .{ .open = '[', .close = ']', .fwd = false },
            ')' => .{ .open = '(', .close = ')', .fwd = false },
            else => null,
        };
        const pr = pair orelse continue;
        var depth: usize = 0;
        if (pr.fwd) {
            var j = p + 1;
            while (j < s.len) : (j += 1) {
                if (s[j] == pr.open) depth += 1;
                if (s[j] == pr.close) {
                    if (depth == 0) return j;
                    depth -= 1;
                }
            }
        } else {
            var j = p;
            while (j > 0) {
                j -= 1;
                if (s[j] == pr.close) depth += 1;
                if (s[j] == pr.open) {
                    if (depth == 0) return j;
                    depth -= 1;
                }
            }
        }
        return null;
    }
    return null;
}

test "highlight: the styles of a command" {
    const t = std.testing;
    const s = "set x [llength $l] ;# c\nnope \"a $b\" {x $y} 42";
    var out: [s.len]Style = undefined;
    const look: Lookup = .{ .exists = struct {
        fn f(_: ?*anyopaque, n: []const u8) bool {
            return !std.mem.eql(u8, n, "nope");
        }
    }.f };
    styles(s, &out, look);
    try t.expectEqual(Style.command, out[0]);
    try t.expectEqual(Style.plain, out[4]);
    try t.expectEqual(Style.brace, out[6]);
    try t.expectEqual(Style.command, out[7]);
    try t.expectEqual(Style.variable, out[15]);
    try t.expectEqual(Style.comment, out[20]);
    const n = std.mem.indexOf(u8, s, "nope").?;
    try t.expectEqual(Style.unknown, out[n]);
    try t.expectEqual(Style.string, out[n + 5]);
    try t.expectEqual(Style.variable, out[std.mem.indexOf(u8, s, "$b").?]);
    try t.expectEqual(Style.brace, out[std.mem.indexOf(u8, s, "{x").?]);
    try t.expectEqual(Style.variable, out[std.mem.indexOf(u8, s, "$y").?]);
    try t.expectEqual(Style.number, out[s.len - 1]);
    try t.expectEqual(@as(?usize, 17), matchAt(s, 6));
    try t.expectEqual(@as(?usize, 6), matchAt(s, 18));
}

/// The outermost brace, bracket, or quote of `s` that has no close, or
/// null. The scan follows the rules of `styles`: a backslash keeps the
/// next byte; in braces only braces count; a quote opens at the start of
/// a word, and in it brackets count.
pub fn unclosedAt(s: []const u8) ?usize {
    var stack: [64]struct { c: u8, at: usize } = undefined;
    var n: usize = 0;
    var i: usize = 0;
    while (i < s.len) : (i += 1) {
        const c = s[i];
        if (c == '\\') {
            i += 1;
            continue;
        }
        const top: u8 = if (n > 0) stack[n - 1].c else 0;
        const word_start = i == 0 or switch (s[i - 1]) {
            ' ', '\t', '\n', ';', '[' => true,
            else => false,
        };
        switch (top) {
            '{' => switch (c) {
                '{' => {
                    if (n < stack.len) stack[n] = .{ .c = '{', .at = i };
                    n += 1;
                },
                '}' => n -= 1,
                else => {},
            },
            '"' => switch (c) {
                '"' => n -= 1,
                '[' => {
                    if (n < stack.len) stack[n] = .{ .c = '[', .at = i };
                    n += 1;
                },
                else => {},
            },
            else => switch (c) {
                '{' => if (top == '[' or word_start) {
                    if (n < stack.len) stack[n] = .{ .c = '{', .at = i };
                    n += 1;
                },
                '[' => {
                    if (n < stack.len) stack[n] = .{ .c = '[', .at = i };
                    n += 1;
                },
                ']' => if (top == '[') {
                    n -= 1;
                },
                '"' => if (word_start) {
                    if (n < stack.len) stack[n] = .{ .c = '"', .at = i };
                    n += 1;
                },
                else => {},
            },
        }
        if (n > stack.len) return stack[0].at;
    }
    return if (n > 0) stack[0].at else null;
}

test "unclosedAt: the outermost open brace, bracket, or quote" {
    const t = std.testing;
    try t.expectEqual(@as(?usize, null), unclosedAt("set x {a b}"));
    try t.expectEqual(@as(?usize, 6), unclosedAt("set x {a {b}"));
    try t.expectEqual(@as(?usize, 10), unclosedAt("proc f {} {\n    set y [list a"));
    try t.expectEqual(@as(?usize, 5), unclosedAt("puts \"a [b] c"));
    try t.expectEqual(@as(?usize, null), unclosedAt("puts a\\{b"));
    try t.expectEqual(@as(?usize, null), unclosedAt("set x {a [b}"));
}
