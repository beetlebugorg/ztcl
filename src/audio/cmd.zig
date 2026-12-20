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
    if (eql(u8, name, "-voices")) return .{ .int = s.nvoices };
    if (eql(u8, name, "-schedule")) return .{ .int = s.schedule };
    return it.fail("bad option \"{s}\": must be -category, -command, -device, -interruption, -latency, -lead, -nowplaying, -rate, -schedule, or -voices", .{name});
}

/// The render lead in ms: the time from a frame in `render` to the ear.
/// The device offline has none. A live output gives the lead of the last
/// event `route`, else the latency that the host gave at the open.
fn leadMs(s: *const State) u32 {
    if (s.device == .offline or !s.live) return 0;
    return s.route_lead orelse s.info.latency_ms;
}

const engine_options = [_][]const u8{ "-category", "-command", "-device", "-interruption", "-latency", "-lead", "-nowplaying", "-rate", "-schedule", "-voices" };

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
            category = std.meta.stringToEnum(device.AudioCategory, t) orelse return it.fail("bad category \"{s}\": must be ambient, playandrecord, or playback", .{t});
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
        } else if (std.mem.eql(u8, name, "-lead")) {
            return it.fail("option \"-lead\" is read-only", .{});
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

// ---- Tests: the device offline, so each run gives the same bytes ----

fn testInterp(it: *Interp) !void {
    try it.init(std.testing.allocator);
    @import("../testkit.zig").fakeEvents(it);
    try it.allow(@backingInt(interp.Capability.audio) | @backingInt(interp.Capability.event));
}

fn expectEval(it: *Interp, script: []const u8, want: []const u8) !void {
    const got = it.eval(script) catch {
        std.debug.print("error: {s}\n", .{try it.str(it.result)});
        return error.TestUnexpectedResult;
    };
    try std.testing.expectEqualStrings(want, try it.str(got));
}

fn expectError(it: *Interp, script: []const u8, msg: []const u8, code: []const u8) !void {
    _ = it.eval(script) catch {
        try std.testing.expectEqualStrings(msg, try it.str(it.result));
        try std.testing.expectEqualStrings(code, try it.str(it.err.code));
        return;
    };
    return error.TestUnexpectedResult;
}

test "audio engine: a note takes a voice at its start, so 10,000 queued notes all sound (#2517)" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    try expectEval(&it,
        \\ztcl::audio configure -device offline -rate 48000
        \\set s [ztcl::audio load -wave sine -freq 440 -length 100 -gain 0.2]
        \\set d [ztcl::audio cget -schedule]
        \\ztcl::audio configure -schedule 16384
        \\for {set i 0} {$i < 10000} {incr i} { ztcl::audio play $s -at [expr {$i * 288}] }
        \\list $d [ztcl::audio info engine]
    , "256 {playing 0 queued 10000 voices 64 schedule 16384}");
    // Each second of the render has sound: no note was stolen before it
    // started.
    try expectEval(&it,
        \\set pcm [ztcl::audio render 60000 -format s16]
        \\set zero [string repeat \x00 192000]
        \\set silent 0
        \\for {set k 0} {$k < 60} {incr k} {
        \\    if {[string range $pcm [expr {$k * 192000}] [expr {$k * 192000 + 191999}]] eq $zero} {incr silent}
        \\}
        \\list $silent [dict get [ztcl::audio info engine] queued]
    , "0 0");
    // A stop before the start of a note: the note never sounds. A voice
    // count of 1 steals the playing note, never a note that waits.
    try expectEval(&it,
        \\ztcl::audio render 1000
        \\ztcl::audio configure -voices 1
        \\set a [ztcl::audio play $s -in 10]
        \\ztcl::audio stop $a
        \\set b [ztcl::audio play $s -in 500]
        \\set c [ztcl::audio play $s -in 520]
        \\set pcm [ztcl::audio render 400 -format s16]
        \\list [expr {$pcm eq [string repeat \x00 [string length $pcm]]}] [ztcl::audio cget -voices] [dict get [ztcl::audio info engine] queued]
    , "1 1 2");
    try expectError(&it, "ztcl::audio configure -voices 65", "bad voice count \"65\": must be 1 to 64", "ZTCL AUDIO VALUE");
    // A full schedule refuses a play: it drops no note.
    try expectError(&it,
        \\ztcl::audio configure -voices 64
        \\for {set i 0} {$i < 20000} {incr i} { ztcl::audio play $s -in 1000000 }
    , "the schedule of the audio engine is full: 16384 notes wait", "ZTCL AUDIO FULL");
    // The schedule takes its size from -schedule, and does not shrink
    // below the notes that wait (#2544).
    try expectError(&it, "ztcl::audio configure -schedule 0", "bad schedule \"0\": must be 1 to 16384", "ZTCL AUDIO VALUE");
    try expectError(&it, "ztcl::audio configure -schedule 10", "can't make the schedule 10: 16384 notes wait", "ZTCL AUDIO BUSY");
}

test "audio engine: a voice starts at its exact frame, and render is the same each run" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    try expectEval(&it, "ztcl::audio configure -device offline -rate 48000; ztcl::audio cget -device", "offline");
    try expectEval(&it, "ztcl::audio cget -lead", "0");
    try expectError(&it, "ztcl::audio configure -lead 5", "option \"-lead\" is read-only", "NONE");
    try expectEval(&it, "set click [ztcl::audio load -wave square -freq 1000 -length 5 -attack 0 -release 0]", "sound1");
    try expectEval(&it, "ztcl::audio cget $click -frames", "240");
    try expectEval(&it, "set v [ztcl::audio play $click -at 1000 -gain 0.5]", "voice2");
    // 30 ms = 1440 frames of s16 stereo: the first sound is frame 1000.
    try expectEval(&it,
        \\set b [ztcl::audio render 30]
        \\binary scan $b s* s
        \\list [string length $b] [expr {[lsearch -not -exact $s 0] / 2}] [lindex $s 2000] [lindex $s 2001]
    , "5760 1000 16384 16384");
    // The voice ended at frame 1240, before the end of the render.
    try expectEval(&it, "list [ztcl::audio info] [ztcl::audio position]", "sound1 {frame 1440 ms 30 time 30000000}");
    // The same script in a new engine gives the same bytes.
    try expectEval(&it,
        \\ztcl::audio configure -device none
        \\ztcl::audio configure -device offline
        \\ztcl::audio play $click -at 1000 -gain 0.5
        \\expr {[ztcl::audio render 30] eq $b}
    , "1");
}

test "audio engine: the schedule takes the size of -schedule at the first play (#2544)" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    try expectEval(&it,
        \\ztcl::audio configure -device none
        \\ztcl::audio configure -device offline -schedule 3
        \\set s [ztcl::audio load -wave sine -length 10]
        \\set r [list [catch {foreach k {1 2 3 4} {ztcl::audio play $s -in 100}} m] $m]
        \\ztcl::audio configure -schedule 8
        \\lappend r [string match voice* [ztcl::audio play $s -in 100]] [ztcl::audio info engine]
    , "1 {the schedule of the audio engine is full: 3 notes wait} 1 {playing 0 queued 4 voices 64 schedule 8}");
}

test "audio engine: -command of a voice, stop, -choke, and configure of a voice" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    try expectEval(&it,
        \\ztcl::audio configure -device offline
        \\set s [ztcl::audio load -wave sine -length 100]
        \\set a [ztcl::audio play $s -command {lappend ::ends a}]
        \\set b [ztcl::audio play $s -in 10 -command {lappend ::ends b}]
        \\ztcl::audio configure $b -pan -0.5 -gain 0.25
        \\list [ztcl::audio cget $b -pan] [ztcl::audio configure $b]
    , "-0.5 {-gain 0.25 -pan -0.5 -sound sound1}");
    try expectEval(&it,
        \\ztcl::audio stop $a
        \\ztcl::audio render 50
        \\update
        \\set ::ends
    , "a {status stopped}");
    try expectEval(&it,
        \\ztcl::audio render 100
        \\update
        \\list $::ends [ztcl::audio stop $b] [ztcl::audio info]
    , "{a {status stopped} b {status done}} {} sound1");
    // A choke group stops the voice before it.
    try expectEval(&it,
        \\set ::ends {}
        \\set c [ztcl::audio play $s -choke 1 -command {lappend ::ends c}]
        \\set d [ztcl::audio play $s -choke 1 -in 20 -command {lappend ::ends d}]
        \\ztcl::audio render 30
        \\update
        \\set ::ends
    , "c {status stopped}");
}

test "audio engine: a WAV file, unload, and info" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    const ta = std.testing.allocator;
    const wav = try sound.wavBytes(ta, 24000, 1, &.{ 16384, 16384, 16384, 16384 });
    defer ta.free(wav);
    try it.setVar("wav", try @import("../more.zig").bytesValue(&it, try it.alloc().dupe(u8, wav)));
    try expectEval(&it,
        \\ztcl::audio configure -device offline -rate 48000
        \\set s [ztcl::audio load -data $wav -gain 0.5]
        \\list [ztcl::audio cget $s -frames] [ztcl::audio info $s]
    , "8 {type sound frames 8 gain 0.5 length 0.16666666666666666}");
    try expectEval(&it, "ztcl::audio unload $s; ztcl::audio info", "");
}

test "audio engine: play FILE on the engine, with -volume, -loop, volume, and the unload at the end (ztcl#1140)" {
    // A host with no player of its own plays a file on the engine. The
    // sound of 8 frames plays 3 times, so 24 frames of the render sound.
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    const ta = std.testing.allocator;
    const wav = try sound.wavBytes(ta, 24000, 1, &.{ 16384, 16384, 16384, 16384 });
    defer ta.free(wav);
    try it.setVar("wav", try @import("../more.zig").bytesValue(&it, try it.alloc().dupe(u8, wav)));
    try expectEval(&it,
        \\proc sounding {ms} {
        \\    binary scan [ztcl::audio render $ms] s* out
        \\    expr {([llength $out] - [llength [lsearch -all -exact $out 0]]) / 2}
        \\}
        \\ztcl::audio configure -device offline -rate 48000
        \\set v [ztcl::audio play -data $wav -volume 0.5 -loop 3 -command {lappend ::ends}]
        \\list $v [ztcl::audio volume $v] [ztcl::audio info]
    , "voice2 0.5 {sound1 voice2}");
    // The end of the voice unloads its sound.
    try expectEval(&it, "set n [sounding 1]; update; list $n $::ends [ztcl::audio info]", "24 {{status done}} {}");
    // -loop 0 plays until stop, and volume sets the gain of the voice.
    try expectEval(&it,
        \\set ::ends {}
        \\set w [ztcl::audio play -data $wav -loop 0 -command {lappend ::ends}]
        \\ztcl::audio volume $w 0.25
        \\binary scan [ztcl::audio render 1] s* out
        \\list [sounding 1] [tcl::mathfunc::max {*}$out]
    , "48 4728");
    try expectEval(&it, "ztcl::audio stop $w; ztcl::audio render 10; update; list $::ends [ztcl::audio info]", "{{status stopped}} {}");
    try expectEval(&it, "catch {ztcl::audio volume $w} m; set m", "voice \"voice4\" doesn't exist");
}

test "audio engine: the errors of load -layers" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    _ = try it.eval("ztcl::audio configure -device offline");
    try expectError(&it, "ztcl::audio load -layers {}", "bad layers: must be a list of a top gain and its files, for each layer", "NONE");
    try expectError(&it, "ztcl::audio load -layers {0.5}", "bad layers: must be a list of a top gain and its files, for each layer", "NONE");
    try expectError(&it, "ztcl::audio load -layers {0.5 {}}", "bad layers: a layer needs one file at least", "NONE");
    try expectError(&it, "ztcl::audio load -layers {0.5 a.wav 0.5 b.wav}", "bad layers: each top gain must be above the one before it and above 0", "NONE");
    try expectError(&it, "ztcl::audio load -layers {0 a.wav}", "bad layers: each top gain must be above the one before it and above 0", "NONE");
    try expectError(&it, "ztcl::audio load -layers {0.5 a.wav} -freq 3", "bad option \"-freq\": must be -gain", "NONE");
}

test "audio engine: the errors" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    try expectError(&it, "ztcl::audio load -wave sine", "no audio device: use ztcl::audio configure -device", "ZTCL AUDIO DEVICE");
    try expectError(&it, "ztcl::audio configure -device default", "the audio device is not available on this platform", "ZTCL AUDIO UNAVAILABLE");
    try expectError(&it, "ztcl::audio configure -device loud", "bad device \"loud\": must be default, none, or offline", "NONE");
    try expectError(&it, "ztcl::audio configure -fast 1", "bad option \"-fast\": must be -category, -command, -device, -interruption, -latency, -lead, -nowplaying, -rate, -schedule, or -voices", "NONE");
    _ = try it.eval("ztcl::audio configure -device offline; set s [ztcl::audio load -wave sine]");
    try expectError(&it, "ztcl::audio play sound9", "sound \"sound9\" doesn't exist", "TCL LOOKUP AUDIO sound9");
    try expectError(&it, "ztcl::audio cget voice7 -gain", "voice \"voice7\" doesn't exist", "TCL LOOKUP AUDIO voice7");
    try expectError(&it, "ztcl::audio play $s -gain 2", "bad gain \"2\": must be 0 to 1", "ZTCL AUDIO VALUE");
    try expectError(&it, "ztcl::audio play $s -gain loud", "expected floating-point number but got \"loud\"", "NONE");
    try expectError(&it, "ztcl::audio configure $s -frames 3", "option \"-frames\" is read-only", "NONE");
    try expectError(&it, "ztcl::audio configure -rate 44100", "can't change -rate with sounds loaded: unload them first", "ZTCL AUDIO BUSY");
    try expectError(&it, "ztcl::audio load -data notawav", "not a WAV file of PCM or float, with 1 or 2 channels", "ZTCL AUDIO FORMAT");
    // stop of a voice that ended is no error, as `after cancel`.
    try expectEval(&it, "ztcl::audio stop voice99", "");
}

test "audio engine: the memory and the compute limits" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    _ = try it.eval("ztcl::audio configure -device offline");
    it.mem_limit = it.memUsed() + (4 << 20);
    // 60 s of stereo f32 is 23 MB: an error of the limit, or of the
    // hard cap of the heap.
    if (it.eval("ztcl::audio load -wave sine -length 60000")) |_| return error.TestUnexpectedResult else |_| {}
    try std.testing.expectEqualStrings("", try it.str(try it.eval("ztcl::audio info")));
    it.mem_limit = std.math.maxInt(usize);
    _ = try it.eval("set s [ztcl::audio load -wave sine -length 1000]; ztcl::audio play $s");
    it.compute_limit = 100;
    try expectError(&it, "ztcl::audio render 1000", "compute limit reached", "NONE");
}

test "audio engine: the bytes of a render are the same on each platform" {
    // The hash of the same render on macOS arm64 and on macOS x86-64:
    // waves, a resampled WAV of 44.1 kHz, pan, gain, and -in.
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    const got = try it.eval(
        \\ztcl::audio configure -device offline -rate 48000
        \\set click [ztcl::audio load -wave square -freq 1500 -length 30 -decay 25 -sustain 0]
        \\set tone [ztcl::audio load -wave sine -freq 440 -length 500 -attack 10 -release 50]
        \\set noise [ztcl::audio load -wave noise -length 200]
        \\set pcm {}
        \\for {set i 0} {$i < 4410} {incr i} { lappend pcm [expr {(($i * 37) % 2000 - 1000) * 16}] }
        \\set data [binary format a4ia4a4issiissa4i RIFF [expr {36 + 8820}] WAVE {fmt } 16 1 1 44100 88200 2 16 data 8820][binary format s* $pcm]
        \\set wav [ztcl::audio load -data $data -gain 0.8]
        \\foreach beat {0 1 2 3} { ztcl::audio play $click -at [expr {$beat * 24000}] -gain [expr {$beat ? 0.6 : 1.0}] }
        \\ztcl::audio play $tone -at 1000 -pan -0.3 -gain 0.7
        \\ztcl::audio play $noise -in 300 -pan 0.5 -gain 0.2
        \\ztcl::audio play $wav -in 700
        \\ztcl::audio render 2000 -format f32
    );
    const bytes = try @import("../more.zig").bytesOf(&it, got);
    try std.testing.expectEqual(@as(usize, 768000), bytes.len);
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
    try std.testing.expectEqualStrings("5207bb7345c3f6ce2b6f423168bf67062e9d053ee11e2771a9594bc3c4f1edfe", &std.fmt.bytesToHex(digest, .lower));
}

// ---- Tests of the sequencer ----

/// The procs of the tests of patterns: `onsets BYTES CHANNEL` gives the
/// frame of each start of sound in s16 stereo, and `last BYTES CHANNEL`
/// the last frame with sound.
const seq_procs =
    \\proc onsets {b ch {base 0}} {
    \\    binary scan $b s* s
    \\    set on {}
    \\    set prev 0
    \\    for {set i $ch} {$i < [llength $s]} {incr i 2} {
    \\        set v [expr {[lindex $s $i] != 0}]
    \\        if {$v && !$prev} { lappend on [expr {$base + $i / 2}] }
    \\        set prev $v
    \\    }
    \\    return $on
    \\}
    \\proc last {b ch} {
    \\    binary scan $b s* s
    \\    for {set i [expr {[llength $s] - 2 + $ch}]} {$i >= 0} {incr i -2} {
    \\        if {[lindex $s $i] != 0} { return [expr {$i / 2}] }
    \\    }
    \\    return -1
    \\}
    \\ztcl::audio configure -device offline -rate 48000
    \\set k [ztcl::audio load -wave square -freq 1 -length 5 -attack 0 -release 0]
    \\set long [ztcl::audio load -wave square -freq 1 -length 1500 -attack 0 -release 0]
;

fn seqInterp(it: *Interp) !void {
    try testInterp(it);
    _ = try it.eval(seq_procs);
}

test "audio pattern: the frame of each onset in straight time, and the beats" {
    var it: Interp = undefined;
    try seqInterp(&it);
    defer it.deinit();
    // 120 BPM, sixteenths: a step is 6,000 frames. {x 240} is one step late.
    try expectEval(&it,
        \\set m [ztcl::audio pattern [list $k {X . x . {x 240} . . . x x x x . . . .}] -subdivision 4 -loop 1 -command {lappend ::beats}]
        \\onsets [ztcl::audio render 2100] 0
    , "0 12000 30000 48000 54000 60000 66000");
    try expectEval(&it, "update; set ::beats",
        \\{bar 1 beat 1 step 1 accent 1 muted 0 frame 0} {bar 1 beat 2 step 5 accent 0 muted 0 frame 24000} {bar 1 beat 3 step 9 accent 0 muted 0 frame 48000} {bar 1 beat 4 step 13 accent 0 muted 0 frame 72000}
    );
    // -loop 1 ended the pattern at bar 2.
    try expectEval(&it, "list [ztcl::audio info] [ztcl::audio stop $m]", "{sound1 sound2} {}");
}

test "audio pattern: each beat at 120 BPM is a multiple of 24,000 frames after 10 minutes" {
    var it: Interp = undefined;
    try seqInterp(&it);
    defer it.deinit();
    try expectEval(&it,
        \\set ::f {}
        \\set m [ztcl::audio pattern [list $k {X x x x}] -command {apply {{b} {lappend ::f [dict get $b frame]}}}]
        \\for {set i 0} {$i < 60} {incr i} { ztcl::audio render 10000; update }
        \\set bad {}
        \\foreach x $::f { if {$x % 24000} { lappend bad $x } }
        \\list [llength $::f] [lindex $::f end] $bad [ztcl::audio position $m]
    , "1200 28776000 {} {bar 300 beat 4 step 4 muted 0}");
}

test "audio pattern: a tempo change at a frame keeps the position, and the beats stay exact" {
    var it: Interp = undefined;
    try seqInterp(&it);
    defer it.deinit();
    // 96 BPM is 30,000 frames a beat, so frame 45,000 is beat 1.5. From
    // there 120 BPM: beat 2 is half a beat of 24,000 frames later.
    try expectEval(&it,
        \\set ::f {}
        \\set m [ztcl::audio pattern [list $k {X x x x}] -tempo 96 -command {apply {{b} {lappend ::f [dict get $b frame]}}}]
        \\ztcl::audio tempo $m 120 -at 45000
        \\for {set i 0} {$i < 60} {incr i} { ztcl::audio render 10000; update }
        \\set bad {}
        \\foreach x [lrange $::f 2 end] { if {($x - 57000) % 24000} { lappend bad $x } }
        \\list [lrange $::f 0 3] $bad [ztcl::audio cget $m -tempo]
    , "{0 30000 57000 81000} {} 120");
}

test "audio pattern: a tempo change at a bar and at once" {
    var it: Interp = undefined;
    try seqInterp(&it);
    defer it.deinit();
    // 96 BPM to 104 BPM at bar 3, frame 240,000: a beat is 27,692.3 frames.
    try expectEval(&it,
        \\set m [ztcl::audio pattern [list $k {X x x x}] -tempo 96]
        \\ztcl::audio tempo $m 104 -bar 3
        \\set on [onsets [ztcl::audio render 7000] 0]
        \\list [lrange $on 7 11] [ztcl::audio cget $m -tempo]
    , "{210000 240000 267692 295384 323076} 104");
    // At once: the next beat comes at the new tempo from the frame of now.
    try expectEval(&it,
        \\ztcl::audio configure -device none
        \\ztcl::audio configure -device offline
        \\set m [ztcl::audio pattern [list $k {X x x x}] -tempo 120]
        \\set b [ztcl::audio render 750]
        \\ztcl::audio tempo $m 60
        \\onsets [ztcl::audio render 2000] 0 36000
    , "60000 108000");
    // configure -tempo applies at the next bar.
    try expectEval(&it,
        \\ztcl::audio configure -device none
        \\ztcl::audio configure -device offline
        \\set m [ztcl::audio pattern [list $k {X x x x}] -tempo 120]
        \\ztcl::audio render 100
        \\ztcl::audio configure $m -tempo 60
        \\list [onsets [ztcl::audio render 3000] 0 4800] [ztcl::audio cget $m -tempo]
    , "{24000 48000 72000 96000 144000} 60");
}

test "audio pattern: swing of a third and of a half, with subdivision 2 and 4" {
    var it: Interp = undefined;
    try seqInterp(&it);
    defer it.deinit();
    try expectEval(&it,
        \\set out {}
        \\foreach {sub sw} {2 0 2 0.333 2 0.5 4 0.333 4 0.5} {
        \\    ztcl::audio configure -device none
        \\    ztcl::audio configure -device offline
        \\    ztcl::audio pattern [list $k [lrepeat [expr {4 * $sub}] x]] -subdivision $sub -swing $sw -loop 1
        \\    lappend out [lrange [onsets [ztcl::audio render 1000] 0] 0 3]
        \\}
        \\join $out \n
    ,
        \\0 12000 24000 36000
        \\0 16000 24000 40000
        \\0 18000 24000 42000
        \\0 8000 12000 20000
        \\0 9000 12000 21000
    );
}

test "audio pattern: a gap of 4 bars and 2, and a count-in" {
    var it: Interp = undefined;
    try seqInterp(&it);
    defer it.deinit();
    // A bar is 96,000 frames. Bars 5 and 6 are muted, and post their beats.
    try expectEval(&it,
        \\set ::m {}
        \\set p [ztcl::audio pattern [list $k {X . . .}] -gap {4 2} -command {apply {{b} {if {[dict get $b beat] == 1} {lappend ::m [dict get $b muted]}}}}]
        \\set on [onsets [ztcl::audio render 4100] 0]
        \\set mid [ztcl::audio position $p]
        \\lappend on {*}[onsets [ztcl::audio render 4000] 0 196800]
        \\set muted [ztcl::audio position -heard $p]
        \\lappend on {*}[onsets [ztcl::audio render 6000] 0 388800]
        \\update
        \\list $on $::m $mid $muted
    , "{0 96000 192000 288000 576000 672000} {0 0 0 0 1 1 0 0} {bar 3 beat 1 step 1 muted 0} {bar 5 beat 1 step 1 muted 1}");
    // A count-in of one bar: four clicks, then bar 1 at frame 96,000.
    try expectEval(&it,
        \\ztcl::audio configure -device none
        \\ztcl::audio configure -device offline
        \\set ::b {}
        \\ztcl::audio pattern [list $k {X . x .}] -countin 1 -command {apply {{b} {lappend ::b [dict get $b bar].[dict get $b beat]}}}
        \\set on [onsets [ztcl::audio render 4100] 0]
        \\update
        \\list $on $::b
    , "{0 24000 48000 72000 96000 144000 192000} {0.1 0.2 0.3 0.4 1.1 1.2 1.3 1.4 2.1}");
}

test "audio pattern: a pattern of two bars with a shorter track, and a choke group" {
    var it: Interp = undefined;
    try seqInterp(&it);
    defer it.deinit();
    // The kick has 8 steps, two bars, on the left; the hi-hat 1 step, on
    // each beat, on the right. The cycle is the longest track.
    try expectEval(&it,
        \\ztcl::audio pattern [list [list $k -pan -1] {X . . . . . X .} [list $k -pan 1 -gain 0.5] {x}] -loop 4
        \\set b [ztcl::audio render 8100]
        \\list [onsets $b 0] [llength [onsets $b 1]] [ztcl::audio info]
    , "{0 144000 192000 336000} 16 {sound1 sound2}");
    // The open hi-hat (left) and the closed one (right) share choke group
    // 1: the closed hit at beat 3 stops the open one with a fade of 64
    // frames.
    try expectEval(&it,
        \\ztcl::audio configure -device none
        \\ztcl::audio configure -device offline
        \\ztcl::audio pattern [list [list $long -pan -1 -choke 1] {X . . .} [list $k -pan 1 -choke 1] {. . x .}] -loop 1
        \\set b [ztcl::audio render 2000]
        \\list [last $b 0] [onsets $b 1]
    , "48063 48000");
}

test "audio pattern: configure -tracks applies at the next step, with no hit played twice" {
    var it: Interp = undefined;
    try seqInterp(&it);
    defer it.deinit();
    try expectEval(&it,
        \\set m [ztcl::audio pattern [list $k {x x x x}] -loop 1]
        \\set b [ztcl::audio render 530]
        \\ztcl::audio configure $m -tracks [list $k {x x . X}]
        \\set on [concat [onsets $b 0] [onsets [ztcl::audio render 1500] 0 25440]]
        \\list $on [ztcl::audio info]
    , "{0 24000 72000} {sound1 sound2}");
    try expectError(&it, "set m [ztcl::audio pattern [list $k {x x x x}]]; ztcl::audio configure $m -tracks [list $k {x x x x x x x x}]", "bad tracks: a cycle of 8 steps must stay 4 steps", "ZTCL AUDIO VALUE");
    try expectEval(&it, "ztcl::audio cget $m -tracks", "sound1 {x x x x}");
    try expectEval(&it, "ztcl::audio configure $m -tracks [list $k {x . . .} $long {. x}]; ztcl::audio cget $m -tracks", "sound1 {x . . .} sound2 {. x}");
    try expectEval(&it, "ztcl::audio info $m", "type pattern accent 0.6 command {} countin 0 gap {} loop 0 meter 4/4 subdivision 1 swing 0 tempo 120 tracks {sound1 {x . . .} sound2 {. x}}");
}

test "audio pattern: the limits and the errors" {
    var it: Interp = undefined;
    try seqInterp(&it);
    defer it.deinit();
    try expectError(&it, "ztcl::audio pattern [list $k {x}] -tempo 500", "bad tempo \"500\": must be 20 to 400", "ZTCL AUDIO VALUE");
    try expectError(&it, "ztcl::audio pattern [list $k {x}] -tempo fast", "expected floating-point number but got \"fast\"", "NONE");
    try expectError(&it, "ztcl::audio pattern [list $k {x}] -meter 5/3", "bad meter \"5/3\": must be N/D with N from 1 to 32 and D 1, 2, 4, 8, 16, or 32", "ZTCL AUDIO VALUE");
    try expectError(&it, "ztcl::audio pattern [list $k {x}] -subdivision 7", "bad subdivision \"7\": must divide the 960 ticks of a beat", "ZTCL AUDIO VALUE");
    try expectError(&it, "ztcl::audio pattern [list $k {x}] -subdivision 17", "bad subdivision \"17\": must be 1 to 16", "ZTCL AUDIO VALUE");
    try expectError(&it, "ztcl::audio pattern [list $k {x}] -swing 0.6", "bad swing \"0.6\": must be 0 to 0.5", "ZTCL AUDIO VALUE");
    try expectError(&it, "ztcl::audio pattern [list $k {x}] -gap {1 2 3}", "bad gap \"1 2 3\": must be {} or {PLAY MUTE}", "ZTCL AUDIO VALUE");
    try expectError(&it, "ztcl::audio pattern [list $k {x}] -fast 1", "bad option \"-fast\": must be -accent, -at, -command, -countin, -gap, -in, -loop, -meter, -subdivision, -swing, or -tempo", "NONE");
    try expectError(&it, "ztcl::audio pattern [list $k {x y}]", "bad step \"y\": must be X, x, ., a gain from 0 to 1, or {X TICKS}", "NONE");
    try expectError(&it, "ztcl::audio pattern [list $k {x 2}]", "bad gain \"2\": must be 0 to 1", "ZTCL AUDIO VALUE");
    try expectError(&it, "ztcl::audio pattern [list $k {{x 960}}]", "bad offset \"960\": must be 0 to 959", "ZTCL AUDIO VALUE");
    try expectError(&it, "ztcl::audio pattern [list $k {x x x x x x}]", "bad track of 6 steps: a track longer than a bar has whole bars of 4 steps", "ZTCL AUDIO VALUE");
    try expectError(&it, "ztcl::audio pattern [list $k {}]", "a track has no steps", "ZTCL AUDIO VALUE");
    try expectError(&it, "ztcl::audio pattern [list $k]", "bad tracks: must be a list of SOUND STEPS pairs", "NONE");
    try expectError(&it, "ztcl::audio pattern [list [list $k -loud 1] x]", "bad option \"-loud\": must be -choke, -gain, or -pan", "NONE");
    try expectError(&it, "ztcl::audio pattern [list sound9 x]", "sound \"sound9\" doesn't exist", "TCL LOOKUP AUDIO sound9");
    try expectError(&it, "ztcl::audio tempo pattern9 100", "pattern \"pattern9\" doesn't exist", "TCL LOOKUP AUDIO pattern9");
    try expectError(&it, "ztcl::audio cget pattern9 -tempo", "pattern \"pattern9\" doesn't exist", "TCL LOOKUP AUDIO pattern9");
    try expectError(&it, "ztcl::audio position pattern9", "pattern \"pattern9\" doesn't exist", "TCL LOOKUP AUDIO pattern9");
    try expectError(&it, "ztcl::audio pattern", "wrong # args: should be \"ztcl::audio pattern tracks ?option value ...?\"", "TCL WRONGARGS");
    // The limits: tracks, steps, patterns, and tempo changes that wait.
    try expectError(&it, "ztcl::audio pattern [concat {*}[lrepeat 65 [list $k x]]]", "too many tracks: at most 64", "ZTCL AUDIO LIMIT");
    try expectError(&it, "ztcl::audio pattern [list $k [lrepeat 260 x]]", "too many steps in a track: at most 256", "ZTCL AUDIO LIMIT");
    try expectEval(&it, "set m [ztcl::audio pattern [list $k x]]; for {set i 3} {$i < 11} {incr i} { ztcl::audio tempo $m 100 -bar $i }", "");
    try expectError(&it, "ztcl::audio tempo $m 100 -bar 20", "too many tempo changes wait: at most 8", "ZTCL AUDIO LIMIT");
    try expectError(&it, "ztcl::audio tempo $m 100 -bar 0", "bad bar \"0\": must be 1 or more", "ZTCL AUDIO VALUE");
    try expectError(&it, "ztcl::audio tempo $m 100 -in 5", "bad option \"-in\": must be -at or -bar", "NONE");
    try expectError(&it, "ztcl::audio configure $m -countin 2", "option \"-countin\" is read-only", "NONE");
    try expectError(&it, "ztcl::audio configure $m -swing 0.2 -fast 1", "bad option \"-fast\": must be -accent, -command, -countin, -gap, -loop, -meter, -subdivision, -swing, -tempo, or -tracks", "NONE");
    try expectEval(&it, "ztcl::audio cget $m -swing", "0");
    try expectEval(&it, "for {set i 0} {$i < 15} {incr i} { ztcl::audio pattern [list $k x] }", "");
    try expectError(&it, "ztcl::audio pattern [list $k x]", "too many patterns: at most 16", "ZTCL AUDIO LIMIT");
    // stop ends a pattern at once, and frees its slot.
    try expectEval(&it, "ztcl::audio stop $m; ztcl::audio pattern [list $k x]", "pattern19");
}

test "audio load: a file that is no WAV goes to the decoder of the host" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    var f: FakeOutput = .{};
    var host = f.table();
    host.audio_decode = FakeOutput.decode;
    it.hosts.device = host;
    // The device offline decodes only WAV.
    _ = try it.eval("ztcl::audio configure -device offline");
    try expectError(&it, "ztcl::audio load -data FAKE", "not a WAV file of PCM or float, with 1 or 2 channels", "ZTCL AUDIO FORMAT");
    _ = try it.eval("ztcl::audio configure -device default");
    try expectEval(&it, "set s [ztcl::audio load -data FAKE]; ztcl::audio play $s; llength [ztcl::audio info]", "2");
    try std.testing.expectEqual(@as(f32, 0.5), f.pull(50));
    try expectError(&it, "ztcl::audio load -data MP3?", "not a WAV file or an audio file that this host decodes", "ZTCL AUDIO FORMAT");
    // A WAV file still decodes in ztcl.
    const wav = try sound.wavBytes(std.testing.allocator, 48000, 1, &.{ 8192, 8192 });
    defer std.testing.allocator.free(wav);
    try it.setVar("wav", try @import("../more.zig").bytesValue(&it, try it.alloc().dupe(u8, wav)));
    try expectEval(&it, "ztcl::audio load -data $wav", "sound3");
    _ = try it.eval("ztcl::audio configure -device none");
}

test "audio pattern: the bytes of a render are the same on each run" {
    var it: Interp = undefined;
    try seqInterp(&it);
    defer it.deinit();
    const script =
        \\ztcl::audio configure -device none
        \\ztcl::audio configure -device offline
        \\set tone [ztcl::audio load -wave sine -freq 220 -length 120 -decay 100 -sustain 0]
        \\set hat [ztcl::audio load -wave noise -length 40 -decay 35 -sustain 0]
        \\set m [ztcl::audio pattern [list $tone {X . x . . . {x 120} . X . x . . . 0.3 .} [list $hat -pan 0.4 -gain 0.7 -choke 2] {x x x 0.5}] -tempo 112 -subdivision 4 -swing 0.333 -gap {2 1} -countin 1]
        \\ztcl::audio tempo $m 126 -bar 3
        \\ztcl::audio render 6000 -format f32
    ;
    const a = try @import("../more.zig").bytesOf(&it, try it.eval(script));
    const first = try std.testing.allocator.dupe(u8, a);
    defer std.testing.allocator.free(first);
    const b = try @import("../more.zig").bytesOf(&it, try it.eval(script));
    try std.testing.expectEqualSlices(u8, first, b);
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(b, &digest, .{});
    try std.testing.expectEqualStrings("8f5a05ea2c80950f50dc2276c7081daf43a1539ce3fc8acb16f88286d8081120", &std.fmt.bytesToHex(digest, .lower));
}

/// A host with a sound output for the tests: `audio_open` keeps the
/// stream, and the test calls its `render` as the audio thread does.
const FakeOutput = struct {
    stream: ?*const device.AudioStream = null,
    opens: u32 = 0,
    closes: u32 = 0,
    rate: u32 = 0,
    latency: u32 = 0,
    /// False: the system has no sound output.
    has_output: bool = true,
    paused: bool = false,
    /// False: the system does not let the output start again.
    may_resume: bool = true,
    /// The buffers that the output lost (`Host.audio_late`).
    late: u32 = 0,
    title: [32]u8 = undefined,
    title_len: usize = 0,
    duration: f64 = 0,
    /// The categories that the host got, in order.
    categories: [8]device.AudioCategory = undefined,
    ncategories: usize = 0,

    fn open(ctx: ?*anyopaque, stream: *const device.AudioStream, rate: u32, latency_ms: u32) ?device.AudioInfo {
        const f: *FakeOutput = @ptrCast(@alignCast(ctx.?));
        if (!f.has_output) return null;
        f.opens += 1;
        f.stream = stream;
        f.rate = rate;
        f.latency = latency_ms;
        return .{ .rate = rate, .buffer = 480, .latency_ms = 12 };
    }

    fn close(ctx: ?*anyopaque) void {
        const f: *FakeOutput = @ptrCast(@alignCast(ctx.?));
        f.closes += 1;
        f.stream = null;
    }

    fn pause(ctx: ?*anyopaque) void {
        const f: *FakeOutput = @ptrCast(@alignCast(ctx.?));
        f.paused = true;
    }

    fn @"resume"(ctx: ?*anyopaque) bool {
        const f: *FakeOutput = @ptrCast(@alignCast(ctx.?));
        if (!f.may_resume) return false;
        f.paused = false;
        return true;
    }

    fn nowplaying(ctx: ?*anyopaque, np: *const device.NowPlaying) bool {
        const f: *FakeOutput = @ptrCast(@alignCast(ctx.?));
        f.title_len = @min(np.title.len, f.title.len);
        @memcpy(f.title[0..f.title_len], np.title[0..f.title_len]);
        f.duration = np.duration;
        return true;
    }

    fn category(ctx: ?*anyopaque, c: device.AudioCategory) void {
        const f: *FakeOutput = @ptrCast(@alignCast(ctx.?));
        f.categories[f.ncategories] = c;
        f.ncategories += 1;
    }

    fn table(f: *FakeOutput) device.Host {
        return .{ .ctx = f, .audio_open = FakeOutput.open, .audio_close = FakeOutput.close, .audio_pause = FakeOutput.pause, .audio_resume = FakeOutput.@"resume", .audio_nowplaying = FakeOutput.nowplaying, .audio_category = FakeOutput.category, .audio_late = FakeOutput.lateOf };
    }

    fn lateOf(ctx: ?*anyopaque) u32 {
        const f: *FakeOutput = @ptrCast(@alignCast(ctx.?));
        return f.late;
    }

    /// A decoder of the host that knows one format: the bytes `FAKE`,
    /// 100 frames of a gain of one half.
    fn decode(_: ?*anyopaque, a: std.mem.Allocator, bytes: []const u8, _: u32, max_frames: u64) device.DecodeError![]f32 {
        if (!std.mem.eql(u8, bytes, "FAKE")) return error.BadFormat;
        if (max_frames < 100) return error.TooLong;
        const pcm = try a.alloc(f32, 200);
        @memset(pcm, 0.5);
        return pcm;
    }

    /// An event of the audio session, posted as the host does.
    fn post(f: *FakeOutput, ev: device.AudioEvent) void {
        f.stream.?.event(ev);
    }

    /// One buffer of `frames` frames of the audio thread. Gives the
    /// largest sample.
    fn pull(f: *FakeOutput, frames: usize) f32 {
        const st = f.stream orelse return -1;
        if (f.paused) return -1;
        var buf: [2 * 4800]f32 = undefined;
        const out = buf[0 .. 2 * frames];
        st.render(st.engine, out, 0);
        var m: f32 = 0;
        for (out) |x| m = @max(m, @abs(x));
        return m;
    }
};

test "audio engine: the device default plays on the sound output of the host" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    var f: FakeOutput = .{};
    it.hosts.device = .{ .ctx = &f, .audio_open = FakeOutput.open, .audio_close = FakeOutput.close };
    try expectEval(&it, "ztcl::audio configure -device default -rate 44100 -latency 20; list [ztcl::audio cget -device] [ztcl::audio cget -latency]", "default 12");
    try std.testing.expectEqual(@as(u32, 1), f.opens);
    try std.testing.expectEqual(@as(u32, 44100), f.rate);
    try std.testing.expectEqual(@as(u32, 20), f.latency);
    // The engine renders on the audio thread of the host, and the end of
    // a voice comes to the event loop.
    _ = try it.eval("set s [ztcl::audio load -wave sine -length 50]; ztcl::audio play $s -command {lappend ::ends done}");
    try std.testing.expect(f.pull(4410) > 0.1);
    _ = f.pull(4410);
    try expectEval(&it, "update; set ::ends", "done {status done}");
    // render is for the device offline.
    try expectError(&it, "ztcl::audio render 10", "render needs the device offline", "ZTCL AUDIO DEVICE");
    // A new device closes the output first, and no buffer renders after.
    try expectEval(&it, "ztcl::audio configure -device offline; ztcl::audio cget -device", "offline");
    try std.testing.expectEqual(@as(u32, 1), f.closes);
    try std.testing.expect(f.stream == null);
    // The end of the interpreter closes an open output.
    _ = try it.eval("ztcl::audio configure -device default");
    try std.testing.expectEqual(@as(u32, 2), f.opens);
}

/// A host with named outputs: `audio_name` keeps the name of the next
/// open, and accepts only the names that start with `hw` or `hdmi`.
const NamedOutput = struct {
    out: FakeOutput = .{},
    name: [32]u8 = undefined,
    name_len: usize = 0,
    names: u32 = 0,

    fn setName(ctx: ?*anyopaque, name: ?[]const u8) bool {
        const n: *NamedOutput = @ptrCast(@alignCast(ctx.?));
        n.names += 1;
        const t = name orelse "";
        if (t.len > 0 and !std.mem.startsWith(u8, t, "hw") and !std.mem.startsWith(u8, t, "hdmi")) return false;
        @memcpy(n.name[0..t.len], t);
        n.name_len = t.len;
        return true;
    }
    fn open(ctx: ?*anyopaque, stream: *const device.AudioStream, rate: u32, latency_ms: u32) ?device.AudioInfo {
        const n: *NamedOutput = @ptrCast(@alignCast(ctx.?));
        return FakeOutput.open(&n.out, stream, rate, latency_ms);
    }
    fn close(ctx: ?*anyopaque) void {
        const n: *NamedOutput = @ptrCast(@alignCast(ctx.?));
        FakeOutput.close(&n.out);
    }
};

test "audio engine: -device NAME opens a named output of the host" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    var n: NamedOutput = .{};
    it.hosts.device = .{ .ctx = &n, .audio_open = NamedOutput.open, .audio_close = NamedOutput.close, .audio_name = NamedOutput.setName };
    try expectEval(&it, "ztcl::audio configure -device hdmi:CARD=vc4hdmi0; ztcl::audio cget -device", "hdmi:CARD=vc4hdmi0");
    try std.testing.expectEqualStrings("hdmi:CARD=vc4hdmi0", n.name[0..n.name_len]);
    try std.testing.expectEqual(@as(u32, 1), n.out.opens);
    // The same name again keeps the output open.
    _ = try it.eval("ztcl::audio configure -device hdmi:CARD=vc4hdmi0");
    try std.testing.expectEqual(@as(u32, 1), n.out.opens);
    // The device default opens the default output, with no name.
    try expectEval(&it, "ztcl::audio configure -device default; ztcl::audio cget -device", "default");
    try std.testing.expectEqual(@as(usize, 0), n.name_len);
    try std.testing.expectEqual(@as(u32, 2), n.out.opens);
    try std.testing.expectEqual(@as(u32, 1), n.out.closes);
    // A name that the host has no output for.
    try expectError(&it, "ztcl::audio configure -device loud", "the system has no sound output", "ZTCL AUDIO UNAVAILABLE");
    try expectEval(&it, "ztcl::audio cget -device", "none");
    try expectError(&it, "ztcl::audio configure -device {}", "bad device \"\": must be default, none, or offline", "NONE");
    try expectEval(&it, "ztcl::audio configure -device hw:1; ztcl::audio cget -device", "hw:1");
    _ = try it.eval("ztcl::audio configure -device offline");
    try expectEval(&it, "ztcl::audio cget -device", "offline");
}

test "audio engine: the device default plays on the WASAPI output of Windows" {
    const wasapi = @import("wasapi.zig");
    if (comptime !wasapi.supported) return error.SkipZigTest;
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    var o: wasapi.HostOutput = .{ .gpa = std.testing.allocator };
    var h: device.Host = .{};
    o.fill(&h);
    it.hosts.device = h;
    // A machine with no output, such as a server of CI, skips the test.
    const r = it.eval("ztcl::audio configure -device default -rate 48000 -latency 20") catch return error.SkipZigTest;
    _ = r;
    try std.testing.expect(o.dev != null);
    _ = try it.eval("set s [ztcl::audio load -wave sine -length 100]; ztcl::audio play $s -gain 0 -command {lappend ::ends done}");
    // The device renders on its own thread; the end of the voice comes
    // to the event loop. At most 3 seconds.
    var waited: u32 = 0;
    while (waited < 3000) : (waited += 20) {
        _ = try it.eval("update");
        if (std.mem.eql(u8, try it.str(try it.eval("info exists ::ends")), "1")) break;
        wasapi.Sleep(20);
    }
    try expectEval(&it, "set ::ends", "done {status done}");
    // A route event pauses the output, and the device default plays it again.
    it.hosts.device.?.audio_pause.?(it.hosts.device.?.ctx);
    try std.testing.expect(o.dev.?.paused.load(.acquire));
    try std.testing.expect(it.hosts.device.?.audio_resume.?(it.hosts.device.?.ctx));
    _ = try it.eval("ztcl::audio configure -device offline");
    try std.testing.expect(o.dev == null);
    // An output of no endpoint.
    try expectError(&it, "ztcl::audio configure -device {No output has this name}", "the system has no sound output", "ZTCL AUDIO UNAVAILABLE");
    try expectEval(&it, "ztcl::audio cget -device", "none");
}

test "audio engine: a host with no output, and no sound device without the capability" {
    var it: Interp = undefined;
    try testInterp(&it);
    var f: FakeOutput = .{ .has_output = false };
    it.hosts.device = .{ .ctx = &f, .audio_open = FakeOutput.open, .audio_close = FakeOutput.close };
    try expectError(&it, "ztcl::audio configure -device default", "the system has no sound output", "ZTCL AUDIO UNAVAILABLE");
    try expectEval(&it, "ztcl::audio cget -device", "none");
    it.deinit();
    // With no capability audio, a host with an output gives a script no
    // way to it: the command does not exist.
    var j: Interp = undefined;
    try j.init(std.testing.allocator);
    defer j.deinit();
    var g: FakeOutput = .{};
    j.hosts.device = .{ .ctx = &g, .audio_open = FakeOutput.open, .audio_close = FakeOutput.close };
    try std.testing.expect(j.findCommand("ztcl::audio") == null);
    try std.testing.expectEqual(@as(u32, 0), g.opens);
}

test "audio engine: the lost buffers of the output give {xrun COUNT} to -command (ztcl#1140)" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    var f: FakeOutput = .{};
    it.hosts.device = f.table();
    try expectEval(&it, "ztcl::audio configure -device default -command {lappend ::ev}; update; info exists ::ev", "0");
    // Each event gives the buffers that the output lost since the last one.
    f.late = 3;
    try expectEval(&it, "update; set ::ev", "{xrun 3}");
    try expectEval(&it, "update; set ::ev", "{xrun 3}");
    f.late = 5;
    try expectEval(&it, "update; set ::ev", "{xrun 3} {xrun 2}");
}

test "audio engine: an interruption pauses the output, and -interruption resume starts it again" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    var f: FakeOutput = .{};
    it.hosts.device = f.table();
    try expectEval(&it, "ztcl::audio configure -device default -command {lappend ::ev}; ztcl::audio cget -interruption", "pause");
    // With the policy pause the output stays paused after the end.
    f.post(.{ .interruption_began = .none });
    try expectEval(&it, "update; set ::ev", "{interruption began}");
    try std.testing.expect(f.paused);
    f.post(.{ .interruption_ended = .{ .may_resume = true } });
    try expectEval(&it, "update; lindex $::ev end", "interruption ended resume 1");
    try std.testing.expect(f.paused);
    // configure -device default starts it again.
    _ = try it.eval("ztcl::audio configure -device default");
    try std.testing.expect(!f.paused);
    try std.testing.expectEqual(@as(u32, 1), f.opens);
    // With the policy resume the end starts it, when the system allows it.
    _ = try it.eval("set ::ev {}; ztcl::audio configure -interruption resume");
    f.post(.{ .interruption_began = .none });
    f.post(.{ .interruption_ended = .{ .may_resume = false } });
    try expectEval(&it, "update; set ::ev", "{interruption began} {interruption ended resume 0}");
    // The reason of iOS 17 and later is a key of the dict (#2180), and a
    // lost route pauses the output as a call does.
    _ = try it.eval("set ::ev {}");
    f.post(.{ .interruption_began = .route });
    f.post(.{ .interruption_began = .suspended });
    f.post(.{ .interruption_began = .mic });
    try expectEval(&it, "update; set ::ev", "{interruption began reason route} {interruption began reason suspended} {interruption began reason mic}");
    try expectEval(&it, "dict get [lindex $::ev 0] reason", "route");
    try std.testing.expect(f.paused);
    try std.testing.expect(f.paused);
    f.post(.{ .interruption_began = .none });
    f.post(.{ .interruption_ended = .{ .may_resume = true } });
    _ = try it.eval("update");
    try std.testing.expect(!f.paused);
    // The system can refuse a start of the script.
    f.post(.{ .interruption_began = .none });
    _ = try it.eval("update");
    f.may_resume = false;
    try expectError(&it, "ztcl::audio configure -device default", "the system does not let the sound play now", "ZTCL AUDIO INTERRUPTED");
    f.may_resume = true;
    _ = try it.eval("ztcl::audio configure -device default");
    try std.testing.expect(!f.paused);
}

test "audio engine: headphones out pause the output, and the events of a route and a remote" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    var f: FakeOutput = .{};
    it.hosts.device = f.table();
    _ = try it.eval("ztcl::audio configure -device default -interruption resume -command {lappend ::ev}");
    // Before an event route, the lead is the latency of the open.
    try expectEval(&it, "ztcl::audio cget -lead", "12");
    f.post(.{ .route = .{ .output = .headphones, .reason = .new, .lead_ms = 9 } });
    _ = try it.eval("update");
    try std.testing.expect(!f.paused);
    f.post(.{ .route = .{ .output = .speaker, .reason = .old, .lead_ms = 12 } });
    f.post(.{ .remote = .toggle });
    try expectEval(&it, "update; set ::ev", "{route headphones reason new lead 9} {route speaker reason old lead 12} {remote toggle}");
    // The lead follows the last event route.
    try expectEval(&it, "ztcl::audio cget -lead", "12");
    try std.testing.expect(f.paused);
    // The voices wait while no thread renders.
    try std.testing.expect(f.pull(480) < 0);
    // An event after the device changed runs the script and touches no
    // output.
    _ = try it.eval("set ::ev {}; ztcl::audio configure -device offline");
    try std.testing.expect(f.stream == null);
}

test "audio engine: -category goes to the host before the output starts, and at each change (#2096)" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    var f: FakeOutput = .{};
    it.hosts.device = f.table();
    // The default is playback, and a device that is not live sets nothing.
    try expectEval(&it, "ztcl::audio cget -category", "playback");
    try expectEval(&it, "ztcl::audio configure -category ambient; ztcl::audio cget -category", "ambient");
    try std.testing.expectEqual(@as(usize, 0), f.ncategories);
    try expectEval(&it, "ztcl::audio configure -device default", "");
    try std.testing.expectEqual(@as(usize, 1), f.ncategories);
    try std.testing.expectEqual(device.AudioCategory.ambient, f.categories[0]);
    try expectEval(&it, "ztcl::audio configure -category playback; ztcl::audio configure -category playback", "");
    try std.testing.expectEqual(@as(usize, 2), f.ncategories);
    try std.testing.expectEqual(device.AudioCategory.playback, f.categories[1]);
    try expectError(&it, "ztcl::audio configure -category loud", "bad category \"loud\": must be ambient, playandrecord, or playback", "NONE");
    try expectEval(&it, "catch {ztcl::audio configure -category ambient -interruption later}; ztcl::audio cget -category", "playback");
    try std.testing.expectEqual(@as(usize, 2), f.ncategories);
}

test "audio engine: -nowplaying gives the lock screen a title and a duration" {
    var it: Interp = undefined;
    try testInterp(&it);
    defer it.deinit();
    var f: FakeOutput = .{};
    it.hosts.device = f.table();
    try expectEval(&it, "ztcl::audio configure -nowplaying {title Rain artist Me duration 61.5}; ztcl::audio cget -nowplaying", "title Rain artist Me duration 61.5");
    try std.testing.expectEqualStrings("Rain", f.title[0..f.title_len]);
    try std.testing.expectEqual(@as(f64, 61.5), f.duration);
    try expectError(&it, "ztcl::audio configure -nowplaying {title}", "missing value to go with key", "NONE");
    try expectError(&it, "ztcl::audio configure -nowplaying {cover x}", "bad key \"cover\": must be album, artist, duration, or title", "NONE");
    try expectError(&it, "ztcl::audio configure -interruption later", "bad interruption \"later\": must be pause or resume", "NONE");
    // An error changes no option.
    try expectEval(&it, "catch {ztcl::audio configure -interruption resume -nowplaying {cover x}}; list [ztcl::audio cget -interruption] [ztcl::audio cget -nowplaying]", "pause {title Rain artist Me duration 61.5}");
    // A host with no lock screen keeps the option.
    it.hosts.device = .{ .ctx = &f, .audio_open = FakeOutput.open, .audio_close = FakeOutput.close };
    try expectEval(&it, "ztcl::audio configure -nowplaying {}; ztcl::audio cget -nowplaying", "");
}
