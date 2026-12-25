//! A reader and writer of tar archives in memory, for `ztcl::cloud` and
//! `ztcl::fetch`.
//!
//! `pack` writes the POSIX ustar form. Each entry gets a header block,
//! then its data blocks, and the archive ends with two zero blocks. A
//! path of at most 100 bytes goes in the name field. A longer path is
//! split at a slash into the prefix and name fields.
//!
//! `unpack` reads hostile bytes. It checks the checksum, the bounds of
//! each header and data block, the sizes against the limits, and the
//! path rules. It accepts the unsigned and the signed checksum. It
//! reads the path and size of a pax header, and the path of a GNU long
//! name. The data of a file points into the archive.
//!
//! By default `unpack` lists a link or a device in `skipped`. With
//! `Limits.strict`, the form of `ztcl::fetch extract`, a symbolic link is
//! an entry with its target. A hard link is a file with the data of the
//! earlier file that it names, and these bytes count in the limit again.
//! Each other kind of entry is an error, and so is a header form that
//! changes the data of a file, such as a sparse file. The caller checks
//! the targets of the symbolic links (`linkInside`).
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Entry = struct {
    path: []const u8,
    kind: enum { file, dir, link },
    exec: bool = false,
    data: []const u8 = "",
    /// The target of a symbolic link, as the archive has it.
    target: []const u8 = "",
};

pub const Limits = struct {
    max_bytes: u64 = 256 << 20,
    max_entries: u32 = 100_000,
    /// Links are entries, and each kind of entry that is no file, folder,
    /// or link is `error.BadKind`.
    strict: bool = false,
    /// Gets the name of the entry of an error of `strict`, in memory of
    /// the allocator that the caller frees.
    refused: ?*[]const u8 = null,
};

pub const Result = struct {
    entries: []Entry,
    skipped: [][]const u8,
};

const block_len = 512;
const max_path = 255;
const max_name = 100;
/// The longest path of `strict`: no host opens a longer one.
const strict_path = 4096;
const max_prefix = 155;

const Split = struct { prefix: []const u8, name: []const u8 };

fn pathValid(p: []const u8) bool {
    if (p.len == 0) return false;
    if (p[0] == '/') return false;
    var i: usize = 0;
    while (i < p.len) {
        const start = i;
        while (i < p.len and p[i] != '/') i += 1;
        const part = p[start..i];
        if (part.len == 0) return false;
        if (std.mem.eql(u8, part, ".") or std.mem.eql(u8, part, "..")) return false;
        for (part) |c| {
            if (c == 0 or c == '\\') return false;
        }
        if (i < p.len) i += 1;
    }
    return true;
}

fn splitPath(p: []const u8) ?Split {
    if (p.len <= max_name) return .{ .prefix = "", .name = p };
    if (p.len > max_path) return null;
    var i = @min(p.len - 1, max_prefix);
    while (true) {
        if (p[i] == '/') {
            const name = p[i + 1 ..];
            if (name.len > max_name) return null;
            return .{ .prefix = p[0..i], .name = name };
        }
        if (i == 0) return null;
        i -= 1;
    }
}

fn putOctal(dst: []u8, value: u64) void {
    std.debug.assert(value < (@as(u64, 1) << @intCast(dst.len * 3)));
    var v = value;
    var i = dst.len;
    while (i > 0) {
        i -= 1;
        dst[i] = @as(u8, @intCast(v & 7)) + '0';
        v >>= 3;
    }
}

fn header(name: []const u8, prefix: []const u8, mode: u64, size: u64, kind: @FieldType(Entry, "kind")) [block_len]u8 {
    var h: [block_len]u8 = @splat(0);
    @memcpy(h[0..name.len], name);
    putOctal(h[100..107], mode);
    putOctal(h[108..115], 0);
    putOctal(h[116..123], 0);
    putOctal(h[124..135], size);
    putOctal(h[136..147], 0);
    @memset(h[148..156], ' ');
    h[156] = if (kind == .dir) '5' else '0';
    @memcpy(h[257..263], "ustar\x00");
    @memcpy(h[263..265], "00");
    @memcpy(h[345..][0..prefix.len], prefix);
    var sum: u64 = 0;
    for (h) |b| sum += b;
    putOctal(h[148..154], sum);
    h[154] = 0;
    h[155] = ' ';
    return h;
}

/// True when the symbolic link at `path` with `target` stays below the
/// folder of the archive. The target is relative. Its `..` parts come
/// first, and there are at most as many as the link has folders above it.
/// A `..` after a name is false: the name can be a link itself, and its
/// parent is then another folder than the text shows.
pub fn linkInside(path: []const u8, target: []const u8) bool {
    if (target.len == 0 or target[0] == '/') return false;
    for (target) |c| if (c == 0 or c == '\\') return false;
    var up = std.mem.countScalar(u8, path, '/');
    var named = false;
    var parts = std.mem.splitScalar(u8, target, '/');
    while (parts.next()) |p| {
        if (p.len == 0 or std.mem.eql(u8, p, ".")) continue;
        if (!std.mem.eql(u8, p, "..")) {
            named = true;
            continue;
        }
        if (named or up == 0) return false;
        up -= 1;
    }
    return true;
}

pub fn pack(a: Allocator, entries: []const Entry, lim: Limits) error{ OutOfMemory, TooLarge, BadPath }![]u8 {
    if (@as(u64, entries.len) > lim.max_entries) return error.TooLarge;
    var total: u64 = block_len * 2;
    var file_bytes: u64 = 0;
    for (entries) |e| {
        if (!pathValid(e.path) or e.kind == .link) return error.BadPath;
        const data_len: u64 = if (e.kind == .file) e.data.len else 0;
        if (data_len >= (@as(u64, 1) << 33)) return error.TooLarge;
        if (data_len > lim.max_bytes or file_bytes > lim.max_bytes - data_len) return error.TooLarge;
        file_bytes += data_len;
        const slash: usize = if (e.kind == .dir) 1 else 0;
        if (e.path.len + slash > max_path) return error.BadPath;
        const padded = (data_len + block_len - 1) / block_len * block_len;
        total = std.math.add(u64, total, block_len + padded) catch return error.TooLarge;
    }
    const len = std.math.cast(usize, total) orelse return error.TooLarge;
    const out = try a.alloc(u8, len);
    errdefer a.free(out);
    @memset(out, 0);
    var at: usize = 0;
    for (entries) |e| {
        var path_buf: [max_path + 1]u8 = undefined;
        @memcpy(path_buf[0..e.path.len], e.path);
        var path_len = e.path.len;
        if (e.kind == .dir) {
            path_buf[path_len] = '/';
            path_len += 1;
        }
        const archive_path = path_buf[0..path_len];
        const sp = splitPath(archive_path) orelse return error.BadPath;
        const mode: u64 = if (e.kind == .dir or e.exec) 0o755 else 0o644;
        const data_len: usize = if (e.kind == .file) e.data.len else 0;
        const h = header(sp.name, sp.prefix, mode, data_len, e.kind);
        @memcpy(out[at..][0..block_len], &h);
        at += block_len;
        if (data_len != 0) {
            @memcpy(out[at..][0..data_len], e.data);
            at += data_len;
            const padded = (data_len + block_len - 1) / block_len * block_len;
            at += padded - data_len;
        }
    }
    std.debug.assert(at + block_len * 2 == out.len);
    return out;
}

fn field(p: []const u8) []const u8 {
    const end = std.mem.findScalar(u8, p, 0) orelse p.len;
    return p[0..end];
}

fn octal(p: []const u8) error{Corrupt}!u64 {
    var i: usize = 0;
    while (i < p.len and (p[i] == ' ' or p[i] == '0')) i += 1;
    var end = p.len;
    while (end > i and (p[end - 1] == ' ' or p[end - 1] == 0)) end -= 1;
    var value: u64 = 0;
    while (i < end) : (i += 1) {
        const c = p[i];
        if (c < '0' or c > '7') return error.Corrupt;
        value = value * 8 + (c - '0');
    }
    return value;
}

fn sizeField(p: []const u8) error{ Corrupt, TooLarge }!u64 {
    if (p[0] & 0x80 == 0) return octal(p);
    var value: u64 = p[0] & 0x7f;
    for (p[1..]) |b| {
        if (value > (std.math.maxInt(u64) >> 8)) return error.TooLarge;
        value = (value << 8) | b;
    }
    return value;
}

fn normalizePath(a: Allocator, raw: []const u8) error{ OutOfMemory, BadPath }!?[]u8 {
    if (std.mem.eql(u8, raw, "./")) return null;
    var p = raw;
    if (std.mem.startsWith(u8, p, "./")) p = p[2..];
    if (p.len != 0 and p[p.len - 1] == '/') p = p[0 .. p.len - 1];
    if (!pathValid(p)) return error.BadPath;
    return try a.dupe(u8, p);
}

const Pending = struct {
    path: ?[]u8 = null,
    size: ?u64 = null,
    /// The target of a link: `linkpath` of pax, or the entry `K` of GNU.
    link: ?[]u8 = null,
    /// A pax key of a sparse file: the data is a map and pieces.
    sparse: bool = false,

    fn clear(p: *Pending, a: Allocator) void {
        if (p.path) |s| a.free(s);
        if (p.link) |s| a.free(s);
        p.* = .{};
    }
};

fn decimal(p: []const u8) error{Corrupt}!u64 {
    if (p.len == 0) return error.Corrupt;
    var value: u64 = 0;
    for (p) |c| {
        if (c < '0' or c > '9') return error.Corrupt;
        const d: u64 = c - '0';
        if (value > (std.math.maxInt(u64) - d) / 10) return error.Corrupt;
        value = value * 10 + d;
    }
    return value;
}

fn pax(a: Allocator, data: []const u8, pending: *Pending) error{ OutOfMemory, Corrupt }!void {
    var at: usize = 0;
    while (at < data.len) {
        var sp = at;
        while (sp < data.len and data[sp] != ' ') : (sp += 1) {
            if (data[sp] < '0' or data[sp] > '9') return error.Corrupt;
        }
        if (sp == at or sp == data.len) return error.Corrupt;
        const len = decimal(data[at..sp]) catch return error.Corrupt;
        if (len < sp - at + 3 or len > data.len - at) return error.Corrupt;
        const end = at + @as(usize, @intCast(len));
        if (data[end - 1] != '\n') return error.Corrupt;
        const body = data[sp + 1 .. end - 1];
        const eq = std.mem.findScalar(u8, body, '=') orelse return error.Corrupt;
        const key = body[0..eq];
        const value = body[eq + 1 ..];
        if (std.mem.eql(u8, key, "path")) {
            const copy = try a.dupe(u8, value);
            if (pending.path) |old| a.free(old);
            pending.path = copy;
        } else if (std.mem.eql(u8, key, "linkpath")) {
            const copy = try a.dupe(u8, value);
            if (pending.link) |old| a.free(old);
            pending.link = copy;
        } else if (std.mem.eql(u8, key, "size")) {
            pending.size = decimal(value) catch return error.Corrupt;
        } else if (std.mem.startsWith(u8, key, "GNU.sparse.")) {
            pending.sparse = true;
        }
        at = end;
    }
}

fn freeEntry(a: Allocator, e: Entry) void {
    a.free(e.path);
    if (e.kind == .link) a.free(e.target);
}

/// Keeps the name of the entry of an error for the caller.
fn refuse(a: Allocator, lim: Limits, name: []const u8) error{OutOfMemory}!void {
    if (lim.refused) |r| r.* = try a.dupe(u8, name);
}

fn putEntry(a: Allocator, entries: *std.ArrayList(Entry), index: *std.StringHashMapUnmanaged(usize), e: Entry) !void {
    const gop = try index.getOrPut(a, e.path);
    if (gop.found_existing) {
        const i = gop.value_ptr.*;
        freeEntry(a, entries.items[i]);
        entries.items[i] = e;
        gop.key_ptr.* = e.path;
        return;
    }
    entries.append(a, e) catch |err| {
        _ = index.remove(e.path);
        return err;
    };
    gop.value_ptr.* = entries.items.len - 1;
}

fn checksumOk(h: *const [block_len]u8) bool {
    const stored = octal(h[148..156]) catch return false;
    var unsigned: u64 = 0;
    var signed: i64 = 0;
    for (h, 0..) |b, i| {
        const v: u8 = if (i >= 148 and i < 156) ' ' else b;
        unsigned += v;
        signed += @as(i8, @bitCast(v));
    }
    if (stored == unsigned) return true;
    return signed >= 0 and stored == @as(u64, @intCast(signed));
}

fn zeroBlock(h: *const [block_len]u8) bool {
    for (h) |b| {
        if (b != 0) return false;
    }
    return true;
}

fn headerPath(h: *const [block_len]u8, scratch: []u8) []const u8 {
    const name = field(h[0..100]);
    // Only the ustar form has a prefix field. The old GNU form keeps
    // other fields in these bytes.
    const prefix = if (std.mem.eql(u8, h[257..263], "ustar\x00")) field(h[345..500]) else "";
    if (prefix.len == 0) return name;
    @memcpy(scratch[0..prefix.len], prefix);
    scratch[prefix.len] = '/';
    @memcpy(scratch[prefix.len + 1 ..][0..name.len], name);
    return scratch[0 .. prefix.len + 1 + name.len];
}

pub fn unpack(a: Allocator, tar: []const u8, lim: Limits) error{ OutOfMemory, TooLarge, BadPath, Corrupt, BadKind }!Result {
    var entries: std.ArrayList(Entry) = .empty;
    errdefer {
        for (entries.items) |e| freeEntry(a, e);
        entries.deinit(a);
    }
    var skipped: std.ArrayList([]const u8) = .empty;
    errdefer {
        for (skipped.items) |p| a.free(p);
        skipped.deinit(a);
    }
    var index: std.StringHashMapUnmanaged(usize) = .empty;
    errdefer index.deinit(a);
    var pending: Pending = .{};
    errdefer pending.clear(a);
    var count: u64 = 0;
    var total: u64 = 0;
    var at: usize = 0;
    while (true) {
        if (at + block_len > tar.len) return error.Corrupt;
        const h: *const [block_len]u8 = tar[at..][0..block_len];
        if (zeroBlock(h)) {
            if (at + block_len == tar.len) break;
            if (at + block_len * 2 > tar.len) return error.Corrupt;
            if (zeroBlock(tar[at + block_len ..][0..block_len])) break;
            at += block_len;
            continue;
        }
        if (!checksumOk(h)) return error.Corrupt;
        const typeflag = h[156];
        const header_size = try sizeField(h[124..136]);
        if (header_size > lim.max_bytes) return error.TooLarge;
        const metadata = typeflag == 'x' or typeflag == 'g' or typeflag == 'L' or (lim.strict and typeflag == 'K');
        const size = if (!metadata and pending.size != null) pending.size.? else header_size;
        if (size > lim.max_bytes or total > lim.max_bytes - size) return error.TooLarge;
        total += size;
        const data_at = at + block_len;
        if (size > tar.len - data_at) return error.Corrupt;
        const data_len: usize = @intCast(size);
        const padded = (data_len + block_len - 1) / block_len * block_len;
        if (padded > tar.len - data_at) return error.Corrupt;
        const data = tar[data_at..][0..data_len];
        at = data_at + padded;
        if (metadata) {
            switch (typeflag) {
                'x' => {
                    try pax(a, data, &pending);
                    if (pending.size) |s| {
                        if (s > lim.max_bytes) return error.TooLarge;
                    }
                },
                'L' => {
                    const end = std.mem.findScalar(u8, data, 0) orelse data.len;
                    const copy = try a.dupe(u8, data[0..end]);
                    if (pending.path) |old| a.free(old);
                    pending.path = copy;
                },
                'K' => {
                    const end = std.mem.findScalar(u8, data, 0) orelse data.len;
                    const copy = try a.dupe(u8, data[0..end]);
                    if (pending.link) |old| a.free(old);
                    pending.link = copy;
                },
                // A global header can have a comment. A path, a size, or a
                // link of it is for each entry after it, and readers of tar
                // do not agree on that: it is an error.
                'g' => if (lim.strict) {
                    var all: Pending = .{};
                    defer all.clear(a);
                    try pax(a, data, &all);
                    if (all.path != null or all.size != null or all.link != null or all.sparse) return error.Corrupt;
                },
                else => {},
            }
            continue;
        }
        if (count == lim.max_entries) return error.TooLarge;
        count += 1;
        var scratch: [max_prefix + 1 + max_name]u8 = undefined;
        const raw = pending.path orelse headerPath(h, &scratch);
        if (lim.strict and raw.len > strict_path) {
            try refuse(a, lim, raw[0..60]);
            return error.BadPath;
        }
        const path = (normalizePath(a, raw) catch |err| {
            if (err == error.BadPath) try refuse(a, lim, raw);
            return err;
        }) orelse {
            pending.clear(a);
            continue;
        };
        const target: []u8 = blk: {
            errdefer a.free(path);
            if (lim.strict and pending.sparse) {
                try refuse(a, lim, path);
                return error.BadKind;
            }
            if (!lim.strict or (typeflag != '1' and typeflag != '2')) break :blk &.{};
            break :blk try a.dupe(u8, pending.link orelse field(h[157..257]));
        };
        pending.clear(a);
        if (lim.strict and typeflag == '2') {
            putEntry(a, &entries, &index, .{ .path = path, .kind = .link, .target = target }) catch |err| {
                a.free(path);
                a.free(target);
                return err;
            };
            continue;
        }
        if (lim.strict and typeflag == '1') {
            errdefer a.free(path);
            defer a.free(target);
            const to = (normalizePath(a, target) catch |err| {
                if (err == error.BadPath) try refuse(a, lim, path);
                return err;
            }) orelse "";
            defer a.free(to);
            const i = index.get(to) orelse {
                try refuse(a, lim, path);
                return error.BadPath;
            };
            const old = entries.items[i];
            if (old.kind != .file) {
                try refuse(a, lim, path);
                return error.BadPath;
            }
            if (total > lim.max_bytes - old.data.len) return error.TooLarge;
            total += old.data.len;
            try putEntry(a, &entries, &index, .{ .path = path, .kind = .file, .exec = old.exec, .data = old.data });
            continue;
        }
        if (typeflag == '5') {
            putEntry(a, &entries, &index, .{ .path = path, .kind = .dir }) catch |err| {
                a.free(path);
                return err;
            };
            continue;
        }
        if (typeflag == 0 or typeflag == '0' or (lim.strict and typeflag == '7')) {
            const mode = octal(h[100..108]) catch |err| {
                a.free(path);
                return err;
            };
            const e: Entry = .{
                .path = path,
                .kind = .file,
                .exec = mode & 0o111 != 0,
                .data = data,
            };
            putEntry(a, &entries, &index, e) catch |err| {
                a.free(path);
                return err;
            };
            continue;
        }
        if (lim.strict) {
            defer a.free(path);
            try refuse(a, lim, path);
            return error.BadKind;
        }
        skipped.append(a, path) catch |err| {
            a.free(path);
            return err;
        };
    }
    index.deinit(a);
    index = .empty;
    pending.clear(a);
    const out_entries = try entries.toOwnedSlice(a);
    errdefer {
        for (out_entries) |e| freeEntry(a, e);
        a.free(out_entries);
    }
    const out_skipped = try skipped.toOwnedSlice(a);
    return .{ .entries = out_entries, .skipped = out_skipped };
}

const testing = std.testing;

fn freeResult(a: Allocator, r: Result) void {
    for (r.entries) |e| freeEntry(a, e);
    a.free(r.entries);
    for (r.skipped) |p| a.free(p);
    a.free(r.skipped);
}

fn expectEntries(want: []const Entry, got: []const Entry) !void {
    try testing.expectEqual(want.len, got.len);
    for (want, got) |w, g| {
        try testing.expectEqualStrings(w.path, g.path);
        try testing.expectEqual(@backingInt(w.kind), @backingInt(g.kind));
        try testing.expectEqual(w.exec, g.exec);
        try testing.expectEqualStrings(w.data, g.data);
    }
}

fn fixChecksum(h: *[block_len]u8) void {
    @memset(h[148..156], ' ');
    var sum: u64 = 0;
    for (h) |b| sum += b;
    putOctal(h[148..154], sum);
    h[154] = 0;
    h[155] = ' ';
}

fn appendHeader(list: *std.ArrayList(u8), a: Allocator, h: *const [block_len]u8, data: []const u8) !void {
    try list.appendSlice(a, h);
    try list.appendSlice(a, data);
    const pad = (block_len - data.len % block_len) % block_len;
    try list.appendNTimes(a, 0, pad);
}

fn finishArchive(list: *std.ArrayList(u8), a: Allocator) ![]u8 {
    try list.appendNTimes(a, 0, block_len * 2);
    return list.toOwnedSlice(a);
}

fn oneEntryArchive(a: Allocator, name: []const u8, typeflag: u8) ![]u8 {
    var list: std.ArrayList(u8) = .empty;
    errdefer list.deinit(a);
    var h = header(name, "", 0o644, 0, .file);
    h[156] = typeflag;
    fixChecksum(&h);
    try appendHeader(&list, a, &h, "");
    return finishArchive(&list, a);
}

fn testArchive(a: Allocator) ![]u8 {
    const entries = [_]Entry{
        .{ .path = "a", .kind = .dir },
        .{ .path = "a/b.txt", .kind = .file, .data = "hi" },
        .{ .path = "run.sh", .kind = .file, .exec = true, .data = "#!/bin/sh\n" },
    };
    return pack(a, &entries, .{});
}

fn testRoundTrip(a: Allocator) !void {
    const entries = [_]Entry{
        .{ .path = "a", .kind = .dir },
        .{ .path = "a/b.txt", .kind = .file, .data = "hi" },
        .{ .path = "run.sh", .kind = .file, .exec = true, .data = "#!/bin/sh\n" },
    };
    const tar = try pack(a, &entries, .{});
    defer a.free(tar);
    const r = try unpack(a, tar, .{});
    defer freeResult(a, r);
    try expectEntries(&entries, r.entries);
    try testing.expectEqual(@as(usize, 0), r.skipped.len);
}

test "pack and unpack round trip" {
    try testing.checkAllAllocationFailures(testing.allocator, testRoundTrip, .{});
}

test "the archive has whole blocks, two zero blocks, and ustar fields" {
    const a = testing.allocator;
    const tar = try testArchive(a);
    defer a.free(tar);
    try testing.expectEqual(@as(usize, 0), tar.len % block_len);
    for (tar[tar.len - block_len * 2 ..]) |b| try testing.expectEqual(@as(u8, 0), b);
    const h: *const [block_len]u8 = tar[block_len..][0..block_len];
    try testing.expectEqualStrings("a/b.txt", field(h[0..100]));
    try testing.expectEqualStrings("0000644", h[100..107]);
    try testing.expectEqual(@as(u8, 0), h[107]);
    try testing.expectEqualStrings("00000000002", h[124..135]);
    try testing.expect(checksumOk(h));
}

test "a long path splits into the prefix, and a path that cannot split fails" {
    const a = testing.allocator;
    var p150: [150]u8 = undefined;
    @memset(p150[0..60], 'a');
    p150[60] = '/';
    @memset(p150[61..], 'b');
    const entries = [_]Entry{.{ .path = &p150, .kind = .file, .data = "x" }};
    const tar = try pack(a, &entries, .{});
    defer a.free(tar);
    const r = try unpack(a, tar, .{});
    defer freeResult(a, r);
    try expectEntries(&entries, r.entries);
    const p256: [256]u8 = @splat('c');
    try testing.expectError(error.BadPath, pack(a, &.{.{ .path = &p256, .kind = .file }}, .{}));
    var last101: [103]u8 = undefined;
    @memcpy(last101[0..2], "a/");
    @memset(last101[2..], 'd');
    try testing.expectError(error.BadPath, pack(a, &.{.{ .path = &last101, .kind = .file }}, .{}));
}

test "a symlink is skipped and the other entries stay" {
    const a = testing.allocator;
    const entries = [_]Entry{
        .{ .path = "a", .kind = .dir },
        .{ .path = "a/b.txt", .kind = .file, .data = "hi" },
        .{ .path = "a/link", .kind = .file },
    };
    const tar = try pack(a, &entries, .{});
    defer a.free(tar);
    const link_header: *[block_len]u8 = tar[block_len * 3 ..][0..block_len];
    link_header[156] = '2';
    fixChecksum(link_header);
    const r = try unpack(a, tar, .{});
    defer freeResult(a, r);
    try testing.expectEqual(@as(usize, 2), r.entries.len);
    try testing.expectEqualStrings("a", r.entries[0].path);
    try testing.expectEqualStrings("a/b.txt", r.entries[1].path);
    try testing.expectEqual(@as(usize, 1), r.skipped.len);
    try testing.expectEqualStrings("a/link", r.skipped[0]);
}

test "a bad path fails the whole archive" {
    const a = testing.allocator;
    const bad = [_][]const u8{ "/etc/x", "../x", "a/../../x", "a//b", "a\\b" };
    for (bad) |p| {
        const tar = try oneEntryArchive(a, p, '0');
        defer a.free(tar);
        try testing.expectError(error.BadPath, unpack(a, tar, .{}));
    }
}

fn paxRecord(a: Allocator, key: []const u8, value: []const u8) ![]u8 {
    const base = key.len + value.len + 3;
    var digits: usize = 1;
    while (true) : (digits += 1) {
        if (decimalDigits(base + digits) == digits) break;
    }
    const text = try std.fmt.allocPrint(a, "{d} {s}={s}\n", .{ base + digits, key, value });
    std.debug.assert(text.len == base + digits);
    return text;
}

fn decimalDigits(v: usize) usize {
    var n: usize = 1;
    var x = v;
    while (x >= 10) : (x /= 10) n += 1;
    return n;
}

fn testPaxAndLongName(a: Allocator) !void {
    const long = comptime blk: {
        var b: [15 + 100 + 4]u8 = undefined;
        @memcpy(b[0..15], "deep/very/long/");
        @memset(b[15..115], 'n');
        @memcpy(b[115..], ".txt");
        break :blk b;
    };
    const path_record = try paxRecord(a, "path", &long);
    defer a.free(path_record);
    const size_record = try paxRecord(a, "size", "2");
    defer a.free(size_record);
    const pax_data = try std.mem.concat(a, u8, &.{ path_record, size_record });
    defer a.free(pax_data);
    var list: std.ArrayList(u8) = .empty;
    errdefer list.deinit(a);
    var x = header("PaxHeader", "", 0o644, pax_data.len, .file);
    x[156] = 'x';
    fixChecksum(&x);
    try appendHeader(&list, a, &x, pax_data);
    var f = header("short", "", 0o644, 0, .file);
    fixChecksum(&f);
    try appendHeader(&list, a, &f, "hi");
    const tar = try finishArchive(&list, a);
    defer a.free(tar);
    const r = try unpack(a, tar, .{});
    defer freeResult(a, r);
    try testing.expectEqual(@as(usize, 1), r.entries.len);
    try testing.expectEqualStrings(&long, r.entries[0].path);
    try testing.expectEqualStrings("hi", r.entries[0].data);

    const gnu = "gnu/long/name.txt";
    var list2: std.ArrayList(u8) = .empty;
    errdefer list2.deinit(a);
    var l = header("ignored", "", 0o644, gnu.len + 1, .file);
    l[156] = 'L';
    fixChecksum(&l);
    try appendHeader(&list2, a, &l, gnu ++ "\x00");
    var f2 = header("short", "", 0o644, 0, .file);
    fixChecksum(&f2);
    try appendHeader(&list2, a, &f2, "");
    const tar2 = try finishArchive(&list2, a);
    defer a.free(tar2);
    const r2 = try unpack(a, tar2, .{});
    defer freeResult(a, r2);
    try testing.expectEqual(@as(usize, 1), r2.entries.len);
    try testing.expectEqualStrings(gnu, r2.entries[0].path);
}

test "pax path and size and a GNU long name" {
    try testing.checkAllAllocationFailures(testing.allocator, testPaxAndLongName, .{});
}

test "a bad checksum and a truncated header or file are corrupt" {
    const a = testing.allocator;
    const entries = [_]Entry{.{ .path = "a", .kind = .file, .data = "hello" }};
    const tar = try pack(a, &entries, .{});
    defer a.free(tar);
    const bad = try a.dupe(u8, tar);
    defer a.free(bad);
    bad[0] ^= 1;
    try testing.expectError(error.Corrupt, unpack(a, bad, .{}));
    try testing.expectError(error.Corrupt, unpack(a, tar[0..100], .{}));
    try testing.expectError(error.Corrupt, unpack(a, tar[0 .. block_len + 2], .{}));
    try testing.expectError(error.Corrupt, unpack(a, tar[0 .. block_len + 5], .{}));
}

test "the byte and entry limits are checked before the data is kept" {
    const a = testing.allocator;
    const lim = Limits{ .max_bytes = 10 };
    const data = "12345678901";
    try testing.expectError(error.TooLarge, pack(a, &.{.{ .path = "a", .kind = .file, .data = data }}, lim));
    const tar = try pack(a, &.{.{ .path = "a", .kind = .file, .data = data }}, .{});
    defer a.free(tar);
    try testing.expectError(error.TooLarge, unpack(a, tar, lim));
    var h = header("big", "", 0o644, 0, .file);
    h[124] = 0x80;
    @memset(h[125..136], 0);
    h[130] = 1;
    fixChecksum(&h);
    var list: std.ArrayList(u8) = .empty;
    defer list.deinit(a);
    try appendHeader(&list, a, &h, "");
    const big = try finishArchive(&list, a);
    defer a.free(big);
    try testing.expectError(error.TooLarge, unpack(a, big, .{}));
}

test "every prefix of an archive gives a result or an error" {
    const a = testing.allocator;
    const tar = try testArchive(a);
    defer a.free(tar);
    var i: usize = 0;
    while (i <= tar.len) : (i += 1) {
        if (unpack(a, tar[0..i], .{})) |r| {
            freeResult(a, r);
        } else |_| {}
    }
}

test "the last of two entries with one path wins" {
    const a = testing.allocator;
    const entries = [_]Entry{
        .{ .path = "a", .kind = .file, .data = "one" },
        .{ .path = "a", .kind = .file, .data = "two" },
    };
    const tar = try pack(a, &entries, .{});
    defer a.free(tar);
    const r = try unpack(a, tar, .{});
    defer freeResult(a, r);
    try testing.expectEqual(@as(usize, 1), r.entries.len);
    try testing.expectEqualStrings("a", r.entries[0].path);
    try testing.expectEqualStrings("two", r.entries[0].data);
}

test "GNU tar lists the three paths when tar exists" {
    const a = testing.allocator;
    const tar = try testArchive(a);
    defer a.free(tar);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "a.tar", .data = tar });
    var buf: [4096]u8 = undefined;
    const n = try tmp.dir.realPath(testing.io, &buf);
    const r = std.process.run(a, testing.io, .{
        .argv = &.{ "tar", "-tf", "a.tar" },
        .cwd = .{ .path = buf[0..n] },
    }) catch |err| switch (err) {
        error.FileNotFound => return error.SkipZigTest,
        else => return err,
    };
    defer a.free(r.stdout);
    defer a.free(r.stderr);
    try testing.expect(r.term.success());
    const want = [_][]const u8{ "a/", "a/b.txt", "run.sh" };
    var lines = std.mem.splitScalar(u8, r.stdout, '\n');
    var count: usize = 0;
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        try testing.expect(count < want.len);
        try testing.expectEqualStrings(want[count], line);
        count += 1;
    }
    try testing.expectEqual(want.len, count);
}

test {
    _ = @import("tarball_fuzz.zig");
}

test "a GNU header uses no prefix" {
    const a = testing.allocator;
    var h = header("f", "", 0o644, 0, .file);
    @memcpy(h[257..265], "ustar  \x00");
    @memcpy(h[345..348], "zzz");
    fixChecksum(&h);
    var list: std.ArrayList(u8) = .empty;
    defer list.deinit(a);
    try appendHeader(&list, a, &h, "");
    const tar = try finishArchive(&list, a);
    defer a.free(tar);
    const r = try unpack(a, tar, .{});
    defer freeResult(a, r);
    try testing.expectEqual(@as(usize, 1), r.entries.len);
    try testing.expectEqualStrings("f", r.entries[0].path);
}

test "strict: a link has its target, a hard link has the data, and a device is an error" {
    const a = testing.allocator;
    const entries = [_]Entry{
        .{ .path = "d/f", .kind = .file, .exec = true, .data = "hello" },
        .{ .path = "d/s", .kind = .file },
        .{ .path = "h", .kind = .file },
    };
    const tar = try pack(a, &entries, .{});
    defer a.free(tar);
    const s: *[block_len]u8 = tar[block_len * 2 ..][0..block_len];
    s[156] = '2';
    @memcpy(s[157..160], "f/x");
    fixChecksum(s);
    const h: *[block_len]u8 = tar[block_len * 3 ..][0..block_len];
    h[156] = '1';
    @memcpy(h[157..160], "d/f");
    fixChecksum(h);
    const r = try unpack(a, tar, .{ .strict = true, .max_bytes = 10 });
    defer freeResult(a, r);
    try expectEntries(&.{
        entries[0],
        .{ .path = "d/s", .kind = .link },
        .{ .path = "h", .kind = .file, .exec = true, .data = "hello" },
    }, r.entries);
    try testing.expectEqualStrings("f/x", r.entries[1].target);
    // The copy of a hard link counts in the limit.
    try testing.expectError(error.TooLarge, unpack(a, tar, .{ .strict = true, .max_bytes = 9 }));
    // The hard link names a link, a file that is not there, or `..`.
    for ([_][]const u8{ "d/s", "d/g", "../" }) |to| {
        @memcpy(h[157..160], to);
        fixChecksum(h);
        var name: []const u8 = "";
        try testing.expectError(error.BadPath, unpack(a, tar, .{ .strict = true, .refused = &name }));
        defer a.free(name);
        try testing.expectEqualStrings("h", name);
    }
    for ("346SDMVA") |kind| {
        h[156] = kind;
        fixChecksum(h);
        var name: []const u8 = "";
        try testing.expectError(error.BadKind, unpack(a, tar, .{ .strict = true, .refused = &name }));
        defer a.free(name);
        try testing.expectEqualStrings("h", name);
    }
}

test "strict: a global header with a path and a sparse file are errors" {
    const a = testing.allocator;
    const Case = struct { kind: u8, key: []const u8, want: ?anyerror };
    for ([_]Case{
        .{ .kind = 'g', .key = "comment", .want = null },
        .{ .kind = 'g', .key = "path", .want = error.Corrupt },
        .{ .kind = 'g', .key = "linkpath", .want = error.Corrupt },
        .{ .kind = 'x', .key = "GNU.sparse.major", .want = error.BadKind },
    }) |c| {
        const rec = try paxRecord(a, c.key, "1");
        defer a.free(rec);
        var list: std.ArrayList(u8) = .empty;
        defer list.deinit(a);
        var x = header("x", "", 0o644, rec.len, .file);
        x[156] = c.kind;
        fixChecksum(&x);
        try appendHeader(&list, a, &x, rec);
        var f = header("f", "", 0o644, 2, .file);
        fixChecksum(&f);
        try appendHeader(&list, a, &f, "hi");
        const tar = try finishArchive(&list, a);
        defer a.free(tar);
        if (unpack(a, tar, .{ .strict = true })) |r| {
            defer freeResult(a, r);
            try testing.expect(c.want == null);
        } else |e| try testing.expectEqual(c.want, @as(?anyerror, e));
    }
}

test "linkInside: a target stays below the folder of the archive" {
    for ([_][2][]const u8{ .{ "a", "b" }, .{ "a/b/c", "../../x/y" }, .{ "a/b", ".." }, .{ "a", "." }, .{ "a/b", "./../c" } }) |c|
        try testing.expect(linkInside(c[0], c[1]));
    for ([_][2][]const u8{ .{ "a", "/etc/passwd" }, .{ "a", ".." }, .{ "a/b", "../../x" }, .{ "a/b", "c/.." }, .{ "a/b/c", "../x/../../.." }, .{ "a", "" }, .{ "a", "b\\c" } }) |c|
        try testing.expect(!linkInside(c[0], c[1]));
}
