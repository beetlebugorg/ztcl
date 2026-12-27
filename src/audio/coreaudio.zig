//! The sound device of macOS and iOS for the audio engine
//! (docs/dev/audio-engine.md, section 6): one output `AudioUnit` with a
//! render callback in Zig. macOS uses the default output unit of the HAL,
//! which follows the default device of the system; iOS uses RemoteIO.
//!
//! AudioToolbox loads with `dlopen` at the first `open`, as `vz.zig`
//! loads Virtualization.framework, so the build needs no SDK. The stream
//! is interleaved stereo f32 at the rate of the engine; the unit converts
//! it to the format of the device.
//!
//! CoreAudio calls the callback on its own real-time thread, so the
//! device has no thread of its own. The callback gives the buffer to
//! `Stream.render` with the host time of its first frame: `mHostTime` of
//! the time stamp of the buffer, in mach ticks, times the time base.
//!
//! On iOS the output sets the category of the audio session before it
//! starts (`setSession`): `playback` by default, so Silent mode does not
//! mute it and it plays with the screen locked, or the category of
//! `ztcl::audio configure -category` (#2096). While the input of
//! `coreaudio_in.zig` is open, the session stays PlayAndRecord with the
//! output on the speaker (`sessionFor`). While the output plays,
//! `coreaudio_session.zig` posts the interruptions, the route changes,
//! and the commands of the lock screen of iOS to the engine, and
//! `audio_nowplaying` fills the lock screen.
//!
//! `HostOutput` puts the device in the host table of an interpreter
//! (`device.Host.audio_open` and the rest, section 9 of the design), and
//! the input of `coreaudio_in.zig` (`mic_open`, `mic_close`, and
//! `mic_inputs`), as
//! `wasapi.HostOutput` and `alsa.HostOutput` do: the `ztcl` program
//! fills it on macOS, and ztk on macOS and iOS.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const device = @import("../device.zig");
const coreaudio_in = @import("coreaudio_in.zig");
const session_events = @import("coreaudio_session.zig");

pub const supported = builtin.os.tag == .macos or builtin.os.tag == .ios;
const is_ios = builtin.os.tag == .ios;

/// The engine for the thread of the device: `render` fills `out`,
/// interleaved stereo, and gets the host time of the first frame. It
/// runs on the real-time thread of CoreAudio, so it allocates no memory
/// and waits on no lock.
pub const Stream = struct {
    engine: *anyopaque,
    render: *const fn (engine: *anyopaque, out: []f32, host_ns: u64) void,
};

/// The rate in Hz, the size of the buffer of the device in frames, and
/// the latency in milliseconds: the latency of the unit and one buffer.
pub const Info = struct { rate: u32, buffer: u32, latency_ms: u32 };

pub const Error = error{ Unavailable, OutOfMemory };

pub const Device = struct {
    gpa: std.mem.Allocator,
    stream: Stream,
    unit: ?*anyopaque = null,
    info: Info = .{ .rate = 0, .buffer = 0, .latency_ms = 0 },
    /// True after the device went away. The default output unit of macOS
    /// follows the default device, so it stays false there.
    lost: std.atomic.Value(bool) = .init(false),
    /// The frames given to the device.
    written: std.atomic.Value(u64) = .init(0),
    /// The lost buffers: the callbacks with a buffer list that the stream
    /// cannot fill, and on macOS each overload of the HAL device, when
    /// the device missed the time of a buffer. The sound had a gap there.
    late: std.atomic.Value(u32) = .init(0),
    /// The HAL device whose overload `onOverload` counts, or 0: the device
    /// of the default output when it opened. A later change of the
    /// default device keeps the listener on the first one.
    hal: u32 = 0,
};

// ---- AudioToolbox, through dlopen ----

pub const OSStatus = i32;

pub const ComponentDescription = extern struct {
    type: u32,
    subtype: u32,
    manufacturer: u32,
    flags: u32 = 0,
    flags_mask: u32 = 0,
};

pub const StreamDescription = extern struct {
    sample_rate: f64,
    format_id: u32,
    format_flags: u32,
    bytes_per_packet: u32,
    frames_per_packet: u32,
    bytes_per_frame: u32,
    channels_per_frame: u32,
    bits_per_channel: u32,
    reserved: u32 = 0,
};

pub const TimeStamp = extern struct {
    sample_time: f64,
    host_time: u64,
    rate_scalar: f64,
    word_clock_time: u64,
    smpte: [24]u8,
    flags: u32,
    reserved: u32,
};

pub const Buffer = extern struct {
    channels: u32,
    bytes: u32,
    data: ?*anyopaque,
};

pub const BufferList = extern struct {
    count: u32,
    buffers: [1]Buffer,
};

pub const RenderFn = *const fn (ctx: ?*anyopaque, flags: *u32, ts: *const TimeStamp, bus: u32, frames: u32, data: ?*BufferList) callconv(.c) OSStatus;
pub const RenderCallback = extern struct { proc: RenderFn, ctx: ?*anyopaque };

pub fn fourcc(s: *const [4]u8) u32 {
    return std.mem.readInt(u32, s, .big);
}

pub const prop_stream_format: u32 = 8;
const prop_set_render_callback: u32 = 23;
const prop_latency: u32 = 12;
/// `kAudioDevicePropertyBufferFrameSize` ('fsiz'), on the HAL unit of macOS.
const prop_buffer_frames: u32 = 0x6673697a;
/// `kAudioUnitProperty_MaximumFramesPerSlice`.
const prop_max_frames: u32 = 14;
pub const scope_global: u32 = 0;
pub const scope_input: u32 = 1;
pub const scope_output: u32 = 2;
pub const format_float_packed: u32 = 1 | 8;

pub const Api = struct {
    find_next: *const fn (?*anyopaque, *const ComponentDescription) callconv(.c) ?*anyopaque,
    instance_new: *const fn (*anyopaque, *?*anyopaque) callconv(.c) OSStatus,
    dispose: *const fn (*anyopaque) callconv(.c) OSStatus,
    set_property: *const fn (*anyopaque, u32, u32, u32, *const anyopaque, u32) callconv(.c) OSStatus,
    get_property: *const fn (*anyopaque, u32, u32, u32, *anyopaque, *u32) callconv(.c) OSStatus,
    initialize: *const fn (*anyopaque) callconv(.c) OSStatus,
    uninitialize: *const fn (*anyopaque) callconv(.c) OSStatus,
    start: *const fn (*anyopaque) callconv(.c) OSStatus,
    stop: *const fn (*anyopaque) callconv(.c) OSStatus,
    render: *const fn (*anyopaque, *u32, *const TimeStamp, u32, u32, *BufferList) callconv(.c) OSStatus,
};

pub extern "c" fn dlopen(path: [*:0]const u8, mode: c_int) ?*anyopaque;
pub extern "c" fn dlsym(handle: ?*anyopaque, name: [*:0]const u8) ?*anyopaque;
const MachTimebase = extern struct { numer: u32, denom: u32 };
extern "c" fn mach_timebase_info(info: *MachTimebase) c_int;

/// The functions of Audio File Services and Extended Audio File
/// Services, for `decode`.
const FileApi = struct {
    open: *const fn (?*anyopaque, ReadFn, ?*const anyopaque, SizeFn, ?*const anyopaque, u32, *?*anyopaque) callconv(.c) OSStatus,
    close: *const fn (*anyopaque) callconv(.c) OSStatus,
    wrap: *const fn (*anyopaque, u8, *?*anyopaque) callconv(.c) OSStatus,
    dispose: *const fn (*anyopaque) callconv(.c) OSStatus,
    get_property: *const fn (*anyopaque, u32, *u32, *anyopaque) callconv(.c) OSStatus,
    set_property: *const fn (*anyopaque, u32, u32, *const anyopaque) callconv(.c) OSStatus,
    read: *const fn (*anyopaque, *u32, *BufferList) callconv(.c) OSStatus,
};

const ReadFn = *const fn (ctx: ?*anyopaque, pos: i64, count: u32, buf: ?*anyopaque, got: *u32) callconv(.c) OSStatus;
const SizeFn = *const fn (ctx: ?*anyopaque) callconv(.c) i64;

/// The HAL of macOS (CoreAudio.framework): a listener of a property of a
/// device, for `kAudioDeviceProcessorOverload` (ztcl#1140).
const ObjectApi = struct {
    add: *const fn (u32, *const PropertyAddress, ListenerFn, ?*anyopaque) callconv(.c) OSStatus,
    remove: *const fn (u32, *const PropertyAddress, ListenerFn, ?*anyopaque) callconv(.c) OSStatus,
};
const PropertyAddress = extern struct { selector: u32, scope: u32, element: u32 };
const ListenerFn = *const fn (u32, u32, [*]const PropertyAddress, ?*anyopaque) callconv(.c) OSStatus;
/// `kAudioOutputUnitProperty_CurrentDevice`: the HAL device of a unit.
const prop_current_device: u32 = 2000;

var api: ?Api = null;
var file_api: ?FileApi = null;
var object_api: ?ObjectApi = null;

fn loadObject() ?ObjectApi {
    if (object_api) |a| return a;
    const lib = dlopen("/System/Library/Frameworks/CoreAudio.framework/CoreAudio", 1) orelse return null;
    const a: ObjectApi = .{
        .add = @ptrCast(@alignCast(dlsym(lib, "AudioObjectAddPropertyListener") orelse return null)),
        .remove = @ptrCast(@alignCast(dlsym(lib, "AudioObjectRemovePropertyListener") orelse return null)),
    };
    object_api = a;
    return a;
}

fn overloadAddress() PropertyAddress {
    return .{ .selector = fourcc("over"), .scope = fourcc("glob"), .element = 0 };
}

/// An overload of the HAL device: the device missed the time of a
/// buffer, so the sound had a gap. CoreAudio calls it on its own thread.
fn onOverload(_: u32, _: u32, _: [*]const PropertyAddress, ctx: ?*anyopaque) callconv(.c) OSStatus {
    const d: *Device = @ptrCast(@alignCast(ctx.?));
    _ = d.late.fetchAdd(1, .monotonic);
    return 0;
}

/// Counts each overload of the HAL device of the unit in `late`. macOS
/// only: iOS has no HAL device.
fn listenOverload(d: *Device, a: Api, u: *anyopaque) void {
    if (comptime is_ios) return;
    const o = loadObject() orelse return;
    var id: u32 = 0;
    var size: u32 = 4;
    if (a.get_property(u, prop_current_device, scope_global, 0, &id, &size) != 0 or id == 0) return;
    const addr = overloadAddress();
    if (o.add(id, &addr, onOverload, d) == 0) d.hal = id;
}
var timebase: MachTimebase = .{ .numer = 1, .denom = 1 };

/// AudioToolbox, loaded at the first call; null on failure. The input
/// of `coreaudio_in.zig` uses it too.
pub fn load() ?Api {
    if (api) |a| return a;
    const lib = dlopen("/System/Library/Frameworks/AudioToolbox.framework/AudioToolbox", 1) orelse return null;
    var a: Api = undefined;
    inline for (.{
        .{ "find_next", "AudioComponentFindNext" },
        .{ "instance_new", "AudioComponentInstanceNew" },
        .{ "dispose", "AudioComponentInstanceDispose" },
        .{ "set_property", "AudioUnitSetProperty" },
        .{ "get_property", "AudioUnitGetProperty" },
        .{ "initialize", "AudioUnitInitialize" },
        .{ "uninitialize", "AudioUnitUninitialize" },
        .{ "start", "AudioOutputUnitStart" },
        .{ "stop", "AudioOutputUnitStop" },
        .{ "render", "AudioUnitRender" },
    }) |p| {
        @field(a, p[0]) = @ptrCast(@alignCast(dlsym(lib, p[1]) orelse return null));
    }
    _ = mach_timebase_info(&timebase);
    api = a;
    return a;
}

fn loadFile() ?FileApi {
    if (file_api) |a| return a;
    const lib = dlopen("/System/Library/Frameworks/AudioToolbox.framework/AudioToolbox", 1) orelse return null;
    var a: FileApi = undefined;
    inline for (.{
        .{ "open", "AudioFileOpenWithCallbacks" },
        .{ "close", "AudioFileClose" },
        .{ "wrap", "ExtAudioFileWrapAudioFileID" },
        .{ "dispose", "ExtAudioFileDispose" },
        .{ "get_property", "ExtAudioFileGetProperty" },
        .{ "set_property", "ExtAudioFileSetProperty" },
        .{ "read", "ExtAudioFileRead" },
    }) |p| {
        @field(a, p[0]) = @ptrCast(@alignCast(dlsym(lib, p[1]) orelse return null));
    }
    file_api = a;
    return a;
}

fn render(ctx: ?*anyopaque, _: *u32, ts: *const TimeStamp, _: u32, frames: u32, data: ?*BufferList) callconv(.c) OSStatus {
    const d: *Device = @ptrCast(@alignCast(ctx.?));
    const list = data orelse return 0;
    if (list.count != 1 or list.buffers[0].data == null or list.buffers[0].bytes < frames * 8) {
        _ = d.late.fetchAdd(1, .monotonic);
        return 0;
    }
    const out: [*]f32 = @ptrCast(@alignCast(list.buffers[0].data.?));
    const host_ns = ts.host_time * timebase.numer / timebase.denom;
    d.stream.render(d.stream.engine, out[0 .. @as(usize, frames) * 2], host_ns);
    _ = d.written.fetchAdd(frames, .monotonic);
    return 0;
}

/// Opens the default output with a buffer of about `latency_ms`, and
/// starts it. `error.Unavailable` when the system has no output, or on
/// another system.
pub fn open(gpa: std.mem.Allocator, stream: Stream, rate: u32, latency_ms: u32) Error!*Device {
    if (comptime !supported) return error.Unavailable;
    if (rate < 8_000 or rate > 192_000) return error.Unavailable;
    const a = load() orelse return error.Unavailable;
    const desc: ComponentDescription = .{
        .type = fourcc("auou"),
        .subtype = if (is_ios) fourcc("rioc") else fourcc("def "),
        .manufacturer = fourcc("appl"),
    };
    const comp = a.find_next(null, &desc) orelse return error.Unavailable;
    const d = try gpa.create(Device);
    d.* = .{ .gpa = gpa, .stream = stream };
    var unit: ?*anyopaque = null;
    if (a.instance_new(comp, &unit) != 0 or unit == null) {
        gpa.destroy(d);
        return error.Unavailable;
    }
    d.unit = unit;
    const u = unit.?;
    const fmt: StreamDescription = .{
        .sample_rate = @floatFromInt(rate),
        .format_id = fourcc("lpcm"),
        .format_flags = format_float_packed,
        .bytes_per_packet = 8,
        .frames_per_packet = 1,
        .bytes_per_frame = 8,
        .channels_per_frame = 2,
        .bits_per_channel = 32,
    };
    const cb: RenderCallback = .{ .proc = render, .ctx = d };
    // The buffer of the device: about the latency that the engine asks
    // for, at least 64 frames. On iOS the session sets it (stage 4).
    var want: u32 = @intCast(@max(64, @as(u64, rate) * @max(latency_ms, 3) / 1000));
    var ok = a.set_property(u, prop_stream_format, scope_input, 0, &fmt, @sizeOf(StreamDescription)) == 0 and
        a.set_property(u, prop_set_render_callback, scope_input, 0, &cb, @sizeOf(RenderCallback)) == 0;
    if (ok and !is_ios) _ = a.set_property(u, prop_buffer_frames, scope_global, 0, &want, 4);
    ok = ok and a.initialize(u) == 0;
    if (!ok) {
        _ = a.dispose(u);
        gpa.destroy(d);
        return error.Unavailable;
    }
    var size: u32 = 4;
    if (is_ios or a.get_property(u, prop_buffer_frames, scope_global, 0, &want, &size) != 0) {
        size = 4;
        _ = a.get_property(u, prop_max_frames, scope_global, 0, &want, &size);
    }
    var unit_latency: f64 = 0;
    size = 8;
    _ = a.get_property(u, prop_latency, scope_global, 0, &unit_latency, &size);
    const buffer_ms = @as(f64, @floatFromInt(want)) * 1000 / @as(f64, @floatFromInt(rate));
    d.info = .{ .rate = rate, .buffer = want, .latency_ms = @intFromFloat(@ceil(buffer_ms + unit_latency * 1000)) };
    if (a.start(u) != 0) {
        _ = a.uninitialize(u);
        _ = a.dispose(u);
        gpa.destroy(d);
        return error.Unavailable;
    }
    listenOverload(d, a, u);
    return d;
}

/// Stops the output for a while: the callback runs no more until
/// `resume`.
pub fn pause(d: *Device) void {
    if (comptime !supported) return;
    if (d.unit) |u| _ = api.?.stop(u);
}

/// Starts the output of `pause` again. False when CoreAudio refuses.
pub fn @"resume"(d: *Device) bool {
    if (comptime !supported) return false;
    const u = d.unit orelse return false;
    return api.?.start(u) == 0;
}

// ---- The audio session of iOS ----

/// A category of AVAudioSession and its options.
pub const Session = struct {
    /// The name of the constant of AVFAudio for the category.
    category: [:0]const u8,
    options: u64,
};

/// AVAudioSessionCategoryOptions: AllowBluetooth (the headset of HFP,
/// for its microphone), DefaultToSpeaker, and AllowBluetoothA2DP.
const allow_bluetooth: u64 = 0x4;
const default_to_speaker: u64 = 0x8;
const allow_bluetooth_a2dp: u64 = 0x20;

/// The session for the output of `want`, and the input when `input` is
/// open. An open input needs PlayAndRecord whatever the category; there
/// the output goes to the speaker, not the receiver.
pub fn sessionFor(want: device.AudioCategory, input: bool) Session {
    if (input or want == .playandrecord) return .{
        .category = "AVAudioSessionCategoryPlayAndRecord",
        .options = default_to_speaker | allow_bluetooth | allow_bluetooth_a2dp,
    };
    return switch (want) {
        .playback, .alarm => .{ .category = "AVAudioSessionCategoryPlayback", .options = 0 },
        .ambient => .{ .category = "AVAudioSessionCategoryAmbient", .options = 0 },
        .playandrecord => unreachable,
    };
}

/// Sets the category of the shared AVAudioSession, through the
/// Objective-C runtime, and makes the session active. False when the
/// runtime refuses. Does nothing off iOS.
pub fn setSession(s: Session) bool {
    if (comptime !is_ios) return true;
    const objc = dlopen("/usr/lib/libobjc.A.dylib", 1) orelse return false;
    const av = dlopen("/System/Library/Frameworks/AVFAudio.framework/AVFAudio", 1) orelse return false;
    const getClass: *const fn ([*:0]const u8) callconv(.c) ?*anyopaque = @ptrCast(@alignCast(dlsym(objc, "objc_getClass") orelse return false));
    const sel: *const fn ([*:0]const u8) callconv(.c) ?*anyopaque = @ptrCast(@alignCast(dlsym(objc, "sel_registerName") orelse return false));
    const send = dlsym(objc, "objc_msgSend") orelse return false;
    const category: *const ?*anyopaque = @ptrCast(@alignCast(dlsym(av, s.category.ptr) orelse return false));
    const cls = getClass("AVAudioSession") orelse return false;
    const shared: *const fn (?*anyopaque, ?*anyopaque) callconv(.c) ?*anyopaque = @ptrCast(@alignCast(send));
    const session = shared(cls, sel("sharedInstance")) orelse return false;
    const set: *const fn (?*anyopaque, ?*anyopaque, ?*anyopaque, u64, ?*anyopaque) callconv(.c) u8 = @ptrCast(@alignCast(send));
    if (set(session, sel("setCategory:withOptions:error:"), category.*, s.options, null) == 0) return false;
    const active: *const fn (?*anyopaque, ?*anyopaque, u8, ?*anyopaque) callconv(.c) u8 = @ptrCast(@alignCast(send));
    return active(session, sel("setActive:error:"), 1, null) != 0;
}

/// The sound output of the host table of an interpreter for
/// `ztcl::audio configure -device default`: `fill` sets `audio_open`,
/// `audio_close`, `audio_pause`, `audio_resume`, and `audio_category`, with one device at a
/// time, and `audio_decode` with `decode`. Another system keeps the table as it is.
pub const HostOutput = struct {
    gpa: std.mem.Allocator,
    dev: ?*Device = null,
    /// The input of `ztcl::audio listen` (`coreaudio_in.zig`).
    mic: ?*coreaudio_in.Capture = null,
    /// The category of `ztcl::audio configure -category`.
    category: device.AudioCategory = .playback,
    /// The events of the session and of the lock screen of iOS, while
    /// the output plays.
    events: session_events.Events = .{},

    pub fn fill(o: *HostOutput, host: *device.Host) void {
        if (comptime !supported) return;
        host.ctx = o;
        host.audio_open = hostOpen;
        host.audio_close = hostClose;
        host.audio_late = hostLate;
        host.audio_pause = hostPause;
        host.audio_resume = hostResume;
        host.mic_open = micOpen;
        host.mic_close = micClose;
        host.mic_inputs = micInputs;
        host.audio_decode = hostDecode;
        host.audio_category = hostCategory;
        if (is_ios) host.audio_nowplaying = hostNowPlaying;
    }

    fn hostNowPlaying(_: ?*anyopaque, info: *const device.NowPlaying) bool {
        return session_events.nowPlaying(info);
    }

    /// Sets the session for the output and the input that are open now.
    fn session(o: *HostOutput) void {
        _ = setSession(sessionFor(o.category, o.mic != null));
    }

    fn hostCategory(ctx: ?*anyopaque, c: device.AudioCategory) void {
        const o = of(ctx);
        o.category = c;
        if (o.dev != null) o.session();
    }

    fn hostDecode(_: ?*anyopaque, gpa: std.mem.Allocator, bytes: []const u8, rate: u32, max_frames: u64) device.DecodeError![]f32 {
        return decode(gpa, bytes, rate, max_frames);
    }

    fn micOpen(ctx: ?*anyopaque, ring: *device.MicRing, rate: u32, name: ?[]const u8) u32 {
        const o = of(ctx);
        if (o.mic) |c| coreaudio_in.close(c);
        o.mic = coreaudio_in.open(o.gpa, ring, rate, name);
        return if (o.mic) |c| c.rate else 0;
    }

    fn micClose(ctx: ?*anyopaque) void {
        const o = of(ctx);
        if (o.mic) |c| coreaudio_in.close(c);
        o.mic = null;
        // The output goes on in its own category.
        if (o.dev != null) o.session();
    }

    fn micInputs(_: ?*anyopaque, gpa: std.mem.Allocator, out: *std.ArrayList(u8)) bool {
        return coreaudio_in.inputs(gpa, out);
    }

    fn of(ctx: ?*anyopaque) *HostOutput {
        return @ptrCast(@alignCast(ctx.?));
    }

    fn hostOpen(ctx: ?*anyopaque, stream: *const device.AudioStream, rate: u32, latency_ms: u32) ?device.AudioInfo {
        const o = of(ctx);
        o.events.stop();
        if (o.dev) |d| close(d);
        o.dev = null;
        // A session that the runtime refuses still plays, in the category
        // that the app has.
        o.session();
        const s: Stream = .{ .engine = @constCast(stream), .render = hostRender };
        const d = open(o.gpa, s, rate, latency_ms) catch return null;
        o.dev = d;
        o.events.start(stream);
        return .{ .rate = d.info.rate, .buffer = d.info.buffer, .latency_ms = d.info.latency_ms };
    }

    fn hostClose(ctx: ?*anyopaque) void {
        const o = of(ctx);
        o.events.stop();
        if (o.dev) |d| close(d);
        o.dev = null;
    }

    fn hostLate(ctx: ?*anyopaque) u32 {
        const d = of(ctx).dev orelse return 0;
        return d.late.load(.monotonic);
    }

    fn hostPause(ctx: ?*anyopaque) void {
        if (of(ctx).dev) |d| pause(d);
    }

    fn hostResume(ctx: ?*anyopaque) bool {
        const o = of(ctx);
        const d = o.dev orelse return false;
        // After an interruption iOS needs the session active again.
        o.session();
        return @"resume"(d);
    }

    fn hostRender(p: *anyopaque, out: []f32, host_ns: u64) void {
        const st: *const device.AudioStream = @ptrCast(@alignCast(p));
        st.render(st.engine, out, host_ns);
    }
};

// ---- The decoder of the host ----

/// `kExtAudioFileProperty_FileDataFormat`, `_ClientDataFormat`, and
/// `_FileLengthFrames`.
const prop_file_format = fourcc("ffmt");
const prop_client_format = fourcc("cfmt");
const prop_length_frames = fourcc("#frm");

/// The bytes of a file in memory, for the callbacks of `AudioFile`.
const Memory = struct {
    bytes: []const u8,

    fn readAt(ctx: ?*anyopaque, pos: i64, count: u32, buf: ?*anyopaque, got: *u32) callconv(.c) OSStatus {
        const m: *const Memory = @ptrCast(@alignCast(ctx.?));
        got.* = 0;
        if (pos < 0) return -40; // posErr
        if (pos >= m.bytes.len) return -39; // eofErr
        const start: usize = @intCast(pos);
        const n = @min(count, m.bytes.len - start);
        const dst: [*]u8 = @ptrCast(buf.?);
        @memcpy(dst[0..n], m.bytes[start..][0..n]);
        got.* = @intCast(n);
        return 0;
    }

    fn size(ctx: ?*anyopaque) callconv(.c) i64 {
        const m: *const Memory = @ptrCast(@alignCast(ctx.?));
        return @intCast(m.bytes.len);
    }
};

/// The type of file that the first bytes name, as a hint for
/// `AudioFile`: a raw MP3 or ADTS stream has no header that it finds by
/// itself. 0 lets `AudioFile` look.
fn typeHint(b: []const u8) u32 {
    if (b.len >= 3 and std.mem.eql(u8, b[0..3], "ID3")) return fourcc("MPG3");
    if (b.len >= 2 and b[0] == 0xff and b[1] & 0xf6 == 0xf0) return fourcc("adts");
    if (b.len >= 2 and b[0] == 0xff and b[1] & 0xe0 == 0xe0) return fourcc("MPG3");
    return 0;
}

/// Decodes an audio file in memory to interleaved stereo f32 at `rate`,
/// in memory of `gpa`. `error.BadFormat` when the system has no decoder
/// for the bytes, and `error.TooLong` past `max_frames` frames.
pub fn decode(gpa: std.mem.Allocator, bytes: []const u8, rate: u32, max_frames: u64) device.DecodeError![]f32 {
    if (comptime !supported) return error.BadFormat;
    if (rate < 8_000 or rate > 192_000 or bytes.len == 0) return error.BadFormat;
    const a = loadFile() orelse return error.BadFormat;
    var mem: Memory = .{ .bytes = bytes };
    var file: ?*anyopaque = null;
    if (a.open(&mem, Memory.readAt, null, Memory.size, null, typeHint(bytes), &file) != 0 or file == null) return error.BadFormat;
    defer _ = a.close(file.?);
    var ext: ?*anyopaque = null;
    if (a.wrap(file.?, 0, &ext) != 0 or ext == null) return error.BadFormat;
    defer _ = a.dispose(ext.?);
    const x = ext.?;
    var src: StreamDescription = undefined;
    var size: u32 = @sizeOf(StreamDescription);
    if (a.get_property(x, prop_file_format, &size, &src) != 0 or src.sample_rate <= 0) return error.BadFormat;
    const client: StreamDescription = .{
        .sample_rate = @floatFromInt(rate),
        .format_id = fourcc("lpcm"),
        .format_flags = format_float_packed,
        .bytes_per_packet = 8,
        .frames_per_packet = 1,
        .bytes_per_frame = 8,
        .channels_per_frame = 2,
        .bits_per_channel = 32,
    };
    if (a.set_property(x, prop_client_format, @sizeOf(StreamDescription), &client) != 0) return error.BadFormat;
    // The length is a guess for some formats, so the buffer grows as
    // the frames come; the guess sets its first size.
    var length: i64 = 0;
    size = 8;
    _ = a.get_property(x, prop_length_frames, &size, &length);
    const guess: f64 = @as(f64, @floatFromInt(@max(length, 0))) * @as(f64, @floatFromInt(rate)) / src.sample_rate;
    if (guess > @as(f64, @floatFromInt(max_frames))) return error.TooLong;
    var out: std.ArrayList(f32) = .empty;
    errdefer out.deinit(gpa);
    try out.ensureTotalCapacity(gpa, @as(usize, @intFromFloat(guess)) * 2 + 8192);
    while (true) {
        if (out.unusedCapacitySlice().len < 8192) try out.ensureUnusedCapacity(gpa, @max(8192, out.items.len / 2));
        const room = out.unusedCapacitySlice();
        var frames: u32 = @intCast(@min(room.len / 2, 1 << 20));
        var list: BufferList = .{ .count = 1, .buffers = .{.{ .channels = 2, .bytes = frames * 8, .data = room.ptr }} };
        if (a.read(x, &frames, &list) != 0) return error.BadFormat;
        if (frames == 0) break;
        out.items.len += @as(usize, frames) * 2;
        if (out.items.len / 2 > max_frames) return error.TooLong;
    }
    if (out.items.len == 0) return error.BadFormat;
    return out.toOwnedSlice(gpa);
}

/// Stops the device and frees `d`. After `close` the callback runs no more.
pub fn close(d: *Device) void {
    if (comptime !supported) return;
    const a = api.?;
    if (d.hal != 0) {
        const addr = overloadAddress();
        _ = object_api.?.remove(d.hal, &addr, onOverload, d);
    }
    if (d.unit) |u| {
        _ = a.stop(u);
        _ = a.uninitialize(u);
        _ = a.dispose(u);
    }
    d.gpa.destroy(d);
}

test "the CoreAudio device renders silence on the default output" {
    if (comptime !supported) return error.SkipZigTest;
    const Count = struct {
        calls: std.atomic.Value(u32) = .init(0),
        frames: std.atomic.Value(u64) = .init(0),
        last_ns: std.atomic.Value(u64) = .init(0),
        back: std.atomic.Value(u32) = .init(0),

        fn render(p: *anyopaque, out: []f32, host_ns: u64) void {
            const c: *@This() = @ptrCast(@alignCast(p));
            @memset(out, 0);
            _ = c.calls.fetchAdd(1, .monotonic);
            _ = c.frames.fetchAdd(out.len / 2, .monotonic);
            if (host_ns < c.last_ns.load(.monotonic)) _ = c.back.fetchAdd(1, .monotonic);
            c.last_ns.store(host_ns, .monotonic);
        }
    };
    for (1..4) |run| {
        var c: Count = .{};
        // A machine with no output, such as a server of CI, skips the test.
        const d = open(std.testing.allocator, .{ .engine = &c, .render = Count.render }, 48_000, 20) catch |e| switch (e) {
            error.Unavailable => return error.SkipZigTest,
            else => return e,
        };
        const info = d.info;
        var ts: std.c.timespec = .{ .sec = 0, .nsec = 300 * std.time.ns_per_ms };
        _ = std.c.nanosleep(&ts, null);
        const late = d.late.load(.monotonic);
        // On macOS the overload of the HAL device counts in `late` too.
        const hal = d.hal;
        close(d);
        if (!is_ios) try std.testing.expect(hal != 0);
        // A shared computer of CI can come late with a buffer through no fault
        // of ours, so one of three runs has to be in time. An Intel Mac of
        // GitHub came late in all three: then the rest still holds, and only
        // the time skips.
        if (late != 0 and run < 3) continue;
        try std.testing.expectEqual(@as(u32, 48_000), info.rate);
        try std.testing.expect(info.buffer > 0 and info.latency_ms > 0);
        // 300 ms of frames, with room for the first buffer and the time of the
        // start and the stop.
        const frames = c.frames.load(.monotonic);
        try std.testing.expect(c.calls.load(.monotonic) >= 5);
        try std.testing.expect(frames >= 48_000 * 2 / 10);
        try std.testing.expect(frames <= 48_000 * 5 / 10 + info.buffer);
        // The host time of each buffer comes after the one before.
        try std.testing.expectEqual(@as(u32, 0), c.back.load(.monotonic));
        if (late != 0) return error.SkipZigTest;
        break;
    }
}

test "HostOutput opens, pauses, resumes, and closes the default output" {
    if (comptime !supported) return error.SkipZigTest;
    const Count = struct {
        frames: std.atomic.Value(u64) = .init(0),
        fn render(p: *anyopaque, out: []f32, _: u64) void {
            const c: *@This() = @ptrCast(@alignCast(p));
            @memset(out, 0);
            _ = c.frames.fetchAdd(out.len / 2, .monotonic);
        }
        fn wait(ms: u64) void {
            var ts: std.c.timespec = .{ .sec = 0, .nsec = @intCast(ms * std.time.ns_per_ms) };
            _ = std.c.nanosleep(&ts, null);
        }
    };
    var c: Count = .{};
    var sink: device.Sink = undefined;
    const stream: device.AudioStream = .{ .engine = &c, .render = Count.render, .sink = &sink };
    var o: HostOutput = .{ .gpa = std.testing.allocator };
    var host: device.Host = .{};
    o.fill(&host);
    // A machine with no output, such as a server of CI, skips the test.
    const info = host.audio_open.?(host.ctx, &stream, 48_000, 20) orelse return error.SkipZigTest;
    defer host.audio_close.?(host.ctx);
    try std.testing.expectEqual(@as(u32, 48_000), info.rate);
    Count.wait(200);
    try std.testing.expect(c.frames.load(.monotonic) > 0);
    host.audio_pause.?(host.ctx);
    Count.wait(50);
    const paused = c.frames.load(.monotonic);
    Count.wait(150);
    try std.testing.expectEqual(paused, c.frames.load(.monotonic));
    try std.testing.expect(host.audio_resume.?(host.ctx));
    Count.wait(200);
    try std.testing.expect(c.frames.load(.monotonic) > paused);
}

test "decode reads CAF and AAC in memory, resampled to stereo at the rate of the engine" {
    if (comptime !supported) return error.SkipZigTest;
    if (comptime is_ios) return error.SkipZigTest;
    const ta = std.testing.allocator;
    // One second of a mono 440 Hz sine at 44.1 kHz, as WAV; afconvert
    // makes the CAF and the AAC of it.
    const sound = @import("sound.zig");
    var samples: [44100]i16 = undefined;
    for (&samples, 0..) |*x, i| x.* = @intFromFloat(@sin(@as(f64, @floatFromInt(i)) * 2 * std.math.pi * 440 / 44100) * 16000);
    const wav = try sound.wavBytes(ta, 44100, 1, &samples);
    defer ta.free(wav);
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = std.testing.io;
    try tmp.dir.writeFile(io, .{ .sub_path = "in.wav", .data = wav });
    const Conv = struct { name: []const u8, format: []const u8, data: []const u8 };
    for ([_]Conv{
        .{ .name = "out.caf", .format = "caff", .data = "LEI16" },
        .{ .name = "out.m4a", .format = "m4af", .data = "aac" },
    }) |c| {
        // A system with no afconvert skips the test.
        const r = std.process.run(ta, io, .{
            .argv = &.{ "/usr/bin/afconvert", "-f", c.format, "-d", c.data, "in.wav", c.name },
            .cwd = .{ .dir = tmp.dir },
        }) catch return error.SkipZigTest;
        ta.free(r.stdout);
        ta.free(r.stderr);
        if (r.term != .exited or r.term.exited != 0) return error.SkipZigTest;
        const bytes = try tmp.dir.readFileAlloc(io, c.name, ta, .limited(1 << 20));
        defer ta.free(bytes);
        const pcm = try decode(ta, bytes, 48_000, 48_000 * 60);
        defer ta.free(pcm);
        // About one second at 48 kHz: AAC adds a little at its ends.
        const frames = pcm.len / 2;
        try std.testing.expect(frames >= 47_000 and frames <= 50_000);
        // Both sides have the mono channel, at about its level.
        var peak: f32 = 0;
        for (0..frames) |i| {
            try std.testing.expectApproxEqAbs(pcm[i * 2], pcm[i * 2 + 1], 1e-6);
            peak = @max(peak, @abs(pcm[i * 2]));
        }
        try std.testing.expect(peak > 0.4 and peak < 0.6);
        try std.testing.expectError(error.TooLong, decode(ta, bytes, 48_000, 1000));
    }
    try std.testing.expectError(error.BadFormat, decode(ta, "not a sound", 48_000, 48_000));
}

test "coreaudio: the category of the session of iOS for the output and the input (#2096)" {
    const pr = "AVAudioSessionCategoryPlayAndRecord";
    try std.testing.expectEqualStrings("AVAudioSessionCategoryPlayback", sessionFor(.playback, false).category);
    try std.testing.expectEqual(@as(u64, 0), sessionFor(.playback, false).options);
    try std.testing.expectEqualStrings("AVAudioSessionCategoryAmbient", sessionFor(.ambient, false).category);
    // An alarm plays in Silent mode and with the screen locked (#2668).
    try std.testing.expectEqualStrings("AVAudioSessionCategoryPlayback", sessionFor(.alarm, false).category);
    try std.testing.expectEqualStrings(pr, sessionFor(.playandrecord, false).category);
    // An open input keeps PlayAndRecord, with the output on the speaker
    // and on Bluetooth.
    for ([_]device.AudioCategory{ .playback, .ambient, .playandrecord, .alarm }) |c| {
        const s = sessionFor(c, true);
        try std.testing.expectEqualStrings(pr, s.category);
        try std.testing.expect(s.options & default_to_speaker != 0 and s.options & allow_bluetooth_a2dp != 0);
    }
}
