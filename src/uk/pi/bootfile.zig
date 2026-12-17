//! Reads and rewrites one file of the boot partition of the SD card
//! without a file system driver. The code reads the MBR (partition 1),
//! the BPB of the FAT volume (FAT16 or FAT32, sectors of 512 bytes), and
//! the root directory. It finds a file by its 8.3 name and follows the
//! cluster chain of the FAT, joining adjacent clusters into runs of
//! sectors.
//!
//! `readFile` copies the data of the file. `writeInPlace` overwrites the
//! start of the data clusters of an existing file whose size is at least
//! the data. It writes no sector of the FAT, of a directory, or of the
//! boot area, and it keeps the size in the entry. A last partial sector
//! is read, changed, and written back. A missing file or a file that is
//! too short gives an error before any write.
//!
//! Layout from the Microsoft FAT specification and the MBR format.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

const ss = 512;

pub const Error = error{
    IoError,
    BadMbr,
    BadFs,
    NotFound,
    TooShort,
    BufferTooSmall,
    BadChain,
    BadName,
};

/// A block device: whole sectors only.
pub const Dev = struct {
    ctx: ?*anyopaque = null,
    readFn: *const fn (ctx: ?*anyopaque, lba: u32, buf: []u8) bool,
    writeFn: *const fn (ctx: ?*anyopaque, lba: u32, buf: []const u8) bool,

    fn rd(d: Dev, lba: u32, buf: []u8) Error!void {
        if (!d.readFn(d.ctx, lba, buf)) return error.IoError;
    }
    fn wr(d: Dev, lba: u32, buf: []const u8) Error!void {
        if (!d.writeFn(d.ctx, lba, buf)) return error.IoError;
    }
};

/// The device of the SD card driver.
pub fn sdDev() Dev {
    const sd = @import("sdcard.zig");
    const S = struct {
        fn r(_: ?*anyopaque, lba: u32, buf: []u8) bool {
            return sd.read(lba, buf);
        }
        fn w(_: ?*anyopaque, lba: u32, buf: []const u8) bool {
            return sd.write(lba, buf);
        }
    };
    return .{ .readFn = S.r, .writeFn = S.w };
}

pub const Run = struct { lba: u32, count: u32 };

pub const Volume = struct {
    dev: Dev,
    fat32: bool,
    spc: u32,
    fat_lba: u32,
    root_lba: u32, // FAT16 only: the fixed root directory
    root_sectors: u32, // FAT16 only
    root_cluster: u32, // FAT32 only
    data_lba: u32,
    clusters: u32,

    fn clusterLba(v: Volume, c: u32) u32 {
        return v.data_lba + (c - 2) * v.spc;
    }

    /// The next cluster of the chain, or null at its end.
    fn next(v: Volume, c: u32) Error!?u32 {
        var sec: [ss]u8 = undefined;
        const off: u32 = if (v.fat32) c * 4 else c * 2;
        try v.dev.rd(v.fat_lba + off / ss, &sec);
        const o = off % ss;
        var n: u32 = if (v.fat32)
            std.mem.readInt(u32, sec[o..][0..4], .little) & 0x0fff_ffff
        else
            std.mem.readInt(u16, sec[o..][0..2], .little);
        const eoc: u32 = if (v.fat32) 0x0fff_fff8 else 0xfff8;
        if (n >= eoc) return null;
        if (n < 2 or n >= v.clusters + 2) return error.BadChain;
        _ = &n;
        return n;
    }
};

/// Reads the MBR and the BPB of partition 1.
pub fn mount(dev: Dev) Error!Volume {
    var sec: [ss]u8 = undefined;
    try dev.rd(0, &sec);
    if (sec[510] != 0x55 or sec[511] != 0xaa) return error.BadMbr;
    const ptype = sec[446 + 4];
    switch (ptype) {
        0x04, 0x06, 0x0b, 0x0c, 0x0e => {},
        else => return error.BadMbr,
    }
    const start = std.mem.readInt(u32, sec[446 + 8 ..][0..4], .little);
    if (start == 0) return error.BadMbr;
    try dev.rd(start, &sec);
    if (sec[510] != 0x55 or sec[511] != 0xaa) return error.BadFs;
    const bps = std.mem.readInt(u16, sec[11..][0..2], .little);
    const spc: u32 = sec[13];
    const reserved: u32 = std.mem.readInt(u16, sec[14..][0..2], .little);
    const nfats: u32 = sec[16];
    const root_ents: u32 = std.mem.readInt(u16, sec[17..][0..2], .little);
    var total: u32 = std.mem.readInt(u16, sec[19..][0..2], .little);
    var fatsz: u32 = std.mem.readInt(u16, sec[22..][0..2], .little);
    if (total == 0) total = std.mem.readInt(u32, sec[32..][0..4], .little);
    if (fatsz == 0) fatsz = std.mem.readInt(u32, sec[36..][0..4], .little);
    if (bps != ss or spc == 0 or nfats == 0 or fatsz == 0) return error.BadFs;
    const root_sectors = (root_ents * 32 + ss - 1) / ss;
    const meta = reserved + nfats * fatsz + root_sectors;
    if (total <= meta) return error.BadFs;
    const clusters = (total - meta) / spc;
    if (clusters < 4085) return error.BadFs; // FAT12
    const fat32 = clusters >= 65525;
    return .{
        .dev = dev,
        .fat32 = fat32,
        .spc = spc,
        .fat_lba = start + reserved,
        .root_lba = start + reserved + nfats * fatsz,
        .root_sectors = root_sectors,
        .root_cluster = if (fat32) std.mem.readInt(u32, sec[44..][0..4], .little) else 0,
        .data_lba = start + meta,
        .clusters = clusters,
    };
}

/// "KERNEL8.IMG" to the 11 bytes of a short entry.
pub fn shortName(name: []const u8) Error![11]u8 {
    var out: [11]u8 = undefined;
    @memset(&out, ' ');
    var i: usize = 0;
    var k: usize = 0;
    var ext = false;
    for (name) |ch| {
        if (ch == '.') {
            if (ext) return error.BadName;
            ext = true;
            k = 8;
            continue;
        }
        const lim: usize = if (ext) 11 else 8;
        if (k >= lim) return error.BadName;
        out[k] = std.ascii.toUpper(ch);
        k += 1;
        i += 1;
    }
    if (i == 0) return error.BadName;
    return out;
}

pub const File = struct { first: u32, size: u32 };

fn scanSector(sec: *const [ss]u8, want: *const [11]u8) ?File {
    var e: usize = 0;
    while (e < ss) : (e += 32) {
        const ent = sec[e..][0..32];
        if (ent[0] == 0) return File{ .first = 0, .size = std.math.maxInt(u32) }; // end marker
        if (ent[0] == 0xe5 or ent[11] == 0x0f or ent[11] & 0x18 != 0) continue;
        if (!std.mem.eql(u8, ent[0..11], want)) continue;
        const hi: u32 = std.mem.readInt(u16, ent[20..][0..2], .little);
        const lo: u32 = std.mem.readInt(u16, ent[26..][0..2], .little);
        return File{ .first = (hi << 16) | lo, .size = std.mem.readInt(u32, ent[28..][0..4], .little) };
    }
    return null;
}

/// Finds a file of the root directory by its 8.3 name.
pub fn find(v: Volume, name: []const u8) Error!File {
    const want = try shortName(name);
    var sec: [ss]u8 = undefined;
    if (!v.fat32) {
        var s: u32 = 0;
        while (s < v.root_sectors) : (s += 1) {
            try v.dev.rd(v.root_lba + s, &sec);
            if (scanSector(&sec, &want)) |f| return checkFound(f);
        }
        return error.NotFound;
    }
    var c = v.root_cluster;
    while (true) {
        var s: u32 = 0;
        while (s < v.spc) : (s += 1) {
            try v.dev.rd(v.clusterLba(c) + s, &sec);
            if (scanSector(&sec, &want)) |f| return checkFound(f);
        }
        c = (try v.next(c)) orelse return error.NotFound;
    }
}

fn checkFound(f: File) Error!File {
    if (f.first == 0 and f.size == std.math.maxInt(u32)) return error.NotFound;
    if (f.first < 2) return error.BadChain; // an empty file has no clusters
    return f;
}

/// The runs of sectors of the first `sectors` sectors of a file.
pub const RunIter = struct {
    v: Volume,
    cluster: ?u32,
    left: u32, // sectors still to give

    pub fn init(v: Volume, f: File, sectors: u32) RunIter {
        return .{ .v = v, .cluster = f.first, .left = sectors };
    }

    pub fn nextRun(it: *RunIter) Error!?Run {
        if (it.left == 0) return null;
        const first = it.cluster orelse return error.BadChain;
        var run = Run{ .lba = it.v.clusterLba(first), .count = 0 };
        var c = first;
        while (true) {
            const take = @min(it.v.spc, it.left);
            run.count += take;
            it.left -= take;
            if (it.left == 0) {
                it.cluster = null;
                return run;
            }
            const n = (try it.v.next(c)) orelse return error.TooShort;
            it.cluster = n;
            if (n != c + 1) return run;
            c = n;
        }
    }
};

fn sectorsOf(bytes: usize) u32 {
    return @intCast((bytes + ss - 1) / ss);
}

/// Copies the file into `buf` and gives its size.
pub fn readFile(dev: Dev, name: []const u8, buf: []u8) Error!usize {
    const v = try mount(dev);
    const f = try find(v, name);
    if (buf.len < f.size) return error.BufferTooSmall;
    return readN(dev, v, f, buf, f.size);
}

/// Copies the first `buf.len` bytes of the file into `buf`: a file made
/// larger than its content, such as the room of the next kernel.
pub fn readPart(dev: Dev, name: []const u8, buf: []u8) Error!void {
    const v = try mount(dev);
    const f = try find(v, name);
    if (buf.len > f.size) return error.TooShort;
    _ = try readN(dev, v, f, buf, @intCast(buf.len));
}

fn readN(dev: Dev, v: Volume, f: File, buf: []u8, size: u32) Error!usize {
    const total = sectorsOf(size);
    var it = RunIter.init(v, f, total);
    var pos: usize = 0;
    var tail: [ss]u8 = undefined;
    while (try it.nextRun()) |r| {
        var done: u32 = 0;
        while (done < r.count) {
            const remain = size - pos;
            if (remain >= ss) {
                const whole: u32 = @min(r.count - done, @as(u32, @intCast(remain / ss)));
                try dev.rd(r.lba + done, buf[pos..][0 .. whole * ss]);
                pos += whole * ss;
                done += whole;
            } else {
                try dev.rd(r.lba + done, &tail);
                @memcpy(buf[pos..][0..remain], tail[0..remain]);
                pos += remain;
                done += 1;
            }
        }
    }
    return size;
}

/// Overwrites the start of an existing file with `data`. The file must
/// have at least `data.len` bytes. Only data sectors change.
/// The report of a long write: the bytes written and the total.
pub const Progress = struct {
    ctx: *anyopaque,
    f: *const fn (ctx: *anyopaque, done: usize, total: usize) void,
};

pub fn writeInPlace(dev: Dev, name: []const u8, data: []const u8) Error!void {
    return writeInPlaceWith(dev, name, data, null);
}

/// `writeInPlace`, with a call of PROGRESS after each run of sectors of
/// at most 1 MiB.
pub fn writeInPlaceWith(dev: Dev, name: []const u8, data: []const u8, progress: ?Progress) Error!void {
    const v = try mount(dev);
    const f = try find(v, name);
    if (data.len > f.size) return error.TooShort;
    if (data.len == 0) return;
    const total = sectorsOf(data.len);
    // Walk the whole chain first, so a broken chain fails before a write.
    var chk = RunIter.init(v, f, total);
    while (try chk.nextRun()) |_| {}
    var it = RunIter.init(v, f, total);
    var pos: usize = 0;
    var tail: [ss]u8 = undefined;
    while (try it.nextRun()) |r| {
        var done: u32 = 0;
        while (done < r.count) {
            const remain = data.len - pos;
            if (remain >= ss) {
                const whole: u32 = @min(r.count - done, @as(u32, @intCast(remain / ss)), 2048);
                try dev.wr(r.lba + done, data[pos..][0 .. whole * ss]);
                pos += whole * ss;
                done += whole;
                if (progress) |p| p.f(p.ctx, pos, data.len);
            } else {
                try dev.rd(r.lba + done, &tail);
                @memcpy(tail[0..remain], data[pos..][0..remain]);
                try dev.wr(r.lba + done, &tail);
                pos += remain;
                done += 1;
            }
        }
    }
}

// Tests: a FAT image in memory.

const Img = struct {
    bytes: []u8,
    writes: std.ArrayList(u32) = .empty,
    gpa: std.mem.Allocator,

    fn dev(self: *Img) Dev {
        return .{ .ctx = self, .readFn = rdf, .writeFn = wrf };
    }
    fn rdf(ctx: ?*anyopaque, lba: u32, buf: []u8) bool {
        const self: *Img = @ptrCast(@alignCast(ctx.?));
        const o = @as(usize, lba) * ss;
        if (o + buf.len > self.bytes.len) return false;
        @memcpy(buf, self.bytes[o..][0..buf.len]);
        return true;
    }
    fn wrf(ctx: ?*anyopaque, lba: u32, buf: []const u8) bool {
        const self: *Img = @ptrCast(@alignCast(ctx.?));
        const o = @as(usize, lba) * ss;
        if (o + buf.len > self.bytes.len) return false;
        var i: u32 = 0;
        while (i < buf.len / ss) : (i += 1) self.writes.append(self.gpa, lba + i) catch return false;
        @memcpy(self.bytes[o..][0..buf.len], buf);
        return true;
    }
};

// Layout: MBR at 0; partition at 2048; 1 sector per cluster x 4;
// 32 reserved; 2 FATs of 600 sectors; root cluster 2; 66000 clusters.
const t_start = 2048;
const t_spc = 4;
const t_res = 32;
const t_fatsz = 600;
const t_clusters = 66000;
const t_data = t_start + t_res + 2 * t_fatsz;

fn setFat(img: []u8, c: u32, v: u32) void {
    for (0..2) |k| {
        const o = (t_start + t_res + k * t_fatsz) * ss + c * 4;
        std.mem.writeInt(u32, img[o..][0..4], v, .little);
    }
}

fn clusterOff(c: u32) usize {
    return (t_data + (c - 2) * t_spc) * ss;
}

fn dirEntry(img: []u8, slot: usize, name: *const [11]u8, first: u32, size: u32) void {
    const o = clusterOff(2) + slot * 32;
    @memcpy(img[o..][0..11], name);
    img[o + 11] = 0x20;
    std.mem.writeInt(u16, img[o + 20 ..][0..2], @intCast(first >> 16), .little);
    std.mem.writeInt(u16, img[o + 26 ..][0..2], @intCast(first & 0xffff), .little);
    std.mem.writeInt(u32, img[o + 28 ..][0..4], size, .little);
}

fn buildImage(gpa: std.mem.Allocator) ![]u8 {
    const total_sectors = t_data + t_clusters * t_spc;
    const img = try gpa.alloc(u8, @as(usize, total_sectors) * ss);
    @memset(img, 0);
    img[510] = 0x55;
    img[511] = 0xaa;
    img[446 + 4] = 0x0c;
    std.mem.writeInt(u32, img[446 + 8 ..][0..4], t_start, .little);
    std.mem.writeInt(u32, img[446 + 12 ..][0..4], total_sectors - t_start, .little);
    const b = img[t_start * ss ..];
    std.mem.writeInt(u16, b[11..][0..2], ss, .little);
    b[13] = t_spc;
    std.mem.writeInt(u16, b[14..][0..2], t_res, .little);
    b[16] = 2;
    std.mem.writeInt(u32, b[32..][0..4], total_sectors - t_start, .little);
    std.mem.writeInt(u32, b[36..][0..4], t_fatsz, .little);
    std.mem.writeInt(u32, b[44..][0..4], 2, .little);
    b[510] = 0x55;
    b[511] = 0xaa;
    setFat(img, 2, 0x0fff_ffff);
    // KERNEL8.IMG: 2500 bytes = 5 sectors = clusters 10, 11 (adjacent),
    // then 20 (a gap). Cluster 11 holds the 5th sector.
    setFat(img, 10, 11);
    setFat(img, 11, 20);
    setFat(img, 20, 0x0fff_ffff);
    dirEntry(img, 0, "KERNEL8 IMG", 10, 2500);
    // OLD.IMG: 700 bytes in cluster 30.
    setFat(img, 30, 0x0fff_ffff);
    dirEntry(img, 1, "OLD     IMG", 30, 700);
    for (0..2500) |i| img[clusterOff(10) + (i / ss) * ss + i % ss] = @truncate(i *% 7 + 1);
    return img;
}

test "kernel file read over fragmented chain" {
    const gpa = std.testing.allocator;
    const bytes = try buildImage(gpa);
    defer gpa.free(bytes);
    // Lay the data on the chain: sectors 0-3 of cluster 10, 0 of 11, then 20.
    var img = Img{ .bytes = bytes, .gpa = gpa };
    defer img.writes.deinit(gpa);
    var want: [2500]u8 = undefined;
    for (&want, 0..) |*w, i| w.* = @truncate(i *% 13 + 5);
    // 4 sectors per cluster: cluster 10 = sectors 0-3, cluster 11 = 4-7.
    // The file has 5 sectors: cluster 10 whole, cluster 11 first sector.
    // The chain 10 -> 11 -> 20 is longer than the file needs.
    @memcpy(bytes[clusterOff(10)..][0..2500], &want);
    var out: [3000]u8 = undefined;
    const n = try readFile(img.dev(), "kernel8.img", &out);
    try std.testing.expectEqual(@as(usize, 2500), n);
    try std.testing.expectEqualSlices(u8, &want, out[0..n]);
    var small: [10]u8 = undefined;
    try std.testing.expectError(error.BufferTooSmall, readFile(img.dev(), "KERNEL8.IMG", &small));
    try std.testing.expectError(error.NotFound, readFile(img.dev(), "NOPE.IMG", &out));
}

test "fragmented runs" {
    const gpa = std.testing.allocator;
    const bytes = try buildImage(gpa);
    defer gpa.free(bytes);
    // A file of 9 sectors: clusters 10, 11 (adjacent), then 20 for 1 sector.
    var img = Img{ .bytes = bytes, .gpa = gpa };
    defer img.writes.deinit(gpa);
    const v = try mount(img.dev());
    const f = File{ .first = 10, .size = 9 * ss };
    var it = RunIter.init(v, f, 9);
    const r1 = (try it.nextRun()).?;
    try std.testing.expectEqual(@as(u32, t_data + 8 * t_spc), r1.lba);
    try std.testing.expectEqual(@as(u32, 8), r1.count);
    const r2 = (try it.nextRun()).?;
    try std.testing.expectEqual(@as(u32, t_data + 18 * t_spc), r2.lba);
    try std.testing.expectEqual(@as(u32, 1), r2.count);
    try std.testing.expect((try it.nextRun()) == null);
    // A chain that ends early is too short.
    var it2 = RunIter.init(v, f, 14);
    _ = try it2.nextRun();
    try std.testing.expectError(error.TooShort, it2.nextRun());
}

test "write in place changes only data sectors" {
    const gpa = std.testing.allocator;
    const bytes = try buildImage(gpa);
    defer gpa.free(bytes);
    var img = Img{ .bytes = bytes, .gpa = gpa };
    defer img.writes.deinit(gpa);
    const before = try gpa.dupe(u8, bytes);
    defer gpa.free(before);
    var data: [1300]u8 = undefined;
    for (&data, 0..) |*d, i| d.* = @truncate(i *% 3 + 9);
    try writeInPlace(img.dev(), "KERNEL8.IMG", &data);
    const dstart = clusterOff(10) / ss;
    for (img.writes.items) |lba| try std.testing.expect(lba >= dstart and lba < dstart + 3);
    try std.testing.expectEqualSlices(u8, &data, bytes[clusterOff(10)..][0..1300]);
    // The bytes after the data in the last sector stay as they were.
    try std.testing.expectEqualSlices(u8, before[clusterOff(10) + 1300 ..][0..236], bytes[clusterOff(10) + 1300 ..][0..236]);
    // Nothing before the data area changed.
    try std.testing.expectEqualSlices(u8, before[0 .. dstart * ss], bytes[0 .. dstart * ss]);
    var out: [3000]u8 = undefined;
    const n = try readFile(img.dev(), "KERNEL8.IMG", &out);
    try std.testing.expectEqualSlices(u8, &data, out[0..1300]);
    try std.testing.expectEqual(@as(usize, 2500), n);
    // Too long, and missing.
    var big: [2501]u8 = undefined;
    @memset(&big, 1);
    const nw = img.writes.items.len;
    try std.testing.expectError(error.TooShort, writeInPlace(img.dev(), "OLD.IMG", &big));
    try std.testing.expectError(error.NotFound, writeInPlace(img.dev(), "X.IMG", &data));
    try std.testing.expectEqual(nw, img.writes.items.len);
}

test "short names" {
    try std.testing.expectEqualSlices(u8, "KERNEL8 IMG", &(try shortName("kernel8.img")));
    try std.testing.expectError(error.BadName, shortName("toolongname.img"));
}
