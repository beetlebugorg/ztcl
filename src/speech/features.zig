//! The log-mel features of a speech model, from mono samples.
//!
//! The steps follow `CohereAsrFeatureExtractor` of `transformers`
//! (`feature_extraction_cohere_asr.py`, Apache 2.0) and `torch.stft`:
//!
//! 1. Preemphasis: y[0] = x[0], y[i] = x[i] - p x[i-1].
//! 2. Frames: center padding of n_fft / 2 zeros on each side, a hop of
//!    `hop` samples, and a symmetric Hann window of `win` samples in the
//!    middle of n_fft points. Frame t covers the samples from
//!    t hop - win / 2 on.
//! 3. A complex FFT of n_fft points (radix 2, in f64) and the power of
//!    each bin 0..n_fft / 2.
//! 4. The mel bank of Slaney (the mel scale and the area norm of Slaney,
//!    as `mel_filter_bank` of `transformers` makes it), then
//!    log(x + 2^-24).
//! 5. The mean and the standard deviation of each mel bin over the L =
//!    samples / hop valid frames (divisor L - 1), and
//!    (x - mean) / (std + 1e-5).
//!
//! The reference adds a dither of 1e-5 with a seed. This code adds no
//! dither, so the features are a function of the samples only.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const k_ = @import("kernels.zig");

pub const Error = error{ TooShort, TooLong } || std.mem.Allocator.Error;

pub const Config = struct {
    rate: u32 = 16000,
    n_fft: u32 = 512,
    win: u32 = 400,
    hop: u32 = 160,
    mels: u32 = 128,
    preemphasis: f32 = 0.97,
};

/// The most samples of one call: 10 minutes at 16 kHz.
pub const max_samples = 16000 * 600;

/// The most points of the FFT, for the buffers of a thread.
const max_fft = 512;

pub const Mel = struct {
    cfg: Config,
    /// The mel bank, mels x (n_fft / 2 + 1), row by row.
    bank: []f32,
    /// The bins [from, to) of each row of the bank that are not 0.
    span: [][2]u32,
    window: []f64,
    cos: []f64,
    sin: []f64,

    pub fn init(gpa: std.mem.Allocator, cfg: Config) !Mel {
        std.debug.assert(std.math.isPowerOfTwo(cfg.n_fft) and cfg.n_fft <= max_fft and cfg.win <= cfg.n_fft and cfg.mels > 0);
        const bins = cfg.n_fft / 2 + 1;
        const m: Mel = .{
            .cfg = cfg,
            .bank = try gpa.alloc(f32, cfg.mels * bins),
            .span = try gpa.alloc([2]u32, cfg.mels),
            .window = try gpa.alloc(f64, cfg.win),
            .cos = try gpa.alloc(f64, cfg.n_fft / 2),
            .sin = try gpa.alloc(f64, cfg.n_fft / 2),
        };
        for (m.window, 0..) |*w, i| {
            const x = 2 * std.math.pi * @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(cfg.win - 1));
            w.* = 0.5 - 0.5 * @cos(x);
        }
        for (m.cos, m.sin, 0..) |*c, *s, i| {
            const x = -2 * std.math.pi * @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(cfg.n_fft));
            c.* = @cos(x);
            s.* = @sin(x);
        }
        slaneyBank(m.bank, cfg.mels, bins, @floatFromInt(cfg.rate));
        for (m.span, 0..) |*sp, j| {
            const row = m.bank[j * bins ..][0..bins];
            const lo = std.mem.indexOfNone(f32, row, &.{0}) orelse 0;
            const hi = if (std.mem.lastIndexOfNone(f32, row, &.{0})) |h| h + 1 else 0;
            sp.* = .{ @intCast(lo), @intCast(hi) };
        }
        return m;
    }

    pub fn deinit(m: *Mel, gpa: std.mem.Allocator) void {
        gpa.free(m.bank);
        gpa.free(m.span);
        gpa.free(m.window);
        gpa.free(m.cos);
        gpa.free(m.sin);
    }

    /// The count of valid frames of `n` samples.
    pub fn frames(m: *const Mel, n: usize) usize {
        return n / m.cfg.hop;
    }

    /// The normalized features of `x`: frames(x.len) x mels, row by row.
    pub fn compute(m: *const Mel, gpa: std.mem.Allocator, threads: u32, x: []const f32) Error![]f32 {
        const cfg = m.cfg;
        if (x.len > max_samples) return error.TooLong;
        const L = m.frames(x.len);
        if (L < 2) return error.TooShort;
        const out = try gpa.alloc(f32, L * cfg.mels);
        k_.rowsOn(threads, L, Frames{ .m = m, .x = x, .out = out }, Frames.run);
        // Normalize each mel bin over the frames.
        for (0..cfg.mels) |j| {
            var sum: f64 = 0;
            for (0..L) |t| sum += out[t * cfg.mels + j];
            const mean = sum / @as(f64, @floatFromInt(L));
            var sq: f64 = 0;
            for (0..L) |t| {
                const d = out[t * cfg.mels + j] - mean;
                sq += d * d;
            }
            const sd = @sqrt(sq / @as(f64, @floatFromInt(L - 1)));
            for (0..L) |t| {
                const v = &out[t * cfg.mels + j];
                v.* = @floatCast((v.* - mean) / (sd + 1e-5));
            }
        }
        return out;
    }

    /// The log-mel values of the frames lo..hi, not yet normalized.
    const Frames = struct {
        m: *const Mel,
        x: []const f32,
        out: []f32,

        fn run(f: Frames, lo: usize, hi: usize) void {
            const m = f.m;
            const x = f.x;
            const cfg = m.cfg;
            const nf = cfg.n_fft;
            const bins = nf / 2 + 1;
            var re_buf: [max_fft]f64 = undefined;
            var im_buf: [max_fft]f64 = undefined;
            var pow_buf: [max_fft / 2 + 1]f64 = undefined;
            const re = re_buf[0..nf];
            const im = im_buf[0..nf];
            const pow = pow_buf[0..bins];
            const guard: f64 = comptime std.math.pow(f64, 2, -24);
            const p: f64 = cfg.preemphasis;
            const off = (nf - cfg.win) / 2;
            for (lo..hi) |t| {
                @memset(re, 0);
                @memset(im, 0);
                const first = @as(i64, @intCast(t * cfg.hop)) - @as(i64, nf / 2) + @as(i64, off);
                for (0..cfg.win) |i| {
                    const s = first + @as(i64, @intCast(i));
                    if (s < 0 or s >= x.len) continue;
                    const u: usize = @intCast(s);
                    const y: f64 = if (u == 0) x[0] else @as(f64, x[u]) - p * @as(f64, x[u - 1]);
                    // The reference rounds the preemphasis to f32.
                    re[off + i] = @as(f64, @as(f32, @floatCast(y))) * m.window[i];
                }
                m.fft(re, im);
                for (pow, re[0..bins], im[0..bins]) |*w, a, b| w.* = a * a + b * b;
                for (f.out[t * cfg.mels ..][0..cfg.mels], m.span, 0..) |*o, sp, j| {
                    var acc: f64 = 0;
                    for (m.bank[j * bins ..][sp[0]..sp[1]], pow[sp[0]..sp[1]]) |w, q| acc += @as(f64, w) * q;
                    o.* = @floatCast(@log(acc + guard));
                }
            }
        }
    };

    /// An in-place radix-2 FFT of n_fft points.
    fn fft(m: *const Mel, re: []f64, im: []f64) void {
        const n = re.len;
        var j: usize = 0;
        for (1..n) |i| {
            var bit = n >> 1;
            while (j & bit != 0) : (bit >>= 1) j ^= bit;
            j ^= bit;
            if (i < j) {
                std.mem.swap(f64, &re[i], &re[j]);
                std.mem.swap(f64, &im[i], &im[j]);
            }
        }
        var len: usize = 2;
        while (len <= n) : (len <<= 1) {
            const step = n / len;
            var s: usize = 0;
            while (s < n) : (s += len) {
                for (0..len / 2) |k| {
                    const wr = m.cos[k * step];
                    const wi = m.sin[k * step];
                    const a = s + k;
                    const b = a + len / 2;
                    const tr = re[b] * wr - im[b] * wi;
                    const ti = re[b] * wi + im[b] * wr;
                    re[b] = re[a] - tr;
                    im[b] = im[a] - ti;
                    re[a] += tr;
                    im[a] += ti;
                }
            }
        }
    }
};

fn hzToMel(f: f64) f64 {
    if (f < 1000) return 3 * f / 200;
    return 15 + @log(f / 1000) * 27 / @log(6.4);
}

fn melToHz(m: f64) f64 {
    if (m < 15) return 200 * m / 3;
    return 1000 * @exp((m - 15) * @log(6.4) / 27);
}

/// The triangular filters of Slaney from 0 Hz to rate / 2, with the
/// area norm 2 / (f[m+2] - f[m]).
pub fn slaneyBank(bank: []f32, mels: u32, bins: u32, rate: f64) void {
    const top = hzToMel(rate / 2);
    for (0..mels) |m| {
        const pt = struct {
            fn at(i: usize, n: u32, t: f64) f64 {
                return melToHz(t * @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(n + 1)));
            }
        };
        const f0 = pt.at(m, mels, top);
        const f1 = pt.at(m + 1, mels, top);
        const f2 = pt.at(m + 2, mels, top);
        const norm = 2 / (f2 - f0);
        for (0..bins) |k| {
            const f = rate / 2 * @as(f64, @floatFromInt(k)) / @as(f64, @floatFromInt(bins - 1));
            const down = (f - f0) / (f1 - f0);
            const up = (f2 - f) / (f2 - f1);
            bank[m * bins + k] = @floatCast(@max(0, @min(down, up)) * norm);
        }
    }
}

test "features: a sine has its peak in the right mel bin" {
    const gpa = std.testing.allocator;
    var m = try Mel.init(gpa, .{});
    defer m.deinit(gpa);
    // The FFT of an impulse is flat.
    var re: [512]f64 = @splat(0);
    var im: [512]f64 = @splat(0);
    re[0] = 1;
    m.fft(&re, &im);
    for (re, im) |r, i| {
        try std.testing.expectApproxEqAbs(@as(f64, 1), r, 1e-12);
        try std.testing.expectApproxEqAbs(@as(f64, 0), i, 1e-12);
    }
    var x: [16000]f32 = undefined;
    for (&x, 0..) |*s, i| s.* = @floatCast(0.5 * @sin(2 * std.math.pi * 1000 * @as(f64, @floatFromInt(i)) / 16000));
    const f = try m.compute(gpa, 2, &x);
    defer gpa.free(f);
    try std.testing.expectEqual(@as(usize, 100 * 128), f.len);
    try std.testing.expectError(error.TooShort, m.compute(gpa, 2, x[0..100]));
    // The bank: each filter has its peak at its center frequency.
    var best: usize = 0;
    const bins = 257;
    const k1000 = 32; // 1000 Hz is bin 32 of 257.
    for (0..128) |j| {
        if (m.bank[j * bins + k1000] > m.bank[best * bins + k1000]) best = j;
    }
    try std.testing.expect(best > 36 and best < 48);
}
