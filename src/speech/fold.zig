//! The normalized form of a word for the word times of `ztcl::speech`:
//! the form that the alignment tokenizer of Cohere Transcribe 2 gets
//! (`_map_to_ctc_labels` of `processing_cohere_asr_v2.py` of
//! `transformers`: the normalizer of the tokenizer, then NFKC and case
//! folding).
//!
//! - Each letter goes to lower case (`ucd.toLower`).
//! - A character of the classes P, C, or Z goes away, and so do the
//!   symbols of ASCII. A `.` stays between two digits.
//! - The classes of `ucd.zig` put the symbols outside ASCII with the
//!   marks, so those stay. NFKC is not applied: a word in a
//!   compatibility form keeps that form. These differences change the
//!   labels of a few words, and the word keeps the times of the labels
//!   that it has.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const ucd = @import("../ucd.zig");

fn isDigit(c: u21) bool {
    return ucd.classOf(c) == .nd;
}

pub fn word(gpa: std.mem.Allocator, w: []const u8, out: *std.ArrayList(u8)) anyerror!void {
    var cps: [256]u21 = undefined;
    var n: usize = 0;
    var i: usize = 0;
    while (i < w.len and n < cps.len) {
        const r = ucd.next(w, i);
        cps[n] = r.cp;
        n += 1;
        i += r.len;
    }
    for (cps[0..n], 0..) |c, j| {
        if (c == '.') {
            if (j > 0 and j + 1 < n and isDigit(cps[j - 1]) and isDigit(cps[j + 1])) try out.append(gpa, '.');
            continue;
        }
        if (c < 128 and !std.ascii.isAlphanumeric(@intCast(c))) continue;
        switch (ucd.classOf(c)) {
            .pc, .punct, .cc, .cf, .co, .cs, .cn, .zs, .sep => continue,
            else => {},
        }
        try ucd.appendCp(gpa, out, ucd.toLower(c));
    }
}

test "fold: case, punctuation, and decimal points" {
    const gpa = std.testing.allocator;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    for ([_][2][]const u8{ .{ "Earth,", "earth" }, .{ "3.5", "3.5" }, .{ "end.", "end" }, .{ "\u{c9}t\u{c9}!", "\u{e9}t\u{e9}" }, .{ "--", "" } }) |c| {
        out.clearRetainingCapacity();
        try word(gpa, c[0], &out);
        try std.testing.expectEqualStrings(c[1], out.items);
    }
}
