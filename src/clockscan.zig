//! `clock scan -format`: the fields that a format reads from a text.
//!
//! `Scan.apply` walks the format and the text together. Each token reads its
//! field into `Fields`, with the place of the token, as the later of two tokens
//! for one part of a date wins. Tcl 9.1 reads a run of numbers from the end:
//! `lookAhead` gives each field what the ones after it leave. Tcl 8.6 makes a
//! pattern of the format, and the rules for blanks and offsets follow it.
//! `clock.zig` makes the date of the fields.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const interp = @import("interp/interp.zig");
const value = @import("value.zig");
const Value = value.Value;
const Interp = interp.Interp;
const Error = interp.Error;
const clock = @import("clock.zig");
const Date = clock.Date;
const toJd = clock.toJd;
const ydayToJd = clock.ydayToJd;
const field_max = clock.field_max;
const parseOffset = clock.parseOffset;
const msg = clock.msg;
const numeral = clock.numeral;
const starSeconds = clock.starSeconds;
const dateTooLarge = clock.dateTooLarge;

pub const Fields = struct {
    year: ?i64 = null,
    century: ?i64 = null,
    yy: ?i64 = null,
    month: ?i64 = null,
    day: ?i64 = null,
    yday: ?i64 = null,
    jd: ?i64 = null,
    /// The time of day of `%EJ` or `%Ej` of Tcl 9.1, from the fraction.
    jd_tod: ?i64 = null,
    /// `%Es` of Tcl 9.1: the seconds of the local time of the zone.
    local_secs: ?i64 = null,
    iso_year: ?i64 = null,
    iso_yy: ?i64 = null,
    iso_week: ?i64 = null,
    dow: ?i64 = null,
    hour: ?i64 = null,
    hour12: ?i64 = null,
    pm: ?bool = null,
    minute: ?i64 = null,
    second: ?i64 = null,
    secs: ?i64 = null,
    bce: bool = false,
    offset: ?i64 = null,
    /// The zone of a name in the text, such as PST.
    zone: ?*const clock.Zone = null,
    /// The same name for Tcl 8.6, which looks it up after the whole text.
    zone_name: []const u8 = "",
    era: bool = false,
    // The position in the format of each date and time field, by `Fd`,
    // for the choice of a group of fields as Tcl makes it.
    pos: [@typeInfo(Fd).@"enum".field_names.len]usize = @splat(0),
    // The positions of the groups in the format; the rightmost wins.
    pos_jd: usize = 0,
    pos_md: usize = 0,
    pos_yd: usize = 0,
    pos_wk: usize = 0,
};

/// The fields of a scan that the groups of Tcl name.
pub const Fd = enum { era, century, yy, month, day, yday, jd, iso_century, iso_yy, iso_week, dow, hour, hour12, minute, second, ampm };

/// Marks the fields that one format group set with the position `seq`.
/// A field that an inner group, such as `%D`, set keeps its own position.
fn markFields(f: *Fields, prev: *const Fields, seq: usize) void {
    const pairs = .{
        .{ "year", .century },         .{ "year", .yy },         .{ "century", .century }, .{ "yy", .yy },
        .{ "month", .month },          .{ "day", .day },         .{ "yday", .yday },       .{ "jd", .jd },
        .{ "iso_year", .iso_century }, .{ "iso_year", .iso_yy }, .{ "iso_yy", .iso_yy },   .{ "iso_week", .iso_week },
        .{ "dow", .dow },              .{ "hour", .hour },       .{ "hour12", .hour12 },   .{ "minute", .minute },
        .{ "second", .second },        .{ "pm", .ampm },
    };
    inline for (pairs) |pr| {
        const now = @field(f, pr[0]);
        const was = @field(prev, pr[0]);
        if (now != null and (was == null or now.? != was.?)) {
            const k = @backingInt(@as(Fd, pr[1]));
            if (f.pos[k] < seq) f.pos[k] = seq;
        }
    }
    if (f.era and !prev.era and f.pos[@backingInt(Fd.era)] < seq) f.pos[@backingInt(Fd.era)] = seq;
}

/// The group of fields that a scan with a format uses, as
/// MakeParseCodeFromFields of clock.tcl chooses it: the lowest priority
/// whose fields are all there, and of two of one priority the one with
/// its fields later in the format. Gives the index into `groups`.
fn chooseGroup(f: *const Fields, groups: []const Group) usize {
    var best: ?usize = null;
    var best_pos: [6]usize = @splat(0);
    var best_len: usize = 0;
    for (groups, 0..) |g, gi| {
        if (best) |b| if (g.prio > groups[b].prio) break;
        var ps: [6]usize = @splat(0);
        var ok = true;
        for (g.fields, 0..) |fd, k| {
            const v = f.pos[@backingInt(fd)];
            if (v == 0) {
                ok = false;
                break;
            }
            ps[k] = v;
        }
        if (!ok) continue;
        std.mem.sort(usize, ps[0..g.fields.len], {}, std.sort.desc(usize));
        if (best) |b| if (g.prio == groups[b].prio) {
            var k: usize = 0;
            while (k < @min(g.fields.len, best_len)) : (k += 1) {
                if (ps[k] > best_pos[k]) break;
                if (ps[k] < best_pos[k]) {
                    ok = false;
                    break;
                }
            }
        };
        if (!ok) continue;
        best = gi;
        best_pos = ps;
        best_len = g.fields.len;
    }
    return best orelse groups.len - 1;
}

const Group = struct { fields: []const Fd, prio: u8 };

/// DateParseActions of clock.tcl, with no `seconds` group: `%s` comes
/// first in subScan.
const date_groups = [_]Group{
    .{ .fields = &.{.jd}, .prio = 1 },
    .{ .fields = &.{ .era, .century, .yy, .month, .day }, .prio = 2 },
    .{ .fields = &.{ .era, .century, .yy, .yday }, .prio = 2 },
    .{ .fields = &.{ .century, .yy, .month, .day }, .prio = 3 },
    .{ .fields = &.{ .century, .yy, .yday }, .prio = 3 },
    .{ .fields = &.{ .iso_century, .iso_yy, .iso_week, .dow }, .prio = 3 },
    .{ .fields = &.{ .yy, .month, .day }, .prio = 4 },
    .{ .fields = &.{ .yy, .yday }, .prio = 4 },
    .{ .fields = &.{ .iso_yy, .iso_week, .dow }, .prio = 4 },
    .{ .fields = &.{ .month, .day }, .prio = 5 },
    .{ .fields = &.{.yday}, .prio = 5 },
    .{ .fields = &.{ .iso_week, .dow }, .prio = 5 },
    .{ .fields = &.{.day}, .prio = 6 },
    .{ .fields = &.{.dow}, .prio = 7 },
    .{ .fields = &.{}, .prio = 8 },
};

/// TimeParseActions of clock.tcl.
const time_groups = [_]Group{
    .{ .fields = &.{ .hour12, .minute, .second, .ampm }, .prio = 2 },
    .{ .fields = &.{ .hour, .minute, .second }, .prio = 2 },
    .{ .fields = &.{ .hour12, .minute, .ampm }, .prio = 3 },
    .{ .fields = &.{ .hour, .minute }, .prio = 3 },
    .{ .fields = &.{ .hour12, .ampm }, .prio = 4 },
    .{ .fields = &.{.hour}, .prio = 4 },
    .{ .fields = &.{}, .prio = 5 },
};

/// The Julian day of an ISO year, week, and day of the week (0 or 7 is
/// Sunday).
fn isoJd(iy: i64, week: i64, dow: i64, change: i64) i64 {
    const iso_dow = if (dow == 0) 7 else dow;
    // January 4 is always in week 1.
    const jan4 = toJd(iy, 1, 4, change);
    const jan4_dow = @mod(jan4 + 1, 7);
    const monday = jan4 - (if (jan4_dow == 0) @as(i64, 6) else jan4_dow - 1);
    return monday + (week - 1) * 7 + iso_dow - 1;
}

fn twoDigit(yy: i64) i64 {
    return if (yy <= 37) 2000 + yy else 1900 + yy;
}

/// The Julian day and the second of the day of a scan with a format, by
/// the groups of Tcl. Fields out of the chosen groups have no effect.
pub fn formatDate(f: *const Fields, b: Date, change: i64) struct { jd: i64, tod: i64 } {
    const g = date_groups[chooseGroup(f, &date_groups)];
    const fs = g.fields;
    const full_year = if (f.year) |y| y else (f.century orelse 0) * 100 + (f.yy orelse 0);
    var jd: i64 = b.jd;
    if (fs.len == 1 and fs[0] == .jd) {
        jd = f.jd.?;
    } else if (fs.len > 0 and fs[0] == .era) {
        const y = if (f.bce) 1 - full_year else full_year;
        jd = if (fs[fs.len - 1] == .yday) ydayToJd(y, f.yday.?, change) else toJd(y, f.month.?, f.day.?, change);
    } else if (fs.len > 0 and fs[0] == .century) {
        jd = if (fs[fs.len - 1] == .yday) ydayToJd(full_year, f.yday.?, change) else toJd(full_year, f.month.?, f.day.?, change);
    } else if (fs.len > 0 and fs[0] == .iso_century) {
        jd = isoJd(f.iso_year orelse 0, f.iso_week.?, f.dow.?, change);
    } else if (fs.len > 0 and fs[0] == .yy) {
        const y = twoDigit(f.yy.?);
        jd = if (fs[fs.len - 1] == .yday) ydayToJd(y, f.yday.?, change) else toJd(y, f.month.?, f.day.?, change);
    } else if (fs.len > 0 and fs[0] == .iso_yy) {
        jd = isoJd(twoDigit(f.iso_yy.?), f.iso_week.?, f.dow.?, change);
    } else if (fs.len == 2 and fs[0] == .month) {
        jd = toJd(b.year, f.month.?, f.day.?, change);
    } else if (fs.len == 1 and fs[0] == .yday) {
        jd = ydayToJd(b.year, f.yday.?, change);
    } else if (fs.len == 2 and fs[0] == .iso_week) {
        jd = isoJd(b.iso_year, f.iso_week.?, f.dow.?, change);
    } else if (fs.len == 1 and fs[0] == .day) {
        jd = toJd(b.year, b.month, f.day.?, change);
    } else if (fs.len == 1 and fs[0] == .dow) {
        jd = isoJd(b.iso_year, b.iso_week, f.dow.?, change);
    }
    const t = time_groups[chooseGroup(f, &time_groups)].fields;
    var tod: i64 = 0;
    if (t.len > 0) {
        var h: i64 = if (t[0] == .hour12) @mod(f.hour12.?, 12) + (if (f.pm.?) @as(i64, 12) else 0) else f.hour.?;
        _ = &h;
        const m: i64 = if (t.len >= 3 or (t.len == 2 and t[1] == .minute)) f.minute.? else 0;
        const sec: i64 = if ((t.len == 4) or (t.len == 3 and t[2] == .second)) f.second.? else 0;
        tod = h * 3600 + m * 60 + sec;
    }
    return .{ .jd = jd, .tod = tod };
}

pub const Scan = struct {
    it: *Interp,
    s: []const u8,
    i: usize = 0,
    locale: []const u8,
    f: Fields = .{},
    seq: usize = 0,
    /// The run of numeric fields after the current one, for the
    /// look-ahead of ClockScan in tclClockFmt.c of Tcl 9.1: a field
    /// takes fewer digits when the run and the token after it need them.
    ahead: ?Ahead = null,
    /// The rest of the format after the current field.
    rest: []const u8 = "",
    /// The whole format, for the count of `%n` and `%t` in it.
    root: []const u8 = "",

    const Ahead = struct { n: usize, min: usize, max: usize, next: ?u8, other: bool, own: usize = 1 };

    fn sizes(c: u8) ?[2]usize {
        return switch (c) {
            'Y', 'G' => .{ 4, 4 },
            'g' => .{ 2, 2 },
            'j' => .{ 1, 3 },
            'C', 'd', 'e', 'H', 'I', 'k', 'l', 'm', 'M', 'S', 'u', 'U', 'V', 'w', 'W', 'y' => .{ 1, 2 },
            else => null,
        };
    }

    fn lookAhead(fmt: []const u8) Ahead {
        var r: Ahead = .{ .n = 0, .min = 0, .max = 0, .next = null, .other = false };
        var k: usize = 0;
        while (k + 1 < fmt.len and fmt[k] == '%') : (k += 2) {
            const z = sizes(fmt[k + 1]) orelse break;
            r.n += 1;
            r.min += z[0];
            r.max += z[1];
        }
        if (k < fmt.len) {
            if (std.ascii.isWhitespace(fmt[k])) r.next = ' ' else if (fmt[k] == '%') r.other = true else r.next = fmt[k];
        }
        return r;
    }

    /// The end of the date of the text for the look-ahead: the text with
    /// all its trailing blanks but the first (ClockScan of tclClockFmt.c).
    fn dateEnd(p: *const Scan) usize {
        var e = p.s.len;
        while (e > p.i and std.ascii.isWhitespace(p.s[e - 1])) e -= 1;
        return if (e < p.s.len) e + 1 else e;
    }

    /// The spaces of the text past the ones that the format asks for
    /// (yySpaceCount of ClockScan).
    fn spaceCount(p: *Scan) usize {
        var n: usize = 0;
        for (p.s[p.i..p.dateEnd()]) |c| n += @intFromBool(std.ascii.isWhitespace(c));
        var m: usize = 0;
        for (p.rest) |c| m += @intFromBool(std.ascii.isWhitespace(c));
        // A `%n` or `%t` is a blank of the format that no later token
        // gives back (scnSpaceCount of tclClockFmt.c).
        var k: usize = 0;
        while (k + 1 < p.root.len) : (k += 1) {
            if (p.root[k] == '%') {
                if (p.root[k + 1] == 'n' or p.root[k + 1] == 't') m += 1;
                k += 1;
            }
        }
        return n -| m;
    }

    /// The least width of the tokens of the rest of the format: the
    /// endDistance of ClockGetOrParseScanFormat in tclClockFmt.c. A run of
    /// blanks is one, a letter of a word is one, and a number is its minimum.
    fn endDistance(fmt: []const u8) usize {
        var d: usize = 0;
        var k: usize = 0;
        while (k < fmt.len) {
            const c = fmt[k];
            if (std.ascii.isWhitespace(c)) {
                while (k < fmt.len and std.ascii.isWhitespace(fmt[k])) k += 1;
                d += 1;
            } else if (c != '%' or k + 1 >= fmt.len) {
                d += 1;
                k += 1;
            } else {
                var t = fmt[k + 1];
                k += 2;
                if ((t == 'E' or t == 'O') and k < fmt.len and fmt[k] != '%') {
                    const m = t;
                    t = fmt[k];
                    k += 1;
                    d += switch (m) {
                        'E' => @as(usize, if (t == 'J' or t == 'j' or t == 's') 1 else 0),
                        else => 0,
                    };
                    continue;
                }
                d += switch (t) {
                    '%', 'n', 't', 's', 'J' => 1,
                    'N' => 1,
                    'Q' => 16,
                    'u', 'w' => 0,
                    else => if (sizes(t)) |z| z[0] else 0,
                };
            }
        }
        return d;
    }

    pub fn ws(p: *Scan) void {
        while (p.i < p.s.len and std.ascii.isWhitespace(p.s[p.i])) p.i += 1;
    }

    fn num(p: *Scan, maxw_in: usize) ?i64 {
        const start = p.i;
        var maxw = maxw_in;
        // The text left for the token: the date without the least width of
        // the tokens after it and the spaces that they may take.
        if (p.ahead != null and p.rest.len > 0) {
            const dist = endDistance(p.rest) + p.spaceCount();
            const date_end = p.dateEnd();
            const room = date_end -| dist -| start;
            maxw = @min(maxw, @max(room, p.ahead.?.own));
        }
        if (p.ahead) |la| if (la.n > 0) {
            var e = start;
            while (e < p.s.len and e - start < maxw and std.ascii.isDigit(p.s[e])) e += 1;
            var max = e - start;
            const date_end = p.dateEnd();
            var q = start + max;
            var end = @min(q + la.max + p.spaceCount() + 1, date_end);
            q += la.min;
            if ((la.next != null or la.other) and q < end) {
                while (max > la.own) {
                    if (la.other) break;
                    var f = q;
                    while (f < end and p.s[f] != la.next.? and !std.ascii.isWhitespace(p.s[f])) f += 1;
                    if (f < end) break;
                    max -= 1;
                    q -= 1;
                    end -= 1;
                }
            } else if (q > end) {
                max -|= q - end;
                if (max < la.own) max = la.own;
            }
            maxw = max;
        };
        var n: i64 = 0;
        while (p.i < p.s.len and p.i - start < maxw and std.ascii.isDigit(p.s[p.i])) : (p.i += 1) n = n *| 10 +| (p.s[p.i] - '0');
        return if (p.i == start) null else n;
    }

    /// A field of a width that Tcl fixes: exactly `w` digits. `%Y` and
    /// `%G` need four (io-43).
    fn numExact(p: *Scan, w: usize) ?i64 {
        const st = p.i;
        const v = p.num(w) orelse return null;
        if (p.i - st != w) return null;
        return v;
    }

    /// The longest item of a list that starts here, in any case.
    fn word(p: *Scan, list: Value) Error!?i64 {
        const l = try p.it.list(list);
        var best: ?i64 = null;
        var best_len: usize = 0;
        for (l, 0..) |v, k| {
            const t = try p.it.str(v);
            if (t.len == 0 or t.len <= best_len or p.i + t.len > p.s.len) continue;
            if (std.ascii.eqlIgnoreCase(p.s[p.i .. p.i + t.len], t)) {
                best = @intCast(k);
                best_len = t.len;
            }
        }
        p.i += best_len;
        return best;
    }

    /// Tcl 9.1: the longest start of the text that starts an item of the
    /// lists, as in the index tree of ClockStrIdxTreeSearch (tclClockFmt.c).
    /// The match fails when the items that start so are not one item of
    /// the same place in the lists, such as `Ju` for June and July.
    fn treeWord(p: *Scan, lists: []const Value) Error!?i64 {
        var best_len: usize = 0;
        var best: ?i64 = null;
        var ambiguous = false;
        var n: usize = 1;
        while (p.i + n <= p.s.len) : (n += 1) {
            var found: ?i64 = null;
            var amb = false;
            for (lists) |list| {
                for (try p.it.list(list), 0..) |v, k| {
                    const item = try p.it.str(v);
                    if (item.len < n or !std.ascii.eqlIgnoreCase(item[0..n], p.s[p.i .. p.i + n])) continue;
                    if (found) |f| {
                        if (f != @as(i64, @intCast(k))) amb = true;
                    } else found = @intCast(k);
                }
            }
            if (found == null) break;
            best_len = n;
            best = found;
            ambiguous = amb;
        }
        if (best_len == 0 or ambiguous) return null;
        p.i += best_len;
        return best;
    }

    /// The meridian of a unique start of the text, `am` or `pm`, as the
    /// index tree of ClockStrIdxTreeSearch of tclClockFmt.c reads them:
    /// true is pm (io-45). The two levels take a start.
    fn meridian(p: *Scan, am: []const u8, pm: []const u8) ?bool {
        var best_len: usize = 0;
        var best: ?bool = null;
        var ambiguous = false;
        var n: usize = 1;
        while (p.i + n <= p.s.len) : (n += 1) {
            var found: ?bool = null;
            var amb = false;
            for ([_]struct { []const u8, bool }{ .{ am, false }, .{ pm, true } }) |e| {
                const t = e[0];
                if (t.len < n or !std.ascii.eqlIgnoreCase(t[0..n], p.s[p.i .. p.i + n])) continue;
                if (found) |g| {
                    if (g != e[1]) amb = true;
                } else found = e[1];
            }
            if (found == null) break;
            best_len = n;
            best = found;
            ambiguous = amb;
        }
        if (best_len == 0 or ambiguous) return null;
        p.i += best_len;
        return best;
    }

    /// The longest start of the text, of at least `min` letters, that
    /// starts an item of the list. Tcl 8.6 reads a name of three letters
    /// or more (io-45).
    fn wordPrefix(p: *Scan, list: Value, min: usize) Error!?i64 {
        const l = try p.it.list(list);
        var best: ?i64 = null;
        var best_len: usize = 0;
        for (l, 0..) |v, k| {
            const t = try p.it.str(v);
            var n: usize = 0;
            while (n < t.len and p.i + n < p.s.len and std.ascii.toLower(t[n]) == std.ascii.toLower(p.s[p.i + n])) n += 1;
            if (n < min or n <= best_len) continue;
            best_len = n;
            best = @intCast(k);
        }
        if (best == null) return null;
        p.i += best_len;
        return best;
    }

    fn numeral(p: *Scan) Error!?i64 {
        return p.word(msg(p.it, p.locale, "LOCALE_NUMERALS"));
    }

    pub fn apply(p: *Scan, fmt: []const u8, depth: u32) Error!bool {
        if (depth > 8) return false;
        const L = p.locale;
        var k: usize = 0;
        while (k < fmt.len) : (k += 1) {
            const ch = fmt[k];
            if (std.ascii.isWhitespace(ch)) {
                // Tcl 9.1: a blank of the format needs a blank in the text
                // (CTOKT_SPACE of ClockScan in tclClockFmt.c); at the end of
                // the text, only when the format ends there.
                if (p.it.tcl9()) {
                    // A run of blanks in the format is one token.
                    while (k + 1 < fmt.len and std.ascii.isWhitespace(fmt[k + 1])) k += 1;
                    const last = k + 1 >= fmt.len;
                    if (p.i < p.s.len and !std.ascii.isWhitespace(p.s[p.i])) return false;
                    if (p.i >= p.s.len and last and depth == 0) return false;
                } else {
                    // Tcl 8.6 reads a format as a pattern: a run of blanks
                    // needs one blank or more, and each %n and %t after it
                    // needs a character of its own (io-43).
                    while (k + 1 < fmt.len and std.ascii.isWhitespace(fmt[k + 1])) k += 1;
                    var own: usize = 0;
                    var j = k + 1;
                    while (j + 1 < fmt.len and fmt[j] == '%' and (fmt[j + 1] == 'n' or fmt[j + 1] == 't')) : (j += 2) own += 1;
                    const from = p.i;
                    p.ws();
                    if (p.i - from < own + 1) return false;
                    p.i -= own;
                    continue;
                }
                p.ws();
                continue;
            }
            if (ch != '%' or k + 1 >= fmt.len) {
                if (p.i >= p.s.len or std.ascii.toLower(p.s[p.i]) != std.ascii.toLower(ch)) return false;
                p.i += 1;
                continue;
            }
            // A modifier with no token after it, `%E%` or `%O` at the end,
            // is the text of a word (ClockParseFmtScnArgs of tclClockFmt.c).
            if ((fmt[k + 1] == 'E' or fmt[k + 1] == 'O') and (k + 2 >= fmt.len or fmt[k + 2] == '%')) {
                if (p.i + 1 >= p.s.len or p.s[p.i] != '%' or std.ascii.toLower(p.s[p.i + 1]) != std.ascii.toLower(fmt[k + 1])) return false;
                p.i += 2;
                k += 1;
                continue;
            }
            k += 1;
            var c = fmt[k];
            var mod: u8 = 0;
            if ((c == 'E' or c == 'O') and k + 1 < fmt.len) {
                mod = c;
                k += 1;
                c = fmt[k];
            }
            p.seq += 1;
            const seq = p.seq;
            // The fields of a run of numeric tokens leave the minimum of
            // the tokens after them, at both levels: Tcl 8.6 splits the
            // digits of `0826` over `%H%M%S` as Tcl 9.1 does (io-44).
            p.ahead = if (mod == 0 and sizes(c) != null) blk: {
                var la = lookAhead(fmt[k + 1 ..]);
                la.own = sizes(c).?[0];
                // At 8.6 only the numeric fields that follow at once count.
                break :blk if (p.it.tcl9() or la.n > 0) la else null;
            } else null;
            p.rest = fmt[k + 1 ..];
            if (c != 'n' and c != 't' and c != '%') p.ws();
            const prev = p.f;
            defer markFields(&p.f, &prev, seq);
            const f = &p.f;
            // %EJ and %Ej of Tcl 9.1: a Julian day with a fraction, from
            // midnight or from noon (ScnETokenMap of tclClockFmt.c).
            if (mod == 'E' and (c == 'J' or c == 'j') and p.it.tcl9()) {
                var neg = false;
                if (p.i < p.s.len and (p.s[p.i] == '-' or p.s[p.i] == '+')) {
                    neg = p.s[p.i] == '-';
                    p.i += 1;
                }
                const whole = p.num(18) orelse return false;
                var frac: f64 = 0;
                if (p.i < p.s.len and p.s[p.i] == '.') {
                    p.i += 1;
                    var scale: f64 = 0.1;
                    while (p.i < p.s.len and std.ascii.isDigit(p.s[p.i])) : (p.i += 1) {
                        frac += @as(f64, @floatFromInt(p.s[p.i] - '0')) * scale;
                        scale /= 10;
                    }
                }
                const fs: i64 = @intFromFloat(@round(frac * 86400));
                // The fraction adds to the day even with a sign: -1.5 is
                // the day -1 at noon, as in Tcl 9.1.
                var total = (if (neg) -whole else whole) *| 86400 +| fs;
                if (c == 'j') total +|= 43200;
                f.jd = @divFloor(total, 86400);
                f.jd_tod = @mod(total, 86400);
                f.pos_jd = seq;
                // %EJ, %Ej, and %s: the last one wins (clock-7.18).
                f.secs = null;
                continue;
            }
            var n: ?i64 = null;
            if (mod == 'O') {
                n = try p.numeral();
                if (n == null) return false;
            }
            switch (c) {
                '%' => {
                    if (p.i >= p.s.len or p.s[p.i] != '%') return false;
                    p.i += 1;
                },
                'n', 't' => {
                    // Tcl 8.6: `%n` is a newline and `%t` a tab of the text
                    // (io-43). Tcl 9.1 takes a blank.
                    if (p.it.tcl9()) p.ws() else {
                        const want: u8 = if (c == 'n') '\n' else '\t';
                        if (p.i >= p.s.len or p.s[p.i] != want) return false;
                        p.i += 1;
                    }
                },
                'a', 'A' => {
                    // Tcl 9.1 reads a unique start of a name; Tcl 8.6 a name
                    // of three letters or more (io-45).
                    const w = if (p.it.tcl9()) try p.treeWord(&.{ msg(p.it, L, "DAYS_OF_WEEK_FULL"), msg(p.it, L, "DAYS_OF_WEEK_ABBREV") }) else try p.wordPrefix(msg(p.it, L, "DAYS_OF_WEEK_FULL"), 3);
                    f.dow = w orelse return false;
                    f.pos_wk = seq;
                },
                'b', 'B', 'h' => {
                    const w = if (p.it.tcl9()) try p.treeWord(&.{ msg(p.it, L, "MONTHS_FULL"), msg(p.it, L, "MONTHS_ABBREV") }) else try p.wordPrefix(msg(p.it, L, "MONTHS_FULL"), 3);
                    f.month = (w orelse return false) + 1;
                    f.pos_md = seq;
                },
                'C' => {
                    if (mod == 'E') {
                        if (!try p.eraName()) return false;
                    } else f.century = p.num(2) orelse return false;
                },
                'd', 'e' => {
                    f.day = n orelse (p.num(2) orelse return false);
                    f.pos_md = seq;
                },
                'g' => {
                    f.iso_yy = p.num(2) orelse return false;
                    f.pos_wk = seq;
                },
                'G' => {
                    f.iso_year = p.numExact(4) orelse return false;
                    f.pos_wk = seq;
                },
                'H', 'k' => f.hour = n orelse (p.num(2) orelse return false),
                'I', 'l' => f.hour12 = n orelse (p.num(2) orelse return false),
                'j' => {
                    f.yday = p.num(3) orelse return false;
                    f.pos_yd = seq;
                },
                'J' => {
                    // Tcl 9.1: a Julian day has a sign.
                    var neg = false;
                    if (p.it.tcl9() and p.i < p.s.len and (p.s[p.i] == '-' or p.s[p.i] == '+')) {
                        neg = p.s[p.i] == '-';
                        p.i += 1;
                    }
                    f.jd = p.num(18) orelse return false;
                    if (neg) f.jd = -f.jd.?;
                    f.pos_jd = seq;
                },
                'm', 'N' => {
                    f.month = n orelse (p.num(2) orelse return false);
                    f.pos_md = seq;
                },
                'M' => f.minute = n orelse (p.num(2) orelse return false),
                'p', 'P' => {
                    const am = try p.it.str(msg(p.it, L, "AM"));
                    const pm = try p.it.str(msg(p.it, L, "PM"));
                    f.pm = p.meridian(am, pm) orelse return false;
                },
                's' => {
                    var neg = false;
                    if (p.i < p.s.len and (p.s[p.i] == '-' or p.s[p.i] == '+')) {
                        neg = p.s[p.i] == '-';
                        p.i += 1;
                    }
                    // ScanWide of clock.tcl: any count of digits, in the
                    // range of a wide integer.
                    const st = p.i;
                    while (p.i < p.s.len and std.ascii.isDigit(p.s[p.i])) p.i += 1;
                    if (p.i == st) return false;
                    var big: i128 = 0;
                    for (p.s[st..p.i]) |d| {
                        big = big * 10 + (d - '0');
                        if (big > 1 << 64) break;
                    }
                    if (neg) big = -big;
                    if (big > std.math.maxInt(i64) or big < std.math.minInt(i64)) return p.it.failCode(if (p.it.tcl9()) "CLOCK dateTooLarge" else "CLOCK integervalueTooLarge", "integer value too large to represent", .{});
                    if (mod == 'E' and p.it.tcl9()) f.local_secs = @intCast(big) else f.secs = @intCast(big);
                    if (p.it.tcl9() and f.jd_tod != null) {
                        f.jd = null;
                        f.jd_tod = null;
                    }
                },
                'S' => f.second = n orelse (p.num(2) orelse return false),
                'Q' => {
                    // ParseStarDate: "Stardate", then the years and three
                    // digits of the year, a dot, and the fraction of the day.
                    const star = "Stardate";
                    if (p.i + star.len > p.s.len or !std.ascii.eqlIgnoreCase(p.s[p.i .. p.i + star.len], star)) return false;
                    p.i += star.len;
                    while (p.i < p.s.len and std.ascii.isWhitespace(p.s[p.i])) p.i += 1;
                    const st = p.i;
                    while (p.i < p.s.len and std.ascii.isDigit(p.s[p.i])) p.i += 1;
                    if (p.i - st < 4 or p.i + 2 > p.s.len or p.s[p.i] != '.' or !std.ascii.isDigit(p.s[p.i + 1])) return false;
                    const digits = p.s[st..p.i];
                    const yr = std.fmt.parseInt(i64, digits[0 .. digits.len - 3], 10) catch return false;
                    const fy = std.fmt.parseInt(i64, digits[digits.len - 3 ..], 10) catch return false;
                    p.i += 1;
                    var fd: i64 = 0;
                    var div: i64 = 1;
                    while (p.i < p.s.len and std.ascii.isDigit(p.s[p.i]) and div < 1_000_000_000) : (p.i += 1) {
                        fd = fd * 10 + (p.s[p.i] - '0');
                        div *= 10;
                    }
                    // Tcl reads the years as a number of 32 bits.
                    if (yr > std.math.maxInt(i32)) return false;
                    f.secs = starSeconds(yr, fy, fd, div);
                },
                'u', 'w' => {
                    const v = n orelse (p.num(1) orelse return false);
                    if (v > 7) return p.it.failCode("CLOCK badDayOfWeek", "day of week is greater than 7", .{});
                    f.dow = @mod(v, 7);
                    f.pos_wk = seq;
                },
                'V' => {
                    f.iso_week = p.num(2) orelse return false;
                    f.pos_wk = seq;
                },
                'U', 'W' => _ = p.num(2) orelse return false,
                'y' => {
                    if (mod == 'E') {
                        const v = (try p.numeral()) orelse (p.num(4) orelse return false);
                        f.yy = v;
                    } else f.yy = n orelse (p.num(2) orelse return false);
                },
                'Y' => {
                    if (mod == 'E') {
                        if (!try p.apply(try p.it.str(msg(p.it, L, "LOCALE_YEAR_FORMAT")), depth + 1)) return false;
                    } else f.year = p.numExact(4) orelse return false;
                },
                'x' => if (!try p.apply(try p.it.str(msg(p.it, L, if (mod == 'E') "LOCALE_DATE_FORMAT" else "DATE_FORMAT")), depth + 1)) return false,
                'X' => if (!try p.apply(try p.it.str(msg(p.it, L, if (mod == 'E') "LOCALE_TIME_FORMAT" else "TIME_FORMAT")), depth + 1)) return false,
                'c' => if (!try p.apply(try p.it.str(msg(p.it, L, if (mod == 'E') "LOCALE_DATE_TIME_FORMAT" else "DATE_TIME_FORMAT")), depth + 1)) return false,
                'D' => if (!try p.apply("%m/%d/%Y", depth + 1)) return false,
                'r' => if (!try p.apply(try p.it.str(msg(p.it, L, "TIME_FORMAT_12")), depth + 1)) return false,
                'R' => if (!try p.apply("%H:%M", depth + 1)) return false,
                'T' => if (!try p.apply("%H:%M:%S", depth + 1)) return false,
                'z', 'Z' => {
                    // Tcl 9.1: a zone at the end of the text is optional
                    // (CLF_OPTIONAL of ScnSTokenMap).
                    if (p.it.tcl9() and p.i >= p.s.len) continue;
                    const st = p.i;
                    if (p.i < p.s.len and (p.s[p.i] == '+' or p.s[p.i] == '-')) {
                        var j = p.i;
                        const end = if (p.it.tcl9()) p.s.len else offsetEnd(p.s, p.i, fmt[k + 1 ..]);
                        if (parseOffset(p.s[0..end], &j)) |o| {
                            // Tcl reads an offset of pairs of digits (io-43).
                            var nd: usize = 0;
                            for (p.s[st..j]) |dc| {
                                if (std.ascii.isDigit(dc)) nd += 1;
                            }
                            if (nd % 2 != 0) return false;
                            f.offset = o;
                            f.zone_name = "";
                            p.i = j;
                        } else return false;
                    } else {
                        // Tcl reads at most four letters of a name.
                        while (p.i < p.s.len and p.i - st < 4 and std.ascii.isAlphabetic(p.s[p.i])) p.i += 1;
                        if (p.i == st) return false;
                        // The three names with a digit: ZP4, ZP5, and ZP6.
                        if (p.i - st == 2 and std.ascii.eqlIgnoreCase(p.s[st..p.i], "zp") and p.i < p.s.len and p.s[p.i] >= '4' and p.s[p.i] <= '6') p.i += 1;
                        const nm = p.s[st..p.i];
                        if (std.ascii.eqlIgnoreCase(nm, "gmt") or std.ascii.eqlIgnoreCase(nm, "utc")) {
                            f.offset = 0;
                        } else if (nm.len == 1) {
                            // A military zone is one letter.
                            if (@import("clockfree.zig").military(std.ascii.toLower(nm[0]))) |m| f.offset = -(m - 6000) * 60;
                        } else if (p.it.tcl9()) {
                            f.zone = try namedZone(p.it, nm);
                            f.offset = null;
                        } else {
                            f.zone_name = nm;
                            f.offset = null;
                        }
                    }
                },
                'E' => {
                    if (mod != 'E') return false;
                    const bce = try p.it.str(msg(p.it, L, "BCE"));
                    const ce = try p.it.str(msg(p.it, L, "CE"));
                    f.era = true;
                    // The era names of clock.tcl: the ones of the locale,
                    // and B.C.E., C.E., B.C., and A.D.; the longest that
                    // matches wins.
                    const names = [_]struct { []const u8, bool }{ .{ bce, true }, .{ ce, false }, .{ "b.c.e.", true }, .{ "c.e.", false }, .{ "b.c.", true }, .{ "a.d.", false } };
                    var best: ?usize = null;
                    for (names, 0..) |e, ei| {
                        const t = e[0];
                        if (t.len == 0 or p.i + t.len > p.s.len or !std.ascii.eqlIgnoreCase(p.s[p.i .. p.i + t.len], t)) continue;
                        if (best == null or t.len > names[best.?][0].len) best = ei;
                    }
                    const hit = best orelse return false;
                    f.bce = names[hit][1];
                    p.i += names[hit][0].len;
                },
                else => return p.it.failCode("CLOCK badFormat", "bad format field %{c}", .{c}),
            }
        }
        return true;
    }

    /// An era name of the locale. It sets the century from the era.
    fn eraName(p: *Scan) Error!bool {
        const l = try p.it.list(msg(p.it, p.locale, "LOCALE_ERAS"));
        var best: ?i64 = null;
        var best_len: usize = 0;
        for (l) |e| {
            const x = try p.it.list(e);
            if (x.len < 3) continue;
            const t = try p.it.str(x[1]);
            if (t.len < best_len or p.i + t.len > p.s.len) continue;
            if (std.ascii.eqlIgnoreCase(p.s[p.i .. p.i + t.len], t)) {
                best = x[2].asInt() orelse 0;
                best_len = t.len;
            }
        }
        const b = best orelse return false;
        if (@abs(b) > field_max) return dateTooLarge(p.it);
        p.i += best_len;
        p.f.century = @divFloor(b, 100);
        return true;
    }
};

/// The zone of a name in the text. Tcl 9.1 looks in the zone folder first,
/// where CET has a summer hour. Tcl 8.6 has only its table of old names.
pub fn namedZone(it: *Interp, name: []const u8) Error!*const clock.Zone {
    if (it.tcl9()) {
        if (try clock.findZone(it, name)) |z| return z;
        return it.failCode(try std.fmt.allocPrint(it.alloc(), "CLOCK badTimeZone {s}", .{name}), "time zone \"{s}\" not found", .{name});
    }
    const low = try std.ascii.allocLowerString(it.alloc(), name);
    const west = @import("clockfree.zig").legacyZone(low) orelse {
        return it.failCode(try std.fmt.allocPrint(it.alloc(), "CLOCK badTZName {s}", .{low}), "time zone \"{s}\" not found", .{low});
    };
    const z = try it.alloc().create(clock.Zone);
    z.* = .{ .offset = -west * 60, .name = low };
    return z;
}

/// The end of the offset at `from` for Tcl 8.6, which reads a format as a
/// pattern: one to three pairs of digits, with a colon or none before the
/// second and the third, and the most of them that let `rest` of the format
/// go on.
fn offsetEnd(s: []const u8, from: usize, rest: []const u8) usize {
    var ends: [3]usize = undefined;
    var n: usize = 0;
    var i = from + 1;
    while (n < 3) : (n += 1) {
        if (n > 0 and i < s.len and s[i] == ':') i += 1;
        if (i + 2 > s.len or !std.ascii.isDigit(s[i]) or !std.ascii.isDigit(s[i + 1])) break;
        i += 2;
        ends[n] = i;
    }
    if (n == 0) return s.len;
    var k = n;
    while (k > 1) : (k -= 1) {
        const e = ends[k - 1];
        if (rest.len == 0) break;
        const next: u8 = if (e < s.len) s[e] else 0;
        if (rest[0] == '%') {
            if (rest.len < 2 or Scan.sizes(rest[1]) == null or std.ascii.isDigit(next)) break;
        } else if (rest[0] == next or std.ascii.isWhitespace(rest[0])) break;
    }
    return ends[k - 1];
}
