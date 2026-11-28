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
//! The elements are in a block that has an alignment of 4, so a scan of
//! the collector does not read them (see `heap.zig`). The block has 4
//! bytes more than the data, and the data starts at the first address
//! that is a multiple of 8, so an f64 element is aligned.
//!
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const max_rank = 8;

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

    /// The string form. See the top of the file.
    pub fn text(t: *Tensor, a: Allocator) Allocator.Error![]const u8 {
        if (t.str) |s| return s;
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
        try out.ensureUnusedCapacity(a, t.count * @as(usize, if (t.dtype == .i32) 7 else 12));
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
        t.str = out.items;
        t.shape_at = .{ @intCast(sh0), @intCast(sh1) };
        t.values_at = .{ v0, v1 };
        return out.items;
    }

    /// The text of SHAPE and of VALUES, the third and fourth elements of
    /// the string form.
    pub fn parts(t: *Tensor, a: Allocator) Allocator.Error![2][]const u8 {
        const s = try t.text(a);
        return .{ s[t.shape_at[0]..t.shape_at[1]], s[t.values_at[0]..t.values_at[1]] };
    }
};

pub const Error = error{ OutOfMemory, TooLarge };

/// The count of elements of a shape, or null on an overflow.
pub fn countOf(dims: []const u32) ?usize {
    var n: usize = 1;
    for (dims) |d| n = std.math.mul(usize, n, d) catch return null;
    return n;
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
    t.* = .{ .dtype = dtype, .rank = @intCast(dims.len), .shape = @splat(0), .count = n, .data = @ptrFromInt(at) };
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
    var t = s;
    if (t[0] == '+') t = t[1..];
    const body = if (t.len > 0 and t[0] == '-') t[1..] else t;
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
