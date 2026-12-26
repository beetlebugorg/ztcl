//! The command `string` and its subcommands, from `cmds.zig`: the
//! byte and character indexes of a text, the counts of the units of
//! work of a long text (`Meter`, `chargeWork`), the glob matcher of
//! `string match` (`globMatch`). The commands `::tcl::string::NAME` are
//! in `builtinens.zig`. `cmds.zig` names each public declaration
//! of this file, so the other files keep their `cmds.X` names.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const bytescan = @import("bytescan");
const interp = @import("interp/interp.zig");
const value = @import("value.zig");
const scalar = @import("scalar.zig");
const expr = @import("expr.zig");
const bigint = @import("bigint.zig");
const more = @import("more.zig");
const ucd = @import("ucd.zig");
const cmds = @import("cmds.zig");
const Interp = interp.Interp;
const Value = value.Value;
const Error = interp.Error;
const Cmd = interp.Cmd;
const index = cmds.index;
const clampRange = cmds.clampRange;
const isGrapheme = cmds.isGrapheme;
const text_cmd = cmds.text_cmd;
const eql = cmds.eql;
const step = cmds.step;

/// Matches a glob pattern: `*`, `?`, `[a-z]`, and `\x`.
/// The glob match of `string match`. The time is at most the length of
/// the pattern times the length of the string: after a mismatch, the
/// match goes back only to the last `*`.
pub fn globMatch(pat: []const u8, s: []const u8, nocase: bool) bool {
    var p: usize = 0;
    var i: usize = 0;
    var star_p: ?usize = null;
    var star_i: usize = 0;
    while (true) {
        if (p < pat.len and pat[p] == '*') {
            while (p < pat.len and pat[p] == '*') p += 1;
            if (p == pat.len) return true;
            star_p = p;
            star_i = i;
            continue;
        }
        if (i >= s.len) return p == pat.len;
        const d = ucd.next(s, i);
        if (p < pat.len) {
            if (globOne(pat, p, d.cp, nocase)) |after| {
                p = after;
                i += d.len;
                continue;
            }
        }
        const sp = star_p orelse return false;
        star_i += ucd.next(s, star_i).len;
        i = star_i;
        p = sp;
    }
}

/// Matches one character with the pattern element at `p_in`. Returns
/// the position after the element, or null. In a bracket a backslash is
/// a plain character, so a set cannot have a `]`.
fn globOne(pat: []const u8, p_in: usize, c_in: u21, nocase: bool) ?usize {
    var p = p_in;
    const c = pat[p];
    const ch = if (nocase) ucd.toLower(c_in) else c_in;
    if (c == '?') return p + 1 + (ucd.next(pat, p).len - 1);
    if (c == '[') {
        p += 1;
        while (p < pat.len and pat[p] != ']') {
            const first = ucd.next(pat, p);
            var lo = first.cp;
            var hi = lo;
            p += first.len;
            if (p + 1 < pat.len and pat[p] == '-') {
                p += 1;
                const second = ucd.next(pat, p);
                hi = second.cp;
                p += second.len;
            } else if (p + 1 == pat.len and pat[p] == '-') {
                // Tcl_StringCaseMatch (generic/tclUtil.c): a range with
                // no end character never matches.
                return null;
            }
            if (nocase) {
                lo = ucd.toLower(lo);
                hi = ucd.toLower(hi);
            }
            if (ch >= @min(lo, hi) and ch <= @max(lo, hi)) {
                // The first `]` after the hit closes the bracket, also
                // one that is the end of a range.
                while (p < pat.len and pat[p] != ']') p += 1;
                return @min(p + 1, pat.len);
            }
        }
        return null;
    }
    if (c == '\\') {
        // A backslash at the end of the pattern matches no character.
        if (p + 1 >= pat.len) return null;
        p += 1;
    }
    const lit = ucd.next(pat, p);
    const want = if (nocase) ucd.toLower(lit.cp) else lit.cp;
    return if (want == ch) p + lit.len else null;
}

/// The bytes of work of one compute unit. A command whose work grows
/// with the size of its input or of its result uses one compute unit for
/// each `bytes_per_unit` bytes of work.
pub const bytes_per_unit = 4096;
/// The bytes of work of one entry of a table, one element of a list, or
/// one compare of a sort.
pub const entry_units = 64;

/// Uses one compute unit for each `bytes_per_unit` bytes of work. The caller
/// charges the work before it does the work, when it knows the size.
pub fn chargeWork(it: *Interp, units: usize) Error!void {
    const cost = units / bytes_per_unit;
    try it.spendUnits(cost);
}

/// Uses the steps of a scan or a build of `n` entries.
pub fn chargeEntries(it: *Interp, n: usize) Error!void {
    return chargeWork(it, n *| entry_units);
}

/// Counts the units of work of a loop, and uses one step for each
/// `bytes_per_unit` units. The rest stays for the next call of `add`.
pub const Meter = struct {
    units: usize = 0,

    pub inline fn add(m: *Meter, it: *Interp, n: usize) Error!void {
        m.units +|= n;
        if (m.units >= bytes_per_unit) {
            try chargeWork(it, m.units);
            m.units %= bytes_per_unit;
        }
    }
};

/// The first position of `needle` in `hay` at or after `start`, or null.
/// The search is Boyer-Moore-Horspool. Each compare of the needle uses
/// `needle.len` units of the compute limit, so a text that makes each
/// position compare the full needle uses steps for that work.
fn findFirst(it: *Interp, hay: []const u8, start: usize, needle: []const u8) Error!?usize {
    if (needle.len <= vector_needle) return findVector(it, hay, start, needle);
    if (needle.len > hay.len) return null;
    var skip: [256]usize = @splat(needle.len);
    for (needle[0 .. needle.len - 1], 0..) |c, k| skip[c] = needle.len - 1 - k;
    var meter: Meter = .{};
    var i = start;
    while (i <= hay.len - needle.len) {
        try meter.add(it, needle.len);
        if (eql(hay[i..][0..needle.len], needle)) return i;
        i += skip[hay[i + needle.len - 1]];
    }
    return null;
}

/// The longest needle of the vector search (`bytescan.indexOf`). A
/// window of `find_window` bytes then has at most `find_window` times
/// this many compares, and each window charges its bytes to the meter
/// before the search, so the compute limit stops a long search on time.
/// A longer needle goes through the steps of `findFirst`.
const vector_needle = 64;
const find_window = 1 << 16;

fn findVector(it: *Interp, hay: []const u8, start: usize, needle: []const u8) Error!?usize {
    if (needle.len == 0 or needle.len > hay.len) return null;
    var i = start;
    while (i + needle.len <= hay.len) {
        const end = @min(hay.len, i + find_window + needle.len - 1);
        try chargeWork(it, end - i);
        if (bytescan.indexOf(hay[0..end], i, needle)) |p| return p;
        i = end - needle.len + 1;
    }
    return null;
}

fn findVectorLast(it: *Interp, hay: []const u8, needle: []const u8) Error!?usize {
    if (needle.len == 0 or needle.len > hay.len) return null;
    var end = hay.len;
    while (end >= needle.len) {
        const lo = end -| (find_window + needle.len - 1);
        try chargeWork(it, end - lo);
        if (bytescan.lastIndexOf(hay[lo..end], needle)) |p| return lo + p;
        if (lo == 0) break;
        end = lo + needle.len - 1;
    }
    return null;
}

/// The last position of `needle` in `hay`, or null. It is the reverse
/// form of `findFirst`, with the same use of steps.
fn findLast(it: *Interp, hay: []const u8, needle: []const u8) Error!?usize {
    if (needle.len <= vector_needle) return findVectorLast(it, hay, needle);
    if (needle.len > hay.len) return null;
    var skip: [256]usize = @splat(needle.len);
    var k = needle.len - 1;
    while (k > 0) : (k -= 1) skip[needle[k]] = k;
    var meter: Meter = .{};
    var i = hay.len - needle.len;
    while (true) {
        try meter.add(it, needle.len);
        if (eql(hay[i..][0..needle.len], needle)) return i;
        const back = skip[hay[i]];
        if (back > i) return null;
        i -= back;
    }
}

/// A glob match that uses the compute limit: one step for each 4096 units of
/// the pattern length times the string length.
pub fn globSteps(it: *Interp, pat: []const u8, s: []const u8, nocase: bool) Error!bool {
    try chargeWork(it, pat.len *| s.len);
    return globMatch(pat, s, nocase);
}

/// The count of characters of a UTF-8 string: the bytes that do not
/// continue a character.
pub fn charCount(s: []const u8) usize {
    // Eight bytes at a time: a continuation byte has bit 7 set and bit 6
    // clear, so `w & ~(w << 1)` keeps bit 7 of each one.
    var cont: usize = 0;
    var i: usize = 0;
    // A target with SIMD counts the bytes of one vector at a time. A
    // block of at most 255 vectors keeps each lane count in a byte.
    if (comptime value.byteLanes()) |n| {
        const V = @Vector(n, u8);
        while (i + n <= s.len) {
            var acc: V = @splat(0);
            var k: usize = 0;
            while (k < 255 and i + n <= s.len) : ({
                k += 1;
                i += n;
            }) {
                const v: V = s[i..][0..n].*;
                acc += @intFromBool(v & @as(V, @splat(0xC0)) == @as(V, @splat(0x80)));
            }
            cont += @reduce(.Add, @as(@Vector(n, u16), acc));
        }
    }
    const high: u64 = 0x8080808080808080;
    while (i + 8 <= s.len) : (i += 8) {
        const w = std.mem.readInt(u64, s[i..][0..8], .little);
        cont += @popCount(w & ~(w << 1) & high);
    }
    while (i < s.len) : (i += 1) cont += @intFromBool(s[i] & 0xC0 == 0x80);
    return s.len - cont;
}

/// The count of characters of a string of a value. The count of a long
/// string in the heap goes in the cache of the heap, so a loop of
/// `string index` over one string counts it once.
/// The character count of the value `v`: the byte count of a byte array.
pub fn lengthOf(it: *Interp, v: Value) Error!usize {
    if (v == .bytes) return v.bytes.data.len;
    return charCountOf(it, try it.str(v));
}

/// The count of characters of text in the modified UTF-8 of Tcl, as
/// Tcl_NumUtfChars counts it: C0 80 is one character (U+0000), and a
/// byte that does not start a whole sequence is one character. Valid
/// UTF-8 takes the vector count of `charCount`.
pub fn charCountTcl(s: []const u8) usize {
    if (std.unicode.utf8ValidateSlice(s)) return charCount(s);
    var n: usize = 0;
    var i: usize = 0;
    while (i < s.len) : (n += 1) {
        const c = s[i];
        const tail: usize = if (c < 0xC0) 0 else if (c < 0xE0) 1 else if (c < 0xF0) 2 else if (c < 0xF8) 3 else 0;
        var ok = i + tail < s.len;
        if (ok) for (s[i + 1 ..][0..tail]) |b| {
            if (b & 0xC0 != 0x80) ok = false;
        };
        i += if (ok) 1 + tail else 1;
    }
    return n;
}

test "charCountTcl counts a stray byte as one character, as Tcl does" {
    try std.testing.expectEqual(@as(usize, 5), charCountTcl("h\xc3\xa9llo"));
    try std.testing.expectEqual(@as(usize, 1), charCountTcl("\xc0\x80"));
    try std.testing.expectEqual(@as(usize, 1), charCountTcl("\x80"));
    try std.testing.expectEqual(@as(usize, 3), charCountTcl("a\xe2\x82"));
    try std.testing.expectEqual(@as(usize, 2), charCountTcl("\xf0\x9f\x98\x80!"));
    try std.testing.expectEqual(@as(usize, 2), charCountTcl("\xff\xfe"));
}

test "rawStep reads an overlong or out-of-range lead as one byte, as Tcl 9.1" {
    try std.testing.expectEqual(@as(usize, 1), rawStep("\xc0\x80", 0));
    try std.testing.expectEqual(@as(usize, 1), rawStep("\xc0\x81", 0));
    try std.testing.expectEqual(@as(usize, 1), rawStep("\xc1\xbf", 0));
    try std.testing.expectEqual(@as(usize, 1), rawStep("\xe0\x80\x80", 0));
    try std.testing.expectEqual(@as(usize, 1), rawStep("\xf0\x8f\xbf\xbf", 0));
    try std.testing.expectEqual(@as(usize, 1), rawStep("\xf4\x90\x80\x80", 0));
    try std.testing.expectEqual(@as(usize, 1), rawStep("\xf5\x80\x80\x80", 0));
    try std.testing.expectEqual(@as(usize, 2), rawStep("\xc2\x80", 0));
    try std.testing.expectEqual(@as(usize, 3), rawStep("\xed\xa1\x82", 0));
    try std.testing.expectEqual(@as(usize, 4), rawStep("\xf0\x9f\x98\x80", 0));
    try std.testing.expectEqual(@as(usize, 4), rawStep("\xf4\x8f\xbf\xbf", 0));
}

/// True once text from C has come into ztcl (`zside.fromModified`). Only
/// such text can hold bytes that start no whole UTF-8 sequence (raw
/// text): ztcl makes valid UTF-8. Before, the commands take the paths of
/// valid UTF-8 with no test of runs.
var foreign_text = std.atomic.Value(bool).init(false);

/// Notes that text from C comes into ztcl. It stays noted for the life
/// of the process.
pub fn noteForeignText() void {
    if (!foreign_text.load(.monotonic)) foreign_text.store(true, .monotonic);
}

inline fn rawPossible() bool {
    return foreign_text.load(.monotonic);
}

pub fn charCountOf(it: *Interp, s: []const u8) usize {
    if (s.len < 256) {
        if (!rawPossible() or validRuns(s)) return charCount(s);
        return tclCount(s);
    }
    if (it.heap.cachedCount(s)) |n| return n & ~raw_bit;
    // An ASCII start has one character for each byte: a test of the top
    // bits of 4 vectors at a time, with no count.
    const ascii = @import("more.zig").asciiPrefix(s);
    const rest = s[ascii..];
    const valid = !rawPossible() or validRuns(rest);
    const n = ascii + if (valid) charCount(rest) else tclCount(rest);
    it.heap.putCount(s, if (valid) n else n | raw_bit);
    return n;
}

/// The bit of a count in the count cache of the heap that marks text with
/// bytes that are not UTF-8 (raw text). A sweep clears the cache, and the
/// next count sets the bit again.
const raw_bit: usize = @as(usize, 1) << (@bitSizeOf(usize) - 1);

/// The count of `charCountTcl` with no check first: one walk, 8 ASCII
/// bytes at a time.
fn tclCount(s: []const u8) usize {
    var n: usize = 0;
    var i: usize = 0;
    while (i < s.len) {
        if (i + 8 <= s.len and std.mem.readInt(u64, s[i..][0..8], .little) & 0x8080808080808080 == 0) {
            i += 8;
            n += 8;
            continue;
        }
        i += rawStep(s, i);
        n += 1;
    }
    return n;
}

/// True when each lead byte of `s` has its whole run of continuation
/// bytes, and each continuation byte belongs to a lead byte. Then the
/// characters of `charCountTcl` are the characters of `charCount`, and
/// the walks of valid UTF-8 hold. Raw text, such as the bytes of an
/// object of a C package, fails: its characters follow `charCountTcl`.
///
/// A byte must continue a character when one of the 3 bytes before it is
/// a lead byte whose run reaches it: C0-F7 one byte on, E0-F7 two, F0-F7
/// three. The test compares that need with the continuation bytes, a
/// vector at a time, with loads at offsets 1, 2, and 3 back.
fn validText(s: []const u8) bool {
    return validRuns(s);
}

/// Whether the bytes C and D start an overlong sequence (C0 80 to C1 BF,
/// E0 80 to E0 9F, F0 80 to F0 8F) or one that is too large (F4 90 and
/// up). Each of its bytes is one character, as in Tcl 9.1 (string-14.23,
/// utf-1.16). The zero character of C, C0 80, is a zero byte here before
/// this (`zside.fromModified`); tclsh 8.6 counts it as one.
fn shortLead(c: u8, d: u8) bool {
    return switch (c) {
        0xC0, 0xC1, 0xF5...0xF7 => true,
        0xE0 => d < 0xA0,
        0xF0 => d < 0x90,
        0xF4 => d >= 0x90,
        else => false,
    };
}

fn validRuns(s: []const u8) bool {
    const lead = struct {
        inline fn need(b1: u8, b2: u8, b3: u8) bool {
            return b1 >= 0xC0 or b2 >= 0xE0 or b3 >= 0xF0;
        }
        inline fn at(t: []const u8, i: usize) bool {
            return need(if (i >= 1) t[i - 1] else 0, if (i >= 2) t[i - 2] else 0, if (i >= 3) t[i - 3] else 0);
        }
    };
    var i: usize = 0;
    if (comptime value.byteLanes()) |n| {
        const V = @Vector(n, u8);
        const B = @Vector(n, bool);
        if (s.len >= n) {
            const c0: V = @splat(0xC0);
            const e0: V = @splat(0xE0);
            const f0: V = @splat(0xF0);
            const f8: V = @splat(0xF8);
            while (true) {
                const a: V = s[i..][0..n].*;
                // The first window shifts in zero bytes; the others load
                // the bytes before them.
                const zero: V = @splat(0);
                const p1: V = if (i == 0) std.simd.mergeShift(zero, a, n - 1) else s[i - 1 ..][0..n].*;
                const p2: V = if (i == 0) std.simd.mergeShift(zero, a, n - 2) else s[i - 2 ..][0..n].*;
                const p3: V = if (i == 0) std.simd.mergeShift(zero, a, n - 3) else s[i - 3 ..][0..n].*;
                const n1: B = p1 >= c0;
                const need: B = @select(bool, n1, n1, @select(bool, p2 >= e0, p2 >= e0, p3 >= f0));
                const cont: B = (a & c0) == @as(V, @splat(0x80));
                // A byte of F8-FF is one character by both rules, but it is
                // no lead byte: the walk of `charCountTcl` takes it.
                if (@reduce(.Or, need != cont) or @reduce(.Or, a >= f8)) return false;
                // Few texts have one of these bytes: only then each is looked at.
                if (@reduce(.Or, (a & @as(V, @splat(0xFE))) == c0) or @reduce(.Or, a == e0) or @reduce(.Or, a >= f0)) {
                    for (i..@min(i + n, s.len - 1)) |k| if (shortLead(s[k], s[k + 1])) return false;
                }
                if (i + n >= s.len) return !lead.at(s, s.len);
                // The last window ends at the end, over some bytes again.
                // It needs 3 bytes before it.
                const next = @min(i + n, s.len - n);
                if (next < 3) {
                    i += n;
                    break;
                }
                i = next;
            }
        }
    }
    while (i < s.len) : (i += 1) {
        if (s[i] >= 0xF8) return false;
        if (i + 1 < s.len and shortLead(s[i], s[i + 1])) return false;
        if (lead.at(s, i) != (s[i] & 0xC0 == 0x80)) return false;
    }
    // A lead byte at the end with its run past the end.
    return !lead.at(s, s.len);
}

test "validText: whole runs only" {
    const ok = [_][]const u8{ "", "abc", "h\xc3\xa9llo", "\xe2\x82\xac", "\xf0\x9f\x98\x80!", "\xed\xa0\x80" };
    const bad = [_][]const u8{ "\x80", "\xa0G", "a\xe2\x82", "\xc3", "\xc3\x80\x80", "\xe2\xc3\xa9", "\xe2\x82\xac\x80", "\xc0\x80", "\xc1\xbf", "\xe0\x80\x80", "\xf0\x8f\xbf\xbf", "\xf4\x90\x80\x80", "\xf5\x80\x80\x80" };
    for (ok) |t| try std.testing.expect(validText(t));
    for (bad) |t| try std.testing.expect(!validText(t));
    // Long text, past the vector loop, with a bad byte at each place.
    var buf: [200]u8 = undefined;
    for (0..buf.len / 2) |j| @memcpy(buf[2 * j ..][0..2], "\xc3\xa9");
    try std.testing.expect(validText(&buf));
    // The count of each length, with the last window over bytes again.
    const unit = "a\xc3\xa9\xe6\x97\xa5";
    var long: [unit.len * 40]u8 = undefined;
    for (0..40) |j| @memcpy(long[j * unit.len ..][0..unit.len], unit);
    for (0..41) |j| {
        const t = long[0 .. j * unit.len];
        try std.testing.expect(validRuns(t));
        if (t.len > 0) try std.testing.expect(!validRuns(t[0 .. t.len - 1]));
    }
    for (0..buf.len) |j| {
        const was = buf[j];
        buf[j] = 0x80 ^ (was & 0x40);
        try std.testing.expect(!validText(&buf) or tclCount(&buf) == charCount(&buf));
        buf[j] = was;
    }
}

/// True when `s` is raw text. A long string reads the bit of the count
/// cache, which `charCountOf` of `s` set before.
fn rawText(it: *Interp, s: []const u8) bool {
    if (!rawPossible()) return false;
    if (s.len >= 256) if (it.heap.cachedCount(s)) |n| return n & raw_bit != 0;
    return !validText(s);
}

/// The byte count of the character at `i` of raw text: a whole sequence,
/// else one byte.
fn rawStep(s: []const u8, i: usize) usize {
    const c = s[i];
    const tail: usize = if (c < 0xC0) 0 else if (c < 0xE0) 1 else if (c < 0xF0) 2 else if (c < 0xF8) 3 else 0;
    if (tail == 0 or i + tail >= s.len or shortLead(c, s[i + 1])) return 1;
    for (s[i + 1 ..][0..tail]) |x| if (x & 0xC0 != 0x80) return 1;
    return 1 + tail;
}

/// The byte offset of character `k` of raw text, from the character
/// start `from` with the index `c`.
fn rawByte(s: []const u8, from: usize, c: usize, k: usize) usize {
    var i = from;
    var j = c;
    while (j < k and i < s.len) : (j += 1) i += rawStep(s, i);
    return i;
}

/// The character index of the byte offset `pos` of raw text, from the
/// character start `from` with the index `c`.
fn rawChar(s: []const u8, from: usize, c: usize, pos: usize) usize {
    var i = from;
    var j = c;
    while (i < pos) : (j += 1) i += rawStep(s, i);
    return j;
}

/// The byte offset of character `k` of a string with `n` characters, by
/// the rule of `charCountTcl`: in valid UTF-8 the same as the rule of
/// `charCount`.
pub fn byteOf(s: []const u8, n: usize, k: usize) usize {
    if (n == s.len) return @min(k, s.len);
    if (k >= n) return s.len;
    // Raw text has more characters than the bytes that continue none: a
    // byte that continues no whole run counts too. With no such byte, the
    // two rules find the same characters.
    return plainByte(s, k, !rawPossible() or charCount(s) == n);
}

/// The byte offset of character `k` of a short string: by the rule of
/// `charCount` when `plain`, else by the rule of `charCountTcl`.
fn plainByte(s: []const u8, k: usize, plain: bool) usize {
    if (!plain) return rawByte(s, 0, 0, k);
    var seen: usize = 0;
    for (s, 0..) |c, i| {
        if (c & 0xC0 != 0x80) {
            if (seen == k) return i;
            seen += 1;
        }
    }
    return s.len;
}

/// The byte offset after `count` characters from the character start
/// `from`, by the rule of `byteOf`: each byte that is no continuation
/// byte starts a character.
fn walkForward(s: []const u8, from: usize, count: usize) usize {
    var i = from;
    var left = count;
    while (left > 0 and i < s.len) : (left -= 1) {
        i += 1;
        while (i < s.len and s[i] & 0xC0 == 0x80) i += 1;
    }
    return i;
}

/// The byte offset `count` characters before the character start or the
/// end `from`.
fn walkBack(s: []const u8, from: usize, count: usize) usize {
    var i = from;
    var left = count;
    while (left > 0 and i > 0) : (left -= 1) {
        i -= 1;
        while (i > 0 and s[i] & 0xC0 == 0x80) i -= 1;
    }
    return i;
}

/// Whether a part of `part` bytes is so much shorter than its string of
/// `whole` bytes that the part gets a copy. Without one, the part holds the
/// memory of the whole string (ztcl#2667).
pub inline fn sparse(whole: usize, part: usize) bool {
    return whole >= 4096 and part <= whole / 8;
}

/// The value of the part `s` of the string `whole`.
pub inline fn partOf(it: *Interp, whole: []const u8, s: []const u8) Error!Value {
    if (!sparse(whole.len, s.len)) return .{ .str = s };
    if (s.len == 1 and s[0] < 0x80) return .{ .str = value.byteText(s[0]) };
    if (s.len == 0) return Value.empty;
    return .{ .str = try it.alloc().dupe(u8, s) };
}

/// As `byteOf`, for a string of a value: the walk starts at the nearest
/// of the start, the end, and the last place that an index found in
/// this string (`Heap.hints`), and the result is the new last place. A
/// loop that reads a long text with `string range` or `string index`
/// then walks only between its indexes. With `byteOf`, each call walked
/// from the start, and the loop took time in the square of the length.
pub fn byteAt(it: *Interp, s: []const u8, n: usize, k: usize) usize {
    if (n == s.len) return @min(k, s.len);
    if (k >= n) return s.len;
    // A short string, and a string that starts inside a character.
    if (s.len < 256 or s[0] & 0xC0 == 0x80) return byteOf(s, n, k);
    var c: usize = 0;
    var b: usize = 0;
    if (it.heap.hintOf(s)) |h| {
        c = h.char;
        b = h.byte;
    }
    if (rawText(it, s)) {
        // Raw text walks forward only: a byte that ends a sequence can
        // also be a character of its own.
        const at = if (k >= c) rawByte(s, b, c, k) else rawByte(s, 0, 0, k);
        it.heap.putHint(s, k, at);
        return at;
    }
    const at = if (k >= c)
        (if (n - k < k - c) walkBack(s, s.len, n - k) else walkForward(s, b, k - c))
    else
        (if (k < c - k) walkForward(s, 0, k) else walkBack(s, b, c - k));
    it.heap.putHint(s, k, at);
    return at;
}

/// The character index of the byte offset `pos` of `s`, a character
/// start or the end, with the last place of the string as for `byteAt`.
pub fn charAt(it: *Interp, s: []const u8, n: usize, pos: usize) usize {
    if (n == s.len) return pos;
    if (pos >= s.len) return n;
    if (s.len < 256 or s[0] & 0xC0 == 0x80) return if (!rawPossible() or charCount(s) == n) charCount(s[0..pos]) else rawChar(s, 0, 0, pos);
    var c: usize = 0;
    var b: usize = 0;
    if (it.heap.hintOf(s)) |h| {
        c = h.char;
        b = h.byte;
    }
    if (rawText(it, s)) {
        const k = if (pos >= b) rawChar(s, b, c, pos) else rawChar(s, 0, 0, pos);
        it.heap.putHint(s, k, pos);
        return k;
    }
    const k = if (pos >= b)
        (if (s.len - pos < pos - b) n - charCount(s[pos..]) else c + charCount(s[b..pos]))
    else
        (if (pos < b - pos) charCount(s[0..pos]) else c - charCount(s[pos..b]));
    it.heap.putHint(s, k, pos);
    return k;
}

/// The subcommand that the site `cmd` keeps for the command function
/// `self`, or null. A site whose second word is a literal keeps the enum
/// value of its subcommand in `Cmd.sub`, with the address of `self` in
/// `Cmd.sub_fn` (see `noteSub`). A hit needs the same function, the same
/// word count, and the value of the literal word in `argv[1]`. So a
/// rename or an alias finds the name again. The hint depends only on the
/// literal, on the function, and on the release of the interpreter of
/// the site, so it needs no epoch.
pub inline fn siteSub(comptime Sub: type, comptime self: interp.NativeFn, argv: []const Value, cmd: ?*Cmd) ?Sub {
    const c = cmd orelse return null;
    if (c.sub_fn != @intFromPtr(self) or !siteLit(c, argv)) return null;
    return @fromBackingInt(@as(@typeInfo(Sub).@"enum".tag_type, @intCast(c.sub)));
}

/// Keeps the subcommand `s` of `argv[1]` in the site `cmd`.
pub inline fn noteSub(comptime Sub: type, comptime self: interp.NativeFn, argv: []const Value, cmd: ?*Cmd, s: Sub) void {
    const c = cmd orelse return;
    if (!siteLit(c, argv)) return;
    c.sub_fn = @intFromPtr(self);
    c.sub = @backingInt(s);
}

/// True when `argv[1]` is the literal second word of the site `c`.
fn siteLit(c: *const Cmd, argv: []const Value) bool {
    if (c.has_expand or c.words.len != argv.len or argv.len < 2) return false;
    const lit = switch (c.words[1].kind) {
        .lit => |v| v,
        else => return false,
    };
    return lit == .str and argv[1] == .str and lit.str.ptr == argv[1].str.ptr and lit.str.len == argv[1].str.len;
}

/// The subcommands of `string`.
pub const StringSub = enum { bytelength, length, index, insert, range, equal, compare, first, last, map, tolower, toupper, totitle, trim, trimleft, trimright, repeat, is, match, reverse, cat, replace, wordstart, wordend };

pub fn cmdString(it: *Interp, argv: []const Value, cmd: ?*Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("string subcommand ?arg ...?");
    const a = it.alloc();
    const sub = try it.str(argv[1]);
    const args = argv[2..];
    const Sub = StringSub;
    const which = siteSub(Sub, &cmdString, argv, cmd) orelse blk: {
        const w = try @import("tcl9.zig").pick(it, Sub, sub, .{ .v8_6 = &.{.bytelength}, .v9_1 = &.{.insert}, .code = "TCL LOOKUP SUBCOMMAND" });
        noteSub(Sub, &cmdString, argv, cmd, w);
        break :blk w;
    };
    switch (which) {
        .insert => {
            if (args.len != 3) return it.wrongArgs("string insert string index insertString");
            const s = try it.str(args[0]);
            const n = charCountOf(it, s);
            var i = try index(it, args[1], n);
            if (std.mem.startsWith(u8, value.trimSpace(try it.str(args[1])), "end")) i +|= 1;
            const at: usize = @intCast(std.math.clamp(i, 0, @as(i64, @intCast(n))));
            const b = byteAt(it, s, n, at);
            return .{ .str = try std.mem.concat(a, u8, &.{ s[0..b], try it.str(args[2]), s[b..] }) };
        },
        .bytelength => {
            if (args.len != 1) return it.wrongArgs("string bytelength string");
            if (args[0] == .bytes) return .{ .int = @intCast(args[0].bytes.textLen()) };
            return .{ .int = @intCast((try it.str(args[0])).len) };
        },
        .length => {
            if (args.len == 2 and try isGrapheme(it, args[0])) return text_cmd.length(it, try it.str(args[1]));
            if (args.len != 1) return it.wrongArgs("string length string");
            return .{ .int = @intCast(try lengthOf(it, args[0])) };
        },
        .index => {
            if (args.len == 3 and try isGrapheme(it, args[0])) return text_cmd.index(it, try it.str(args[1]), args[2]);
            if (args.len != 2) return it.wrongArgs("string index string charIndex");
            if (args[0] == .bytes) {
                const d = args[0].bytes.data;
                const i = try index(it, args[1], d.len);
                if (i < 0 or i >= d.len) return Value.empty;
                return .{ .str = value.byteText(d[@intCast(i)]) };
            }
            const s = try it.str(args[0]);
            const n = charCountOf(it, s);
            const i = try index(it, args[1], n);
            if (i < 0 or i >= n) return Value.empty;
            const at = byteAt(it, s, n, @intCast(i));
            // The character runs to the next start: one step by the rule of
            // `charCountTcl`, with no second walk.
            return partOf(it, s, s[at..][0..rawStep(s, at)]);
        },
        .range => {
            if (args.len == 4 and try isGrapheme(it, args[0])) return text_cmd.range(it, try it.str(args[1]), args[2], args[3]);
            if (args.len != 3) return it.wrongArgs("string range string first last");
            // A first index of end+1 or more gives an empty string with no
            // read of the last index, as the compiled `string range` of Tcl
            // does (#1610). In Tcl 9.1 the first such index is end+2.
            if (args[1] == .str and std.mem.startsWith(u8, args[1].str, "end")) {
                const k = index(it, args[1], 0) catch |e| if (e == error.TclError) -1 else return e;
                if (k >= @intFromBool(it.tcl9())) return Value.empty;
            }
            if (args[0] == .bytes) {
                const d = args[0].bytes.data;
                const r = clampRange(try index(it, args[1], d.len), try index(it, args[2], d.len), d.len) orelse return Value.empty;
                return value.newBytes(a, d[r[0] .. r[1] + 1]);
            }
            const s = try it.str(args[0]);
            const n = charCountOf(it, s);
            const r = clampRange(try index(it, args[1], n), try index(it, args[2], n), n) orelse return Value.empty;
            if (s.len < 256 and n != s.len) {
                // A short string tests its runs once for both ends.
                const plain = !rawPossible() or charCount(s) == n;
                const to = if (r[1] + 1 >= n) s.len else plainByte(s, r[1] + 1, plain);
                return .{ .str = s[plainByte(s, r[0], plain)..to] };
            }
            const from = byteAt(it, s, n, r[0]);
            return partOf(it, s, s[from..byteAt(it, s, n, r[1] + 1)]);
        },
        .replace => {
            if (args.len != 3 and args.len != 4) return it.wrongArgs("string replace string first last ?string?");
            const s = try it.str(args[0]);
            const n = charCountOf(it, s);
            var first = try index(it, args[1], n);
            var last = try index(it, args[2], n);
            const count: i64 = @intCast(n);
            // A first index at or past the end gives the string with no
            // change, also for an empty string, as in tclsh (ztcl#1236).
            if (last < first or last < 0 or first >= count) return args[0];
            first = @max(first, 0);
            last = @min(last, count - 1);
            const mid = if (args.len == 4) try it.str(args[3]) else "";
            const head = byteAt(it, s, n, @intCast(first));
            const tail_at = if (last < first) head else byteAt(it, s, n, @intCast(last + 1));
            return .{ .str = try std.mem.concat(a, u8, &.{ s[0..head], mid, s[tail_at..] }) };
        },
        .equal, .compare => {
            const usage = if (which == .equal) "string equal ?-nocase? ?-length int? string1 string2" else "string compare ?-nocase? ?-length int? string1 string2";
            if (args.len < 2 or args.len > 5) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"{s}\"", .{usage});
            var nocase = false;
            var limit: ?usize = null;
            var i: usize = 0;
            while (i + 2 < args.len) : (i += 1) {
                const o = try it.str(args[i]);
                if (o.len >= 2 and std.mem.startsWith(u8, "-nocase", o)) {
                    nocase = true;
                } else if (o.len >= 2 and std.mem.startsWith(u8, "-length", o)) {
                    if (i + 3 >= args.len) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"{s}\"", .{usage});
                    i += 1;
                    const n = try it.int86(args[i]);
                    if (n >= 0) limit = @intCast(n);
                } else return it.failWord("TCL LOOKUP INDEX option", o, "bad option \"{s}\": must be -nocase or -length", .{o});
            }
            const x = args[args.len - 2];
            const y = args[args.len - 1];
            // Two byte arrays: one character for each byte, and the order
            // of the bytes is the order of the characters.
            const o = if (x == .bytes and y == .bytes and !nocase) blk: {
                const m = limit orelse std.math.maxInt(usize);
                const dx = x.bytes.data;
                const dy = y.bytes.data;
                break :blk value.orderBytes(dx[0..@min(m, dx.len)], dy[0..@min(m, dy.len)]);
            } else compareStrings(try it.str(x), try it.str(y), nocase, limit);
            if (which == .equal) return .{ .int = @intFromBool(o == .eq) };
            return .{ .int = switch (o) {
                .lt => -1,
                .eq => 0,
                .gt => 1,
            } };
        },
        .first, .last => {
            if (args.len != 2 and args.len != 3) {
                return if (which == .first) it.wrongArgs("string first needleString haystackString ?startIndex?") else if (it.tcl9()) it.wrongArgs("string last needleString haystackString ?lastIndex?") else it.wrongArgs("string last needleString haystackString ?startIndex?");
            }
            const needle = try it.str(args[0]);
            const hay = try it.str(args[1]);
            if (needle.len == 0) {
                // A bad index is an error also with an empty needle.
                if (args.len == 3) _ = try index(it, args[2], 0);
                return .{ .int = -1 };
            }
            // The indexes count characters; the search uses bytes.
            const n = charCountOf(it, hay);
            const count: i64 = @intCast(n);
            if (which == .first) {
                var start: usize = 0;
                if (args.len == 3) {
                    const at = try index(it, args[2], n);
                    if (at >= count) return .{ .int = -1 };
                    start = byteAt(it, hay, n, @intCast(@max(at, 0)));
                }
                const pos = try findFirst(it, hay, start, needle) orelse return .{ .int = -1 };
                return .{ .int = @intCast(charAt(it, hay, n, pos)) };
            }
            var end: usize = hay.len;
            if (args.len == 3) {
                const at = try index(it, args[2], n);
                if (at < 0) return .{ .int = -1 };
                end = byteAt(it, hay, n, @intCast(@min(at +| 1, count)));
            }
            const pos = try findLast(it, hay[0..end], needle) orelse return .{ .int = -1 };
            return .{ .int = @intCast(charAt(it, hay, n, pos)) };
        },
        .map => {
            var nocase = false;
            if (args.len != 2 and args.len != 3) return it.wrongArgs("string map ?-nocase? charMap string");
            if (args.len == 3) {
                const o = try it.str(args[0]);
                if (o.len < 2 or !std.mem.startsWith(u8, "-nocase", o)) return it.failWord("TCL LOOKUP INDEX option", o, "bad option \"{s}\": must be -nocase", .{o});
                nocase = true;
            }
            const pairs = try it.list(args[args.len - 2]);
            if (pairs.len % 2 != 0) return it.failCode("TCL OPERATION MAP UNBALANCED", "char map list unbalanced", .{});
            const s = try it.str(args[args.len - 1]);
            const keys = try a.alloc([]const u8, pairs.len);
            for (pairs, keys) |p, *k| k.* = try it.str(p);
            // The first bytes of the keys. A byte that starts no key
            // goes to the output in a run with no compare.
            var starts: [256]bool = @splat(false);
            for (0..keys.len / 2) |k| {
                const key = keys[2 * k];
                if (key.len == 0) continue;
                starts[key[0]] = true;
                if (nocase) {
                    // A letter of ASCII matches its two cases, and each
                    // byte of a letter outside ASCII can start a match.
                    const low = ucd.toLower(ucd.next(key, 0).cp);
                    if (low < 128) {
                        starts[@intCast(low)] = true;
                        starts[std.ascii.toUpper(@intCast(low))] = true;
                    }
                    @memset(starts[128..], true);
                }
            }
            var out: std.ArrayList(u8) = .empty;
            // Each compare of a key uses its length in units of work.
            var meter: Meter = .{};
            const start_set: bytescan.Dyn = .init(starts);
            var i: usize = 0;
            outer: while (i < s.len) {
                if (!starts[s[i]]) {
                    const j = start_set.find(s, i + 1);
                    // The units of the compares that the run skips: each
                    // key that fits at a position of the run.
                    var k: usize = 0;
                    while (k < keys.len) : (k += 2) {
                        const len = keys[k].len;
                        if (len == 0 or len > s.len) continue;
                        const fits = @min(j, s.len - len + 1) -| i;
                        try meter.add(it, len *| fits);
                    }
                    try out.appendSlice(a, s[i..j]);
                    i = j;
                    continue;
                }
                var k: usize = 0;
                while (k < keys.len) : (k += 2) {
                    const key = keys[k];
                    if (key.len == 0) continue;
                    if (!nocase and i + key.len > s.len) continue;
                    try meter.add(it, key.len);
                    const got: ?usize = if (nocase) foldPrefix(s[i..], key) else if (eql(s[i .. i + key.len], key)) key.len else null;
                    if (got) |len| {
                        try out.appendSlice(a, keys[k + 1]);
                        i += len;
                        continue :outer;
                    }
                }
                // With no case, step over a whole character, so that no
                // match starts inside one.
                const step_len: usize = if (nocase) @max(1, ucd.next(s, i).len) else 1;
                try out.appendSlice(a, s[i .. i + step_len]);
                i += step_len;
            }
            return .{ .str = out.items };
        },
        .tolower, .toupper, .totitle => {
            if (args.len < 1 or args.len > 3) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"string {s} string ?first? ?last?\"", .{@tagName(which)});
            const s = try it.str(args[0]);
            const n = charCountOf(it, s);
            var first: i64 = 0;
            var last: i64 = @as(i64, @intCast(n)) - 1;
            if (args.len >= 2) {
                // One index before the start is the first character.
                first = @max(try index(it, args[1], n), 0);
                last = if (args.len == 3) try index(it, args[2], n) else first;
            }
            if (last >= n) last = @as(i64, @intCast(n)) - 1;
            if (first > last) return args[0];
            // ASCII text has one byte for each character, and the case
            // maps of ASCII change only the letters.
            if (n == s.len and which != .totitle) {
                const out = try a.dupe(u8, s);
                const lo: usize = @intCast(first);
                const hi: usize = @intCast(last + 1);
                if (which == .tolower) {
                    for (out[lo..hi]) |*c| c.* = std.ascii.toLower(c.*);
                } else for (out[lo..hi]) |*c| c.* = std.ascii.toUpper(c.*);
                return .{ .str = out };
            }
            var out: std.ArrayList(u8) = .empty;
            var i: usize = 0;
            var k: i64 = 0;
            while (i < s.len) : (k += 1) {
                const d = ucd.next(s, i);
                if (k < first or k > last) {
                    try out.appendSlice(a, s[i .. i + d.len]);
                } else {
                    const cp = switch (which) {
                        .tolower => ucd.toLower(d.cp),
                        .toupper => ucd.toUpper(d.cp),
                        else => if (k == first) ucd.toTitle(d.cp) else ucd.toLowerAfterTitle(d.cp),
                    };
                    try ucd.appendCp(a, &out, cp);
                }
                i += d.len;
            }
            return .{ .str = out.items };
        },
        .trim, .trimleft, .trimright => {
            if (args.len != 1 and args.len != 2) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"string {s} string ?chars?\"", .{@tagName(which)});
            const s = try it.str(args[0]);
            const chars: ?[]const u8 = if (args.len == 2) try it.str(args[1]) else null;
            return .{ .str = try trimChars(it, s, chars, which != .trimright, which != .trimleft) };
        },
        .repeat => {
            if (args.len != 2) return it.wrongArgs("string repeat string count");
            const bytes = args[0] == .bytes;
            // A byte array repeats its bytes. The limit and the compute
            // units come from the length of the string form, as for a
            // string.
            const s = if (bytes) args[0].bytes.data else try it.str(args[0]);
            const text_len = if (bytes) args[0].bytes.textLen() else s.len;
            const n = try it.int86(args[1]);
            if (n <= 0 or s.len == 0) return Value.empty;
            const text_total = std.math.mul(usize, text_len, @intCast(n)) catch return it.fail("result exceeds max size for a Tcl value", .{});
            if (text_total > 1 << 28) return it.fail("result exceeds max size for a Tcl value", .{});
            try chargeWork(it, text_total);
            const total = s.len * @as(usize, @intCast(n));
            const out = try a.alloc(u8, total);
            // Each copy doubles the filled part, so the time is linear in
            // the result also for a short string.
            @memcpy(out[0..s.len], s);
            var done = s.len;
            while (done < total) {
                const k = @min(done, total - done);
                @memcpy(out[done..][0..k], out[0..k]);
                done += k;
            }
            if (bytes) return value.newBytes(a, out);
            return .{ .str = out };
        },
        .reverse => {
            if (args.len == 2 and try isGrapheme(it, args[0])) return text_cmd.reverse(it, try it.str(args[1]));
            if (args.len != 1) return it.wrongArgs("string reverse string");
            const s = try it.str(args[0]);
            const out = try a.alloc(u8, s.len);
            // Each character keeps the order of its bytes.
            var i: usize = 0;
            while (i < s.len) {
                var e = i + 1;
                while (e < s.len and s[e] & 0xC0 == 0x80) e += 1;
                @memcpy(out[s.len - e .. s.len - i], s[i..e]);
                i = e;
            }
            return .{ .str = out };
        },
        .cat => {
            var out: std.ArrayList(u8) = .empty;
            // Byte arrays give a byte array.
            for (args) |v| {
                if (v != .bytes) break;
            } else if (args.len > 0) {
                for (args) |v| try out.appendSlice(a, v.bytes.data);
                return value.newBytes(a, out.items);
            }
            for (args) |v| try out.appendSlice(a, try it.str(v));
            return .{ .str = out.items };
        },
        .match => {
            var nocase = false;
            if (args.len != 2 and args.len != 3) return it.wrongArgs("string match ?-nocase? pattern string");
            if (args.len == 3) {
                const o = try it.str(args[0]);
                if (o.len < 2 or !std.mem.startsWith(u8, "-nocase", o)) return it.failWord("TCL LOOKUP INDEX option", o, "bad option \"{s}\": must be -nocase", .{o});
                nocase = true;
            }
            var pat = try it.str(args[args.len - 2]);
            if (nocase) pat = try std.ascii.allocLowerString(a, pat);
            return .{ .int = @intFromBool(try globSteps(it, pat, try it.str(args[args.len - 1]), nocase)) };
        },
        .wordstart, .wordend => {
            if (args.len != 2) {
                if (which == .wordend) return it.wrongArgs("string wordend string index");
                return it.wrongArgs("string wordstart string index");
            }
            const s = try it.str(args[0]);
            var cps: std.ArrayList(u21) = .empty;
            var bi: usize = 0;
            while (bi < s.len) {
                const d = ucd.next(s, bi);
                try cps.append(a, d.cp);
                bi += d.len;
            }
            const t = cps.items;
            const n = try index(it, args[1], t.len);
            if (t.len == 0) return .{ .int = 0 };
            var at: usize = if (n < 0) 0 else @intCast(n);
            if (which == .wordend) {
                if (at >= t.len) return .{ .int = @intCast(t.len) };
                if (!ucd.isWordChar(t[at])) return .{ .int = @intCast(at + 1) };
                while (at < t.len and ucd.isWordChar(t[at])) at += 1;
                return .{ .int = @intCast(at) };
            }
            if (at >= t.len) at = t.len - 1;
            if (!ucd.isWordChar(t[at])) return .{ .int = @intCast(at) };
            while (at > 0 and ucd.isWordChar(t[at - 1])) at -= 1;
            return .{ .int = @intCast(at) };
        },
        .is => return stringIs(it, args),
    }
}

const class_names = [_][]const u8{ "alnum", "alpha", "ascii", "control", "boolean", "digit", "double", "entier", "false", "graph", "integer", "list", "lower", "print", "punct", "space", "true", "upper", "wideinteger", "wordchar", "xdigit" };
/// The classes of Tcl 9.1: also `dict`.
const class_names9 = [_][]const u8{ "alnum", "alpha", "ascii", "control", "boolean", "dict", "digit", "double", "entier", "false", "graph", "integer", "list", "lower", "print", "punct", "space", "true", "upper", "wideinteger", "wordchar", "xdigit" };

/// The full class names of `string is`, each to itself.
const class_table = blk: {
    var kvs: [class_names9.len]struct { []const u8, []const u8 } = undefined;
    for (class_names9, 0..) |n, i| kvs[i] = .{ n, n };
    break :blk std.StaticStringMap([]const u8).initComptime(kvs);
};

fn classOk(class: []const u8, c: u21) bool {
    if (eql(class, "alnum")) return ucd.isAlnum(c);
    if (eql(class, "alpha")) return ucd.isAlpha(c);
    if (eql(class, "ascii")) return c < 128;
    if (eql(class, "control")) return ucd.isControl(c);
    if (eql(class, "digit")) return ucd.isDigit(c);
    if (eql(class, "graph")) return ucd.isGraph(c);
    if (eql(class, "lower")) return ucd.isLower(c);
    if (eql(class, "print")) return ucd.isPrint(c);
    if (eql(class, "punct")) return ucd.isPunct(c);
    if (eql(class, "space")) return ucd.isSpace(c);
    if (eql(class, "upper")) return ucd.isUpper(c);
    if (eql(class, "wordchar")) return ucd.isWordChar(c);
    return c < 128 and std.ascii.isHex(@intCast(c));
}

/// The index of `string is -failindex` for a text that is not a number
/// of the class: the end of the longest number at its start, as
/// `TclParseNumber` in `StringIsCmd` of Tcl (generic/tclCmdMZ.c), or 0
/// when no number is there. After a `_` that no digit follows, as in
/// `127_`, Tcl 9.1 gives the index of the last digit, and this index is
/// one more.
fn numberPrefix(it: *Interp, s: []const u8, double: bool) usize {
    const n = value.scanNumber(s, .{ .prefix = true, .int_only = !double, .nine = it.tcl9() });
    return if (n.ok) n.end else 0;
}

fn stringIs(it: *Interp, args: []const Value) Error!Value {
    const a = it.alloc();
    if (args.len < 2 or args.len > 5) return it.wrongArgs("string is class ?-strict? ?-failindex var? str");
    const word = try it.str(args[0]);
    const classes: []const []const u8 = if (it.tcl9()) &class_names9 else &class_names;
    var class: ?[]const u8 = null;
    var hits: usize = 0;
    // A full name needs one lookup in a table that the compiler builds;
    // a prefix takes the scan. `dict` is a class of Tcl 9 only.
    if (class_table.get(word)) |c| if (it.tcl9() or !eql(c, "dict")) {
        class = c;
        hits = 1;
    };
    if (hits == 0) for (classes) |c| {
        if (eql(c, word)) {
            class = c;
            hits = 1;
            break;
        }
        // An empty word is a prefix of every class, so it is ambiguous.
        if (std.mem.startsWith(u8, c, word)) {
            class = c;
            hits += 1;
        }
    };
    if (hits != 1) {
        var msg: std.ArrayList(u8) = .empty;
        try msg.print(a, "{s} class \"{s}\": must be ", .{ if (hits > 1) "ambiguous" else "bad", word });
        for (classes, 0..) |c, i| {
            if (i > 0) try msg.appendSlice(a, ", ");
            if (i == classes.len - 1) try msg.appendSlice(a, "or ");
            try msg.appendSlice(a, c);
        }
        return it.failWord("TCL LOOKUP INDEX class", word, "{s}", .{msg.items});
    }
    const cl = class.?;
    var strict = false;
    var fail_var: ?Value = null;
    var oi: usize = 1;
    while (oi < args.len - 1) : (oi += 1) {
        const o = try it.str(args[oi]);
        const strict_p = std.mem.startsWith(u8, "-strict", o);
        const fail_p = std.mem.startsWith(u8, "-failindex", o);
        if (strict_p and fail_p) {
            return it.failWord("TCL LOOKUP INDEX option", o, "ambiguous option \"{s}\": must be -strict or -failindex", .{o});
        } else if (strict_p) {
            strict = true;
        } else if (fail_p) {
            if (oi + 2 >= args.len) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"string is {s} ?-strict? ?-failindex var? str\"", .{cl});
            oi += 1;
            fail_var = args[oi];
        } else return it.failWord("TCL LOOKUP INDEX option", o, "bad option \"{s}\": must be -strict or -failindex", .{o});
    }
    const v = args[args.len - 1];
    const s = try it.str(v);
    var ok = true;
    var at: i64 = 0;
    if (s.len == 0) {
        // An empty string is a list, and a dict with no keys, also with -strict.
        ok = !strict or eql(cl, "list") or eql(cl, "dict");
    } else if (eql(cl, "boolean") or eql(cl, "true") or eql(cl, "false")) {
        ok = boolWordOf(s, cl);
    } else if (eql(cl, "integer") or eql(cl, "wideinteger") or eql(cl, "entier")) {
        const n = expr.intArg(it, v) catch |e| blk: {
            if (e != error.TclError) return e;
            break :blk null;
        };
        ok = n != null;
        // In Tcl 9, `integer` has each size, as `entier`.
        if (ok and !eql(cl, "entier") and !(eql(cl, "integer") and it.tcl9())) {
            if (n.? != .int) ok = eql(cl, "wideinteger") and it.tcl == .v8_6 and (try bigint.wide86(it, n.?)) != null;
            if (ok and eql(cl, "integer") and (n.?.int > 0xFFFFFFFF or n.?.int < -0x80000000)) ok = false;
        }
        if (!ok) {
            at = if (n != null) -1 else @intCast(numberPrefix(it, s, false));
        }
    } else if (eql(cl, "double")) {
        const end = numberPrefix(it, s, true);
        ok = v == .double or v == .int or end == s.len;
        if (!ok) at = @intCast(end);
    } else if (eql(cl, "list")) {
        ok = true;
        if (value.listFault(s) != null) {
            ok = false;
            at = @intCast(listFaultStart(s));
        }
    } else if (eql(cl, "dict")) {
        // As `list`: the index of the first character of the bad element,
        // and -1 for a list with an odd count of elements.
        if (value.listFault(s) != null) {
            ok = false;
            at = @intCast(listFaultStart(s));
        } else if ((try it.list(v)).len % 2 != 0) {
            ok = false;
            at = -1;
        }
    } else {
        var i: usize = 0;
        var k: usize = 0;
        while (i < s.len) : (k += 1) {
            const d = ucd.next(s, i);
            if (!classOk(cl, d.cp)) {
                ok = false;
                at = @intCast(k);
                break;
            }
            i += d.len;
        }
    }
    if (!ok) if (fail_var) |fv| try it.setVar(try it.str(fv), .{ .int = @intCast(at) });
    return .{ .int = @intFromBool(ok) };
}

/// The character index of the element with the open brace or quote.
fn listFaultStart(s: []const u8) usize {
    var i: usize = 0;
    var start: usize = 0;
    while (i < s.len) {
        while (i < s.len and std.ascii.isWhitespace(s[i])) i += 1;
        if (i >= s.len) break;
        start = i;
        if (s[i] == '{') {
            var depth: usize = 0;
            while (i < s.len) : (i += 1) {
                if (s[i] == '\\') {
                    i += 1;
                } else if (s[i] == '{') {
                    depth += 1;
                } else if (s[i] == '}') {
                    depth -= 1;
                    if (depth == 0) break;
                }
            }
            if (i >= s.len) return charCount(s[0..start]);
            i += 1;
            if (i < s.len and !std.ascii.isWhitespace(s[i])) return charCount(s[0..start]);
        } else if (s[i] == '"') {
            i += 1;
            while (i < s.len and s[i] != '"') : (i += 1) {
                if (s[i] == '\\') i += 1;
            }
            if (i >= s.len) return charCount(s[0..start]);
            i += 1;
            if (i < s.len and !std.ascii.isWhitespace(s[i])) return charCount(s[0..start]);
        } else {
            while (i < s.len and !std.ascii.isWhitespace(s[i])) : (i += 1) {
                if (s[i] == '\\') i += 1;
            }
        }
    }
    return charCount(s[0..start]);
}

/// True when `s` is a boolean word of the class. Tcl accepts a unique
/// prefix of the words, in any case.
fn boolWordOf(s: []const u8, class: []const u8) bool {
    const b = scalar.booleanWord(s) orelse return false;
    if (eql(class, "boolean")) return true;
    return b == eql(class, "true");
}

/// Compares by characters. A limit counts characters.
/// The length in bytes of the start of `s` that matches `key` with no
/// case, as `string map -nocase` of Tcl compares: each character in
/// lower case. The two lengths can differ, since a letter and its
/// lowercase can have UTF-8 forms of two lengths.
fn foldPrefix(s: []const u8, key: []const u8) ?usize {
    var i: usize = 0;
    var j: usize = 0;
    while (j < key.len) {
        if (i >= s.len) return null;
        const p = ucd.next(s, i);
        const q = ucd.next(key, j);
        if (ucd.toLower(p.cp) != ucd.toLower(q.cp)) return null;
        i += p.len;
        j += q.len;
    }
    return i;
}

fn compareStrings(x: []const u8, y: []const u8, nocase: bool, limit: ?usize) std.math.Order {
    // The start that the two strings have in common, byte for byte, has
    // no difference, so the loop of code points starts after it. Two
    // long strings with a long common start paid one decode of each
    // string for each character of it.
    var k = std.mem.indexOfDiff(u8, x, y) orelse return .eq;
    if (limit) |m| {
        // The limit counts characters. Only an ASCII start has one
        // character for each byte.
        k = @min(k, m);
        for (x[0..k], 0..) |b, at| if (b >= 0x80) {
            k = at;
            break;
        };
    } else {
        // Back to the first byte of the character with the difference:
        // a byte that is no continuation byte starts a character.
        while (k > 0 and k < x.len and x[k] & 0xC0 == 0x80) k -= 1;
        while (k > 0 and k < y.len and y[k] & 0xC0 == 0x80) k -= 1;
    }
    var i: usize = k;
    var j: usize = k;
    var n: usize = k;
    while (limit == null or n < limit.?) : (n += 1) {
        if (i >= x.len or j >= y.len) {
            if (i >= x.len and j >= y.len) return .eq;
            return if (i >= x.len) .lt else .gt;
        }
        const p = ucd.next(x, i);
        const q = ucd.next(y, j);
        const c = if (nocase) ucd.toLower(p.cp) else p.cp;
        const d = if (nocase) ucd.toLower(q.cp) else q.cp;
        if (c != d) return std.math.order(c, d);
        i += p.len;
        j += q.len;
    }
    return .eq;
}

/// The set of code points of `string trim`. The default set is the
/// Unicode spaces and NUL. A given set has a bitmap for the code points
/// below 256 and a hash table with linear probing for the others. So
/// the test of each code point of the string reads no list, and the
/// work is linear in the length of the string and of the set.
const TrimSet = struct {
    default: bool,
    low: std.StaticBitSet(256) = .empty,
    /// Each used slot holds a code point plus 1. An empty slot is 0.
    slots: []u32 = &.{},

    fn slotOf(slots: []const u32, cp: u21) usize {
        // The Fibonacci hash of the code point.
        const h: u32 = @as(u32, cp) *% 0x9E3779B1;
        return h & (slots.len - 1);
    }

    fn init(it: *Interp, chars: ?[]const u8) Error!TrimSet {
        const t = chars orelse return .{ .default = true };
        var set: TrimSet = .{ .default = false };
        var high: usize = 0;
        var i: usize = 0;
        while (i < t.len) {
            const d = ucd.next(t, i);
            if (d.cp < 256) set.low.set(d.cp) else high += 1;
            i += d.len;
        }
        if (high == 0) return set;
        const cap = std.math.ceilPowerOfTwo(usize, @max(16, 2 * high)) catch return error.OutOfMemory;
        set.slots = try it.alloc().alloc(u32, cap);
        @memset(set.slots, 0);
        i = 0;
        while (i < t.len) {
            const d = ucd.next(t, i);
            i += d.len;
            if (d.cp < 256) continue;
            var at = slotOf(set.slots, d.cp);
            var n: u32 = 0;
            while (set.slots[at] != 0 and set.slots[at] != @as(u32, d.cp) + 1) : (at = (at + 1) & (set.slots.len - 1)) {
                n +%= 1;
                if (n & 63 == 0) try step(it);
            }
            set.slots[at] = @as(u32, d.cp) + 1;
        }
        return set;
    }

    fn has(set: *const TrimSet, it: *Interp, cp: u21) Error!bool {
        if (set.default) return cp == 0 or ucd.isSpace(cp);
        if (cp < 256) return set.low.isSet(cp);
        if (set.slots.len == 0) return false;
        var at = slotOf(set.slots, cp);
        var n: u32 = 0;
        while (set.slots[at] != 0) : (at = (at + 1) & (set.slots.len - 1)) {
            if (set.slots[at] == @as(u32, cp) + 1) return true;
            // A long probe uses steps, as in the table of a dict.
            n +%= 1;
            if (n & 63 == 0) try step(it);
        }
        return false;
    }
};

fn trimChars(it: *Interp, s: []const u8, chars: ?[]const u8, left: bool, right: bool) Error![]const u8 {
    const set = try TrimSet.init(it, chars);
    var start: usize = 0;
    var end: usize = s.len;
    if (left) while (start < end) {
        const d = ucd.next(s, start);
        if (!try set.has(it, d.cp)) break;
        start += d.len;
    };
    if (right) while (end > start) {
        var k = end - 1;
        while (k > start and s[k] & 0xC0 == 0x80) k -= 1;
        const d = ucd.next(s, k);
        if (!try set.has(it, d.cp)) break;
        end = k;
    };
    return s[start..end];
}
