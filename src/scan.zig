//! The scanner of the Tcl language (Tcl.n, the 12 rules): scripts,
//! commands, words, braces, quotes, variables, and command
//! substitutions. It does not import the interpreter. `Parser(B)` is
//! generic over a builder `B`, which gives the types of the output and
//! makes them: `parse.zig` makes the compiled form of a script, and
//! `cext/parse.zig` makes the `Tcl_Token` arrays of the C API with a
//! builder of empty types. The scan of the source is one code for both.
//!
//! `B` declares the types `Part` (a union with `lit`, `variable`, and
//! `script`), `VarRef` (a struct with `name` and `index`), `Word`, `Cmd`,
//! and `Script`, and the functions `litWord`, `emptyWord`, `partWord`,
//! `multiWord`, `setLine`, `isLit`, `expandOf`, `cmd`, and `script`.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const bytescan = @import("bytescan");
const Allocator = std.mem.Allocator;
const value = @import("value.zig");

/// The variable part of `v`: a copy on `a` when the part keeps a pointer.
fn varPart(comptime P: type, a: Allocator, v: anytype) !P {
    const F = @FieldType(P, "variable");
    if (F == @TypeOf(v)) return .{ .variable = v };
    const p = try a.create(@TypeOf(v));
    p.* = v;
    return .{ .variable = p };
}

/// A braced word of a command with a backslash-newline: its index and
/// its text in the script, with each backslash-newline.
pub const ContWord = struct { word: u32, source: []const u8 };

/// Where `parseParts` stops: the end of a bare word, of a bare word in
/// brackets, of a quoted word, of an array index, or of the text.
pub const scan_mode = enum { bare, bare_bracket, quote, index, all };

pub fn Parser(comptime B: type) type {
    return struct {
        const Self = @This();
        const Part = B.Part;
        const VarRef = B.VarRef;
        const Word = B.Word;
        const Cmd = B.Cmd;
        const Script = B.Script;
        pub const Parts = PartsOf(Part);

        a: Allocator,
        /// The allocator of the lists that grow, or null for `a`. Its
        /// `free` frees a block (`Heap.eagerAllocator`), and the result keeps
        /// exact copies in `a`: with `a` alone, each step of growth
        /// stayed as a hole in a page until a collection (#2534).
        tmp: ?Allocator = null,
        src: []const u8,
        pos: usize = 0,
        /// The buffers of the word and the command that the parser reads
        /// now, kept for the next one. The heap frees a block only in a
        /// collection, so a new buffer for each word made a long script
        /// cost several times its size before a collection (#2482). A
        /// nested read takes fresh buffers.
        spare_text: std.ArrayList(u8) = .empty,
        spare_parts: std.ArrayList(Part) = .empty,
        spare_words: std.ArrayList(Word) = .empty,
        line: u32 = 1,
        /// What is wrong, after error.TclError.
        message: []const u8 = "",
        /// Where the error is, after error.TclError, as the term of the Tcl
        /// parser: the open delimiter with no close, or the byte after a
        /// close delimiter that does not end the word.
        term: usize = 0,
        /// The rules of Tcl 9.x: a quote, a brace, or a paren with no
        /// backslash in the index of `$name(...)` is an error.
        tcl9: bool = false,
        /// The open paren of the index that the parser reads now.
        index_paren: usize = 0,
        /// The nesting of command substitutions. A limit keeps the parser
        /// off the end of the native stack.
        depth: u32 = 0,
        /// A high surrogate and a `\u` escape of a low surrogate after it
        /// are one character: the rule of Tcl 8.6. Tcl 9.1 keeps two.
        join_halves: bool = true,
        /// The source text of the last braced word with a backslash-newline,
        /// or null. The loop of the words of a command reads it.
        cont_source: ?[]const u8 = null,
        /// The commands before a syntax error in the outermost script.
        partial: []Cmd = &.{},
        /// The start and the line of the outermost command that the parse
        /// is in: after a syntax error, the command of the error.
        cmd_start: usize = 0,
        cmd_line: u32 = 1,

        /// The count of the array indexes that the parse is in: `$a($b($c(`
        /// is 3 deep. The limit is `max_depth`, because `parseVar` and
        /// `parseParts` call each other one time for each level.
        index_depth: u32 = 0,

        pub const max_depth = 200;

        pub const PError = error{ OutOfMemory, TclError };

        fn fail(p: *Self, msg: []const u8) PError {
            p.message = msg;
            return error.TclError;
        }

        fn isWordSpace(c: u8) bool {
            return c == ' ' or c == '\t' or c == '\r' or c == 11 or c == 12;
        }

        fn atBsNewline(p: *Self) bool {
            return p.pos + 1 < p.src.len and p.src[p.pos] == '\\' and p.src[p.pos + 1] == '\n';
        }

        fn skipSpace(p: *Self) void {
            while (p.pos < p.src.len) {
                if (isWordSpace(p.src[p.pos])) {
                    p.pos += 1;
                } else if (p.atBsNewline()) {
                    p.pos += 2;
                    p.line += 1;
                } else break;
            }
        }

        /// Parses commands to the end of the text, or to the `]` that closes
        /// a command substitution when `bracket` is true.
        /// Frees the spare buffers, when `tmp` is set.
        pub fn deinit(p: *Self) void {
            if (p.tmp == null) return;
            p.spare_text.deinit(p.grow());
            p.spare_parts.deinit(p.grow());
            p.spare_words.deinit(p.grow());
        }

        fn grow(p: *const Self) Allocator {
            return p.tmp orelse p.a;
        }

        /// The items of a list of `tmp`, as an exact copy in `a`.
        fn keep(p: *const Self, comptime T: type, items: []const T) Allocator.Error![]T {
            if (p.tmp == null or items.len == 0) return @constCast(items);
            return p.a.dupe(T, items);
        }

        pub fn parseScript(p: *Self, bracket: bool) PError!*Script {
            if (p.depth >= max_depth) return p.fail("too many nested command substitutions");
            const open = p.pos -| 1;
            const outermost = p.depth == 0;
            p.depth += 1;
            defer p.depth -= 1;
            var list: std.ArrayList(Cmd) = .empty;
            errdefer if (outermost) {
                p.partial = list.items;
            };
            while (true) {
                // Rule 1: commands end at a newline or a semicolon.
                while (p.pos < p.src.len) {
                    const c = p.src[p.pos];
                    if (c == '\n') {
                        p.line += 1;
                        p.pos += 1;
                    } else if (c == ';' or isWordSpace(c)) {
                        p.pos += 1;
                    } else if (p.atBsNewline()) {
                        p.pos += 2;
                        p.line += 1;
                    } else break;
                }
                if (p.pos >= p.src.len) {
                    if (bracket) {
                        p.term = open;
                        return p.fail("missing close-bracket");
                    }
                    break;
                }
                if (bracket and p.src[p.pos] == ']') {
                    p.pos += 1;
                    break;
                }
                // Rule 10: a comment starts where a command starts.
                if (p.src[p.pos] == '#') {
                    while (true) {
                        p.pos = bytescan.find(comptime bytescan.Set.of("\n\\"), p.src, p.pos);
                        if (p.pos >= p.src.len or p.src[p.pos] == '\n') break;
                        if (p.src[p.pos] == '\\' and p.pos + 1 < p.src.len) {
                            if (p.src[p.pos + 1] == '\n') p.line += 1;
                            p.pos += 1;
                        }
                        p.pos += 1;
                    }
                    continue;
                }
                const line = p.line;
                var words = p.spare_words;
                p.spare_words = .empty;
                defer {
                    words.clearRetainingCapacity();
                    if (p.tmp != null) p.spare_words.deinit(p.grow());
                    p.spare_words = words;
                }
                var conts: std.ArrayList(ContWord) = .empty;
                var has_expand = false;
                const text_start = p.pos;
                if (outermost) {
                    p.cmd_start = text_start;
                    p.cmd_line = line;
                }
                var text_end = p.pos;
                while (true) {
                    p.skipSpace();
                    // The text of a command runs to its end, with the blanks
                    // before its terminator, as the command of Tcl_ParseCommand:
                    // the trace of an error shows `"error x   "`.
                    if (words.items.len > 0) text_end = p.pos;
                    if (p.pos >= p.src.len) break;
                    const c = p.src[p.pos];
                    if (c == '\n' or c == ';') {
                        p.pos += 1;
                        if (c == '\n') p.line += 1;
                        break;
                    }
                    if (bracket and c == ']') break;
                    const word_line = p.line;
                    p.cont_source = null;
                    var w = try p.parseWord(bracket);
                    B.setLine(&w, word_line);
                    // A braced word ends with its braces, so the source of the
                    // parser is the source of this word.
                    if (p.cont_source) |src| if (B.isLit(w) and p.pos > 0 and p.src[p.pos - 1] == '}') {
                        try conts.append(p.grow(), .{ .word = @intCast(words.items.len), .source = src });
                    };
                    text_end = p.pos;
                    has_expand = has_expand or B.expandOf(w);
                    try words.append(p.grow(), w);
                }
                if (words.items.len == 0) continue;
                // The command keeps an exact copy of its words: the list
                // grows with room to spare, which a long script would keep
                // for each command (#2482).
                const exact = try p.a.dupe(Word, words.items);
                try list.append(p.grow(), try B.cmd(p.a, exact, line, has_expand, p.src[text_start..text_end], try p.keep(ContWord, conts.items)));
                if (p.tmp != null) conts.deinit(p.grow());
            }
            // An exact copy of the commands too: the list grows with room
            // to spare, half of the bytes of a short script (#2534).
            const cmds = try p.a.dupe(Cmd, list.items);
            if (p.tmp != null) list.deinit(p.grow());
            return B.script(p.a, cmds, p.src);
        }

        fn wordEnd(p: *Self, bracket: bool) bool {
            if (p.pos >= p.src.len) return true;
            const c = p.src[p.pos];
            return isWordSpace(c) or c == '\n' or c == ';' or (bracket and c == ']') or p.atBsNewline();
        }

        fn parseWord(p: *Self, bracket: bool) PError!Word {
            return p.wordOut(bracket, void, {});
        }

        /// Reads one word. In the token mode (`O` is not `void`), `out`
        /// gets the tokens of its parts, and `partEnd` after the parts,
        /// so that a word with no part gets an empty text token.
        fn wordOut(p: *Self, bracket: bool, comptime O: type, out: O) PError!Word {
            const tokens = O != void;
            var expand = false;
            // Rule 5: {*} in front of a word expands it as a list. A blank
            // or a backslash-newline after it makes the word `*`.
            if (std.mem.startsWith(u8, p.src[p.pos..], "{*}") and p.pos + 3 < p.src.len) {
                const c = p.src[p.pos + 3];
                const cont = c == '\\' and p.pos + 4 < p.src.len and p.src[p.pos + 4] == '\n';
                if (!isWordSpace(c) and c != '\n' and c != ';' and !cont) {
                    expand = true;
                    p.pos += 3;
                }
            }
            if (tokens) out.partBegin();
            const word_start = p.pos;
            const c = p.src[p.pos];
            if (c == '{') {
                // Rule 6: braces quote with no substitution.
                const open = p.pos;
                const text = try p.bracedOut(O, out);
                if (tokens) out.partEnd(open + 1);
                if (!p.wordEnd(bracket)) {
                    p.term = p.pos;
                    return p.fail("extra characters after close-brace");
                }
                return B.litWord(expand, text);
            }
            var parts: Parts = .{ .a = p.grow(), .keep = p.a, .buf = p.spare_text, .list = p.spare_parts };
            p.spare_text = .empty;
            p.spare_parts = .empty;
            defer {
                parts.buf.clearRetainingCapacity();
                parts.list.clearRetainingCapacity();
                if (p.tmp != null) {
                    p.spare_text.deinit(parts.a);
                    p.spare_parts.deinit(parts.a);
                }
                p.spare_text = parts.buf;
                p.spare_parts = parts.list;
            }
            var quoted_start: usize = 0;
            var quoted_end: usize = 0;
            if (c == '"') {
                // Rule 4: double quotes group, with substitution.
                const quote = p.pos;
                p.pos += 1;
                try p.partsOut(&parts, .quote, O, out);
                if (tokens) out.partEnd(p.pos);
                if (p.pos >= p.src.len) {
                    p.term = quote;
                    return p.fail("missing \"");
                }
                quoted_start = quote + 1;
                quoted_end = p.pos;
                p.pos += 1;
                if (!p.wordEnd(bracket)) {
                    p.term = p.pos;
                    return p.fail("extra characters after close-quote");
                }
            } else {
                try p.partsOut(&parts, if (bracket) .bare_bracket else .bare, O, out);
                if (tokens) out.partEnd(p.pos);
            }
            const list = try parts.finish();
            if (list.len == 0) return B.emptyWord(expand);
            if (list.len == 1) {
                if (list[0] == .lit) {
                    // A quoted word of `{*}` with no escape is the text of the
                    // source, as a braced word is, so its parts keep their
                    // place (`infoframe.zig`).
                    var text = list[0].lit;
                    // A word with no escape is the text of the source, which
                    // the script keeps: the copy of the parts is then garbage
                    // (#2482).
                    if (std.mem.eql(u8, text, p.src[word_start..p.pos])) {
                        // The free of `tmp` frees the copy at once (#2534).
                        if (p.tmp) |t| t.free(text);
                        text = p.src[word_start..p.pos];
                    }
                    if (expand and quoted_end > quoted_start and quoted_end - quoted_start == text.len) text = p.src[quoted_start..quoted_end];
                    return B.litWord(expand, text);
                }
                return B.partWord(expand, list[0]);
            }
            return B.multiWord(expand, try p.a.dupe(Part, list));
        }

        /// One command in the token mode of `Tcl_ParseCommand` (tclParse.c):
        /// the blank lines and comments before it, then its words up to a
        /// newline, a semicolon, a close bracket when `bracket` is true, or
        /// the end of the text. `out` gets `comment` (the range of the
        /// comments), `commandStart`, `wordStart` and `wordEnd` for each
        /// word, and the calls of `parsePartsTokens`. Returns the byte of
        /// the terminator, or the end of the text. `pos` is after the
        /// terminator.
        pub fn parseCommandTokens(p: *Self, bracket: bool, out: anytype) PError!usize {
            // The comments: blank lines and lines that start with `#`. A
            // semicolon is not blank here: it ends an empty command.
            var comment_start: ?usize = null;
            var comment_end: usize = 0;
            while (true) {
                while (true) {
                    p.skipSpace();
                    if (p.pos >= p.src.len or p.src[p.pos] != '\n') break;
                    p.pos += 1;
                    p.line += 1;
                }
                if (p.pos >= p.src.len or p.src[p.pos] != '#') break;
                if (comment_start == null) comment_start = p.pos;
                // A comment ends after its newline. A backslash takes the
                // byte after it, so a backslash-newline continues it.
                while (p.pos < p.src.len) {
                    const c = p.src[p.pos];
                    if (c == '\\' and p.pos + 1 < p.src.len) {
                        if (p.src[p.pos + 1] == '\n') p.line += 1;
                        p.pos += 2;
                    } else {
                        p.pos += 1;
                        if (c == '\n') {
                            p.line += 1;
                            break;
                        }
                    }
                }
                comment_end = p.pos;
            }
            if (comment_start) |a| out.comment(a, comment_end);
            out.commandStart(p.pos);
            while (true) {
                p.skipSpace();
                if (p.pos >= p.src.len) return p.pos;
                const c = p.src[p.pos];
                if (c == '\n' or c == ';' or (bracket and c == ']')) {
                    p.pos += 1;
                    if (c == '\n') p.line += 1;
                    return p.pos - 1;
                }
                const wi = out.wordStart(p.pos);
                const w = try p.wordOut(bracket, @TypeOf(out), out);
                out.wordEnd(wi, p.pos, B.expandOf(w));
            }
        }

        /// Reads a braced word. `pos` is at the open brace.
        pub fn parseBraced(p: *Self) PError![]const u8 {
            return p.bracedOut(void, {});
        }

        /// `parseBraced` in the token mode of `parsePartsTokens`: the text
        /// between the braces (`braceText`), with a backslash token for each
        /// backslash-newline and the spaces and tabs after it.
        pub fn parseBracedTokens(p: *Self, out: anytype) PError![]const u8 {
            return p.bracedOut(@TypeOf(out), out);
        }

        fn bracedOut(p: *Self, comptime O: type, out: O) PError![]const u8 {
            const tokens = O != void;
            const start = p.pos + 1;
            var depth: usize = 1;
            var has_cont = false;
            // The start of the text after the last backslash-newline.
            var seg = start;
            p.pos += 1;
            while (true) : (p.pos += 1) {
                // The bytes with a rule of their own; the others are text.
                p.pos = bytescan.find(comptime bytescan.Set.of("\\\n{}"), p.src, p.pos);
                if (p.pos >= p.src.len) break;
                const c = p.src[p.pos];
                if (c == '\\') {
                    if (p.pos + 1 < p.src.len and p.src[p.pos + 1] == '\n') {
                        has_cont = true;
                        p.line += 1;
                        if (tokens) {
                            if (p.pos > seg) out.braceText(seg, p.pos);
                            seg = p.pos + 2;
                            while (seg < p.src.len and (p.src[seg] == ' ' or p.src[seg] == '\t')) seg += 1;
                            out.backslash(p.pos, seg);
                        }
                    }
                    p.pos += 1;
                } else if (c == '\n') {
                    p.line += 1;
                } else if (c == '{') {
                    depth += 1;
                } else if (c == '}') {
                    depth -= 1;
                    if (depth == 0) break;
                }
            }
            if (p.pos >= p.src.len) {
                p.pos = p.src.len;
                p.term = start - 1;
                return p.fail("missing close-brace");
            }
            const text = p.src[start..p.pos];
            if (tokens and p.pos > seg) out.braceText(seg, p.pos);
            p.pos += 1;
            if (!has_cont) return text;
            p.cont_source = text;
            // A backslash-newline in braces becomes one space.
            var joined: std.ArrayList(u8) = .empty;
            var i: usize = 0;
            while (i < text.len) {
                if (text[i] == '\\' and i + 1 < text.len and text[i + 1] == '\n') {
                    i += 2;
                    while (i < text.len and (text[i] == ' ' or text[i] == '\t')) i += 1;
                    try joined.append(p.a, ' ');
                } else if (text[i] == '\\' and i + 1 < text.len) {
                    try joined.appendSlice(p.a, text[i .. i + 2]);
                    i += 2;
                } else {
                    try joined.append(p.a, text[i]);
                    i += 1;
                }
            }
            return joined.items;
        }

        pub const Mode = scan_mode;

        /// The bytes of `parseParts` with a rule of their own in `mode`: the
        /// substitutions, the line feed (the line count), and the end of the
        /// mode.
        fn partStop(comptime mode: Mode) bytescan.Set {
            const subst = bytescan.Set.of("\\$[\n");
            return switch (mode) {
                .bare => subst.with(bytescan.Set.of(" \t\r\x0b\x0c;")),
                .bare_bracket => subst.with(bytescan.Set.of(" \t\r\x0b\x0c;]")),
                .quote => subst.with(bytescan.Set.of("\"")),
                .index => subst.with(bytescan.Set.of(")\"{}(")),
                .all => subst,
            };
        }

        /// Reads text with substitutions (rules 7, 8, and 9) until the end
        /// for the mode. `all` reads to the end of the text (`subst`).
        pub fn parseParts(p: *Self, parts: *Parts, mode: Mode) PError!void {
            return p.partsOut(parts, mode, void, {});
        }

        /// `parseParts` that also gives each part to `out` as a byte range
        /// of the source: the token mode of the C API (`cext/parse.zig`),
        /// which makes the `Tcl_Token` array of Tcl from it. `out` has the
        /// functions `text`, `backslash`, `command`, `varStart`, `varName`,
        /// `indexEnd`, `varEnd`, and `varNone`. With `void`, the calls are not in the
        /// code, so the interpreter pays nothing for the mode.
        pub fn parsePartsTokens(p: *Self, parts: *Parts, mode: Mode, out: anytype) PError!void {
            return p.partsOut(parts, mode, @TypeOf(out), out);
        }

        fn partsOut(p: *Self, parts: *Parts, mode: Mode, comptime O: type, out: O) PError!void {
            const tokens = O != void;
            while (p.pos < p.src.len) {
                // A run of plain text goes in with one copy.
                const run_end = switch (mode) {
                    inline else => |m| bytescan.find(comptime partStop(m), p.src, p.pos),
                };
                if (run_end > p.pos) {
                    if (tokens) out.text(p.pos, run_end);
                    try parts.buf.appendSlice(parts.a, p.src[p.pos..run_end]);
                    p.pos = run_end;
                    continue;
                }
                const c = p.src[p.pos];
                switch (mode) {
                    .bare => if (isWordSpace(c) or c == '\n' or c == ';') return,
                    .bare_bracket => if (isWordSpace(c) or c == '\n' or c == ';' or c == ']') return,
                    .quote => if (c == '"') return,
                    .index => if (c == ')') {
                        return;
                    } else if (c == '"' or c == '{' or c == '}' or c == '(') {
                        // Tcl 9.x refuses these in an index; Tcl 8.6
                        // takes them as text.
                        if (p.tcl9) {
                            p.term = p.index_paren;
                            return p.fail("invalid character in array index");
                        }
                        if (tokens) out.text(p.pos, p.pos + 1);
                        try parts.buf.append(parts.a, c);
                        p.pos += 1;
                        continue;
                    },
                    .all => {},
                }
                if (c == '\\') {
                    if (mode != .quote and mode != .all and mode != .index and p.atBsNewline()) return;
                    if (p.pos + 1 < p.src.len and p.src[p.pos + 1] == '\n') p.line += 1;
                    const from = p.pos;
                    p.pos = try value.backslashHalves(parts.a, p.src, p.pos, &parts.buf, p.join_halves);
                    if (tokens) out.backslash(from, p.pos);
                } else if (c == '$') {
                    if (try p.varOut(O, out)) |v| {
                        try parts.add(try varPart(Part, parts.keep orelse parts.a, v));
                    } else {
                        try parts.buf.append(parts.a, '$');
                        p.pos += 1;
                    }
                } else if (c == '[') {
                    const open = p.pos;
                    p.pos += 1;
                    const s = try p.parseScript(true);
                    if (tokens) out.command(open, p.pos);
                    try parts.add(.{ .script = s });
                } else {
                    if (c == '\n') p.line += 1;
                    if (tokens) out.text(p.pos, p.pos + 1);
                    try parts.buf.append(parts.a, c);
                    p.pos += 1;
                }
            }
        }

        /// Reads a variable substitution. `pos` is at the `$`. Returns null
        /// when no name follows, so the `$` is a plain character.
        pub fn parseVar(p: *Self) PError!?VarRef {
            return p.varOut(void, {});
        }

        /// `parseVar` in the token mode of `parsePartsTokens`.
        pub fn parseVarTokens(p: *Self, out: anytype) PError!?VarRef {
            return p.varOut(@TypeOf(out), out);
        }

        fn varOut(p: *Self, comptime O: type, out: O) PError!?VarRef {
            const tokens = O != void;
            // The variable token comes first, also when the parse fails.
            const t = if (tokens) out.varStart(p.pos) else {};
            var i = p.pos + 1;
            if (i < p.src.len and p.src[i] == '{') {
                const end = std.mem.indexOfScalarPos(u8, p.src, i, '}') orelse {
                    p.term = i;
                    return p.fail("missing close-brace for variable name");
                };
                const name = p.src[i + 1 .. end];
                if (tokens) {
                    out.varName(i + 1, end);
                    out.varEnd(t, end + 1);
                }
                p.pos = end + 1;
                p.line += @intCast(std.mem.count(u8, name, "\n"));
                // ${a(i)} names an element with a literal index.
                if (name.len > 0 and name[name.len - 1] == ')') {
                    if (std.mem.indexOfScalar(u8, name, '(')) |open| {
                        const idx = try p.a.alloc(Part, 1);
                        idx[0] = .{ .lit = name[open + 1 .. name.len - 1] };
                        return .{ .name = name[0..open], .index = idx };
                    }
                }
                return .{ .name = name };
            }
            const start = i;
            while (i < p.src.len) {
                const c = p.src[i];
                if (std.ascii.isAlphanumeric(c) or c == '_') {
                    i += 1;
                } else if (c == ':' and i + 1 < p.src.len and p.src[i + 1] == ':') {
                    while (i < p.src.len and p.src[i] == ':') i += 1;
                } else break;
            }
            if (i < p.src.len and p.src[i] == '(') {
                if (p.index_depth >= max_depth) return p.fail("too many nested array indexes");
                p.index_depth += 1;
                defer p.index_depth -= 1;
                if (tokens) out.varName(start, i);
                p.pos = i + 1;
                var parts: Parts = .{ .a = p.grow(), .keep = p.a };
                const paren = p.index_paren;
                p.index_paren = i;
                defer p.index_paren = paren;
                try p.partsOut(&parts, .index, O, out);
                if (tokens) out.indexEnd(t, p.pos);
                if (p.pos >= p.src.len) {
                    p.term = i;
                    return p.fail("missing )");
                }
                p.pos += 1;
                if (tokens) out.varEnd(t, p.pos);
                const index = try p.keep(Part, try parts.finish());
                if (p.tmp != null) parts.deinit();
                return .{ .name = p.src[start..i], .index = index };
            }
            if (i == start) {
                if (tokens) out.varNone(t);
                return null;
            }
            p.pos = i;
            if (tokens) {
                out.varName(start, i);
                out.varEnd(t, i);
            }
            return .{ .name = p.src[start..i] };
        }
    };
}

/// Collects the parts of a word. Literal bytes join into one part.
pub fn PartsOf(comptime Part: type) type {
    return struct {
        const Self = @This();
        a: Allocator,
        /// The allocator of the literals, or null for `a`.
        keep: ?Allocator = null,
        buf: std.ArrayList(u8) = .empty,
        list: std.ArrayList(Part) = .empty,

        fn flush(s: *Self) !void {
            if (s.buf.items.len > 0) {
                // The buffer stays for the next run: each literal gets an
                // exact copy (#2482).
                try s.list.append(s.a, .{ .lit = try (s.keep orelse s.a).dupe(u8, s.buf.items) });
                s.buf.clearRetainingCapacity();
            }
        }

        pub fn add(s: *Self, part: Part) !void {
            try s.flush();
            try s.list.append(s.a, part);
        }

        pub fn deinit(s: *Self) void {
            s.buf.deinit(s.a);
            s.list.deinit(s.a);
        }

        pub fn finish(s: *Self) ![]const Part {
            try s.flush();
            return s.list.items;
        }
    };
}
