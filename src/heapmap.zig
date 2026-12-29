//! The mark of the block of a hash map of the standard library.
//!
//! `std.HashMapUnmanaged` keeps one block: a head with the address of the
//! values, the address of the keys, and the capacity, then one byte of
//! metadata for each slot, then the keys and the values. The metadata of a
//! slot is 7 bits of the hash of its key and one bit in use. On wasm32 four
//! of these bytes can be an address inside a large string that the script
//! dropped, and the mark kept the string (ztcl#2659). So the mark skips the
//! metadata. The head shows that a block is one of these: both addresses
//! are inside the block, and the keys start at the end of the metadata.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

const word = @sizeOf(usize);

/// The bytes at the start of a block that hold addresses.
pub const head_len = 2 * word;

/// The place of the first word after the metadata, or 0 when the `len`
/// bytes at `ptr` are not the block of a hash map.
pub fn metadataEnd(ptr: usize, len: usize) usize {
    const metadata = @sizeOf(Head);
    if (len < metadata) return 0;
    const head: *const Head = @ptrFromInt(ptr);
    const cap = head.capacity;
    if (cap == 0 or cap >= len or !std.math.isPowerOfTwo(cap)) return 0;
    const end = metadata + cap;
    // The keys start at the next address that fits their type.
    if (head.keys -% (ptr + end) >= 16) return 0;
    if (head.values < head.keys or head.values - ptr > len) return 0;
    return std.mem.alignBackward(usize, end, word);
}

/// `Header` of `std.HashMapUnmanaged`, with an address as a number. The
/// test below fails when the standard library changes it.
const Head = struct { values: usize, keys: usize, capacity: u32 };

test "the head of a hash map gives the end of its metadata (#2659)" {
    const gpa = std.testing.allocator;
    inline for (.{ u8, u32, u64, []const u8 }) |K| {
        var map: std.HashMapUnmanaged(K, u64, Context(K), 80) = .empty;
        defer map.deinit(gpa);
        for (0..200) |i| {
            const k: K = if (K == []const u8) "abcdefgh"[0 .. i % 8] else @truncate(i);
            try map.put(gpa, k, i);
            const base = @intFromPtr(map.metadata.?) - @sizeOf(Head);
            const cap = map.capacity();
            const end = metadataEnd(base, 1 << 20);
            const keys = @intFromPtr(map.keyIterator().items);
            try std.testing.expect(end != 0);
            try std.testing.expect(base + end <= keys);
            try std.testing.expect(end + word > @sizeOf(Head) + cap);
        }
    }
    // A block whose head names other places is not a hash map.
    var other = @as([64]usize, @splat(0));
    const at = @intFromPtr(&other);
    try std.testing.expectEqual(0, metadataEnd(at, @sizeOf(@TypeOf(other))));
    other[0] = at + 256;
    other[1] = at + 128;
    other[2] = 8;
    try std.testing.expectEqual(0, metadataEnd(at, @sizeOf(@TypeOf(other))));
}

fn Context(comptime K: type) type {
    return if (K == []const u8) std.hash_map.StringContext else std.hash_map.AutoContext(K);
}
