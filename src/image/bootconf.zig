//! The file `/app/boot.conf` of a boot image (docs/dev/boot-images.md,
//! section 6): `ztk bundle` writes it with `format`, and the first
//! process `ztinit` reads it with `parse` before it starts the runtime.
//!
//! Each line is a key and its value, and `#` starts a comment line:
//!
//!     # ztk bundle --target vm-x86_64
//!     boot gui
//!     main /app/main.tcl
//!     allow event,clock
//!     restart 3
//!
//! - `boot gui|text`: a ztk app in its window, or one full-screen
//!   terminal. The default is gui.
//! - `runtime PATH` and `main PATH`: the runtime and the script, in the
//!   root. The defaults are /runtime/ztk and /app/main.tcl.
//! - `allow NAME,NAME`: the capabilities of the app, for `--allow`. The
//!   default is none.
//! - `restart always|never|N`: start the runtime again after it ends with
//!   an error, always, never, or until N ends in one minute (`decide`).
//!   The default is 3.
//! - `net none|dhcp`: the network. The default is none.
//! - `rotate 0|90|180|270` and `scale N`: the display of a gui boot.
//!
//! A key that is not in this list, a second line of a key, or a bad value
//! is an error with the number of its line: the image and its `ztinit`
//! come from one build, so a newer key has no older reader.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

pub const Boot = enum { gui, text };
pub const Net = enum { none, dhcp };

pub const Restart = union(enum) {
    always,
    never,
    /// The count of ends with an error in one minute that stops the
    /// restarts.
    count: u8,
};

pub const Conf = struct {
    boot: Boot = .gui,
    runtime: []const u8 = "/runtime/ztk",
    main: []const u8 = "/app/main.tcl",
    /// The capabilities with commas, or empty.
    allow: []const u8 = "",
    restart: Restart = .{ .count = 3 },
    net: Net = .none,
    rotate: u16 = 0,
    /// The scale of the display in hundredths, or 0 for the one of the
    /// connector.
    scale: u16 = 0,
};

pub const Error = error{BadConf};

/// The line and the text of the last error of `parse`.
pub const Diag = struct { line: usize = 0, msg: []const u8 = "" };

/// The settings of the text `t`. The strings of the result are slices of
/// `t`.
pub fn parse(t: []const u8, diag: *Diag) Error!Conf {
    var c: Conf = .{};
    var seen: [8]bool = @splat(false);
    var lines = std.mem.splitScalar(u8, t, '\n');
    var n: usize = 0;
    while (lines.next()) |raw| {
        n += 1;
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        const sp = std.mem.indexOfAny(u8, line, " \t") orelse line.len;
        const key = line[0..sp];
        const value = std.mem.trim(u8, line[sp..], " \t");
        const k = std.meta.stringToEnum(Key, key) orelse return fail(diag, n, "unknown key");
        if (seen[@backingInt(k)]) return fail(diag, n, "a second line of the key");
        seen[@backingInt(k)] = true;
        if (value.len == 0) return fail(diag, n, "no value");
        switch (k) {
            .boot => c.boot = std.meta.stringToEnum(Boot, value) orelse return fail(diag, n, "boot is gui or text"),
            .runtime, .main => {
                if (value[0] != '/' or std.mem.indexOfAny(u8, value, " \t") != null) return fail(diag, n, "a path from the root with no space");
                if (k == .runtime) c.runtime = value else c.main = value;
            },
            .allow => {
                for (value) |ch| if (!(std.ascii.isLower(ch) or ch == '_' or ch == ',')) return fail(diag, n, "allow is names of capabilities with commas");
                c.allow = value;
            },
            .restart => c.restart = if (std.mem.eql(u8, value, "always")) .always else if (std.mem.eql(u8, value, "never")) .never else .{
                .count = std.fmt.parseInt(u8, value, 10) catch return fail(diag, n, "restart is always, never, or a count from 1 to 255"),
            },
            .net => c.net = std.meta.stringToEnum(Net, value) orelse return fail(diag, n, "net is none or dhcp"),
            .rotate => {
                c.rotate = std.fmt.parseInt(u16, value, 10) catch return fail(diag, n, "rotate is 0, 90, 180, or 270");
                if (c.rotate % 90 != 0 or c.rotate > 270) return fail(diag, n, "rotate is 0, 90, 180, or 270");
            },
            .scale => {
                const f = std.fmt.parseFloat(f64, value) catch return fail(diag, n, "scale is a number from 0.5 to 4");
                if (!(f >= 0.5 and f <= 4)) return fail(diag, n, "scale is a number from 0.5 to 4");
                c.scale = @intFromFloat(@round(f * 100));
            },
        }
        if (c.restart == .count and c.restart.count == 0) return fail(diag, n, "restart is always, never, or a count from 1 to 255");
    }
    return c;
}

const Key = enum { boot, runtime, main, allow, restart, net, rotate, scale };

fn fail(diag: *Diag, line: usize, msg: []const u8) Error {
    diag.* = .{ .line = line, .msg = msg };
    return error.BadConf;
}

/// Writes the settings of `c` that differ from the defaults, in the
/// order of the keys, so the same settings give the same bytes.
pub fn format(w: *std.Io.Writer, c: Conf) std.Io.Writer.Error!void {
    const d: Conf = .{};
    try w.print("boot {s}\n", .{@tagName(c.boot)});
    if (!std.mem.eql(u8, c.runtime, d.runtime)) try w.print("runtime {s}\n", .{c.runtime});
    if (!std.mem.eql(u8, c.main, d.main)) try w.print("main {s}\n", .{c.main});
    if (c.allow.len > 0) try w.print("allow {s}\n", .{c.allow});
    switch (c.restart) {
        .always => try w.writeAll("restart always\n"),
        .never => try w.writeAll("restart never\n"),
        .count => |k| if (k != 3) try w.print("restart {d}\n", .{k}),
    }
    if (c.net != .none) try w.print("net {s}\n", .{@tagName(c.net)});
    if (c.rotate != 0) try w.print("rotate {d}\n", .{c.rotate});
    if (c.scale != 0) try w.print("scale {d}.{d:0>2}\n", .{ c.scale / 100, c.scale % 100 });
}

/// The command line of the runtime: the runtime, `--allow` with the
/// capabilities when there are some, and the script.
pub fn argv(c: Conf, out: *[4][]const u8) [][]const u8 {
    var n: usize = 0;
    out[n] = c.runtime;
    n += 1;
    if (c.allow.len > 0) {
        out[n] = "--allow";
        out[n + 1] = c.allow;
        n += 2;
    }
    out[n] = c.main;
    n += 1;
    return out[0..n];
}

/// What `ztinit` does after the runtime ends.
pub const Next = enum { restart, stop, power_off };

/// The step after an end of the runtime at `now` (milliseconds of the
/// boot clock), with `code` its exit code. `ends` holds the times of
/// the earlier ends with an error. An exit code of 0 is the end of the
/// app, and the device powers off.
pub fn decide(policy: Restart, code: u8, now: u64, ends: []const u64) Next {
    if (code == 0) return .power_off;
    switch (policy) {
        .always => return .restart,
        .never => return .stop,
        .count => |n| {
            // This end and the ends of the last minute.
            var recent: usize = 1;
            for (ends) |t| {
                if (now -| t < std.time.ms_per_min) recent += 1;
            }
            return if (recent >= n) .stop else .restart;
        },
    }
}

test "bootconf: the settings of a file, and the defaults" {
    var d: Diag = .{};
    const c = try parse("# made by ztk bundle\nboot text\r\nallow event,clock\n\nrestart 5\nnet dhcp\nrotate 90\nscale 1.5\nmain /app/kiosk.tcl\n", &d);
    try std.testing.expectEqual(Boot.text, c.boot);
    try std.testing.expectEqualStrings("event,clock", c.allow);
    try std.testing.expectEqual(@as(u8, 5), c.restart.count);
    try std.testing.expectEqual(Net.dhcp, c.net);
    try std.testing.expectEqual(@as(u16, 90), c.rotate);
    try std.testing.expectEqual(@as(u16, 150), c.scale);
    try std.testing.expectEqualStrings("/app/kiosk.tcl", c.main);
    try std.testing.expectEqualStrings("/runtime/ztk", c.runtime);
    const e = try parse("", &d);
    try std.testing.expectEqual(Boot.gui, e.boot);
    try std.testing.expectEqual(@as(u8, 3), e.restart.count);
}

test "bootconf: each error names its line" {
    const cases = [_]struct { []const u8, usize, []const u8 }{
        .{ "boot gui\nbooot text\n", 2, "unknown key" },
        .{ "boot gui\nboot text\n", 2, "a second line of the key" },
        .{ "boot\n", 1, "no value" },
        .{ "boot tv\n", 1, "boot is gui or text" },
        .{ "main app.tcl\n", 1, "a path from the root with no space" },
        .{ "allow exec;rm\n", 1, "allow is names of capabilities with commas" },
        .{ "restart 0\n", 1, "restart is always, never, or a count from 1 to 255" },
        .{ "restart sometimes\n", 1, "restart is always, never, or a count from 1 to 255" },
        .{ "rotate 45\n", 1, "rotate is 0, 90, 180, or 270" },
        .{ "\n\nscale 9\n", 3, "scale is a number from 0.5 to 4" },
        .{ "net wifi\n", 1, "net is none or dhcp" },
    };
    for (cases) |cs| {
        var d: Diag = .{};
        try std.testing.expectError(error.BadConf, parse(cs[0], &d));
        try std.testing.expectEqual(cs[1], d.line);
        try std.testing.expectEqualStrings(cs[2], d.msg);
    }
}

test "bootconf: format gives the text that parse reads back" {
    var buf: [256]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    const c: Conf = .{ .boot = .text, .allow = "event", .restart = .never, .net = .dhcp, .rotate = 180, .scale = 125, .main = "/app/x.tcl" };
    try format(&w, c);
    try std.testing.expectEqualStrings("boot text\nmain /app/x.tcl\nallow event\nrestart never\nnet dhcp\nrotate 180\nscale 1.25\n", w.buffered());
    var d: Diag = .{};
    const back = try parse(w.buffered(), &d);
    try std.testing.expectEqual(c.boot, back.boot);
    try std.testing.expectEqualStrings(c.allow, back.allow);
    try std.testing.expectEqual(c.restart, back.restart);
    try std.testing.expectEqual(c.scale, back.scale);
    w = .fixed(&buf);
    try format(&w, .{});
    try std.testing.expectEqualStrings("boot gui\n", w.buffered());
}

test "bootconf: the command line of the runtime" {
    var buf: [4][]const u8 = undefined;
    const a = argv(.{ .allow = "event,clock" }, &buf);
    try std.testing.expectEqual(@as(usize, 4), a.len);
    try std.testing.expectEqualStrings("/runtime/ztk", a[0]);
    try std.testing.expectEqualStrings("--allow", a[1]);
    try std.testing.expectEqualStrings("/app/main.tcl", a[3]);
    try std.testing.expectEqual(@as(usize, 2), argv(.{}, &buf).len);
}

test "bootconf: the step after an end of the runtime" {
    const ms = std.time.ms_per_s;
    try std.testing.expectEqual(Next.power_off, decide(.always, 0, 0, &.{}));
    try std.testing.expectEqual(Next.restart, decide(.always, 1, 0, &.{}));
    try std.testing.expectEqual(Next.stop, decide(.never, 1, 0, &.{}));
    // 3 in one minute: the third end stops.
    try std.testing.expectEqual(Next.restart, decide(.{ .count = 3 }, 1, 10 * ms, &.{}));
    try std.testing.expectEqual(Next.restart, decide(.{ .count = 3 }, 1, 20 * ms, &.{10 * ms}));
    try std.testing.expectEqual(Next.stop, decide(.{ .count = 3 }, 1, 30 * ms, &.{ 10 * ms, 20 * ms }));
    // An end older than one minute does not count.
    try std.testing.expectEqual(Next.restart, decide(.{ .count = 3 }, 1, 90 * ms, &.{ 10 * ms, 80 * ms }));
}
