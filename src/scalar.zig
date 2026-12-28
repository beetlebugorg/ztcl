//! The rules of scalar values with no interpreter: integers, doubles,
//! booleans, and indexes. The commands and the C API (`cext/wrap.zig`)
//! use these functions, so a script and a C package get the same rules.
//!
//! A function of a value takes a `Value` of the kind int, double, or
//! str. The caller gives the text of a list, a tensor, or a byte array.
//! A function gives a `Fault` for a bad value. `message` gives the text
//! and the error code of Tcl for a fault.
//!
//! An index word (`parseIndex`) is an integer, two integers with + or -
//! between them, "end", or "end" with + or - and an integer. Tcl 9
//! (`wide`) reads each integer in 128 bits, with the bound of its sign
//! beyond, and takes no abbreviation of "end". Tcl 8.6 keeps the low 32
//! bits of an integer of at most 32 bits (`narrow32`).
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const value = @import("value.zig");
const bigint = @import("bigint.zig");
const Value = value.Value;

/// The faults of a scalar value. `message` gives the text and the
/// error code of Tcl for each one.
pub const Fault = error{
    /// No integer: "expected integer", TCL VALUE NUMBER.
    NotInteger,
    /// No integer where Tcl 8.6 wants a C int, or a double where it
    /// wants an integer: "expected integer", TCL VALUE INTEGER.
    NotIntegerKind,
    /// An integer out of the range of the C type.
    TooLarge,
    /// No double: "expected floating-point number".
    NotDouble,
    /// No boolean: "expected boolean value".
    NotBoolean,
    /// A NaN where a number must have a value.
    NotANumber,
    /// No index word.
    BadIndex,
};

/// The message of an error: the text is `head`, then `word`, then
/// `tail`, so a surface needs no memory to make it. `code` is the error
/// code of Tcl as list text.
pub const Message = struct {
    code: []const u8,
    head: []const u8,
    word: []const u8 = "",
    tail: []const u8 = "",
};

const too_large = "integer value too large to represent";

/// The message of Tcl for the fault `f` of the value with the text
/// `word`.
pub fn message(f: Fault, word: []const u8) Message {
    return switch (f) {
        error.NotInteger => expected("TCL VALUE NUMBER", "integer", word),
        error.NotIntegerKind => expected("TCL VALUE INTEGER", "integer", word),
        error.TooLarge => .{ .code = "ARITH IOVERFLOW {" ++ too_large ++ "}", .head = too_large },
        error.NotDouble => expected("TCL VALUE NUMBER", "floating-point number", word),
        error.NotBoolean => expected("TCL VALUE NUMBER", "boolean value", word),
        error.NotANumber => .{ .code = "TCL VALUE DOUBLE NAN", .head = "floating point value is Not a Number" },
        error.BadIndex => .{ .code = "TCL VALUE INDEX", .head = "bad index \"", .word = word, .tail = "\": must be integer?[+-]integer? or end?[+-]integer?" },
    };
}

fn expected(comptime code: []const u8, comptime what: []const u8, word: []const u8) Message {
    return .{ .code = code, .head = "expected " ++ what ++ " but got \"", .word = word, .tail = "\"" };
}

// ---- Integers and doubles ----

/// The wide integer of `v`. Integer text beyond 64 bits is too large.
pub fn wideOf(v: Value) Fault!i64 {
    return switch (v) {
        .int => |i| i,
        .double => error.NotIntegerKind,
        .str => |s| value.parseInt(s) orelse
            if (bigint.isIntegerText(s)) error.TooLarge else error.NotInteger,
        else => unreachable,
    };
}

/// The C int of `v`, as Tcl 8.6 reads it: an integer up to the range of
/// an unsigned int keeps its low 32 bits (`narrow32`).
pub fn intOf(v: Value) Fault!i32 {
    const w = wideOf(v) catch |e| return if (e == error.NotInteger) error.NotIntegerKind else e;
    return narrow32(w) orelse error.TooLarge;
}

/// The low 32 bits of an integer with a magnitude of at most 0xFFFFFFFF,
/// as a signed integer, as `TclGetIntFromObj` gives them: 4294967295 is
/// -1. Null for a larger magnitude.
pub fn narrow32(n: i64) ?i32 {
    if (n > 0xFFFFFFFF or n < -0xFFFFFFFF) return null;
    return @bitCast(@as(u32, @truncate(@as(u64, @bitCast(n)))));
}

/// The double of `v`. Integer text gives its value; NaN is no double.
pub fn doubleOf(v: Value) Fault!f64 {
    return switch (v) {
        .int => |i| @floatFromInt(i),
        .double => |d| d,
        .str => |s| {
            if (value.parseInt(s)) |w| return @floatFromInt(w);
            const d = value.parseDouble(s) orelse return error.NotDouble;
            return if (std.math.isNan(d)) error.NotDouble else d;
        },
        else => unreachable,
    };
}

/// True for the text of an octal number with a digit 8 or 9, such as
/// "09" or "0o19": the hint "looks like invalid octal number" of Tcl 8.6.
pub fn looksOctal(text: []const u8) bool {
    var s = value.trimSpace(text);
    if (s.len > 0 and (s[0] == '+' or s[0] == '-')) s = s[1..];
    if (s.len < 2 or s[0] != '0') return false;
    s = s[1..];
    if (s[0] == 'o' or s[0] == 'O') s = s[1..];
    if (s.len == 0) return false;
    var bad = false;
    for (s) |c| {
        if (c < '0' or c > '9') return false;
        if (c >= '8') bad = true;
    }
    return bad;
}

// ---- Booleans ----

/// A boolean word of Tcl: a unique prefix of true, yes, false, no, on,
/// or off, in any case. "o" alone is ambiguous. Spaces are not allowed.
pub fn boolWord(s: []const u8) ?bool {
    if (s.len == 0) return null;
    const yes = [_][]const u8{ "true", "yes" };
    const no = [_][]const u8{ "false", "no" };
    for (yes) |w| if (s.len <= w.len and std.ascii.eqlIgnoreCase(s, w[0..s.len])) return true;
    for (no) |w| if (s.len <= w.len and std.ascii.eqlIgnoreCase(s, w[0..s.len])) return false;
    if (std.ascii.eqlIgnoreCase(s, "on")) return true;
    if (s.len >= 2 and s.len <= 3 and std.ascii.eqlIgnoreCase(s, "off"[0..s.len])) return false;
    return null;
}

/// A strict boolean, as in tclsh: the words `0` and `1`, or a boolean
/// word such as `true` or `off`, or a unique prefix of one. A number
/// such as `2` or `0x1` is no boolean, and neither is `08`. This is not
/// the truth of `truthOf`, which takes each number.
pub fn booleanWord(s: []const u8) ?bool {
    if (std.mem.eql(u8, s, "0")) return false;
    if (std.mem.eql(u8, s, "1")) return true;
    return boolWord(s);
}

/// The truth of `v`, as `Tcl_GetBooleanFromObj` gives it: a number is
/// true when it is not zero, and a boolean word gives its value. An
/// integer beyond 64 bits is true. A NaN has no truth.
pub fn truthOf(v: Value) Fault!bool {
    return switch (v) {
        .int => |i| i != 0,
        .double => |d| if (std.math.isNan(d)) error.NotANumber else d != 0,
        .str => |s| {
            if (value.parseIntStrict(s)) |i| return i != 0;
            if (bigint.isIntegerText(s)) return true;
            if (value.parseDouble(s)) |d| return if (std.math.isNan(d)) error.NotANumber else d != 0;
            return boolWord(s) orelse error.NotBoolean;
        },
        else => unreachable,
    };
}

// ---- Names of a table ----

/// The result of `pick`: the place of the name, or no name, or more than
/// one name for a prefix.
pub const Pick = union(enum) { found: usize, bad, ambiguous };

/// The place of `key` in `names` by the rule of `Tcl_GetIndexFromObj`:
/// an equal name, or else a prefix of exactly one name. An empty key is
/// a prefix of each name, so it is ambiguous when there are two names or
/// more. With `exact`, only an equal name counts.
pub fn pick(names: []const []const u8, key: []const u8, exact: bool) Pick {
    var found: ?usize = null;
    var matches: usize = 0;
    for (names, 0..) |n, i| {
        if (std.mem.eql(u8, n, key)) return .{ .found = i };
        if (!exact and key.len > 0 and std.mem.startsWith(u8, n, key)) {
            found = i;
            matches += 1;
        }
    }
    if (!exact and key.len == 0 and names.len > 1) return .ambiguous;
    if (matches == 1) return .{ .found = found.? };
    return if (matches > 1) .ambiguous else .bad;
}

/// Appends the names of a table as `Tcl_GetIndexFromObj` lists them
/// after "must be ": "a", "a or b", or "a, b, or c". Empty names are
/// left out, as in Tcl.
pub fn appendNames(a: std.mem.Allocator, w: *std.ArrayList(u8), names: []const []const u8, prefix: []const u8) error{OutOfMemory}!void {
    var count: usize = 0;
    for (names) |n| count += @intFromBool(n.len > 0);
    var k: usize = 0;
    for (names) |n| {
        if (n.len == 0) continue;
        if (k > 0) try w.appendSlice(a, if (k + 1 == count) (if (count > 2) ", or " else " or ") else ", ");
        try w.appendSlice(a, prefix);
        try w.appendSlice(a, n);
        k += 1;
    }
}

test "pick follows Tcl_GetIndexFromObj" {
    const names = [_][]const u8{ "add", "append", "remove" };
    try std.testing.expectEqual(Pick{ .found = 2 }, pick(&names, "r", false));
    try std.testing.expectEqual(Pick{ .found = 0 }, pick(&names, "add", false));
    try std.testing.expectEqual(Pick.ambiguous, pick(&names, "a", false));
    try std.testing.expectEqual(Pick.ambiguous, pick(&names, "", false));
    try std.testing.expectEqual(Pick.bad, pick(&names, "r", true));
    try std.testing.expectEqual(Pick.bad, pick(&names, "x", false));
    var w: std.ArrayList(u8) = .empty;
    defer w.deinit(std.testing.allocator);
    try appendNames(std.testing.allocator, &w, &names, "-");
    try std.testing.expectEqualStrings("-add, -append, or -remove", w.items);
    w.clearRetainingCapacity();
    try appendNames(std.testing.allocator, &w, names[0..2], "");
    try std.testing.expectEqualStrings("add or append", w.items);
}

// ---- Indexes ----

/// An index word: an offset from the start, or from the last element.
pub const IndexWord = struct { from_end: bool, n: i128 };

/// The parse of an index word. `bad` holds the integer text that failed,
/// or "" for a word of the wrong form, for the octal hint (`looksOctal`).
pub const IndexParse = union(enum) { word: IndexWord, bad: []const u8 };

/// Parses an index word of Tcl 9 (`wide`) or Tcl 8.6.
pub fn parseIndex(s: []const u8, wide: bool) IndexParse {
    const t = value.trimSpace(s);
    var word: usize = 0;
    while (word < s.len and word < 3 and s[word] == "end"[word]) word += 1;
    // Tcl 9.1 takes no abbreviation of end (TclGetIntForIndex, tclUtil.c).
    // Tcl 8.6 takes one only with no offset.
    if (word < 3 and (wide or word != s.len)) word = 0;
    var base: i128 = 0;
    var rest: []const u8 = undefined;
    const from_end = word > 0 and (word == s.len or s[word] == '+' or s[word] == '-');
    if (from_end) {
        rest = s[word..];
    } else {
        // The first sign after the first character starts the offset.
        if (t.len == 0) return .{ .bad = "" };
        var i: usize = 1;
        while (i < t.len and t[i] != '+' and t[i] != '-') i += 1;
        // Tcl allows no space before the sign of an offset ...
        if (i < t.len and std.ascii.isWhitespace(t[i - 1])) return .{ .bad = "" };
        base = indexInt(t[0..i], wide) orelse return .{ .bad = t[0..i] };
        rest = t[i..];
    }
    if (rest.len == 0) return .{ .word = .{ .from_end = from_end, .n = base } };
    // ... or after it.
    if (rest.len > 1 and std.ascii.isWhitespace(rest[1])) return .{ .bad = "" };
    const off = indexInt(rest[1..], wide) orelse return .{ .bad = rest[1..] };
    return .{ .word = .{ .from_end = from_end, .n = if (rest[0] == '+') base +| off else base -| off } };
}

/// An integer of an index. Tcl 9 (`wide`) has integers of each size:
/// one outside 64 bits is exact up to 127 bits, in decimal, hex, octal,
/// or binary, and the bound of its sign beyond.
fn indexInt(t: []const u8, wide: bool) ?i128 {
    if (t.len == 0) return null;
    // In Tcl 9 a plain integer is exact in 128 bits: 0xffffffffffffffff
    // is 18446744073709551615, not -1 as a wide integer of Tcl 8.6.
    if (wide) if (bigIndexInt(t)) |n| return n;
    const n = value.parseInt(t) orelse return null;
    if (wide) return n;
    return if (narrow32(n)) |m| m else null;
}

/// A plain integer of Tcl 9 (an optional sign, an optional prefix 0x,
/// 0o, 0b, or 0d, and digits) in 128 bits, with the bound of its sign
/// beyond. Null for each other form, which `value.parseInt` reads.
fn bigIndexInt(t: []const u8) ?i128 {
    const neg = t[0] == '-';
    var d = if (t[0] == '-' or t[0] == '+') t[1..] else t;
    var radix: u8 = 10;
    if (d.len > 2 and d[0] == '0') {
        switch (d[1]) {
            'x', 'X' => radix = 16,
            'o', 'O' => radix = 8,
            'b', 'B' => radix = 2,
            'd', 'D' => radix = 10,
            else => {},
        }
        if (radix != 10 or d[1] == 'd' or d[1] == 'D') d = d[2..];
    }
    if (d.len == 0) return null;
    // A leading 0 with no prefix is an octal form in some places of Tcl:
    // value.parseInt keeps its rule.
    if (radix == 10 and d.len > 1 and d[0] == '0' and t.len == d.len + @intFromBool(t[0] == '-' or t[0] == '+')) return null;
    for (d) |c| _ = std.fmt.charToDigit(c, radix) catch return null;
    const m = std.fmt.parseUnsigned(u128, d, radix) catch |e| switch (e) {
        error.Overflow => return if (neg) std.math.minInt(i128) else std.math.maxInt(i128),
        error.InvalidCharacter => return null,
    };
    const big: i128 = if (m > std.math.maxInt(i128)) std.math.maxInt(i128) else @intCast(m);
    return if (neg) -big else big;
}

/// The index of `v` in a sequence whose last index is `end`, as
/// `Tcl_GetIntForIndex` of Tcl 9 gives it. An index after the last one
/// gives the largest size (end+1 gives `end` + 1, as `linsert` needs),
/// and an index before the first one gives -1. With `end` -1 (an empty
/// sequence), -1 is the value of "end", so an index before the first
/// one gives the smallest size there, and end+1 gives the largest. The
/// rules come from the tests of indexObj.test and from calls of the
/// function of Tcl 9.1 with many indexes and ends.
pub fn indexOf(v: Value, end: isize) Fault!isize {
    const ix: IndexWord = switch (v) {
        .int => |i| .{ .from_end = false, .n = i },
        .double => return error.BadIndex,
        .str => |s| switch (parseIndex(s, true)) {
            .word => |w| w,
            .bad => return error.BadIndex,
        },
        else => unreachable,
    };
    const max: isize = std.math.maxInt(isize);
    const min: isize = std.math.minInt(isize);
    const before: isize = if (end == -1) min else -1;
    if (!ix.from_end) return if (ix.n < 0) before else @intCast(@min(ix.n, max));
    if (ix.n > 1) return max;
    if (ix.n == 1) return if (end == -1) max else if (end == max) -1 else end + 1;
    if (end == max) return max;
    const r = @as(i128, end) + ix.n;
    if (r < min) return before;
    if (r < 0 and end >= 0) return -1;
    return @intCast(r);
}

test "indexOf follows Tcl 9.1" {
    if (@sizeOf(isize) < 8) return error.SkipZigTest;
    const max: isize = std.math.maxInt(isize);
    const min: isize = std.math.minInt(isize);
    // Rows of calls of the function of Tcl 9.1: index, end, result.
    const rows = [_]struct { []const u8, isize, isize }{
        .{ "0", 0, 0 },                         .{ "-2", 0, -1 },                   .{ "-2", -1, min },
        .{ "2147483648", 0, 2147483648 },       .{ "9223372036854775808", 5, max }, .{ "end-1", 2147483646, 2147483645 },
        .{ "end", -2, -2 },                     .{ "end-1", -1, -2 },               .{ "end+1", -1, max },
        .{ "end+1", -2, -1 },                   .{ "end+1", 0, 1 },                 .{ "end+2", 0, max },
        .{ "end--1", 5, 6 },                    .{ "end-2", 1, -1 },                .{ "end-9223372036854775807", -1, min },
        .{ "end-9223372036854775808", -2, -1 }, .{ "2-3", -1, min },                .{ "2-3", 0, -1 },
        .{ "0x10", 0, 16 },                     .{ " 3", 0, 3 },                    .{ "+3", 0, 3 },
        .{ "end-1", max, max },
    };
    for (rows) |r| try std.testing.expectEqual(r[2], try indexOf(.{ .str = r[0] }, r[1]));
    for ([_][]const u8{ "1e3", " end", "endx", "e", "", "end+ 1", "1 +2" }) |b|
        try std.testing.expectError(error.BadIndex, indexOf(.{ .str = b }, 0));
}

test "scalar rules" {
    try std.testing.expectEqual(@as(i32, -1), try intOf(.{ .str = "4294967295" }));
    try std.testing.expectError(error.TooLarge, intOf(.{ .str = "4294967296" }));
    try std.testing.expectError(error.NotIntegerKind, intOf(.{ .str = "x" }));
    try std.testing.expectError(error.NotInteger, wideOf(.{ .str = "x" }));
    try std.testing.expectError(error.TooLarge, wideOf(.{ .str = "99999999999999999999" }));
    try std.testing.expectEqual(true, try truthOf(.{ .str = "Ye" }));
    try std.testing.expectError(error.NotBoolean, truthOf(.{ .str = "o" }));
    try std.testing.expectError(error.NotBoolean, truthOf(.{ .str = " true" }));
    try std.testing.expectError(error.NotANumber, truthOf(.{ .double = std.math.nan(f64) }));
    try std.testing.expectEqual(@as(f64, 16), try doubleOf(.{ .str = "0x10" }));
    try std.testing.expect(looksOctal("09") and !looksOctal("0x9"));
}
