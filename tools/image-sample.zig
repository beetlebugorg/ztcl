//! Writes a sample boot disk with the image writers of `src/image/`, for
//! the checks of the tools of the system (tests/image-writers.sh).
//!
//!     zig build image-sample -- OUT
//!
//! OUT is the disk: an MBR with one FAT32 partition. OUT.fat is the
//! partition alone, and the folder OUT.files has each file of the
//! partition, to compare with what a reader of FAT gives.
//!
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const ztcl = @import("ztcl");
const fat = ztcl.image.fat;
const mbr = ztcl.image.mbr;

pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(a);
    if (args.len != 2) {
        std.debug.print("usage: image-sample OUT\n", .{});
        std.process.exit(2);
    }
    const out = args[1];

    // Data that spans clusters, a folder with more entries than one
    // cluster holds, long names, mixed case, an empty file, and UTF-8.
    const big = try a.alloc(u8, 200_000);
    for (big, 0..) |*b, i| b.* = @truncate(i *% 31 +% (i >> 8));
    var files: std.ArrayList(fat.File) = .empty;
    try files.appendSlice(a, &.{
        .{ .path = "config.txt", .data = "arm_64bit=1\nkernel=Image\n" },
        .{ .path = "cmdline.txt", .data = "console=ttyS0 root=/dev/vda2 ro\n" },
        .{ .path = "Image", .data = big },
        .{ .path = "bcm2712-rpi-5-b.dtb", .data = "device tree" },
        .{ .path = "README.TXT", .data = "upper case" },
        .{ .path = "Readme2.txt", .data = "mixed case" },
        .{ .path = "empty", .data = "" },
        .{ .path = "LICENSES/LICENCE.broadcom", .data = "licence text\n" },
        .{ .path = "LICENSES/deep/er/x.y", .data = "deep" },
        .{ .path = "caf\u{e9} menu.txt", .data = "utf-8 name" },
    });
    for (0..40) |i| try files.append(a, .{
        .path = try std.fmt.allocPrint(a, "overlays/overlay-number-{d:0>3}.dtbo", .{i}),
        .data = try std.fmt.allocPrint(a, "dtbo {d}\n", .{i}),
    });

    const part = try fat.write(a, .{ .size = 64 << 20, .volume_id = 0x1234abcd, .label = "BOOT", .time = 1700000000, .hidden = mbr.alignment }, files.items);
    const disk = try mbr.disk(a, 0xc0ffee01, &.{.{ .type = .fat32_lba, .data = part, .active = true }});

    const cwd = std.Io.Dir.cwd();
    try cwd.writeFile(io, .{ .sub_path = out, .data = disk });
    try cwd.writeFile(io, .{ .sub_path = try std.fmt.allocPrint(a, "{s}.fat", .{out}), .data = part });
    const dir = try std.fmt.allocPrint(a, "{s}.files", .{out});
    for (files.items) |f| {
        const path = try std.fs.path.join(a, &.{ dir, f.path });
        try cwd.createDirPath(io, std.fs.path.dirname(path).?);
        try cwd.writeFile(io, .{ .sub_path = path, .data = f.data });
    }
}
