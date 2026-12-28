//! The list commands, from `cmds.zig`: `list`, `lindex`, `llength`,
//! `lappend`, `lrange`, `lreverse`, `linsert`, `lreplace`, `lassign`,
//! `lrepeat`, `lsearch`, `join`, `split`, and `concat`, with the index
//! of a list (`index`) and the -grapheme forms of `split`. `cmds.zig`
//! names each public declaration of this file, so the other files keep
//! their `cmds.X` names.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const bytescan = @import("bytescan");
const interp = @import("interp/interp.zig");
const value = @import("value.zig");
const scalar = @import("scalar.zig");
const more = @import("more.zig");
const ucd = @import("ucd.zig");
const regex = @import("regex.zig");
const features = @import("features.zig");
const cmds = @import("cmds.zig");
const Interp = interp.Interp;
const Value = value.Value;
const Error = interp.Error;
const Cmd = interp.Cmd;
const eql = cmds.eql;
const globSteps = cmds.globSteps;
const chargeEntries = cmds.chargeEntries;

/// The options of `lsearch`, in the order of the message of tclsh. A
/// unique prefix names an option, as in Tcl.
const lsearch_options = [_][]const u8{ "-all", "-ascii", "-bisect", "-decreasing", "-dictionary", "-exact", "-glob", "-increasing", "-index", "-inline", "-integer", "-nocase", "-not", "-real", "-regexp", "-sorted", "-start", "-subindices" };
const lsearch_options9 = [_][]const u8{ "-all", "-ascii", "-bisect", "-decreasing", "-dictionary", "-exact", "-glob", "-increasing", "-index", "-inline", "-integer", "-nocase", "-not", "-real", "-regexp", "-sorted", "-start", "-stride", "-subindices" };

/// The error of an option of `lsearch` that names no option or more than
/// one.
fn lsearchBadOption(it: *Interp, s: []const u8, what: []const u8) Error {
    const names: []const []const u8 = if (it.tcl9()) &lsearch_options9 else &lsearch_options;
    var w: std.ArrayList(u8) = .empty;
    try w.print(it.alloc(), "{s} option \"{s}\": must be ", .{ what, s });
    try scalar.appendNames(it.alloc(), &w, names, "");
    return it.failWords(&.{ "TCL", "LOOKUP", "INDEX", "option", s }, "{s}", .{w.items});
}

pub fn cmdList(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    return value.newList(it.alloc(), argv[1..]);
}

/// An index word: "3", "end", "end-1", "2+1". The result may lie
/// outside the list.
pub fn index(it: *Interp, v: Value, len: usize) Error!i64 {
    // Tcl 9 has indexes of 64 bits (TIP 616). Tcl 8.6 keeps the low 32
    // bits of an integer of at most 32 bits with its sign (`scalar.narrow32`).
    const wide = it.tcl9();
    if (v == .int) {
        if (wide) return v.int;
        if (scalar.narrow32(v.int)) |n| return n;
        return badIndex(it, try it.str(v), "");
    }
    const s = try it.str(v);
    if (endIndex(s)) |back| return @as(i64, @intCast(len)) - 1 - back;
    return parsedIndex(it, s, len, wide);
}

/// The full parse of an index word. Not inline: it keeps the frame of
/// `index` small for the common words (#2487).
noinline fn parsedIndex(it: *Interp, s: []const u8, len: usize, wide: bool) Error!i64 {
    const w = switch (scalar.parseIndex(s, wide)) {
        .word => |w| w,
        .bad => |part| return badIndex(it, s, part),
    };
    // The base and the offset are i128, so the sum of two integers of Tcl
    // 9 outside 64 bits, such as 0x10000000000000000-0xffffffffffffffff,
    // is exact before the clamp to 64 bits.
    const base: i128 = if (w.from_end) @as(i128, @intCast(len)) - 1 else 0;
    return clampIndex(base +| w.n);
}

/// The offset of the common words `end` and `end-N`, with N of at most 9
/// digits and no leading 0: the parse of `scalar.parseIndex` gives the
/// same index in Tcl 8.6 and 9 (#2487). Null for each other word.
fn endIndex(s: []const u8) ?i64 {
    if (s.len < 3 or s.len > 13 or !std.mem.eql(u8, s[0..3], "end")) return null;
    if (s.len == 3) return 0;
    if (s[3] != '-' or s.len == 4 or s[4] == '0') return null;
    var n: i64 = 0;
    for (s[4..]) |c| {
        if (c < '0' or c > '9') return null;
        n = n * 10 + (c - '0');
    }
    return n;
}

/// An index of Tcl 9 in 64 bits: a value outside is before the start or
/// after the end.
fn clampIndex(n: i128) i64 {
    return @intCast(std.math.clamp(n, std.math.minInt(i64), std.math.maxInt(i64)));
}

/// Checks the indices of `-index` of lsearch and lsort, as Tcl does when
/// it parses the option: an index before the start (such as -1) or after
/// the end (such as end+1) is an error for any list. Two lengths give
/// the form of the index: the value of an index from the end changes
/// with the length.
pub fn checkSelect(it: *Interp, ixs: []const Value) Error!void {
    for (ixs) |ix| {
        const a = try index(it, ix, 0);
        const b = try index(it, ix, 1 << 20);
        if ((a == b and a < 0) or (a != b and a >= 0)) {
            // Tcl 9.1 words it as out of range (TclLsearchObjCmd).
            if (it.tcl9()) return it.failCode("TCL VALUE INDEX OUTOFRANGE", "index \"{s}\" out of range", .{try it.str(ix)});
            return it.failCode("TCL VALUE INDEXOUTOFRANGE", "index \"{s}\" cannot select an element from any list", .{try it.str(ix)});
        }
    }
}

fn badIndex(it: *Interp, s: []const u8, part: []const u8) Error {
    var t = part;
    if (t.len > 0 and (t[0] == '+' or t[0] == '-')) t = t[1..];
    if (scalar.looksOctal(t)) return it.failCode("TCL VALUE INDEX", "bad index \"{s}\": must be integer?[+-]integer? or end?[+-]integer? (looks like invalid octal number)", .{s});
    return it.failCode("TCL VALUE INDEX", "bad index \"{s}\": must be integer?[+-]integer? or end?[+-]integer?", .{s});
}

/// The indexes of one index word of `lindex` or `lset`: a list of
/// indexes. Tcl 9.1 reads a word that is no list as one bad index
/// (TclLindexList in tclListObj.c), so the error names the index.
pub fn indexWords(it: *Interp, v: Value) Error![]const Value {
    if (it.tcl9() and v == .str and value.listFault(v.str) != null) return try it.alloc().dupe(Value, &.{v});
    return it.list(v);
}

pub fn cmdLindex(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("lindex list ?index ...?");
    var cur = argv[1];
    var idxs = argv[2..];
    if (idxs.len == 1 and idxs[0] != .int) idxs = try indexWords(it, idxs[0]);
    for (idxs, 0..) |iv, k| {
        // A series of `lseq` gives its item with no list (#2519).
        if (cur == .series) {
            const sr = cur.series;
            const i = try index(it, iv, @intCast(sr.len));
            if (i < 0 or i >= sr.len) {
                for (idxs[k + 1 ..]) |rest| _ = try index(it, rest, 0);
                return Value.empty;
            }
            cur = sr.at(@intCast(i));
            continue;
        }
        const items = try it.list(cur);
        const i = try index(it, iv, items.len);
        if (i < 0 or i >= items.len) {
            // As in Tcl, each later index must still be an index.
            for (idxs[k + 1 ..]) |rest| _ = try index(it, rest, 0);
            return Value.empty;
        }
        cur = items[@intCast(i)];
    }
    return cur;
}

pub fn cmdLlength(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2) return it.wrongArgs("llength list");
    if (argv[1] == .series) return .{ .int = @intCast(argv[1].series.len) };
    return .{ .int = @intCast((try it.list(argv[1])).len) };
}

pub fn cmdLappend(it: *Interp, argv: []const Value, site: ?*Cmd) Error!Value {
    // In a proc, Tcl compiles `lappend name value`, and the compiled form
    // reads the variable with no read trace. The inline form of ztcl goes
    // to this command when the variable has a trace.
    if (site) |s| if (argv.len == 3 and s.words.len == 3 and s.words[0].kind == .lit and cmds.inProc(it)) {
        // The word `{*}{1}` is a value too: Tcl expands it at the compile.
        const w = s.words[2];
        if (!s.has_expand or (w.expand and w.kind == .lit)) return lappendWith(it, argv, true);
    };
    return lappendWith(it, argv, false);
}

/// `lappend` with no read trace on the variable: the compiled form in a
/// proc, as Tcl reads the variable there. The write traces run.
pub fn lappendQuiet(it: *Interp, argv: []const Value) Error!Value {
    return lappendWith(it, argv, true);
}

fn lappendWith(it: *Interp, argv: []const Value, quiet: bool) Error!Value {
    if (argv.len < 2) return it.wrongArgs("lappend varName ?value ...?");
    const name = try it.str(argv[1]);
    const old = if (quiet) try it.getVarQuiet(name) else try it.getVarOpt(name);
    if (argv.len == 2) {
        // With no values, as in Tcl: the value stays as it is, after a
        // check that it is a list. A missing variable is set to "".
        const v = old orelse {
            try it.setVar(name, Value.empty);
            return Value.empty;
        };
        _ = v.toList(it.alloc()) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.BadList => return it.listError(v),
        };
        return v;
    }
    const cur = old orelse Value.empty;
    var l = cur.toList(it.alloc()) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.BadList => return it.listError(cur),
    };
    for (argv[2..]) |v| l = try l.append(it.alloc(), v);
    const out: Value = .{ .list = l };
    return it.setVarResult(name, out);
}

pub fn clampRange(first: i64, last: i64, len: usize) ?[2]usize {
    const f: i64 = @max(first, 0);
    const l: i64 = @min(last, @as(i64, @intCast(len)) - 1);
    if (f > l) return null;
    return .{ @intCast(f), @intCast(l) };
}

pub fn cmdLrange(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 4) return it.wrongArgs("lrange list first last");
    if (argv[1] == .series) {
        const sr = argv[1].series;
        const n: usize = @intCast(sr.len);
        const r = clampRange(try index(it, argv[2], n), try index(it, argv[3], n), n) orelse return Value.empty;
        return sr.slice(it.alloc(), r[0], r[1] + 1 - r[0], false);
    }
    const items = try it.list(argv[1]);
    const r = clampRange(try index(it, argv[2], items.len), try index(it, argv[3], items.len), items.len) orelse return Value.empty;
    if (argv[1] == .list) return value.sublist(it.alloc(), argv[1].list, r[0], r[1] + 1);
    return value.newList(it.alloc(), items[r[0] .. r[1] + 1]);
}

pub fn cmdLreverse(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2) return it.wrongArgs("lreverse list");
    // One block for the list object and the items, written in one pass
    // from the end: a copy and then a reverse in place read and wrote
    // each item twice, and the object was a second block (#1654).
    if (argv[1] == .series) return argv[1].series.slice(it.alloc(), 0, argv[1].series.len, true);
    const items = try it.list(argv[1]);
    // Tcl gives the argument itself when there is nothing to turn.
    if (items.len == 0 or (items.len == 1 and it.tcl9())) return argv[1];
    const l = try value.allocList(it.alloc(), items.len);
    for (items, 0..) |v, k| l.obj.buf[items.len - 1 - k] = v;
    return .{ .list = l };
}

/// The part of a list of `len` items that `linsert` or `lreplace`
/// replaces: the items `first` to `after` (one past the last) go, and
/// the words from `vals` on go in their place. `args` are the words
/// after the list. The compiled form of `set x [lreplace $x ...]`
/// (`vm.opLsplice`) uses the same function.
pub const Splice = struct { first: usize, after: usize, vals: usize };

pub fn spliceOf(it: *Interp, insert: bool, len: usize, args: []const Value) Error!Splice {
    const n: i64 = @intCast(len);
    if (insert) {
        var i = try index(it, args[0], len);
        // `e` and `en` of Tcl 8.6 are `end` too.
        if (std.mem.startsWith(u8, try it.str(args[0]), "e")) i +|= 1;
        const at: usize = @intCast(std.math.clamp(i, 0, n));
        return .{ .first = at, .after = at, .vals = 1 };
    }
    const first: usize = @intCast(std.math.clamp(try index(it, args[0], len), 0, n));
    const last = try index(it, args[1], len);
    const after: usize = @intCast(std.math.clamp(last +| 1, @as(i64, @intCast(first)), n));
    return .{ .first = first, .after = after, .vals = 2 };
}

/// The list `items` with the splice `s` and the words `vals`, in one
/// block for the list object and the items (#1654).
fn splice(it: *Interp, items: []const Value, s: Splice, vals: []const Value) Error!Value {
    const n = items.len - (s.after - s.first) + vals.len;
    const l = try value.allocListFill(it.alloc(), n, n);
    const out = l.obj.buf;
    @memcpy(out[0..s.first], items[0..s.first]);
    @memcpy(out[s.first..][0..vals.len], vals);
    @memcpy(out[s.first + vals.len ..], items[s.after..]);
    return .{ .list = l };
}

pub fn cmdLinsert(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 3) return it.wrongArgs("linsert list index ?element ...?");
    const items = try it.list(argv[1]);
    const s = try spliceOf(it, true, items.len, argv[2..]);
    return splice(it, items, s, argv[2 + s.vals ..]);
}

pub fn cmdLreplace(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 4) return it.wrongArgs("lreplace list first last ?element ...?");
    const items = try it.list(argv[1]);
    const s = try spliceOf(it, false, items.len, argv[2..]);
    return splice(it, items, s, argv[2 + s.vals ..]);
}

pub fn cmdLassign(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("lassign list ?varName ...?");
    const items = try it.list(argv[1]);
    for (argv[2..], 0..) |name, i| {
        try it.setVar(try it.str(name), if (i < items.len) items[i] else Value.empty);
    }
    const used = @min(items.len, argv.len - 2);
    return value.newList(it.alloc(), items[used..]);
}

pub fn cmdLrepeat(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("lrepeat count ?value ...?");
    const n = try it.int86(argv[1]);
    if (n < 0) return it.failCode("TCL OPERATION LREPEAT NEGARG", "bad count \"{d}\": must be integer >= 0", .{n});
    const per = argv.len - 2;
    const total = std.math.mul(usize, @intCast(n), per) catch return it.fail("max length of a Tcl list exceeded", .{});
    if (total > 1 << 24) return it.fail("max length of a Tcl list exceeded", .{});
    try chargeEntries(it, total);
    // One block for the list object and the items.
    const l = try value.allocList(it.alloc(), total);
    for (l.obj.buf, 0..) |*o, i| o.* = argv[2 + i % per];
    return .{ .list = l };
}

/// The index of a missing element as an error message shows it. Tcl 9.1
/// shows an `end` index as the user wrote it (the message of
/// SelectObjFromSublist in tclCmdIL.c) and any other as its number.
pub fn indexLabel(it: *Interp, ix: Value, n: i64) Error![]const u8 {
    if (it.tcl9()) {
        const s = try it.str(ix);
        if (std.mem.startsWith(u8, s, "end")) return s;
    }
    return std.fmt.allocPrint(it.alloc(), "{d}", .{n}) catch return error.OutOfMemory;
}

/// The key of `lsearch` in the item at `at`: the item, or with `-index`
/// the element of the item at each index of `path`.
fn searchKey(it: *Interp, items: []const Value, at: usize, path: ?[]const Value) Error!Value {
    var key = items[at];
    if (path) |p| for (p) |ix| {
        const sub = try it.list(key);
        const n = try index(it, ix, sub.len);
        if (n < 0 or n >= sub.len) return it.fail("element {s} missing from sublist \"{s}\"", .{ try indexLabel(it, ix, n), try it.str(key) });
        key = sub[@intCast(n)];
    };
    return key;
}

/// The result of `lsearch -subindices` for the element `at`: its index,
/// with the group and the path of -index.
fn subPlace(it: *Interp, items: []const Value, at: i64, lead: usize, path: []const Value) Error!Value {
    const first: Value = .{ .int = at + @as(i64, @intCast(lead)) };
    if (path.len == 0) return first;
    const full = try it.alloc().alloc(Value, path.len + 1);
    full[0] = first;
    if (at < 0) {
        // With no element, tclsh counts `end` from the count of the items.
        for (path, full[1..]) |pw, *f| f.* = .{ .int = try index(it, pw, items.len + 1) };
        return value.wrapList(it.alloc(), full);
    }
    @memcpy(full[1..], path);
    // The path names the position that each index selects in its own list,
    // so `end` is a number.
    var cur = items[@as(usize, @intCast(at)) + lead];
    for (path, 1..) |pw, k| {
        const sub = try it.list(cur);
        const n = try index(it, pw, sub.len);
        full[k] = .{ .int = n };
        if (n < 0 or n >= @as(i64, @intCast(sub.len))) break;
        cur = sub[@intCast(n)];
    }
    return value.wrapList(it.alloc(), full);
}

pub fn cmdLsearch(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    const Match = enum { exact, glob, regexp, sorted };
    const Kind = enum { ascii, dictionary, integer, real };
    var match: Match = .glob;
    var kind: Kind = .ascii;
    var all = false;
    var inl = false;
    var not = false;
    var nocase = false;
    var bisect = false;
    var desc = false;
    var subindices = false;
    var start_v: ?Value = null;
    var path: ?[]const Value = null;
    // The groups of -stride (Tcl 9.1, TIP 351). A stride of 1 is no group.
    var stride: usize = 1;
    if (argv.len < 3) return it.wrongArgs("lsearch ?-option value ...? list pattern");
    const last = argv.len - 2;
    var oi: usize = 1;
    while (oi < last) : (oi += 1) {
        const s = try it.str(argv[oi]);
        // tclsh takes a unique prefix of an option name, and says
        // "ambiguous" for a prefix of more than one.
        const names: []const []const u8 = if (it.tcl9()) &lsearch_options9 else &lsearch_options;
        const name: []const u8 = switch (scalar.pick(names, s, false)) {
            .found => |k| names[k],
            .bad => return lsearchBadOption(it, s, "bad"),
            .ambiguous => return lsearchBadOption(it, s, "ambiguous"),
        };
        if (eql(name, "-exact")) {
            match = .exact;
        } else if (eql(name, "-glob")) {
            match = .glob;
        } else if (eql(name, "-regexp")) {
            match = .regexp;
        } else if (eql(name, "-sorted")) {
            match = .sorted;
        } else if (eql(name, "-bisect")) {
            match = .sorted;
            bisect = true;
        } else if (eql(name, "-integer")) {
            kind = .integer;
        } else if (eql(name, "-real")) {
            kind = .real;
        } else if (eql(name, "-ascii")) {
            kind = .ascii;
        } else if (eql(name, "-dictionary")) {
            kind = .dictionary;
        } else if (eql(name, "-nocase")) {
            nocase = true;
        } else if (eql(name, "-increasing")) {
            desc = false;
        } else if (eql(name, "-decreasing")) {
            desc = true;
        } else if (eql(name, "-all")) {
            all = true;
        } else if (eql(name, "-inline")) {
            inl = true;
        } else if (eql(name, "-not")) {
            not = true;
        } else if (eql(name, "-subindices")) {
            subindices = true;
        } else if (eql(name, "-start")) {
            if (oi + 1 >= last) return it.failCode("TCL ARGUMENT MISSING", "missing starting index", .{});
            oi += 1;
            start_v = argv[oi];
        } else if (eql(name, "-index")) {
            if (oi + 1 >= last) return it.failCode("TCL ARGUMENT MISSING", "\"-index\" option must be followed by list index", .{});
            oi += 1;
            const p = try it.list(argv[oi]);
            try checkSelect(it, p);
            // An empty list of indexes is no -index, as in Tcl.
            path = if (p.len > 0) p else null;
        } else if (eql(name, "-stride")) {
            if (oi + 1 >= last) return it.failCode("TCL ARGUMENT MISSING", "\"-stride\" option must be followed by stride length", .{});
            oi += 1;
            const n = try it.int(argv[oi]);
            if (n < 1) return it.failCode("TCL OPERATION LSEARCH BADSTRIDE", "stride length must be at least 1", .{});
            stride = std.math.cast(usize, n) orelse return it.failCode("TCL OPERATION LSEARCH BADSTRIDE", "list size must be a multiple of the stride length", .{});
        }
    }
    if (subindices and path == null) return it.failCode("TCL OPERATION LSEARCH BAD_OPTION_MIX", "-subindices cannot be used without -index option", .{});
    if (bisect and (all or not)) return it.failCode("TCL OPERATION LSEARCH BAD_OPTION_MIX", "-bisect is not compatible with -all or -not", .{});
    const items = try it.list(argv[argv.len - 2]);
    if (items.len % stride != 0) return it.failCode("TCL OPERATION LSEARCH BADSTRIDE", "list size must be a multiple of the stride length", .{});
    // With groups, the first index of -index picks the element of the
    // group, and the rest of the indexes apply to that element.
    var lead: usize = 0;
    if (stride > 1) if (path) |p| {
        const n = try index(it, p[0], stride);
        if (n < 0) return it.failCode("TCL VALUE INDEX OUTOFRANGE", "index \"{s}\" out of range", .{try it.str(p[0])});
        if (n >= stride) return it.failCode("TCL OPERATION LSEARCH BADINDEX", "when used with \"-stride\", the leading \"-index\" value must be within the group", .{});
        lead = @intCast(n);
        path = p[1..];
    };
    const pat_v = argv[argv.len - 1];
    const pat = try it.str(pat_v);
    // tclsh compiles the pattern of -regexp before it reads -start and
    // before it looks at an element, so a bad pattern is an error even with
    // no element to compare.
    var re: ?*regex.Regex = null;
    if (match == .regexp) {
        if (comptime features.on("regexp")) {
            re = try regex.compile(it, pat, .{ .nocase = nocase });
        } else return features.fail(it, "regexp", "lsearch -regexp");
    }
    var first: usize = 0;
    if (start_v) |sv| {
        const n = try index(it, sv, items.len);
        first = if (n < 0) 0 else @intCast(n);
        // A start in a group starts at the group.
        first -= first % stride;
    }
    const typed = match == .exact or match == .sorted;
    // A -start past the end leaves nothing to compare: Tcl returns the
    // no-match result before it reads the typed pattern. An empty list with
    // no -start still reads it.
    const reads = start_v == null or first < items.len;
    if (!reads and subindices) return if (inl or all) Value.empty else .{ .int = -1 };
    const want_i: i64 = if (typed and kind == .integer and reads) try it.int(pat_v) else 0;
    const want_f: f64 = if (typed and kind == .real and reads) try it.real(pat_v) else 0;
    // The first exact match needs only equality. A string item of
    // another length fails with one compare.
    if (match == .exact and kind == .ascii and !nocase and path == null and !all and !not and stride == 1) {
        for (items[@min(first, items.len)..], @min(first, items.len)..) |key, k| {
            const text = if (key == .str) key.str else try it.str(key);
            if (text.len == pat.len and std.mem.eql(u8, text, pat)) return if (inl) key else .{ .int = @intCast(k) };
        }
        return if (inl) Value.empty else .{ .int = -1 };
    }
    var out: std.ArrayList(Value) = .empty;
    var best: i64 = -1;
    var end = items.len;
    // -sorted and -bisect with no -all and no -not search by halves, as
    // Tcl_LsearchObjCmd of generic/tclCmdIL.c does (ztcl#1642), so a list
    // out of order gives the index of tclsh. An equal item moves the
    // search left for the first one, or right for -bisect, for the last
    // one. The search ends on one group, and the loop below runs on that
    // group only.
    if (match == .sorted and !all and !not) {
        // A start at or past the end finds nothing, as in Tcl.
        if (first >= items.len and (start_v != null or !subindices)) return if (inl) Value.empty else .{ .int = -1 };
        // `lo` and `hi` are group indexes: the answer is above `lo` and
        // below `hi`.
        var lo: isize = @divTrunc(@as(isize, @intCast(first)), @as(isize, @intCast(stride))) - 1;
        var hi: isize = @intCast(items.len / stride);
        var found: isize = -1;
        while (lo + 1 != hi) {
            const g = @divTrunc(lo + hi, 2);
            const key = try searchKey(it, items, @as(usize, @intCast(g)) * stride + lead, path);
            // The order of the pattern against the item.
            var o: std.math.Order = switch (kind) {
                .integer => std.math.order(want_i, try it.int(key)),
                .real => std.math.order(want_f, try it.real(key)),
                .dictionary => more.dictOrder(pat, try it.str(key)),
                .ascii => if (nocase) std.ascii.orderIgnoreCase(pat, try it.str(key)) else std.mem.order(u8, pat, try it.str(key)),
            };
            if (desc) o = o.invert();
            switch (o) {
                .eq => {
                    found = g;
                    if (bisect) lo = g else hi = g;
                },
                .gt => lo = g,
                .lt => hi = g,
            }
        }
        if (bisect) {
            const at = if (found >= 0) found else lo;
            best = if (at < 0) -1 else at * @as(isize, @intCast(stride));
            end = 0;
        } else if (found < 0) {
            return if (inl) Value.empty else if (subindices) subPlace(it, items, -1, lead, path.?) else .{ .int = -1 };
        } else {
            first = @as(usize, @intCast(found)) * stride;
            end = first + stride;
        }
    }
    var i = first;
    while (i < end) : (i += stride) {
        const key = try searchKey(it, items, i + lead, path);
        var order: std.math.Order = .eq;
        const hit = switch (match) {
            .glob => try globSteps(it, pat, try it.str(key), nocase),
            .regexp => blk: {
                var m = try regex.Matcher.init(it, re.?, try it.str(key));
                break :blk try m.search(0);
            },
            .exact, .sorted => blk: {
                order = switch (kind) {
                    .integer => std.math.order(try it.int(key), want_i),
                    .real => std.math.order(try it.real(key), want_f),
                    .dictionary => more.dictOrder(try it.str(key), pat),
                    .ascii => if (nocase) std.ascii.orderIgnoreCase(try it.str(key), pat) else std.mem.order(u8, try it.str(key), pat),
                };
                break :blk order == .eq;
            },
        };
        // An -exact, -glob, or -regexp after -bisect makes a plain search.
        if (bisect and match == .sorted) {
            const o = if (desc) order.invert() else order;
            if (o != .gt) best = @intCast(i);
            continue;
        }
        if (hit == not) continue;
        var v: Value = .{ .int = @intCast(i) };
        if (inl) {
            if (!subindices and stride > 1) {
                if (!all) return value.wrapList(it.alloc(), try it.alloc().dupe(Value, items[i .. i + stride]));
                try out.appendSlice(it.alloc(), items[i .. i + stride]);
                continue;
            }
            // Tcl 8.6 gives the whole element for -subindices -inline
            // with no -all, and the subelement with -all. Tcl 9 gives the
            // subelement in both cases.
            v = if (subindices and (all or it.tcl9())) key else items[i];
        } else if (subindices) {
            v = try subPlace(it, items, @intCast(i), lead, path.?);
        }
        if (!all) return v;
        try out.append(it.alloc(), v);
    }
    if (bisect and match == .sorted) {
        if (!inl) return if (subindices) subPlace(it, items, if (best < 0) -@as(i64, @intCast(stride)) else best, lead, path.?) else .{ .int = best };
        if (best < 0) return Value.empty;
        const b: usize = @intCast(best);
        if (subindices and it.tcl9()) return searchKey(it, items, b + lead, path);
        return if (stride > 1) value.wrapList(it.alloc(), try it.alloc().dupe(Value, items[b .. b + stride])) else items[b];
    }
    if (all) return value.wrapList(it.alloc(), out.items);
    return if (inl) Value.empty else if (subindices) subPlace(it, items, -1, lead, path.?) else .{ .int = -1 };
}

pub fn cmdJoin(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2 and argv.len != 3) return it.wrongArgs("join list ?joinString?");
    const sep = if (argv.len == 3) try it.str(argv[2]) else " ";
    var out: std.ArrayList(u8) = .empty;
    for (try it.list(argv[1]), 0..) |v, i| {
        if (i > 0) try out.appendSlice(it.alloc(), sep);
        try out.appendSlice(it.alloc(), try it.str(v));
    }
    return .{ .str = out.items };
}

/// True when `v` is the word -grapheme. A form with the word has one
/// more argument than the plain form, so plain Tcl gives it an error.
pub fn isGrapheme(it: *Interp, v: Value) Error!bool {
    return std.mem.eql(u8, try it.str(v), "-grapheme");
}

/// The -grapheme forms of src/text/cmd.zig. A build with no module
/// ztcl::text has none of its code or tables, and the forms fail.
pub const text_cmd = if (@import("build_options").mod_text) @import("text/cmd.zig") else struct {
    fn no(it: *Interp) Error!Value {
        return it.fail("-grapheme needs the module ztcl::text in the build", .{});
    }
    pub fn length(it: *Interp, _: []const u8) Error!Value {
        return no(it);
    }
    pub fn index(it: *Interp, _: []const u8, _: Value) Error!Value {
        return no(it);
    }
    pub fn range(it: *Interp, _: []const u8, _: Value, _: Value) Error!Value {
        return no(it);
    }
    pub fn reverse(it: *Interp, _: []const u8) Error!Value {
        return no(it);
    }
    pub fn split(it: *Interp, _: []const u8, _: []const u8) Error!Value {
        return no(it);
    }
};

pub fn cmdSplit(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len == 4 and try isGrapheme(it, argv[3])) return text_cmd.split(it, try it.str(argv[1]), try it.str(argv[2]));
    if (argv.len != 2 and argv.len != 3) return it.wrongArgs("split string ?splitChars?");
    const s = try it.str(argv[1]);
    const seps = if (argv.len == 3) try it.str(argv[2]) else " \t\n\r";
    var out: std.ArrayList(Value) = .empty;
    const a = it.alloc();
    if (s.len == 0) return Value.empty;
    if (seps.len == 0) {
        // Each character is one element.
        var i: usize = 0;
        while (i < s.len) {
            const n = ucd.next(s, i).len;
            try out.append(a, .{ .str = s[i .. i + n] });
            i += n;
        }
    } else if (!isAscii(seps)) {
        // A split character above ASCII: compare whole characters.
        var start: usize = 0;
        var i: usize = 0;
        while (i < s.len) {
            const d = ucd.next(s, i);
            var j: usize = 0;
            const hit = while (j < seps.len) {
                const e = ucd.next(seps, j);
                if (e.len == d.len and std.mem.eql(u8, seps[j .. j + e.len], s[i .. i + d.len])) break true;
                j += e.len;
            } else false;
            if (hit) {
                try out.append(a, .{ .str = s[start..i] });
                start = i + d.len;
            }
            i += d.len;
        }
        try out.append(a, .{ .str = s[start..] });
    } else {
        // A set of the split bytes: a vector scan finds the next one, so
        // the work is linear in both lengths.
        const set: bytescan.Dyn = .of(seps);
        var start: usize = 0;
        while (true) {
            const i = set.find(s, start);
            if (i == s.len) break;
            try out.append(a, .{ .str = s[start..i] });
            start = i + 1;
        }
        try out.append(a, .{ .str = s[start..] });
    }
    return value.wrapList(a, out.items);
}

fn isAscii(s: []const u8) bool {
    return bytescan.none(comptime bytescan.Set.range(0x80, 0xff), s);
}

pub fn concat(it: *Interp, args: []const Value) Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (args) |v| {
        // One call of it.str: a second call can return another buffer.
        const raw = try it.str(v);
        var s = value.trimSpace(raw);
        if (s.len == 0) continue;
        // Tcl_Concat (generic/tclUtil.c): a space after a backslash at the
        // end stays, so one space is kept.
        const end = @intFromPtr(s.ptr) - @intFromPtr(raw.ptr) + s.len;
        if (s[s.len - 1] == '\\' and end < raw.len) s = raw[@intFromPtr(s.ptr) - @intFromPtr(raw.ptr) ..][0 .. s.len + 1];
        if (out.items.len > 0) try out.append(it.alloc(), ' ');
        try out.appendSlice(it.alloc(), s);
    }
    return out.items;
}

pub fn cmdConcat(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    return .{ .str = try concat(it, argv[1..]) };
}

test "the fast words end and end-N give the index of the full parse (#2487)" {
    const words = [_][]const u8{ "end", "end-1", "end-9", "end-10", "end-123456789", "end-0", "end-01", "end+1", "end-1x", "end-", "en", "end-1234567890", "3", " end" };
    for ([_]bool{ false, true }) |wide| {
        for (words) |w| {
            const fast = endIndex(w) orelse continue;
            const full = switch (scalar.parseIndex(w, wide)) {
                .word => |x| x,
                .bad => return error.TestUnexpectedResult,
            };
            try std.testing.expect(full.from_end);
            try std.testing.expectEqual(@as(i128, -fast), full.n);
        }
    }
    try std.testing.expect(endIndex("end-0") == null and endIndex("end+1") == null and endIndex("end-1234567890") == null);
}

test "lsearch compiles the -regexp pattern with no element to compare (ztcl#2599)" {
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    try std.testing.expectEqualStrings("cannot compile regular expression pattern: parentheses () not balanced", try it.str(try it.eval("catch {lsearch -regexp {} (} m; set m")));
}

test "lsearch checks a start past the end before the typed pattern (ztcl#2599)" {
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    try std.testing.expectEqualStrings("-1", try it.str(try it.eval("lsearch -integer -exact -start 5 {1 2} abc")));
}

test "lsearch -bisect with -glob or -regexp searches as tclsh" {
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const cases = [_][2][]const u8{
        // An -exact, -glob, or -regexp after -bisect is a plain search.
        .{ "lsearch -bisect -glob {a b c} b", "1" },
        .{ "lsearch -bisect -glob {a c e} b", "-1" },
        .{ "lsearch -bisect -glob {a b c} *", "0" },
        .{ "lsearch -bisect -regexp {a b c} b", "1" },
        .{ "lsearch -bisect -exact -nocase {a c e} b", "-1" },
        // A -glob or -regexp before -bisect keeps the search by halves.
        .{ "lsearch -glob -bisect {a c e} b", "0" },
        .{ "lsearch -bisect {a c e} b", "0" },
        // -bisect stays an error with -all or -not after -exact or -glob.
        .{ "catch {lsearch -bisect -glob -all {a b} a} m; set m", "-bisect is not compatible with -all or -not" },
        .{ "catch {lsearch -bisect -exact -not {a b} a} m; set m", "-bisect is not compatible with -all or -not" },
    };
    for (cases) |c| try std.testing.expectEqualStrings(c[1], try it.str(try it.eval(c[0])));
}

test "lsearch -regexp checks its pattern on an empty list" {
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try std.testing.expectEqualStrings(
        "couldn't compile regular expression pattern: parentheses () not balanced",
        try it.str(try it.eval("catch {lsearch -regexp {} \"(\"} r; set r")),
    );
}
