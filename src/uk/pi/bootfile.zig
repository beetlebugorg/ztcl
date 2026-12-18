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
    NoRoom,
};

/// A block device: whole sectors only.
pub const Dev = struct {
    ctx: ?*anyopaque = null,
    readFn: *const fn (ctx: ?*anyopaque, lba: u32, buf: []u8) bool,
    writeFn: *const fn (ctx: ?*anyopaque, lba: u32, buf: []const u8) bool,

    pub fn rd(d: Dev, lba: u32, buf: []u8) Error!void {
        if (!d.readFn(d.ctx, lba, buf)) return error.IoError;
    }
    pub fn wr(d: Dev, lba: u32, buf: []const u8) Error!void {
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
    fats: u32,
    fat_sectors: u32,
    /// FAT32: the sector of FSInfo, or 0.
    fsinfo_lba: u32,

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
        .fats = nfats,
        .fat_sectors = fatsz,
        .fsinfo_lba = if (fat32 and std.mem.readInt(u16, sec[48..][0..2], .little) != 0) start + std.mem.readInt(u16, sec[48..][0..2], .little) else 0,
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

/// Makes the file NAME in the root directory with SIZE bytes in one run
/// of free clusters, or gives the file that has the name. The data of
/// the clusters stays as it was: the owner of the file writes a header
/// of its own. The FAT chain goes first, in each copy of the FAT, then
/// the directory entry: a reset between them leaves only clusters with
/// no file, and no file with a bad chain. The free count of FSInfo
/// becomes "unknown", as the specification permits.
pub fn createContiguous(dev: Dev, name: []const u8, size: u32) Error!File {
    const v = try mount(dev);
    if (find(v, name)) |f| return f else |e| if (e != error.NotFound) return e;
    const want = try shortName(name);
    const per = v.spc * ss;
    const need = (size + per - 1) / per;
    if (need == 0) return error.BadName;
    const first = try freeRun(v, need);
    try chain(v, first, need);
    try addEntry(v, &want, first, size);
    if (v.fsinfo_lba != 0) {
        var sec: [ss]u8 = undefined;
        try dev.rd(v.fsinfo_lba, &sec);
        if (std.mem.readInt(u32, sec[0..4], .little) == 0x4161_5252) {
            std.mem.writeInt(u32, sec[488..][0..4], 0xffff_ffff, .little);
            std.mem.writeInt(u32, sec[492..][0..4], 0xffff_ffff, .little);
            try dev.wr(v.fsinfo_lba, &sec);
        }
    }
    return .{ .first = first, .size = size };
}

/// Makes the file NAME in the root directory with SIZE bytes of spaces
/// (0x20), or gives the file that has the name when its size is at least
/// SIZE (a smaller file gives `TooShort`). The clusters need not be
/// adjacent. A root directory of FAT32 that is full gets one more
/// cluster, zeroed (FAT specification, section 6, the root directory).
/// All checks of room go before the first write. The order of the writes
/// is the chain in each copy of the FAT (NumFATs, BPB), the data, and the
/// directory entry last: a reset between them leaves clusters with no
/// file. The counts of FSInfo become "unknown", as the specification
/// permits (FSInfo, FSI_Free_Count and FSI_Nxt_Free are hints).
pub fn create(dev: Dev, name: []const u8, size: u32) Error!File {
    const v = try mount(dev);
    if (find(v, name)) |f| {
        if (f.size >= size) return f;
        return error.TooShort;
    } else |e| if (e != error.NotFound) return e;
    const want = try shortName(name);
    const per = v.spc * ss;
    const need = (size + per - 1) / per;
    if (need == 0) return error.BadName;
    const slot = try findSlot(v);
    const extra: u32 = if (slot.lba == null) 1 else 0;
    if (!try hasFree(v, need + extra)) return error.NoRoom;
    // The new directory cluster first: the file then skips it.
    var dir_new: u32 = 0;
    if (extra == 1) {
        dir_new = (try nextFree(v, 2)).?;
        try setFatEntry(v, dir_new, eocValue(v));
    }
    const first = (try nextFree(v, 2)).?;
    var cur = first;
    var k: u32 = 1;
    while (k < need) : (k += 1) {
        const nx = (try nextFree(v, cur + 1)).?;
        try setFatEntry(v, cur, nx);
        cur = nx;
    }
    try setFatEntry(v, cur, eocValue(v));
    // The data: spaces in each sector of each cluster.
    var spaces: [ss]u8 = undefined;
    @memset(&spaces, ' ');
    var c: u32 = first;
    while (true) {
        var s: u32 = 0;
        while (s < v.spc) : (s += 1) try dev.wr(v.clusterLba(c) + s, &spaces);
        c = (try v.next(c)) orelse break;
    }
    var lba = slot.lba orelse 0;
    var off = slot.off;
    if (extra == 1) {
        var zero: [ss]u8 = undefined;
        @memset(&zero, 0);
        var s: u32 = 0;
        while (s < v.spc) : (s += 1) try dev.wr(v.clusterLba(dir_new) + s, &zero);
        try setFatEntry(v, slot.tail, dir_new);
        lba = v.clusterLba(dir_new);
        off = 0;
    }
    var sec: [ss]u8 = undefined;
    try dev.rd(lba, &sec);
    const e = sec[off..][0..32];
    @memset(e, 0);
    @memcpy(e[0..11], &want);
    e[11] = 0x20; // an archive file
    std.mem.writeInt(u16, e[20..22], @intCast(first >> 16), .little);
    std.mem.writeInt(u16, e[26..28], @intCast(first & 0xffff), .little);
    std.mem.writeInt(u32, e[28..32], size, .little);
    try dev.wr(lba, &sec);
    try invalidateFsinfo(v);
    return .{ .first = first, .size = size };
}

const Slot = struct {
    /// The sector of a free entry, or null when the root is full.
    lba: ?u32,
    off: usize,
    /// FAT32: the last cluster of the root directory.
    tail: u32,
};

/// The first free entry of the root directory (first byte 0x00 or 0xE5).
fn findSlot(v: Volume) Error!Slot {
    var sec: [ss]u8 = undefined;
    if (!v.fat32) {
        var s: u32 = 0;
        while (s < v.root_sectors) : (s += 1) {
            try v.dev.rd(v.root_lba + s, &sec);
            if (freeIn(&sec)) |o| return .{ .lba = v.root_lba + s, .off = o, .tail = 0 };
        }
        return error.NoRoom;
    }
    var c = v.root_cluster;
    while (true) {
        var s: u32 = 0;
        while (s < v.spc) : (s += 1) {
            try v.dev.rd(v.clusterLba(c) + s, &sec);
            if (freeIn(&sec)) |o| return .{ .lba = v.clusterLba(c) + s, .off = o, .tail = c };
        }
        c = (try v.next(c)) orelse return .{ .lba = null, .off = 0, .tail = c };
    }
}

fn freeIn(sec: *const [ss]u8) ?usize {
    var i: usize = 0;
    while (i < ss) : (i += 32) {
        if (sec[i] == 0 or sec[i] == 0xe5) return i;
    }
    return null;
}

fn eocValue(v: Volume) u32 {
    return if (v.fat32) 0x0fff_ffff else 0xffff;
}

/// The first free cluster at or after FROM, or null.
fn nextFree(v: Volume, from: u32) Error!?u32 {
    const per_sec: u32 = if (v.fat32) ss / 4 else ss / 2;
    var sec: [ss]u8 = undefined;
    var loaded: u32 = std.math.maxInt(u32);
    var c = from;
    while (c < v.clusters + 2) : (c += 1) {
        const s = c / per_sec;
        if (s != loaded) {
            try v.dev.rd(v.fat_lba + s, &sec);
            loaded = s;
        }
        if (fatEntry(v, &sec, c % per_sec) == 0) return c;
    }
    return null;
}

/// True when the FAT has at least N free clusters.
fn hasFree(v: Volume, n: u32) Error!bool {
    var got: u32 = 0;
    var c: u32 = 2;
    while (got < n) {
        c = (try nextFree(v, c)) orelse return false;
        got += 1;
        c += 1;
    }
    return true;
}

/// Sets the FAT entry of cluster C in each copy of the FAT. A FAT32
/// entry keeps its top 4 bits.
fn setFatEntry(v: Volume, c: u32, val: u32) Error!void {
    const off: u32 = if (v.fat32) c * 4 else c * 2;
    const s = off / ss;
    const o = off % ss;
    var sec: [ss]u8 = undefined;
    try v.dev.rd(v.fat_lba + s, &sec);
    if (v.fat32) {
        const old = std.mem.readInt(u32, sec[o..][0..4], .little);
        std.mem.writeInt(u32, sec[o..][0..4], (old & 0xf000_0000) | (val & 0x0fff_ffff), .little);
    } else std.mem.writeInt(u16, sec[o..][0..2], @intCast(val), .little);
    var f: u32 = 0;
    while (f < v.fats) : (f += 1) try v.dev.wr(v.fat_lba + f * v.fat_sectors + s, &sec);
}

fn invalidateFsinfo(v: Volume) Error!void {
    if (v.fsinfo_lba == 0) return;
    var sec: [ss]u8 = undefined;
    try v.dev.rd(v.fsinfo_lba, &sec);
    if (std.mem.readInt(u32, sec[0..4], .little) == 0x4161_5252) {
        std.mem.writeInt(u32, sec[488..][0..4], 0xffff_ffff, .little);
        std.mem.writeInt(u32, sec[492..][0..4], 0xffff_ffff, .little);
        try v.dev.wr(v.fsinfo_lba, &sec);
    }
}

fn fatEntry(v: Volume, sec: *const [ss]u8, k: usize) u32 {
    return if (v.fat32)
        std.mem.readInt(u32, sec[k * 4 ..][0..4], .little) & 0x0fff_ffff
    else
        std.mem.readInt(u16, sec[k * 2 ..][0..2], .little);
}

/// The first cluster of a run of NEED free clusters.
fn freeRun(v: Volume, need: u32) Error!u32 {
    const per_sec: u32 = if (v.fat32) ss / 4 else ss / 2;
    var sec: [ss]u8 = undefined;
    var run_start: u32 = 2;
    var run_len: u32 = 0;
    var loaded: u32 = std.math.maxInt(u32);
    var c: u32 = 2;
    while (c < v.clusters + 2) : (c += 1) {
        const s = c / per_sec;
        if (s != loaded) {
            try v.dev.rd(v.fat_lba + s, &sec);
            loaded = s;
        }
        if (fatEntry(v, &sec, c % per_sec) == 0) {
            if (run_len == 0) run_start = c;
            run_len += 1;
            if (run_len == need) return run_start;
        } else run_len = 0;
    }
    return error.NoRoom;
}

/// Writes the chain FIRST, FIRST+1, ... of N clusters in each FAT.
fn chain(v: Volume, first: u32, n: u32) Error!void {
    const per_sec: u32 = if (v.fat32) ss / 4 else ss / 2;
    var sec: [ss]u8 = undefined;
    var s = first / per_sec;
    const last_s = (first + n - 1) / per_sec;
    while (s <= last_s) : (s += 1) {
        try v.dev.rd(v.fat_lba + s, &sec);
        var k: u32 = 0;
        while (k < per_sec) : (k += 1) {
            const c = s * per_sec + k;
            if (c < first or c >= first + n) continue;
            const val: u32 = if (c == first + n - 1) (if (v.fat32) 0x0fff_ffff else 0xffff) else c + 1;
            if (v.fat32) {
                const old = std.mem.readInt(u32, sec[k * 4 ..][0..4], .little);
                std.mem.writeInt(u32, sec[k * 4 ..][0..4], (old & 0xf000_0000) | val, .little);
            } else std.mem.writeInt(u16, sec[k * 2 ..][0..2], @intCast(val), .little);
        }
        var f: u32 = 0;
        while (f < v.fats) : (f += 1) try v.dev.wr(v.fat_lba + f * v.fat_sectors + s, &sec);
    }
}

/// Writes a directory entry of a file in a free slot of the root.
fn addEntry(v: Volume, name: *const [11]u8, first: u32, size: u32) Error!void {
    var sec: [ss]u8 = undefined;
    if (!v.fat32) {
        var s: u32 = 0;
        while (s < v.root_sectors) : (s += 1) {
            if (try putEntry(v, v.root_lba + s, &sec, name, first, size)) return;
        }
        return error.NoRoom;
    }
    var c = v.root_cluster;
    while (true) {
        var s: u32 = 0;
        while (s < v.spc) : (s += 1) {
            if (try putEntry(v, v.clusterLba(c) + s, &sec, name, first, size)) return;
        }
        c = (try v.next(c)) orelse return error.NoRoom;
    }
}

fn putEntry(v: Volume, lba: u32, sec: *[ss]u8, name: *const [11]u8, first: u32, size: u32) Error!bool {
    try v.dev.rd(lba, sec);
    var i: usize = 0;
    while (i < ss) : (i += 32) {
        if (sec[i] != 0 and sec[i] != 0xe5) continue;
        const e = sec[i..][0..32];
        @memset(e, 0);
        @memcpy(e[0..11], name);
        e[11] = 0x20; // an archive file
        std.mem.writeInt(u16, e[20..22], @intCast(first >> 16), .little);
        std.mem.writeInt(u16, e[26..28], @intCast(first & 0xffff), .little);
        std.mem.writeInt(u32, e[28..32], size, .little);
        try v.dev.wr(lba, sec);
        return true;
    }
    return false;
}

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

test "a contiguous file goes in the first free run, in both FATs, and reads back" {
    const gpa = std.testing.allocator;
    const bytes = try buildImage(gpa);
    defer gpa.free(bytes);
    var img = Img{ .bytes = bytes, .gpa = gpa };
    defer img.writes.deinit(gpa);
    // 10000 bytes: 5 clusters of 2048. Clusters 3-9 are free: the run
    // starts at 3.
    const f = try createContiguous(img.dev(), "tclos.dat", 10000);
    try std.testing.expectEqual(@as(u32, 3), f.first);
    const v = try mount(img.dev());
    for (0..2) |k| {
        const o = (t_start + t_res + k * t_fatsz) * ss;
        for (3..7) |c| try std.testing.expectEqual(@as(u32, @intCast(c + 1)), std.mem.readInt(u32, bytes[o + c * 4 ..][0..4], .little));
        try std.testing.expectEqual(@as(u32, 0x0fff_ffff), std.mem.readInt(u32, bytes[o + 7 * 4 ..][0..4], .little));
    }
    const g = try find(v, "TCLOS.DAT");
    try std.testing.expectEqual(f.first, g.first);
    try std.testing.expectEqual(@as(u32, 10000), g.size);
    // A second call gives the same file and writes nothing.
    const before = img.writes.items.len;
    _ = try createContiguous(img.dev(), "TCLOS.DAT", 10000);
    try std.testing.expectEqual(before, img.writes.items.len);
    // A file larger than the free run before cluster 10 starts after 30.
    const h = try createContiguous(img.dev(), "big.dat", 40 * 2048);
    try std.testing.expectEqual(@as(u32, 31), h.first);
}

fn fatsEqual(bytes: []const u8) bool {
    const a = (t_start + t_res) * ss;
    return std.mem.eql(u8, bytes[a..][0 .. t_fatsz * ss], bytes[a + t_fatsz * ss ..][0 .. t_fatsz * ss]);
}

test "create makes a file of spaces that reads and writes back" {
    const gpa = std.testing.allocator;
    const bytes = try buildImage(gpa);
    defer gpa.free(bytes);
    var img = Img{ .bytes = bytes, .gpa = gpa };
    defer img.writes.deinit(gpa);
    const f = try create(img.dev(), "wifi.txt", 256);
    try std.testing.expectEqual(@as(u32, 256), f.size);
    var out: [256]u8 = undefined;
    try readPart(img.dev(), "WIFI.TXT", &out);
    for (out) |b| try std.testing.expectEqual(@as(u8, ' '), b);
    try writeInPlace(img.dev(), "WIFI.TXT", "ssid=home\n");
    try readPart(img.dev(), "WIFI.TXT", &out);
    try std.testing.expectEqualSlices(u8, "ssid=home\n", out[0..10]);
    try std.testing.expectEqual(@as(u8, ' '), out[10]);
    try std.testing.expect(fatsEqual(bytes));
    // A second call gives the same file and writes nothing.
    const n = img.writes.items.len;
    const g = try create(img.dev(), "WIFI.TXT", 100);
    try std.testing.expectEqual(f.first, g.first);
    try std.testing.expectEqual(n, img.writes.items.len);
    // A larger size for an existing smaller file is an error.
    try std.testing.expectError(error.TooShort, create(img.dev(), "WIFI.TXT", 257));
    // Two clusters that are not adjacent: size 5000 needs 3 clusters.
    const h = try create(img.dev(), "big.bin", 5000);
    var big: [5000]u8 = undefined;
    try readPart(img.dev(), "BIG.BIN", &big);
    for (big) |b| try std.testing.expectEqual(@as(u8, ' '), b);
    try std.testing.expect(h.first != f.first);
    try std.testing.expect(fatsEqual(bytes));
}

test "create extends a full root directory" {
    const gpa = std.testing.allocator;
    const bytes = try buildImage(gpa);
    defer gpa.free(bytes);
    var img = Img{ .bytes = bytes, .gpa = gpa };
    defer img.writes.deinit(gpa);
    // Cluster 2 has 4 sectors of 16 entries: fill slots 2 to 63.
    var nm: [11]u8 = "F0      DAT".*;
    for (2..64) |i| {
        nm[1] = @intCast('A' + i / 26);
        nm[2] = @intCast('A' + i % 26);
        dirEntry(bytes, i, &nm, 30, 700);
    }
    const f = try create(img.dev(), "wifi.txt", 256);
    const v = try mount(img.dev());
    // The root chain is now 2 -> the new cluster 3; the file has cluster 4.
    try std.testing.expectEqual(@as(?u32, 3), try v.next(2));
    try std.testing.expectEqual(@as(u32, 4), f.first);
    const g = try find(v, "WIFI.TXT");
    try std.testing.expectEqual(f.first, g.first);
    var out: [256]u8 = undefined;
    try readPart(img.dev(), "WIFI.TXT", &out);
    for (out) |b| try std.testing.expectEqual(@as(u8, ' '), b);
    try std.testing.expect(fatsEqual(bytes));
}

test "create with no free cluster changes nothing" {
    const gpa = std.testing.allocator;
    const bytes = try buildImage(gpa);
    defer gpa.free(bytes);
    var img = Img{ .bytes = bytes, .gpa = gpa };
    defer img.writes.deinit(gpa);
    var c: u32 = 3;
    while (c < t_clusters + 2) : (c += 1) {
        if (c == 10 or c == 11 or c == 20 or c == 30) continue;
        setFat(bytes, c, 0x0fff_ffff);
    }
    const before = try gpa.dupe(u8, bytes);
    defer gpa.free(before);
    try std.testing.expectError(error.NoRoom, create(img.dev(), "wifi.txt", 256));
    try std.testing.expectEqual(@as(usize, 0), img.writes.items.len);
    try std.testing.expectEqualSlices(u8, before, bytes);
}
