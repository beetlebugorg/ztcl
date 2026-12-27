//! The sound device of Android for the audio engine
//! (docs/dev/audio-engine.md, section 7): one AAudio output stream with
//! a data callback in Zig, stereo f32 at the rate of the engine, in the
//! mode of low latency and shared with the other apps.
//!
//! `libaaudio.so` loads with `dlopen` at the first `open`, so the build
//! links no library of the NDK. AAudio is in Android from API 26, and ztk
//! needs API 29.
//!
//! AAudio calls the data callback on its own real-time thread. The
//! callback gives the buffer to `Stream.render` with the host time of its
//! first frame: the time at which AAudio plays that frame, from the last
//! pair (frame, time) of `AAudioStream_getTimestamp` on the monotonic
//! clock. Before the first timestamp, the time is now plus the size of
//! the buffer. The buffer is two bursts, or more for `-latency`.
//!
//! A disconnect, such as headphones unplugged, comes to the error
//! callback, which must not close the stream. It only calls
//! `Stream.changed`, which posts `{route other reason old}` to the
//! engine; the engine pauses, and `configure -device default` opens a new
//! stream on the new output, as for WASAPI and ALSA.
//!
//! The usage of the stream is that of media, so the sound has the volume
//! of music. `ztcl::audio configure -category alarm` gives the next
//! stream the usage of an alarm and the content of a sonification, and so
//! the volume of alarms (#2668): an alarm still sounds on a phone whose
//! music is off.
//!
//! `HostOutput` puts the device in the host table of an interpreter
//! (`device.Host.audio_open` and the rest, section 9 of the design), as
//! `coreaudio.HostOutput` does. ztk fills it on Android.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const device = @import("../device.zig");

pub const supported = builtin.abi.isAndroid() and builtin.link_libc;

/// The engine for the thread of the device: `render` fills `out`,
/// interleaved stereo, and gets the host time of the first frame. It
/// runs on the real-time thread of AAudio, so it allocates no memory and
/// waits on no lock. `changed` runs on another thread of AAudio after a
/// disconnect.
pub const Stream = struct {
    engine: *anyopaque,
    render: *const fn (engine: *anyopaque, out: []f32, host_ns: u64) void,
    changed: ?*const fn (engine: *anyopaque) void = null,
};

/// The rate in Hz, the size of the buffer of the device in frames, and
/// the latency in milliseconds: the size of the buffer.
pub const Info = struct { rate: u32, buffer: u32, latency_ms: u32 };

pub const Error = error{ Unavailable, OutOfMemory };

pub const Device = struct {
    gpa: std.mem.Allocator,
    stream: Stream,
    handle: ?*AStream = null,
    info: Info = .{ .rate = 0, .buffer = 0, .latency_ms = 0 },
    /// True after a disconnect.
    lost: std.atomic.Value(bool) = .init(false),
    /// The frames given to the device.
    written: std.atomic.Value(u64) = .init(0),
};

// ---- AAudio, from aaudio/AAudio.h, through dlopen ----

const AStream = opaque {};
const Builder = opaque {};
const Result = i32;

const direction_output: i32 = 0;
const direction_input: i32 = 1;
const format_pcm_float: i32 = 2;
const sharing_shared: i32 = 1;
const performance_low_latency: i32 = 12;
const callback_continue: i32 = 0;
const clock_monotonic: i32 = 1;
const usage_media: i32 = 1;
const usage_alarm: i32 = 4;
const content_music: i32 = 2;
const content_sonification: i32 = 4;

/// The kind of sound of an output stream: its volume and how the system
/// treats it.
pub const Usage = enum { media, alarm };

const DataCallback = *const fn (s: *AStream, user: ?*anyopaque, data: *anyopaque, frames: i32) callconv(.c) i32;
const ErrorCallback = *const fn (s: *AStream, user: ?*anyopaque, err: Result) callconv(.c) void;

const Api = struct {
    _createStreamBuilder: *const fn (out: *?*Builder) callconv(.c) Result,
    StreamBuilder_setDirection: *const fn (b: *Builder, d: i32) callconv(.c) void,
    StreamBuilder_setFormat: *const fn (b: *Builder, f: i32) callconv(.c) void,
    StreamBuilder_setChannelCount: *const fn (b: *Builder, n: i32) callconv(.c) void,
    StreamBuilder_setSampleRate: *const fn (b: *Builder, r: i32) callconv(.c) void,
    StreamBuilder_setSharingMode: *const fn (b: *Builder, m: i32) callconv(.c) void,
    StreamBuilder_setPerformanceMode: *const fn (b: *Builder, m: i32) callconv(.c) void,
    StreamBuilder_setUsage: *const fn (b: *Builder, u: i32) callconv(.c) void,
    StreamBuilder_setContentType: *const fn (b: *Builder, c: i32) callconv(.c) void,
    StreamBuilder_setDataCallback: *const fn (b: *Builder, cb: DataCallback, user: ?*anyopaque) callconv(.c) void,
    StreamBuilder_setErrorCallback: *const fn (b: *Builder, cb: ErrorCallback, user: ?*anyopaque) callconv(.c) void,
    StreamBuilder_openStream: *const fn (b: *Builder, out: *?*AStream) callconv(.c) Result,
    StreamBuilder_delete: *const fn (b: *Builder) callconv(.c) Result,
    Stream_requestStart: *const fn (s: *AStream) callconv(.c) Result,
    Stream_requestPause: *const fn (s: *AStream) callconv(.c) Result,
    Stream_requestStop: *const fn (s: *AStream) callconv(.c) Result,
    Stream_close: *const fn (s: *AStream) callconv(.c) Result,
    Stream_getSampleRate: *const fn (s: *AStream) callconv(.c) i32,
    Stream_getChannelCount: *const fn (s: *AStream) callconv(.c) i32,
    Stream_getFormat: *const fn (s: *AStream) callconv(.c) i32,
    Stream_getFramesPerBurst: *const fn (s: *AStream) callconv(.c) i32,
    Stream_setBufferSizeInFrames: *const fn (s: *AStream, n: i32) callconv(.c) i32,
    Stream_getBufferSizeInFrames: *const fn (s: *AStream) callconv(.c) i32,
    Stream_getTimestamp: *const fn (s: *AStream, clock: i32, frame: *i64, ns: *i64) callconv(.c) Result,
    /// The underruns of an output stream since it opened.
    Stream_getXRunCount: *const fn (s: *AStream) callconv(.c) i32,
};

var api: ?Api = null;
var tried = false;

/// Loads the library at the first call. `open` runs on the thread of the
/// interpreter, so no lock guards it.
fn load() ?Api {
    if (!tried) {
        tried = true;
        loadApi();
    }
    return api;
}

fn loadApi() void {
    if (comptime !supported) return;
    const h = std.c.dlopen("libaaudio.so", .{ .NOW = true }) orelse return;
    var a: Api = undefined;
    inline for (@typeInfo(Api).@"struct".field_names) |fname| {
        const p = std.c.dlsym(h, "AAudio" ++ fname) orelse {
            _ = std.c.dlclose(h);
            return;
        };
        @field(a, fname) = @ptrCast(@alignCast(p));
    }
    api = a;
}

fn monotonicNs() u64 {
    var ts: std.c.timespec = undefined;
    _ = std.c.clock_gettime(.MONOTONIC, &ts);
    return @as(u64, @intCast(ts.sec)) * std.time.ns_per_s + @as(u64, @intCast(ts.nsec));
}

fn onData(s: *AStream, user: ?*anyopaque, data: *anyopaque, frames: i32) callconv(.c) i32 {
    const d: *Device = @ptrCast(@alignCast(user.?));
    const n: usize = @intCast(@max(frames, 0));
    const out = @as([*]f32, @ptrCast(@alignCast(data)))[0 .. n * 2];
    const written = d.written.load(.monotonic);
    const rate: u64 = d.info.rate;
    // The time at which the first frame of this buffer plays.
    var at_frame: i64 = 0;
    var at_ns: i64 = 0;
    const host_ns: u64 = if (api.?.Stream_getTimestamp(s, clock_monotonic, &at_frame, &at_ns) == 0 and at_ns > 0) blk: {
        const ahead: i64 = @as(i64, @intCast(written)) - at_frame;
        const t = at_ns + @divTrunc(ahead * std.time.ns_per_s, @as(i64, @intCast(rate)));
        break :blk @intCast(@max(t, 0));
    } else monotonicNs() + @as(u64, d.info.buffer) * std.time.ns_per_s / rate;
    d.stream.render(d.stream.engine, out, host_ns);
    d.written.store(written + n, .monotonic);
    return callback_continue;
}

fn onError(_: *AStream, user: ?*anyopaque, _: Result) callconv(.c) void {
    const d: *Device = @ptrCast(@alignCast(user.?));
    if (d.lost.swap(true, .monotonic)) return;
    if (d.stream.changed) |f| f(d.stream.engine);
}

/// Opens the default output with a buffer of about `latency_ms` and the
/// kind of sound `usage`, and starts it. `error.Unavailable` when the
/// system has no output, or on another system.
pub fn open(gpa: std.mem.Allocator, stream: Stream, rate: u32, latency_ms: u32, usage: Usage) Error!*Device {
    if (comptime !supported) return error.Unavailable;
    if (rate < 8_000 or rate > 192_000) return error.Unavailable;
    const a = load() orelse return error.Unavailable;
    var b: ?*Builder = null;
    if (a._createStreamBuilder(&b) != 0 or b == null) return error.Unavailable;
    defer _ = a.StreamBuilder_delete(b.?);
    const d = try gpa.create(Device);
    errdefer gpa.destroy(d);
    d.* = .{ .gpa = gpa, .stream = stream };
    a.StreamBuilder_setDirection(b.?, direction_output);
    a.StreamBuilder_setFormat(b.?, format_pcm_float);
    a.StreamBuilder_setChannelCount(b.?, 2);
    a.StreamBuilder_setSampleRate(b.?, @intCast(rate));
    a.StreamBuilder_setSharingMode(b.?, sharing_shared);
    a.StreamBuilder_setPerformanceMode(b.?, performance_low_latency);
    a.StreamBuilder_setUsage(b.?, if (usage == .alarm) usage_alarm else usage_media);
    a.StreamBuilder_setContentType(b.?, if (usage == .alarm) content_sonification else content_music);
    a.StreamBuilder_setDataCallback(b.?, onData, d);
    a.StreamBuilder_setErrorCallback(b.?, onError, d);
    var s: ?*AStream = null;
    if (a.StreamBuilder_openStream(b.?, &s) != 0 or s == null) return error.Unavailable;
    const st = s.?;
    // The stream must have the format of the engine: AAudio converts the
    // rate and the channels in shared mode, so a stream of another kind
    // is an error of the system.
    if (a.Stream_getFormat(st) != format_pcm_float or a.Stream_getChannelCount(st) != 2 or a.Stream_getSampleRate(st) != @as(i32, @intCast(rate))) {
        _ = a.Stream_close(st);
        return error.Unavailable;
    }
    const burst: u32 = @intCast(@max(a.Stream_getFramesPerBurst(st), 1));
    const want: u32 = @intCast(@max(@as(u64, burst) * 2, @as(u64, rate) * latency_ms / 1000));
    const bursts = (want + burst - 1) / burst;
    _ = a.Stream_setBufferSizeInFrames(st, @intCast(bursts * burst));
    const size: u32 = @intCast(@max(a.Stream_getBufferSizeInFrames(st), @as(i32, @intCast(burst))));
    d.handle = st;
    d.info = .{ .rate = rate, .buffer = size, .latency_ms = @intCast((@as(u64, size) * 1000 + rate - 1) / rate) };
    if (a.Stream_requestStart(st) != 0) {
        _ = a.Stream_close(st);
        return error.Unavailable;
    }
    return d;
}

/// Stops the output for a while: the callback runs no more until
/// `resume`.
pub fn pause(d: *Device) void {
    if (comptime !supported) return;
    if (d.handle) |s| _ = api.?.Stream_requestPause(s);
}

/// Starts the output of `pause` again. False when AAudio refuses, as
/// after a disconnect.
pub fn @"resume"(d: *Device) bool {
    if (comptime !supported) return false;
    const s = d.handle orelse return false;
    if (d.lost.load(.monotonic)) return false;
    return api.?.Stream_requestStart(s) == 0;
}

/// Stops the device and frees `d`. After `close` the callbacks run no
/// more.
pub fn close(d: *Device) void {
    if (comptime supported) if (d.handle) |s| {
        _ = api.?.Stream_requestStop(s);
        _ = api.?.Stream_close(s);
    };
    d.gpa.destroy(d);
}

/// The sound output of the host table of an interpreter for
/// `ztcl::audio configure -device default`: `fill` sets `audio_open`,
/// `audio_close`, `audio_pause`, and `audio_resume`, with one device at a
/// time. Another system keeps the table as it is.
// ---- The input of `ztcl::audio listen` (mic.zig) ----

/// An AAudio input stream: mono f32, shared, low latency. The data
/// callback pushes each buffer into the ring of the interpreter. Android
/// asks the user for RECORD_AUDIO first; the app declares it.
const Capture = struct { stream: *AStream, ring: *device.MicRing };

fn onInput(_: *AStream, user: ?*anyopaque, data: *anyopaque, frames: i32) callconv(.c) i32 {
    const c: *Capture = @ptrCast(@alignCast(user.?));
    const n: usize = @intCast(@max(frames, 0));
    c.ring.push(@as([*]const f32, @ptrCast(@alignCast(data)))[0..n]);
    return callback_continue;
}

fn openInput(gpa: std.mem.Allocator, ring: *device.MicRing, rate: u32) ?*Capture {
    if (comptime !supported) return null;
    const a = load() orelse return null;
    var b: ?*Builder = null;
    if (a._createStreamBuilder(&b) != 0 or b == null) return null;
    defer _ = a.StreamBuilder_delete(b.?);
    const c = gpa.create(Capture) catch return null;
    c.* = .{ .stream = undefined, .ring = ring };
    a.StreamBuilder_setDirection(b.?, direction_input);
    a.StreamBuilder_setFormat(b.?, format_pcm_float);
    a.StreamBuilder_setChannelCount(b.?, 1);
    a.StreamBuilder_setSampleRate(b.?, @intCast(rate));
    a.StreamBuilder_setSharingMode(b.?, sharing_shared);
    a.StreamBuilder_setPerformanceMode(b.?, performance_low_latency);
    a.StreamBuilder_setDataCallback(b.?, onInput, c);
    var s: ?*AStream = null;
    if (a.StreamBuilder_openStream(b.?, &s) != 0 or s == null) {
        gpa.destroy(c);
        return null;
    }
    c.stream = s.?;
    if (a.Stream_getFormat(c.stream) != format_pcm_float or a.Stream_getChannelCount(c.stream) != 1 or a.Stream_requestStart(c.stream) != 0) {
        _ = a.Stream_close(c.stream);
        gpa.destroy(c);
        return null;
    }
    return c;
}

fn closeInput(gpa: std.mem.Allocator, c: *Capture) void {
    const a = api.?;
    _ = a.Stream_requestStop(c.stream);
    _ = a.Stream_close(c.stream);
    gpa.destroy(c);
}

pub const HostOutput = struct {
    gpa: std.mem.Allocator,
    dev: ?*Device = null,
    mic: ?*Capture = null,
    /// The usage of the next output, from `-category`.
    usage: Usage = .media,

    fn micOpen(ctx: ?*anyopaque, ring: *device.MicRing, rate: u32, name: ?[]const u8) u32 {
        const o = of(ctx);
        if (name != null) return 0;
        if (o.mic) |c| closeInput(o.gpa, c);
        o.mic = openInput(o.gpa, ring, rate);
        const c = o.mic orelse return 0;
        return @intCast(@max(api.?.Stream_getSampleRate(c.stream), 0));
    }

    fn micClose(ctx: ?*anyopaque) void {
        const o = of(ctx);
        if (o.mic) |c| closeInput(o.gpa, c);
        o.mic = null;
    }

    fn micInputs(_: ?*anyopaque, gpa: std.mem.Allocator, out: *std.ArrayList(u8)) bool {
        out.appendSlice(gpa, "default\n") catch return false;
        return true;
    }

    pub fn fill(o: *HostOutput, host: *device.Host) void {
        if (comptime !supported) return;
        host.ctx = o;
        host.audio_open = hostOpen;
        host.audio_close = hostClose;
        host.audio_late = hostLate;
        host.audio_pause = hostPause;
        host.audio_resume = hostResume;
        host.audio_category = hostCategory;
        host.mic_open = micOpen;
        host.mic_close = micClose;
        host.mic_inputs = micInputs;
    }

    fn of(ctx: ?*anyopaque) *HostOutput {
        return @ptrCast(@alignCast(ctx.?));
    }

    fn hostOpen(ctx: ?*anyopaque, stream: *const device.AudioStream, rate: u32, latency_ms: u32) ?device.AudioInfo {
        const o = of(ctx);
        if (o.dev) |d| close(d);
        o.dev = null;
        const s: Stream = .{ .engine = @constCast(stream), .render = hostRender, .changed = hostChanged };
        const d = open(o.gpa, s, rate, latency_ms, o.usage) catch return null;
        o.dev = d;
        return .{ .rate = d.info.rate, .buffer = d.info.buffer, .latency_ms = d.info.latency_ms };
    }

    /// The category applies at the next open of the output: a stream of
    /// AAudio has its usage for its whole life.
    fn hostCategory(ctx: ?*anyopaque, c: device.AudioCategory) void {
        of(ctx).usage = usageOf(c);
    }

    fn hostClose(ctx: ?*anyopaque) void {
        const o = of(ctx);
        if (o.dev) |d| close(d);
        o.dev = null;
    }

    /// The underruns of the output: AAudio counts them (ztcl#1140).
    fn hostLate(ctx: ?*anyopaque) u32 {
        const d = of(ctx).dev orelse return 0;
        const s = d.handle orelse return 0;
        return @intCast(@max(api.?.Stream_getXRunCount(s), 0));
    }

    fn hostPause(ctx: ?*anyopaque) void {
        if (of(ctx).dev) |d| pause(d);
    }

    fn hostResume(ctx: ?*anyopaque) bool {
        const d = of(ctx).dev orelse return false;
        return @"resume"(d);
    }

    fn hostRender(p: *anyopaque, out: []f32, host_ns: u64) void {
        const st: *const device.AudioStream = @ptrCast(@alignCast(p));
        st.render(st.engine, out, host_ns);
    }

    /// A disconnect, as the event `{route other reason old lead 0}` of
    /// the engine. The engine pauses the output at this event, and
    /// `configure -device default` plays it again.
    fn hostChanged(p: *anyopaque) void {
        const st: *const device.AudioStream = @ptrCast(@alignCast(p));
        st.event(.{ .route = .{ .output = .other, .reason = .old, .lead_ms = 0 } });
    }
};

/// The usage of an output for the category of `ztcl::audio`.
pub fn usageOf(c: device.AudioCategory) Usage {
    return if (c == .alarm) .alarm else .media;
}

test "aaudio: an alarm has the usage of an alarm, the rest that of media (#2668)" {
    try std.testing.expectEqual(Usage.alarm, usageOf(.alarm));
    for ([_]device.AudioCategory{ .playback, .ambient, .playandrecord }) |c| try std.testing.expectEqual(Usage.media, usageOf(c));
}

test "aaudio: another system has no device, and fill keeps the table" {
    if (comptime supported) return error.SkipZigTest;
    var o: HostOutput = .{ .gpa = std.testing.allocator };
    var host: device.Host = .{};
    o.fill(&host);
    try std.testing.expect(host.audio_open == null);
    const Nop = struct {
        fn render(_: *anyopaque, _: []f32, _: u64) void {}
    };
    var x: u8 = 0;
    try std.testing.expectError(error.Unavailable, open(std.testing.allocator, .{ .engine = &x, .render = Nop.render }, 48_000, 20, .media));
}
