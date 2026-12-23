//! A FAT32 writer for the boot partition of a boot image
//! (docs/dev/boot-images.md): the firmware, `config.txt`, the kernel, the
//! device trees, and the initramfs.
//!
//! `write` makes the whole file system in memory from a list of files.
//! The same files give the same bytes: the entries of each folder are in
//! the order of their names, the clusters go in that order, each entry
//! has the one time of `Options.time`, and the volume ID comes from the
//! caller. The layout follows the FAT specification of Microsoft
//! (version 1.03): 512-byte sectors, 32 reserved sectors with the boot
//! sector at 0, FSInfo at 1, and their copies at 6 and 7, two FATs, and
//! the root folder at cluster 2.
//!
//! A name that fits 8.3 in one case is a short entry, with the flags of
//! Windows NT for a lower-case base or extension. A name with lower case
//! also has long-name entries, as Linux writes it, so a reader with no NT
//! flags shows the case. Each other name has long-name entries before a
//! short entry `BASIS~N`.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

pub const sector = 512;
const entry_size = 32;
/// The fewest clusters of a FAT32 volume. A count below it is FAT16.
pub const min_clusters = 65525;
const eoc: u32 = 0x0fffffff;

const attr_label = 0x08;
const attr_dir = 0x10;
const attr_archive = 0x20;
const attr_lfn = 0x0f;
const nt_lower_base = 0x08;
const nt_lower_ext = 0x10;

pub const File = struct {
    /// The path in the file system, with `/` between the names.
    path: []const u8,
    data: []const u8,
};

pub const Options = struct {
    /// The size of the file system in bytes. The writer uses whole
    /// sectors: at least 66,601, about 33 MiB.
    size: u64,
    volume_id: u32,
    /// The volume label: at most 11 characters of a short name.
    label: []const u8 = "BOOT",
    /// The time of each entry, in seconds since 1970 in UTC. A time
    /// before 1980 is 1980-01-01, the first time of FAT.
    time: i64 = 0,
    /// The sectors before the partition on the disk, for the boot sector.
    hidden: u32 = 0,
};

pub const Error = error{
    OutOfMemory,
    FileSystemTooSmall,
    NoSpace,
    BadName,
    BadLabel,
    DuplicatePath,
    FileTooLarge,
};

/// A file or a folder of the tree.
const Node = struct {
    name: []const u8,
    dir: bool,
    data: []const u8 = "",
    children: std.ArrayList(*Node) = .empty,
    /// The short name, its NT case flags, and the long name in UTF-16
    /// (empty for a name that fits 8.3).
    short: [11]u8 = undefined,
    nt: u8 = 0,
    long: []const u16 = &.{},
    first: u32 = 0,
    clusters: u32 = 0,
};

/// The geometry of a volume of `sectors` sectors.
const Geometry = struct {
    per_cluster: u32,
    reserved: u32 = 32,
    fat_sectors: u32,
    total: u32,
    clusters: u32,

    fn dataStart(g: Geometry) u32 {
        return g.reserved + 2 * g.fat_sectors;
    }
};

fn geometry(sectors: u64) Error!Geometry {
    if (sectors <= 66600) return error.FileSystemTooSmall;
    if (sectors > std.math.maxInt(u32)) return error.FileSystemTooSmall;
    const total: u32 = @intCast(sectors);
    // The sectors of a cluster for the size, from the table of the
    // specification.
    const per_cluster: u32 = if (total <= 532480) 1 else if (total <= 16777216) 8 else if (total <= 33554432) 16 else if (total <= 67108864) 32 else 64;
    const reserved = 32;
    // The size of one FAT, from the formula of the specification. It
    // can be a little larger than the clusters need.
    const tmp1 = total - reserved;
    const tmp2 = (256 * per_cluster + 2) / 2;
    const fat_sectors = (tmp1 + tmp2 - 1) / tmp2;
    const clusters = (total - reserved - 2 * fat_sectors) / per_cluster;
    if (clusters < min_clusters) return error.FileSystemTooSmall;
    return .{ .per_cluster = per_cluster, .fat_sectors = fat_sectors, .total = total, .clusters = clusters };
}

/// The file system with `files`, in `opts.size` bytes rounded down to a
/// sector. Each folder of a path is made. `a` holds the result. The
/// writer uses an arena of `a` for its tree.
pub fn write(a: std.mem.Allocator, opts: Options, files: []const File) Error![]u8 {
    var arena_state = std.heap.ArenaAllocator.init(a);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const label = try labelName(opts.label);
    const g = try geometry(opts.size / sector);
    const cluster_bytes = g.per_cluster * sector;

    const root = try arena.create(Node);
    root.* = .{ .name = "", .dir = true };
    for (files) |f| try add(arena, root, f);
    try prepare(arena, root);

    // The clusters: the root folder first, then each folder and file in
    // the order of the names, a folder before its contents.
    var next: u32 = 2;
    try place(root, true, cluster_bytes, &next, g.clusters + 2);
    const used = next - 2;

    const out = try a.alloc(u8, @as(usize, g.total) * sector);
    errdefer a.free(out);
    @memset(out, 0);

    bootSector(out[0..sector], g, opts, label);
    fsInfo(out[sector..][0..sector], g.clusters - used, if (used < g.clusters) next else 0xffffffff);
    @memcpy(out[6 * sector ..][0..sector], out[0..sector]);
    @memcpy(out[7 * sector ..][0..sector], out[sector..][0..sector]);

    const fat = out[g.reserved * sector ..][0 .. g.fat_sectors * sector];
    std.mem.writeInt(u32, fat[0..4], 0x0ffffff8, .little);
    std.mem.writeInt(u32, fat[4..8], eoc, .little);
    const stamp = dosTime(opts.time);
    try fill(out, fat, g, root, null, label, stamp);
    @memcpy(out[(g.reserved + g.fat_sectors) * sector ..][0..fat.len], fat);
    return out;
}

/// Adds the file `f` and its folders to the tree.
fn add(arena: std.mem.Allocator, root: *Node, f: File) Error!void {
    var dir = root;
    var parts = std.mem.splitScalar(u8, f.path, '/');
    var name = parts.next().?;
    while (parts.next()) |rest| {
        try checkName(name);
        const sub = find(dir, name) orelse blk: {
            const n = try arena.create(Node);
            n.* = .{ .name = name, .dir = true };
            try dir.children.append(arena, n);
            break :blk n;
        };
        if (!sub.dir) return error.DuplicatePath;
        dir = sub;
        name = rest;
    }
    try checkName(name);
    if (find(dir, name) != null) return error.DuplicatePath;
    if (f.data.len > std.math.maxInt(u32)) return error.FileTooLarge;
    const n = try arena.create(Node);
    n.* = .{ .name = name, .dir = false, .data = f.data };
    try dir.children.append(arena, n);
}

fn find(dir: *Node, name: []const u8) ?*Node {
    // FAT compares names with no case.
    for (dir.children.items) |c| if (std.ascii.eqlIgnoreCase(c.name, name)) return c;
    return null;
}

/// A long name: 1 to 255 UTF-16 units, no control character and none of
/// `"*/:<>?\|`, and not `.`, `..`, or a name that ends in a space or a
/// period.
fn checkName(name: []const u8) Error!void {
    if (name.len == 0 or std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) return error.BadName;
    if (name[name.len - 1] == ' ' or name[name.len - 1] == '.') return error.BadName;
    for (name) |c| if (c < 0x20 or c == 0x7f or std.mem.indexOfScalar(u8, "\"*/:<>?\\|", c) != null) return error.BadName;
    const n = std.unicode.calcUtf16LeLen(name) catch return error.BadName;
    if (n > 255) return error.BadName;
}

/// Sorts each folder and gives each entry its short name and long name.
fn prepare(arena: std.mem.Allocator, dir: *Node) Error!void {
    std.mem.sort(*Node, dir.children.items, {}, struct {
        fn less(_: void, x: *Node, y: *Node) bool {
            return std.mem.lessThan(u8, x.name, y.name);
        }
    }.less);
    // Names that fit 8.3 first, so a generated name never gets the
    // short name of another file.
    var taken: std.ArrayList([11]u8) = .empty;
    for (dir.children.items) |c| {
        if (fits83(c.name)) |s| {
            c.short = s.name;
            c.nt = s.nt;
            try taken.append(arena, s.name);
            // A lower-case name also gets its long name, as Linux writes
            // it: a reader with no NT flags then shows the case.
            if (s.nt != 0) c.long = std.unicode.utf8ToUtf16LeAlloc(arena, c.name) catch return error.BadName;
        }
    }
    for (dir.children.items) |c| {
        if (fits83(c.name) != null) continue;
        c.long = std.unicode.utf8ToUtf16LeAlloc(arena, c.name) catch return error.BadName;
        c.short = try generated(c.name, taken.items);
        try taken.append(arena, c.short);
    }
    for (dir.children.items) |c| if (c.dir) try prepare(arena, c);
}

const Short = struct { name: [11]u8, nt: u8 };

/// The short name of `name` when it fits 8.3: a base of 1 to 8 and an
/// extension of 0 to 3 characters of a short name, each part in one case.
fn fits83(name: []const u8) ?Short {
    const dot = std.mem.lastIndexOfScalar(u8, name, '.');
    const base = if (dot) |d| name[0..d] else name;
    const ext = if (dot) |d| name[d + 1 ..] else "";
    if (base.len == 0 or base.len > 8 or ext.len > 3) return null;
    if (dot != null and ext.len == 0) return null;
    var s: Short = .{ .name = @splat(' '), .nt = 0 };
    const b_case = partCase(base) orelse return null;
    const e_case = partCase(ext) orelse return null;
    for (base, 0..) |c, i| s.name[i] = std.ascii.toUpper(c);
    for (ext, 0..) |c, i| s.name[8 + i] = std.ascii.toUpper(c);
    if (b_case == .lower) s.nt |= nt_lower_base;
    if (e_case == .lower) s.nt |= nt_lower_ext;
    return s;
}

const Case = enum { none, upper, lower };

/// The case of a part of a short name, or null for a character that a
/// short name does not have or for both cases in one part.
fn partCase(p: []const u8) ?Case {
    var case: Case = .none;
    for (p) |c| {
        const this: Case = if (std.ascii.isLower(c)) .lower else if (std.ascii.isUpper(c)) .upper else if (shortChar(c)) .none else return null;
        if (this == .none) continue;
        if (case != .none and case != this) return null;
        case = this;
    }
    return case;
}

fn shortChar(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or std.mem.indexOfScalar(u8, "!#$%&'()-@^_`{}~", c) != null;
}

/// The short name `BASIS~N` of a long name: the characters of a short
/// name in upper case, `_` for each other character, with no space and
/// no period but the last. N is the first number that gives a name that
/// is not in `taken`.
fn generated(name: []const u8, taken: []const [11]u8) Error![11]u8 {
    const dot = std.mem.lastIndexOfScalar(u8, name, '.');
    var base: [8]u8 = undefined;
    var nb: usize = 0;
    var ext: [3]u8 = @splat(' ');
    var ne: usize = 0;
    var i: usize = 0;
    while (i < name.len) : (i += 1) {
        const c = name[i];
        if (dot != null and i == dot.? and i != 0) continue;
        if (c == ' ' or c == '.') continue;
        // A character of more than one byte of UTF-8 gives one `_`.
        const len = std.unicode.utf8ByteSequenceLength(c) catch 1;
        const ch: u8 = if (len == 1 and shortChar(c)) std.ascii.toUpper(c) else '_';
        i += len - 1;
        if (dot != null and i > dot.? and dot.? != 0) {
            if (ne < 3) ext[ne] = ch;
            ne += 1;
        } else {
            if (nb < 8) base[nb] = ch;
            nb += 1;
        }
    }
    if (nb == 0) {
        base[0] = '_';
        nb = 1;
    }
    var n: u32 = 1;
    while (n < 1000000) : (n += 1) {
        var tail_buf: [8]u8 = undefined;
        const tail = std.fmt.bufPrint(&tail_buf, "~{d}", .{n}) catch unreachable;
        var s: [11]u8 = @splat(' ');
        const keep = @min(@min(nb, 8), 8 - tail.len);
        @memcpy(s[0..keep], base[0..keep]);
        @memcpy(s[keep..][0..tail.len], tail);
        @memcpy(s[8..11], &ext);
        for (taken) |t| {
            if (std.mem.eql(u8, &t, &s)) break;
        } else return s;
    }
    return error.BadName;
}

/// The count of directory entries of `n` in its folder.
fn entryCount(n: *const Node) u32 {
    return 1 + @as(u32, @intCast((n.long.len + 12) / 13));
}

/// Gives clusters to `dir` and to each entry below it.
fn place(dir: *Node, is_root: bool, cluster_bytes: u32, next: *u32, end: u32) Error!void {
    var entries: u32 = if (is_root) 1 else 2;
    for (dir.children.items) |c| entries += entryCount(c);
    dir.clusters = @max(1, std.math.divCeil(u32, entries * entry_size, cluster_bytes) catch unreachable);
    dir.first = next.*;
    next.* += dir.clusters;
    if (next.* > end) return error.NoSpace;
    for (dir.children.items) |c| {
        if (c.dir) {
            try place(c, false, cluster_bytes, next, end);
        } else {
            c.clusters = std.math.divCeil(u32, @intCast(c.data.len), cluster_bytes) catch unreachable;
            c.first = if (c.clusters == 0) 0 else next.*;
            if (@as(u64, next.*) + c.clusters > end) return error.NoSpace;
            next.* += c.clusters;
        }
    }
}

/// Writes the folder `dir`, its files, and the chains of the FAT.
fn fill(out: []u8, fat: []u8, g: Geometry, dir: *Node, parent: ?*Node, label: [11]u8, stamp: DosTime) Error!void {
    chain(fat, dir.first, dir.clusters);
    const bytes = out[clusterOffset(g, dir.first)..][0 .. dir.clusters * g.per_cluster * sector];
    var at: usize = 0;
    if (parent) |p| {
        entry(bytes[at..][0..32], ".          ".*, attr_dir, 0, dir.first, 0, stamp);
        at += 32;
        // The `..` of a folder of the root has cluster 0.
        entry(bytes[at..][0..32], "..         ".*, attr_dir, 0, if (p.name.len == 0) 0 else p.first, 0, stamp);
        at += 32;
    } else {
        entry(bytes[at..][0..32], label, attr_label, 0, 0, 0, stamp);
        at += 32;
    }
    for (dir.children.items) |c| {
        if (c.long.len > 0) {
            const sum = checksum(c.short);
            const count = (c.long.len + 12) / 13;
            var k = count;
            while (k > 0) : (k -= 1) {
                longEntry(bytes[at..][0..32], c.long, k, k == count, sum);
                at += 32;
            }
        }
        const size: u32 = if (c.dir) 0 else @intCast(c.data.len);
        entry(bytes[at..][0..32], c.short, if (c.dir) attr_dir else attr_archive, c.nt, c.first, size, stamp);
        at += 32;
        if (c.dir) {
            try fill(out, fat, g, c, dir, label, stamp);
        } else if (c.clusters > 0) {
            chain(fat, c.first, c.clusters);
            @memcpy(out[clusterOffset(g, c.first)..][0..c.data.len], c.data);
        }
    }
}

fn clusterOffset(g: Geometry, cluster: u32) usize {
    return (@as(usize, g.dataStart()) + @as(usize, cluster - 2) * g.per_cluster) * sector;
}

/// The FAT entries of `n` clusters from `first`: each points at the next,
/// and the last is the end of the chain.
fn chain(fat: []u8, first: u32, n: u32) void {
    var k: u32 = 0;
    while (k < n) : (k += 1) {
        const c = first + k;
        std.mem.writeInt(u32, fat[c * 4 ..][0..4], if (k + 1 == n) eoc else c + 1, .little);
    }
}

const DosTime = struct { date: u16, time: u16 };

/// The date and time of FAT for `t` seconds since 1970 in UTC.
fn dosTime(t: i64) DosTime {
    const first: i64 = 315532800; // 1980-01-01
    const s: u64 = @intCast(@max(t, first));
    const es: std.time.epoch.EpochSeconds = .{ .secs = s };
    const day = es.getEpochDay().calculateYearDay();
    const md = day.calculateMonthDay();
    const ds = es.getDaySeconds();
    const year: u16 = @intCast(@min(day.year - 1980, 127));
    return .{
        .date = (year << 9) | (@as(u16, md.month.numeric()) << 5) | (md.day_index + 1),
        .time = (@as(u16, ds.getHoursIntoDay()) << 11) | (@as(u16, ds.getMinutesIntoHour()) << 5) | (ds.getSecondsIntoMinute() / 2),
    };
}

fn entry(e: *[32]u8, name: [11]u8, attr: u8, nt: u8, cluster: u32, size: u32, stamp: DosTime) void {
    e.* = @splat(0);
    e[0..11].* = name;
    e[11] = attr;
    e[12] = nt;
    std.mem.writeInt(u16, e[14..16], stamp.time, .little);
    std.mem.writeInt(u16, e[16..18], stamp.date, .little);
    std.mem.writeInt(u16, e[18..20], stamp.date, .little);
    std.mem.writeInt(u16, e[20..22], @intCast(cluster >> 16), .little);
    std.mem.writeInt(u16, e[22..24], stamp.time, .little);
    std.mem.writeInt(u16, e[24..26], stamp.date, .little);
    std.mem.writeInt(u16, e[26..28], @intCast(cluster & 0xffff), .little);
    std.mem.writeInt(u32, e[28..32], size, .little);
}

/// The long-name entry `k` (from 1) of `long`: 13 units of the name, a
/// 0 after the last unit, and 0xFFFF after that.
fn longEntry(e: *[32]u8, long: []const u16, k: usize, last: bool, sum: u8) void {
    e.* = @splat(0);
    e[0] = @as(u8, @intCast(k)) | (if (last) @as(u8, 0x40) else 0);
    e[11] = attr_lfn;
    e[13] = sum;
    const offsets = [13]usize{ 1, 3, 5, 7, 9, 14, 16, 18, 20, 22, 24, 28, 30 };
    for (offsets, 0..) |off, j| {
        const at = (k - 1) * 13 + j;
        const u: u16 = if (at < long.len) long[at] else if (at == long.len) 0 else 0xffff;
        std.mem.writeInt(u16, e[off..][0..2], u, .little);
    }
}

/// The checksum of a short name in each long-name entry before it.
fn checksum(name: [11]u8) u8 {
    var sum: u8 = 0;
    for (name) |c| sum = ((sum & 1) << 7) +% (sum >> 1) +% c;
    return sum;
}

fn labelName(label: []const u8) Error![11]u8 {
    if (label.len == 0 or label.len > 11) return error.BadLabel;
    var out: [11]u8 = @splat(' ');
    for (label, 0..) |c, i| {
        if (!(shortChar(c) or c == ' ')) return error.BadLabel;
        out[i] = std.ascii.toUpper(c);
    }
    return out;
}

fn bootSector(s: *[sector]u8, g: Geometry, opts: Options, label: [11]u8) void {
    s[0..3].* = .{ 0xeb, 0x58, 0x90 };
    s[3..11].* = "MSWIN4.1".*;
    std.mem.writeInt(u16, s[11..13], sector, .little);
    s[13] = @intCast(g.per_cluster);
    std.mem.writeInt(u16, s[14..16], @intCast(g.reserved), .little);
    s[16] = 2;
    s[21] = 0xf8;
    std.mem.writeInt(u16, s[24..26], 63, .little);
    std.mem.writeInt(u16, s[26..28], 255, .little);
    std.mem.writeInt(u32, s[28..32], opts.hidden, .little);
    std.mem.writeInt(u32, s[32..36], g.total, .little);
    std.mem.writeInt(u32, s[36..40], g.fat_sectors, .little);
    std.mem.writeInt(u32, s[44..48], 2, .little);
    std.mem.writeInt(u16, s[48..50], 1, .little);
    std.mem.writeInt(u16, s[50..52], 6, .little);
    s[64] = 0x80;
    s[66] = 0x29;
    std.mem.writeInt(u32, s[67..71], opts.volume_id, .little);
    s[71..82].* = label;
    s[82..90].* = "FAT32   ".*;
    s[510] = 0x55;
    s[511] = 0xaa;
}

fn fsInfo(s: *[sector]u8, free: u32, next: u32) void {
    std.mem.writeInt(u32, s[0..4], 0x41615252, .little);
    std.mem.writeInt(u32, s[484..488], 0x61417272, .little);
    std.mem.writeInt(u32, s[488..492], free, .little);
    std.mem.writeInt(u32, s[492..496], next, .little);
    std.mem.writeInt(u32, s[508..512], 0xaa550000, .little);
}

// ------------------------------------------------------------- the tests

/// A reader of the volumes of `write`, for the tests: the files of each
/// folder, with the checks of the format on the way.
const Reader = struct {
    img: []const u8,
    per_cluster: u32,
    data_start: u32,
    fat: []const u8,
    clusters: u32,

    fn init(img: []const u8) !Reader {
        const t = std.testing;
        try t.expectEqual(@as(u8, 0x55), img[510]);
        try t.expectEqual(@as(u8, 0xaa), img[511]);
        try t.expectEqual(@as(u16, 512), std.mem.readInt(u16, img[11..13], .little));
        try t.expectEqualStrings("FAT32   ", img[82..90]);
        try t.expectEqualSlices(u8, img[0..512], img[6 * 512 ..][0..512]);
        try t.expectEqualSlices(u8, img[512..1024], img[7 * 512 ..][0..512]);
        const reserved = std.mem.readInt(u16, img[14..16], .little);
        const fat_sectors = std.mem.readInt(u32, img[36..40], .little);
        const total = std.mem.readInt(u32, img[32..36], .little);
        try t.expectEqual(img.len / 512, total);
        const fat = img[reserved * 512 ..][0 .. fat_sectors * 512];
        // The two FATs are the same.
        try t.expectEqualSlices(u8, fat, img[(reserved + fat_sectors) * 512 ..][0..fat.len]);
        try t.expectEqual(@as(u32, 0x0ffffff8), std.mem.readInt(u32, fat[0..4], .little));
        const data_start = reserved + 2 * fat_sectors;
        const per_cluster = img[13];
        const clusters = (total - data_start) / per_cluster;
        try t.expect(clusters >= min_clusters);
        return .{ .img = img, .per_cluster = per_cluster, .data_start = data_start, .fat = fat, .clusters = clusters };
    }

    fn next(r: Reader, c: u32) u32 {
        return std.mem.readInt(u32, r.fat[c * 4 ..][0..4], .little) & 0x0fffffff;
    }

    /// The bytes of the chain from `first`, `size` of them, or the whole
    /// chain for size null.
    fn chainBytes(r: Reader, a: std.mem.Allocator, first: u32, size: ?u32) ![]u8 {
        var out: std.ArrayList(u8) = .empty;
        const cb = r.per_cluster * 512;
        var c = first;
        while (c >= 2 and c < 0x0ffffff8) {
            try std.testing.expect(c < r.clusters + 2);
            const off = (r.data_start + (c - 2) * r.per_cluster) * 512;
            try out.appendSlice(a, r.img[off..][0..cb]);
            c = r.next(c);
        }
        try std.testing.expectEqual(@as(u32, 0x0fffffff), c);
        if (size) |n| {
            try std.testing.expect(out.items.len >= n and out.items.len < n + cb);
            out.items.len = n;
        }
        return out.items;
    }

    /// Each file below the folder at `first`, as `path` and data, in
    /// `list`. Checks `.` and `..`, the checksum and the order of each
    /// long name, and the uniqueness of each short name.
    fn walk(r: Reader, a: std.mem.Allocator, first: u32, parent: u32, prefix: []const u8, list: *std.ArrayList(File), dirs: *std.ArrayList([]const u8)) !void {
        const t = std.testing;
        const bytes = try r.chainBytes(a, first, null);
        var shorts: std.StringHashMapUnmanaged(void) = .empty;
        var long: std.ArrayList(u16) = .empty;
        var want_seq: u8 = 0;
        var want_sum: u8 = 0;
        var i: usize = 0;
        if (prefix.len > 0) {
            try t.expectEqualStrings(".          ", bytes[0..11]);
            try t.expectEqual(first, cluster(bytes[0..32]));
            try t.expectEqualStrings("..         ", bytes[32..43]);
            try t.expectEqual(parent, cluster(bytes[32..64]));
            i = 64;
        } else {
            try t.expectEqual(@as(u8, attr_label), bytes[11]);
            i = 32;
        }
        while (i + 32 <= bytes.len) : (i += 32) {
            const e = bytes[i..][0..32];
            if (e[0] == 0) break;
            if (e[11] == attr_lfn) {
                const seq = e[0] & 0x3f;
                if (e[0] & 0x40 != 0) {
                    long.clearRetainingCapacity();
                    try long.appendNTimes(a, 0, seq * 13);
                    want_sum = e[13];
                } else {
                    try t.expectEqual(want_seq, seq);
                    try t.expectEqual(want_sum, e[13]);
                }
                want_seq = seq - 1;
                const offsets = [13]usize{ 1, 3, 5, 7, 9, 14, 16, 18, 20, 22, 24, 28, 30 };
                for (offsets, 0..) |off, j| long.items[(seq - 1) * 13 + j] = std.mem.readInt(u16, e[off..][0..2], .little);
                continue;
            }
            const short: [11]u8 = e[0..11].*;
            // getOrPut: a set of a test.
            const gop = try shorts.getOrPut(a, try a.dupe(u8, &short));
            try t.expect(!gop.found_existing);
            var name: []const u8 = undefined;
            if (long.items.len > 0) {
                try t.expectEqual(@as(u8, 0), want_seq);
                try t.expectEqual(checksum(short), want_sum);
                const end = std.mem.indexOfScalar(u16, long.items, 0) orelse long.items.len;
                for (long.items[end..]) |u| if (u != 0) try t.expectEqual(@as(u16, 0xffff), u);
                name = try std.unicode.utf16LeToUtf8Alloc(a, long.items[0..end]);
                long.clearRetainingCapacity();
            } else {
                var nb: std.ArrayList(u8) = .empty;
                const base = std.mem.trimEnd(u8, short[0..8], " ");
                const ext = std.mem.trimEnd(u8, short[8..11], " ");
                for (base) |c| try nb.append(a, if (e[12] & nt_lower_base != 0) std.ascii.toLower(c) else c);
                if (ext.len > 0) try nb.append(a, '.');
                for (ext) |c| try nb.append(a, if (e[12] & nt_lower_ext != 0) std.ascii.toLower(c) else c);
                name = nb.items;
            }
            const path = if (prefix.len == 0) name else try std.fmt.allocPrint(a, "{s}/{s}", .{ prefix, name });
            if (e[11] & attr_dir != 0) {
                try dirs.append(a, path);
                try r.walk(a, cluster(e), if (prefix.len == 0) 0 else first, path, list, dirs);
            } else {
                const size = std.mem.readInt(u32, e[28..32], .little);
                const data = if (size == 0) blk: {
                    try t.expectEqual(@as(u32, 0), cluster(e));
                    break :blk "";
                } else try r.chainBytes(a, cluster(e), size);
                try list.append(a, .{ .path = path, .data = data });
            }
        }
    }

    fn cluster(e: *const [32]u8) u32 {
        return @as(u32, std.mem.readInt(u16, e[20..22], .little)) << 16 | std.mem.readInt(u16, e[26..28], .little);
    }
};

fn expectFiles(a: std.mem.Allocator, img: []const u8, want: []const File) !void {
    const r = try Reader.init(img);
    var got: std.ArrayList(File) = .empty;
    var dirs: std.ArrayList([]const u8) = .empty;
    try r.walk(a, 2, 0, "", &got, &dirs);
    try std.testing.expectEqual(want.len, got.items.len);
    for (want) |w| {
        const g = for (got.items) |g| {
            if (std.mem.eql(u8, g.path, w.path)) break g;
        } else {
            std.debug.print("missing {s}\n", .{w.path});
            return error.TestExpectedEqual;
        };
        try std.testing.expectEqualSlices(u8, w.data, g.data);
    }
    // The free count of FSInfo is the count of free clusters of the FAT.
    var free: u32 = 0;
    var c: u32 = 2;
    while (c < r.clusters + 2) : (c += 1) {
        if (r.next(c) == 0) free += 1;
    }
    try std.testing.expectEqual(free, std.mem.readInt(u32, img[512 + 488 ..][0..4], .little));
}

const test_size = 40 << 20;

test "the files of a boot partition read back" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const big = try a.alloc(u8, 3 * 512 * 1 + 100);
    for (big, 0..) |*b, i| b.* = @truncate(i *% 7);
    const many = try a.alloc(File, 40);
    for (many, 0..) |*f, i| f.* = .{ .path = try std.fmt.allocPrint(a, "overlays/overlay-number-{d:0>3}.dtbo", .{i}), .data = try std.fmt.allocPrint(a, "dtbo {d}", .{i}) };
    var files: std.ArrayList(File) = .empty;
    try files.appendSlice(a, &.{
        .{ .path = "config.txt", .data = "arm_64bit=1\n" },
        .{ .path = "cmdline.txt", .data = "console=ttyS0 root=/dev/vda2\n" },
        .{ .path = "KERNEL.IMG", .data = big },
        .{ .path = "bcm2712-rpi-5-b.dtb", .data = "dtb" },
        .{ .path = "Readme.txt", .data = "mixed case" },
        .{ .path = "empty", .data = "" },
        .{ .path = "LICENSES/LICENCE.broadcom", .data = "licence" },
        .{ .path = "LICENSES/deep/er/x.y", .data = "deep" },
        .{ .path = "SOURCE.txt", .data = "https://example.invalid/src" },
        .{ .path = "café menu.txt", .data = "utf-8" },
    });
    try files.appendSlice(a, many);
    const img = try write(a, .{ .size = test_size, .volume_id = 0xfeedbeef, .label = "boot", .time = 1700000000 }, files.items);
    try std.testing.expectEqual(@as(usize, test_size), img.len);
    try expectFiles(a, img, files.items);
    try std.testing.expectEqualStrings("BOOT       ", img[71..82]);
    try std.testing.expectEqual(@as(u32, 0xfeedbeef), std.mem.readInt(u32, img[67..71], .little));
}

test "the same files in another order give the same bytes" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const one = [_]File{
        .{ .path = "b/long name one.txt", .data = "1" },
        .{ .path = "a.txt", .data = "2" },
        .{ .path = "b/long name two.txt", .data = "3" },
        .{ .path = "c", .data = "4" },
    };
    const two = [_]File{ one[3], one[2], one[1], one[0] };
    const x = try write(a, .{ .size = test_size, .volume_id = 1 }, &one);
    const y = try write(a, .{ .size = test_size, .volume_id = 1 }, &two);
    try std.testing.expect(std.mem.eql(u8, x, y));
    // Two long names with the same start get ~1 and ~2.
    try expectFiles(a, x, &one);
    try std.testing.expect(std.mem.indexOf(u8, x, "LONGNA~1TXT") != null);
    try std.testing.expect(std.mem.indexOf(u8, x, "LONGNA~2TXT") != null);
}

test "the short names of 8.3 and their case" {
    try std.testing.expectEqualStrings("CONFIG  TXT", &fits83("config.txt").?.name);
    try std.testing.expectEqual(@as(u8, nt_lower_base | nt_lower_ext), fits83("config.txt").?.nt);
    try std.testing.expectEqual(@as(u8, nt_lower_base), fits83("start4.ELF").?.nt);
    try std.testing.expectEqual(@as(u8, 0), fits83("FIXUP.DAT").?.nt);
    try std.testing.expect(fits83("Readme.txt") == null);
    try std.testing.expect(fits83("toolongname.txt") == null);
    try std.testing.expect(fits83("a.b.c") == null);
    try std.testing.expect(fits83("x.") == null);
    try std.testing.expect(fits83("sp ace") == null);
    // The checksum is a rotate right by one bit and an add for each
    // byte of the name.
    const n = "LONGNA~1TXT".*;
    var sum: u8 = 0;
    for (n) |c| sum = std.math.rotr(u8, sum, 1) +% c;
    try std.testing.expectEqual(sum, checksum(n));
    try std.testing.expectEqualStrings("LONGNA~2TXT", &(try generated("long name.txt", &.{"LONGNA~1TXT".*})));
    try std.testing.expectEqualStrings("CAF_ME~1TXT", &(try generated("caf\u{e9} menu.txt", &.{})));
    try std.testing.expectEqualStrings("BASHRC~1   ", &(try generated(".bashrc", &.{})));
}

test "the errors of the writer" {
    const a = std.testing.allocator;
    try std.testing.expectError(error.FileSystemTooSmall, write(a, .{ .size = 66600 * 512, .volume_id = 0 }, &.{}));
    try std.testing.expectError(error.BadName, write(a, .{ .size = test_size, .volume_id = 0 }, &.{.{ .path = "a:b", .data = "" }}));
    try std.testing.expectError(error.BadName, write(a, .{ .size = test_size, .volume_id = 0 }, &.{.{ .path = "dir//x", .data = "" }}));
    try std.testing.expectError(error.BadName, write(a, .{ .size = test_size, .volume_id = 0 }, &.{.{ .path = "x.", .data = "" }}));
    try std.testing.expectError(error.DuplicatePath, write(a, .{ .size = test_size, .volume_id = 0 }, &.{ .{ .path = "A.txt", .data = "" }, .{ .path = "a.TXT", .data = "" } }));
    try std.testing.expectError(error.DuplicatePath, write(a, .{ .size = test_size, .volume_id = 0 }, &.{ .{ .path = "x", .data = "" }, .{ .path = "x/y", .data = "" } }));
    try std.testing.expectError(error.BadLabel, write(a, .{ .size = test_size, .volume_id = 0, .label = "twelve chars" }, &.{}));
    const huge = try a.alloc(u8, test_size);
    defer a.free(huge);
    try std.testing.expectError(error.NoSpace, write(a, .{ .size = test_size, .volume_id = 0 }, &.{.{ .path = "big", .data = huge }}));
}

test "the geometry of the specification" {
    // 66,601 sectors: 1 sector for each cluster and at least 65,525
    // clusters.
    const g = try geometry(66601);
    try std.testing.expectEqual(@as(u32, 1), g.per_cluster);
    try std.testing.expect(g.clusters >= min_clusters);
    // The FATs have an entry for each cluster.
    try std.testing.expect(g.fat_sectors * 128 >= g.clusters + 2);
    try std.testing.expectEqual(@as(u32, 8), (try geometry(1 << 21)).per_cluster);
}

test "the time of an entry" {
    // 2023-11-14 22:13:20 UTC.
    const t = dosTime(1700000000);
    try std.testing.expectEqual(@as(u16, (43 << 9) | (11 << 5) | 14), t.date);
    try std.testing.expectEqual(@as(u16, (22 << 11) | (13 << 5) | 10), t.time);
    // Before 1980: 1980-01-01 00:00.
    try std.testing.expectEqual(DosTime{ .date = (1 << 5) | 1, .time = 0 }, dosTime(0));
}
