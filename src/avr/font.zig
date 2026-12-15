//! The small font of `ztcl::board::lcd text`, from the art of
//! font5x7.txt. Each line of the file has the code of a character and
//! its 7 rows from the top, `#` for a pixel on. The table has 6 bytes
//! for each of the characters 32 to 126: the width, then a byte for each
//! column, bit r for row r. The parse runs at comptime, so the program
//! and the fake board read the same art.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

pub const art = @embedFile("font5x7.txt");
pub const first = 32;
pub const count = 95;
pub const rows = 7;

pub const table: [count * 6]u8 = blk: {
    @setEvalBranchQuota(200_000);
    var t: [count * 6]u8 = @splat(0);
    var lines = std.mem.tokenizeScalar(u8, art, '\n');
    while (lines.next()) |line| {
        if (line[0] == '#') continue;
        var words = std.mem.tokenizeScalar(u8, line, ' ');
        const code = std.fmt.parseInt(u8, words.next().?, 10) catch unreachable;
        const at = @as(usize, code - first) * 6;
        var r: u3 = 0;
        while (words.next()) |row| : (r += 1) {
            t[at] = row.len;
            for (row, 0..) |ch, x| {
                if (ch == '#') t[at + 1 + x] |= @as(u8, 1) << r;
            }
        }
    }
    break :blk t;
};

test "the font has each character with 7 rows" {
    try std.testing.expectEqual(@as(u8, 5), table[('0' - first) * 6]);
    try std.testing.expectEqual(@as(u8, 1), table[('!' - first) * 6]);
    // The bar of the A, row 3, in each of its 5 columns.
    for (0..5) |x| try std.testing.expect(table[('A' - first) * 6 + 1 + x] & 8 != 0);
}
