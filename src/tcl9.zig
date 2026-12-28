//! The commands and subcommands that exist in one Tcl release only.
//!
//! An interpreter follows Tcl 8.6 or Tcl 9.1 (`Interp.tcl`). A command
//! of 9.1 only (`lseq`, `lpop`, `lremove`, `ledit`, `lfilter`, the math
//! functions and commands of `math9.zig`, and the file commands
//! `readFile`, `writeFile`, and `foreachLine`) is in the command table
//! only while the interpreter follows 9.1: `apply` adds or removes it at
//! each change of the release. An ensemble command with a
//! subcommand of one release only calls `pick`, which matches a name or
//! a unique prefix among the subcommands of the release of the
//! interpreter, and gives the error message of Tcl with the names of that
//! release in alphabetical order.
//!
//! `lseq` makes the whole list. A series of doubles rounds each element
//! to the most digits after the decimal point of the arguments, so
//! `lseq 0 1 0.1` gives 0.3 and not 0.30000000000000004. The length of
//! such a series comes from the integer distance and step after a scale
//! by the same power of ten. This follows the behavior of tclsh 9.1.0;
//! `docs/references/tcl.md` lists it.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("interp/interp.zig");
const value = @import("value.zig");
const cmds = @import("cmds.zig");
const bigint = @import("bigint.zig");
const expr = @import("expr.zig");
const Value = value.Value;
const Interp = interp.Interp;
const Cmd = interp.Cmd;
const Error = interp.Error;

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

/// The subcommands of `Sub` that exist in one release only.
pub fn Only(comptime Sub: type) type {
    return struct {
        v8_6: []const Sub = &.{},
        v9_1: []const Sub = &.{},
        /// The start of the error message, before the quoted word.
        head: []const u8 = "unknown or ambiguous subcommand",
        /// The `errorCode` of the error, before the word as its last
        /// element. Null gives NONE.
        code: ?[]const u8 = null,
    };
}

/// The subcommand that `text` names, or that it is a unique prefix of,
/// among the subcommands of the release of `it`. The fields of `Sub`
/// must have the values 0, 1, 2, ... in order.
pub fn pick(it: *Interp, comptime Sub: type, text: []const u8, comptime only: Only(Sub)) Error!Sub {
    const names = comptime std.meta.fieldNames(Sub);
    const absent = comptime .{ mask(Sub, only.v9_1), mask(Sub, only.v8_6) };
    const off = if (it.tcl9()) absent[1] else absent[0];
    // A full name is the common case: one lookup in a table that the
    // compiler builds, in place of a compare with each name. A prefix
    // or an unknown word takes the scan of `pickName`.
    if (exact(names).get(text)) |i| {
        if (off & (@as(u64, 1) << @intCast(i)) == 0) return @fromBackingInt(@intCast(i));
    }
    const i = try pickName(it, names, off, text, only.head, only.code);
    return @fromBackingInt(@intCast(i));
}

/// The table of the full names of `names` to their index.
fn exact(comptime names: []const [:0]const u8) std.StaticStringMap(u8) {
    return comptime blk: {
        var kvs: [names.len]struct { []const u8, u8 } = undefined;
        for (names, 0..) |n, i| kvs[i] = .{ n, i };
        break :blk std.StaticStringMap(u8).initComptime(kvs);
    };
}

fn mask(comptime Sub: type, comptime subs: []const Sub) u64 {
    var m: u64 = 0;
    for (subs) |s| m |= @as(u64, 1) << @backingInt(s);
    return m;
}

/// The index of the name of `names` that `text` matches, among the names
/// with no bit in `absent`.
fn pickName(it: *Interp, names: []const [:0]const u8, absent: u64, text: []const u8, head: []const u8, code: ?[]const u8) Error!usize {
    var found: usize = 0;
    var hits: usize = 0;
    for (names, 0..) |name, i| {
        if (absent & (@as(u64, 1) << @intCast(i)) != 0) continue;
        if (eql(name, text)) return i;
        if (text.len > 0 and std.mem.startsWith(u8, name, text)) {
            found = i;
            hits += 1;
        }
    }
    if (hits == 1) return found;
    // The names of the release, in alphabetical order.
    const a = it.alloc();
    var list: std.ArrayList([]const u8) = .empty;
    for (names, 0..) |name, i| {
        if (absent & (@as(u64, 1) << @intCast(i)) == 0) try list.append(a, name);
    }
    // An insertion sort: a list of subcommands is short.
    const l = list.items;
    for (1..l.len) |i| {
        var j = i;
        while (j > 0 and std.mem.order(u8, l[j - 1], l[j]) == .gt) : (j -= 1) std.mem.swap([]const u8, &l[j - 1], &l[j]);
    }
    var msg: std.ArrayList(u8) = .empty;
    try msg.print(a, "{s} \"{s}\": must be ", .{ head, text });
    for (list.items, 0..) |n, i| {
        if (i > 0) try msg.appendSlice(a, if (i + 1 == list.items.len) (if (list.items.len > 2) ", or " else " or ") else ", ");
        try msg.appendSlice(a, n);
    }
    const c = code orelse return it.failCode("NONE", "{s}", .{msg.items});
    return it.failWord(c, text, "{s}", .{msg.items});
}

/// The compiler field of `tcl::build-info`: "zig-" and the version of
/// Zig in 4 digits, as Tcl gives "gcc-1303".
const compiler = std.fmt.comptimePrint("zig-{d:0>2}{d:0>2}", .{ @import("builtin").zig_version.major, @import("builtin").zig_version.minor });

/// The commit of `-Dcommit`, else the version of ztcl.
const build_commit = blk: {
    const bo = @import("build_options");
    if (@hasDecl(bo, "commit") and bo.commit.len > 0) break :blk "git-" ++ bo.commit;
    if (@hasDecl(bo, "version")) break :blk "ztcl-" ++ bo.version;
    break :blk "ztcl";
};

/// The fields of `tcl::build-info` that are not 0. The values agree with
/// `tcl::pkgconfig`: no debug build of Tcl, threads, and one program.
const build_fields = [_][2][]const u8{
    .{ "commit", build_commit },
    .{ "compiler", compiler },
    .{ "ilp32", if (@sizeOf(usize) == 4) "1" else "0" },
    .{ "static", "1" },
};

/// `tcl::build-info ?field?` of Tcl 9 (buildinfo.n): with no field, the
/// patch level, "+", the commit, and the tags of the build after dots;
/// with a field, its value, and "0" for each other name.
fn cmdBuildInfo(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len > 2) return it.wrongArgs("tcl::build-info ?option?");
    const level = (try it.getVarOpt("::tcl_patchLevel")) orelse Value{ .str = "9.1.0" };
    if (argv.len == 1) {
        const tags = if (@sizeOf(usize) == 4) ".ilp32.static" else ".static";
        return .{ .str = try std.fmt.allocPrint(it.alloc(), "{s}+{s}.{s}{s}", .{ try it.str(level), build_commit, compiler, tags }) };
    }
    const f = try it.str(argv[1]);
    if (std.mem.eql(u8, f, "patchlevel")) return level;
    if (std.mem.eql(u8, f, "version")) return (try it.getVarOpt("::tcl_version")) orelse Value{ .str = "9.1" };
    for (build_fields) |e| if (std.mem.eql(u8, f, e[0])) return .{ .str = e[1] };
    return .{ .str = "0" };
}

/// The commands of Tcl 9.1 that Tcl 8.6 does not have.
const Entry = @import("math9.zig").Entry;
const commands = [_]Entry{
    .{ .name = "lseq", .f = cmdLseq },
    .{ .name = "unicode", .f = @import("unorm.zig").cmdUnicode },
    .{ .name = "lpop", .f = cmdLpop },
    .{ .name = "lremove", .f = cmdLremove },
    .{ .name = "ledit", .f = cmdLedit },
    .{ .name = "lfilter", .f = cmds.cmdLfilter },
    .{ .name = "const", .f = cmdConst },
    .{ .name = "readFile", .f = fileProc(read_file) },
    .{ .name = "writeFile", .f = fileProc(write_file) },
    .{ .name = "foreachLine", .f = fileProc(foreach_line) },
    .{ .name = "tcl::build-info", .f = cmdBuildInfo },
} ++ @import("math9.zig").commands ++ (if (@import("features.zig").on("coroutine")) [_]Entry{
    .{ .name = "coroinject", .f = @import("coro.zig").cmdCoroInject },
    .{ .name = "coroprobe", .f = @import("coro.zig").cmdCoroProbe },
} else [_]Entry{});

/// Adds the commands of the release of `it` and removes the commands of
/// the other release. A command that a script made with the same name
/// stays.
pub fn apply(it: *Interp) std.mem.Allocator.Error!void {
    // `tcl::process` goes with `exec`. A target with no `exec`, such as
    // WebAssembly, has no `tcl::process`.
    if (comptime @import("features.zig").on("exec") and (@import("proc.zig").supported or @import("builtin").os.tag == .windows)) {
        if (it.commands.get("exec") != null or it.commands.get("tcl::process") != null) {
            const have = it.commands.get("tcl::process");
            if (it.tcl9()) {
                if (have == null) try it.register("tcl::process", @import("proc.zig").cmdProcess);
            } else if (have) |h| {
                if (h.impl == .native and h.impl.native == @import("proc.zig").cmdProcess) {
                    _ = it.commands.remove("tcl::process");
                    it.epoch += 1;
                }
            }
        }
    }
    // `timer` goes with `after`: it needs the capability `event`.
    if (it.commands.get("after") != null or it.commands.get("timer") != null) {
        const have = it.commands.get("timer");
        if (it.tcl9()) {
            if (have == null) try it.register("timer", @import("event.zig").cmdTimer);
        } else if (have) |h| {
            if (h.impl == .native and h.impl.native == @import("event.zig").cmdTimer) {
                _ = it.commands.remove("timer");
                it.epoch += 1;
            }
        }
    }
    if (comptime @import("features.zig").on("oo")) try @import("oo.zig").applyVersion(it);
    for (commands) |c| {
        const have = it.commands.get(c.name);
        if (it.tcl9()) {
            if (have == null) try it.register(c.name, c.f);
        } else if (have) |h| {
            if (h.impl == .native and h.impl.native == c.f) {
                _ = it.commands.remove(c.name);
                it.epoch += 1;
            }
        }
    }
}

/// The file commands of Tcl 9.1 (TIP 670): `readFile`, `writeFile`, and
/// `foreachLine`. In tclsh they are procs of Tcl. Here each one is a
/// command that checks the count of its arguments and then runs its body,
/// which is Tcl text, with `apply`: a new interpreter makes no proc and
/// uses no compute unit for them, and `apply` keeps the bytecode of the
/// body after the first call. `upvar 1` and `uplevel 1` of a body reach
/// the caller of the command. The bodies call `open`, which exists only
/// with the capabilities `channels` and `file`: with no such capability a
/// call gives `invalid command name "open"`. The mode is `text` or
/// `binary`, or a prefix of one of them.
const FileProc = struct { usage: []const u8, min: usize, max: usize, lambda: []const u8 };
const mode_check =
    \\    if {$mode eq ""} {
    \\        return -code error -errorcode [list TCL LOOKUP MODE $mode] "ambiguous mode \"\": must be binary or text"
    \\    } elseif {[string first $mode text] == 0} {
    \\        set binary 0
    \\    } elseif {[string first $mode binary] == 0} {
    \\        set binary 1
    \\    } else {
    \\        return -code error -errorcode [list TCL LOOKUP MODE $mode] "bad mode \"$mode\": must be binary or text"
    \\    }
    \\
;
const read_file: FileProc = .{ .usage = "readFile filename ?mode?", .min = 1, .max = 2, .lambda = "{filename {mode text}} {\n" ++ mode_check ++
    \\    set f [open $filename [expr {$binary ? "rb" : "r"}]]
    \\    try {
    \\        return [read $f]
    \\    } finally {
    \\        close $f
    \\    }
    \\} ::
};
const write_file: FileProc = .{ .usage = "writeFile filename ?mode? data", .min = 2, .max = 3, .lambda = "{args} {\n" ++
    \\    if {[llength $args] == 2} {
    \\        lassign $args filename data
    \\        set mode text
    \\    } else {
    \\        lassign $args filename mode data
    \\    }
    \\
++ mode_check ++
    \\    set f [open $filename [expr {$binary ? "wb" : "w"}]]
    \\    try {
    \\        puts -nonewline $f $data
    \\    } finally {
    \\        close $f
    \\    }
    \\    return
    \\} ::
};
const foreach_line: FileProc = .{ .usage = "foreachLine varName filename body", .min = 3, .max = 3, .lambda = "{varName filename body} {\n" ++
    \\    upvar 1 $varName line
    \\    set f [open $filename r]
    \\    try {
    \\        while {[gets $f line] >= 0} {
    \\            uplevel 1 $body
    \\        }
    \\    } on return {msg opt} {
    \\        dict incr opt -level
    \\        return -options $opt $msg
    \\    } finally {
    \\        close $f
    \\    }
    \\    return
    \\} ::
};

fn fileProc(comptime p: FileProc) interp.NativeFn {
    return struct {
        fn f(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
            if (argv.len - 1 < p.min or argv.len - 1 > p.max) return it.wrongArgs(p.usage);
            const words = try it.alloc().alloc(Value, argv.len + 1);
            words[0] = .{ .str = "::apply" };
            words[1] = .{ .str = p.lambda };
            @memcpy(words[2..], argv[1..]);
            return it.evalWords(words);
        }
    }.f;
}

/// `const varName value` (TIP 677): sets the variable and makes it a
/// constant. A later write or `unset` is an error. A `const` of a
/// constant changes no value and gives no error. The write runs the
/// write traces, and a trace that fails leaves the variable as it was.
fn cmdConst(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 3) return it.wrongArgs("const varName value");
    const full = try it.str(argv[1]);
    const name, const idx = Interp.splitName(full);
    const elem = "can't make constant \"{s}\": name refers to an element in an array";
    if (idx != null) return it.failCode("TCL LOOKUP CONST", elem, .{full});
    if (try it.findVar(it.frame, name, false)) |first| {
        var cell = first;
        while (cell.v == .link) cell = cell.v.link;
        switch (cell.v) {
            .elem => return it.failCode("TCL LOOKUP CONST", elem, .{full}),
            .arr => return it.failCode("TCL LOOKUP CONST", "can't make constant \"{s}\": variable is array", .{full}),
            .traced => |t| {
                if (t.inner == .arr) return it.failCode("TCL LOOKUP CONST", "can't make constant \"{s}\": variable is array", .{full});
                if (t.constant and t.inner == .val) return Value.empty;
                if (t.inner == .val) return it.failCode("TCL LOOKUP CONST", "can't make constant \"{s}\": variable already exists", .{full});
            },
            .val, .owned => return it.failCode("TCL LOOKUP CONST", "can't make constant \"{s}\": variable already exists", .{full}),
            else => {},
        }
    } else if (std.mem.indexOf(u8, name, "::") != null and !it.parentNsExists(name)) {
        return it.fail("can't const \"{s}\": parent namespace doesn't exist", .{full});
    }
    try it.setVar(full, argv[2]);
    try @import("trace.zig").makeConstant(it, full);
    return Value.empty;
}

fn outOfRange(it: *Interp, v: Value) Error {
    return it.failCode("TCL VALUE INDEX OUTOFRANGE", "index \"{s}\" out of range", .{try it.str(v)});
}

/// The most elements of a list that `lseq` makes, as for `lrepeat`.
const max_items = 1 << 24;

fn number(it: *Interp, v: Value) Error!Value {
    const n = v.asNumber() orelse return it.failCode("TCL VALUE NUMBER", "expected number but got {s}", .{try it.gotText(v)});
    // An integer beyond 64 bits is no value for a series (bignums are
    // not supported).
    if (v != .int) {
        const s = try it.str(v);
        if (value.parseIntStrict(s) == null and bigint.isIntegerText(s)) return it.failCode("ARITH IOVERFLOW {integer value too large to represent}", "integer value too large to represent", .{});
    }
    return n;
}

/// A count of `lseq`: an integer, or a double with an integer value.
fn countNumber(it: *Interp, v: Value) Error!Value {
    const n = try number(it, v);
    if (n == .double) {
        const d = n.double;
        if (std.math.isNan(d) or std.math.isInf(d) or @trunc(d) != d or @abs(d) >= 9.2e18) return it.failCode("TCL VALUE INTEGER", "expected integer but got {s}", .{try it.gotText(v)});
        return .{ .int = @intFromFloat(d) };
    }
    return n;
}

/// The count of digits after the decimal point of a double argument
/// in decimal form. Zero for an integer and for exponent form.
fn decimals(it: *Interp, v: Value, n: Value) Error!u32 {
    if (n != .double) return 0;
    const s = try it.str(v);
    if (std.mem.indexOfAny(u8, s, "eE") != null) return 0;
    const dot = std.mem.indexOfScalar(u8, s, '.') orelse return 0;
    return @intCast(@min(value.trimSpace(s[dot + 1 ..]).len, 17));
}

fn asF64(n: Value) f64 {
    return switch (n) {
        .int => |i| @floatFromInt(i),
        .double => |d| d,
        else => unreachable,
    };
}

/// The powers of ten up to the most decimal places of `decimals`.
const pow10 = blk: {
    var t: [18]f64 = undefined;
    var x: f64 = 1;
    for (&t) |*v| {
        v.* = x;
        x *= 10;
    }
    break :blk t;
};

fn round(d: f64, scale: f64) f64 {
    if (scale == 1) return d;
    return @round(d * scale) / scale;
}

/// An operation of `lseq`.
const LseqKw = enum { dots, to, count, by };

/// The operation of `lseq` that a word names, or a unique prefix of it.
fn lseqOp(t: []const u8) ?LseqKw {
    const names = [_][]const u8{ "..", "to", "count", "by" };
    var found: ?usize = null;
    for (names, 0..) |n, i| {
        if (eql(t, n)) return @fromBackingInt(@intCast(i));
        if (t.len > 0 and std.mem.startsWith(u8, n, t)) {
            if (found != null) return null;
            found = i;
        }
    }
    return if (found) |i| @fromBackingInt(@intCast(i)) else null;
}

/// lseq n | lseq start ?to|..? end ??by? step? | lseq start count n ??by? step?
fn cmdLseq(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    const usage = "lseq n ??op? n ??by? n??";
    const w = argv[1..];
    // Tcl: tclCmdIL.c, Tcl_LseqObjCmd and SequenceIdentifyArgument. Each
    // argument is a number (1) or an operation (2), and the digits make a
    // key. A number is not allowed where only an operation and two more
    // arguments can follow.
    if (w.len == 0 or w.len > 5) return it.wrongArgs(usage);
    const Op = enum { to, count };
    var kws: [5]LseqKw = undefined;
    var key: u32 = 0;
    var allow_num = true;
    var allow_kw = false;
    var nums: i32 = 3;
    for (w, 0..) |arg, i| {
        key *= 10;
        if (allow_num and arg.asNumber() != null) {
            nums -= 1;
            key += 1;
            allow_kw = true;
            allow_num = nums != 1 or w.len - 1 - i != 2;
            continue;
        }
        const t = try it.str(arg);
        const kw: ?LseqKw = if (allow_kw) lseqOp(t) else null;
        if (kw) |k| {
            if (i == w.len - 1) return it.fail("missing \"{s}\" value.", .{t});
            kws[i] = k;
            key += 2;
            allow_num = true;
            allow_kw = false;
            continue;
        }
        if (!allow_num) return it.failWords(&.{ "TCL", "LOOKUP", "INDEX", "operation", t }, "{s} operation \"{s}\": must be .., to, count, or by", .{ if (t.len == 0) "ambiguous" else "bad", t });
        _ = try number(it, arg);
    }
    var op: Op = .to;
    var start_v: Value = .{ .int = 0 };
    var end_v: Value = undefined;
    var step_v: ?Value = null;
    switch (key) {
        1 => {
            op = .count;
            end_v = w[0];
            step_v = .{ .int = 1 };
        },
        11, 111 => {
            start_v = w[0];
            end_v = w[1];
            if (key == 111) step_v = w[2];
        },
        121, 1211 => switch (kws[1]) {
            .dots, .to, .count => {
                start_v = w[0];
                end_v = w[2];
                if (kws[1] == .count) op = .count;
                if (key == 1211) step_v = w[3] else if (op == .count) step_v = .{ .int = 1 };
            },
            .by => {
                if (key == 1211) return it.wrongArgs(usage);
                op = .count;
                end_v = w[0];
                step_v = w[2];
            },
        },
        1121 => {
            if (kws[2] != .by) return it.wrongArgs(usage);
            start_v = w[0];
            end_v = w[1];
            step_v = w[3];
        },
        12121 => {
            if (kws[3] != .by or kws[1] == .by) return it.wrongArgs(usage);
            start_v = w[0];
            end_v = w[2];
            step_v = w[4];
            if (kws[1] == .count) op = .count;
        },
        else => return it.wrongArgs(usage),
    }
    const start = try number(it, start_v);
    const end = if (op == .count) try countNumber(it, end_v) else try number(it, end_v);
    const step = if (step_v) |s| try number(it, s) else null;
    const all_int = start == .int and end == .int and (step == null or step.? == .int);
    // Tcl 9.1 stops a series with a NaN, or with an infinite step that
    // has no length (lseq-4.21.4, lseq-4.21.5).
    if (op == .to and end == .double and std.math.isNan(end.double)) return it.failCode("ARITH DOMAIN", "cannot use non-numeric floating-point value \"NaN\" to estimate length of arith-series", .{});
    if (start == .double and std.math.isNan(start.double)) return expr.domainError(it);
    if (step) |sv| if (sv == .double) {
        const d = sv.double;
        if (std.math.isNan(d) or (op == .to and std.math.isInf(d))) return expr.domainError(it);
        if (op == .count and start == .double and std.math.isInf(start.double) and std.math.isInf(d) and (start.double < 0) != (d < 0)) return expr.domainError(it);
    };
    if (op == .count) {
        // NaN and a count below 1 give no element. A long series makes
        // no item (#2519).
        const n: i64 = end.int;
        const st = step orelse Value{ .int = 1 };
        const cnt_int = start == .int and (step == null or step.? == .int);
        return series(it, start, st, if (n < 0) 0 else n, cnt_int, try precision(it, start_v, start, step_v, st, null, null));
    }
    if (all_int) {
        const s0 = start.int;
        const s1 = end.int;
        const st = if (step) |s| s.int else if (s1 >= s0) @as(i64, 1) else -1;
        var len: i64 = 0;
        if (st == 0) {
            len = 1;
        } else if (!((st < 0 and s1 > s0) or (st > 0 and s1 < s0))) {
            // In 128 bits: the distance of two 64-bit integers does not
            // fit in 64 bits, and the smallest integer divided by -1
            // does not either. A length of more than 64 bits is above the
            // limit of a list.
            const count = @divTrunc(@as(i128, s1) - s0, st) + 1;
            if (count > std.math.maxInt(i64)) return tooLong(it);
            len = @intCast(count);
        }
        return series(it, start, .{ .int = st }, len, true, 0);
    }
    const d0 = asF64(start);
    const d1 = asF64(end);
    const st: f64 = if (step) |s| asF64(s) else if (d1 >= d0) 1 else -1;
    const p = try precision(it, start_v, start, step_v, if (step) |s| s else Value{ .double = st }, end_v, end);
    var len: i64 = 1;
    if (st != 0) {
        const scale = pow10[p];
        const dist = (d1 - d0) * scale;
        const sst = st * scale;
        const wide: f64 = @floatFromInt(std.math.maxInt(i64));
        const idist: i64 = if (@abs(dist) < wide) @intFromFloat(if (dist < 0) dist - 0.5 else dist + 0.5) else 0;
        const istep: i64 = if (@abs(sst) < wide) @intFromFloat(if (sst < 0) sst - 0.5 else sst + 0.5) else 0;
        // Tcl: tclArithSeries.c, ArithSeriesLenDbl has no check of the
        // direction: a distance of less than one step against the step
        // still gives one element, as `lseq 1 to 0.5 by 1` does.
        if (istep != 0 and @abs(dist) < wide) {
            len = @max(@divTrunc(idist, istep) + 1, 0);
        } else {
            const f = dist / sst + 1;
            // An infinite start and end give a NaN distance: above the
            // limit of a list, as in Tcl (lseq-4.21.1).
            if (std.math.isNan(f) or f >= 0x1p63) return tooLong(it);
            len = if (f <= 0) 1 else @intFromFloat(f);
        }
    }
    return series(it, start, .{ .double = st }, len, false, p);
}

fn precision(it: *Interp, sv: Value, s: Value, stv: ?Value, st: Value, ev: ?Value, e: ?Value) Error!u32 {
    var p = try decimals(it, sv, s);
    if (stv) |x| p = @max(p, try decimals(it, x, st));
    if (ev) |x| p = @max(p, try decimals(it, x, e.?));
    return p;
}

fn tooLong(it: *Interp) Error {
    return it.failCode("TCL MEMORY", "max length of a Tcl list exceeded", .{});
}

const lazy_min = value.Series.lazy_min;

fn series(it: *Interp, start: Value, step: Value, len: i64, all_int: bool, p: u32) Error!Value {
    if (len <= 0) return Value.empty;
    if (all_int) {
        // The last element must fit in 64 bits.
        const last = @as(i128, start.int) + (@as(i128, len) - 1) * @as(i128, step.int);
        if (last > std.math.maxInt(i64) or last < std.math.minInt(i64)) return it.fail("invalid arithmetic series parameter values", .{});
    }
    if (len > lazy_min) {
        const sr = try it.alloc().create(value.Series);
        sr.* = .{ .all_int = all_int, .len = @intCast(len) };
        if (all_int) {
            sr.int_start = start.int;
            sr.int_step = step.int;
        } else {
            sr.d0 = asF64(start);
            sr.st = asF64(step);
            sr.scale = pow10[p];
        }
        return .{ .series = sr };
    }
    const n: usize = @intCast(len);
    try cmds.chargeEntries(it, n);
    const out = try it.alloc().alloc(Value, n);
    if (all_int) {
        for (out, 0..) |*o, k| o.* = .{ .int = start.int +% @as(i64, @intCast(k)) *% step.int };
    } else {
        const scale = pow10[p];
        const d0 = asF64(start);
        const st = asF64(step);
        // The first element is the start itself, also for an infinite step.
        for (out, 0..) |*o, k| o.* = .{ .double = if (k == 0) round(d0, scale) else round(d0 + @as(f64, @floatFromInt(k)) * st, scale) };
    }
    return value.wrapList(it.alloc(), out);
}

/// The list `v` with the element at the index path `path` taken out, and
/// that element.
fn popPath(it: *Interp, v: Value, path: []const Value) Error![2]Value {
    const items = try it.list(v);
    const i = try cmds.index(it, path[0], items.len);
    if (i < 0 or i >= @as(i64, @intCast(items.len))) return outOfRange(it, path[0]);
    const at: usize = @intCast(i);
    const a = it.alloc();
    if (path.len == 1) {
        const rest = try std.mem.concat(a, Value, &.{ items[0..at], items[at + 1 ..] });
        return .{ items[at], try value.wrapList(a, rest) };
    }
    const inner = try popPath(it, items[at], path[1..]);
    const copy = try a.dupe(Value, items);
    copy[at] = inner[1];
    return .{ inner[0], try value.wrapList(a, copy) };
}

/// lpop listVar ?index ...?
fn cmdLpop(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("lpop listvar ?index?");
    const name = try it.str(argv[1]);
    const cur = try it.getVar(name);
    var path: []const Value = argv[2..];
    const end = [1]Value{.{ .str = "end" }};
    if (path.len == 0) path = &end;
    // Tcl 9.1 reads each index word alone (TclLindexFlat), so `{1 0}` is
    // one bad index.
    const r = try popPath(it, cur, path);
    try it.setVar(name, r[1]);
    return r[0];
}

/// lremove list ?index ...?
fn cmdLremove(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("lremove list ?index ...?");
    const items = try it.list(argv[1]);
    if (argv.len == 2) return argv[1];
    const a = it.alloc();
    const drop = try a.alloc(bool, items.len);
    @memset(drop, false);
    for (argv[2..]) |iv| {
        const i = try cmds.index(it, iv, items.len);
        if (i >= 0 and i < @as(i64, @intCast(items.len))) drop[@intCast(i)] = true;
    }
    var out: std.ArrayList(Value) = .empty;
    for (items, drop) |x, d| if (!d) try out.append(a, x);
    return value.wrapList(a, out.items);
}

/// ledit listVar first last ?element ...?
fn cmdLedit(it: *Interp, argv: []const Value, cmd: ?*Cmd) Error!Value {
    if (argv.len < 4) return it.wrongArgs("ledit listVar first last ?element ...?");
    const name = try it.str(argv[1]);
    const words = try it.alloc().dupe(Value, argv);
    words[1] = try it.getVar(name);
    return it.setVarResult(name, try cmds.cmdLreplace(it, words, cmd));
}

/// A hint for an error of Tcl 8.6 mode whose script uses a form of Tcl
/// 9.1, or null. The `ztcl` program prints it after the error, so the
/// message stays the message of tclsh 8.6.16.
pub fn hint86(a: std.mem.Allocator, msg: []const u8) std.mem.Allocator.Error!?[]const u8 {
    const run = ": run with --tcl 9.1 (or interp create -tcl 9.1)";
    if (quoted(msg, "invalid bareword \"")) |w| {
        if (eqlAny(w, &.{ "lt", "le", "gt", "ge" })) return try std.fmt.allocPrint(a, "the string order operator \"{s}\" needs Tcl 9{s}", .{ w, run });
        if (w.len > 2 and w[0] == '0' and (w[1] == 'd' or w[1] == 'D') and separated(w[2..])) return try std.fmt.allocPrint(a, "the 0d prefix of \"{s}\" needs Tcl 9{s}", .{ w, run });
        if (std.mem.indexOfScalar(u8, w, '_') != null and separated(w)) return try std.fmt.allocPrint(a, "digit separators in \"{s}\" need Tcl 9{s}", .{ w, run });
        return null;
    }
    if (std.mem.startsWith(u8, msg, "invalid character \"#\"\nin expression ")) return try std.fmt.allocPrint(a, "a comment in an expression needs Tcl 9{s}", .{run});
    if (quoted(msg, "invalid command name \"")) |w| {
        for (commands) |c| if (std.mem.eql(u8, c.name, w)) return try std.fmt.allocPrint(a, "the command \"{s}\" needs Tcl 9{s}", .{ w, run });
    }
    return null;
}

/// The word in quotes after `head` at the start of `msg`.
fn quoted(msg: []const u8, head: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, msg, head)) return null;
    const rest = msg[head.len..];
    const end = std.mem.indexOfScalar(u8, rest, '"') orelse return null;
    return rest[0..end];
}

fn eqlAny(w: []const u8, words: []const []const u8) bool {
    for (words) |x| if (std.mem.eql(u8, w, x)) return true;
    return false;
}

/// True for digits with single `_` between them, such as `100_000`.
fn separated(w: []const u8) bool {
    if (w.len == 0 or !std.ascii.isDigit(w[0]) or !std.ascii.isDigit(w[w.len - 1])) return false;
    var prev_us = false;
    for (w) |ch| {
        if (ch == '_') {
            if (prev_us) return false;
            prev_us = true;
        } else if (std.ascii.isDigit(ch)) {
            prev_us = false;
        } else return false;
    }
    return true;
}

test "hint86 names the form of Tcl 9.1 of an error in 8.6 mode" {
    const a = std.testing.allocator;
    const cases = [_][2][]const u8{
        .{ "invalid bareword \"100_000_000\"\nin expression \"$i < 100_000_000\";\nshould be ...", "digit separators in \"100_000_000\" need Tcl 9: run with --tcl 9.1 (or interp create -tcl 9.1)" },
        .{ "invalid bareword \"0d10\"\nin expression \"0d10\";", "the 0d prefix of \"0d10\" needs Tcl 9: run with --tcl 9.1 (or interp create -tcl 9.1)" },
        .{ "invalid bareword \"lt\"\nin expression \"\"a\" lt \"b\"\";", "the string order operator \"lt\" needs Tcl 9: run with --tcl 9.1 (or interp create -tcl 9.1)" },
        .{ "invalid character \"#\"\nin expression \"1 # c\n\"", "a comment in an expression needs Tcl 9: run with --tcl 9.1 (or interp create -tcl 9.1)" },
        .{ "invalid command name \"lpop\"", "the command \"lpop\" needs Tcl 9: run with --tcl 9.1 (or interp create -tcl 9.1)" },
    };
    for (cases) |c| {
        const h = (try hint86(a, c[0])).?;
        defer a.free(h);
        try std.testing.expectEqualStrings(c[1], h);
    }
    for ([_][]const u8{ "invalid bareword \"abc\"\nin expression", "invalid bareword \"1__0\"", "invalid command name \"nope\"", "boom" }) |m| {
        try std.testing.expect((try hint86(a, m)) == null);
    }
}
