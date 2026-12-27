//! Small core commands: `array`, `case`, `tcl::prefix`, and the word
//! boundary procs of the Tcl library.
//!
//! `array startsearch` keeps a position in the insert order of the
//! array. A search ends when the count of elements changes.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("interp/interp.zig");
const value = @import("value.zig");
const cmds = @import("cmds.zig");
const regex = @import("regex.zig");
const trace = @import("trace.zig");
const Value = value.Value;
const Interp = interp.Interp;
const Cmd = interp.Cmd;
const Error = interp.Error;

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

pub fn register(it: *Interp) std.mem.Allocator.Error!void {
    try it.register("array", cmdArray);
    try it.register("case", cmdCase);
    try it.register("tcl::prefix", cmdPrefix);
    _ = try it.internNs("tcl");
    // The namespaces of a new interpreter of Tcl 8.6. A script can set a
    // variable in one with no `namespace eval` first.
    for ([_][]const u8{ "oo", "zlib", "tcl::array", "tcl::binary", "tcl::chan", "tcl::clock", "tcl::dict", "tcl::encoding", "tcl::file", "tcl::info", "tcl::namespace", "tcl::prefix", "tcl::string", "tcl::unsupported", "tcl::zlib" }) |name| _ = try it.internNs(name);
    try it.register("tcl::unsupported::representation", cmdRepresentation);
    try it.register("tcl_wordBreakAfter", wordCmd(.after, "tcl_wordBreakAfter"));
    try it.register("tcl_wordBreakBefore", wordCmd(.before, "tcl_wordBreakBefore"));
    try it.register("tcl_endOfWord", wordCmd(.end, "tcl_endOfWord"));
    try it.register("tcl_startOfNextWord", wordCmd(.next, "tcl_startOfNextWord"));
    try it.register("tcl_startOfPreviousWord", wordCmd(.prev, "tcl_startOfPreviousWord"));
    // The same commands for `auto_load` (library.tcl), after a script
    // renames one away.
    try it.register("tcl::word::tcl_wordBreakAfter", wordCmd(.after, "tcl_wordBreakAfter"));
    try it.register("tcl::word::tcl_wordBreakBefore", wordCmd(.before, "tcl_wordBreakBefore"));
    try it.register("tcl::word::tcl_endOfWord", wordCmd(.end, "tcl_endOfWord"));
    try it.register("tcl::word::tcl_startOfNextWord", wordCmd(.next, "tcl_startOfNextWord"));
    try it.register("tcl::word::tcl_startOfPreviousWord", wordCmd(.prev, "tcl_startOfPreviousWord"));
}

// ---- Word boundaries ----

const WordOp = enum { after, before, end, next, prev };

fn isWord(cp: u21) bool {
    if (cp < 128) return std.ascii.isAlphanumeric(@intCast(cp)) or cp == '_';
    return true;
}

fn decode(it: *Interp, s: []const u8) Error![]const u21 {
    var out: std.ArrayList(u21) = .empty;
    var i: usize = 0;
    while (i < s.len) {
        const n = std.unicode.utf8ByteSequenceLength(s[i]) catch 1;
        if (i + n <= s.len) {
            if (std.unicode.utf8Decode(s[i .. i + n])) |cp| {
                try out.append(it.alloc(), cp);
                i += n;
                continue;
            } else |_| {}
        }
        try out.append(it.alloc(), s[i]);
        i += 1;
    }
    return out.items;
}

/// For each character of `t`: whether it is a word character and
/// whether it is a non-word character. As in Tcl, the regexps of the
/// global variables `tcl_wordchars` and `tcl_nonwordchars` say so when
/// a script sets them, and `\w` and `\W` are the default.
const Classes = struct {
    word: []const bool,
    non: []const bool,
    /// Each character is in one class: the searches can be linear.
    split: bool = true,
};

fn classify(it: *Interp, t: []const u21) Error!Classes {
    const a = it.alloc();
    const word = try a.alloc(bool, t.len);
    const non = try a.alloc(bool, t.len);
    for (t, 0..) |cp, k| {
        word[k] = isWord(cp);
        non[k] = !word[k];
    }
    if (comptime !@import("features.zig").on("regexp")) return .{ .word = word, .non = non };
    const wpat = if (it.getVar("::tcl_wordchars")) |v| try it.str(v) else |_| null;
    const npat = if (it.getVar("::tcl_nonwordchars")) |v| try it.str(v) else |_| null;
    if (wpat == null and npat == null) return .{ .word = word, .non = non };
    const wre = try std.fmt.allocPrint(a, "^(?:{s})$", .{wpat orelse "\\w"});
    const nre = try std.fmt.allocPrint(a, "^(?:{s})$", .{npat orelse "\\W"});
    var buf: [4]u8 = undefined;
    for (t, 0..) |cp, k| {
        const n = std.unicode.utf8Encode(cp, &buf) catch blk: {
            buf[0] = @truncate(cp);
            break :blk 1;
        };
        word[k] = try regex.matches(it, wre, buf[0..n], false);
        non[k] = try regex.matches(it, nre, buf[0..n], false);
    }
    const split = for (word, non) |w, x| {
        if (w == x) break false;
    } else true;
    return .{ .word = word, .non = non, .split = split };
}

/// A match at `p` of a greedy regexp `A*B+C`, with A, B, and C one
/// class each: the index of the C character, or null. A and then B are
/// as long as they can be.
fn greedy(c: Classes, p: i64, a: *const fn (Classes, i64) bool, b: *const fn (Classes, i64) bool, cc: *const fn (Classes, i64) bool) ?i64 {
    const n: i64 = @intCast(c.word.len);
    var la: i64 = 0;
    while (p + la < n and a(c, p + la)) la += 1;
    while (la >= 0) : (la -= 1) {
        const b0 = p + la;
        var lb: i64 = 0;
        while (b0 + lb < n and b(c, b0 + lb)) lb += 1;
        while (lb >= 1) : (lb -= 1) {
            if (b0 + lb < n and cc(c, b0 + lb)) return b0 + lb;
        }
    }
    return null;
}

fn wordOp(op: WordOp, c: Classes, start_in: i64) i64 {
    const n: i64 = @intCast(c.word.len);
    const W = struct {
        fn word(x: Classes, i: i64) bool {
            return x.word[@intCast(i)];
        }
        fn non(x: Classes, i: i64) bool {
            return x.non[@intCast(i)];
        }
        // A word character next to a non-word character, in either order.
        fn brk(x: Classes, i: i64, k: i64) bool {
            return (word(x, i) and non(x, k)) or (non(x, i) and word(x, k));
        }
    };
    switch (op) {
        .after => {
            // The start stays inside the text, so `i + 1` has no overflow
            // for a start at the largest integer.
            var i = std.math.clamp(start_in, 0, n);
            while (i + 1 < n) : (i += 1) {
                if (W.brk(c, i, i + 1)) return i + 1;
            }
            return -1;
        },
        .before => {
            var i = @min(start_in, n - 1);
            while (i >= 1) : (i -= 1) {
                if (W.brk(c, i - 1, i)) return i;
            }
            return -1;
        },
        // Tcl reads each of these as a regexp over the two classes: the
        // first place at or after the start, and from there the longest
        // run, as a greedy regexp gives. The classes can share a
        // character, as with `\S` and `\W`.
        .end => {
            // Non-word characters, word characters, and a non-word
            // character: the index of that last character.
            if (c.split) {
                var i = @max(start_in, 0) +| 1;
                while (i < n) : (i += 1) {
                    if (W.word(c, i - 1) and W.non(c, i)) return i;
                }
                return -1;
            }
            var p = @max(start_in, 0);
            while (p < n) : (p += 1) {
                if (greedy(c, p, &W.non, &W.word, &W.non)) |q| return q;
            }
            return -1;
        },
        .next => {
            // Word characters, non-word characters, and a word
            // character: the index of that last character.
            if (c.split) {
                var i = @max(start_in, 0) +| 1;
                while (i < n) : (i += 1) {
                    if (W.non(c, i - 1) and W.word(c, i)) return i;
                }
                return -1;
            }
            var p = @max(start_in, 0);
            while (p < n) : (p += 1) {
                if (greedy(c, p, &W.word, &W.non, &W.word)) |q| return q;
            }
            return -1;
        },
        .prev => {
            // The text below the start, and below the last character, so
            // a word of one character at the end is not found. From the
            // first place p that can match: non-word characters, then a
            // run of word characters, the result, then non-word
            // characters to the end of that text. The non-word part is
            // as long as it can be, as in a greedy regexp. A start at the
            // smallest integer stays below 0.
            const top: i64 = @max(@min(start_in, n - 1), 0);
            // f: the start of the run of non-word characters that ends at
            // `top`.
            var f: i64 = top;
            while (f > 0 and W.non(c, f - 1)) f -= 1;
            if (c.split) {
                // Back over the non-word characters, then to the start of
                // the word characters before them.
                var i = f - 1;
                if (i < 0 or !W.word(c, i)) return -1;
                while (i > 0 and W.word(c, i - 1)) i -= 1;
                return i;
            }
            var p: i64 = 0;
            while (p < top) : (p += 1) {
                var a: i64 = 0;
                while (p + a < top and W.non(c, p + a)) a += 1;
                while (a >= 0) : (a -= 1) {
                    const w0 = p + a;
                    var r = w0;
                    while (r < top and W.word(c, r)) r += 1;
                    // The word run is from w0 to an end in w0+1 ... r, and
                    // that end must be at f or later.
                    if (r > w0 and r >= @max(f, w0 + 1)) return w0;
                }
            }
            return -1;
        },
    }
}

fn wordCmd(comptime op: WordOp, comptime name: []const u8) interp.NativeFn {
    return struct {
        fn call(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
            return wordRun(it, argv, op, name ++ " str start");
        }
    }.call;
}

/// The body of each command of `wordCmd`, one copy for all of them.
noinline fn wordRun(it: *Interp, argv: []const Value, op: WordOp, usage_text: []const u8) Error!Value {
    if (argv.len != 3) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"{s}\"", .{usage_text});
    const t = try decode(it, try it.str(argv[1]));
    // The Tcl procs of Tcl 9.1 compare `$start < 0`, which is true for
    // the empty string: the start is then 0.
    const arg = try it.str(argv[2]);
    const start = if (arg.len == 0 and it.tcl9()) 0 else try cmds.index(it, argv[2], t.len);
    return .{ .int = wordOp(op, try classify(it, t), start) };
}

// ---- tcl::unsupported::representation ----

/// `tcl::unsupported::representation value` (#2437): the kind of a value,
/// in the words of Tcl: "value is a KIND with a refcount of N, object
/// pointer at P, internal representation I, string representation S".
/// A value of ztcl has no refcount and no fixed address, and a script
/// must give the same output on each run, so the refcount is 1, and the
/// pointers are 0x0. A string form of more than 16 bytes shows its first
/// 13 bytes, cut at a character, and "...", as tclsh 9.1 shows it.
fn cmdRepresentation(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2) return it.wrongArgs("tcl::unsupported::representation value");
    const a = it.alloc();
    const v = argv[1];
    var out: std.ArrayList(u8) = .empty;
    const kind: []const u8 = switch (v) {
        .str => "pure string",
        .int => "int",
        .double => "double",
        .list => "list",
        .bytes => "bytearray",
        .tensor => "tensor",
        .series => "arithseries",
        .big => "bignum",
    };
    try out.print(a, "value is a {s} with a refcount of 1, object pointer at 0x0", .{kind});
    switch (v) {
        .str => {},
        .int => |i| try out.print(a, ", internal representation 0x{x}:0x0", .{@as(u64, @bitCast(i))}),
        .double => |d| if (it.tcl9())
            try out.print(a, ", internal representation {d}", .{d})
        else
            try out.print(a, ", internal representation 0x{x}:(nil)", .{@as(u64, @bitCast(d))}),
        else => try out.appendSlice(a, ", internal representation 0x0:0x0"),
    }
    // The string form that the value keeps: a string, or the cached
    // string of a list. The other kinds make theirs only on demand.
    const text: ?[]const u8 = switch (v) {
        .str => |s| s,
        .list => |l| if (l.obj.str_for == l.len and l.obj.own_stamp == 0) l.obj.str else null,
        else => null,
    };
    if (text) |s| {
        try out.appendSlice(a, ", string representation \"");
        if (s.len > 16) {
            var n: usize = 13;
            while (n > 0 and (s[n] & 0xC0) == 0x80) n -= 1;
            try out.appendSlice(a, s[0..n]);
            try out.appendSlice(a, "...");
        } else try out.appendSlice(a, s);
        try out.append(a, '"');
    } else try out.appendSlice(a, ", no string representation");
    return .{ .str = out.items };
}

// ---- case ----

fn cmdCase(it: *Interp, argv: []const Value, cmd: ?*Cmd) Error!Value {
    if (argv.len < 3) return it.wrongArgs("case string ?in? ?pattern body ...? ?default body?");
    const s = try it.str(argv[1]);
    var first: usize = 2;
    if (eql(try it.str(argv[2]), "in")) first = 3;
    var arms = argv[first..];
    var from_list = false;
    if (arms.len == 1) {
        arms = try it.list(arms[0]);
        from_list = true;
    }
    // As in Tcl, a match runs its body before a last pattern with no
    // body is an error.
    const odd = arms.len % 2 != 0;
    if (odd) arms = arms[0 .. arms.len - 1];
    var chosen: ?usize = null;
    var i: usize = 0;
    outer: while (i < arms.len) : (i += 2) {
        const pat = try it.str(arms[i]);
        if (eql(pat, "default")) {
            chosen = chosen orelse i;
            continue;
        }
        // A word of less than two items is one pattern as it is, as in
        // Tcl: an empty word matches the empty string, and {{}} does not.
        const items = try it.list(arms[i]);
        const one = [_]Value{arms[i]};
        for (if (items.len < 2) &one else items) |p| {
            if (cmds.globMatch(try it.str(p), s, false)) {
                chosen = i;
                break :outer;
            }
        }
    }
    if (odd and (chosen == null or eql(try it.str(arms[chosen.?]), "default"))) return it.fail("extra case pattern with no body", .{});
    const k = chosen orelse return Value.empty;
    const script = if (from_list) try it.scriptOfValue(arms[k + 1], null) else try it.scriptOf(argv, first + k + 1, cmd);
    return it.evalScript(script) catch |e| {
        if (e == error.TclError and it.err.active) {
            try it.err.info.print(it.alloc(), "\n    (\"{s}\" arm line {d})", .{ try it.str(arms[k]), it.err.line });
        }
        return e;
    };
}

// ---- tcl::prefix ----

/// Writes "a, b, or c".
fn joinChoices(it: *Interp, out: *std.ArrayList(u8), items: []const Value) Error!void {
    const a = it.alloc();
    for (items, 0..) |v, i| {
        if (i > 0) try out.appendSlice(a, if (items.len == 2) " " else ", ");
        if (i > 0 and i == items.len - 1) try out.appendSlice(a, "or ");
        try out.appendSlice(a, try it.str(v));
    }
}

fn prefixMatch(it: *Interp, args: []const Value) Error!Value {
    const a = it.alloc();
    if (args.len < 2) return it.wrongArgs("tcl::prefix match ?options? table string");
    var exact = false;
    var what: []const u8 = "option";
    var err_opts: ?[]const Value = null;
    var i: usize = 0;
    while (i + 2 < args.len) : (i += 1) {
        const o = try it.str(args[i]);
        if (eql(o, "-exact")) {
            exact = true;
        } else if (eql(o, "-message")) {
            i += 1;
            if (i + 2 >= args.len) return it.fail("missing value for -message", .{});
            what = try it.str(args[i]);
        } else if (eql(o, "-error")) {
            i += 1;
            if (i + 2 >= args.len) return it.fail("missing value for -error", .{});
            const l = try listOrError(it, args[i]);
            if (l.len % 2 != 0) return it.fail("error options must have an even number of elements", .{});
            err_opts = l;
        } else return it.failCode("TCL LOOKUP INDEX option", "bad option \"{s}\": must be -error, -exact, or -message", .{o});
    }
    const table = try listOrError(it, args[args.len - 2]);
    const word = try it.str(args[args.len - 1]);
    var found: ?Value = null;
    var count: usize = 0;
    for (table) |v| {
        const t = try it.str(v);
        if (eql(t, word)) return v;
        if (!exact and word.len > 0 and std.mem.startsWith(u8, t, word)) {
            found = v;
            count += 1;
        }
    }
    if (count == 1) return found.?;
    var msg: std.ArrayList(u8) = .empty;
    if (table.len == 0) {
        try msg.print(a, "bad {s} \"{s}\": no valid options", .{ what, word });
    } else {
        try msg.print(a, "{s} {s} \"{s}\": must be ", .{ if (count > 1) "ambiguous" else "bad", what, word });
        try joinChoices(it, &msg, table);
    }
    const code = try value.newList(a, &.{ .{ .str = "TCL" }, .{ .str = "LOOKUP" }, .{ .str = "INDEX" }, .{ .str = what }, .{ .str = word } });
    if (err_opts) |opts| {
        if (opts.len == 0) return Value.empty;
        var words: std.ArrayList(Value) = .empty;
        try words.appendSlice(a, &.{ .{ .str = "::return" }, .{ .str = "-code" }, .{ .str = "error" }, .{ .str = "-errorcode" }, code });
        try words.appendSlice(a, opts);
        try words.append(a, .{ .str = msg.items });
        return it.callWords(words.items);
    }
    it.result = .{ .str = msg.items };
    it.err.code = code;
    return error.TclError;
}

/// The elements of a list. The error text names the bad character.
fn listOrError(it: *Interp, v: Value) Error![]const Value {
    return it.list(v);
}

fn cmdPrefix(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("tcl::prefix subcommand ?arg ...?");
    const sub = try it.str(argv[1]);
    const args = argv[2..];
    if (sub.len > 0 and std.mem.startsWith(u8, "match", sub)) return prefixMatch(it, args);
    const is_all = sub.len > 0 and std.mem.startsWith(u8, "all", sub);
    const is_longest = sub.len > 0 and std.mem.startsWith(u8, "longest", sub);
    if (!is_all and !is_longest) return it.fail("unknown or ambiguous subcommand \"{s}\": must be all, longest, or match", .{sub});
    if (args.len != 2) {
        if (is_all) return it.wrongArgs("tcl::prefix all table string");
        return it.wrongArgs("tcl::prefix longest table string");
    }
    const table = try listOrError(it, args[0]);
    const word = try it.str(args[1]);
    var out: std.ArrayList(Value) = .empty;
    for (table) |v| if (std.mem.startsWith(u8, try it.str(v), word)) try out.append(it.alloc(), v);
    if (is_all) return value.wrapList(it.alloc(), out.items);
    if (out.items.len == 0) return Value.empty;
    var common = try it.str(out.items[0]);
    for (out.items[1..]) |v| {
        const t = try it.str(v);
        var n: usize = 0;
        while (n < common.len and n < t.len and common[n] == t[n]) n += 1;
        // The common part ends at a character boundary.
        while (n > 0 and n < common.len and common[n] & 0xC0 == 0x80) n -= 1;
        common = common[0..n];
    }
    return .{ .str = common };
}

// ---- array ----

pub const Search = struct {
    map: *interp.ArrayMap,
    num: u32,
    id: []const u8,
    pos: usize = 0,
    count: usize,
};

fn notArray(it: *Interp, name: []const u8) Error {
    return it.failCode(try std.fmt.allocPrint(it.alloc(), "TCL LOOKUP ARRAY {s}", .{name}), "\"{s}\" isn't an array", .{name});
}

fn findSearch(it: *Interp, m: *interp.ArrayMap, name: []const u8, id: []const u8) Error!usize {
    // The form of an id is s-<number>-<array name>.
    const good = blk: {
        if (!std.mem.startsWith(u8, id, "s-")) break :blk false;
        const dash = std.mem.indexOfScalarPos(u8, id, 2, '-') orelse break :blk false;
        _ = std.fmt.parseInt(u32, id[2..dash], 10) catch break :blk false;
        // The code carries the id, as in tclsh: TCL LOOKUP ARRAYSEARCH ID.
        if (!eql(id[dash + 1 ..], name)) return it.failWord("TCL LOOKUP ARRAYSEARCH", id, "search identifier \"{s}\" isn't for variable \"{s}\"", .{ id, name });
        break :blk true;
    };
    if (!good) return it.failWord("TCL LOOKUP ARRAYSEARCH", id, "illegal search identifier \"{s}\"", .{id});
    for (it.searches.items, 0..) |s, i| {
        if (s.map == m and eql(s.id, id) and s.count == m.count()) return i;
    }
    return it.failWord("TCL LOOKUP ARRAYSEARCH", id, "couldn't find search \"{s}\"", .{id});
}

/// array for {keyVar valueVar} arrayName body (Tcl 9.1): runs the body
/// once for each element of a copy of the array, in the order of the
/// array.
fn arrayFor(it: *Interp, argv: []const Value, cmd: ?*Cmd) Error!Value {
    it.dropElem();
    if (argv.len != 5) return it.wrongArgs("array for {{key value}} arrayName script");
    const names = try it.list(argv[2]);
    if (names.len != 2) return it.fail("must have two variable names", .{});
    const name = try it.str(argv[3]);
    const cell = try it.findVar(it.frame, name, false);
    if (cell != null and cell.?.v == .traced and cell.?.v.traced.inner != .val) try trace.arrayOp(it, cell.?, name);
    var map: ?*interp.ArrayMap = if (cell != null and cell.?.v == .arr) cell.?.v.arr else null;
    if (cell != null and cell.?.v == .traced and cell.?.v.traced.inner == .arr) map = cell.?.v.traced.inner.arr;
    const m = map orelse return it.failCode(try std.fmt.allocPrint(it.alloc(), "TCL LOOKUP ARRAY {s}", .{name}), "\"{s}\" isn't an array", .{name});
    try cmds.chargeEntries(it, m.count());
    const keys = try it.alloc().dupe([]const u8, m.keys());
    const count0 = m.count();
    const body = try it.scriptOf(argv, 4, cmd);
    const kname = try it.str(names[0]);
    const vname = try it.str(names[1]);
    for (keys) |k| {
        try cmds.step(it);
        // ArrayObjNext (tclVar.c): a new or a deleted element ends the
        // search with an error; a changed value is read as it is now.
        {
            const now = try it.findVar(it.frame, name, false);
            var cur: ?*interp.ArrayMap = null;
            if (now) |c| switch (c.v) {
                .arr => |mm| cur = mm,
                .traced => |t| if (t.inner == .arr) {
                    cur = t.inner.arr;
                },
                else => {},
            };
            if (cur == null or cur.? != m or m.count() != count0 or m.get(k) == null)
                return it.failCode("TCL READ array for", "array changed during iteration", .{});
        }
        const full = try std.fmt.allocPrint(it.alloc(), "{s}({s})", .{ name, k });
        const v = try it.getVar(full);
        try it.setVar(kname, .{ .str = k });
        try it.setVar(vname, v);
        _ = it.evalScript(body) catch |e| switch (e) {
            error.TclBreak => break,
            error.TclContinue => continue,
            else => return e,
        };
    }
    return Value.empty;
}

/// array default option arrayName ?value? (Tcl 9.1, TIP 508): the value
/// that a read of a missing element gives. The default is in the block
/// of the array (`interp.ArrayBox`), so it goes when the array goes.
/// `info exists`, `array get`, and `array names` do not see it.
fn arrayDefault(it: *Interp, argv: []const Value) Error!Value {
    const usage = "array default option arrayName ?value?";
    if (argv.len != 4 and argv.len != 5) return it.wrongArgs(usage);
    const Opt = enum { get, set, exists, unset };
    const word = try it.str(argv[2]);
    var opt: ?Opt = null;
    var hits: usize = 0;
    for (std.meta.fieldNames(Opt), 0..) |n, i| {
        if (eql(n, word)) {
            opt = @fromBackingInt(@intCast(i));
            hits = 1;
            break;
        }
        if (std.mem.startsWith(u8, n, word)) {
            opt = @fromBackingInt(@intCast(i));
            hits += 1;
        }
    }
    if (hits != 1) {
        const kind = if (hits > 1) "ambiguous" else "bad";
        return it.failCode("TCL LOOKUP INDEX option", "{s} option \"{s}\": must be get, set, exists, or unset", .{ kind, word });
    }
    const want: usize = if (opt.? == .set) 5 else 4;
    if (argv.len != want) return switch (opt.?) {
        .get => it.wrongArgs("::tcl::array::default get arrayName"),
        .set => it.wrongArgs("::tcl::array::default set arrayName value"),
        .exists => it.wrongArgs("::tcl::array::default exists arrayName"),
        .unset => it.wrongArgs("::tcl::array::default unset arrayName"),
    };
    const name = try it.str(argv[3]);
    const cell = try it.findVar(it.frame, name, opt.? == .set);
    var map: ?*interp.ArrayMap = null;
    var known = false;
    if (cell) |c| switch (c.v) {
        .arr => |m| map = m,
        .traced => |t| switch (t.inner) {
            .arr => |m| map = m,
            .val => known = true,
            .undef => {},
        },
        .undef => {},
        else => known = true,
    };
    if (map == null and known) {
        if (opt.? == .set) return it.fail("can't array default set \"{s}\": variable isn't array", .{name});
        return notArray(it, name);
    }
    switch (opt.?) {
        .get => {
            const m = map orelse return notArray(it, name);
            return interp.arrayDefault(m).* orelse it.fail("array has no default value", .{});
        },
        .exists => return .{ .int = @intFromBool(map != null and interp.arrayDefault(map.?).* != null) },
        .unset => {
            if (map) |m| interp.arrayDefault(m).* = null;
            return Value.empty;
        },
        .set => {
            const m = map orelse blk: {
                const c = cell.?;
                const m = try interp.newArray(it.alloc());
                if (c.v == .traced) c.v.traced.inner = .{ .arr = m } else c.v = .{ .arr = m };
                break :blk m;
            };
            interp.arrayDefault(m).* = argv[4];
            return Value.empty;
        },
    }
}

fn cmdArray(it: *Interp, argv: []const Value, cmd: ?*Cmd) Error!Value {
    it.dropElem();
    if (argv.len < 2) return it.wrongArgs("array subcommand ?arg ...?");
    const a = it.alloc();
    const Sub = enum { anymore, default, donesearch, exists, @"for", get, names, nextelement, set, size, startsearch, statistics, unset };
    const word = try it.str(argv[1]);
    const sub = try @import("tcl9.zig").pick(it, Sub, word, .{ .v9_1 = &.{ .@"for", .default }, .code = "TCL LOOKUP SUBCOMMAND" });
    if (sub == .@"for") return arrayFor(it, argv, cmd);
    if (sub == .default) return arrayDefault(it, argv);
    if (argv.len < 3) {
        return switch (sub) {
            .@"for", .default => unreachable,
            .anymore => it.wrongArgs("array anymore arrayName searchId"),
            .donesearch => it.wrongArgs("array donesearch arrayName searchId"),
            .exists => it.wrongArgs("array exists arrayName"),
            .get => it.wrongArgs("array get arrayName ?pattern?"),
            .names => it.wrongArgs("array names arrayName ?mode? ?pattern?"),
            .nextelement => it.wrongArgs("array nextelement arrayName searchId"),
            .set => it.wrongArgs("array set arrayName list"),
            .size => it.wrongArgs("array size arrayName"),
            .startsearch => it.wrongArgs("array startsearch arrayName"),
            .statistics => it.wrongArgs("array statistics arrayName"),
            .unset => it.wrongArgs("array unset arrayName ?pattern?"),
        };
    }
    const name = try it.str(argv[2]);
    var cell = try it.findVar(it.frame, name, false);
    const base, const index = interp.Interp.splitName(name);
    if (cell == null and index != null) {
        if (try it.findVar(it.frame, base, sub == .set and it.parentNsExists(base))) |c| {
            if (c.v == .undef and sub == .set) c.v = .{ .arr = try interp.newArray(a) };
            if (c.v == .traced and c.v.traced.inner == .undef and sub == .set) c.v.traced.inner = .{ .arr = try interp.newArray(a) };
            if (c.v == .traced) try trace.arrayElemOp(it, c, base, index.?, false);
        }
        // The trace can delete the variable.
        cell = null;
    }
    if (cell) |c| if (c.v == .elem) {
        const e = c.v.elem;
        if (e.array.v == .traced) {
            it.traces.shown = name;
            defer it.traces.shown = null;
            try trace.arrayElemOp(it, e.array, e.name, e.index, true);
            cell = try it.findVar(it.frame, name, false);
        }
    };
    // Follows LocateArray in generic/tclVar.c of Tcl: array traces fire
    // only on an array or an undefined variable, not on a scalar.
    if (cell != null and cell.?.v == .traced and cell.?.v.traced.inner != .val) try trace.arrayOp(it, cell.?, name);
    var map: ?*interp.ArrayMap = if (cell != null and cell.?.v == .arr) cell.?.v.arr else null;
    if (cell != null and cell.?.v == .traced and cell.?.v.traced.inner == .arr) map = cell.?.v.traced.inner.arr;
    switch (sub) {
        .@"for", .default => unreachable,
        .exists => {
            if (argv.len != 3) return it.wrongArgs("array exists arrayName");
            return .{ .int = @intFromBool(map != null) };
        },
        .size => {
            if (argv.len != 3) return it.wrongArgs("array size arrayName");
            return .{ .int = if (map) |m| @intCast(m.count()) else 0 };
        },
        .set => {
            if (argv.len != 4) return it.wrongArgs("array set arrayName list");
            const items = try it.list(argv[3]);
            if (items.len % 2 != 0) return it.failCode("TCL ARGUMENT FORMAT", "list must have an even number of elements", .{});
            if (map == null) {
                // Tcl says "access" in a proc and "set" in a namespace body.
                // `cell` is a declared variable with no value, which a
                // relative name of Tcl 8.6 can find in the global namespace.
                if (cell == null and !it.parentNsExists(name)) {
                    const verb = if (it.frame != &it.global and it.frame.ns == null) "access" else "set";
                    return it.failWords(&.{ "TCL", "LOOKUP", "VARNAME", name }, "can't {s} \"{s}\": parent namespace doesn't exist", .{ verb, name });
                }
                // An element cannot hold an array.
                if (interp.Interp.splitName(name)[1] != null) return it.failCode(try it.str(try value.newList(a, &.{ .{ .str = "TCL" }, .{ .str = "LOOKUP" }, .{ .str = "VARNAME" }, .{ .str = name } })), "can't set \"{s}\": variable isn't array", .{name});
                const c = (try it.findVar(it.frame, name, true)).?;
                const scalar = if (c.v == .traced) c.v.traced.inner == .val else c.v != .undef;
                if (scalar) {
                    // Tcl names the first element that it cannot set, except
                    // in the compiled form of a proc.
                    const compiled = cmds.inProc(it) and cmds.literalWord(cmd, 1) and cmds.literalWord(cmd, 2) and std.mem.eql(u8, word, "set");
                    if (items.len > 0 and !compiled) return it.failCode(try it.str(try value.newList(a, &.{ .{ .str = "TCL" }, .{ .str = "LOOKUP" }, .{ .str = "VARNAME" }, .{ .str = name } })), "can't set \"{s}({s})\": variable isn't array", .{ name, try it.str(items[0]) });
                    return it.failCode("TCL WRITE ARRAY", "can't array set \"{s}\": variable isn't array", .{name});
                }
                const m = try interp.newArray(a);
                if (c.v == .traced) {
                    c.v.traced.inner = .{ .arr = m };
                } else c.v = .{ .arr = m };
            }
            var i: usize = 0;
            while (i < items.len) : (i += 2) {
                try it.setVar(try std.fmt.allocPrint(a, "{s}({s})", .{ name, try it.str(items[i]) }), items[i + 1]);
            }
            return Value.empty;
        },
        .get => {
            if (argv.len > 4) return it.wrongArgs("array get arrayName ?pattern?");
            const pattern: ?[]const u8 = if (argv.len == 4) try it.str(argv[3]) else null;
            var out: std.ArrayList(Value) = .empty;
            if (map != null and cell.?.v == .traced) {
                // Follows ArrayGetCmd in generic/tclVar.c of Tcl: take the
                // names first, then read each element through the trace
                // path. No read trace runs on the whole array.
                const keys = try a.dupe([]const u8, map.?.keys());
                try cmds.chargeEntries(it, keys.len);
                for (keys) |k| {
                    if (pattern) |p| if (!try cmds.globSteps(it, p, k, false)) continue;
                    // A read trace can drop itself or unset the array, so
                    // look the variable up again for each element.
                    const cur = (try it.findVar(it.frame, name, false)) orelse
                        return it.readFail(.lookup_elem, name, "can't read \"{s}({s})\": no such variable", .{ name, k });
                    // A trace can unset the array and leave an undefined cell.
                    if (!cur.exists()) return it.readFail(.lookup_elem, name, "can't read \"{s}({s})\": no such variable", .{ name, k });
                    var failed = false;
                    var v: ?Value = switch (cur.v) {
                        .traced => trace.readOpt(it, cur, name, k) catch |e| blk: {
                            if (e != error.TclError) return e;
                            failed = true;
                            break :blk null;
                        },
                        .arr => |am| am.get(k),
                        else => null,
                    };
                    // The trace may have removed itself: read the plain array.
                    if (v == null and !failed and cur.v != .traced) {
                        if ((try it.findVar(it.frame, name, false))) |l| if (l.v == .arr) {
                            v = l.v.arr.get(k);
                        };
                    }
                    if (v) |val| {
                        try out.append(a, .{ .str = k });
                        try out.append(a, val);
                    } else {
                        const live = (try it.findVar(it.frame, name, false)) orelse null;
                        const still = if (live) |l| (l.v == .arr or (l.v == .traced and l.v.traced.inner == .arr)) else false;
                        // ArrayGetCmd in generic/tclVar.c: skip the element while
                        // the variable is still an array, else give the error.
                        if (!still and failed) return error.TclError;
                        if (!still and live != null and live.?.exists()) return it.readFail(.lookup_elem, name, "can't read \"{s}({s})\": no such element in array", .{ name, k });
                        if (!still) return it.readFail(.lookup_elem, name, "can't read \"{s}({s})\": no such variable", .{ name, k });
                    }
                }
                return value.wrapList(a, out.items);
            }
            if (map) |m| try cmds.chargeEntries(it, m.count());
            if (map) |m| for (m.keys(), m.values()) |k, v| {
                if (pattern) |p| if (!try cmds.globSteps(it, p, k, false)) continue;
                try out.append(a, .{ .str = k });
                try out.append(a, v);
            };
            return value.wrapList(a, out.items);
        },
        .names => {
            if (argv.len > 5) return it.wrongArgs("array names arrayName ?mode? ?pattern?");
            var mode: []const u8 = "-glob";
            var pattern: ?Value = null;
            if (argv.len == 5) {
                mode = try it.str(argv[3]);
                pattern = argv[4];
                if (!eql(mode, "-exact") and !eql(mode, "-glob") and !eql(mode, "-regexp")) {
                    return it.failWord("TCL LOOKUP INDEX option", mode, "bad option \"{s}\": must be -exact, -glob, or -regexp", .{mode});
                }
            } else if (argv.len == 4) pattern = argv[3];
            var out: std.ArrayList(Value) = .empty;
            if (map) |m| try cmds.chargeEntries(it, m.count());
            if (map) |m| for (m.keys()) |k| {
                if (pattern) |pv| {
                    const p = try it.str(pv);
                    const hit = if (eql(mode, "-exact")) eql(p, k) else if (eql(mode, "-regexp")) (if (comptime @import("features.zig").on("regexp")) try regex.matches(it, p, k, false) else return @import("features.zig").fail(it, "regexp", "array -regexp")) else try cmds.globSteps(it, p, k, false);
                    if (!hit) continue;
                }
                try out.append(a, .{ .str = k });
            };
            return value.wrapList(a, out.items);
        },
        .unset => {
            if (argv.len > 4) return it.wrongArgs("array unset arrayName ?pattern?");
            if (map) |m| {
                if (argv.len == 4) {
                    const p = try it.str(argv[3]);
                    try cmds.chargeEntries(it, m.count());
                    // One pass removes each match, so the cost is linear
                    // in the count of elements.
                    var gone: std.ArrayList(usize) = .empty;
                    for (m.keys(), 0..) |k, i| {
                        if (try cmds.globSteps(it, p, k, false)) try gone.append(a, i);
                    }
                    if (cell.?.v == .traced and trace.watchesUnset(cell.?.v.traced)) {
                        // A trace can change the array and each other name,
                        // so each unset finds its element anew.
                        const all = try a.dupe([]const u8, m.keys());
                        for (gone.items) |i| {
                            const c = try it.findVar(it.frame, name, false) orelse break;
                            it.dropElem();
                            switch (c.v) {
                                .traced => |t| if (t.inner == .arr and t.inner.arr.contains(all[i])) {
                                    _ = try trace.unsetElem(it, t, name, all[i], true);
                                },
                                .arr => |now| _ = now.swapRemove(all[i]),
                                else => break,
                            }
                        }
                        // The other elements get their order back.
                        const c = try it.findVar(it.frame, name, false) orelse return Value.empty;
                        const now = switch (c.v) {
                            .traced => |t| if (t.inner == .arr) t.inner.arr else return Value.empty,
                            .arr => |x| x,
                            else => return Value.empty,
                        };
                        it.dropElem();
                        var order: interp.ArrayMap = .empty;
                        try order.ensureTotalCapacity(a, now.count());
                        for (all) |k| if (now.get(k)) |v| order.putAssumeCapacity(k, v);
                        for (now.keys(), now.values()) |k, v| _ = order.getOrPutValue(a, k, v) catch return error.OutOfMemory;
                        now.* = order;
                        return Value.empty;
                    }
                    // The elements of `env` go from the other interps of
                    // its family too (`envshare.zig`).
                    if (cell.?.v == .traced) if (cell.?.v.traced.env) |fam| {
                        for (gone.items) |i| @import("envshare.zig").removed(it, fam, m.keys()[i]);
                    };
                    try m.orderedRemoveAtMany(a, gone.items);
                } else if (cell.?.v == .traced) {
                    _ = try it.unsetVar(name);
                } else {
                    if (cell.?.v == .arr) it.arrayGone(cell.?);
                    cell.?.v = .undef;
                }
            }
            return Value.empty;
        },
        .startsearch => {
            if (argv.len != 3) return it.wrongArgs("array startsearch arrayName");
            const m = map orelse return notArray(it, name);
            var top: u32 = 0;
            for (it.searches.items) |s| {
                if (s.map == m and s.count == m.count()) top = @max(top, s.num);
            }
            const id = try std.fmt.allocPrint(a, "s-{d}-{s}", .{ top + 1, name });
            try it.searches.append(a, .{ .map = m, .num = top + 1, .id = id, .count = m.count() });
            return .{ .str = id };
        },
        .anymore, .nextelement, .donesearch => {
            if (argv.len != 4) {
                return switch (sub) {
                    .anymore => it.wrongArgs("array anymore arrayName searchId"),
                    .nextelement => it.wrongArgs("array nextelement arrayName searchId"),
                    else => it.wrongArgs("array donesearch arrayName searchId"),
                };
            }
            const m = map orelse return notArray(it, name);
            const i = try findSearch(it, m, name, try it.str(argv[3]));
            const s = &it.searches.items[i];
            switch (sub) {
                .anymore => return .{ .int = @intFromBool(s.pos < m.count()) },
                .nextelement => {
                    if (s.pos >= m.count()) return Value.empty;
                    s.pos += 1;
                    return .{ .str = m.keys()[s.pos - 1] };
                },
                else => {
                    _ = it.searches.orderedRemove(i);
                    return Value.empty;
                },
            }
        },
        .statistics => {
            if (argv.len != 3) return it.wrongArgs("array statistics arrayName");
            const m = map orelse return notArray(it, name);
            return .{ .str = try std.fmt.allocPrint(a, "{d} entries in table", .{m.count()}) };
        },
    }
}
