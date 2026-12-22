//! The functions of PDF (ISO 32000-2, 7.10), for the shadings and the
//! tints of Separation and DeviceN:
//!
//! - Type 0, sampled: a table of samples over a grid of the inputs, with
//!   multilinear interpolation between the points of the grid, to 8
//!   inputs.
//! - Type 2, exponential: C0 + x^N (C1 - C0).
//! - Type 3, stitching: one function of a list for each part of the
//!   domain, by `/Bounds`, with `/Encode`.
//! - Type 4, PostScript calculator: a program of numbers, operators,
//!   `if`, and `ifelse`, run on a stack of 100 values, with at most
//!   65 536 operators a call.
//!
//! Each input is first cut to `/Domain`, and each output to `/Range`. A
//! function that is not valid gives null at its load, and a call that
//! fails gives zeros. The depth of stitching is at most 8, and one load
//! makes at most 4,096 functions.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const obj = @import("obj.zig");
const Document = @import("doc.zig").Document;
const Object = obj.Object;
const Dict = obj.Dict;

pub const max_in = 8;
pub const max_out = 32;
const max_depth = 8;
const max_stack = 100;
const max_steps = 1 << 16;

pub const Func = struct {
    domain: []const f64,
    range: ?[]const f64,
    kind: union(enum) {
        sampled: struct {
            size: []const u32,
            bps: u8,
            encode: []const f64,
            decode: []const f64,
            data: []const u8,
        },
        exp: struct { c0: []const f64, c1: []const f64, n: f64 },
        stitch: struct { fns: []const *const Func, bounds: []const f64, encode: []const f64 },
        ps: []const Op,
    },
    /// The count of the outputs.
    outs: usize,
    /// The levels of stitching below this function.
    height: u8 = 0,

    pub fn ins(f: *const Func) usize {
        return f.domain.len / 2;
    }

    /// The outputs for the inputs; `out` has room for `max_out`.
    pub fn eval(f: *const Func, in0: []const f64, out: []f64) []f64 {
        var in: [max_in]f64 = @splat(0);
        const m = @min(f.ins(), max_in);
        for (0..m) |i| {
            const x = if (i < in0.len) in0[i] else 0;
            // A NaN, from numbers of a file near the end of the range
            // of f64, takes the low end of the domain.
            in[i] = if (std.math.isNan(x)) f.domain[2 * i] else clamp(x, f.domain[2 * i], f.domain[2 * i + 1]);
        }
        const o = out[0..@min(f.outs, out.len)];
        @memset(o, 0);
        f.run(in[0..m], o) catch @memset(o, 0);
        for (o) |*v| if (std.math.isNan(v.*)) {
            v.* = 0;
        };
        if (f.range) |r| for (o, 0..) |*v, j| {
            if (2 * j + 1 < r.len) v.* = clamp(v.*, r[2 * j], r[2 * j + 1]);
        };
        return o;
    }

    fn run(f: *const Func, in: []const f64, out: []f64) error{Bad}!void {
        switch (f.kind) {
            .exp => |e| {
                const x = in[0];
                const p = if (e.n == 1) x else std.math.pow(f64, x, e.n);
                for (out, 0..) |*v, j| {
                    const a = if (j < e.c0.len) e.c0[j] else 0;
                    const b = if (j < e.c1.len) e.c1[j] else 1;
                    v.* = a + p * (b - a);
                }
            },
            .stitch => |s| {
                const x = in[0];
                const k = s.fns.len;
                var i: usize = 0;
                while (i < s.bounds.len and x >= s.bounds[i]) i += 1;
                const lo = if (i == 0) f.domain[0] else s.bounds[i - 1];
                const hi = if (i == k - 1) f.domain[1] else s.bounds[i];
                const t = interp(x, lo, hi, s.encode[2 * i], s.encode[2 * i + 1]);
                var buf: [max_out]f64 = undefined;
                const r = s.fns[i].eval(&.{t}, &buf);
                for (out, 0..) |*v, j| v.* = if (j < r.len) r[j] else 0;
            },
            .sampled => |s| sampled(f, s, in, out),
            .ps => |prog| {
                var st: Stack = .{};
                for (in) |x| try st.push(.{ .v = x });
                var steps: u32 = 0;
                try exec(prog, &st, &steps);
                if (st.n < out.len) return error.Bad;
                const base = st.n - out.len;
                for (out, 0..) |*v, j| v.* = st.s[base + j].v;
            },
        }
    }
};

fn clamp(x: f64, lo: f64, hi: f64) f64 {
    if (!(x >= lo)) return lo;
    if (x > hi) return hi;
    return x;
}

fn interp(x: f64, x0: f64, x1: f64, y0: f64, y1: f64) f64 {
    if (x1 == x0) return y0;
    return y0 + (x - x0) * (y1 - y0) / (x1 - x0);
}

fn sampled(f: *const Func, s: anytype, in: []const f64, out: []f64) void {
    const m = in.len;
    var lo: [max_in]u32 = undefined;
    var w: [max_in]f64 = undefined;
    for (0..m) |i| {
        const sz = s.size[i];
        const e = clamp(interp(in[i], f.domain[2 * i], f.domain[2 * i + 1], s.encode[2 * i], s.encode[2 * i + 1]), 0, @floatFromInt(sz - 1));
        const fl = if (std.math.isNan(e)) 0 else @floor(e);
        lo[i] = @intFromFloat(fl);
        w[i] = if (std.math.isNan(e)) 0 else e - fl;
        if (lo[i] >= sz - 1) {
            lo[i] = sz - 1;
            w[i] = 0;
        }
    }
    const n = out.len;
    const maxv: f64 = @floatFromInt((@as(u64, 1) << @intCast(s.bps)) - 1);
    @memset(out, 0);
    var corner: usize = 0;
    while (corner < @as(usize, 1) << @intCast(m)) : (corner += 1) {
        var weight: f64 = 1;
        var idx: u64 = 0;
        var stride: u64 = 1;
        for (0..m) |i| {
            const hi = corner >> @intCast(i) & 1 == 1;
            if (hi and w[i] == 0) {
                weight = 0;
                break;
            }
            weight *= if (hi) w[i] else 1 - w[i];
            idx += (lo[i] + @intFromBool(hi)) * stride;
            stride *= s.size[i];
        }
        if (weight == 0) continue;
        for (0..n) |j| {
            const v: f64 = @floatFromInt(sample(s.data, (idx * n + j) * s.bps, s.bps));
            out[j] += weight * interp(v, 0, maxv, s.decode[2 * j], s.decode[2 * j + 1]);
        }
    }
}

fn sample(data: []const u8, bit: u64, bps: u8) u32 {
    var v: u32 = 0;
    var b = bit;
    var left: u8 = bps;
    while (left > 0) {
        const byte = b / 8;
        if (byte >= data.len) return 0;
        const off: u3 = @intCast(b % 8);
        const take: u8 = @min(left, 8 - @as(u8, off));
        const bits = (data[@intCast(byte)] >> @intCast(8 - @as(u8, off) - take)) & @as(u8, @intCast((@as(u16, 1) << @intCast(take)) - 1));
        v = v << @intCast(take) | bits;
        left -= take;
        b += take;
    }
    return v;
}

// ---- The PostScript calculator ----

const Val = struct { v: f64, b: bool = false };

const Stack = struct {
    s: [max_stack]Val = undefined,
    n: usize = 0,

    fn push(st: *Stack, x: Val) error{Bad}!void {
        if (st.n >= max_stack) return error.Bad;
        st.s[st.n] = x;
        st.n += 1;
    }

    fn pop(st: *Stack) error{Bad}!Val {
        if (st.n == 0) return error.Bad;
        st.n -= 1;
        return st.s[st.n];
    }

    fn num(st: *Stack) error{Bad}!f64 {
        return (try st.pop()).v;
    }
};

const Name = enum {
    abs,
    add,
    atan,
    ceiling,
    cos,
    cvi,
    cvr,
    div,
    exp,
    floor,
    idiv,
    ln,
    log,
    mod,
    mul,
    neg,
    round,
    sin,
    sqrt,
    sub,
    truncate,
    @"and",
    bitshift,
    eq,
    false,
    ge,
    gt,
    le,
    lt,
    ne,
    not,
    @"or",
    true,
    xor,
    copy,
    dup,
    exch,
    index,
    pop,
    roll,
};

pub const Op = union(enum) {
    num: f64,
    op: Name,
    @"if": []const Op,
    ifelse: struct { a: []const Op, b: []const Op },
};

fn parsePs(a: std.mem.Allocator, src: []const u8, i: *usize, depth: u8) error{ Bad, OutOfMemory }![]const Op {
    if (depth > 32) return error.Bad;
    var ops: std.ArrayList(Op) = .empty;
    var blocks: [2]?[]const Op = .{ null, null };
    while (i.* < src.len) {
        const c = src[i.*];
        if (std.ascii.isWhitespace(c)) {
            i.* += 1;
            continue;
        }
        if (c == '{') {
            i.* += 1;
            const b = try parsePs(a, src, i, depth + 1);
            if (blocks[0] == null) blocks[0] = b else if (blocks[1] == null) blocks[1] = b else return error.Bad;
            continue;
        }
        if (c == '}') {
            i.* += 1;
            return ops.items;
        }
        const st = i.*;
        while (i.* < src.len and !std.ascii.isWhitespace(src[i.*]) and src[i.*] != '{' and src[i.*] != '}') i.* += 1;
        const w = src[st..i.*];
        if (std.mem.eql(u8, w, "if")) {
            try ops.append(a, .{ .@"if" = blocks[0] orelse return error.Bad });
            blocks = .{ null, null };
        } else if (std.mem.eql(u8, w, "ifelse")) {
            try ops.append(a, .{ .ifelse = .{ .a = blocks[0] orelse return error.Bad, .b = blocks[1] orelse return error.Bad } });
            blocks = .{ null, null };
        } else if (std.meta.stringToEnum(Name, w)) |n| {
            try ops.append(a, .{ .op = n });
        } else {
            try ops.append(a, .{ .num = std.fmt.parseFloat(f64, w) catch return error.Bad });
        }
    }
    return ops.items;
}

fn int(x: f64) error{Bad}!i64 {
    if (!(@abs(x) < 1e15)) return error.Bad;
    return @intFromFloat(@trunc(x));
}

fn exec(prog: []const Op, st: *Stack, steps: *u32) error{Bad}!void {
    for (prog) |op| {
        steps.* += 1;
        if (steps.* > max_steps) return error.Bad;
        switch (op) {
            .num => |x| try st.push(.{ .v = x }),
            .@"if" => |b| if ((try st.pop()).v != 0) try exec(b, st, steps),
            .ifelse => |p| if ((try st.pop()).v != 0) try exec(p.a, st, steps) else try exec(p.b, st, steps),
            .op => |n| try one(n, st),
        }
    }
}

fn one(n: Name, st: *Stack) error{Bad}!void {
    const m = std.math;
    switch (n) {
        .abs, .ceiling, .cos, .cvi, .cvr, .floor, .ln, .log, .neg, .round, .sin, .sqrt, .truncate => {
            const x = try st.num();
            const deg = m.pi / 180.0;
            try st.push(.{ .v = switch (n) {
                .abs => @abs(x),
                .ceiling => @ceil(x),
                .cos => @cos(x * deg),
                .cvi, .truncate => @trunc(x),
                .cvr => x,
                .floor => @floor(x),
                .ln => if (x > 0) @log(x) else return error.Bad,
                .log => if (x > 0) @log10(x) else return error.Bad,
                .neg => -x,
                .round => @floor(x + 0.5),
                .sin => @sin(x * deg),
                .sqrt => if (x >= 0) @sqrt(x) else return error.Bad,
                else => unreachable,
            } });
        },
        .add, .sub, .mul, .div, .exp, .atan => {
            const y = try st.num();
            const x = try st.num();
            try st.push(.{ .v = switch (n) {
                .add => x + y,
                .sub => x - y,
                .mul => x * y,
                .div => if (y != 0) x / y else return error.Bad,
                .exp => m.pow(f64, x, y),
                .atan => blk: {
                    var t = m.atan2(x, y) / (m.pi / 180.0);
                    if (t < 0) t += 360;
                    break :blk t;
                },
                else => unreachable,
            } });
        },
        .idiv, .mod, .bitshift, .xor => {
            const y = try int(try st.num());
            const x = try int(try st.num());
            try st.push(.{ .v = @floatFromInt(switch (n) {
                .idiv => if (y != 0) @divTrunc(x, y) else return error.Bad,
                .mod => if (y != 0) @rem(x, y) else return error.Bad,
                .bitshift => if (y >= 0) (if (y < 63) x << @intCast(y) else 0) else (if (y > -63) x >> @intCast(-y) else 0),
                .xor => x ^ y,
                else => unreachable,
            }) });
        },
        .@"and", .@"or" => {
            const y = try st.pop();
            const x = try st.pop();
            if (x.b and y.b) {
                const r = if (n == .@"and") (x.v != 0 and y.v != 0) else (x.v != 0 or y.v != 0);
                try st.push(.{ .v = @floatFromInt(@intFromBool(r)), .b = true });
            } else {
                const xi = try int(x.v);
                const yi = try int(y.v);
                try st.push(.{ .v = @floatFromInt(if (n == .@"and") xi & yi else xi | yi) });
            }
        },
        .not => {
            const x = try st.pop();
            if (x.b) try st.push(.{ .v = if (x.v != 0) 0 else 1, .b = true }) else try st.push(.{ .v = @floatFromInt(~(try int(x.v))) });
        },
        .eq, .ne, .ge, .gt, .le, .lt => {
            const y = try st.num();
            const x = try st.num();
            const r = switch (n) {
                .eq => x == y,
                .ne => x != y,
                .ge => x >= y,
                .gt => x > y,
                .le => x <= y,
                .lt => x < y,
                else => unreachable,
            };
            try st.push(.{ .v = @floatFromInt(@intFromBool(r)), .b = true });
        },
        .true => try st.push(.{ .v = 1, .b = true }),
        .false => try st.push(.{ .v = 0, .b = true }),
        .dup => {
            const x = try st.pop();
            try st.push(x);
            try st.push(x);
        },
        .exch => {
            const y = try st.pop();
            const x = try st.pop();
            try st.push(y);
            try st.push(x);
        },
        .pop => _ = try st.pop(),
        .copy => {
            const k = try int(try st.num());
            if (k < 0 or k > st.n) return error.Bad;
            const base = st.n - @as(usize, @intCast(k));
            for (0..@intCast(k)) |i| try st.push(st.s[base + i]);
        },
        .index => {
            const k = try int(try st.num());
            if (k < 0 or k >= st.n) return error.Bad;
            try st.push(st.s[st.n - 1 - @as(usize, @intCast(k))]);
        },
        .roll => {
            const j = try int(try st.num());
            const k = try int(try st.num());
            if (k < 0 or k > st.n) return error.Bad;
            if (k == 0) return;
            const ku: usize = @intCast(k);
            const s = st.s[st.n - ku .. st.n];
            const r: usize = @intCast(@mod(j, k));
            std.mem.rotate(Val, s, ku - r);
        },
    }
}

// ---- Loading ----

/// The most numbers of one array of a function. `/Encode` of a type 3
/// function has the most: 2 for each of its 256 functions.
const max_numbers = 4096;

fn numbers(d: *Document, a: std.mem.Allocator, o: ?Object) ?[]const f64 {
    const v = d.resolve(o orelse return null);
    if (v != .array or v.array.len > max_numbers) return null;
    const out = a.alloc(f64, v.array.len) catch return null;
    for (v.array, out) |x, *y| y.* = d.resolve(x).number() orelse return null;
    return out;
}

/// The most functions of one load, over all levels of stitching.
const max_funcs = 4096;

/// The load of a function or of an array of functions. A function of a
/// reference loads once, so a file that names one function many times at
/// each level costs no more than its size.
const Loader = struct {
    d: *Document,
    a: std.mem.Allocator,
    seen: std.AutoHashMapUnmanaged(u32, *const Func) = .empty,
    left: u32 = max_funcs,

    /// The function of an object, or null when it is not valid.
    fn load(l: *Loader, o: Object, depth: u8) ?*const Func {
        if (o != .ref) return l.loadNew(o, depth);
        if (l.seen.get(o.ref.num)) |f| return if (depth + f.height <= max_depth) f else null;
        const f = l.loadNew(o, depth) orelse return null;
        l.seen.put(l.a, o.ref.num, f) catch return null;
        return f;
    }

    fn loadNew(l: *Loader, o0: Object, depth: u8) ?*const Func {
        if (depth > max_depth or l.left == 0) return null;
        l.left -= 1;
        const d = l.d;
        const a = l.a;
        const o = d.resolve(o0);
        const fd = o.dictOf() orelse return null;
        const ty = d.resolve(fd.get("FunctionType") orelse return null).integer() orelse return null;
        const domain = numbers(d, a, fd.get("Domain")) orelse return null;
        if (domain.len < 2 or domain.len % 2 != 0 or domain.len / 2 > max_in) return null;
        const range = numbers(d, a, fd.get("Range"));
        if (range) |r| if (r.len % 2 != 0 or r.len / 2 > max_out) return null;
        const f = a.create(Func) catch return null;
        f.* = .{ .domain = domain, .range = range, .kind = undefined, .outs = if (range) |r| r.len / 2 else 0 };
        switch (ty) {
            0 => {
                const r = range orelse return null;
                if (o != .stream) return null;
                const m = domain.len / 2;
                const n = r.len / 2;
                const sz = numbers(d, a, fd.get("Size")) orelse return null;
                if (sz.len != m) return null;
                const size = a.alloc(u32, m) catch return null;
                var total: u64 = 1;
                for (sz, size) |x, *y| {
                    if (!(x >= 1 and x < 1 << 24)) return null;
                    y.* = @intFromFloat(x);
                    total *|= y.*;
                }
                const bps_i = d.resolve(fd.get("BitsPerSample") orelse return null).integer() orelse return null;
                const bps: u8 = switch (bps_i) {
                    1, 2, 4, 8, 12, 16, 24, 32 => @intCast(bps_i),
                    else => return null,
                };
                const data = d.streamDataIn(a, o.stream) catch return null;
                if (total *| n *| bps > @as(u64, data.len) * 8) return null;
                var encode = numbers(d, a, fd.get("Encode")) orelse blk: {
                    const e = a.alloc(f64, 2 * m) catch return null;
                    for (0..m) |i| {
                        e[2 * i] = 0;
                        e[2 * i + 1] = @floatFromInt(size[i] - 1);
                    }
                    break :blk e;
                };
                if (encode.len < 2 * m) return null;
                encode = encode[0 .. 2 * m];
                const decode = numbers(d, a, fd.get("Decode")) orelse r;
                if (decode.len < 2 * n) return null;
                f.kind = .{ .sampled = .{ .size = size, .bps = bps, .encode = encode, .decode = decode, .data = data } };
            },
            2 => {
                const c0 = numbers(d, a, fd.get("C0")) orelse &[_]f64{0};
                const c1 = numbers(d, a, fd.get("C1")) orelse &[_]f64{1};
                if (c0.len != c1.len or c0.len > max_out) return null;
                const n = d.resolve(fd.get("N") orelse return null).number() orelse return null;
                f.kind = .{ .exp = .{ .c0 = c0, .c1 = c1, .n = n } };
                f.outs = c0.len;
            },
            3 => {
                const fs = d.resolve(fd.get("Functions") orelse return null);
                if (fs != .array or fs.array.len == 0 or fs.array.len > 256) return null;
                const fns = a.alloc(*const Func, fs.array.len) catch return null;
                for (fs.array, fns) |x, *y| {
                    y.* = l.load(x, depth + 1) orelse return null;
                    f.height = @max(f.height, y.*.height + 1);
                    if (y.*.ins() != 1) return null;
                }
                const bounds = numbers(d, a, fd.get("Bounds")) orelse return null;
                const encode = numbers(d, a, fd.get("Encode")) orelse return null;
                if (bounds.len != fns.len - 1 or encode.len < 2 * fns.len) return null;
                f.kind = .{ .stitch = .{ .fns = fns, .bounds = bounds, .encode = encode } };
                if (range == null) f.outs = fns[0].outs;
            },
            4 => {
                _ = range orelse return null;
                if (o != .stream) return null;
                const src = d.streamDataIn(a, o.stream) catch return null;
                var i: usize = 0;
                while (i < src.len and src[i] != '{') i += 1;
                if (i == src.len) return null;
                i += 1;
                f.kind = .{ .ps = parsePs(a, src, &i, 0) catch return null };
            },
            else => return null,
        }
        if (f.outs == 0 or f.outs > max_out) return null;
        return f;
    }
};

/// A function, or an array of functions of one output each (8.7.4.5).
pub const Funcs = struct {
    fns: []const *const Func,

    pub fn load(d: *Document, a: std.mem.Allocator, o0: Object) ?Funcs {
        var l: Loader = .{ .d = d, .a = a };
        const o = d.resolve(o0);
        if (o == .array) {
            if (o.array.len == 0 or o.array.len > max_out) return null;
            const fns = a.alloc(*const Func, o.array.len) catch return null;
            for (o.array, fns) |x, *y| y.* = l.load(x, 0) orelse return null;
            return .{ .fns = fns };
        }
        const f = l.load(o, 0) orelse return null;
        const one_fn = a.alloc(*const Func, 1) catch return null;
        one_fn[0] = f;
        return .{ .fns = one_fn };
    }

    pub fn eval(fs: Funcs, in: []const f64, out: []f64) []f64 {
        var n: usize = 0;
        for (fs.fns) |f| {
            if (n >= out.len) break;
            n += f.eval(in, out[n..]).len;
        }
        return out[0..n];
    }
};

test "the functions of types 0, 2, 3, and 4" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var out: [max_out]f64 = undefined;
    // Type 2 with N 1: a line from C0 to C1.
    const e: Func = .{ .domain = &.{ 0, 1 }, .range = null, .outs = 3, .kind = .{ .exp = .{ .c0 = &.{ 1, 0, 0 }, .c1 = &.{ 0, 0, 1 }, .n = 1 } } };
    try std.testing.expectEqualSlices(f64, &.{ 0.75, 0, 0.25 }, e.eval(&.{0.25}, &out));
    // Inputs are cut to the domain.
    try std.testing.expectEqualSlices(f64, &.{ 0, 0, 1 }, e.eval(&.{7}, &out));
    // Type 3: two halves, the second one backward by /Encode.
    const s: Func = .{ .domain = &.{ 0, 1 }, .range = null, .outs = 3, .kind = .{ .stitch = .{ .fns = &.{ &e, &e }, .bounds = &.{0.5}, .encode = &.{ 0, 1, 1, 0 } } } };
    try std.testing.expectEqualSlices(f64, &.{ 0.5, 0, 0.5 }, s.eval(&.{0.25}, &out));
    try std.testing.expectEqualSlices(f64, &.{ 0.5, 0, 0.5 }, s.eval(&.{0.75}, &out));
    // Type 0: 2 samples of 8 bits, 0 and 255, with interpolation.
    const smp: Func = .{ .domain = &.{ 0, 1 }, .range = &.{ 0, 1 }, .outs = 1, .kind = .{ .sampled = .{ .size = &.{2}, .bps = 8, .encode = &.{ 0, 1 }, .decode = &.{ 0, 1 }, .data = &.{ 0, 255 } } } };
    try std.testing.expectEqual(@as(f64, 0.5), smp.eval(&.{0.5}, &out)[0]);
    // Type 0 with 2 inputs: a grid of 2 by 2, of 4 bits.
    const g: Func = .{ .domain = &.{ 0, 1, 0, 1 }, .range = &.{ 0, 15 }, .outs = 1, .kind = .{ .sampled = .{ .size = &.{ 2, 2 }, .bps = 4, .encode = &.{ 0, 1, 0, 1 }, .decode = &.{ 0, 15 }, .data = &.{ 0x04, 0x8C } } } };
    try std.testing.expectEqual(@as(f64, 6), g.eval(&.{ 0.5, 0.5 }, &out)[0]);
    try std.testing.expectEqual(@as(f64, 8), g.eval(&.{ 0, 1 }, &out)[0]);
    // Type 4: a tint to CMYK, and ifelse.
    var i: usize = 0;
    const prog = try parsePs(a, "dup 0.5 gt { 1 exch sub } { 2 mul } ifelse 0 0 0 4 -1 roll }", &i, 0);
    const p: Func = .{ .domain = &.{ 0, 1 }, .range = &.{ 0, 1, 0, 1, 0, 1, 0, 1 }, .outs = 4, .kind = .{ .ps = prog } };
    try std.testing.expectEqualSlices(f64, &.{ 0, 0, 0, 0.5 }, p.eval(&.{0.25}, &out)[0..4]);
    // 0.9 > 0.5 gives 1 - 0.9; the result is the last of the stack.
    const r = p.eval(&.{0.9}, &out);
    try std.testing.expect(@abs(r[3] - 0.1) < 1e-12);
    // A bad program gives zeros.
    i = 0;
    const bad: Func = .{ .domain = &.{ 0, 1 }, .range = &.{ 0, 1 }, .outs = 1, .kind = .{ .ps = try parsePs(a, "pop pop }", &i, 0) } };
    try std.testing.expectEqual(@as(f64, 0), bad.eval(&.{1}, &out)[0]);
}

test "a stitching function that names one function many times loads it once" {
    var b: std.ArrayList(u8) = .empty;
    defer b.deinit(std.testing.allocator);
    const a = std.testing.allocator;
    try b.appendSlice(a, "%PDF-1.4\n1 0 obj << /Type /Catalog >> endobj\n");
    // Objects 10 to 17 are stitching functions of 200 parts, each the
    // next object, and objects 20 to 27 the same with the parts as direct
    // dictionaries of one shared array.
    const head = "<< /FunctionType 3 /Domain [0 1] /Bounds 2 0 R /Encode 3 0 R /Functions";
    try b.appendSlice(a, "2 0 obj [");
    for (0..199) |_| try b.appendSlice(a, "0.5 ");
    try b.appendSlice(a, "] endobj\n3 0 obj [");
    for (0..200) |_| try b.appendSlice(a, "0 1 ");
    try b.appendSlice(a, "] endobj\n");
    for (0..8) |i| {
        try b.print(a, "{d} 0 obj {s} [", .{ 10 + i, head });
        for (0..200) |_| try b.print(a, "{d} 0 R ", .{11 + i});
        try b.print(a, "] >> endobj\n{d} 0 obj [", .{20 + i});
        for (0..200) |_| {
            if (i < 7) try b.print(a, "{s} {d} 0 R >> ", .{ head, 21 + i }) else try b.appendSlice(a, "18 0 R ");
        }
        try b.appendSlice(a, "] endobj\n");
    }
    try b.appendSlice(a, "18 0 obj << /FunctionType 2 /Domain [0 1] /N 1 >> endobj\ntrailer << /Root 1 0 R >>\n");
    const d = try Document.open(a, b.items, .{});
    defer d.deinit();
    const f = Funcs.load(d, d.arena(), .{ .ref = .{ .num = 10, .gen = 0 } }) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(u8, 8), f.fns[0].height);
    var out: [max_out]f64 = undefined;
    try std.testing.expectEqualSlices(f64, &.{1}, f.eval(&.{1}, &out));
    // Direct dictionaries stop at the count of functions.
    const x = d.resolve(.{ .ref = .{ .num = 20, .gen = 0 } });
    try std.testing.expect(Funcs.load(d, d.arena(), x.array[0]) == null);
}
