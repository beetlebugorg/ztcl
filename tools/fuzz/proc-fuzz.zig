//! The differential fuzzer of random procs (ztcl#1603).
//!
//!   zig build proc-fuzz -- [--seconds N] [--seed N] [--tclsh PATH]
//!                          [--no-tclsh] [--no-aot] [--keep-going]
//!                          [--guard-free] [--tcl 8.6|9.1]
//!
//! A seeded generator makes small Tcl programs that always end: a proc
//! `main` and at most two helper procs in the namespace `::fz`. The
//! statements use `expr` with the edges of the integer, bignum, and
//! double types, lists, dicts, strings, `if`, `switch`, loops with a
//! fixed count, `foreach`, `dict for`, `lmap`, `break`, `continue`,
//! `catch`, `try`, `upvar`, `error`, `throw`, and `return -code`. The
//! generator lets a value grow only by a bounded amount in a loop, so
//! no program makes a huge bignum, string, or list.
//!
//! Each program runs in a new interpreter in each of these modes:
//!
//! 1. the interpreter (the JIT off), the reference;
//! 2. the JIT at threshold 0 with tier 1 only;
//! 3. the JIT at threshold 0 with tier 2 at a loop count of 2.
//!
//! In modes 2 and 3 a hook of the JIT makes the AOT code of each tier 1
//! function (`jit/aot.zig`) and compares its bytes with the bytes of the
//! JIT, as `--jit-aot-check` of the `ztcl` program does. The same bytes run the
//! same way, so this compares the AOT code with the interpreter.
//!
//! The record of a run is the return code of `main`, its result or error
//! message, and its `-errorcode`. The three modes must give the same
//! record, the same compute units, and the same memory count (rule 10 of
//! AGENTS.md). The collector is off, as in `tools/jit/jit-diff.tcl`.
//!
//! When a tclsh is present (`tclsh9.1` on the PATH, or `--tclsh PATH`),
//! the tool runs the programs in batches of 100 in one tclsh process and
//! compares its record with the record of the interpreter. The version
//! of that tclsh (`info tclversion`) sets the version of the ztcl
//! interpreters. With no tclsh, `--tcl 8.6` (the default) or `--tcl 9.1`
//! sets it. A program that reaches the compute limit or the memory
//! limit in ztcl does not go to tclsh. The tool also leaves out the
//! known differences of docs/ (`Judge`).
//!
//! For each difference the tool shrinks the program: it removes one
//! statement at a time, or puts the statements of one block of a
//! statement in its place, and keeps each change that keeps the same kind
//! of difference. Then it prints the smallest program as a test script
//! (in the form of `tests/jit/`) and writes it to
//! `zig-out/proc-fuzz/fail-N.tcl`. The run stops at the first difference
//! with exit code 1, or with `--keep-going` collects them all.
//!
//! `--guard-free` is the hook of ztcl#1602 stage C: it is to run each
//! proc and a copy of it with no guards against each other. The build
//! has no guard-free copy yet, so the flag prints a note and changes
//! nothing.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tcl = @import("ztcl");
const Io = std.Io;
const Allocator = std.mem.Allocator;

// ---- The program tree ----

/// A part of a statement: text, or a block of statements in braces.
const Part = union(enum) {
    text: []const u8,
    block: []const Node,
};

/// One statement (or one proc at the top level).
const Node = struct {
    parts: []const Part,
};

fn render(out: *std.ArrayList(u8), a: Allocator, nodes: []const Node, indent: usize) Allocator.Error!void {
    for (nodes) |n| {
        try out.appendNTimes(a, ' ', indent * 4);
        for (n.parts) |p| switch (p) {
            .text => |t| try out.appendSlice(a, t),
            .block => |b| {
                try out.append(a, '\n');
                try render(out, a, b, indent + 1);
                try out.appendNTimes(a, ' ', indent * 4);
            },
        };
        try out.append(a, '\n');
    }
}

fn countNodes(nodes: []const Node) usize {
    var n: usize = 0;
    for (nodes) |x| {
        n += 1;
        for (x.parts) |p| switch (p) {
            .block => |b| n += countNodes(b),
            .text => {},
        };
    }
    return n;
}

const Op = union(enum) {
    delete,
    /// Put the statements of block `j` of the node in its place.
    hoist: usize,
};

/// A copy of `nodes` with `op` on the node at pre-order index `target`.
/// `done` is set when the op applied.
fn xform(a: Allocator, nodes: []const Node, target: usize, counter: *usize, op: Op, done: *bool) Allocator.Error![]const Node {
    var out: std.ArrayList(Node) = .empty;
    for (nodes) |n| {
        const idx = counter.*;
        counter.* += 1;
        if (idx == target) {
            switch (op) {
                .delete => {
                    done.* = true;
                    skipKids(n, counter);
                    continue;
                },
                .hoist => |j| {
                    var k: usize = 0;
                    var found: ?[]const Node = null;
                    for (n.parts) |p| switch (p) {
                        .block => |b| {
                            if (k == j) found = b;
                            k += 1;
                        },
                        .text => {},
                    };
                    if (found) |b| {
                        done.* = true;
                        skipKids(n, counter);
                        try out.appendSlice(a, b);
                        continue;
                    }
                },
            }
        }
        var parts = try a.alloc(Part, n.parts.len);
        for (n.parts, 0..) |p, i| parts[i] = switch (p) {
            .text => p,
            .block => |b| .{ .block = try xform(a, b, target, counter, op, done) },
        };
        try out.append(a, .{ .parts = parts });
    }
    return out.items;
}

fn skipKids(n: Node, counter: *usize) void {
    for (n.parts) |p| switch (p) {
        .block => |b| counter.* += countNodes(b),
        .text => {},
    };
}

/// The count of blocks of the node at pre-order index `target`. A proc
/// at the top level gives 0: its body stays in the proc.
fn blockCount(nodes: []const Node, target: usize) usize {
    var top: usize = 0;
    for (nodes) |n| {
        if (top == target) return 0;
        top += 1;
        for (n.parts) |p| switch (p) {
            .block => |b| top += countNodes(b),
            .text => {},
        };
    }
    var c: usize = 0;
    return blockCountAt(nodes, target, &c) orelse 0;
}

fn blockCountAt(nodes: []const Node, target: usize, counter: *usize) ?usize {
    for (nodes) |n| {
        const idx = counter.*;
        counter.* += 1;
        var k: usize = 0;
        for (n.parts) |p| switch (p) {
            .block => k += 1,
            .text => {},
        };
        if (idx == target) return k;
        for (n.parts) |p| switch (p) {
            .block => |b| if (blockCountAt(b, target, counter)) |r| return r,
            .text => {},
        };
    }
    return null;
}

// ---- The generator ----

const int_lits = [_][]const u8{
    "0",                    "1",                     "-1",                  "2",                   "3",                    "7",                    "10",
    "100",                  "255",                   "256",                 "65535",               "2147483647",           "2147483648",           "-2147483648",
    "4294967295",           "4294967296",            "9223372036854775807", "9223372036854775808", "-9223372036854775808", "-9223372036854775809", "18446744073709551615",
    "18446744073709551616", "-18446744073709551616", "0x7f",                "0b101",               "0o17",                 "36893488147419103232",
};
const dbl_lits = [_][]const u8{ "1.5", "-0.0", "0.1", "1e10", "1e300", "-1e-300", "2.5e-8", "0.0", "3.0", "-2.5", "1e308", "4.9e-324" };
const small_lits = [_][]const u8{ "0", "1", "2", "3", "-1", "-2", "5", "10", "1000" };
const str_lits = [_][]const u8{ "\"\"", "abc", "\"a b\"", "-5", "12", "\" 7 \"", "0x1f", "1e3", "true", "\"\u{e9}t\u{e9}\"", "x,y,z", "007", "\"{}\"", "0o17", "9223372036854775808", "1.5", "aBc" };
const list_lits = [_][]const u8{ "{}", "{1 2 3}", "{a {b c} d}", "{3 -1 2 10}", "{1.5 2 x}", "{k1 1 k2 2}", "{9223372036854775807 1}" };
const dict_lits = [_][]const u8{ "{}", "{k1 1 k2 abc}", "{a {1 2}}", "{k1 1}", "{k1}", "{k2 9223372036854775807 k1 -3}" };
const keys = [_][]const u8{ "k1", "k2", "a", "zz" };
const idx_lits = [_][]const u8{ "0", "1", "2", "end", "end-1", "-1", "end+1", "1+1", "end-5" };
const scalars = [_][]const u8{ "a", "b", "c" };

const Gen = struct {
    r: std.Random,
    a: Allocator,
    /// The nesting of loops. A helper counts as a loop: a loop can call it.
    loops: u32 = 0,
    in_helper: bool = false,
    /// The next number of a loop variable.
    lv: u32 = 0,
    act: [8][]const u8 = undefined,
    nact: usize = 0,
    /// The names of the helpers with params `a {b 3}`, and of the upvar helper.
    helpers: []const []const u8 = &.{},
    up_helper: bool = false,

    fn chance(g: *Gen, n: usize) bool {
        return g.r.uintLessThan(usize, n) == 0;
    }

    fn pick(g: *Gen, items: []const []const u8) []const u8 {
        return items[g.r.uintLessThan(usize, items.len)];
    }

    fn print(g: *Gen, comptime fmt: []const u8, args: anytype) []const u8 {
        return std.fmt.allocPrint(g.a, fmt, args) catch @panic("out of memory");
    }

    fn inLoop(g: *Gen) bool {
        return g.loops > 0 or g.in_helper;
    }

    fn leaf(g: *Gen) []const u8 {
        return switch (g.r.uintLessThan(usize, 20)) {
            0...6 => g.pick(&int_lits),
            7, 8 => g.pick(&dbl_lits),
            9...13 => g.print("${s}", .{g.pick(&scalars)}),
            14 => "$f",
            15 => if (g.nact > 0) g.print("${s}", .{g.act[g.r.uintLessThan(usize, g.nact)]}) else "$a",
            16 => "[llength $L]",
            17 => "[string length $s]",
            18 => "[dict size $D]",
            else => g.pick(&.{ "$s", "[lindex $L 0]", "[string index $s 0]" }),
        };
    }

    /// An expression in the syntax of `expr`.
    fn expr(g: *Gen, depth: u32) []const u8 {
        if (depth == 0 or g.chance(4)) return g.leaf();
        const d = depth - 1;
        return switch (g.r.uintLessThan(usize, 16)) {
            0...5 => blk: {
                const ops = [_][]const u8{ "+", "-", "*", "/", "%", "&", "|", "^", "<", "<=", ">", ">=", "==", "!=", "&&", "||", "eq", "ne", "in" };
                const op = g.pick(&ops);
                if (std.mem.eql(u8, op, "in")) break :blk g.print("({s} in $L)", .{g.expr(d)});
                // A product of two values only outside a loop: in a loop it
                // could double the size of a bignum on each pass.
                const rhs = if (std.mem.eql(u8, op, "*") and g.inLoop()) g.pick(&small_lits) else g.expr(d);
                break :blk g.print("({s} {s} {s})", .{ g.expr(d), op, rhs });
            },
            6 => g.print("({s} % 37) ** {s}", .{ g.expr(d), g.pick(&.{ "0", "1", "2", "3", "5", "-1", "-2", "2.0" }) }),
            7 => g.print("({s} {s} {s})", .{ g.expr(d), g.pick(&.{ "<<", ">>" }), g.pick(&.{ "0", "1", "7", "31", "32", "63", "64", "65", "100", "-1" }) }),
            8 => g.print("{s}({s})", .{ g.pick(&.{ "-", "~", "!", "+" }), g.expr(d) }),
            9, 10 => g.print("{s}({s})", .{ g.pick(&.{ "abs", "int", "wide", "double", "entier", "round", "isqrt", "sqrt", "floor", "ceil", "exp", "bool" }), g.expr(d) }),
            11 => g.print("{s}({s}, {s})", .{ g.pick(&.{ "min", "max", "fmod", "hypot", "atan2" }), g.expr(d), g.expr(d) }),
            12 => g.print("({s} ? {s} : {s})", .{ g.expr(d), g.expr(d), g.expr(d) }),
            13 => g.print("({s} / 2.0)", .{g.expr(d)}),
            14 => g.print("[string is {s} -strict {s}]", .{ g.pick(&.{ "integer", "double", "wide", "entier", "boolean" }), g.leaf() }),
            else => g.leaf(),
        };
    }

    fn index(g: *Gen) []const u8 {
        return if (g.chance(4)) g.print("[expr {{{s}}}]", .{g.expr(1)}) else g.pick(&idx_lits);
    }

    fn scalarWord(g: *Gen) []const u8 {
        return switch (g.r.uintLessThan(usize, 4)) {
            0 => g.pick(&int_lits),
            1 => g.pick(&str_lits),
            2 => g.print("${s}", .{g.pick(&scalars)}),
            else => g.print("[expr {{{s}}}]", .{g.expr(2)}),
        };
    }

    fn text(g: *Gen, t: []const u8) Node {
        const parts = g.a.alloc(Part, 1) catch @panic("out of memory");
        parts[0] = .{ .text = t };
        return .{ .parts = parts };
    }

    fn compound(g: *Gen, parts: []const Part) Node {
        return .{ .parts = g.a.dupe(Part, parts) catch @panic("out of memory") };
    }

    fn block(g: *Gen, depth: u32) []const Node {
        const n = 1 + g.r.uintLessThan(usize, 4);
        var out: std.ArrayList(Node) = .empty;
        for (0..n) |_| out.append(g.a, g.stmt(depth)) catch @panic("out of memory");
        return out.items;
    }

    fn pushVar(g: *Gen, prefix: []const u8) []const u8 {
        const name = g.print("{s}{d}", .{ prefix, g.lv });
        g.lv += 1;
        return name;
    }

    fn loopBody(g: *Gen, depth: u32, vars: []const []const u8) []const Node {
        const save = g.nact;
        for (vars) |v| if (g.nact < g.act.len) {
            g.act[g.nact] = v;
            g.nact += 1;
        };
        g.loops += 1;
        const b = g.block(depth);
        g.loops -= 1;
        g.nact = save;
        return b;
    }

    fn count(g: *Gen) []const u8 {
        return g.pick(&.{ "0", "1", "2", "3", "4", "5" });
    }

    fn stmt(g: *Gen, depth: u32) Node {
        const can_nest = depth > 0 and g.loops < 2;
        const k = g.r.uintLessThan(usize, if (can_nest) 40 else 30);
        const d = depth -| 1;
        const t = switch (k) {
            0...4 => g.print("set {s} [expr {{{s}}}]", .{ g.pick(&scalars), g.expr(3) }),
            5 => g.print("set f [expr {{{s}}}]", .{g.expr(3)}),
            6 => g.print("incr {s}{s}", .{ g.pick(&scalars), g.pick(&.{ "", " 1", " -1", " 100", " 9223372036854775807", " 1.5", " $b" }) }),
            7 => if (g.inLoop())
                g.print("append s {s}", .{g.pick(&.{ "x", "[string length $s]", "$a", "-" })})
            else
                g.print("append s {s}", .{g.pick(&.{ "x", "$s", "$a", "[string repeat ab 2]" })}),
            8 => g.print("set s [string {s}]", .{g.pick(&.{ "toupper $s", "tolower $s", "reverse $s", "trim $s", "range $s 1 end-1", "index $s end", "map {a X b YY} $s", "cat $s q", "range $s 0 $a" })}),
            9 => g.print("set {s} [string {s}]", .{ g.pick(&scalars), g.pick(&.{ "length $s", "first a $s", "last b $s", "compare $s abc", "equal $s $a", "is integer -strict $s", "is double $s", "match *b* $s" }) }),
            10 => if (g.inLoop()) g.print("lappend L {s}", .{g.scalarWord()}) else g.print("lappend L {s}", .{g.pick(&.{ "$a", "$s", "$L", "[list 1 $f]" })}),
            11 => g.print("set L [{s}]", .{g.pick(&.{ "lrange $L 1 end-1", "lreverse $L", "lsort $L", "lsort -integer $L", "lsort -real -decreasing $L", "lsort -unique $L", "linsert $L 1 z", "lrange $L 0 $a", "split $s {}", "split $s ,", "concat $L {7 8}", "lrepeat 2 $a", "list $a $b $s" })}),
            12 => g.print("lset L {s} {s}", .{ g.index(), g.scalarWord() }),
            13 => g.print("set {s} [{s}]", .{ g.pick(&scalars), g.pick(&.{ "lindex $L 1", "lindex $L end", "llength $L", "lsearch $L 2", "lsearch -exact $L x", "join $L ,", "lindex $L $a" }) }),
            14 => g.print("set {s} [lindex $L {s}]", .{ g.pick(&scalars), g.index() }),
            15 => g.print("dict set D {s} {s}", .{ g.pick(&keys), g.scalarWord() }),
            16 => g.print("dict {s} D {s}", .{ g.pick(&.{ "incr", "unset", "lappend", "append" }), g.pick(&keys) }),
            17 => g.print("set {s} [dict {s} $D {s}]", .{ g.pick(&scalars), g.pick(&.{ "get", "exists" }), g.pick(&keys) }),
            18 => g.print("set L [dict {s} $D]", .{g.pick(&.{ "keys", "values", "size" })}),
            19 => g.print("set s [format {s}]", .{g.pick(&.{ "%d $a", "%x $b", "%5.2f $f", "%s-%s $a $s", "%e $f", "%g $f", "%c 65", "%03d $c", "%o $a", "%u $b" })}),
            20 => g.print("lassign $L {s} {s}", .{ g.pick(&scalars), g.pick(&scalars) }),
            21 => g.print("set L [lmap {s} $L {{expr {{{s}}}}}]", .{ blk: {
                const v = g.pushVar("m");
                g.act[g.nact] = v;
                g.nact += 1;
                break :blk v;
            }, blk: {
                const e = g.expr(2);
                g.nact -= 1;
                break :blk e;
            } }),
            22 => g.errorStmt(),
            23 => if (g.loops > 0 or g.chance(8))
                g.print("if {{{s}}} {s}", .{ g.expr(2), g.pick(&.{ "break", "continue" }) })
            else
                g.print("if {{{s}}} {{return [list $a $s]}}", .{g.expr(2)}),
            24 => g.helperCall(),
            25 => g.print("unset {s}{s}", .{ g.pick(&.{ "", "-nocomplain " }), g.pick(&.{ "c", "s", "zz" }) }),
            26 => g.print("if {{![info exists c]}} {{set c {s}}}", .{g.pick(&int_lits)}),
            27 => g.print("set {s} [expr {{{s}}}]", .{ g.pick(&scalars), g.expr(4) }),
            28 => g.print("set s [string range $s {s} {s}]", .{ g.index(), g.index() }),
            29 => g.print("set {s} [catch {{{s}}} m]; lappend L $m", .{ g.pick(&scalars), g.pick(&.{ "expr {$a / $b}", "dict get $D zz", "lindex $L 1 2", "incr s", "error x", "return -code break", "continue" }) }),
            else => return g.nest(d),
        };
        return g.text(t);
    }

    fn errorStmt(g: *Gen) []const u8 {
        return switch (g.r.uintLessThan(usize, 8)) {
            0 => g.print("error {s}", .{g.pick(&str_lits)}),
            1 => "error boom {} {FZ BOOM}",
            2 => g.print("throw {{FZ {s}}} oops", .{g.pick(&keys)}),
            3 => "return -code error -errorcode {FZ RET} bad",
            4 => g.print("return {s}", .{g.scalarWord()}),
            5 => g.print("return -code {s} x", .{g.pick(&.{ "break", "continue", "5", "ok", "return" })}),
            6 => g.print("if {{{s}}} {{error cond {{}} {{FZ COND}}}}", .{g.expr(2)}),
            else => g.print("if {{{s}}} {{return -code {s}}}", .{ g.expr(2), g.pick(&.{ "break", "continue", "7" }) }),
        };
    }

    fn helperCall(g: *Gen) []const u8 {
        if (g.in_helper or (g.helpers.len == 0 and !g.up_helper)) return g.print("set c [expr {{{s}}}]", .{g.expr(2)});
        if (g.up_helper and (g.helpers.len == 0 or g.chance(3))) return g.print("set {s} [hu {s}]", .{ g.pick(&scalars), g.pick(&.{ "a", "b", "c", "f", "s", "nope" }) });
        const h = g.pick(g.helpers);
        return switch (g.r.uintLessThan(usize, 5)) {
            0 => g.print("set {s} [{s} {s}]", .{ g.pick(&scalars), h, g.scalarWord() }),
            1 => g.print("set {s} [{s} {s} {s}]", .{ g.pick(&scalars), h, g.scalarWord(), g.scalarWord() }),
            2 => g.print("lappend L [catch {{{s} $a $b $c}} m] $m", .{h}),
            3 => g.print("set {s} [{s} $a]", .{ g.pick(&scalars), h }),
            else => g.print("set s [{s} [expr {{{s}}}] $s]", .{ h, g.expr(2) }),
        };
    }

    fn nest(g: *Gen, d: u32) Node {
        return switch (g.r.uintLessThan(usize, 10)) {
            0 => blk: {
                const v = g.pushVar("i");
                break :blk g.compound(&.{
                    .{ .text = g.print("for {{set {s} 0}} {{${s} < {s}}} {{incr {s}}} {{", .{ v, v, g.count(), v }) },
                    .{ .block = g.loopBody(d, &.{v}) },
                    .{ .text = "}" },
                });
            },
            1 => blk: {
                const v = g.pushVar("w");
                break :blk g.compound(&.{
                    .{ .text = g.print("set {s} 0; while {{${s} < {s}}} {{incr {s};", .{ v, v, g.count(), v }) },
                    .{ .block = g.loopBody(d, &.{v}) },
                    .{ .text = "}" },
                });
            },
            2 => blk: {
                const v = g.pushVar("x");
                const src = if (g.chance(2)) "$L" else g.pick(&list_lits);
                break :blk g.compound(&.{
                    .{ .text = g.print("foreach {s} {s} {{", .{ v, src }) },
                    .{ .block = g.loopBody(d, &.{v}) },
                    .{ .text = "}" },
                });
            },
            3 => blk: {
                const k = g.pushVar("k");
                const v = g.pushVar("v");
                break :blk g.compound(&.{
                    .{ .text = g.print("dict for {{{s} {s}}} $D {{", .{ k, v }) },
                    .{ .block = g.loopBody(d, &.{ k, v }) },
                    .{ .text = "}" },
                });
            },
            4, 5 => if (g.chance(2))
                g.compound(&.{
                    .{ .text = g.print("if {{{s}}} {{", .{g.expr(3)}) },
                    .{ .block = g.block(d) },
                    .{ .text = "}" },
                })
            else
                g.compound(&.{
                    .{ .text = g.print("if {{{s}}} {{", .{g.expr(3)}) },
                    .{ .block = g.block(d) },
                    .{ .text = g.print("}} elseif {{{s}}} {{", .{g.expr(2)}) },
                    .{ .block = g.block(d) },
                    .{ .text = "} else {" },
                    .{ .block = g.block(d) },
                    .{ .text = "}" },
                }),
            6 => g.compound(&.{
                .{ .text = "set rc [catch {" },
                .{ .block = g.block(d) },
                .{ .text = "} m o]; lappend L $rc $m [expr {$rc == 1 ? [dict get $o -errorcode] : {}}]" },
            }),
            7 => g.compound(&.{
                .{ .text = "try {" },
                .{ .block = g.block(d) },
                .{ .text = "} on error {m o} {lappend L err $m [dict get $o -errorcode]} on break {} {lappend L brk} on continue {} {lappend L cont} on 5 {m} {lappend L five $m} finally {" },
                .{ .block = g.block(0) },
                .{ .text = "}" },
            }),
            8 => g.compound(&.{
                .{ .text = g.print("switch -- {s} {{{s} {{", .{ g.pick(&.{ "$s", "$a", "[llength $L]" }), g.pick(&.{ "abc", "0", "1", "3", "x" }) }) },
                .{ .block = g.block(d) },
                .{ .text = "} default {" },
                .{ .block = g.block(d) },
                .{ .text = "}}" },
            }),
            else => g.text(g.print("set {s} [expr {{{s}}}]", .{ g.pick(&scalars), g.expr(3) })),
        };
    }

    fn inits(g: *Gen, out: *std.ArrayList(Node), skip_a: bool, skip_b: bool) void {
        if (!skip_a) out.append(g.a, g.text(g.print("set a {s}", .{g.pick(&int_lits)}))) catch @panic("out of memory");
        if (!skip_b) out.append(g.a, g.text(g.print("set b {s}", .{g.pick(&int_lits)}))) catch @panic("out of memory");
        const lines = [_][]const u8{
            g.print("set c {s}", .{g.pick(&int_lits)}),
            g.print("set f {s}", .{g.pick(&dbl_lits)}),
            g.print("set s {s}", .{g.pick(&str_lits)}),
            g.print("set L {s}", .{g.pick(&list_lits)}),
            g.print("set D {s}", .{g.pick(&dict_lits)}),
        };
        for (lines) |l| out.append(g.a, g.text(l)) catch @panic("out of memory");
    }

    fn procNode(g: *Gen, head: []const u8, body: []const Node) Node {
        return g.compound(&.{ .{ .text = head }, .{ .block = body }, .{ .text = "}" } });
    }

    /// A program: the helpers, then `main`.
    fn program(g: *Gen) []const Node {
        var procs: std.ArrayList(Node) = .empty;
        var names: std.ArrayList([]const u8) = .empty;
        const nh = g.r.uintLessThan(usize, 3);
        g.in_helper = true;
        for (0..nh) |i| {
            g.lv = 0;
            const name = g.print("h{d}", .{i + 1});
            var body: std.ArrayList(Node) = .empty;
            g.inits(&body, true, true);
            body.appendSlice(g.a, g.block(2)) catch @panic("out of memory");
            body.append(g.a, g.text(g.print("return [expr {{{s}}}]", .{g.expr(2)}))) catch @panic("out of memory");
            procs.append(g.a, g.procNode(g.print("proc {s} {{a {{b 3}}}} {{", .{name}), body.items)) catch @panic("out of memory");
            names.append(g.a, name) catch @panic("out of memory");
        }
        if (g.chance(2)) {
            g.lv = 0;
            var body: std.ArrayList(Node) = .empty;
            body.append(g.a, g.text("upvar 1 $n a")) catch @panic("out of memory");
            body.append(g.a, g.text("set b 2")) catch @panic("out of memory");
            g.inits(&body, true, true);
            body.appendSlice(g.a, g.block(1)) catch @panic("out of memory");
            body.append(g.a, g.text("return $a")) catch @panic("out of memory");
            procs.append(g.a, g.procNode("proc hu {n} {", body.items)) catch @panic("out of memory");
            g.up_helper = true;
        }
        g.in_helper = false;
        g.helpers = names.items;
        g.lv = 0;
        var body: std.ArrayList(Node) = .empty;
        g.inits(&body, false, false);
        const n = 2 + g.r.uintLessThan(usize, 7);
        for (0..n) |_| body.append(g.a, g.stmt(3)) catch @panic("out of memory");
        body.append(g.a, g.text("return [list $a $b $c $f $s $L $D]")) catch @panic("out of memory");
        procs.append(g.a, g.procNode("proc main {} {", body.items)) catch @panic("out of memory");
        return procs.items;
    }
};

// ---- The runs ----

/// The `-errorcode` of an error, or an empty word. tclsh 8.6 puts the
/// code of an earlier caught error in the options of a later return
/// with code 0, so the record has the code only for code 1.
const errcode_expr = "[expr {$::fz_rc == 1 ? [dict get $::fz_o -errorcode] : {}}]";

/// The text of the procs in the namespace `::fz`.
fn procsText(a: Allocator, prog: []const Node) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, "namespace eval ::fz {\n");
    try render(&out, a, prog, 0);
    try out.appendSlice(a, "}\n");
    return out.items;
}

/// The script of one ztcl run: its result is the record.
fn ztclScript(a: Allocator, procs: []const u8) ![]u8 {
    return std.fmt.allocPrint(a, "{s}set ::fz_rc [catch {{::fz::main}} ::fz_r ::fz_o]\nstring map {{\\n \\\\n}} [list $::fz_rc $::fz_r {s}]\n", .{ procs, errcode_expr });
}

/// A test script in the form of `tests/jit/`.
fn testScript(a: Allocator, procs: []const u8, seed: u64, case: u64, kind: []const u8) ![]u8 {
    return std.fmt.allocPrint(a, "# proc-fuzz --seed {d}, case {d}: {s}\n{s}set ::fz_rc [catch {{::fz::main}} ::fz_r ::fz_o]\nputs [list $::fz_rc $::fz_r {s}]\n", .{ seed, case, kind, procs, errcode_expr });
}

const Mode = enum { interp, tier1, tier2 };

const Outcome = struct {
    rec: []const u8,
    units: u64,
    mem: usize,
    /// The run reached the compute limit or the memory limit.
    limit: bool,
    /// The tier 1 functions whose AOT code differs from the JIT code.
    aot_bad: u32,
    /// False when the JIT is not available.
    ran: bool = true,

    fn same(x: Outcome, y: Outcome) bool {
        return std.mem.eql(u8, x.rec, y.rec) and x.units == y.units and x.mem == y.mem;
    }
};

const compute_limit: u64 = 3_000_000;
const mem_limit: usize = 64 << 20;

/// The tier 1 functions whose bytes the AOT hook compared.
var aot_checked: u64 = 0;

const AotCtx = struct {
    it: *tcl.Interp,
    bad: u32 = 0,
    on: bool,
};

fn aotHook(ctx: ?*anyopaque, code: ?*const tcl.jit.parts.vm.Code, bytes: []const u8) void {
    const x: *AotCtx = @ptrCast(@alignCast(ctx.?));
    if (!x.on) return;
    const c = code orelse return;
    const s = x.it.jit orelse return;
    aot_checked += 1;
    const tier2 = s.options.tier2 and tcl.jit.hasTier2(c);
    const a = std.heap.page_allocator;
    const out = tcl.jit.parts.aot.tier1Code(a, s.layout, c, tier2) catch null;
    if (out) |o| {
        defer o.free(a);
        if (std.mem.eql(u8, o.bytes, bytes)) return;
    }
    x.bad += 1;
}

const Config = struct {
    ver: tcl.interp.TclVersion = .v8_6,
    aot: bool = true,
};

fn runZtcl(gpa: Allocator, script: []const u8, mode: Mode, cfg: Config) !Outcome {
    var it: tcl.Interp = undefined;
    try it.init(gpa);
    defer it.deinit();
    it.disableJit();
    if (cfg.ver != .v8_6) try it.setTclVersion(cfg.ver);
    it.gc.on = false;
    it.compute_limit = compute_limit;
    it.mem_limit = mem_limit;
    var ac: AotCtx = .{ .it = &it, .on = cfg.aot };
    switch (mode) {
        .interp => {},
        .tier1 => if (!it.enableJit(.{ .threshold = 0, .tier2 = false, .on_code = aotHook, .on_code_ctx = &ac })) return .{ .rec = "", .units = 0, .mem = 0, .limit = false, .aot_bad = 0, .ran = false },
        .tier2 => if (!it.enableJit(.{ .threshold = 0, .tier2 = true, .tier2_count = 2, .on_code = aotHook, .on_code_ctx = &ac })) return .{ .rec = "", .units = 0, .mem = 0, .limit = false, .aot_bad = 0, .ran = false },
    }
    var limit = false;
    const rec = if (it.eval(script)) |v|
        try gpa.dupe(u8, try it.str(v))
    else |e| blk: {
        limit = true;
        break :blk try std.fmt.allocPrint(gpa, "eval error {t}: {s}", .{ e, it.str(it.result) catch "" });
    };
    return .{ .rec = rec, .units = compute_limit - it.compute_limit, .mem = it.memUsed(), .limit = limit, .aot_bad = ac.bad };
}

const Runs = struct {
    out: [3]Outcome,

    fn free(r: Runs, gpa: Allocator) void {
        for (r.out) |o| if (o.ran) gpa.free(o.rec);
    }

    /// The text of the first difference between the ztcl modes, or null.
    fn diff(r: Runs) ?[]const u8 {
        const ref = r.out[0];
        for (r.out[1..], 1..) |o, i| {
            if (!o.ran) continue;
            if (!std.mem.eql(u8, o.rec, ref.rec)) return if (i == 1) "interp vs JIT tier 1: record" else "interp vs JIT tier 2: record";
            if (o.units != ref.units) return if (i == 1) "interp vs JIT tier 1: compute units" else "interp vs JIT tier 2: compute units";
            if (o.mem != ref.mem) return if (i == 1) "interp vs JIT tier 1: memory count" else "interp vs JIT tier 2: memory count";
            if (o.aot_bad != 0) return "AOT code vs JIT code";
        }
        return null;
    }
};

fn runAll(gpa: Allocator, script: []const u8, cfg: Config) !Runs {
    var r: Runs = undefined;
    inline for (.{ Mode.interp, Mode.tier1, Mode.tier2 }, 0..) |m, i| r.out[i] = try runZtcl(gpa, script, m, cfg);
    return r;
}

// ---- tclsh ----

const Tclsh = struct {
    path: []const u8,
    ver: tcl.interp.TclVersion,
};

const work_dir = "zig-out/proc-fuzz";

fn runTclsh(gpa: Allocator, io: Io, t: Tclsh, script: []const u8, name: []const u8) !?[]u8 {
    const path = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ work_dir, name });
    defer gpa.free(path);
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = script });
    const res = std.process.run(gpa, io, .{ .argv = &.{ t.path, path }, .timeout = .{ .duration = .{ .raw = Io.Duration.fromSeconds(60), .clock = .awake } } }) catch return null;
    gpa.free(res.stderr);
    return res.stdout;
}

/// The tclsh to compare with, or null.
fn findTclsh(gpa: Allocator, io: Io, path: []const u8) !?Tclsh {
    const out = (try runTclsh(gpa, io, .{ .path = path, .ver = .v8_6 }, "puts [info tclversion]\n", "version.tcl")) orelse return null;
    defer gpa.free(out);
    const v = std.mem.trim(u8, out, " \r\n");
    const ver: tcl.interp.TclVersion = if (std.mem.eql(u8, v, "8.6")) .v8_6 else if (std.mem.startsWith(u8, v, "9.")) .v9_1 else return null;
    return .{ .path = path, .ver = ver };
}

fn tclshCase(out: *std.ArrayList(u8), a: Allocator, id: usize, procs: []const u8) !void {
    try out.print(a, "{s}set ::fz_rc [catch {{::fz::main}} ::fz_r ::fz_o]\nputs \"{d} [string map {{\\n \\\\n}} [list $::fz_rc $::fz_r {s}]]\"\nnamespace delete ::fz\n", .{ procs, id, errcode_expr });
}

/// The record of tclsh for one program, or null when tclsh fails.
fn tclshOne(gpa: Allocator, io: Io, t: Tclsh, procs: []const u8) !?[]u8 {
    var s: std.ArrayList(u8) = .empty;
    defer s.deinit(gpa);
    try tclshCase(&s, gpa, 0, procs);
    const out = (try runTclsh(gpa, io, t, s.items, "one.tcl")) orelse return null;
    defer gpa.free(out);
    const line = std.mem.trimEnd(u8, out, "\r\n");
    if (!std.mem.startsWith(u8, line, "0 ")) return null;
    return try gpa.dupe(u8, line[2..]);
}

/// Decides whether a record of ztcl and a record of tclsh differ, past
/// the known differences of docs/: an error of a core command other than
/// an arithmetic error has the code NONE (docs/dev/design.md), and a math
/// function of `expr` names its operand in the message of a bad argument
/// (expr-old-34.3 of docs/dev/suite.md).
const Judge = struct {
    it: *tcl.Interp,

    const script =
        \\proc known {z t} {
        \\    if {[catch {lassign $z zrc zm zc; lassign $t trc tm tc}]} {return 0}
        \\    if {$zrc != 1 || $trc != 1} {return 0}
        \\    if {$zm eq $tm && $zc eq "NONE" && [lindex $tc 0] ne "ARITH"} {return 1}
        \\    if {[string match "can't use * as operand of *" $zm] && [regexp {^expected (floating-point )?number but got} $tm]} {return 1}
        \\    return 0
        \\}
    ;

    fn init(gpa: Allocator) !Judge {
        const it = try gpa.create(tcl.Interp);
        try it.init(gpa);
        it.disableJit();
        _ = try it.eval(script);
        return .{ .it = it };
    }

    fn differs(j: Judge, z: []const u8, t: []const u8) bool {
        if (std.mem.eql(u8, z, t)) return false;
        j.it.setVar("::z", .{ .str = z }) catch return true;
        j.it.setVar("::t", .{ .str = t }) catch return true;
        const v = j.it.eval("known $::z $::t") catch return true;
        const r = j.it.str(v) catch return true;
        return !std.mem.eql(u8, r, "1");
    }
};

// ---- Shrinking ----

const Kind = enum { ztcl, tclsh };

const Ctx = struct {
    gpa: Allocator,
    io: Io,
    cfg: Config,
    tclsh: ?Tclsh,
    judge: Judge,
};

/// True when `prog` still has a difference of `kind`.
fn fails(c: Ctx, a: Allocator, prog: []const Node, kind: Kind) !bool {
    const procs = try procsText(a, prog);
    const script = try ztclScript(a, procs);
    const r = try runAll(c.gpa, script, c.cfg);
    defer r.free(c.gpa);
    switch (kind) {
        .ztcl => return r.diff() != null,
        .tclsh => {
            if (r.out[0].limit) return false;
            const t = (try tclshOne(c.gpa, c.io, c.tclsh.?, procs)) orelse return false;
            defer c.gpa.free(t);
            return c.judge.differs(r.out[0].rec, t);
        },
    }
}

fn shrink(c: Ctx, a: Allocator, start: []const Node, kind: Kind) ![]const Node {
    var cur = start;
    var changed = true;
    while (changed) {
        changed = false;
        var k: usize = 0;
        while (k < countNodes(cur)) {
            var counter: usize = 0;
            var done = false;
            const cand = try xform(a, cur, k, &counter, .delete, &done);
            if (done and try fails(c, a, cand, kind)) {
                cur = cand;
                changed = true;
                continue;
            }
            const nb = blockCount(cur, k);
            var hoisted = false;
            for (0..nb) |j| {
                counter = 0;
                done = false;
                const h = try xform(a, cur, k, &counter, .{ .hoist = j }, &done);
                if (done and try fails(c, a, h, kind)) {
                    cur = h;
                    changed = true;
                    hoisted = true;
                    break;
                }
            }
            if (!hoisted) k += 1;
        }
    }
    return cur;
}

fn report(c: Ctx, a: Allocator, prog: []const Node, kind: Kind, what: []const u8, seed: u64, case: u64, nfail: usize) !void {
    const small = try shrink(c, a, prog, kind);
    const procs = try procsText(a, small);
    const script = try ztclScript(a, procs);
    const r = try runAll(c.gpa, script, c.cfg);
    defer r.free(c.gpa);
    const test_text = try testScript(a, procs, seed, case, what);
    std.debug.print("proc-fuzz: --seed {d}, case {d}: {s}\n--- the smallest program ---\n{s}--- the runs ---\n", .{ seed, case, what, test_text });
    const names = [_][]const u8{ "interp", "tier 1", "tier 2" };
    for (r.out, names) |o, n| {
        if (!o.ran) continue;
        std.debug.print("{s}: {s}\n    compute units {d}, memory {d}, AOT differences {d}\n", .{ n, o.rec, o.units, o.mem, o.aot_bad });
    }
    if (kind == .tclsh) {
        const t = try tclshOne(c.gpa, c.io, c.tclsh.?, procs);
        defer if (t) |x| c.gpa.free(x);
        std.debug.print("tclsh: {s}\n", .{t orelse "(no output)"});
    }
    const name = try std.fmt.allocPrint(a, "{s}/fail-{d}.tcl", .{ work_dir, nfail });
    try Io.Dir.cwd().writeFile(c.io, .{ .sub_path = name, .data = test_text });
    std.debug.print("--- written to {s}\n\n", .{name});
}

// ---- Main ----

const Case = struct {
    prog: []const Node,
    procs: []const u8,
    rec: []const u8,
    id: u64,
};

fn usage() noreturn {
    std.debug.print("usage: proc-fuzz [--seconds N] [--seed N] [--tcl 8.6|9.1] [--tclsh PATH] [--no-tclsh] [--no-aot] [--keep-going] [--guard-free]\n", .{});
    std.process.exit(2);
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = std.heap.smp_allocator;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var seconds: u64 = 10;
    var seed: u64 = 1;
    var tclsh_path: ?[]const u8 = "tclsh9.1";
    var keep_going = false;
    var cfg: Config = .{};
    var k: usize = 1;
    while (k < args.len) : (k += 1) {
        const arg = args[k];
        if (std.mem.eql(u8, arg, "--no-tclsh")) {
            tclsh_path = null;
        } else if (std.mem.eql(u8, arg, "--no-aot")) {
            cfg.aot = false;
        } else if (std.mem.eql(u8, arg, "--keep-going")) {
            keep_going = true;
        } else if (std.mem.eql(u8, arg, "--guard-free")) {
            std.debug.print("proc-fuzz: --guard-free: this build has no guard-free copy of a proc (ztcl#1602 stage C); the flag changes nothing\n", .{});
        } else if (k + 1 < args.len and std.mem.eql(u8, arg, "--tcl")) {
            k += 1;
            cfg.ver = tcl.interp.TclVersion.parse(args[k]) orelse usage();
        } else if (k + 1 < args.len and std.mem.eql(u8, arg, "--tclsh")) {
            k += 1;
            tclsh_path = args[k];
        } else if (k + 1 < args.len and (std.mem.eql(u8, arg, "--seconds") or std.mem.eql(u8, arg, "--seed"))) {
            k += 1;
            const v = std.fmt.parseInt(u64, args[k], 10) catch usage();
            if (arg[2] == 's' and arg[3] == 'e' and arg[4] == 'c') seconds = v else seed = v;
        } else usage();
    }
    try Io.Dir.cwd().createDirPath(io, work_dir);
    const tclsh: ?Tclsh = if (tclsh_path) |p| try findTclsh(gpa, io, p) else null;
    if (tclsh) |t| {
        cfg.ver = t.ver;
        std.debug.print("proc-fuzz: tclsh {s}, Tcl {s}\n", .{ t.path, if (t.ver == .v8_6) "8.6" else "9.1" });
    } else std.debug.print("proc-fuzz: no tclsh\n", .{});
    {
        var probe: tcl.Interp = undefined;
        try probe.init(gpa);
        defer probe.deinit();
        if (probe.jit == null) std.debug.print("proc-fuzz: no JIT in this build or on this system: only the interpreter and tclsh run\n", .{});
    }
    const c: Ctx = .{ .gpa = gpa, .io = io, .cfg = cfg, .tclsh = tclsh, .judge = try Judge.init(gpa) };

    var prng = std.Random.DefaultPrng.init(seed);
    const start = Io.Clock.awake.now(io);
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    var cases: u64 = 0;
    var limited: u64 = 0;
    var compared: u64 = 0;
    var nfail: usize = 0;
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    const batch_size = 100;
    outer: while (true) {
        const secs = @divFloor(start.untilNow(io, .awake).toNanoseconds(), std.time.ns_per_s);
        if (secs >= seconds) break;
        _ = arena.reset(.retain_capacity);
        const a = arena.allocator();
        var batch: std.ArrayList(Case) = .empty;
        for (0..batch_size) |_| {
            const id = cases;
            cases += 1;
            var g: Gen = .{ .r = prng.random(), .a = a };
            const prog = g.program();
            const procs = try procsText(a, prog);
            const script = try ztclScript(a, procs);
            const r = try runAll(gpa, script, cfg);
            defer r.free(gpa);
            if (r.diff()) |what| {
                nfail += 1;
                try report(c, a, prog, .ztcl, what, seed, id, nfail);
                if (!keep_going) break :outer;
                continue;
            }
            if (r.out[0].limit) {
                limited += 1;
                continue;
            }
            if (tclsh != null) try batch.append(a, .{ .prog = prog, .procs = procs, .rec = try a.dupe(u8, r.out[0].rec), .id = id });
        }
        const t = tclsh orelse continue;
        var s: std.ArrayList(u8) = .empty;
        for (batch.items, 0..) |cs, i| try tclshCase(&s, a, i, cs.procs);
        const out = (try runTclsh(gpa, io, t, s.items, "batch.tcl")) orelse {
            std.debug.print("proc-fuzz: tclsh failed on a batch; the batch is skipped\n", .{});
            continue;
        };
        defer gpa.free(out);
        var got = try a.alloc(?[]const u8, batch.items.len);
        @memset(got, null);
        var lines = std.mem.splitScalar(u8, out, '\n');
        while (lines.next()) |line| {
            const sp = std.mem.indexOfScalar(u8, line, ' ') orelse continue;
            const i = std.fmt.parseInt(usize, line[0..sp], 10) catch continue;
            if (i < got.len) got[i] = std.mem.trimEnd(u8, line[sp + 1 ..], "\r");
        }
        for (batch.items, got) |cs, g| {
            const tr = g orelse continue;
            compared += 1;
            if (!c.judge.differs(cs.rec, tr)) continue;
            // One difference of each record pair: a run with
            // --keep-going finds the same difference many times.
            const key = try std.fmt.allocPrint(gpa, "{s}\x00{s}", .{ tr, cs.rec });
            if (seen.contains(key)) {
                gpa.free(key);
                continue;
            }
            try seen.put(gpa, key, {});
            nfail += 1;
            try report(c, a, cs.prog, .tclsh, "ztcl vs tclsh: record", seed, cs.id, nfail);
            if (!keep_going) break :outer;
        }
    }
    const ms = @max(1, @divFloor(start.untilNow(io, .awake).toNanoseconds(), std.time.ns_per_ms));
    std.debug.print("proc-fuzz: {d} programs in {d} ms ({d} per second), {d} at a limit, {d} tier 1 functions compared with AOT code, {d} compared with tclsh, {d} differences\n", .{ cases, ms, @divFloor(cases * 1000, @as(u64, @intCast(ms))), limited, aot_checked, compared, nfail });
    if (nfail != 0) std.process.exit(1);
}
