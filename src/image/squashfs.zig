//! A squashfs 4.0 writer for the read-only root of a boot image
//! (docs/dev/boot-images.md): the runtime, the app payload, and the
//! fonts.
//!
//! `write` makes the file system in memory from a list of files, folders,
//! and symbolic links. The same entries give the same bytes: the entries
//! of each folder are in the order of their names, the owner of each is
//! root, and each has the one time of `Options.time`. The compressor is
//! gzip (zlib streams, `CONFIG_SQUASHFS_ZLIB` in the kernel of the VM).
//! A block that deflate does not make smaller is stored with the bit of
//! an uncompressed block.
//!
//! The image has no fragments, no extended attributes, and no export
//! table: the last block of a file is a short block, and the kernel finds
//! an inode through its folder only. The order of the parts is the
//! superblock, the data blocks, the inode table, the directory table,
//! and the ID table. The inode numbers go in post-order, so the root has
//! the highest number and each entry of a folder has a higher number than
//! the entry before it.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

pub const magic: u32 = 0x73717368;
const superblock_size = 96;
/// The uncompressed size of a metadata block.
const meta_size = 8192;
const meta_uncompressed: u16 = 0x8000;
/// The bit of an uncompressed data block in a size of the block list.
const data_uncompressed: u32 = 1 << 24;
const no_fragment: u32 = 0xffffffff;
const no_table: u64 = 0xffffffffffffffff;
const zlib_id = 1;

const flag_noi = 0x0001;
const flag_nod = 0x0002;
const flag_no_frag = 0x0010;
const flag_no_xattr = 0x0200;
const flag_noid = 0x0800;

pub const Kind = enum { file, dir, symlink };

/// The types of inode of this writer: the basic forms.
const ino_dir = 1;
const ino_file = 2;
const ino_symlink = 3;

pub const Entry = struct {
    /// The path in the file system, with `/` between the names.
    path: []const u8,
    kind: Kind = .file,
    /// The bytes of a file, or the target of a symbolic link.
    data: []const u8 = "",
    /// The permission bits. Null gives 0644 to a file, 0755 to a folder,
    /// and 0777 to a link.
    mode: ?u16 = null,
};

pub const Options = struct {
    /// The time of each inode and of the superblock, in seconds since
    /// 1970.
    time: u32 = 0,
    /// The size of a data block: a power of two from 4 KiB to 1 MiB.
    block_size: u32 = 128 * 1024,
    /// Deflate the blocks. False stores each block as it is.
    compress: bool = true,
};

pub const Error = error{
    OutOfMemory,
    BadName,
    BadBlockSize,
    DuplicatePath,
    FolderTooLarge,
    ImageTooLarge,
};

const Node = struct {
    name: []const u8,
    kind: Kind,
    data: []const u8 = "",
    mode: u16,
    /// True for a folder of an entry of the list, false for a folder
    /// that only a path made.
    named: bool = false,
    children: std.ArrayList(*Node) = .empty,
    ino: u32 = 0,
    /// The reference of the inode: the start of its metadata block in the
    /// inode table, shifted left 16, and its offset in the block.
    ref: u64 = 0,
    /// The offset of the first data block in the image, and the size of
    /// each block as the block list has it.
    start: u32 = 0,
    blocks: []u32 = &.{},
};

/// A table of metadata blocks: the blocks so far in `out`, and the bytes
/// of the open block in `cur`.
const Meta = struct {
    out: std.ArrayList(u8) = .empty,
    cur: std.ArrayList(u8) = .empty,
    compress: bool,

    fn ref(m: *const Meta) u64 {
        return (@as(u64, m.out.items.len) << 16) | m.cur.items.len;
    }

    fn write(m: *Meta, a: std.mem.Allocator, bytes: []const u8) Error!void {
        var rest = bytes;
        while (rest.len > 0) {
            const n = @min(rest.len, meta_size - m.cur.items.len);
            try m.cur.appendSlice(a, rest[0..n]);
            rest = rest[n..];
            if (m.cur.items.len == meta_size) try m.flush(a);
        }
    }

    fn flush(m: *Meta, a: std.mem.Allocator) Error!void {
        if (m.cur.items.len == 0) return;
        const z = if (m.compress) try zlib(a, m.cur.items) else null;
        if (z) |c| {
            try m.header(a, @intCast(c.len));
            try m.out.appendSlice(a, c);
        } else {
            try m.header(a, @as(u16, @intCast(m.cur.items.len)) | meta_uncompressed);
            try m.out.appendSlice(a, m.cur.items);
        }
        m.cur.clearRetainingCapacity();
    }

    fn header(m: *Meta, a: std.mem.Allocator, h: u16) Error!void {
        var b: [2]u8 = undefined;
        std.mem.writeInt(u16, &b, h, .little);
        try m.out.appendSlice(a, &b);
    }
};

/// The zlib stream of `data`, or null when it is not smaller than the
/// data.
fn zlib(a: std.mem.Allocator, data: []const u8) Error!?[]u8 {
    var w: std.Io.Writer.Allocating = try .initCapacity(a, data.len + 64);
    var window: [std.compress.flate.max_window_len]u8 = undefined;
    var c = std.compress.flate.Compress.init(&w.writer, &window, .zlib, .default) catch return error.OutOfMemory;
    c.writer.writeAll(data) catch return error.OutOfMemory;
    c.finish() catch return error.OutOfMemory;
    const out = w.written();
    if (out.len >= data.len) return null;
    return out;
}

/// The file system with `entries`, padded to a multiple of 4 KiB. Each
/// folder of a path is made, with mode 0755 unless an entry of the list
/// names it.
pub fn write(a: std.mem.Allocator, opts: Options, entries: []const Entry) Error![]u8 {
    if (opts.block_size < 4096 or opts.block_size > 1 << 20 or !std.math.isPowerOfTwo(opts.block_size)) return error.BadBlockSize;
    var arena_state = std.heap.ArenaAllocator.init(a);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const root = try arena.create(Node);
    root.* = .{ .name = "", .kind = .dir, .mode = 0o755 };
    for (entries) |e| try add(arena, root, e);
    sortTree(root);
    var count: u32 = 0;
    number(root, &count);

    var w: Writer = .{
        .a = arena,
        .opts = opts,
        .inodes = .{ .compress = opts.compress },
        .dirs = .{ .compress = opts.compress },
    };
    try w.out.appendNTimes(arena, 0, superblock_size);
    try w.data(root);
    try w.dir(root, count + 1);
    try w.inodes.flush(arena);
    try w.dirs.flush(arena);

    const inode_start = w.out.items.len;
    try w.out.appendSlice(arena, w.inodes.out.items);
    const dir_start = w.out.items.len;
    try w.out.appendSlice(arena, w.dirs.out.items);
    // The ID table: one metadata block with the ID 0, then the index of
    // the block.
    const ids_block = w.out.items.len;
    var ids: Meta = .{ .compress = false };
    try ids.write(arena, &.{ 0, 0, 0, 0 });
    try ids.flush(arena);
    try w.out.appendSlice(arena, ids.out.items);
    const id_start = w.out.items.len;
    var index: [8]u8 = undefined;
    std.mem.writeInt(u64, &index, ids_block, .little);
    try w.out.appendSlice(arena, &index);
    const used = w.out.items.len;
    if (used > std.math.maxInt(u32)) return error.ImageTooLarge;

    const sb = w.out.items[0..superblock_size];
    std.mem.writeInt(u32, sb[0..4], magic, .little);
    std.mem.writeInt(u32, sb[4..8], count, .little);
    std.mem.writeInt(u32, sb[8..12], opts.time, .little);
    std.mem.writeInt(u32, sb[12..16], opts.block_size, .little);
    std.mem.writeInt(u32, sb[16..20], 0, .little);
    std.mem.writeInt(u16, sb[20..22], zlib_id, .little);
    std.mem.writeInt(u16, sb[22..24], std.math.log2_int(u32, opts.block_size), .little);
    const raw: u16 = if (opts.compress) 0 else flag_noi | flag_nod | flag_noid;
    std.mem.writeInt(u16, sb[24..26], raw | flag_no_frag | flag_no_xattr, .little);
    std.mem.writeInt(u16, sb[26..28], 1, .little);
    std.mem.writeInt(u16, sb[28..30], 4, .little);
    std.mem.writeInt(u16, sb[30..32], 0, .little);
    std.mem.writeInt(u64, sb[32..40], root.ref, .little);
    std.mem.writeInt(u64, sb[40..48], used, .little);
    std.mem.writeInt(u64, sb[48..56], id_start, .little);
    std.mem.writeInt(u64, sb[56..64], no_table, .little);
    std.mem.writeInt(u64, sb[64..72], inode_start, .little);
    std.mem.writeInt(u64, sb[72..80], dir_start, .little);
    // No fragments: the start of the fragment table is the end of the
    // directory table.
    std.mem.writeInt(u64, sb[80..88], ids_block, .little);
    std.mem.writeInt(u64, sb[88..96], no_table, .little);

    const out = try a.alloc(u8, std.mem.alignForward(usize, used, 4096));
    @memcpy(out[0..used], w.out.items);
    @memset(out[used..], 0);
    return out;
}

fn add(arena: std.mem.Allocator, root: *Node, e: Entry) Error!void {
    var dir = root;
    var parts = std.mem.splitScalar(u8, e.path, '/');
    var name = parts.next().?;
    while (parts.next()) |rest| {
        try checkName(name);
        const sub = find(dir, name) orelse blk: {
            const n = try arena.create(Node);
            n.* = .{ .name = name, .kind = .dir, .mode = 0o755 };
            try dir.children.append(arena, n);
            break :blk n;
        };
        if (sub.kind != .dir) return error.DuplicatePath;
        dir = sub;
        name = rest;
    }
    try checkName(name);
    const mode = (e.mode orelse switch (e.kind) {
        .file => @as(u16, 0o644),
        .dir => 0o755,
        .symlink => 0o777,
    }) & 0o7777;
    if (find(dir, name)) |old| {
        // A folder that a path made before its own entry gets the mode of
        // the entry.
        if (old.kind == .dir and e.kind == .dir and !old.named) {
            old.mode = mode;
            old.named = true;
            return;
        }
        return error.DuplicatePath;
    }
    if (e.kind == .symlink and e.data.len == 0) return error.BadName;
    const n = try arena.create(Node);
    n.* = .{ .name = name, .kind = e.kind, .data = e.data, .mode = mode };
    if (e.kind == .dir) n.named = true;
    try dir.children.append(arena, n);
}

fn find(dir: *Node, name: []const u8) ?*Node {
    for (dir.children.items) |c| if (std.mem.eql(u8, c.name, name)) return c;
    return null;
}

/// A name of 1 to 256 bytes with no `/` and no NUL, and not `.` or `..`.
fn checkName(name: []const u8) Error!void {
    if (name.len == 0 or name.len > 256) return error.BadName;
    if (std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) return error.BadName;
    if (std.mem.indexOfScalar(u8, name, 0) != null) return error.BadName;
}

fn sortTree(dir: *Node) void {
    std.mem.sort(*Node, dir.children.items, {}, struct {
        fn less(_: void, x: *Node, y: *Node) bool {
            return std.mem.lessThan(u8, x.name, y.name);
        }
    }.less);
    for (dir.children.items) |c| if (c.kind == .dir) sortTree(c);
}

/// The inode numbers in post-order, from 1.
fn number(dir: *Node, count: *u32) void {
    for (dir.children.items) |c| {
        if (c.kind == .dir) {
            number(c, count);
        } else {
            count.* += 1;
            c.ino = count.*;
        }
    }
    count.* += 1;
    dir.ino = count.*;
}

const Writer = struct {
    a: std.mem.Allocator,
    opts: Options,
    out: std.ArrayList(u8) = .empty,
    inodes: Meta,
    dirs: Meta,

    /// The data blocks of each file below `folder`, in the order of the
    /// tree.
    fn data(w: *Writer, folder: *Node) Error!void {
        for (folder.children.items) |c| switch (c.kind) {
            .dir => try w.data(c),
            .symlink => {},
            .file => {
                if (w.out.items.len > std.math.maxInt(u32)) return error.ImageTooLarge;
                c.start = @intCast(w.out.items.len);
                const n = std.math.divCeil(usize, c.data.len, w.opts.block_size) catch unreachable;
                c.blocks = try w.a.alloc(u32, n);
                for (c.blocks, 0..) |*size, i| {
                    const block = c.data[i * w.opts.block_size ..][0..@min(w.opts.block_size, c.data.len - i * w.opts.block_size)];
                    const z = if (w.opts.compress) try zlib(w.a, block) else null;
                    if (z) |bytes| {
                        try w.out.appendSlice(w.a, bytes);
                        size.* = @intCast(bytes.len);
                    } else {
                        try w.out.appendSlice(w.a, block);
                        size.* = @as(u32, @intCast(block.len)) | data_uncompressed;
                    }
                }
            },
        };
    }

    /// The inodes below `dir`, its listing, and its inode, in post-order.
    fn dir(w: *Writer, d: *Node, parent: u32) Error!void {
        var subdirs: u32 = 0;
        for (d.children.items) |c| switch (c.kind) {
            .dir => {
                subdirs += 1;
                try w.dir(c, d.ino);
            },
            .file => {
                c.ref = w.inodes.ref();
                var b: [32]u8 = undefined;
                w.inodeHeader(b[0..16], ino_file, c);
                std.mem.writeInt(u32, b[16..20], c.start, .little);
                std.mem.writeInt(u32, b[20..24], no_fragment, .little);
                std.mem.writeInt(u32, b[24..28], 0, .little);
                if (c.data.len > std.math.maxInt(u32)) return error.ImageTooLarge;
                std.mem.writeInt(u32, b[28..32], @intCast(c.data.len), .little);
                try w.inodes.write(w.a, &b);
                for (c.blocks) |size| {
                    var s: [4]u8 = undefined;
                    std.mem.writeInt(u32, &s, size, .little);
                    try w.inodes.write(w.a, &s);
                }
            },
            .symlink => {
                c.ref = w.inodes.ref();
                var b: [24]u8 = undefined;
                w.inodeHeader(b[0..16], ino_symlink, c);
                std.mem.writeInt(u32, b[16..20], 1, .little);
                std.mem.writeInt(u32, b[20..24], @intCast(c.data.len), .little);
                try w.inodes.write(w.a, &b);
                try w.inodes.write(w.a, c.data);
            },
        };

        // The listing: runs of entries under a header, each run with the
        // inodes of one metadata block and inode numbers within the range
        // of a 16-bit offset, at most 256 entries.
        const listing = w.dirs.ref();
        var size: usize = 0;
        var i: usize = 0;
        const kids = d.children.items;
        while (i < kids.len) {
            const block: u32 = @intCast(kids[i].ref >> 16);
            const base = kids[i].ino;
            var j = i;
            while (j < kids.len and j - i < 256 and kids[j].ref >> 16 == block and kids[j].ino - base <= std.math.maxInt(i16)) j += 1;
            var h: [12]u8 = undefined;
            std.mem.writeInt(u32, h[0..4], @intCast(j - i - 1), .little);
            std.mem.writeInt(u32, h[4..8], block, .little);
            std.mem.writeInt(u32, h[8..12], base, .little);
            try w.dirs.write(w.a, &h);
            size += h.len;
            for (kids[i..j]) |c| {
                var e: [8]u8 = undefined;
                std.mem.writeInt(u16, e[0..2], @intCast(c.ref & 0xffff), .little);
                std.mem.writeInt(i16, e[2..4], @intCast(c.ino - base), .little);
                std.mem.writeInt(u16, e[4..6], switch (c.kind) {
                    .dir => ino_dir,
                    .file => ino_file,
                    .symlink => ino_symlink,
                }, .little);
                std.mem.writeInt(u16, e[6..8], @intCast(c.name.len - 1), .little);
                try w.dirs.write(w.a, &e);
                try w.dirs.write(w.a, c.name);
                size += e.len + c.name.len;
            }
            i = j;
        }
        // A basic folder inode has a 16-bit size: the listing and 3.
        if (size + 3 > std.math.maxInt(u16)) return error.FolderTooLarge;

        d.ref = w.inodes.ref();
        var b: [32]u8 = undefined;
        w.inodeHeader(b[0..16], ino_dir, d);
        std.mem.writeInt(u32, b[16..20], @intCast(listing >> 16), .little);
        std.mem.writeInt(u32, b[20..24], 2 + subdirs, .little);
        std.mem.writeInt(u16, b[24..26], @intCast(size + 3), .little);
        std.mem.writeInt(u16, b[26..28], @intCast(listing & 0xffff), .little);
        std.mem.writeInt(u32, b[28..32], parent, .little);
        try w.inodes.write(w.a, &b);
    }

    fn inodeHeader(w: *const Writer, b: *[16]u8, kind: u16, n: *const Node) void {
        std.mem.writeInt(u16, b[0..2], kind, .little);
        std.mem.writeInt(u16, b[2..4], n.mode, .little);
        std.mem.writeInt(u16, b[4..6], 0, .little);
        std.mem.writeInt(u16, b[6..8], 0, .little);
        std.mem.writeInt(u32, b[8..12], w.opts.time, .little);
        std.mem.writeInt(u32, b[12..16], n.ino, .little);
    }
};

// ------------------------------------------------------------- the tests

/// A reader of the images of `write`, for the tests: each entry with its
/// kind, mode, and data, with the checks of the format on the way.
const Reader = struct {
    a: std.mem.Allocator,
    img: []const u8,
    block_size: u32,
    count: u32,
    inodes: Table,
    dirs: Table,
    seen: std.AutoHashMapUnmanaged(u32, void) = .empty,

    /// A metadata table read into one buffer, with the offset in the
    /// buffer of each block by its start in the table.
    const Table = struct {
        bytes: []u8,
        starts: std.AutoHashMapUnmanaged(u64, usize),

        fn at(t: Table, ref: u64) !usize {
            const base = t.starts.get(ref >> 16) orelse return error.BadRef;
            return base + (ref & 0xffff);
        }
    };

    fn init(a: std.mem.Allocator, img: []const u8) !Reader {
        const t = std.testing;
        try t.expectEqual(magic, std.mem.readInt(u32, img[0..4], .little));
        try t.expectEqual(@as(u16, 4), std.mem.readInt(u16, img[28..30], .little));
        try t.expectEqual(@as(u16, zlib_id), std.mem.readInt(u16, img[20..22], .little));
        try t.expectEqual(@as(u32, 0), std.mem.readInt(u32, img[16..20], .little));
        try t.expectEqual(@as(usize, 0), img.len % 4096);
        const used = std.mem.readInt(u64, img[40..48], .little);
        const inode_start = std.mem.readInt(u64, img[64..72], .little);
        const dir_start = std.mem.readInt(u64, img[72..80], .little);
        const id_start = std.mem.readInt(u64, img[48..56], .little);
        const ids_block = std.mem.readInt(u64, img[id_start..][0..8], .little);
        try t.expect(inode_start < dir_start and dir_start <= ids_block and ids_block < id_start and id_start + 8 == used);
        // One ID, 0.
        try t.expectEqual(@as(u16, 1), std.mem.readInt(u16, img[26..28], .little));
        const ids = try readTable(a, img[ids_block..id_start]);
        try t.expectEqualSlices(u8, &.{ 0, 0, 0, 0 }, ids.bytes);
        const block_size = std.mem.readInt(u32, img[12..16], .little);
        try t.expectEqual(@as(u16, std.math.log2_int(u32, block_size)), std.mem.readInt(u16, img[22..24], .little));
        return .{
            .a = a,
            .img = img,
            .block_size = block_size,
            .count = std.mem.readInt(u32, img[4..8], .little),
            .inodes = try readTable(a, img[inode_start..dir_start]),
            .dirs = try readTable(a, img[dir_start..ids_block]),
        };
    }

    fn readTable(a: std.mem.Allocator, raw: []const u8) !Table {
        var bytes: std.ArrayList(u8) = .empty;
        var starts: std.AutoHashMapUnmanaged(u64, usize) = .empty;
        var p: usize = 0;
        while (p < raw.len) {
            try starts.put(a, p, bytes.items.len);
            const h = std.mem.readInt(u16, raw[p..][0..2], .little);
            const n = h & 0x7fff;
            const body = raw[p + 2 ..][0..n];
            const block = if (h & meta_uncompressed != 0) body else try inflate(a, body);
            // Each block but the last is full.
            if (p + 2 + n < raw.len) try std.testing.expectEqual(@as(usize, meta_size), block.len);
            try bytes.appendSlice(a, block);
            p += 2 + n;
        }
        return .{ .bytes = bytes.items, .starts = starts };
    }

    fn inflate(a: std.mem.Allocator, z: []const u8) ![]u8 {
        var r: std.Io.Reader = .fixed(z);
        var window: [std.compress.flate.max_window_len]u8 = undefined;
        var d: std.compress.flate.Decompress = .init(&r, .zlib, &window);
        return d.reader.allocRemaining(a, .unlimited);
    }

    /// The entries below the folder of inode `ref`, as paths in `list`.
    fn walk(r: *Reader, ref: u64, parent: u32, prefix: []const u8, list: *std.ArrayList(Entry)) !u32 {
        const t = std.testing;
        const p = try r.inodes.at(ref);
        const ino = r.inodes.bytes[p..];
        try t.expectEqual(@as(u16, ino_dir), std.mem.readInt(u16, ino[0..2], .little));
        const self = std.mem.readInt(u32, ino[12..16], .little);
        try r.number(self);
        const start = std.mem.readInt(u32, ino[16..20], .little);
        const nlink = std.mem.readInt(u32, ino[20..24], .little);
        const size = std.mem.readInt(u16, ino[24..26], .little);
        const offset = std.mem.readInt(u16, ino[26..28], .little);
        try t.expectEqual(parent, std.mem.readInt(u32, ino[28..32], .little));
        // An empty folder has size 3 and no listing to read.
        var q: usize = if (size == 3) 0 else try r.dirs.at((@as(u64, start) << 16) | offset);
        const end = q + size - 3;
        var subdirs: u32 = 0;
        var last: []const u8 = "";
        while (q < end) {
            const h = r.dirs.bytes[q..][0..12];
            const n = std.mem.readInt(u32, h[0..4], .little) + 1;
            try t.expect(n <= 256);
            const block = std.mem.readInt(u32, h[4..8], .little);
            const base = std.mem.readInt(u32, h[8..12], .little);
            q += 12;
            for (0..n) |_| {
                const e = r.dirs.bytes[q..][0..8];
                const off = std.mem.readInt(u16, e[0..2], .little);
                const delta = std.mem.readInt(i16, e[2..4], .little);
                const kind = std.mem.readInt(u16, e[4..6], .little);
                const name = r.dirs.bytes[q + 8 ..][0 .. @as(usize, std.mem.readInt(u16, e[6..8], .little)) + 1];
                q += 8 + name.len;
                // The names of a folder are in order.
                try t.expect(std.mem.lessThan(u8, last, name));
                last = name;
                const child_ref = (@as(u64, block) << 16) | off;
                const cp = try r.inodes.at(child_ref);
                const ci = r.inodes.bytes[cp..];
                try t.expectEqual(kind, std.mem.readInt(u16, ci[0..2], .little));
                const number_of = std.mem.readInt(u32, ci[12..16], .little);
                try t.expectEqual(@as(i64, base) + delta, number_of);
                const path = if (prefix.len == 0) try r.a.dupe(u8, name) else try std.fmt.allocPrint(r.a, "{s}/{s}", .{ prefix, name });
                const mode = std.mem.readInt(u16, ci[2..4], .little);
                switch (kind) {
                    ino_dir => {
                        subdirs += 1;
                        try list.append(r.a, .{ .path = path, .kind = .dir, .mode = mode });
                        try t.expectEqual(self, try r.walk(child_ref, self, path, list));
                    },
                    ino_file => {
                        try r.number(number_of);
                        try list.append(r.a, .{ .path = path, .data = try r.fileData(ci), .mode = mode });
                    },
                    ino_symlink => {
                        try r.number(number_of);
                        const len = std.mem.readInt(u32, ci[20..24], .little);
                        try list.append(r.a, .{ .path = path, .kind = .symlink, .data = ci[24..][0..len], .mode = mode });
                    },
                    else => return error.BadKind,
                }
            }
        }
        try t.expectEqual(end, q);
        try t.expectEqual(2 + subdirs, nlink);
        return parent;
    }

    fn number(r: *Reader, n: u32) !void {
        try std.testing.expect(n >= 1 and n <= r.count);
        // getOrPut: a set of a test.
        const gop = try r.seen.getOrPut(r.a, n);
        try std.testing.expect(!gop.found_existing);
    }

    fn fileData(r: *Reader, ci: []const u8) ![]u8 {
        var start: usize = std.mem.readInt(u32, ci[16..20], .little);
        try std.testing.expectEqual(no_fragment, std.mem.readInt(u32, ci[20..24], .little));
        const size = std.mem.readInt(u32, ci[28..32], .little);
        const n = (size + r.block_size - 1) / r.block_size;
        var out: std.ArrayList(u8) = .empty;
        for (0..n) |i| {
            const s = std.mem.readInt(u32, ci[32 + 4 * i ..][0..4], .little);
            const len = s & ~data_uncompressed;
            const raw = r.img[start..][0..len];
            const block = if (s & data_uncompressed != 0) raw else try inflate(r.a, raw);
            const want = @min(r.block_size, size - i * r.block_size);
            try std.testing.expectEqual(@as(usize, want), block.len);
            try out.appendSlice(r.a, block);
            start += len;
        }
        return out.items;
    }
};

fn expectImage(a: std.mem.Allocator, img: []const u8, want: []const Entry) !void {
    var r = try Reader.init(a, img);
    var got: std.ArrayList(Entry) = .empty;
    const root = std.mem.readInt(u64, img[32..40], .little);
    _ = try r.walk(root, r.count + 1, "", &got);
    // Each inode number from 1 to the count, once.
    try std.testing.expectEqual(@as(usize, r.count), r.seen.count());
    for (want) |w| {
        const g = for (got.items) |g| {
            if (std.mem.eql(u8, g.path, w.path)) break g;
        } else {
            std.debug.print("missing {s}\n", .{w.path});
            return error.TestExpectedEqual;
        };
        try std.testing.expectEqual(w.kind, g.kind);
        if (w.kind != .dir) try std.testing.expectEqualSlices(u8, w.data, g.data);
        const mode = w.mode orelse switch (w.kind) {
            .file => @as(u16, 0o644),
            .dir => 0o755,
            .symlink => 0o777,
        };
        try std.testing.expectEqual(mode, g.mode.?);
    }
}

fn sample(a: std.mem.Allocator) ![]Entry {
    var list: std.ArrayList(Entry) = .empty;
    const big = try a.alloc(u8, 300_000);
    var x: u32 = 1;
    for (big, 0..) |*b, i| {
        // Half of the data repeats and half is noise, so some blocks
        // deflate and some do not.
        x = x *% 1103515245 +% 12345;
        b.* = if (i < 150_000) @truncate(i % 50) else @truncate(x >> 16);
    }
    try list.appendSlice(a, &.{
        .{ .path = "bin/ztk", .data = big, .mode = 0o755 },
        .{ .path = "app/main.tcl", .data = "puts hello\n" },
        .{ .path = "app/empty", .data = "" },
        .{ .path = "app/boot.conf", .data = "boot gui\nallow event,clock\n", .mode = 0o600 },
        .{ .path = "fonts", .kind = .dir, .mode = 0o700 },
        .{ .path = "fonts/link", .kind = .symlink, .data = "../app/main.tcl" },
        .{ .path = "empty-dir", .kind = .dir },
    });
    // A folder with more entries than one header and one metadata block.
    for (0..600) |i| try list.append(a, .{
        .path = try std.fmt.allocPrint(a, "share/many/entry-with-a-long-name-{d:0>4}.txt", .{i}),
        .data = try std.fmt.allocPrint(a, "{d}\n", .{i}),
    });
    return list.items;
}

test "the entries of a root read back, deflated and stored" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const entries = try sample(a);
    for ([_]bool{ true, false }) |compress| {
        const img = try write(a, .{ .time = 1700000000, .block_size = 64 * 1024, .compress = compress }, entries);
        try expectImage(a, img, entries);
        try std.testing.expectEqual(@as(u32, 1700000000), std.mem.readInt(u32, img[8..12], .little));
    }
}

test "the same entries in another order give the same bytes" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const entries = try sample(a);
    const reversed = try a.dupe(Entry, entries);
    std.mem.reverse(Entry, reversed);
    // The folder `fonts` comes after its link in this order, so its mode
    // goes to a folder that a path made.
    const x = try write(a, .{}, entries);
    const y = try write(a, .{}, reversed);
    try std.testing.expect(std.mem.eql(u8, x, y));
}

test "the errors of the writer" {
    const a = std.testing.allocator;
    try std.testing.expectError(error.BadBlockSize, write(a, .{ .block_size = 3000 }, &.{}));
    try std.testing.expectError(error.BadBlockSize, write(a, .{ .block_size = 2 << 20 }, &.{}));
    try std.testing.expectError(error.BadName, write(a, .{}, &.{.{ .path = "a//b" }}));
    try std.testing.expectError(error.BadName, write(a, .{}, &.{.{ .path = "a/../b" }}));
    try std.testing.expectError(error.BadName, write(a, .{}, &.{.{ .path = "l", .kind = .symlink }}));
    try std.testing.expectError(error.DuplicatePath, write(a, .{}, &.{ .{ .path = "a" }, .{ .path = "a" } }));
    try std.testing.expectError(error.DuplicatePath, write(a, .{}, &.{ .{ .path = "a" }, .{ .path = "a/b" } }));
    try std.testing.expectError(error.DuplicatePath, write(a, .{}, &.{ .{ .path = "d", .kind = .dir }, .{ .path = "d", .kind = .dir } }));
}

test "an empty root" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const img = try write(a, .{}, &.{});
    try expectImage(a, img, &.{});
    try std.testing.expectEqual(@as(u32, 1), std.mem.readInt(u32, img[4..8], .little));
}
