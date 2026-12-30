//! `ztcl fmt`: one format for Tcl source (ztcl#566). It runs no code.
//!
//! `format` gives the text of a file in the one style, and changes only
//! blanks and ends of lines between words:
//!
//! - four spaces for each level, and four more after a backslash-newline
//! - one space between words, and no blank at the end of a line. A gap
//!   stays when the line above or below starts with the same command and
//!   has a word at the same column: that is a table
//! - at most one empty line in a row, and none at the start or the end of
//!   a body
//!
//! A word in braces is a script only for the commands that `classify`
//! knows. Each other word stays byte for byte, as its blanks can matter.
//! So does a body that does not parse, such as the text in `if 0 {...}`.
//!
//! `same` compares the words of two texts with a walk of its own. The
//! command calls it before it writes a file, so a mistake in `format`
//! gives an error and never a changed program.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Allocator = std.mem.Allocator;
const vet = @import("vet.zig");
const Word = vet.Word;
const Scan = vet.Scan;
const isBlank = vet.isBlank;
const oneOf = vet.oneOf;
const eql = std.mem.eql;

const max_depth = 64;
const step = 4;

/// `Parse`: the text has a delimiter with no end, or text after one.
pub const Error = Allocator.Error || error{Parse};

/// What a braced word of a command is.
const Mark = enum { data, script, class, expr, pairs, lambda };

/// A part of a list, as `switch` and `apply` read it.
const Element = struct {
    s: usize,
    e: usize,
    /// The ends of lines before it.
    lines: usize,

    fn word(el: Element, src: []const u8) ?Word {
        if (src[el.s] != '{') return null;
        return .{ .s = el.s, .e = el.e, .cs = el.s + 1, .ce = el.e - 1, .kind = .braced, .lit = true };
    }
};

fn text(src: []const u8, ws: []const Word, k: usize) []const u8 {
    if (k >= ws.len or !ws[k].lit or ws[k].expand) return "";
    return src[ws[k].cs..ws[k].ce];
}

/// Marks the words of one command that hold a script, an expression, or a
/// list with scripts. `in_class` is true in the body of a class.
fn classify(src: []const u8, ws: []const Word, marks: []Mark, in_class: bool) void {
    @memset(marks, .data);
    // The places of the words after a `{*}` are not known.
    for (ws) |w| if (w.expand) return;
    const n = ws.len;
    const full = text(src, ws, 0);
    const cmd = if (std.mem.startsWith(u8, full, "::")) full[2..] else full;
    const sub = text(src, ws, 1);
    if (in_class and classWords(src, ws, marks)) return;
    if (eql(u8, cmd, "proc") and n == 4) {
        marks[3] = .script;
    } else if (eql(u8, cmd, "if")) {
        // `if 0 {...}` is a way to write a long comment.
        if (n == 3 and eql(u8, sub, "0")) return;
        var i: usize = 1;
        while (i < n) {
            marks[i] = .expr;
            i += 1;
            if (eql(u8, text(src, ws, i), "then")) i += 1;
            if (i < n) marks[i] = .script;
            i += 1;
            if (eql(u8, text(src, ws, i), "elseif")) {
                i += 1;
                continue;
            }
            if (eql(u8, text(src, ws, i), "else")) i += 1;
            if (i < n) marks[i] = .script;
            break;
        }
    } else if (eql(u8, cmd, "while") and n == 3) {
        marks[1] = .expr;
        marks[2] = .script;
    } else if (eql(u8, cmd, "for") and n == 5) {
        marks[1] = .script;
        marks[2] = .expr;
        marks[3] = .script;
        marks[4] = .script;
    } else if (eql(u8, cmd, "expr") and n == 2) {
        marks[1] = .expr;
    } else if ((oneOf(cmd, &.{ "foreach", "lmap" }) and n >= 4 and n % 2 == 0) or
        (eql(u8, cmd, "namespace") and eql(u8, sub, "eval") and n == 4) or
        (eql(u8, cmd, "dict") and oneOf(sub, &.{ "for", "map" }) and n == 5) or
        (eql(u8, cmd, "dict") and oneOf(sub, &.{ "with", "update" }) and n >= 4) or
        (eql(u8, cmd, "after") and n == 3 and !oneOf(sub, &.{ "cancel", "info" })) or
        (eql(u8, cmd, "uplevel") and (n == 2 or n == 3)) or
        (oneOf(cmd, &.{ "bind", "fileevent" }) and n == 4) or
        (eql(u8, cmd, "chan") and eql(u8, sub, "event") and n == 5) or
        (eql(u8, cmd, "eval") and n == 2))
    {
        marks[n - 1] = .script;
    } else if (oneOf(cmd, &.{ "catch", "time" }) and n >= 2) {
        marks[1] = .script;
    } else if (eql(u8, cmd, "try") and n >= 2) {
        marks[1] = .script;
        var i: usize = 2;
        while (i < n) {
            const k = i + @as(usize, if (oneOf(text(src, ws, i), &.{ "on", "trap" })) 3 else 1);
            if (k < n) marks[k] = .script;
            i = k + 1;
        }
    } else if (eql(u8, cmd, "switch")) {
        var i: usize = 1;
        while (i < n) {
            const t = text(src, ws, i);
            if (t.len < 2 or t[0] != '-') break;
            i += if (oneOf(t, &.{ "-matchvar", "-indexvar" })) 2 else 1;
            if (eql(u8, t, "--")) break;
        }
        i += 1;
        if (i + 1 == n) {
            marks[i] = .pairs;
        } else while (i + 1 < n) : (i += 2) marks[i + 1] = .script;
    } else if (eql(u8, cmd, "apply") and n >= 2) {
        marks[1] = .lambda;
    } else if (eql(u8, cmd, "test") and n >= 5 and std.mem.startsWith(u8, text(src, ws, 3), "-")) {
        var i: usize = 3;
        while (i + 1 < n) : (i += 2) {
            if (oneOf(text(src, ws, i), &.{ "-setup", "-body", "-cleanup" })) marks[i + 1] = .script;
        }
    } else if (oneOf(cmd, &.{ "oo::class", "oo::abstract", "oo::singleton", "oo::configurable" }) and eql(u8, sub, "create") and n == 4) {
        marks[3] = .class;
    } else if (oneOf(cmd, &.{ "oo::define", "oo::objdefine" }) and n >= 3) {
        if (n == 3) marks[2] = .class else _ = classWords(src, ws[2..], marks[2..]);
    }
}

/// The commands of the body of a class.
fn classWords(src: []const u8, ws: []const Word, marks: []Mark) bool {
    const n = ws.len;
    const cmd = text(src, ws, 0);
    if (oneOf(cmd, &.{ "method", "classmethod" }) and n >= 4) {
        marks[n - 1] = .script;
    } else if (eql(u8, cmd, "constructor") and n == 3) {
        marks[2] = .script;
    } else if (oneOf(cmd, &.{ "destructor", "initialise", "initialize" }) and n == 2) {
        marks[1] = .script;
    } else if (oneOf(cmd, &.{ "self", "private" }) and n >= 2) {
        if (n == 2) marks[1] = .class else return classWords(src, ws[1..], marks[1..]);
    } else return false;
    return true;
}

/// Reads one text. Both walks use it.
const Read = struct {
    a: Allocator,
    s: Scan,

    /// The words of the command at `i`, and for each of them if a
    /// backslash-newline stands before it.
    const Command = struct {
        ws: []Word,
        cont: []bool,
        marks: []Mark,
        /// After the blanks that follow the last word.
        end: usize,
        /// A backslash-newline stands after the last word.
        cont_end: bool,
    };

    fn command(r: Read, from: usize, hi: usize, in_bracket: bool, in_class: bool) Error!Command {
        const src = r.s.src;
        var ws: std.ArrayList(Word) = .empty;
        var cont: std.ArrayList(bool) = .empty;
        var i = from;
        while (true) {
            const j = r.s.skipBlanks(i, hi);
            const broken = std.mem.indexOfScalar(u8, src[i..j], '\n') != null;
            if (j >= hi or src[j] == '\n' or src[j] == ';' or (in_bracket and src[j] == ']')) {
                const marks = try r.a.alloc(Mark, ws.items.len);
                classify(src, ws.items, marks, in_class);
                return .{ .ws = ws.items, .cont = cont.items, .marks = marks, .end = j, .cont_end = broken };
            }
            // `{a}b` is an error of Tcl, and a blank would hide it.
            if (ws.items.len > 0 and j == i) return error.Parse;
            const w = r.s.word(j, hi, in_bracket, 0) orelse return error.Parse;
            // A `{*}` with nothing after it, and a word that ends with an
            // escaped carriage return, change with the blanks after them.
            if (w.e > hi or (w.expand and w.cs == w.ce) or std.mem.endsWith(u8, src[w.s..w.e], "\\\r")) return error.Parse;
            try ws.append(r.a, w);
            try cont.append(r.a, broken);
            i = w.e;
        }
    }

    /// The offset after the comment at `i`, without its end of line.
    fn comment(r: Read, from: usize, hi: usize) usize {
        var i = from;
        while (i < hi and r.s.src[i] != '\n') i = r.s.contAt(i, hi) orelse if (r.s.src[i] == '\\') i + 2 else i + 1;
        return @min(i, hi);
    }

    /// The text of a comment with no blanks at its end. A blank after a
    /// backslash stays: without it the backslash takes the next line in.
    fn commentText(r: Read, lo: usize, hi: usize) Error![]const u8 {
        const src = r.s.src;
        const e = lo + std.mem.trimEnd(u8, src[lo..hi], " \t\r").len;
        if (src[e - 1] != '\\' or e == hi) return src[lo..e];
        if (src[e] == '\r') return error.Parse;
        return src[lo .. e + 1];
    }

    /// The parts of a list, or an error when it has something that this
    /// reader leaves alone.
    fn elements(r: Read, lo: usize, hi: usize) Error![]Element {
        const src = r.s.src;
        var out: std.ArrayList(Element) = .empty;
        var i = lo;
        while (true) {
            const from = i;
            var lines: usize = 0;
            while (i < hi and (isBlank(src[i]) or src[i] == '\n')) : (i += 1) {
                if (src[i] == '\n') lines += 1;
            }
            if (i >= hi) return out.items;
            if (i == from and out.items.len > 0) return error.Parse;
            const s = i;
            if (src[i] == '{') {
                i = r.s.braced(i, hi) orelse return error.Parse;
            } else if (src[i] == '"') {
                i += 1;
                while (i < hi and src[i] != '"') i += if (src[i] == '\\') 2 else 1;
                if (i >= hi) return error.Parse;
                i += 1;
            } else while (i < hi and !isBlank(src[i]) and src[i] != '\n') {
                if (r.s.contAt(i, hi) != null) return error.Parse;
                i += if (src[i] == '\\') 2 else 1;
            }
            if (i > hi) return error.Parse;
            try out.append(r.a, .{ .s = s, .e = i, .lines = lines });
        }
    }

    /// The end of the `[...]` that is the whole word, or null.
    fn isBracket(r: Read, w: Word) bool {
        if (w.kind != .bare or w.cs >= w.ce or r.s.src[w.cs] != '[') return false;
        return r.s.bracket(w.cs, w.ce, 0) == w.ce;
    }

    /// True when the blanks at the start of each line of an expression
    /// are between its words, and not in a text.
    fn loose(r: Read, lo: usize, hi: usize) bool {
        const src = r.s.src;
        var i = lo;
        while (i < hi) {
            const e = switch (src[i]) {
                '\\' => r.s.contAt(i, hi) orelse i + 2,
                '"' => r.s.quoted(i, hi, 0),
                '{' => r.s.braced(i, hi),
                '[' => r.s.bracket(i, hi, 0),
                '$' => r.s.dollar(i, hi, 0),
                '}' => null,
                else => i + 1,
            } orelse return false;
            if (e > hi) return false;
            // Each of these is one value, and a blank in it can matter.
            if (oneOf(src[i .. i + 1], &.{ "\"", "{", "[", "$" }) and std.mem.indexOfScalar(u8, src[i..e], '\n') != null) return false;
            i = e;
        }
        return true;
    }
};

const Writer = struct {
    r: Read,
    out: std.ArrayList(u8) = .empty,
    nl: []const u8,
    level: u32 = 0,
    /// One more level for the lines of a `[...]` that stands before a body,
    /// so that nobody reads them as a part of the body.
    hang: usize = 0,

    const How = struct {
        /// The level of the line on which the script starts.
        depth: usize,
        in_class: bool = false,
        /// `block` has each command on a line of its own.
        kind: enum { block, bracket, row },
    };

    fn put(w: *Writer, t: []const u8) Allocator.Error!void {
        try w.out.appendSlice(w.r.a, t);
    }

    fn line(w: *Writer, depth: usize) Allocator.Error!void {
        try w.put(w.nl);
        try w.out.appendNTimes(w.r.a, ' ', depth * step);
    }

    /// Writes the commands from `lo` to `hi`. A bracket ends at its `]`.
    /// Gives the ends of lines after the last command.
    fn script(w: *Writer, lo: usize, hi: usize, how: How) Error!bool {
        const r = w.r;
        const src = r.s.src;
        const block = how.kind == .block;
        const depth = if (how.kind == .bracket) how.depth + 1 else how.depth;
        var i = lo;
        var lines: usize = 0;
        var first = true;
        // The end of the last word.
        var last = lo;
        // The level of the line that the next command stands on.
        var here = how.depth;
        while (true) {
            while (i < hi) {
                if (isBlank(src[i])) {
                    i += 1;
                } else if (src[i] == '\n') {
                    lines += 1;
                    i += 1;
                } else if (r.s.contAt(i, hi)) |j| {
                    lines += 1;
                    i = j;
                } else break;
            }
            if (i >= hi) return lines > 0;
            const c = src[i];
            if (c == ';' and !first and lines == 0) {
                if (i + 1 < hi and src[i + 1] == '#') {
                    // The place of a comment after a command is a choice.
                    const gap = src[last..i].len - std.mem.trimEnd(u8, src[last..i], " ").len;
                    try w.out.appendNTimes(r.a, ' ', @max(gap, 1));
                }
                try w.put(";");
                i += 1;
                if (i < hi and src[i] == '#') {
                    const e = r.comment(i, hi);
                    try w.put(try r.commentText(i, e));
                    i = e;
                }
                continue;
            }
            if (!first or (block and how.depth > 0)) {
                if (lines > 0 or (first and block)) {
                    if (!first and lines > 1) try w.put(w.nl);
                    try w.line(depth);
                    here = depth;
                } else try w.put(" ");
            }
            lines = 0;
            first = false;
            if (c == ';') {
                try w.put(";");
                i += 1;
            } else if (c == '#') {
                const e = r.comment(i, hi);
                try w.put(try r.commentText(i, e));
                i = e;
            } else {
                const cmd = try r.command(i, hi, how.kind == .bracket, how.in_class);
                here = try w.command(cmd, here);
                i = cmd.end;
                last = cmd.ws[cmd.ws.len - 1].e;
                if (cmd.cont_end and how.kind == .bracket) {
                    if (i < hi) return error.Parse;
                    try w.put(" \\");
                    return true;
                }
                if (cmd.cont_end) lines += 1;
            }
        }
    }

    /// Gives the level of the line on which the command ends.
    fn command(w: *Writer, cmd: Read.Command, depth: usize) Error!usize {
        var here = depth;
        for (cmd.ws, cmd.cont, cmd.marks, 0..) |x, cont, mark, k| {
            if (cont) {
                here = depth + 1 + w.hang;
                try w.put(" \\");
                try w.line(here);
            } else if (k > 0) {
                const gap = x.s - cmd.ws[k - 1].e;
                try w.out.appendNTimes(w.r.a, ' ', if (gap > 1 and w.table(cmd.ws[k - 1].e, x.s)) gap else 1);
            }
            const hang = w.hang;
            defer w.hang = hang;
            if (mark == .script or mark == .class) {
                w.hang = 0;
            } else for (cmd.marks[k + 1 ..]) |m| {
                if (m == .script) w.hang = 1;
            }
            try w.word(x, mark, here);
        }
        return depth;
    }

    /// True when the line above or below has the same first word, and a
    /// word that starts at the column of `at`.
    fn table(w: *Writer, from: usize, at: usize) bool {
        const src = w.r.s.src;
        for (src[from..at]) |c| if (c != ' ') return false;
        const lo = at - @min(at, 200);
        const start = if (std.mem.lastIndexOfScalar(u8, src[lo..at], '\n')) |k| lo + k + 1 else if (lo == 0) 0 else return false;
        const col = at - start;
        const mine = firstWord(src[start..at]);
        const end = std.mem.indexOfScalarPos(u8, src, at, '\n') orelse src.len;
        const above = if (start == 0) "" else blk: {
            const k = std.mem.lastIndexOfScalar(u8, src[0 .. start - 1], '\n');
            break :blk src[if (k) |x| x + 1 else 0 .. start - 1];
        };
        const below = if (end == src.len) "" else src[end + 1 .. std.mem.indexOfScalarPos(u8, src, end + 1, '\n') orelse src.len];
        for ([_][]const u8{ above, below }) |l| {
            if (l.len > col and !isBlank(l[col]) and l[col - 1] == ' ' and eql(u8, firstWord(l), mine)) return true;
        }
        return false;
    }

    fn firstWord(l: []const u8) []const u8 {
        var it = std.mem.tokenizeAny(u8, l, " \t");
        return it.next() orelse "";
    }

    fn word(w: *Writer, x: Word, mark: Mark, depth: usize) Error!void {
        const src = w.r.s.src;
        const mark_out = w.out.items.len;
        if (w.level < max_depth) {
            w.level += 1;
            defer w.level -= 1;
            if (w.known(x, mark, depth)) |done| {
                if (done) return;
            } else |e| if (e != error.Parse) return e;
        }
        w.out.shrinkRetainingCapacity(mark_out);
        try w.put(src[x.s..x.e]);
    }

    /// Writes a word that is more than data. False for each other one.
    fn known(w: *Writer, x: Word, mark: Mark, depth: usize) Error!bool {
        const r = w.r;
        if (r.isBracket(x)) {
            try w.put(r.s.src[x.s..x.cs]);
            try w.put("[");
            if (try w.script(x.cs + 1, x.ce - 1, .{ .depth = depth, .kind = .bracket })) try w.line(depth);
            try w.put("]");
            return true;
        }
        if (x.kind != .braced) return false;
        switch (mark) {
            .data => return false,
            .script, .class => try w.body(x, mark == .class, depth),
            .expr => return w.expression(x),
            .pairs => try w.pairs(x, depth),
            .lambda => try w.lambda(x, depth),
        }
        return true;
    }

    fn body(w: *Writer, x: Word, in_class: bool, depth: usize) Error!void {
        const r = w.r;
        const src = r.s.src;
        try w.put("{");
        if (!try rows(r, x.cs, x.ce, in_class)) {
            if (std.mem.trim(u8, src[x.cs..x.ce], " \t").len == 0) {
                try w.put(src[x.cs..x.ce]);
                return w.put("}");
            }
            if (isBlank(src[x.cs])) try w.put(" ");
            const at = w.out.items.len;
            _ = try w.script(x.cs, x.ce, .{ .depth = depth, .in_class = in_class, .kind = .row });
            // The blank of a last word such as `\ ` is not a gap.
            if (isBlank(src[x.ce - 1]) and w.out.items.len > at and !isBlank(w.out.items[w.out.items.len - 1])) try w.put(" ");
            return w.put("}");
        }
        var i = x.cs;
        while (i < x.ce and isBlank(src[i])) i += 1;
        if (i < x.ce and src[i] == '#') {
            const e = r.comment(i, x.ce);
            try w.put(" ");
            try w.put(try r.commentText(i, e));
            i = e;
        }
        // An empty body keeps its two lines, as in a chain of `elseif`.
        _ = try w.script(i, x.ce, .{ .depth = depth + 1, .in_class = in_class, .kind = .block });
        try w.line(depth);
        try w.put("}");
    }

    /// True when the script has an end of line between two commands, or at
    /// one of its ends.
    fn rows(r: Read, lo: usize, hi: usize, in_class: bool) Error!bool {
        const src = r.s.src;
        var i = lo;
        while (i < hi) {
            if (src[i] == '\n' or r.s.contAt(i, hi) != null) return true;
            if (isBlank(src[i]) or src[i] == ';') {
                i += 1;
            } else if (src[i] == '#') {
                i = r.comment(i, hi);
            } else {
                const cmd = try r.command(i, hi, false, in_class);
                if (cmd.cont_end) return true;
                i = cmd.end;
            }
        }
        return false;
    }

    /// Moves the lines of an expression as far as its first line moves.
    fn expression(w: *Writer, x: Word) Error!bool {
        const src = w.r.s.src;
        if (std.mem.indexOfScalar(u8, src[x.cs..x.ce], '\n') == null or !w.r.loose(x.cs, x.ce)) return false;
        const start = if (std.mem.lastIndexOfScalar(u8, src[0..x.s], '\n')) |k| k + 1 else 0;
        const was = indent(src[start..]).cols;
        const top = if (std.mem.lastIndexOfScalar(u8, w.out.items, '\n')) |k| k + 1 else 0;
        const now = indent(w.out.items[top..]).cols;
        var it = std.mem.splitScalar(u8, src[x.s..x.e], '\n');
        try w.put(std.mem.trimEnd(u8, it.first(), "\r"));
        while (it.next()) |raw| {
            const l = std.mem.trimEnd(u8, raw, "\r");
            const in = indent(l);
            try w.put(w.nl);
            if (in.bytes < l.len) try w.out.appendNTimes(w.r.a, ' ', (in.cols + now) -| was);
            try w.put(l[in.bytes..]);
        }
        return true;
    }

    fn indent(l: []const u8) struct { bytes: usize, cols: usize } {
        var cols: usize = 0;
        for (l, 0..) |c, k| switch (c) {
            ' ' => cols += 1,
            '\t' => cols = (cols / 8 + 1) * 8,
            else => return .{ .bytes = k, .cols = cols },
        };
        return .{ .bytes = l.len, .cols = cols };
    }

    /// The patterns and the bodies of `switch`.
    fn pairs(w: *Writer, x: Word, depth: usize) Error!void {
        const r = w.r;
        const list = try r.elements(x.cs, x.ce);
        if (list.len == 0 or list.len % 2 != 0) return error.Parse;
        var long = false;
        for (list) |el| if (el.lines > 0) {
            long = true;
        };
        // A list on one line has no indent, and its blanks can be a table.
        if (!long) return error.Parse;
        try w.put("{");
        for (list, 0..) |el, k| {
            if (el.lines > 0 or k == 0) {
                if (el.lines > 1 and k > 0) try w.put(w.nl);
                try w.line(depth + 1);
            } else {
                const gap = el.s - list[k - 1].e;
                try w.out.appendNTimes(r.a, ' ', if (gap > 1 and w.column(list, k)) gap else 1);
            }
            const body_word = if (k % 2 == 1) el.word(r.s.src) else null;
            if (body_word) |b| try w.word(b, .script, depth + 1) else try w.put(r.s.src[el.s..el.e]);
        }
        try w.line(depth);
        try w.put("}");
    }

    /// True when the body before or after stands at the same column.
    fn column(w: *Writer, list: []const Element, k: usize) bool {
        const src = w.r.s.src;
        for (src[list[k - 1].e..list[k].s]) |c| if (c != ' ') return false;
        const col = columnOf(src, list[k].s) orelse return false;
        if (k >= 2 and list[k - 2].lines == 0 and columnOf(src, list[k - 2].s) == col) return true;
        return k + 2 < list.len and list[k + 2].lines == 0 and columnOf(src, list[k + 2].s) == col;
    }

    fn columnOf(src: []const u8, at: usize) ?usize {
        const lo = at - @min(at, 200);
        const k = std.mem.lastIndexOfScalar(u8, src[lo..at], '\n') orelse return null;
        return at - (lo + k + 1);
    }

    fn lambda(w: *Writer, x: Word, depth: usize) Error!void {
        const src = w.r.s.src;
        const list = try w.r.elements(x.cs, x.ce);
        if (list.len < 2 or list.len > 3) return error.Parse;
        const b = list[1].word(src) orelse return error.Parse;
        try w.put(src[x.s..list[1].s]);
        // Blanks and ends of lines around the parts stay as they are.
        if (std.mem.indexOfScalar(u8, src[x.s..list[1].s], '\n') != null) return error.Parse;
        try w.word(b, .script, depth);
        try w.put(src[list[1].e..x.e]);
    }
};

/// The end of the code: `source` stops at a Ctrl-Z.
fn codeEnd(src: []const u8) usize {
    return std.mem.indexOfScalar(u8, src, 0x1a) orelse src.len;
}

/// The text in the one style. The caller frees the arena of `a`.
pub fn format(a: Allocator, src: []const u8) Error![]const u8 {
    // A table can lose the line that held its columns, so look again.
    var got = try once(a, src);
    for (0..3) |_| {
        const next = try once(a, got);
        if (eql(u8, next, got)) break;
        got = next;
    }
    return got;
}

fn once(a: Allocator, src: []const u8) Error![]const u8 {
    const end = codeEnd(src);
    const lf = std.mem.indexOfScalar(u8, src, '\n');
    const crlf = if (lf) |k| k > 0 and src[k - 1] == '\r' else false;
    const bom = if (std.mem.startsWith(u8, src, "\xef\xbb\xbf")) @as(usize, 3) else 0;
    var w: Writer = .{ .r = .{ .a = a, .s = .{ .src = src } }, .nl = if (crlf) "\r\n" else "\n" };
    try w.put(src[0..bom]);
    _ = try w.script(bom, end, .{ .depth = 0, .kind = .block });
    // A backslash at the end of a file would take the new line in.
    if (w.out.items.len > bom and !std.mem.endsWith(u8, std.mem.trimEnd(u8, w.out.items, "\r"), "\\")) try w.put(w.nl);
    try w.put(src[end..]);
    return w.out.items;
}

// ---- The proof ----

/// True when both texts have the same commands, words, and comments.
pub fn same(a: Allocator, x: []const u8, y: []const u8) Error!bool {
    const ex = codeEnd(x);
    const ey = codeEnd(y);
    if (!eql(u8, x[ex..], y[ey..])) return false;
    return eql(u8, try words(a, x[0..ex]), try words(a, y[0..ey]));
}

fn words(a: Allocator, src: []const u8) Error![]const u8 {
    var p: Proof = .{ .r = .{ .a = a, .s = .{ .src = src } } };
    try p.script(0, src.len, false, false, 0);
    return p.out.items;
}

/// Writes the words with no layout: a zero byte ends each word, and 1 each
/// command and each comment.
const Proof = struct {
    r: Read,
    out: std.ArrayList(u8) = .empty,

    fn put(p: *Proof, t: []const u8) Allocator.Error!void {
        try p.out.appendSlice(p.r.a, t);
    }

    fn script(p: *Proof, lo: usize, hi: usize, in_bracket: bool, in_class: bool, level: u32) Error!void {
        const src = p.r.s.src;
        var i = lo;
        while (i < hi) {
            if (isBlank(src[i]) or src[i] == '\n' or src[i] == ';') {
                i += 1;
            } else if (p.r.s.contAt(i, hi)) |j| {
                i = j;
            } else if (src[i] == '#') {
                const e = p.r.comment(i, hi);
                try p.put(std.mem.trimEnd(u8, src[i..e], " \t\r"));
                try p.put("\x01");
                i = e;
            } else {
                const cmd = try p.r.command(i, hi, in_bracket, in_class);
                for (cmd.ws, cmd.marks) |x, m| {
                    try p.word(x, m, level);
                    try p.put("\x00");
                }
                try p.put("\x01");
                i = cmd.end;
            }
        }
    }

    fn word(p: *Proof, x: Word, mark: Mark, level: u32) Error!void {
        const src = p.r.s.src;
        const at = p.out.items.len;
        if (level < max_depth) {
            if (p.known(x, mark, level + 1)) |done| {
                if (done) return;
            } else |e| if (e != error.Parse) return e;
        }
        p.out.shrinkRetainingCapacity(at);
        try p.put(src[x.s..x.e]);
    }

    /// Writes an expression without the blanks at the ends of its lines. It
    /// finds the values with a stack of what is open, and not with the
    /// scanner of the format: so the two cannot make the same mistake.
    fn expression(p: *Proof, t: []const u8) Error!void {
        var open: std.ArrayList(u8) = .empty;
        var i: usize = 0;
        while (i < t.len) {
            const top = open.getLastOrNull() orelse 0;
            const c = t[i];
            if (top == 0 and c == '\n') {
                while (p.out.items.len > 0 and p.out.items[p.out.items.len - 1] == '\r') p.out.items.len -= 1;
                try p.put("\n");
                i += 1;
                while (i < t.len and isBlank(t[i])) i += 1;
                continue;
            }
            var n: usize = 1;
            if (c == '\\' and i + 1 < t.len) {
                // The new line after a backslash is an end of a line, too.
                if (top != 0 or (t[i + 1] != '\n' and t[i + 1] != '\r')) n = 2;
            } else if (c == top) {
                open.items.len -= 1;
            } else if (c == '{' and top != '"' and top != ')') {
                try open.append(p.r.a, '}');
            } else if (top != '}') {
                if (c == '[') try open.append(p.r.a, ']');
                if (c == '"' and top != ')') try open.append(p.r.a, '"');
                if (c == '$') {
                    if (std.mem.startsWith(u8, t[i..], "${")) {
                        n = (std.mem.indexOfScalar(u8, t[i..], '}') orelse t.len - i - 1) + 1;
                    } else {
                        while (i + n < t.len and (std.ascii.isAlphanumeric(t[i + n]) or t[i + n] == '_' or t[i + n] == ':')) n += 1;
                        if (i + n < t.len and t[i + n] == '(') {
                            n += 1;
                            try open.append(p.r.a, ')');
                        }
                    }
                }
            }
            try p.put(t[i .. i + n]);
            i += n;
        }
    }

    fn known(p: *Proof, x: Word, mark: Mark, level: u32) Error!bool {
        const src = p.r.s.src;
        if (p.r.isBracket(x)) {
            try p.put(src[x.s .. x.cs + 1]);
            try p.script(x.cs + 1, x.ce - 1, true, false, level);
            try p.put("]");
            return true;
        }
        if (x.kind != .braced) return false;
        switch (mark) {
            .data => return false,
            .script, .class => {
                try p.put("{");
                try p.script(x.cs, x.ce, false, mark == .class, level);
                try p.put("}");
            },
            .expr => {
                try p.put("{");
                try p.expression(src[x.cs..x.ce]);
                try p.put("}");
            },
            .pairs, .lambda => {
                const list = try p.r.elements(x.cs, x.ce);
                if (mark == .pairs and list.len % 2 != 0) return false;
                try p.put("{");
                for (list, 0..) |el, k| {
                    const b = if (k % 2 == 1) el.word(src) else null;
                    if (b) |body| try p.word(body, .script, level) else try p.put(src[el.s..el.e]);
                    try p.put("\x00");
                }
                try p.put("}");
            },
        }
        return true;
    }
};
