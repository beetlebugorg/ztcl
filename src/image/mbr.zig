//! The MBR partition table of a boot image (docs/dev/boot-images.md).
//!
//! The boot ROM of each Raspberry Pi reads an MBR, and the kernel of a VM
//! reads it too. `disk` puts each partition at a boundary of 1 MiB and
//! writes the table in sector 0, so the same partitions give the same
//! bytes. A partition entry has the start and the size in sectors of 512
//! bytes, and a CHS address for old readers: 255 heads and 63 sectors for
//! each track, or the largest address when the sector is past it.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

pub const sector = 512;
/// The start of each partition is a multiple of this count of sectors:
/// 1 MiB.
pub const alignment = 2048;

/// The types of partition of a boot image.
pub const Type = enum(u8) {
    /// FAT32 with LBA addresses: the boot partition.
    fat32_lba = 0x0c,
    /// A Linux file system: the root and the data partitions.
    linux = 0x83,
    _,
};

pub const Part = struct {
    type: Type,
    /// The bytes of the partition. The disk pads the last sector with
    /// zeros.
    data: []const u8,
    /// The active flag, which the BIOS of a PC reads. A Pi does not read
    /// it.
    active: bool = false,
    /// Free space after the data, in sectors, in the partition.
    extra: u32 = 0,
};

/// One entry of the table, as the disk has it.
pub const Entry = struct {
    active: bool,
    type: Type,
    start: u32,
    sectors: u32,
};

/// The disk with the table in sector 0 and each partition at the next
/// boundary of 1 MiB. `id` is the disk signature at byte 440, which Linux
/// shows as the PARTUUID prefix. At most 4 partitions.
pub fn disk(a: std.mem.Allocator, id: u32, parts: []const Part) ![]u8 {
    if (parts.len > 4) return error.TooManyPartitions;
    var entries: [4]Entry = undefined;
    var at: u64 = alignment;
    for (parts, 0..) |p, i| {
        const n = std.math.divCeil(u64, p.data.len, sector) catch unreachable;
        const size = n + p.extra;
        if (at + size > std.math.maxInt(u32)) return error.DiskTooLarge;
        entries[i] = .{ .active = p.active, .type = p.type, .start = @intCast(at), .sectors = @intCast(size) };
        at = std.mem.alignForward(u64, at + size, alignment);
    }
    const total: u64 = if (parts.len == 0) alignment else entries[parts.len - 1].start + @as(u64, entries[parts.len - 1].sectors);
    const out = try a.alloc(u8, @intCast(total * sector));
    @memset(out, 0);
    table(out[0..sector], id, entries[0..parts.len]);
    for (parts, entries[0..parts.len]) |p, e| @memcpy(out[@as(usize, e.start) * sector ..][0..p.data.len], p.data);
    return out;
}

/// Writes the table of `entries` into the first sector `s`. The code
/// area stays zero: the firmware of a Pi and the loaders of a VM do not
/// run it.
pub fn table(s: *[sector]u8, id: u32, entries: []const Entry) void {
    std.mem.writeInt(u32, s[440..444], id, .little);
    s[444] = 0;
    s[445] = 0;
    for (entries, 0..) |e, i| {
        const p = s[446 + 16 * i ..][0..16];
        p[0] = if (e.active) 0x80 else 0;
        p[1..4].* = chs(e.start);
        p[4] = @backingInt(e.type);
        p[5..8].* = chs(e.start + e.sectors - 1);
        std.mem.writeInt(u32, p[8..12], e.start, .little);
        std.mem.writeInt(u32, p[12..16], e.sectors, .little);
    }
    s[510] = 0x55;
    s[511] = 0xaa;
}

/// The CHS address of sector `lba` with 255 heads and 63 sectors for each
/// track, in the 3 bytes of an entry: the head, then the sector with the
/// two high bits of the cylinder, then the low 8 bits of the cylinder.
fn chs(lba: u32) [3]u8 {
    const per_cyl = 255 * 63;
    const cyl = lba / per_cyl;
    if (cyl > 1023) return .{ 0xfe, 0xff, 0xff };
    const head: u8 = @intCast((lba % per_cyl) / 63);
    const sec: u8 = @intCast(lba % 63 + 1);
    return .{ head, sec | @as(u8, @intCast((cyl >> 2) & 0xc0)), @intCast(cyl & 0xff) };
}

/// The entries of the table of the first sector `s`, for the tests and
/// `ztk image info`.
pub fn read(s: []const u8, out: *[4]Entry) ![]Entry {
    if (s.len < sector or s[510] != 0x55 or s[511] != 0xaa) return error.NoTable;
    var n: usize = 0;
    for (0..4) |i| {
        const p = s[446 + 16 * i ..][0..16];
        if (p[4] == 0) continue;
        out[n] = .{
            .active = p[0] == 0x80,
            .type = @fromBackingInt(@intCast(p[4])),
            .start = std.mem.readInt(u32, p[8..12], .little),
            .sectors = std.mem.readInt(u32, p[12..16], .little),
        };
        n += 1;
    }
    return out[0..n];
}

test "a disk of two partitions at boundaries of 1 MiB" {
    const a = std.testing.allocator;
    const boot = try a.alloc(u8, 3 * sector + 7);
    defer a.free(boot);
    @memset(boot, 0xb0);
    const root = "root";
    const img = try disk(a, 0x1234abcd, &.{
        .{ .type = .fat32_lba, .data = boot, .active = true },
        .{ .type = .linux, .data = root, .extra = 10 },
    });
    defer a.free(img);
    var buf: [4]Entry = undefined;
    const e = try read(img, &buf);
    try std.testing.expectEqual(@as(usize, 2), e.len);
    try std.testing.expectEqual(Entry{ .active = true, .type = .fat32_lba, .start = 2048, .sectors = 4 }, e[0]);
    try std.testing.expectEqual(Entry{ .active = false, .type = .linux, .start = 4096, .sectors = 11 }, e[1]);
    try std.testing.expectEqual(@as(usize, (4096 + 11) * sector), img.len);
    try std.testing.expectEqual(@as(u32, 0x1234abcd), std.mem.readInt(u32, img[440..444], .little));
    try std.testing.expectEqualSlices(u8, boot, img[2048 * sector ..][0..boot.len]);
    try std.testing.expectEqual(@as(u8, 0), img[2048 * sector + boot.len]);
    try std.testing.expectEqualStrings(root, img[4096 * sector ..][0..4]);
    // Each byte of the code area and of the gap is zero.
    for (img[0..440]) |b| try std.testing.expectEqual(@as(u8, 0), b);
    for (img[sector .. 2048 * sector]) |b| try std.testing.expectEqual(@as(u8, 0), b);
}

test "the CHS addresses of an entry" {
    // Sector 2048: cylinder 0, head 32, sector 33.
    try std.testing.expectEqual([3]u8{ 32, 33, 0 }, chs(2048));
    // Sector 16450559: cylinder 1023, head 254, sector 63, the last one.
    try std.testing.expectEqual([3]u8{ 254, 63 | 0xc0, 0xff }, chs(1024 * 255 * 63 - 1));
    try std.testing.expectEqual([3]u8{ 0xfe, 0xff, 0xff }, chs(1024 * 255 * 63));
}

test "more than 4 partitions is an error" {
    const p: Part = .{ .type = .linux, .data = "x" };
    try std.testing.expectError(error.TooManyPartitions, disk(std.testing.allocator, 0, &.{ p, p, p, p, p }));
}
