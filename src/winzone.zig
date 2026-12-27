//! The time zones of `clock` on Windows (docs/dev/zones-windows.md, step
//! 2), for the `ztcl` program (`cli/main.zig`) and libztcl (`cext/app.zig`).
//!
//! - `zone`: the TZif bytes of a zone name: the file `TZDIR/NAME` when
//!   `TZDIR` names a folder, else the IANA data of the build
//!   (`tzdata.zig`).
//! - `local`: the TZif bytes of the zone of the system: the zone of `TZ`
//!   when it names one, else the zone of the zone setting of Windows. The
//!   ICU of Windows (`icu.dll`, from Windows 10 1903) gives the IANA name
//!   of its key, such as `America/New_York` for `Eastern Standard Time`.
//!   With no ICU, the bias and the dates of the setting give a POSIX rule,
//!   and with the change of the clock turned off, the fixed offset.
//!
//! The build option `tzdata` (on by default) puts the data in the build.
//! Without it, a name with no `TZDIR` file has no zone, as before.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const options = @import("build_options");
const tzdata = @import("tzdata.zig");

pub const supported = builtin.os.tag == .windows;
/// Only `clock` reads a zone, so a stripped build with no `clock` has no data.
const with_data = (if (@hasDecl(options, "tzdata")) options.tzdata else true) and @import("features.zig").on("clock");

/// The TZif bytes of the zone `name` in memory of `a`, or null. The caller
/// checked the name: letters, digits, `_ + - /`, and no `..`.
pub fn zone(io: std.Io, a: std.mem.Allocator, name: []const u8) ?[]const u8 {
    if (comptime !supported) return null;
    return zoneIn(io, a, name, envVar(a, "TZDIR"));
}

fn zoneIn(io: std.Io, a: std.mem.Allocator, name: []const u8, tzdir: ?[]const u8) ?[]const u8 {
    if (tzdir) |d| if (d.len > 0) {
        const path = std.fmt.allocPrint(a, "{s}/{s}", .{ d, name }) catch return null;
        if (std.Io.Dir.cwd().readFileAlloc(io, path, a, .limited(1 << 20))) |bytes| return bytes else |_| {}
    };
    if (comptime !with_data) return null;
    return tzdata.lookup(a, tzdata.data, name) catch null;
}

/// The TZif bytes of the zone `name` from the IANA data of the build, or
/// null when the build has no data or no such zone. Linux and macOS use
/// it after the zoneinfo of the system, which can lack the old names of
/// `backward`, such as `US/Eastern`, as Ubuntu 24.04 does with no
/// `tzdata-legacy`. tclsh has those names in its own data. The caller
/// checked the name.
pub fn builtinZone(a: std.mem.Allocator, name: []const u8) ?[]const u8 {
    if (comptime !with_data) return null;
    return tzdata.lookup(a, tzdata.data, name) catch null;
}

/// The TZif bytes of the zone of the system, in memory of `a`.
pub fn local(io: std.Io, a: std.mem.Allocator) ?[]const u8 {
    if (comptime !supported) return null;
    const tzdir = envVar(a, "TZDIR");
    if (envVar(a, "TZ")) |v| {
        const name = std.mem.trimStart(u8, v, ":");
        if (safeName(name)) if (zoneIn(io, a, name, tzdir)) |bytes| return bytes;
    }
    var info: DynamicInfo = undefined;
    if (GetDynamicTimeZoneInformation(&info) == 0xFFFF_FFFF) return null;
    var buf: [64]u8 = undefined;
    if (info.dynamic_daylight_time_disabled == 0) {
        if (ianaName(&info, &buf)) |name| if (zoneIn(io, a, name, tzdir)) |bytes| return bytes;
    }
    var rule_buf: [64]u8 = undefined;
    const rule = posixRule(&info, &rule_buf) orelse return null;
    return tzifOfRule(a, rule) catch null;
}

/// The value of the variable `name` of the environment of the process, in
/// memory of `a`, or null.
fn envVar(a: std.mem.Allocator, comptime name: []const u8) ?[]const u8 {
    const wname = std.unicode.utf8ToUtf16LeStringLiteral(name);
    var buf: [512]u16 = undefined;
    const n = GetEnvironmentVariableW(wname, &buf, buf.len);
    if (n == 0 or n >= buf.len) return null;
    return std.unicode.utf16LeToUtf8Alloc(a, buf[0..n]) catch null;
}

/// The same check as the clock gives a name of `-timezone`.
fn safeName(s: []const u8) bool {
    if (s.len == 0 or s[0] == '/' or std.mem.indexOf(u8, s, "..") != null) return false;
    for (s) |c| if (!(std.ascii.isAlphanumeric(c) or c == '_' or c == '+' or c == '-' or c == '/')) return false;
    return true;
}

// ---- The zone setting of Windows ----

/// SYSTEMTIME.
const SystemTime = extern struct { year: u16, month: u16, day_of_week: u16, day: u16, hour: u16, minute: u16, second: u16, ms: u16 };

/// DYNAMIC_TIME_ZONE_INFORMATION. The biases are minutes west of UTC.
pub const DynamicInfo = extern struct {
    bias: i32,
    standard_name: [32]u16,
    standard_date: SystemTime,
    standard_bias: i32,
    daylight_name: [32]u16,
    daylight_date: SystemTime,
    daylight_bias: i32,
    key: [128]u16,
    dynamic_daylight_time_disabled: u8,
};

/// The IANA name of the zone key of `info`, from the ICU of Windows, in
/// `out`, or null with no ICU or no name for the key.
fn ianaName(info: *const DynamicInfo, out: []u8) ?[]const u8 {
    const lib = LoadLibraryExW(std.unicode.utf8ToUtf16LeStringLiteral("icu.dll"), null, load_library_search_system32) orelse return null;
    const sym = GetProcAddress(lib, "ucal_getTimeZoneIDForWindowsID") orelse return null;
    const f: *const fn (winid: [*]const u16, len: i32, region: ?[*:0]const u8, id: [*]u16, cap: i32, status: *i32) callconv(.winapi) i32 = @ptrCast(@alignCast(sym));
    const key_len = std.mem.indexOfScalar(u16, &info.key, 0) orelse info.key.len;
    if (key_len == 0) return null;
    var id: [64]u16 = undefined;
    var status: i32 = 0;
    const n = f(&info.key, @intCast(key_len), null, &id, id.len, &status);
    // A status above 0 is an error of ICU, and below 0 a warning.
    if (status > 0 or n <= 0 or n > id.len) return null;
    var k: usize = 0;
    for (id[0..@intCast(n)]) |u| {
        if (u > 0x7e or k >= out.len) return null;
        out[k] = @intCast(u);
        k += 1;
    }
    return out[0..k];
}

/// The POSIX rule of `info` in `out`, such as `<-05>5<-04>,M3.2.0,M11.1.0`:
/// the offsets as numeric names, and the dates of the change of the clock
/// in the form `Mm.w.d/h`. The dates of Windows with a year of 0 are the
/// day `day_of_week` of week `day` (5: the last) of month `month`, at a
/// local time. A setting with no change of the clock, or with the change
/// turned off, gives the fixed offset of standard time.
pub fn posixRule(info: *const DynamicInfo, out: []u8) ?[]const u8 {
    var w: std.Io.Writer = .fixed(out);
    const std_west = info.bias + info.standard_bias;
    putName(&w, std_west) catch return null;
    putOffset(&w, std_west) catch return null;
    const sd = info.standard_date;
    const dd = info.daylight_date;
    const changes = info.dynamic_daylight_time_disabled == 0 and sd.month != 0 and dd.month != 0 and sd.year == 0 and dd.year == 0;
    if (changes) {
        const dst_west = info.bias + info.daylight_bias;
        putName(&w, dst_west) catch return null;
        if (dst_west != std_west - 60) putOffset(&w, dst_west) catch return null;
        putDate(&w, dd) catch return null;
        putDate(&w, sd) catch return null;
    }
    return w.buffered();
}

/// A name for an offset of minutes west: `<-05>` for UTC-5, `<+0530>` for
/// UTC+5:30.
fn putName(w: *std.Io.Writer, west: i32) !void {
    const east = -west;
    const sign: u8 = if (east < 0) '-' else '+';
    const m: u32 = @abs(east);
    if (m % 60 == 0) try w.print("<{c}{d:0>2}>", .{ sign, m / 60 }) else try w.print("<{c}{d:0>2}{d:0>2}>", .{ sign, m / 60, m % 60 });
}

/// The POSIX offset of minutes west: hours, then `:mm` when needed.
fn putOffset(w: *std.Io.Writer, west: i32) !void {
    if (west < 0) try w.writeByte('-');
    const m: u32 = @abs(west);
    try w.print("{d}", .{m / 60});
    if (m % 60 != 0) try w.print(":{d:0>2}", .{m % 60});
}

fn putDate(w: *std.Io.Writer, d: SystemTime) !void {
    try w.print(",M{d}.{d}.{d}", .{ d.month, @min(d.day, 5), d.day_of_week });
    if (d.hour != 2 or d.minute != 0) {
        try w.print("/{d}", .{d.hour});
        if (d.minute != 0) try w.print(":{d:0>2}", .{d.minute});
    }
}

/// A TZif file of version 2 with no transition and the POSIX rule `rule`
/// as its footer, for the clock: the footer gives each time.
pub fn tzifOfRule(a: std.mem.Allocator, rule: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    // Each block: the header with one type, no transition, its type
    // (offset 0, standard, name at 0), and the name "UTC". The footer
    // comes after the block of 64-bit times.
    for (0..2) |_| {
        try out.appendSlice(a, "TZif2");
        try out.appendNTimes(a, 0, 15);
        // isutcnt, isstdcnt, leapcnt, timecnt, typecnt, charcnt
        for ([_]u32{ 0, 0, 0, 0, 1, 4 }) |n| {
            var b: [4]u8 = undefined;
            std.mem.writeInt(u32, &b, n, .big);
            try out.appendSlice(a, &b);
        }
        try out.appendSlice(a, &[_]u8{ 0, 0, 0, 0, 0, 0 });
        try out.appendSlice(a, "UTC\x00");
    }
    try out.append(a, '\n');
    try out.appendSlice(a, rule);
    try out.append(a, '\n');
    return out.toOwnedSlice(a);
}

const load_library_search_system32: u32 = 0x0000_0800;
extern "kernel32" fn GetEnvironmentVariableW(name: [*:0]const u16, buf: [*]u16, size: u32) callconv(.winapi) u32;
extern "kernel32" fn GetDynamicTimeZoneInformation(info: *DynamicInfo) callconv(.winapi) u32;
extern "kernel32" fn LoadLibraryExW(name: [*:0]const u16, file: ?*anyopaque, flags: u32) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn GetProcAddress(lib: *anyopaque, name: [*:0]const u8) callconv(.winapi) ?*const anyopaque;

test "winzone: the POSIX rule of a setting of Windows" {
    var buf: [64]u8 = undefined;
    const first_sunday = SystemTime{ .year = 0, .month = 0, .day_of_week = 0, .day = 0, .hour = 0, .minute = 0, .second = 0, .ms = 0 };
    var info: DynamicInfo = std.mem.zeroes(DynamicInfo);
    // New York: bias 300, standard on the first Sunday of November at 2,
    // daylight on the second Sunday of March at 2, 60 minutes.
    info.bias = 300;
    info.daylight_bias = -60;
    info.standard_date = first_sunday;
    info.standard_date.month = 11;
    info.standard_date.day = 1;
    info.standard_date.hour = 2;
    info.daylight_date = info.standard_date;
    info.daylight_date.month = 3;
    info.daylight_date.day = 2;
    try std.testing.expectEqualStrings("<-05>5<-04>,M3.2.0,M11.1.0", posixRule(&info, &buf).?);
    // Berlin: bias -60, daylight on the last Sunday of March at 2,
    // standard on the last Sunday of October at 3.
    info.bias = -60;
    info.daylight_date.day = 5;
    info.standard_date.month = 10;
    info.standard_date.day = 5;
    info.standard_date.hour = 3;
    try std.testing.expectEqualStrings("<+01>-1<+02>,M3.5.0,M10.5.0/3", posixRule(&info, &buf).?);
    // The change of the clock turned off: the fixed offset.
    info.dynamic_daylight_time_disabled = 1;
    try std.testing.expectEqualStrings("<+01>-1", posixRule(&info, &buf).?);
    // India: 5:30 east, no change of the clock.
    info = std.mem.zeroes(DynamicInfo);
    info.bias = -330;
    try std.testing.expectEqualStrings("<+0530>-5:30", posixRule(&info, &buf).?);
}

test "winzone: a TZif file of a rule gives the times of the rule" {
    const tcl = @import("ztcl.zig");
    const bytes = try tzifOfRule(std.testing.allocator, "<-05>5<-04>,M3.2.0,M11.1.0");
    defer std.testing.allocator.free(bytes);
    const Ctx = struct {
        var b: []const u8 = "";
        fn now(_: ?*anyopaque) i64 {
            return 0;
        }
        fn loc(_: ?*anyopaque, a: std.mem.Allocator) ?[]const u8 {
            return a.dupe(u8, b) catch null;
        }
    };
    Ctx.b = bytes;
    var it: tcl.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(tcl.interp.Capability.clock));
    it.hosts.clock = .{ .now = Ctx.now, .local = Ctx.loc };
    // January and July of 2030, New York.
    try std.testing.expectEqualStrings("2030-01-15 06:00 -0500 | 2030-07-15 08:00 -0400", try it.str(try it.eval("string cat [clock format 1894705200 -format {%Y-%m-%d %H:%M %z}] { | } [clock format 1910347200 -format {%Y-%m-%d %H:%M %z}]")));
}
