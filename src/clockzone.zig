// Copyright (c) 2026 Jeremy Collins
// SPDX-License-Identifier: BSD-2-Clause

//! The calendar and the time zones of `clock`: a date and its Julian day,
//! and a zone from its name, its TZ text, or its zoneinfo file.

const std = @import("std");
const interp = @import("interp/interp.zig");
const value = @import("value.zig");
const Interp = interp.Interp;
const Error = interp.Error;
const clock = @import("clock.zig");
const Host = clock.Host;
const Names = clock.Names;
const State = clock.State;
const dateTooLarge = clock.dateTooLarge;

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}
// ---- Calendar ----

pub const epoch_jd: i64 = 2440588;

pub const Date = struct {
    jd: i64,
    era_bce: bool = false,
    year: i64 = 0,
    month: i64 = 1,
    day: i64 = 1,
    yday: i64 = 1,
    /// 0 is Sunday.
    wday: i64 = 0,
    iso_year: i64 = 0,
    iso_week: i64 = 1,
};

fn gregorianToJd(y: i64, m: i64, d: i64) i64 {
    const a = @divFloor(14 - m, 12);
    const yy = y + 4800 - a;
    const mm = m + 12 * a - 3;
    return d + @divFloor(153 * mm + 2, 5) + 365 * yy + @divFloor(yy, 4) - @divFloor(yy, 100) + @divFloor(yy, 400) - 32045;
}

fn julianToJd(y: i64, m: i64, d: i64) i64 {
    const a = @divFloor(14 - m, 12);
    const yy = y + 4800 - a;
    const mm = m + 12 * a - 3;
    return d + @divFloor(153 * mm + 2, 5) + 365 * yy + @divFloor(yy, 4) - 32083;
}

/// The Julian day of a date. The year is astronomical (1 BCE is 0).
pub fn toJd(y: i64, m: i64, d: i64, change: i64) i64 {
    // A month outside 1 to 12 carries into the year.
    const mz = m - 1;
    const yy = y + @divFloor(mz, 12);
    const mm = @mod(mz, 12) + 1;
    const g = gregorianToJd(yy, mm, 1) + d - 1;
    if (g >= change) return g;
    return julianToJd(yy, mm, 1) + d - 1;
}

/// The Julian day of 1 January of the year of `jd`, in the calendar of `jd`.
/// Follows GetGregorianEraYearDay of tclClock.c.
fn jan1Of(y: i64, jd: i64, change: i64) i64 {
    return if (jd >= change) gregorianToJd(y, 1, 1) else julianToJd(y, 1, 1);
}

/// The Julian day of day `yday` of year `y`. The result picks the calendar.
/// Follows GetJulianDayFromEraYearDay of tclClock.c.
pub fn ydayToJd(y: i64, yday: i64, change: i64) i64 {
    const g = gregorianToJd(y, 1, 1) + yday - 1;
    if (g >= change) return g;
    return julianToJd(y, 1, 1) + yday - 1;
}

pub fn isLeap(y: i64, gregorian: bool) bool {
    if (!gregorian) return @mod(y, 4) == 0;
    return @mod(y, 4) == 0 and (@mod(y, 100) != 0 or @mod(y, 400) == 0);
}

pub fn fromJd(jd: i64, change: i64) Date {
    var y: i64 = undefined;
    var m: i64 = undefined;
    var d: i64 = undefined;
    if (jd >= change) {
        const a = jd + 32044;
        const b = @divFloor(4 * a + 3, 146097);
        const c = a - @divFloor(146097 * b, 4);
        const e = @divFloor(4 * c + 3, 1461);
        const f = c - @divFloor(1461 * e, 4);
        const g = @divFloor(5 * f + 2, 153);
        d = f - @divFloor(153 * g + 2, 5) + 1;
        m = g + 3 - 12 * @divFloor(g, 10);
        y = 100 * b + e - 4800 + @divFloor(g, 10);
    } else {
        const c = jd + 32082;
        const e = @divFloor(4 * c + 3, 1461);
        const f = c - @divFloor(1461 * e, 4);
        const g = @divFloor(5 * f + 2, 153);
        d = f - @divFloor(153 * g + 2, 5) + 1;
        m = g + 3 - 12 * @divFloor(g, 10);
        y = e - 4800 + @divFloor(g, 10);
    }
    var out: Date = .{ .jd = jd, .year = y, .month = m, .day = d };
    out.yday = jd - jan1Of(y, jd, change) + 1;
    out.wday = @mod(jd + 1, 7);
    // The ISO week holds the Thursday of the week.
    const iso_dow = if (out.wday == 0) 7 else out.wday;
    const thursday = jd - iso_dow + 4;
    const t = fromJdPlain(thursday, change);
    out.iso_year = t;
    out.iso_week = @divFloor(thursday - toJd(t, 1, 1, change), 7) + 1;
    return out;
}

fn fromJdPlain(jd: i64, change: i64) i64 {
    if (jd >= change) {
        const a = jd + 32044;
        const b = @divFloor(4 * a + 3, 146097);
        const c = a - @divFloor(146097 * b, 4);
        const e = @divFloor(4 * c + 3, 1461);
        const f = c - @divFloor(1461 * e, 4);
        const g = @divFloor(5 * f + 2, 153);
        return 100 * b + e - 4800 + @divFloor(g, 10);
    }
    const c = jd + 32082;
    const e = @divFloor(4 * c + 3, 1461);
    const f = c - @divFloor(1461 * e, 4);
    const g = @divFloor(5 * f + 2, 153);
    return e - 4800 + @divFloor(g, 10);
}

// ---- Zones ----

/// The largest time, in seconds from 1970, whose date the calendar
/// computes. It leaves room for the offset of a zone and for the
/// Julian day in the i64 arithmetic.
const date_max: i64 = 1 << 62;
/// The largest year, and the largest count of months or days in the
/// fields of a date.
pub const field_max: i64 = @divTrunc(date_max, 366 * 86400);

pub fn tooLarge(it: *Interp) Error {
    return it.failCode(if (it.tcl9()) "CLOCK dateTooLarge" else "CLOCK integervalueTooLarge", "integer value too large to represent", .{});
}

/// `t` as a time whose date the calendar can compute.
pub fn datable(it: *Interp, t: i128) Error!i64 {
    return if (t > date_max or t < -date_max) tooLarge(it) else @intCast(t);
}

/// A POSIX rule: `Mm.w.d`, `Jn` (1 to 365, with no February 29), or
/// `n` (0 to 365). For `J` and `n`, `month` holds the day.
const Rule = struct { month: i64, week: i64, dow: i64, time: i64, kind: u8 = 'M' };

pub const Zone = struct {
    name: []const u8 = "UTC",
    offset: i64 = 0,
    /// A POSIX rule for times after the table.
    dst: ?Dst = null,
    /// The transitions of TZif data, sorted by time.
    times: []const i64 = &.{},
    kinds: []const u8 = &.{},
    types: []const Kind = &.{},
    /// `%Z` gives the offset, such as `-0500`, in place of the name: the
    /// zone `:localtime`, which tclsh reads through the C library.
    numeric: bool = false,
};

const Kind = struct { offset: i64, dst: bool, name: []const u8 };
const Dst = struct { name: []const u8, offset: i64, start: Rule, end: Rule };

pub const Here = struct { offset: i64, name: []const u8, dst: bool, numeric: bool = false };

fn ruleTime(r: Rule, year: i64, offset: i64) i64 {
    if (r.kind != 'M') {
        const jan1 = gregorianToJd(year, 1, 1);
        const leap = isLeap(year, true);
        const day = if (r.kind == 'J') jan1 + r.month - 1 + @intFromBool(leap and r.month >= 60) else jan1 + r.month;
        return (day - epoch_jd) * 86400 + r.time - offset;
    }
    // The day `dow` of week `week` of the month; week 5 is the last.
    const first = gregorianToJd(year, r.month, 1);
    const first_dow = @mod(first + 1, 7);
    var day = first + @mod(r.dow - first_dow, 7) + 7 * (r.week - 1);
    const next = if (r.month == 12) gregorianToJd(year + 1, 1, 1) else gregorianToJd(year, r.month + 1, 1);
    while (day >= next) day -= 7;
    return (day - epoch_jd) * 86400 + r.time - offset;
}

pub fn at(z: *const Zone, t: i64) Here {
    var h = atRule(z, t);
    h.numeric = z.numeric;
    return h;
}

fn atRule(z: *const Zone, t: i64) Here {
    if (z.times.len > 0 and t < z.times[z.times.len - 1] or (z.times.len > 0 and z.dst == null)) {
        if (t < z.times[0]) {
            const k = z.types[0];
            return .{ .offset = k.offset, .name = k.name, .dst = k.dst };
        }
        var lo: usize = 0;
        var hi: usize = z.times.len;
        while (hi - lo > 1) {
            const mid = (lo + hi) / 2;
            if (z.times[mid] <= t) lo = mid else hi = mid;
        }
        const k = z.types[z.kinds[lo]];
        return .{ .offset = k.offset, .name = k.name, .dst = k.dst };
    }
    if (z.dst) |d| {
        const year = fromJdPlain(@divFloor(t + z.offset, 86400) + epoch_jd, 0);
        const s = ruleTime(d.start, year, z.offset);
        const e = ruleTime(d.end, year, d.offset);
        const in = if (s < e) t >= s and t < e else t >= s or t < e;
        if (in) return .{ .offset = d.offset, .name = d.name, .dst = true };
    }
    return .{ .offset = z.offset, .name = z.name, .dst = false };
}

/// The UTC time of a local time, by the rule of Tcl. The offset at the
/// time as if it were UTC gives the next guess, and so on, until an offset
/// comes again. That one counts, also for a local time that a change to
/// summer time skips, and for one that comes twice.
pub fn localToUtc(z: *const Zone, local: i64) i64 {
    var seen: [8]i64 = undefined;
    var n: usize = 0;
    var t = local;
    while (true) {
        const offset = at(z, t).offset;
        if (n == seen.len or std.mem.findScalar(i64, seen[0..n], offset) != null) return local - offset;
        seen[n] = offset;
        n += 1;
        t = local - offset;
    }
}

/// The UTC time of a local time that `clock add` counted from a time with
/// the offset `was`. In the hour that comes twice, Tcl 9.1 keeps `was`: 0
/// days after a time is the same time. Tcl 8.6 takes the later one.
pub fn addedToUtc(it: *Interp, z: *const Zone, local: i64, was: i64) i64 {
    if (it.tcl9() and at(z, local - was).offset == was) return local - was;
    return localToUtc(z, local);
}

/// The UTC time of `local`, a time of the local zone as `clock scan`
/// reads one, as mktime gives it to tclZipfs.c. Null with no zone.
pub fn localSeconds(it: *Interp, local: i64) ?i64 {
    const z = localZone(it) catch return null;
    return localToUtc(z, local);
}

pub fn parseOffset(s: []const u8, i: *usize) ?i64 {
    var sign: i64 = 1;
    if (i.* < s.len and (s[i.*] == '+' or s[i.*] == '-')) {
        if (s[i.*] == '-') sign = -1;
        i.* += 1;
    }
    const start = i.*;
    var parts: [3]i64 = .{ 0, 0, 0 };
    var p: usize = 0;
    while (true) {
        var n: i64 = 0;
        const from = i.*;
        while (i.* < s.len and std.ascii.isDigit(s[i.*]) and i.* - from < 2) : (i.* += 1) n = n * 10 + (s[i.*] - '0');
        if (i.* == from) break;
        parts[p] = n;
        p += 1;
        if (p == 3) break;
        if (i.* < s.len and s[i.*] == ':') {
            i.* += 1;
        } else if (!(i.* < s.len and std.ascii.isDigit(s[i.*]))) break;
    }
    if (i.* == start) return null;
    return sign * (parts[0] * 3600 + parts[1] * 60 + parts[2]);
}

/// The time of a rule of a POSIX TZ string: [+-]h[h[h]][:mm[:ss]]. The
/// hours go to 167, as in the rules of RFC 9636, so `M3.5.0/100` moves
/// the clock at 100:00, four days after the Sunday.
fn parseRuleTime(s: []const u8, i: *usize) ?i64 {
    var sign: i64 = 1;
    if (i.* < s.len and (s[i.*] == '+' or s[i.*] == '-')) {
        if (s[i.*] == '-') sign = -1;
        i.* += 1;
    }
    var parts: [3]i64 = .{ 0, 0, 0 };
    for (&parts, 0..) |*n, k| {
        if (k > 0) {
            if (i.* >= s.len or s[i.*] != ':') break;
            i.* += 1;
        }
        const from = i.*;
        const most: usize = if (k == 0) 3 else 2;
        while (i.* < s.len and std.ascii.isDigit(s[i.*]) and i.* - from < most) : (i.* += 1) n.* = n.* * 10 + (s[i.*] - '0');
        if (i.* == from) return null;
    }
    if (parts[0] > 167) return null;
    return sign * (parts[0] * 3600 + parts[1] * 60 + parts[2]);
}

fn parseRule(s: []const u8, i: *usize) ?Rule {
    if (i.* < s.len and (s[i.*] == 'J' or std.ascii.isDigit(s[i.*]))) {
        const kind: u8 = if (s[i.*] == 'J') 'J' else 'n';
        if (kind == 'J') i.* += 1;
        var v: i64 = 0;
        const from = i.*;
        while (i.* < s.len and std.ascii.isDigit(s[i.*])) : (i.* += 1) v = v *| 10 +| (s[i.*] - '0');
        if (i.* == from or (kind == 'J' and v < 1) or v > 99_999) return null; // Past the year: a later year, as in Tcl.
        var time: i64 = 7200;
        if (i.* < s.len and s[i.*] == '/') {
            i.* += 1;
            time = parseRuleTime(s, i) orelse return null;
        }
        return .{ .month = v, .week = 0, .dow = 0, .time = time, .kind = kind };
    }
    if (i.* >= s.len or s[i.*] != 'M') return null;
    i.* += 1;
    var nums: [3]i64 = undefined;
    for (&nums, 0..) |*n, k| {
        var v: i64 = 0;
        const from = i.*;
        while (i.* < s.len and std.ascii.isDigit(s[i.*])) : (i.* += 1) v = v *| 10 +| (s[i.*] - '0');
        if (k == 1) v = @min(v, 5); // A week above 5 is the last one, as in Tcl.
        if (i.* == from or v > 366) return null;
        n.* = v;
        if (k < 2) {
            if (i.* >= s.len or s[i.*] != '.') return null;
            i.* += 1;
        }
    }
    var time: i64 = 7200;
    if (i.* < s.len and s[i.*] == '/') {
        i.* += 1;
        time = parseRuleTime(s, i) orelse return null;
    }
    return .{ .month = nums[0], .week = nums[1], .dow = nums[2], .time = time };
}

/// A name of zone data in the form of `Names.tcl`: a numeric name of
/// hours only, such as `+04` of tzdata, gets `00` after it (`+0400`).
/// `-00` and another name stay.
fn tclName(a: std.mem.Allocator, name: []const u8) ![]const u8 {
    // `-00` is the name of tzdata for a time with no zone in use, such as
    // a station of the Antarctic before its start, and tclsh keeps it.
    if (std.mem.eql(u8, name, "-00")) return name;
    if (name.len == 3 and (name[0] == '+' or name[0] == '-') and std.ascii.isDigit(name[1]) and std.ascii.isDigit(name[2])) {
        return std.fmt.allocPrint(a, "{s}00", .{name});
    }
    return name;
}

/// The zone `z` of TZif data with the names of `Names.tcl`: the names of
/// its types and of the rule of its footer.
fn tclNames(a: std.mem.Allocator, z: *Zone) !void {
    z.name = try tclName(a, z.name);
    if (z.dst) |*d| d.name = try tclName(a, d.name);
    const types = try a.dupe(Kind, z.types);
    for (types) |*t| t.name = try tclName(a, t.name);
    z.types = types;
}

/// The zone of TZif data `bytes` from the host `h`, with the names of
/// `h.names`.
fn hostTzif(a: std.mem.Allocator, h: Host, bytes: []const u8) !?*Zone {
    const z = try parseTzif(a, bytes) orelse return null;
    if (h.names == .tcl) try tclNames(a, z);
    return z;
}

fn parseName(s: []const u8, i: *usize) ?[]const u8 {
    const start = i.*;
    if (i.* < s.len and s[i.*] == '<') {
        const e = std.mem.indexOfScalarPos(u8, s, i.*, '>') orelse return null;
        i.* = e + 1;
        return s[start + 1 .. e];
    }
    while (i.* < s.len and std.ascii.isAlphabetic(s[i.*])) i.* += 1;
    if (i.* - start < 3) return null;
    return s[start..i.*];
}

/// A POSIX TZ string such as `EST5EDT` or `EST05:00EDT04:00,M3.2.0,M11.1.0`.
fn parsePosix(a: std.mem.Allocator, s: []const u8) !?*Zone {
    var i: usize = 0;
    const name = parseName(s, &i) orelse return null;
    const std_west = parseOffset(s, &i) orelse return null;
    const z = try a.create(Zone);
    z.* = .{ .name = name, .offset = -std_west };
    if (i >= s.len) return z;
    const dname = parseName(s, &i) orelse return null;
    var doff = z.offset + 3600;
    if (i < s.len and s[i] != ',') doff = -(parseOffset(s, &i) orelse return null);
    // With no rules, ProcessPosixTimeZone of clock.tcl takes the rules
    // of the EU for a zone 0 to 12 hours east, and else the ones of the
    // US.
    const east_hours = @divTrunc(-std_west, 3600);
    const std_hours: i64 = @intCast(@abs(@divTrunc(std_west, 3600)));
    var start: Rule = .{ .month = 3, .week = 2, .dow = 0, .time = 7200 };
    var end: Rule = .{ .month = 11, .week = 1, .dow = 0, .time = 7200 };
    if (east_hours >= 0 and east_hours <= 12) {
        start = .{ .month = 3, .week = 5, .dow = 0, .time = (if (std_hours > 2) 2 else std_hours + 1) * 3600 };
        end = .{ .month = 10, .week = 5, .dow = 0, .time = (if (std_hours > 2) 3 else std_hours + 2) * 3600 };
    }
    if (i < s.len) {
        if (s[i] != ',') return null;
        i += 1;
        start = parseRule(s, &i) orelse return null;
        if (i >= s.len or s[i] != ',') return null;
        i += 1;
        end = parseRule(s, &i) orelse return null;
        if (i != s.len) return null;
    }
    z.dst = .{ .name = dname, .offset = doff, .start = start, .end = end };
    return z;
}

fn parseTzif(a: std.mem.Allocator, b: []const u8) !?*Zone {
    if (b.len < 44 or !eql(b[0..4], "TZif")) return null;
    const rd = struct {
        fn u(x: []const u8) usize {
            return std.mem.readInt(u32, x[0..4], .big);
        }
    }.u;
    var p: usize = 0;
    var wide = false;
    if (b[4] >= '2') {
        // Skip the 32-bit block.
        const skip = rd(b[32..]) * 5 + rd(b[36..]) * 6 + rd(b[40..]) + rd(b[28..]) * 8 + rd(b[24..]) + rd(b[20..]);
        p = 44 + skip;
        if (p + 44 > b.len or !eql(b[p .. p + 4], "TZif")) return null;
        wide = true;
    }
    const isut = rd(b[p + 20 ..]);
    const isstd = rd(b[p + 24 ..]);
    const leap = rd(b[p + 28 ..]);
    const count = rd(b[p + 32 ..]);
    const ntypes = rd(b[p + 36 ..]);
    const chars = rd(b[p + 40 ..]);
    const w: usize = if (wide) 8 else 4;
    var q = p + 44;
    const need = count * w + count + ntypes * 6 + chars + leap * (w + 4) + isstd + isut;
    if (q + need > b.len or ntypes == 0) return null;
    const times = try a.alloc(i64, count);
    for (times, 0..) |*t, k| {
        t.* = if (wide) std.mem.readInt(i64, b[q + k * 8 ..][0..8], .big) else std.mem.readInt(i32, b[q + k * 4 ..][0..4], .big);
    }
    q += count * w;
    const kinds = try a.dupe(u8, b[q .. q + count]);
    for (kinds) |k| if (k >= ntypes) return null;
    q += count;
    const text = b[q + ntypes * 6 .. q + ntypes * 6 + chars];
    const types = try a.alloc(Kind, ntypes);
    for (types, 0..) |*t, k| {
        const e = b[q + k * 6 ..];
        const nat = e[5];
        if (nat >= text.len) return null;
        const stop = std.mem.indexOfScalarPos(u8, text, nat, 0) orelse text.len;
        t.* = .{ .offset = std.mem.readInt(i32, e[0..4], .big), .dst = e[4] != 0, .name = try a.dupe(u8, text[nat..stop]) };
    }
    q += ntypes * 6 + chars + leap * (w + 4) + isstd + isut;
    const z = try a.create(Zone);
    z.* = .{ .times = times, .kinds = kinds, .types = types, .name = types[0].name, .offset = types[0].offset };
    // The footer has the POSIX rule for later times.
    if (wide and q < b.len and b[q] == '\n') {
        const end = std.mem.indexOfScalarPos(u8, b, q + 1, '\n') orelse b.len;
        if (try parsePosix(a, try a.dupe(u8, b[q + 1 .. end]))) |f| {
            z.name = f.name;
            z.offset = f.offset;
            z.dst = f.dst;
        }
    }
    return z;
}

const utc_zone: Zone = .{ .name = "UTC" };

fn safeZoneName(s: []const u8) bool {
    if (s.len == 0 or s[0] == '/' or std.mem.indexOf(u8, s, "..") != null) return false;
    for (s) |c| {
        if (!(std.ascii.isAlphanumeric(c) or c == '_' or c == '+' or c == '-' or c == '/')) return false;
    }
    return true;
}

/// The key of the zone of the system in `State.zones`; no zone name has
/// a NUL.
const system_key = "\x00system";

pub fn zoneOf(it: *Interp, spec: []const u8) Error!*const Zone {
    if (spec.len == 0) return localZone(it);
    if (eql(spec, ":localtime")) return numericZone(it, try cZone(it));
    // Tcl 9.1 (clock.tcl, LoadZoneinfoFile): a name that is a path out of
    // the zone folder is not valid: `..`, a root, a drive, or a volume.
    if (it.tcl9()) {
        const name = if (spec[0] == ':') spec[1..] else spec;
        const unsafe = std.mem.indexOf(u8, name, "..") != null or (name.len > 0 and (name[0] == '/' or name[0] == '\\')) or std.mem.startsWith(u8, name, "zipfs:") or (name.len > 1 and name[1] == ':' and std.ascii.isAlphabetic(name[0]));
        if (unsafe) return it.failCode(try std.fmt.allocPrint(it.alloc(), "CLOCK badTimeZone :{s}", .{name}), "time zone \":{s}\" not valid", .{name});
    }
    return try findZone(it, spec) orelse it.failCode(try std.fmt.allocPrint(it.alloc(), "CLOCK badTimeZone {s}", .{spec}), "time zone \"{s}\" not found", .{spec});
}

/// The local zone: the zone of `env(TCL_TZ)` or `env(TZ)`, as tclsh
/// reads them, or the zone of the system. A value that names no zone
/// gives `:localtime`, as in tclsh.
fn localZone(it: *Interp) Error!*const Zone {
    for ([_][]const u8{ "::env(TCL_TZ)", "::env(TZ)" }) |name| {
        const v = (it.getVarQuiet(name) catch null) orelse continue;
        const spec = try it.str(v);
        if (spec.len == 0) continue;
        if (eql(spec, ":localtime")) break;
        if (try findZone(it, spec)) |z| return z;
        return numericZone(it, try cZone(it));
    }
    return systemZone(it);
}

/// The zone of `:localtime`: tclsh reads it through the C library, which
/// follows `TZ` of the environment, and UTC for a `TZ` that names no zone.
fn cZone(it: *Interp) Error!*const Zone {
    const v = (it.getVarQuiet("::env(TZ)") catch null) orelse return systemZone(it);
    const spec = try it.str(v);
    if (spec.len == 0 or eql(spec, ":localtime")) return &utc_zone;
    return try findZone(it, spec) orelse &utc_zone;
}

/// The zone of the system from `Host.local`, or UTC.
fn systemZone(it: *Interp) Error!*const Zone {
    if (it.clock.zones.get(system_key)) |z| return z;
    const a = it.alloc();
    const h = it.hosts.clock orelse return &utc_zone;
    const f = h.local orelse return &utc_zone;
    const bytes = f(h.ctx, a) orelse return &utc_zone;
    const made = try hostTzif(a, h, bytes) orelse return &utc_zone;
    try it.clock.zones.put(a, system_key, made);
    return made;
}

/// The local zone with offsets for `%Z`, as tclsh gives for
/// `:localtime`, cached by the address of the zone.
fn numericZone(it: *Interp, base: *const Zone) Error!*const Zone {
    var buf: [32]u8 = undefined;
    const key = std.fmt.bufPrint(&buf, "\x00numeric {x}", .{@intFromPtr(base)}) catch unreachable;
    if (it.clock.zones.get(key)) |z| return z;
    const a = it.alloc();
    const z = try a.create(Zone);
    z.* = base.*;
    z.numeric = true;
    try it.clock.zones.put(a, try a.dupe(u8, key), z);
    return z;
}

/// The zone of the TZif file `name` in a folder of the list
/// `::tcl::clock::ZoneinfoPaths`, or null. The script reads the file
/// with `file` and `open`, so it finds nothing in an interpreter
/// without those capabilities, and it stays inside the root folder.
fn pathZone(it: *Interp, name: []const u8) Error!?*Zone {
    if (try it.getVarQuiet("::tcl::clock::ZoneinfoPaths") == null) return null;
    const a = it.alloc();
    const script = try std.fmt.allocPrint(a, "apply {{{{n}} {{foreach d $::tcl::clock::ZoneinfoPaths {{set p [file join $d $n]; if {{[file isfile $p]}} {{set f [open $p rb]; set b [read $f]; close $f; return $b}}}}}}}} {{{s}}}", .{name});
    defer a.free(script);
    const v = it.eval(script) catch |e| switch (e) {
        error.OutOfMemory => return e,
        else => return null,
    };
    const bytes = try @import("more.zig").bytesOf(it, v);
    if (bytes.len == 0) return null;
    return try parseTzif(a, bytes);
}

/// The zone of a name other than the local zone, or null.
pub fn findZone(it: *Interp, spec: []const u8) Error!?*const Zone {
    const a = it.alloc();
    if (eql(spec, ":UTC") or eql(spec, "UTC") or eql(spec, ":GMT") or eql(spec, "GMT") or eql(spec, ":Etc/UTC")) {
        if (eql(spec, ":GMT") or eql(spec, "GMT")) {
            const g = try a.create(Zone);
            g.* = .{ .name = "GMT" };
            return g;
        }
        return &utc_zone;
    }
    if (it.clock.zones.get(spec)) |z| return z;
    var made: ?*Zone = null;
    if (spec[0] == '+' or spec[0] == '-') {
        var i: usize = 0;
        if (parseOffset(spec, &i)) |off| {
            if (i == spec.len) {
                const z = try a.create(Zone);
                z.* = .{ .offset = off, .name = try a.dupe(u8, spec) };
                made = z;
            }
        }
    } else if (spec[0] == ':') {
        const name = spec[1..];
        if (safeZoneName(name)) {
            if (it.hosts.clock) |h| if (h.zone) |f| {
                if (f(h.ctx, name, a)) |bytes| made = try hostTzif(a, h, bytes);
            };
            if (made == null) made = try pathZone(it, name);
        }
    } else {
        made = try parsePosix(a, try a.dupe(u8, spec));
        // A name with no colon, such as Europe/Paris, is the zone of
        // that name when it has no POSIX rule.
        if (made == null and safeZoneName(spec)) {
            if (it.hosts.clock) |h| if (h.zone) |f| {
                if (f(h.ctx, spec, a)) |bytes| made = try hostTzif(a, h, bytes);
            };
            if (made == null) made = try pathZone(it, spec);
        }
        // Tcl 9.1 takes the legacy zone names of the free scan for a name
        // that nothing else has (io-42). The zone folder goes first: CET,
        // EET, MET, and WET have a summer hour there.
        if (made == null and it.tcl9()) if (@import("clockfree.zig").legacyZone(spec)) |west| {
            const z = try a.create(Zone);
            // The table gives the minutes west of UTC.
            z.* = .{ .offset = -west * 60, .name = try a.dupe(u8, spec) };
            made = z;
        };
    }
    const z = made orelse return null;
    try it.clock.zones.put(a, try a.dupe(u8, spec), z);
    return z;
}
