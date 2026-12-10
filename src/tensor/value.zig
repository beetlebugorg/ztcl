//! The tensor value: a typed buffer of numbers with a shape.
//!
//! A tensor is one kind of `Value` (`value.zig`). It has a dtype (f32,
//! f64, or i32), a shape of at most 8 dimensions, and the elements in
//! row-major order in one heap block. A tensor never changes after the
//! command that makes it returns, so a copy of the value is a copy of
//! the pointer, and each command that computes gives a new tensor.
//!
//! The string form is the list `tensor DTYPE SHAPE VALUES`, for example
//! `tensor f32 {2 2} {1.0 2.5 -3.0 0.1}`. VALUES has the elements in
//! row-major order. Each element is the shortest decimal text that reads
//! back to the same number of its dtype, in the format of a Tcl double.
//! An f32 element has the shortest digits of the f32, so `0.1` stays
//! `0.1`. The text is made at the first `text` call and is kept.
//!
//! The text reads back to the same bits, with one rule for NaN: the
//! quiet NaN with a positive sign and no payload is `NaN`, and each other
//! NaN is `NaN(0xBITS)`, with the bits of the element in hexadecimal.
//!
//! A block can have spare room after the elements (`Room`, from
//! `ztcl::tensor reserve`). An append writes new elements in the room
//! after the last element of each tensor on the block, so no tensor sees
//! a change.
//!
//! The elements are in a block that has an alignment of 4, so a scan of
//! the collector does not read them (see `heap.zig`). The block has 4
//! bytes more than the data, and the data starts at the first address
//! that is a multiple of 8, so an f64 element is aligned.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const max_rank = 8;

/// The bytes of work of one operation on one element, for the compute
/// limit (`cmds.chargeWork` uses one compute unit for each 4,096 bytes).
/// The numbers come from the time of each kind of operation on one
/// million f64 elements in a ReleaseFast build on x86-64 (in the comment
/// of each), so that one compute unit of a tensor command takes about
/// the time of one compute unit of plain Tcl code (40 to 50 ns).
pub const work = struct {
    /// A copy or a fill of one element, and a cast: 1.5 ns.
    pub const copy = 128;
    /// add, sub, mul, a compare, min, max, neg, abs, relu, and the like:
    /// 2.3 to 2.6 ns.
    pub const cheap = 256;
    /// A division, sqrt, recip, and fmod: 2.4 to 2.8 ns.
    pub const div = 256;
    /// exp, log, tanh, sigmoid, sin, cos, and the other functions: 6.4
    /// to 16.8 ns.
    pub const math = 1536;
    /// pow: 59 ns.
    pub const pow = 6144;
    /// One multiply-add of a matmul: 0.16 ns.
    pub const madd = 16;
    /// One value of noise2 or noise3: about 11 ns.
    pub const noise = 1024;
};

pub const DType = enum(u8) {
    f32,
    f64,
    i32,

    pub fn size(d: DType) usize {
        return if (d == .f64) 8 else 4;
    }

    pub fn name(d: DType) []const u8 {
        return @tagName(d);
    }

    pub fn parse(s: []const u8) ?DType {
        return std.meta.stringToEnum(DType, s);
    }

    pub fn Elem(comptime d: DType) type {
        return switch (d) {
            .f32 => f32,
            .f64 => f64,
            .i32 => i32,
        };
    }
};

pub const Tensor = struct {
    dtype: DType,
    rank: u8,
    shape: [max_rank]u32,
    /// The count of elements: the product of the shape.
    count: usize,
    /// The first byte of the elements, at a multiple of 8.
    data: [*]u8,
    /// The string form, after the first `text` call.
    str: ?[]const u8 = null,
    /// The places of SHAPE and VALUES in `str`, with no braces.
    shape_at: [2]u32 = .{ 0, 0 },
    values_at: [2]usize = .{ 0, 0 },
    /// The `ptr` of the allocator that made the tensor: the heap of its
    /// interpreter. `text` keeps a text only in that allocator.
    owner: ?*anyopaque = null,
    /// The spare room of the block after the elements, or null for a
    /// block with no room (see `Room`).
    room: ?*Room = null,
    /// The buffer of a tensor on the GPU (`gpu.Buf`), or null for a
    /// tensor on the host.
    dev: ?*anyopaque = null,
    /// True when a tensor on the GPU has a copy of its elements in
    /// `data` (`DevHooks.fetch`).
    host: bool = false,

    pub fn dims(t: *const Tensor) []const u32 {
        return t.shape[0..t.rank];
    }

    pub fn bytes(t: *const Tensor) []u8 {
        return t.data[0 .. t.count * t.dtype.size()];
    }

    pub fn items(t: *const Tensor, comptime T: type) []T {
        const p: [*]T = @ptrCast(@alignCast(t.data));
        return p[0..t.count];
    }

    /// True when the two tensors have the same dtype, the same shape, and
    /// the same bits.
    pub fn eql(x: *const Tensor, y: *const Tensor) bool {
        if (x == y) return true;
        return x.dtype == y.dtype and std.mem.eql(u32, x.dims(), y.dims()) and std.mem.eql(u8, x.bytes(), y.bytes());
    }

    /// The string form. See the top of the file. The text is kept only
    /// when `a` is the allocator that made the tensor: a text in the
    /// memory of another allocator, such as an arena of one request,
    /// could be freed while the tensor lives.
    pub fn text(t: *Tensor, a: Allocator) Allocator.Error![]const u8 {
        if (t.str) |s| return s;
        return (try t.build(a)).s;
    }

    /// The text of SHAPE and of VALUES, the third and fourth elements of
    /// the string form.
    pub fn parts(t: *Tensor, a: Allocator) Allocator.Error![2][]const u8 {
        if (t.str) |s| return .{ s[t.shape_at[0]..t.shape_at[1]], s[t.values_at[0]..t.values_at[1]] };
        const b = try t.build(a);
        return .{ b.s[b.shape_at[0]..b.shape_at[1]], b.s[b.values_at[0]..b.values_at[1]] };
    }

    const Built = struct { s: []const u8, shape_at: [2]u32, values_at: [2]usize };

    fn build(t: *Tensor, a: Allocator) Allocator.Error!Built {
        if (t.dev != null and !t.host) {
            const hb = try dev_hooks.?.fetch(t, a);
            if (!t.host) {
                // The bytes are in `a` and not in the tensor: a copy of
                // the tensor on them makes the text, and keeps no text.
                var tmp = t.*;
                tmp.data = hb.ptr;
                tmp.dev = null;
                tmp.owner = null;
                return tmp.build(a);
            }
        }
        var out: std.ArrayList(u8) = .empty;
        try out.appendSlice(a, "tensor ");
        try out.appendSlice(a, t.dtype.name());
        try out.append(a, ' ');
        const sh_brace = t.rank != 1;
        if (sh_brace) try out.append(a, '{');
        const sh0 = out.items.len;
        for (t.dims(), 0..) |d, i| {
            if (i > 0) try out.append(a, ' ');
            try out.print(a, "{d}", .{d});
        }
        const sh1 = out.items.len;
        if (sh_brace) try out.append(a, '}');
        try out.append(a, ' ');
        // A tensor with one element has one word with no space, so it
        // needs no braces.
        const v_brace = t.count != 1;
        if (v_brace) try out.append(a, '{');
        const v0 = out.items.len;
        try out.ensureUnusedCapacity(a, t.count *| @as(usize, if (t.dtype == .i32) 7 else 12));
        switch (t.dtype) {
            inline else => |dt| {
                const T = comptime dt.Elem();
                for (t.items(T), 0..) |x, i| {
                    if (i > 0) try out.append(a, ' ');
                    try appendNumber(T, a, &out, x);
                }
            },
        }
        const v1 = out.items.len;
        if (v_brace) try out.append(a, '}');
        const b: Built = .{ .s = out.items, .shape_at = .{ @intCast(sh0), @intCast(sh1) }, .values_at = .{ v0, v1 } };
        if (t.owner != null and t.owner == a.ptr) {
            t.str = b.s;
            t.shape_at = b.shape_at;
            t.values_at = b.values_at;
        }
        return b;
    }

    /// Makes each NaN element the plain NaN (see `plainNan`). A float
    /// kernel calls it on its result, so the bits of a NaN do not depend
    /// on the CPU.
    pub fn plainNans(t: *Tensor) void {
        switch (t.dtype) {
            inline .f32, .f64 => |dt| {
                const T = comptime dt.Elem();
                for (t.items(T)) |*x| {
                    if (x.* != x.*) x.* = std.math.nan(T);
                }
            },
            .i32 => {},
        }
    }
};

/// The fill of a block with spare room after its elements, for an
/// append in place (`ztcl::tensor reserve` and `concat`). Each tensor on
/// the block has the elements from the start of the block to its own
/// count. `end` is the byte count of the longest of them. An append to a
/// tensor that ends at `end` writes its new elements after `end`, where
/// no tensor has elements, and gives a new tensor with the longer count.
/// So no tensor sees a change, and the append copies only the new
/// elements. An append to a tensor that ends before `end` copies.
pub const Room = struct {
    /// The address of the first element.
    base: usize,
    /// The bytes of the block from `base`.
    cap: usize,
    end: usize,
};

pub const Error = error{ OutOfMemory, TooLarge };

/// The functions of the GPU backend that the value needs
/// (`tensor/gpu.zig`). The backend sets `dev_hooks` before it makes the
/// first tensor on the GPU.
pub const DevHooks = struct {
    /// The elements of a tensor on the GPU in a block of `a`. When `a`
    /// is the allocator of the tensor, the block becomes its `data`.
    fetch: *const fn (*Tensor, Allocator) Allocator.Error![]u8,
};

pub var dev_hooks: ?*const DevHooks = null;

/// The elements of `t` on the host: `bytes`, or a copy from the GPU.
pub fn hostBytes(t: *Tensor, a: Allocator) Allocator.Error![]u8 {
    if (t.dev != null and !t.host) return dev_hooks.?.fetch(t, a);
    return t.bytes();
}

/// A block of `nb` bytes for elements: at a multiple of 8, in a block of
/// alignment 4 that a scan of the collector does not read (see the top
/// of the file).
pub fn allocData(a: Allocator, nb: usize) Allocator.Error![*]u8 {
    const block = try a.alignedAlloc(u8, .@"4", nb +| 4);
    return @ptrFromInt(std.mem.alignForward(usize, @intFromPtr(block.ptr), 8));
}

/// The count of elements of a shape, or null when the shape is too
/// large. The product of the sizes other than 0, times 8 bytes, must fit
/// in an isize, also when a size of 0 makes the count 0. So the count and
/// the bytes of each part of a valid shape fit too, and a shape such as
/// {0 4294967295 4294967295 4294967295} is too large.
pub fn countOf(dims: []const u32) ?usize {
    var n: usize = 1;
    var zero = false;
    for (dims) |d| {
        if (d == 0) {
            zero = true;
            continue;
        }
        n = std.math.mul(usize, n, d) catch return null;
    }
    const nb = std.math.mul(usize, n, 8) catch return null;
    if (nb > std.math.maxInt(isize)) return null;
    return if (zero) 0 else n;
}

/// A new tensor with the elements not yet written. The caller writes each
/// element before a script can see the tensor.
pub fn create(a: Allocator, dtype: DType, dims: []const u32) Error!*Tensor {
    if (dims.len > max_rank) return error.TooLarge;
    const n = countOf(dims) orelse return error.TooLarge;
    const nb = std.math.mul(usize, n, dtype.size()) catch return error.TooLarge;
    const room = std.math.add(usize, nb, 4) catch return error.TooLarge;
    if (room > std.math.maxInt(isize)) return error.TooLarge;
    const block = try a.alignedAlloc(u8, .@"4", room);
    const at = std.mem.alignForward(usize, @intFromPtr(block.ptr), 8);
    const t = try a.create(Tensor);
    t.* = .{ .dtype = dtype, .rank = @intCast(dims.len), .shape = @splat(0), .count = n, .data = @ptrFromInt(at), .owner = a.ptr };
    @memcpy(t.shape[0..dims.len], dims);
    return t;
}

/// A new tensor with the elements not yet written, in a block with room
/// for `cap` elements (`Room`). `cap` is at least the count of `dims`.
pub fn createRoom(a: Allocator, dtype: DType, dims: []const u32, cap: usize) Error!*Tensor {
    if (dims.len > max_rank) return error.TooLarge;
    const n = countOf(dims) orelse return error.TooLarge;
    const nb = std.math.mul(usize, @max(n, cap), dtype.size()) catch return error.TooLarge;
    const room = std.math.add(usize, nb, 4) catch return error.TooLarge;
    if (room > std.math.maxInt(isize)) return error.TooLarge;
    const block = try a.alignedAlloc(u8, .@"4", room);
    const at = std.mem.alignForward(usize, @intFromPtr(block.ptr), 8);
    const r = try a.create(Room);
    r.* = .{ .base = at, .cap = nb, .end = n * dtype.size() };
    const t = try a.create(Tensor);
    t.* = .{ .dtype = dtype, .rank = @intCast(dims.len), .shape = @splat(0), .count = n, .data = @ptrFromInt(at), .owner = a.ptr, .room = r };
    @memcpy(t.shape[0..dims.len], dims);
    return t;
}

/// Appends `extra` to the elements of `t` in the spare room of its block
/// and gives the tensor of the shape `dims` on the longer run, or null
/// when `t` has no room, does not end at the fill of the block, or the
/// room is too small. See `Room`.
pub fn appendInPlace(a: Allocator, t: *const Tensor, extra: []const u8, dims: []const u32) Allocator.Error!?*Tensor {
    const r = t.room orelse return null;
    const len = t.bytes().len;
    if (@intFromPtr(t.data) != r.base or len != r.end or r.cap - r.end < extra.len) return null;
    const o = try a.create(Tensor);
    o.* = .{ .dtype = t.dtype, .rank = @intCast(dims.len), .shape = @splat(0), .count = (len + extra.len) / t.dtype.size(), .data = t.data, .owner = a.ptr, .room = r };
    @memcpy(o.shape[0..dims.len], dims);
    @memcpy(t.data[len..][0..extra.len], extra);
    r.end += extra.len;
    return o;
}

/// A new tensor of the shape `dims` on the elements of `src`, which have
/// the same count. The elements never change, so the two share them.
pub fn view(a: Allocator, src: *const Tensor, dims: []const u32) Allocator.Error!*Tensor {
    const t = try a.create(Tensor);
    t.* = .{ .dtype = src.dtype, .rank = @intCast(dims.len), .shape = @splat(0), .count = src.count, .data = src.data, .owner = a.ptr };
    @memcpy(t.shape[0..dims.len], dims);
    return t;
}

/// The bits of the quiet NaN with a positive sign and no payload.
fn plainNan(comptime T: type) @Int(.unsigned, @bitSizeOf(T)) {
    return @bitCast(std.math.nan(T));
}

/// Appends the text of one element. A float has the shortest digits that
/// read back to the same value of its type, in the layout of a Tcl
/// double: `1.0`, `0.25`, `1e+20`, `1.5e-7`.
pub fn appendNumber(comptime T: type, a: Allocator, out: *std.ArrayList(u8), x: T) Allocator.Error!void {
    if (@typeInfo(T) == .int) return out.print(a, "{d}", .{x});
    if (std.math.isNan(x)) {
        const U = @Int(.unsigned, @bitSizeOf(T));
        const b: U = @bitCast(x);
        if (b == plainNan(T)) return out.appendSlice(a, "NaN");
        return out.print(a, "NaN(0x{x})", .{b});
    }
    if (std.math.isInf(x)) return out.appendSlice(a, if (x < 0) "-Inf" else "Inf");
    var buf: [64]u8 = undefined;
    const sci = std.fmt.bufPrint(&buf, "{e}", .{x}) catch unreachable;
    // sci is "[-]d[.ddd]e[-]x".
    const epos = std.mem.indexOfScalar(u8, sci, 'e').?;
    const exp = std.fmt.parseInt(i32, sci[epos + 1 ..], 10) catch unreachable;
    var mant = sci[0..epos];
    if (mant[0] == '-') {
        try out.append(a, '-');
        mant = mant[1..];
    }
    var digs: [40]u8 = undefined;
    var n: usize = 0;
    for (mant) |c| if (c != '.') {
        digs[n] = c;
        n += 1;
    };
    if (exp < -4 or exp >= 17) {
        try out.append(a, digs[0]);
        if (n > 1) {
            try out.append(a, '.');
            try out.appendSlice(a, digs[1..n]);
        }
        try out.print(a, "e{c}{d}", .{ @as(u8, if (exp < 0) '-' else '+'), @abs(exp) });
    } else if (exp < 0) {
        try out.appendSlice(a, "0.");
        try out.appendNTimes(a, '0', @intCast(-exp - 1));
        try out.appendSlice(a, digs[0..n]);
    } else {
        const int_len: usize = @intCast(exp + 1);
        if (n <= int_len) {
            try out.appendSlice(a, digs[0..n]);
            try out.appendNTimes(a, '0', int_len - n);
            try out.appendSlice(a, ".0");
        } else {
            try out.appendSlice(a, digs[0..int_len]);
            try out.append(a, '.');
            try out.appendSlice(a, digs[int_len..n]);
        }
    }
}

/// Reads one element of the text form. Gives null for a text that is not
/// a number of the dtype. An integer text is exact for i32 and rounds
/// once for a float. A float text rounds once to its type, so the text
/// of `appendNumber` reads back to the same bits.
pub fn parseNumber(comptime T: type, text: []const u8) ?T {
    const s = std.mem.trim(u8, text, " \t\n\r\x0b\x0c");
    if (s.len == 0) return null;
    if (@typeInfo(T) == .int) return std.fmt.parseInt(T, s, 10) catch null;
    if (std.mem.startsWith(u8, s, "NaN(0x") and s[s.len - 1] == ')') {
        const U = @Int(.unsigned, @bitSizeOf(T));
        const b = std.fmt.parseInt(U, s[6 .. s.len - 1], 16) catch return null;
        const f: T = @bitCast(b);
        return if (std.math.isNan(f)) f else null;
    }
    // One sign at most.
    const signed = s[0] == '+' or s[0] == '-';
    if (signed and (s.len == 1 or s[1] == '+' or s[1] == '-')) return null;
    const t = if (s[0] == '+') s[1..] else s;
    const body = if (signed) s[1..] else s;
    if (std.ascii.eqlIgnoreCase(body, "nan")) return std.math.nan(T);
    if (std.ascii.eqlIgnoreCase(body, "inf") or std.ascii.eqlIgnoreCase(body, "infinity")) {
        return if (t[0] == '-') -std.math.inf(T) else std.math.inf(T);
    }
    var digits = false;
    for (body) |c| switch (c) {
        '0'...'9' => digits = true,
        '.', 'e', 'E', '+', '-' => {},
        else => return null,
    };
    if (!digits) return null;
    return std.fmt.parseFloat(T, t) catch null;
}

test "the text of an element reads back to the same bits" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var prng = std.Random.DefaultPrng.init(9);
    const r = prng.random();
    inline for (.{ f32, f64 }) |T| {
        const U = @Int(.unsigned, @bitSizeOf(T));
        for (0..20000) |_| {
            const x: T = @bitCast(r.int(U));
            var out: std.ArrayList(u8) = .empty;
            try appendNumber(T, a, &out, x);
            const back = parseNumber(T, out.items) orelse return error.TestUnexpectedResult;
            try std.testing.expectEqual(@as(U, @bitCast(x)), @as(U, @bitCast(back)));
        }
    }
    var out: std.ArrayList(u8) = .empty;
    try appendNumber(f32, a, &out, 0.1);
    try std.testing.expectEqualStrings("0.1", out.items);
}

test "the string form of a tensor" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const t = try create(a, .f32, &.{ 2, 2 });
    @memcpy(t.items(f32), &[_]f32{ 1, 2.5, -3, 0.1 });
    try std.testing.expectEqualStrings("tensor f32 {2 2} {1.0 2.5 -3.0 0.1}", try t.text(a));
    const p = try t.parts(a);
    try std.testing.expectEqualStrings("2 2", p[0]);
    try std.testing.expectEqualStrings("1.0 2.5 -3.0 0.1", p[1]);
    const s = try create(a, .i32, &.{});
    s.items(i32)[0] = -7;
    try std.testing.expectEqualStrings("tensor i32 {} -7", try s.text(a));
    const v = try create(a, .f64, &.{3});
    @memcpy(v.items(f64), &[_]f64{ 1e20, 1.5e-7, std.math.inf(f64) });
    try std.testing.expectEqualStrings("tensor f64 3 {1e+20 1.5e-7 Inf}", try v.text(a));
    try std.testing.expectError(error.TooLarge, create(a, .f64, &.{ 1 << 31, 1 << 31, 1 << 31 }));
}
