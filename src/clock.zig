//! The optional `clock` command and the `msgcat` package (capability
//! `clock`).
//!
//! The time and the zone data come only from `Interp.hosts.clock`, a
//! callback of the embedder. The conversions are pure: a date is a
//! Julian day number plus seconds of the day, with the Julian calendar
//! before the change date of the locale. A zone is a fixed offset, a
//! POSIX TZ rule, or TZif data from the host.
//!
//! The local zone, for no `-timezone` and for `:localtime`, follows
//! tclsh: `env(TCL_TZ)`, then `env(TZ)`, when the array `env` has one
//! that names a zone, and else the zone of the system from
//! `Host.local`. With no `Host.local`, the zone of the system is UTC.
//! A name with no colon and no POSIX rule, such as `Europe/Paris`, is
//! the zone of that name, as in tclsh.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const interp = @import("interp/interp.zig");
const value = @import("value.zig");
const Value = value.Value;
const Interp = interp.Interp;
const Cmd = interp.Cmd;
const Error = interp.Error;
const timecmd = @import("timecmd.zig");

/// What the embedder gives to the `clock` capability.
pub const Host = struct {
    ctx: ?*anyopaque = null,
    /// Microseconds since 1970-01-01 UTC.
    now: *const fn (ctx: ?*anyopaque) i64,
    /// The TZif bytes of a zone name, or null. The name has only
    /// letters, digits, and `_ + - /`, and no `..`.
    zone: ?*const fn (ctx: ?*anyopaque, name: []const u8, a: std.mem.Allocator) ?[]const u8 = null,
    /// The TZif bytes of the zone of the system, such as
    /// `/etc/localtime`, or null for UTC.
    local: ?*const fn (ctx: ?*anyopaque, a: std.mem.Allocator) ?[]const u8 = null,
    /// The form of a numeric name of the zones of `zone` and `local`.
    names: Names = .data,
    /// The step of each time, in microseconds: 1 is the full precision,
    /// and 1000 makes `clock clicks`, `clock microseconds`, and `time`
    /// give multiples of 1 ms, so an untrusted script cannot time the
    /// host finely (ztcl#2556). The default is 1 on each build.
    precision: i64 = 1,
};

/// The form of a numeric zone name of the TZif data of a host, such as
/// `+04` of tzdata for Dubai.
pub const Names = enum {
    /// As the data names it (`+04`): tclsh with the zoneinfo of the
    /// system, as on Linux.
    data,
    /// With the minutes (`+0400`), as the zone data of the library of
    /// tclsh names it: tclsh on Windows. `-00` stays.
    tcl,
};

pub const State = struct {
    /// Locale name to (key to value).
    locales: std.StringHashMapUnmanaged(std.StringHashMapUnmanaged(Value)) = .empty,
    zones: std.StringHashMapUnmanaged(*Zone) = .empty,
    /// True once msgcat.tcl ran (`loadMsgcat`).
    msgcat: bool = false,
    /// True once the first `clock` set `::tcl::clock::ZoneinfoPaths`.
    zoneinfo_paths: bool = false,
    /// The time of one run, in µs, that `timerate -calibrate` measured.
    /// A later `timerate` with no `-overhead` takes it from each run.
    timerate_overhead: f64 = 0,
    /// The settings of `::tcl::unsupported::clock::configure` of Tcl 9.1:
    /// the default of `-validate`, the range of a valid year, and the
    /// century of a year of two digits below `century_switch`.
    validate: bool = true,
    min_year: i64 = std.math.minInt(i32),
    max_year: i64 = std.math.maxInt(i32),
    year_century: i64 = 2000,
    century_switch: i64 = 38,
    setup_tz: []const u8 = "",
};

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

// ---- Calendar ----

const epoch_jd: i64 = 2440588;

const Date = struct {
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
fn toJd(y: i64, m: i64, d: i64, change: i64) i64 {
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
fn ydayToJd(y: i64, yday: i64, change: i64) i64 {
    const g = gregorianToJd(y, 1, 1) + yday - 1;
    if (g >= change) return g;
    return julianToJd(y, 1, 1) + yday - 1;
}

fn isLeap(y: i64, gregorian: bool) bool {
    if (!gregorian) return @mod(y, 4) == 0;
    return @mod(y, 4) == 0 and (@mod(y, 100) != 0 or @mod(y, 400) == 0);
}

fn fromJd(jd: i64, change: i64) Date {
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
const field_max: i64 = @divTrunc(date_max, 366 * 86400);

fn tooLarge(it: *Interp) Error {
    return it.failCode(if (it.tcl9()) "CLOCK dateTooLarge" else "CLOCK integervalueTooLarge", "integer value too large to represent", .{});
}

/// `t` as a time whose date the calendar can compute.
fn datable(it: *Interp, t: i128) Error!i64 {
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

const Here = struct { offset: i64, name: []const u8, dst: bool, numeric: bool = false };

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

fn at(z: *const Zone, t: i64) Here {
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

/// The UTC time of a local time. In a gap or overlap the earlier offset
/// that gives the same local time wins.
fn localToUtc(z: *const Zone, local: i64) i64 {
    const first = at(z, local - 86400).offset;
    const second = at(z, local + 86400).offset;
    const a = local - first;
    if (at(z, a).offset == first) return a;
    const b = local - second;
    if (at(z, b).offset == second) return b;
    return a;
}

/// The UTC time of `local`, a time of the local zone as `clock scan`
/// reads one, as mktime gives it to tclZipfs.c. Null with no zone.
pub fn localSeconds(it: *Interp, local: i64) ?i64 {
    const z = localZone(it) catch return null;
    return localToUtc(z, local);
}

fn parseOffset(s: []const u8, i: *usize) ?i64 {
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
        if (i.* == from or (kind == 'J' and (v < 1 or v > 365)) or (kind == 'n' and v > 365)) return null;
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
        // No month, week, or day is above the days of a year.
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

fn zoneOf(it: *Interp, spec: []const u8) Error!*const Zone {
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
fn findZone(it: *Interp, spec: []const u8) Error!?*const Zone {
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

// ---- msgcat and locales ----

/// The msgcat package in Tcl.
const msgcat_script = @embedFile("msgcat.tcl");
/// The exported commands of msgcat.tcl.
const msgcat_exports = [_][]const u8{ "mc", "mcexists", "mcflmset", "mcflset", "mcload", "mclocale", "mcloadedlocales", "mcmax", "mcmset", "mcpackageconfig", "mcpackagelocale", "mcpreferences", "mcset", "mcunknown", "mcforgetpackage", "mcn", "mcpackagenamespaceget", "mcutil" };
/// How many names at the end of `msgcat_exports` are only in msgcat
/// 1.7 (Tcl 9.x): mcn, mcpackagenamespaceget, and mcutil.
const msgcat_new = 3;
const msgcat_base = msgcat_exports.len - msgcat_new;
const msgcat_exports_text = blk: {
    var t: []const u8 = "";
    for (msgcat_exports[0..msgcat_base]) |n| t = t ++ " " ++ n;
    break :blk t;
};
const msgcat_new_text = blk: {
    var t: []const u8 = "";
    for (msgcat_exports[msgcat_base..]) |n| t = t ++ " " ++ n;
    break :blk t;
};

/// Makes the stubs and the export list of msgcat follow the release of
/// `it`: the three commands of msgcat 1.7 exist only in Tcl 9.x, as in
/// tclsh. It does nothing before the stubs exist or after msgcat.tcl ran.
pub fn msgcatSync(it: *Interp) std.mem.Allocator.Error!void {
    try configureSync(it);
    if (it.clock.msgcat) return;
    if (it.commands.get("msgcat::mc") == null) return;
    if (it.tcl9()) {
        var added = false;
        inline for (msgcat_exports[msgcat_base..]) |n| {
            if (it.commands.get("msgcat::" ++ n) == null) {
                try it.register("msgcat::" ++ n, msgcatStub(n));
                added = true;
            }
        }
        if (added) _ = it.eval("namespace eval ::msgcat {namespace export" ++ msgcat_new_text ++ "}") catch {};
    } else {
        var removed = false;
        inline for (msgcat_exports[msgcat_base..]) |n| {
            if (it.commands.get("msgcat::" ++ n)) |c| {
                if (c.impl == .native and c.impl.native == msgcatStub(n)) {
                    _ = it.commands.remove("msgcat::" ++ n);
                    it.epoch += 1;
                    removed = true;
                }
            }
        }
        if (removed) _ = it.eval("namespace eval ::msgcat {namespace export -clear" ++ msgcat_exports_text ++ "}") catch {};
    }
}

/// The stub of the command `::msgcat::NAME` until msgcat.tcl runs: it
/// runs the script, then the proc of the script with the same words.
fn msgcatStub(comptime name: []const u8) interp.NativeFn {
    return struct {
        fn f(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
            try loadMsgcat(it);
            const full = "::msgcat::" ++ name;
            const c = it.findCommand(full) orelse return it.fail("invalid command name \"{s}\"", .{full});
            if (c.impl == .native and c.impl.native == &f) return it.fail("msgcat did not load", .{});
            // The words as the caller gave them, so the proc names itself
            // as Tcl does, unless the first word now names another command.
            var words = argv;
            if (it.findCommand(try it.str(argv[0])) != c) {
                const w = try it.alloc().dupe(Value, argv);
                w[0] = .{ .str = full };
                words = w;
            }
            // The call of the stub counted one unit for this command.
            it.compute_limit +|= 1;
            return it.callWords(words);
        }
    }.f;
}

/// Runs msgcat.tcl at the level #0, with no compute limit, as the setup
/// of a capability: the compute units of a script stay the same as
/// with the script at the start. A command of msgcat that a script
/// defined before keeps its own definition.
fn loadMsgcat(it: *Interp) Error!void {
    if (it.clock.msgcat) return;
    it.clock.msgcat = true;
    errdefer it.clock.msgcat = false;
    var own: [msgcat_exports.len]?*interp.Command = @splat(null);
    inline for (msgcat_exports, 0..) |n, i| {
        if (it.commands.get("msgcat::" ++ n)) |c| {
            if (!(c.impl == .native and c.impl.native == msgcatStub(n))) own[i] = c;
        }
    }
    const left = it.compute_limit;
    const mark = it.meter_mark;
    it.compute_limit = std.math.maxInt(u64);
    it.meter_mark = it.compute_limit;
    defer {
        it.compute_limit = left;
        it.meter_mark = mark;
    }
    _ = try @import("cmds.zig").uplevel(it, &.{ .{ .str = "uplevel" }, .{ .str = "#0" }, .{ .str = msgcat_script } }, null);
    inline for (msgcat_exports, 0..) |n, i| if (own[i]) |c| try it.commands.put(it.alloc(), "msgcat::" ++ n, c);
}

const root_keys = [_]struct { []const u8, []const u8 }{
    .{ "DAYS_OF_WEEK_ABBREV", "Sun Mon Tue Wed Thu Fri Sat" },
    .{ "DAYS_OF_WEEK_FULL", "Sunday Monday Tuesday Wednesday Thursday Friday Saturday" },
    .{ "MONTHS_ABBREV", "Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec" },
    .{ "MONTHS_FULL", "January February March April May June July August September October November December" },
    .{ "AM", "am" },
    .{ "PM", "pm" },
    .{ "BCE", "B.C.E." },
    .{ "CE", "C.E." },
    .{ "DATE_FORMAT", "%m/%d/%Y" },
    .{ "TIME_FORMAT", "%H:%M:%S" },
    .{ "TIME_FORMAT_12", "%I:%M:%S %P" },
    .{ "DATE_TIME_FORMAT", "%a %b %e %H:%M:%S %Y" },
    .{ "LOCALE_YEAR_FORMAT", "%EC%Ey" },
    .{ "GREGORIAN_CHANGE_DATE", "2299161" },
};

const Builtin = struct { []const u8, []const u8, []const u8 };

/// The data of the locales de and ja (msgs/de.msg, msgs/ja.msg of Tcl).
const builtin_msgs = [_]Builtin{
    .{ "de", "DAYS_OF_WEEK_ABBREV", "So Mo Di Mi Do Fr Sa" },
    .{ "de", "DAYS_OF_WEEK_FULL", "Sonntag Montag Dienstag Mittwoch Donnerstag Freitag Samstag" },
    .{ "de", "MONTHS_ABBREV", "Jan Feb Mrz Apr Mai Jun Jul Aug Sep Okt Nov Dez" },
    .{ "de", "MONTHS_FULL", "Januar Februar M\u{e4}rz April Mai Juni Juli August September Oktober November Dezember" },
    .{ "de", "BCE", "v. Chr." },
    .{ "de", "CE", "n. Chr." },
    .{ "de", "AM", "vorm." },
    .{ "de", "PM", "nachm." },
    .{ "de", "DATE_FORMAT", "%d.%m.%Y" },
    .{ "de", "TIME_FORMAT", "%H:%M:%S" },
    .{ "de", "DATE_TIME_FORMAT", "%d.%m.%Y %H:%M:%S %z" },
    .{ "de_de", "GREGORIAN_CHANGE_DATE", "2342032" },
    .{ "ja", "DAYS_OF_WEEK_ABBREV", "\u{65e5} \u{6708} \u{706b} \u{6c34} \u{6728} \u{91d1} \u{571f}" },
    .{ "ja", "DAYS_OF_WEEK_FULL", "\u{65e5}\u{66dc}\u{65e5} \u{6708}\u{66dc}\u{65e5} \u{706b}\u{66dc}\u{65e5} \u{6c34}\u{66dc}\u{65e5} \u{6728}\u{66dc}\u{65e5} \u{91d1}\u{66dc}\u{65e5} \u{571f}\u{66dc}\u{65e5}" },
    .{ "ja", "MONTHS_FULL", "1\u{6708} 2\u{6708} 3\u{6708} 4\u{6708} 5\u{6708} 6\u{6708} 7\u{6708} 8\u{6708} 9\u{6708} 10\u{6708} 11\u{6708} 12\u{6708}" },
    .{ "ja", "BCE", "\u{7d00}\u{5143}\u{524d}" },
    .{ "ja", "CE", "\u{897f}\u{66a6}" },
    .{ "ja", "AM", "\u{5348}\u{524d}" },
    .{ "ja", "PM", "\u{5348}\u{5f8c}" },
    .{ "ja", "DATE_FORMAT", "%Y/%m/%d" },
    .{ "ja", "TIME_FORMAT", "%k:%M:%S" },
    .{ "ja", "TIME_FORMAT_12", "%P %I:%M:%S" },
    .{ "ja", "DATE_TIME_FORMAT", "%Y/%m/%d %k:%M:%S %z" },
    .{ "ja", "LOCALE_DATE_FORMAT", "%EY\u{5e74}%m\u{6708}%d\u{65e5}" },
    .{ "ja", "LOCALE_TIME_FORMAT", "%H\u{6642}%M\u{5206}%S\u{79d2}" },
    .{ "ja", "LOCALE_DATE_TIME_FORMAT", "%EY\u{5e74}%m\u{6708}%d\u{65e5} (%a) %H\u{6642}%M\u{5206}%S\u{79d2} %z" },
    .{ "ja", "LOCALE_ERAS", "{-9223372036854775808 \u{897f}\u{66a6} 0} {-3061011600 \u{660e}\u{6cbb} 1867} {-1812186000 \u{5927}\u{6b63} 1911} {-1357635600 \u{662d}\u{548c} 1925} {600220800 \u{5e73}\u{6210} 1988} {1556668800 \u{4ee4}\u{548c} 2018}" },
};

fn lookupIn(it: *Interp, locale: []const u8, key: []const u8) ?Value {
    var name = locale;
    while (true) {
        if (it.clock.locales.get(name)) |m| {
            if (m.get(key)) |v| return v;
        }
        for (builtin_msgs) |b| {
            if (eql(b[0], name) and eql(b[1], key)) return .{ .str = b[2] };
        }
        if (name.len == 0) break;
        name = if (std.mem.lastIndexOfScalar(u8, name, '_')) |k| name[0..k] else "";
    }
    return null;
}

fn msg(it: *Interp, locale: []const u8, key: []const u8) Value {
    if (lookupIn(it, locale, key)) |v| return v;
    // English differs from the root in these keys.
    if (std.mem.startsWith(u8, locale, "en")) {
        if (eql(key, "AM")) return .{ .str = "AM" };
        if (eql(key, "PM")) return .{ .str = "PM" };
        if (eql(key, "BCE")) return .{ .str = "BC" };
        if (eql(key, "CE")) return .{ .str = "AD" };
        if (eql(key, "GREGORIAN_CHANGE_DATE")) return .{ .str = "2361222" };
    }
    if (eql(key, "AM") or eql(key, "PM")) return .{ .str = if (eql(key, "AM")) "AM" else "PM" };
    for (root_keys) |k| if (eql(k[0], key)) return .{ .str = k[1] };
    if (eql(key, "LOCALE_DATE_FORMAT")) return msg(it, locale, "DATE_FORMAT");
    if (eql(key, "LOCALE_TIME_FORMAT")) return msg(it, locale, "TIME_FORMAT");
    if (eql(key, "LOCALE_DATE_TIME_FORMAT")) return msg(it, locale, "DATE_TIME_FORMAT");
    return Value.empty;
}

fn changeDate(it: *Interp, locale: []const u8) i64 {
    return msg(it, locale, "GREGORIAN_CHANGE_DATE").asInt() orelse 2299161;
}

fn setMsg(it: *Interp, locale: []const u8, key: Value, v: Value) Error!void {
    const a = it.alloc();
    const lo = try std.ascii.allocLowerString(a, locale);
    const gop = try it.clock.locales.getOrPut(a, lo);
    if (!gop.found_existing) gop.value_ptr.* = .empty;
    try gop.value_ptr.put(a, try a.dupe(u8, try it.str(key)), v);
}

/// `::tcl::clock::ClearCaches`: the zone data has no cache here. It
/// drops the formats of the system locale of Windows, so the next
/// `-locale system` reads the registry again (clock-31.1).
fn cmdClearCaches(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 1) return it.wrongArgs("::tcl::clock::ClearCaches");
    var gone: std.ArrayList([]const u8) = .empty;
    var keys = it.clock.locales.keyIterator();
    while (keys.next()) |k| if (std.mem.endsWith(u8, k.*, windows_suffix)) try gone.append(it.alloc(), k.*);
    for (gone.items) |k| _ = it.clock.locales.remove(k);
    return Value.empty;
}

/// `::tcl::clock::_hasRegistry`: true on Windows, as clock.tcl of Tcl
/// gives it. A script can replace it, as clock.test does.
fn cmdHasRegistry(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 1) return it.wrongArgs("::tcl::clock::_hasRegistry");
    const os = it.getVarOpt("::tcl_platform(os)") catch null;
    const yes = if (os) |v| eql(try it.str(v), "Windows NT") else false;
    return .{ .str = if (yes) "1" else "0" };
}

/// The name of the system locale of Windows ends with this, after the
/// current locale, as in clock.tcl of Tcl (GetSystemLocale).
const windows_suffix = "_windows";

/// The locale of `-locale system`. On Windows it is the current locale
/// with the date and time formats of the Control Panel, from the
/// registry: `LoadWindowsDateTimeFormats` of clock.tcl. Elsewhere it is
/// the current locale.
fn systemLocale(it: *Interp) Error![]const u8 {
    const a = it.alloc();
    var cur: []const u8 = "c";
    if (it.clock.msgcat) {
        const r = try it.callWords(&.{.{ .str = "::msgcat::mclocale" }});
        cur = try std.ascii.allocLowerString(a, try it.str(r));
    }
    if (comptime builtin.os.tag != .windows) return cur;
    const name = try std.mem.concat(a, u8, &.{ cur, windows_suffix });
    if (it.clock.locales.contains(name)) return name;
    // The entry marks the locale as read, also when the registry has no
    // formats. A read that stops (no memory, a limit) leaves no entry, so
    // the next use reads again.
    try it.clock.locales.put(a, name, .empty);
    errdefer _ = it.clock.locales.remove(name);
    const has = it.callWords(&.{.{ .str = "::tcl::clock::_hasRegistry" }}) catch |e| {
        if (e != error.TclError or it.uncatchable()) return e;
        return name;
    };
    if (!(try @import("expr.zig").truthy(it, has))) return name;
    const date_map = [_][2][]const u8{ .{ "dddd", "%A" }, .{ "ddd", "%a" }, .{ "dd", "%d" }, .{ "d", "%e" }, .{ "MMMM", "%B" }, .{ "MMM", "%b" }, .{ "MM", "%m" }, .{ "M", "%N" }, .{ "yyyy", "%Y" }, .{ "yy", "%y" }, .{ "y", "%y" }, .{ "gg", "" } };
    const time_map = [_][2][]const u8{ .{ "HH", "%H" }, .{ "H", "%k" }, .{ "hh", "%I" }, .{ "h", "%l" }, .{ "mm", "%M" }, .{ "m", "%M" }, .{ "ss", "%S" }, .{ "s", "%S" }, .{ "tt", "%p" }, .{ "t", "%p" } };
    const date = try windowsFormat(it, "sShortDate", &date_map);
    const ldate = try windowsFormat(it, "sLongDate", &date_map);
    const time = try windowsFormat(it, "sTimeFormat", &time_map);
    if (date) |f| try setMsg(it, name, .{ .str = "DATE_FORMAT" }, .{ .str = f });
    if (ldate) |f| try setMsg(it, name, .{ .str = "LOCALE_DATE_FORMAT" }, .{ .str = f });
    if (time) |f| try setMsg(it, name, .{ .str = "TIME_FORMAT" }, .{ .str = f });
    if (date != null and time != null) try setMsg(it, name, .{ .str = "DATE_TIME_FORMAT" }, .{ .str = try std.mem.concat(a, u8, &.{ date.?, " ", time.? }) });
    if (ldate != null and time != null) try setMsg(it, name, .{ .str = "LOCALE_DATE_TIME_FORMAT" }, .{ .str = try std.mem.concat(a, u8, &.{ ldate.?, " ", time.? }) });
    return name;
}

/// A format of the Control Panel in the form of `clock format`: each
/// group of letters outside quotes maps to a field, and a quoted run
/// keeps its text with the quotes, as clock.tcl converts it. Null when
/// the registry has no such value.
fn windowsFormat(it: *Interp, value_name: []const u8, map: []const [2][]const u8) Error!?[]const u8 {
    const a = it.alloc();
    // The command `registry` of the namespace ::tcl::clock, or the global one.
    const r = it.evalWords(&.{ .{ .str = "namespace" }, .{ .str = "eval" }, .{ .str = "::tcl::clock" }, .{ .str = try std.fmt.allocPrint(a, "registry get {{HKEY_CURRENT_USER\\Control Panel\\International}} {s}", .{value_name}) } }) catch |e| {
        // No such value is no format. No memory and a limit go on.
        if (e != error.TclError or it.uncatchable()) return e;
        return null;
    };
    const text = try it.str(r);
    var out: std.ArrayList(u8) = .empty;
    var quote: []const u8 = "";
    var pieces = std.mem.splitScalar(u8, text, '\'');
    while (pieces.next()) |unquoted| {
        const quoted = pieces.next() orelse "";
        try out.appendSlice(a, quote);
        var i: usize = 0;
        outer: while (i < unquoted.len) {
            for (map) |m| {
                if (std.mem.startsWith(u8, unquoted[i..], m[0])) {
                    try out.appendSlice(a, m[1]);
                    i += m[0].len;
                    continue :outer;
                }
            }
            try out.append(a, unquoted[i]);
            i += 1;
        }
        quote = if (quoted.len == 0) "'" else quoted;
    }
    return out.items;
}

/// `::tcl::clock::SetMsg locale src translation`: the store of the
/// clock formats. The `mcset` of msgcat.tcl calls it for the namespace
/// `::tcl::clock`.
fn cmdSetMsg(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 4) return it.wrongArgs("::tcl::clock::SetMsg locale src translation");
    try setMsg(it, try it.str(argv[1]), argv[2], argv[3]);
    return argv[3];
}

// ---- format ----

fn pad(a: std.mem.Allocator, out: *std.ArrayList(u8), n: i64, width: usize, fill: u8) !void {
    var buf: [32]u8 = undefined;
    const t = std.fmt.bufPrint(&buf, "{d}", .{@abs(n)}) catch unreachable;
    if (n < 0) try out.append(a, '-');
    if (t.len < width) try out.appendNTimes(a, fill, width - t.len);
    try out.appendSlice(a, t);
}

fn numeral(it: *Interp, locale: []const u8, n: i64) Error!Value {
    const l = try it.list(msg(it, locale, "LOCALE_NUMERALS"));
    if (n >= 0 and n < l.len) return l[@intCast(n)];
    return .{ .int = n };
}

const Era = struct { name: []const u8, offset: i64 };

fn eraOf(it: *Interp, locale: []const u8, local: i64) Error!?Era {
    const l = try it.list(msg(it, locale, "LOCALE_ERAS"));
    var best: ?Era = null;
    for (l) |e| {
        const f = try it.list(e);
        if (f.len < 3) continue;
        if ((f[0].asInt() orelse continue) > local) break;
        best = .{ .name = try it.str(f[1]), .offset = f[2].asInt() orelse 0 };
    }
    return best;
}

/// An offset as `+hhmm`, or `+hhmmss` with seconds.
fn offsetInto(a: std.mem.Allocator, out: *std.ArrayList(u8), o: i64) !void {
    try out.append(a, if (o < 0) '-' else '+');
    const m = @abs(o);
    try pad(a, out, @intCast(m / 3600), 2, '0');
    try pad(a, out, @intCast(m % 3600 / 60), 2, '0');
    if (m % 60 != 0) try pad(a, out, @intCast(m % 60), 2, '0');
}

const Ctx = struct { d: Date, secs: i64, local: i64, here: Here, locale: []const u8 };

fn listItem(it: *Interp, v: Value, k: i64) Error![]const u8 {
    const l = try it.list(v);
    if (k < 0 or k >= l.len) return "";
    return it.str(l[@intCast(k)]);
}

fn formatInto(it: *Interp, out: *std.ArrayList(u8), f: []const u8, c: *const Ctx, depth: u32) Error!void {
    const a = it.alloc();
    if (depth > 8) return;
    const d = c.d;
    const tod = @mod(c.local, 86400);
    const hour = @divFloor(tod, 3600);
    const minute = @divFloor(@mod(tod, 3600), 60);
    const sec = @mod(tod, 60);
    const h12 = if (@mod(hour, 12) == 0) 12 else @mod(hour, 12);
    // A year before 1 CE prints as a positive year of the BCE era.
    const yr = if (d.year <= 0) 1 - d.year else d.year;
    const iso_yr = if (d.iso_year <= 0) 1 - d.iso_year else d.iso_year;
    const L = c.locale;
    var i: usize = 0;
    while (i < f.len) : (i += 1) {
        if (f[i] != '%' or i + 1 >= f.len) {
            try out.append(a, f[i]);
            continue;
        }
        i += 1;
        var conv = f[i];
        var mod: u8 = 0;
        if ((conv == 'E' or conv == 'O') and i + 1 < f.len) {
            mod = conv;
            i += 1;
            conv = f[i];
        }
        if (mod == 'O') {
            const n: ?i64 = switch (conv) {
                'd', 'e' => d.day,
                'H', 'k' => hour,
                'I', 'l' => h12,
                'm' => d.month,
                'M' => minute,
                'S' => sec,
                'u' => if (d.wday == 0) 7 else d.wday,
                'w' => d.wday,
                'y' => @mod(yr, 100),
                else => null,
            };
            if (n) |x| {
                try out.appendSlice(a, try it.str(try numeral(it, L, x)));
                continue;
            }
            try out.appendSlice(a, f[i - 2 .. i + 1]);
            continue;
        }
        if (mod == 'E') {
            switch (conv) {
                'c' => try formatInto(it, out, try it.str(msg(it, L, "LOCALE_DATE_TIME_FORMAT")), c, depth + 1),
                'x' => try formatInto(it, out, try it.str(msg(it, L, "LOCALE_DATE_FORMAT")), c, depth + 1),
                'X' => try formatInto(it, out, try it.str(msg(it, L, "LOCALE_TIME_FORMAT")), c, depth + 1),
                'E' => try out.appendSlice(a, try it.str(msg(it, L, if (d.year <= 0) "BCE" else "CE"))),
                // Tcl 9.1: the seconds of the local time.
                's' => if (it.tcl9()) try pad(a, out, c.local, 1, '0') else try out.appendSlice(a, "%Es"),
                // Tcl 9.1: the Julian date with the part of the day, from
                // midnight (calendar) or from noon (astronomical).
                'J' => try julianDate(a, out, d.jd *| 86400 +| @mod(c.local, 86400)),
                'j' => try julianDate(a, out, d.jd *| 86400 +| @mod(c.local, 86400) -| 43200),
                'C' => {
                    if (try eraOf(it, L, c.local)) |e| {
                        try out.appendSlice(a, e.name);
                    } else try pad(a, out, @divFloor(yr, 100), 2, '0');
                },
                'y' => {
                    if (try eraOf(it, L, c.local)) |e| {
                        // clock.tcl FormatClock (8.6.16): a year of the era
                        // from 0 to 99 gets two digits, other years stay plain.
                        const n = yr - e.offset;
                        const nv = try numeral(it, L, n);
                        if (nv == .int and n >= 0 and n < 100) try pad(a, out, n, 2, '0') else try out.appendSlice(a, try it.str(nv));
                    } else try pad(a, out, @mod(yr, 100), 2, '0');
                },
                'Y' => {
                    if (try eraOf(it, L, c.local) != null) {
                        try formatInto(it, out, try it.str(msg(it, L, "LOCALE_YEAR_FORMAT")), c, depth + 1);
                    } else try pad(a, out, yr, 4, '0');
                },
                else => try out.appendSlice(a, f[i - 2 .. i + 1]),
            }
            continue;
        }
        switch (conv) {
            '%' => try out.append(a, '%'),
            'a' => try out.appendSlice(a, try listItem(it, msg(it, L, "DAYS_OF_WEEK_ABBREV"), d.wday)),
            'A' => try out.appendSlice(a, try listItem(it, msg(it, L, "DAYS_OF_WEEK_FULL"), d.wday)),
            'b', 'h' => try out.appendSlice(a, try listItem(it, msg(it, L, "MONTHS_ABBREV"), d.month - 1)),
            'B' => try out.appendSlice(a, try listItem(it, msg(it, L, "MONTHS_FULL"), d.month - 1)),
            'c' => try formatInto(it, out, try it.str(msg(it, L, "DATE_TIME_FORMAT")), c, depth + 1),
            'C' => try pad(a, out, @divFloor(yr, 100), 2, '0'),
            'd' => try pad(a, out, d.day, 2, '0'),
            'D' => try formatInto(it, out, "%m/%d/%Y", c, depth + 1),
            'e' => try pad(a, out, d.day, 2, ' '),
            'g' => try pad(a, out, @mod(iso_yr, 100), 2, '0'),
            'G' => try pad(a, out, iso_yr, 4, '0'),
            'H' => try pad(a, out, hour, 2, '0'),
            'I' => try pad(a, out, h12, 2, '0'),
            'j' => try pad(a, out, d.yday, 3, '0'),
            // Tcl 9.1 gives seven places, with the sign in them.
            'J' => if (it.tcl9()) {
                if (d.jd < 0) {
                    try out.append(a, '-');
                    try pad(a, out, -d.jd, 6, '0');
                } else try pad(a, out, d.jd, 7, '0');
            } else try pad(a, out, d.jd, 1, '0'),
            'Q' => try starDate(a, out, d, c.local),
            'k' => try pad(a, out, hour, 2, ' '),
            'l' => try pad(a, out, h12, 2, ' '),
            'm' => try pad(a, out, d.month, 2, '0'),
            'M' => try pad(a, out, minute, 2, '0'),
            'n' => try out.append(a, '\n'),
            'N' => try pad(a, out, d.month, 2, ' '),
            'p' => try out.appendSlice(a, try it.str(msg(it, L, if (hour < 12) "AM" else "PM"))),
            'P' => {
                const s = try it.str(msg(it, L, if (hour < 12) "AM" else "PM"));
                try out.appendSlice(a, try std.ascii.allocLowerString(a, s));
            },
            'r' => try formatInto(it, out, try it.str(msg(it, L, "TIME_FORMAT_12")), c, depth + 1),
            'R' => try formatInto(it, out, "%H:%M", c, depth + 1),
            's' => try pad(a, out, c.secs, 1, '0'),
            'S' => try pad(a, out, sec, 2, '0'),
            't' => try out.append(a, '\t'),
            'T' => try formatInto(it, out, "%H:%M:%S", c, depth + 1),
            'u' => try pad(a, out, if (d.wday == 0) 7 else d.wday, 1, '0'),
            'U' => try pad(a, out, @divFloor(d.yday + 6 - d.wday, 7), 2, '0'),
            'V' => try pad(a, out, d.iso_week, 2, '0'),
            'w' => try pad(a, out, d.wday, 1, '0'),
            'W' => try pad(a, out, @divFloor(d.yday + 6 - @mod(d.wday + 6, 7), 7), 2, '0'),
            'x' => try formatInto(it, out, try it.str(msg(it, L, "DATE_FORMAT")), c, depth + 1),
            'X' => try formatInto(it, out, try it.str(msg(it, L, "TIME_FORMAT")), c, depth + 1),
            'y' => try pad(a, out, @mod(yr, 100), 2, '0'),
            'Y' => try pad(a, out, yr, 4, '0'),
            'z' => try offsetInto(a, out, c.here.offset),
            'Z' => if (c.here.numeric) try offsetInto(a, out, c.here.offset) else try out.appendSlice(a, c.here.name),
            '+' => try formatInto(it, out, "%a %b %e %H:%M:%S %Z %Y", c, depth + 1),
            else => try out.appendSlice(a, f[i - 1 .. i + 1]),
        }
    }
}

const Opts = struct {
    format: ?[]const u8 = null,
    zone: []const u8 = "",
    locale: []const u8 = "c",
    base: ?i64 = null,
    /// `-validate` of `clock scan` in Tcl 9.1: on by default.
    validate: bool = true,
};

fn seconds(it: *Interp, v: Value) Error!i64 {
    if (v == .int) return v.int;
    const t = try it.str(v);
    // An integer out of 64 bits, such as 0x8000000000000000, is too
    // large, as Tcl_GetWideIntFromObj gives it.
    if (value.parseIntStrict(t)) |n| return n;
    if (@import("bigint.zig").isIntegerText(t)) {
        // Tcl 9.1 names the word in the code of the error.
        if (it.tcl9()) return it.failCode(try codeWord(it, "CLOCK badOption", t), "integer value too large to represent", .{});
        return it.failCode("ARITH IOVERFLOW {integer value too large to represent}", "integer value too large to represent", .{});
    }
    // Tcl 9.1 (clock.n): `now` is the current time, and another word is
    // an error of the option.
    if (it.tcl9()) {
        if (eql(t, "now")) return @divFloor(try nowMicros(it), 1_000_000);
        if (v.asInt()) |n| return n;
        return it.failCode(try codeWord(it, "CLOCK badOption", t), "bad seconds \"{s}\": must be now or integer", .{t});
    }
    return v.asInt() orelse it.failCode("TCL VALUE INTEGER", "expected integer but got {s}", .{try it.gotText(v)});
}

fn parseOpts(it: *Interp, args: []const Value, usage: []const u8, allow_format: bool, allow_base: bool) Error!Opts {
    var o: Opts = .{ .validate = it.clock.validate };
    year_century = it.clock.year_century;
    century_switch = it.clock.century_switch;
    var gmt = false;
    var zone_given = false;
    if (args.len % 2 != 0) return it.failCode("CLOCK wrongNumArgs", "wrong # args: should be \"{s}\"", .{usage});
    var i: usize = 0;
    // Tcl 9.1 refuses an option given twice.
    var seen: [7]bool = @splat(false);
    // With no -locale, the locale is `current`: the one of msgcat.
    if (it.clock.msgcat) {
        const r = try it.callWords(&.{.{ .str = "::msgcat::mclocale" }});
        o.locale = try std.ascii.allocLowerString(it.alloc(), try it.str(r));
    }
    while (i < args.len) : (i += 2) {
        const w = try it.str(args[i]);
        const v = args[i + 1];
        if (it.tcl9() and w.len > 1) {
            const names = [_][]const u8{ "-format", "-gmt", "-locale", "-timezone", "-base", "-validate", "" };
            for (names[0..6], 0..) |n, k| if (std.mem.startsWith(u8, n, w)) {
                if (seen[k]) return it.failCode(try codeWord(it, "CLOCK badOption", w), "bad option \"{s}\": doubly present", .{w});
                seen[k] = true;
                break;
            };
        }
        if (allow_format and w.len > 1 and std.mem.startsWith(u8, "-format", w)) {
            o.format = try it.str(v);
        } else if (w.len > 1 and std.mem.startsWith(u8, "-gmt", w)) {
            gmt = try @import("expr.zig").truthy(it, v);
        } else if (w.len > 1 and std.mem.startsWith(u8, "-locale", w)) {
            o.locale = try std.ascii.allocLowerString(it.alloc(), try it.str(v));
            // `current` names the locale of msgcat at the time of the call
            // (clock.tcl EnterLocale: mcpackagelocale preferences, first entry).
            if (eql(o.locale, "current") and it.clock.msgcat) {
                const r = try it.callWords(&.{.{ .str = "::msgcat::mclocale" }});
                o.locale = try std.ascii.allocLowerString(it.alloc(), try it.str(r));
            }
            // `system` on Windows has the formats of the Control Panel.
            if (eql(o.locale, "system") and builtin.os.tag == .windows) o.locale = try systemLocale(it);
        } else if (w.len > 1 and std.mem.startsWith(u8, "-timezone", w)) {
            o.zone = try it.str(v);
            zone_given = true;
        } else if (allow_base and w.len > 1 and std.mem.startsWith(u8, "-base", w)) {
            o.base = try seconds(it, v);
        } else if (allow_base and it.tcl9() and w.len > 1 and std.mem.startsWith(u8, "-validate", w)) {
            o.validate = try @import("expr.zig").truthy(it, v);
        } else {
            if (it.tcl9()) {
                const list: []const u8 = if (allow_base) "-base, -format, -gmt, -locale, -timezone or -validate" else if (allow_format) "-format, -gmt, -locale, or -timezone" else "-gmt, -locale, or -timezone";
                return it.failCode(try codeWord(it, "CLOCK badOption", w), "bad option \"{s}\": must be {s}", .{ w, list });
            }
            const code = try codeWord(it, "CLOCK badOption", w);
            // The words of clock.tcl of Tcl 8.6, which differ by
            // subcommand: ParseFormatArgs, and the scan and add procs.
            if (allow_format and !allow_base) return it.failCode(code, "bad option \"{s}\": must be -format, -gmt, -locale, or -timezone", .{w});
            return it.failCode(code, "bad option \"{s}\", must be {s}", .{ w, if (allow_base) "-base, -format, -gmt, -locale or -timezone" else "-gmt, -locale or -timezone" });
        }
    }
    if (gmt and zone_given) return it.failCode("CLOCK gmtWithTimezone", "cannot use -gmt and -timezone in same call", .{});
    if (gmt) o.zone = ":GMT";
    return o;
}

/// An error code with WORD as its last element, in braces when the word
/// needs them.
fn codeWord(it: *Interp, code: []const u8, word: []const u8) Error![]const u8 {
    const plain = word.len > 0 and std.mem.indexOfAny(u8, word, " \t\n{}[]$\"\\;") == null;
    if (plain) return std.fmt.allocPrint(it.alloc(), "{s} {s}", .{ code, word });
    return std.fmt.allocPrint(it.alloc(), "{s} {{{s}}}", .{ code, word });
}

/// A Julian date of `secs` seconds from the start of day 0, with up to
/// eight places of the day and at least one: `2440588.0`.
fn julianDate(a: std.mem.Allocator, out: *std.ArrayList(u8), secs: i64) !void {
    if (secs < 0) try out.append(a, '-');
    const m: u64 = @abs(secs);
    const day = m / 86400;
    // The part of the day in units of 1e-8, rounded.
    const part = ((m % 86400) * 100_000_000 * 2 + 86400) / (2 * 86400);
    try out.print(a, "{d}.", .{day});
    var buf: [8]u8 = undefined;
    _ = std.fmt.bufPrint(&buf, "{d:0>8}", .{part}) catch unreachable;
    var n: usize = 8;
    while (n > 1 and buf[n - 1] == '0') n -= 1;
    try out.appendSlice(a, buf[0..n]);
}

/// `%Q`: the stardate of FormatStarDate of clock.tcl: the years from
/// 1946, the thousandths of the year, and the tenths of the day.
fn starDate(a: std.mem.Allocator, out: *std.ArrayList(u8), d: Date, local: i64) !void {
    const days: i64 = if (isLeap(d.year, true)) 366 else 365;
    const frac = @divTrunc(1000 * (d.yday - 1), days);
    try out.print(a, "Stardate {d:0>2}{d:0>3}.{d}", .{ @as(u64, @intCast(@max(d.year - 1946, 0))), @as(u64, @intCast(frac)), @as(u64, @intCast(@divFloor(@mod(local, 86400), 8640))) });
}

/// The seconds of a stardate, as ParseStarDate of clock.tcl gives them.
fn starSeconds(year: i64, frac_year: i64, frac_day: i64, day_div: i64) i64 {
    const y = year + 1946;
    const days: i64 = if (isLeap(y, true)) 366 else 365;
    // The day of the year rounds to the nearest day, from 0.
    const f = frac_year * days;
    const doy = @divTrunc(f, 1000) + @intFromBool(@mod(f, 1000) >= 500);
    const jd = toJd(y, 1, 1, 2299161) + doy;
    return 86400 * jd - 210866803200 + @divTrunc(86400 * frac_day, day_div);
}

fn ctxAt(it: *Interp, secs: i64, z: *const Zone, locale: []const u8) Error!Ctx {
    return ctxOf(it, try datable(it, secs), z, locale);
}

/// The date of each time, as `clock format` of Tcl 8.6 gives one. Near
/// the ends of the range, the zone is the one of three years before the
/// end, and the local time stops at the end.
fn ctxOf(it: *Interp, secs: i64, z: *const Zone, locale: []const u8) Ctx {
    const edge = std.math.maxInt(i64) - 3 * 366 * 86400;
    const here = at(z, std.math.clamp(secs, -edge, edge));
    const local = secs +| here.offset;
    const d = fromJd(@divFloor(local, 86400) + epoch_jd, changeDate(it, locale));
    return .{ .d = d, .secs = secs, .local = local, .here = here, .locale = locale };
}

fn subFormat(it: *Interp, args: []const Value) Error!Value {
    const usage = if (it.tcl9()) "clock format clockval|now ?-format string? ?-gmt boolean? ?-locale LOCALE? ?-timezone ZONE?" else "clock format clockval ?-format string? ?-gmt boolean? ?-locale LOCALE? ?-timezone ZONE?";
    if (args.len < 1) return it.failCode("CLOCK wrongNumArgs", "wrong # args: should be \"{s}\"", .{usage});
    const secs = try seconds(it, args[0]);
    // The range of a time of `clock format` in Tcl 9.1 (ClockFormat of
    // tclClock.c).
    if (it.tcl9() and (secs > 0x00F0000000000000 or secs < -0x00F0000000000000)) return it.failCode(try codeWord(it, "CLOCK badOption", try it.str(args[0])), "integer value too large to represent", .{});
    const o = try parseOpts(it, args[1..], usage, true, false);
    const z = try zoneOf(it, o.zone);
    const c = if (it.tcl9()) try ctxAt(it, secs, z, o.locale) else ctxOf(it, secs, z, o.locale);
    var out: std.ArrayList(u8) = .empty;
    try formatInto(it, &out, o.format orelse "%a %b %d %H:%M:%S %Z %Y", &c, 0);
    return .{ .str = out.items };
}

// ---- scan ----

const Fields = struct {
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
const Fd = enum { era, century, yy, month, day, yday, jd, iso_century, iso_yy, iso_week, dow, hour, hour12, minute, second, ampm };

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
fn formatDate(f: *const Fields, b: Date, change: i64) struct { jd: i64, tod: i64 } {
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

const Scan = struct {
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

    fn ws(p: *Scan) void {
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

    fn apply(p: *Scan, fmt: []const u8, depth: u32) Error!bool {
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
                    if (yr > field_max) return dateTooLarge(p.it);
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
                            p.i = j;
                        } else return false;
                    } else {
                        while (p.i < p.s.len and std.ascii.isAlphabetic(p.s[p.i])) p.i += 1;
                        if (p.i == st) return false;
                        const nm = p.s[st..p.i];
                        if (std.ascii.eqlIgnoreCase(nm, "gmt") or std.ascii.eqlIgnoreCase(nm, "utc")) {
                            f.offset = 0;
                        } else if (nm.len == 1) {
                            // A military zone is one letter.
                            if (@import("clockfree.zig").military(std.ascii.toLower(nm[0]))) |m| f.offset = -(m - 6000) * 60;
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

fn baseFields(it: *Interp, base: i64, z: *const Zone, locale: []const u8) Error!Date {
    return (try ctxAt(it, base, z, locale)).d;
}

/// The century of a year of two digits, from the settings of
/// `configure` of the interpreter of the running `clock` command: each
/// call sets them in `parseOpts`.
threadlocal var year_century: i64 = 2000;
threadlocal var century_switch: i64 = 38;

fn twoDigitYear(v: i64) i64 {
    return if (v >= century_switch) year_century - 100 + v else year_century + v;
}

fn resolveYear(f: *const Fields, base_year: i64) i64 {
    var y: i64 = base_year;
    if (f.year) |v| {
        y = v;
    } else if (f.yy) |v| {
        if (f.century) |c| {
            y = c * 100 + v;
        } else y = twoDigitYear(v);
    } else if (f.century) |c| {
        y = c * 100 + @mod(base_year, 100);
    }
    if (f.bce) y = 1 - y;
    return y;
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

fn subScan(it: *Interp, args: []const Value) Error!Value {
    const usage = if (it.tcl9()) "clock scan string ?-base seconds? ?-format string? ?-gmt boolean? ?-locale LOCALE? ?-timezone ZONE? ?-validate boolean?" else "clock scan string ?-base seconds? ?-format string? ?-gmt boolean? ?-locale LOCALE? ?-timezone ZONE?";
    if (args.len < 1) return it.failCode("CLOCK wrongNumArgs", "wrong # args: should be \"{s}\"", .{usage});
    const text = try it.str(args[0]);
    const o = try parseOpts(it, args[1..], usage, true, true);
    const z = try zoneOf(it, o.zone);
    const base = o.base orelse @divFloor(try nowMicros(it), 1000000);
    const change = changeDate(it, o.locale);
    if (o.format == null) return freeScan(it, text, base, o, z);
    var f: Fields = .{};
    if (o.format) |fmt| {
        var p: Scan = .{ .it = it, .s = text, .locale = o.locale, .root = fmt };
        const ok = try p.apply(fmt, 0);
        p.ws();
        if (!ok or p.i != text.len) return it.failCode("CLOCK badInputString", "input string does not match supplied format", .{});
        f = p.f;
        // The arithmetic of the date takes no larger field. A count of
        // seconds has its own check.
        inline for (comptime std.meta.fieldNames(Fields)) |n| {
            if (@TypeOf(@field(f, n)) != ?i64 or comptime (eql(n, "secs") or eql(n, "local_secs"))) continue;
            if (@field(f, n)) |v| if (@abs(v) > field_max) return dateTooLarge(it);
        }
    }
    const check = it.tcl9() and o.validate;
    if (f.local_secs) |ls| {
        const local = try datable(it, ls);
        return .{ .int = if (f.offset) |off| local - off else localToUtc(z, local) };
    }
    if (f.secs) |s| {
        // Tcl 9.1 checks a day of the week against the day of the seconds.
        if (check) if (f.dow) |w| {
            _ = try datable(it, s);
            const jd = @divFloor(s + at(z, s).offset, 86400) + epoch_jd;
            if (@mod(jd + 1, 7) != @mod(w, 7)) return invalid(it, "invalid day of week", "day of week");
        };
        return .{ .int = s };
    }
    const b = try baseFields(it, base, z, o.locale);
    if (check) try validFields(it, &f, b.year, change);
    // The groups of fields of clock.tcl of Tcl 8.6. Tcl 9.1 keeps the
    // rule below: the rightmost group of fields.
    if (o.format != null and !it.tcl9()) {
        const r = formatDate(&f, b, change);
        if (r.jd > 5373484) return it.failCode("CLOCK dateTooLarge", "requested date too large to represent", .{});
        const local = (r.jd - epoch_jd) * 86400 + r.tod;
        if (f.offset) |off| return .{ .int = local - off };
        const utc = localToUtc(z, local);
        if (check) {
            // A local time that a change to daylight time skips.
            if (utc + at(z, utc).offset != local) return invalid(it, "invalid time (does not exist in this time-zone)", "out-of-time");
            // A day of the week that the chosen date does not have.
            if (f.dow != null and f.pos[@backingInt(Fd.iso_week)] == 0 and @mod(r.jd + 1, 7) != @mod(f.dow.?, 7)) return invalid(it, "invalid day of week", "day of week");
        }
        return .{ .int = utc };
    }
    const has_date = f.jd != null or f.year != null or f.yy != null or f.century != null or f.month != null or f.day != null or f.yday != null or f.iso_year != null or f.iso_yy != null or f.iso_week != null or f.dow != null;
    var jd = b.jd;
    var by_week = false;
    if (has_date) {
        // The precedence of the groups of fields in Tcl 9.1, from the
        // end of ClockScan of tclClockFmt.c and ClockAssembleJulianDay of
        // tclClock.c: a Julian day, then a month and a day over a day of
        // the year, a day of the year over a weekday with no ISO year.
        const has_year = f.year != null or f.yy != null;
        const iso_year = f.iso_year != null or f.iso_yy != null;
        var day = f.day != null;
        var week = f.iso_week != null;
        if (f.month == null and f.yday != null) day = false;
        if (f.yday != null or day) {
            if (!iso_year) week = false;
        } else if (f.month == null and f.dow != null) week = true;
        if (week and has_year and (f.yday != null or (day and f.month != null))) {
            const iso_century = f.iso_year != null or f.century != null;
            if (!iso_century and (f.year != null or f.century != null)) week = false else if (!iso_year) week = false;
        }
        by_week = week and f.jd == null;
        if (f.jd) |v| {
            jd = v;
        } else if (week) {
            var iy = b.iso_year;
            if (f.iso_year) |v| {
                iy = v;
            } else if (f.iso_yy) |v| {
                iy = if (f.century) |c| c * 100 + v else twoDigitYear(v);
            } else if (has_year) iy = resolveYear(&f, b.year);
            const wk = f.iso_week orelse b.iso_week;
            const dow = f.dow orelse (if (f.iso_week != null) @as(i64, 1) else b.wday);
            const iso_dow = if (dow == 0) 7 else dow;
            // January 4 is always in week 1.
            const jan4 = toJd(iy, 1, 4, change);
            const jan4_dow = @mod(jan4 + 1, 7);
            const monday = jan4 - (if (jan4_dow == 0) @as(i64, 6) else jan4_dow - 1);
            jd = monday + (wk - 1) * 7 + iso_dow - 1;
        } else if (f.yday != null and !(day and f.month != null)) {
            const y = if (!has_year and iso_year) (f.iso_year orelse (if (f.century) |c| c * 100 + f.iso_yy.? else twoDigitYear(f.iso_yy.?))) else resolveYear(&f, b.year);
            jd = ydayToJd(y, f.yday.?, change);
        } else {
            const any_year = has_year or f.century != null;
            const y = resolveYear(&f, b.year);
            // Tcl 9.1 takes a month and a day that the format did not read
            // from the base, not from January 1 (io-36).
            const m = f.month orelse (if (it.tcl9()) b.month else if (any_year) @as(i64, 1) else b.month);
            const d = f.day orelse (if (it.tcl9()) b.day else if (any_year or f.month != null) @as(i64, 1) else b.day);
            jd = toJd(y, m, d, change);
        }
    }
    var tod: i64 = 0;
    const has_time = f.hour != null or f.hour12 != null or f.minute != null or f.second != null or f.pm != null;
    if (has_time or has_date) {
        var h = f.hour orelse 0;
        if (f.hour12) |x| h = @mod(x, 12);
        // Tcl 9.1: the meridian changes an hour only when the format
        // read an hour field (io-40).
        if (f.pm) |pm| {
            if (f.hour != null or f.hour12 != null) h = @mod(h, 12) + (if (pm) @as(i64, 12) else 0);
        }
        tod = h * 3600 + (f.minute orelse 0) * 60 + (f.second orelse 0);
    } else if (!it.tcl9()) {
        tod = @mod(base + at(z, base).offset, 86400);
    } // Tcl 9.1 starts the day of the base with no field of a time.
    if (f.jd_tod) |v| tod = v;
    // The largest Julian day of `clock configure -max-jdn`
    // (ClockScanCommit of tclClock.c, Tcl 9.1).
    if (f.jd != null and @as(f64, @floatFromInt(jd)) + @as(f64, @floatFromInt(tod - 43200)) / 86400.0 > 5373484.499999994) return it.failCode("CLOCK dateTooLarge", "requested date too large to represent", .{});
    const local = (jd - epoch_jd) * 86400 + tod;
    if (f.offset) |off| return .{ .int = local - off };
    const utc = localToUtc(z, local);
    // A local time that a change to daylight time skips.
    if (check and utc + at(z, utc).offset != local) return invalid(it, "invalid time (does not exist in this time-zone)", "out-of-time");
    if (check and has_date and f.dow != null and !by_week) {
        if (@mod(jd + 1, 7) != @mod(f.dow.?, 7)) return invalid(it, "invalid day of week", "day of week");
    }
    return .{ .int = utc };
}

fn dateTooLarge(it: *Interp) Error {
    return it.failCode("CLOCK dateTooLarge", "requested date too large to represent", .{});
}

/// The error of `-validate` in Tcl 9.1: the message and the last word
/// of the error code.
fn invalid(it: *Interp, what: []const u8, code: []const u8) Error {
    const c = if (std.mem.indexOfScalar(u8, code, ' ') != null) try std.fmt.allocPrint(it.alloc(), "CLOCK invInpStr {{{s}}}", .{code}) else try std.fmt.allocPrint(it.alloc(), "CLOCK invInpStr {s}", .{code});
    return it.failCode(c, "unable to convert input string: {s}", .{what});
}

/// The checks of `-validate` on the fields of a scan, before the fields
/// make a time: each field in its range.
fn validFields(it: *Interp, f: *const Fields, base_year: i64, change: i64) Error!void {
    // The range of a year of the text, from `configure -min-year` and
    // `-max-year`.
    // CLF_YEAR of Tcl 9.1 comes from %y and %Y only; %C alone sets the
    // century (ClockValidDate of tclClock.c checks the ISO year first).
    const iso: ?i64 = if (f.iso_year != null or f.iso_yy != null) (f.iso_year orelse (if (f.century) |c| c * 100 + f.iso_yy.? else twoDigitYear(f.iso_yy.?))) else null;
    if (iso) |y| if (y < it.clock.min_year or y > it.clock.max_year) return invalid(it, "invalid iso year", "iso year");
    if (f.year != null or f.yy != null) {
        const y = resolveYear(f, base_year);
        if (y < it.clock.min_year or y > it.clock.max_year) return invalid(it, "invalid year", "year");
        if (iso) |iy| if (iy != y) return invalid(it, "ambiguous year", "year");
    } else if (iso == null and f.century != null) {
        const y = resolveYear(f, base_year);
        if (y < it.clock.min_year or y > it.clock.max_year) return invalid(it, "invalid year", "year");
    }
    if (f.month) |m| if (m < 1 or m > 12) return invalid(it, "invalid month", "month");
    if (f.day) |d| {
        const y = resolveYear(f, base_year);
        const m = f.month orelse 1;
        // The length of the month of a calendar year, as hath of
        // ClockValidDate in tclClock.c: the days across the change do not
        // shorten it.
        const hath = [_]i64{ 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 };
        const days = if (m >= 1 and m <= 12) hath[@intCast(m - 1)] + @as(i64, @intFromBool(m == 2 and isLeap(y, toJd(y, m, d, change) >= change))) else 31;
        if (d < 1 or d > days) return invalid(it, "invalid day", "day");
    }
    // Tcl 9.1 takes 0 in the 12-hour field (io-41).
    if (f.hour12) |h| if (h > 12) return invalid(it, "invalid time (hour)", "hour");
    if (f.hour) |h| {
        if (h > 24 or (f.pm != null and h > 12)) return invalid(it, "invalid time (hour)", "hour");
    }
    if (f.minute) |m| if (m > 59) return invalid(it, "invalid time (minutes)", "minutes");
    if (f.second) |sec| if (sec > 59) return invalid(it, "invalid time", "seconds");
    if (f.hour) |h| if (h == 24 and ((f.minute orelse 0) != 0 or (f.second orelse 0) != 0)) return invalid(it, "invalid time", "time");
    if (f.yday) |d| {
        const y = if (f.year == null and f.yy == null and (f.iso_year != null or f.iso_yy != null)) (f.iso_year orelse (if (f.century) |c| c * 100 + f.iso_yy.? else twoDigitYear(f.iso_yy.?))) else resolveYear(f, base_year);
        if (d < 1 or d > toJd(y + 1, 1, 1, change) - toJd(y, 1, 1, change)) return invalid(it, "invalid day of year", "day of year");
        // A month and a day with a day of the year must name the same day
        // (ClockValidDate of tclClock.c, Tcl 9.1).
        if (f.month) |m| if (f.day) |dd| {
            if (toJd(y, m, dd, change) != toJd(y, 1, 1, change) + d - 1) return invalid(it, "ambiguous day", "day");
        };
    }
}

/// FreeScan of clock.tcl: a text with no format, by the grammar of
/// tclGetDate.y (`clockfree.zig`). The date, the time, and the zone of
/// the text replace the ones of the base; then the relative units, the
/// weekday, and the ordinal month move the time. The calendar changes
/// on the Julian day 2361222, as in Tcl, whatever the locale.
fn freeScan(it: *Interp, text: []const u8, base: i64, o: Opts, given: *const Zone) Error!Value {
    const a = it.alloc();
    const change: i64 = 2361222;
    const b = try ctxAt(it, base, given, o.locale);
    const r = switch (try @import("clockfree.zig").scan(a, text, .{ b.d.year, b.d.month, b.d.day }, it.tcl9())) {
        .ok => |r| r,
        .fail => |e| {
            // The code of Tcl 9.1 (TclClockFreeScan of tclDate.c).
            const m = e.message;
            const code: []const u8 = if (!it.tcl9()) "NONE" else if (std.mem.startsWith(u8, m, "more than one")) "TCL VALUE DATE MULTIPLE" else "TCL VALUE DATE PARSE";
            return it.failCode(code, "unable to convert date-time string \"{s}\": {s}", .{ text, m });
        },
    };
    var spec = o.zone;
    var z = given;
    var y = b.d.year;
    var m = b.d.month;
    var d = b.d.day;
    var sod: i64 = @mod(base + b.here.offset, 86400);
    if (r.date) |dt| {
        y = dt[0];
        // Tcl 9.1 takes the century of a year of two digits from `clock
        // configure`, as a scan with a format does.
        if (y < 100) y = if (it.tcl9()) (if (y >= it.clock.century_switch) it.clock.year_century - 100 + y else it.clock.year_century + y) else y + (if (y >= 39) @as(i64, 1900) else 2000);
        m = dt[1];
        d = dt[2];
        if (r.time == null) sod = 0;
        for ([_]i64{ y, m, d }) |v| if (@abs(v) > field_max) return dateTooLarge(it);
    }
    if (r.zone) |zn| {
        // FormatNumericTimeZone of clock.tcl.
        const off = 60 * zn[0] + 3600 * zn[1];
        var buf: std.ArrayList(u8) = .empty;
        try buf.append(a, if (off < 0) '-' else '+');
        const u: u64 = @abs(off);
        try buf.print(a, "{d:0>2}{d:0>2}", .{ u / 3600, u % 3600 / 60 });
        if (u % 60 != 0) try buf.print(a, "{d:0>2}", .{u % 60});
        spec = buf.items;
        z = try zoneOf(it, spec);
    }
    const check = it.tcl9() and o.validate;
    if (check) {
        // -validate of Tcl 9.1: the fields of the text in their range.
        var f: Fields = .{};
        if (r.date != null) {
            f.year = y;
            f.month = m;
            f.day = d;
        }
        if (r.hms) |t| {
            if (t[3] == 0) f.hour = t[0] else {
                f.hour12 = t[0];
                f.pm = t[3] == 2;
            }
            f.minute = t[1];
            f.second = t[2];
        }
        try validFields(it, &f, y, change);
    }
    const jd = toJd(y, m, 1, change) + d - 1;
    if (check and r.date != null) if (r.dow) |w| if (@mod(jd + 1, 7) != @mod(w, 7)) return invalid(it, "invalid day of week", "day of week");
    if (r.time) |t| {
        sod = t;
    } else if (r.weekday != null or r.ord_month != null or (r.rel != null and (r.rel.?[0] != 0 or r.rel.?[1] != 0))) sod = 0;
    var secs = localToUtc(z, (jd - epoch_jd) * 86400 + sod);
    // -validate of Tcl 9.1: a local time that a change to daylight time
    // skips.
    if (check and r.time != null) {
        const local = (jd - epoch_jd) * 86400 + sod;
        if (secs + at(z, secs).offset != local) return invalid(it, "invalid time (does not exist in this time-zone)", "out-of-time");
    }
    const tz_args = [_]Value{ .{ .str = "-timezone" }, .{ .str = spec }, .{ .str = "-locale" }, .{ .str = o.locale } };
    // The order of ClockCalcRelTime of tclClock.c: months and days, the
    // ordinal month, the weekday, and the seconds last.
    if (r.rel) |rel| {
        const args = [_]Value{ .{ .int = secs }, .{ .int = rel[0] }, .{ .str = "months" }, .{ .int = rel[1] }, .{ .str = "days" } } ++ tz_args;
        secs = (try subAdd(it, &args)).asInt() orelse secs;
    }
    if (r.ord_month) |om| {
        var ord = om[0];
        var diff: i64 = undefined;
        // The month after the relative months and days.
        const cur = (try ctxAt(it, secs, z, o.locale)).d.month;
        if (ord > 0) {
            diff = om[1] - cur;
            if (diff <= 0) diff += 12;
            ord -= 1;
        } else {
            diff = cur - om[1];
            if (diff >= 0) diff -= 12;
            ord += 1;
        }
        const args = [_]Value{ .{ .int = secs }, .{ .int = ord }, .{ .str = "years" }, .{ .int = diff }, .{ .str = "months" } } ++ tz_args;
        secs = (try subAdd(it, &args)).asInt() orelse secs;
    }
    if (r.weekday) |wd| {
        const d2 = (try ctxAt(it, secs, z, o.locale)).d;
        // WeekdayOnOrBefore of clock.tcl.
        const j = d2.jd + 6;
        const k = @mod(wd[1] + 6, 7);
        if (@abs(wd[0]) > field_max) return tooLarge(it);
        var jw = j - @mod(j - k, 7) + 7 * wd[0];
        if (wd[0] > 0) jw -= 7;
        secs = localToUtc(z, (jw - epoch_jd) * 86400 + @mod(secs + at(z, secs).offset, 86400));
    }
    if (r.rel) |rel| secs = std.math.add(i64, secs, rel[2]) catch return tooLarge(it);
    return .{ .int = secs };
}

const Unit = enum { years, months, week, weeks, days, weekdays, hours, minutes, seconds };

/// The unit of a step of `clock add`. Tcl 8.6 takes the exact word, in
/// the singular or the plural, and has no `weekdays`. Tcl 9 takes a
/// unique prefix of a word of its table, and an exact word wins: `week`
/// is a unit and `w` is ambiguous.
fn unitOf(it: *Interp, word: []const u8) Error!Unit {
    const table = [_][]const u8{ "years", "months", "week", "weeks", "days", "weekdays", "hours", "minutes", "seconds" };
    if (!it.tcl9()) {
        for (table, 0..) |full, i| {
            if (i == 2 or i == 5) continue;
            if (eql(word, full) or eql(word, full[0 .. full.len - 1])) return @fromBackingInt(@intCast(i));
        }
        return it.failCode(try codeWord(it, "CLOCK badUnit", word), "unknown unit \"{s}\", must be  years, months, weeks, days, hours, minutes or seconds", .{word});
    }
    var hit: ?usize = null;
    var hits: usize = 0;
    for (table, 0..) |full, i| {
        if (eql(word, full)) return if (i == 2) .weeks else @fromBackingInt(@intCast(i));
        if (std.mem.startsWith(u8, full, word)) {
            hit = i;
            hits += 1;
        }
    }
    if (hits == 1) return if (hit.? == 2) .weeks else @fromBackingInt(@intCast(hit.?));
    const what = if (hits == 0) "bad" else "ambiguous";
    return it.failCode(try codeWord(it, "TCL LOOKUP INDEX unit", word), "{s} unit \"{s}\": must be years, months, week, weeks, days, weekdays, hours, minutes, or seconds", .{ what, word });
}

/// The days of `n` weekdays from a day of the week `dow` (0 is Sunday):
/// each step skips Saturday and Sunday. A count from a weekend starts
/// at the Friday before it, so a Saturday plus one weekday is the
/// Monday, and minus one is the Thursday. Zero keeps the day.
fn weekdays(dow: i64, n: i64) i128 {
    if (n == 0) return 0;
    var days: i128 = 0;
    var d = dow;
    if (d == 0 or d == 6) {
        days -= if (d == 6) 1 else 2;
        d = 5;
    }
    const weeks = @divTrunc(n, 5);
    const rest = n - weeks * 5;
    days += @as(i128, weeks) * 7 + rest;
    if (d + rest > 5) days += 2;
    if (d + rest < 1) days -= 2;
    return days;
}

// ---- add ----

fn subAdd(it: *Interp, args: []const Value) Error!Value {
    const usage = "clock add clockval ?number units?... ?-gmt boolean? ?-locale LOCALE? ?-timezone ZONE?";
    if (args.len < 1 or args.len % 2 != 1) return it.failCode("CLOCK wrongNumArgs", "wrong # args: should be \"{s}\"", .{usage});
    var t = try seconds(it, args[0]);
    var opt_words: std.ArrayList(Value) = .empty;
    var steps: std.ArrayList([2]Value) = .empty;
    var i: usize = 1;
    while (i < args.len) : (i += 2) {
        const w = try it.str(args[i]);
        if (w.len > 1 and w[0] == '-' and !std.ascii.isDigit(w[1])) {
            try opt_words.appendSlice(it.alloc(), args[i .. i + 2]);
        } else try steps.append(it.alloc(), .{ args[i], args[i + 1] });
    }
    const o = try parseOpts(it, opt_words.items, usage, false, false);
    const z = try zoneOf(it, o.zone);
    const change = changeDate(it, o.locale);
    for (steps.items) |st| {
        const n = st[0].asInt() orelse return it.failCode("CLOCK badInt", "expected integer but got {s}", .{try it.gotText(st[0])});
        switch (try unitOf(it, try it.str(st[1]))) {
            .seconds, .minutes, .hours => |u| {
                const unit: i128 = switch (u) {
                    .hours => 3600,
                    .minutes => 60,
                    else => 1,
                };
                t = std.math.cast(i64, t + n * unit) orelse return tooLarge(it);
            },
            .days, .week, .weeks, .weekdays => |u| {
                const here = at(z, try datable(it, t));
                const local = t + here.offset;
                const days: i128 = switch (u) {
                    .week, .weeks => @as(i128, n) * 7,
                    .weekdays => weekdays(@mod(@divFloor(local, 86400) + 4, 7), n),
                    else => n,
                };
                t = localToUtc(z, try datable(it, local + days * 86400));
            },
            .months, .years => |u| {
                const here = at(z, try datable(it, t));
                const local = t + here.offset;
                const d = fromJd(@divFloor(local, 86400) + epoch_jd, change);
                const months = @as(i128, n) * @as(i128, if (u == .years) 12 else 1);
                const mz = d.month - 1 + months;
                const year = d.year + @divFloor(mz, 12);
                if (@abs(year) > field_max) return tooLarge(it);
                const y: i64 = @intCast(year);
                const m: i64 = @intCast(@mod(mz, 12) + 1);
                const greg = toJd(y, m, 1, change) >= change;
                const lens = [_]i64{ 31, if (isLeap(y, greg)) 29 else 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 };
                const day = @min(d.day, lens[@intCast(m - 1)]);
                t = localToUtc(z, (toJd(y, m, day, change) - epoch_jd) * 86400 + @mod(local, 86400));
            },
        }
    }
    return .{ .int = t };
}

// ---- The command ----

pub fn nowMicrosPub(it: *Interp) Error!i64 {
    return nowMicros(it);
}

pub fn nowMicros(it: *Interp) Error!i64 {
    const h = it.hosts.clock orelse return it.fail("the embedder gave no clock", .{});
    return coarse(h, try @import("tape.zig").time(it, .clock, h.ctx, h.now));
}

/// `us` rounded down to the precision of the host.
fn coarse(h: Host, us: i64) i64 {
    return if (h.precision > 1) us - @mod(us, h.precision) else us;
}

pub fn cmdClock(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (!it.clock.zoneinfo_paths) {
        // The folders of zoneinfo of tclsh on Unix, as clock.tcl sets them.
        it.clock.zoneinfo_paths = true;
        // A build with no namespace ::tcl::clock, such as WebAssembly,
        // has no folders of zoneinfo either: its host gives the zones.
        if (try it.getVarQuiet("::tcl::clock::ZoneinfoPaths") == null)
            it.setVar("::tcl::clock::ZoneinfoPaths", .{ .str = "/usr/share/zoneinfo /usr/share/lib/zoneinfo /usr/lib/zoneinfo /usr/local/etc/zoneinfo" }) catch |e| switch (e) {
                error.TclError => {},
                else => return e,
            };
    }
    if (argv.len < 2) return it.wrongArgs("clock subcommand ?arg ...?");
    const word = try it.str(argv[1]);
    const names8 = [_][]const u8{ "add", "clicks", "format", "microseconds", "milliseconds", "scan", "seconds" };
    const names9 = [_][]const u8{ "add", "clicks", "format", "microseconds", "milliseconds", "monotonic", "scan", "seconds" };
    const names: []const []const u8 = if (it.tcl9()) &names9 else &names8;
    var sub: ?[]const u8 = null;
    var hits: usize = 0;
    for (names) |n| {
        if (eql(n, word)) {
            sub = n;
            hits = 1;
            break;
        }
        if (word.len > 0 and std.mem.startsWith(u8, n, word)) {
            sub = n;
            hits += 1;
        }
    }
    if (hits != 1) {
        if (it.tcl9()) return it.failCode("TCL LOOKUP INDEX subcommand", "unknown or ambiguous subcommand \"{s}\": must be add, clicks, format, microseconds, milliseconds, monotonic, scan, or seconds", .{word});
        return it.failCode("TCL LOOKUP INDEX subcommand", "unknown or ambiguous subcommand \"{s}\": must be add, clicks, format, microseconds, milliseconds, scan, or seconds", .{word});
    }
    const s = sub.?;
    const args = argv[2..];
    if (eql(s, "monotonic")) {
        // Tcl 9.1 (tclClock.c, ClockMonotonicObjCmd): microseconds on a clock that does not go back.
        if (args.len != 0) return it.wrongArgs("clock monotonic");
        if (it.hosts.event == null) return .{ .int = try nowMicros(it) };
        const m = try @import("event.zig").monotonicMicros(it);
        return .{ .int = if (it.hosts.clock) |h| coarse(h, m) else m };
    }
    if (eql(s, "format")) return subFormat(it, args);
    if (eql(s, "scan")) return subScan(it, args);
    if (eql(s, "add")) return subAdd(it, args);
    if (eql(s, "clicks")) {
        if (args.len > 1) return it.wrongArgs("clock clicks ?-switch?");
        var div: i64 = 1;
        if (args.len == 1) {
            const o = try it.str(args[0]);
            const milli = o.len > 0 and std.mem.startsWith(u8, "-milliseconds", o);
            const micro = o.len > 0 and std.mem.startsWith(u8, "-microseconds", o);
            // Tcl_GetIndexFromObj: a prefix of both is ambiguous.
            if (milli and micro) return it.failCode(try codeWord(it, "TCL LOOKUP INDEX option", o), "ambiguous option \"{s}\": must be -milliseconds or -microseconds", .{o});
            if (milli) {
                div = 1000;
            } else if (!micro) {
                return it.failCode(try codeWord(it, "TCL LOOKUP INDEX option", o), "bad option \"{s}\": must be -milliseconds or -microseconds", .{o});
            }
        }
        return .{ .int = @divFloor(try nowMicros(it), div) };
    }
    if (args.len != 0) return it.fail("wrong # args: should be \"clock {s}\"", .{s});
    const us = try nowMicros(it);
    if (eql(s, "seconds")) return .{ .int = @divFloor(us, 1000000) };
    if (eql(s, "milliseconds")) return .{ .int = @divFloor(us, 1000) };
    return .{ .int = us };
}

/// exist in Tcl 9.1 only, as in tclsh 9.1.
/// `::tcl::unsupported::clock::configure` and `::tcl::clock::DataDir`
fn configureSync(it: *Interp) std.mem.Allocator.Error!void {
    const name = "tcl::unsupported::clock::configure";
    // The setup of the interp costs a script no compute units.
    const left = it.compute_limit;
    defer it.compute_limit = left;
    if (it.tcl9()) {
        if (it.commands.get(name) != null) return;
        try it.register(name, cmdConfigure);
        // The folder comes from ::tcl_library, with no catch: an error
        // here sets ::errorInfo of a new interp (init-0.1).
        // The zone files are built in, so this folder holds none: the
        // tests of the constraint tcltzdata skip.
        _ = it.eval("namespace eval ::tcl::clock {variable DataDir [expr {[info exists ::tcl_library] ? $::tcl_library : {}}]/tzdata}") catch {};
    } else if (it.commands.get(name) != null) {
        _ = it.eval("rename ::tcl::unsupported::clock::configure {}; unset -nocomplain ::tcl::clock::DataDir") catch {};
    }
}

const configure_opts = [_][]const u8{ "-default-locale", "-clear", "-current-locale", "-year-century", "-century-switch", "-min-year", "-max-year", "-max-jdn", "-validate", "-setup-tz", "-system-tz" };

/// `::tcl::unsupported::clock::configure ?-option ?value?? ...` of Tcl
/// 9.1: each option with a value sets it, and the result is the value of
/// the last option. `-clear` takes no value and empties the caches.
fn cmdConfigure(it: *Interp, args: []const Value, _: ?*interp.Cmd) Error!Value {
    const a = it.alloc();
    var result: Value = .{ .str = "" };
    var i: usize = 1;
    while (i < args.len) {
        const w = try it.str(args[i]);
        var k: ?usize = null;
        for (configure_opts, 0..) |o, n| {
            if (eql(o, w)) {
                k = n;
                break;
            }
            if (w.len > 1 and std.mem.startsWith(u8, o, w)) {
                if (k != null) {
                    k = null;
                    break;
                }
                k = n;
            }
        }
        const opt = k orelse return it.failCode(try std.fmt.allocPrint(a, "CLOCK badOption {s}", .{w}), "bad option \"{s}\": must be -default-locale, -clear, -current-locale, -year-century, -century-switch, -min-year, -max-year, -max-jdn, -validate, -setup-tz, or -system-tz", .{w});
        i += 1;
        if (opt == 1) {
            result = .{ .str = "" };
            continue;
        }
        const set = i < args.len;
        const v = if (set) args[i] else Value{ .str = "" };
        if (set) i += 1;
        const c = &it.clock;
        switch (opt) {
            0 => result = .{ .str = "C" },
            2 => result = if (set) v else .{ .str = "" },
            3, 4, 5, 6 => {
                const p: *i64 = switch (opt) {
                    3 => &c.year_century,
                    4 => &c.century_switch,
                    5 => &c.min_year,
                    else => &c.max_year,
                };
                // An int leaves room for the sum of a century and a year.
                if (set) p.* = try it.cInt(v);
                result = .{ .int = p.* };
            },
            7 => result = .{ .double = 5373484.499999994 },
            8 => {
                if (set) c.validate = try @import("expr.zig").truthy(it, v);
                result = .{ .int = @intFromBool(c.validate) };
            },
            9 => {
                if (set) c.setup_tz = try a.dupe(u8, try it.str(v));
                result = .{ .str = if (set) c.setup_tz else "" };
            },
            else => result = .{ .str = "" },
        }
    }
    return result;
}

/// Removes the commands of `register`, msgcat, and the package
/// msgcat: the capability `clock` goes off (`Interp.deny`).
pub fn unregister(it: *Interp) std.mem.Allocator.Error!void {
    // In `apply`, so the loop variables are locals: the deny leaves no
    // global variable.
    _ = it.eval(
        \\apply {{} {
        \\foreach c {::clock ::time ::timerate} {if {[llength [info commands $c]]} {rename $c {}}}
        \\foreach n {::tcl::clock ::msgcat} {if {[namespace exists $n]} {namespace delete $n}}
        \\}}
    ) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {},
    };
    // Not `package forget`: the small `package` of a program with no
    // capability `package` has no such subcommand.
    @import("pkg.zig").forget(it, "msgcat");
    it.clock.msgcat = false;
}

pub fn register(it: *Interp) std.mem.Allocator.Error!void {
    try it.register("clock", cmdClock);
    try it.register("time", timecmd.cmdTime);
    try it.register("timerate", timecmd.cmdTimerate);
    try it.register("tcl::clock::SetMsg", cmdSetMsg);
    try it.register("tcl::clock::ClearCaches", cmdClearCaches);
    try it.register("tcl::clock::_hasRegistry", cmdHasRegistry);
    // msgcat.tcl runs at the first call of a command of msgcat: its
    // procs and their first call hold about 300 KB of the heap, in each
    // interpreter and thread with the capability (ztcl#1276). Until
    // then each exported name is a native stub, so `namespace import
    // ::msgcat::*` works, and the procs replace the stubs in each import.
    _ = try it.internNs("msgcat");
    inline for (msgcat_exports[0..msgcat_base]) |n| try it.register("msgcat::" ++ n, msgcatStub(n));
    _ = it.eval("namespace eval ::msgcat {namespace export " ++ msgcat_exports_text ++ "}") catch {};
    try msgcatSync(it);
    // `package require msgcat` works with each `package`: the full one of
    // the capability, and the small one of a build with modules, which
    // loads only built-in packages.
    _ = it.eval("if {[llength [info commands package]]} {package provide msgcat 1.6.1}") catch {};
}
