//! Unit tests of the tokenizer of src/html/. The conformance suite is
//! tools/test/html5lib.zig.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const tk = @import("tokenizer.zig");

fn kinds(input: []const u8) ![]const u8 {
    const a = std.testing.allocator;
    var t = tk.Tokenizer.init(a, input);
    defer t.deinit();
    var out: [64]u8 = undefined;
    var n: usize = 0;
    while (true) {
        const tok = try t.next();
        out[n] = switch (tok) {
            .character => 'c',
            .start_tag => 's',
            .end_tag => 'e',
            .comment => 'm',
            .doctype => 'd',
            .pi => 'p',
            .eof => 'z',
        };
        n += 1;
        if (tok == .eof) break;
    }
    return std.testing.allocator.dupe(u8, out[0..n]);
}

test "tokenizer: the kinds of the tokens of a small page" {
    const k = try kinds("<!DOCTYPE html><p class=a>Hi &amp; bye</p><!--c--><?x y?>");
    defer std.testing.allocator.free(k);
    try std.testing.expectEqualStrings("dscempz", k);
}

test "tokenizer: a run of text is one token, with its references" {
    const a = std.testing.allocator;
    var t = tk.Tokenizer.init(a, "a&lt;b&notit;c");
    defer t.deinit();
    const tok = try t.next();
    try std.testing.expectEqualStrings("a<b\xc2\xacit;c", tok.character);
    try std.testing.expectEqual(@as(usize, 1), t.errors.items.len);
    try std.testing.expectEqualStrings("missing-semicolon-after-character-reference", t.errors.items[0].code.code());
}

test "tokenizer: prepare turns CR LF and CR into LF" {
    const a = std.testing.allocator;
    const s = try tk.prepare(a, "a\r\nb\rc");
    defer a.free(s);
    try std.testing.expectEqualStrings("a\nb\nc", s);
    const same = try tk.prepare(a, "plain");
    try std.testing.expectEqualStrings("plain", same);
}
