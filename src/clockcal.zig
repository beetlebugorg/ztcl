//! The calendar of `clock`: a date from a Julian day number, and back.
//!
//! The arithmetic is pure integer math. From the change date of the locale
//! on, a day is Gregorian, and before it Julian. A year is astronomical, so
//! 1 BCE is 0. `clock.zig` and `clockscan.zig` add the zone and the time of
//! the day.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

/// The Julian day of 1 January 1970.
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

pub fn gregorianToJd(y: i64, m: i64, d: i64) i64 {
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

pub fn fromJdPlain(jd: i64, change: i64) i64 {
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
