//! Tests of the PDF writer (pdf.zig) when an allocation fails: a document
//! stays whole, and the same call works when there is memory again.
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
