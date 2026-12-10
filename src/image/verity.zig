//! The `dm-verity` hash tree of the root of a boot image
//! (docs/dev/boot-images.md), in the form of `veritysetup format
//! --no-superblock` with 4,096-byte blocks and SHA-256: format version 1,
//! the salt before each block in the hash, and the tree after the data on
//! the same device. The tools of the signed guest images of `ztcl::vm`
//! (tools/vm-guest/image.tcl) make the same form, and the kernel checks
//! each block of the root against the root hash of the command line.
//!
//! The tree: level 0 has the hash of each data block, 128 hashes in each
//! hash block with zeros after the last. Each next level has the hash of
//! each block of the level below, up to a level of one block, and the
//! root hash is the hash of that block. The levels go on the device from
//! the top level down. With one data block there is no level, and the
//! root hash is the hash of the data block.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Sha256 = std.crypto.hash.sha2.Sha256;

pub const block_size = 4096;
const digest_size = Sha256.digest_length;
/// The hashes of one hash block: the block size over the digest size,
/// as a power of two.
const per_block = block_size / digest_size;
const per_block_bits = std.math.log2_int(usize, per_block);

pub const Tree = struct {
    /// The data with zeros to a whole block, then the tree.
    image: []u8,
    /// The count of data blocks, and the offset of the tree in bytes.
    data_blocks: u64,
    hash_offset: u64,
    root: [digest_size]u8,
};

/// The image of `data` with its tree after it. `salt` is the salt of each
/// hash: at most 256 bytes, or none.
pub fn build(a: std.mem.Allocator, data: []const u8, salt: []const u8) !Tree {
    if (salt.len > 256) return error.SaltTooLong;
    const data_blocks = @max(1, std.math.divCeil(usize, data.len, block_size) catch unreachable);
    const levels = levelCount(data_blocks);
    // The blocks of each level, from level 0 up.
    var counts: [16]usize = undefined;
    var below = data_blocks;
    for (0..levels) |i| {
        counts[i] = std.math.divCeil(usize, below, per_block) catch unreachable;
        below = counts[i];
    }
    var tree_blocks: usize = 0;
    for (counts[0..levels]) |n| tree_blocks += n;

    const data_bytes = data_blocks * block_size;
    const out = try a.alloc(u8, data_bytes + tree_blocks * block_size);
    errdefer a.free(out);
    @memcpy(out[0..data.len], data);
    @memset(out[data.len..], 0);

    // The offset of each level in `out`: the top level first.
    var starts: [16]usize = undefined;
    var at = data_bytes;
    var i = levels;
    while (i > 0) {
        i -= 1;
        starts[i] = at;
        at += counts[i] * block_size;
    }

    // Level 0 from the data blocks, then each level from the one below.
    var src = out[0..data_bytes];
    for (0..levels) |l| {
        const dst = out[starts[l]..][0 .. counts[l] * block_size];
        var k: usize = 0;
        while (k * block_size < src.len) : (k += 1) {
            dst[k * digest_size ..][0..digest_size].* = hashBlock(salt, src[k * block_size ..][0..block_size]);
        }
        src = dst;
    }
    // The top level has one block, or with no level, the one data block.
    return .{
        .image = out,
        .data_blocks = data_blocks,
        .hash_offset = data_bytes,
        .root = hashBlock(salt, src[0..block_size]),
    };
}

/// The count of levels for `data_blocks`, as the kernel computes it: the
/// fewest levels whose leaves cover each data block.
fn levelCount(data_blocks: usize) usize {
    var levels: usize = 0;
    while (levels * per_block_bits < 64 and (data_blocks - 1) >> @intCast(levels * per_block_bits) != 0) levels += 1;
    return levels;
}

fn hashBlock(salt: []const u8, block: *const [block_size]u8) [digest_size]u8 {
    var h = Sha256.init(.{});
    h.update(salt);
    h.update(block);
    return h.finalResult();
}

/// The target line of `dm-verity` for the kernel option `dm-mod.create`:
/// the data and the tree both on `dev`.
pub fn table(a: std.mem.Allocator, t: Tree, dev: []const u8, salt: []const u8) ![]u8 {
    const salt_hex = if (salt.len == 0) try a.dupe(u8, "-") else try std.fmt.allocPrint(a, "{x}", .{salt});
    defer a.free(salt_hex);
    const root = std.fmt.bytesToHex(t.root, .lower);
    return std.fmt.allocPrint(a, "0 {d} verity 1 {s} {s} {d} {d} {d} {d} sha256 {s} {s}", .{
        t.data_blocks * (block_size / 512), dev,           dev,   block_size, block_size,
        t.data_blocks,                      t.data_blocks, &root, salt_hex,
    });
}

test "the levels of a tree" {
    try std.testing.expectEqual(@as(usize, 0), levelCount(1));
    try std.testing.expectEqual(@as(usize, 1), levelCount(2));
    try std.testing.expectEqual(@as(usize, 1), levelCount(128));
    try std.testing.expectEqual(@as(usize, 2), levelCount(129));
    try std.testing.expectEqual(@as(usize, 2), levelCount(128 * 128));
    try std.testing.expectEqual(@as(usize, 3), levelCount(128 * 128 + 1));
}

/// Checks each block of `t` as the kernel reads it: the hash of a data
/// block is in its level-0 block, and the hash of each hash block is in
/// the level above, up to the root hash.
fn expectValid(t: Tree, salt: []const u8) !void {
    const levels = levelCount(@intCast(t.data_blocks));
    var counts: [16]usize = undefined;
    var below: usize = @intCast(t.data_blocks);
    for (0..levels) |i| {
        counts[i] = (below + per_block - 1) / per_block;
        below = counts[i];
    }
    var starts: [16]usize = undefined;
    var at: usize = @intCast(t.hash_offset);
    var i = levels;
    while (i > 0) {
        i -= 1;
        starts[i] = at;
        at += counts[i] * block_size;
    }
    try std.testing.expectEqual(t.image.len, at);
    // A block at `index` of level `l` (level -1 is the data) and the
    // place of its hash.
    var l: usize = 0;
    var n: usize = @intCast(t.data_blocks);
    var base: usize = 0;
    while (l <= levels) : (l += 1) {
        for (0..n) |k| {
            const block = t.image[base + k * block_size ..][0..block_size];
            const h = hashBlock(salt, block);
            if (l == levels) {
                try std.testing.expectEqualSlices(u8, &t.root, &h);
            } else {
                try std.testing.expectEqualSlices(u8, &h, t.image[starts[l] + k * digest_size ..][0..digest_size]);
            }
        }
        if (l < levels) {
            // The bytes after the last hash of a level are zero.
            const level = t.image[starts[l]..][0 .. counts[l] * block_size];
            for (level[n * digest_size ..]) |b| try std.testing.expectEqual(@as(u8, 0), b);
            base = starts[l];
            n = counts[l];
        }
    }
}

test "each block of a tree of three levels checks up to the root" {
    const a = std.testing.allocator;
    // 128 * 128 + 5 blocks: three levels, with a partial last block.
    const len = (128 * 128 + 4) * block_size + 100;
    const data = try a.alloc(u8, len);
    defer a.free(data);
    for (data, 0..) |*b, k| b.* = @truncate(k / block_size *% 13 +% k);
    const salt = "ztcl boot image";
    const t = try build(a, data, salt);
    defer a.free(t.image);
    try std.testing.expectEqual(@as(u64, 128 * 128 + 5), t.data_blocks);
    try std.testing.expectEqual(@as(u64, (128 * 128 + 5) * block_size), t.hash_offset);
    // Level 0: 129 blocks, level 1: 2, level 2: 1.
    try std.testing.expectEqual(@as(usize, (128 * 128 + 5 + 129 + 2 + 1) * block_size), t.image.len);
    try expectValid(t, salt);
    // A changed byte of the data gives another root.
    data[12345] ^= 1;
    const t2 = try build(a, data, salt);
    defer a.free(t2.image);
    try std.testing.expect(!std.mem.eql(u8, &t.root, &t2.root));
    // Another salt gives another root.
    const t3 = try build(a, data, "");
    defer a.free(t3.image);
    try std.testing.expect(!std.mem.eql(u8, &t2.root, &t3.root));
    try expectValid(t3, "");
}

test "one data block has no level" {
    const a = std.testing.allocator;
    const t = try build(a, "x", "s");
    defer a.free(t.image);
    try std.testing.expectEqual(@as(usize, block_size), t.image.len);
    var block: [block_size]u8 = @splat(0);
    block[0] = 'x';
    try std.testing.expectEqualSlices(u8, &hashBlock("s", &block), &t.root);
    // The hash of the salt and then the block, by hand.
    var h = Sha256.init(.{});
    h.update("s");
    h.update(&block);
    try std.testing.expectEqualSlices(u8, &h.finalResult(), &t.root);
}

test "the table of the kernel" {
    const a = std.testing.allocator;
    const data = try a.alloc(u8, 3 * block_size);
    defer a.free(data);
    @memset(data, 7);
    const t = try build(a, data, &.{ 0xab, 0x01 });
    defer a.free(t.image);
    const line = try table(a, t, "/dev/vda2", &.{ 0xab, 0x01 });
    defer a.free(line);
    const want = try std.fmt.allocPrint(a, "0 24 verity 1 /dev/vda2 /dev/vda2 4096 4096 3 3 sha256 {s} ab01", .{&std.fmt.bytesToHex(t.root, .lower)});
    defer a.free(want);
    try std.testing.expectEqualStrings(want, line);
    try std.testing.expectError(error.SaltTooLong, build(a, "x", &@as([257]u8, @splat(0))));
}
