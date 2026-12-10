//! The events of the audio session of iOS and the lock screen for the
//! output of `coreaudio.zig` (docs/dev/audio-engine.md, section 6, stage
//! 4, #1141).
//!
//! `Events.start` adds two observers of `NSNotificationCenter` for the
//! shared `AVAudioSession`: the interruption notification (a call, Siri,
//! an alarm) and the route change notification (headphones in or out).
//! It adds a target to five commands of `MPRemoteCommandCenter` (play,
//! pause, toggle, next track, previous track): the buttons of the lock
//! screen and of headphones. Each handler is an Objective-C block, a
//! stack block whose `Block_copy` the runtime makes when it keeps it: the
//! copy holds the same pointer to Zig data. A handler reads the keys of
//! the notification, turns them into a `device.AudioEvent`
//! (`interruptionOf`, `reasonOf`, `outputOf`), and posts it to the sink of
//! the stream, which takes a post from any thread. `Events.stop` removes
//! the observers and the targets before the stream goes.
//!
//! `nowPlaying` fills `MPNowPlayingInfoCenter` with the title, the
//! artist, the album, and the duration, or clears it for an empty title.
//!
//! The runtime, AVFAudio, and MediaPlayer load with `dlopen`, as in
//! `coreaudio.zig`, so the build needs no SDK. Each part does nothing off
//! iOS. The maps from the values of iOS to the events are plain functions
//! with unit tests; the rest needs a device.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const device = @import("../device.zig");

const is_ios = builtin.os.tag == .ios;

// ---- The maps, with no device ----

/// The event of an interruption notification: `kind` is the value of
/// `AVAudioSessionInterruptionTypeKey` (1 began, 0 ended), `reason` the
/// value of `AVAudioSessionInterruptionReasonKey` (0 with no key), and
/// `options` the value of `AVAudioSessionInterruptionOptionKey`, whose bit 0 is
/// ShouldResume.
pub fn interruptionOf(kind: usize, reason: usize, options: usize) device.AudioEvent {
    if (kind == 1) return .{ .interruption_began = reasonOfInterruption(reason) };
    return .{ .interruption_ended = .{ .may_resume = options & 1 != 0 } };
}

/// The reason of an interruption from the value of
/// `AVAudioSessionInterruptionReasonKey`: 1 appWasSuspended, 2
/// builtInMicMuted, and 4 routeDisconnected (iOS 17). 0 (default), 3
/// (sceneWasBackgrounded, visionOS), and an unknown value give `none`.
pub fn reasonOfInterruption(reason: usize) device.InterruptionReason {
    return switch (reason) {
        1 => .suspended,
        2 => .mic,
        4 => .route,
        else => .none,
    };
}

/// The reason of a route change (`AVAudioSessionRouteChangeReason`):
/// 1 NewDeviceAvailable, 2 OldDeviceUnavailable, 3 CategoryChange, and
/// 4 Override; the rest (wake from sleep, no route for the category, a
/// change of the configuration) is `other`.
pub fn reasonOf(code: usize) device.RouteReason {
    return switch (code) {
        1 => .new,
        2 => .old,
        3 => .category,
        4 => .override,
        else => .other,
    };
}

/// The port types of AVFAudio, by the name of their constant, and the
/// output of each. The receiver is the speaker at the ear.
const ports = [_]struct { [:0]const u8, device.RouteOutput }{
    .{ "AVAudioSessionPortBuiltInSpeaker", .speaker },
    .{ "AVAudioSessionPortBuiltInReceiver", .speaker },
    .{ "AVAudioSessionPortHeadphones", .headphones },
    .{ "AVAudioSessionPortLineOut", .headphones },
    .{ "AVAudioSessionPortBluetoothA2DP", .bluetooth },
    .{ "AVAudioSessionPortBluetoothHFP", .bluetooth },
    .{ "AVAudioSessionPortBluetoothLE", .bluetooth },
    .{ "AVAudioSessionPortAirPlay", .airplay },
    .{ "AVAudioSessionPortHDMI", .hdmi },
    .{ "AVAudioSessionPortUSBAudio", .usb },
};

/// The output of the port at index `i` of `ports`, or `other` for none.
pub fn outputOf(i: ?usize) device.RouteOutput {
    const at = i orelse return .other;
    return if (at < ports.len) ports[at][1] else .other;
}

/// The commands of `MPRemoteCommandCenter`, by the name of their getter.
const commands = [_]struct { [:0]const u8, device.Remote }{
    .{ "playCommand", .play },
    .{ "pauseCommand", .pause },
    .{ "togglePlayPauseCommand", .toggle },
    .{ "nextTrackCommand", .next },
    .{ "previousTrackCommand", .previous },
};

/// The latency of the output in ms: the latency of the route and one
/// buffer of the session, in seconds.
pub fn leadMs(output_latency: f64, io_buffer: f64) u32 {
    const ms = (output_latency + io_buffer) * 1000;
    if (!(ms > 0)) return 0;
    return @intFromFloat(@min(@round(ms), 10_000));
}

// ---- The runtime of Objective-C ----

const Id = ?*anyopaque;
const Sel = ?*anyopaque;

/// `dlopen` and `dlsym` of libc on iOS; elsewhere nothing loads, so a
/// build with no libc needs none.
const dl = if (is_ios) struct {
    extern "c" fn dlopen(path: [*:0]const u8, mode: c_int) ?*anyopaque;
    extern "c" fn dlsym(handle: ?*anyopaque, name: [*:0]const u8) ?*anyopaque;
} else struct {
    fn dlopen(_: [*:0]const u8, _: c_int) ?*anyopaque {
        return null;
    }
    fn dlsym(_: ?*anyopaque, _: [*:0]const u8) ?*anyopaque {
        return null;
    }
};
const dlopen = dl.dlopen;
const dlsym = dl.dlsym;

const Rt = struct {
    get_class: *const fn ([*:0]const u8) callconv(.c) Id,
    sel: *const fn ([*:0]const u8) callconv(.c) Sel,
    send: *const anyopaque,
    pool_push: *const fn () callconv(.c) ?*anyopaque,
    pool_pop: *const fn (?*anyopaque) callconv(.c) void,
    stack_block: *anyopaque,
    av: *anyopaque,
    mp: *anyopaque,

    /// Sends `name` to `obj` with `args`, as a function of type `F`.
    fn call(r: *const Rt, comptime F: type, obj: Id, name: [*:0]const u8, args: anytype) @typeInfo(F).@"fn".return_type.? {
        const f: *const F = @ptrCast(@alignCast(r.send));
        return @call(.auto, f, .{ obj, r.sel(name) } ++ args);
    }

    fn get(r: *const Rt, obj: Id, name: [*:0]const u8) Id {
        return r.call(fn (Id, Sel) callconv(.c) Id, obj, name, .{});
    }

    /// The `NSString` of a constant of a framework, or null.
    fn constant(lib: *anyopaque, name: [*:0]const u8) Id {
        const p: *const Id = @ptrCast(@alignCast(dlsym(lib, name) orelse return null));
        return p.*;
    }
};

var rt_once: std.atomic.Value(u8) = .init(0);
var rt: ?Rt = null;

/// Loads the runtime and the frameworks at the first use. Null when one
/// does not load.
fn runtime() ?*const Rt {
    if (comptime !is_ios) return null;
    if (rt_once.load(.acquire) == 2) return if (rt) |*r| r else null;
    const objc = dlopen("/usr/lib/libobjc.A.dylib", 1) orelse return null;
    const system = dlopen("/usr/lib/libSystem.B.dylib", 1) orelse return null;
    rt = .{
        .get_class = @ptrCast(@alignCast(dlsym(objc, "objc_getClass") orelse return null)),
        .sel = @ptrCast(@alignCast(dlsym(objc, "sel_registerName") orelse return null)),
        .send = dlsym(objc, "objc_msgSend") orelse return null,
        .pool_push = @ptrCast(@alignCast(dlsym(objc, "objc_autoreleasePoolPush") orelse return null)),
        .pool_pop = @ptrCast(@alignCast(dlsym(objc, "objc_autoreleasePoolPop") orelse return null)),
        .stack_block = dlsym(system, "_NSConcreteStackBlock") orelse return null,
        .av = dlopen("/System/Library/Frameworks/AVFAudio.framework/AVFAudio", 1) orelse return null,
        .mp = dlopen("/System/Library/Frameworks/MediaPlayer.framework/MediaPlayer", 1) orelse return null,
    };
    rt_once.store(2, .release);
    return &rt.?;
}

/// A block on the stack: a function of the C calling convention with the
/// block as its first parameter, and a pointer to Zig data. The runtime
/// copies it with `Block_copy` when it keeps it.
fn Block(comptime Ctx: type) type {
    return extern struct {
        isa: *anyopaque,
        flags: i32 = 0,
        reserved: i32 = 0,
        invoke: *const anyopaque,
        descriptor: *const Descriptor,
        ctx: *Ctx,

        const Self = @This();
        const Descriptor = extern struct { reserved: usize = 0, size: usize };
        const desc: Descriptor = .{ .size = @sizeOf(Self) };

        fn init(r: *const Rt, ctx: *Ctx, invoke: *const anyopaque) Self {
            return .{ .isa = r.stack_block, .invoke = invoke, .descriptor = &desc, .ctx = ctx };
        }
    };
}

// ---- The events ----

/// The observers and the targets of one output. It must not move between
/// `start` and `stop`: the handlers keep a pointer to it.
pub const Events = struct {
    /// The stream of the output; null outside `start` and `stop`, so a
    /// late handler posts nothing.
    stream: std.atomic.Value(?*const device.AudioStream) = .init(null),
    observers: [2]Id = .{ null, null },
    remotes: [commands.len]Remote = undefined,
    /// True between `start` and `stop`: `remotes` holds the targets.
    started: bool = false,

    const Remote = struct { events: *Events, which: device.Remote, command: Id = null, token: Id = null };

    /// Starts to post the events of the session and of the lock screen
    /// to `stream`. Does nothing off iOS.
    pub fn start(e: *Events, stream: *const device.AudioStream) void {
        const r = runtime() orelse return;
        e.stop();
        e.stream.store(stream, .release);
        const pool = r.pool_push();
        defer r.pool_pop(pool);
        const center = r.get(r.get_class("NSNotificationCenter"), "defaultCenter");
        const session = r.get(r.get_class("AVAudioSession"), "sharedInstance");
        const names = [_][*:0]const u8{ "AVAudioSessionInterruptionNotification", "AVAudioSessionRouteChangeNotification" };
        const handlers = [_]*const anyopaque{ @ptrCast(&onInterruption), @ptrCast(&onRoute) };
        for (names, handlers, &e.observers) |name, h, *slot| {
            const n = Rt.constant(r.av, name) orelse continue;
            var b = Block(Events).init(r, e, h);
            const token = r.call(fn (Id, Sel, Id, Id, Id, *Block(Events)) callconv(.c) Id, center, "addObserverForName:object:queue:usingBlock:", .{ n, session, null, &b });
            // The center keeps the token in its own autorelease: the
            // observer stays until `removeObserver:`.
            if (token != null) _ = r.get(token, "retain");
            slot.* = token;
        }
        e.started = true;
        const cc = r.get(r.get_class("MPRemoteCommandCenter"), "sharedCommandCenter");
        for (commands, &e.remotes) |c, *slot| {
            slot.* = .{ .events = e, .which = c[1] };
            const command = r.get(cc, c[0].ptr);
            if (command == null) continue;
            var b = Block(Remote).init(r, slot, @ptrCast(&onRemote));
            const token = r.call(fn (Id, Sel, *Block(Remote)) callconv(.c) Id, command, "addTargetWithHandler:", .{&b});
            if (token != null) _ = r.get(token, "retain");
            slot.command = command;
            slot.token = token;
        }
    }

    /// Removes the observers and the targets of `start`. After it, no
    /// handler posts to the stream.
    pub fn stop(e: *Events) void {
        const r = runtime() orelse return;
        e.stream.store(null, .release);
        const pool = r.pool_push();
        defer r.pool_pop(pool);
        const center = r.get(r.get_class("NSNotificationCenter"), "defaultCenter");
        for (&e.observers) |*o| if (o.*) |token| {
            _ = r.call(fn (Id, Sel, Id) callconv(.c) void, center, "removeObserver:", .{token});
            _ = r.get(token, "release");
            o.* = null;
        };
        if (!e.started) return;
        e.started = false;
        for (&e.remotes) |*slot| if (slot.token) |token| {
            _ = r.call(fn (Id, Sel, Id) callconv(.c) void, slot.command, "removeTarget:", .{token});
            _ = r.get(token, "release");
            slot.token = null;
        };
    }

    fn post(e: *Events, ev: device.AudioEvent) void {
        if (e.stream.load(.acquire)) |st| st.event(ev);
    }

    /// The value of `key`, a constant of AVFAudio, in the user info of
    /// the notification `note`, as an unsigned integer; 0 for none.
    fn number(r: *const Rt, note: Id, key: [*:0]const u8) usize {
        const info = r.get(note, "userInfo");
        const k = Rt.constant(r.av, key) orelse return 0;
        const n = r.call(fn (Id, Sel, Id) callconv(.c) Id, info, "objectForKey:", .{k});
        if (n == null) return 0;
        return r.call(fn (Id, Sel) callconv(.c) usize, n, "unsignedIntegerValue", .{});
    }

    fn onInterruption(b: *Block(Events), note: Id) callconv(.c) void {
        const r = runtime() orelse return;
        const pool = r.pool_push();
        defer r.pool_pop(pool);
        const kind = number(r, note, "AVAudioSessionInterruptionTypeKey");
        const options = number(r, note, "AVAudioSessionInterruptionOptionKey");
        // The key of iOS 14.5 and later; with no key, 0 (default).
        const reason = number(r, note, "AVAudioSessionInterruptionReasonKey");
        b.ctx.post(interruptionOf(kind, reason, options));
    }

    fn onRoute(b: *Block(Events), note: Id) callconv(.c) void {
        const r = runtime() orelse return;
        const pool = r.pool_push();
        defer r.pool_pop(pool);
        const reason = reasonOf(number(r, note, "AVAudioSessionRouteChangeReasonKey"));
        const session = r.get(r.get_class("AVAudioSession"), "sharedInstance");
        // The first output of the route that the session has now.
        const outs = r.get(r.get(session, "currentRoute"), "outputs");
        const first = r.get(outs, "firstObject");
        const kind = if (first != null) r.get(first, "portType") else null;
        var at: ?usize = null;
        if (kind != null) for (ports, 0..) |p, i| {
            const c = Rt.constant(r.av, p[0]) orelse continue;
            if (r.call(fn (Id, Sel, Id) callconv(.c) u8, kind, "isEqualToString:", .{c}) != 0) {
                at = i;
                break;
            }
        };
        const latency = r.call(fn (Id, Sel) callconv(.c) f64, session, "outputLatency", .{});
        const buffer = r.call(fn (Id, Sel) callconv(.c) f64, session, "IOBufferDuration", .{});
        b.ctx.post(.{ .route = .{ .output = outputOf(at), .reason = reason, .lead_ms = leadMs(latency, buffer) } });
    }

    /// The handler of a command of the lock screen. It gives
    /// MPRemoteCommandHandlerStatusSuccess (0).
    fn onRemote(b: *Block(Remote), _: Id) callconv(.c) isize {
        b.ctx.events.post(.{ .remote = b.ctx.which });
        return 0;
    }
};

// ---- Now Playing ----

/// Shows `info` on the lock screen (`MPNowPlayingInfoCenter`), or
/// clears it for an empty title. False off iOS, or when the runtime does
/// not load.
pub fn nowPlaying(info: *const device.NowPlaying) bool {
    const r = runtime() orelse return false;
    const pool = r.pool_push();
    defer r.pool_pop(pool);
    const center = r.get(r.get_class("MPNowPlayingInfoCenter"), "defaultCenter");
    if (center == null) return false;
    const set = fn (Id, Sel, Id) callconv(.c) void;
    if (info.title.len == 0) {
        r.call(set, center, "setNowPlayingInfo:", .{null});
        return true;
    }
    const dict = r.get(r.get_class("NSMutableDictionary"), "dictionary");
    const put = fn (Id, Sel, Id, Id) callconv(.c) void;
    const texts = [_]struct { [*:0]const u8, []const u8 }{
        .{ "MPMediaItemPropertyTitle", info.title },
        .{ "MPMediaItemPropertyArtist", info.artist },
        .{ "MPMediaItemPropertyAlbumTitle", info.album },
    };
    for (texts) |t| {
        if (t[1].len == 0) continue;
        const key = Rt.constant(r.mp, t[0]) orelse continue;
        const s = r.call(fn (Id, Sel, [*]const u8, usize, usize) callconv(.c) Id, r.get(r.get_class("NSString"), "alloc"), "initWithBytes:length:encoding:", .{ t[1].ptr, t[1].len, 4 });
        if (s == null) continue;
        r.call(put, dict, "setObject:forKey:", .{ s, key });
        _ = r.get(s, "release");
    }
    const numbers = [_]struct { [*:0]const u8, f64 }{
        .{ "MPMediaItemPropertyPlaybackDuration", info.duration },
        .{ "MPNowPlayingInfoPropertyPlaybackRate", 1 },
    };
    for (numbers) |n| {
        if (n[1] <= 0) continue;
        const key = Rt.constant(r.mp, n[0]) orelse continue;
        const v = r.call(fn (Id, Sel, f64) callconv(.c) Id, r.get_class("NSNumber"), "numberWithDouble:", .{n[1]});
        r.call(put, dict, "setObject:forKey:", .{ v, key });
    }
    r.call(set, center, "setNowPlayingInfo:", .{dict});
    return true;
}

// ---- Tests ----

test "coreaudio session: the events of the notifications of iOS (#1141)" {
    const t = std.testing;
    try t.expectEqual(device.InterruptionReason.none, interruptionOf(1, 0, 0).interruption_began);
    try t.expectEqual(device.InterruptionReason.suspended, interruptionOf(1, 1, 0).interruption_began);
    try t.expectEqual(device.InterruptionReason.mic, interruptionOf(1, 2, 0).interruption_began);
    try t.expectEqual(device.InterruptionReason.none, interruptionOf(1, 3, 0).interruption_began);
    try t.expectEqual(device.InterruptionReason.route, interruptionOf(1, 4, 0).interruption_began);
    try t.expectEqual(device.InterruptionReason.none, interruptionOf(1, 99, 0).interruption_began);
    try t.expectEqual(true, interruptionOf(0, 0, 1).interruption_ended.may_resume);
    try t.expectEqual(false, interruptionOf(0, 4, 0).interruption_ended.may_resume);
    try t.expectEqual(device.RouteReason.new, reasonOf(1));
    try t.expectEqual(device.RouteReason.old, reasonOf(2));
    try t.expectEqual(device.RouteReason.category, reasonOf(3));
    try t.expectEqual(device.RouteReason.override, reasonOf(4));
    try t.expectEqual(device.RouteReason.other, reasonOf(0));
    try t.expectEqual(device.RouteReason.other, reasonOf(8));
    try t.expectEqual(device.RouteOutput.speaker, outputOf(0));
    try t.expectEqual(device.RouteOutput.headphones, outputOf(2));
    try t.expectEqual(device.RouteOutput.bluetooth, outputOf(4));
    try t.expectEqual(device.RouteOutput.other, outputOf(null));
    try t.expectEqual(device.RouteOutput.other, outputOf(99));
    try t.expectEqual(@as(u32, 12), leadMs(0.0067, 0.0053));
    try t.expectEqual(@as(u32, 0), leadMs(std.math.nan(f64), 0));
    try t.expectEqual(@as(u32, 0), leadMs(-1, 0));
    // Each output of a port, and each remote command, is in its table.
    for (std.enums.values(device.RouteOutput)) |o| {
        if (o == .other) continue;
        for (ports) |p| {
            if (p[1] == o) break;
        } else return error.TestUnexpectedResult;
    }
    for (std.enums.values(device.Remote)) |c| {
        for (commands) |x| {
            if (x[1] == c) break;
        } else return error.TestUnexpectedResult;
    }
    // Off iOS each part does nothing.
    if (!is_ios) {
        var e: Events = .{};
        e.stop();
        try t.expect(!nowPlaying(&.{ .title = "x" }));
    }
}
