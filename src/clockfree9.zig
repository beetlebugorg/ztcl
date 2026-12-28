//! The free-form scan of `clock scan` with the grammar of Tcl 9.1.
//!
//! The rules follow tclGetDate.y of Tcl 9.1.0 and its lexer TclDatelex,
//! which differ from the ones of Tcl 8.6 in `clockfree.zig`: a space can
//! be a token of its own, `T` is one only in an ISO date and time, a word
//! such as `today` is no unit after a number, and a second date or time
//! ends the scan at once. The tables of the words are the same.
//!
//! yacc reads one token ahead, and prefers to go on with an item over
//! ending it. So `item` does not go back: a text that has gone into an
//! item must have the rest of it.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const free = @import("clockfree.zig");

/// `zone2` and `zone4` are a zone with an offset right after it, of one or
/// two digits, or of four. `long` is the date of a number of 12 or 14 digits.
const T = enum { num, base6, base8, long, id, meridian, month, day, zone, zone2, zone4, dayzone, dst, sec_unit, day_unit, month_unit, sec_word, day_word, next, ago, epoch, stardate, space, char, end };

/// `digits` is the count of digits of the last number that the lexer read
/// (yyDigitCount), also for a token that is no number.
const Tok = struct { t: T, v: i64 = 0, c: u8 = 0, digits: usize = 0, first: usize = 0, last: usize = 0 };

fn isDigit(s: []const u8, i: usize) bool {
    return i < s.len and std.ascii.isDigit(s[i]);
}

/// The tokens of the text, with `.end` last. The columns are the ones that
/// Tcl names: a space has the last column of the token before it.
fn lex(a: std.mem.Allocator, s: []const u8) ![]Tok {
    var out: std.ArrayList(Tok) = .empty;
    var i: usize = 0;
    // The columns of yacc begin with 1.
    var last: usize = 1;
    var digits: usize = 0;
    skipSpace(s, &i);
    while (true) {
        const first = i;
        // The spaces and the comments before a token belong to its columns.
        const at: ?usize = while (true) {
            if (i < s.len and std.ascii.isWhitespace(s[i])) {
                skipSpace(s, &i);
                if (i < s.len and !std.ascii.isAlphabetic(s[i])) break null;
            }
            if (i >= s.len or s[i] != '(') break i;
            var depth: usize = 0;
            while (i < s.len) {
                if (s[i] == '(') depth += 1 else if (s[i] == ')') depth -= 1;
                i += 1;
                if (depth == 0) break;
            }
            if (depth > 0) break i;
        };
        const start = at orelse {
            try out.append(a, .{ .t = .space, .digits = digits, .first = first, .last = last });
            continue;
        };
        if (i >= s.len) {
            try out.append(a, .{ .t = .end, .digits = digits, .first = first, .last = i });
            return out.items;
        }
        const c = s[i];
        var t: Tok = .{ .t = .char, .c = c };
        if (std.ascii.isDigit(c)) {
            while (isDigit(s, i)) i += 1;
            digits = i - start;
            if (digits == 12 or digits == 14) {
                digits = 8;
                i = start + 8;
                t.t = .long;
            } else t.t = switch (digits) {
                6 => .base6,
                8 => .base8,
                else => .num,
            };
            // A number of more than 64 bits is no number for any rule.
            t.v = std.fmt.parseInt(i64, s[start..i], 10) catch v: {
                t.t = .id;
                break :v 0;
            };
            if (t.t != .id) last = i - 1;
            if (t.t == .num) skipSpace(s, &i);
        } else if (std.ascii.isAlphabetic(c)) {
            while (i < s.len and (std.ascii.isAlphabetic(s[i]) or s[i] == '.')) i += 1;
            var buf: [19]u8 = undefined;
            const n = @min(i - start, buf.len);
            t = word(std.ascii.lowerString(&buf, s[start..][0..n]));
            last = i - 1;
            const zone = t.t == .zone or t.t == .dayzone;
            if (zone and isDigit(s, i)) {
                // The T of an ISO date and time, and no zone.
                t = .{ .t = .char, .c = c };
                i = start + 1;
            } else {
                if (zone and i < s.len and (s[i] == '+' or s[i] == '-') and isDigit(s, i + 1)) {
                    if (!isDigit(s, i + 2) or !isDigit(s, i + 3)) {
                        t.t = .zone2;
                    } else if (isDigit(s, i + 4) and !isDigit(s, i + 5)) t.t = .zone4;
                }
                if (t.t != .zone2 and t.t != .zone4) skipSpace(s, &i);
            }
        } else {
            last = i;
            i += 1;
        }
        t.digits = digits;
        t.first = first;
        t.last = last;
        try out.append(a, t);
    }
}

fn skipSpace(s: []const u8, i: *usize) void {
    while (i.* < s.len and std.ascii.isWhitespace(s[i.*])) i.* += 1;
}

/// The token of a lower-case word.
fn word(w: []const u8) Tok {
    const t = free.lookup(w);
    return switch (t.t) {
        // Tcl 8.6 marks a letter as a zone with 100 hours more.
        .zone => .{ .t = .zone, .v = if (t.v > free.hour(12)) t.v - free.hour(100) else t.v },
        .num => .{ .t = .num, .v = t.v },
        .sec_word, .day_word => |k| .{ .t = if (k == .sec_word) .sec_word else .day_word, .v = t.v },
        inline .id, .meridian, .month, .day, .dayzone, .dst, .sec_unit, .day_unit, .month_unit, .next, .ago, .epoch, .stardate => |k| .{ .t = @field(T, @tagName(k)), .v = t.v },
        .isobase, .char, .end => unreachable,
    };
}

/// What the text has already. A part that comes a second time ends the scan.
const Part = enum { date, time, zone, weekday, ord_month };

const Parser = struct {
    toks: []const Tok,
    i: usize = 0,
    has: std.EnumSet(Part) = .empty,
    twice: std.EnumSet(Part) = .empty,
    /// The text has a stardate, or something relative.
    trek: bool = false,
    has_rel: bool = false,
    ymd: [3]i64,
    hms: [3]i64 = .{ 0, 0, 0 },
    meridian: i64 = 0,
    west: i64 = 0,
    daylight: i64 = 0,
    ordinal: i64 = 0,
    weekday: i64 = 0,
    month_ordinal: i64 = 0,
    ord_month: i64 = 0,
    /// Months, days, and seconds.
    rel: [3]i64 = .{ 0, 0, 0 },

    const Error = error{ Syntax, Abort, Twice };

    fn at(p: *const Parser, k: usize) Tok {
        return p.toks[@min(p.i + k, p.toks.len - 1)];
    }

    /// The value of the next token, which must be of the kind `t`.
    fn take(p: *Parser, t: T) Error!i64 {
        const x = p.at(0);
        if (x.t != t) return error.Syntax;
        p.i += 1;
        return x.v;
    }

    fn ifNext(p: *Parser, t: T) ?i64 {
        return if (p.at(0).t == t) p.take(t) catch unreachable else null;
    }

    fn ifChar(p: *Parser, c: u8) bool {
        const x = p.at(0);
        const yes = x.t == .char and x.c == c;
        if (yes) p.i += 1;
        return yes;
    }

    fn char(p: *Parser, c: u8) Error!void {
        if (!p.ifChar(c)) return error.Syntax;
    }

    /// yyIncrFlags of tclGetDate.y.
    fn got(p: *Parser, parts: []const Part) Error!void {
        for (parts) |x| if (p.has.contains(x)) p.twice.insert(x);
        if (p.twice.count() > 0) return error.Twice;
        for (parts) |x| p.has.insert(x);
    }

    /// INTNUM of the grammar.
    fn number(p: *Parser) Error!i64 {
        return p.ifNext(.base6) orelse p.ifNext(.base8) orelse p.take(.num);
    }

    fn sign(p: *Parser) Error!i64 {
        if (p.ifChar('-')) return -1;
        try p.char('+');
        return 1;
    }

    fn comma(p: *Parser) bool {
        if (!p.ifChar(',')) return false;
        _ = p.ifNext(.space);
        return true;
    }

    /// `COUNT unit`, and `ago` after it: false when no unit stands here.
    fn relative(p: *Parser, count: i64) bool {
        const u = p.at(0);
        const k: usize = switch (u.t) {
            .month_unit => 0,
            .day_unit, .day_word => 1,
            .sec_unit, .sec_word => 2,
            else => return false,
        };
        p.i += 1;
        p.rel[k] +%= count *% u.v;
        if (p.ifNext(.ago) != null) for (&p.rel) |*r| {
            r.* = -%r.*;
        };
        p.has_rel = true;
        return true;
    }

    /// True when a unit such as `days` stands here, and no word such as `today`.
    fn unitHere(p: *const Parser) bool {
        return switch (p.at(0).t) {
            .month_unit, .day_unit, .sec_unit => true,
            else => false,
        };
    }

    fn unitAfter(p: *Parser, count: i64) Error!void {
        if (!p.unitHere()) return error.Syntax;
        _ = p.relative(count);
    }

    fn dayOf(p: *Parser, ordinal: i64) Error!void {
        p.ordinal = ordinal;
        p.weekday = try p.take(.day);
        try p.got(&.{.weekday});
    }

    fn digitsDate(p: *Parser, v: i64) void {
        p.ymd = .{ @divTrunc(v, 10000), @divTrunc(@rem(v, 10000), 100), @rem(v, 100) };
    }

    fn digitsTime(p: *Parser, v: i64) void {
        p.hms = .{ @divTrunc(v, 10000), @divTrunc(@rem(v, 10000), 100), @rem(v, 100) };
    }

    /// The rest of `H:MM` or `H:MM:SS`, from the first colon on.
    fn colons(p: *Parser, h: i64) Error!void {
        try p.char(':');
        p.hms = .{ h, try p.take(.num), 0 };
        if (p.ifChar(':')) p.hms[2] = try p.take(.num);
    }

    /// After an ISO date: with a `T` or a space it must have a time.
    fn isoRest(p: *Parser) Error!void {
        if (!p.ifChar('T') and p.ifNext(.space) == null) return p.got(&.{.date});
        if (p.ifNext(.base6)) |v| p.digitsTime(v) else try p.colons(try p.take(.num));
        try p.got(&.{ .time, .date });
    }

    fn item(p: *Parser) Error!void {
        const t = p.at(0);
        switch (t.t) {
            .num => {
                p.i += 1;
                try p.afterNumber(t.v);
            },
            .base6, .base8 => {
                p.i += 1;
                if (p.unitHere()) return p.unitAfter(t.v);
                p.digitsDate(t.v);
                try p.isoRest();
            },
            .long => {
                p.i += 1;
                if (p.ifNext(.base6)) |v| {
                    p.digitsDate(t.v);
                    p.digitsTime(v);
                } else {
                    const digits = p.at(0).digits;
                    const v = try p.take(.num);
                    if (digits != 4) return error.Abort;
                    p.digitsDate(t.v);
                    p.hms = .{ @divTrunc(v, 100), @rem(v, 100), 0 };
                }
                try p.got(&.{ .time, .date });
            },
            .month => {
                p.i += 1;
                p.ymd[1] = t.v;
                p.ymd[2] = try p.take(.num);
                if (p.comma()) p.ymd[0] = try p.take(.num);
                try p.got(&.{.date});
            },
            .day => {
                try p.dayOfWord();
            },
            .zone, .dayzone => {
                p.i += 1;
                p.west = t.v;
                p.daylight = @intFromBool(t.t == .dayzone or p.ifNext(.dst) != null);
                try p.got(&.{.zone});
            },
            .zone2, .zone4 => {
                p.i += 1;
                const k = try p.sign();
                const v = try p.number();
                p.west = t.v -% k *% (if (t.t == .zone4) @rem(v, 100) +% @divTrunc(v, 100) *% 60 else v *% 60);
                p.daylight = 0;
                try p.got(&.{.zone});
            },
            .next => {
                p.i += 1;
                if (p.at(0).t == .day) return p.dayOf(2);
                if (p.ifNext(.month)) |m| return p.nextMonth(1, m);
                if (p.unitHere()) return p.unitAfter(t.v);
                const plain = p.at(0).t == .num;
                const v = try p.number();
                if (plain) if (p.ifNext(.month)) |m| return p.nextMonth(v, m);
                try p.unitAfter(v);
            },
            .epoch => {
                p.i += 1;
                p.ymd = .{ 1970, 1, 1 };
                try p.got(&.{.date});
            },
            .stardate => {
                p.i += 1;
                const v = try p.number();
                try p.char('.');
                const tenths = try p.take(.num);
                const year = @divTrunc(v, 1000) +% (2323 - 377);
                p.ymd = .{ year, 1, 1 };
                const leap: i64 = @intFromBool(@rem(year, 4) == 0 and (@rem(year, 100) != 0 or @rem(year, 400) == 0));
                p.rel[1] +%= @divTrunc(@rem(v, 1000) * (365 + leap), 1000);
                p.rel[2] +%= tenths *% (144 * 60);
                p.has_rel = true;
                try p.got(&.{ .time, .date });
                p.trek = true;
            },
            .sec_word, .day_word => _ = p.relative(1),
            .char => {
                const k = try p.sign();
                const space = p.ifNext(.space) != null;
                const plain = p.at(0).t == .num;
                const v = try p.number();
                if (plain and p.at(0).t == .day) return p.dayOf(k *% v);
                if (space or !plain or p.unitHere()) return p.unitAfter(k *% v);
                // An offset from UTC. yacc has read the token after it, so the
                // digits are the ones of that token when it is a number.
                const digits = p.at(0).digits;
                if (digits != 4 and digits > 2) return error.Abort;
                p.west = -%(k *% (if (digits == 4) @rem(v, 100) +% @divTrunc(v, 100) *% 60 else v *% 60));
                p.daylight = 0;
                try p.got(&.{.zone});
            },
            else => return error.Syntax,
        }
    }

    fn dayOfWord(p: *Parser) Error!void {
        p.ordinal = 1;
        p.weekday = try p.take(.day);
        _ = p.comma();
        try p.got(&.{.weekday});
    }

    fn nextMonth(p: *Parser, ordinal: i64, month: i64) Error!void {
        p.month_ordinal = ordinal;
        p.ord_month = month;
        try p.got(&.{.ord_month});
    }

    /// An item that begins with the number `v`, which is taken already.
    fn afterNumber(p: *Parser, v: i64) Error!void {
        const n = p.at(0);
        switch (n.t) {
            .meridian => {
                p.i += 1;
                p.hms = .{ v, 0, 0 };
                p.meridian = n.v;
                return p.got(&.{.time});
            },
            .day => return p.dayOf(v),
            .month => {
                p.i += 1;
                p.ymd[1] = n.v;
                p.ymd[2] = v;
                if (p.ifNext(.num)) |y| p.ymd[0] = y;
                return p.got(&.{.date});
            },
            .month_unit, .day_unit, .sec_unit => return p.unitAfter(v),
            .char => switch (n.c) {
                ':' => {
                    try p.colons(v);
                    p.meridian = p.ifNext(.meridian) orelse 0;
                    return p.got(&.{.time});
                },
                '/' => {
                    p.i += 1;
                    p.ymd[1] = v;
                    p.ymd[2] = try p.take(.num);
                    if (p.ifChar('/')) p.ymd[0] = try p.take(.num);
                    return p.got(&.{.date});
                },
                '-' => {
                    p.i += 1;
                    if (p.ifNext(.month)) |m| {
                        try p.char('-');
                        p.ymd = .{ try p.take(.num), m, v };
                        return p.got(&.{.date});
                    }
                    const m = try p.take(.num);
                    try p.char('-');
                    p.ymd = .{ v, m, try p.take(.num) };
                    return p.isoRest();
                },
                else => {},
            },
            else => {},
        }
        // A bare number: the year after a date and a time, or a time.
        if (p.has.contains(.time) and p.has.contains(.date) and !p.trek) {
            p.ymd[0] = v;
            return;
        }
        try p.got(&.{.time});
        p.hms = if (n.digits <= 2) .{ v, 0, 0 } else .{ @divTrunc(v, 100), @rem(v, 100), 0 };
        p.meridian = 0;
    }
};

/// The value of a C int: the low 32 bits.
fn int(v: i64) i64 {
    return @as(i32, @truncate(v));
}

/// TclClockFreeScan: the parts of a free-form text. A date with no year,
/// such as `Jan 5`, takes the year of `base` (year, month, day).
pub fn scan(a: std.mem.Allocator, text: []const u8, base: [3]i64) !free.Outcome {
    // A NUL ends the text for the lexer of Tcl.
    const s = text[0 .. std.mem.findScalar(u8, text, 0) orelse text.len];
    var p: Parser = .{ .toks = try lex(a, s), .ymd = base };
    while (p.at(0).t != .end) p.item() catch |e| {
        const code = "TCL VALUE DATE PARSE";
        switch (e) {
            // YYABORT and YYERROR of Tcl leave no message.
            error.Abort => return .{ .fail = .{ .message = "", .code = code } },
            error.Syntax => return .{ .fail = .{ .message = try std.fmt.allocPrint(a, "syntax error (characters {d}-{d})", .{ p.at(0).first, p.at(0).last }), .code = code } },
            error.Twice => {
                const what = [_][]const u8{ "date", "time of day", "time zone", "weekday", "ordinal month" };
                var it = p.twice.iterator();
                const k = @backingInt(it.next().?);
                return .{ .fail = .{ .message = try std.fmt.allocPrint(a, "more than one {s} in string", .{what[k]}), .code = "TCL VALUE DATE MULTIPLE" } };
            },
        }
    };
    var r: free.Result = .{};
    if (p.has.contains(.date)) r.date = .{ int(p.ymd[0]), int(p.ymd[1]), int(p.ymd[2]) };
    if (p.has.contains(.time)) {
        const h, const m, const sec = .{ int(p.hms[0]), int(p.hms[1]), int(p.hms[2]) };
        // TclToSeconds: am and pm keep the whole days of the hours.
        const hours = if (p.meridian == 0) h else @divTrunc(h, 24) * 24 + @rem(h, 12) + @as(i64, if (p.meridian == 2) 12 else 0);
        r.time = int((hours * 60 + m) * 60 + sec);
        r.hms = .{ h, m, sec, p.meridian };
    }
    if (p.has.contains(.zone)) r.zone = .{ int(-%p.west), p.daylight };
    // The months are a C int in the sum, and the days and seconds are wide.
    if (p.has_rel) r.rel = .{ int(p.rel[0]), p.rel[1], p.rel[2] };
    if (p.has.contains(.weekday)) {
        r.dow = int(p.weekday);
        if (r.date == null) r.weekday = .{ int(p.ordinal), int(p.weekday) };
    }
    if (p.has.contains(.ord_month)) r.ord_month = .{ int(p.month_ordinal), int(p.ord_month) };
    return .{ .ok = r };
}

test "the free-form scan of Tcl 9.1" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const base: [3]i64 = .{ 2000, 1, 1 };
    const r = (try scan(a, "Feb 14, 1992 12:20 PM", base)).ok;
    try std.testing.expectEqual([3]i64{ 1992, 2, 14 }, r.date.?);
    try std.testing.expectEqual(@as(i64, 12 * 3600 + 20 * 60), r.time.?);
    try std.testing.expectEqualStrings("more than one time of day in string", (try scan(a, "10:00 11:00 ?", base)).fail.message);
    try std.testing.expectEqualStrings("syntax error (characters 0-2)", (try scan(a, "day", base)).fail.message);
    // Each text of three pieces ends, with a result or a message.
    const pieces = [_][]const u8{ "", " ", "(", "()", "T", "Z", "GMT+1", "-", "+", "12", "1230", "19750102", "197501021230", "99999999999999999999", ":", ",", "last", "next", "ago", "days", "Jan", "Mon", "stardate", ".", "\x00", "\xff" };
    for (pieces) |x| for (pieces) |y| for (pieces) |z| {
        defer _ = arena.reset(.retain_capacity);
        _ = try scan(a, try std.mem.concat(a, u8, &.{ x, y, z }), base);
    };
}
