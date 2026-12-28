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
const Allocator = std.mem.Allocator;
const value = @import("value.zig");
const scan = @import("scan.zig");
const interp = @import("interp/interp.zig");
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
    /// The parts of the index of an array element, or null for a scalar.
    /// `index` reads them. The address and the length are two fields, and
    /// `index_len` has 32 bits, so that no byte of the record is unused: an
    /// unused byte keeps what stood in the block before, the mark reads the
    /// record word by word, and half of an old address with zeros is an
    /// address too. It kept a dead list now and then (ztcl#2695).
    index_ptr: ?[*]const Part = null,
    index_len: u32 = 0,
    /// The slot of the name in the frame at the last read. A guess: the
    /// reader checks the name of the slot before it uses the slot.
    hint: u32 = 0,

    comptime {
        var used: usize = 0;
        for (@typeInfo(VarRef).@"struct".field_types) |F| used += @sizeOf(F);
        std.debug.assert(@sizeOf(VarRef) == used);
    }

    /// The element of the array `name` at the index of `parts`.
    pub fn elem(name: []const u8, parts: []const Part) VarRef {
        return .{ .name = name, .index_ptr = parts.ptr, .index_len = @intCast(parts.len) };
    }

    /// The parts of the index, or null for a scalar.
    pub inline fn index(r: *const VarRef) ?[]const Part {
        return if (r.index_ptr) |p| p[0..r.index_len] else null;
    }
};

/// A copy of `v` on `a`, for `Part.variable`.
pub fn boxVar(a: std.mem.Allocator, v: VarRef) !*VarRef {
    const p = try a.create(VarRef);
    p.* = v;
    return p;
}

pub const Part = union(enum) {
    lit: []const u8,
    /// Boxed, so that a part takes 24 bytes.
    variable: *VarRef,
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

pub const ContWord = scan.ContWord;

/// The compiled form of the literal text of one word: a script, an
/// expression, or the items of a literal word with `{*}` (ztcl#2222).
/// One word of 8 bytes: the address, with the kind in its low two bits.
/// A word holds one form, and a form of another kind takes its place.
/// Three fields of 32 bytes for each word of each command were 9% of
/// the live bytes of a compiled script (#2534). An address with a low
/// bit set is still inside its block, so the collector keeps the block.
pub const Cache = struct {
    bits: usize = 0,

    const kind_mask: usize = 3;
    const as_script: usize = 1;
    const as_expr: usize = 2;
    const as_items: usize = 3;

    fn get(c: Cache, comptime T: type, kind: usize) ?*T {
        if (c.bits & kind_mask != kind) return null;
        return @ptrFromInt(c.bits & ~kind_mask);
    }

    pub fn getScript(c: Cache) ?*Script {
        return c.get(Script, as_script);
    }

    pub fn setScript(c: *Cache, s: *Script) void {
        c.bits = @intFromPtr(s) | as_script;
    }

    pub fn getExpr(c: Cache) ?*expr.Node {
        return c.get(expr.Node, as_expr);
    }

    pub fn setExpr(c: *Cache, n: *expr.Node) void {
        c.bits = @intFromPtr(n) | as_expr;
    }

    pub fn getItems(c: Cache) ?[]const Value {
        const p = c.get([]const Value, as_items) orelse return null;
        return p.*;
    }

    /// Keeps `list` in a block of `a`.
    pub fn setItems(c: *Cache, a: Allocator, list: []const Value) Allocator.Error!void {
        const p = try a.create([]const Value);
        p.* = list;
        c.bits = @intFromPtr(p) | as_items;
    }
};

pub const Cmd = struct {
    words: []Word,
    /// The parse cache of each word: `words.len` entries.
    cache: [*]Cache,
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
    by: i32 = 1,
    /// The command of a name word that is not a literal (`DynSite`),
    /// made at the first lookup of such a name.
    dyn: ?*DynSite = null,
    /// The subcommand of a native ensemble at this site: the address of
    /// the command function that wrote it, or 0, and the value of its
    /// enum. See `cmds.subOf`.
    sub_fn: usize = 0,
    /// The braced words of the command that had a backslash-newline:
    /// their value has a space in its place, and `source` is their text
    /// in the script. `info frame` counts the lines of the backslash-
    /// newlines from it (`infoframe.contsBefore`).
    conts_ptr: [*]const ContWord = &.{},
    conts_len: u16 = 0,
    sub: u16 = 0,

    pub fn conts(c: *const Cmd) []const ContWord {
        return c.conts_ptr[0..c.conts_len];
    }

    pub fn caches(c: *const Cmd) []Cache {
        return c.cache[0..c.words.len];
    }

    /// The command of the dynamic name `name` for `epoch`, or null. The
    /// caller checks the namespace (`DynSite.ns`).
    pub fn dynOf(c: *const Cmd, name: []const u8, epoch: u32) ?*DynSite {
        const d = c.dyn orelse return null;
        if (d.cmd == null or d.epoch != epoch or d.name != name.ptr or d.len != name.len) return null;
        return d;
    }

    /// Keeps `cmd` for the dynamic name `name`. A name of 4 GiB or more
    /// keeps no cache.
    pub fn setDyn(c: *Cmd, a: std.mem.Allocator, cmd: *Command, name: []const u8, epoch: u32, ns: [*]const u8) !void {
        const len = std.math.cast(u32, name.len) orelse return;
        const d = c.dyn orelse blk: {
            const d = try a.create(DynSite);
            c.dyn = d;
            break :blk d;
        };
        d.* = .{ .cmd = cmd, .name = name.ptr, .len = len, .epoch = epoch, .ns = ns };
    }
};

/// The command of a name word that is not a literal, such as `$obj`. It
/// is valid for the same epoch, the same namespace, and a name at the
/// same address with the same length. The address keeps the string
/// alive, and a string does not change while it lives.
pub const DynSite = struct {
    cmd: ?*Command = null,
    name: [*]const u8 = "",
    len: u32 = 0,
    epoch: u32 = 0,
    ns: [*]const u8 = "",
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
    /// A script of `interp eval` from a literal word of a file in the
    /// parent: the file and the line of its first line, for `info frame`
    /// in the child, as Tcl gives the place of the word to the child.
    place_line: u32 = 0,
    place_file: []const u8 = "",
    /// The source and the value of the braced word of the place, for
    /// the lines of its backslash-newlines.
    place_cont_src: []const u8 = "",
    place_cont_val: []const u8 = "",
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

/// The builder of `scan.Parser` for the interpreter: the compiled form
/// of a script.
const Build = struct {
    pub const Part = parse.Part;
    pub const VarRef = parse.VarRef;
    pub const Word = parse.Word;
    pub const Cmd = parse.Cmd;
    pub const Script = parse.Script;

    /// A literal word. A canonical decimal integer becomes an int value;
    /// its string form is the same text.
    pub fn literal(text: []const u8) Value {
        if (text.len == 0 or text.len > 18) return .{ .str = text };
        var digits = text;
        if (digits[0] == '-') digits = digits[1..];
        if (digits.len == 0 or (digits[0] == '0' and text.len > 1)) return .{ .str = text };
        for (digits) |d| if (d < '0' or d > '9') return .{ .str = text };
        return .{ .int = std.fmt.parseInt(i64, text, 10) catch return .{ .str = text } };
    }

    pub fn litWord(expand: bool, text: []const u8) parse.Word {
        return .{ .expand = expand, .kind = .{ .lit = literal(text) } };
    }

    pub fn emptyWord(expand: bool) parse.Word {
        return .{ .expand = expand, .kind = .{ .lit = Value.empty } };
    }

    pub fn partWord(expand: bool, part: parse.Part) parse.Word {
        return .{ .expand = expand, .kind = .{ .single = part } };
    }

    pub fn multiWord(expand: bool, list: []const parse.Part) parse.Word {
        return .{ .expand = expand, .kind = .{ .multi = list } };
    }

    pub fn setLine(w: *parse.Word, line: u32) void {
        w.line = line;
    }

    pub fn isLit(w: parse.Word) bool {
        return w.kind == .lit;
    }

    pub fn expandOf(w: parse.Word) bool {
        return w.expand;
    }

    pub fn cmd(a: Allocator, words: []parse.Word, line: u32, has_expand: bool, text: []const u8, conts: []const ContWord) !parse.Cmd {
        if (conts.len > std.math.maxInt(u16)) return error.OutOfMemory;
        const cache = try a.alloc(Cache, words.len);
        @memset(cache, .{});
        return .{ .words = words, .cache = cache.ptr, .line = line, .has_expand = has_expand, .text = text, .conts_ptr = conts.ptr, .conts_len = @intCast(conts.len) };
    }

    pub fn script(a: Allocator, cmds: []parse.Cmd, src: []const u8) !*parse.Script {
        const s = try a.create(parse.Script);
        s.* = .{ .cmds = cmds, .text = src };
        // A command substitution names its command and word.
        for (s.cmds) |*c| for (c.words, 0..) |w, k| switch (w.kind) {
            .lit => {},
            .single => |part| if (part == .script) ownPart(part.script, c, k),
            .multi => |parts| for (parts) |part| if (part == .script) ownPart(part.script, c, k),
        };
        return s;
    }

    fn ownPart(s: *parse.Script, c: *parse.Cmd, k: usize) void {
        if (s.origin == .expr) return;
        s.origin = .part;
        s.owner = c;
        s.word = @intCast(@min(k, std.math.maxInt(u16)));
    }
};

const parse = @This();

pub const Parser = scan.Parser(Build);

/// Collects the parts of a word. Literal bytes join into one part.
pub const Parts = scan.PartsOf(Part);

test "a backslash-newline after {*} makes the word *, as in Tcl" {
    var it: interp.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try std.testing.expectEqualStrings("* a", try it.str(try it.eval("list {*}\\\n a")));
    try std.testing.expectEqualStrings("*", try it.str(try it.eval("list {*}\\\n")));
    try std.testing.expectEqualStrings("a b", try it.str(try it.eval("list {*}{a b}")));
}
