//! The expression language of `expr`, `if`, `while`, and `for`.
//!
//! `compile` parses the text once into a tree of nodes. `eval` runs the
//! tree. The interpreter caches the tree of a braced expression, so a
//! loop does not parse its condition again.
//!
//! An integer that does not fit in 64 bits continues in `bigint.zig`,
//! as in Tcl. The operators check for overflow and take the slow path
//! only when it happens.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const libm = @import("libm/libm.zig");
const interp = @import("interp/interp.zig");
const value = @import("value.zig");
const scalar = @import("scalar.zig");
const noise = @import("noise.zig");
const bigint = @import("bigint.zig");
const Value = value.Value;
const Interp = interp.Interp;
const Error = interp.Error;
const mathns = @import("mathns.zig");
const diag = @import("expr_diag.zig");

pub const UnOp = enum { neg, pos, not, bitnot };

pub const BinOp = enum {
    pow,
    mul,
    div,
    mod,
    add,
    sub,
    shl,
    shr,
    lt,
    gt,
    le,
    ge,
    eq,
    ne,
    streq,
    strne,
    /// The string order operators of Tcl 9.1 (TIP 461).
    strlt,
    strgt,
    strle,
    strge,
    in,
    ni,
    bitand,
    bitxor,
    bitor,
    land,
    lor,

    pub fn text(op: BinOp) []const u8 {
        return switch (op) {
            .pow => "**",
            .mul => "*",
            .div => "/",
            .mod => "%",
            .add => "+",
            .sub => "-",
            .shl => "<<",
            .shr => ">>",
            .lt => "<",
            .gt => ">",
            .le => "<=",
            .ge => ">=",
            .eq => "==",
            .ne => "!=",
            .streq => "eq",
            .strne => "ne",
            .strlt => "lt",
            .strgt => "gt",
            .strle => "le",
            .strge => "ge",
            .in => "in",
            .ni => "ni",
            .bitand => "&",
            .bitxor => "^",
            .bitor => "|",
            .land => "&&",
            .lor => "||",
        };
    }

    fn prec(op: BinOp) u8 {
        return switch (op) {
            .pow => 13,
            .mul, .div, .mod => 12,
            .add, .sub => 11,
            .shl, .shr => 10,
            .lt, .gt, .le, .ge, .strlt, .strgt, .strle, .strge => 9,
            // All six have one rank in Tcl, though its manual lists three.
            .eq, .ne, .streq, .strne, .in, .ni => 8,
            .bitand => 5,
            .bitxor => 4,
            .bitor => 3,
            .land => 2,
            .lor => 1,
        };
    }
};

/// The smaller of two doubles with a fixed result on each target. A NaN
/// operand gives the other operand. For equal operands, as for -0 and
/// +0, the result is `a`. `@min` leaves the sign of a zero result to
/// the target, so `clamp` and the limits of point procs use this.
pub fn minF(a: f64, b: f64) f64 {
    if (std.math.isNan(a)) return b;
    return if (b < a) b else a;
}

/// The larger of two doubles with the rules of `minF`.
pub fn maxF(a: f64, b: f64) f64 {
    if (std.math.isNan(a)) return b;
    return if (b > a) b else a;
}

/// `clamp(x, lo, hi)` of `expr` and of point procs.
pub fn clamp(x: f64, lo: f64, hi: f64) f64 {
    return minF(maxF(x, lo), hi);
}

pub const Func = enum {
    abs,
    acos,
    asin,
    atan,
    atan2,
    bool,
    ceil,
    cos,
    cosh,
    double,
    entier,
    exp,
    floor,
    fmod,
    hypot,
    int,
    isqrt,
    log,
    log10,
    max,
    min,
    pow,
    rand,
    round,
    sin,
    sinh,
    sqrt,
    srand,
    tan,
    tanh,
    wide,
    // Additions for zslice.
    clamp,
    lerp,
    noise2,
    noise3,

    /// The least and the most arguments.
    pub fn arity(f: Func) [2]usize {
        return switch (f) {
            .rand => .{ 0, 0 },
            .atan2, .fmod, .hypot, .pow, .noise2 => .{ 2, 2 },
            .clamp, .lerp, .noise3 => .{ 3, 3 },
            .max, .min => .{ 1, std.math.maxInt(usize) },
            else => .{ 1, 1 },
        };
    }
};

pub const Node = union(enum) {
    constant: Value,
    variable: interp.VarRef,
    script: *interp.Script,
    parts: []const interp.Part,
    unary: struct { op: UnOp, a: *Node },
    binary: struct { op: BinOp, a: *Node, b: *Node },
    ternary: [3]*Node,
    /// The top of an expression whose result keeps its text: tclsh makes
    /// no number of a constant in parentheses, so `(0x10)` gives 0x10.
    /// `always` is false when only the text in the script does so:
    /// `expr $e` folds nothing, and gives 16 for (0x10).
    raw: struct { a: *Node, always: bool },
    func: struct { f: Func, args: []const *Node },
    /// A call of a command in `tcl::mathfunc`.
    call: struct { name: []const u8, args: []const *Node },
};

// ---- The parser ----

const ExprParser = struct {
    it: *Interp,
    p: interp.Parser,
    /// The count of nodes. The evaluator recurses once for each level
    /// of the tree, so a limit on the nodes is a limit on its depth.
    nodes: u32 = 0,
    depth: u32 = 0,
    /// The number literals whose text is not their canonical form, as
    /// 01 or 0x10, with that text.
    num_texts: std.ArrayList(struct { *Node, []const u8, Value }) = .empty,

    /// The constant nodes that stand in parentheses.
    in_parens: std.ArrayList(*Node) = .empty,

    /// The constant nodes that hold a number with its sign, such as -5.
    signed: std.ArrayList(*Node) = .empty,

    const max_nodes = 2000;
    const max_depth = 200;

    fn fail(e: *ExprParser, comptime fmt: []const u8, args: anytype) Error {
        return e.it.fail(fmt ++ "\nin expression \"{s}\"", args ++ .{e.p.src});
    }

    fn skip(e: *ExprParser) void {
        const s = e.p.src;
        while (e.p.pos < s.len) {
            const c = s[e.p.pos];
            if (c == ' ' or (c >= 9 and c <= 13)) {
                e.p.pos += 1;
            } else if (c == '#' and e.it.tcl9()) {
                // A comment of Tcl 9.1 (TIP 582) runs to the end of the line.
                while (e.p.pos < s.len and s[e.p.pos] != '\n') e.p.pos += 1;
            } else break;
        }
    }

    fn node(e: *ExprParser, n: Node) Error!*Node {
        e.nodes += 1;
        if (e.nodes > max_nodes) return e.it.fail("the expression is too large", .{});
        const out = try e.it.alloc().create(Node);
        out.* = n;
        return out;
    }

    fn peekBinOp(e: *ExprParser) ?struct { BinOp, usize } {
        const s = e.p.src[e.p.pos..];
        if (s.len == 0) return null;
        const two = if (s.len >= 2) s[0..2] else "";
        const table2 = [_]struct { []const u8, BinOp }{
            .{ "**", .pow },   .{ "<<", .shl }, .{ ">>", .shr },  .{ "<=", .le },  .{ ">=", .ge },
            .{ "==", .eq },    .{ "!=", .ne },  .{ "&&", .land }, .{ "||", .lor }, .{ "eq", .streq },
            .{ "ne", .strne }, .{ "in", .in },  .{ "ni", .ni },
        };
        // ParseLexeme of Tcl: a word operator is no operator when a
        // letter follows it, as in `eqfalse`.
        const word_end = s.len <= 2 or s[2] >= 0x80 or !std.ascii.isAlphabetic(s[2]);
        for (table2) |t| if (std.mem.eql(u8, two, t[0])) {
            if (std.ascii.isAlphabetic(two[0]) and !word_end) return null;
            return .{ t[1], 2 };
        };
        if (e.it.tcl9() and word_end) {
            const table9 = [_]struct { []const u8, BinOp }{
                .{ "lt", .strlt }, .{ "gt", .strgt }, .{ "le", .strle }, .{ "ge", .strge },
            };
            for (table9) |t| if (std.mem.eql(u8, two, t[0])) {
                return .{ t[1], 2 };
            };
        }
        const op: BinOp = switch (s[0]) {
            '*' => .mul,
            '/' => .div,
            '%' => .mod,
            '+' => .add,
            '-' => .sub,
            '<' => .lt,
            '>' => .gt,
            '&' => .bitand,
            '^' => .bitxor,
            '|' => .bitor,
            else => return null,
        };
        return .{ op, 1 };
    }

    fn ternary(e: *ExprParser) Error!*Node {
        const c = try e.binary(1);
        e.skip();
        if (e.p.pos < e.p.src.len and e.p.src[e.p.pos] == '?') {
            e.p.pos += 1;
            const a = try e.ternary();
            e.skip();
            if (e.p.pos >= e.p.src.len or e.p.src[e.p.pos] != ':') return e.fail("missing operator \":\"", .{});
            e.p.pos += 1;
            const b = try e.ternary();
            return e.node(.{ .ternary = .{ c, a, b } });
        }
        return c;
    }

    fn literalText(e: *ExprParser, n: *Node) void {
        // A fold such as the unary minus can reuse the node: the text
        // stands only for the value of the literal.
        for (e.num_texts.items) |t| if (t[0] == n) {
            if (std.meta.eql(n.*, Node{ .constant = t[2] })) n.* = .{ .constant = .{ .str = t[1] } };
            return;
        };
    }

    /// Gives the constants in the branches of `n` the form of its value.
    /// A constant `?:` in a branch is one value for tclsh, and a number.
    /// `inside` is true in such a constant that keeps its text.
    fn branchText(e: *ExprParser, n: *Node, inside: bool) Error!void {
        if (n.* != .ternary) return e.literalText(n);
        const whole = !inside and constant(n);
        if (whole and !e.keepsText(n)) return e.branchNumber(n);
        try e.branchText(n.ternary[1], inside or whole);
        try e.branchText(n.ternary[2], inside or whole);
    }

    fn branchNumber(e: *ExprParser, n: *Node) Error!void {
        switch (n.*) {
            .ternary => |t| {
                try e.branchNumber(t[1]);
                try e.branchNumber(t[2]);
            },
            .constant => |v| if (v == .str) {
                if (try numberOf(e.it, v)) |x| n.* = .{ .constant = x };
            },
            else => {},
        }
    }

    /// An operator for integers names a double in its error, with the
    /// text of the script.
    fn doubleText(e: *ExprParser, n: *Node) void {
        if (n.* == .ternary) {
            e.doubleText(n.ternary[1]);
            e.doubleText(n.ternary[2]);
        } else if (n.* == .constant and n.constant == .double) e.literalText(n);
    }

    /// True when no part of the tree needs the run time.
    fn constant(n: *const Node) bool {
        return switch (n.*) {
            .constant => true,
            .unary => |u| constant(u.a),
            .binary => |b| constant(b.a) and constant(b.b),
            .ternary => |t| constant(t[0]) and constant(t[1]) and constant(t[2]),
            else => false,
        };
    }

    /// True when tclsh does not make a number of the value of `n` at the
    /// end of an expression: a constant in parentheses, an operator, and
    /// some forms of `?:`.
    fn keepsText(e: *ExprParser, n: *const Node) bool {
        if (n.* == .ternary and constant(n) and !isIn(e.in_parens.items, n) and !notNumber(n))
            return !e.converts(n, true, false);
        return !e.converts(n, true, true);
    }

    /// The flag `convert` of tclsh after the code of `n`, for its value
    /// `on` before it (CompileExprTree, generic/tclCompExpr.c). A word
    /// leaves the flag as it is, so the first branch of `?:` has it from
    /// the condition. `folds` is true when a constant part is one value.
    fn converts(e: *ExprParser, n: *const Node, on: bool, folds: bool) bool {
        if (folds and isIn(e.in_parens.items, n)) return false;
        if (isIn(e.signed.items, n)) return false;
        return switch (n.*) {
            .unary, .binary => false,
            .func, .call => true,
            .ternary => |t| {
                if (folds and constant(n) and !notNumber(n)) return false;
                const first = e.converts(t[1], e.converts(t[0], true, folds), folds);
                return e.converts(t[2], true, folds) or first;
            },
            else => on,
        };
    }

    fn isIn(list: []const *Node, n: *const Node) bool {
        for (list) |p| if (p == n) return true;
        return false;
    }

    /// True for a constant `?:` that gives NaN: tclsh cannot fold it.
    fn notNumber(n: *const Node) bool {
        var x = n;
        while (x.* == .ternary) {
            const c = x.ternary[0];
            if (c.* != .constant) return false;
            x = switch (c.constant) {
                .int => |i| x.ternary[if (i != 0) 1 else 2],
                else => return false,
            };
        }
        return x.* == .constant and x.constant == .double and std.math.isNan(x.constant.double);
    }

    fn signedNode(e: *ExprParser, v: Value) Error!*Node {
        const n = try e.node(.{ .constant = v });
        try e.signed.append(e.it.alloc(), n);
        return n;
    }

    /// Notes the text of a number literal when its value prints another way.
    fn numLiteral(e: *ExprParser, v: Value, text: []const u8) Error!*Node {
        const n = try e.node(.{ .constant = v });
        const same = switch (v) {
            .int => |i| blk: {
                var buf: [24]u8 = undefined;
                break :blk std.mem.eql(u8, std.fmt.bufPrint(&buf, "{d}", .{i}) catch "", text);
            },
            .double => std.mem.eql(u8, try e.it.str(v), text),
            else => false,
        };
        if (!same) try e.num_texts.append(e.it.alloc(), .{ n, text, v });
        return n;
    }

    fn binary(e: *ExprParser, min_prec: u8) Error!*Node {
        var left = try e.unary();
        while (true) {
            e.skip();
            const op, const len = e.peekBinOp() orelse break;
            const pr = op.prec();
            if (pr < min_prec) break;
            e.p.pos += len;
            // ** groups from right to left.
            const right = try e.binary(if (op == .pow) pr else pr + 1);
            switch (op) {
                .streq, .strne, .in, .ni, .strlt, .strgt, .strle, .strge, .lt, .gt, .le, .ge => {
                    // A string operator sees the text of a literal, as
                    // in Tcl, where the literal keeps it: `01 eq 1` is 0.
                    try e.branchText(left, false);
                    try e.branchText(right, false);
                },
                // The first power of an integer is the operand itself.
                .pow => if (right.* == .constant and right.constant == .int and right.constant.int == 1) try e.branchText(left, false),
                // So is a rest by a larger integer in Tcl 9.
                .mod => if (e.p.tcl9 and right.* == .constant and right.constant != .int) try e.branchText(left, false),
                else => {},
            }
            switch (op) {
                .mod, .shl, .shr, .bitand, .bitxor, .bitor => {
                    e.doubleText(left);
                    e.doubleText(right);
                },
                else => {},
            }
            left = try e.node(.{ .binary = .{ .op = op, .a = left, .b = right } });
        }
        return left;
    }

    fn unary(e: *ExprParser) Error!*Node {
        if (e.depth >= max_depth) return e.it.fail("the expression is nested too deep", .{});
        e.depth += 1;
        defer e.depth -= 1;
        e.skip();
        if (e.p.pos >= e.p.src.len) return e.it.fail("missing operand at _@_\nin expression \"{s}_@_\"", .{e.p.src});
        const c = e.p.src[e.p.pos];
        const op: ?UnOp = switch (c) {
            '-' => .neg,
            '+' => .pos,
            '!' => .not,
            '~' => .bitnot,
            else => null,
        };
        if (op) |o| {
            e.p.pos += 1;
            const a = try e.unary();
            // Fold a sign into a number literal.
            if (a.* == .constant) {
                switch (a.constant) {
                    // A new node: the old one can be a constant in
                    // parentheses, and that one keeps its text.
                    .int => |i| if (o == .neg) {
                        return e.signedNode(.{ .int = 0 -% i });
                    } else if (o == .pos) return e.signedNode(a.constant),
                    .double => |d| if (!std.math.isNan(d)) {
                        if (o == .neg) {
                            return e.signedNode(.{ .double = -d });
                        } else if (o == .pos) return e.signedNode(a.constant);
                    },
                    else => {},
                }
            }
            if (o == .bitnot) e.doubleText(a);
            return e.node(.{ .unary = .{ .op = o, .a = a } });
        }
        return e.primary();
    }

    fn pfail(e: *ExprParser, err: anyerror) Error {
        if (err == error.OutOfMemory) return error.OutOfMemory;
        return e.fail("{s}", .{e.p.message});
    }

    fn primary(e: *ExprParser) Error!*Node {
        const s = e.p.src;
        const c = s[e.p.pos];
        switch (c) {
            '(' => {
                e.p.pos += 1;
                const n = try e.ternary();
                e.skip();
                if (e.p.pos >= s.len or s[e.p.pos] != ')') return e.fail("unbalanced open paren", .{});
                e.p.pos += 1;
                if (constant(n)) try e.in_parens.append(e.it.alloc(), n);
                return n;
            },
            '$' => {
                const v = (e.p.parseVar() catch |err| return e.pfail(err)) orelse
                    return e.fail("invalid character \"$\"", .{});
                return e.node(.{ .variable = v });
            },
            '[' => {
                // Each command of the expression has the line of its first
                // token, as in Tcl (`TclCompileExprCmd`, `CompileExprTree`
                // in `tclCompExpr.c`).
                const lead = std.mem.indexOfNone(u8, s, " \t\r\n") orelse 0;
                e.p.line = 1 + @as(u32, @intCast(std.mem.count(u8, s[0..lead], "\n")));
                e.p.pos += 1;
                const sc = e.p.parseScript(true) catch |err| return e.pfail(err);
                sc.origin = .expr;
                return e.node(.{ .script = sc });
            },
            '"' => {
                e.p.pos += 1;
                var parts: interp.Parts = .{ .a = e.it.alloc() };
                e.p.parseParts(&parts, .quote) catch |err| return e.pfail(err);
                if (e.p.pos >= s.len) return e.fail("missing \"", .{});
                e.p.pos += 1;
                const list = try parts.finish();
                if (list.len == 0) return e.node(.{ .constant = Value.empty });
                if (list.len == 1 and list[0] == .lit) return e.node(.{ .constant = .{ .str = list[0].lit } });
                return e.node(.{ .parts = list });
            },
            '{' => {
                const text = e.p.parseBraced() catch |err| return e.pfail(err);
                return e.node(.{ .constant = .{ .str = text } });
            },
            else => {},
        }
        if (std.ascii.isDigit(c) or c == '.') {
            var i = e.p.pos;
            var is_int = true;
            // Tcl 9.1 allows `_` between digits and the prefix 0d.
            const t9 = e.it.tcl9();
            if (c == '0' and i + 1 < s.len and (s[i + 1] == 'x' or s[i + 1] == 'X' or s[i + 1] == 'b' or s[i + 1] == 'B' or s[i + 1] == 'o' or s[i + 1] == 'O' or (t9 and (s[i + 1] == 'd' or s[i + 1] == 'D')))) {
                i += 2;
                const start = i;
                while (i < s.len and (std.ascii.isHex(s[i]) or (t9 and s[i] == '_'))) i += 1;
                // ParseLexeme of Tcl: the number is its longest prefix,
                // and an operator word after it ends it: `0b11eq3`.
                const base = std.ascii.toLower(s[e.p.pos + 1]);
                if (base == 'b' or base == 'o') {
                    var k = start;
                    while (k < i and ((s[k] >= '0' and s[k] <= (if (base == 'b') @as(u8, '1') else '7')) or (t9 and s[k] == '_'))) k += 1;
                    if (k < i and k > start) {
                        const save = e.p.pos;
                        e.p.pos = k;
                        const op = e.peekBinOp();
                        e.p.pos = save;
                        if (op != null and std.ascii.isAlphabetic(s[k])) i = k;
                    }
                }
            } else {
                while (i < s.len and (std.ascii.isDigit(s[i]) or (t9 and s[i] == '_'))) i += 1;
                if (i < s.len and s[i] == '.') {
                    is_int = false;
                    i += 1;
                    while (i < s.len and (std.ascii.isDigit(s[i]) or (t9 and s[i] == '_'))) i += 1;
                }
                if (i < s.len and (s[i] == 'e' or s[i] == 'E')) {
                    var j = i + 1;
                    if (j < s.len and (s[j] == '+' or s[j] == '-')) j += 1;
                    if (j < s.len and std.ascii.isDigit(s[j])) {
                        is_int = false;
                        while (j < s.len and (std.ascii.isDigit(s[j]) or (t9 and s[j] == '_'))) j += 1;
                        i = j;
                    }
                }
            }
            const text = s[e.p.pos..i];
            e.p.pos = i;
            if (is_int) {
                if (value.parseIntStrict(text)) |n| return e.numLiteral(.{ .int = n }, text);
                if (try bigint.canonical(e.it, text)) |v| return e.numLiteral(v, text);
                // An integer such as 08 is a bad octal number in Tcl 8.6.
                return e.fail("invalid number \"{s}\"", .{text});
            }
            if (value.parseDouble(text)) |d| return e.numLiteral(.{ .double = d }, text);
            return e.fail("invalid number \"{s}\"", .{text});
        }
        if (std.ascii.isAlphabetic(c) or c == '_') {
            var i = e.p.pos;
            while (i < s.len and (std.ascii.isAlphanumeric(s[i]) or s[i] == '_')) i += 1;
            const name = s[e.p.pos..i];
            // Tcl 9.1 allows a comment between the name and the paren (TIP 582).
            e.p.pos = i;
            e.skip();
            const j = e.p.pos;
            if (j < s.len and s[j] == '(') {
                e.p.pos = j + 1;
                var args: std.ArrayList(*Node) = .empty;
                e.skip();
                if (e.p.pos < s.len and s[e.p.pos] == ')') {
                    e.p.pos += 1;
                } else while (true) {
                    try args.append(e.it.alloc(), try e.ternary());
                    e.skip();
                    if (e.p.pos >= s.len) return e.fail("missing close paren", .{});
                    if (s[e.p.pos] == ',') {
                        e.p.pos += 1;
                    } else if (s[e.p.pos] == ')') {
                        e.p.pos += 1;
                        break;
                    } else return e.fail("missing close paren", .{});
                }
                // A function that a script defined or replaced is a command.
                const full = try std.fmt.allocPrint(e.it.alloc(), "tcl::mathfunc::{s}", .{name});
                const f = std.meta.stringToEnum(Func, name) orelse
                    return e.node(.{ .call = .{ .name = full, .args = args.items } });
                if (f != .clamp and f != .lerp and f != .noise2 and f != .noise3) {
                    const known = e.it.findCommand(full);
                    if (known == null or !mathns.isBuiltinFunc(known.?, f)) {
                        return e.node(.{ .call = .{ .name = full, .args = args.items } });
                    }
                }
                try checkArity(e.it, f, args.items.len);
                // These give back the argument itself in Tcl, with its text.
                if (f == .abs or f == .entier or f == .round) for (args.items) |a| try e.branchText(a, false);
                return e.node(.{ .func = .{ .f = f, .args = args.items } });
            }
            e.p.pos = i;
            if (boolWord(name) != null) return e.node(.{ .constant = .{ .str = name } });
            if (value.parseDouble(name)) |d| return e.node(.{ .constant = .{ .double = d } });
            return e.fail("invalid bareword \"{s}\"", .{name});
        }
        return e.fail("invalid character \"{c}\"", .{c});
    }
};

const boolWord = scalar.boolWord;

/// Parses an expression. The tree lives in the arena of the interpreter.
pub fn compile(it: *Interp, text: []const u8) Error!*Node {
    return parse(it, text) catch |e| {
        if (e != error.TclError) return e;
        const r = try it.str(it.result);
        if (std.mem.startsWith(u8, r, "the expression is")) return e;
        const d = (try diag.diagnose(it, text, isBoolWord)) orelse return e;
        const msg = try diag.message(it.alloc(), text, d);
        const code = d.code orelse return it.fail("{s}", .{msg});
        return it.failCode(try std.fmt.allocPrint(it.alloc(), "TCL PARSE EXPR {s}", .{code}), "{s}", .{msg});
    };
}

/// The line that Tcl adds to the errorInfo after a syntax error of an
/// expression.
pub fn parseInfo(it: *Interp, text: []const u8) ![]const u8 {
    return diag.infoLine(it.alloc(), text);
}

fn isBoolWord(s: []const u8) bool {
    return boolWord(s) != null;
}

fn parse(it: *Interp, text: []const u8) Error!*Node {
    var e: ExprParser = .{ .it = it, .p = .{ .a = it.alloc(), .src = text, .join_halves = it.tcl == .v8_6, .tcl9 = it.tcl != .v8_6 } };
    e.skip();
    if (e.p.pos >= text.len) return it.fail("empty expression\nin expression \"{s}\"", .{text});
    const n = try e.ternary();
    e.skip();
    if (e.p.pos < text.len) return e.fail("invalid character \"{c}\"", .{text[e.p.pos]});
    if (n.* == .binary or n.* == .unary or !e.keepsText(n)) return n;
    try e.branchText(n, false);
    return e.node(.{ .raw = .{ .a = n, .always = !e.converts(n, true, false) } });
}

// ---- The evaluator ----

/// The truth of a value: a number, or a word such as "true" or "off".
/// The error of Tcl for NaN as a boolean, such as the condition of `?:`
/// after `sqrt(-1)` (#1610).
fn notANumber(it: *Interp) Error {
    return it.failCode("TCL VALUE DOUBLE NAN", "floating point value is Not a Number", .{});
}

pub fn truthy(it: *Interp, v: Value) Error!bool {
    const sv: Value = switch (v) {
        .int, .double, .str => v,
        else => .{ .str = try it.str(v) },
    };
    return scalar.truthOf(sv) catch |e| switch (e) {
        error.NotANumber => notANumber(it),
        else => {
            // TclParseNumber of Tcl 8.6 names a bad octal number.
            const octal = if (!it.tcl9() and scalar.looksOctal(sv.str)) " (looks like invalid octal number)" else "";
            return it.failCode("TCL VALUE NUMBER", "expected boolean value but got {s}{s}", .{ try it.gotText(v), octal });
        },
    };
}

/// True for a number that `numberOf` gives as an integer above 64 bits:
/// its text, or its binary form.
pub fn isBig(n: Value) bool {
    return n == .str or n == .big;
}

/// The number of a value: an `int`, a `double`, or a big integer.
/// Null when the value is not a number.
pub fn numberOf(it: *Interp, v: Value) Error!?Value {
    var cur = v;
    while (cur == .list) {
        if (cur.list.len != 1) return null;
        const item = cur.list.items()[0];
        // Tcl takes the number of the single element only when the
        // element needs no quoting as a list item: `[list 5]` is `5`,
        // but `[list { 5}]` is `{ 5}`, which is no number.
        if (!std.mem.eql(u8, try it.listStr(cur.list), try it.str(item))) return null;
        cur = item;
    }
    // A byte of 0x80 or more is not part of a number, in the bytes and
    // in their UTF-8 text, so the bytes parse as the text.
    if (cur == .bytes) {
        // A copy first: the new union overlaps the old one.
        const d = cur.bytes.data;
        cur = .{ .str = d };
    }
    switch (cur) {
        .int, .double, .big => return cur,
        .str => |s| {
            if (value.parseIntStrict(s)) |i| return .{ .int = i };
            if (bigint.isIntegerText(s)) {
                if (try bigint.canonical(it, s)) |n| return n;
            }
            return cur.asNumber();
        },
        .tensor, .series => return null,
        .list, .bytes => unreachable,
    }
}

/// The result form of `expr`: a string that is a number is the number,
/// so `expr {"0x10"}` gives 16.
/// A NaN is not a result, as in Tcl: it is a domain error.
pub fn numberForm(it: *Interp, v: Value) Error!Value {
    const n = switch (v) {
        .str => (try numberOf(it, v)) orelse return v,
        // A list of one word can have the text of a number.
        .list => |l| if (l.len == 1) (try numberOf(it, .{ .str = try it.str(v) })) orelse return v else v,
        else => v,
    };
    if (n == .double and std.math.isNan(n.double)) return domainError(it);
    return n;
}

/// The value of `expr` for the tree `n`. An operator gives a number, or
/// an operand with its text. `written` is true when the expression is
/// one word of the script, with no substitution.
pub fn result(it: *Interp, n: *const Node, written: bool) Error!Value {
    const v = try eval(it, n);
    return switch (n.*) {
        .raw => |x| if (written or x.always) v else numberForm(it, v),
        .binary => v,
        else => numberForm(it, v),
    };
}

/// An integer argument of a command: an `int` or big integer text.
pub fn intArg(it: *Interp, v: Value) Error!Value {
    if (v == .int) return v;
    if (try numberOf(it, v)) |n| if (n != .double) return n;
    return it.failInt(v);
}

/// An integer operand of `incr` and `dict incr`. Tcl reads the value as
/// a number first, so a double in text gives the code `TCL VALUE
/// INTEGER` here, where `intArg` gives `TCL VALUE NUMBER`.
pub fn incrArg(it: *Interp, v: Value) Error!Value {
    if (v == .int) return v;
    const n = try numberOf(it, v);
    if (n) |x| if (x != .double) return x;
    return it.failCode(if (n != null) "TCL VALUE INTEGER" else "TCL VALUE NUMBER", "expected integer but got {s}", .{if (it.tcl9()) try it.gotTextNumber(v) else try it.gotText(v)});
}

/// The part of `incr` that failed in `incrSum`.
pub const IncrFault = enum { none, value, increment };

/// The sum of `incr` and `dict incr`, with the checks in the order of
/// Tcl: the value is a number, the increment is a number, the value is
/// an integer, the increment is an integer (#1609). Tcl 8.6 gives the
/// code TCL VALUE INTEGER for each of them. `fault` gets the failed part.
pub fn incrSum(it: *Interp, cur: Value, by: Value, fault: *IncrFault) Error!Value {
    if (cur == .int and by == .int) return intOp(it, .add, cur.int, by.int);
    const x = try numberOf(it, cur);
    if (x == null) return incrFail(it, cur, .value, fault);
    const y = try numberOf(it, by);
    if (y == null) return incrFail(it, by, .increment, fault);
    if (x.? == .double) return incrFail(it, cur, .value, fault);
    if (y.? == .double) return incrFail(it, by, .increment, fault);
    return addInts(it, x.?, y.?);
}

fn incrFail(it: *Interp, v: Value, part: IncrFault, fault: *IncrFault) Error {
    fault.* = part;
    // Tcl 8.6 reads NaN as an integer that is too large.
    if (!it.tcl9()) if (try numberOf(it, v)) |n| if (n == .double and std.math.isNan(n.double)) {
        const msg = "integer value too large to represent";
        return it.failCode("ARITH IOVERFLOW {" ++ msg ++ "}", msg, .{});
    };
    // Tcl 9.1 keeps the code TCL VALUE NUMBER for a value that is no number.
    if (it.tcl9()) _ = try incrArg(it, v);
    return it.failCode("TCL VALUE INTEGER", "expected integer but got {s}", .{try it.gotText(v)});
}

/// The increment of `incr` as an integer, or null when it is no integer.
pub fn incrQuiet(it: *Interp, v: Value) Error!?Value {
    if (v == .int) return v;
    const n = try numberOf(it, v) orelse return null;
    return if (n == .double) null else n;
}

/// The sum of two integer arguments.
pub fn addInts(it: *Interp, x: Value, y: Value) Error!Value {
    if (x == .int and y == .int) return intOp(it, .add, x.int, y.int);
    return bigint.binary(it, .add, x, y);
}

/// The low 64 bits of an integer argument.
pub fn low64Arg(it: *Interp, v: Value) Error!i64 {
    return bigint.low64(it, try intArg(it, v));
}

/// The side of an operand of a binary operator, for the messages of
/// Tcl 9. An operand of a unary operator or a function has no side.
const Side = enum { none, left, right };

fn num(it: *Interp, v: Value, op: []const u8) Error!Value {
    return numAt(it, v, .none, op);
}

fn numAt(it: *Interp, v: Value, side: Side, op: []const u8) Error!Value {
    switch (v) {
        .int => return v,
        .double => |d| {
            if (std.math.isNan(d)) return nanOperand(it, v, side, op);
            return v;
        },
        else => {
            if (try numberOf(it, v)) |n| {
                if (n == .double and std.math.isNan(n.double)) return nanOperand(it, v, side, op);
                return n;
            }
            const s = try it.str(v);
            if (it.tcl9()) {
                if (try isLongList(it, v, s)) return it.failCode("ARITH DOMAIN list", "cannot use a list as {s}operand of \"{s}\"", .{ ordinal(side), op });
                return operand9(it, "non-numeric string", s, side, op);
            }
            if (s.len == 0) return it.failCode("ARITH DOMAIN {empty string}", "can't use empty string as operand of \"{s}\"", .{op});
            if (badOctal(s)) return it.failCode("ARITH DOMAIN {invalid octal number}", "can't use invalid octal number as operand of \"{s}\"", .{op});
            return it.failCode("ARITH DOMAIN {non-numeric string}", "can't use non-numeric string as operand of \"{s}\"", .{op});
        },
    }
}

fn nanOperand(it: *Interp, v: Value, side: Side, op: []const u8) Error {
    if (it.tcl9()) return operand9(it, "non-numeric floating-point value", try it.str(v), side, op);
    return it.failCode("ARITH DOMAIN {non-numeric floating-point value}", "can't use non-numeric floating-point value as operand of \"{s}\"", .{op});
}

fn ordinal(side: Side) []const u8 {
    return switch (side) {
        .none => "",
        .left => "left ",
        .right => "right ",
    };
}

/// The message of Tcl 9 for an operand of the wrong type: it names the
/// value and the side of the operand.
fn operand9(it: *Interp, comptime what: []const u8, text: []const u8, side: Side, op: []const u8) Error {
    return it.failCode("ARITH DOMAIN {" ++ what ++ "}", "cannot use " ++ what ++ " \"{s}\" as {s}operand of \"{s}\"", .{ text, ordinal(side), op });
}

/// True for a value that Tcl 9 names a list in the message of an operand:
/// a list of more than one word, or a text with space between two words
/// that parses as a list.
fn isLongList(it: *Interp, v: Value, s: []const u8) Error!bool {
    if (v == .list and v.list.len > 1) return true;
    const t = value.trimSpace(s);
    if (std.mem.indexOfAny(u8, t, " \t\n\r\x0b\x0c") == null) return false;
    _ = value.parseList(it.alloc(), s) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.BadList => return false,
    };
    return true;
}

const badOctal = scalar.looksOctal;

/// A numeric operand of the operator `op`, or the error of `expr`.
pub fn operand(it: *Interp, v: Value, op: []const u8) Error!Value {
    return num(it, v, op);
}

/// Checks the count of arguments of a math function.
pub fn checkArity(it: *Interp, f: Func, n: usize) Error!void {
    const ar = f.arity();
    if (n < ar[0]) {
        if ((f == .max or f == .min) and !it.tcl9()) return it.fail("not enough arguments to math function \"{s}\"", .{@tagName(f)});
        return it.failCode("TCL WRONGARGS", "not enough arguments for math function \"{s}\"", .{@tagName(f)});
    }
    if (n > ar[1]) return it.failCode("TCL WRONGARGS", "too many arguments for math function \"{s}\"", .{@tagName(f)});
}

pub fn domainError(it: *Interp) Error {
    return it.failCode("ARITH DOMAIN {domain error: argument not in valid range}", "domain error: argument not in valid range", .{});
}

pub fn toF(v: Value) f64 {
    return switch (v) {
        .int => |i| @floatFromInt(i),
        .double => |d| d,
        .str => |s| std.fmt.parseFloat(f64, s) catch std.math.inf(f64),
        .big => |b| b.toDouble(),
        else => unreachable,
    };
}

/// An operand of an integer operator: an `int` or big integer text.
fn intOnly(it: *Interp, v: Value, op: []const u8) Error!Value {
    return intOnlyAt(it, v, .none, op);
}

fn intOnlyAt(it: *Interp, v: Value, side: Side, op: []const u8) Error!Value {
    const n = try numAt(it, v, side, op);
    if (n == .double) {
        if (it.tcl9()) return operand9(it, "floating-point value", try it.str(v), side, op);
        return it.failCode("ARITH DOMAIN {floating-point value}", "can't use floating-point value as operand of \"{s}\"", .{op});
    }
    return n;
}

fn b2v(b: bool) Value {
    return .{ .int = @intFromBool(b) };
}

/// The integer of a constant or of a plain variable that holds an int,
/// with no copy of a value. Null for all other operands.
inline fn intOperand(it: *Interp, n: *const Node) ?i64 {
    switch (n.*) {
        .constant => |*v| return if (v.* == .int) v.int else null,
        .variable => |*r| {
            if (r.index() != null) return null;
            const c = it.slotCell(r.name, &@constCast(r).hint) orelse return null;
            return if (c.v == .val and c.v.val == .int) c.v.val.int else null;
        },
        else => return null,
    }
}

pub fn eval(it: *Interp, n: *const Node) Error!Value {
    switch (n.*) {
        .constant => |v| return v,
        .variable => |*r| {
            if (r.index() == null) {
                if (it.slotCell(r.name, &@constCast(r).hint)) |c| {
                    if (c.v == .val) return c.v.val;
                }
            }
            return it.readRef(r);
        },
        .script => |s| {
            if (it.traces.hooks.items.len != 0) return @import("trace.zig").evalSubst(it, s);
            return it.evalScript(s);
        },
        .parts => |parts| return .{ .str = try it.concatParts(parts) },
        .unary => |*u| {
            return unaryOp(it, u.op, try eval(it, u.a));
        },
        .raw => |x| return eval(it, x.a),
        .ternary => |*t| {
            return if (try truthy(it, try eval(it, t[0]))) eval(it, t[1]) else eval(it, t[2]);
        },
        .binary => |*b| {
            if (b.op == .land) {
                if (!try truthy(it, try eval(it, b.a))) return b2v(false);
                return b2v(try truthy(it, try eval(it, b.b)));
            }
            if (b.op == .lor) {
                if (try truthy(it, try eval(it, b.a))) return b2v(true);
                return b2v(try truthy(it, try eval(it, b.b)));
            }
            if (intOperand(it, b.a)) |xi| {
                if (intOperand(it, b.b)) |yi| return intOp(it, b.op, xi, yi);
            }
            const x = try eval(it, b.a);
            const y = try eval(it, b.b);
            // The fast path: two integers.
            if (x == .int and y == .int) return intOp(it, b.op, x.int, y.int);
            return binaryOp(it, b.op, x, y);
        },
        .func => |*f| return callFunc(it, f.f, f.args),
        .call => |*f| {
            const argv = try it.alloc().alloc(Value, f.args.len + 1);
            argv[0] = .{ .str = f.name };
            for (f.args, argv[1..]) |arg, *out| out.* = try eval(it, arg);
            return it.callWords(argv);
        },
    }
}

/// Applies a unary operator to a value.
pub fn unaryOp(it: *Interp, op: UnOp, v: Value) Error!Value {
    switch (op) {
        .not => {
            if (try numberOf(it, v)) |n| {
                if (n == .double and std.math.isNan(n.double)) return nanOperand(it, v, .none, "!");
            }
            const t = truthy(it, v) catch |err| {
                if (err != error.TclError) return err;
                _ = try num(it, v, "!");
                return err;
            };
            return b2v(!t);
        },
        .bitnot => {
            const x = try intOnly(it, v, "~");
            return if (x == .int) .{ .int = ~x.int } else bigint.bitNot(it, x);
        },
        .neg => {
            const x = try num(it, v, "-");
            return switch (x) {
                .int => |i| if (i == std.math.minInt(i64)) bigint.negate(it, x) else .{ .int = -i },
                .double => |d| .{ .double = -d },
                else => bigint.negate(it, x),
            };
        },
        .pos => return num(it, v, "+"),
    }
}

/// The slow path of an integer operator that overflowed.
pub noinline fn overflowOp(it: *Interp, op: BinOp, x: i64, y: i64) Error!Value {
    @branchHint(.cold);
    return bigint.binary(it, op, .{ .int = x }, .{ .int = y });
}

pub fn intOp(it: *Interp, op: BinOp, x: i64, y: i64) Error!Value {
    switch (op) {
        .add => {
            const r = @addWithOverflow(x, y);
            if (r[1] != 0) return overflowOp(it, op, x, y);
            return .{ .int = r[0] };
        },
        .sub => {
            const r = @subWithOverflow(x, y);
            if (r[1] != 0) return overflowOp(it, op, x, y);
            return .{ .int = r[0] };
        },
        .mul => {
            const r = @mulWithOverflow(x, y);
            if (r[1] != 0) return overflowOp(it, op, x, y);
            return .{ .int = r[0] };
        },
        .div => {
            if (y == 0) return it.failCode("ARITH DIVZERO {divide by zero}", "divide by zero", .{});
            if (y == -1) return if (x == std.math.minInt(i64)) bigint.negate(it, .{ .int = x }) else .{ .int = -x };
            return .{ .int = @divFloor(x, y) };
        },
        .mod => {
            if (y == 0) return it.failCode("ARITH DIVZERO {divide by zero}", "divide by zero", .{});
            if (y == -1) return .{ .int = 0 };
            // The sign of the result is the sign of the divisor.
            // The product of a floored quotient can overflow, so this
            // uses the remainder.
            const rem = @rem(x, y);
            return .{ .int = if (rem != 0 and (rem < 0) != (y < 0)) rem + y else rem };
        },
        .pow => {
            if (y < 0) {
                if (x == 0) return it.failCode("ARITH DOMAIN {exponentiation of zero by negative power}", "exponentiation of zero by negative power", .{});
                if (x == 1) return .{ .int = 1 };
                if (x == -1) return .{ .int = if (@mod(y, 2) == 0) 1 else -1 };
                return .{ .int = 0 };
            }
            var r: i64 = 1;
            var base = x;
            var e: u64 = @intCast(y);
            while (e != 0) {
                if (e & 1 != 0) {
                    const m = @mulWithOverflow(r, base);
                    if (m[1] != 0) return overflowOp(it, op, x, y);
                    r = m[0];
                }
                e >>= 1;
                if (e == 0) break;
                const sq = @mulWithOverflow(base, base);
                if (sq[1] != 0) return overflowOp(it, op, x, y);
                base = sq[0];
            }
            return .{ .int = r };
        },
        .shl => {
            if (y < 0) return it.fail("negative shift argument", .{});
            if (x == 0) return .{ .int = 0 };
            if (y < 64) {
                const r = x << @intCast(y);
                if (r >> @intCast(y) == x) return .{ .int = r };
            }
            return overflowOp(it, op, x, y);
        },
        .shr => {
            if (y < 0) return it.fail("negative shift argument", .{});
            return .{ .int = if (y >= 64) (if (x < 0) -1 else 0) else x >> @intCast(y) };
        },
        .lt => return b2v(x < y),
        .gt => return b2v(x > y),
        .le => return b2v(x <= y),
        .ge => return b2v(x >= y),
        .eq => return b2v(x == y),
        .ne => return b2v(x != y),
        .bitand => return .{ .int = x & y },
        .bitxor => return .{ .int = x ^ y },
        .bitor => return .{ .int = x | y },
        .streq => return b2v(x == y),
        .strne => return b2v(x != y),
        .in, .ni, .strlt, .strgt, .strle, .strge => return binaryOp(it, op, .{ .int = x }, .{ .int = y }),
        .land, .lor => unreachable,
    }
}

/// The order of the string forms of `x` and `y`. Two byte arrays compare
/// their bytes: the order of the bytes is the order of the UTF-8 texts.
/// The text of a byte array is not made for the compare.
pub fn textOrder(it: *Interp, x: Value, y: Value) Error!std.math.Order {
    // The text of a tensor is never empty, so a compare with the empty
    // string makes no text: `$t eq ""` copies no tensor from the GPU.
    if (x == .tensor and y == .str and y.str.len == 0) return .gt;
    if (y == .tensor and x == .str and x.str.len == 0) return .lt;
    // A byte array and a string compare with no string form of the
    // byte array.
    if (x == .bytes) {
        if (y == .bytes) return value.orderBytes(x.bytes.data, y.bytes.data);
        if (x.bytes.str == null) return value.orderBytesText(x.bytes.data, try it.str(y));
    } else if (y == .bytes and y.bytes.str == null) {
        return value.orderBytesText(y.bytes.data, try it.str(x)).invert();
    }
    return value.orderBytes(try it.str(x), try it.str(y));
}

pub fn binaryOp(it: *Interp, op: BinOp, x: Value, y: Value) Error!Value {
    switch (op) {
        .streq, .strne => {
            return b2v((try textOrder(it, x, y) == .eq) == (op == .streq));
        },
        .strlt, .strgt, .strle, .strge => {
            const order = try textOrder(it, x, y);
            return b2v(switch (op) {
                .strlt => order == .lt,
                .strgt => order == .gt,
                .strle => order != .gt,
                else => order != .lt,
            });
        },
        .in, .ni => {
            const sx = try it.str(x);
            var found = false;
            for (try it.list(y)) |el| {
                if (std.mem.eql(u8, sx, try it.str(el))) {
                    found = true;
                    break;
                }
            }
            return b2v(found == (op == .in));
        },
        .lt, .gt, .le, .ge, .eq, .ne => {
            const nx = try numberOf(it, x);
            const ny = try numberOf(it, y);
            var order: std.math.Order = undefined;
            if (nx != null and ny != null) {
                if (nx.? == .int and ny.? == .int) return intOp(it, op, nx.?.int, ny.?.int);
                if (isBig(nx.?) or isBig(ny.?)) {
                    order = try bigint.compare(it, nx.?, ny.?) orelse return b2v(op == .ne);
                } else {
                    order = floatOrder(nx.?, ny.?) orelse return b2v(op == .ne);
                }
            } else {
                order = try textOrder(it, x, y);
            }
            return b2v(switch (op) {
                .lt => order == .lt,
                .gt => order == .gt,
                .le => order != .gt,
                .ge => order != .lt,
                .eq => order == .eq,
                else => order != .eq,
            });
        },
        .shl, .shr, .bitand, .bitxor, .bitor, .mod => {
            const name = op.text();
            const nx = try intOnlyAt(it, x, .left, name);
            const ny = try intOnlyAt(it, y, .right, name);
            if (nx == .int and ny == .int) return intOp(it, op, nx.int, ny.int);
            // Tcl 9 gives the left operand itself when the right one is
            // past 64 bits and has the same sign.
            if (op == .mod and nx == .int and nx.int != 0 and it.tcl9()) {
                if ((nx.int < 0) == ((try bigint.compare(it, ny, .{ .int = 0 })) == .lt)) return x;
            }
            return bigint.binary(it, op, nx, ny);
        },
        .add, .sub, .mul, .div, .pow => {
            const name = op.text();
            const nx = try numAt(it, x, .left, name);
            const ny = try numAt(it, y, .right, name);
            if (op == .pow and ny == .int and ny.int == 1 and nx != .double) return x;
            if (nx == .int and ny == .int) return intOp(it, op, nx.int, ny.int);
            if (nx != .double and ny != .double) return bigint.binary(it, op, nx, ny);
            const fx = toF(nx);
            const fy = toF(ny);
            const r = switch (op) {
                .add => fx + fy,
                .sub => fx - fy,
                .mul => fx * fy,
                .div => fx / fy,
                else => blk: {
                    if (fx == 0 and fy < 0) return it.failCode("ARITH DOMAIN {exponentiation of zero by negative power}", "exponentiation of zero by negative power", .{});
                    break :blk libm.pow(f64, fx, fy);
                },
            };
            // A NaN result, such as 0.0 / 0 or Inf - Inf, is a domain
            // error in Tcl.
            if (std.math.isNan(r)) return domainError(it);
            return .{ .double = r };
        },
        .land, .lor => unreachable,
    }
}

/// The whole part of a number as an integer of any size.
fn toEntier(it: *Interp, x: Value) Error!Value {
    if (x != .double) return x;
    const d = x.double;
    if (std.math.isNan(d) or std.math.isInf(d)) return it.failCode("ARITH IOVERFLOW {integer value too large to represent}", "integer value too large to represent", .{});
    return bigint.fromDouble(it, d);
}

/// The order of two numbers, or null when one is NaN.
fn orderOf(it: *Interp, x: Value, y: Value) Error!?std.math.Order {
    if (x == .int and y == .int) return std.math.order(x.int, y.int);
    if (isBig(x) or isBig(y)) return bigint.compare(it, x, y);
    return floatOrder(x, y);
}

/// The order of two numbers when one is a double, or null when one is
/// NaN. An integer and a double compare exactly, as in Tcl: an integer
/// above 2^53 does not round to the nearest double first (ztcl#2475).
fn floatOrder(x: Value, y: Value) ?std.math.Order {
    if (x == .int and y == .double) return intDoubleOrder(x.int, y.double);
    if (x == .double and y == .int) return if (intDoubleOrder(y.int, x.double)) |o| o.invert() else null;
    const fx = toF(x);
    const fy = toF(y);
    if (std.math.isNan(fx) or std.math.isNan(fy)) return null;
    return std.math.order(fx, fy);
}

/// The exact order of an integer and a double: the integer part of the
/// double as an integer first, then its fraction.
fn intDoubleOrder(i: i64, d: f64) ?std.math.Order {
    if (std.math.isNan(d)) return null;
    // Each integer is below 2^63 and at or above -2^63.
    if (d >= 0x1p63) return .lt;
    if (d < -0x1p63) return .gt;
    const t = @trunc(d);
    const o = std.math.order(i, @as(i64, @intFromFloat(t)));
    if (o != .eq) return o;
    return std.math.order(0.0, d - t);
}

/// One step of the generator of `rand()`: the minimal standard generator
/// of Park and Miller, as `TclRand` of `generic/tclBasic.c` in Tcl 9.1.0
/// has it, so a seed gives the numbers of tclsh (#1673). The seed stays
/// from 1 to 2^31 - 2.
pub fn nextRand(it: *Interp) Error!f64 {
    if (it.rand_fresh) {
        it.rand_fresh = false;
        // A first `rand()` with no `srand` takes its seed from the host
        // entropy, as tclsh takes one from the clock (`ExprRandFunc` of
        // `generic/tclBasic.c`). `setSeed` fixes the seed for tests.
        // A recorded run keeps the seed on its tape. A host with no
        // entropy at all keeps the seed 1.
        var ctx: SeedCtx = .{ .host = it.hosts.random };
        if (try @import("tape.zig").bytes(it, .random, &ctx, fillSeed)) |b| {
            if (b.len == 4) it.rand_state = seedOf(std.mem.readInt(u32, b[0..4], .little));
        }
    }
    const s: i64 = @intCast(it.rand_state);
    const tmp = @divTrunc(s, rand_iq);
    var n = rand_ia * (s - tmp * rand_iq) - rand_ir * tmp;
    if (n < 0) n += rand_im;
    it.rand_state = @intCast(n);
    return @as(f64, @floatFromInt(n)) * (1.0 / @as(f64, rand_im));
}

const SeedCtx = struct { host: ?interp.RandomHost };

/// Four bytes of entropy: the host of the embedder first, else the
/// system. Null when neither exists.
fn fillSeed(ctx: ?*anyopaque, al: std.mem.Allocator) std.mem.Allocator.Error!?[]const u8 {
    const c: *const SeedCtx = @ptrCast(@alignCast(ctx.?));
    const buf = try al.alloc(u8, 4);
    if (c.host) |h| {
        if (h.fill(h.ctx, buf)) return buf;
    }
    switch (@import("builtin").os.tag) {
        .linux, .macos, .ios, .windows, .wasi => @import("isoproto.zig").entropy(buf),
        else => {
            al.free(buf);
            return null;
        },
    }
    return buf;
}

/// Fixes the seed of `rand()` as `srand(n)` does, for tests and replay
/// (`--seed N` of the `ztcl` program).
pub fn setSeed(it: *Interp, n: u64) void {
    it.rand_fresh = false;
    it.rand_state = seedOf(n);
}

/// The seed of the low 31 bits of `n`. A seed of 0 or 0x7FFFFFFF changes
/// by `rand_mask`, as in `srand`.
fn seedOf(n: u64) u64 {
    var seed = n & 0x7FFFFFFF;
    if (seed == 0 or seed == 0x7FFFFFFF) seed ^= rand_mask;
    return seed;
}

const rand_ia = 16807;
const rand_im = 2147483647;
const rand_iq = 127773;
const rand_ir = 2836;
const rand_mask = 123459876;

/// `srand(SEED)`, as `ExprSrandFunc` of `generic/tclBasic.c`: the seed
/// is the low 31 bits of an integer of any size, a seed of 0 or
/// 0x7FFFFFFF changes by `rand_mask`, and the result is the first
/// `rand()` of the new seed. A seed that is no integer, such as 1.5, is
/// an error: in Tcl 8.6 the one of `Tcl_GetWideIntFromObj`, and in Tcl
/// 9.1 an error with no message and the code NONE, as tclsh 9.1.0 gives
/// it (it reads the seed with no interp).
fn srandOf(it: *Interp, v: Value) Error!Value {
    const n = (try seedBits(it, v)) orelse {
        if (it.tcl9()) return it.failCode("NONE", "", .{});
        const t = try it.str(v);
        const code = if (v == .double or value.parseDouble(value.trimSpace(t)) != null) "TCL VALUE INTEGER" else "TCL VALUE NUMBER";
        return it.failCode(code, "expected integer but got \"{s}\"", .{t});
    };
    it.rand_state = seedOf(@bitCast(n));
    it.rand_fresh = false;
    return .{ .double = try nextRand(it) };
}

/// The low 64 bits of an integer of any size, or null when `v` is no
/// integer.
fn seedBits(it: *Interp, v: Value) Error!?i64 {
    switch (v) {
        .int => |i| return i,
        .double => return null,
        else => {
            const t = value.trimSpace(try it.str(v));
            if (value.parseInt(t)) |i| return i;
            if (bigint.isIntegerText(t)) return try bigint.low64(it, .{ .str = t });
            return null;
        },
    }
}

pub fn callFunc(it: *Interp, f: Func, args: []const *Node) Error!Value {
    var small: [8]Value = undefined;
    const vals = if (args.len <= small.len) small[0..args.len] else try it.alloc().alloc(Value, args.len);
    for (args, vals) |a, *v| v.* = try eval(it, a);
    return applyFunc(it, f, vals);
}

/// A number argument of the function `f`. The name of `f` is only for
/// the message of an error, so the common case does not make it.
inline fn numOf(it: *Interp, v: Value, f: Func) Error!Value {
    switch (v) {
        .int => return v,
        .double => |d| if (!std.math.isNan(d)) return v,
        else => {},
    }
    // Tcl 8.6 reads an argument with `Tcl_GetDoubleFromObj`, which
    // rejects NaN. `min` and `max` are procs there, with no code.
    // Tcl 9.1 reads them the same way (ExprMathFunc, tclBasic.c), and
    // its `min` and `max` read each argument as a number
    // (tclBasic.c, ExprMaxMinFunc), with an error code.
    if (try numberOf(it, v)) |n| if (n == .double and std.math.isNan(n.double)) {
        if ((f == .max or f == .min) and !it.tcl9()) return it.fail("floating point value is Not a Number", .{});
        return notANumber(it);
    };
    if (try numberOf(it, v) == null) return funcArgError(it, v, f);
    return num(it, v, @tagName(f));
}

/// The error of Tcl 8.6 for an argument of `f` that is no number. The
/// functions of tclBasic.c read it with Tcl_GetDoubleFromObj or
/// Tcl_GetNumberFromObj, and not as an operand. `min` and `max` are
/// procs of tcl::mathfunc there, so the code stays NONE.
fn funcArgError(it: *Interp, v: Value, f: Func) Error {
    const s = try it.str(v);
    const what = switch (f) {
        .abs, .entier, .int, .isqrt, .round, .wide => "number",
        else => "floating-point number",
    };
    const octal = if (badOctal(value.trimSpace(s))) " (looks like invalid octal number)" else "";
    if (it.tcl9()) {
        const got = try it.gotText(v);
        if (f == .max or f == .min) return it.failCode("TCL VALUE NUMBER", "expected number but got {s}{s}", .{ got, octal });
        return it.failCode("TCL VALUE NUMBER", "expected {s} but got {s}{s}", .{ what, got, octal });
    }
    if (f == .max or f == .min) return it.fail("expected {s} but got \"{s}\"{s}", .{ what, s, octal });
    return it.failCode("TCL VALUE NUMBER", "expected {s} but got \"{s}\"{s}", .{ what, s, octal });
}

/// The double at or above the integer `x` when `up`, else the one at or
/// below it. `near` is the double nearest to `x`, which can be on the
/// other side of an integer above 2^53 (#2586).
fn roundInt(it: *Interp, x: Value, near: f64, up: bool) Error!f64 {
    if (@abs(near) < 1 << 53) return near;
    // An integer past the largest double is on the inner side of infinity.
    const past: std.math.Order = if (std.math.isInf(near))
        (if (near > 0) .gt else .lt)
    else
        try orderOf(it, try toEntier(it, .{ .double = near }), x) orelse return near;
    if (up) return if (past == .lt) std.math.nextAfter(f64, near, std.math.inf(f64)) else near;
    return if (past == .gt) std.math.nextAfter(f64, near, -std.math.inf(f64)) else near;
}

/// The built-in function `f` of `expr` on the values of its arguments,
/// for the tree of an expression (`callFunc`) and the bytecode
/// (`vm.opMathFunc`). The parser checked the count of the arguments.
pub fn applyFunc(it: *Interp, f: Func, vals: []const Value) Error!Value {
    var buf: [3]Value = undefined;
    if (f == .max or f == .min) {
        var best = try numOf(it, vals[0], f);
        for (vals[1..]) |a| {
            const v = try numOf(it, a, f);
            const o = try orderOf(it, v, best) orelse continue;
            if (o == (if (f == .min) std.math.Order.lt else std.math.Order.gt)) best = v;
        }
        return best;
    }
    if (f == .bool) return b2v(try truthy(it, vals[0]));
    // A seed must be an integer, with the errors of Tcl, before the
    // check of a number.
    if (f == .srand) return srandOf(it, vals[0]);
    // One number is read by its fields. The instruction before wrote its
    // words and its tag with separate stores, and a load of the whole value
    // waits until these stores are complete (#2528).
    const one: ?Value = if (vals.len != 1) null else switch (vals[0]) {
        .int => |i| .{ .int = i },
        .double => |d| if (std.math.isNan(d)) null else .{ .double = d },
        else => null,
    };
    if (one == null) for (vals, 0..) |a, i| {
        buf[i] = try numOf(it, a, f);
    };
    const x = one orelse if (vals.len > 0) buf[0] else Value{ .int = 0 };
    const fx = toF(x);
    const d: f64 = switch (f) {
        .abs => return switch (x) {
            // ExprAbsFunc of Tcl gives back the argument itself when it is
            // not negative, so `abs { 0x0}` keeps its text. The integer 0
            // written as -0 gives 0. An `int` needs no text for the check:
            // the text would cost memory that the compiled code does not use.
            .int => |i| if (i == std.math.minInt(i64)) bigint.negate(it, x) else if (i > 0 or (i == 0 and (vals[0] == .int or std.mem.indexOfScalar(u8, try it.str(vals[0]), '-') == null))) vals[0] else .{ .int = if (i < 0) -i else i },
            .double => |dv| if (dv > 0 or (dv == 0 and !std.math.signbit(dv))) vals[0] else .{ .double = @abs(fx) },
            else => bigint.abs(it, x),
        },
        // In Tcl 9, int() keeps each digit, as entier() does (TIP 514).
        // wide() keeps the low 64 bits in each version.
        .int, .wide => {
            const whole = try toEntier(it, x);
            if (f == .int and it.tcl9()) return whole;
            return .{ .int = try bigint.low64(it, whole) };
        },
        // ExprEntierFunc gives back an integer argument itself.
        .entier => return if (x == .double) toEntier(it, x) else vals[0],
        .round => {
            // ExprRoundFunc of Tcl gives back an integer argument itself.
            if (x != .double) return vals[0];
            return toEntier(it, .{ .double = @round(fx) });
        },
        .isqrt => {
            if (fx < 0) return it.failCode("ARITH DOMAIN {domain error: argument not in valid range}", "square root of negative argument", .{});
            return bigint.isqrt(it, try toEntier(it, x));
        },
        .srand => unreachable,
        .rand => try nextRand(it),
        .double => fx,
        .acos => std.math.acos(fx),
        .asin => std.math.asin(fx),
        .atan => std.math.atan(fx),
        .atan2 => std.math.atan2(fx, toF(buf[1])),
        .ceil => if (x == .double) @ceil(fx) else try roundInt(it, x, fx, true),
        .floor => if (x == .double) @floor(fx) else try roundInt(it, x, fx, false),
        .cos => libm.cos(fx),
        .cosh => libm.cosh(fx),
        .exp => libm.exp(fx),
        .fmod => @rem(fx, toF(buf[1])),
        .hypot => std.math.hypot(fx, toF(buf[1])),
        .log => libm.log(fx),
        .log10 => libm.log10(fx),
        .pow => libm.pow(f64, fx, toF(buf[1])),
        .sin => libm.sin(fx),
        .sinh => libm.sinh(fx),
        // ExprSqrtFunc of Tcl: an integer too big for a double takes the
        // integer root, as `sqrt(1e616 as an integer)` is 1e308.
        .sqrt => if (std.math.isPositiveInf(fx) and x != .int and x != .double) toF(try bigint.isqrt(it, x)) else @sqrt(fx),
        .tan => libm.tan(fx),
        .tanh => std.math.tanh(fx),
        .clamp => clamp(fx, toF(buf[1]), toF(buf[2])),
        .lerp => fx + (toF(buf[1]) - fx) * toF(buf[2]),
        .noise2 => noise.noise3Seed(it.noise_seed, fx, toF(buf[1]), 0),
        .noise3 => noise.noise3Seed(it.noise_seed, fx, toF(buf[1]), toF(buf[2])),
        .max, .min, .bool => unreachable,
    };
    // `sqrt` of a negative number gives NaN to the next operator, as in
    // Tcl (#1610). NaN as the result of the whole expression or as an
    // operand of arithmetic is then the error.
    if (std.math.isNan(d) and f != .sqrt) return domainError(it);
    return .{ .double = d };
}

test "minF, maxF, and clamp give a fixed result for zeros and NaN" {
    const bits = struct {
        fn of(x: f64) u64 {
            return @bitCast(x);
        }
    }.of;
    const nan = std.math.nan(f64);
    try std.testing.expectEqual(bits(-0.0), bits(maxF(-0.0, 0.0)));
    try std.testing.expectEqual(bits(0.0), bits(minF(0.0, -0.0)));
    try std.testing.expectEqual(bits(-0.0), bits(clamp(-0.0, 0.0, 1.0)));
    try std.testing.expectEqual(bits(0.0), bits(clamp(0.0, -2e9, -0.0)));
    try std.testing.expectEqual(bits(2.0), bits(maxF(nan, 2.0)));
    try std.testing.expectEqual(bits(2.0), bits(maxF(2.0, nan)));
    try std.testing.expectEqual(bits(0.5), bits(clamp(nan, 0.5, 1.0)));
}

test "abs(0) allocates no memory (ztcl#2599)" {
    // The text of the 0 used 17 bytes for each call.
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.gc.on = false;
    _ = try it.eval("proc f {n} {for {set i 0} {$i < $n} {incr i} {set s [expr {abs($i & 1)}]}; set s}; f 10");
    const before = it.memUsed();
    _ = try it.eval("f 20000");
    try std.testing.expect(it.memUsed() < before + 20_000);
}

test "rand() takes a seed from the system, and setSeed fixes it (#2116)" {
    const first = struct {
        fn of(seed: ?u64, script: []const u8) !f64 {
            var it: Interp = undefined;
            try it.init(std.testing.allocator);
            defer it.deinit();
            if (seed) |n| setSeed(&it, n);
            const v = try it.eval(script);
            return std.fmt.parseFloat(f64, try it.str(v));
        }
    }.of;
    // A fixed seed of 1 gives the numbers of srand(1).
    try std.testing.expectEqual(@as(f64, 7.826369259425611e-6), try first(1, "expr {rand()}"));
    // Two interpreters start at two seeds. The chance of one seed in both
    // is 1 in 2^31.
    const a = try first(null, "expr {rand()}");
    const b = try first(null, "expr {rand()}");
    try std.testing.expect(a != b);
    // srand sets the seed in both cases.
    try std.testing.expectEqual(@as(f64, 0.2630755762863325), try first(null, "expr {srand(2)}; expr {rand()}"));
}

test "a one-element list that needs quoting is no number (ztcl#2599)" {
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    try std.testing.expectEqualStrings("cannot use a list as left operand of \"+\"", try it.str(try it.eval("catch {expr {[list { 5}]+1}} m; set m")));
    try std.testing.expectEqualStrings("cannot use non-numeric string \"abc\" as left operand of \"+\"", try it.str(try it.eval("catch {expr {[list abc]+1}} m; set m")));
    // A list whose element needs no quoting is the number of that element.
    try std.testing.expectEqualStrings("6", try it.str(try it.eval("expr {[list 5]+1}")));
}

test "unary plus on a NaN literal gives the error of Tcl (ztcl#2599)" {
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.setTclVersion(.v9_1);
    try std.testing.expectEqualStrings("cannot use non-numeric floating-point value \"NaN\" as operand of \"+\"", try it.str(try it.eval("catch {expr {(+(NaN)) ne 1}} m; set m")));
}
