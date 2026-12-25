//! Tests of the PDF writer (pdf.zig) when an allocation fails: a document
//! stays whole, and the same call works when there is memory again. The
//! last tests give the writer a PNG file with a length or a size of
//! about 4 GiB.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const pdf = @import("pdf.zig");
const testing = std.testing;

test "pdf: an end that runs out of memory leaves the group open (ztcl#2613)" {
    var refused: usize = 0;
    // The allocation `n` of `end` fails, and each later one. A growth in
    // place fails also.
    for (0..20) |n| {
        var fa: std.testing.FailingAllocator = .init(testing.allocator, .{});
        var d: pdf.Doc = .init(fa.allocator());
        defer d.deinit();
        const pg = try d.addPage(100, 100);
        try d.begin(pg, false, 0.5, null, false);
        try d.save(pg);
        try d.save(pg);
        fa.fail_index = fa.alloc_index + n;
        fa.resize_fail_index = fa.resize_index;
        const r = d.end(pg, false);
        fa.fail_index = std.math.maxInt(usize);
        fa.resize_fail_index = std.math.maxInt(usize);
        r catch |e| {
            try testing.expectEqual(error.OutOfMemory, e);
            refused += 1;
            // Before the group left the page, `end` works a second time.
            if (d.forms.items.len == 0) try d.end(pg, false);
        };
        try testing.expectEqual(1, d.forms.items.len);
        try testing.expectEqualStrings("q\nq\nQ\nQ\n", d.forms.items[0].content);
        try testing.expectEqual(0, d.pages.items[pg].frames.items.len);
    }
    try testing.expect(refused > 2);
}

/// Calls `f` on a document with the allocation 0, 1, 2 and so on refused,
/// up to the first call that needs no more. The test allocator finds a
/// leak and a second free.
fn refuseEach(f: *const fn (d: *pdf.Doc) pdf.Error!void) !void {
    for (0..100) |n| {
        var fa: testing.FailingAllocator = .init(testing.allocator, .{});
        var d: pdf.Doc = .init(fa.allocator());
        defer d.deinit();
        _ = try d.addPage(100, 100);
        try d.setInfo(0, "the first title");
        try d.setLabel(0, "the first label");
        fa.fail_index = fa.alloc_index + n;
        f(&d) catch |e| {
            try testing.expectEqual(error.OutOfMemory, e);
            try testing.expect(d.info[0].?.len > 0 and d.pages.items[0].label.?.len > 0);
            continue;
        };
        try testing.expect(n > 0);
        return;
    }
    return error.TestTooManyAllocations;
}

test "pdf: a new title or label that finds no memory keeps the old one (ztcl#2613)" {
    try refuseEach(struct {
        fn f(d: *pdf.Doc) pdf.Error!void {
            try d.setInfo(0, "a second title");
            try d.setLabel(0, "a second label");
        }
    }.f);
}

test "pdf: a font or an image that finds no memory leaves nothing behind (ztcl#2613)" {
    try refuseEach(struct {
        fn f(d: *pdf.Doc) pdf.Error!void {
            _ = try d.addFont(@embedFile("data/vary-test.ttf"));
        }
    }.f);
    try refuseEach(struct {
        fn f(d: *pdf.Doc) pdf.Error!void {
            _ = try d.addImage(&png);
        }
    }.f);
}

/// A PNG of one gray pixel.
const png = [_]u8{
    0x89, 'P', 'N', 'G',  '\r', '\n', 0x1a, '\n', 0,    0, 0, 13,  'I', 'H', 'D', 'R',  0,    0,    0,    1,    0,    0, 0, 1,
    8,    0,   0,   0,    0,    0x3a, 0x7e, 0x9b, 0x55, 0, 0, 0,   10,  'I', 'D', 'A',  'T',  0x78, 0x9c, 0x63, 0x60, 0, 0, 0,
    2,    0,   1,   0xe5, 0x27, 0xde, 0xfc, 0,    0,    0, 0, 'I', 'E', 'N', 'D', 0xae, 0x42, 0x60, 0x82,
};

const png_signature = "\x89PNG\r\n\x1a\n".*;

// On a 32-bit target, the sums of these two tests do not fit in a usize,
// and a build with the safety checks stopped there (ztcl#1561).
test "pdf: a PNG chunk with a length of about 4 GiB is a bad image" {
    var d = pdf.Doc.init(testing.allocator);
    defer d.deinit();
    // The file ends 4 bytes after the name of the chunk.
    const file = png_signature ++ [_]u8{ 0xff, 0xff, 0xff, 0xf0 } ++ "IDAT".* ++ [_]u8{ 0, 0, 0, 0 };
    try testing.expectError(error.BadImage, d.addImage(&file));
    // In a 32-bit build with no safety checks, the sum wrapped, and the
    // next chunk was before this one. The reader did not come to an end
    // with these chunks: the first length puts the next chunk 4 bytes
    // before the chunk, the 4 zeros there put it 8 bytes after the chunk,
    // and the length there puts it 4 bytes before the chunk again.
    const no_end = png_signature ++
        [_]u8{ 0, 0, 0, 13 } ++ "IHDR".* ++ [_]u8{ 0, 0, 0, 1, 0, 0, 0, 1, 8, 0, 0, 0, 0 } ++ [_]u8{ 0, 0, 0, 0 } ++
        [_]u8{ 0xff, 0xff, 0xff, 0xf0 } ++ "zzZz".* ++ [_]u8{ 0xff, 0xff, 0xff, 0xe8 } ++ "zzZz".* ++ [_]u8{ 0, 0, 0, 0 };
    try testing.expectError(error.BadImage, d.addImage(&no_end));
}

test "pdf: a JPEG segment with a length of 0xfffe or more is a bad image" {
    var d = pdf.Doc.init(testing.allocator);
    defer d.deinit();
    // The step to the next segment is 2 more than the length. That sum
    // does not fit in 16 bits, so a build with the safety checks stopped
    // there on each target. In a build with no safety checks, the length
    // 0xfffe gave a step of 0, and the reader did not come to an end.
    for ([_]u8{ 0xfe, 0xff }) |low| {
        const file = [_]u8{ 0xff, 0xd8, 0xff, 0xe0, 0xff, low, 0, 0 };
        try testing.expectError(error.BadImage, d.addImage(&file));
    }
    // A segment of 0xfffe bytes with the size of the picture after it.
    var long: [4 + 0xfffe + 11]u8 = @splat(0);
    long[0..6].* = .{ 0xff, 0xd8, 0xff, 0xe0, 0xff, 0xfe };
    long[4 + 0xfffe ..][0..10].* = .{ 0xff, 0xc0, 0, 11, 8, 0, 16, 0, 32, 3 };
    const id = try d.addImage(&long);
    try testing.expectEqual(32, d.images.items[id].width);
}

test "pdf: a PNG of 32,768 by 32,768 pixels with alpha and short data is a bad image" {
    var d = pdf.Doc.init(testing.allocator);
    defer d.deinit();
    // Each row has a filter byte and 4 bytes for each pixel, so the rows
    // need 131,073 times 32,768 bytes: 32,768 more than 4 GiB. The data
    // of the file is two bytes.
    const no_crc = [_]u8{ 0, 0, 0, 0 };
    const file = png_signature ++
        [_]u8{ 0, 0, 0, 13 } ++ "IHDR".* ++ [_]u8{ 0, 0, 0x80, 0, 0, 0, 0x80, 0, 8, 6, 0, 0, 0 } ++ no_crc ++
        [_]u8{ 0, 0, 0, 10 } ++ "IDAT".* ++ [_]u8{ 0x78, 0x9c, 0x63, 0x60, 0, 0, 0, 2, 0, 1 } ++ no_crc ++
        [_]u8{ 0, 0, 0, 0 } ++ "IEND".* ++ no_crc;
    try testing.expectError(error.BadImage, d.addImage(&file));
}
