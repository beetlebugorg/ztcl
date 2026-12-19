//! The optional `ztcl::location` command (capability `location`): the
//! position of a phone (docs/dev/device-apis.md, stage 2).
//!
//!   ztcl::location status
//!   ztcl::location request -command SCRIPT
//!   ztcl::location get ?-accuracy A? ?-timeout MS? -command SCRIPT
//!   ztcl::location watch ?-accuracy A? ?-distance M? ?-interval MS? -command SCRIPT
//!   ztcl::location cancel HANDLE
//!
//! The services come from `locate` and `location_status` of
//! `Interp.hosts.device`, the table of `device.zig`, and the handles,
//! the sink, and the event loop are those of `device.zig`. A handle of
//! `request` ends at the answer of the user, a handle of `get` at its
//! reading, and each handle at an error. `-timeout` gives the deadline of
//! a `get`: the event loop runs its script with `{error timeout}` and
//! stops it.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const interp = @import("interp/interp.zig");
const value = @import("value.zig");
const device = @import("device.zig");
const Interp = interp.Interp;
const Value = value.Value;
const Error = interp.Error;

/// The longest `-timeout` and `-interval`: one hour.
pub const max_ms = 3_600_000;

pub fn register(it: *Interp) std.mem.Allocator.Error!void {
    try it.register("ztcl::location", cmdLocation);
}

fn unavailable(it: *Interp) Error {
    return it.failCode("ZTCL LOCATION UNAVAILABLE", "the location is not available on this platform", .{});
}

fn milliseconds(it: *Interp, v: Value, what: []const u8) Error!u32 {
    const n = try it.int(v);
    if (n < 0 or n > max_ms) return it.failCode("ZTCL LOCATION VALUE", "bad {s} \"{d}\": must be 0 to {d} milliseconds", .{ what, n, max_ms });
    return @intCast(n);
}

const usage_request = "ztcl::location request -command script";
const usage_get = "ztcl::location get ?-accuracy best|balanced|low? ?-timeout ms? -command script";
const usage_watch = "ztcl::location watch ?-accuracy best|balanced|low? ?-distance meters? ?-interval ms? -command script";

fn cmdLocation(it: *Interp, argv: []const Value, _: ?*interp.Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("ztcl::location subcommand ?arg ...?");
    const sub = try it.str(argv[1]);
    const eql = std.mem.eql;
    const host = it.hosts.device;
    if (eql(u8, sub, "status")) {
        if (argv.len != 2) return it.wrongArgs("ztcl::location status");
        const f = (host orelse return unavailable(it)).location_status orelse return unavailable(it);
        const st = f(host.?.ctx) orelse return unavailable(it);
        return value.newList(it.alloc(), &.{ .{ .str = "permission" }, .{ .str = @tagName(st.permission) }, .{ .str = "enabled" }, .{ .int = @intFromBool(st.enabled) } });
    }
    if (eql(u8, sub, "cancel")) {
        if (argv.len != 3) return it.wrongArgs("ztcl::location cancel handle");
        return device.cancel(it, try it.str(argv[2]), "location", "ZTCL LOCATION HANDLE");
    }
    var what: device.Locate = undefined;
    var usage: []const u8 = undefined;
    if (eql(u8, sub, "request")) {
        what = .{ .kind = .request };
        usage = usage_request;
    } else if (eql(u8, sub, "get")) {
        what = .{ .kind = .get };
        usage = usage_get;
    } else if (eql(u8, sub, "watch")) {
        what = .{ .kind = .watch };
        usage = usage_watch;
    } else return it.failCode("TCL LOOKUP SUBCOMMAND", "unknown or ambiguous subcommand \"{s}\": must be cancel, get, request, status, or watch", .{sub});

    // The options, each with a value; -command is required.
    var script: ?Value = null;
    var timeout: ?u32 = null;
    var i: usize = 2;
    while (i < argv.len) : (i += 2) {
        const opt = try it.str(argv[i]);
        if (i + 1 >= argv.len) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"{s}\"", .{usage});
        const v = argv[i + 1];
        if (eql(u8, opt, "-command")) {
            script = v;
        } else if (what.kind != .request and eql(u8, opt, "-accuracy")) {
            what.accuracy = try device.enumArg(device.Accuracy, it, v, "accuracy", "best, balanced, or low");
        } else if (what.kind == .get and eql(u8, opt, "-timeout")) {
            timeout = try milliseconds(it, v, "timeout");
        } else if (what.kind == .watch and eql(u8, opt, "-distance")) {
            const d = value.parseDouble(try it.str(v)) orelse return it.fail("expected floating-point number but got \"{s}\"", .{try it.str(v)});
            if (!(d >= 0 and d <= 1e7)) return it.failCode("ZTCL LOCATION VALUE", "bad distance \"{s}\": must be 0 to 10000000 meters", .{try it.str(v)});
            what.distance = d;
        } else if (what.kind == .watch and eql(u8, opt, "-interval")) {
            what.interval = try milliseconds(it, v, "interval");
        } else {
            const names = switch (what.kind) {
                .request => "-command",
                .get => "-accuracy, -command, or -timeout",
                .watch => "-accuracy, -command, -distance, or -interval",
            };
            return it.fail("bad option \"{s}\": must be {s}", .{ opt, names });
        }
    }
    const cmd = script orelse return it.failCode("TCL WRONGARGS", "wrong # args: should be \"{s}\"", .{usage});

    const f = (host orelse return unavailable(it)).locate orelse return unavailable(it);
    var entry: device.Entry = .{ .script = "", .ends = switch (what.kind) {
        .request => .at_permission,
        .get => .at_location,
        .watch => .never,
    } };
    if (timeout) |ms| {
        const eh = it.hosts.event orelse return it.fail("-timeout needs the event loop", .{});
        entry.deadline = eh.now(eh.ctx) + @as(i64, ms) * 1000;
    }
    const Start = struct {
        f: @TypeOf(f),
        ctx: ?*anyopaque,
        what: device.Locate,
        fn go(x: @This(), sink: *device.Sink, h: u32) bool {
            return x.f(x.ctx, sink, h, x.what);
        }
    };
    const h = try device.open(it, cmd, entry, Start{ .f = f, .ctx = host.?.ctx, .what = what }, Start.go) orelse return unavailable(it);
    return .{ .str = try std.fmt.allocPrint(it.alloc(), "location{d}", .{h}) };
}

// ---- Tests, with a fake host ----

const Fake = struct {
    sink: ?*device.Sink = null,
    handle: u32 = 0,
    what: ?device.Locate = null,
    stopped: u32 = 0,
    permission: device.Permission = .undetermined,

    fn status(ctx: ?*anyopaque) ?device.LocationStatus {
        const f: *Fake = @ptrCast(@alignCast(ctx.?));
        return .{ .permission = f.permission, .enabled = true };
    }
    fn locate(ctx: ?*anyopaque, sink: *device.Sink, handle: u32, what: device.Locate) bool {
        const f: *Fake = @ptrCast(@alignCast(ctx.?));
        f.sink = sink;
        f.handle = handle;
        f.what = what;
        return true;
    }
    fn stop(ctx: ?*anyopaque, handle: u32) void {
        const f: *Fake = @ptrCast(@alignCast(ctx.?));
        f.stopped = handle;
    }
    fn post(f: *Fake, r: device.Reading) void {
        f.sink.?.post(f.handle, r);
    }
};

var fake_clock: i64 = 0;
fn fakeNow(_: ?*anyopaque) i64 {
    return fake_clock;
}
fn fakeSleep(_: ?*anyopaque, micros: i64) void {
    fake_clock += micros;
}

fn fakeInterp(it: *Interp, fake: *Fake) !void {
    try it.init(std.testing.allocator);
    it.hosts.event = .{ .now = fakeNow, .sleep = fakeSleep };
    it.hosts.device = .{ .ctx = fake, .location_status = Fake.status, .locate = Fake.locate, .stop = Fake.stop };
    try it.allow(@backingInt(interp.Capability.location) | @backingInt(interp.Capability.event));
}

const paris: device.Location = .{ .latitude = 48.85837, .longitude = 2.29448, .accuracy = 5, .altitude = 35, .vaccuracy = 3, .time = 1700000000000 };

test "location: status, and request ends at the answer" {
    var fake: Fake = .{};
    var it: Interp = undefined;
    try fakeInterp(&it, &fake);
    defer it.deinit();
    try std.testing.expectEqualStrings("permission undetermined enabled 1", try it.str(try it.eval("ztcl::location status")));
    try std.testing.expectEqualStrings("location1", try it.str(try it.eval("ztcl::location request -command {lappend ::got}")));
    try std.testing.expect(fake.what.?.kind == .request);
    fake.post(.{ .permission = .granted });
    try std.testing.expectEqualStrings("{permission granted}", try it.str(try it.eval("vwait ::got; set ::got")));
    try std.testing.expectEqual(@as(u32, 1), fake.stopped);
    // After the answer the handle is gone: a late reading runs no script.
    fake.post(.{ .permission = .denied });
    try std.testing.expectEqualStrings("1", try it.str(try it.eval("update; llength $::got")));
}

test "location: get ends at its reading, and watch keeps on" {
    var fake: Fake = .{};
    var it: Interp = undefined;
    try fakeInterp(&it, &fake);
    defer it.deinit();
    _ = try it.eval("ztcl::location get -accuracy balanced -command {lappend ::got}");
    try std.testing.expectEqual(device.Accuracy.balanced, fake.what.?.accuracy);
    // A permission event is not for a get.
    fake.post(.{ .permission = .granted });
    fake.post(.{ .location = paris });
    try std.testing.expectEqualStrings("{latitude 48.85837 longitude 2.29448 altitude 35.0 vaccuracy 3.0 accuracy 5.0 time 1700000000000}", try it.str(try it.eval("vwait ::got; set ::got")));
    try std.testing.expectEqual(fake.handle, fake.stopped);

    _ = try it.eval("set ::got {}; set h [ztcl::location watch -distance 10 -interval 1000 -command {lappend ::got}]");
    try std.testing.expectEqual(@as(?f64, 10), fake.what.?.distance);
    try std.testing.expectEqual(@as(?u32, 1000), fake.what.?.interval);
    fake.post(.{ .location = .{ .latitude = 1, .longitude = 2, .accuracy = 100, .speed = 1.5, .course = 90, .time = 5 } });
    fake.post(.{ .location = .{ .latitude = 1.5, .longitude = 2, .accuracy = 100, .time = 6 } });
    try std.testing.expectEqualStrings("2", try it.str(try it.eval("update; llength $::got")));
    try std.testing.expectEqualStrings("latitude 1.0 longitude 2.0 accuracy 100.0 speed 1.5 course 90.0 time 5", try it.str(try it.eval("lindex $::got 0")));
    // An error ends a watch too.
    fake.post(.{ .failure = .denied });
    try std.testing.expectEqualStrings("error denied", try it.str(try it.eval("update; lindex $::got end")));
    try std.testing.expectEqual(fake.handle, fake.stopped);
    _ = try it.eval("ztcl::location cancel $h");
}

test "location: the timeout of get" {
    var fake: Fake = .{};
    var it: Interp = undefined;
    try fakeInterp(&it, &fake);
    defer it.deinit();
    _ = try it.eval("ztcl::location get -timeout 100 -command {set ::got}");
    try std.testing.expectEqualStrings("error timeout", try it.str(try it.eval("vwait ::got; set ::got")));
    try std.testing.expectEqual(fake.handle, fake.stopped);
}

test "location: the errors of the arguments and of a host with no service" {
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(interp.Capability.location));
    const cases = [_][2][]const u8{
        .{ "ztcl::location status", "the location is not available on this platform" },
        .{ "ztcl::location get -command x", "the location is not available on this platform" },
        .{ "ztcl::location get", "wrong # args: should be \"" ++ usage_get ++ "\"" },
        .{ "ztcl::location get -command", "wrong # args: should be \"" ++ usage_get ++ "\"" },
        .{ "ztcl::location get -accuracy gps -command x", "bad accuracy \"gps\": must be best, balanced, or low" },
        .{ "ztcl::location get -distance 5 -command x", "bad option \"-distance\": must be -accuracy, -command, or -timeout" },
        .{ "ztcl::location request -accuracy best -command x", "bad option \"-accuracy\": must be -command" },
        .{ "ztcl::location watch -distance -1 -command x", "bad distance \"-1\": must be 0 to 10000000 meters" },
        .{ "ztcl::location watch -interval 4000000 -command x", "bad interval \"4000000\": must be 0 to 3600000 milliseconds" },
        .{ "ztcl::location cancel device1", "bad handle \"device1\"" },
        .{ "ztcl::location bogus", "unknown or ambiguous subcommand \"bogus\": must be cancel, get, request, status, or watch" },
    };
    for (cases) |c| {
        _ = it.eval(c[0]) catch {};
        try std.testing.expectEqualStrings(c[1], try it.str(it.result));
    }
}
