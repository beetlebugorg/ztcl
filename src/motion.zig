//! The optional `ztcl::motion` command (capability `sensors`): the
//! motion sensors of a phone (docs/dev/device-apis.md, stage 2).
//!
//!   ztcl::motion has accelerometer|gyroscope|rotation|heading
//!   ztcl::motion watch KIND ?-interval MS? -command SCRIPT
//!   ztcl::motion cancel HANDLE
//!
//! The services come from `motion_has` and `motion` of
//! `Interp.hosts.device`, the table of `device.zig`, and the handles,
//! the sink, and the event loop are those of `device.zig`. The host
//! converts each reading to the units and axes of the design: m/s² with
//! gravity, rad/s, a quaternion in the frame east, north, up, and
//! degrees from north. A watch runs until `cancel`, an error of the
//! host, or the end of the interpreter.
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

/// The interval of a watch with no `-interval`, and its range.
pub const default_ms = 100;
pub const min_ms = 10;
pub const max_ms = 60_000;

pub fn register(it: *Interp) std.mem.Allocator.Error!void {
    try it.register("ztcl::motion", cmdMotion);
}

fn unavailable(it: *Interp, kind: device.MotionKind) Error {
    return it.failCode("ZTCL MOTION UNAVAILABLE", "the {s} is not available on this platform", .{@tagName(kind)});
}

const usage_watch = "ztcl::motion watch accelerometer|gyroscope|rotation|heading ?-interval ms? -command script";
const kinds = "accelerometer, gyroscope, rotation, or heading";

fn cmdMotion(it: *Interp, argv: []const Value, _: ?*interp.Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("ztcl::motion subcommand ?arg ...?");
    const sub = try it.str(argv[1]);
    const eql = std.mem.eql;
    const host = it.hosts.device;
    if (eql(u8, sub, "has")) {
        if (argv.len != 3) return it.wrongArgs("ztcl::motion has kind");
        const kind = try device.enumArg(device.MotionKind, it, argv[2], "sensor", kinds);
        const h = host orelse return .{ .int = 0 };
        const f = h.motion_has orelse return .{ .int = 0 };
        return .{ .int = @intFromBool(h.motion != null and f(h.ctx, kind)) };
    }
    if (eql(u8, sub, "cancel")) {
        if (argv.len != 3) return it.wrongArgs("ztcl::motion cancel handle");
        return device.cancel(it, try it.str(argv[2]), "motion", "ZTCL MOTION HANDLE");
    }
    if (!eql(u8, sub, "watch")) return it.failCode("TCL LOOKUP SUBCOMMAND", "unknown or ambiguous subcommand \"{s}\": must be cancel, has, or watch", .{sub});
    if (argv.len < 3) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"{s}\"", .{usage_watch});
    const kind = try device.enumArg(device.MotionKind, it, argv[2], "sensor", kinds);
    var script: ?Value = null;
    var interval: u32 = default_ms;
    var i: usize = 3;
    while (i < argv.len) : (i += 2) {
        const opt = try it.str(argv[i]);
        if (i + 1 >= argv.len) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"{s}\"", .{usage_watch});
        const v = argv[i + 1];
        if (eql(u8, opt, "-command")) {
            script = v;
        } else if (eql(u8, opt, "-interval")) {
            const n = try it.int(v);
            if (n < min_ms or n > max_ms) return it.failCode("ZTCL MOTION VALUE", "bad interval \"{d}\": must be {d} to {d} milliseconds", .{ n, min_ms, max_ms });
            interval = @intCast(n);
        } else return it.fail("bad option \"{s}\": must be -command or -interval", .{opt});
    }
    const cmd = script orelse return it.failCode("TCL WRONGARGS", "wrong # args: should be \"{s}\"", .{usage_watch});
    const h = host orelse return unavailable(it, kind);
    const f = h.motion orelse return unavailable(it, kind);
    if (h.motion_has) |has| if (!has(h.ctx, kind)) return unavailable(it, kind);
    const Start = struct {
        f: @TypeOf(f),
        ctx: ?*anyopaque,
        kind: device.MotionKind,
        interval: u32,
        fn go(x: @This(), sink: *device.Sink, handle: u32) bool {
            return x.f(x.ctx, sink, handle, x.kind, x.interval);
        }
    };
    const handle = try device.open(it, cmd, .{ .script = "" }, Start{ .f = f, .ctx = h.ctx, .kind = kind, .interval = interval }, Start.go) orelse return unavailable(it, kind);
    return .{ .str = try std.fmt.allocPrint(it.alloc(), "motion{d}", .{handle}) };
}

// ---- Tests, with a fake host ----

const Fake = struct {
    sink: ?*device.Sink = null,
    handle: u32 = 0,
    kind: ?device.MotionKind = null,
    interval: u32 = 0,
    stopped: u32 = 0,

    fn has(_: ?*anyopaque, kind: device.MotionKind) bool {
        return kind != .heading;
    }
    fn motion(ctx: ?*anyopaque, sink: *device.Sink, handle: u32, kind: device.MotionKind, interval: u32) bool {
        const f: *Fake = @ptrCast(@alignCast(ctx.?));
        f.sink = sink;
        f.handle = handle;
        f.kind = kind;
        f.interval = interval;
        return true;
    }
    fn stop(ctx: ?*anyopaque, handle: u32) void {
        const f: *Fake = @ptrCast(@alignCast(ctx.?));
        f.stopped = handle;
    }
};

fn fakeNow(_: ?*anyopaque) i64 {
    return 0;
}
fn fakeSleep(_: ?*anyopaque, _: i64) void {}

test "motion: has, watch, the dicts, and cancel" {
    var fake: Fake = .{};
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    it.hosts.event = .{ .now = fakeNow, .sleep = fakeSleep };
    it.hosts.device = .{ .ctx = &fake, .motion_has = Fake.has, .motion = Fake.motion, .stop = Fake.stop };
    try it.allow(@backingInt(interp.Capability.sensors) | @backingInt(interp.Capability.event));
    try std.testing.expectEqualStrings("1 0", try it.str(try it.eval("list [ztcl::motion has gyroscope] [ztcl::motion has heading]")));
    try std.testing.expectEqualStrings("motion1", try it.str(try it.eval("set h [ztcl::motion watch accelerometer -command {lappend ::got}]")));
    try std.testing.expectEqual(device.MotionKind.accelerometer, fake.kind.?);
    try std.testing.expectEqual(@as(u32, default_ms), fake.interval);
    fake.sink.?.post(fake.handle, .{ .motion = .{ .time = 7, .value = .{ .accelerometer = .{ .x = 0, .y = 0, .z = 9.80665 } } } });
    fake.sink.?.post(fake.handle, .{ .motion = .{ .time = 8, .value = .{ .accelerometer = .{ .x = 0.5, .y = 0, .z = 9.80665 } } } });
    try std.testing.expectEqualStrings("{x 0.0 y 0.0 z 9.80665 time 7} {x 0.5 y 0.0 z 9.80665 time 8}", try it.str(try it.eval("update; set ::got")));
    _ = try it.eval("ztcl::motion cancel $h; set ::got {}");
    try std.testing.expectEqual(@as(u32, 1), fake.stopped);

    _ = try it.eval("ztcl::motion watch rotation -interval 20 -command {lappend ::got}");
    try std.testing.expectEqual(@as(u32, 20), fake.interval);
    fake.sink.?.post(fake.handle, .{ .motion = .{ .time = 9, .value = .{ .rotation = .{ .x = 0, .y = 0, .z = 0, .w = 1 } } } });
    fake.sink.?.post(fake.handle, .{ .motion = .{ .time = 10, .value = .{ .heading = .{ .magnetic = 90, .accuracy = 5, .true = 92 } } } });
    try std.testing.expectEqualStrings("{x 0.0 y 0.0 z 0.0 w 1.0 time 9} {magnetic 90.0 accuracy 5.0 true 92.0 time 10}", try it.str(try it.eval("update; set ::got")));
}

test "motion: the errors of the arguments and of a host with no service" {
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(interp.Capability.sensors));
    try std.testing.expectEqualStrings("0", try it.str(try it.eval("ztcl::motion has accelerometer")));
    const cases = [_][2][]const u8{
        .{ "ztcl::motion watch gyroscope -command x", "the gyroscope is not available on this platform" },
        .{ "ztcl::motion watch", "wrong # args: should be \"" ++ usage_watch ++ "\"" },
        .{ "ztcl::motion watch gyroscope", "wrong # args: should be \"" ++ usage_watch ++ "\"" },
        .{ "ztcl::motion has compass", "bad sensor \"compass\": must be accelerometer, gyroscope, rotation, or heading" },
        .{ "ztcl::motion watch gyroscope -interval 5 -command x", "bad interval \"5\": must be 10 to 60000 milliseconds" },
        .{ "ztcl::motion watch gyroscope -distance 5 -command x", "bad option \"-distance\": must be -command or -interval" },
        .{ "ztcl::motion cancel location1", "bad handle \"location1\"" },
        .{ "ztcl::motion bogus", "unknown or ambiguous subcommand \"bogus\": must be cancel, has, or watch" },
    };
    for (cases) |c| {
        _ = it.eval(c[0]) catch {};
        try std.testing.expectEqualStrings(c[1], try it.str(it.result));
    }
}
