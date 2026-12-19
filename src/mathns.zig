//! The commands of `tcl::mathop` and `tcl::mathfunc`.
//!
//! Each operator of `expr` is also a command. The commands call the
//! operator functions of `expr.zig`, so a command and its operator give
//! the same result. The arithmetic commands fold over their arguments.
//! `**` folds from the right, as the operator does. A comparison is
//! true when each adjacent pair of arguments compares true.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("interp/interp.zig");
const value = @import("value.zig");
const expr = @import("expr.zig");
const Value = value.Value;
const Interp = interp.Interp;
const Cmd = interp.Cmd;
const Error = interp.Error;
const BinOp = expr.BinOp;

fn usage(it: *Interp, argv: []const Value, rest: []const u8) Error {
    return it.failCode("TCL WRONGARGS", "wrong # args: should be \"{s} {s}\"", .{ try it.str(argv[0]), rest });
}

/// `+`, `*`, `&`, `|`, and `^`: a fold from the identity of the operator.
fn foldCmd(comptime op: BinOp, comptime identity: i64) interp.NativeFn {
    return struct {
        fn call(it: *Interp, argv: []const Value, site: ?*Cmd) Error!Value {
            // A call by its literal name is the compiled form in Tcl.
            const lit = if (site) |s| s.words.len > 0 and s.words[0].kind == .lit else false;
            return fold(it, argv, op, identity, lit);
        }
    }.call;
}

/// The body of each command of `foldCmd`, one copy for all of them (#1306).
noinline fn fold(it: *Interp, argv: []const Value, op: BinOp, identity: i64, compiled: bool) Error!Value {
    // The compiled form (CompileAssociativeBinaryOpCmd in tclCompCmdsSZ.c)
    // makes a lone argument the left operand of the identity, and from
    // three arguments on, the new argument the left operand. The
    // interpreted form (TclVariadicOpCmd) folds from the left, with the
    // identity first. The operators commute, so only the side in an error
    // message of Tcl 9 differs.
    if (argv.len < 2) return .{ .int = identity };
    if (argv.len == 2) {
        if (compiled) return expr.binaryOp(it, op, argv[1], .{ .int = identity });
        return expr.binaryOp(it, op, .{ .int = identity }, argv[1]);
    }
    var acc = argv[1];
    if (compiled and argv.len > 3) {
        for (argv[2..]) |v| acc = try expr.binaryOp(it, op, v, acc);
    } else {
        for (argv[2..]) |v| acc = try expr.binaryOp(it, op, acc, v);
    }
    return acc;
}

/// `-` and `/`: one argument gives the negative or the reciprocal.
fn leftCmd(comptime op: BinOp) interp.NativeFn {
    return struct {
        fn call(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
            if (argv.len < 2) return usage(it, argv, "value ?value ...?");
            if (argv.len == 2) {
                if (op == .sub) return expr.unaryOp(it, .neg, argv[1]);
                return expr.binaryOp(it, .div, .{ .double = 1.0 }, argv[1]);
            }
            var acc = argv[1];
            for (argv[2..]) |v| acc = try expr.binaryOp(it, op, acc, v);
            return acc;
        }
    }.call;
}

fn powCmd(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 2) return .{ .int = 1 };
    if (argv.len == 2) return expr.binaryOp(it, .pow, argv[1], .{ .int = 1 });
    var acc = argv[argv.len - 1];
    var i = argv.len - 2;
    while (i >= 1) : (i -= 1) acc = try expr.binaryOp(it, .pow, argv[i], acc);
    return acc;
}

/// An operator with exactly two arguments.
fn twoCmd(comptime op: BinOp, comptime words: []const u8) interp.NativeFn {
    return struct {
        fn call(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
            if (argv.len != 3) return usage(it, argv, words);
            return expr.binaryOp(it, op, argv[1], argv[2]);
        }
    }.call;
}

/// A comparison of each adjacent pair of arguments.
pub fn chainCmd(comptime op: BinOp) interp.NativeFn {
    return struct {
        fn call(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
            return chain(it, argv, op);
        }
    }.call;
}

/// The body of each command of `chainCmd`, one copy for all of them.
noinline fn chain(it: *Interp, argv: []const Value, op: BinOp) Error!Value {
    if (argv.len < 3) return .{ .int = 1 };
    var i: usize = 1;
    while (i + 1 < argv.len) : (i += 1) {
        const r = try expr.binaryOp(it, op, argv[i], argv[i + 1]);
        if (r.int == 0) return .{ .int = 0 };
    }
    return .{ .int = 1 };
}

fn notCmd(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2) return usage(it, argv, "boolean");
    return expr.unaryOp(it, .not, argv[1]);
}

fn bitNotCmd(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2) return usage(it, argv, "integer");
    return expr.unaryOp(it, .bitnot, argv[1]);
}

/// The command of one math function.
fn funcCmd(comptime f: expr.Func) interp.NativeFn {
    return struct {
        fn call(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
            return funcCall(it, argv, f);
        }
    }.call;
}

/// The body of each command of `funcCmd`, one copy for all of them. Each
/// math function keeps a command of its own for `isBuiltinFunc`.
noinline fn funcCall(it: *Interp, argv: []const Value, f: expr.Func) Error!Value {
    const n = argv.len - 1;
    try expr.checkArity(it, f, n);
    const a = it.alloc();
    const nodes = try a.alloc(expr.Node, n);
    const ptrs = try a.alloc(*expr.Node, n);
    for (argv[1..], nodes, ptrs) |v, *node, *p| {
        node.* = .{ .constant = v };
        p.* = node;
    }
    return expr.callFunc(it, f, ptrs);
}

/// True when a command is the built-in form of its math function.
pub fn isBuiltinFunc(command: *const interp.Command, f: expr.Func) bool {
    if (command.impl != .native) return false;
    switch (f) {
        inline else => |tag| return command.impl.native == funcCmd(tag),
    }
}

pub fn register(it: *Interp) std.mem.Allocator.Error!void {
    const ops = .{
        .{ "+", foldCmd(.add, 0) },                .{ "*", foldCmd(.mul, 1) },
        .{ "&", foldCmd(.bitand, -1) },            .{ "|", foldCmd(.bitor, 0) },
        .{ "^", foldCmd(.bitxor, 0) },             .{ "-", leftCmd(.sub) },
        .{ "/", leftCmd(.div) },                   .{ "**", &powCmd },
        .{ "%", twoCmd(.mod, "integer integer") }, .{ "<<", twoCmd(.shl, "integer shift") },
        .{ ">>", twoCmd(.shr, "integer shift") },  .{ "!=", twoCmd(.ne, "value value") },
        .{ "ne", twoCmd(.strne, "value value") },  .{ "in", twoCmd(.in, "value list") },
        .{ "ni", twoCmd(.ni, "value list") },      .{ "==", chainCmd(.eq) },
        .{ "eq", chainCmd(.streq) },               .{ "<", chainCmd(.lt) },
        .{ "<=", chainCmd(.le) },                  .{ ">", chainCmd(.gt) },
        .{ ">=", chainCmd(.ge) },                  .{ "!", &notCmd },
        .{ "~", &bitNotCmd },
    };
    inline for (ops) |o| try it.register("tcl::mathop::" ++ o[0], o[1]);
    inline for (@typeInfo(expr.Func).@"enum".field_names, @typeInfo(expr.Func).@"enum".field_values) |field_name, field_value| {
        const tag: expr.Func = @fromBackingInt(@intCast(field_value));
        if (tag == .clamp or tag == .lerp or tag == .noise2 or tag == .noise3) continue;
        try it.register("tcl::mathfunc::" ++ field_name, funcCmd(tag));
    }
    _ = try it.internNs("tcl::mathop");
    _ = try it.internNs("tcl::mathfunc");
    var pats: std.ArrayList([]const u8) = .empty;
    try pats.append(it.alloc(), "*");
    (try it.nsRecord("tcl::mathop").?.moreOf(it.alloc())).exports = pats;
}
