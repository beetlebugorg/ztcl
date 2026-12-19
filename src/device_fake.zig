//! A fixed host of the device APIs (`device.zig`): `ztcl::device`,
//! `ztcl::location`, `ztcl::motion`, and `ztcl::audio` give the same answers in each
//! run, with no phone. The `ztcl` program turns it on with `--fake-device`, so
//! the examples of the docs run in the doc tests, and an embedder can
//! give it to its own tests.
//!
//! Each call answers at once, from the thread of the call:
//!
//! - `battery` is 80 % and charging, and `network` is Wi-Fi.
//! - A watch of the battery posts 80, 81, and 82 %, and a watch of the
//!   network posts Wi-Fi, cellular (metered), and Wi-Fi.
//! - The permission of the location is granted and the service is on.
//!   `request` posts `granted`; `get` posts one position in Detroit;
//!   `watch` posts three positions, each about 11 m north of the last.
//! - Each motion sensor exists, and a watch posts three readings, one
//!   `interval` apart: the phone lies flat and face up, and turns slowly
//!   about the vertical axis.
//! - Vibration and haptics do nothing and succeed.
//! - A DNS-SD browse of any type finds the services `Studio A` and
//!   `Studio B`, and a resolve gives `NAME.local.` (spaces as hyphens,
//!   lower case), port 8080, and the TXT record `path=/songs`. The
//!   embedder still lists the types (`Interp.hosts.services_allow`).
//! - Each audio session exists. A sound ends at once with `done`, and a
//!   sound of `-loop 0` plays until `stop`; the volume changes.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const device = @import("device.zig");

/// The table of the fake host.
pub const host: device.Host = .{
    .battery = battery,
    .network = network,
    .vibrate = vibrate,
    .haptic = haptic,
    .watch = watch,
    .stop = stop,
    .location_status = locationStatus,
    .locate = locate,
    .motion_has = motionHas,
    .motion = motion,
    .session = session,
    .play = play,
    .volume = volume,
    .services_browse = servicesBrowse,
    .services_resolve = servicesResolve,
};

fn servicesBrowse(_: ?*anyopaque, q: *@import("services.zig").Queue, handle: u32, kind: []const u8, domain: []const u8) bool {
    q.found(handle, "Studio A", kind, domain);
    q.found(handle, "Studio B", kind, domain);
    return true;
}

fn servicesResolve(_: ?*anyopaque, q: *@import("services.zig").Queue, handle: u32, name: []const u8, _: []const u8, _: []const u8) bool {
    var buf: [80]u8 = undefined;
    if (name.len > 63) {
        q.failed(handle, "no such service");
        return true;
    }
    for (name, 0..) |c, i| buf[i] = if (c == ' ') '-' else std.ascii.toLower(c);
    @memcpy(buf[name.len..][0..7], ".local.");
    q.resolved(handle, name, buf[0 .. name.len + 7], 8080, "\x0bpath=/songs");
    return true;
}

/// The time of the first reading: 2026-01-01 00:00:00 UTC, in
/// milliseconds of the epoch.
pub const start_ms: i64 = 1767225600000;

fn battery(_: ?*anyopaque) ?device.Battery {
    return .{ .level = 80, .state = .charging };
}

fn network(_: ?*anyopaque) ?device.Network {
    return .{ .connected = true, .kind = .wifi };
}

fn vibrate(_: ?*anyopaque, _: []const u32) bool {
    return true;
}

fn haptic(_: ?*anyopaque, _: device.Haptic) bool {
    return true;
}

fn watch(_: ?*anyopaque, sink: *device.Sink, handle: u32, what: device.Watched) bool {
    switch (what) {
        .battery => for ([_]i32{ 80, 81, 82 }) |level| sink.post(handle, .{ .battery = .{ .level = level, .state = .charging } }),
        .network => for ([_]device.Network{
            .{ .connected = true, .kind = .wifi },
            .{ .connected = true, .kind = .cellular, .metered = true },
            .{ .connected = true, .kind = .wifi },
        }) |n| sink.post(handle, .{ .network = n }),
    }
    return true;
}

fn stop(_: ?*anyopaque, _: u32) void {}

fn locationStatus(_: ?*anyopaque) ?device.LocationStatus {
    return .{ .permission = .granted, .enabled = true };
}

/// The position `step` of a watch: 0.0001 degrees of latitude, about
/// 11 m, north of the last one, 1 s later.
fn place(step: u32) device.Location {
    const k: f64 = @floatFromInt(step);
    return .{
        .latitude = 42.3314 + 0.0001 * k,
        .longitude = -83.0458,
        .accuracy = 5,
        .altitude = 190,
        .vaccuracy = 3,
        .speed = if (step == 0) 0 else 11.1,
        .course = 0,
        .time = start_ms + 1000 * @as(i64, step),
    };
}

fn locate(_: ?*anyopaque, sink: *device.Sink, handle: u32, what: device.Locate) bool {
    switch (what.kind) {
        .request => sink.post(handle, .{ .permission = .granted }),
        .get => sink.post(handle, .{ .location = place(0) }),
        .watch => for (0..3) |s| sink.post(handle, .{ .location = place(@intCast(s)) }),
    }
    return true;
}

fn motionHas(_: ?*anyopaque, _: device.MotionKind) bool {
    return true;
}

fn motion(_: ?*anyopaque, sink: *device.Sink, handle: u32, kind: device.MotionKind, interval: u32) bool {
    for (0..3) |s| {
        const k: f64 = @floatFromInt(s);
        // A turn of 0.1 rad/s about z: 30° in each reading of the heading.
        const half = 0.2617993877991494 * k / 2;
        sink.post(handle, .{ .motion = .{
            .time = @intCast(1000 + interval * s),
            .value = switch (kind) {
                .accelerometer => .{ .accelerometer = .{ .x = 0, .y = 0, .z = 9.81 } },
                .gyroscope => .{ .gyroscope = .{ .x = 0, .y = 0, .z = 0.1 } },
                .rotation => .{ .rotation = .{ .x = 0, .y = 0, .z = @sin(half), .w = @cos(half) } },
                .heading => .{ .heading = .{ .magnetic = 30 * k, .accuracy = 5 } },
            },
        } });
    }
    return true;
}

fn session(_: ?*anyopaque, _: device.Session) bool {
    return true;
}

fn play(_: ?*anyopaque, sink: *device.Sink, handle: u32, sound: *const device.Sound) bool {
    if (sound.plays != 0) sink.post(handle, .{ .sound = .done });
    return true;
}

fn volume(_: ?*anyopaque, _: u32, _: f32) bool {
    return true;
}

test "device_fake: the readings of each service" {
    const it_mod = @import("interp/interp.zig");
    var it: it_mod.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    @import("testkit.zig").fakeEvents(&it);
    it.hosts.device = host;
    try it.allow(@backingInt(it_mod.Capability.device) | @backingInt(it_mod.Capability.location) | @backingInt(it_mod.Capability.sensors) | @backingInt(it_mod.Capability.event));
    try std.testing.expectEqualStrings("level 80 state charging", try it.str(try it.eval("ztcl::device battery")));
    try std.testing.expectEqualStrings("80 81 82", try it.str(try it.eval(
        \\set got {}
        \\set h [ztcl::device watch battery -command {apply {{d} {lappend ::got [dict get $d level]}}}]
        \\update
        \\ztcl::device cancel $h
        \\set got
    )));
    try std.testing.expectEqualStrings("42.3314 -83.0458", try it.str(try it.eval(
        \\ztcl::location get -command {apply {{d} {set ::fix [list [dict get $d latitude] [dict get $d longitude]]}}}
        \\vwait ::fix
        \\set fix
    )));
}

test "device_fake: DNS-SD browse and resolve (#2183)" {
    const it_mod = @import("interp/interp.zig");
    var it: it_mod.Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    @import("testkit.zig").fakeEvents(&it);
    it.hosts.device = host;
    try it.allow(@backingInt(it_mod.Capability.device) | @backingInt(it_mod.Capability.event));
    // The embedder lists no type: each type is refused.
    try std.testing.expectError(error.TclError, it.eval("ztcl::device services browse _stemstudio._tcp -command list"));
    try std.testing.expectEqualStrings("service type \"_stemstudio._tcp\" is not allowed: the embedder lists the types", try it.str(it.result));
    const list = [_][]const u8{"_stemstudio._tcp"};
    it.hosts.services_allow = &list;
    try std.testing.expectEqualStrings("{found {Studio A} type _stemstudio._tcp domain local.} {found {Studio B} type _stemstudio._tcp domain local.}", try it.str(try it.eval(
        \\set got {}
        \\set h [ztcl::device services browse _stemstudio._tcp -command {lappend ::got}]
        \\update
        \\ztcl::device cancel $h
        \\set got
    )));
    try std.testing.expectEqualStrings("resolved {Studio A} host studio-a.local. port 8080 txt {path /songs}", try it.str(try it.eval(
        \\ztcl::device services resolve {Studio A} _stemstudio._tcp -command {set ::res}
        \\vwait ::res
        \\set res
    )));
}
