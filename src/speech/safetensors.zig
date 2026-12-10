//! A reader of the safetensors format, for the weights of a speech model.
//!
//! The format: an 8-byte little-endian length N, a JSON header of N
//! bytes, and the data area. The header is an object. Each key except
//! `__metadata__` names a tensor: `{"dtype": D, "shape": [..],
//! "data_offsets": [A, B]}`, with A and B relative to the data area.
//!
//! The file is hostile input. `parse` checks the length of the header
//! against the file, the type of each JSON value, each offset against
//! the data area, the rank, and the product of the shape against
//! overflow and against B - A. A tensor that fails a check makes the
//! whole file an error. The data stays in the bytes of the caller (a map
//! of the file): `parse` copies only the names and the shapes.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");

pub const Error = error{BadWeights} || std.mem.Allocator.Error;

/// The largest header: 64 MB. The headers of real models are under 1 MB.
pub const max_header: u64 = 64 << 20;
pub const max_rank = 6;

pub const DType = enum {
    bf16,
    f16,
    f32,
    f64,
    i64,
    i32,
    i8,
    u8,
    f8_e4m3,
    bool,

    pub fn size(d: DType) usize {
        return switch (d) {
            .f64, .i64 => 8,
            .f32, .i32 => 4,
            .bf16, .f16 => 2,
            .i8, .u8, .f8_e4m3, .bool => 1,
        };
    }

    fn of(name: []const u8) ?DType {
        const table = .{
            .{ "BF16", DType.bf16 }, .{ "F16", DType.f16 }, .{ "F32", DType.f32 },
            .{ "F64", DType.f64 },   .{ "I64", DType.i64 }, .{ "I32", DType.i32 },
            .{ "I8", DType.i8 },     .{ "U8", DType.u8 },   .{ "F8_E4M3", DType.f8_e4m3 },
            .{ "BOOL", DType.bool },
        };
        inline for (table) |e| if (std.mem.eql(u8, name, e[0])) return e[1];
        return null;
    }
};

pub const Tensor = struct {
    dtype: DType,
    rank: u8,
    shape: [max_rank]u64,
    data: []const u8,

    pub fn dims(t: *const Tensor) []const u64 {
        return t.shape[0..t.rank];
    }

    pub fn count(t: *const Tensor) u64 {
        var n: u64 = 1;
        for (t.dims()) |d| n *= d;
        return n;
    }
};

pub const File = struct {
    arena: std.heap.ArenaAllocator,
    tensors: std.StringHashMapUnmanaged(Tensor) = .empty,
    /// The value of `__metadata__.residual_stream_scale` and the like.
    metadata: std.StringHashMapUnmanaged([]const u8) = .empty,

    pub fn deinit(f: *File) void {
        f.arena.deinit();
    }

    pub fn get(f: *const File, name: []const u8) ?*const Tensor {
        return f.tensors.getPtr(name);
    }
};

fn bad() Error {
    return error.BadWeights;
}

/// Parses the header of `bytes`. The tensors of the result point into
/// `bytes`, so `bytes` must stay alive while the result is in use.
pub fn parse(gpa: std.mem.Allocator, bytes: []const u8) Error!File {
    if (bytes.len < 8) return bad();
    const n = std.mem.readInt(u64, bytes[0..8], .little);
    if (n > max_header or n > bytes.len - 8) return bad();
    const head = bytes[8..][0..@intCast(n)];
    const area = bytes[8 + @as(usize, @intCast(n)) ..];

    var f: File = .{ .arena = .init(gpa) };
    errdefer f.deinit();
    const a = f.arena.allocator();
    const root = std.json.parseFromSliceLeaky(std.json.Value, a, head, .{ .duplicate_field_behavior = .@"error" }) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return bad(),
    };
    if (root != .object) return bad();
    var itr = root.object.iterator();
    while (itr.next()) |kv| {
        const name = kv.key_ptr.*;
        const v = kv.value_ptr.*;
        if (std.mem.eql(u8, name, "__metadata__")) {
            if (v != .object) return bad();
            var mi = v.object.iterator();
            while (mi.next()) |m| {
                if (m.value_ptr.* != .string) return bad();
                try f.metadata.put(a, m.key_ptr.*, m.value_ptr.string);
            }
            continue;
        }
        try f.tensors.put(a, name, try tensorOf(v, area));
    }
    return f;
}

fn uint(v: std.json.Value) Error!u64 {
    if (v != .integer or v.integer < 0) return bad();
    return @intCast(v.integer);
}

fn tensorOf(v: std.json.Value, area: []const u8) Error!Tensor {
    if (v != .object) return bad();
    const dv = v.object.get("dtype") orelse return bad();
    const sv = v.object.get("shape") orelse return bad();
    const ov = v.object.get("data_offsets") orelse return bad();
    if (dv != .string or sv != .array or ov != .array) return bad();
    const dt = DType.of(dv.string) orelse return bad();
    if (sv.array.items.len > max_rank or ov.array.items.len != 2) return bad();
    var t: Tensor = .{ .dtype = dt, .rank = @intCast(sv.array.items.len), .shape = @splat(0), .data = &.{} };
    var elems: u64 = 1;
    for (sv.array.items, 0..) |d, i| {
        t.shape[i] = try uint(d);
        elems = std.math.mul(u64, elems, t.shape[i]) catch return bad();
    }
    const size = std.math.mul(u64, elems, dt.size()) catch return bad();
    const lo = try uint(ov.array.items[0]);
    const hi = try uint(ov.array.items[1]);
    if (lo > hi or hi > area.len or hi - lo != size) return bad();
    t.data = area[@intCast(lo)..@intCast(hi)];
    return t;
}

/// Makes a safetensors file of the given header text and data, for tests.
pub fn build(gpa: std.mem.Allocator, header: []const u8, data: []const u8) ![]u8 {
    const out = try gpa.alloc(u8, 8 + header.len + data.len);
    std.mem.writeInt(u64, out[0..8], header.len, .little);
    @memcpy(out[8..][0..header.len], header);
    @memcpy(out[8 + header.len ..], data);
    return out;
}

test "safetensors: a good file gives its tensors" {
    const gpa = std.testing.allocator;
    const bytes = try build(gpa,
        \\{"__metadata__":{"k":"v"},"a":{"dtype":"BF16","shape":[2,3],"data_offsets":[0,12]},"b":{"dtype":"F32","shape":[],"data_offsets":[12,16]}}
    , &(@as([16]u8, @splat(1))));
    defer gpa.free(bytes);
    var f = try parse(gpa, bytes);
    defer f.deinit();
    const a = f.get("a").?;
    try std.testing.expectEqual(DType.bf16, a.dtype);
    try std.testing.expectEqualSlices(u64, &.{ 2, 3 }, a.dims());
    try std.testing.expectEqual(@as(usize, 12), a.data.len);
    try std.testing.expectEqual(@as(u64, 1), f.get("b").?.count());
    try std.testing.expectEqualStrings("v", f.metadata.get("k").?);
}

test "safetensors: bad headers give an error" {
    const gpa = std.testing.allocator;
    const cases = [_][]const u8{
        \\{"a":{"dtype":"BF16","shape":[2,3],"data_offsets":[0,13]}}
        ,
        \\{"a":{"dtype":"BF16","shape":[2,3],"data_offsets":[4,16]}}
        ,
        \\{"a":{"dtype":"Q4","shape":[2],"data_offsets":[0,4]}}
        ,
        \\{"a":{"dtype":"F32","shape":[-1],"data_offsets":[0,4]}}
        ,
        \\{"a":{"dtype":"F32","shape":[4294967296,4294967296,16],"data_offsets":[0,0]}}
        ,
        \\{"a":{"dtype":"F32","shape":[1],"data_offsets":[8,4]}}
        ,
        \\{"a":{"dtype":"F32","shape":[1,1,1,1,1,1,1],"data_offsets":[0,4]}}
        ,
        \\[1,2]
        ,
        \\{"a":{"dtype":"F32","shape":[1],"data_offsets":[0,4]},"a":{"dtype":"F32","shape":[1],"data_offsets":[0,4]}}
        ,
        \\{"a":
    };
    for (cases) |h| {
        const bytes = try build(gpa, h, &(@as([12]u8, @splat(0))));
        defer gpa.free(bytes);
        try std.testing.expectError(error.BadWeights, parse(gpa, bytes));
    }
    // A header length past the end of the file.
    var short: [16]u8 = @splat(0);
    std.mem.writeInt(u64, short[0..8], 9, .little);
    try std.testing.expectError(error.BadWeights, parse(gpa, &short));
    try std.testing.expectError(error.BadWeights, parse(gpa, "abc"));
}

test "safetensors: fuzz of mutated files" {
    const gpa = std.testing.allocator;
    const good = try build(gpa,
        \\{"a":{"dtype":"BF16","shape":[2,3],"data_offsets":[0,12]},"b":{"dtype":"F32","shape":[1],"data_offsets":[12,16]}}
    , &(@as([16]u8, @splat(7))));
    defer gpa.free(good);
    var prng = std.Random.DefaultPrng.init(0x5eed);
    const r = prng.random();
    const buf = try gpa.alloc(u8, good.len);
    defer gpa.free(buf);
    for (0..5000) |_| {
        @memcpy(buf, good);
        const flips = r.intRangeAtMost(usize, 1, 4);
        for (0..flips) |_| buf[r.uintLessThan(usize, buf.len)] = r.int(u8);
        const cut = r.uintAtMost(usize, buf.len);
        var f = parse(gpa, buf[0..cut]) catch continue;
        defer f.deinit();
        var it = f.tensors.valueIterator();
        while (it.next()) |t| {
            // Each tensor lies inside the bytes and has its byte count.
            try std.testing.expect(@intFromPtr(t.data.ptr) >= @intFromPtr(buf.ptr));
            try std.testing.expect(@intFromPtr(t.data.ptr) + t.data.len <= @intFromPtr(buf.ptr) + cut);
            try std.testing.expectEqual(t.count() * t.dtype.size(), t.data.len);
        }
    }
}
