//! The sound device of Windows for the audio engine
//! (docs/dev/audio-engine.md, section 8): WASAPI in shared mode, driven
//! by an event.
//!
//! `open` starts a thread of its own. The thread opens the default output
//! of the console role, or the active render endpoint whose name or id
//! is `name`, and sets interleaved stereo f32 at the rate of the engine, with `AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM`, so Windows
//! converts the frames to the format of the device. At each event of the
//! device, the thread fills the free part of the buffer with
//! `Stream.render`. The thread runs in the class "Pro Audio" of the
//! multimedia class scheduler when `avrt.dll` is there.
//!
//! The host time of a buffer is the time of the performance counter, in
//! nanoseconds, at which its first frame plays: the time of the position
//! of `IAudioClock`, plus the frames that the device has not played yet.
//!
//! A device that goes away (a headset unplugged): the thread opens the
//! new default output, or the endpoint of `name` again when it is still
//! there, and calls `Stream.changed`. With no output left, the thread
//! ends and sets `lost`. The rest of the engine keeps its
//! state, so a new `open` starts again on the new default output.
//!
//! `HostOutput` gives the device to the host table of the interpreter
//! (`device.Host.audio_open`, `audio_close`, and `audio_name`, section
//! 9), and the sound
//! input of `wasapi_in.zig` (`mic_open`, `mic_close`, and `mic_inputs`).

const std = @import("std");
const builtin = @import("builtin");
const device = @import("../device.zig");
const wasapi_in = @import("wasapi_in.zig");

pub const supported = builtin.os.tag == .windows;

/// The engine for the thread of the device: `render` fills `out`,
/// interleaved stereo, and gets the host time of the first frame. It
/// runs on the thread of the device, so it allocates no memory and waits
/// on no lock.
pub const Stream = struct {
    engine: *anyopaque,
    render: *const fn (engine: *anyopaque, out: []f32, host_ns: u64) void,
    /// Called on the thread of the device after the output went away:
    /// `info` is the new output, or null when no output is left.
    changed: ?*const fn (engine: *anyopaque, info: ?Info) void = null,
};

/// The rate in Hz, the size of the buffer of the device in frames, and
/// the latency in milliseconds: the latency of the stream and one buffer.
pub const Info = struct { rate: u32, buffer: u32, latency_ms: u32 };

pub const Error = error{ Unavailable, OutOfMemory };

pub const Device = struct {
    gpa: std.mem.Allocator,
    stream: Stream,
    /// The endpoint to open, or empty for the default output.
    name: []u8,
    rate: u32,
    want_ms: u32,
    info: Info = .{ .rate = 0, .buffer = 0, .latency_ms = 0 },
    thread: std.Thread = undefined,
    ready: Handle,
    quit: Handle,
    /// Set by `pause` and `resume`: the thread reads `paused` again.
    wake: Handle,
    /// True from `pause` to `resume`: the stream of the device is stopped,
    /// and `render` runs no more.
    paused: std.atomic.Value(bool) = .init(false),
    ok: bool = false,
    /// True after the device went away. The thread has ended then.
    lost: std.atomic.Value(bool) = .init(false),
    /// The frames given to the device.
    written: std.atomic.Value(u64) = .init(0),
    /// The wakes that found the queue of the device empty: the sound had
    /// a gap there.
    late: std.atomic.Value(u32) = .init(0),
};

/// Opens the output `name` (null for the default) with a buffer of about
/// `latency_ms`, and starts the thread of the device. `name` is the name
/// of the endpoint in the Sound settings of Windows, or its id.
/// `error.Unavailable` when the system has no such output, or on
/// another system.
pub fn open(gpa: std.mem.Allocator, name: ?[]const u8, stream: Stream, rate: u32, latency_ms: u32) Error!*Device {
    if (comptime !supported) return error.Unavailable;
    if (rate < 8_000 or rate > 192_000) return error.Unavailable;
    const ready = CreateEventW(null, 1, 0, null) orelse return error.Unavailable;
    const quit = CreateEventW(null, 1, 0, null) orelse {
        _ = CloseHandle(ready);
        return error.Unavailable;
    };
    const wake = CreateEventW(null, 0, 0, null) orelse {
        _ = CloseHandle(ready);
        _ = CloseHandle(quit);
        return error.Unavailable;
    };
    const d = gpa.create(Device) catch |e| {
        _ = CloseHandle(ready);
        _ = CloseHandle(quit);
        _ = CloseHandle(wake);
        return e;
    };
    d.* = .{ .gpa = gpa, .stream = stream, .name = &.{}, .rate = rate, .want_ms = @max(latency_ms, 3), .ready = ready, .quit = quit, .wake = wake };
    d.name = gpa.dupe(u8, name orelse "") catch |e| {
        free(d);
        return e;
    };
    d.thread = std.Thread.spawn(.{}, run, .{d}) catch {
        free(d);
        return error.Unavailable;
    };
    _ = WaitForSingleObject(ready, infinite);
    if (!d.ok) {
        d.thread.join();
        free(d);
        return error.Unavailable;
    }
    return d;
}

/// Stops the stream of the device and keeps it: `render` runs no more
/// until `resume`.
pub fn pause(d: *Device) void {
    if (comptime !supported) return;
    d.paused.store(true, .release);
    _ = SetEvent(d.wake);
}

/// Starts the stream of `pause` again. False when the device is lost.
pub fn @"resume"(d: *Device) bool {
    if (comptime !supported) return false;
    if (d.lost.load(.acquire)) return false;
    d.paused.store(false, .release);
    _ = SetEvent(d.wake);
    return true;
}

/// Stops the device, ends its thread, and frees `d`.
pub fn close(d: *Device) void {
    if (comptime !supported) return;
    _ = SetEvent(d.quit);
    d.thread.join();
    free(d);
}

fn free(d: *Device) void {
    _ = CloseHandle(d.ready);
    _ = CloseHandle(d.quit);
    _ = CloseHandle(d.wake);
    d.gpa.free(d.name);
    d.gpa.destroy(d);
}

// ---- The thread of the device ----

const Session = struct {
    enumerator: ?*Enumerator = null,
    device: ?*MMDevice = null,
    client: ?*AudioClient = null,
    render: ?*RenderClient = null,
    clock: ?*AudioClock = null,
    event: Handle = null,
    clock_hz: u64 = 0,

    fn release(s: *Session) void {
        if (s.clock) |p| _ = p.vt.base.release(p);
        if (s.render) |p| _ = p.vt.base.release(p);
        if (s.client) |p| _ = p.vt.base.release(p);
        if (s.device) |p| _ = p.vt.base.release(p);
        if (s.enumerator) |p| _ = p.vt.base.release(p);
        if (s.event) |h| _ = CloseHandle(h);
    }
};

fn run(d: *Device) void {
    const co = CoInitializeEx(null, coinit_multithreaded);
    defer if (co >= 0) CoUninitialize();
    var s: Session = .{};
    defer s.release();
    if (co < 0 or !start(d, &s)) {
        _ = SetEvent(d.ready);
        return;
    }
    proAudio();
    d.ok = true;
    _ = SetEvent(d.ready);
    while (true) {
        const handles = [3]Handle{ s.event, d.quit, d.wake };
        const r = WaitForMultipleObjects(3, &handles, 0, 2_000);
        if (r == wait_object_0 + 1) break;
        if (r == wait_object_0 + 2) {
            if (!d.paused.load(.acquire)) continue;
            if (!held(d, &s)) break;
            continue;
        }
        // With no event for 2 seconds the device stalled. The next fill
        // checks whether it went away.
        if (fill(d, &s)) continue;
        // The output went away: the new default output, or the same
        // named output, if there is one.
        if (s.client) |c| _ = c.vt.stop(c);
        s.release();
        s = .{};
        const again = start(d, &s);
        if (d.stream.changed) |f| f(d.stream.engine, if (again) d.info else null);
        if (!again) {
            d.lost.store(true, .release);
            break;
        }
    }
    if (s.client) |c| _ = c.vt.stop(c);
}

/// The sound output of the host table: `fill` sets `audio_open`,
/// `audio_close`, `audio_pause`, `audio_resume`, and `audio_name` of
/// `host` to the outputs of Windows. One output plays at a time, as the
/// engine opens one.
pub const HostOutput = struct {
    gpa: std.mem.Allocator,
    dev: ?*Device = null,
    /// The endpoint of the next `audio_open`. Empty for the default.
    name: [max_name]u8 = undefined,
    name_len: usize = 0,
    /// The input of `ztcl::audio listen` (`wasapi_in.zig`).
    mic: ?*wasapi_in.Capture = null,

    pub fn fill(o: *HostOutput, host: *device.Host) void {
        if (comptime !supported) return;
        host.ctx = o;
        host.audio_open = hostOpen;
        host.audio_close = hostClose;
        host.audio_late = hostLate;
        host.audio_pause = hostPause;
        host.audio_resume = hostResume;
        host.audio_name = hostName;
        host.mic_open = micOpen;
        host.mic_close = micClose;
        host.mic_inputs = micInputs;
    }
};

fn micOpen(ctx: ?*anyopaque, ring: *device.MicRing, rate: u32, name: ?[]const u8) u32 {
    const o: *HostOutput = @ptrCast(@alignCast(ctx.?));
    if (o.mic) |c| wasapi_in.close(c);
    o.mic = wasapi_in.open(o.gpa, ring, rate, name);
    return if (o.mic) |c| c.rate else 0;
}

fn micClose(ctx: ?*anyopaque) void {
    const o: *HostOutput = @ptrCast(@alignCast(ctx.?));
    if (o.mic) |c| wasapi_in.close(c);
    o.mic = null;
}

fn micInputs(_: ?*anyopaque, gpa: std.mem.Allocator, out: *std.ArrayList(u8)) bool {
    return wasapi_in.inputs(gpa, out);
}

fn hostOpen(ctx: ?*anyopaque, stream: *const device.AudioStream, rate: u32, latency_ms: u32) ?device.AudioInfo {
    const o: *HostOutput = @ptrCast(@alignCast(ctx.?));
    if (o.dev) |d| close(d);
    o.dev = null;
    const name: ?[]const u8 = if (o.name_len == 0) null else o.name[0..o.name_len];
    const d = open(o.gpa, name, .{ .engine = @constCast(stream), .render = hostRender, .changed = hostChanged }, rate, latency_ms) catch return null;
    o.dev = d;
    return .{ .rate = d.info.rate, .buffer = d.info.buffer, .latency_ms = d.info.latency_ms };
}

fn hostClose(ctx: ?*anyopaque) void {
    const o: *HostOutput = @ptrCast(@alignCast(ctx.?));
    if (o.dev) |d| close(d);
    o.dev = null;
}

fn hostLate(ctx: ?*anyopaque) u32 {
    const o: *HostOutput = @ptrCast(@alignCast(ctx.?));
    const d = o.dev orelse return 0;
    return d.late.load(.monotonic);
}

fn hostPause(ctx: ?*anyopaque) void {
    const o: *HostOutput = @ptrCast(@alignCast(ctx.?));
    if (o.dev) |d| pause(d);
}

fn hostResume(ctx: ?*anyopaque) bool {
    const o: *HostOutput = @ptrCast(@alignCast(ctx.?));
    const d = o.dev orelse return false;
    return @"resume"(d);
}

/// The longest name of `audio_name`, in bytes. The id of an endpoint has
/// about 55, and a name of the Sound settings fewer.
const max_name = 256;

/// Sets the endpoint of the next `audio_open`: null for the default.
/// False for a name that is too long or has a NUL byte.
fn hostName(ctx: ?*anyopaque, name: ?[]const u8) bool {
    const o: *HostOutput = @ptrCast(@alignCast(ctx.?));
    const n = name orelse "";
    if (n.len > max_name or std.mem.indexOfScalar(u8, n, 0) != null) return false;
    @memcpy(o.name[0..n.len], n);
    o.name_len = n.len;
    return true;
}

fn hostRender(p: *anyopaque, out: []f32, host_ns: u64) void {
    const st: *const device.AudioStream = @ptrCast(@alignCast(p));
    st.render(st.engine, out, host_ns);
}

/// A change of the output, as the event `{route other reason old lead L}`
/// of the engine. WASAPI gives no kind of output here, so it is `other`.
/// The engine pauses the output at this event, as at headphones out on
/// iOS, and `configure -device default` plays it again on the new output
/// (`configure -device NAME` on the same named output).
/// With no output left the lead is 0, and that `configure` fails.
fn hostChanged(p: *anyopaque, info: ?Info) void {
    const st: *const device.AudioStream = @ptrCast(@alignCast(p));
    st.event(.{ .route = .{ .output = .other, .reason = .old, .lead_ms = if (info) |i| i.latency_ms else 0 } });
}

fn start(d: *Device, s: *Session) bool {
    var out: ?*anyopaque = null;
    if (CoCreateInstance(&clsid_enumerator, null, clsctx_all, &iid_enumerator, &out) < 0) return false;
    s.enumerator = @ptrCast(@alignCast(out));
    const en = s.enumerator.?;
    const dev = wasapi_in.find(d.gpa, en, e_render, d.name) orelse return false;
    s.device = dev;
    out = null;
    if (dev.vt.activate(dev, &iid_client, clsctx_all, null, &out) < 0) return false;
    s.client = @ptrCast(@alignCast(out));
    const c = s.client.?;
    const fmt: WaveFormat = .{ .tag = wave_format_ieee_float, .channels = 2, .rate = d.rate, .bytes_per_sec = d.rate * 8, .block = 8, .bits = 32, .extra = 0 };
    const flags = streamflags_eventcallback | streamflags_autoconvertpcm | streamflags_src_default_quality;
    if (c.vt.initialize(c, sharemode_shared, flags, @as(i64, d.want_ms) * 10_000, 0, &fmt, null) < 0) return false;
    s.event = CreateEventW(null, 0, 0, null) orelse return false;
    if (c.vt.set_event_handle(c, s.event) < 0) return false;
    var size: u32 = 0;
    if (c.vt.get_buffer_size(c, &size) < 0 or size == 0) return false;
    var stream_latency: i64 = 0;
    if (c.vt.get_stream_latency(c, &stream_latency) < 0) stream_latency = 0;
    out = null;
    if (c.vt.get_service(c, &iid_render, &out) < 0) return false;
    s.render = @ptrCast(@alignCast(out));
    // The clock is optional: without it the host time comes from the
    // padding of the queue.
    out = null;
    if (c.vt.get_service(c, &iid_clock, &out) >= 0) {
        s.clock = @ptrCast(@alignCast(out));
        if (s.clock.?.vt.get_frequency(s.clock.?, &s.clock_hz) < 0) s.clock_hz = 0;
    }
    const buffer_ms: u32 = @intCast(@as(u64, size) * 1000 / d.rate);
    d.info = .{ .rate = d.rate, .buffer = size, .latency_ms = @as(u32, @intCast(@max(stream_latency, 0) / 10_000)) + buffer_ms };
    // The first buffer goes in before the start, so the first period has
    // the sound of the engine.
    if (!fill(d, s)) return false;
    return c.vt.start(c) >= 0;
}

/// Stops the stream while `paused` is true, then fills the buffer and
/// starts the stream again. False on `quit`.
fn held(d: *Device, s: *Session) bool {
    const c = s.client.?;
    _ = c.vt.stop(c);
    const handles = [2]Handle{ d.quit, d.wake };
    while (d.paused.load(.acquire)) {
        if (WaitForMultipleObjects(2, &handles, 0, infinite) == wait_object_0) return false;
    }
    // A full buffer of the engine goes in before the start, as at the
    // first start. A device that went away shows at the next fill.
    _ = fill(d, s);
    _ = c.vt.start(c);
    return true;
}

/// Fills the free part of the buffer of the device. False when the
/// device went away.
fn fill(d: *Device, s: *Session) bool {
    const c = s.client.?;
    var pad: u32 = 0;
    if (c.vt.get_current_padding(c, &pad) < 0) return false;
    const written = d.written.load(.monotonic);
    if (pad == 0 and written > d.info.buffer) _ = d.late.fetchAdd(1, .monotonic);
    const room = d.info.buffer -| pad;
    if (room == 0) return true;
    var data: ?[*]u8 = null;
    if (s.render.?.vt.get_buffer(s.render.?, room, &data) < 0) return false;
    const out: [*]f32 = @ptrCast(@alignCast(data.?));
    d.stream.render(d.stream.engine, out[0 .. @as(usize, room) * 2], hostNs(d, s, written, pad));
    if (s.render.?.vt.release_buffer(s.render.?, room, 0) < 0) return false;
    d.written.store(written + room, .monotonic);
    return true;
}

/// The time of the performance counter, in nanoseconds, at which the
/// frame `written` plays.
fn hostNs(d: *const Device, s: *const Session, written: u64, pad: u32) u64 {
    if (s.clock) |k| if (s.clock_hz > 0) {
        var pos: u64 = 0;
        var qpc: u64 = 0;
        if (k.vt.get_position(k, &pos, &qpc) >= 0 and qpc > 0) {
            // The clock and the frames are in different units: the
            // device time of each, in nanoseconds.
            const played: i128 = @divTrunc(@as(i128, pos) * std.time.ns_per_s, s.clock_hz);
            const given: i128 = @divTrunc(@as(i128, written) * std.time.ns_per_s, d.rate);
            const at: i128 = @as(i128, qpc) * 100 + given - played;
            return @intCast(@max(at, 0));
        }
    };
    const ahead: u64 = @as(u64, pad) * std.time.ns_per_s / d.rate;
    return nowNs() + ahead;
}

fn nowNs() u64 {
    var count: i64 = 0;
    var hz: i64 = 0;
    _ = QueryPerformanceCounter(&count);
    _ = QueryPerformanceFrequency(&hz);
    if (hz <= 0) return 0;
    return @intCast(@divTrunc(@as(i128, count) * std.time.ns_per_s, hz));
}

/// Puts the thread in the class "Pro Audio" of the multimedia class
/// scheduler, when `avrt.dll` is there.
fn proAudio() void {
    const lib = LoadLibraryExW(std.unicode.utf8ToUtf16LeStringLiteral("avrt.dll"), null, load_library_search_system32) orelse return;
    const f = GetProcAddress(lib, "AvSetMmThreadCharacteristicsW") orelse return;
    const set: *const fn (task: [*:0]const u16, index: *u32) callconv(.winapi) Handle = @ptrCast(@alignCast(f));
    var index: u32 = 0;
    _ = set(std.unicode.utf8ToUtf16LeStringLiteral("Pro Audio"), &index);
}

// ---- WASAPI and COM, from audioclient.h and mmdeviceapi.h ----

pub const Handle = ?*anyopaque;
pub const HResult = i32;

pub const Guid = extern struct {
    a: u32,
    b: u16,
    c: u16,
    d: [8]u8,

    pub fn parse(comptime s: []const u8) Guid {
        @setEvalBranchQuota(10_000);
        const hex = struct {
            fn n(comptime T: type, comptime t: []const u8) T {
                return std.fmt.parseInt(T, t, 16) catch unreachable;
            }
        }.n;
        var g: Guid = .{ .a = hex(u32, s[0..8]), .b = hex(u16, s[9..13]), .c = hex(u16, s[14..18]), .d = undefined };
        g.d[0] = hex(u8, s[19..21]);
        g.d[1] = hex(u8, s[21..23]);
        for (0..6) |i| g.d[2 + i] = hex(u8, s[24 + 2 * i ..][0..2]);
        return g;
    }
};

pub const clsid_enumerator = Guid.parse("BCDE0395-E52F-467C-8E3D-C4579291692E");
pub const iid_enumerator = Guid.parse("A95664D2-9614-4F35-A746-DE8DB63617E6");
pub const iid_client = Guid.parse("1CB9AD4C-DBFA-4C32-B178-C2F568A703B2");
const iid_render = Guid.parse("F294ACFC-3146-4483-A7BF-ADDCA7C260E2");
const iid_clock = Guid.parse("CD63314F-3FBA-4A1B-812C-EF96358728E7");

pub const clsctx_all: u32 = 0x17;
pub const coinit_multithreaded: u32 = 0;
pub const e_render: u32 = 0;
pub const e_console: u32 = 0;
pub const sharemode_shared: u32 = 0;
pub const streamflags_eventcallback: u32 = 0x0004_0000;
pub const streamflags_src_default_quality: u32 = 0x0800_0000;
pub const streamflags_autoconvertpcm: u32 = 0x8000_0000;
pub const wave_format_ieee_float: u16 = 3;
pub const infinite: u32 = 0xFFFF_FFFF;
pub const wait_object_0: u32 = 0;
const load_library_search_system32: u32 = 0x0000_0800;

/// WAVEFORMATEX.
pub const WaveFormat = extern struct {
    tag: u16,
    channels: u16,
    rate: u32,
    bytes_per_sec: u32,
    block: u16,
    bits: u16,
    extra: u16,
};

pub fn Object(comptime Vt: type) type {
    return extern struct { vt: *const Vt };
}

/// The slots of IUnknown.
pub fn Unknown(comptime Self: type) type {
    return extern struct {
        query: *const fn (self: *Self, iid: *const Guid, out: *?*anyopaque) callconv(.winapi) HResult,
        add_ref: *const fn (self: *Self) callconv(.winapi) u32,
        release: *const fn (self: *Self) callconv(.winapi) u32,
    };
}

pub const Enumerator = Object(EnumeratorVt);
const EnumeratorVt = extern struct {
    base: Unknown(Enumerator),
    enum_endpoints: *const fn (self: *Enumerator, flow: u32, mask: u32, out: *?*Collection) callconv(.winapi) HResult,
    default_endpoint: *const fn (self: *Enumerator, flow: u32, role: u32, out: *?*MMDevice) callconv(.winapi) HResult,
};

pub const MMDevice = Object(MMDeviceVt);
const MMDeviceVt = extern struct {
    base: Unknown(MMDevice),
    activate: *const fn (self: *MMDevice, iid: *const Guid, ctx: u32, params: ?*anyopaque, out: *?*anyopaque) callconv(.winapi) HResult,
    open_property_store: *const fn (self: *MMDevice, access: u32, out: *?*PropertyStore) callconv(.winapi) HResult,
    get_id: *const fn (self: *MMDevice, out: *?[*:0]u16) callconv(.winapi) HResult,
};

/// IMMDeviceCollection.
pub const Collection = Object(CollectionVt);
const CollectionVt = extern struct {
    base: Unknown(Collection),
    get_count: *const fn (self: *Collection, n: *u32) callconv(.winapi) HResult,
    item: *const fn (self: *Collection, i: u32, out: *?*MMDevice) callconv(.winapi) HResult,
};

/// IPropertyStore.
pub const PropertyStore = Object(PropertyStoreVt);
const PropertyStoreVt = extern struct {
    base: Unknown(PropertyStore),
    get_count: *const anyopaque,
    get_at: *const anyopaque,
    get_value: *const fn (self: *PropertyStore, key: *const PropertyKey, out: *PropVariant) callconv(.winapi) HResult,
};

/// PROPERTYKEY.
pub const PropertyKey = extern struct { fmtid: Guid, pid: u32 };

/// PROPVARIANT, with the one case that the inputs read: VT_LPWSTR.
pub const PropVariant = extern struct {
    vt: u16 = 0,
    reserved: [3]u16 = .{ 0, 0, 0 },
    value: extern union { wide: ?[*:0]u16, words: [2]u64 } = .{ .words = .{ 0, 0 } },
};

pub const AudioClient = Object(AudioClientVt);
const AudioClientVt = extern struct {
    base: Unknown(AudioClient),
    initialize: *const fn (self: *AudioClient, mode: u32, flags: u32, duration: i64, period: i64, format: *const WaveFormat, session: ?*const Guid) callconv(.winapi) HResult,
    get_buffer_size: *const fn (self: *AudioClient, frames: *u32) callconv(.winapi) HResult,
    get_stream_latency: *const fn (self: *AudioClient, latency: *i64) callconv(.winapi) HResult,
    get_current_padding: *const fn (self: *AudioClient, frames: *u32) callconv(.winapi) HResult,
    is_format_supported: *const anyopaque,
    get_mix_format: *const anyopaque,
    get_device_period: *const anyopaque,
    start: *const fn (self: *AudioClient) callconv(.winapi) HResult,
    stop: *const fn (self: *AudioClient) callconv(.winapi) HResult,
    reset: *const fn (self: *AudioClient) callconv(.winapi) HResult,
    set_event_handle: *const fn (self: *AudioClient, event: Handle) callconv(.winapi) HResult,
    get_service: *const fn (self: *AudioClient, iid: *const Guid, out: *?*anyopaque) callconv(.winapi) HResult,
};

const RenderClient = Object(RenderClientVt);
const RenderClientVt = extern struct {
    base: Unknown(RenderClient),
    get_buffer: *const fn (self: *RenderClient, frames: u32, data: *?[*]u8) callconv(.winapi) HResult,
    release_buffer: *const fn (self: *RenderClient, frames: u32, flags: u32) callconv(.winapi) HResult,
};

const AudioClock = Object(AudioClockVt);
const AudioClockVt = extern struct {
    base: Unknown(AudioClock),
    get_frequency: *const fn (self: *AudioClock, hz: *u64) callconv(.winapi) HResult,
    get_position: *const fn (self: *AudioClock, pos: *u64, qpc: ?*u64) callconv(.winapi) HResult,
};

pub extern "ole32" fn CoInitializeEx(reserved: ?*anyopaque, flags: u32) callconv(.winapi) HResult;
pub extern "ole32" fn CoUninitialize() callconv(.winapi) void;
pub extern "ole32" fn CoCreateInstance(clsid: *const Guid, outer: ?*anyopaque, ctx: u32, iid: *const Guid, out: *?*anyopaque) callconv(.winapi) HResult;
pub extern "kernel32" fn CreateEventW(attributes: ?*anyopaque, manual: i32, initial: i32, name: ?[*:0]const u16) callconv(.winapi) Handle;
pub extern "kernel32" fn SetEvent(h: Handle) callconv(.winapi) i32;
pub extern "kernel32" fn CloseHandle(h: Handle) callconv(.winapi) i32;
pub extern "kernel32" fn WaitForSingleObject(h: Handle, ms: u32) callconv(.winapi) u32;
pub extern "kernel32" fn WaitForMultipleObjects(n: u32, handles: [*]const Handle, all: i32, ms: u32) callconv(.winapi) u32;
extern "kernel32" fn QueryPerformanceCounter(count: *i64) callconv(.winapi) i32;
extern "kernel32" fn QueryPerformanceFrequency(hz: *i64) callconv(.winapi) i32;
extern "kernel32" fn LoadLibraryExW(name: [*:0]const u16, file: Handle, flags: u32) callconv(.winapi) Handle;
extern "kernel32" fn GetProcAddress(lib: Handle, name: [*:0]const u8) callconv(.winapi) ?*const anyopaque;
pub extern "kernel32" fn Sleep(ms: u32) callconv(.winapi) void;

test "the GUIDs of WASAPI parse as in the headers" {
    try std.testing.expectEqual(@as(u32, 0xBCDE0395), clsid_enumerator.a);
    try std.testing.expectEqual(@as(u16, 0xE52F), clsid_enumerator.b);
    try std.testing.expectEqual(@as(u16, 0x467C), clsid_enumerator.c);
    try std.testing.expectEqualSlices(u8, &.{ 0x8E, 0x3D, 0xC4, 0x57, 0x92, 0x91, 0x69, 0x2E }, &clsid_enumerator.d);
    try std.testing.expectEqual(18, @offsetOf(WaveFormat, "extra") + 2);
}

test "the WASAPI device renders silence on the default output" {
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
    var c: Count = .{};
    // A machine with no output, such as a server of CI, skips the test.
    const d = open(std.testing.allocator, null, .{ .engine = &c, .render = Count.render }, 48_000, 20) catch |e| switch (e) {
        error.Unavailable => return error.SkipZigTest,
        else => return e,
    };
    const info = d.info;
    Sleep(300);
    const lost = d.lost.load(.acquire);
    close(d);
    try std.testing.expect(!lost);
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
}

test "the WASAPI device renders no buffer while it is paused" {
    if (comptime !supported) return error.SkipZigTest;
    const Count = struct {
        calls: std.atomic.Value(u32) = .init(0),

        fn render(p: *anyopaque, out: []f32, _: u64) void {
            const c: *@This() = @ptrCast(@alignCast(p));
            @memset(out, 0);
            _ = c.calls.fetchAdd(1, .monotonic);
        }
    };
    var c: Count = .{};
    const d = open(std.testing.allocator, null, .{ .engine = &c, .render = Count.render }, 48_000, 20) catch |e| switch (e) {
        error.Unavailable => return error.SkipZigTest,
        else => return e,
    };
    defer close(d);
    Sleep(100);
    pause(d);
    // The thread stops the stream at its next wake.
    Sleep(50);
    const at_pause = c.calls.load(.monotonic);
    Sleep(200);
    try std.testing.expectEqual(at_pause, c.calls.load(.monotonic));
    try std.testing.expect(@"resume"(d));
    Sleep(200);
    try std.testing.expect(c.calls.load(.monotonic) >= at_pause + 3);
}

test "the WASAPI device opens an output by its name or its id" {
    if (comptime !supported) return error.SkipZigTest;
    const gpa = std.testing.allocator;
    const Count = struct {
        frames: std.atomic.Value(u64) = .init(0),

        fn render(p: *anyopaque, out: []f32, _: u64) void {
            const c: *@This() = @ptrCast(@alignCast(p));
            @memset(out, 0);
            _ = c.frames.fetchAdd(out.len / 2, .monotonic);
        }
    };
    var c: Count = .{};
    const s: Stream = .{ .engine = &c, .render = Count.render };
    try std.testing.expectError(error.Unavailable, open(gpa, "No output has this name", s, 48_000, 20));
    // The name and the id of the default output.
    const co = CoInitializeEx(null, coinit_multithreaded);
    defer if (co >= 0) CoUninitialize();
    var p: ?*anyopaque = null;
    if (CoCreateInstance(&clsid_enumerator, null, clsctx_all, &iid_enumerator, &p) < 0) return error.SkipZigTest;
    const en: *Enumerator = @ptrCast(@alignCast(p));
    defer _ = en.vt.base.release(en);
    // A machine with no output, such as a server of CI, skips the rest.
    const def = wasapi_in.find(gpa, en, e_render, "") orelse return error.SkipZigTest;
    defer _ = def.vt.base.release(def);
    const name = wasapi_in.friendlyName(gpa, def) orelse return error.SkipZigTest;
    defer gpa.free(name);
    const id = wasapi_in.endpointId(gpa, def) orelse return error.SkipZigTest;
    defer gpa.free(id);
    for ([2][]const u8{ name, id }) |n| {
        c.frames.store(0, .monotonic);
        const d = try open(gpa, n, s, 48_000, 20);
        Sleep(100);
        close(d);
        try std.testing.expect(c.frames.load(.monotonic) > 0);
    }
}

test "the host output of WASAPI keeps the name of audio_name" {
    var o: HostOutput = .{ .gpa = std.testing.allocator };
    var host: device.Host = .{};
    o.fill(&host);
    if (comptime !supported) return error.SkipZigTest;
    try std.testing.expect(host.audio_name.?(host.ctx, "Speakers (Realtek(R) Audio)"));
    try std.testing.expectEqualStrings("Speakers (Realtek(R) Audio)", o.name[0..o.name_len]);
    const too_long: [max_name + 1]u8 = @splat('a');
    try std.testing.expect(!host.audio_name.?(host.ctx, &too_long));
    try std.testing.expect(!host.audio_name.?(host.ctx, "a\x00b"));
    try std.testing.expect(host.audio_name.?(host.ctx, null));
    try std.testing.expectEqual(@as(usize, 0), o.name_len);
}
