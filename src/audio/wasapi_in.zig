//! The sound input of Windows for `ztcl::audio listen` (`mic.zig`): a
//! WASAPI capture stream in shared mode, read by a thread of its own.
//!
//! `open` starts the thread. The thread opens the default capture
//! endpoint of the console role, or the active capture endpoint whose
//! name or id is `name`, and sets mono f32 at the rate that the caller
//! asks for, with `AUTOCONVERTPCM`: Windows converts the format, the
//! channels, and the rate of the device. An endpoint with no mono form
//! gets 2 channels, and the thread uses their mean. At each event of
//! the stream the thread reads each packet, about 10 ms, and pushes its
//! samples into the ring of the interpreter (`device.MicRing`). A packet
//! marked silent pushes zeros. An error of the stream, such as an
//! endpoint that went away, ends the thread.
//!
//! `inputs` lists the names of the active capture endpoints, the default
//! first. A name is the name of the Sound settings of Windows, such as
//! "Microphone (Realtek(R) Audio)".
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const device = @import("../device.zig");
const w = @import("wasapi.zig");

pub const supported = w.supported;

const iid_capture = w.Guid.parse("C8ADBD64-E71E-48A0-A4DE-185C395CD317");
/// PKEY_Device_FriendlyName.
const key_name: w.PropertyKey = .{ .fmtid = w.Guid.parse("A45C254E-DF1C-4EFD-8020-67D146A850E0"), .pid = 14 };
const e_capture: u32 = 1;
const state_active: u32 = 1;
const stgm_read: u32 = 0;
const vt_lpwstr: u16 = 31;
const flag_silent: u32 = 0x2;
/// RPC_E_CHANGED_MODE: COM is open on the thread in another mode, and
/// works as it is.
const changed_mode: w.HResult = @bitCast(@as(u32, 0x8001_0106));
/// The buffer of the stream, in units of 100 ns: 100 ms.
const buffer_hns: i64 = 1_000_000;

pub const Capture = struct {
    gpa: std.mem.Allocator,
    ring: *device.MicRing,
    rate: u32,
    /// The endpoint to open, or empty for the default.
    name: []u8,
    channels: u32 = 1,
    thread: std.Thread = undefined,
    ready: w.Handle,
    quit: w.Handle,
    ok: bool = false,
    /// True after the stream ended on an error. The thread has ended then.
    lost: std.atomic.Value(bool) = .init(false),
};

/// Opens the capture endpoint `name` (null for the default) at `rate` Hz
/// and starts its thread. Null when the system has no such input, or
/// the permission of the microphone is off.
pub fn open(gpa: std.mem.Allocator, ring: *device.MicRing, rate: u32, name: ?[]const u8) ?*Capture {
    if (comptime !supported) return null;
    if (rate < 8_000 or rate > 192_000) return null;
    const ready = w.CreateEventW(null, 1, 0, null) orelse return null;
    const quit = w.CreateEventW(null, 1, 0, null) orelse {
        _ = w.CloseHandle(ready);
        return null;
    };
    const c = gpa.create(Capture) catch {
        _ = w.CloseHandle(ready);
        _ = w.CloseHandle(quit);
        return null;
    };
    c.* = .{ .gpa = gpa, .ring = ring, .rate = rate, .name = &.{}, .ready = ready, .quit = quit };
    c.name = gpa.dupe(u8, name orelse "") catch return fail(c);
    c.thread = std.Thread.spawn(.{}, run, .{c}) catch return fail(c);
    _ = w.WaitForSingleObject(ready, w.infinite);
    if (!c.ok) {
        c.thread.join();
        return fail(c);
    }
    return c;
}

fn fail(c: *Capture) ?*Capture {
    free(c);
    return null;
}

fn free(c: *Capture) void {
    _ = w.CloseHandle(c.ready);
    _ = w.CloseHandle(c.quit);
    c.gpa.free(c.name);
    c.gpa.destroy(c);
}

/// Stops the stream, ends the thread, and frees `c`. After it returns,
/// the thread pushes no more samples.
pub fn close(c: *Capture) void {
    if (comptime !supported) return;
    _ = w.SetEvent(c.quit);
    c.thread.join();
    free(c);
}

const Session = struct {
    enumerator: ?*w.Enumerator = null,
    device: ?*w.MMDevice = null,
    client: ?*w.AudioClient = null,
    capture: ?*CaptureClient = null,
    event: w.Handle = null,

    fn release(s: *Session) void {
        if (s.capture) |p| _ = p.vt.base.release(p);
        if (s.client) |p| _ = p.vt.base.release(p);
        if (s.device) |p| _ = p.vt.base.release(p);
        if (s.enumerator) |p| _ = p.vt.base.release(p);
        if (s.event) |h| _ = w.CloseHandle(h);
    }
};

fn run(c: *Capture) void {
    const co = w.CoInitializeEx(null, w.coinit_multithreaded);
    defer if (co >= 0) w.CoUninitialize();
    var s: Session = .{};
    defer s.release();
    if (co < 0 or !start(c, &s)) {
        _ = w.SetEvent(c.ready);
        return;
    }
    c.ok = true;
    _ = w.SetEvent(c.ready);
    const cl = s.client.?;
    while (true) {
        const handles = [2]w.Handle{ s.event, c.quit };
        const r = w.WaitForMultipleObjects(2, &handles, 0, 2_000);
        if (r == w.wait_object_0 + 1) break;
        if (!drain(c, &s)) {
            c.lost.store(true, .release);
            break;
        }
    }
    _ = cl.vt.stop(cl);
}

fn start(c: *Capture, s: *Session) bool {
    var out: ?*anyopaque = null;
    if (w.CoCreateInstance(&w.clsid_enumerator, null, w.clsctx_all, &w.iid_enumerator, &out) < 0) return false;
    s.enumerator = @ptrCast(@alignCast(out));
    s.device = find(c.gpa, s.enumerator.?, e_capture, c.name) orelse return false;
    const dev = s.device.?;
    // Mono first; an endpoint that refuses it gets stereo.
    for ([_]u16{ 1, 2 }) |ch| {
        out = null;
        if (dev.vt.activate(dev, &w.iid_client, w.clsctx_all, null, &out) < 0) return false;
        const cl: *w.AudioClient = @ptrCast(@alignCast(out));
        const fmt: w.WaveFormat = .{ .tag = w.wave_format_ieee_float, .channels = ch, .rate = c.rate, .bytes_per_sec = c.rate * 4 * ch, .block = 4 * ch, .bits = 32, .extra = 0 };
        const flags = w.streamflags_eventcallback | w.streamflags_autoconvertpcm | w.streamflags_src_default_quality;
        if (cl.vt.initialize(cl, w.sharemode_shared, flags, buffer_hns, 0, &fmt, null) >= 0) {
            s.client = cl;
            c.channels = ch;
            break;
        }
        _ = cl.vt.base.release(cl);
    }
    const cl = s.client orelse return false;
    s.event = w.CreateEventW(null, 0, 0, null) orelse return false;
    if (cl.vt.set_event_handle(cl, s.event) < 0) return false;
    out = null;
    if (cl.vt.get_service(cl, &iid_capture, &out) < 0) return false;
    s.capture = @ptrCast(@alignCast(out));
    return cl.vt.start(cl) >= 0;
}

/// The active endpoint of `flow` (`w.e_render` or `e_capture`) whose
/// name or id is `name`, or the default of the console role for an
/// empty `name`.
pub fn find(gpa: std.mem.Allocator, en: *w.Enumerator, flow: u32, name: []const u8) ?*w.MMDevice {
    if (name.len == 0) {
        var dev: ?*w.MMDevice = null;
        if (en.vt.default_endpoint(en, flow, w.e_console, &dev) < 0) return null;
        return dev;
    }
    var list: ?*w.Collection = null;
    if (en.vt.enum_endpoints(en, flow, state_active, &list) < 0) return null;
    const l = list.?;
    defer _ = l.vt.base.release(l);
    var n: u32 = 0;
    if (l.vt.get_count(l, &n) < 0) return null;
    for (0..n) |i| {
        var dev: ?*w.MMDevice = null;
        if (l.vt.item(l, @intCast(i), &dev) < 0) continue;
        const d = dev.?;
        const fname = friendlyName(gpa, d);
        defer if (fname) |f| gpa.free(f);
        const id = endpointId(gpa, d);
        defer if (id) |f| gpa.free(f);
        if ((fname != null and std.mem.eql(u8, fname.?, name)) or (id != null and std.mem.eql(u8, id.?, name))) return d;
        _ = d.vt.base.release(d);
    }
    return null;
}

/// Pushes each packet that waits. False on an error of the stream.
fn drain(c: *Capture, s: *Session) bool {
    const cap = s.capture.?;
    var mono: [1024]f32 = undefined;
    while (true) {
        var next: u32 = 0;
        if (cap.vt.get_next_packet_size(cap, &next) < 0) return false;
        if (next == 0) return true;
        var data: ?[*]u8 = null;
        var frames: u32 = 0;
        var flags: u32 = 0;
        if (cap.vt.get_buffer(cap, &data, &frames, &flags, null, null) < 0) return false;
        var done: usize = 0;
        while (done < frames) {
            const n = @min(frames - done, mono.len);
            if (flags & flag_silent != 0 or data == null) {
                @memset(mono[0..n], 0);
            } else {
                const raw: [*]const f32 = @ptrCast(@alignCast(data.?));
                toMono(raw[done * c.channels ..][0 .. n * c.channels], c.channels, mono[0..n]);
            }
            c.ring.push(mono[0..n]);
            done += n;
        }
        if (cap.vt.release_buffer(cap, frames) < 0) return false;
    }
}

/// The mean of the channels of each frame of `raw`.
fn toMono(raw: []const f32, channels: u32, out: []f32) void {
    for (out, 0..) |*o, i| {
        var sum: f32 = 0;
        for (raw[i * channels ..][0..channels]) |v| sum += v;
        o.* = sum / @as(f32, @floatFromInt(channels));
    }
}

/// Appends the names of the active capture endpoints, one on each line,
/// the default first. False when the system cannot list them.
pub fn inputs(gpa: std.mem.Allocator, out: *std.ArrayList(u8)) bool {
    if (comptime !supported) return false;
    const co = w.CoInitializeEx(null, w.coinit_multithreaded);
    if (co < 0 and co != changed_mode) return false;
    defer if (co >= 0) w.CoUninitialize();
    var p: ?*anyopaque = null;
    if (w.CoCreateInstance(&w.clsid_enumerator, null, w.clsctx_all, &w.iid_enumerator, &p) < 0) return false;
    const en: *w.Enumerator = @ptrCast(@alignCast(p));
    defer _ = en.vt.base.release(en);
    var first: ?[]u8 = null;
    defer if (first) |f| gpa.free(f);
    var def: ?*w.MMDevice = null;
    if (en.vt.default_endpoint(en, e_capture, w.e_console, &def) >= 0) {
        first = endpointId(gpa, def.?);
        if (friendlyName(gpa, def.?)) |n| {
            defer gpa.free(n);
            out.appendSlice(gpa, n) catch return false;
            out.append(gpa, '\n') catch return false;
        }
        _ = def.?.vt.base.release(def.?);
    }
    var list: ?*w.Collection = null;
    if (en.vt.enum_endpoints(en, e_capture, state_active, &list) < 0) return false;
    const l = list.?;
    defer _ = l.vt.base.release(l);
    var n: u32 = 0;
    if (l.vt.get_count(l, &n) < 0) return false;
    for (0..n) |i| {
        var dev: ?*w.MMDevice = null;
        if (l.vt.item(l, @intCast(i), &dev) < 0) continue;
        const d = dev.?;
        defer _ = d.vt.base.release(d);
        const id = endpointId(gpa, d);
        defer if (id) |f| gpa.free(f);
        if (first != null and id != null and std.mem.eql(u8, first.?, id.?)) continue;
        const name = friendlyName(gpa, d) orelse continue;
        defer gpa.free(name);
        out.appendSlice(gpa, name) catch return false;
        out.append(gpa, '\n') catch return false;
    }
    return true;
}

/// The name of the endpoint in UTF-8, or null.
pub fn friendlyName(gpa: std.mem.Allocator, d: *w.MMDevice) ?[]u8 {
    var store: ?*w.PropertyStore = null;
    if (d.vt.open_property_store(d, stgm_read, &store) < 0) return null;
    const st = store.?;
    defer _ = st.vt.base.release(st);
    var v: w.PropVariant = .{};
    if (st.vt.get_value(st, &key_name, &v) < 0) return null;
    defer _ = PropVariantClear(&v);
    if (v.vt != vt_lpwstr) return null;
    const wide = v.value.wide orelse return null;
    return std.unicode.utf16LeToUtf8Alloc(gpa, std.mem.span(wide)) catch null;
}

/// The id of the endpoint in UTF-8, or null.
pub fn endpointId(gpa: std.mem.Allocator, d: *w.MMDevice) ?[]u8 {
    var id: ?[*:0]u16 = null;
    if (d.vt.get_id(d, &id) < 0) return null;
    const p = id orelse return null;
    defer CoTaskMemFree(p);
    return std.unicode.utf16LeToUtf8Alloc(gpa, std.mem.span(p)) catch null;
}

/// IAudioCaptureClient.
const CaptureClient = w.Object(CaptureClientVt);
const CaptureClientVt = extern struct {
    base: w.Unknown(CaptureClient),
    get_buffer: *const fn (self: *CaptureClient, data: *?[*]u8, frames: *u32, flags: *u32, pos: ?*u64, qpc: ?*u64) callconv(.winapi) w.HResult,
    release_buffer: *const fn (self: *CaptureClient, frames: u32) callconv(.winapi) w.HResult,
    get_next_packet_size: *const fn (self: *CaptureClient, frames: *u32) callconv(.winapi) w.HResult,
};

extern "ole32" fn PropVariantClear(v: *w.PropVariant) callconv(.winapi) w.HResult;
extern "ole32" fn CoTaskMemFree(p: ?*anyopaque) callconv(.winapi) void;

test "wasapi input: the mean of two channels" {
    const raw = [_]f32{ 0.5, 0, -1, -1, 0.25, 0.75 };
    var mono: [3]f32 = undefined;
    toMono(&raw, 2, &mono);
    try std.testing.expectEqualSlices(f32, &.{ 0.25, -1, 0.5 }, &mono);
}

test "wasapi input: the PROPVARIANT has the size of the headers" {
    try std.testing.expectEqual(@as(usize, 24), @sizeOf(w.PropVariant));
    try std.testing.expectEqual(@as(usize, 8), @offsetOf(w.PropVariant, "value"));
}

test "wasapi input: the default input fills the ring" {
    if (comptime !supported) return error.SkipZigTest;
    const buf = try std.testing.allocator.alloc(f32, 1 << 17);
    defer std.testing.allocator.free(buf);
    var ring: device.MicRing = .{ .buf = buf };
    // A machine with no input, such as a server of CI, skips the test.
    const c = open(std.testing.allocator, &ring, 16_000, null) orelse return error.SkipZigTest;
    w.Sleep(500);
    const lost = c.lost.load(.acquire);
    close(c);
    try std.testing.expect(!lost);
    // 500 ms at 16000 Hz, with room for the start and the stop.
    const n = ring.count();
    try std.testing.expect(n >= 16_000 * 3 / 10);
    try std.testing.expect(n <= 16_000 * 7 / 10);
    try std.testing.expectEqual(@as(usize, 0), ring.dropped.load(.monotonic));
}

test "wasapi input: a name that no endpoint has opens no input" {
    if (comptime !supported) return error.SkipZigTest;
    var buf: [1024]f32 = undefined;
    var ring: device.MicRing = .{ .buf = &buf };
    try std.testing.expect(open(std.testing.allocator, &ring, 16_000, "no such input 7f3a") == null);
}
