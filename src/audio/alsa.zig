//! The sound device of Linux for the audio engine
//! (docs/dev/audio-engine.md, section 8): an ALSA PCM, written by a
//! thread of its own.
//!
//! `open` loads `libasound.so.2` with `dlopen`, so the build has no link
//! to ALSA and needs no headers. The library is there only in a process
//! with libc: the static runner of Linux has no `dlopen`, and its `open`
//! gives `error.Unavailable`. `open` opens the PCM `default`, or the PCM
//! of another name such as `hdmi:CARD=vc4hdmi0`, in blocking mode, and
//! sets interleaved stereo FLOAT_LE at the rate of the engine. A PCM
//! with no float format gets S16_LE, and the thread converts each
//! sample. The period is about 10 ms, and the buffer is the larger of
//! two periods and the latency that the engine asks for. The plugins of
//! ALSA convert the frames to the format of the card: the `default` and
//! `hdmi` PCMs of a Raspberry Pi 5 encode the IEC958 subframes of its
//! HDMI.
//!
//! The thread renders one period with `Stream.render` and gives it to
//! `snd_pcm_writei`, which blocks until the buffer has room. An underrun
//! (`-EPIPE`) or a suspend calls `snd_pcm_recover` and counts in `late`.
//! An error that `snd_pcm_recover` cannot repair means the PCM went
//! away, such as a USB card unplugged: the thread opens the same PCM
//! again and calls `Stream.changed`. With no PCM left, the thread ends
//! and sets `lost`.
//!
//! The host time of a buffer is the monotonic clock, in nanoseconds,
//! plus the frames in the buffer of the PCM (`snd_pcm_delay`).
//!
//! The functions of the library are in the table `Api`. The tests give
//! a table of fakes, so the open, the writes, the recovery, and each
//! failure run on a machine with no sound card.
//!
//! `HostOutput` gives the device to the host table of the interpreter
//! (`device.Host.audio_open`, `audio_close`, and `audio_name`, section
//! 9).
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const dynlib = @import("dynlib.zig");
const device = @import("../device.zig");
const alsa_in = @import("alsa_in.zig");
const linux = std.os.linux;

/// The logic of the device compiles and runs on Linux. Android has
/// AAudio (section 7) and no ALSA for apps.
pub const supported = builtin.os.tag == .linux and !builtin.abi.isAndroid();
/// The library loads only in a process with libc.
pub const loadable = supported and builtin.link_libc;

/// The engine for the thread of the device: `render` fills `out`,
/// interleaved stereo, and gets the host time of the first frame. It
/// runs on the thread of the device, so it allocates no memory and waits
/// on no lock.
pub const Stream = struct {
    engine: *anyopaque,
    render: *const fn (engine: *anyopaque, out: []f32, host_ns: u64) void,
    /// Called on the thread of the device after the PCM went away:
    /// `info` is the PCM opened again, or null when it is gone.
    changed: ?*const fn (engine: *anyopaque, info: ?Info) void = null,
};

/// The rate in Hz, the size of the buffer of the PCM in frames, and the
/// latency in milliseconds: the length of the buffer.
pub const Info = struct { rate: u32, buffer: u32, latency_ms: u32 };

pub const Error = error{ Unavailable, OutOfMemory };

pub const Format = enum { f32, s16 };

/// The longest name of a PCM.
pub const max_name = 127;

pub const Device = struct {
    gpa: std.mem.Allocator,
    api: Api,
    lib: ?*anyopaque = null,
    pcm: ?*Pcm = null,
    name: [max_name + 1]u8 = undefined,
    stream: Stream,
    rate: u32,
    want_ms: u32,
    format: Format = .f32,
    period: u32 = 0,
    info: Info = .{ .rate = 0, .buffer = 0, .latency_ms = 0 },
    /// One period of the engine, and of S16 samples for a PCM with no
    /// float format.
    buf: []f32 = &.{},
    s16: []i16 = &.{},
    thread: std.Thread = undefined,
    quit: std.atomic.Value(bool) = .init(false),
    /// True from `pause` to `resume`: the thread drops the frames of the
    /// PCM, and `render` runs no more.
    paused: std.atomic.Value(bool) = .init(false),
    /// True after the PCM went away. The thread has ended then.
    lost: std.atomic.Value(bool) = .init(false),
    /// The frames given to the PCM.
    written: std.atomic.Value(u64) = .init(0),
    /// The underruns and suspends: the sound had a gap there.
    late: std.atomic.Value(u32) = .init(0),

    fn nameZ(d: *const Device) [*:0]const u8 {
        return @ptrCast(&d.name);
    }
};

/// Loads ALSA and opens the PCM `name` (null for `default`) with a
/// buffer of about `latency_ms`, then starts the thread of the device.
/// `error.Unavailable` when the library, the PCM, or the permission is
/// missing, or in a process with no libc.
pub fn open(gpa: std.mem.Allocator, name: ?[]const u8, stream: Stream, rate: u32, latency_ms: u32) Error!*Device {
    if (comptime !loadable) return error.Unavailable;
    var lib: ?*anyopaque = null;
    const api = load(&lib) orelse return error.Unavailable;
    return openWith(gpa, api, lib, name, stream, rate, latency_ms) catch |e| {
        if (lib) |l| dynlib.close(l);
        return e;
    };
}

/// `open` with the table `api`. The device keeps `lib` and closes it in
/// `close`.
pub fn openWith(gpa: std.mem.Allocator, api: Api, lib: ?*anyopaque, name: ?[]const u8, stream: Stream, rate: u32, latency_ms: u32) Error!*Device {
    if (comptime !supported) return error.Unavailable;
    if (rate < 8_000 or rate > 192_000) return error.Unavailable;
    const n = name orelse "default";
    if (n.len == 0 or n.len > max_name or std.mem.indexOfScalar(u8, n, 0) != null) return error.Unavailable;
    _ = api.lib_error_set_handler(quiet);
    const d = try gpa.create(Device);
    d.* = .{ .gpa = gpa, .api = api, .stream = stream, .rate = rate, .want_ms = @max(latency_ms, 1) };
    @memcpy(d.name[0..n.len], n);
    d.name[n.len] = 0;
    if (!setup(d)) {
        free(d);
        return error.Unavailable;
    }
    d.buf = gpa.alloc(f32, @as(usize, d.period) * 2) catch {
        free(d);
        return error.OutOfMemory;
    };
    d.s16 = gpa.alloc(i16, @as(usize, d.period) * 2) catch {
        free(d);
        return error.OutOfMemory;
    };
    d.lib = lib;
    d.thread = std.Thread.spawn(.{}, run, .{d}) catch {
        d.lib = null;
        free(d);
        return error.Unavailable;
    };
    return d;
}

/// Stops the output of the PCM and keeps it: `render` runs no more
/// until `resume`.
pub fn pause(d: *Device) void {
    d.paused.store(true, .release);
}

/// Starts the output of `pause` again. False when the PCM is lost.
pub fn @"resume"(d: *Device) bool {
    if (d.lost.load(.acquire)) return false;
    d.paused.store(false, .release);
    return true;
}

/// Stops the PCM, ends the thread, closes the PCM, and frees `d`.
pub fn close(d: *Device) void {
    d.quit.store(true, .release);
    d.thread.join();
    free(d);
}

fn free(d: *Device) void {
    if (d.pcm) |p| _ = d.api.pcm_close(p);
    if (comptime loadable) if (d.lib) |l| {
        dynlib.close(l);
    };
    d.gpa.free(d.buf);
    d.gpa.free(d.s16);
    d.gpa.destroy(d);
}

// ---- The PCM ----

/// The period of about 10 ms, in frames.
fn periodOf(rate: u32) u32 {
    return @max(rate / 100, 64);
}

/// Opens the PCM of `d.name` and sets its hardware parameters. False
/// on each error: `d.pcm` is null then.
fn setup(d: *Device) bool {
    const a = &d.api;
    var pcm: ?*Pcm = null;
    if (a.pcm_open(&pcm, d.nameZ(), stream_playback, 0) < 0 or pcm == null) return false;
    var hw: ?*HwParams = null;
    if (a.pcm_hw_params_malloc(&hw) < 0 or hw == null) {
        _ = a.pcm_close(pcm.?);
        return false;
    }
    defer a.pcm_hw_params_free(hw.?);
    const p = pcm.?;
    const h = hw.?;
    const ok = blk: {
        if (a.pcm_hw_params_any(p, h) < 0) break :blk false;
        if (a.pcm_hw_params_set_access(p, h, access_rw_interleaved) < 0) break :blk false;
        if (a.pcm_hw_params_set_format(p, h, format_float_le) >= 0) {
            d.format = .f32;
        } else if (a.pcm_hw_params_set_format(p, h, format_s16_le) >= 0) {
            d.format = .s16;
        } else break :blk false;
        if (a.pcm_hw_params_set_channels(p, h, 2) < 0) break :blk false;
        if (a.pcm_hw_params_set_rate_resample(p, h, 1) < 0) break :blk false;
        var rate: c_uint = d.rate;
        var dir: c_int = 0;
        // The engine renders at its own rate: a PCM at another rate is no
        // output for it.
        if (a.pcm_hw_params_set_rate_near(p, h, &rate, &dir) < 0 or rate != d.rate) break :blk false;
        var period: Uframes = periodOf(d.rate);
        dir = 0;
        if (a.pcm_hw_params_set_period_size_near(p, h, &period, &dir) < 0) break :blk false;
        var buffer: Uframes = @max(period * 2, @as(Uframes, d.rate) * d.want_ms / 1000);
        if (a.pcm_hw_params_set_buffer_size_near(p, h, &buffer) < 0) break :blk false;
        if (a.pcm_hw_params(p, h) < 0) break :blk false;
        dir = 0;
        if (a.pcm_hw_params_get_period_size(h, &period, &dir) < 0) break :blk false;
        if (a.pcm_hw_params_get_buffer_size(h, &buffer) < 0) break :blk false;
        if (period == 0 or buffer < period or buffer > 1 << 24) break :blk false;
        // The PCM opened again after a loss keeps the buffers of the
        // first open.
        if (d.buf.len != 0 and period * 2 > d.buf.len) break :blk false;
        d.period = @intCast(period);
        d.info = .{ .rate = d.rate, .buffer = @intCast(buffer), .latency_ms = @intCast(buffer * 1000 / d.rate) };
        break :blk true;
    };
    if (!ok) {
        _ = a.pcm_close(p);
        return false;
    }
    d.pcm = p;
    return true;
}

// ---- The thread of the device ----

fn run(d: *Device) void {
    var held = false;
    // A PCM such as `null` takes each write at once, so the engine would
    // render far faster than real time. The thread keeps at most one
    // buffer ahead of the clock: on a real card the writes block first.
    var t0 = nowNs();
    var sent: u64 = 0;
    while (!d.quit.load(.acquire)) {
        if (d.paused.load(.acquire)) {
            if (!held) _ = d.api.pcm_drop(d.pcm.?);
            held = true;
            sleepMs(2);
            continue;
        }
        if (held) {
            _ = d.api.pcm_prepare(d.pcm.?);
            held = false;
            t0 = nowNs();
            sent = 0;
        }
        if (writePeriod(d)) {
            sent += d.period;
            const due = sent * std.time.ns_per_s / d.rate;
            const now = nowNs() -| t0;
            const room = @as(u64, d.info.latency_ms) * std.time.ns_per_ms;
            if (due > now + room) sleepNs(due - now - room);
            continue;
        }
        // The PCM went away: the same name again, if it is there.
        _ = d.api.pcm_close(d.pcm.?);
        d.pcm = null;
        const again = setup(d);
        if (d.stream.changed) |f| f(d.stream.engine, if (again) d.info else null);
        if (!again) {
            d.lost.store(true, .release);
            return;
        }
        t0 = nowNs();
        sent = 0;
    }
    _ = d.api.pcm_drop(d.pcm.?);
}

/// Renders one period and writes it to the PCM. False when the PCM went
/// away.
fn writePeriod(d: *Device) bool {
    const a = &d.api;
    const p = d.pcm.?;
    const n = d.period;
    const out = d.buf[0 .. @as(usize, n) * 2];
    var delay: Sframes = 0;
    if (a.pcm_delay(p, &delay) < 0) delay = 0;
    const ahead: u64 = @as(u64, @intCast(@max(delay, 0))) * std.time.ns_per_s / d.rate;
    d.stream.render(d.stream.engine, out, nowNs() + ahead);
    if (d.format == .s16) toS16(out, d.s16[0..out.len]);
    var done: u32 = 0;
    var tries: u32 = 0;
    while (done < n) {
        if (d.quit.load(.acquire)) return true;
        const ptr: *const anyopaque = if (d.format == .s16) @ptrCast(d.s16[@as(usize, done) * 2 ..].ptr) else @ptrCast(out[@as(usize, done) * 2 ..].ptr);
        const r = a.pcm_writei(p, ptr, n - done);
        if (r >= 0) {
            done += @intCast(r);
            continue;
        }
        tries += 1;
        if (tries > 8) return false;
        const err: c_int = @intCast(r);
        if (err == -eagain) continue;
        if (err == -epipe or err == -estrpipe) _ = d.late.fetchAdd(1, .monotonic);
        if (a.pcm_recover(p, err, 1) < 0) return false;
    }
    _ = d.written.fetchAdd(n, .monotonic);
    return true;
}

/// The samples of `in` as S16, clipped to -1 .. 1.
fn toS16(in: []const f32, out: []i16) void {
    for (in, out) |x, *y| {
        const c = std.math.clamp(x, -1.0, 1.0);
        y.* = @intFromFloat(@round(c * 32767.0));
    }
}

fn nowNs() u64 {
    var ts: linux.timespec = undefined;
    if (linux.clock_gettime(.MONOTONIC, &ts) != 0) return 0;
    return @as(u64, @intCast(ts.sec)) * std.time.ns_per_s + @as(u64, @intCast(ts.nsec));
}

fn sleepMs(ms: u32) void {
    const ts: linux.timespec = .{ .sec = 0, .nsec = @as(isize, ms) * std.time.ns_per_ms };
    _ = linux.nanosleep(&ts, null);
}

fn sleepNs(ns: u64) void {
    const ts: linux.timespec = .{ .sec = @intCast(ns / std.time.ns_per_s), .nsec = @intCast(ns % std.time.ns_per_s) };
    _ = linux.nanosleep(&ts, null);
}

// ---- The host table ----

/// The sound output of the host table: `fill` sets `audio_open`,
/// `audio_close`, `audio_pause`, `audio_resume`, and `audio_name` of
/// `host` to ALSA. One output plays at a time, as the engine opens one.
pub const HostOutput = struct {
    gpa: std.mem.Allocator,
    dev: ?*Device = null,
    /// The PCM of the next `audio_open`. Empty for `default`.
    name: [max_name]u8 = undefined,
    name_len: usize = 0,
    /// The input of `ztcl::audio listen` (`alsa_in.zig`).
    mic: ?*alsa_in.Capture = null,

    pub fn fill(o: *HostOutput, host: *device.Host) void {
        if (comptime !supported) return;
        if (comptime !loadable) {
            host.mic_missing = dynlib.missing;
            return;
        }
        if (!dynlib.available()) {
            host.mic_missing = dynlib.missing;
            return;
        }
        o.fillWith(host);
    }

    fn fillWith(o: *HostOutput, host: *device.Host) void {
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
    if (o.mic) |c| alsa_in.close(c);
    o.mic = alsa_in.open(o.gpa, ring, rate, name);
    return if (o.mic) |c| c.rate else 0;
}

fn micClose(ctx: ?*anyopaque) void {
    const o: *HostOutput = @ptrCast(@alignCast(ctx.?));
    if (o.mic) |c| alsa_in.close(c);
    o.mic = null;
}

fn micInputs(_: ?*anyopaque, gpa: std.mem.Allocator, out: *std.ArrayList(u8)) bool {
    return alsa_in.inputs(gpa, out);
}

/// The table of the fakes for the tests of `HostOutput`.
var test_api: ?Api = null;

fn hostOpen(ctx: ?*anyopaque, stream: *const device.AudioStream, rate: u32, latency_ms: u32) ?device.AudioInfo {
    const o: *HostOutput = @ptrCast(@alignCast(ctx.?));
    if (o.dev) |d| close(d);
    o.dev = null;
    const name: ?[]const u8 = if (o.name_len == 0) null else o.name[0..o.name_len];
    const s: Stream = .{ .engine = @constCast(stream), .render = hostRender, .changed = hostChanged };
    const d = (if (builtin.is_test and test_api != null)
        openWith(o.gpa, test_api.?, null, name, s, rate, latency_ms)
    else
        open(o.gpa, name, s, rate, latency_ms)) catch return null;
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

/// Sets the PCM of the next `audio_open`: null for `default`. False for
/// a name that is too long or has a NUL byte.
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

/// A loss of the PCM, as the event `{route other reason old lead L}` of
/// the engine, as for WASAPI. The engine pauses the output at this
/// event, and `configure -device` plays it again. With no PCM left the
/// lead is 0.
fn hostChanged(p: *anyopaque, info: ?Info) void {
    const st: *const device.AudioStream = @ptrCast(@alignCast(p));
    st.event(.{ .route = .{ .output = .other, .reason = .old, .lead_ms = if (info) |i| i.latency_ms else 0 } });
}

// ---- ALSA, from alsa/pcm.h ----

pub const Pcm = opaque {};
pub const HwParams = opaque {};
const Uframes = c_ulong;
const Sframes = c_long;

const stream_playback: c_int = 0;
const access_rw_interleaved: c_int = 3;
const format_s16_le: c_int = 2;
const format_float_le: c_int = 14;
const eagain: c_int = 11;
const epipe: c_int = 32;
const estrpipe: c_int = 86;

/// The functions of libasound that the device calls. Each field has the
/// name of its C function less the prefix `snd_`.
pub const Api = struct {
    pcm_open: *const fn (pcm: *?*Pcm, name: [*:0]const u8, stream: c_int, mode: c_int) callconv(.c) c_int,
    pcm_close: *const fn (pcm: *Pcm) callconv(.c) c_int,
    pcm_hw_params_malloc: *const fn (out: *?*HwParams) callconv(.c) c_int,
    pcm_hw_params_free: *const fn (hw: *HwParams) callconv(.c) void,
    pcm_hw_params_any: *const fn (pcm: *Pcm, hw: *HwParams) callconv(.c) c_int,
    pcm_hw_params_set_access: *const fn (pcm: *Pcm, hw: *HwParams, access: c_int) callconv(.c) c_int,
    pcm_hw_params_set_format: *const fn (pcm: *Pcm, hw: *HwParams, format: c_int) callconv(.c) c_int,
    pcm_hw_params_set_channels: *const fn (pcm: *Pcm, hw: *HwParams, n: c_uint) callconv(.c) c_int,
    pcm_hw_params_set_rate_resample: *const fn (pcm: *Pcm, hw: *HwParams, on: c_uint) callconv(.c) c_int,
    pcm_hw_params_set_rate_near: *const fn (pcm: *Pcm, hw: *HwParams, rate: *c_uint, dir: ?*c_int) callconv(.c) c_int,
    pcm_hw_params_set_period_size_near: *const fn (pcm: *Pcm, hw: *HwParams, frames: *Uframes, dir: ?*c_int) callconv(.c) c_int,
    pcm_hw_params_set_buffer_size_near: *const fn (pcm: *Pcm, hw: *HwParams, frames: *Uframes) callconv(.c) c_int,
    pcm_hw_params: *const fn (pcm: *Pcm, hw: *HwParams) callconv(.c) c_int,
    pcm_hw_params_get_period_size: *const fn (hw: *const HwParams, frames: *Uframes, dir: ?*c_int) callconv(.c) c_int,
    pcm_hw_params_get_buffer_size: *const fn (hw: *const HwParams, frames: *Uframes) callconv(.c) c_int,
    pcm_writei: *const fn (pcm: *Pcm, buf: *const anyopaque, frames: Uframes) callconv(.c) Sframes,
    pcm_recover: *const fn (pcm: *Pcm, err: c_int, silent: c_int) callconv(.c) c_int,
    pcm_delay: *const fn (pcm: *Pcm, frames: *Sframes) callconv(.c) c_int,
    pcm_prepare: *const fn (pcm: *Pcm) callconv(.c) c_int,
    pcm_drop: *const fn (pcm: *Pcm) callconv(.c) c_int,
    lib_error_set_handler: *const fn (handler: ?ErrorHandler) callconv(.c) c_int,
};

/// `snd_lib_error_handler_t`. The C type takes the arguments of `fmt`
/// after it; `quiet` reads none of them, so it has no variadic part.
pub const ErrorHandler = *const fn (file: ?[*:0]const u8, line: c_int, func: ?[*:0]const u8, err: c_int, fmt: ?[*:0]const u8) callconv(.c) void;

/// The error handler of alsa-lib while ztcl uses it: alsa-lib prints a
/// line to stderr for an unknown PCM name, and the error comes back to
/// the script as `ZTCL AUDIO UNAVAILABLE` (ztcl#1623).
fn quiet(_: ?[*:0]const u8, _: c_int, _: ?[*:0]const u8, _: c_int, _: ?[*:0]const u8) callconv(.c) void {}

/// Loads libasound and each function of `Api`. Null when the library or
/// a function is missing.
fn load(lib: *?*anyopaque) ?Api {
    if (comptime !loadable) return null;
    const h = dynlib.open("libasound.so.2") orelse return null;
    var api: Api = undefined;
    inline for (@typeInfo(Api).@"struct".field_names) |fname| {
        const p = dynlib.sym(h, "snd_" ++ fname) orelse {
            dynlib.close(h);
            return null;
        };
        @field(api, fname) = @ptrCast(@alignCast(p));
    }
    lib.* = h;
    return api;
}

// ---- Tests ----

/// A name one byte longer than `max_name`.
const too_long: [max_name + 1]u8 = @splat('x');

/// The fake libasound of the tests. The thread of the device calls the
/// fakes, so the counters are atomic.
const Fake = struct {
    var pcm_byte: u8 = 0;
    var hw_byte: u8 = 0;
    /// The name of the last `snd_pcm_open`.
    var opened: [max_name + 1]u8 = undefined;
    /// The call that fails, by the name of its field in `Api`.
    var fail: []const u8 = "";
    /// `snd_pcm_hw_params_set_format` accepts only S16.
    var no_float = false;
    /// The rate that `set_rate_near` gives, or 0 for the rate asked.
    var other_rate: c_uint = 0;
    /// The write of this number gives -EPIPE once.
    var underrun_at: u32 = 0;
    /// From this write on, each write gives -ENODEV.
    var gone_at: u32 = 0;
    /// `snd_pcm_open` fails from this open on, 0 for never.
    var open_fails_at: u32 = 0;
    var opens: std.atomic.Value(u32) = .init(0);
    /// The handler of the last `snd_lib_error_set_handler`.
    var handler: ?ErrorHandler = null;
    var closes: std.atomic.Value(u32) = .init(0);
    var hw_frees: std.atomic.Value(u32) = .init(0);
    var writes: std.atomic.Value(u32) = .init(0);
    var frames: std.atomic.Value(u64) = .init(0);
    var recovers: std.atomic.Value(u32) = .init(0);
    var drops: std.atomic.Value(u32) = .init(0);
    var prepares: std.atomic.Value(u32) = .init(0);
    var format: std.atomic.Value(c_int) = .init(-1);
    /// The first sample of the last write, as S16 or as the bits of f32.
    var first: std.atomic.Value(u32) = .init(0);

    fn reset() void {
        fail = "";
        no_float = false;
        other_rate = 0;
        underrun_at = 0;
        gone_at = 0;
        open_fails_at = 0;
        handler = null;
        inline for (.{ &opens, &closes, &hw_frees, &writes, &recovers, &drops, &prepares, &first }) |c| c.store(0, .monotonic);
        frames.store(0, .monotonic);
        format.store(-1, .monotonic);
    }

    fn failing(comptime name: []const u8) bool {
        return std.mem.eql(u8, fail, name);
    }
    fn rc(comptime name: []const u8) c_int {
        return if (failing(name)) -5 else 0;
    }

    fn openPcm(pcm: *?*Pcm, name: [*:0]const u8, stream: c_int, mode: c_int) callconv(.c) c_int {
        std.debug.assert(stream == stream_playback and mode == 0);
        const n = opens.fetchAdd(1, .monotonic) + 1;
        if (failing("pcm_open") or (open_fails_at != 0 and n >= open_fails_at)) return -2;
        const s = std.mem.span(name);
        @memcpy(opened[0..s.len], s);
        opened[s.len] = 0;
        pcm.* = @ptrCast(&pcm_byte);
        return 0;
    }
    fn setHandler(h: ?ErrorHandler) callconv(.c) c_int {
        handler = h;
        return 0;
    }
    fn closePcm(_: *Pcm) callconv(.c) c_int {
        _ = closes.fetchAdd(1, .monotonic);
        return 0;
    }
    fn hwMalloc(out: *?*HwParams) callconv(.c) c_int {
        if (failing("pcm_hw_params_malloc")) return -12;
        out.* = @ptrCast(&hw_byte);
        return 0;
    }
    fn hwFree(_: *HwParams) callconv(.c) void {
        _ = hw_frees.fetchAdd(1, .monotonic);
    }
    fn hwAny(_: *Pcm, _: *HwParams) callconv(.c) c_int {
        return rc("pcm_hw_params_any");
    }
    fn setAccess(_: *Pcm, _: *HwParams, a: c_int) callconv(.c) c_int {
        std.debug.assert(a == access_rw_interleaved);
        return rc("pcm_hw_params_set_access");
    }
    fn setFormat(_: *Pcm, _: *HwParams, f: c_int) callconv(.c) c_int {
        if (failing("pcm_hw_params_set_format")) return -22;
        if (no_float and f == format_float_le) return -22;
        format.store(f, .monotonic);
        return 0;
    }
    fn setChannels(_: *Pcm, _: *HwParams, n: c_uint) callconv(.c) c_int {
        std.debug.assert(n == 2);
        return rc("pcm_hw_params_set_channels");
    }
    fn setResample(_: *Pcm, _: *HwParams, _: c_uint) callconv(.c) c_int {
        return rc("pcm_hw_params_set_rate_resample");
    }
    fn setRate(_: *Pcm, _: *HwParams, r: *c_uint, _: ?*c_int) callconv(.c) c_int {
        if (other_rate != 0) r.* = other_rate;
        return rc("pcm_hw_params_set_rate_near");
    }
    var period: Uframes = 0;
    var buffer: Uframes = 0;
    fn setPeriod(_: *Pcm, _: *HwParams, f: *Uframes, _: ?*c_int) callconv(.c) c_int {
        period = f.*;
        return rc("pcm_hw_params_set_period_size_near");
    }
    fn setBuffer(_: *Pcm, _: *HwParams, f: *Uframes) callconv(.c) c_int {
        buffer = f.*;
        return rc("pcm_hw_params_set_buffer_size_near");
    }
    fn hwParams(_: *Pcm, _: *HwParams) callconv(.c) c_int {
        return rc("pcm_hw_params");
    }
    fn getPeriod(_: *const HwParams, f: *Uframes, _: ?*c_int) callconv(.c) c_int {
        f.* = period;
        return rc("pcm_hw_params_get_period_size");
    }
    fn getBuffer(_: *const HwParams, f: *Uframes) callconv(.c) c_int {
        f.* = buffer;
        return rc("pcm_hw_params_get_buffer_size");
    }
    fn writei(_: *Pcm, buf: *const anyopaque, n: Uframes) callconv(.c) Sframes {
        const w = writes.fetchAdd(1, .monotonic) + 1;
        sleepMs(1);
        if (underrun_at != 0 and w == underrun_at) return -epipe;
        if (gone_at != 0 and w >= gone_at) return -19;
        if (format.load(.monotonic) == format_s16_le) {
            const s: [*]const i16 = @ptrCast(@alignCast(buf));
            first.store(@bitCast(@as(i32, s[0])), .monotonic);
        } else {
            const s: [*]const f32 = @ptrCast(@alignCast(buf));
            first.store(@bitCast(s[0]), .monotonic);
        }
        _ = frames.fetchAdd(n, .monotonic);
        return @intCast(n);
    }
    fn recover(_: *Pcm, err: c_int, silent: c_int) callconv(.c) c_int {
        std.debug.assert(silent == 1);
        _ = recovers.fetchAdd(1, .monotonic);
        return if (err == -epipe or err == -estrpipe) 0 else err;
    }
    fn delay(_: *Pcm, f: *Sframes) callconv(.c) c_int {
        f.* = @intCast(buffer / 2);
        return 0;
    }
    fn prepare(_: *Pcm) callconv(.c) c_int {
        _ = prepares.fetchAdd(1, .monotonic);
        return 0;
    }
    fn drop(_: *Pcm) callconv(.c) c_int {
        _ = drops.fetchAdd(1, .monotonic);
        return 0;
    }

    const api: Api = .{
        .pcm_open = openPcm,
        .pcm_close = closePcm,
        .pcm_hw_params_malloc = hwMalloc,
        .pcm_hw_params_free = hwFree,
        .pcm_hw_params_any = hwAny,
        .pcm_hw_params_set_access = setAccess,
        .pcm_hw_params_set_format = setFormat,
        .pcm_hw_params_set_channels = setChannels,
        .pcm_hw_params_set_rate_resample = setResample,
        .pcm_hw_params_set_rate_near = setRate,
        .pcm_hw_params_set_period_size_near = setPeriod,
        .pcm_hw_params_set_buffer_size_near = setBuffer,
        .pcm_hw_params = hwParams,
        .pcm_hw_params_get_period_size = getPeriod,
        .pcm_hw_params_get_buffer_size = getBuffer,
        .pcm_writei = writei,
        .pcm_recover = recover,
        .pcm_delay = delay,
        .pcm_prepare = prepare,
        .pcm_drop = drop,
        .lib_error_set_handler = setHandler,
    };
};

/// A render of the tests: a constant sample, and counters.
const Count = struct {
    sample: f32 = 0.5,
    calls: std.atomic.Value(u32) = .init(0),
    back: std.atomic.Value(u32) = .init(0),
    last_ns: std.atomic.Value(u64) = .init(0),
    changes: std.atomic.Value(u32) = .init(0),
    gone: std.atomic.Value(bool) = .init(false),

    fn render(p: *anyopaque, out: []f32, host_ns: u64) void {
        const c: *Count = @ptrCast(@alignCast(p));
        @memset(out, c.sample);
        _ = c.calls.fetchAdd(1, .monotonic);
        if (host_ns < c.last_ns.load(.monotonic)) _ = c.back.fetchAdd(1, .monotonic);
        c.last_ns.store(host_ns, .monotonic);
    }
    fn changed(p: *anyopaque, info: ?Info) void {
        const c: *Count = @ptrCast(@alignCast(p));
        _ = c.changes.fetchAdd(1, .monotonic);
        if (info == null) c.gone.store(true, .release);
    }
    fn stream(c: *Count) Stream {
        return .{ .engine = c, .render = render, .changed = changed };
    }
};

/// Waits up to 2 seconds for `f` to be true.
fn waitFor(comptime f: fn () bool) !void {
    var i: u32 = 0;
    while (!f()) : (i += 1) {
        if (i > 1000) return error.TestTimeout;
        sleepMs(2);
    }
}

test "the ALSA device opens the PCM, sets its parameters, and writes periods" {
    if (comptime !supported) return error.SkipZigTest;
    Fake.reset();
    var c: Count = .{};
    const d = try openWith(std.testing.allocator, Fake.api, null, null, c.stream(), 48_000, 30);
    try std.testing.expectEqualStrings("default", std.mem.sliceTo(&Fake.opened, 0));
    try std.testing.expectEqual(@as(c_int, format_float_le), Fake.format.load(.monotonic));
    // A period of 10 ms, and the buffer of the latency asked.
    try std.testing.expectEqual(@as(u32, 480), d.period);
    try std.testing.expectEqual(Info{ .rate = 48_000, .buffer = 1440, .latency_ms = 30 }, d.info);
    try std.testing.expectEqual(@as(u32, 1), Fake.hw_frees.load(.monotonic));
    try waitFor(struct {
        fn f() bool {
            return Fake.writes.load(.monotonic) >= 5;
        }
    }.f);
    close(d);
    try std.testing.expect(Fake.frames.load(.monotonic) >= 480 * 4);
    try std.testing.expectEqual(@as(u64, 0), Fake.frames.load(.monotonic) % 480);
    try std.testing.expectEqual(@as(u32, @bitCast(@as(f32, 0.5))), Fake.first.load(.monotonic));
    try std.testing.expectEqual(@as(u32, 0), c.back.load(.monotonic));
    try std.testing.expectEqual(@as(u32, 0), Fake.recovers.load(.monotonic));
    // The close drops the frames and closes the PCM once.
    try std.testing.expect(Fake.drops.load(.monotonic) >= 1);
    try std.testing.expectEqual(@as(u32, 1), Fake.closes.load(.monotonic));
}

test "the ALSA device opens a PCM by name, with a buffer of two periods" {
    if (comptime !supported) return error.SkipZigTest;
    Fake.reset();
    var c: Count = .{};
    const d = try openWith(std.testing.allocator, Fake.api, null, "hdmi:CARD=vc4hdmi0", c.stream(), 48_000, 5);
    defer close(d);
    try std.testing.expectEqualStrings("hdmi:CARD=vc4hdmi0", std.mem.sliceTo(&Fake.opened, 0));
    try std.testing.expectEqual(@as(u32, 960), d.info.buffer);
}

test "the ALSA device writes S16 to a PCM with no float format" {
    if (comptime !supported) return error.SkipZigTest;
    Fake.reset();
    Fake.no_float = true;
    var c: Count = .{ .sample = 2.0 };
    const d = try openWith(std.testing.allocator, Fake.api, null, null, c.stream(), 48_000, 20);
    try std.testing.expectEqual(Format.s16, d.format);
    try waitFor(struct {
        fn f() bool {
            return Fake.writes.load(.monotonic) >= 2;
        }
    }.f);
    close(d);
    // 2.0 clips to the largest sample.
    try std.testing.expectEqual(@as(i32, 32767), @as(i32, @bitCast(Fake.first.load(.monotonic))));
}

test "the ALSA device recovers from an underrun and counts it" {
    if (comptime !supported) return error.SkipZigTest;
    Fake.reset();
    Fake.underrun_at = 3;
    var c: Count = .{};
    const d = try openWith(std.testing.allocator, Fake.api, null, null, c.stream(), 48_000, 20);
    try waitFor(struct {
        fn f() bool {
            return Fake.writes.load(.monotonic) >= 6;
        }
    }.f);
    const late = d.late.load(.monotonic);
    const lost = d.lost.load(.acquire);
    close(d);
    try std.testing.expectEqual(@as(u32, 1), Fake.recovers.load(.monotonic));
    try std.testing.expectEqual(@as(u32, 1), late);
    try std.testing.expect(!lost);
    try std.testing.expectEqual(@as(u32, 0), c.changes.load(.monotonic));
}

test "the ALSA device opens the PCM again after a loss, then ends with no PCM" {
    if (comptime !supported) return error.SkipZigTest;
    Fake.reset();
    Fake.gone_at = 3;
    Fake.open_fails_at = 3;
    var c: Count = .{};
    const d = try openWith(std.testing.allocator, Fake.api, null, null, c.stream(), 48_000, 20);
    try waitFor(struct {
        fn f() bool {
            return Fake.opens.load(.monotonic) >= 3;
        }
    }.f);
    var i: u32 = 0;
    while (!d.lost.load(.acquire) and i < 500) : (i += 1) sleepMs(2);
    try std.testing.expect(d.lost.load(.acquire));
    try std.testing.expect(!@"resume"(d));
    close(d);
    // The second open worked and the third failed: two changes, the last
    // with no PCM.
    try std.testing.expectEqual(@as(u32, 2), c.changes.load(.monotonic));
    try std.testing.expect(c.gone.load(.acquire));
    try std.testing.expectEqual(@as(u32, 2), Fake.closes.load(.monotonic));
}

test "the ALSA device renders no period while it is paused" {
    if (comptime !supported) return error.SkipZigTest;
    Fake.reset();
    var c: Count = .{};
    const d = try openWith(std.testing.allocator, Fake.api, null, null, c.stream(), 48_000, 20);
    defer close(d);
    sleepMs(20);
    pause(d);
    sleepMs(20);
    const at_pause = c.calls.load(.monotonic);
    try std.testing.expect(Fake.drops.load(.monotonic) >= 1);
    sleepMs(30);
    try std.testing.expectEqual(at_pause, c.calls.load(.monotonic));
    try std.testing.expect(@"resume"(d));
    sleepMs(30);
    try std.testing.expect(c.calls.load(.monotonic) > at_pause);
    try std.testing.expectEqual(@as(u32, 1), Fake.prepares.load(.monotonic));
}

test "each failure of the open gives Unavailable and closes the PCM" {
    if (comptime !supported) return error.SkipZigTest;
    const steps = [_][]const u8{
        "pcm_open",                           "pcm_hw_params_malloc",        "pcm_hw_params_any",
        "pcm_hw_params_set_access",           "pcm_hw_params_set_format",    "pcm_hw_params_set_channels",
        "pcm_hw_params_set_rate_resample",    "pcm_hw_params_set_rate_near", "pcm_hw_params_set_period_size_near",
        "pcm_hw_params_set_buffer_size_near", "pcm_hw_params",               "pcm_hw_params_get_period_size",
        "pcm_hw_params_get_buffer_size",
    };
    var c: Count = .{};
    for (steps) |step| {
        Fake.reset();
        Fake.fail = step;
        try std.testing.expectError(error.Unavailable, openWith(std.testing.allocator, Fake.api, null, null, c.stream(), 48_000, 20));
        // Each PCM that opened is closed, and each parameter block freed.
        const opened = Fake.opens.load(.monotonic) - @intFromBool(std.mem.eql(u8, step, "pcm_open"));
        try std.testing.expectEqual(opened, Fake.closes.load(.monotonic));
        const malloced: u32 = if (opened == 0 or std.mem.eql(u8, step, "pcm_hw_params_malloc")) 0 else 1;
        try std.testing.expectEqual(malloced, Fake.hw_frees.load(.monotonic));
    }
    // A PCM at another rate, a bad rate, and bad names.
    Fake.reset();
    Fake.other_rate = 44_100;
    try std.testing.expectError(error.Unavailable, openWith(std.testing.allocator, Fake.api, null, null, c.stream(), 48_000, 20));
    try std.testing.expectEqual(@as(u32, 1), Fake.closes.load(.monotonic));
    Fake.reset();
    try std.testing.expectError(error.Unavailable, openWith(std.testing.allocator, Fake.api, null, null, c.stream(), 4_000, 20));
    try std.testing.expectError(error.Unavailable, openWith(std.testing.allocator, Fake.api, null, "", c.stream(), 48_000, 20));
    try std.testing.expectError(error.Unavailable, openWith(std.testing.allocator, Fake.api, null, "a\x00b", c.stream(), 48_000, 20));
    try std.testing.expectError(error.Unavailable, openWith(std.testing.allocator, Fake.api, null, &too_long, c.stream(), 48_000, 20));
    try std.testing.expectEqual(@as(u32, 0), Fake.opens.load(.monotonic));
}

test "the host output of ALSA opens the PCM of audio_name" {
    if (comptime !supported) return error.SkipZigTest;
    Fake.reset();
    test_api = Fake.api;
    defer test_api = null;
    var o: HostOutput = .{ .gpa = std.testing.allocator };
    var host: device.Host = .{};
    o.fillWith(&host);
    var sink: device.Sink = undefined;
    var c: Count = .{};
    const st: device.AudioStream = .{ .engine = &c, .render = Count.render, .sink = &sink };
    try std.testing.expect(host.audio_name.?(host.ctx, "null"));
    try std.testing.expect(!host.audio_name.?(host.ctx, &too_long));
    const info = host.audio_open.?(host.ctx, &st, 48_000, 20).?;
    try std.testing.expectEqualStrings("null", std.mem.sliceTo(&Fake.opened, 0));
    try std.testing.expectEqual(@as(u32, 48_000), info.rate);
    host.audio_pause.?(host.ctx);
    try std.testing.expect(host.audio_resume.?(host.ctx));
    host.audio_close.?(host.ctx);
    try std.testing.expect(o.dev == null);
    // A failed open gives null.
    try std.testing.expect(host.audio_name.?(host.ctx, null));
    Fake.fail = "pcm_open";
    try std.testing.expect(host.audio_open.?(host.ctx, &st, 48_000, 20) == null);
    try std.testing.expect(host.audio_open.?(host.ctx, &st, 48_000, 20) == null);
}

test "an open sets a quiet error handler of alsa-lib before the PCM (#1623)" {
    if (comptime !supported) return error.SkipZigTest;
    Fake.reset();
    Fake.fail = "pcm_open";
    var c: Count = .{};
    try std.testing.expectError(error.Unavailable, openWith(std.testing.allocator, Fake.api, null, "nosuch", c.stream(), 48_000, 20));
    try std.testing.expect(Fake.handler == @as(?ErrorHandler, quiet));
}

test "an unknown PCM of the system gives Unavailable (#1623)" {
    if (comptime !loadable) return error.SkipZigTest;
    var c: Count = .{};
    try std.testing.expectError(error.Unavailable, open(std.testing.allocator, "ztcl_no_such_pcm", c.stream(), 48_000, 20));
}

test "the ALSA device writes to the PCM null of the system" {
    // A process with libc and libasound: the PCM `null` of alsa-lib accepts
    // the frames and plays no sound.
    if (comptime !loadable) return error.SkipZigTest;
    var c: Count = .{};
    const d = open(std.testing.allocator, "null", c.stream(), 48_000, 20) catch return error.SkipZigTest;
    sleepMs(100);
    const written = d.written.load(.monotonic);
    close(d);
    try std.testing.expect(written > 0);
    try std.testing.expect(c.calls.load(.monotonic) > 0);
}
