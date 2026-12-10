//! The sound input of Linux for `ztcl::audio listen` (`mic.zig`): an
//! ALSA capture PCM, read by a thread of its own.
//!
//! `open` loads `libasound.so.2` with `dlopen`, as the output of
//! `alsa.zig` does, so the build has no link to ALSA. It opens the PCM
//! `default`, or a PCM of another name such as `hw:1,0`, for capture in
//! blocking mode, and sets interleaved FLOAT_LE at the rate that the
//! caller asks for. A PCM with no float format gets S16_LE. A PCM with
//! no mono form gets 2 channels, and the thread takes their mean. On a
//! desktop with PipeWire or PulseAudio, the PCM `default` is the input
//! of the sound server. Where `default` cannot capture, `open` with no
//! name tries the PCMs `pipewire` and `pulse` next.
//!
//! The thread reads one period of about 10 ms with `snd_pcm_readi` and
//! pushes it into the ring of the interpreter (`device.MicRing`). An
//! overrun (`-EPIPE`) calls `snd_pcm_recover`. An error that it cannot
//! repair ends the thread.
//!
//! `inputs` lists the PCMs of `snd_device_name_hint` with an input.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const builtin = @import("builtin");
const device = @import("../device.zig");

pub const supported = builtin.os.tag == .linux and !builtin.abi.isAndroid();
pub const loadable = supported and builtin.link_libc;

const Pcm = opaque {};
const HwParams = opaque {};
const Uframes = c_ulong;
const Sframes = c_long;

const stream_capture: c_int = 1;
const access_rw_interleaved: c_int = 3;
const format_s16_le: c_int = 2;
const format_float_le: c_int = 14;

/// The functions of libasound that the input calls, by their C names
/// less the prefix `snd_`.
const Api = struct {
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
    pcm_hw_params: *const fn (pcm: *Pcm, hw: *HwParams) callconv(.c) c_int,
    pcm_hw_params_get_period_size: *const fn (hw: *const HwParams, frames: *Uframes, dir: ?*c_int) callconv(.c) c_int,
    pcm_readi: *const fn (pcm: *Pcm, buf: *anyopaque, frames: Uframes) callconv(.c) Sframes,
    pcm_recover: *const fn (pcm: *Pcm, err: c_int, silent: c_int) callconv(.c) c_int,
    pcm_drop: *const fn (pcm: *Pcm) callconv(.c) c_int,
    device_name_hint: *const fn (card: c_int, iface: [*:0]const u8, hints: *?[*]?*anyopaque) callconv(.c) c_int,
    device_name_get_hint: *const fn (hint: *const anyopaque, id: [*:0]const u8) callconv(.c) ?[*:0]u8,
    device_name_free_hint: *const fn (hints: [*]?*anyopaque) callconv(.c) c_int,
};

fn load(lib: *?*anyopaque) ?Api {
    if (comptime !loadable) return null;
    const h = std.c.dlopen("libasound.so.2", .{ .NOW = true }) orelse return null;
    var api: Api = undefined;
    inline for (@typeInfo(Api).@"struct".field_names) |fname| {
        const p = std.c.dlsym(h, "snd_" ++ fname) orelse {
            _ = std.c.dlclose(h);
            return null;
        };
        @field(api, fname) = @ptrCast(@alignCast(p));
    }
    lib.* = h;
    return api;
}

pub const Capture = struct {
    gpa: std.mem.Allocator,
    api: Api,
    lib: ?*anyopaque,
    pcm: *Pcm,
    ring: *device.MicRing,
    rate: u32,
    channels: u32,
    float: bool,
    period: usize,
    /// One period of the PCM, and its mono samples.
    raw: []u8,
    mono: []f32,
    thread: std.Thread = undefined,
    quit: std.atomic.Value(bool) = .init(false),
};

/// Opens the capture PCM `name` (null for `default`) at about `rate` Hz
/// and starts its thread. Null when the library, the PCM, or the
/// permission is missing.
pub fn open(gpa: std.mem.Allocator, ring: *device.MicRing, rate: u32, name: ?[]const u8) ?*Capture {
    if (comptime !loadable) return null;
    var lib: ?*anyopaque = null;
    const api = load(&lib) orelse return null;
    // The PCM `default` of some desktops has no capture form; the plugins
    // of the sound server come next.
    const tries: []const ?[]const u8 = if (name == null) &.{ null, "pipewire", "pulse" } else &.{name};
    for (tries) |n| if (openWith(gpa, api, lib, ring, rate, n)) |c| return c;
    _ = std.c.dlclose(lib.?);
    return null;
}

fn openWith(gpa: std.mem.Allocator, a: Api, lib: ?*anyopaque, ring: *device.MicRing, rate: u32, name: ?[]const u8) ?*Capture {
    var zname: [128]u8 = undefined;
    const n = name orelse "default";
    if (n.len == 0 or n.len >= zname.len or std.mem.indexOfScalar(u8, n, 0) != null) return null;
    @memcpy(zname[0..n.len], n);
    zname[n.len] = 0;
    var pcm: ?*Pcm = null;
    if (a.pcm_open(&pcm, @ptrCast(&zname), stream_capture, 0) < 0 or pcm == null) return null;
    const p = pcm.?;
    var hw: ?*HwParams = null;
    if (a.pcm_hw_params_malloc(&hw) < 0 or hw == null) {
        _ = a.pcm_close(p);
        return null;
    }
    defer a.pcm_hw_params_free(hw.?);
    const h = hw.?;
    var float = true;
    var channels: u32 = 1;
    var got: c_uint = rate;
    var period: Uframes = @max(rate / 100, 64);
    const ok = blk: {
        if (a.pcm_hw_params_any(p, h) < 0) break :blk false;
        if (a.pcm_hw_params_set_access(p, h, access_rw_interleaved) < 0) break :blk false;
        if (a.pcm_hw_params_set_format(p, h, format_float_le) < 0) {
            if (a.pcm_hw_params_set_format(p, h, format_s16_le) < 0) break :blk false;
            float = false;
        }
        if (a.pcm_hw_params_set_channels(p, h, 1) < 0) {
            if (a.pcm_hw_params_set_channels(p, h, 2) < 0) break :blk false;
            channels = 2;
        }
        _ = a.pcm_hw_params_set_rate_resample(p, h, 1);
        var dir: c_int = 0;
        if (a.pcm_hw_params_set_rate_near(p, h, &got, &dir) < 0 or got < 8000 or got > 192_000) break :blk false;
        period = @max(got / 100, 64);
        dir = 0;
        if (a.pcm_hw_params_set_period_size_near(p, h, &period, &dir) < 0) break :blk false;
        if (a.pcm_hw_params(p, h) < 0) break :blk false;
        dir = 0;
        if (a.pcm_hw_params_get_period_size(h, &period, &dir) < 0) break :blk false;
        if (period == 0 or period > 1 << 16) break :blk false;
        break :blk true;
    };
    if (!ok) {
        _ = a.pcm_close(p);
        return null;
    }
    const size: usize = if (float) 4 else 2;
    const c = gpa.create(Capture) catch {
        _ = a.pcm_close(p);
        return null;
    };
    c.* = .{ .gpa = gpa, .api = a, .lib = lib, .pcm = p, .ring = ring, .rate = got, .channels = channels, .float = float, .period = period, .raw = &.{}, .mono = &.{} };
    c.raw = gpa.alloc(u8, period * channels * size) catch return fail(c);
    c.mono = gpa.alloc(f32, period) catch return fail(c);
    c.thread = std.Thread.spawn(.{}, run, .{c}) catch return fail(c);
    return c;
}

fn fail(c: *Capture) ?*Capture {
    _ = c.api.pcm_close(c.pcm);
    c.gpa.free(c.raw);
    c.gpa.free(c.mono);
    c.gpa.destroy(c);
    return null;
}

/// Stops the thread and closes the PCM and the library.
pub fn close(c: *Capture) void {
    c.quit.store(true, .release);
    c.thread.join();
    _ = c.api.pcm_drop(c.pcm);
    _ = c.api.pcm_close(c.pcm);
    if (comptime loadable) {
        if (c.lib) |l| _ = std.c.dlclose(l);
    }
    c.gpa.free(c.raw);
    c.gpa.free(c.mono);
    c.gpa.destroy(c);
}

fn run(c: *Capture) void {
    while (!c.quit.load(.acquire)) {
        const got = c.api.pcm_readi(c.pcm, c.raw.ptr, c.period);
        if (got < 0) {
            if (c.api.pcm_recover(c.pcm, @intCast(got), 1) < 0) return;
            continue;
        }
        const frames: usize = @intCast(got);
        toMono(c, frames);
        c.ring.push(c.mono[0..frames]);
    }
}

fn toMono(c: *Capture, frames: usize) void {
    const ch = c.channels;
    for (c.mono[0..frames], 0..) |*o, i| {
        var sum: f32 = 0;
        for (0..ch) |j| {
            const k = i * ch + j;
            sum += if (c.float)
                std.mem.bytesToValue(f32, c.raw[4 * k ..][0..4])
            else
                @as(f32, @floatFromInt(std.mem.bytesToValue(i16, c.raw[2 * k ..][0..2]))) / 32768.0;
        }
        o.* = sum / @as(f32, @floatFromInt(ch));
    }
}

/// Appends the names of the PCMs with an input, one on each line.
pub fn inputs(gpa: std.mem.Allocator, out: *std.ArrayList(u8)) bool {
    if (comptime !loadable) return false;
    var lib: ?*anyopaque = null;
    const a = load(&lib) orelse return false;
    defer _ = std.c.dlclose(lib.?);
    var hints: ?[*]?*anyopaque = null;
    if (a.device_name_hint(-1, "pcm", &hints) < 0) return false;
    const list = hints orelse return false;
    defer _ = a.device_name_free_hint(list);
    var i: usize = 0;
    while (list[i]) |hint| : (i += 1) {
        const name = a.device_name_get_hint(hint, "NAME") orelse continue;
        defer std.c.free(name);
        // IOID is null for a PCM with both directions.
        if (a.device_name_get_hint(hint, "IOID")) |io| {
            defer std.c.free(io);
            if (!std.mem.eql(u8, std.mem.span(io), "Input")) continue;
        }
        out.appendSlice(gpa, std.mem.span(name)) catch return false;
        out.append(gpa, '\n') catch return false;
    }
    return true;
}

test "alsa input: the mean of two channels of S16" {
    var ring_buf: [8]f32 = undefined;
    var ring: device.MicRing = .{ .buf = &ring_buf };
    var raw = [_]i16{ 16384, 0, -32768, -32768 };
    var mono: [2]f32 = undefined;
    var c: Capture = .{ .gpa = std.testing.allocator, .api = undefined, .lib = null, .pcm = undefined, .ring = &ring, .rate = 16000, .channels = 2, .float = false, .period = 2, .raw = std.mem.sliceAsBytes(&raw), .mono = &mono };
    toMono(&c, 2);
    try std.testing.expectEqual(@as(f32, 0.25), mono[0]);
    try std.testing.expectEqual(@as(f32, -1), mono[1]);
}
