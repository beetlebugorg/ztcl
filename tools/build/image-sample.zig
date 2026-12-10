//! Writes a sample boot disk with the image writers of `src/image/`, for
//! the checks of the tools of the system (the check image-writers of ./dev check).
//!
//!     zig build image-sample -- OUT
//!
//! OUT is the disk: an MBR with one FAT32 partition. OUT.fat is the
//! partition alone, and the folder OUT.files has each file of the
//! partition, to compare with what a reader of FAT gives. OUT.sqfs is a
//! squashfs root, and OUT.sqfs.files has its files, folders, and links.
//! OUT.verity is the root with its `dm-verity` tree after it, and
//! OUT.verity.txt has the words of `veritysetup verify`: the root hash,
//! the salt, the offset of the tree, and the count of data blocks.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const ztcl = @import("ztcl");
const fat = ztcl.image.fat;
const mbr = ztcl.image.mbr;
const squashfs = ztcl.image.squashfs;
const verity = ztcl.image.verity;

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

    // A root: a program with its execute bits, a folder of its own mode,
    // an empty folder, a link, data that deflates and data that does not,
    // and a folder with more entries than one metadata block.
    const noise = try a.alloc(u8, 300_000);
    var x: u32 = 1;
    for (noise, 0..) |*b, i| {
        x = x *% 1103515245 +% 12345;
        b.* = if (i < 150_000) @truncate(i % 50) else @truncate(x >> 16);
    }
    var root: std.ArrayList(squashfs.Entry) = .empty;
    try root.appendSlice(a, &.{
        .{ .path = "bin/ztk", .data = noise, .mode = 0o755 },
        .{ .path = "app/main.tcl", .data = "puts hello\n" },
        .{ .path = "app/empty", .data = "" },
        .{ .path = "app/boot.conf", .data = "boot gui\n", .mode = 0o600 },
        .{ .path = "fonts", .kind = .dir, .mode = 0o700 },
        .{ .path = "fonts/link", .kind = .symlink, .data = "../app/main.tcl" },
        .{ .path = "empty-dir", .kind = .dir },
    });
    for (0..600) |i| try root.append(a, .{
        .path = try std.fmt.allocPrint(a, "share/many/entry-with-a-long-name-{d:0>4}.txt", .{i}),
        .data = try std.fmt.allocPrint(a, "{d}\n", .{i}),
    });
    const sqfs = try squashfs.write(a, .{ .time = 1700000000 }, root.items);
    try cwd.writeFile(io, .{ .sub_path = try std.fmt.allocPrint(a, "{s}.sqfs", .{out}), .data = sqfs });
    const salt = "ztcl image-sample";
    const t = try verity.build(a, sqfs, salt);
    try cwd.writeFile(io, .{ .sub_path = try std.fmt.allocPrint(a, "{s}.verity", .{out}), .data = t.image });
    const words = try std.fmt.allocPrint(a, "{s} {x} {d} {d}\n", .{ &std.fmt.bytesToHex(t.root, .lower), salt, t.hash_offset, t.data_blocks });
    try cwd.writeFile(io, .{ .sub_path = try std.fmt.allocPrint(a, "{s}.verity.txt", .{out}), .data = words });
    const sdir = try std.fmt.allocPrint(a, "{s}.sqfs.files", .{out});
    try cwd.createDirPath(io, sdir);
    for (root.items) |e| {
        const path = try std.fs.path.join(a, &.{ sdir, e.path });
        switch (e.kind) {
            .dir => try cwd.createDirPath(io, path),
            .file => {
                try cwd.createDirPath(io, std.fs.path.dirname(path).?);
                try cwd.writeFile(io, .{ .sub_path = path, .data = e.data });
            },
            // A link of the list is a text file `NAME.link` with its
            // target, so the folder works on a system with no links.
            .symlink => {
                try cwd.createDirPath(io, std.fs.path.dirname(path).?);
                try cwd.writeFile(io, .{ .sub_path = try std.fmt.allocPrint(a, "{s}.link", .{path}), .data = e.data });
            },
        }
    }
}
