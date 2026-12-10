//! The IANA zone data in the build (docs/dev/zones-windows.md): the
//! TZif files of `zic -b slim` for each zone name, packed in
//! `tzdata/zones.bin` by `tools/gen/tzpack.zig`. `tools/fetch/tzdata-update.tcl`
//! makes that file from a signed release of tzdata.
//!
//! The format of `zones.bin`, each number little-endian:
//!
//! - the magic `ZTZ1`, a byte with the length of the version, and the
//!   version, such as `2026f`;
//! - four u32: the count of names, the count of distinct files, the size
//!   of the files together, and the size of their deflate stream;
//! - for each name, in byte order: a u16 length, the name, and the u32
//!   index of its file (a link such as `US/Eastern` has the index of its
//!   target);
//! - for each file: its u32 offset and u32 length in the files together;
//! - the raw deflate stream of the files together.
//!
//! The data of tzdata and the TZif files of zic are in the public domain.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Allocator = std.mem.Allocator;

/// The packed zone data of this build.
pub const data = @embedFile("tzdata/zones.bin");

/// A name and its TZif bytes, for `pack`.
pub const Entry = struct { name: []const u8, data: []const u8 };

const Header = struct {
    version: []const u8,
    names: u32,
    files: u32,
    raw: u32,
    packed_len: u32,
    /// The offset of the first name.
    at: usize,
};

fn header(bytes: []const u8) ?Header {
    if (bytes.len < 5 or !std.mem.eql(u8, bytes[0..4], "ZTZ1")) return null;
    const vlen = bytes[4];
    const at = 5 + @as(usize, vlen);
    if (bytes.len < at + 16) return null;
    const rd = struct {
        fn u(b: []const u8, i: usize) u32 {
            return std.mem.readInt(u32, b[i..][0..4], .little);
        }
    }.u;
    return .{ .version = bytes[5..at], .names = rd(bytes, at), .files = rd(bytes, at + 4), .raw = rd(bytes, at + 8), .packed_len = rd(bytes, at + 12), .at = at + 16 };
}

/// The version of tzdata of `bytes`, such as `2026f`.
pub fn version(bytes: []const u8) []const u8 {
    return if (header(bytes)) |h| h.version else "";
}

/// The count of zone names of `bytes`.
pub fn count(bytes: []const u8) u32 {
    return if (header(bytes)) |h| h.names else 0;
}

/// The names of `bytes` in byte order, as views of `bytes`, in a list in
/// memory of `a`. Empty for data that is not of this format.
pub fn names(a: Allocator, bytes: []const u8) Allocator.Error![]const []const u8 {
    const h = header(bytes) orelse return &.{};
    const out = try a.alloc([]const u8, h.names);
    var p = h.at;
    for (out, 0..) |*n, i| {
        if (p + 2 > bytes.len) return out[0..i];
        const len = std.mem.readInt(u16, bytes[p..][0..2], .little);
        p += 2;
        if (p + len + 4 > bytes.len) return out[0..i];
        n.* = bytes[p .. p + len];
        p += len + 4;
    }
    return out;
}

/// The TZif bytes of the zone `name` in `bytes`, in memory of `a`, or
/// null for a name that `bytes` does not have (or data that is not of
/// this format). Each call inflates the files once: the clock keeps each
/// zone that it reads, so a zone costs one call.
pub fn lookup(a: Allocator, bytes: []const u8, name: []const u8) Allocator.Error!?[]u8 {
    const h = header(bytes) orelse return null;
    var p = h.at;
    var index: ?u32 = null;
    var i: u32 = 0;
    while (i < h.names) : (i += 1) {
        if (p + 2 > bytes.len) return null;
        const len = std.mem.readInt(u16, bytes[p..][0..2], .little);
        p += 2;
        if (p + len + 4 > bytes.len) return null;
        const n = bytes[p .. p + len];
        p += len;
        const k = std.mem.readInt(u32, bytes[p..][0..4], .little);
        p += 4;
        if (index == null and std.mem.eql(u8, n, name)) index = k;
    }
    const k = index orelse return null;
    if (k >= h.files) return null;
    const table = p;
    const stream = table + @as(usize, h.files) * 8;
    if (stream + h.packed_len > bytes.len) return null;
    const off = std.mem.readInt(u32, bytes[table + k * 8 ..][0..4], .little);
    const len = std.mem.readInt(u32, bytes[table + k * 8 + 4 ..][0..4], .little);
    if (@as(u64, off) + len > h.raw) return null;
    const all = try a.alloc(u8, h.raw);
    defer a.free(all);
    const got = @import("inflate").inflate(all, bytes[stream .. stream + h.packed_len]) catch return null;
    if (got != h.raw) return null;
    return try a.dupe(u8, all[off .. off + len]);
}

/// The packed form of `entries` with the version `ver`: the names in
/// byte order, and each distinct content once, in the order of its first
/// name. The same entries give the same bytes.
pub fn pack(a: Allocator, ver: []const u8, entries: []const Entry) (Allocator.Error || error{TooLarge})![]u8 {
    if (ver.len > 255) return error.TooLarge;
    const sorted = try a.dupe(Entry, entries);
    defer a.free(sorted);
    std.mem.sort(Entry, sorted, {}, struct {
        fn lt(_: void, x: Entry, y: Entry) bool {
            return std.mem.lessThan(u8, x.name, y.name);
        }
    }.lt);
    // Each distinct content, and the index of each name.
    var files: std.ArrayList([]const u8) = .empty;
    defer files.deinit(a);
    const index = try a.alloc(u32, sorted.len);
    defer a.free(index);
    for (sorted, 0..) |e, i| {
        const k = for (files.items, 0..) |f, j| {
            if (std.mem.eql(u8, f, e.data)) break j;
        } else blk: {
            try files.append(a, e.data);
            break :blk files.items.len - 1;
        };
        index[i] = @intCast(k);
    }
    var raw: std.ArrayList(u8) = .empty;
    defer raw.deinit(a);
    for (files.items) |f| try raw.appendSlice(a, f);
    if (raw.items.len > std.math.maxInt(u32)) return error.TooLarge;
    const z = try deflate(a, raw.items);
    defer a.free(z);

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    try out.appendSlice(a, "ZTZ1");
    try out.append(a, @intCast(ver.len));
    try out.appendSlice(a, ver);
    for ([_]usize{ sorted.len, files.items.len, raw.items.len, z.len }) |n| try putU32(a, &out, @intCast(n));
    for (sorted, index) |e, k| {
        if (e.name.len > std.math.maxInt(u16)) return error.TooLarge;
        var b: [2]u8 = undefined;
        std.mem.writeInt(u16, &b, @intCast(e.name.len), .little);
        try out.appendSlice(a, &b);
        try out.appendSlice(a, e.name);
        try putU32(a, &out, k);
    }
    var off: u32 = 0;
    for (files.items) |f| {
        try putU32(a, &out, off);
        try putU32(a, &out, @intCast(f.len));
        off += @intCast(f.len);
    }
    try out.appendSlice(a, z);
    return out.toOwnedSlice(a);
}

fn putU32(a: Allocator, out: *std.ArrayList(u8), n: u32) Allocator.Error!void {
    var b: [4]u8 = undefined;
    std.mem.writeInt(u32, &b, n, .little);
    try out.appendSlice(a, &b);
}

fn deflate(a: Allocator, raw: []const u8) Allocator.Error![]u8 {
    var w: std.Io.Writer.Allocating = try .initCapacity(a, raw.len / 3 + 64);
    errdefer w.deinit();
    var window: [std.compress.flate.max_window_len]u8 = undefined;
    var c = std.compress.flate.Compress.init(&w.writer, &window, .raw, .best) catch return error.OutOfMemory;
    c.writer.writeAll(raw) catch return error.OutOfMemory;
    c.finish() catch return error.OutOfMemory;
    return w.toOwnedSlice();
}

test "tzdata: pack gives each content once, and lookup reads each name" {
    const a = std.testing.allocator;
    const z = try pack(a, "test1", &.{
        .{ .name = "Europe/Berlin", .data = "TZif berlin" },
        .{ .name = "America/New_York", .data = "TZif new york" },
        .{ .name = "US/Eastern", .data = "TZif new york" },
    });
    defer a.free(z);
    try std.testing.expectEqualStrings("test1", version(z));
    try std.testing.expectEqual(@as(u32, 3), count(z));
    try std.testing.expectEqual(@as(u32, 2), header(z).?.files);
    const ns = try names(a, z);
    defer a.free(ns);
    try std.testing.expectEqual(@as(usize, 3), ns.len);
    try std.testing.expectEqualStrings("America/New_York", ns[0]);
    try std.testing.expectEqualStrings("US/Eastern", ns[2]);
    for ([_][2][]const u8{ .{ "Europe/Berlin", "TZif berlin" }, .{ "US/Eastern", "TZif new york" }, .{ "America/New_York", "TZif new york" } }) |c| {
        const got = (try lookup(a, z, c[0])).?;
        defer a.free(got);
        try std.testing.expectEqualStrings(c[1], got);
    }
    try std.testing.expect((try lookup(a, z, "Foo/Bar")) == null);
    try std.testing.expect((try lookup(a, "nope", "Europe/Berlin")) == null);
    // The order of the entries does not change the bytes.
    const z2 = try pack(a, "test1", &.{
        .{ .name = "US/Eastern", .data = "TZif new york" },
        .{ .name = "Europe/Berlin", .data = "TZif berlin" },
        .{ .name = "America/New_York", .data = "TZif new york" },
    });
    defer a.free(z2);
    try std.testing.expectEqualSlices(u8, z, z2);
}

test "tzdata: the zones of the build" {
    const a = std.testing.allocator;
    try std.testing.expectEqualStrings(@embedFile("tzdata/VERSION")[0..5], version(data));
    try std.testing.expectEqual(@as(u32, 598), count(data));
    const berlin = (try lookup(a, data, "Europe/Berlin")).?;
    defer a.free(berlin);
    try std.testing.expect(std.mem.startsWith(u8, berlin, "TZif2"));
    try std.testing.expect(std.mem.endsWith(u8, berlin, "\nCET-1CEST,M3.5.0,M10.5.0/3\n"));
    const eastern = (try lookup(a, data, "US/Eastern")).?;
    defer a.free(eastern);
    const new_york = (try lookup(a, data, "America/New_York")).?;
    defer a.free(new_york);
    try std.testing.expectEqualSlices(u8, new_york, eastern);
    try std.testing.expect((try lookup(a, data, "Foo/Bar")) == null);
    try std.testing.expect((try lookup(a, data, "../etc/passwd")) == null);
}
