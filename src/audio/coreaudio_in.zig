//! The sound input of macOS and iOS for `ztcl::audio listen`
//! (`mic.zig`): an input `AudioUnit` with an input callback in Zig.
//!
//! macOS uses the HAL output unit (`ahal`) with its input bus (element
//! 1) on and its output bus (element 0) off. Its device is the default
//! input of the system, or the input device whose name is the `-device`
//! name. iOS uses RemoteIO with the same buses, in an audio session of
//! the category PlayAndRecord, which `open` sets with the Objective-C
//! runtime; the output of the app still goes to the speaker. The system
//! asks the user for the microphone at the first input: an app bundle
//! needs `NSMicrophoneUsageDescription`. The HAL gives silence when the
//! user said no, so `open` reads the answer first (`permission`) and
//! fails for a denied or restricted microphone.
//!
//! The unit gives mono f32 at the rate of the hardware (the format of
//! the input scope of element 1); the HAL unit converts the channels and
//! the sample format, not the rate. CoreAudio calls the callback on its
//! own real-time thread. The callback asks the unit for the frames
//! (`AudioUnitRender`) into a buffer of `Capture`, converts them to the
//! rate that the script asked for with linear interpolation
//! (`Resampler`), and pushes them into the ring of the interpreter
//! (`device.MicRing`). It allocates no memory and waits on no lock. A
//! callback with more frames than the buffer holds drops them and counts
//! them in `late`.
//!
//! `inputs` lists the names of the devices of the HAL that have an input
//! stream (`kAudioDevicePropertyStreamConfiguration`), with CoreAudio
//! and CoreFoundation loaded with `dlopen`. iOS lists `default`.
//!
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const builtin = @import("builtin");
const device = @import("../device.zig");
const ca = @import("coreaudio.zig");

pub const supported = ca.supported;
const is_ios = builtin.os.tag == .ios;

/// Converts a stream of samples from one rate to another with linear
/// interpolation. `t` is the place of the next output in the input of
/// the current call, in samples: -1 is the last sample of the call
/// before (`prev`).
pub const Resampler = struct {
    step: f64,
    t: f64 = 0,
    prev: f32 = 0,

    pub fn init(in_rate: u32, out_rate: u32) Resampler {
        return .{ .step = @as(f64, @floatFromInt(in_rate)) / @as(f64, @floatFromInt(out_rate)) };
    }

    /// Converts `in`, and gives the samples to `sink` in pieces of at most
    /// `piece.len`.
    pub fn run(r: *Resampler, in: []const f32, piece: []f32, ctx: anytype, comptime sink: fn (@TypeOf(ctx), []const f32) void) void {
        if (in.len == 0) return;
        const n: f64 = @floatFromInt(in.len);
        var k: usize = 0;
        while (r.t < n - 1) : (r.t += r.step) {
            const i: i64 = @intFromFloat(@floor(r.t));
            const f: f32 = @floatCast(r.t - @as(f64, @floatFromInt(i)));
            const a = if (i < 0) r.prev else in[@intCast(i)];
            const b = in[@intCast(i + 1)];
            piece[k] = a + (b - a) * f;
            k += 1;
            if (k == piece.len) {
                sink(ctx, piece);
                k = 0;
            }
        }
        if (k > 0) sink(ctx, piece[0..k]);
        r.t -= n;
        r.prev = in[in.len - 1];
    }
};

/// The most frames of one callback. CoreAudio gives at most the size of
/// the buffer of the device, 4096 frames by default on macOS.
const max_frames = 16384;

pub const Capture = struct {
    gpa: std.mem.Allocator,
    unit: *anyopaque,
    ring: *device.MicRing,
    rs: Resampler,
    /// The rate of the samples in the ring: the rate that the script asked for.
    rate: u32,
    /// The rate of the hardware.
    hw_rate: u32,
    buf: [max_frames]f32 = undefined,
    piece: [512]f32 = undefined,
    /// The frames given by the device, and the callbacks that lost theirs.
    frames: std.atomic.Value(u64) = .init(0),
    late: std.atomic.Value(u32) = .init(0),
};

// ---- The constants of AudioToolbox and CoreAudio ----

const prop_current_device: u32 = 2000;
const prop_enable_io: u32 = 2003;
const prop_set_input_callback: u32 = 2005;
const bus_output: u32 = 0;
const bus_input: u32 = 1;

const PropertyAddress = extern struct { selector: u32, scope: u32, element: u32 = 0 };
const system_object: u32 = 1;
const cf_utf8: u32 = 0x08000100;

const Hal = struct {
    get_size: *const fn (u32, *const PropertyAddress, u32, ?*const anyopaque, *u32) callconv(.c) ca.OSStatus,
    get_data: *const fn (u32, *const PropertyAddress, u32, ?*const anyopaque, *u32, *anyopaque) callconv(.c) ca.OSStatus,
    cf_string: *const fn (*anyopaque, [*]u8, c_long, u32) callconv(.c) u8,
    cf_release: *const fn (*anyopaque) callconv(.c) void,
};

var hal: ?Hal = null;

fn loadHal() ?Hal {
    if (comptime is_ios or !supported) return null;
    if (hal) |h| return h;
    const core = ca.dlopen("/System/Library/Frameworks/CoreAudio.framework/CoreAudio", 1) orelse return null;
    const cf = ca.dlopen("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation", 1) orelse return null;
    var h: Hal = undefined;
    h.get_size = @ptrCast(@alignCast(ca.dlsym(core, "AudioObjectGetPropertyDataSize") orelse return null));
    h.get_data = @ptrCast(@alignCast(ca.dlsym(core, "AudioObjectGetPropertyData") orelse return null));
    h.cf_string = @ptrCast(@alignCast(ca.dlsym(cf, "CFStringGetCString") orelse return null));
    h.cf_release = @ptrCast(@alignCast(ca.dlsym(cf, "CFRelease") orelse return null));
    hal = h;
    return h;
}

/// The devices of the HAL with an input stream, with their names.
const Input = struct { id: u32, name: [256]u8, len: usize };

fn eachInput(h: Hal, ctx: anytype, comptime f: fn (@TypeOf(ctx), *const Input) bool) void {
    var ids: [64]u32 = undefined;
    var size: u32 = @sizeOf(@TypeOf(ids));
    const all: PropertyAddress = .{ .selector = ca.fourcc("dev#"), .scope = ca.fourcc("glob") };
    if (h.get_data(system_object, &all, 0, null, &size, &ids) != 0) return;
    for (ids[0 .. size / 4]) |id| {
        // The configuration of the input streams: a buffer list with the
        // channels of each stream.
        const conf: PropertyAddress = .{ .selector = ca.fourcc("slay"), .scope = ca.fourcc("inpt") };
        var list: [1024]u8 align(8) = undefined;
        var n: u32 = list.len;
        if (h.get_data(id, &conf, 0, null, &n, &list) != 0 or n < 4) continue;
        const count = std.mem.readInt(u32, list[0..4], .little);
        var channels: u32 = 0;
        var i: usize = 0;
        while (i < count and 8 + (i + 1) * 16 <= n) : (i += 1) channels += std.mem.readInt(u32, list[8 + i * 16 ..][0..4], .little);
        if (channels == 0) continue;
        var in: Input = .{ .id = id, .name = undefined, .len = 0 };
        const name_addr: PropertyAddress = .{ .selector = ca.fourcc("lnam"), .scope = ca.fourcc("glob") };
        var str: ?*anyopaque = null;
        var ss: u32 = @sizeOf(?*anyopaque);
        if (h.get_data(id, &name_addr, 0, null, &ss, @ptrCast(&str)) == 0 and str != null) {
            if (h.cf_string(str.?, &in.name, in.name.len, cf_utf8) != 0) in.len = std.mem.indexOfScalar(u8, &in.name, 0) orelse 0;
            h.cf_release(str.?);
        }
        if (!f(ctx, &in)) return;
    }
}

/// The device of a name, or the default input for null. 0 when none.
fn deviceOf(name: ?[]const u8) u32 {
    const h = loadHal() orelse return 0;
    if (name) |want| {
        const Find = struct {
            want: []const u8,
            id: u32 = 0,
            fn match(s: *@This(), in: *const Input) bool {
                if (!std.mem.eql(u8, in.name[0..in.len], s.want)) return true;
                s.id = in.id;
                return false;
            }
        };
        var find: Find = .{ .want = want };
        eachInput(h, &find, Find.match);
        return find.id;
    }
    var id: u32 = 0;
    var size: u32 = 4;
    const def: PropertyAddress = .{ .selector = ca.fourcc("dIn "), .scope = ca.fourcc("glob") };
    if (h.get_data(system_object, &def, 0, null, &size, &id) != 0) return 0;
    return id;
}

/// Appends the names of the inputs, one on each line.
pub fn inputs(gpa: std.mem.Allocator, out: *std.ArrayList(u8)) bool {
    if (comptime !supported) return false;
    if (comptime is_ios) {
        out.appendSlice(gpa, "default\n") catch return false;
        return true;
    }
    const h = loadHal() orelse return false;
    const List = struct {
        gpa: std.mem.Allocator,
        out: *std.ArrayList(u8),
        ok: bool = true,
        fn add(s: *@This(), in: *const Input) bool {
            if (in.len == 0) return true;
            s.out.appendSlice(s.gpa, in.name[0..in.len]) catch {
                s.ok = false;
                return false;
            };
            s.out.append(s.gpa, '\n') catch {
                s.ok = false;
                return false;
            };
            return true;
        }
    };
    var l: List = .{ .gpa = gpa, .out = out };
    eachInput(h, &l, List.add);
    return l.ok;
}

// ---- The permission, and the audio session of iOS ----

/// The answer of the user for the microphone
/// (`AVCaptureDevice authorizationStatusForMediaType:`): 0 not asked
/// yet, 1 restricted, 2 denied, 3 allowed; null when AVFoundation does
/// not load. The HAL gives silence to a process with no permission, so
/// `open` fails for 1 and 2. For 0 the first input shows the prompt.
pub fn permission() ?u32 {
    if (comptime !supported) return null;
    const objc = ca.dlopen("/usr/lib/libobjc.A.dylib", 1) orelse return null;
    const av = ca.dlopen("/System/Library/Frameworks/AVFoundation.framework/AVFoundation", 1) orelse return null;
    const getClass: *const fn ([*:0]const u8) callconv(.c) ?*anyopaque = @ptrCast(@alignCast(ca.dlsym(objc, "objc_getClass") orelse return null));
    const sel: *const fn ([*:0]const u8) callconv(.c) ?*anyopaque = @ptrCast(@alignCast(ca.dlsym(objc, "sel_registerName") orelse return null));
    const send = ca.dlsym(objc, "objc_msgSend") orelse return null;
    const media: *const ?*anyopaque = @ptrCast(@alignCast(ca.dlsym(av, "AVMediaTypeAudio") orelse return null));
    const cls = getClass("AVCaptureDevice") orelse return null;
    const status: *const fn (?*anyopaque, ?*anyopaque, ?*anyopaque) callconv(.c) isize = @ptrCast(@alignCast(send));
    return @intCast(@max(status(cls, sel("authorizationStatusForMediaType:"), media.*), 0));
}

/// Sets the category PlayAndRecord, with the output on the speaker, and
/// makes the session active. False when the runtime refuses.
fn sessionForRecord() bool {
    if (comptime !is_ios) return true;
    const objc = ca.dlopen("/usr/lib/libobjc.A.dylib", 1) orelse return false;
    const av = ca.dlopen("/System/Library/Frameworks/AVFAudio.framework/AVFAudio", 1) orelse return false;
    const getClass: *const fn ([*:0]const u8) callconv(.c) ?*anyopaque = @ptrCast(@alignCast(ca.dlsym(objc, "objc_getClass") orelse return false));
    const sel: *const fn ([*:0]const u8) callconv(.c) ?*anyopaque = @ptrCast(@alignCast(ca.dlsym(objc, "sel_registerName") orelse return false));
    const send = ca.dlsym(objc, "objc_msgSend") orelse return false;
    const category: *const ?*anyopaque = @ptrCast(@alignCast(ca.dlsym(av, "AVAudioSessionCategoryPlayAndRecord") orelse return false));
    const cls = getClass("AVAudioSession") orelse return false;
    const shared: *const fn (?*anyopaque, ?*anyopaque) callconv(.c) ?*anyopaque = @ptrCast(@alignCast(send));
    const session = shared(cls, sel("sharedInstance")) orelse return false;
    // AVAudioSessionCategoryOptionDefaultToSpeaker | AllowBluetooth.
    const options: u64 = 0x8 | 0x4;
    const set: *const fn (?*anyopaque, ?*anyopaque, ?*anyopaque, u64, ?*anyopaque) callconv(.c) u8 = @ptrCast(@alignCast(send));
    if (set(session, sel("setCategory:withOptions:error:"), category.*, options, null) == 0) return false;
    const active: *const fn (?*anyopaque, ?*anyopaque, u8, ?*anyopaque) callconv(.c) u8 = @ptrCast(@alignCast(send));
    return active(session, sel("setActive:error:"), 1, null) != 0;
}

// ---- The unit ----

fn onInput(ctx: ?*anyopaque, flags: *u32, ts: *const ca.TimeStamp, bus: u32, frames: u32, _: ?*ca.BufferList) callconv(.c) ca.OSStatus {
    const c: *Capture = @ptrCast(@alignCast(ctx.?));
    if (frames > max_frames) {
        _ = c.late.fetchAdd(1, .monotonic);
        return 0;
    }
    var list: ca.BufferList = .{ .count = 1, .buffers = .{.{ .channels = 1, .bytes = frames * 4, .data = &c.buf }} };
    const st = ca.load().?.render(c.unit, flags, ts, bus, frames, &list);
    if (st != 0) {
        _ = c.late.fetchAdd(1, .monotonic);
        return st;
    }
    _ = c.frames.fetchAdd(frames, .monotonic);
    c.rs.run(c.buf[0..frames], &c.piece, c.ring, device.MicRing.push);
    return 0;
}

fn monoFloat(rate: f64) ca.StreamDescription {
    return .{
        .sample_rate = rate,
        .format_id = ca.fourcc("lpcm"),
        .format_flags = ca.format_float_packed,
        .bytes_per_packet = 4,
        .frames_per_packet = 1,
        .bytes_per_frame = 4,
        .channels_per_frame = 1,
        .bits_per_channel = 32,
    };
}

/// Opens the input of `name` (null: the default) and starts it, with
/// samples at `rate` into `ring`. Null when there is no input, or no
/// permission to open it.
pub fn open(gpa: std.mem.Allocator, ring: *device.MicRing, rate: u32, name: ?[]const u8) ?*Capture {
    if (comptime !supported) return null;
    if (is_ios and name != null) return null;
    const a = ca.load() orelse return null;
    if (permission()) |p| if (p == 1 or p == 2) return null;
    if (!sessionForRecord()) return null;
    const desc: ca.ComponentDescription = .{
        .type = ca.fourcc("auou"),
        .subtype = if (is_ios) ca.fourcc("rioc") else ca.fourcc("ahal"),
        .manufacturer = ca.fourcc("appl"),
    };
    const comp = a.find_next(null, &desc) orelse return null;
    var unit: ?*anyopaque = null;
    if (a.instance_new(comp, &unit) != 0 or unit == null) return null;
    const u = unit.?;
    const c = gpa.create(Capture) catch {
        _ = a.dispose(u);
        return null;
    };
    c.* = .{ .gpa = gpa, .unit = u, .ring = ring, .rs = undefined, .rate = rate, .hw_rate = 0 };
    if (!setUp(a, c, name)) {
        _ = a.dispose(u);
        gpa.destroy(c);
        return null;
    }
    if (a.start(u) != 0) {
        _ = a.uninitialize(u);
        _ = a.dispose(u);
        gpa.destroy(c);
        return null;
    }
    return c;
}

fn setUp(a: ca.Api, c: *Capture, name: ?[]const u8) bool {
    const u = c.unit;
    const on: u32 = 1;
    const off: u32 = 0;
    if (a.set_property(u, prop_enable_io, ca.scope_input, bus_input, &on, 4) != 0) return false;
    if (a.set_property(u, prop_enable_io, ca.scope_output, bus_output, &off, 4) != 0) return false;
    if (!is_ios) {
        const id = deviceOf(name);
        if (id == 0) return false;
        if (a.set_property(u, prop_current_device, ca.scope_global, 0, &id, 4) != 0) return false;
    }
    // The rate of the hardware: the input scope of the input bus.
    var hw: ca.StreamDescription = undefined;
    var size: u32 = @sizeOf(ca.StreamDescription);
    if (a.get_property(u, ca.prop_stream_format, ca.scope_input, bus_input, &hw, &size) != 0) return false;
    const hw_rate: f64 = if (hw.sample_rate >= 8000) hw.sample_rate else @floatFromInt(c.rate);
    const fmt = monoFloat(hw_rate);
    if (a.set_property(u, ca.prop_stream_format, ca.scope_output, bus_input, &fmt, @sizeOf(ca.StreamDescription)) != 0) return false;
    const cb: ca.RenderCallback = .{ .proc = onInput, .ctx = c };
    if (a.set_property(u, prop_set_input_callback, ca.scope_global, 0, &cb, @sizeOf(ca.RenderCallback)) != 0) return false;
    c.hw_rate = @intFromFloat(@round(hw_rate));
    c.rs = Resampler.init(c.hw_rate, c.rate);
    return a.initialize(u) == 0;
}

/// Stops the input and frees `c`. After `close` the callback runs no more.
pub fn close(c: *Capture) void {
    if (comptime !supported) return;
    const a = ca.load().?;
    _ = a.stop(c.unit);
    _ = a.uninitialize(c.unit);
    _ = a.dispose(c.unit);
    c.gpa.destroy(c);
}

test "the permission of the microphone reads" {
    if (comptime !supported) return error.SkipZigTest;
    const p = permission() orelse return error.SkipZigTest;
    try std.testing.expect(p <= 3);
}

test "the resampler keeps a stream at the same rate" {
    var r = Resampler.init(48000, 48000);
    const Sink = struct {
        fn add(out: *std.ArrayList(f32), x: []const f32) void {
            out.appendSlice(std.testing.allocator, x) catch unreachable;
        }
    };
    var out: std.ArrayList(f32) = .empty;
    defer out.deinit(std.testing.allocator);
    var piece: [3]f32 = undefined;
    r.run(&.{ 1, 2, 3, 4 }, &piece, &out, Sink.add);
    r.run(&.{ 5, 6, 7 }, &piece, &out, Sink.add);
    // One sample stays for the next call: the stream is late by one.
    try std.testing.expectEqualSlices(f32, &.{ 1, 2, 3, 4, 5, 6 }, out.items);
}

test "the resampler halves and doubles a ramp" {
    const Sink = struct {
        fn add(out: *std.ArrayList(f32), x: []const f32) void {
            out.appendSlice(std.testing.allocator, x) catch unreachable;
        }
    };
    var piece: [4]f32 = undefined;
    var out: std.ArrayList(f32) = .empty;
    defer out.deinit(std.testing.allocator);
    var down = Resampler.init(96000, 48000);
    var ramp: [100]f32 = undefined;
    for (&ramp, 0..) |*x, i| x.* = @floatFromInt(i);
    down.run(ramp[0..37], &piece, &out, Sink.add);
    down.run(ramp[37..], &piece, &out, Sink.add);
    try std.testing.expectEqual(@as(usize, 50), out.items.len);
    for (out.items, 0..) |x, i| try std.testing.expectEqual(@as(f32, @floatFromInt(i * 2)), x);
    out.clearRetainingCapacity();
    var up = Resampler.init(24000, 48000);
    up.run(ramp[0..10], &piece, &out, Sink.add);
    try std.testing.expectEqual(@as(usize, 18), out.items.len);
    for (out.items, 0..) |x, i| try std.testing.expectApproxEqAbs(@as(f32, @floatFromInt(i)) / 2, x, 1e-6);
}
