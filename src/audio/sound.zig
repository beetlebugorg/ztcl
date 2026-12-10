//! The sounds of the audio engine (docs/dev/audio-engine.md): a WAV file
//! decoded and resampled to the rate of the engine, or a wave with an
//! envelope. Each gives interleaved stereo f32 frames.
//!
//! - WAV: the chunks `fmt ` and `data` of a RIFF file, with PCM of 8,
//!   16, 24, or 32 bits, or 32-bit float (format 1, 3, or 0xFFFE with
//!   one of those as its subformat), and 1 or 2 channels. A mono file
//!   plays on both sides. Other chunks are skipped.
//! - Resampling: a windowed sinc of 16 taps (8 on each side), with a
//!   Blackman window and, for a lower rate, the cutoff of the lower rate.
//!   The source position of output frame `n` is `n * from / to` in
//!   integers, so the positions have no drift. The math is f64 in a fixed
//!   order with strict floating point and the sine of `std.math`, so each
//!   platform gives the same samples.
//! - Waves: sine, square, saw, and noise (xorshift32 from a fixed seed),
//!   with an envelope of attack, decay, sustain, and release in frames.
//!
//! The memory of each sound comes from the allocator of the caller, which
//! counts it in the memory of the interpreter.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");

pub const Error = error{ BadWav, TooLong } || std.mem.Allocator.Error;

/// The most frames of one sound: 20 minutes at 48 kHz.
pub const max_frames: u64 = 48000 * 60 * 20;

/// The PCM of a WAV file before resampling.
const Wav = struct { rate: u32, channels: u16, bits: u16, float: bool, data: []const u8 };

fn le(comptime T: type, b: []const u8) T {
    return std.mem.readInt(T, b[0 .. @bitSizeOf(T) / 8], .little);
}

fn parse(bytes: []const u8) Error!Wav {
    if (bytes.len < 12 or !std.mem.eql(u8, bytes[0..4], "RIFF") or !std.mem.eql(u8, bytes[8..12], "WAVE")) return error.BadWav;
    var fmt: ?Wav = null;
    var i: usize = 12;
    while (i + 8 <= bytes.len) {
        const id = bytes[i .. i + 4];
        const size: usize = le(u32, bytes[i + 4 ..]);
        const body_end = @min(bytes.len, i + 8 + size);
        const body = bytes[i + 8 .. body_end];
        if (std.mem.eql(u8, id, "fmt ")) {
            if (body.len < 16) return error.BadWav;
            var format = le(u16, body);
            if (format == 0xFFFE) {
                if (body.len < 26) return error.BadWav;
                format = le(u16, body[24..]);
            }
            const bits = le(u16, body[14..]);
            const float = format == 3;
            if (format != 1 and !float) return error.BadWav;
            if (float and bits != 32) return error.BadWav;
            if (!float and bits != 8 and bits != 16 and bits != 24 and bits != 32) return error.BadWav;
            fmt = .{ .rate = le(u32, body[4..]), .channels = le(u16, body[2..]), .bits = bits, .float = float, .data = "" };
            if (fmt.?.channels < 1 or fmt.?.channels > 2 or fmt.?.rate < 1000 or fmt.?.rate > 384000) return error.BadWav;
        } else if (std.mem.eql(u8, id, "data")) {
            var w = fmt orelse return error.BadWav;
            w.data = body;
            return w;
        }
        // A chunk of odd size has a pad byte.
        i += 8 + size + (size & 1);
    }
    return error.BadWav;
}

/// One sample of channel `c` of frame `f`, from -1 to 1.
fn sample(w: Wav, f: usize, c: usize) f64 {
    const ch = @min(c, w.channels - 1);
    const width: usize = w.bits / 8;
    const at = (f * w.channels + ch) * width;
    const b = w.data[at..];
    if (w.float) {
        const x: f64 = @as(f32, @bitCast(le(u32, b)));
        return if (std.math.isFinite(x)) std.math.clamp(x, -1, 1) else 0;
    }
    return switch (w.bits) {
        8 => (@as(f64, @floatFromInt(b[0])) - 128) / 128,
        16 => @as(f64, @floatFromInt(le(i16, b))) / 32768,
        24 => @as(f64, @floatFromInt(@as(i24, @bitCast(le(u24, b))))) / 8388608,
        else => @as(f64, @floatFromInt(le(i32, b))) / 2147483648,
    };
}

/// Decodes a WAV file to stereo f32 at `rate`, in memory of `gpa`.
pub fn fromWav(gpa: std.mem.Allocator, bytes: []const u8, rate: u32) Error![]f32 {
    @setFloatMode(.strict);
    const w = try parse(bytes);
    const in_frames = w.data.len / (@as(usize, w.channels) * (w.bits / 8));
    const out_frames = @as(u64, in_frames) * rate / w.rate;
    if (out_frames > max_frames) return error.TooLong;
    const out = try gpa.alloc(f32, @intCast(out_frames * 2));
    errdefer gpa.free(out);
    if (w.rate == rate) {
        for (0..@intCast(out_frames)) |f| {
            out[f * 2] = @floatCast(sample(w, f, 0));
            out[f * 2 + 1] = @floatCast(sample(w, f, 1));
        }
        return out;
    }
    // The cutoff of the lower rate, as a part of the source rate.
    const cut: f64 = @min(1.0, @as(f64, @floatFromInt(rate)) / @as(f64, @floatFromInt(w.rate)));
    const taps = 8;
    for (0..@intCast(out_frames)) |n| {
        const num = @as(u64, n) * w.rate;
        const base: i64 = @intCast(num / rate);
        const frac = @as(f64, @floatFromInt(num % rate)) / @as(f64, @floatFromInt(rate));
        var acc = [2]f64{ 0, 0 };
        var k: i64 = -taps + 1;
        while (k <= taps) : (k += 1) {
            const src = base + k;
            if (src < 0 or src >= in_frames) continue;
            const x = @as(f64, @floatFromInt(k)) - frac;
            const h = cut * sinc(x * cut) * blackman(x, taps);
            acc[0] += sample(w, @intCast(src), 0) * h;
            acc[1] += sample(w, @intCast(src), 1) * h;
        }
        out[n * 2] = @floatCast(std.math.clamp(acc[0], -1, 1));
        out[n * 2 + 1] = @floatCast(std.math.clamp(acc[1], -1, 1));
    }
    return out;
}

fn sinc(x: f64) f64 {
    if (x == 0) return 1;
    const px = std.math.pi * x;
    return std.math.sin(px) / px;
}

/// The Blackman window over -half..half.
fn blackman(x: f64, half: comptime_int) f64 {
    const t = (x + half) / (2 * half);
    if (t <= 0 or t >= 1) return 0;
    return 0.42 - 0.5 * std.math.cos(2 * std.math.pi * t) + 0.08 * std.math.cos(4 * std.math.pi * t);
}

pub const Shape = enum { sine, square, saw, noise };

/// A wave: its frequency, and its envelope in milliseconds. The level
/// rises to 1 in `attack`, falls to `sustain` in `decay`, stays until
/// `length - release`, and falls to 0 in `release`.
pub const Wave = struct {
    shape: Shape = .sine,
    freq: f64 = 1000,
    length: f64 = 100,
    attack: f64 = 1,
    decay: f64 = 0,
    sustain: f64 = 1,
    release: f64 = 5,
};

/// Makes the frames of a wave at `rate`, in memory of `gpa`.
pub fn fromWave(gpa: std.mem.Allocator, w: Wave, rate: u32) Error![]f32 {
    @setFloatMode(.strict);
    const r: f64 = @floatFromInt(rate);
    const frames: u64 = @intFromFloat(@round(w.length * r / 1000));
    if (frames > max_frames) return error.TooLong;
    const out = try gpa.alloc(f32, @intCast(frames * 2));
    const a = w.attack * r / 1000;
    const d = w.decay * r / 1000;
    const rel = w.release * r / 1000;
    const len: f64 = @floatFromInt(frames);
    var seed: u32 = 0x9E3779B9;
    for (0..@intCast(frames)) |f| {
        const t: f64 = @floatFromInt(f);
        var env: f64 = 1;
        if (t < a) {
            env = t / a;
        } else if (t < a + d) {
            env = 1 - (1 - w.sustain) * (t - a) / d;
        } else env = w.sustain;
        if (t >= len - rel) env = @min(env, (len - t) / rel);
        const phase = @mod(t * w.freq / r, 1.0);
        const x: f64 = switch (w.shape) {
            .sine => std.math.sin(2 * std.math.pi * phase),
            .square => if (phase < 0.5) 1 else -1,
            .saw => 2 * phase - 1,
            .noise => blk: {
                seed ^= seed << 13;
                seed ^= seed >> 17;
                seed ^= seed << 5;
                break :blk @as(f64, @floatFromInt(seed)) / 2147483648.0 - 1;
            },
        };
        const y: f32 = @floatCast(x * env);
        out[f * 2] = y;
        out[f * 2 + 1] = y;
    }
    return out;
}

/// A 16-bit WAV file of `samples` (interleaved for 2 channels) at
/// `rate`, for the tests.
pub fn wavBytes(gpa: std.mem.Allocator, rate: u32, channels: u16, samples: []const i16) ![]u8 {
    const data_len: u32 = @intCast(samples.len * 2);
    var b = try gpa.alloc(u8, 44 + data_len);
    @memcpy(b[0..4], "RIFF");
    std.mem.writeInt(u32, b[4..8], 36 + data_len, .little);
    @memcpy(b[8..16], "WAVEfmt ");
    std.mem.writeInt(u32, b[16..20], 16, .little);
    std.mem.writeInt(u16, b[20..22], 1, .little);
    std.mem.writeInt(u16, b[22..24], channels, .little);
    std.mem.writeInt(u32, b[24..28], rate, .little);
    std.mem.writeInt(u32, b[28..32], rate * channels * 2, .little);
    std.mem.writeInt(u16, b[32..34], channels * 2, .little);
    std.mem.writeInt(u16, b[34..36], 16, .little);
    @memcpy(b[36..40], "data");
    std.mem.writeInt(u32, b[40..44], data_len, .little);
    for (samples, 0..) |x, k| std.mem.writeInt(i16, b[44 + 2 * k ..][0..2], x, .little);
    return b;
}

test "sound: a mono WAV at the rate of the engine plays on both sides" {
    const gpa = std.testing.allocator;
    const bytes = try wavBytes(gpa, 48000, 1, &.{ 16384, -16384, 0 });
    defer gpa.free(bytes);
    const pcm = try fromWav(gpa, bytes, 48000);
    defer gpa.free(pcm);
    try std.testing.expectEqualSlices(f32, &.{ 0.5, 0.5, -0.5, -0.5, 0, 0 }, pcm);
}

test "sound: a resample keeps a constant level and gives the count of frames" {
    const gpa = std.testing.allocator;
    var src: [441]i16 = @splat(8192);
    const bytes = try wavBytes(gpa, 44100, 1, &src);
    defer gpa.free(bytes);
    const pcm = try fromWav(gpa, bytes, 48000);
    defer gpa.free(pcm);
    try std.testing.expectEqual(@as(usize, 480 * 2), pcm.len);
    // Away from the edges, the level stays 0.25.
    try std.testing.expectApproxEqAbs(@as(f32, 0.25), pcm[240 * 2], 0.002);
}

test "sound: a bad file is an error" {
    const gpa = std.testing.allocator;
    try std.testing.expectError(error.BadWav, fromWav(gpa, "RIFF\x00\x00\x00\x00WAVEjunk", 48000));
    try std.testing.expectError(error.BadWav, fromWav(gpa, "not a wav", 48000));
}

test "sound: a wave has its length, its attack, and its decay" {
    const gpa = std.testing.allocator;
    const pcm = try fromWave(gpa, .{ .shape = .square, .length = 10, .attack = 1, .decay = 4, .sustain = 0, .release = 0 }, 48000);
    defer gpa.free(pcm);
    try std.testing.expectEqual(@as(usize, 480 * 2), pcm.len);
    try std.testing.expectEqual(@as(f32, 0), pcm[0]);
    try std.testing.expectEqual(@as(f32, 1), pcm[48 * 2]);
    try std.testing.expectEqual(@as(f32, 0), pcm[300 * 2]);
}
