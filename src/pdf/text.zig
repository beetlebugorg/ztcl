//! Text strings of PDF (ISO 32000-2, 7.9.2.2) as UTF-8: UTF-16BE with
//! its byte order mark, UTF-8 with its mark (PDF 2.0), or else
//! PDFDocEncoding (Annex D). A bad code is U+FFFD. The escapes of the
//! language of a UTF-16 string (U+001B, a code, U+001B) are left out.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

/// PDFDocEncoding from 0x18 to 0x1F and from 0x80 to 0xA0. The other
/// codes are the same as Latin-1. 0 is a code with no character.
const low = [8]u21{ 0x02D8, 0x02C7, 0x02C6, 0x02D9, 0x02DD, 0x02DB, 0x02DA, 0x02DC };
const high = [33]u21{
    0x2022, 0x2020, 0x2021, 0x2026, 0x2014, 0x2013, 0x0192, 0x2044,
    0x2039, 0x203A, 0x2212, 0x2030, 0x201E, 0x201C, 0x201D, 0x2018,
    0x2019, 0x201A, 0x2122, 0xFB01, 0xFB02, 0x0141, 0x0152, 0x0160,
    0x0178, 0x017D, 0x0131, 0x0142, 0x0153, 0x0161, 0x017E, 0,
    0x20AC,
};

pub fn pdfDocChar(b: u8) u21 {
    return switch (b) {
        0x18...0x1F => low[b - 0x18],
        0x80...0xA0 => if (high[b - 0x80] == 0) 0xFFFD else high[b - 0x80],
        0xAD => 0xFFFD,
        else => b,
    };
}

fn put(out: *std.ArrayList(u8), a: std.mem.Allocator, c: u21) !void {
    var buf: [4]u8 = undefined;
    const n = std.unicode.utf8Encode(c, &buf) catch std.unicode.utf8Encode(0xFFFD, &buf) catch unreachable;
    try out.appendSlice(a, buf[0..n]);
}

/// The UTF-8 of a text string.
pub fn decode(a: std.mem.Allocator, b: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    if (b.len >= 2 and b[0] == 0xFE and b[1] == 0xFF) {
        var i: usize = 2;
        var in_lang = false;
        while (i + 1 < b.len) : (i += 2) {
            const u: u21 = @as(u21, b[i]) << 8 | b[i + 1];
            if (u == 0x1B) {
                in_lang = !in_lang;
                continue;
            }
            if (in_lang) continue;
            if (u >= 0xD800 and u <= 0xDBFF) {
                if (i + 3 < b.len) {
                    const lo: u21 = @as(u21, b[i + 2]) << 8 | b[i + 3];
                    if (lo >= 0xDC00 and lo <= 0xDFFF) {
                        try put(&out, a, 0x10000 + ((u - 0xD800) << 10) + (lo - 0xDC00));
                        i += 2;
                        continue;
                    }
                }
                try put(&out, a, 0xFFFD);
            } else if (u >= 0xDC00 and u <= 0xDFFF) {
                try put(&out, a, 0xFFFD);
            } else try put(&out, a, u);
        }
        return out.toOwnedSlice(a);
    }
    if (b.len >= 3 and b[0] == 0xEF and b[1] == 0xBB and b[2] == 0xBF) {
        const rest = b[3..];
        if (std.unicode.utf8ValidateSlice(rest)) {
            try out.appendSlice(a, rest);
        } else {
            for (rest) |c| try put(&out, a, if (c < 0x80) c else 0xFFFD);
        }
        return out.toOwnedSlice(a);
    }
    for (b) |c| try put(&out, a, pdfDocChar(c));
    return out.toOwnedSlice(a);
}

/// Bytes as UTF-8 for a name or other bytes with no encoding: each byte
/// of 0x80 or more is the Latin-1 character, unless the bytes are UTF-8.
/// The result is always a copy, so it stays valid after the document of
/// `b` is gone.
pub fn bytesAsUtf8(a: std.mem.Allocator, b: []const u8) ![]u8 {
    if (std.unicode.utf8ValidateSlice(b)) return a.dupe(u8, b);
    var out: std.ArrayList(u8) = .empty;
    for (b) |c| try put(&out, a, c);
    return out.toOwnedSlice(a);
}

const t = std.testing;

test "the three forms of a text string" {
    const a = t.allocator;
    const s1 = try decode(a, "\xfe\xff\x00H\x00i\xd8\x3d\xde\x00\x00\x1bfr\x00\x1b\x00!");
    defer a.free(s1);
    try t.expectEqualStrings("Hi\u{1F600}!", s1);
    const s2 = try decode(a, "\xef\xbb\xbfcaf\xc3\xa9");
    defer a.free(s2);
    try t.expectEqualStrings("café", s2);
    const s3 = try decode(a, "A\x84B\xa0\xe9");
    defer a.free(s3);
    try t.expectEqualStrings("A\u{2014}B\u{20AC}é", s3);
    const s4 = try decode(a, "\xfe\xff\xd8\x00");
    defer a.free(s4);
    try t.expectEqualStrings("\u{FFFD}", s4);
}
