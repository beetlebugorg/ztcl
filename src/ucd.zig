//! Unicode character classes and simple case maps.
//!
//! The case maps and the classes upper, lower, and title come from the
//! tables of `ucd_case.zig` (Unicode 17.0.0, made by tools/gen/ucd-case.tcl),
//! with the rule of Tcl: a map to a longer UTF-8 form is left out. The
//! classes alpha, digit, punct, control, graph, and print come from the
//! general category of each code point (`ucd_category.zig`, made by
//! tools/gen/ucd-category.tcl), with the rules of Tcl: alpha is L, digit
//! is Nd, punct is P, a word character is L, Nd, or Pc, control is Cc
//! and Cf, graph is L, M, N, P, and S, and print is graph and Z (#1879).
//! The space characters are the list of Tcl.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

pub fn isSpace(c: u21) bool {
    return switch (c) {
        9...13, ' ', 0x85, 0xA0, 0x1680, 0x180E, 0x2000...0x200B, 0x2028, 0x2029, 0x202F, 0x205F, 0x2060, 0x3000, 0xFEFF => true,
        else => false,
    };
}

const cat = @import("ucd_category.zig");
pub const Class = cat.Class;

/// The class of a code point: its general category (`ucd_category.zig`).
pub fn classOf(c: u21) Class {
    if (c >= cat.end) {
        return if ((c >= 0xF0000 and c <= 0xFFFFD) or (c >= 0x100000 and c <= 0x10FFFD)) .co else .cn;
    }
    const block: usize = cat.blocks[c >> 7];
    const byte = cat.items[(block << 6) | ((c & 127) >> 1)];
    return @fromBackingInt(@intCast(if (c & 1 == 0) byte & 15 else byte >> 4));
}

/// The symbols of ASCII, such as `$`, `+`, and `^`, are not punctuation.
pub fn isPunct(c: u21) bool {
    return switch (classOf(c)) {
        .pc, .punct => true,
        else => false,
    };
}

pub fn isUpper(c: u21) bool {
    if (c < 128) return c >= 'A' and c <= 'Z';
    return caseOf(c).kind == .upper;
}

pub fn isLower(c: u21) bool {
    if (c < 128) return c >= 'a' and c <= 'z';
    return caseOf(c).kind == .lower;
}

pub fn isDigit(c: u21) bool {
    if (c < 128) return c >= '0' and c <= '9';
    return classOf(c) == .nd;
}

pub fn isAlpha(c: u21) bool {
    if (c < 128) return std.ascii.isAlphabetic(@intCast(c));
    return switch (classOf(c)) {
        .lu, .ll, .lt, .lm, .lo => true,
        else => false,
    };
}

pub fn isAlnum(c: u21) bool {
    return isAlpha(c) or isDigit(c);
}

pub fn isWordChar(c: u21) bool {
    if (c < 128) return std.ascii.isAlphanumeric(@intCast(c)) or c == '_';
    return switch (classOf(c)) {
        .lu, .ll, .lt, .lm, .lo, .nd, .pc => true,
        else => false,
    };
}

pub fn isControl(c: u21) bool {
    if (c < 128) return c < 32 or c == 127;
    return switch (classOf(c)) {
        .cc, .cf => true,
        else => false,
    };
}

pub fn isGraph(c: u21) bool {
    if (c < 128) return c > 32 and c < 127;
    return switch (classOf(c)) {
        .cn, .cc, .cf, .co, .cs, .zs, .sep => false,
        else => true,
    };
}

pub fn isPrint(c: u21) bool {
    if (c < 128) return c >= 32 and c < 127;
    return switch (classOf(c)) {
        .cn, .cc, .cf, .co, .cs => false,
        else => true,
    };
}

const case_table = @import("ucd_case.zig");

/// The entry of `c` in the two-stage tables of `ucd_case.zig`.
fn caseOf(c: u21) case_table.Case {
    if (c >= case_table.end) return case_table.cases[0];
    const block: usize = case_table.blocks[c >> 7];
    return case_table.cases[case_table.items[(block << 7) | (c & 127)]];
}

fn moved(c: u21, d: i32) u21 {
    return @intCast(@as(i32, c) + d);
}

pub fn toLower(c: u21) u21 {
    if (c < 128) return if (c >= 'A' and c <= 'Z') c + 32 else c;
    return moved(c, caseOf(c).lower);
}

pub fn toUpper(c: u21) u21 {
    if (c < 128) return if (c >= 'a' and c <= 'z') c - 32 else c;
    return moved(c, caseOf(c).upper);
}

pub fn toTitle(c: u21) u21 {
    if (c < 128) return if (c >= 'a' and c <= 'z') c - 32 else c;
    return moved(c, caseOf(c).title);
}

/// The lowercase form of `c`, also when it has more bytes in UTF-8.
pub fn longLower(c: u21) u21 {
    return switch (c) {
        0x23A => 0x2C65,
        0x23E => 0x2C66,
        else => toLower(c),
    };
}

/// The lower, upper, and title form of `c`, for a match with no regard to
/// case. Here a form with a longer UTF-8 form counts.
pub fn caseForms(c: u21) [3]u21 {
    const up = toUpper(c);
    return .{ longLower(c), if (up == c) longUpper(c) else up, toTitle(c) };
}

/// The first and the last letter with an entry in `long_upper`.
const long_first = 0x19B;
const long_last = 0x29E;

/// The uppercase forms that `toUpper` leaves out, or 0: the letters of
/// the ranges below, by their lowercase form.
const long_upper: [long_last - long_first + 1]u16 = blk: {
    @setEvalBranchQuota(10_000);
    var out: [long_last - long_first + 1]u16 = @splat(0);
    for ([_][2]u21{ .{ 0x2C62, 0x2C7F }, .{ 0xA78D, 0xA7E2 } }) |r| {
        for (r[0]..r[1] + 1) |u| {
            const c = toLower(@intCast(u));
            if (c >= long_first and c <= long_last) out[c - long_first] = @intCast(u);
        }
    }
    break :blk out;
};

/// The uppercase form of `c` that `toUpper` leaves out, or `c`.
fn longUpper(c: u21) u21 {
    if (c == 0xDF) return 0x1E9E;
    if (c < long_first or c > long_last) return c;
    const u = long_upper[c - long_first];
    return if (u == 0) c else u;
}

/// True when `c` has another case form.
pub fn hasForms(c: u21) bool {
    for (caseForms(c)) |f| if (f != c) return true;
    return false;
}

/// The first character of `from..to` with another case form, or null.
/// Adds the count of the characters and the blocks that it reads to
/// `steps`.
pub fn nextCased(from: u21, to: u21, steps: *u64) ?u21 {
    // The block of U+3400 has no letter with a case.
    const none = case_table.blocks[0x3400 >> 7];
    var c = from;
    while (c <= to and c < case_table.end) {
        steps.* += 1;
        if (case_table.blocks[c >> 7] == none) {
            c = (c | 127) + 1;
            continue;
        }
        if (hasForms(c)) return c;
        c += 1;
    }
    return null;
}

/// The case of a letter after the first one of `string totitle`: the
/// lowercase, except for the Georgian Mtavruli letters (U+1C90 to
/// U+1CBF), which keep their case there, as in Tcl.
pub fn toLowerAfterTitle(c: u21) u21 {
    if (c >= 0x1C90 and c <= 0x1CBF) return c;
    return toLower(c);
}

/// Decodes the character at `s[i]`. A surrogate half in the three-byte
/// form is one character. An invalid byte is one character.
pub fn next(s: []const u8, i: usize) struct { cp: u21, len: usize } {
    const c = s[i];
    if (c < 0x80) return .{ .cp = c, .len = 1 };
    const n = std.unicode.utf8ByteSequenceLength(c) catch return .{ .cp = c, .len = 1 };
    if (i + n > s.len) return .{ .cp = c, .len = 1 };
    const cp = std.unicode.wtf8Decode(s[i .. i + n]) catch return .{ .cp = c, .len = 1 };
    return .{ .cp = cp, .len = n };
}

/// The UTF-8 bytes of `cp` in `buf`, and their count. A surrogate half
/// has its three-byte form. A value above U+10FFFF is U+FFFD.
pub fn encode(cp: u21, buf: *[4]u8) usize {
    return std.unicode.wtf8Encode(if (cp > 0x10FFFF) 0xFFFD else cp, buf) catch unreachable;
}

/// As `encode`, in the modified UTF-8 of the text of Tcl: U+0000 is the
/// two bytes C0 80, so the text has no zero byte.
pub fn encodeTcl(cp: u21, buf: *[4]u8) usize {
    if (cp != 0) return encode(cp, buf);
    buf[0..2].* = .{ 0xC0, 0x80 };
    return 2;
}

pub fn appendCp(a: std.mem.Allocator, out: *std.ArrayList(u8), cp: u21) std.mem.Allocator.Error!void {
    var buf: [4]u8 = undefined;
    const n = std.unicode.wtf8Encode(cp, &buf) catch {
        try out.append(a, @truncate(cp));
        return;
    };
    try out.appendSlice(a, buf[0..n]);
}

test "the case maps of a few letters, as in Tcl" {
    const t = std.testing;
    try t.expectEqual(@as(u21, 'i'), toLower(0x130));
    try t.expectEqual(@as(u21, 0x2D00), toLower(0x10A0));
    try t.expectEqual(@as(u21, 'k'), toLower(0x212A));
    try t.expectEqual(@as(u21, 0x3C3), toLower(0x3A3));
    try t.expectEqual(@as(u21, 0x3A3), toUpper(0x3C2));
    try t.expectEqual(@as(u21, 0x1C5), toTitle(0x1C6));
    try t.expectEqual(@as(u21, 0x1C4), toUpper(0x1C6));
    // A map to a longer UTF-8 form is left out: U+023A keeps its case,
    // and its lowercase U+2C65 maps back up.
    try t.expectEqual(@as(u21, 0x23A), toLower(0x23A));
    try t.expectEqual(@as(u21, 0x23A), toUpper(0x2C65));
    try t.expect(isUpper(0x10A0) and !isLower(0x10A0));
    try t.expect(isLower(0xDF) and !isUpper(0xDF));
    try t.expect(!isUpper(0x1C5) and !isLower(0x1C5));
    // `string totitle` keeps a Mtavruli letter after the first.
    try t.expectEqual(@as(u21, 0x1C90), toLowerAfterTitle(0x1C90));
    try t.expectEqual(@as(u21, 0x10D0), toLower(0x1C90));
    try t.expectEqual(@as(u21, 'b'), toLowerAfterTitle('B'));
}

test "the case maps and classes of each code point are those of tclsh 9.0.4" {
    // One line for each code point from 0 to 0x1FFFF with no surrogate:
    // the code point, its lowercase, its uppercase, its titlecase, and
    // 1 or 0 for `string is upper` and `string is lower`, in decimal.
    // tools/suite/case-check.tcl writes the same lines in tclsh 9.0.4 (Windows
    // x64), and the hash is the SHA-256 of that output, with LF line ends.
    var h = std.crypto.hash.sha2.Sha256.init(.{});
    var buf: [64]u8 = undefined;
    var c: u21 = 0;
    while (c < 0x20000) : (c += 1) {
        if (c >= 0xD800 and c <= 0xDFFF) continue;
        const line = try std.fmt.bufPrint(&buf, "{d} {d} {d} {d} {d} {d}\n", .{ c, toLower(c), toUpper(c), toTitle(c), @intFromBool(isUpper(c)), @intFromBool(isLower(c)) });
        h.update(line);
    }
    var got: [32]u8 = undefined;
    h.final(&got);
    const tclsh_hash = "1d7429e459c440fde94b950811e0cc1215b4a559f376a56451fee283ca1c0233";
    var hex: [64]u8 = undefined;
    _ = try std.fmt.bufPrint(&hex, "{x}", .{&got});
    try std.testing.expectEqualStrings(tclsh_hash, &hex);
}
