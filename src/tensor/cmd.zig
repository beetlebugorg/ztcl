//! The module `ztcl::tensor`: the commands on the tensor value.
//!
//! A tensor is a kind of `Value` (`tensor/value.zig`). Each command gets
//! the typed buffer of a tensor argument with no conversion, checks the
//! dtypes and the shapes, makes a new tensor for its result, and calls
//! one kernel of `kernels.zig`. A command never writes to a tensor that
//! it got, so a tensor has value semantics with no copy.
//!
//! An argument that is not a tensor value is read from the string form
//! `tensor DTYPE SHAPE VALUES`. Each element of VALUES is read as a
//! number of the dtype. The binary operators also take a plain number
//! for one operand: it is a scalar of the dtype of the other operand.
//!
//! Limits and checks:
//! - A shape has at most 8 dimensions. The count of elements and the
//!   count of bytes use checked arithmetic, and a shape whose count
//!   overflows gives an error.
//! - The memory of a tensor comes from the heap of the interpreter, so
//!   the memory limit counts it.
//! - A command charges the compute limit before the kernel runs: one
//!   compute unit for each 512 element operations (`elem_units` bytes of
//!   work each, see `cmds.chargeWork`). A matmul of n by m and m by k has
//!   n * m * k operations. The count depends only on the shapes, so it is
//!   the same with and without the JIT and in each build mode.
//! - An index of `pick`, `unpick`, `onehot`, `gather`, and `slice` is
//!   checked before the kernel reads or writes.
//! - `read` reads a channel, so it works only when the embedder turns on
//!   the capability `channels`. With no channel, no name finds one.
//! - `linear` runs its parts on at most `Interp.tensor_threads` threads.
//!   The bits and the charge do not depend on the count.
//! - `concat` to a tensor of `reserve` writes the new rows in the spare
//!   room of its block when no other tensor extends past it (`tv.Room`).
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("../interp.zig");
const mods = @import("../modules.zig");
const cmds = @import("../cmds.zig");
const more = @import("../more.zig");
const value = @import("../value.zig");
const tv = value.tensor;
const k = @import("kernels.zig");
const point = @import("../point.zig");
const chan = @import("../chan.zig");
const pool = @import("pool.zig");
const gpu = @import("gpu.zig");
const causal = @import("causal.zig");
const ptx_attn = @import("ptx_attn.zig");
const ptx = @import("ptx.zig");
const Interp = interp.Interp;
const Error = interp.Error;
const Cmd = interp.Cmd;
const Value = value.Value;
const Tensor = tv.Tensor;
const DType = tv.DType;

/// The bytes of work of each kind of element operation.
const W = tv.work;

fn binWork(op: k.BinOp) usize {
    return switch (op) {
        .div => W.div,
        .pow => W.pow,
        else => W.cheap,
    };
}

fn unWork(op: k.UnOp) usize {
    return switch (op) {
        .sqrt, .recip => W.div,
        .exp, .log, .tanh, .sigmoid, .sin, .cos => W.math,
        else => W.cheap,
    };
}

const Sub = struct { name: []const u8, f: interp.NativeFn };

const subs = [_]Sub{
    .{ .name = "of", .f = cmdOf },
    .{ .name = "full", .f = cmdFull },
    .{ .name = "zeros", .f = cmdZeros },
    .{ .name = "ones", .f = cmdOnes },
    .{ .name = "scalar", .f = cmdScalar },
    .{ .name = "arange", .f = cmdArange },
    .{ .name = "rand", .f = cmdRand },
    .{ .name = "randn", .f = cmdRandn },
    .{ .name = "perm", .f = cmdPerm },
    .{ .name = "frombytes", .f = cmdFrombytes },
    .{ .name = "raw", .f = cmdRaw },
    .{ .name = "read", .f = cmdRead },
    .{ .name = "bytes", .f = cmdBytes },
    .{ .name = "shape", .f = cmdShape },
    .{ .name = "dtype", .f = cmdDtype },
    .{ .name = "rank", .f = cmdRank },
    .{ .name = "size", .f = cmdSize },
    .{ .name = "item", .f = cmdItem },
    .{ .name = "flat", .f = cmdFlat },
    .{ .name = "tolist", .f = cmdTolist },
    .{ .name = "equal", .f = cmdEqual },
    .{ .name = "check", .f = cmdCheck },
    .{ .name = "reshape", .f = cmdReshape },
    .{ .name = "slice", .f = cmdSlice },
    .{ .name = "rows", .f = cmdRows },
    .{ .name = "gather", .f = cmdGather },
    .{ .name = "concat", .f = cmdConcat },
    .{ .name = "reserve", .f = cmdReserve },
    .{ .name = "cast", .f = cmdCast },
    .{ .name = "transpose", .f = cmdTranspose },
    .{ .name = "rowbytes", .f = cmdRowbytes },
    .{ .name = "fromrows", .f = cmdFromrows },
    .{ .name = "add", .f = Bin(.add, "add") },
    .{ .name = "sub", .f = Bin(.sub, "sub") },
    .{ .name = "mul", .f = Bin(.mul, "mul") },
    .{ .name = "div", .f = Bin(.div, "div") },
    .{ .name = "pow", .f = Bin(.pow, "pow") },
    .{ .name = "maximum", .f = Bin(.max, "maximum") },
    .{ .name = "minimum", .f = Bin(.min, "minimum") },
    .{ .name = "gt", .f = Bin(.gt, "gt") },
    .{ .name = "lt", .f = Bin(.lt, "lt") },
    .{ .name = "ge", .f = Bin(.ge, "ge") },
    .{ .name = "le", .f = Bin(.le, "le") },
    .{ .name = "eq", .f = Bin(.eq, "eq") },
    .{ .name = "neg", .f = Un(.neg, "neg") },
    .{ .name = "abs", .f = Un(.abs, "abs") },
    .{ .name = "exp", .f = Un(.exp, "exp") },
    .{ .name = "log", .f = Un(.log, "log") },
    .{ .name = "sqrt", .f = Un(.sqrt, "sqrt") },
    .{ .name = "tanh", .f = Un(.tanh, "tanh") },
    .{ .name = "sigmoid", .f = Un(.sigmoid, "sigmoid") },
    .{ .name = "relu", .f = Un(.relu, "relu") },
    .{ .name = "step", .f = Un(.step, "step") },
    .{ .name = "square", .f = Un(.square, "square") },
    .{ .name = "sign", .f = Un(.sign, "sign") },
    .{ .name = "sin", .f = Un(.sin, "sin") },
    .{ .name = "cos", .f = Un(.cos, "cos") },
    .{ .name = "recip", .f = Un(.recip, "recip") },
    .{ .name = "sum", .f = Red(.sum, "sum") },
    .{ .name = "mean", .f = Red(.mean, "mean") },
    .{ .name = "max", .f = Red(.max, "max") },
    .{ .name = "min", .f = Red(.min, "min") },
    .{ .name = "argmax", .f = Red(.argmax, "argmax") },
    .{ .name = "prod", .f = Red(.prod, "prod") },
    .{ .name = "matmul", .f = cmdMatmul },
    .{ .name = "linear", .f = cmdLinear },
    .{ .name = "tmatmul", .f = cmdTmatmul },
    .{ .name = "ungather", .f = cmdUngather },
    .{ .name = "scatter", .f = cmdScatter },
    .{ .name = "window", .f = cmdWindow },
    .{ .name = "unwindow", .f = cmdUnwindow },
    .{ .name = "adam", .f = cmdAdam },
    .{ .name = "sgd", .f = cmdSgd },
    .{ .name = "attention", .f = cmdAttention },
    .{ .name = "causal", .f = cmdCausal },
    .{ .name = "causalgrad", .f = cmdCausalgrad },
    .{ .name = "rmsnorm", .f = cmdRmsnorm },
    .{ .name = "layernorm", .f = cmdLayernorm },
    .{ .name = "layernormgrad", .f = cmdLayernormgrad },
    .{ .name = "l2norm", .f = cmdL2norm },
    .{ .name = "topk", .f = cmdTopk },
    .{ .name = "dequant", .f = cmdDequant },
    .{ .name = "rope", .f = cmdRope },
    .{ .name = "argsort", .f = cmdArgsort },
    .{ .name = "cumsum", .f = cmdCumsum },
    .{ .name = "where", .f = cmdWhere },
    .{ .name = "above", .f = cmdAbove },
    .{ .name = "gelu", .f = cmdGelu },
    .{ .name = "gelugrad", .f = cmdGelugrad },
    .{ .name = "softmax", .f = Soft(true, "softmax") },
    .{ .name = "logsoftmax", .f = Soft(false, "logsoftmax") },
    .{ .name = "pick", .f = cmdPick },
    .{ .name = "unpick", .f = cmdUnpick },
    .{ .name = "onehot", .f = cmdOnehot },
    .{ .name = "sumto", .f = cmdSumto },
    .{ .name = "expand", .f = cmdExpand },
    .{ .name = "axpby", .f = cmdAxpby },
    .{ .name = "map", .f = cmdMap },
    .{ .name = "to", .f = cmdTo },
    .{ .name = "device", .f = cmdDevice },
};

const modules_list = [_]mods.Module{
    .{
        .name = "ztcl::tensor",
        .version = "0.1",
        .install = install,
        .script =
        \\namespace eval ::ztcl::tensor {
        \\    namespace export *
        \\    namespace ensemble create
        \\}
        \\# kernel NAME PARAMS EXPR ?OPTION ...?: a command NAME that runs
        \\# `map` with the options, the parameters, and the expression.
        \\proc ::ztcl::tensor::kernel {name params body args} {
        \\    set call [list ::ztcl::tensor::map {*}$args $params $body]
        \\    uplevel 1 [list proc $name args "tailcall $call {*}\$args"]
        \\    return $name
        \\}
        \\
        ++ @embedFile("grad.tcl"),
    },
    .{
        // ztcl::train is Tcl code on the commands of ztcl::tensor: the
        // transformer, the tokenizer, and the trainer (`train.tcl`).
        .name = "ztcl::train",
        .version = "0.1",
        .script = @embedFile("train.tcl"),
    },
};

pub const modules: []const mods.Module = &modules_list;

fn install(it: *Interp) Error!void {
    inline for (subs) |s| try it.register("ztcl::tensor::" ++ s.name, s.f);
}

// ---- Helpers ----

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

fn fail(it: *Interp, comptime fmt: []const u8, args: anytype) Error {
    return it.failCode("ZTCL TENSOR", fmt, args);
}

fn charge(it: *Interp, ops: usize, per: usize) Error!void {
    return cmds.chargeWork(it, ops *| per);
}

fn P(comptime T: type, t: *const Tensor) [*]T {
    return @ptrCast(@alignCast(t.data));
}

/// The text "2 3" of a shape, for a message.
fn dimsText(it: *Interp, dims: []const u32) Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (dims, 0..) |d, i| {
        if (i > 0) try out.append(it.alloc(), ' ');
        try out.print(it.alloc(), "{d}", .{d});
    }
    return out.items;
}

fn newT(it: *Interp, dt: DType, dims: []const u32) Error!*Tensor {
    return tv.create(it.alloc(), dt, dims) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.TooLarge => return fail(it, "tensor: the shape {{{s}}} is too large", .{try dimsText(it, dims)}),
    };
}

fn ret(t: *Tensor) Value {
    return .{ .tensor = t };
}

fn dtypeOf(it: *Interp, v: Value) Error!DType {
    const s = try it.str(v);
    return DType.parse(s) orelse fail(it, "tensor: unknown dtype \"{s}\": use f32, f64, or i32", .{s});
}

const Dims = struct {
    d: [tv.max_rank]u32 = @splat(0),
    n: usize = 0,

    fn slice(s: *const Dims) []const u32 {
        return s.d[0..s.n];
    }
};

/// A shape: a list of at most 8 sizes from 0 to 2**32 - 1.
fn shapeOf(it: *Interp, v: Value) Error!Dims {
    const items = try it.list(v);
    if (items.len > tv.max_rank) return fail(it, "tensor: the rank limit is 8", .{});
    var s: Dims = .{ .n = items.len };
    for (items, 0..) |x, i| {
        const d = x.asInt() orelse return fail(it, "tensor: bad shape \"{s}\"", .{try it.str(v)});
        s.d[i] = std.math.cast(u32, d) orelse return fail(it, "tensor: bad shape \"{s}\"", .{try it.str(v)});
    }
    return s;
}

/// One element of the dtype `T` from a value. The text of a float reads
/// with one rounding to `T`, so the string form of a tensor reads back to
/// the same bits.
fn elem(comptime T: type, it: *Interp, v: Value) Error!T {
    const int = @typeInfo(T) == .int;
    // An integer text has the forms of Tcl (`0x10`, and `010` as octal in
    // Tcl 8.6). Each other text of a float reads with one rounding.
    if (!int and v == .str and value.parseInt(v.str) == null) {
        if (tv.parseNumber(T, v.str)) |x| return x;
        // `value.parseDouble` reads `++1` as 1: a number has one sign.
        const t = value.trimSpace(v.str);
        if (t.len >= 2 and (t[0] == '+' or t[0] == '-') and (t[1] == '+' or t[1] == '-')) {
            return fail(it, "tensor: expected a number but got \"{s}\"", .{v.str});
        }
    }
    const num = v.asNumber() orelse return fail(it, "tensor: expected a number but got \"{s}\"", .{try it.str(v)});
    switch (num) {
        .int => |i| {
            if (int) return std.math.cast(i32, i) orelse fail(it, "tensor: the integer {d} is out of the range of i32", .{i});
            return @floatFromInt(i);
        },
        .double => |d| {
            if (int) return fail(it, "tensor: expected an integer but got \"{s}\"", .{try it.str(v)});
            return @floatCast(d);
        },
        else => unreachable,
    }
}

fn number(it: *Interp, v: Value) Error!f64 {
    const num = v.asNumber() orelse return fail(it, "tensor: expected a number but got \"{s}\"", .{try it.str(v)});
    return switch (num) {
        .int => |i| @floatFromInt(i),
        .double => |d| d,
        else => unreachable,
    };
}

/// The tensor of a value: the value itself, or the parse of its string
/// form.
pub fn tensorOf(it: *Interp, v: Value) Error!*Tensor {
    if (v == .tensor) {
        if (v.tensor.dev != null) return noKernel(it);
        return v.tensor;
    }
    return parse(it, v);
}

fn noKernel(it: *Interp) Error {
    return fail(it, "tensor: the command has no GPU kernel: move the tensor with \"ztcl::tensor to cpu\"", .{});
}

/// The tensor of a value on either device, for a command that reads
/// only the dtype and the shape.
fn anyOf(it: *Interp, v: Value) Error!*Tensor {
    if (v == .tensor) return v.tensor;
    return parse(it, v);
}

/// The tensor of a value with its elements on the host: a tensor on the
/// GPU gets a copy of its elements (`gpu.hostOf`).
fn hostOf(it: *Interp, v: Value) Error!*Tensor {
    const t = try anyOf(it, v);
    if (comptime gpu.enabled) {
        if (t.dev != null) try gpu.hostOf(it, t);
    }
    return t;
}

/// True when `v` is a tensor on the GPU.
fn onDev(v: Value) bool {
    if (comptime !gpu.enabled) return false;
    return v == .tensor and v.tensor.dev != null;
}

fn parse(it: *Interp, v: Value) Error!*Tensor {
    const items = it.list(v) catch |e| switch (e) {
        error.TclError => return fail(it, "not a tensor", .{}),
        else => return e,
    };
    if (items.len != 4 or !eql(try it.str(items[0]), "tensor")) return fail(it, "not a tensor", .{});
    const dt = try dtypeOf(it, items[1]);
    const dims = try shapeOf(it, items[2]);
    const vals = try it.list(items[3]);
    const n = tv.countOf(dims.slice()) orelse return fail(it, "tensor: the shape {{{s}}} is too large", .{try dimsText(it, dims.slice())});
    if (vals.len != n) {
        return fail(it, "tensor: the shape {{{s}}} of {s} needs {d} values ({d} bytes), and the value has {d}", .{ try dimsText(it, dims.slice()), dt.name(), n, n *| dt.size(), vals.len });
    }
    try cmds.chargeEntries(it, n);
    const t = try newT(it, dt, dims.slice());
    switch (dt) {
        inline else => |d| {
            const T = comptime d.Elem();
            for (vals, t.items(T)) |x, *o| o.* = try elem(T, it, x);
        },
    }
    return t;
}

fn isNumber(v: Value) bool {
    if (v == .tensor) return false;
    return v.asNumber() != null;
}

fn scalarOf(it: *Interp, dt: DType, v: Value) Error!*Tensor {
    const t = try newT(it, dt, &.{});
    switch (dt) {
        inline else => |d| t.items(d.Elem())[0] = try elem(d.Elem(), it, v),
    }
    return t;
}

fn arity(it: *Interp, argv: []const Value, comptime n: usize, comptime usage: []const u8) Error!void {
    if (argv.len != n + 1) return it.wrongArgs("ztcl::tensor " ++ usage);
}

// ---- Creation ----

fn cmdOf(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 2 or argv.len % 2 != 0) return it.wrongArgs("ztcl::tensor of list ?-dtype dtype? ?-shape shape?");
    var dt: DType = .f32;
    var given: ?Dims = null;
    var i: usize = 2;
    while (i < argv.len) : (i += 2) {
        const o = try it.str(argv[i]);
        if (eql(o, "-dtype")) {
            dt = try dtypeOf(it, argv[i + 1]);
        } else if (eql(o, "-shape")) {
            given = try shapeOf(it, argv[i + 1]);
        } else return fail(it, "tensor of: unknown option \"{s}\"", .{o});
    }
    // The shape of the nesting: the length of each first element, down to
    // a number.
    var depth: Dims = .{};
    var cur = argv[1];
    while (!isNumber(cur)) {
        const items = try it.list(cur);
        if (depth.n == tv.max_rank) return fail(it, "tensor of: expected a number but got \"{s}\"", .{try it.str(cur)});
        depth.d[depth.n] = std.math.cast(u32, items.len) orelse return fail(it, "tensor of: the list is too long", .{});
        depth.n += 1;
        if (items.len == 0) break;
        cur = items[0];
    }
    // The leaves, in order, down to the depth of the nesting.
    var leaves: std.ArrayList(Value) = .empty;
    try flatten(it, argv[1], depth.n, &leaves);
    const shape = given orelse depth;
    const n = tv.countOf(shape.slice()) orelse return fail(it, "tensor: the shape {{{s}}} is too large", .{try dimsText(it, shape.slice())});
    var vals = leaves.items;
    // A nested list with -shape whose nesting gives the same count is
    // read in row-major order. A flat list is read as it is.
    if (given != null and vals.len != n) {
        const top = try it.list(argv[1]);
        if (top.len == n) vals = @constCast(top);
    }
    if (vals.len != n) return fail(it, "tensor of: the shape {{{s}}} needs {d} values, and the list has {d}", .{ try dimsText(it, shape.slice()), n, vals.len });
    try cmds.chargeEntries(it, n);
    const t = try newT(it, dt, shape.slice());
    switch (dt) {
        inline else => |d| {
            const T = comptime d.Elem();
            for (vals, t.items(T)) |x, *o| o.* = try elem(T, it, x);
        },
    }
    return ret(t);
}

fn flatten(it: *Interp, v: Value, depth: usize, out: *std.ArrayList(Value)) Error!void {
    if (depth == 0) return out.append(it.alloc(), v);
    if (depth == 1) {
        if (isNumber(v)) return out.append(it.alloc(), v);
        return out.appendSlice(it.alloc(), try it.list(v));
    }
    for (try it.list(v)) |x| try flatten(it, x, depth - 1, out);
}

fn filled(it: *Interp, dt: DType, dims: []const u32, x: f64) Error!*Tensor {
    const t = try newT(it, dt, dims);
    try charge(it, t.count, W.copy);
    switch (dt) {
        inline else => |d| k.fill(d.Elem(), P(d.Elem(), t), t.count, x),
    }
    t.plainNans();
    return t;
}

fn cmdFull(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 3 and argv.len != 4) return it.wrongArgs("ztcl::tensor full shape value ?dtype?");
    const dims = try shapeOf(it, argv[1]);
    const dt: DType = if (argv.len == 4) try dtypeOf(it, argv[3]) else .f32;
    return ret(try filled(it, dt, dims.slice(), try number(it, argv[2])));
}

fn Fill(comptime x: f64, comptime usage: []const u8) interp.NativeFn {
    return struct {
        fn f(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
            if (argv.len != 2 and argv.len != 3) return it.wrongArgs("ztcl::tensor " ++ usage ++ " shape ?dtype?");
            const dims = try shapeOf(it, argv[1]);
            const dt: DType = if (argv.len == 3) try dtypeOf(it, argv[2]) else .f32;
            return ret(try filled(it, dt, dims.slice(), x));
        }
    }.f;
}
const cmdZeros = Fill(0, "zeros");
const cmdOnes = Fill(1, "ones");

fn cmdScalar(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2 and argv.len != 3) return it.wrongArgs("ztcl::tensor scalar value ?dtype?");
    const dt: DType = if (argv.len == 3) try dtypeOf(it, argv[2]) else .f32;
    return ret(try scalarOf(it, dt, argv[1]));
}

fn cmdArange(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2 and argv.len != 3) return it.wrongArgs("ztcl::tensor arange n ?dtype?");
    const n = try it.int(argv[1]);
    const len = std.math.cast(u32, n) orelse return fail(it, "tensor arange: the count {d} is out of range", .{n});
    if (len > std.math.maxInt(i32)) return fail(it, "tensor arange: the count {d} is out of range", .{n});
    const dt: DType = if (argv.len == 3) try dtypeOf(it, argv[2]) else .i32;
    const t = try newT(it, dt, &.{len});
    try charge(it, t.count, W.copy);
    switch (dt) {
        inline else => |d| {
            const T = comptime d.Elem();
            for (t.items(T), 0..) |*o, i| o.* = if (d == .i32) @intCast(i) else @floatFromInt(i);
        },
    }
    return ret(t);
}

fn Rand(comptime normal: bool, comptime who: []const u8) interp.NativeFn {
    return struct {
        fn f(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
            if (argv.len < 2 or argv.len % 2 != 0) return it.wrongArgs("ztcl::tensor " ++ who ++ " shape ?-seed n? ?-dtype dtype? ?" ++ (if (normal) "-mean m? ?-std s?" else "-lo a? ?-hi b?"));
            const dims = try shapeOf(it, argv[1]);
            var dt: DType = .f32;
            var seed: u64 = 0;
            var a: f64 = 0;
            var b: f64 = 1;
            var i: usize = 2;
            while (i < argv.len) : (i += 2) {
                const o = try it.str(argv[i]);
                const v = argv[i + 1];
                if (eql(o, "-dtype")) {
                    dt = try dtypeOf(it, v);
                } else if (eql(o, "-seed")) {
                    seed = @bitCast(try it.int(v));
                } else if (eql(o, "-lo") or eql(o, "-mean")) {
                    a = try number(it, v);
                } else if (eql(o, "-hi") or eql(o, "-std")) {
                    b = try number(it, v);
                } else return fail(it, "tensor " ++ who ++ ": unknown option \"{s}\"", .{o});
            }
            const t = try newT(it, dt, dims.slice());
            try charge(it, t.count, W.math);
            switch (dt) {
                inline else => |d| {
                    const T = comptime d.Elem();
                    if (normal) k.normal(T, P(T, t), t.count, seed, a, b) else k.uniform(T, P(T, t), t.count, seed, a, b);
                },
            }
            return ret(t);
        }
    }.f;
}
const cmdRand = Rand(false, "rand");
const cmdRandn = Rand(true, "randn");

fn cmdPerm(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    try arity(it, argv, 2, "perm n seed");
    const n = try it.int(argv[1]);
    if (n < 0 or n > std.math.maxInt(i32)) return fail(it, "tensor perm: the count {d} is out of range", .{n});
    const seed: u64 = @bitCast(try it.int(argv[2]));
    const t = try newT(it, .i32, &.{@intCast(n)});
    try charge(it, t.count, W.copy);
    k.perm(P(i32, t), t.count, seed);
    return ret(t);
}

/// tensor frombytes BYTES SHAPE ?SCALE? ?DTYPE?: each element is one
/// unsigned byte times SCALE.
fn cmdFrombytes(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 3 or argv.len > 5) return it.wrongArgs("ztcl::tensor frombytes bytes shape ?scale? ?dtype?");
    const b = try more.bytesOf(it, argv[1]);
    const dims = try shapeOf(it, argv[2]);
    const scale: f64 = if (argv.len >= 4) try number(it, argv[3]) else 1.0;
    const dt: DType = if (argv.len == 5) try dtypeOf(it, argv[4]) else .f32;
    const n = tv.countOf(dims.slice()) orelse return fail(it, "tensor frombytes: the shape is too large", .{});
    if (b.len != n) return fail(it, "tensor frombytes: the shape {{{s}}} needs {d} bytes", .{ try dimsText(it, dims.slice()), n });
    const t = try newT(it, dt, dims.slice());
    try charge(it, n, W.copy);
    switch (dt) {
        inline else => |d| k.fromU8(d.Elem(), b.ptr, P(d.Elem(), t), n, scale),
    }
    return ret(t);
}

/// tensor dequant BYTES SHAPE SCALES ?DTYPE?: signed bytes in rows of
/// the last axis of SHAPE, each row times its scale. SCALES is a float
/// tensor with one element for each row.
fn cmdDequant(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 4 and argv.len != 5) return it.wrongArgs("ztcl::tensor dequant bytes shape scales ?dtype?");
    const b = try more.bytesOf(it, argv[1]);
    const dims = try shapeOf(it, argv[2]);
    const ds = dims.slice();
    if (ds.len == 0) return fail(it, "tensor dequant: the shape needs rank 1 or more", .{});
    const n = tv.countOf(ds) orelse return fail(it, "tensor dequant: the shape is too large", .{});
    if (b.len != n) return fail(it, "tensor dequant: the shape {{{s}}} needs {d} bytes", .{ try dimsText(it, ds), n });
    const rows = tv.countOf(ds[0 .. ds.len - 1]).?;
    const sc = try tensorOf(it, argv[3]);
    if (sc.dtype == .i32) return fail(it, "tensor dequant: the scales need a float dtype", .{});
    if (sc.count != rows) return fail(it, "tensor dequant: the shape {{{s}}} has {d} rows, and the count of scales is {d}", .{ try dimsText(it, ds), rows, sc.count });
    const dt: DType = if (argv.len == 5) try dtypeOf(it, argv[4]) else .f32;
    if (dt == .i32) return fail(it, "tensor dequant: the result needs a float dtype", .{});
    const t = try newT(it, dt, ds);
    try charge(it, n, W.cheap);
    const s64 = try it.alloc().alloc(f64, rows);
    defer it.alloc().free(s64);
    switch (sc.dtype) {
        inline .f32, .f64 => |d| for (sc.items(d.Elem()), s64) |x, *o| {
            o.* = x;
        },
        .i32 => unreachable,
    }
    const d = ds[ds.len - 1];
    switch (dt) {
        inline .f32, .f64 => |e| k.dequant(e.Elem(), b.ptr, s64.ptr, P(e.Elem(), t), rows, d),
        .i32 => unreachable,
    }
    t.plainNans();
    return ret(t);
}

/// tensor raw DTYPE SHAPE BYTES: the elements as little-endian bytes.
fn cmdRaw(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    try arity(it, argv, 3, "raw dtype shape bytes");
    const dt = try dtypeOf(it, argv[1]);
    const dims = try shapeOf(it, argv[2]);
    const b = try more.bytesOf(it, argv[3]);
    const t = try newT(it, dt, dims.slice());
    if (b.len != t.bytes().len) {
        return fail(it, "tensor raw: the shape {{{s}}} of {s} needs {d} bytes, and the value has {d}", .{ try dimsText(it, dims.slice()), dt.name(), t.bytes().len, b.len });
    }
    try cmds.chargeWork(it, b.len);
    @memcpy(t.bytes(), b);
    return ret(t);
}

/// tensor read CHANNEL DTYPE SHAPE: the elements as little-endian bytes
/// of a channel. The bytes go from the channel into the block of the
/// tensor, with no string between. The tensor comes from the heap before
/// the read, so the memory limit counts it.
fn cmdRead(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    try arity(it, argv, 3, "read channel dtype shape");
    const dt = try dtypeOf(it, argv[2]);
    const dims = try shapeOf(it, argv[3]);
    const t = try newT(it, dt, dims.slice());
    const want = t.bytes().len;
    try cmds.chargeWork(it, want);
    // A target with no channels (`sys.supported`) has no channel to read.
    const got = if (comptime @import("../sys.zig").supported)
        try chan.readBytes(it, argv[1], t.bytes())
    else
        return fail(it, "can not find channel named \"{s}\"", .{try it.str(argv[1])});
    if (got != want) {
        return fail(it, "tensor read: the shape {{{s}}} of {s} needs {d} bytes, and the channel gave {d}", .{ try dimsText(it, dims.slice()), dt.name(), want, got });
    }
    return ret(t);
}

fn cmdBytes(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    try arity(it, argv, 1, "bytes tensor");
    const t = try hostOf(it, argv[1]);
    try cmds.chargeWork(it, t.bytes().len * 2);
    return more.bytesValue(it, t.bytes());
}

// ---- Facts ----

fn shapeValue(it: *Interp, dims: []const u32) Error!Value {
    const items = try it.alloc().alloc(Value, dims.len);
    for (dims, items) |d, *o| o.* = .{ .int = d };
    return value.wrapList(it.alloc(), items);
}

fn cmdShape(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    try arity(it, argv, 1, "shape tensor");
    return shapeValue(it, (try anyOf(it, argv[1])).dims());
}

fn cmdDtype(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    try arity(it, argv, 1, "dtype tensor");
    return .{ .str = (try anyOf(it, argv[1])).dtype.name() };
}

fn cmdRank(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    try arity(it, argv, 1, "rank tensor");
    return .{ .int = (try anyOf(it, argv[1])).rank };
}

fn cmdSize(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    try arity(it, argv, 1, "size tensor");
    return .{ .int = @intCast((try anyOf(it, argv[1])).count) };
}

fn elemValue(t: *const Tensor, i: usize) Value {
    return switch (t.dtype) {
        .f32 => .{ .double = P(f32, t)[i] },
        .f64 => .{ .double = P(f64, t)[i] },
        .i32 => .{ .int = P(i32, t)[i] },
    };
}

fn cmdItem(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    try arity(it, argv, 1, "item tensor");
    const t = try hostOf(it, argv[1]);
    if (t.count != 1) return fail(it, "tensor item: the tensor has {d} elements", .{t.count});
    return elemValue(t, 0);
}

fn cmdFlat(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    try arity(it, argv, 1, "flat tensor");
    const t = try hostOf(it, argv[1]);
    try cmds.chargeEntries(it, t.count);
    const l = try value.allocList(it.alloc(), t.count);
    for (l.obj.buf, 0..) |*o, i| o.* = elemValue(t, i);
    return .{ .list = l };
}

fn nest(it: *Interp, t: *const Tensor, axis: usize, at: *usize) Error!Value {
    const d = t.shape[axis];
    const l = try value.allocList(it.alloc(), d);
    for (l.obj.buf) |*o| {
        if (axis + 1 == t.rank) {
            o.* = elemValue(t, at.*);
            at.* += 1;
        } else o.* = try nest(it, t, axis + 1, at);
    }
    return .{ .list = l };
}

fn cmdTolist(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    try arity(it, argv, 1, "tolist tensor");
    const t = try hostOf(it, argv[1]);
    if (t.rank == 0) return elemValue(t, 0);
    // Each list of each level is an entry, also for a shape with a 0.
    var nodes: usize = 0;
    var level: usize = 1;
    for (t.dims()) |d| {
        level *|= d;
        nodes +|= level;
    }
    try cmds.chargeEntries(it, nodes);
    var at: usize = 0;
    return nest(it, t, 0, &at);
}

fn cmdEqual(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    try arity(it, argv, 2, "equal a b");
    const a = try hostOf(it, argv[1]);
    const b = try hostOf(it, argv[2]);
    try charge(it, a.count, W.copy);
    return .{ .int = @intFromBool(a.eql(b)) };
}

fn cmdCheck(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    try arity(it, argv, 1, "check tensor");
    return ret(try anyOf(it, argv[1]));
}

// ---- Shape commands ----

/// A tensor with the data of `t` and another shape (`tv.view`).
fn view(it: *Interp, t: *const Tensor, dims: []const u32) Error!*Tensor {
    return tv.view(it.alloc(), t, dims);
}

fn cmdReshape(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    try arity(it, argv, 2, "reshape tensor shape");
    const t = try anyOf(it, argv[1]);
    const items = try it.list(argv[2]);
    if (items.len > tv.max_rank) return fail(it, "tensor: the rank limit is 8", .{});
    var dims: Dims = .{ .n = items.len };
    var free: ?usize = null;
    var rest: usize = 1;
    for (items, 0..) |x, i| {
        const d = x.asInt() orelse return fail(it, "tensor: bad shape \"{s}\"", .{try it.str(argv[2])});
        if (d == -1 and free == null) {
            free = i;
            continue;
        }
        dims.d[i] = std.math.cast(u32, d) orelse return fail(it, "tensor: bad shape \"{s}\"", .{try it.str(argv[2])});
        rest = std.math.mul(usize, rest, dims.d[i]) catch return fail(it, "tensor reshape: the shape is too large", .{});
    }
    if (free) |f| {
        if (rest == 0 or t.count % rest != 0) return fail(it, "tensor reshape: {{{s}}} does not fit {{{s}}}", .{ try dimsText(it, t.dims()), try it.str(argv[2]) });
        dims.d[f] = std.math.cast(u32, t.count / rest) orelse return fail(it, "tensor reshape: the shape is too large", .{});
        rest = t.count;
    }
    if (rest != t.count) return fail(it, "tensor reshape: {{{s}}} has {d} elements, and {{{s}}} has {d}", .{ try dimsText(it, t.dims()), t.count, try dimsText(it, dims.slice()), rest });
    if (comptime gpu.enabled) {
        if (t.dev != null) return ret(try gpu.view(it, t, dims.slice()));
    }
    return ret(try view(it, t, dims.slice()));
}

/// An index of `slice`: a number, `end`, or `end-N` / `end+N`.
fn index(it: *Interp, v: Value, d: u32) Error!i64 {
    const s = try it.str(v);
    if (std.mem.startsWith(u8, s, "end")) {
        const last: i64 = @as(i64, d) - 1;
        if (s.len == 3) return last;
        const off = value.parseInt(s[4..]) orelse return fail(it, "tensor slice: bad index \"{s}\"", .{s});
        const r = if (s[3] == '-') std.math.sub(i64, last, off) else if (s[3] == '+') std.math.add(i64, last, off) else return fail(it, "tensor slice: bad index \"{s}\"", .{s});
        return r catch fail(it, "tensor slice: bad index \"{s}\"", .{s});
    }
    return v.asInt() orelse fail(it, "tensor slice: bad index \"{s}\"", .{s});
}

fn cmdSlice(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("ztcl::tensor slice tensor ?spec ...?");
    const t = try tensorOf(it, argv[1]);
    const specs = argv[2..];
    if (specs.len > t.rank) return fail(it, "tensor slice: {d} ranges for rank {d}", .{ specs.len, t.rank });
    var start: [tv.max_rank]u32 = @splat(0);
    var count: [tv.max_rank]u32 = @splat(0);
    var out: Dims = .{};
    for (0..t.rank) |i| {
        const d = t.shape[i];
        if (i >= specs.len or eql(try it.str(specs[i]), "*")) {
            start[i] = 0;
            count[i] = d;
            out.d[out.n] = d;
            out.n += 1;
            continue;
        }
        const spec = try it.list(specs[i]);
        if (spec.len != 1 and spec.len != 2) return fail(it, "tensor slice: bad range \"{s}\"", .{try it.str(specs[i])});
        const keep = spec.len == 2;
        const a = try index(it, spec[0], d);
        const b = if (keep) try index(it, spec[1], d) else a;
        if (a < 0 or b >= d or b < a - 1) return fail(it, "tensor slice: range \"{s}\" is outside axis {d} of size {d}", .{ try it.str(specs[i]), i, d });
        start[i] = @intCast(a);
        count[i] = @intCast(b - a + 1);
        if (keep) {
            out.d[out.n] = count[i];
            out.n += 1;
        }
    }
    const o = try newT(it, t.dtype, out.slice());
    try charge(it, o.count, W.copy);
    if (o.count > 0) k.slice(t.data, o.data, t.rank, &t.shape, &start, &count, t.dtype.size());
    return ret(o);
}

/// The bytes of one row of the first axis.
fn rowBytes(it: *Interp, t: *const Tensor) Error!usize {
    const n = tv.countOf(t.shape[1..t.rank]) orelse return fail(it, "tensor: the shape {{{s}}} is too large", .{try dimsText(it, t.dims())});
    return n * t.dtype.size();
}

fn cmdRows(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    try arity(it, argv, 3, "rows tensor first last");
    if (onDev(argv[1])) return devRows(it, argv[1].tensor, argv);
    const t = try tensorOf(it, argv[1]);
    if (t.rank == 0) return fail(it, "tensor rows: the tensor has rank 0", .{});
    const first = try it.int(argv[2]);
    const last = try it.int(argv[3]);
    const n = t.shape[0];
    if (first < 0 or last >= n or last < first) return fail(it, "tensor rows: {d}..{d} is outside 0..{d}", .{ first, last, @as(i64, n) - 1 });
    var dims: Dims = .{ .n = t.rank };
    @memcpy(dims.d[0..t.rank], t.dims());
    dims.d[0] = @intCast(last - first + 1);
    const o = try newT(it, t.dtype, dims.slice());
    const rb = try rowBytes(it, t);
    try charge(it, o.count, W.copy);
    @memcpy(o.bytes(), t.data[@as(usize, @intCast(first)) * rb ..][0..o.bytes().len]);
    return ret(o);
}

/// The i32 elements of an index argument: an i32 tensor, or a list of
/// integers.
fn indices(it: *Interp, v: Value, comptime who: []const u8) Error![]const i32 {
    if (v == .tensor) {
        if (v.tensor.dtype != .i32) return fail(it, "tensor " ++ who ++ ": the index tensor needs the dtype i32", .{});
        return (try hostOf(it, v)).items(i32);
    }
    const t = parse(it, v) catch |e| switch (e) {
        error.TclError => blk: {
            const items = try it.list(v);
            const out = try it.alloc().alloc(i32, items.len);
            for (items, out) |x, *o| o.* = try elem(i32, it, x);
            break :blk try fromI32(it, out);
        },
        else => return e,
    };
    if (t.dtype != .i32) return fail(it, "tensor " ++ who ++ ": the index tensor needs the dtype i32", .{});
    return t.items(i32);
}

fn fromI32(it: *Interp, xs: []const i32) Error!*Tensor {
    const t = try newT(it, .i32, &.{@intCast(xs.len)});
    @memcpy(t.items(i32), xs);
    return t;
}

fn cmdGather(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    try arity(it, argv, 2, "gather tensor index");
    if (onDev(argv[1])) return devGather(it, argv[1].tensor, argv[2]);
    const t = try tensorOf(it, argv[1]);
    if (t.rank == 0) return fail(it, "tensor gather: the tensor has rank 0", .{});
    const idx = try indices(it, argv[2], "gather");
    const n = t.shape[0];
    for (idx) |r| {
        if (r < 0 or r >= n) return fail(it, "tensor gather: row {d} is outside 0..{d}", .{ r, @as(i64, n) - 1 });
    }
    var dims: Dims = .{ .n = t.rank };
    @memcpy(dims.d[0..t.rank], t.dims());
    dims.d[0] = std.math.cast(u32, idx.len) orelse return fail(it, "tensor gather: the index is too long", .{});
    const o = try newT(it, t.dtype, dims.slice());
    try charge(it, o.count, W.copy);
    _ = k.gather(t.data, idx.ptr, o.data, idx.len, try rowBytes(it, t), n);
    return ret(o);
}

fn cmdConcat(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("ztcl::tensor concat tensor ?tensor ...?");
    if (onDev(argv[1])) return devConcat(it, argv);
    const ts = try it.alloc().alloc(*Tensor, argv.len - 1);
    for (argv[1..], ts) |v, *o| o.* = try tensorOf(it, v);
    const first = ts[0];
    if (first.rank == 0) return fail(it, "tensor concat: a tensor has rank 0", .{});
    var rows: u64 = 0;
    for (ts) |t| {
        if (t.dtype != first.dtype or t.rank != first.rank or !std.mem.eql(u32, t.shape[1..t.rank], first.shape[1..first.rank])) {
            return fail(it, "tensor concat: the tensors differ in dtype or row shape", .{});
        }
        rows += t.shape[0];
    }
    var dims: Dims = .{ .n = first.rank };
    @memcpy(dims.d[0..first.rank], first.dims());
    dims.d[0] = std.math.cast(u32, rows) orelse return fail(it, "tensor concat: the result is too large", .{});
    // The charge is the charge of a copy of each element, also for an
    // append in place, so it depends on the shapes only.
    const total = tv.countOf(dims.slice()) orelse return fail(it, "tensor: the shape {{{s}}} is too large", .{try dimsText(it, dims.slice())});
    try charge(it, total, W.copy);
    if (ts.len == 2 and first.room != null) {
        if (try tv.appendInPlace(it.alloc(), first, ts[1].bytes(), dims.slice())) |o| return ret(o);
    }
    // A tensor with room gives a result with room: twice its count, so
    // a run of appends copies each element a bounded count of times.
    const o = if (first.room != null)
        tv.createRoom(it.alloc(), first.dtype, dims.slice(), total *| 2) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.TooLarge => return fail(it, "tensor concat: the result is too large", .{}),
        }
    else
        try newT(it, first.dtype, dims.slice());
    var at: usize = 0;
    for (ts) |t| {
        @memcpy(o.data[at..][0..t.bytes().len], t.bytes());
        at += t.bytes().len;
    }
    return ret(o);
}

/// tensor reserve T ROWS: a copy of T in a block with room for ROWS rows
/// of its first axis. The value is the same as T. A `concat` of the copy
/// and one more tensor then writes the new rows after the old ones with
/// no copy of the old rows (`tv.Room`), while no other tensor ends there.
fn cmdReserve(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    try arity(it, argv, 2, "reserve tensor rows");
    const t = try tensorOf(it, argv[1]);
    if (t.rank == 0) return fail(it, "tensor reserve: the tensor has rank 0", .{});
    const rows = try it.int(argv[2]);
    if (rows < t.shape[0] or rows > std.math.maxInt(u32)) return fail(it, "tensor reserve: the count of rows {d} is outside {d}..4294967295", .{ rows, t.shape[0] });
    var full: Dims = .{ .n = t.rank };
    @memcpy(full.d[0..t.rank], t.dims());
    full.d[0] = @intCast(rows);
    const cap = tv.countOf(full.slice()) orelse return fail(it, "tensor: the shape {{{s}}} is too large", .{try dimsText(it, full.slice())});
    try charge(it, cap, W.copy);
    const o = tv.createRoom(it.alloc(), t.dtype, t.dims(), cap) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.TooLarge => return fail(it, "tensor: the shape {{{s}}} is too large", .{try dimsText(it, full.slice())}),
    };
    @memcpy(o.bytes(), t.bytes());
    return ret(o);
}

fn cmdCast(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    try arity(it, argv, 2, "cast tensor dtype");
    if (onDev(argv[1])) {
        const t = argv[1].tensor;
        const dt = try dtypeOf(it, argv[2]);
        if (dt == t.dtype) return ret(t);
        // A float to an i32 has no kernel; Metal has no f64.
        if (dt == .i32 or gpu.is_metal) return noKernel(it);
        try devCount(it, t.count);
        const o = try gpu.newDev(it, dt, t.dims());
        try charge(it, t.count, W.copy);
        if (t.count > 0) {
            var nb: [48]u8 = undefined;
            var pa = gpu.ptrOf(t);
            var po = gpu.ptrOf(o);
            var cnt: u32 = @intCast(t.count);
            var params = [_]?*anyopaque{ &pa, &po, &cnt };
            try gpu.run(it, kname(&nb, "cast_{s}_{s}", .{ @tagName(t.dtype), @tagName(dt) }), try gpu.gridOf(it, t.count), 256, &params);
        }
        return ret(o);
    }
    const t = try tensorOf(it, argv[1]);
    const dt = try dtypeOf(it, argv[2]);
    if (dt == t.dtype) return ret(t);
    const o = try newT(it, dt, t.dims());
    try charge(it, t.count, W.copy);
    switch (t.dtype) {
        inline else => |f| switch (dt) {
            inline else => |d| k.cast(f.Elem(), d.Elem(), P(f.Elem(), t), P(d.Elem(), o), t.count),
        },
    }
    o.plainNans();
    return ret(o);
}

fn cmdTranspose(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    try arity(it, argv, 1, "transpose tensor");
    if (onDev(argv[1])) return devTranspose(it, argv[1].tensor);
    const t = try tensorOf(it, argv[1]);
    if (t.rank != 2) return fail(it, "tensor transpose: the tensor has rank {d}, and the command needs rank 2", .{t.rank});
    const o = try newT(it, t.dtype, &.{ t.shape[1], t.shape[0] });
    try charge(it, t.count, W.copy);
    // A shape such as {4294967295 0} has no element and a long loop.
    if (t.count > 0) switch (t.dtype) {
        inline else => |d| k.transpose(d.Elem(), P(d.Elem(), t), P(d.Elem(), o), t.shape[0], t.shape[1]),
    };
    return ret(o);
}

/// tensor rowbytes T: the rows of the first axis as a list of tensors.
fn cmdRowbytes(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    try arity(it, argv, 1, "rowbytes tensor");
    const t = try tensorOf(it, argv[1]);
    if (t.rank == 0) return fail(it, "tensor rowbytes: the tensor has rank 0", .{});
    const rb = try rowBytes(it, t);
    try charge(it, t.count, W.copy);
    try cmds.chargeEntries(it, t.shape[0]);
    const l = try value.allocList(it.alloc(), t.shape[0]);
    for (l.obj.buf, 0..) |*o, r| {
        const row = try newT(it, t.dtype, t.shape[1..t.rank]);
        @memcpy(row.bytes(), t.data[r * rb ..][0..rb]);
        o.* = ret(row);
    }
    return .{ .list = l };
}

/// tensor fromrows DTYPE TAIL ROWS: the tensor of a list of rows, each a
/// tensor of the shape TAIL or its little-endian bytes.
fn cmdFromrows(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    try arity(it, argv, 3, "fromrows dtype tail rows");
    const dt = try dtypeOf(it, argv[1]);
    const tail = try shapeOf(it, argv[2]);
    if (tail.n == tv.max_rank) return fail(it, "tensor: the rank limit is 8", .{});
    const rows = try it.list(argv[3]);
    var dims: Dims = .{ .n = tail.n + 1 };
    dims.d[0] = std.math.cast(u32, rows.len) orelse return fail(it, "tensor fromrows: too many rows", .{});
    @memcpy(dims.d[1 .. tail.n + 1], tail.slice());
    const o = try newT(it, dt, dims.slice());
    const rb = if (rows.len == 0) 0 else o.bytes().len / rows.len;
    try charge(it, o.count, W.copy);
    for (rows, 0..) |r, i| {
        const b: []const u8 = if (r == .tensor) blk: {
            if (r.tensor.dtype != dt or !std.mem.eql(u32, r.tensor.dims(), tail.slice())) return fail(it, "tensor fromrows: row {d} differs in dtype or shape", .{i});
            break :blk r.tensor.bytes();
        } else try more.bytesOf(it, r);
        if (b.len != rb) return fail(it, "tensor fromrows: row {d} has {d} bytes, and a row needs {d}", .{ i, b.len, rb });
        @memcpy(o.data[i * rb ..][0..rb], b);
    }
    return ret(o);
}

// ---- Arithmetic ----

/// The two operands of a binary command. A plain number is a scalar of
/// the dtype of the other operand.
fn operands(it: *Interp, x: Value, y: Value, comptime who: []const u8) Error![2]*Tensor {
    const xn = isNumber(x);
    const yn = isNumber(y);
    if (xn and yn) return fail(it, "tensor " ++ who ++ ": one operand must be a tensor", .{});
    if (xn) {
        const b = try tensorOf(it, y);
        return .{ try scalarOf(it, b.dtype, x), b };
    }
    const a = try tensorOf(it, x);
    if (yn) return .{ a, try scalarOf(it, a.dtype, y) };
    return .{ a, try tensorOf(it, y) };
}

/// The shapes of a broadcast: each operand padded to the rank of the
/// result. Gives null when the shapes do not broadcast.
fn broadcast(sa: []const u32, sb: []const u32, pa: *Dims, pb: *Dims, po: *Dims) bool {
    const r = @max(sa.len, sb.len);
    pa.n = r;
    pb.n = r;
    po.n = r;
    for (0..r) |i| {
        const x: u32 = if (i + sa.len >= r) sa[i + sa.len - r] else 1;
        const y: u32 = if (i + sb.len >= r) sb[i + sb.len - r] else 1;
        if (x != y and x != 1 and y != 1) return false;
        pa.d[i] = x;
        pb.d[i] = y;
        po.d[i] = if (x == 1) y else x;
    }
    return true;
}

/// Runs `k.binop` on two tensors of one dtype and gives the result.
fn binop(it: *Interp, op: k.BinOp, a: *const Tensor, b: *const Tensor, comptime who: []const u8) Error!*Tensor {
    if (a.dtype != b.dtype) return fail(it, "tensor " ++ who ++ ": the dtypes {s} and {s} differ", .{ a.dtype.name(), b.dtype.name() });
    var pa: Dims = .{};
    var pb: Dims = .{};
    var po: Dims = .{};
    const same = std.mem.eql(u32, a.dims(), b.dims()) and a.count <= std.math.maxInt(u32);
    if (same) {
        // One shape: one flat run of the elements.
        pa = .{ .n = 1 };
        pa.d[0] = @intCast(a.count);
        pb = pa;
        po = pa;
        const o = try newT(it, a.dtype, a.dims());
        try charge(it, o.count, binWork(op));
        if (o.count == 0) return o;
        const job: FlatJob = .{ .a = a, .b = b, .o = o, .bin = op, .parts = flatParts(it, o.count, binWork(op)) };
        pool.run(@intCast(job.parts), job.parts, &job, FlatJob.part);
        o.plainNans();
        return o;
    } else if (!broadcast(a.dims(), b.dims(), &pa, &pb, &po)) {
        return fail(it, "tensor: the shapes {{{s}}} and {{{s}}} do not broadcast", .{ try dimsText(it, a.dims()), try dimsText(it, b.dims()) });
    }
    const o = try newT(it, a.dtype, if (same) a.dims() else po.slice());
    try charge(it, o.count, binWork(op));
    if (o.count == 0) return o;
    switch (a.dtype) {
        inline else => |d| {
            const T = comptime d.Elem();
            k.binop(T, op, P(T, a), P(T, b), P(T, o), po.n, &pa.d, &pb.d, &po.d);
        },
    }
    o.plainNans();
    return o;
}

/// The work of one thread part of a binary op of two tensors of one shape,
/// or of a unary op: a run of the flat elements. Each element is computed
/// on one thread by the kernel of the op, so the bits do not depend on the
/// split.
const FlatJob = struct {
    a: *const Tensor,
    b: ?*const Tensor,
    o: *Tensor,
    bin: k.BinOp = .add,
    un: k.UnOp = .neg,
    parts: usize,

    fn part(ctx: *const anyopaque, i: usize) void {
        const j: *const FlatJob = @ptrCast(@alignCast(ctx));
        const n = j.o.count;
        const per = std.mem.alignForward(usize, (n + j.parts - 1) / j.parts, 1024);
        const e0 = @min(n, i * per);
        const e1 = @min(n, e0 + per);
        if (e0 == e1) return;
        const len: u32 = @intCast(e1 - e0);
        switch (j.a.dtype) {
            inline else => |d| {
                const T = comptime d.Elem();
                if (j.b) |b| {
                    k.binop(T, j.bin, P(T, j.a) + e0, P(T, b) + e0, P(T, j.o) + e0, 1, &.{len}, &.{len}, &.{len});
                } else {
                    _ = k.unop(T, j.un, P(T, j.a) + e0, P(T, j.o) + e0, len);
                }
            },
        }
    }
};

/// The count of thread parts of an op on n elements with `per` bytes of
/// work each: one part for each 4 MB of work, with at least 64 K
/// elements in each part.
fn flatParts(it: *Interp, n: usize, per: usize) usize {
    const most: usize = @max(1, it.tensor_threads);
    if (most == 1) return 1;
    const work = n *| per;
    return std.math.clamp(@min(work / (thread_madds * 64), n / 65536), 1, most);
}

fn Bin(comptime op: k.BinOp, comptime who: []const u8) interp.NativeFn {
    return struct {
        fn f(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
            try arity(it, argv, 2, who ++ " a b");
            if (onDev(argv[1]) or onDev(argv[2])) return devBin(it, op, argv[1], argv[2], who);
            const ab = try operands(it, argv[1], argv[2], who);
            return ret(try binop(it, op, ab[0], ab[1], who));
        }
    }.f;
}

fn Un(comptime op: k.UnOp, comptime who: []const u8) interp.NativeFn {
    return struct {
        fn f(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
            try arity(it, argv, 1, who ++ " tensor");
            const t = try anyOf(it, argv[1]);
            if (t.dtype == .i32) switch (op) {
                .neg, .abs, .relu, .step, .square, .sign => {},
                else => return fail(it, "tensor " ++ who ++ ": the operation needs a float dtype", .{}),
            };
            if (t.dev != null) return devUn(it, op, t, who);
            const o = try newT(it, t.dtype, t.dims());
            try charge(it, t.count, unWork(op));
            if (t.count > 0) {
                const job: FlatJob = .{ .a = t, .b = null, .o = o, .un = op, .parts = flatParts(it, t.count, unWork(op)) };
                pool.run(@intCast(job.parts), job.parts, &job, FlatJob.part);
            }
            o.plainNans();
            return ret(o);
        }
    }.f;
}

fn cmdAxpby(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    try arity(it, argv, 4, "axpby a x b y");
    const a = try number(it, argv[1]);
    const x = try tensorOf(it, argv[2]);
    const b = try number(it, argv[3]);
    const y = try tensorOf(it, argv[4]);
    if (x.dtype != y.dtype or !std.mem.eql(u32, x.dims(), y.dims())) return fail(it, "tensor axpby: the tensors differ in dtype or shape", .{});
    const o = try newT(it, x.dtype, x.dims());
    try charge(it, x.count, 3 * W.cheap);
    switch (x.dtype) {
        inline else => |d| k.axpby(d.Elem(), P(d.Elem(), x), P(d.Elem(), y), P(d.Elem(), o), x.count, a, b),
    }
    o.plainNans();
    return ret(o);
}

fn cmdSumto(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    try arity(it, argv, 2, "sumto tensor shape");
    if (onDev(argv[1])) return devSumto(it, argv);
    const t = try tensorOf(it, argv[1]);
    const want = try shapeOf(it, argv[2]);
    if (std.mem.eql(u32, t.dims(), want.slice())) return ret(t);
    const rank = t.rank;
    if (want.n > rank) return fail(it, "tensor sumto: {{{s}}} does not reduce to {{{s}}}", .{ try dimsText(it, t.dims()), try dimsText(it, want.slice()) });
    var so: Dims = .{ .n = rank };
    for (0..rank) |i| so.d[i] = if (i + want.n >= rank) want.d[i + want.n - rank] else 1;
    for (t.dims(), so.slice()) |x, y| {
        if (y != 1 and y != x) return fail(it, "tensor sumto: {{{s}}} does not reduce to {{{s}}}", .{ try dimsText(it, t.dims()), try dimsText(it, want.slice()) });
    }
    const o = try newT(it, t.dtype, want.slice());
    try charge(it, t.count, W.cheap);
    switch (t.dtype) {
        inline else => |d| k.sumto(d.Elem(), P(d.Elem(), t), P(d.Elem(), o), rank, &t.shape, &so.d),
    }
    o.plainNans();
    return ret(o);
}

fn cmdExpand(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    try arity(it, argv, 2, "expand tensor shape");
    if (onDev(argv[1])) return devExpand(it, argv);
    const t = try tensorOf(it, argv[1]);
    const want = try shapeOf(it, argv[2]);
    if (std.mem.eql(u32, t.dims(), want.slice())) return ret(t);
    var pa: Dims = .{};
    var pb: Dims = .{};
    var po: Dims = .{};
    if (!broadcast(t.dims(), want.slice(), &pa, &pb, &po) or !std.mem.eql(u32, po.slice(), want.slice())) {
        return fail(it, "tensor expand: {{{s}}} does not broadcast to {{{s}}}", .{ try dimsText(it, t.dims()), try dimsText(it, want.slice()) });
    }
    const o = try newT(it, t.dtype, want.slice());
    try charge(it, o.count, W.copy);
    if (o.count == 0) return ret(o);
    switch (t.dtype) {
        inline else => |d| {
            const T = comptime d.Elem();
            // `first` gives the element of `a`, so the second operand is
            // `a` again with the same shape.
            k.binop(T, .first, P(T, t), P(T, t), P(T, o), po.n, &pa.d, &pa.d, &po.d);
        },
    }
    return ret(o);
}

fn cmdMatmul(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    try arity(it, argv, 2, "matmul a b");
    if (try anyRank3(it, argv)) return batched(it, .nn, argv, "matmul", cmdMatmul);
    if (onDev(argv[1]) or onDev(argv[2])) return devGemm(it, .nn, argv[1], argv[2], "matmul");
    const a = try tensorOf(it, argv[1]);
    const b = try tensorOf(it, argv[2]);
    if (a.dtype != b.dtype) return fail(it, "tensor matmul: the dtypes {s} and {s} differ", .{ a.dtype.name(), b.dtype.name() });
    if (a.rank != 2 or b.rank != 2 or a.shape[1] != b.shape[0]) {
        return fail(it, "tensor matmul: the shapes {{{s}}} and {{{s}}} do not match", .{ try dimsText(it, a.dims()), try dimsText(it, b.dims()) });
    }
    const n = a.shape[0];
    const m = a.shape[1];
    const kk = b.shape[1];
    const o = try newT(it, a.dtype, &.{ n, kk });
    try charge(it, @as(usize, n) *| m *| kk, W.madd);
    try charge(it, o.count, W.copy);
    if (o.count > 0) {
        const madds = @as(usize, n) *| m *| kk;
        const job: RowJob = .{ .a = a, .b = b, .o = o, .rows = n, .parts = @min(partsOf(it, madds), n), .t = false };
        pool.run(@intCast(job.parts), job.parts, &job, RowJob.part);
    }
    o.plainNans();
    return ret(o);
}

/// The work of one thread part of `matmul` and `tmatmul`: the output rows
/// i0..i1. Each output element is computed on one thread, in the order of
/// the kernel, so the bits do not depend on the split.
const RowJob = struct {
    a: *const Tensor,
    b: *const Tensor,
    o: *Tensor,
    rows: usize,
    parts: usize,
    t: bool,

    fn part(ctx: *const anyopaque, i: usize) void {
        const j: *const RowJob = @ptrCast(@alignCast(ctx));
        const per = (j.rows + j.parts - 1) / j.parts;
        const r0 = @min(j.rows, i * per);
        const r1 = @min(j.rows, r0 + per);
        if (r0 == r1) return;
        switch (j.a.dtype) {
            inline else => |d| {
                const T = comptime d.Elem();
                if (j.t) {
                    k.tmatmul(T, P(T, j.a), P(T, j.b), P(T, j.o), j.a.shape[0], j.a.shape[1], j.b.shape[1], r0, r1);
                } else {
                    const m = j.a.shape[1];
                    const kk = j.b.shape[1];
                    k.matmul(T, P(T, j.a) + r0 * m, P(T, j.b), P(T, j.o) + r0 * kk, r1 - r0, m, kk);
                }
            },
        }
    }
};

/// tensor tmatmul A B: the transpose of A (n by m) times B (n by k), with
/// the bits of `matmul [transpose A] B` and no transposed copy. It is the
/// gradient of the weight of `matmul` and `linear`.
fn cmdTmatmul(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    try arity(it, argv, 2, "tmatmul a b");
    if (try anyRank3(it, argv)) return batched(it, .tn, argv, "tmatmul", cmdTmatmul);
    if (onDev(argv[1]) or onDev(argv[2])) return devGemm(it, .tn, argv[1], argv[2], "tmatmul");
    const a = try tensorOf(it, argv[1]);
    const b = try tensorOf(it, argv[2]);
    if (a.dtype != b.dtype) return fail(it, "tensor tmatmul: the dtypes {s} and {s} differ", .{ a.dtype.name(), b.dtype.name() });
    if (a.rank != 2 or b.rank != 2 or a.shape[0] != b.shape[0]) {
        return fail(it, "tensor tmatmul: the shapes {{{s}}} and {{{s}}} do not match", .{ try dimsText(it, a.dims()), try dimsText(it, b.dims()) });
    }
    const n = a.shape[0];
    const m = a.shape[1];
    const kk = b.shape[1];
    const o = try newT(it, a.dtype, &.{ m, kk });
    const madds = @as(usize, n) *| m *| kk;
    try charge(it, madds, W.madd);
    try charge(it, o.count, W.copy);
    if (o.count > 0) {
        const job: RowJob = .{ .a = a, .b = b, .o = o, .rows = m, .parts = @min(partsOf(it, madds), m), .t = true };
        pool.run(@intCast(job.parts), job.parts, &job, RowJob.part);
    }
    o.plainNans();
    return ret(o);
}

/// The work of one thread part of `linear`: the columns c0..c1.
const LinearJob = struct {
    x: *const Tensor,
    w: *const Tensor,
    o: *Tensor,
    parts: usize,

    fn part(ctx: *const anyopaque, i: usize) void {
        const j: *const LinearJob = @ptrCast(@alignCast(ctx));
        const k_ = j.w.shape[0];
        // Each part has a multiple of 16 columns, so the vector blocks of
        // the kernel do not split. The bits do not depend on the split.
        const per = std.mem.alignForward(usize, (k_ + j.parts - 1) / j.parts, 16);
        const c0 = @min(k_, i * per);
        const c1 = @min(k_, c0 + per);
        if (c0 == c1) return;
        switch (j.x.dtype) {
            inline else => |d| k.linear(d.Elem(), P(d.Elem(), j.x), P(d.Elem(), j.w), P(d.Elem(), j.o), j.x.shape[0], j.x.shape[1], k_, c0, c1),
        }
    }
};

/// The least multiply-adds for each thread of a kernel. A part below it
/// costs more to start than it saves.
const thread_madds: usize = 64 * 1024;

/// The count of thread parts of a kernel with `madds` multiply-adds.
fn partsOf(it: *Interp, madds: usize) usize {
    const most: usize = @max(1, it.tensor_threads);
    return std.math.clamp(madds / thread_madds, 1, most);
}

/// tensor linear X W: X (n by m) times the transpose of W (k by m). W has
/// one row for each output, the layout of the weight matrices of most
/// model files, so the product needs no transposed copy.
fn cmdLinear(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    try arity(it, argv, 2, "linear x w");
    if (try anyRank3(it, argv)) return batched(it, .nt, argv, "linear", cmdLinear);
    if (onDev(argv[1]) or onDev(argv[2])) return devGemm(it, .nt, argv[1], argv[2], "linear");
    const x = try tensorOf(it, argv[1]);
    const w = try tensorOf(it, argv[2]);
    if (x.dtype != w.dtype) return fail(it, "tensor linear: the dtypes {s} and {s} differ", .{ x.dtype.name(), w.dtype.name() });
    if (x.rank != 2 or w.rank != 2 or x.shape[1] != w.shape[1]) {
        return fail(it, "tensor linear: the shapes {{{s}}} and {{{s}}} do not match", .{ try dimsText(it, x.dims()), try dimsText(it, w.dims()) });
    }
    const n = x.shape[0];
    const m = x.shape[1];
    const kk = w.shape[0];
    const o = try newT(it, x.dtype, &.{ n, kk });
    const madds = @as(usize, n) *| m *| kk;
    try charge(it, madds, W.madd);
    try charge(it, o.count, W.copy);
    if (o.count > 0) {
        const job: LinearJob = .{ .x = x, .w = w, .o = o, .parts = partsOf(it, madds) };
        pool.run(@intCast(job.parts), job.parts, &job, LinearJob.part);
    }
    o.plainNans();
    return ret(o);
}

/// tensor attention Q K V SCALE: the attention of one query row of each
/// head over a key-value cache, with the bits of the steps of
/// `k.attention` as separate tensor commands.
fn cmdAttention(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    try arity(it, argv, 4, "attention q k v scale");
    const q = try tensorOf(it, argv[1]);
    const kc = try tensorOf(it, argv[2]);
    const vc = try tensorOf(it, argv[3]);
    const scale = try number(it, argv[4]);
    if (q.dtype != kc.dtype or q.dtype != vc.dtype) return fail(it, "tensor attention: the tensors differ in dtype", .{});
    if (q.dtype == .i32) return fail(it, "tensor attention: the operation needs a float dtype", .{});
    if (q.rank != 2 or kc.rank != 3 or !std.mem.eql(u32, kc.dims(), vc.dims()) or kc.shape[2] != q.shape[1] or kc.shape[1] == 0 or q.shape[0] % kc.shape[1] != 0) {
        return fail(it, "tensor attention: the shapes {{{s}}}, {{{s}}}, and {{{s}}} do not match: the command needs q {{H hs}} and k and v {{n Hk hs}}, with H a multiple of Hk", .{ try dimsText(it, q.dims()), try dimsText(it, kc.dims()), try dimsText(it, vc.dims()) });
    }
    const heads = q.shape[0];
    const hs = q.shape[1];
    const n = kc.shape[0];
    if (n == 0) return fail(it, "tensor attention: the cache is empty", .{});
    const o = try newT(it, q.dtype, q.dims());
    const pairs = @as(usize, heads) *| n;
    try charge(it, pairs *| hs *| 4, W.cheap);
    try charge(it, pairs *| 2, W.math);
    const sc = try newT(it, q.dtype, &.{ heads, n });
    const acc = try it.alloc().alloc(f64, @max(hs, 1));
    switch (q.dtype) {
        inline .f32, .f64 => |d| {
            const T = comptime d.Elem();
            k.attention(T, P(T, q), P(T, kc), P(T, vc), P(T, o), P(T, sc), acc.ptr, heads, kc.shape[1], n, hs, @floatCast(scale));
        },
        .i32 => unreachable,
    }
    o.plainNans();
    return ret(o);
}

/// The arguments of `causal` and `causalgrad`: Q and K (n by d), V (n
/// by dv), G (n by dv, for `causalgrad`), and the options: -spans with
/// the lengths of the spans (one span of n by default); for `causal`,
/// -stats; for `causalgrad`, -out O and -stats S, the output and the
/// statistics of `causal -stats`, which the GPU needs.
const CausalArgs = struct {
    q: *Tensor,
    k: *Tensor,
    v: *Tensor,
    g: ?*Tensor = null,
    out: ?*Tensor = null,
    stats: ?*Tensor = null,
    want_stats: bool = false,
    dims: causal.Dims,
    longest: usize,
    pairs: usize,
};

fn causalArgs(it: *Interp, argv: []const Value, comptime grad: bool, comptime who: []const u8, comptime usage: []const u8) Error!CausalArgs {
    const fixed: usize = if (grad) 5 else 4;
    if (argv.len < fixed) return it.wrongArgs("ztcl::tensor " ++ usage);
    const dev = onDev(argv[1]);
    const get = struct {
        fn f(i: *Interp, v: Value, d: bool) Error!*Tensor {
            return if (d) devArg(i, v, who) else tensorOf(i, v);
        }
    }.f;
    var a: CausalArgs = .{ .q = try get(it, argv[1], dev), .k = try get(it, argv[2], dev), .v = try get(it, argv[3], dev), .dims = undefined, .longest = 0, .pairs = 0 };
    if (grad) a.g = try get(it, argv[4], dev);
    var spans_arg: ?Value = null;
    var i = fixed;
    while (i < argv.len) : (i += 1) {
        const opt = try it.str(argv[i]);
        if (eql(opt, "-spans") and i + 1 < argv.len) {
            i += 1;
            spans_arg = argv[i];
        } else if (eql(opt, "-stats") and !grad) {
            a.want_stats = true;
        } else if (eql(opt, "-stats") and grad and i + 1 < argv.len) {
            i += 1;
            a.stats = try get(it, argv[i], dev);
        } else if (eql(opt, "-out") and grad and i + 1 < argv.len) {
            i += 1;
            a.out = try get(it, argv[i], dev);
        } else if (eql(opt, "-spans") or eql(opt, "-out") or (grad and eql(opt, "-stats"))) {
            return it.wrongArgs("ztcl::tensor " ++ usage);
        } else {
            return fail(it, "tensor " ++ who ++ ": unknown option \"{s}\": must be " ++ (if (grad) "-out, -spans, or -stats" else "-spans or -stats"), .{opt});
        }
    }
    const q = a.q;
    if (q.dtype == .i32) return fail(it, "tensor " ++ who ++ ": the operation needs a float dtype", .{});
    if (a.k.dtype != q.dtype or a.v.dtype != q.dtype or (a.g != null and a.g.?.dtype != q.dtype)) return fail(it, "tensor " ++ who ++ ": the tensors differ in dtype", .{});
    const ok = q.rank == 2 and std.mem.eql(u32, a.k.dims(), q.dims()) and a.v.rank == 2 and a.v.shape[0] == q.shape[0] and
        (a.g == null or std.mem.eql(u32, a.g.?.dims(), a.v.dims()));
    if (!ok) return fail(it, "tensor " ++ who ++ ": the shapes do not match: the command needs Q and K {{n d}}" ++ (if (grad) " and V and G" else " and V") ++ " {{n dv}}", .{});
    const n: usize = q.shape[0];
    var spans: []u32 = undefined;
    if (spans_arg) |sv| {
        const items = try it.list(sv);
        spans = try it.alloc().alloc(u32, items.len);
        var total: usize = 0;
        for (items, spans) |x, *o| {
            const l = try it.int(x);
            if (l < 1 or l > n) return fail(it, "tensor " ++ who ++ ": a span has from 1 to {d} rows", .{n});
            o.* = @intCast(l);
            total += o.*;
        }
        if (total != n) return fail(it, "tensor " ++ who ++ ": the spans have {d} rows, and Q has {d}", .{ total, n });
    } else {
        spans = try it.alloc().alloc(u32, if (n == 0) 0 else 1);
        if (n > 0) spans[0] = @intCast(n);
    }
    for (spans) |l| {
        a.longest = @max(a.longest, l);
        a.pairs +|= @as(usize, l) * (l + 1) / 2;
    }
    a.dims = .{ .d = q.shape[1], .dv = a.v.shape[1], .spans = spans };
    return a;
}

/// The scale of the scores, 1 / sqrt(d), as the tape computes it.
fn causalScale(d: usize) f64 {
    return 1.0 / @sqrt(@as(f64, @floatFromInt(d)));
}

/// The parts of a causal kernel on the threads of the pool: rows (or key
/// rows) of the parts in turn, with a scratch row for each part.
const CausalJob = struct {
    a: *const CausalArgs,
    kind: enum { forward, rows, keys },
    out: [3]?*Tensor,
    st: ?[*]u8,
    scratch: []u8,
    rows: usize,
    parts: usize,

    fn part(ctx: *const anyopaque, idx: usize) void {
        const j: *const CausalJob = @ptrCast(@alignCast(ctx));
        const per = (j.rows + j.parts - 1) / j.parts;
        const r0 = @min(j.rows, idx * per);
        const r1 = @min(j.rows, r0 + per);
        if (r0 == r1) return;
        const a = j.a;
        switch (a.q.dtype) {
            inline .f32, .f64 => |d| {
                const T = comptime d.Elem();
                const S = causal.Stats(T);
                const sc: T = @floatCast(causalScale(a.dims.d));
                const bytes = a.longest * @sizeOf(T);
                const pv: []T = @as([*]T, @ptrCast(@alignCast(j.scratch.ptr + idx * bytes)))[0..a.longest];
                switch (j.kind) {
                    .forward => causal.forward(T, P(T, a.q), P(T, a.k), P(T, a.v), P(T, j.out[0].?), a.dims, sc, r0, r1, pv),
                    .rows => causal.backwardRows(T, P(T, a.q), P(T, a.k), P(T, a.v), P(T, a.g.?), P(T, j.out[0].?), @as([*]S, @ptrCast(@alignCast(j.st.?))), a.dims, sc, r0, r1, pv),
                    .keys => causal.backwardKeys(T, P(T, a.q), P(T, a.k), P(T, a.v), P(T, a.g.?), @as([*]const S, @ptrCast(@alignCast(j.st.?))), P(T, j.out[1].?), P(T, j.out[2].?), a.dims, sc, r0, r1),
                }
            },
            .i32 => unreachable,
        }
    }
};

fn runCausal(it: *Interp, job: *CausalJob, work: usize) Error!void {
    job.parts = @min(partsOf(it, work), @max(job.rows, 1));
    const esize = job.a.q.dtype.size();
    job.scratch = try it.alloc().alignedAlloc(u8, .@"16", job.parts * @max(job.a.longest, 1) * esize);
    if (job.rows > 0) pool.run(@intCast(job.parts), job.parts, job, CausalJob.part);
}

/// tensor causal Q K V ?-spans LENGTHS?: the causal self-attention
/// softmax(Q K^T / sqrt(d) + M) V of each span of rows, with the bits of
/// the tape method `causal` and no n by n table (causal.zig).
fn cmdCausal(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    const usage = "causal q k v ?-spans lengths? ?-stats?";
    var a = try causalArgs(it, argv, false, "causal", usage);
    if (a.q.dev != null) return devCausal(it, &a);
    const o = try newT(it, a.q.dtype, &.{ a.q.shape[0], a.v.shape[1] });
    try charge(it, a.pairs *| (a.dims.d + a.dims.dv), W.madd);
    try charge(it, a.pairs, W.math);
    var job: CausalJob = .{ .a = &a, .kind = .forward, .out = .{ o, null, null }, .st = null, .scratch = &.{}, .rows = a.q.shape[0], .parts = 1 };
    try runCausal(it, &job, a.pairs *| (a.dims.d + a.dims.dv));
    o.plainNans();
    if (!a.want_stats) return ret(o);
    // The statistics: the log2 of the sum of the exponentials of the
    // scores of each row, as the GPU kernel gives them.
    const n = a.q.shape[0];
    const st = try newT(it, a.q.dtype, &.{n});
    const scratch = try it.alloc().alloc(f64, @max(a.longest, 1));
    switch (a.q.dtype) {
        inline .f32, .f64 => |d| {
            const T = comptime d.Elem();
            const sc = causalScale(a.dims.d);
            const q = P(T, a.q);
            const kk = P(T, a.k);
            for (0..n) |i| {
                var base: usize = 0;
                for (a.dims.spans) |l| {
                    if (i < base + l) break;
                    base += l;
                }
                var m: f64 = -std.math.inf(f64);
                for (base..i + 1) |j| {
                    var acc: f64 = 0;
                    for (0..a.dims.d) |t| acc += @as(f64, q[i * a.dims.d + t]) * @as(f64, kk[j * a.dims.d + t]);
                    scratch[j - base] = acc * sc;
                    m = @max(m, acc * sc);
                }
                var sum: f64 = 0;
                for (base..i + 1) |j| sum += @exp(scratch[j - base] - m);
                P(T, st)[i] = @floatCast((m + @log(sum)) / std.math.ln2);
            }
        },
        .i32 => unreachable,
    }
    return list3(it, &.{ o, st });
}

/// tensor causalgrad Q K V G ?-spans LENGTHS?: the gradients {dQ dK dV}
/// of `causal` for the gradient G of its output, with the bits of the
/// backward of the tape method `causal`.
fn cmdCausalgrad(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    const usage = "causalgrad q k v g ?-spans lengths? ?-out o -stats s?";
    var a = try causalArgs(it, argv, true, "causalgrad", usage);
    if (a.q.dev != null) return devCausalgrad(it, &a);
    const n = a.q.shape[0];
    const dq = try newT(it, a.q.dtype, a.q.dims());
    const dk = try newT(it, a.q.dtype, a.q.dims());
    const dv = try newT(it, a.q.dtype, a.v.dims());
    const work = a.pairs *| (2 * a.dims.d + 2 * a.dims.dv);
    try charge(it, work *| 2, W.madd);
    try charge(it, a.pairs *| 2, W.math);
    const ssize: usize = switch (a.q.dtype) {
        .f32 => @sizeOf(causal.Stats(f32)),
        else => @sizeOf(causal.Stats(f64)),
    };
    const st = try it.alloc().alignedAlloc(u8, .@"16", @max(n, 1) * ssize);
    var job: CausalJob = .{ .a = &a, .kind = .rows, .out = .{ dq, dk, dv }, .st = st.ptr, .scratch = &.{}, .rows = n, .parts = 1 };
    try runCausal(it, &job, work);
    job.kind = .keys;
    try runCausal(it, &job, work);
    for ([_]*Tensor{ dq, dk, dv }) |t| t.plainNans();
    return list3(it, &.{ dq, dk, dv });
}

/// The spans of rows as two i32 arrays on the GPU: the first and the last
/// row of the span of each row.
fn devSpans(it: *Interp, a: *const CausalArgs) Error![2]*Tensor {
    const n = a.q.shape[0];
    const first = try it.alloc().alloc(i32, @max(n, 1));
    const last = try it.alloc().alloc(i32, @max(n, 1));
    var base: usize = 0;
    for (a.dims.spans) |l| {
        for (base..base + l) |r| {
            first[r] = @intCast(base);
            last[r] = @intCast(base + l - 1);
        }
        base += l;
    }
    return .{ try devIdx(it, first[0..@max(n, 1)]), try devIdx(it, last[0..@max(n, 1)]) };
}

/// Fails with the error code ZTCL TENSOR NOKERNEL when the GPU has no
/// kernel for the call: the tape then uses the steps.
fn devAttnCheck(it: *Interp, a: *const CausalArgs, comptime who: []const u8) Error!void {
    if (comptime !gpu.enabled) unreachable;
    if (gpu.is_metal) return it.failCode("ZTCL TENSOR NOKERNEL", "tensor " ++ who ++ ": the Metal GPU has no kernel of " ++ who, .{});
    const d = a.dims.d;
    const sized = for (ptx_attn.dims) |x| {
        if (x == d) break true;
    } else false;
    if (a.q.dtype != .f32 or a.dims.dv != d or !sized) {
        return it.failCode("ZTCL TENSOR NOKERNEL", "tensor " ++ who ++ ": on the GPU the command needs f32, and Q, K, and V of the same width: 32, 64, or 128", .{});
    }
    try devCount(it, a.q.count);
}

/// The scale of the scores in the log2 units of the kernels.
fn attnScales(d: usize) [2]f32 {
    const sc = causalScale(d);
    return .{ @floatCast(sc / std.math.ln2), @floatCast(sc) };
}

fn devCausal(it: *Interp, a: *const CausalArgs) Error!Value {
    if (comptime !gpu.enabled) unreachable;
    try devAttnCheck(it, a, "causal");
    const n = a.q.shape[0];
    const d: u32 = @intCast(a.dims.d);
    const o = try gpu.newDev(it, .f32, &.{ n, d });
    const st = try gpu.newDev(it, .f32, &.{n});
    try charge(it, a.pairs *| (2 * d), W.madd);
    try charge(it, a.pairs, W.math);
    if (n > 0) {
        const sp = try devSpans(it, a);
        var pq = gpu.ptrOf(a.q);
        var pk = gpu.ptrOf(a.k);
        var pv = gpu.ptrOf(a.v);
        var po = gpu.ptrOf(o);
        var pl = gpu.ptrOf(st);
        var prs = gpu.ptrOf(sp[0]);
        var nn: u32 = @intCast(n);
        var sl = attnScales(d)[0];
        var params = [_]?*anyopaque{ &pq, &pk, &pv, &po, &pl, &prs, &nn, &sl };
        var nb: [32]u8 = undefined;
        try gpu.runAttn(it, kname(&nb, "attn_fwd_{d}", .{d}), @intCast((n + ptx_attn.block_rows - 1) / ptx_attn.block_rows), &params);
    }
    if (!a.want_stats) return ret(o);
    return list3(it, &.{ o, st });
}

fn devCausalgrad(it: *Interp, a: *const CausalArgs) Error!Value {
    if (comptime !gpu.enabled) unreachable;
    try devAttnCheck(it, a, "causalgrad");
    const n = a.q.shape[0];
    const d: u32 = @intCast(a.dims.d);
    const out = a.out orelse return fail(it, "tensor causalgrad: on the GPU the command needs -out O and -stats S of causal -stats", .{});
    const stats = a.stats orelse return fail(it, "tensor causalgrad: on the GPU the command needs -out O and -stats S of causal -stats", .{});
    if (!std.mem.eql(u32, out.dims(), a.v.dims()) or stats.rank != 1 or stats.shape[0] != n or out.dtype != .f32 or stats.dtype != .f32) {
        return fail(it, "tensor causalgrad: -out needs the shape of V, and -stats one value for each row", .{});
    }
    const dq = try gpu.newDev(it, .f32, a.q.dims());
    const dk = try gpu.newDev(it, .f32, a.q.dims());
    const dv = try gpu.newDev(it, .f32, a.v.dims());
    try charge(it, a.pairs *| (8 * d), W.madd);
    try charge(it, a.pairs *| 2, W.math);
    if (n > 0) {
        const sp = try devSpans(it, a);
        const dd = try gpu.newDev(it, .f32, &.{n});
        const sc = attnScales(d);
        var pq = gpu.ptrOf(a.q);
        var pk = gpu.ptrOf(a.k);
        var pv = gpu.ptrOf(a.v);
        var po = gpu.ptrOf(out);
        var pg = gpu.ptrOf(a.g.?);
        var pl = gpu.ptrOf(stats);
        var prs = gpu.ptrOf(sp[0]);
        var pre = gpu.ptrOf(sp[1]);
        var pdq = gpu.ptrOf(dq);
        var pdk = gpu.ptrOf(dk);
        var pdv = gpu.ptrOf(dv);
        var pdd = gpu.ptrOf(dd);
        var nn: u32 = @intCast(n);
        var sl = sc[0];
        var scl = sc[1];
        const grid: u32 = @intCast((n + ptx_attn.block_rows - 1) / ptx_attn.block_rows);
        var nb: [32]u8 = undefined;
        var p1 = [_]?*anyopaque{ &pq, &pk, &pv, &po, &pg, &pl, &prs, &pdq, &pdd, &nn, &sl, &scl };
        try gpu.runAttn(it, kname(&nb, "attn_dq_{d}", .{d}), grid, &p1);
        var p2 = [_]?*anyopaque{ &pq, &pk, &pv, &pg, &pl, &pdd, &pre, &pdk, &pdv, &nn, &sl, &scl };
        try gpu.runAttn(it, kname(&nb, "attn_dkv_{d}", .{d}), grid, &p2);
    }
    return list3(it, &.{ dq, dk, dv });
}

/// tensor rmsnorm X W EPS: each row x of X times r = 1 / sqrt(mean(x * x)
/// + EPS), then times W, with the bits of `mul [mul X R] W`, where R is
/// `[expr {1.0 / sqrt([item [mean [square X]]] + EPS)}]` for the row.
fn cmdRmsnorm(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    try arity(it, argv, 3, "rmsnorm x w eps");
    const x = try tensorOf(it, argv[1]);
    const w = try tensorOf(it, argv[2]);
    const eps = try number(it, argv[3]);
    if (x.dtype != w.dtype) return fail(it, "tensor rmsnorm: the dtypes {s} and {s} differ", .{ x.dtype.name(), w.dtype.name() });
    if (x.dtype == .i32) return fail(it, "tensor rmsnorm: the operation needs a float dtype", .{});
    if (x.rank == 0 or w.rank != 1 or w.shape[0] != x.shape[x.rank - 1] or w.shape[0] == 0) {
        return fail(it, "tensor rmsnorm: the shapes {{{s}}} and {{{s}}} do not match: W is one row of X", .{ try dimsText(it, x.dims()), try dimsText(it, w.dims()) });
    }
    const o = try newT(it, x.dtype, x.dims());
    try charge(it, x.count, 4 * W.cheap);
    const d = w.shape[0];
    switch (x.dtype) {
        inline .f32, .f64 => |dt| {
            const T = comptime dt.Elem();
            k.rmsnorm(T, P(T, x), P(T, w), P(T, o), x.count / d, d, eps);
        },
        .i32 => unreachable,
    }
    o.plainNans();
    return ret(o);
}

/// tensor layernorm X W B EPS: the layer norm of each row of the last
/// axis, times the weight row W, plus the bias row B (`k.layernorm`).
fn cmdLayernorm(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    try arity(it, argv, 4, "layernorm x w b eps");
    if (onDev(argv[1])) return devLayernorm(it, argv);
    const x = try tensorOf(it, argv[1]);
    const w = try tensorOf(it, argv[2]);
    const b = try tensorOf(it, argv[3]);
    const eps = try number(it, argv[4]);
    if (x.dtype != w.dtype or x.dtype != b.dtype) return fail(it, "tensor layernorm: the tensors differ in dtype", .{});
    if (x.dtype == .i32) return fail(it, "tensor layernorm: the operation needs a float dtype", .{});
    if (x.rank == 0 or w.rank != 1 or w.shape[0] != x.shape[x.rank - 1] or w.shape[0] == 0 or !std.mem.eql(u32, w.dims(), b.dims())) {
        return fail(it, "tensor layernorm: the shapes {{{s}}}, {{{s}}}, and {{{s}}} do not match: W and B are each one row of X", .{ try dimsText(it, x.dims()), try dimsText(it, w.dims()), try dimsText(it, b.dims()) });
    }
    const o = try newT(it, x.dtype, x.dims());
    try charge(it, x.count, 7 * W.cheap);
    const d = w.shape[0];
    switch (x.dtype) {
        inline .f32, .f64 => |dt| {
            const T = comptime dt.Elem();
            k.layernorm(T, P(T, x), P(T, w), P(T, b), P(T, o), x.count / d, d, eps);
        },
        .i32 => unreachable,
    }
    o.plainNans();
    return ret(o);
}

/// tensor layernormgrad X W G EPS: {DX XH}, the gradient of layernorm
/// with respect to X for the gradient G of its output, and X normalized
/// (`k.layernormGrad`), with no tensor for each step.
fn cmdLayernormgrad(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    try arity(it, argv, 4, "layernormgrad x w g eps");
    const ondev = onDev(argv[1]);
    const x = if (ondev) try devArg(it, argv[1], "layernormgrad") else try tensorOf(it, argv[1]);
    const w = if (ondev) try devArg(it, argv[2], "layernormgrad") else try tensorOf(it, argv[2]);
    const g = if (ondev) try devArg(it, argv[3], "layernormgrad") else try tensorOf(it, argv[3]);
    const eps = try number(it, argv[4]);
    if (x.dtype != w.dtype or x.dtype != g.dtype) return fail(it, "tensor layernormgrad: the tensors differ in dtype", .{});
    if (x.dtype == .i32) return fail(it, "tensor layernormgrad: the operation needs a float dtype", .{});
    if (x.rank == 0 or w.rank != 1 or w.shape[0] != x.shape[x.rank - 1] or w.shape[0] == 0 or !std.mem.eql(u32, x.dims(), g.dims())) {
        return fail(it, "tensor layernormgrad: the shapes {{{s}}}, {{{s}}}, and {{{s}}} do not match: W is one row of X, and G has the shape of X", .{ try dimsText(it, x.dims()), try dimsText(it, w.dims()), try dimsText(it, g.dims()) });
    }
    const d = w.shape[0];
    const rows = x.count / d;
    if (ondev) {
        if (comptime !gpu.enabled) unreachable;
        if (gpu.is_metal) return it.failCode("ZTCL TENSOR NOKERNEL", "tensor layernormgrad: the Metal GPU has no kernel of layernormgrad", .{});
        try devCount(it, 2 * x.count);
        const dx = try gpu.newDev(it, x.dtype, x.dims());
        const xh = try gpu.newDev(it, x.dtype, x.dims());
        try charge(it, x.count, 12 * W.cheap);
        if (rows > 0) {
            var nb: [48]u8 = undefined;
            var pa = gpu.ptrOf(x);
            var pw = gpu.ptrOf(w);
            var pg = gpu.ptrOf(g);
            var pd = gpu.ptrOf(dx);
            var ph = gpu.ptrOf(xh);
            var cols: u32 = d;
            var e = eps;
            var params = [_]?*anyopaque{ &pa, &pw, &pg, &pd, &ph, &cols, &e };
            try gpu.run(it, kname(&nb, "lngrad_{s}", .{@tagName(x.dtype)}), @intCast(rows), 256, &params);
        }
        return list3(it, &.{ dx, xh });
    }
    const dx = try newT(it, x.dtype, x.dims());
    const xh = try newT(it, x.dtype, x.dims());
    try charge(it, x.count, 12 * W.cheap);
    switch (x.dtype) {
        inline .f32, .f64 => |dt| {
            const T = comptime dt.Elem();
            k.layernormGrad(T, P(T, x), P(T, w), P(T, g), P(T, dx), P(T, xh), rows, d, eps);
        },
        .i32 => unreachable,
    }
    dx.plainNans();
    xh.plainNans();
    return list3(it, &.{ dx, xh });
}

/// tensor l2norm X ?EPS?: each row of the last axis over its L2 norm, or
/// over EPS when the norm is smaller (`k.l2norm`).
fn cmdL2norm(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2 and argv.len != 3) return it.wrongArgs("ztcl::tensor l2norm x ?eps?");
    const x = try tensorOf(it, argv[1]);
    const eps: f64 = if (argv.len == 3) try number(it, argv[2]) else 1e-12;
    if (x.dtype == .i32) return fail(it, "tensor l2norm: the operation needs a float dtype", .{});
    if (x.rank == 0) return fail(it, "tensor l2norm: the tensor has rank 0", .{});
    const o = try newT(it, x.dtype, x.dims());
    try charge(it, x.count, 3 * W.cheap);
    const d = x.shape[x.rank - 1];
    if (d > 0) switch (x.dtype) {
        inline .f32, .f64 => |dt| {
            const T = comptime dt.Elem();
            k.l2norm(T, P(T, x), P(T, o), x.count / d, d, eps);
        },
        .i32 => unreachable,
    };
    o.plainNans();
    return ret(o);
}

/// tensor rope X COS SIN: X * COS + swap(X) * SIN, where swap(X) swaps
/// each pair of elements 2i and 2i + 1 of the last axis. COS and SIN have
/// the shape of X. The bits are those of `add [mul X COS] [mul S SIN]`
/// with S the swapped X.
fn cmdRope(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    try arity(it, argv, 3, "rope x cos sin");
    const x = try tensorOf(it, argv[1]);
    const c = try tensorOf(it, argv[2]);
    const sn = try tensorOf(it, argv[3]);
    if (x.dtype != c.dtype or x.dtype != sn.dtype) return fail(it, "tensor rope: the tensors differ in dtype", .{});
    if (x.dtype == .i32) return fail(it, "tensor rope: the operation needs a float dtype", .{});
    if (x.rank == 0 or x.shape[x.rank - 1] % 2 != 0 or !std.mem.eql(u32, x.dims(), c.dims()) or !std.mem.eql(u32, x.dims(), sn.dims())) {
        return fail(it, "tensor rope: the shapes {{{s}}}, {{{s}}}, and {{{s}}} do not match: the three need one shape with an even last axis", .{ try dimsText(it, x.dims()), try dimsText(it, c.dims()), try dimsText(it, sn.dims()) });
    }
    const o = try newT(it, x.dtype, x.dims());
    try charge(it, x.count, 3 * W.cheap);
    switch (x.dtype) {
        inline .f32, .f64 => |dt| {
            const T = comptime dt.Elem();
            k.rope(T, P(T, x), P(T, c), P(T, sn), P(T, o), x.count);
        },
        .i32 => unreachable,
    }
    o.plainNans();
    return ret(o);
}

// ---- Order and search ----

fn rank1(it: *Interp, t: *const Tensor, comptime who: []const u8) Error!void {
    if (t.rank != 1) return fail(it, "tensor " ++ who ++ ": the tensor has rank {d}, and the command needs rank 1", .{t.rank});
    if (t.count > std.math.maxInt(i32)) return fail(it, "tensor " ++ who ++ ": the tensor has more than 2**31 - 1 elements", .{});
}

/// tensor argsort T ?-decreasing?: the indices of the elements of T in
/// rising order, or in falling order with -decreasing. The sort is
/// stable: equal elements keep the order of their indices. A NaN goes
/// after each number in both orders.
fn cmdArgsort(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2 and argv.len != 3) return it.wrongArgs("ztcl::tensor argsort tensor ?-decreasing?");
    var down = false;
    if (argv.len == 3) {
        const o = try it.str(argv[2]);
        if (!eql(o, "-decreasing")) return fail(it, "tensor argsort: unknown option \"{s}\"", .{o});
        down = true;
    }
    const t = try tensorOf(it, argv[1]);
    try rank1(it, t, "argsort");
    const o = try newT(it, .i32, &.{@intCast(t.count)});
    const lg: usize = if (t.count < 2) 1 else std.math.log2_int_ceil(usize, t.count);
    try charge(it, t.count *| lg, W.cheap);
    const tmp = try it.alloc().alloc(i32, t.count);
    defer it.alloc().free(tmp);
    switch (t.dtype) {
        inline else => |d| k.argsort(d.Elem(), P(d.Elem(), t), o.items(i32), tmp, down),
    }
    return ret(o);
}

/// tensor topk T K ?-smallest?: the indices of the K largest elements of
/// T, the largest first, or of the K smallest with -smallest. They are
/// the first K indices of `argsort`, so equal elements keep the order of
/// their indices, and a NaN goes last. A K above the count gives each
/// index.
fn cmdTopk(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 3 and argv.len != 4) return it.wrongArgs("ztcl::tensor topk tensor k ?-smallest?");
    var down = true;
    if (argv.len == 4) {
        const o = try it.str(argv[3]);
        if (!eql(o, "-smallest")) return fail(it, "tensor topk: unknown option \"{s}\"", .{o});
        down = false;
    }
    const t = try tensorOf(it, argv[1]);
    try rank1(it, t, "topk");
    const kv = try it.int(argv[2]);
    if (kv < 0) return fail(it, "tensor topk: K is {d}, and it needs 0 or more", .{kv});
    const kk: usize = @min(@as(u64, @intCast(kv)), t.count);
    const o = try newT(it, .i32, &.{@intCast(kk)});
    const lg: usize = std.math.log2_int_ceil(usize, kk + 1);
    try charge(it, t.count *| (lg + 1), W.cheap);
    switch (t.dtype) {
        inline else => |d| k.topk(d.Elem(), P(d.Elem(), t), t.count, o.items(i32), down),
    }
    return ret(o);
}

/// tensor cumsum T: the running sum along the last axis. A sum of f32
/// elements adds in an f64 accumulator, as `sum` does, and each output
/// rounds to f32. An i32 sum wraps.
fn cmdCumsum(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    try arity(it, argv, 1, "cumsum tensor");
    const t = try tensorOf(it, argv[1]);
    if (t.rank == 0) return fail(it, "tensor cumsum: the tensor has rank 0", .{});
    const o = try newT(it, t.dtype, t.dims());
    try charge(it, t.count, W.cheap);
    const n = t.shape[t.rank - 1];
    if (o.count > 0) switch (t.dtype) {
        inline else => |d| k.cumsum(d.Elem(), P(d.Elem(), t), P(d.Elem(), o), t.count / n, n),
    };
    o.plainNans();
    return ret(o);
}

/// tensor where T: the indices of the elements of T that are not 0, in
/// rising order, as an i32 tensor of rank 1. A NaN is not 0.
fn cmdWhere(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    try arity(it, argv, 1, "where tensor");
    const t = try tensorOf(it, argv[1]);
    try rank1(it, t, "where");
    try charge(it, t.count, W.cheap);
    const n = switch (t.dtype) {
        inline else => |d| k.countNonzero(d.Elem(), P(d.Elem(), t), t.count),
    };
    const o = try newT(it, .i32, &.{@intCast(n)});
    switch (t.dtype) {
        inline else => |d| k.nonzero(d.Elem(), P(d.Elem(), t), t.count, o.items(i32)),
    }
    return ret(o);
}

/// tensor above T X: the first index i with T[i] > X, or the size of T
/// when no element is above X. For a T in rising order, such as a
/// cumulative sum, it is the place of X in T.
fn cmdAbove(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    try arity(it, argv, 2, "above tensor x");
    const t = try tensorOf(it, argv[1]);
    try rank1(it, t, "above");
    const x = try number(it, argv[2]);
    try charge(it, t.count, W.cheap);
    const i = switch (t.dtype) {
        inline else => |d| k.firstAbove(d.Elem(), P(d.Elem(), t), t.count, x),
    };
    return .{ .int = @intCast(i) };
}

// ---- Reductions ----

fn Red(comptime op: k.RedOp, comptime who: []const u8) interp.NativeFn {
    return struct {
        fn f(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
            if (argv.len < 2) return it.wrongArgs("ztcl::tensor " ++ who ++ " tensor ?-axis n? ?-keepdims?" ++ (if (op == .sum) " ?-fast?" else ""));
            if (onDev(argv[1])) return devRed(it, op, argv, who);
            const t = try tensorOf(it, argv[1]);
            var axis: ?i64 = null;
            var keep = false;
            var fast = false;
            var i: usize = 2;
            while (i < argv.len) : (i += 1) {
                const o = try it.str(argv[i]);
                if (eql(o, "-axis") and i + 1 < argv.len) {
                    i += 1;
                    axis = try it.int(argv[i]);
                } else if (eql(o, "-keepdims")) {
                    keep = true;
                } else if (op == .sum and eql(o, "-fast")) {
                    fast = true;
                } else return fail(it, "tensor " ++ who ++ ": unknown option \"{s}\"", .{o});
            }
            const rank: i64 = t.rank;
            var outer: usize = 1;
            var n: usize = t.count;
            var inner: usize = 1;
            var od: Dims = .{};
            if (axis) |ax0| {
                var ax = ax0;
                if (ax < 0) ax += rank;
                if (ax < 0 or ax >= rank) return fail(it, "tensor " ++ who ++ ": axis is outside the rank {d}", .{rank});
                const a: usize = @intCast(ax);
                outer = tv.countOf(t.shape[0..a]) orelse return fail(it, "tensor: the shape is too large", .{});
                n = t.shape[a];
                inner = tv.countOf(t.shape[a + 1 .. t.rank]) orelse return fail(it, "tensor: the shape is too large", .{});
                for (t.dims(), 0..) |d, j| {
                    if (j == a) {
                        if (keep) {
                            od.d[od.n] = 1;
                            od.n += 1;
                        }
                    } else {
                        od.d[od.n] = d;
                        od.n += 1;
                    }
                }
            } else if (keep) {
                od.n = t.rank;
                for (od.d[0..od.n]) |*d| d.* = 1;
            }
            if (fast and axis != null) return fail(it, "tensor sum: -fast needs the sum of all elements", .{});
            if (n == 0 and (op == .max or op == .min or op == .argmax)) return fail(it, "tensor " ++ who ++ ": the axis is empty", .{});
            if (op == .argmax and n > @as(usize, std.math.maxInt(i32)) + 1) return fail(it, "tensor argmax: the axis has more than 2**31 elements", .{});
            const odt: DType = if (op == .argmax) .i32 else t.dtype;
            const o = try newT(it, odt, od.slice());
            try charge(it, t.count +| o.count, W.cheap);
            if (o.count > 0) switch (t.dtype) {
                inline else => |d| {
                    const T = comptime d.Elem();
                    if (fast) {
                        P(T, o)[0] = k.sumFast(T, P(T, t), t.count);
                    } else {
                        k.reduce(T, op, P(T, t), P(T, o), outer, n, inner);
                    }
                },
            };
            o.plainNans();
            return ret(o);
        }
    }.f;
}

fn Soft(comptime plain: bool, comptime who: []const u8) interp.NativeFn {
    return struct {
        fn f(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
            try arity(it, argv, 1, who ++ " tensor");
            if (onDev(argv[1])) return devSoft(it, plain, argv[1].tensor, who);
            const t = try tensorOf(it, argv[1]);
            if (t.rank < 2) return fail(it, "tensor " ++ who ++ ": the command needs rank 2 or more", .{});
            if (t.dtype == .i32) return fail(it, "tensor " ++ who ++ ": the operation needs a float dtype", .{});
            const cols = t.shape[t.rank - 1];
            if (cols == 0) return fail(it, "tensor " ++ who ++ ": the rows are empty", .{});
            const o = try newT(it, t.dtype, t.dims());
            try charge(it, t.count *| 2, W.math);
            switch (t.dtype) {
                .f32 => k.logsoftmax(f32, P(f32, t), P(f32, o), t.count / cols, cols, plain),
                .f64 => k.logsoftmax(f64, P(f64, t), P(f64, o), t.count / cols, cols, plain),
                .i32 => unreachable,
            }
            o.plainNans();
            return ret(o);
        }
    }.f;
}

/// The index of `pick` and `unpick`: one i32 for each row, each inside
/// the columns.
fn rowIndex(it: *Interp, v: Value, rows: usize, cols: usize, comptime who: []const u8) Error![]const i32 {
    const idx = try indices(it, v, who);
    if (idx.len != rows) return fail(it, "tensor " ++ who ++ ": the command needs a matrix and one i32 index for each row", .{});
    for (idx) |c| {
        if (c < 0 or c >= cols) return fail(it, "tensor " ++ who ++ ": index out of range", .{});
    }
    return idx;
}

fn cmdPick(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    try arity(it, argv, 2, "pick tensor index");
    if (onDev(argv[1])) return devPick(it, false, argv);
    const t = try tensorOf(it, argv[1]);
    if (t.rank != 2) return fail(it, "tensor pick: the command needs a matrix and one i32 index for each row", .{});
    const r = t.shape[0];
    const c = t.shape[1];
    const idx = try rowIndex(it, argv[2], r, c, "pick");
    const o = try newT(it, t.dtype, &.{r});
    try charge(it, r, W.copy);
    switch (t.dtype) {
        inline else => |d| _ = k.pick(d.Elem(), P(d.Elem(), t), idx.ptr, P(d.Elem(), o), r, c),
    }
    return ret(o);
}

fn cmdUnpick(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    try arity(it, argv, 3, "unpick g index shape");
    if (onDev(argv[1])) return devPick(it, true, argv);
    const g = try tensorOf(it, argv[1]);
    const shape = try shapeOf(it, argv[3]);
    if (shape.n != 2 or g.count != shape.d[0]) return fail(it, "tensor unpick: the shapes do not match", .{});
    const r = shape.d[0];
    const c = shape.d[1];
    const idx = try rowIndex(it, argv[2], r, c, "unpick");
    const o = try newT(it, g.dtype, shape.slice());
    try charge(it, o.count, W.copy);
    switch (g.dtype) {
        inline else => |d| _ = k.unpick(d.Elem(), P(d.Elem(), g), idx.ptr, P(d.Elem(), o), r, c),
    }
    return ret(o);
}

/// tensor ungather G INDEX N: N rows, each the sum of the rows of G whose
/// index is its number, added in the order of INDEX. It is the adjoint of
/// `gather`: the gradient of the rows of an embedding.
fn cmdUngather(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    try arity(it, argv, 3, "ungather g index n");
    if (onDev(argv[1])) return devUngather(it, argv[1].tensor, argv);
    const g = try tensorOf(it, argv[1]);
    const idx = try indices(it, argv[2], "ungather");
    const n = try it.int(argv[3]);
    if (g.rank == 0 or g.shape[0] != idx.len) return fail(it, "tensor ungather: the index has {d} rows, and the tensor {d}", .{ idx.len, if (g.rank == 0) 0 else g.shape[0] });
    if (n < 0 or n > std.math.maxInt(u32)) return fail(it, "tensor ungather: the count {d} is out of range", .{n});
    for (idx) |r| {
        if (r < 0 or r >= n) return fail(it, "tensor ungather: row {d} is outside 0..{d}", .{ r, n - 1 });
    }
    var dims: Dims = .{ .n = g.rank };
    @memcpy(dims.d[0..g.rank], g.dims());
    dims.d[0] = @intCast(n);
    const o = try newT(it, g.dtype, dims.slice());
    try charge(it, o.count, W.copy);
    try charge(it, g.count, W.cheap);
    const cols = if (g.shape[0] == 0) 0 else g.count / g.shape[0];
    switch (g.dtype) {
        inline else => |d| _ = k.ungather(d.Elem(), P(d.Elem(), g), idx.ptr, P(d.Elem(), o), idx.len, cols, @intCast(n)),
    }
    o.plainNans();
    return ret(o);
}

/// tensor scatter T INDEX ROWS: a copy of T with row INDEX[i] set to row i
/// of ROWS, in the order of INDEX, so the last of two equal indices wins.
fn cmdScatter(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    try arity(it, argv, 3, "scatter tensor index rows");
    if (onDev(argv[1]) or onDev(argv[3])) return devScatter(it, argv);
    const t = try tensorOf(it, argv[1]);
    const idx = try indices(it, argv[2], "scatter");
    const rs = try tensorOf(it, argv[3]);
    if (t.rank == 0) return fail(it, "tensor scatter: the tensor has rank 0", .{});
    if (rs.dtype != t.dtype) return fail(it, "tensor scatter: the dtypes {s} and {s} differ", .{ t.dtype.name(), rs.dtype.name() });
    if (rs.rank != t.rank or rs.shape[0] != idx.len or !std.mem.eql(u32, rs.dims()[1..], t.dims()[1..])) {
        return fail(it, "tensor scatter: the rows {{{s}}} do not match the tensor {{{s}}} and an index of {d}", .{ try dimsText(it, rs.dims()), try dimsText(it, t.dims()), idx.len });
    }
    const n = t.shape[0];
    for (idx) |r| {
        if (r < 0 or r >= n) return fail(it, "tensor scatter: row {d} is outside 0..{d}", .{ r, @as(i64, n) - 1 });
    }
    const o = try newT(it, t.dtype, t.dims());
    try charge(it, t.count +| rs.count, W.copy);
    const rb = try rowBytes(it, t);
    @memcpy(o.bytes(), t.bytes());
    for (idx, 0..) |r, i| @memcpy(o.data[@as(usize, @intCast(r)) * rb ..][0..rb], rs.data[i * rb ..][0..rb]);
    return ret(o);
}

/// tensor window X W: the rows r..r+W-1 of the matrix X side by side in
/// row r of the result, (n - W + 1) by W cols. A convolution of width W
/// over the rows of X is `matmul [window X W] K`.
fn cmdWindow(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    try arity(it, argv, 2, "window x w");
    if (onDev(argv[1])) return devWindow(it, argv[1].tensor, argv[2]);
    const x = try tensorOf(it, argv[1]);
    const w = try it.int(argv[2]);
    if (x.rank != 2) return fail(it, "tensor window: the tensor needs rank 2", .{});
    if (w < 1 or w > x.shape[0]) return fail(it, "tensor window: the width {d} is outside 1..{d}", .{ w, x.shape[0] });
    const wu: usize = @intCast(w);
    const cols = std.math.mul(u32, x.shape[1], @intCast(wu)) catch return fail(it, "tensor window: the result is too large", .{});
    const o = try newT(it, x.dtype, &.{ x.shape[0] - @as(u32, @intCast(wu)) + 1, cols });
    try charge(it, o.count, W.copy);
    switch (x.dtype) {
        inline else => |d| k.window(d.Elem(), P(d.Elem(), x), P(d.Elem(), o), x.shape[0], x.shape[1], wu),
    }
    return ret(o);
}

/// tensor unwindow G W: the adjoint of `window`. G is (n - W + 1) by W
/// cols, and the result n by cols.
fn cmdUnwindow(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    try arity(it, argv, 2, "unwindow g w");
    if (onDev(argv[1])) return devUnwindow(it, argv[1].tensor, argv[2]);
    const g = try tensorOf(it, argv[1]);
    const w = try it.int(argv[2]);
    if (g.rank != 2) return fail(it, "tensor unwindow: the tensor needs rank 2", .{});
    if (w < 1 or g.shape[1] % @as(u32, @intCast(@min(w, std.math.maxInt(u32)))) != 0) return fail(it, "tensor unwindow: the width {d} does not divide the {d} columns", .{ w, g.shape[1] });
    const wu: usize = @intCast(w);
    const cols: u32 = @intCast(g.shape[1] / wu);
    const n = std.math.add(u32, g.shape[0], @intCast(wu - 1)) catch return fail(it, "tensor unwindow: the result is too large", .{});
    const o = try newT(it, g.dtype, &.{ n, cols });
    try charge(it, o.count, W.copy);
    try charge(it, g.count, W.cheap);
    switch (g.dtype) {
        inline else => |d| k.unwindow(d.Elem(), P(d.Elem(), g), P(d.Elem(), o), n, cols, wu),
    }
    o.plainNans();
    return ret(o);
}

/// The options -NAME VALUE of `adam` and `sgd`, from argv[first..].
fn optNumbers(it: *Interp, argv: []const Value, first: usize, names: []const []const u8, vals: []f64, comptime who: []const u8) Error!void {
    if ((argv.len - first) % 2 != 0) return fail(it, "tensor " ++ who ++ ": the option \"{s}\" has no value", .{try it.str(argv[argv.len - 1])});
    var i = first;
    while (i < argv.len) : (i += 2) {
        const o = try it.str(argv[i]);
        for (names, 0..) |nm, j| {
            if (o.len > 1 and o[0] == '-' and eql(o[1..], nm)) {
                vals[j] = try number(it, argv[i + 1]);
                break;
            }
        } else return fail(it, "tensor " ++ who ++ ": unknown option \"{s}\"", .{o});
    }
}

fn sameAs(it: *Interp, p: *const Tensor, ts: []const *const Tensor, comptime who: []const u8) Error!void {
    if (p.dtype == .i32) return fail(it, "tensor " ++ who ++ ": the operation needs a float dtype", .{});
    for (ts) |t| {
        if (t.dtype != p.dtype or !std.mem.eql(u32, t.dims(), p.dims())) return fail(it, "tensor " ++ who ++ ": the tensors differ in dtype or shape", .{});
    }
}

fn list3(it: *Interp, ts: []const *Tensor) Error!Value {
    const l = try value.allocList(it.alloc(), ts.len);
    for (l.obj.buf, ts) |*o, t| o.* = ret(t);
    return .{ .list = l };
}

/// tensor adam P G M V STEP ?-lr LR? ?-beta1 B1? ?-beta2 B2? ?-eps EPS?
/// ?-decay WD?: one step of Adam (AdamW with -decay) on the parameter P
/// with the gradient G and the moments M and V. Gives {P M V}.
/// The arguments of `adam` with a step or an -lr of one element as a
/// tensor. Outside a capture of `gpu graph` the value is read as a
/// number; in a capture, the tensor stays for `adamf` (on the GPU).
const AdamScalars = struct {
    buf: [16]Value = undefined,
    n: usize = 0,
    step: ?*Tensor = null,
    lr: ?*Tensor = null,

    fn args(a: *const AdamScalars) []const Value {
        return a.buf[0..a.n];
    }
};

fn scalarTensor(it: *Interp, v: Value, keep: bool, comptime what: []const u8) Error!struct { v: Value, t: ?*Tensor } {
    if (v != .tensor) return .{ .v = v, .t = null };
    const t = v.tensor;
    if (t.count != 1) return fail(it, "tensor adam: the " ++ what ++ " tensor has {d} elements, not 1", .{t.count});
    if (keep and t.dev != null) return .{ .v = .{ .int = 1 }, .t = t };
    const h = try tensorOf(it, v);
    const x: f64 = switch (h.dtype) {
        .f32 => P(f32, h)[0],
        .f64 => P(f64, h)[0],
        .i32 => @floatFromInt(P(i32, h)[0]),
    };
    if (comptime std.mem.eql(u8, what, "step")) return .{ .v = .{ .int = @intFromFloat(@max(-1e18, @min(1e18, x))) }, .t = null };
    return .{ .v = .{ .double = x }, .t = null };
}

fn adamScalars(it: *Interp, argv: []const Value) Error!AdamScalars {
    var r: AdamScalars = .{};
    if (argv.len > r.buf.len) return fail(it, "tensor adam: too many options", .{});
    @memcpy(r.buf[0..argv.len], argv);
    r.n = argv.len;
    const keep = gpu.capturing(it);
    const st = try scalarTensor(it, argv[5], keep, "step");
    r.buf[5] = st.v;
    r.step = st.t;
    var i: usize = 6;
    while (i + 1 < argv.len) : (i += 2) {
        if (argv[i + 1] == .tensor and eql(try it.str(argv[i]), "-lr")) {
            const lr = try scalarTensor(it, argv[i + 1], keep, "lr");
            r.buf[i + 1] = lr.v;
            r.lr = lr.t;
        }
    }
    return r;
}

fn cmdAdam(it: *Interp, argv0: []const Value, _: ?*Cmd) Error!Value {
    if (argv0.len < 6) return it.wrongArgs("ztcl::tensor adam p g m v step ?-lr lr? ?-beta1 b1? ?-beta2 b2? ?-eps eps? ?-decay wd?");
    const sc = try adamScalars(it, argv0);
    const argv = sc.args();
    if (onDev(argv[1])) return devAdam(it, argv, &sc);
    const p = try tensorOf(it, argv[1]);
    const g = try tensorOf(it, argv[2]);
    const m = try tensorOf(it, argv[3]);
    const v = try tensorOf(it, argv[4]);
    const step = try it.int(argv[5]);
    if (step < 1) return fail(it, "tensor adam: the step {d} is below 1", .{step});
    var o = [_]f64{ 0.001, 0.9, 0.999, 1e-8, 0 };
    try optNumbers(it, argv, 6, &.{ "lr", "beta1", "beta2", "eps", "decay" }, &o, "adam");
    try sameAs(it, p, &.{ g, m, v }, "adam");
    const t: f64 = @floatFromInt(step);
    const c1 = 1.0 / (1.0 - std.math.pow(f64, o[1], t));
    const c2 = 1.0 / (1.0 - std.math.pow(f64, o[2], t));
    const po = try newT(it, p.dtype, p.dims());
    const mo = try newT(it, p.dtype, p.dims());
    const vo = try newT(it, p.dtype, p.dims());
    try charge(it, p.count, 10 * W.cheap + W.div);
    switch (p.dtype) {
        inline .f32, .f64 => |d| {
            const T = comptime d.Elem();
            k.adam(T, P(T, p), P(T, g), P(T, m), P(T, v), P(T, po), P(T, mo), P(T, vo), p.count, o[0], o[1], o[2], o[3], o[4], c1, c2);
        },
        .i32 => unreachable,
    }
    po.plainNans();
    mo.plainNans();
    vo.plainNans();
    return list3(it, &.{ po, mo, vo });
}

/// tensor sgd P G M ?-lr LR? ?-momentum MU? ?-decay WD? ?-nesterov 0|1?:
/// one step of SGD with momentum. Gives {P M}.
fn cmdSgd(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 4) return it.wrongArgs("ztcl::tensor sgd p g m ?-lr lr? ?-momentum mu? ?-decay wd? ?-nesterov bool?");
    if (onDev(argv[1])) return devSgd(it, argv);
    const p = try tensorOf(it, argv[1]);
    const g = try tensorOf(it, argv[2]);
    const m = try tensorOf(it, argv[3]);
    var o = [_]f64{ 0.01, 0, 0, 0 };
    try optNumbers(it, argv, 4, &.{ "lr", "momentum", "decay", "nesterov" }, &o, "sgd");
    try sameAs(it, p, &.{ g, m }, "sgd");
    const po = try newT(it, p.dtype, p.dims());
    const mo = try newT(it, p.dtype, p.dims());
    try charge(it, p.count, 6 * W.cheap);
    switch (p.dtype) {
        inline .f32, .f64 => |d| {
            const T = comptime d.Elem();
            k.sgd(T, P(T, p), P(T, g), P(T, m), P(T, po), P(T, mo), p.count, o[0], o[1], o[2], o[3] != 0);
        },
        .i32 => unreachable,
    }
    po.plainNans();
    mo.plainNans();
    return list3(it, &.{ po, mo });
}

fn cmdOnehot(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 3 and argv.len != 4) return it.wrongArgs("ztcl::tensor onehot index classes ?dtype?");
    if (onDev(argv[1])) return devOnehot(it, argv);
    const classes = try it.int(argv[2]);
    const cl = std.math.cast(u32, classes) orelse return fail(it, "tensor onehot: the count of classes {d} is out of range", .{classes});
    const dt: DType = if (argv.len == 4) try dtypeOf(it, argv[3]) else .f32;
    const idx = try indices(it, argv[1], "onehot");
    for (idx) |x| {
        if (x < 0 or x >= cl) return fail(it, "tensor onehot: index out of range", .{});
    }
    const o = try newT(it, dt, &.{ std.math.cast(u32, idx.len) orelse return fail(it, "tensor onehot: the index is too long", .{}), cl });
    try charge(it, o.count, W.copy);
    switch (dt) {
        inline else => |d| _ = k.onehot(d.Elem(), idx.ptr, P(d.Elem(), o), idx.len, cl),
    }
    return ret(o);
}

// ---- Kernels ----

/// The reference path of `map`: one call of `apply {PARAMS {expr
/// {EXPR}}}` for each element.
fn reference(it: *Interp, params: Value, body: []const u8, cols: []const *Tensor, res: *Tensor) Error!void {
    const lambda = try value.newList(it.alloc(), &.{ params, try value.newList(it.alloc(), &.{ .{ .str = "expr" }, .{ .str = body } }) });
    const words = try it.alloc().alloc(Value, 2 + cols.len);
    words[0] = .{ .str = "apply" };
    words[1] = lambda;
    for (res.items(f64), 0..) |*o, e| {
        for (cols, 0..) |c, j| words[2 + j] = .{ .double = c.items(f64)[e] };
        const v = try it.callWords(words);
        o.* = try number(it, v);
    }
}

/// The tensor `t` as f64 elements in the shape `dims`, by the broadcast
/// rule. A tensor of that shape and dtype comes back as it is.
fn columnOf(it: *Interp, t: *Tensor, dims: []const u32) Error!*Tensor {
    var src = t;
    if (src.dtype != .f64) {
        const o = try newT(it, .f64, src.dims());
        try charge(it, src.count, W.copy);
        switch (src.dtype) {
            inline else => |d| k.cast(d.Elem(), f64, P(d.Elem(), src), P(f64, o), src.count),
        }
        src = o;
    }
    if (std.mem.eql(u32, src.dims(), dims)) return src;
    var pa: Dims = .{};
    var pb: Dims = .{};
    var po: Dims = .{};
    if (!broadcast(src.dims(), dims, &pa, &pb, &po)) unreachable;
    const o = try newT(it, .f64, dims);
    try charge(it, o.count, W.copy);
    if (o.count > 0) k.binop(f64, .first, P(f64, src), P(f64, src), P(f64, o), po.n, &pa.d, &pa.d, &po.d);
    return o;
}

/// tensor map ?-interp|-compiled? ?-dtype DTYPE? PARAMS EXPR ARG ...
///
/// Runs the expression EXPR for each element of the broadcast of the
/// arguments. Each parameter is the element of its argument as an f64,
/// and the result rounds once to the output dtype. The reference path
/// runs `apply {PARAMS {expr {EXPR}}}` for each element. The compiled
/// path runs the vector program of a point proc (`point.compileKernel`)
/// over blocks of 1,024 elements. With no option, the compiled path runs
/// when the check of the point program accepts the expression.
fn cmdMap(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    const usage = "ztcl::tensor map ?-interp|-compiled? ?-dtype dtype? params expr ?arg ...?";
    const Mode = enum { auto, interp, compiled };
    var mode: Mode = .auto;
    var odt: ?DType = null;
    var i: usize = 1;
    while (i < argv.len) {
        const o = try it.str(argv[i]);
        if (eql(o, "-interp")) {
            mode = .interp;
        } else if (eql(o, "-compiled")) {
            mode = .compiled;
        } else if (eql(o, "-dtype") and i + 1 < argv.len) {
            i += 1;
            odt = try dtypeOf(it, argv[i]);
        } else break;
        i += 1;
    }
    if (argv.len < i + 2) return it.wrongArgs(usage);
    const pvals = try it.list(argv[i]);
    const body = try it.str(argv[i + 1]);
    const rest = argv[i + 2 ..];
    if (rest.len != pvals.len) return fail(it, "tensor map: {d} parameters and {d} arguments", .{ pvals.len, rest.len });
    const names = try it.alloc().alloc([]const u8, pvals.len);
    for (pvals, names) |v, *n| n.* = try it.str(v);
    // The tensors of the arguments and the shape of their broadcast. A
    // number is a scalar.
    const ts = try it.alloc().alloc(*Tensor, rest.len);
    var shape: Dims = .{};
    var dt: ?DType = odt;
    var any = false;
    for (rest, ts) |v, *t| {
        if (isNumber(v)) {
            t.* = try scalarOf(it, .f64, v);
            continue;
        }
        t.* = try tensorOf(it, v);
        if (dt == null) dt = t.*.dtype;
        var pa: Dims = .{};
        var pb: Dims = .{};
        var po: Dims = .{};
        if (any and !broadcast(shape.slice(), t.*.dims(), &pa, &pb, &po)) {
            return fail(it, "tensor: the shapes {{{s}}} and {{{s}}} do not broadcast", .{ try dimsText(it, shape.slice()), try dimsText(it, t.*.dims()) });
        }
        if (any) shape = po else {
            shape.n = t.*.rank;
            @memcpy(shape.d[0..shape.n], t.*.dims());
        }
        any = true;
    }
    if (!any) return fail(it, "tensor map: one argument must be a tensor", .{});
    const cols = try it.alloc().alloc(*Tensor, rest.len);
    for (ts, cols) |t, *c| c.* = try columnOf(it, t, shape.slice());
    const res = try newT(it, .f64, shape.slice());
    const n = res.count;
    // The check of the compiled path also gives the charge: one formula
    // of the count of elements and the operations of the expression, for
    // both paths. An expression that the check refuses runs on the
    // reference path, and each command of its calls uses its own units.
    const prog: ?*point.Program = point.compileKernel(it, "map", names, body) catch |e| switch (e) {
        error.TclError => if (mode == .compiled) return e else null,
        else => return e,
    };
    if (prog) |p| {
        try charge(it, n, point.kernelWork(p));
        var flag = false;
        if (mode != .interp) {
            var pts: point.Points = .{ .len = n, .flag = &flag };
            for (cols, 0..) |c, j| pts.in[@backingInt(point.kernel_fields[j])] = c.items(f64);
            @memset(res.items(f64), 0);
            pts.out[@backingInt(point.Out.offset)] = res.items(f64);
            const scratch = try it.alloc().alloc(f64, p.scratchLen());
            p.run(&pts, scratch);
        }
        // A NaN or an integer division by 0 in the program is an error
        // or another value in Tcl, so the reference path gives the
        // result. The charge above covers it: the calls of the
        // reference do not use the compute limit.
        if (mode == .interp or flag) {
            const saved = it.compute_limit;
            it.compute_limit = std.math.maxInt(@TypeOf(it.compute_limit));
            defer it.compute_limit = saved;
            try reference(it, argv[i], body, cols, res);
        }
    } else try reference(it, argv[i], body, cols, res);
    res.plainNans();
    const out_dt = dt.?;
    if (out_dt == .f64) return ret(res);
    const o = try newT(it, out_dt, res.dims());
    try charge(it, n, W.copy);
    defer o.plainNans();
    switch (out_dt) {
        inline else => |d| k.cast(f64, d.Elem(), P(f64, res), P(d.Elem(), o), n),
    }
    return ret(o);
}

// ---- The GPU (docs/dev/tensor-gpu.md) ----

const gpu_bit = @backingInt(interp.Capability.gpu);

/// The device of `to auto` and `device`: gpu with the capability and a
/// usable GPU.
fn autoDevice(it: *Interp) Error![]const u8 {
    if (comptime !gpu.enabled) return "cpu";
    if (it.capabilities & gpu_bit == 0) return "cpu";
    return if (try gpu.available(it)) "gpu" else "cpu";
}

/// tensor to cpu|gpu|auto TENSOR: the tensor on the device. A tensor
/// that is already there comes back with no copy.
fn cmdTo(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    try arity(it, argv, 2, "to cpu|gpu|auto tensor");
    var where = try it.str(argv[1]);
    const t = try anyOf(it, argv[2]);
    if (eql(where, "auto")) {
        where = try autoDevice(it);
    } else if (!eql(where, "cpu") and !eql(where, "gpu")) {
        return fail(it, "tensor to: unknown device \"{s}\": must be cpu, gpu, or auto", .{where});
    }
    if (eql(where, "cpu")) {
        if (t.dev == null) return argv[2];
        if (comptime !gpu.enabled) unreachable;
        try charge(it, t.count, W.copy);
        return ret(try gpu.download(it, t));
    }
    if (it.capabilities & gpu_bit == 0) return fail(it, "tensor to: the capability gpu is off", .{});
    if (comptime !gpu.enabled) return fail(it, "tensor to: no GPU: this build has no GPU backend: build with -Dgpu=true", .{});
    if (t.dev != null) return argv[2];
    if (!try gpu.available(it)) {
        const st = try gpu.stateOf(it);
        if (st.dev == null) return fail(it, "tensor to: no GPU: {s}", .{st.none});
        return fail(it, "tensor to: the GPU context was lost", .{});
    }
    try charge(it, t.count, W.copy);
    return ret(try gpu.upload(it, t));
}

/// tensor device ?TENSOR?: the device of TENSOR, or the device of `to
/// auto`.
fn cmdDevice(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len == 1) return .{ .str = try autoDevice(it) };
    try arity(it, argv, 1, "device ?tensor?");
    const t = try anyOf(it, argv[1]);
    return .{ .str = if (t.dev != null) "gpu" else "cpu" };
}

fn mixed(it: *Interp, comptime who: []const u8) Error {
    return fail(it, "tensor " ++ who ++ ": the tensors are on cpu and gpu", .{});
}

/// The tensor on the GPU of an operand: a tensor on the GPU, or a plain
/// number as a scalar of the dtype `dt` on the GPU.
fn devOperand(it: *Interp, v: Value, dt: ?DType, comptime who: []const u8) Error!*Tensor {
    if (isNumber(v)) return gpu.upload(it, try scalarOf(it, dt.?, v));
    const t = try anyOf(it, v);
    if (t.dev == null) return mixed(it, who);
    return t;
}

fn devCount(it: *Interp, n: usize) Error!void {
    if (n > std.math.maxInt(u32)) return fail(it, "tensor: a tensor on the GPU has at most 4294967295 elements", .{});
}

fn devBin(it: *Interp, op: k.BinOp, x: Value, y: Value, comptime who: []const u8) Error!Value {
    if (comptime !gpu.enabled) unreachable;
    const pop: ptx.BinOp = switch (op) {
        .add => .add,
        .sub => .sub,
        .mul => .mul,
        .div => .div,
        .max => .max,
        .min => .min,
        .gt => .gt,
        .lt => .lt,
        .ge => .ge,
        .le => .le,
        .eq => .eq,
        .pow, .first => return fail(it, "tensor " ++ who ++ ": no GPU kernel", .{}),
    };
    if (isNumber(x) and isNumber(y)) return fail(it, "tensor " ++ who ++ ": one operand must be a tensor", .{});
    const first = if (isNumber(x)) y else x;
    const dt0 = (try anyOf(it, first)).dtype;
    const a = try devOperand(it, x, dt0, who);
    const b = try devOperand(it, y, dt0, who);
    if (a.dtype != b.dtype) return fail(it, "tensor " ++ who ++ ": the dtypes {s} and {s} differ", .{ a.dtype.name(), b.dtype.name() });
    var pa: Dims = .{};
    var pb: Dims = .{};
    var po: Dims = .{};
    const same = std.mem.eql(u32, a.dims(), b.dims());
    if (!same and !broadcast(a.dims(), b.dims(), &pa, &pb, &po)) {
        return fail(it, "tensor: the shapes {{{s}}} and {{{s}}} do not broadcast", .{ try dimsText(it, a.dims()), try dimsText(it, b.dims()) });
    }
    const dims = if (same) a.dims() else po.slice();
    const n = tv.countOf(dims) orelse return fail(it, "tensor: the shape {{{s}}} is too large", .{try dimsText(it, dims)});
    try devCount(it, n);
    try charge(it, n, binWork(op));
    const o = try gpu.newDev(it, a.dtype, dims);
    if (n == 0) return ret(o);
    var bp: ptx.BroadcastParams = .{};
    var rank: u32 = 0;
    if (!same) {
        rank = @intCast(po.n);
        var sa: u32 = 1;
        var sb: u32 = 1;
        var i = po.n;
        while (i > 0) {
            i -= 1;
            bp.dims[i] = po.d[i];
            bp.as[i] = if (pa.d[i] == 1) 0 else sa;
            bp.bs[i] = if (pb.d[i] == 1) 0 else sb;
            sa *%= pa.d[i];
            sb *%= pb.d[i];
        }
    }
    try gpu.binop(it, pop, a, b, o, rank, &bp);
    return ret(o);
}

fn devUn(it: *Interp, op: k.UnOp, t: *Tensor, comptime who: []const u8) Error!Value {
    if (comptime !gpu.enabled) unreachable;
    const pop: ptx.UnOp = switch (op) {
        .neg => .neg,
        .abs => .abs,
        .relu => .relu,
        .step => .step,
        .square => .square,
        .sign => .sign,
        .sqrt => .sqrt,
        .recip => .recip,
        .exp => return devMath(it, "exp", t),
        .log => return devMath(it, "log", t),
        .tanh => return devMath(it, "tanh", t),
        .sigmoid => return devMath(it, "sigmoid", t),
        else => return fail(it, "tensor " ++ who ++ ": no GPU kernel", .{}),
    };
    try devCount(it, t.count);
    try charge(it, t.count, unWork(op));
    const o = try gpu.newDev(it, t.dtype, t.dims());
    if (t.count > 0) try gpu.unop(it, pop, t, o);
    return ret(o);
}

/// matmul (nn), linear (nt), and tmatmul (tn) on the GPU, with the
/// checks and the charge of the CPU commands.
fn devGemm(it: *Interp, comptime l: ptx.Layout, x: Value, y: Value, comptime who: []const u8) Error!Value {
    if (comptime !gpu.enabled) unreachable;
    const a = try anyOf(it, x);
    const b = try anyOf(it, y);
    if (a.dev == null or b.dev == null) return mixed(it, who);
    if (a.dtype != b.dtype) return fail(it, "tensor " ++ who ++ ": the dtypes {s} and {s} differ", .{ a.dtype.name(), b.dtype.name() });
    const ok = a.rank == 2 and b.rank == 2 and switch (l) {
        .nn => a.shape[1] == b.shape[0],
        .nt => a.shape[1] == b.shape[1],
        .tn => a.shape[0] == b.shape[0],
    };
    if (!ok) return fail(it, "tensor " ++ who ++ ": the shapes {{{s}}} and {{{s}}} do not match", .{ try dimsText(it, a.dims()), try dimsText(it, b.dims()) });
    // C (m by n) = A (m by kk) B (kk by n), with the strides of the
    // layout.
    var ga: ptx.GemmArgs = switch (l) {
        .nn => .{ .a = 0, .b = 0, .c = 0, .m = a.shape[0], .n = b.shape[1], .k = a.shape[1], .sai = a.shape[1], .sak = 1, .sbk = b.shape[1], .sbj = 1 },
        .nt => .{ .a = 0, .b = 0, .c = 0, .m = a.shape[0], .n = b.shape[0], .k = a.shape[1], .sai = a.shape[1], .sak = 1, .sbk = 1, .sbj = b.shape[1] },
        .tn => .{ .a = 0, .b = 0, .c = 0, .m = a.shape[1], .n = b.shape[1], .k = a.shape[0], .sai = 1, .sak = a.shape[1], .sbk = b.shape[1], .sbj = 1 },
    };
    if (ga.m / 128 >= 65535) return fail(it, "tensor " ++ who ++ ": the GPU kernel has at most 8388480 output rows", .{});
    const n = @as(usize, ga.m) * ga.n;
    try devCount(it, n);
    try charge(it, @as(usize, ga.m) *| ga.k *| ga.n, W.madd);
    try charge(it, n, W.copy);
    const o = try gpu.newDev(it, a.dtype, &.{ ga.m, ga.n });
    if (n > 0) try gpu.gemm(it, l, a, b, o, &ga);
    return ret(o);
}

// ---- The training commands on the GPU (docs/dev/tensor-gpu.md, step 3) ----

const ptr_ = @import("ptx_train.zig");

fn kname(buf: []u8, comptime fmt: []const u8, args: anytype) [:0]const u8 {
    return std.fmt.bufPrintSentinel(buf, fmt, args, 0) catch unreachable;
}

/// A tensor on the GPU of an argument, or an error for a tensor on the
/// CPU.
fn devArg(it: *Interp, v: Value, comptime who: []const u8) Error!*Tensor {
    if (comptime !gpu.enabled) unreachable;
    const t = try anyOf(it, v);
    if (t.dev == null) return mixed(it, who);
    return t;
}

/// An index list on the GPU: an i32 tensor of the elements of `idx`.
fn devIdx(it: *Interp, idx: []const i32) Error!*Tensor {
    if (comptime !gpu.enabled) unreachable;
    return gpu.upload(it, try fromI32(it, idx));
}

/// Runs `red_KIND_DT` (`ptx_train.reduce`) from `a` (at the byte offset
/// `off`) to the `n` outputs of `o`.
fn devRedRun(it: *Interp, kind: ptr_.Red, a: *const Tensor, o: *const Tensor, rp: *ptr_.RedParams, nk: u32, nr: u32, count: u32) Error!void {
    if (comptime !gpu.enabled) unreachable;
    var nb: [48]u8 = undefined;
    var pa = gpu.ptrOf(a);
    var po = gpu.ptrOf(o);
    var n: u32 = @intCast(o.count);
    var vk = nk;
    var vr = nr;
    var vc = count;
    var params = [_]?*anyopaque{ &pa, &po, &n, &vk, &vr, &vc, rp };
    try gpu.run(it, kname(&nb, "red_{s}_{s}", .{ @tagName(kind), @tagName(a.dtype) }), try gpu.gridOf(it, o.count), 256, &params);
}

/// sum, mean, max, and min on the GPU, with the checks and the charge of
/// `Red`.
fn devRed(it: *Interp, op: k.RedOp, argv: []const Value, comptime who: []const u8) Error!Value {
    if (comptime !gpu.enabled) unreachable;
    const t = try anyOf(it, argv[1]);
    const kind: ptr_.Red = switch (op) {
        .sum => .sum,
        .mean => .mean,
        .max => .max,
        .min => .min,
        else => return noKernel(it),
    };
    var axis: ?i64 = null;
    var keep = false;
    var i: usize = 2;
    while (i < argv.len) : (i += 1) {
        const o = try it.str(argv[i]);
        if (eql(o, "-axis") and i + 1 < argv.len) {
            i += 1;
            axis = try it.int(argv[i]);
        } else if (eql(o, "-keepdims")) {
            keep = true;
        } else if (op == .sum and eql(o, "-fast")) {
            if (axis != null) return fail(it, "tensor sum: -fast needs the sum of all elements", .{});
        } else return fail(it, "tensor " ++ who ++ ": unknown option \"{s}\"", .{o});
    }
    const rank: i64 = t.rank;
    var outer: usize = 1;
    var n: usize = t.count;
    var inner: usize = 1;
    var od: Dims = .{};
    if (axis) |ax0| {
        var ax = ax0;
        if (ax < 0) ax += rank;
        if (ax < 0 or ax >= rank) return fail(it, "tensor " ++ who ++ ": axis is outside the rank {d}", .{rank});
        const a: usize = @intCast(ax);
        outer = tv.countOf(t.shape[0..a]) orelse return fail(it, "tensor: the shape is too large", .{});
        n = t.shape[a];
        inner = tv.countOf(t.shape[a + 1 .. t.rank]) orelse return fail(it, "tensor: the shape is too large", .{});
        for (t.dims(), 0..) |d, j| {
            if (j != a) {
                od.d[od.n] = d;
                od.n += 1;
            } else if (keep) {
                od.d[od.n] = 1;
                od.n += 1;
            }
        }
    } else if (keep) {
        od.n = t.rank;
        for (od.d[0..od.n]) |*d| d.* = 1;
    }
    if (n == 0 and (op == .max or op == .min)) return fail(it, "tensor " ++ who ++ ": the axis is empty", .{});
    try devCount(it, t.count);
    const o = try gpu.newDev(it, t.dtype, od.slice());
    try charge(it, t.count +| o.count, W.cheap);
    if (o.count == 0) return ret(o);
    if (t.dtype != .i32 and (kind == .sum or kind == .mean) and inner == 1 and n >= 1024) {
        // A block of 256 threads for each output, with a tree of f64 sums.
        var nb: [48]u8 = undefined;
        var pa = gpu.ptrOf(t);
        var po = gpu.ptrOf(o);
        var cols: u32 = @intCast(n);
        var params = [_]?*anyopaque{ &pa, &po, &cols };
        try gpu.run(it, kname(&nb, "row{s}_{s}", .{ @tagName(kind), @tagName(t.dtype) }), @intCast(outer), 256, &params);
        return ret(o);
    }
    var rp: ptr_.RedParams = .{};
    rp.kd[0] = @intCast(outer);
    rp.ks[0] = @intCast(n * inner);
    rp.kd[1] = @intCast(inner);
    rp.ks[1] = 1;
    rp.rd[0] = @intCast(n);
    rp.rs[0] = @intCast(inner);
    try devRedRun(it, kind, t, o, &rp, 2, 1, @intCast(n));
    return ret(o);
}

/// sumto on the GPU: the kept axes and the reduced axes of the shape.
fn devSumto(it: *Interp, argv: []const Value) Error!Value {
    if (comptime !gpu.enabled) unreachable;
    const t = try anyOf(it, argv[1]);
    const want = try shapeOf(it, argv[2]);
    if (std.mem.eql(u32, t.dims(), want.slice())) return ret(t);
    const rank = t.rank;
    if (want.n > rank) return fail(it, "tensor sumto: {{{s}}} does not reduce to {{{s}}}", .{ try dimsText(it, t.dims()), try dimsText(it, want.slice()) });
    var rp: ptr_.RedParams = .{};
    var nk: u32 = 0;
    var nr: u32 = 0;
    var count: usize = 1;
    var stride: usize = 1;
    var strides: [8]usize = undefined;
    var j = rank;
    while (j > 0) {
        j -= 1;
        strides[j] = stride;
        stride *= t.shape[j];
    }
    // The reduced axes before each kept axis: the sum of the rows of a
    // matrix, as the gradient of a bias is (colsum).
    var prefix = true;
    var kept_seen = false;
    for (0..rank) |a| {
        const y: u32 = if (a + want.n >= rank) want.d[a + want.n - rank] else 1;
        const x = t.shape[a];
        if (y != 1 and y != x) return fail(it, "tensor sumto: {{{s}}} does not reduce to {{{s}}}", .{ try dimsText(it, t.dims()), try dimsText(it, want.slice()) });
        if (x != 1) {
            if (y == 1 and kept_seen) prefix = false;
            if (y != 1) kept_seen = true;
        }
        if (y == 1 and x != 1) {
            rp.rd[nr] = x;
            rp.rs[nr] = @intCast(strides[a]);
            nr += 1;
            count *= x;
        } else {
            rp.kd[nk] = x;
            rp.ks[nk] = @intCast(strides[a]);
            nk += 1;
        }
    }
    try devCount(it, t.count);
    const o = try gpu.newDev(it, t.dtype, want.slice());
    try charge(it, t.count, W.cheap);
    if (o.count == 0) return ret(o);
    if (t.count == 0) {
        try gpu.zero(it, o);
        return ret(o);
    }
    if (prefix and t.dtype != .i32 and !gpu.is_metal) {
        var nb: [32]u8 = undefined;
        var pa = gpu.ptrOf(t);
        var po = gpu.ptrOf(o);
        var rows: u32 = @intCast(count);
        var cols: u32 = @intCast(o.count);
        var params = [_]?*anyopaque{ &pa, &po, &rows, &cols };
        try gpu.run(it, kname(&nb, "colsum_{s}", .{@tagName(t.dtype)}), @intCast((o.count + 7) / 8), 256, &params);
        return ret(o);
    }
    try devRedRun(it, .sumt, t, o, &rp, nk, nr, @intCast(count));
    return ret(o);
}

/// expand on the GPU: a copy with the stride 0 on each broadcast axis.
fn devExpand(it: *Interp, argv: []const Value) Error!Value {
    if (comptime !gpu.enabled) unreachable;
    const t = try anyOf(it, argv[1]);
    const want = try shapeOf(it, argv[2]);
    if (std.mem.eql(u32, t.dims(), want.slice())) return ret(t);
    var pa: Dims = .{};
    var pb: Dims = .{};
    var po: Dims = .{};
    if (!broadcast(t.dims(), want.slice(), &pa, &pb, &po) or !std.mem.eql(u32, po.slice(), want.slice())) {
        return fail(it, "tensor expand: {{{s}}} does not broadcast to {{{s}}}", .{ try dimsText(it, t.dims()), try dimsText(it, want.slice()) });
    }
    const n = tv.countOf(want.slice()) orelse return fail(it, "tensor: the shape {{{s}}} is too large", .{try dimsText(it, want.slice())});
    try devCount(it, n);
    const o = try gpu.newDev(it, t.dtype, want.slice());
    try charge(it, o.count, W.copy);
    if (o.count == 0) return ret(o);
    var rp: ptr_.RedParams = .{};
    var s: u32 = 1;
    var j = po.n;
    while (j > 0) {
        j -= 1;
        rp.kd[j] = po.d[j];
        rp.ks[j] = if (pa.d[j] == 1) 0 else s;
        s *%= pa.d[j];
    }
    try devRedRun(it, .copy, t, o, &rp, @intCast(po.n), 0, 1);
    return ret(o);
}

fn devTranspose(it: *Interp, t: *Tensor) Error!Value {
    if (comptime !gpu.enabled) unreachable;
    if (t.rank != 2) return fail(it, "tensor transpose: the tensor has rank {d}, and the command needs rank 2", .{t.rank});
    const o = try gpu.newDev(it, t.dtype, &.{ t.shape[1], t.shape[0] });
    try charge(it, t.count, W.copy);
    if (t.count == 0) return ret(o);
    var rp: ptr_.RedParams = .{};
    rp.kd[0] = t.shape[1];
    rp.ks[0] = 1;
    rp.kd[1] = t.shape[0];
    rp.ks[1] = t.shape[1];
    try devRedRun(it, .copy, t, o, &rp, 2, 0, 1);
    return ret(o);
}

fn devRows(it: *Interp, t: *Tensor, argv: []const Value) Error!Value {
    if (comptime !gpu.enabled) unreachable;
    if (t.rank == 0) return fail(it, "tensor rows: the tensor has rank 0", .{});
    const first = try it.int(argv[2]);
    const last = try it.int(argv[3]);
    const n = t.shape[0];
    if (first < 0 or last >= n or last < first) return fail(it, "tensor rows: {d}..{d} is outside 0..{d}", .{ first, last, @as(i64, n) - 1 });
    var dims: Dims = .{ .n = t.rank };
    @memcpy(dims.d[0..t.rank], t.dims());
    dims.d[0] = @intCast(last - first + 1);
    const o = try gpu.newDev(it, t.dtype, dims.slice());
    const rb = (t.count / n) * t.dtype.size();
    try charge(it, o.count, W.copy);
    try gpu.copy(it, gpu.ptrOf(o), gpu.ptrOf(t) + @as(usize, @intCast(first)) * rb, o.count * t.dtype.size());
    return ret(o);
}

fn devConcat(it: *Interp, argv: []const Value) Error!Value {
    if (comptime !gpu.enabled) unreachable;
    const ts = try it.alloc().alloc(*Tensor, argv.len - 1);
    for (argv[1..], ts) |v, *o| o.* = try devArg(it, v, "concat");
    const first = ts[0];
    if (first.rank == 0) return fail(it, "tensor concat: a tensor has rank 0", .{});
    var rows: u64 = 0;
    for (ts) |t| {
        if (t.dtype != first.dtype or t.rank != first.rank or !std.mem.eql(u32, t.shape[1..t.rank], first.shape[1..first.rank])) {
            return fail(it, "tensor concat: the tensors differ in dtype or row shape", .{});
        }
        rows += t.shape[0];
    }
    var dims: Dims = .{ .n = first.rank };
    @memcpy(dims.d[0..first.rank], first.dims());
    dims.d[0] = std.math.cast(u32, rows) orelse return fail(it, "tensor concat: the result is too large", .{});
    const total = tv.countOf(dims.slice()) orelse return fail(it, "tensor: the shape {{{s}}} is too large", .{try dimsText(it, dims.slice())});
    try devCount(it, total);
    try charge(it, total, W.copy);
    const o = try gpu.newDev(it, first.dtype, dims.slice());
    var at: usize = 0;
    for (ts) |t| {
        const nb = t.count * t.dtype.size();
        try gpu.copy(it, gpu.ptrOf(o) + at, gpu.ptrOf(t), nb);
        at += nb;
    }
    return ret(o);
}

fn devGather(it: *Interp, t: *Tensor, iv: Value) Error!Value {
    if (comptime !gpu.enabled) unreachable;
    if (t.rank == 0) return fail(it, "tensor gather: the tensor has rank 0", .{});
    const idx = try indices(it, iv, "gather");
    const n = t.shape[0];
    for (idx) |r| {
        if (r < 0 or r >= n) return fail(it, "tensor gather: row {d} is outside 0..{d}", .{ r, @as(i64, n) - 1 });
    }
    var dims: Dims = .{ .n = t.rank };
    @memcpy(dims.d[0..t.rank], t.dims());
    dims.d[0] = std.math.cast(u32, idx.len) orelse return fail(it, "tensor gather: the index is too long", .{});
    const total = tv.countOf(dims.slice()) orelse return fail(it, "tensor: the shape {{{s}}} is too large", .{try dimsText(it, dims.slice())});
    try devCount(it, total);
    const o = try gpu.newDev(it, t.dtype, dims.slice());
    try charge(it, o.count, W.copy);
    if (o.count == 0) return ret(o);
    const di = try devIdx(it, idx);
    var nb: [48]u8 = undefined;
    var pa = gpu.ptrOf(t);
    var pi = gpu.ptrOf(di);
    var po = gpu.ptrOf(o);
    var cnt: u32 = @intCast(o.count);
    var cols: u32 = @intCast(t.count / n);
    var params = [_]?*anyopaque{ &pa, &pi, &po, &cnt, &cols };
    try gpu.run(it, kname(&nb, "gather_{s}", .{@tagName(t.dtype)}), try gpu.gridOf(it, o.count), 256, &params);
    return ret(o);
}

fn devPick(it: *Interp, comptime un: bool, argv: []const Value) Error!Value {
    if (comptime !gpu.enabled) unreachable;
    const who = if (un) "unpick" else "pick";
    const t = try anyOf(it, argv[1]);
    var r: u32 = undefined;
    var c: u32 = undefined;
    var o: *Tensor = undefined;
    if (un) {
        const shape = try shapeOf(it, argv[3]);
        if (shape.n != 2 or t.count != shape.d[0]) return fail(it, "tensor unpick: the shapes do not match", .{});
        r = shape.d[0];
        c = shape.d[1];
        const total = tv.countOf(shape.slice()) orelse return fail(it, "tensor: the shape {{{s}}} is too large", .{try dimsText(it, shape.slice())});
        try devCount(it, total);
    } else {
        if (t.rank != 2) return fail(it, "tensor pick: the command needs a matrix and one i32 index for each row", .{});
        r = t.shape[0];
        c = t.shape[1];
    }
    const idx = try rowIndex(it, argv[2], r, c, who);
    if (un) {
        o = try gpu.newDev(it, t.dtype, &.{ r, c });
        try charge(it, o.count, W.copy);
        try gpu.zero(it, o);
    } else {
        o = try gpu.newDev(it, t.dtype, &.{r});
        try charge(it, r, W.copy);
    }
    if (r == 0) return ret(o);
    const di = try devIdx(it, idx);
    var nb: [48]u8 = undefined;
    var pa = gpu.ptrOf(t);
    var pi = gpu.ptrOf(di);
    var po = gpu.ptrOf(o);
    var cnt: u32 = r;
    var cols: u32 = c;
    var params = [_]?*anyopaque{ &pa, &pi, &po, &cnt, &cols };
    try gpu.run(it, kname(&nb, "{s}_{s}", .{ who, @tagName(t.dtype) }), try gpu.gridOf(it, r), 256, &params);
    return ret(o);
}

/// In a capture of `gpu graph`, an index of the GPU (i32, rank 1) that
/// the host can not read: the kernel skips an element out of range.
fn capturedIndex(it: *Interp, v: Value) ?*Tensor {
    if (!gpu.capturing(it) or v != .tensor) return null;
    const t = v.tensor;
    if (t.dev == null or t.dtype != .i32 or t.rank != 1) return null;
    return t;
}

fn devOnehot(it: *Interp, argv: []const Value) Error!Value {
    if (comptime !gpu.enabled) unreachable;
    const classes = try it.int(argv[2]);
    const cl = std.math.cast(u32, classes) orelse return fail(it, "tensor onehot: the count of classes {d} is out of range", .{classes});
    const dt: DType = if (argv.len == 4) try dtypeOf(it, argv[3]) else .f32;
    if (capturedIndex(it, argv[1])) |ix| {
        const rows: u32 = @intCast(ix.count);
        try devCount(it, @as(usize, rows) *| cl);
        const o = try gpu.newDev(it, dt, &.{ rows, cl });
        try charge(it, o.count, W.copy);
        try gpu.zero(it, o);
        if (rows == 0 or cl == 0) return ret(o);
        var nb: [48]u8 = undefined;
        var pi = gpu.ptrOf(ix);
        var po = gpu.ptrOf(o);
        var cnt: u32 = rows;
        var cols: u32 = cl;
        var params = [_]?*anyopaque{ &pi, &po, &cnt, &cols };
        try gpu.run(it, kname(&nb, "onehot_{s}", .{@tagName(dt)}), try gpu.gridOf(it, rows), 256, &params);
        return ret(o);
    }
    const idx = try indices(it, argv[1], "onehot");
    for (idx) |x| {
        if (x < 0 or x >= cl) return fail(it, "tensor onehot: index out of range", .{});
    }
    const rows = std.math.cast(u32, idx.len) orelse return fail(it, "tensor onehot: the index is too long", .{});
    try devCount(it, @as(usize, rows) *| cl);
    const o = try gpu.newDev(it, dt, &.{ rows, cl });
    try charge(it, o.count, W.copy);
    try gpu.zero(it, o);
    if (rows == 0 or cl == 0) return ret(o);
    const di = try devIdx(it, idx);
    var nb: [48]u8 = undefined;
    var pi = gpu.ptrOf(di);
    var po = gpu.ptrOf(o);
    var cnt: u32 = rows;
    var cols: u32 = cl;
    var params = [_]?*anyopaque{ &pi, &po, &cnt, &cols };
    try gpu.run(it, kname(&nb, "onehot_{s}", .{@tagName(dt)}), try gpu.gridOf(it, rows), 256, &params);
    return ret(o);
}

/// ungather on the GPU: the host sorts the index by row (a stable
/// counting sort), so each output adds its rows in the order of INDEX.
fn devUngather(it: *Interp, g: *Tensor, argv: []const Value) Error!Value {
    if (comptime !gpu.enabled) unreachable;
    const idx = try indices(it, argv[2], "ungather");
    const n = try it.int(argv[3]);
    if (g.rank == 0 or g.shape[0] != idx.len) return fail(it, "tensor ungather: the index has {d} rows, and the tensor {d}", .{ idx.len, if (g.rank == 0) 0 else g.shape[0] });
    if (n < 0 or n > std.math.maxInt(u32)) return fail(it, "tensor ungather: the count {d} is out of range", .{n});
    for (idx) |r| {
        if (r < 0 or r >= n) return fail(it, "tensor ungather: row {d} is outside 0..{d}", .{ r, n - 1 });
    }
    var dims: Dims = .{ .n = g.rank };
    @memcpy(dims.d[0..g.rank], g.dims());
    dims.d[0] = @intCast(n);
    const total = tv.countOf(dims.slice()) orelse return fail(it, "tensor: the shape {{{s}}} is too large", .{try dimsText(it, dims.slice())});
    try devCount(it, total);
    const o = try gpu.newDev(it, g.dtype, dims.slice());
    try charge(it, o.count, W.copy);
    try charge(it, g.count, W.cheap);
    if (o.count == 0) return ret(o);
    const nr: usize = @intCast(n);
    const start = try it.alloc().alloc(i32, nr + 1);
    @memset(start, 0);
    for (idx) |r| start[@as(usize, @intCast(r)) + 1] += 1;
    for (1..nr + 1) |r| start[r] += start[r - 1];
    const fill = try it.alloc().alloc(i32, nr);
    @memcpy(fill, start[0..nr]);
    const order = try it.alloc().alloc(i32, @max(1, idx.len));
    for (idx, 0..) |r, i| {
        const at: usize = @intCast(r);
        order[@intCast(fill[at])] = @intCast(i);
        fill[at] += 1;
    }
    const ds = try devIdx(it, start);
    const dl = try devIdx(it, order);
    var nb: [48]u8 = undefined;
    var pg = gpu.ptrOf(g);
    var ps = gpu.ptrOf(ds);
    var pl = gpu.ptrOf(dl);
    var po = gpu.ptrOf(o);
    var cnt: u32 = @intCast(o.count);
    var cols: u32 = @intCast(o.count / nr);
    var params = [_]?*anyopaque{ &pg, &ps, &pl, &po, &cnt, &cols };
    try gpu.run(it, kname(&nb, "ungather_{s}", .{@tagName(g.dtype)}), try gpu.gridOf(it, o.count), 256, &params);
    return ret(o);
}

fn devSoft(it: *Interp, comptime plain: bool, t: *Tensor, comptime who: []const u8) Error!Value {
    if (comptime !gpu.enabled) unreachable;
    if (t.rank < 2) return fail(it, "tensor " ++ who ++ ": the command needs rank 2 or more", .{});
    if (t.dtype == .i32) return fail(it, "tensor " ++ who ++ ": the operation needs a float dtype", .{});
    if (t.shape[t.rank - 1] == 0) return fail(it, "tensor " ++ who ++ ": the rows are empty", .{});
    try devCount(it, t.count);
    const o = try gpu.newDev(it, t.dtype, t.dims());
    try charge(it, t.count *| 2, W.math);
    if (t.count == 0) return ret(o);
    var nb: [48]u8 = undefined;
    var pa = gpu.ptrOf(t);
    var po = gpu.ptrOf(o);
    var cols: u32 = t.shape[t.rank - 1];
    var params = [_]?*anyopaque{ &pa, &po, &cols };
    try gpu.run(it, kname(&nb, "{s}_{s}", .{ if (plain) "softmax" else "logsoftmax", @tagName(t.dtype) }), @intCast(t.count / cols), 256, &params);
    return ret(o);
}

fn devLayernorm(it: *Interp, argv: []const Value) Error!Value {
    if (comptime !gpu.enabled) unreachable;
    const x = try devArg(it, argv[1], "layernorm");
    const w = try devArg(it, argv[2], "layernorm");
    const b = try devArg(it, argv[3], "layernorm");
    const eps = try number(it, argv[4]);
    if (x.dtype != w.dtype or x.dtype != b.dtype) return fail(it, "tensor layernorm: the tensors differ in dtype", .{});
    if (x.dtype == .i32) return fail(it, "tensor layernorm: the operation needs a float dtype", .{});
    if (x.rank == 0 or w.rank != 1 or w.shape[0] != x.shape[x.rank - 1] or w.shape[0] == 0 or !std.mem.eql(u32, w.dims(), b.dims())) {
        return fail(it, "tensor layernorm: the shapes {{{s}}}, {{{s}}}, and {{{s}}} do not match: W and B are each one row of X", .{ try dimsText(it, x.dims()), try dimsText(it, w.dims()), try dimsText(it, b.dims()) });
    }
    try devCount(it, x.count);
    const o = try gpu.newDev(it, x.dtype, x.dims());
    try charge(it, x.count, 7 * W.cheap);
    const rows = x.count / w.shape[0];
    if (rows == 0) return ret(o);
    var nb: [48]u8 = undefined;
    var pa = gpu.ptrOf(x);
    var pw = gpu.ptrOf(w);
    var pb = gpu.ptrOf(b);
    var po = gpu.ptrOf(o);
    var cols: u32 = w.shape[0];
    var e = eps;
    var params = [_]?*anyopaque{ &pa, &pw, &pb, &po, &cols, &e };
    try gpu.run(it, kname(&nb, "layernorm_{s}", .{@tagName(x.dtype)}), @intCast(rows), 256, &params);
    return ret(o);
}

/// exp, log, tanh, sigmoid, and gelu on the GPU: in f64, rounded once.
fn devMath(it: *Interp, comptime op: []const u8, t: *Tensor) Error!Value {
    if (comptime !gpu.enabled) unreachable;
    if (t.dtype == .i32) return fail(it, "tensor " ++ op ++ ": the operation needs a float dtype", .{});
    try devCount(it, t.count);
    try charge(it, t.count, W.math);
    const o = try gpu.newDev(it, t.dtype, t.dims());
    if (t.count == 0) return ret(o);
    var nb: [48]u8 = undefined;
    var pa = gpu.ptrOf(t);
    var po = gpu.ptrOf(o);
    var cnt: u32 = @intCast(t.count);
    var params = [_]?*anyopaque{ &pa, &po, &cnt };
    try gpu.run(it, kname(&nb, "un_{s}_{s}", .{ op, @tagName(t.dtype) }), try gpu.gridOf(it, t.count), 256, &params);
    return ret(o);
}

fn devAdam(it: *Interp, argv: []const Value, sc: *const AdamScalars) Error!Value {
    if (comptime !gpu.enabled) unreachable;
    const p = try devArg(it, argv[1], "adam");
    const g = try devArg(it, argv[2], "adam");
    const m = try devArg(it, argv[3], "adam");
    const v = try devArg(it, argv[4], "adam");
    const step = try it.int(argv[5]);
    if (step < 1) return fail(it, "tensor adam: the step {d} is below 1", .{step});
    var o = [_]f64{ 0.001, 0.9, 0.999, 1e-8, 0 };
    try optNumbers(it, argv, 6, &.{ "lr", "beta1", "beta2", "eps", "decay" }, &o, "adam");
    try sameAs(it, p, &.{ g, m, v }, "adam");
    try devCount(it, p.count);
    const t: f64 = @floatFromInt(step);
    var f = [7]f64{ o[0], o[1], o[2], o[3], o[4], 1.0 / (1.0 - std.math.pow(f64, o[1], t)), 1.0 / (1.0 - std.math.pow(f64, o[2], t)) };
    const po = try gpu.newDev(it, p.dtype, p.dims());
    const mo = try gpu.newDev(it, p.dtype, p.dims());
    const vo = try gpu.newDev(it, p.dtype, p.dims());
    try charge(it, p.count, 10 * W.cheap + W.div);
    if (p.count > 0 and (sc.step != null or sc.lr != null)) {
        // In a capture: the step and the lr come from the device.
        if (sc.step) |x| if (x.dtype != .i32) return fail(it, "tensor adam: the step tensor needs the dtype i32", .{});
        if (sc.lr) |x| if (x.dtype == .i32) return fail(it, "tensor adam: the lr tensor needs a float dtype", .{});
        const fb = try gpu.newDev(it, .f64, &.{7});
        var nb: [48]u8 = undefined;
        var pout = gpu.ptrOf(fb);
        var plr: u64 = if (sc.lr) |x| gpu.ptrOf(x) else 0;
        var lrdt: u32 = if (sc.lr) |x| (if (x.dtype == .f32) 1 else 2) else 0;
        var pst: u64 = if (sc.step) |x| gpu.ptrOf(x) else 0;
        var stc: u32 = @intCast(@min(step, std.math.maxInt(i32)));
        var fc = [5]f64{ o[0], o[1], o[2], o[3], o[4] };
        var fparams = [_]?*anyopaque{ &pout, &plr, &lrdt, &pst, &stc, &fc };
        try gpu.run(it, "adamf", 1, 1, &fparams);
        var a = [_]u64{ gpu.ptrOf(p), gpu.ptrOf(g), gpu.ptrOf(m), gpu.ptrOf(v), gpu.ptrOf(po), gpu.ptrOf(mo), gpu.ptrOf(vo) };
        var cnt: u32 = @intCast(p.count);
        var params = [_]?*anyopaque{ &a[0], &a[1], &a[2], &a[3], &a[4], &a[5], &a[6], &cnt, &pout };
        try gpu.run(it, kname(&nb, "adamd_{s}", .{@tagName(p.dtype)}), try gpu.gridOf(it, p.count), 256, &params);
    } else if (p.count > 0) {
        var nb: [48]u8 = undefined;
        var a = [_]u64{ gpu.ptrOf(p), gpu.ptrOf(g), gpu.ptrOf(m), gpu.ptrOf(v), gpu.ptrOf(po), gpu.ptrOf(mo), gpu.ptrOf(vo) };
        var cnt: u32 = @intCast(p.count);
        var params = [_]?*anyopaque{ &a[0], &a[1], &a[2], &a[3], &a[4], &a[5], &a[6], &cnt, &f };
        try gpu.run(it, kname(&nb, "adam_{s}", .{@tagName(p.dtype)}), try gpu.gridOf(it, p.count), 256, &params);
    }
    return list3(it, &.{ po, mo, vo });
}

fn devSgd(it: *Interp, argv: []const Value) Error!Value {
    if (comptime !gpu.enabled) unreachable;
    const p = try devArg(it, argv[1], "sgd");
    const g = try devArg(it, argv[2], "sgd");
    const m = try devArg(it, argv[3], "sgd");
    var f = [_]f64{ 0.01, 0, 0, 0 };
    try optNumbers(it, argv, 4, &.{ "lr", "momentum", "decay", "nesterov" }, &f, "sgd");
    try sameAs(it, p, &.{ g, m }, "sgd");
    try devCount(it, p.count);
    if (f[3] != 0) f[3] = 1;
    const po = try gpu.newDev(it, p.dtype, p.dims());
    const mo = try gpu.newDev(it, p.dtype, p.dims());
    try charge(it, p.count, 6 * W.cheap);
    if (p.count > 0) {
        var nb: [48]u8 = undefined;
        var a = [_]u64{ gpu.ptrOf(p), gpu.ptrOf(g), gpu.ptrOf(m), gpu.ptrOf(po), gpu.ptrOf(mo) };
        var cnt: u32 = @intCast(p.count);
        var params = [_]?*anyopaque{ &a[0], &a[1], &a[2], &a[3], &a[4], &cnt, &f };
        try gpu.run(it, kname(&nb, "sgd_{s}", .{@tagName(p.dtype)}), try gpu.gridOf(it, p.count), 256, &params);
    }
    return list3(it, &.{ po, mo });
}

/// The constants of `gelu`: x' = c1 (x + c2 x^3), and the factor c3 of
/// x^2 in the derivative.
const gelu_c1 = 0.7978845608028654;
const gelu_c2 = 0.044715;
const gelu_c3 = 0.134145;

fn geluOne(x: f64) f64 {
    return 0.5 * x * (1.0 + std.math.tanh(gelu_c1 * (x + gelu_c2 * x * x * x)));
}

fn geluGradOne(g: f64, x: f64) f64 {
    const th = std.math.tanh(gelu_c1 * (x + gelu_c2 * x * x * x));
    return g * (0.5 * (1.0 + th) + 0.5 * x * (1.0 - th * th) * gelu_c1 * (1.0 + gelu_c3 * x * x));
}

/// tensor gelu X: 0.5 x (1 + tanh(0.7978845608028654 (x + 0.044715
/// x^3))) for each element, in f64 and rounded once.
fn cmdGelu(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    try arity(it, argv, 1, "gelu tensor");
    if (onDev(argv[1])) return devMath(it, "gelu", argv[1].tensor);
    const t = try tensorOf(it, argv[1]);
    if (t.dtype == .i32) return fail(it, "tensor gelu: the operation needs a float dtype", .{});
    const o = try newT(it, t.dtype, t.dims());
    try charge(it, t.count, W.math);
    switch (t.dtype) {
        inline .f32, .f64 => |d| {
            const T = comptime d.Elem();
            for (P(T, t)[0..t.count], P(T, o)[0..t.count]) |x, *y| y.* = @floatCast(geluOne(x));
        },
        .i32 => unreachable,
    }
    o.plainNans();
    return ret(o);
}

/// tensor gelugrad G X: G times the derivative of `gelu` at X.
fn cmdGelugrad(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    try arity(it, argv, 2, "gelugrad g x");
    if (onDev(argv[1]) or onDev(argv[2])) {
        const g = try devArg(it, argv[1], "gelugrad");
        const x = try devArg(it, argv[2], "gelugrad");
        if (g.dtype != x.dtype or !std.mem.eql(u32, g.dims(), x.dims())) return fail(it, "tensor gelugrad: the tensors differ in dtype or shape", .{});
        if (x.dtype == .i32) return fail(it, "tensor gelugrad: the operation needs a float dtype", .{});
        try devCount(it, x.count);
        try charge(it, x.count, 2 * W.math);
        const o = try gpu.newDev(it, x.dtype, x.dims());
        if (x.count == 0) return ret(o);
        var nb: [48]u8 = undefined;
        var pg = gpu.ptrOf(g);
        var pa = gpu.ptrOf(x);
        var po = gpu.ptrOf(o);
        var cnt: u32 = @intCast(x.count);
        var params = [_]?*anyopaque{ &pg, &pa, &po, &cnt };
        try gpu.run(it, kname(&nb, "gelugrad_{s}", .{@tagName(x.dtype)}), try gpu.gridOf(it, x.count), 256, &params);
        return ret(o);
    }
    const g = try tensorOf(it, argv[1]);
    const x = try tensorOf(it, argv[2]);
    if (g.dtype != x.dtype or !std.mem.eql(u32, g.dims(), x.dims())) return fail(it, "tensor gelugrad: the tensors differ in dtype or shape", .{});
    if (x.dtype == .i32) return fail(it, "tensor gelugrad: the operation needs a float dtype", .{});
    const o = try newT(it, x.dtype, x.dims());
    try charge(it, x.count, 2 * W.math);
    switch (x.dtype) {
        inline .f32, .f64 => |d| {
            const T = comptime d.Elem();
            for (P(T, g)[0..x.count], P(T, x)[0..x.count], P(T, o)[0..x.count]) |gv, xv, *y| y.* = @floatCast(geluGradOne(gv, xv));
        },
        .i32 => unreachable,
    }
    o.plainNans();
    return ret(o);
}

// ---- Batches of matrices, and the windows on the GPU ----

/// True when an operand of matmul, linear, or tmatmul has rank 3.
fn anyRank3(it: *Interp, argv: []const Value) Error!bool {
    return (try anyOf(it, argv[1])).rank == 3 or (try anyOf(it, argv[2])).rank == 3;
}

/// A tensor with the shape `dims` and the elements of `t`, on its device.
fn reshapeAny(it: *Interp, t: *const Tensor, dims: []const u32) Error!*Tensor {
    if (comptime gpu.enabled) {
        if (t.dev != null) return gpu.view(it, t, dims);
    }
    return view(it, t, dims);
}

/// A copy of matrix i of the batch `t` (rank 3), on its device.
fn batchAt(it: *Interp, t: *const Tensor, i: usize) Error!*Tensor {
    const dims = [2]u32{ t.shape[1], t.shape[2] };
    const n = @as(usize, dims[0]) * dims[1];
    const nb = n * t.dtype.size();
    try charge(it, n, W.copy);
    if (comptime gpu.enabled) {
        if (t.dev != null) {
            const o = try gpu.newDev(it, t.dtype, &dims);
            try gpu.copy(it, gpu.ptrOf(o), gpu.ptrOf(t) + i * nb, nb);
            return o;
        }
    }
    const o = try newT(it, t.dtype, &dims);
    @memcpy(o.data[0..nb], t.data[i * nb ..][0..nb]);
    return o;
}

/// matmul, linear, and tmatmul with an operand of rank 3: a batch of
/// matrices along axis 0. Two batches need one batch size, and a matrix
/// goes with each matrix of the other batch. A batch times a matrix in
/// matmul and linear is one call on the rows of the batch, so it has the
/// bits of the call on each matrix. Else the command runs on each pair
/// of matrices, with the checks and the charge of each call.
fn batched(it: *Interp, comptime l: ptx.Layout, argv: []const Value, comptime who: []const u8, f: interp.NativeFn) Error!Value {
    const a = try anyOf(it, argv[1]);
    const b = try anyOf(it, argv[2]);
    if (a.rank < 2 or b.rank < 2 or a.rank > 3 or b.rank > 3 or (a.rank == 3 and b.rank == 3 and a.shape[0] != b.shape[0])) {
        return fail(it, "tensor " ++ who ++ ": the shapes {{{s}}} and {{{s}}} do not match", .{ try dimsText(it, a.dims()), try dimsText(it, b.dims()) });
    }
    if (l != .tn and a.rank == 3 and b.rank == 2) {
        const rows = std.math.mul(u32, a.shape[0], a.shape[1]) catch return fail(it, "tensor " ++ who ++ ": the batch is too large", .{});
        const a2 = try reshapeAny(it, a, &.{ rows, a.shape[2] });
        const r = (try f(it, &.{ argv[0], ret(a2), argv[2] }, null)).tensor;
        return ret(try reshapeAny(it, r, &.{ a.shape[0], a.shape[1], r.shape[1] }));
    }
    const nb: u32 = if (a.rank == 3) a.shape[0] else b.shape[0];
    const ar = a.shape[a.rank - 2];
    const ac = a.shape[a.rank - 1];
    const br = b.shape[b.rank - 2];
    const bc = b.shape[b.rank - 1];
    const ok = switch (l) {
        .nn => ac == br,
        .nt => ac == bc,
        .tn => ar == br,
    };
    if (!ok) return fail(it, "tensor " ++ who ++ ": the shapes {{{s}}} and {{{s}}} do not match", .{ try dimsText(it, a.dims()), try dimsText(it, b.dims()) });
    const dims = [3]u32{ nb, if (l == .tn) ac else ar, if (l == .nt) br else bc };
    const total = tv.countOf(&dims) orelse return fail(it, "tensor: the shape {{{s}}} is too large", .{try dimsText(it, &dims)});
    const dev = a.dev != null or b.dev != null;
    if (dev) try devCount(it, total);
    const o = if (comptime gpu.enabled) (if (dev) try gpu.newDev(it, a.dtype, &dims) else try newT(it, a.dtype, &dims)) else try newT(it, a.dtype, &dims);
    const per = @as(usize, dims[1]) * dims[2] * a.dtype.size();
    for (0..nb) |i| {
        const sa = if (a.rank == 3) try batchAt(it, a, i) else a;
        const sb = if (b.rank == 3) try batchAt(it, b, i) else b;
        const r = (try f(it, &.{ argv[0], ret(sa), ret(sb) }, null)).tensor;
        if (comptime gpu.enabled) {
            if (dev) {
                try gpu.copy(it, gpu.ptrOf(o) + i * per, gpu.ptrOf(r), per);
                continue;
            }
        }
        @memcpy(o.data[i * per ..][0..per], r.data[0..per]);
    }
    return ret(o);
}

/// window on the GPU: row r of the result is the rows r..r+W-1 of X, side
/// by side, so it is a copy with the strides {cols 1}.
fn devWindow(it: *Interp, x: *Tensor, wv: Value) Error!Value {
    if (comptime !gpu.enabled) unreachable;
    const w = try it.int(wv);
    if (x.rank != 2) return fail(it, "tensor window: the tensor needs rank 2", .{});
    if (w < 1 or w > x.shape[0]) return fail(it, "tensor window: the width {d} is outside 1..{d}", .{ w, x.shape[0] });
    const wu: u32 = @intCast(w);
    const cols = std.math.mul(u32, x.shape[1], wu) catch return fail(it, "tensor window: the result is too large", .{});
    const dims = [2]u32{ x.shape[0] - wu + 1, cols };
    const n = tv.countOf(&dims) orelse return fail(it, "tensor window: the result is too large", .{});
    try devCount(it, n);
    const o = try gpu.newDev(it, x.dtype, &dims);
    try charge(it, o.count, W.copy);
    if (o.count == 0) return ret(o);
    var rp: ptr_.RedParams = .{};
    rp.kd[0] = dims[0];
    rp.ks[0] = x.shape[1];
    rp.kd[1] = cols;
    rp.ks[1] = 1;
    try devRedRun(it, .copy, x, o, &rp, 2, 0, 1);
    return ret(o);
}

fn devUnwindow(it: *Interp, g: *Tensor, wv: Value) Error!Value {
    if (comptime !gpu.enabled) unreachable;
    const w = try it.int(wv);
    if (g.rank != 2) return fail(it, "tensor unwindow: the tensor needs rank 2", .{});
    if (w < 1 or g.shape[1] % @as(u32, @intCast(@min(w, std.math.maxInt(u32)))) != 0) return fail(it, "tensor unwindow: the width {d} does not divide the {d} columns", .{ w, g.shape[1] });
    const wu: u32 = @intCast(w);
    const cols: u32 = g.shape[1] / wu;
    const n = std.math.add(u32, g.shape[0], wu - 1) catch return fail(it, "tensor unwindow: the result is too large", .{});
    const dims = [2]u32{ n, cols };
    const total = tv.countOf(&dims) orelse return fail(it, "tensor unwindow: the result is too large", .{});
    try devCount(it, total);
    const o = try gpu.newDev(it, g.dtype, &dims);
    try charge(it, o.count, W.copy);
    try charge(it, g.count, W.cheap);
    if (o.count == 0) return ret(o);
    var nb: [48]u8 = undefined;
    var pg = gpu.ptrOf(g);
    var po = gpu.ptrOf(o);
    var cnt: u32 = @intCast(o.count);
    var c = cols;
    var ww = wu;
    var rows = g.shape[0];
    var params = [_]?*anyopaque{ &pg, &po, &cnt, &c, &ww, &rows };
    try gpu.run(it, kname(&nb, "unwindow_{s}", .{@tagName(g.dtype)}), try gpu.gridOf(it, o.count), 256, &params);
    return ret(o);
}

/// scatter on the GPU: a copy of T, then the rows. The host keeps the
/// last row of each index, as the last write wins on the CPU.
fn devScatter(it: *Interp, argv: []const Value) Error!Value {
    if (comptime !gpu.enabled) unreachable;
    const t = try devArg(it, argv[1], "scatter");
    const idx = try indices(it, argv[2], "scatter");
    const rs = try devArg(it, argv[3], "scatter");
    if (t.rank == 0) return fail(it, "tensor scatter: the tensor has rank 0", .{});
    if (rs.dtype != t.dtype) return fail(it, "tensor scatter: the dtypes {s} and {s} differ", .{ t.dtype.name(), rs.dtype.name() });
    if (rs.rank != t.rank or rs.shape[0] != idx.len or !std.mem.eql(u32, rs.dims()[1..], t.dims()[1..])) {
        return fail(it, "tensor scatter: the rows {{{s}}} do not match the tensor {{{s}}} and an index of {d}", .{ try dimsText(it, rs.dims()), try dimsText(it, t.dims()), idx.len });
    }
    const n = t.shape[0];
    for (idx) |r| {
        if (r < 0 or r >= n) return fail(it, "tensor scatter: row {d} is outside 0..{d}", .{ r, @as(i64, n) - 1 });
    }
    try devCount(it, t.count);
    const o = try gpu.newDev(it, t.dtype, t.dims());
    try charge(it, t.count +| rs.count, W.copy);
    try gpu.copy(it, gpu.ptrOf(o), gpu.ptrOf(t), t.count * t.dtype.size());
    if (idx.len == 0 or n == 0) return ret(o);
    const cols: u32 = @intCast(t.count / n);
    if (cols == 0) return ret(o);
    // The last source of each row: a mark for each row, from the end.
    const seen = try it.alloc().alloc(bool, n);
    @memset(seen, false);
    var dst: std.ArrayList(i32) = .empty;
    var src: std.ArrayList(i32) = .empty;
    var i = idx.len;
    while (i > 0) {
        i -= 1;
        const r: usize = @intCast(idx[i]);
        if (seen[r]) continue;
        seen[r] = true;
        try dst.append(it.alloc(), idx[i]);
        try src.append(it.alloc(), @intCast(i));
    }
    const dd = try devIdx(it, dst.items);
    const ds = try devIdx(it, src.items);
    var nb: [48]u8 = undefined;
    var pr = gpu.ptrOf(rs);
    var pd = gpu.ptrOf(dd);
    var ps = gpu.ptrOf(ds);
    var po = gpu.ptrOf(o);
    const work = dst.items.len * cols;
    try devCount(it, work);
    var cnt: u32 = @intCast(work);
    var c = cols;
    var params = [_]?*anyopaque{ &pr, &pd, &ps, &po, &cnt, &c };
    try gpu.run(it, kname(&nb, "scatter_{s}", .{@tagName(t.dtype)}), try gpu.gridOf(it, work), 256, &params);
    return ret(o);
}
