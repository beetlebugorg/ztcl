//! The compiled form of a script and the parser that makes it, from
//! `interp.zig`. A script is a list of commands (`Cmd`), each a list of
//! words (`Word`), and a word is a list of parts (`Part`): text, a
//! variable, or a command substitution. `Parser` reads the text of a
//! script into that form once; `Interp` caches it by the text and runs
//! it. `Level` is the record of `info frame` for each level that runs.
//! `interp.zig` names each public declaration of this file, so the
//! other files keep their `interp.X` names.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const bytescan = @import("bytescan");
const Allocator = std.mem.Allocator;
const value = @import("value.zig");
const interp = @import("interp.zig");
const infoframe = @import("infoframe.zig");
const expr = @import("expr.zig");
const vm = @import("vm.zig");
const Value = value.Value;
const Error = interp.Error;
const Interp = interp.Interp;
const Command = interp.Command;
const Proc = interp.Proc;
const Frame = interp.Frame;

pub const VarRef = struct {
    name: []const u8,
    /// The index of an array element, or null for a scalar.
    index: ?[]const Part = null,
    /// The slot of the name in the frame at the last read. A guess: the
    /// reader checks the name of the slot before it uses the slot.
    hint: u32 = 0,
};

pub const Part = union(enum) {
    lit: []const u8,
    variable: VarRef,
    script: *Script,
};

pub const Word = struct {
    expand: bool = false,
    /// The line of the script where the word starts.
    line: u32 = 0,
    kind: union(enum) {
        lit: Value,
        single: Part,
        multi: []const Part,
    },
};

/// A braced word of a command with a backslash-newline: its index and
/// its text in the script, with each backslash-newline.
pub const ContWord = struct { word: u32, source: []const u8 };

/// The compiled forms of the literal text of one word.
pub const Cache = struct {
    script: ?*Script = null,
    expr: ?*expr.Node = null,
};

pub const Cmd = struct {
    words: []Word,
    cache: []Cache,
    line: u32,
    has_expand: bool,
    /// True for a command of the top level of a file (`Interp.markFile`).
    direct: bool = false,
    /// The source text of the command, for the error trace.
    text: []const u8 = "",
    resolved: ?*Command = null,
    epoch: u32 = 0,
    /// The namespace of the lookup: the address of its name.
    ns: [*]const u8 = "",
    /// The direct form of the command, valid for the same epoch.
    fast: Fast = .none,
    /// The slot of the variable of a direct `set` or `incr`.
    hint: u32 = 0,
    /// The step of a direct `incr`.
    by: i64 = 1,
    /// The command of a name word that is not a literal, such as
    /// `$obj`. It is valid for the same epoch, the same namespace, and a
    /// name at the same address with the same length. The slice keeps
    /// the string alive, and a string does not change while it lives.
    dyn: ?*Command = null,
    dyn_name: []const u8 = "",
    dyn_epoch: u32 = 0,
    dyn_ns: [*]const u8 = "",
    /// The subcommand of a native ensemble at this site: the address of
    /// the command function that wrote it, or 0, and the value of its
    /// enum. See `cmds.subOf`.
    sub_fn: usize = 0,
    /// The braced words of the command that had a backslash-newline:
    /// their value has a space in its place, and `source` is their text
    /// in the script. `info frame` counts the lines of the backslash-
    /// newlines from it (`infoframe.contsBefore`).
    conts: []const ContWord = &.{},
    sub: u16 = 0,
};

/// The commands that run with no word stack. `evalCmd` selects the
/// form when it looks the name up, and reads the literal words directly.
pub const Fast = enum { none, set, incr, expr, if_then, if_else };

pub const Script = struct {
    cmds: []Cmd,
    /// The bytecode of a script that ran more than one time.
    code: ?*vm.Code = null,
    runs: u8 = 0,
    /// Where the script comes from, for the levels of `info frame`
    /// (`infoframe.zig`).
    origin: Origin = .plain,
    /// The word of `owner` that has the script.
    word: u16 = 0,
    /// The rule of `infoframe.inlined` for a slot, kept after the first
    /// level: 0 for none yet.
    inline_rule: u8 = 0,
    owner: ?*Cmd = null,
    /// The command whose `{*}` word has this script as a part: `scriptOf`
    /// sets it, as a command with two such scripts runs them in turn.
    /// It stays on the cached script, so it is valid only on the path of
    /// `scriptOf`.
    part_of: ?*Cmd = null,
    /// The text of the parse.
    text: []const u8 = "",

    pub const Origin = enum(u8) {
        /// The script of a value with no known place.
        plain,
        /// The script of the literal word `word` of `owner` (`Cmd.cache`).
        slot,
        /// A command substitution in the word `word` of `owner`.
        part,
        /// A command substitution in an expression.
        expr,
        /// The text of a file of `source` or of the `ztcl` program.
        file,
    };

    /// Names the literal word `k` of `c` as the place of the script.
    pub fn own(s: *Script, c: *Cmd, k: usize) void {
        if (s.owner != null) return;
        s.origin = .slot;
        s.owner = c;
        s.word = @intCast(@min(k, std.math.maxInt(u16)));
    }
};

/// One level of `info frame` (TIP 280): a proc body, or a script that a
/// command runs. The levels are a list from the newest, `Interp.levels`.
/// A proc frame has its level in `Frame.lv`. A script level is a local
/// of `Interp.evalScriptAs`. `infoframe.zig` reads the list.
pub const Level = struct {
    next: ?*Level = null,
    /// The command of the level below that started this level.
    site: ?*const Cmd = null,
    kind: Kind = .proc,
    /// The script of a script level.
    script: ?*Script = null,
    /// The proc of a proc level.
    proc: ?*Proc = null,
    /// The frame of the code of a script level.
    frame: ?*Frame = null,
    /// The path of a file level, or the data of the method of a method
    /// level (`oo.frameInfo`).
    file: []const u8 = "",
    method: ?*const anyopaque = null,
    /// The words of a list level.
    words: []const Value = &.{},
    /// The text of a script level that is a part of a literal word of
    /// `site` (`Interp.next_within`).
    within: []const u8 = "",

    pub const Kind = enum(u8) {
        proc,
        lambda,
        method,
        script,
        /// The words of a list that `eval` or `uplevel` runs.
        words,
    };
};

// ---- The parser ----

pub const Parser = struct {
    a: Allocator,
    src: []const u8,
    pos: usize = 0,
    line: u32 = 1,
    /// What is wrong, after error.TclError.
    message: []const u8 = "",
    /// Where the error is, after error.TclError, as the term of the Tcl
    /// parser: the open delimiter with no close, or the byte after a
    /// close delimiter that does not end the word.
    term: usize = 0,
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

    /// The count of the array indexes that the parse is in: `$a($b($c(`
    /// is 3 deep. The limit is `max_depth`, because `parseVar` and
    /// `parseParts` call each other one time for each level.
    index_depth: u32 = 0,

    pub const max_depth = 200;

    pub const PError = error{ OutOfMemory, TclError };

    fn fail(p: *Parser, msg: []const u8) PError {
        p.message = msg;
        return error.TclError;
    }

    fn isWordSpace(c: u8) bool {
        return c == ' ' or c == '\t' or c == '\r' or c == 11 or c == 12;
    }

    fn atBsNewline(p: *Parser) bool {
        return p.pos + 1 < p.src.len and p.src[p.pos] == '\\' and p.src[p.pos + 1] == '\n';
    }

    fn skipSpace(p: *Parser) void {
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
    pub fn parseScript(p: *Parser, bracket: bool) PError!*Script {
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
            var words: std.ArrayList(Word) = .empty;
            var conts: std.ArrayList(ContWord) = .empty;
            var has_expand = false;
            const text_start = p.pos;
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
                w.line = word_line;
                // A braced word ends with its braces, so the source of the
                // parser is the source of this word.
                if (p.cont_source) |src| if (w.kind == .lit and p.pos > 0 and p.src[p.pos - 1] == '}') {
                    try conts.append(p.a, .{ .word = @intCast(words.items.len), .source = src });
                };
                text_end = p.pos;
                has_expand = has_expand or w.expand;
                try words.append(p.a, w);
            }
            if (words.items.len == 0) continue;
            const cache = try p.a.alloc(Cache, words.items.len);
            @memset(cache, .{});
            try list.append(p.a, .{ .words = words.items, .cache = cache, .line = line, .has_expand = has_expand, .text = p.src[text_start..text_end], .conts = conts.items });
        }
        const s = try p.a.create(Script);
        s.* = .{ .cmds = list.items, .text = p.src };
        // A command substitution names its command and word.
        for (s.cmds) |*c| for (c.words, 0..) |w, k| switch (w.kind) {
            .lit => {},
            .single => |part| if (part == .script) ownPart(part.script, c, k),
            .multi => |parts| for (parts) |part| if (part == .script) ownPart(part.script, c, k),
        };
        return s;
    }

    fn ownPart(s: *Script, c: *Cmd, k: usize) void {
        if (s.origin == .expr) return;
        s.origin = .part;
        s.owner = c;
        s.word = @intCast(@min(k, std.math.maxInt(u16)));
    }

    fn wordEnd(p: *Parser, bracket: bool) bool {
        if (p.pos >= p.src.len) return true;
        const c = p.src[p.pos];
        return isWordSpace(c) or c == '\n' or c == ';' or (bracket and c == ']') or p.atBsNewline();
    }

    fn parseWord(p: *Parser, bracket: bool) PError!Word {
        var expand = false;
        // Rule 5: {*} in front of a word expands it as a list.
        if (std.mem.startsWith(u8, p.src[p.pos..], "{*}") and p.pos + 3 < p.src.len) {
            const c = p.src[p.pos + 3];
            if (!isWordSpace(c) and c != '\n' and c != ';') {
                expand = true;
                p.pos += 3;
            }
        }
        const c = p.src[p.pos];
        if (c == '{') {
            // Rule 6: braces quote with no substitution.
            const text = try p.parseBraced();
            if (!p.wordEnd(bracket)) {
                p.term = p.pos;
                return p.fail("extra characters after close-brace");
            }
            return .{ .expand = expand, .kind = .{ .lit = literal(text) } };
        }
        var parts: Parts = .{ .a = p.a };
        var quoted_start: usize = 0;
        var quoted_end: usize = 0;
        if (c == '"') {
            // Rule 4: double quotes group, with substitution.
            const quote = p.pos;
            p.pos += 1;
            try p.parseParts(&parts, .quote);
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
            try p.parseParts(&parts, if (bracket) .bare_bracket else .bare);
        }
        const list = try parts.finish();
        if (list.len == 0) return .{ .expand = expand, .kind = .{ .lit = Value.empty } };
        if (list.len == 1) {
            if (list[0] == .lit) {
                // A quoted word of `{*}` with no escape is the text of the
                // source, as a braced word is, so its parts keep their
                // place (`infoframe.zig`).
                var text = list[0].lit;
                if (expand and quoted_end > quoted_start and quoted_end - quoted_start == text.len) text = p.src[quoted_start..quoted_end];
                return .{ .expand = expand, .kind = .{ .lit = literal(text) } };
            }
            return .{ .expand = expand, .kind = .{ .single = list[0] } };
        }
        return .{ .expand = expand, .kind = .{ .multi = list } };
    }

    /// A literal word. A canonical decimal integer becomes an int value;
    /// its string form is the same text.
    fn literal(text: []const u8) Value {
        if (text.len == 0 or text.len > 18) return .{ .str = text };
        var digits = text;
        if (digits[0] == '-') digits = digits[1..];
        if (digits.len == 0 or (digits[0] == '0' and text.len > 1)) return .{ .str = text };
        for (digits) |d| if (d < '0' or d > '9') return .{ .str = text };
        return .{ .int = std.fmt.parseInt(i64, text, 10) catch return .{ .str = text } };
    }

    /// Reads a braced word. `pos` is at the open brace.
    pub fn parseBraced(p: *Parser) PError![]const u8 {
        return p.bracedOut(void, {});
    }

    /// `parseBraced` in the token mode of `parsePartsTokens`: the text
    /// between the braces (`braceText`), with a backslash token for each
    /// backslash-newline and the spaces and tabs after it.
    pub fn parseBracedTokens(p: *Parser, out: anytype) PError![]const u8 {
        return p.bracedOut(@TypeOf(out), out);
    }

    fn bracedOut(p: *Parser, comptime O: type, out: O) PError![]const u8 {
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

    pub const Mode = enum { bare, bare_bracket, quote, index, all };

    /// The bytes of `parseParts` with a rule of their own in `mode`: the
    /// substitutions, the line feed (the line count), and the end of the
    /// mode.
    fn partStop(comptime mode: Mode) bytescan.Set {
        const subst = bytescan.Set.of("\\$[\n");
        return switch (mode) {
            .bare => subst.with(bytescan.Set.of(" \t\r\x0b\x0c;")),
            .bare_bracket => subst.with(bytescan.Set.of(" \t\r\x0b\x0c;]")),
            .quote => subst.with(bytescan.Set.of("\"")),
            .index => subst.with(bytescan.Set.of(")")),
            .all => subst,
        };
    }

    /// Reads text with substitutions (rules 7, 8, and 9) until the end
    /// for the mode. `all` reads to the end of the text (`subst`).
    pub fn parseParts(p: *Parser, parts: *Parts, mode: Mode) PError!void {
        return p.partsOut(parts, mode, void, {});
    }

    /// `parseParts` that also gives each part to `out` as a byte range
    /// of the source: the token mode of the C API (`cext/parse.zig`),
    /// which makes the `Tcl_Token` array of Tcl from it. `out` has the
    /// functions `text`, `backslash`, `command`, `varStart`, `varName`,
    /// `indexEnd`, `varEnd`, and `varNone`. With `void`, the calls are not in the
    /// code, so the interpreter pays nothing for the mode.
    pub fn parsePartsTokens(p: *Parser, parts: *Parts, mode: Mode, out: anytype) PError!void {
        return p.partsOut(parts, mode, @TypeOf(out), out);
    }

    fn partsOut(p: *Parser, parts: *Parts, mode: Mode, comptime O: type, out: O) PError!void {
        const tokens = O != void;
        while (p.pos < p.src.len) {
            // A run of plain text goes in with one copy.
            const run_end = switch (mode) {
                inline else => |m| bytescan.find(comptime partStop(m), p.src, p.pos),
            };
            if (run_end > p.pos) {
                if (tokens) out.text(p.pos, run_end);
                try parts.buf.appendSlice(p.a, p.src[p.pos..run_end]);
                p.pos = run_end;
                continue;
            }
            const c = p.src[p.pos];
            switch (mode) {
                .bare => if (isWordSpace(c) or c == '\n' or c == ';') return,
                .bare_bracket => if (isWordSpace(c) or c == '\n' or c == ';' or c == ']') return,
                .quote => if (c == '"') return,
                .index => if (c == ')') return,
                .all => {},
            }
            if (c == '\\') {
                if (mode != .quote and mode != .all and mode != .index and p.atBsNewline()) return;
                if (p.pos + 1 < p.src.len and p.src[p.pos + 1] == '\n') p.line += 1;
                const from = p.pos;
                p.pos = try value.backslashHalves(p.a, p.src, p.pos, &parts.buf, p.join_halves);
                if (tokens) out.backslash(from, p.pos);
            } else if (c == '$') {
                if (try p.varOut(O, out)) |v| {
                    try parts.add(.{ .variable = v });
                } else {
                    try parts.buf.append(p.a, '$');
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
                try parts.buf.append(p.a, c);
                p.pos += 1;
            }
        }
    }

    /// Reads a variable substitution. `pos` is at the `$`. Returns null
    /// when no name follows, so the `$` is a plain character.
    pub fn parseVar(p: *Parser) PError!?VarRef {
        return p.varOut(void, {});
    }

    /// `parseVar` in the token mode of `parsePartsTokens`.
    pub fn parseVarTokens(p: *Parser, out: anytype) PError!?VarRef {
        return p.varOut(@TypeOf(out), out);
    }

    fn varOut(p: *Parser, comptime O: type, out: O) PError!?VarRef {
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
            var parts: Parts = .{ .a = p.a };
            try p.partsOut(&parts, .index, O, out);
            if (tokens) out.indexEnd(t, p.pos);
            if (p.pos >= p.src.len) {
                p.term = i;
                return p.fail("missing )");
            }
            p.pos += 1;
            if (tokens) out.varEnd(t, p.pos);
            return .{ .name = p.src[start..i], .index = try parts.finish() };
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

/// Collects the parts of a word. Literal bytes join into one part.
pub const Parts = struct {
    a: Allocator,
    buf: std.ArrayList(u8) = .empty,
    list: std.ArrayList(Part) = .empty,

    fn flush(s: *Parts) !void {
        if (s.buf.items.len > 0) {
            try s.list.append(s.a, .{ .lit = s.buf.items });
            s.buf = .empty;
        }
    }

    pub fn add(s: *Parts, part: Part) !void {
        try s.flush();
        try s.list.append(s.a, part);
    }

    pub fn finish(s: *Parts) ![]const Part {
        try s.flush();
        return s.list.items;
    }
};
