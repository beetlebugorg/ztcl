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
