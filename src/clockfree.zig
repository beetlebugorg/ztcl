//! The free-form scan of `clock scan`: a text with no `-format`.
//!
//! The rules follow the grammar of tclGetDate.y of Tcl 8.6 and its
//! lexer TclDatelex. The lexer makes tokens: numbers (one of six or more
//! digits is an ISO base, such as 19921023), words from the tables of
//! months, days, zones, units, and other words, and single characters.
//! A parenthesized comment is skipped. The parser reads items, each a
//! time, a zone, a date, an ordinal month, a weekday, relative units,
//! an ISO date and time, a stardate, or a bare number. Where the yacc
//! parser of Tcl shifts over a reduce, this one commits to the longer
//! item too, so a text that Tcl refuses is refused here.
//!
//! The result has the parts that the procedure FreeScan of clock.tcl
//! puts together: the date, the second of the day, the zone, the
//! relative months, days, and seconds, the weekday, and the ordinal
//! month. A part that the text does not have is null.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

pub const Result = struct {
    date: ?[3]i64 = null,
    time: ?i64 = null,
    /// Minutes east of UTC, and 1 for a daylight zone.
    zone: ?[2]i64 = null,
    /// Months, days, and seconds.
    rel: ?[3]i64 = null,
    /// The ordinal and the day of the week, 0 for Sunday.
    weekday: ?[2]i64 = null,
    /// The ordinal and the month.
    ord_month: ?[2]i64 = null,
    /// For `-validate` of Tcl 9.1: the hour, the minutes, the seconds,
    /// and the meridian (0 none, 1 am, 2 pm) of the time, and the day
    /// of the week that the text names, also with a date.
    hms: ?[4]i64 = null,
    dow: ?i64 = null,
};

/// A failure: the message and the error code of Tcl.
pub const Failure = struct { message: []const u8, code: []const u8 };

pub const Outcome = union(enum) { ok: Result, fail: Failure };

const T = enum { num, isobase, id, meridian, month, day, zone, dayzone, dst, sec_unit, day_unit, month_unit, next, ago, epoch, stardate, char, end };

/// A token, with the first and the last column that an error names.
/// `at` is the column of the first character of the token itself.
const Tok = struct { t: T, v: i64 = 0, digits: usize = 0, c: u8 = 0, first: usize = 0, last: usize = 0, at: usize = 0 };

const Word = struct { name: []const u8, t: T, v: i64 };

fn hour(x: i64) i64 {
    return 60 * x;
}

const month_day = [_]Word{
    .{ .name = "january", .t = .month, .v = 1 },   .{ .name = "february", .t = .month, .v = 2 },
    .{ .name = "march", .t = .month, .v = 3 },     .{ .name = "april", .t = .month, .v = 4 },
    .{ .name = "may", .t = .month, .v = 5 },       .{ .name = "june", .t = .month, .v = 6 },
    .{ .name = "july", .t = .month, .v = 7 },      .{ .name = "august", .t = .month, .v = 8 },
    .{ .name = "september", .t = .month, .v = 9 }, .{ .name = "sept", .t = .month, .v = 9 },
    .{ .name = "october", .t = .month, .v = 10 },  .{ .name = "november", .t = .month, .v = 11 },
    .{ .name = "december", .t = .month, .v = 12 }, .{ .name = "sunday", .t = .day, .v = 0 },
    .{ .name = "monday", .t = .day, .v = 1 },      .{ .name = "tuesday", .t = .day, .v = 2 },
    .{ .name = "tues", .t = .day, .v = 2 },        .{ .name = "wednesday", .t = .day, .v = 3 },
    .{ .name = "wednes", .t = .day, .v = 3 },      .{ .name = "thursday", .t = .day, .v = 4 },
    .{ .name = "thur", .t = .day, .v = 4 },        .{ .name = "thurs", .t = .day, .v = 4 },
    .{ .name = "friday", .t = .day, .v = 5 },      .{ .name = "saturday", .t = .day, .v = 6 },
};

const units = [_]Word{
    .{ .name = "year", .t = .month_unit, .v = 12 },    .{ .name = "month", .t = .month_unit, .v = 1 },
    .{ .name = "fortnight", .t = .day_unit, .v = 14 }, .{ .name = "week", .t = .day_unit, .v = 7 },
    .{ .name = "day", .t = .day_unit, .v = 1 },        .{ .name = "hour", .t = .sec_unit, .v = 3600 },
    .{ .name = "minute", .t = .sec_unit, .v = 60 },    .{ .name = "min", .t = .sec_unit, .v = 60 },
    .{ .name = "second", .t = .sec_unit, .v = 1 },     .{ .name = "sec", .t = .sec_unit, .v = 1 },
};

const other = [_]Word{
    .{ .name = "tomorrow", .t = .day_unit, .v = 1 }, .{ .name = "yesterday", .t = .day_unit, .v = -1 },
    .{ .name = "today", .t = .day_unit, .v = 0 },    .{ .name = "now", .t = .sec_unit, .v = 0 },
    .{ .name = "last", .t = .num, .v = -1 },         .{ .name = "this", .t = .sec_unit, .v = 0 },
    .{ .name = "next", .t = .next, .v = 1 },         .{ .name = "ago", .t = .ago, .v = 1 },
    .{ .name = "epoch", .t = .epoch, .v = 0 },       .{ .name = "stardate", .t = .stardate, .v = 0 },
};

/// The zones of the table of Tcl, in minutes west of UTC.
const zones = [_]Word{
    .{ .name = "gmt", .t = .zone, .v = 0 },        .{ .name = "ut", .t = .zone, .v = 0 },
    .{ .name = "utc", .t = .zone, .v = 0 },        .{ .name = "uct", .t = .zone, .v = 0 },
    .{ .name = "wet", .t = .zone, .v = 0 },        .{ .name = "bst", .t = .dayzone, .v = 0 },
    .{ .name = "wat", .t = .zone, .v = 60 },       .{ .name = "at", .t = .zone, .v = 120 },
    .{ .name = "nft", .t = .zone, .v = 180 },      .{ .name = "nst", .t = .zone, .v = 180 },
    .{ .name = "ndt", .t = .dayzone, .v = 180 },   .{ .name = "ast", .t = .zone, .v = 240 },
    .{ .name = "adt", .t = .dayzone, .v = 240 },   .{ .name = "est", .t = .zone, .v = 300 },
    .{ .name = "edt", .t = .dayzone, .v = 300 },   .{ .name = "cst", .t = .zone, .v = 360 },
    .{ .name = "cdt", .t = .dayzone, .v = 360 },   .{ .name = "mst", .t = .zone, .v = 420 },
    .{ .name = "mdt", .t = .dayzone, .v = 420 },   .{ .name = "pst", .t = .zone, .v = 480 },
    .{ .name = "pdt", .t = .dayzone, .v = 480 },   .{ .name = "yst", .t = .zone, .v = 540 },
    .{ .name = "ydt", .t = .dayzone, .v = 540 },   .{ .name = "akst", .t = .zone, .v = 540 },
    .{ .name = "akdt", .t = .dayzone, .v = 540 },  .{ .name = "hst", .t = .zone, .v = 600 },
    .{ .name = "hdt", .t = .dayzone, .v = 600 },   .{ .name = "cat", .t = .zone, .v = 600 },
    .{ .name = "ahst", .t = .zone, .v = 600 },     .{ .name = "nt", .t = .zone, .v = 660 },
    .{ .name = "idlw", .t = .zone, .v = 720 },     .{ .name = "cet", .t = .zone, .v = -60 },
    .{ .name = "cest", .t = .dayzone, .v = -60 },  .{ .name = "met", .t = .zone, .v = -60 },
    .{ .name = "mewt", .t = .zone, .v = -60 },     .{ .name = "mest", .t = .dayzone, .v = -60 },
    .{ .name = "swt", .t = .zone, .v = -60 },      .{ .name = "sst", .t = .dayzone, .v = -60 },
    .{ .name = "fwt", .t = .zone, .v = -60 },      .{ .name = "fst", .t = .dayzone, .v = -60 },
    .{ .name = "eet", .t = .zone, .v = -120 },     .{ .name = "bt", .t = .zone, .v = -180 },
    .{ .name = "it", .t = .zone, .v = -180 },      .{ .name = "zp4", .t = .zone, .v = -240 },
    .{ .name = "zp5", .t = .zone, .v = -300 },     .{ .name = "ist", .t = .zone, .v = -300 },
    .{ .name = "zp6", .t = .zone, .v = -360 },     .{ .name = "wast", .t = .zone, .v = -420 },
    .{ .name = "wadt", .t = .dayzone, .v = -420 }, .{ .name = "jt", .t = .zone, .v = -420 },
    .{ .name = "cct", .t = .zone, .v = -480 },     .{ .name = "jst", .t = .zone, .v = -540 },
    .{ .name = "jdt", .t = .dayzone, .v = -540 },  .{ .name = "kst", .t = .zone, .v = -540 },
    .{ .name = "kdt", .t = .dayzone, .v = -540 },  .{ .name = "cast", .t = .zone, .v = -540 },
    .{ .name = "cadt", .t = .dayzone, .v = -540 }, .{ .name = "east", .t = .zone, .v = -600 },
    .{ .name = "eadt", .t = .dayzone, .v = -600 }, .{ .name = "gst", .t = .zone, .v = -600 },
    .{ .name = "nzt", .t = .zone, .v = -720 },     .{ .name = "nzst", .t = .zone, .v = -720 },
    .{ .name = "nzdt", .t = .dayzone, .v = -720 }, .{ .name = "idle", .t = .zone, .v = -720 },
    .{ .name = "dst", .t = .dst, .v = 0 },
};

/// The military zone of a letter, with HOUR(100) added as Tcl marks it.
pub fn military(c: u8) ?i64 {
    const h: i64 = switch (c) {
        'a'...'i' => -@as(i64, c - 'a' + 1),
        'k'...'m' => -@as(i64, c - 'k' + 10),
        'n'...'y' => @as(i64, c - 'n' + 1),
        'z' => 0,
        else => return null,
    };
    return hour(h) + hour(100);
}

/// The names that have another offset in clock.tcl than in the table of
/// the free scan, in minutes west of UTC.
const named = [_]struct { name: []const u8, west: i64 }{
    .{ .name = "nft", .west = 210 },   .{ .name = "nst", .west = 210 },
    .{ .name = "ndt", .west = 150 },   .{ .name = "eest", .west = -180 },
    .{ .name = "it", .west = -210 },   .{ .name = "ist", .west = -330 },
    .{ .name = "jt", .west = -450 },   .{ .name = "cast", .west = -570 },
    .{ .name = "cadt", .west = -630 }, .{ .name = "eadt", .west = -630 },
};

/// The offset of a zone name of the table of the free scan, in minutes
/// west of UTC, or null. Tcl 9.1 accepts these names for `-timezone`
/// (io-42), which the zone folder does not have.
pub fn legacyZone(name: []const u8) ?i64 {
    var buf: [24]u8 = undefined;
    if (name.len == 0 or name.len > buf.len) return null;
    for (name, 0..) |c, k| buf[k] = std.ascii.toLower(c);
    const w = buf[0..name.len];
    // clock.tcl has the half hours that tclGetDate.y cuts, and EEST.
    for (named) |e| if (std.mem.eql(u8, e.name, w)) return e.west;
    if (find(&zones, w)) |t| {
        // A summer name carries the summer hour, which the table keeps
        // apart from its zone (io-42).
        if (t.t == .zone) return t.v;
        if (t.t == .dayzone) return t.v - 60;
        return null;
    }
    if (name.len == 1 and std.ascii.isAlphabetic(name[0])) {
        if (military(std.ascii.toLower(name[0]))) |m| return m - 6000;
    }
    return null;
}

fn find(table: []const Word, w: []const u8) ?Tok {
    for (table) |e| if (std.mem.eql(u8, e.name, w)) return .{ .t = e.t, .v = e.v };
    return null;
}

/// LookupWord of tclGetDate.y. `buf` is the lower-case word.
fn lookup(word: []const u8) Tok {
    var buf: [20]u8 = undefined;
    var w = buf[0..word.len];
    @memcpy(w, word);
    if (std.mem.eql(u8, w, "am") or std.mem.eql(u8, w, "a.m.")) return .{ .t = .meridian, .v = 1 };
    if (std.mem.eql(u8, w, "pm") or std.mem.eql(u8, w, "p.m.")) return .{ .t = .meridian, .v = 2 };
    var abbrev = false;
    if (w.len == 3) {
        abbrev = true;
    } else if (w.len == 4 and w[3] == '.') {
        abbrev = true;
        w = w[0..3];
    }
    for (month_day) |e| {
        if (abbrev) {
            if (std.mem.startsWith(u8, e.name, w)) return .{ .t = e.t, .v = e.v };
        } else if (std.mem.eql(u8, e.name, w)) return .{ .t = e.t, .v = e.v };
    }
    if (find(&zones, w)) |t| return t;
    if (find(&units, w)) |t| return t;
    // As LookupWord, the word stays without its `s` for the tables
    // after this one: `this` is no word of the table of other words.
    if (w.len > 1 and w[w.len - 1] == 's') {
        w = w[0 .. w.len - 1];
        if (find(&units, w)) |t| return t;
    }
    if (find(&other, w)) |t| return t;
    if (w.len == 1 and std.ascii.isAlphabetic(w[0])) if (military(w[0])) |v| return .{ .t = .zone, .v = v };
    // The word with no periods, as a zone.
    var nb: [20]u8 = undefined;
    var n: usize = 0;
    for (w) |c| if (c != '.') {
        nb[n] = c;
        n += 1;
    };
    if (n != w.len) if (find(&zones, nb[0..n])) |t| return t;
    return .{ .t = .id };
}

/// TclDatelex: the tokens of the text, with `.end` last.
fn lex(a: std.mem.Allocator, s: []const u8, tcl9: bool) ![]Tok {
    var out: std.ArrayList(Tok) = .empty;
    var i: usize = 0;
    // The first column of a token is where the lexer starts to look for
    // it, before the blanks and the comments, as in TclDatelex.
    var start: usize = 0;
    // yyDigitCount of Tcl: the digits of the last number, also for the
    // word `last`, a number of the table.
    var digits: usize = 0;
    while (true) {
        while (i < s.len and std.ascii.isWhitespace(s[i])) i += 1;
        if (i >= s.len) break;
        const c = s[i];
        if (std.ascii.isDigit(c)) {
            const from = i;
            var e = i;
            while (e < s.len and std.ascii.isDigit(s[e])) e += 1;
            // Tcl 9.1 reads 12 or 14 digits as YYYYMMDD and then the time
            // (tISOBASL of tclGetDate.y).
            if (tcl9 and (e - from == 12 or e - from == 14)) {
                var d: i64 = 0;
                while (i < from + 8) : (i += 1) d = d * 10 + (s[i] - '0');
                try out.append(a, .{ .t = .isobase, .v = d, .digits = 8, .first = start, .last = i - 1, .at = from });
                start = i;
            }
            const at = i;
            var v: i64 = 0;
            var n: usize = 0;
            var over = false;
            while (i < s.len and std.ascii.isDigit(s[i])) : (i += 1) {
                const m = @mulWithOverflow(v, 10);
                const k = @addWithOverflow(m[0], @as(i64, s[i] - '0'));
                if (m[1] != 0 or k[1] != 0) over = true;
                v = k[0];
                n += 1;
            }
            digits = n;
            // A number that overflows 64 bits is the token tID of
            // tclGetDate.y, which no rule takes.
            if (over) {
                try out.append(a, .{ .t = .id, .first = start, .last = i - 1, .at = at });
                start = i;
                continue;
            }
            try out.append(a, .{ .t = if (n == 6 or n == 8) .isobase else .num, .v = v, .digits = n, .first = start, .last = i - 1, .at = at });
            start = i;
            continue;
        }
        if (c < 0x80 and std.ascii.isAlphabetic(c)) {
            var buf: [19]u8 = undefined;
            var n: usize = 0;
            while (i < s.len and (std.ascii.isAlphabetic(s[i]) or s[i] == '.')) : (i += 1) {
                if (n < buf.len) {
                    buf[n] = std.ascii.toLower(s[i]);
                    n += 1;
                }
            }
            var t = lookup(buf[0..n]);
            t.at = i - n;
            t.first = start;
            t.last = i - 1;
            t.digits = digits;
            try out.append(a, t);
            start = i;
            continue;
        }
        if (c != '(') {
            try out.append(a, .{ .t = .char, .c = c, .first = start, .last = i, .at = i });
            i += 1;
            start = i;
            continue;
        }
        // A comment in parentheses, nested.
        var depth: usize = 0;
        while (true) {
            if (i >= s.len) {
                try out.append(a, .{ .t = .end, .first = start, .last = i });
                return out.items;
            }
            const d = s[i];
            i += 1;
            if (d == '(') depth += 1 else if (d == ')') depth -= 1;
            if (depth == 0) break;
        }
    }
    try out.append(a, .{ .t = .end, .first = start, .last = s.len });
    return out.items;
}

const Parser = struct {
    toks: []const Tok,
    /// The rules of Tcl 9.1: a zone with an offset, such as `GMT+1000`.
    tcl9: bool = false,
    i: usize = 0,
    have_time: u32 = 0,
    have_zone: u32 = 0,
    have_date: u32 = 0,
    have_ord_month: u32 = 0,
    have_day: u32 = 0,
    have_rel: u32 = 0,
    year: i64 = 0,
    month: i64 = 0,
    day: i64 = 0,
    hour: i64 = 0,
    minutes: i64 = 0,
    seconds: i64 = 0,
    meridian: i64 = 0,
    timezone: i64 = 0,
    dst_mode: i64 = 2,
    month_ordinal: i64 = 0,
    day_ordinal: i64 = 0,
    day_number: i64 = 0,
    rel: [3]i64 = .{ 0, 0, 0 },
    /// The token of a syntax error.
    bad: usize = 0,

    fn at(p: *const Parser, k: usize) Tok {
        const j = p.i + k;
        return if (j < p.toks.len) p.toks[j] else .{ .t = .end };
    }

    fn isChar(t: Tok, c: u8) bool {
        return t.t == .char and t.c == c;
    }

    fn isUnit(t: Tok) bool {
        return t.t == .sec_unit or t.t == .day_unit or t.t == .month_unit;
    }

    fn relIndex(t: Tok) usize {
        return switch (t.t) {
            .month_unit => 0,
            .day_unit => 1,
            else => 2,
        };
    }

    /// `relunits` and an optional `ago`: COUNT is the factor of the unit
    /// at token `k`.
    fn relUnits(p: *Parser, count: i64, k: usize) void {
        const u = p.at(k);
        p.rel[relIndex(u)] +%= count *% u.v;
        p.i += k + 1;
        if (p.at(0).t == .ago) {
            for (&p.rel) |*r| r.* = -%r.*;
            p.i += 1;
        }
        p.have_rel += 1;
    }

    fn time(p: *Parser, h: i64, m: i64, s: i64, used: usize) void {
        p.hour = h;
        p.minutes = m;
        p.seconds = s;
        p.i += used;
        p.meridian = 0;
        if (p.at(0).t == .meridian) {
            p.meridian = p.at(0).v;
            p.i += 1;
        }
        p.have_time += 1;
    }

    fn dateOf(p: *Parser, y: i64, m: i64, d: i64) void {
        p.year = y;
        p.month = m;
        p.day = d;
    }

    fn isoBase(p: *Parser, v: i64) void {
        p.dateOf(@divTrunc(v, 10000), @divTrunc(@rem(v, 10000), 100), @rem(v, 100));
    }

    const Error = error{ Syntax, Abort };

    /// A syntax error at token `k` when `ok` is false.
    fn need(p: *Parser, k: usize, ok: bool) Error!void {
        if (ok) return;
        p.bad = p.i + k;
        return error.Syntax;
    }

    fn item(p: *Parser) Error!void {
        const t = p.at(0);
        switch (t.t) {
            .num => {
                const n1 = p.at(1);
                if (n1.t == .meridian) {
                    p.hour = t.v;
                    p.minutes = 0;
                    p.seconds = 0;
                    p.meridian = n1.v;
                    p.i += 2;
                    p.have_time += 1;
                } else if (isChar(n1, ':')) {
                    try p.need(2, p.at(2).t == .num);
                    if (isChar(p.at(3), ':')) {
                        try p.need(4, p.at(4).t == .num);
                        p.time(t.v, p.at(2).v, p.at(4).v, 5);
                    } else p.time(t.v, p.at(2).v, 0, 3);
                } else if (isChar(n1, '/')) {
                    try p.need(2, p.at(2).t == .num);
                    if (isChar(p.at(3), '/')) {
                        try p.need(4, p.at(4).t == .num);
                        p.dateOf(p.at(4).v, t.v, p.at(2).v);
                        p.i += 5;
                    } else {
                        p.month = t.v;
                        p.day = p.at(2).v;
                        p.i += 3;
                    }
                    p.have_date += 1;
                } else if (isChar(n1, '-')) {
                    const n2 = p.at(2);
                    if (n2.t == .month) {
                        try p.need(3, isChar(p.at(3), '-'));
                        try p.need(4, p.at(4).t == .num);
                        p.dateOf(p.at(4).v, n2.v, t.v);
                        p.i += 5;
                        p.have_date += 1;
                    } else if (n2.t == .num) {
                        try p.need(3, isChar(p.at(3), '-'));
                        try p.need(4, p.at(4).t == .num);
                        // A T right after the date and right before a number
                        // is the separator `T` of isosep, not a zone: the
                        // lexer of tclGetDate.y returns it as a character.
                        const sep = p.at(5);
                        if (sep.t == .zone and sep.at == p.at(4).last + 1 and p.at(6).t == .num and p.at(6).at == sep.last + 1) {
                            // An ISO date and time with a T between them.
                            try p.need(7, isChar(p.at(7), ':'));
                            try p.need(8, p.at(8).t == .num);
                            if (sep.v != hour(7) + hour(100)) return error.Abort;
                            var used: usize = 9;
                            p.seconds = 0;
                            if (isChar(p.at(9), ':')) {
                                try p.need(10, p.at(10).t == .num);
                                p.seconds = p.at(10).v;
                                used = 11;
                            }
                            p.dateOf(t.v, n2.v, p.at(4).v);
                            p.hour = p.at(6).v;
                            p.minutes = p.at(8).v;
                            p.i += used;
                            p.have_time += 1;
                            p.have_date += 1;
                        } else {
                            p.dateOf(t.v, n2.v, p.at(4).v);
                            p.i += 5;
                            p.have_date += 1;
                        }
                    } else try p.need(2, false);
                } else if (n1.t == .day) {
                    p.day_ordinal = t.v;
                    p.day_number = n1.v;
                    p.i += 2;
                    p.have_day += 1;
                } else if (n1.t == .month) {
                    p.month = n1.v;
                    p.day = t.v;
                    if (p.at(2).t == .num) {
                        p.year = p.at(2).v;
                        p.i += 3;
                    } else p.i += 2;
                    p.have_date += 1;
                } else if (isUnit(n1)) {
                    p.relUnits(t.v, 1);
                } else {
                    // A bare number: the year after a date and a time, or
                    // a time of day.
                    if (p.have_time > 0 and p.have_date > 0 and p.have_rel == 0) {
                        p.year = t.v;
                    } else {
                        p.have_time += 1;
                        // The count of digits is the one of the last number
                        // that the lexer read: the lookahead of yacc,
                        // when it is a number.
                        const digits = if (n1.t == .num or n1.t == .isobase) n1.digits else t.digits;
                        if (digits <= 2) {
                            p.hour = t.v;
                            p.minutes = 0;
                        } else {
                            p.hour = @divTrunc(t.v, 100);
                            p.minutes = @rem(t.v, 100);
                        }
                        p.seconds = 0;
                        p.meridian = 0;
                    }
                    p.i += 1;
                }
            },
            .isobase => {
                const n1 = p.at(1);
                if (isUnit(n1)) {
                    p.relUnits(t.v, 1);
                } else if (n1.t == .zone) {
                    const n2 = p.at(2);
                    if (n2.t == .isobase) {
                        p.isoBase(t.v);
                        p.hour = @divTrunc(n2.v, 10000);
                        p.minutes = @divTrunc(@rem(n2.v, 10000), 100);
                        p.seconds = @rem(n2.v, 100);
                        p.i += 3;
                    } else {
                        try p.need(2, n2.t == .num);
                        try p.need(3, isChar(p.at(3), ':'));
                        try p.need(4, p.at(4).t == .num);
                        try p.need(5, isChar(p.at(5), ':'));
                        try p.need(6, p.at(6).t == .num);
                        p.isoBase(t.v);
                        p.hour = n2.v;
                        p.minutes = p.at(4).v;
                        p.seconds = p.at(6).v;
                        p.i += 7;
                    }
                    if (n1.v != hour(7) + hour(100)) return error.Abort;
                    p.have_time += 1;
                    p.have_date += 1;
                } else if (p.tcl9 and t.digits == 8 and n1.t == .num and n1.digits == 4 and n1.at == t.last + 1) {
                    // YYYYMMDDhhmm of Tcl 9.1.
                    p.isoBase(t.v);
                    p.hour = @divTrunc(n1.v, 100);
                    p.minutes = @rem(n1.v, 100);
                    p.seconds = 0;
                    p.i += 2;
                    p.have_time += 1;
                    p.have_date += 1;
                } else if (n1.t == .isobase) {
                    p.isoBase(t.v);
                    p.hour = @divTrunc(n1.v, 10000);
                    p.minutes = @divTrunc(@rem(n1.v, 10000), 100);
                    p.seconds = @rem(n1.v, 100);
                    p.i += 2;
                    p.have_time += 1;
                    p.have_date += 1;
                } else {
                    p.isoBase(t.v);
                    p.i += 1;
                    p.have_date += 1;
                }
            },
            .month => {
                try p.need(1, p.at(1).t == .num);
                p.month = t.v;
                p.day = p.at(1).v;
                if (isChar(p.at(2), ',')) {
                    try p.need(3, p.at(3).t == .num);
                    p.year = p.at(3).v;
                    p.i += 4;
                } else p.i += 2;
                p.have_date += 1;
            },
            .day => {
                p.day_ordinal = 1;
                p.day_number = t.v;
                p.i += if (isChar(p.at(1), ',')) 2 else 1;
                p.have_day += 1;
            },
            .zone => {
                // Tcl 9.1: a zone with an offset right after it, such as
                // GMT+1000 or GMT-1 (tZONEwO4 and tZONEwO2 of tclGetDate.y).
                const c1 = p.at(1);
                const n1 = p.at(2);
                if (p.tcl9 and c1.t == .char and (c1.c == '+' or c1.c == '-') and c1.at == t.last + 1 and n1.t == .num and n1.at == c1.at + 1 and (n1.digits <= 2 or n1.digits == 4)) {
                    const sign: i64 = if (c1.c == '-') -1 else 1;
                    const mins = if (n1.digits == 4) @rem(n1.v, 100) +% @divTrunc(n1.v, 100) *% 60 else n1.v *% 60;
                    p.timezone = t.v -% sign *% mins;
                    p.dst_mode = 1;
                    p.i += 3;
                    p.have_zone += 1;
                    return;
                }
                p.timezone = t.v;
                if (p.timezone > hour(12)) p.timezone -%= hour(100);
                if (p.at(1).t == .dst) {
                    p.dst_mode = 0;
                    p.i += 2;
                } else {
                    p.dst_mode = 1;
                    p.i += 1;
                }
                p.have_zone += 1;
            },
            .dayzone => {
                p.timezone = t.v;
                p.dst_mode = 0;
                p.i += 1;
                p.have_zone += 1;
            },
            .char => {
                try p.need(0, t.c == '-' or t.c == '+');
                const sign: i64 = if (t.c == '-') -1 else 1;
                const n1 = p.at(1);
                try p.need(1, n1.t == .num or n1.t == .isobase);
                const n2 = p.at(2);
                if (n1.t == .isobase) {
                    // INTNUM of tclGetDate.y: six or eight digits count.
                    try p.need(2, isUnit(n2));
                    p.relUnits(sign *% n1.v, 2);
                } else if (n2.t == .day) {
                    p.day_ordinal = sign *% n1.v;
                    p.day_number = n2.v;
                    p.i += 3;
                    p.have_day += 1;
                } else if (isUnit(n2)) {
                    p.relUnits(sign *% n1.v, 2);
                } else {
                    // Zone offset. Follows rule nmzone of tclGetDate.y: up to two
                    // digits are hours, more digits are HHMM.
                    p.timezone = -%(sign *% (if (n1.digits <= 2) n1.v *% 60 else @rem(n1.v, 100) +% @divTrunc(n1.v, 100) *% 60));
                    p.dst_mode = 1;
                    p.i += 2;
                    p.have_zone += 1;
                }
            },
            .next => {
                const n1 = p.at(1);
                if (n1.t == .day) {
                    p.day_ordinal = 2;
                    p.day_number = n1.v;
                    p.i += 2;
                    p.have_day += 1;
                } else if (n1.t == .month) {
                    p.month_ordinal = 1;
                    p.month = n1.v;
                    p.i += 2;
                    p.have_ord_month += 1;
                } else if (isUnit(n1)) {
                    p.relUnits(1, 1);
                } else if (n1.t == .num or n1.t == .isobase) {
                    const n2 = p.at(2);
                    if (isUnit(n2)) {
                        p.relUnits(n1.v, 2);
                    } else if (n2.t == .month) {
                        p.month_ordinal = n1.v;
                        p.month = n2.v;
                        p.i += 3;
                        p.have_ord_month += 1;
                    } else try p.need(2, false);
                } else try p.need(1, false);
            },
            .epoch => {
                p.dateOf(1970, 1, 1);
                p.i += 1;
                p.have_date += 1;
            },
            .stardate => {
                try p.need(1, p.at(1).t == .num);
                try p.need(2, isChar(p.at(2), '.'));
                try p.need(3, p.at(3).t == .num);
                const v = p.at(1).v;
                p.year = @divTrunc(v, 1000) +% (2323 - 377);
                p.day = 1;
                p.month = 1;
                const leap: i64 = if (@rem(p.year, 4) == 0 and (@rem(p.year, 100) != 0 or @rem(p.year, 400) == 0)) 1 else 0;
                p.rel[1] +%= @divTrunc(@rem(v, 1000) * (365 + leap), 1000);
                p.rel[2] +%= p.at(3).v *% 144 *% 60;
                p.i += 4;
                p.have_time += 1;
                p.have_date += 1;
                p.have_rel += 1;
            },
            .sec_unit, .day_unit, .month_unit => p.relUnits(1, 0),
            else => try p.need(0, false),
        }
    }
};

/// The value of a C int: the low 32 bits.
fn int(v: i64) i64 {
    return @as(i32, @truncate(v));
}

fn multiple(what: []const u8) Outcome {
    return .{ .fail = .{ .message = what, .code = "TCL VALUE DATE MULTIPLE" } };
}

/// TclClockOldscanObjCmd: the parts of a free-form text. A date with
/// no year, such as `Jan 5`, takes the year of `base` (year, month,
/// day).
pub fn scan(a: std.mem.Allocator, text: []const u8, base: [3]i64, tcl9: bool) !Outcome {
    const toks = try lex(a, text, tcl9);
    var p: Parser = .{ .toks = toks, .tcl9 = tcl9, .year = base[0], .month = base[1], .day = base[2] };
    while (p.at(0).t != .end) {
        p.item() catch |e| {
            // YYABORT of Tcl leaves no message.
            if (e == error.Abort) return .{ .fail = .{ .message = "", .code = "TCL VALUE DATE PARSE" } };
            const b = toks[@min(p.bad, toks.len - 1)];
            return .{ .fail = .{ .message = try std.fmt.allocPrint(a, "syntax error (characters {d}-{d})", .{ b.first, b.last }), .code = "TCL VALUE DATE PARSE" } };
        };
    }
    if (p.have_date > 1) return multiple("more than one date in string");
    if (p.have_time > 1) return multiple("more than one time of day in string");
    if (p.have_zone > 1) return multiple("more than one time zone in string");
    if (p.have_day > 1) return multiple("more than one weekday in string");
    if (p.have_ord_month > 1) return multiple("more than one ordinal month in string");
    // Each part is a C int in Tcl: Tcl_NewIntObj((int) ...).
    var r: Result = .{};
    if (p.have_date > 0) r.date = .{ int(p.year), int(p.month), int(p.day) };
    if (p.have_time > 0) r.time = int(switch (p.meridian) {
        1 => (@rem(p.hour, 12) *% 60 +% p.minutes) *% 60 +% p.seconds,
        2 => ((@rem(p.hour, 12) +% 12) *% 60 +% p.minutes) *% 60 +% p.seconds,
        else => (p.hour *% 60 +% p.minutes) *% 60 +% p.seconds,
    });
    if (p.have_zone > 0) r.zone = .{ int(-%p.timezone), 1 - p.dst_mode };
    // Tcl 9.1 keeps the relative parts as wide integers (tclDate.h).
    if (p.have_rel > 0) r.rel = if (tcl9) p.rel else .{ int(p.rel[0]), int(p.rel[1]), int(p.rel[2]) };
    if (p.have_day > 0 and p.have_date == 0) r.weekday = .{ int(p.day_ordinal), int(p.day_number) };
    if (p.have_ord_month > 0) r.ord_month = .{ int(p.month_ordinal), int(p.month) };
    if (p.have_time > 0) r.hms = .{ int(p.hour), int(p.minutes), int(p.seconds), p.meridian };
    if (p.have_day > 0) r.dow = int(p.day_number);
    return .{ .ok = r };
}

test "the free-form scan of Tcl" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = (try scan(a, "Feb 14, 1992 12:20 PM", .{ 2000, 1, 1 }, false)).ok;
    try std.testing.expectEqual([3]i64{ 1992, 2, 14 }, r.date.?);
    try std.testing.expectEqual(@as(i64, 12 * 3600 + 20 * 60), r.time.?);
    try std.testing.expect((try scan(a, "10:00 11:00", .{ 2000, 1, 1 }, false)) == .fail);
    const z = (try scan(a, "23:59:59 -0100", .{ 2000, 1, 1 }, false)).ok;
    try std.testing.expectEqual([2]i64{ -60, 0 }, z.zone.?);
    const z4 = (try scan(a, "23:59:59 +0030", .{ 2000, 1, 1 }, false)).ok;
    try std.testing.expectEqual([2]i64{ 30, 0 }, z4.zone.?);
    const z2 = (try scan(a, "23:59:59 +03", .{ 2000, 1, 1 }, false)).ok;
    try std.testing.expectEqual([2]i64{ 180, 0 }, z2.zone.?);
}
