//! The optional `ztcl::audio` command (capability `audio`): sounds of a
//! phone, and its audio session (docs/dev/device-apis.md).
//!
//!   ztcl::audio session ?ambient|playback|solo?
//!   ztcl::audio play FILE|-data BYTES ?-volume V? ?-loop COUNT? ?-command SCRIPT?
//!   ztcl::audio stop HANDLE
//!   ztcl::audio volume HANDLE ?V?
//!
//! The services come from `Interp.hosts.device` (`device.zig`): `session`,
//! `play`, `volume`, and `stop`. The host gets the bytes of an audio file
//! and decodes them. ztcl reads FILE with the `open` and `read` of the
//! script, so a sound file follows the root folder and the capabilities
//! of the interpreter, and the host opens no path.
//!
//! A sound is a handle of `device.zig`, as a watch of `ztcl::location`:
//! the host posts its end to the sink, and the event loop runs the
//! script of `-command` with `{status done}` or `{status error}`, and
//! ends the handle. `stop` ends the handle at once and queues
//! `{status stopped}` (`device.finishWith`), so a later end from the host
//! runs no script.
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

/// The most bytes of one sound, and the most plays of `-loop`.
pub const max_bytes = 64 << 20;
pub const max_plays = 1000;

pub fn register(it: *Interp) std.mem.Allocator.Error!void {
    try it.register("ztcl::audio", cmdAudio);
}

fn unavailable(it: *Interp, what: []const u8) Error {
    return it.failCode("ZTCL AUDIO UNAVAILABLE", "{s} is not available on this platform", .{what});
}

fn volumeArg(it: *Interp, v: Value) Error!f32 {
    const x = try it.real(v);
    if (!(x >= 0 and x <= 1)) return it.failCode("ZTCL AUDIO VALUE", "bad volume \"{s}\": must be 0.0 to 1.0", .{try it.str(v)});
    return @floatCast(x);
}

fn handleArg(it: *Interp, v: Value) Error!u32 {
    const text = try it.str(v);
    if (std.mem.startsWith(u8, text, "audio")) {
        if (std.fmt.parseInt(u32, text["audio".len..], 10)) |h| return h else |_| {}
    }
    return it.failCode("ZTCL AUDIO HANDLE", "bad handle \"{s}\"", .{text});
}

/// The bytes of FILE, with the `open` and `read` of the script.
fn readFile(it: *Interp, path: Value) Error![]const u8 {
    if (it.findCommand("open") == null) return it.failCode("ZTCL AUDIO FILE", "a sound file needs the capability channels: use -data", .{});
    var script: std.ArrayList(u8) = .empty;
    try script.appendSlice(it.alloc(), "apply {{p} {set f [open $p rb]; try {read $f} finally {close $f}}} ");
    try value.appendElement(it.alloc(), &script, try it.str(path), false);
    const got = try it.eval(script.items);
    return @import("more.zig").bytesOf(it, got);
}

fn volumeText(it: *Interp, x: f32) Error!Value {
    return .{ .str = try std.fmt.allocPrint(it.alloc(), "{d}", .{@as(f64, @floatCast(x))}) };
}

fn cmdAudio(it: *Interp, argv: []const Value, _: ?*interp.Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("ztcl::audio subcommand ?arg ...?");
    const sub = try it.str(argv[1]);
    // The sound input: the capability `mic` registers its commands.
    if (std.mem.eql(u8, sub, "listen") or std.mem.eql(u8, sub, "inputs")) {
        const name = if (sub[0] == 'l') "ztcl::audio::listen" else "ztcl::audio::inputs";
        if (it.findCommand(name) == null) return it.failCode("ZTCL AUDIO CAPABILITY", "a sound input needs the capability \"mic\"", .{});
        var words = try it.alloc().alloc(Value, argv.len - 1);
        words[0] = .{ .str = name };
        @memcpy(words[1..], argv[2..]);
        return it.callWords(words);
    }
    if (std.mem.eql(u8, sub, "stop") and argv.len == 3) {
        if (try @import("audio/mic.zig").stop(it, try it.str(argv[2]))) |v| return v;
    }
    // The audio engine: its subcommands, and `play` of a sound and
    // `stop` of a voice of it.
    if (try @import("audio/cmd.zig").dispatch(it, sub, argv[2..], readFile)) |v| return v;
    const host = it.hosts.device;
    const eql = std.mem.eql;
    if (eql(u8, sub, "session")) {
        if (argv.len > 3) return it.wrongArgs("ztcl::audio session ?ambient|playback|solo?");
        if (argv.len == 2) return .{ .str = @tagName(if (it.device) |s| s.session else .ambient) };
        const name = try it.str(argv[2]);
        const kind = std.meta.stringToEnum(device.Session, name) orelse return it.fail("bad session \"{s}\": must be ambient, playback, or solo", .{name});
        const f = (host orelse return unavailable(it, "the audio session")).session orelse return unavailable(it, "the audio session");
        if (!f(host.?.ctx, kind)) return unavailable(it, "the audio session");
        (try device.state(it)).session = kind;
        return .{ .str = @tagName(kind) };
    }
    if (eql(u8, sub, "play")) {
        const usage = "ztcl::audio play file|-data bytes ?-volume v? ?-loop count? ?-command script?";
        if (argv.len < 3) return it.wrongArgs(usage);
        var i: usize = 3;
        var data: ?Value = null;
        if (eql(u8, try it.str(argv[2]), "-data")) {
            if (argv.len < 4) return it.wrongArgs(usage);
            data = argv[3];
            i = 4;
        }
        if ((argv.len - i) % 2 != 0) return it.wrongArgs(usage);
        var sound: device.Sound = .{ .bytes = "" };
        var script: []const u8 = "";
        while (i < argv.len) : (i += 2) {
            const opt = try it.str(argv[i]);
            if (eql(u8, opt, "-volume")) {
                sound.volume = try volumeArg(it, argv[i + 1]);
            } else if (eql(u8, opt, "-loop")) {
                const n = try it.int(argv[i + 1]);
                if (n < 0 or n > max_plays) return it.failCode("ZTCL AUDIO VALUE", "bad loop count \"{d}\": must be 0 to {d}", .{ n, max_plays });
                sound.plays = @intCast(n);
            } else if (eql(u8, opt, "-command")) {
                script = try it.str(argv[i + 1]);
            } else return it.fail("bad option \"{s}\": must be -command, -loop, or -volume", .{opt});
        }
        // A host with no player of its own plays the file on the engine
        // (ztcl#1140), as CoreAudio does on macOS.
        const engine_cmd = @import("audio/cmd.zig");
        if ((host == null or host.?.play == null) and engine_cmd.canPlayFile(it)) {
            const src: [2]Value = if (data) |d| .{ .{ .str = "-data" }, d } else .{ argv[2], Value.empty };
            return engine_cmd.playFile(it, if (data != null) src[0..2] else src[0..1], sound.volume, sound.plays, .{ .str = script }, readFile);
        }
        const f = (host orelse return unavailable(it, "audio")).play orelse return unavailable(it, "audio");
        sound.bytes = if (data) |d| try @import("more.zig").bytesOf(it, d) else try readFile(it, argv[2]);
        if (sound.bytes.len == 0) return it.failCode("ZTCL AUDIO VALUE", "a sound has no bytes", .{});
        if (sound.bytes.len > max_bytes) return it.failCode("ZTCL AUDIO VALUE", "a sound has more than {d} bytes", .{max_bytes});
        const Start = struct {
            f: *const fn (ctx: ?*anyopaque, sink: *device.Sink, handle: u32, sound: *const device.Sound) bool,
            ctx: ?*anyopaque,
            sound: *const device.Sound,
            fn go(x: @This(), sink: *device.Sink, h: u32) bool {
                return x.f(x.ctx, sink, h, x.sound);
            }
        };
        const h = try device.open(it, .{ .str = script }, .{ .script = "", .volume = sound.volume }, Start{ .f = f, .ctx = host.?.ctx, .sound = &sound }, Start.go) orelse
            return it.failCode("ZTCL AUDIO FAILED", "the sound did not play", .{});
        return .{ .str = try std.fmt.allocPrint(it.alloc(), "audio{d}", .{h}) };
    }
    if (eql(u8, sub, "stop")) {
        if (argv.len != 3) return it.wrongArgs("ztcl::audio stop handle");
        try device.finishWith(it, try handleArg(it, argv[2]), .{ .sound = .stopped });
        return .{ .str = "" };
    }
    if (eql(u8, sub, "volume")) {
        if (argv.len != 3 and argv.len != 4) return it.wrongArgs("ztcl::audio volume handle ?value?");
        const h = try handleArg(it, argv[2]);
        const s = it.device orelse return it.failCode("ZTCL AUDIO HANDLE", "no sound \"{s}\"", .{try it.str(argv[2])});
        const p = s.scripts.getPtr(h) orelse return it.failCode("ZTCL AUDIO HANDLE", "no sound \"{s}\"", .{try it.str(argv[2])});
        if (argv.len == 3) return volumeText(it, p.volume);
        const x = try volumeArg(it, argv[3]);
        const f = (host orelse return unavailable(it, "the volume of a sound")).volume orelse return unavailable(it, "the volume of a sound");
        if (!f(host.?.ctx, h, x)) return unavailable(it, "the volume of a sound");
        p.volume = x;
        return volumeText(it, x);
    }
    return it.failCode("TCL LOOKUP SUBCOMMAND", "unknown or ambiguous subcommand \"{s}\": must be cget, configure, info, inputs, listen, load, pattern, play, position, render, session, stop, tempo, unload, or volume", .{sub});
}

// ---- Tests, with a fake host ----

const Fake = struct {
    session: ?device.Session = null,
    sink: ?*device.Sink = null,
    handle: u32 = 0,
    len: usize = 0,
    first: u8 = 0,
    volume: f32 = 0,
    plays: u32 = 0,
    stopped: u32 = 0,

    fn of(ctx: ?*anyopaque) *Fake {
        return @ptrCast(@alignCast(ctx.?));
    }
    fn setSession(ctx: ?*anyopaque, kind: device.Session) bool {
        of(ctx).session = kind;
        return true;
    }
    fn play(ctx: ?*anyopaque, sink: *device.Sink, handle: u32, sound: *const device.Sound) bool {
        const f = of(ctx);
        f.* = .{ .session = f.session, .sink = sink, .handle = handle, .len = sound.bytes.len, .first = sound.bytes[0], .volume = sound.volume, .plays = sound.plays, .stopped = f.stopped };
        return true;
    }
    fn setVolume(ctx: ?*anyopaque, _: u32, level: f32) bool {
        of(ctx).volume = level;
        return true;
    }
    fn stop(ctx: ?*anyopaque, handle: u32) void {
        of(ctx).stopped = handle;
    }
};

fn fakeInterp(it: *Interp, fake: *Fake) !void {
    try it.init(std.testing.allocator);
    @import("testkit.zig").fakeEvents(it);
    it.hosts.device = .{ .ctx = fake, .session = Fake.setSession, .play = Fake.play, .volume = Fake.setVolume, .stop = Fake.stop };
    try it.allow(@backingInt(interp.Capability.audio) | @backingInt(interp.Capability.event));
}

test "audio: the session, a sound of bytes, its volume, and its end" {
    var fake: Fake = .{};
    var it: Interp = undefined;
    try fakeInterp(&it, &fake);
    defer it.deinit();
    try std.testing.expectEqualStrings("ambient playback playback", try it.str(try it.eval("list [ztcl::audio session] [ztcl::audio session playback] [ztcl::audio session]")));
    try std.testing.expectEqual(device.Session.playback, fake.session.?);
    try std.testing.expectEqualStrings("audio1", try it.str(try it.eval("set h [ztcl::audio play -data [binary format a4 RIFF] -volume 0.5 -loop 3 -command {lappend ::got}]")));
    try std.testing.expectEqual(@as(usize, 4), fake.len);
    try std.testing.expectEqual(@as(u8, 'R'), fake.first);
    try std.testing.expectEqual(@as(f32, 0.5), fake.volume);
    try std.testing.expectEqual(@as(u32, 3), fake.plays);
    try std.testing.expectEqualStrings("0.5 0.25 0.25", try it.str(try it.eval("list [ztcl::audio volume $h] [ztcl::audio volume $h 0.25] [ztcl::audio volume $h]")));
    try std.testing.expectEqual(@as(f32, 0.25), fake.volume);
    // The end of the sound, as from a thread of the host. A second end
    // runs no script.
    fake.sink.?.post(fake.handle, .{ .sound = .done });
    fake.sink.?.post(fake.handle, .{ .sound = .@"error" });
    try std.testing.expectEqualStrings("{status done}", try it.str(try it.eval("vwait ::got; update; set ::got")));
    try std.testing.expectEqualStrings("no sound \"audio1\"", try it.str(try it.eval("catch {ztcl::audio volume $h} m; set m")));
}

test "audio: stop runs the script with stopped, and drops the end of the host" {
    var fake: Fake = .{};
    var it: Interp = undefined;
    try fakeInterp(&it, &fake);
    defer it.deinit();
    _ = try it.eval("set h [ztcl::audio play -data x -loop 0 -command {lappend ::got}]");
    try std.testing.expectEqual(@as(u32, 0), fake.plays);
    _ = try it.eval("ztcl::audio stop $h");
    try std.testing.expectEqual(fake.handle, fake.stopped);
    fake.sink.?.post(fake.handle, .{ .sound = .done });
    try std.testing.expectEqualStrings("{status stopped}", try it.str(try it.eval("vwait ::got; update; set ::got")));
    // A stop of a sound that ended is no error.
    _ = try it.eval("ztcl::audio stop $h");
}

test "audio: the errors of the arguments and of a host with no service" {
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(interp.Capability.audio));
    const cases = [_][2][]const u8{
        .{ "ztcl::audio play -data x", "audio is not available on this platform" },
        .{ "ztcl::audio session solo", "the audio session is not available on this platform" },
        .{ "ztcl::audio session", "ambient" },
        .{ "ztcl::audio session loud", "bad session \"loud\": must be ambient, playback, or solo" },
        .{ "ztcl::audio play -data x -volume 2", "bad volume \"2\": must be 0.0 to 1.0" },
        .{ "ztcl::audio play -data x -loop -1", "bad loop count \"-1\": must be 0 to 1000" },
        .{ "ztcl::audio play -data x -speed 2", "bad option \"-speed\": must be -command, -loop, or -volume" },
        .{ "ztcl::audio stop x1", "bad handle \"x1\"" },
        .{ "ztcl::audio volume audio4", "no sound \"audio4\"" },
        .{ "ztcl::audio bogus", "unknown or ambiguous subcommand \"bogus\": must be cget, configure, info, inputs, listen, load, pattern, play, position, render, session, stop, tempo, unload, or volume" },
    };
    for (cases) |c| {
        const got = it.eval(c[0]) catch it.result;
        try std.testing.expectEqualStrings(c[1], try it.str(got));
    }
    // A file needs the commands of the channels.
    var fake: Fake = .{};
    it.hosts.device = .{ .ctx = &fake, .play = Fake.play };
    _ = it.eval("ztcl::audio play beep.wav") catch {};
    try std.testing.expectEqualStrings("a sound file needs the capability channels: use -data", try it.str(it.result));
}
