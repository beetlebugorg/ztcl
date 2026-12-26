//! The subcommands of `ztcl::audio` for the audio engine, stage 1 of
//! docs/dev/audio-engine.md: the engine, its sounds, and its voices,
//! with the device `offline`.
//!
//!   ztcl::audio configure ?-device none|default|offline? ?-rate HZ? ?-latency MS? ?-command SCRIPT?
//!                         ?-interruption pause|resume? ?-nowplaying DICT?
//!   ztcl::audio cget OPTION
//!   ztcl::audio load FILE|-data BYTES|-wave SHAPE ?OPTION VALUE ...?   -> sound1
//!   ztcl::audio unload SOUND
//!   ztcl::audio play SOUND ?-in MS|-at FRAME? ?-gain G? ?-pan P? ?-choke GROUP? ?-command SCRIPT?   -> voice2
//!   ztcl::audio stop VOICE ?-in MS|-at FRAME?
//!   ztcl::audio pattern TRACKS ?OPTION VALUE ...?   -> pattern3
//!   ztcl::audio tempo PATTERN BPM ?-bar N|-at FRAME?
//!   ztcl::audio stop PATTERN ?-in MS|-at FRAME?
//!   ztcl::audio configure ID ?OPTION? ?VALUE OPTION VALUE ...?
//!   ztcl::audio cget ID OPTION
//!   ztcl::audio position ?-heard? ?PATTERN?
//!   ztcl::audio render MS ?-format s16|f32?
//!   ztcl::audio info ?ID?
//!
//! The ids share the counter of the handles of `device.zig`: `sound1`,
//! `voice2`. A voice is a handle there, so its `-command` runs from the
//! event loop with `{status done}` or `{status stopped}` appended, as a
//! sound of the host does. A pattern is no handle: the engine posts its
//! beats on a ring, and `drain` queues the `-command` of each beat for
//! the event loop with `device.queue`. The interpreter builds the tracks
//! of a pattern and gives them to the engine, which gives them back on
//! a ring after a swap or the end, so the audio thread frees no memory.
//!
//! With the device `offline` the engine runs on the thread of the
//! interpreter: `render` mixes the frames and gives their bytes, and the
//! events and the freed sounds come back at once. The device `default`
//! is the sound output of the host (`Host.audio_open`, section 9 of the
//! design): the host calls `render` of the engine from its audio thread,
//! and the event loop reads the events of the engine (`poll`). A host
//! with no `audio_open` gives `ZTCL AUDIO UNAVAILABLE`.
//!
//! The host posts the events of the audio session (section 6 of the
//! design) to the sink of `device.zig` with the handle 0, and `event`
//! applies each one before the `-command` of the engine runs with it:
//! an interruption pauses the output, its end starts it again with
//! `-interruption resume` when the system allows it, and an output that
//! goes away (headphones out) pauses it, as Apple's guideline asks.
//! `configure -device default` on a paused engine starts it again. The
//! voices and the patterns wait while the output is paused, since no
//! thread renders. The memory of the engine and of each sound comes from the
//! counting allocator of the interpreter, so it counts in its memory
//! limit; `render` spends one compute unit for each block of 64 frames
//! of each voice, and one for each block with no voice.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const interp = @import("../interp/interp.zig");
const value = @import("../value.zig");
const device = @import("../device.zig");
const engine_mod = @import("engine.zig");
const sound = @import("sound.zig");
const Interp = interp.Interp;
const Value = value.Value;
const Error = interp.Error;
const Engine = engine_mod.Engine;
const Sound = engine_mod.Sound;
const Opts = engine_mod.Opts;
const Tracks = engine_mod.Tracks;
const Track = engine_mod.Track;
const Step = engine_mod.Step;

pub const Device = enum { none, default, offline };
pub const Policy = enum { pause, @"resume" };

/// A voice of the engine, as the interpreter keeps it. `owned`: a voice of `play
/// FILE`, whose sound the end of the voice unloads.
const VoiceInfo = struct { sound: u32, gain: f32, pan: f32, owned: bool = false };

pub const State = struct {
    engine: ?*Engine = null,
    device: Device = .none,
    rate: u32 = 48000,
    latency: f64 = 10,
    /// The voices of the engine (`configure -voices`).
    nvoices: u32 = engine_mod.max_voices,
    /// `configure -schedule`: the plays that can wait, and the size of
    /// the buffer that the engine has now (0 before the first play).
    schedule: u32 = engine_mod.default_scheduled,
    schedule_cap: usize = 0,
    command: []const u8 = "",
    sounds: std.AutoArrayHashMapUnmanaged(u32, *Sound) = .empty,
    voices: std.AutoArrayHashMapUnmanaged(u32, VoiceInfo) = .empty,
    patterns: std.AutoArrayHashMapUnmanaged(u32, PatInfo) = .empty,
    /// The stream that the host of the device `default` keeps, and what
    /// the host gave. `live` is true between `audio_open` and
    /// `audio_close`.
    stream: device.AudioStream = undefined,
    info: device.AudioInfo = .{ .rate = 0, .buffer = 0, .latency_ms = 0 },
    live: bool = false,
    /// The lost buffers of the output (`Host.audio_late`) that an `xrun`
    /// event already gave.
    late: u32 = 0,
    /// The lead of the last event `route` of the host, in ms; null
    /// until one comes. It wins over the latency of `info`.
    route_lead: ?u32 = null,
    /// True while an interruption or a lost output holds the output.
    paused: bool = false,
    interruption: Policy = .pause,
    /// The category of the audio session of iOS (`-category`).
    category: device.AudioCategory = .playback,
    /// The dict of `-nowplaying`, as the script gave it.
    nowplaying: []const u8 = "",
    /// The name of the output of the host for `-device NAME` (the device
    /// `default` with a name), or empty for the default output.
    name: []const u8 = "",
};

/// The render of the audio thread of the host.
fn renderOnDevice(p: *anyopaque, out: []f32, _: u64) void {
    const e: *Engine = @ptrCast(@alignCast(p));
    e.render(out);
}

/// Stops the sound device of the host: after this no thread renders.
fn closeDevice(it: *Interp, s: *State) void {
    if (!s.live) return;
    if (it.hosts.device) |h| if (h.audio_close) |f| f(h.ctx);
    s.live = false;
    s.paused = false;
    if (it.device) |d| d.audio_live = false;
}

/// Holds the output of the host and keeps the stream.
fn pauseDevice(it: *Interp, s: *State) void {
    if (!s.live or s.paused) return;
    if (it.hosts.device) |h| if (h.audio_pause) |f| f(h.ctx);
    s.paused = true;
}

/// Starts the output of `pauseDevice` again. False when the system does
/// not let it play.
fn resumeDevice(it: *Interp, s: *State) bool {
    if (!s.paused) return true;
    const h = it.hosts.device orelse return false;
    const f = h.audio_resume orelse return false;
    if (!f(h.ctx)) return false;
    s.paused = false;
    return true;
}

/// An event of the audio session, from `device.serve`: applies the
/// policy, then gives the `-command` of the engine to run with it.
fn event(it: *Interp, p: *anyopaque, ev: device.AudioEvent) Error![]const u8 {
    const s: *State = @ptrCast(@alignCast(p));
    switch (ev) {
        .interruption_began => pauseDevice(it, s),
        .interruption_ended => |x| if (x.may_resume and s.interruption == .@"resume") {
            _ = resumeDevice(it, s);
        },
        .route => |r| {
            if (r.lead_ms > 0) s.route_lead = r.lead_ms;
            if (r.reason == .old) pauseDevice(it, s);
        },
        .remote, .xrun => {},
    }
    return s.command;
}

/// For the event loop while the engine plays on the device: reads the
/// events of the engine. True when it queued a script.
fn poll(it: *Interp, p: *anyopaque) Error!bool {
    const s: *State = @ptrCast(@alignCast(p));
    postLate(it, s);
    return drain(it, s);
}

/// Posts the buffers that the output lost since the last poll as an
/// event `{xrun COUNT}` of the engine (ztcl#1140). The event loop runs
/// the `-command` of the engine with it, as for the events of the host.
fn postLate(it: *Interp, s: *State) void {
    if (!s.live) return;
    const h = it.hosts.device orelse return;
    const f = h.audio_late orelse return;
    const n = f(h.ctx);
    if (n == s.late) return;
    const lost = n -% s.late;
    s.late = n;
    const d = it.device orelse return;
    d.sink.post(device.engine_handle, .{ .audio = .{ .xrun = lost } });
}

/// The longest `render`: 10 minutes.
pub const max_render_ms = 600_000;
const block = 256;

fn gpa(it: *Interp) std.mem.Allocator {
    return it.counter.allocator();
}

pub fn state(it: *Interp) Error!*State {
    const d = try device.state(it);
    if (d.audio) |p| return @ptrCast(@alignCast(p));
    const s = try gpa(it).create(State);
    s.* = .{};
    d.audio = s;
    d.audio_close = close;
    return s;
}

/// Frees the engine and the sounds, when the interpreter ends.
fn close(it: *Interp, p: *anyopaque) void {
    const s: *State = @ptrCast(@alignCast(p));
    const a = gpa(it);
    closeDevice(it, s);
    endPatterns(it, s);
    s.patterns.deinit(a);
    // A sound that `unload`, or the end of a voice of `play FILE`, gave
    // to the engine, and that the engine did not give back yet. The
    // audio thread stopped in `closeDevice`.
    if (s.engine) |e| {
        while (e.cmds.pop()) |c| switch (c) {
            .free => |snd| freeSound(a, snd),
            else => {},
        };
        while (e.freed.pop()) |snd| freeSound(a, snd);
    }
    for (s.sounds.values()) |snd| freeSound(a, snd);
    s.sounds.deinit(a);
    s.voices.deinit(a);
    a.free(s.nowplaying);
    a.free(s.command);
    a.free(s.name);
    if (s.engine) |e| destroyEngine(a, e);
    a.destroy(s);
}

fn freeSound(a: std.mem.Allocator, snd: *Sound) void {
    a.free(snd.pcm);
    freeLayers(a, snd.layers);
    a.destroy(snd);
}

fn freeLayers(a: std.mem.Allocator, layers: []engine_mod.Layer) void {
    for (layers) |l| {
        for (l.takes) |t| a.free(t);
        a.free(l.takes);
    }
    a.free(layers);
}

/// The layers of `load -layers {TOP {FILE ...} ...}`: each TOP is the
/// highest gain of its layer, above the TOP before it, and at most 1.
/// Each FILE is a WAV file, read as `load FILE` reads it.
fn loadLayers(it: *Interp, rate: u32, spec: Value, readFile: *const fn (*Interp, Value) Error![]const u8) Error![]engine_mod.Layer {
    const a = gpa(it);
    const items = try it.list(spec);
    if (items.len == 0 or items.len % 2 != 0) return it.fail("bad layers: must be a list of a top gain and its files, for each layer", .{});
    // Check the whole list before a file is read.
    var last: f64 = 0;
    var k: usize = 0;
    while (k < items.len) : (k += 2) {
        const top = try real(it, items[k], "layer gain", 0, 1);
        if (top <= last) return it.fail("bad layers: each top gain must be above the one before it and above 0", .{});
        last = top;
        if ((try it.list(items[k + 1])).len == 0) return it.fail("bad layers: a layer needs one file at least", .{});
    }
    const layers = try a.alloc(engine_mod.Layer, items.len / 2);
    var done: usize = 0;
    errdefer freeLayers(a, layers[0..done]);
    while (done < layers.len) {
        const top = try real(it, items[2 * done], "layer gain", 0, 1);
        const files = try it.list(items[2 * done + 1]);
        const takes = try a.alloc([]f32, files.len);
        var n: usize = 0;
        errdefer {
            for (takes[0..n]) |t| a.free(t);
            a.free(takes);
        }
        while (n < files.len) : (n += 1) {
            const bytes = try readFile(it, files[n]);
            takes[n] = sound.fromWav(a, bytes, rate) catch |err| return soundError(it, err);
        }
        layers[done] = .{ .top = @floatCast(top), .takes = takes };
        done += 1;
    }
    return layers;
}

// ---- Values and errors ----

fn real(it: *Interp, v: Value, what: []const u8, lo: f64, hi: f64) Error!f64 {
    const n = v.asNumber() orelse return it.fail("expected floating-point number but got {s}", .{try it.gotText(v)});
    const x: f64 = if (n == .int) @floatFromInt(n.int) else n.double;
    if (!(x >= lo and x <= hi)) return it.failCode("ZTCL AUDIO VALUE", "bad {s} \"{s}\": must be {d} to {d}", .{ what, try it.str(v), lo, hi });
    return x;
}

/// The error of an id that does not exist, with the errorCode
/// `TCL LOOKUP AUDIO id`, as `TCL LOOKUP COMMAND name` of Tcl.
fn lookup(it: *Interp, text: []const u8) Error {
    var code: std.ArrayList(u8) = .empty;
    try code.appendSlice(it.alloc(), "TCL LOOKUP AUDIO ");
    try value.appendElement(it.alloc(), &code, text, false);
    return it.failCode(code.items, "{s} \"{s}\" doesn't exist", .{ kindOf(text), text });
}

fn kindOf(text: []const u8) []const u8 {
    if (std.mem.startsWith(u8, text, "sound")) return "sound";
    if (std.mem.startsWith(u8, text, "voice")) return "voice";
    if (std.mem.startsWith(u8, text, "pattern")) return "pattern";
    return "audio id";
}

fn idOf(text: []const u8, prefix: []const u8) ?u32 {
    if (!std.mem.startsWith(u8, text, prefix)) return null;
    return std.fmt.parseInt(u32, text[prefix.len..], 10) catch null;
}

fn running(it: *Interp, s: *State) Error!*Engine {
    return s.engine orelse it.failCode("ZTCL AUDIO DEVICE", "no audio device: use ztcl::audio configure -device", .{});
}

fn num(it: *Interp, x: f64) Error!Value {
    if (x == @floor(x) and @abs(x) < 1e15) return .{ .int = @intFromFloat(x) };
    return .{ .str = try std.fmt.allocPrint(it.alloc(), "{d}", .{x}) };
}

/// The frame of `-in MS` or `-at FRAME`.
fn whenOf(it: *Interp, e: *const Engine, opt: []const u8, v: Value) Error!u64 {
    if (std.mem.eql(u8, opt, "-at")) {
        const n = try it.int(v);
        if (n < 0) return it.failCode("ZTCL AUDIO VALUE", "bad frame \"{d}\": must be 0 or more", .{n});
        return @intCast(n);
    }
    const ms = try real(it, v, "time", 0, 86_400_000);
    return e.frame + @as(u64, @intFromFloat(@round(ms * @as(f64, @floatFromInt(e.rate)) / 1000)));
}

// ---- The engine: configure and cget ----

fn engineOption(it: *Interp, s: *State, name: []const u8) Error!Value {
    const eql = std.mem.eql;
    if (eql(u8, name, "-device")) return .{ .str = if (s.device == .default and s.name.len > 0) s.name else @tagName(s.device) };
    if (eql(u8, name, "-rate")) return .{ .int = s.rate };
    if (eql(u8, name, "-latency")) return num(it, if (s.device == .offline) 0 else if (s.live) @floatFromInt(s.info.latency_ms) else s.latency);
    if (eql(u8, name, "-lead")) return num(it, @floatFromInt(leadMs(s)));
    if (eql(u8, name, "-command")) return .{ .str = s.command };
    if (eql(u8, name, "-interruption")) return .{ .str = @tagName(s.interruption) };
    if (eql(u8, name, "-nowplaying")) return .{ .str = s.nowplaying };
    if (eql(u8, name, "-category")) return .{ .str = @tagName(s.category) };
    if (eql(u8, name, "-audible")) {
        // Only the host knows the volume of the system and its modes.
        const f = (if (it.hosts.device) |h| h.audio_audible else null) orelse return .{ .str = "unknown" };
        return switch (f(it.hosts.device.?.ctx, s.category)) {
            .no => .{ .int = 0 },
            .yes => .{ .int = 1 },
            .unknown => .{ .str = "unknown" },
        };
    }
    if (eql(u8, name, "-voices")) return .{ .int = s.nvoices };
    if (eql(u8, name, "-schedule")) return .{ .int = s.schedule };
    return it.fail("bad option \"{s}\": must be -audible, -category, -command, -device, -interruption, -latency, -lead, -nowplaying, -rate, -schedule, or -voices", .{name});
}

/// The render lead in ms: the time from a frame in `render` to the ear.
/// The device offline has none. A live output gives the lead of the last
/// event `route`, else the latency that the host gave at the open.
fn leadMs(s: *const State) u32 {
    if (s.device == .offline or !s.live) return 0;
    return s.route_lead orelse s.info.latency_ms;
}

const engine_options = [_][]const u8{ "-audible", "-category", "-command", "-device", "-interruption", "-latency", "-lead", "-nowplaying", "-rate", "-schedule", "-voices" };

/// The dict of `-nowplaying`: the keys `title`, `artist`, `album`, and
/// `duration` in seconds. The strings stay in the dict of the script.
fn nowPlaying(it: *Interp, v: Value) Error!device.NowPlaying {
    const items = try it.list(v);
    if (items.len % 2 != 0) return it.fail("missing value to go with key", .{});
    var np: device.NowPlaying = .{};
    var i: usize = 0;
    while (i < items.len) : (i += 2) {
        const k = try it.str(items[i]);
        const val = items[i + 1];
        if (std.mem.eql(u8, k, "title")) np.title = try it.str(val) else if (std.mem.eql(u8, k, "artist")) np.artist = try it.str(val) else if (std.mem.eql(u8, k, "album")) np.album = try it.str(val) else if (std.mem.eql(u8, k, "duration")) np.duration = try real(it, val, "duration", 0, 1e9) else return it.fail("bad key \"{s}\": must be album, artist, duration, or title", .{k});
    }
    return np;
}

fn configureEngine(it: *Interp, s: *State, args: []const Value) Error!Value {
    if (args.len == 0) {
        var items: std.ArrayList(Value) = .empty;
        for (engine_options) |o| try items.appendSlice(it.alloc(), &.{ .{ .str = o }, try engineOption(it, s, o) });
        return value.newList(it.alloc(), items.items);
    }
    if (args.len == 1) return engineOption(it, s, try it.str(args[0]));
    if (args.len % 2 != 0) return it.fail("value for \"{s}\" missing", .{try it.str(args[args.len - 1])});
    // Check each value first, so an error changes no option.
    var dev = s.device;
    var dev_name = s.name;
    var rate = s.rate;
    var latency = s.latency;
    var command = s.command;
    var policy = s.interruption;
    var category = s.category;
    var np: ?device.NowPlaying = null;
    var np_text: []const u8 = s.nowplaying;
    var i: usize = 0;
    while (i < args.len) : (i += 2) {
        const name = try it.str(args[i]);
        const v = args[i + 1];
        if (std.mem.eql(u8, name, "-device")) {
            const t = try it.str(v);
            if (std.meta.stringToEnum(Device, t)) |known| {
                dev = known;
                dev_name = "";
            } else if (t.len > 0 and it.hosts.device != null and it.hosts.device.?.audio_name != null) {
                // A host with named outputs: the name of one, such as a PCM
                // of ALSA or an endpoint of WASAPI.
                dev = .default;
                dev_name = t;
            } else return it.fail("bad device \"{s}\": must be default, none, or offline", .{t});
        } else if (std.mem.eql(u8, name, "-rate")) {
            rate = @intFromFloat(try real(it, v, "rate", 8000, 192000));
        } else if (std.mem.eql(u8, name, "-latency")) {
            latency = try real(it, v, "latency", 1, 1000);
        } else if (std.mem.eql(u8, name, "-command")) {
            command = try gpa(it).dupe(u8, try it.str(v));
        } else if (std.mem.eql(u8, name, "-interruption")) {
            const t = try it.str(v);
            policy = std.meta.stringToEnum(Policy, t) orelse return it.fail("bad interruption \"{s}\": must be pause or resume", .{t});
        } else if (std.mem.eql(u8, name, "-category")) {
            const t = try it.str(v);
            category = std.meta.stringToEnum(device.AudioCategory, t) orelse return it.fail("bad category \"{s}\": must be alarm, ambient, playandrecord, or playback", .{t});
        } else if (std.mem.eql(u8, name, "-nowplaying")) {
            np = try nowPlaying(it, v);
            np_text = try it.str(v);
        } else if (std.mem.eql(u8, name, "-voices")) {
            const n = try it.int(v);
            if (n < 1 or n > engine_mod.max_voices) return it.failCode("ZTCL AUDIO VALUE", "bad voice count \"{d}\": must be 1 to {d}", .{ n, engine_mod.max_voices });
            s.nvoices = @intCast(n);
            if (s.engine) |e| e.nvoices.store(s.nvoices, .release);
        } else if (std.mem.eql(u8, name, "-schedule")) {
            const n = try it.int(v);
            if (n < 1 or n > engine_mod.max_scheduled) return it.failCode("ZTCL AUDIO VALUE", "bad schedule \"{d}\": must be 1 to {d}", .{ n, engine_mod.max_scheduled });
            const waiting: u32 = if (s.engine) |e| e.scheduled.load(.acquire) else 0;
            if (n < waiting) return it.failCode("ZTCL AUDIO BUSY", "can't make the schedule {d}: {d} notes wait", .{ n, waiting });
            s.schedule = @intCast(n);
            if (s.schedule_cap != 0) if (s.engine) |e| try sizeSchedule(it, s, e);
        } else if (std.mem.eql(u8, name, "-lead") or std.mem.eql(u8, name, "-audible")) {
            return it.fail("option \"{s}\" is read-only", .{name});
        } else _ = try engineOption(it, s, name);
    }
    if (rate != s.rate and s.sounds.count() > 0) return it.failCode("ZTCL AUDIO BUSY", "can't change -rate with sounds loaded: unload them first", .{});
    const open_fn = if (it.hosts.device) |h| h.audio_open else null;
    if (dev == .default and open_fn == null) return it.failCode("ZTCL AUDIO UNAVAILABLE", "the audio device is not available on this platform", .{});
    if (dev != s.device or rate != s.rate or !std.mem.eql(u8, dev_name, s.name)) {
        // The voices of the old device end; the sounds stay.
        closeDevice(it, s);
        if (s.engine) |e| {
            for (s.voices.keys()) |id| try device.finishWith(it, id, .{ .sound = .stopped });
            s.voices.clearRetainingCapacity();
            endPatterns(it, s);
            destroyEngine(gpa(it), e);
            s.schedule_cap = 0;
            s.engine = null;
        }
        if (dev == .offline or dev == .default) {
            const e = try gpa(it).create(Engine);
            e.* = Engine.init(rate);
            e.nvoices.store(s.nvoices, .release);
            s.engine = e;
        }
        if (dev == .default) {
            const h = it.hosts.device.?;
            const d = try device.state(it);
            s.stream = .{ .engine = s.engine.?, .render = renderOnDevice, .sink = &d.sink };
            const lat: u32 = @intFromFloat(@round(latency));
            // The session of iOS gets its category before the output starts.
            if (h.audio_category) |f| f(h.ctx, category);
            const named = if (h.audio_name) |f| f(h.ctx, if (dev_name.len == 0) null else dev_name) else true;
            const got = if (named) open_fn.?(h.ctx, &s.stream, rate, lat) else null;
            s.route_lead = null;
            s.info = got orelse {
                destroyEngine(gpa(it), s.engine.?);
                s.schedule_cap = 0;
                s.engine = null;
                s.device = .none;
                gpa(it).free(s.name);
                s.name = "";
                return it.failCode("ZTCL AUDIO UNAVAILABLE", "the system has no sound output", .{});
            };
            s.live = true;
            s.late = 0;
            d.audio_live = true;
            d.audio_poll = poll;
            d.audio_event = event;
        }
    } else if (dev == .default and s.paused and !resumeDevice(it, s)) {
        return it.failCode("ZTCL AUDIO INTERRUPTED", "the system does not let the sound play now", .{});
    }
    if (category != s.category and s.live) {
        if (it.hosts.device) |h| if (h.audio_category) |f| f(h.ctx, category);
    }
    s.category = category;
    if (np) |shown| {
        const text = try gpa(it).dupe(u8, np_text);
        gpa(it).free(s.nowplaying);
        s.nowplaying = text;
        if (it.hosts.device) |h| if (h.audio_nowplaying) |f| {
            _ = f(h.ctx, &shown);
        };
    }
    if (!std.mem.eql(u8, dev_name, s.name)) {
        const kept = try gpa(it).dupe(u8, dev_name);
        gpa(it).free(s.name);
        s.name = kept;
    }
    s.interruption = policy;
    s.device = dev;
    s.rate = rate;
    s.latency = latency;
    if (command.ptr != s.command.ptr) gpa(it).free(s.command);
    s.command = command;
    return Value.empty;
}

// ---- Sounds ----

fn load(it: *Interp, s: *State, args: []const Value, readFile: *const fn (*Interp, Value) Error![]const u8) Error!Value {
    const usage = "ztcl::audio load file|-data bytes|-wave shape|-layers layers ?option value ...?";
    if (args.len == 0) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"{s}\"", .{usage});
    const e = try running(it, s);
    const eql = std.mem.eql;
    var i: usize = 1;
    var data: ?Value = null;
    var wave: ?sound.Wave = null;
    var layers: ?Value = null;
    const first = try it.str(args[0]);
    if (eql(u8, first, "-data") or eql(u8, first, "-wave") or eql(u8, first, "-layers")) {
        if (args.len < 2) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"{s}\"", .{usage});
        if (eql(u8, first, "-data")) data = args[1] else if (eql(u8, first, "-layers")) layers = args[1] else {
            const t = try it.str(args[1]);
            wave = .{ .shape = std.meta.stringToEnum(sound.Shape, t) orelse return it.fail("bad wave \"{s}\": must be noise, saw, sine, or square", .{t}) };
        }
        i = 2;
    }
    if ((args.len - i) % 2 != 0) return it.fail("value for \"{s}\" missing", .{try it.str(args[args.len - 1])});
    var g: f64 = 1;
    while (i < args.len) : (i += 2) {
        const name = try it.str(args[i]);
        const v = args[i + 1];
        if (eql(u8, name, "-gain")) {
            g = try real(it, v, "gain", 0, 1);
            continue;
        }
        const w = if (wave) |*w| w else return it.fail("bad option \"{s}\": must be -gain", .{name});
        if (eql(u8, name, "-freq")) w.freq = try real(it, v, "frequency", 1, 24000) else if (eql(u8, name, "-length")) w.length = try real(it, v, "length", 0, 600_000) else if (eql(u8, name, "-attack")) w.attack = try real(it, v, "attack", 0, 60_000) else if (eql(u8, name, "-decay")) w.decay = try real(it, v, "decay", 0, 60_000) else if (eql(u8, name, "-sustain")) w.sustain = try real(it, v, "sustain", 0, 1) else if (eql(u8, name, "-release")) w.release = try real(it, v, "release", 0, 60_000) else return it.fail("bad option \"{s}\": must be -attack, -decay, -freq, -gain, -length, -release, or -sustain", .{name});
    }
    const a = gpa(it);
    if (layers) |spec| {
        const ls = try loadLayers(it, e.rate, spec, readFile);
        const snd = a.create(Sound) catch |err| {
            freeLayers(a, ls);
            return err;
        };
        snd.* = .{ .pcm = &.{}, .gain = @floatCast(g), .layers = ls };
        return try addSound(it, s, snd);
    }
    const pcm = if (wave) |w| sound.fromWave(a, w, e.rate) catch |err| return soundError(it, err) else blk: {
        const bytes = if (data) |d| try @import("../more.zig").bytesOf(it, d) else try readFile(it, args[0]);
        break :blk sound.fromWav(a, bytes, e.rate) catch |err| switch (err) {
            // A file that is no WAV goes to the decoder of the host, as
            // MP3, AAC, or CAF. The device offline decodes only WAV, so
            // a render gives the same bytes on each host.
            error.BadWav => if (hostDecoder(it, s)) |dec|
                dec(it.hosts.device.?.ctx, a, bytes, e.rate, sound.max_frames) catch |derr| return decodeError(it, derr)
            else
                return soundError(it, err),
            else => return soundError(it, err),
        };
    };
    const snd = a.create(Sound) catch |err| {
        a.free(pcm);
        return err;
    };
    snd.* = .{ .pcm = pcm, .gain = @floatCast(g) };
    return try addSound(it, s, snd);
}

/// Gives a new sound its id. The memory limit sees the PCM at once.
fn addSound(it: *Interp, s: *State, snd: *Sound) Error!Value {
    const a = gpa(it);
    it.checkMem() catch |err| {
        freeSound(a, snd);
        return err;
    };
    const d = try device.state(it);
    const id = d.next;
    d.next += 1;
    s.sounds.put(a, id, snd) catch |err| {
        freeSound(a, snd);
        return err;
    };
    return .{ .str = try std.fmt.allocPrint(it.alloc(), "sound{d}", .{id}) };
}

fn hostDecoder(it: *Interp, s: *const State) ?@typeInfo(@FieldType(device.Host, "audio_decode")).optional.child {
    if (s.device != .default) return null;
    const h = it.hosts.device orelse return null;
    return h.audio_decode;
}

fn decodeError(it: *Interp, err: device.DecodeError) Error {
    return switch (err) {
        error.BadFormat => it.failCode("ZTCL AUDIO FORMAT", "not a WAV file or an audio file that this host decodes", .{}),
        error.TooLong => soundError(it, error.TooLong),
        error.OutOfMemory => error.OutOfMemory,
    };
}

fn soundError(it: *Interp, err: sound.Error) Error {
    return switch (err) {
        error.BadWav => it.failCode("ZTCL AUDIO FORMAT", "not a WAV file of PCM or float, with 1 or 2 channels", .{}),
        error.TooLong => it.failCode("ZTCL AUDIO VALUE", "a sound is longer than 20 minutes", .{}),
        error.OutOfMemory => error.OutOfMemory,
    };
}

fn unload(it: *Interp, s: *State, text: []const u8) Error!Value {
    const id = idOf(text, "sound") orelse return lookup(it, text);
    const snd = s.sounds.get(id) orelse return lookup(it, text);
    _ = s.sounds.swapRemove(id);
    if (s.engine) |e| {
        // The engine stops each voice of the sound and gives it back.
        if (!e.cmds.push(.{ .free = snd })) return it.failCode("ZTCL AUDIO BUSY", "the audio engine is busy", .{});
        try pump(it, s);
    } else freeSound(gpa(it), snd);
    return Value.empty;
}

// ---- Voices ----

fn play(it: *Interp, s: *State, args: []const Value) Error!Value {
    const text = try it.str(args[0]);
    const sid = idOf(text, "sound") orelse return lookup(it, text);
    const snd = s.sounds.get(sid) orelse return lookup(it, text);
    const e = try running(it, s);
    if ((args.len - 1) % 2 != 0) return it.fail("value for \"{s}\" missing", .{try it.str(args[args.len - 1])});
    var at = e.frame;
    var gain: f64 = 1;
    var pan: f64 = 0;
    var choke: u16 = 0;
    var script: Value = Value.empty;
    var i: usize = 1;
    const eql = std.mem.eql;
    while (i < args.len) : (i += 2) {
        const name = try it.str(args[i]);
        const v = args[i + 1];
        if (eql(u8, name, "-in") or eql(u8, name, "-at")) {
            at = try whenOf(it, e, name, v);
        } else if (eql(u8, name, "-gain")) {
            gain = try real(it, v, "gain", 0, 1);
        } else if (eql(u8, name, "-pan")) {
            pan = try real(it, v, "pan", -1, 1);
        } else if (eql(u8, name, "-choke")) {
            const n = try it.int(v);
            if (n < 0 or n > 65535) return it.failCode("ZTCL AUDIO VALUE", "bad choke group \"{d}\": must be 0 to 65535", .{n});
            choke = @intCast(n);
        } else if (eql(u8, name, "-command")) {
            script = v;
        } else return it.fail("bad option \"{s}\": must be -at, -choke, -command, -gain, -in, or -pan", .{name});
    }
    return startVoice(it, s, e, sid, snd, .{ .at = at, .gain = @floatCast(gain), .pan = @floatCast(pan), .choke = choke }, script, false);
}

/// The start of a voice: the frame, the gain, the pan, the choke group,
/// and the plays of the sound (0 until a stop).
const VoiceStart = struct { at: u64, gain: f32 = 1, pan: f32 = 0, choke: u16 = 0, loops: u32 = 1 };

/// Frees an engine whose thread no longer runs, with its schedule.
fn destroyEngine(a: std.mem.Allocator, e: *Engine) void {
    while (e.old_schedules.pop()) |q| a.free(q);
    a.free(e.waiting);
    a.destroy(e);
}

/// Gives the engine a schedule of `schedule` plays when it has another
/// size. The buffer counts in the memory of the interpreter.
fn sizeSchedule(it: *Interp, s: *State, e: *Engine) Error!void {
    if (s.schedule_cap == s.schedule) return;
    const q = try gpa(it).alloc(engine_mod.Waiting, s.schedule);
    if (!e.cmds.push(.{ .schedule = q })) {
        gpa(it).free(q);
        return it.failCode("ZTCL AUDIO BUSY", "the audio engine is busy", .{});
    }
    s.schedule_cap = s.schedule;
}

/// Starts a voice of the sound `sid` and gives its id, `voiceN`.
fn startVoice(it: *Interp, s: *State, e: *Engine, sid: u32, snd: *Sound, v: VoiceStart, script: Value, owned: bool) Error!Value {
    const Start = struct {
        e: *Engine,
        snd: *Sound,
        v: VoiceStart,
        fn go(x: @This(), _: *device.Sink, h: u32) bool {
            return x.e.cmds.push(.{ .play = .{ .id = h, .sound = x.snd, .at = x.v.at, .gain = x.v.gain, .pan = x.v.pan, .choke = x.v.choke, .loops = x.v.loops } });
        }
    };
    // Each play waits in the schedule of the engine until its start, and a
    // full schedule refuses the play: the engine drops no note.
    if (e.scheduled.load(.acquire) >= s.schedule)
        return it.failCode("ZTCL AUDIO FULL", "the schedule of the audio engine is full: {d} notes wait", .{s.schedule});
    try sizeSchedule(it, s, e);
    _ = e.scheduled.fetchAdd(1, .acq_rel);
    const h = try device.open(it, script, .{ .script = "" }, Start{ .e = e, .snd = snd, .v = v }, Start.go) orelse {
        _ = e.scheduled.fetchSub(1, .acq_rel);
        return it.failCode("ZTCL AUDIO BUSY", "the audio engine is busy", .{});
    };
    try s.voices.put(gpa(it), h, .{ .sound = sid, .gain = v.gain, .pan = v.pan, .owned = owned });
    try pump(it, s);
    return .{ .str = try std.fmt.allocPrint(it.alloc(), "voice{d}", .{h}) };
}

/// True when `play FILE` can play on the engine: an engine runs, or the
/// host has a sound output for the device `default`.
pub fn canPlayFile(it: *Interp) bool {
    if (it.hosts.device) |h| if (h.audio_open != null) return true;
    const s = state(it) catch return false;
    return s.engine != null;
}

/// `play FILE|-data BYTES` on the engine, for a host with no player of
/// its own (ztcl#1140): it starts the device `default` when no device
/// runs, loads the sound, and plays it as a voice with the gain of
/// `-volume`. The end of the voice unloads the sound. Gives `voiceN`.
pub fn playFile(it: *Interp, src: []const Value, volume: f32, loops: u32, script: Value, readFile: *const fn (*Interp, Value) Error![]const u8) Error!Value {
    const s = try state(it);
    if (s.engine == null) _ = try configureEngine(it, s, &.{ .{ .str = "-device" }, .{ .str = "default" } });
    const e = try running(it, s);
    const text = try it.str(try load(it, s, src, readFile));
    const sid = idOf(text, "sound").?;
    const snd = s.sounds.get(sid).?;
    return startVoice(it, s, e, sid, snd, .{ .at = e.frame, .gain = volume, .loops = loops }, script, true) catch |err| {
        _ = unload(it, s, text) catch {};
        return err;
    };
}

fn stop(it: *Interp, s: *State, args: []const Value) Error!Value {
    const text = try it.str(args[0]);
    const id = idOf(text, "voice") orelse return lookup(it, text);
    if (args.len != 1 and args.len != 3) return it.wrongArgs("ztcl::audio stop id ?-in ms|-at frame?");
    // As `after cancel`: an id that ended is no error.
    if (!s.voices.contains(id)) return Value.empty;
    const e = try running(it, s);
    var at = e.frame;
    if (args.len == 3) {
        const opt = try it.str(args[1]);
        if (!std.mem.eql(u8, opt, "-in") and !std.mem.eql(u8, opt, "-at")) return it.fail("bad option \"{s}\": must be -at or -in", .{opt});
        at = try whenOf(it, e, opt, args[2]);
    }
    if (!e.cmds.push(.{ .stop = .{ .id = id, .at = at } })) return it.failCode("ZTCL AUDIO BUSY", "the audio engine is busy", .{});
    try pump(it, s);
    return Value.empty;
}

/// Stops each voice, when a voice handle ends with the interpreter.
pub fn stopAll(it: *Interp) void {
    const d = it.device orelse return;
    const p = d.audio orelse return;
    const s: *State = @ptrCast(@alignCast(p));
    const e = s.engine orelse return;
    for (s.voices.keys()) |id| _ = e.cmds.push(.{ .stop = .{ .id = id, .at = e.frame } });
}

// ---- Options of an id ----

fn idOption(it: *Interp, s: *State, text: []const u8, name: []const u8) Error!Value {
    const eql = std.mem.eql;
    if (idOf(text, "sound")) |id| {
        const snd = s.sounds.get(id) orelse return lookup(it, text);
        if (eql(u8, name, "-gain")) return num(it, snd.gain);
        if (eql(u8, name, "-frames")) return .{ .int = @intCast(snd.frames()) };
        if (eql(u8, name, "-length")) return num(it, @as(f64, @floatFromInt(snd.frames())) * 1000 / @as(f64, @floatFromInt(s.rate)));
        return it.fail("bad option \"{s}\": must be -frames, -gain, or -length", .{name});
    }
    if (idOf(text, "voice")) |id| {
        const v = s.voices.get(id) orelse return lookup(it, text);
        if (eql(u8, name, "-gain")) return num(it, v.gain);
        if (eql(u8, name, "-pan")) return num(it, v.pan);
        if (eql(u8, name, "-sound")) return .{ .str = try std.fmt.allocPrint(it.alloc(), "sound{d}", .{v.sound}) };
        return it.fail("bad option \"{s}\": must be -gain, -pan, or -sound", .{name});
    }
    return lookup(it, text);
}

fn optionsOf(text: []const u8) []const []const u8 {
    if (std.mem.startsWith(u8, text, "sound")) return &.{ "-frames", "-gain", "-length" };
    return &.{ "-gain", "-pan", "-sound" };
}

fn configureId(it: *Interp, s: *State, text: []const u8, args: []const Value) Error!Value {
    if (args.len == 0) {
        _ = try idOption(it, s, text, "-gain");
        var items: std.ArrayList(Value) = .empty;
        for (optionsOf(text)) |o| try items.appendSlice(it.alloc(), &.{ .{ .str = o }, try idOption(it, s, text, o) });
        return value.newList(it.alloc(), items.items);
    }
    if (args.len == 1) return idOption(it, s, text, try it.str(args[0]));
    if (args.len % 2 != 0) return it.fail("value for \"{s}\" missing", .{try it.str(args[args.len - 1])});
    const eql = std.mem.eql;
    if (idOf(text, "sound")) |id| {
        const snd = s.sounds.get(id) orelse return lookup(it, text);
        var g: f64 = snd.gain;
        var i: usize = 0;
        while (i < args.len) : (i += 2) {
            const name = try it.str(args[i]);
            if (eql(u8, name, "-gain")) g = try real(it, args[i + 1], "gain", 0, 1) else if (eql(u8, name, "-frames") or eql(u8, name, "-length"))
                return it.fail("option \"{s}\" is read-only", .{name})
            else
                _ = try idOption(it, s, text, name);
        }
        // The gain of a sound is read by the mixer; one f32 store.
        @atomicStore(f32, &snd.gain, @floatCast(g), .release);
        return Value.empty;
    }
    const id = idOf(text, "voice") orelse return lookup(it, text);
    const v = s.voices.getPtr(id) orelse return lookup(it, text);
    var g: f64 = v.gain;
    var p: f64 = v.pan;
    var i: usize = 0;
    while (i < args.len) : (i += 2) {
        const name = try it.str(args[i]);
        if (eql(u8, name, "-gain")) g = try real(it, args[i + 1], "gain", 0, 1) else if (eql(u8, name, "-pan")) p = try real(it, args[i + 1], "pan", -1, 1) else if (eql(u8, name, "-sound"))
            return it.fail("option \"-sound\" is read-only", .{})
        else
            _ = try idOption(it, s, text, name);
    }
    const e = try running(it, s);
    if (!e.cmds.push(.{ .set = .{ .id = id, .gain = @floatCast(g), .pan = @floatCast(p) } })) return it.failCode("ZTCL AUDIO BUSY", "the audio engine is busy", .{});
    v.gain = @floatCast(g);
    v.pan = @floatCast(p);
    try pump(it, s);
    return Value.empty;
}

// ---- Patterns ----

/// A pattern, on the side of the interpreter: what `cget` gives.
const PatInfo = struct {
    slot: u8,
    opts: Opts,
    accent: f64,
    tracks: []const u8,
    /// The steps of each track, to check a new meter.
    shape: []u32,
    command: []const u8,
};

fn freePattern(a: std.mem.Allocator, p: PatInfo) void {
    a.free(p.tracks);
    a.free(p.shape);
    a.free(p.command);
}

fn freeTracks(a: std.mem.Allocator, t: *Tracks) void {
    a.free(t.all);
    a.free(t.tracks);
    a.destroy(t);
}

/// Ends each pattern, before the engine goes: frees the tracks that the
/// engine holds, and those that it gave back.
fn endPatterns(it: *Interp, s: *State) void {
    const a = gpa(it);
    if (s.engine) |e| {
        for (&e.seqs) |*slot| if (slot.*) |q| {
            freeTracks(a, q.tracks);
            if (q.next_tracks) |t| freeTracks(a, t);
            slot.* = null;
        };
        while (e.retired.pop()) |t| freeTracks(a, t);
    }
    for (s.patterns.values()) |p| freePattern(a, p);
    s.patterns.clearRetainingCapacity();
}

fn patternId(it: *Interp, s: *State, text: []const u8) Error!u32 {
    const id = idOf(text, "pattern") orelse return lookup(it, text);
    if (!s.patterns.contains(id)) return lookup(it, text);
    return id;
}

fn intIn(it: *Interp, v: Value, what: []const u8, lo: i64, hi: i64) Error!i64 {
    const n = try it.int(v);
    if (n < lo or n > hi) return it.failCode("ZTCL AUDIO VALUE", "bad {s} \"{d}\": must be {d} to {d}", .{ what, n, lo, hi });
    return n;
}

/// Sets one option of `o`. Gives false for an option that is no option
/// of the timing of a pattern.
fn patternOption(it: *Interp, o: *Opts, accent: *f64, name: []const u8, v: Value) Error!bool {
    const eql = std.mem.eql;
    if (eql(u8, name, "-tempo")) {
        o.milli = @intFromFloat(@round(try real(it, v, "tempo", 20, 400) * 1000));
    } else if (eql(u8, name, "-meter")) {
        const t = try it.str(v);
        const bad = "bad meter \"{s}\": must be N/D with N from 1 to 32 and D 1, 2, 4, 8, 16, or 32";
        const k = std.mem.indexOfScalar(u8, t, '/') orelse return it.failCode("ZTCL AUDIO VALUE", bad, .{t});
        const n = std.fmt.parseInt(u8, t[0..k], 10) catch return it.failCode("ZTCL AUDIO VALUE", bad, .{t});
        const d = std.fmt.parseInt(u8, t[k + 1 ..], 10) catch return it.failCode("ZTCL AUDIO VALUE", bad, .{t});
        if (n < 1 or n > 32 or d == 0 or d > 32 or d & (d - 1) != 0) return it.failCode("ZTCL AUDIO VALUE", bad, .{t});
        o.beats = n;
        o.note = d;
    } else if (eql(u8, name, "-subdivision")) {
        o.sub = @intCast(try intIn(it, v, "subdivision", 1, 16));
    } else if (eql(u8, name, "-swing")) {
        o.swing = @intFromFloat(@round(try real(it, v, "swing", 0, 0.5) * 1_000_000));
    } else if (eql(u8, name, "-accent")) {
        accent.* = try real(it, v, "accent", 0, 1);
        o.accent = @floatCast(accent.*);
    } else if (eql(u8, name, "-loop")) {
        o.loop = @intCast(try intIn(it, v, "loop", 0, 1_000_000));
    } else if (eql(u8, name, "-gap")) {
        const items = try it.list(v);
        if (items.len == 0) {
            o.play = 0;
            o.mute = 0;
        } else if (items.len == 2) {
            o.play = @intCast(try intIn(it, items[0], "gap", 1, 1000));
            o.mute = @intCast(try intIn(it, items[1], "gap", 0, 1000));
        } else return it.failCode("ZTCL AUDIO VALUE", "bad gap \"{s}\": must be {{}} or {{PLAY MUTE}}", .{try it.str(v)});
    } else if (eql(u8, name, "-countin")) {
        o.countin = @intCast(try intIn(it, v, "count-in", 0, 16));
    } else return false;
    return true;
}

/// Checks the options together, and the steps of each track.
fn checkPattern(it: *Interp, o: Opts, shape: []const u32) Error!void {
    if (o.tpb() % o.sub != 0) return it.failCode("ZTCL AUDIO VALUE", "bad subdivision \"{d}\": must divide the {d} ticks of a beat", .{ o.sub, o.tpb() });
    const bar = o.barSteps();
    for (shape) |n| if (n > bar and n % bar != 0)
        return it.failCode("ZTCL AUDIO VALUE", "bad track of {d} steps: a track longer than a bar has whole bars of {d} steps", .{ n, bar });
}

fn parseStep(it: *Interp, v: Value) Error!Step {
    const items = try it.list(v);
    var st: Step = .{};
    var word = v;
    if (items.len == 2) {
        word = items[0];
        st.offset = @intCast(try intIn(it, items[1], "offset", 0, 959));
    } else if (items.len != 1) return badStep(it, v);
    const t = try it.str(word);
    if (std.mem.eql(u8, t, "X")) {
        st.kind = .accent;
    } else if (std.mem.eql(u8, t, "x")) {
        st.kind = .hit;
    } else if (std.mem.eql(u8, t, ".")) {
        st.kind = .rest;
    } else {
        if (word.asNumber() == null) return badStep(it, v);
        st.gain = @floatCast(try real(it, word, "gain", 0, 1));
        st.kind = if (st.gain > 0) .gain else .rest;
    }
    return st;
}

fn badStep(it: *Interp, v: Value) Error {
    return it.fail("bad step \"{s}\": must be X, x, ., a gain from 0 to 1, or {{X TICKS}}", .{try it.str(v)});
}

/// Builds the tracks of TRACKS, in the memory of the interpreter, and
/// gives the steps of each track in `shape`.
fn buildTracks(it: *Interp, s: *State, v: Value, shape: *[]u32) Error!*Tracks {
    const items = try it.list(v);
    if (items.len % 2 != 0) return it.fail("bad tracks: must be a list of SOUND STEPS pairs", .{});
    const n = items.len / 2;
    if (n > engine_mod.max_tracks) return it.failCode("ZTCL AUDIO LIMIT", "too many tracks: at most {d}", .{engine_mod.max_tracks});
    const ta = it.alloc();
    const tracks = try ta.alloc(Track, n);
    const lists = try ta.alloc([]const Value, n);
    var total: usize = 0;
    for (0..n) |k| {
        const spec = try it.list(items[2 * k]);
        if (spec.len == 0 or spec.len % 2 != 1) return it.fail("bad track \"{s}\": must be SOUND ?-choke GROUP? ?-gain G? ?-pan P?", .{try it.str(items[2 * k])});
        const text = try it.str(spec[0]);
        const sid = idOf(text, "sound") orelse return lookup(it, text);
        var t: Track = .{ .sound = s.sounds.get(sid) orelse return lookup(it, text), .steps = &.{} };
        var i: usize = 1;
        while (i < spec.len) : (i += 2) {
            const name = try it.str(spec[i]);
            if (std.mem.eql(u8, name, "-choke")) {
                t.choke = @intCast(try intIn(it, spec[i + 1], "choke group", 0, 65535));
            } else if (std.mem.eql(u8, name, "-gain")) {
                t.gain = @floatCast(try real(it, spec[i + 1], "gain", 0, 1));
            } else if (std.mem.eql(u8, name, "-pan")) {
                t.pan = @floatCast(try real(it, spec[i + 1], "pan", -1, 1));
            } else return it.fail("bad option \"{s}\": must be -choke, -gain, or -pan", .{name});
        }
        tracks[k] = t;
        lists[k] = try it.list(items[2 * k + 1]);
        if (lists[k].len == 0) return it.failCode("ZTCL AUDIO VALUE", "a track has no steps", .{});
        if (lists[k].len > engine_mod.max_steps) return it.failCode("ZTCL AUDIO LIMIT", "too many steps in a track: at most {d}", .{engine_mod.max_steps});
        total += lists[k].len;
    }
    const a = gpa(it);
    const all = try a.alloc(Step, total);
    errdefer a.free(all);
    var at: usize = 0;
    var longest: u32 = 0;
    for (tracks, lists) |*t, l| {
        for (l, 0..) |x, k| all[at + k] = try parseStep(it, x);
        t.steps = all[at..][0..l.len];
        at += l.len;
        longest = @max(longest, @as(u32, @intCast(l.len)));
    }
    const own = try a.dupe(Track, tracks);
    errdefer a.free(own);
    const sh = try a.alloc(u32, n);
    errdefer a.free(sh);
    for (lists, 0..) |l, k| sh[k] = @intCast(l.len);
    const t = try a.create(Tracks);
    t.* = .{ .tracks = own, .longest = longest, .all = all };
    shape.* = sh;
    return t;
}

const pattern_usage = "ztcl::audio pattern tracks ?option value ...?";

fn pattern(it: *Interp, s: *State, args: []const Value) Error!Value {
    if (args.len == 0) return it.failCode("TCL WRONGARGS", "wrong # args: should be \"{s}\"", .{pattern_usage});
    const e = try running(it, s);
    if ((args.len - 1) % 2 != 0) return it.fail("value for \"{s}\" missing", .{try it.str(args[args.len - 1])});
    var o: Opts = .{};
    var accent: f64 = 0.6;
    var at = e.frame;
    var script: []const u8 = "";
    var i: usize = 1;
    while (i < args.len) : (i += 2) {
        const name = try it.str(args[i]);
        const v = args[i + 1];
        if (std.mem.eql(u8, name, "-in") or std.mem.eql(u8, name, "-at")) {
            at = try whenOf(it, e, name, v);
        } else if (std.mem.eql(u8, name, "-command")) {
            script = try it.str(v);
        } else if (!try patternOption(it, &o, &accent, name, v))
            return it.fail("bad option \"{s}\": must be -accent, -at, -command, -countin, -gap, -in, -loop, -meter, -subdivision, -swing, or -tempo", .{name});
    }
    if (s.patterns.count() >= engine_mod.max_patterns) return it.failCode("ZTCL AUDIO LIMIT", "too many patterns: at most {d}", .{engine_mod.max_patterns});
    try checkPattern(it, o, &.{});
    const a = gpa(it);
    var shape: []u32 = &.{};
    const tracks = try buildTracks(it, s, args[0], &shape);
    var info_: PatInfo = .{ .slot = 0, .opts = o, .accent = accent, .tracks = "", .shape = shape, .command = "" };
    // The engine owns the tracks after the push.
    var owned = true;
    errdefer if (owned) {
        freeTracks(a, tracks);
        freePattern(a, info_);
    };
    try checkPattern(it, o, shape);
    info_.tracks = try a.dupe(u8, try it.str(args[0]));
    info_.command = try a.dupe(u8, script);
    // The first slot that no pattern holds.
    var used: [engine_mod.max_patterns]bool = @splat(false);
    for (s.patterns.values()) |p| used[p.slot] = true;
    info_.slot = @intCast(std.mem.indexOfScalar(bool, &used, false).?);
    const d = try device.state(it);
    const id = d.next;
    try s.patterns.ensureUnusedCapacity(a, 1);
    if (!e.cmds.push(.{ .pattern = .{ .slot = info_.slot, .id = id, .tracks = tracks, .opts = o, .at = at } }))
        return it.failCode("ZTCL AUDIO BUSY", "the audio engine is busy", .{});
    owned = false;
    d.next += 1;
    s.patterns.putAssumeCapacity(id, info_);
    try pump(it, s);
    return .{ .str = try std.fmt.allocPrint(it.alloc(), "pattern{d}", .{id}) };
}

fn seqOf(s: *State, p: PatInfo) ?*engine_mod.Seq {
    const e = s.engine orelse return null;
    if (e.seqs[p.slot]) |*q| return q;
    return null;
}

fn tempoCmd(it: *Interp, s: *State, args: []const Value) Error!Value {
    if (args.len != 2 and args.len != 4) return it.wrongArgs("ztcl::audio tempo pattern bpm ?-bar n|-at frame?");
    const id = try patternId(it, s, try it.str(args[0]));
    const p = s.patterns.get(id).?;
    const milli: u32 = @intFromFloat(@round(try real(it, args[1], "tempo", 20, 400) * 1000));
    const e = try running(it, s);
    var when: engine_mod.When = .now;
    if (args.len == 4) {
        const opt = try it.str(args[2]);
        if (std.mem.eql(u8, opt, "-bar")) {
            const n = try it.int(args[3]);
            if (n < 1) return it.failCode("ZTCL AUDIO VALUE", "bad bar \"{d}\": must be 1 or more", .{n});
            when = .{ .bar = n };
        } else if (std.mem.eql(u8, opt, "-at")) {
            when = .{ .frame = try whenOf(it, e, opt, args[3]) };
        } else return it.fail("bad option \"{s}\": must be -at or -bar", .{opt});
    }
    if (seqOf(s, p)) |q| if (q.waiting.load(.acquire) >= engine_mod.max_waiting)
        return it.failCode("ZTCL AUDIO LIMIT", "too many tempo changes wait: at most {d}", .{engine_mod.max_waiting});
    if (!e.cmds.push(.{ .tempo = .{ .slot = p.slot, .id = id, .milli = milli, .when = when } })) return it.failCode("ZTCL AUDIO BUSY", "the audio engine is busy", .{});
    try pump(it, s);
    return Value.empty;
}

fn stopPattern(it: *Interp, s: *State, args: []const Value) Error!Value {
    const text = try it.str(args[0]);
    if (args.len != 1 and args.len != 3) return it.wrongArgs("ztcl::audio stop id ?-in ms|-at frame?");
    const id = idOf(text, "pattern") orelse return lookup(it, text);
    const p = s.patterns.get(id) orelse return Value.empty;
    const e = try running(it, s);
    var at = e.frame;
    if (args.len == 3) {
        const opt = try it.str(args[1]);
        if (!std.mem.eql(u8, opt, "-in") and !std.mem.eql(u8, opt, "-at")) return it.fail("bad option \"{s}\": must be -at or -in", .{opt});
        at = try whenOf(it, e, opt, args[2]);
    }
    if (!e.cmds.push(.{ .pattern_stop = .{ .slot = p.slot, .id = id, .at = at } })) return it.failCode("ZTCL AUDIO BUSY", "the audio engine is busy", .{});
    try pump(it, s);
    return Value.empty;
}

const pattern_options = [_][]const u8{ "-accent", "-command", "-countin", "-gap", "-loop", "-meter", "-subdivision", "-swing", "-tempo", "-tracks" };

fn patternGet(it: *Interp, s: *State, id: u32, name: []const u8) Error!Value {
    const p = s.patterns.get(id).?;
    const o = p.opts;
    const eql = std.mem.eql;
    if (eql(u8, name, "-tempo")) {
        const m = if (seqOf(s, p)) |q| q.tempo_now.load(.acquire) else o.milli;
        return num(it, @as(f64, @floatFromInt(m)) / 1000);
    }
    if (eql(u8, name, "-meter")) return .{ .str = try std.fmt.allocPrint(it.alloc(), "{d}/{d}", .{ o.beats, o.note }) };
    if (eql(u8, name, "-subdivision")) return .{ .int = o.sub };
    if (eql(u8, name, "-swing")) return num(it, @as(f64, @floatFromInt(o.swing)) / 1_000_000);
    if (eql(u8, name, "-accent")) return num(it, p.accent);
    if (eql(u8, name, "-loop")) return .{ .int = o.loop };
    if (eql(u8, name, "-gap")) {
        if (o.play == 0) return Value.empty;
        return value.newList(it.alloc(), &.{ .{ .int = o.play }, .{ .int = o.mute } });
    }
    if (eql(u8, name, "-countin")) return .{ .int = o.countin };
    if (eql(u8, name, "-tracks")) return .{ .str = p.tracks };
    if (eql(u8, name, "-command")) return .{ .str = p.command };
    return it.fail("bad option \"{s}\": must be -accent, -command, -countin, -gap, -loop, -meter, -subdivision, -swing, -tempo, or -tracks", .{name});
}

fn configurePattern(it: *Interp, s: *State, text: []const u8, args: []const Value) Error!Value {
    const id = try patternId(it, s, text);
    if (args.len == 0) {
        var items: std.ArrayList(Value) = .empty;
        for (pattern_options) |o| try items.appendSlice(it.alloc(), &.{ .{ .str = o }, try patternGet(it, s, id, o) });
        return value.newList(it.alloc(), items.items);
    }
    if (args.len == 1) return patternGet(it, s, id, try it.str(args[0]));
    if (args.len % 2 != 0) return it.fail("value for \"{s}\" missing", .{try it.str(args[args.len - 1])});
    const p = s.patterns.getPtr(id).?;
    var o = p.opts;
    var accent = p.accent;
    var tracks_v: ?Value = null;
    var milli: ?u32 = null;
    var script: ?[]const u8 = null;
    var timing = false;
    var i: usize = 0;
    while (i < args.len) : (i += 2) {
        const name = try it.str(args[i]);
        const v = args[i + 1];
        if (std.mem.eql(u8, name, "-tracks")) {
            tracks_v = v;
        } else if (std.mem.eql(u8, name, "-command")) {
            script = try it.str(v);
        } else if (std.mem.eql(u8, name, "-countin")) {
            return it.fail("option \"-countin\" is read-only", .{});
        } else if (std.mem.eql(u8, name, "-tempo")) {
            _ = try patternOption(it, &o, &accent, name, v);
            milli = o.milli;
        } else if (try patternOption(it, &o, &accent, name, v)) {
            timing = true;
        } else _ = try patternGet(it, s, id, name);
    }
    const e = try running(it, s);
    const a = gpa(it);
    try checkPattern(it, o, p.shape);
    var tracks: ?*Tracks = null;
    var shape: []u32 = &.{};
    errdefer if (tracks) |t| {
        freeTracks(a, t);
        a.free(shape);
    };
    var tracks_text: []const u8 = "";
    if (tracks_v) |v| {
        tracks = try buildTracks(it, s, v, &shape);
        try checkPattern(it, o, shape);
        var old: u32 = 0;
        for (p.shape) |n| old = @max(old, n);
        const want = @max(old, o.barSteps());
        const got = tracks.?.cycle(o.barSteps());
        if (got != want) return it.failCode("ZTCL AUDIO VALUE", "bad tracks: a cycle of {d} steps must stay {d} steps", .{ got, want });
        tracks_text = try a.dupe(u8, try it.str(v));
    }
    const command = if (script) |t| try a.dupe(u8, t) else null;
    if (e.cmds.room() < 3) {
        if (command) |c| a.free(c);
        if (tracks_v != null) a.free(tracks_text);
        return it.failCode("ZTCL AUDIO BUSY", "the audio engine is busy", .{});
    }
    if (timing) _ = e.cmds.push(.{ .pattern_opts = .{ .slot = p.slot, .id = id, .opts = o } });
    if (milli) |m| _ = e.cmds.push(.{ .tempo = .{ .slot = p.slot, .id = id, .milli = m, .when = .next_bar } });
    if (tracks) |t| {
        _ = e.cmds.push(.{ .pattern_tracks = .{ .slot = p.slot, .id = id, .tracks = t } });
        a.free(p.tracks);
        a.free(p.shape);
        p.tracks = tracks_text;
        p.shape = shape;
        tracks = null;
    }
    if (command) |c| {
        a.free(p.command);
        p.command = c;
    }
    p.opts = o;
    p.accent = accent;
    try pump(it, s);
    return Value.empty;
}

fn patternPosition(it: *Interp, s: *State, text: []const u8) Error!Value {
    const id = try patternId(it, s, text);
    const p = s.patterns.get(id).?;
    const q = seqOf(s, p) orelse return lookup(it, text);
    const pos = engine_mod.Position.unpack(q.now.load());
    return value.newList(it.alloc(), &.{
        .{ .str = "bar" },   .{ .int = pos.bar },
        .{ .str = "beat" },  .{ .int = pos.beat },
        .{ .str = "step" },  .{ .int = pos.step },
        .{ .str = "muted" }, .{ .int = @intFromBool(pos.muted) },
    });
}

// ---- The clock, render, and info ----

/// The position of the clock. With `heard`, the frame that the ear hears
/// now: the frame of the clock less the render lead, at least 0.
fn position(it: *Interp, s: *State, heard: bool) Error!Value {
    const e = try running(it, s);
    const lead: u64 = if (heard) @as(u64, leadMs(s)) * e.rate / 1000 else 0;
    const frame: u64 = e.frame -| lead;
    const r: f64 = @floatFromInt(e.rate);
    const f: f64 = @floatFromInt(frame);
    return value.newList(it.alloc(), &.{
        .{ .str = "frame" }, .{ .int = @intCast(frame) },
        .{ .str = "ms" },    try num(it, f * 1000 / r),
        .{ .str = "time" },  .{ .int = @intCast(frame * 1_000_000_000 / e.rate) },
    });
}

/// Applies the commands of an offline engine at once: its voice ends and
/// its freed sounds.
fn pump(it: *Interp, s: *State) Error!void {
    const e = s.engine orelse return;
    if (s.device != .offline) return;
    var none: [0]f32 = .{};
    e.render(&none);
    _ = try drain(it, s);
}

/// Reads the beats, the events, and the freed memory of the engine.
/// True when it took one.
fn drain(it: *Interp, s: *State) Error!bool {
    const e = s.engine orelse return false;
    var took = false;
    while (e.beats.pop()) |b| {
        took = true;
        const p = s.patterns.get(b.id) orelse continue;
        if (p.command.len == 0) continue;
        try device.queue(it, p.command, .{ .beat = .{ .bar = b.bar, .beat = b.beat, .step = b.step, .accent = b.accent, .muted = b.muted, .frame = b.frame } });
    }
    while (e.events.pop()) |ev| {
        took = true;
        if (s.patterns.fetchSwapRemove(ev.id)) |kv| {
            freePattern(gpa(it), kv.value);
            continue;
        }
        const kv = s.voices.fetchSwapRemove(ev.id) orelse continue;
        // The sound of `play FILE` goes with its voice. The engine gives
        // it back on `freed` after it drops it.
        if (kv.value.owned) if (s.sounds.fetchSwapRemove(kv.value.sound)) |snd| {
            if (!e.cmds.push(.{ .free = snd.value })) try s.sounds.put(gpa(it), kv.value.sound, snd.value);
        };
        try device.finishWith(it, ev.id, .{ .sound = if (ev.stopped) .stopped else .done });
    }
    while (e.freed.pop()) |snd| freeSound(gpa(it), snd);
    while (e.retired.pop()) |t| freeTracks(gpa(it), t);
    while (e.old_schedules.pop()) |q| gpa(it).free(q);
    return took;
}

fn render(it: *Interp, s: *State, args: []const Value) Error!Value {
    if (args.len != 1 and args.len != 3) return it.wrongArgs("ztcl::audio render ms ?-format s16|f32?");
    const e = try running(it, s);
    if (s.device != .offline) return it.failCode("ZTCL AUDIO DEVICE", "render needs the device offline", .{});
    var f32_out = false;
    if (args.len == 3) {
        const opt = try it.str(args[1]);
        if (!std.mem.eql(u8, opt, "-format")) return it.fail("bad option \"{s}\": must be -format", .{opt});
        const t = try it.str(args[2]);
        if (std.mem.eql(u8, t, "f32")) f32_out = true else if (!std.mem.eql(u8, t, "s16")) return it.fail("bad format \"{s}\": must be f32 or s16", .{t});
    }
    const ms = try real(it, args[0], "time", 0, max_render_ms);
    const frames: u64 = @intFromFloat(@round(ms * @as(f64, @floatFromInt(e.rate)) / 1000));
    const width: usize = if (f32_out) 4 else 2;
    const out = try it.alloc().alloc(u8, @intCast(frames * 2 * width));
    try it.checkMem();
    var buf: [block * 2]f32 = undefined;
    var done: u64 = 0;
    while (done < frames) {
        const n: usize = @intCast(@min(block, frames - done));
        const units: u64 = @max(1, e.live() + e.patterns()) * ((n + 63) / 64);
        try it.spendUnits(units);
        e.render(buf[0 .. n * 2]);
        for (buf[0 .. n * 2], 0..) |x, k| {
            const at: usize = @intCast((done * 2 + k) * width);
            if (f32_out) {
                std.mem.writeInt(u32, out[at..][0..4], @bitCast(x), .little);
            } else {
                const c = std.math.clamp(x, -1, 1);
                std.mem.writeInt(i16, out[at..][0..2], @intFromFloat(@round(c * 32767)), .little);
            }
        }
        _ = try drain(it, s);
        done += n;
    }
    return @import("../more.zig").bytesValue(it, out);
}

fn info(it: *Interp, s: *State, args: []const Value) Error!Value {
    if (args.len > 1) return it.wrongArgs("ztcl::audio info ?id?");
    if (args.len == 0) {
        var items: std.ArrayList(Value) = .empty;
        for (s.sounds.keys()) |id| try items.append(it.alloc(), .{ .str = try std.fmt.allocPrint(it.alloc(), "sound{d}", .{id}) });
        for (s.voices.keys()) |id| try items.append(it.alloc(), .{ .str = try std.fmt.allocPrint(it.alloc(), "voice{d}", .{id}) });
        for (s.patterns.keys()) |id| try items.append(it.alloc(), .{ .str = try std.fmt.allocPrint(it.alloc(), "pattern{d}", .{id}) });
        return value.newList(it.alloc(), items.items);
    }
    const text = try it.str(args[0]);
    if (std.mem.eql(u8, text, "engine")) {
        // The voices that sound, the notes that wait for a voice, and the
        // two limits.
        const e = s.engine;
        const vals = [_]Value{
            .{ .str = "playing" },  .{ .int = if (e) |x| x.playing.load(.acquire) else 0 },
            .{ .str = "queued" },   .{ .int = if (e) |x| x.scheduled.load(.acquire) else 0 },
            .{ .str = "voices" },   .{ .int = s.nvoices },
            .{ .str = "schedule" }, .{ .int = s.schedule },
        };
        return value.newList(it.alloc(), &vals);
    }
    if (idOf(text, "pattern") != null) {
        const id = try patternId(it, s, text);
        var items: std.ArrayList(Value) = .empty;
        try items.appendSlice(it.alloc(), &.{ .{ .str = "type" }, .{ .str = "pattern" } });
        for (pattern_options) |o| try items.appendSlice(it.alloc(), &.{ .{ .str = o[1..] }, try patternGet(it, s, id, o) });
        return value.newList(it.alloc(), items.items);
    }
    var items: std.ArrayList(Value) = .empty;
    try items.appendSlice(it.alloc(), &.{ .{ .str = "type" }, .{ .str = kindOf(text) } });
    _ = try idOption(it, s, text, "-gain");
    for (optionsOf(text)) |o| try items.appendSlice(it.alloc(), &.{ .{ .str = o[1..] }, try idOption(it, s, text, o) });
    return value.newList(it.alloc(), items.items);
}

/// Runs a subcommand of the engine. Gives null for a subcommand of
/// `audio.zig`.
pub fn dispatch(it: *Interp, sub: []const u8, args: []const Value, readFile: *const fn (*Interp, Value) Error![]const u8) Error!?Value {
    const eql = std.mem.eql;
    if (eql(u8, sub, "configure")) {
        const s = try state(it);
        if (args.len > 0) {
            const first = try it.str(args[0]);
            if (idOf(first, "pattern") != null) return try configurePattern(it, s, first, args[1..]);
            if (first.len > 0 and first[0] != '-') return try configureId(it, s, first, args[1..]);
        }
        return try configureEngine(it, s, args);
    }
    if (eql(u8, sub, "cget")) {
        const s = try state(it);
        if (args.len == 1) return try engineOption(it, s, try it.str(args[0]));
        if (args.len == 2) {
            const text = try it.str(args[0]);
            if (idOf(text, "pattern") != null) return try patternGet(it, s, try patternId(it, s, text), try it.str(args[1]));
            return try idOption(it, s, text, try it.str(args[1]));
        }
        return it.wrongArgs("ztcl::audio cget ?id? option");
    }
    if (eql(u8, sub, "load")) return try load(it, try state(it), args, readFile);
    if (eql(u8, sub, "unload")) {
        if (args.len != 1) return it.wrongArgs("ztcl::audio unload sound");
        return try unload(it, try state(it), try it.str(args[0]));
    }
    if (eql(u8, sub, "position")) {
        // -heard: the frame of the clock less the render lead. The device
        // offline has no lead, so there the two are the same.
        var rest = args;
        var heard = false;
        if (rest.len > 0 and eql(u8, try it.str(rest[0]), "-heard")) {
            rest = rest[1..];
            heard = true;
        }
        if (rest.len > 1) return it.wrongArgs("ztcl::audio position ?-heard? ?pattern?");
        const s = try state(it);
        if (rest.len == 1) return try patternPosition(it, s, try it.str(rest[0]));
        return try position(it, s, heard);
    }
    if (eql(u8, sub, "pattern")) return try pattern(it, try state(it), args);
    if (eql(u8, sub, "tempo")) return try tempoCmd(it, try state(it), args);
    if (eql(u8, sub, "render")) return try render(it, try state(it), args);
    if (eql(u8, sub, "info")) return try info(it, try state(it), args);
    // A word of the form soundN is an id of the engine, and FILE a file.
    if (eql(u8, sub, "play") and args.len >= 1 and idOf(try it.str(args[0]), "sound") != null) return try play(it, try state(it), args);
    if (eql(u8, sub, "stop") and args.len >= 1 and idOf(try it.str(args[0]), "voice") != null) return try stop(it, try state(it), args);
    // `volume VOICE ?V?` is the gain of a voice, as for a sound of the host.
    if (eql(u8, sub, "volume") and (args.len == 1 or args.len == 2) and idOf(try it.str(args[0]), "voice") != null) {
        const s = try state(it);
        const text = try it.str(args[0]);
        if (args.len == 2) _ = try configureId(it, s, text, &.{ .{ .str = "-gain" }, args[1] });
        return try idOption(it, s, text, "-gain");
    }
    if (eql(u8, sub, "stop") and args.len >= 1 and idOf(try it.str(args[0]), "pattern") != null) return try stopPattern(it, try state(it), args);
    return null;
}

test {
    _ = @import("cmd_test.zig");
}
