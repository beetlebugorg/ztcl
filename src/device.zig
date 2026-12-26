//! The optional `ztcl::device` command (capability `device`): the
//! vibration, the haptics, the battery, and the network state of a phone
//! (docs/dev/device-apis.md, stage 1), and the table, the sink, and the
//! handles that `ztcl::location` (`location.zig`) and `ztcl::motion`
//! (`motion.zig`) share.
//!
//!   ztcl::device vibrate MS | -pattern {ON OFF ON ...}
//!   ztcl::device haptic light|medium|heavy|success|warning|error
//!   ztcl::device battery
//!   ztcl::device network
//!   ztcl::device watch battery|network -command SCRIPT
//!   ztcl::device services browse|resolve ...   (services.zig, #2183)
//!   ztcl::device cancel HANDLE
//!
//! ztcl has no code of a platform here. The embedder gives
//! `Interp.hosts.device`, a table of functions; each one is null when the
//! host has no such service, and the command then gives the error
//! `ZTCL DEVICE UNAVAILABLE`. ztk fills the table on Android and iOS.
//!
//! A watch gives a handle. The host sends each change to the `Sink` of
//! the interpreter, from any thread: the sink keeps the readings in a
//! ring under a lock, and the event loop (`event.zig`) runs the script
//! of each one with its dict appended. While a watch is active, the wait
//! of the loop is at most `poll_us`, since a host thread has no way to
//! wake it. An embedder with a loop of its own sees an active watch in
//! `event.hasWatches`. `cancel` stops a watch; a handle that ended is no
//! error. The interpreter stops each watch when it ends.
//!
//! A handle of `ztcl::location` can end by itself: `get` at its reading,
//! `request` at its answer, and each one at an error or at its deadline.
//! `serve` checks the deadlines on the clock of the event loop, runs the
//! script with `{error timeout}`, and stops the handle at the host.
//!
//! A handle of `ztcl::location` can end by itself: `get` at its reading,
//! `request` at its answer, and each one at an error or at its deadline.
//! `serve` checks the deadlines on the clock of the event loop, runs the
//! script with `{error timeout}`, and stops the handle at the host.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const interp = @import("interp/interp.zig");
const value = @import("value.zig");
const thread = @import("thread.zig");
const services = @import("services.zig");
const Interp = interp.Interp;
const Value = value.Value;
const Error = interp.Error;

pub const BatteryState = enum { charging, full, unplugged, unknown };

/// The battery: the level in percent, or -1 when the host has no level.
pub const Battery = struct { level: i32 = -1, state: BatteryState = .unknown };

pub const NetKind = enum { wifi, cellular, ethernet, none };

/// The network state. `metered` is a network that costs (iOS
/// `isExpensive`), and `constrained` the Low Data Mode of iOS or the
/// Data Saver of Android.
pub const Network = struct { connected: bool = false, kind: NetKind = .none, metered: bool = false, constrained: bool = false };

pub const Haptic = enum { light, medium, heavy, success, warning, @"error" };

/// The things that a watch follows.
pub const Watched = enum { battery, network };

/// The permission of the OS for the location.
pub const Permission = enum { granted, denied, undetermined };

pub const LocationStatus = struct { permission: Permission, enabled: bool };

/// A position: degrees, meters, m/s, and milliseconds of the epoch. The
/// optional values are null when the device has none.
pub const Location = struct {
    latitude: f64,
    longitude: f64,
    accuracy: f64,
    altitude: ?f64 = null,
    vaccuracy: ?f64 = null,
    speed: ?f64 = null,
    course: ?f64 = null,
    time: i64,
};

/// An error that ends a handle of `ztcl::location`.
pub const Failure = enum { denied, unavailable, timeout };

pub const Accuracy = enum { best, balanced, low };

/// What `locate` starts: the dialog of the permission, one reading, or
/// a reading at each move.
pub const Locate = struct {
    kind: enum { request, get, watch },
    accuracy: Accuracy = .best,
    /// The least move in meters between two readings of a watch.
    distance: ?f64 = null,
    /// The least time in milliseconds between two readings of a watch.
    interval: ?u32 = null,
};

pub const MotionKind = enum { accelerometer, gyroscope, rotation, heading };

/// A vector in the axes of the device in portrait: m/s² with gravity
/// for the accelerometer (+9.81 on z with the phone flat and face up),
/// rad/s for the gyroscope.
pub const Vector = struct { x: f64, y: f64, z: f64 };
/// A quaternion of the rotation in the frame east, north, up.
pub const Quaternion = struct { x: f64, y: f64, z: f64, w: f64 };
/// Degrees from north. `true` is null while no location is known.
pub const Heading = struct { magnetic: f64, accuracy: f64, true: ?f64 = null };

/// One reading of a motion sensor, with `time` in milliseconds of the
/// uptime of the device.
pub const Motion = struct {
    time: i64,
    value: union(MotionKind) { accelerometer: Vector, gyroscope: Vector, rotation: Quaternion, heading: Heading },
};

/// One reading of a handle, from the host.
pub const Reading = union(enum) {
    battery: Battery,
    network: Network,
    location: Location,
    permission: Permission,
    failure: Failure,
    motion: Motion,
    /// The end of a sound of `ztcl::audio`.
    sound: SoundEnd,
    /// A beat of a pattern of `ztcl::audio`.
    beat: Beat,
    /// An event of the audio session of the host.
    audio: AudioEvent,
};

/// An event of the audio session of the host, for the `-command` of the
/// engine (docs/dev/audio-engine.md, section 6): a call or an alarm
/// starts and ends an interruption, the output changes, or the lock
/// screen sends a command.
pub const AudioEvent = union(enum) {
    /// The reason of iOS 17 and later, or `none` (a call, an alarm, or an
    /// older iOS).
    interruption_began: InterruptionReason,
    /// `may_resume` is true when the system says that the sound may play again.
    interruption_ended: struct { may_resume: bool },
    route: Route,
    remote: Remote,
    /// The buffers that the output lost since the last `xrun`.
    xrun: u32,
};

/// Why the system interrupted the audio (AVAudioSessionInterruptionReasonKey,
/// #2180): `route` is a lost output, such as headphones out, `suspended`
/// an app that went to the background, and `mic` the built-in microphone
/// muted. `none` is no reason, such as a call.
pub const InterruptionReason = enum { none, route, suspended, mic };

/// The output after a change of route, why it changed, and the latency
/// of the new output in milliseconds. `old` is the reason when an output
/// went away, such as headphones out.
pub const Route = struct { output: RouteOutput, reason: RouteReason, lead_ms: u32 };
pub const RouteOutput = enum { speaker, headphones, bluetooth, airplay, hdmi, usb, other };
pub const RouteReason = enum { new, old, category, override, other };

/// A command of the lock screen or of a remote, such as the buttons of
/// headphones.
pub const Remote = enum { play, pause, toggle, next, previous };

/// The category of the audio session of iOS for the output
/// (`ztcl::audio configure -category`): `playback` plays in Silent mode
/// and with the screen locked, `ambient` follows Silent mode and mixes
/// with the sound of other apps, and `playandrecord` keeps the input on.
/// The kind of sound of `ztcl::audio configure -category`. `alarm` plays
/// as `playback` on iOS, and on Android has the volume of alarms (#2668).
pub const AudioCategory = enum { playback, ambient, playandrecord, alarm };
/// The answer of `audio_audible`.
pub const Audible = enum { no, yes, unknown };

/// What the lock screen shows: `duration` in seconds, 0 for none.
pub const NowPlaying = struct { title: []const u8 = "", artist: []const u8 = "", album: []const u8 = "", duration: f64 = 0 };

/// The handle of the events of the audio session: the host posts each
/// one with `sink.post(engine_handle, .{ .audio = event })`. The handles
/// of the scripts start at 1.
pub const engine_handle: u32 = 0;

/// A beat of a pattern of the audio engine: `bar` is 0 or less in a
/// count-in, and `step` is the step in the bar, from 1.
pub const Beat = struct { bar: i32, beat: u16, step: u16, accent: bool, muted: bool, frame: u64 };

/// How a sound of `ztcl::audio` ended.
pub const SoundEnd = enum { done, stopped, @"error" };

/// The audio session of `ztcl::audio`: `ambient` mixes with other apps
/// and follows the silent switch, `playback` plays with the switch on,
/// and `solo` stops the audio of other apps (the audio focus of Android).
pub const Session = enum { ambient, playback, solo };

/// A sound to play. `bytes` is an audio file, such as WAV, MP3, or AAC,
/// which the host decodes; it is valid during the call. `plays` is the
/// count of times, or 0 to repeat until `stop`.
pub const Sound = struct { bytes: []const u8, volume: f32 = 1, plays: u32 = 1 };

/// The table of the embedder. Each function gives false, or null, when
/// the host cannot do it now. `watch` starts to send each change of
/// `what` to `sink` with `handle`, from any thread, and `stop` ends it:
/// after `stop` returns, the host posts no more for that handle, since
/// the interpreter frees the sink when it ends.
/// The audio engine for the thread of a sound device
/// (docs/dev/audio-engine.md, section 9): `render` fills `out`,
/// interleaved stereo f32, and gets the host time in nanoseconds of the
/// first frame. It runs on the audio thread of the host, so it allocates
/// no memory and waits on no lock.
///
/// The host posts the events of the audio session to `sink`, from any
/// thread, until `audio_close` returns: see `AudioStream.event`.
pub const AudioStream = struct {
    engine: *anyopaque,
    render: *const fn (engine: *anyopaque, out: []f32, host_ns: u64) void,
    sink: *Sink,

    /// Posts an event of the audio session for the event loop.
    pub fn event(st: *const AudioStream, ev: AudioEvent) void {
        st.sink.post(engine_handle, .{ .audio = ev });
    }
};

/// The rate in Hz, the buffer of the device in frames, and the latency in
/// milliseconds of a sound device that `audio_open` started.
pub const AudioInfo = struct { rate: u32, buffer: u32, latency_ms: u32 };

/// The errors of `Host.audio_decode`: `BadFormat` for bytes that the
/// host cannot decode, and `TooLong` for a sound of more than
/// `max_frames` frames.
pub const DecodeError = error{ BadFormat, TooLong, OutOfMemory };

pub const Host = struct {
    ctx: ?*anyopaque = null,
    battery: ?*const fn (ctx: ?*anyopaque) ?Battery = null,
    network: ?*const fn (ctx: ?*anyopaque) ?Network = null,
    /// The times in milliseconds: on, off, on, and so on.
    vibrate: ?*const fn (ctx: ?*anyopaque, pattern: []const u32) bool = null,
    haptic: ?*const fn (ctx: ?*anyopaque, kind: Haptic) bool = null,
    watch: ?*const fn (ctx: ?*anyopaque, sink: *Sink, handle: u32, what: Watched) bool = null,
    /// Ends a watch or a handle of `locate`.
    stop: ?*const fn (ctx: ?*anyopaque, handle: u32) void = null,
    /// Starts a DNS-SD browse of the service type `kind` in `domain`: the
    /// host posts each service that comes and goes to `q` for `handle`,
    /// until `services_stop` (`services.zig`).
    services_browse: ?*const fn (ctx: ?*anyopaque, q: *services.Queue, handle: u32, kind: []const u8, domain: []const u8) bool = null,
    /// Starts a resolve of the service `name`: the host posts one
    /// `resolved` or `failed` to `q` for `handle`.
    services_resolve: ?*const fn (ctx: ?*anyopaque, q: *services.Queue, handle: u32, name: []const u8, kind: []const u8, domain: []const u8) bool = null,
    /// Ends a browse or a resolve. A handle that the host does not know
    /// is no error.
    services_stop: ?*const fn (ctx: ?*anyopaque, handle: u32) void = null,
    /// The permission and whether the location service of the device is on.
    location_status: ?*const fn (ctx: ?*anyopaque) ?LocationStatus = null,
    /// Starts `what`: the host posts a `location`, a `permission`, or a
    /// `failure` for `handle`. The host asks for the permission when it
    /// is undetermined; a denial is the failure `denied`.
    locate: ?*const fn (ctx: ?*anyopaque, sink: *Sink, handle: u32, what: Locate) bool = null,
    /// True when the device has the sensor `kind`.
    motion_has: ?*const fn (ctx: ?*anyopaque, kind: MotionKind) bool = null,
    /// Starts to post a `motion` reading of `kind` for `handle` about
    /// each `interval` milliseconds.
    motion: ?*const fn (ctx: ?*anyopaque, sink: *Sink, handle: u32, kind: MotionKind, interval: u32) bool = null,
    /// Sets the audio session of the app.
    session: ?*const fn (ctx: ?*anyopaque, kind: Session) bool = null,
    /// Starts a sound, and posts its end for `handle` as a `sound`
    /// reading. `stop` ends a sound too.
    play: ?*const fn (ctx: ?*anyopaque, sink: *Sink, handle: u32, sound: *const Sound) bool = null,
    /// The volume of a sound that plays, 0 to 1.
    volume: ?*const fn (ctx: ?*anyopaque, handle: u32, level: f32) bool = null,
    /// Opens the default sound output at `rate` with a buffer of about
    /// `latency_ms`, and calls `stream.render` from its audio thread for
    /// each buffer until `audio_close`. Null when the system has no
    /// output. The host keeps `stream` until `audio_close`.
    audio_open: ?*const fn (ctx: ?*anyopaque, stream: *const AudioStream, rate: u32, latency_ms: u32) ?AudioInfo = null,
    /// Sets the output of the next `audio_open` by its name on the host,
    /// such as the PCM `hdmi:CARD=vc4hdmi0` of ALSA, or null for the
    /// default output. False when the host has no output of that name
    /// form. A host with no `audio_name` has only the default output.
    audio_name: ?*const fn (ctx: ?*anyopaque, name: ?[]const u8) bool = null,
    /// Stops the output of `audio_open`. After it returns, `render` runs
    /// no more, so the engine can go.
    audio_close: ?*const fn (ctx: ?*anyopaque) void = null,
    /// The buffers that the output of `audio_open` lost since it opened:
    /// an underrun, or an overload of the device. The engine posts the
    /// new ones as `{xrun COUNT}` (ztcl#1140).
    audio_late: ?*const fn (ctx: ?*anyopaque) u32 = null,
    /// Stops the output of `audio_open` for a while and keeps the stream:
    /// `render` runs no more until `audio_resume`.
    audio_pause: ?*const fn (ctx: ?*anyopaque) void = null,
    /// Starts the output of `audio_pause` again. False when the system
    /// does not let it play now.
    audio_resume: ?*const fn (ctx: ?*anyopaque) bool = null,
    /// Shows `info` on the lock screen, or nothing for an empty title.
    audio_nowplaying: ?*const fn (ctx: ?*anyopaque, info: *const NowPlaying) bool = null,
    /// Sets the category of the audio session for the output: before
    /// each `audio_open`, and at each change while the output plays. A
    /// host with no session, such as macOS, has none.
    audio_category: ?*const fn (ctx: ?*anyopaque, category: AudioCategory) void = null,
    /// Says whether the system lets the sound of the output of `category`
    /// be heard now: `no` when its volume is at zero or the system holds
    /// the sound back, such as with Do Not Disturb. A host that cannot
    /// tell has no hook, or gives `unknown` (`ztcl::audio cget -audible`).
    audio_audible: ?*const fn (ctx: ?*anyopaque, category: AudioCategory) Audible = null,
    /// Decodes an audio file of a format of the host, such as MP3, AAC,
    /// or CAF, to interleaved stereo f32 at `rate`, in memory of `gpa`.
    /// `ztcl::audio load` asks it for a file that is no WAV.
    audio_decode: ?*const fn (ctx: ?*anyopaque, gpa: std.mem.Allocator, bytes: []const u8, rate: u32, max_frames: u64) DecodeError![]f32 = null,
    /// Opens the sound input `name` (null for the default input) at about
    /// `rate` Hz, and starts a thread of the host that pushes mono
    /// samples into `ring`. Gives the rate of the samples, or 0 when the
    /// input cannot open: no input, or no permission of the user. The
    /// capability `mic` guards each call (`audio/mic.zig`).
    mic_open: ?*const fn (ctx: ?*anyopaque, ring: *MicRing, rate: u32, name: ?[]const u8) u32 = null,
    /// Stops the input of `mic_open`. After it returns, no thread pushes
    /// into the ring.
    mic_close: ?*const fn (ctx: ?*anyopaque) void = null,
    /// Appends the names of the sound inputs to `out`, one on each line.
    /// False when the host cannot list them.
    mic_inputs: ?*const fn (ctx: ?*anyopaque, gpa: std.mem.Allocator, out: *std.ArrayList(u8)) bool = null,
    /// Why the host has no sound input, for the error of `ztcl::audio
    /// listen` and `inputs`, such as a static program that cannot load
    /// the library of the input (ztcl#2563). Null for the plain error.
    mic_missing: ?[]const u8 = null,
    /// Starts a screenshot of `ztcl::screen capture -command` (ztcl#2378):
    /// the host ends `job` once, from any thread, with `done` and the
    /// bytes of a PNG or with `failed`. False: the host did not take it.
    screenshot: ?*const fn (ctx: ?*anyopaque, job: *@import("screen/async.zig").Job, req: @import("screen/async.zig").Request) bool = null,
};

/// The samples of a sound input, from the thread of the host to the
/// interpreter: a ring with one writer and one reader, and no lock. The
/// writer drops the samples that do not fit and counts them.
pub const MicRing = struct {
    /// The length is a power of 2, so an index stays right when a count
    /// wraps (after 2^32 samples on wasm32, which has no 64-bit atomics).
    buf: []f32,
    /// The counts of samples written and read, modulo 2^bits of usize.
    written: std.atomic.Value(usize) = .init(0),
    read: std.atomic.Value(usize) = .init(0),
    dropped: std.atomic.Value(usize) = .init(0),

    /// Adds samples. Safe from one thread of the host; it allocates no
    /// memory and waits on no lock.
    pub fn push(r: *MicRing, x: []const f32) void {
        const w = r.written.load(.monotonic);
        const free = r.buf.len - (w -% r.read.load(.acquire));
        const n = @min(free, x.len);
        for (x[0..n], 0..) |v, i| r.buf[(w +% i) & (r.buf.len - 1)] = v;
        r.written.store(w +% n, .release);
        if (n < x.len) _ = r.dropped.fetchAdd(x.len - n, .monotonic);
    }

    /// The count of samples that wait.
    pub fn count(r: *MicRing) usize {
        return r.written.load(.acquire) -% r.read.load(.monotonic);
    }

    /// Moves `out.len` samples into `out`; false when fewer wait.
    pub fn pop(r: *MicRing, out: []f32) bool {
        if (r.count() < out.len) return false;
        const at = r.read.load(.monotonic);
        for (out, 0..) |*o, i| o.* = r.buf[(at +% i) & (r.buf.len - 1)];
        r.read.store(at +% out.len, .release);
        return true;
    }
};

/// The longest wait of the event loop while a watch is active.
pub const poll_us: i64 = 20_000;
/// The most times of a pattern, and the longest time of one.
pub const max_pattern = 64;
pub const max_ms = 10_000;

/// The readings that wait for the event loop. A host thread calls
/// `post`; the ring keeps the newest `ring_len` of them.
pub const Sink = struct {
    const ring_len = 256;
    lock: thread.Lock = .{},
    items: [ring_len]Item = undefined,
    head: usize = 0,
    len: usize = 0,

    pub const Item = struct { handle: u32, reading: Reading };

    /// Adds a reading of the watch `handle`. Safe from any thread.
    pub fn post(s: *Sink, handle: u32, reading: Reading) void {
        s.lock.lock();
        defer s.lock.unlock();
        if (s.len == ring_len) {
            s.head = (s.head + 1) % ring_len;
            s.len -= 1;
        }
        s.items[(s.head + s.len) % ring_len] = .{ .handle = handle, .reading = reading };
        s.len += 1;
    }

    fn take(s: *Sink, out: []Item) usize {
        s.lock.lock();
        defer s.lock.unlock();
        const n = @min(out.len, s.len);
        for (out[0..n]) |*o| {
            o.* = s.items[s.head];
            s.head = (s.head + 1) % ring_len;
        }
        s.len -= n;
        return n;
    }

    fn waiting(s: *Sink) bool {
        s.lock.lock();
        defer s.lock.unlock();
        return s.len > 0;
    }
};

/// When a handle ends by itself, after its script runs.
pub const Ends = enum { never, at_location, at_permission };

/// A live handle: its script, when it ends, and its deadline in
/// microseconds of the clock of the event loop.
pub const Entry = struct {
    script: []const u8,
    ends: Ends = .never,
    deadline: ?i64 = null,
    /// The volume of a sound of `ztcl::audio`.
    volume: f32 = 1,
};

/// A script with its reading, which `serve` runs for a handle that the
/// script ended: `{status stopped}` of `ztcl::audio stop`.
const Later = struct { script: []const u8, reading: Reading };

/// The state of an interpreter: the sink and the live handles.
pub const State = struct {
    sink: Sink = .{},
    next: u32 = 1,
    scripts: std.AutoHashMapUnmanaged(u32, Entry) = .empty,
    later: std.ArrayListUnmanaged(Later) = .empty,
    session: Session = .ambient,
    /// The audio engine of `ztcl::audio` (`audio/cmd.zig`), and the
    /// function that frees it when the interpreter ends.
    audio: ?*anyopaque = null,
    audio_close: ?*const fn (it: *Interp, audio: *anyopaque) void = null,
    /// While the engine plays on a sound device of the host: the event
    /// loop polls and calls `audio_poll`, which reads the events of the
    /// engine. Gives true when it queued a script.
    audio_live: bool = false,
    audio_poll: ?*const fn (it: *Interp, audio: *anyopaque) Error!bool = null,
    /// Applies an event of the audio session to the engine, and gives the
    /// script to run with it: the `-command` of the engine.
    audio_event: ?*const fn (it: *Interp, audio: *anyopaque, ev: AudioEvent) Error![]const u8 = null,
    /// The sources of a module with a thread of its own, such as a live
    /// transcript of `ztcl::speech`: the event loop polls while one is
    /// open, and calls `poll` of each one.
    pollers: std.ArrayListUnmanaged(Poller) = .empty,
    /// The answers of the DNS-SD browses and resolves of the host.
    services: services.Queue = .{},
};

/// A source of events with a thread of its own. `poll` runs the scripts
/// of its results and gives true when one ran. `close` stops it when the
/// interpreter ends.
pub const Poller = struct {
    ctx: *anyopaque,
    poll: *const fn (cur: *Interp, it: *Interp, ctx: *anyopaque) Error!bool,
    close: *const fn (it: *Interp, ctx: *anyopaque) void,
};

/// Adds a poller to the event loop of `it`.
pub fn addPoller(it: *Interp, p: Poller) Error!void {
    const s = try state(it);
    try s.pollers.append(it.alloc(), p);
}

/// Removes the poller with the context `ctx`, if it is there.
pub fn removePoller(it: *Interp, ctx: *anyopaque) void {
    const s = it.device orelse return;
    for (s.pollers.items, 0..) |p, i| if (p.ctx == ctx) {
        _ = s.pollers.orderedRemove(i);
        return;
    };
}

pub fn register(it: *Interp) std.mem.Allocator.Error!void {
    try it.register("ztcl::device", cmdDevice);
}

pub fn state(it: *Interp) Error!*State {
    if (it.device) |s| return s;
    const s = try it.alloc().create(State);
    s.* = .{};
    it.device = s;
    return s;
}

/// True while a watch is active, so the event loop polls.
pub fn active(it: *Interp) bool {
    const s = it.device orelse return false;
    return s.scripts.count() > 0 or s.audio_live or s.pollers.items.len > 0;
}

/// True when readings wait for the event loop.
pub fn pending(it: *Interp) bool {
    const s = it.device orelse return false;
    return s.later.items.len > 0 or s.sink.waiting() or s.services.waiting();
}

/// Runs the script of each reading that waits, for the event loop of
/// `cur`. Gives true when a script ran.
pub fn serve(cur: *Interp, it: *Interp) Error!bool {
    const s = it.device orelse return false;
    var buf: [32]Sink.Item = undefined;
    var ran = false;
    // The events of an engine on a sound device: they queue their
    // scripts, which run below.
    if (s.audio_live) if (s.audio_poll) |poll| if (s.audio) |a| {
        if (try poll(it, a)) ran = true;
    };
    // A script can close a poller, so each one is looked up again.
    var pi: usize = 0;
    while (pi < s.pollers.items.len) {
        const p = s.pollers.items[pi];
        if (try p.poll(cur, it, p.ctx)) ran = true;
        if (pi < s.pollers.items.len and s.pollers.items[pi].ctx == p.ctx) pi += 1;
    }
    while (true) {
        const n = s.sink.take(&buf);
        if (n == 0) break;
        for (buf[0..n]) |item| {
            if (item.handle == engine_handle) {
                if (item.reading != .audio) continue;
                const f = s.audio_event orelse continue;
                const a = s.audio orelse continue;
                try run(cur, it, try f(it, a, item.reading.audio), item.reading);
                ran = true;
                continue;
            }
            // A handle that the script ended gets no more readings.
            const e = s.scripts.get(item.handle) orelse continue;
            const ends = switch (item.reading) {
                .failure => true,
                .location => e.ends == .at_location,
                // Only `request` gives its answer to the script.
                .permission => if (e.ends == .at_permission) true else continue,
                .sound => true,
                else => false,
            };
            if (ends) finish(it, item.handle);
            try run(cur, it, e.script, item.reading);
            ran = true;
        }
    }
    // The answers of DNS-SD: a resolve and an error end the handle.
    while (s.services.take()) |ev| {
        defer s.services.done(ev);
        const e = s.scripts.get(ev.handle) orelse continue;
        if (ev.kind == .resolved or ev.kind == .failed) finish(it, ev.handle);
        try runValue(cur, it, e.script, try services.eventDict(it, ev));
        ran = true;
    }
    while (s.later.items.len > 0) {
        const l = s.later.orderedRemove(0);
        try run(cur, it, l.script, l.reading);
        ran = true;
    }
    // The handles past their deadline.
    const now = if (it.hosts.event) |h| h.now(h.ctx) else return ran;
    while (true) {
        var due: ?u32 = null;
        var iter = s.scripts.iterator();
        while (iter.next()) |kv| if (kv.value_ptr.deadline) |d| if (now >= d) {
            due = kv.key_ptr.*;
            break;
        };
        const h = due orelse break;
        const e = s.scripts.get(h).?;
        finish(it, h);
        try run(cur, it, e.script, .{ .failure = .timeout });
        ran = true;
    }
    return ran;
}

/// Runs `script` with the dict of `r` appended, as one more word.
fn run(cur: *Interp, it: *Interp, script: []const u8, r: Reading) Error!void {
    // A sound with no -command has no script.
    if (script.len == 0) return;
    return runValue(cur, it, script, try readingDict(it, r));
}

/// Runs `script` with the dict `d` appended, as one more word.
fn runValue(cur: *Interp, it: *Interp, script: []const u8, d: Value) Error!void {
    if (script.len == 0) return;
    var text: std.ArrayList(u8) = .empty;
    try text.appendSlice(it.alloc(), script);
    try text.append(it.alloc(), ' ');
    try value.appendElement(it.alloc(), &text, try it.str(d), false);
    try @import("event.zig").runEvent(cur, it, text.items);
}

/// Ends the handle `h`: no more scripts, and the host stops it.
fn finish(it: *Interp, h: u32) void {
    const s = it.device orelse return;
    if (!s.scripts.remove(h)) return;
    if (it.hosts.device) |host| {
        if (host.stop) |stop| stop(host.ctx, h);
        if (host.services_stop) |stop| stop(host.ctx, h);
    }
}

/// Ends the handle `h` now, and runs its script with `r` from the event
/// loop: `ztcl::audio stop` gives `{status stopped}` this way. A later
/// reading of the host for `h` runs no script.
pub fn finishWith(it: *Interp, h: u32, r: Reading) Error!void {
    const s = it.device orelse return;
    const e = s.scripts.get(h) orelse return;
    finish(it, h);
    if (e.script.len > 0) try s.later.append(it.alloc(), .{ .script = e.script, .reading = r });
}

/// Queues `script` with `r` for the event loop, with no handle: the
/// beats of a pattern of `ztcl::audio`.
pub fn queue(it: *Interp, script: []const u8, r: Reading) Error!void {
    const s = try state(it);
    try s.later.append(it.alloc(), .{ .script = try it.alloc().dupe(u8, script), .reading = r });
}

/// Makes a handle that runs `script`, for `start` to give to the host.
/// `start` gives false when the host cannot; then no handle exists.
pub fn open(it: *Interp, script: Value, entry: Entry, ctx: anytype, comptime start: fn (@TypeOf(ctx), *Sink, u32) bool) Error!?u32 {
    const s = try state(it);
    const h = s.next;
    s.next += 1;
    var e = entry;
    e.script = try it.alloc().dupe(u8, try it.str(script));
    try s.scripts.put(it.alloc(), h, e);
    if (!start(ctx, &s.sink, h)) {
        _ = s.scripts.remove(h);
        return null;
    }
    return h;
}

/// `cancel HANDLE` of a command whose handles start with `prefix`.
pub fn cancel(it: *Interp, text: []const u8, prefix: []const u8, code: []const u8) Error!Value {
    if (!std.mem.startsWith(u8, text, prefix)) return it.failCode(code, "bad handle \"{s}\"", .{text});
    const h = std.fmt.parseInt(u32, text[prefix.len..], 10) catch return it.failCode(code, "bad handle \"{s}\"", .{text});
    finish(it, h);
    return .{ .str = "" };
}

/// Stops each watch of `it`, when the interpreter ends.
pub fn closeAll(it: *Interp) void {
    const s = it.device orelse return;
    if (it.hosts.device) |h| {
        if (h.stop) |stop| {
            var keys = s.scripts.keyIterator();
            while (keys.next()) |k| stop(h.ctx, k.*);
        }
        if (h.services_stop) |stop| {
            var keys = s.scripts.keyIterator();
            while (keys.next()) |k| stop(h.ctx, k.*);
        }
    }
    s.services.deinit();
    if (s.audio) |a| if (s.audio_close) |f| f(it, a);
    while (s.pollers.pop()) |p| p.close(it, p.ctx);
    it.device = null;
}

fn unavailable(it: *Interp, what: []const u8) Error {
    return it.failCode("ZTCL DEVICE UNAVAILABLE", "{s} is not available on this platform", .{what});
}

fn batteryDict(it: *Interp, b: Battery) Error!Value {
    return value.newList(it.alloc(), &.{ .{ .str = "level" }, .{ .int = b.level }, .{ .str = "state" }, .{ .str = @tagName(b.state) } });
}

fn networkDict(it: *Interp, n: Network) Error!Value {
    return value.newList(it.alloc(), &.{
        .{ .str = "connected" },   .{ .int = @intFromBool(n.connected) },
        .{ .str = "type" },        .{ .str = @tagName(n.kind) },
        .{ .str = "metered" },     .{ .int = @intFromBool(n.metered) },
        .{ .str = "constrained" }, .{ .int = @intFromBool(n.constrained) },
    });
}

fn locationDict(it: *Interp, l: Location) Error!Value {
    var items: std.ArrayList(Value) = .empty;
    try items.appendSlice(it.alloc(), &.{ .{ .str = "latitude" }, .{ .double = l.latitude }, .{ .str = "longitude" }, .{ .double = l.longitude } });
    if (l.altitude) |x| try items.appendSlice(it.alloc(), &.{ .{ .str = "altitude" }, .{ .double = x } });
    if (l.vaccuracy) |x| try items.appendSlice(it.alloc(), &.{ .{ .str = "vaccuracy" }, .{ .double = x } });
    try items.appendSlice(it.alloc(), &.{ .{ .str = "accuracy" }, .{ .double = l.accuracy } });
    if (l.speed) |x| try items.appendSlice(it.alloc(), &.{ .{ .str = "speed" }, .{ .double = x } });
    if (l.course) |x| try items.appendSlice(it.alloc(), &.{ .{ .str = "course" }, .{ .double = x } });
    try items.appendSlice(it.alloc(), &.{ .{ .str = "time" }, .{ .int = l.time } });
    return value.newList(it.alloc(), items.items);
}

fn motionDict(it: *Interp, m: Motion) Error!Value {
    var items: std.ArrayList(Value) = .empty;
    const a = it.alloc();
    switch (m.value) {
        .accelerometer, .gyroscope => |v| try items.appendSlice(a, &.{ .{ .str = "x" }, .{ .double = v.x }, .{ .str = "y" }, .{ .double = v.y }, .{ .str = "z" }, .{ .double = v.z } }),
        .rotation => |q| try items.appendSlice(a, &.{ .{ .str = "x" }, .{ .double = q.x }, .{ .str = "y" }, .{ .double = q.y }, .{ .str = "z" }, .{ .double = q.z }, .{ .str = "w" }, .{ .double = q.w } }),
        .heading => |h| {
            try items.appendSlice(a, &.{ .{ .str = "magnetic" }, .{ .double = h.magnetic }, .{ .str = "accuracy" }, .{ .double = h.accuracy } });
            if (h.true) |t| try items.appendSlice(a, &.{ .{ .str = "true" }, .{ .double = t } });
        },
    }
    try items.appendSlice(a, &.{ .{ .str = "time" }, .{ .int = m.time } });
    return value.newList(a, items.items);
}

pub fn readingDict(it: *Interp, r: Reading) Error!Value {
    return switch (r) {
        .battery => |b| batteryDict(it, b),
        .network => |n| networkDict(it, n),
        .location => |l| locationDict(it, l),
        .permission => |p| value.newList(it.alloc(), &.{ .{ .str = "permission" }, .{ .str = @tagName(p) } }),
        .failure => |f| value.newList(it.alloc(), &.{ .{ .str = "error" }, .{ .str = @tagName(f) } }),
        .motion => |m| motionDict(it, m),
        .sound => |e| value.newList(it.alloc(), &.{ .{ .str = "status" }, .{ .str = @tagName(e) } }),
        .beat => |b| value.newList(it.alloc(), &.{
            .{ .str = "bar" },    .{ .int = b.bar },
            .{ .str = "beat" },   .{ .int = b.beat },
            .{ .str = "step" },   .{ .int = b.step },
            .{ .str = "accent" }, .{ .int = @intFromBool(b.accent) },
            .{ .str = "muted" },  .{ .int = @intFromBool(b.muted) },
            .{ .str = "frame" },  .{ .int = @intCast(b.frame) },
        }),
        .audio => |e| audioDict(it, e),
    };
}

fn audioDict(it: *Interp, e: AudioEvent) Error!Value {
    const a = it.alloc();
    return switch (e) {
        .interruption_began => |r| if (r == .none)
            value.newList(a, &.{ .{ .str = "interruption" }, .{ .str = "began" } })
        else
            value.newList(a, &.{ .{ .str = "interruption" }, .{ .str = "began" }, .{ .str = "reason" }, .{ .str = @tagName(r) } }),
        .interruption_ended => |x| value.newList(a, &.{ .{ .str = "interruption" }, .{ .str = "ended" }, .{ .str = "resume" }, .{ .int = @intFromBool(x.may_resume) } }),
        .route => |r| value.newList(a, &.{ .{ .str = "route" }, .{ .str = @tagName(r.output) }, .{ .str = "reason" }, .{ .str = @tagName(r.reason) }, .{ .str = "lead" }, .{ .int = r.lead_ms } }),
        .remote => |r| value.newList(a, &.{ .{ .str = "remote" }, .{ .str = @tagName(r) } }),
        .xrun => |n| value.newList(a, &.{ .{ .str = "xrun" }, .{ .int = n } }),
    };
}

fn milliseconds(it: *Interp, v: Value) Error!u32 {
    const n = try it.int(v);
    if (n < 0 or n > max_ms) return it.failCode("ZTCL DEVICE VALUE", "bad time of vibration \"{d}\": must be 0 to {d} milliseconds", .{ n, max_ms });
    return @intCast(n);
}

pub fn enumArg(comptime E: type, it: *Interp, v: Value, what: []const u8, names: []const u8) Error!E {
    const s = try it.str(v);
    return std.meta.stringToEnum(E, s) orelse it.fail("bad {s} \"{s}\": must be {s}", .{ what, s, names });
}

fn cmdDevice(it: *Interp, argv: []const Value, _: ?*interp.Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("ztcl::device subcommand ?arg ...?");
    const sub = try it.str(argv[1]);
    const host = it.hosts.device;
    const eql = std.mem.eql;
    if (eql(u8, sub, "battery")) {
        if (argv.len != 2) return it.wrongArgs("ztcl::device battery");
        const f = (host orelse return unavailable(it, "the battery")).battery orelse return unavailable(it, "the battery");
        return batteryDict(it, f(host.?.ctx) orelse return unavailable(it, "the battery"));
    }
    if (eql(u8, sub, "network")) {
        if (argv.len != 2) return it.wrongArgs("ztcl::device network");
        const f = (host orelse return unavailable(it, "the network state")).network orelse return unavailable(it, "the network state");
        return networkDict(it, f(host.?.ctx) orelse return unavailable(it, "the network state"));
    }
    if (eql(u8, sub, "vibrate")) {
        var pattern: std.ArrayList(u32) = .empty;
        if (argv.len == 3) {
            try pattern.append(it.alloc(), try milliseconds(it, argv[2]));
        } else if (argv.len == 4 and eql(u8, try it.str(argv[2]), "-pattern")) {
            const items = try it.list(argv[3]);
            if (items.len == 0 or items.len > max_pattern) return it.failCode("ZTCL DEVICE VALUE", "a pattern of vibration has 1 to {d} times", .{max_pattern});
            for (items) |x| try pattern.append(it.alloc(), try milliseconds(it, x));
        } else return it.wrongArgs("ztcl::device vibrate ms|-pattern list");
        const f = (host orelse return unavailable(it, "vibration")).vibrate orelse return unavailable(it, "vibration");
        if (!f(host.?.ctx, pattern.items)) return unavailable(it, "vibration");
        return .{ .str = "" };
    }
    if (eql(u8, sub, "haptic")) {
        if (argv.len != 3) return it.wrongArgs("ztcl::device haptic kind");
        const kind = try enumArg(Haptic, it, argv[2], "haptic", "light, medium, heavy, success, warning, or error");
        const f = (host orelse return unavailable(it, "haptics")).haptic orelse return unavailable(it, "haptics");
        if (!f(host.?.ctx, kind)) return unavailable(it, "haptics");
        return .{ .str = "" };
    }
    if (eql(u8, sub, "watch")) {
        if (argv.len != 5 or !eql(u8, try it.str(argv[3]), "-command")) return it.wrongArgs("ztcl::device watch battery|network -command script");
        const what = try enumArg(Watched, it, argv[2], "watch", "battery or network");
        const name = if (what == .battery) "the battery" else "the network state";
        const f = (host orelse return unavailable(it, name)).watch orelse return unavailable(it, name);
        const Start = struct {
            f: @TypeOf(f),
            ctx: ?*anyopaque,
            what: Watched,
            fn go(x: @This(), sink: *Sink, h: u32) bool {
                return x.f(x.ctx, sink, h, x.what);
            }
        };
        const h = try open(it, argv[4], .{ .script = "" }, Start{ .f = f, .ctx = host.?.ctx, .what = what }, Start.go) orelse return unavailable(it, name);
        return .{ .str = try std.fmt.allocPrint(it.alloc(), "device{d}", .{h}) };
    }
    if (eql(u8, sub, "services")) return servicesCmd(it, argv);
    if (eql(u8, sub, "cancel")) {
        if (argv.len != 3) return it.wrongArgs("ztcl::device cancel handle");
        return cancel(it, try it.str(argv[2]), "device", "ZTCL DEVICE HANDLE");
    }
    return it.failCode("TCL LOOKUP SUBCOMMAND", "unknown or ambiguous subcommand \"{s}\": must be battery, cancel, haptic, network, services, vibrate, or watch", .{sub});
}

/// `ztcl::device services browse TYPE ?-domain D? -command SCRIPT` and
/// `ztcl::device services resolve NAME TYPE ?-domain D? -command SCRIPT`.
fn servicesCmd(it: *Interp, argv: []const Value) Error!Value {
    const eql = std.mem.eql;
    if (argv.len < 3) return it.wrongArgs("ztcl::device services browse|resolve ?arg ...?");
    const op = try it.str(argv[2]);
    const browse = eql(u8, op, "browse");
    if (!browse and !eql(u8, op, "resolve")) return it.failCode("TCL LOOKUP SUBCOMMAND", "unknown or ambiguous subcommand \"{s}\": must be browse or resolve", .{op});
    const fixed: usize = if (browse) 4 else 5;
    if (argv.len < fixed or (argv.len - fixed) % 2 != 0) return if (browse)
        it.wrongArgs("ztcl::device services browse type ?-domain domain? -command script")
    else
        it.wrongArgs("ztcl::device services resolve name type ?-domain domain? -command script");
    const name = if (browse) "" else try it.str(argv[3]);
    const kind = try it.str(argv[fixed - 1]);
    var domain: []const u8 = "local.";
    var script: ?Value = null;
    var i = fixed;
    while (i < argv.len) : (i += 2) {
        const opt = try it.str(argv[i]);
        if (eql(u8, opt, "-domain")) {
            domain = try it.str(argv[i + 1]);
        } else if (eql(u8, opt, "-command")) {
            script = argv[i + 1];
        } else return it.failCode("TCL LOOKUP OPTION", "bad option \"{s}\": must be -command or -domain", .{opt});
    }
    const cmd = script orelse return it.failCode("TCL WRONGARGS", "{s} needs -command", .{op});
    if (!services.validType(kind)) return it.failCode("ZTCL DEVICE VALUE", "bad service type \"{s}\": must be _NAME._tcp or _NAME._udp", .{kind});
    if (!services.validDomain(domain)) return it.failCode("ZTCL DEVICE VALUE", "bad domain \"{s}\": must end with a dot, such as local.", .{domain});
    if (!browse and (name.len == 0 or name.len > 63)) return it.failCode("ZTCL DEVICE VALUE", "bad service name \"{s}\": must have 1 to 63 bytes", .{name});
    if (!services.allowed(it.hosts.services_allow, kind)) return it.failCode("ZTCL DEVICE DENIED", "service type \"{s}\" is not allowed: the embedder lists the types", .{kind});
    const host = it.hosts.device orelse return unavailable(it, "DNS-SD");
    const Start = struct {
        host: Host,
        browse: bool,
        name: []const u8,
        kind: []const u8,
        domain: []const u8,
        q: *services.Queue,
        fn go(x: @This(), _: *Sink, h: u32) bool {
            if (x.browse) {
                const f = x.host.services_browse orelse return false;
                return f(x.host.ctx, x.q, h, x.kind, x.domain);
            }
            const f = x.host.services_resolve orelse return false;
            return f(x.host.ctx, x.q, h, x.name, x.kind, x.domain);
        }
    };
    if ((if (browse) host.services_browse == null else host.services_resolve == null)) return unavailable(it, "DNS-SD");
    const s = try state(it);
    const h = try open(it, cmd, .{ .script = "" }, Start{ .host = host, .browse = browse, .name = name, .kind = kind, .domain = domain, .q = &s.services }, Start.go) orelse return unavailable(it, "DNS-SD");
    return .{ .str = try std.fmt.allocPrint(it.alloc(), "device{d}", .{h}) };
}

// ---- Tests, with a fake host ----

const Fake = struct {
    vibrated: [max_pattern]u32 = undefined,
    vibrated_len: usize = 0,
    last_haptic: ?Haptic = null,
    sink: ?*Sink = null,
    watching: u32 = 0,
    stopped: u32 = 0,

    fn battery(_: ?*anyopaque) ?Battery {
        return .{ .level = 80, .state = .charging };
    }
    fn network(_: ?*anyopaque) ?Network {
        return .{ .connected = true, .kind = .wifi, .metered = false, .constrained = true };
    }
    fn vibrate(ctx: ?*anyopaque, pattern: []const u32) bool {
        const f: *Fake = @ptrCast(@alignCast(ctx.?));
        @memcpy(f.vibrated[0..pattern.len], pattern);
        f.vibrated_len = pattern.len;
        return true;
    }
    fn haptic(ctx: ?*anyopaque, kind: Haptic) bool {
        const f: *Fake = @ptrCast(@alignCast(ctx.?));
        f.last_haptic = kind;
        return true;
    }
    fn watch(ctx: ?*anyopaque, sink: *Sink, handle: u32, what: Watched) bool {
        const f: *Fake = @ptrCast(@alignCast(ctx.?));
        f.sink = sink;
        f.watching = handle;
        // The first reading comes at once, as on a phone.
        sink.post(handle, switch (what) {
            .battery => Reading{ .battery = .{ .level = 79, .state = .unplugged } },
            .network => Reading{ .network = .{ .connected = false } },
        });
        return true;
    }
    fn stop(ctx: ?*anyopaque, handle: u32) void {
        const f: *Fake = @ptrCast(@alignCast(ctx.?));
        f.stopped = handle;
    }
};

fn fakeInterp(it: *Interp, fake: *Fake) !void {
    try it.init(std.testing.allocator);
    @import("testkit.zig").fakeEvents(it);
    it.hosts.device = .{ .ctx = fake, .battery = Fake.battery, .network = Fake.network, .vibrate = Fake.vibrate, .haptic = Fake.haptic, .watch = Fake.watch, .stop = Fake.stop };
    try it.allow(@backingInt(interp.Capability.device) | @backingInt(interp.Capability.event));
}

test "device: the readings and the actions of the host" {
    var fake: Fake = .{};
    var it: Interp = undefined;
    try fakeInterp(&it, &fake);
    defer it.deinit();
    try std.testing.expectEqualStrings("level 80 state charging", try it.str(try it.eval("ztcl::device battery")));
    try std.testing.expectEqualStrings("connected 1 type wifi metered 0 constrained 1", try it.str(try it.eval("ztcl::device network")));
    _ = try it.eval("ztcl::device vibrate 200");
    try std.testing.expectEqualSlices(u32, &.{200}, fake.vibrated[0..fake.vibrated_len]);
    _ = try it.eval("ztcl::device vibrate -pattern {100 50 100}");
    try std.testing.expectEqualSlices(u32, &.{ 100, 50, 100 }, fake.vibrated[0..fake.vibrated_len]);
    _ = try it.eval("ztcl::device haptic success");
    try std.testing.expectEqual(Haptic.success, fake.last_haptic.?);
}

test "device: a watch runs its script from the event loop, and cancel stops it" {
    var fake: Fake = .{};
    var it: Interp = undefined;
    try fakeInterp(&it, &fake);
    defer it.deinit();
    try std.testing.expect(!@import("event.zig").hasWatches(&it));
    try std.testing.expectEqualStrings("device1", try it.str(try it.eval("set h [ztcl::device watch battery -command {lappend ::got}]")));
    // An embedder with a loop of its own, such as ztk, then calls doOne.
    try std.testing.expect(@import("event.zig").hasWatches(&it));
    // No reading runs before the event loop.
    try std.testing.expectEqualStrings("0", try it.str(try it.eval("info exists ::got")));
    try std.testing.expectEqualStrings("{level 79 state unplugged}", try it.str(try it.eval("update; set ::got")));
    // A reading from the host, as from its own thread.
    fake.sink.?.post(fake.watching, .{ .battery = .{ .level = 78, .state = .unplugged } });
    try std.testing.expectEqualStrings("{level 79 state unplugged} {level 78 state unplugged}", try it.str(try it.eval("vwait ::got; set ::got")));
    _ = try it.eval("ztcl::device cancel $h");
    try std.testing.expectEqual(@as(u32, 1), fake.stopped);
    try std.testing.expect(!@import("event.zig").hasWatches(&it));
    // A reading after the cancel runs no script, and a second cancel is no error.
    fake.sink.?.post(1, .{ .battery = .{} });
    try std.testing.expectEqualStrings("2", try it.str(try it.eval("update; ztcl::device cancel $h; llength $::got")));
}

test "device: the errors of the arguments and of a host with no service" {
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(@backingInt(interp.Capability.device));
    const cases = [_][2][]const u8{
        .{ "ztcl::device battery", "the battery is not available on this platform" },
        .{ "ztcl::device haptic light", "haptics is not available on this platform" },
        .{ "ztcl::device haptic tap", "bad haptic \"tap\": must be light, medium, heavy, success, warning, or error" },
        .{ "ztcl::device vibrate 20000", "bad time of vibration \"20000\": must be 0 to 10000 milliseconds" },
        .{ "ztcl::device vibrate -pattern {}", "a pattern of vibration has 1 to 64 times" },
        .{ "ztcl::device watch gps -command x", "bad watch \"gps\": must be battery or network" },
        .{ "ztcl::device cancel x1", "bad handle \"x1\"" },
        .{ "ztcl::device bogus", "unknown or ambiguous subcommand \"bogus\": must be battery, cancel, haptic, network, services, vibrate, or watch" },
        .{ "ztcl::device services", "wrong # args: should be \"ztcl::device services browse|resolve ?arg ...?\"" },
        .{ "ztcl::device services find _x._tcp", "unknown or ambiguous subcommand \"find\": must be browse or resolve" },
        .{ "ztcl::device services browse", "wrong # args: should be \"ztcl::device services browse type ?-domain domain? -command script\"" },
        .{ "ztcl::device services resolve _x._tcp -command x", "wrong # args: should be \"ztcl::device services resolve name type ?-domain domain? -command script\"" },
        .{ "ztcl::device services browse _x._tcp", "browse needs -command" },
        .{ "ztcl::device services browse _x._tcp -port 1", "bad option \"-port\": must be -command or -domain" },
        .{ "ztcl::device services browse http._tcp -command x", "bad service type \"http._tcp\": must be _NAME._tcp or _NAME._udp" },
        .{ "ztcl::device services browse _x._tcp -domain local -command x", "bad domain \"local\": must end with a dot, such as local." },
        .{ "ztcl::device services resolve {} _x._tcp -command x", "bad service name \"\": must have 1 to 63 bytes" },
        .{ "ztcl::device services browse _x._tcp -command x", "service type \"_x._tcp\" is not allowed: the embedder lists the types" },
    };
    for (cases) |c| {
        _ = it.eval(c[0]) catch {};
        try std.testing.expectEqualStrings(c[1], try it.str(it.result));
    }
    // A listed type on a host with no DNS-SD.
    const list = [_][]const u8{"_x._tcp"};
    it.hosts.services_allow = &list;
    _ = it.eval("ztcl::device services browse _x._tcp -command x") catch {};
    try std.testing.expectEqualStrings("DNS-SD is not available on this platform", try it.str(it.result));
}

test "device: services is absent by default (rule 3)" {
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    _ = it.eval("ztcl::device services browse _http._tcp -command x") catch {};
    try std.testing.expectEqualStrings("invalid command name \"ztcl::device\"", try it.str(it.result));
    try std.testing.expectEqual(@as(usize, 0), it.hosts.services_allow.len);
}
