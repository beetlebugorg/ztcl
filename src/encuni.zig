//! The encodings of the forms of Unicode with no table: UTF-16, UCS-2,
//! UTF-32, and CESU-8, with their byte orders. The names and the rules
//! follow `generic/tclEncoding.c` of Tcl 9.1.0 (ztcl#1640):
//!
//! - `utf-16le`, `utf-16be`, and `utf-16` (the byte order of the host:
//!   little endian on each target of ztcl); `unicode` is `utf-16`.
//! - `ucs-2le`, `ucs-2be`, and `ucs-2`: the bytes of UTF-16, and only
//!   the characters up to U+FFFF to bytes.
//! - `utf-32le`, `utf-32be`, and `utf-32`.
//! - `cesu-8`: UTF-8 with each character above U+FFFF as the two
//!   three-byte forms of its surrogate halves.
//!
//! A string of ztcl is UTF-8, and a surrogate half with no pair has its
//! three-byte form. CESU-8 has a form for each surrogate half, so
//! `encoding convertto cesu-8` keeps one with no pair. For the rest, with
//! the profile `strict`, a surrogate half with no pair, a code unit above
//! U+10FFFF, or a cut code unit at the end is an error at its index. With
//! `replace` it is U+FFFD. With `tcl8` a surrogate half stays as it is,
//! and the other errors are U+FFFD.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Profile = enum { strict, replace, tcl8 };

pub const Unit = enum { utf16, ucs2, utf32, cesu8 };

pub const Form = struct { unit: Unit, le: bool };

/// The form of the encoding `name`, or null for another name.
pub fn form(name: []const u8) ?Form {
    const table = [_]struct { []const u8, Form }{
        .{ "utf-16", .{ .unit = .utf16, .le = true } },
        .{ "utf-16le", .{ .unit = .utf16, .le = true } },
        .{ "utf-16be", .{ .unit = .utf16, .le = false } },
        .{ "unicode", .{ .unit = .utf16, .le = true } },
        .{ "ucs-2", .{ .unit = .ucs2, .le = true } },
        .{ "ucs-2le", .{ .unit = .ucs2, .le = true } },
        .{ "ucs-2be", .{ .unit = .ucs2, .le = false } },
        .{ "utf-32", .{ .unit = .utf32, .le = true } },
        .{ "utf-32le", .{ .unit = .utf32, .le = true } },
        .{ "utf-32be", .{ .unit = .utf32, .le = false } },
        .{ "cesu-8", .{ .unit = .cesu8, .le = true } },
    };
    for (table) |e| if (std.mem.eql(u8, e[0], name)) return e[1];
    return null;
}

pub const names = [_][]const u8{ "cesu-8", "ucs-2", "ucs-2be", "ucs-2le", "unicode", "utf-16", "utf-16be", "utf-16le", "utf-32", "utf-32be", "utf-32le" };

/// The output, and on an error the index of the character (`fail`) and
/// of its first byte in the input (`fail_byte`).
pub const Result = struct { text: []const u8, fail: ?usize = null, fail_byte: usize = 0 };

/// The character of a byte that starts no UTF-8 form, with the profile
/// `tcl8`: the byte of cp1252 for 0x80 to 0x9F, as Tcl 9.1 reads it,
/// and the byte itself for the others.
pub fn tcl8Byte(b: u8) u21 {
    const c1 = [32]u16{
        0x20AC, 0x81,   0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021,
        0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0x8D,   0x017D, 0x8F,
        0x90,   0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014,
        0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0x9D,   0x017E, 0x0178,
    };
    return if (b >= 0x80 and b < 0xA0) c1[b - 0x80] else b;
}

fn isSurrogate(cp: u21) bool {
    return cp >= 0xD800 and cp < 0xE000;
}

fn isHigh(cp: u21) bool {
    return cp >= 0xD800 and cp < 0xDC00;
}

fn isLow(cp: u21) bool {
    return cp >= 0xDC00 and cp < 0xE000;
}

/// Appends the UTF-8 form of `cp`, with the three-byte form for a
/// surrogate half.
fn putUtf8(a: Allocator, out: *std.ArrayList(u8), cp: u21) Allocator.Error!void {
    var buf: [4]u8 = undefined;
    const n: usize = if (cp < 0x80) 1 else if (cp < 0x800) 2 else if (cp < 0x10000) 3 else 4;
    switch (n) {
        1 => buf[0] = @intCast(cp),
        2 => {
            buf[0] = @intCast(0xC0 | (cp >> 6));
            buf[1] = @intCast(0x80 | (cp & 0x3F));
        },
        3 => {
            buf[0] = @intCast(0xE0 | (cp >> 12));
            buf[1] = @intCast(0x80 | ((cp >> 6) & 0x3F));
            buf[2] = @intCast(0x80 | (cp & 0x3F));
        },
        else => {
            buf[0] = @intCast(0xF0 | (cp >> 18));
            buf[1] = @intCast(0x80 | ((cp >> 12) & 0x3F));
            buf[2] = @intCast(0x80 | ((cp >> 6) & 0x3F));
            buf[3] = @intCast(0x80 | (cp & 0x3F));
        },
    }
    try out.appendSlice(a, buf[0..n]);
}

/// The next character of UTF-8 text at `i`, with its length. A byte that
/// starts no form is one character of its own value, as in Tcl.
fn nextChar(text: []const u8, i: usize) struct { cp: u21, len: usize } {
    const b = text[i];
    const n: usize = if (b < 0x80) 1 else if (b & 0xE0 == 0xC0) 2 else if (b & 0xF0 == 0xE0) 3 else if (b & 0xF8 == 0xF0) 4 else 0;
    if (n <= 1 or i + n > text.len) return .{ .cp = b, .len = 1 };
    var cp: u21 = @as(u21, b) & (@as(u21, 0x7F) >> @intCast(n));
    for (text[i + 1 .. i + n]) |c| {
        if (c & 0xC0 != 0x80) return .{ .cp = b, .len = 1 };
        cp = (cp << 6) | (c & 0x3F);
    }
    return .{ .cp = cp, .len = n };
}

fn putUnit(a: Allocator, out: *std.ArrayList(u8), le: bool, size: usize, v: u32) Allocator.Error!void {
    var k: usize = 0;
    while (k < size) : (k += 1) {
        const shift: u5 = @intCast(8 * (if (le) k else size - 1 - k));
        try out.append(a, @intCast((v >> shift) & 0xFF));
    }
}

/// The bytes of UTF-8 text in a form, as `UtfToUtf16Proc`,
/// `UtfToUcs2Proc`, `UtfToUtf32Proc`, and `UtfToCesu8Proc` of Tcl make
/// them.
pub fn encode(a: Allocator, f: Form, text: []const u8, profile: Profile) Allocator.Error!Result {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    var chars: usize = 0;
    while (i < text.len) : (chars += 1) {
        const c = nextChar(text, i);
        var cp = c.cp;
        switch (f.unit) {
            // CESU-8 has a form for each surrogate half.
            .cesu8 => {},
            .utf16, .utf32 => if (isSurrogate(cp)) {
                if (profile == .strict) return .{ .text = out.items, .fail = chars, .fail_byte = i };
                if (profile == .replace) cp = 0xFFFD;
            },
            .ucs2 => {
                if (cp > 0xFFFF) {
                    if (profile == .strict) return .{ .text = out.items, .fail = chars, .fail_byte = i };
                    cp = 0xFFFD;
                }
                if (profile == .strict and isSurrogate(cp)) return .{ .text = out.items, .fail = chars, .fail_byte = i };
            },
        }
        switch (f.unit) {
            .utf16 => if (cp <= 0xFFFF) {
                try putUnit(a, &out, f.le, 2, cp);
            } else {
                const v = cp - 0x10000;
                try putUnit(a, &out, f.le, 2, 0xD800 + (v >> 10));
                try putUnit(a, &out, f.le, 2, 0xDC00 + (v & 0x3FF));
            },
            .ucs2 => try putUnit(a, &out, f.le, 2, cp),
            .utf32 => try putUnit(a, &out, f.le, 4, cp),
            .cesu8 => if (cp <= 0xFFFF) {
                try putUtf8(a, &out, cp);
            } else {
                const v = cp - 0x10000;
                try putUtf8(a, &out, @intCast(0xD800 + (v >> 10)));
                try putUtf8(a, &out, @intCast(0xDC00 + (v & 0x3FF)));
            },
        }
        i += c.len;
    }
    return .{ .text = out.items };
}

/// The UTF-8 text of bytes in a form, as `Utf16ToUtfProc`,
/// `Utf32ToUtfProc`, and `Cesu8ToUtfProc` of Tcl read them. UCS-2 reads
/// as UTF-16.
pub fn decode(a: Allocator, f: Form, raw: []const u8, profile: Profile) Allocator.Error!Result {
    return switch (f.unit) {
        .utf16, .ucs2 => decode16(a, f.le, raw, profile),
        .utf32 => decode32(a, f.le, raw, profile),
        .cesu8 => decodeCesu(a, raw, profile),
    };
}

fn unitAt(raw: []const u8, i: usize, le: bool, size: usize) u32 {
    var v: u32 = 0;
    var k: usize = 0;
    while (k < size) : (k += 1) {
        const b: u32 = raw[i + (if (le) size - 1 - k else k)];
        v = (v << 8) | b;
    }
    return v;
}

fn decode16(a: Allocator, le: bool, raw: []const u8, profile: Profile) Allocator.Error!Result {
    var out: std.ArrayList(u8) = .empty;
    const whole = raw.len - raw.len % 2;
    var i: usize = 0;
    // The last unit was a high half with no pair.
    var lone_high = false;
    while (i < whole) : (i += 2) {
        const u: u21 = @intCast(unitAt(raw, i, le, 2));
        lone_high = false;
        if (isHigh(u)) {
            if (i + 2 < whole) {
                const lo: u21 = @intCast(unitAt(raw, i + 2, le, 2));
                if (isLow(lo)) {
                    try putUtf8(a, &out, 0x10000 + ((u - 0xD800) << 10) + (lo - 0xDC00));
                    i += 2;
                    continue;
                }
            }
            // A high half with no low half after it.
            if (profile == .strict) return .{ .text = out.items, .fail = i, .fail_byte = i };
            try putUtf8(a, &out, if (profile == .replace) 0xFFFD else u);
            lone_high = true;
        } else if (isLow(u)) {
            if (profile == .strict) return .{ .text = out.items, .fail = i, .fail_byte = i };
            try putUtf8(a, &out, if (profile == .replace) 0xFFFD else u);
        } else try putUtf8(a, &out, u);
    }
    // A cut unit after a high half with no pair is an error with each
    // profile: Tcl keeps the high half for the next bytes, and the end
    // has none.
    if (whole < raw.len and lone_high) return .{ .text = out.items, .fail = whole, .fail_byte = whole };
    if (whole < raw.len) {
        if (profile == .strict) return .{ .text = out.items, .fail = whole, .fail_byte = whole };
        try putUtf8(a, &out, 0xFFFD);
    }
    return .{ .text = out.items };
}

fn decode32(a: Allocator, le: bool, raw: []const u8, profile: Profile) Allocator.Error!Result {
    var out: std.ArrayList(u8) = .empty;
    const whole = raw.len - raw.len % 4;
    var i: usize = 0;
    while (i < whole) : (i += 4) {
        const v = unitAt(raw, i, le, 4);
        if (v > 0x10FFFF) {
            if (profile == .strict) return .{ .text = out.items, .fail = i, .fail_byte = i };
            try putUtf8(a, &out, 0xFFFD);
        } else if (isSurrogate(@intCast(v))) {
            if (profile == .strict) return .{ .text = out.items, .fail = i, .fail_byte = i };
            // With `tcl8` each half stays a character of its own, also a
            // high half before a low half, as in Tcl 9.1 (encoding-16.11).
            try putUtf8(a, &out, if (profile == .replace) 0xFFFD else @intCast(v));
        } else try putUtf8(a, &out, @intCast(v));
    }
    if (whole < raw.len) {
        if (profile == .strict) return .{ .text = out.items, .fail = whole, .fail_byte = whole };
        try putUtf8(a, &out, 0xFFFD);
    }
    return .{ .text = out.items };
}

fn decodeCesu(a: Allocator, raw: []const u8, profile: Profile) Allocator.Error!Result {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < raw.len) {
        const c = nextChar(raw, i);
        // Only the profile tcl8 has C0 80 for NUL.
        if (profile != .tcl8 and c.len == 2 and c.cp == 0) {
            if (profile == .strict) return .{ .text = out.items, .fail = i, .fail_byte = i };
            try putUtf8(a, &out, 0xFFFD);
            i += 2;
            continue;
        }
        // A form that is longer than its character needs is no character, but
        // for the C0 80 of NUL: each of its bytes is one error.
        const long = (c.len == 2 and c.cp < 0x80 and !(raw[i] == 0xC0 and raw[i + 1] == 0x80)) or (c.len == 3 and c.cp < 0x800);
        const bad = long or (c.len == 1 and raw[i] >= 0x80);
        if (bad or c.len == 4) {
            if (profile == .strict) return .{ .text = out.items, .fail = i, .fail_byte = i };
            try putUtf8(a, &out, if (profile == .replace) 0xFFFD else if (c.len == 4) c.cp else tcl8Byte(raw[i]));
            i += if (long) 1 else c.len;
            continue;
        }
        if (isHigh(c.cp) and i + 3 < raw.len) {
            const d = nextChar(raw, i + 3);
            if (d.len == 3 and isLow(d.cp)) {
                try putUtf8(a, &out, 0x10000 + ((c.cp - 0xD800) << 10) + (d.cp - 0xDC00));
                i += 6;
                continue;
            }
        }
        // A surrogate half with no pair stays only with tcl8. The index of the
        // error of Tcl is after a high half, and before a low one.
        if (isSurrogate(c.cp) and profile == .strict) {
            const at = if (isHigh(c.cp)) i + c.len else i;
            return .{ .text = out.items, .fail = at, .fail_byte = at };
        }
        try putUtf8(a, &out, if (isSurrogate(c.cp) and profile == .replace) 0xFFFD else c.cp);
        i += c.len;
    }
    return .{ .text = out.items };
}

/// The bytes that go on in a form of UTF-8.
const tails = blk: {
    var t: [64]u8 = undefined;
    for (&t, 0x80..) |*b, v| b.* = v;
    break :blk t;
};

/// The bytes of the first `limit` characters of `raw`, and their count. A
/// character that the end of `raw` cuts is not in it, unless `end` is true.
pub fn span(f: Form, raw: []const u8, end: bool, limit: usize) struct { used: usize, chars: usize } {
    var i: usize = 0;
    var n: usize = 0;
    while (i < raw.len and n < limit) : (n += 1) {
        const left = raw.len - i;
        var len: usize = undefined;
        switch (f.unit) {
            .utf32 => len = 4,
            .utf16, .ucs2 => {
                len = 2;
                if (left >= 2 and isHigh(@intCast(unitAt(raw, i, f.le, 2)))) {
                    if (left < 4) {
                        if (!end) break;
                    } else if (isLow(@intCast(unitAt(raw, i + 2, f.le, 2)))) len = 4;
                }
            },
            .cesu8 => {
                const b = raw[i];
                const c = nextChar(raw, i);
                len = c.len;
                const need: usize = if (b & 0xE0 == 0xC0) 2 else if (b & 0xF0 == 0xE0) 3 else 1;
                if (!end and need > left) {
                    // The bytes that are here can still begin a character.
                    if (std.mem.findNone(u8, raw[i + 1 ..], &tails) == null) break;
                }
                if (len == 3 and isHigh(c.cp)) {
                    if (left < 6 and !end) break;
                    if (left >= 6) {
                        const d = nextChar(raw, i + 3);
                        if (d.len == 3 and isLow(d.cp)) len = 6;
                    }
                }
                if ((len == 2 and c.cp < 0x80 and !(b == 0xC0 and raw[i + 1] == 0x80)) or (len == 3 and c.cp < 0x800)) len = 1;
            },
        }
        if (len > left) {
            if (!end) break;
            len = left;
        }
        i += len;
    }
    return .{ .used = i, .chars = n };
}

test "encuni: UTF-16 and UTF-32 round trips" {
    const a = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const x = arena.allocator();
    const text = "A\u{e9}\u{3042}\u{1F600}";
    for ([_][]const u8{ "utf-16le", "utf-16be", "utf-32le", "utf-32be", "cesu-8" }) |n| {
        const f = form(n).?;
        const b = try encode(x, f, text, .strict);
        try std.testing.expect(b.fail == null);
        const t = try decode(x, f, b.text, .strict);
        try std.testing.expect(t.fail == null);
        try std.testing.expectEqualStrings(text, t.text);
    }
    const be = try encode(x, form("utf-16be").?, "\u{1F600}", .strict);
    try std.testing.expectEqualSlices(u8, &.{ 0xD8, 0x3D, 0xDE, 0x00 }, be.text);
}
