//! A reader of zip archives in memory, for the mounts of `vfs.zig`.
//!
//! `Archive.parse` finds the end of central directory record in the
//! last 65,557 bytes, follows the zip64 locator when a field is full,
//! and reads each central header. The offsets of an archive can be
//! relative to an earlier start, as in a zip after a program binary.
//! The start is the position of the central directory minus its
//! recorded offset. Each entry gets its data range from its local
//! header. The parse checks each range against the archive, sorts the
//! ranges, and refuses two that overlap, so one byte belongs to at most
//! one entry. Names are checked: no leading `/`, no `\`, no NUL, no
//! `.` or `..` part, and no name twice.
//!
//! Entries are stored (method 0) or deflate (method 8). A stored entry
//! is a slice of the archive. `extract` decompresses a deflate entry
//! with `inflate.zig` into a buffer of the size in the central header,
//! gives an error for more or less output, and checks the CRC-32.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Error = error{ NotZip, BadArchive, Encrypted, BadMethod, BadName, Duplicate, BadData, NoPassword, BadPassword, BadCrc, BadInflate } || Allocator.Error;

pub const Method = enum(u16) { stored = 0, deflate = 8, _ };

pub const Entry = struct {
    /// The name with no trailing `/`.
    name: []const u8,
    dir: bool,
    method: Method,
    size: u64,
    csize: u64,
    crc: u32,
    /// The local header has another CRC than the central folder.
    crc_mismatch: bool = false,
    /// The local header gives a size of 0xFFFFFFFF, the mark of zip64,
    /// which Tcl does not read (bug-6ed3447a7e of zipfs.test).
    size64: bool = false,
    /// Seconds since 1970 (UTC).
    mtime: i64,
    /// The DOS date and time of the header, read as UTC: Tcl reads it
    /// as local time and has no use for the extra field of Unix time.
    dos: i64 = 0,
    /// The offset of the data in the archive.
    data: u64,
    /// The offset of the local header in the archive.
    header: u64,
    /// The data has the traditional encryption of PKWARE: 12 bytes of
    /// header, then the data, each byte through the keys.
    encrypted: bool = false,
    /// The last byte of the encryption header: the high byte of the CRC,
    /// or of the DOS time when the sizes follow the data (flag 8).
    check: u8 = 0,
};

/// The keys of the traditional encryption of PKWARE (APPNOTE.TXT 6.1).
const Keys = struct {
    k: [3]u32 = .{ 0x12345678, 0x23456789, 0x34567890 },

    const table = blk: {
        @setEvalBranchQuota(10000);
        var t: [256]u32 = undefined;
        for (0..256) |i| {
            var c: u32 = @intCast(i);
            for (0..8) |_| c = if (c & 1 != 0) 0xedb88320 ^ (c >> 1) else c >> 1;
            t[i] = c;
        }
        break :blk t;
    };

    fn crc(c: u32, b: u8) u32 {
        return table[(c ^ b) & 0xff] ^ (c >> 8);
    }

    fn update(ks: *Keys, b: u8) void {
        ks.k[0] = crc(ks.k[0], b);
        ks.k[1] = (ks.k[1] +% (ks.k[0] & 0xff)) *% 134775813 +% 1;
        ks.k[2] = crc(ks.k[2], @intCast(ks.k[1] >> 24));
    }

    fn decrypt(ks: *Keys, c: u8) u8 {
        const t: u32 = (ks.k[2] | 2) & 0xffff;
        const d = c ^ @as(u8, @truncate((t *% (t ^ 1)) >> 8));
        ks.update(d);
        return d;
    }
};

/// The data of an encrypted entry with `password`, in a new buffer of
/// `a`, with no encryption header.
fn decrypt(a: Allocator, raw: []const u8, e: *const Entry, password: ?[]const u8) Error![]u8 {
    const pw = password orelse return error.NoPassword;
    if (raw.len < 12) return error.BadData;
    var ks: Keys = .{};
    for (pw) |b| ks.update(b);
    var last: u8 = 0;
    for (raw[0..12]) |c| last = ks.decrypt(c);
    if (last != e.check) return error.BadPassword;
    const out = try a.alloc(u8, raw.len - 12);
    for (raw[12..], out) |c, *d| d.* = ks.decrypt(c);
    return out;
}

pub const Archive = struct {
    bytes: []const u8,
    /// Sorted by name.
    entries: []Entry,
    /// The password of the encrypted entries, or null.
    password: ?[]const u8 = null,
    /// The offset of the archive in `bytes`: the bytes before it, such
    /// as a program or junk at the start.
    base: u64 = 0,

    pub fn deinit(z: *Archive, a: Allocator) void {
        a.free(z.entries);
        z.* = undefined;
    }

    /// The entry of `name`, or null.
    pub fn find(z: *const Archive, name: []const u8) ?*const Entry {
        var lo: usize = 0;
        var hi: usize = z.entries.len;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            switch (std.mem.order(u8, z.entries[mid].name, name)) {
                .eq => return &z.entries[mid],
                .lt => lo = mid + 1,
                .gt => hi = mid,
            }
        }
        return null;
    }

    /// The index of the first entry with a name at or after `name`.
    pub fn lowerBound(z: *const Archive, name: []const u8) usize {
        var lo: usize = 0;
        var hi: usize = z.entries.len;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            if (std.mem.lessThan(u8, z.entries[mid].name, name)) lo = mid + 1 else hi = mid;
        }
        return lo;
    }

    /// True when `name` is a folder: a folder entry, or a prefix
    /// `name/` of an entry. The empty name is the root.
    pub fn isDir(z: *const Archive, name: []const u8) bool {
        if (name.len == 0) return true;
        if (z.find(name)) |e| return e.dir;
        var buf: [1024]u8 = undefined;
        if (name.len + 1 > buf.len) return false;
        @memcpy(buf[0..name.len], name);
        buf[name.len] = '/';
        const p = buf[0 .. name.len + 1];
        const i = z.lowerBound(p);
        return i < z.entries.len and std.mem.startsWith(u8, z.entries[i].name, p);
    }

    /// The data of a file entry. A stored entry is a slice of the
    /// archive. A deflate entry goes in a new buffer from `a`.
    pub fn extract(z: *const Archive, a: Allocator, e: *const Entry) Error![]const u8 {
        if (e.crc_mismatch) return error.BadCrc;
        var raw = z.bytes[@intCast(e.data)..@intCast(e.data + e.csize)];
        var plain: ?[]u8 = null;
        if (e.encrypted) {
            plain = try decrypt(a, raw, e, z.password);
            raw = plain.?;
        }
        errdefer if (plain) |b| a.free(b);
        switch (e.method) {
            .stored => {
                if (e.size != raw.len) return error.BadData;
                if (std.hash.Crc32.hash(raw) != e.crc) return error.BadCrc;
                return raw;
            },
            .deflate => {
                const n = std.math.cast(usize, e.size) orelse return error.OutOfMemory;
                const out = try a.alloc(u8, n);
                errdefer a.free(out);
                const got = @import("inflate").inflate(out, raw) catch return error.BadInflate;
                if (got != n) return error.BadInflate;
                if (std.hash.Crc32.hash(out) != e.crc) return error.BadCrc;
                if (plain) |b| a.free(b);
                return out;
            },
            _ => return error.BadMethod,
        }
    }

    pub fn parse(a: Allocator, bytes: []const u8) Error!Archive {
        if (bytes.len < 22) return error.NotZip;
        const eocd = findEnd(bytes) orelse return error.NotZip;
        var count: u64 = rd16(bytes, eocd + 10);
        var cd_size: u64 = rd32(bytes, eocd + 12);
        var cd_off: u64 = rd32(bytes, eocd + 16);
        if (rd16(bytes, eocd + 4) != 0 or rd16(bytes, eocd + 6) != 0) return error.BadArchive;
        // The record of the central directory ends here.
        var cd_end: u64 = eocd;
        if (count == 0xffff or cd_size == 0xffffffff or cd_off == 0xffffffff) {
            if (eocd < 20 or rd32(bytes, eocd - 20) != 0x07064b50) return error.BadArchive;
            // A zip64 record is 56 bytes before its locator, with no
            // extensible data.
            if (eocd < 20 + 56) return error.BadArchive;
            const rec: u64 = eocd - 20 - 56;
            if (rd32(bytes, @intCast(rec)) != 0x06064b50) return error.BadArchive;
            count = rd64(bytes, @intCast(rec + 32));
            cd_size = rd64(bytes, @intCast(rec + 40));
            cd_off = rd64(bytes, @intCast(rec + 48));
            cd_end = rec;
        }
        if (cd_size > cd_end) return error.BadArchive;
        const cd_start = cd_end - cd_size;
        if (cd_off > cd_start) return error.BadArchive;
        const base = cd_start - cd_off;
        // Each central header is at least 46 bytes.
        if (count > cd_size / 46) return error.BadArchive;

        var list: std.ArrayList(Entry) = .empty;
        errdefer list.deinit(a);
        try list.ensureTotalCapacity(a, @intCast(count));
        var p: u64 = cd_start;
        var k: u64 = 0;
        while (k < count) : (k += 1) {
            if (p + 46 > cd_end) return error.BadArchive;
            const h: usize = @intCast(p);
            if (rd32(bytes, h) != 0x02014b50) return error.BadArchive;
            const flags = rd16(bytes, h + 8);
            const method: Method = @fromBackingInt(@intCast(rd16(bytes, h + 10)));
            const time = rd16(bytes, h + 12);
            const date = rd16(bytes, h + 14);
            const crc = rd32(bytes, h + 16);
            var csize: u64 = rd32(bytes, h + 20);
            var size: u64 = rd32(bytes, h + 24);
            const nlen = rd16(bytes, h + 28);
            const xlen = rd16(bytes, h + 30);
            const clen = rd16(bytes, h + 32);
            var lho: u64 = rd32(bytes, h + 42);
            const next = p + 46 + nlen + xlen + clen;
            if (next > cd_end) return error.BadArchive;
            var name = bytes[h + 46 .. h + 46 + nlen];
            const extra = bytes[h + 46 + nlen .. h + 46 + nlen + xlen];
            // Strong encryption (flag 0x40) is not the traditional kind.
            if (flags & 0x40 != 0) return error.Encrypted;
            if (method != .stored and method != .deflate) return error.BadMethod;
            var mtime = dosTime(date, time);
            // The extra fields: zip64 sizes (0x0001) and the Unix time (0x5455).
            var x: usize = 0;
            while (x + 4 <= extra.len) {
                const id = rd16(extra, x);
                const len = rd16(extra, x + 2);
                if (x + 4 + len > extra.len) return error.BadArchive;
                const f = extra[x + 4 .. x + 4 + len];
                if (id == 0x0001) {
                    var q: usize = 0;
                    if (size == 0xffffffff) {
                        if (q + 8 > f.len) return error.BadArchive;
                        size = rd64(f, q);
                        q += 8;
                    }
                    if (csize == 0xffffffff) {
                        if (q + 8 > f.len) return error.BadArchive;
                        csize = rd64(f, q);
                        q += 8;
                    }
                    if (lho == 0xffffffff) {
                        if (q + 8 > f.len) return error.BadArchive;
                        lho = rd64(f, q);
                    }
                } else if (id == 0x5455 and len >= 5 and f[0] & 1 != 0) {
                    mtime = @as(i32, @bitCast(rd32(f, 1)));
                }
                x += 4 + len;
            }
            // The sizes of zip64 have 64 bits. A larger one does not fit
            // in the integers of Tcl, or in the sum with the 12 bytes of
            // the encryption header.
            if (size > std.math.maxInt(i64) - 12) return error.BadArchive;
            // A drive letter and the slashes at the start go, as in Tcl:
            // C:/src/a.txt and /src/a.txt are src/a.txt (zipfs.test
            // zipfs-content-paths-1).
            if (name.len >= 2 and name[1] == ':' and std.ascii.isAlphabetic(name[0])) name = name[2..];
            name = std.mem.trimStart(u8, name, "/");
            const dir = name.len > 0 and name[name.len - 1] == '/';
            if (dir) name = name[0 .. name.len - 1];
            if (!goodName(name)) return error.BadName;
            // The data range from the local header.
            // The offset comes from the file: the sum must not wrap.
            const lh = std.math.add(u64, base, lho) catch return error.BadArchive;
            if (lh > bytes.len or bytes.len - lh < 30) return error.BadArchive;
            const l: usize = @intCast(lh);
            if (rd32(bytes, l) != 0x04034b50) return error.BadArchive;
            const data = lh + 30 + rd16(bytes, l + 26) + rd16(bytes, l + 28);
            if (data > bytes.len or bytes.len - data < csize) return error.BadArchive;
            const enc = flags & 1 != 0 and !dir;
            if (method == .stored and csize != (if (enc) size + 12 else size)) return error.BadData;
            const check: u8 = if (flags & 8 != 0) @intCast(time >> 8) else @intCast(crc >> 24);
            list.appendAssumeCapacity(.{ .name = name, .dir = dir, .method = method, .size = size, .csize = csize, .crc = crc, .mtime = mtime, .dos = dosTime(date, time), .data = data, .header = lh, .encrypted = enc, .check = check, .crc_mismatch = rd16(bytes, l + 6) & 8 == 0 and rd32(bytes, l + 14) != crc, .size64 = rd32(bytes, l + 18) == 0xffffffff or rd32(bytes, l + 22) == 0xffffffff });
            p = next;
        }
        const entries = try list.toOwnedSlice(a);
        errdefer a.free(entries);
        // No two data ranges overlap.
        std.mem.sort(Entry, entries, {}, byHeader);
        var i: usize = 1;
        while (i < entries.len) : (i += 1) {
            const prev = entries[i - 1];
            if (prev.data + prev.csize > entries[i].header) return error.BadArchive;
        }
        std.mem.sort(Entry, entries, {}, byName);
        i = 1;
        while (i < entries.len) : (i += 1) {
            if (std.mem.eql(u8, entries[i - 1].name, entries[i].name)) return error.Duplicate;
        }
        return .{ .bytes = bytes, .entries = entries, .base = base };
    }
};

fn byHeader(_: void, x: Entry, y: Entry) bool {
    return x.header < y.header;
}

fn byName(_: void, x: Entry, y: Entry) bool {
    return std.mem.lessThan(u8, x.name, y.name);
}

/// True for a relative name with no empty, `.`, or `..` part.
pub fn goodName(name: []const u8) bool {
    if (name.len == 0) return false;
    if (std.mem.indexOfAny(u8, name, "\\\x00") != null) return false;
    var it = std.mem.splitScalar(u8, name, '/');
    while (it.next()) |w| {
        if (w.len == 0 or std.mem.eql(u8, w, ".") or std.mem.eql(u8, w, "..")) return false;
    }
    return true;
}

/// The end record: the last signature from the end whose comment fits in
/// the bytes. Bytes after the archive, as in a file with data appended,
/// are allowed, as ZipFSFindTOC of tclZipfs.c allows them (#2383).
fn findEnd(bytes: []const u8) ?usize {
    var i = bytes.len - 22;
    while (true) : (i -= 1) {
        if (rd32(bytes, i) == 0x06054b50 and i + 22 + rd16(bytes, i + 20) <= bytes.len) return i;
        if (i == 0) return null;
    }
}

/// The error of ZipFSFindTOC of tclZipfs.c for an archive that Tcl does
/// not read, as its message and the last word of its error code, or
/// null. An archive of zip64 is not checked: Tcl does not read one, and
/// `parse` does.
pub fn tocError(bytes: []const u8) ?struct { []const u8, []const u8 } {
    const not_found = .{ "archive directory end signature not found", "END_SIG" };
    if (bytes.len < 22) return not_found;
    var e: usize = bytes.len - 22;
    while (rd32(bytes, e) != 0x06054b50) {
        if (e == 0) return not_found;
        e -= 1;
    }
    const count = rd16(bytes, e + 10);
    const cd_size: u64 = rd32(bytes, e + 12);
    const cd_off: u64 = rd32(bytes, e + 16);
    if (count == 0xffff or cd_off == 0xffffffff or cd_size == 0xffffffff) return null;
    if (count == 0) return .{ "empty archive", "EMPTY" };
    if (!(cd_off <= e and cd_size <= e - cd_off)) return .{ "archive directory truncated", "NO_DIR" };
    const base: u64 = if (e - cd_size > cd_off) e - cd_size - cd_off else 0;
    const start: usize = @intCast(e - cd_size);
    var p: usize = start;
    for (0..count) |_| {
        if (p - start + 46 > cd_size) return .{ "truncated directory", "TRUNC_DIR" };
        if (rd32(bytes, p) != 0x02014b50) return .{ "wrong header signature", "HDR_SIG" };
        const local = base + rd32(bytes, p + 42);
        if (start < 30 or local > start - 30 or rd32(bytes, @intCast(local)) != 0x04034b50) return .{ "Failed to find local header", "LCL_HDR" };
        p += 46 + @as(usize, rd16(bytes, p + 28)) + rd16(bytes, p + 30) + rd16(bytes, p + 32);
    }
    if (p - start < cd_size) return .{ "short file count", "FILE_COUNT" };
    return null;
}

/// A DOS date and time as seconds since 1970, read as UTC.
fn dosTime(date: u16, time: u16) i64 {
    const year: i64 = 1980 + @as(i64, date >> 9);
    const month: i64 = @max(1, @min(12, (date >> 5) & 15));
    const day: i64 = @max(1, date & 31);
    // Days from 1970-01-01 to the date, by the days_from_civil algorithm
    // of Howard Hinnant (docs/references/static-build.md).
    const y = if (month <= 2) year - 1 else year;
    const era = @divFloor(y, 400);
    const yoe = y - era * 400;
    const mp = @mod(month + 9, 12);
    const doy = @divFloor(153 * mp + 2, 5) + day - 1;
    const doe = yoe * 365 + @divFloor(yoe, 4) - @divFloor(yoe, 100) + doy;
    const days = era * 146097 + doe - 719468;
    return days * 86400 + @as(i64, time >> 11) * 3600 + @as(i64, (time >> 5) & 63) * 60 + @as(i64, time & 31) * 2;
}

fn rd16(b: []const u8, i: usize) u16 {
    return std.mem.readInt(u16, b[i..][0..2], .little);
}

fn rd32(b: []const u8, i: usize) u32 {
    return std.mem.readInt(u32, b[i..][0..4], .little);
}

fn rd64(b: []const u8, i: usize) u64 {
    return std.mem.readInt(u64, b[i..][0..8], .little);
}

const fixtures = [_][]const u8{
    @embedFile("testdata/zip/python-stored.zip"),
    @embedFile("testdata/zip/python-deflate.zip"),
    @embedFile("testdata/zip/python-zip64.zip"),
    @embedFile("testdata/zip/infozip.zip"),
    @embedFile("testdata/zip/7zip.zip"),
};

test "zipread: the archives of Python, Info-ZIP, and 7-Zip" {
    const a = std.testing.allocator;
    for (fixtures) |bytes| {
        var z = try Archive.parse(a, bytes);
        defer z.deinit(a);
        const u = z.find("lib/util.tcl").?;
        try std.testing.expect(!u.dir);
        const text = try z.extract(a, u);
        defer if (u.method == .deflate) a.free(text);
        try std.testing.expectEqualStrings("proc hello {} {return \"hello from zip\"}\n", text);
        const b = z.find("data/big.txt").?;
        const big = try z.extract(a, b);
        defer if (b.method == .deflate) a.free(big);
        try std.testing.expectEqual(@as(usize, 10390), big.len);
        try std.testing.expect(std.mem.startsWith(u8, big, "line 0 of the text\nline 1"));
        try std.testing.expect(z.isDir("lib"));
        try std.testing.expect(z.isDir("data"));
        try std.testing.expect(!z.isDir("lib/util.tcl"));
        try std.testing.expect(z.find("nope") == null);
        try std.testing.expectEqual(@as(u64, 0), z.find("empty.txt").?.size);
        // 2024-05-06 07:08:10 UTC, or the same time in the local zone
        // of the tool, within a day.
        try std.testing.expect(@abs(u.mtime - 1714979290) <= 86400);
    }
}

test "zipread: an archive after other bytes" {
    const a = std.testing.allocator;
    const zip = fixtures[1];
    const buf = try a.alloc(u8, zip.len + 1000);
    defer a.free(buf);
    @memset(buf[0..1000], 0x7f);
    @memcpy(buf[1000..], zip);
    var z = try Archive.parse(a, buf);
    defer z.deinit(a);
    const text = try z.extract(a, z.find("lib/util.tcl").?);
    a.free(text);
}

test "zipread: an archive before other bytes (#2383)" {
    const a = std.testing.allocator;
    const zip = fixtures[1];
    const buf = try a.alloc(u8, zip.len + 1000);
    defer a.free(buf);
    @memcpy(buf[0..zip.len], zip);
    @memset(buf[zip.len..], 0x7f);
    var z = try Archive.parse(a, buf);
    defer z.deinit(a);
    const text = try z.extract(a, z.find("lib/util.tcl").?);
    a.free(text);
}

test "zipread: a local header with another CRC" {
    const a = std.testing.allocator;
    const buf = try a.dupe(u8, fixtures[1]);
    defer a.free(buf);
    var z0 = try Archive.parse(a, buf);
    const l: usize = @intCast(z0.find("lib/util.tcl").?.header);
    z0.deinit(a);
    if (rd16(buf, l + 6) & 8 != 0) return error.SkipZigTest;
    buf[l + 14] ^= 1;
    var z = try Archive.parse(a, buf);
    defer z.deinit(a);
    try std.testing.expectError(error.BadCrc, z.extract(a, z.find("lib/util.tcl").?));
}

test "zipread: malformed archives are errors" {
    const a = std.testing.allocator;
    try std.testing.expectError(error.NotZip, Archive.parse(a, "short"));
    try std.testing.expectError(error.NotZip, Archive.parse(a, &@as([100]u8, @splat(0))));
    const zip = fixtures[1];
    // Each truncation of the archive is an error or a smaller archive.
    var n: usize = 0;
    while (n < zip.len) : (n += 1) {
        if (Archive.parse(a, zip[0..n])) |z0| {
            var z = z0;
            z.deinit(a);
        } else |_| {}
    }
    // A flip of each byte gives an error or an archive with data
    // that extract checks.
    const buf = try a.dupe(u8, zip);
    defer a.free(buf);
    for (0..buf.len) |i| {
        for ([_]u8{ 0x01, 0x80, 0xff }) |m| {
            buf[i] ^= m;
            defer buf[i] ^= m;
            var z = Archive.parse(a, buf) catch continue;
            defer z.deinit(a);
            for (z.entries) |*e| {
                if (e.dir) continue;
                if (e.size > 1 << 20) continue;
                const d = z.extract(a, e) catch continue;
                if (e.method == .deflate) a.free(d);
            }
        }
    }
}

test "zipread: bad names, encryption, and a size past the memory" {
    const a = std.testing.allocator;
    try std.testing.expect(!goodName("/etc/passwd"));
    try std.testing.expect(!goodName("a/../b"));
    try std.testing.expect(!goodName("a\\b"));
    try std.testing.expect(!goodName("a//b"));
    try std.testing.expect(goodName("a/b.tcl"));
    const zip = fixtures[1];
    const buf = try a.dupe(u8, zip);
    defer a.free(buf);
    const cd = blk: {
        var z = try Archive.parse(a, zip);
        defer z.deinit(a);
        break :blk std.mem.indexOf(u8, zip, "PK\x01\x02").?;
    };
    // Strong encryption.
    buf[cd + 8] |= 0x40;
    try std.testing.expectError(error.Encrypted, Archive.parse(a, buf));
    buf[cd + 8] &= 0xbf;
    // A size of 4 GiB for the first deflate entry: the allocation
    // fails at the limit of the allocator.
    var z = try Archive.parse(a, buf);
    defer z.deinit(a);
    var bomb = z.entries[0];
    for (z.entries) |e| if (e.method == .deflate and e.size > 100) {
        bomb = e;
    };
    bomb.size = 0xfffffff0;
    var lim = std.heap.FixedBufferAllocator.init(&.{});
    try std.testing.expectError(error.OutOfMemory, z.extract(lim.allocator(), &bomb));
}

/// A zip of one stored entry with the traditional encryption.
fn encryptedZip(a: Allocator, name: []const u8, data: []const u8, password: []const u8) ![]u8 {
    const crc = std.hash.Crc32.hash(data);
    var ks: Keys = .{};
    for (password) |b| ks.update(b);
    var body: std.ArrayList(u8) = .empty;
    defer body.deinit(a);
    var head: [12]u8 = .{ 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, @intCast(crc >> 24) };
    for (&head) |*p| {
        const t: u32 = (ks.k[2] | 2) & 0xffff;
        const c = p.* ^ @as(u8, @truncate((t *% (t ^ 1)) >> 8));
        ks.update(p.*);
        p.* = c;
    }
    try body.appendSlice(a, &head);
    for (data) |p| {
        const t: u32 = (ks.k[2] | 2) & 0xffff;
        try body.append(a, p ^ @as(u8, @truncate((t *% (t ^ 1)) >> 8)));
        ks.update(p);
    }
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    const w = struct {
        fn u16le(l: *std.ArrayList(u8), al: Allocator, v: u16) !void {
            try l.appendSlice(al, &std.mem.toBytes(std.mem.nativeToLittle(u16, v)));
        }
        fn u32le(l: *std.ArrayList(u8), al: Allocator, v: u32) !void {
            try l.appendSlice(al, &std.mem.toBytes(std.mem.nativeToLittle(u32, v)));
        }
    };
    const n: u32 = @intCast(data.len);
    const cs: u32 = n + 12;
    try w.u32le(&out, a, 0x04034b50);
    for ([_]u16{ 20, 1, 0, 0, 0 }) |v| try w.u16le(&out, a, v);
    for ([_]u32{ crc, cs, n }) |v| try w.u32le(&out, a, v);
    try w.u16le(&out, a, @intCast(name.len));
    try w.u16le(&out, a, 0);
    try out.appendSlice(a, name);
    try out.appendSlice(a, body.items);
    const cd: u32 = @intCast(out.items.len);
    try w.u32le(&out, a, 0x02014b50);
    for ([_]u16{ 20, 20, 1, 0, 0, 0 }) |v| try w.u16le(&out, a, v);
    for ([_]u32{ crc, cs, n }) |v| try w.u32le(&out, a, v);
    for ([_]u16{ @intCast(name.len), 0, 0, 0, 0 }) |v| try w.u16le(&out, a, v);
    try w.u32le(&out, a, 0);
    try w.u32le(&out, a, 0);
    try out.appendSlice(a, name);
    const cd_size: u32 = @as(u32, @intCast(out.items.len)) - cd;
    try w.u32le(&out, a, 0x06054b50);
    for ([_]u16{ 0, 0, 1, 1 }) |v| try w.u16le(&out, a, v);
    try w.u32le(&out, a, cd_size);
    try w.u32le(&out, a, cd);
    try w.u16le(&out, a, 0);
    return out.toOwnedSlice(a);
}

test "zipread: the traditional encryption needs the password" {
    const a = std.testing.allocator;
    const zip = try encryptedZip(a, "secret.txt", "the plain text", "pw");
    defer a.free(zip);
    var z = try Archive.parse(a, zip);
    defer z.deinit(a);
    const e = z.find("secret.txt").?;
    try std.testing.expect(e.encrypted);
    try std.testing.expectError(error.NoPassword, z.extract(a, e));
    z.password = "bad";
    try std.testing.expectError(error.BadPassword, z.extract(a, e));
    z.password = "pw";
    const got = try z.extract(a, e);
    defer a.free(got);
    try std.testing.expectEqualStrings("the plain text", got);
}

test "zipread: a drive letter and a slash at the start of a name go" {
    const a = std.testing.allocator;
    const zip = try @import("zipwrite.zig").write(a, &.{ .{ .name = "C:/src/a.txt", .data = "a" }, .{ .name = "/b.txt", .data = "b" }, .{ .name = "c.txt", .data = "c" } }, false);
    defer a.free(zip);
    var z = try Archive.parse(a, zip);
    defer z.deinit(a);
    try std.testing.expect(z.find("src/a.txt") != null);
    try std.testing.expect(z.find("b.txt") != null);
    try std.testing.expect(z.find("c.txt") != null);
}

test "zipread: a zip64 size past the integers of Tcl is an error" {
    const a = std.testing.allocator;
    const plain = try encryptedZip(a, "a.txt", "x", "pw");
    defer a.free(plain);
    const at = std.mem.indexOf(u8, plain, "PK\x01\x02").?;
    const end = std.mem.indexOf(u8, plain, "PK\x05\x06").?;
    // The size of the central header is all ones, and the extra field at
    // its end has the real one.
    const extra = [_]u8{ 1, 0, 8, 0 } ++ @as([8]u8, @splat(0xff));
    const buf = try std.mem.concat(a, u8, &.{ plain[0..end], &extra, plain[end..] });
    defer a.free(buf);
    @memset(buf[at + 24 ..][0..4], 0xff);
    buf[at + 30] = extra.len;
    std.mem.writeInt(u32, buf[end + extra.len + 12 ..][0..4], @intCast(end + extra.len - at), .little);
    for ([_]u16{ 0, 8 }) |method| {
        buf[at + 10] = @intCast(method);
        for ([_]u64{ std.math.maxInt(u64), std.math.maxInt(u64) - 12, std.math.maxInt(i64) }) |size| {
            std.mem.writeInt(u64, buf[end + 4 ..][0..8], size, .little);
            try std.testing.expectError(error.BadArchive, Archive.parse(a, buf));
        }
    }
    // The right size parses, so the errors above come from the size.
    buf[at + 10] = 0;
    std.mem.writeInt(u64, buf[end + 4 ..][0..8], 1, .little);
    var z = try Archive.parse(a, buf);
    z.deinit(a);
}
